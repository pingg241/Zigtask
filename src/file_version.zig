const std = @import("std");
const win = @import("win.zig");
const c = win.c;
const image_location = @import("image_location.zig");

pub const Version = [4]u16;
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
    const start = @intFromPtr(bytes.ptr);
    const ptr = @intFromPtr(target orelse return null);
    // The Win32 API returns a pointer into the version buffer. Avoid assuming
    // struct alignment or relying on pointers outside the declared block.
    if (ptr < start or ptr - start > bytes.len - @sizeOf(c.VS_FIXEDFILEINFO)) return null;
    const cursor = ptr - start;
    const info = std.mem.bytesToValue(c.VS_FIXEDFILEINFO, bytes[cursor..][0..@sizeOf(c.VS_FIXEDFILEINFO)]);
    return decode(info.dwSignature, info.dwFileVersionMS, info.dwFileVersionLS);
}

test "fixed Windows file version preserves 16-bit components and real zero" {
    try std.testing.expectEqual(@as(?Version, .{ 12, 0, 65535, 7 }), decode(signature, 12 << 16, (65535 << 16) | 7));
    try std.testing.expectEqual(@as(?Version, .{ 0, 0, 0, 0 }), decode(signature, 0, 0));
    try std.testing.expect(decode(0, 0, 0) == null);
}
