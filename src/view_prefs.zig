const std = @import("std");

pub const Speed = enum(u8) { high = 0, normal = 1, low = 2 };

pub const Preferences = struct {
    topmost: bool = false,
    pause_minimized: bool = false,
    hidden_columns: u4 = 0,
    speed: Speed = .normal,

    pub const encoded_size = 6;
    const prefix = "ZTV\x01";

    pub fn encode(self: Preferences) [encoded_size]u8 {
        const flags = (@as(u8, self.hidden_columns) << 2) |
            @as(u8, @intFromBool(self.topmost)) |
            (@as(u8, @intFromBool(self.pause_minimized)) << 1);
        return prefix.* ++ [2]u8{ flags, @backingInt(self.speed) };
    }

    pub fn decode(data: []const u8) ?Preferences {
        if (data.len != encoded_size or !std.mem.eql(u8, data[0..prefix.len], prefix)) return null;
        const flags = data[4];
        if (flags & 0xc0 != 0) return null;
        const speed: Speed = switch (data[5]) {
            0 => .high,
            1 => .normal,
            2 => .low,
            else => return null,
        };
        return .{
            .topmost = flags & 1 != 0,
            .pause_minimized = flags & 2 != 0,
            .hidden_columns = @truncate(flags >> 2),
            .speed = speed,
        };
    }
};

test "view preferences round trip defaults and all supported flags" {
    const defaults = Preferences{};
    try std.testing.expectEqual(defaults, Preferences.decode(&defaults.encode()).?);
    const chosen = Preferences{ .topmost = true, .pause_minimized = true, .hidden_columns = 0b1101, .speed = .low };
    try std.testing.expectEqual(chosen, Preferences.decode(&chosen.encode()).?);
}

test "view preferences reject truncated, future and invalid data" {
    try std.testing.expect(Preferences.decode("ZTV\x01\x00") == null);
    try std.testing.expect(Preferences.decode("ZTV\x01\x00\x00\x00") == null);
    try std.testing.expect(Preferences.decode("ZTV\x02\x00\x00") == null);
    try std.testing.expect(Preferences.decode("ZTV\x01\x80\x00") == null);
    try std.testing.expect(Preferences.decode("ZTV\x01\x00\x03") == null);
}
