#define COBJMACROS
#include "win.h"
#include <commdlg.h>
#include <winsock2.h>
#include <ws2tcpip.h>
#include <iphlpapi.h>
#include <ipifcons.h>
#include <dxgi.h>
#include <initguid.h>
#include <oleacc.h>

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
        if (!visit(context, row->InterfaceLuid.Value, row->Alias, row->InOctets, row->OutOctets, row->ReceiveLinkSpeed, row->TransmitLinkSpeed)) {
            complete = 0;
            break;
        }
    }
    FreeMibTable(table);
    return complete;
}

int zt_adapter_addresses(UINT64 luid, WCHAR *ipv4, DWORD v4_capacity, WCHAR *ipv6, DWORD v6_capacity) {
    if (!ipv4 || !ipv6 || v4_capacity < 16 || v6_capacity < 46) return 0;
    ipv4[0] = ipv6[0] = 0;
    MIB_UNICASTIPADDRESS_TABLE *table = NULL;
    const ULONG result = GetUnicastIpAddressTable(AF_UNSPEC, &table);
    if (result == ERROR_NOT_FOUND) return 1;
    if (result != NO_ERROR || !table) return 0;
    for (ULONG i = 0; i < table->NumEntries && (!ipv4[0] || !ipv6[0]); ++i) {
        const MIB_UNICASTIPADDRESS_ROW *row = &table->Table[i];
        if (row->InterfaceLuid.Value != luid) continue;
        if (!ipv4[0] && row->Address.si_family == AF_INET) {
            if (!InetNtopW(AF_INET, &row->Address.Ipv4.sin_addr, ipv4, v4_capacity)) ipv4[0] = 0;
        } else if (!ipv6[0] && row->Address.si_family == AF_INET6) {
            if (!InetNtopW(AF_INET6, &row->Address.Ipv6.sin6_addr, ipv6, v6_capacity)) ipv6[0] = 0;
        }
    }
    FreeMibTable(table);
    return 1;
}

int zt_test_loopback_luid(UINT64 *out) {
    MIB_IF_TABLE2 *table = NULL;
    if (!out || GetIfTable2(&table) != NO_ERROR || !table) return 0;
    int found = 0;
    for (ULONG i = 0; i < table->NumEntries; ++i) {
        const MIB_IF_ROW2 *row = &table->Table[i];
        if (row->Type != IF_TYPE_SOFTWARE_LOOPBACK || row->OperStatus != IfOperStatusUp) continue;
        *out = row->InterfaceLuid.Value;
        found = 1;
        break;
    }
    FreeMibTable(table);
    return found;
}

/* Read DXGI descriptions without loading DXGI on the default app path or creating a D3D device. */
int zt_gpu_adapters(ZtGpuAdapter *out, UINT capacity, int *truncated) {
    if (!out || capacity == 0 || capacity > 64 || !truncated) return -1;
    *truncated = 0;
    HMODULE dxgi = LoadLibraryExW(L"dxgi.dll", NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
    if (!dxgi) return -1;
    typedef HRESULT (WINAPI *CreateFactory)(REFIID, void **);
    CreateFactory create = (CreateFactory)GetProcAddress(dxgi, "CreateDXGIFactory1");
    /* IID_IDXGIFactory1, keeping dxgi/uuid out of the static import list. */
    static const IID factory_id = {0x770aae78, 0xf26f, 0x4dba, {0xa8, 0x29, 0x25, 0x3c, 0x83, 0xd1, 0xb3, 0x87}};
    IDXGIFactory1 *factory = NULL;
    int count = -1;
    if (create && SUCCEEDED(create(&factory_id, (void **)&factory)) && factory) {
        count = 0;
        for (UINT i = 0; i <= capacity; ++i) {
            IDXGIAdapter1 *adapter = NULL;
            HRESULT result = IDXGIFactory1_EnumAdapters1(factory, i, &adapter);
            if (result == DXGI_ERROR_NOT_FOUND) break;
            if (FAILED(result) || !adapter) {
                count = -1;
                break;
            }
            if (i == capacity) {
                *truncated = 1;
                IDXGIAdapter1_Release(adapter);
                break;
            }
            DXGI_ADAPTER_DESC1 description = {0};
            result = IDXGIAdapter1_GetDesc1(adapter, &description);
            IDXGIAdapter1_Release(adapter);
            if (FAILED(result)) {
                count = -1;
                break;
            }
            ZtGpuAdapter *row = &out[count++];
            row->luid = ((UINT64)(UINT32)description.AdapterLuid.HighPart << 32) | description.AdapterLuid.LowPart;
            row->dedicated_video = description.DedicatedVideoMemory;
            row->dedicated_system = description.DedicatedSystemMemory;
            row->shared_system = description.SharedSystemMemory;
            row->software = (description.Flags & DXGI_ADAPTER_FLAG_SOFTWARE) != 0;
            for (UINT j = 0; j < 128; ++j) row->description[j] = description.Description[j];
            row->description[127] = 0;
        }
        IDXGIFactory1_Release(factory);
    }
    FreeLibrary(dxgi);
    return count;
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

static WORD *zt_dialog_header(WORD *p, WORD count, WORD width, WORD height, const WCHAR *title) {
    zt_dialog_dword(&p, WS_POPUP | WS_CAPTION | WS_SYSMENU | DS_MODALFRAME | DS_CENTER | DS_SETFONT);
    zt_dialog_dword(&p, 0);
    zt_dialog_word(&p, count);
    zt_dialog_word(&p, 0);
    zt_dialog_word(&p, 0);
    zt_dialog_word(&p, width);
    zt_dialog_word(&p, height);
    zt_dialog_word(&p, 0);   /* no menu */
    zt_dialog_word(&p, 0);   /* default dialog class */
    zt_dialog_string(&p, title);
    zt_dialog_word(&p, 9);
    zt_dialog_string(&p, L"Segoe UI");
    return p;
}

static void zt_argument_template(WORD *p) {
    p = zt_dialog_header(p, 4, 236, 78, L"Program arguments");
    zt_dialog_item(&p, SS_LEFT, 8, 8, 220, 15, (WORD)-1, 0x0082, L"Optional arguments for the selected executable:");
    zt_dialog_item(&p, WS_TABSTOP | WS_BORDER | ES_AUTOHSCROLL, 8, 28, 220, 14, ZT_ARGUMENT_EDIT, 0x0081, L"");
    zt_dialog_item(&p, WS_TABSTOP | BS_DEFPUSHBUTTON, 112, 56, 54, 14, IDOK, 0x0080, L"Continue");
    zt_dialog_item(&p, WS_TABSTOP | BS_PUSHBUTTON, 174, 56, 54, 14, IDCANCEL, 0x0080, L"Cancel");
}

void zt_fill_affinity_template(WORD *p) {
    p = zt_dialog_header(p, 6, 230, 159, L"Processor affinity");
    zt_dialog_item(&p, SS_LEFT, 8, 8, 214, 15, (WORD)-1, 0x0082, L"Choose CPUs (Space toggles a row):");
    zt_dialog_item(&p, WS_TABSTOP | WS_BORDER | WS_VSCROLL | LBS_MULTIPLESEL | LBS_NOTIFY |
        LBS_NOINTEGRALHEIGHT, 8, 26, 214, 97, 1003, 0x0083, L"");
    zt_dialog_item(&p, WS_TABSTOP, 8, 127, 46, 16, 1004, 0x0080, L"Select &all");
    zt_dialog_item(&p, WS_TABSTOP, 58, 127, 46, 16, 1005, 0x0080, L"Clear all");
    zt_dialog_item(&p, WS_TABSTOP | BS_DEFPUSHBUTTON, 124, 127, 46, 16, IDOK, 0x0080, L"Continue");
    zt_dialog_item(&p, WS_TABSTOP, 176, 127, 46, 16, IDCANCEL, 0x0080, L"Cancel");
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

typedef struct {
    const WCHAR *title;
    const WCHAR *text;
    BOOL initialized;
} ZtReadOnlyText;

enum { ZT_DETAILS_EDIT = 1001, ZT_DETAILS_COPY = 1002 };

static INT_PTR CALLBACK zt_details_dialog(HWND dialog, UINT msg, WPARAM wp, LPARAM lp) {
    if (msg == WM_INITDIALOG) {
        ZtReadOnlyText *data = (ZtReadOnlyText *)lp;
        HWND edit = GetDlgItem(dialog, ZT_DETAILS_EDIT);
        data->initialized = edit != NULL && SetWindowTextW(dialog, data->title) && SetWindowTextW(edit, data->text);
        if (data->initialized) SendMessageW(edit, EM_SETSEL, 0, 0);
        return TRUE;
    }
    if (msg == WM_CLOSE || (msg == WM_COMMAND && (LOWORD(wp) == IDOK || LOWORD(wp) == IDCANCEL))) {
        EndDialog(dialog, 1);
        return TRUE;
    }
    if (msg == WM_COMMAND && LOWORD(wp) == ZT_DETAILS_COPY) {
        HWND edit = GetDlgItem(dialog, ZT_DETAILS_EDIT);
        if (edit) {
            SendMessageW(edit, EM_SETSEL, 0, -1);
            SendMessageW(edit, WM_COPY, 0, 0);
        }
        return TRUE;
    }
    return FALSE;
}

static void zt_details_template(WORD *p) {
    p = zt_dialog_header(p, 4, 296, 174, L"Details");
    zt_dialog_item(&p, SS_LEFT, 8, 8, 280, 12, (WORD)-1, 0x0082, L"Read-only details. Select text to copy.");
    zt_dialog_item(&p, WS_TABSTOP | WS_BORDER | WS_VSCROLL | ES_MULTILINE | ES_AUTOVSCROLL | ES_NOHIDESEL | ES_READONLY,
        8, 22, 280, 124, ZT_DETAILS_EDIT, 0x0081, L"");
    zt_dialog_item(&p, WS_TABSTOP | BS_PUSHBUTTON, 170, 152, 56, 14, ZT_DETAILS_COPY, 0x0080, L"Copy all");
    zt_dialog_item(&p, WS_TABSTOP | BS_DEFPUSHBUTTON, 232, 152, 56, 14, IDOK, 0x0080, L"Close");
}

int zt_show_readonly_details(HWND owner, const WCHAR *title, const WCHAR *text) {
    ZtReadOnlyText data = {title, text, FALSE};
    __declspec(align(4)) WORD tpl[512];
    zt_details_template(tpl);
    INT_PTR result = DialogBoxIndirectParamW(GetModuleHandleW(NULL), (const DLGTEMPLATE *)tpl, owner,
        zt_details_dialog, (LPARAM)&data);
    return result == 1 && data.initialized;
}

int zt_test_readonly_details(HWND owner, const WCHAR *text, DWORD length) {
    ZtReadOnlyText data = {L"Read-only fixture", text, FALSE};
    __declspec(align(4)) WORD tpl[512];
    zt_details_template(tpl);
    HWND dialog = CreateDialogIndirectParamW(GetModuleHandleW(NULL), (const DLGTEMPLATE *)tpl, owner,
        zt_details_dialog, (LPARAM)&data);
    if (!dialog) return 0;
    HWND edit = GetDlgItem(dialog, ZT_DETAILS_EDIT);
    const LONG_PTR expected = ES_MULTILINE | ES_READONLY | WS_VSCROLL;
    int ok = data.initialized && edit && (GetWindowLongPtrW(edit, GWL_STYLE) & expected) == expected &&
        (DWORD)GetWindowTextLengthW(edit) == length && GetDlgItem(dialog, ZT_DETAILS_COPY) &&
        GetDlgItem(dialog, IDOK);
    if (ok) {
        DWORD lo = 0, hi = 0;
        SendMessageW(edit, EM_SETSEL, 0, -1);
        SendMessageW(edit, EM_GETSEL, (WPARAM)&lo, (LPARAM)&hi);
        ok = lo == 0 && hi == length;
    }
    DestroyWindow(dialog);
    return ok;
}

typedef struct {
    const WCHAR *title;
    void *context;
    ZtLiveTextRead read;
    BOOL timer;
} ZtLiveText;

enum { ZT_LIVE_LABEL = 1001, ZT_LIVE_TIMER = 1 };

static int zt_update_live_text(HWND dialog, ZtLiveText *data) {
    WCHAR text[192] = {0};
    int keep = data->read(data->context, text, sizeof(text) / sizeof(text[0]));
    return SetDlgItemTextW(dialog, ZT_LIVE_LABEL, text) && keep;
}

static INT_PTR CALLBACK zt_live_dialog(HWND dialog, UINT msg, WPARAM wp, LPARAM lp) {
    if (msg == WM_INITDIALOG) {
        ZtLiveText *data = (ZtLiveText *)lp;
        SetWindowLongPtrW(dialog, DWLP_USER, (LONG_PTR)data);
        SetWindowTextW(dialog, data->title);
        if (zt_update_live_text(dialog, data) && data->timer &&
            SetTimer(dialog, ZT_LIVE_TIMER, 1000, NULL) == 0)
            SetDlgItemTextW(dialog, ZT_LIVE_LABEL, L"Windows could not start the process I/O timer.");
        return TRUE;
    }
    if (msg == WM_TIMER && wp == ZT_LIVE_TIMER) {
        ZtLiveText *data = (ZtLiveText *)GetWindowLongPtrW(dialog, DWLP_USER);
        if (!data || !zt_update_live_text(dialog, data)) KillTimer(dialog, ZT_LIVE_TIMER);
        return TRUE;
    }
    if (msg == WM_CLOSE || (msg == WM_COMMAND && (LOWORD(wp) == IDOK || LOWORD(wp) == IDCANCEL))) {
        KillTimer(dialog, ZT_LIVE_TIMER);
        EndDialog(dialog, 1);
        return TRUE;
    }
    return FALSE;
}

static void zt_live_template(WORD *p) {
    p = zt_dialog_header(p, 2, 272, 83, L"Process I/O");
    zt_dialog_item(&p, SS_LEFT | SS_NOPREFIX, 8, 8, 256, 46, ZT_LIVE_LABEL, 0x0082, L"");
    zt_dialog_item(&p, WS_TABSTOP | BS_DEFPUSHBUTTON, 208, 61, 56, 14, IDOK, 0x0080, L"Close");
}

int zt_show_live_text(HWND owner, const WCHAR *title, void *context, ZtLiveTextRead read) {
    ZtLiveText data = {title, context, read, TRUE};
    __declspec(align(4)) WORD tpl[512];
    zt_live_template(tpl);
    return DialogBoxIndirectParamW(GetModuleHandleW(NULL), (const DLGTEMPLATE *)tpl, owner,
        zt_live_dialog, (LPARAM)&data) == 1;
}

int zt_test_live_text(HWND owner, void *context, ZtLiveTextRead read) {
    ZtLiveText data = {L"Live text fixture", context, read, FALSE};
    __declspec(align(4)) WORD tpl[512];
    zt_live_template(tpl);
    HWND dialog = CreateDialogIndirectParamW(GetModuleHandleW(NULL), (const DLGTEMPLATE *)tpl, owner,
        zt_live_dialog, (LPARAM)&data);
    if (!dialog) return 0;
    int ok = GetDlgItem(dialog, IDOK) != NULL &&
        GetWindowTextLengthW(GetDlgItem(dialog, ZT_LIVE_LABEL)) > 0;
    DestroyWindow(dialog);
    return ok;
}

int zt_open_startup_settings(HWND window) {
    return (INT_PTR)ShellExecuteW(window, L"open", L"ms-settings:startupapps", NULL, NULL, SW_SHOWNORMAL) > 32;
}

void *zt_accessible_begin(void) {
    if (FAILED(CoInitializeEx(NULL, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE))) return NULL;
    IAccPropServices *props = NULL;
    if (FAILED(CoCreateInstance(&CLSID_AccPropServices, NULL, CLSCTX_INPROC_SERVER,
            &IID_IAccPropServices, (void **)&props))) {
        CoUninitialize();
        return NULL;
    }
    return props;
}

int zt_accessible_name(void *annotations, HWND window, const WCHAR *name) {
    if (!annotations || !window) return 0;
    IAccPropServices *props = (IAccPropServices *)annotations;
    return SUCCEEDED(IAccPropServices_SetHwndPropStr(props, window, (DWORD)OBJID_CLIENT,
        CHILDID_SELF, PROPID_ACC_NAME, name));
}

void zt_accessible_clear(void *annotations, HWND window) {
    if (!annotations || !window) return;
    IAccPropServices *props = (IAccPropServices *)annotations;
    IAccPropServices_ClearHwndProps(props, window, (DWORD)OBJID_CLIENT, CHILDID_SELF, &PROPID_ACC_NAME, 1);
}

void zt_accessible_end(void *annotations) {
    if (!annotations) return;
    IAccPropServices_Release((IAccPropServices *)annotations);
    CoUninitialize();
}

int zt_accessible_name_matches(HWND window, const WCHAR *expected) {
    typedef HRESULT (WINAPI *FromWindow)(HWND, DWORD, REFIID, void **);
    typedef void (WINAPI *FreeString)(BSTR);
    HMODULE acc = LoadLibraryExW(L"oleacc.dll", NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
    if (!acc) return 0;
    HMODULE automation = LoadLibraryExW(L"oleaut32.dll", NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
    int match = 0;
    if (automation) {
        FromWindow get = (FromWindow)GetProcAddress(acc, "AccessibleObjectFromWindow");
        FreeString free_string = (FreeString)GetProcAddress(automation, "SysFreeString");
        IAccessible *object = NULL;
        if (get && free_string && SUCCEEDED(get(window, (DWORD)OBJID_CLIENT, &IID_IAccessible, (void **)&object)) && object) {
            VARIANT child = {0};
            V_VT(&child) = VT_I4;
            V_I4(&child) = CHILDID_SELF;
            BSTR name = NULL;
            if (SUCCEEDED(IAccessible_get_accName(object, child, &name)) && name)
                match = CompareStringOrdinal(name, -1, expected, -1, FALSE) == CSTR_EQUAL;
            if (name) free_string(name);
            IAccessible_Release(object);
        }
        FreeLibrary(automation);
    }
    FreeLibrary(acc);
    return match;
}
