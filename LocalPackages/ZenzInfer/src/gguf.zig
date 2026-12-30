const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Token = u16;

pub const block_elements: usize = 256;
pub const q5_k_block_bytes: usize = 176;
pub const q6_k_block_bytes: usize = 210;
pub const eos_token: Token = 3;

pub const magic: u32 = 0x46554747;
pub const version: u32 = 3;

pub const MetaType = struct {
    pub const u32_val: u32 = 4;
    pub const f32_val: u32 = 6;
    pub const string: u32 = 8;
    pub const array: u32 = 9;
};

pub const TensorType = struct {
    pub const f32_val: u32 = 0;
    pub const f16_val: u32 = 1;
    pub const q8_0: u32 = 8;
    pub const q5_k: u32 = 13;
    pub const q6_k: u32 = 14;
};

pub const Q8 = extern struct {
    d: f16,
    q: [32]i8,
};

pub const Matrix = struct {
    data: [*]const u8,
    five: bool,
    cols: usize,
    rows: usize,

    pub fn stride(self: Matrix) usize {
        const block_bytes: usize = if (self.five) q5_k_block_bytes else q6_k_block_bytes;
        return self.cols / block_elements * block_bytes;
    }
};

pub const Linear = struct {
    weight: Matrix,
    bias: ?[*]const f32 = null,
};

pub const Reader = struct {
    rest: []const u8,

    pub fn take(self: *Reader, count: u64) ![]const u8 {
        if (count > self.rest.len) return error.TruncatedGGUF;
        const result = self.rest[0..@intCast(count)];
        self.rest = self.rest[result.len..];
        return result;
    }

    pub fn get(self: *Reader, comptime T: type) !T {
        const bytes = try self.take(@sizeOf(T));
        return @as(*align(1) const T, @ptrCast(bytes.ptr)).*;
    }

    pub fn readString(self: *Reader) ![]const u8 {
        return self.take(try self.get(u64));
    }

    pub fn skip(self: *Reader, kind: u32, count: u64) error{ InvalidMetadata, TruncatedGGUF }!void {
        const sizes = [_]u8{ 1, 1, 2, 2, 4, 4, 4, 1, 0, 0, 8, 8, 8 };
        if (kind >= sizes.len or count > 1_000_000) return error.InvalidMetadata;

        switch (kind) {
            MetaType.string => {
                for (0..@intCast(count)) |_| {
                    _ = try self.readString();
                }
            },
            MetaType.array => {
                const elem_kind = try self.get(u32);
                if (elem_kind == MetaType.array) return error.InvalidMetadata;
                try self.skip(elem_kind, try self.get(u64));
            },
            else => _ = try self.take(count * sizes[kind]),
        }
    }
};

pub const Meta = struct {
    u32s: std.StringHashMap(u32),
    f32s: std.StringHashMap(f32),

    pub fn init(allocator: Allocator) Meta {
        return .{
            .u32s = std.StringHashMap(u32).init(allocator),
            .f32s = std.StringHashMap(f32).init(allocator),
        };
    }

    pub fn deinit(self: *Meta) void {
        self.u32s.deinit();
        self.f32s.deinit();
    }

    pub fn getU32(self: Meta, key: []const u8) ?u32 {
        return self.u32s.get(key);
    }

    pub fn getF32(self: Meta, key: []const u8) ?f32 {
        return self.f32s.get(key);
    }
};

pub const TensorInfo = struct {
    cols: u64,
    rows: u64,
    planes: u64 = 1,
    kind: u32,
    offset: u64,
};

pub const TensorTable = struct {
    entries: std.StringHashMap(TensorInfo),
    data: []const u8,
    alignment: usize,

    fn checkedData(self: TensorTable, info: TensorInfo, row_bytes: usize) ![*]const u8 {
        if (info.offset % self.alignment != 0 or info.offset > self.data.len) return error.BadTensorOffset;
        const bytes = self.data[@intCast(info.offset)..];
        if (row_bytes > bytes.len / info.rows / info.planes) return error.TruncatedGGUF;
        return bytes.ptr;
    }

    pub fn read(self: TensorTable, comptime T: type, name: []const u8, cols: usize, rows: usize, planes: usize) ![*]const T {
        const info = self.entries.get(name) orelse return error.MissingTensor;
        if (info.cols != cols or info.rows != rows or info.planes != planes) return error.BadTensorShape;
        const kind = switch (T) {
            f32 => TensorType.f32_val,
            f16 => TensorType.f16_val,
            Q8 => TensorType.q8_0,
            else => @compileError("unsupported GGUF type"),
        };
        if (info.kind != kind) return error.UnsupportedWeightType;
        if (T == Q8 and cols % 32 != 0) return error.BadTensorShape;
        const row_bytes = (if (T == Q8) cols / 32 else cols) * @sizeOf(T);
        return @ptrCast(@alignCast(try self.checkedData(info, row_bytes)));
    }

    pub fn readMatrix(self: TensorTable, name: []const u8, cols: usize, rows: usize) !Matrix {
        const info = self.entries.get(name) orelse return error.MissingTensor;
        if (info.cols != cols or info.rows != rows or info.planes != 1) return error.BadTensorShape;
        if (info.kind != TensorType.q5_k and info.kind != TensorType.q6_k) return error.UnsupportedWeightType;
        var matrix: Matrix = .{
            .data = undefined,
            .cols = cols,
            .rows = rows,
            .five = info.kind == TensorType.q5_k,
        };
        matrix.data = try self.checkedData(info, matrix.stride());
        return matrix;
    }

    pub fn readFloats(self: TensorTable, name: []const u8, cols: usize, rows: usize) ![*]const f32 {
        return self.read(f32, name, cols, rows, 1);
    }
};

test "truncated and oversized GGUF metadata never reads past the mapping" {
    const testing = std.testing;
    var reader: Reader = .{ .rest = &@as([8]u8, @splat(255)) };

    try testing.expectError(error.TruncatedGGUF, reader.readString());
    try testing.expectError(error.TruncatedGGUF, reader.get(u32));
    try testing.expectError(error.InvalidMetadata, reader.skip(13, 1));
    try testing.expectError(error.InvalidMetadata, reader.skip(MetaType.string, 1_000_001));

    reader.rest = "\x09\x00\x00\x00";
    try testing.expectError(error.InvalidMetadata, reader.skip(MetaType.array, 1));

    reader.rest = "\x02\x00\x00\x00\x00\x00\x00\x00a";
    try testing.expectError(error.TruncatedGGUF, reader.skip(MetaType.string, 1));
}

test "tensor loader checks shape, storage type, alignment and byte bounds" {
    const testing = std.testing;
    var entries = std.StringHashMap(TensorInfo).init(testing.allocator);
    defer entries.deinit();

    const data: [q5_k_block_bytes]u8 align(32) = @splat(0);
    try entries.put("w", .{ .cols = block_elements, .rows = 1, .kind = TensorType.q5_k, .offset = 0 });
    const table: TensorTable = .{ .entries = entries, .data = &data, .alignment = 32 };

    try testing.expectEqual(data.len, (try table.readMatrix("w", block_elements, 1)).stride());
    try testing.expectError(error.MissingTensor, table.readMatrix("b", block_elements, 1));
    try testing.expectError(error.BadTensorShape, table.readMatrix("w", block_elements, 2));
    try testing.expectError(error.UnsupportedWeightType, table.readFloats("w", block_elements, 1));

    const info = entries.getPtr("w").?;
    info.offset = 1;
    try testing.expectError(error.BadTensorOffset, table.readMatrix("w", block_elements, 1));

    info.offset = std.math.maxInt(u64) - 31;
    try testing.expectError(error.BadTensorOffset, table.readMatrix("w", block_elements, 1));

    info.offset = 0;
    info.kind = TensorType.q6_k;
    try testing.expectError(error.TruncatedGGUF, table.readMatrix("w", block_elements, 1));

    info.* = .{ .cols = 32, .rows = 2, .planes = 3, .kind = TensorType.q8_0, .offset = 0 };
    try testing.expectError(error.BadTensorShape, table.read(Q8, "w", 32, 2, 1));
    try testing.expectError(error.TruncatedGGUF, table.read(Q8, "w", 32, 2, 3));
    info.planes = 2;
    _ = try table.read(Q8, "w", 32, 2, 2);

    // Non-multiple-of-32 Q8 columns are rejected; f16 tensors are accepted.
    info.* = .{ .cols = 30, .rows = 1, .planes = 1, .kind = TensorType.q8_0, .offset = 0 };
    try testing.expectError(error.BadTensorShape, table.read(Q8, "w", 30, 1, 1));
    info.* = .{ .cols = 16, .rows = 2, .planes = 1, .kind = TensorType.f16_val, .offset = 0 };
    _ = try table.read(f16, "w", 16, 2, 1);

    // Meta u32/f32 lookup.
    var meta = Meta.init(testing.allocator);
    defer meta.deinit();
    try meta.u32s.put("k_u32", 42);
    try meta.f32s.put("k_f32", 1.5);
    try testing.expectEqual(@as(?u32, 42), meta.getU32("k_u32"));
    try testing.expectEqual(@as(?f32, 1.5), meta.getF32("k_f32"));
    try testing.expectEqual(@as(?u32, null), meta.getU32("missing"));
}

test "fuzz GGUF metadata reader never panics or reads out of bounds" {
    const Context = struct {
        fn testOne(_: @This(), smith: *std.testing.Smith) anyerror!void {
            var buf: [256]u8 = undefined;
            const input = buf[0..smith.slice(&buf)];
            var reader: Reader = .{ .rest = input };
            const count = reader.get(u8) catch return;
            for (0..@min(count, 16)) |_| {
                _ = reader.readString() catch return;
                const kind = reader.get(u32) catch return;
                reader.skip(kind, 1) catch return;
            }
        }
    };
    try std.testing.fuzz(Context{}, Context.testOne, .{
        .corpus = &.{
            "",
            "\x01\x01\x00\x00\x00\x00\x00\x00\x00a\x04\x00\x00\x00\x2a\x00\x00\x00",
            "\x01\x01\x00\x00\x00\x00\x00\x00\x00k\x09\x00\x00\x00\x08\x00\x00\x00\x01\x00\x00\x00\x00\x00\x00\x00\x02\x00\x00\x00\x00\x00\x00\x00hi",
            "\xff\xff\xff\xff\xff\xff\xff\xff\xff",
        },
    });
}
