const std = @import("std");
const shared = @import("shared");
const allocator = shared.abi.allocator;
const Value = std.json.Value;
const limit = 4 * 1024 * 1024;

const Unique = shared.json.UniqueValue(true);
fn parseWithAllocator(a: std.mem.Allocator, text: []const u8) !std.json.Parsed(Value) {
    if (text.len > limit) return error.JsonExceeds4MiB;
    const parsed = try std.json.parseFromSlice(Unique, a, text, .{ .allocate = .alloc_always, .duplicate_field_behavior = .@"error" });
    return .{ .arena = parsed.arena, .value = parsed.value.value };
}
fn parse(text: []const u8) !std.json.Parsed(Value) {
    return parseWithAllocator(allocator, text);
}
fn field(value: Value, key: []const u8) Value {
    return if (value == .object) value.object.get(key) orelse .null else .null;
}
fn string(value: Value) ?[]const u8 {
    return if (value == .string) value.string else null;
}
fn equals(value: Value, text: []const u8) bool {
    return if (string(value)) |s| std.mem.eql(u8, s, text) else false;
}
fn truth(value: Value) bool {
    return value == .bool and value.bool;
}
fn encode(value: anytype) ![]const u8 {
    return std.json.stringifyAlloc(allocator, value, .{});
}
fn replace(dest: *[]const u8, value: []const u8) !void {
    const next = try allocator.dupe(u8, value);
    if (dest.len > 0) allocator.free(dest.*);
    dest.* = next;
}
fn clear(dest: *[]const u8) void {
    if (dest.len > 0) allocator.free(dest.*);
    dest.* = "";
}
fn validWitness(value: Value) bool {
    if (field(value, "checkpoint_id") != .null) return false;
    const runtime = string(field(value, "runtime_instance_id")) orelse return false;
    const revision = string(field(value, "variables_revision")) orelse return false;
    if (runtime.len == 0 or revision.len == 0) return false;
    for (revision) |c| if (!std.ascii.isDigit(c)) return false;
    return true;
}
fn matchesInspection(expected: Value, inspected: Value) bool {
    if (!validWitness(expected) or !validWitness(inspected)) return false;
    return equals(field(expected, "runtime_instance_id"), string(field(inspected, "runtime_instance_id")).?) and
        equals(field(expected, "variables_revision"), string(field(inspected, "variables_revision")).?);
}
fn savedWitness(value: Value) bool {
    const checkpoint = string(field(value, "checkpoint_id")) orelse return false;
    return checkpoint.len > 0 and field(value, "runtime_instance_id") == .null and field(value, "variables_revision") == .null;
}
fn validUuid(id: []const u8) bool {
    if (id.len != 36) return false;
    var nonzero = false;
    for (id, 0..) |c, i| {
        if (i == 8 or i == 13 or i == 18 or i == 23) {
            if (c != '-') return false;
        } else {
            if (!std.ascii.isHex(c)) return false;
            if (c != '0') nonzero = true;
        }
    }
    return nonzero;
}
fn owned(metadata: Value, descriptors: Value, key: []const u8) bool {
    const meta = field(metadata, key);
    const desc = field(descriptors, key);
    if (!equals(field(meta, "visibility"), "visible") or !equals(field(desc, "kind"), "custom")) {
        return false;
    }
    if (equals(field(meta, "owner"), "client")) return true;
    return equals(field(meta, "owner"), "agent") and
        (truth(field(desc, "editable")) or truth(field(desc, "deletable")));
}
fn permitted(values: Value, metadata: Value, descriptors: Value, key: []const u8, deleting: bool) bool {
    if (values != .object or !values.object.contains(key) or !owned(metadata, descriptors, key)) return false;
    return truth(field(field(descriptors, key), if (deleting) "deletable" else "editable"));
}
// Keep only occupied names for excluded rows. No protected value enters the
// cached snapshot, HTML view, search, edit controls or operation payload.
fn project(a: std.mem.Allocator, result: Value) !Value {
    const values = field(result, "values");
    const metadata = field(result, "metadata");
    const descriptors = field(result, "descriptors");
    var snapshot = Value{ .object = std.json.ObjectMap.init(a) };
    var names = std.json.ObjectMap.init(a);
    for ([_]Value{ values, metadata, descriptors }) |source| {
        for (source.object.keys()) |key| try names.put(key, .null);
    }
    try snapshot.object.put("names", .{ .object = names });
    inline for (.{ "values", "metadata", "descriptors" }) |label| {
        var filtered = std.json.ObjectMap.init(a);
        for (values.object.keys()) |key| {
            if (owned(metadata, descriptors, key)) try filtered.put(key, field(field(result, label), key));
        }
        try snapshot.object.put(label, .{ .object = filtered });
    }
    return snapshot;
}
fn requestId(value: Value) ?u32 {
    if (value != .integer or value.integer < 0 or value.integer > std.math.maxInt(u32)) return null;
    return @intCast(value.integer);
}

fn resultSucceeded(payload: Value) !bool {
    if (payload != .object) return error.EventResultMustBeObject;
    var keys = payload.object.iterator();
    while (keys.next()) |entry| {
        const key = entry.key_ptr.*;
        if (!std.mem.eql(u8, key, "request_id") and !std.mem.eql(u8, key, "ok") and !std.mem.eql(u8, key, "value") and !std.mem.eql(u8, key, "error")) return error.UnexpectedEventResultField;
    }
    if (requestId(field(payload, "request_id")) == null) return error.InvalidEventResultRequestId;
    const ok = field(payload, "ok");
    if (ok != .bool) return error.EventResultRequiresBooleanOk;
    if (payload.object.contains("error") and field(payload, "error") != .string) return error.EventResultErrorMustBeString;
    if (ok.bool) {
        if (!payload.object.contains("value")) return error.EventResultSuccessRequiresValue;
        if (payload.object.contains("error")) return error.EventResultSuccessCannotContainError;
    } else if (payload.object.contains("value")) return error.EventResultFailureCannotContainValue;
    return ok.bool;
}

// A valid individual edit can still overflow the combined snapshot once the
// reply, descriptors and other keys are included. Check the actual projection.
fn fitsView(value: Value, depth: usize, nodes: *usize) bool {
    nodes.* += 1;
    if (depth > 24 or nodes.* > 4096) return false;
    switch (value) {
        .array => |items| for (items.items) |child| {
            if (!fitsView(child, depth + 1, nodes)) return false;
        },
        .object => |items| for (items.values()) |child| {
            if (!fitsView(child, depth + 1, nodes)) return false;
        },
        else => {},
    }
    return true;
}

pub const StateManager = struct {
    values_json: []const u8 = "",
    metadata_json: []const u8 = "",
    descriptors_json: []const u8 = "",
    witness: []const u8 = "",
    session_id: []const u8 = "",
    scope: []const u8 = "",
    target: []const u8 = "",
    loading: bool = false,
    has_snapshot: bool = false,
    limited: bool = false,
    names_json: []const u8 = "",
    error_msg: []const u8 = "",
    locale: []const u8 = "zh-CN",
    inspection_request: ?u32 = null,
    surface_generation: ?i64 = null,
    inspection_generation: ?i64 = null,
    mutation_request: ?u32 = null,
    observation_request: ?u32 = null,
    mutation_status: []const u8 = "idle",
    mutation_operation_id: []const u8 = "",
    mutation_error: []const u8 = "",
    submitted_draft: []const u8 = "",
    mutation_generation: ?i64 = null,
    observation_generation: ?i64 = null,
    last_mount: ?i64 = null,

    pub var global: StateManager = .{};

    pub fn updateContext(ctx_json: []const u8) !void {
        updateContextInner(ctx_json) catch |err| {
            clear(&global.session_id);
            clear(&global.target);
            clear(&global.submitted_draft);
            global.inspection_request = null;
            global.loading = false;
            global.has_snapshot = false;
            if (global.mutation_request != null or global.observation_request != null) global.mutation_status = "unknown";
            global.mutation_request = null;
            global.observation_request = null;
            try replace(&global.error_msg, @errorName(err));
            return err;
        };
    }
    fn updateContextInner(ctx_json: []const u8) !void {
        var parsed = try parse(ctx_json);
        defer parsed.deinit();
        const ctx = parsed.value;
        if (ctx != .object) return error.ContextMustBeObject;
        const sid_value = field(ctx, "session_id");
        if (sid_value != .null and sid_value != .string) return error.SessionIdMustBeStringOrNull;
        const sid = string(sid_value) orelse "";
        const scope = try encode(.{ field(ctx, "server_origin"), field(ctx, "owner_id"), sid_value, field(ctx, "instance_generation"), field(ctx, "history_generation") });
        defer allocator.free(scope);
        if (!std.mem.eql(u8, global.scope, scope)) {
            clear(&global.names_json);
            clear(&global.values_json);
            clear(&global.metadata_json);
            clear(&global.descriptors_json);
            clear(&global.witness);
            clear(&global.error_msg);
            clear(&global.mutation_operation_id);
            clear(&global.submitted_draft);
            clear(&global.mutation_error);
            global.last_mount = null;
            global.loading = false;
            global.has_snapshot = false;
            global.inspection_request = null;
            global.mutation_request = null;
            global.observation_request = null;
            global.mutation_status = "idle";
            try replace(&global.scope, scope);
        }
        try replace(&global.session_id, sid);
        const generation = field(ctx, "surface_generation");
        global.surface_generation = if (generation == .integer) generation.integer else null;
        const target = string(field(field(ctx, "surface"), "target")) orelse "";
        try replace(&global.target, target);
        if (string(field(ctx, "locale"))) |locale| global.locale = if (std.mem.startsWith(u8, locale, "en")) "en-US" else "zh-CN";
    }

    pub fn hasSession() bool {
        return global.session_id.len > 0;
    }
    pub fn writableSurface() bool {
        return hasSession() and (std.mem.eql(u8, global.target, "sidebar") or std.mem.eql(u8, global.target, "expanded-page"));
    }
    pub fn surfaceGeneration() i64 {
        return global.surface_generation orelse 0;
    }
    pub fn ensureInspection() !void {
        if (!hasSession()) return;
        // A new mount can recover an orphaned request. A still-visible peer
        // keeps its request identity and may complete before observation.
        if (global.surface_generation) |generation| {
            if (global.last_mount == null or generation > global.last_mount.?) {
                global.last_mount = generation;
                if (global.loading and global.inspection_generation != generation) {
                    global.inspection_request = null;
                    global.loading = false;
                    return refresh();
                }
            }
        }
        if (!global.loading and !global.has_snapshot) try refresh();
    }
    fn refresh() !void {
        if (!hasSession() or global.loading) return;
        switch (shared.host.session_state.send("state-inspection", "{}")) {
            .ok => |id| {
                global.inspection_request = id;
                global.inspection_generation = global.surface_generation;
                global.loading = true;
                clear(&global.error_msg);
            },
            .err => |message| {
                defer if (message.len > 0) allocator.free(message);
                try replace(&global.error_msg, message);
            },
        }
    }
    fn failure(message: []const u8) ![]const u8 {
        try replace(&global.error_msg, message);
        return buildViewStateJson(allocator);
    }
    pub fn handleAction(action: []const u8, payload_json: []const u8) ![]const u8 {
        return actionInner(action, payload_json) catch |err| failure(@errorName(err));
    }
    fn actionInner(action: []const u8, payload_json: []const u8) ![]const u8 {
        var parsed = try parse(payload_json);
        defer parsed.deinit();
        if (parsed.value != .object) return error.ActionPayloadMustBeObject;
        if (!writableSurface()) return error.SessionSurfaceRequired;
        if (std.mem.eql(u8, action, "refresh")) {
            // A terminal diagnostic can be the only thing keeping an otherwise
            // usable snapshot over budget. Never retire an uncertain operation.
            if (global.limited and (std.mem.eql(u8, global.mutation_status, "error") or std.mem.eql(u8, global.mutation_status, "saved"))) {
                clear(&global.mutation_error);
                if (global.submitted_draft.len == 0) {
                    clear(&global.mutation_operation_id);
                    global.mutation_status = "idle";
                }
            }
            // The requesting surface may have outlived the one that started the read.
            if (global.inspection_generation != global.surface_generation) {
                global.inspection_request = null;
                global.loading = false;
            }
            try refresh();
        } else if (std.mem.eql(u8, action, "save-json") or std.mem.eql(u8, action, "delete-field")) {
            try mutate(parsed.value, std.mem.eql(u8, action, "delete-field"));
        } else if (std.mem.eql(u8, action, "observe-operation")) {
            try observe();
        } else if (std.mem.eql(u8, action, "restore-draft")) {
            // Send the text separately. The combined snapshot and draft can
            // exceed the document limit even when both fit independently.
            if (global.submitted_draft.len > 0 and equals(field(parsed.value, "operation_id"), global.mutation_operation_id)) {
                return allocator.dupe(u8, global.submitted_draft);
            }
        } else if (std.mem.eql(u8, action, "discard-draft")) {
            if (equals(field(parsed.value, "operation_id"), global.mutation_operation_id) and std.mem.eql(u8, global.mutation_status, "error")) {
                clear(&global.submitted_draft);
            }
        }
        return buildViewStateJson(allocator);
    }
    fn mutate(payload: Value, deleting: bool) !void {
        if (global.mutation_request != null or global.observation_request != null or std.mem.eql(u8, global.mutation_status, "queued") or std.mem.eql(u8, global.mutation_status, "unknown")) return error.ObservePendingOperationBeforeSaving;
        if (!global.has_snapshot or global.limited) return error.AtomicInspectionRequired;
        const key = string(field(payload, "key")) orelse return error.MissingStringKey;
        if (key.len == 0) return error.EmptyKey;
        const op = string(field(payload, "operation_id")) orelse return error.OperationUuidRequired;
        if (!validUuid(op)) return error.InvalidOperationUuid;
        if (std.mem.eql(u8, op, global.mutation_operation_id)) return error.OperationUuidAlreadyUsed;
        var values = try parse(global.values_json);
        defer values.deinit();
        var metadata = try parse(global.metadata_json);
        defer metadata.deinit();
        var descriptors = try parse(global.descriptors_json);
        defer descriptors.deinit();
        var names = try parse(global.names_json);
        defer names.deinit();
        const exists = names.value.object.contains(key);
        const is_new_value = field(payload, "is_new");
        if (is_new_value != .null and is_new_value != .bool) return error.IsNewMustBeBoolean;
        const is_new = truth(is_new_value);
        if (is_new and (exists or deleting)) return error.NewFieldAlreadyExists;
        if (!is_new and !permitted(values.value, metadata.value, descriptors.value, key, deleting)) return error.DescriptorDoesNotPermitMutation;
        var current_witness = try parse(global.witness);
        defer current_witness.deinit();
        if (savedWitness(current_witness.value)) return error.SavedStateIsReadOnly;
        const expected = field(payload, "expected");
        if (!validWitness(expected)) return error.InvalidExpectedWitness;
        if (!matchesInspection(expected, current_witness.value)) return replace(&global.error_msg, if (std.mem.eql(u8, global.locale, "en-US")) "State changed. Refresh and reopen the editor." else "状态已变化，请刷新并重新打开编辑器。");
        const text = if (deleting) "" else string(field(payload, "draft_text")) orelse return error.MissingValue;
        var json = if (!deleting and truth(field(payload, "is_json"))) try parse(text) else null;
        defer if (json) |*parsed| parsed.deinit();
        const value = if (json) |parsed| parsed.value else Value{ .string = text };
        var change = std.ArrayList(u8).init(allocator);
        defer change.deinit();
        const writer = change.writer();
        if (deleting) {
            try writer.writeAll("{\"remove\":[");
            try std.json.stringify(key, .{}, writer);
            try writer.writeAll("]}");
        } else if (is_new) {
            try writer.writeAll("{\"scoped_set\":[{\"name\":");
            try std.json.stringify(key, .{}, writer);
            try writer.writeAll(",\"value\":");
            try std.json.stringify(value, .{}, writer);
            try writer.writeAll(",\"visibility\":\"visible\",\"persistence\":\"persisted\",\"editors\":[\"agent\",\"client\",\"runtime\"]}]}");
        } else {
            try writer.writeAll("{\"set\":{");
            try std.json.stringify(key, .{}, writer);
            try writer.writeByte(':');
            try std.json.stringify(value, .{}, writer);
            try writer.writeAll("}}");
        }
        var change_value = try parse(change.items);
        defer change_value.deinit();
        const request = try encode(.{ .operation_id = op, .expected = current_witness.value, .change = change_value.value });
        defer allocator.free(request);
        if (request.len > limit) return error.JsonExceeds4MiB;
        // The original editor text belongs only to this live plugin scope.
        // Keep the opening witness even if another surface refreshes the view.
        const draft = if (deleting) "" else try encode(.{ .draft_restore = .{ .operation_id = op, .key = key, .text = text, .expected = current_witness.value, .is_new = is_new } });
        {
            errdefer if (draft.len > 0) allocator.free(draft);
            if (draft.len > 64 * 1024) return error.DraftExceedsWebviewLimit;
            try replace(&global.mutation_operation_id, op);
        }
        clear(&global.submitted_draft);
        global.submitted_draft = draft;
        global.mutation_generation = global.surface_generation;
        clear(&global.mutation_error);
        clear(&global.error_msg);
        switch (shared.host.session_state_write.send("state-change", request)) {
            .ok => |id| {
                global.mutation_request = id;
                global.mutation_status = "saving";
            },
            .err => |message| {
                defer if (message.len > 0) allocator.free(message);
                global.mutation_status = "error";
                try replace(&global.mutation_error, message);
            },
        }
    }
    fn recoverable(self: *const StateManager) bool {
        return self.mutation_request != null and self.surface_generation != self.mutation_generation;
    }
    fn observingHere(self: *const StateManager) bool {
        return self.observation_request != null and self.surface_generation == self.observation_generation;
    }
    fn observe() !void {
        if (global.mutation_operation_id.len == 0 or global.observingHere()) return error.NoOperationToObserve;
        if (!std.mem.eql(u8, global.mutation_status, "unknown") and !std.mem.eql(u8, global.mutation_status, "queued") and !global.recoverable()) return error.OperationDoesNotNeedObservation;
        const request = try encode(.{ .operation_id = global.mutation_operation_id });
        defer allocator.free(request);
        switch (shared.host.session_state_write.send("state-operation", request)) {
            .ok => |id| {
                global.observation_request = id;
                global.observation_generation = global.surface_generation;
            },
            .err => |message| {
                defer if (message.len > 0) allocator.free(message);
                try replace(&global.mutation_error, message);
            },
        }
    }
    pub fn handlePhase(phase: []const u8, payload_json: []const u8) ![]const u8 {
        if (!std.mem.eql(u8, phase, "event-result")) return "{}";
        return complete(payload_json) catch |err| failure(@errorName(err));
    }
    fn complete(payload_json: []const u8) ![]const u8 {
        var parsed = try parse(payload_json);
        defer parsed.deinit();
        const payload = parsed.value;
        const id = requestId(field(payload, "request_id")) orelse return "{}";
        const inspecting = global.inspection_request == id;
        const mutating = global.mutation_request == id;
        const observing = global.observation_request == id;
        if (!inspecting and !mutating and !observing) return "{}";
        // The observed 0.4 broker sends only request_id, ok, value/error.
        const successful = resultSucceeded(payload) catch |err| {
            if (inspecting) {
                global.inspection_request = null;
                global.loading = false;
            } else {
                if (mutating) global.mutation_request = null else global.observation_request = null;
                global.mutation_status = "unknown";
                try replace(&global.mutation_error, @errorName(err));
            }
            return failure(@errorName(err));
        };
        const result = field(payload, "value");
        if (inspecting) {
            global.inspection_request = null;
            global.loading = false;
            if (!successful) return failure(string(field(payload, "error")) orelse "State inspection failed without an error message");
            const witness = field(result, "witness");
            if (field(result, "values") != .object or field(result, "metadata") != .object or field(result, "descriptors") != .object or !(validWitness(witness) or savedWitness(witness))) return failure("Atomic inspection requires values, metadata, descriptors and a valid witness");
            // Prepare the entire snapshot before replacing any visible part.
            var installed = false;
            const snapshot = try project(parsed.arena.allocator(), result);
            const names = try encode(field(snapshot, "names"));
            errdefer if (!installed) allocator.free(names);
            const v = try encode(field(snapshot, "values"));
            errdefer if (!installed) allocator.free(v);
            const m = try encode(field(snapshot, "metadata"));
            errdefer if (!installed) allocator.free(m);
            const d = try encode(field(snapshot, "descriptors"));
            errdefer if (!installed) allocator.free(d);
            const w = try encode(field(result, "witness"));
            clear(&global.names_json);
            clear(&global.values_json);
            clear(&global.metadata_json);
            clear(&global.descriptors_json);
            clear(&global.witness);
            global.names_json = names;
            global.values_json = v;
            global.metadata_json = m;
            global.descriptors_json = d;
            global.witness = w;
            installed = true;
            global.has_snapshot = true;
            clear(&global.error_msg);
        } else {
            if (mutating) global.mutation_request = null else global.observation_request = null;
            if (!successful) {
                global.mutation_status = "unknown";
                try replace(&global.mutation_error, string(field(payload, "error")) orelse "Operation outcome is unknown");
            } else if (!equals(field(result, "operation_id"), global.mutation_operation_id)) {
                global.mutation_status = "unknown";
                try replace(&global.mutation_error, "Operation receipt identity mismatch");
            } else {
                const status = field(result, "status");
                if (equals(status, "applied")) {
                    global.mutation_request = null;
                    global.observation_request = null;
                    global.mutation_status = "saved";
                    clear(&global.submitted_draft);
                    clear(&global.mutation_error);
                    // A pre-write inspection must not overwrite the post-write one.
                    global.inspection_request = null;
                    global.loading = false;
                    try refresh();
                } else if (equals(status, "queued")) {
                    global.mutation_status = "queued";
                    clear(&global.mutation_error);
                } else if (equals(status, "unknown") or equals(status, "rejected")) {
                    const rejected = equals(status, "rejected");
                    if (rejected) {
                        global.mutation_request = null;
                        global.observation_request = null;
                    }
                    global.mutation_status = if (rejected) "error" else "unknown";
                    const reason = field(result, "reason");
                    try replace(&global.mutation_error, string(field(reason, "message")) orelse string(field(reason, "code")) orelse if (rejected) "Operation rejected" else "Operation outcome is unknown");
                } else {
                    global.mutation_status = "unknown";
                    try replace(&global.mutation_error, "Unrecognized operation status");
                }
            }
        }
        return buildViewStateJson(allocator);
    }
    pub fn buildViewStateJson(alloc: std.mem.Allocator) ![]const u8 {
        const full = try projection(alloc, false);
        errdefer alloc.free(full);
        if (full.len <= 64 * 1024) {
            var parsed = try parseWithAllocator(alloc, full);
            defer parsed.deinit();
            var nodes: usize = 0;
            if (fitsView(parsed.value, 0, &nodes)) {
                global.limited = false;
                return full;
            }
        }
        // Preserve operation recovery without showing a partial variable set.
        global.limited = true;
        const summary = try projection(alloc, true);
        alloc.free(full);
        return summary;
    }
    fn diagnostic(message: []const u8, limited: bool) []const u8 {
        if (!limited or message.len <= 1024) return message;
        var end: usize = 1024;
        while (message[end] & 0xc0 == 0x80) end -= 1;
        return message[0..end];
    }
    fn projection(alloc: std.mem.Allocator, limited: bool) ![]const u8 {
        var list = std.ArrayList(u8).init(alloc);
        errdefer list.deinit();
        const writer = list.writer();
        try writer.writeAll("{\"values\":");
        try writer.writeAll(if (!limited and global.values_json.len > 0) global.values_json else "{}");
        try writer.writeAll(",\"metadata\":");
        try writer.writeAll(if (!limited and global.metadata_json.len > 0) global.metadata_json else "{}");
        try writer.writeAll(",\"descriptors\":");
        try writer.writeAll(if (!limited and global.descriptors_json.len > 0) global.descriptors_json else "{}");
        try writer.writeAll(",\"witness\":");
        try writer.writeAll(if (global.witness.len > 0) global.witness else "null");
        const rest = try std.json.stringifyAlloc(alloc, .{
            .has_submitted_draft = global.submitted_draft.len > 0,
            .session_id = global.session_id,
            .loading = global.loading,
            .has_snapshot = global.has_snapshot and !limited,
            .limited = limited,
            .locale = global.locale,
            .@"error" = diagnostic(global.error_msg, limited),
            .mutation_status = global.mutation_status,
            .mutation_operation_id = global.mutation_operation_id,
            .mutation_error = diagnostic(global.mutation_error, limited),
            .mutation_generation = if (global.mutation_request != null) global.mutation_generation else null,
            .observation_generation = if (global.observation_request != null) global.observation_generation else null,
            .inspection_generation = if (global.inspection_request != null) global.inspection_generation else null,
        }, .{});
        defer alloc.free(rest);
        try writer.writeByte(',');
        try writer.writeAll(rest[1..]);
        return list.toOwnedSlice();
    }
};

test "either surviving surface can recover a request without replaying the write" {
    var state = StateManager{ .mutation_request = 42, .mutation_generation = 3, .surface_generation = 3, .last_mount = 4 };
    try std.testing.expect(!state.recoverable());
    state.surface_generation = 4;
    try std.testing.expect(state.recoverable());
    state.mutation_generation = 4;
    state.observation_generation = 4;
    state.observation_request = 43;
    try std.testing.expect(state.observingHere());
    state.surface_generation = 3;
    try std.testing.expect(state.recoverable());
    try std.testing.expect(!state.observingHere());
    try std.testing.expectEqual(@as(?u32, 42), state.mutation_request);
}

test "event result requires the exact broker envelope and explicit boolean success" {
    const a = std.testing.allocator;
    const Case = struct { text: []const u8, expected: anyerror };
    const cases = [_]Case{
        .{ .text = "{\"request_id\":1,\"value\":{}}", .expected = error.EventResultRequiresBooleanOk },
        .{ .text = "{\"request_id\":1,\"ok\":\"true\",\"value\":{}}", .expected = error.EventResultRequiresBooleanOk },
        .{ .text = "{\"request_id\":1,\"ok\":true,\"result\":{}}", .expected = error.UnexpectedEventResultField },
        .{ .text = "{\"request_id\":1,\"ok\":true,\"kind\":\"state-change\",\"value\":{}}", .expected = error.UnexpectedEventResultField },
        .{ .text = "{\"request_id\":1,\"ok\":true}", .expected = error.EventResultSuccessRequiresValue },
    };
    for (cases) |case| {
        var parsed = try parseWithAllocator(a, case.text);
        defer parsed.deinit();
        try std.testing.expectError(case.expected, resultSucceeded(parsed.value));
    }
    var applied = try parseWithAllocator(a, "{\"request_id\":1,\"ok\":true,\"value\":{\"status\":\"rejected\",\"reason\":{\"code\":\"variable_conflict\"}}}");
    defer applied.deinit();
    try std.testing.expect(try resultSucceeded(applied.value));
    try std.testing.expect(equals(field(field(field(applied.value, "value"), "reason"), "code"), "variable_conflict"));
    var failed = try parseWithAllocator(a, "{\"request_id\":1,\"ok\":false,\"error\":\"transport scope expired\"}");
    defer failed.deinit();
    try std.testing.expect(!try resultSucceeded(failed.value));
}

test "UUIDs require complete hex identity and never synthesize a fallback" {
    try std.testing.expect(validUuid("449f2b2f-480a-40f4-9a21-e207a8802b65"));
    try std.testing.expect(!validUuid("449f2b2z-480a-40f4-9a21-e207a8802b65"));
    try std.testing.expect(!validUuid("00000000-0000-0000-0000-000000000000"));
}

test "ordinary Client and descriptor-permitted Agent rows are projected while protected names remain blocked" {
    const a = std.testing.allocator;
    var parsed = try parseWithAllocator(a,
        \\{"values":{"mine":null,"agent":7,"agent_ro":9,"internal":2,"base":3,"ambiguous":1,"hidden":"forbidden"},
        \\ "metadata":{"mine":{"visibility":"visible","owner":"client"},"agent":{"visibility":"visible","owner":"agent"},"agent_ro":{"visibility":"visible","owner":"agent"},"internal":{"visibility":"visible","owner":"runtime"},"hidden":{"owner":"client","visibility":"invisible"},"omitted":{"visibility":"secret","owner":"client"}},
        \\ "descriptors":{"mine":{"kind":"custom","editable":true,"deletable":false},"agent":{"kind":"custom","editable":true,"deletable":true},"agent_ro":{"kind":"custom","editable":false,"deletable":false},"internal":{"kind":"custom"},"base":{"kind":"framework"},"hidden":{"kind":"custom"},"reserved":{"kind":"framework"}}}
    );
    defer parsed.deinit();
    const view = try project(parsed.arena.allocator(), parsed.value);
    const v = field(view, "values");
    const m = field(view, "metadata");
    const d = field(view, "descriptors");
    try std.testing.expectEqual(@as(usize, 2), v.object.count());
    try std.testing.expectEqual(@as(usize, 2), m.object.count());
    try std.testing.expectEqual(@as(usize, 2), d.object.count());
    try std.testing.expect(permitted(v, m, d, "mine", false));
    try std.testing.expect(!permitted(v, m, d, "mine", true));
    try std.testing.expect(permitted(v, m, d, "agent", false));
    try std.testing.expect(permitted(v, m, d, "agent", true));
    const names = field(view, "names").object;
    for ([_][]const u8{ "agent_ro", "internal", "base", "ambiguous", "hidden", "omitted", "reserved" }) |key| {
        try std.testing.expect(names.contains(key));
        try std.testing.expect(!permitted(field(parsed.value, "values"), field(parsed.value, "metadata"), field(parsed.value, "descriptors"), key, false));
        try std.testing.expect(!permitted(v, m, d, key, true));
    }
    try std.testing.expect(!names.contains("new"));
}

test "canonical dynamic parser rejects nested duplicate keys and trailing JSON" {
    const a = std.testing.allocator;
    try std.testing.expectError(error.DuplicateField, parseWithAllocator(a, "{\"value\":{\"x\":1,\"x\":2}}"));
    try std.testing.expectError(error.SyntaxError, parseWithAllocator(a, "{} {}"));
    try std.testing.expectError(error.DuplicateField, parseWithAllocator(a, "{\"x\":1,\"\\u0078\":2}"));
}

test "canonical JSON preserves numeric values and accepts nested containers" {
    const a = std.testing.allocator;
    const source = "{\"x\":[true,false,null,{\"huge\":18446744073709551616,\"decimal\":0.12345678901234567890123456789}],\"text\":\"values: not a field\"}";
    var parsed = try parseWithAllocator(a, source);
    defer parsed.deinit();
    const output = try std.json.stringifyAlloc(a, parsed.value, .{});
    defer a.free(output);
    try std.testing.expectEqualStrings(source, output);
}

test "JSON input budget and witness and request identities fail closed" {
    const a = std.testing.allocator;
    const oversized = try a.alloc(u8, limit + 1);
    defer a.free(oversized);
    try std.testing.expectError(error.JsonExceeds4MiB, parseWithAllocator(a, oversized));
    try std.testing.expect(!validWitness(.null));
    try std.testing.expect(requestId(.{ .integer = -1 }) == null);
    try std.testing.expect(requestId(.{ .integer = 4294967296 }) == null);
    try std.testing.expect(requestId(.{ .string = "1" }) == null);
    try std.testing.expectEqual(@as(?u32, 23), requestId(.{ .integer = 23 }));
}

test "an editor cannot substitute a future, stale or different runtime witness" {
    const a = std.testing.allocator;
    var live = try parseWithAllocator(a, "{\"runtime_instance_id\":\"r\",\"variables_revision\":\"2\"}");
    defer live.deinit();
    try std.testing.expect(matchesInspection(live.value, live.value));
    for ([_][]const u8{
        "{\"runtime_instance_id\":\"r\",\"variables_revision\":\"1\"}",
        "{\"runtime_instance_id\":\"r\",\"variables_revision\":\"3\"}",
        "{\"runtime_instance_id\":\"other\",\"variables_revision\":\"2\"}",
        "{\"checkpoint_id\":\"saved\"}",
        "null",
    }) |text| {
        var candidate = try parseWithAllocator(a, text);
        defer candidate.deinit();
        try std.testing.expect(!matchesInspection(candidate.value, live.value));
    }
}
