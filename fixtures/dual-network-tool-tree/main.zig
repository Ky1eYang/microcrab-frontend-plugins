//! Minimal test-only `dual-network-tool-tree` Component fixture (ABI 0.4.1).
//! Exports both legacy `start-tool`/`cancel-tool` and `tool-tree@0.4.1` so tests
//! can verify independent routing without modifying maintained plugins.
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

export fn manifest() *const shared.abi.AbiManifest {
    manifest_buf = shared.abi.manifestInit(
        "microcrab.test-dual-tree",
        "Dual network tool-tree fixture",
        "0.1.0",
        "Test-only dual-export provider (legacy + tool-tree@0.4.1).",
        &targets,
        &.{},
    );
    return &manifest_buf;
}
export fn cabi_post_manifest(_: *const shared.abi.AbiManifest) void {}

export fn init(ctx_ptr: [*]const u8, ctx_len: usize) *const shared.abi.AbiString {
    defer allocator.free(ctx_ptr[0..ctx_len]);
    return string_slot.setStatic("{\"schema_version\":1,\"vars_patch\":{\"ready\":true}}");
}
export fn cabi_post_init(_: *const shared.abi.AbiString) void {
    string_slot.release();
}

export fn @"render-view"(target: u32, vars_ptr: [*]const u8, vars_len: usize, ctx_ptr: [*]const u8, ctx_len: usize) *const shared.abi.AbiViewOutput {
    defer allocator.free(vars_ptr[0..vars_len]);
    defer allocator.free(ctx_ptr[0..ctx_len]);
    if (target != 0) return view_slot.set(.native_json, "null", null, null);
    return view_slot.set(.native_json, "{\"type\":\"text\",\"props\":{\"text\":\"Dual tree ready\"}}", null, null);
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

// Legacy `tool-plugin` exports.
export fn @"start-tool"(request_ptr: [*]const u8, request_len: usize, ctx_ptr: [*]const u8, ctx_len: usize) *const shared.abi.AbiString {
    defer allocator.free(request_ptr[0..request_len]);
    defer allocator.free(ctx_ptr[0..ctx_len]);
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const identity_json = tt.extractIdentityJson(a, ctx_ptr[0..ctx_len]) catch {
        return string_slot.setStatic("{\"schema_version\":1,\"error\":\"missing tool_invocation\"}");
    };
    const out = std.fmt.allocPrint(
        allocator,
        "{{\"schema_version\":1,\"tool_completion\":{{\"identity\":{s},\"status\":\"completed\",\"output\":{{\"route\":\"legacy\"}}}}}}",
        .{identity_json},
    ) catch @trap();
    return string_slot.setOwned(out);
}
export fn @"cabi_post_start-tool"(_: *const shared.abi.AbiString) void {
    string_slot.release();
}

export fn @"cancel-tool"(ctx_ptr: [*]const u8, ctx_len: usize) *const shared.abi.AbiString {
    defer allocator.free(ctx_ptr[0..ctx_len]);
    return string_slot.setStatic("{\"schema_version\":1}");
}
export fn @"cabi_post_cancel-tool"(_: *const shared.abi.AbiString) void {
    string_slot.release();
}

// Typed `tool-tree@0.4.1` exports.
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
    const a = arena.allocator();
    const identity_json = tt.extractIdentityJson(a, ctx_ptr[0..ctx_len]) catch
        return step_slot.setFailure("{}", "missing_identity", "missing tool_invocation", .not_dispatched);
    const req = tt.decodeStartRequest(a, allocator, disc, p0, p1, p2, p3, p4, p5) catch |err|
        return step_slot.setFailure(identity_json, @errorName(err), "dual start decode failed", .not_dispatched);
    return switch (req) {
        .browse_directory => blk: {
            const entries = [_]tt.Entry{
                .{ .segment = "echo", .kind = .tool, .summary = "Dual tree route" },
            };
            break :blk step_slot.setStep(.{
                .identity_json = identity_json,
                .state = .{ .listed = .{ .entries = &entries } },
            }) catch step_slot.setFailure(identity_json, "oom", "step alloc failed", .not_dispatched);
        },
        else => step_slot.setFailure(identity_json, "unsupported", "dual fixture supports browse only", .not_dispatched),
    };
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
    return step_slot.setFailure(identity_json, "unexpected_resume", "dual fixture does not issue host requests", .not_dispatched);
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
    _ = tt.decodeExecution(arena.allocator(), allocator, at_ptr, at_len, args_ptr, args_len) catch {};
    const identity_json = tt.extractIdentityJson(arena.allocator(), ctx_ptr[0..ctx_len]) catch "{}";
    return step_slot.setFailure(identity_json, "missing_continuation", "no prepared continuation", .not_dispatched);
}
export fn @"cabi_post_microcrab:client-plugin/tool-tree@0.4.1#execute"(_: *const tt.AbiStep) void {
    step_slot.release();
}

export fn @"microcrab:client-plugin/tool-tree@0.4.1#cancel"(
    ctx_ptr: [*]const u8,
    ctx_len: usize,
) *const tt.AbiOptionString {
    defer allocator.free(ctx_ptr[0..ctx_len]);
    return cancel_slot.setNone();
}
export fn @"cabi_post_microcrab:client-plugin/tool-tree@0.4.1#cancel"(_: *const tt.AbiOptionString) void {
    cancel_slot.release();
}
