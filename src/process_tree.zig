const std = @import("std");

pub const Node = struct { pid: u32, parent: u32, born: u64 };
pub const Placement = struct { index: u16, depth: u16 };
const none = std.math.maxInt(u16);

pub fn matchesParent(child: Node, ancestor: Node) bool {
    // An older creation time isn't proof of security ownership, but a newer
    // process cannot be the parent recorded when the child was created.
    return child.parent == ancestor.pid and child.pid != ancestor.pid and
        ancestor.pid != 0 and ancestor.born != 0 and child.born > ancestor.born;
}

pub fn Tree(comptime capacity: usize) type {
    if (capacity >= none) @compileError("process indices must fit in u16");
    return struct {
        parent: [capacity]u16 = undefined,
        first: [capacity]u16 = undefined,
        next: [capacity]u16 = undefined,
        order: [capacity]Placement = undefined,
        used: usize = 0,

        const Self = @This();

        // Nodes must be sorted by PID as the process sampler already guarantees.
        pub fn build(self: *Self, nodes: []const Node) []const Placement {
            std.debug.assert(nodes.len <= capacity);
            @memset(self.parent[0..nodes.len], none);
            @memset(self.first[0..nodes.len], none);
            @memset(self.next[0..nodes.len], none);
            var r = nodes.len;
            while (r > 0) {
                r -= 1;
                const child = nodes[r];
                const found = std.sort.binarySearch(Node, nodes, child.parent, find) orelse continue;
                const ancestor = nodes[found];
                // If the stored parent PID has been recycled, its current holder
                // cannot have been alive before the sampled child was created.
                if (!matchesParent(child, ancestor)) continue;
                self.parent[r] = @intCast(found);
                self.next[r] = self.first[found];
                self.first[found] = @intCast(r);
            }
            var used: usize = 0;
            for (0..nodes.len) |root| {
                if (self.parent[root] != none) continue;
                var current: u16 = @intCast(root);
                var depth: u16 = 0;
                while (true) {
                    self.order[used] = .{ .index = current, .depth = depth };
                    used += 1;
                    if (self.first[current] != none) {
                        current = self.first[current];
                        depth += 1;
                        continue;
                    }
                    while (current != root and self.next[current] == none) {
                        current = self.parent[current];
                        depth -= 1;
                    }
                    if (current == root) break;
                    current = self.next[current];
                }
            }
            self.used = used;
            return self.layout();
        }

        pub fn layout(self: *const Self) []const Placement {
            return self.order[0..self.used];
        }

        pub fn keepAncestors(self: *const Self, include: []bool) void {
            // The stored preorder puts a parent before all its descendants.
            var n = include.len;
            while (n > 0) {
                n -= 1;
                const i = self.order[n].index;
                const p = self.parent[i];
                if (include[i] and p != none) include[p] = true;
            }
        }
    };
}

fn find(pid: u32, row: Node) std.math.Order {
    return std.math.order(pid, row.pid);
}

test "process tree preserves siblings and excludes recycled or inaccessible parents" {
    const rows = [_]Node{
        .{ .pid = 1, .parent = 2, .born = 3 },
        .{ .pid = 2, .parent = 0, .born = 11 }, // reused PID: cannot own row 0
        .{ .pid = 4, .parent = 2, .born = 12 },
        .{ .pid = 5, .parent = 2, .born = 13 },
        .{ .pid = 6, .parent = 4, .born = 14 },
        .{ .pid = 7, .parent = 6, .born = 0 },
    };
    var tree: Tree(6) = .{};
    try std.testing.expectEqualSlices(Placement, &.{
        .{ .index = 0, .depth = 0 }, .{ .index = 1, .depth = 0 }, .{ .index = 2, .depth = 1 },
        .{ .index = 4, .depth = 2 }, .{ .index = 3, .depth = 1 }, .{ .index = 5, .depth = 0 },
    }, tree.build(&rows));
    var include = [_]bool{ false, false, false, false, true, false };
    tree.keepAncestors(&include);
    try std.testing.expectEqualSlices(bool, &.{ false, true, true, false, true, false }, &include);
}

test "deep process tree walks iteratively across multiple roots" {
    var nodes: [257]Node = undefined;
    for (nodes[0..256], 1..) |*node, i| node.* = .{ .pid = @intCast(i), .parent = @intCast(i - 1), .born = i };
    nodes[256] = .{ .pid = 311, .parent = 0, .born = 300 };
    var tree: Tree(257) = .{};
    const built = tree.build(&nodes);
    try std.testing.expectEqual(@as(usize, 257), built.len);
    try std.testing.expectEqual(@as(u16, 255), built[255].depth);
    try std.testing.expectEqual(@as(u16, 0), built[256].depth);
}

test "a parent jump needs the sampled PID and distinct earlier creation" {
    const child = Node{ .pid = 21, .parent = 20, .born = 9 };
    try std.testing.expect(matchesParent(child, .{ .pid = 20, .parent = 1, .born = 8 }));
    try std.testing.expect(!matchesParent(child, .{ .pid = 20, .parent = 1, .born = 9 }));
    try std.testing.expect(!matchesParent(child, .{ .pid = 20, .parent = 1, .born = 10 }));
    try std.testing.expect(!matchesParent(child, .{ .pid = 20, .parent = 1, .born = 0 }));
    try std.testing.expect(!matchesParent(child, .{ .pid = 22, .parent = 1, .born = 8 }));
}

test "rebuilt topology replaces the placement of a reused parent" {
    var t: Tree(2) = .{};
    var nodes = [_]Node{
        .{ .pid = 21, .parent = 0, .born = 4 },
        .{ .pid = 22, .parent = 21, .born = 6 },
    };
    const first = t.build(&nodes);
    try std.testing.expectEqual(@as(u16, 1), first[1].depth);
    try std.testing.expectEqual(first.ptr, t.layout().ptr);
    nodes[0].born = 8;
    _ = t.build(&nodes);
    try std.testing.expectEqual(@as(u16, 0), t.layout()[1].depth);
}
