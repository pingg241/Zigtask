#include "win.h"
#include <commdlg.h>
#include <winsock2.h>
#include <ws2tcpip.h>
#include <iphlpapi.h>
#include <ipifcons.h>

int zt_visit_interfaces(void *context, ZtVisitInterface visit) {
    MIB_IF_TABLE2 *table = NULL;
    if (GetIfTable2(&table) != NO_ERROR || table == NULL) return 0;
    int complete = 1;
    for (ULONG i = 0; i < table->NumEntries; ++i) {
        const MIB_IF_ROW2 *row = &table->Table[i];
        if (row->OperStatus != IfOperStatusUp ||
            (row->Type != IF_TYPE_ETHERNET_CSMACD && row->Type != IF_TYPE_IEEE80211) ||
            !row->InterfaceAndOperStatusFlags.HardwareInterface ||
            row->InterfaceAndOperStatusFlags.FilterInterface) continue;
        if (!visit(context, row->InterfaceLuid.Value, row->Alias, row->InOctets, row->OutOctets)) {
            complete = 0;
            break;
        }
    }
    FreeMibTable(table);
    return complete;
}

/* This predefined registry handle is a Win32 pseudo-handle, not an aligned pointer. */
HKEY zt_current_user_key(void) { return HKEY_CURRENT_USER; }

LSTATUS zt_open_startup_key(int current_user, int one_time, REGSAM view, HKEY *out) {
    const WCHAR *subkey = one_time
        ? L"Software\\Microsoft\\Windows\\CurrentVersion\\RunOnce"
        : L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";
    return RegOpenKeyExW(current_user ? HKEY_CURRENT_USER : HKEY_LOCAL_MACHINE,
        subkey, 0, KEY_QUERY_VALUE | view, out);
}

int zt_choose_executable(HWND owner, WCHAR *out, DWORD capacity) {
    static const WCHAR filter[] = L"Windows programs (*.exe)\0*.exe\0";
    OPENFILENAMEW dialog = {0};
    dialog.lStructSize = sizeof(dialog);
    dialog.hwndOwner = owner;
    dialog.lpstrFilter = filter;
    dialog.lpstrFile = out;
    dialog.nMaxFile = capacity;
    dialog.lpstrTitle = L"Select a program to run";
    dialog.Flags = OFN_FILEMUSTEXIST | OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR | OFN_DONTADDTORECENT;
    if (GetOpenFileNameW(&dialog)) return 1;
    return CommDlgExtendedError() == 0 ? 0 : -1;
}

int zt_set_topmost(HWND window, int enabled) {
    HWND level = enabled ? HWND_TOPMOST : HWND_NOTOPMOST;
    return SetWindowPos(window, level, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
}

typedef struct {
    WCHAR *out;
    DWORD capacity;
} ZtArgumentInput;

enum { ZT_ARGUMENT_EDIT = 1001 };

static INT_PTR CALLBACK zt_argument_dialog(HWND dialog, UINT msg, WPARAM wp, LPARAM lp) {
    if (msg == WM_INITDIALOG) {
        ZtArgumentInput *input = (ZtArgumentInput *)lp;
        SetWindowLongPtrW(dialog, DWLP_USER, (LONG_PTR)input);
        SendDlgItemMessageW(dialog, ZT_ARGUMENT_EDIT, EM_SETLIMITTEXT, input->capacity - 1, 0);
        return TRUE;
    }
    if (msg != WM_COMMAND) return FALSE;
    if (LOWORD(wp) == IDCANCEL) {
        EndDialog(dialog, 0);
        return TRUE;
    }
    if (LOWORD(wp) == IDOK) {
        ZtArgumentInput *input = (ZtArgumentInput *)GetWindowLongPtrW(dialog, DWLP_USER);
        if (!input) EndDialog(dialog, -1);
        else {
            GetDlgItemTextW(dialog, ZT_ARGUMENT_EDIT, input->out, input->capacity);
            EndDialog(dialog, 1);
        }
        return TRUE;
    }
    return FALSE;
}

static void zt_dialog_word(WORD **at, WORD value) {
    *(*at)++ = value;
}

static void zt_dialog_dword(WORD **at, DWORD value) {
    zt_dialog_word(at, LOWORD(value));
    zt_dialog_word(at, HIWORD(value));
}

static void zt_dialog_string(WORD **at, const WCHAR *s) {
    do { zt_dialog_word(at, *s); } while (*s++);
}

/* Win32 dialog controls have DWORD alignment and can use the SDK's standard classes. */
static void zt_dialog_item(WORD **at, DWORD style, WORD x, WORD y, WORD w, WORD h,
        WORD id, WORD class_id, const WCHAR *text) {
    if ((ULONG_PTR)*at & 3) zt_dialog_word(at, 0);
    zt_dialog_dword(at, WS_CHILD | WS_VISIBLE | style);
    zt_dialog_dword(at, 0);
    zt_dialog_word(at, x);
    zt_dialog_word(at, y);
    zt_dialog_word(at, w);
    zt_dialog_word(at, h);
    zt_dialog_word(at, id);
    zt_dialog_word(at, 0xffff);
    zt_dialog_word(at, class_id);
    zt_dialog_string(at, text);
    zt_dialog_word(at, 0);
}

static void zt_argument_template(WORD *p) {
    zt_dialog_dword(&p, WS_POPUP | WS_CAPTION | WS_SYSMENU | DS_MODALFRAME | DS_CENTER | DS_SETFONT);
    zt_dialog_dword(&p, 0);
    zt_dialog_word(&p, 4);   /* item count */
    zt_dialog_word(&p, 0);
    zt_dialog_word(&p, 0);
    zt_dialog_word(&p, 236);
    zt_dialog_word(&p, 78);
    zt_dialog_word(&p, 0);   /* no menu */
    zt_dialog_word(&p, 0);   /* default dialog class */
    zt_dialog_string(&p, L"Program arguments");
    zt_dialog_word(&p, 9);
    zt_dialog_string(&p, L"Segoe UI");
    zt_dialog_item(&p, SS_LEFT, 8, 8, 220, 15, (WORD)-1, 0x0082, L"Optional arguments for the selected executable:");
    zt_dialog_item(&p, WS_TABSTOP | WS_BORDER | ES_AUTOHSCROLL, 8, 28, 220, 14, ZT_ARGUMENT_EDIT, 0x0081, L"");
    zt_dialog_item(&p, WS_TABSTOP | BS_DEFPUSHBUTTON, 112, 56, 54, 14, IDOK, 0x0080, L"Continue");
    zt_dialog_item(&p, WS_TABSTOP | BS_PUSHBUTTON, 174, 56, 54, 14, IDCANCEL, 0x0080, L"Cancel");
}

int zt_choose_arguments(HWND owner, WCHAR *out, DWORD capacity) {
    if (!out || capacity < 2 || capacity > 1024) return -1;
    out[0] = 0;
    ZtArgumentInput input = {out, capacity};
    __declspec(align(4)) WORD tpl[512];
    zt_argument_template(tpl);
    return (int)DialogBoxIndirectParamW(GetModuleHandleW(NULL), (const DLGTEMPLATE *)tpl, owner,
        zt_argument_dialog, (LPARAM)&input);
}

int zt_argument_template_valid(HWND owner) {
    WCHAR spare[2] = {0};
    ZtArgumentInput input = {spare, 2};
    __declspec(align(4)) WORD tpl[512];
    zt_argument_template(tpl);
    /* Build the same dialog without showing or entering a nested message loop. */
    HWND dialog = CreateDialogIndirectParamW(GetModuleHandleW(NULL), (const DLGTEMPLATE *)tpl, owner,
        zt_argument_dialog, (LPARAM)&input);
    if (!dialog) return 0;
    int valid = GetDlgItem(dialog, ZT_ARGUMENT_EDIT) != NULL &&
        GetDlgItem(dialog, IDOK) != NULL && GetDlgItem(dialog, IDCANCEL) != NULL;
    DestroyWindow(dialog);
    return valid;
}

int zt_open_startup_settings(HWND window) {
    return (INT_PTR)ShellExecuteW(window, L"open", L"ms-settings:startupapps", NULL, NULL, SW_SHOWNORMAL) > 32;
}
