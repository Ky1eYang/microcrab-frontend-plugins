const std = @import("std");
const shared = @import("shared");
const assets = @import("ui_assets");
const contract = @import("runtime.zig");

var budget = shared.memory.Budget(16 * 1024 * 1024, false){ .parent = std.heap.wasm_allocator };
const allocator = budget.allocator();
const Host = struct {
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
        "0.4.3",
        "Test speaker messages and replies in authorized Session inboxes. Requires External Messaging to be explicitly enabled for the destination Project. Not for production.",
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
    return string_slot.setStatic(if (changed and runtime.actionNeedsRender(np[0..n], ctx)) contract.rerender else contract.unchanged);
}
fn failedAction() *const shared.abi.AbiString {
    return string_slot.setStatic("{\"schema_version\":1,\"error\":\"External Speaker action could not be processed\"}");
}
export fn @"cabi_post_on-action"(_: *const shared.abi.AbiString) void {}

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
    return string_slot.setStatic(if (changed) contract.rerender else contract.unchanged);
}
export fn @"cabi_post_on-phase"(_: *const shared.abi.AbiString) void {}

export fn @"render-view"(target: u32, vp: [*]const u8, v: usize, cp: [*]const u8, c: usize) *const shared.abi.AbiViewOutput {
    defer allocator.free(vp[0..v]);
    defer allocator.free(cp[0..c]);
    view_slot.release();
    if (target != 0 and target != 1) return view_slot.set(.native_json, "null", null, null);
    const envelope = render(cp[0..c]) catch {
        return view_slot.set(.native_json, "null", null, "External Speaker view is unavailable");
    };
    return view_slot.setOwned(.webview_html, envelope, null);
}
fn render(source: []const u8) ![]const u8 {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ctx = try contract.parse(a, source, contract.max_context);
    const projection = try runtime.projection(a, ctx);
    const json = try std.json.stringifyAlloc(a, projection, .{});
    return shared.json.createEnvelope(allocator, assets.panel_html, json);
}
export fn @"cabi_post_render-view"(_: *const shared.abi.AbiViewOutput) void {
    view_slot.release();
}
