const std = @import("std");
const win = @import("win.zig");
const c = win.c;
const w = win.wide;
const model = @import("startup_model.zig");

const user_folder: c.GUID = .{ .Data1 = 0xb97d20bb, .Data2 = 0xf46a, .Data3 = 0x4c97, .Data4 = .{ 0xba, 0x10, 0x5e, 0x36, 0x08, 0x43, 0x08, 0x54 } };
const shared_folder: c.GUID = .{ .Data1 = 0x82a5ea35, .Data2 = 0xd9cd, .Data3 = 0x47c5, .Data4 = .{ 0x96, 0x29, 0xe1, 0x5d, 0x2f, 0x71, 0x4e, 0x6e } };

pub fn collect(table: *model.Table) void {
    table.* = .{};
    if (!registry(table, true, 0, .current_user_run)) table.unavailable += 1;
    table.queried += 1;
    if (!registry(table, false, c.KEY_WOW64_64KEY, .machine_run)) table.unavailable += 1;
    table.queried += 1;
    if (!registry(table, false, c.KEY_WOW64_32KEY, .machine_run_32)) table.unavailable += 1;
    table.queried += 1;
    if (!folder(table, &user_folder, .current_user_folder)) table.unavailable += 1;
    table.queried += 1;
    if (!folder(table, &shared_folder, .shared_folder)) table.unavailable += 1;
    table.queried += 1;
    if (!registry(table, true, 0, .current_user_once)) table.unavailable += 1;
    table.queried += 1;
    if (!registry(table, false, c.KEY_WOW64_64KEY, .machine_once)) table.unavailable += 1;
    table.queried += 1;
    if (!registry(table, false, c.KEY_WOW64_32KEY, .machine_once_32)) table.unavailable += 1;
    table.queried += 1;
    table.sort();
}

fn missing(code: c_long) bool {
    return code == c.ERROR_FILE_NOT_FOUND or code == c.ERROR_PATH_NOT_FOUND;
}

fn registry(table: *model.Table, current_user: bool, view: u32, source: model.Source) bool {
    var key: c.HKEY = null;
    const result = c.zt_open_startup_key(@intFromBool(current_user), @intFromBool(source.isOneTime()), view, &key);
    if (result != c.ERROR_SUCCESS) return missing(result);
    defer _ = c.RegCloseKey(key);
    var name: [1024]u16 = undefined;
    var target: [4096]u16 = undefined;
    for (0..1024) |i| {
        var n: u32 = name.len;
        var kind: u32 = 0;
        const rc = c.RegEnumValueW(key, @intCast(i), &name, &n, null, &kind, null, null);
        switch (rc) {
            c.ERROR_SUCCESS => {},
            c.ERROR_NO_MORE_ITEMS => return true,
            c.ERROR_MORE_DATA => {
                table.truncated = true;
                continue;
            },
            else => return false,
        }
        if (kind != c.REG_SZ and kind != c.REG_EXPAND_SZ or n >= name.len) continue;
        name[n] = 0;
        var bytes: u32 = @sizeOf(@TypeOf(target));
        const data_result = c.RegQueryValueExW(key, &name, null, &kind, @ptrCast(&target), &bytes);
        if (data_result == c.ERROR_MORE_DATA) table.truncated = true;
        const rendered: []const u16 = if (data_result == c.ERROR_SUCCESS and
            bytes <= @sizeOf(@TypeOf(target)) and (kind == c.REG_SZ or kind == c.REG_EXPAND_SZ))
            target[0 .. bytes / @sizeOf(u16)]
        else
            &.{};
        const label = if (n == 0) w("(Default)") else name[0..n];
        if (!table.append(source, label, rendered)) return true;
    }
    table.truncated = true;
    return true;
}

fn folder(table: *model.Table, id: *const c.GUID, source: model.Source) bool {
    var path: [*c]u16 = null;
    const hr = c.SHGetKnownFolderPath(id, c.KF_FLAG_DONT_VERIFY, null, &path);
    defer if (path != null) c.CoTaskMemFree(path);
    if (hr != 0 or path == null) return false;
    const name = std.mem.span(@as([*:0]const u16, @ptrCast(path)));
    // Only inspect local folders; do not traverse redirected UNC shares.
    if (name.len < 3 or name[1] != ':' or name[2] != '\\') return false;
    const root = [3:0]u16{ name[0], name[1], name[2] };
    if (c.GetDriveTypeW(&root) != c.DRIVE_FIXED) return false;
    var pattern: [32768]u16 = undefined;
    if (name.len + 3 > pattern.len) return false;
    @memcpy(pattern[0..name.len], name);
    pattern[name.len..][0..3].* = .{ '\\', '*', 0 };
    var info: c.WIN32_FIND_DATAW = undefined;
    const h = c.FindFirstFileW(&pattern, &info);
    if (h == c.INVALID_HANDLE_VALUE) return missing(@intCast(c.GetLastError()));
    defer _ = c.FindClose(h);
    for (0..1024) |_| {
        const file = std.mem.sliceTo(&info.cFileName, 0);
        if (model.visibleFile(file, info.dwFileAttributes) and !table.append(source, file, file)) return true;
        if (c.FindNextFileW(h, &info) == 0) return c.GetLastError() == c.ERROR_NO_MORE_FILES;
    }
    table.truncated = true;
    return true;
}
