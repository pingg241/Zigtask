// Intentional failures used to verify the runner; never ship with the app.
const std = @import("std");

test "fixture assertion returns a failure" {
    try std.testing.expect(false);
}

test "fixture panic aborts only this worker process" {
    @panic("intentional test-fixture panic");
}

test "fixture leak keeps the standard failure contract" {
    _ = try std.testing.allocator.alloc(u8, 32);
}

test "fixture still runs independently after earlier failures" {
    try std.testing.expectEqual(@as(u32, 1234), std.testing.random_seed);
}
