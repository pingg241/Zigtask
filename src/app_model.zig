const std = @import("std");
const Text = @import("session_model.zig").Text;
const Identity = @import("model.zig").Identity;

pub const Row = struct {
    identity: Identity,
    title: Text(160) = .{},
    process: Text(128) = .{},
    windows: usize = 1,
    cpu: ?u16,
    memory: ?u64,
    totals: History.Totals = .{},
};

pub const Table = struct {
    pub const limit = 256;
    rows: [limit]Row = undefined,
    count: usize = 0,
    queried: bool = false,
    unavailable: bool = false,
    truncated: bool = false,

    pub fn add(self: *Table, identity: Identity, title: []const u16, process: []const u16, cpu: ?u16, memory: ?u64) bool {
        if (identity.born == 0) return true;
        for (self.rows[0..self.count]) |*row| {
            if (identity.same(row.identity)) {
                row.windows += 1;
                return true;
            }
        }
        if (self.count == self.rows.len) {
            self.truncated = true;
            return false;
        }
        const row = &self.rows[self.count];
        self.count += 1;
        row.* = .{ .identity = identity, .cpu = cpu, .memory = memory };
        row.title.set(title);
        row.process.set(process);
        return true;
    }

    pub fn items(self: *const Table) []const Row {
        return self.rows[0..self.count];
    }

    pub fn sort(self: *Table) void {
        std.sort.pdq(Row, self.rows[0..self.count], {}, struct {
            fn less(_: void, a: Row, b: Row) bool {
                const order = std.mem.order(u16, a.process.get(), b.process.get());
                return if (order == .eq) a.identity.pid < b.identity.pid else order == .lt;
            }
        }.less);
    }
};

test "application windows count once per process without multiplying resources" {
    const w = std.unicode.utf8ToUtf16LeStringLiteral;
    var list: Table = .{};
    const key: Identity = .{ .pid = 14, .born = 7 };
    try std.testing.expect(list.add(key, w("One"), w("a.exe"), 42, 88));
    try std.testing.expect(list.add(key, w("Two"), w("a.exe"), 42, 88));
    try std.testing.expect(list.add(.{ .pid = 14, .born = 9 }, w("Different"), w("b.exe"), null, null));
    try std.testing.expect(list.add(.{ .pid = 18, .born = 0 }, w("Unknown"), w("unknown.exe"), 5, 3));
    try std.testing.expectEqual(@as(usize, 2), list.items().len);
    try std.testing.expectEqual(@as(usize, 2), list.items()[0].windows);
    try std.testing.expectEqual(@as(?u64, 88), list.items()[0].memory);
    try std.testing.expectEqual(@as(?u16, 42), list.items()[0].cpu);
}

pub const History = struct {
    pub const keep_ms = 300_000;
    rows: [Table.limit]Entry = undefined,
    count: usize = 0,

    pub const Totals = struct { work: ?u64 = null, peak_memory: ?u64 = null };
    const Entry = struct {
        id: Identity,
        last_seen: u64,
        totals: Totals = .{},
    };

    pub fn prune(self: *History, now: u64) void {
        var output: usize = 0;
        for (self.rows[0..self.count]) |entry| {
            if (now < entry.last_seen or now - entry.last_seen > keep_ms) continue;
            self.rows[output] = entry;
            output += 1;
        }
        self.count = output;
    }

    pub fn record(self: *History, id: Identity, now: u64, work: ?u64, memory: ?u64) Totals {
        if (id.born == 0) return .{};
        for (self.rows[0..self.count]) |*entry| {
            if (id.same(entry.id)) {
                // A redraw or duplicate delivery at the same time cannot add work twice.
                if (now > entry.last_seen) {
                    entry.last_seen = now;
                    if (work) |v| entry.totals.work = (entry.totals.work orelse 0) +| v;
                    if (memory) |v| entry.totals.peak_memory = @max(entry.totals.peak_memory orelse 0, v);
                }
                return entry.totals;
            }
        }
        if (self.count == self.rows.len) return .{};
        // Do not charge work from before the group's first observation.
        self.rows[self.count] = .{ .id = id, .last_seen = now, .totals = .{ .peak_memory = memory } };
        self.count += 1;
        return self.rows[self.count - 1].totals;
    }
};

test "application history ignores first and duplicate deltas and expires by identity" {
    const id: Identity = .{ .pid = 42, .born = 10 };
    var history: History = .{};
    try std.testing.expectEqual(History.Totals{ .peak_memory = 50 }, history.record(id, 100, 100, 50));
    try std.testing.expectEqual(History.Totals{ .peak_memory = 57, .work = 2 }, history.record(id, 200, 2, 57));
    try std.testing.expectEqual(History.Totals{ .peak_memory = 57, .work = 2 }, history.record(id, 200, 9999, 9999));
    try std.testing.expectEqual(History.Totals{}, history.record(.{ .pid = 42, .born = 11 }, 201, 99, null));
    history.prune(200 + History.keep_ms + 1);
    try std.testing.expectEqual(@as(usize, 1), history.count);
    try std.testing.expectEqual(@as(u64, 11), history.rows[0].id.born);
}
