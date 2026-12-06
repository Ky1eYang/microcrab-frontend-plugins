const std = @import("std");
const shared = @import("shared");
const j = shared.json.Scoped(true, 768 * 1024);
const Engine = @import("runtime.zig").Runtime(shared.host);
const assets = @import("ui_assets");
var quota = shared.memory.Budget(2 * 1024 * 1024, true){ .parent = std.heap.wasm_allocator };
const allocator = quota.allocator();

export fn cabi_realloc(old: ?*anyopaque, size: usize, alignment: usize, new_size: usize) callconv(.C) ?*anyopaque {
    return shared.abi.reallocWith(allocator, old, size, alignment, new_size);
}

var engine: ?Engine = null;
fn runtime() !*Engine {
    if (engine == null) engine = try Engine.init(allocator);
    return &engine.?;
}

const targets = [_]u8{ 0, 3, 4 };
const origin_urls = [_][]const u8{
    "https://translate.googleapis.com",
    "https://api.mymemory.translated.net",
};
var origins_buf: [origin_urls.len]shared.abi.AbiString = undefined;
var manifest_buffer: shared.abi.AbiManifest = undefined;
export fn manifest() *const shared.abi.AbiManifest {
    for (origin_urls, 0..) |u, idx| origins_buf[idx] = shared.abi.str(u);
    manifest_buffer = shared.abi.manifestInit(
        "microcrab.output-translator",
        "Output Translator",
        "0.4.0",
        "Translate settled assistant text with host-owned endpoint credentials",
        &targets,
        &origins_buf,
    );
    return &manifest_buffer;
}
export fn cabi_post_manifest(_: *const shared.abi.AbiManifest) void {}

var string_slot = shared.abi.OwnedStringSlot(allocator){};
var view_slot = shared.abi.OwnedViewSlot(allocator){};

fn failure(err: anyerror) *const shared.abi.AbiString {
    return string_slot.setOwned(std.fmt.allocPrint(allocator, "{{\"schema_version\":1,\"error\":\"{s}\"}}", .{@errorName(err)}) catch @trap());
}

fn execute(kind: enum { init, action, phase }, name: []const u8, payload: []const u8, ctx_source: []const u8) !*const shared.abi.AbiString {
    // This plugin decorates settled history; submitting input does not advance
    // translation work or republish cached block decorations.
    if (kind == .phase and std.mem.eql(u8, name, "before-submit"))
        return string_slot.setOwned(try allocator.dupe(u8, "{\"schema_version\":1}"));
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ctx = try j.parse(a, ctx_source);
    const value = if (payload.len > 0) try j.parse(a, payload) else .null;
    defer if (kind == .action) {
        if (j.text(j.get(value, "authorization"))) |secret| std.crypto.utils.secureZero(u8, @constCast(secret));
    };
    const e = try runtime();
    switch (kind) {
        .init => try e.initialize(a, ctx),
        .action => e.action(a, name, value, ctx) catch |err| {
            e.status = @errorName(err);
            if (std.mem.eql(u8, name, "settings.save")) {
                if (j.text(j.get(value, "operation_id"))) |operation| try e.rejectSave(operation);
            }
        },
        .phase => try e.phase(a, name, value, ctx),
    }
    const output = try j.stringify(allocator, try e.result(a, ctx, assets.block_html, true));
    e.published();
    return string_slot.setOwned(output);
}

export fn init(p: [*]const u8, n: usize) *const shared.abi.AbiString {
    defer allocator.free(p[0..n]);
    return execute(.init, "", "", p[0..n]) catch |err| failure(err);
}
export fn cabi_post_init(_: *const shared.abi.AbiString) void {
    string_slot.release();
}

export fn @"on-action"(np: [*]const u8, n: usize, pp: [*]const u8, p: usize, vp: [*]const u8, v: usize, cp: [*]const u8, c: usize) *const shared.abi.AbiString {
    defer allocator.free(np[0..n]);
    defer allocator.free(pp[0..p]);
    defer allocator.free(vp[0..v]);
    defer allocator.free(cp[0..c]);
    defer std.crypto.utils.secureZero(u8, @constCast(pp[0..p]));
    return execute(.action, np[0..n], pp[0..p], cp[0..c]) catch |err| failure(err);
}
export fn @"cabi_post_on-action"(_: *const shared.abi.AbiString) void {
    string_slot.release();
}

export fn @"on-phase"(np: [*]const u8, n: usize, pp: [*]const u8, p: usize, vp: [*]const u8, v: usize, cp: [*]const u8, c: usize) *const shared.abi.AbiString {
    defer allocator.free(np[0..n]);
    defer allocator.free(pp[0..p]);
    defer allocator.free(vp[0..v]);
    defer allocator.free(cp[0..c]);
    return execute(.phase, np[0..n], pp[0..p], cp[0..c]) catch |err| failure(err);
}
export fn @"cabi_post_on-phase"(_: *const shared.abi.AbiString) void {
    string_slot.release();
}

fn render(target: u32, source: []const u8) !*const shared.abi.AbiViewOutput {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ctx = try j.parse(a, source);
    const e = try runtime();
    try e.context(ctx);
    const result = try e.result(a, ctx, assets.block_html, false);
    var ref: []const u8 = if (target == 4) "{\"$ref\":\"settings\"}" else "{\"$ref\":\"sidebar\"}";
    if (target == 3) {
        const id = j.text(j.get(j.get(ctx, "surface"), "block_id")) orelse return view_slot.set(.native_json, "null", null, null);
        var found = false;
        for (e.entries.items, 0..) |entry, i| {
            if (std.mem.eql(u8, entry.id, id) and std.mem.eql(u8, entry.role, "user")) {
                ref = try std.fmt.allocPrint(a, "{{\"$ref\":\"user_blocks.{d}\"}}", .{i});
                found = true;
                break;
            }
        }
        if (!found) return view_slot.set(.native_json, "null", null, null);
    }
    const patch = try j.stringify(allocator, j.get(result, "vars_patch"));
    errdefer allocator.free(patch);
    const envelope = try shared.json.createEnvelope(allocator, if (target == 4) assets.settings_html else if (target == 3) assets.block_html else assets.sidebar_html, ref);
    return view_slot.setOwned(.webview_html, envelope, patch);
}

export fn @"render-view"(target: u32, vp: [*]const u8, v: usize, cp: [*]const u8, c: usize) *const shared.abi.AbiViewOutput {
    defer allocator.free(vp[0..v]);
    defer allocator.free(cp[0..c]);
    if (target != 0 and target != 3 and target != 4) return view_slot.set(.native_json, "null", null, null);
    return render(target, cp[0..c]) catch |err| view_slot.set(.native_json, "null", null, @errorName(err));
}
export fn @"cabi_post_render-view"(_: *const shared.abi.AbiViewOutput) void {
    view_slot.release();
}
