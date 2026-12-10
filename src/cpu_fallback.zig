const std = @import("std");
const win = @import("win.zig");
const c = win.c;
const w = win.wide;
const pdh = @import("pdh_values.zig");

// The legacy GetSystemTimes result only covers the caller's group on
// multi-group Windows hosts. Keep the locale-neutral all-group counter hot.
pub const Sampler = struct {
    query: c.PDH_HQUERY = null,
    total: c.PDH_HCOUNTER = null,
    primed: bool = false,
    retry_after: u64 = 0,

    pub fn close(self: *Sampler) void {
        if (self.query != null) _ = c.PdhCloseQuery(self.query);
        self.query = null;
        self.total = null;
        self.primed = false;
    }

    pub fn read(self: *Sampler) ?u16 {
        const now = c.GetTickCount64();
        if (self.query == null) {
            if (now < self.retry_after) return null;
            if (c.PdhOpenQueryW(null, 0, &self.query) != 0 or
                c.PdhAddEnglishCounterW(self.query, w("\\Processor Information(_Total)\\% Processor Time"), 0, &self.total) != 0)
            {
                self.delay(now);
                return null;
            }
        }
        if (c.PdhCollectQueryData(self.query) != 0) {
            self.delay(now);
            return null;
        }
        if (!self.primed) {
            self.primed = true;
            return null;
        }
        var value: c.PDH_FMT_COUNTERVALUE = undefined;
        if (c.PdhGetFormattedCounterValue(self.total, c.PDH_FMT_DOUBLE, null, &value) != 0) return null;
        const percent = pdh.floating(value) orelse return null;
        if (!std.math.isFinite(percent) or percent < 0) return null;
        return @intFromFloat(@round(@min(percent, 100) * 10));
    }

    fn delay(self: *Sampler, now: u64) void {
        self.close();
        self.retry_after = now +| 30_000;
    }
};
