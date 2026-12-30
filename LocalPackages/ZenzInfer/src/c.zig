const std = @import("std");
const zenz = @import("zenzinfer");

const Engine = zenz.Engine;
const CString = ?[*:0]const u8;
const allocator = std.heap.c_allocator;

pub const CContext = extern struct {
    before: CString = null,
    after: CString = null,
    profile: CString = null,
    topic: CString = null,
    style: CString = null,
    preference: CString = null,
};

fn toContext(raw: ?*const CContext) zenz.Context {
    const c = raw orelse return .{};
    return .{
        .before = if (c.before) |s| std.mem.span(s) else "",
        .after = if (c.after) |s| std.mem.span(s) else "",
        .profile = if (c.profile) |s| std.mem.span(s) else "",
        .topic = if (c.topic) |s| std.mem.span(s) else "",
        .style = if (c.style) |s| std.mem.span(s) else "",
        .preference = if (c.preference) |s| std.mem.span(s) else "",
    };
}

export fn zenz_open(path: CString, threads: usize, context: usize, out: ?*?*Engine) CString {
    const handle = out orelse return "InvalidArgument";
    handle.* = null;

    const file_path = path orelse return "InvalidArgument";
    const io = std.Io.Threaded.global_single_threaded.io();
    handle.* = Engine.create(allocator, io, std.mem.span(file_path), threads, context) catch |err| {
        return @errorName(err);
    };
    return null;
}

export fn zenz_close(engine: ?*Engine) void {
    if (engine) |e| e.destroy();
}

export fn zenz_reset(engine: ?*Engine) void {
    if (engine) |e| e.reset();
}

export fn zenz_set_abort_callback(engine: ?*Engine, callback: ?zenz.AbortCallback, user_data: ?*anyopaque) void {
    if (engine) |e| e.setAbortCallback(callback, user_data);
}

export fn zenz_vocab_size(engine: ?*const Engine) usize {
    return if (engine) |e| e.vocabSize() else 0;
}

export fn zenz_context_size(engine: ?*const Engine) usize {
    return if (engine) |e| e.contextSize() else 0;
}

export fn zenz_convert(
    engine: ?*Engine,
    reading: CString,
    ctx: ?*const CContext,
    max_tokens: usize,
    out: ?*CString,
) CString {
    const result = out orelse return "InvalidArgument";
    result.* = null;

    const e = engine orelse return "InvalidArgument";
    const input = reading orelse return "InvalidArgument";

    const text = e.convert(std.mem.span(input), toContext(ctx), max_tokens) catch |err| {
        return @errorName(err);
    };
    if (std.mem.findScalar(u8, text, 0) != null) return "EmbeddedNul";

    result.* = text.ptr;
    return null;
}

export fn zenz_convert_with_score(
    engine: ?*Engine,
    reading: CString,
    ctx: ?*const CContext,
    max_tokens: usize,
    out_text: ?*CString,
    out_log_probability: ?*f32,
) CString {
    const result = out_text orelse return "InvalidArgument";
    result.* = null;
    if (out_log_probability) |p| p.* = 0;

    const e = engine orelse return "InvalidArgument";
    const input = reading orelse return "InvalidArgument";

    const conv = e.convertWithScore(std.mem.span(input), toContext(ctx), max_tokens) catch |err| {
        return @errorName(err);
    };
    if (std.mem.findScalar(u8, conv.text, 0) != null) return "EmbeddedNul";

    result.* = conv.text.ptr;
    if (out_log_probability) |p| p.* = conv.log_probability;
    return null;
}

export fn zenz_score(
    engine: ?*Engine,
    reading: CString,
    ctx: ?*const CContext,
    candidates: ?[*]const CString,
    count: usize,
    out: ?[*]zenz.Score,
) CString {
    const e = engine orelse return "InvalidArgument";
    const input = reading orelse return "InvalidArgument";
    if (count == 0) return null;

    const raw_candidates = candidates orelse return "InvalidArgument";
    const scores = out orelse return "InvalidArgument";

    var stack_buf: [64][]const u8 = undefined;
    const list = if (count <= stack_buf.len)
        stack_buf[0..count]
    else
        allocator.alloc([]const u8, count) catch |err| return @errorName(err);
    defer if (count > stack_buf.len) allocator.free(list);

    for (list, 0..) |*slot, i| {
        slot.* = std.mem.span(raw_candidates[i] orelse return "InvalidArgument");
    }

    e.score(std.mem.span(input), list, toContext(ctx), scores[0..count]) catch |err| {
        return @errorName(err);
    };
    return null;
}

export fn zenz_tokenize(
    engine: ?*const Engine,
    text: CString,
    out_tokens: ?[*]zenz.Token,
    max_tokens: usize,
    out_count: ?*usize,
) CString {
    const count_ptr = out_count orelse return "InvalidArgument";
    count_ptr.* = 0;

    const e = engine orelse return "InvalidArgument";
    const input = text orelse return "InvalidArgument";
    const slice = std.mem.span(input);
    if (slice.len == 0) return null;

    const buf = out_tokens orelse return "InvalidArgument";
    const ids = e.tokenize(slice, buf[0..max_tokens]) catch |err| {
        return @errorName(err);
    };
    count_ptr.* = ids.len;
    return null;
}

export fn zenz_piece(
    engine: ?*const Engine,
    token: zenz.Token,
    out_bytes: ?*?[*]const u8,
    out_len: ?*usize,
) CString {
    const bytes_ptr = out_bytes orelse return "InvalidArgument";
    const len_ptr = out_len orelse return "InvalidArgument";
    bytes_ptr.* = null;
    len_ptr.* = 0;

    const e = engine orelse return "InvalidArgument";
    const bytes = e.piece(token) catch |err| {
        return @errorName(err);
    };
    bytes_ptr.* = bytes.ptr;
    len_ptr.* = bytes.len;
    return null;
}

export fn zenz_evaluate(
    engine: ?*Engine,
    tokens: ?[*]const zenz.Token,
    count: usize,
    out_logits: ?*?[*]const f32,
    out_vocab_size: ?*usize,
) CString {
    const logits_ptr = out_logits orelse return "InvalidArgument";
    logits_ptr.* = null;
    if (out_vocab_size) |p| p.* = 0;

    const e = engine orelse return "InvalidArgument";
    if (count == 0) return "ContextFull";
    const ids = tokens orelse return "InvalidArgument";

    const logits = e.evaluate(ids[0..count]) catch |err| {
        return @errorName(err);
    };
    logits_ptr.* = logits.ptr;
    if (out_vocab_size) |p| p.* = logits.len;
    return null;
}

/// HaniWord: logits of every position from `first` to the end, copied into `out` (one row per token).
export fn zenz_evaluate_rows(
    engine: ?*Engine,
    tokens: ?[*]const zenz.Token,
    count: usize,
    first: usize,
    parents: ?[*]const usize,
    out_logits: ?[*]f32,
    out_len: usize,
) CString {
    const e = engine orelse return "InvalidArgument";
    const ids = tokens orelse return "InvalidArgument";
    const out = out_logits orelse return "InvalidArgument";
    e.evaluateRows(ids[0..count], first, if (parents) |links| links[0..count] else null, out[0..out_len]) catch |err| {
        return @errorName(err);
    };
    return null;
}
