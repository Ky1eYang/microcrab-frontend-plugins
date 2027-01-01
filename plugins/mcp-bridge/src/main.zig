const std = @import("std");
const shared = @import("shared");
const tt = shared.tool_tree;
const j = @import("json_helpers.zig");
const engine_module = @import("runtime.zig");
const Engine = engine_module.Runtime(shared.host.v0_4_1);
const allocator = shared.abi.allocator;
const assets = @import("ui_assets");

comptime {
    shared.abi.exportDefaultRealloc();
}

var engine: ?Engine = null;
fn runtime() !*Engine {
    if (engine == null) engine = try Engine.init(allocator);
    return &engine.?;
}
const targets = [_]u8{ 0, 4 };
const description = "Multi-server MCP tools. Browse, describe, and call authorized MCP tools; expired references require describe again; never retry uncertain effects.";
var manifest_buffer: shared.abi.AbiManifest = undefined;
export fn manifest() *const shared.abi.AbiManifest {
    manifest_buffer = shared.abi.manifestInit("microcrab.mcp-bridge", "MCP bridge", engine_module.guest_version, description, &targets, &.{});
    return &manifest_buffer;
}
export fn cabi_post_manifest(_: *const shared.abi.AbiManifest) void {}

var string_slot = shared.abi.OwnedStringSlot(allocator){};
var view_slot = shared.abi.OwnedViewSlot(allocator){};
var step_slot = tt.OwnedStepSlot(allocator){};
var cancel_slot = tt.OwnedOptionStringSlot(allocator){};

fn failure(err: anyerror) *const shared.abi.AbiString {
    const source = std.fmt.allocPrint(allocator, "{{\"schema_version\":1,\"error\":\"{s}\"}}", .{@errorName(err)}) catch @trap();
    return string_slot.setOwned(source);
}

const Kind = enum { init, action, phase, start, cancel };
fn execute(kind: Kind, name: []const u8, payload_source: []const u8, context_source: []const u8) !*const shared.abi.AbiString {
    if (context_source.len > 64 * 1024 or payload_source.len > 4 * 1024 * 1024) return error.LifecycleJsonBudget;
    var wiping = shared.memory.WipingAllocator{ .parent = allocator };
    var arena = std.heap.ArenaAllocator.init(if (kind == .action) wiping.allocator() else allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ctx = try j.parse(a, context_source);
    const payload = if (payload_source.len > 0) try j.parse(a, payload_source) else j.object(a);
    defer if (kind == .action) {
        if (j.text(j.get(payload, "authorization"))) |secret| std.crypto.utils.secureZero(u8, @constCast(secret));
    };
    const instance = try runtime();
    const result = switch (kind) {
        .init => try instance.initialize(a, ctx),
        .action => try instance.action(a, name, payload, ctx),
        .phase => try instance.phase(a, name, payload, ctx),
        .start => try instance.start(a, payload, ctx),
        .cancel => try instance.cancel(a, ctx),
    };
    return string_slot.setOwned(try j.stringify(allocator, result));
}

export fn init(ctx_ptr: [*]const u8, ctx_len: usize) *const shared.abi.AbiString {
    defer allocator.free(ctx_ptr[0..ctx_len]);
    return execute(.init, "", "", ctx_ptr[0..ctx_len]) catch |err| failure(err);
}
export fn cabi_post_init(_: *const shared.abi.AbiString) void {
    string_slot.release();
}

export fn @"start-tool"(request_ptr: [*]const u8, request_len: usize, ctx_ptr: [*]const u8, ctx_len: usize) *const shared.abi.AbiString {
    defer allocator.free(request_ptr[0..request_len]);
    defer allocator.free(ctx_ptr[0..ctx_len]);
    return execute(.start, "", request_ptr[0..request_len], ctx_ptr[0..ctx_len]) catch |err| failure(err);
}
export fn @"cabi_post_start-tool"(_: *const shared.abi.AbiString) void {
    string_slot.release();
}

export fn @"cancel-tool"(ctx_ptr: [*]const u8, ctx_len: usize) *const shared.abi.AbiString {
    defer allocator.free(ctx_ptr[0..ctx_len]);
    return execute(.cancel, "", "", ctx_ptr[0..ctx_len]) catch |err| failure(err);
}
export fn @"cabi_post_cancel-tool"(_: *const shared.abi.AbiString) void {
    string_slot.release();
}

export fn @"on-action"(action_ptr: [*]const u8, action_len: usize, payload_ptr: [*]const u8, payload_len: usize, vars_ptr: [*]const u8, vars_len: usize, ctx_ptr: [*]const u8, ctx_len: usize) *const shared.abi.AbiString {
    defer allocator.free(action_ptr[0..action_len]);
    defer allocator.free(payload_ptr[0..payload_len]);
    defer allocator.free(vars_ptr[0..vars_len]);
    defer allocator.free(ctx_ptr[0..ctx_len]);
    defer std.crypto.utils.secureZero(u8, @constCast(payload_ptr[0..payload_len]));
    return execute(.action, action_ptr[0..action_len], payload_ptr[0..payload_len], ctx_ptr[0..ctx_len]) catch |err| failure(err);
}
export fn @"cabi_post_on-action"(_: *const shared.abi.AbiString) void {
    string_slot.release();
}

export fn @"on-phase"(phase_ptr: [*]const u8, phase_len: usize, payload_ptr: [*]const u8, payload_len: usize, vars_ptr: [*]const u8, vars_len: usize, ctx_ptr: [*]const u8, ctx_len: usize) *const shared.abi.AbiString {
    defer allocator.free(phase_ptr[0..phase_len]);
    defer allocator.free(payload_ptr[0..payload_len]);
    defer allocator.free(vars_ptr[0..vars_len]);
    defer allocator.free(ctx_ptr[0..ctx_len]);
    return execute(.phase, phase_ptr[0..phase_len], payload_ptr[0..payload_len], ctx_ptr[0..ctx_len]) catch |err| failure(err);
}
export fn @"cabi_post_on-phase"(_: *const shared.abi.AbiString) void {
    string_slot.release();
}

fn render(target: u32, context_source: []const u8) !*const shared.abi.AbiViewOutput {
    if (context_source.len > 64 * 1024) return error.LifecycleJsonBudget;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ctx = try j.parse(a, context_source);
    const instance = try runtime();
    try instance.updateContext(a, ctx);
    const result = try instance.result(a, null);
    const patch = try j.stringify(allocator, j.get(result, "vars_patch"));
    errdefer allocator.free(patch);
    const envelope = try shared.json.createEnvelope(allocator, if (target == 4) assets.settings_html else assets.sidebar_html, if (target == 4) "{\"$ref\":\"settings\"}" else "{\"$ref\":\"sidebar\"}");
    return view_slot.setOwned(.webview_html, envelope, patch);
}

export fn @"render-view"(target: u32, vars_ptr: [*]const u8, vars_len: usize, ctx_ptr: [*]const u8, ctx_len: usize) *const shared.abi.AbiViewOutput {
    defer allocator.free(vars_ptr[0..vars_len]);
    defer allocator.free(ctx_ptr[0..ctx_len]);
    if (target != 0 and target != 4) return view_slot.set(.native_json, "null", null, null);
    return render(target, ctx_ptr[0..ctx_len]) catch |err| view_slot.set(.native_json, "null", null, @errorName(err));
}
export fn @"cabi_post_render-view"(_: *const shared.abi.AbiViewOutput) void {
    view_slot.release();
}

// Typed `tool-tree@0.4.1` exports sharing the same Runtime, grants, and slots.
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
    const ctx_source = ctx_ptr[0..ctx_len];
    const identity_json = tt.extractIdentityJson(a, ctx_source) catch
        return step_slot.setFailure("{}", "missing_identity", "missing tool_invocation", .not_dispatched);
    const req = tt.decodeStartRequest(a, allocator, disc, p0, p1, p2, p3, p4, p5) catch |err|
        return step_slot.setFailure(identity_json, @errorName(err), "invalid tool-tree start request", .not_dispatched);
    const ctx = j.parse(a, ctx_source) catch |err|
        return step_slot.setFailure(identity_json, @errorName(err), "invalid tool-tree context", .not_dispatched);
    const instance = runtime() catch |err|
        return step_slot.setFailure(identity_json, @errorName(err), "MCP runtime init failed", .not_dispatched);
    const step = instance.treeStart(a, req, identity_json, ctx) catch |err|
        return step_slot.setFailure(identity_json, @errorName(err), "MCP tool-tree start failed", .not_dispatched);
    return step_slot.setStep(step) catch |err|
        step_slot.setFailure(identity_json, @errorName(err), "MCP step encoding failed", .not_dispatched);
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
    const a = arena.allocator();
    const ctx_source = ctx_ptr[0..ctx_len];
    const identity_json = tt.extractIdentityJson(a, ctx_source) catch
        return step_slot.setFailure("{}", "missing_identity", "missing tool_invocation", .unknown);
    const ev = tt.decodeHostEvent(a, allocator, request_id, terminal, is_err, resp_ptr, resp_len) catch |err|
        return step_slot.setFailure(identity_json, @errorName(err), "invalid tool-tree host event", .unknown);
    const ctx = j.parse(a, ctx_source) catch |err|
        return step_slot.setFailure(identity_json, @errorName(err), "invalid tool-tree context", .unknown);
    const instance = runtime() catch |err|
        return step_slot.setFailure(identity_json, @errorName(err), "MCP runtime init failed", .unknown);
    const step = instance.treeResume(a, ev, identity_json, ctx) catch |err|
        return step_slot.setFailure(identity_json, @errorName(err), "MCP tool-tree resume failed", .unknown);
    return step_slot.setStep(step) catch |err|
        step_slot.setFailure(identity_json, @errorName(err), "MCP step encoding failed", .unknown);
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
    const a = arena.allocator();
    const ctx_source = ctx_ptr[0..ctx_len];
    const identity_json = tt.extractIdentityJson(a, ctx_source) catch
        return step_slot.setFailure("{}", "missing_identity", "missing tool_invocation", .not_dispatched);
    const exec = tt.decodeExecution(a, allocator, at_ptr, at_len, args_ptr, args_len) catch |err|
        return step_slot.setFailure(identity_json, @errorName(err), "invalid tool-tree execution", .not_dispatched);
    const ctx = j.parse(a, ctx_source) catch |err|
        return step_slot.setFailure(identity_json, @errorName(err), "invalid tool-tree context", .not_dispatched);
    const instance = runtime() catch |err|
        return step_slot.setFailure(identity_json, @errorName(err), "MCP runtime init failed", .not_dispatched);
    const step = instance.treeExecute(a, exec, identity_json, ctx) catch |err|
        return step_slot.setFailure(identity_json, @errorName(err), "MCP tool-tree execute failed", .not_dispatched);
    return step_slot.setStep(step) catch |err|
        step_slot.setFailure(identity_json, @errorName(err), "MCP step encoding failed", .not_dispatched);
}
export fn @"cabi_post_microcrab:client-plugin/tool-tree@0.4.1#execute"(_: *const tt.AbiStep) void {
    step_slot.release();
}

export fn @"microcrab:client-plugin/tool-tree@0.4.1#cancel"(
    ctx_ptr: [*]const u8,
    ctx_len: usize,
) *const tt.AbiOptionString {
    defer allocator.free(ctx_ptr[0..ctx_len]);
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ctx = j.parse(a, ctx_ptr[0..ctx_len]) catch return cancel_slot.setNone();
    const instance = runtime() catch return cancel_slot.setNone();
    const patch = instance.treeCancel(a, ctx) catch return cancel_slot.setNone();
    if (patch) |p| return cancel_slot.setOwned(p) catch cancel_slot.setNone();
    return cancel_slot.setNone();
}
export fn @"cabi_post_microcrab:client-plugin/tool-tree@0.4.1#cancel"(_: *const tt.AbiOptionString) void {
    cancel_slot.release();
}
