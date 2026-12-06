const std = @import("std");
const shared = @import("shared");
const j = @import("json_helpers.zig");
const engine_module = @import("runtime.zig");
const Engine = engine_module.Runtime(shared.host);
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
const description = "Multi-server MCP tools. List or describe tools, then call with pin and arguments. Expired references require describe again; never retry uncertain effects.";
var manifest_buffer: shared.abi.AbiManifest = undefined;
export fn manifest() *const shared.abi.AbiManifest {
    manifest_buffer = shared.abi.manifestInit("microcrab.mcp-bridge", "MCP bridge", engine_module.guest_version, description, &targets, &.{});
    return &manifest_buffer;
}
export fn cabi_post_manifest(_: *const shared.abi.AbiManifest) void {}

var string_slot = shared.abi.OwnedStringSlot(allocator){};
var view_slot = shared.abi.OwnedViewSlot(allocator){};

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
