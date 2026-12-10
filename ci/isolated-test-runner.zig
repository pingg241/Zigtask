// Compiled once per module, invoked in a fresh process per explicit named test.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;

pub const std_options: std.Options = .{ .logFn = testLog };
var logged_errors: std.atomic.Value(usize) = .init(0);

fn testLog(comptime level: std.log.Level, comptime scope: @EnumLiteral(), comptime format: []const u8, args: anytype) void {
    if (level == .err) _ = logged_errors.fetchAdd(1, .monotonic);
    if (@backingInt(level) <= @backingInt(testing.log_level)) std.log.defaultLog(level, scope, format, args);
}

extern "kernel32" fn SetErrorMode(mode: u32) callconv(.winapi) u32;

pub fn main(init: std.process.Init.Minimal) void {
    // This affects only the disposable test process. A failing case must not
    // leave an interactive Windows crash dialog blocking the next case.
    if (builtin.os.tag == .windows) _ = SetErrorMode(0x0002);
    var argument_storage: [8192]u8 = undefined;
    var buffer: std.heap.FixedBufferAllocator = .init(&argument_storage);
    const args = init.args.toSlice(buffer.allocator()) catch {
        std.debug.print("Could not read the test argument.\n", .{});
        std.process.exit(2);
    };
    if (args.len < 2 or args.len > 3) {
        std.debug.print("Specify exactly one complete test name and an optional seed.\n", .{});
        std.process.exit(2);
    }
    if (args.len == 3) {
        const prefix = "--seed=";
        if (!std.mem.startsWith(u8, args[2], prefix)) std.process.exit(2);
        testing.random_seed = std.fmt.parseUnsigned(u32, args[2][prefix.len..], 0) catch std.process.exit(2);
    }
    const name = args[1];
    var chosen: ?usize = null;
    for (builtin.test_functions, 0..) |case, index| {
        const split = std.mem.lastIndexOf(u8, case.name, ".test.") orelse continue;
        if (!std.mem.eql(u8, case.name[split + ".test.".len ..], name)) continue;
        if (chosen != null) {
            std.debug.print("Ambiguous test name: {s}\n", .{name});
            std.process.exit(2);
        }
        chosen = index;
    }
    const index = chosen orelse {
        std.debug.print("No such test: {s}\n", .{name});
        std.process.exit(2);
    };
    testing.environ = init.environ;
    testing.log_level = .warn;
    testing.allocator_instance = .init(std.heap.page_allocator, .{
        .canary = 0xc3a701ba,
        .check_write_after_free = true,
    });
    testing.io_instance = .init(testing.allocator, .{
        .argv0 = .init(init.args),
        .environ = init.environ,
    });
    const test_case = builtin.test_functions[index];
    var failed = false;
    if (test_case.func()) |_| {
        std.debug.print("{s} ... OK\n", .{test_case.name});
    } else |err| switch (err) {
        error.SkipZigTest => std.debug.print("{s} ... SKIP\n", .{test_case.name}),
        else => {
            failed = true;
            std.debug.print("{s} ... FAIL ({t})\n", .{ test_case.name, err });
            if (@errorReturnTrace()) |trace| std.debug.dumpErrorReturnTrace(trace);
        },
    }
    testing.io_instance.deinit();
    const leaks = testing.allocator_instance.deinit();
    if (leaks != 0) std.debug.print("Leaked allocations: {d}\n", .{leaks});
    const errors_logged = logged_errors.load(.acquire);
    if (errors_logged != 0) std.debug.print("Logged errors: {d}\n", .{errors_logged});
    if (failed or leaks != 0 or errors_logged != 0) std.process.exit(1);
}
