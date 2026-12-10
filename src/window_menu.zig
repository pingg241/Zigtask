const std = @import("std");
const win = @import("win.zig");
const c = win.c;
const w = win.wide;
const Column = @import("view.zig").Column;

pub const sample_timer = 1;
pub const topmost_id = 220;
pub const pause_minimized_id = 221;
pub const remember_view_id = 222;
pub const column_command = 230;
pub const Refresh = enum(u16) {
    high = 200,
    normal = 201,
    low = 202,
    paused = 203,

    pub fn period(self: Refresh) ?u32 {
        return switch (self) {
            .high => 500,
            .normal => 1000,
            .low => 4000,
            .paused => null,
        };
    }

    fn caption(self: Refresh) [:0]const u16 {
        return switch (self) {
            .high => w("&High (0.5 s)"),
            .normal => w("&Normal (1 s)"),
            .low => w("&Low (4 s)"),
            .paused => w("&Pause automatic refresh"),
        };
    }
};

pub const Handles = struct {
    refresh: c.HMENU = null,
    view: c.HMENU = null,
};

pub const Command = union(enum) {
    refresh: Refresh,
    topmost,
    pause_minimized,
    remember_view,
    column: usize,
};

pub fn command(id: usize) ?Command {
    if (id == topmost_id) return .topmost;
    if (id == pause_minimized_id) return .pause_minimized;
    if (id == remember_view_id) return .remember_view;
    if (id >= column_command + Column.fixed_count and id < column_command + Column.count)
        return .{ .column = id - column_command };
    if (id >= @backingInt(Refresh.high) and id <= @backingInt(Refresh.paused))
        return .{ .refresh = @fromBackingInt(@intCast(id)) };
    return null;
}

pub fn attach(window: c.HWND) !Handles {
    const bar = c.CreateMenu() orelse return error.RefreshMenu;
    errdefer _ = c.DestroyMenu(bar);
    const popup = c.CreatePopupMenu() orelse return error.RefreshMenu;
    if (c.AppendMenuW(bar, c.MF_POPUP, @intFromPtr(popup), w("&Refresh")) == 0) {
        _ = c.DestroyMenu(popup);
        return error.RefreshMenu;
    }
    const first = @backingInt(Refresh.high);
    const last = @backingInt(Refresh.paused);
    for (first..last + 1) |id| {
        const mode: Refresh = @fromBackingInt(@intCast(id));
        if (c.AppendMenuW(popup, c.MF_STRING, id, mode.caption()) == 0) return error.RefreshMenu;
    }
    const display = c.CreatePopupMenu() orelse return error.ViewMenu;
    if (c.AppendMenuW(bar, c.MF_POPUP, @intFromPtr(display), w("&View")) == 0) {
        _ = c.DestroyMenu(display);
        return error.ViewMenu;
    }
    if (c.AppendMenuW(display, c.MF_STRING, topmost_id, w("Always on &top")) == 0 or
        c.AppendMenuW(display, c.MF_STRING, pause_minimized_id, w("Pause refresh when &minimized")) == 0 or
        c.AppendMenuW(display, c.MF_STRING, remember_view_id, w("&Remember view settings")) == 0 or
        c.AppendMenuW(display, c.MF_SEPARATOR, 0, null) == 0) return error.ViewMenu;
    if (!appendColumns(display, null)) return error.ViewMenu;
    if (c.SetMenu(window, bar) == 0) return error.RefreshMenu;
    // The attached bar owns both popups; Windows destroys them with the window.
    return .{ .refresh = popup, .view = display };
}

fn appendColumns(menu: c.HMENU, hidden: ?Column.Hidden) bool {
    @setEvalBranchQuota(3000); // Two UTF-16 title variants per optional column.
    inline for (Column.fixed_count..Column.count) |index| {
        const column: Column = @fromBackingInt(@as(u8, index));
        const flags: c.UINT = if (hidden) |mask|
            if (mask & column.bit() == 0) c.MF_STRING | c.MF_CHECKED else c.MF_STRING | c.MF_UNCHECKED
        else
            c.MF_STRING;
        const title = if (hidden == null) w(Column.titles[index] ++ " column") else w(Column.titles[index]);
        if (c.AppendMenuW(menu, flags, column_command + index, title) == 0) return false;
    }
    return true;
}

pub fn createColumnMenu(hidden: Column.Hidden) ?c.HMENU {
    const menu = c.CreatePopupMenu() orelse return null;
    if (!appendColumns(menu, hidden)) {
        _ = c.DestroyMenu(menu);
        return null;
    }
    return menu;
}

pub const ProcessCommand = enum(u32) { details = 1, copy_pid, copy_name, services, reveal, io_monitor, endpoints, threads, parent, copy_row, image_properties, gpu_engines };

pub const end_tree_command = 30;

pub fn createProcessMenu(has_identity: bool, tree_visible: bool, has_parent: bool) ?c.HMENU {
    const menu = c.CreatePopupMenu() orelse return null;
    const detail_flags: c.UINT = if (has_identity) c.MF_STRING else c.MF_STRING | c.MF_GRAYED;
    if (c.AppendMenuW(menu, detail_flags, @backingInt(ProcessCommand.details), w("&Details")) == 0 or
        c.AppendMenuW(menu, c.MF_STRING, @backingInt(ProcessCommand.copy_pid), w("Copy &PID")) == 0 or
        c.AppendMenuW(menu, c.MF_STRING, @backingInt(ProcessCommand.copy_name), w("Copy &name")) == 0 or
        c.AppendMenuW(menu, detail_flags, @backingInt(ProcessCommand.services), w("Go to &services")) == 0 or
        c.AppendMenuW(menu, detail_flags, @backingInt(ProcessCommand.reveal), w("Open file &location")) == 0 or
        c.AppendMenuW(menu, detail_flags, @backingInt(ProcessCommand.image_properties), w("Image properties...")) == 0 or
        c.AppendMenuW(menu, detail_flags, @backingInt(ProcessCommand.io_monitor), w("Monitor process &I/O")) == 0 or
        c.AppendMenuW(menu, detail_flags, @backingInt(ProcessCommand.endpoints), w("Show local &endpoints")) == 0 or
        c.AppendMenuW(menu, detail_flags, @backingInt(ProcessCommand.gpu_engines), w("Show process GPU engines")) == 0 or
        c.AppendMenuW(menu, detail_flags, @backingInt(ProcessCommand.threads), w("Inspect &threads")) == 0 or
        c.AppendMenuW(menu, detail_flags, @backingInt(ProcessCommand.copy_row), w("Copy visible row as TSV")) == 0 or
        c.AppendMenuW(menu, if (has_identity and has_parent) detail_flags else c.MF_STRING | c.MF_GRAYED, @backingInt(ProcessCommand.parent), w("Go to parent process")) == 0 or
        (tree_visible and c.AppendMenuW(menu, detail_flags, end_tree_command, w("End process tree...")) == 0))
    {
        _ = c.DestroyMenu(menu);
        return null;
    }
    return menu;
}

pub const ServiceCommand = enum(u32) { details = 1, process, start, stop, restart };
pub const ServiceControlVisibility = enum { hidden, disabled, enabled };
pub const ServiceControlItems = struct { start: ServiceControlVisibility = .hidden, stop: ServiceControlVisibility = .hidden, restart: ServiceControlVisibility = .hidden };

pub fn createServiceMenu(complete: bool, has_pid: bool, controls: ServiceControlItems) ?c.HMENU {
    const menu = c.CreatePopupMenu() orelse return null;
    const can_read: c.UINT = if (complete) c.MF_STRING else c.MF_STRING | c.MF_GRAYED;
    const can_jump: c.UINT = if (complete and has_pid) c.MF_STRING else c.MF_STRING | c.MF_GRAYED;
    if (c.AppendMenuW(menu, can_read, @backingInt(ServiceCommand.details), w("&Details")) == 0 or
        c.AppendMenuW(menu, can_jump, @backingInt(ServiceCommand.process), w("&Go to process")) == 0 or
        !appendServiceControl(menu, .start, controls.start, w("Start manual service...")) or
        !appendServiceControl(menu, .stop, controls.stop, w("Stop manual service...")) or
        !appendServiceControl(menu, .restart, controls.restart, w("Restart manual service...")))
    {
        _ = c.DestroyMenu(menu);
        return null;
    }
    return menu;
}

fn appendServiceControl(menu: c.HMENU, action: ServiceCommand, visibility: ServiceControlVisibility, text: [:0]const u16) bool {
    return visibility == .hidden or c.AppendMenuW(menu, if (visibility == .enabled) c.MF_STRING else c.MF_STRING | c.MF_GRAYED, @backingInt(action), text) != 0;
}

test "main menu IDs select only view controls and don't overlap native toolbar IDs" {
    try std.testing.expectEqual(Command{ .refresh = .paused }, command(203).?);
    try std.testing.expectEqual(Command.topmost, command(topmost_id).?);
    try std.testing.expectEqual(Command.remember_view, command(remember_view_id).?);
    for (0..Column.count) |index| {
        const expected: ?Command = if (index < Column.fixed_count) null else .{ .column = index };
        try std.testing.expectEqual(expected, command(column_command + index));
    }
    try std.testing.expectEqual(Command{ .column = @backingInt(Column.parent_pid) }, command(column_command + 6).?);
    try std.testing.expectEqual(Command{ .column = @backingInt(Column.cpu_time) }, command(column_command + 7).?);
    for ([_]usize{ 0, 104, 135, 199, 204, 219, column_command - 1, column_command + Column.count }) |id| {
        try std.testing.expect(command(id) == null);
    }
}

pub fn effectivePeriod(mode: Refresh, pause_minimized: bool, minimized: bool) ?u32 {
    return if (pause_minimized and minimized) null else mode.period();
}

test "minimize suspension preserves chosen refresh rate and manual pause" {
    try std.testing.expectEqual(@as(?u32, 4000), effectivePeriod(.low, false, true));
    try std.testing.expectEqual(@as(?u32, null), effectivePeriod(.low, true, true));
    try std.testing.expectEqual(@as(?u32, 4000), effectivePeriod(.low, true, false));
    try std.testing.expectEqual(@as(?u32, null), effectivePeriod(.paused, true, false));
}
