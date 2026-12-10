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

// Only fixed internal modes may append arguments; the UI passes none and
// never asks a shell to parse a command line.
pub fn command(allocator: std.mem.Allocator, path: []const u16, internal_flag: bool) ![:0]u16 {
    if (!canLaunch(path)) return error.InvalidExecutablePath;
    const wide = std.unicode.utf8ToUtf16LeStringLiteral;
    return std.mem.concatWithSentinel(allocator, u16, &.{ wide("\""), path, if (internal_flag) wide("\" --disposable-child") else wide("\"") }, 0);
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
    const normal = try command(alloc, path, false);
    defer alloc.free(normal);
    const test_mode = try command(alloc, path, true);
    defer alloc.free(test_mode);
    try std.testing.expectEqualSlices(u16, w("\"C:\\Program Files\\Zigtask.exe\""), normal);
    try std.testing.expectEqualSlices(u16, w("\"C:\\Program Files\\Zigtask.exe\" --disposable-child"), test_mode);
}
