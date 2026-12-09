const std = @import("std");
const win = @import("win.zig");
const c = win.c;
const w = win.wide;
const sampler = @import("sample.zig");
const model = @import("model.zig");
const view = @import("view.zig");
const alloc = std.heap.page_allocator;
const ready = c.WM_APP + 1;
const list_id = 101;
const search_id = 102;
const detail_id = 103;

const App = struct {
    window: c.HWND = null,
    list: c.HWND = null,
    edit: c.HWND = null,
    label: c.HWND = null,
    summary: c.HWND = null,
    detail: c.HWND = null,
    font: c.HFONT = null,
    dpi: u32 = 96,
    snapshots: [2]sampler.Snapshot = .{ .{}, .{} },
    front: u1 = 0,
    order: std.ArrayListUnmanaged(u16) = .empty,
    sort: view.Sort = .{},
    wake: std.Thread.Semaphore = .{},
    stopping: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    completed: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    busy: bool = false,
    smoke: bool = false,
    observations: usize = 0,
    passed: bool = false,
};
var app = App{};

fn snapshot() *sampler.Snapshot {
    return &app.snapshots[app.front];
}

fn worker() void {
    while (true) {
        app.wake.wait();
        if (app.stopping.load(.acquire)) return;
        const back = &app.snapshots[app.front ^ 1];
        const ok = if (back.collect(snapshot(), alloc)) |_| true else |_| false;
        app.completed.store(true, .release);
        if (c.PostMessageW(app.window, ready, @intFromBool(ok), 0) == 0) return;
    }
}

fn request() void {
    if (!app.busy) {
        app.busy = true;
        app.wake.post();
    }
}

fn child(class: [*:0]const u16, title: [*:0]const u16, style: u32, id: usize) !c.HWND {
    return c.CreateWindowExW(0, class, title, @as(u32, c.WS_VISIBLE) | @as(u32, c.WS_CHILD) | style, 0, 0, 1, 1, app.window, @ptrFromInt(id), null, null) orelse error.ControlFailed;
}

fn px(dip: i32) i32 {
    return c.MulDiv(dip, @intCast(app.dpi), 96);
}

fn layout() void {
    if (app.list == null) return;
    var r: c.RECT = undefined;
    _ = c.GetClientRect(app.window, &r);
    const width = r.right;
    const gap = px(12);
    _ = c.MoveWindow(app.summary, gap, gap, @max(1, width - 2 * gap), px(25), 1);
    _ = c.MoveWindow(app.label, gap, px(49), px(54), px(24), 1);
    _ = c.MoveWindow(app.edit, px(68), px(44), @max(1, width - px(188)), px(28), 1);
    _ = c.MoveWindow(app.detail, width - px(108), px(43), px(96), px(30), 1);
    _ = c.MoveWindow(app.list, gap, px(84), @max(1, width - 2 * gap), @max(1, r.bottom - px(96)), 1);
}

fn fonts() void {
    const replacement = c.CreateFontW(-px(15), 0, 0, 0, c.FW_NORMAL, 0, 0, 0, c.DEFAULT_CHARSET, 0, 0, c.CLEARTYPE_QUALITY, 0, w("Segoe UI")) orelse return;
    for ([_]c.HWND{ app.summary, app.label, app.edit, app.list, app.detail }) |h| _ = c.SendMessageW(h, c.WM_SETFONT, @intFromPtr(replacement), 1);
    if (app.font != null) _ = c.DeleteObject(app.font);
    app.font = replacement;
}

fn controls() !void {
    app.summary = try child(w("STATIC"), w("Sampling processes..."), c.SS_NOPREFIX, 0);
    app.label = try child(w("STATIC"), w("Search"), 0, 0);
    app.edit = try child(w("EDIT"), w(""), c.WS_BORDER | c.ES_AUTOHSCROLL | c.WS_TABSTOP, search_id);
    _ = c.SendMessageW(app.edit, c.EM_LIMITTEXT, 255, 0);
    app.detail = try child(w("BUTTON"), w("Details"), c.WS_TABSTOP, detail_id);
    app.list = try child(w("SysListView32"), w(""), c.LVS_REPORT | c.LVS_OWNERDATA | c.LVS_SINGLESEL | c.LVS_SHOWSELALWAYS | c.WS_TABSTOP | c.WS_BORDER, list_id);
    _ = c.SendMessageW(app.list, c.LVM_SETEXTENDEDLISTVIEWSTYLE, 0, c.LVS_EX_FULLROWSELECT | c.LVS_EX_DOUBLEBUFFER | c.LVS_EX_HEADERDRAGDROP);
    inline for (.{ "Process name", "PID", "CPU %", "Working set (MiB)", "Threads" }, .{ 300, 90, 100, 175, 100 }, 0..) |title, width, i| {
        var col: c.LVCOLUMNW = .{ .mask = c.LVCF_TEXT | c.LVCF_WIDTH | c.LVCF_FMT, .fmt = if (i == 0) c.LVCFMT_LEFT else c.LVCFMT_RIGHT, .cx = px(width), .pszText = @constCast(w(title)) };
        if (c.SendMessageW(app.list, c.LVM_INSERTCOLUMNW, i, @intCast(@intFromPtr(&col))) < 0) return error.ColumnFailed;
    }
    fonts();
    layout();
}

fn name(row: *const sampler.Row) []const u16 {
    return std.mem.sliceTo(&row.name, 0);
}

fn less(_: void, lhs: u16, rhs: u16) bool {
    const rows = snapshot().rows.items;
    const a = &rows[lhs];
    const b = &rows[rhs];
    const p = a.counters.id.pid;
    const q = b.counters.id.pid;
    const order: std.math.Order = switch (app.sort.column) {
        .name => switch (c.CompareStringOrdinal(&a.name, -1, &b.name, -1, 1)) {
            c.CSTR_LESS_THAN => .lt,
            c.CSTR_GREATER_THAN => .gt,
            else => .eq,
        },
        .pid => std.math.order(p, q),
        .threads => std.math.order(a.threads, b.threads),
        .memory => return view.metricLess(app.sort, a.memory, b.memory, p, q),
        .cpu => return view.metricLess(app.sort, a.cpu, b.cpu, p, q),
    };
    return app.sort.precedes(order, p, q);
}

fn selected() ?*const sampler.Row {
    const idx = c.SendMessageW(app.list, c.LVM_GETNEXTITEM, std.math.maxInt(usize), c.LVNI_SELECTED);
    if (idx < 0 or idx >= app.order.items.len) return null;
    return &snapshot().rows.items[app.order.items[@intCast(idx)]];
}

fn rebuild(keep: ?model.Identity) void {
    var query: [256]u16 = undefined;
    const n: usize = @intCast(c.GetWindowTextW(app.edit, &query, query.len));
    app.order.clearRetainingCapacity();
    // The row index buffer is reserved before the worker starts.
    for (snapshot().rows.items, 0..) |*row, i| {
        if (n == 0 or view.pidMatches(row.counters.id.pid, query[0..n]) or
            c.FindStringOrdinal(c.FIND_FROMSTART, &row.name, @intCast(name(row).len), &query, @intCast(n), 1) >= 0)
            app.order.appendAssumeCapacity(@intCast(i));
    }
    std.sort.pdq(u16, app.order.items, {}, less);
    var state: c.LVITEMW = .{ .stateMask = c.LVIS_SELECTED | c.LVIS_FOCUSED };
    _ = c.SendMessageW(app.list, c.LVM_SETITEMSTATE, std.math.maxInt(usize), @intCast(@intFromPtr(&state)));
    _ = c.SendMessageW(app.list, c.LVM_SETITEMCOUNT, app.order.items.len, c.LVSICF_NOSCROLL);
    if (keep) |id| {
        for (app.order.items, 0..) |idx, i| {
            if (id.same(snapshot().rows.items[idx].counters.id)) {
                state.state = state.stateMask;
                _ = c.SendMessageW(app.list, c.LVM_SETITEMSTATE, i, @intCast(@intFromPtr(&state)));
                break;
            }
        }
    }
    _ = c.InvalidateRect(app.list, null, 0);
}

// Reuse indices and native selection while membership and sort keys are stable.
fn sameOrder(old: *const sampler.Snapshot, new: *const sampler.Snapshot) bool {
    if (old.rows.items.len != new.rows.items.len) return false;
    for (old.rows.items, new.rows.items) |*a, *b| {
        if (!std.meta.eql(a.counters.id, b.counters.id) or !std.mem.eql(u16, name(a), name(b))) return false;
        const changed = switch (app.sort.column) {
            .name, .pid => false,
            .memory => a.memory != b.memory,
            .cpu => a.cpu != b.cpu,
            .threads => a.threads != b.threads,
        };
        if (changed) return false;
    }
    return true;
}

fn refreshView() void {
    const keep = if (selected()) |r| r.counters.id else null;
    rebuild(keep);
}

fn cell(row: *const sampler.Row, column: i32, buf: []u16) []const u16 {
    return switch (column) {
        0 => name(row),
        1 => win.decimal("{d}", .{row.counters.id.pid}, buf),
        2 => if (row.cpu) |v| win.decimal("{d}.{d}", .{ v / 10, v % 10 }, buf) else w("—"),
        3 => if (row.memory) |v| win.decimal("{d}.{d}", .{ v / 1048576, (v % 1048576) * 10 / 1048576 }, buf) else w("—"),
        4 => win.decimal("{d}", .{row.threads}, buf),
        else => w(""),
    };
}

fn showDetails() void {
    const row = selected() orelse {
        _ = c.MessageBoxW(app.window, w("Select a process first."), w("Process details"), c.MB_OK);
        return;
    };
    var path: [32768]u16 = undefined;
    const image = sampler.pathFor(row.counters.id, &path) orelse w("Unavailable (access restricted or process exited)");
    var buf: [160]u16 = undefined;
    const fields = win.decimal("\r\nPID  {d}\r\nParent PID (sampled)  {d}\r\nThreads  {d}\r\n\r\nImage path\r\n", .{ row.counters.id.pid, row.parent, row.threads }, &buf);
    const text = std.mem.concatWithSentinel(alloc, u16, &.{ name(row), fields, image }, 0) catch return;
    defer alloc.free(text);
    _ = c.MessageBoxW(app.window, text.ptr, w("Process details"), c.MB_OK | c.MB_ICONINFORMATION);
}

fn updateSummary() void {
    const s = snapshot();
    var cpu: [48]u8 = undefined;
    var ram: [80]u8 = undefined;
    const usage = if (s.cpu) |v| std.fmt.bufPrint(&cpu, "{d}.{d}%", .{ v / 10, v % 10 }) catch "?" else "--";
    const memory = if (s.memory) |m| std.fmt.bufPrint(&ram, "{d} / {d} MiB", .{ (m.ullTotalPhys - m.ullAvailPhys) / 1048576, m.ullTotalPhys / 1048576 }) catch "?" else "--";
    var title: [256]u16 = undefined;
    _ = c.SetWindowTextW(app.summary, win.decimal("CPU  {s}     Memory  {s}     Processes  {d}{s}", .{ usage, memory, s.rows.items.len, if (s.truncated) "+" else "" }, &title).ptr);
}

fn smokeCheck() void {
    const row = snapshot().lookup(c.GetCurrentProcessId()) orelse return;
    if (row.counters.id.born == 0 or row.cpu == null or row.memory == null or snapshot().memory == null or snapshot().cpu == null) return;
    var path: [32768]u16 = undefined;
    if (sampler.pathFor(row.counters.id, &path) == null) return;
    _ = c.SetWindowTextW(app.edit, w("Zigtask"));
    if (app.order.items.len == 0 or app.order.items.len >= snapshot().rows.items.len) return;
    var found_self = false;
    for (app.order.items) |idx| {
        if (snapshot().rows.items[idx].counters.id.same(row.counters.id)) found_self = true;
    }
    if (!found_self) return;
    _ = c.SetWindowTextW(app.edit, w(""));
    if (c.SendMessageW(app.list, c.LVM_GETITEMCOUNT, 0, 0) != snapshot().rows.items.len) return;
    app.passed = true;
    _ = c.PostMessageW(app.window, c.WM_CLOSE, 0, 0);
}

fn notify(lp: c.LPARAM) void {
    const header: *const c.NMHDR = @ptrFromInt(@as(usize, @bitCast(lp)));
    if (header.idFrom != list_id) return;
    switch (header.code) {
        c.ZT_DISPLAY => {
            const info: *c.NMLVDISPINFOW = @ptrFromInt(@intFromPtr(header));
            const item = &info.item;
            if ((item.mask & c.LVIF_TEXT) == 0 or item.cchTextMax <= 0 or item.pszText == null or item.iItem < 0 or item.iItem >= app.order.items.len) return;
            var buf: [64]u16 = undefined;
            const str = cell(&snapshot().rows.items[app.order.items[@intCast(item.iItem)]], item.iSubItem, &buf);
            const n = @min(str.len, @as(usize, @intCast(item.cchTextMax - 1)));
            @memcpy(item.pszText[0..n], str[0..n]);
            item.pszText[n] = 0;
        },
        c.ZT_COLUMN => {
            const info: *const c.NMLISTVIEW = @ptrFromInt(@intFromPtr(header));
            if (info.iSubItem >= 0 and info.iSubItem <= 4) {
                app.sort.click(@enumFromInt(info.iSubItem));
                refreshView();
            }
        },
        c.ZT_DOUBLECLICK => showDetails(),
        else => {},
    }
}

fn proc(h: c.HWND, msg: c.UINT, wp: c.WPARAM, lp: c.LPARAM) callconv(.winapi) c.LRESULT {
    switch (msg) {
        c.WM_SIZE => layout(),
        c.WM_DPICHANGED => {
            const old = app.dpi;
            app.dpi = @intCast(wp & 0xffff);
            for (0..5) |i| {
                const width = c.SendMessageW(app.list, c.LVM_GETCOLUMNWIDTH, i, 0);
                _ = c.SendMessageW(app.list, c.LVM_SETCOLUMNWIDTH, i, c.MulDiv(@intCast(width), @intCast(app.dpi), @intCast(old)));
            }
            const r: *const c.RECT = @ptrFromInt(@as(usize, @bitCast(lp)));
            _ = c.SetWindowPos(h, null, r.left, r.top, r.right - r.left, r.bottom - r.top, c.SWP_NOZORDER | c.SWP_NOACTIVATE);
            fonts();
            layout();
        },
        c.WM_TIMER => request(),
        c.WM_COMMAND => {
            const id = wp & 0xffff;
            if (id == search_id and wp >> 16 == c.EN_CHANGE and app.list != null) refreshView();
            if (id == detail_id and wp >> 16 == c.BN_CLICKED) showDetails();
        },
        c.WM_NOTIFY => notify(lp),
        ready => {
            if (!app.completed.swap(false, .acquire)) return 0;
            app.busy = false;
            if (wp != 0) {
                const keep = if (selected()) |r| r.counters.id else null;
                const old = snapshot();
                app.front ^= 1;
                if (sameOrder(old, snapshot())) {
                    _ = c.InvalidateRect(app.list, null, 0);
                } else rebuild(keep);
                updateSummary();
                app.observations += 1;
                if (app.smoke and app.observations >= 2) smokeCheck();
            } else _ = c.SetWindowTextW(app.summary, w("Process sampling failed. Retrying..."));
        },
        c.WM_DESTROY => c.PostQuitMessage(0),
        else => return c.DefWindowProcW(h, msg, wp, lp),
    }
    return 0;
}

fn shortcut(msg: *const c.MSG) bool {
    if (msg.message != c.WM_KEYDOWN) return false;
    switch (msg.wParam) {
        'F' => {
            if (c.GetKeyState(c.VK_CONTROL) >= 0) return false;
            _ = c.SetFocus(app.edit);
            _ = c.SendMessageW(app.edit, c.EM_SETSEL, 0, -1);
        },
        c.VK_ESCAPE => {
            _ = c.SetWindowTextW(app.edit, w(""));
            _ = c.SetFocus(app.list);
        },
        c.VK_F5 => request(),
        c.VK_RETURN => if (c.GetFocus() == app.list) showDetails() else return false,
        else => return false,
    }
    return true;
}

pub fn main() !void {
    var args = try std.process.argsWithAllocator(alloc);
    defer args.deinit();
    _ = args.next();
    if (args.next()) |flag| app.smoke = std.mem.eql(u8, flag, "--smoke");
    var icc: c.INITCOMMONCONTROLSEX = .{ .dwSize = @sizeOf(c.INITCOMMONCONTROLSEX), .dwICC = c.ICC_LISTVIEW_CLASSES };
    if (c.InitCommonControlsEx(&icc) == 0) return error.ControlsUnavailable;
    const instance = c.GetModuleHandleW(null);
    const wc: c.WNDCLASSW = .{
        .lpfnWndProc = proc,
        .hInstance = instance,
        .hCursor = c.LoadCursorW(null, @ptrFromInt(32512)),
        .hbrBackground = c.GetSysColorBrush(c.COLOR_WINDOW),
        .lpszClassName = w("ZigtaskWindow"),
    };
    if (c.RegisterClassW(&wc) == 0) return error.RegisterWindow;
    app.window = c.CreateWindowExW(0, wc.lpszClassName, w("Zigtask"), c.WS_OVERLAPPEDWINDOW, c.CW_USEDEFAULT, c.CW_USEDEFAULT, 900, 600, null, null, instance, null) orelse return error.CreateWindow;
    defer if (c.IsWindow(app.window) != 0) {
        _ = c.DestroyWindow(app.window);
    };
    app.dpi = c.GetDpiForWindow(app.window);
    try controls();
    defer if (app.font != null) {
        _ = c.DeleteObject(app.font);
    };
    try app.order.ensureTotalCapacity(alloc, sampler.limit);
    defer app.order.deinit(alloc);
    defer for (&app.snapshots) |*s| s.deinit(alloc);
    const thread = try std.Thread.spawn(.{}, worker, .{});
    defer {
        app.stopping.store(true, .release);
        app.wake.post();
        thread.join();
    }
    if (c.SetTimer(app.window, 1, 1000, null) == 0) return error.TimerFailed;
    _ = c.ShowWindow(app.window, c.SW_SHOW);
    _ = c.UpdateWindow(app.window);
    _ = c.SetFocus(app.list);
    request();
    var msg: c.MSG = undefined;
    while (true) {
        const result = c.GetMessageW(&msg, null, 0, 0);
        if (result == -1) return error.MessageLoop;
        if (result == 0) break;
        if (shortcut(&msg)) continue;
        if (msg.message == c.WM_KEYDOWN and msg.wParam == c.VK_TAB) {
            const next = c.GetNextDlgTabItem(app.window, c.GetFocus(), @intFromBool(c.GetKeyState(c.VK_SHIFT) < 0));
            _ = c.SetFocus(next);
            continue;
        }
        _ = c.TranslateMessage(&msg);
        _ = c.DispatchMessageW(&msg);
    }
    if (app.smoke and !app.passed) return error.SmokeFailed;
}
