const win = @import("win.zig");
const c = win.c;
const model = @import("session_model.zig");

pub fn collect(table: *model.Table) void {
    table.* = .{};
    var buffer: [*c]c.WTS_SESSION_INFOW = null;
    var count: u32 = 0;
    if (c.WTSEnumerateSessionsW(null, 0, 1, &buffer, &count) == 0) {
        table.state = .unavailable;
        return;
    }
    defer if (buffer != null) c.WTSFreeMemory(buffer);
    if (count != 0 and buffer == null) {
        table.state = .unavailable;
        return;
    }
    table.state = .available;
    if (buffer == null) return;
    for (buffer[0..count]) |*entry| {
        if (entry.SessionId == 0) continue;
        const status: model.State = switch (entry.State) {
            c.WTSActive => .active,
            c.WTSConnected => .connected,
            c.WTSConnectQuery => .connecting,
            c.WTSShadow => .shadow,
            c.WTSDisconnected => .disconnected,
            c.WTSIdle => .idle,
            c.WTSListen, c.WTSReset, c.WTSDown, c.WTSInit => continue,
            else => .unknown,
        };
        const row = table.append(entry.SessionId, status) orelse break;
        if (entry.pWinStationName != null) {
            // The API specifies a terminated station name, with backing memory held
            // by the enumeration result until all of these fixed-size copies finish.
            const ptr: [*:0]const u16 = @ptrCast(entry.pWinStationName);
            row.station.set(@import("std").mem.span(ptr));
        }
        queryText(row.id, c.WTSUserName, &row.user);
        if (row.user.get().len != 0) queryText(row.id, c.WTSDomainName, &row.domain);
    }
    table.sort();
}

fn queryText(id: u32, what: c.WTS_INFO_CLASS, dst: anytype) void {
    var text: [*c]u16 = null;
    var bytes: u32 = 0;
    if (c.WTSQuerySessionInformationW(null, id, what, &text, &bytes) == 0 or text == null) return;
    defer c.WTSFreeMemory(text);
    dst.set(text[0 .. bytes / @sizeOf(u16)]);
}
