const std = @import("std");
const win = @import("win.zig");
const c = win.c;
const w = win.wide;
const rates = @import("rates.zig");
const devices = @import("devices.zig");
const pdh = @import("pdh_values.zig");
const gpu = @import("gpu_sampler.zig");
const gpu_model = @import("gpu_model.zig");
const Identity = @import("model.zig").Identity;

pub const Reading = struct {
    disk: rates.Pair = .{},
    network: rates.Pair = .{},
    adapters: ?usize = null,
    graphics: gpu.Reading = .{},
};

// Only the sampling worker owns these handles and baselines.
pub const Sampler = struct {
    disk: Disk = .{},
    disk_detail: DiskDetail = .{},
    graphics: gpu.Sampler = .{},
    previous: Interfaces = .empty,
    current: Interfaces = .empty,

    pub fn deinit(self: *Sampler, allocator: std.mem.Allocator) void {
        self.disk.close();
        self.disk_detail.close();
        self.disk_detail.scratch.deinit(allocator);
        self.graphics.deinit(allocator);
        self.disk.scratch.deinit(allocator);
        self.previous.deinit(allocator);
        self.current.deinit(allocator);
    }

    pub fn collect(self: *Sampler, allocator: std.mem.Allocator, rows: *devices.Table, gpu_detail: ?*gpu_model.Table, gpu_target: ?Identity, include_disk_detail: bool) Reading {
        rows.* = .{};
        var result = self.network(allocator, rows);
        result.disk = self.disk.read(allocator, rows);
        if (include_disk_detail) self.disk_detail.fill(allocator, rows) else self.disk_detail.close();
        result.graphics = self.graphics.read(allocator, gpu_detail, gpu_target);
        rows.sort();
        return result;
    }

    fn network(self: *Sampler, allocator: std.mem.Allocator, rows: *devices.Table) Reading {
        self.current.clearRetainingCapacity();
        var scan: NetworkScan = .{ .sampler = self, .allocator = allocator, .ms = c.GetTickCount64(), .rows = rows };
        if (c.zt_visit_interfaces(&scan, NetworkScan.visit) == 0) {
            self.previous.clearRetainingCapacity();
            rows.* = .{};
            return .{};
        }
        const count = self.current.count();
        std.mem.swap(Interfaces, &self.current, &self.previous);
        return .{ .adapters = count, .network = scan.total.finish(count) };
    }

    const NetworkScan = struct {
        sampler: *Sampler,
        allocator: std.mem.Allocator,
        ms: u64,
        rows: *devices.Table,
        total: rates.Aggregate = .{},

        fn visit(context: ?*anyopaque, key: u64, alias: [*c]const u16, received: u64, sent: u64, receive_link: u64, transmit_link: u64) callconv(.c) c_int {
            const self: *NetworkScan = @ptrCast(@alignCast(context.?));
            const sample: rates.Baseline = .{ .time_ms = self.ms, .first = received, .second = sent };
            self.sampler.current.put(self.allocator, key, sample) catch return 0;
            const speed: rates.Pair = if (self.sampler.previous.get(key)) |old| sample.rates(old) else .{};
            self.total.add(speed);
            const name = std.mem.sliceTo(alias[0..129], 0);
            var row = devices.Row.init(.network, key, name, speed);
            row.link = .{ .first = devices.linkBits(receive_link), .second = devices.linkBits(transmit_link) };
            self.rows.add(row);
            return 1;
        }
    };
};

const Interfaces = std.AutoHashMapUnmanaged(u64, rates.Baseline);

const DiskDetail = struct {
    query: c.PDH_HQUERY = null,
    idle: c.PDH_HCOUNTER = null,
    response: c.PDH_HCOUNTER = null,
    scratch: pdh.Array = .{},
    primed: bool = false,
    retry_ms: u64 = 0,

    fn close(self: *DiskDetail) void {
        if (self.query != null) _ = c.PdhCloseQuery(self.query);
        self.query = null;
        self.idle = null;
        self.response = null;
        self.primed = false;
    }

    fn connect(self: *DiskDetail) bool {
        if (c.PdhOpenQueryW(null, 0, &self.query) != 0) return false;
        _ = c.PdhAddEnglishCounterW(self.query, w("\\PhysicalDisk(*)\\% Idle Time"), 0, &self.idle);
        _ = c.PdhAddEnglishCounterW(self.query, w("\\PhysicalDisk(*)\\Avg. Disk sec/Transfer"), 0, &self.response);
        return self.idle != null or self.response != null;
    }

    fn fill(self: *DiskDetail, allocator: std.mem.Allocator, table: *devices.Table) void {
        const now = c.GetTickCount64();
        if (self.query == null and now < self.retry_ms) return;
        if ((self.query == null and !self.connect()) or c.PdhCollectQueryData(self.query) != 0) {
            self.close();
            self.retry_ms = now +| 30000;
            return;
        }
        if (!self.primed) {
            self.primed = true;
            return;
        }
        self.apply(allocator, table, self.idle, .idle_percent);
        self.apply(allocator, table, self.response, .transfer_seconds);
    }

    fn apply(self: *DiskDetail, allocator: std.mem.Allocator, table: *devices.Table, counter: c.PDH_HCOUNTER, metric: devices.DiskMetric) void {
        for (self.scratch.get(allocator, counter, c.PDH_FMT_DOUBLE | c.PDH_FMT_NOCAP100) orelse return) |*item| {
            const name = self.scratch.name(item) orelse continue;
            const id = devices.diskId(name) orelse continue;
            const value = pdh.floating(item.FmtValue) orelse continue;
            table.setDiskMetric(id, metric, value);
        }
    }
};

const Disk = struct {
    query: c.PDH_HQUERY = null,
    read_bytes: c.PDH_HCOUNTER = null,
    write_bytes: c.PDH_HCOUNTER = null,
    each_read: c.PDH_HCOUNTER = null,
    each_write: c.PDH_HCOUNTER = null,
    scratch: pdh.Array = .{},
    retry_ms: u64 = 0,
    primed: bool = false,

    fn close(self: *Disk) void {
        if (self.query != null) _ = c.PdhCloseQuery(self.query);
        self.query = null;
        self.primed = false;
        self.read_bytes = null;
        self.write_bytes = null;
        self.each_read = null;
        self.each_write = null;
    }

    fn connect(self: *Disk) bool {
        if (c.PdhOpenQueryW(null, 0, &self.query) != 0) return false;
        _ = c.PdhAddEnglishCounterW(self.query, w("\\PhysicalDisk(_Total)\\Disk Read Bytes/sec"), 0, &self.read_bytes);
        _ = c.PdhAddEnglishCounterW(self.query, w("\\PhysicalDisk(_Total)\\Disk Write Bytes/sec"), 0, &self.write_bytes);
        // Retain the wildcard counter handles for the formatted-array API.
        _ = c.PdhAddEnglishCounterW(self.query, w("\\PhysicalDisk(*)\\Disk Read Bytes/sec"), 0, &self.each_read);
        _ = c.PdhAddEnglishCounterW(self.query, w("\\PhysicalDisk(*)\\Disk Write Bytes/sec"), 0, &self.each_write);
        return self.read_bytes != null or self.write_bytes != null;
    }

    fn read(self: *Disk, allocator: std.mem.Allocator, rows: *devices.Table) rates.Pair {
        const now = c.GetTickCount64();
        if (self.query == null and (now < self.retry_ms or !self.connect())) {
            if (now >= self.retry_ms) self.retryLater(now);
            return .{};
        }
        if (c.PdhCollectQueryData(self.query) != 0) {
            self.retryLater(now);
            return .{};
        }
        if (!self.primed) {
            self.primed = true;
            return .{};
        }
        self.appendDisks(allocator, rows, self.each_read, false);
        self.appendDisks(allocator, rows, self.each_write, true);
        return .{ .first = value(self.read_bytes), .second = value(self.write_bytes) };
    }

    fn appendDisks(self: *Disk, allocator: std.mem.Allocator, rows: *devices.Table, counter: c.PDH_HCOUNTER, write: bool) void {
        for (self.scratch.get(allocator, counter, c.PDH_FMT_LARGE) orelse return) |*entry| {
            const name = self.scratch.name(entry) orelse continue;
            if (devices.diskId(name)) |id| rows.addDisk(id, name, write, pdh.integer(entry.FmtValue));
        }
    }

    fn retryLater(self: *Disk, now: u64) void {
        self.close();
        self.retry_ms = now +| 15000;
    }

    fn value(counter: c.PDH_HCOUNTER) ?u64 {
        if (counter == null) return null;
        var output: c.PDH_FMT_COUNTERVALUE = undefined;
        if (c.PdhGetFormattedCounterValue(counter, c.PDH_FMT_LARGE, null, &output) != 0) return null;
        return pdh.integer(output);
    }
};
