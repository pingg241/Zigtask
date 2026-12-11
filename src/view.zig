const std = @import("std");

pub const Column = enum(u8) {
    name,
    pid,
    cpu,
    memory,
    threads,
    private_commit,
    parent_pid,
    cpu_time,
    handles,
    io_read,
    io_write,
    machine,
    elevated,

    pub const titles = .{ "Process name", "PID", "CPU %", "Working set (MiB)", "Threads", "Private commit (MiB)", "Parent PID", "CPU time", "Handles", "Read I/O rate", "Write I/O rate", "Architecture", "Elevated" };
    pub const widths = [_]i32{ 220, 78, 82, 145, 84, 155, 104, 112, 92, 122, 122, 126, 92 };
    pub const count = @typeInfo(Column).@"enum".field_names.len;
    pub const fixed_count = 2;
    pub const Hidden = @Int(.unsigned, count - fixed_count);
    pub const io_columns = Column.io_read.bit() | Column.io_write.bit();
    pub const platform_columns = Column.machine.bit() | Column.elevated.bit();
    pub const default_hidden = Column.parent_pid.bit() | Column.cpu_time.bit() | Column.handles.bit() | io_columns | platform_columns;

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
            .cpu, .memory, .threads, .private_commit, .cpu_time, .handles, .io_read, .io_write, .elevated => true,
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

pub fn cpuDuration(ticks_100ns: u64) struct { hours: u64, minutes: u8, seconds: u8 } {
    const seconds = ticks_100ns / 10_000_000;
    return .{
        .hours = seconds / 3600,
        .minutes = @intCast(seconds / 60 % 60),
        .seconds = @intCast(seconds % 60),
    };
}

pub fn parsePid(term: []const u16) ?u32 {
    if (term.len == 0) return null;
    var num: u32 = 0;
    for (term) |ch| {
        if (ch < '0' or ch > '9') return null;
        num = std.math.mul(u32, num, 10) catch return null;
        num = std.math.add(u32, num, ch - '0') catch return null;
    }
    return num;
}

pub const ProcessQuery = struct {
    term: []const u16,
    pid: ?u32,
    exact_pid: bool,

    pub fn parse(term: []const u16) ProcessQuery {
        const exact = term.len >= 4 and
            term[0] | 0x20 == 'p' and term[1] | 0x20 == 'i' and term[2] | 0x20 == 'd' and term[3] == ':';
        return .{ .term = term, .pid = parsePid(if (exact) term[4..] else term), .exact_pid = exact };
    }

    pub fn matchesWithoutName(self: ProcessQuery, pid: u32) bool {
        return self.term.len == 0 or self.pid == pid;
    }
};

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
    try std.testing.expect(ProcessQuery.parse(w("42")).matchesWithoutName(42));
    try std.testing.expect(!ProcessQuery.parse(w("42")).matchesWithoutName(420));
    try std.testing.expect(!ProcessQuery.parse(w("4294967297")).matchesWithoutName(1));
    try std.testing.expect(!ProcessQuery.parse(w("x")).matchesWithoutName(1));
}

test "CPU time uses total hours without overflow or day wrapping" {
    const day_plus = cpuDuration((25 * 3600 + 4 * 60 + 7) * 10_000_000 + 9_999_999);
    try std.testing.expectEqual(@as(u64, 25), day_plus.hours);
    try std.testing.expectEqual(@as(u8, 4), day_plus.minutes);
    try std.testing.expectEqual(@as(u8, 7), day_plus.seconds);
    try std.testing.expectEqual(@as(u64, 0), cpuDuration(9_999_999).hours);
    try std.testing.expectEqual(@as(u64, 512409557), cpuDuration(std.math.maxInt(u64)).hours);
}

test "explicit PID filter distinguishes malformed input and preserves ordinary name queries" {
    const w = std.unicode.utf8ToUtf16LeStringLiteral;
    try std.testing.expect(!ProcessQuery.parse(w("42")).exact_pid);
    try std.testing.expectEqual(@as(?u32, 42), ProcessQuery.parse(w("42")).pid);
    const exact = ProcessQuery.parse(w("PiD:42"));
    try std.testing.expect(exact.exact_pid and exact.matchesWithoutName(42));
    try std.testing.expect(!exact.matchesWithoutName(420));
    try std.testing.expect(ProcessQuery.parse(w("")).matchesWithoutName(99));
    for ([_][]const u16{ w("pid:"), w("pid: 42"), w("pid:4294967296"), w("pid:-1"), w("pid:x") }) |invalid| {
        const query = ProcessQuery.parse(invalid);
        try std.testing.expect(query.exact_pid and query.pid == null);
    }
}
