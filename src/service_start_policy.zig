const std = @import("std");
const Identity = @import("model.zig").Identity;

pub const Action = enum { start, stop, restart };

pub const Config = struct {
    manual: bool,
    own_process: bool,
    stopped: bool,
    no_dependencies: bool,
    host: ?Identity = null,
    stop_accepted: bool = false,
    no_active_dependents: bool = false,
    command: []const u16,
    account: []const u16,

    pub fn isEligible(self: Config, action: Action) bool {
        if (!self.manual or !self.own_process or !self.no_dependencies or
            self.command.len == 0 or self.command.len >= 1024 or self.account.len == 0 or self.account.len >= 256) return false;
        return switch (action) {
            .start => self.stopped,
            .stop, .restart => !self.stopped and self.stop_accepted and self.no_active_dependents and
                if (self.host) |id| id.pid != 0 and id.born != 0 else false,
        };
    }

    pub fn sameApproved(before: Config, now: Config, action: Action) bool {
        return before.isEligible(action) and now.isEligible(action) and
            (action == .start or before.host.?.same(now.host.?)) and before.sameConfiguration(now);
    }

    pub fn sameConfiguration(before: Config, now: Config) bool {
        return std.mem.eql(u16, before.command, now.command) and std.mem.eql(u16, before.account, now.account);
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
    try std.testing.expect(config.isEligible(.start));
    inline for (.{ "manual", "own_process", "stopped", "no_dependencies" }) |field| {
        var other = config;
        @field(other, field) = false;
        try std.testing.expect(!other.isEligible(.start) and !config.sameApproved(other, .start));
    }
    var other = config;
    other.account = w("LocalService");
    try std.testing.expect(!config.sameApproved(other, .start));
    other = config;
    other.command = w("C:\\Different.exe");
    try std.testing.expect(!config.sameApproved(other, .start));
    const oversized: [1024]u16 = @splat('x');
    other.command = &oversized;
    try std.testing.expect(!other.isEligible(.start));
    try std.testing.expect(config.sameApproved(config, .start));
}

test "stop refuses active dependents, changed host identity and services not accepting stop" {
    const w = std.unicode.utf8ToUtf16LeStringLiteral;
    const before: Config = .{
        .manual = true,
        .own_process = true,
        .stopped = false,
        .no_dependencies = true,
        .command = w("C:/fixture.exe"),
        .account = w("LocalService"),
        .host = .{ .pid = 31, .born = 400 },
        .stop_accepted = true,
        .no_active_dependents = true,
    };
    try std.testing.expect(!before.isEligible(.start) and before.isEligible(.stop) and before.sameApproved(before, .stop));
    try std.testing.expect(before.isEligible(.restart) and before.sameApproved(before, .restart));
    var now = before;
    now.host = .{ .pid = 31, .born = 401 };
    try std.testing.expect(!before.sameApproved(now, .stop));
    try std.testing.expect(!before.sameApproved(now, .restart));
    now = before;
    now.no_active_dependents = false;
    try std.testing.expect(!now.isEligible(.stop));
    now = before;
    now.stop_accepted = false;
    try std.testing.expect(!now.isEligible(.stop));
    now = before;
    now.host = null;
    try std.testing.expect(!now.isEligible(.stop));
}

test "restart checks the same configuration again after the process is stopped" {
    const w = std.unicode.utf8ToUtf16LeStringLiteral;
    const running: Config = .{ .manual = true, .own_process = true, .stopped = false, .no_dependencies = true, .host = .{ .pid = 4, .born = 8 }, .stop_accepted = true, .no_active_dependents = true, .command = w("C:/fixture.exe"), .account = w("LocalService") };
    var stopped = running;
    stopped.stopped = true;
    stopped.host = null;
    try std.testing.expect(running.isEligible(.restart) and stopped.isEligible(.start) and running.sameConfiguration(stopped));
    stopped.command = w("C:/different.exe");
    try std.testing.expect(!running.sameConfiguration(stopped));
}
