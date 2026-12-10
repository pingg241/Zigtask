const std = @import("std");
const win = @import("win.zig");
const w = win.wide;
const model = @import("model.zig");
const service_model = @import("service_model.zig");
const startup_model = @import("startup_model.zig");
const session_model = @import("session_model.zig");

pub const ServiceRelationBuffer = [service_model.Relations.display_capacity]u16;

pub fn relatedServices(relations: ?*const service_model.Relations, out: *ServiceRelationBuffer) []const u16 {
    const names = relations orelse return w("Unavailable");
    if (names.items().len == 0) return w("None");
    var end: usize = 0;
    for (names.items(), 0..) |*item, i| {
        if (i != 0) {
            @memcpy(out[end..][0..2], w(", "));
            end += 2;
        }
        const text = item.get();
        @memcpy(out[end..][0..text.len], text);
        end += text.len;
    }
    if (names.omitted) {
        @memcpy(out[end..][0..2], w(" …"));
        end += 2;
    }
    return out[0..end];
}

pub fn serviceDetails(allocator: std.mem.Allocator, entry: *const service_model.Row, info: *const service_model.Details) ![:0]u16 {
    const mode = switch (info.mode) {
        .boot => w("Boot"),
        .system => w("System"),
        .automatic => w("Automatic"),
        .delayed => w("Automatic (delayed)"),
        .manual => w("Manual"),
        .disabled => w("Disabled"),
        .unknown => w("--"),
    };
    var requirements: ServiceRelationBuffer = undefined;
    var dependents: ServiceRelationBuffer = undefined;
    return std.mem.concatWithSentinel(allocator, u16, &.{
        entry.display.get(),
        w("\r\nService: "),
        entry.key.get(),
        w("\r\nStart type: "),
        mode,
        w("\r\nLog on as: "),
        info.account.get(),
        w("\r\n\r\nRequires (services or +groups)\r\n"),
        relatedServices(if (info.requires) |*v| v else null, &requirements),
        w("\r\n\r\nDepended on by\r\n"),
        relatedServices(if (info.depended_on_by) |*v| v else null, &dependents),
        w("\r\n\r\nConfigured command\r\n"),
        info.image.get(),
        w("\r\n\r\nDescription\r\n"),
        info.description.get(),
    }, 0);
}

pub fn serviceState(state: service_model.State) [:0]const u16 {
    return switch (state) {
        .stopped => w("Stopped"),
        .start_pending => w("Starting"),
        .stop_pending => w("Stopping"),
        .running => w("Running"),
        .continue_pending => w("Resuming"),
        .pause_pending => w("Pausing"),
        .paused => w("Paused"),
        .unknown => w("--"),
    };
}

pub fn serviceCell(row: *const service_model.Row, column: i32, buf: []u16) []const u16 {
    return switch (column) {
        0 => row.key.get(),
        1 => row.display.get(),
        2 => serviceState(row.state),
        3 => if (row.pid) |pid| win.decimal("{d}", .{pid}, buf) else w("--"),
        else => w(""),
    };
}

pub fn startupSourceName(source: startup_model.Source) [:0]const u16 {
    return switch (source) {
        .current_user_run => w("Current user Run"),
        .machine_run => w("All users Run (64-bit)"),
        .machine_run_32 => w("All users Run (32-bit)"),
        .current_user_folder => w("Current user folder"),
        .shared_folder => w("All users folder"),
        .current_user_once => w("Current user RunOnce"),
        .machine_once => w("All users RunOnce (64-bit)"),
        .machine_once_32 => w("All users RunOnce (32-bit)"),
    };
}

pub fn startupCell(row: *const startup_model.Row, column: i32) []const u16 {
    return switch (column) {
        0 => row.name.get(),
        1 => startupSourceName(row.source),
        2 => if (row.target.get().len == 0) w("--") else row.target.get(),
        else => w(""),
    };
}

pub fn sessionMemory(value: session_model.Resources.Subtotal, sampled: usize, out: []u16) []const u16 {
    if (value.contributors == 0) return w("--");
    return win.decimal("{d}.{d}{s}", .{
        value.value / 1048576,
        (value.value % 1048576) * 10 / 1048576,
        if (value.partial(sampled)) "*" else "",
    }, out);
}

pub fn sessionState(state: session_model.State) []const u16 {
    return switch (state) {
        .active => w("Active"),
        .connected => w("Connected"),
        .connecting => w("Connecting"),
        .shadow => w("Shadow"),
        .disconnected => w("Disconnected"),
        .idle => w("Idle"),
        .unknown => w(""),
    };
}

pub fn userCell(row: *const session_model.Row, column: i32, capacity: ?u64, text: []u16) []const u16 {
    return switch (column) {
        0 => if (row.user.get().len > 0) row.user.get() else w("--"),
        1 => if (row.domain.get().len > 0) row.domain.get() else w("--"),
        2 => if (row.station.get().len > 0) row.station.get() else w("--"),
        3 => if (row.state == .unknown) w("--") else sessionState(row.state),
        4 => win.decimal("{d}", .{row.id}, text),
        5 => win.decimal("{d}", .{row.resources.count}, text),
        6 => blk: {
            const total = row.resources.cpu;
            if (total.contributors == 0) break :blk w("--");
            const cpu = model.percent(total.value, capacity orelse break :blk w("--")) orelse break :blk w("--");
            break :blk win.decimal("{d}.{d}{s}", .{ cpu / 10, cpu % 10, if (total.partial(row.resources.count)) "*" else "" }, text);
        },
        7 => sessionMemory(row.resources.working_set, row.resources.count, text),
        8 => sessionMemory(row.resources.private_commit, row.resources.count, text),
        else => w(""),
    };
}

test "inventory service labels distinguish missing, empty and group dependencies" {
    var buffer: ServiceRelationBuffer = undefined;
    try std.testing.expectEqualSlices(u16, w("Unavailable"), relatedServices(null, &buffer));
    var deps: service_model.Relations = .{};
    try std.testing.expectEqualSlices(u16, w("None"), relatedServices(&deps, &buffer));
    deps.append(w("RpcSs"));
    deps.append(w("+Network"));
    try std.testing.expectEqualSlices(u16, w("RpcSs, +Network"), relatedServices(&deps, &buffer));
    var entry: service_model.Row = .{ .key_complete = true, .state = .start_pending, .pid = null };
    entry.key.set(w("ZigtaskFixture"));
    try std.testing.expectEqualSlices(u16, w("Starting"), serviceCell(&entry, 2, &buffer));
    try std.testing.expectEqualSlices(u16, w("--"), serviceCell(&entry, 3, &buffer));
    const details = try serviceDetails(std.testing.allocator, &entry, &.{ .requires = deps });
    defer std.testing.allocator.free(details);
    try std.testing.expect(std.mem.indexOf(u16, details, w("RpcSs, +Network")) != null);
    try std.testing.expect(std.mem.indexOf(u16, details, w("ZigtaskFixture")) != null);
}

test "inventory startup search and visible source use the same caption" {
    const row: startup_model.Row = .{ .source = .machine_once_32 };
    try std.testing.expectEqualSlices(u16, startupSourceName(row.source), startupCell(&row, 1));
    try std.testing.expectEqualSlices(u16, w("All users RunOnce (32-bit)"), startupCell(&row, 1));
    try std.testing.expectEqualSlices(u16, w("--"), startupCell(&row, 2));
}

test "inventory session columns keep partial, missing and zero distinct" {
    var buffer: [40]u16 = undefined;
    var row: session_model.Row = .{ .id = 11, .state = .active };
    row.resources.add(.{ .work = 0, .memory = .{ .working_set = 0, .private_commit = 0 } });
    row.resources.add(.{ .work = null, .memory = null });
    try std.testing.expectEqualSlices(u16, w("--"), userCell(&row, 6, null, &buffer));
    try std.testing.expectEqualSlices(u16, w("0.0*"), userCell(&row, 6, 100, &buffer));
    try std.testing.expectEqualSlices(u16, w("0.0*"), userCell(&row, 8, 100, &buffer));
    try std.testing.expectEqualSlices(u16, w("0.0"), sessionMemory(.{ .contributors = 2 }, 2, &buffer));
}
