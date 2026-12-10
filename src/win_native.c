#include "win.h"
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

LSTATUS zt_open_startup_run(int current_user, REGSAM view, HKEY *out) {
    return RegOpenKeyExW(current_user ? HKEY_CURRENT_USER : HKEY_LOCAL_MACHINE,
        L"Software\\Microsoft\\Windows\\CurrentVersion\\Run", 0, KEY_QUERY_VALUE | view, out);
}
