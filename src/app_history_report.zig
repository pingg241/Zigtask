const std = @import("std");
const w = @import("win.zig").wide;
const decimal = @import("win.zig").decimal;
const model = @import("app_model.zig");

/// Uses only the in-memory process observations, not the current window inventory.
pub fn render(allocator: std.mem.Allocator, history: *const model.History, now: u64) ![:0]u16 {
    @setEvalBranchQuota(3000);
    var out: std.ArrayList(u16) = .empty;
    errdefer out.deinit(allocator);
    try out.appendSlice(allocator, w("Processes observed with visible windows during this Zigtask run.\r\nOnly observations last seen in the past 5 minutes are listed, including windows that have closed. Names are observations, not live process identifiers. Nothing is written to disk.\r\n\r\n"));
    var indices: [model.Table.limit]u16 = undefined;
    const recent = history.recent(now, &indices);
    if (recent.len == 0) try out.appendSlice(allocator, w("No recent observations. Open Applications or enable background observation.\r\n"));
    for (recent[0..@min(recent.len, 32)]) |i| {
        const entry = &history.rows[i];
        const name = entry.name.get();
        if (name.len == 0) {
            try out.appendSlice(allocator, w("Unknown process"));
        } else {
            for (name) |ch| {
                try out.append(allocator, if (ch < 32 or (ch >= 0x202a and ch <= 0x202e)) ' ' else ch);
            }
        }
        var base: [128]u16 = undefined;
        var cpu: [32]u16 = undefined;
        var peak: [32]u16 = undefined;
        const cpu_text = if (entry.totals.work) |ticks| decimal("{d}.{d} s", .{ ticks / 10_000_000, (ticks % 10_000_000) / 1_000_000 }, &cpu) else w("--");
        const memory = if (entry.totals.peak_memory) |bytes| decimal("{d} MiB", .{bytes / (1024 * 1024)}, &peak) else w("--");
        try out.appendSlice(allocator, decimal(" | PID {d} | Last seen {d} s ago | CPU ", .{
            entry.id.pid, (now - entry.last_seen) / 1000,
        }, &base));
        try out.appendSlice(allocator, cpu_text);
        try out.appendSlice(allocator, w(" | Peak working set "));
        try out.appendSlice(allocator, memory);
        try out.appendSlice(allocator, w("\r\n"));
    }
    if (recent.len > 32) try out.appendSlice(allocator, w("\r\nOnly the latest 32 observations are shown.\r\n"));
    return out.toOwnedSliceSentinel(allocator, 0);
}
