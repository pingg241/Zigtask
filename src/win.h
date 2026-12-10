#define UNICODE
#define _UNICODE
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#define WIN32_LEAN_AND_MEAN
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <winver.h>
#include <winioctl.h>
#include <appmodel.h>
#include <commctrl.h>
#include <tlhelp32.h>
#include <psapi.h>
#include <pdh.h>
#include <pdhmsg.h>
#include <wtsapi32.h>
#include <winsvc.h>
#include <iphlpapi.h>
#include <restartmanager.h>
#include <dwmapi.h>
#include <shlobj.h>
#include <shellapi.h>
#include <shlobj.h>

/* Evaluate unsigned notification constants in the Windows headers. */
enum { ZT_DISPLAY = LVN_GETDISPINFOW, ZT_COLUMN = LVN_COLUMNCLICK, ZT_DOUBLECLICK = NM_DBLCLK };

/* Translate-C cannot lay out the SDK's network bitfields. */
typedef int (*ZtVisitInterface)(void *context, UINT64 luid, const WCHAR *alias, UINT64 received, UINT64 sent, UINT64 receive_link, UINT64 transmit_link);
int zt_visit_interfaces(void *context, ZtVisitInterface visit);
int zt_adapter_addresses(UINT64 luid, WCHAR *ipv4, DWORD v4_capacity, WCHAR *ipv6, DWORD v6_capacity);
int zt_test_loopback_luid(UINT64 *out);

typedef struct {
    UINT64 luid;
    UINT64 dedicated_video;
    UINT64 dedicated_system;
    UINT64 shared_system;
    int software;
    WCHAR description[128];
} ZtGpuAdapter;

/* Returns -1 on failure, otherwise the number of adapter descriptions filled. */
int zt_gpu_adapters(ZtGpuAdapter *out, UINT capacity, int *truncated);

enum { ZT_STARTUP_BOOT = 1, ZT_STARTUP_LOGON = 2 };
typedef struct {
    unsigned triggers;
    unsigned enabled_triggers;
    int enabled;
    int path_truncated;
    WCHAR path[256];
} ZtStartupTask;

/* Scans visible local tasks only. No task registration, execution or changes. */
typedef int (*ZtStartupContinue)(const void *context);
int zt_startup_tasks(ZtStartupTask *out, UINT capacity, UINT task_budget, int *partial, const void *context, ZtStartupContinue keep_going);


/* Registry predefined handles are tagged values rather than aligned pointers. */
HKEY zt_current_user_key(void);
LSTATUS zt_open_startup_key(int current_user, int one_time, REGSAM view, HKEY *out);

/* Keep the common dialog SDK struct on the C side. */
int zt_choose_executable(HWND owner, WCHAR *out, DWORD capacity);
int zt_choose_arguments(HWND owner, WCHAR *out, DWORD capacity);
int zt_argument_template_valid(HWND owner);
void zt_fill_affinity_template(WORD *out);
int zt_show_readonly_details(HWND owner, const WCHAR *title, const WCHAR *text);
int zt_test_readonly_details(HWND owner, const WCHAR *text, DWORD length);
typedef int (*ZtLiveTextRead)(void *context, WCHAR *text, DWORD capacity);
int zt_show_live_text(HWND owner, const WCHAR *title, void *context, ZtLiveTextRead read);
int zt_test_live_text(HWND owner, void *context, ZtLiveTextRead read);

/* HWND_TOPMOST/NOTOPMOST are Win32 insertion tokens, not pointers. */
int zt_set_topmost(HWND window, int enabled);
int zt_open_startup_settings(HWND window);


/* Native MSAA annotations for named controls; no global settings changes. */
void *zt_accessible_begin(void);
int zt_accessible_name(void *annotations, HWND window, const WCHAR *name);
void zt_accessible_clear(void *annotations, HWND window);
void zt_accessible_end(void *annotations);
int zt_accessible_name_matches(HWND window, const WCHAR *expected);
