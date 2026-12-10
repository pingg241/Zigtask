const std = @import("std");
const w = std.unicode.utf8ToUtf16LeStringLiteral;

pub const Adapter = struct { luid: u64, physical: u32 };
pub const Engine = struct { adapter: Adapter, ordinal: u32 };
pub const Instance = struct { engine: Engine, pid: u32 };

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
    if (!field(&parts, "engtype") or (parts.next() orelse return null).len == 0) return null;
    return .{ .pid = pid, .engine = .{ .adapter = adapter, .ordinal = ordinal } };
}

pub const Engines = struct {
    samples: std.AutoHashMapUnmanaged(Engine, f64) = .empty,

    pub fn add(self: *Engines, allocator: std.mem.Allocator, key: Engine, percent: f64) !void {
        if (!std.math.isFinite(percent) or percent < 0) return;
        const dst = try self.samples.getOrPut(allocator, key);
        if (!dst.found_existing) dst.value_ptr.* = 0;
        dst.value_ptr.* = @min(100, dst.value_ptr.* + percent);
    }

    pub fn busiest(self: *const Engines, filter: ?Adapter) ?u16 {
        var highest: ?f64 = null;
        var iterator = self.samples.iterator();
        while (iterator.next()) |item| {
            if (filter) |key| {
                if (!std.meta.eql(key, item.key_ptr.adapter)) continue;
            }
            highest = @max(highest orelse 0, item.value_ptr.*);
        }
        return if (highest) |value| @intFromFloat(@round(value * 10)) else null;
    }
};

test "gpu parses distinct physical nodes and keeps the full LUID" {
    const instance = engineInstance(w("pid_258_luid_0xffffffff_0x12345678_phys_2_eng_3_engtype_VideoDecode")).?;
    try std.testing.expectEqual(Instance{
        .pid = 258,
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
    try engines.add(alloc, .{ .adapter = a, .ordinal = 0 }, 25.2);
    try engines.add(alloc, .{ .adapter = a, .ordinal = 0 }, 25.0);
    try engines.add(alloc, .{ .adapter = a, .ordinal = 1 }, 40);
    try engines.add(alloc, .{ .adapter = b, .ordinal = 0 }, 79);
    try engines.add(alloc, .{ .adapter = b, .ordinal = 1 }, std.math.nan(f64));
    try std.testing.expectEqual(@as(?u16, 502), engines.busiest(a));
    try std.testing.expectEqual(@as(?u16, 790), engines.busiest(null));
    try engines.add(alloc, .{ .adapter = b, .ordinal = 0 }, 37);
    try std.testing.expectEqual(@as(?u16, 1000), engines.busiest(null));
}
