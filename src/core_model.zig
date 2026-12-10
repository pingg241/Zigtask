const std = @import("std");

pub const Identity = struct { group: u16, logical: u16 };
pub const Row = struct { id: Identity, used: ?u16 };

pub const Table = struct {
    pub const limit = 1024;
    rows: [limit]Row = undefined,
    count: usize = 0,
    state: enum { initial, warming_up, unavailable, measured } = .initial,
    truncated: bool = false,

    pub fn add(self: *Table, row: Row) void {
        if (self.count == self.rows.len) {
            self.truncated = true;
            return;
        }
        self.rows[self.count] = row;
        self.count += 1;
    }

    pub fn items(self: *const Table) []const Row {
        return self.rows[0..self.count];
    }

    pub fn sort(self: *Table) void {
        std.sort.pdq(Row, self.rows[0..self.count], {}, struct {
            fn less(_: void, a: Row, b: Row) bool {
                return if (a.id.group == b.id.group) a.id.logical < b.id.logical else a.id.group < b.id.group;
            }
        }.less);
    }
};

pub fn split(raw: []const u16) ?Identity {
    const at = std.mem.indexOfScalar(u16, raw, ',') orelse return null;
    const group = decimal(raw[0..at]) orelse return null;
    const logical = decimal(raw[at + 1 ..]) orelse return null;
    return .{ .group = group, .logical = logical };
}

fn decimal(chars: []const u16) ?u16 {
    if (chars.len == 0) return null;
    var value: u16 = 0;
    for (chars) |ch| {
        if (ch < '0' or ch > '9') return null;
        value = std.math.mul(u16, value, 10) catch return null;
        value = std.math.add(u16, value, ch - '0') catch return null;
    }
    return value;
}

pub fn percent(value: ?f64) ?u16 {
    const v = value orelse return null;
    if (!std.math.isFinite(v) or v < 0) return null;
    return @intFromFloat(@round(@min(v, 100) * 10));
}

test "logical CPU counter instance keeps group identity and excludes aggregate labels" {
    const w = std.unicode.utf8ToUtf16LeStringLiteral;
    try std.testing.expectEqual(Identity{ .group = 1, .logical = 0 }, split(w("1,0")).?);
    try std.testing.expectEqual(Identity{ .group = 0, .logical = 63 }, split(w("0,63")).?);
    try std.testing.expect(split(w("0,_Total")) == null);
    try std.testing.expect(split(w("_Total")) == null);
    try std.testing.expect(split(w("0,65536")) == null);
    try std.testing.expect(split(w("0,0,1")) == null);
}

test "logical CPU usage preserves idle and missing separately" {
    try std.testing.expectEqual(@as(?u16, 0), percent(0));
    try std.testing.expectEqual(@as(?u16, 1000), percent(100.1));
    try std.testing.expectEqual(@as(?u16, null), percent(null));
    try std.testing.expectEqual(@as(?u16, null), percent(-1));
    try std.testing.expectEqual(@as(?u16, null), percent(std.math.nan(f64)));
}
