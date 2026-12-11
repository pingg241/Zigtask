const std = @import("std");

pub fn micros(start: i64, finish: i64, ticks_per_second: i64) ?u64 {
    if (start < 0 or finish < start or ticks_per_second <= 0) return null;
    const elapsed: u128 = @intCast(finish - start);
    const rate: u128 = @intCast(ticks_per_second);
    return std.math.cast(u64, elapsed * 1_000_000 / rate);
}

pub const Summary = struct {
    median: u64,
    p95: u64,
    max: u64,
};

pub fn summarize(samples: []u64) ?Summary {
    if (samples.len < 2 or samples.len > 64) return null;
    std.sort.pdq(u64, samples, {}, std.sort.asc(u64));
    const median = if (samples.len % 2 != 0) samples[samples.len / 2] else blk: {
        const a = samples[samples.len / 2 - 1];
        const b = samples[samples.len / 2];
        break :blk a + (b - a) / 2;
    };
    const p95 = (samples.len * 95 + 99) / 100 - 1;
    return .{ .median = median, .p95 = samples[p95], .max = samples[samples.len - 1] };
}

test "counter conversion distinguishes invalid clocks and preserves microseconds" {
    try std.testing.expectEqual(@as(?u64, 170), micros(100, 1800, 10_000_000));
    try std.testing.expectEqual(@as(?u64, 0), micros(1, 1, 1));
    try std.testing.expect(micros(9, 8, 100) == null);
    try std.testing.expect(micros(0, 1, 0) == null);
    try std.testing.expect(micros(0, std.math.maxInt(i64), 1) == null);
}

test "summary keeps the bounded median and nearest-rank tail" {
    var samples = [_]u64{ 90, 30, 10, 50 };
    const info = summarize(&samples).?;
    try std.testing.expectEqual(Summary{ .median = 40, .p95 = 90, .max = 90 }, info);
    try std.testing.expect(summarize(samples[0..1]) == null);
}
