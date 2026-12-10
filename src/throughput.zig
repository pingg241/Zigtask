const std = @import("std");
const win = @import("win.zig");
const c = win.c;
const w = win.wide;
const rates = @import("rates.zig");
const devices = @import("devices.zig");

pub const Reading = struct {
    disk: rates.Pair = .{},
    network: rates.Pair = .{},
    adapters: ?usize = null,
};

// Only the sampling worker owns these handles and baselines.
pub const Sampler = struct {
    disk: Disk = .{},
    previous: Interfaces = .empty,
    current: Interfaces = .empty,

    pub fn deinit(self: *Sampler, allocator: std.mem.Allocator) void {
        self.disk.close();
        self.disk.scratch.deinit(allocator);
        self.previous.deinit(allocator);
        self.current.deinit(allocator);
    }

    pub fn collect(self: *Sampler, allocator: std.mem.Allocator, rows: *devices.Table) Reading {
        rows.* = .{};
        var result = self.network(allocator, rows);
        result.disk = self.disk.read(allocator, rows);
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

        fn visit(context: ?*anyopaque, key: u64, alias: [*c]const u16, received: u64, sent: u64) callconv(.c) c_int {
            const self: *NetworkScan = @ptrCast(@alignCast(context.?));
            const sample: rates.Baseline = .{ .time_ms = self.ms, .first = received, .second = sent };
            self.sampler.current.put(self.allocator, key, sample) catch return 0;
            const speed: rates.Pair = if (self.sampler.previous.get(key)) |old| sample.rates(old) else .{};
            self.total.add(speed);
            const name = std.mem.sliceTo(alias[0..129], 0);
            self.rows.add(devices.Row.init(.network, key, name, speed));
            return 1;
        }
    };
};

const Interfaces = std.AutoHashMapUnmanaged(u64, rates.Baseline);

const Disk = struct {
    query: c.PDH_HQUERY = null,
    read_bytes: c.PDH_HCOUNTER = null,
    write_bytes: c.PDH_HCOUNTER = null,
    each_read: c.PDH_HCOUNTER = null,
    each_write: c.PDH_HCOUNTER = null,
    scratch: std.ArrayListAligned(u8, .fromByteUnits(@alignOf(c.PDH_FMT_COUNTERVALUE_ITEM_W))) = .empty,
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
        if (counter == null) return;
        var count: u32 = 0;
        var bytes: u32 = @intCast(self.scratch.items.len);
        var rc = if (bytes > 0)
            c.PdhGetFormattedCounterArrayW(counter, c.PDH_FMT_LARGE, &bytes, &count, @ptrCast(self.scratch.items.ptr))
        else
            @as(c_long, @bitCast(@as(u32, c.PDH_MORE_DATA)));
        if (@as(u32, @bitCast(rc)) == c.PDH_MORE_DATA) {
            // A too-small nonzero buffer does not reliably return the required size.
            bytes = 0;
            rc = c.PdhGetFormattedCounterArrayW(counter, c.PDH_FMT_LARGE, &bytes, &count, null);
            if (@as(u32, @bitCast(rc)) != c.PDH_MORE_DATA or bytes == 0 or bytes > 1024 * 1024) return;
            self.scratch.resize(allocator, bytes) catch return;
            rc = c.PdhGetFormattedCounterArrayW(counter, c.PDH_FMT_LARGE, &bytes, &count, @ptrCast(self.scratch.items.ptr));
        }
        if (rc != 0 or count > bytes / @sizeOf(c.PDH_FMT_COUNTERVALUE_ITEM_W)) return;
        const values: [*]const c.PDH_FMT_COUNTERVALUE_ITEM_W = @ptrCast(self.scratch.items.ptr);
        for (values[0..count]) |*entry| {
            if (entry.szName == null) continue;
            const name = std.mem.span(@as([*:0]const u16, @ptrCast(entry.szName)));
            if (devices.diskId(name)) |id| rows.addDisk(id, name, write, formatted(entry.FmtValue));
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
        return formatted(output);
    }

    fn formatted(output: c.PDH_FMT_COUNTERVALUE) ?u64 {
        if (output.CStatus != c.PDH_CSTATUS_VALID_DATA and output.CStatus != c.PDH_CSTATUS_NEW_DATA) return null;
        return std.math.cast(u64, output.unnamed_0.largeValue);
    }
};
