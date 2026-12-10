const std = @import("std");
const win = @import("win.zig");
const integrity_model = @import("integrity_model.zig");
const c = win.c;
const model = @import("model.zig");
const cpu_fallback = @import("cpu_fallback.zig");
const pid_order = @import("pid_order.zig");
const io_model = @import("process_io_rates.zig");
const rates = @import("rates.zig");
pub const limit = 16384;

pub const Row = struct {
    counters: model.Counters,
    name: [260]u16,
    threads: u32,
    parent: u32,
    memory: ?Memory = null,
    cpu: ?u16 = null,
    work_delta: ?u64 = null,
    session: ?u32 = null,
    handles: ?u32 = null,
    io_index: ?u16 = null,
    architecture: ?Architecture = null,
    elevated: ?bool = null,

    fn pid(row: *const Row) u32 {
        return row.counters.id.pid;
    }

    fn byPid(_: void, a: Row, b: Row) bool {
        return a.pid() < b.pid();
    }
};

pub const Fields = struct {
    sessions: bool = false,
    handles: bool = false,
    io: bool = false,
    architecture: ?ArchitectureQuery = null,
    elevated: bool = false,
};

pub const Memory = struct { working_set: u64, private_commit: u64 };

const IoSample = struct { counts: io_model.Counts, speeds: rates.Pair };

pub const Snapshot = struct {
    io_items: std.ArrayList(IoSample) = .empty,
    io_tick: u64 = 0,
    rows: std.ArrayList(Row) = .empty,
    times: ?model.SystemTime = null,
    cpu_span: ?model.CapacitySample = null,
    capacity: ?u64 = null,
    cpu: ?u16 = null,
    memory: ?c.MEMORYSTATUSEX = null,
    truncated: bool = false,

    pub fn deinit(self: *Snapshot, allocator: std.mem.Allocator) void {
        self.rows.deinit(allocator);
        self.io_items.deinit(allocator);
    }

    pub fn ioRate(self: *const Snapshot, row: *const Row) rates.Pair {
        return if (row.io_index) |i| self.io_items.items[i].speeds else .{};
    }

    pub fn ioCounts(self: *const Snapshot, row: *const Row) ?io_model.Counts {
        return if (row.io_index) |i| self.io_items.items[i].counts else null;
    }

    pub fn lookupIndex(self: *const Snapshot, pid: u32) ?usize {
        return std.sort.binarySearch(Row, self.rows.items, pid, struct {
            fn cmp(key: u32, row: Row) std.math.Order {
                return std.math.order(key, row.counters.id.pid);
            }
        }.cmp);
    }

    pub fn lookup(self: *const Snapshot, pid: u32) ?*const Row {
        return &self.rows.items[self.lookupIndex(pid) orelse return null];
    }

    pub fn collect(self: *Snapshot, previous: *const Snapshot, allocator: std.mem.Allocator, fallback: *cpu_fallback.Sampler, order: *std.ArrayList(u64), fields: Fields) !void {
        self.rows.clearRetainingCapacity();
        self.io_items.clearRetainingCapacity();
        if (fields.io) self.io_tick = c.GetTickCount64();
        self.truncated = false;
        const groups = c.GetActiveProcessorGroupCount();
        var capacity: ?u64 = null;
        if (groups > 1) {
            self.times = null;
            var clock: u64 = undefined;
            c.QueryUnbiasedInterruptTimePrecise(&clock);
            const point: model.CapacitySample = .{
                .awake_100ns = clock,
                .processors = c.GetActiveProcessorCount(c.ALL_PROCESSOR_GROUPS),
                .groups = groups,
            };
            self.cpu_span = point;
            if (previous.cpu_span) |old| capacity = point.span(old);
            self.cpu = fallback.read();
        } else {
            self.cpu_span = null;
            self.times = systemTimes();
            self.cpu = null;
            if (self.times) |now| {
                if (previous.times) |old| {
                    self.cpu = now.usage(old);
                    capacity = now.capacity(old);
                }
            }
            if (fallback.query != null) fallback.close();
        }
        self.capacity = capacity;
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
            const old = previous.lookup(row.counters.id.pid);
            var counts: ?io_model.Counts = null;
            readCounters(&row, win.ticks(started), if (fields.sessions) .{ .previous = old } else null, fields, if (fields.io) &counts else null);
            if (counts) |readings| {
                const point: io_model.Point = .{ .counts = readings, .tick_ms = self.io_tick, .id = row.counters.id };
                const speed = if (old) |before| if (before.io_index) |previous_index|
                    io_model.delta(point, .{ .counts = previous.io_items.items[previous_index].counts, .tick_ms = previous.io_tick, .id = before.counters.id })
                else
                    rates.Pair{} else rates.Pair{};
                const index = self.io_items.items.len;
                // Optional telemetry must not fail the normal process snapshot.
                if (self.io_items.append(allocator, .{ .counts = readings, .speeds = speed })) |_| {
                    row.io_index = @intCast(index);
                } else |_| {}
            }
            if (old) |before| row.work_delta = row.counters.workDelta(before.counters);
            if (capacity) |span| if (row.work_delta) |work| {
                row.cpu = model.percent(work, span);
            };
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
        const collected = self.rows.items;
        if (collected.len < 2) return;
        for (collected[0 .. collected.len - 1], collected[1..]) |*a, *b| {
            if (a.pid() > b.pid()) break;
        } else return;
        order.ensureTotalCapacity(allocator, collected.len) catch {
            std.sort.pdq(Row, collected, {}, Row.byPid);
            return;
        };
        pid_order.sort(Row, collected, order.allocatedSlice(), Row.pid);
    }
};

fn systemTimes() ?model.SystemTime {
    var idle: c.FILETIME = undefined;
    var kernel: c.FILETIME = undefined;
    var user: c.FILETIME = undefined;
    if (c.GetSystemTimes(&idle, &kernel, &user) == 0) return null;
    return .{ .total = win.ticks(kernel) + win.ticks(user), .idle = win.ticks(idle) };
}

const ProcessTimes = struct {
    created: c.FILETIME,
    kernel: u64,
    user: u64,

    fn counters(self: ProcessTimes, pid: u32) model.Counters {
        return .{ .id = .{ .pid = pid, .born = win.ticks(self.created) }, .work = self.kernel + self.user };
    }
};

fn readProcessTimes(handle: c.HANDLE) ?ProcessTimes {
    var created: c.FILETIME = undefined;
    var ended: c.FILETIME = undefined;
    var kernel: c.FILETIME = undefined;
    var user: c.FILETIME = undefined;
    if (c.GetProcessTimes(handle, &created, &ended, &kernel, &user) == 0) return null;
    return .{ .created = created, .kernel = win.ticks(kernel), .user = win.ticks(user) };
}

fn processTimes(handle: c.HANDLE, pid: u32) ?model.Counters {
    const times = readProcessTimes(handle) orelse return null;
    return times.counters(pid);
}

const SessionLookup = struct { previous: ?*const Row };

fn readCounters(row: *Row, snapshot_start: u64, session: ?SessionLookup, fields: Fields, io: ?*?io_model.Counts) void {
    const pid = row.counters.id.pid;
    const handle = c.OpenProcess(c.PROCESS_QUERY_LIMITED_INFORMATION, 0, pid) orelse return;
    defer _ = c.CloseHandle(handle);
    const times = processTimes(handle, pid) orelse return;
    // A new holder of a recycled PID cannot supply counters for this snapshot.
    if (times.id.born > snapshot_start) return;
    row.counters = times;
    if (fields.handles) row.handles = queryHandleCount(handle);
    if (fields.architecture) |query| row.architecture = query.read(handle);
    if (fields.elevated) row.elevated = queryElevation(handle);
    if (io) |out| {
        var value: c.IO_COUNTERS = undefined;
        if (c.GetProcessIoCounters(handle, &value) != 0)
            out.* = .{ .read = value.ReadTransferCount, .written = value.WriteTransferCount };
    }
    if (session) |lookup| {
        if (lookup.previous) |old| {
            if (times.id.same(old.counters.id)) row.session = old.session;
        }
        // Keep the revalidated process handle open during this PID-based query.
        if (row.session == null) {
            var session_id: u32 = 0;
            if (c.ProcessIdToSessionId(pid, &session_id) != 0) row.session = session_id;
        }
    }
    var memory: c.PROCESS_MEMORY_COUNTERS_EX = undefined;
    if (c.GetProcessMemoryInfo(handle, @ptrCast(&memory), @sizeOf(@TypeOf(memory))) != 0) {
        row.memory = .{ .working_set = memory.WorkingSetSize, .private_commit = memory.PrivateUsage };
    }
}

fn queryHandleCount(handle: c.HANDLE) ?u32 {
    var count: u32 = undefined;
    return if (c.GetProcessHandleCount(handle, &count) != 0) count else null;
}

pub fn currentIdentity(pid: u32) ?model.Identity {
    if (pid == 0) return null;
    const handle = c.OpenProcess(c.PROCESS_QUERY_LIMITED_INFORMATION, 0, pid) orelse return null;
    defer _ = c.CloseHandle(handle);
    var code: c.DWORD = 0;
    if (c.GetExitCodeProcess(handle, &code) == 0 or code != c.STILL_ACTIVE) return null;
    const counters = processTimes(handle, pid) orelse return null;
    return if (counters.id.born != 0) counters.id else null;
}

pub const Architecture = struct {
    machine: u16,
    translated: bool,
};

pub const Affinity = struct {
    allowed: u7,
    active: u7,
};

pub const PackageIdentity = union(enum) {
    unavailable,
    unpackaged,
    name: []const u16,
};

// The public AppModel limit is 127 UTF-16 units, excluding the terminator.
pub const PackageBuffer = [128]u16;

fn queryPackage(h: c.HANDLE, output: *PackageBuffer) PackageIdentity {
    var len: u32 = output.len;
    return switch (c.GetPackageFullName(h, &len, output)) {
        c.APPMODEL_ERROR_NO_PACKAGE => .unpackaged,
        c.ERROR_SUCCESS => if (len > 1 and len <= output.len and output[len - 1] == 0)
            .{ .name = output[0 .. len - 1] }
        else
            .unavailable,
        else => .unavailable,
    };
}

pub const ProcessorGroups = struct {
    ids: [64]u16 = undefined,
    count: u8 = 0,

    pub fn items(self: *const ProcessorGroups) []const u16 {
        return self.ids[0..self.count];
    }
};

pub const Details = struct {
    image: ?[:0]const u16,
    package: PackageIdentity,
    handles: ?u32,
    priority_class: ?u32,
    io: ?c.IO_COUNTERS,
    architecture: ?Architecture,
    elevated: ?bool,
    integrity_rid: ?u32,
    started_utc: ?c.SYSTEMTIME,
    user_ticks: u64,
    kernel_ticks: u64,
    affinity: ?Affinity,
    groups: ?ProcessorGroups,
    memory_priority: ?u32,
};

fn queryProcessorGroups(handle: c.HANDLE) ?ProcessorGroups {
    var result: ProcessorGroups = .{};
    var count: u16 = result.ids.len;
    if (c.GetProcessGroupAffinity(handle, &count, &result.ids) == 0 or count == 0 or count > result.ids.len) return null;
    std.sort.pdq(u16, result.ids[0..count], {}, std.sort.asc(u16));
    for (result.ids[0 .. count - 1], result.ids[1..count]) |a, b| if (a == b) return null;
    result.count = @intCast(count);
    return result;
}

fn queryMemoryPriority(handle: c.HANDLE) ?u32 {
    var info: c.MEMORY_PRIORITY_INFORMATION = undefined;
    if (c.GetProcessInformation(handle, c.ProcessMemoryPriority, &info, @sizeOf(@TypeOf(info))) == 0) return null;
    return info.MemoryPriority;
}

pub fn hasSingleProcessorGroup() bool {
    return c.GetActiveProcessorGroupCount() == 1;
}

fn queryAffinity(h: c.HANDLE) ?Affinity {
    // A primary-group mask on a multi-group machine is not a process-wide count.
    if (!hasSingleProcessorGroup()) return null;
    var allowed: c.DWORD_PTR = 0;
    var active: c.DWORD_PTR = 0;
    if (c.GetProcessAffinityMask(h, &allowed, &active) == 0 or allowed == 0 or allowed & ~active != 0) return null;
    return .{ .allowed = @popCount(allowed), .active = @popCount(active) };
}

pub const ArchitectureQuery = struct {
    const Api = *const fn (c.HANDLE, *u16, *u16) callconv(.winapi) c.BOOL;
    api: ?Api,

    pub fn load() ArchitectureQuery {
        const kernel = c.GetModuleHandleW(win.wide("kernel32.dll")) orelse return .{ .api = null };
        const export_ptr = c.GetProcAddress(kernel, "IsWow64Process2") orelse return .{ .api = null };
        return .{ .api = @ptrCast(export_ptr) };
    }

    pub fn read(self: ArchitectureQuery, handle: c.HANDLE) ?Architecture {
        const api = self.api orelse return null;
        var process_machine: u16 = 0;
        var native_machine: u16 = 0;
        if (api(handle, &process_machine, &native_machine) == 0) return null;
        const translated = process_machine != c.IMAGE_FILE_MACHINE_UNKNOWN;
        const machine = if (translated) process_machine else native_machine;
        return if (machine != c.IMAGE_FILE_MACHINE_UNKNOWN) .{ .machine = machine, .translated = translated } else null;
    }
};

fn openQueryToken(h: c.HANDLE) ?c.HANDLE {
    var token: c.HANDLE = null;
    if (c.OpenProcessToken(h, c.TOKEN_QUERY, &token) == 0 or token == null) return null;
    return token;
}

fn queryElevation(h: c.HANDLE) ?bool {
    const token = openQueryToken(h) orelse return null;
    defer _ = c.CloseHandle(token);
    return tokenElevation(token);
}

fn tokenElevation(token: c.HANDLE) ?bool {
    var info: c.TOKEN_ELEVATION = undefined;
    var bytes: u32 = 0;
    if (c.GetTokenInformation(token, c.TokenElevation, &info, @sizeOf(c.TOKEN_ELEVATION), &bytes) == 0 or
        bytes != @sizeOf(c.TOKEN_ELEVATION)) return null;
    return info.TokenIsElevated != 0;
}

// All live detail queries use the same revalidated, limited-access handle.
fn integrityRid(token: c.HANDLE) ?u32 {
    const Label = c.TOKEN_MANDATORY_LABEL;
    var bytes: [@sizeOf(Label) + c.SECURITY_MAX_SID_SIZE]u8 align(@alignOf(Label)) = undefined;
    var written: u32 = 0;
    if (c.GetTokenInformation(token, c.TokenIntegrityLevel, &bytes, bytes.len, &written) == 0 or
        written < @sizeOf(Label) or written > bytes.len) return null;
    const info: *const Label = @ptrCast(&bytes);
    const sid = info.Label.Sid orelse return null;
    const start = @intFromPtr(&bytes);
    const address = @intFromPtr(sid);
    if (address < start or address - start < @sizeOf(Label) or address - start >= written) return null;
    return integrity_model.ridFromSid(bytes[address - start .. written]);
}

const TokenDetails = struct { elevated: ?bool = null, integrity: ?u32 = null };

fn queryTokenDetails(h: c.HANDLE) TokenDetails {
    const token = openQueryToken(h) orelse return .{};
    defer _ = c.CloseHandle(token);
    return .{ .elevated = tokenElevation(token), .integrity = integrityRid(token) };
}

pub fn detailsFor(id: model.Identity, buf: []u16, package: ?*PackageBuffer) ?Details {
    if (id.born == 0) return null;
    const h = c.OpenProcess(c.PROCESS_QUERY_LIMITED_INFORMATION, 0, id.pid) orelse return null;
    defer _ = c.CloseHandle(h);
    const times = readProcessTimes(h) orelse return null;
    if (!times.counters(id.pid).id.same(id)) return null;
    var len: u32 = @intCast(buf.len);
    const image: ?[:0]const u16 = if (c.QueryFullProcessImageNameW(h, 0, buf.ptr, &len) != 0 and len < buf.len) blk: {
        buf[len] = 0;
        break :blk buf[0..len :0];
    } else null;
    const count = queryHandleCount(h);
    const priority = c.GetPriorityClass(h);
    var io: c.IO_COUNTERS = undefined;
    var started: c.SYSTEMTIME = undefined;
    const token = queryTokenDetails(h);
    return .{
        .image = image,
        .package = if (package) |out| queryPackage(h, out) else .unavailable,
        .handles = count,
        .priority_class = if (priority == 0) null else priority,
        .io = if (c.GetProcessIoCounters(h, &io) != 0) io else null,
        .architecture = ArchitectureQuery.load().read(h),
        .elevated = token.elevated,
        .integrity_rid = token.integrity,
        .started_utc = if (c.FileTimeToSystemTime(&times.created, &started) != 0) started else null,
        .user_ticks = times.user,
        .kernel_ticks = times.kernel,
        .affinity = queryAffinity(h),
        .groups = queryProcessorGroups(h),
        .memory_priority = queryMemoryPriority(h),
    };
}

/// Caller owns the limited-access handle on success.
pub fn openLive(id: model.Identity) ?c.HANDLE {
    if (id.born == 0) return null;
    const handle = c.OpenProcess(c.PROCESS_QUERY_LIMITED_INFORMATION | c.SYNCHRONIZE, 0, id.pid) orelse return null;
    if (processTimes(handle, id.pid)) |current| {
        if (current.id.same(id) and c.WaitForSingleObject(handle, 0) == c.WAIT_TIMEOUT) return handle;
    }
    _ = c.CloseHandle(handle);
    return null;
}

pub fn stillLive(id: model.Identity) bool {
    const handle = openLive(id) orelse return false;
    _ = c.CloseHandle(handle);
    return true;
}

pub fn appIdentity(id: model.Identity, output: ?[]u16) struct { valid: bool, app_id: []const u16 = &.{} } {
    if (id.born == 0) return .{ .valid = false };
    const h = c.OpenProcess(c.PROCESS_QUERY_LIMITED_INFORMATION, 0, id.pid) orelse return .{ .valid = false };
    defer _ = c.CloseHandle(h);
    const current = processTimes(h, id.pid) orelse return .{ .valid = false };
    if (!current.id.same(id)) return .{ .valid = false };
    if (output) |buf| {
        var count: u32 = @intCast(buf.len);
        if (c.GetApplicationUserModelId(h, &count, buf.ptr) == c.ERROR_SUCCESS and count > 1 and
            count <= buf.len and buf[count - 1] == 0)
        {
            return .{ .valid = true, .app_id = buf[0 .. count - 1] };
        }
    }
    return .{ .valid = true };
}
