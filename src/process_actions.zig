const std = @import("std");
const win = @import("win.zig");
const c = win.c;
const identity = @import("model.zig").Identity;
const policy = @import("action_policy.zig");
const tree_model = @import("tree_action_model.zig");
const tree = @import("process_tree.zig");
const sampler = @import("sample.zig");

pub const Result = enum { denied, stale, unavailable, already_exited, request_sent, priority_set, eco_set, eco_unsupported, affinity_set, affinity_unsupported, invalid_affinity };
pub const Priority = enum { below, normal, above };
const Operation = union(enum) { terminate, priority: Priority, eco: bool, affinity: usize };

pub fn endSelected(expected: identity, enabled: bool) Result {
    return execute(expected, enabled, .terminate);
}

pub fn setSelectedPriority(expected: identity, enabled: bool, priority: Priority) Result {
    return execute(expected, enabled, .{ .priority = priority });
}

pub fn setSelectedEco(expected: identity, enabled: bool, throttle: bool) Result {
    return execute(expected, enabled, .{ .eco = throttle });
}

pub const Affinity = struct { current: usize, active: usize };

fn affinityOf(handle: c.HANDLE) ?Affinity {
    var current: usize = 0;
    var active: usize = 0;
    const groups = c.GetActiveProcessorGroupCount();
    if (groups != 1 or c.GetProcessAffinityMask(handle, &current, &active) == 0 or
        !policy.validAffinity(current, active, groups)) return null;
    return .{ .current = current, .active = active };
}

pub fn queryAffinity(expected: identity) ?Affinity {
    if (expected.born == 0) return null;
    const handle = c.OpenProcess(c.PROCESS_QUERY_LIMITED_INFORMATION | c.SYNCHRONIZE, 0, expected.pid) orelse return null;
    defer _ = c.CloseHandle(handle);
    const current = liveIdentity(handle) orelse return null;
    return if (expected.same(current) and c.WaitForSingleObject(handle, 0) == c.WAIT_TIMEOUT)
        affinityOf(handle)
    else
        null;
}

pub fn setSelectedAffinity(expected: identity, enabled: bool, mask: usize) Result {
    return execute(expected, enabled, .{ .affinity = mask });
}

pub fn queryEco(handle: c.HANDLE) ?bool {
    var state: c.PROCESS_POWER_THROTTLING_STATE = .{ .Version = c.PROCESS_POWER_THROTTLING_CURRENT_VERSION };
    if (c.GetProcessInformation(handle, c.ProcessPowerThrottling, &state, @sizeOf(@TypeOf(state))) == 0) return null;
    if (state.ControlMask & c.PROCESS_POWER_THROTTLING_EXECUTION_SPEED == 0) return null;
    return state.StateMask & c.PROCESS_POWER_THROTTLING_EXECUTION_SPEED != 0;
}

const TargetError = error{ Denied, Stale, Unavailable, AlreadyExited };

fn rejected(err: TargetError) Result {
    return switch (err) {
        error.Denied => .denied,
        error.Stale => .stale,
        error.Unavailable => .unavailable,
        error.AlreadyExited => .already_exited,
    };
}

fn pinGuarded(expected: identity, enabled: bool, change: u32) TargetError!c.HANDLE {
    const own = c.GetCurrentProcessId();
    if (!enabled or expected.pid <= 4 or expected.pid == own or expected.born == 0) return error.Denied;
    const access = @as(u32, c.PROCESS_QUERY_LIMITED_INFORMATION | c.SYNCHRONIZE) | change;
    const handle = c.OpenProcess(access, 0, expected.pid) orelse return error.Unavailable;
    errdefer _ = c.CloseHandle(handle);
    try verifyTarget(handle, expected);
    return handle;
}

fn verifyTarget(handle: c.HANDLE, expected: identity) TargetError!void {
    // Every check and eventual request uses the same pinned process object.
    const verified = liveIdentity(handle) orelse return error.Unavailable;
    if (!expected.same(verified)) return error.Stale;
    const own = c.GetCurrentProcessId();
    const facts: policy.Facts = .{
        .enabled = true,
        .expected = expected,
        .verified = verified,
        .own_pid = own,
        .target_session = session(verified.pid),
        .own_session = session(own),
        .same_owner = sameOwner(handle),
        .critical = critical(handle),
        .protected = protected(handle),
    };
    if (policy.rejection(facts) != null) return error.Denied;
    switch (c.WaitForSingleObject(handle, 0)) {
        c.WAIT_OBJECT_0 => return error.AlreadyExited,
        c.WAIT_TIMEOUT => {},
        else => return error.Unavailable,
    }
}

/// Re-read Toolhelp's current links without collecting CPU, memory, I/O or
/// opening unrelated processes. Call off the UI thread for explicit actions.
pub fn captureTree(allocator: std.mem.Allocator, root: identity) (tree_model.Error || error{Unavailable})!tree_model.Plan {
    var taken: c.FILETIME = undefined;
    c.GetSystemTimePreciseAsFileTime(&taken);
    const snapshot = c.CreateToolhelp32Snapshot(c.TH32CS_SNAPPROCESS, 0);
    if (snapshot == c.INVALID_HANDLE_VALUE) return error.Unavailable;
    defer _ = c.CloseHandle(snapshot);
    var rows: std.ArrayList(tree.Node) = .empty;
    defer rows.deinit(allocator);
    var info: c.PROCESSENTRY32W = .{ .dwSize = @sizeOf(c.PROCESSENTRY32W) };
    if (c.Process32FirstW(snapshot, &info) == 0) return error.Unavailable;
    while (true) {
        if (rows.items.len == sampler.limit) return error.Incomplete;
        rows.append(allocator, .{ .pid = info.th32ProcessID, .parent = info.th32ParentProcessID, .born = 0 }) catch
            return error.Unavailable;
        if (c.Process32NextW(snapshot, &info) == 0) {
            if (c.GetLastError() != c.ERROR_NO_MORE_FILES) return error.Unavailable;
            break;
        }
    }
    std.mem.sortUnstable(tree.Node, rows.items, {}, struct {
        fn less(_: void, a: tree.Node, b: tree.Node) bool {
            return a.pid < b.pid;
        }
    }.less);
    return tree_model.prepareReading(rows.items, false, root, c.GetCurrentProcessId(), win.ticks(taken), struct {
        fn born(captured: u64, n: tree.Node) u64 {
            const live = sampler.currentIdentity(n.pid) orelse return 0;
            // A reused PID opened after the Toolhelp enumeration cannot
            // inherit that enumeration's original parent link.
            return if (live.born <= captured) live.born else 0;
        }
    }.born);
}

pub const TreeTermination = struct {
    const Target = struct { id: identity, handle: c.HANDLE };
    pub const Error = TargetError || error{PlanChanged};
    pub const Submitted = struct { requested: usize, planned: usize };

    targets: [tree_model.limit]Target = undefined,
    count: usize = 0,
    confirmed: tree_model.Plan,

    /// Opens all permitted targets or releases every handle without changing
    /// anything. No elevation, helper service, or forced fallbacks.
    pub fn prepare(confirmed: tree_model.Plan, enabled: bool) Error!TreeTermination {
        if (!enabled or confirmed.count < 2 or confirmed.count > tree_model.limit) return error.Denied;
        var self: TreeTermination = .{ .confirmed = confirmed };
        errdefer self.deinit();
        for (0..confirmed.count) |i| {
            const id = confirmed.leafFirst(i);
            for (self.targets[0..self.count]) |target| {
                if (target.id.pid == id.pid) return error.Denied;
            }
            const handle = try pinGuarded(id, enabled, c.PROCESS_TERMINATE);
            self.targets[self.count] = .{ .id = id, .handle = handle };
            self.count += 1;
        }
        return self;
    }

    pub fn deinit(self: *TreeTermination) void {
        for (self.targets[0..self.count]) |target| _ = c.CloseHandle(target.handle);
        self.count = 0;
    }

    /// The caller supplies a fresh, unfiltered plan; it must exactly match the
    /// identities the user confirmed. New or unverified processes are not acted
    /// on. After the first accepted request Windows offers no transaction.
    pub fn submit(self: *const TreeTermination, current: tree_model.Plan, canceled: *const std.atomic.Value(bool)) Error!Submitted {
        if (self.count < 2 or !self.confirmed.same(&current)) return error.PlanChanged;
        const targets = self.targets[0..self.count];
        for (targets) |target| try verifyTarget(target.handle, target.id);
        var sent: usize = 0;
        // Stop on the first failed request; the already accepted ones cannot be
        // rolled back. A process that exits here is still never replaced by PID.
        for (targets) |target| {
            if (canceled.load(.acquire)) break;
            verifyTarget(target.handle, target.id) catch break;
            if (c.TerminateProcess(target.handle, 1) == 0) break;
            sent += 1;
        }
        return .{ .requested = sent, .planned = targets.len };
    }
};

fn execute(expected: identity, enabled: bool, operation: Operation) Result {
    const change: u32 = switch (operation) {
        .terminate => c.PROCESS_TERMINATE,
        .priority, .eco, .affinity => c.PROCESS_SET_INFORMATION,
    };
    const handle = pinGuarded(expected, enabled, change) catch |err| return rejected(err);
    defer _ = c.CloseHandle(handle);

    // This is asynchronous. Report the request, not a claim that it has exited.
    return switch (operation) {
        .terminate => if (c.TerminateProcess(handle, 1) != 0) .request_sent else .unavailable,
        .eco => |on| blk: {
            const bit = c.PROCESS_POWER_THROTTLING_EXECUTION_SPEED;
            var state: c.PROCESS_POWER_THROTTLING_STATE = .{
                .Version = c.PROCESS_POWER_THROTTLING_CURRENT_VERSION,
                .ControlMask = bit,
                .StateMask = if (on) bit else 0,
            };
            if (c.SetProcessInformation(handle, c.ProcessPowerThrottling, &state, @sizeOf(@TypeOf(state))) == 0) {
                const err = c.GetLastError();
                break :blk if (err == c.ERROR_INVALID_PARAMETER or err == c.ERROR_NOT_SUPPORTED) .eco_unsupported else .unavailable;
            }
            break :blk .eco_set;
        },
        .affinity => |requested| blk: {
            const groups = c.GetActiveProcessorGroupCount();
            if (groups != 1) break :blk .affinity_unsupported;
            const masks = affinityOf(handle) orelse break :blk .unavailable;
            if (!policy.validAffinity(requested, masks.active, groups)) break :blk .invalid_affinity;
            if (c.SetProcessAffinityMask(handle, requested) == 0) break :blk .unavailable;
            const after = affinityOf(handle) orelse break :blk .unavailable;
            break :blk if (after.current == requested) .affinity_set else .unavailable;
        },
        .priority => |level| blk: {
            const value: u32 = switch (level) {
                .below => c.BELOW_NORMAL_PRIORITY_CLASS,
                .normal => c.NORMAL_PRIORITY_CLASS,
                .above => c.ABOVE_NORMAL_PRIORITY_CLASS,
            };
            break :blk if (c.SetPriorityClass(handle, value) != 0 and c.GetPriorityClass(handle) == value) .priority_set else .unavailable;
        },
    };
}

fn liveIdentity(handle: c.HANDLE) ?identity {
    var created: c.FILETIME = undefined;
    var ended: c.FILETIME = undefined;
    var kernel: c.FILETIME = undefined;
    var user: c.FILETIME = undefined;
    if (c.GetProcessTimes(handle, &created, &ended, &kernel, &user) == 0) return null;
    return .{ .pid = c.GetProcessId(handle), .born = win.ticks(created) };
}

fn session(pid: u32) ?u32 {
    var id: u32 = 0;
    return if (c.ProcessIdToSessionId(pid, &id) != 0) id else null;
}

fn critical(handle: c.HANDLE) ?bool {
    var value: c.BOOL = 0;
    return if (c.IsProcessCritical(handle, &value) != 0) value != 0 else null;
}

fn protected(handle: c.HANDLE) ?bool {
    var info: c.PROCESS_PROTECTION_LEVEL_INFORMATION = undefined;
    if (c.GetProcessInformation(handle, c.ProcessProtectionLevelInfo, &info, @sizeOf(@TypeOf(info))) == 0) return null;
    return info.ProtectionLevel != c.PROTECTION_LEVEL_NONE;
}

const TokenUser = struct {
    const max_bytes = @sizeOf(c.TOKEN_USER) + c.SECURITY_MAX_SID_SIZE + @alignOf(c.TOKEN_USER);
    bytes: [max_bytes]u8 align(@alignOf(c.TOKEN_USER)) = undefined,

    fn read(self: *TokenUser, handle: c.HANDLE) ?c.PSID {
        var token: c.HANDLE = null;
        if (c.OpenProcessToken(handle, c.TOKEN_QUERY, &token) == 0 or token == null) return null;
        defer _ = c.CloseHandle(token);
        var written: u32 = 0;
        if (c.GetTokenInformation(token, c.TokenUser, &self.bytes, self.bytes.len, &written) == 0 or
            written < @sizeOf(c.TOKEN_USER) or written > self.bytes.len) return null;
        const value: *const c.TOKEN_USER = @ptrCast(&self.bytes);
        const sid = value.User.Sid orelse return null;
        const start = @intFromPtr(&self.bytes);
        const addr = @intFromPtr(sid);
        if (addr < start or addr - start > written - 8) return null;
        const offset = addr - start;
        const count: usize = self.bytes[offset + 1];
        if (8 + 4 * count > written - offset or c.IsValidSid(sid) == 0) return null;
        return sid;
    }
};

fn sameOwner(handle: c.HANDLE) ?bool {
    var a: TokenUser = .{};
    var b: TokenUser = .{};
    const own = a.read(c.GetCurrentProcess()) orelse return null;
    const target = b.read(handle) orelse return null;
    return c.EqualSid(own, target) != 0;
}
