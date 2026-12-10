const std = @import("std");

/// Owned by the UI thread. After start, its payload belongs to the worker
/// until completion is consumed (or deinit joins it).
/// Optional payload cleanup is a public deinit declaration.
pub fn Job(comptime Payload: type, comptime Notify: type) type {
    return struct {
        const Self = @This();
        const Flag = std.atomic.Value(bool);

        owner: Notify.Owner,
        payload: Payload,
        thread: ?std.Thread = null,
        completed: Flag = .init(false),
        canceled: Flag = .init(false),

        pub fn start(self: *Self) !void {
            if (self.thread != null) return error.AlreadyRunning;
            self.completed.store(false, .monotonic);
            self.thread = try std.Thread.spawn(.{}, execute, .{self});
        }

        pub fn cancel(self: *Self) void {
            self.canceled.store(true, .release);
        }

        pub fn isCanceled(self: *const Self) bool {
            return self.canceled.load(.acquire);
        }

        pub fn takeCompletion(self: *Self) bool {
            if (!self.completed.swap(false, .acquire)) return false;
            self.join();
            return true;
        }

        pub fn deinit(self: *Self) void {
            self.cancel();
            self.join();
            if (@hasDecl(Payload, "deinit")) self.payload.deinit();
        }

        fn execute(self: *Self) void {
            self.payload.run(&self.canceled);
            self.completed.store(true, .release);
            Notify.ready(self.owner);
        }

        fn join(self: *Self) void {
            const thread = self.thread orelse return;
            self.thread = null;
            thread.join();
        }
    };
}

const TestNotice = struct {
    pub const Owner = *usize;
    pub fn ready(counter: Owner) void {
        counter.* += 1;
    }
};

const TestPayload = struct {
    reads: usize = 0,
    dropped: bool = false,
    pub fn run(self: *TestPayload, canceled: *const std.atomic.Value(bool)) void {
        if (!canceled.load(.acquire)) self.reads += 1;
    }
    pub fn deinit(self: *TestPayload) void {
        self.dropped = true;
    }
};

test "owned job consumes completion once, denies overlap and allows sequential phases" {
    var notices: usize = 0;
    var job: Job(TestPayload, TestNotice) = .{ .owner = &notices, .payload = .{} };
    defer job.deinit();
    try std.testing.expect(!job.takeCompletion());
    try job.start();
    try std.testing.expectError(error.AlreadyRunning, job.start());
    job.join();
    try std.testing.expect(job.takeCompletion());
    try std.testing.expect(!job.takeCompletion());
    try job.start();
    job.join();
    try std.testing.expect(job.takeCompletion());
    try std.testing.expectEqual(@as(usize, 2), notices);
    try std.testing.expectEqual(@as(usize, 2), job.payload.reads);
}

test "owned job propagates cancellation and disposes payload after joining" {
    var notices: usize = 0;
    var job: Job(TestPayload, TestNotice) = .{ .owner = &notices, .payload = .{} };
    job.cancel();
    try job.start();
    job.deinit();
    try std.testing.expect(job.payload.dropped and job.isCanceled());
    try std.testing.expectEqual(@as(usize, 0), job.payload.reads);
    try std.testing.expectEqual(@as(usize, 1), notices);
}
