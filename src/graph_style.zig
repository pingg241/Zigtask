const std = @import("std");

pub const Palette = struct {
    primary: u32,
    secondary: u32,
    grid: u32,
    high_contrast: bool,
};

pub fn palette(contrast: bool, ink: u32, highlight: u32, shadow: u32) Palette {
    if (contrast) return .{ .primary = ink, .secondary = ink, .grid = ink, .high_contrast = true };
    return .{ .primary = highlight, .secondary = 0x2a5dc6, .grid = shadow, .high_contrast = false };
}

pub const Stroke = enum { solid, dashed };

pub fn stroke(contrast: bool, second: bool) Stroke {
    return if (contrast and second) .dashed else .solid;
}

test "high contrast traces and grid share the user's content foreground" {
    const p = palette(true, 0x44efff, 0x123456, 0x0a0b0c);
    try std.testing.expectEqual(Palette{ .primary = 0x44efff, .secondary = 0x44efff, .grid = 0x44efff, .high_contrast = true }, p);
    const normal = palette(false, 0, 0x123456, 0x0a0b0c);
    try std.testing.expectEqual(Palette{ .primary = 0x123456, .secondary = 0x2a5dc6, .grid = 0x0a0b0c, .high_contrast = false }, normal);
}

test "only the secondary contrast trace is dashed" {
    try std.testing.expectEqual(Stroke.solid, stroke(false, true));
    try std.testing.expectEqual(Stroke.solid, stroke(true, false));
    try std.testing.expectEqual(Stroke.dashed, stroke(true, true));
}
