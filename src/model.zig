const std = @import("std");

pub const Identity = struct {
    pid: u32,
    born: u64,

    pub fn same(a: Identity, b: Identity) bool {
        return a.born != 0 and a.born == b.born and a.pid == b.pid;
    }
};

// Tenths of a percent of whole-machine CPU capacity.
pub fn percent(work: u64, capacity: u64) ?u16 {
    if (capacity == 0) return null;
    return @intCast(@min(@as(u128, work) * 1000 / capacity, 1000));
}

pub const Counters = struct {
    id: Identity,
    work: u64,

    pub fn delta(now: Counters, before: Counters, capacity: u64) ?u16 {
        if (!now.id.same(before.id) or now.work < before.work) return null;
        return percent(now.work - before.work, capacity);
    }
};

pub const SystemTime = struct {
    total: u64,
    idle: u64,

    pub fn capacity(now: SystemTime, old: SystemTime) ?u64 {
        if (now.total <= old.total) return null;
        return now.total - old.total;
    }

    pub fn usage(now: SystemTime, old: SystemTime) ?u16 {
        const span = now.capacity(old) orelse return null;
        if (now.idle < old.idle or now.idle - old.idle > span) return null;
        return percent(span - (now.idle - old.idle), span);
    }
};

test "interval uses creation time and rejects reused or inaccessible PIDs" {
    const old = Counters{ .id = .{ .pid = 4, .born = 8 }, .work = 30 };
    var now = old;
    now.work += 50;
    try std.testing.expectEqual(@as(?u16, 125), now.delta(old, 400));
    now.id.born += 1;
    try std.testing.expectEqual(null, now.delta(old, 400));
    now.id.born = 0;
    try std.testing.expectEqual(null, now.delta(now, 400));
}

test "invalid and saturated CPU observations" {
    try std.testing.expectEqual(null, percent(0, 0));
    try std.testing.expectEqual(@as(?u16, 1000), percent(std.math.maxInt(u64), 1));
    const old = SystemTime{ .total = 500, .idle = 100 };
    try std.testing.expectEqual(null, old.usage(old));
    try std.testing.expectEqual(@as(?u16, 750), (SystemTime{ .total = 900, .idle = 200 }).usage(old));
    try std.testing.expectEqual(null, (SystemTime{ .total = 501, .idle = 102 }).usage(old));
}
