//! Test-only `network-tool-tree` Component fixture (ABI 0.4.1).
//! Imports `net@0.4.1` and `resources@0.4.1` only. Exercises async `pending -> resume`,
//! multi-frame SSE streaming, chained requests, single-consume continuation, and cleanup.
const std = @import("std");
const shared = @import("shared");
const tt = shared.tool_tree;
const host = shared.host.v0_4_1;
const allocator = shared.abi.allocator;

comptime {
    shared.abi.exportDefaultRealloc();
}

const targets = [_]u8{ 0, 4 }; // sidebar, setting-page
var manifest_buf: shared.abi.AbiManifest = undefined;
var string_slot = shared.abi.OwnedStringSlot(allocator){};
var view_slot = shared.abi.OwnedViewSlot(allocator){};
var step_slot = tt.OwnedStepSlot(allocator){};
var cancel_slot = tt.OwnedOptionStringSlot(allocator){};

const OpKind = enum { browse, describe, prepare, execute };

const ActiveSlot = struct {
    invocation_id: []u8,
    kind: OpKind,
    segment: []u8,
    config_pin: ?[]u8 = null,
    request_id: ?u32 = null,
    frames: std.ArrayListUnmanaged([]u8) = .{},
    chain_remaining: bool = false,
    dispatched: bool = false,

    fn deinit(self: *ActiveSlot) void {
        std.crypto.utils.secureZero(u8, self.invocation_id);
        allocator.free(self.invocation_id);
        allocator.free(self.segment);
        if (self.config_pin) |pin| allocator.free(pin);
        for (self.frames.items) |frame| allocator.free(frame);
        self.frames.deinit(allocator);
    }
};

var active: ?ActiveSlot = null;
var last_cancel_cleanup_req: u32 = 0;

fn clearActive() void {
    if (active) |*slot| {
        slot.deinit();
        active = null;
    }
}

fn saveActive(inv_id: []const u8, kind: OpKind, segment: []const u8, request_id: ?u32, chain_remaining: bool) !void {
    clearActive();
    active = .{
        .invocation_id = try allocator.dupe(u8, inv_id),
        .kind = kind,
        .segment = try allocator.dupe(u8, segment),
        .request_id = request_id,
        .chain_remaining = chain_remaining,
    };
}

export fn manifest() *const shared.abi.AbiManifest {
    manifest_buf = shared.abi.manifestInit(
        "microcrab.test-network-tree",
        "Network tool-tree fixture",
        "0.1.0",
        "Test-only async network tool-tree provider.",
        &targets,
        &.{},
    );
    return &manifest_buf;
}
export fn cabi_post_manifest(_: *const shared.abi.AbiManifest) void {}

export fn init(ctx_ptr: [*]const u8, ctx_len: usize) *const shared.abi.AbiString {
    defer allocator.free(ctx_ptr[0..ctx_len]);
    return string_slot.setStatic("{\"schema_version\":1,\"vars_patch\":{\"ready\":true,\"renders\":0}}");
}
export fn cabi_post_init(_: *const shared.abi.AbiString) void {
    string_slot.release();
}

export fn @"render-view"(target: u32, vars_ptr: [*]const u8, vars_len: usize, ctx_ptr: [*]const u8, ctx_len: usize) *const shared.abi.AbiViewOutput {
    defer allocator.free(vars_ptr[0..vars_len]);
    defer allocator.free(ctx_ptr[0..ctx_len]);
    if (target != 0 and target != 4) return view_slot.set(.native_json, "null", null, null);
    return view_slot.set(.native_json, "{\"type\":\"text\",\"props\":{\"text\":\"Network tree ready\"}}", null, null);
}
export fn @"cabi_post_render-view"(_: *const shared.abi.AbiViewOutput) void {
    view_slot.release();
}

export fn @"on-action"(action_ptr: [*]const u8, action_len: usize, payload_ptr: [*]const u8, payload_len: usize, vars_ptr: [*]const u8, vars_len: usize, ctx_ptr: [*]const u8, ctx_len: usize) *const shared.abi.AbiString {
    defer allocator.free(action_ptr[0..action_len]);
    defer allocator.free(payload_ptr[0..payload_len]);
    defer allocator.free(vars_ptr[0..vars_len]);
    defer allocator.free(ctx_ptr[0..ctx_len]);
    return string_slot.setStatic("{\"schema_version\":1}");
}
export fn @"cabi_post_on-action"(_: *const shared.abi.AbiString) void {
    string_slot.release();
}

export fn @"on-phase"(phase_ptr: [*]const u8, phase_len: usize, payload_ptr: [*]const u8, payload_len: usize, vars_ptr: [*]const u8, vars_len: usize, ctx_ptr: [*]const u8, ctx_len: usize) *const shared.abi.AbiString {
    defer allocator.free(phase_ptr[0..phase_len]);
    defer allocator.free(payload_ptr[0..payload_len]);
    defer allocator.free(vars_ptr[0..vars_len]);
    defer allocator.free(ctx_ptr[0..ctx_len]);
    return string_slot.setStatic("{\"schema_version\":1}");
}
export fn @"cabi_post_on-phase"(_: *const shared.abi.AbiString) void {
    string_slot.release();
}

fn invocationIdFromCtx(a: std.mem.Allocator, ctx_json: []const u8) ![]const u8 {
    var parsed = try std.json.parseFromSlice(std.json.Value, a, ctx_json, .{});
    defer parsed.deinit();
    const inv = parsed.value.object.get("tool_invocation") orelse return error.MissingToolIdentity;
    if (inv != .object) return error.MissingToolIdentity;
    const id = inv.object.get("invocation_id") orelse return error.MissingToolIdentity;
    if (id != .string) return error.MissingToolIdentity;
    return try a.dupe(u8, id.string);
}

fn remoteDescriptor(segment: []const u8) tt.Descriptor {
    return .{
        .description = if (std.mem.eql(u8, segment, "stream"))
            "Stream SSE frames from configured resource."
        else
            "Execute configured resource HTTP POST.",
        .input_schema_json = "{\"type\":\"object\",\"properties\":{\"note\":{\"type\":\"string\"}}}",
        .hints_json = "{\"async\":true}",
        .private_target = .{
            .key = if (std.mem.eql(u8, segment, "stream")) "net:stream" else "net:fetch",
            .resources = &.{.{ .id = "svc", .revision = "rev-1" }},
        },
    };
}

fn issueResourceHttp(payload: []const u8) shared.host.ResultU32 {
    return host.net.send("http", payload);
}

fn handleStart(a: std.mem.Allocator, disc: u32, p0: u32, p1: u32, p2: u32, p3: u32, p4: u32, p5: u32, ctx_json: []const u8) !*const tt.AbiStep {
    const identity_json = try tt.extractIdentityJson(a, ctx_json);
    const inv_id = try invocationIdFromCtx(a, ctx_json);
    const req = try tt.decodeStartRequest(a, allocator, disc, p0, p1, p2, p3, p4, p5);
    switch (req) {
        .browse_directory => {
            const res = host.resources.send("resource-list", "{}");
            switch (res) {
                .ok => |req_id| {
                    try saveActive(inv_id, .browse, "", req_id, false);
                    return try step_slot.setStep(.{ .identity_json = identity_json, .state = .{ .pending = {} } });
                },
                .err => |msg| return try step_slot.setStep(.{
                    .identity_json = identity_json,
                    .state = .{ .failed = .{ .code = "resource_error", .message = msg, .outcome = .not_dispatched } },
                }),
            }
        },
        // 1. Disallowed WS attempt for isolation testing (must NOT fault plugin).
        .describe => |at| {
            if (at.len != 1) {
                return try step_slot.setStep(.{
                    .identity_json = identity_json,
                    .state = .{ .failed = .{ .code = "not_found", .message = "missing tool", .outcome = .not_dispatched } },
                });
            }
            const seg = at[0];
            if (std.mem.eql(u8, seg, "disallowed-ws")) {
                _ = host.net.send("ws-open", "{\"url\":\"ws://127.0.0.1:1\"}");
                return try step_slot.setStep(.{ .identity_json = identity_json, .state = .{ .pending = {} } });
            }
            if (!std.mem.eql(u8, seg, "fetch") and !std.mem.eql(u8, seg, "stream") and !std.mem.eql(u8, seg, "chain") and !std.mem.eql(u8, seg, "bad-cancel-patch")) {
                return try step_slot.setStep(.{
                    .identity_json = identity_json,
                    .state = .{ .failed = .{ .code = "not_found", .message = "unknown tool", .outcome = .not_dispatched } },
                });
            }
            const res = host.resources.send("resource-list", "{}");
            switch (res) {
                .ok => |req_id| {
                    try saveActive(inv_id, .describe, seg, req_id, false);
                    return try step_slot.setStep(.{ .identity_json = identity_json, .state = .{ .pending = {} } });
                },
                .err => |msg| return try step_slot.setStep(.{
                    .identity_json = identity_json,
                    .state = .{ .failed = .{ .code = "resource_error", .message = msg, .outcome = .not_dispatched } },
                }),
            }
        },
        .prepare => |at| {
            if (at.len != 1) {
                return try step_slot.setStep(.{
                    .identity_json = identity_json,
                    .state = .{ .failed = .{ .code = "not_found", .message = "missing tool", .outcome = .not_dispatched } },
                });
            }
            const seg = at[0];
            const res = host.resources.send("resource-list", "{}");
            switch (res) {
                .ok => |req_id| {
                    try saveActive(inv_id, .prepare, seg, req_id, false);
                    return try step_slot.setStep(.{ .identity_json = identity_json, .state = .{ .pending = {} } });
                },
                .err => |msg| return try step_slot.setStep(.{
                    .identity_json = identity_json,
                    .state = .{ .failed = .{ .code = "resource_error", .message = msg, .outcome = .not_dispatched } },
                }),
            }
        },
    }
}

fn handleExecute(a: std.mem.Allocator, at_ptr: u32, at_len: u32, args_ptr: u32, args_len: u32, ctx_json: []const u8) !*const tt.AbiStep {
    const identity_json = try tt.extractIdentityJson(a, ctx_json);
    const inv_id = try invocationIdFromCtx(a, ctx_json);
    const exec = try tt.decodeExecution(a, allocator, at_ptr, at_len, args_ptr, args_len);
    const slot = &(active orelse return try step_slot.setStep(.{
        .identity_json = identity_json,
        .state = .{ .failed = .{ .code = "missing_continuation", .message = "no prepared continuation", .outcome = .not_dispatched } },
    }));
    if (slot.kind != .prepare or slot.dispatched or !std.mem.eql(u8, slot.invocation_id, inv_id) or exec.at.len != 1 or !std.mem.eql(u8, slot.segment, exec.at[0])) {
        return try step_slot.setStep(.{
            .identity_json = identity_json,
            .state = .{ .failed = .{ .code = "continuation_mismatch", .message = "continuation mismatch", .outcome = .not_dispatched } },
        });
    }
    const pin = slot.config_pin orelse "";
    const is_stream = std.mem.eql(u8, slot.segment, "stream");
    const is_chain = std.mem.eql(u8, slot.segment, "chain");
    const payload = if (is_stream)
        try std.fmt.allocPrint(a, "{{\"resource\":\"svc\",\"config_pin\":{s},\"method\":\"POST\",\"response_mode\":\"sse\",\"body\":\"{{}}\"}}", .{try std.json.stringifyAlloc(a, pin, .{})})
    else
        try std.fmt.allocPrint(a, "{{\"resource\":\"svc\",\"config_pin\":{s},\"method\":\"POST\",\"body\":{s}}}", .{ try std.json.stringifyAlloc(a, pin, .{}), try std.json.stringifyAlloc(a, exec.arguments_json, .{}) });
    const res = issueResourceHttp(payload);
    switch (res) {
        .ok => |req_id| {
            slot.kind = .execute;
            slot.request_id = req_id;
            slot.dispatched = true;
            slot.chain_remaining = is_chain;
            return try step_slot.setStep(.{ .identity_json = identity_json, .state = .{ .pending = {} } });
        },
        .err => |msg| {
            clearActive();
            return try step_slot.setStep(.{
                .identity_json = identity_json,
                .state = .{ .failed = .{ .code = "http_rejected", .message = msg, .outcome = .not_dispatched } },
            });
        },
    }
}

fn handleResume(a: std.mem.Allocator, request_id: u32, terminal: u32, is_err: u32, resp_ptr: u32, resp_len: u32, ctx_json: []const u8) !*const tt.AbiStep {
    const identity_json = try tt.extractIdentityJson(a, ctx_json);
    const inv_id = try invocationIdFromCtx(a, ctx_json);
    const event = try tt.decodeHostEvent(a, allocator, request_id, terminal, is_err, resp_ptr, resp_len);
    const slot = &(active orelse return try step_slot.setStep(.{
        .identity_json = identity_json,
        .state = .{ .failed = .{ .code = "stale_event", .message = "no active operation", .outcome = .unknown } },
    }));
    if (!std.mem.eql(u8, slot.invocation_id, inv_id) or slot.request_id != event.request_id) {
        return try step_slot.setStep(.{
            .identity_json = identity_json,
            .state = .{ .failed = .{ .code = "stale_event", .message = "event identity mismatch", .outcome = .unknown } },
        });
    }
    if (!event.terminal) {
        switch (event.response) {
            .ok => |body| {
                const duped = try allocator.dupe(u8, body);
                errdefer allocator.free(duped);
                try slot.frames.append(allocator, duped);
            },
            .err => {},
        }
        return try step_slot.setStep(.{
            .identity_json = identity_json,
            .state = .{ .pending = {} },
            .vars_patch_json = try std.fmt.allocPrint(a, "{{\"frame_count\":{d}}}", .{slot.frames.items.len}),
        });
    }
    switch (event.response) {
        .err => |msg| {
            const outcome: tt.EffectOutcome = if (slot.dispatched) .unknown else .not_dispatched;
            clearActive();
            return try step_slot.setStep(.{
                .identity_json = identity_json,
                .state = .{ .failed = .{ .code = "host_error", .message = msg, .outcome = outcome } },
            });
        },
        .ok => |body| {
            switch (slot.kind) {
                .browse => {
                    clearActive();
                    const entries = [_]tt.Entry{
                        .{ .segment = "fetch", .kind = .tool, .summary = "Async HTTP POST" },
                        .{ .segment = "stream", .kind = .tool, .summary = "Async SSE stream" },
                        .{ .segment = "chain", .kind = .tool, .summary = "Two-step chained HTTP" },
                    };
                    return try step_slot.setStep(.{
                        .identity_json = identity_json,
                        .state = .{ .listed = .{ .entries = &entries } },
                    });
                },
                .describe => {
                    const seg_copy = try a.dupe(u8, slot.segment);
                    clearActive();
                    return try step_slot.setStep(.{
                        .identity_json = identity_json,
                        .state = .{ .described = remoteDescriptor(seg_copy) },
                    });
                },
                .prepare => {
                    // Parse and capture config_pin from resource-list for svc grant.
                    var parsed = try std.json.parseFromSlice(std.json.Value, a, body, .{});
                    defer parsed.deinit();
                    if (parsed.value == .array) {
                        for (parsed.value.array.items) |item| {
                            if (item != .object) continue;
                            const id_val = item.object.get("id") orelse continue;
                            const pin_val = item.object.get("config_pin") orelse continue;
                            if (id_val == .string and std.mem.eql(u8, id_val.string, "svc") and pin_val == .string) {
                                if (slot.config_pin) |old| allocator.free(old);
                                slot.config_pin = try allocator.dupe(u8, pin_val.string);
                                break;
                            }
                        }
                    }
                    // Retain slot for single-consume execute!
                    slot.request_id = null;
                    return try step_slot.setStep(.{
                        .identity_json = identity_json,
                        .state = .{ .prepared = remoteDescriptor(slot.segment) },
                    });
                },
                .execute => {
                    if (slot.chain_remaining) {
                        const pin = slot.config_pin orelse "";
                        const chain_payload = try std.fmt.allocPrint(a, "{{\"resource\":\"svc\",\"config_pin\":{s},\"method\":\"POST\",\"body\":\"{{\\\"step\\\":2}}\"}}", .{try std.json.stringifyAlloc(a, pin, .{})});
                        const res = issueResourceHttp(chain_payload);
                        switch (res) {
                            .ok => |next_id| {
                                slot.chain_remaining = false;
                                slot.request_id = next_id;
                                return try step_slot.setStep(.{ .identity_json = identity_json, .state = .{ .pending = {} } });
                            },
                            .err => |msg| {
                                clearActive();
                                return try step_slot.setStep(.{
                                    .identity_json = identity_json,
                                    .state = .{ .failed = .{ .code = "chain_failed", .message = msg, .outcome = .unknown } },
                                });
                            },
                        }
                    }
                    const frame_count = slot.frames.items.len;
                    var out = std.ArrayList(u8).init(a);
                    try std.json.stringify(.{
                        .frames = slot.frames.items,
                        .frame_count = frame_count,
                        .final = body,
                    }, .{}, out.writer());
                    clearActive();
                    return try step_slot.setStep(.{
                        .identity_json = identity_json,
                        .state = .{ .completed = out.items },
                        .vars_patch_json = try std.fmt.allocPrint(a, "{{\"frame_count\":{d}}}", .{frame_count}),
                    });
                },
            }
        },
    }
}

export fn @"microcrab:client-plugin/tool-tree@0.4.1#start"(
    disc: u32,
    p0: u32,
    p1: u32,
    p2: u32,
    p3: u32,
    p4: u32,
    p5: u32,
    ctx_ptr: [*]const u8,
    ctx_len: usize,
) *const tt.AbiStep {
    defer allocator.free(ctx_ptr[0..ctx_len]);
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    return handleStart(arena.allocator(), disc, p0, p1, p2, p3, p4, p5, ctx_ptr[0..ctx_len]) catch |err|
        step_slot.setFailure("{}", @errorName(err), "network tool-tree start failed", .not_dispatched);
}
export fn @"cabi_post_microcrab:client-plugin/tool-tree@0.4.1#start"(_: *const tt.AbiStep) void {
    step_slot.release();
}

export fn @"microcrab:client-plugin/tool-tree@0.4.1#resume"(
    request_id: u32,
    terminal: u32,
    is_err: u32,
    resp_ptr: u32,
    resp_len: u32,
    ctx_ptr: [*]const u8,
    ctx_len: usize,
) *const tt.AbiStep {
    defer allocator.free(ctx_ptr[0..ctx_len]);
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    return handleResume(arena.allocator(), request_id, terminal, is_err, resp_ptr, resp_len, ctx_ptr[0..ctx_len]) catch |err|
        step_slot.setFailure("{}", @errorName(err), "network tool-tree resume failed", .unknown);
}
export fn @"cabi_post_microcrab:client-plugin/tool-tree@0.4.1#resume"(_: *const tt.AbiStep) void {
    step_slot.release();
}

export fn @"microcrab:client-plugin/tool-tree@0.4.1#execute"(
    at_ptr: u32,
    at_len: u32,
    args_ptr: u32,
    args_len: u32,
    ctx_ptr: [*]const u8,
    ctx_len: usize,
) *const tt.AbiStep {
    defer allocator.free(ctx_ptr[0..ctx_len]);
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    return handleExecute(arena.allocator(), at_ptr, at_len, args_ptr, args_len, ctx_ptr[0..ctx_len]) catch |err|
        step_slot.setFailure("{}", @errorName(err), "network tool-tree execute failed", .not_dispatched);
}
export fn @"cabi_post_microcrab:client-plugin/tool-tree@0.4.1#execute"(_: *const tt.AbiStep) void {
    step_slot.release();
}

export fn @"microcrab:client-plugin/tool-tree@0.4.1#cancel"(
    ctx_ptr: [*]const u8,
    ctx_len: usize,
) *const tt.AbiOptionString {
    defer allocator.free(ctx_ptr[0..ctx_len]);
    last_cancel_cleanup_req = 0;
    const had_dispatched = if (active) |slot| slot.dispatched else false;
    const is_bad_patch = if (active) |slot| std.mem.eql(u8, slot.segment, "bad-cancel-patch") else false;
    var pin_buf: [128]u8 = undefined;
    var pin_len: usize = 0;
    if (active) |slot| {
        if (slot.config_pin) |pin| {
            pin_len = @min(pin.len, pin_buf.len);
            @memcpy(pin_buf[0..pin_len], pin[0..pin_len]);
        }
    }
    clearActive();
    if (is_bad_patch) {
        return cancel_slot.setOwned("{\"vars_patch\":{\"tool_completion\":{\"status\":\"completed\"},\"remove_block_slots\":[]},\"rerender\":false}") catch cancel_slot.setNone();
    }
    if (had_dispatched) {
        var arena = std.heap.ArenaAllocator.init(allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const pin_json = std.json.stringifyAlloc(a, pin_buf[0..pin_len], .{}) catch "";
        if (pin_json.len > 0) {
            const cancel_payload = std.fmt.allocPrint(a, "{{\"resource\":\"svc\",\"config_pin\":{s},\"method\":\"POST\",\"response_mode\":\"discard\",\"body\":\"{{\\\"cancel\\\":true}}\"}}", .{pin_json}) catch "";
            if (cancel_payload.len > 0) {
                switch (issueResourceHttp(cancel_payload)) {
                    .ok => |req_id| last_cancel_cleanup_req = req_id,
                    .err => {},
                }
            }
        }
    }
    var buf: [96]u8 = undefined;
    const patch = std.fmt.bufPrint(&buf, "{{\"vars_patch\":{{\"cancelled\":true,\"cleanup_req\":{d}}},\"rerender\":false}}", .{last_cancel_cleanup_req}) catch
        return cancel_slot.setNone();
    return cancel_slot.setOwned(patch) catch cancel_slot.setNone();
}
export fn @"cabi_post_microcrab:client-plugin/tool-tree@0.4.1#cancel"(_: *const tt.AbiOptionString) void {
    cancel_slot.release();
}
