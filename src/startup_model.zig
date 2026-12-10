const std = @import("std");
const Text = @import("session_model.zig").Text;

pub const Source = enum {
    current_user_run,
    machine_run,
    machine_run_32,
    current_user_folder,
    shared_folder,
    current_user_once,
    machine_once,
    machine_once_32,

    pub fn isOneTime(self: Source) bool {
        return switch (self) {
            .current_user_once, .machine_once, .machine_once_32 => true,
            else => false,
        };
    }
};

pub const source_count = @typeInfo(Source).@"enum".field_names.len;
pub const Row = struct {
    source: Source,
    name: Text(160) = .{},
    target: Text(320) = .{},
};

pub const Table = struct {
    pub const limit = 128;
    rows: [limit]Row = undefined,
    count: usize = 0,
    queried: usize = 0,
    unavailable: usize = 0,
    truncated: bool = false,

    pub fn append(self: *Table, src: Source, name: []const u16, target: []const u16) bool {
        if (self.count == self.rows.len) {
            self.truncated = true;
            return false;
        }
        const row = &self.rows[self.count];
        row.* = .{ .source = src };
        row.name.set(name);
        row.target.set(target);
        self.count += 1;
        return true;
    }

    pub fn items(self: *const Table) []const Row {
        return self.rows[0..self.count];
    }

    pub fn sort(self: *Table) void {
        std.sort.pdq(Row, self.rows[0..self.count], {}, struct {
            fn less(_: void, a: Row, b: Row) bool {
                if (a.source != b.source) return @backingInt(a.source) < @backingInt(b.source);
                return order(a.name.get(), b.name.get());
            }
        }.less);
    }

    fn order(a: []const u16, b: []const u16) bool {
        return std.mem.order(u16, a, b) == .lt;
    }
};

pub fn visibleFile(name: []const u16, attrs: u32) bool {
    const excluded = 0x2 | 0x4 | 0x10; // Hidden, system, directory.
    if (attrs & excluded != 0 or name.len == 0) return false;
    const ini = std.unicode.utf8ToUtf16LeStringLiteral("desktop.ini");
    if (name.len == ini.len) {
        for (name, ini) |a, b| {
            if (a > 127 or std.ascii.toLower(@intCast(a)) != b) return true;
        }
        return false;
    }
    return true;
}

test "startup preserves entries with the same name from different sources" {
    const w = std.unicode.utf8ToUtf16LeStringLiteral;
    var table: Table = .{};
    try std.testing.expect(table.append(.shared_folder, w("Agent"), w("Agent.lnk")));
    try std.testing.expect(table.append(.current_user_run, w("Agent"), w("other agent.exe")));
    table.sort();
    try std.testing.expectEqual(Source.current_user_run, table.items()[0].source);
    try std.testing.expectEqual(Source.shared_folder, table.items()[1].source);
    try std.testing.expectEqualSlices(u16, w("other agent.exe"), table.items()[0].target.get());
}

test "startup folder filters directories, hidden files and desktop metadata" {
    const w = std.unicode.utf8ToUtf16LeStringLiteral;
    try std.testing.expect(visibleFile(w("App.lnk"), 0x20));
    try std.testing.expect(!visibleFile(w("Desktop.INI"), 0x20));
    try std.testing.expect(!visibleFile(w("App.lnk"), 0x2));
    try std.testing.expect(!visibleFile(w("App.lnk"), 0x4));
    try std.testing.expect(!visibleFile(w("App.lnk"), 0x10));
}

test "one-time startup entries stay distinct from persistent entries, even with same name" {
    const w = std.unicode.utf8ToUtf16LeStringLiteral;
    var table: Table = .{};
    try std.testing.expect(table.append(.current_user_once, w("Updater"), w("update-once.exe")));
    try std.testing.expect(table.append(.current_user_run, w("Updater"), w("update-always.exe")));
    table.sort();
    try std.testing.expect(!table.items()[0].source.isOneTime());
    try std.testing.expect(table.items()[1].source.isOneTime());
    try std.testing.expectEqualSlices(u16, w("update-once.exe"), table.items()[1].target.get());
}
