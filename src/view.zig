const std = @import("std");

pub const Column = enum(u8) {
    name,
    pid,
    cpu,
    memory,
    threads,
    private_commit,
    parent_pid,

    pub const titles = .{ "Process name", "PID", "CPU %", "Working set (MiB)", "Threads", "Private commit (MiB)", "Parent PID" };
    pub const widths = [_]i32{ 220, 78, 82, 145, 84, 155, 104 };
    pub const count = @typeInfo(Column).@"enum".field_names.len;
    pub const fixed_count = 2;
    pub const Hidden = @Int(.unsigned, count - fixed_count);
    pub const default_hidden = Column.parent_pid.bit();

    pub fn bit(self: Column) Hidden {
        const shift = @backingInt(self);
        return if (shift < fixed_count) 0 else @as(Hidden, 1) << @intCast(shift - fixed_count);
    }
};
pub const Sort = struct {
    column: Column = .name,
    descending: bool = false,

    pub fn click(self: *Sort, column: Column) void {
        self.descending = if (self.column == column) !self.descending else switch (column) {
            .cpu, .memory, .threads, .private_commit => true,
            else => false,
        };
        self.column = column;
    }

    pub fn precedes(self: Sort, order: std.math.Order, a_pid: u32, b_pid: u32) bool {
        if (order == .eq) return a_pid < b_pid;
        return if (self.descending) order == .gt else order == .lt;
    }
};

pub fn metricLess(sort: Sort, a: anytype, b: @TypeOf(a), a_pid: u32, b_pid: u32) bool {
    if (a == null or b == null) return if (a == null and b == null) a_pid < b_pid else a != null;
    return sort.precedes(std.math.order(a.?, b.?), a_pid, b_pid);
}

pub fn pidMatches(pid: u32, term: []const u16) bool {
    if (term.len == 0) return true;
    var num: u32 = 0;
    for (term) |ch| {
        if (ch < '0' or ch > '9') return false;
        num = std.math.mul(u32, num, 10) catch return false;
        num = std.math.add(u32, num, ch - '0') catch return false;
    }
    return num == pid;
}

test "numeric sort puts missing last both ways and uses deterministic ties" {
    var sort = Sort{};
    sort.click(.cpu);
    try std.testing.expect(sort.descending);
    for (0..2) |_| {
        try std.testing.expect(metricLess(sort, @as(?u16, 0), null, 42, 1));
        try std.testing.expect(!metricLess(sort, @as(?u16, null), 5, 1, 42));
        try std.testing.expect(metricLess(sort, @as(?u16, 5), 5, 10, 11));
        sort.click(.cpu);
    }
}

test "private commit defaults to descending then toggles" {
    var sort: Sort = .{};
    sort.click(.private_commit);
    try std.testing.expect(sort.descending);
    sort.click(.private_commit);
    try std.testing.expect(!sort.descending);
}

test "PID filter is exact and handles invalid and overflowing input" {
    const w = std.unicode.utf8ToUtf16LeStringLiteral;
    try std.testing.expect(pidMatches(42, w("42")));
    try std.testing.expect(!pidMatches(420, w("42")));
    try std.testing.expect(!pidMatches(1, w("4294967297")));
    try std.testing.expect(!pidMatches(1, w("x")));
}
