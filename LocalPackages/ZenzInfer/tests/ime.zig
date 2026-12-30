// The same public-API tests run against ZenzInfer and the two llama.cpp builds.
const std = @import("std");
const testing = std.testing;
const zenz = @import("zenzinfer");

const ModelCase = struct {
    path: []const u8,
    context: usize,
};

const model_cases = [_]ModelCase{
    .{ .path = "models/zenz.gguf", .context = 512 },
    .{ .path = "models/zenz-v3.5-xsmall.gguf", .context = 256 },
};

fn openEngine(case: ModelCase) !?*zenz.Engine {
    const threads = if (@hasDecl(zenz, "test_threads")) zenz.test_threads else 4;
    return zenz.Engine.create(testing.allocator, testing.io, case.path, threads, case.context) catch |err| switch (err) {
        error.FileNotFound => null,
        else => err,
    };
}

// Use only the raw model interface. No drafts, recent conversions or tree scoring.
fn greedyConvert(engine: *zenz.Engine, reading: []const u8, out: []u8) ![]const u8 {
    engine.reset();
    var prompt: [256]u8 = undefined;
    var ids: [128]zenz.Token = undefined;

    const text = try std.fmt.bufPrint(&prompt, "\u{ee00}{s}\u{ee01}", .{reading});
    const prompt_len = (try engine.tokenize(text, &ids)).len;

    var used: usize = 0;
    for (prompt_len..ids.len) |i| {
        const next = try zenz.top(try engine.evaluate(ids[0..i]));
        if (next < 4) return out[0..used];

        ids[i] = next;
        const bytes = try engine.piece(next);
        if (used + bytes.len > out.len) return error.OutputTooLong;
        @memcpy(out[used..][0..bytes.len], bytes);
        used += bytes.len;
    }

    return error.NoTerminator;
}

test "draft corrections, replacements, eviction and retyping agree with uncached greedy" {
    var ran: usize = 0;
    for (model_cases) |case| {
        const engine = (try openEngine(case)) orelse continue;
        defer engine.destroy();
        ran += 1;

        const trace = [_][]const u8{
            "オ",
            "オツ",
            "オツカ",
            "オツカレ",
            "オツカレサ",
            "オツカレサマ",
            "キョウ",
            "キョウハ",
            "キョウハイイ",
            "キョウハイイテ",
            "キョウハイイテン",
            "キョウハイイテンキデス",
            "キョウハアメデス",
            "キョウハアメ",
            "キョウハアメデス",
            "オツカレ",
        };

        var results: [trace.len][128]u8 = undefined;
        var lengths: [trace.len]usize = undefined;

        for (trace, &results, &lengths) |reading, *buf, *len| {
            const text = try engine.convert(reading, .{}, 96);
            @memcpy(buf[0..text.len], text);
            len.* = text.len;
        }

        for (trace, &results, lengths) |reading, *buf, len| {
            var tmp: [128]u8 = undefined;
            const expected = try greedyConvert(engine, reading, &tmp);
            try testing.expectEqualStrings(expected, buf[0..len]);
        }
    }
    if (ran == 0) return error.SkipZigTest;
}

test "branches match separate candidate scores after a warm prefix, reordering and deletion" {
    var ran: usize = 0;
    for (model_cases) |case| {
        const engine = (try openEngine(case)) orelse continue;
        defer engine.destroy();
        ran += 1;

        const words = [_][]const u8{ "橋", "箸", "端", "はし", "橋", "橋を", "橋の" };
        var reference: [words.len]zenz.Score = undefined;

        for (0..reference.len) |i| {
            engine.reset();
            try engine.score("はし", words[i .. i + 1], .{ .before = "川に架かる" }, reference[i .. i + 1]);
        }

        var ids: [64]zenz.Token = undefined;
        // b11719's repacked CPU kernels vary with batch shape. Keep exact predictions and ordering.
        const tolerance: f32 = if (@hasDecl(zenz, "repackEnabled") and zenz.repackEnabled()) 0.1 else 0.001;
        const orders = [_][4]usize{
            .{ 0, 1, 2, 3 },
            .{ 6, 0, 5, 1 },
            .{ 5, 0, 4, 6 },
            .{ 3, 2, 1, 0 },
        };

        for (orders) |order| {
            _ = try engine.evaluate(try engine.tokenize("\u{ee02}川に架かる\u{ee00}ハ\u{ee01}", &ids));

            var batch: [4][]const u8 = undefined;
            for (&batch, order) |*word, i| word.* = words[i];

            var scores: [4]zenz.Score = undefined;
            try engine.score("はし", &batch, .{ .before = "川に架かる" }, &scores);

            for (scores, order) |score, i| {
                try testing.expectEqual(reference[i].matched_tokens, score.matched_tokens);
                try testing.expectEqual(reference[i].next_token, score.next_token);
                try testing.expectApproxEqAbs(reference[i].log_probability, score.log_probability, tolerance);

                for (scores, order) |other, j| {
                    const order_ref = std.math.order(reference[i].log_probability, reference[j].log_probability);
                    try testing.expectEqual(order_ref, std.math.order(score.log_probability, other.log_probability));
                }
            }
        }

        try testing.expectEqualStrings("橋", try engine.convert("はし", .{ .before = "川に架かる" }, 96));
        try testing.expectEqualStrings("日本語", try engine.convert("にほんご", .{}, 96));
    }
    if (ran == 0) return error.SkipZigTest;
}

test "invalid input and generation failure do not poison subsequent KV reuse" {
    var ran: usize = 0;
    for (model_cases) |case| {
        const engine = (try openEngine(case)) orelse continue;
        defer engine.destroy();
        ran += 1;

        try testing.expectEqualStrings("今日", try engine.convert("きょう", .{}, 96));
        try testing.expectError(error.GenerationLimit, engine.convert("きょうはいいてんきです", .{}, 2));
        try testing.expectError(error.InvalidToken, engine.evaluate(&.{6000}));

        var results: [1]zenz.Score = undefined;
        try testing.expectError(error.ReservedCharacter, engine.score("はし", &.{"\u{ee08}"}, .{}, &results));
        try testing.expectError(error.InvalidUtf8, engine.convert("はし", .{ .before = "\xf0\x80" }, 96));

        try testing.expectEqualStrings("今日はいい天気です", try engine.convert("きょうはいいてんきです", .{}, 96));
        try testing.expectEqualStrings("今日", try engine.convert("キョウ", .{}, 3));
        try testing.expectError(error.GenerationLimit, engine.convert("キョウ", .{}, 2));
    }
    if (ran == 0) return error.SkipZigTest;
}

test "token pieces round-trip partial UTF-8 bytes, kana, emoji and uncommon kanji" {
    var ran: usize = 0;
    for (model_cases) |case| {
        const engine = (try openEngine(case)) orelse continue;
        defer engine.destroy();
        ran += 1;

        var tokens: [64]zenz.Token = undefined;
        const text = "𠮷野家🍎と髙﨑😀";
        const ids = try engine.tokenize(text, &tokens);
        try testing.expect(ids.len > try std.unicode.utf8CountCodepoints(text));

        var offset: usize = 0;
        for (ids) |id| {
            const piece = try engine.piece(id);
            try testing.expectEqualSlices(u8, text[offset..][0..piece.len], piece);
            offset += piece.len;
        }

        try testing.expectEqual(text.len, offset);
        try testing.expectError(error.InvalidToken, engine.piece(6000));
        try testing.expectError(error.ContextFull, engine.tokenize("𠮷", tokens[0..3]));

        for ([_][]const u8{ "\xc0\xaf", "\xed\xa0\x80", "\xe3\x81", "\xf4\x90\x80\x80" }) |bad| {
            try testing.expectError(error.InvalidUtf8, engine.tokenize(bad, &tokens));
        }
    }
    if (ran == 0) return error.SkipZigTest;
}

test "warm evaluation at a microbatch boundary preserves the next prediction" {
    var ran: usize = 0;
    for (model_cases) |case| {
        const engine = (try openEngine(case)) orelse continue;
        defer engine.destroy();
        ran += 1;

        var ids: [130]zenz.Token = undefined;
        for (&ids, 0..) |*id, i| id.* = @intCast(100 + i);

        for ([_]usize{ 31, 32, 33, 63, 64, 65, 127 }) |cut| {
            engine.reset();
            const expected = try zenz.top(try engine.evaluate(&ids));

            engine.reset();
            _ = try engine.evaluate(ids[0..cut]);
            try testing.expectEqual(expected, try zenz.top(try engine.evaluate(&ids)));
            ids[cut - 1] += 1;
        }
    }
    if (ran == 0) return error.SkipZigTest;
}
