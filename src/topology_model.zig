const std = @import("std");

/// A Windows topology response is a sequence of variable-length records.
pub fn countRecords(bytes: []const u8, relationship: u32, min_size: usize) ?u32 {
    if (bytes.len == 0 or min_size < 8) return null;
    var remaining = bytes;
    var count: u32 = 0;
    while (remaining.len >= min_size) {
        const kind = std.mem.readInt(u32, remaining[0..4], .little);
        const size: usize = std.mem.readInt(u32, remaining[4..8], .little);
        if (kind != relationship or size < min_size or size > remaining.len) return null;
        remaining = remaining[size..];
        count += 1;
    }
    return if (remaining.len == 0) count else null;
}

test "processor topology counts variable length records" {
    const bytes = [_]u8{ 3, 0, 0, 0, 9, 0, 0, 0, 7, 3, 0, 0, 0, 8, 0, 0, 0 };
    try std.testing.expectEqual(@as(?u32, 2), countRecords(&bytes, 3, 8));
    try std.testing.expectEqual(@as(?u32, 1), countRecords(bytes[0..9], 3, 8));
}

test "processor topology refuses unexpected types and partial records" {
    const bytes = [_]u8{ 3, 0, 0, 0, 9, 0, 0, 0, 7 };
    try std.testing.expect(countRecords(&bytes, 4, 8) == null);
    try std.testing.expect(countRecords(bytes[0..8], 3, 8) == null);
    try std.testing.expect(countRecords(&bytes, 3, 10) == null);
    try std.testing.expect(countRecords(&.{ 3, 0, 0, 0, 0, 0, 0, 0 }, 3, 8) == null);
}
