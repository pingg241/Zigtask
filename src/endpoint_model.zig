const std = @import("std");
pub const Protocol = enum { tcp4, tcp6, udp4, udp6 };
pub const Address = union(enum) { v4: [4]u8, v6: [16]u8 };
pub const Endpoint = struct {
    addr: Address,
    port: u16,
    scope: u32 = 0,
};

pub const Row = struct {
    protocol: Protocol,
    pid: u32,
    local: Endpoint,
    remote: ?Endpoint = null,
    state: ?u32 = null,
};

pub const Table = struct {
    pub const limit = 4096;
    rows: [limit]Row = undefined,
    count: usize = 0,
    queried: usize = 0,
    unavailable: usize = 0,
    truncated: bool = false,

    pub fn append(self: *Table, row: Row) bool {
        if (self.count == self.rows.len) {
            self.truncated = true;
            return false;
        }
        self.rows[self.count] = row;
        self.count += 1;
        return true;
    }

    pub fn peek(self: *const Table) []const Row {
        return self.rows[0..self.count];
    }

    pub fn sort(self: *Table) void {
        std.sort.pdq(Row, self.rows[0..self.count], {}, struct {
            fn less(_: void, a: Row, b: Row) bool {
                if (a.protocol != b.protocol) return @backingInt(a.protocol) < @backingInt(b.protocol);
                if (a.pid != b.pid) return a.pid < b.pid;
                if (a.local.port != b.local.port) return a.local.port < b.local.port;
                return (if (a.remote) |e| e.port else 0) < (if (b.remote) |e| e.port else 0);
            }
        }.less);
    }
};

pub const Filter = union(enum) {
    all,
    invalid,
    pid_exact: u32,
    port_exact: u16,

    pub fn fromText(text: []const u16) Filter {
        if (text.len == 0) return .all;
        const parse = @import("view.zig").parsePid;
        if (text.len >= 5 and (text[0] == 'p' or text[0] == 'P') and
            (text[1] == 'o' or text[1] == 'O') and (text[2] == 'r' or text[2] == 'R') and
            (text[3] == 't' or text[3] == 'T') and text[4] == ':')
        {
            const number = parse(text[5..]) orelse return .invalid;
            return if (std.math.cast(u16, number)) |port| .{ .port_exact = port } else .invalid;
        }
        return if (parse(text)) |pid| .{ .pid_exact = pid } else .invalid;
    }

    pub fn match(self: Filter, table: *const Table, indices: *[Table.limit]u16) usize {
        return switch (self) {
            .all => table.count,
            .invalid => 0,
            .pid_exact, .port_exact => blk: {
                var displayed: usize = 0;
                for (table.peek(), 0..) |row, i| {
                    const matched = switch (self) {
                        .pid_exact => |pid| row.pid == pid,
                        .port_exact => |port| row.local.port == port or if (row.remote) |remote| remote.port == port else false,
                        else => unreachable,
                    };
                    if (!matched) continue;
                    indices[displayed] = @intCast(i);
                    displayed += 1;
                }
                break :blk displayed;
            },
        };
    }

    pub fn index(self: Filter, indices: *const [Table.limit]u16, visible: usize, row: usize) ?usize {
        if (row >= visible) return null;
        return if (self == .all) row else indices[row];
    }
};

pub fn format(endpoint: Endpoint, out: []u8) []const u8 {
    return switch (endpoint.addr) {
        .v4 => |a| std.mem.print(out, "{d}.{d}.{d}.{d}:{d}", .{ a[0], a[1], a[2], a[3], endpoint.port }) catch "?",
        .v6 => |a| blk: {
            var groups: [8]u16 = undefined;
            for (&groups, 0..) |*g, i| g.* = (@as(u16, a[2 * i]) << 8) | a[2 * i + 1];
            var scope: [20]u8 = undefined;
            const suffix = if (endpoint.scope == 0) "" else std.mem.print(&scope, "%{d}", .{endpoint.scope}) catch "";
            break :blk std.mem.print(out, "[{x}:{x}:{x}:{x}:{x}:{x}:{x}:{x}{s}]:{d}", .{
                groups[0], groups[1], groups[2], groups[3], groups[4], groups[5], groups[6], groups[7], suffix, endpoint.port,
            }) catch "?";
        },
    };
}

pub fn v4(address: u32, port_network: u32) Endpoint {
    return .{
        .addr = .{ .v4 = .{ @truncate(address), @truncate(address >> 8), @truncate(address >> 16), @truncate(address >> 24) } },
        .port = @byteSwap(@as(u16, @truncate(port_network))),
    };
}

pub fn v6(address: [16]u8, scope_id: u32, port_network: u32) Endpoint {
    return .{ .addr = .{ .v6 = address }, .scope = @byteSwap(scope_id), .port = @byteSwap(@as(u16, @truncate(port_network))) };
}

test "local endpoint formatting decodes IPv4 and network-order port" {
    var buf: [80]u8 = undefined;
    try std.testing.expectEqualStrings("127.0.0.1:8080", format(v4(0x0100007f, 0x901f), &buf));
    try std.testing.expectEqualStrings("0.0.0.0:0", format(v4(0, 0), &buf));
}

test "local endpoint formatting keeps IPv6 scope and brackets" {
    var buf: [80]u8 = undefined;
    const bytes: [16]u8 = .{ 0xfe, 0x80, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1 };
    try std.testing.expectEqualStrings("[fe80:0:0:0:0:0:0:1%12]:443", format(v6(bytes, 0x0c000000, 0xbb01), &buf));
}

test "endpoint PID filter preserves table order and rejects invalid input" {
    const w = std.unicode.utf8ToUtf16LeStringLiteral;
    var table: Table = .{};
    for ([_]u32{ 42, 420, 0, 42 }, 1..) |pid, port| {
        try std.testing.expect(table.append(.{
            .protocol = .tcp4,
            .pid = pid,
            .local = .{ .addr = .{ .v4 = .{ 127, 0, 0, 1 } }, .port = @intCast(port) },
        }));
    }
    var indices: [Table.limit]u16 = undefined;
    const filter = Filter.fromText(w("42"));
    const visible = filter.match(&table, &indices);
    try std.testing.expectEqual(@as(usize, 2), visible);
    try std.testing.expectEqual(@as(?usize, 0), filter.index(&indices, visible, 0));
    try std.testing.expectEqual(@as(?usize, 3), filter.index(&indices, visible, 1));
    try std.testing.expectEqual(@as(?usize, null), filter.index(&indices, visible, 2));
    try std.testing.expectEqual(@as(usize, 1), Filter.fromText(w("0")).match(&table, &indices));
    try std.testing.expectEqual(@as(usize, 0), Filter.fromText(w("4294967297")).match(&table, &indices));
    const all = Filter.fromText(w(""));
    try std.testing.expectEqual(@as(usize, 4), all.match(&table, &indices));
    try std.testing.expectEqual(@as(?usize, 2), all.index(&indices, table.count, 2));
}

test "exact endpoint ports include local and known remote ports without PID collisions" {
    const w = std.unicode.utf8ToUtf16LeStringLiteral;
    const addr: Address = .{ .v4 = .{ 127, 0, 0, 1 } };
    var table: Table = .{};
    try std.testing.expect(table.append(.{ .protocol = .tcp4, .pid = 300, .local = .{ .addr = addr, .port = 443 } }));
    const v6_loopback: Address = .{ .v6 = .{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1 } };
    try std.testing.expect(table.append(.{ .protocol = .tcp6, .pid = 301, .local = .{ .addr = v6_loopback, .port = 12345 }, .remote = .{ .addr = v6_loopback, .port = 443 } }));
    try std.testing.expect(table.append(.{ .protocol = .udp4, .pid = 443, .local = .{ .addr = addr, .port = 1443 } }));
    var indices: [Table.limit]u16 = undefined;
    try std.testing.expectEqual(@as(usize, 2), Filter.fromText(w("PoRt:443")).match(&table, &indices));
    try std.testing.expectEqualSlices(u16, &.{ 0, 1 }, indices[0..2]);
    try std.testing.expectEqual(@as(usize, 1), Filter.fromText(w("443")).match(&table, &indices));
    try std.testing.expectEqual(@as(u16, 2), indices[0]);
    try std.testing.expectEqual(Filter.invalid, Filter.fromText(w("port:")));
    try std.testing.expectEqual(Filter.invalid, Filter.fromText(w("port:65536")));
    try std.testing.expectEqual(Filter.invalid, Filter.fromText(w("port:443 ")));
}
