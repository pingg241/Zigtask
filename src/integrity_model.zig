const std = @import("std");

// A mandatory integrity SID has issuer S-1-16 and only the level RID.
pub fn ridFromSid(bytes: []const u8) ?u32 {
    if (bytes.len < 12 or bytes[0] != 1 or bytes[1] != 1 or
        !std.mem.eql(u8, bytes[2..8], &.{ 0, 0, 0, 0, 0, 16 })) return null;
    return std.mem.readInt(u32, bytes[8..12], .little);
}

pub fn exactName(rid: u32) []const u8 {
    return switch (rid) {
        0x0000 => "Untrusted",
        0x1000 => "Low",
        0x2000 => "Medium",
        0x2100 => "Medium plus",
        0x3000 => "High",
        0x4000 => "System",
        0x5000 => "Protected",
        else => "Custom or unrecognized",
    };
}

test "integrity requires a bounded mandatory label and exact well-known RID" {
    const low = [_]u8{ 1, 1, 0, 0, 0, 0, 0, 16, 0, 16, 0, 0 };
    try std.testing.expectEqual(@as(?u32, 0x1000), ridFromSid(&low));
    try std.testing.expectEqualStrings("Low", exactName(ridFromSid(&low).?));
    try std.testing.expectEqualStrings("Custom or unrecognized", exactName(0x2010));
    try std.testing.expect(ridFromSid(low[0..11]) == null);
    var foreign = low;
    foreign[7] = 5;
    try std.testing.expect(ridFromSid(&foreign) == null);
    foreign = low;
    foreign[1] = 2;
    try std.testing.expect(ridFromSid(&foreign) == null);
}
