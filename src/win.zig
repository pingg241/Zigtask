const std = @import("std");
pub const c = @cImport(@cInclude("win.h"));
pub const wide = std.unicode.utf8ToUtf16LeStringLiteral;

pub fn ticks(time: c.FILETIME) u64 {
    return (@as(u64, time.dwHighDateTime) << 32) | time.dwLowDateTime;
}

pub fn decimal(comptime format: []const u8, args: anytype, out: []u16) [:0]const u16 {
    var buf: [256]u8 = undefined;
    const s = std.fmt.bufPrint(&buf, format, args) catch return wide("?");
    if (out.len <= s.len) return wide("?");
    for (s, 0..) |ch, i| out[i] = ch;
    out[s.len] = 0;
    return out[0..s.len :0];
}
