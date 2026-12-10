const std = @import("std");

pub const State = enum { active, connected, connecting, shadow, disconnected, idle, unknown };

pub fn Text(comptime max: usize) type {
    return struct {
        data: [max:0]u16 = std.mem.zeroes([max:0]u16),

        const Self = @This();

        pub fn set(self: *Self, raw: []const u16) void {
            const src = std.mem.sliceTo(raw, 0);
            var count = @min(src.len, max);
            if (count < src.len and count > 0 and src[count - 1] >= 0xd800 and src[count - 1] <= 0xdbff) count -= 1;
            @memcpy(self.data[0..count], src[0..count]);
            self.data[count] = 0;
        }

        pub fn get(self: *const Self) [:0]const u16 {
            return std.mem.sliceTo(&self.data, 0);
        }
    };
}

pub const Row = struct {
    id: u32,
    state: State,
    user: Text(128) = .{},
    domain: Text(128) = .{},
    station: Text(64) = .{},
    resources: Resources = .{},
};

pub const Resources = struct {
    count: usize = 0,
    cpu_ticks: ?u64 = null,
    working_set: ?u64 = null,

    pub fn add(self: *Resources, work: ?u64, working_set: ?u64) void {
        self.count += 1;
        if (work) |v| self.cpu_ticks = (self.cpu_ticks orelse 0) +| v;
        if (working_set) |v| self.working_set = (self.working_set orelse 0) +| v;
    }
};

pub const Table = struct {
    pub const limit = 128;
    rows: [limit]Row = undefined,
    count: usize = 0,
    state: enum { not_requested, available, unavailable } = .not_requested,
    truncated: bool = false,

    pub fn append(self: *Table, id: u32, state: State) ?*Row {
        if (self.count == self.rows.len) {
            self.truncated = true;
            return null;
        }
        const row = &self.rows[self.count];
        self.count += 1;
        row.* = .{ .id = id, .state = state };
        return row;
    }

    pub fn slice(self: *const Table) []const Row {
        return self.rows[0..self.count];
    }

    pub fn addProcess(self: *Table, id: u32, work: ?u64, working_set: ?u64) void {
        const i = std.sort.binarySearch(Row, self.slice(), id, struct {
            fn compare(target: u32, row: Row) std.math.Order {
                return std.math.order(target, row.id);
            }
        }.compare) orelse return;
        self.rows[i].resources.add(work, working_set);
    }

    pub fn sort(self: *Table) void {
        std.sort.pdq(Row, self.rows[0..self.count], {}, struct {
            fn less(_: void, a: Row, b: Row) bool {
                return a.id < b.id;
            }
        }.less);
    }
};

test "session names preserve UTF-16 boundaries and terminate after overwrite" {
    var text: Text(3) = .{};
    text.set(&.{ 'A', 'B', 0xd83d, 0xde80 });
    try std.testing.expectEqualSlices(u16, &.{ 'A', 'B' }, text.get());
    text.set(&.{ 'X', 0, 'Z' });
    try std.testing.expectEqualSlices(u16, &.{'X'}, text.get());
    text.set(&.{ 'X', 0xd83d, 0xde80 });
    try std.testing.expectEqualSlices(u16, &.{ 'X', 0xd83d, 0xde80 }, text.get());
}

test "session snapshots order by ID and stay bounded" {
    var table: Table = .{};
    _ = table.append(7, .active).?;
    _ = table.append(2, .disconnected).?;
    table.sort();
    try std.testing.expectEqual(@as(u32, 2), table.slice()[0].id);
    try std.testing.expectEqual(State.disconnected, table.slice()[0].state);
    for (2..Table.limit) |i| _ = table.append(@intCast(i + 7), .idle).?;
    try std.testing.expectEqual(@as(?*Row, null), table.append(999, .active));
    try std.testing.expect(table.truncated);
}

test "session resources group by stable session ID and keep missing separate from zero" {
    var table: Table = .{};
    _ = table.append(40, .active).?;
    _ = table.append(12, .disconnected).?;
    table.sort();
    table.addProcess(40, null, 8);
    table.addProcess(40, 0, 4);
    table.addProcess(12, null, null);
    table.addProcess(13, 99, 99);
    try std.testing.expectEqual(Resources{ .count = 1 }, table.slice()[0].resources);
    try std.testing.expectEqual(Resources{ .count = 2, .cpu_ticks = 0, .working_set = 12 }, table.slice()[1].resources);
}
