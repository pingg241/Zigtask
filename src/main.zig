const std = @import("std");
const win = @import("win.zig");
const c = win.c;
const w = win.wide;
const sampler = @import("sample.zig");
const model = @import("model.zig");
const view = @import("view.zig");
const menus = @import("window_menu.zig");
const view_layout = @import("view_layout.zig");
const inventory_text = @import("inventory_text.zig");
const inventory_order = @import("inventory_order.zig");
const series = @import("history.zig");
const memory_stats = @import("memory_stats.zig");
const launch = @import("launch.zig");
const performance = @import("performance.zig");
const throughput = @import("throughput.zig");
const cpu_fallback = @import("cpu_fallback.zig");
const devices = @import("devices.zig");
const gpu_model = @import("gpu_model.zig");
const device_history = @import("device_history.zig");
const rates = @import("rates.zig");
const session_model = @import("session_model.zig");
const sessions = @import("sessions.zig");
const startup_model = @import("startup_model.zig");
const startup = @import("startup.zig");
const service_model = @import("service_model.zig");
const services = @import("services.zig");
const process_actions = @import("process_actions.zig");
const app_model = @import("app_model.zig");
const app_history_report = @import("app_history_report.zig");
const applications = @import("apps.zig");
const endpoint_model = @import("endpoint_model.zig");
const clipboard_table = @import("clipboard_table.zig");
const ui_timing = @import("ui_timing.zig");
const endpoints = @import("endpoints.zig");
const file_usage_model = @import("file_usage_model.zig");
const file_usage = @import("file_usage.zig");
const image_location = @import("image_location.zig");
const file_version = @import("file_version.zig");
const process_io = @import("process_io.zig");
const task_launcher = @import("task_launcher.zig");
const topology = @import("topology.zig");
const disk_metadata = @import("disk_metadata.zig");
const gpu_inventory = @import("gpu_inventory.zig");
const scheduled_startup = @import("scheduled_startup.zig");
const native_job = @import("native_job.zig");
const thread_inventory = @import("thread_inventory.zig");
const integrity_model = @import("integrity_model.zig");
const affinity_dialog = @import("affinity_dialog.zig");
const core_model = @import("core_model.zig");
const core_sampler = @import("cores.zig");
const process_tree = @import("process_tree.zig");
const tree_action = @import("tree_action_model.zig");
const alloc = std.heap.page_allocator;
const ready = c.WM_APP + 1;
const gpu_info_ready = c.WM_APP + 2;
const startup_scan_ready = c.WM_APP + 3;
const service_control_ready = c.WM_APP + 4;
const process_inspection_ready = c.WM_APP + 5;
const process_tree_control_ready = c.WM_APP + 6;
const list_id = 101;
const search_id = 102;
const detail_id = 103;
const end_id = 1141;
const processes_id = 104;
const performance_id = 105;
const devices_id = 106;
const device_list_id = 107;
const users_id = 108;
const users_list_id = 109;
const startup_id = 110;
const startup_list_id = 111;
const services_id = 112;
const services_list_id = 113;
const services_filter_id = 114;
const apps_id = 115;
const apps_list_id = 116;
const net_id = 117;
const net_list_id = 118;
const file_id = 119;
const file_list_id = 120;
const file_edit_id = 121;
const file_inspect_id = 122;
const run_task_id = 123;
const tree_id = 124;
const priority_id = 125;
const eco_id = 128;
const device_track_id = 129;
const gpu_id = 130;
const gpu_list_id = 131;
const gpu_memory_list_id = 132;
const app_group_id = 133;
const startup_filter_id = 134;
const startup_settings_id = 135;
const net_pid_id = 136;
const affinity_id = 137;
const device_details_id = 138;
const app_background_id = 139;
const gpu_info_id = 140;
const startup_scan_id = 141;
const app_history_reset_id = 142;
const app_filter_id = 143;
const app_recent_history_id = 144;
const Refresh = menus.Refresh;
const sample_timer = menus.sample_timer;
const topmost_id = menus.topmost_id;
const column_command = menus.column_command;
const cores_id = 126;
const cores_list_id = 127;
const ServiceTarget = struct { id: model.Identity, before_revision: u64 };
const Page = enum { processes, performance, devices, users, startup, services, applications, endpoints, file_usage, cores, gpu_engines };
const graph_class = w("ZigtaskPerformance");
const history_fixture_class = w("ZigtaskOwnedHistoryFixture");
const DeviceKey = union(enum) { disk: u32, adapter: u64 };
const AdapterReading = struct { v4: [16]u16 = undefined, v6: [46]u16 = undefined };
const DeviceReading = union(enum) { disk: disk_metadata.Details, adapter: ?AdapterReading };
const view_prefs = @import("view_prefs.zig");
const PrefsStore = @import("view_prefs_store.zig").Store;
const Column = view.Column;

fn NotifyUi(comptime message: c.UINT) type {
    return struct {
        pub const Owner = c.HWND;
        pub fn ready(owner: Owner) void {
            _ = c.PostMessageW(owner, message, 0, 0);
        }
    };
}

const StartupScan = native_job.Job(struct {
    table: scheduled_startup.Table = .{},
    budget: u32 = 768,

    pub fn run(self: *@This(), canceled: *const std.atomic.Value(bool)) void {
        self.table.collect(self.budget, canceled);
    }
}, NotifyUi(startup_scan_ready));

const ServiceControl = native_job.Job(struct {
    key: ServiceKey,
    action: services.ControlAction,
    phase: enum { prepare, submit } = .prepare,
    plan: ?services.ControlPlan = null,
    failure: ?services.ControlError = null,

    pub fn run(self: *@This(), canceled: *const std.atomic.Value(bool)) void {
        if (canceled.load(.acquire)) return;
        switch (self.phase) {
            .prepare => {
                self.plan = services.ControlPlan.prepare(self.key.get(), self.action) catch |err| blk: {
                    self.failure = err;
                    break :blk null;
                };
            },
            .submit => if (self.plan) |*plan| {
                plan.run() catch |err| {
                    self.failure = err;
                };
            },
        }
    }

    pub fn deinit(self: *@This()) void {
        if (self.plan) |*plan| plan.deinit();
    }
}, NotifyUi(service_control_ready));

const ProcessInspectionKind = union(enum) { details: sampler.Row, threads: model.Identity };
const ProcessInspection = native_job.Job(struct {
    kind: ProcessInspectionKind,
    report: ?[:0]u16 = null,

    pub fn run(self: *@This(), canceled: *const std.atomic.Value(bool)) void {
        if (canceled.load(.acquire)) return;
        self.report = switch (self.kind) {
            .details => |*row| processDetailsText(row) catch null,
            .threads => |id| blk: {
                var table: thread_inventory.Inventory = .{};
                table.collect(id, canceled);
                break :blk table.text(alloc) catch null;
            },
        };
    }

    pub fn deinit(self: *@This()) void {
        if (self.report) |report| alloc.free(report);
    }
}, NotifyUi(process_inspection_ready));

const TreeControl = native_job.Job(struct {
    const Failure = tree_action.Error || process_actions.TreeTermination.Error;
    root: model.Identity,
    prepared: ?process_actions.TreeTermination = null,
    submitted: ?process_actions.TreeTermination.Submitted = null,
    failure: ?Failure = null,

    pub fn run(self: *@This(), canceled: *const std.atomic.Value(bool)) void {
        if (canceled.load(.acquire)) return;
        const fresh = process_actions.captureTree(alloc, self.root) catch |err| {
            self.failure = err;
            return;
        };
        if (canceled.load(.acquire)) return;
        if (self.prepared) |*prepared| {
            self.submitted = prepared.submit(fresh, canceled) catch |err| blk: {
                self.failure = err;
                break :blk null;
            };
        } else self.prepared = process_actions.TreeTermination.prepare(fresh, true) catch |err| blk: {
            self.failure = err;
            break :blk null;
        };
    }

    pub fn deinit(self: *@This()) void {
        if (self.prepared) |*prepared| prepared.deinit();
    }
}, NotifyUi(process_tree_control_ready));

const OptionalProcessFields = packed struct(u8) {
    handles: bool = false,
    io: bool = false,
    architecture: bool = false,
    elevated: bool = false,
    reserved: u4 = 0,
};

const App = struct {
    window: c.HWND = null,
    window_menus: menus.Handles = .{},
    process_column_widths: [Column.count]i32 = Column.widths,
    refresh_mode: Refresh = .normal,
    pause_minimized: bool = false,
    last_running_speed: view_prefs.Speed = .normal,
    remember_view: bool = false,
    prefs_store: ?PrefsStore = null,
    minimized: bool = false,
    timer_ready: bool = false,
    timer_period: ?u32 = null,
    list: c.HWND = null,
    edit: c.HWND = null,
    label: c.HWND = null,
    summary: c.HWND = null,
    run_task: c.HWND = null,
    detail: c.HWND = null,
    tree_toggle: c.HWND = null,
    show_tree: bool = false,
    tree_nodes: [sampler.limit]process_tree.Node = undefined,
    tree_enabled_rows: [sampler.limit]bool = undefined,
    tree_depth: [sampler.limit]u16 = undefined,
    tree: process_tree.Tree(sampler.limit) = .{},
    tree_layout_valid: bool = false,
    end_task: c.HWND = null,
    priority: c.HWND = null,
    eco: c.HWND = null,
    affinity: c.HWND = null,
    allow_eco: bool = false,
    allow_affinity: bool = false,
    allow_service_start: bool = false,
    allow_service_stop: bool = false,
    allow_service_restart: bool = false,
    service_control: ?*ServiceControl = null,
    process_inspection: ?*ProcessInspection = null,
    allow_priority: bool = false,
    allow_end_task: bool = false,
    allow_end_tree: bool = false,
    tree_control: ?*TreeControl = null,
    processes_tab: c.HWND = null,
    performance_tab: c.HWND = null,
    devices_tab: c.HWND = null,
    device_list: c.HWND = null,
    device_summary: c.HWND = null,
    device_details_button: c.HWND = null,
    device_request: ?DeviceKey = null,
    device_work: ?DeviceKey = null,
    device_result: ?DeviceReading = null,
    device_details: ?struct { key: DeviceKey, result: DeviceReading } = null,
    device_pending: ?DeviceKey = null,
    device_track_button: c.HWND = null,
    device_graph: c.HWND = null,
    device_track: device_history.Track = .{},
    device_graph_painted: bool = false,
    graph_high_contrast: bool = false,
    accessibility: ?*anyopaque = null,
    users_tab: c.HWND = null,
    users_list: c.HWND = null,
    user_indexes: [session_model.Table.limit]u16 = undefined,
    user_visible: usize = 0,
    user_sort: ?inventory_order.UserSort = null,
    users_summary: c.HWND = null,
    startup_tab: c.HWND = null,
    startup_list: c.HWND = null,
    startup_summary: c.HWND = null,
    startup_filter: c.HWND = null,
    startup_settings: c.HWND = null,
    startup_scan_button: c.HWND = null,
    startup_scan: ?*StartupScan = null,
    startup_visible: usize = 0,
    startup_sort: ?inventory_order.StartupSort = null,
    startup_index: [startup_model.Table.limit]u16 = undefined,
    services_tab: c.HWND = null,
    services_list: c.HWND = null,
    services_summary: c.HWND = null,
    apps_tab: c.HWND = null,
    apps_list: c.HWND = null,
    apps_summary: c.HWND = null,
    net_tab: c.HWND = null,
    net_list: c.HWND = null,
    net_summary: c.HWND = null,
    net_pid_label: c.HWND = null,
    net_pid_edit: c.HWND = null,
    net_filter: endpoint_model.Filter = .all,
    net_target: union(enum) { manual, followed: model.Identity, ended } = .manual,
    net_visible: usize = 0,
    net_captured_at: [2]u64 = .{ 0, 0 },
    net_indices: [endpoint_model.Table.limit]u16 = undefined,
    file_tab: c.HWND = null,
    file_list: c.HWND = null,
    file_summary: c.HWND = null,
    file_edit: c.HWND = null,
    file_inspect: c.HWND = null,
    file_generation: u64 = 0,
    file_staged: [1024]u16 = undefined,
    file_staged_len: usize = 0,
    file_requested: bool = false,
    file_pending: bool = false,
    file_problem: bool = false,
    file_input_issue: enum { none, one_file, too_long, unavailable } = .none,
    file_work: [1024]u16 = undefined,
    file_work_len: usize = 0,
    file_work_revision: u64 = 0,
    file_revisions: [2]u64 = .{ 0, 0 },
    file_rows: [2]file_usage_model.Result = .{ .{}, .{} },
    wants_net: std.atomic.Value(bool) = .init(false),
    net_rows: [2]endpoint_model.Table = .{ .{}, .{} },
    wants_apps: std.atomic.Value(bool) = .init(false),
    group_apps: std.atomic.Value(bool) = .init(false),
    app_group_button: c.HWND = null,
    app_filter: c.HWND = null,
    app_recent_history_button: c.HWND = null,
    recent_history_requested: bool = false,
    recent_history_work: ?u32 = null,
    recent_history_result: ?[:0]u16 = null,
    smoke_recent_requested: bool = false,
    smoke_history_fixture: ?c.PROCESS_INFORMATION = null,
    smoke_history_fixture_closed: bool = false,
    smoke_history_fixture_seen: bool = false,
    smoke_recent_ok: ?bool = null,
    app_background_button: c.HWND = null,
    app_history_reset_button: c.HWND = null,
    app_history_generation: std.atomic.Value(u32) = .init(0),
    app_history_versions: [2]u32 = .{ 0, 0 },
    app_background: std.atomic.Value(bool) = .init(false),
    app_capture: [2]app_model.Capture = .{ .off, .off },
    smoke_apps_explicit: std.atomic.Value(bool) = .init(false),
    smoke_background_wait: bool = false,
    smoke_background_result: ?bool = null,
    app_rows: [2]app_model.Table = .{ .{}, .{} },
    app_indices: [app_model.Table.limit]u16 = undefined,
    app_visible: usize = 0,
    app_sort: ?inventory_order.AppSort = null,
    services_filter: c.HWND = null,
    service_index: [service_model.Table.limit]u16 = undefined,
    service_visible: usize = 0,
    service_sort: ?inventory_order.ServiceSort = null,
    service_target: ?ServiceTarget = null,
    services_active: std.atomic.Value(bool) = .init(false),
    services_requested: std.atomic.Value(bool) = .init(false),
    services_revision: [2]u64 = .{ 0, 0 },
    // Lazily allocated by the UI while the worker is idle and retained until join.
    service_rows: ?*[2]service_model.Table = null,
    startup_requested: std.atomic.Value(bool) = .init(false),
    startup_rows: [2]startup_model.Table = .{ .{}, .{} },
    startup_revisions: [2]u64 = .{ 0, 0 },
    wants_users: std.atomic.Value(bool) = .init(false),
    process_fields: std.atomic.Value(u8) = .init(0),
    wants_scoped_sessions: std.atomic.Value(bool) = .init(false),
    session_scope: ?session_model.Scope = null,
    user_rows: [2]session_model.Table = .{ .{}, .{} },
    graph: c.HWND = null,
    system: c.HWND = null,
    topology_summary: c.HWND = null,
    cpu_topology: ?topology.Reading = null,
    memory_summary: c.HWND = null,
    memory_readings: [2]?memory_stats.Bytes = .{ null, null },
    wants_performance: std.atomic.Value(bool) = .init(false),
    page: Page = .processes,
    history: series.History = .{},
    cpu_count: u32 = 0,
    cores_tab: c.HWND = null,
    cores_list: c.HWND = null,
    cores_summary: c.HWND = null,
    gpu_tab: c.HWND = null,
    gpu_list: c.HWND = null,
    gpu_summary: c.HWND = null,
    gpu_memory_list: c.HWND = null,
    gpu_memory_summary: c.HWND = null,
    gpu_info_button: c.HWND = null,
    gpu_info_requested: bool = false,
    gpu_info_work: bool = false,
    gpu_focus: ?model.Identity = null,
    gpu_work_focus: ?model.Identity = null,
    gpu_info_busy: bool = false,
    gpu_info_result_ready: bool = false,
    gpu_info_discard: bool = false,
    gpu_info_rows: gpu_inventory.Inventory = .{},
    wants_gpu: std.atomic.Value(bool) = .init(false),
    wants_disk_detail: std.atomic.Value(bool) = .init(false),
    gpu_rows: [2]gpu_model.Table = .{ .{}, .{} },
    wants_cores: std.atomic.Value(bool) = .init(false),
    core_rows: [2]core_model.Table = .{ .{}, .{} },
    io: [2]throughput.Reading = .{ .{}, .{} },
    device_rows: [2]devices.Table = .{ .{}, .{} },
    graph_painted: bool = false,
    font: c.HFONT = null,
    dpi: u32 = 96,
    snapshots: [2]sampler.Snapshot = .{ .{}, .{} },
    front: u1 = 0,
    order: std.ArrayList(u16) = .empty,
    sort: view.Sort = .{},
    wake: c.HANDLE = null,
    stopping: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    completed: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    busy: bool = false,
    smoke: bool = false,
    observations: usize = 0,
    smoke_deadline: u64 = 0,
    smoke_dispatch_active: bool = false,
    smoke_suite_started: bool = false,
    smoke_history_baseline: enum { not_requested, waiting, verified, failed } = .not_requested,
    smoke_waiting_to_close: bool = false,
    smoke_gpu_requested: bool = false,
    smoke_io_written: ?struct { tick: u64, counter: u64 } = null,
    smoke_io_measured: ?bool = null,
    smoke_io_attempts: u8 = 0,
    smoke_gpu_viewer_ready: bool = false,
    smoke_scheduled_requested: bool = false,
    smoke_service_was_lazy: bool = false,
    smoke_scheduled_done: bool = false,
    smoke_scheduled_rows: ?usize = null,
    passed: bool = false,
};
// Keep the fixed-capacity backing buffers out of the on-disk image.
var app: App = undefined;

fn initApp() void {
    // Whole-struct assignment materializes a large read-only template in PE.
    // Load the same defaults field by field before the window or worker starts.
    const shape = @typeInfo(App).@"struct";
    inline for (shape.field_names, shape.field_types, shape.field_attrs) |field, Field, attrs| {
        @field(app, field) = attrs.defaultValue(Field).?;
    }
}

fn snapshot() *sampler.Snapshot {
    return &app.snapshots[app.front];
}

fn worker() void {
    var collector: throughput.Sampler = .{};
    defer collector.deinit(alloc);
    var pid_order: std.ArrayList(u64) = .empty;
    defer pid_order.deinit(alloc);
    var cpu_query: cpu_fallback.Sampler = .{};
    var architecture_query: ?sampler.ArchitectureQuery = null;
    defer cpu_query.close();
    var service_reader: services.Sampler = .{};
    defer service_reader.deinit(alloc);
    var next_services: u64 = 0;
    var app_history: app_model.History = .{};
    var grouped_history: app_model.GroupHistory = .{};
    var group_stamp: ?u64 = null;
    var apps_stamp: ?u64 = null;
    var app_history_generation: u32 = 0;
    var endpoint_sampler: endpoints.Sampler = .{};
    defer endpoint_sampler.deinit(alloc);
    var core_reader: core_sampler.Sampler = .{};
    defer core_reader.deinit(alloc);
    while (true) {
        if (c.WaitForSingleObject(app.wake, c.INFINITE) != c.WAIT_OBJECT_0) return;
        if (app.stopping.load(.acquire)) return;
        const back = &app.snapshots[app.front ^ 1];
        const include_users = app.smoke or app.wants_users.load(.acquire);
        const requested = optionalProcessFields();
        const load_architecture = app.smoke or requested.architecture;
        if (load_architecture and architecture_query == null) architecture_query = sampler.ArchitectureQuery.load();
        const fields: sampler.Fields = .{
            .sessions = include_users or app.wants_scoped_sessions.load(.acquire),
            .handles = app.smoke or requested.handles,
            .io = app.smoke or requested.io,
            .architecture = if (load_architecture) architecture_query else null,
            .elevated = app.smoke or requested.elevated,
        };
        const ok = if (back.collect(snapshot(), alloc, &cpu_query, &pid_order, fields)) |_| true else |_| false;
        const gp = &app.gpu_rows[app.front ^ 1];
        const include_gpu = app.smoke or app.wants_gpu.load(.acquire);
        if (!include_gpu) {
            gp.count = 0;
            gp.memory.count = 0;
        }
        app.io[app.front ^ 1] = collector.collect(alloc, &app.device_rows[app.front ^ 1], if (include_gpu) gp else null, app.gpu_work_focus, app.smoke or app.wants_disk_detail.load(.acquire));
        app.memory_readings[app.front ^ 1] = if (app.smoke or app.wants_performance.load(.acquire))
            sampleSystemMemory()
        else
            null;
        const users = &app.user_rows[app.front ^ 1];
        if (include_users and ok) {
            sessions.collect(users);
            for (back.rows.items) |*row| {
                if (row.session) |id| users.addProcess(id, .{
                    .work = row.work_delta,
                    .memory = if (row.memory) |m| .{ .working_set = m.working_set, .private_commit = m.private_commit } else null,
                });
            }
        } else users.* = .{};
        const startup_list = &app.startup_rows[app.front ^ 1];
        const previous_startup = &app.startup_rows[app.front];
        if (app.startup_requested.swap(false, .acq_rel) or (app.smoke and previous_startup.queried == 0)) {
            startup.collect(startup_list);
            app.startup_revisions[app.front ^ 1] = app.startup_revisions[app.front] +% 1;
        } else if (app.startup_revisions[app.front ^ 1] != app.startup_revisions[app.front]) {
            startup_list.count = previous_startup.count;
            startup_list.queried = previous_startup.queried;
            startup_list.unavailable = previous_startup.unavailable;
            startup_list.truncated = previous_startup.truncated;
            @memcpy(startup_list.rows[0..startup_list.count], previous_startup.items());
            app.startup_revisions[app.front ^ 1] = app.startup_revisions[app.front];
        }
        const back_index = app.front ^ 1;
        if (app.service_rows) |rows| {
            const service_now = c.GetTickCount64();
            if (app.services_requested.swap(false, .acq_rel) or
                (app.services_active.load(.acquire) and service_now >= next_services) or
                (app.smoke and !rows[app.front].queried))
            {
                service_reader.collect(alloc, &rows[back_index]);
                app.services_revision[back_index] = app.services_revision[app.front] +% 1;
                next_services = service_now +| 3000;
            } else if (app.services_revision[back_index] != app.services_revision[app.front]) {
                rows[back_index].copy(&rows[app.front]);
                app.services_revision[back_index] = app.services_revision[app.front];
            }
        }
        const history_generation = app.app_history_generation.load(.acquire);
        if (history_generation != app_history_generation) {
            app_history = .{};
            grouped_history = .{};
            apps_stamp = null;
            group_stamp = null;
            app_history_generation = history_generation;
        }
        app.app_history_versions[back_index] = app_history_generation;
        const groups = &app.app_rows[back_index];
        const capture = app_model.captureMode(app.wants_apps.load(.acquire), app.app_background.load(.acquire), app.smoke and !app.smoke_apps_explicit.load(.acquire));
        app.app_capture[back_index] = if (ok) capture else .off;
        if (ok and capture != .off) {
            const group = app.smoke or app.group_apps.load(.acquire);
            applications.collect(groups, back, app.window, group);
            const stamp = c.GetTickCount64();
            const continuous = group and if (group_stamp) |previous| stamp > previous and
                stamp - previous <= app_model.GroupHistory.join_limit_ms else false;
            const process_continuous = if (apps_stamp) |previous| stamp > previous and
                stamp - previous <= app_model.GroupHistory.join_limit_ms else false;
            app_history.prune(stamp);
            for (groups.rows[0..groups.count]) |*entry| {
                const process_row = back.lookup(entry.identity.pid) orelse continue;
                const previous = if (process_continuous) apps_stamp else null;
                entry.totals = app_history.recordNamed(entry.identity, entry.process.get(), stamp, previous, process_row.work_delta, entry.memory);
                if (continuous) entry.observed_group_delta = app_model.observedGroupWork(&app.app_rows[app.front], entry, process_row.work_delta);
            }
            if (group) {
                groups.group();
                grouped_history.prune(stamp);
                for (groups.groups[0..groups.group_count]) |*entry| {
                    const key = groups.rows[entry.first].app_id.get();
                    if (key.len > 0) entry.totals = grouped_history.record(key, stamp, entry.observed_delta, entry.memory);
                }
            }
            group_stamp = if (group and !groups.unavailable) stamp else null;
            apps_stamp = if (groups.unavailable) null else stamp;
        } else {
            group_stamp = null;
            apps_stamp = null;
            groups.count = 0;
            groups.queried = false;
            groups.grouped = false;
            groups.group_count = 0;
            groups.unavailable = false;
            groups.truncated = false;
        }
        if (app.recent_history_work) |version| {
            if (version == history_generation)
                app.recent_history_result = app_history_report.render(alloc, &app_history, c.GetTickCount64()) catch null;
        }
        const net = &app.net_rows[back_index];
        if (ok and (app.smoke or app.wants_net.load(.acquire))) {
            var captured: c.FILETIME = undefined;
            c.GetSystemTimePreciseAsFileTime(&captured);
            app.net_captured_at[back_index] = win.ticks(captured);
            endpoint_sampler.collect(alloc, net);
        } else {
            app.net_captured_at[back_index] = 0;
            net.count = 0;
            net.queried = 0;
            net.unavailable = 0;
            net.truncated = false;
        }
        if (ok and app.file_work_len > 0) {
            file_usage.inspect(app.file_work[0..app.file_work_len :0], &app.file_rows[back_index]);
            app.file_revisions[back_index] = app.file_work_revision;
        } else if (app.file_revisions[back_index] != app.file_revisions[app.front]) {
            app.file_rows[back_index].copy(&app.file_rows[app.front]);
            app.file_revisions[back_index] = app.file_revisions[app.front];
        }
        const core_table = &app.core_rows[back_index];
        if (ok and (app.smoke or app.wants_cores.load(.acquire))) core_reader.collect(alloc, core_table) else {
            core_table.count = 0;
            core_table.state = .initial;
            core_table.truncated = false;
            if (core_reader.query != null) core_reader.close();
        }
        app.device_result = if (app.device_work) |key| switch (key) {
            .disk => |number| .{ .disk = disk_metadata.details(number) },
            .adapter => |luid| .{ .adapter = queryAdapter(luid) },
        } else null;
        if (app.gpu_info_work) app.gpu_info_rows.read();
        app.completed.store(true, .release);
        if (c.PostMessageW(app.window, ready, @intFromBool(ok), 0) == 0) return;
    }
}

fn request() void {
    if (!app.busy) {
        if (app.service_rows == null and app.services_requested.load(.acquire)) {
            app.service_rows = alloc.create([2]service_model.Table) catch null;
            if (app.service_rows) |rows| {
                for (rows) |*table| {
                    table.count = 0;
                    table.queried = false;
                    table.unavailable = false;
                    table.truncated = false;
                }
                if (app.smoke) smokeLog("Native service inventory buffers allocated on first sampling request\r\n");
            } else {
                app.services_requested.store(false, .release);
                if (app.page == .services)
                    _ = c.SetWindowTextW(app.services_summary, w("Not enough memory to read services. Press F5 to retry."));
            }
        }
        app.busy = true;
        app.file_work_len = 0;
        app.recent_history_work = if (app.recent_history_requested) app.app_history_generation.load(.acquire) else null;
        app.recent_history_requested = false;
        app.device_work = app.device_request;
        app.device_request = null;
        app.gpu_info_work = app.gpu_info_requested;
        app.gpu_work_focus = if (app.page == .gpu_engines) app.gpu_focus else null;
        app.gpu_info_requested = false;
        if (app.file_requested) {
            app.file_work_len = app.file_staged_len;
            @memcpy(app.file_work[0 .. app.file_work_len + 1], app.file_staged[0 .. app.file_work_len + 1]);
            app.file_work_revision = app.file_generation;
            app.file_requested = false;
        }
        _ = c.SetEvent(app.wake);
    }
}

fn child(class: [*:0]const u16, title: [*:0]const u16, style: u32, id: usize) !c.HWND {
    return c.CreateWindowExW(0, class, title, @as(u32, c.WS_VISIBLE) | @as(u32, c.WS_CHILD) | style, 0, 0, 1, 1, app.window, @ptrFromInt(id), null, null) orelse error.ControlFailed;
}

fn px(dip: i32) i32 {
    return c.MulDiv(dip, @intCast(app.dpi), 96);
}

const minimum_client_width = 450;
const minimum_client_height = 390;
const main_window_style = c.WS_OVERLAPPEDWINDOW;

fn minimumDeskWindow(dpi: u32) ?c.POINT {
    if (dpi == 0) return null;
    // Reserve the page area in DIPs plus the native title, menu and frame.
    var rect: c.RECT = .{
        .left = 0,
        .top = 0,
        .right = c.MulDiv(minimum_client_width, @intCast(dpi), 96),
        .bottom = c.MulDiv(minimum_client_height, @intCast(dpi), 96),
    };
    if (c.AdjustWindowRectExForDpi(&rect, main_window_style, 1, 0, dpi) == 0) return null;
    return .{ .x = rect.right - rect.left, .y = rect.bottom - rect.top };
}

fn keepInitialWindowUsable() void {
    const minimum = minimumDeskWindow(app.dpi) orelse return;
    var actual: c.RECT = undefined;
    if (c.GetWindowRect(app.window, &actual) == 0) return;
    const width = actual.right - actual.left;
    const height = actual.bottom - actual.top;
    if (width >= minimum.x and height >= minimum.y) return;
    _ = c.SetWindowPos(app.window, null, 0, 0, @max(width, minimum.x), @max(height, minimum.y), c.SWP_NOMOVE | c.SWP_NOZORDER | c.SWP_NOACTIVATE);
}

fn move(h: c.HWND, x: i32, y: i32, width: i32, height: i32) void {
    if (h != null) _ = c.MoveWindow(h, x, y, @max(1, width), @max(1, height), 1);
}

fn layout() void {
    if (app.list == null) return;
    var r: c.RECT = undefined;
    if (c.GetClientRect(app.window, &r) == 0) return;
    const width = r.right;
    const gap = px(12);
    const body_width = width - 2 * gap;
    move(app.summary, gap, gap, body_width - px(111), px(25));
    move(app.run_task, width - px(116), gap, px(104), px(28));

    var navigation = view_layout.Navigation.init(width, gap, px(42), px(37), px(8));
    const buttons = [_]c.HWND{ app.processes_tab, app.performance_tab, app.devices_tab, app.users_tab, app.startup_tab, app.services_tab, app.apps_tab, app.net_tab, app.file_tab, app.cores_tab, app.gpu_tab };
    for (buttons, [_]i32{ 96, 110, 96, 96, 104, 100, 109, 102, 96, 108, 112 }) |button, dips| {
        const p = navigation.button(px(dips));
        move(button, p.x, p.y, p.width, px(29));
    }
    const shift = navigation.bodyShift();
    const extra: i32 = if (app.allow_end_task or app.allow_priority or app.allow_eco or app.allow_affinity) 104 else 0;
    move(app.label, gap, px(86) + shift, px(54), px(24));
    move(app.edit, px(68), px(81) + shift, width - px(266 + extra), px(28));
    move(app.tree_toggle, width - px(183 + extra), px(80) + shift, px(68), px(30));
    move(app.detail, width - px(108 + extra), px(80) + shift, px(96), px(30));
    move(app.end_task, width - px(108), px(80) + shift, px(96), px(30));
    move(app.priority, width - px(108), px(80) + shift, px(96), px(30));
    move(app.eco, width - px(108), px(80) + shift, px(96), px(30));
    move(app.affinity, width - px(108), px(80) + shift, px(96), px(30));

    for ([_]c.HWND{ app.system, app.users_summary, app.startup_summary, app.cores_summary, app.gpu_summary }) |label|
        move(label, gap, px(84) + shift, body_width, px(28));
    move(app.apps_summary, gap, px(82) + shift, body_width, px(23));
    move(app.app_filter, gap, px(106) + shift, body_width - px(125), px(26));
    move(app.app_recent_history_button, width - gap - px(117), px(105) + shift, px(117), px(27));
    move(app.app_group_button, gap, px(138) + shift, px(155), px(24));
    move(app.app_background_button, gap + px(160), px(138) + shift, body_width - px(277), px(24));
    move(app.app_history_reset_button, width - gap - px(110), px(136) + shift, px(110), px(27));
    const search_inline = width >= px(550);
    const net_pid_width = px(125);
    const net_pid_x = if (search_inline) width - px(138) else gap + px(42);
    const net_pid_y = px(if (search_inline) 81 else 106) + shift;
    move(app.net_summary, gap, px(84) + shift, if (search_inline) width - px(193) else body_width, px(25));
    move(app.net_pid_label, net_pid_x - px(42), net_pid_y + px(3), px(40), px(22));
    move(app.net_pid_edit, net_pid_x, net_pid_y, net_pid_width, px(26));
    if (search_inline) {
        move(app.services_summary, gap, px(84) + shift, width - px(238), px(28));
        move(app.services_filter, width - px(219), px(81) + shift, px(207), px(28));
    } else {
        move(app.services_summary, gap, px(80) + shift, body_width, px(21));
        move(app.services_filter, gap, px(106) + shift, body_width, px(28));
    }

    move(app.file_edit, gap, px(81) + shift, width - px(130), px(28));
    move(app.file_inspect, width - px(108), px(80) + shift, px(96), px(30));
    move(app.file_summary, gap, px(116) + shift, body_width, px(25));
    const file_y = px(147) + shift;
    move(app.file_list, gap, file_y, body_width, r.bottom - file_y - gap);

    const y = px(121) + shift;
    for ([_]c.HWND{ app.list, app.users_list, app.cores_list }) |panel|
        move(panel, gap, y, body_width, r.bottom - y - gap);
    const apps_top = y + px(51);
    move(app.apps_list, gap, apps_top, body_width, r.bottom - apps_top - gap);
    const net_top = y + if (search_inline) @as(i32, 0) else px(23);
    move(app.net_list, gap, net_top, body_width, r.bottom - net_top - gap);
    const startup_top = y + px(24);
    move(app.startup_filter, gap, y - px(9), body_width - px(330), px(26));
    move(app.startup_scan_button, width - px(326), y - px(10), px(144), px(28));
    move(app.startup_settings, width - px(174), y - px(10), px(162), px(28));
    move(app.startup_list, gap, startup_top, body_width, r.bottom - gap - startup_top);
    const gpu_height = @max(0, r.bottom - gap - y);
    const adapter_height = @min(px(150), @divTrunc(gpu_height, 2));
    const adapter_y = r.bottom - gap - adapter_height;
    move(app.gpu_list, gap, y, body_width, @max(0, adapter_y - y - px(27)));
    move(app.gpu_memory_summary, gap, adapter_y - px(24), body_width - px(121), px(20));
    move(app.gpu_info_button, width - px(122), adapter_y - px(26), px(110), px(24));
    move(app.gpu_memory_list, gap, adapter_y, body_width, adapter_height);
    move(app.topology_summary, gap, y - px(9), body_width, px(24));
    const memory_y = y + px(18);
    move(app.memory_summary, gap, memory_y, body_width, px(55));
    const graph_y = memory_y + px(58);
    move(app.graph, gap, graph_y, body_width, r.bottom - graph_y - gap);
    move(app.device_summary, gap, px(84) + shift, width - px(286), px(28));
    move(app.device_details_button, width - px(265), px(80) + shift, px(106), px(30));
    move(app.device_track_button, width - px(150), px(80) + shift, px(138), px(30));
    const device_body = r.bottom - y - gap;
    const trace_height = if (app.device_track.kind() != null) @min(px(185), @max(0, @divTrunc(device_body, 2))) else 0;
    move(app.device_list, gap, y, body_width, device_body - trace_height);
    move(app.device_graph, gap, r.bottom - gap - trace_height, body_width, trace_height);
    const services_y = y + if (search_inline) @as(i32, 0) else px(23);
    move(app.services_list, gap, services_y, body_width, r.bottom - services_y - gap);
}

fn fonts() void {
    const replacement = c.CreateFontW(-px(15), 0, 0, 0, c.FW_NORMAL, 0, 0, 0, c.DEFAULT_CHARSET, 0, 0, c.CLEARTYPE_QUALITY, 0, w("Segoe UI")) orelse return;
    for ([_]c.HWND{ app.summary, app.run_task, app.label, app.edit, app.list, app.detail, app.tree_toggle, app.end_task, app.priority, app.eco, app.affinity, app.processes_tab, app.performance_tab, app.system, app.topology_summary, app.memory_summary, app.devices_tab, app.device_list, app.device_summary, app.device_track_button, app.device_details_button, app.users_tab, app.users_list, app.users_summary, app.startup_tab, app.startup_list, app.startup_summary, app.startup_filter, app.startup_settings, app.startup_scan_button, app.services_tab, app.services_list, app.services_summary, app.services_filter, app.apps_tab, app.apps_list, app.apps_summary, app.app_filter, app.app_recent_history_button, app.app_group_button, app.app_background_button, app.app_history_reset_button, app.net_tab, app.net_list, app.net_summary, app.net_pid_label, app.net_pid_edit, app.file_tab, app.file_list, app.file_summary, app.file_edit, app.file_inspect, app.cores_tab, app.cores_list, app.cores_summary, app.gpu_tab, app.gpu_list, app.gpu_summary, app.gpu_memory_list, app.gpu_memory_summary, app.gpu_info_button }) |h| _ = c.SendMessageW(h, c.WM_SETFONT, @intFromPtr(replacement), 1);
    if (app.font != null) _ = c.DeleteObject(app.font);
    app.font = replacement;
}

fn isTopmost() bool {
    return c.GetWindowLongPtrW(app.window, c.GWL_EXSTYLE) & c.WS_EX_TOPMOST != 0;
}

fn columnWidth(index: usize) i32 {
    return @intCast(c.SendMessageW(app.list, c.LVM_GETCOLUMNWIDTH, index, 0));
}

fn updateDisplayMenu() void {
    _ = c.CheckMenuItem(app.window_menus.view, topmost_id, if (isTopmost()) c.MF_CHECKED else c.MF_UNCHECKED);
    _ = c.CheckMenuItem(app.window_menus.view, menus.pause_minimized_id, if (app.pause_minimized) c.MF_CHECKED else c.MF_UNCHECKED);
    _ = c.CheckMenuItem(app.window_menus.view, menus.remember_view_id, if (app.remember_view) c.MF_CHECKED else c.MF_UNCHECKED);
    for (Column.fixed_count..Column.count) |i|
        _ = c.CheckMenuItem(app.window_menus.view, @intCast(column_command + i), if (columnWidth(i) > 0) c.MF_CHECKED else c.MF_UNCHECKED);
}

fn toggleAlwaysOnTop() void {
    if (c.zt_set_topmost(app.window, @intFromBool(!isTopmost())) != 0) updateDisplayMenu();
}

fn toggleProcessColumn(index: usize) void {
    if (index < Column.fixed_count or index >= Column.count or app.list == null) return;
    const before = columnWidth(index);
    const hide = before > 0;
    const width = if (hide) @as(i32, 0) else px(app.process_column_widths[index]);
    if (c.SendMessageW(app.list, c.LVM_SETCOLUMNWIDTH, index, width) == 0) return;
    const column: Column = @fromBackingInt(@as(u8, @intCast(index)));
    if (column.bit() & (Column.handles.bit() | Column.io_columns | Column.platform_columns) != 0) setOptionalProcessSampling(app.page);
    if (hide) {
        app.process_column_widths[index] = @max(1, c.MulDiv(before, 96, @intCast(app.dpi)));
        if (@backingInt(app.sort.column) == index) {
            app.sort = .{};
            refreshView();
            updateProcessSortMarker();
        }
    }
    updateDisplayMenu();
}

fn optionalProcessFields() OptionalProcessFields {
    return @bitCast(app.process_fields.load(.acquire));
}

fn setOptionalProcessSampling(page: Page) void {
    const wanted: OptionalProcessFields = if (page == .processes) .{
        .handles = columnWidth(@backingInt(Column.handles)) > 0,
        .io = columnWidth(@backingInt(Column.io_read)) > 0 or columnWidth(@backingInt(Column.io_write)) > 0,
        .architecture = columnWidth(@backingInt(Column.machine)) > 0,
        .elevated = columnWidth(@backingInt(Column.elevated)) > 0,
    } else .{};
    app.process_fields.store(@bitCast(wanted), .release);
}

fn hiddenProcessColumns() Column.Hidden {
    var hidden: Column.Hidden = 0;
    for (Column.fixed_count..Column.count) |i| {
        if (columnWidth(i) == 0) hidden |= @as(Column, @fromBackingInt(@intCast(i))).bit();
    }
    return hidden;
}

fn viewPreferences() view_prefs.Preferences {
    return .{
        .topmost = isTopmost(),
        .pause_minimized = app.pause_minimized,
        .hidden_columns = hiddenProcessColumns(),
        .speed = app.last_running_speed,
    };
}

fn applyProcessColumnVisibility(hidden: Column.Hidden) void {
    for (Column.fixed_count..Column.count) |i| {
        const bit = @as(Column, @fromBackingInt(@intCast(i))).bit();
        const width = if (hidden & bit != 0) 0 else px(app.process_column_widths[i]);
        _ = c.SendMessageW(app.list, c.LVM_SETCOLUMNWIDTH, i, width);
    }
}

fn restoreView(prefs: view_prefs.Preferences) Refresh {
    _ = c.zt_set_topmost(app.window, @intFromBool(prefs.topmost));
    app.pause_minimized = prefs.pause_minimized;
    applyProcessColumnVisibility(prefs.hidden_columns);
    setOptionalProcessSampling(app.page);
    return switch (prefs.speed) {
        .high => .high,
        .normal => .normal,
        .low => .low,
    };
}

fn toggleRememberView() void {
    const store = app.prefs_store orelse return;
    const enable = !app.remember_view;
    const ok = if (enable) store.save(viewPreferences()) else store.remove();
    if (!ok) {
        _ = c.SetWindowTextW(app.summary, w("Could not change the saved view settings."));
        return;
    }
    app.remember_view = enable;
    updateDisplayMenu();
}

fn saveViewIfRequested() void {
    const store = app.prefs_store orelse return;
    if (app.remember_view and !store.save(viewPreferences()))
        _ = c.SetWindowTextW(app.summary, w("Could not save view settings."));
}

fn applyTimer(mode: Refresh, pause_minimized: bool) bool {
    const desired = menus.effectivePeriod(mode, pause_minimized, app.minimized);
    if (app.timer_period == desired) return true;
    if (desired) |interval| {
        if (c.SetTimer(app.window, sample_timer, interval, null) == 0) return false;
    } else if (c.KillTimer(app.window, sample_timer) == 0) return false;
    app.timer_period = desired;
    return true;
}

fn setRefresh(mode: Refresh) bool {
    if (!applyTimer(mode, app.pause_minimized)) return false;
    app.refresh_mode = mode;
    app.last_running_speed = switch (mode) {
        .high => .high,
        .normal => .normal,
        .low => .low,
        .paused => app.last_running_speed,
    };
    _ = c.CheckMenuRadioItem(app.window_menus.refresh, @backingInt(Refresh.high), @backingInt(Refresh.paused), @backingInt(mode), c.MF_BYCOMMAND);
    updateSummary();
    return true;
}

fn togglePauseMinimized() void {
    const enabled = !app.pause_minimized;
    if (!applyTimer(app.refresh_mode, enabled)) return;
    app.pause_minimized = enabled;
    updateDisplayMenu();
}

fn sizeChanged(minimized: bool) void {
    const was_minimized = app.minimized;
    app.minimized = minimized;
    if (!minimized) layout();
    if (was_minimized == minimized or !app.timer_ready) return;
    if (!applyTimer(app.refresh_mode, app.pause_minimized)) {
        _ = c.SetWindowTextW(app.summary, w("Could not update the refresh timer."));
        return;
    }
    if (was_minimized and app.pause_minimized and app.timer_period != null) request();
}

fn controls() !void {
    @setEvalBranchQuota(3000);
    app.summary = try child(w("STATIC"), w("Sampling processes..."), c.SS_NOPREFIX, 0);
    // Native tab order follows sibling creation order. Keep page selectors first.
    app.run_task = try child(w("BUTTON"), w("Run task"), c.WS_TABSTOP, run_task_id);
    app.processes_tab = try child(w("BUTTON"), w("Processes"), c.WS_TABSTOP, processes_id);
    app.performance_tab = try child(w("BUTTON"), w("Performance"), c.WS_TABSTOP, performance_id);
    app.devices_tab = try child(w("BUTTON"), w("Devices"), c.WS_TABSTOP, devices_id);
    app.users_tab = try child(w("BUTTON"), w("Users"), c.WS_TABSTOP, users_id);
    app.startup_tab = try child(w("BUTTON"), w("Startup"), c.WS_TABSTOP, startup_id);
    app.services_tab = try child(w("BUTTON"), w("Services"), c.WS_TABSTOP, services_id);
    app.apps_tab = try child(w("BUTTON"), w("Applications"), c.WS_TABSTOP, apps_id);
    app.net_tab = try child(w("BUTTON"), w("Endpoints"), c.WS_TABSTOP, net_id);
    app.file_tab = try child(w("BUTTON"), w("File usage"), c.WS_TABSTOP, file_id);
    app.cores_tab = try child(w("BUTTON"), w("Logical CPU"), c.WS_TABSTOP, cores_id);
    app.gpu_tab = try child(w("BUTTON"), w("GPU engines"), c.WS_TABSTOP, gpu_id);
    app.net_summary = try child(w("STATIC"), w(""), c.SS_NOPREFIX, 0);
    app.net_pid_label = try child(w("STATIC"), w("Filter"), 0, 0);
    app.net_pid_edit = try child(w("EDIT"), w(""), c.WS_BORDER | c.WS_TABSTOP | c.ES_AUTOHSCROLL, net_pid_id);
    _ = c.SendMessageW(app.net_pid_edit, c.EM_LIMITTEXT, 64, 0);
    _ = c.SendMessageW(app.net_pid_edit, c.EM_SETCUEBANNER, 0, @bitCast(@intFromPtr(w("PID or port:443"))));
    app.net_list = try makeList(net_list_id, .{ "Protocol", "Local", "Remote", "State", "PID" }, .{ 80, 265, 265, 105, 75 }, 4);
    app.cores_summary = try child(w("STATIC"), w(""), c.SS_NOPREFIX, 0);
    app.cores_list = try makeList(cores_list_id, .{ "Processor group", "Logical CPU", "Busy time %" }, .{ 200, 180, 170 }, 0);
    app.gpu_summary = try child(w("STATIC"), w(""), c.SS_NOPREFIX, 0);
    app.gpu_list = try makeList(gpu_list_id, .{ "Adapter LUID", "Node", "Engine", "Type", "Busy %" }, .{ 174, 72, 86, 150, 95 }, 4);
    app.gpu_memory_summary = try child(w("STATIC"), w(""), c.SS_NOPREFIX, 0);
    app.gpu_info_button = try child(w("BUTTON"), w("Adapter info"), c.WS_TABSTOP, gpu_info_id);
    app.gpu_memory_list = try makeList(gpu_memory_list_id, .{ "Adapter LUID", "Node", "Dedicated MiB", "Shared MiB" }, .{ 174, 72, 160, 140 }, 2);
    app.file_summary = try child(w("STATIC"), w(""), c.SS_NOPREFIX, 0);
    app.file_edit = try child(w("EDIT"), w(""), c.WS_BORDER | c.ES_AUTOHSCROLL | c.WS_TABSTOP, file_edit_id);
    _ = c.SendMessageW(app.file_edit, c.EM_LIMITTEXT, 1023, 0);
    _ = c.SendMessageW(app.file_edit, c.EM_SETCUEBANNER, 1, @bitCast(@intFromPtr(w("Absolute path to a local file"))));
    app.file_inspect = try child(w("BUTTON"), w("Inspect"), c.WS_TABSTOP, file_inspect_id);
    app.file_list = try makeList(file_list_id, .{ "Application", "Service name", "PID" }, .{ 310, 260, 100 }, 2);
    app.apps_summary = try child(w("STATIC"), w(""), c.SS_NOPREFIX, 0);
    app.app_filter = try child(w("EDIT"), w(""), c.WS_BORDER | c.ES_AUTOHSCROLL | c.WS_TABSTOP, app_filter_id);
    _ = c.SendMessageW(app.app_filter, c.EM_LIMITTEXT, 127, 0);
    _ = c.SendMessageW(app.app_filter, c.EM_SETCUEBANNER, 1, @bitCast(@intFromPtr(w("Filter application title, name or pid:123"))));
    app.app_recent_history_button = try child(w("BUTTON"), w("Recent history"), c.WS_TABSTOP, app_recent_history_id);
    app.app_group_button = try child(w("BUTTON"), w("Group by app ID"), c.WS_TABSTOP | c.BS_AUTOCHECKBOX, app_group_id);
    app.app_background_button = try child(w("BUTTON"), w("Record in background"), c.WS_TABSTOP | c.BS_AUTOCHECKBOX, app_background_id);
    app.app_history_reset_button = try child(w("BUTTON"), w("Clear history"), c.WS_TABSTOP, app_history_reset_id);
    app.apps_list = try makeList(apps_list_id, .{ "Window title", "Process", "PID", "Windows", "CPU %", "Working set MiB", "Observed CPU time (s)", "Sampled peak MiB" }, .{ 215, 145, 65, 70, 65, 108, 144, 128 }, 2);
    app.services_summary = try child(w("STATIC"), w(""), c.SS_NOPREFIX, 0);
    app.services_filter = try child(w("EDIT"), w(""), c.WS_BORDER | c.ES_AUTOHSCROLL | c.WS_TABSTOP, services_filter_id);
    _ = c.SendMessageW(app.services_filter, c.EM_LIMITTEXT, 127, 0);
    _ = c.SendMessageW(app.services_filter, c.EM_SETCUEBANNER, 1, @bitCast(@intFromPtr(w("Filter services"))));
    app.services_list = try makeList(services_list_id, .{ "Service name", "Display name", "State", "PID" }, .{ 210, 310, 150, 80 }, 3);
    app.startup_summary = try child(w("STATIC"), w(""), c.SS_NOPREFIX, 0);
    app.startup_filter = try child(w("EDIT"), w(""), c.WS_BORDER | c.ES_AUTOHSCROLL | c.WS_TABSTOP, startup_filter_id);
    _ = c.SendMessageW(app.startup_filter, c.EM_LIMITTEXT, 127, 0);
    _ = c.SendMessageW(app.startup_filter, c.EM_SETCUEBANNER, 1, @bitCast(@intFromPtr(w("Filter entry, source or command"))));
    app.startup_scan_button = try child(w("BUTTON"), w("Boot/logon tasks"), c.WS_TABSTOP, startup_scan_id);
    app.startup_settings = try child(w("BUTTON"), w("Windows Startup settings"), c.WS_TABSTOP, startup_settings_id);
    app.startup_list = try makeList(startup_list_id, .{ "Entry", "Source", "Command / file" }, .{ 190, 180, 415 }, 3);
    app.users_summary = try child(w("STATIC"), w(""), c.SS_NOPREFIX, 0);
    app.users_list = try makeList(users_list_id, .{ "User", "Domain", "Session", "State", "ID", "Sampled", "CPU %", "Working set MiB", "Private commit MiB" }, .{ 140, 95, 100, 100, 50, 75, 75, 130, 145 }, 4);
    app.device_summary = try child(w("STATIC"), w(""), c.SS_NOPREFIX, 0);
    app.device_details_button = try child(w("BUTTON"), w("Device info"), c.WS_TABSTOP, device_details_id);
    app.device_track_button = try child(w("BUTTON"), w("Track history"), c.WS_TABSTOP, device_track_id);
    app.device_list = try makeList(device_list_id, .{ "Device", "Type", "Read / Receive", "Write / Send", "Active %", "Avg response ms", "Link RX / TX" }, .{ 208, 75, 107, 107, 75, 112, 178 }, 2);
    app.device_graph = try child(graph_class, w("Selected device throughput history"), 0, 0);
    app.system = try child(w("STATIC"), w(""), c.SS_NOPREFIX, 0);
    app.topology_summary = try child(w("STATIC"), w(""), c.SS_NOPREFIX, 0);
    app.memory_summary = try child(w("STATIC"), w(""), c.SS_NOPREFIX, 0);
    app.graph = try child(graph_class, w("CPU, memory, disk and network history"), 0, 0);
    app.label = try child(w("STATIC"), w("Search"), 0, 0);
    app.edit = try child(w("EDIT"), w(""), c.WS_BORDER | c.ES_AUTOHSCROLL | c.WS_TABSTOP, search_id);
    _ = c.SendMessageW(app.edit, c.EM_LIMITTEXT, 255, 0);
    _ = c.SendMessageW(app.edit, c.EM_SETCUEBANNER, 1, @bitCast(@intFromPtr(w("Name or PID; pid:123 for exact match"))));
    app.tree_toggle = try child(w("BUTTON"), w("Tree"), c.WS_TABSTOP | c.BS_AUTOCHECKBOX, tree_id);
    app.detail = try child(w("BUTTON"), w("Details"), c.WS_TABSTOP, detail_id);
    if (app.allow_end_task) app.end_task = try child(w("BUTTON"), w("End task"), c.WS_TABSTOP, end_id);
    if (app.allow_priority) app.priority = try child(w("BUTTON"), w("Priority"), c.WS_TABSTOP, priority_id);
    if (app.allow_eco) app.eco = try child(w("BUTTON"), w("EcoQoS"), c.WS_TABSTOP, eco_id);
    if (app.allow_affinity) app.affinity = try child(w("BUTTON"), w("Affinity"), c.WS_TABSTOP, affinity_id);
    app.list = try makeList(list_id, Column.titles, Column.widths, 1);
    applyProcessColumnVisibility(Column.default_hidden);
    updateProcessSortMarker();
    fonts();
    layout();
    switchPage(.processes);
}

const AccessibleLabel = struct { window: c.HWND, caption: [:0]const u16 };

fn accessibleLabels() [10]AccessibleLabel {
    return .{
        .{ .window = app.edit, .caption = w("Filter processes by name or PID") },
        .{ .window = app.services_filter, .caption = w("Filter Windows services") },
        .{ .window = app.startup_filter, .caption = w("Filter startup entries, sources or commands") },
        .{ .window = app.app_filter, .caption = w("Filter applications by title, name or exact PID") },
        .{ .window = app.net_pid_edit, .caption = w("Filter local endpoints by exact PID or port") },
        .{ .window = app.file_edit, .caption = w("Absolute path to a local file") },
        .{ .window = app.list, .caption = w("Process list") },
        .{ .window = app.services_list, .caption = w("Windows services list") },
        .{ .window = app.startup_list, .caption = w("Startup entries list") },
        .{ .window = app.users_list, .caption = w("Local Windows sessions list") },
    };
}

fn nameAccessibleControls() void {
    const annotations = c.zt_accessible_begin() orelse return;
    app.accessibility = annotations;
    for (accessibleLabels()) |label| _ = c.zt_accessible_name(annotations, label.window, label.caption.ptr);
}

fn clearAccessibleControls() void {
    const annotations = app.accessibility orelse return;
    app.accessibility = null;
    for (accessibleLabels()) |label| c.zt_accessible_clear(annotations, label.window);
    c.zt_accessible_end(annotations);
}

fn makeList(id: usize, comptime titles: anytype, comptime widths: anytype, comptime first_numeric: usize) !c.HWND {
    const list = try child(w("SysListView32"), w(""), c.LVS_REPORT | c.LVS_OWNERDATA | c.LVS_SINGLESEL | c.LVS_SHOWSELALWAYS | c.WS_TABSTOP | c.WS_BORDER, id);
    _ = c.SendMessageW(list, c.LVM_SETEXTENDEDLISTVIEWSTYLE, 0, c.LVS_EX_FULLROWSELECT | c.LVS_EX_DOUBLEBUFFER | c.LVS_EX_HEADERDRAGDROP);
    inline for (titles, widths, 0..) |title, width, i| {
        var col: c.LVCOLUMNW = .{ .mask = c.LVCF_TEXT | c.LVCF_WIDTH | c.LVCF_FMT, .fmt = if (i < first_numeric) c.LVCFMT_LEFT else c.LVCFMT_RIGHT, .cx = px(width), .pszText = @constCast(w(title)) };
        if (c.SendMessageW(list, c.LVM_INSERTCOLUMNW, i, @intCast(@intFromPtr(&col))) < 0) return error.ColumnFailed;
    }
    return list;
}

fn switchPage(page: Page) void {
    const entering_apps = app.page != .applications and page == .applications;
    const close_gpu_focus = app.page == .gpu_engines and page != .gpu_engines and app.gpu_focus != null;
    const stop_tracking = app.page == .devices and page != .devices;
    if (stop_tracking) {
        app.device_track.clear();
        const state: c.LVITEMW = .{ .stateMask = c.LVIS_SELECTED | c.LVIS_FOCUSED };
        _ = c.SendMessageW(app.device_list, c.LVM_SETITEMSTATE, std.math.maxInt(usize), @intCast(@intFromPtr(&state)));
        layout();
    }
    if (page != .devices) {
        app.device_request = null;
        app.device_pending = null;
        app.device_details = null;
    }
    if (page != .processes and app.session_scope != null) clearSessionScope();
    if (page != .gpu_engines) {
        if (app.gpu_info_busy) app.gpu_info_discard = true;
        app.gpu_focus = null;
    }
    if (page != .startup) if (app.startup_scan) |scan| scan.cancel();
    if (page != .services) if (app.service_control) |job| job.cancel();
    if (page != .processes) {
        if (app.process_inspection) |job| job.cancel();
        if (app.tree_control) |job| job.cancel();
    }
    app.page = page;
    c.DragAcceptFiles(app.window, @intFromBool(page == .file_usage));
    app.wants_performance.store(page == .performance, .release);
    app.wants_users.store(page == .users, .release);
    setOptionalProcessSampling(page);
    app.services_active.store(page == .services, .release);
    app.wants_apps.store(page == .applications, .release);
    app.wants_net.store(page == .endpoints, .release);
    app.wants_cores.store(page == .cores, .release);
    app.wants_gpu.store(page == .gpu_engines, .release);
    app.wants_disk_detail.store(page == .devices, .release);
    for ([_]c.HWND{ app.label, app.edit, app.list, app.detail, app.tree_toggle }) |h|
        _ = c.ShowWindow(h, if (page == .processes) c.SW_SHOWNA else c.SW_HIDE);
    for ([_]c.HWND{ app.system, app.topology_summary, app.memory_summary, app.graph }) |h|
        _ = c.ShowWindow(h, if (page == .performance) c.SW_SHOWNA else c.SW_HIDE);
    _ = c.ShowWindow(app.device_graph, if (page == .devices and app.device_track.kind() != null) c.SW_SHOWNA else c.SW_HIDE);
    for ([_]c.HWND{ app.device_list, app.device_summary, app.device_track_button, app.device_details_button }) |h|
        _ = c.ShowWindow(h, if (page == .devices) c.SW_SHOWNA else c.SW_HIDE);
    for ([_]c.HWND{ app.users_list, app.users_summary }) |h|
        _ = c.ShowWindow(h, if (page == .users) c.SW_SHOWNA else c.SW_HIDE);
    for ([_]c.HWND{ app.startup_list, app.startup_summary, app.startup_filter, app.startup_settings, app.startup_scan_button }) |h|
        _ = c.ShowWindow(h, if (page == .startup) c.SW_SHOWNA else c.SW_HIDE);
    for ([_]c.HWND{ app.services_list, app.services_summary, app.services_filter }) |h|
        _ = c.ShowWindow(h, if (page == .services) c.SW_SHOWNA else c.SW_HIDE);
    if (app.end_task != null) _ = c.ShowWindow(app.end_task, if (page == .processes) c.SW_SHOWNA else c.SW_HIDE);
    if (app.priority != null) _ = c.ShowWindow(app.priority, if (page == .processes) c.SW_SHOWNA else c.SW_HIDE);
    if (app.eco != null) _ = c.ShowWindow(app.eco, if (page == .processes) c.SW_SHOWNA else c.SW_HIDE);
    if (app.affinity != null) _ = c.ShowWindow(app.affinity, if (page == .processes) c.SW_SHOWNA else c.SW_HIDE);
    for ([_]c.HWND{ app.apps_list, app.apps_summary, app.app_filter, app.app_recent_history_button, app.app_group_button, app.app_background_button, app.app_history_reset_button }) |h|
        _ = c.ShowWindow(h, if (page == .applications) c.SW_SHOWNA else c.SW_HIDE);
    for ([_]c.HWND{ app.net_list, app.net_summary, app.net_pid_label, app.net_pid_edit }) |h|
        _ = c.ShowWindow(h, if (page == .endpoints) c.SW_SHOWNA else c.SW_HIDE);
    for ([_]c.HWND{ app.file_edit, app.file_inspect, app.file_list, app.file_summary }) |h|
        _ = c.ShowWindow(h, if (page == .file_usage) c.SW_SHOWNA else c.SW_HIDE);
    for ([_]c.HWND{ app.cores_list, app.cores_summary }) |h|
        _ = c.ShowWindow(h, if (page == .cores) c.SW_SHOWNA else c.SW_HIDE);
    for ([_]c.HWND{ app.gpu_list, app.gpu_summary, app.gpu_memory_list, app.gpu_memory_summary, app.gpu_info_button }) |h|
        _ = c.ShowWindow(h, if (page == .gpu_engines) c.SW_SHOWNA else c.SW_HIDE);
    switch (page) {
        .gpu_engines => {
            _ = c.SetFocus(app.gpu_list);
            updateGpuEngines();
            request();
        },
        .processes => _ = c.SetFocus(app.list),
        .performance => {
            _ = c.SetFocus(app.performance_tab);
            if (app.cpu_topology == null) updateCpuTopology();
            updatePerformance();
            request();
        },
        .devices => {
            _ = c.SetFocus(app.device_list);
            updateDevices();
            request();
        },
        .users => {
            _ = c.SetFocus(app.users_list);
            updateUsers(null);
            request();
        },
        .startup => {
            _ = c.SetFocus(app.startup_filter);
            updateStartup();
            requestStartup();
        },
        .services => {
            _ = c.SetFocus(app.services_list);
            updateServices(null);
            requestServices();
        },
        .applications => {
            _ = c.SetFocus(app.apps_list);
            if (entering_apps) updateAppsKeeping(null) else updateApps();
            request();
        },
        .endpoints => {
            _ = c.SetFocus(app.net_list);
            updateEndpoints();
            request();
        },
        .file_usage => {
            _ = c.SetFocus(app.file_edit);
            updateFileUsage();
        },
        .cores => {
            _ = c.SetFocus(app.cores_list);
            updateCores();
            request();
        },
    }
    if (close_gpu_focus) request();
}

fn updateReadOnlyList(list: c.HWND, count: usize) void {
    const shown = c.SendMessageW(list, c.LVM_GETITEMCOUNT, 0, 0);
    if (shown != count) _ = c.SendMessageW(list, c.LVM_SETITEMCOUNT, count, c.LVSICF_NOSCROLL);
    _ = c.InvalidateRect(list, null, 0);
}

fn smokeMountedDrives() void {
    var caption: [180]u16 = undefined;
    const formatted = diskDetailsText(14, .{
        .geometry = .{ .bytes = 2 * (1 << 30) + (1 << 29), .sector_bytes = 4096, .bus = c.BusTypeNvme, .seek = false },
        .letters = .{ .matched = 4, .complete = true },
    }, &caption);
    smokeExpect(std.mem.eql(u16, formatted, w("Disk 14: 2.5 GiB  |  4096 B/sector  |  Drives: C:  |  Bus: NVMe  |  Seek penalty: no")), "disk metadata or mounted-letter caption was incorrect");
    if (disk_metadata.systemMountProof()) |same| {
        smokeExpect(same, "native system mount did not map to the reported disk extent");
        if (same) smokeLog("Native system drive letter matched a real mounted volume disk extent\r\n");
    } else smokeLog("System volume extent unavailable; unknown and partial mounted-letter states verified in model tests\r\n");
}

fn diskDetailsText(number: u32, reading: disk_metadata.Details, out: []u16) [:0]const u16 {
    const gib = 1 << 30;
    var drives: [80]u8 = undefined;
    const letters = reading.letters.fmt(&drives);
    const info = reading.geometry orelse return win.decimal("Disk {d}: size unavailable  |  Drives: {s}", .{ number, letters }, out);
    return win.decimal("Disk {d}: {d}.{d} GiB  |  {d} B/sector  |  Drives: {s}  |  Bus: {s}  |  Seek penalty: {s}", .{
        number,                           info.bytes / gib,                                               info.bytes % gib * 10 / gib, info.sector_bytes, letters,
        disk_metadata.busLabel(info.bus), if (info.seek) |v| (if (v) "yes" else "no") else "unavailable",
    }, out);
}

fn queryAdapter(luid: u64) ?AdapterReading {
    var value: AdapterReading = undefined;
    return if (c.zt_adapter_addresses(luid, &value.v4, value.v4.len, &value.v6, value.v6.len) != 0) value else null;
}

fn adapterDetailsText(reading: ?AdapterReading, out: []u16) [:0]const u16 {
    const value = reading orelse return w("Local adapter addresses unavailable.");
    const v4 = std.mem.sliceTo(&value.v4, 0);
    const v6 = std.mem.sliceTo(&value.v6, 0);
    var n: usize = 0;
    for ([_][]const u16{ w("IPv4 "), if (v4.len == 0) w("--") else v4, w("   IPv6 "), if (v6.len == 0) w("--") else v6 }) |part| {
        if (part.len >= out.len - n) return w("Local adapter addresses unavailable.");
        @memcpy(out[n..][0..part.len], part);
        n += part.len;
    }
    out[n] = 0;
    return out[0..n :0];
}

fn selectedDeviceKey() ?DeviceKey {
    const rows = app.device_rows[app.front].items();
    const i = inventorySelection(app.device_list, rows.len) orelse return null;
    const row = &rows[i];
    return switch (row.kind) {
        .disk => .{ .disk = std.math.cast(u32, row.id) orelse return null },
        .network => .{ .adapter = row.id },
    };
}

fn requestDeviceDetails() void {
    const key = selectedDeviceKey() orelse {
        _ = c.SetWindowTextW(app.device_summary, w("Select a disk or network adapter first."));
        return;
    };
    app.device_details = null;
    app.device_pending = key;
    app.device_request = key;
    updateDevices();
    request();
}

fn updateDevices() void {
    const table = &app.device_rows[app.front];
    updateReadOnlyList(app.device_list, table.count);
    var details: [180]u16 = undefined;
    const message = if (app.device_pending != null)
        w("Reading the selected device metadata...")
    else if (app.device_details) |result|
        switch (result.result) {
            .disk => |reading| diskDetailsText(result.key.disk, reading, &details),
            .adapter => |reading| adapterDetailsText(reading, &details),
        }
    else if (table.truncated)
        w("Showing the first 128 devices. Totals on Performance are not limited.")
    else if (table.count == 0)
        w("No device counters received yet. Performance may still show totals.")
    else if (app.device_track.kind() != null)
        w("Throughput history   |   last 60 samples")
    else
        w("Select a device for details, or track throughput.");
    _ = c.SetWindowTextW(app.device_summary, message);
    if (app.device_track.kind() != null) _ = c.InvalidateRect(app.device_graph, null, 1);
}

fn trackSelectedDevice() void {
    const table = &app.device_rows[app.front];
    const idx = c.SendMessageW(app.device_list, c.LVM_GETNEXTITEM, std.math.maxInt(usize), c.LVNI_SELECTED);
    if (idx < 0 or idx >= table.count) {
        _ = c.SetWindowTextW(app.device_summary, w("Select a device first."));
        _ = c.SetFocus(app.device_list);
        return;
    }
    const first = app.device_track.kind() == null;
    app.device_track.select(&table.items()[@intCast(idx)]);
    if (app.device_track.count == 0) app.device_track.observe(table);
    if (first) {
        layout();
        _ = c.ShowWindow(app.device_graph, c.SW_SHOWNA);
    }
    updateDevices();
}

fn requestGpuInfo() void {
    if (app.page != .gpu_engines or app.gpu_info_busy) return;
    app.gpu_info_busy = true;
    app.gpu_info_discard = false;
    app.gpu_info_requested = true;
    _ = c.EnableWindow(app.gpu_info_button, 0);
    request();
}

fn finishGpuInfo() void {
    if (!app.gpu_info_busy or !app.gpu_info_result_ready) return;
    app.gpu_info_result_ready = false;
    // Copy the worker result before re-enabling the button: window messages
    // may reenter the UI, and a subsequent query must not overwrite this report.
    const report = if (app.page == .gpu_engines and !app.gpu_info_discard)
        app.gpu_info_rows.text(alloc) catch null
    else
        null;
    app.gpu_info_busy = false;
    _ = c.EnableWindow(app.gpu_info_button, 1);
    if (report) |text| {
        defer alloc.free(text);
        if (app.smoke) {
            app.smoke_gpu_viewer_ready = app.page == .gpu_engines and std.mem.startsWith(u16, text, w("Windows DXGI adapter capacities"));
            request();
        } else if (app.page == .gpu_engines) showReadOnlyDetails(w("GPU adapter info"), text);
    }
}

fn sameGpuFocus(a: ?model.Identity, b: ?model.Identity) bool {
    return if (a) |expected| (if (b) |actual| expected.same(actual) else false) else b == null;
}

fn gpuScopeMatches(table: *const gpu_model.Table) bool {
    return sameGpuFocus(app.gpu_focus, table.target);
}

fn scopedGpuRows() []const gpu_model.Row {
    const table = &app.gpu_rows[app.front];
    return if (gpuScopeMatches(table)) table.items() else &.{};
}

fn updateGpuEngines() void {
    const table = &app.gpu_rows[app.front];
    const rows = scopedGpuRows();
    updateReadOnlyList(app.gpu_list, rows.len);
    var summary: [128]u16 = undefined;
    const msg = if (app.gpu_focus) |target|
        win.decimal("PID {d} GPU engines: {s} | Esc clears", .{
            target.pid,
            if (!gpuScopeMatches(table)) "waiting for this process's sample" else switch (table.scope) {
                .global, .waiting => "waiting for two samples",
                .unavailable => "counters or process unavailable",
                .empty => "no reported counters for this process",
                .measured => if (table.truncated) "first 128 reported engines" else "reported contributions",
            },
        }, &summary)
    else if (rows.len == 0)
        w("No usable GPU engine counters yet. Some drivers and virtual machines do not supply them.")
    else if (table.truncated)
        w("Showing the 128 busiest reported engines. Values are not summed across engines.")
    else
        w("Engine utilization from local GPU counters. Adapter IDs are valid for this session.");
    _ = c.SetWindowTextW(app.gpu_summary, msg);
    updateGpuAdapterMemory(&table.memory);
}

fn updateGpuAdapterMemory(table: *const gpu_model.AdapterTable) void {
    updateReadOnlyList(app.gpu_memory_list, table.count);
    _ = c.SetWindowTextW(app.gpu_memory_summary, if (table.count == 0)
        w("Adapter memory: no usable local counters")
    else if (table.truncated)
        w("Adapter memory: list limited to first 64 nodes")
    else
        w("System-wide memory by adapter (MiB in use)"));
}

fn gpuMemoryCell(row: *const gpu_model.AdapterMemory, column: i32, buf: []u16) []const u16 {
    return switch (column) {
        0 => win.decimal("{x:0>16}", .{row.key.luid}, buf),
        1 => win.decimal("{d}", .{row.key.physical}, buf),
        2, 3 => if (if (column == 2) row.dedicated else row.shared) |bytes|
            win.decimal("{d}", .{bytes / (1024 * 1024)}, buf)
        else
            w("--"),
        else => w(""),
    };
}

fn gpuCell(row: *const gpu_model.Row, column: i32, buf: []u16) []const u16 {
    return switch (column) {
        0 => win.decimal("{x:0>16}", .{row.key.adapter.luid}, buf),
        1 => win.decimal("{d}", .{row.key.adapter.physical}, buf),
        2 => win.decimal("{d}", .{row.key.ordinal}, buf),
        3 => switch (row.class) {
            .three_d => w("3D"),
            .compute => w("Compute"),
            .copy => w("Copy"),
            .video_decode => w("Video decode"),
            .video_encode => w("Video encode"),
            .video_processing => w("Video processing"),
            .other => w("Other"),
            .mixed => w("Mixed"),
        },
        4 => win.decimal("{d}.{d}", .{ row.usage / 10, row.usage % 10 }, buf),
        else => w(""),
    };
}

fn updateCores() void {
    const table = &app.core_rows[app.front];
    updateReadOnlyList(app.cores_list, table.count);
    var buf: [128]u16 = undefined;
    const message = switch (table.state) {
        .initial, .warming_up => w("Waiting for logical CPU counters..."),
        .unavailable => w("Logical CPU counters unavailable."),
        .measured => win.decimal("Showing {d}{s} logical processors. Group and CPU numbers are local to Windows.", .{
            table.count, if (table.truncated) "+" else "",
        }, &buf),
    };
    _ = c.SetWindowTextW(app.cores_summary, message);
}

fn coreCell(row: *const core_model.Row, column: i32, buf: []u16) []const u16 {
    return switch (column) {
        0 => win.decimal("{d}", .{row.id.group}, buf),
        1 => win.decimal("{d}", .{row.id.logical}, buf),
        2 => if (row.used) |v| win.decimal("{d}.{d}", .{ v / 10, v % 10 }, buf) else w("--"),
        else => w(""),
    };
}

fn inspectSelectedFile() void {
    if (app.page != .file_usage) return;
    const len: usize = @intCast(c.GetWindowTextLengthW(app.file_edit));
    if (len >= app.file_staged.len) {
        app.file_input_issue = .too_long;
        app.file_generation +%= 1;
        app.file_requested = false;
        app.file_pending = false;
        updateFileUsage();
        return;
    }
    app.file_input_issue = .none;
    app.file_staged_len = @intCast(c.GetWindowTextW(app.file_edit, &app.file_staged, app.file_staged.len));
    app.file_generation +%= 1;
    app.file_requested = app.file_staged_len > 0;
    app.file_pending = app.file_requested;
    app.file_problem = false;
    updateFileUsage();
    request();
}

fn dropFileUsage(drop: c.HDROP) void {
    defer c.DragFinish(drop);
    if (app.page != .file_usage) return;
    if (c.DragQueryFileW(drop, std.math.maxInt(c.UINT), null, 0) != 1) {
        app.file_input_issue = .one_file;
        updateFileUsage();
        return;
    }
    const length = c.DragQueryFileW(drop, 0, null, 0);
    var path: [1024]u16 = undefined;
    if (length >= path.len) {
        app.file_input_issue = .too_long;
        updateFileUsage();
        return;
    }
    if (length == 0 or c.DragQueryFileW(drop, 0, &path, path.len) != length or c.SetWindowTextW(app.file_edit, &path) == 0) {
        app.file_input_issue = .unavailable;
        updateFileUsage();
        return;
    }
    inspectSelectedFile();
}

fn updateFileUsage() void {
    @setEvalBranchQuota(2600);
    const ready_result = app.file_generation == app.file_revisions[app.front];
    const result = &app.file_rows[app.front];
    updateReadOnlyList(app.file_list, if (ready_result) result.count else 0);
    var buf: [128]u16 = undefined;
    const message = switch (app.file_input_issue) {
        .one_file => w("Drop exactly one file at a time."),
        .too_long => w("That path is too long. No truncated path was inspected."),
        .unavailable => w("Windows could not read the dropped path."),
        .none => if (app.file_problem) w("Sampling failed; select Inspect to retry.") else if (app.file_pending and !ready_result) w("Checking the selected file...") else if (!ready_result) w("Drop one local file, or enter a path and choose Inspect.") else switch (result.state) {
            .initial => w("Drop one local file, or enter a path and choose Inspect."),
            .invalid_path => w("Choose an ordinary file on a fixed local drive."),
            .missing => w("That file was not found."),
            .unavailable => w("Restart Manager could not read usage for this file."),
            .limited => w("The reported results exceed the display limit."),
            .complete => win.decimal("Restart Manager reported {d} processes. Zero is not a guarantee that a file is unused.", .{result.count}, &buf),
        },
    };
    _ = c.SetWindowTextW(app.file_summary, message);
}

fn fileCell(row: *const file_usage_model.Row, column: i32, buf: []u16) []const u16 {
    return switch (column) {
        0 => if (row.name.get().len > 0) row.name.get() else w("--"),
        1 => if (row.service.get().len > 0) row.service.get() else w("--"),
        2 => if (row.id.pid != 0) win.decimal("{d}", .{row.id.pid}, buf) else w("--"),
        else => w(""),
    };
}

fn updateEndpointFilter() void {
    app.net_target = .manual;
    var query: [24]u16 = undefined;
    const length: usize = @intCast(c.GetWindowTextLengthW(app.net_pid_edit));
    app.net_filter = if (length >= query.len)
        .invalid
    else blk: {
        const n: usize = @intCast(c.GetWindowTextW(app.net_pid_edit, &query, query.len));
        break :blk endpoint_model.Filter.fromText(query[0..n]);
    };
    updateEndpoints();
}

fn updateEndpoints() void {
    const table = &app.net_rows[app.front];
    if (app.net_target == .followed and !sampler.stillLive(app.net_target.followed)) app.net_target = .ended;
    const waiting = app.net_target == .followed and app.net_captured_at[app.front] < app.net_target.followed.born;
    app.net_visible = if (app.net_target == .ended or waiting) 0 else app.net_filter.match(table, &app.net_indices);
    updateReadOnlyList(app.net_list, app.net_visible);
    var buf: [128]u16 = undefined;
    const message = if (app.net_target == .ended)
        w("Process exited or could not be verified. Clear or edit the PID to browse again.")
    else if (waiting)
        w("Waiting for an endpoint sample taken after this process started.")
    else if (app.net_filter == .invalid)
        w("Enter an exact PID or port:443; Esc clears.")
    else if (table.queried == 0)
        w("Reading local endpoint tables...")
    else
        win.decimal("{d} of {d}{s} endpoints. Unavailable tables: {d}/{d}. No traffic is sent.", .{
            app.net_visible, table.count, if (table.truncated) "+" else "", table.unavailable, table.queried,
        }, &buf);
    _ = c.SetWindowTextW(app.net_summary, message);
}

fn endpointCell(row: *const endpoint_model.Row, column: i32, text: []u16) []const u16 {
    var buf: [80]u8 = undefined;
    return switch (column) {
        0 => switch (row.protocol) {
            .tcp4 => w("TCP/IPv4"),
            .tcp6 => w("TCP/IPv6"),
            .udp4 => w("UDP/IPv4"),
            .udp6 => w("UDP/IPv6"),
        },
        1 => win.decimal("{s}", .{endpoint_model.format(row.local, &buf)}, text),
        2 => if (row.remote) |remote| win.decimal("{s}", .{endpoint_model.format(remote, &buf)}, text) else w("--"),
        3 => switch (row.state orelse return w("--")) {
            c.MIB_TCP_STATE_LISTEN => w("Listen"),
            c.MIB_TCP_STATE_ESTAB => w("Established"),
            c.MIB_TCP_STATE_SYN_SENT => w("SYN sent"),
            c.MIB_TCP_STATE_SYN_RCVD => w("SYN received"),
            c.MIB_TCP_STATE_FIN_WAIT1 => w("FIN wait 1"),
            c.MIB_TCP_STATE_FIN_WAIT2 => w("FIN wait 2"),
            c.MIB_TCP_STATE_CLOSE_WAIT => w("Close wait"),
            c.MIB_TCP_STATE_CLOSING => w("Closing"),
            c.MIB_TCP_STATE_LAST_ACK => w("Last ACK"),
            c.MIB_TCP_STATE_TIME_WAIT => w("Time wait"),
            c.MIB_TCP_STATE_CLOSED => w("Closed"),
            else => w("--"),
        },
        4 => if (row.pid != 0) win.decimal("{d}", .{row.pid}, text) else w("--"),
        else => w(""),
    };
}

fn requestRecentHistory() void {
    if (app.page != .applications or app.recent_history_requested or app.recent_history_work != null) return;
    app.recent_history_requested = true;
    request();
}

fn showRecentHistory(version: u32, report: ?[:0]u16) void {
    defer if (report) |content| alloc.free(content);
    const valid = version == app.app_history_generation.load(.acquire) and app.page == .applications;
    if (app.smoke and app.smoke_recent_requested and app.smoke_recent_ok == null) {
        var pid: [32]u16 = undefined;
        const own = win.decimal(" | PID {d} | ", .{c.GetCurrentProcessId()}, &pid);
        var child_pid: [32]u16 = undefined;
        app.smoke_recent_ok = valid and app.smoke_history_fixture_closed and if (app.smoke_history_fixture) |fixture| blk: {
            const content = report orelse break :blk false;
            const closed = win.decimal(" | PID {d} | ", .{fixture.dwProcessId}, &child_pid);
            const sampled = &app.app_rows[app.front ^ 1];
            if (!sampled.queried or sampled.unavailable) break :blk false;
            for (sampled.items()) |*row| if (row.identity.pid == fixture.dwProcessId) break :blk false;
            break :blk std.mem.find(u16, content, own) != null and std.mem.find(u16, content, closed) != null and
                c.WaitForSingleObject(fixture.hProcess, 0) == c.WAIT_OBJECT_0;
        } else false;
        return;
    }
    if (!valid) return;
    if (report) |content| showReadOnlyDetails(w("Recent application history"), content) else _ = c.SetWindowTextW(app.apps_summary, w("Could not prepare recent application history."));
}

fn appHistoryCurrent() bool {
    return app.app_history_versions[app.front] == app.app_history_generation.load(.acquire);
}

fn clearAppHistory() void {
    if (app.page != .applications) return;
    _ = app.app_history_generation.fetchAdd(1, .acq_rel);
    updateApps();
    request();
}

const AppSelection = union(enum) {
    process: model.Identity,
    id: session_model.Text(160),

    fn same(a: AppSelection, b: AppSelection) bool {
        return switch (a) {
            .process => |id| b == .process and id.same(b.process),
            .id => |id| b == .id and std.mem.eql(u16, id.get(), b.id.get()),
        };
    }
};

fn appKey(table: *const app_model.Table, source: usize, grouped: bool) AppSelection {
    if (grouped) {
        const first = &table.rows[table.groups[source].first];
        if (first.app_id.get().len != 0) return .{ .id = first.app_id };
        return .{ .process = first.identity };
    }
    return .{ .process = table.rows[source].identity };
}

fn selectedApplicationKey() ?AppSelection {
    const visible = inventorySelection(app.apps_list, app.app_visible) orelse return null;
    const table = &app.app_rows[app.front];
    const grouped = app.group_apps.load(.acquire);
    const source = app.app_indices[visible];
    if (grouped) {
        if (!table.grouped or source >= table.group_count) return null;
    } else if (source >= table.count) return null;
    return appKey(table, source, grouped);
}

fn updateApps() void {
    updateAppsKeeping(selectedApplicationKey());
}

fn updateAppsKeeping(keep: ?AppSelection) void {
    const rows = &app.app_rows[app.front];
    const grouped = app.group_apps.load(.acquire);
    const total = if (grouped) (if (rows.grouped) rows.group_count else 0) else rows.count;
    var query: [128]u16 = undefined;
    const len: usize = @intCast(c.GetWindowTextW(app.app_filter, &query, query.len));
    const filter = app_model.Filter.fromText(query[0..len]);
    const indices = filter.indices(rows, grouped, &app.app_indices, containsOrdinal);
    const count = indices.len;
    app.app_visible = count;
    if (app.app_sort) |sort| inventory_order.appIndexes(rows, indices, grouped, appHistoryCurrent(), sort, ordinalOrder);
    const current = if (keep) |key| blk: {
        for (indices, 0..) |source, i| {
            if (key.same(appKey(rows, source, grouped))) break :blk i;
        }
        break :blk null;
    } else null;
    updateReadOnlyList(app.apps_list, count);
    setInventorySelection(app.apps_list, count, current);
    var buf: [128]u16 = undefined;
    const title = if (!rows.queried or (grouped and !rows.grouped)) w("Reading visible desktop windows...") else if (rows.unavailable)
        w("Desktop window enumeration unavailable.")
    else if (!appHistoryCurrent())
        w("Application history cleared. Waiting for a new sample.")
    else if (filter == .invalid)
        w("Use an exact numeric PID after pid: or search by title or name.")
    else if (filter != .all)
        win.decimal("{d} of {d}{s} visible application entries. Esc clears the filter.", .{ count, total, if (rows.truncated) "+" else "" }, &buf)
    else if (grouped)
        win.decimal("{d}{s} groups. History counts verified intervals; unknown IDs stay separate.", .{ count, if (rows.truncated) "+" else "" }, &buf)
    else
        win.decimal("{d}{s} processes with visible windows. History uses sampled intervals.", .{ count, if (rows.truncated) "+" else "" }, &buf);
    _ = c.SetWindowTextW(app.apps_summary, title);
}

fn updateAppHistoryMode() void {
    if (app.page != .applications) return;
    const on = c.SendMessageW(app.app_background_button, c.BM_GETCHECK, 0, 0) == c.BST_CHECKED;
    app.app_background.store(on, .release);
    updateApps();
    request();
}

fn refreshAppGrouping() void {
    const enable = c.SendMessageW(app.app_group_button, c.BM_GETCHECK, 0, 0) == c.BST_CHECKED;
    app.group_apps.store(enable, .release);
    const titles = if (enable) [_][:0]const u16{ w("Example window"), w("App ID / Process"), w("Processes") } else [_][:0]const u16{ w("Window title"), w("Process"), w("PID") };
    for (titles, 0..) |title, i| {
        var col: c.LVCOLUMNW = .{ .mask = c.LVCF_TEXT, .pszText = @constCast(title) };
        _ = c.SendMessageW(app.apps_list, c.LVM_SETCOLUMNW, i, @intCast(@intFromPtr(&col)));
    }
    updateAppsKeeping(null);
    request();
}

fn groupCell(rows: *const app_model.Table, g: *const app_model.Group, column: i32, buf: []u16) []const u16 {
    const first = &rows.rows[g.first];
    return switch (column) {
        0 => first.title.get(),
        1 => if (first.app_id.get().len > 0) first.app_id.get() else first.process.get(),
        2 => win.decimal("{d}", .{g.processes}, buf),
        3 => win.decimal("{d}", .{g.windows}, buf),
        4 => if (g.cpu) |v| win.decimal("{d}.{d}", .{ v / 10, v % 10 }, buf) else w("--"),
        5 => cellMib(g.memory, buf),
        6 => if (g.totals.work) |work| win.decimal("{d}.{d}", .{ work / 10000000, (work % 10000000) / 1000000 }, buf) else w("--"),
        7 => cellMib(g.totals.peak_memory, buf),
        else => w(""),
    };
}

fn appCell(row: *const app_model.Row, column: i32, text: []u16) []const u16 {
    return switch (column) {
        0 => row.title.get(),
        1 => row.process.get(),
        2 => win.decimal("{d}", .{row.identity.pid}, text),
        3 => win.decimal("{d}", .{row.windows}, text),
        4 => if (row.cpu) |v| win.decimal("{d}.{d}", .{ v / 10, v % 10 }, text) else w("--"),
        5 => cellMib(row.memory, text),
        6 => if (row.totals.work) |work| win.decimal("{d}.{d}", .{ work / 10000000, (work % 10000000) / 1000000 }, text) else w("--"),
        7 => cellMib(row.totals.peak_memory, text),
        else => w(""),
    };
}

fn applicationCell(visible: usize, column: i32, buf: []u16) ?[]const u16 {
    if (visible >= app.app_visible) return null;
    const i = app.app_indices[visible];
    const table = &app.app_rows[app.front];
    const history = column == 6 or column == 7;
    if (app.group_apps.load(.acquire)) {
        if (!table.grouped or i >= table.group_count) return null;
        if (history and !appHistoryCurrent()) return w("--");
        return groupCell(table, &table.groups[i], column, buf);
    }
    const entries = table.items();
    if (i >= entries.len) return null;
    if (history and !appHistoryCurrent()) return w("--");
    return appCell(&entries[i], column, buf);
}

fn serviceTargetLive(id: model.Identity) bool {
    const row = snapshot().lookup(id.pid) orelse return false;
    return id.same(row.counters.id);
}

fn showServices() void {
    app.service_target = null;
    switchPage(.services);
}

fn showServicesFor(id: model.Identity) void {
    if (!serviceTargetLive(id)) return;
    _ = c.SetWindowTextW(app.services_filter, w(""));
    app.service_target = .{ .id = id, .before_revision = app.services_revision[app.front] };
    switchPage(.services);
}

fn requestServices() void {
    app.services_requested.store(true, .release);
    request();
}

const ServiceKey = session_model.Text(256);

fn inventorySelection(list: c.HWND, visible: usize) ?usize {
    const index = c.SendMessageW(list, c.LVM_GETNEXTITEM, std.math.maxInt(usize), c.LVNI_SELECTED);
    return if (index >= 0 and index < visible) @intCast(index) else null;
}

fn currentServiceTable() ?*const service_model.Table {
    const rows = app.service_rows orelse return null;
    return &rows[app.front];
}

fn serviceEntries() []const service_model.Row {
    return if (currentServiceTable()) |table| table.items() else &.{};
}

fn selectedService() ?*const service_model.Row {
    const i = inventorySelection(app.services_list, app.service_visible) orelse return null;
    const rows = serviceEntries();
    const row = app.service_index[i];
    return if (row < rows.len) &rows[row] else null;
}

fn serviceSelectionKey() ?ServiceKey {
    const row = selectedService() orelse return null;
    return if (row.key_complete) row.key else null;
}

fn setInventorySelection(list: c.HWND, visible: usize, index: ?usize) void {
    if (index == inventorySelection(list, visible)) return;
    var state: c.LVITEMW = .{ .stateMask = c.LVIS_SELECTED | c.LVIS_FOCUSED };
    _ = c.SendMessageW(list, c.LVM_SETITEMSTATE, std.math.maxInt(usize), @intCast(@intFromPtr(&state)));
    if (index) |i| {
        state.state = state.stateMask;
        _ = c.SendMessageW(list, c.LVM_SETITEMSTATE, i, @intCast(@intFromPtr(&state)));
    }
}

fn setServiceSelection(index: ?usize) void {
    setInventorySelection(app.services_list, app.service_visible, index);
}

fn ordinalOrder(a: []const u16, b: []const u16) std.math.Order {
    if (a.len == 0 or b.len == 0) return std.math.order(a.len, b.len);
    return switch (c.CompareStringOrdinal(a.ptr, @intCast(a.len), b.ptr, @intCast(b.len), 1)) {
        c.CSTR_LESS_THAN => .lt,
        c.CSTR_GREATER_THAN => .gt,
        else => .eq,
    };
}

fn updateServices(keep: ?ServiceKey) void {
    const table = currentServiceTable();
    var query: [128]u16 = undefined;
    const n: usize = @intCast(c.GetWindowTextW(app.services_filter, &query, query.len));
    app.service_visible = 0;
    var selected_source: ?u16 = null;
    const target = app.service_target;
    const identity_alive = if (target) |scope| serviceTargetLive(scope.id) else true;
    const refreshed = if (target) |scope| scope.before_revision != app.services_revision[app.front] else true;
    const entries = if (identity_alive and refreshed) serviceEntries() else &.{};
    for (entries, 0..) |*row, i| {
        if (target) |scope| {
            if (row.pid != scope.id.pid) continue;
        }
        if (n > 0 and !containsOrdinal(row.key.get(), query[0..n]) and !containsOrdinal(row.display.get(), query[0..n])) continue;
        if (keep) |*key| {
            if (row.key_complete and selected_source == null and ordinalOrder(key.get(), row.key.get()) == .eq)
                selected_source = @intCast(i);
        }
        app.service_index[app.service_visible] = @intCast(i);
        app.service_visible += 1;
    }
    const order = app.service_index[0..app.service_visible];
    if (app.service_sort) |sort| inventory_order.serviceIndexes(entries, order, sort, ordinalOrder);
    updateReadOnlyList(app.services_list, app.service_visible);
    setServiceSelection(if (selected_source) |row| std.mem.indexOfScalar(u16, order, row) else null);
    var buf: [128]u16 = undefined;
    const status = if (!identity_alive) w("Process changed or exited. Esc clears the PID filter.") else if (!refreshed or table == null or !table.?.queried)
        w("Reading a fresh local service list...")
    else if (table.?.unavailable) w("Local service list unavailable to this account.") else if (target) |scope|
        win.decimal("PID {d}: {d} services   |   Esc clears", .{ scope.id.pid, app.service_visible }, &buf)
    else
        win.decimal("{d}{s} visible Windows services. {s} Drivers excluded.", .{ app.service_visible, if (table.?.truncated) "+" else "", if (app.allow_service_start or app.allow_service_stop or app.allow_service_restart) "Opt-in service controls." else "Read-only." }, &buf);
    _ = c.SetWindowTextW(app.services_summary, status);
}

fn containsOrdinal(text: []const u16, query: []const u16) bool {
    return text.len > 0 and c.FindStringOrdinal(c.FIND_FROMSTART, text.ptr, @intCast(text.len), query.ptr, @intCast(query.len), 1) >= 0;
}

fn showServiceDetails() void {
    showServiceRow(selectedService() orelse return);
}

fn showServiceRow(entry: *const service_model.Row) void {
    if (!entry.key_complete) return;
    const info = services.queryDetails(alloc, entry.key.get()) orelse {
        _ = c.MessageBoxW(app.window, w("Service configuration is unavailable to this account."), w("Service details"), c.MB_OK);
        return;
    };
    const dialog = inventory_text.serviceDetails(alloc, entry, &info) catch return;
    defer alloc.free(dialog);
    showReadOnlyDetails(w("Service details (read-only)"), dialog);
}

fn requestStartupScan() void {
    if (app.page != .startup or app.startup_scan != null) return;
    const scan = alloc.create(StartupScan) catch return;
    scan.* = .{ .owner = app.window, .payload = .{ .budget = if (app.smoke) 64 else 768 } };
    scan.start() catch {
        alloc.destroy(scan);
        _ = c.SetWindowTextW(app.startup_summary, w("Could not start the read-only Task Scheduler scan."));
        return;
    };
    app.startup_scan = scan;
    _ = c.EnableWindow(app.startup_scan_button, 0);
    _ = c.SetWindowTextW(app.startup_summary, w("Reading local boot/logon scheduled tasks..."));
}

fn finishStartupScan() void {
    const scan = app.startup_scan orelse return;
    if (!scan.takeCompletion()) return;
    const report = if (scan.isCanceled() or app.page != .startup)
        null
    else
        scan.payload.table.text(alloc) catch null;
    const row_count = scan.payload.table.count;
    app.startup_scan = null;
    scan.deinit();
    alloc.destroy(scan);
    _ = c.EnableWindow(app.startup_scan_button, 1);
    if (app.page == .startup) updateStartup();
    defer if (report) |text| alloc.free(text);
    if (app.smoke) {
        app.smoke_scheduled_done = report != null;
        app.smoke_scheduled_rows = row_count;
        request();
    } else if (report) |text| {
        if (app.page == .startup) showReadOnlyDetails(w("Scheduled boot/logon tasks"), text);
    }
}

fn requestStartup() void {
    app.startup_requested.store(true, .release);
    request();
}

fn updateStartup() void {
    const table = &app.startup_rows[app.front];
    var filter_buf: [128]u16 = undefined;
    const n: usize = @intCast(c.GetWindowTextW(app.startup_filter, &filter_buf, filter_buf.len));
    app.startup_visible = 0;
    for (table.items(), 0..) |*entry, i| {
        const filter = filter_buf[0..n];
        if (n != 0 and !containsOrdinal(entry.name.get(), filter) and
            !containsOrdinal(entry.target.get(), filter) and !containsOrdinal(inventory_text.startupSourceName(entry.source), filter)) continue;
        app.startup_index[app.startup_visible] = @intCast(i);
        app.startup_visible += 1;
    }
    if (app.startup_sort) |sort| inventory_order.startupIndexes(table.items(), app.startup_index[0..app.startup_visible], sort, ordinalOrder);
    updateReadOnlyList(app.startup_list, app.startup_visible);
    var words: [128]u16 = undefined;
    const message = if (app.startup_scan != null) w("Reading local boot/logon scheduled tasks...") else if (table.queried == 0) w("Reading local startup sources...") else win.decimal("{d} of {d}{s} entries   |   {d} of {d} sources unavailable   |   Read-only", .{
        app.startup_visible, table.count, if (table.truncated) "+" else "", table.unavailable, table.queried,
    }, &words);
    _ = c.SetWindowTextW(app.startup_summary, message);
}

const UserSelection = union(enum) { source: u16, identity: session_model.Identity };

fn selectedUserSource() ?u16 {
    const i = inventorySelection(app.users_list, app.user_visible) orelse return null;
    return app.user_indexes[i];
}

fn userSelectionIdentity() ?UserSelection {
    const i = selectedUserSource() orelse return null;
    const rows = app.user_rows[app.front].slice();
    if (i >= rows.len) return null;
    const row = &rows[i];
    return .{ .identity = .{ .id = row.id, .logon = row.logon orelse return null } };
}

fn updateUsers(keep: ?UserSelection) void {
    const table = &app.user_rows[app.front];
    const rows = table.slice();
    app.user_visible = rows.len;
    const indexes = app.user_indexes[0..rows.len];
    for (indexes, 0..) |*index, i| index.* = @intCast(i);
    if (app.user_sort) |sort| {
        const cpu_capacity = snapshot().capacity orelse 0;
        inventory_order.userIndexes(rows, indexes, sort, cpu_capacity != 0, ordinalOrder);
    }
    const selected_index = if (keep) |expected| for (indexes, 0..) |index, i| {
        const matches = switch (expected) {
            .source => |source| index == source,
            .identity => |identity| identity.same(.{ .id = rows[index].id, .logon = rows[index].logon orelse 0 }),
        };
        if (matches) break i;
    } else null else null;
    updateReadOnlyList(app.users_list, app.user_visible);
    setInventorySelection(app.users_list, app.user_visible, selected_index);
    const text = switch (table.state) {
        .not_requested => w("Querying local Windows sessions..."),
        .unavailable => w("Session data unavailable. Windows may restrict access for this account."),
        .available => if (table.truncated) w("Showing the first 128 sessions.") else if (table.count == 0)
            w("No visible interactive sessions.")
        else
            w("Sampled processes only. * Partial metric. Working sets can include shared pages."),
    };
    _ = c.SetWindowTextW(app.users_summary, text);
}

fn deviceCell(row: *const devices.Row, column: i32, text: []u16) []const u16 {
    var buf: [32]u8 = undefined;
    return switch (column) {
        0 => if (row.label[0] != 0) row.name() else w("(unnamed)"),
        1 => if (row.kind == .disk) w("Physical disk") else w("Network"),
        2, 3 => win.decimal("{s}", .{rates.format(if (column == 2) row.speed.first else row.speed.second, &buf)}, text),
        4 => if (row.active_tenths) |v| win.decimal("{d}.{d}", .{ v / 10, v % 10 }, text) else w("--"),
        5 => if (row.response_us) |us| win.decimal("{d}.{d:0>3}", .{ us / 1000, us % 1000 }, text) else w("--"),
        6 => if (row.link.first != null or row.link.second != null) blk: {
            var tx: [32]u8 = undefined;
            break :blk win.decimal("{s} / {s}", .{
                devices.formatLink(row.link.first, &buf), devices.formatLink(row.link.second, &tx),
            }, text);
        } else w("--"),
        else => w(""),
    };
}

fn updateCpuTopology() void {
    const reading = topology.read(alloc);
    app.cpu_topology = reading;
    var core_buf: [16]u8 = undefined;
    var package_buf: [16]u8 = undefined;
    var group_buf: [16]u8 = undefined;
    var text: [144]u16 = undefined;
    _ = c.SetWindowTextW(app.topology_summary, win.decimal(
        "CPU threads {d}   Physical cores {s}   Packages {s}   Processor groups {s}",
        .{ app.cpu_count, unitCount(reading.cores, &core_buf), unitCount(reading.packages, &package_buf), unitCount(reading.groups, &group_buf) },
        &text,
    ));
}

fn updatePerformance() void {
    const uptime = c.GetTickCount64() / 1000;
    var buf: [160]u16 = undefined;
    var count_buf: [24]u8 = undefined;
    const adapters = if (app.io[app.front].adapters) |n| std.mem.print(&count_buf, "{d}", .{n}) catch "?" else "--";
    const graphics = app.io[app.front].graphics;
    var dedicate_buf: [32]u8 = undefined;
    var shared_buf: [32]u8 = undefined;
    _ = c.SetWindowTextW(app.system, win.decimal("Uptime {d}d {d}h {d}m   Physical NICs {s}   GPU MiB: dedicated {s} / shared {s}", .{
        uptime / 86400,                         uptime / 3600 % 24,                uptime / 60 % 60, adapters,
        mib(graphics.dedicated, &dedicate_buf), mib(graphics.shared, &shared_buf),
    }, &buf).ptr);
    if (app.memory_readings[app.front]) |m| {
        var caption: [336]u16 = undefined;
        var size_bufs: [8][32]u8 = undefined;
        _ = c.SetWindowTextW(app.memory_summary, win.decimal(
            "Memory MiB: available {s} / {s}   Cache {s}\r\nCommit MiB: {s} / {s}   Peak {s}     Pool MiB: paged {s} / nonpaged {s}\r\nSystem totals: {d} processes   {d} threads   {d} handles",
            .{
                mib(m.available, &size_bufs[0]),   mib(m.physical_total, &size_bufs[1]), mib(m.cache, &size_bufs[2]),
                mib(m.commit_used, &size_bufs[3]), mib(m.commit_limit, &size_bufs[4]),   mib(m.commit_peak, &size_bufs[5]),
                mib(m.paged_pool, &size_bufs[6]),  mib(m.nonpaged_pool, &size_bufs[7]),  m.totals.processes,
                m.totals.threads,                  m.totals.handles,
            },
            &caption,
        ).ptr);
    } else _ = c.SetWindowTextW(app.memory_summary, w("Waiting for system commit and cache data..."));
    _ = c.InvalidateRect(app.graph, null, 1);
}

fn smokeSystemTotals(mem: ?memory_stats.Bytes) void {
    const native_totals = if (mem) |m| m.totals.processes > 0 and m.totals.threads >= m.totals.processes and
        m.totals.handles > 0 and (m.commit_peak orelse 0) > 0 and (m.physical_total orelse 0) >= (m.available orelse 1) and
        (m.physical_total orelse 0) > 0 else false;
    var perf_caption: [336]u16 = undefined;
    const caption_len = c.GetWindowTextW(app.memory_summary, &perf_caption, perf_caption.len);
    const displayed_totals = caption_len > 0 and
        std.mem.find(u16, perf_caption[0..@intCast(caption_len)], w("System totals: ")) != null;
    smokeExpect(native_totals and displayed_totals, "native system totals, peak commit or physical total missing");
    if (native_totals and displayed_totals) smokeLog("Native system totals and peak commit displayed\r\n");
}

fn sampleSystemMemory() ?memory_stats.Bytes {
    var data: c.PERFORMANCE_INFORMATION = .{ .cb = @sizeOf(c.PERFORMANCE_INFORMATION) };
    if (c.GetPerformanceInfo(&data, data.cb) == 0) return null;
    const pages: memory_stats.Pages = .{
        .size = data.PageSize,
        .totals = .{ .processes = data.ProcessCount, .threads = data.ThreadCount, .handles = data.HandleCount },
        .commit_peak = data.CommitPeak,
        .physical_total = data.PhysicalTotal,
        .commit_used = data.CommitTotal,
        .commit_limit = data.CommitLimit,
        .available = data.PhysicalAvailable,
        .cache = data.SystemCache,
        .paged_pool = data.KernelPaged,
        .nonpaged_pool = data.KernelNonpaged,
    };
    return pages.toBytes();
}

fn mib(bytes: ?u64, buf: []u8) []const u8 {
    return std.mem.print(buf, "{d}", .{(bytes orelse return "--") / (1024 * 1024)}) catch "?";
}

fn graphProc(h: c.HWND, msg: c.UINT, wp: c.WPARAM, lp: c.LPARAM) callconv(.winapi) c.LRESULT {
    if (msg != c.WM_PAINT) return c.DefWindowProcW(h, msg, wp, lp);
    var paint: c.PAINTSTRUCT = undefined;
    const dc = c.BeginPaint(h, &paint);
    defer _ = c.EndPaint(h, &paint);
    var r: c.RECT = undefined;
    if (c.GetClientRect(h, &r) != 0 and dc != null) {
        if (h == app.device_graph) {
            performance.drawDevice(dc, r, &app.device_track, app.dpi, app.font, app.graph_high_contrast);
            app.device_graph_painted = true;
        } else {
            performance.draw(dc, r, &app.history, app.dpi, app.font, app.graph_high_contrast);
            app.graph_painted = true;
        }
    }
    return 0;
}

fn name(row: *const sampler.Row) []const u16 {
    return std.mem.sliceTo(&row.name, 0);
}

fn less(_: void, lhs: u16, rhs: u16) bool {
    const rows = snapshot().rows.items;
    const a = &rows[lhs];
    const b = &rows[rhs];
    const p = a.counters.id.pid;
    const q = b.counters.id.pid;
    const order: std.math.Order = switch (app.sort.column) {
        .name => switch (c.CompareStringOrdinal(&a.name, -1, &b.name, -1, 1)) {
            c.CSTR_LESS_THAN => .lt,
            c.CSTR_GREATER_THAN => .gt,
            else => .eq,
        },
        .pid => std.math.order(p, q),
        .threads => std.math.order(a.threads, b.threads),
        .parent_pid => std.math.order(a.parent, b.parent),
        .cpu_time => return view.metricLess(app.sort, cpuTime(a), cpuTime(b), p, q),
        .handles => return view.metricLess(app.sort, a.handles, b.handles, p, q),
        .io_read => return view.metricLess(app.sort, snapshot().ioRate(a).first, snapshot().ioRate(b).first, p, q),
        .io_write => return view.metricLess(app.sort, snapshot().ioRate(a).second, snapshot().ioRate(b).second, p, q),
        .machine => return view.metricLess(app.sort, machineOrder(a.architecture), machineOrder(b.architecture), p, q),
        .elevated => return view.metricLess(app.sort, optionalBool(a.elevated), optionalBool(b.elevated), p, q),
        .memory => return view.metricLess(app.sort, workingSet(a), workingSet(b), p, q),
        .private_commit => return view.metricLess(app.sort, privateCommit(a), privateCommit(b), p, q),
        .cpu => return view.metricLess(app.sort, a.cpu, b.cpu, p, q),
    };
    return app.sort.precedes(order, p, q);
}

fn selected() ?*const sampler.Row {
    const idx = c.SendMessageW(app.list, c.LVM_GETNEXTITEM, std.math.maxInt(usize), c.LVNI_SELECTED);
    if (idx < 0 or idx >= app.order.items.len) return null;
    return &snapshot().rows.items[app.order.items[@intCast(idx)]];
}

fn treeEnabled() bool {
    return app.show_tree and app.session_scope == null;
}

fn clearSessionScope() void {
    app.session_scope = null;
    updateProcessSortMarker();
    app.wants_scoped_sessions.store(false, .release);
    _ = c.EnableWindow(app.tree_toggle, 1);
    refreshView();
    updateSummary();
}

fn showSessionProcesses(expected: session_model.Identity) bool {
    const live = sessions.liveIdentity(expected.id) orelse return false;
    if (!expected.same(live)) return false;
    app.session_scope = .{ .expected = expected };
    updateProcessSortMarker();
    app.wants_scoped_sessions.store(true, .release);
    switchPage(.processes);
    _ = c.EnableWindow(app.tree_toggle, 0);
    rebuild(null);
    updateSummary();
    request();
    return true;
}

fn showSelectedSessionProcesses() void {
    if (app.page != .users) return;
    const rows = app.user_rows[app.front].slice();
    const i = selectedUserSource() orelse return;
    if (i >= rows.len) return;
    const row = &rows[i];
    if (row.logon) |logon| if (showSessionProcesses(.{ .id = row.id, .logon = logon })) return;
    _ = c.MessageBoxW(app.window, w("This Windows session ended or could not be verified."), w("Go to session processes"), c.MB_OK);
}

fn observeSessionScope() bool {
    if (app.session_scope) |*scope| {
        if (!scope.valid) return false;
        const changed = scope.observe(sessions.liveIdentity(scope.expected.id));
        if (changed) app.wants_scoped_sessions.store(false, .release);
        return changed;
    }
    return false;
}

fn matchesProcess(row: *const sampler.Row, query: view.ProcessQuery) bool {
    if (app.session_scope) |scope| {
        if (!scope.includes(row.session)) return false;
    }
    return query.matchesWithoutName(row.counters.id.pid) or
        (!query.exact_pid and containsOrdinal(name(row), query.term));
}

fn updateTreeMode() void {
    app.show_tree = c.SendMessageW(app.tree_toggle, c.BM_GETCHECK, 0, 0) == c.BST_CHECKED;
    refreshView();
    updateProcessSortMarker();
}

fn rebuild(keep: ?model.Identity) void {
    var buf: [256]u16 = undefined;
    const n: usize = @intCast(c.GetWindowTextW(app.edit, &buf, buf.len));
    const query = view.ProcessQuery.parse(buf[0..n]);
    const rows = snapshot().rows.items;
    app.order.clearRetainingCapacity();
    // The row index buffer is reserved before the worker starts.
    if (treeEnabled() and !query.exact_pid) {
        const layout_rows = if (app.tree_layout_valid) app.tree.layout() else blk: {
            for (rows, 0..) |*row, i| {
                app.tree_nodes[i] = .{ .pid = row.counters.id.pid, .parent = row.parent, .born = row.counters.id.born };
            }
            const fresh = app.tree.build(app.tree_nodes[0..rows.len]);
            app.tree_layout_valid = true;
            break :blk fresh;
        };
        if (n > 0) {
            for (rows, 0..) |*row, i| app.tree_enabled_rows[i] = matchesProcess(row, query);
            app.tree.keepAncestors(app.tree_enabled_rows[0..rows.len]);
        }
        for (layout_rows) |place| {
            app.tree_depth[place.index] = place.depth;
            if (n == 0 or app.tree_enabled_rows[place.index]) app.order.appendAssumeCapacity(place.index);
        }
    } else if (query.exact_pid) {
        // The snapshot is already ordered by PID: exact search needs no scan or sort.
        if (query.pid) |pid| if (snapshot().lookupIndex(pid)) |index| {
            if (matchesProcess(&rows[index], query)) {
                app.tree_depth[index] = 0;
                app.order.appendAssumeCapacity(@intCast(index));
            }
        };
    } else {
        for (rows, 0..) |*row, i| {
            if (matchesProcess(row, query)) app.order.appendAssumeCapacity(@intCast(i));
        }
        std.sort.pdq(u16, app.order.items, {}, less);
    }
    var state: c.LVITEMW = .{ .stateMask = c.LVIS_SELECTED | c.LVIS_FOCUSED };
    _ = c.SendMessageW(app.list, c.LVM_SETITEMSTATE, std.math.maxInt(usize), @intCast(@intFromPtr(&state)));
    _ = c.SendMessageW(app.list, c.LVM_SETITEMCOUNT, app.order.items.len, c.LVSICF_NOSCROLL);
    if (keep) |id| {
        for (app.order.items, 0..) |idx, i| {
            if (id.same(snapshot().rows.items[idx].counters.id)) {
                state.state = state.stateMask;
                _ = c.SendMessageW(app.list, c.LVM_SETITEMSTATE, i, @intCast(@intFromPtr(&state)));
                break;
            }
        }
    }
    _ = c.InvalidateRect(app.list, null, 0);
}

// Reuse indices and native selection while membership and sort keys are stable.
fn sameOrder(old: *const sampler.Snapshot, new: *const sampler.Snapshot) bool {
    if (old.rows.items.len != new.rows.items.len) return false;
    const scoped = app.session_scope != null;
    const tree = treeEnabled();
    for (old.rows.items, new.rows.items) |*a, *b| {
        if (!std.meta.eql(a.counters.id, b.counters.id) or !std.mem.eql(u16, name(a), name(b))) return false;
        if (scoped and a.session != b.session) return false;
        if (tree) {
            if (a.parent != b.parent) return false;
            continue;
        }
        const changed = switch (app.sort.column) {
            .name, .pid => false,
            .memory => workingSet(a) != workingSet(b),
            .private_commit => privateCommit(a) != privateCommit(b),
            .cpu => a.cpu != b.cpu,
            .threads => a.threads != b.threads,
            .parent_pid => a.parent != b.parent,
            .cpu_time => cpuTime(a) != cpuTime(b),
            .handles => a.handles != b.handles,
            .io_read => old.ioRate(a).first != new.ioRate(b).first,
            .io_write => old.ioRate(a).second != new.ioRate(b).second,
            .machine => machineOrder(a.architecture) != machineOrder(b.architecture),
            .elevated => a.elevated != b.elevated,
        };
        if (changed) return false;
    }
    return true;
}

fn treeName(row: *const sampler.Row, depth: u16, buf: []u16) []const u16 {
    if (depth == 0) return name(row);
    const lead: usize = @min(@as(usize, depth), 12) * 2;
    @memset(buf[0..lead], 0x2007); // Figure space survives list text layout.
    buf[lead] = 0x2514;
    buf[lead + 1] = ' ';
    const text = name(row);
    @memcpy(buf[lead + 2 ..][0..text.len], text);
    return buf[0 .. lead + 2 + text.len];
}

fn refreshView() void {
    const keep = if (selected()) |r| r.counters.id else null;
    rebuild(keep);
}

fn workingSet(row: *const sampler.Row) ?u64 {
    return if (row.memory) |value| value.working_set else null;
}

fn privateCommit(row: *const sampler.Row) ?u64 {
    return if (row.memory) |value| value.private_commit else null;
}

fn cellMib(value: ?u64, buf: []u16) []const u16 {
    const bytes = value orelse return w("—");
    return win.decimal("{d}.{d}", .{ bytes / 1048576, (bytes % 1048576) * 10 / 1048576 }, buf);
}

fn cpuTime(row: *const sampler.Row) ?u64 {
    return if (row.counters.id.born != 0) row.counters.work else null;
}

fn cell(row: *const sampler.Row, column: i32, buf: []u16) []const u16 {
    if (column < 0 or column >= Column.count) return w("");
    return switch (@as(Column, @fromBackingInt(@intCast(column)))) {
        .name => name(row),
        .pid => win.decimal("{d}", .{row.counters.id.pid}, buf),
        .cpu => if (row.cpu) |v| win.decimal("{d}.{d}", .{ v / 10, v % 10 }, buf) else w("—"),
        .memory => cellMib(workingSet(row), buf),
        .threads => win.decimal("{d}", .{row.threads}, buf),
        .private_commit => cellMib(privateCommit(row), buf),
        .parent_pid => win.decimal("{d}", .{row.parent}, buf),
        .handles => if (row.handles) |count| win.decimal("{d}", .{count}, buf) else w("—"),
        .machine => win.decimal("{s}{s}", .{ architectureName(row.architecture), if (row.architecture) |info|
            (if (info.translated) " (emulated)" else "")
        else
            "" }, buf),
        .elevated => if (row.elevated) |elevated| (if (elevated) w("Yes") else w("No")) else w("--"),
        .io_read, .io_write => |kind| blk: {
            const pair = snapshot().ioRate(row);
            var value: [32]u8 = undefined;
            break :blk win.decimal("{s}", .{rates.format(if (kind == .io_read) pair.first else pair.second, &value)}, buf);
        },
        .cpu_time => if (cpuTime(row)) |ticks| blk: {
            const time = view.cpuDuration(ticks);
            break :blk win.decimal("{d}:{d:0>2}:{d:0>2}", .{ time.hours, time.minutes, time.seconds }, buf);
        } else w("—"),
    };
}

fn showDetails() void {
    const row = selected() orelse {
        _ = c.MessageBoxW(app.window, w("Select a process first."), w("Process details"), c.MB_OK);
        return;
    };
    showProcessDetails(row);
}

fn showProcessDetails(row: *const sampler.Row) void {
    requestProcessInspection(.{ .details = row.* });
}

fn processDetailsText(row: *const sampler.Row) ![:0]u16 {
    var path: [32768]u16 = undefined;
    var package_buf: sampler.PackageBuffer = undefined;
    const live = sampler.detailsFor(row.counters.id, &path, &package_buf);
    const image = if (live) |d| d.image orelse w("Unavailable") else w("Unavailable (access restricted or process exited)");
    var buf: [160]u16 = undefined;
    const fields = win.decimal("\r\nPID  {d}\r\nParent PID (sampled)  {d}\r\nThreads  {d}\r\n", .{ row.counters.id.pid, row.parent, row.threads }, &buf);
    var metric: [280]u16 = undefined;
    var handles_buf: [24]u8 = undefined;
    var read_buf: [32]u8 = undefined;
    var write_buf: [32]u8 = undefined;
    const handles = if (live) |d| d.handles else null;
    const io = if (live) |d| d.io else null;
    const elevated = if (live) |d| d.elevated else null;
    const architecture = if (live) |d| d.architecture else null;
    const stats = win.decimal(
        "Architecture  {s}{s}\r\nElevated  {s}\r\nHandles  {s}\r\nPriority class  {s}\r\nProcess I/O read  {s} bytes\r\nProcess I/O write  {s} bytes\r\n",
        .{
            architectureName(architecture),                                    if (architecture != null and architecture.?.translated) " (WOW64)" else "",
            if (elevated) |v| (if (v) "Yes" else "No") else "--",              unitCount(handles, &handles_buf),
            priorityName(if (live) |d| d.priority_class else null),            unitCount(if (io) |v| v.ReadTransferCount else null, &read_buf),
            unitCount(if (io) |v| v.WriteTransferCount else null, &write_buf),
        },
        &metric,
    );
    var integrity_buf: [96]u16 = undefined;
    const trust = processIntegrityLine(if (live) |d| d.integrity_rid else null, &integrity_buf);
    var runtime_buf: [224]u16 = undefined;
    const runtime = if (live) |d| processRuntimeText(d, &runtime_buf) else w("");
    var scheduling_buf: [544]u16 = undefined;
    const scheduling = if (live) |d| processSchedulingText(d, &scheduling_buf) else w("");
    var file_buf: [64]u16 = undefined;
    const observed = if (live) |d| if (d.image) |path_text| file_version.readMetadata(alloc, path[0..path_text.len :0]) else null else null;
    const version = if (observed) |m| blk: {
        const v = m.version;
        break :blk win.decimal("File version (on disk)  {d}.{d}.{d}.{d}\r\n", .{ v[0], v[1], v[2], v[3] }, &file_buf);
    } else w("File version (on disk)  --\r\n");
    const description = if (observed) |*m| m.description.get() else w("");
    const product = if (observed) |*m| m.product.get() else w("");
    const package = packageLabel(if (live) |d| d.package else .unavailable);
    return std.mem.concatWithSentinel(alloc, u16, &.{
        name(row),                                                                fields,                      stats,                                         trust,                                                             runtime, scheduling,                                version,
        if (description.len > 0) w("File description (unverified)  ") else w(""), description,                 if (description.len > 0) w("\r\n") else w(""), if (product.len > 0) w("Product label (unverified)  ") else w(""), product, if (product.len > 0) w("\r\n") else w(""), w("Windows package  "),
        package,                                                                  w("\r\n\r\nImage path\r\n"), image,
    }, 0);
}

fn processIntegrityLine(rid: ?u32, out: []u16) []const u16 {
    const value = rid orelse return w("Token integrity  Unavailable\r\n");
    return win.decimal("Token integrity  {s} (RID 0x{x})\r\n", .{ integrity_model.exactName(value), value }, out);
}

fn smokeIntegrityLine(actual: ?u32) void {
    var token: c.HANDLE = null;
    if (c.OpenProcessToken(c.GetCurrentProcess(), c.TOKEN_QUERY, &token) == 0 or token == null) {
        smokeExpect(false, "could not read the native own token for integrity comparison");
        return;
    }
    defer _ = c.CloseHandle(token);
    const Label = c.TOKEN_MANDATORY_LABEL;
    var raw: [@sizeOf(Label) + c.SECURITY_MAX_SID_SIZE]u8 align(@alignOf(Label)) = undefined;
    var count: c.DWORD = 0;
    const verified = blk: {
        if (c.GetTokenInformation(token, c.TokenIntegrityLevel, &raw, raw.len, &count) == 0 or count > raw.len or
            count < @sizeOf(Label) + 12) break :blk false;
        const label: *const Label = @ptrCast(&raw);
        const sid = label.Label.Sid orelse break :blk false;
        const address = @intFromPtr(sid);
        const base = @intFromPtr(&raw);
        if (address < base or address - base > count - 12) break :blk false;
        if (raw[address - base + 1] != 1 or c.IsValidSid(sid) == 0) break :blk false;
        const direct = c.GetSidSubAuthority(sid, 0) orelse break :blk false;
        var expected: [40]u16 = undefined;
        var text: [96]u16 = undefined;
        const digits = win.decimal("(RID 0x{x})", .{direct.*}, &expected);
        break :blk actual == direct.* and std.mem.find(u16, processIntegrityLine(actual, &text), digits) != null;
    };
    smokeExpect(verified, "read-only process integrity label failed the native own-token comparison");
    if (verified) smokeLog("Native own token mandatory integrity RID verified separately from elevation\r\n");
}

fn packageLabel(identity: sampler.PackageIdentity) []const u16 {
    return switch (identity) {
        .unavailable => w("Unavailable"),
        .unpackaged => w("Not packaged"),
        .name => |value| value,
    };
}

fn showReadOnlyDetails(title: [:0]const u16, text: [:0]const u16) void {
    if (c.zt_show_readonly_details(app.window, title.ptr, text.ptr) == 0)
        _ = c.MessageBoxW(app.window, text.ptr, title.ptr, c.MB_OK | c.MB_ICONINFORMATION);
}

fn processRuntimeText(details: sampler.Details, out: []u16) []const u16 {
    var date_buf: [32]u8 = undefined;
    var affinity_buf: [16]u8 = undefined;
    const started = if (details.started_utc) |date|
        std.fmt.bufPrint(&date_buf, "{d:0>4}-{d:0>2}-{d:0>2} {d:0>2}:{d:0>2}:{d:0>2}", .{
            date.wYear, date.wMonth, date.wDay, date.wHour, date.wMinute, date.wSecond,
        }) catch "--"
    else
        "--";
    const affinity = if (details.affinity) |mask|
        std.fmt.bufPrint(&affinity_buf, "{d} / {d}", .{ mask.allowed, mask.active }) catch "--"
    else
        "--";
    const ticks_per_second = 10_000_000;
    const ticks_per_ms = ticks_per_second / 1_000;
    return win.decimal(
        "Started (UTC)  {s}\r\nCPU time (user)  {d}.{d:0>3} s\r\nCPU time (kernel)  {d}.{d:0>3} s\r\nAllowed logical CPUs (single group)  {s}\r\n",
        .{
            started,
            details.user_ticks / ticks_per_second,
            details.user_ticks % ticks_per_second / ticks_per_ms,
            details.kernel_ticks / ticks_per_second,
            details.kernel_ticks % ticks_per_second / ticks_per_ms,
            affinity,
        },
        out,
    );
}

fn machineOrder(architecture: ?sampler.Architecture) ?u32 {
    const a = architecture orelse return null;
    return (@as(u32, a.machine) << 1) | @intFromBool(a.translated);
}

fn optionalBool(value: ?bool) ?u8 {
    return if (value) |known| @intFromBool(known) else null;
}

fn memoryPriorityName(priority: ?u32) []const u8 {
    return switch (priority orelse return "--") {
        1 => "Very low",
        2 => "Low",
        3 => "Medium",
        4 => "Below normal",
        5 => "Normal",
        else => "Unrecognized",
    };
}

fn processSchedulingText(details: sampler.Details, out: []u16) []const u16 {
    const line = win.decimal("Memory priority (working-set hint)  {s}\r\n", .{memoryPriorityName(details.memory_priority)}, out);
    if (line.ptr != out.ptr) return line;
    var used = line.len;
    const header = w("Reported processor groups  ");
    if (out.len - used < header.len) return line;
    @memcpy(out[used .. used + header.len], header);
    used += header.len;

    if (details.groups) |*groups| {
        for (groups.items(), 0..) |group, i| {
            var buf: [16]u16 = undefined;
            const next = win.decimal("{s}{d}", .{ if (i == 0) "" else ", ", group }, &buf);
            if (out.len - used < next.len + 5) {
                if (out.len - used >= 3) {
                    @memcpy(out[used .. used + 3], w("..."));
                    used += 3;
                }
                break;
            }
            @memcpy(out[used .. used + next.len], next);
            used += next.len;
        }
    } else if (out.len - used >= 2) {
        @memcpy(out[used .. used + 2], w("--"));
        used += 2;
    }
    if (out.len - used >= 2) {
        @memcpy(out[used .. used + 2], w("\r\n"));
        used += 2;
    }
    return out[0..used];
}

fn architectureName(architecture: ?sampler.Architecture) []const u8 {
    const a = architecture orelse return "--";
    return switch (a.machine) {
        c.IMAGE_FILE_MACHINE_I386 => "x86",
        c.IMAGE_FILE_MACHINE_AMD64 => "x64",
        c.IMAGE_FILE_MACHINE_ARMNT => "ARM",
        c.IMAGE_FILE_MACHINE_ARM64 => "ARM64",
        else => "Unknown",
    };
}

fn smokeImagePropertyValidation(valid_own_path: bool) void {
    var invalid_image = w("C:\\Unverified-Zigtask-Image-239154\\..\\image.exe").*;
    const safe_property_ip = !image_location.properties(app.window, invalid_image[0..invalid_image.len :0]);
    smokeExpect(safe_property_ip, "image properties did not reject an ambiguous local spelling");
    if (safe_property_ip and valid_own_path)
        smokeLog("Image properties route refused ambiguous path; shell dialog not opened in CI\r\n");
}

const ImageAction = enum { reveal, properties };

fn processImageAction(id: model.Identity, action: ImageAction) void {
    var path: [32768]u16 = undefined;
    if (app.page != .processes) return;
    if (sampler.detailsFor(id, &path, null)) |details| if (details.image) |image| {
        const local = path[0..image.len :0];
        const opened = switch (action) {
            .reveal => image_location.reveal(local),
            .properties => image_location.properties(app.window, local),
        };
        if (opened) return;
    };
    const title = switch (action) {
        .reveal => w("Open file location"),
        .properties => w("Image properties"),
    };
    _ = c.MessageBoxW(app.window, w("Could not open a verified local image for that process."), title, c.MB_OK);
}

const ProcessCommand = menus.ProcessCommand;

fn copyProcessText(text: []const u16) bool {
    const data = c.GlobalAlloc(c.GMEM_MOVEABLE, (text.len + 1) * @sizeOf(u16)) orelse return false;
    var owned = true;
    defer if (owned) {
        _ = c.GlobalFree(data);
    };
    const ptr: [*]u16 = @ptrCast(@alignCast(c.GlobalLock(data) orelse return false));
    @memcpy(ptr[0..text.len], text);
    ptr[text.len] = 0;
    _ = c.GlobalUnlock(data);
    if (c.OpenClipboard(app.window) == 0) return false;
    defer _ = c.CloseClipboard();
    if (c.EmptyClipboard() == 0 or c.SetClipboardData(c.CF_UNICODETEXT, data) == null) return false;
    owned = false;
    return true;
}

fn visibleRowTsv(id: model.Identity, out: []u16) ?[]const u16 {
    var columns: [Column.count]c_int = undefined;
    if (c.SendMessageW(app.list, c.LVM_GETCOLUMNORDERARRAY, columns.len, @bitCast(@intFromPtr(&columns))) == 0) return null;
    const captured = blk: {
        var visible: [Column.count]i32 = undefined;
        var count: usize = 0;
        var seen: u16 = 0;
        for (columns) |index| {
            if (index < 0 or index >= Column.count) return null;
            const bit = @as(u16, 1) << @intCast(index);
            if ((seen & bit) != 0) return null;
            seen |= bit;
            if (columnWidth(@intCast(index)) <= 0) continue;
            visible[count] = index;
            count += 1;
        }
        break :blk .{ .visible = visible, .count = count };
    };
    const row = snapshot().lookup(id.pid) orelse return null;
    if (!id.same(row.counters.id)) return null;
    const titles: [Column.count][]const u16 = comptime blk: {
        @setEvalBranchQuota(20_000);
        var wide: [Column.count][]const u16 = undefined;
        for (Column.titles, 0..) |title, index| wide[index] = w(title);
        break :blk wide;
    };
    var headings: [Column.count][]const u16 = undefined;
    var values: [Column.count][]const u16 = undefined;
    var buffers: [Column.count][80]u16 = undefined;
    for (captured.visible[0..captured.count], 0..) |index, at| {
        headings[at] = titles[@intCast(index)];
        values[at] = cell(row, index, &buffers[at]);
    }
    return clipboard_table.render(headings[0..captured.count], values[0..captured.count], out) catch null;
}

fn copyVisibleRow(id: model.Identity) void {
    if (app.page != .processes) return;
    var out: [2048]u16 = undefined;
    if (visibleRowTsv(id, &out)) |text| if (copyProcessText(text)) return;
    _ = c.MessageBoxW(app.window, w("The sampled row or the Windows clipboard is no longer available."), w("Copy process row"), c.MB_OK);
}

fn smokeVisibleRowExport() void {
    const row = snapshot().lookup(c.GetCurrentProcessId()) orelse return;
    const id = row.counters.id;
    var out: [2048]u16 = undefined;
    var expected: [32]u16 = undefined;
    const pid = win.decimal("\t{d}\t", .{id.pid}, &expected);
    const visible = blk: {
        const initial = visibleRowTsv(id, &out) orelse break :blk false;
        if (std.mem.find(u16, initial, w("Architecture")) != null or std.mem.find(u16, initial, pid) == null or
            std.mem.find(u16, initial, w("Process name\tPID")) == null) break :blk false;
        const arch = @backingInt(Column.machine);
        smokePage(column_command + arch, null);
        defer smokePage(column_command + arch, null);
        const expanded = visibleRowTsv(id, &out) orelse break :blk false;
        break :blk std.mem.find(u16, expanded, w("\tArchitecture\r\n")) != null;
    };
    const old: model.Identity = .{ .pid = id.pid, .born = id.born +% 1 };
    const ok = visible and visibleRowTsv(old, &out) == null;
    smokeExpect(ok, "native row TSV did not honor visible columns or reject stale identity");
    if (ok) smokeLog("Native visible row TSV honored optional columns and stale identity without writing the clipboard\r\n");
}

fn contextRow(index: usize) ?*const sampler.Row {
    if (index >= app.order.items.len) return null;
    return &snapshot().rows.items[app.order.items[index]];
}

const ContextAnchor = struct { index: usize, point: c.POINT };

fn contextPoint(lp: c.LPARAM) c.POINT {
    const bits: usize = @bitCast(lp);
    return .{
        .x = @as(i16, @bitCast(@as(u16, @truncate(bits)))),
        .y = @as(i16, @bitCast(@as(u16, @truncate(bits >> 16)))),
    };
}

fn contextAnchor(list: c.HWND, visible: usize, lp: c.LPARAM) ?ContextAnchor {
    var anchor = contextPoint(lp);
    const keyboard = anchor.x == -1 and anchor.y == -1;
    const index = if (keyboard)
        c.SendMessageW(list, c.LVM_GETNEXTITEM, std.math.maxInt(usize), c.LVNI_SELECTED)
    else blk: {
        var hit: c.LVHITTESTINFO = .{ .pt = anchor };
        if (c.ScreenToClient(list, &hit.pt) == 0) return null;
        const found = c.SendMessageW(list, c.LVM_SUBITEMHITTEST, 0, @intCast(@intFromPtr(&hit)));
        if (hit.flags & c.LVHT_ONITEM == 0) return null;
        break :blk found;
    };
    if (index < 0 or index >= visible) return null;
    if (keyboard) {
        // Shift+F10 / menu key uses the selected row as its location.
        _ = c.SendMessageW(list, c.LVM_ENSUREVISIBLE, @intCast(index), 0);
        var rect: c.RECT = .{ .left = c.LVIR_BOUNDS };
        if (c.SendMessageW(list, c.LVM_GETITEMRECT, @intCast(index), @intCast(@intFromPtr(&rect))) == 0) return null;
        anchor = .{ .x = rect.left + px(8), .y = rect.bottom };
        if (c.ClientToScreen(list, &anchor) == 0) return null;
    } else setInventorySelection(list, visible, @intCast(index));
    return .{ .index = @intCast(index), .point = anchor };
}

fn columnMenuAnchor(sender: c.HWND, point: c.POINT) ?c.POINT {
    if (app.page != .processes or app.list == null) return null;
    const header = headerOf(app.list) orelse return null;
    if (sender != header and sender != app.list) return null;
    var rect: c.RECT = undefined;
    if (c.GetWindowRect(header, &rect) == 0 or c.IsWindowVisible(header) == 0) return null;
    if (point.x == -1 and point.y == -1)
        return if (sender == header) .{ .x = rect.left, .y = rect.bottom } else null;
    return if (c.PtInRect(&rect, point) != 0) point else null;
}

fn contextColumns(point: c.POINT) void {
    const menu = menus.createColumnMenu(hiddenProcessColumns()) orelse return;
    defer _ = c.DestroyMenu(menu);
    const raw = c.TrackPopupMenu(menu, c.TPM_RETURNCMD | c.TPM_RIGHTBUTTON | c.TPM_NONOTIFY, point.x, point.y, 0, app.window, null);
    if (raw <= 0 or app.page != .processes) return;
    if (menus.command(@intCast(raw))) |choice| {
        if (choice == .column) _ = c.SendMessageW(app.window, c.WM_COMMAND, @intCast(raw), 0);
    }
}

fn requestProcessInspection(kind: ProcessInspectionKind) void {
    if (app.page != .processes or app.process_inspection != null) return;
    if (kind == .threads and kind.threads.born == 0) return;
    const work = alloc.create(ProcessInspection) catch return;
    work.* = .{ .owner = app.window, .payload = .{ .kind = kind } };
    work.start() catch {
        work.deinit();
        alloc.destroy(work);
        _ = c.SetWindowTextW(app.summary, w("Could not start the selected inspection."));
        return;
    };
    app.process_inspection = work;
}

fn finishProcessInspection() void {
    const work = app.process_inspection orelse return;
    if (!work.takeCompletion()) return;
    app.process_inspection = null;
    defer {
        work.deinit();
        alloc.destroy(work);
    }
    if (app.page != .processes or work.isCanceled()) return;
    const report = work.payload.report orelse return;
    var title: [60]u16 = undefined;
    const caption = switch (work.payload.kind) {
        .details => w("Process details"),
        .threads => |id| win.decimal("Sampled threads (PID {d})", .{id.pid}, &title),
    };
    showReadOnlyDetails(caption, report);
}

fn requestTreeEnd(id: model.Identity) void {
    if (!app.allow_end_tree or app.page != .processes or app.tree_control != null or id.born == 0) return;
    const job = alloc.create(TreeControl) catch return;
    job.* = .{ .owner = app.window, .payload = .{ .root = id } };
    job.start() catch {
        job.deinit();
        alloc.destroy(job);
        return;
    };
    app.tree_control = job;
}

fn releaseTreeEnd(job: *TreeControl) void {
    app.tree_control = null;
    job.deinit();
    alloc.destroy(job);
}

fn finishTreeEnd() void {
    @setEvalBranchQuota(3800);
    const job = app.tree_control orelse return;
    if (!job.takeCompletion()) return;
    const result = job.payload.submitted;
    const title = w("End process tree");
    if (result) |finished| {
        releaseTreeEnd(job);
        request();
        var text: [192]u16 = undefined;
        const message = win.decimal("Windows accepted {d} of {d} termination requests. Accepted does not mean the processes have already exited.", .{ finished.requested, finished.planned }, &text);
        _ = c.MessageBoxW(app.window, message, title, c.MB_OK | c.MB_ICONWARNING);
        return;
    }
    if (job.isCanceled() or job.payload.failure != null or job.payload.prepared == null) {
        const canceled = job.isCanceled();
        releaseTreeEnd(job);
        if (!canceled) _ = c.MessageBoxW(app.window, w("No process was changed. The tree changed, was too large, or included a process that could not be verified and authorized."), title, c.MB_OK | c.MB_ICONWARNING);
        return;
    }
    const prepared = &job.payload.prepared.?;
    var text: [880]u16 = undefined;
    const prefix = w("End the verified process tree below? Unsaved work can be lost. Only the listed PIDs are included.\r\n\r\n");
    @memcpy(text[0..prefix.len], prefix);
    var at: usize = prefix.len;
    var item: [80]u16 = undefined;
    for (prepared.confirmed.entries[0..prepared.confirmed.count], 0..) |id, i| {
        const line = if (i == 0)
            win.decimal("Root PID: {d}\r\nDescendants: ", .{id.pid}, &item)
        else
            win.decimal("{s}{d}", .{ if (i == 1) "" else ", ", id.pid }, &item);
        @memcpy(text[at..][0..line.len], line);
        at += line.len;
    }
    text[at] = 0;
    const choice = c.MessageBoxW(app.window, text[0..at :0], title, c.MB_YESNO | c.MB_DEFBUTTON2 | c.MB_ICONWARNING);
    if (choice != c.IDYES or job.isCanceled() or app.page != .processes) {
        releaseTreeEnd(job);
        return;
    }
    job.start() catch {
        releaseTreeEnd(job);
        _ = c.SetWindowTextW(app.summary, w("Could not dispatch the confirmed tree operation."));
    };
}

fn contextProcess(lp: c.LPARAM) void {
    const target = contextAnchor(app.list, app.order.items.len, lp) orelse return;
    const row = contextRow(target.index) orelse return;
    const id = row.counters.id;
    const caption = row.name;
    const show_tree_action = app.allow_end_tree and app.tree_control == null;
    const parent = sampledParent(row);
    const menu = menus.createProcessMenu(id.born != 0, show_tree_action, parent != null) orelse return;
    defer _ = c.DestroyMenu(menu);
    const selected_command = c.TrackPopupMenu(menu, c.TPM_RETURNCMD | c.TPM_RIGHTBUTTON | c.TPM_NONOTIFY, target.point.x, target.point.y, 0, app.window, null);
    // Windows pumps messages while the popup is open: do not keep a row pointer.
    switch (selected_command) {
        @backingInt(ProcessCommand.details) => if (snapshot().lookup(id.pid)) |current| {
            if (id.same(current.counters.id)) showProcessDetails(current);
        },
        @backingInt(ProcessCommand.services) => showServicesFor(id),
        @backingInt(ProcessCommand.reveal) => processImageAction(id, .reveal),
        @backingInt(ProcessCommand.image_properties) => processImageAction(id, .properties),
        @backingInt(ProcessCommand.threads) => requestProcessInspection(.{ .threads = id }),
        @backingInt(ProcessCommand.parent) => if (parent) |expected| {
            if (!followSampledParent(id, expected))
                _ = c.MessageBoxW(app.window, w("The parent exited, changed identity, or could not be verified."), w("Go to parent process"), c.MB_OK);
        },
        menus.end_tree_command => if (show_tree_action) requestTreeEnd(id),
        @backingInt(ProcessCommand.copy_row) => copyVisibleRow(id),
        @backingInt(ProcessCommand.endpoints) => {
            if (!followProcessEndpoints(id))
                _ = c.MessageBoxW(app.window, w("The process exited or could not be verified."), w("Show local endpoints"), c.MB_OK);
        },
        @backingInt(ProcessCommand.gpu_engines) => showProcessGpu(id),
        @backingInt(ProcessCommand.io_monitor) => {
            if (!process_io.show(app.window, id))
                _ = c.MessageBoxW(app.window, w("The process changed, exited, or could not be monitored."), w("Monitor process I/O"), c.MB_OK);
        },
        @backingInt(ProcessCommand.copy_pid), @backingInt(ProcessCommand.copy_name) => {
            var buf: [16]u16 = undefined;
            const text = if (selected_command == @backingInt(ProcessCommand.copy_pid))
                win.decimal("{d}", .{id.pid}, &buf)
            else
                std.mem.sliceTo(&caption, 0);
            if (!copyProcessText(text)) _ = c.MessageBoxW(app.window, w("The Windows clipboard is unavailable."), w("Copy process"), c.MB_OK);
        },
        else => {},
    }
}

fn sampledParent(row: *const sampler.Row) ?model.Identity {
    const candidate = snapshot().lookup(row.parent) orelse return null;
    const child_id = row.counters.id;
    const parent_id = candidate.counters.id;
    if (!process_tree.matchesParent(
        .{ .pid = child_id.pid, .parent = row.parent, .born = child_id.born },
        .{ .pid = parent_id.pid, .parent = candidate.parent, .born = parent_id.born },
    )) return null;
    return parent_id;
}

fn followSampledParent(id: model.Identity, expected: model.Identity) bool {
    if (app.page != .processes or !sampler.stillLive(id)) return false;
    const row = snapshot().lookup(id.pid) orelse return false;
    if (!id.same(row.counters.id)) return false;
    const parent = sampledParent(row) orelse return false;
    return parent.same(expected) and goToVerifiedProcess(parent);
}

fn showProcessGpu(id: model.Identity) void {
    if (!followProcessGpu(id))
        _ = c.MessageBoxW(app.window, w("That process exited or could not be verified."), w("Show process GPU engines"), c.MB_OK);
}

fn followProcessGpu(id: model.Identity) bool {
    if (app.page != .processes or !sampler.stillLive(id)) return false;
    app.gpu_focus = id;
    switchPage(.gpu_engines);
    return true;
}

fn followProcessEndpoints(id: model.Identity) bool {
    if (!sampler.stillLive(id)) return false;
    var pid_text: [16]u16 = undefined;
    if (c.SetWindowTextW(app.net_pid_edit, win.decimal("{d}", .{id.pid}, &pid_text)) == 0 or
        app.net_filter != .pid_exact or app.net_filter.pid_exact != id.pid) return false;
    app.net_target = .{ .followed = id };
    switchPage(.endpoints);
    return app.net_target == .followed;
}

fn verifiedServiceProcess(key: [:0]const u16, expected_pid: u32) ?model.Identity {
    if (services.liveProcess(key) != expected_pid) return null;
    const row = snapshot().lookup(expected_pid) orelse return null;
    const id = row.counters.id;
    if (!sampler.stillLive(id) or services.liveProcess(key) != expected_pid) return null;
    return id;
}

fn processIndex(id: model.Identity) ?usize {
    for (app.order.items, 0..) |source, i| {
        if (id.same(snapshot().rows.items[source].counters.id)) return i;
    }
    return null;
}

fn goToVerifiedProcess(id: model.Identity) bool {
    if (!sampler.stillLive(id)) return false;
    const observed = snapshot().lookup(id.pid) orelse return false;
    if (!id.same(observed.counters.id)) return false;
    // Showing the page and restoring focus can dispatch native messages. Never
    // retain a visible row index across that transition or a filter rebuild.
    switchPage(.processes);
    if (processIndex(id) == null) {
        // Only an explicit jump clears a search that would hide its target.
        if (c.SetWindowTextW(app.edit, w("")) == 0) return false;
    }
    const index = processIndex(id) orelse return false;
    setInventorySelection(app.list, app.order.items.len, index);
    const current = processIndex(id) orelse return false;
    _ = c.SendMessageW(app.list, c.LVM_ENSUREVISIBLE, current, 0);
    const picked = selected() orelse return false;
    return id.same(picked.counters.id);
}

fn activateApplication(visible: usize) void {
    if (app.page != .applications or visible >= app.app_visible) return;
    const index = app.app_indices[visible];
    const table = &app.app_rows[app.front];
    const grouped = app.group_apps.load(.acquire);
    if (table.processAt(index, grouped)) |identity| {
        if (!goToVerifiedProcess(identity) and app.page == .applications)
            _ = c.SetWindowTextW(app.apps_summary, w("That process ended or its identity could not be verified."));
    } else if (grouped and table.grouped and index < table.group_count) {
        _ = c.SetWindowTextW(app.apps_summary, w("This group has multiple processes. Turn off grouping to select one."));
    }
}

fn activateSelectedApplication() void {
    const row = c.SendMessageW(app.apps_list, c.LVM_GETNEXTITEM, std.math.maxInt(usize), c.LVNI_SELECTED);
    if (row >= 0) activateApplication(@intCast(row));
}

fn contextService(lp: c.LPARAM) void {
    const target = contextAnchor(app.services_list, app.service_visible, lp) orelse return;
    const entries = serviceEntries();
    const at = app.service_index[target.index];
    if (at >= entries.len) return;
    const row = &entries[at];
    const key = row.key;
    const expected_pid = row.pid;
    const can_control = row.key_complete and app.service_control == null;
    const service_items: menus.ServiceControlItems = .{
        .start = if (!app.allow_service_start) .hidden else if (can_control and row.state == .stopped) .enabled else .disabled,
        .stop = if (!app.allow_service_stop) .hidden else if (can_control and row.state == .running) .enabled else .disabled,
        .restart = if (!app.allow_service_restart) .hidden else if (can_control and row.state == .running) .enabled else .disabled,
    };
    const menu = menus.createServiceMenu(row.key_complete, expected_pid != null, service_items) orelse return;
    defer _ = c.DestroyMenu(menu);
    const command = c.TrackPopupMenu(menu, c.TPM_RETURNCMD | c.TPM_RIGHTBUTTON | c.TPM_NONOTIFY, target.point.x, target.point.y, 0, app.window, null);
    switch (command) {
        @backingInt(menus.ServiceCommand.details) => {
            // A native menu pumps messages: find the same key again, not the old row.
            for (serviceEntries()) |*current| {
                if (current.key_complete and ordinalOrder(key.get(), current.key.get()) == .eq) {
                    showServiceRow(current);
                    break;
                }
            }
        },
        @backingInt(menus.ServiceCommand.start) => if (service_items.start == .enabled) requestServiceControl(key, .start),
        @backingInt(menus.ServiceCommand.stop) => if (service_items.stop == .enabled) requestServiceControl(key, .stop),
        @backingInt(menus.ServiceCommand.restart) => if (service_items.restart == .enabled) requestServiceControl(key, .restart),
        @backingInt(menus.ServiceCommand.process) => {
            if (expected_pid) |pid| {
                if (verifiedServiceProcess(key.get(), pid)) |id| if (goToVerifiedProcess(id)) return;
            }
            _ = c.MessageBoxW(app.window, w("The service's process changed, exited, or could not be verified."), w("Go to process"), c.MB_OK);
        },
        else => {},
    }
}

fn requestServiceControl(key: ServiceKey, action: services.ControlAction) void {
    const allowed = switch (action) {
        .start => app.allow_service_start,
        .stop => app.allow_service_stop,
        .restart => app.allow_service_restart,
    };
    if (!allowed or app.page != .services or app.service_control != null) return;
    const job = alloc.create(ServiceControl) catch return;
    job.* = .{ .owner = app.window, .payload = .{ .key = key, .action = action } };
    job.start() catch {
        job.deinit();
        alloc.destroy(job);
        _ = c.SetWindowTextW(app.services_summary, w("Unable to prepare the local service."));
        return;
    };
    app.service_control = job;
}

fn releaseServiceControl(job: *ServiceControl) void {
    app.service_control = null;
    job.deinit();
    alloc.destroy(job);
}

fn finishServiceControl() void {
    @setEvalBranchQuota(4600);
    const job = app.service_control orelse return;
    if (!job.takeCompletion()) return;
    const payload = &job.payload;
    // The job remains reserved while the native confirmation dialog pumps messages.
    if (job.isCanceled() or app.page != .services) {
        releaseServiceControl(job);
        return;
    }
    const title = switch (payload.action) {
        .start => w("Start service"),
        .stop => w("Stop service"),
        .restart => w("Restart service"),
    };
    if (payload.failure) |err| {
        const eligible = if (payload.action == .start)
            w("Only stopped, manual, own-process services with no dependencies can be started here.")
        else
            w("Only running, manual, own-process services that accept stop and have no dependencies or active dependents can be stopped or restarted here.");
        releaseServiceControl(job);
        if (err == error.RestartIncomplete) requestServices();
        const message = switch (err) {
            error.AccessDenied => w("Windows denied the requested service access. No elevation was requested."),
            error.InvalidService => w("The local service is no longer available."),
            error.NotEligible => eligible,
            error.Changed => w("The service changed after it was checked. Zigtask did not change it."),
            error.RequestFailed => w("Windows could not apply the service request."),
            error.RestartIncomplete => w("Zigtask requested a stop but could not complete the restart. The service may still be stopped. Check its current state before acting again."),
        };
        _ = c.MessageBoxW(app.window, message, title, c.MB_OK | c.MB_ICONWARNING);
        return;
    }
    if (payload.phase == .submit) {
        releaseServiceControl(job);
        requestServices();
        _ = c.MessageBoxW(app.window, w("Windows accepted the request. Refresh to see the current state."), title, c.MB_OK | c.MB_ICONINFORMATION);
        return;
    }
    const plan = if (payload.plan) |*value| value else {
        releaseServiceControl(job);
        return;
    };
    const question = switch (payload.action) {
        .start => w("Start this local manual service?"),
        .stop => w("Stop this local manual service? Its features will be interrupted."),
        .restart => w("Restart this local manual service? Its features will be interrupted and it may remain stopped if the restart cannot finish."),
    };
    var process: [48]u16 = undefined;
    const host_text = if (plan.host()) |host| win.decimal("\r\nVerified service host PID: {d}", .{host.pid}, &process) else w("");
    const description = std.mem.concatWithSentinel(alloc, u16, &.{
        question,                      w("\r\n\r\nService: "), payload.key.get(), w("\r\nConfigured account: "),                                                    plan.account(),
        w("\r\nConfigured command: "), plan.command(),         host_text,         w("\r\n\r\nThis does not change startup settings or operate on other services."),
    }, 0) catch {
        releaseServiceControl(job);
        return;
    };
    defer alloc.free(description);
    const choice = c.MessageBoxW(app.window, description, title, c.MB_YESNO | c.MB_DEFBUTTON2 | c.MB_ICONWARNING);
    if (choice != c.IDYES or app.page != .services or job.isCanceled()) {
        releaseServiceControl(job);
        return;
    }
    payload.phase = .submit;
    job.start() catch {
        releaseServiceControl(job);
        _ = c.SetWindowTextW(app.services_summary, w("Could not dispatch the service request."));
        return;
    };
}

fn unitCount(count: anytype, buf: []u8) []const u8 {
    return std.mem.print(buf, "{d}", .{count orelse return "--"}) catch "?";
}

fn priorityName(priority: ?u32) []const u8 {
    return switch (priority orelse return "--") {
        c.IDLE_PRIORITY_CLASS => "Idle",
        c.BELOW_NORMAL_PRIORITY_CLASS => "Below normal",
        c.NORMAL_PRIORITY_CLASS => "Normal",
        c.ABOVE_NORMAL_PRIORITY_CLASS => "Above normal",
        c.HIGH_PRIORITY_CLASS => "High",
        c.REALTIME_PRIORITY_CLASS => "Real time",
        else => "--",
    };
}

fn confirmEndTask() void {
    @setEvalBranchQuota(3000);
    if (!app.allow_end_task or app.page != .processes) return;
    const row = selected() orelse {
        _ = c.MessageBoxW(app.window, w("Select a process first."), w("End task"), c.MB_OK);
        return;
    };
    // Copy identity and display text before entering the modal dialog; the worker
    // can publish newer snapshots while the user decides.
    const id = row.counters.id;
    var fields_buf: [128]u16 = undefined;
    const fields = win.decimal("\r\nPID {d}\r\n\r\nThis may lose unsaved work. End this one process?", .{id.pid}, &fields_buf);
    const query = std.mem.concatWithSentinel(alloc, u16, &.{ name(row), fields }, 0) catch return;
    defer alloc.free(query);
    if (c.MessageBoxW(app.window, query.ptr, w("Confirm End task"), c.MB_YESNO | c.MB_ICONWARNING | c.MB_DEFBUTTON2) != c.IDYES) return;
    const result = process_actions.endSelected(id, app.allow_end_task);
    const message = switch (result) {
        .denied => w("This process is not an eligible same-user task, or its safety status could not be verified."),
        .stale => w("The selected process no longer has that identity."),
        .unavailable => w("The process could not be accessed or the request was refused."),
        .already_exited => w("The process has already exited."),
        .request_sent => w("Windows accepted the termination request. Refreshing the process list."),
        .priority_set, .eco_set, .eco_unsupported, .affinity_set, .affinity_unsupported, .invalid_affinity => unreachable,
    };
    if (result == .request_sent) request();
    _ = c.MessageBoxW(app.window, message, w("End task"), c.MB_OK | c.MB_ICONINFORMATION);
}

fn sendFixtureDrop(path: [:0]const u16, count: usize) bool {
    const Drop = c.DROPFILES;
    // Native DROPFILES followed by UTF-16 paths, each terminated, then a
    // second terminator. Windows will release this block via DragFinish.
    const chars = count * (path.len + 1) + 1;
    const handle = c.GlobalAlloc(c.GMEM_MOVEABLE | c.GMEM_ZEROINIT, @sizeOf(Drop) + chars * @sizeOf(u16)) orelse return false;
    const memory = c.GlobalLock(handle) orelse {
        _ = c.GlobalFree(handle);
        return false;
    };
    const header: *Drop = @ptrCast(@alignCast(memory));
    header.* = .{ .pFiles = @sizeOf(Drop), .pt = .{}, .fNC = 0, .fWide = 1 };
    const bytes: [*]u8 = @ptrCast(header);
    const paths: [*]u16 = @ptrCast(@alignCast(bytes + @sizeOf(Drop)));
    for (0..count) |idx| @memcpy(paths[idx * (path.len + 1) ..][0..path.len], path);
    _ = c.GlobalUnlock(handle);
    _ = c.SendMessageW(app.window, c.WM_DROPFILES, @intFromPtr(handle), 0);
    return true;
}

fn smokeFileInput(path: [:0]const u16) void {
    const active = c.GetWindowLongPtrW(app.window, c.GWL_EXSTYLE) & c.WS_EX_ACCEPTFILES != 0;
    const sent = sendFixtureDrop(path, 1);
    const staged = sent and app.file_input_issue == .none and std.mem.eql(u16, app.file_staged[0..app.file_staged_len], path);
    const prior = app.file_generation;
    const multi = sendFixtureDrop(path, 2) and app.file_input_issue == .one_file and app.file_generation == prior;
    var long_path: [1024:0]u16 = @splat('a');
    long_path[0..3].* = .{ 'C', ':', '\\' };
    const long_drop = sendFixtureDrop(&long_path, 1) and app.file_input_issue == .too_long and app.file_generation == prior;
    const input = c.SetWindowTextW(app.file_edit, &long_path) != 0;
    _ = c.SetFocus(app.file_edit);
    const enter: c.MSG = .{ .message = c.WM_KEYDOWN, .wParam = c.VK_RETURN };
    const via_keyboard = shortcut(&enter);
    const long_edit = input and via_keyboard and app.file_input_issue == .too_long and !app.file_requested;
    _ = c.SetWindowTextW(app.file_edit, w(""));
    const ok = active and staged and multi and long_drop and long_edit;
    smokeExpect(ok, "native file drop lost path or inspected a truncated or ambiguous file");
    if (ok) smokeLog("Native single-file drop queued the exact path; multi-file and overlong input rejected; Enter routed to file inspection\r\n");
}

fn smokeFileUsage() void {
    var temp: [c.MAX_PATH]u16 = undefined;
    var path: [c.MAX_PATH]u16 = undefined;
    const location = c.GetTempPathW(temp.len, &temp);
    if (location == 0 or location >= temp.len or c.GetTempFileNameW(&temp, w("ztt"), 0, &path) == 0) {
        smokeExpect(false, "could not create a temporary file for the read-only usage probe");
        return;
    }
    defer _ = c.DeleteFileW(&path);
    const allocation = alloc.create(file_usage_model.Result) catch {
        smokeExpect(false, "could not allocate the file probe result");
        return;
    };
    defer alloc.destroy(allocation);
    const n = std.mem.indexOfScalar(u16, &path, 0) orelse return;
    smokeFileInput(path[0..n :0]);
    file_usage.inspect(path[0..n :0], allocation);
    smokeExpect(allocation.state == .complete, "Restart Manager did not finish the temporary-file usage query");
    if (allocation.state == .complete) smokeLog("Read-only temporary file usage query completed\r\n");
}

fn smokeLoopback() void {
    var details: c.WSADATA = undefined;
    if (c.WSAStartup(0x0202, &details) != 0) {
        smokeExpect(false, "could not initialize sockets for the local probe");
        return;
    }
    defer _ = c.WSACleanup();
    const socket = c.socket(c.AF_INET, c.SOCK_STREAM, c.IPPROTO_TCP);
    if (socket == c.INVALID_SOCKET) {
        smokeExpect(false, "could not allocate a local probe socket");
        return;
    }
    defer _ = c.closesocket(socket);
    var bind_addr: c.sockaddr_in = .{ .sin_family = c.AF_INET, .sin_addr = .{ .S_un = .{ .S_addr = 0x0100007f } } };
    if (c.bind(socket, @ptrCast(&bind_addr), @sizeOf(c.sockaddr_in)) != 0 or c.listen(socket, 1) != 0) {
        smokeExpect(false, "could not bind the local-only ephemeral probe");
        return;
    }
    var size: c_int = @sizeOf(c.sockaddr_in);
    if (c.getsockname(socket, @ptrCast(&bind_addr), &size) != 0) {
        smokeExpect(false, "could not determine local probe port");
        return;
    }
    const port = @byteSwap(bind_addr.sin_port);
    var collector: endpoints.Sampler = .{};
    defer collector.deinit(alloc);
    const rows = alloc.create(endpoint_model.Table) catch {
        smokeExpect(false, "could not reserve the probe table");
        return;
    };
    defer alloc.destroy(rows);
    collector.collect(alloc, rows);
    for (rows.peek()) |*row| {
        if (row.protocol == .tcp4 and row.pid == c.GetCurrentProcessId() and row.local.port == port and
            row.state == c.MIB_TCP_STATE_LISTEN and row.remote == null)
        {
            smokeLog("Read-only endpoint table matched own loopback listener\r\n");
            return;
        }
    }
    smokeExpect(false, "own loopback listener not found in local endpoint tables");
}

fn smokeEndpointPidFilter(table: *const endpoint_model.Table) bool {
    const rows = table.peek();
    if (rows.len == 0) return false;
    const pid = rows[0].pid;
    var text: [16]u16 = undefined;
    _ = c.SetWindowTextW(app.net_pid_edit, win.decimal("{d}", .{pid}, &text));
    if (app.net_filter != .pid_exact or app.net_visible == 0 or
        c.SendMessageW(app.net_list, c.LVM_GETITEMCOUNT, 0, 0) != app.net_visible) return false;
    var expect_count: usize = 0;
    for (rows, 0..) |row, i| if (row.pid == pid) {
        if (app.net_filter.index(&app.net_indices, app.net_visible, expect_count) != i) return false;
        expect_count += 1;
    };
    if (expect_count != app.net_visible) return false;
    _ = c.SetWindowTextW(app.net_pid_edit, w("4294967296"));
    if (app.net_filter != .invalid or app.net_visible != 0) return false;
    const esc: c.MSG = .{ .message = c.WM_KEYDOWN, .wParam = c.VK_ESCAPE };
    return shortcut(&esc) and app.net_filter == .all and app.net_visible == table.count;
}

fn smokeEndpointPortFilter(table: *const endpoint_model.Table) bool {
    const rows = table.peek();
    if (rows.len == 0) return false;
    const port = rows[0].local.port;
    var text: [24]u16 = undefined;
    _ = c.SetWindowTextW(app.net_pid_edit, win.decimal("port:{d}", .{port}, &text));
    if (app.net_filter != .port_exact or app.net_filter.port_exact != port or app.net_visible == 0) return false;
    var expected: usize = 0;
    for (rows, 0..) |row, index| {
        if (row.local.port != port and (if (row.remote) |remote| remote.port != port else true)) continue;
        if (app.net_filter.index(&app.net_indices, app.net_visible, expected) != index) return false;
        expected += 1;
    }
    if (expected != app.net_visible) return false;
    _ = c.SetWindowTextW(app.net_pid_edit, w("port:65536"));
    if (app.net_filter != .invalid or app.net_visible != 0) return false;
    const esc: c.MSG = .{ .message = c.WM_KEYDOWN, .wParam = c.VK_ESCAPE };
    return shortcut(&esc) and app.net_filter == .all and app.net_visible == table.count;
}

fn smokeEndpointNavigation(own: model.Identity) bool {
    const wrong = model.Identity{ .pid = own.pid, .born = own.born +% 1 };
    if (followProcessEndpoints(wrong)) return false;
    if (!followProcessEndpoints(own) or app.page != .endpoints or app.net_target != .followed) return false;
    if (!own.same(app.net_target.followed) or app.net_filter.pid_exact != own.pid) return false;
    const prior = app.net_captured_at[app.front];
    app.net_captured_at[app.front] = own.born - 1;
    updateEndpoints();
    app.net_captured_at[app.front] = prior;
    if (app.net_target != .followed or app.net_visible != 0) return false;
    app.net_target = .{ .followed = wrong };
    updateEndpoints();
    if (app.net_target != .ended or app.net_visible != 0) return false;
    updateEndpoints();
    if (app.net_target != .ended or app.net_visible != 0) return false;
    const esc: c.MSG = .{ .message = c.WM_KEYDOWN, .wParam = c.VK_ESCAPE };
    return shortcut(&esc) and app.net_target == .manual and app.net_filter == .all;
}

fn clientBounds(h: c.HWND) ?c.RECT {
    var r: c.RECT = undefined;
    if (c.GetWindowRect(h, &r) == 0) return null;
    _ = c.MapWindowPoints(null, app.window, @ptrCast(&r), 2);
    return r;
}

fn smokeApplicationFilter(index: usize, own: model.Identity) void {
    const prior = app.app_visible;
    var text: [24]u16 = undefined;
    const focused = smokeSearchFocus(app.app_filter);
    _ = c.SetWindowTextW(app.app_filter, win.decimal("pid:{d}", .{own.pid}, &text));
    const exact = app.page == .applications and app.app_visible == 1 and app.app_indices[0] == index;
    _ = c.SetWindowTextW(app.app_filter, w("pid:unavailable"));
    const rejected = app.app_visible == 0;
    const esc: c.MSG = .{ .message = c.WM_KEYDOWN, .wParam = c.VK_ESCAPE };
    const restored = shortcut(&esc) and app.page == .applications and app.app_visible == prior and c.GetFocus() == app.apps_list;
    const passed = focused and exact and rejected and restored;
    smokeExpect(passed, "application filter lost exact PID, focus, or Escape");
    if (passed) smokeLog("Native application filter kept page focus, matched exact PID and cleared on Escape\r\n");
}

fn smokeApplicationSort(index: usize, own: model.Identity) void {
    setInventorySelection(app.apps_list, app.app_visible, index);
    const column = @backingInt(inventory_order.AppColumn.pid_or_count);
    var ordered = true;
    for ([_]bool{ false, true }) |descending| {
        smokeHeaderClick(app.apps_list, apps_list_id, column);
        ordered = ordered and smokeArrow(app.apps_list, column, descending);
        if (selectedApplicationKey()) |key| {
            ordered = ordered and key == .process and own.same(key.process);
        } else ordered = false;
        const rows = &app.app_rows[app.front];
        const indices = app.app_indices[0..app.app_visible];
        if (indices.len > 1) for (indices[0 .. indices.len - 1], indices[1..]) |i, j| {
            const a, const b = .{ rows.rows[i].identity.pid, rows.rows[j].identity.pid };
            if (if (descending) a < b else a > b) ordered = false;
        };
    }
    app.app_sort = null;
    updateApps();
    sortMarker(app.apps_list, null, false);
    smokeExpect(ordered, "application sorting reordered incorrectly or failed to preserve selected identity");
    if (ordered) smokeLog("Native application PID sort kept verified selection and changed direction\r\n");
}

fn smokeApplicationNavigation(index: usize, own: model.Identity) void {
    setInventorySelection(app.apps_list, app.app_rows[app.front].count, index);
    var click: c.NMITEMACTIVATE = .{
        .hdr = .{ .hwndFrom = app.apps_list, .idFrom = apps_list_id, .code = c.ZT_DOUBLECLICK },
        .iItem = -1,
    };
    _ = c.SendMessageW(app.window, c.WM_NOTIFY, apps_list_id, @bitCast(@intFromPtr(&click)));
    const ignored_blank = app.page == .applications;
    click.iItem = @intCast(index);
    _ = c.SendMessageW(app.window, c.WM_NOTIFY, apps_list_id, @bitCast(@intFromPtr(&click)));
    const clicked = app.page == .processes and if (selected()) |row| own.same(row.counters.id) else false;
    switchPage(.applications);
    setInventorySelection(app.apps_list, app.app_rows[app.front].count, index);
    const key: c.MSG = .{ .message = c.WM_KEYDOWN, .wParam = c.VK_RETURN };
    const pressed = shortcut(&key) and app.page == .processes and if (selected()) |row| own.same(row.counters.id) else false;
    switchPage(.applications);
    const passed = ignored_blank and clicked and pressed;
    smokeExpect(passed, "application activation did not select the verified process or ignored an empty row incorrectly");
    if (passed) smokeLog("Native application Enter and double-click selected the verified owner process; blank click ignored\r\n");
}

fn smokeAppHistoryClear(index: usize) void {
    var text: [48]u16 = undefined;
    const before = applicationCell(index, 7, &text) orelse w("--");
    if (std.mem.eql(u16, before, w("--"))) {
        smokeExpect(false, "could not establish sampled history before clear");
        return;
    }
    const rows_before = c.SendMessageW(app.apps_list, c.LVM_GETITEMCOUNT, 0, 0);
    smokePage(app_history_reset_id, app.app_history_reset_button);
    app.smoke_history_baseline = .waiting;
    const after = applicationCell(index, 7, &text) orelse w("not found");
    const hidden = std.mem.eql(u16, after, w("--"));
    const pid = applicationCell(index, 2, &text) orelse w("--");
    const live = !std.mem.eql(u16, pid, w("--")) and rows_before == c.SendMessageW(app.apps_list, c.LVM_GETITEMCOUNT, 0, 0);
    const passed = !appHistoryCurrent() and hidden and live;
    smokeExpect(passed, "clearing app history showed stale history or discarded live rows");
    if (passed) smokeLog("Native app history clear hid stale totals without dropping live application rows\r\n");
}

fn smokeNavigation() void {
    var original: c.RECT = undefined;
    var sizing: c.MINMAXINFO = std.mem.zeroes(c.MINMAXINFO);
    _ = c.SendMessageW(app.window, c.WM_GETMINMAXINFO, 0, @bitCast(@intFromPtr(&sizing)));
    const minimum = minimumDeskWindow(app.dpi) orelse {
        smokeExpect(false, "minimum desktop window could not be resolved");
        return;
    };
    const flags = c.SWP_NOMOVE | c.SWP_NOZORDER | c.SWP_NOACTIVATE;
    if (sizing.ptMinTrackSize.x < minimum.x or sizing.ptMinTrackSize.y < minimum.y or
        c.GetWindowRect(app.window, &original) == 0 or
        c.SetWindowPos(app.window, null, 0, 0, sizing.ptMinTrackSize.x, sizing.ptMinTrackSize.y, flags) == 0)
    {
        smokeExpect(false, "could not test minimum desktop window size");
        return;
    }
    defer _ = c.SetWindowPos(app.window, null, 0, 0, original.right - original.left, original.bottom - original.top, flags);
    var bounds: c.RECT = undefined;
    if (c.GetClientRect(app.window, &bounds) == 0 or bounds.right < px(minimum_client_width) or bounds.bottom < px(minimum_client_height)) {
        smokeExpect(false, "minimum desktop window did not reserve the expected client area");
        return;
    }
    const first = clientBounds(app.processes_tab) orelse {
        smokeExpect(false, "first navigation bounds could not be measured");
        return;
    };
    const last = clientBounds(app.gpu_tab) orelse {
        smokeExpect(false, "last navigation bounds could not be measured");
        return;
    };
    if (last.top <= first.top) {
        smokeExpect(false, "minimum width did not wrap navigation");
        return;
    }
    for ([_]c.HWND{ app.run_task, app.gpu_tab, app.edit, app.detail, app.list, app.startup_settings, app.startup_list, app.app_filter, app.app_recent_history_button, app.app_history_reset_button, app.gpu_list, app.gpu_info_button, app.gpu_memory_list, app.graph }) |control| {
        const r = clientBounds(control) orelse {
            smokeExpect(false, "minimum desktop client control could not be measured");
            return;
        };
        if (r.left < 0 or r.top < 0 or r.right > bounds.right or r.bottom > bounds.bottom or
            r.right - r.left < px(20) or r.bottom - r.top < px(20))
        {
            smokeExpect(false, "minimum desktop window clipped or collapsed a core control");
            return;
        }
    }
    smokeLog("Native minimum desktop window preserves wrapped navigation and core control bounds\r\n");
}

fn advanceTabFocus(reverse: bool) void {
    if (c.GetNextDlgTabItem(app.window, c.GetFocus(), @intFromBool(reverse))) |next|
        _ = c.SetFocus(next);
}

fn smokeTabOrder() void {
    defer switchPage(.processes);
    const cases = [_]struct { Page, []const c.HWND }{
        .{ .endpoints, &.{ app.net_tab, app.file_tab, app.cores_tab, app.gpu_tab, app.net_pid_edit, app.net_list, app.run_task } },
        .{ .devices, &.{ app.gpu_tab, app.device_details_button, app.device_track_button, app.device_list, app.run_task } },
        .{ .processes, &.{ app.gpu_tab, app.edit, app.tree_toggle, app.detail, app.list, app.run_task } },
    };
    for (cases) |case| {
        const page, const order = case;
        switchPage(page);
        _ = c.SetFocus(order[0]);
        if (c.GetFocus() != order[0]) {
            smokeExpect(false, "could not establish desktop tab focus");
            return;
        }
        for (order[1..]) |expected| {
            advanceTabFocus(false);
            if (c.GetFocus() != expected) {
                smokeExpect(false, "forward tab entered the wrong or a hidden control");
                return;
            }
        }
        var i = order.len - 1;
        while (i > 0) {
            i -= 1;
            advanceTabFocus(true);
            if (c.GetFocus() != order[i]) {
                smokeExpect(false, "reverse tab entered the wrong or a hidden control");
                return;
            }
        }
    }
    smokeLog("Native forward and reverse tab focus followed navigation and visible page controls\r\n");
}

fn runNewTask() void {
    var buf: [1024]u16 = undefined;
    const path = (task_launcher.choose(app.window, &buf) catch {
        _ = c.MessageBoxW(app.window, w("The file picker did not return a program."), w("Run task"), c.MB_OK);
        return;
    }) orelse return;
    var args_buf: [1024]u16 = undefined;
    const args = (task_launcher.arguments(app.window, &args_buf) catch {
        _ = c.MessageBoxW(app.window, w("The arguments dialog could not open."), w("Run task"), c.MB_OK);
        return;
    }) orelse return;
    const prompt = std.mem.concatWithSentinel(alloc, u16, &.{
        w("Run this program as the current user?\r\n\r\n"),
        path,
        if (args.len > 0) w("\r\n\r\nArguments: ") else w(""),
        args,
    }, 0) catch return;
    defer alloc.free(prompt);
    if (c.MessageBoxW(app.window, prompt.ptr, w("Confirm Run task"), c.MB_YESNO | c.MB_DEFBUTTON2) != c.IDYES) return;
    const process = task_launcher.spawn(alloc, path, .{ .user = args }) catch {
        _ = c.MessageBoxW(app.window, w("Could not start that local executable."), w("Run task"), c.MB_OK | c.MB_ICONWARNING);
        return;
    };
    _ = c.CloseHandle(process.hThread);
    _ = c.CloseHandle(process.hProcess);
    request();
}

fn historyFixtureProc(h: c.HWND, message: c.UINT, wp: c.WPARAM, lp: c.LPARAM) callconv(.winapi) c.LRESULT {
    switch (message) {
        c.WM_TIMER => {
            _ = c.DestroyWindow(h);
            return 0;
        },
        c.WM_DESTROY => {
            c.PostQuitMessage(0);
            return 0;
        },
        else => return c.DefWindowProcW(h, message, wp, lp),
    }
}

fn historyWindowFixture() c_int {
    const instance = c.GetModuleHandleW(null);
    const wc: c.WNDCLASSW = .{
        .lpfnWndProc = historyFixtureProc,
        .hInstance = instance,
        .lpszClassName = history_fixture_class,
    };
    if (c.RegisterClassW(&wc) == 0) return 1;
    const h = c.CreateWindowExW(0, history_fixture_class, w("Zigtask history fixture"), c.WS_OVERLAPPEDWINDOW, c.CW_USEDEFAULT, c.CW_USEDEFAULT, 240, 120, null, null, instance, null) orelse return 1;
    if (c.SetTimer(h, 1, 17_000, null) == 0) {
        _ = c.DestroyWindow(h);
        return 1;
    }
    _ = c.ShowWindow(h, c.SW_SHOWNOACTIVATE);
    var msg: c.MSG = undefined;
    while (true) {
        const result = c.GetMessageW(&msg, null, 0, 0);
        if (result <= 0) return if (result == 0) 0 else 1;
        _ = c.DispatchMessageW(&msg);
    }
}

fn spawnHistoryFixture() ?c.PROCESS_INFORMATION {
    var path: [32768]u16 = undefined;
    const length = c.GetModuleFileNameW(null, &path, path.len);
    if (length == 0 or length >= path.len) return null;
    const process = task_launcher.spawn(alloc, path[0..length :0], .{ .user = w("--disposable-history-window") }) catch return null;
    _ = c.CloseHandle(process.hThread);
    return process;
}

fn closeObservedHistoryFixture() bool {
    const fixture = app.smoke_history_fixture orelse return false;
    const rows = &app.app_rows[app.front];
    const observed = for (rows.items()) |*row| {
        if (fixture.dwProcessId == row.identity.pid) break true;
    } else false;
    app.smoke_history_fixture_seen = app.smoke_history_fixture_seen or observed;
    if (!app.smoke_history_fixture_seen) return false;
    if (c.WaitForSingleObject(fixture.hProcess, 0) == c.WAIT_OBJECT_0) return true;
    const hwnd = c.FindWindowW(history_fixture_class, null) orelse return false;
    var pid: c.DWORD = 0;
    if (c.GetWindowThreadProcessId(hwnd, &pid) == 0 or pid != fixture.dwProcessId) return false;
    if (c.PostMessageW(hwnd, c.WM_CLOSE, 0, 0) == 0) return false;
    return c.WaitForSingleObject(fixture.hProcess, 1000) == c.WAIT_OBJECT_0;
}

fn disposableTreeFixture() c_int {
    var path: [32768]u16 = undefined;
    const len = c.GetModuleFileNameW(null, &path, path.len);
    if (len == 0 or len >= path.len) return 1;
    // Keep timestamps distinct even on coarse clocks in hosted test sessions.
    c.Sleep(75);
    const fixture_child = task_launcher.spawn(alloc, path[0..len :0], .disposable_fixture) catch return 1;
    _ = c.CloseHandle(fixture_child.hThread);
    defer _ = c.CloseHandle(fixture_child.hProcess);
    // Both the child and the parent have built-in bounded lifetimes.
    c.Sleep(17_000);
    return 0;
}

fn smokeEndTree() bool {
    const hidden = menus.createProcessMenu(true, false, false) orelse return false;
    defer _ = c.DestroyMenu(hidden);
    const enabled = menus.createProcessMenu(true, true, false) orelse return false;
    defer _ = c.DestroyMenu(enabled);
    const hidden_state = c.GetMenuState(hidden, menus.end_tree_command, c.MF_BYCOMMAND);
    const active_state = c.GetMenuState(enabled, menus.end_tree_command, c.MF_BYCOMMAND);
    const missing = std.math.maxInt(c.UINT);
    if (app.allow_end_tree or hidden_state != missing or active_state == missing or active_state & c.MF_GRAYED != 0) return false;
    var path: [32768]u16 = undefined;
    const len = c.GetModuleFileNameW(null, &path, path.len);
    if (len == 0 or len >= path.len) return false;
    const fixture = task_launcher.spawn(alloc, path[0..len :0], .{ .user = w("--disposable-tree-fixture") }) catch return false;
    _ = c.CloseHandle(fixture.hThread);
    defer {
        if (c.WaitForSingleObject(fixture.hProcess, 0) == c.WAIT_TIMEOUT) _ = c.TerminateProcess(fixture.hProcess, 1);
        _ = c.CloseHandle(fixture.hProcess);
    }
    const root = sampler.currentIdentity(fixture.dwProcessId) orelse return false;
    const deadline = c.GetTickCount64() +| 3000;
    const observed = while (c.GetTickCount64() < deadline) {
        const plan = process_actions.captureTree(alloc, root) catch {
            c.Sleep(20);
            continue;
        };
        if (plan.count > 2) return false;
        if (plan.count == 2) break plan;
        c.Sleep(20);
    } else return false;
    const child_id = observed.leafFirst(0);
    const pinned = sampler.openLive(child_id) orelse return false;
    defer _ = c.CloseHandle(pinned);
    var child_image: [32768]u16 = undefined;
    const loaded = sampler.detailsFor(child_id, &child_image, null) orelse return false;
    const child_path = loaded.image orelse return false;
    if (ordinalOrder(child_path, path[0..len]) != .eq) return false;
    if (process_actions.TreeTermination.prepare(observed, false)) |unwanted| {
        var wrong = unwanted;
        wrong.deinit();
        return false;
    } else |err| if (err != error.Denied) return false;
    var prepared = process_actions.TreeTermination.prepare(observed, true) catch return false;
    defer prepared.deinit();
    var changed = observed;
    changed.entries[1].born +%= 1;
    const cancel = std.atomic.Value(bool).init(false);
    if (prepared.submit(changed, &cancel)) |_| return false else |err| if (err != error.PlanChanged) return false;
    if (c.WaitForSingleObject(fixture.hProcess, 0) != c.WAIT_TIMEOUT or c.WaitForSingleObject(pinned, 0) != c.WAIT_TIMEOUT) return false;
    const fresh = process_actions.captureTree(alloc, root) catch return false;
    const sent = prepared.submit(fresh, &cancel) catch return false;
    return sent.requested == 2 and sent.planned == 2 and
        c.WaitForSingleObject(pinned, 3000) == c.WAIT_OBJECT_0 and
        c.WaitForSingleObject(fixture.hProcess, 3000) == c.WAIT_OBJECT_0;
}

fn smokeEndTask() void {
    var path: [32768]u16 = undefined;
    const len = c.GetModuleFileNameW(null, &path, path.len);
    if (len == 0 or len >= path.len) {
        smokeExpect(false, "smoke could not identify its own executable");
        return;
    }
    smokeExpect(c.zt_argument_template_valid(app.window) != 0, "could not create the native argument dialog controls");
    const probe = task_launcher.spawn(alloc, path[0..len :0], .{ .user = w("--argument-probe") }) catch {
        smokeExpect(false, "could not launch owned executable with optional argument");
        return;
    };
    _ = c.CloseHandle(probe.hThread);
    const waited = c.WaitForSingleObject(probe.hProcess, 5000);
    var probe_exit: c.DWORD = 0;
    const passed_probe = waited == c.WAIT_OBJECT_0 and c.GetExitCodeProcess(probe.hProcess, &probe_exit) != 0 and probe_exit == 42;
    if (waited == c.WAIT_TIMEOUT) _ = c.TerminateProcess(probe.hProcess, 1);
    _ = c.CloseHandle(probe.hProcess);
    smokeExpect(passed_probe, "explicit argument tail did not reach the owned executable");
    if (passed_probe) smokeLog("Native explicit argument tail reached owned probe executable\r\n");

    const affinity_control = affinity_dialog.smoke(app.window);
    smokeExpect(affinity_control, "affinity picker failed to preselect, clear or reject empty selection");
    if (affinity_control) smokeLog("Native affinity picker preserved sparse CPU IDs and refused an empty selection\r\n");

    const child_info = task_launcher.spawn(alloc, path[0..len :0], .disposable_fixture) catch {
        smokeExpect(false, "smoke could not start the disposable executable through the task launcher");
        return;
    };
    defer _ = c.CloseHandle(child_info.hProcess);
    _ = c.CloseHandle(child_info.hThread);
    var created: c.FILETIME = undefined;
    var ended: c.FILETIME = undefined;
    var kernel: c.FILETIME = undefined;
    var user: c.FILETIME = undefined;
    if (c.GetProcessTimes(child_info.hProcess, &created, &ended, &kernel, &user) == 0) {
        smokeExpect(false, "smoke disposable child identity missing");
        return;
    }
    const key: model.Identity = .{ .pid = child_info.dwProcessId, .born = win.ticks(created) };
    smokeExpect(process_actions.setSelectedPriority(key, false, .below) == .denied, "priority change was not opt-in");
    smokeExpect(process_actions.setSelectedPriority(.{ .pid = key.pid, .born = key.born +% 1 }, true, .below) == .stale, "priority change accepted stale process identity");
    const changed = process_actions.setSelectedPriority(key, true, .below) == .priority_set and
        c.GetPriorityClass(child_info.hProcess) == c.BELOW_NORMAL_PRIORITY_CLASS;
    smokeExpect(changed, "priority change did not affect the disposable child");
    if (changed) smokeLog("Guarded priority change checked on the disposable child only\r\n");
    smokeExpect(process_actions.setSelectedEco(key, false, true) == .denied, "EcoQoS change was not opt-in");
    smokeExpect(process_actions.setSelectedEco(.{ .pid = key.pid, .born = key.born +% 1 }, true, true) == .stale, "EcoQoS accepted stale process identity");
    switch (process_actions.setSelectedEco(key, true, true)) {
        .eco_set => {
            if (process_actions.queryEco(child_info.hProcess)) |on| smokeExpect(on, "disposable child EcoQoS state not applied");
            smokeExpect(process_actions.setSelectedEco(key, true, false) == .eco_set, "disposable child EcoQoS could not be disabled");
            if (process_actions.queryEco(child_info.hProcess)) |on| smokeExpect(!on, "disposable child throttling still active");
            smokeLog("Execution throttling changed on the disposable child only\r\n");
        },
        .eco_unsupported => smokeLog("Execution throttling unsupported; policy tests still exercised\r\n"),
        else => smokeExpect(false, "disposable child EcoQoS not allowed"),
    }
    if (c.GetActiveProcessorGroupCount() == 1) {
        const masks = process_actions.queryAffinity(key);
        var ok = false;
        if (masks) |original| {
            const one_cpu = @as(usize, 1) << @intCast(@ctz(original.current));
            const stale: model.Identity = .{ .pid = key.pid, .born = key.born +% 1 };
            const denied = process_actions.setSelectedAffinity(key, false, one_cpu) == .denied and
                process_actions.setSelectedAffinity(stale, true, one_cpu) == .stale and
                process_actions.setSelectedAffinity(key, true, 0) == .invalid_affinity;
            const applied = process_actions.setSelectedAffinity(key, true, one_cpu) == .affinity_set;
            const single = process_actions.queryAffinity(key);
            const restored = process_actions.setSelectedAffinity(key, true, original.current) == .affinity_set;
            const after = process_actions.queryAffinity(key);
            ok = denied and applied and single != null and single.?.current == one_cpu and
                restored and after != null and after.?.current == original.current;
        }
        smokeExpect(ok, "affinity change or restoration failed in disposable owned child");
        if (ok) smokeLog("Guarded native affinity checked and restored on the disposable child only\r\n");
    } else smokeLog("Native affinity disabled on multi-group topology\r\n");
    smokeExpect(process_actions.endSelected(key, false) == .denied, "end task was not opt-in");
    smokeExpect(process_actions.endSelected(.{ .pid = key.pid, .born = key.born +% 1 }, true) == .stale, "end task accepted stale process identity");
    smokeExpect(process_actions.endSelected(key, true) == .request_sent, "disposable same-user child not accepted");
    const exited = c.WaitForSingleObject(child_info.hProcess, 3000) == c.WAIT_OBJECT_0;
    smokeExpect(exited, "disposable child did not terminate");
    if (exited) smokeLog("Guarded End task checked on the disposable child only\r\n");
}

fn confirmPriority() void {
    if (!app.allow_priority or app.page != .processes) return;
    const row = selected() orelse {
        _ = c.MessageBoxW(app.window, w("Select a process first."), w("Process priority"), c.MB_OK);
        return;
    };
    // The popup runs a message loop. Preserve both identity and label up front.
    const id = row.counters.id;
    var label: [260]u16 = undefined;
    const n = name(row).len;
    @memcpy(label[0..n], name(row));
    const menu = c.CreatePopupMenu() orelse return;
    defer _ = c.DestroyMenu(menu);
    if (c.AppendMenuW(menu, c.MF_STRING, 1, w("Below normal")) == 0 or
        c.AppendMenuW(menu, c.MF_STRING, 2, w("Normal")) == 0 or
        c.AppendMenuW(menu, c.MF_STRING, 3, w("Above normal")) == 0) return;
    var rc: c.RECT = undefined;
    if (c.GetWindowRect(app.priority, &rc) == 0) return;
    const choice = c.TrackPopupMenuEx(menu, c.TPM_RETURNCMD | c.TPM_NONOTIFY, rc.left, rc.bottom, app.window, null);
    const level: process_actions.Priority = switch (choice) {
        1 => .below,
        2 => .normal,
        3 => .above,
        else => return,
    };
    var scratch: [128]u16 = undefined;
    const desc = win.decimal("\r\nPID {d}\r\nSet priority to {s}?", .{
        id.pid,
        switch (level) {
            .below => "Below normal",
            .normal => "Normal",
            .above => "Above normal",
        },
    }, &scratch);
    const prompt = std.mem.concatWithSentinel(alloc, u16, &.{ label[0..n], desc }, 0) catch return;
    defer alloc.free(prompt);
    if (c.MessageBoxW(app.window, prompt.ptr, w("Confirm priority change"), c.MB_YESNO | c.MB_DEFBUTTON2) != c.IDYES) return;
    const result = process_actions.setSelectedPriority(id, app.allow_priority, level);
    if (result != .priority_set) {
        _ = c.MessageBoxW(app.window, w("Could not verify or change this process priority."), w("Process priority"), c.MB_OK);
    } else request();
}

fn confirmEco() void {
    @setEvalBranchQuota(3000);
    if (!app.allow_eco or app.page != .processes) return;
    const row = selected() orelse return;
    const id = row.counters.id;
    var label: [260]u16 = undefined;
    const len = name(row).len;
    @memcpy(label[0..len], name(row));

    const menu = c.CreatePopupMenu() orelse return;
    defer _ = c.DestroyMenu(menu);
    if (c.AppendMenuW(menu, c.MF_STRING, 1, w("Enable execution throttling (EcoQoS)")) == 0 or
        c.AppendMenuW(menu, c.MF_STRING, 2, w("Disable execution throttling")) == 0) return;
    var rc: c.RECT = undefined;
    if (c.GetWindowRect(app.eco, &rc) == 0) return;
    const selected_mode = c.TrackPopupMenuEx(menu, c.TPM_RETURNCMD | c.TPM_NONOTIFY, rc.left, rc.bottom, app.window, null);
    const throttle = switch (selected_mode) {
        1 => true,
        2 => false,
        else => return,
    };
    var temp: [128]u16 = undefined;
    const desc = win.decimal("\r\nPID {d}\r\n{s} execution throttling?", .{ id.pid, if (throttle) "Enable" else "Disable" }, &temp);
    const prompt = std.mem.concatWithSentinel(alloc, u16, &.{ label[0..len], desc }, 0) catch return;
    defer alloc.free(prompt);
    if (c.MessageBoxW(app.window, prompt.ptr, w("Confirm EcoQoS"), c.MB_YESNO | c.MB_DEFBUTTON2) != c.IDYES) return;
    const result = process_actions.setSelectedEco(id, app.allow_eco, throttle);
    const message = switch (result) {
        .eco_set => w("Windows accepted the execution throttling change."),
        .eco_unsupported => w("Execution throttling is unsupported on this Windows build."),
        else => w("Could not verify or change this process's execution throttling."),
    };
    _ = c.MessageBoxW(app.window, message, w("EcoQoS"), c.MB_OK);
}

fn confirmAffinity() void {
    if (!app.allow_affinity or app.page != .processes) return;
    const row = selected() orelse return;
    const id = row.counters.id;
    const caption = row.name;
    const masks = process_actions.queryAffinity(id) orelse {
        _ = c.MessageBoxW(app.window, w("Affinity requires a verified process on a single processor group."), w("Processor affinity"), c.MB_OK);
        return;
    };
    const mask = (affinity_dialog.choose(app.window, masks) catch {
        _ = c.MessageBoxW(app.window, w("Could not open the processor picker."), w("Processor affinity"), c.MB_OK);
        return;
    }) orelse return;
    if (mask == masks.current) return;
    var text: [144]u16 = undefined;
    const detail = win.decimal("\r\nPID {d}\r\nUse the selected {d} logical CPU(s)?", .{ id.pid, @popCount(mask) }, &text);
    const prompt = std.mem.concatWithSentinel(alloc, u16, &.{ std.mem.sliceTo(&caption, 0), detail }, 0) catch return;
    defer alloc.free(prompt);
    if (c.MessageBoxW(app.window, prompt.ptr, w("Confirm processor affinity"), c.MB_YESNO | c.MB_DEFBUTTON2) != c.IDYES) return;
    if (process_actions.setSelectedAffinity(id, app.allow_affinity, mask) != .affinity_set) {
        _ = c.MessageBoxW(app.window, w("Windows could not verify or apply that affinity."), w("Processor affinity"), c.MB_OK);
    } else request();
}

fn updateSummary() void {
    if (app.session_scope) |scope| {
        var scoped: [144]u16 = undefined;
        const message = if (scope.valid)
            win.decimal("Session {d}: {d} sampled processes    |    Esc clears session filter", .{ scope.expected.id, app.order.items.len }, &scoped)
        else
            w("Session changed or could not be verified. Esc clears the session filter.");
        _ = c.SetWindowTextW(app.summary, message);
        return;
    }
    const s = snapshot();
    var cpu: [48]u8 = undefined;
    var ram: [80]u8 = undefined;
    const usage = if (s.cpu) |v| std.mem.print(&cpu, "{d}.{d}%", .{ v / 10, v % 10 }) catch "?" else "--";
    const memory = if (s.memory) |m| std.mem.print(&ram, "{d} / {d} MiB", .{ (m.ullTotalPhys -| m.ullAvailPhys) / 1048576, m.ullTotalPhys / 1048576 }) catch "?" else "--";
    var title: [256]u16 = undefined;
    _ = c.SetWindowTextW(app.summary, win.decimal("CPU  {s}     Memory  {s}     Processes  {d}{s}{s}", .{
        usage,                                                                    memory, s.rows.items.len, if (s.truncated) "+" else "",
        if (app.refresh_mode == .paused) "     Auto-refresh paused (F5)" else "",
    }, &title).ptr);
}

fn smokeLog(text: []const u8) void {
    const out = c.GetStdHandle(c.STD_OUTPUT_HANDLE);
    if (out == null or out == c.INVALID_HANDLE_VALUE) return;
    var written: c.DWORD = 0;
    _ = c.WriteFile(out, text.ptr, @intCast(text.len), &written, null);
}

fn smokeExpect(ok: bool, comptime failure: []const u8) void {
    if (ok) return;
    app.passed = false;
    smokeLog("FAIL: " ++ failure ++ "\r\n");
}

fn smokePage(id: usize, control: c.HWND) void {
    // Exercise the window command handler without requiring a foreground desktop.
    _ = c.SendMessageW(app.window, c.WM_COMMAND, id | (c.BN_CLICKED << 16), @bitCast(@intFromPtr(control)));
}

fn smokeSessionProcessScope(session: session_model.Identity, own: model.Identity) bool {
    const stale = session_model.Identity{ .id = session.id, .logon = session.logon +% 1 };
    if (showSessionProcesses(stale)) return false;
    _ = c.SetWindowTextW(app.edit, w(""));
    const sort_col = @backingInt(inventory_order.UserColumn.id);
    smokeHeaderClick(app.users_list, users_list_id, sort_col);
    smokeHeaderClick(app.users_list, users_list_id, sort_col);
    const rows = app.user_rows[app.front].slice();
    const visible_index = for (app.user_indexes[0..app.user_visible], 0..) |source, i| {
        const row = &rows[source];
        if (session.same(.{ .id = row.id, .logon = row.logon orelse 0 })) break i;
    } else return false;
    setInventorySelection(app.users_list, app.user_visible, visible_index);
    var invoke: c.NMHDR = .{ .hwndFrom = app.users_list, .idFrom = users_list_id, .code = c.ZT_DOUBLECLICK };
    _ = c.SendMessageW(app.window, c.WM_NOTIFY, users_list_id, @bitCast(@intFromPtr(&invoke)));
    const own_visible = processIndex(own) != null and app.page == .processes and
        c.IsWindowEnabled(app.tree_toggle) == 0;
    const only_session = for (app.order.items) |index| {
        if (snapshot().rows.items[index].session != session.id) break false;
    } else true;
    const esc: c.MSG = .{ .message = c.WM_KEYDOWN, .wParam = c.VK_ESCAPE };
    const cleared = shortcut(&esc) and app.session_scope == null and c.IsWindowEnabled(app.tree_toggle) != 0;
    switchPage(.users);
    return own_visible and only_session and cleared;
}

fn smokeHeaderClick(list: c.HWND, id: usize, column: i32) void {
    var notice: c.NMLISTVIEW = .{ .hdr = .{ .hwndFrom = list, .idFrom = id, .code = c.ZT_COLUMN }, .iSubItem = column };
    _ = c.SendMessageW(app.window, c.WM_NOTIFY, id, @bitCast(@intFromPtr(&notice)));
}

fn smokeArrow(list: c.HWND, column: usize, descending: bool) bool {
    const header = headerOf(list) orelse return false;
    var item: c.HDITEMW = .{ .mask = c.HDI_FORMAT };
    if (c.SendMessageW(header, c.HDM_GETITEMW, column, @bitCast(@intFromPtr(&item))) == 0) return false;
    const expected: c_int = if (descending) c.HDF_SORTDOWN else c.HDF_SORTUP;
    return (item.fmt & (c.HDF_SORTUP | c.HDF_SORTDOWN)) == expected;
}

fn smokeParentNavigation() void {
    const with_parent = menus.createProcessMenu(true, false, true) orelse {
        smokeExpect(false, "could not create native parent navigation menu");
        return;
    };
    defer _ = c.DestroyMenu(with_parent);
    const state = c.GetMenuState(with_parent, @backingInt(ProcessCommand.parent), c.MF_BYCOMMAND);
    smokeExpect(state != std.math.maxInt(c.UINT) and state & c.MF_GRAYED == 0, "verified parent menu item was not available");
    const self = snapshot().lookup(c.GetCurrentProcessId()) orelse return;
    const id = self.counters.id;
    const parent = sampledParent(self) orelse {
        smokeLog("Live parent unavailable; native menu and model ownership checks ran\r\n");
        return;
    };
    if (!sampler.stillLive(parent)) {
        smokeLog("Live parent exited; native menu and model ownership checks ran\r\n");
        return;
    }
    const prior = if (selected()) |row| row.counters.id else null;
    defer setInventorySelection(app.list, app.order.items.len, if (prior) |old| processIndex(old) else null);
    const stale: model.Identity = .{ .pid = parent.pid, .born = parent.born +% 1 };
    const ok = !followSampledParent(id, stale) and followSampledParent(id, parent);
    smokeExpect(ok, "live parent navigation did not refuse stale identity or select the actual row");
    if (ok) smokeLog("Native process navigation selected a verified live parent and rejected a stale identity\r\n");
}

fn smokeParentColumn() bool {
    const index = @backingInt(Column.parent_pid);
    if (columnWidth(index) != 0 or app.order.items.len == 0) return false;
    smokePage(column_command + index, null);
    if (columnWidth(index) <= 0 or viewPreferences().hidden_columns & Column.parent_pid.bit() != 0) return false;
    const rows = snapshot().rows.items;
    const own = snapshot().lookup(c.GetCurrentProcessId()) orelse return false;
    const own_index = processIndex(own.counters.id) orelse return false;
    setInventorySelection(app.list, app.order.items.len, own_index);
    for ([_]bool{ false, true }) |descending| {
        smokeHeaderClick(app.list, list_id, index);
        if (!smokeArrow(app.list, index, descending) or !std.meta.eql((selected() orelse return false).counters.id, own.counters.id)) return false;
        for (app.order.items[0 .. app.order.items.len - 1], app.order.items[1..]) |a, b| {
            if (if (descending) rows[a].parent < rows[b].parent else rows[a].parent > rows[b].parent) return false;
        }
    }
    smokePage(column_command + index, null);
    return columnWidth(index) == 0 and app.sort.column == .name and smokeArrow(app.list, @backingInt(Column.name), false);
}

fn smokeCpuTimeColumn() bool {
    const index = @backingInt(Column.cpu_time);
    if (columnWidth(index) != 0 or app.order.items.len == 0) return false;
    smokePage(column_command + index, null);
    if (columnWidth(index) <= 0) return false;
    const rows = snapshot().rows.items;
    const own = snapshot().lookup(c.GetCurrentProcessId()) orelse return false;
    const own_ticks = cpuTime(own) orelse return false;
    var text: [24]u16 = undefined;
    const parts = view.cpuDuration(own_ticks);
    var expected: [24]u16 = undefined;
    if (!std.mem.eql(u16, cell(own, index, &text), win.decimal("{d}:{d:0>2}:{d:0>2}", .{ parts.hours, parts.minutes, parts.seconds }, &expected))) return false;
    for ([_]bool{ true, false }) |descending| {
        smokeHeaderClick(app.list, list_id, index);
        if (!smokeArrow(app.list, index, descending)) return false;
        for (app.order.items[0 .. app.order.items.len - 1], app.order.items[1..]) |a, b| {
            const left = cpuTime(&rows[a]);
            const right = cpuTime(&rows[b]);
            if (right) |next| {
                const previous = left orelse return false;
                if (if (descending) previous < next else previous > next) return false;
            }
        }
    }
    smokePage(column_command + index, null);
    return columnWidth(index) == 0 and app.sort.column == .name;
}

fn smokeColumnMenu() bool {
    const header = headerOf(app.list) orelse return false;
    var rect: c.RECT = undefined;
    if (c.GetWindowRect(header, &rect) == 0) return false;
    const top: c.POINT = .{ .x = rect.left + 1, .y = rect.top + 1 };
    const below: c.POINT = .{ .x = rect.left + 1, .y = rect.bottom };
    const keyboard: c.POINT = .{ .x = -1, .y = -1 };
    if (columnMenuAnchor(header, top) == null or columnMenuAnchor(app.list, top) == null or
        columnMenuAnchor(app.list, below) != null or columnMenuAnchor(app.list, keyboard) != null or
        columnMenuAnchor(header, keyboard) == null) return false;
    const mask = hiddenProcessColumns();
    const popup = menus.createColumnMenu(mask) orelse return false;
    defer _ = c.DestroyMenu(popup);
    if (c.GetMenuItemCount(popup) != Column.count - Column.fixed_count) return false;
    for (Column.fixed_count..Column.count) |i| {
        const column: Column = @fromBackingInt(@as(u8, @intCast(i)));
        const state = c.GetMenuState(popup, @intCast(column_command + i), c.MF_BYCOMMAND);
        if (state == std.math.maxInt(c.UINT) or (state & c.MF_CHECKED != 0) != (mask & column.bit() == 0)) return false;
    }
    return true;
}

fn smokeProcessDiagnostics(own: *const sampler.Row) void {
    const threads = smokeThreadInventory(own.counters.id);
    smokeExpect(threads, "Native thread inventory did not verify its own thread or reject stale process identity");
    if (threads) smokeLog("Native process threads read the current thread CPU time and rejected stale ownership\r\n");
    const inspection = processDetailsText(own) catch null;
    defer if (inspection) |text| alloc.free(text);
    const composed = if (inspection) |text| std.mem.indexOf(u16, text, w("Reported processor groups")) != null and
        std.mem.indexOf(u16, text, w("File description (unverified)")) != null else false;
    smokeExpect(composed, "Process Details worker report did not preserve scheduling and file labels");
    const scheduling = smokeProcessScheduling(own.counters.id);
    smokeExpect(scheduling, "Native process scheduling details could not read its groups and memory priority");
    if (scheduling) smokeLog("Native process Details read its reported processor groups and memory priority\r\n");
}

fn smokeThreadInventory(id: model.Identity) bool {
    const table = alloc.create(thread_inventory.Inventory) catch return false;
    defer alloc.destroy(table);
    table.* = .{};
    const cancel: std.atomic.Value(bool) = .init(false);
    table.collect(id, &cancel);
    if (table.state != .ready and table.state != .partial) return false;
    const tid = c.GetCurrentThreadId();
    const actual = for (table.items()) |entry| {
        if (entry.tid == tid and entry.cpu_ticks != null) break true;
    } else false;
    const report = table.text(alloc) catch return false;
    defer alloc.free(report);
    const correctly_labeled = std.mem.indexOf(u16, report, w("CPU time is cumulative")) != null;
    table.collect(.{ .pid = id.pid, .born = id.born +% 1 }, &cancel);
    return actual and correctly_labeled and table.state == .gone and table.count == 0;
}

fn smokeProcessScheduling(id: model.Identity) bool {
    var path: [32768]u16 = undefined;
    const live = sampler.detailsFor(id, &path, null) orelse return false;
    if (live.image) |image| {
        const metadata = file_version.readMetadata(alloc, path[0..image.len :0]);
        const labels = if (metadata) |m| std.mem.eql(u16, m.description.get(), w("Zigtask native Windows task manager")) and
            std.mem.eql(u16, m.product.get(), w("Zigtask")) else false;
        smokeExpect(labels, "on-disk executable version labels did not match the packaged resource");
        if (labels) smokeLog("Native process Details read its on-disk description and product labels\r\n");
    } else smokeExpect(false, "Own process image path unavailable for file label smoke");
    const groups = live.groups orelse return false;
    const priority = live.memory_priority orelse return false;
    var out: [544]u16 = undefined;
    const formatted = processSchedulingText(live, &out);
    if (groups.count == 0 or priority < 1 or priority > 5) return false;
    var group_line: [64]u16 = undefined;
    const first_group = win.decimal("Reported processor groups  {d}", .{groups.ids[0]}, &group_line);
    return std.mem.indexOf(u16, formatted, first_group) != null and
        std.mem.indexOf(u16, formatted, w("Memory priority (working-set hint)")) != null;
}

fn smokeProcessPlatform() bool {
    const machine = @backingInt(Column.machine);
    const raised = @backingInt(Column.elevated);
    if (columnWidth(machine) != 0 or columnWidth(raised) != 0 or optionalProcessFields().architecture or optionalProcessFields().elevated) return false;
    smokePage(column_command + machine, null);
    defer smokePage(column_command + machine, null);
    smokePage(column_command + raised, null);
    defer smokePage(column_command + raised, null);
    if (!optionalProcessFields().architecture or !optionalProcessFields().elevated) return false;
    const own = snapshot().lookup(c.GetCurrentProcessId()) orelse return false;
    const actual = own.architecture orelse return false;
    const expected = switch (@import("builtin").cpu.arch) {
        .x86_64 => c.IMAGE_FILE_MACHINE_AMD64,
        .aarch64 => c.IMAGE_FILE_MACHINE_ARM64,
        else => return false,
    };
    if (actual.machine != expected or actual.translated) return false;
    var path: [32768]u16 = undefined;
    const detail = sampler.detailsFor(own.counters.id, &path, null) orelse return false;
    const elevated = own.elevated orelse return false;
    if (detail.elevated != elevated) return false;
    var text: [48]u16 = undefined;
    return std.mem.eql(u16, cell(own, raised, &text), if (elevated) w("Yes") else w("No"));
}

fn smokeIoColumns() bool {
    const read = @backingInt(Column.io_read);
    const written = @backingInt(Column.io_write);
    if (columnWidth(read) != 0 or columnWidth(written) != 0 or optionalProcessFields().io) return false;
    smokePage(column_command + read, null);
    const one = columnWidth(read) > 0 and optionalProcessFields().io;
    smokePage(column_command + written, null);
    smokePage(column_command + read, null);
    const other = columnWidth(read) == 0 and columnWidth(written) > 0 and optionalProcessFields().io;
    const own = snapshot().lookup(c.GetCurrentProcessId()) orelse return false;
    var value: [40]u16 = undefined;
    const text = cell(own, written, &value);
    const can_measure = snapshot().ioRate(own).second != null;
    const correct_units = if (can_measure)
        std.mem.indexOf(u16, text, w("B/s")) != null
    else
        std.mem.eql(u16, text, w("--"));
    var sorted = true;
    const view_snapshot = snapshot();
    for ([_]bool{ true, false }) |descending| {
        smokeHeaderClick(app.list, list_id, written);
        if (!smokeArrow(app.list, written, descending)) {
            sorted = false;
            break;
        }
        for (app.order.items[0 .. app.order.items.len - 1], app.order.items[1..]) |a, b| {
            const left = view_snapshot.ioRate(&view_snapshot.rows.items[a]).second;
            const right = view_snapshot.ioRate(&view_snapshot.rows.items[b]).second;
            if (right) |next| {
                const prior = left orelse {
                    sorted = false;
                    break;
                };
                if (if (descending) prior < next else prior > next) {
                    sorted = false;
                    break;
                }
            }
        }
    }
    smokePage(column_command + written, null);
    return one and other and correct_units and sorted and columnWidth(written) == 0 and !optionalProcessFields().io;
}

fn smokeHandlesColumn() bool {
    const index = @backingInt(Column.handles);
    if (columnWidth(index) != 0 or app.order.items.len < 2 or optionalProcessFields().handles) return false;
    smokePage(column_command + index, null);
    defer smokePage(column_command + index, null);
    if (columnWidth(index) <= 0 or !optionalProcessFields().handles) return false;
    const own = snapshot().lookup(c.GetCurrentProcessId()) orelse return false;
    const count = own.handles orelse return false;
    if (count == 0) return false;
    var text: [24]u16 = undefined;
    var expected: [24]u16 = undefined;
    if (!std.mem.eql(u16, cell(own, index, &text), win.decimal("{d}", .{count}, &expected))) return false;
    const rows = snapshot().rows.items;
    for ([_]bool{ true, false }) |descending| {
        smokeHeaderClick(app.list, list_id, index);
        if (!smokeArrow(app.list, index, descending)) return false;
        for (app.order.items[0 .. app.order.items.len - 1], app.order.items[1..]) |a, b| {
            const left = rows[a].handles;
            const right = rows[b].handles;
            if (right) |next| {
                const previous = left orelse return false;
                if (if (descending) previous < next else previous > next) return false;
            }
        }
    }
    return true;
}

fn smokeUsersSorting() bool {
    const rows = app.user_rows[app.front].slice();
    if (rows.len == 0) return false;
    const original = app.user_indexes[0];
    setInventorySelection(app.users_list, app.user_visible, 0);
    const column = @backingInt(inventory_order.UserColumn.id);
    defer {
        app.user_sort = null;
        updateUsers(null);
        sortMarker(app.users_list, null, false);
    }
    for ([_]bool{ false, true }) |descending| {
        smokeHeaderClick(app.users_list, users_list_id, column);
        if (!smokeArrow(app.users_list, column, descending) or selectedUserSource() != original) return false;
        const indexes = app.user_indexes[0..app.user_visible];
        for (indexes[0 .. indexes.len - 1], indexes[1..]) |a, b| {
            if (if (descending) rows[a].id < rows[b].id else rows[a].id > rows[b].id) return false;
        }
    }
    return true;
}

fn smokeStartupSorting() bool {
    const entries = app.startup_rows[app.front].items();
    const column = @backingInt(inventory_order.StartupColumn.name);
    var ok = true;
    var keep: ?u16 = null;
    if (app.startup_visible > 0) {
        keep = app.startup_index[0];
        setInventorySelection(app.startup_list, app.startup_visible, 0);
    }
    for ([_]bool{ false, true }) |descending| {
        smokeHeaderClick(app.startup_list, startup_list_id, column);
        const same_selection = if (keep) |row|
            if (inventorySelection(app.startup_list, app.startup_visible)) |i| app.startup_index[i] == row else false
        else
            true;
        ok = ok and same_selection and smokeArrow(app.startup_list, column, descending);
        const ids = app.startup_index[0..app.startup_visible];
        if (ids.len < 2) continue;
        for (ids[0 .. ids.len - 1], ids[1..]) |a, b| {
            const rel = ordinalOrder(entries[a].name.get(), entries[b].name.get());
            if (if (descending) rel == .lt else rel == .gt) ok = false;
        }
    }
    app.startup_sort = null;
    sortMarker(app.startup_list, null, false);
    updateStartup();
    return ok;
}

fn smokeServiceSorting() bool {
    const entries = serviceEntries();
    const column = @backingInt(inventory_order.ServiceColumn.display);
    setServiceSelection(0);
    const keep = selectedService();
    var ok = keep != null and keep.?.key_complete;
    for ([_]bool{ false, true }) |descending| {
        smokeHeaderClick(app.services_list, services_list_id, column);
        ok = ok and selectedService() == keep and smokeArrow(app.services_list, column, descending);
        const ids = app.service_index[0..app.service_visible];
        if (ids.len < 2) continue;
        for (ids[0 .. ids.len - 1], ids[1..]) |a, b| {
            const rel = ordinalOrder(entries[a].display.get(), entries[b].display.get());
            if (if (descending) rel == .lt else rel == .gt) ok = false;
        }
    }
    const key = serviceSelectionKey();
    app.service_sort = null;
    sortMarker(app.services_list, null, false);
    updateServices(key);
    return ok;
}

fn smokeServiceToProcess(self: model.Identity, rows: []const service_model.Row) void {
    const missing_menu = menus.createServiceMenu(true, false, .{}) orelse {
        smokeExpect(false, "could not create service context menu");
        return;
    };
    defer _ = c.DestroyMenu(missing_menu);
    const full_menu = menus.createServiceMenu(true, true, .{}) orelse {
        smokeExpect(false, "could not create service context menu with process action");
        return;
    };
    defer _ = c.DestroyMenu(full_menu);
    const command = @backingInt(menus.ServiceCommand.process);
    const disabled = c.GetMenuState(missing_menu, command, c.MF_BYCOMMAND);
    const enabled = c.GetMenuState(full_menu, command, c.MF_BYCOMMAND);
    const gated = disabled != std.math.maxInt(c.UINT) and enabled != std.math.maxInt(c.UINT) and
        disabled & c.MF_GRAYED != 0 and enabled & c.MF_GRAYED == 0;
    const absent = verifiedServiceProcess(w("Zigtask-Smoke-Nonexistent-Service-0193857"), self.pid) == null;
    const stale = model.Identity{ .pid = self.pid, .born = self.born +% 1 };
    const denied = !goToVerifiedProcess(stale) and app.page == .services;
    _ = c.SetWindowTextW(app.edit, w("pid:4294967296"));
    const filtered = processIndex(self) == null;
    const selected_self = goToVerifiedProcess(self) and app.page == .processes and
        c.GetWindowTextLengthW(app.edit) == 0 and (if (selected()) |row| self.same(row.counters.id) else false);
    smokeExpect(gated and absent and denied and filtered and selected_self, "service-to-process gating or verified selection failed");
    if (gated and absent and denied and filtered and selected_self)
        smokeLog("Native service-to-process menu gating and exact process selection verified\r\n");
    var live = false;
    for (rows[0..@min(rows.len, 48)]) |*svc| {
        if (!svc.key_complete) continue;
        const pid = svc.pid orelse continue;
        const id = verifiedServiceProcess(svc.key.get(), pid) orelse continue;
        live = goToVerifiedProcess(id);
        smokeExpect(live, "could not navigate to a verified running service host");
        break;
    }
    if (live) smokeLog("Verified native service-to-process jump using a real running service\r\n") else smokeLog("No accessible service host in the probed set; safe selection exercised with the owned process\r\n");
    switchPage(.services);
}

fn smokeServiceControlVisibility() bool {
    const hidden = menus.createServiceMenu(true, false, .{}) orelse return false;
    defer _ = c.DestroyMenu(hidden);
    const allowed = menus.createServiceMenu(true, false, .{ .start = .enabled, .stop = .disabled, .restart = .disabled }) orelse return false;
    defer _ = c.DestroyMenu(allowed);
    const denied = menus.createServiceMenu(true, true, .{ .start = .disabled, .stop = .enabled, .restart = .enabled }) orelse return false;
    defer _ = c.DestroyMenu(denied);
    const action = @backingInt(menus.ServiceCommand.start);
    const missing = std.math.maxInt(c.UINT);
    const hidden_state = c.GetMenuState(hidden, action, c.MF_BYCOMMAND);
    const allowed_state = c.GetMenuState(allowed, action, c.MF_BYCOMMAND);
    const denied_state = c.GetMenuState(denied, action, c.MF_BYCOMMAND);
    const stop = @backingInt(menus.ServiceCommand.stop);
    const stop_hidden = c.GetMenuState(hidden, stop, c.MF_BYCOMMAND);
    const stop_allowed = c.GetMenuState(denied, stop, c.MF_BYCOMMAND);
    const stop_denied = c.GetMenuState(allowed, stop, c.MF_BYCOMMAND);
    const restart = @backingInt(menus.ServiceCommand.restart);
    const restart_hidden = c.GetMenuState(hidden, restart, c.MF_BYCOMMAND);
    const restart_allowed = c.GetMenuState(denied, restart, c.MF_BYCOMMAND);
    const restart_denied = c.GetMenuState(allowed, restart, c.MF_BYCOMMAND);
    return !app.allow_service_start and !app.allow_service_stop and !app.allow_service_restart and hidden_state == missing and allowed_state != missing and denied_state != missing and
        allowed_state & c.MF_GRAYED == 0 and denied_state & c.MF_GRAYED != 0 and stop_hidden == missing and stop_allowed != missing and
        stop_denied != missing and stop_allowed & c.MF_GRAYED == 0 and stop_denied & c.MF_GRAYED != 0 and
        restart_hidden == missing and restart_allowed != missing and restart_denied != missing and
        restart_allowed & c.MF_GRAYED == 0 and restart_denied & c.MF_GRAYED != 0;
}

fn smokeSavedViewIn(key: c.HKEY) bool {
    const original = viewPreferences();
    const store = PrefsStore{ .root = key, .subkey = null };
    const cpu = @backingInt(Column.cpu);
    const parent = @backingInt(Column.parent_pid);
    app.prefs_store = store;
    defer {
        app.prefs_store = null;
        app.remember_view = false;
        _ = setRefresh(restoreView(original));
        updateDisplayMenu();
    }
    if (store.load() != null or app.remember_view) return false;
    smokePage(menus.remember_view_id, null);
    if (!app.remember_view or store.load() == null) return false;
    smokePage(topmost_id, null);
    smokePage(menus.pause_minimized_id, null);
    smokePage(column_command + cpu, null);
    smokePage(column_command + parent, null);
    smokePage(@backingInt(Refresh.low), null);
    smokePage(@backingInt(Refresh.paused), null);
    const saved = store.load() orelse return false;
    const expected = original.hidden_columns ^ (Column.cpu.bit() | Column.parent_pid.bit());
    if (!saved.topmost or !saved.pause_minimized or saved.hidden_columns != expected or saved.speed != .low) return false;
    _ = setRefresh(restoreView(original));
    if (!setRefresh(restoreView(saved)) or app.timer_period != 4000 or !isTopmost() or
        columnWidth(cpu) != 0 or columnWidth(parent) <= 0 or !app.pause_minimized) return false;
    smokePage(menus.remember_view_id, null);
    return !app.remember_view and store.load() == null and isTopmost() and columnWidth(cpu) == 0;
}

fn smokeSavedView() bool {
    var guid: c.GUID = undefined;
    var guid_text: [39]u16 = undefined;
    if (c.CoCreateGuid(&guid) != c.S_OK or c.StringFromGUID2(&guid, &guid_text, guid_text.len) != guid_text.len)
        return false;
    const prefix = w("Software\\Zigtask-Smoke-");
    var path: [prefix.len + guid_text.len]u16 = undefined;
    @memcpy(path[0..prefix.len], prefix);
    @memcpy(path[prefix.len..], &guid_text);
    const root = c.zt_current_user_key();
    var key: c.HKEY = null;
    var disposition: c.DWORD = 0;
    if (c.RegCreateKeyExW(root, &path, 0, null, c.REG_OPTION_VOLATILE, c.KEY_QUERY_VALUE | c.KEY_SET_VALUE, null, &key, &disposition) != c.ERROR_SUCCESS) return false;
    const verified = disposition == c.REG_CREATED_NEW_KEY and smokeSavedViewIn(key);
    _ = c.RegCloseKey(key);
    if (disposition != c.REG_CREATED_NEW_KEY) return false;
    return c.RegDeleteKeyW(root, &path) == c.ERROR_SUCCESS and verified;
}

fn smokeDetailsDialog() bool {
    const text = alloc.allocSentinel(u16, 36_000, 0) catch return false;
    defer alloc.free(text);
    @memset(text, 'x');
    @memcpy(text[text.len - 5 ..], w(" end!"));
    return c.zt_test_readonly_details(app.window, text.ptr, @intCast(text.len)) != 0;
}

fn smokeAdapterDetails(table: *const devices.Table) void {
    var live_address = false;
    for (table.items(), 0..) |entry, index| {
        if (entry.kind != .network) continue;
        setInventorySelection(app.device_list, table.count, index);
        smokePage(device_details_id, app.device_details_button);
        smokeExpect(if (app.device_pending) |pending| pending == .adapter and pending.adapter == entry.id else false, "adapter details did not queue its selected stable LUID");
        if (queryAdapter(entry.id)) |addresses| {
            live_address = addresses.v4[0] != 0 or addresses.v6[0] != 0;
            if (live_address) {
                var address_text: [96]u16 = undefined;
                const summary = adapterDetailsText(addresses, &address_text);
                smokeExpect(std.mem.indexOf(u16, summary, w("IPv4")) != null and std.mem.indexOf(u16, summary, w("IPv6")) != null, "native adapter address formatting lost a family");
            }
        }
        break;
    }
    if (live_address) smokeLog("Native adapter details read the selected local LUID without exposing addresses\r\n") else smokeLog("No hosted physical adapter address available to exercise\r\n");
    var loopback: u64 = 0;
    if (c.zt_test_loopback_luid(&loopback) != 0) {
        const lookup = if (queryAdapter(loopback)) |read|
            std.mem.eql(u16, std.mem.sliceTo(&read.v4, 0), w("127.0.0.1")) or
                std.mem.eql(u16, std.mem.sliceTo(&read.v6, 0), w("::1"))
        else
            false;
        var absent: [96]u16 = undefined;
        const empty = AdapterReading{ .v4 = @splat(0), .v6 = @splat(0) };
        const fallback = std.mem.eql(u16, adapterDetailsText(empty, &absent), w("IPv4 --   IPv6 --"));
        smokeExpect(lookup and fallback, "native LUID lookup did not return the loopback or distinguish absent IP families");
        if (lookup and fallback) smokeLog("Native adapter address lookup verified on Windows loopback without sending packets\r\n");
    } else smokeLog("Windows loopback interface was not available to the address fixture\r\n");
}

fn smokeScheduledStartup() void {
    const fixture = alloc.create(scheduled_startup.Table) catch return;
    defer alloc.destroy(fixture);
    fixture.* = .{ .count = 1, .partial = true };
    fixture.rows[0] = .{
        .triggers = c.ZT_STARTUP_BOOT | c.ZT_STARTUP_LOGON,
        .enabled_triggers = c.ZT_STARTUP_LOGON,
        .enabled = 0,
        .path_truncated = 0,
        .path = @splat(0),
    };
    const label = w("测试任务");
    @memcpy(fixture.rows[0].path[0..label.len], label);
    const text = fixture.text(alloc) catch {
        smokeExpect(false, "scheduled task report could not format");
        return;
    };
    defer alloc.free(text);
    const rendered = std.mem.indexOf(u16, text, label) != null and
        std.mem.indexOf(u16, text, w("Disabled task")) != null and
        std.mem.indexOf(u16, text, w(" | Boot | Logon (enabled trigger)")) != null and
        std.mem.indexOf(u16, text, w("Partial inventory")) != null;
    smokeExpect(rendered and c.IsWindowVisible(app.startup_scan_button) != 0, "scheduled task rendering or native button was incomplete");
    if (rendered) smokeLog("Native scheduled startup report preserved Unicode and task/trigger/partial states\r\n");
    var cancel: scheduled_startup.Cancel = .init(true);
    fixture.collect(32, &cancel);
    const canceled = fixture.count == 0 and fixture.partial;
    smokeExpect(canceled, "scheduled task scanner did not stop before connecting when canceled");
    smokeExpect(app.smoke_scheduled_done and app.smoke_scheduled_rows != null and c.IsWindowEnabled(app.startup_scan_button) != 0, "Native startup button did not complete its scheduled task report");
    if (app.smoke_scheduled_done) smokeLog("Native scheduled startup button delivered its background report\r\n");
    if (app.smoke_scheduled_rows) |count| {
        if (count != 0) smokeLog("Native read-only Task Scheduler found eligible local boot/logon tasks\r\n") else smokeLog("Native Task Scheduler read completed; no eligible tasks in the bounded smoke sample\r\n");
    } else smokeLog("Task Scheduler inventory unavailable on this Windows runner\r\n");
}

fn smokeGpuProcessFocus(id: model.Identity) void {
    switchPage(.processes);
    const stale: model.Identity = .{ .pid = id.pid, .born = id.born +% 1 };
    const enabled = !followProcessGpu(stale) and followProcessGpu(id);
    const own_only = if (app.gpu_focus) |actual| id.same(actual) else false;
    const esc: c.MSG = .{ .message = c.WM_KEYDOWN, .wParam = c.VK_ESCAPE };
    const cleared = shortcut(&esc) and app.gpu_focus == null;
    switchPage(.gpu_engines);
    const ok = enabled and own_only and cleared;
    smokeExpect(ok, "focused GPU route did not verify identity or clear the scope");
    if (ok) smokeLog("Native GPU process scope routed owned identity, refused stale and cleared; no hardware usage assumed\r\n");
}

fn smokeGpuInventory() void {
    var fixture: gpu_inventory.Inventory = .{ .count = 1 };
    fixture.rows[0] = .{
        .luid = 0x89abcdef01234567,
        .dedicated_video = 0,
        .dedicated_system = 1048576,
        .shared_system = 2 * 1048576,
        .software = 1,
        .description = @splat(0),
    };
    @memcpy(fixture.rows[0].description[0..2], w("图卡")[0..2]);
    const text = fixture.text(alloc) catch {
        smokeExpect(false, "GPU adapter fixture could not format");
        return;
    };
    defer alloc.free(text);
    const format_ok = std.mem.indexOf(u16, text, w("图卡")) != null and
        std.mem.indexOf(u16, text, w("LUID 89abcdef01234567")) != null and
        std.mem.indexOf(u16, text, w("Software adapter")) != null and
        std.mem.indexOf(u16, text, w("Dedicated video: 0 MiB")) != null and
        std.mem.indexOf(u16, text, w("Dedicated system: 1 MiB")) != null and
        std.mem.indexOf(u16, text, w("Shared system maximum: 2 MiB")) != null;
    smokeExpect(format_ok and c.IsWindowVisible(app.gpu_info_button) != 0, "GPU adapter formatted description/control was inconsistent");
    if (format_ok) smokeLog("Native GPU adapter capacity formatting and Unicode label verified\r\n");
    smokeExpect(app.smoke_gpu_viewer_ready and c.IsWindowEnabled(app.gpu_info_button) != 0, "GPU adapter button did not complete its worker report");
    if (app.smoke_gpu_viewer_ready) smokeLog("Native GPU adapter button completed its background inventory report\r\n");
    const actual = &app.gpu_info_rows;
    if (actual.count) |count| {
        const non_software = for (actual.items()) |adapter| {
            if (adapter.software == 0) break true;
        } else false;
        if (count == 0) smokeLog("Native DXGI enumerated no adapters on this Windows runner\r\n") else if (non_software) smokeLog("Native DXGI read a non-software adapter description (physical hardware not inferred)\r\n") else smokeLog("Native DXGI read a software adapter description\r\n");
    } else smokeLog("Native DXGI adapter inventory unavailable on this runner\r\n");
}

fn timeFilterPaint(text: [:0]const u16, rows: usize, frequency: i64) ?u64 {
    const previous = app.observations;
    var start: c.LARGE_INTEGER = undefined;
    var end: c.LARGE_INTEGER = undefined;
    if (c.QueryPerformanceCounter(&start) == 0 or c.SetWindowTextW(app.edit, text) == 0 or
        c.RedrawWindow(app.list, null, null, c.RDW_INVALIDATE | c.RDW_UPDATENOW) == 0 or
        c.QueryPerformanceCounter(&end) == 0) return null;
    if (app.observations != previous or app.order.items.len != rows or
        c.SendMessageW(app.list, c.LVM_GETITEMCOUNT, 0, 0) != rows) return null;
    return ui_timing.micros(start.QuadPart, end.QuadPart, frequency);
}

fn smokeFilterPaintTiming() void {
    const active_rows = snapshot().rows.items.len;
    var frequency: c.LARGE_INTEGER = undefined;
    if (active_rows < 2 or app.page != .processes or c.IsWindowVisible(app.list) == 0 or
        c.QueryPerformanceFrequency(&frequency) == 0 or frequency.QuadPart <= 0)
    {
        smokeExpect(false, "native synchronous filter paint diagnostic could not start");
        return;
    }
    var prior: [256]u16 = undefined;
    _ = c.GetWindowTextW(app.edit, &prior, prior.len);
    const old = if (selected()) |row| row.counters.id else null;
    defer {
        _ = c.SetWindowTextW(app.edit, &prior);
        setInventorySelection(app.list, app.order.items.len, if (old) |id| processIndex(id) else null);
    }
    var pid_buf: [40]u16 = undefined;
    const exact = win.decimal("pid:{d}", .{c.GetCurrentProcessId()}, &pid_buf);
    var filtered: [12]u64 = undefined;
    var cleared: [12]u64 = undefined;
    const deadline = c.GetTickCount64() +| 4000;
    for (0..filtered.len + 4) |trial| {
        if (c.GetTickCount64() >= deadline) {
            smokeExpect(false, "native filter paint diagnostic ran out of its budget");
            return;
        }
        const narrow = timeFilterPaint(exact, 1, frequency.QuadPart);
        const broad = timeFilterPaint(w(""), active_rows, frequency.QuadPart);
        if (narrow == null or broad == null) {
            smokeExpect(false, "native filter paint diagnostic did not complete both control updates");
            return;
        }
        if (trial >= 4) {
            filtered[trial - 4] = narrow.?;
            cleared[trial - 4] = broad.?;
        }
    }
    const f = ui_timing.summarize(&filtered).?;
    const c0 = ui_timing.summarize(&cleared).?;
    var line: [224]u8 = undefined;
    const rendered = std.mem.print(&line, "Native filter + synchronous redraw diagnostic: view={s}, rows={d}, samples={d}, exact PID median/p95={d}/{d} us, clear median/p95={d}/{d} us; not input-to-display\r\n", .{
        if (treeEnabled()) "tree" else "flat", active_rows, filtered.len, f.median, f.p95, c0.median, c0.p95,
    }) catch return;
    smokeLog(rendered);
}

fn smokeTreeCacheTiming() void {
    var frequency: c.LARGE_INTEGER = undefined;
    if (!treeEnabled() or c.QueryPerformanceFrequency(&frequency) == 0 or frequency.QuadPart <= 0) return;
    const rows = snapshot().rows.items.len;
    var query: [40]u16 = undefined;
    const exact = win.decimal("pid:{d}", .{c.GetCurrentProcessId()}, &query);
    const budget = c.GetTickCount64() +| 4000;
    const stable_snapshot = app.observations;
    var cached: [12]u64 = undefined;
    var forced: [12]u64 = undefined;
    for (0..cached.len) |i| {
        for (0..2) |half| {
            if (c.GetTickCount64() >= budget or app.observations != stable_snapshot or
                timeFilterPaint(exact, 1, frequency.QuadPart) == null)
            {
                _ = c.SetWindowTextW(app.edit, w(""));
                smokeLog("Native tree layout A/B diagnostic did not finish; no timings reported\r\n");
                return;
            }
            const uncached = (i + half) % 2 == 0;
            if (uncached) app.tree_layout_valid = false;
            const measured = timeFilterPaint(w(""), rows, frequency.QuadPart) orelse {
                smokeLog("Native tree layout A/B diagnostic did not get a stable snapshot\r\n");
                return;
            };
            if (app.observations != stable_snapshot or !app.tree_layout_valid) {
                smokeLog("Native tree layout A/B snapshot changed; no timings reported\r\n");
                return;
            }
            if (uncached) forced[i] = measured else cached[i] = measured;
        }
    }
    const warm = ui_timing.summarize(&cached).?;
    const cold = ui_timing.summarize(&forced).?;
    var line: [245]u8 = undefined;
    const log = std.mem.print(&line, "Native tree layout A/B diagnostic: rows={d}, pairs={d}, forced rebuild median/p95={d}/{d} us, cached median/p95={d}/{d} us; same loaded snapshot, includes synchronous redraw\r\n", .{
        rows, cached.len, cold.median, cold.p95, warm.median, warm.p95,
    }) catch return;
    smokeLog(log);
}

fn smokeProcessPidQuery() void {
    const own_pid = c.GetCurrentProcessId();
    var pid_query: [24]u16 = undefined;
    _ = c.SetWindowTextW(app.edit, win.decimal("PiD:{d}", .{own_pid}, &pid_query));
    const exact_pid = app.order.items.len == 1 and snapshot().rows.items[app.order.items[0]].counters.id.pid == own_pid and
        app.tree_depth[app.order.items[0]] == 0;
    _ = c.SetWindowTextW(app.edit, w("pid:4294967296"));
    const exact_rejects = app.order.items.len == 0;
    _ = c.SetWindowTextW(app.edit, w(""));
    smokeExpect(exact_pid and exact_rejects, "native pid: search leaked ancestors or accepted invalid input");
    if (exact_pid and exact_rejects) smokeLog("Native exact process PID search isolated one live row even in tree view\r\n");
}

fn smokeObserveOwnedWrite(row: ?*const sampler.Row, within_budget: bool) bool {
    if (app.smoke_io_measured != null) return true;
    if (row) |own| if (snapshot().ioCounts(own)) |point| {
        const tick = snapshot().io_tick;
        if (app.smoke_io_written) |before| {
            if (tick > before.tick and point.written -| before.counter >= 4096 and
                (snapshot().ioRate(own).second orelse 0) > 0)
            {
                app.smoke_io_measured = true;
                return true;
            }
            // A joined, duplicate, or over-long interval may not have a rate.
            // Keep the last write until a distinct sample arrives, then re-arm
            // from its real baseline rather than accepting counters alone.
            if (tick <= before.tick and within_budget) return false;
        }
        if (within_budget and app.smoke_io_attempts < 3) {
            app.smoke_io_attempts += 1;
            if (process_io.writeOwnedFixture()) {
                app.smoke_io_written = .{ .tick = tick, .counter = point.written };
                return false;
            }
            smokeLog("Owned process I/O test could not write the disposable 4096-byte file\r\n");
        }
        app.smoke_io_measured = false;
        return true;
    };
    if (within_budget) return false;
    app.smoke_io_measured = false;
    return true;
}

fn smokeCheck() void {
    // Native dialogs and window operations can synchronously dispatch messages.
    // Do not reset the result or start a second suite in a nested ready handler.
    if (app.smoke_dispatch_active or app.smoke_suite_started) return;
    app.smoke_dispatch_active = true;
    defer app.smoke_dispatch_active = false;
    const row = snapshot().lookup(c.GetCurrentProcessId());
    const metrics = if (row) |self| self.counters.id.born != 0 and self.cpu != null and self.memory != null else false;
    const current = snapshot().memory != null and snapshot().cpu != null;
    const io = app.io[app.front];
    const net_ok = if (io.adapters) |n| n == 0 or (io.network.first != null and io.network.second != null) else false;
    const table = &app.device_rows[app.front];
    var have_disk = false;
    var net_rows: usize = 0;
    for (table.items()) |*entry| switch (entry.kind) {
        .disk => have_disk = have_disk or (entry.speed.first != null and entry.speed.second != null),
        .network => net_rows += 1,
    };
    const sampled_io = io.disk.first != null and io.disk.second != null and net_ok and have_disk;
    const within_warmup_budget = c.GetTickCount64() < app.smoke_deadline;
    if ((!metrics or !current or !sampled_io) and within_warmup_budget) return;

    if (!smokeObserveOwnedWrite(row, within_warmup_budget)) return;

    if (!app.smoke_gpu_requested) {
        smokePage(gpu_id, app.gpu_tab);
        smokePage(gpu_info_id, app.gpu_info_button);
        app.smoke_gpu_requested = true;
        return;
    }
    if (!app.smoke_gpu_viewer_ready and within_warmup_budget) return;

    if (!app.smoke_scheduled_requested) {
        app.smoke_service_was_lazy = app.service_rows == null;
        requestServices();
        smokePage(startup_id, app.startup_tab);
        smokePage(startup_scan_id, app.startup_scan_button);
        app.smoke_scheduled_requested = true;
        return;
    }
    if (!app.smoke_scheduled_done and within_warmup_budget) return;

    if (!app.smoke_background_wait) {
        smokePage(apps_id, app.apps_tab);
        _ = c.SendMessageW(app.app_background_button, c.BM_SETCHECK, c.BST_CHECKED, 0);
        smokePage(app_background_id, app.app_background_button);
        app.smoke_apps_explicit.store(true, .release);
        smokePage(processes_id, app.processes_tab);
        app.smoke_background_wait = true;
        request();
        return;
    }
    if (app.smoke_background_result == null) {
        if (app.app_capture[app.front] != .background and within_warmup_budget) {
            request();
            return;
        }
        const background_ok = app.page == .processes and app.app_capture[app.front] == .background and
            app.app_rows[app.front].queried and !app.app_rows[app.front].unavailable and app.app_rows[app.front].count != 0;
        smokePage(apps_id, app.apps_tab);
        _ = c.SendMessageW(app.app_background_button, c.BM_SETCHECK, c.BST_UNCHECKED, 0);
        smokePage(app_background_id, app.app_background_button);
        const background_off = !app.app_background.load(.acquire);
        app.smoke_apps_explicit.store(false, .release);
        smokePage(processes_id, app.processes_tab);
        app.smoke_background_result = background_ok and background_off;
        // Page changes have queued a worker request. Let it finish before the
        // independent paused-refresh case asserts its idle precondition.
        request();
        return;
    }
    if (!app.app_rows[app.front].queried and within_warmup_budget) {
        request();
        return;
    }
    if (!app.smoke_recent_requested) {
        if (app.page != .applications) smokePage(apps_id, app.apps_tab);
        app.smoke_history_fixture_closed = closeObservedHistoryFixture();
        if (!app.smoke_history_fixture_closed and within_warmup_budget) return;
        app.smoke_recent_requested = true;
        smokePage(app_recent_history_id, app.app_recent_history_button);
        return;
    }
    if (app.smoke_recent_ok == null and within_warmup_budget) return;
    if (app.page == .applications) switchPage(.processes);
    app.smoke_suite_started = true;
    app.passed = true;
    smokeExpect(app.smoke_recent_ok == true, "native recent history report missed the own observation");
    if (app.smoke_recent_ok == true) {
        smokeLog("Native recent application report included the owned process observation\r\n");
        smokeLog("Native app history retained a real observed fixture after its window closed\r\n");
    }
    smokeExpect(app.smoke_service_was_lazy, "service inventory allocated before any service request");
    if (app.smoke_service_was_lazy)
        smokeLog("Native default process sampling ran without service inventory buffers until requested\r\n");
    smokeExpect(app.smoke_background_result.?, "opt-in desktop app history failed to sample while on another page or failed to disable");
    if (app.smoke_background_result.?) smokeLog("Native opted-in app history sampled behind another page, then disabled\r\n");
    var names_match = app.accessibility != null;
    for (accessibleLabels()) |label| names_match = c.zt_accessible_name_matches(label.window, label.caption.ptr) != 0 and names_match;
    smokeExpect(names_match, "native accessibility client did not read the expected control names");
    if (names_match) smokeLog("Native MSAA client read all annotated control names\r\n");
    const details_dialog = smokeDetailsDialog();
    smokeExpect(details_dialog, "native read-only details did not retain or select long text");
    if (details_dialog) smokeLog("Native read-only details retained and selected 36000 UTF-16 units without clipboard access\r\n");
    smokeExpect(!isTopmost(), "normal launch unexpectedly pinned the window");
    smokePage(topmost_id, null);
    smokeExpect(isTopmost(), "View did not pin the window");
    smokePage(topmost_id, null);
    smokeExpect(!isTopmost(), "View did not unpin the window");
    const cpu_index = @backingInt(view.Column.cpu);
    const cpu_width = columnWidth(cpu_index);
    smokePage(column_command + cpu_index, null);
    smokeExpect(cpu_width > 0 and columnWidth(cpu_index) == 0, "View did not hide the process CPU column");
    smokePage(column_command + cpu_index, null);
    smokeExpect(columnWidth(cpu_index) > 0, "View did not restore the process CPU column");
    const column_menu = smokeColumnMenu();
    smokeExpect(column_menu, "Native column menu anchor or optional column states were incorrect");
    if (column_menu) smokeLog("Native column picker geometry and checked menu items verified\r\n");
    if (row) |own| smokeProcessDiagnostics(own);
    const platform_columns = smokeProcessPlatform();
    smokeExpect(platform_columns and !optionalProcessFields().architecture and !optionalProcessFields().elevated, "Optional process Architecture and Elevated columns did not match the own native process");
    if (platform_columns) smokeLog("Native optional process architecture and elevation verified with the actual process\r\n");
    const io_columns = smokeIoColumns();
    const own_write = app.smoke_io_measured == true;
    smokeExpect(io_columns, "Optional process I/O column visibility, nullable formatting, or sorting failed");
    smokeExpect(own_write, "Native sampled I/O never measured the 4096-byte owned write in a valid rate interval");
    if (io_columns and own_write) smokeLog("Native process I/O columns measured an owned write with opt-in visibility\r\n");
    const handles_column = smokeHandlesColumn();
    smokeExpect(handles_column and !optionalProcessFields().handles, "Native Handles column did not format or sort live counts, hide, or turn sampling off");
    if (handles_column) smokeLog("Native optional Handles column verified with a positive local handle count\r\n");
    const parent_column = smokeParentColumn();
    smokeExpect(parent_column, "Native process parent column visibility, order or sort marker failed");
    if (parent_column) smokeLog("Native optional parent PID column sorted sampled rows in both directions\r\n");
    smokeParentNavigation();
    smokeVisibleRowExport();
    const cpu_time_column = smokeCpuTimeColumn();
    smokeExpect(cpu_time_column, "Native CPU time column did not format/sort sampled values or keep unavailable values last");
    if (cpu_time_column) smokeLog("Native optional cumulative CPU time column verified with sampled values\r\n");
    if (app.passed) smokeLog("Native always-on-top and process column controls checked\r\n");
    smokePage(@backingInt(Refresh.low), null);
    smokeExpect(app.refresh_mode == .low, "low update rate not selected");
    smokePage(@backingInt(Refresh.paused), null);
    smokeExpect(app.refresh_mode == .paused, "automatic refresh did not pause");
    _ = c.SendMessageW(app.window, c.WM_TIMER, sample_timer, 0);
    smokeExpect(!app.busy, "queued timer sampled while paused");
    const paused_state = c.GetMenuState(app.window_menus.refresh, @backingInt(Refresh.paused), c.MF_BYCOMMAND);
    smokeExpect(paused_state != std.math.maxInt(c.UINT) and paused_state & c.MF_CHECKED != 0, "paused refresh was not checked in the menu");
    smokePage(@backingInt(Refresh.high), null);
    smokeExpect(app.refresh_mode == .high, "high update rate did not resume");
    smokePage(@backingInt(Refresh.normal), null);
    smokeExpect(app.refresh_mode == .normal, "normal update rate not restored");
    smokePage(menus.pause_minimized_id, null);
    _ = c.ShowWindow(app.window, c.SW_MINIMIZE);
    smokeExpect(app.minimized and app.pause_minimized and app.timer_period == null, "minimized refresh was not suspended");
    const busy_before = app.busy;
    _ = c.SendMessageW(app.window, c.WM_TIMER, sample_timer, 0);
    smokeExpect(app.busy == busy_before, "queued timer escaped suspension while minimized");
    _ = c.ShowWindow(app.window, c.SW_RESTORE);
    smokeExpect(!app.minimized and app.refresh_mode == .normal and app.timer_period == 1000, "restore did not resume chosen refresh rate");
    smokePage(menus.pause_minimized_id, null);
    smokeExpect(!app.pause_minimized, "minimize suspension toggle did not reset");
    if (app.passed) smokeLog("Native minimized-window sampling pause and resume verified\r\n");
    const saved_view = smokeSavedView();
    smokeExpect(saved_view, "opt-in saved view settings did not round trip in an isolated volatile registry key");
    if (saved_view) smokeLog("Native opt-in view preferences saved, restored and removed in a volatile test key\r\n");
    if (app.passed) smokeLog("Native refresh controls and paused timer suppression checked\r\n");
    smokeExpect(c.IsWindowVisible(app.window) != 0, "top-level window not visible");
    smokeExpect(metrics, "current process identity, CPU or working set missing");
    if (menus.createProcessMenu(false, false, false)) |menu| {
        defer _ = c.DestroyMenu(menu);
        const commands = @typeInfo(ProcessCommand).@"enum".field_names;
        smokeExpect(c.GetMenuItemCount(menu) == commands.len, "native process menu lost a command");
        inline for (commands) |command_name| {
            const command: ProcessCommand = @field(ProcessCommand, command_name);
            const enabled = switch (command) {
                .copy_pid, .copy_name => true,
                else => false,
            };
            const state = c.GetMenuState(menu, @backingInt(command), c.MF_BYCOMMAND);
            smokeExpect(state != std.math.maxInt(c.UINT) and (state & c.MF_GRAYED == 0) == enabled, "native process menu availability was wrong: " ++ command_name);
        }
    } else smokeExpect(false, "native process menu creation failed");
    smokeExpect(current, "system CPU or memory missing");
    smokeExpect(io.disk.first != null and io.disk.second != null, "disk read or write rate missing");
    smokeExpect(net_ok, "network enumeration or active adapter throughput missing");
    if (io.adapters == 0) smokeLog("Network enumeration succeeded; no active physical Ethernet or Wi-Fi adapter\r\n");
    if (io.network.first != null and io.network.second != null) smokeLog("Live Ethernet/Wi-Fi receive and send rates sampled\r\n");
    if (row) |self| {
        var path: [32768]u16 = undefined;
        var package_buf: sampler.PackageBuffer = undefined;
        const detail = sampler.detailsFor(self.counters.id, &path, &package_buf);
        const package_ok = if (detail) |d| d.package == .unpackaged and std.mem.eql(u16, packageLabel(d.package), w("Not packaged")) else false;
        smokeExpect(package_ok, "portable EXE package query did not distinguish unpackaged from unavailable");
        if (package_ok) smokeLog("Native package query distinguished the portable EXE from unavailable identity\r\n");
        const monitor_ok = process_io.smoke(app.window, self.counters.id);
        smokeExpect(monitor_ok, "own native I/O monitor did not verify process identity and counters");
        if (monitor_ok) smokeLog("Native process I/O monitor observed an owned file write rate and rejected stale identity\r\n");
        if (detail) |details| {
            if (details.image) |image| {
                const local = image_location.localRegularImage(path[0..image.len :0]);
                smokeExpect(local, "own ordinary local process image failed file-location safety checks");
                if (local) smokeLog("Native Explorer file-location input validated on own image without opening Explorer\r\n");
                smokeImagePropertyValidation(local);
                const fixed = file_version.read(alloc, path[0..image.len :0]);
                const version_ok = if (fixed) |v| std.mem.eql(u16, &v, &@import("app_options").file_version) else false;
                var missing = w("C:\\Zigtask-Nonexistent-Location-0241742\\Zigtask.exe").*;
                const no_version = file_version.read(alloc, missing[0..missing.len :0]) == null;
                smokeExpect(version_ok and no_version, "on-demand image version not verified");
                if (version_ok and no_version) smokeLog("Native on-demand file version verified from the owned packaged image\r\n");
            }
            const expected: u16 = switch (@import("builtin").cpu.arch) {
                .x86_64 => c.IMAGE_FILE_MACHINE_AMD64,
                .aarch64 => c.IMAGE_FILE_MACHINE_ARM64,
                else => unreachable,
            };
            const verified = details.elevated != null and details.architecture != null and details.architecture.?.machine == expected;
            smokeExpect(verified, "own process architecture or token elevation missing");
            if (verified) smokeLog("Verified read-only process architecture and token elevation on self\r\n");
            smokeIntegrityLine(details.integrity_rid);
            const timing_ok = if (details.started_utc) |date| blk: {
                var round_trip: c.FILETIME = undefined;
                if (c.SystemTimeToFileTime(&date, &round_trip) == 0) break :blk false;
                const milliseconds = win.ticks(round_trip) / 10_000;
                break :blk milliseconds == self.counters.id.born / 10_000 and
                    details.user_ticks + details.kernel_ticks >= self.counters.work;
            } else false;
            const affinity_ok = if (sampler.hasSingleProcessorGroup())
                if (details.affinity) |mask| mask.allowed > 0 and mask.allowed <= mask.active else false
            else
                details.affinity == null;
            var runtime_buf: [224]u16 = undefined;
            const text = processRuntimeText(details, &runtime_buf);
            const display_ok = std.mem.indexOf(u16, text, w("Started (UTC)")) != null and
                std.mem.indexOf(u16, text, w("CPU time (kernel)")) != null and
                std.mem.indexOf(u16, text, w("Allowed logical CPUs")) != null;
            smokeExpect(timing_ok and affinity_ok and display_ok, "own process runtime detail or processor-group handling missing");
            if (timing_ok and affinity_ok and display_ok) smokeLog("Native process start, split CPU time and single-group affinity handling verified\r\n");
        }
        smokeExpect(if (detail) |d| d.image != null and d.handles != null and d.io != null and d.priority_class != null else false, "current process restricted details missing");
        smokeExpect(privateCommit(self) != null, "current process private commit missing");
        var wrong = self.counters.id;
        wrong.born +%= 1;
        smokeExpect(sampler.detailsFor(wrong, &path, &package_buf) == null, "detail query accepted stale process identity");
        _ = c.SetWindowTextW(app.edit, w("Zigtask"));
        var found_self = false;
        for (app.order.items) |idx| {
            if (snapshot().rows.items[idx].counters.id.same(self.counters.id)) found_self = true;
        }
        smokeExpect(found_self and app.order.items.len < snapshot().rows.items.len, "process filter did not select self and exclude other processes");
    }
    _ = c.SetWindowTextW(app.edit, w(""));
    smokeExpect(c.SendMessageW(app.list, c.LVM_GETITEMCOUNT, 0, 0) == snapshot().rows.items.len, "unfiltered list count");

    app.graph_painted = false;
    smokePage(performance_id, app.performance_tab);
    smokeExpect(app.page == .performance and c.IsWindowVisible(app.graph) != 0 and c.IsWindowVisible(app.list) == 0, "switch to performance and toggle controls");
    smokeExpect(app.history.count >= 2, "less than two history samples");
    const topology_live = if (app.cpu_topology) |t|
        t.cores != null and t.cores.? > 0 and t.cores.? <= app.cpu_count and
            t.packages != null and t.packages.? > 0 and t.packages.? <= t.cores.? and
            t.groups != null and t.groups.? > 0 and c.IsWindowVisible(app.topology_summary) != 0
    else
        false;
    smokeExpect(topology_live, "native CPU topology counters absent or inconsistent");
    if (topology_live) smokeLog("Native Windows physical cores, packages and processor groups verified\r\n");
    const mem = app.memory_readings[app.front];
    smokeExpect(mem != null and mem.?.commit_used != null and mem.?.commit_limit != null and
        mem.?.available != null and mem.?.cache != null and mem.?.paged_pool != null and mem.?.nonpaged_pool != null, "live system commit, available memory, cache or kernel pools missing");
    if (mem != null and mem.?.percent() != null) smokeLog("Live system commit and memory breakdown sampled\r\n");
    smokeSystemTotals(mem);
    if (app.history.count > 0) {
        const last = app.history.at(app.history.count - 1);
        smokeExpect(last.commit != null, "commit reading not added to history");
        smokeExpect(last.cpu != null and last.ram != null and app.cpu_count > 0, "current CPU, RAM or logical processor data missing");
        smokeExpect(last.disk.first != null and (io.adapters == 0 or last.network.first != null), "missing I/O samples in displayed history");
    }
    _ = c.RedrawWindow(app.graph, null, null, c.RDW_INVALIDATE | c.RDW_UPDATENOW);
    smokeExpect(app.graph_painted, "performance graph did not receive WM_PAINT");
    // Exercise real native painting with the contrast palette without changing
    // the OS accessibility setting on the runner.
    const old_contrast = app.graph_high_contrast;
    app.graph_high_contrast = true;
    app.graph_painted = false;
    _ = c.RedrawWindow(app.graph, null, null, c.RDW_INVALIDATE | c.RDW_ERASE | c.RDW_UPDATENOW);
    app.graph_high_contrast = old_contrast;
    smokeExpect(app.graph_painted, "native contrast palette did not paint");
    if (app.graph_painted) smokeLog("Native graph painted with the contrast palette without changing Windows settings\r\n");
    smokePage(devices_id, app.devices_tab);
    smokeExpect(app.page == .devices and c.IsWindowVisible(app.device_list) != 0 and c.IsWindowVisible(app.graph) == 0, "switch to devices");
    if (io.graphics.usage) |v| {
        smokeExpect(v <= 1000, "GPU usage is outside its range");
    } else smokeLog("GPU counters unavailable on this runner; actual GPU load comparison not exercised\r\n");
    smokeExpect(have_disk, "physical disk wildcard returned no complete per-device rates");
    var disk_activity = false;
    var disk_latency = false;
    for (table.items()) |*entry| {
        if (entry.active_tenths) |v| {
            smokeExpect(entry.kind == .disk and v <= 1000, "invalid per-disk active-time data");
            disk_activity = true;
        }
        if (entry.response_us != null) {
            smokeExpect(entry.kind == .disk, "disk latency present on wrong device type");
            disk_latency = true;
        }
    }
    if (disk_activity and disk_latency) smokeLog("Live per-disk active time and average response sampled\r\n") else smokeLog("Disk activity or latency unavailable on this runner\r\n");
    if (io.adapters) |n| smokeExpect(table.truncated or net_rows == n, "adapter count disagrees with the device snapshot");
    var sample_link = devices.Row.init(.network, 1, w("Fixture"), .{});
    sample_link.link = .{ .first = 2_500_000_000, .second = 800_000_000 };
    var link_caption: [64]u16 = undefined;
    smokeExpect(std.mem.eql(u16, deviceCell(&sample_link, 6, &link_caption), w("2.5 Gb/s / 800.0 Mb/s")), "network link speeds lost RX/TX or bit units");
    var live_link = false;
    for (table.items()) |*device| {
        if (device.kind != .network or (device.link.first == null and device.link.second == null)) continue;
        live_link = live_link or std.mem.indexOf(u16, deviceCell(device, 6, &link_caption), w("b/s")) != null;
    }
    if (live_link) smokeLog("Native physical adapter link rates surfaced independently from throughput\r\n") else smokeLog("No physical adapter link speeds reported; link formatting checked on fixture\r\n");
    smokeExpect(c.SendMessageW(app.device_list, c.LVM_GETITEMCOUNT, 0, 0) == table.count, "device list count");
    if (table.count > 0) {
        var name_buf: [129]u16 = std.mem.zeroes([129]u16);
        var notification: c.NMLVDISPINFOW = .{
            .hdr = .{ .hwndFrom = app.device_list, .idFrom = device_list_id, .code = c.ZT_DISPLAY },
            .item = .{ .mask = c.LVIF_TEXT, .iItem = 0, .iSubItem = 0, .pszText = &name_buf, .cchTextMax = name_buf.len },
        };
        _ = c.SendMessageW(app.window, c.WM_NOTIFY, device_list_id, @bitCast(@intFromPtr(&notification)));
        smokeExpect(name_buf[0] != 0, "device list did not provide visible text");
        var selected_state: c.LVITEMW = .{ .stateMask = c.LVIS_SELECTED, .state = c.LVIS_SELECTED };
        _ = c.SendMessageW(app.device_list, c.LVM_SETITEMSTATE, 0, @intCast(@intFromPtr(&selected_state)));
        smokePage(device_track_id, app.device_track_button);
        smokeExpect(app.device_track.count == 1 and app.device_track.selection(table) == 0, "device history did not pick the selected live row");
        smokeExpect(c.IsWindowVisible(app.device_graph) != 0, "device history graph not visible");
        app.device_graph_painted = false;
        _ = c.RedrawWindow(app.device_graph, null, null, c.RDW_INVALIDATE | c.RDW_UPDATENOW);
        smokeExpect(app.device_graph_painted, "device history graph did not receive WM_PAINT");
    }
    smokeMountedDrives();
    for (table.items(), 0..) |entry, index| {
        if (entry.kind != .disk) continue;
        setInventorySelection(app.device_list, table.count, index);
        smokePage(device_details_id, app.device_details_button);
        smokeExpect(if (app.device_pending) |pending| pending == .disk and pending.disk == entry.id else false, "disk metadata action did not queue selected disk");
        const reading = disk_metadata.query(@intCast(entry.id));
        if (reading) |result| {
            smokeExpect(result.bytes >= result.sector_bytes, "native physical disk size is smaller than its sector");
            smokeLog("Native read-only physical disk capacity and sector size checked\r\n");
            if (result.bus != null or result.seek != null)
                smokeLog("Native storage bus or seek penalty descriptor returned by Windows\r\n")
            else
                smokeLog("Storage bus and seek hints unavailable on this native disk; label formatting still checked\r\n");
        } else smokeLog("Physical disk metadata unavailable to hosted account; fixture formatting checked\r\n");
        break;
    }
    smokeAdapterDetails(table);
    smokePage(users_id, app.users_tab);
    smokeExpect(app.device_track.kind() == null and c.IsWindowVisible(app.device_graph) == 0, "device history did not stop on page leave");
    const user_rows = &app.user_rows[app.front];
    smokeExpect(app.page == .users and c.IsWindowVisible(app.users_list) != 0, "switch to users");
    smokeExpect(user_rows.state != .not_requested, "local session query was never attempted");
    smokeExpect(c.SendMessageW(app.users_list, c.LVM_GETITEMCOUNT, 0, 0) == user_rows.count, "users list count");
    var session_text: [40]u16 = undefined;
    const missing = std.mem.eql(u16, inventory_text.sessionMemory(.{}, 2, &session_text), w("--"));
    const partial_zero = std.mem.eql(u16, inventory_text.sessionMemory(.{ .contributors = 1 }, 2, &session_text), w("0.0*"));
    const full_zero = std.mem.eql(u16, inventory_text.sessionMemory(.{ .contributors = 2 }, 2, &session_text), w("0.0"));
    smokeExpect(missing and partial_zero and full_zero, "session metrics did not distinguish missing, partial zero, and measured zero");
    const private_col = 8;
    const original_width = c.SendMessageW(app.users_list, c.LVM_GETCOLUMNWIDTH, private_col, 0);
    rescaleListColumns(app.users_list, 96, 192);
    const expanded_width = c.SendMessageW(app.users_list, c.LVM_GETCOLUMNWIDTH, private_col, 0);
    rescaleListColumns(app.users_list, 192, 96);
    const reset_width = c.SendMessageW(app.users_list, c.LVM_GETCOLUMNWIDTH, private_col, 0);
    smokeExpect(original_width > 0 and expanded_width == original_width * 2 and reset_width == original_width, "native list column scaling missed the private commit column");
    if (missing and partial_zero and full_zero and original_width > 0 and expanded_width == original_width * 2 and reset_width == original_width)
        smokeLog("Native session metric coverage and dynamic column scaling verified\r\n");

    if (user_rows.state == .unavailable) {
        smokeLog("Local session information unavailable to this runner account\r\n");
    } else if (user_rows.count == 0) {
        smokeLog("Local session enumeration succeeded; no interactive rows visible\r\n");
    } else {
        smokeLog("Live local session rows enumerated\r\n");
        const users_sorted = smokeUsersSorting();
        smokeExpect(users_sorted, "Users native sort order, arrow, or selection was wrong");
        if (users_sorted) smokeLog("Native Users column sorted live sessions and kept selected row\r\n");
        var id: u32 = 0;
        var checked = false;
        if (c.ProcessIdToSessionId(c.GetCurrentProcessId(), &id) != 0 and id != 0) {
            for (user_rows.slice()) |*entry| {
                if (entry.id != id) continue;
                const ok = if (row) |self| self.session == id and self.work_delta != null else false;
                smokeExpect(ok and entry.resources.count > 0 and entry.resources.cpu.contributors > 0 and entry.resources.working_set.contributors > 0 and
                    entry.resources.private_commit.contributors == entry.resources.working_set.contributors, "current session CPU or memory attribution missing");
                checked = true;
                if (ok and entry.resources.count > 0) smokeLog("Live current-session process attribution checked\r\n");
                if (ok and entry.resources.private_commit.contributors > 0)
                    smokeLog("Native current-session private commit and sampled coverage verified\r\n");
                if (ok) {
                    if (entry.logon) |logon| {
                        const scope_ok = smokeSessionProcessScope(.{ .id = entry.id, .logon = logon }, row.?.counters.id);
                        smokeExpect(scope_ok, "native session scope did not keep exact attribution or clear with Escape");
                        if (scope_ok) smokeLog("Native user session process scope verified against a live logon identity\r\n");
                    } else smokeLog("Current session logon identity unavailable; scope state exercised in model tests\r\n");
                }
                break;
            }
        }
        if (!checked) smokeLog("Current process is outside visible interactive sessions; attribution not exercised\r\n");
    }
    smokePage(startup_id, app.startup_tab);
    const startup_list = &app.startup_rows[app.front];
    smokeExpect(app.page == .startup and c.IsWindowVisible(app.startup_list) != 0, "switch to startup");
    smokeExpect(startup_list.queried == startup_model.source_count and startup_list.unavailable < startup_model.source_count, "local startup inventory did not attempt all documented registry and folder sources");
    smokeExpect(c.SendMessageW(app.startup_list, c.LVM_GETITEMCOUNT, 0, 0) == startup_list.count, "startup list count");
    smokeExpect(c.IsWindowVisible(app.startup_filter) != 0 and c.IsWindowVisible(app.startup_settings) != 0, "startup filter or Windows Settings control not visible");
    if (startup_list.count != 0) {
        _ = c.SetWindowTextW(app.startup_filter, startup_list.items()[0].name.get());
        smokeExpect(app.startup_visible > 0 and app.startup_index[0] == 0, "matching startup entry lost by filter");
    }
    _ = c.SetWindowTextW(app.startup_filter, w("Zigtask-NoSuchStartupEntry-01495636"));
    smokeExpect(app.startup_visible == 0, "startup filter didn't clear unmatched rows");
    _ = c.SetWindowTextW(app.startup_filter, w(""));
    smokeExpect(app.startup_visible == startup_list.count, "clearing startup filter didn't restore rows");
    smokeStartupSearch();
    smokeLog("Read-only Run, RunOnce and startup folder sources probed; filtered view verified\r\n");
    smokeScheduledStartup();
    const startup_sort_ok = smokeStartupSorting();
    smokeExpect(startup_sort_ok, "startup sorting did not preserve order, direction arrow or selection");
    if (startup_sort_ok and startup_list.count > 1) smokeLog("Native startup sorting reordered live rows in both directions\r\n");
    smokePage(services_id, app.services_tab);
    smokeServiceSearch();
    const start_visible_ok = smokeServiceControlVisibility();
    smokeExpect(start_visible_ok, "normal startup exposed a live service action or optional menu states were wrong");
    if (start_visible_ok) smokeLog("Native service start, stop and restart hidden by default; distinct menu availability verified\r\n");
    smokeExpect(app.page == .services and c.IsWindowVisible(app.services_list) != 0, "switch to services");
    if (currentServiceTable()) |service_rows| {
        smokeExpect(service_rows.queried and !service_rows.unavailable and service_rows.count > 0, "no live local service rows");
        smokeExpect(c.SendMessageW(app.services_list, c.LVM_GETITEMCOUNT, 0, 0) == service_rows.count, "services list count");
        if (service_rows.count > 0) {
            setServiceSelection(0);
            _ = c.SetWindowTextW(app.services_filter, service_rows.items()[0].key.get());
            smokeExpect(app.service_visible > 0 and app.service_index[0] == 0, "service filter did not keep its matching row");
            if (service_rows.items()[0].key_complete)
                smokeExpect(selectedService() == &service_rows.items()[0], "service filter changed the selected key");
            _ = c.SetWindowTextW(app.services_filter, w("Zigtask::NoSuchService::8230479--"));
            smokeExpect(selectedService() == null, "invisible service selection not cleared");
            _ = c.SetWindowTextW(app.services_filter, w(""));
            smokeExpect(app.service_visible == service_rows.count, "service filter clear did not restore rows");
            smokeExpect(selectedService() == null, "clearing the filter selected an unrelated service");
            if (service_rows.count > 1) {
                const last = &service_rows.items()[service_rows.count - 1];
                if (last.key_complete) {
                    setServiceSelection(service_rows.count - 1);
                    _ = c.SetWindowTextW(app.services_filter, last.key.get());
                    smokeExpect(selectedService() == last, "service selection did not follow its key to the filtered index");
                }
            }
            _ = c.SetWindowTextW(app.services_filter, w(""));
            smokeLog("Live read-only services and key-stable filtering checked\r\n");
            const service_sort_ok = smokeServiceSorting();
            smokeExpect(service_sort_ok, "service sorting did not preserve order, direction arrow or selected service key");
            if (service_sort_ok and startup_sort_ok) smokeLog("Native startup and service sort controls and stable service selection verified\r\n");
            var checked_service = false;
            var checked_requirements = false;
            var checked_dependents = false;
            var live_relation_seen = false;
            for (service_rows.items()[0..@min(service_rows.count, 24)]) |*svc| {
                if (!svc.key_complete) continue;
                if (services.queryDetails(alloc, svc.key.get())) |config| {
                    if (!checked_service) {
                        smokeExpect(config.mode != .unknown and config.image.get().len > 0, "service configuration missing start type or command");
                        checked_service = true;
                        smokeLog("Read-only service configuration checked\r\n");
                    }
                    if (config.requires) |*rel| {
                        checked_requirements = true;
                        live_relation_seen = live_relation_seen or rel.count > 0;
                    }
                    if (config.depended_on_by) |*rel| {
                        checked_dependents = true;
                        live_relation_seen = live_relation_seen or rel.count > 0;
                    }
                    if (checked_requirements and checked_dependents and live_relation_seen) break;
                }
            }
            var unknown_out: inventory_text.ServiceRelationBuffer = undefined;
            const unknown_label = std.mem.eql(u16, inventory_text.relatedServices(null, &unknown_out), w("Unavailable"));
            const empty = service_model.Relations{};
            const empty_label = std.mem.eql(u16, inventory_text.relatedServices(&empty, &unknown_out), w("None"));
            smokeExpect(unknown_label and empty_label, "service dependency labels did not distinguish unavailable from empty");
            smokeExpect(checked_requirements and checked_dependents, "native forward or reverse service dependency query was unavailable for all probed services");
            if (checked_requirements and checked_dependents and live_relation_seen) {
                smokeLog("Native Windows service dependencies read in both directions; a live relationship was present\r\n");
            } else if (checked_requirements and checked_dependents) {
                smokeLog("Native Windows service dependencies read in both directions; no live relationship in the probed sample\r\n");
            }
            smokeExpect(checked_service, "no accessible configurations in the service probe");
        }
    } else smokeExpect(false, "service inventory storage was never allocated");
    if (row) |self| {
        smokeServiceToProcess(self.counters.id, serviceEntries());
        showServicesFor(self.counters.id);
        smokeExpect(app.page == .services and app.service_target != null and
            app.service_target.?.id.same(self.counters.id) and app.service_visible == 0, "service navigation did not scope to verified PID or wait for a fresh service sample");
        showServices();
        smokeExpect(app.service_target == null, "ordinary Services page retained the PID filter");
        if (app.passed) smokeLog("Verified process-to-services identity and fresh-snapshot guard\r\n");
    }
    smokePage(apps_id, app.apps_tab);
    const application_rows = &app.app_rows[app.front];
    var self_app = false;
    for (application_rows.items()) |*entry| if (entry.identity.pid == c.GetCurrentProcessId() and entry.windows >= 1) {
        self_app = true;
    };
    smokeExpect(app.page == .applications and c.IsWindowVisible(app.apps_list) != 0 and
        application_rows.queried and !application_rows.unavailable and self_app, "own visible-window group missing");
    smokeExpect(c.SendMessageW(app.apps_list, c.LVM_GETITEMCOUNT, 0, 0) == application_rows.count, "application group list count");
    if (self_app) smokeLog("Visible desktop windows grouped by verified process\r\n");
    var live_history = false;
    for (application_rows.items()) |*entry| if (entry.identity.pid == c.GetCurrentProcessId() and
        entry.totals.work != null and entry.totals.peak_memory != null)
    {
        live_history = true;
    };
    smokeExpect(live_history, "sampled history missing for own visible-window group");
    _ = c.SendMessageW(app.app_group_button, c.BM_SETCHECK, c.BST_CHECKED, 0);
    smokePage(app_group_id, app.app_group_button);
    smokeExpect(application_rows.grouped and application_rows.group_count > 0 and application_rows.group_count <= application_rows.count and
        c.SendMessageW(app.apps_list, c.LVM_GETITEMCOUNT, 0, 0) == application_rows.group_count, "app ID grouping toggle did not show the grouped view");
    const actual_packaged_group = for (application_rows.groups[0..application_rows.group_count]) |g| {
        if (g.processes > 1) break true;
    } else false;
    if (actual_packaged_group) smokeLog("Grouped live processes with matching application identity\r\n") else smokeLog("Application grouping view verified; no multi-process app ID in this hosted sample\r\n");
    var saw_packaged_history = false;
    for (application_rows.groups[0..application_rows.group_count]) |g| {
        const representative = &application_rows.rows[g.first];
        if (representative.app_id.get().len == 0)
            smokeExpect(std.meta.eql(g.totals, representative.totals), "missing app ID lost the ordinary process history")
        else if (g.totals.peak_memory != null)
            saw_packaged_history = true;
    }
    if (saw_packaged_history) smokeLog("Verified observed app ID history on live Windows sample\r\n") else smokeLog("Packaged app history exercised in fixtures; preserved ordinary process history on hosted sample\r\n");
    _ = c.SendMessageW(app.app_group_button, c.BM_SETCHECK, c.BST_UNCHECKED, 0);
    smokePage(app_group_id, app.app_group_button);
    smokeExpect(c.SendMessageW(app.apps_list, c.LVM_GETITEMCOUNT, 0, 0) == application_rows.count, "ordinary process window groups not restored");
    for (application_rows.items(), 0..) |*entry, i| {
        if (entry.identity.pid != c.GetCurrentProcessId()) continue;
        smokeApplicationFilter(i, entry.identity);
        smokeApplicationSort(i, entry.identity);
        smokeApplicationNavigation(i, entry.identity);
        smokeAppHistoryClear(i);
        break;
    }
    smokePage(net_id, app.net_tab);
    const net = &app.net_rows[app.front];
    smokeExpect(app.page == .endpoints and c.IsWindowVisible(app.net_list) != 0 and
        net.queried == 4 and net.unavailable < 4, "endpoint page or tables unavailable");
    smokeExpect(c.SendMessageW(app.net_list, c.LVM_GETITEMCOUNT, 0, 0) == net.count, "local endpoint list count");
    smokeLoopback();
    const filtered_endpoints = smokeEndpointPidFilter(net);
    smokeExpect(filtered_endpoints, "native endpoint PID field did not retain exact matches or clear on Escape");
    if (filtered_endpoints) smokeLog("Native endpoint PID filter matched exact live rows and cleared on Escape\r\n");
    const port_filter = smokeEndpointPortFilter(&app.net_rows[app.front]);
    smokeExpect(port_filter, "endpoint port filter did not match live local or remote ports");
    if (port_filter) smokeLog("Native endpoint port filter matched exact real ports and rejected overflow\r\n");
    if (row) |self| {
        const followed = smokeEndpointNavigation(self.counters.id);
        smokeExpect(followed, "process endpoint navigation did not open the filter or reject stale identity");
        if (followed) smokeLog("Native process endpoint navigation opened a verified PID and rejected stale identity\r\n");
    }
    smokePage(file_id, app.file_tab);
    smokeExpect(app.page == .file_usage and c.IsWindowVisible(app.file_list) != 0, "switch to file usage");
    smokeFileUsage();
    smokePage(gpu_id, app.gpu_tab);
    if (row) |own| smokeGpuProcessFocus(own.counters.id);
    smokeGpuInventory();
    const live_engines = &app.gpu_rows[app.front];
    smokeExpect(app.page == .gpu_engines and c.IsWindowVisible(app.gpu_list) != 0 and
        c.SendMessageW(app.gpu_list, c.LVM_GETITEMCOUNT, 0, 0) == live_engines.count, "GPU engine view or row count missing");
    for (live_engines.items()) |engine_row| smokeExpect(engine_row.usage <= 1000, "engine utilization outside range");
    const stub: gpu_model.Row = .{ .key = .{ .adapter = .{ .luid = 15, .physical = 0 }, .ordinal = 2 }, .class = .video_decode, .usage = 251 };
    var gpu_text: [40]u16 = undefined;
    smokeExpect(std.mem.eql(u16, gpuCell(&stub, 3, &gpu_text), w("Video decode")) and
        std.mem.eql(u16, gpuCell(&stub, 4, &gpu_text), w("25.1")), "GPU engine row formatting");
    if (live_engines.count != 0) smokeLog("Live local GPU engine rows verified\r\n") else smokeLog("GPU engine list empty state and fixture verified; no GPU counters on this runner\r\n");
    smokeExpect(c.IsWindowVisible(app.gpu_memory_list) != 0 and
        c.SendMessageW(app.gpu_memory_list, c.LVM_GETITEMCOUNT, 0, 0) == live_engines.memory.count, "GPU adapter memory list not consistent with the current capture");
    const fixture_memory: gpu_model.AdapterMemory = .{ .key = stub.key.adapter, .dedicated = 0 };
    smokeExpect(std.mem.eql(u16, gpuMemoryCell(&fixture_memory, 2, &gpu_text), w("0")) and
        std.mem.eql(u16, gpuMemoryCell(&fixture_memory, 3, &gpu_text), w("--")), "GPU memory zero and unknown were conflated");
    const have_live_adapter_bytes = for (live_engines.memory.items()) |adapter| {
        if (adapter.dedicated != null or adapter.shared != null) break true;
    } else false;
    if (have_live_adapter_bytes) smokeLog("Live adapter GPU memory rows verified\r\n") else smokeLog("Adapter GPU memory unavailable; no-data view and fixture exercised\r\n");
    smokePage(cores_id, app.cores_tab);
    const sample_table = &app.core_rows[app.front];
    var valid_cores: usize = 0;
    for (sample_table.items()) |entry| {
        if (entry.used != null) valid_cores += 1;
    }
    smokeExpect(app.page == .cores and c.IsWindowVisible(app.cores_list) != 0 and
        sample_table.state == .measured and valid_cores > 0, "logical CPU readings not displayed");
    smokeExpect(c.SendMessageW(app.cores_list, c.LVM_GETITEMCOUNT, 0, 0) == sample_table.count, "logical CPU list count");
    if (valid_cores > 0) smokeLog("Live per-logical-CPU utilization checked\r\n");
    smokePage(processes_id, app.processes_tab);
    smokeExpect(app.page == .processes and c.IsWindowVisible(app.list) != 0 and c.IsWindowVisible(app.graph) == 0, "switch back to processes");

    _ = c.SendMessageW(app.tree_toggle, c.BM_SETCHECK, c.BST_CHECKED, 0);
    smokePage(tree_id, app.tree_toggle);
    smokeExpect(app.show_tree and app.order.items.len == snapshot().rows.items.len, "tree view lost unfiltered process rows");
    smokeProcessPidQuery();
    smokeFilterPaintTiming();
    smokeTreeCacheTiming();
    _ = c.SendMessageW(app.tree_toggle, c.BM_SETCHECK, c.BST_UNCHECKED, 0);
    smokePage(tree_id, app.tree_toggle);
    smokeExpect(!app.show_tree, "process list did not leave tree mode");
    smokeNavigation();
    smokeTabOrder();
    smokeEndTask();
    const tree_end = smokeEndTree();
    smokeExpect(tree_end, "native guarded tree did not refuse a changed plan or end exactly the owned parent and child");
    if (tree_end) smokeLog("Native owned process tree ended exactly the fixture parent and child; changed plan refused\r\n");
    if (app.smoke_history_baseline == .waiting) {
        app.smoke_waiting_to_close = true;
        request();
        return;
    }
    finishSmoke();
}

fn checkSmokeHistoryBaseline() void {
    if (app.smoke_history_baseline != .waiting or !appHistoryCurrent()) return;
    const rows = &app.app_rows[app.front];
    var own_peak = false;
    var zero_history = rows.queried and !rows.unavailable and rows.grouped;
    for (rows.items()) |*entry| {
        if (entry.identity.pid == c.GetCurrentProcessId()) own_peak = entry.totals.peak_memory != null;
        if (entry.totals.work != null or entry.observed_group_delta != null) zero_history = false;
    }
    for (rows.groups[0..rows.group_count]) |*group| {
        if (group.totals.work != null) zero_history = false;
    }
    const passed = own_peak and zero_history;
    app.smoke_history_baseline = if (passed) .verified else .failed;
    smokeExpect(passed, "first app sample after clear was missing or credited a pre-clear interval");
    if (passed) smokeLog("Native first application sample after clear started a fresh CPU history baseline\r\n");
    if (app.smoke_waiting_to_close) {
        app.smoke_waiting_to_close = false;
        finishSmoke();
    }
}

fn finishSmoke() void {
    if (app.passed) smokeLog("PASS: live processes, performance, devices, local sessions, startup inventory, services, application groups, local endpoints, file usage and logical CPU\r\n");
    _ = c.PostMessageW(app.window, c.WM_CLOSE, 0, 0);
}

fn headerOf(list: c.HWND) c.HWND {
    return @ptrFromInt(@as(usize, @bitCast(c.SendMessageW(list, c.LVM_GETHEADER, 0, 0))));
}

fn sortMarker(list: c.HWND, selected_column: ?usize, descending: bool) void {
    const header = headerOf(list) orelse return;
    const count = c.SendMessageW(header, c.HDM_GETITEMCOUNT, 0, 0);
    if (count <= 0) return;
    const mask = c.HDF_SORTUP | c.HDF_SORTDOWN;
    for (0..@intCast(count)) |column| {
        var item: c.HDITEMW = .{ .mask = c.HDI_FORMAT };
        const arg: c.LPARAM = @bitCast(@intFromPtr(&item));
        if (c.SendMessageW(header, c.HDM_GETITEMW, column, arg) == 0) continue;
        const flags: c_int = if (selected_column == column) (if (descending) c.HDF_SORTDOWN else c.HDF_SORTUP) else 0;
        const next = (item.fmt & ~@as(c_int, mask)) | flags;
        if (item.fmt == next) continue;
        item.fmt = next;
        _ = c.SendMessageW(header, c.HDM_SETITEMW, column, arg);
    }
}

fn updateProcessSortMarker() void {
    sortMarker(app.list, if (treeEnabled()) null else @backingInt(app.sort.column), app.sort.descending);
}

fn sortUsersColumn(column: i32) void {
    if (column < 0 or column >= @typeInfo(inventory_order.UserColumn).@"enum".field_names.len) return;
    const keep: ?UserSelection = if (selectedUserSource()) |source| .{ .source = source } else null;
    const sort = inventory_order.UserSort.click(app.user_sort, @fromBackingInt(@intCast(column)));
    app.user_sort = sort;
    updateUsers(keep);
    sortMarker(app.users_list, @intCast(column), sort.descending);
    if (inventorySelection(app.users_list, app.user_visible)) |i| _ = c.SendMessageW(app.users_list, c.LVM_ENSUREVISIBLE, i, 0);
}

fn sortServicesColumn(column: i32) void {
    if (column < 0 or column >= @typeInfo(inventory_order.ServiceColumn).@"enum".field_names.len) return;
    const keep = serviceSelectionKey();
    const sort = inventory_order.ServiceSort.click(app.service_sort, @fromBackingInt(@intCast(column)));
    app.service_sort = sort;
    updateServices(keep);
    sortMarker(app.services_list, @intCast(column), sort.descending);
    if (inventorySelection(app.services_list, app.service_visible)) |i| _ = c.SendMessageW(app.services_list, c.LVM_ENSUREVISIBLE, i, 0);
}

fn sortApplicationColumn(column: i32) void {
    if (app.page != .applications or column < 0 or column >= @typeInfo(inventory_order.AppColumn).@"enum".field_names.len) return;
    const sort = inventory_order.AppSort.click(app.app_sort, @fromBackingInt(@intCast(column)));
    app.app_sort = sort;
    updateApps();
    sortMarker(app.apps_list, @intCast(column), sort.descending);
    if (inventorySelection(app.apps_list, app.app_visible)) |i| _ = c.SendMessageW(app.apps_list, c.LVM_ENSUREVISIBLE, i, 0);
}

fn sortStartupColumn(column: i32) void {
    if (column < 0 or column >= @typeInfo(inventory_order.StartupColumn).@"enum".field_names.len) return;
    const keep = if (inventorySelection(app.startup_list, app.startup_visible)) |i| app.startup_index[i] else null;
    const sort = inventory_order.StartupSort.click(app.startup_sort, @fromBackingInt(@intCast(column)));
    app.startup_sort = sort;
    updateStartup();
    if (keep) |source| setInventorySelection(app.startup_list, app.startup_visible, std.mem.indexOfScalar(u16, app.startup_index[0..app.startup_visible], source));
    sortMarker(app.startup_list, @intCast(column), sort.descending);
    if (inventorySelection(app.startup_list, app.startup_visible)) |i| _ = c.SendMessageW(app.startup_list, c.LVM_ENSUREVISIBLE, i, 0);
}

fn notify(lp: c.LPARAM) void {
    const header: *const c.NMHDR = @ptrFromInt(@as(usize, @bitCast(lp)));
    const device = header.idFrom == device_list_id;
    const users = header.idFrom == users_list_id;
    const startup_entry = header.idFrom == startup_list_id;
    const service = header.idFrom == services_list_id;
    const application = header.idFrom == apps_list_id;
    const net = header.idFrom == net_list_id;
    const file = header.idFrom == file_list_id;
    const core = header.idFrom == cores_list_id;
    const gpu = header.idFrom == gpu_list_id;
    const gpu_memory = header.idFrom == gpu_memory_list_id;
    if (!device and !users and !startup_entry and !service and !application and !net and !file and !core and !gpu and !gpu_memory and header.idFrom != list_id) return;
    switch (header.code) {
        c.ZT_DISPLAY => {
            const info: *c.NMLVDISPINFOW = @ptrFromInt(@intFromPtr(header));
            const item = &info.item;
            if ((item.mask & c.LVIF_TEXT) == 0 or item.cchTextMax <= 0 or item.pszText == null or item.iItem < 0) return;
            var buf: [290]u16 = undefined;
            const i: usize = @intCast(item.iItem);
            const str = if (device) blk: {
                const table = app.device_rows[app.front].items();
                if (i >= table.len) return;
                break :blk deviceCell(&table[i], item.iSubItem, &buf);
            } else if (gpu_memory) blk: {
                const rows = app.gpu_rows[app.front].memory.items();
                if (i >= rows.len) return;
                break :blk gpuMemoryCell(&rows[i], item.iSubItem, &buf);
            } else if (gpu) blk: {
                const rows = scopedGpuRows();
                if (i >= rows.len) return;
                break :blk gpuCell(&rows[i], item.iSubItem, &buf);
            } else if (core) blk: {
                const entries = app.core_rows[app.front].items();
                if (i >= entries.len) return;
                break :blk coreCell(&entries[i], item.iSubItem, &buf);
            } else if (file) blk: {
                if (app.file_generation != app.file_revisions[app.front]) return;
                const entries = app.file_rows[app.front].items();
                if (i >= entries.len) return;
                break :blk fileCell(&entries[i], item.iSubItem, &buf);
            } else if (net) blk: {
                const entries = app.net_rows[app.front].peek();
                const row = app.net_filter.index(&app.net_indices, app.net_visible, i) orelse return;
                if (row >= entries.len) return;
                break :blk endpointCell(&entries[row], item.iSubItem, &buf);
            } else if (application) applicationCell(i, item.iSubItem, &buf) orelse return else if (service) blk: {
                const entries = serviceEntries();
                if (i >= app.service_visible) return;
                break :blk inventory_text.serviceCell(&entries[app.service_index[i]], item.iSubItem, &buf);
            } else if (startup_entry) blk: {
                const entries = app.startup_rows[app.front].items();
                if (i >= app.startup_visible or app.startup_index[i] >= entries.len) return;
                break :blk inventory_text.startupCell(&entries[app.startup_index[i]], item.iSubItem);
            } else if (users) blk: {
                const user_rows = app.user_rows[app.front].slice();
                if (i >= app.user_visible) return;
                const row = app.user_indexes[i];
                if (row >= user_rows.len) return;
                break :blk inventory_text.userCell(&user_rows[row], item.iSubItem, snapshot().capacity, &buf);
            } else blk: {
                if (i >= app.order.items.len) return;
                const index = app.order.items[i];
                const process = &snapshot().rows.items[index];
                if (treeEnabled() and item.iSubItem == 0) break :blk treeName(process, app.tree_depth[index], &buf);
                break :blk cell(process, item.iSubItem, &buf);
            };
            const n = @min(str.len, @as(usize, @intCast(item.cchTextMax - 1)));
            @memcpy(item.pszText[0..n], str[0..n]);
            item.pszText[n] = 0;
        },
        c.ZT_COLUMN => {
            const info: *const c.NMLISTVIEW = @ptrFromInt(@intFromPtr(header));
            if (application) return sortApplicationColumn(info.iSubItem);
            if (startup_entry) return sortStartupColumn(info.iSubItem);
            if (service) return sortServicesColumn(info.iSubItem);
            if (users) return sortUsersColumn(info.iSubItem);
            if (device or net or file or core or gpu or gpu_memory or treeEnabled()) return;
            if (info.iSubItem >= 0 and info.iSubItem < Column.count) {
                const i: usize = @intCast(info.iSubItem);
                if (columnWidth(i) == 0) return;
                app.sort.click(@fromBackingInt(@intCast(i)));
                refreshView();
                updateProcessSortMarker();
            }
        },
        c.ZT_DOUBLECLICK => {
            if (application) {
                const click: *const c.NMITEMACTIVATE = @ptrFromInt(@intFromPtr(header));
                if (click.iItem >= 0) activateApplication(@intCast(click.iItem));
                return;
            }
            if (device and selectedDeviceKey() != null) requestDeviceDetails() else if (service) showServiceDetails() else if (users) showSelectedSessionProcesses() else if (!device and !startup_entry and !net and !file and !core and !gpu and !gpu_memory)
                showDetails();
        },
        else => {},
    }
}

fn rescaleListColumns(list: c.HWND, old_dpi: u32, new_dpi: u32) void {
    const header = headerOf(list) orelse return;
    const columns = c.SendMessageW(header, c.HDM_GETITEMCOUNT, 0, 0);
    if (columns <= 0) return;
    for (0..@intCast(columns)) |i| {
        const width = c.SendMessageW(list, c.LVM_GETCOLUMNWIDTH, i, 0);
        _ = c.SendMessageW(list, c.LVM_SETCOLUMNWIDTH, i, c.MulDiv(@intCast(width), @intCast(new_dpi), @intCast(old_dpi)));
    }
}

fn proc(h: c.HWND, msg: c.UINT, wp: c.WPARAM, lp: c.LPARAM) callconv(.winapi) c.LRESULT {
    switch (msg) {
        c.WM_GETMINMAXINFO => if (lp != 0) {
            const info: *c.MINMAXINFO = @ptrFromInt(@as(usize, @bitCast(lp)));
            if (minimumDeskWindow(c.GetDpiForWindow(h))) |minimum| {
                info.ptMinTrackSize.x = @max(info.ptMinTrackSize.x, minimum.x);
                info.ptMinTrackSize.y = @max(info.ptMinTrackSize.y, minimum.y);
            }
            return 0;
        },
        c.WM_SIZE => sizeChanged(wp == c.SIZE_MINIMIZED),
        c.WM_SYSCOLORCHANGE => {
            app.graph_high_contrast = performance.systemHighContrast();
            for ([_]c.HWND{ app.graph, app.device_graph }) |graph| {
                if (graph != null) _ = c.InvalidateRect(graph, null, 1);
            }
            return c.DefWindowProcW(h, msg, wp, lp);
        },
        c.WM_DPICHANGED => {
            const old = app.dpi;
            app.dpi = @intCast(wp & 0xffff);
            for ([_]c.HWND{ app.list, app.device_list, app.users_list, app.startup_list, app.services_list, app.apps_list, app.net_list, app.file_list, app.cores_list, app.gpu_list, app.gpu_memory_list }) |list|
                rescaleListColumns(list, old, app.dpi);
            const r: *const c.RECT = @ptrFromInt(@as(usize, @bitCast(lp)));
            _ = c.SetWindowPos(h, null, r.left, r.top, r.right - r.left, r.bottom - r.top, c.SWP_NOZORDER | c.SWP_NOACTIVATE);
            fonts();
            layout();
        },
        c.WM_INITMENUPOPUP => {
            if (wp != @intFromPtr(app.window_menus.view)) return c.DefWindowProcW(h, msg, wp, lp);
            updateDisplayMenu();
        },
        c.WM_TIMER => if (wp == sample_timer and app.timer_period != null and
            menus.effectivePeriod(app.refresh_mode, app.pause_minimized, app.minimized) != null) request(),
        c.WM_COMMAND => {
            const id = wp & 0xffff;
            if (lp == 0 and wp >> 16 == 0) {
                if (menus.command(id)) |action| {
                    switch (action) {
                        .topmost => toggleAlwaysOnTop(),
                        .pause_minimized => togglePauseMinimized(),
                        .column => |index| toggleProcessColumn(index),
                        .remember_view => {
                            toggleRememberView();
                            return 0;
                        },
                        .refresh => |mode| if (!setRefresh(mode)) {
                            _ = c.SetWindowTextW(app.summary, w("Could not change the automatic refresh rate."));
                            return 0;
                        } else if (mode == .paused) return 0,
                    }
                    saveViewIfRequested();
                    return 0;
                }
            }
            if (id == search_id and wp >> 16 == c.EN_CHANGE and app.list != null) refreshView();
            if (id == detail_id and wp >> 16 == c.BN_CLICKED) showDetails();
            if (id == tree_id and wp >> 16 == c.BN_CLICKED) updateTreeMode();
            if (id == end_id and wp >> 16 == c.BN_CLICKED) confirmEndTask();
            if (id == priority_id and wp >> 16 == c.BN_CLICKED) confirmPriority();
            if (id == eco_id and wp >> 16 == c.BN_CLICKED) confirmEco();
            if (id == affinity_id and wp >> 16 == c.BN_CLICKED) confirmAffinity();
            if (id == run_task_id and wp >> 16 == c.BN_CLICKED) runNewTask();
            if (id == processes_id and wp >> 16 == c.BN_CLICKED) switchPage(.processes);
            if (id == performance_id and wp >> 16 == c.BN_CLICKED) switchPage(.performance);
            if (id == devices_id and wp >> 16 == c.BN_CLICKED) switchPage(.devices);
            if (id == device_track_id and wp >> 16 == c.BN_CLICKED and app.page == .devices) trackSelectedDevice();
            if (id == device_details_id and wp >> 16 == c.BN_CLICKED and app.page == .devices) requestDeviceDetails();
            if (id == users_id and wp >> 16 == c.BN_CLICKED) switchPage(.users);
            if (id == startup_id and wp >> 16 == c.BN_CLICKED) switchPage(.startup);
            if (id == startup_scan_id and wp >> 16 == c.BN_CLICKED) requestStartupScan();
            if (id == startup_filter_id and wp >> 16 == c.EN_CHANGE and app.startup_list != null) updateStartup();
            if (id == startup_settings_id and wp >> 16 == c.BN_CLICKED and app.page == .startup) {
                if (c.zt_open_startup_settings(app.window) == 0)
                    _ = c.SetWindowTextW(app.startup_summary, w("Windows could not open its Startup Apps settings."));
            }
            if (id == services_id and wp >> 16 == c.BN_CLICKED) showServices();
            if (id == apps_id and wp >> 16 == c.BN_CLICKED) switchPage(.applications);
            if (id == app_group_id and wp >> 16 == c.BN_CLICKED) refreshAppGrouping();
            if (id == app_filter_id and wp >> 16 == c.EN_CHANGE and app.page == .applications and app.apps_list != null) updateApps();
            if (id == app_background_id and wp >> 16 == c.BN_CLICKED) updateAppHistoryMode();
            if (id == app_history_reset_id and wp >> 16 == c.BN_CLICKED) clearAppHistory();
            if (id == app_recent_history_id and wp >> 16 == c.BN_CLICKED) requestRecentHistory();
            if (id == net_id and wp >> 16 == c.BN_CLICKED) switchPage(.endpoints);
            if (id == net_pid_id and wp >> 16 == c.EN_CHANGE and app.net_list != null) updateEndpointFilter();
            if (id == file_id and wp >> 16 == c.BN_CLICKED) switchPage(.file_usage);
            if (id == cores_id and wp >> 16 == c.BN_CLICKED) switchPage(.cores);
            if (id == gpu_id and wp >> 16 == c.BN_CLICKED) switchPage(.gpu_engines);
            if (id == gpu_info_id and wp >> 16 == c.BN_CLICKED) requestGpuInfo();
            if (id == file_inspect_id and wp >> 16 == c.BN_CLICKED) inspectSelectedFile();
            if (id == file_edit_id and wp >> 16 == c.EN_CHANGE and app.file_list != null) {
                app.file_generation +%= 1;
                app.file_requested = false;
                app.file_pending = false;
                app.file_problem = false;
                app.file_input_issue = .none;
                updateFileUsage();
            }
            if (id == services_filter_id and wp >> 16 == c.EN_CHANGE and app.services_list != null)
                updateServices(serviceSelectionKey());
        },
        c.WM_DROPFILES => if (wp != 0) dropFileUsage(@ptrFromInt(wp)),
        c.WM_CONTEXTMENU => {
            if (columnMenuAnchor(@ptrFromInt(wp), contextPoint(lp))) |point| contextColumns(point) else if (app.page == .processes and wp == @intFromPtr(app.list))
                contextProcess(lp)
            else if (app.page == .services and wp == @intFromPtr(app.services_list))
                contextService(lp)
            else
                return c.DefWindowProcW(h, msg, wp, lp);
        },
        c.WM_NOTIFY => notify(lp),
        gpu_info_ready => finishGpuInfo(),
        startup_scan_ready => finishStartupScan(),
        service_control_ready => finishServiceControl(),
        process_inspection_ready => finishProcessInspection(),
        process_tree_control_ready => finishTreeEnd(),
        ready => {
            if (!app.completed.swap(false, .acquire)) return 0;
            const finished_app_history = app.app_history_versions[app.front ^ 1];
            const report_version = app.recent_history_work;
            const report = app.recent_history_result;
            app.recent_history_work = null;
            app.recent_history_result = null;
            if (app.smoke) if (report_version) |version| showRecentHistory(version, report);
            const gpu_info_complete = app.gpu_info_work and app.gpu_info_busy;
            app.busy = false;
            if (app.device_work) |key| {
                if (app.device_pending) |pending| {
                    if (app.page == .devices and std.meta.eql(pending, key) and app.device_request == null) {
                        app.device_pending = null;
                        app.device_details = if (app.device_result) |value| .{ .key = key, .result = value } else null;
                        if (wp == 0) updateDevices();
                    }
                }
            }
            if (wp != 0) {
                const keep = if (selected()) |r| r.counters.id else null;
                const old = snapshot();
                const on_services = app.page == .services;
                const changed_services = on_services and app.services_revision[app.front] != app.services_revision[app.front ^ 1];
                const scope = if (on_services) app.service_target else null;
                const was_live = if (scope) |target| serviceTargetLive(target.id) else false;
                const keep_service = if (changed_services or scope != null) serviceSelectionKey() else null;
                const keep_user = if (app.page == .users) userSelectionIdentity() else null;
                const keep_application = if (app.page == .applications) selectedApplicationKey() else null;
                app.front ^= 1;
                app.tree_layout_valid = false;
                const session_changed = observeSessionScope();
                if (!session_changed and sameOrder(old, snapshot())) {
                    _ = c.InvalidateRect(app.list, null, 0);
                } else rebuild(keep);
                updateSummary();
                const s = snapshot();
                app.history.push(.{
                    .cpu = s.cpu,
                    .disk = app.io[app.front].disk,
                    .network = app.io[app.front].network,
                    .gpu = app.io[app.front].graphics.usage,
                    .commit = if (app.memory_readings[app.front]) |m| m.percent() else null,
                    .ram = if (s.memory) |m| model.percent(m.ullTotalPhys -| m.ullAvailPhys, m.ullTotalPhys) else null,
                });
                if (app.page == .performance) updatePerformance();
                if (app.page == .devices) {
                    const table = &app.device_rows[app.front];
                    if (!device_history.sameLayout(&app.device_rows[app.front ^ 1], table)) {
                        const state: c.LVITEMW = .{ .stateMask = c.LVIS_SELECTED | c.LVIS_FOCUSED };
                        _ = c.SendMessageW(app.device_list, c.LVM_SETITEMSTATE, std.math.maxInt(usize), @intCast(@intFromPtr(&state)));
                    }
                    app.device_track.observe(table);
                    updateDevices();
                }
                if (app.page == .users) updateUsers(keep_user);
                if (app.page == .startup and app.startup_revisions[app.front] != app.startup_revisions[app.front ^ 1]) updateStartup();
                const scope_changed = if (scope) |target| was_live != serviceTargetLive(target.id) else false;
                if (changed_services or scope_changed) updateServices(keep_service);
                if (app.page == .applications) updateAppsKeeping(keep_application);
                if (app.file_generation == app.file_revisions[app.front]) app.file_pending = false;
                if (app.page == .endpoints) updateEndpoints();
                if (app.page == .file_usage) updateFileUsage();
                if (app.page == .cores) updateCores();
                if (app.page == .gpu_engines) updateGpuEngines();
                app.observations += 1;
                if (app.smoke) {
                    checkSmokeHistoryBaseline();
                    if (app.observations >= 3) smokeCheck();
                }
                if (app.file_requested) request();
            } else {
                if (app.file_work_len != 0 and app.file_work_revision == app.file_generation) {
                    app.file_problem = true;
                    app.file_pending = false;
                    if (app.page == .file_usage) updateFileUsage();
                }
                _ = c.SetWindowTextW(app.summary, w("Process sampling failed. Retrying..."));
                if (app.smoke) smokeLog("Sample failed; waiting for another attempt\r\n");
            }
            if (!app.smoke) if (report_version) |version| showRecentHistory(version, report);
            if (gpu_info_complete) {
                app.gpu_info_result_ready = c.PostMessageW(app.window, gpu_info_ready, 0, 0) != 0;
                if (!app.gpu_info_result_ready) {
                    app.gpu_info_busy = false;
                    _ = c.EnableWindow(app.gpu_info_button, 1);
                }
            }
            const current_gpu_focus = if (app.page == .gpu_engines) app.gpu_focus else null;
            if (app.device_request != null or app.gpu_info_requested or app.recent_history_requested or
                (app.service_rows == null and app.services_requested.load(.acquire)) or
                !sameGpuFocus(current_gpu_focus, app.gpu_work_focus) or
                finished_app_history != app.app_history_generation.load(.acquire)) request();
        },
        c.WM_DESTROY => {
            if (app.startup_scan) |scan| scan.cancel();
            if (app.service_control) |job| job.cancel();
            if (app.process_inspection) |job| job.cancel();
            if (app.tree_control) |job| job.cancel();
            clearAccessibleControls();
            c.PostQuitMessage(0);
        },
        else => return c.DefWindowProcW(h, msg, wp, lp),
    }
    return 0;
}

fn focusSearch() void {
    const field = switch (app.page) {
        .endpoints => app.net_pid_edit,
        .services => app.services_filter,
        .startup => app.startup_filter,
        .applications => app.app_filter,
        .processes => app.edit,
        else => blk: {
            switchPage(.processes);
            break :blk app.edit;
        },
    };
    _ = c.SetFocus(field);
    _ = c.SendMessageW(field, c.EM_SETSEL, 0, -1);
}

fn smokeStartupSearch() void {
    const ok = smokeSearchFocus(app.startup_filter);
    smokeExpect(ok, "find escaped the Startup page or failed to select its filter");
    if (ok) smokeLog("Native Startup find stays on its page and selects the filter text\r\n");
}

fn smokeServiceSearch() void {
    const ok = smokeSearchFocus(app.services_filter);
    smokeExpect(ok, "find escaped the Services page or failed to select its filter");
    if (ok) smokeLog("Native Services find stays on its page and selects the filter text\r\n");
}

fn smokeSearchFocus(field: c.HWND) bool {
    const page = app.page;
    const label = w("Zigtask-preview-filter");
    if (c.GetWindowTextLengthW(field) != 0 or c.SetWindowTextW(field, label) == 0) return false;
    defer _ = c.SetWindowTextW(field, w(""));
    const previous = c.GetFocus();
    defer if (previous != null) {
        _ = c.SetFocus(previous);
    };
    focusSearch();
    const range: usize = @bitCast(c.SendMessageW(field, c.EM_GETSEL, 0, 0));
    return app.page == page and c.GetFocus() == field and range == label.len << 16;
}

fn shortcut(msg: *const c.MSG) bool {
    if (msg.message != c.WM_KEYDOWN) return false;
    switch (msg.wParam) {
        '0', '1', '2', '3', '4', '5', '6', '7', '8', '9' => {
            if (c.GetKeyState(c.VK_CONTROL) >= 0) return false;
            if (msg.wParam == '6') app.service_target = null;
            switchPage(switch (msg.wParam) {
                '1' => .processes,
                '2' => .performance,
                '3' => .devices,
                '4' => .users,
                '5' => .startup,
                '6' => .services,
                '7' => .applications,
                '8' => .endpoints,
                '9' => .file_usage,
                else => .cores,
            });
        },
        'C' => {
            if (c.GetKeyState(c.VK_CONTROL) >= 0 or app.page != .processes or c.GetFocus() != app.list) return false;
            const row = selected() orelse return false;
            copyVisibleRow(row.counters.id);
        },
        'G' => {
            if (c.GetKeyState(c.VK_CONTROL) >= 0) return false;
            switchPage(.gpu_engines);
        },
        'N' => {
            if (c.GetKeyState(c.VK_CONTROL) >= 0) return false;
            runNewTask();
        },
        'F' => {
            if (c.GetKeyState(c.VK_CONTROL) >= 0) return false;
            focusSearch();
        },
        c.VK_ESCAPE => {
            if (app.page == .gpu_engines and app.gpu_focus != null) {
                app.gpu_focus = null;
                updateGpuEngines();
                request();
                return true;
            }
            if (app.page == .endpoints and app.net_filter != .all) {
                _ = c.SetWindowTextW(app.net_pid_edit, w(""));
                _ = c.SetFocus(app.net_list);
                return true;
            }
            if (app.page == .applications and c.GetWindowTextLengthW(app.app_filter) > 0) {
                _ = c.SetWindowTextW(app.app_filter, w(""));
                _ = c.SetFocus(app.apps_list);
                return true;
            }
            if (app.page == .services and app.service_target != null) {
                app.service_target = null;
                updateServices(null);
                return true;
            }
            if (app.page != .processes) return false;
            if (app.session_scope != null) {
                clearSessionScope();
                _ = c.SetFocus(app.list);
                return true;
            }
            _ = c.SetWindowTextW(app.edit, w(""));
            _ = c.SetFocus(app.list);
        },
        c.VK_F5 => switch (app.page) {
            .startup => requestStartup(),
            .services => requestServices(),
            .file_usage => inspectSelectedFile(),
            else => request(),
        },
        c.VK_RETURN => {
            const focus = c.GetFocus();
            switch (app.page) {
                .processes => if (focus == app.list) showDetails() else return false,
                .users => if (focus == app.users_list) showSelectedSessionProcesses() else return false,
                .services => if (focus == app.services_list) showServiceDetails() else return false,
                .devices => if (focus == app.device_list and selectedDeviceKey() != null) requestDeviceDetails() else return false,
                .applications => if (focus == app.apps_list) activateSelectedApplication() else return false,
                .file_usage => if (focus == app.file_edit) inspectSelectedFile() else return false,
                else => return false,
            }
        },
        else => return false,
    }
    return true;
}

pub fn wWinMain(_: std.os.windows.HINSTANCE, _: ?std.os.windows.HINSTANCE, command: [*:0]u16, _: c_int) c_int {
    const mode = launch.mode(alloc, std.mem.span(command)) catch return 1;
    if (mode == .disposable_child) {
        c.Sleep(15_000);
        return 0;
    }
    if (mode == .disposable_tree_fixture) return disposableTreeFixture();
    if (mode == .disposable_history_window) return historyWindowFixture();
    initApp();
    if (mode == .argument_probe) return 42;
    app.smoke = mode == .smoke;
    app.allow_end_task = mode == .allow_end_task;
    app.allow_end_tree = mode == .allow_end_tree;
    app.allow_priority = mode == .allow_priority;
    app.allow_eco = mode == .allow_eco;
    app.allow_affinity = mode == .allow_affinity;
    app.allow_service_start = mode == .allow_service_start;
    app.allow_service_stop = mode == .allow_service_stop;
    app.allow_service_restart = mode == .allow_service_restart;
    if (app.smoke) smokeLog("Smoke started\r\n");
    run() catch |err| {
        if (app.smoke) {
            smokeLog(@errorName(err));
            smokeLog("\r\n");
        } else {
            var text: [160]u16 = undefined;
            _ = c.MessageBoxW(null, win.decimal("Could not start Zigtask: {s}", .{@errorName(err)}, &text).ptr, w("Zigtask"), c.MB_OK | c.MB_ICONERROR);
        }
        return 1;
    };
    return 0;
}

fn run() !void {
    var icc: c.INITCOMMONCONTROLSEX = .{ .dwSize = @sizeOf(c.INITCOMMONCONTROLSEX), .dwICC = c.ICC_LISTVIEW_CLASSES };
    if (c.InitCommonControlsEx(&icc) == 0) return error.ControlsUnavailable;
    const instance = c.GetModuleHandleW(null);
    const wc: c.WNDCLASSW = .{
        .lpfnWndProc = proc,
        .hInstance = instance,
        .hCursor = c.LoadCursorW(null, @ptrFromInt(32512)),
        .hbrBackground = c.GetSysColorBrush(c.COLOR_WINDOW),
        .lpszClassName = w("ZigtaskWindow"),
    };
    if (c.RegisterClassW(&wc) == 0) return error.RegisterWindow;
    var graph_wc = wc;
    graph_wc.lpfnWndProc = graphProc;
    graph_wc.lpszClassName = graph_class;
    if (c.RegisterClassW(&graph_wc) == 0) return error.RegisterGraph;
    app.cpu_count = c.GetActiveProcessorCount(c.ALL_PROCESSOR_GROUPS);
    app.graph_high_contrast = performance.systemHighContrast();
    app.window = c.CreateWindowExW(0, wc.lpszClassName, w("Zigtask"), main_window_style, c.CW_USEDEFAULT, c.CW_USEDEFAULT, 900, 600, null, null, instance, null) orelse return error.CreateWindow;
    defer if (c.IsWindow(app.window) != 0) {
        _ = c.DestroyWindow(app.window);
    };
    app.dpi = c.GetDpiForWindow(app.window);
    app.window_menus = try menus.attach(app.window);
    keepInitialWindowUsable();
    try controls();
    nameAccessibleControls();
    defer if (app.font != null) {
        _ = c.DeleteObject(app.font);
    };
    try app.order.ensureTotalCapacity(alloc, sampler.limit);
    defer app.order.deinit(alloc);
    defer for (&app.snapshots) |*s| s.deinit(alloc);
    app.wake = c.CreateEventW(null, 0, 0, null) orelse return error.WakeEvent;
    defer _ = c.CloseHandle(app.wake);
    const thread = try std.Thread.spawn(.{}, worker, .{});
    defer {
        app.stopping.store(true, .release);
        if (app.process_inspection) |job| {
            job.deinit();
            alloc.destroy(job);
        }
        if (app.tree_control) |job| {
            job.deinit();
            alloc.destroy(job);
        }
        if (app.service_control) |job| {
            job.deinit();
            alloc.destroy(job);
        }
        if (app.startup_scan) |scan| {
            scan.deinit();
            alloc.destroy(scan);
        }
        _ = c.SetEvent(app.wake);
        thread.join();
        if (app.service_rows) |rows| alloc.destroy(rows);
        if (app.recent_history_result) |report| alloc.free(report);
    }
    app.timer_ready = true;
    // Smoke never reads or changes the account's actual saved choices.
    app.prefs_store = if (app.smoke) null else PrefsStore.user();
    const start_mode = if (app.prefs_store) |store| blk: {
        const saved = store.load() orelse break :blk .normal;
        app.remember_view = true;
        break :blk restoreView(saved);
    } else .normal;
    if (!setRefresh(start_mode)) return error.TimerFailed;
    updateDisplayMenu();
    _ = c.ShowWindow(app.window, c.SW_SHOW);
    _ = c.UpdateWindow(app.window);
    defer if (app.smoke_history_fixture) |fixture| {
        if (c.WaitForSingleObject(fixture.hProcess, 0) == c.WAIT_TIMEOUT)
            _ = c.TerminateProcess(fixture.hProcess, 1);
        _ = c.CloseHandle(fixture.hProcess);
    };
    if (app.smoke) {
        app.smoke_history_fixture = spawnHistoryFixture();
        app.smoke_deadline = c.GetTickCount64() +| 14_000;
        smokeLog("Window opened; waiting for live samples\r\n");
    }
    _ = c.SetFocus(app.list);
    request();
    var msg: c.MSG = undefined;
    while (true) {
        const result = c.GetMessageW(&msg, null, 0, 0);
        if (result == -1) return error.MessageLoop;
        if (result == 0) break;
        if (shortcut(&msg)) continue;
        if (msg.message == c.WM_KEYDOWN and msg.wParam == c.VK_TAB) {
            advanceTabFocus(c.GetKeyState(c.VK_SHIFT) < 0);
            continue;
        }
        _ = c.TranslateMessage(&msg);
        _ = c.DispatchMessageW(&msg);
    }
    if (app.smoke and !app.passed) return error.SmokeFailed;
}
