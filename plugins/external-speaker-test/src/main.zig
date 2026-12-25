const std = @import("std");
const shared = @import("shared");
const assets = @import("ui_assets");
const contract = @import("runtime.zig");

var budget = shared.memory.Budget(16 * 1024 * 1024, false){ .parent = std.heap.wasm_allocator };
const allocator = budget.allocator();
const Host = struct {
    pub fn read(key: []const u8) ?[]const u8 {
        return shared.host.storage.read(key);
    }
    pub fn persist(key: []const u8, value: []const u8) ?u32 {
        return requestId(shared.host.storage.write(key, value));
    }
    pub fn net(wire: []const u8) ?u32 {
        return requestId(shared.host.net.send("http", wire));
    }
    pub fn resources(kind: []const u8, wire: []const u8) ?u32 {
        return requestId(shared.host.resources.send(kind, wire));
    }
    fn requestId(result: shared.host.ResultU32) ?u32 {
        return switch (result) {
            .ok => |id| id,
            .err => |diagnostic| blk: {
                allocator.free(diagnostic);
                break :blk null;
            },
        };
    }
};
var runtime = contract.Runtime(Host){ .allocator = allocator };

export fn cabi_realloc(old: ?*anyopaque, size: usize, alignment: usize, new_size: usize) callconv(.C) ?*anyopaque {
    return shared.abi.reallocWith(allocator, old, size, alignment, new_size);
}

const targets = [_]u8{ 0, 1 };
var plugin_manifest: shared.abi.AbiManifest = undefined;
export fn manifest() *const shared.abi.AbiManifest {
    plugin_manifest = shared.abi.manifestInit(
        "microcrab.external-speaker-test",
        "External Speaker Test",
        "0.6.20",
        "Test A2A messages and replies with authorized Sessions. Requires External Messaging to be explicitly enabled for the destination Project. Not for production.",
        &targets,
        &.{},
    );
    return &plugin_manifest;
}
export fn cabi_post_manifest(_: *const shared.abi.AbiManifest) void {}

var string_slot = shared.abi.OwnedStringSlot(allocator){};
var view_slot = shared.abi.OwnedViewSlot(allocator){};

export fn init(ctx: [*]const u8, n: usize) *const shared.abi.AbiString {
    defer allocator.free(ctx[0..n]);
    return string_slot.setStatic(contract.unchanged);
}
export fn cabi_post_init(_: *const shared.abi.AbiString) void {}

export fn @"on-action"(np: [*]const u8, n: usize, pp: [*]const u8, p: usize, vp: [*]const u8, v: usize, cp: [*]const u8, c: usize) *const shared.abi.AbiString {
    defer allocator.free(np[0..n]);
    defer allocator.free(pp[0..p]); // Budget wipes canonical input, including rejected payloads.
    defer allocator.free(vp[0..v]);
    defer allocator.free(cp[0..c]);
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit(); // All decoded copies, including incomplete/invalid JSON, are wiped.
    const a = arena.allocator();
    const ctx = contract.parse(a, cp[0..c], contract.max_context) catch return string_slot.setStatic(contract.unchanged);
    const payload = contract.parse(a, pp[0..p], contract.max_action) catch return failedAction();
    const changed = runtime.action(a, np[0..n], payload, ctx) catch return failedAction();
    if (!changed or !runtime.actionNeedsProjection(np[0..n], ctx)) return string_slot.setStatic(contract.unchanged);
    return publish(a, ctx) catch failedAction();
}
fn failedAction() *const shared.abi.AbiString {
    return string_slot.setStatic("{\"schema_version\":1,\"error\":\"External Speaker action could not be processed\"}");
}
export fn @"cabi_post_on-action"(_: *const shared.abi.AbiString) void {
    string_slot.release();
}

export fn @"on-phase"(np: [*]const u8, n: usize, pp: [*]const u8, p: usize, vp: [*]const u8, v: usize, cp: [*]const u8, c: usize) *const shared.abi.AbiString {
    defer allocator.free(np[0..n]);
    defer allocator.free(pp[0..p]);
    defer allocator.free(vp[0..v]);
    defer allocator.free(cp[0..c]);
    if (!std.mem.eql(u8, np[0..n], "event-result")) return string_slot.setStatic(contract.unchanged);
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ctx = contract.parse(a, cp[0..c], contract.max_context) catch return string_slot.setStatic(contract.unchanged);
    const payload = contract.parse(a, pp[0..p], contract.max_completion) catch .null;
    const changed = if (payload == .null) runtime.unreadableCompletion(ctx) else runtime.complete(a, payload, ctx);
    if (!changed) return string_slot.setStatic(contract.unchanged);
    return publish(a, ctx) catch failedAction();
}
export fn @"cabi_post_on-phase"(_: *const shared.abi.AbiString) void {
    string_slot.release();
}

export fn @"render-view"(target: u32, vp: [*]const u8, v: usize, cp: [*]const u8, c: usize) *const shared.abi.AbiViewOutput {
    defer allocator.free(vp[0..v]);
    defer allocator.free(cp[0..c]);
    view_slot.release();
    if (target != 0 and target != 1) return view_slot.set(.native_json, "null", null, null);
    return render(cp[0..c]) catch view_slot.set(.native_json, "null", null, "External Speaker view is unavailable");
}

// A burst of SSE frames updates the mounted document without a structural
// rerender. Each target sees only its own scope-checked projection.
fn encodePatch(comptime result: bool, patch: anytype) ![]const u8 {
    if (result) return std.json.stringifyAlloc(allocator, .{ .schema_version = 1, .vars_patch = patch }, .{});
    return std.json.stringifyAlloc(allocator, patch, .{});
}
fn patchFor(comptime result: bool, a: std.mem.Allocator, ctx: std.json.Value) ![]const u8 {
    const projection = try runtime.projection(a, ctx);
    return switch (contract.surface(ctx) orelse return error.InvalidSurface) {
        .sidebar => encodePatch(result, .{ .sidebar = projection }),
        .@"expanded-page" => encodePatch(result, .{ .expanded = projection }),
    };
}
fn publish(a: std.mem.Allocator, ctx: std.json.Value) !*const shared.abi.AbiString {
    return string_slot.setOwned(try patchFor(true, a, ctx));
}
fn render(source: []const u8) !*const shared.abi.AbiViewOutput {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ctx = try contract.parse(a, source, contract.max_context);
    const ref = switch (contract.surface(ctx) orelse return error.InvalidSurface) {
        .sidebar => "{\"$ref\":\"sidebar\"}",
        .@"expanded-page" => "{\"$ref\":\"expanded\"}",
    };
    const patch = try patchFor(false, a, ctx);
    errdefer allocator.free(patch);
    const envelope = try shared.json.createEnvelope(allocator, assets.panel_html, ref);
    return view_slot.setOwned(.webview_html, envelope, patch);
}
export fn @"cabi_post_render-view"(_: *const shared.abi.AbiViewOutput) void {
    view_slot.release();
}
