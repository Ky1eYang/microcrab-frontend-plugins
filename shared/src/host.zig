const std = @import("std");

pub const ResultU32 = union(enum) {
    ok: u32,
    err: []const u8,
};

fn decodeRequestResult(result: *const [12]u8) ResultU32 {
    if (result[0] == 0) return .{ .ok = std.mem.readInt(u32, result[4..8], .little) };
    const pointer = @as([*]const u8, @ptrFromInt(std.mem.readInt(u32, result[4..8], .little)));
    const length = std.mem.readInt(u32, result[8..12], .little);
    return .{ .err = pointer[0..length] };
}

fn sendRequest(
    request_fn: *const fn ([*]const u8, usize, [*]const u8, usize, [*]u8) callconv(.C) void,
    kind: []const u8,
    payload: []const u8,
) ResultU32 {
    var result: [12]u8 = undefined;
    request_fn(kind.ptr, kind.len, payload.ptr, payload.len, &result);
    return decodeRequestResult(&result);
}

pub const v0_4_0 = struct {
    pub const net = struct {
        extern "microcrab:client-plugin/net@0.4.0" fn request(kind_ptr: [*]const u8, kind_len: usize, payload_ptr: [*]const u8, payload_len: usize, ret_ptr: [*]u8) void;
        pub fn send(kind: []const u8, payload: []const u8) ResultU32 {
            return sendRequest(request, kind, payload);
        }
    };

    pub const resources = struct {
        extern "microcrab:client-plugin/resources@0.4.0" fn request(kind_ptr: [*]const u8, kind_len: usize, payload_ptr: [*]const u8, payload_len: usize, ret_ptr: [*]u8) void;
        pub fn send(kind: []const u8, payload: []const u8) ResultU32 {
            return sendRequest(request, kind, payload);
        }
    };

    pub const session_state = struct {
        extern "microcrab:client-plugin/session-state@0.4.0" fn request(kind_ptr: [*]const u8, kind_len: usize, payload_ptr: [*]const u8, payload_len: usize, ret_ptr: [*]u8) void;
        pub fn send(kind: []const u8, payload: []const u8) ResultU32 {
            return sendRequest(request, kind, payload);
        }
    };

    pub const session_state_write = struct {
        extern "microcrab:client-plugin/session-state-write@0.4.0" fn request(kind_ptr: [*]const u8, kind_len: usize, payload_ptr: [*]const u8, payload_len: usize, ret_ptr: [*]u8) void;
        pub fn send(kind: []const u8, payload: []const u8) ResultU32 {
            return sendRequest(request, kind, payload);
        }
    };

    pub const storage = struct {
        extern "microcrab:client-plugin/storage@0.4.0" fn get(p: [*]const u8, n: usize, r: [*]u8) void;
        extern "microcrab:client-plugin/storage@0.4.0" fn set(p: [*]const u8, n: usize, v: [*]const u8, l: usize, r: [*]u8) void;

        pub fn read(key: []const u8) ?[]const u8 {
            var r: [12]u8 = undefined;
            get(key.ptr, key.len, &r);
            if (r[0] == 0) return null;
            const p: [*]const u8 = @ptrFromInt(std.mem.readInt(u32, r[4..8], .little));
            return p[0..std.mem.readInt(u32, r[8..12], .little)];
        }

        pub fn write(key: []const u8, value: []const u8) ResultU32 {
            var r: [12]u8 = undefined;
            set(key.ptr, key.len, value.ptr, value.len, &r);
            return decodeRequestResult(&r);
        }
    };

    pub const conversation = struct {
        extern "microcrab:client-plugin/conversation@0.4.0" fn request(p: [*]const u8, n: usize, v: [*]const u8, l: usize, r: [*]u8) void;
        pub fn send(kind: []const u8, value: []const u8) ResultU32 {
            return sendRequest(request, kind, value);
        }
    };
};

pub const v0_4_1 = struct {
    pub const net = struct {
        extern "microcrab:client-plugin/net@0.4.1" fn request(kind_ptr: [*]const u8, kind_len: usize, payload_ptr: [*]const u8, payload_len: usize, ret_ptr: [*]u8) void;
        pub fn send(kind: []const u8, payload: []const u8) ResultU32 {
            return sendRequest(request, kind, payload);
        }
    };

    pub const resources = struct {
        extern "microcrab:client-plugin/resources@0.4.1" fn request(kind_ptr: [*]const u8, kind_len: usize, payload_ptr: [*]const u8, payload_len: usize, ret_ptr: [*]u8) void;
        pub fn send(kind: []const u8, payload: []const u8) ResultU32 {
            return sendRequest(request, kind, payload);
        }
    };

    pub const session_state = struct {
        extern "microcrab:client-plugin/session-state@0.4.1" fn request(kind_ptr: [*]const u8, kind_len: usize, payload_ptr: [*]const u8, payload_len: usize, ret_ptr: [*]u8) void;
        pub fn send(kind: []const u8, payload: []const u8) ResultU32 {
            return sendRequest(request, kind, payload);
        }
    };

    pub const session_state_write = struct {
        extern "microcrab:client-plugin/session-state-write@0.4.1" fn request(kind_ptr: [*]const u8, kind_len: usize, payload_ptr: [*]const u8, payload_len: usize, ret_ptr: [*]u8) void;
        pub fn send(kind: []const u8, payload: []const u8) ResultU32 {
            return sendRequest(request, kind, payload);
        }
    };

    pub const storage = struct {
        extern "microcrab:client-plugin/storage@0.4.1" fn get(p: [*]const u8, n: usize, r: [*]u8) void;
        extern "microcrab:client-plugin/storage@0.4.1" fn set(p: [*]const u8, n: usize, v: [*]const u8, l: usize, r: [*]u8) void;

        pub fn read(key: []const u8) ?[]const u8 {
            var r: [12]u8 = undefined;
            get(key.ptr, key.len, &r);
            if (r[0] == 0) return null;
            const p: [*]const u8 = @ptrFromInt(std.mem.readInt(u32, r[4..8], .little));
            return p[0..std.mem.readInt(u32, r[8..12], .little)];
        }

        pub fn write(key: []const u8, value: []const u8) ResultU32 {
            var r: [12]u8 = undefined;
            set(key.ptr, key.len, value.ptr, value.len, &r);
            return decodeRequestResult(&r);
        }
    };

    pub const conversation = struct {
        extern "microcrab:client-plugin/conversation@0.4.1" fn request(p: [*]const u8, n: usize, v: [*]const u8, l: usize, r: [*]u8) void;
        pub fn send(kind: []const u8, value: []const u8) ResultU32 {
            return sendRequest(request, kind, value);
        }
    };
};

// Retain top-level 0.4.0 re-exports for existing unmodified guests.
pub const net = v0_4_0.net;
pub const resources = v0_4_0.resources;
pub const session_state = v0_4_0.session_state;
pub const session_state_write = v0_4_0.session_state_write;
pub const storage = v0_4_0.storage;
pub const conversation = v0_4_0.conversation;
