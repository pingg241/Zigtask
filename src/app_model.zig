const std = @import("std");
const Text = @import("session_model.zig").Text;
const Identity = @import("model.zig").Identity;

pub const Row = struct {
    identity: Identity,
    title: Text(160) = .{},
    process: Text(128) = .{},
    app_id: Text(160) = .{},
    windows: usize = 1,
    cpu: ?u16,
    memory: ?u64,
    totals: History.Totals = .{},
    observed_group_delta: ?u64 = null,
};

pub const Group = struct {
    first: u16,
    processes: usize = 1,
    windows: usize,
    cpu: ?u16,
    memory: ?u64,
    observed_delta: ?u64 = null,
    totals: History.Totals = .{},

    fn add(self: *Group, row: *const Row) void {
        self.processes += 1;
        self.windows +|= row.windows;
        self.cpu = if (self.cpu != null and row.cpu != null) @min(1000, self.cpu.? +| row.cpu.?) else null;
        self.memory = if (self.memory != null and row.memory != null) self.memory.? +| row.memory.? else null;
        if (row.observed_group_delta) |delta| self.observed_delta = (self.observed_delta orelse 0) +| delta;
    }
};

pub const Table = struct {
    pub const limit = 256;
    rows: [limit]Row = undefined,
    count: usize = 0,
    queried: bool = false,
    grouped: bool = false,
    group_count: usize = 0,
    groups: [limit]Group = undefined,
    unavailable: bool = false,
    truncated: bool = false,

    pub fn add(self: *Table, identity: Identity, title: []const u16, process: []const u16, cpu: ?u16, memory: ?u64, app_id: []const u16) bool {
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
        // Never group by a truncated or empty identifier.
        if (app_id.len > 0 and app_id.len <= row.app_id.data.len) row.app_id.set(app_id);
        return true;
    }

    pub fn items(self: *const Table) []const Row {
        return self.rows[0..self.count];
    }

    pub fn processAt(self: *const Table, index: usize, grouped: bool) ?Identity {
        const source = if (grouped) blk: {
            if (!self.grouped or index >= self.group_count) return null;
            const entry = &self.groups[index];
            if (entry.processes != 1) return null;
            break :blk entry.first;
        } else index;
        return if (source < self.count) self.rows[source].identity else null;
    }

    pub fn contains(self: *const Table, id: Identity) bool {
        for (self.items()) |*row| if (id.same(row.identity)) return true;
        return false;
    }

    pub fn group(self: *Table) void {
        self.group_count = 0;
        self.grouped = true;
        for (self.items(), 0..) |*row, i| {
            const key = row.app_id.get();
            if (key.len > 0) {
                for (self.groups[0..self.group_count]) |*g| {
                    if (!std.mem.eql(u16, key, self.rows[g.first].app_id.get())) continue;
                    g.add(row);
                    break;
                } else {
                    self.appendGroup(i, row);
                }
            } else self.appendGroup(i, row);
        }
    }

    fn appendGroup(self: *Table, i: usize, row: *const Row) void {
        self.groups[self.group_count] = .{
            .first = @intCast(i),
            .windows = row.windows,
            .cpu = row.cpu,
            .memory = row.memory,
            .observed_delta = row.observed_group_delta,
            .totals = row.totals,
        };
        self.group_count += 1;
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
    try std.testing.expect(list.add(key, w("One"), w("a.exe"), 42, 88, &.{}));
    try std.testing.expect(list.add(key, w("Two"), w("a.exe"), 42, 88, &.{}));
    try std.testing.expect(list.add(.{ .pid = 14, .born = 9 }, w("Different"), w("b.exe"), null, null, &.{}));
    try std.testing.expect(list.add(.{ .pid = 18, .born = 0 }, w("Unknown"), w("unknown.exe"), 5, 3, &.{}));
    try std.testing.expectEqual(@as(usize, 2), list.items().len);
    try std.testing.expectEqual(@as(usize, 2), list.items()[0].windows);
    try std.testing.expectEqual(@as(?u64, 88), list.items()[0].memory);
    try std.testing.expectEqual(@as(?u16, 42), list.items()[0].cpu);
}

pub const Filter = union(enum) {
    all,
    text: []const u16,
    pid: u32,
    invalid,

    pub fn fromText(query: []const u16) Filter {
        if (query.len == 0) return .all;
        const parsed = @import("view.zig").ProcessQuery.parse(query);
        if (parsed.exact_pid) return if (parsed.pid) |pid| .{ .pid = pid } else .invalid;
        return .{ .text = query };
    }

    pub fn indices(self: Filter, table: *const Table, grouped: bool, dest: *[Table.limit]u16, contains_text: *const fn ([]const u16, []const u16) bool) []u16 {
        const count = if (grouped) (if (table.grouped) table.group_count else 0) else table.count;
        const pid_row: ?*const Row = if (self == .pid) blk: {
            for (table.items()) |*row| {
                if (row.identity.pid == self.pid) break :blk row;
            }
            break :blk null;
        } else null;
        var out: usize = 0;
        for (0..count) |i| {
            const row = &table.rows[if (grouped) table.groups[i].first else i];
            const matches = switch (self) {
                .all => true,
                .invalid => false,
                .text => |query| contains_text(row.title.get(), query) or contains_text(row.process.get(), query) or
                    (grouped and contains_text(row.app_id.get(), query)),
                .pid => if (pid_row) |selected| row.identity.same(selected.identity) or
                    (grouped and row.app_id.get().len != 0 and std.mem.eql(u16, row.app_id.get(), selected.app_id.get())) else false,
            };
            if (matches) {
                dest[out] = @intCast(i);
                out += 1;
            }
        }
        return dest[0..out];
    }
};

test "application filter matches text and maps a non-representative PID to its exact group" {
    const w = std.unicode.utf8ToUtf16LeStringLiteral;
    const search = struct {
        fn has(haystack: []const u16, needle: []const u16) bool {
            return std.mem.find(u16, haystack, needle) != null;
        }
    }.has;
    var table: Table = .{};
    try std.testing.expect(table.add(.{ .pid = 40, .born = 2 }, w("Editor"), w("app.exe"), null, null, w("Family!One")));
    try std.testing.expect(table.add(.{ .pid = 17, .born = 3 }, w("Second"), w("app.exe"), null, null, w("Family!One")));
    try std.testing.expect(table.add(.{ .pid = 58, .born = 4 }, w("Mail"), w("app.exe"), null, null, w("Family!Two")));
    table.group();
    var result: [Table.limit]u16 = undefined;
    try std.testing.expectEqualSlices(u16, &.{1}, Filter.fromText(w("PID:17")).indices(&table, false, &result, search));
    try std.testing.expectEqualSlices(u16, &.{0}, Filter.fromText(w("pid:17")).indices(&table, true, &result, search));
    try std.testing.expectEqualSlices(u16, &.{1}, Filter.fromText(w("Family!Two")).indices(&table, true, &result, search));
    try std.testing.expectEqualSlices(u16, &.{}, Filter.fromText(w("pid:bad")).indices(&table, true, &result, search));
}

pub const Capture = enum { off, tab, background, test_only };

pub fn captureMode(tab_visible: bool, background_enabled: bool, test_override: bool) Capture {
    if (tab_visible) return .tab;
    if (background_enabled) return .background;
    return if (test_override) .test_only else .off;
}

/// Group CPU only for the same verified process under the same exact app ID at both ends.
pub fn observedGroupWork(previous: *const Table, row: *const Row, delta: ?u64) ?u64 {
    const current_id = row.app_id.get();
    if (!previous.grouped or previous.unavailable or current_id.len == 0) return null;
    for (previous.items()) |*old| {
        if (old.identity.same(row.identity) and std.mem.eql(u16, old.app_id.get(), current_id)) return delta;
    }
    return null;
}

pub const GroupHistory = struct {
    pub const join_limit_ms = 8000;
    entries: [Table.limit]Entry = undefined,
    count: usize = 0,

    const Entry = struct {
        key: Text(160),
        stamp: u64,
        totals: History.Totals,
    };

    pub fn prune(self: *GroupHistory, now: u64) void {
        var next: usize = 0;
        for (self.entries[0..self.count]) |entry| {
            if (now < entry.stamp or now - entry.stamp > History.keep_ms) continue;
            self.entries[next] = entry;
            next += 1;
        }
        self.count = next;
    }

    pub fn record(self: *GroupHistory, key: []const u16, now: u64, work: ?u64, simultaneous_memory: ?u64) History.Totals {
        var owned: Text(160) = .{};
        if (key.len == 0 or key.len > owned.data.len) return .{};
        for (self.entries[0..self.count]) |*entry| {
            if (!std.mem.eql(u16, key, entry.key.get())) continue;
            if (now > entry.stamp) {
                if (work) |delta| entry.totals.work = (entry.totals.work orelse 0) +| delta;
                if (simultaneous_memory) |bytes| entry.totals.peak_memory = @max(entry.totals.peak_memory orelse 0, bytes);
                entry.stamp = now;
            }
            return entry.totals;
        }
        if (self.count == self.entries.len) return .{};
        owned.set(key);
        self.entries[self.count] = .{ .key = owned, .stamp = now, .totals = .{ .peak_memory = simultaneous_memory } };
        self.count += 1;
        return self.entries[self.count - 1].totals;
    }
};

pub const History = struct {
    pub const keep_ms = 300_000;
    rows: [Table.limit]Entry = undefined,
    count: usize = 0,

    pub const Totals = struct { work: ?u64 = null, peak_memory: ?u64 = null };
    pub const Entry = struct {
        id: Identity,
        name: Text(128) = .{},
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

    pub fn record(self: *History, id: Identity, now: u64, previous_sample: ?u64, work: ?u64, memory: ?u64) Totals {
        return self.recordNamed(id, &.{}, now, previous_sample, work, memory);
    }

    pub fn recordNamed(self: *History, id: Identity, name: []const u16, now: u64, previous_sample: ?u64, work: ?u64, memory: ?u64) Totals {
        if (id.born == 0) return .{};
        for (self.rows[0..self.count]) |*entry| {
            if (id.same(entry.id)) {
                // A redraw or duplicate delivery at the same time cannot add work twice.
                if (now > entry.last_seen) {
                    if (previous_sample == entry.last_seen) {
                        if (work) |v| entry.totals.work = (entry.totals.work orelse 0) +| v;
                    }
                    entry.last_seen = now;
                    if (name.len != 0 and entry.name.get().len == 0) entry.name.set(name);
                    if (memory) |v| entry.totals.peak_memory = @max(entry.totals.peak_memory orelse 0, v);
                }
                return entry.totals;
            }
        }
        if (self.count == self.rows.len) return .{};
        // Do not charge work from before the group's first observation.
        self.rows[self.count] = .{ .id = id, .last_seen = now, .totals = .{ .peak_memory = memory } };
        self.rows[self.count].name.set(name);
        self.count += 1;
        return self.rows[self.count - 1].totals;
    }

    pub fn recent(self: *const History, now: u64, dest: *[Table.limit]u16) []const u16 {
        var count: usize = 0;
        for (self.rows[0..self.count], 0..) |*entry, i| {
            if (entry.last_seen > now or now - entry.last_seen > keep_ms) continue;
            dest[count] = @intCast(i);
            count += 1;
        }
        std.sort.pdq(u16, dest[0..count], self, struct {
            fn less(history: *const History, i: u16, j: u16) bool {
                const a, const b = .{ &history.rows[i], &history.rows[j] };
                if (a.last_seen != b.last_seen) return a.last_seen > b.last_seen;
                if (a.id.pid != b.id.pid) return a.id.pid < b.id.pid;
                return a.id.born < b.id.born;
            }
        }.less);
        return dest[0..count];
    }
};

test "recent app observations retain expired-window entries but not expired data or reused identities" {
    const w = std.unicode.utf8ToUtf16LeStringLiteral;
    var history: History = .{};
    const old: Identity = .{ .pid = 19, .born = 1 };
    const fresh: Identity = .{ .pid = 19, .born = 2 };
    _ = history.recordNamed(old, w("old.exe"), 100, null, null, 1024);
    _ = history.recordNamed(fresh, w("new.exe"), 200, null, null, 2048);
    var idx: [Table.limit]u16 = undefined;
    try std.testing.expectEqualSlices(u16, &.{ 1, 0 }, history.recent(300, &idx));
    try std.testing.expectEqualSlices(u16, w("old.exe"), history.rows[0].name.get());
    try std.testing.expectEqualSlices(u16, w("new.exe"), history.rows[1].name.get());
    try std.testing.expectEqualSlices(u16, &.{1}, history.recent(100 + History.keep_ms + 1, &idx));
}

test "application history ignores first and duplicate deltas and expires by identity" {
    const id: Identity = .{ .pid = 42, .born = 10 };
    var history: History = .{};
    try std.testing.expectEqual(History.Totals{ .peak_memory = 50 }, history.record(id, 100, null, 100, 50));
    try std.testing.expectEqual(History.Totals{ .peak_memory = 57, .work = 2 }, history.record(id, 200, 100, 2, 57));
    try std.testing.expectEqual(History.Totals{ .peak_memory = 57, .work = 2 }, history.record(id, 200, 100, 9999, 9999));
    try std.testing.expectEqual(History.Totals{}, history.record(.{ .pid = 42, .born = 11 }, 201, 200, 99, null));
    history.prune(200 + History.keep_ms + 1);
    try std.testing.expectEqual(@as(usize, 1), history.count);
    try std.testing.expectEqual(@as(u64, 11), history.rows[0].id.born);
}

test "verified app groups merge exact identities only and preserve incomplete totals" {
    const w = std.unicode.utf8ToUtf16LeStringLiteral;
    var table: Table = .{};
    try std.testing.expect(table.add(.{ .pid = 1, .born = 1 }, w("A"), w("host.exe"), 150, 100, w("Family!A")));
    try std.testing.expect(table.add(.{ .pid = 2, .born = 2 }, w("A2"), w("host.exe"), 300, null, w("Family!A")));
    try std.testing.expect(table.add(.{ .pid = 3, .born = 3 }, w("B"), w("host.exe"), 200, 80, w("Family!B")));
    try std.testing.expect(table.add(.{ .pid = 4, .born = 4 }, w("C"), w("host.exe"), 210, 80, &.{}));
    try std.testing.expect(table.add(.{ .pid = 5, .born = 5 }, w("C"), w("host.exe"), 200, 80, &.{}));
    table.group();
    try std.testing.expectEqual(@as(usize, 4), table.group_count);
    try std.testing.expectEqual(@as(usize, 2), table.groups[0].processes);
    try std.testing.expectEqual(@as(usize, 2), table.groups[0].windows);
    try std.testing.expectEqual(@as(?u16, 450), table.groups[0].cpu);
    try std.testing.expectEqual(@as(?u64, null), table.groups[0].memory);
    try std.testing.expectEqual(@as(?Identity, null), table.processAt(0, true));
    try std.testing.expectEqual(@as(?Identity, .{ .pid = 3, .born = 3 }), table.processAt(1, true));
    try std.testing.expectEqual(@as(?Identity, .{ .pid = 1, .born = 1 }), table.processAt(0, false));
    try std.testing.expectEqual(@as(?Identity, null), table.processAt(table.group_count, true));
    try std.testing.expectEqual(@as(usize, 1), table.groups[1].processes);
}

test "app history counts only matching process identity and app ID between observations" {
    const w = std.unicode.utf8ToUtf16LeStringLiteral;
    var before: Table = .{};
    const id: Identity = .{ .pid = 9, .born = 3 };
    try std.testing.expect(before.add(id, w("A"), w("host.exe"), 0, null, w("Family!A")));
    var now: Table = .{};
    try std.testing.expect(now.add(id, w("A"), w("host.exe"), 0, null, w("Family!A")));
    const current = &now.rows[0];
    try std.testing.expectEqual(@as(?u64, null), observedGroupWork(&before, current, 17));
    before.group();
    try std.testing.expectEqual(@as(?u64, 17), observedGroupWork(&before, current, 17));
    current.identity.born = 4;
    try std.testing.expectEqual(@as(?u64, null), observedGroupWork(&before, current, 17));
    current.identity.born = 3;
    current.app_id.set(w("Family!B"));
    try std.testing.expectEqual(@as(?u64, null), observedGroupWork(&before, current, 17));
}

test "observed app history survives new membership but doesn't duplicate work or guess a peak" {
    const key = std.unicode.utf8ToUtf16LeStringLiteral("Family!A");
    var h: GroupHistory = .{};
    try std.testing.expectEqual(History.Totals{ .peak_memory = 40 }, h.record(key, 10, 9, 40));
    try std.testing.expectEqual(History.Totals{ .work = 15, .peak_memory = 41 }, h.record(key, 11, 15, 41));
    try std.testing.expectEqual(History.Totals{ .work = 15, .peak_memory = 41 }, h.record(key, 11, 99, 190));
    try std.testing.expectEqual(History.Totals{ .work = 15, .peak_memory = 41 }, h.record(key, 100, null, null));
    h.prune(History.keep_ms + 101);
    try std.testing.expectEqual(@as(usize, 0), h.count);
}

test "app history stays page-only unless background tracking is explicitly enabled" {
    try std.testing.expectEqual(Capture.off, captureMode(false, false, false));
    try std.testing.expectEqual(Capture.tab, captureMode(true, false, false));
    try std.testing.expectEqual(Capture.background, captureMode(false, true, false));
    try std.testing.expectEqual(Capture.tab, captureMode(true, true, false));
}

test "ordinary app CPU history excludes unobserved gaps and replaced processes" {
    const key = Identity{ .pid = 41, .born = 2 };
    var history: History = .{};
    try std.testing.expectEqual(@as(?u64, null), history.record(key, 100, null, 25, 1).work);
    try std.testing.expectEqual(@as(?u64, null), history.record(key, 200, 150, 25, 2).work);
    try std.testing.expectEqual(@as(?u64, 2), history.record(key, 210, 200, 2, 1).work);
    try std.testing.expectEqual(@as(?u64, null), history.record(.{ .pid = 41, .born = 3 }, 220, 210, 5, null).work);
}
