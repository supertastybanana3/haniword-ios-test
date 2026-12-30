const std = @import("std");
const c = @import("zenzinfer.h");
const testing = std.testing;
const expect = testing.expect;

const model_paths = [_][*c]const u8{
    "models/zenz.gguf",
    "models/zenz-v3.5-xsmall.gguf",
};

fn openC(path: [*c]const u8, threads: usize) !?*c.zenz_engine {
    var engine: ?*c.zenz_engine = null;
    if (c.zenz_open(path, threads, 256, &engine)) |err| {
        if (std.mem.eql(u8, std.mem.span(err), "FileNotFound")) return null;
        return error.OpenFailed;
    }
    return engine;
}

test "C ABI conversion, top-k, context, scoring and stack/heap candidate buffers" {
    var ran: usize = 0;
    for (model_paths) |path| {
        const engine = (try openC(path, 4)) orelse continue;
        defer c.zenz_close(engine);
        ran += 1;

        var text: [*c]const u8 = null;
        try expect(c.zenz_convert(engine, "きょう", null, 96, &text) == null);
        try testing.expectEqualStrings("今日", std.mem.span(text));

        c.zenz_reset(engine);

        const ctx = c.zenz_context_t{
            .before = "川に架かる",
            .after = null,
            .profile = null,
            .topic = null,
            .style = null,
            .preference = null,
        };
        const words = [_][*c]const u8{ "箸", "端", "橋" };
        var scores: [3]c.zenz_score_t = undefined;
        try expect(c.zenz_score(engine, "はし", &ctx, &words, words.len, &scores) == null);
        try expect(scores[2].log_probability > scores[0].log_probability);
        try expect(scores[2].log_probability > scores[1].log_probability);
        try expect(scores[2].next_token == 3 and scores[2].matched_tokens == 1);

        // Right context + metadata tags accepted cleanly.
        const full_ctx = c.zenz_context_t{
            .before = "川に",
            .after = "を渡る",
            .profile = "開発者",
            .topic = "技術",
            .style = "です・ます",
            .preference = "簡潔",
        };
        try expect(c.zenz_convert(engine, "はし", &full_ctx, 32, &text) == null);

        // Low-level metadata, tokenizer, piece, and logit evaluation APIs.
        try expect(c.zenz_vocab_size(engine) == 6000);
        try expect(c.zenz_vocab_size(null) == 0);
        try expect(c.zenz_context_size(engine) == 256);
        try expect(c.zenz_context_size(null) == 0);

        var scored_text: [*c]const u8 = null;
        var log_prob: f32 = 0;
        try expect(c.zenz_convert_with_score(engine, "はし", &ctx, 96, &scored_text, &log_prob) == null);
        try testing.expectEqualStrings("橋", std.mem.span(scored_text));
        try testing.expectApproxEqAbs(scores[2].log_probability, log_prob, 0.02);

        var tok_buf: [64]u16 = undefined;
        var tok_count: usize = 0;
        try expect(c.zenz_tokenize(engine, "\u{ee00}ハシ\u{ee01}", &tok_buf, tok_buf.len, &tok_count) == null);
        try expect(tok_count > 0);

        var piece_bytes: [*c]const u8 = null;
        var piece_len: usize = 0;
        try expect(c.zenz_piece(engine, @intCast(scores[2].next_token), &piece_bytes, &piece_len) == null);
        try testing.expectEqualStrings("</s>", piece_bytes[0..piece_len]);

        var logits_ptr: [*c]const f32 = null;
        var vocab_out: usize = 0;
        try expect(c.zenz_evaluate(engine, &tok_buf, tok_count, &logits_ptr, &vocab_out) == null);
        try expect(vocab_out == 6000 and logits_ptr != null);

        // Abort callback interrupts conversion and recovers cleanly when cleared.
        const AbortCtx = struct {
            aborted: bool = true,
            fn cb(data: ?*anyopaque) callconv(.c) bool {
                const self: *@This() = @ptrCast(@alignCast(data.?));
                return self.aborted;
            }
        };
        var abort_ctx: AbortCtx = .{};
        c.zenz_set_abort_callback(engine, AbortCtx.cb, &abort_ctx);
        const cancel_err = c.zenz_convert(engine, "きょうはいいてんきです", null, 96, &text);
        try expect(cancel_err != null and text == null);
        try testing.expectEqualStrings("Cancelled", std.mem.span(cancel_err));

        c.zenz_set_abort_callback(engine, null, null);
        c.zenz_set_abort_callback(null, null, null);
        try expect(c.zenz_convert(engine, "きょう", null, 96, &text) == null);
        try testing.expectEqualStrings("今日", std.mem.span(text));

        // Exercise both the stack buffer (<= 64) and heap allocation (> 64) paths.
        try expect(c.zenz_convert(engine, "はし", &ctx, 96, &text) == null);
        try expect(c.zenz_score(engine, "はし", null, null, 0, null) == null);

        var many_words: [257][*c]const u8 = @splat("橋");
        var many_scores: [258]c.zenz_score_t = undefined;
        for ([_]usize{ 1, 64, 65, 257 }) |n| {
            many_scores[n].next_token = -99;
            try expect(c.zenz_score(engine, "はし", &ctx, &many_words, n, &many_scores) == null);
            try expect(many_scores[n].next_token == -99);
            for (many_scores[0..n]) |score| {
                try expect(score.log_probability == many_scores[0].log_probability);
                try expect(score.matched_tokens == 1 and score.next_token == 3);
            }
        }
        try testing.expectEqualStrings("橋", std.mem.span(text));
    }
    if (ran == 0) return error.SkipZigTest;
}

test "C ABI argument validation and error recovery" {
    var handle: ?*c.zenz_engine = null;
    try expect(c.zenz_open("models/zenz.gguf", 4, 256, null) != null);
    try expect(c.zenz_open(null, 4, 256, &handle) != null and handle == null);

    const err = c.zenz_open("models/zenz.gguf", 0, 256, &handle);
    try expect(err != null and handle == null);
    try testing.expectEqualStrings("InvalidThreadCount", std.mem.span(err));

    var out: [*c]const u8 = "stale";
    try expect(c.zenz_convert(null, "はし", null, 96, &out) != null and out == null);
    try expect(c.zenz_convert(null, null, null, 0, null) != null);
    try expect(c.zenz_score(null, "はし", null, null, 0, null) != null);
    c.zenz_reset(null);
    c.zenz_close(null);

    var ran: usize = 0;
    for (model_paths) |path| {
        const engine = (try openC(path, 2)) orelse continue;
        defer c.zenz_close(engine);
        ran += 1;

        var words: [65][*c]const u8 = @splat("橋");
        var scores: [65]c.zenz_score_t = undefined;
        words[64] = null;

        try expect(c.zenz_score(engine, "はし", null, &words, 65, &scores) != null);
        try expect(c.zenz_score(engine, "はし", null, &words, 1, null) != null);
        try expect(c.zenz_convert(engine, "\xff", null, 96, &out) != null and out == null);
        try expect(c.zenz_convert(engine, null, null, 96, &out) != null and out == null);
        try expect(c.zenz_convert(engine, "きょう", null, 1, &out) != null and out == null);

        try expect(c.zenz_convert(engine, "きょう", null, 96, &out) == null);
        try testing.expectEqualStrings("今日", std.mem.span(out));
    }
    if (ran == 0) return error.SkipZigTest;
}
