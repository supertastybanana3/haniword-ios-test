const std = @import("std");
const builtin = @import("builtin");
const gguf = @import("gguf.zig");
const gpt2 = @import("gpt2.zig");
const hc4 = @import("hc4.zig");

const Io = std.Io;
const Allocator = std.mem.Allocator;
const unicode = std.unicode;

pub const Token = gguf.Token;
pub const eos_token = gguf.eos_token;

// GPT-2 maps individual bytes to printable Unicode code points.
fn decodePiece(allocator: Allocator, piece: []const u8) ![]const u8 {
    const table = comptime blk: {
        @setEvalBranchQuota(2000);
        var bytes: [324]?u8 = @splat(null);
        var extra: usize = 256;
        for (0..256) |b| {
            if ((b >= 33 and b <= 126) or (b >= 161 and b <= 172) or b >= 174) {
                bytes[b] = b;
            } else {
                bytes[extra] = b;
                extra += 1;
            }
        }
        break :blk bytes;
    };

    if (piece.len == 0 or piece.len > 32) return error.BadVocab;

    var iter = (try unicode.Utf8View.init(piece)).iterator();
    var buf: [32]u8 = undefined;
    var len: usize = 0;

    while (iter.nextCodepoint()) |cp| {
        if (cp >= table.len) return error.BadVocab;
        buf[len] = table[cp] orelse return error.BadVocab;
        len += 1;
    }

    return allocator.dupe(u8, buf[0..len]);
}

pub const Model = struct {
    map: Io.File.MemoryMap,
    context: usize,
    weights: union(enum) { gpt2: gpt2.Weights, hc4: hc4.Weights },
    pieces: []const []const u8,
    ids: std.StringHashMap(Token),
    ascii_ids: [128]?Token = @splat(null),
    kana_ids: [256]?Token = @splat(null),
    markers: [8][3]Token,

    /// Loads a Zenz GGUF model. The caller owns the arena; all weights point
    /// directly into the read-only memory mapping.
    pub fn load(allocator: Allocator, io: Io, path: []const u8) !Model {
        if (builtin.cpu.arch.endian() != .little) return error.UnsupportedEndian;

        const file = try Io.Dir.cwd().openFile(io, path, .{});
        defer file.close(io);

        const len = std.math.cast(usize, try file.length(io)) orelse return error.FileTooLarge;
        if (len < 24) return error.TruncatedGGUF;

        var map = try file.createMemoryMap(io, .{
            .len = len,
            .protection = .{ .read = true },
            .populate = false,
        });
        errdefer map.destroy(io);

        var reader: gguf.Reader = .{ .rest = map.memory };
        if (try reader.get(u32) != gguf.magic or try reader.get(u32) != gguf.version) {
            return error.UnsupportedGGUF;
        }

        const tensor_count = try reader.get(u64);
        const meta_count = try reader.get(u64);
        if (tensor_count > 1024 or meta_count > 1024) return error.InvalidMetadata;

        var meta = gguf.Meta.init(allocator);
        var arch: []const u8 = "";
        var is_japanese = false;
        var ids = std.StringHashMap(Token).init(allocator);
        var pieces: [][]const u8 = &.{};

        for (0..@intCast(meta_count)) |_| {
            const key = try reader.readString();
            const kind = try reader.get(u32);

            if (std.mem.eql(u8, key, "tokenizer.ggml.tokens")) {
                if (pieces.len != 0 or kind != gguf.MetaType.array or try reader.get(u32) != gguf.MetaType.string) {
                    return error.BadVocab;
                }
                const vocab_len = try reader.get(u64);
                if (vocab_len <= 4 or vocab_len > 65536) return error.BadVocab;

                pieces = try allocator.alloc([]const u8, @intCast(vocab_len));
                try ids.ensureTotalCapacity(@intCast(vocab_len));

                for (pieces, 0..) |*piece, token_id| {
                    piece.* = try decodePiece(allocator, try reader.readString());
                    const entry = ids.getOrPutAssumeCapacity(piece.*);
                    if (entry.found_existing) return error.DuplicateToken;
                    entry.value_ptr.* = @intCast(token_id);
                }
            } else if (kind == gguf.MetaType.string and std.mem.eql(u8, key, "general.architecture")) {
                arch = try reader.readString();
            } else if (kind == gguf.MetaType.string and std.mem.eql(u8, key, "tokenizer.ggml.pre")) {
                is_japanese = std.mem.eql(u8, try reader.readString(), "gpt2-small-japanese-char");
            } else if (kind == gguf.MetaType.u32_val) {
                try meta.u32s.put(key, try reader.get(u32));
            } else if (kind == gguf.MetaType.f32_val) {
                try meta.f32s.put(key, try reader.get(f32));
            } else {
                try reader.skip(kind, 1);
            }
        }

        const is_hc4 = std.mem.eql(u8, arch, "zenz-hc4");
        if ((!is_hc4 and !std.mem.eql(u8, arch, "gpt2")) or !is_japanese or pieces.len <= 4 or !std.mem.eql(u8, pieces[eos_token], "</s>")) {
            return error.NotZenz;
        }

        const context_len = meta.getU32(if (is_hc4) "zenz-hc4.context_length" else "gpt2.context_length") orelse 0;
        if (context_len == 0 or context_len > 4096) return error.UnsupportedDimensions;

        const alignment = meta.getU32("general.alignment") orelse 32;
        if (alignment < 4 or alignment > 4096 or !std.math.isPowerOfTwo(alignment)) {
            return error.BadAlignment;
        }

        var tensor_entries = std.StringHashMap(gguf.TensorInfo).init(allocator);
        try tensor_entries.ensureTotalCapacity(@intCast(tensor_count));

        for (0..@intCast(tensor_count)) |_| {
            const name = try reader.readString();
            const dims = try reader.get(u32);
            if (dims != 1 and dims != 2 and !(is_hc4 and dims == 3)) return error.BadTensorShape;

            const entry = tensor_entries.getOrPutAssumeCapacity(name);
            if (entry.found_existing) return error.DuplicateTensor;

            entry.value_ptr.* = .{
                .cols = try reader.get(u64),
                .rows = if (dims == 1) 1 else try reader.get(u64),
                .planes = if (dims == 3) try reader.get(u64) else 1,
                .kind = try reader.get(u32),
                .offset = try reader.get(u64),
            };
        }

        const consumed = len - reader.rest.len;
        _ = try reader.take((alignment - consumed % alignment) % alignment);

        const tensors: gguf.TensorTable = .{
            .entries = tensor_entries,
            .data = reader.rest,
            .alignment = alignment,
        };

        var model: Model = .{
            .map = map,
            .context = context_len,
            .pieces = pieces,
            .ids = ids,
            .markers = undefined,
            .weights = undefined,
        };

        for (pieces, 0..) |piece, token_id| {
            const id: Token = @intCast(token_id);
            if (piece.len == 1 and piece[0] < 0x80) {
                model.ascii_ids[piece[0]] = id;
            } else if (piece.len == 3 and piece[0] == 0xe3) {
                if (unicode.utf8Decode3(piece[0..3].*)) |cp| {
                    if (cp >= 0x3000 and cp <= 0x30ff) {
                        model.kana_ids[cp - 0x3000] = id;
                    }
                } else |_| {}
            }
        }

        const marker_tags = [_][]const u8{
            "\u{ee00}", // reading
            "\u{ee01}", // output
            "\u{ee02}", // left context (before)
            "\u{ee03}", // profile
            "\u{ee04}", // topic
            "\u{ee05}", // style
            "\u{ee06}", // preference
            "\u{ee07}", // right context (after)
        };
        for (marker_tags, &model.markers) |tag, *marker| {
            if (try model.encode(tag, marker, .raw) != 3) return error.BadMarkers;
        }

        model.weights = if (is_hc4)
            .{ .hc4 = try hc4.Weights.load(allocator, tensors, meta, pieces.len, model.markers[1]) }
        else
            .{ .gpt2 = try gpt2.Weights.load(allocator, tensors, meta, pieces.len, context_len) };

        return model;
    }

    pub fn encode(self: *const Model, text: []const u8, dest: []Token, mode: enum { raw, kana, text }) !usize {
        var iter = (try unicode.Utf8View.init(text)).iterator();
        var used: usize = 0;

        while (iter.nextCodepointSlice()) |raw| {
            if (raw.len == 1) {
                const b = raw[0];
                if (mode == .raw) {
                    if (used == dest.len) return error.ContextFull;
                    dest[used] = self.ascii_ids[b] orelse return error.UnknownByte;
                    used += 1;
                    continue;
                }
                if (b == '\n' or b == '\r') continue;
                if (b == ' ') {
                    if (used == dest.len) return error.ContextFull;
                    if (self.kana_ids[0]) |id| {
                        dest[used] = id;
                        used += 1;
                        continue;
                    }
                } else if (self.ascii_ids[b]) |id| {
                    if (used == dest.len) return error.ContextFull;
                    dest[used] = id;
                    used += 1;
                    continue;
                }
            }

            var ch = raw;
            var buf: [4]u8 = undefined;

            if (mode != .raw) {
                const cp = try unicode.utf8Decode(raw);
                const normalized = switch (cp) {
                    0xee00...0xee08 => return error.ReservedCharacter,
                    '\n', '\r' => continue,
                    ' ' => 0x3000,
                    0xff01...0xff5e => cp - 0xfee0,
                    0x3041...0x3096 => if (mode == .kana) cp + 0x60 else cp,
                    else => cp,
                };
                if (normalized < 0x80) {
                    if (self.ascii_ids[normalized]) |id| {
                        if (used == dest.len) return error.ContextFull;
                        dest[used] = id;
                        used += 1;
                        continue;
                    }
                } else if (normalized >= 0x3000 and normalized <= 0x30ff) {
                    if (self.kana_ids[normalized - 0x3000]) |id| {
                        if (used == dest.len) return error.ContextFull;
                        dest[used] = id;
                        used += 1;
                        continue;
                    }
                }
                if (normalized != cp) {
                    ch = buf[0..try unicode.utf8Encode(normalized, &buf)];
                }
            } else if (raw.len == 3 and raw[0] == 0xe3) {
                if (unicode.utf8Decode3(raw[0..3].*)) |cp| {
                    if (cp >= 0x3000 and cp <= 0x30ff) {
                        if (self.kana_ids[cp - 0x3000]) |id| {
                            if (used == dest.len) return error.ContextFull;
                            dest[used] = id;
                            used += 1;
                            continue;
                        }
                    }
                } else |_| {}
            }

            if (used == dest.len) return error.ContextFull;

            if (self.ids.get(ch)) |id| {
                dest[used] = id;
                used += 1;
                continue;
            }

            // Merge partial bytes by vocabulary rank within one Unicode scalar.
            var cuts = [_]usize{ 0, 1, 2, 3, 4 };
            var part_count = ch.len;

            while (part_count > 1) : (part_count -= 1) {
                var best_rank: usize = self.pieces.len;
                var merge_at: usize = 0;

                for (1..part_count) |i| {
                    const id = self.ids.get(ch[cuts[i - 1]..cuts[i + 1]]) orelse continue;
                    if (id < best_rank) {
                        best_rank = id;
                        merge_at = i;
                    }
                }

                if (merge_at == 0) break;
                std.mem.copyForwards(usize, cuts[merge_at..part_count], cuts[merge_at + 1 .. part_count + 1]);
            }

            if (part_count > dest.len - used) return error.ContextFull;

            for (0..part_count) |i| {
                dest[used + i] = self.ids.get(ch[cuts[i]..cuts[i + 1]]) orelse return error.UnknownByte;
            }
            used += part_count;
        }

        return used;
    }

    pub fn kana(self: *const Model, id: Token) ?Token {
        const piece = self.pieces[id];
        if (piece.len != 3 or piece[0] != 0xe3) return null;

        const cp = unicode.utf8Decode3(piece[0..3].*) catch return null;
        if (cp < 0x30a1 or cp > 0x30f6) return null;

        return self.kana_ids[cp - 0x60 - 0x3000];
    }
};

test "Zenz vocabulary, normalization and control tokens" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const io = std.testing.io;
    var model = Model.load(arena.allocator(), io, "models/zenz.gguf") catch |err| switch (err) {
        error.FileNotFound => return error.SkipZigTest,
        else => return err,
    };
    defer model.map.destroy(io);

    var ids: [32]Token = undefined;
    var raw: [32]Token = undefined;
    const n = try model.encode("きょう１ Ａ\n", &ids, .kana);
    const k = try model.encode("キョウ1　A", &raw, .raw);

    try std.testing.expectEqualSlices(Token, raw[0..k], ids[0..n]);
    try std.testing.expectEqualSlices(Token, &.{ 172, 120, 202 }, &model.markers[0]);
    try std.testing.expectError(error.ReservedCharacter, model.encode("あ\u{ee01}", &ids, .kana));
    try std.testing.expectError(error.InvalidUtf8, model.encode("\xed\xa0\x80", &ids, .kana));
}

test "GPT-2 byte alphabet and invalid vocabulary entries" {
    const testing = std.testing;
    const decoded = try decodePiece(testing.allocator, "ĠAĊ");
    defer testing.allocator.free(decoded);

    try testing.expectEqualStrings(" A\n", decoded);
    for ([_][]const u8{ "", " ", "あ", &@as([33]u8, @splat('a')) }) |bad| {
        try testing.expectError(error.BadVocab, decodePiece(testing.allocator, bad));
    }
    try testing.expectError(error.InvalidUtf8, decodePiece(testing.allocator, "\xf0\x80"));
}

test "fuzz decodePiece handles arbitrary byte sequences without panicking" {
    const Context = struct {
        fn testOne(_: @This(), smith: *std.testing.Smith) anyerror!void {
            var buf: [64]u8 = undefined;
            const input = buf[0..smith.slice(&buf)];
            if (decodePiece(std.testing.allocator, input)) |decoded| {
                std.testing.allocator.free(decoded);
            } else |_| {}
        }
    };
    try std.testing.fuzz(Context{}, Context.testOne, .{
        .corpus = &.{ "", "ĠAĊ", "\xff\xfe", "あ", "hello", "\xed\xa0\x80" },
    });
}
