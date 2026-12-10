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
        const owns_process = switch (state) {
            .stopped, .start_pending, .stop_pending, .unknown => false,
            else => pid != 0,
        };
        row.* = .{ .key_complete = key.len <= 256, .state = state, .pid = if (owns_process) pid else null };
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

pub const Details = struct {
    mode: StartMode = .unknown,
    image: Text(1024) = .{},
    description: Text(512) = .{},
    account: Text(128) = .{},
};

test "oversized service keys remain visible but cannot identify a service for details" {
    var key: [257]u16 = undefined;
    @memset(&key, 'x');
    var table: Table = .{};
    try std.testing.expect(table.append(&key, &.{}, .running, 27));
    try std.testing.expect(!table.items()[0].key_complete);
    try std.testing.expectEqual(@as(usize, 256), table.items()[0].key.get().len);
}
