const std = @import("std");
const win = @import("win.zig");
const c = win.c;
const w = win.wide;
const model = @import("core_model.zig");
const pdh = @import("pdh_values.zig");

pub const Sampler = struct {
    query: c.PDH_HQUERY = null,
    counter: c.PDH_HCOUNTER = null,
    values: pdh.Array = .{},
    primed: bool = false,
    retry_at: u64 = 0,

    pub fn close(self: *Sampler) void {
        if (self.query != null) _ = c.PdhCloseQuery(self.query);
        self.query = null;
        self.counter = null;
        self.primed = false;
    }

    pub fn deinit(self: *Sampler, allocator: std.mem.Allocator) void {
        self.close();
        self.values.deinit(allocator);
    }

    pub fn collect(self: *Sampler, allocator: std.mem.Allocator, table: *model.Table) void {
        table.count = 0;
        table.truncated = false;
        table.state = .unavailable;
        const now = c.GetTickCount64();
        if (self.query == null) {
            if (now < self.retry_at) return;
            if (c.PdhOpenQueryW(null, 0, &self.query) != 0 or c.PdhAddEnglishCounterW(
                self.query,
                w("\\Processor Information(*)\\% Processor Time"),
                0,
                &self.counter,
            ) != 0) {
                self.retry(now);
                return;
            }
        }
        if (c.PdhCollectQueryData(self.query) != 0) {
            self.retry(now);
            return;
        }
        if (!self.primed) {
            self.primed = true;
            table.state = .warming_up;
            return;
        }
        for (self.values.get(allocator, self.counter, c.PDH_FMT_DOUBLE) orelse return) |*entry| {
            const name = self.values.name(entry) orelse continue;
            const id = model.split(name) orelse continue;
            table.add(.{ .id = id, .used = model.percent(pdh.floating(entry.FmtValue)) });
        }
        if (table.count > 0) {
            table.sort();
            table.state = .measured;
        }
    }

    fn retry(self: *Sampler, now: u64) void {
        self.close();
        self.retry_at = now +| 15000;
    }
};
