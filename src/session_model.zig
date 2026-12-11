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

pub const Identity = struct {
    id: u32,
    logon: u64,

    pub fn same(a: Identity, b: Identity) bool {
        return a.logon != 0 and a.id == b.id and a.logon == b.logon;
    }
};

pub const Scope = struct {
    expected: Identity,
    valid: bool = true,

    pub fn observe(self: *Scope, current: ?Identity) bool {
        const changed = self.valid and !(if (current) |identity| self.expected.same(identity) else false);
        if (changed) self.valid = false;
        return changed;
    }

    pub fn includes(self: Scope, id: ?u32) bool {
        return self.valid and id == self.expected.id;
    }
};

pub const Row = struct {
    id: u32,
    logon: ?u64 = null,
    state: State,
    user: Text(128) = .{},
    domain: Text(128) = .{},
    station: Text(64) = .{},
    resources: Resources = .{},
};

pub const ProcessMetrics = struct {
    work: ?u64,
    memory: ?struct { working_set: u64, private_commit: u64 },
};

pub const Resources = struct {
    count: usize = 0,
    cpu: Subtotal = .{},
    working_set: Subtotal = .{},
    private_commit: Subtotal = .{},

    pub const Subtotal = struct {
        value: u64 = 0,
        contributors: usize = 0,

        fn add(self: *Subtotal, value: u64) void {
            self.value +|= value;
            self.contributors += 1;
        }

        pub fn partial(self: Subtotal, sampled: usize) bool {
            return self.contributors != 0 and self.contributors < sampled;
        }
    };

    pub fn add(self: *Resources, sample: ProcessMetrics) void {
        self.count += 1;
        if (sample.work) |work| self.cpu.add(work);
        if (sample.memory) |memory| {
            self.working_set.add(memory.working_set);
            self.private_commit.add(memory.private_commit);
        }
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

    pub fn addProcess(self: *Table, id: u32, sample: ProcessMetrics) void {
        const i = std.sort.binarySearch(Row, self.slice(), id, struct {
            fn compare(target: u32, row: Row) std.math.Order {
                return std.math.order(target, row.id);
            }
        }.compare) orelse return;
        self.rows[i].resources.add(sample);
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
    table.addProcess(40, .{ .work = null, .memory = .{ .working_set = 8, .private_commit = 5 } });
    table.addProcess(40, .{ .work = 0, .memory = .{ .working_set = 4, .private_commit = 0 } });
    table.addProcess(40, .{ .work = 9, .memory = null });
    table.addProcess(12, .{ .work = null, .memory = null });
    table.addProcess(13, .{ .work = 99, .memory = .{ .working_set = 99, .private_commit = 99 } });
    try std.testing.expectEqual(Resources{ .count = 1 }, table.slice()[0].resources);
    const resources = table.slice()[1].resources;
    try std.testing.expectEqual(Resources{
        .count = 3,
        .cpu = .{ .value = 9, .contributors = 2 },
        .working_set = .{ .value = 12, .contributors = 2 },
        .private_commit = .{ .value = 5, .contributors = 2 },
    }, resources);
    try std.testing.expect(resources.cpu.partial(resources.count) and resources.private_commit.partial(resources.count));
    try std.testing.expect(!table.slice()[0].resources.cpu.partial(1));
}

test "session subtotals count real zero and saturate cleanly" {
    var r: Resources = .{};
    r.add(.{ .work = null, .memory = null });
    r.add(.{ .work = 0, .memory = .{ .working_set = 0, .private_commit = 0 } });
    try std.testing.expectEqual(Resources.Subtotal{ .value = 0, .contributors = 1 }, r.cpu);
    try std.testing.expect(r.cpu.partial(r.count));
    r.add(.{ .work = std.math.maxInt(u64), .memory = null });
    r.add(.{ .work = 1, .memory = null });
    try std.testing.expectEqual(Resources.Subtotal{ .value = std.math.maxInt(u64), .contributors = 3 }, r.cpu);
}

test "session scope never reopens for a reused session number" {
    const original = Identity{ .id = 7, .logon = 12345 };
    var scope = Scope{ .expected = original };
    try std.testing.expect(!scope.observe(original) and scope.includes(7));
    try std.testing.expect(!scope.includes(null) and !scope.includes(8));
    try std.testing.expect(scope.observe(.{ .id = 7, .logon = 54321 }));
    try std.testing.expect(!scope.includes(7));
    try std.testing.expect(!scope.observe(original) and !scope.includes(7));
}
