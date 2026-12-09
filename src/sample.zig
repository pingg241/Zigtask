const std = @import("std");
const win = @import("win.zig");
const c = win.c;
const model = @import("model.zig");
pub const limit = 16384;

pub const Row = struct {
    counters: model.Counters,
    name: [260]u16,
    threads: u32,
    parent: u32,
    memory: ?usize = null,
    cpu: ?u16 = null,

    fn byPid(_: void, a: Row, b: Row) bool {
        return a.counters.id.pid < b.counters.id.pid;
    }
};

pub const Snapshot = struct {
    rows: std.ArrayListUnmanaged(Row) = .empty,
    times: ?model.SystemTime = null,
    cpu: ?u16 = null,
    memory: ?c.MEMORYSTATUSEX = null,
    truncated: bool = false,

    pub fn deinit(self: *Snapshot, allocator: std.mem.Allocator) void {
        self.rows.deinit(allocator);
    }

    pub fn lookup(self: *const Snapshot, pid: u32) ?*const Row {
        const i = std.sort.binarySearch(Row, self.rows.items, pid, struct {
            fn cmp(key: u32, row: Row) std.math.Order {
                return std.math.order(key, row.counters.id.pid);
            }
        }.cmp) orelse return null;
        return &self.rows.items[i];
    }

    pub fn collect(self: *Snapshot, previous: *const Snapshot, allocator: std.mem.Allocator) !void {
        self.rows.clearRetainingCapacity();
        self.truncated = false;
        self.times = systemTimes();
        self.cpu = if (self.times != null and previous.times != null) self.times.?.usage(previous.times.?) else null;
        const capacity = if (self.times != null and previous.times != null) self.times.?.capacity(previous.times.?) else null;
        var mem: c.MEMORYSTATUSEX = .{ .dwLength = @sizeOf(c.MEMORYSTATUSEX) };
        self.memory = if (c.GlobalMemoryStatusEx(&mem) != 0) mem else null;
        var started: c.FILETIME = undefined;
        c.GetSystemTimePreciseAsFileTime(&started);
        const snap = c.CreateToolhelp32Snapshot(c.TH32CS_SNAPPROCESS, 0);
        if (snap == c.INVALID_HANDLE_VALUE) return error.SnapshotFailed;
        defer _ = c.CloseHandle(snap);
        var entry: c.PROCESSENTRY32W = .{ .dwSize = @sizeOf(c.PROCESSENTRY32W) };
        if (c.Process32FirstW(snap, &entry) == 0) return error.EnumerationFailed;
        while (true) {
            var row = Row{
                .counters = .{ .id = .{ .pid = entry.th32ProcessID, .born = 0 }, .work = 0 },
                .name = entry.szExeFile,
                .threads = entry.cntThreads,
                .parent = entry.th32ParentProcessID,
            };
            row.name[row.name.len - 1] = 0;
            readCounters(&row, win.ticks(started));
            if (capacity) |span| {
                if (previous.lookup(row.counters.id.pid)) |old| row.cpu = row.counters.delta(old.counters, span);
            }
            try self.rows.append(allocator, row);
            if (c.Process32NextW(snap, &entry) == 0) {
                if (c.GetLastError() != c.ERROR_NO_MORE_FILES) return error.EnumerationFailed;
                break;
            }
            if (self.rows.items.len == limit) {
                self.truncated = true;
                break;
            }
        }
        std.sort.pdq(Row, self.rows.items, {}, Row.byPid);
    }
};

fn systemTimes() ?model.SystemTime {
    // GetSystemTimes reports only the caller's group on multi-group hosts.
    if (c.GetActiveProcessorGroupCount() > 1) return null;
    var idle: c.FILETIME = undefined;
    var kernel: c.FILETIME = undefined;
    var user: c.FILETIME = undefined;
    if (c.GetSystemTimes(&idle, &kernel, &user) == 0) return null;
    return .{ .total = win.ticks(kernel) + win.ticks(user), .idle = win.ticks(idle) };
}

fn processTimes(handle: c.HANDLE, pid: u32) ?model.Counters {
    var created: c.FILETIME = undefined;
    var ended: c.FILETIME = undefined;
    var kernel: c.FILETIME = undefined;
    var user: c.FILETIME = undefined;
    if (c.GetProcessTimes(handle, &created, &ended, &kernel, &user) == 0) return null;
    return .{ .id = .{ .pid = pid, .born = win.ticks(created) }, .work = win.ticks(kernel) + win.ticks(user) };
}

fn readCounters(row: *Row, snapshot_start: u64) void {
    const pid = row.counters.id.pid;
    const handle = c.OpenProcess(c.PROCESS_QUERY_LIMITED_INFORMATION, 0, pid) orelse return;
    defer _ = c.CloseHandle(handle);
    const times = processTimes(handle, pid) orelse return;
    // A new holder of a recycled PID cannot supply counters for this snapshot.
    if (times.id.born > snapshot_start) return;
    row.counters = times;
    var memory: c.PROCESS_MEMORY_COUNTERS = undefined;
    if (c.GetProcessMemoryInfo(handle, &memory, @sizeOf(@TypeOf(memory))) != 0) row.memory = memory.WorkingSetSize;
}

// All live detail queries use the same revalidated handle.
pub fn pathFor(id: model.Identity, buf: []u16) ?[:0]const u16 {
    if (id.born == 0) return null;
    const h = c.OpenProcess(c.PROCESS_QUERY_LIMITED_INFORMATION, 0, id.pid) orelse return null;
    defer _ = c.CloseHandle(h);
    const current = processTimes(h, id.pid) orelse return null;
    if (!current.id.same(id)) return null;
    var len: u32 = @intCast(buf.len);
    if (c.QueryFullProcessImageNameW(h, 0, buf.ptr, &len) == 0 or len >= buf.len) return null;
    buf[len] = 0;
    return buf[0..len :0];
}
