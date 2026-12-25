//! Bound A2A v0.3.0 text-profile responses to the exact RPC, Session and admission.
const std = @import("std");
const request = @import("request.zig");
const Value = std.json.Value;
const Allocator = std.mem.Allocator;
const invalid = error.InvalidA2aResponse;

pub fn get(value: Value, key: []const u8) Value {
    return if (value == .object) value.object.get(key) orelse .null else .null;
}
pub fn text(value: Value) ?[]const u8 {
    return if (value == .string) value.string else null;
}
pub fn number(comptime T: type, value: Value) ?T {
    return if (value == .integer) std.math.cast(T, value.integer) else null;
}
fn matches(value: Value, key: []const u8, expected: []const u8) bool {
    return std.mem.eql(u8, text(get(value, key)) orelse return false, expected);
}
fn flag(value: Value, key: []const u8) !bool {
    const entry = get(value, key);
    return if (entry == .bool) entry.bool else invalid;
}

pub const Response = union(enum) { result: Value, failure: i64 };

pub fn response(value: Value, id: u64) !Response {
    if (!matches(value, "jsonrpc", "2.0") or number(u64, get(value, "id")) != id) return invalid;
    if (value.object.contains("error")) {
        if (value.object.contains("result")) return invalid;
        const problem = get(value, "error");
        if (text(get(problem, "message")) == null) return invalid;
        return .{ .failure = number(i64, get(problem, "code")) orelse return invalid };
    }
    const result = get(value, "result");
    if (result != .object) return invalid;
    return .{ .result = result };
}

pub const State = enum {
    submitted,
    working,
    completed,
    canceled,
    failed,

    pub fn terminal(self: State) bool {
        return self != .submitted and self != .working;
    }
};
pub const Reason = enum { no_reply_invoked, turn_settled, cancelled, interrupted };
pub const Admission = enum { queued, consumed };
const Status = struct {
    state: State,
    reason: ?Reason,

    fn read(value: Value, reason: Value) !Status {
        const state = std.meta.stringToEnum(State, text(get(value, "state")) orelse return invalid) orelse return invalid;
        const why = if (reason == .null) null else std.meta.stringToEnum(Reason, text(reason) orelse return invalid) orelse return invalid;
        const valid = switch (state) {
            .working, .submitted => why == null,
            .completed => why == .no_reply_invoked or why == .turn_settled,
            .failed => why == .interrupted,
            .canceled => why == .cancelled,
        };
        if (!valid) return invalid;
        return .{ .state = state, .reason = why };
    }

    fn readTask(status: Value, count: usize) !Status {
        const metadata = get(status, "metadata");
        const next = try read(status, get(metadata, "microcrab_reason"));
        if (next.state.terminal() and number(usize, get(metadata, "total_chunks")) != count) return invalid;
        if ((next.state == .submitted or next.reason == .no_reply_invoked) and count != 0) return invalid;
        if (next.reason == .turn_settled and count == 0) return invalid;
        return next;
    }
};

pub const Chunk = struct { index: u32, message: []const u8, is_final: bool };
pub const Reply = struct {
    id: [8]u8,
    state: State,
    reason: ?Reason,
    chunks: std.BoundedArray(Chunk, 16) = .{},
    total: usize = 0,
    stream: enum { none, active, incomplete } = .none,

    pub fn admission(self: *const Reply) Admission {
        return if (self.state == .submitted) .queued else .consumed;
    }

    /// Observation and close have no artifacts. Preserve previously verified chunks.
    pub fn apply(self: *Reply, next: Status) !void {
        if ((next.state == .submitted and self.state != .submitted) or
            (self.state.terminal() and (self.state != next.state or self.reason != next.reason)) or
            (self.total > 0 and next.reason == .no_reply_invoked)) return invalid;
        self.state = next.state;
        self.reason = next.reason;
    }

    fn add(self: *Reply, a: Allocator, chunk: Chunk) !void {
        if (chunk.index < self.chunks.len) {
            const prior = self.chunks.get(chunk.index);
            if (prior.is_final != chunk.is_final or !std.mem.eql(u8, prior.message, chunk.message)) return invalid;
            return;
        }
        if (chunk.index != self.chunks.len or self.chunks.len >= self.chunks.capacity() or
            chunk.message.len > 64 * 1024 - self.total or self.reason == .no_reply_invoked) return invalid;
        self.chunks.appendAssumeCapacity(.{ .index = chunk.index, .is_final = chunk.is_final, .message = try a.dupe(u8, chunk.message) });
        self.total += chunk.message.len;
    }
};

fn artifact(value: Value, index: u32) !Chunk {
    var buffer: [20]u8 = undefined;
    const expected = try std.fmt.bufPrint(&buffer, "reply-{d}", .{index});
    if (!matches(value, "artifactId", expected)) return invalid;
    const metadata = get(value, "metadata");
    if (number(u32, get(metadata, "index")) != index) return invalid;
    const parts = get(value, "parts");
    if (parts != .array or parts.array.items.len != 1) return invalid;
    const part = parts.array.items[0];
    if (!matches(part, "kind", "text")) return invalid;
    const message = text(get(part, "text")) orelse return invalid;
    if (message.len == 0 or message.len > request.message_limit) return invalid;
    return .{ .index = index, .message = message, .is_final = try flag(metadata, "is_final") };
}

fn alias(value: Value, key: []const u8) ![8]u8 {
    const id = text(get(value, key)) orelse return invalid;
    if (!request.validDialogueId(id)) return invalid;
    return id[0..8].*;
}

pub fn task(a: Allocator, value: Value, session: []const u8, operation: []const u8, expected: ?[8]u8) !Reply {
    if (!matches(value, "kind", "task") or !matches(value, "contextId", session)) return invalid;
    const id = try alias(value, "id");
    if (expected) |prior| if (!std.mem.eql(u8, &prior, &id)) return invalid;
    const binding = get(get(value, "metadata"), request.extension);
    // A task observed by operation UUID may have been sent by another client
    // with a distinct messageId. Our own initial send always binds both to it.
    if ((expected == null or binding != .null) and (!matches(binding, "operationId", operation) or
        (expected == null and !matches(binding, "messageId", operation)))) return invalid;
    const artifacts = get(value, "artifacts");
    const items: []const Value = switch (artifacts) {
        .array => |array| array.items,
        .null => &.{},
        else => return invalid,
    };
    const status = try Status.readTask(get(value, "status"), items.len);
    var reply = Reply{ .id = id, .state = status.state, .reason = status.reason };
    for (items, 0..) |item, i| try reply.add(a, try artifact(item, @intCast(i)));
    return reply;
}

pub const Observation = struct { admission: Admission, reply: ?Reply };

pub fn observe(value: Value, session: []const u8, operation: []const u8) !Observation {
    if (!matches(value, "contextId", session) or !matches(value, "operationId", operation)) return invalid;
    const admission = std.meta.stringToEnum(Admission, text(get(value, "admission")) orelse return invalid) orelse return invalid;
    for ([_][]const u8{ "taskId", "state", "reason" }) |key| if (!value.object.contains(key)) return invalid;
    if (get(value, "taskId") == .null) {
        if (get(value, "state") != .null or get(value, "reason") != .null) return invalid;
        return .{ .admission = admission, .reply = null };
    }
    const status = try Status.read(value, get(value, "reason"));
    if ((admission == .queued) != (status.state == .submitted)) return invalid;
    return .{ .admission = admission, .reply = .{ .id = try alias(value, "taskId"), .state = status.state, .reason = status.reason } };
}

pub fn close(value: Value, session: []const u8, reply: *Reply) !void {
    if (!matches(value, "contextId", session) or !matches(value, "id", &reply.id) or !try flag(value, "closed")) return invalid;
    const next = try Status.read(value, get(value, "reason"));
    if (!next.state.terminal()) return invalid;
    try reply.apply(next);
}

/// A subscription starts at event 0. Replay can repeat the prefix from the send snapshot.
/// Fragments become a visible artifact only when lastChunk seals the same UTF-8 text.
pub const Stream = struct {
    rpc: u64,
    cursor: u32 = 0,
    partial: ?std.ArrayListUnmanaged(u8) = null,
    partial_final: bool = false,

    pub fn event(self: *Stream, a: Allocator, reply: *Reply, session: []const u8, cursor: []const u8, envelope: Value) !bool {
        const data = switch (try response(envelope, self.rpc)) {
            .result => |result| result,
            .failure => return invalid,
        };
        if (!matches(data, "contextId", session) or !matches(data, "taskId", &reply.id)) return invalid;
        var buffer: [32]u8 = undefined;
        const plain = try std.fmt.bufPrint(&buffer, "{d}", .{self.cursor});
        if (matches(data, "kind", "status-update")) {
            if (self.partial != null or !std.mem.eql(u8, plain, cursor)) return invalid;
            const status = try Status.readTask(get(data, "status"), self.cursor -| 2);
            if (try flag(data, "final") != status.state.terminal()) return invalid;
            switch (self.cursor) {
                0 => if (status.state != .submitted) return invalid,
                1 => if (status.state != .working) return invalid,
                else => if (!status.state.terminal() or reply.chunks.len + 2 != self.cursor) return invalid,
            }
            if (status.state.terminal() or (self.cursor == 1 and reply.state == .submitted)) try reply.apply(status);
            self.cursor += 1;
            if (status.state.terminal()) reply.stream = .none;
            return status.state.terminal();
        }
        if (self.cursor < 2 or !matches(data, "kind", "artifact-update")) return invalid;
        var chunk = try artifact(get(data, "artifact"), self.cursor - 2);
        const append = try flag(data, "append");
        const last = try flag(data, "lastChunk");
        if (append != (self.partial != null) or (append and self.partial_final != chunk.is_final)) return invalid;
        if (append or !last or !std.mem.eql(u8, plain, cursor)) {
            if (self.partial == null) {
                self.partial = .{};
                self.partial_final = chunk.is_final;
            }
            const fragment = &self.partial.?;
            const total = fragment.items.len + chunk.message.len;
            if (total > request.message_limit) return invalid;
            const expected = try std.fmt.bufPrint(&buffer, "{d}:{d}", .{ self.cursor, total });
            if (!std.mem.eql(u8, cursor, expected)) return invalid;
            try fragment.appendSlice(a, chunk.message);
            if (!last) return false;
            chunk.message = fragment.items;
            self.partial = null;
        }
        try reply.add(a, chunk);
        self.cursor += 1;
        return false;
    }
};
