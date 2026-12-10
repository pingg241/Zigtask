const std = @import("std");

pub const Config = struct {
    manual: bool,
    own_process: bool,
    stopped: bool,
    no_dependencies: bool,
    command: []const u16,
    account: []const u16,

    pub fn isEligible(self: Config) bool {
        return self.manual and self.own_process and self.stopped and self.no_dependencies and
            self.command.len > 0 and self.command.len < 1024 and self.account.len > 0 and self.account.len < 256;
    }

    pub fn sameApproved(before: Config, now: Config) bool {
        return before.isEligible() and now.isEligible() and
            std.mem.eql(u16, before.command, now.command) and std.mem.eql(u16, before.account, now.account);
    }
};

test "manual own-process stopped and dependency-free service only" {
    const w = std.unicode.utf8ToUtf16LeStringLiteral;
    const config: Config = .{
        .manual = true,
        .own_process = true,
        .stopped = true,
        .no_dependencies = true,
        .command = w("C:\\Program Files\\Local Service\\app.exe"),
        .account = w("LocalSystem"),
    };
    try std.testing.expect(config.isEligible());
    inline for (.{ "manual", "own_process", "stopped", "no_dependencies" }) |field| {
        var other = config;
        @field(other, field) = false;
        try std.testing.expect(!other.isEligible() and !config.sameApproved(other));
    }
    var other = config;
    other.account = w("LocalService");
    try std.testing.expect(!config.sameApproved(other));
    other = config;
    other.command = w("C:\\Different.exe");
    try std.testing.expect(!config.sameApproved(other));
    const oversized: [1024]u16 = @splat('x');
    other.command = &oversized;
    try std.testing.expect(!other.isEligible());
    try std.testing.expect(config.sameApproved(config));
}
