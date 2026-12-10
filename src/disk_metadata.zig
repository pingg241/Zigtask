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

const drive_letters = @import("drive_letters.zig");
const max_extents = 64;
const Extents = extern struct {
    length: u32,
    rows: [max_extents]c.DISK_EXTENT,
};

comptime {
    if (@offsetOf(Extents, "rows") != @offsetOf(c.VOLUME_DISK_EXTENTS, "Extents"))
        @compileError("Windows volume extent layout is not as expected");
}

pub const Details = struct {
    geometry: ?Reading,
    letters: drive_letters.Letters,
};

pub fn details(number: u32) Details {
    return .{ .geometry = query(number), .letters = mountedLetters(number) };
}

fn readVolumeExtents(letter: u5, result: *Extents) bool {
    const path = [6:0]u16{ '\\', '\\', '.', '\\', @as(u16, 'A') + letter, ':' };
    // Only the volume metadata request is permitted. Never read or write a
    // disk sector or open a drive that was identified as a network share.
    const handle = c.CreateFileW(&path, 0, c.FILE_SHARE_READ | c.FILE_SHARE_WRITE, null, c.OPEN_EXISTING, 0, null);
    if (handle == c.INVALID_HANDLE_VALUE) return false;
    defer _ = c.CloseHandle(handle);
    var written: c.DWORD = 0;
    if (c.DeviceIoControl(handle, c.IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS, null, 0, result, @sizeOf(Extents), &written, null) == 0) return false;
    const prefix = @offsetOf(Extents, "rows");
    if (written < prefix or written > @sizeOf(Extents) or result.length == 0 or result.length > result.rows.len) return false;
    return result.length <= (written - prefix) / @sizeOf(c.DISK_EXTENT);
}

pub fn mountedLetters(number: u32) drive_letters.Letters {
    const mask = c.GetLogicalDrives();
    if (mask == 0) return .{};
    var result: drive_letters.Letters = .{ .complete = true };
    for (0..26) |i| {
        const letter: u5 = @intCast(i);
        if (mask & (@as(u32, 1) << letter) == 0) continue;
        const root = [3:0]u16{ @as(u16, 'A') + letter, ':', '\\' };
        switch (c.GetDriveTypeW(&root)) {
            c.DRIVE_FIXED => {},
            c.DRIVE_UNKNOWN, c.DRIVE_NO_ROOT_DIR => {
                result.complete = false;
                continue;
            },
            else => continue,
        }
        var extents: Extents = undefined;
        if (!readVolumeExtents(letter, &extents)) {
            result.complete = false;
            continue;
        }
        for (extents.rows[0..extents.length]) |part| {
            if (part.DiskNumber != number) continue;
            result.add(letter);
            break;
        }
    }
    return result;
}

/// Hosted smoke, aliases only the system's fixed volume from a real read.
pub fn systemMountProof() ?bool {
    var path: [260]u16 = undefined;
    const len = c.GetWindowsDirectoryW(&path, path.len);
    if (len < 3 or len >= path.len or path[0] < 'A' or path[0] > 'Z' or path[1] != ':') return null;
    const letter: u5 = @intCast(path[0] - 'A');
    var extents: Extents = undefined;
    if (!readVolumeExtents(letter, &extents)) return null;
    return mountedLetters(extents.rows[0].DiskNumber).contains(letter);
}
