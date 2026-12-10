const std = @import("std");
const c = @import("win.zig").c;
const w = @import("win.zig").wide;
const sample = @import("sample.zig");
const model = @import("app_model.zig");

const Context = struct {
    target: *model.Table,
    snap: *const sample.Snapshot,
    our_window: c.HWND,
};

pub fn collect(target: *model.Table, snap: *const sample.Snapshot, our_window: c.HWND) void {
    target.count = 0;
    target.queried = true;
    target.unavailable = false;
    target.truncated = false;
    var ctx: Context = .{ .target = target, .snap = snap, .our_window = our_window };
    if (c.EnumWindows(callback, @bitCast(@intFromPtr(&ctx))) == 0 and !target.truncated) {
        target.count = 0;
        target.unavailable = true;
        return;
    }
    target.sort();
}

fn callback(h: c.HWND, cookie: c.LPARAM) callconv(.winapi) c.BOOL {
    const ctx: *Context = @ptrFromInt(@as(usize, @bitCast(cookie)));
    if (h == null or c.IsWindowVisible(h) == 0 or c.GetWindow(h, c.GW_OWNER) != null or h == c.GetShellWindow()) return 1;
    const style: usize = @bitCast(c.GetWindowLongPtrW(h, c.GWL_EXSTYLE));
    if (style & c.WS_EX_TOOLWINDOW != 0) return 1;
    var cloaked: u32 = 0;
    if (c.DwmGetWindowAttribute(h, c.DWMWA_CLOAKED, &cloaked, @sizeOf(u32)) == 0 and cloaked != 0) return 1;
    var pid: u32 = 0;
    const thread = c.GetWindowThreadProcessId(h, &pid);
    if (thread == 0) return 1;
    const row = ctx.snap.lookup(pid) orelse return 1;
    const id = row.counters.id;
    if (!sample.matchesIdentity(id)) return 1;

    var name: [162]u16 = undefined;
    const title: []const u16 = if (pid == c.GetCurrentProcessId()) blk: {
        // Don't send a synchronous WM_GETTEXT to our UI while it can be
        // waiting for the worker at shutdown.
        if (h != ctx.our_window) return 1;
        break :blk w("Zigtask");
    } else blk: {
        const n = c.GetWindowTextW(h, &name, name.len);
        if (n <= 0) return 1;
        break :blk name[0..@intCast(n)];
    };
    var updated: u32 = 0;
    if (c.GetWindowThreadProcessId(h, &updated) != thread or updated != pid) return 1;
    const memory = if (row.memory) |m| m.working_set else null;
    return @intFromBool(ctx.target.add(id, title, std.mem.sliceTo(&row.name, 0), row.cpu, memory));
}
