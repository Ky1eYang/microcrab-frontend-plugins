//! Test-only minimal `local-tool-tree` Component fixture (ABI 0.4.1).
//! Imports NO operational Host capabilities (`net`, `resources`, `storage`, `session-state*`, `conversation`).
const std = @import("std");
const shared = @import("shared");
const tt = shared.tool_tree;
const allocator = shared.abi.allocator;

comptime {
    shared.abi.exportDefaultRealloc();
}

const targets = [_]u8{0}; // sidebar
var manifest_buf: shared.abi.AbiManifest = undefined;
var string_slot = shared.abi.OwnedStringSlot(allocator){};
var view_slot = shared.abi.OwnedViewSlot(allocator){};
var step_slot = tt.OwnedStepSlot(allocator){};
var cancel_slot = tt.OwnedOptionStringSlot(allocator){};

var prepared_invocation: ?[]u8 = null;
var prepared_segment: ?[]u8 = null;

fn clearPrepared() void {
    if (prepared_invocation) |bytes| {
        std.crypto.utils.secureZero(u8, bytes);
        allocator.free(bytes);
        prepared_invocation = null;
    }
    if (prepared_segment) |bytes| {
        allocator.free(bytes);
        prepared_segment = null;
    }
}

export fn manifest() *const shared.abi.AbiManifest {
    manifest_buf = shared.abi.manifestInit(
        "microcrab.test-local-tree",
        "Local tool-tree fixture",
        "0.1.0",
        "Test-only local tool-tree provider with zero network imports.",
        &targets,
        &.{},
    );
    return &manifest_buf;
}
export fn cabi_post_manifest(_: *const shared.abi.AbiManifest) void {}

export fn init(ctx_ptr: [*]const u8, ctx_len: usize) *const shared.abi.AbiString {
    defer allocator.free(ctx_ptr[0..ctx_len]);
    return string_slot.setStatic("{\"schema_version\":1,\"vars_patch\":{\"ready\":true,\"calls\":0}}");
}
export fn cabi_post_init(_: *const shared.abi.AbiString) void {
    string_slot.release();
}

export fn @"render-view"(target: u32, vars_ptr: [*]const u8, vars_len: usize, ctx_ptr: [*]const u8, ctx_len: usize) *const shared.abi.AbiViewOutput {
    defer allocator.free(vars_ptr[0..vars_len]);
    defer allocator.free(ctx_ptr[0..ctx_len]);
    if (target != 0) return view_slot.set(.native_json, "null", null, null);
    return view_slot.set(.native_json, "{\"type\":\"text\",\"props\":{\"text\":\"Local tree ready\"}}", null, null);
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

fn upperDescriptor() tt.Descriptor {
    return .{
        .description = "Convert text to ASCII uppercase synchronously.",
        .input_schema_json = "{\"type\":\"object\",\"required\":[\"text\"],\"properties\":{\"text\":{\"type\":\"string\"}},\"additionalProperties\":false}",
        .output_schema_json = "{\"type\":\"object\",\"required\":[\"text\"],\"properties\":{\"text\":{\"type\":\"string\"}}}",
        .hints_json = "{\"idempotent\":true,\"local\":true}",
        .private_target = .{
            .key = "local:upper",
            .resources = &.{},
        },
    };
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

fn handleStart(a: std.mem.Allocator, disc: u32, p0: u32, p1: u32, p2: u32, p3: u32, p4: u32, p5: u32, ctx_json: []const u8) !*const tt.AbiStep {
    const identity_json = try tt.extractIdentityJson(a, ctx_json);
    const req = try tt.decodeStartRequest(a, allocator, disc, p0, p1, p2, p3, p4, p5);
    switch (req) {
        .browse_directory => |browse| {
            if (browse.at.len != 0) {
                return try step_slot.setStep(.{
                    .identity_json = identity_json,
                    .state = .{ .failed = .{ .code = "not_found", .message = "directory not found", .outcome = .not_dispatched } },
                });
            }
            const entries = [_]tt.Entry{
                .{ .segment = "upper", .kind = .tool, .summary = "Uppercase text" },
                .{ .segment = "invalid-transition", .kind = .tool, .summary = "Test fault: illegal progress" },
                .{ .segment = "bad-identity", .kind = .tool, .summary = "Test fault: echoed identity mismatch" },
                .{ .segment = "bad-ui-patch", .kind = .tool, .summary = "Test fault: forbidden UI patch" },
            };
            return try step_slot.setStep(.{
                .identity_json = identity_json,
                .state = .{ .listed = .{ .entries = &entries } },
                .vars_patch_json = "{\"last_op\":\"list\"}",
            });
        },
        .describe => |at| {
            if (at.len != 1) {
                return try step_slot.setStep(.{
                    .identity_json = identity_json,
                    .state = .{ .failed = .{ .code = "not_found", .message = "tool not found", .outcome = .not_dispatched } },
                });
            }
            const seg = at[0];
            if (std.mem.eql(u8, seg, "invalid-transition")) {
                return try step_slot.setStep(.{
                    .identity_json = identity_json,
                    .state = .{ .listed = .{ .entries = &.{} } },
                });
            }
            if (std.mem.eql(u8, seg, "bad-identity")) {
                const tampered = try std.mem.replaceOwned(u8, a, identity_json, "\"invocation_id\":\"", "\"invocation_id\":\"tampered-");
                return try step_slot.setStep(.{
                    .identity_json = tampered,
                    .state = .{ .described = upperDescriptor() },
                });
            }
            if (std.mem.eql(u8, seg, "bad-ui-patch")) {
                return try step_slot.setStep(.{
                    .identity_json = identity_json,
                    .state = .{ .described = upperDescriptor() },
                    .vars_patch_json = "{\"tool_completion\":{\"status\":\"completed\"}}",
                });
            }
            if (std.mem.eql(u8, seg, "upper")) {
                return try step_slot.setStep(.{
                    .identity_json = identity_json,
                    .state = .{ .described = upperDescriptor() },
                    .vars_patch_json = "{\"last_op\":\"describe\"}",
                });
            }
            return try step_slot.setStep(.{
                .identity_json = identity_json,
                .state = .{ .failed = .{ .code = "not_found", .message = "tool not found", .outcome = .not_dispatched } },
            });
        },
        .prepare => |at| {
            if (at.len != 1 or !std.mem.eql(u8, at[0], "upper")) {
                return try step_slot.setStep(.{
                    .identity_json = identity_json,
                    .state = .{ .failed = .{ .code = "not_found", .message = "tool not found", .outcome = .not_dispatched } },
                });
            }
            const inv_id = try invocationIdFromCtx(a, ctx_json);
            clearPrepared();
            prepared_invocation = try allocator.dupe(u8, inv_id);
            prepared_segment = try allocator.dupe(u8, at[0]);
            return try step_slot.setStep(.{
                .identity_json = identity_json,
                .state = .{ .prepared = upperDescriptor() },
            });
        },
    }
}

fn handleExecute(a: std.mem.Allocator, at_ptr: u32, at_len: u32, args_ptr: u32, args_len: u32, ctx_json: []const u8) !*const tt.AbiStep {
    const identity_json = try tt.extractIdentityJson(a, ctx_json);
    const inv_id = try invocationIdFromCtx(a, ctx_json);
    const exec = try tt.decodeExecution(a, allocator, at_ptr, at_len, args_ptr, args_len);
    const saved_inv = prepared_invocation orelse return try step_slot.setStep(.{
        .identity_json = identity_json,
        .state = .{ .failed = .{ .code = "missing_continuation", .message = "no prepared continuation", .outcome = .not_dispatched } },
    });
    const saved_seg = prepared_segment orelse return try step_slot.setStep(.{
        .identity_json = identity_json,
        .state = .{ .failed = .{ .code = "missing_continuation", .message = "no prepared segment", .outcome = .not_dispatched } },
    });
    if (!std.mem.eql(u8, saved_inv, inv_id) or exec.at.len != 1 or !std.mem.eql(u8, saved_seg, exec.at[0])) {
        return try step_slot.setStep(.{
            .identity_json = identity_json,
            .state = .{ .failed = .{ .code = "continuation_mismatch", .message = "prepared continuation does not match", .outcome = .not_dispatched } },
        });
    }
    // Consume the continuation exactly once before producing output.
    clearPrepared();
    var parsed = try std.json.parseFromSlice(std.json.Value, a, exec.arguments_json, .{});
    defer parsed.deinit();
    if (parsed.value != .object) {
        return try step_slot.setStep(.{
            .identity_json = identity_json,
            .state = .{ .failed = .{ .code = "invalid_arguments", .message = "arguments must be an object", .outcome = .rejected } },
        });
    }
    const text_val = parsed.value.object.get("text") orelse {
        return try step_slot.setStep(.{
            .identity_json = identity_json,
            .state = .{ .failed = .{ .code = "invalid_arguments", .message = "missing text field", .outcome = .rejected } },
        });
    };
    if (text_val != .string) {
        return try step_slot.setStep(.{
            .identity_json = identity_json,
            .state = .{ .failed = .{ .code = "invalid_arguments", .message = "text must be a string", .outcome = .rejected } },
        });
    }
    const upper = try a.alloc(u8, text_val.string.len);
    for (text_val.string, 0..) |c, i| upper[i] = std.ascii.toUpper(c);
    var out = std.ArrayList(u8).init(a);
    try std.json.stringify(.{ .text = upper }, .{}, out.writer());
    return try step_slot.setStep(.{
        .identity_json = identity_json,
        .state = .{ .completed = out.items },
        .vars_patch_json = "{\"last_op\":\"execute\"}",
    });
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
        step_slot.setFailure("{}", @errorName(err), "local tool-tree start failed", .not_dispatched);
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
    _ = tt.decodeHostEvent(arena.allocator(), allocator, request_id, terminal, is_err, resp_ptr, resp_len) catch {};
    const identity_json = tt.extractIdentityJson(arena.allocator(), ctx_ptr[0..ctx_len]) catch "{}";
    return step_slot.setFailure(identity_json, "unexpected_resume", "local provider does not issue host requests", .not_dispatched);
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
        step_slot.setFailure("{}", @errorName(err), "local tool-tree execute failed", .not_dispatched);
}
export fn @"cabi_post_microcrab:client-plugin/tool-tree@0.4.1#execute"(_: *const tt.AbiStep) void {
    step_slot.release();
}

export fn @"microcrab:client-plugin/tool-tree@0.4.1#cancel"(
    ctx_ptr: [*]const u8,
    ctx_len: usize,
) *const tt.AbiOptionString {
    defer allocator.free(ctx_ptr[0..ctx_len]);
    clearPrepared();
    return cancel_slot.setOwned("{\"vars_patch\":{\"cancelled\":true},\"rerender\":false}") catch cancel_slot.setNone();
}
export fn @"cabi_post_microcrab:client-plugin/tool-tree@0.4.1#cancel"(_: *const tt.AbiOptionString) void {
    cancel_slot.release();
}
