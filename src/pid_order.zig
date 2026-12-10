const std = @import("std");

// Keep the expensive comparison sort on compact keys. Move each full row at
// most once to its final position; the key buffer also tracks visited cycles.
pub fn sort(comptime Row: type, rows: []Row, scratch: []u64, comptime pid: fn (*const Row) u32) void {
    std.debug.assert(rows.len <= @as(usize, std.math.maxInt(u16)) + 1 and scratch.len >= rows.len);
    const order = scratch[0..rows.len];
    for (rows, order, 0..) |*row, *entry, index| {
        entry.* = (@as(u64, pid(row)) << 16) | index;
    }
    std.sort.pdq(u64, order, {}, std.sort.asc(u64));
    for (order, 0..) |entry, start| {
        var source: u16 = @truncate(entry);
        if (source == start) continue;
        const saved = rows[start];
        var dest = start;
        while (source != start) {
            rows[dest] = rows[source];
            order[dest] = dest;
            dest = source;
            source = @truncate(order[dest]);
        }
        rows[dest] = saved;
        order[dest] = dest;
    }
}

const Fixture = struct {
    id: u32,
    value: u32,

    fn key(row: *const Fixture) u32 {
        return row.id;
    }
};

test "compact PID sort preserves attached payloads through nontrivial cycles" {
    var rows = [_]Fixture{
        .{ .id = 10, .value = 1 }, .{ .id = 30, .value = 2 },
        .{ .id = 5, .value = 3 },  .{ .id = std.math.maxInt(u32), .value = 4 },
        .{ .id = 20, .value = 5 }, .{ .id = 0, .value = 6 },
    };
    var scratch: [rows.len]u64 = undefined;
    sort(Fixture, &rows, &scratch, Fixture.key);
    const values = [_]u32{ 6, 3, 1, 5, 2, 4 };
    for (rows, values) |row, value| try std.testing.expectEqual(value, row.value);
    for (rows[0 .. rows.len - 1], rows[1..]) |a, b| try std.testing.expect(a.id < b.id);
    sort(Fixture, &rows, &scratch, Fixture.key);
    for (rows, values) |row, value| try std.testing.expectEqual(value, row.value);
}

test "compact PID sort handles empty and duplicate keys with stable input ties" {
    var scratch: [4]u64 = undefined;
    var empty = [_]Fixture{};
    sort(Fixture, &empty, &scratch, Fixture.key);
    var rows = [_]Fixture{
        .{ .id = 12, .value = 8 }, .{ .id = 5, .value = 3 },
        .{ .id = 5, .value = 7 },  .{ .id = 12, .value = 2 },
    };
    sort(Fixture, &rows, &scratch, Fixture.key);
    for (rows, [_]u32{ 3, 7, 8, 2 }) |row, value| try std.testing.expectEqual(value, row.value);
}

test "compact PID sort agrees with a direct sort across deterministic permutations" {
    var rows: [97]Fixture = undefined;
    var expected: [rows.len]Fixture = undefined;
    var scratch: [rows.len]u64 = undefined;
    var prng = std.Random.DefaultPrng.init(0xe717);
    for (0..24) |_| {
        for (&rows, 0..) |*row, i| row.* = .{ .id = @intCast(17 * i), .value = @intCast(rows.len - i) };
        prng.random().shuffle(Fixture, &rows);
        expected = rows;
        std.sort.pdq(Fixture, &expected, {}, struct {
            fn less(_: void, a: Fixture, b: Fixture) bool {
                return a.id < b.id;
            }
        }.less);
        sort(Fixture, &rows, &scratch, Fixture.key);
        try std.testing.expectEqualSlices(Fixture, &expected, &rows);
    }
}
