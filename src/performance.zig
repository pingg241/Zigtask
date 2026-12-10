const win = @import("win.zig");
const c = win.c;
const w = win.wide;
const series = @import("history.zig");

const Metric = enum {
    cpu,
    ram,
    disk,
    network,

    fn label(self: Metric) [:0]const u16 {
        return switch (self) {
            .cpu => w("CPU utilization (0–100%)"),
            .ram => w("Physical memory in use (0–100%)"),
            .disk => w("All physical disks"),
            .network => w("Physical Ethernet and Wi-Fi"),
        };
    }
};

pub fn draw(dc: c.HDC, bounds: c.RECT, history: *const series.History, dpi: u32, font: c.HFONT) void {
    const old_pen = c.SelectObject(dc, c.GetStockObject(c.DC_PEN));
    defer _ = c.SelectObject(dc, old_pen);
    const old_font = c.SelectObject(dc, if (font != null) font else c.GetStockObject(c.DEFAULT_GUI_FONT));
    defer _ = c.SelectObject(dc, old_font);
    _ = c.SetBkMode(dc, c.TRANSPARENT);

    const scale = c.MulDiv(20, @intCast(dpi), 96);
    const columns: i32 = if (bounds.right >= c.MulDiv(620, @intCast(dpi), 96)) 2 else 1;
    const rows = @divExact(4, columns);
    inline for (.{ Metric.cpu, Metric.ram, Metric.disk, Metric.network }, 0..) |metric, i| {
        const col = @mod(@as(i32, i), columns);
        const row = @divTrunc(@as(i32, i), columns);
        chart(dc, .{
            .left = @divTrunc(bounds.right * col, columns),
            .top = @divTrunc(bounds.bottom * row, rows),
            .right = @divTrunc(bounds.right * (col + 1), columns),
            .bottom = @divTrunc(bounds.bottom * (row + 1), rows),
        }, history, scale, metric);
    }
}

fn chart(dc: c.HDC, r: c.RECT, history: *const series.History, row_height: i32, comptime metric: Metric) void {
    const throughput = metric == .disk or metric == .network;
    const x0 = r.left + 5;
    const x1 = r.right - 6;
    const top = r.top + row_height * @as(i32, if (throughput) 2 else 1);
    const bottom = r.bottom - 7;
    if (x1 <= x0 or bottom <= top) return;
    const primary = c.GetSysColor(c.COLOR_HIGHLIGHT);
    const secondary: c.COLORREF = 0x2A5DC6;
    const ink = c.GetSysColor(c.COLOR_WINDOWTEXT);
    _ = c.SetTextColor(dc, ink);
    const label = metric.label();
    _ = c.TextOutW(dc, x0, r.top + 2, label.ptr, @intCast(label.len));

    var max: u64 = 1000;
    if (throughput) {
        max = 1024;
        for (0..history.count) |i| {
            const rates = @field(history.at(i), @tagName(metric));
            max = @max(max, rates.first orelse 0, rates.second orelse 0);
        }
        const last: @import("rates.zig").Pair = if (history.count == 0) .{} else @field(history.at(history.count - 1), @tagName(metric));
        const control = c.SaveDC(dc);
        if (control != 0) {
            _ = c.IntersectClipRect(dc, x0, r.top, x1, top);
            var buf: [65]u16 = undefined;
            var rate_buf: [32]u8 = undefined;
            const a = win.decimal("{s} {s}", .{ if (metric == .disk) "Read" else "Receive", speed(last.first, &rate_buf) }, &buf);
            _ = c.SetTextColor(dc, primary);
            _ = c.TextOutW(dc, x0, r.top + row_height, a.ptr, @intCast(a.len));
            var size: c.SIZE = .{};
            _ = c.GetTextExtentPoint32W(dc, a.ptr, @intCast(a.len), &size);
            const b = win.decimal("{s} {s}", .{ if (metric == .disk) "Write" else "Send", speed(last.second, &rate_buf) }, &buf);
            const bx = x0 + size.cx + 14;
            _ = c.SetTextColor(dc, secondary);
            _ = c.TextOutW(dc, bx, r.top + row_height, b.ptr, @intCast(b.len));
            size = .{};
            _ = c.GetTextExtentPoint32W(dc, b.ptr, @intCast(b.len), &size);
            const cap = win.decimal("Max axis {s}", .{speed(max, &rate_buf)}, &buf);
            _ = c.SetTextColor(dc, ink);
            _ = c.TextOutW(dc, bx + size.cx + 14, r.top + row_height, cap.ptr, @intCast(cap.len));
            _ = c.RestoreDC(dc, control);
        }
    }
    _ = c.SetDCPenColor(dc, c.GetSysColor(c.COLOR_3DSHADOW));
    for (0..5) |i| {
        const y = top + @divTrunc((bottom - top) * @as(i32, @intCast(i)), 4);
        line(dc, x0, y, x1, y);
    }
    line(dc, x0, top, x0, bottom);
    line(dc, x1, top, x1, bottom);

    const plot: c.RECT = .{ .left = x0, .right = x1, .top = top, .bottom = bottom };
    trace(dc, plot, history, max, primary, metric, false);
    if (throughput) trace(dc, plot, history, max, secondary, metric, true);
}

fn speed(value: ?u64, buf: []u8) []const u8 {
    const bytes = value orelse return "--";
    const units = [_][]const u8{ "B/s", "KiB/s", "MiB/s", "GiB/s", "TiB/s", "PiB/s", "EiB/s" };
    var divisor: u64 = 1;
    var unit: usize = 0;
    while (unit + 1 < units.len and bytes / divisor >= 1024) : (unit += 1) divisor *= 1024;
    return @import("std").mem.print(buf, "{d}.{d} {s}", .{ bytes / divisor, @as(u64, @intCast(@as(u128, bytes % divisor) * 10 / divisor)), units[unit] }) catch "?";
}

fn trace(dc: c.HDC, r: c.RECT, history: *const series.History, max: u64, color: c.COLORREF, comptime metric: Metric, comptime second: bool) void {
    _ = c.SetDCPenColor(dc, color);
    var previous = false;
    for (0..history.count) |i| {
        const field = @field(history.at(i), @tagName(metric));
        const value = (if (metric == .disk or metric == .network)
            (if (second) field.second else field.first)
        else if (field) |v| @as(?u64, v) else null) orelse {
            previous = false;
            continue;
        };
        const offset: i32 = @intCast(series.length - history.count + i);
        const x = r.left + @divTrunc((r.right - r.left) * offset, series.length - 1);
        const height: u128 = @intCast(r.bottom - r.top);
        const y = r.bottom - @as(i32, @intCast(height * @min(value, max) / max));
        if (previous) {
            _ = c.LineTo(dc, x, y);
        } else {
            _ = c.MoveToEx(dc, x, y, null);
            _ = c.SetPixelV(dc, x, y, color);
        }
        previous = true;
    }
}

fn line(dc: c.HDC, x0: i32, y0: i32, x1: i32, y1: i32) void {
    _ = c.MoveToEx(dc, x0, y0, null);
    _ = c.LineTo(dc, x1, y1);
}
