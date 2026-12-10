const std = @import("std");

pub const Placement = struct {
    x: i32,
    y: i32,
    width: i32,
};

pub const Navigation = struct {
    left: i32,
    right: i32,
    pitch: i32,
    spacing: i32,
    next: i32,
    y: i32,
    rows: i32 = 1,

    pub fn init(width: i32, gap: i32, y: i32, pitch: i32, spacing: i32) Navigation {
        return .{ .left = gap, .right = @max(gap + 1, width - gap), .pitch = pitch, .spacing = spacing, .next = gap, .y = y };
    }

    pub fn button(self: *Navigation, desired: i32) Placement {
        const width = @max(1, @min(desired, self.right - self.left));
        if (self.next != self.left and self.next + width > self.right) {
            self.next = self.left;
            self.y += self.pitch;
            self.rows += 1;
        }
        const position: Placement = .{ .x = self.next, .y = self.y, .width = width };
        self.next += width + self.spacing;
        return position;
    }

    pub fn bodyShift(self: Navigation) i32 {
        return (self.rows - 1) * self.pitch;
    }
};

test "navigation preserves a single row when controls fit" {
    var layout = Navigation.init(330, 12, 42, 37, 8);
    try std.testing.expectEqual(Placement{ .x = 12, .y = 42, .width = 96 }, layout.button(96));
    try std.testing.expectEqual(Placement{ .x = 116, .y = 42, .width = 110 }, layout.button(110));
    try std.testing.expectEqual(@as(i32, 0), layout.bodyShift());
}

test "navigation wraps inside bounds and shifts the page once per extra row" {
    var layout = Navigation.init(230, 12, 84, 74, 16);
    _ = layout.button(192);
    try std.testing.expectEqual(Placement{ .x = 12, .y = 158, .width = 206 }, layout.button(220));
    try std.testing.expectEqual(Placement{ .x = 12, .y = 232, .width = 192 }, layout.button(192));
    try std.testing.expectEqual(@as(i32, 148), layout.bodyShift());
}
