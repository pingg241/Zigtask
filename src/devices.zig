const std = @import("std");
const rates = @import("rates.zig");

pub const Kind = enum { disk, network };

pub const Row = struct {
    kind: Kind,
    id: u64,
    label: [128:0]u16 = std.mem.zeroes([128:0]u16),
    speed: rates.Pair,
    link: rates.Pair = .{},
    active_tenths: ?u16 = null,
    response_us: ?u64 = null,

    pub fn init(kind: Kind, id: u64, label: []const u16, speed: rates.Pair) Row {
        var self: Row = .{ .kind = kind, .id = id, .speed = speed };
        var len = @min(self.label.len, label.len);
        // Do not truncate between the two code units of a surrogate pair.
        if (len < label.len and len > 0 and label[len - 1] >= 0xd800 and label[len - 1] <= 0xdbff) len -= 1;
        @memcpy(self.label[0..len], label[0..len]);
        return self;
    }

    pub fn name(self: *const Row) [:0]const u16 {
        return std.mem.sliceTo(&self.label, 0);
    }
};

pub fn diskId(name: []const u16) ?u32 {
    var result: u32 = 0;
    for (name, 0..) |ch, i| {
        if (ch < '0' or ch > '9') return if (i > 0 and ch == ' ') result else null;
        result = std.math.mul(u32, result, 10) catch return null;
        result = std.math.add(u32, result, ch - '0') catch return null;
    }
    return if (name.len > 0) result else null;
}

pub const DiskMetric = enum { idle_percent, transfer_seconds };

pub fn activeTenths(idle: f64) ?u16 {
    if (!std.math.isFinite(idle) or idle < 0 or idle > 100) return null;
    return @intFromFloat(@round((100 - idle) * 10));
}

pub fn responseMicros(seconds: f64) ?u64 {
    const micros = seconds * std.time.us_per_s;
    if (!std.math.isFinite(micros) or micros < 0 or micros >= 0x1p64) return null;
    return @intFromFloat(@round(micros));
}

pub const Table = struct {
    pub const capacity = 128;

    rows: [capacity]Row = undefined,
    count: usize = 0,
    truncated: bool = false,

    pub fn add(self: *Table, row: Row) void {
        if (self.count == self.rows.len) {
            self.truncated = true;
            return;
        }
        self.rows[self.count] = row;
        self.count += 1;
    }

    pub fn addDisk(self: *Table, id: u32, label: []const u16, write: bool, speed: ?u64) void {
        for (self.rows[0..self.count]) |*row| {
            if (row.kind == .disk and row.id == id) {
                if (write) row.speed.second = speed else row.speed.first = speed;
                return;
            }
        }
        self.add(Row.init(.disk, id, label, if (write) .{ .second = speed } else .{ .first = speed }));
    }

    pub fn setDiskMetric(self: *Table, id: u32, metric: DiskMetric, value: f64) void {
        for (self.rows[0..self.count]) |*row| {
            if (row.kind != .disk or row.id != id) continue;
            switch (metric) {
                .idle_percent => row.active_tenths = activeTenths(value),
                .transfer_seconds => row.response_us = responseMicros(value),
            }
            return;
        }
    }

    pub fn items(self: *const Table) []const Row {
        return self.rows[0..self.count];
    }

    pub fn sort(self: *Table) void {
        std.sort.pdq(Row, self.rows[0..self.count], {}, lessThan);
    }

    fn lessThan(_: void, a: Row, b: Row) bool {
        if (a.kind != b.kind) return @backingInt(a.kind) < @backingInt(b.kind);
        return a.id < b.id;
    }
};

test "device rows sort by kind and identity, not enumeration order or label" {
    var table: Table = .{};
    table.add(Row.init(.network, 40, &.{'a'}, .{ .first = 9 }));
    table.add(Row.init(.disk, 9, &.{'c'}, .{}));
    table.add(Row.init(.network, 20, &.{'z'}, .{ .second = 3 }));
    table.sort();
    try std.testing.expectEqual(@as(u64, 9), table.items()[0].id);
    try std.testing.expectEqual(@as(u64, 20), table.items()[1].id);
    try std.testing.expectEqual(@as(?u64, 3), table.items()[1].speed.second);
    try std.testing.expectEqual(@as(u64, 40), table.items()[2].id);
}

test "device labels are terminated and do not split UTF-16 surrogate pairs" {
    var name: [129]u16 = undefined;
    @memset(&name, 'a');
    name[127] = 0xd83d;
    name[128] = 0xde00;
    var row = Row.init(.network, 1, &name, .{});
    try std.testing.expectEqual(@as(usize, 127), row.name().len);
    try std.testing.expectEqual(@as(u16, 0), row.name().ptr[127]);
}

test "device inventory signals capacity rather than overwriting entries" {
    var table: Table = .{};
    for (0..Table.capacity + 1) |i| table.add(Row.init(.network, i, &.{}, .{}));
    try std.testing.expectEqual(Table.capacity, table.items().len);
    try std.testing.expect(table.truncated);
    try std.testing.expectEqual(@as(u64, Table.capacity - 1), table.items()[Table.capacity - 1].id);
}

test "device disk join combines directions by numeric instance and excludes totals" {
    const wide = std.unicode.utf8ToUtf16LeStringLiteral;
    try std.testing.expectEqual(@as(?u32, 3), diskId(wide("3 X:")));
    try std.testing.expectEqual(@as(?u32, 8), diskId(wide("8")));
    try std.testing.expectEqual(@as(?u32, null), diskId(wide("_Total")));
    try std.testing.expectEqual(@as(?u32, null), diskId(wide("2#1")));
    try std.testing.expectEqual(@as(?u32, null), diskId(wide("4294967296")));
    var table: Table = .{};
    table.add(Row.init(.network, 3, wide("Ethernet"), .{ .first = 7 }));
    table.addDisk(3, wide("3 X:"), true, 0);
    table.addDisk(3, wide("3 X:"), false, 42);
    try std.testing.expectEqual(@as(usize, 2), table.items().len);
    try std.testing.expectEqual(rates.Pair{ .first = 42, .second = 0 }, table.items()[1].speed);
}

test "disk activity and transfer latency don't overwrite throughput or network rows" {
    var table: Table = .{};
    table.add(Row.init(.network, 7, &.{'n'}, .{ .first = 1024 }));
    table.add(Row.init(.disk, 7, &.{'d'}, .{ .second = 2048 }));
    table.setDiskMetric(7, .idle_percent, 87.5);
    table.setDiskMetric(7, .transfer_seconds, 0.002375);
    try std.testing.expectEqual(@as(?u16, 125), table.items()[1].active_tenths);
    try std.testing.expectEqual(@as(?u64, 2375), table.items()[1].response_us);
    try std.testing.expectEqual(@as(?u64, 2048), table.items()[1].speed.second);
    try std.testing.expectEqual(@as(?u64, null), table.items()[0].response_us);
    try std.testing.expectEqual(@as(?u16, 0), activeTenths(100));
    try std.testing.expectEqual(@as(?u64, 0), responseMicros(0));
    try std.testing.expect(activeTenths(100.01) == null);
    try std.testing.expect(responseMicros(std.math.inf(f64)) == null);
    try std.testing.expect(responseMicros(0x1p64) == null);
}

pub fn linkBits(raw: u64) ?u64 {
    return if (raw == 0 or raw == std.math.maxInt(u64)) null else raw;
}

pub fn formatLink(bits: ?u64, out: []u8) []const u8 {
    const value = bits orelse return "--";
    const names = [_][]const u8{ "b/s", "kb/s", "Mb/s", "Gb/s", "Tb/s", "Pb/s", "Eb/s" };
    var unit: usize = 0;
    var divisor: u64 = 1;
    while (unit + 1 < names.len and value / divisor >= 1000) : (unit += 1) divisor *= 1000;
    const tenth = (@as(u128, value % divisor) * 10) / divisor;
    return std.fmt.bufPrint(out, "{d}.{d} {s}", .{ value / divisor, tenth, names[unit] }) catch "?";
}

test "link rates use decimal bits and preserve missing values" {
    var buf: [32]u8 = undefined;
    try std.testing.expectEqualStrings("2.5 Gb/s", formatLink(linkBits(2_500_000_000), &buf));
    try std.testing.expectEqualStrings("54.0 Mb/s", formatLink(linkBits(54_000_000), &buf));
    try std.testing.expectEqualStrings("--", formatLink(linkBits(0), &buf));
    try std.testing.expectEqualStrings("--", formatLink(linkBits(std.math.maxInt(u64)), &buf));
}
