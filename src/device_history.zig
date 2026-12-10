const std = @import("std");
const devices = @import("devices.zig");
const rates = @import("rates.zig");

pub const capacity = 60;

pub fn sameLayout(previous: *const devices.Table, current: *const devices.Table) bool {
    if (previous.count != current.count) return false;
    for (previous.items(), current.items()) |*a, *b| {
        if (a.kind != b.kind or a.id != b.id or !std.mem.eql(u16, a.name(), b.name())) return false;
    }
    return true;
}

/// One selected device, sampled only while its history is requested.
pub const Track = struct {
    key: ?Key = null,
    data: [capacity]rates.Pair = undefined,
    next: usize = 0,
    count: usize = 0,

    const Key = struct {
        kind: devices.Kind,
        id: u64,
        label: [128:0]u16,

        fn matches(self: *const Key, row: *const devices.Row) bool {
            return self.kind == row.kind and self.id == row.id and
                std.mem.eql(u16, std.mem.sliceTo(&self.label, 0), row.name());
        }
    };

    pub fn select(self: *Track, row: *const devices.Row) void {
        if (self.key) |*key| if (key.matches(row)) return;
        self.key = .{ .kind = row.kind, .id = row.id, .label = row.label };
        self.next = 0;
        self.count = 0;
    }

    pub fn clear(self: *Track) void {
        self.key = null;
        self.next = 0;
        self.count = 0;
    }

    pub fn selection(self: *const Track, table: *const devices.Table) ?usize {
        const key = if (self.key) |*key| key else return null;
        for (table.items(), 0..) |*row, i| {
            if (key.matches(row)) return i;
        }
        return null;
    }

    pub fn observe(self: *Track, table: *const devices.Table) void {
        if (self.key == null) return;
        const value = if (self.selection(table)) |i| table.items()[i].speed else rates.Pair{};
        self.data[self.next] = value;
        self.next = (self.next + 1) % capacity;
        self.count = @min(self.count + 1, capacity);
    }

    pub fn at(self: *const Track, i: usize) rates.Pair {
        std.debug.assert(i < self.count);
        return self.data[(self.next + capacity - self.count + i) % capacity];
    }

    pub fn kind(self: *const Track) ?devices.Kind {
        return if (self.key) |key| key.kind else null;
    }

    pub fn label(self: *const Track) ?[:0]const u16 {
        const key = if (self.key) |*key| key else return null;
        return std.mem.sliceTo(&key.label, 0);
    }
};

test "device history preserves gaps and genuine zeroes across inventory changes" {
    var track: Track = .{};
    const disk = devices.Row.init(.disk, 7, &.{'A'}, .{ .first = 0, .second = 10 });
    var table: devices.Table = .{};
    table.add(disk);
    track.observe(&table);
    try std.testing.expectEqual(@as(usize, 0), track.count);
    track.select(&disk);
    track.observe(&table);
    table.count = 0;
    table.add(devices.Row.init(.disk, 7, &.{'B'}, .{ .first = 99 }));
    table.add(devices.Row.init(.network, 7, &.{'A'}, .{ .first = 100 }));
    track.observe(&table);
    table.add(disk);
    track.observe(&table);
    try std.testing.expectEqual(@as(?usize, 2), track.selection(&table));
    try std.testing.expectEqual(rates.Pair{ .first = 0, .second = 10 }, track.at(0));
    try std.testing.expectEqual(rates.Pair{}, track.at(1));
    try std.testing.expectEqual(track.at(0), track.at(2));
}

test "device history wraps chronologically and resets only when selection changes" {
    var track: Track = .{};
    var table: devices.Table = .{};
    table.add(devices.Row.init(.disk, 7, &.{'A'}, .{}));
    track.select(&table.rows[0]);
    for (0..capacity + 3) |i| {
        table.rows[0].speed.first = i;
        track.select(&table.rows[0]);
        track.observe(&table);
    }
    try std.testing.expectEqual(capacity, track.count);
    try std.testing.expectEqual(@as(?u64, 3), track.at(0).first);
    try std.testing.expectEqual(@as(?u64, capacity + 2), track.at(capacity - 1).first);
    table.rows[0].label[0] = 'B';
    track.select(&table.rows[0]);
    try std.testing.expectEqual(@as(usize, 0), track.count);
    try std.testing.expectEqualSlices(u16, &.{'B'}, track.label().?);
    track.observe(&table);
    track.clear();
    try std.testing.expectEqual(@as(?[:0]const u16, null), track.label());
    try std.testing.expectEqual(@as(usize, 0), track.count);
}

test "device selection cannot stay on an index repopulated with a different row" {
    var old: devices.Table = .{};
    var new: devices.Table = .{};
    old.add(devices.Row.init(.disk, 3, &.{'X'}, .{ .first = 1 }));
    new.add(devices.Row.init(.disk, 3, &.{'X'}, .{ .first = 2 }));
    try std.testing.expect(sameLayout(&old, &new));
    new.add(devices.Row.init(.network, 7, &.{'Y'}, .{}));
    try std.testing.expect(!sameLayout(&old, &new));
    new.count -= 1;
    new.rows[0].label[0] = 'Z';
    try std.testing.expect(!sameLayout(&old, &new));
}
