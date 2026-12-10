const std = @import("std");
const services = @import("service_model.zig");
const startup = @import("startup_model.zig");
const text = @import("inventory_text.zig");

pub const ServiceColumn = enum(u8) { key, display, state, pid };
pub const StartupColumn = enum(u8) { name, source, command };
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
