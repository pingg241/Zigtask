const std = @import("std");
const win = @import("win.zig");
const c = win.c;
const model = @import("task_launch_model.zig");

pub fn choose(owner: c.HWND, out: []u16) !?[:0]const u16 {
    if (out.len < 2) return error.BufferTooSmall;
    out[0] = 0;
    switch (c.zt_choose_executable(owner, out.ptr, @intCast(out.len))) {
        1 => {},
        0 => return null,
        else => return error.DialogFailed,
    }
    const len = std.mem.indexOfScalar(u16, out, 0) orelse return error.MalformedSelection;
    return out[0..len :0];
}

pub fn arguments(owner: c.HWND, out: []u16) !?[]const u16 {
    if (out.len < 2 or out.len > 1024) return error.InvalidCapacity;
    switch (c.zt_choose_arguments(owner, out.ptr, @intCast(out.len))) {
        1 => {},
        0 => return null,
        else => return error.DialogFailed,
    }
    const n = std.mem.indexOfScalar(u16, out, 0) orelse return error.MalformedArguments;
    return out[0..n];
}

pub fn spawn(allocator: std.mem.Allocator, path: [:0]const u16, args: model.Args) !c.PROCESS_INFORMATION {
    if (!model.canLaunch(path)) return error.InvalidExecutablePath;
    const root = [3:0]u16{ path[0], path[1], path[2] };
    if (c.GetDriveTypeW(&root) != c.DRIVE_FIXED) return error.InvalidExecutablePath;
    const attrs = c.GetFileAttributesW(path.ptr);
    if (attrs == c.INVALID_FILE_ATTRIBUTES or attrs & (c.FILE_ATTRIBUTE_DIRECTORY | c.FILE_ATTRIBUTE_REPARSE_POINT) != 0)
        return error.InvalidExecutablePath;
    const command = try model.command(allocator, path, args);
    defer allocator.free(command);
    var start: c.STARTUPINFOW = .{ .cb = @sizeOf(c.STARTUPINFOW) };
    var info: c.PROCESS_INFORMATION = undefined;
    if (c.CreateProcessW(path.ptr, command.ptr, null, null, 0, 0, null, null, &start, &info) == 0) return error.CreateFailed;
    return info;
}
