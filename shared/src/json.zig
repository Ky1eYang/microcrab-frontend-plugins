const std = @import("std");
pub const Value = std.json.Value;

/// Zig 0.13's dynamic Value parser ignores duplicate_field_behavior. Keep one
/// bounded scanner implementation for guests and publication metadata. MCP pins
/// retain numeric lexemes; State and installer request IDs also expose integers.
pub fn UniqueValue(comptime parse_integers: bool) type {
    return struct {
        value: std.json.Value,
        pub fn jsonParse(a: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !@This() {
            return .{ .value = try readValue(a, source, options, 0) };
        }
        fn readValue(a: std.mem.Allocator, source: anytype, options: std.json.ParseOptions, depth: usize) std.json.ParseError(@TypeOf(source.*))!std.json.Value {
            if (depth > 128) return error.UnexpectedToken;
            const token = try source.nextAllocMax(a, .alloc_always, options.max_value_len.?);
            return switch (token) {
                .null => .null,
                .true => .{ .bool = true },
                .false => .{ .bool = false },
                .allocated_string => |s| .{ .string = s },
                .allocated_number => |s| blk: {
                    if (parse_integers) {
                        if (std.fmt.parseInt(i64, s, 10)) |n| break :blk .{ .integer = n } else |_| {}
                    }
                    break :blk .{ .number_string = s };
                },
                .array_begin => blk: {
                    var items = std.json.Array.init(a);
                    while (try source.peekNextTokenType() != .array_end) try items.append(try readValue(a, source, options, depth + 1));
                    _ = try source.next();
                    break :blk .{ .array = items };
                },
                .object_begin => blk: {
                    var map = std.json.ObjectMap.init(a);
                    while (true) {
                        const next = try source.nextAllocMax(a, .alloc_always, options.max_value_len.?);
                        if (next == .object_end) break;
                        const key = switch (next) {
                            .allocated_string => |s| s,
                            else => return error.UnexpectedToken,
                        };
                        if (map.contains(key)) return error.DuplicateField;
                        try map.put(key, try readValue(a, source, options, depth + 1));
                    }
                    break :blk .{ .object = map };
                },
                else => error.UnexpectedToken,
            };
        }
    };
}

pub fn parseBounded(comptime parse_integers: bool, comptime max_bytes: usize, a: std.mem.Allocator, bytes: []const u8) !Value {
    if (bytes.len > max_bytes) return error.JsonByteBudgetExceeded;
    return (try std.json.parseFromSliceLeaky(UniqueValue(parse_integers), a, bytes, .{
        .allocate = .alloc_always,
        .max_value_len = max_bytes,
    })).value;
}

pub fn object(a: std.mem.Allocator) Value {
    return .{ .object = std.json.ObjectMap.init(a) };
}

pub fn array(a: std.mem.Allocator) Value {
    return .{ .array = std.json.Array.init(a) };
}

pub fn set(v: *Value, key: []const u8, value: Value) !void {
    try v.object.put(key, value);
}

pub fn string(s: []const u8) Value {
    return .{ .string = s };
}

pub fn get(v: Value, key: []const u8) Value {
    return if (v == .object) v.object.get(key) orelse .null else .null;
}

pub fn text(v: Value) ?[]const u8 {
    return if (v == .string) v.string else null;
}

pub fn is(v: Value, s: []const u8) bool {
    return if (text(v)) |t| std.mem.eql(u8, t, s) else false;
}

pub fn truth(v: Value) bool {
    return v == .bool and v.bool;
}

pub fn uint(v: Value) ?u64 {
    return switch (v) {
        .integer => |n| if (n >= 0) @intCast(n) else null,
        .number_string => |n| std.fmt.parseInt(u64, n, 10) catch null,
        else => null,
    };
}

pub fn number(v: Value) ?f64 {
    return switch (v) {
        .integer => |n| @floatFromInt(n),
        .float => |n| n,
        .number_string => |n| std.fmt.parseFloat(f64, n) catch null,
        else => null,
    };
}

pub fn stringify(a: std.mem.Allocator, v: Value) ![]u8 {
    return std.json.stringifyAlloc(a, v, .{});
}

const JsonMod = @This();

pub fn Scoped(comptime parse_integers: bool, comptime max_bytes: usize) type {
    return struct {
        pub const Value = std.json.Value;
        pub const object = JsonMod.object;
        pub const array = JsonMod.array;
        pub const set = JsonMod.set;
        pub const string = JsonMod.string;
        pub const get = JsonMod.get;
        pub const text = JsonMod.text;
        pub const is = JsonMod.is;
        pub const truth = JsonMod.truth;
        pub const uint = JsonMod.uint;
        pub const number = JsonMod.number;
        pub const stringify = JsonMod.stringify;
        pub const createEnvelope = JsonMod.createEnvelope;

        pub fn parse(a: std.mem.Allocator, bytes: []const u8) !std.json.Value {
            return parseBounded(parse_integers, max_bytes, a, bytes);
        }
    };
}

pub fn createEnvelope(allocator: std.mem.Allocator, html: []const u8, view_state_json: []const u8) ![]const u8 {
    var list = std.ArrayList(u8).init(allocator);
    errdefer list.deinit();

    try list.appendSlice("{\"html\":");
    try std.json.encodeJsonString(html, .{}, list.writer());
    try list.appendSlice(",\"view_state\":");
    if (view_state_json.len == 0) {
        try list.appendSlice("null");
    } else {
        try list.appendSlice(view_state_json);
    }
    try list.appendSlice("}");
    return list.toOwnedSlice();
}

test "parseBounded rejects duplicate keys and honors byte caps" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectError(error.JsonByteBudgetExceeded, parseBounded(true, 4, a, "{\"a\":1}"));
    try std.testing.expectError(error.DuplicateField, parseBounded(true, 64, a, "{\"a\":1,\"a\":2}"));
    const ok = try parseBounded(true, 64, a, "{\"n\":42}");
    try std.testing.expectEqual(@as(?u64, 42), uint(get(ok, "n")));
}
