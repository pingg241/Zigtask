const std = @import("std");
const Text = @import("session_model.zig").Text;
const Identity = @import("model.zig").Identity;

pub const Row = struct {
    id: Identity,
    name: Text(192) = .{},
    service: Text(64) = .{},
};

pub const Result = struct {
    pub const limit = 128;
    pub const State = enum { initial, invalid_path, missing, complete, limited, unavailable };
    state: State = .initial,
    count: usize = 0,
    rows: [limit]Row = undefined,

    pub fn add(self: *Result, id: Identity, name: []const u16, service: []const u16) void {
        if (self.count == self.rows.len) {
            self.state = .limited;
            return;
        }
        var r = &self.rows[self.count];
        r.* = .{ .id = id };
        r.name.set(name);
        r.service.set(service);
        self.count += 1;
    }

    pub fn items(self: *const Result) []const Row {
        return self.rows[0..self.count];
    }

    pub fn copy(self: *Result, from: *const Result) void {
        self.state = from.state;
        self.count = from.count;
        @memcpy(self.rows[0..self.count], from.items());
    }
};

pub fn localAbsolutePath(path: []const u16) bool {
    if (path.len <= 3 or path[0] > 127 or !std.ascii.isAlphabetic(@intCast(path[0])) or
        path[1] != ':' or path[2] != '\\' or path[path.len - 1] == '\\') return false;
    for (path[3..]) |ch| switch (ch) {
        0...31, ':', '*', '?', '/', '<', '>', '|', '"' => return false,
        else => {},
    };
    return true;
}

test "file usage only accepts ordinary absolute drive paths" {
    const w = std.unicode.utf8ToUtf16LeStringLiteral;
    try std.testing.expect(localAbsolutePath(w("C:\\folder\\annual budget.pdf")));
    try std.testing.expect(!localAbsolutePath(w("C:relative.txt")));
    try std.testing.expect(!localAbsolutePath(w("\\\\server\\share\\file.txt")));
    try std.testing.expect(!localAbsolutePath(w("C:\\folder\\*.pdf")));
    try std.testing.expect(!localAbsolutePath(w("C:\\folder\\file.txt:stream")));
    try std.testing.expect(!localAbsolutePath(w("C:\\folder\\")));
}
