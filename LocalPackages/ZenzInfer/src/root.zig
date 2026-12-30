const std = @import("std");
const session = @import("session.zig");

pub const Token = session.Token;
pub const Context = session.Context;
pub const ConversionResult = session.ConversionResult;
pub const AbortCallback = session.AbortCallback;
pub const Score = session.Score;
pub const top = session.top;
pub const Engine = session.Session(@import("inference.zig").Core);

test {
    _ = @import("gguf.zig");
    _ = @import("runtime.zig");
    _ = @import("kernels.zig");
    _ = @import("gpt2.zig");
    _ = @import("hc4.zig");
    _ = @import("model.zig");
    _ = @import("inference.zig");
    _ = @import("session.zig");
}

fn testEngine(threads: usize) !*Engine {
    return Engine.create(std.testing.allocator, std.testing.io, "models/zenz.gguf", threads, 256) catch |err| switch (err) {
        error.FileNotFound => error.SkipZigTest,
        else => err,
    };
}

test "conversion context, limits and exact logit check" {
    const testing = std.testing;
    const engine = try testEngine(4);
    defer engine.destroy();

    var buf: [256]Token = undefined;
    const ids = try engine.tokenize("\u{ee00}キョウハイイテンキデス\u{ee01}", &buf);
    try testing.expectEqualSlices(
        Token,
        &.{ 172, 120, 202, 436, 504, 400, 623, 280, 280, 367, 259, 436, 406, 271, 172, 120, 203 },
        ids,
    );

    const logits = try engine.evaluate(ids);
    try testing.expectEqual(@as(usize, 6000), logits.len);
    try testing.expectEqual(@as(Token, 490), try top(logits));
    try testing.expectApproxEqAbs(@as(f32, 20.576), logits[490], 0.5);

    const isolated = try testing.allocator.dupe(u8, try engine.convert("はし", .{}, 96));
    defer testing.allocator.free(isolated);

    try testing.expectEqualStrings("橋", try engine.convert("はし", .{ .before = "川に架かる" }, 96));
    try testing.expectEqualStrings(isolated, try engine.convert("はし", .{}, 96));
    try testing.expectEqualStrings("橋", try engine.convert("はし", .{ .before = @as([300]u8, @splat('a')) ++ "川に架かる" }, 96));

    engine.reset();
    try testing.expectEqualStrings("今日は", try engine.convert("きょうは", .{}, 96));
    try testing.expectError(error.GenerationLimit, engine.convert("きょうは", .{}, 3));
    try testing.expectEqualStrings("今日は", try engine.convert("きょうは", .{}, 4));

    try testing.expectError(error.EmptyReading, engine.convert("\r\n", .{}, 96));
    try testing.expectError(error.ContextFull, engine.convert(&@as([251]u8, @splat('a')), .{}, 96));
    try testing.expectError(error.InvalidGenerationLimit, engine.convert("き", .{}, 0));
    try testing.expectError(error.ContextFull, engine.evaluate(&.{}));
}

test "multi-batch scoring matches sequential evaluation including EOS" {
    const testing = std.testing;
    const engine = try testEngine(4);
    defer engine.destroy();

    const reading = "きょうはいいてんきです";
    const words = [_][]const u8{
        "今日はいい天気です",
        "今日は良い天気です",
        "今日",
        "京",
        "きょうはいいてんきです",
        "今日は雨だ",
        "今日はいい日",
        "今日はいい天気ですね",
    };

    var scores: [words.len]Score = undefined;
    try testing.expectError(error.EmptyCandidate, engine.score("はし", &.{""}, .{}, scores[0..1]));
    try testing.expectError(error.InvalidOutputLength, engine.score(reading, &words, .{}, scores[0..1]));

    try engine.score(reading, &words, .{}, &scores);
    try testing.expectEqual(@as(i32, 9), scores[0].matched_tokens);
    try testing.expectEqual(@as(i32, 3), scores[1].matched_tokens);
    try testing.expectEqual(@as(i32, 242), scores[1].next_token);

    var buf: [256]Token = undefined;
    const prompt = try engine.tokenize("\u{ee00}キョウハイイテンキデス\u{ee01}", &buf);

    for (words, scores) |word, score| {
        engine.reset();
        const total = prompt.len + (try engine.tokenize(word, buf[prompt.len..])).len;
        buf[total] = 3;

        var log_prob: f32 = 0;
        for (prompt.len..total + 1) |i| {
            const logits = try engine.evaluate(buf[0..i]);
            const high = logits[try top(logits)];
            var sum: f64 = 0;
            for (logits) |v| sum += @exp(@as(f64, v - high));
            log_prob += logits[buf[i]] - high - @as(f32, @floatCast(@log(sum)));
        }
        try testing.expectApproxEqAbs(log_prob, score.log_probability, 0.001);
    }

    for (1..4) |i| @memcpy(buf[i * 17 ..][0..17], prompt);
    engine.reset();
    const full = (try engine.evaluate(buf[0..68]))[490];

    engine.reset();
    _ = try engine.evaluate(buf[0..39]);
    try testing.expectApproxEqAbs(full, (try engine.evaluate(buf[0..68]))[490], 0.01);
}

test "normal IME operations allocate only during construction" {
    const testing = std.testing;
    var failing = testing.FailingAllocator.init(testing.allocator, .{});

    const engine = Engine.create(failing.allocator(), testing.io, "models/zenz.gguf", 4, 256) catch |err| switch (err) {
        error.FileNotFound => return error.SkipZigTest,
        else => return err,
    };
    defer engine.destroy();

    failing.fail_index = failing.alloc_index;
    failing.resize_fail_index = failing.resize_index;

    const readings = [_][]const u8{ "き", "きょ", "きょう", "きょうは", "きょう", "きょうは", "きょうはいい" };
    for (readings) |reading| {
        _ = try engine.convert(reading, .{}, 96);
    }

    var scores: [4]Score = undefined;
    try engine.score("はし", &.{ "箸", "橋", "端", "はし" }, .{ .before = "川に架かる" }, &scores);
    engine.reset();

    try testing.expectEqualStrings("橋", try engine.convert("はし", .{ .before = "川に架かる" }, 96));
    try testing.expect(!failing.has_induced_failure);
}

test "exact context budget, shared candidate nodes and recovery from overflow" {
    const testing = std.testing;
    const engine = Engine.create(testing.allocator, testing.io, "models/zenz.gguf", 1, 10) catch |err| switch (err) {
        error.FileNotFound => return error.SkipZigTest,
        else => return err,
    };
    defer engine.destroy();

    var scores: [3]Score = undefined;
    // Two kana and six marker tokens leave exactly two nodes.
    try engine.score("はし", &.{ "は", "はし", "はし" }, .{ .before = "長い文脈" }, &scores);
    try testing.expectEqual(scores[1], scores[2]);

    try testing.expectError(error.ContextFull, engine.score("はし", &.{ "は", "はし", "橋" }, .{}, &scores));
    try testing.expectError(error.ContextFull, engine.evaluate(&@as([11]Token, @splat(5))));
    try testing.expectEqual(@as(usize, 6000), (try engine.evaluate(&@as([10]Token, @splat(5)))).len);

    try engine.score("はし", &.{ "は", "はし", "はし" }, .{}, &scores);
    try testing.expectEqual(scores[1], scores[2]);
}

test "all reserved Zenz tags are rejected in user-provided fields" {
    const engine = try testEngine(1);
    defer engine.destroy();

    for (0xee00..0xee09) |code| {
        var tag: [3]u8 = undefined;
        _ = try std.unicode.utf8Encode(@intCast(code), &tag);
        var scores: [1]Score = undefined;

        try std.testing.expectError(error.ReservedCharacter, engine.convert(&tag, .{}, 96));
        try std.testing.expectError(error.ReservedCharacter, engine.convert("はし", .{ .before = &tag }, 96));
        try std.testing.expectError(error.ReservedCharacter, engine.convert("はし", .{ .after = &tag }, 96));
        try std.testing.expectError(error.ReservedCharacter, engine.convert("はし", .{ .profile = &tag }, 96));
        try std.testing.expectError(error.ReservedCharacter, engine.convert("はし", .{ .topic = &tag }, 96));
        try std.testing.expectError(error.ReservedCharacter, engine.convert("はし", .{ .style = &tag }, 96));
        try std.testing.expectError(error.ReservedCharacter, engine.convert("はし", .{ .preference = &tag }, 96));
        try std.testing.expectError(error.ReservedCharacter, engine.score("はし", &.{&tag}, .{}, &scores));
    }
}

test "invalid arguments and malformed GGUF files fail cleanly" {
    const testing = std.testing;
    try testing.expectError(error.InvalidThreadCount, Engine.create(testing.allocator, testing.io, "", 0, 256));
    try testing.expectError(error.UnsupportedGGUF, Engine.create(testing.allocator, testing.io, "build.zig", 1, 256));

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const header = "GGUF\x03\x00\x00\x00";
    const zero: [8]u8 = @splat(0);
    const cases = [_]struct { []const u8, anyerror }{
        .{ header, error.TruncatedGGUF },
        .{ header ++ zero ++ zero, error.NotZenz },
        .{ header ++ @as([8]u8, @splat(255)) ++ zero, error.InvalidMetadata },
        .{ header ++ zero ++ "\x01" ++ zero, error.TruncatedGGUF },
    };

    for (cases) |case| {
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "broken.gguf", .data = case[0] });
        const file = try tmp.dir.realPathFileAlloc(testing.io, "broken.gguf", testing.allocator);
        defer testing.allocator.free(file);
        try testing.expectError(case[1], Engine.create(testing.allocator, testing.io, file, 1, 256));
    }
}

test "uneven thread counts reproduce every logit across partial and full tiles" {
    const single = try testEngine(1);
    defer single.destroy();

    var ids: [33]Token = undefined;
    for (&ids, 0..) |*id, i| id.* = @intCast(400 + i);

    for ([_]usize{ 3, 5 }) |threads| {
        const multi = try testEngine(threads);
        defer multi.destroy();

        for ([_]usize{ 1, 8, 13, 16, 17, 33 }) |len| {
            single.reset();
            multi.reset();
            const expected = try single.evaluate(ids[0..len]);
            try std.testing.expectEqualSlices(f32, expected, try multi.evaluate(ids[0..len]));
        }
    }
}

test "HC4 conversion and batched scoring preserve per-branch history across cached batches" {
    const testing = std.testing;
    const path = "models/zenz-v3.5-xsmall.gguf";
    var failing = testing.FailingAllocator.init(testing.allocator, .{});
    const engine = Engine.create(failing.allocator(), testing.io, path, 4, 256) catch |err| switch (err) {
        error.FileNotFound => return error.SkipZigTest,
        else => return err,
    };
    defer engine.destroy();
    failing.fail_index = failing.alloc_index;
    failing.resize_fail_index = failing.resize_index;

    try testing.expectError(error.InvalidContext, Engine.create(testing.allocator, testing.io, path, 1, 257));
    _ = try engine.convert("きょうはいいてんきで", .{}, 96);
    try testing.expectEqualStrings("今日はいい天気です", try engine.convert("きょうはいいてんきです", .{}, 96));
    try testing.expectEqualStrings("橋", try engine.convert("はし", .{ .before = "川に架かる" }, 96));

    const single = try Engine.create(testing.allocator, testing.io, path, 1, 256);
    defer single.destroy();
    const before = "明日の朝、散歩に出かけたら、近くの川に架かる";
    const words = [_][]const u8{ "橋", "箸", "橋の", "はし", "箸の", "端" };
    var scores: [words.len]Score = undefined;
    try engine.score("はし", &words, .{ .before = before }, &scores);
    for (scores, 0..) |score, i| {
        single.reset();
        var separate: [1]Score = undefined;
        try single.score("はし", words[i..][0..1], .{ .before = before }, &separate);
        try testing.expectEqual(separate[0], score);
    }
    const ids: [65]Token = @splat(436);
    single.reset();
    _ = try engine.evaluate(ids[0..31]);
    try testing.expectEqualSlices(f32, try single.evaluate(&ids), try engine.evaluate(&ids));
    try testing.expect(!failing.has_induced_failure);
}

test "right context, condition tags and long ASCII context budget split" {
    const testing = std.testing;
    const engine = try testEngine(4);
    defer engine.destroy();

    _ = try engine.convert("はし", .{
        .before = "川に",
        .after = "を渡る",
        .profile = "エンジニア",
        .topic = "技術",
        .style = "です・ます",
        .preference = "簡潔",
    }, 32);

    // Long ASCII `before` must not overflow scratch or starve `after`.
    const long_ascii = @as([1200]u8, @splat('a'));
    _ = try engine.convert("はし", .{
        .before = &long_ascii,
        .after = "を渡る" ++ long_ascii,
    }, 32);
    try testing.expectEqualStrings("橋", try engine.convert("はし", .{
        .before = long_ascii ++ "川に",
        .after = "を渡る",
    }, 32));
}

test "abort callback cancels mid-conversion and preserves KV consistency" {
    const testing = std.testing;
    const engine = try testEngine(4);
    defer engine.destroy();

    const State = struct {
        calls: usize = 0,
        limit: usize,

        fn cb(ptr: ?*anyopaque) callconv(.c) bool {
            const self: *@This() = @ptrCast(@alignCast(ptr.?));
            self.calls += 1;
            return self.calls >= self.limit;
        }
    };

    var st: State = .{ .limit = 2 };
    engine.setAbortCallback(State.cb, &st);
    try testing.expectError(error.Cancelled, engine.convert("きょうはいいてんきです", .{}, 96));
    try testing.expect(st.calls >= 2);

    // Clearing the callback allows normal conversion without poisoning KV cache.
    engine.setAbortCallback(null, null);
    try testing.expectEqualStrings("今日はいい天気です", try engine.convert("きょうはいいてんきです", .{}, 96));
}

test "cancelling at any layer leaves later results unchanged" {
    const testing = std.testing;
    const engine = try testEngine(4);
    defer engine.destroy();

    const State = struct {
        calls: usize = 0,
        limit: usize,

        fn cb(ptr: ?*anyopaque) callconv(.c) bool {
            const self: *@This() = @ptrCast(@alignCast(ptr.?));
            self.calls += 1;
            return self.calls >= self.limit;
        }
    };

    for (1..60) |limit| {
        var st: State = .{ .limit = limit };
        engine.setAbortCallback(State.cb, &st);
        if (engine.convert("きょうはいいてんきです", .{ .before = "川に架かる" }, 96)) |_| {} else |err| {
            try testing.expectEqual(error.Cancelled, err);
        }
        engine.setAbortCallback(null, null);
        try testing.expectEqualStrings("今日はいい天気です", try engine.convert("きょうはいいてんきです", .{}, 96));
    }
}

test "convertWithScore matches score on cold, warm-after-convert, and cached hits" {
    const testing = std.testing;
    const engine = try testEngine(4);
    defer engine.destroy();

    // Cold convertWithScore matches score().
    const conv = try engine.convertWithScore("きょうはいいてんきです", .{}, 96);
    try testing.expectEqualStrings("今日はいい天気です", conv.text);

    var score_buf: [1]Score = undefined;
    try engine.score("きょうはいいてんきです", &.{conv.text}, .{}, &score_buf);
    try testing.expectApproxEqAbs(score_buf[0].log_probability, conv.log_probability, 0.01);

    // Cached convertWithScore hit returns the exact same log_probability.
    const conv_cached = try engine.convertWithScore("きょうはいいてんきです", .{}, 96);
    try testing.expectEqualStrings("今日はいい天気です", conv_cached.text);
    try testing.expectApproxEqAbs(conv.log_probability, conv_cached.log_probability, 0.0001);

    // Warm-after-convert() computes score via draft verification and matches score().
    const ctx: Context = .{ .before = "川に架かる" };
    try testing.expectEqualStrings("橋", try engine.convert("はし", ctx, 96));
    const scored_after_convert = try engine.convertWithScore("はし", ctx, 96);
    try testing.expectEqualStrings("橋", scored_after_convert.text);
    try engine.score("はし", &.{"橋"}, ctx, &score_buf);
    try testing.expectApproxEqAbs(score_buf[0].log_probability, scored_after_convert.log_probability, 0.01);
}

test "fuzz IME tokenizer, convert, and score on arbitrary inputs" {
    const engine = testEngine(1) catch |err| switch (err) {
        error.SkipZigTest => return error.SkipZigTest,
        else => return err,
    };
    defer engine.destroy();

    const FuzzContext = struct {
        engine: *Engine,

        fn testOne(self: @This(), smith: *std.testing.Smith) anyerror!void {
            var buf: [128]u8 = undefined;
            const input = buf[0..smith.slice(&buf)];
            var tok_buf: [64]Token = undefined;
            _ = self.engine.tokenize(input, &tok_buf) catch {};

            const split = input.len / 2;
            const reading = input[0..split];
            const before = input[split..];
            if (self.engine.convert(reading, .{ .before = before }, 8)) |text| {
                try std.testing.expect(std.unicode.utf8ValidateSlice(text));
            } else |_| {}

            var scores: [1]Score = undefined;
            self.engine.score(reading, &.{before}, .{}, &scores) catch {};
        }
    };

    try std.testing.fuzz(FuzzContext{ .engine = engine }, FuzzContext.testOne, .{
        .corpus = &.{
            "",
            "はし川に架かる",
            "きょう\u{ee00}あ",
            "\xff\xfe\xed\xa0\x80",
            "𠮷野家🍎と髙﨑😀",
            "キョウ１ Ａ\r\n",
        },
    });
}
