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
