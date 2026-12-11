const std = @import("std");
const process = @import("model.zig");

pub const Facts = struct {
    enabled: bool,
    expected: process.Identity,
    verified: process.Identity,
    own_pid: u32,
    target_session: ?u32,
    own_session: ?u32,
    same_owner: ?bool,
    critical: ?bool,
    protected: ?bool,
};

pub const Rejection = enum { disabled, system_or_self, stale, other_session, wrong_owner, unsafe_target };

pub fn rejection(facts: Facts) ?Rejection {
    if (!facts.enabled) return .disabled;
    if (facts.expected.pid <= 4 or facts.expected.pid == facts.own_pid) return .system_or_self;
    if (!facts.expected.same(facts.verified)) return .stale;
    const own = facts.own_session orelse return .other_session;
    if (own == 0 or facts.target_session == null or facts.target_session.? != own) return .other_session;
    if (facts.same_owner != true) return .wrong_owner;
    if (facts.critical != false or facts.protected != false) return .unsafe_target;
    return null;
}

fn allowedFacts() Facts {
    return .{
        .enabled = true,
        .expected = .{ .pid = 654, .born = 419 },
        .verified = .{ .pid = 654, .born = 419 },
        .own_pid = 655,
        .target_session = 2,
        .own_session = 2,
        .same_owner = true,
        .critical = false,
        .protected = false,
    };
}

test "end task denies disabled, self, stale and cross-session requests" {
    try std.testing.expectEqual(null, rejection(allowedFacts()));
    var f = allowedFacts();
    f.enabled = false;
    try std.testing.expectEqual(Rejection.disabled, rejection(f).?);
    f = allowedFacts();
    f.own_pid = f.expected.pid;
    try std.testing.expectEqual(Rejection.system_or_self, rejection(f).?);
    f = allowedFacts();
    f.verified.born += 1;
    try std.testing.expectEqual(Rejection.stale, rejection(f).?);
    f = allowedFacts();
    f.target_session = 0;
    try std.testing.expectEqual(Rejection.other_session, rejection(f).?);
}

test "end task fails closed for unknown or unsafe targets" {
    var f = allowedFacts();
    f.same_owner = null;
    try std.testing.expectEqual(Rejection.wrong_owner, rejection(f).?);
    f = allowedFacts();
    f.critical = null;
    try std.testing.expectEqual(Rejection.unsafe_target, rejection(f).?);
    f = allowedFacts();
    f.protected = true;
    try std.testing.expectEqual(Rejection.unsafe_target, rejection(f).?);
}

pub fn validAffinity(requested: usize, active: usize, groups: u16) bool {
    return groups == 1 and requested != 0 and requested & ~active == 0;
}

test "affinity rejects empty, inactive, and multi-group masks" {
    try std.testing.expect(validAffinity(0b100, 0b101, 1));
    try std.testing.expect(validAffinity(0b101, 0b101, 1));
    try std.testing.expect(!validAffinity(0, 0b101, 1));
    try std.testing.expect(!validAffinity(0b010, 0b101, 1));
    try std.testing.expect(!validAffinity(0b001, 0b101, 2));
    try std.testing.expect(!validAffinity(0b001, 0b101, 0));
}
