const std = @import("std");
const c = @import("win.zig").c;
const model = @import("service_model.zig");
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

fn boundedText(page: []const u8, raw: [*c]const u16) ?[]const u16 {
    const begin = @intFromPtr(page.ptr);
    const addr = @intFromPtr(raw);
    if (raw == null or addr < begin or addr - begin >= page.len or addr % @alignOf(u16) != 0) return null;
    const ptr: [*]const u16 = @ptrCast(@alignCast(raw));
    const text = ptr[0 .. (page.len - (addr - begin)) / @sizeOf(u16)];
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
