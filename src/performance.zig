const win = @import("win.zig");
const c = win.c;
const w = win.wide;
const series = @import("history.zig");
const rates = @import("rates.zig");
const device_history = @import("device_history.zig");
const style = @import("graph_style.zig");

const Metric = enum {
    cpu,
    ram,
    disk,
    network,
    gpu,
    commit,

    fn label(self: Metric) [:0]const u16 {
        return switch (self) {
            .cpu => w("CPU utilization (0–100%)"),
            .ram => w("Physical memory in use (0–100%)"),
            .disk => w("All physical disks"),
            .network => w("Physical Ethernet and Wi-Fi"),
            .gpu => w("Busiest GPU engine (0–100%)"),
            .commit => w("System commit (0–100% of current limit)"),
        };
    }
};

pub fn systemHighContrast() bool {
    var cfg: c.HIGHCONTRASTW = .{ .cbSize = @sizeOf(c.HIGHCONTRASTW) };
    return c.SystemParametersInfoW(c.SPI_GETHIGHCONTRAST, cfg.cbSize, &cfg, 0) != 0 and cfg.dwFlags & c.HCF_HIGHCONTRASTON != 0;
}

fn palette(high_contrast: bool) style.Palette {
    return style.palette(high_contrast, c.GetSysColor(c.COLOR_WINDOWTEXT), c.GetSysColor(c.COLOR_HIGHLIGHT), c.GetSysColor(c.COLOR_3DSHADOW));
}

pub fn draw(dc: c.HDC, bounds: c.RECT, history: *const series.History, dpi: u32, font: c.HFONT, high_contrast: bool) void {
    const old_pen = c.SelectObject(dc, c.GetStockObject(c.DC_PEN));
    defer _ = c.SelectObject(dc, old_pen);
    const old_font = c.SelectObject(dc, if (font != null) font else c.GetStockObject(c.DEFAULT_GUI_FONT));
    defer _ = c.SelectObject(dc, old_font);
    _ = c.SetBkMode(dc, c.TRANSPARENT);

    const scale = c.MulDiv(20, @intCast(dpi), 96);
    const columns: i32 = if (bounds.right >= c.MulDiv(620, @intCast(dpi), 96)) 2 else 1;
    const metrics = .{ Metric.cpu, Metric.ram, Metric.disk, Metric.network, Metric.gpu, Metric.commit };
    const rows = @divTrunc(@as(i32, metrics.len) + columns - 1, columns);
    const colors = palette(high_contrast);
    inline for (metrics, 0..) |metric, i| {
        const col = @mod(@as(i32, i), columns);
        const row = @divTrunc(@as(i32, i), columns);
        chart(dc, .{
            .left = @divTrunc(bounds.right * col, columns),
            .top = @divTrunc(bounds.bottom * row, rows),
            .right = @divTrunc(bounds.right * (col + 1), columns),
            .bottom = @divTrunc(bounds.bottom * (row + 1), rows),
        }, history, scale, metric, metric.label(), colors);
    }
}

pub fn drawDevice(dc: c.HDC, bounds: c.RECT, track: *const device_history.Track, dpi: u32, font: c.HFONT, high_contrast: bool) void {
    const kind = track.kind() orelse return;
    const title = track.label() orelse return;
    const old_pen = c.SelectObject(dc, c.GetStockObject(c.DC_PEN));
    defer _ = c.SelectObject(dc, old_pen);
    const old_font = c.SelectObject(dc, if (font != null) font else c.GetStockObject(c.DEFAULT_GUI_FONT));
    defer _ = c.SelectObject(dc, old_font);
    _ = c.SetBkMode(dc, c.TRANSPARENT);
    const scale = c.MulDiv(20, @intCast(dpi), 96);
    const colors = palette(high_contrast);
    switch (kind) {
        .disk => chart(dc, bounds, track, scale, .disk, title, colors),
        .network => chart(dc, bounds, track, scale, .network, title, colors),
    }
}

fn rateAt(history: anytype, i: usize, comptime metric: Metric) rates.Pair {
    return if (@TypeOf(history.*) == device_history.Track)
        history.at(i)
    else
        @field(history.at(i), @tagName(metric));
}

fn chart(dc: c.HDC, r: c.RECT, history: anytype, row_height: i32, comptime metric: Metric, label: [:0]const u16, colors: style.Palette) void {
    const throughput = metric == .disk or metric == .network;
    const x0 = r.left + 5;
    const x1 = r.right - 6;
    const top = r.top + row_height * @as(i32, if (throughput) 2 else 1);
    const bottom = r.bottom - 7;
    if (x1 <= x0 or bottom <= top) return;
    const ink = c.GetSysColor(c.COLOR_WINDOWTEXT);
    _ = c.SetTextColor(dc, ink);
    _ = c.TextOutW(dc, x0, r.top + 2, label.ptr, @intCast(label.len));

    var max: u64 = 1000;
    if (throughput) {
        max = 1024;
        for (0..history.count) |i| {
            const sample = rateAt(history, i, metric);
            max = @max(max, sample.first orelse 0, sample.second orelse 0);
        }
        const last: rates.Pair = if (history.count == 0) .{} else rateAt(history, history.count - 1, metric);
        const control = c.SaveDC(dc);
        if (control != 0) {
            _ = c.IntersectClipRect(dc, x0, r.top, x1, top);
            var buf: [65]u16 = undefined;
            var rate_buf: [32]u8 = undefined;
            const a = win.decimal("{s}{s} {s}", .{ if (metric == .disk) "Read" else "Receive", if (colors.high_contrast) " (solid)" else "", rates.format(last.first, &rate_buf) }, &buf);
            _ = c.SetTextColor(dc, colors.primary);
            _ = c.TextOutW(dc, x0, r.top + row_height, a.ptr, @intCast(a.len));
            var size: c.SIZE = .{};
            _ = c.GetTextExtentPoint32W(dc, a.ptr, @intCast(a.len), &size);
            const b = win.decimal("{s}{s} {s}", .{ if (metric == .disk) "Write" else "Send", if (colors.high_contrast) " (dashed)" else "", rates.format(last.second, &rate_buf) }, &buf);
            const bx = x0 + size.cx + 14;
            _ = c.SetTextColor(dc, colors.secondary);
            _ = c.TextOutW(dc, bx, r.top + row_height, b.ptr, @intCast(b.len));
            size = .{};
            _ = c.GetTextExtentPoint32W(dc, b.ptr, @intCast(b.len), &size);
            const cap = win.decimal("Max axis {s}", .{rates.format(max, &rate_buf)}, &buf);
            _ = c.SetTextColor(dc, ink);
            _ = c.TextOutW(dc, bx + size.cx + 14, r.top + row_height, cap.ptr, @intCast(cap.len));
            _ = c.RestoreDC(dc, control);
        }
    }
    _ = c.SetDCPenColor(dc, colors.grid);
    if (colors.high_contrast) {
        line(dc, x0, top, x1, top);
        line(dc, x0, bottom, x1, bottom);
    } else {
        for (0..5) |i| {
            const y = top + @divTrunc((bottom - top) * @as(i32, @intCast(i)), 4);
            line(dc, x0, y, x1, y);
        }
    }
    line(dc, x0, top, x0, bottom);
    line(dc, x1, top, x1, bottom);

    const plot: c.RECT = .{ .left = x0, .right = x1, .top = top, .bottom = bottom };
    trace(dc, plot, history, max, colors.primary, metric, false, .solid);
    if (throughput) trace(dc, plot, history, max, colors.secondary, metric, true, style.stroke(colors.high_contrast, true));
}

fn trace(dc: c.HDC, r: c.RECT, history: anytype, max: u64, color: c.COLORREF, comptime metric: Metric, comptime second: bool, stroke: style.Stroke) void {
    _ = c.SetDCPenColor(dc, color);
    const pen = if (stroke == .dashed) c.CreatePen(c.PS_DASH, 1, color) else null;
    defer if (pen != null) {
        _ = c.DeleteObject(pen);
    };
    const old = if (pen != null) c.SelectObject(dc, pen) else null;
    defer if (old != null) {
        _ = c.SelectObject(dc, old);
    };
    // Draw each contiguous run with one GDI polyline. In contrast mode this
    // preserves both real gaps and the pen pattern across short segments.
    const length = if (@TypeOf(history.*) == device_history.Track) device_history.capacity else series.length;
    var points: [length]c.POINT = undefined;
    var count: usize = 0;
    for (0..history.count) |i| {
        const value = (if (metric == .disk or metric == .network) blk: {
            const pair = rateAt(history, i, metric);
            break :blk if (second) pair.second else pair.first;
        } else if (@field(history.at(i), @tagName(metric))) |v| @as(?u64, v) else null) orelse {
            drawRun(dc, points[0..count], color);
            count = 0;
            continue;
        };
        const offset: i32 = @intCast(length - history.count + i);
        const x = r.left + @divTrunc((r.right - r.left) * offset, length - 1);
        const height: u128 = @intCast(r.bottom - r.top);
        const y = r.bottom - @as(i32, @intCast(height * @min(value, max) / max));
        points[count] = .{ .x = x, .y = y };
        count += 1;
    }
    drawRun(dc, points[0..count], color);
}

fn drawRun(dc: c.HDC, points: []const c.POINT, color: c.COLORREF) void {
    if (points.len == 1) {
        _ = c.SetPixelV(dc, points[0].x, points[0].y, color);
    } else if (points.len > 1) {
        _ = c.Polyline(dc, points.ptr, @intCast(points.len));
    }
}

fn line(dc: c.HDC, x0: i32, y0: i32, x1: i32, y1: i32) void {
    _ = c.MoveToEx(dc, x0, y0, null);
    _ = c.LineTo(dc, x1, y1);
}
