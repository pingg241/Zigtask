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

fn coverage(a: []const sample.Row, b: []const sample.Row) struct { same_observed: bool, unknown: usize } {
    if (a.len != b.len) return .{ .same_observed = false, .unknown = 0 };
    var unknown: usize = 0;
    for (a, b) |*x, *y| {
        if (!std.meta.eql(x.counters.id, y.counters.id)) return .{ .same_observed = false, .unknown = 0 };
        unknown += @intFromBool(x.counters.id.born == 0);
    }
    return .{ .same_observed = true, .unknown = unknown };
}

pub fn main() !void {
    const out = c.GetStdHandle(c.STD_OUTPUT_HANDLE);
    if (out == null or out == c.INVALID_HANDLE_VALUE) return error.NoOutput;
    var frequency: c.LARGE_INTEGER = undefined;
    if (c.QueryPerformanceFrequency(&frequency) == 0 or frequency.QuadPart <= 0) return error.TimerUnavailable;
    const hz: u64 = @intCast(frequency.QuadPart);
    if (c.GetEnvironmentVariableW(win.wide("ZT_EXACT_SORT_INPUT"), null, 0) != 0) {
        return sortOnly(out, hz);
    }
    try write(out, "pair,first,baseline_rows,compact_rows,same_observed,unknown_births,baseline_us,compact_us\r\n");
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
        const match = coverage(rows_a, rows_b);
        var line: [144]u8 = undefined;
        try write(out, try std.fmt.bufPrint(&line, "{d},{s},{d},{d},{d},{d},{d},{d}\r\n", .{
            i - warmup + 1,
            if (baseline_first) "baseline" else "compact",
            rows_a.len,
            rows_b.len,
            @intFromBool(a != null and b != null and match.same_observed),
            match.unknown,
            a orelse 0,
            b orelse 0,
        }));
    }
}

fn timeSort(data: []sample.Row, keys: ?*std.ArrayList(u64), hz: u64) ?u64 {
    var begin: c.LARGE_INTEGER = undefined;
    var end: c.LARGE_INTEGER = undefined;
    if (c.QueryPerformanceCounter(&begin) == 0) return null;
    sample.sortSnapshotRows(data, alloc, keys);
    if (c.QueryPerformanceCounter(&end) == 0 or end.QuadPart < begin.QuadPart) return null;
    return @intCast((@as(u128, @intCast(end.QuadPart - begin.QuadPart)) * 1_000_000_000) / hz);
}

fn sortOnly(out: c.HANDLE, hz: u64) !void {
    var capture: Trial = .{};
    defer capture.deinit();
    if (capture.run(hz, false) == null or capture.items().len < 16) return error.NotEnoughRows;
    const original = capture.items();
    const input = try alloc.dupe(sample.Row, original);
    defer alloc.free(input);
    const a = try alloc.dupe(sample.Row, original);
    defer alloc.free(a);
    const b = try alloc.dupe(sample.Row, original);
    defer alloc.free(b);
    try capture.keys.ensureTotalCapacity(alloc, original.len);
    var prng = std.Random.DefaultPrng.init(7141);
    const random = prng.random();
    try write(out, "shape,pair,first,rows,baseline_ns,compact_ns\r\n");
    for ([_][]const u8{ "pid_ordered", "partly_shuffled", "fully_shuffled" }, 0..) |shape, mode| {
        for (0..44) |i| {
            @memcpy(input, original);
            if (mode == 1) {
                for (0..input.len / 10) |_| {
                    std.mem.swap(sample.Row, &input[random.uintLessThan(usize, input.len)], &input[random.uintLessThan(usize, input.len)]);
                }
            } else if (mode == 2) random.shuffle(sample.Row, input);
            @memcpy(a, input);
            @memcpy(b, input);
            const baseline_first = i % 2 == 0;
            const baseline_ns, const compact_ns = if (baseline_first)
                .{ timeSort(a, null, hz), timeSort(b, &capture.keys, hz) }
            else blk: {
                const elapsed_b = timeSort(b, &capture.keys, hz);
                const elapsed_a = timeSort(a, null, hz);
                break :blk .{ elapsed_a, elapsed_b };
            };
            const same = coverage(a, b);
            if (!same.same_observed or !coverage(a, original).same_observed) return error.DifferentSortOutput;
            // Ensure sorted rows retain their captured payload, not only the keys.
            for (a, b, original) |*x, *y, *z| {
                if (x.counters.work != z.counters.work or y.counters.work != z.counters.work or
                    !std.mem.eql(u16, &x.name, &z.name) or !std.mem.eql(u16, &y.name, &z.name)) return error.DifferentSortOutput;
            }
            if (i < 4) continue;
            var line: [128]u8 = undefined;
            try write(out, try std.fmt.bufPrint(&line, "{s},{d},{s},{d},{d},{d}\r\n", .{
                shape,                                            i - 3,                                           if (baseline_first) "baseline" else "compact", original.len,
                baseline_ns orelse return error.TimerUnavailable, compact_ns orelse return error.TimerUnavailable,
            }));
        }
    }
}

fn write(out: c.HANDLE, bytes: []const u8) !void {
    var written: c.DWORD = 0;
    if (c.WriteFile(out, bytes.ptr, @intCast(bytes.len), &written, null) == 0 or written != bytes.len)
        return error.WriteFailed;
}
