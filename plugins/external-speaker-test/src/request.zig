const std = @import("std");

pub const message_limit = 8192;
pub const token_min = 43;
pub const token_limit = 128;
pub const receipt_limit = 1024;
pub const endpoint_limit = 460;
const path_prefix = "/api/v1/a2a/sessions/";
pub const extension = "urn:microcrab:a2a:external-dialogue:v1";
const bearer_placeholder = "Bearer <EXTERNAL_SPEAKER_TOKEN>";
const origin_rules = @import("origin.zig");

pub fn validEndpoint(endpoint: []const u8) bool {
    if (endpoint.len > endpoint_limit) return false;
    const at = std.mem.indexOf(u8, endpoint, path_prefix) orelse return false;
    if (!origin_rules.valid(endpoint[0..at])) return false;
    return validSession(endpoint[at + path_prefix.len ..]);
}

/// Legacy grants are inventory entries for explicit revocation only.
pub fn legacyEndpoint(endpoint: []const u8) bool {
    const prefix = "/api/v1/sessions/";
    const suffix = "/inbox";
    if (endpoint.len > endpoint_limit or !std.mem.endsWith(u8, endpoint, suffix)) return false;
    const at = std.mem.indexOf(u8, endpoint, prefix) orelse return false;
    const start = at + prefix.len;
    const end = endpoint.len - suffix.len;
    return start < end and origin_rules.valid(endpoint[0..at]) and validSession(endpoint[start..end]);
}

pub fn currentEndpoint(a: std.mem.Allocator, origin: []const u8, session: []const u8) ![]const u8 {
    if (!origin_rules.valid(origin)) return error.InvalidEndpoint;
    if (!validSession(session)) return error.InvalidSession;
    return std.fmt.allocPrint(a, "{s}" ++ path_prefix ++ "{s}", .{ origin, session });
}

pub fn destination(endpoint: []const u8) []const u8 {
    std.debug.assert(validEndpoint(endpoint));
    return endpoint[std.mem.lastIndexOfScalar(u8, endpoint, '/').? + 1 ..];
}

const Headers = struct {
    @"Content-Type": []const u8 = "application/json",
    @"X-A2A-Extensions": []const u8 = extension,
    @"Idempotency-Key": ?[]const u8 = null,
    Accept: ?[]const u8 = null,
};
pub const Inspection = struct {
    url: []const u8,
    method: []const u8 = "POST",
    headers: struct {
        Authorization: []const u8 = bearer_placeholder,
        @"Content-Type": []const u8 = "application/json",
        @"X-A2A-Extensions": []const u8 = extension,
        @"Idempotency-Key": []const u8,
    },
    body: []const u8,
};

pub fn validSession(id: []const u8) bool {
    if (id.len == 0 or id.len > 128) return false;
    for (id) |byte| if (!identifierByte(byte)) return false;
    return true;
}

pub fn validToken(token: []const u8) bool {
    if (token.len < token_min or token.len > token_limit) return false;
    for (token) |byte| if (!identifierByte(byte)) return false;
    return true;
}

pub fn identifierByte(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte == '-' or byte == '_';
}

pub fn validOperation(id: []const u8) bool {
    return observableOperation(id) and id[14] == '4' and std.mem.indexOfScalar(u8, "89ab", id[19]) != null;
}

/// Existing receipts may use any canonical UUID, including derived identities.
pub fn observableOperation(id: []const u8) bool {
    if (id.len != 36) return false;
    for (id, 0..) |byte, offset| {
        switch (offset) {
            8, 13, 18, 23 => if (byte != '-') return false,
            else => if (!(std.ascii.isDigit(byte) or (byte >= 'a' and byte <= 'f'))) return false,
        }
    }
    return true;
}

pub fn validMessage(message: []const u8) bool {
    if (message.len == 0 or message.len > message_limit) return false;
    const view = std.unicode.Utf8View.init(message) catch return false;
    var it = view.iterator();
    // At most one codepoint per byte, and the input was validated above.
    for (0..message.len) |_| {
        const c = it.nextCodepoint() orelse return false;
        switch (c) { // Rust str::trim's Unicode White_Space property.
            0x09...0x0d, 0x20, 0x85, 0xa0, 0x1680, 0x2000...0x200a, 0x2028, 0x2029, 0x202f, 0x205f, 0x3000 => {},
            else => return true,
        }
    }
    return false;
}

pub const Method = enum {
    send,
    subscribe,
    observe,
    snapshot,
    close,

    fn wireName(self: Method) []const u8 {
        return switch (self) {
            .send => "message/send",
            .subscribe => "tasks/resubscribe",
            .observe => "microcrab/operations/get",
            .snapshot => "tasks/get",
            .close => "microcrab/dialogues/close",
        };
    }
};

/// One POST per RPC. The request id correlates responses independently of the admission UUID.
pub const Request = struct {
    url: []const u8,
    method: Method,
    id: u64,
    operation: ?[]const u8,
    body: []const u8,

    pub fn prepare(a: std.mem.Allocator, url: []const u8, method: Method, action: u32, identity: []const u8, message: []const u8) !Request {
        if (!validEndpoint(url)) return error.InvalidEndpoint;
        switch (method) {
            .send => if (!validOperation(identity)) return error.InvalidOperation,
            .observe => if (!observableOperation(identity)) return error.InvalidOperation,
            else => if (!validDialogueId(identity)) return error.InvalidDialogue,
        }
        if (method == .send and !validMessage(message)) return error.InvalidMessage;
        const id = @as(u64, action) * 2 + @as(u64, @intFromBool(method == .subscribe));
        const body = switch (method) {
            .send => try encode(a, id, method, .{
                .message = .{
                    .kind = "message",
                    .role = "user",
                    .messageId = identity,
                    .parts = .{.{ .kind = "text", .text = message }},
                },
                .configuration = .{ .blocking = false, .acceptedOutputModes = .{"text/plain"} },
            }),
            .observe => try encode(a, id, method, .{ .operationId = identity }),
            .snapshot, .subscribe, .close => try encode(a, id, method, .{ .id = identity }),
        };
        return .{ .url = url, .method = method, .id = id, .operation = if (method == .send) identity else null, .body = body };
    }

    fn encode(a: std.mem.Allocator, id: u64, method: Method, params: anytype) ![]const u8 {
        return std.json.stringifyAlloc(a, .{ .jsonrpc = "2.0", .id = id, .method = method.wireName(), .params = params }, .{});
    }

    pub fn inspection(self: Request) Inspection {
        return .{ .url = self.url, .headers = .{ .@"Idempotency-Key" = self.operation.? }, .body = self.body };
    }

    /// The Host owns Authorization and verifies this URL and configuration pin.
    pub fn json(self: Request, a: std.mem.Allocator, grant_id: []const u8, pin: []const u8) ![]u8 {
        const streaming = self.method == .subscribe;
        return std.json.stringifyAlloc(a, .{
            .resource = grant_id,
            .config_pin = pin,
            .url = self.url,
            .method = "POST",
            .headers = Headers{ .@"Idempotency-Key" = self.operation, .Accept = if (streaming) "text/event-stream" else null },
            .body = self.body,
            .response_mode = if (streaming) @as(?[]const u8, "sse") else null,
        }, .{ .emit_null_optional_fields = false });
    }

    pub fn preview(self: Request, a: std.mem.Allocator) ![]u8 {
        var output = std.ArrayList(u8).init(a);
        errdefer output.deinit();
        const writer = output.writer();
        // -q must be first: ignore curlrc, which can enable redirects, cookies, etc.
        try writer.writeAll("curl -q --proto '=https,http' --globoff --request POST --header '" ++ "Authorization: " ++ bearer_placeholder ++ "' --header 'Content-Type: application/json' --header 'X-A2A-Extensions: " ++ extension ++ "' --header 'Idempotency-Key: ");
        try writer.writeAll(self.operation.?);
        try writer.writeAll("' --data-binary ");
        try shellQuote(writer, self.body);
        try writer.writeAll(" --url ");
        try shellQuote(writer, self.url);
        return output.toOwnedSlice();
    }
};

fn shellQuote(writer: anytype, text: []const u8) !void {
    try writer.writeByte('\'');
    for (text) |byte| {
        if (byte == '\'') try writer.writeAll("'\\''") else try writer.writeByte(byte);
    }
    try writer.writeByte('\'');
}

pub fn validDialogueId(id: []const u8) bool {
    if (id.len != 8) return false;
    for (id) |byte| if (!(std.ascii.isDigit(byte) or (byte >= 'a' and byte <= 'f'))) return false;
    return true;
}
