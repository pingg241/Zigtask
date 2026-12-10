const std = @import("std");
const Text = @import("session_model.zig").Text;

pub const State = enum {
    stopped,
    start_pending,
    stop_pending,
    running,
    continue_pending,
    pause_pending,
    paused,
    unknown,
};

pub fn validPid(state: State, pid: u32) ?u32 {
    if (pid == 0) return null;
    return switch (state) {
        .running, .pause_pending, .paused, .continue_pending => pid,
        .stopped, .start_pending, .stop_pending, .unknown => null,
    };
}

pub const Row = struct {
    key: Text(256) = .{},
    key_complete: bool,
    display: Text(160) = .{},
    state: State,
    pid: ?u32,
};

pub const Table = struct {
    pub const limit = 1024;
    rows: [limit]Row = undefined,
    count: usize = 0,
    queried: bool = false,
    unavailable: bool = false,
    truncated: bool = false,

    pub fn append(self: *Table, key: []const u16, display: []const u16, state: State, pid: u32) bool {
        if (self.count == self.rows.len) {
            self.truncated = true;
            return false;
        }
        const row = &self.rows[self.count];
        self.count += 1;
        row.* = .{ .key_complete = key.len <= 256, .state = state, .pid = validPid(state, pid) };
        row.key.set(key);
        row.display.set(display);
        return true;
    }

    pub fn items(self: *const Table) []const Row {
        return self.rows[0..self.count];
    }

    pub fn copy(self: *Table, old: *const Table) void {
        self.count = old.count;
        self.queried = old.queried;
        self.unavailable = old.unavailable;
        self.truncated = old.truncated;
        @memcpy(self.rows[0..self.count], old.items());
    }

    pub fn sort(self: *Table) void {
        std.sort.pdq(Row, self.rows[0..self.count], {}, struct {
            fn less(_: void, a: Row, b: Row) bool {
                return std.mem.order(u16, a.key.get(), b.key.get()) == .lt;
            }
        }.less);
    }
};

test "service inventory sorts by stable key and omits undefined PIDs" {
    const w = std.unicode.utf8ToUtf16LeStringLiteral;
    var table: Table = .{};
    try std.testing.expect(table.append(w("zeta"), w("Same display"), .running, 41));
    try std.testing.expect(table.append(w("alpha"), w("Same display"), .start_pending, 42));
    try std.testing.expect(table.append(w("gamma"), w("Third"), .stopped, 60));
    table.sort();
    try std.testing.expectEqualSlices(u16, w("alpha"), table.items()[0].key.get());
    try std.testing.expectEqual(@as(?u32, null), table.items()[0].pid);
    try std.testing.expectEqual(@as(?u32, null), table.items()[1].pid);
    try std.testing.expectEqual(@as(?u32, 41), table.items()[2].pid);
}

test "service snapshot copy preserves failure and truncation without leaking old rows" {
    var table: Table = .{};
    var empty: Table = .{ .queried = true, .unavailable = true, .truncated = true };
    try std.testing.expect(table.append(&.{}, &.{}, .paused, 4));
    table.copy(&empty);
    try std.testing.expect(table.queried and table.unavailable and table.truncated);
    try std.testing.expectEqual(@as(usize, 0), table.items().len);
}

pub const StartMode = enum { boot, system, automatic, delayed, manual, disabled, unknown };

pub const Relations = struct {
    const limit = 6;
    const max_name = 80;
    const Name = Text(max_name);
    pub const display_capacity = limit * (max_name + 2);

    names: [limit]Name = undefined,
    count: usize = 0,
    omitted: bool = false,

    pub fn append(self: *Relations, name: []const u16) void {
        if (self.count == self.names.len) {
            self.omitted = true;
            return;
        }
        if (name.len > max_name) self.omitted = true;
        self.names[self.count] = .{};
        self.names[self.count].set(name);
        self.count += 1;
    }

    pub fn items(self: *const Relations) []const Name {
        return self.names[0..self.count];
    }

    pub fn parseList(raw: []const u16) ?Relations {
        var result: Relations = .{};
        var tail = raw;
        while (tail.len != 0) {
            const end = std.mem.indexOfScalar(u16, tail, 0) orelse return null;
            if (end == 0) return result;
            result.append(tail[0..end]);
            tail = tail[end + 1 ..];
        }
        return null;
    }
};

pub const Details = struct {
    mode: StartMode = .unknown,
    image: Text(1024) = .{},
    description: Text(512) = .{},
    account: Text(128) = .{},
    requires: ?Relations = null,
    depended_on_by: ?Relations = null,
};

test "oversized service keys remain visible but cannot identify a service for details" {
    var key: [257]u16 = undefined;
    @memset(&key, 'x');
    var table: Table = .{};
    try std.testing.expect(table.append(&key, &.{}, .running, 27));
    try std.testing.expect(!table.items()[0].key_complete);
    try std.testing.expectEqual(@as(usize, 256), table.items()[0].key.get().len);
}

test "service dependencies preserve group markers and reject an unterminated list" {
    const w = std.unicode.utf8ToUtf16LeStringLiteral;
    const parsed = Relations.parseList(w("EventLog\x00+NetworkGroup\x00\x00")) orelse return error.InvalidList;
    try std.testing.expectEqual(@as(usize, 2), parsed.items().len);
    try std.testing.expectEqualSlices(u16, w("EventLog"), parsed.items()[0].get());
    try std.testing.expectEqualSlices(u16, w("+NetworkGroup"), parsed.items()[1].get());
    try std.testing.expectEqual(@as(usize, 0), Relations.parseList(&.{0}).?.count);
    try std.testing.expect(Relations.parseList(&.{ 'x', 0 }) == null);
    try std.testing.expect(Relations.parseList(&.{'x'}) == null);
}

test "service dependency display limits count and doesn't split UTF-16" {
    var result: Relations = .{};
    var long: [82]u16 = @splat('x');
    long[79] = 0xd83d;
    long[80] = 0xde00;
    result.append(&long);
    try std.testing.expectEqual(@as(usize, 79), result.items()[0].get().len);
    try std.testing.expect(result.omitted);
    for (0..10) |_| result.append(&.{'x'});
    try std.testing.expectEqual(@as(usize, 6), result.count);
}

test "service navigation accepts PIDs only from documented live host states" {
    for ([_]State{ .running, .pause_pending, .paused, .continue_pending }) |state|
        try std.testing.expectEqual(@as(?u32, 42), validPid(state, 42));
    for ([_]State{ .stopped, .start_pending, .stop_pending, .unknown }) |state|
        try std.testing.expect(validPid(state, 42) == null);
    try std.testing.expect(validPid(.running, 0) == null);
}
