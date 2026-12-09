const std = @import("std");

pub fn smokeMode(allocator: std.mem.Allocator, command: []const u16) !bool {
    // Zig's native wWinMain entry receives the full Windows command line.
    var args = try std.process.Args.Iterator.Windows.init(allocator, command);
    defer args.deinit();
    if (!args.skip()) return false;
    const flag = args.next() orelse return false;
    return std.mem.eql(u8, flag, "--smoke") and !args.skip();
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
