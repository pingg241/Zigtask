const win = @import("win.zig");
const c = win.c;
const w = win.wide;
const series = @import("history.zig");

const Metric = enum { cpu, ram };

pub fn draw(dc: c.HDC, bounds: c.RECT, history: *const series.History, dpi: u32, font: c.HFONT) void {
    const old_pen = c.SelectObject(dc, c.GetStockObject(c.DC_PEN));
    defer _ = c.SelectObject(dc, old_pen);
    const old_font = if (font != null) c.SelectObject(dc, font) else c.SelectObject(dc, c.GetStockObject(c.DEFAULT_GUI_FONT));
    defer _ = c.SelectObject(dc, old_font);
    _ = c.SetBkMode(dc, c.TRANSPARENT);
    _ = c.SetTextColor(dc, c.GetSysColor(c.COLOR_WINDOWTEXT));

    const padding = c.MulDiv(24, @intCast(dpi), 96);
    const middle = @divTrunc(bounds.bottom, 2);
    chart(dc, .{ .left = 0, .top = 0, .right = bounds.right, .bottom = middle }, history, padding, .cpu, w("CPU utilization • last 60 samples • 0–100%"));
    chart(dc, .{ .left = 0, .top = middle, .right = bounds.right, .bottom = bounds.bottom }, history, padding, .ram, w("Physical memory in use • last 60 samples • 0–100%"));
}

fn chart(dc: c.HDC, r: c.RECT, history: *const series.History, padding: i32, comptime field: Metric, label: [:0]const u16) void {
    const x0 = r.left + 5;
    const x1 = r.right - 6;
    const top = r.top + padding;
    const bottom = r.bottom - 7;
    if (x1 <= x0 or bottom <= top) return;

    _ = c.TextOutW(dc, x0, r.top + 3, label.ptr, @intCast(label.len));
    _ = c.SetDCPenColor(dc, c.GetSysColor(c.COLOR_3DSHADOW));
    for (0..5) |i| {
        const y = top + @divTrunc((bottom - top) * @as(i32, @intCast(i)), 4);
        line(dc, x0, y, x1, y);
    }
    line(dc, x0, top, x0, bottom);
    line(dc, x1, top, x1, bottom);
    _ = c.SetDCPenColor(dc, c.GetSysColor(c.COLOR_HIGHLIGHT));

    var previous = false;
    for (0..history.count) |i| {
        const value = @field(history.at(i), @tagName(field)) orelse {
            previous = false;
            continue;
        };
        const offset: i32 = @intCast(series.length - history.count + i);
        const x = x0 + @divTrunc((x1 - x0) * offset, series.length - 1);
        const y = bottom - @divTrunc((bottom - top) * @as(i32, @min(value, 1000)), 1000);
        if (previous) {
            _ = c.LineTo(dc, x, y);
        } else {
            _ = c.MoveToEx(dc, x, y, null);
            _ = c.SetPixelV(dc, x, y, c.GetSysColor(c.COLOR_HIGHLIGHT));
        }
        previous = true;
    }
}

fn line(dc: c.HDC, x0: i32, y0: i32, x1: i32, y1: i32) void {
    _ = c.MoveToEx(dc, x0, y0, null);
    _ = c.LineTo(dc, x1, y1);
}
