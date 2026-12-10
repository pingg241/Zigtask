const std = @import("std");

pub fn build(b: *std.Build) void {
    const Arch = enum { x86_64, aarch64 };
    const arch = b.option(Arch, "windows-arch", "Windows executable architecture") orelse .x86_64;
    const target = b.resolveTargetQuery(.{
        .cpu_arch = switch (arch) {
            .x86_64 => .x86_64,
            .aarch64 => .aarch64,
        },
        .os_tag = .windows,
        .abi = .gnu,
    });
    const optimize = b.standardOptimizeOption(.{});
    const module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .debug) null else true,
    });
    const api = b.addTranslateC(.{ .root_source_file = b.path("src/win.h"), .target = target, .optimize = optimize });
    const bindings = api.createModule();
    bindings.link_libc = false;
    module.addImport("win_api", bindings);
    // Each SDK shim needs headers but does not link a C runtime into the EXE.
    for ([_][]const u8{ "win_native", "startup_tasks" }) |name| {
        const shim = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true });
        shim.addCSourceFile(.{ .file = b.path(b.fmt("src/{s}.c", .{name})), .flags = &.{"-ffreestanding"} });
        module.addObjectFile(b.addObject(.{ .name = name, .root_module = shim }).getEmittedBin());
    }
    for ([_][]const u8{ "user32", "kernel32", "gdi32", "comctl32", "psapi", "iphlpapi", "pdh", "wtsapi32", "advapi32", "shell32", "ole32", "dwmapi", "ws2_32", "rstrtmgr", "comdlg32", "api-ms-win-core-realtime-l1-1-1" }) |lib| module.linkSystemLibrary(lib, .{});
    const version_text = std.mem.trim(u8, @embedFile("VERSION"), " \t\r\n");
    const version = std.SemanticVersion.parse(version_text) catch @panic("VERSION must contain major.minor.patch");
    if (version.pre != null or version.build != null or
        version.major > std.math.maxInt(u16) or version.minor > std.math.maxInt(u16) or version.patch > std.math.maxInt(u16))
        @panic("VERSION must be a three-part release version with 16-bit components");
    const app_options = b.addOptions();
    app_options.addOption([4]u16, "file_version", .{ @intCast(version.major), @intCast(version.minor), @intCast(version.patch), 0 });
    module.addOptions("app_options", app_options);
    const resources = b.addWriteFiles();
    const version_rc = resources.add("version.rc", b.fmt(@embedFile("src/version.rc.in"), .{
        version.major, version.minor, version.patch, version_text,
    }));
    module.addWin32ResourceFile(.{ .file = version_rc });
    const exe = b.addExecutable(.{ .name = "Zigtask", .root_module = module, .win32_manifest = b.path("src/Zigtask.manifest") });
    exe.subsystem = .windows;
    b.installArtifact(exe);

    // A dedicated CI step keeps the SCM probe out of portable builds.
    const fixture_step = b.step("service-start-probe", "Build the disposable service CI probe");
    const probe = b.createModule(.{
        .root_source_file = b.path("src/service_start_probe.zig"),
        .target = target,
        .optimize = optimize,
    });
    probe.addImport("win_api", bindings);
    probe.linkSystemLibrary("advapi32", .{});
    probe.linkSystemLibrary("kernel32", .{});
    const test_exe = b.addExecutable(.{ .name = "ZigtaskServiceProbe", .root_module = probe });
    test_exe.subsystem = .windows;
    fixture_step.dependOn(&b.addInstallArtifact(test_exe, .{}).step);
}
