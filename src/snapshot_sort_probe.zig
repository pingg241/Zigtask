const std = @import("std");
const win = @import("win.zig");
const sample = @import("sample.zig");
const CpuSampler = @import("cpu_fallback.zig").Sampler;
const c = win.c;
const alloc = std.heap.page_allocator;

const Trial = struct {
    rows: [2]sample.Snapshot = .{ .{}, .{} },
    cpu: CpuSampler = .{},
    keys: std.ArrayList(u64) = .empty,
    front: u1 = 0,

    fn run(self: *Trial, hz: u64, comptime compact: bool) ?u64 {
        const next = self.front ^ 1;
        var start: c.LARGE_INTEGER = undefined;
        var end: c.LARGE_INTEGER = undefined;
        if (c.QueryPerformanceCounter(&start) == 0) return null;
        self.rows[next].collect(&self.rows[self.front], alloc, &self.cpu, if (compact) &self.keys else null, false) catch return null;
        if (c.QueryPerformanceCounter(&end) == 0 or end.QuadPart < start.QuadPart) return null;
        self.front = next;
        if (self.rows[next].truncated or self.rows[next].rows.items.len == 0) return null;
        return @intCast((@as(u128, @intCast(end.QuadPart - start.QuadPart)) * 1_000_000) / hz);
    }

    fn deinit(self: *Trial) void {
        for (&self.rows) |*s| s.deinit(alloc);
        self.keys.deinit(alloc);
        self.cpu.close();
    }

    fn items(self: *const Trial) []const sample.Row {
        return self.rows[self.front].rows.items;
    }
};

fn sameInventory(a: []const sample.Row, b: []const sample.Row) bool {
    if (a.len != b.len) return false;
    for (a, b) |*x, *y| if (!x.counters.id.same(y.counters.id)) return false;
    return true;
}

pub fn main() !void {
    const out = c.GetStdHandle(c.STD_OUTPUT_HANDLE);
    if (out == null or out == c.INVALID_HANDLE_VALUE) return error.NoOutput;
    var frequency: c.LARGE_INTEGER = undefined;
    if (c.QueryPerformanceFrequency(&frequency) == 0 or frequency.QuadPart <= 0) return error.TimerUnavailable;
    const hz: u64 = @intCast(frequency.QuadPart);
    try write(out, "pair,first,baseline_rows,compact_rows,same_inventory,baseline_us,compact_us\r\n");
    var old: Trial = .{};
    var compact: Trial = .{};
    defer old.deinit();
    defer compact.deinit();
    const warmup = 4;
    for (0..warmup + 32) |i| {
        if (i != 0) c.Sleep(250);
        const baseline_first = i % 2 == 0;
        const a, const b = if (baseline_first)
            .{ old.run(hz, false), compact.run(hz, true) }
        else blk: {
            const b = compact.run(hz, true);
            const a = old.run(hz, false);
            break :blk .{ a, b };
        };
        if (i < warmup) continue;
        const rows_a = old.items();
        const rows_b = compact.items();
        var line: [144]u8 = undefined;
        try write(out, try std.fmt.bufPrint(&line, "{d},{s},{d},{d},{d},{d},{d}\r\n", .{
            i - warmup + 1,
            if (baseline_first) "baseline" else "compact",
            rows_a.len,
            rows_b.len,
            @intFromBool(a != null and b != null and sameInventory(rows_a, rows_b)),
            a orelse 0,
            b orelse 0,
        }));
    }
}

fn write(out: c.HANDLE, bytes: []const u8) !void {
    var written: c.DWORD = 0;
    if (c.WriteFile(out, bytes.ptr, @intCast(bytes.len), &written, null) == 0 or written != bytes.len)
        return error.WriteFailed;
}
