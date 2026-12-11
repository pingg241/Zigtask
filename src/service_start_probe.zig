// CI-only: accept disposable fixture names, never existing product/service names.
const std = @import("std");
const services = @import("services.zig");

pub fn wWinMain(_: std.os.windows.HINSTANCE, _: ?std.os.windows.HINSTANCE, command: [*:0]u16, _: c_int) c_int {
    const allocator = std.heap.page_allocator;
    var args = std.process.Args.Iterator.Windows.init(allocator, std.mem.span(command)) catch return 1;
    defer args.deinit();
    if (!args.skip()) return 2;
    const key = args.next() orelse return 2;
    const prefix = "ZigtaskTest-";
    if (!std.mem.startsWith(u8, key, prefix) or key.len != prefix.len + 32) return 2;
    for (key[prefix.len..]) |ch| if (!std.ascii.isHex(ch)) return 2;
    const key_wide = std.unicode.utf8ToUtf16LeAllocZ(allocator, key) catch return 1;
    defer allocator.free(key_wide);
    const action = args.next() orelse return 2;
    const mode: services.ControlAction = if (std.mem.eql(u8, action, "start") or std.mem.eql(u8, action, "refuse"))
        .start
    else if (std.mem.eql(u8, action, "stop") or std.mem.eql(u8, action, "refuse-stop"))
        .stop
    else if (std.mem.eql(u8, action, "restart") or std.mem.eql(u8, action, "refuse-restart"))
        .restart
    else
        return 2;
    const should_apply = !std.mem.startsWith(u8, action, "refuse");
    if (args.skip()) return 2;
    var plan = services.ControlPlan.prepare(key_wide, mode) catch |err| return if (!should_apply and (err == error.InvalidService or err == error.NotEligible)) 0 else 3;
    defer plan.deinit();
    if (!should_apply) return 4;
    plan.run() catch return 5;
    return 0;
}
