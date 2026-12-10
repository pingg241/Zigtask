const win = @import("win.zig");
const c = win.c;
const identity = @import("model.zig").Identity;
const policy = @import("action_policy.zig");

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

fn execute(expected: identity, enabled: bool, operation: Operation) Result {
    const own = c.GetCurrentProcessId();
    if (!enabled or expected.pid <= 4 or expected.pid == own or expected.born == 0) return .denied;
    const change: u32 = switch (operation) {
        .terminate => c.PROCESS_TERMINATE,
        .priority, .eco, .affinity => c.PROCESS_SET_INFORMATION,
    };
    const access = @as(u32, c.PROCESS_QUERY_LIMITED_INFORMATION | c.SYNCHRONIZE) | change;
    const handle = c.OpenProcess(access, 0, expected.pid) orelse return .unavailable;
    defer _ = c.CloseHandle(handle);

    // The one handle pins the process object for every check and for the action.
    const verified = liveIdentity(handle) orelse return .unavailable;
    if (!expected.same(verified)) return .stale;
    const facts: policy.Facts = .{
        .enabled = enabled,
        .expected = expected,
        .verified = verified,
        .own_pid = own,
        .target_session = session(verified.pid),
        .own_session = session(own),
        .same_owner = sameOwner(handle),
        .critical = critical(handle),
        .protected = protected(handle),
    };
    if (policy.rejection(facts) != null) return .denied;
    switch (c.WaitForSingleObject(handle, 0)) {
        c.WAIT_OBJECT_0 => return .already_exited,
        c.WAIT_TIMEOUT => {},
        else => return .unavailable,
    }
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
