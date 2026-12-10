const std = @import("std");
const file_model = @import("file_usage_model.zig");

pub fn canLaunch(path: []const u16) bool {
    if (!file_model.localAbsolutePath(path) or path.len < 8) return false;
    const suffix = path[path.len - 4 ..];
    if (suffix[0] != '.') return false;
    for (suffix[1..], "exe") |ch, expected| {
        if (ch > 127 or std.ascii.toLower(@intCast(ch)) != expected) return false;
    }
    return true;
}

pub const Args = union(enum) { user: []const u16, disposable_fixture };

/// The exact executable is passed separately to CreateProcessW. The app reads
/// the user's optional raw Windows argument tail; no shell expands it for us.
pub fn command(allocator: std.mem.Allocator, path: []const u16, args: Args) ![:0]u16 {
    if (!canLaunch(path)) return error.InvalidExecutablePath;
    const wide = std.unicode.utf8ToUtf16LeStringLiteral;
    const tail = switch (args) {
        .user => |str| blk: {
            if (str.len > 1023) return error.ArgumentsTooLong;
            for (str) |ch| if (ch < 0x20 and ch != '\t') return error.InvalidArguments;
            break :blk str;
        },
        .disposable_fixture => wide("--disposable-child"),
    };
    return std.mem.concatWithSentinel(allocator, u16, &.{ wide("\""), path, wide("\""), if (tail.len > 0) wide(" ") else wide(""), tail }, 0);
}

test "run task accepts only ordinary absolute EXE paths" {
    const w = std.unicode.utf8ToUtf16LeStringLiteral;
    try std.testing.expect(canLaunch(w("C:\\Program Files\\app.ExE")));
    try std.testing.expect(!canLaunch(w("C:\\foo.exe /c")));
    try std.testing.expect(!canLaunch(w("C:\\program.cmd")));
    try std.testing.expect(!canLaunch(w("\\\\host\\share\\thing.exe")));
    try std.testing.expect(!canLaunch(w("cmd.exe")));
}

test "run task quotes paths with spaces and only appends the test flag explicitly" {
    const w = std.unicode.utf8ToUtf16LeStringLiteral;
    const alloc = std.testing.allocator;
    const path = w("C:\\Program Files\\Zigtask.exe");
    const normal = try command(alloc, path, .{ .user = &.{} });
    defer alloc.free(normal);
    const test_mode = try command(alloc, path, .disposable_fixture);
    defer alloc.free(test_mode);
    try std.testing.expectEqualSlices(u16, w("\"C:\\Program Files\\Zigtask.exe\""), normal);
    try std.testing.expectEqualSlices(u16, w("\"C:\\Program Files\\Zigtask.exe\" --disposable-child"), test_mode);
}

test "optional argument tail remains data after the exactly quoted executable" {
    const w = std.unicode.utf8ToUtf16LeStringLiteral;
    const a = std.testing.allocator;
    const path = w("C:\\Program Files\\Example.exe");
    const tail = w("--title \"My file\" & %TEMP%");
    const full = try command(a, path, .{ .user = tail });
    defer a.free(full);
    try std.testing.expectEqualSlices(u16, w("\"C:\\Program Files\\Example.exe\" --title \"My file\" & %TEMP%"), full);
    try std.testing.expectError(error.InvalidArguments, command(a, path, .{ .user = &.{ 'a', 0, 'b' } }));
    try std.testing.expectError(error.InvalidArguments, command(a, path, .{ .user = &.{ 'a', '\n', 'b' } }));
}
