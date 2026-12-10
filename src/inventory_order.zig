const std = @import("std");
const services = @import("service_model.zig");
const startup = @import("startup_model.zig");
const sessions = @import("session_model.zig");
const text = @import("inventory_text.zig");
const apps = @import("app_model.zig");

pub const ServiceColumn = enum(u8) { key, display, state, pid };
pub const StartupColumn = enum(u8) { name, source, command };
pub const UserColumn = enum(u8) { user, domain, station, state, id, sampled, cpu, working_set, private_commit };
pub const AppColumn = enum(u8) { title, name, pid_or_count, windows, cpu, working_set, history_work, peak_memory };
pub const AppSort = Sort(AppColumn);
pub const UserSort = Sort(UserColumn);
pub const ServiceSort = Sort(ServiceColumn);
pub const StartupSort = Sort(StartupColumn);

pub fn Sort(comptime Column: type) type {
    return struct {
        column: Column,
        descending: bool = false,

        pub fn click(current: ?@This(), column: Column) @This() {
            if (current) |old| {
                if (old.column == column) return .{ .column = column, .descending = !old.descending };
            }
            return .{ .column = column };
        }
    };
}

const TextOrder = *const fn ([]const u16, []const u16) std.math.Order;

fn orderKnown(order: std.math.Order, descending: bool, a: u16, b: u16) bool {
    if (order == .eq) return a < b;
    return if (descending) order == .gt else order == .lt;
}

fn orderOptional(a: anytype, b: @TypeOf(a), i: u16, j: u16) ?bool {
    if (a == null or b == null) return if (a == null and b == null) i < j else a != null;
    return null;
}

pub fn serviceIndexes(rows: []const services.Row, indexes: []u16, sort: ServiceSort, comparator: TextOrder) void {
    const Context = struct {
        rows: []const services.Row,
        sort: ServiceSort,
        cmp: TextOrder,

        fn less(self: @This(), i: u16, j: u16) bool {
            const a, const b = .{ &self.rows[i], &self.rows[j] };
            const order = switch (self.sort.column) {
                .key => self.cmp(a.key.get(), b.key.get()),
                .display => self.cmp(a.display.get(), b.display.get()),
                .state => blk: {
                    const av = if (a.state == .unknown) null else a.state;
                    const bv = if (b.state == .unknown) null else b.state;
                    if (orderOptional(av, bv, i, j)) |result| return result;
                    break :blk self.cmp(text.serviceState(a.state), text.serviceState(b.state));
                },
                .pid => blk: {
                    if (orderOptional(a.pid, b.pid, i, j)) |result| return result;
                    break :blk std.math.order(a.pid.?, b.pid.?);
                },
            };
            return orderKnown(order, self.sort.descending, i, j);
        }
    };
    std.sort.pdq(u16, indexes, Context{ .rows = rows, .sort = sort, .cmp = comparator }, Context.less);
}

pub fn startupIndexes(rows: []const startup.Row, indexes: []u16, sort: StartupSort, comparator: TextOrder) void {
    const Context = struct {
        rows: []const startup.Row,
        sort: StartupSort,
        cmp: TextOrder,

        fn less(self: @This(), i: u16, j: u16) bool {
            const a, const b = .{ &self.rows[i], &self.rows[j] };
            const order = switch (self.sort.column) {
                .name => self.cmp(a.name.get(), b.name.get()),
                .source => self.cmp(text.startupSourceName(a.source), text.startupSourceName(b.source)),
                .command => blk: {
                    const av = a.target.get();
                    const bv = b.target.get();
                    if (av.len == 0 or bv.len == 0) return if (av.len == 0 and bv.len == 0) i < j else av.len > 0;
                    break :blk self.cmp(av, bv);
                },
            };
            return orderKnown(order, self.sort.descending, i, j);
        }
    };
    std.sort.pdq(u16, indexes, Context{ .rows = rows, .sort = sort, .cmp = comparator }, Context.less);
}

pub fn userIndexes(rows: []const sessions.Row, indexes: []u16, sort: UserSort, cpu_available: bool, comparator: TextOrder) void {
    const Context = struct {
        rows: []const sessions.Row,
        sort: UserSort,
        cmp: TextOrder,
        cpu_available: bool,

        fn optionalText(self: @This(), a: []const u16, b: []const u16, i: u16, j: u16) bool {
            if (orderOptional(if (a.len == 0) null else a, if (b.len == 0) null else b, i, j)) |result| return result;
            return orderKnown(self.cmp(a, b), self.sort.descending, i, j);
        }

        fn numeric(self: @This(), a: ?u64, b: ?u64, i: u16, j: u16) bool {
            if (orderOptional(a, b, i, j)) |result| return result;
            return orderKnown(std.math.order(a.?, b.?), self.sort.descending, i, j);
        }

        fn subtotal(m: sessions.Resources.Subtotal) ?u64 {
            return if (m.contributors == 0) null else m.value;
        }

        fn less(self: @This(), i: u16, j: u16) bool {
            const a, const b = .{ &self.rows[i], &self.rows[j] };
            return switch (self.sort.column) {
                .user => self.optionalText(a.user.get(), b.user.get(), i, j),
                .domain => self.optionalText(a.domain.get(), b.domain.get(), i, j),
                .station => self.optionalText(a.station.get(), b.station.get(), i, j),
                .state => self.optionalText(text.sessionState(a.state), text.sessionState(b.state), i, j),
                .id => self.numeric(a.id, b.id, i, j),
                .sampled => self.numeric(a.resources.count, b.resources.count, i, j),
                .cpu => self.numeric(if (self.cpu_available) subtotal(a.resources.cpu) else null, if (self.cpu_available) subtotal(b.resources.cpu) else null, i, j),
                .working_set => self.numeric(subtotal(a.resources.working_set), subtotal(b.resources.working_set), i, j),
                .private_commit => self.numeric(subtotal(a.resources.private_commit), subtotal(b.resources.private_commit), i, j),
            };
        }
    };
    std.sort.pdq(u16, indexes, Context{ .rows = rows, .sort = sort, .cmp = comparator, .cpu_available = cpu_available }, Context.less);
}

pub fn appIndexes(table: *const apps.Table, indexes: []u16, grouped: bool, history_current: bool, sort: AppSort, comparator: TextOrder) void {
    const Ctx = struct {
        table: *const apps.Table,
        grouped: bool,
        history_current: bool,
        sort: AppSort,
        cmp: TextOrder,

        const Key = union(enum) { text: []const u16, metric: ?u64 };

        fn key(self: @This(), index: u16) Key {
            const group = if (self.grouped) &self.table.groups[index] else null;
            const row = &self.table.items()[if (group) |g| g.first else index];
            const totals = if (group) |g| g.totals else row.totals;
            return switch (self.sort.column) {
                .title => .{ .text = row.title.get() },
                .name => .{ .text = if (group != null and row.app_id.get().len != 0) row.app_id.get() else row.process.get() },
                .pid_or_count => .{ .metric = if (group) |g| g.processes else row.identity.pid },
                .windows => .{ .metric = if (group) |g| g.windows else row.windows },
                .cpu => .{ .metric = if (if (group) |g| g.cpu else row.cpu) |value| value else null },
                .working_set => .{ .metric = if (group) |g| g.memory else row.memory },
                .history_work => .{ .metric = if (self.history_current) totals.work else null },
                .peak_memory => .{ .metric = if (self.history_current) totals.peak_memory else null },
            };
        }

        fn less(self: @This(), i: u16, j: u16) bool {
            const a, const b = .{ self.key(i), self.key(j) };
            const ordering = switch (a) {
                .text => |v| blk: {
                    const other = b.text;
                    if (v.len == 0 or other.len == 0) return if (v.len == 0 and other.len == 0) i < j else v.len > 0;
                    break :blk self.cmp(v, other);
                },
                .metric => |v| blk: {
                    if (orderOptional(v, b.metric, i, j)) |result| return result;
                    break :blk std.math.order(v.?, b.metric.?);
                },
            };
            return orderKnown(ordering, self.sort.descending, i, j);
        }
    };
    std.sort.pdq(u16, indexes, Ctx{
        .table = table,
        .grouped = grouped,
        .history_current = history_current,
        .sort = sort,
        .cmp = comparator,
    }, Ctx.less);
}

test "application sorting uses visible group metrics and missing values stay last" {
    const w = std.unicode.utf8ToUtf16LeStringLiteral;
    var table: apps.Table = .{};
    try std.testing.expect(table.add(.{ .pid = 50, .born = 2 }, w("B"), w("host.exe"), null, 12, w("Family!B")));
    try std.testing.expect(table.add(.{ .pid = 60, .born = 2 }, w("A"), w("host.exe"), 42, 12, w("Family!A")));
    try std.testing.expect(table.add(.{ .pid = 77, .born = 2 }, w("A2"), w("host.exe"), 10, 14, w("Family!A")));
    try std.testing.expect(table.add(.{ .pid = 82, .born = 2 }, w("C"), w("standalone.exe"), 44, 15, &.{}));
    table.group();
    var indexes = [_]u16{ 0, 1, 2, 3 };
    appIndexes(&table, &indexes, false, true, .{ .column = .cpu, .descending = true }, ordinalFixture);
    try std.testing.expectEqualSlices(u16, &.{ 3, 1, 2, 0 }, &indexes);
    var groups = [_]u16{ 0, 1, 2 };
    appIndexes(&table, &groups, true, true, .{ .column = .cpu, .descending = true }, ordinalFixture);
    try std.testing.expectEqualSlices(u16, &.{ 1, 2, 0 }, &groups);
    table.groups[0].totals.work = 100;
    table.groups[2].totals.work = 200;
    appIndexes(&table, &groups, true, true, .{ .column = .history_work }, ordinalFixture);
    try std.testing.expectEqualSlices(u16, &.{ 0, 2, 1 }, &groups);
    appIndexes(&table, &groups, true, false, .{ .column = .history_work }, ordinalFixture);
    try std.testing.expectEqualSlices(u16, &.{ 0, 1, 2 }, &groups);
}

fn ordinalFixture(a: []const u16, b: []const u16) std.math.Order {
    return std.mem.order(u16, a, b);
}

test "inventory column clicks reverse the active column and reset direction for a new one" {
    const a = ServiceSort.click(null, .pid);
    const b = ServiceSort.click(a, .pid);
    const c = ServiceSort.click(b, .display);
    try std.testing.expect(!a.descending and b.descending and !c.descending and c.column == .display);
}

test "service PID sorting keeps missing last and ties stable in both directions" {
    const rows = [_]services.Row{
        .{ .key_complete = true, .state = .stopped, .pid = null },
        .{ .key_complete = true, .state = .running, .pid = 20 },
        .{ .key_complete = true, .state = .running, .pid = 10 },
        .{ .key_complete = true, .state = .running, .pid = 20 },
    };
    var indexes = [_]u16{ 3, 0, 2, 1 };
    serviceIndexes(&rows, &indexes, .{ .column = .pid }, ordinalFixture);
    try std.testing.expectEqualSlices(u16, &.{ 2, 1, 3, 0 }, &indexes);
    serviceIndexes(&rows, &indexes, .{ .column = .pid, .descending = true }, ordinalFixture);
    try std.testing.expectEqualSlices(u16, &.{ 1, 3, 2, 0 }, &indexes);
}

test "startup sorting only reorders matching indexes and keeps a missing command last" {
    const w = std.unicode.utf8ToUtf16LeStringLiteral;
    var table: startup.Table = .{};
    try std.testing.expect(table.append(.shared_folder, w("One"), w("zzz")));
    try std.testing.expect(table.append(.current_user_run, w("Not filtered in"), w("xxx")));
    try std.testing.expect(table.append(.machine_run, w("Two"), &.{}));
    try std.testing.expect(table.append(.machine_once, w("Three"), w("aaa")));
    var indexes = [_]u16{ 0, 2, 3 };
    startupIndexes(table.items(), &indexes, .{ .column = .command }, ordinalFixture);
    try std.testing.expectEqualSlices(u16, &.{ 3, 0, 2 }, &indexes);
    startupIndexes(table.items(), &indexes, .{ .column = .command, .descending = true }, ordinalFixture);
    try std.testing.expectEqualSlices(u16, &.{ 0, 3, 2 }, &indexes);
}

test "user session sort puts missing resources and text last in either direction" {
    const w = std.unicode.utf8ToUtf16LeStringLiteral;
    var rows = [_]sessions.Row{
        .{ .id = 1, .state = .unknown }, .{ .id = 2, .state = .active }, .{ .id = 4, .state = .idle },
    };
    rows[1].user.set(w("a"));
    rows[2].user.set(w("b"));
    rows[1].resources.cpu = .{ .value = 0, .contributors = 1 };
    rows[2].resources.cpu = .{ .value = 50, .contributors = 1 };
    var indexes = [_]u16{ 0, 1, 2 };
    for ([_]UserColumn{ .user, .cpu, .state }) |column| {
        userIndexes(&rows, &indexes, .{ .column = column }, true, ordinalFixture);
        try std.testing.expectEqualSlices(u16, &.{ 1, 2, 0 }, &indexes);
        userIndexes(&rows, &indexes, .{ .column = column, .descending = true }, true, ordinalFixture);
        try std.testing.expectEqualSlices(u16, &.{ 2, 1, 0 }, &indexes);
    }
    userIndexes(&rows, &indexes, .{ .column = .cpu, .descending = true }, false, ordinalFixture);
    try std.testing.expectEqualSlices(u16, &.{ 0, 1, 2 }, &indexes);
}
