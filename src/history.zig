const std = @import("std");

pub const length = 60;

pub const Point = struct {
    cpu: ?u16,
    ram: ?u16,
    gpu: ?u16 = null,
    commit: ?u16 = null,
    disk: @import("rates.zig").Pair = .{},
    network: @import("rates.zig").Pair = .{},
};

pub const History = struct {
    data: [length]Point = undefined,
    next: usize = 0,
    count: usize = 0,

    pub fn push(self: *History, value: Point) void {
        self.data[self.next] = value;
        self.next = (self.next + 1) % length;
        self.count = @min(self.count + 1, length);
    }

    pub fn at(self: *const History, i: usize) Point {
        std.debug.assert(i < self.count);
        return self.data[(self.next + length - self.count + i) % length];
    }
};

test "history uses chronological samples and overwrites the oldest" {
    var h: History = .{};
    for (0..length + 3) |i| h.push(.{ .cpu = @intCast(i), .ram = null });
    try std.testing.expectEqual(length, h.count);
    try std.testing.expectEqual(@as(?u16, 3), h.at(0).cpu);
    try std.testing.expectEqual(@as(?u16, length + 2), h.at(length - 1).cpu);
}

test "history preserves missing metrics rather than reporting zero" {
    var h: History = .{};
    h.push(.{ .cpu = null, .ram = 0 });
    h.push(.{ .cpu = 1000, .ram = null });
    try std.testing.expectEqual(Point{ .cpu = null, .ram = 0 }, h.at(0));
    try std.testing.expectEqual(Point{ .cpu = 1000, .ram = null }, h.at(1));
}
