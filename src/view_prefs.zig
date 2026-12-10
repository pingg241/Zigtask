const std = @import("std");
const Column = @import("view.zig").Column;

pub const Speed = enum(u8) { high = 0, normal = 1, low = 2 };

pub const Preferences = struct {
    topmost: bool = false,
    pause_minimized: bool = false,
    hidden_columns: Column.Hidden = Column.default_hidden,
    speed: Speed = .normal,

    pub const encoded_size = 6;
    const signature = "ZTV";
    const version = 2;
    comptime {
        if (@bitSizeOf(Column.Hidden) != 5) @compileError("Update the versioned preference format for new process columns");
    }

    pub fn encode(self: Preferences) [encoded_size]u8 {
        const flags = (@as(u8, self.hidden_columns) << 2) |
            @as(u8, @intFromBool(self.topmost)) |
            (@as(u8, @intFromBool(self.pause_minimized)) << 1);
        return signature.* ++ [3]u8{ version, flags, @backingInt(self.speed) };
    }

    pub fn decode(data: []const u8) ?Preferences {
        if (data.len != encoded_size or !std.mem.eql(u8, data[0..signature.len], signature)) return null;
        const flags = data[4];
        const hidden: Column.Hidden = switch (data[3]) {
            1 => if (flags & 0xc0 == 0) @as(u4, @truncate(flags >> 2)) | Column.default_hidden else return null,
            version => if (flags & 0x80 == 0) @truncate(flags >> 2) else return null,
            else => return null,
        };
        const speed: Speed = switch (data[5]) {
            0 => .high,
            1 => .normal,
            2 => .low,
            else => return null,
        };
        return .{
            .topmost = flags & 1 != 0,
            .pause_minimized = flags & 2 != 0,
            .hidden_columns = hidden,
            .speed = speed,
        };
    }
};

test "view preferences round trip defaults and all supported flags" {
    const defaults = Preferences{};
    try std.testing.expectEqual(defaults, Preferences.decode(&defaults.encode()).?);
    const chosen = Preferences{ .topmost = true, .pause_minimized = true, .hidden_columns = 0b11101, .speed = .low };
    try std.testing.expectEqual(chosen, Preferences.decode(&chosen.encode()).?);
}

test "view preferences reject truncated, future and invalid data" {
    try std.testing.expect(Preferences.decode("ZTV\x01\x00") == null);
    try std.testing.expect(Preferences.decode("ZTV\x01\x00\x00\x00") == null);
    try std.testing.expect(Preferences.decode("ZTV\x03\x00\x00") == null);
    try std.testing.expect(Preferences.decode("ZTV\x01\x80\x00") == null);
    try std.testing.expect(Preferences.decode("ZTV\x01\x00\x03") == null);
}

test "version 1 preferences preserve installed columns and hide the new column" {
    const migrated = Preferences.decode("ZTV\x01\x07\x02").?;
    try std.testing.expect(migrated.topmost and migrated.pause_minimized);
    try std.testing.expectEqual(Speed.low, migrated.speed);
    try std.testing.expectEqual(Column.default_hidden | Column.cpu.bit(), migrated.hidden_columns);
    try std.testing.expectEqual(migrated, Preferences.decode(&migrated.encode()).?);
    try std.testing.expect(Preferences.decode("ZTV\x02\x80\x00") == null);
}
