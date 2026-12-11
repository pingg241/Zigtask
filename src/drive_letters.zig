const std = @import("std");

pub const Letters = struct {
    matched: u26 = 0,
    complete: bool = false,

    pub fn contains(self: Letters, index: u5) bool {
        return index < 26 and self.matched & (@as(u26, 1) << index) != 0;
    }

    pub fn add(self: *Letters, index: u5) void {
        if (index < 26) self.matched |= @as(u26, 1) << index;
    }

    pub fn fmt(self: Letters, out: []u8) []const u8 {
        if (self.matched == 0) return if (self.complete) "none" else "unavailable";
        var at: usize = 0;
        var shown: u5 = 0;
        const cap = 5;
        for (0..26) |i| {
            if (!self.contains(@intCast(i))) continue;
            const suffix = if (shown == 0) "" else ", ";
            const text = if (shown == cap)
                std.mem.print(out[at..], " +{d}", .{@popCount(self.matched) - shown}) catch return "unavailable"
            else
                std.mem.print(out[at..], "{s}{c}:", .{ suffix, @as(u8, @intCast('A' + i)) }) catch return "unavailable";
            at += text.len;
            if (shown == cap) break;
            shown += 1;
        }
        if (!self.complete) {
            const suffix = " (partial)";
            if (out.len - at < suffix.len) return "unavailable";
            @memcpy(out[at..][0..suffix.len], suffix);
            at += suffix.len;
        }
        return out[0..at];
    }
};

test "mounted letters differentiate no match, unknown, and incomplete results" {
    var out: [80]u8 = undefined;
    var value: Letters = .{};
    try std.testing.expectEqualStrings("unavailable", value.fmt(&out));
    value.complete = true;
    try std.testing.expectEqualStrings("none", value.fmt(&out));
    value.complete = false;
    value.add(2);
    value.add(5);
    value.add(5);
    try std.testing.expectEqualStrings("C:, F: (partial)", value.fmt(&out));
    for (6..10) |i| value.add(@intCast(i));
    try std.testing.expectEqualStrings("C:, F:, G:, H:, I: +1 (partial)", value.fmt(&out));
}
