const std = @import("std");
const win = @import("win.zig");
const c = win.c;
const w = win.wide;
const model = @import("gpu_model.zig");
const pdh = @import("pdh_values.zig");
const Identity = @import("model.zig").Identity;
const processes = @import("sample.zig");

const Focus = struct {
    id: Identity,
    handle: c.HANDLE,
    primed: bool = false,
};

pub const Reading = struct {
    usage: ?u16 = null,
    dedicated: ?u64 = null,
    shared: ?u64 = null,
};

pub const Sampler = struct {
    query: c.PDH_HQUERY = null,
    engine: c.PDH_HCOUNTER = null,
    dedicated: c.PDH_HCOUNTER = null,
    shared: c.PDH_HCOUNTER = null,
    scratch: pdh.Array = .{},
    engines: model.Engines = .{},
    focused: model.Engines = .{},
    focus: ?Focus = null,
    retry_ms: u64 = 0,
    primed: bool = false,

    pub fn deinit(self: *Sampler, allocator: std.mem.Allocator) void {
        self.close();
        self.scratch.deinit(allocator);
        self.engines.samples.deinit(allocator);
        self.clearFocus();
        self.focused.samples.deinit(allocator);
    }

    pub fn read(self: *Sampler, allocator: std.mem.Allocator, detail: ?*model.Table, target: ?Identity) Reading {
        self.setFocus(if (detail != null) target else null);
        if (detail) |out| {
            out.count = 0;
            out.truncated = false;
            out.target = target;
            out.scope = if (target == null) .global else if (self.focus != null) .waiting else .unavailable;
            out.memory.count = 0;
            out.memory.truncated = false;
        }
        const now = c.GetTickCount64();
        if (self.query == null and (now < self.retry_ms or !self.open())) {
            if (now >= self.retry_ms) self.retry(now);
            if (detail) |out| if (target != null) {
                out.scope = .unavailable;
            };
            return .{};
        }
        if (c.PdhCollectQueryData(self.query) != 0) {
            self.retry(now);
            if (detail) |out| if (target != null) {
                out.scope = .unavailable;
            };
            return .{};
        }
        const focus_pid = if (self.focus) |*focus| blk: {
            const alive = c.WaitForSingleObject(focus.handle, 0) == c.WAIT_TIMEOUT;
            const eligible = alive and focus.primed;
            focus.primed = alive;
            break :blk if (eligible) focus.id.pid else null;
        } else null;
        var focus_complete = true;
        const usage = if (self.primed) self.busiest(allocator, focus_pid, &focus_complete) else null;
        if (detail) |out| {
            if (target == null) {
                if (usage != null) self.engines.writeTable(out);
            } else if (self.focus) |focus| {
                if (c.WaitForSingleObject(focus.handle, 0) != c.WAIT_TIMEOUT) {
                    out.scope = .unavailable;
                } else if (focus_pid != null) {
                    if (usage != null and focus_complete) {
                        self.focused.writeTable(out);
                        out.scope = if (out.count > 0) .measured else .empty;
                    } else out.scope = .unavailable;
                }
            }
        }
        self.primed = true;
        const adapter_detail: ?*model.AdapterTable = if (detail) |out| &out.memory else null;
        const dedicated = self.memory(allocator, self.dedicated, adapter_detail, .dedicated);
        const shared = self.memory(allocator, self.shared, adapter_detail, .shared);
        if (adapter_detail) |out| out.sort();
        return .{ .usage = usage, .dedicated = dedicated, .shared = shared };
    }

    fn clearFocus(self: *Sampler) void {
        if (self.focus) |focus| _ = c.CloseHandle(focus.handle);
        self.focus = null;
        self.focused.samples.clearRetainingCapacity();
    }

    fn setFocus(self: *Sampler, target: ?Identity) void {
        if (self.focus) |focus| {
            if (target) |id| if (focus.id.same(id)) return;
            self.clearFocus();
        }
        if (target) |id| {
            const handle = processes.openLive(id) orelse return;
            self.focus = .{ .id = id, .handle = handle };
        }
    }

    fn open(self: *Sampler) bool {
        if (c.PdhOpenQueryW(null, 0, &self.query) != 0) return false;
        _ = c.PdhAddEnglishCounterW(self.query, w("\\GPU Engine(*)\\Utilization Percentage"), 0, &self.engine);
        _ = c.PdhAddEnglishCounterW(self.query, w("\\GPU Adapter Memory(*)\\Dedicated Usage"), 0, &self.dedicated);
        _ = c.PdhAddEnglishCounterW(self.query, w("\\GPU Adapter Memory(*)\\Shared Usage"), 0, &self.shared);
        return self.engine != null or self.dedicated != null or self.shared != null;
    }

    fn busiest(self: *Sampler, allocator: std.mem.Allocator, focus_pid: ?u32, focus_complete: *bool) ?u16 {
        if (focus_pid != null) self.focused.samples.clearRetainingCapacity();
        self.engines.samples.clearRetainingCapacity();
        for (self.scratch.get(allocator, self.engine, c.PDH_FMT_DOUBLE | c.PDH_FMT_NOCAP100) orelse return null) |*item| {
            const name = self.scratch.name(item) orelse continue;
            const instance = model.engineInstance(name) orelse continue;
            const utilization = pdh.floating(item.FmtValue) orelse continue;
            self.engines.add(allocator, instance.engine, instance.class, utilization) catch return null;
            if (focus_pid) |pid| {
                if (focus_complete.*) self.focused.addSelected(allocator, pid, instance, utilization) catch {
                    focus_complete.* = false;
                };
            }
        }
        return self.engines.busiest(null);
    }

    fn memory(self: *Sampler, allocator: std.mem.Allocator, counter: c.PDH_HCOUNTER, detail: ?*model.AdapterTable, comptime kind: model.MemoryKind) ?u64 {
        var total: ?u64 = null;
        var complete = true;
        for (self.scratch.get(allocator, counter, c.PDH_FMT_LARGE) orelse return null) |*item| {
            const name = self.scratch.name(item) orelse continue;
            const key = model.adapterInstance(name) orelse continue;
            const bytes = pdh.integer(item.FmtValue);
            if (detail) |out| out.set(key, kind, bytes);
            if (bytes) |v| total = (total orelse 0) +| v else complete = false;
        }
        return if (complete) total else null;
    }

    fn close(self: *Sampler) void {
        if (self.query != null) _ = c.PdhCloseQuery(self.query);
        self.query = null;
        self.engine = null;
        self.dedicated = null;
        self.shared = null;
        self.primed = false;
        if (self.focus) |*focus| focus.primed = false;
    }

    fn retry(self: *Sampler, now: u64) void {
        self.close();
        self.retry_ms = now +| 30000;
    }
};
