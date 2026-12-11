const std = @import("std");
const rates = @import("rates.zig");
const win = @import("win.zig");
const c = win.c;
const sample = @import("sample.zig");
const Identity = @import("model.zig").Identity;

const Tracker = struct {
    prior: ?rates.Baseline = null,

    fn push(self: *Tracker, now: rates.Baseline) ?rates.Pair {
        const old = self.prior;
        self.prior = now;
        const last = old orelse return null;
        if (now.time_ms <= last.time_ms or now.time_ms - last.time_ms > 5_000) return null;
        return now.rates(last);
    }
};

const Monitor = struct {
    handle: c.HANDLE,
    tracker: Tracker = .{},
};

fn update(data: ?*anyopaque, out: [*c]u16, capacity: c.DWORD) callconv(.c) c_int {
    if (data == null or out == null or capacity < 2) return 0;
    const state: *Monitor = @ptrCast(@alignCast(data.?));
    const output = out[0..capacity];
    const wait = c.WaitForSingleObject(state.handle, 0);
    if (wait != c.WAIT_TIMEOUT) {
        set(output, if (wait == c.WAIT_OBJECT_0) win.wide("This process has exited.") else win.wide("Process status unavailable."));
        return 0;
    }
    var io: c.IO_COUNTERS = undefined;
    if (c.GetProcessIoCounters(state.handle, &io) == 0) {
        set(output, win.wide("Process I/O counters are unavailable to this account."));
        return 0;
    }
    const rate = state.tracker.push(.{
        .time_ms = c.GetTickCount64(),
        .first = io.ReadTransferCount,
        .second = io.WriteTransferCount,
    });
    var read: [32]u8 = undefined;
    var written: [32]u8 = undefined;
    if (rate) |v| {
        const formatted = win.decimal(
            "Read: {s}   Write: {s}\r\n\r\nIncludes file, network and device I/O; not physical disk throughput.",
            .{ rates.format(v.first, &read), rates.format(v.second, &written) },
            output,
        );
        if (formatted.ptr != output.ptr) set(output, formatted);
    } else set(output, win.wide("Waiting for the next process sample..."));
    return 1;
}

fn set(out: []u16, text: []const u16) void {
    const n = @min(out.len - 1, text.len);
    @memcpy(out[0..n], text[0..n]);
    out[n] = 0;
}

pub fn show(owner: c.HWND, id: Identity) bool {
    const handle = sample.openLive(id) orelse return false;
    defer _ = c.CloseHandle(handle);
    var monitor: Monitor = .{ .handle = handle };
    var title_buf: [48]u16 = undefined;
    const title = win.decimal("Process I/O (PID {d})", .{id.pid}, &title_buf);
    return c.zt_show_live_text(owner, title.ptr, &monitor, update) != 0;
}

pub fn writeOwnedFixture() bool {
    var temp: [c.MAX_PATH]u16 = undefined;
    var path: [c.MAX_PATH]u16 = undefined;
    const location = c.GetTempPathW(temp.len, &temp);
    if (location == 0 or location >= temp.len or c.GetTempFileNameW(&temp, win.wide("zio"), 0, &path) == 0) return false;
    defer _ = c.DeleteFileW(&path);
    const file = c.CreateFileW(&path, c.GENERIC_WRITE, 0, null, c.OPEN_EXISTING, c.FILE_ATTRIBUTE_TEMPORARY, null);
    if (file == c.INVALID_HANDLE_VALUE) return false;
    defer _ = c.CloseHandle(file);
    const data: [4096]u8 = @splat(0x55);
    var count: c.DWORD = 0;
    return c.WriteFile(file, &data, data.len, &count, null) != 0 and count == data.len;
}

pub fn smoke(owner: c.HWND, id: Identity) bool {
    const handle = sample.openLive(id) orelse return false;
    defer _ = c.CloseHandle(handle);
    var monitor: Monitor = .{ .handle = handle };
    if (c.zt_test_live_text(owner, &monitor, update) == 0) return false;
    const before = monitor.tracker.prior orelse return false;
    if (!writeOwnedFixture()) return false;
    c.Sleep(25);
    var out: [192]u16 = undefined;
    if (update(&monitor, &out, out.len) == 0) return false;
    const after = monitor.tracker.prior orelse return false;
    if ((after.rates(before).second orelse 0) == 0 or after.second -| before.second < 4096) return false;
    const wrong = Identity{ .pid = id.pid, .born = id.born +% 1 };
    if (sample.openLive(wrong)) |unexpected| {
        _ = c.CloseHandle(unexpected);
        return false;
    }
    return true;
}

test "process I/O rate reprimes after a long pause and distinguishes quiet from reset" {
    var t: Tracker = .{};
    try std.testing.expect(t.push(.{ .time_ms = 1000, .first = 12, .second = 8 }) == null);
    try std.testing.expectEqual(rates.Pair{ .first = 800, .second = 0 }, t.push(.{ .time_ms = 2000, .first = 812, .second = 8 }).?);
    try std.testing.expect(t.push(.{ .time_ms = 20_000, .first = 850, .second = 1000 }) == null);
    try std.testing.expectEqual(rates.Pair{ .second = 0 }, t.push(.{ .time_ms = 21_000, .first = 20, .second = 1000 }).?);
}
