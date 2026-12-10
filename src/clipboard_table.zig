const std = @import("std");

pub const Error = error{ Capacity, InvalidShape };

/// Render exactly one row under its displayed headings. Tab and line breaks
/// inside values cannot create extra cells or rows when pasted.
pub fn render(headings: []const []const u16, cells: []const []const u16, output: []u16) Error![]const u16 {
    if (headings.len == 0 or headings.len != cells.len) return error.InvalidShape;
    var writer: Writer = .{ .data = output };
    try writer.row(headings);
    try writer.push('\r');
    try writer.push('\n');
    try writer.row(cells);
    try writer.push('\r');
    try writer.push('\n');
    return output[0..writer.used];
}

const Writer = struct {
    data: []u16,
    used: usize = 0,

    fn push(self: *Writer, code: u16) Error!void {
        if (self.used == self.data.len) return error.Capacity;
        self.data[self.used] = code;
        self.used += 1;
    }

    fn row(self: *Writer, cells: []const []const u16) Error!void {
        for (cells, 0..) |text, i| {
            if (i != 0) try self.push('\t');
            try self.cell(text);
        }
    }

    fn cell(self: *Writer, text: []const u16) Error!void {
        // Neutralize a formula prefix even after leading space, ignored
        // ASCII controls, a BOM or non-breaking spaces.
        for (text) |code| switch (code) {
            0...32, 0x00a0, 0x1680, 0x2000...0x200a, 0x202f, 0x205f, 0x3000, 0xfeff => continue,
            '=', '+', '-', '@' => {
                try self.push('\'');
                break;
            },
            else => break,
        };
        for (text) |code| try self.push(switch (code) {
            0...31 => ' ',
            '"' => 0x201d, // Avoid quote-delimited cells in spreadsheet paste.
            else => code,
        });
    }
};

test "TSV neutralizes control delimiters and common formula prefixes" {
    const w = std.unicode.utf8ToUtf16LeStringLiteral;
    var out: [80]u16 = undefined;
    const text = try render(&.{ w("Name"), w("PID") }, &.{ w(" \t+not\r\na-row.exe"), w("123") }, &out);
    try std.testing.expectEqualSlices(u16, w("Name\tPID\r\n'  +not  a-row.exe\t123\r\n"), text);
    try std.testing.expectError(error.InvalidShape, render(&.{w("Name")}, &.{}, &out));
    try std.testing.expectError(error.Capacity, render(&.{w("Name")}, &.{w("x.exe")}, out[0..4]));
}
