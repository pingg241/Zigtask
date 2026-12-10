const std = @import("std");
const win = @import("win.zig");
const c = win.c;
const w = win.wide;
const rates = @import("rates.zig");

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
        self.previous.deinit(allocator);
        self.current.deinit(allocator);
    }

    pub fn collect(self: *Sampler, allocator: std.mem.Allocator) Reading {
        var result = self.network(allocator);
        result.disk = self.disk.read();
        return result;
    }

    fn network(self: *Sampler, allocator: std.mem.Allocator) Reading {
        self.current.clearRetainingCapacity();
        var scan: NetworkScan = .{ .sampler = self, .allocator = allocator, .ms = c.GetTickCount64() };
        if (c.zt_visit_interfaces(&scan, NetworkScan.visit) == 0) {
            self.previous.clearRetainingCapacity();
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
        total: rates.Aggregate = .{},

        fn visit(context: ?*anyopaque, key: u64, received: u64, sent: u64) callconv(.c) c_int {
            const self: *NetworkScan = @ptrCast(@alignCast(context.?));
            const sample: rates.Baseline = .{ .time_ms = self.ms, .first = received, .second = sent };
            self.sampler.current.put(self.allocator, key, sample) catch return 0;
            if (self.sampler.previous.get(key)) |old| self.total.add(sample.rates(old));
            return 1;
        }
    };
};

const Interfaces = std.AutoHashMapUnmanaged(u64, rates.Baseline);

const Disk = struct {
    query: c.PDH_HQUERY = null,
    read_bytes: c.PDH_HCOUNTER = null,
    write_bytes: c.PDH_HCOUNTER = null,
    retry_ms: u64 = 0,
    primed: bool = false,

    fn close(self: *Disk) void {
        if (self.query != null) _ = c.PdhCloseQuery(self.query);
        self.query = null;
        self.primed = false;
        self.read_bytes = null;
        self.write_bytes = null;
    }

    fn connect(self: *Disk) bool {
        if (c.PdhOpenQueryW(null, 0, &self.query) != 0) return false;
        _ = c.PdhAddEnglishCounterW(self.query, w("\\PhysicalDisk(_Total)\\Disk Read Bytes/sec"), 0, &self.read_bytes);
        _ = c.PdhAddEnglishCounterW(self.query, w("\\PhysicalDisk(_Total)\\Disk Write Bytes/sec"), 0, &self.write_bytes);
        return self.read_bytes != null or self.write_bytes != null;
    }

    fn read(self: *Disk) rates.Pair {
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
        return .{ .first = value(self.read_bytes), .second = value(self.write_bytes) };
    }

    fn retryLater(self: *Disk, now: u64) void {
        self.close();
        self.retry_ms = now +| 15000;
    }

    fn value(counter: c.PDH_HCOUNTER) ?u64 {
        if (counter == null) return null;
        var output: c.PDH_FMT_COUNTERVALUE = undefined;
        if (c.PdhGetFormattedCounterValue(counter, c.PDH_FMT_LARGE, null, &output) != 0) return null;
        if (output.CStatus != c.PDH_CSTATUS_VALID_DATA and output.CStatus != c.PDH_CSTATUS_NEW_DATA) return null;
        return std.math.cast(u64, output.unnamed_0.largeValue);
    }
};
