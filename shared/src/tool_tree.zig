//! Canonical wasm32 ABI wire structs, bounds, lowering/lifting, and post-return
//! cleanup helpers for `microcrab:client-plugin/tool-tree@0.4.1`.
const std = @import("std");
const builtin = @import("builtin");
const abi = @import("abi.zig");

fn encodePtr(ptr: anytype) u32 {
    const addr = @intFromPtr(ptr);
    if (@sizeOf(usize) == 4) return @intCast(addr);
    if (builtin.is_test) return @truncate(addr);
    @compileError("tool_tree Canonical ABI pointer encoding requires 32-bit target");
}

fn encodeStr(slice: []const u8) AbiString {
    if (slice.len == 0) return .{ .ptr = 0, .len = 0 };
    return .{ .ptr = encodePtr(slice.ptr), .len = @intCast(slice.len) };
}

pub const interface_name = "microcrab:client-plugin/tool-tree@0.4.1";

pub const Limits = struct {
    pub const max_depth: usize = 16;
    pub const max_segment_bytes: usize = 512;
    pub const max_total_path_bytes: usize = 4096;
    pub const max_context_bytes: usize = 64 * 1024;
    pub const max_arguments_bytes: usize = 64 * 1024;
    pub const max_response_bytes: usize = 16 * 1024 * 1024;
    pub const max_target_key_bytes: usize = 1024;
    pub const max_resources: usize = 32;
    pub const max_entries: usize = 128;
    pub const max_cursor_bytes: usize = 4096;
};

pub const AbiString = abi.AbiString;

pub const AbiList = extern struct {
    ptr: u32 = 0,
    len: u32 = 0,
};

pub const AbiOptionString = extern struct {
    is_some: u32 = 0,
    value: AbiString = .{},
};

pub const NodeKind = enum(u8) {
    directory = 0,
    tool = 1,
};

pub const EffectOutcome = enum(u8) {
    not_dispatched = 0,
    rejected = 1,
    succeeded = 2,
    failed = 3,
    unknown = 4,
};

pub const AbiEntry = extern struct {
    segment: AbiString = .{},
    kind: u8 = 0,
    _pad: [3]u8 = .{ 0, 0, 0 },
    summary: AbiString = .{},
};

pub const AbiPage = extern struct {
    entries: AbiList = .{},
    next_cursor: AbiOptionString = .{},
};

pub const AbiResourceRef = extern struct {
    id: AbiString = .{},
    revision: AbiString = .{},
};

pub const AbiTarget = extern struct {
    key: AbiList = .{},
    resources: AbiList = .{},
};

pub const AbiDescriptor = extern struct {
    description: AbiString = .{},
    input_schema_json: AbiString = .{},
    output_schema_json: AbiOptionString = .{},
    hints_json: AbiOptionString = .{},
    private_target: AbiTarget = .{},
};

pub const AbiFailure = extern struct {
    code: AbiString = .{},
    message: AbiString = .{},
    outcome: u8 = 0,
    _pad: [3]u8 = .{ 0, 0, 0 },
    details_json: AbiOptionString = .{},
};

pub const ProgressTag = enum(u8) {
    pending = 0,
    listed = 1,
    described = 2,
    prepared = 3,
    completed = 4,
    failed = 5,
};

pub const AbiProgressPayload = extern union {
    raw: [56]u8,
    listed: AbiPage,
    described: AbiDescriptor,
    prepared: AbiDescriptor,
    completed: AbiString,
    failed: AbiFailure,
};

pub const AbiProgress = extern struct {
    tag: u32 = 0,
    payload: AbiProgressPayload = .{ .raw = [_]u8{0} ** 56 },
};

pub const AbiStep = extern struct {
    identity_json: AbiString = .{},
    state: AbiProgress = .{},
    vars_patch_json: AbiOptionString = .{},
    rerender: u32 = 0,
};

comptime {
    std.debug.assert(@sizeOf(AbiString) == 8);
    std.debug.assert(@sizeOf(AbiList) == 8);
    std.debug.assert(@sizeOf(AbiOptionString) == 12);
    std.debug.assert(@offsetOf(AbiOptionString, "value") == 4);

    std.debug.assert(@sizeOf(AbiEntry) == 20);
    std.debug.assert(@offsetOf(AbiEntry, "kind") == 8);
    std.debug.assert(@offsetOf(AbiEntry, "summary") == 12);

    std.debug.assert(@sizeOf(AbiPage) == 20);
    std.debug.assert(@offsetOf(AbiPage, "next_cursor") == 8);

    std.debug.assert(@sizeOf(AbiResourceRef) == 16);
    std.debug.assert(@offsetOf(AbiResourceRef, "revision") == 8);

    std.debug.assert(@sizeOf(AbiTarget) == 16);
    std.debug.assert(@offsetOf(AbiTarget, "resources") == 8);

    std.debug.assert(@sizeOf(AbiDescriptor) == 56);
    std.debug.assert(@offsetOf(AbiDescriptor, "input_schema_json") == 8);
    std.debug.assert(@offsetOf(AbiDescriptor, "output_schema_json") == 16);
    std.debug.assert(@offsetOf(AbiDescriptor, "hints_json") == 28);
    std.debug.assert(@offsetOf(AbiDescriptor, "private_target") == 40);

    std.debug.assert(@sizeOf(AbiFailure) == 32);
    std.debug.assert(@offsetOf(AbiFailure, "message") == 8);
    std.debug.assert(@offsetOf(AbiFailure, "outcome") == 16);
    std.debug.assert(@offsetOf(AbiFailure, "details_json") == 20);

    std.debug.assert(@sizeOf(AbiProgressPayload) == 56);
    std.debug.assert(@sizeOf(AbiProgress) == 60);
    std.debug.assert(@offsetOf(AbiProgress, "payload") == 4);

    std.debug.assert(@sizeOf(AbiStep) == 84);
    std.debug.assert(@offsetOf(AbiStep, "state") == 8);
    std.debug.assert(@offsetOf(AbiStep, "vars_patch_json") == 68);
    std.debug.assert(@offsetOf(AbiStep, "rerender") == 80);
}

pub const Entry = struct {
    segment: []const u8,
    kind: NodeKind,
    summary: []const u8,
};

pub const Page = struct {
    entries: []const Entry,
    next_cursor: ?[]const u8 = null,
};

pub const ResourceRef = struct {
    id: []const u8,
    revision: []const u8,
};

pub const Target = struct {
    key: []const u8,
    resources: []const ResourceRef = &.{},
};

pub const Descriptor = struct {
    description: []const u8,
    input_schema_json: []const u8,
    output_schema_json: ?[]const u8 = null,
    hints_json: ?[]const u8 = null,
    private_target: Target,
};

pub const Failure = struct {
    code: []const u8,
    message: []const u8,
    outcome: EffectOutcome,
    details_json: ?[]const u8 = null,
};

pub const Progress = union(ProgressTag) {
    pending: void,
    listed: Page,
    described: Descriptor,
    prepared: Descriptor,
    completed: []const u8,
    failed: Failure,
};

pub const Step = struct {
    identity_json: []const u8,
    state: Progress,
    vars_patch_json: ?[]const u8 = null,
    rerender: bool = false,
};

pub const Browse = struct {
    at: []const []const u8,
    cursor: ?[]const u8 = null,
    limit: u32 = 20,
};

pub const Request = union(enum) {
    browse_directory: Browse,
    describe: []const []const u8,
    prepare: []const []const u8,
};

pub const HostEvent = struct {
    request_id: u32,
    terminal: bool,
    response: union(enum) {
        ok: []const u8,
        err: []const u8,
    },
};

pub const Execution = struct {
    at: []const []const u8,
    arguments_json: []const u8,
};

pub fn validatePath(segments: []const []const u8) !void {
    if (segments.len > Limits.max_depth) return error.PathDepthExceeded;
    var total: usize = 0;
    for (segments) |seg| {
        if (seg.len == 0) return error.EmptyPathSegment;
        if (seg.len > Limits.max_segment_bytes) return error.PathSegmentTooLong;
        if (!std.unicode.utf8ValidateSlice(seg)) return error.InvalidPathUtf8;
        if (seg.len > Limits.max_total_path_bytes - total) return error.PathTooLong;
        total += seg.len;
    }
}

pub fn validateTarget(target: Target) !void {
    if (target.key.len > Limits.max_target_key_bytes) return error.TargetKeyTooLarge;
    if (target.resources.len > Limits.max_resources) return error.TooManyTargetResources;
}

pub fn validatePage(page: Page) !void {
    if (page.entries.len > Limits.max_entries) return error.TooManyPageEntries;
    if (page.next_cursor) |cursor| {
        if (cursor.len > Limits.max_cursor_bytes) return error.CursorTooLarge;
    }
}

pub fn bytesList(slice: []const u8) AbiList {
    if (slice.len == 0) return .{ .ptr = 0, .len = 0 };
    return .{ .ptr = encodePtr(slice.ptr), .len = @intCast(slice.len) };
}

pub fn optString(value: ?[]const u8) AbiOptionString {
    if (value) |slice| return .{ .is_some = 1, .value = encodeStr(slice) };
    return .{};
}

pub fn rawSliceToConst(ptr: u32, len: u32) []const u8 {
    if (len == 0) return &.{};
    return @as([*]const u8, @ptrFromInt(ptr))[0..len];
}

pub fn freeRawBytes(backing: std.mem.Allocator, ptr: u32, len: u32, wipe: bool) void {
    if (len == 0) return;
    const slice = @as([*]u8, @ptrFromInt(ptr))[0..len];
    if (wipe) std.crypto.utils.secureZero(u8, slice);
    backing.free(slice);
}

/// Decode a host-passed `list<string>` path into `arena` and release (and optionally wipe)
/// the host-allocated segment buffers and array pointer.
pub fn decodePathFromAbi(
    arena: std.mem.Allocator,
    host_alloc: std.mem.Allocator,
    ptr: u32,
    len: u32,
) ![]const []const u8 {
    if (len == 0) return &.{};
    if (len > Limits.max_depth) {
        // Still release host-allocated buffers on bounds rejection.
        const raw_items = @as([*]const AbiString, @ptrFromInt(ptr))[0..len];
        for (raw_items) |item| freeRawBytes(host_alloc, item.ptr, item.len, false);
        host_alloc.free(@as([*]AbiString, @ptrFromInt(ptr))[0..len]);
        return error.PathDepthExceeded;
    }
    const raw_items = @as([*]const AbiString, @ptrFromInt(ptr))[0..len];
    defer {
        for (raw_items) |item| freeRawBytes(host_alloc, item.ptr, item.len, false);
        host_alloc.free(@as([*]AbiString, @ptrFromInt(ptr))[0..len]);
    }
    const out = try arena.alloc([]const u8, len);
    for (raw_items, 0..) |item, i| {
        const bytes = rawSliceToConst(item.ptr, item.len);
        out[i] = try arena.dupe(u8, bytes);
    }
    try validatePath(out);
    return out;
}

/// Lower `start(op: request, ctx: string)` flat Canonical ABI arguments into `Request`.
/// All host-allocated buffers inside `op` are released before returning.
pub fn decodeStartRequest(
    arena: std.mem.Allocator,
    host_alloc: std.mem.Allocator,
    disc: u32,
    p0: u32,
    p1: u32,
    p2: u32,
    p3: u32,
    p4: u32,
    p5: u32,
) !Request {
    return switch (disc) {
        0 => blk: {
            errdefer if (p2 != 0) freeRawBytes(host_alloc, p3, p4, false);
            const at = try decodePathFromAbi(arena, host_alloc, p0, p1);
            var cursor: ?[]const u8 = null;
            if (p2 != 0) {
                defer freeRawBytes(host_alloc, p3, p4, false);
                if (p4 > Limits.max_cursor_bytes) return error.CursorTooLarge;
                cursor = try arena.dupe(u8, rawSliceToConst(p3, p4));
            }
            break :blk .{ .browse_directory = .{ .at = at, .cursor = cursor, .limit = p5 } };
        },
        1 => .{ .describe = try decodePathFromAbi(arena, host_alloc, p0, p1) },
        2 => .{ .prepare = try decodePathFromAbi(arena, host_alloc, p0, p1) },
        else => error.InvalidRequestDiscriminant,
    };
}

/// Lower `resume(event: host-event, ctx: string)` flat Canonical ABI arguments.
/// Response buffer is wiped on release.
pub fn decodeHostEvent(
    arena: std.mem.Allocator,
    host_alloc: std.mem.Allocator,
    request_id: u32,
    terminal: u32,
    is_err: u32,
    resp_ptr: u32,
    resp_len: u32,
) !HostEvent {
    defer freeRawBytes(host_alloc, resp_ptr, resp_len, true);
    if (resp_len > Limits.max_response_bytes) return error.ResponseTooLarge;
    const body = try arena.dupe(u8, rawSliceToConst(resp_ptr, resp_len));
    return .{
        .request_id = request_id,
        .terminal = terminal != 0,
        .response = if (is_err == 0) .{ .ok = body } else .{ .err = body },
    };
}

/// Lower `execute(op: execution, ctx: string)` flat Canonical ABI arguments.
/// Argument buffer is wiped on release.
pub fn decodeExecution(
    arena: std.mem.Allocator,
    host_alloc: std.mem.Allocator,
    at_ptr: u32,
    at_len: u32,
    args_ptr: u32,
    args_len: u32,
) !Execution {
    defer freeRawBytes(host_alloc, args_ptr, args_len, true);
    const at = try decodePathFromAbi(arena, host_alloc, at_ptr, at_len);
    if (args_len > Limits.max_arguments_bytes) return error.ArgumentsTooLarge;
    const args = try arena.dupe(u8, rawSliceToConst(args_ptr, args_len));
    return .{ .at = at, .arguments_json = args };
}

fn liftEntryList(a: std.mem.Allocator, entries: []const Entry) !AbiList {
    if (entries.len > Limits.max_entries) return error.TooManyPageEntries;
    if (entries.len == 0) return .{};
    const buf = try a.alloc(AbiEntry, entries.len);
    for (entries, 0..) |entry, i| {
        buf[i] = .{
            .segment = encodeStr(try a.dupe(u8, entry.segment)),
            .kind = @intFromEnum(entry.kind),
            .summary = encodeStr(try a.dupe(u8, entry.summary)),
        };
    }
    return .{ .ptr = encodePtr(buf.ptr), .len = @intCast(buf.len) };
}

fn liftDescriptor(a: std.mem.Allocator, desc: Descriptor) !AbiDescriptor {
    try validateTarget(desc.private_target);
    const key = try a.dupe(u8, desc.private_target.key);
    const resources_buf = if (desc.private_target.resources.len == 0)
        AbiList{}
    else blk: {
        const list = try a.alloc(AbiResourceRef, desc.private_target.resources.len);
        for (desc.private_target.resources, 0..) |res, i| {
            list[i] = .{
                .id = encodeStr(try a.dupe(u8, res.id)),
                .revision = encodeStr(try a.dupe(u8, res.revision)),
            };
        }
        break :blk AbiList{ .ptr = encodePtr(list.ptr), .len = @intCast(list.len) };
    };
    return .{
        .description = encodeStr(try a.dupe(u8, desc.description)),
        .input_schema_json = encodeStr(try a.dupe(u8, desc.input_schema_json)),
        .output_schema_json = if (desc.output_schema_json) |s| optString(try a.dupe(u8, s)) else .{},
        .hints_json = if (desc.hints_json) |s| optString(try a.dupe(u8, s)) else .{},
        .private_target = .{
            .key = bytesList(key),
            .resources = resources_buf,
        },
    };
}

fn liftStepIntoArena(a: std.mem.Allocator, step: Step) !AbiStep {
    var payload: AbiProgressPayload = .{ .raw = [_]u8{0} ** 56 };
    const tag: u32 = switch (step.state) {
        .pending => @intFromEnum(ProgressTag.pending),
        .listed => |page| blk: {
            try validatePage(page);
            payload.listed = .{
                .entries = try liftEntryList(a, page.entries),
                .next_cursor = if (page.next_cursor) |c| optString(try a.dupe(u8, c)) else .{},
            };
            break :blk @intFromEnum(ProgressTag.listed);
        },
        .described => |desc| blk: {
            payload.described = try liftDescriptor(a, desc);
            break :blk @intFromEnum(ProgressTag.described);
        },
        .prepared => |desc| blk: {
            payload.prepared = try liftDescriptor(a, desc);
            break :blk @intFromEnum(ProgressTag.prepared);
        },
        .completed => |json| blk: {
            payload.completed = encodeStr(try a.dupe(u8, json));
            break :blk @intFromEnum(ProgressTag.completed);
        },
        .failed => |fail| blk: {
            payload.failed = .{
                .code = encodeStr(try a.dupe(u8, fail.code)),
                .message = encodeStr(try a.dupe(u8, fail.message)),
                .outcome = @intFromEnum(fail.outcome),
                .details_json = if (fail.details_json) |d| optString(try a.dupe(u8, d)) else .{},
            };
            break :blk @intFromEnum(ProgressTag.failed);
        },
    };
    return .{
        .identity_json = encodeStr(try a.dupe(u8, step.identity_json)),
        .state = .{ .tag = tag, .payload = payload },
        .vars_patch_json = if (step.vars_patch_json) |p| optString(try a.dupe(u8, p)) else .{},
        .rerender = if (step.rerender) 1 else 0,
    };
}

/// Owns all arena-allocated strings and lists referenced by the returned `AbiStep`
/// until the host invokes the matching `cabi_post_*` hook.
pub fn OwnedStepSlot(comptime backing: std.mem.Allocator) type {
    return struct {
        buf: AbiStep = .{},
        arena: ?std.heap.ArenaAllocator = null,

        pub fn release(self: *@This()) void {
            if (self.arena) |*arena| {
                arena.deinit();
                self.arena = null;
            }
            self.buf = .{};
        }

        pub fn setStep(self: *@This(), step: Step) !*const AbiStep {
            self.release();
            var arena = std.heap.ArenaAllocator.init(backing);
            errdefer arena.deinit();
            const built = try liftStepIntoArena(arena.allocator(), step);
            self.arena = arena;
            self.buf = built;
            return &self.buf;
        }

        pub fn setFailure(self: *@This(), identity_json: []const u8, code: []const u8, message: []const u8, outcome: EffectOutcome) *const AbiStep {
            return self.setStep(.{
                .identity_json = identity_json,
                .state = .{
                    .failed = .{
                        .code = code,
                        .message = message,
                        .outcome = outcome,
                    },
                },
            }) catch @trap();
        }
    };
}

pub fn OwnedOptionStringSlot(comptime backing: std.mem.Allocator) type {
    return struct {
        buf: AbiOptionString = .{},
        owned: ?[]u8 = null,

        pub fn release(self: *@This()) void {
            if (self.owned) |bytes| {
                std.crypto.utils.secureZero(u8, bytes);
                backing.free(bytes);
                self.owned = null;
            }
            self.buf = .{};
        }

        pub fn setNone(self: *@This()) *const AbiOptionString {
            self.release();
            return &self.buf;
        }

        pub fn setOwned(self: *@This(), value: []const u8) !*const AbiOptionString {
            self.release();
            const duped = try backing.dupe(u8, value);
            self.owned = duped;
            self.buf = optString(duped);
            return &self.buf;
        }
    };
}

/// Extract the exact raw JSON slice of `tool_invocation` from a `ctx` JSON object
/// so `step.identity-json` echoes the canonical Host identity unmodified.
pub fn extractIdentityJson(a: std.mem.Allocator, ctx_json: []const u8) ![]const u8 {
    if (ctx_json.len > Limits.max_context_bytes) return error.ContextTooLarge;
    var parsed = try std.json.parseFromSlice(std.json.Value, a, ctx_json, .{});
    defer parsed.deinit();
    if (parsed.value != .object) return error.InvalidContext;
    const identity = parsed.value.object.get("tool_invocation") orelse return error.MissingToolIdentity;
    return try std.json.stringifyAlloc(a, identity, .{});
}

test "tool_tree path validation enforces depth, length, empty segments, and utf-8" {
    try validatePath(&.{});
    try validatePath(&.{ "alpha", "beta-2", "中文" });
    try std.testing.expectError(error.EmptyPathSegment, validatePath(&.{""}));
    const invalid_utf8 = [_]u8{ 0xff, 0xfe };
    try std.testing.expectError(error.InvalidPathUtf8, validatePath(&.{&invalid_utf8}));
    var deep: [Limits.max_depth + 1][]const u8 = undefined;
    @memset(&deep, "a");
    try std.testing.expectError(error.PathDepthExceeded, validatePath(&deep));
    var long_seg: [Limits.max_segment_bytes + 1]u8 = undefined;
    @memset(&long_seg, 'x');
    try std.testing.expectError(error.PathSegmentTooLong, validatePath(&.{&long_seg}));
}

test "tool_tree target and page bounds reject oversized payloads" {
    var big_key: [Limits.max_target_key_bytes + 1]u8 = undefined;
    @memset(&big_key, 1);
    try std.testing.expectError(error.TargetKeyTooLarge, validateTarget(.{ .key = &big_key }));
    var too_many_res: [Limits.max_resources + 1]ResourceRef = undefined;
    @memset(&too_many_res, .{ .id = "r", .revision = "1" });
    try std.testing.expectError(error.TooManyTargetResources, validateTarget(.{ .key = "k", .resources = &too_many_res }));
    var too_many_entries: [Limits.max_entries + 1]Entry = undefined;
    @memset(&too_many_entries, .{ .segment = "s", .kind = .tool, .summary = "" });
    try std.testing.expectError(error.TooManyPageEntries, validatePage(.{ .entries = &too_many_entries }));
}

test "OwnedStepSlot lifts all variants and frees all memory cleanly on release" {
    var slot = OwnedStepSlot(std.testing.allocator){};
    defer slot.release();

    const p0 = try slot.setStep(.{ .identity_json = "{}", .state = .{ .pending = {} } });
    try std.testing.expectEqual(@as(u32, 0), p0.state.tag);
    try std.testing.expectEqual(@as(u32, 0), p0.vars_patch_json.is_some);
    try std.testing.expectEqual(@as(u32, 0), p0.rerender);

    const p1 = try slot.setStep(.{
        .identity_json = "{\"id\":1}",
        .state = .{
            .listed = .{
                .entries = &.{
                    .{ .segment = "dir", .kind = .directory, .summary = "Folder" },
                    .{ .segment = "tool", .kind = .tool, .summary = "Leaf" },
                },
                .next_cursor = "c1",
            },
        },
        .vars_patch_json = "{\"ok\":true}",
        .rerender = true,
    });
    try std.testing.expectEqual(@as(u32, 1), p1.state.tag);
    try std.testing.expectEqual(@as(u32, 2), p1.state.payload.listed.entries.len);
    try std.testing.expectEqual(@as(u32, 1), p1.state.payload.listed.next_cursor.is_some);
    try std.testing.expectEqual(@as(u32, 1), p1.vars_patch_json.is_some);
    try std.testing.expectEqual(@as(u32, 1), p1.rerender);

    const desc = Descriptor{
        .description = "Upper",
        .input_schema_json = "{\"type\":\"object\"}",
        .output_schema_json = "{\"type\":\"object\"}",
        .hints_json = "{\"idempotent\":true}",
        .private_target = .{
            .key = "local:upper",
            .resources = &.{.{ .id = "srv", .revision = "rev-1" }},
        },
    };
    const p2 = try slot.setStep(.{ .identity_json = "{}", .state = .{ .described = desc } });
    try std.testing.expectEqual(@as(u32, 2), p2.state.tag);
    try std.testing.expectEqual(@as(u32, 1), p2.state.payload.described.output_schema_json.is_some);
    try std.testing.expectEqual(@as(u32, 1), p2.state.payload.described.hints_json.is_some);
    try std.testing.expectEqual(@as(u32, 11), p2.state.payload.described.private_target.key.len);
    try std.testing.expectEqual(@as(u32, 1), p2.state.payload.described.private_target.resources.len);

    const p3 = try slot.setStep(.{ .identity_json = "{}", .state = .{ .prepared = desc } });
    try std.testing.expectEqual(@as(u32, 3), p3.state.tag);

    const p4 = try slot.setStep(.{ .identity_json = "{}", .state = .{ .completed = "{\"result\":\"OK\"}" } });
    try std.testing.expectEqual(@as(u32, 4), p4.state.tag);
    try std.testing.expectEqual(@as(u32, 15), p4.state.payload.completed.len);

    const p5 = try slot.setStep(.{
        .identity_json = "{}",
        .state = .{
            .failed = .{
                .code = "boom",
                .message = "failed",
                .outcome = .unknown,
                .details_json = "{\"x\":1}",
            },
        },
    });
    try std.testing.expectEqual(@as(u32, 5), p5.state.tag);
    try std.testing.expectEqual(@as(u8, 4), p5.state.payload.failed.outcome);
    try std.testing.expectEqual(@as(u32, 1), p5.state.payload.failed.details_json.is_some);
    slot.release();
}

test "OwnedOptionStringSlot wipes and releases owned patch buffers" {
    var slot = OwnedOptionStringSlot(std.testing.allocator){};
    defer slot.release();
    try std.testing.expectEqual(@as(u32, 0), slot.setNone().is_some);
    const some = try slot.setOwned("{\"cancelled\":true}");
    try std.testing.expectEqual(@as(u32, 1), some.is_some);
    try std.testing.expectEqual(@as(u32, 18), some.value.len);
    slot.release();
    try std.testing.expectEqual(@as(u32, 0), slot.buf.is_some);
}

test "extractIdentityJson echoes exact tool_invocation object" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const out = try extractIdentityJson(arena.allocator(), "{\"tool_invocation\":{\"invocation_id\":\"abc\",\"epoch\":2}}");
    try std.testing.expect(std.mem.indexOf(u8, out, "\"invocation_id\":\"abc\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "\"epoch\":2") != null);
    try std.testing.expectError(error.MissingToolIdentity, extractIdentityJson(arena.allocator(), "{}"));
}
