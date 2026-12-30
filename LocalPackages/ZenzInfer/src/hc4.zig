const std = @import("std");
const gguf = @import("gguf.zig");
const kernels = @import("kernels.zig");
const runtime = @import("runtime.zig");

const Allocator = std.mem.Allocator;
const Pool = runtime.Pool(Task);
const KV = runtime.KV;
const Q8 = gguf.Q8;
const Token = gguf.Token;

const width = 256;
const hidden = 512;
const head_dim = 32;
const head_count = width / head_dim;
const kv_width = 64;
const kv_head_count = kv_width / head_dim;
const gqa_group = head_count / kv_head_count;
const stream_count = 4;
const experts = 8;
const layer_count = 8;
const engram_layer = 1;
const engram_dim = 64;
const engram_proj_dim = 32;
const engram_eps: f32 = 1e-6;

const Vec = @Vector(4, f32);
const is_aarch64 = @import("builtin").cpu.arch == .aarch64;

inline fn faddp4(a: Vec, b: Vec) Vec {
    if (is_aarch64) {
        return asm ("faddp %[r].4s, %[a].4s, %[b].4s"
            : [r] "=w" (-> Vec),
            : [a] "w" (a),
              [b] "w" (b),
        );
    }
    return @shuffle(f32, a, b, @Vector(4, i32){ 0, 2, -1, -3 }) +
        @shuffle(f32, a, b, @Vector(4, i32){ 1, 3, -2, -4 });
}

// Horizontally sum four Vec4f accumulators into one Vec4f in 3 faddp instructions.
inline fn reduce4(a: Vec, b: Vec, c: Vec, d: Vec) Vec {
    return faddp4(faddp4(a, b), faddp4(c, d));
}

fn isMoeLayer(index: usize) bool {
    return index == 3 or index == 5 or index == 7;
}

const LayerReader = struct {
    tensors: gguf.TensorTable,
    index: usize,

    fn get(self: LayerReader, comptime T: type, comptime name: []const u8, cols: usize, rows: usize, planes: usize) ![*]const T {
        var buf: [64]u8 = undefined;
        const key = try std.fmt.bufPrint(&buf, "blk.{d}." ++ name, .{self.index});
        return self.tensors.read(T, key, cols, rows, planes);
    }

    fn router(self: LayerReader, comptime name: []const u8) !Router {
        return .{
            .weight = try self.get(f32, "hc_" ++ name ++ "_router.weight", width * stream_count, 2 * stream_count, 1),
            .bias = try self.get(f32, "hc_" ++ name ++ "_router.bias", 2 * stream_count, 1, 1),
            .norm = try self.get(f32, name ++ "_norm.weight", width, 1, 1),
        };
    }
};

const Router = struct {
    weight: [*]const f32,
    bias: [*]const f32,
    norm: [*]const f32,
};

const Layer = struct {
    attn: Router,
    ffn: Router,
    qkv: [*]const Q8,
    proj: [*]const Q8,
    selector: ?[*]const f16,
    gate_up: [*]const Q8,
    down: [*]const Q8,
};

const Engram = struct {
    tables: [3][*]const f16,
    query: [*]const f16,
    key: [*]const f16,
    value: [*]const f16,

    const sizes = .{ 131072, 524288, 262144 };
    const dims = .{ 32, 16, 16 };

    fn load(reader: LayerReader) !Engram {
        var tables: [3][*]const f16 = undefined;
        inline for (.{ "2", "3", "4" }, 0..) |order, i| {
            tables[i] = try reader.get(f16, "engram_table" ++ order ++ ".weight", dims[i], sizes[i], 1);
        }
        return .{
            .tables = tables,
            .query = try reader.get(f16, "engram_query.weight", width, engram_proj_dim, 1),
            .key = try reader.get(f16, "engram_key.weight", engram_dim, engram_proj_dim, 1),
            .value = try reader.get(f16, "engram_value.weight", engram_dim, width, 1),
        };
    }

    fn apply(self: *const Engram, slots: [3]usize, x: *[width]f32) void {
        var features: [engram_dim]f32 = undefined;
        var start: usize = 0;
        inline for (dims, 0..) |n, i| {
            const src = self.tables[i] + slots[i] * n;
            var j: usize = 0;
            while (j < n) : (j += 4) {
                const v: Vec = @floatCast(@as(@Vector(4, f16), src[j..][0..4].*));
                features[start + j ..][0..4].* = v;
            }
            start += n;
        }
        var q: [engram_proj_dim]f32 = undefined;
        var k: [engram_proj_dim]f32 = undefined;
        var i: usize = 0;
        while (i < engram_proj_dim) : (i += 4) {
            q[i..][0..4].* = dot4(width, x, self.query + i * width);
            k[i..][0..4].* = dot4(engram_dim, &features, self.key + i * engram_dim);
        }
        const score = dot(engram_proj_dim, &q, &k) *
            rms(engram_proj_dim, &q, engram_eps) *
            rms(engram_proj_dim, &k, engram_eps) /
            @sqrt(@as(f32, engram_proj_dim));
        const gain: Vec = @splat(2 / (1 + @exp(-score)));
        i = 0;
        while (i < width) : (i += 4) {
            const cur: Vec = x[i..][0..4].*;
            x[i..][0..4].* = @mulAdd(Vec, gain, dot4(engram_dim, &features, self.value + i * engram_dim), cur);
        }
    }
};

pub const Weights = struct {
    embedding: [*]const Q8,
    norm: [*]const f32,
    layers: []const Layer,
    engram: Engram,
    epsilon: f32,
    rope_base: f32,
    vocab: usize,
    output_marker: [3]Token,

    pub fn load(
        allocator: Allocator,
        tensors: gguf.TensorTable,
        meta: gguf.Meta,
        vocab: usize,
        output_marker: [3]Token,
    ) !Weights {
        const epsilon = meta.getF32("zenz-hc4.attention.layer_norm_rms_epsilon") orelse 1e-6;
        const rope_base = meta.getF32("zenz-hc4.rope.freq_base") orelse 10000;

        const dimensions = .{
            .{ "embedding_length", width },
            .{ "feed_forward_length", hidden },
            .{ "attention.head_count", head_count },
            .{ "attention.head_count_kv", kv_head_count },
            .{ "attention.key_length", head_dim },
            .{ "attention.value_length", head_dim },
            .{ "rope.dimension_count", head_dim },
            .{ "expert_count", experts },
            .{ "expert_used_count", 1 },
            .{ "vocab_size", vocab },
            .{ "block_count", layer_count },
        };
        inline for (dimensions) |entry| {
            if ((meta.getU32("zenz-hc4." ++ entry[0]) orelse 0) != entry[1]) return error.UnsupportedDimensions;
        }
        if (vocab % 4 != 0 or !(epsilon > 0 and epsilon < 1) or !(rope_base >= 1 and std.math.isFinite(rope_base))) {
            return error.UnsupportedDimensions;
        }

        const layers = try allocator.alloc(Layer, layer_count);
        for (layers, 0..) |*layer, i| {
            const reader: LayerReader = .{ .tensors = tensors, .index = i };
            const moe = isMoeLayer(i);
            layer.* = .{
                .attn = try reader.router("attn"),
                .ffn = try reader.router("ffn"),
                .qkv = try reader.get(Q8, "attn_qkv.weight", width, width + 2 * kv_width, 1),
                .proj = try reader.get(Q8, "attn_output.weight", width, width, 1),
                .selector = if (moe) try reader.get(f16, "ffn_gate_inp.weight", width, experts, 1) else null,
                .gate_up = if (moe)
                    try reader.get(Q8, "ffn_gate_up_exps.weight", width, 2 * hidden, experts)
                else
                    try reader.get(Q8, "ffn_gate_up.weight", width, 2 * hidden, 1),
                .down = if (moe)
                    try reader.get(Q8, "ffn_down_exps.weight", hidden, width, experts)
                else
                    try reader.get(Q8, "ffn_down.weight", hidden, width, 1),
            };
        }
        return .{
            .embedding = try tensors.read(Q8, "token_embd.weight", width, vocab, 1),
            .norm = try tensors.read(f32, "output_norm.weight", width, 1, 1),
            .engram = try Engram.load(.{ .tensors = tensors, .index = engram_layer }),
            .layers = layers,
            .epsilon = epsilon,
            .rope_base = rope_base,
            .vocab = vocab,
            .output_marker = output_marker,
        };
    }
};

fn dot4(comptime n: usize, x: [*]const f32, w: [*]const f16) Vec {
    var acc: [4]Vec = @splat(@splat(0));
    var off: usize = 0;
    while (off < n) : (off += 4) {
        const a: Vec = x[off..][0..4].*;
        inline for (0..4) |r| {
            const b: Vec = @floatCast(@as(@Vector(4, f16), w[r * n + off ..][0..4].*));
            acc[r] = @mulAdd(Vec, a, b, acc[r]);
        }
    }
    return reduce4(acc[0], acc[1], acc[2], acc[3]);
}

fn dot(comptime n: usize, x: [*]const f32, w: anytype) f32 {
    var sums: [4]Vec = @splat(@splat(0));
    for (0..n / 16) |i| {
        inline for (0..4) |j| {
            const off = i * 16 + j * 4;
            const a: Vec = x[off..][0..4].*;
            const b: @Vector(4, @TypeOf(w[0])) = w[off..][0..4].*;
            sums[j] = @mulAdd(Vec, a, @floatCast(b), sums[j]);
        }
    }
    return @reduce(.Add, (sums[0] + sums[1]) + (sums[2] + sums[3]));
}

fn rms(comptime n: usize, x: [*]const f32, epsilon: f32) f32 {
    return 1 / @sqrt(dot(n, x, x) / n + epsilon);
}

fn normalize(x: *[width]f32, norm: [*]const f32, epsilon: f32) void {
    const scale: Vec = @splat(rms(width, x, epsilon));
    var i: usize = 0;
    while (i < width) : (i += 4) {
        const v: Vec = x[i..][0..4].*;
        const n: Vec = norm[i..][0..4].*;
        x[i..][0..4].* = v * scale * n;
    }
}

// Skip the three-token output marker in the n-gram, preserving the reading across it.
fn engramSlots(ids: []const Token, at: usize, parents: ?[*]const usize, vocab: usize, output_marker: [3]Token) [3]usize {
    var history: [7]u32 = @splat(@intCast(vocab));
    var cursor = at + 1;
    for (&history) |*id| {
        if (cursor == 0) break;
        id.* = ids[cursor - 1];
        cursor = if (parents) |p| p[cursor - 1] else cursor - 1;
    }

    const reversed_marker = [3]u32{ output_marker[2], output_marker[1], output_marker[0] };
    const salts = [_]u32{ 0x9e3779b1, 0x85ebca77, 0xc2b2ae3d, 0x27d4eb2f };
    var skip: usize = 0;
    var hash: u32 = 0;
    var slots: [3]usize = undefined;
    inline for (salts, 0..) |salt, i| {
        if (skip == 0 and std.mem.eql(u32, history[i..][0..3], &reversed_marker)) skip = 3;
        hash ^= (history[i + skip] + 1) *% salt;
        if (i > 0) {
            const mixed = (hash ^ (hash >> 16)) *% 0x7feb352d;
            slots[i - 1] = (mixed ^ (mixed >> 15)) & (Engram.sizes[i - 1] - 1);
        }
    }
    return slots;
}

const Rotation = [head_dim / 2][2]f32;

fn rotate(x: []f32, rotation: *const Rotation) void {
    const sign: Vec = .{ -1, 1, -1, 1 };
    for (0..x.len / head_dim) |head| {
        const values = x[head * head_dim ..];
        var i: usize = 0;
        while (i < head_dim / 2) : (i += 2) {
            const v: Vec = values[i * 2 ..][0..4].*;
            const cs: Vec = .{ rotation[i][0], rotation[i][1], rotation[i + 1][0], rotation[i + 1][1] };
            const a = @shuffle(f32, v, undefined, @Vector(4, i32){ 0, 0, 2, 2 });
            const b = @shuffle(f32, v, undefined, @Vector(4, i32){ 1, 1, 3, 3 }) * sign;
            const cs_swap = @shuffle(f32, cs, undefined, @Vector(4, i32){ 1, 0, 3, 2 });
            values[i * 2 ..][0..4].* = @mulAdd(Vec, b, cs_swap, a * cs);
        }
    }
}

const Row = struct {
    streams: [stream_count * width]f32,
    write: Vec,
    slots: [3]usize,
    rotation: *const Rotation,
    query: [width]f32,

    // Single pass over the 4 streams computes RMS and all 8 router gates without libm calls.
    fn mix(self: *Row, router: Router, epsilon: f32, out: *[width]f32) void {
        var sq0: Vec = @splat(0);
        var sq1: Vec = @splat(0);
        var acc: [2 * stream_count]Vec = @splat(@splat(0));
        var off: usize = 0;
        while (off < stream_count * width) : (off += 8) {
            const s0: Vec = self.streams[off..][0..4].*;
            const s1: Vec = self.streams[off + 4 ..][0..4].*;
            sq0 = @mulAdd(Vec, s0, s0, sq0);
            sq1 = @mulAdd(Vec, s1, s1, sq1);
            inline for (0..2 * stream_count) |g| {
                const w0: Vec = router.weight[g * stream_count * width + off ..][0..4].*;
                const w1: Vec = router.weight[g * stream_count * width + off + 4 ..][0..4].*;
                acc[g] = @mulAdd(Vec, s0, w0, acc[g]);
                acc[g] = @mulAdd(Vec, s1, w1, acc[g]);
            }
        }

        const scale: Vec = @splat(1 / @sqrt(@reduce(.Add, sq0 + sq1) / (stream_count * width) + epsilon));
        const read_raw = reduce4(acc[0], acc[1], acc[2], acc[3]);
        const write_raw = reduce4(acc[4], acc[5], acc[6], acc[7]);

        const rb: Vec = router.bias[0..stream_count].*;
        const wb: Vec = router.bias[stream_count..][0..stream_count].*;
        const read_gates = @mulAdd(Vec, read_raw, scale, rb);
        const write_gates = @mulAdd(Vec, write_raw, scale, wb);

        const peak: Vec = @splat(@reduce(.Max, read_gates));
        const exp_r = kernels.exp4(read_gates - peak);
        const norm_r = exp_r * @as(Vec, @splat(1.0 / @reduce(.Add, exp_r)));
        self.write = @as(Vec, @splat(2.0)) / (@as(Vec, @splat(1.0)) + kernels.exp4(-write_gates));

        const g0: Vec = @splat(norm_r[0]);
        const g1: Vec = @splat(norm_r[1]);
        const g2: Vec = @splat(norm_r[2]);
        const g3: Vec = @splat(norm_r[3]);
        var i: usize = 0;
        while (i < width) : (i += 4) {
            const s0: Vec = self.streams[i..][0..4].*;
            const s1: Vec = self.streams[width + i ..][0..4].*;
            const s2: Vec = self.streams[2 * width + i ..][0..4].*;
            const s3: Vec = self.streams[3 * width + i ..][0..4].*;
            out[i..][0..4].* = @mulAdd(Vec, s3, g3, @mulAdd(Vec, s2, g2, @mulAdd(Vec, s1, g1, s0 * g0)));
        }
    }

    fn update(self: *Row, delta: *const [width]f32) void {
        inline for (0..stream_count) |s| {
            const gain: Vec = @splat(self.write[s]);
            const dst = self.streams[s * width ..][0..width];
            var i: usize = 0;
            while (i < width) : (i += 4) {
                const v: Vec = dst[i..][0..4].*;
                const d: Vec = delta[i..][0..4].*;
                dst[i..][0..4].* = @mulAdd(Vec, gain, d, v);
            }
        }
    }

    fn mean(self: *const Row, out: *[width]f32) void {
        const inv: Vec = @splat(1.0 / @as(f32, stream_count));
        var i: usize = 0;
        while (i < width) : (i += 4) {
            const s0: Vec = self.streams[i..][0..4].*;
            const s1: Vec = self.streams[width + i ..][0..4].*;
            const s2: Vec = self.streams[2 * width + i ..][0..4].*;
            const s3: Vec = self.streams[3 * width + i ..][0..4].*;
            out[i..][0..4].* = ((s0 + s1) + (s2 + s3)) * inv;
        }
    }
};

fn attentionGqa4(
    q: *const [gqa_group * head_dim]f32,
    kv: [*]const KV,
    out: *[gqa_group * head_dim]f32,
    scores: []Vec,
    last: usize,
    parents: ?[*]const usize,
) void {
    const attn_scale: Vec = @splat(1 / @sqrt(@as(f32, head_dim)));
    var peak: Vec = @splat(-std.math.inf(f32));

    if (parents) |p| {
        var cursor = last + 1;
        while (cursor != 0) {
            const i = cursor - 1;
            const key = kv + 2 * i * kv_width;
            var d0: Vec = @splat(0);
            var d1: Vec = @splat(0);
            var d2: Vec = @splat(0);
            var d3: Vec = @splat(0);
            inline for (0..head_dim / 4) |l| {
                const kv_v: Vec = @floatCast(@as(@Vector(4, KV), key[l * 4 ..][0..4].*));
                d0 = @mulAdd(Vec, q[l * 4 ..][0..4].*, kv_v, d0);
                d1 = @mulAdd(Vec, q[head_dim + l * 4 ..][0..4].*, kv_v, d1);
                d2 = @mulAdd(Vec, q[2 * head_dim + l * 4 ..][0..4].*, kv_v, d2);
                d3 = @mulAdd(Vec, q[3 * head_dim + l * 4 ..][0..4].*, kv_v, d3);
            }
            const sc = reduce4(d0, d1, d2, d3);
            const scaled = sc * attn_scale;
            scores[i] = scaled;
            peak = @max(peak, scaled);
            cursor = p[i];
        }

        var total: Vec = @splat(0);
        cursor = last + 1;
        while (cursor != 0) {
            const i = cursor - 1;
            const w = kernels.exp4(scores[i] - peak);
            scores[i] = w;
            total += w;
            cursor = p[i];
        }

        const inv_total: Vec = @as(Vec, @splat(1)) / total;
        inline for (0..2) |half| {
            var sums: [gqa_group][head_dim / 8]Vec = @splat(@splat(@splat(0)));
            cursor = last + 1;
            while (cursor != 0) {
                const i = cursor - 1;
                const w = scores[i];
                const value = kv + (2 * i + 1) * kv_width + half * (head_dim / 2);
                const w0: Vec = @splat(w[0]);
                const w1: Vec = @splat(w[1]);
                const w2: Vec = @splat(w[2]);
                const w3: Vec = @splat(w[3]);
                inline for (0..head_dim / 8) |l| {
                    const vv: Vec = @floatCast(@as(@Vector(4, KV), value[l * 4 ..][0..4].*));
                    sums[0][l] = @mulAdd(Vec, vv, w0, sums[0][l]);
                    sums[1][l] = @mulAdd(Vec, vv, w1, sums[1][l]);
                    sums[2][l] = @mulAdd(Vec, vv, w2, sums[2][l]);
                    sums[3][l] = @mulAdd(Vec, vv, w3, sums[3][l]);
                }
                cursor = p[i];
            }
            inline for (0..gqa_group) |h| {
                const inv: Vec = @splat(inv_total[h]);
                inline for (0..head_dim / 8) |l| {
                    out[h * head_dim + half * (head_dim / 2) + l * 4 ..][0..4].* = sums[h][l] * inv;
                }
            }
        }
    } else {
        for (0..last + 1) |i| {
            const key = kv + 2 * i * kv_width;
            var d0: Vec = @splat(0);
            var d1: Vec = @splat(0);
            var d2: Vec = @splat(0);
            var d3: Vec = @splat(0);
            inline for (0..head_dim / 4) |l| {
                const kv_v: Vec = @floatCast(@as(@Vector(4, KV), key[l * 4 ..][0..4].*));
                d0 = @mulAdd(Vec, q[l * 4 ..][0..4].*, kv_v, d0);
                d1 = @mulAdd(Vec, q[head_dim + l * 4 ..][0..4].*, kv_v, d1);
                d2 = @mulAdd(Vec, q[2 * head_dim + l * 4 ..][0..4].*, kv_v, d2);
                d3 = @mulAdd(Vec, q[3 * head_dim + l * 4 ..][0..4].*, kv_v, d3);
            }
            const sc = reduce4(d0, d1, d2, d3);
            const scaled = sc * attn_scale;
            scores[i] = scaled;
            peak = @max(peak, scaled);
        }

        var total: Vec = @splat(0);
        for (0..last + 1) |i| {
            const w = kernels.exp4(scores[i] - peak);
            scores[i] = w;
            total += w;
        }

        const inv_total: Vec = @as(Vec, @splat(1)) / total;
        inline for (0..2) |half| {
            var sums: [gqa_group][head_dim / 8]Vec = @splat(@splat(@splat(0)));
            for (0..last + 1) |i| {
                const w = scores[i];
                const value = kv + (2 * i + 1) * kv_width + half * (head_dim / 2);
                const w0: Vec = @splat(w[0]);
                const w1: Vec = @splat(w[1]);
                const w2: Vec = @splat(w[2]);
                const w3: Vec = @splat(w[3]);
                inline for (0..head_dim / 8) |l| {
                    const vv: Vec = @floatCast(@as(@Vector(4, KV), value[l * 4 ..][0..4].*));
                    sums[0][l] = @mulAdd(Vec, vv, w0, sums[0][l]);
                    sums[1][l] = @mulAdd(Vec, vv, w1, sums[1][l]);
                    sums[2][l] = @mulAdd(Vec, vv, w2, sums[2][l]);
                    sums[3][l] = @mulAdd(Vec, vv, w3, sums[3][l]);
                }
            }
            inline for (0..gqa_group) |h| {
                const inv: Vec = @splat(inv_total[h]);
                inline for (0..head_dim / 8) |l| {
                    out[h * head_dim + half * (head_dim / 2) + l * 4 ..][0..4].* = sums[h][l] * inv;
                }
            }
        }
    }
}

fn selectExpert(selector: [*]const f16, x: *const [width]f32) usize {
    const lo = dot4(width, x, selector);
    const hi = dot4(width, x, selector + 4 * width);
    const scores = [experts]f32{ lo[0], lo[1], lo[2], lo[3], hi[0], hi[1], hi[2], hi[3] };
    var best = scores[0];
    var expert: usize = 0;
    for (scores[1..], 1..) |s, j| {
        if (s > best) {
            best = s;
            expert = j;
        }
    }
    return expert;
}

const Projection = struct {
    weights: [*]const Q8,
    inputs: [*]const kernels.Q8Row,
    blocks: usize,
    out: [*]f32,
    out_stride: usize,
    tokens: usize,

    fn execute(self: Projection, begin: usize, end: usize) void {
        kernels.multiplyQ8Batch(self.weights, self.inputs, self.blocks, self.out, self.out_stride, self.tokens, begin, end);
    }
};

const MoeGroup = struct {
    expert: u8,
    offset: u8,
    count: u8,
};

const StageJob = struct {
    state: *State,
    layer: *const Layer,
    kv: [*]KV,
    start: usize,
    skip: usize,
    parents: ?[*]const usize,
    engram: bool,
    pending_update: bool,
    stage: enum { prep_qkv, attn, prep_ffn, swiglu, moe_expert, prep_output },

    fn execute(self: StageJob, begin: usize, end: usize) void {
        const weights = self.state.weights;
        const layer = self.layer;
        switch (self.stage) {
            .prep_qkv => {
                for (begin..end) |i| {
                    var x: [width]f32 = undefined;
                    const row = &self.state.rows[i];
                    if (self.pending_update) row.update(&self.state.delta_out[i]);
                    row.mix(layer.attn, weights.epsilon, &x);
                    if (self.engram) weights.engram.apply(row.slots, &x);
                    normalize(&x, layer.attn.norm, weights.epsilon);
                    kernels.quantizeQ8(&x, &self.state.q8[i]);
                }
            },
            .attn => {
                const limit = self.state.rotations.len;
                for (begin..end) |i| {
                    const row = &self.state.rows[self.skip + i];
                    const pos = self.start + self.skip + i;
                    var x: [width]f32 = undefined;
                    const scores = self.state.attn_scores[i * limit ..][0..limit];
                    inline for (0..kv_head_count) |kv_h| {
                        const q_off = kv_h * gqa_group * head_dim;
                        attentionGqa4(
                            row.query[q_off..][0 .. gqa_group * head_dim],
                            self.kv + kv_h * head_dim,
                            x[q_off..][0 .. gqa_group * head_dim],
                            scores,
                            pos,
                            self.parents,
                        );
                    }
                    kernels.quantizeQ8(&x, &self.state.q8[i]);
                }
            },
            .prep_ffn => {
                for (begin..end) |i| {
                    const row = &self.state.rows[self.skip + i];
                    row.update(&self.state.delta_out[i]);
                    var x: [width]f32 = undefined;
                    row.mix(layer.ffn, weights.epsilon, &x);
                    normalize(&x, layer.ffn.norm, weights.epsilon);
                    kernels.quantizeQ8(&x, &self.state.q8[i]);
                    self.state.experts[i] = if (layer.selector) |sel| @intCast(selectExpert(sel, &x)) else 0;
                }
            },
            .swiglu => {
                for (begin..end) |i| {
                    kernels.swigluQuantizeQ8(self.state.ff_out[i][0..].ptr, self.state.ff_out[i][hidden..].ptr, hidden / 32, &self.state.q8[i]);
                }
            },
            .moe_expert => {
                for (begin..end) |g| {
                    const group = self.state.moe_groups[g];
                    const off: usize = group.offset;
                    const n: usize = group.count;
                    const e: usize = group.expert;
                    const gate_up_w = layer.gate_up + e * (width / 32 * 2 * hidden);
                    const down_w = layer.down + e * (hidden / 32 * width);
                    const ff_slice = self.state.ff_out[off..][0..n];
                    const q8_slice = self.state.q8_moe[off..][0..n];
                    const delta_slice = self.state.delta_out[off..][0..n];

                    kernels.multiplyQ8Batch(gate_up_w, q8_slice.ptr, width / 32, @ptrCast(ff_slice.ptr), 2 * hidden, n, 0, 2 * hidden);
                    for (0..n) |k| {
                        kernels.swigluQuantizeQ8(ff_slice[k][0..].ptr, ff_slice[k][hidden..].ptr, hidden / 32, &q8_slice[k]);
                    }
                    kernels.multiplyQ8Batch(down_w, q8_slice.ptr, hidden / 32, @ptrCast(delta_slice.ptr), width, n, 0, width);
                    for (0..n) |k| {
                        self.state.rows[self.skip + self.state.moe_idx[off + k]].update(&delta_slice[k]);
                    }
                }
            },
            .prep_output => {
                for (begin..end) |i| {
                    var x: [width]f32 = undefined;
                    self.state.rows[self.skip + i].mean(&x);
                    normalize(&x, weights.norm, weights.epsilon);
                    kernels.quantizeQ8(&x, &self.state.q8[i]);
                }
            },
        }
    }
};

const Task = union(enum) {
    project: Projection,
    stage: StageJob,

    pub fn execute(self: *const Task, begin: usize, end: usize) void {
        switch (self.*) {
            .project => |task| task.execute(begin, end),
            .stage => |job| job.execute(begin, end),
        }
    }
};

pub const State = struct {
    weights: *const Weights,
    pool: Pool,
    logits: [*]f32,
    rows: []Row,
    kv: [*]KV,
    rotations: []Rotation,
    q8: []kernels.Q8Row,
    q8_moe: []kernels.Q8Row,
    qkv_out: [][width + 2 * kv_width]f32,
    ff_out: [][2 * hidden]f32,
    delta_out: [][width]f32,
    attn_scores: []Vec,
    experts: []u8,
    moe_idx: []u8,
    moe_groups: [experts]MoeGroup = undefined,

    pub fn init(allocator: Allocator, weights: *const Weights, io: std.Io, logits: [*]f32, rows: usize, limit: usize) !State {
        const rotations = try allocator.alloc(Rotation, limit);
        for (0..head_dim / 2) |i| {
            const frequency = std.math.pow(f32, weights.rope_base, -@as(f32, @floatFromInt(i)) / (head_dim / 2));
            for (rotations, 0..) |*r, pos| {
                const angle = @as(f32, @floatFromInt(pos)) * frequency;
                r[i] = .{ @cos(angle), @sin(angle) };
            }
        }
        return .{
            .weights = weights,
            .pool = .{ .io = io, .threads = &.{} },
            .logits = logits,
            .rows = try allocator.alloc(Row, rows),
            .kv = (try allocator.alloc(KV, weights.layers.len * 2 * limit * kv_width)).ptr,
            .rotations = rotations,
            .q8 = try allocator.alloc(kernels.Q8Row, rows),
            .q8_moe = try allocator.alloc(kernels.Q8Row, rows),
            .qkv_out = try allocator.alloc([width + 2 * kv_width]f32, rows),
            .ff_out = try allocator.alloc([2 * hidden]f32, rows),
            .delta_out = try allocator.alloc([width]f32, rows),
            .attn_scores = try allocator.alloc(Vec, rows * limit),
            .experts = try allocator.alloc(u8, rows),
            .moe_idx = try allocator.alloc(u8, rows),
        };
    }

    fn initRow(self: *const State, row: *Row, ids: []const Token, pos: usize, parents: ?[*]const usize) void {
        const id = ids[pos];
        row.rotation = &self.rotations[runtime.depth(pos, parents)];
        row.slots = engramSlots(ids, pos, parents, self.weights.vocab, self.weights.output_marker);

        const embedding = self.weights.embedding + @as(usize, id) * (width / 32);
        for (embedding[0 .. width / 32], 0..) |*block, b| {
            const scale: @Vector(16, f32) = @splat(@floatCast(block.d));
            inline for (0..2) |half| {
                const q: @Vector(16, i8) = block.q[half * 16 ..][0..16].*;
                row.streams[b * 32 + half * 16 ..][0..16].* = @as(@Vector(16, f32), @floatFromInt(q)) * scale;
            }
        }
        for (1..stream_count) |s| {
            @memcpy(row.streams[s * width ..][0..width], row.streams[0..width]);
        }
    }

    fn runStage(self: *State, job: StageJob, count: usize) void {
        if (count <= 1) {
            job.execute(0, count);
        } else {
            self.pool.run(count, 1, .{ .stage = job });
        }
    }

    fn projectBatch(
        self: *State,
        weights: [*]const Q8,
        inputs: [*]const kernels.Q8Row,
        blocks: usize,
        out: [*]f32,
        out_rows: usize,
        tokens: usize,
        step: usize,
    ) void {
        const task: Projection = .{
            .weights = weights,
            .inputs = inputs,
            .blocks = blocks,
            .out = out,
            .out_stride = out_rows,
            .tokens = tokens,
        };
        self.pool.runSplit(out_rows, step, .{ .project = task });
    }

    pub fn forward(self: *State, ids: []const Token, start: usize, first: usize, parents: ?[*]const usize, interrupt: runtime.Interrupt) error{Cancelled}!void {
        const count = ids.len - start;
        for (self.rows[0..count], start..) |*row, pos| {
            self.initRow(row, ids, pos, parents);
        }

        var pending_update = false;
        for (self.weights.layers, 0..) |*layer, i| {
            if (interrupt.requested()) return error.Cancelled;
            const kv = self.kv + i * self.rotations.len * 2 * kv_width;
            var job: StageJob = .{
                .state = self,
                .layer = layer,
                .kv = kv,
                .start = start,
                .skip = 0,
                .parents = parents,
                .engram = i == engram_layer,
                .pending_update = pending_update,
                .stage = .prep_qkv,
            };
            pending_update = false;
            self.runStage(job, count);
            self.projectBatch(layer.qkv, self.q8.ptr, width / 32, @ptrCast(self.qkv_out.ptr), width + 2 * kv_width, count, 32);

            for (0..count) |t| {
                const qkv = &self.qkv_out[t];
                const row = &self.rows[t];
                rotate(qkv[0 .. width + kv_width], row.rotation);
                row.query = qkv[0..width].*;
                const dst = kv + 2 * kv_width * (start + t);
                var j: usize = 0;
                while (j < 2 * kv_width) : (j += 8) {
                    const v: @Vector(8, KV) = @floatCast(@as(@Vector(8, f32), qkv[width + j ..][0..8].*));
                    dst[j..][0..8].* = v;
                }
            }

            const last = i + 1 == self.weights.layers.len;
            const skip = if (last) first -| start else 0;
            if (skip >= count) return;
            const active = count - skip;
            job.skip = skip;

            job.stage = .attn;
            self.runStage(job, active);
            self.projectBatch(layer.proj, self.q8.ptr, width / 32, @ptrCast(self.delta_out.ptr), width, active, 32);

            job.stage = .prep_ffn;
            self.runStage(job, active);

            if (layer.selector == null) {
                self.projectBatch(layer.gate_up, self.q8.ptr, width / 32, @ptrCast(self.ff_out.ptr), 2 * hidden, active, 32);
                job.stage = .swiglu;
                if (active <= 4) job.execute(0, active) else self.runStage(job, active);
                self.projectBatch(layer.down, self.q8.ptr, hidden / 32, @ptrCast(self.delta_out.ptr), width, active, 32);
                // Fuse the residual update into the next layer's parallel prep_qkv stage.
                if (!last) {
                    pending_update = true;
                } else {
                    for (0..active) |t| self.rows[skip + t].update(&self.delta_out[t]);
                }
            } else if (active == 1) {
                const e: usize = self.experts[0];
                self.projectBatch(layer.gate_up + e * (width / 32 * 2 * hidden), self.q8.ptr, width / 32, @ptrCast(self.ff_out.ptr), 2 * hidden, 1, 32);
                kernels.swigluQuantizeQ8(self.ff_out[0][0..].ptr, self.ff_out[0][hidden..].ptr, hidden / 32, &self.q8[0]);
                self.projectBatch(layer.down + e * (hidden / 32 * width), self.q8.ptr, hidden / 32, @ptrCast(self.delta_out.ptr), width, 1, 32);
                self.rows[skip].update(&self.delta_out[0]);
            } else {
                var group_count: usize = 0;
                var total_packed: usize = 0;
                for (0..experts) |e| {
                    const start_off = total_packed;
                    for (0..active) |t| {
                        if (self.experts[t] == e) {
                            self.moe_idx[total_packed] = @intCast(t);
                            self.q8_moe[total_packed] = self.q8[t];
                            total_packed += 1;
                        }
                    }
                    if (total_packed > start_off) {
                        self.moe_groups[group_count] = .{
                            .expert = @intCast(e),
                            .offset = @intCast(start_off),
                            .count = @intCast(total_packed - start_off),
                        };
                        group_count += 1;
                    }
                }
                if (group_count == 1) {
                    const e: usize = self.moe_groups[0].expert;
                    self.projectBatch(layer.gate_up + e * (width / 32 * 2 * hidden), self.q8_moe.ptr, width / 32, @ptrCast(self.ff_out.ptr), 2 * hidden, active, 32);
                    for (0..active) |k| {
                        kernels.swigluQuantizeQ8(self.ff_out[k][0..].ptr, self.ff_out[k][hidden..].ptr, hidden / 32, &self.q8_moe[k]);
                    }
                    self.projectBatch(layer.down + e * (hidden / 32 * width), self.q8_moe.ptr, hidden / 32, @ptrCast(self.delta_out.ptr), width, active, 32);
                    for (0..active) |k| self.rows[skip + self.moe_idx[k]].update(&self.delta_out[k]);
                } else {
                    job.stage = .moe_expert;
                    self.runStage(job, group_count);
                }
            }

            if (last) {
                job.stage = .prep_output;
                if (active <= 4) job.execute(0, active) else self.runStage(job, active);
                self.projectBatch(self.weights.embedding, self.q8.ptr, width / 32, self.logits, self.weights.vocab, active, 32);
            }
        }
    }
};

test "Engram hashes follow the candidate path across the output marker" {
    const marker = [3]Token{ 172, 120, 203 };
    const ids = [_]Token{ 436, 406, 271, 172, 120, 203, 242, 490 };
    const parents = [_]usize{ 0, 1, 2, 3, 4, 5, 6, 6 };
    const expected = [_]usize{ 10505, 195087, 180416 };
    try std.testing.expectEqual(expected, engramSlots(&ids, 7, &parents, 6000, marker));
    try std.testing.expectEqual(expected, engramSlots(&.{ 436, 406, 271, 490 }, 3, null, 6000, marker));
}

test "RoPE rotation preserves norm and rotates pairs by angle" {
    const testing = std.testing;
    var rot: Rotation = undefined;
    for (&rot, 0..) |*cs, i| {
        const angle: f32 = @as(f32, @floatFromInt(i + 1)) * 0.25;
        cs.* = .{ @cos(angle), @sin(angle) };
    }

    var x: [2 * head_dim]f32 = undefined;
    for (&x, 0..) |*v, i| v.* = @as(f32, @floatFromInt(i)) * 0.1 - 1.5;

    const before = dot(2 * head_dim, &x, &x);
    const x0 = x[0];
    const x1 = x[1];
    rotate(&x, &rot);
    const after = dot(2 * head_dim, &x, &x);

    try testing.expectApproxEqAbs(before, after, 1e-4);
    try testing.expectApproxEqAbs(x0 * rot[0][0] - x1 * rot[0][1], x[0], 1e-6);
    try testing.expectApproxEqAbs(x0 * rot[0][1] + x1 * rot[0][0], x[1], 1e-6);
}

test "Row stream routing mixes, updates, and averages four streams" {
    const testing = std.testing;
    var row: Row = .{
        .streams = undefined,
        .write = @splat(0),
        .slots = .{ 0, 0, 0 },
        .rotation = undefined,
        .query = @splat(0),
    };
    for (0..stream_count) |s| {
        @memset(row.streams[s * width ..][0..width], @floatFromInt(s + 1));
    }

    const zero_weight: [2 * stream_count * width * stream_count]f32 = @splat(0);
    const bias = [2 * stream_count]f32{ 0, 0, 0, 0, 0, 0, 0, 0 };
    const unit_norm: [width]f32 = @splat(1);
    const router: Router = .{ .weight = &zero_weight, .bias = &bias, .norm = &unit_norm };

    var mixed: [width]f32 = undefined;
    row.mix(router, 1e-6, &mixed);
    // Equal read gates average [1, 2, 3, 4] -> 2.5; zero write bias -> 2 * sigmoid(0) = 1.0.
    try testing.expectApproxEqAbs(@as(f32, 2.5), mixed[0], 1e-5);
    inline for (0..stream_count) |i| try testing.expectApproxEqAbs(@as(f32, 1.0), row.write[i], 1e-5);

    const delta: [width]f32 = @splat(0.5);
    row.update(&delta);

    var avg: [width]f32 = undefined;
    row.mean(&avg);
    try testing.expectApproxEqAbs(@as(f32, 3.0), avg[0], 1e-5);
}

test "HC4 weight loader rejects unsupported dimensions and hyperparameters" {
    const testing = std.testing;
    var meta = gguf.Meta.init(testing.allocator);
    defer meta.deinit();

    var entries = std.StringHashMap(gguf.TensorInfo).init(testing.allocator);
    defer entries.deinit();
    const table: gguf.TensorTable = .{ .entries = entries, .data = &.{}, .alignment = 32 };
    const marker = [3]Token{ 172, 120, 203 };

    // Missing required dimension keys.
    try testing.expectError(error.UnsupportedDimensions, Weights.load(testing.allocator, table, meta, 6000, marker));

    // Populate valid dimensions, then test bad vocab / epsilon / rope_base.
    const valid = .{
        .{ "zenz-hc4.embedding_length", width },
        .{ "zenz-hc4.feed_forward_length", hidden },
        .{ "zenz-hc4.attention.head_count", head_count },
        .{ "zenz-hc4.attention.head_count_kv", kv_head_count },
        .{ "zenz-hc4.attention.key_length", head_dim },
        .{ "zenz-hc4.attention.value_length", head_dim },
        .{ "zenz-hc4.rope.dimension_count", head_dim },
        .{ "zenz-hc4.expert_count", experts },
        .{ "zenz-hc4.expert_used_count", 1 },
        .{ "zenz-hc4.vocab_size", 6000 },
        .{ "zenz-hc4.block_count", layer_count },
    };
    inline for (valid) |kv| try meta.u32s.put(kv[0], kv[1]);

    // Vocab not divisible by 4.
    try meta.u32s.put("zenz-hc4.vocab_size", 6001);
    try testing.expectError(error.UnsupportedDimensions, Weights.load(testing.allocator, table, meta, 6001, marker));
    try meta.u32s.put("zenz-hc4.vocab_size", 6000);

    // Invalid epsilon.
    try meta.f32s.put("zenz-hc4.attention.layer_norm_rms_epsilon", 0);
    try testing.expectError(error.UnsupportedDimensions, Weights.load(testing.allocator, table, meta, 6000, marker));
    try meta.f32s.put("zenz-hc4.attention.layer_norm_rms_epsilon", 1e-6);

    // Invalid rope_base.
    try meta.f32s.put("zenz-hc4.rope.freq_base", 0.5);
    try testing.expectError(error.UnsupportedDimensions, Weights.load(testing.allocator, table, meta, 6000, marker));
}

test "GQA4 SIMD attention matches reference attention on linear and tree paths" {
    const testing = std.testing;
    var rng = std.Random.DefaultPrng.init(123);

    const seq_len = 16;
    var q: [gqa_group * head_dim]f32 = undefined;
    for (&q) |*v| v.* = (rng.random().float(f32) * 2 - 1) * 1.5;

    var kv: [2 * seq_len * kv_width]KV = undefined;
    for (&kv) |*v| v.* = @floatCast((rng.random().float(f32) * 2 - 1) * 1.5);

    var scores: [seq_len]Vec = undefined;
    var actual: [gqa_group * head_dim]f32 = undefined;
    var expected: [gqa_group * head_dim]f32 = undefined;

    // Linear causal path (parents == null).
    attentionGqa4(&q, &kv, &actual, &scores, seq_len - 1, null);
    for (0..gqa_group) |h| {
        runtime.attention(head_dim, q[h * head_dim ..].ptr, &kv, expected[h * head_dim ..].ptr, seq_len - 1, kv_width, null);
    }
    for (expected, actual) |e, a| try testing.expectApproxEqAbs(e, a, 1e-4);

    // Branching candidate tree path (parents != null).
    const parents = [_]usize{ 0, 1, 2, 3, 4, 5, 6, 7, 4, 9, 10, 4, 12, 13, 14, 15 };
    attentionGqa4(&q, &kv, &actual, &scores, 10, &parents);
    for (0..gqa_group) |h| {
        runtime.attention(head_dim, q[h * head_dim ..].ptr, &kv, expected[h * head_dim ..].ptr, 10, kv_width, &parents);
    }
    for (expected, actual) |e, a| try testing.expectApproxEqAbs(e, a, 1e-4);
}
