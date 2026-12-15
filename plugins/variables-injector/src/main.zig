const std = @import("std");
const shared = @import("shared");
const StateManager = @import("state.zig").StateManager;
const allocator = shared.abi.allocator;
const embedded_html = @import("ui_assets").html;

comptime {
    shared.abi.exportDefaultRealloc();
}

// Canonical ABI enum list elements occupy one byte (five cases). Flattened
// function parameters still use i32. Do not store this list as u32 elements.
const TARGETS = [_]u8{ 0, 1 };
const MANIFEST_ID = "microcrab.variables-injector";
const MANIFEST_NAME = "Variables Injector";
const MANIFEST_VERSION = "0.4.0";
const MANIFEST_DESC = "Create, edit and delete ordinary client-owned variables";

var manifest_buf: shared.abi.AbiManifest = undefined;
export fn manifest() *const shared.abi.AbiManifest {
    manifest_buf = shared.abi.manifestInit(MANIFEST_ID, MANIFEST_NAME, MANIFEST_VERSION, MANIFEST_DESC, &TARGETS, &.{});
    return &manifest_buf;
}
export fn cabi_post_manifest(_: *const shared.abi.AbiManifest) void {}

var string_slot = shared.abi.OwnedStringSlot(allocator){};
var view_slot = shared.abi.OwnedViewSlot(allocator){};

fn pluginResult(patch: []const u8) *const shared.abi.AbiString {
    // The static empty object is an ignored event, so leave prior state intact.
    const result = if (patch.len > 2)
        std.fmt.allocPrint(allocator, "{{\"schema_version\":1,\"vars_patch\":{{\"state\":{s}}},\"rerender\":false}}", .{patch}) catch @trap()
    else
        allocator.dupe(u8, "{\"schema_version\":1,\"vars_patch\":{},\"rerender\":false}") catch @trap();
    return string_slot.setOwned(result);
}

fn failure(err: anyerror) *const shared.abi.AbiString {
    const patch = std.fmt.allocPrint(allocator, "{{\"error\":\"{s}\"}}", .{@errorName(err)}) catch @trap();
    defer allocator.free(patch);
    return pluginResult(patch);
}

export fn init(ctx_ptr: [*]const u8, ctx_len: usize) *const shared.abi.AbiString {
    defer allocator.free(ctx_ptr[0..ctx_len]);
    StateManager.initFromContext(ctx_ptr[0..ctx_len]) catch |err| return failure(err);
    const state = StateManager.buildViewStateJson(allocator) catch |err| return failure(err);
    defer allocator.free(state);
    return pluginResult(state);
}
export fn cabi_post_init(_: *const shared.abi.AbiString) void {
    string_slot.release();
}

fn viewFailure(err: anyerror) *const shared.abi.AbiViewOutput {
    return view_slot.set(.native_json, "null", null, @errorName(err));
}

fn informationalView(ctx: []const u8) !*const shared.abi.AbiViewOutput {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, ctx, .{});
    defer parsed.deinit();
    const locale = if (parsed.value == .object) parsed.value.object.get("locale") else null;
    const english = if (locale) |v| v == .string and std.mem.startsWith(u8, v.string, "en") else false;
    const message = if (english) "Select a conversation to inspect its session state." else "请选择一个会话以查看其状态。";
    const html = try std.fmt.allocPrint(allocator, "<p role=\"status\" style=\"font:14px var(--microcrab-font-sans);line-height:1.6;margin:20px;color:inherit\">{s}</p>", .{message});
    defer allocator.free(html);
    const envelope = try shared.json.createEnvelope(allocator, html, "{}");
    return view_slot.setOwned(.webview_html, envelope, null);
}

export fn @"render-view"(target: u32, vars_ptr: [*]const u8, vars_len: usize, ctx_ptr: [*]const u8, ctx_len: usize) *const shared.abi.AbiViewOutput {
    defer allocator.free(vars_ptr[0..vars_len]);
    defer allocator.free(ctx_ptr[0..ctx_len]);
    // Reject undeclared targets before any context or State effects.
    if (target != 0 and target != 1) return view_slot.set(.native_json, "null", null, null);
    const ctx = ctx_ptr[0..ctx_len];
    StateManager.updateContext(ctx) catch |err| return viewFailure(err);
    if (!StateManager.hasSession()) return informationalView(ctx) catch |err| viewFailure(err);
    StateManager.ensureInspection() catch |err| return viewFailure(err);
    const state = StateManager.buildViewStateJson(allocator) catch |err| return viewFailure(err);
    defer allocator.free(state);
    // The document has a stable surface identity even though its view state is shared.
    const html = std.fmt.allocPrint(allocator, "<span hidden id=injector-mount data-generation={d}></span>{s}", .{ StateManager.surfaceGeneration(), embedded_html }) catch |err| return viewFailure(err);
    defer allocator.free(html);
    const patch = std.fmt.allocPrint(allocator, "{{\"state\":{s}}}", .{state}) catch |err| return viewFailure(err);
    const envelope = shared.json.createEnvelope(allocator, html, "{\"$ref\":\"state\"}") catch |err| {
        allocator.free(patch);
        return viewFailure(err);
    };
    return view_slot.setOwned(.webview_html, envelope, patch);
}
export fn @"cabi_post_render-view"(_: *const shared.abi.AbiViewOutput) void {
    view_slot.release();
}

fn allowsActions(ctx: []const u8) !bool {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, ctx, .{});
    defer parsed.deinit();
    if (parsed.value != .object) return error.InvalidContext;
    const surface = parsed.value.object.get("surface") orelse return false;
    if (surface != .object) return false;
    const target = surface.object.get("target") orelse return false;
    return target == .string and (std.mem.eql(u8, target.string, "sidebar") or std.mem.eql(u8, target.string, "expanded-page"));
}

export fn @"on-action"(action_ptr: [*]const u8, action_len: usize, payload_ptr: [*]const u8, payload_len: usize, vars_ptr: [*]const u8, vars_len: usize, ctx_ptr: [*]const u8, ctx_len: usize) *const shared.abi.AbiString {
    defer allocator.free(action_ptr[0..action_len]);
    defer allocator.free(payload_ptr[0..payload_len]);
    defer allocator.free(vars_ptr[0..vars_len]);
    defer allocator.free(ctx_ptr[0..ctx_len]);
    const ctx = ctx_ptr[0..ctx_len];
    StateManager.updateContext(ctx) catch |err| return failure(err);
    const allowed = allowsActions(ctx) catch |err| return failure(err);
    if (!allowed or !StateManager.hasSession()) return pluginResult("{}");
    const patch = StateManager.handleAction(action_ptr[0..action_len], payload_ptr[0..payload_len]) catch |err| return failure(err);
    // StateManager returns the static empty object for ignored events; all
    // nonempty projections are owned allocations copied by pluginResult.
    defer if (patch.len > 2) allocator.free(patch);
    return pluginResult(patch);
}
export fn @"cabi_post_on-action"(_: *const shared.abi.AbiString) void {
    string_slot.release();
}

export fn @"on-phase"(phase_ptr: [*]const u8, phase_len: usize, payload_ptr: [*]const u8, payload_len: usize, vars_ptr: [*]const u8, vars_len: usize, ctx_ptr: [*]const u8, ctx_len: usize) *const shared.abi.AbiString {
    defer allocator.free(phase_ptr[0..phase_len]);
    defer allocator.free(payload_ptr[0..payload_len]);
    defer allocator.free(vars_ptr[0..vars_len]);
    defer allocator.free(ctx_ptr[0..ctx_len]);
    StateManager.updateContext(ctx_ptr[0..ctx_len]) catch |err| return failure(err);
    if (!StateManager.hasSession()) return pluginResult("{}");
    const patch = StateManager.handlePhase(phase_ptr[0..phase_len], payload_ptr[0..payload_len]) catch |err| return failure(err);
    // StateManager returns the static empty object for ignored events; all
    // nonempty projections are owned allocations copied by pluginResult.
    defer if (patch.len > 2) allocator.free(patch);
    return pluginResult(patch);
}
export fn @"cabi_post_on-phase"(_: *const shared.abi.AbiString) void {
    string_slot.release();
}
