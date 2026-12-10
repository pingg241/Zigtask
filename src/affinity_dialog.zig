const std = @import("std");
const win = @import("win.zig");
const c = win.c;
const affinity = @import("process_actions.zig").Affinity;
const list_id = 1003;
const all_id = 1004;
const none_id = 1005;

const Dialog = struct { masks: affinity, selected: usize = 0 };

pub fn choose(owner: c.HWND, masks: affinity) !?usize {
    if (masks.current == 0 or masks.current & ~masks.active != 0) return error.InvalidMask;
    var state = Dialog{ .masks = masks };
    var template: [512]u16 align(4) = undefined;
    c.zt_fill_affinity_template(&template);
    const answer = c.DialogBoxIndirectParamW(c.GetModuleHandleW(null), @ptrCast(&template), owner, proc, @bitCast(@intFromPtr(&state)));
    return switch (answer) {
        1 => state.selected,
        0 => null,
        else => error.DialogUnavailable,
    };
}

fn selection(list: c.HWND) ?usize {
    if (list == null) return null;
    const count = c.SendMessageW(list, c.LB_GETCOUNT, 0, 0);
    if (count <= 0 or count > @bitSizeOf(usize)) return null;
    var mask: usize = 0;
    for (0..@intCast(count)) |row| {
        switch (c.SendMessageW(list, c.LB_GETSEL, row, 0)) {
            0 => continue,
            1 => {},
            else => return null,
        }
        const cpu = c.SendMessageW(list, c.LB_GETITEMDATA, row, 0);
        if (cpu < 0 or cpu >= @bitSizeOf(usize)) return null;
        mask |= @as(usize, 1) << @intCast(cpu);
    }
    return mask;
}

fn updateApply(dialog: c.HWND, list: c.HWND) void {
    _ = c.EnableWindow(c.GetDlgItem(dialog, c.IDOK), @intFromBool((selection(list) orelse 0) != 0));
}

fn ptr(value: c.LONG_PTR) ?*Dialog {
    return @ptrFromInt(@as(usize, @bitCast(value)));
}

fn proc(dialog: c.HWND, message: c.UINT, wp: c.WPARAM, lp: c.LPARAM) callconv(.winapi) c.INT_PTR {
    switch (message) {
        c.WM_INITDIALOG => {
            const state = ptr(lp) orelse return 0;
            const list = c.GetDlgItem(dialog, list_id) orelse return 0;
            _ = c.SetWindowLongPtrW(dialog, c.DWLP_USER, lp);
            var active = state.masks.active;
            while (active != 0) {
                const cpu = @ctz(active);
                const mask = @as(usize, 1) << @intCast(cpu);
                var buf: [24]u16 = undefined;
                const label = win.decimal("CPU {d}", .{cpu}, &buf);
                const row = c.SendMessageW(list, c.LB_ADDSTRING, 0, @bitCast(@intFromPtr(label.ptr)));
                if (row < 0 or c.SendMessageW(list, c.LB_SETITEMDATA, @intCast(row), cpu) == c.LB_ERR) {
                    _ = c.EndDialog(dialog, -1);
                    return 1;
                }
                if (state.masks.current & mask != 0) _ = c.SendMessageW(list, c.LB_SETSEL, 1, row);
                active &= ~mask;
            }
            updateApply(dialog, list);
            return 1;
        },
        c.WM_COMMAND => {
            const id: u16 = @truncate(wp);
            if (id == c.IDCANCEL) {
                _ = c.EndDialog(dialog, 0);
                return 1;
            }
            const state = ptr(c.GetWindowLongPtrW(dialog, c.DWLP_USER)) orelse return 0;
            const list = c.GetDlgItem(dialog, list_id) orelse return 0;
            switch (id) {
                all_id, none_id => _ = c.SendMessageW(list, c.LB_SETSEL, @intFromBool(id == all_id), -1),
                list_id => if (wp >> 16 != c.LBN_SELCHANGE) return 0,
                c.IDOK => {
                    const mask = selection(list) orelse return 1;
                    if (mask == 0 or mask & ~state.masks.active != 0) return 1;
                    state.selected = mask;
                    _ = c.EndDialog(dialog, 1);
                    return 1;
                },
                else => return 0,
            }
            updateApply(dialog, list);
            return 1;
        },
        else => return 0,
    }
}

pub fn smoke(owner: c.HWND) bool {
    var state = Dialog{ .masks = .{ .active = 0b101010, .current = 0b100010 } };
    var template: [512]u16 align(4) = undefined;
    c.zt_fill_affinity_template(&template);
    const dialog = c.CreateDialogIndirectParamW(c.GetModuleHandleW(null), @ptrCast(&template), owner, proc, @bitCast(@intFromPtr(&state))) orelse return false;
    defer _ = c.DestroyWindow(dialog);
    const list = c.GetDlgItem(dialog, list_id) orelse return false;
    const apply = c.GetDlgItem(dialog, c.IDOK) orelse return false;
    const initial = selection(list) == state.masks.current and c.IsWindowEnabled(apply) != 0;
    _ = c.SendMessageW(dialog, c.WM_COMMAND, all_id, 0);
    const all = selection(list) == state.masks.active;
    _ = c.SendMessageW(dialog, c.WM_COMMAND, none_id, 0);
    const empty = selection(list) == 0 and c.IsWindowEnabled(apply) == 0;
    _ = c.SendMessageW(list, c.LB_SETSEL, 1, 1);
    _ = c.SendMessageW(dialog, c.WM_COMMAND, list_id | (@as(usize, c.LBN_SELCHANGE) << 16), 0);
    return initial and all and empty and selection(list) == 0b001000 and c.IsWindowEnabled(apply) != 0;
}
