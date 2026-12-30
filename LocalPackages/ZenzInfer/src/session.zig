const std = @import("std");
const kernels = @import("kernels.zig");
const model_mod = @import("model.zig");

pub const Model = model_mod.Model;
pub const Token = model_mod.Token;
pub const AbortCallback = *const fn (?*anyopaque) callconv(.c) bool;

const Allocator = std.mem.Allocator;

const eos_token = model_mod.eos_token;
const first_normal_token: Token = 4;
const max_draft_tokens: usize = 24;
const recent_history_len: usize = 8;

const utf8_cont_mask: u8 = 0xc0;
const utf8_cont_val: u8 = 0x80;

pub const Context = struct {
    before: []const u8 = "",
    after: []const u8 = "",
    profile: []const u8 = "",
    topic: []const u8 = "",
    style: []const u8 = "",
    preference: []const u8 = "",
};

pub const ConversionResult = struct {
    text: [:0]const u8,
    log_probability: f32,
};

pub const Score = extern struct {
    log_probability: f32 = 0,
    matched_tokens: i32 = 0,
    next_token: i32 = -1,
};

const Node = struct {
    token: Token = 0,
    parent: u16 = 0,
    child: usize = 0,
    sibling: usize = 0,
    score: Score = .{},
};

const Conversion = struct {
    ids: []Token,
    prompt: usize = 0,
    len: usize = 0,
    log_probability: f32 = 0,
    has_log_probability: bool = false,

    fn output(self: Conversion) []const Token {
        return self.ids[self.prompt..self.len];
    }
};

fn tokenLogProb(logits: []const f32, best: Token, chosen: Token) f32 {
    const peak = logits[best];
    return (logits[chosen] - peak) - kernels.logSumExp(logits, peak);
}

pub fn top(logits: []const f32) !Token {
    return kernels.argmax(logits);
}

pub fn Session(comptime Core: type) type {
    return struct {
        const Engine = @This();

        arena: std.heap.ArenaAllocator,
        core: Core,
        ids: []Token,
        scratch: []Token,
        result: []u8,
        recent: [recent_history_len]Conversion,
        nodes: []Node,
        parents: []usize,
        leaves: []usize,

        pub fn create(gpa: Allocator, io: std.Io, path: []const u8, threads: usize, context: usize) !*Engine {
            const self = try gpa.create(Engine);
            errdefer gpa.destroy(self);

            self.arena = .init(gpa);
            errdefer self.arena.deinit();

            const arena = self.arena.allocator();
            try self.core.init(arena, io, path, threads, context);
            errdefer self.core.deinit();

            self.ids = try arena.alloc(Token, context);
            self.scratch = try arena.alloc(Token, context * 4);
            self.result = try arena.alloc(u8, context * 32 + 1);
            for (&self.recent) |*entry| {
                entry.* = .{ .ids = try arena.alloc(Token, context) };
            }
            self.nodes = try arena.alloc(Node, context);
            self.parents = try arena.alloc(usize, context);
            self.leaves = try arena.alloc(usize, context);

            return self;
        }

        pub fn destroy(self: *Engine) void {
            const gpa = self.arena.child_allocator;
            self.core.deinit();
            self.arena.deinit();
            gpa.destroy(self);
        }

        pub fn reset(self: *Engine) void {
            self.core.valid = 0;
            for (&self.recent) |*entry| {
                entry.prompt = 0;
                entry.len = 0;
            }
        }

        pub fn setAbortCallback(self: *Engine, cb: ?AbortCallback, data: ?*anyopaque) void {
            self.core.setAbortCallback(cb, data);
        }

        pub fn vocabSize(self: *const Engine) usize {
            return self.core.model.pieces.len;
        }

        pub fn contextSize(self: *const Engine) usize {
            return self.ids.len;
        }

        pub fn tokenize(self: *const Engine, text: []const u8, out: []Token) ![]Token {
            const len = try self.core.model.encode(text, out, .raw);
            return out[0..len];
        }

        pub fn piece(self: *const Engine, id: Token) ![]const u8 {
            if (id >= self.core.model.pieces.len) return error.InvalidToken;
            return self.core.model.pieces[id];
        }

        pub fn evaluate(self: *Engine, ids: []const Token) ![]const f32 {
            if (ids.len == 0 or ids.len > self.ids.len) return error.ContextFull;
            for (ids) |id| {
                if (id >= self.core.model.pieces.len) return error.InvalidToken;
            }
            try self.core.run(ids, ids.len - 1, null, null);
            return self.core.logits[0..self.core.model.pieces.len];
        }

        const CopyRows = struct {
            out: []f32,
            first: usize,

            pub fn consume(self: *CopyRows, i: usize, logits: []const f32) !void {
                @memcpy(self.out[(i - self.first) * logits.len ..][0..logits.len], logits);
            }
        };

        /// HaniWord: copies the logits of every position from `first` to the end into `out`, one row per token.
        /// With `parents` the tokens after `first` form a tree: `parents[i]` is the parent's index + 1. The part before `first` must be linear.
        pub fn evaluateRows(self: *Engine, ids: []const Token, first: usize, parents: ?[]const usize, out: []f32) !void {
            if (ids.len == 0 or ids.len > self.ids.len) return error.ContextFull;
            const vocab = self.core.model.pieces.len;
            if (first >= ids.len or out.len < (ids.len - first) * vocab) return error.InvalidArgument;
            for (ids) |id| {
                if (id >= vocab) return error.InvalidToken;
            }
            if (parents) |links| {
                if (links.len != ids.len) return error.InvalidArgument;
                for (links, 0..) |link, i| {
                    if (link > i or (i <= first and link != i)) return error.InvalidArgument;
                }
            }
            var rows: CopyRows = .{ .out = out, .first = first };
            try self.core.run(ids, first, if (parents) |links| links.ptr else null, &rows);
        }

        fn clipUtf8Tail(text: []const u8, max_bytes: usize) []const u8 {
            if (text.len <= max_bytes) return text;
            var tail = text[text.len - max_bytes ..];
            while (tail.len != 0 and tail[0] & utf8_cont_mask == utf8_cont_val) {
                tail = tail[1..];
            }
            return tail;
        }

        fn clipUtf8Head(text: []const u8, max_bytes: usize) []const u8 {
            if (text.len <= max_bytes) return text;
            var end = max_bytes;
            while (end != 0 and text[end] & utf8_cont_mask == utf8_cont_val) {
                end -= 1;
            }
            return text[0..end];
        }

        fn appendSegment(
            self: *Engine,
            prefix_used: usize,
            limit: usize,
            marker_index: usize,
            text: []const u8,
            keep_tail: bool,
        ) !usize {
            if (text.len == 0 or limit <= 3) return 0;

            const model = &self.core.model;
            const work = self.scratch[prefix_used + 3 ..];
            if (work.len == 0) return 0;

            const max_bytes = @min((limit - 3) * 4, work.len);
            const slice = if (keep_tail) clipUtf8Tail(text, max_bytes) else clipUtf8Head(text, max_bytes);
            if (slice.len == 0) return 0;

            const encoded = try model.encode(slice, work, .text);
            if (encoded == 0) return 0;

            const cap = limit - 3;
            var start: usize = 0;
            var end: usize = encoded;
            if (keep_tail) {
                start = encoded -| cap;
                while (start < end and model.pieces[work[start]][0] & utf8_cont_mask == utf8_cont_val) {
                    start += 1;
                }
            } else if (end > cap) {
                end = cap;
                while (end > 0 and model.pieces[work[end]][0] & utf8_cont_mask == utf8_cont_val) {
                    end -= 1;
                }
            }
            if (start >= end) return 0;

            const seg_len = end - start;
            @memcpy(self.scratch[prefix_used..][0..3], &model.markers[marker_index]);
            if (start != 0) {
                std.mem.copyForwards(Token, work[0..seg_len], work[start..end]);
            }
            return 3 + seg_len;
        }

        fn buildPrompt(self: *Engine, reading: []const u8, ctx: Context, reserve: usize) !usize {
            const model = &self.core.model;
            if (self.ids.len < 7) return error.ContextFull;

            const reading_len = try model.encode(reading, self.ids[3 .. self.ids.len - 3], .kana);
            if (reading_len == 0) return error.EmptyReading;

            @memcpy(self.ids[0..3], &model.markers[0]);
            @memcpy(self.ids[reading_len + 3 ..][0..3], &model.markers[1]);

            const reading_block_len = reading_len + 6;
            var available = self.ids.len - reading_block_len -| reserve;
            if (available <= 3) return reading_block_len;

            // Prefix order follows zenz-v3 prompt spec:
            // [U+EE03 profile][U+EE04 topic][U+EE05 style][U+EE06 preference][U+EE02 before][U+EE07 after] U+EE00 reading U+EE01
            const conditions = [_]struct { marker: usize, text: []const u8 }{
                .{ .marker = 3, .text = ctx.profile },
                .{ .marker = 4, .text = ctx.topic },
                .{ .marker = 5, .text = ctx.style },
                .{ .marker = 6, .text = ctx.preference },
            };

            var prefix_len: usize = 0;
            for (conditions) |seg| {
                const used = try self.appendSegment(prefix_len, available, seg.marker, seg.text, false);
                prefix_len += used;
                available -= used;
            }

            // Reserve up to half of the remaining context budget for `after` so a long `before` never starves it.
            const after_reserve = if (ctx.after.len > 0 and available >= 8)
                @min(available / 2, 3 + ctx.after.len)
            else
                0;
            const before_used = try self.appendSegment(prefix_len, available - after_reserve, 2, ctx.before, true);
            prefix_len += before_used;
            available -= before_used;

            const after_used = try self.appendSegment(prefix_len, available, 7, ctx.after, false);
            prefix_len += after_used;

            if (prefix_len == 0) return reading_block_len;

            std.mem.copyBackwards(Token, self.ids[prefix_len .. prefix_len + reading_block_len], self.ids[0..reading_block_len]);
            @memcpy(self.ids[0..prefix_len], self.scratch[0..prefix_len]);

            return reading_block_len + prefix_len;
        }

        fn decodeInto(self: *Engine, tokens: []const Token, offset: usize) ![:0]const u8 {
            var len: usize = 0;
            for (tokens) |id| {
                const bytes = self.core.model.pieces[id];
                if (offset + len + bytes.len >= self.result.len) return error.OutputTooLong;
                @memcpy(self.result[offset + len ..][0..bytes.len], bytes);
                len += bytes.len;
            }

            const slice = self.result[offset..][0..len];
            if (!std.unicode.utf8ValidateSlice(slice)) return error.InvalidUtf8;
            self.result[offset + len] = 0;
            return self.result[offset .. offset + len :0];
        }

        fn decode(self: *Engine, tokens: []const Token) ![:0]const u8 {
            return self.decodeInto(tokens, 0);
        }

        fn promoteRecent(self: *Engine, index: usize) void {
            const item = self.recent[index];
            std.mem.copyBackwards(Conversion, self.recent[1 .. index + 1], self.recent[0..index]);
            self.recent[0] = item;
        }

        const Verify = struct {
            ids: []Token,
            accepted: usize,
            next: ?Token = null,
            compute_log_prob: bool = false,
            log_prob: f32 = 0,

            pub fn consume(self: *Verify, i: usize, logits: []const f32) !void {
                if (self.next != null) return;
                const best = try top(logits);
                if (self.compute_log_prob) {
                    self.log_prob += tokenLogProb(logits, best, best);
                }
                if (i + 1 < self.ids.len and self.ids[i + 1] == best) {
                    self.accepted += 1;
                } else {
                    self.next = best;
                }
            }
        };

        fn convertImpl(
            self: *Engine,
            reading: []const u8,
            ctx: Context,
            max_tokens: usize,
            comptime compute_score: bool,
        ) !ConversionResult {
            if (max_tokens == 0) return error.InvalidGenerationLimit;

            const ids = self.ids;
            const prompt_len = try self.buildPrompt(reading, ctx, @min(max_tokens - 1, ids.len / 2));
            const draft_limit = prompt_len + @min(max_tokens - 1, ids.len - prompt_len, max_draft_tokens);

            var draft_len = prompt_len;
            var append_kana = prompt_len == 7;

            for (self.recent, 0..) |prev, index| {
                if (prev.prompt == 0) break;

                const common = std.mem.findDiff(Token, ids[0..prompt_len], prev.ids[0..prev.prompt]) orelse {
                    if (prev.output().len >= max_tokens) return error.GenerationLimit;
                    if (!compute_score or prev.has_log_probability) {
                        self.promoteRecent(index);
                        return .{
                            .text = try self.decode(prev.output()),
                            .log_probability = prev.log_probability,
                        };
                    }
                    draft_len += @min(draft_limit - prompt_len, prev.output().len);
                    @memcpy(ids[prompt_len..draft_len], prev.output()[0 .. draft_len - prompt_len]);
                    append_kana = false;
                    break;
                };
                if (index != 0) continue;

                // Also propose the unchanged prefix when editing inside a phrase.
                const near = common + 6 >= @max(prompt_len, prev.prompt);
                const guess = if (near) prev.output().len else @min(prev.output().len, common -| 3);
                draft_len += @min(draft_limit - prompt_len, guess);
                @memcpy(ids[prompt_len..draft_len], prev.output()[0 .. draft_len - prompt_len]);
                append_kana = common + 4 == prompt_len and prompt_len == prev.prompt + 1;
            }

            if (append_kana and draft_len < draft_limit) {
                if (self.core.model.kana(ids[prompt_len - 4])) |kana_id| {
                    ids[draft_len] = kana_id;
                    draft_len += 1;
                }
            }

            var verify: Verify = .{
                .ids = ids[0..draft_len],
                .accepted = prompt_len,
                .compute_log_prob = compute_score,
            };
            try self.core.run(verify.ids, prompt_len - 1, null, &verify);

            // If just one kanji changed, verify its trailing kana in the same pass.
            const changed = verify.accepted;
            const remaining = draft_len - changed;
            const pieces = self.core.model.pieces;
            if (changed > prompt_len and verify.next.? >= first_normal_token and
                remaining >= 3 and remaining <= 4 and
                pieces[verify.next.?].len == 3 and pieces[ids[changed]].len == 3)
            {
                ids[changed] = verify.next.?;
                verify.accepted += 1;
                verify.next = null;
                try self.core.run(verify.ids, changed, null, &verify);
            }

            var len = verify.accepted;
            self.core.valid = len;
            var next = verify.next.?;
            var total_log_prob = verify.log_prob;

            while (next >= first_normal_token) {
                if (self.core.isAborted()) return error.Cancelled;
                if (len == ids.len) return error.ContextFull;
                ids[len] = next;
                len += 1;

                if (len >= prompt_len + 3 and
                    ids[len - 3] == self.core.model.markers[0][0] and
                    ids[len - 2] == self.core.model.markers[0][1])
                {
                    const last = pieces[next];
                    if (last.len == 1 and last[0] >= 0x80 and last[0] <= 0x88) {
                        return .{
                            .text = try self.decode(ids[prompt_len .. len - 3]),
                            .log_probability = total_log_prob,
                        };
                    }
                }

                if (len - prompt_len >= max_tokens) return error.GenerationLimit;

                try self.core.run(ids[0..len], len - 1, null, null);
                const logits = self.core.logits[0..pieces.len];
                next = try top(logits);
                if (compute_score) {
                    total_log_prob += tokenLogProb(logits, next, next);
                }
            }

            const text = try self.decode(ids[prompt_len..len]);
            self.promoteRecent(self.recent.len - 1);

            const entry = &self.recent[0];
            @memcpy(entry.ids[0..len], ids[0..len]);
            entry.prompt = prompt_len;
            entry.len = len;
            entry.log_probability = total_log_prob;
            entry.has_log_probability = compute_score;
            return .{ .text = text, .log_probability = total_log_prob };
        }

        /// Converts a reading with optional context. Returns a borrowed
        /// NUL-terminated UTF-8 slice valid until the next conversion on this engine.
        pub fn convert(self: *Engine, reading: []const u8, ctx: Context, max_tokens: usize) ![:0]const u8 {
            return (try self.convertImpl(reading, ctx, max_tokens, false)).text;
        }

        /// Converts a reading and also returns the cumulative log probability (including EOS).
        pub fn convertWithScore(self: *Engine, reading: []const u8, ctx: Context, max_tokens: usize) !ConversionResult {
            return self.convertImpl(reading, ctx, max_tokens, true);
        }

        const Scoring = struct {
            nodes: []Node,
            first: usize,

            fn extend(prev: Score, logits: []const f32, best: Token, id: Token, logz: f32) Score {
                var s = prev;
                s.log_probability += (logits[id] - logits[best]) - logz;
                if (s.next_token < 0) {
                    if (id == best and id != eos_token) {
                        s.matched_tokens += 1;
                    } else {
                        s.next_token = best;
                    }
                }
                return s;
            }

            pub fn consume(self: *Scoring, i: usize, logits: []const f32) !void {
                const node = &self.nodes[i - self.first];
                const best = try top(logits);
                const logz = kernels.logSumExp(logits, logits[best]);

                var child = node.child;
                while (child != 0) : (child = self.nodes[child].sibling) {
                    self.nodes[child].score = extend(node.score, logits, best, self.nodes[child].token, logz);
                }
                node.score = extend(node.score, logits, best, eos_token, logz);
            }
        };

        pub fn score(
            self: *Engine,
            reading: []const u8,
            candidates: []const []const u8,
            ctx: Context,
            out: []Score,
        ) !void {
            if (out.len != candidates.len) return error.InvalidOutputLength;
            if (out.len == 0) return;

            const gpa = self.arena.child_allocator;
            const leaves = if (out.len <= self.leaves.len)
                self.leaves[0..out.len]
            else
                try gpa.alloc(usize, out.len);
            defer if (out.len > self.leaves.len) gpa.free(leaves);

            const nodes = self.nodes;
            nodes[0] = .{};
            var node_count: usize = 1;

            // Build the candidate trie before clipping left context so every node fits.
            for (candidates, leaves) |candidate, *leaf| {
                const len = try self.core.model.encode(candidate, self.scratch, .text);
                if (len == 0) return error.EmptyCandidate;

                var cursor: usize = 0;
                for (self.scratch[0..len]) |id| {
                    var child = nodes[cursor].child;
                    while (child != 0 and nodes[child].token != id) {
                        child = nodes[child].sibling;
                    }
                    if (child == 0) {
                        if (node_count == nodes.len) return error.ContextFull;
                        child = node_count;
                        node_count += 1;
                        nodes[child] = .{
                            .token = id,
                            .parent = @intCast(cursor),
                            .sibling = nodes[cursor].child,
                        };
                        nodes[cursor].child = child;
                    }
                    cursor = child;
                }
                leaf.* = cursor;
            }

            const first = try self.buildPrompt(reading, ctx, node_count - 1) - 1;
            if (first + node_count > self.ids.len) return error.ContextFull;

            for (nodes[1..node_count], first + 1..) |node, i| {
                self.ids[i] = node.token;
                self.parents[i] = first + node.parent + 1;
            }
            for (0..first + 1) |i| self.parents[i] = i;

            var scoring: Scoring = .{ .nodes = nodes[0..node_count], .first = first };
            try self.core.run(self.ids[0 .. first + node_count], first, self.parents.ptr, &scoring);

            for (out, leaves) |*slot, leaf| slot.* = nodes[leaf].score;
        }
    };
}

test "top rejects non-finite logits and selects maximum finite index" {
    const testing = std.testing;
    try testing.expectEqual(@as(Token, 2), try top(&.{ -1.0, 0.5, 3.25, 3.0 }));
    try testing.expectError(error.InvalidLogits, top(&.{std.math.nan(f32)}));
    try testing.expectError(error.InvalidLogits, top(&.{ 1.0, std.math.inf(f32) }));
    try testing.expectError(error.InvalidLogits, top(&.{-std.math.inf(f32)}));
}
