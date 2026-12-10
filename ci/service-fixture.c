#ifndef UNICODE
#define UNICODE
#endif
#define _UNICODE
#define WIN32_LEAN_AND_MEAN
#include <windows.h>

static SERVICE_STATUS_HANDLE status_handle;
static HANDLE stop_event;

static DWORD WINAPI on_control(DWORD control, DWORD event_type, void *event_data, void *context) {
    (void)event_type;
    (void)event_data;
    (void)context;
    if (control == SERVICE_CONTROL_STOP) {
        SetEvent(stop_event);
        return NO_ERROR;
    }
    return ERROR_CALL_NOT_IMPLEMENTED;
}

static void WINAPI service_main(DWORD argc, LPWSTR *argv) {
    if (argc < 1) return;
    stop_event = CreateEventW(NULL, TRUE, FALSE, NULL);
    if (!stop_event) return;
    status_handle = RegisterServiceCtrlHandlerExW(argv[0], on_control, NULL);
    if (status_handle) {
        SERVICE_STATUS status = {SERVICE_WIN32_OWN_PROCESS, SERVICE_RUNNING, SERVICE_ACCEPT_STOP, NO_ERROR, 0, 0, 0};
        SetServiceStatus(status_handle, &status);
        WaitForSingleObject(stop_event, 45000);
        status.dwCurrentState = SERVICE_STOPPED;
        status.dwControlsAccepted = 0;
        SetServiceStatus(status_handle, &status);
    }
    CloseHandle(stop_event);
}

int wmain(int argc, wchar_t **argv) {
    if (argc != 2) return 1;
    SERVICE_TABLE_ENTRYW entries[] = {{argv[1], service_main}, {NULL, NULL}};
    return StartServiceCtrlDispatcherW(entries) ? 0 : 2;
}
