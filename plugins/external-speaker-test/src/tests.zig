const std = @import("std");
const origin = @import("origin.zig");
const a2a = @import("a2a.zig");
const request = @import("request.zig");
const runtime = @import("runtime.zig");
const Budget = @import("shared").memory.Budget(16 * 1024 * 1024, false);
const expect = std.testing.expect;
const eq = std.testing.expectEqual;
const strings = std.testing.expectEqualStrings;
const allocator = std.testing.allocator;
const site = "http://127.0.0.1:18765";
const uuid = "12345678-1234-4234-9234-123456789abc";
const other_uuid = "12345678-1234-4234-9234-123456789abd";
const token = "fixture_ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789";

const Host = struct {
    var count: u32 = 0;
    var saved: ?[36]u8 = null;
    var key: [49]u8 = undefined;

    fn reset() void {
        count = 0;
        fail = false;
        saved = null;
        resource_count = 0;
    }

    pub fn read(name: []const u8) ?[]const u8 {
        const operation = saved orelse return null;
        if (!std.mem.eql(u8, &key, name)) return null;
        return allocator.dupe(u8, &operation) catch null;
    }
    pub fn persist(name: []const u8, value: []const u8) ?u32 {
        @memcpy(&key, name);
        saved = value[0..36].*;
        return 98;
    }
    var bytes: [1024]u8 = undefined;
    var len: usize = 0;
    var fail: bool = false;
    var resource_count: u32 = 0;
    var resource_kind: []const u8 = "";
    var resource_wire: [1024]u8 = undefined;
    var resource_len: usize = 0;

    pub fn resources(kind: []const u8, wire: []const u8) ?u32 {
        resource_count += 1;
        resource_kind = kind;
        @memcpy(resource_wire[0..wire.len], wire);
        resource_len = wire.len;
        return 90;
    }

    pub fn net(wire: []const u8) ?u32 {
        count += 1;
        @memcpy(bytes[0..wire.len], wire);
        len = wire.len;
        return if (fail) null else 98 + count;
    }
};

const ctx_json =
    \\{"server_origin":"http://127.0.0.1:18765","session_id":"session-1","user_action":true,
    \\"surface":{"target":"sidebar","surface_id":"mount-a"},"target_visible":true,
    \\"surface_generation":1,"history_generation":2}
;
const payload_json =
    \\{"session":"session-1","action_id":7,"message":"A 'quote'\nand \"line\"","operation":"
++ uuid ++ "\"}";

fn context(a: std.mem.Allocator) !std.json.Value {
    return runtime.parse(a, ctx_json, runtime.max_context);
}

const legacy_endpoint = site ++ "/api/v1/sessions/session-1/inbox";
const active_endpoint = site ++ "/api/v1/a2a/sessions/session-1";
const external_endpoint = "https://speaker.example.test:8443/api/v1/a2a/sessions/remote-23";
const legacy_id = "speaker-yzcTPiWlkiYBIZ55G4fA3jfswAiV_WfVcAonGny0UcI";
const active_id = "speaker-N9NMSHMwMxAVBL8lWxvXh6zs7HfRhc2qmUe3F88uskU";
const external_id = "speaker-th6VtShGsvf0wfHjaoNcn4rSxZ_vIZ8UHLw7yvDqGU0";
const pin = "fixture-config-pin";

fn grantCompletion(a: std.mem.Allocator, id: []const u8, endpoint: []const u8, enabled: bool) !std.json.Value {
    const raw = try std.json.stringifyAlloc(a, .{
        .request_id = 90,
        .ok = true,
        .value = .{.{ .id = id, .endpoint = endpoint, .config_pin = pin, .enabled = enabled, .has_authorization = true, .authorization_scheme = "bearer", .methods = .{"POST"} }},
    }, .{});
    return runtime.parse(a, raw, runtime.max_completion);
}

fn listAction(a: std.mem.Allocator) !std.json.Value {
    return runtime.parse(a, "{\"action_id\":8}", runtime.max_action);
}

fn objectSet(v: *std.json.Value, name: []const u8, value: std.json.Value) void {
    v.object.getPtr(name).?.* = value;
}

test "exact canonical origins, HTTPS and loopback HTTP only" {
    for ([_][]const u8{ site, "http://localhost", "http://127.12.34.56", "http://[::1]:8080", "https://speaker.example.test", "https://127.0.0.1:444", "https://[2001:db8::1]" }) |value| try expect(origin.valid(value));
    for ([_][]const u8{ "", "null", "https://", "https://UPPER.test", "https://speaker.example.test/", "https://speaker.example.test#frag", "https://speaker.example.test?q", "https://user@localhost", "https://speaker.example.test:443", "https://example.test:0", "https://example.test:0444", "https://example.0", "https://0x7f.0x01", "http://127.1", "http://127.0.0.01", "http://127.0.0.256", "http://[::ffff:7f00:1]", "http://localhost.evil.test", "http://198.51.100.1", "http://0.0.0.0", "http://[0:0:0:0:0:0:0:1]", "https://[2001:db8:0:0:0:0:0:1]" }) |value| try expect(!origin.valid(value));
}

test "request validation prevents header and route injection" {
    try expect(request.validEndpoint(active_endpoint));
    try expect(request.validEndpoint(external_endpoint));
    try expect(request.legacyEndpoint(legacy_endpoint));
    for ([_][]const u8{ legacy_endpoint, active_endpoint ++ "/.well-known/agent-card.json", active_endpoint ++ "?key=1", active_endpoint ++ "/", active_endpoint ++ "#x", site ++ "/api/v1/a2a/sessions/" }) |endpoint| try expect(!request.validEndpoint(endpoint));
    try expect(request.validOperation(uuid));
    try expect(!request.validOperation("12345678-1234-1234-9234-123456789abc"));
    try expect(!request.validToken(token ++ "\n"));
    try expect(!request.validSession("../inbox"));
    try expect(!request.validSession("abc%2Fdef"));
    try expect(!request.validMessage(" \n\u{3000}"));
    try expect(request.validMessage("hi 🦀"));
    try expect(request.validMessage(&([_]u8{'a'} ** request.message_limit)));
    try expect(!request.validMessage(&([_]u8{'a'} ** (request.message_limit + 1))));
}

test "scope and explicit action guard one POST; preview has placeholder only" {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var guest = runtime.Runtime(Host){ .allocator = allocator };
    defer guest.deinit();
    Host.reset();
    const c = try context(a);
    const p = try runtime.parse(a, payload_json, runtime.max_action);
    var bad = try context(a);
    objectSet(&bad, "server_origin", .{ .string = "http://unsafe.example" });
    try expect(!(try guest.action(a, "send", p, bad)));
    try expect((try guest.projection(a, bad)).issue.? == .unsupported_origin);
    objectSet(&bad, "server_origin", .{ .string = site });
    objectSet(&bad, "session_id", .{ .string = "session-2" });
    try expect(!(try guest.action(a, "send", p, bad)));
    objectSet(&bad, "session_id", .{ .string = "session-1" });
    objectSet(&bad, "user_action", .{ .bool = false });
    try expect(!(try guest.action(a, "send", p, bad)));
    objectSet(&bad, "user_action", .{ .bool = true });
    objectSet(&bad, "target_visible", .{ .bool = false });
    try expect(!(try guest.action(a, "send", p, bad)));
    try expect(!(try guest.action(a, "retry", p, c)));
    try eq(@as(u32, 0), Host.count);

    try expect(try guest.action(a, "preview", p, c));
    const preview = (try guest.projection(a, c)).preview.?;
    try expect(std.mem.indexOf(u8, preview, "Bearer <EXTERNAL_SPEAKER_TOKEN>") != null);
    try expect(std.mem.indexOf(u8, preview, "'\\''quote'\\''") != null);
    try expect(std.mem.indexOf(u8, preview, "X-A2A-Extensions: " ++ request.extension) != null);
    try expect(std.mem.indexOf(u8, preview, "message/send") != null);
    try expect(std.mem.indexOf(u8, preview, token) == null);
    try eq(@as(u32, 0), Host.count);

    try expect(try guest.action(a, "send", p, c));
    try expect((try guest.projection(a, c)).status == .unavailable);
    try eq(@as(u32, 0), Host.count);
    try expect(try guest.action(a, "list", try listAction(a), c));
    try strings("resource-list", Host.resource_kind);
    try strings("{}", Host.resource_wire[0..Host.resource_len]);
    try expect(guest.complete(a, try grantCompletion(a, active_id, active_endpoint, true), c));
    try expect((try guest.projection(a, c)).host_credentials);

    try expect(try guest.action(a, "send", p, c));
    try expect(!(try guest.action(a, "send", p, c)));
    try eq(@as(u32, 0), Host.count);
    try strings(uuid, &Host.saved.?);
    try expect(guest.complete(a, try stored(a), c));
    try eq(@as(u32, 1), Host.count);
    const wire = try std.json.parseFromSlice(struct {
        url: []const u8,
        resource: []const u8,
        config_pin: []const u8,
        method: []const u8,
        headers: struct { @"Content-Type": []const u8, @"Idempotency-Key": []const u8, @"X-A2A-Extensions": []const u8 },
        body: []const u8,
    }, a, Host.bytes[0..Host.len], .{});
    defer wire.deinit();
    try strings(active_endpoint, wire.value.url);
    try strings(active_id, wire.value.resource);
    try strings(pin, wire.value.config_pin);
    try strings("POST", wire.value.method);
    try expect(std.mem.indexOf(u8, Host.bytes[0..Host.len], "Authorization") == null);
    try strings("application/json", wire.value.headers.@"Content-Type");
    try strings(uuid, wire.value.headers.@"Idempotency-Key");
    try strings(request.extension, wire.value.headers.@"X-A2A-Extensions");
    const message = try runtime.parse(a, wire.value.body, runtime.max_action);
    try strings("message/send", a2a.text(a2a.get(message, "method")).?);
    const item = a2a.get(a2a.get(message, "params"), "message");
    try strings(uuid, a2a.text(a2a.get(item, "messageId")).?);
    try strings("user", a2a.text(a2a.get(item, "role")).?);
    try strings("A 'quote'\nand \"line\"", a2a.text(a2a.get(a2a.get(item, "parts").array.items[0], "text")).?);

    const completion = try http(a, 99, 14, terminal);
    objectSet(&bad, "target_visible", .{ .bool = true });
    objectSet(&bad, "server_origin", .{ .string = "http://127.0.0.1:19766" });
    try expect(!guest.complete(a, completion, bad));
    try expect((try guest.projection(a, bad)).status == null);
    var changed_history = try context(a);
    objectSet(&changed_history, "history_generation", .{ .integer = 3 });
    try expect(!guest.complete(a, completion, changed_history));
    try expect((try guest.projection(a, changed_history)).status == null);
    try expect(guest.complete(a, completion, c));
    try expect(!guest.complete(a, completion, c));
    const result = try guest.projection(a, c);
    try expect(result.status.? == .consumed and result.http_status.? == 200);
    try strings(uuid, result.operation.?);
    try expect(result.reply.?.status == .completed and result.reply.?.reason == .no_reply_invoked);
    try expect(!result.reply.?.streaming and result.reply.?.chunks.len == 0);
    try expect(std.mem.indexOf(u8, result.preview.?, token) == null);
    try strings(wire.value.body, result.request.?.body);
    try eq(@as(u16, 200), result.response.?.status);
    try expect(try guest.action(a, "send", p, c));
    try eq(@as(u32, 1), Host.count);
    try expect((try guest.projection(a, c)).status.? == .operation_already_used);
    try expect(try guest.action(a, "preview", p, bad));
    try expect(std.mem.indexOf(u8, (try guest.projection(a, bad)).preview.?, "http://127.0.0.1:19766/api/v1/a2a/sessions/session-1") != null);
    try expect((try guest.projection(a, c)).status == null);
}

test "authorization requires a valid key, sends exact resource POST and redacts response" {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var guest = runtime.Runtime(Host){ .allocator = allocator };
    defer guest.deinit();
    Host.reset();
    const c = try context(a);
    const authorize_json = "{\"action_id\":9,\"endpoint\":\"" ++ external_endpoint ++ "\",\"name\":\"Remote\",\"token\":\"";
    const invalid = try runtime.parse(a, authorize_json ++ "short\"}", runtime.max_action);
    try expect(try guest.action(a, "authorize", invalid, c));
    try expect((try guest.projection(a, c)).connection_status == .unavailable);
    try eq(@as(u32, 0), Host.resource_count);
    const authorize = try runtime.parse(a, authorize_json ++ token ++ "\"}", runtime.max_action);
    var passive = try context(a);
    objectSet(&passive, "user_action", .{ .bool = false });
    try expect(!(try guest.action(a, "authorize", authorize, passive)));
    try expect(try guest.action(a, "authorize", authorize, c));
    try strings("resource-configure", Host.resource_kind);
    try strings("{\"id\":\"" ++ external_id ++ "\",\"endpoint\":\"" ++ external_endpoint ++ "\",\"enabled\":true,\"authorization\":\"Bearer " ++ token ++ "\",\"methods\":[\"POST\"]}", Host.resource_wire[0..Host.resource_len]);
    try expect(guest.complete(a, try grantCompletion(a, external_id, external_endpoint, true), c));
    const loaded = try guest.projection(a, c);
    try expect(loaded.connection_status == .ready);
    try expect(loaded.connections.len == 1 and loaded.connections[0].enabled);
    const projection_json = try std.json.stringifyAlloc(a, loaded, .{});
    for ([_][]const u8{ token, pin, external_id }) |private| try expect(std.mem.indexOf(u8, projection_json, private) == null);
    const send = try runtime.parse(a, "{\"session\":\"session-1\",\"endpoint\":\"" ++ external_endpoint ++ "\",\"action_id\":7,\"message\":\"hello\",\"operation\":\"" ++ uuid ++ "\"}", runtime.max_action);
    try expect(try guest.action(a, "send", send, c));
    try expect(guest.complete(a, try stored(a), c));
    try eq(@as(u32, 1), Host.count);
    try expect(std.mem.indexOf(u8, Host.bytes[0..Host.len], external_endpoint) != null);
    const raw_response = try std.json.stringifyAlloc(a, .{
        .request_id = 99,
        .ok = true,
        .value = .{
            .status = 403,
            .headers = .{ .@"content-type" = "text/plain", .@"set-cookie" = token, .@"x-echo" = "Bearer " ++ token },
            .body = "denied " ++ ("x" ** 100) ++ token ++ "!",
        },
    }, .{});
    try expect(guest.complete(a, try runtime.parse(a, raw_response, runtime.max_completion), c));
    const view = try guest.projection(a, c);
    try strings(external_endpoint, view.endpoint.?);
    try strings("Bearer <EXTERNAL_SPEAKER_TOKEN>", view.request.?.headers.Authorization);
    try expect(std.mem.indexOf(u8, view.request.?.body, "\"text\":\"hello\"") != null);
    try strings("denied <REDACTED>!", view.response.?.body);
    try eq(@as(usize, 2), view.response.?.headers.len);
    try strings("content-type", view.response.?.headers[0].name);
    try strings("Bearer <REDACTED>", view.response.?.headers[1].value);
    try expect(view.status == .rejected);
}

test "artifact-disabled grants are visible but cannot send and require explicit acknowledged removal" {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var guest = runtime.Runtime(Host){ .allocator = allocator };
    defer guest.deinit();
    Host.reset();
    const c = try context(a);
    const disabled = try grantCompletion(a, active_id, active_endpoint, false);
    try expect(try guest.action(a, "list", try listAction(a), c));
    try expect(guest.complete(a, disabled, c));
    const grant = (try guest.projection(a, c)).connections[0];
    try strings(active_endpoint, grant.endpoint);
    try expect(!grant.enabled);
    const send = try runtime.parse(a, payload_json, runtime.max_action);
    try expect(try guest.action(a, "send", send, c));
    try expect((try guest.projection(a, c)).status == .unavailable);
    try eq(@as(u32, 0), Host.count);
    try eq(@as(u32, 1), Host.resource_count);
    const revoke = try runtime.parse(a, "{\"action_id\":9,\"endpoint\":\"" ++ active_endpoint ++ "\"}", runtime.max_action);
    try expect(try guest.action(a, "revoke", revoke, c));
    try strings("resource-configure", Host.resource_kind);
    try strings("{\"id\":\"" ++ active_id ++ "\",\"remove\":true}", Host.resource_wire[0..Host.resource_len]);
    try expect((try guest.projection(a, c)).connection_status == .pending);
    try expect(guest.complete(a, disabled, c));
    try expect((try guest.projection(a, c)).connection_status == .unavailable);
    try expect(try guest.action(a, "revoke", revoke, c));
    const removed = try runtime.parse(a, "{\"request_id\":90,\"ok\":true,\"value\":[]}", runtime.max_completion);
    try expect(guest.complete(a, removed, c));
    try eq(@as(usize, 0), (try guest.projection(a, c)).connections.len);
    try expect((try guest.projection(a, c)).connection_status == .ready);
}

test "budget enforces quota and wipes allocated bytes on free" {
    var backing: [128]u8 = undefined;
    var parent = std.heap.FixedBufferAllocator.init(&backing);
    var budget = Budget{ .parent = parent.allocator() };
    const a = budget.allocator();
    try std.testing.expectError(error.OutOfMemory, a.alloc(u8, 16 * 1024 * 1024 + 1));
    const buf = try a.alloc(u8, token.len);
    @memcpy(buf, token);
    a.free(buf);
    try expect(std.mem.allEqual(u8, backing[0..token.len], 0));
    try eq(@as(usize, 0), budget.used);
}

const prefix = "{\"id\":\"0123abcd\",\"kind\":\"task\",\"contextId\":\"session-1\",\"metadata\":{\"" ++ request.extension ++ "\":{\"operationId\":\"" ++ uuid ++ "\",\"messageId\":\"" ++ uuid ++ "\"}},\"status\":";
const accepted = prefix ++ "{\"state\":\"submitted\"}}";
const terminal_status = "{\"state\":\"completed\",\"metadata\":{\"microcrab_reason\":\"no_reply_invoked\",\"total_chunks\":0}}";
const terminal = prefix ++ terminal_status ++ "}";
const event_base = "{\"taskId\":\"0123abcd\",\"contextId\":\"session-1\",\"kind\":";
const submitted = event_base ++ "\"status-update\",\"final\":false,\"status\":{\"state\":\"submitted\"}}";
const working = event_base ++ "\"status-update\",\"final\":false,\"status\":{\"state\":\"working\"}}";
const done = event_base ++ "\"status-update\",\"final\":true,\"status\":" ++ terminal_status ++ "}";
const one_chunk = event_base ++ "\"status-update\",\"final\":true,\"status\":{\"state\":\"completed\",\"metadata\":{\"microcrab_reason\":\"turn_settled\",\"total_chunks\":1}}}";
const working_operation = "{\"operationId\":\"" ++ uuid ++ "\",\"admission\":\"consumed\",\"taskId\":\"0123abcd\",\"contextId\":\"session-1\",\"state\":\"working\",\"reason\":null}";
const closed = "{\"id\":\"0123abcd\",\"contextId\":\"session-1\",\"state\":\"completed\",\"reason\":\"no_reply_invoked\",\"closed\":true}";
const Guest = runtime.Runtime(Host);
const Allocator = std.mem.Allocator;
const Value = std.json.Value;

fn stored(a: Allocator) !Value {
    return runtime.parse(a, "{\"request_id\":98,\"ok\":true,\"value\":{\"ack\":true}}", runtime.max_completion);
}
fn query(a: Allocator, id: u32, operation: []const u8, task_id: []const u8) !Value {
    const raw = try std.json.stringifyAlloc(a, .{ .action_id = id, .session = "session-1", .operation = operation, .task_id = task_id }, .{});
    return runtime.parse(a, raw, runtime.max_action);
}
fn envelope(a: Allocator, rpc: u64, result: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a, "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"result\":{s}}}", .{ rpc, result });
}
fn httpBody(a: Allocator, id: u32, body: []const u8) !Value {
    const raw = try std.json.stringifyAlloc(a, .{ .request_id = id, .ok = true, .value = .{ .status = 200, .headers = .{ .@"x-a2a-extensions" = request.extension }, .body = body } }, .{});
    return runtime.parse(a, raw, runtime.max_completion);
}
fn http(a: Allocator, id: u32, rpc: u64, result: []const u8) !Value {
    return httpBody(a, id, try envelope(a, rpc, result));
}
fn rpcError(a: Allocator, id: u32, rpc: u64, code: i64) !Value {
    const body = try std.json.stringifyAlloc(a, .{ .jsonrpc = "2.0", .id = rpc, .@"error" = .{ .code = code, .message = "safe reason" } }, .{});
    return httpBody(a, id, body);
}
fn sse(a: Allocator, cursor: []const u8, result: []const u8) !Value {
    const raw = try std.json.stringifyAlloc(a, .{ .request_id = 100, .ok = true, .value = .{ .type = "sse-event", .event = "message", .id = cursor, .data = try envelope(a, 15, result) } }, .{});
    return runtime.parse(a, raw, runtime.max_completion);
}
fn chunk(a: Allocator, append: bool, last: bool, text: []const u8) ![]const u8 {
    return std.json.stringifyAlloc(a, .{ .taskId = "0123abcd", .contextId = "session-1", .kind = "artifact-update", .append = append, .lastChunk = last, .artifact = .{ .artifactId = "reply-0", .metadata = .{ .index = 0, .is_final = false, .at_ms = 1 }, .parts = .{.{ .kind = "text", .text = text }} } }, .{});
}
fn loadGrant(guest: *Guest, a: Allocator, c: Value) !void {
    try expect(try guest.action(a, "list", try listAction(a), c));
    try expect(guest.complete(a, try grantCompletion(a, active_id, active_endpoint, true), c));
}
fn startSend(guest: *Guest, a: Allocator, c: Value) !void {
    Host.reset();
    try loadGrant(guest, a, c);
    try expect(try guest.action(a, "send", try runtime.parse(a, payload_json, runtime.max_action), c));
    try eq(@as(u32, 0), Host.count);
    try expect(guest.complete(a, try stored(a), c));
    try eq(@as(u32, 1), Host.count);
}
fn assertRpc(a: Allocator, name: []const u8) !void {
    const wire = try runtime.parse(a, Host.bytes[0..Host.len], runtime.max_action);
    try strings(active_endpoint, a2a.text(a2a.get(wire, "url")).?);
    try strings("POST", a2a.text(a2a.get(wire, "method")).?);
    try strings(active_id, a2a.text(a2a.get(wire, "resource")).?);
    try strings(pin, a2a.text(a2a.get(wire, "config_pin")).?);
    const headers = a2a.get(wire, "headers");
    try strings(request.extension, a2a.text(a2a.get(headers, "X-A2A-Extensions")).?);
    try expect(a2a.get(headers, "Idempotency-Key") == .null and a2a.get(headers, "Authorization") == .null);
    const body = try runtime.parse(a, a2a.text(a2a.get(wire, "body")).?, runtime.max_action);
    try strings(name, a2a.text(a2a.get(body, "method")).?);
    const params = a2a.get(body, "params");
    try eq(@as(usize, 1), params.object.count());
    if (std.mem.eql(u8, name, "microcrab/operations/get")) {
        try strings(uuid, a2a.text(a2a.get(params, "operationId")).?);
    } else try strings("0123abcd", a2a.text(a2a.get(params, "id")).?);
    if (std.mem.eql(u8, name, "tasks/resubscribe")) {
        try strings("sse", a2a.text(a2a.get(wire, "response_mode")).?);
        try strings("text/event-stream", a2a.text(a2a.get(headers, "Accept")).?);
    } else try expect(a2a.get(wire, "response_mode") == .null);
}

test "POST resubscribe receives ordered UTF-8 artifacts and only a distinct terminal settles the stream" {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var guest = Guest{ .allocator = allocator };
    defer guest.deinit();
    const c = try context(a);
    try startSend(&guest, a, c);
    try expect(guest.complete(a, try http(a, 99, 14, accepted), c));
    try assertRpc(a, "tasks/resubscribe");
    const queued = try guest.projection(a, c);
    try expect(queued.status == .queued and queued.reply.?.streaming);
    try expect(guest.complete(a, try sse(a, "0", submitted), c));
    try expect(guest.complete(a, try sse(a, "1", working), c));
    try expect((try guest.projection(a, c)).status == .consumed);
    try expect(guest.complete(a, try sse(a, "2:3", try chunk(a, false, false, "你")), c));
    try eq(@as(usize, 0), (try guest.projection(a, c)).reply.?.chunks.len);
    try expect(guest.complete(a, try sse(a, "2:6", try chunk(a, true, true, "好")), c));
    const partial = (try guest.projection(a, c)).reply.?;
    try strings("你好", partial.chunks[0].message);
    try expect(partial.streaming and partial.status == .working and partial.reason == null);
    try expect(guest.complete(a, try sse(a, "3", one_chunk), c));
    try expect(!guest.complete(a, try sse(a, "3", done), c));
    const complete = (try guest.projection(a, c)).reply.?;
    try expect(complete.status == .completed and complete.reason == .turn_settled and !complete.incomplete and !complete.streaming);
    try eq(@as(u32, 2), Host.count);
}

test "incomplete, mismatched or unordered SSE never invents a terminal or reconnects" {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const c = try context(a);
    const eof = try runtime.parse(a, "{\"request_id\":100,\"ok\":true,\"value\":{\"status\":200}}", runtime.max_completion);
    for ([_]Value{ eof, try sse(a, "1", done), try sse(a, "2:1", try chunk(a, false, false, "你")), try sse(a, "2", try chunk(a, true, true, "bad")), try sse(a, "2", one_chunk) }) |invalid| {
        var guest = Guest{ .allocator = allocator };
        defer guest.deinit();
        try startSend(&guest, a, c);
        try expect(guest.complete(a, try http(a, 99, 14, accepted), c));
        try expect(guest.complete(a, try sse(a, "0", submitted), c));
        try expect(guest.complete(a, try sse(a, "1", working), c));
        try expect(guest.complete(a, invalid, c));
        const partial = (try guest.projection(a, c)).reply.?;
        try expect(!partial.streaming and partial.incomplete and partial.status == .working and partial.reason == null);
        try expect(!guest.complete(a, try sse(a, "2", done), c));
        try eq(@as(u32, 2), Host.count);
        try expect(try guest.action(a, "snapshot", try query(a, 9, uuid, "0123abcd"), c));
        try assertRpc(a, "tasks/get");
        try expect(guest.complete(a, try http(a, 101, 18, terminal), c));
        const recovered = (try guest.projection(a, c)).reply.?;
        try expect(recovered.status == .completed and recovered.reason == .no_reply_invoked and recovered.chunks.len == 0 and !recovered.incomplete);
    }
}

test "uncertain send survives reload and manual operation and close checks never replay a mutation" {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const c = try context(a);
    {
        var guest = Guest{ .allocator = allocator };
        defer guest.deinit();
        try startSend(&guest, a, c);
        try expect(guest.complete(a, try rpcError(a, 99, 14, -32044), c));
        const uncertain = try guest.projection(a, c);
        try expect(uncertain.status == .outcome_unknown and uncertain.reply == null);
        try strings(uuid, uncertain.connections[0].last_operation.?);
    }
    var recovered = Guest{ .allocator = allocator };
    defer recovered.deinit();
    try loadGrant(&recovered, a, c);
    try strings(uuid, (try recovered.projection(a, c)).connections[0].last_operation.?);
    try eq(@as(u32, 1), Host.count);
    try expect(try recovered.action(a, "send", try runtime.parse(a, payload_json, runtime.max_action), c));
    try expect((try recovered.projection(a, c)).status == .operation_already_used);
    try eq(@as(u32, 1), Host.count);
    try expect(try recovered.action(a, "observe", try query(a, 9, uuid, ""), c));
    try assertRpc(a, "microcrab/operations/get");
    try expect(recovered.complete(a, try rpcError(a, 100, 18, -32041), c));
    const absent = try recovered.projection(a, c);
    try expect(absent.status == .outcome_unknown and absent.notice == .not_observed);
    try expect(try recovered.action(a, "observe", try query(a, 10, uuid, ""), c));
    try expect(recovered.complete(a, try http(a, 101, 20, working_operation), c));
    const admitted = try recovered.projection(a, c);
    try expect(admitted.notice == .observed and admitted.status == .consumed);
    try strings("0123abcd", admitted.reply.?.dialogue_id);
    try expect(try recovered.action(a, "close", try query(a, 11, uuid, "00000000"), c));
    try expect(try recovered.action(a, "close", try query(a, 12, other_uuid, "0123abcd"), c));
    try eq(@as(u32, 3), Host.count);
    try expect(try recovered.action(a, "close", try query(a, 13, uuid, "0123abcd"), c));
    try assertRpc(a, "microcrab/dialogues/close");
    try expect(recovered.complete(a, try rpcError(a, 102, 26, -32044), c));
    const uncertain = try recovered.projection(a, c);
    try expect(uncertain.status == .consumed and uncertain.close_unknown and uncertain.notice == .close_unknown);
    try expect(try recovered.action(a, "close", try query(a, 14, uuid, "0123abcd"), c));
    try eq(@as(u32, 4), Host.count);
    try expect(try recovered.action(a, "snapshot", try query(a, 15, uuid, "0123abcd"), c));
    try assertRpc(a, "tasks/get");
    try expect(recovered.complete(a, try http(a, 103, 30, terminal), c));
    const result = try recovered.projection(a, c);
    try expect(result.notice == .snapshot and !result.close_unknown and result.reply.?.reason == .no_reply_invoked);
    try eq(@as(u32, 5), Host.count);
}

test "uncertain or replaced storage ACK never dispatches and new grant incarnations cannot inherit correlation" {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const c = try context(a);
    var guest = Guest{ .allocator = allocator };
    defer guest.deinit();
    Host.reset();
    try loadGrant(&guest, a, c);
    const p = try runtime.parse(a, payload_json, runtime.max_action);
    try expect(try guest.action(a, "send", p, c));
    Host.saved = other_uuid.*;
    try expect(guest.complete(a, try stored(a), c));
    try expect((try guest.projection(a, c)).notice == .storage_failed);
    try expect(!guest.complete(a, try stored(a), c));
    try eq(@as(u32, 0), Host.count);
    try expect(try guest.action(a, "send", p, c));
    try expect(guest.complete(a, try runtime.parse(a, "{\"request_id\":98,\"ok\":false}", runtime.max_completion), c));
    try expect((try guest.projection(a, c)).notice == .storage_failed);
    try eq(@as(u32, 0), Host.count);
    const replaced = try grantCompletion(a, active_id, active_endpoint, true);
    objectSet(&replaced.object.get("value").?.array.items[0], "config_pin", .{ .string = "rotated" });
    try expect(try guest.action(a, "list", try listAction(a), c));
    try expect(guest.complete(a, replaced, c));
    const after = try guest.projection(a, c);
    try expect(after.connections[0].enabled and after.connections[0].last_operation == null and after.operation == null);
}

test "legacy inbox resources remain revocable and never authorize their A2A replacement" {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const c = try context(a);
    var guest = Guest{ .allocator = allocator };
    defer guest.deinit();
    Host.reset();
    const old = try grantCompletion(a, legacy_id, legacy_endpoint, true);
    try expect(try guest.action(a, "list", try listAction(a), c));
    try expect(guest.complete(a, old, c));
    const entry = (try guest.projection(a, c)).connections[0];
    try strings(legacy_endpoint, entry.endpoint);
    try expect(!entry.enabled and entry.last_operation == null);
    const legacy = try runtime.parse(a, "{\"action_id\":9,\"endpoint\":\"" ++ legacy_endpoint ++ "\",\"token\":\"" ++ token ++ "\"}", runtime.max_action);
    try expect(try guest.action(a, "authorize", legacy, c));
    try eq(@as(u32, 1), Host.resource_count);
    try expect(try guest.action(a, "send", try runtime.parse(a, payload_json, runtime.max_action), c));
    try expect(Host.saved == null and Host.count == 0);
    try expect(try guest.action(a, "revoke", legacy, c));
    try strings("{\"id\":\"" ++ legacy_id ++ "\",\"remove\":true}", Host.resource_wire[0..Host.resource_len]);
}

test "only matching negotiated Task identities can confirm an admission" {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const c = try context(a);
    const unnegotiated = try http(a, 99, 14, accepted);
    objectSet(unnegotiated.object.getPtr("value").?, "headers", .null);
    const wrong_op = try std.mem.replaceOwned(u8, a, accepted, uuid, other_uuid);
    const wrong_session = try std.mem.replaceOwned(u8, a, accepted, "session-1", "session-2");
    for ([_]Value{ unnegotiated, try http(a, 99, 14, wrong_op), try http(a, 99, 14, wrong_session), try http(a, 99, 15, accepted), try httpBody(a, 99, "{\"status\":\"queued\"}"), try httpBody(a, 99, "{\"jsonrpc\":\"2.0\",\"id\":14,\"id\":14,\"result\":" ++ accepted ++ "}") }) |wrong| {
        var guest = Guest{ .allocator = allocator };
        defer guest.deinit();
        try startSend(&guest, a, c);
        try expect(guest.complete(a, wrong, c));
        const result = try guest.projection(a, c);
        try expect(result.status == .outcome_unknown and result.reply == null);
        try eq(@as(u32, 1), Host.count);
    }
}

test "the active stream permits exact explicit close, observes not-ready and waits for terminal evidence" {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const c = try context(a);
    var guest = Guest{ .allocator = allocator };
    defer guest.deinit();
    try startSend(&guest, a, c);
    try expect(guest.complete(a, try http(a, 99, 14, accepted), c));
    try expect(guest.complete(a, try sse(a, "0", submitted), c));
    try expect(try guest.action(a, "close", try query(a, 9, uuid, "0123abcd"), c));
    try expect(guest.complete(a, try rpcError(a, 101, 18, -32043), c));
    const waiting = try guest.projection(a, c);
    try expect(waiting.notice == .not_ready and waiting.reply.?.streaming and waiting.status == .queued);
    try expect(guest.complete(a, try sse(a, "1", working), c));
    try expect(try guest.action(a, "close", try query(a, 10, uuid, "0123abcd"), c));
    try expect(guest.complete(a, try http(a, 102, 20, closed), c));
    const confirmed = try guest.projection(a, c);
    try expect(confirmed.notice == .closed and confirmed.reply.?.reason == .no_reply_invoked);
    try expect(guest.complete(a, try sse(a, "2", done), c));
    try expect(!(try guest.projection(a, c)).reply.?.streaming);
    try eq(@as(u32, 4), Host.count);
}

test "Task artifacts must match their state, terminal reason and total" {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const artifact = ",\"artifacts\":[{\"artifactId\":\"reply-0\",\"metadata\":{\"index\":0,\"is_final\":false},\"parts\":[{\"kind\":\"text\",\"text\":\"Hello\"}]}]}";
    for ([_][]const u8{
        prefix ++ "{\"state\":\"submitted\"}" ++ artifact,
        prefix ++ terminal_status ++ artifact,
        prefix ++ "{\"state\":\"completed\",\"metadata\":{\"microcrab_reason\":\"turn_settled\",\"total_chunks\":0}}}",
        prefix ++ "{\"state\":\"completed\",\"metadata\":{\"microcrab_reason\":\"no_reply_invoked\",\"total_chunks\":1}}" ++ artifact,
    }) |body| {
        const value = try runtime.parse(a, body, runtime.max_completion);
        try std.testing.expectError(error.InvalidA2aResponse, a2a.task(a, value, "session-1", uuid, null));
    }
}

test "bounded reply projection omits empty rows and redacts token-shaped response text" {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var guest = Guest{ .allocator = allocator };
    defer guest.deinit();
    const c = try context(a);
    try startSend(&guest, a, c);
    const first = "begin " ++ token ++ " " ++ ("a " ** 4070);
    const body = prefix ++ "{\"state\":\"completed\",\"metadata\":{\"microcrab_reason\":\"turn_settled\",\"total_chunks\":2}},\"artifacts\":[" ++
        "{\"artifactId\":\"reply-0\",\"metadata\":{\"index\":0,\"is_final\":false},\"parts\":[{\"kind\":\"text\",\"text\":\"" ++ first ++ "\"}]}," ++
        "{\"artifactId\":\"reply-1\",\"metadata\":{\"index\":1,\"is_final\":true},\"parts\":[{\"kind\":\"text\",\"text\":\"你好\"}]}]}";
    try expect(guest.complete(a, try http(a, 99, 14, body), c));
    const projected = (try guest.projection(a, c)).reply.?;
    try expect(projected.truncated and !projected.incomplete and !projected.streaming);
    try eq(@as(usize, 1), projected.chunks.len);
    try expect(std.mem.startsWith(u8, projected.chunks[0].message, "begin <REDACTED> "));
    try eq(@as(u32, 1), Host.count);
}
