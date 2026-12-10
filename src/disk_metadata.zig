const win = @import("win.zig");
const c = win.c;

pub const Reading = struct { bytes: u64, sector_bytes: u32 };

pub fn query(number: u32) ?Reading {
    var path: [48]u16 = undefined;
    const device = win.decimal("\\\\.\\PhysicalDrive{d}", .{number}, &path);
    // A metadata-only request: the handle has no sector read/write access.
    const handle = c.CreateFileW(device, 0, c.FILE_SHARE_READ | c.FILE_SHARE_WRITE, null, c.OPEN_EXISTING, 0, null);
    if (handle == c.INVALID_HANDLE_VALUE) return null;
    defer _ = c.CloseHandle(handle);

    var data: [256]u8 align(@alignOf(c.DISK_GEOMETRY_EX)) = undefined;
    var written: c.DWORD = 0;
    if (c.DeviceIoControl(handle, c.IOCTL_DISK_GET_DRIVE_GEOMETRY_EX, null, 0, &data, data.len, &written, null) == 0) return null;
    const prefix = @offsetOf(c.DISK_GEOMETRY_EX, "DiskSize") + @sizeOf(c.LARGE_INTEGER);
    if (written < prefix or written > data.len) return null;
    const info: *const c.DISK_GEOMETRY_EX = @ptrCast(&data);
    if (info.DiskSize.QuadPart <= 0 or info.Geometry.BytesPerSector == 0) return null;
    return .{ .bytes = @intCast(info.DiskSize.QuadPart), .sector_bytes = info.Geometry.BytesPerSector };
}
