const win = @import("win.zig");
const c = win.c;
const w = win.wide;
pub const Preferences = @import("view_prefs.zig").Preferences;

pub const Store = struct {
    root: c.HKEY,
    subkey: ?[:0]const u16,

    pub fn user() Store {
        return .{ .root = c.zt_current_user_key(), .subkey = w("Software\\pingg241\\Zigtask") };
    }
    const name = w("ViewPreferences");

    fn path(self: Store) [*c]const u16 {
        return if (self.subkey) |key| key.ptr else null;
    }

    pub fn load(self: Store) ?Preferences {
        var bytes: [Preferences.encoded_size]u8 = undefined;
        var len: c.DWORD = bytes.len;
        if (c.RegGetValueW(self.root, self.path(), name, c.RRF_RT_REG_BINARY, null, &bytes, &len) != c.ERROR_SUCCESS or
            len != bytes.len) return null;
        return Preferences.decode(&bytes);
    }

    pub fn save(self: Store, prefs: Preferences) bool {
        const data = prefs.encode();
        return c.RegSetKeyValueW(self.root, self.path(), name, c.REG_BINARY, &data, data.len) == c.ERROR_SUCCESS;
    }

    pub fn remove(self: Store) bool {
        const status = c.RegDeleteKeyValueW(self.root, self.path(), name);
        return status == c.ERROR_SUCCESS or status == c.ERROR_FILE_NOT_FOUND;
    }
};
