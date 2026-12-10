const std = @import("std");
const c = @import("win.zig").c;
const model = @import("service_model.zig");
const policy = @import("service_start_policy.zig");
const sampler = @import("sample.zig");
const Identity = @import("model.zig").Identity;
const Record = c.ENUM_SERVICE_STATUS_PROCESSW;

pub const Sampler = struct {
    data: std.ArrayListAligned(u8, .fromByteUnits(@alignOf(Record))) = .empty,

    pub fn deinit(self: *Sampler, allocator: std.mem.Allocator) void {
        self.data.deinit(allocator);
    }

    pub fn collect(self: *Sampler, allocator: std.mem.Allocator, table: *model.Table) void {
        table.count = 0;
        table.queried = true;
        table.unavailable = false;
        table.truncated = false;
        if (!self.enumerate(allocator, table)) {
            table.unavailable = true;
            table.count = 0;
            return;
        }
        table.sort();
    }

    fn enumerate(self: *Sampler, allocator: std.mem.Allocator, table: *model.Table) bool {
        const mgr = c.OpenSCManagerW(null, null, c.SC_MANAGER_ENUMERATE_SERVICE) orelse return false;
        defer _ = c.CloseServiceHandle(mgr);
        const max_buffer = 256 * 1024;
        if (self.data.items.len == 0) self.data.resize(allocator, 64 * 1024) catch return false;
        var resume_id: u32 = 0;
        for (0..32) |_| {
            var needed: u32 = 0;
            var count: u32 = 0;
            const previous = resume_id;
            const page = self.data.items;
            const complete = c.EnumServicesStatusExW(mgr, c.SC_ENUM_PROCESS_INFO, c.SERVICE_WIN32, c.SERVICE_STATE_ALL, page.ptr, @intCast(page.len), &needed, &count, &resume_id, null) != 0;
            if (!complete and c.GetLastError() != c.ERROR_MORE_DATA) return false;
            if (count > page.len / @sizeOf(Record)) return false;
            const rows: [*]const Record = @ptrCast(page.ptr);
            for (rows[0..count]) |*entry| {
                const key = boundedText(page, entry.lpServiceName) orelse continue;
                const display = boundedText(page, entry.lpDisplayName) orelse key;
                if (!table.append(key, display, state(entry.ServiceStatusProcess.dwCurrentState), entry.ServiceStatusProcess.dwProcessId)) return true;
            }
            if (complete) return true;
            if (count == 0) {
                if (page.len >= max_buffer) return false;
                resume_id = previous;
                self.data.resize(allocator, @min(max_buffer, @max(page.len * 2, needed))) catch return false;
            } else if (resume_id == previous or resume_id == 0) return false;
        }
        table.truncated = true;
        return true;
    }
};

fn boundedUtf16(page: []const u8, raw: [*c]const u16) ?[]const u16 {
    const begin = @intFromPtr(page.ptr);
    const addr = @intFromPtr(raw);
    if (raw == null or addr < begin or addr - begin >= page.len or addr % @alignOf(u16) != 0) return null;
    const ptr: [*]const u16 = @ptrCast(@alignCast(raw));
    return ptr[0 .. (page.len - (addr - begin)) / @sizeOf(u16)];
}

fn boundedText(page: []const u8, raw: [*c]const u16) ?[]const u16 {
    const text = boundedUtf16(page, raw) orelse return null;
    return text[0 .. std.mem.indexOfScalar(u16, text, 0) orelse return null];
}

fn state(raw: u32) model.State {
    return switch (raw) {
        c.SERVICE_STOPPED => .stopped,
        c.SERVICE_START_PENDING => .start_pending,
        c.SERVICE_STOP_PENDING => .stop_pending,
        c.SERVICE_RUNNING => .running,
        c.SERVICE_CONTINUE_PENDING => .continue_pending,
        c.SERVICE_PAUSE_PENDING => .pause_pending,
        c.SERVICE_PAUSED => .paused,
        else => .unknown,
    };
}

pub fn liveProcess(key: [:0]const u16) ?u32 {
    if (key.len == 0 or key.len > 256) return null;
    const manager = c.OpenSCManagerW(null, null, c.SC_MANAGER_CONNECT) orelse return null;
    defer _ = c.CloseServiceHandle(manager);
    const handle = c.OpenServiceW(manager, key.ptr, c.SERVICE_QUERY_STATUS) orelse return null;
    defer _ = c.CloseServiceHandle(handle);
    var status: c.SERVICE_STATUS_PROCESS = undefined;
    var bytes: u32 = 0;
    if (c.QueryServiceStatusEx(handle, c.SC_STATUS_PROCESS_INFO, @ptrCast(&status), @sizeOf(@TypeOf(status)), &bytes) == 0 or
        status.dwServiceType & c.SERVICE_WIN32 == 0) return null;
    return model.validPid(state(status.dwCurrentState), status.dwProcessId);
}

pub fn queryDetails(allocator: std.mem.Allocator, key: [:0]const u16) ?model.Details {
    if (key.len == 0 or key.len > 256) return null;
    const mgr = c.OpenSCManagerW(null, null, c.SC_MANAGER_CONNECT) orelse return null;
    defer _ = c.CloseServiceHandle(mgr);
    const all_read = c.OpenServiceW(mgr, key.ptr, c.SERVICE_QUERY_CONFIG | c.SERVICE_ENUMERATE_DEPENDENTS);
    const service = all_read orelse c.OpenServiceW(mgr, key.ptr, c.SERVICE_QUERY_CONFIG) orelse return null;
    defer _ = c.CloseServiceHandle(service);

    const Config = c.QUERY_SERVICE_CONFIGW;
    var buf: [8192]u8 align(@alignOf(Config)) = @splat(0xff);
    var needed: u32 = 0;
    const config: *Config = @ptrCast(&buf);
    if (c.QueryServiceConfigW(service, config, buf.len, &needed) == 0) return null;
    var details: model.Details = .{
        .requires = if (config.lpDependencies == null) model.Relations{} else if (boundedUtf16(&buf, config.lpDependencies)) |raw| model.Relations.parseList(raw) else null,
        .depended_on_by = if (all_read != null) queryDependents(allocator, service) else null,
    };
    details.mode = switch (config.dwStartType) {
        c.SERVICE_BOOT_START => .boot,
        c.SERVICE_SYSTEM_START => .system,
        c.SERVICE_AUTO_START => .automatic,
        c.SERVICE_DEMAND_START => .manual,
        c.SERVICE_DISABLED => .disabled,
        else => .unknown,
    };
    if (boundedText(&buf, config.lpBinaryPathName)) |s| details.image.set(s);
    if (boundedText(&buf, config.lpServiceStartName)) |s| details.account.set(s);

    if (details.mode == .automatic) {
        var option: c.SERVICE_DELAYED_AUTO_START_INFO = undefined;
        if (c.QueryServiceConfig2W(service, c.SERVICE_CONFIG_DELAYED_AUTO_START_INFO, @ptrCast(&option), @sizeOf(@TypeOf(option)), &needed) != 0 and option.fDelayedAutostart != 0) {
            details.mode = .delayed;
        }
    }
    const Description = c.SERVICE_DESCRIPTIONW;
    var desc: [8192]u8 align(@alignOf(Description)) = undefined;
    if (c.QueryServiceConfig2W(service, c.SERVICE_CONFIG_DESCRIPTION, &desc, desc.len, &needed) != 0) {
        const info: *const Description = @ptrCast(&desc);
        if (boundedText(&desc, info.lpDescription)) |s| details.description.set(s);
    }
    return details;
}

fn queryDependents(allocator: std.mem.Allocator, service: c.SC_HANDLE) ?model.Relations {
    const Dependent = c.ENUM_SERVICE_STATUSW;
    var needed: u32 = 0;
    var count: u32 = 0;
    if (c.EnumDependentServicesW(service, c.SERVICE_STATE_ALL, null, 0, &needed, &count) != 0)
        return if (count == 0) model.Relations{} else null;
    if (c.GetLastError() != c.ERROR_MORE_DATA or needed < @sizeOf(Dependent) or needed > 64_000) return null;
    const data = allocator.alignedAlloc(u8, .fromByteUnits(@alignOf(Dependent)), needed) catch return null;
    defer allocator.free(data);
    @memset(data, 0xff);
    const records: [*]const Dependent = @ptrCast(data.ptr);
    if (c.EnumDependentServicesW(service, c.SERVICE_STATE_ALL, @ptrCast(data.ptr), @intCast(data.len), &needed, &count) == 0 or
        count > data.len / @sizeOf(Dependent)) return null;
    var result: model.Relations = .{};
    for (records[0..count]) |*entry| {
        const name = boundedText(data, entry.lpServiceName) orelse return null;
        if (name.len == 0) return null;
        result.append(name);
    }
    return result;
}

pub const ControlError = error{ InvalidService, AccessDenied, NotEligible, Changed, RequestFailed, RestartIncomplete };
pub const ControlAction = policy.Action;

pub const ControlPlan = struct {
    handle: c.SC_HANDLE,
    action: ControlAction,
    accepted: Approved,

    pub fn prepare(key: [:0]const u16, action: ControlAction) ControlError!ControlPlan {
        if (key.len == 0 or key.len > 256) return error.InvalidService;
        const manager = c.OpenSCManagerW(null, null, c.SC_MANAGER_CONNECT) orelse return error.AccessDenied;
        defer _ = c.CloseServiceHandle(manager);
        const control: c.DWORD = switch (action) {
            .start => c.SERVICE_START,
            .stop => c.SERVICE_STOP | c.SERVICE_ENUMERATE_DEPENDENTS,
            .restart => c.SERVICE_START | c.SERVICE_STOP | c.SERVICE_ENUMERATE_DEPENDENTS,
        };
        const handle = c.OpenServiceW(manager, key.ptr, @as(c.DWORD, c.SERVICE_QUERY_STATUS | c.SERVICE_QUERY_CONFIG) | control) orelse
            return switch (c.GetLastError()) {
                c.ERROR_ACCESS_DENIED => error.AccessDenied,
                else => error.InvalidService,
            };
        errdefer _ = c.CloseServiceHandle(handle);
        return .{ .handle = handle, .action = action, .accepted = current(handle, action) orelse return error.NotEligible };
    }

    pub fn deinit(self: *ControlPlan) void {
        if (self.handle) |handle| _ = c.CloseServiceHandle(handle);
        self.handle = null;
    }

    pub fn run(self: *ControlPlan) ControlError!void {
        if (self.handle == null) return error.InvalidService;
        const now = current(self.handle, self.action) orelse return error.Changed;
        if (!self.accepted.fields(self.action).sameApproved(now.fields(self.action), self.action)) return error.Changed;
        try send(self.handle, if (self.action == .start) .start else .stop);
        if (self.action == .restart) try self.finishRestart();
    }

    fn send(handle: c.SC_HANDLE, action: enum { start, stop }) ControlError!void {
        // SCM enforces access; no cascading stops, extra start arguments or process termination.
        var status: c.SERVICE_STATUS = undefined;
        const ok = switch (action) {
            .start => c.StartServiceW(handle, 0, null),
            .stop => c.ControlService(handle, c.SERVICE_CONTROL_STOP, &status),
        };
        if (ok == 0) return switch (c.GetLastError()) {
            c.ERROR_ACCESS_DENIED => error.AccessDenied,
            c.ERROR_SERVICE_ALREADY_RUNNING, c.ERROR_SERVICE_DISABLED, c.ERROR_SERVICE_MARKED_FOR_DELETE, c.ERROR_DEPENDENT_SERVICES_RUNNING, c.ERROR_SERVICE_CANNOT_ACCEPT_CTRL, c.ERROR_SERVICE_NOT_ACTIVE => error.Changed,
            else => error.RequestFailed,
        };
    }

    fn finishRestart(self: *ControlPlan) ControlError!void {
        const original = self.accepted.host orelse return error.RestartIncomplete;
        const deadline = c.GetTickCount64() +| 10_000;
        // Wait only on the background job. If the state or configuration
        // changes unexpectedly, never issue a compensating/recursive action.
        while (c.GetTickCount64() < deadline) {
            const status = checkStatus(self.handle) orelse return error.RestartIncomplete;
            switch (status.dwCurrentState) {
                c.SERVICE_STOPPED => {
                    const stopped = current(self.handle, .start) orelse return error.RestartIncomplete;
                    if (!self.accepted.fields(.restart).sameConfiguration(stopped.fields(.start))) return error.RestartIncomplete;
                    send(self.handle, .start) catch return error.RestartIncomplete;
                    return;
                },
                c.SERVICE_STOP_PENDING => {},
                c.SERVICE_RUNNING => {
                    if (status.dwProcessId != original.pid) return error.RestartIncomplete;
                    if (sampler.currentIdentity(status.dwProcessId)) |id| {
                        if (!original.same(id)) return error.RestartIncomplete;
                    }
                },
                else => return error.RestartIncomplete,
            }
            c.Sleep(100);
        }
        return error.RestartIncomplete;
    }

    pub fn command(self: *const ControlPlan) []const u16 {
        return self.accepted.command[0..self.accepted.command_len];
    }

    pub fn account(self: *const ControlPlan) []const u16 {
        return self.accepted.account[0..self.accepted.account_len];
    }

    pub fn host(self: *const ControlPlan) ?Identity {
        return self.accepted.host;
    }

    const Approved = struct {
        command: [1024]u16 = undefined,
        command_len: usize,
        account: [256]u16 = undefined,
        account_len: usize,
        host: ?Identity,

        fn fields(self: *const Approved, action: ControlAction) policy.Config {
            return .{
                .manual = true,
                .own_process = true,
                .stopped = action == .start,
                .no_dependencies = true,
                .host = self.host,
                .stop_accepted = action != .start,
                .no_active_dependents = action != .start,
                .command = self.command[0..self.command_len],
                .account = self.account[0..self.account_len],
            };
        }
    };

    fn checkStatus(handle: c.SC_HANDLE) ?c.SERVICE_STATUS_PROCESS {
        var status: c.SERVICE_STATUS_PROCESS = undefined;
        var bytes: u32 = 0;
        if (c.QueryServiceStatusEx(handle, c.SC_STATUS_PROCESS_INFO, @ptrCast(&status), @sizeOf(@TypeOf(status)), &bytes) == 0) return null;
        return status;
    }

    fn runningHost(handle: c.SC_HANDLE, before: c.SERVICE_STATUS_PROCESS) ?Identity {
        if (before.dwCurrentState != c.SERVICE_RUNNING or before.dwControlsAccepted & c.SERVICE_ACCEPT_STOP == 0) return null;
        var needed: u32 = 0;
        var dependents: u32 = 0;
        if (c.EnumDependentServicesW(handle, c.SERVICE_ACTIVE, null, 0, &needed, &dependents) == 0 or dependents != 0) return null;
        const id = sampler.currentIdentity(before.dwProcessId) orelse return null;
        const after = checkStatus(handle) orelse return null;
        if (after.dwCurrentState != c.SERVICE_RUNNING or after.dwProcessId != id.pid or
            after.dwControlsAccepted & c.SERVICE_ACCEPT_STOP == 0) return null;
        return id;
    }

    fn current(handle: c.SC_HANDLE, action: ControlAction) ?Approved {
        const status = checkStatus(handle) orelse return null;
        const Config = c.QUERY_SERVICE_CONFIGW;
        var needed: u32 = 0;
        var buf: [8192]u8 align(@alignOf(Config)) = @splat(0xff);
        const config: *Config = @ptrCast(&buf);
        if (c.QueryServiceConfigW(handle, config, buf.len, &needed) == 0) return null;
        const no_dependencies = if (config.lpDependencies == null) true else blk: {
            const list = boundedText(&buf, config.lpDependencies) orelse return null;
            break :blk list.len == 0;
        };
        const id = if (action != .start) runningHost(handle, status) orelse return null else null;
        const review: policy.Config = .{
            .manual = config.dwStartType == c.SERVICE_DEMAND_START,
            .own_process = status.dwServiceType == c.SERVICE_WIN32_OWN_PROCESS and config.dwServiceType == c.SERVICE_WIN32_OWN_PROCESS,
            .stopped = status.dwCurrentState == c.SERVICE_STOPPED,
            .no_dependencies = no_dependencies,
            .host = id,
            .stop_accepted = id != null,
            .no_active_dependents = id != null,
            .command = boundedText(&buf, config.lpBinaryPathName) orelse return null,
            .account = boundedText(&buf, config.lpServiceStartName) orelse return null,
        };
        if (!review.isEligible(action)) return null;
        var result: Approved = .{
            .command_len = review.command.len,
            .account_len = review.account.len,
            .host = id,
        };
        @memcpy(result.command[0..result.command_len], review.command);
        @memcpy(result.account[0..result.account_len], review.account);
        return result;
    }
};
