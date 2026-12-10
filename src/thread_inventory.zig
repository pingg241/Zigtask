const std = @import("std");
const win = @import("win.zig");
const c = win.c;
const sampler = @import("sample.zig");
const Identity = @import("model.zig").Identity;

pub const State = enum { unavailable, gone, canceled, ready, partial };

const Row = struct {
    tid: u32,
    base_priority: i32,
    cpu_ticks: ?u64,
};

pub const Inventory = struct {
    const limit = 256;
    rows: [limit]Row = undefined,
    count: usize = 0,
    state: State = .unavailable,

    pub fn items(self: *const Inventory) []const Row {
        return self.rows[0..self.count];
    }

    pub fn collect(self: *Inventory, id: Identity, canceled: *const std.atomic.Value(bool)) void {
        self.count = 0;
        self.state = .unavailable;
        if (canceled.load(.acquire)) {
            self.state = .canceled;
            return;
        }
        const owner = sampler.openLive(id) orelse {
            self.state = .gone;
            return;
        };
        defer _ = c.CloseHandle(owner);

        var timestamp: c.FILETIME = undefined;
        c.GetSystemTimePreciseAsFileTime(&timestamp);
        const started = win.ticks(timestamp);
        const snap = c.CreateToolhelp32Snapshot(c.TH32CS_SNAPTHREAD, 0);
        if (snap == c.INVALID_HANDLE_VALUE) return;
        defer _ = c.CloseHandle(snap);
        var entry: c.THREADENTRY32 = .{ .dwSize = @sizeOf(c.THREADENTRY32) };
        if (c.Thread32First(snap, &entry) == 0) return;
        var complete = true;
        while (true) {
            if (canceled.load(.acquire)) {
                self.count = 0;
                self.state = .canceled;
                return;
            }
            if (entry.dwSize >= @offsetOf(c.THREADENTRY32, "tpBasePri") + @sizeOf(c.LONG) and
                entry.th32OwnerProcessID == id.pid)
            {
                if (self.count == self.rows.len) {
                    complete = false;
                    break;
                }
                self.rows[self.count] = .{
                    .tid = entry.th32ThreadID,
                    .base_priority = entry.tpBasePri,
                    .cpu_ticks = threadCpu(id, entry.th32ThreadID, started),
                };
                self.count += 1;
            }
            // Toolhelp may modify dwSize; reset it before the next iteration.
            entry.dwSize = @sizeOf(c.THREADENTRY32);
            if (c.Thread32Next(snap, &entry) == 0) {
                if (c.GetLastError() != c.ERROR_NO_MORE_FILES) complete = false;
                break;
            }
        }
        if (c.WaitForSingleObject(owner, 0) != c.WAIT_TIMEOUT) {
            self.count = 0;
            self.state = .gone;
            return;
        }
        std.sort.pdq(Row, self.rows[0..self.count], {}, struct {
            fn less(_: void, lhs: Row, rhs: Row) bool {
                return lhs.tid < rhs.tid;
            }
        }.less);
        self.state = if (complete) .ready else .partial;
    }

    pub fn text(self: *const Inventory, allocator: std.mem.Allocator) ![:0]u16 {
        @setEvalBranchQuota(3000);
        var out: std.ArrayList(u16) = .empty;
        defer out.deinit(allocator);
        const w = win.wide;
        try out.appendSlice(allocator, w("Read-only sampled thread IDs. CPU time is cumulative, not CPU utilization.\r\n\r\n"));
        try out.appendSlice(allocator, switch (self.state) {
            .unavailable => w("The thread snapshot could not be read.\r\n"),
            .gone => w("The original process could not be verified or has exited.\r\n"),
            .canceled => w("Inspection canceled.\r\n"),
            .ready => if (self.count == 0) w("No owned threads present in the sample.\r\n") else w("Thread ID  |  Base priority  |  CPU time\r\n"),
            .partial => w("Partial sample (scan failed or reached 256 threads).\r\nThread ID  |  Base priority  |  CPU time\r\n"),
        });
        for (self.items()) |row| {
            var duration: [48]u8 = undefined;
            const time = if (row.cpu_ticks) |ticks|
                std.mem.print(&duration, "{d}.{d:0>3} s", .{ ticks / 10_000_000, ticks / 10_000 % 1000 }) catch "--"
            else
                "--";
            var line: [100]u16 = undefined;
            try out.appendSlice(allocator, win.decimal("{d}  |  {d}  |  {s}\r\n", .{ row.tid, row.base_priority, time }, &line));
        }
        return out.toOwnedSliceSentinel(allocator, 0);
    }
};

fn threadCpu(process: Identity, tid: u32, sampled_at: u64) ?u64 {
    const handle = c.OpenThread(c.THREAD_QUERY_LIMITED_INFORMATION, 0, tid) orelse return null;
    defer _ = c.CloseHandle(handle);
    if (c.GetProcessIdOfThread(handle) != process.pid) return null;
    var born: c.FILETIME = undefined;
    var ended: c.FILETIME = undefined;
    var kernel: c.FILETIME = undefined;
    var user: c.FILETIME = undefined;
    if (c.GetThreadTimes(handle, &born, &ended, &kernel, &user) == 0) return null;
    const created = win.ticks(born);
    if (created < process.born or created > sampled_at) return null;
    return win.ticks(kernel) +| win.ticks(user);
}
