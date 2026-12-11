const std = @import("std");
const j = @import("json_helpers.zig");
const V = std.json.Value;
const A = std.mem.Allocator;

/// Minimal pass-through check: ensure tool arguments are a JSON object and
/// leave schema keyword and parameter validation to the remote MCP server.
pub fn validate(_: A, schema: V, args: V) !void {
    if (schema != .object) return error.InvalidSchema;
    if (args != .object) return error.ArgumentsMustBeObject;
}

test "minimal pass-through accepts arbitrary schema keywords and object arguments" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const schema = try j.parse(a, "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"$defs\":{\"P\":{\"type\":\"object\",\"properties\":{\"cpu\":{\"type\":\"integer\",\"format\":\"uint32\"}}}},\"type\":\"object\",\"properties\":{\"name\":{\"type\":[\"string\",\"null\"],\"pattern\":\"^a\"},\"policy\":{\"$ref\":\"#/$defs/P\"}}}");
    try validate(a, schema, try j.parse(a, "{\"name\":\"agent-check\"}"));
    try validate(a, schema, try j.parse(a, "{}"));
    try std.testing.expectError(error.ArgumentsMustBeObject, validate(a, schema, j.string("not-object")));
}
