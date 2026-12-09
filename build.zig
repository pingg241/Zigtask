const std = @import("std");

pub fn build(b: *std.Build) void {
    const exe = b.addExecutable(.{
        .name = "Zigtask",
        .root_source_file = b.path("src/main.zig"),
        .target = b.resolveTargetQuery(.{ .cpu_arch = .x86_64, .os_tag = .windows, .abi = .gnu }),
        .optimize = b.standardOptimizeOption(.{}),
    });
    exe.subsystem = .Windows;
    exe.linkLibC();
    for ([_][]const u8{ "user32", "kernel32", "gdi32", "comctl32", "psapi" }) |lib| exe.linkSystemLibrary(lib);
    exe.addIncludePath(b.path("src"));
    exe.win32_manifest = b.path("src/Zigtask.manifest");
    b.installArtifact(exe);
}
