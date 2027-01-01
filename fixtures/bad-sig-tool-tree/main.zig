//! Test-only malformed-signature `tool-tree@0.4.1` Component.
//! Exports `microcrab:client-plugin/tool-tree@0.4.1` with incompatible types
//! so Web `inspectComponent` MUST reject it before instantiation.
const std = @import("std");
const shared = @import("shared");
const allocator = shared.abi.allocator;

comptime {
    shared.abi.exportDefaultRealloc();
}

const targets = [_]u8{0};
var manifest_buf: shared.abi.AbiManifest = undefined;
var string_slot = shared.abi.OwnedStringSlot(allocator){};
var view_slot = shared.abi.OwnedViewSlot(allocator){};
var cancel_slot = shared.tool_tree.OwnedOptionStringSlot(allocator){};

export fn manifest() *const shared.abi.AbiManifest {
    manifest_buf = shared.abi.manifestInit("microcrab.test-bad-sig", "Bad sig fixture", "0.1.0", "Malformed tool-tree signature.", &targets, &.{});
    return &manifest_buf;
}
export fn cabi_post_manifest(_: *const shared.abi.AbiManifest) void {}

export fn init(ctx_ptr: [*]const u8, ctx_len: usize) *const shared.abi.AbiString {
    defer allocator.free(ctx_ptr[0..ctx_len]);
    return string_slot.setStatic("{\"schema_version\":1}");
}
export fn cabi_post_init(_: *const shared.abi.AbiString) void {
    string_slot.release();
}

export fn @"render-view"(target: u32, vars_ptr: [*]const u8, vars_len: usize, ctx_ptr: [*]const u8, ctx_len: usize) *const shared.abi.AbiViewOutput {
    _ = target;
    defer allocator.free(vars_ptr[0..vars_len]);
    defer allocator.free(ctx_ptr[0..ctx_len]);
    return view_slot.set(.native_json, "null", null, null);
}
export fn @"cabi_post_render-view"(_: *const shared.abi.AbiViewOutput) void {
    view_slot.release();
}

export fn @"on-action"(a_ptr: [*]const u8, a_len: usize, p_ptr: [*]const u8, p_len: usize, v_ptr: [*]const u8, v_len: usize, c_ptr: [*]const u8, c_len: usize) *const shared.abi.AbiString {
    defer allocator.free(a_ptr[0..a_len]);
    defer allocator.free(p_ptr[0..p_len]);
    defer allocator.free(v_ptr[0..v_len]);
    defer allocator.free(c_ptr[0..c_len]);
    return string_slot.setStatic("{\"schema_version\":1}");
}
export fn @"cabi_post_on-action"(_: *const shared.abi.AbiString) void {
    string_slot.release();
}

export fn @"on-phase"(a_ptr: [*]const u8, a_len: usize, p_ptr: [*]const u8, p_len: usize, v_ptr: [*]const u8, v_len: usize, c_ptr: [*]const u8, c_len: usize) *const shared.abi.AbiString {
    defer allocator.free(a_ptr[0..a_len]);
    defer allocator.free(p_ptr[0..p_len]);
    defer allocator.free(v_ptr[0..v_len]);
    defer allocator.free(c_ptr[0..c_len]);
    return string_slot.setStatic("{\"schema_version\":1}");
}
export fn @"cabi_post_on-phase"(_: *const shared.abi.AbiString) void {
    string_slot.release();
}

export fn @"microcrab:client-plugin/tool-tree@0.4.1#start"(op_ptr: [*]const u8, op_len: usize, ctx_ptr: [*]const u8, ctx_len: usize) *const shared.abi.AbiString {
    defer allocator.free(op_ptr[0..op_len]);
    defer allocator.free(ctx_ptr[0..ctx_len]);
    return string_slot.setStatic("{}");
}
export fn @"cabi_post_microcrab:client-plugin/tool-tree@0.4.1#start"(_: *const shared.abi.AbiString) void {
    string_slot.release();
}

export fn @"microcrab:client-plugin/tool-tree@0.4.1#resume"(ev_ptr: [*]const u8, ev_len: usize, ctx_ptr: [*]const u8, ctx_len: usize) *const shared.abi.AbiString {
    defer allocator.free(ev_ptr[0..ev_len]);
    defer allocator.free(ctx_ptr[0..ctx_len]);
    return string_slot.setStatic("{}");
}
export fn @"cabi_post_microcrab:client-plugin/tool-tree@0.4.1#resume"(_: *const shared.abi.AbiString) void {
    string_slot.release();
}

export fn @"microcrab:client-plugin/tool-tree@0.4.1#execute"(op_ptr: [*]const u8, op_len: usize, ctx_ptr: [*]const u8, ctx_len: usize) *const shared.abi.AbiString {
    defer allocator.free(op_ptr[0..op_len]);
    defer allocator.free(ctx_ptr[0..ctx_len]);
    return string_slot.setStatic("{}");
}
export fn @"cabi_post_microcrab:client-plugin/tool-tree@0.4.1#execute"(_: *const shared.abi.AbiString) void {
    string_slot.release();
}

export fn @"microcrab:client-plugin/tool-tree@0.4.1#cancel"(ctx_ptr: [*]const u8, ctx_len: usize) *const shared.tool_tree.AbiOptionString {
    defer allocator.free(ctx_ptr[0..ctx_len]);
    return cancel_slot.setNone();
}
export fn @"cabi_post_microcrab:client-plugin/tool-tree@0.4.1#cancel"(_: *const shared.tool_tree.AbiOptionString) void {
    cancel_slot.release();
}
