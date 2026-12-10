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
