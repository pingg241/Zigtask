const win = @import("win.zig");
const c = win.c;
const path_model = @import("file_usage_model.zig");

/// Check components before constructing an Explorer item ID. Don't walk
/// network roots, junctions, symlinks, or redirected paths by default.
pub fn localRegularImage(path: [:0]u16) bool {
    if (!path_model.ordinaryImageSpelling(path)) return false;
    const root = [3:0]u16{ path[0], ':', '\\' };
    if (c.GetDriveTypeW(&root) != c.DRIVE_FIXED) return false;
    for (path[3..], 3..) |ch, i| {
        if (ch != '\\') continue;
        path[i] = 0;
        const prefix = c.GetFileAttributesW(path.ptr);
        path[i] = '\\';
        if (prefix == c.INVALID_FILE_ATTRIBUTES or prefix & c.FILE_ATTRIBUTE_DIRECTORY == 0 or
            prefix & c.FILE_ATTRIBUTE_REPARSE_POINT != 0) return false;
    }
    const attrs = c.GetFileAttributesW(path.ptr);
    return attrs != c.INVALID_FILE_ATTRIBUTES and
        attrs & (c.FILE_ATTRIBUTE_DIRECTORY | c.FILE_ATTRIBUTE_REPARSE_POINT) == 0;
}

pub fn reveal(path: [:0]u16) bool {
    if (!localRegularImage(path)) return false;
    if (c.CoInitializeEx(null, c.COINIT_APARTMENTTHREADED | c.COINIT_DISABLE_OLE1DDE) < 0) return false;
    defer c.CoUninitialize();
    const item = c.ILCreateFromPathW(path.ptr) orelse return false;
    defer c.ILFree(item);
    // With cidl=0 Windows takes a fully-qualified item, opens its parent,
    // and selects only the item. No command-line or association execution.
    return c.SHOpenFolderAndSelectItems(item, 0, null, 0) >= 0;
}

/// Use the Windows properties verb, never the executable's default action.
/// No executable arguments, text-tokens or shell command construction.
pub fn properties(owner: c.HWND, path: [:0]u16) bool {
    if (!localRegularImage(path)) return false;
    if (c.CoInitializeEx(null, c.COINIT_APARTMENTTHREADED | c.COINIT_DISABLE_OLE1DDE) < 0) return false;
    defer c.CoUninitialize();
    var info: c.SHELLEXECUTEINFOW = .{
        .cbSize = @sizeOf(c.SHELLEXECUTEINFOW),
        .fMask = c.SEE_MASK_INVOKEIDLIST | c.SEE_MASK_FLAG_NO_UI,
        .hwnd = owner,
        .lpVerb = win.wide("properties"),
        .lpFile = path.ptr,
        .nShow = c.SW_SHOW,
    };
    return c.ShellExecuteExW(&info) != 0;
}
