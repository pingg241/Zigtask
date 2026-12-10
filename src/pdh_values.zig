const std = @import("std");
const c = @import("win.zig").c;

const Item = c.PDH_FMT_COUNTERVALUE_ITEM_W;
const alignment: std.mem.Alignment = .fromByteUnits(@alignOf(Item));

pub const Array = struct {
    storage: std.ArrayListAligned(u8, alignment) = .empty,
    filled: usize = 0,

    pub fn deinit(self: *Array, allocator: std.mem.Allocator) void {
        self.storage.deinit(allocator);
    }

    pub fn get(self: *Array, allocator: std.mem.Allocator, counter: c.PDH_HCOUNTER, format: u32) ?[]const Item {
        self.filled = 0;
        if (counter == null) return null;
        var count: u32 = 0;
        var bytes: u32 = @intCast(self.storage.items.len);
        var rc = if (bytes > 0)
            c.PdhGetFormattedCounterArrayW(counter, format, &bytes, &count, @ptrCast(self.storage.items.ptr))
        else
            @as(c_long, @bitCast(@as(u32, c.PDH_MORE_DATA)));
        if (@as(u32, @bitCast(rc)) == c.PDH_MORE_DATA) {
            // Only a zero-sized call reliably reports the required size.
            bytes = 0;
            rc = c.PdhGetFormattedCounterArrayW(counter, format, &bytes, &count, null);
            if (@as(u32, @bitCast(rc)) != c.PDH_MORE_DATA or bytes == 0 or bytes > 1024 * 1024) return null;
            self.storage.resize(allocator, bytes) catch return null;
            rc = c.PdhGetFormattedCounterArrayW(counter, format, &bytes, &count, @ptrCast(self.storage.items.ptr));
        }
        if (rc != 0 or bytes > self.storage.items.len or count > bytes / @sizeOf(Item)) return null;
        self.filled = bytes;
        const entries: [*]const Item = @ptrCast(self.storage.items.ptr);
        return entries[0..count];
    }

    // PDH keeps strings in the same buffer as the item array. Do not scan
    // past the returned buffer if a provider hands back an incomplete item.
    pub fn name(self: *const Array, entry: *const Item) ?[]const u16 {
        if (entry.szName == null) return null;
        const first = @intFromPtr(self.storage.items.ptr);
        const addr = @intFromPtr(entry.szName);
        if (addr < first or addr - first >= self.filled or addr % @alignOf(u16) != 0) return null;
        const n = (self.filled - (addr - first)) / @sizeOf(u16);
        const ptr: [*]const u16 = @ptrCast(@alignCast(entry.szName));
        const span = ptr[0..n];
        return span[0 .. std.mem.indexOfScalar(u16, span, 0) orelse return null];
    }
};

pub fn integer(value: c.PDH_FMT_COUNTERVALUE) ?u64 {
    return if (valid(value.CStatus)) std.math.cast(u64, value.unnamed_0.largeValue) else null;
}

pub fn floating(value: c.PDH_FMT_COUNTERVALUE) ?f64 {
    return if (valid(value.CStatus)) value.unnamed_0.doubleValue else null;
}

fn valid(status: u32) bool {
    return status == c.PDH_CSTATUS_VALID_DATA or status == c.PDH_CSTATUS_NEW_DATA;
}
