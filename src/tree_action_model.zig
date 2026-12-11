const std = @import("std");
const Identity = @import("model.zig").Identity;
const Node = @import("process_tree.zig").Node;

pub const limit = 32;
pub const Error = error{ Incomplete, MissingRoot, AmbiguousChild, LimitExceeded, UnsafeTarget };

/// A bounded set of exactly sampled identities. The caller must still pin and
/// authorize every live process handle; PID ancestry is not an access check.
pub const Plan = struct {
    entries: [limit]Identity = undefined,
    count: usize = 0,

    pub fn leafFirst(self: *const Plan, index: usize) Identity {
        return self.entries[self.count - 1 - index];
    }

    pub fn same(self: *const Plan, other: *const Plan) bool {
        if (self.count != other.count) return false;
        for (self.entries[0..self.count], other.entries[0..other.count]) |a, b| {
            if (!a.same(b)) return false;
        }
        return true;
    }

    fn append(self: *Plan, id: Identity, self_pid: u32) Error!void {
        if (id.pid <= 4 or id.pid == self_pid) return error.UnsafeTarget;
        if (self.count == self.entries.len) return error.LimitExceeded;
        self.entries[self.count] = id;
        self.count += 1;
    }
};

fn pidOrder(key: u32, node: Node) std.math.Order {
    return std.math.order(key, node.pid);
}

/// `nodes` is the complete, PID-sorted sampler view, not filtered table rows.
/// Old parent PIDs proven reused are unrelated. Unknown or same-timestamp
/// children are not silently omitted from an operation that was asked to end a tree.
pub fn prepare(nodes: []const Node, truncated: bool, expected: Identity, self_pid: u32) Error!Plan {
    return prepareReading(nodes, truncated, expected, self_pid, {}, knownBirth);
}

fn knownBirth(_: void, node: Node) u64 {
    return node.born;
}

pub fn prepareReading(
    nodes: []const Node,
    truncated: bool,
    expected: Identity,
    self_pid: u32,
    context: anytype,
    comptime readBirth: fn (@TypeOf(context), Node) u64,
) Error!Plan {
    if (truncated) return error.Incomplete;
    if (expected.pid <= 4 or expected.pid == self_pid) return error.UnsafeTarget;
    const found = std.sort.binarySearch(Node, nodes, expected.pid, pidOrder) orelse return error.MissingRoot;
    if (!expected.same(.{ .pid = nodes[found].pid, .born = readBirth(context, nodes[found]) })) return error.MissingRoot;
    var plan: Plan = .{};
    try plan.append(expected, self_pid);
    var i: usize = 0;
    while (i < plan.count) : (i += 1) {
        const parent = plan.entries[i];
        for (nodes) |child| {
            if (child.parent != parent.pid or child.pid == parent.pid) continue;
            const born = readBirth(context, child);
            if (born == 0 or born == parent.born) return error.AmbiguousChild;
            if (born < parent.born) continue;
            try plan.append(.{ .pid = child.pid, .born = born }, self_pid);
        }
    }
    return plan;
}

test "leaf-first identities exclude reused old parent edges" {
    const nodes = [_]Node{
        .{ .pid = 10, .parent = 20, .born = 6 },
        .{ .pid = 20, .parent = 1, .born = 10 },
        .{ .pid = 30, .parent = 20, .born = 11 },
        .{ .pid = 40, .parent = 30, .born = 12 },
        .{ .pid = 50, .parent = 20, .born = 13 },
    };
    const root: Identity = .{ .pid = 20, .born = 10 };
    const plan = try prepare(&nodes, false, root, 99);
    try std.testing.expectEqual(@as(usize, 4), plan.count);
    try std.testing.expectEqual(@as(u32, 40), plan.leafFirst(0).pid);
    try std.testing.expectEqual(root, plan.leafFirst(3));
    try std.testing.expectError(error.UnsafeTarget, prepare(&nodes, false, root, 40));
    try std.testing.expectError(error.Incomplete, prepare(&nodes, true, root, 99));
    try std.testing.expectError(error.MissingRoot, prepare(&nodes, false, .{ .pid = 20, .born = 9 }, 99));
    try std.testing.expect(!plan.same(&(try prepare(nodes[0..4], false, root, 99))));
}

test "unknown, same creation time and excess descendants fail closed" {
    const root: Identity = .{ .pid = 100, .born = 10 };
    var nodes: [limit + 1]Node = undefined;
    nodes[0] = .{ .pid = root.pid, .parent = 1, .born = root.born };
    for (nodes[1..], 1..) |*n, i| n.* = .{ .pid = @intCast(root.pid + i), .parent = root.pid, .born = root.born + i };
    try std.testing.expectError(error.LimitExceeded, prepare(&nodes, false, root, 50));
    nodes[limit].born = 0;
    try std.testing.expectError(error.AmbiguousChild, prepare(&nodes, false, root, 50));
    nodes[limit].born = root.born;
    try std.testing.expectError(error.AmbiguousChild, prepare(&nodes, false, root, 50));
}

test "birth checks only open the root and potential descendants" {
    const rows = [_]Node{
        .{ .pid = 40, .parent = 1, .born = 0 },
        .{ .pid = 50, .parent = 1, .born = 3 },
        .{ .pid = 60, .parent = 50, .born = 4 },
        .{ .pid = 70, .parent = 40, .born = 0 },
    };
    const Recorder = struct {
        fn read(count: *usize, node: Node) u64 {
            count.* += 1;
            return node.born;
        }
    };
    var count: usize = 0;
    const result = try prepareReading(&rows, false, .{ .pid = 50, .born = 3 }, 999, &count, Recorder.read);
    try std.testing.expectEqual(@as(usize, 2), result.count);
    try std.testing.expectEqual(@as(usize, 2), count);
}
