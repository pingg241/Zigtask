const std = @import("std");
const win = @import("win.zig");
const c = win.c;
const image_location = @import("image_location.zig");

pub const Version = [4]u16;
const Label = @import("session_model.zig").Text(128);

pub const Metadata = struct {
    version: Version,
    description: Label = .{},
    product: Label = .{},
};
const signature = 0xfeef04bd;
const max_resource = 64 * 1024;

fn decode(magic: u32, ms: u32, ls: u32) ?Version {
    if (magic != signature) return null;
    return .{ @truncate(ms >> 16), @truncate(ms), @truncate(ls >> 16), @truncate(ls) };
}

fn symbol(comptime F: type, library: c.HMODULE, name: [:0]const u8) ?F {
    return @ptrCast(c.GetProcAddress(library, name.ptr) orelse return null);
}

/// Read an ordinary local executable as on-disk version data, not as code
/// or proof of the publisher or of the image already mapped by a process.
pub fn read(allocator: std.mem.Allocator, path: [:0]u16) ?Version {
    return if (readMetadata(allocator, path)) |metadata| metadata.version else null;
}

pub fn readMetadata(allocator: std.mem.Allocator, path: [:0]u16) ?Metadata {
    if (!image_location.localRegularImage(path)) return null;
    const library = c.LoadLibraryExW(win.wide("version.dll"), null, c.LOAD_LIBRARY_SEARCH_SYSTEM32) orelse return null;
    defer _ = c.FreeLibrary(library);
    const sizeOf = symbol(@TypeOf(&c.GetFileVersionInfoSizeW), library, "GetFileVersionInfoSizeW") orelse return null;
    const fill = symbol(@TypeOf(&c.GetFileVersionInfoW), library, "GetFileVersionInfoW") orelse return null;
    const query = symbol(@TypeOf(&c.VerQueryValueW), library, "VerQueryValueW") orelse return null;
    var unused: c.DWORD = 0;
    const size = sizeOf(path.ptr, &unused);
    if (size < @sizeOf(c.VS_FIXEDFILEINFO) or size > max_resource) return null;
    const bytes = allocator.alloc(u8, size) catch return null;
    defer allocator.free(bytes);
    if (fill(path.ptr, 0, size, bytes.ptr) == 0) return null;

    var target: ?*anyopaque = null;
    var length: c.UINT = 0;
    if (query(bytes.ptr, win.wide("\\"), &target, &length) == 0 or length < @sizeOf(c.VS_FIXEDFILEINFO)) return null;
    const data = inBuffer(bytes, target, @sizeOf(c.VS_FIXEDFILEINFO)) orelse return null;
    const info = std.mem.bytesToValue(c.VS_FIXEDFILEINFO, data[0..@sizeOf(c.VS_FIXEDFILEINFO)]);
    var result: Metadata = .{ .version = decode(info.dwSignature, info.dwFileVersionMS, info.dwFileVersionLS) orelse return null };
    const translations = versionTranslations(query, bytes);
    result.description = versionLabel(query, bytes, translations, "FileDescription");
    result.product = versionLabel(query, bytes, translations, "ProductName");
    return result;
}

fn inBuffer(bytes: []const u8, target: ?*anyopaque, length: usize) ?[]const u8 {
    if (length > bytes.len) return null;
    const start = @intFromPtr(bytes.ptr);
    const current = @intFromPtr(target orelse return null);
    if (current < start or current - start > bytes.len - length) return null;
    return bytes[current - start ..][0..length];
}

const Query = @TypeOf(&c.VerQueryValueW);
fn versionTranslations(query: Query, bytes: []const u8) []const u8 {
    var value: ?*anyopaque = null;
    var length: c.UINT = 0;
    if (query(bytes.ptr, win.wide("\\VarFileInfo\\Translation"), &value, &length) == 0 or length % 4 != 0) return &.{};
    return inBuffer(bytes, value, length) orelse &.{};
}

fn versionLabel(query: Query, bytes: []const u8, translations: []const u8, kind: []const u8) Label {
    // Prefer a declared translation, then the common English/Unicode table
    // used by older resources that omit VarFileInfo.
    for (0..@min(translations.len / 4, 16)) |index| {
        const pair = translations[index * 4 ..][0..4];
        const candidate = queryLabel(query, bytes, std.mem.readInt(u16, pair[0..2], .little), std.mem.readInt(u16, pair[2..4], .little), kind);
        if (candidate.get().len != 0) return candidate;
    }
    return queryLabel(query, bytes, 0x0409, 1200, kind);
}

fn queryLabel(query: Query, bytes: []const u8, lang: u16, codepage: u16, kind: []const u8) Label {
    var key: [64]u16 = undefined;
    const subblock = win.decimal("\\StringFileInfo\\{x:0>4}{x:0>4}\\{s}", .{ lang, codepage, kind }, &key);
    var value: ?*anyopaque = null;
    var units: c.UINT = 0;
    if (query(bytes.ptr, subblock.ptr, &value, &units) == 0 or units > bytes.len / 2) return .{};
    const data = inBuffer(bytes, value, @as(usize, units) * 2) orelse return .{};
    return decodeLabel(data);
}

fn decodeLabel(bytes: []const u8) Label {
    var text: [128]u16 = undefined;
    var len: usize = 0;
    for (0..@min(text.len, bytes.len / 2)) |i| {
        const unit = std.mem.readInt(u16, bytes[i * 2 ..][0..2], .little);
        if (unit == 0) break;
        text[i] = if (unit < ' ' or (unit >= 0x202a and unit <= 0x202e)) 0xfffd else unit;
        len += 1;
    }
    var result: Label = .{};
    result.set(text[0..len]);
    return result;
}

test "fixed Windows file version preserves 16-bit components and real zero" {
    try std.testing.expectEqual(@as(?Version, .{ 12, 0, 65535, 7 }), decode(signature, 12 << 16, (65535 << 16) | 7));
    try std.testing.expectEqual(@as(?Version, .{ 0, 0, 0, 0 }), decode(signature, 0, 0));
    try std.testing.expect(decode(0, 0, 0) == null);
}

test "file labels preserve Unicode and neutralize injected line or bidi controls" {
    const sample = [_]u8{ 'A', 0, 0x2d, 0x4e, 0x0a, 0, 0x2e, 0x20, 0, 0, 'Z', 0 };
    const label = decodeLabel(&sample);
    try std.testing.expectEqualSlices(u16, &.{ 'A', 0x4e2d, 0xfffd, 0xfffd }, label.get());
    try std.testing.expectEqual(@as(usize, 0), decodeLabel(&.{1}).get().len);
}
