const std = @import("std");
const Identity = @import("model.zig").Identity;
const w = std.unicode.utf8ToUtf16LeStringLiteral;

pub const Adapter = struct { luid: u64, physical: u32 };
pub const Engine = struct { adapter: Adapter, ordinal: u32 };
pub const Instance = struct { engine: Engine, pid: u32, class: Class };
pub const Class = enum { three_d, compute, copy, video_decode, video_encode, video_processing, other, mixed };

fn parseClass(text: []const u16) Class {
    inline for (.{
        .{ "3D", Class.three_d },
        .{ "Compute", Class.compute },
        .{ "Copy", Class.copy },
        .{ "VideoDecode", Class.video_decode },
        .{ "VideoEncode", Class.video_encode },
        .{ "VideoProcessing", Class.video_processing },
    }) |entry| if (std.mem.eql(u16, text, w(entry[0]))) return entry[1];
    return .other;
}

fn field(tokens: *std.mem.SplitIterator(u16, .scalar), comptime text: []const u8) bool {
    return std.mem.eql(u16, tokens.next() orelse return false, w(text));
}

fn number(comptime T: type, token: []const u16, radix: u8) ?T {
    if (token.len == 0) return null;
    var value: T = 0;
    for (token) |ch| {
        const digit: u16 = switch (ch) {
            '0'...'9' => ch - '0',
            'a'...'f' => ch - 'a' + 10,
            'A'...'F' => ch - 'A' + 10,
            else => return null,
        };
        if (digit >= radix) return null;
        value = std.math.mul(T, value, radix) catch return null;
        value = std.math.add(T, value, @intCast(digit)) catch return null;
    }
    return value;
}

fn hex(tokens: *std.mem.SplitIterator(u16, .scalar)) ?u32 {
    const token = tokens.next() orelse return null;
    if (token.len < 3 or token[0] != '0' or (token[1] != 'x' and token[1] != 'X')) return null;
    return number(u32, token[2..], 16);
}

fn adapterKey(tokens: *std.mem.SplitIterator(u16, .scalar)) ?Adapter {
    if (!field(tokens, "luid")) return null;
    const high = hex(tokens) orelse return null;
    const low = hex(tokens) orelse return null;
    if (!field(tokens, "phys")) return null;
    const physical = number(u32, tokens.next() orelse return null, 10) orelse return null;
    return .{ .luid = (@as(u64, high) << 32) | low, .physical = physical };
}

// Reject unfamiliar counter names; never merge distinct adapter or engine IDs.
pub fn adapterInstance(name: []const u16) ?Adapter {
    var parts = std.mem.splitScalar(u16, name, '_');
    const result = adapterKey(&parts) orelse return null;
    return if (parts.next() == null) result else null;
}

pub fn engineInstance(name: []const u16) ?Instance {
    var parts = std.mem.splitScalar(u16, name, '_');
    if (!field(&parts, "pid")) return null;
    const pid = number(u32, parts.next() orelse return null, 10) orelse return null;
    const adapter = adapterKey(&parts) orelse return null;
    if (!field(&parts, "eng")) return null;
    const ordinal = number(u32, parts.next() orelse return null, 10) orelse return null;
    if (!field(&parts, "engtype")) return null;
    const label = parts.next() orelse return null;
    if (label.len == 0) return null;
    // An adapter may use custom engine names; do not guess at unfamiliar suffixes.
    const class = if (parts.next() == null) parseClass(label) else Class.other;
    return .{ .pid = pid, .engine = .{ .adapter = adapter, .ordinal = ordinal }, .class = class };
}

pub const Row = struct { key: Engine, class: Class, usage: u16 };

pub const MemoryKind = enum { dedicated, shared };
pub const AdapterMemory = struct {
    key: Adapter,
    dedicated: ?u64 = null,
    shared: ?u64 = null,
};

pub const AdapterTable = struct {
    pub const limit = 64;
    rows: [limit]AdapterMemory = undefined,
    count: usize = 0,
    truncated: bool = false,

    pub fn set(self: *AdapterTable, key: Adapter, comptime kind: MemoryKind, amount: ?u64) void {
        for (self.rows[0..self.count]) |*row| {
            if (std.meta.eql(row.key, key)) {
                @field(row, @tagName(kind)) = amount;
                return;
            }
        }
        if (self.count == limit) {
            self.truncated = true;
            return;
        }
        const row = &self.rows[self.count];
        row.* = .{ .key = key };
        @field(row, @tagName(kind)) = amount;
        self.count += 1;
    }

    pub fn sort(self: *AdapterTable) void {
        std.sort.pdq(AdapterMemory, self.rows[0..self.count], {}, struct {
            fn less(_: void, a: AdapterMemory, b: AdapterMemory) bool {
                if (a.key.luid != b.key.luid) return a.key.luid < b.key.luid;
                return a.key.physical < b.key.physical;
            }
        }.less);
    }

    pub fn items(self: *const AdapterTable) []const AdapterMemory {
        return self.rows[0..self.count];
    }
};

fn more(_: void, a: Row, b: Row) bool {
    if (a.usage != b.usage) return a.usage > b.usage;
    if (a.key.adapter.luid != b.key.adapter.luid) return a.key.adapter.luid < b.key.adapter.luid;
    if (a.key.adapter.physical != b.key.adapter.physical) return a.key.adapter.physical < b.key.adapter.physical;
    return a.key.ordinal < b.key.ordinal;
}

pub const ScopeState = enum { global, waiting, unavailable, measured, empty };

pub const Table = struct {
    pub const limit = 128;
    target: ?Identity = null,
    scope: ScopeState = .global,
    memory: AdapterTable = .{},
    rows: [limit]Row = undefined,
    count: usize = 0,
    truncated: bool = false,

    pub fn items(self: *const Table) []const Row {
        return self.rows[0..self.count];
    }

    fn add(self: *Table, row: Row) void {
        if (self.count < limit) {
            self.rows[self.count] = row;
            self.count += 1;
            return;
        }
        self.truncated = true;
        var worst: usize = 0;
        for (self.items()[1..], 1..) |current, i| {
            if (more({}, self.rows[worst], current)) worst = i;
        }
        if (more({}, row, self.rows[worst])) self.rows[worst] = row;
    }
};

pub const Engines = struct {
    const Observation = struct { percent: f64, class: Class };

    samples: std.AutoHashMapUnmanaged(Engine, Observation) = .empty,

    pub fn add(self: *Engines, allocator: std.mem.Allocator, key: Engine, class: Class, percent: f64) !void {
        if (!std.math.isFinite(percent) or percent < 0) return;
        const dst = try self.samples.getOrPut(allocator, key);
        if (!dst.found_existing) dst.value_ptr.* = .{ .percent = 0, .class = class };
        const value = dst.value_ptr;
        if (value.class != class) value.class = .mixed;
        value.percent = @min(100, value.percent + percent);
    }

    pub fn addSelected(self: *Engines, allocator: std.mem.Allocator, selected_pid: u32, sample: Instance, percent: f64) !void {
        if (sample.pid == selected_pid) try self.add(allocator, sample.engine, sample.class, percent);
    }

    pub fn busiest(self: *const Engines, filter: ?Adapter) ?u16 {
        var highest: ?f64 = null;
        var it = self.samples.iterator();
        while (it.next()) |item| {
            if (filter) |key| {
                if (!std.meta.eql(key, item.key_ptr.adapter)) continue;
            }
            highest = @max(highest orelse 0, item.value_ptr.percent);
        }
        return if (highest) |value| @intFromFloat(@round(value * 10)) else null;
    }

    pub fn writeTable(self: *const Engines, out: *Table) void {
        out.count = 0;
        out.truncated = false;
        var it = self.samples.iterator();
        while (it.next()) |item| out.add(.{
            .key = item.key_ptr.*,
            .class = item.value_ptr.class,
            .usage = @intFromFloat(@round(item.value_ptr.percent * 10)),
        });
        std.sort.pdq(Row, out.rows[0..out.count], {}, more);
    }
};

test "gpu parses distinct physical nodes and keeps the full LUID" {
    const instance = engineInstance(w("pid_258_luid_0xffffffff_0x12345678_phys_2_eng_3_engtype_VideoDecode")).?;
    try std.testing.expectEqual(Instance{
        .pid = 258,
        .class = .video_decode,
        .engine = .{ .adapter = .{ .luid = 0xffffffff12345678, .physical = 2 }, .ordinal = 3 },
    }, instance);
    try std.testing.expectEqual(instance.engine.adapter, adapterInstance(w("luid_0xffffffff_0x12345678_phys_2")).?);
    try std.testing.expect(engineInstance(w("pid_258_luid_0x100000000_0x12345678_phys_2_eng_3_engtype_3D")) == null);
    try std.testing.expect(engineInstance(w("pid_258_luid_0x0_0x12345678_phys_2_video_3")) == null);
    try std.testing.expect(adapterInstance(w("_Total")) == null);
}

test "gpu sums contributions only on the same engine and reports the busiest" {
    const alloc = std.testing.allocator;
    var engines: Engines = .{};
    defer engines.samples.deinit(alloc);
    const a: Adapter = .{ .luid = 7, .physical = 0 };
    const b: Adapter = .{ .luid = 7, .physical = 1 };
    try std.testing.expectEqual(@as(?u16, null), engines.busiest(null));
    try engines.add(alloc, .{ .adapter = a, .ordinal = 0 }, .other, 25.2);
    try engines.add(alloc, .{ .adapter = a, .ordinal = 0 }, .other, 25.0);
    try engines.add(alloc, .{ .adapter = a, .ordinal = 1 }, .other, 40);
    try engines.add(alloc, .{ .adapter = b, .ordinal = 0 }, .other, 79);
    try engines.add(alloc, .{ .adapter = b, .ordinal = 1 }, .other, std.math.nan(f64));
    try std.testing.expectEqual(@as(?u16, 502), engines.busiest(a));
    try std.testing.expectEqual(@as(?u16, 790), engines.busiest(null));
    try engines.add(alloc, .{ .adapter = b, .ordinal = 0 }, .other, 37);
    try std.testing.expectEqual(@as(?u16, 1000), engines.busiest(null));
}

test "engine table keeps the busiest deterministically, separates adapters and handles mixed types" {
    const allocator = std.testing.allocator;
    const a: Adapter = .{ .luid = 7, .physical = 0 };
    const b: Adapter = .{ .luid = 7, .physical = 1 };
    var engines: Engines = .{};
    defer engines.samples.deinit(allocator);
    for (0..Table.limit + 4) |i| {
        try engines.add(allocator, .{ .adapter = a, .ordinal = @intCast(i) }, .compute, 1);
    }
    const key: Engine = .{ .adapter = b, .ordinal = 0 };
    try engines.add(allocator, key, .copy, 83);
    try engines.add(allocator, key, .other, 17);
    var table: Table = .{};
    engines.writeTable(&table);
    try std.testing.expect(table.truncated);
    try std.testing.expectEqual(Table.limit, table.count);
    try std.testing.expectEqual(Row{ .key = key, .class = .mixed, .usage = 1000 }, table.items()[0]);
    try std.testing.expectEqual(@as(u32, 0), table.items()[1].key.ordinal);
    try std.testing.expectEqual(@as(u32, Table.limit - 2), table.items()[Table.limit - 1].key.ordinal);
}

test "adapter memory joins exact physical nodes and distinguishes missing from zero" {
    var table: AdapterTable = .{};
    const a: Adapter = .{ .luid = 0x100000001, .physical = 0 };
    const b: Adapter = .{ .luid = 0x100000001, .physical = 1 };
    table.set(b, .shared, 73);
    table.set(a, .dedicated, 0);
    table.set(b, .dedicated, 12);
    table.sort();
    try std.testing.expectEqual(AdapterMemory{ .key = a, .dedicated = 0 }, table.items()[0]);
    try std.testing.expectEqual(AdapterMemory{ .key = b, .dedicated = 12, .shared = 73 }, table.items()[1]);
}

test "focused GPU aggregation excludes other PIDs even on the same engine" {
    const alloc = std.testing.allocator;
    var selected: Engines = .{};
    defer selected.samples.deinit(alloc);
    const engine: Engine = .{ .adapter = .{ .luid = 12, .physical = 0 }, .ordinal = 2 };
    try selected.addSelected(alloc, 53, .{ .pid = 54, .engine = engine, .class = .three_d }, 80);
    try std.testing.expectEqual(@as(?u16, null), selected.busiest(null));
    try selected.addSelected(alloc, 53, .{ .pid = 53, .engine = engine, .class = .three_d }, 7.2);
    try selected.addSelected(alloc, 53, .{ .pid = 54, .engine = engine, .class = .three_d }, 42);
    try std.testing.expectEqual(@as(?u16, 72), selected.busiest(null));
}
