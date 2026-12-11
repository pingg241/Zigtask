const std = @import("std");
const rates = @import("rates.zig");
const Identity = @import("model.zig").Identity;

pub const Counts = struct { read: u64, written: u64 };
pub const Point = struct { counts: Counts, tick_ms: u64, id: Identity };

pub fn delta(now: Point, old: Point) rates.Pair {
    if (!now.id.same(old.id) or now.tick_ms <= old.tick_ms or now.tick_ms - old.tick_ms > 5_000) return .{};
    const current: rates.Baseline = .{ .time_ms = now.tick_ms, .first = now.counts.read, .second = now.counts.written };
    return current.rates(.{ .time_ms = old.tick_ms, .first = old.counts.read, .second = old.counts.written });
}

test "process rate rejects recycled identities and missed samples; keeps quiet distinct from counter reset" {
    const old: Point = .{ .counts = .{ .read = 100, .written = 200 }, .tick_ms = 1000, .id = .{ .pid = 12, .born = 4 } };
    var now = old;
    now.tick_ms += 500;
    now.counts.written += 4096;
    try std.testing.expectEqual(rates.Pair{ .first = 0, .second = 8192 }, delta(now, old));
    now.counts.read = 10;
    try std.testing.expectEqual(rates.Pair{ .second = 8192 }, delta(now, old));
    now.id.born += 1;
    try std.testing.expectEqual(rates.Pair{}, delta(now, old));
    now.id = old.id;
    now.tick_ms += 5000;
    try std.testing.expectEqual(rates.Pair{}, delta(now, old));
}
