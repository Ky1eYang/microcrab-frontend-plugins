//! Canonical wasm32 ABI reallocation and wire structs for client-plugin guests.
const std = @import("std");
const types = @import("types.zig");

pub const allocator = std.heap.wasm_allocator;

pub fn reallocWith(
    backing: std.mem.Allocator,
    old_ptr: ?*anyopaque,
    old_size: usize,
    alignment: usize,
    new_size: usize,
) ?*anyopaque {
    const actual_alignment = @max(1, alignment);
    const log: u8 = @intCast(std.math.log2(actual_alignment));
    if (new_size == 0) {
        if (old_ptr) |ptr| {
            if (old_size > 0) backing.rawFree(@as([*]u8, @ptrCast(ptr))[0..old_size], log, @returnAddress());
        }
        return @ptrFromInt(actual_alignment);
    }

    const new_mem = backing.rawAlloc(new_size, log, @returnAddress()) orelse return null;

    if (old_ptr) |ptr| {
        if (old_size > 0) {
            const input = @as([*]u8, @ptrCast(ptr))[0..old_size];
            const copy_len = @min(old_size, new_size);
            @memcpy(new_mem[0..copy_len], input[0..copy_len]);
            backing.rawFree(input, log, @returnAddress());
        }
    }

    return new_mem;
}

/// Export canonical `cabi_realloc` backed by `shared.abi.allocator`.
/// Plugins with a custom budgeted allocator should export their own thin wrapper
/// calling `shared.abi.reallocWith`.
pub fn exportDefaultRealloc() void {
    const Holder = struct {
        fn realloc(old_ptr: ?*anyopaque, old_size: usize, alignment: usize, new_size: usize) callconv(.C) ?*anyopaque {
            return reallocWith(allocator, old_ptr, old_size, alignment, new_size);
        }
    };
    @export(Holder.realloc, .{ .name = "cabi_realloc" });
}

pub const AbiString = extern struct {
    ptr: u32 = 0,
    len: u32 = 0,
};

pub const AbiManifest = extern struct {
    id: AbiString,
    name: AbiString,
    version: AbiString,
    has_description: u32,
    description: AbiString,
    targets: AbiString,
    has_origins: u32,
    origins_ptr: u32,
    origins_len: u32,
};

pub const AbiViewOutput = extern struct {
    schema_version: u32 = 1,
    mode: u32 = 0,
    content: AbiString = .{},
    has_vars: u32 = 0,
    vars: AbiString = .{},
    rerender: u32 = 0,
    has_error: u32 = 0,
    diagnostic: AbiString = .{},
};

comptime {
    std.debug.assert(@sizeOf(AbiString) == 8);
    std.debug.assert(@sizeOf(AbiManifest) == 56);
    std.debug.assert(@sizeOf(AbiViewOutput) == 44);
}

pub fn str(slice: []const u8) AbiString {
    if (slice.len == 0) return .{ .ptr = 0, .len = 0 };
    return .{ .ptr = @intCast(@intFromPtr(slice.ptr)), .len = @intCast(slice.len) };
}

pub fn manifestInit(
    id: []const u8,
    name: []const u8,
    version: []const u8,
    description: ?[]const u8,
    targets: []const u8,
    origins: []const AbiString,
) AbiManifest {
    return .{
        .id = str(id),
        .name = str(name),
        .version = str(version),
        .has_description = if (description != null) 1 else 0,
        .description = if (description) |d| str(d) else .{},
        .targets = str(targets),
        .has_origins = if (origins.len > 0) 1 else 0,
        .origins_ptr = if (origins.len > 0) @intCast(@intFromPtr(origins.ptr)) else 0,
        .origins_len = @intCast(origins.len),
    };
}

pub fn viewOutput(
    mode: types.RenderMode,
    content: []const u8,
    vars: ?[]const u8,
    err_msg: ?[]const u8,
) AbiViewOutput {
    return .{
        .schema_version = 1,
        .mode = @intFromEnum(mode),
        .content = str(content),
        .has_vars = if (vars != null) 1 else 0,
        .vars = if (vars) |v| str(v) else .{},
        .rerender = 0,
        .has_error = if (err_msg != null) 1 else 0,
        .diagnostic = if (err_msg) |m| str(m) else .{},
    };
}

pub fn OwnedStringSlot(comptime backing: std.mem.Allocator) type {
    return struct {
        buf: AbiString = .{},
        owned: ?[]const u8 = null,

        pub fn release(self: *@This()) void {
            if (self.owned) |bytes| backing.free(bytes);
            self.owned = null;
        }

        pub fn setStatic(self: *@This(), value: []const u8) *const AbiString {
            self.buf = str(value);
            return &self.buf;
        }

        pub fn setOwned(self: *@This(), value: []const u8) *const AbiString {
            self.release();
            self.owned = value;
            self.buf = str(value);
            return &self.buf;
        }
    };
}

pub fn OwnedViewSlot(comptime backing: std.mem.Allocator) type {
    return struct {
        buf: AbiViewOutput = .{},
        owned_content: ?[]const u8 = null,
        owned_vars: ?[]const u8 = null,

        pub fn release(self: *@This()) void {
            if (self.owned_content) |bytes| backing.free(bytes);
            if (self.owned_vars) |bytes| backing.free(bytes);
            self.owned_content = null;
            self.owned_vars = null;
        }

        pub fn set(
            self: *@This(),
            mode: types.RenderMode,
            content: []const u8,
            vars: ?[]const u8,
            err_msg: ?[]const u8,
        ) *const AbiViewOutput {
            self.buf = viewOutput(mode, content, vars, err_msg);
            return &self.buf;
        }

        pub fn setOwned(
            self: *@This(),
            mode: types.RenderMode,
            content: []const u8,
            vars: ?[]const u8,
        ) *const AbiViewOutput {
            self.release();
            self.owned_content = content;
            self.owned_vars = vars;
            self.buf = viewOutput(mode, content, vars, null);
            return &self.buf;
        }
    };
}

test "client-plugin canonical ABI wire structs preserve sizes and view encoding" {
    const out = viewOutput(.webview_html, "<html>", "{\"x\":1}", null);
    try std.testing.expectEqual(@as(u32, 1), out.schema_version);
    try std.testing.expectEqual(@as(u32, 1), out.mode);
    try std.testing.expectEqual(@as(u32, 1), out.has_vars);
    try std.testing.expectEqual(@as(u32, 0), out.has_error);
}
