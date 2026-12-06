//! Shared wiping and bounded-quota allocators for MicroCrab client-plugin guests.
const std = @import("std");

/// Arena backing storage used for sensitive actions is wiped even when parsing
/// fails before a credential field can be identified.
pub const WipingAllocator = struct {
    parent: std.mem.Allocator,

    pub fn allocator(self: *WipingAllocator) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .free = free } };
    }

    fn alloc(pointer: *anyopaque, length: usize, alignment: u8, ret: usize) ?[*]u8 {
        const self: *WipingAllocator = @ptrCast(@alignCast(pointer));
        return self.parent.rawAlloc(length, alignment, ret);
    }

    fn resize(pointer: *anyopaque, bytes: []u8, alignment: u8, length: usize, ret: usize) bool {
        const self: *WipingAllocator = @ptrCast(@alignCast(pointer));
        // Declining shrink forces the arena to release through wiping free().
        if (length < bytes.len) return false;
        return self.parent.rawResize(bytes, alignment, length, ret);
    }

    fn free(pointer: *anyopaque, bytes: []u8, alignment: u8, ret: usize) void {
        const self: *WipingAllocator = @ptrCast(@alignCast(pointer));
        std.crypto.utils.secureZero(u8, bytes);
        self.parent.rawFree(bytes, alignment, ret);
    }
};

/// Canonical ABI inputs, parsing arenas, and output buffers share one live cap.
pub fn Budget(comptime max_bytes: usize, comptime allow_resize: bool) type {
    return struct {
        pub const limit = max_bytes;
        const Self = @This();

        parent: std.mem.Allocator,
        used: usize = 0,

        pub fn allocator(self: *Self) std.mem.Allocator {
            return .{ .ptr = self, .vtable = &vtable };
        }

        const vtable = std.mem.Allocator.VTable{ .alloc = alloc, .resize = resize, .free = free };

        fn alloc(ctx: *anyopaque, len: usize, alignment: u8, ret: usize) ?[*]u8 {
            const self: *Self = @ptrCast(@alignCast(ctx));
            std.debug.assert(self.used <= limit);
            if (len > limit - self.used) return null;
            const ptr = self.parent.rawAlloc(len, alignment, ret) orelse return null;
            self.used += len;
            return ptr;
        }

        fn resize(ctx: *anyopaque, buf: []u8, alignment: u8, len: usize, ret: usize) bool {
            if (!allow_resize) return buf.len == len;
            const self: *Self = @ptrCast(@alignCast(ctx));
            if (len > buf.len and len - buf.len > limit - self.used) return false;
            if (!self.parent.rawResize(buf, alignment, len, ret)) return false;
            self.used = self.used - buf.len + len;
            return true;
        }

        fn free(ctx: *anyopaque, buf: []u8, alignment: u8, ret: usize) void {
            const self: *Self = @ptrCast(@alignCast(ctx));
            std.debug.assert(buf.len <= self.used);
            std.crypto.utils.secureZero(u8, buf);
            self.parent.rawFree(buf, alignment, ret);
            self.used -= buf.len;
        }
    };
}

test "WipingAllocator zeroes released partial credential buffers" {
    const Tracking = struct {
        zeroed: bool = false,
        fn alloc(_: *anyopaque, length: usize, alignment: u8, ret: usize) ?[*]u8 {
            return std.testing.allocator.rawAlloc(length, alignment, ret);
        }
        fn resize(_: *anyopaque, bytes: []u8, alignment: u8, length: usize, ret: usize) bool {
            return std.testing.allocator.rawResize(bytes, alignment, length, ret);
        }
        fn free(pointer: *anyopaque, bytes: []u8, alignment: u8, ret: usize) void {
            const self: *@This() = @ptrCast(@alignCast(pointer));
            self.zeroed = for (bytes) |byte| {
                if (byte != 0) break false;
            } else true;
            std.testing.allocator.rawFree(bytes, alignment, ret);
        }
    };
    var tracking: Tracking = .{};
    var wiping = WipingAllocator{ .parent = .{ .ptr = &tracking, .vtable = &.{ .alloc = Tracking.alloc, .resize = Tracking.resize, .free = Tracking.free } } };
    var arena = std.heap.ArenaAllocator.init(wiping.allocator());
    const buf = try arena.allocator().dupe(u8, "{\"authorization\":\"transient-secret\"}");
    _ = buf;
    arena.deinit();
    try std.testing.expect(tracking.zeroed);
}

test "Budget enforces live cap and accounts for resize and wiping free" {
    var resizable = Budget(4096, true){ .parent = std.testing.allocator };
    const a = resizable.allocator();
    const p = try a.alloc(u8, 4096);
    try std.testing.expectError(error.OutOfMemory, a.alloc(u8, 1));
    a.free(p);
    try std.testing.expectEqual(@as(usize, 0), resizable.used);

    var fixed = Budget(4096, false){ .parent = std.testing.allocator };
    const b = fixed.allocator();
    const q = try b.alloc(u8, 128);
    try std.testing.expect(!b.resize(q, 256));
    b.free(q);
    try std.testing.expectEqual(@as(usize, 0), fixed.used);
}
