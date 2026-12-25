const std = @import("std");
const shared = @import("shared");
const request = @import("request.zig");
const origin_rules = @import("origin.zig");
const a2a = @import("a2a.zig");
const get = a2a.get;
const text = a2a.text;
const number = a2a.number;
const Connection = struct { endpoint: []const u8, name: []const u8, enabled: bool, last_operation: ?[]const u8 = null };
const Grant = struct { id: []const u8, pin: []const u8, endpoint: []const u8, enabled: bool };
const ConnectionStatus = enum { pending, ready, unavailable };
const Control = enum { list, authorize, revoke };
const max_grants = 32; // Production PluginResources bound, including disabled artifacts.
const resource_prefix = "speaker-";
const resource_id_len = resource_prefix.len + std.base64.url_safe_no_pad.Encoder.calcSize(32);
const Header = struct { name: []const u8, value: []const u8 };
const HttpResponse = struct {
    status: u16,
    headers: []const Header,
    body: []const u8,
    truncated: bool = false,
};
const ReplyView = struct {
    dialogue_id: []const u8,
    status: a2a.State,
    chunks: []const a2a.Chunk,
    reason: ?a2a.Reason,
    streaming: bool,
    incomplete: bool,
    truncated: bool,
};
const Notice = enum {
    pending,
    observed,
    no_alias,
    snapshot,
    closed,
    not_observed,
    task_not_found,
    not_ready,
    observation_failed,
    close_unknown,
    conflict,
    unsupported,
    storage_failed,
    invalid_result,
};
const Pending = struct { request_id: u32, rpc: u64, method: request.Method, stored_wire: ?[]const u8 = null };
const Value = std.json.Value;
const equal = std.mem.eql;

pub const max_context = 8192;
pub const max_action = 56 * 1024;
pub const max_completion = 128 * 1024;
// Match the Host SSE frame ceiling. JSON escaping can expand 8 KiB of raw
// reply text to nearly 48 KiB; decoded messages keep their separate limit.
const max_reply_event_data_bytes = 64 * 1024;
pub const unchanged = "{\"schema_version\":1}";
const Target = enum(u1) { sidebar, @"expanded-page" };
const Status = enum {
    invalid_message,
    invalid_operation,
    unavailable,
    preview,
    pending,
    queued,
    consumed,
    rejected,
    outcome_unknown,
    operation_already_used,
};

const Scope = struct {
    session: []const u8,
    origin: []const u8,
    mount: []const u8,
    generation: u32,
    history: u32,
};

const Panel = struct {
    session: [128]u8 = undefined,
    session_len: usize = 0,
    origin: [origin_rules.max_len]u8 = undefined,
    origin_len: usize = 0,
    mount: [256]u8 = undefined,
    mount_len: usize = 0,
    generation: u32 = 0,
    history: u32 = 0,
    action_id: ?u32 = null,
    preview: ?[]u8 = null,
    preview_operation: ?[36]u8 = null,
    operation: ?[36]u8 = null,
    pending: ?Pending = null,
    query_id: ?u32 = null,
    notice: ?Notice = null,
    close_unknown: bool = false,
    url: ?[]const u8 = null,
    pin: ?[]const u8 = null,
    status: ?Status = null,
    http_status: ?u16 = null,
    inspection_arena: ?std.heap.ArenaAllocator = null,
    inspection: ?request.Inspection = null,
    response: ?HttpResponse = null,
    reply: ?a2a.Reply = null,
    reply_arena: ?std.heap.ArenaAllocator = null,
    stream: ?a2a.Stream = null,
    reply_pending: ?u32 = null,
    external: bool = false,
    connection_pending: ?struct { request_id: u32, action: Control, resource: [resource_id_len]u8 } = null,
    connection_action_id: ?u32 = null,
    connection_status: ?ConnectionStatus = null,
    grants_arena: ?std.heap.ArenaAllocator = null,
    grants: []const Grant = &.{},

    fn clearInspection(self: *Panel, a: std.mem.Allocator) void {
        if (self.preview) |value| a.free(value);
        if (self.inspection_arena) |*arena| arena.deinit();
        self.preview = null;
        self.inspection_arena = null;
        self.inspection = null;
        self.response = null;
        self.query_id = null;
        self.notice = null;
        self.close_unknown = false;
        self.url = null;
        self.pin = null;
        self.pending = null;
        if (self.reply_arena) |*arena| arena.deinit();
        self.reply_arena = null;
        self.reply = null;
        self.stream = null;
        self.reply_pending = null;
        self.external = false;
    }

    fn deinit(self: *Panel, a: std.mem.Allocator) void {
        self.clearInspection(a);
        self.clearGrants();
    }

    fn clearGrants(self: *Panel) void {
        if (self.grants_arena) |*arena| arena.deinit();
        self.grants_arena = null;
        self.grants = &.{};
    }

    fn matches(self: *const Panel, scope: Scope) bool {
        return self.generation == scope.generation and self.history == scope.history and
            equal(u8, scope.session, self.session[0..self.session_len]) and
            equal(u8, scope.origin, self.origin[0..self.origin_len]) and
            equal(u8, scope.mount, self.mount[0..self.mount_len]);
    }

    fn reset(self: *Panel, a: std.mem.Allocator, scope: Scope) void {
        self.deinit(a);
        self.* = .{};
        @memcpy(self.session[0..scope.session.len], scope.session);
        @memcpy(self.origin[0..scope.origin.len], scope.origin);
        self.origin_len = scope.origin.len;
        @memcpy(self.mount[0..scope.mount.len], scope.mount);
        self.session_len = scope.session.len;
        self.mount_len = scope.mount.len;
        self.generation = scope.generation;
        self.history = scope.history;
        std.debug.assert(self.matches(scope));
    }
};

pub const Projection = struct {
    origin: []const u8,
    host_credentials: bool = true,
    session: ?[]const u8 = null,
    issue: ?enum { unsupported_origin, no_session } = null,
    action_id: ?u32 = null,
    status: ?Status = null,
    http_status: ?u16 = null,
    locale: ?[]const u8 = null,
    query_id: ?u32 = null,
    notice: ?Notice = null,
    close_unknown: bool = false,
    preview: ?[]const u8 = null,
    preview_operation: ?[]const u8 = null,
    operation: ?[]const u8 = null,
    endpoint: ?[]const u8 = null,
    request: ?request.Inspection = null,
    response: ?HttpResponse = null,
    reply: ?ReplyView = null,
    connection_action_id: ?u32 = null,
    connection_status: ?ConnectionStatus = null,
    connections: []const Connection = &.{},
};

pub fn parse(a: std.mem.Allocator, source: []const u8, max: usize) !Value {
    if (source.len > max) return error.InputTooLarge;
    const doc = try std.json.parseFromSliceLeaky(shared.json.UniqueValue(true), a, source, .{ .max_value_len = max });
    return doc.value;
}

fn isTrue(value: Value) bool {
    return value == .bool and value.bool;
}

pub fn surface(ctx: Value) ?Target {
    const name = text(get(get(ctx, "surface"), "target")) orelse return null;
    return std.meta.stringToEnum(Target, name);
}

fn currentOrigin(ctx: Value) ?[]const u8 {
    const origin = text(get(ctx, "server_origin")) orelse return null;
    return if (origin_rules.valid(origin)) origin else null;
}

fn resourceId(endpoint: []const u8) [resource_id_len]u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(endpoint, &digest, .{});
    var id: [resource_id_len]u8 = undefined;
    @memcpy(id[0..resource_prefix.len], resource_prefix);
    _ = std.base64.url_safe_no_pad.Encoder.encode(id[resource_prefix.len..], &digest);
    return id;
}

fn readyGrant(panel: *const Panel, endpoint: []const u8) ?Grant {
    if (panel.connection_status != .ready) return null;
    for (panel.grants) |grant| {
        if (grant.enabled and equal(u8, grant.endpoint, endpoint)) return grant;
    }
    return null;
}

fn storeGrants(a: std.mem.Allocator, panel: *Panel, value: Value) !void {
    if (value != .array or value.array.items.len > max_grants) return error.InvalidConnections;
    var arena = std.heap.ArenaAllocator.init(a);
    errdefer arena.deinit();
    const storage = arena.allocator();
    const grants = try storage.alloc(Grant, value.array.items.len);
    var count: usize = 0;
    for (value.array.items) |entry| {
        const id = text(get(entry, "id")) orelse return error.InvalidConnections;
        const endpoint = text(get(entry, "endpoint")) orelse return error.InvalidConnections;
        if ((!request.validEndpoint(endpoint) and !request.legacyEndpoint(endpoint)) or !equal(u8, id, &resourceId(endpoint))) continue;
        const methods = get(entry, "methods");
        const only_post = methods == .array and methods.array.items.len == 1 and equal(u8, text(methods.array.items[0]) orelse "", "POST");
        const pin = text(get(entry, "config_pin")) orelse return error.InvalidConnections;
        const enabled = get(entry, "enabled");
        if (pin.len == 0 or pin.len > 128 or enabled != .bool) return error.InvalidConnections;
        grants[count] = .{
            .id = try storage.dupe(u8, id),
            .pin = try storage.dupe(u8, pin),
            .endpoint = try storage.dupe(u8, endpoint),
            .enabled = enabled.bool and request.validEndpoint(endpoint) and only_post and
                isTrue(get(entry, "has_authorization")) and equal(u8, text(get(entry, "authorization_scheme")) orelse "", "bearer"),
        };
        count += 1;
    }
    panel.clearGrants();
    panel.grants_arena = arena;
    panel.grants = grants[0..count];
}

// Host storage is partitioned by Server, owner and plugin. Include the
// active Session and exact grant incarnation, never the message or bearer.
fn correlationKey(session: []const u8, grant: Grant) [49]u8 {
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    hash.update(session);
    hash.update("\x00");
    hash.update(grant.id);
    hash.update("\x00");
    hash.update(grant.pin);
    const digest = hash.finalResult();
    var key: [49]u8 = undefined;
    @memcpy(key[0..6], "a2a-v1");
    _ = std.base64.url_safe_no_pad.Encoder.encode(key[6..], &digest);
    return key;
}

fn pinnedGrant(panel: *const Panel) ?Grant {
    const grant = readyGrant(panel, panel.url orelse return null) orelse return null;
    if (!equal(u8, grant.pin, panel.pin orelse return null)) return null;
    return grant;
}

fn projectReply(a: std.mem.Allocator, reply: *const a2a.Reply) !ReplyView {
    const chunks = try a.alloc(a2a.Chunk, reply.chunks.len);
    var remaining: usize = 8192;
    var kept: usize = 0;
    for (reply.chunks.constSlice(), chunks) |chunk, *safe| {
        const visible = @min(chunk.message.len, remaining);
        safe.* = chunk;
        safe.message = try redactResponseText(a, chunk.message, visible);
        if (safe.message.len == 0) break;
        kept += 1;
        remaining -= visible;
        if (remaining == 0) break;
    }
    return .{ .dialogue_id = &reply.id, .status = reply.state, .reason = reply.reason, .chunks = chunks[0..kept], .streaming = reply.stream == .active, .incomplete = reply.stream == .incomplete, .truncated = reply.total > 8192 };
}

/// A known-length literal valid key cannot survive in the retained response,
/// even embedded in a longer identifier. This cannot decode transformed echoes.
fn redactResponseText(a: std.mem.Allocator, input: []const u8, limit: usize) ![]const u8 {
    var end = @min(input.len, limit);
    for (0..3) |_| {
        if (end == input.len or (input[end] & 0xc0) != 0x80) break;
        end -= 1;
    }
    var out = std.ArrayList(u8).init(a);
    errdefer out.deinit();
    var start: usize = 0;
    for (0..end + 1) |i| {
        if (i < end and request.identifierByte(input[i])) continue;
        const cut_run = i == end and end < input.len and request.identifierByte(input[end]);
        if (i > start and (i - start >= request.token_min or cut_run)) {
            try out.appendSlice("<REDACTED>");
        } else try out.appendSlice(input[start..i]);
        if (i < end) try out.append(input[i]);
        start = i + 1;
    }
    return out.toOwnedSlice();
}

fn sensitiveHeader(key: []const u8) bool {
    const names = [_][]const u8{
        "authorization",    "proxy-authorization", "authentication-info", "proxy-authentication-info",
        "www-authenticate", "proxy-authenticate",  "cookie",              "set-cookie",
        "set-cookie2",
    };
    for (names) |name| if (std.ascii.eqlIgnoreCase(key, name)) return true;
    return false;
}

fn storeResponse(panel: *Panel, value: Value, status: u16, body: []const u8) !void {
    const arena = if (panel.inspection_arena) |*owned| owned else return error.MissingRequest;
    const a = arena.allocator();
    const map = get(value, "headers");
    const headers: []const Header = if (map == .object) blk: {
        const max_headers = 32;
        const count = @min(map.object.count(), max_headers);
        const entries = try a.alloc(Header, count);
        var kept: usize = 0;
        for (map.object.keys()[0..count], map.object.values()[0..count]) |key, entry| {
            if (sensitiveHeader(key)) continue;
            const header_value = text(entry) orelse continue;
            entries[kept] = .{
                .name = try redactResponseText(a, key, 128),
                .value = try redactResponseText(a, header_value, 1024),
            };
            kept += 1;
        }
        break :blk entries[0..kept];
    } else &.{};
    panel.response = .{
        .status = status,
        .headers = headers,
        .body = try redactResponseText(a, body, request.receipt_limit),
        .truncated = body.len > request.receipt_limit or isTrue(get(value, "truncated")),
    };
}

fn scoped(ctx: Value) ?Scope {
    const origin = currentOrigin(ctx) orelse return null;
    if (!isTrue(get(ctx, "target_visible"))) return null;
    const session = text(get(ctx, "session_id")) orelse return null;
    if (!request.validSession(session)) return null;
    const mount = text(get(get(ctx, "surface"), "surface_id")) orelse return null;
    if (mount.len == 0 or mount.len > 256) return null;
    return .{
        .session = session,
        .origin = origin,
        .mount = mount,
        .generation = number(u32, get(ctx, "surface_generation")) orelse return null,
        .history = number(u32, get(ctx, "history_generation")) orelse return null,
    };
}

pub fn Runtime(comptime Host: type) type {
    return struct {
        const Self = @This();
        panels: [2]Panel = .{ .{}, .{} },
        allocator: std.mem.Allocator,

        pub fn deinit(self: *Self) void {
            for (&self.panels) |*panel| panel.deinit(self.allocator);
        }

        fn control(self: *Self, panel: *Panel, method: Control, payload: Value) !bool {
            if (panel.connection_pending != null or panel.pending != null) return false;
            panel.connection_action_id = number(u32, get(payload, "action_id")) orelse return false;
            panel.connection_status = .unavailable;
            var resource: [resource_id_len]u8 = undefined;
            const request_id = if (method == .list) blk: {
                resource = [_]u8{0} ** resource_id_len;
                break :blk Host.resources("resource-list", "{}");
            } else blk: {
                const endpoint = text(get(payload, "endpoint")) orelse return true;
                if (!request.validEndpoint(endpoint) and !(method == .revoke and request.legacyEndpoint(endpoint))) return true;
                resource = resourceId(endpoint);
                const serialized = if (method == .authorize) wire: {
                    const token = text(get(payload, "token")) orelse return true;
                    if (!request.validToken(token)) return true;
                    var header_buffer: [7 + request.token_limit]u8 = undefined;
                    defer std.crypto.utils.secureZero(u8, &header_buffer);
                    const authorization = try std.fmt.bufPrint(&header_buffer, "Bearer {s}", .{token});
                    break :wire try std.json.stringifyAlloc(self.allocator, .{
                        .id = &resource,
                        .endpoint = endpoint,
                        .enabled = true,
                        .authorization = authorization,
                        .methods = .{"POST"},
                    }, .{});
                } else try std.json.stringifyAlloc(self.allocator, .{ .id = &resource, .remove = true }, .{});
                defer {
                    if (method == .authorize) std.crypto.utils.secureZero(u8, serialized);
                    self.allocator.free(serialized);
                }
                break :blk Host.resources("resource-configure", serialized);
            };
            if (request_id) |id| {
                panel.connection_pending = .{ .request_id = id, .action = method, .resource = resource };
                panel.connection_status = .pending;
            }
            return true;
        }

        /// Pending effects already have a local loading state in the view.
        /// Publish the authoritative result once when the Host settles the effect.
        pub fn actionNeedsProjection(self: *const Self, name: []const u8, ctx: Value) bool {
            const target = surface(ctx) orelse return true;
            const panel = &self.panels[@intFromEnum(target)];
            if (std.meta.stringToEnum(request.Method, name) != null) return panel.pending == null;
            if (equal(u8, name, "preview")) return true;
            return panel.connection_pending == null;
        }

        fn lastOperation(self: *const Self, session: []const u8, grant: Grant) ?[36]u8 {
            if (!grant.enabled) return null;
            const raw = Host.read(&correlationKey(session, grant)) orelse return null;
            defer self.allocator.free(raw);
            return if (request.validOperation(raw)) raw[0..36].* else null;
        }

        fn projectConnections(self: *const Self, a: std.mem.Allocator, panel: *const Panel, session: []const u8) ![]const Connection {
            const connections = try a.alloc(Connection, panel.grants.len);
            for (panel.grants, connections) |grant, *connection| {
                const url = grant.endpoint;
                const label = if (url.len <= 80) url else try std.fmt.allocPrint(a, "…{s}", .{url[url.len - 77 ..]});
                connection.* = .{ .endpoint = url, .name = label, .enabled = grant.enabled };
                if (panel.connection_status == .ready) {
                    if (self.lastOperation(session, grant)) |operation| connection.last_operation = try a.dupe(u8, &operation);
                }
            }
            return connections;
        }

        pub fn projection(self: *const Self, a: std.mem.Allocator, ctx: Value) !Projection {
            const origin = currentOrigin(ctx) orelse return .{ .origin = "", .issue = .unsupported_origin };
            var out = Projection{ .origin = origin, .locale = text(get(ctx, "locale")) };
            const target = surface(ctx) orelse return out;
            const scope = scoped(ctx) orelse {
                out.issue = .no_session;
                return out;
            };
            out.session = scope.session;
            const panel = &self.panels[@intFromEnum(target)];
            if (!panel.matches(scope)) return out;
            out.action_id = panel.action_id;
            out.status = panel.status;
            out.http_status = panel.http_status;
            out.query_id = panel.query_id;
            out.notice = panel.notice;
            out.close_unknown = panel.close_unknown;
            out.preview = panel.preview;
            out.preview_operation = if (panel.preview_operation) |*id| id else null;
            out.operation = if (panel.operation) |*id| id else null;
            out.request = panel.inspection;
            out.endpoint = if (panel.external) panel.url else null;
            out.response = panel.response;
            if (panel.reply) |*reply| out.reply = try projectReply(a, reply);
            out.connection_action_id = panel.connection_action_id;
            out.connection_status = panel.connection_status;
            out.connections = try self.projectConnections(a, panel, scope.session);
            return out;
        }

        fn bind(self: *Self, panel: *Panel, url: []const u8, external: bool, grant: ?Grant) !std.mem.Allocator {
            panel.clearInspection(self.allocator);
            panel.operation = null;
            panel.preview_operation = null;
            panel.http_status = null;
            panel.inspection_arena = std.heap.ArenaAllocator.init(self.allocator);
            const storage = panel.inspection_arena.?.allocator();
            panel.url = try storage.dupe(u8, url);
            panel.external = external;
            if (grant) |g| panel.pin = try storage.dupe(u8, g.pin);
            return storage;
        }

        pub fn action(self: *Self, a: std.mem.Allocator, name: []const u8, payload: Value, ctx: Value) !bool {
            if (!isTrue(get(ctx, "user_action")) or get(ctx, "tool_invocation") != .null) return false;
            const target = surface(ctx) orelse return false;
            const scope = scoped(ctx) orelse return false;
            const panel = &self.panels[@intFromEnum(target)];
            if (!panel.matches(scope)) panel.reset(self.allocator, scope);
            if (std.meta.stringToEnum(Control, name)) |method| return self.control(panel, method, payload);
            const preview = equal(u8, name, "preview");
            const method = if (preview) request.Method.send else std.meta.stringToEnum(request.Method, name) orelse return false;
            if (method == .subscribe or panel.pending != null or panel.connection_pending != null) return false;
            const submitted_session = text(get(payload, "session")) orelse return false;
            if (!equal(u8, submitted_session, scope.session)) return false;
            const action_id = number(u32, get(payload, "action_id")) orelse return false;
            const operation = text(get(payload, "operation")) orelse "";
            const external = get(payload, "endpoint") != .null;
            const url = if (external) text(get(payload, "endpoint")) orelse return false else try request.currentEndpoint(a, scope.origin, scope.session);
            const grant = readyGrant(panel, url);
            if (panel.reply_pending != null and equal(u8, panel.url orelse "", url)) {
                // A live subscription owns this view's artifact history. A user
                // can still close or check this exact operation during the stream.
                if ((method != .close and method != .observe) or panel.operation == null or
                    !equal(u8, &panel.operation.?, operation)) return false;
            }
            if (method != .send) {
                panel.query_id = action_id;
                panel.notice = .observation_failed;
                const g = grant orelse return true;
                if (!request.observableOperation(operation)) return true;
                const same = panel.operation != null and equal(u8, &panel.operation.?, operation) and
                    equal(u8, panel.url orelse "", url) and pinnedGrant(panel) != null;
                const identity = if (method == .observe) blk: {
                    if (!same) {
                        _ = try self.bind(panel, url, external, grant);
                        panel.query_id = action_id;
                        panel.action_id = action_id;
                        panel.operation = operation[0..36].*;
                        panel.status = .outcome_unknown;
                    }
                    break :blk operation;
                } else blk: {
                    const reply = if (panel.reply) |*r| r else return true;
                    const alias = text(get(payload, "task_id")) orelse return true;
                    if (!same or !equal(u8, &reply.id, alias)) return true;
                    if (method == .close and (reply.state.terminal() or panel.close_unknown)) return true;
                    break :blk alias;
                };
                const rpc = try request.Request.prepare(a, url, method, action_id, identity, "");
                const wire = try rpc.json(a, g.id, g.pin);
                panel.notice = .observation_failed;
                if (Host.net(wire)) |id| {
                    panel.pending = .{ .request_id = id, .rpc = rpc.id, .method = method };
                    panel.notice = .pending;
                } else if (method == .close) markCloseUnknown(panel);
                return true;
            }
            panel.action_id = action_id;
            const storage = try self.bind(panel, url, external, grant);
            if (external and grant == null) {
                panel.url = null;
                panel.status = .unavailable;
                return true;
            }
            const prepared = request.Request.prepare(storage, panel.url.?, .send, action_id, operation, text(get(payload, "message")) orelse "") catch |err| {
                panel.status = switch (err) {
                    error.InvalidOperation => .invalid_operation,
                    error.InvalidMessage => .invalid_message,
                    else => .unavailable,
                };
                return true;
            };
            var safe = prepared.inspection();
            safe.headers.@"Idempotency-Key" = try storage.dupe(u8, operation);
            panel.inspection = safe;
            panel.preview = try prepared.preview(self.allocator);
            panel.preview_operation = operation[0..36].*;
            if (preview) {
                panel.status = .preview;
                return true;
            }
            panel.status = .unavailable;
            const g = grant orelse return true;
            const prior = self.lastOperation(scope.session, g);
            if (prior != null and equal(u8, &prior.?, operation)) {
                panel.status = .operation_already_used;
                return true;
            }
            const wire = try prepared.json(storage, g.id, g.pin);
            // Only the matching durable storage acknowledgement may initiate this send.
            panel.operation = operation[0..36].*;
            panel.notice = .storage_failed;
            if (Host.persist(&correlationKey(scope.session, g), operation)) |id| {
                panel.pending = .{ .request_id = id, .rpc = prepared.id, .method = .send, .stored_wire = wire };
                panel.status = .pending;
                panel.notice = null;
            }
            return true;
        }

        fn markCloseUnknown(panel: *Panel) void {
            panel.close_unknown = true;
            panel.notice = .close_unknown;
        }

        fn failed(panel: *Panel, pending: Pending) void {
            if (pending.stored_wire != null) {
                panel.status = .unavailable;
                panel.notice = .storage_failed;
            } else switch (pending.method) {
                .send => panel.status = .outcome_unknown,
                .close => markCloseUnknown(panel),
                .observe, .snapshot => panel.notice = .observation_failed,
                .subscribe => unreachable,
            }
        }

        fn stopStream(panel: *Panel) void {
            panel.stream = null;
            panel.reply_pending = null;
            if (panel.reply) |*reply| {
                if (reply.stream == .active) reply.stream = .incomplete;
            }
        }

        pub fn unreadableCompletion(self: *Self, ctx: Value) bool {
            const target = surface(ctx) orelse return false;
            const scope = scoped(ctx) orelse return false;
            const panel = &self.panels[@intFromEnum(target)];
            if (!panel.matches(scope)) return false;
            const changed = panel.pending != null or panel.connection_pending != null or panel.reply_pending != null;
            stopStream(panel);
            if (panel.pending) |pending| {
                panel.pending = null;
                failed(panel, pending);
            }
            if (panel.connection_pending != null) {
                panel.connection_pending = null;
                panel.connection_status = .unavailable;
            }
            return changed;
        }

        fn beginReply(panel: *Panel, a: std.mem.Allocator) void {
            const reply = &panel.reply.?;
            if (reply.state.terminal()) return;
            reply.stream = .incomplete;
            const grant = pinnedGrant(panel) orelse return;
            const rpc = request.Request.prepare(a, grant.endpoint, .subscribe, panel.action_id.?, &reply.id, "") catch return;
            const wire = rpc.json(a, grant.id, grant.pin) catch return;
            if (Host.net(wire)) |id| {
                panel.reply_pending = id;
                panel.stream = .{ .rpc = rpc.id };
                reply.stream = .active;
            }
        }

        fn replyEvent(panel: *Panel, a: std.mem.Allocator, payload: Value) !void {
            const value = get(payload, "value");
            if (!isTrue(get(payload, "ok")) or !equal(u8, text(get(value, "type")) orelse "", "sse-event") or
                !equal(u8, text(get(value, "event")) orelse "", "message")) return error.StreamEnded;
            const cursor = text(get(value, "id")) orelse return error.MissingCursor;
            const data = try parse(a, text(get(value, "data")) orelse return error.MissingData, max_reply_event_data_bytes);
            if (try panel.stream.?.event(panel.reply_arena.?.allocator(), &panel.reply.?, request.destination(panel.url.?), cursor, data)) {
                stopStream(panel);
                panel.close_unknown = false;
                if (panel.notice == .close_unknown) panel.notice = null;
            }
            panel.status = if (panel.reply.?.admission() == .queued) .queued else .consumed;
        }

        fn acknowledged(self: *Self, a: std.mem.Allocator, panel: *Panel, method: request.Method, value: Value) !void {
            const session = request.destination(panel.url.?);
            const operation = &panel.operation.?;
            switch (method) {
                .send, .snapshot => {
                    var arena = std.heap.ArenaAllocator.init(self.allocator);
                    errdefer arena.deinit();
                    const expected = if (method == .snapshot) panel.reply.?.id else null;
                    const next = try a2a.task(arena.allocator(), value, session, operation, expected);
                    if (panel.reply) |*prior| {
                        if (prior.chunks.len > next.chunks.len) return error.InvalidHistory;
                        for (prior.chunks.constSlice(), next.chunks.constSlice()[0..prior.chunks.len]) |before, after| {
                            if (before.is_final != after.is_final or !equal(u8, before.message, after.message)) return error.InvalidHistory;
                        }
                        try prior.apply(.{ .state = next.state, .reason = next.reason });
                    }
                    if (panel.reply_arena) |*old| old.deinit();
                    panel.reply_arena = arena;
                    panel.reply = next;
                    panel.status = if (next.admission() == .queued) .queued else .consumed;
                    panel.notice = if (method == .snapshot) .snapshot else null;
                    if (method == .send) beginReply(panel, a);
                },
                .observe => {
                    const observed = try a2a.observe(value, session, operation);
                    if (panel.reply) |*prior| {
                        const next = observed.reply orelse return error.MissingTask;
                        if (!equal(u8, &prior.id, &next.id)) return error.TaskMismatch;
                        try prior.apply(.{ .state = next.state, .reason = next.reason });
                    } else panel.reply = observed.reply;
                    panel.status = if (observed.admission == .queued) .queued else .consumed;
                    panel.notice = if (observed.reply == null) .no_alias else .observed;
                },
                .close => {
                    try a2a.close(value, session, &panel.reply.?);
                    panel.status = .consumed;
                    panel.notice = .closed;
                },
                .subscribe => unreachable,
            }
            panel.close_unknown = false;
        }

        fn rpcFailure(panel: *Panel, method: request.Method, code: i64) void {
            if (code == -32044) return; // Keep the provisional unknown outcome until explicit observation.
            const notice: Notice = switch (code) {
                -32041 => .not_observed,
                -32001 => .task_not_found,
                -32042 => .conflict,
                -32043 => .not_ready,
                -32601 => .unsupported,
                -32602, -32600, -32700 => .invalid_result,
                else => return,
            };
            if (method == .send) panel.status = .rejected;
            if (method == .close) panel.close_unknown = false;
            panel.notice = notice;
        }

        pub fn complete(self: *Self, a: std.mem.Allocator, payload: Value, ctx: Value) bool {
            const target = surface(ctx) orelse return false;
            const scope = scoped(ctx) orelse return false;
            const panel = &self.panels[@intFromEnum(target)];
            if (!panel.matches(scope)) return false;
            const id = number(u32, get(payload, "request_id")) orelse return false;
            if (panel.reply_pending == id) {
                replyEvent(panel, a, payload) catch stopStream(panel);
                return true;
            }
            const value = get(payload, "value");
            if (panel.connection_pending) |pending| {
                if (pending.request_id == id) {
                    panel.connection_pending = null;
                    panel.connection_status = .unavailable;
                    if (!isTrue(get(payload, "ok"))) return true;
                    storeGrants(self.allocator, panel, value) catch return true;
                    var enabled: ?bool = null;
                    for (panel.grants) |grant| {
                        if (equal(u8, grant.id, &pending.resource)) {
                            enabled = grant.enabled;
                            break;
                        }
                    }
                    const confirmed = switch (pending.action) {
                        .list => true,
                        .authorize => enabled == true,
                        .revoke => enabled == null,
                    };
                    if (confirmed) panel.connection_status = .ready;
                    if (panel.pin != null and pinnedGrant(panel) == null) {
                        panel.clearInspection(self.allocator);
                        panel.action_id = null;
                        panel.operation = null;
                        panel.preview_operation = null;
                        panel.status = null;
                        panel.http_status = null;
                    }
                    return true;
                }
            }
            const pending = panel.pending orelse return false;
            if (pending.request_id != id) return false;
            panel.pending = null;
            failed(panel, pending);
            if (!isTrue(get(payload, "ok"))) return true;
            const grant = pinnedGrant(panel) orelse return true;
            if (pending.stored_wire) |wire| {
                const stored = self.lastOperation(scope.session, grant) orelse return true;
                if (!isTrue(get(value, "ack")) or !equal(u8, &stored, &panel.operation.?)) return true;
                panel.notice = null;
                panel.status = .outcome_unknown;
                if (Host.net(wire)) |send_id| {
                    panel.pending = .{ .request_id = send_id, .rpc = pending.rpc, .method = .send };
                    panel.status = .pending;
                }
                return true;
            }
            const code = number(u16, get(value, "status")) orelse return true;
            const body = text(get(value, "body")) orelse "";
            if (pending.method == .send and code >= 100 and code <= 599) {
                panel.http_status = code;
                storeResponse(panel, value, code, body) catch {
                    panel.response = null;
                };
                if (code == 400 or code == 401 or code == 403 or code == 404 or code == 409 or code == 413 or code == 415 or code == 422 or code == 429) panel.status = .rejected;
            }
            if (code != 200 or isTrue(get(value, "truncated"))) return true;
            const headers = get(value, "headers");
            if (!equal(u8, text(get(headers, "x-a2a-extensions")) orelse "", request.extension)) return true;
            const envelope = parse(a, body, max_completion) catch return true;
            const response = a2a.response(envelope, pending.rpc) catch return true;
            switch (response) {
                .failure => |reason| rpcFailure(panel, pending.method, reason),
                .result => |result| self.acknowledged(a, panel, pending.method, result) catch {
                    if (pending.method != .close) panel.notice = .invalid_result;
                },
            }
            return true;
        }
    };
}
