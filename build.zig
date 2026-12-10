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
    // This SDK shim needs C headers, not a C runtime in the executable.
    const shim = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true });
    shim.addCSourceFile(.{ .file = b.path("src/win_native.c"), .flags = &.{"-ffreestanding"} });
    module.addObjectFile(b.addObject(.{ .name = "win_native", .root_module = shim }).getEmittedBin());
    for ([_][]const u8{ "user32", "kernel32", "gdi32", "comctl32", "psapi", "iphlpapi", "pdh", "wtsapi32", "advapi32", "shell32", "ole32", "dwmapi", "ws2_32", "rstrtmgr", "comdlg32", "api-ms-win-core-realtime-l1-1-1" }) |lib| module.linkSystemLibrary(lib, .{});
    const exe = b.addExecutable(.{ .name = "Zigtask", .root_module = module, .win32_manifest = b.path("src/Zigtask.manifest") });
    exe.subsystem = .windows;
    b.installArtifact(exe);
}
