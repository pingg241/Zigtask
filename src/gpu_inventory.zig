const std = @import("std");
const win = @import("win.zig");
const c = win.c;
const w = win.wide;

pub const Inventory = struct {
    const max = 16;
    rows: [max]c.ZtGpuAdapter = undefined,
    count: ?usize = null,
    truncated: bool = false,

    pub fn read(self: *Inventory) void {
        var truncated: c_int = 0;
        const count = c.zt_gpu_adapters(&self.rows, self.rows.len, &truncated);
        self.count = if (count < 0 or count > self.rows.len) null else @intCast(count);
        self.truncated = truncated != 0;
    }

    pub fn items(self: *const Inventory) []const c.ZtGpuAdapter {
        return self.rows[0 .. self.count orelse 0];
    }

    pub fn text(self: *const Inventory, allocator: std.mem.Allocator) ![:0]u16 {
        var out: std.ArrayList(u16) = .empty;
        defer out.deinit(allocator);
        try out.appendSlice(allocator, w("Windows DXGI adapter capacities (not current use or a process budget).\r\nThe LUID identifies the adapter, not an individual GPU counter node.\r\n\r\n"));
        if (self.count) |count| {
            if (count == 0) try out.appendSlice(allocator, w("No adapters reported.\r\n"));
        } else try out.appendSlice(allocator, w("DXGI adapter inventory unavailable.\r\n"));
        for (self.items()) |*row| {
            const name = std.mem.sliceTo(&row.description, 0);
            try out.appendSlice(allocator, if (name.len == 0) w("Unnamed adapter") else name);
            var values: [232]u16 = undefined;
            try out.appendSlice(allocator, capacityText(row, &values));
        }
        if (self.truncated) try out.appendSlice(allocator, w("List limited to the first 16 adapters.\r\n"));
        return out.toOwnedSliceSentinel(allocator, 0);
    }
};

pub fn capacityText(row: *const c.ZtGpuAdapter, buf: []u16) [:0]const u16 {
    const kind = if (row.software == 0) "Non-software adapter" else "Software adapter";
    const mib = 1024 * 1024;
    return win.decimal("\r\n{s} | LUID {x:0>16}\r\nDedicated video: {d} MiB\r\nDedicated system: {d} MiB\r\nShared system maximum: {d} MiB\r\n\r\n", .{ kind, row.luid, row.dedicated_video / mib, row.dedicated_system / mib, row.shared_system / mib }, buf);
}
