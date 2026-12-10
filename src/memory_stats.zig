const std = @import("std");
const model = @import("model.zig");

pub const Totals = struct {
    processes: u32,
    threads: u32,
    handles: u32,
};

pub const Bytes = struct {
    totals: Totals,
    commit_peak: ?u64,
    physical_total: ?u64,
    commit_used: ?u64,
    commit_limit: ?u64,
    available: ?u64,
    cache: ?u64,
    paged_pool: ?u64,
    nonpaged_pool: ?u64,

    pub fn percent(self: Bytes) ?u16 {
        return model.percent(self.commit_used orelse return null, self.commit_limit orelse return null);
    }
};

pub const Pages = struct {
    totals: Totals,
    commit_peak: u64,
    physical_total: u64,
    size: u64,
    commit_used: u64,
    commit_limit: u64,
    available: u64,
    cache: u64,
    paged_pool: u64,
    nonpaged_pool: u64,

    pub fn toBytes(self: Pages) ?Bytes {
        if (self.size == 0) return null;
        return .{
            .totals = self.totals,
            .commit_peak = toBytesField(self.commit_peak, self.size),
            .physical_total = toBytesField(self.physical_total, self.size),
            .commit_used = toBytesField(self.commit_used, self.size),
            .commit_limit = toBytesField(self.commit_limit, self.size),
            .available = toBytesField(self.available, self.size),
            .cache = toBytesField(self.cache, self.size),
            .paged_pool = toBytesField(self.paged_pool, self.size),
            .nonpaged_pool = toBytesField(self.nonpaged_pool, self.size),
        };
    }
};

fn toBytesField(count: u64, page_size: u64) ?u64 {
    return std.math.mul(u64, count, page_size) catch null;
}

test "memory counters keep system commit separate from available memory, cache and pools" {
    const p: Pages = .{ .totals = .{ .processes = 3, .threads = 10, .handles = 25 }, .commit_peak = 170, .physical_total = 111, .size = 4096, .commit_used = 100, .commit_limit = 400, .available = 73, .cache = 0, .paged_pool = 11, .nonpaged_pool = 31 };
    const b = p.toBytes().?;
    try std.testing.expectEqual(@as(?u64, 100 * 4096), b.commit_used);
    try std.testing.expectEqual(@as(?u64, 170 * 4096), b.commit_peak);
    try std.testing.expectEqual(@as(?u64, 111 * 4096), b.physical_total);
    try std.testing.expectEqual(p.totals, b.totals);
    try std.testing.expectEqual(@as(?u64, 73 * 4096), b.available);
    try std.testing.expectEqual(@as(?u64, 0), b.cache);
    try std.testing.expectEqual(@as(?u64, 11 * 4096), b.paged_pool);
    try std.testing.expectEqual(@as(?u16, 250), b.percent());
}

test "missing scale or field overflow is not reported as zero" {
    var p: Pages = .{ .totals = .{ .processes = 1, .threads = 2, .handles = 3 }, .commit_peak = 0, .physical_total = 0, .size = 0, .commit_used = 0, .commit_limit = 1, .available = 0, .cache = 0, .paged_pool = 0, .nonpaged_pool = 0 };
    try std.testing.expect(p.toBytes() == null);
    p.size = 4096;
    p.commit_limit = std.math.maxInt(u64);
    const b = p.toBytes().?;
    try std.testing.expectEqual(@as(?u64, null), b.commit_limit);
    try std.testing.expectEqual(@as(?u16, null), b.percent());
    try std.testing.expectEqual(@as(?u64, 0), b.commit_used);
}
