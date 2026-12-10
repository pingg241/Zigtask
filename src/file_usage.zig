const std = @import("std");
const win = @import("win.zig");
const c = win.c;
const model = @import("file_usage_model.zig");

pub fn inspect(path: [:0]const u16, result: *model.Result) void {
    result.count = 0;
    result.state = .invalid_path;
    if (!model.localAbsolutePath(path)) return;
    const root = [3:0]u16{ path[0], path[1], path[2] };
    if (c.GetDriveTypeW(&root) != c.DRIVE_FIXED) return;
    const attributes = c.GetFileAttributesW(path.ptr);
    if (attributes == c.INVALID_FILE_ATTRIBUTES) {
        result.state = switch (c.GetLastError()) {
            c.ERROR_PATH_NOT_FOUND, c.ERROR_FILE_NOT_FOUND => .missing,
            else => .unavailable,
        };
        return;
    }
    if (attributes & (c.FILE_ATTRIBUTE_DIRECTORY | c.FILE_ATTRIBUTE_REPARSE_POINT) != 0) return;
    result.state = .unavailable;
    var session: u32 = 0;
    var key: [c.CCH_RM_SESSION_KEY + 1]u16 = undefined;
    if (c.RmStartSession(&session, 0, &key) != c.ERROR_SUCCESS) return;
    defer _ = c.RmEndSession(session);
    var paths = [_][*c]const u16{path.ptr};
    if (c.RmRegisterResources(session, 1, &paths, 0, null, 0, null) != c.ERROR_SUCCESS) return;

    var slots: [model.Result.limit]c.RM_PROCESS_INFO = undefined;
    var needed: u32 = 0;
    var count: u32 = slots.len;
    var reasons: u32 = 0;
    const rc = c.RmGetList(session, &needed, &count, &slots, &reasons);
    if (rc == c.ERROR_MORE_DATA) {
        // Size queries do not promise initialized partial entries.
        result.state = .limited;
        return;
    }
    if (rc != c.ERROR_SUCCESS or count > slots.len) return;
    result.state = .complete;
    for (slots[0..count]) |*entry| {
        result.add(.{ .pid = entry.Process.dwProcessId, .born = win.ticks(entry.Process.ProcessStartTime) }, std.mem.sliceTo(&entry.strAppName, 0), std.mem.sliceTo(&entry.strServiceShortName, 0));
    }
}
