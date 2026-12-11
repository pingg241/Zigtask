const std = @import("std");
const c = @import("win.zig").c;
const model = @import("endpoint_model.zig");

pub const Sampler = struct {
    data: std.ArrayListAligned(u8, .@"8") = .empty,

    pub fn deinit(self: *Sampler, allocator: std.mem.Allocator) void {
        self.data.deinit(allocator);
    }

    pub fn collect(self: *Sampler, allocator: std.mem.Allocator, table: *model.Table) void {
        table.count = 0;
        table.queried = 0;
        table.unavailable = 0;
        table.truncated = false;
        inline for (.{ model.Protocol.tcp4, model.Protocol.tcp6, model.Protocol.udp4, model.Protocol.udp6 }) |protocol| {
            table.queried += 1;
            if (!self.read(protocol, allocator, table)) table.unavailable += 1;
        }
        table.sort();
    }

    fn read(self: *Sampler, comptime protocol: model.Protocol, allocator: std.mem.Allocator, model_table: *model.Table) bool {
        const family = if (protocol == .tcp4 or protocol == .udp4) c.AF_INET else c.AF_INET6;
        const tcp = protocol == .tcp4 or protocol == .tcp6;
        const Table = switch (protocol) {
            .tcp4 => c.MIB_TCPTABLE_OWNER_PID,
            .tcp6 => c.MIB_TCP6TABLE_OWNER_PID,
            .udp4 => c.MIB_UDPTABLE_OWNER_PID,
            .udp6 => c.MIB_UDP6TABLE_OWNER_PID,
        };
        const Row = @FieldType(Table, "table");
        const Record = @typeInfo(Row).array.child;
        const offset = @offsetOf(Table, "table");
        for (0..3) |_| {
            var len: u32 = @intCast(self.data.items.len);
            const buffer: ?*anyopaque = if (len == 0) null else self.data.items.ptr;
            const rc = if (tcp)
                c.GetExtendedTcpTable(buffer, &len, 0, family, c.TCP_TABLE_OWNER_PID_ALL, 0)
            else
                c.GetExtendedUdpTable(buffer, &len, 0, family, c.UDP_TABLE_OWNER_PID, 0);
            if (rc == c.ERROR_INSUFFICIENT_BUFFER) {
                if (len <= self.data.items.len or len > 4 * 1024 * 1024) return false;
                self.data.resize(allocator, len) catch return false;
                continue;
            }
            if (rc != 0 or len < offset or len > self.data.items.len) return false;
            const table: *const Table = @ptrCast(self.data.items.ptr);
            if (table.dwNumEntries > (len - offset) / @sizeOf(Record)) return false;
            const values: [*]const Record = @ptrCast(&table.table);
            for (values[0..table.dwNumEntries]) |*entry| {
                const listening = tcp and entry.dwState == c.MIB_TCP_STATE_LISTEN;
                const local = if (family == c.AF_INET)
                    model.v4(entry.dwLocalAddr, entry.dwLocalPort)
                else
                    model.v6(entry.ucLocalAddr, entry.dwLocalScopeId, entry.dwLocalPort);
                const remote: ?model.Endpoint = if (!tcp or listening) null else if (family == c.AF_INET)
                    model.v4(entry.dwRemoteAddr, entry.dwRemotePort)
                else
                    model.v6(entry.ucRemoteAddr, entry.dwRemoteScopeId, entry.dwRemotePort);
                if (!model_table.append(.{ .protocol = protocol, .pid = entry.dwOwningPid, .local = local, .remote = remote, .state = if (tcp) entry.dwState else null })) break;
            }
            return true;
        }
        return false;
    }
};
