const std = @import("std");
const win = @import("win.zig");
const c = win.c;
const w = win.wide;

pub const Cancel = std.atomic.Value(bool);
pub const Table = struct {
    rows: [128]c.ZtStartupTask = undefined,
    count: ?usize = null,
    partial: bool = false,

    pub fn collect(self: *Table, budget: u32, cancel: *const Cancel) void {
        var partial: c_int = 0;
        const count = c.zt_startup_tasks(&self.rows, self.rows.len, budget, &partial, cancel, keepGoing);
        self.count = if (count < 0 or count > self.rows.len) null else @intCast(count);
        self.partial = partial != 0;
    }

    fn keepGoing(context: ?*const anyopaque) callconv(.c) c_int {
        const ptr: *const Cancel = @ptrCast(@alignCast(context orelse return 0));
        return @intFromBool(!ptr.load(.acquire));
    }

    pub fn items(self: *const Table) []const c.ZtStartupTask {
        return self.rows[0 .. self.count orelse 0];
    }

    pub fn text(self: *const Table, allocator: std.mem.Allocator) ![:0]u16 {
        @setEvalBranchQuota(3000);
        var out: std.ArrayList(u16) = .empty;
        defer out.deinit(allocator);
        try out.appendSlice(allocator, w("Visible local Task Scheduler entries with a boot or logon trigger.\r\nRead-only; hidden tasks, other triggers and other startup sources are not listed.\r\n\r\n"));
        if (self.count == null) try out.appendSlice(allocator, w("Task Scheduler inventory unavailable.\r\n")) else if (self.count == 0) try out.appendSlice(allocator, w("No matching visible tasks found in this scan.\r\n"));
        for (self.items()) |*row| {
            const path = std.mem.sliceTo(&row.path, 0);
            for (path) |unit| try out.append(allocator, if (unit < ' ') 0xfffd else unit);
            if (row.path_truncated != 0) try out.appendSlice(allocator, w(" [truncated path]"));
            try out.appendSlice(allocator, if (row.enabled < 0) w(" | State unavailable") else if (row.enabled == 0) w(" | Disabled task") else w(" | Enabled task"));
            if (row.triggers & c.ZT_STARTUP_BOOT != 0)
                try out.appendSlice(allocator, if (row.enabled_triggers & c.ZT_STARTUP_BOOT != 0) w(" | Boot (enabled trigger)") else w(" | Boot"));
            if (row.triggers & c.ZT_STARTUP_LOGON != 0)
                try out.appendSlice(allocator, if (row.enabled_triggers & c.ZT_STARTUP_LOGON != 0) w(" | Logon (enabled trigger)") else w(" | Logon"));
            try out.appendSlice(allocator, w("\r\n"));
        }
        if (self.partial) try out.appendSlice(allocator, w("\r\nPartial inventory: access, cancellation, or the scan limit prevented full coverage.\r\n"));
        return out.toOwnedSliceSentinel(allocator, 0);
    }
};
