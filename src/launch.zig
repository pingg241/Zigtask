const std = @import("std");

pub const Mode = enum { normal, smoke, disposable_child, disposable_tree_fixture, disposable_history_window, allow_end_task, allow_end_tree, allow_priority, allow_eco, allow_affinity, allow_service_start, allow_service_stop, allow_service_restart, argument_probe };

pub fn mode(allocator: std.mem.Allocator, command: []const u16) !Mode {
    // Zig's native wWinMain entry receives the full Windows command line.
    var args = try std.process.Args.Iterator.Windows.init(allocator, command);
    defer args.deinit();
    if (!args.skip()) return .normal;
    const flag = args.next() orelse return .normal;
    // Iterator memory is only useful until the iterator advances.
    const selected: Mode = inline for (.{
        .{ "--smoke", Mode.smoke },
        .{ "--disposable-child", Mode.disposable_child },
        .{ "--disposable-tree-fixture", Mode.disposable_tree_fixture },
        .{ "--disposable-history-window", Mode.disposable_history_window },
        .{ "--allow-end-task", Mode.allow_end_task },
        .{ "--allow-end-tree", Mode.allow_end_tree },
        .{ "--allow-priority", Mode.allow_priority },
        .{ "--allow-eco-qos", Mode.allow_eco },
        .{ "--allow-affinity", Mode.allow_affinity },
        .{ "--allow-service-start", Mode.allow_service_start },
        .{ "--allow-service-stop", Mode.allow_service_stop },
        .{ "--allow-service-restart", Mode.allow_service_restart },
        .{ "--argument-probe", Mode.argument_probe },
    }) |pair| {
        if (std.mem.eql(u8, flag, pair[0])) break pair[1];
    } else .normal;
    return if (args.skip()) .normal else selected;
}

pub fn smokeMode(allocator: std.mem.Allocator, command: []const u16) !bool {
    return try mode(allocator, command) == .smoke;
}

test "smoke uses the argument after the quoted executable path" {
    const w = std.unicode.utf8ToUtf16LeStringLiteral;
    try std.testing.expect(try smokeMode(std.testing.allocator, w("\"C:\\Build Output\\Zigtask.exe\" --smoke")));
}

test "normal or unrelated invocations do not enter smoke mode" {
    const w = std.unicode.utf8ToUtf16LeStringLiteral;
    try std.testing.expect(!try smokeMode(std.testing.allocator, w("")));
    try std.testing.expect(!try smokeMode(std.testing.allocator, w("--smoke")));
    try std.testing.expect(!try smokeMode(std.testing.allocator, w("Zigtask.exe")));
    try std.testing.expect(!try smokeMode(std.testing.allocator, w("Zigtask.exe --smoke extra")));
}

test "end task mode is explicit and cannot be combined with smoke" {
    const w = std.unicode.utf8ToUtf16LeStringLiteral;
    try std.testing.expectEqual(Mode.allow_end_task, try mode(std.testing.allocator, w("Zigtask.exe --allow-end-task")));
    try std.testing.expectEqual(Mode.normal, try mode(std.testing.allocator, w("Zigtask.exe --allow-end-task --smoke")));
    try std.testing.expectEqual(Mode.normal, try mode(std.testing.allocator, w("Zigtask.exe")));
}

test "process tree ending is a separate exact opt-in" {
    const w = std.unicode.utf8ToUtf16LeStringLiteral;
    try std.testing.expectEqual(Mode.allow_end_tree, try mode(std.testing.allocator, w("Zigtask.exe --allow-end-tree")));
    try std.testing.expectEqual(Mode.normal, try mode(std.testing.allocator, w("Zigtask.exe --allow-end-tree --allow-end-task")));
}

test "priority mode needs its own explicit flag" {
    const w = std.unicode.utf8ToUtf16LeStringLiteral;
    try std.testing.expectEqual(Mode.allow_priority, try mode(std.testing.allocator, w("Zigtask.exe --allow-priority")));
    try std.testing.expectEqual(Mode.normal, try mode(std.testing.allocator, w("Zigtask.exe --allow-priority --smoke")));
}

test "EcoQoS is a distinct opt-in, not a side effect of priority or smoke" {
    const w = std.unicode.utf8ToUtf16LeStringLiteral;
    try std.testing.expectEqual(Mode.allow_eco, try mode(std.testing.allocator, w("Zigtask.exe --allow-eco-qos")));
    try std.testing.expectEqual(Mode.normal, try mode(std.testing.allocator, w("Zigtask.exe --allow-eco-qos --smoke")));
    try std.testing.expectEqual(Mode.allow_priority, try mode(std.testing.allocator, w("Zigtask.exe --allow-priority")));
}

test "the owned argument probe is a distinct single argument mode" {
    const w = std.unicode.utf8ToUtf16LeStringLiteral;
    try std.testing.expectEqual(Mode.argument_probe, try mode(std.testing.allocator, w("Zigtask.exe --argument-probe")));
    try std.testing.expectEqual(Mode.normal, try mode(std.testing.allocator, w("Zigtask.exe --argument-probe extra")));
}

test "process affinity is a distinct single-argument opt-in" {
    const w = std.unicode.utf8ToUtf16LeStringLiteral;
    try std.testing.expectEqual(Mode.allow_affinity, try mode(std.testing.allocator, w("Zigtask.exe --allow-affinity")));
    try std.testing.expectEqual(Mode.normal, try mode(std.testing.allocator, w("Zigtask.exe --allow-affinity --smoke")));
    try std.testing.expectEqual(Mode.normal, try mode(std.testing.allocator, w("Zigtask.exe")));
}

test "service controls require distinct exact flags alone" {
    const w = std.unicode.utf8ToUtf16LeStringLiteral;
    try std.testing.expectEqual(Mode.allow_service_start, try mode(std.testing.allocator, w("Zigtask.exe --allow-service-start")));
    try std.testing.expectEqual(Mode.normal, try mode(std.testing.allocator, w("Zigtask.exe --allow-service-start --allow-end-task")));
    try std.testing.expectEqual(Mode.allow_service_stop, try mode(std.testing.allocator, w("Zigtask.exe --allow-service-stop")));
    try std.testing.expectEqual(Mode.allow_service_restart, try mode(std.testing.allocator, w("Zigtask.exe --allow-service-restart")));
    try std.testing.expectEqual(Mode.normal, try mode(std.testing.allocator, w("Zigtask.exe --allow-service-start --allow-service-stop")));
    try std.testing.expectEqual(Mode.normal, try mode(std.testing.allocator, w("Zigtask.exe --allow-service-restart --allow-service-stop")));
}

test "owned history fixture uses its own exact flag" {
    const w = std.unicode.utf8ToUtf16LeStringLiteral;
    try std.testing.expectEqual(Mode.disposable_history_window, try mode(std.testing.allocator, w("Zigtask.exe --disposable-history-window")));
    try std.testing.expectEqual(Mode.normal, try mode(std.testing.allocator, w("Zigtask.exe --disposable-history-window --smoke")));
}
