const std = @import("std");

pub const Pair = struct {
    first: ?u64 = null,
    second: ?u64 = null,
};

pub const Aggregate = struct {
    first: Channel = .{},
    second: Channel = .{},

    const Channel = struct {
        valid: usize = 0,
        value: u64 = 0,

        fn add(self: *Channel, speed: ?u64) void {
            self.value +|= speed orelse return;
            self.valid += 1;
        }

        fn total(self: Channel, expected: usize) ?u64 {
            return if (expected > 0 and self.valid == expected) self.value else null;
        }
    };

    pub fn add(self: *Aggregate, sample: Pair) void {
        self.first.add(sample.first);
        self.second.add(sample.second);
    }

    pub fn finish(self: Aggregate, devices: usize) Pair {
        return .{ .first = self.first.total(devices), .second = self.second.total(devices) };
    }
};

pub const Baseline = struct {
    time_ms: u64,
    first: u64,
    second: u64,

    pub fn rates(now: Baseline, old: Baseline) Pair {
        if (now.time_ms <= old.time_ms) return .{};
        const elapsed = now.time_ms - old.time_ms;
        return .{
            .first = rate(now.first, old.first, elapsed),
            .second = rate(now.second, old.second, elapsed),
        };
    }
};

fn rate(now: u64, old: u64, elapsed: u64) ?u64 {
    if (now < old) return null;
    const bytes: u128 = now - old;
    return @intCast(@min(bytes * 1000 / elapsed, std.math.maxInt(u64)));
}

pub fn format(value: ?u64, buf: []u8) []const u8 {
    const bytes = value orelse return "--";
    const units = [_][]const u8{ "B/s", "KiB/s", "MiB/s", "GiB/s", "TiB/s", "PiB/s", "EiB/s" };
    var divisor: u64 = 1;
    var unit: usize = 0;
    while (unit + 1 < units.len and bytes / divisor >= 1024) : (unit += 1) divisor *= 1024;
    return std.mem.print(buf, "{d}.{d} {s}", .{ bytes / divisor, @as(u64, @intCast(@as(u128, bytes % divisor) * 10 / divisor)), units[unit] }) catch "?";
}

test "throughput normalizes delayed samples and distinguishes idle" {
    const first: Baseline = .{ .time_ms = 1000, .first = 300, .second = 100 };
    const last: Baseline = .{ .time_ms = 2500, .first = 3300, .second = 100 };
    try std.testing.expectEqual(Pair{ .first = 2000, .second = 0 }, last.rates(first));
}

test "throughput handles counter resets separately and rejects invalid time" {
    const first: Baseline = .{ .time_ms = 1000, .first = 600, .second = 100 };
    const last: Baseline = .{ .time_ms = 2000, .first = 10, .second = 500 };
    try std.testing.expectEqual(Pair{ .second = 400 }, last.rates(first));
    try std.testing.expectEqual(Pair{}, first.rates(last));
    try std.testing.expectEqual(Pair{}, last.rates(last));
}

test "throughput saturates rather than overflowing" {
    const first: Baseline = .{ .time_ms = 0, .first = 0, .second = 0 };
    const last: Baseline = .{ .time_ms = 1, .first = std.math.maxInt(u64), .second = 0 };
    try std.testing.expectEqual(Pair{ .first = std.math.maxInt(u64), .second = 0 }, last.rates(first));
}

test "aggregate never presents a partial device total as complete" {
    var total: Aggregate = .{};
    try std.testing.expectEqual(Pair{}, total.finish(0));
    total.add(.{ .first = 20, .second = 0 });
    try std.testing.expectEqual(Pair{}, total.finish(2));
    total.add(.{ .first = 40 });
    try std.testing.expectEqual(Pair{ .first = 60 }, total.finish(2));
}

test "throughput format renders missing and idle separately with binary units" {
    var buf: [32]u8 = undefined;
    try std.testing.expectEqualStrings("--", format(null, &buf));
    try std.testing.expectEqualStrings("0.0 B/s", format(0, &buf));
    try std.testing.expectEqualStrings("1.5 KiB/s", format(1536, &buf));
}
