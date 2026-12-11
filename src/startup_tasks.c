#define COBJMACROS
#include "win.h"
#include <initguid.h>
#include <taskschd.h>

enum { MAX_FOLDERS = 128, MAX_TASKS = 768, MAX_TRIGGERS = 32, MAX_DEPTH = 12 };
typedef BSTR (WINAPI *AllocateString)(const OLECHAR *);
typedef void (WINAPI *ReleaseString)(BSTR);
typedef UINT (WINAPI *StringLength)(BSTR);

typedef struct {
    ZtStartupTask *rows;
    UINT capacity, count, folders, tasks, task_budget;
    const void *context;
    ZtStartupContinue keep_going;
    BOOL partial;
    ReleaseString release_string;
    StringLength string_length;
} StartupScan;

static BOOL continue_scan(StartupScan *scan) {
    if (!scan->keep_going || scan->keep_going(scan->context)) return TRUE;
    scan->partial = TRUE;
    return FALSE;
}

static void read_triggers(StartupScan *scan, IRegisteredTask *task, ZtStartupTask *entry) {
    ITaskDefinition *def = NULL;
    if (FAILED(IRegisteredTask_get_Definition(task, &def)) || !def) {
        scan->partial = TRUE;
        return;
    }
    ITriggerCollection *triggers = NULL;
    HRESULT result = ITaskDefinition_get_Triggers(def, &triggers);
    ITaskDefinition_Release(def);
    if (FAILED(result) || !triggers) {
        scan->partial = TRUE;
        return;
    }
    LONG count = 0;
    if (FAILED(ITriggerCollection_get_Count(triggers, &count)) || count < 0) {
        scan->partial = TRUE;
        count = 0;
    }
    if (count > MAX_TRIGGERS) {
        scan->partial = TRUE;
        count = MAX_TRIGGERS;
    }
    for (LONG i = 1; i <= count && continue_scan(scan); ++i) {
        ITrigger *trigger = NULL;
        if (FAILED(ITriggerCollection_get_Item(triggers, i, &trigger)) || !trigger) {
            scan->partial = TRUE;
            continue;
        }
        TASK_TRIGGER_TYPE2 type;
        if (SUCCEEDED(ITrigger_get_Type(trigger, &type))) {
            const UINT kind = type == TASK_TRIGGER_BOOT ? ZT_STARTUP_BOOT : type == TASK_TRIGGER_LOGON ? ZT_STARTUP_LOGON : 0;
            if (kind) {
                entry->triggers |= kind;
                VARIANT_BOOL enabled = VARIANT_FALSE;
                if (FAILED(ITrigger_get_Enabled(trigger, &enabled))) scan->partial = TRUE;
                else if (enabled != VARIANT_FALSE) entry->enabled_triggers |= kind;
            }
        } else scan->partial = TRUE;
        ITrigger_Release(trigger);
    }
    ITriggerCollection_Release(triggers);
}

static void read_task(StartupScan *scan, IRegisteredTask *task) {
    ZtStartupTask entry = {0};
    read_triggers(scan, task, &entry);
    if (!entry.triggers || !continue_scan(scan)) return;
    BSTR path = NULL;
    if (FAILED(IRegisteredTask_get_Path(task, &path)) || !path) {
        scan->partial = TRUE;
        return;
    }
    const UINT n = scan->string_length(path);
    const UINT cap = sizeof(entry.path) / sizeof(entry.path[0]);
    const UINT copy = n < cap ? n : cap - 1;
    for (UINT i = 0; i < copy; ++i) entry.path[i] = path[i];
    entry.path_truncated = n >= cap;
    scan->release_string(path);
    if (!copy || !entry.path[0]) {
        scan->partial = TRUE;
        return;
    }
    VARIANT_BOOL enabled = VARIANT_FALSE;
    entry.enabled = SUCCEEDED(IRegisteredTask_get_Enabled(task, &enabled)) ?
        (enabled != VARIANT_FALSE) : -1;
    if (entry.enabled < 0 || entry.path_truncated) scan->partial = TRUE;
    if (scan->count < scan->capacity) scan->rows[scan->count++] = entry;
    else scan->partial = TRUE;
}

static void read_tasks(StartupScan *scan, ITaskFolder *folder) {
    IRegisteredTaskCollection *list = NULL;
    if (FAILED(ITaskFolder_GetTasks(folder, 0, &list)) || !list) {
        scan->partial = TRUE;
        return;
    }
    LONG count = 0;
    if (FAILED(IRegisteredTaskCollection_get_Count(list, &count)) || count < 0) {
        scan->partial = TRUE;
        count = 0;
    }
    for (LONG i = 1; i <= count && continue_scan(scan); ++i) {
        if (scan->tasks >= scan->task_budget || scan->count >= scan->capacity) {
            scan->partial = TRUE;
            break;
        }
        ++scan->tasks;
        VARIANT index = {0};
        V_VT(&index) = VT_I4;
        V_I4(&index) = i;
        IRegisteredTask *task = NULL;
        if (SUCCEEDED(IRegisteredTaskCollection_get_Item(list, index, &task)) && task) {
            read_task(scan, task);
            IRegisteredTask_Release(task);
        } else scan->partial = TRUE;
    }
    IRegisteredTaskCollection_Release(list);
}

static void read_folder(StartupScan *scan, ITaskFolder *folder, UINT depth) {
    if (depth >= MAX_DEPTH || scan->folders >= MAX_FOLDERS || scan->tasks >= scan->task_budget || scan->count >= scan->capacity) {
        scan->partial = TRUE;
        return;
    }
    ++scan->folders;
    read_tasks(scan, folder);
    if (!continue_scan(scan)) return;
    ITaskFolderCollection *list = NULL;
    if (FAILED(ITaskFolder_GetFolders(folder, 0, &list)) || !list) {
        scan->partial = TRUE;
        return;
    }
    LONG count = 0;
    if (FAILED(ITaskFolderCollection_get_Count(list, &count)) || count < 0) {
        scan->partial = TRUE;
        count = 0;
    }
    for (LONG i = 1; i <= count && continue_scan(scan); ++i) {
        if (scan->folders >= MAX_FOLDERS || scan->tasks >= scan->task_budget || scan->count >= scan->capacity || depth + 1 >= MAX_DEPTH) {
            scan->partial = TRUE;
            break;
        }
        VARIANT index = {0};
        V_VT(&index) = VT_I4;
        V_I4(&index) = i;
        ITaskFolder *child = NULL;
        if (SUCCEEDED(ITaskFolderCollection_get_Item(list, index, &child)) && child) {
            read_folder(scan, child, depth + 1);
            ITaskFolder_Release(child);
        } else scan->partial = TRUE;
    }
    ITaskFolderCollection_Release(list);
}

int zt_startup_tasks(ZtStartupTask *out, UINT capacity, UINT task_budget, int *partial, const void *context, ZtStartupContinue keep_going) {
    if (!out || !partial || capacity == 0 || capacity > 128 || task_budget == 0 || task_budget > MAX_TASKS) return -1;
    *partial = 0;
    if (keep_going && !keep_going(context)) {
        *partial = 1;
        return 0;
    }
    HMODULE ole = LoadLibraryExW(L"oleaut32.dll", NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
    if (!ole) return -1;
    AllocateString allocate = (AllocateString)GetProcAddress(ole, "SysAllocString");
    ReleaseString release = (ReleaseString)GetProcAddress(ole, "SysFreeString");
    StringLength length = (StringLength)GetProcAddress(ole, "SysStringLen");
    int result = -1;
    HRESULT init = CoInitializeEx(NULL, COINIT_MULTITHREADED);
    if (SUCCEEDED(init)) {
        ITaskService *service = NULL;
        VARIANT none = {0};
        if (allocate && release && length && SUCCEEDED(CoCreateInstance(&CLSID_TaskScheduler, NULL,
            CLSCTX_INPROC_SERVER, &IID_ITaskService, (void **)&service)) && service) {
            if (SUCCEEDED(ITaskService_Connect(service, none, none, none, none))) {
                BSTR path = allocate(L"\\");
                ITaskFolder *root = NULL;
                if (path && SUCCEEDED(ITaskService_GetFolder(service, path, &root)) && root) {
                    StartupScan scan = {
                        .rows = out, .capacity = capacity, .task_budget = task_budget,
                        .context = context, .keep_going = keep_going, .release_string = release, .string_length = length
                    };
                    read_folder(&scan, root, 0);
                    *partial = scan.partial;
                    result = (int)scan.count;
                    ITaskFolder_Release(root);
                }
                if (path) release(path);
            }
            ITaskService_Release(service);
        }
        CoUninitialize();
    }
    FreeLibrary(ole);
    return result;
}
