#define UNICODE
#define _UNICODE
#define _WIN32_WINNT 0x0A00
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <commctrl.h>
#include <tlhelp32.h>
#include <psapi.h>

/* Evaluate unsigned notification constants in the Windows headers. */
enum { ZT_DISPLAY = LVN_GETDISPINFOW, ZT_COLUMN = LVN_COLUMNCLICK, ZT_DOUBLECLICK = NM_DBLCLK };
