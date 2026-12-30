const std = @import("std");
const cpu = @import("builtin").cpu;
const kernels = @import("kernels.zig");
const Io = std.Io;

pub const KV = if (cpu.arch == .aarch64 or cpu.has(.x86, .f16c)) f16 else f32;
pub const max_batch: usize = 32;

pub const AbortCallback = *const fn (?*anyopaque) callconv(.c) bool;

/// A request to stop, polled between layers so that a long microbatch ends early.
pub const Interrupt = struct {
    callback: ?AbortCallback = null,
    data: ?*anyopaque = null,

    pub fn requested(self: Interrupt) bool {
        return if (self.callback) |callback| callback(self.data) else false;
    }
};

const Atomic = std.atomic.Value(u32);
const Vec4f = @Vector(4, f32);

const worker_stack_size = 512 * 1024;
const spin_limit_ns: i96 = 200_000;

pub fn Pool(comptime Work: type) type {
    return struct {
        const Self = @This();

        io: Io,
        threads: []std.Thread,
        epoch: Atomic align(128) = .init(0),
        pending: Atomic align(128) = .init(0),
        next: std.atomic.Value(usize) align(128) = .init(0),

        // Keep the immutable job description off the contended `next` cache line.
        count: usize align(128) = 0,
        step: usize = 0,
        initial: usize = 0,
        task: ?Work = null,

        // The high bit records a possible sleeper. Publishing and clearing it in
        // one exchange prevents a lost wakeup when a worker is about to park.
        const asleep: u32 = 1 << 31;

        pub fn start(self: *Self, threads: []std.Thread) !void {
            errdefer self.stop();
            for (threads, 0..) |*thread, i| {
                thread.* = try std.Thread.spawn(.{ .stack_size = worker_stack_size }, worker, .{ self, i + 1 });
                self.threads = threads[0 .. i + 1];
            }
        }

        pub fn stop(self: *Self) void {
            self.task = null;
            self.publish();
            for (self.threads) |thread| thread.join();
        }

        fn publish(self: *Self) void {
            const seq = (self.epoch.load(.monotonic) +% 1) & (asleep - 1);
            if (self.epoch.swap(seq, .release) & asleep != 0) {
                self.io.futexWake(u32, &self.epoch.raw, 64);
            }
        }

        fn worker(self: *Self, id: usize) void {
            // HaniWord: the caller waits for the workers inside a keystroke, so keep them off the efficiency cores.
            if (comptime @import("builtin").os.tag.isDarwin()) _ = std.c.pthread_set_qos_class_self_np(.USER_INITIATED, 0);
            var last: u32 = 0;
            while (true) {
                // Avoid a clock read on short barriers between projections.
                var until: i96 = 0;
                var spins: u32 = 0;

                while (self.epoch.load(.acquire) & (asleep - 1) == last) {
                    spins +%= 1;
                    if (spins & 1023 == 0) {
                        const now = Io.Timestamp.now(self.io, .awake).nanoseconds;
                        if (until == 0) until = now + spin_limit_ns;
                        if (now < until) continue;

                        _ = self.epoch.fetchOr(asleep, .monotonic);
                        self.io.futexWaitUncancelable(u32, &self.epoch.raw, last | asleep);
                    }
                }

                last = self.epoch.load(.acquire) & (asleep - 1);
                if (self.task == null) return;

                self.work(id);
                _ = self.pending.fetchSub(1, .acq_rel);
            }
        }

        fn work(self: *Self, id: usize) void {
            if (self.initial != 0) {
                const pos = self.initial * id;
                self.task.?.execute(pos, pos + self.initial);
            }

            while (true) {
                const start_index = self.next.fetchAdd(self.step, .monotonic);
                if (start_index >= self.count) break;
                self.task.?.execute(start_index, @min(start_index + self.step, self.count));
            }
        }

        pub fn run(self: *Self, count: usize, step: usize, task: Work) void {
            self.dispatch(count, step, false, task);
        }

        /// Assigns half the work up front so faster cores can claim the rest dynamically.
        pub fn runSplit(self: *Self, count: usize, step: usize, task: Work) void {
            self.dispatch(count, step, true, task);
        }

        fn dispatch(self: *Self, count: usize, step: usize, presplit: bool, task: Work) void {
            if (self.threads.len == 0 or count <= step) return task.execute(0, count);

            self.task = task;
            self.count = count;
            self.step = step;

            const total = self.threads.len + 1;
            self.initial = if (presplit) std.mem.alignBackward(usize, count / (2 * total), 16) else 0;
            self.next.store(self.initial * total, .monotonic);
            self.pending.store(@intCast(self.threads.len), .monotonic);

            self.publish();
            self.work(0);
            while (self.pending.load(.acquire) != 0) {}
        }
    };
}

pub fn depth(pos: usize, parents: ?[*]const usize) usize {
    const path = parents orelse return pos;
    var result: usize = 0;
    var cursor = path[pos];
    while (cursor != 0) : (cursor = path[cursor - 1]) result += 1;
    return result;
}

inline fn loadVec4(ptr: anytype) Vec4f {
    return @floatCast(@as(@Vector(4, std.meta.Child(@TypeOf(ptr))), ptr[0..4].*));
}

pub fn attention(
    comptime dim: usize,
    q: [*]const f32,
    kv: [*]const KV,
    out: [*]f32,
    last: usize,
    width: usize,
    parents: ?[*]const usize,
) void {
    const attn_scale: f32 = 1 / @sqrt(@as(f32, dim));
    var scores: [4096]f32 = undefined;
    var peak: f32 = -std.math.inf(f32);
    var count: usize = 0;

    if (parents) |p| {
        var indices: [4096]u16 = undefined;
        var cursor = last + 1;
        while (cursor != 0) {
            const i = cursor - 1;
            const key = kv + 2 * i * width;
            var p0: Vec4f = @splat(0);
            var p1: Vec4f = @splat(0);
            var p2: Vec4f = @splat(0);
            var p3: Vec4f = @splat(0);
            comptime std.debug.assert(dim % 16 == 0);
            inline for (0..dim / 16) |g| {
                p0 = @mulAdd(Vec4f, loadVec4(q + (g * 4 + 0) * 4), loadVec4(key + (g * 4 + 0) * 4), p0);
                p1 = @mulAdd(Vec4f, loadVec4(q + (g * 4 + 1) * 4), loadVec4(key + (g * 4 + 1) * 4), p1);
                p2 = @mulAdd(Vec4f, loadVec4(q + (g * 4 + 2) * 4), loadVec4(key + (g * 4 + 2) * 4), p2);
                p3 = @mulAdd(Vec4f, loadVec4(q + (g * 4 + 3) * 4), loadVec4(key + (g * 4 + 3) * 4), p3);
            }
            const parts = (p0 + p1) + (p2 + p3);
            const sc = ((parts[0] + parts[1]) + (parts[2] + parts[3])) * attn_scale;
            indices[count] = @intCast(i);
            scores[count] = sc;
            count += 1;
            peak = @max(peak, sc);
            cursor = p[i];
        }

        var total_v: Vec4f = @splat(0);
        const peak_v: Vec4f = @splat(peak);
        var j: usize = 0;
        while (j + 4 <= count) : (j += 4) {
            const w = kernels.exp4(scores[j..][0..4].* - peak_v);
            scores[j..][0..4].* = w;
            total_v += w;
        }
        var total = @reduce(.Add, total_v);
        while (j < count) : (j += 1) {
            const w = @exp(scores[j] - peak);
            scores[j] = w;
            total += w;
        }

        var sums: [dim / 4]Vec4f = @splat(@splat(0));
        for (0..count) |k| {
            const w: Vec4f = @splat(scores[k]);
            const value = kv + (2 * @as(usize, indices[k]) + 1) * width;
            inline for (0..dim / 4) |l| {
                sums[l] = @mulAdd(Vec4f, loadVec4(value + l * 4), w, sums[l]);
            }
        }

        const inv_total: Vec4f = @splat(1 / total);
        inline for (0..dim / 4) |l| {
            out[l * 4 ..][0..4].* = sums[l] * inv_total;
        }
    } else {
        count = last + 1;
        for (0..count) |k| {
            const i = last - k;
            const key = kv + 2 * i * width;
            var p0: Vec4f = @splat(0);
            var p1: Vec4f = @splat(0);
            var p2: Vec4f = @splat(0);
            var p3: Vec4f = @splat(0);
            comptime std.debug.assert(dim % 16 == 0);
            inline for (0..dim / 16) |g| {
                p0 = @mulAdd(Vec4f, loadVec4(q + (g * 4 + 0) * 4), loadVec4(key + (g * 4 + 0) * 4), p0);
                p1 = @mulAdd(Vec4f, loadVec4(q + (g * 4 + 1) * 4), loadVec4(key + (g * 4 + 1) * 4), p1);
                p2 = @mulAdd(Vec4f, loadVec4(q + (g * 4 + 2) * 4), loadVec4(key + (g * 4 + 2) * 4), p2);
                p3 = @mulAdd(Vec4f, loadVec4(q + (g * 4 + 3) * 4), loadVec4(key + (g * 4 + 3) * 4), p3);
            }
            const parts = (p0 + p1) + (p2 + p3);
            const sc = ((parts[0] + parts[1]) + (parts[2] + parts[3])) * attn_scale;
            scores[k] = sc;
            peak = @max(peak, sc);
        }

        var total_v: Vec4f = @splat(0);
        const peak_v: Vec4f = @splat(peak);
        var j: usize = 0;
        while (j + 4 <= count) : (j += 4) {
            const w = kernels.exp4(scores[j..][0..4].* - peak_v);
            scores[j..][0..4].* = w;
            total_v += w;
        }
        var total = @reduce(.Add, total_v);
        while (j < count) : (j += 1) {
            const w = @exp(scores[j] - peak);
            scores[j] = w;
            total += w;
        }

        var sums: [dim / 4]Vec4f = @splat(@splat(0));
        for (0..count) |k| {
            const w: Vec4f = @splat(scores[k]);
            const value = kv + (2 * (last - k) + 1) * width;
            inline for (0..dim / 4) |l| {
                sums[l] = @mulAdd(Vec4f, loadVec4(value + l * 4), w, sums[l]);
            }
        }

        const inv_total: Vec4f = @splat(1 / total);
        inline for (0..dim / 4) |l| {
            out[l * 4 ..][0..4].* = sums[l] * inv_total;
        }
    }
}

test "Pool executes every item exactly once across run and runSplit" {
    const testing = std.testing;
    const Work = struct {
        hits: []std.atomic.Value(u32),

        pub fn execute(self: *const @This(), begin: usize, end: usize) void {
            for (begin..end) |i| _ = self.hits[i].fetchAdd(1, .monotonic);
        }
    };

    var hits: [137]std.atomic.Value(u32) = undefined;
    var pool: Pool(Work) = .{ .io = testing.io, .threads = &.{} };
    var workers: [3]std.Thread = undefined;
    try pool.start(&workers);
    defer pool.stop();

    for ([_]bool{ false, true }) |split| {
        for ([_]usize{ 1, 7, 16, 64, 137 }) |n| {
            for (hits[0..n]) |*h| h.* = .init(0);
            if (split) {
                pool.runSplit(n, 8, .{ .hits = hits[0..n] });
            } else {
                pool.run(n, 8, .{ .hits = hits[0..n] });
            }
            for (hits[0..n]) |*h| try testing.expectEqual(@as(u32, 1), h.load(.monotonic));
        }
    }
}

test "depth and attention handle linear and branching parent trees" {
    const testing = std.testing;
    try testing.expectEqual(@as(usize, 5), depth(5, null));
    const parents = [_]usize{ 0, 1, 2, 2, 4, 3 };
    try testing.expectEqual(@as(usize, 0), depth(0, &parents));
    try testing.expectEqual(@as(usize, 2), depth(3, &parents));
    try testing.expectEqual(@as(usize, 3), depth(4, &parents));
    try testing.expectEqual(@as(usize, 3), depth(5, &parents));

    // Constant value across all positions yields that exact value regardless of query/keys.
    const dim = 16;
    const seq = 4;
    var q: [dim]f32 = undefined;
    for (&q, 0..) |*v, i| v.* = @as(f32, @floatFromInt(i)) * 0.1;

    var kv: [2 * seq * dim]KV = undefined;
    for (0..seq) |p| {
        for (0..dim) |d| {
            kv[2 * p * dim + d] = @floatCast(@as(f32, @floatFromInt(p + d)) * 0.05);
            kv[(2 * p + 1) * dim + d] = @floatCast(@as(f32, @floatFromInt(d)) * 0.25 - 1.0);
        }
    }
    var out: [dim]f32 = undefined;
    attention(dim, &q, &kv, &out, seq - 1, dim, null);
    for (out, 0..) |v, d| {
        try testing.expectApproxEqAbs(@as(f32, @floatFromInt(d)) * 0.25 - 1.0, v, 1e-3);
    }
}
