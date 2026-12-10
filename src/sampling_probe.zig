const std = @import("std");
const win = @import("win.zig");
const sample = @import("sample.zig");
const CpuSampler = @import("cpu_fallback.zig").Sampler;
const c = win.c;

const alloc = std.heap.page_allocator;
const warmup = 3;
const samples = 30;
const interval_ms = 500;

pub fn main() !void {
    const stdout = c.GetStdHandle(c.STD_OUTPUT_HANDLE);
    if (stdout == null or stdout == c.INVALID_HANDLE_VALUE) return error.NoOutput;
    var frequency: c.LARGE_INTEGER = undefined;
    if (c.QueryPerformanceFrequency(&frequency) == 0 or frequency.QuadPart <= 0) return error.TimerUnavailable;
    if (!write(stdout, "mode,iteration,status,processes,microseconds\r\n")) return error.WriteFailed;
    const hz: u64 = @intCast(frequency.QuadPart);
    const processes_ok = measure(stdout, hz, false);
    const sessions_ok = measure(stdout, hz, true);
    if (!processes_ok or !sessions_ok) return error.ProbeIncomplete;
}

fn measure(out: c.HANDLE, hz: u64, with_sessions: bool) bool {
    var snapshots: [2]sample.Snapshot = .{ .{}, .{} };
    defer for (&snapshots) |*s| s.deinit(alloc);
    var cpu: CpuSampler = .{};
    defer cpu.close();
    var front: usize = 0;
    var all_ok = true;

    for (0..warmup + samples) |i| {
        if (i != 0) c.Sleep(interval_ms);
        const next = front ^ 1;
        var start: c.LARGE_INTEGER = undefined;
        var end: c.LARGE_INTEGER = undefined;
        const began = c.QueryPerformanceCounter(&start) != 0;
        const collected = if (snapshots[next].collect(&snapshots[front], alloc, &cpu, with_sessions)) |_| true else |_| false;
        const ended = c.QueryPerformanceCounter(&end) != 0;
        const elapsed: ?u64 = if (began and ended and start.QuadPart >= 0 and end.QuadPart >= start.QuadPart)
            @intCast((@as(u128, @intCast(end.QuadPart - start.QuadPart)) * 1_000_000) / hz)
        else
            null;
        if (collected) front = next;
        if (i < warmup) continue;
        var line: [128]u8 = undefined;
        const status = if (!collected) "collect_failed" else if (elapsed == null) "timer_failed" else if (snapshots[front].rows.items.len == 0) "empty" else if (snapshots[front].truncated) "truncated" else "ok";
        const record = std.fmt.bufPrint(&line, "{s},{d},{s},{d},{d}\r\n", .{
            if (with_sessions) "process_session_ids" else "processes",
            i - warmup + 1,
            status,
            if (collected) snapshots[front].rows.items.len else 0,
            elapsed orelse 0,
        }) catch return false;
        if (!write(out, record) or !std.mem.eql(u8, status, "ok")) all_ok = false;
    }
    return all_ok;
}

fn write(out: c.HANDLE, bytes: []const u8) bool {
    var written: c.DWORD = 0;
    return c.WriteFile(out, bytes.ptr, @intCast(bytes.len), &written, null) != 0 and written == bytes.len;
}
