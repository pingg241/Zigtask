const std = @import("std");
const Column = @import("view.zig").Column;

pub const Speed = enum(u8) { high = 0, normal = 1, low = 2 };

pub const Preferences = struct {
    topmost: bool = false,
    pause_minimized: bool = false,
    hidden_columns: Column.Hidden = Column.default_hidden,
    speed: Speed = .normal,

    pub const encoded_size: usize = 7;
    const legacy_size: usize = 6;
    const signature = "ZTV";
    const version = 6;
    comptime {
        if (@bitSizeOf(Column.Hidden) > 14) @compileError("Update the versioned preference format for new process columns");
    }

    pub fn encode(self: Preferences) [encoded_size]u8 {
        const flags = (@as(u16, self.hidden_columns) << 2) |
            @as(u16, @intFromBool(self.topmost)) |
            (@as(u16, @intFromBool(self.pause_minimized)) << 1);
        return signature.* ++ [4]u8{ version, @truncate(flags), @truncate(flags >> 8), @backingInt(self.speed) };
    }

    pub fn decode(data: []const u8) ?Preferences {
        if (data.len < legacy_size or !std.mem.eql(u8, data[0..signature.len], signature)) return null;
        const legacy = data[3] < 4;
        if (data.len != (if (legacy) legacy_size else encoded_size)) return null;
        const flags: u16 = @as(u16, data[4]) | if (legacy) @as(u16, 0) else @as(u16, data[5]) << 8;
        const hidden: Column.Hidden = switch (data[3]) {
            1 => if (flags & 0xc0 == 0) @as(u4, @truncate(flags >> 2)) | Column.default_hidden else return null,
            2 => if (flags & 0x80 == 0) @as(u5, @truncate(flags >> 2)) | Column.cpu_time.bit() | Column.handles.bit() | Column.io_columns | Column.platform_columns else return null,
            3 => @as(u6, @truncate(flags >> 2)) | Column.handles.bit() | Column.io_columns | Column.platform_columns,
            4 => (std.math.cast(u7, flags >> 2) orelse return null) | Column.io_columns | Column.platform_columns,
            5 => (std.math.cast(u9, flags >> 2) orelse return null) | Column.platform_columns,
            version => std.math.cast(Column.Hidden, flags >> 2) orelse return null,
            else => return null,
        };
        const speed: Speed = switch (data[data.len - 1]) {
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
    const chosen = Preferences{ .topmost = true, .pause_minimized = true, .hidden_columns = 0b1111101, .speed = .low };
    try std.testing.expectEqual(chosen, Preferences.decode(&chosen.encode()).?);
}

test "view preferences reject truncated, future and invalid data" {
    try std.testing.expect(Preferences.decode("ZTV\x01\x00") == null);
    try std.testing.expect(Preferences.decode("ZTV\x01\x00\x00\x00") == null);
    try std.testing.expect(Preferences.decode("ZTV\x04\x00\x00") == null);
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

test "version 2 compatibility preserves visible parent PID and hides CPU time" {
    const migrated = Preferences.decode("ZTV\x02\x04\x01").?;
    try std.testing.expectEqual(Column.handles.bit() | Column.cpu_time.bit() | Column.cpu.bit() | Column.io_columns | Column.platform_columns, migrated.hidden_columns);
    try std.testing.expectEqual(migrated, Preferences.decode(&migrated.encode()).?);
    const parent_hidden = Preferences.decode("ZTV\x02\x44\x01").?;
    try std.testing.expectEqual(migrated.hidden_columns | Column.parent_pid.bit(), parent_hidden.hidden_columns);
}

test "version 3 preserves CPU time and hides the new Handles column" {
    const prefs = Preferences.decode("ZTV\x03\x05\x00").?;
    try std.testing.expect(prefs.topmost);
    try std.testing.expectEqual(Speed.high, prefs.speed);
    try std.testing.expectEqual(Column.cpu.bit() | Column.handles.bit() | Column.io_columns | Column.platform_columns, prefs.hidden_columns);
    try std.testing.expectEqual(prefs, Preferences.decode(&prefs.encode()).?);
    try std.testing.expect(Preferences.decode("ZTV\x04\x00\x02\x00") == null);
    try std.testing.expect(Preferences.decode("ZTV\x07\x00\x00\x00") == null);
}

test "version 4 retains earlier selections and adds hidden I/O rate columns" {
    const prefs = Preferences.decode("ZTV\x04\x04\x00\x01").?;
    try std.testing.expectEqual(Column.cpu.bit() | Column.io_columns | Column.platform_columns, prefs.hidden_columns);
    try std.testing.expectEqual(prefs, Preferences.decode(&prefs.encode()).?);
}

test "version 5 preserves visible I/O settings and hides new platform columns" {
    const prefs = Preferences.decode("ZTV\x05\x04\x00\x01").?;
    try std.testing.expectEqual(Column.cpu.bit() | Column.platform_columns, prefs.hidden_columns);
    try std.testing.expectEqual(prefs, Preferences.decode(&prefs.encode()).?);
}
