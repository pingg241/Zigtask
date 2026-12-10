const std = @import("std");
const c = @import("win.zig").c;
const topology = @import("topology_model.zig");

pub const Reading = struct {
    cores: ?u32 = null,
    packages: ?u32 = null,
    groups: ?u32 = null,
};

pub fn read(allocator: std.mem.Allocator) Reading {
    const groups = c.GetActiveProcessorGroupCount();
    return .{
        .cores = count(allocator, c.RelationProcessorCore),
        .packages = count(allocator, c.RelationProcessorPackage),
        .groups = if (groups > 0) groups else null,
    };
}

fn count(allocator: std.mem.Allocator, relationship: c.LOGICAL_PROCESSOR_RELATIONSHIP) ?u32 {
    var len: c.DWORD = 0;
    if (c.GetLogicalProcessorInformationEx(relationship, null, &len) != 0 or
        c.GetLastError() != c.ERROR_INSUFFICIENT_BUFFER) return null;
    const minimum = 8 + @sizeOf(c.PROCESSOR_RELATIONSHIP);
    if (len < minimum or len > 2 * 1024 * 1024) return null;
    // Win32 output needs native alignment; parse only the bytes reported as written.
    const storage = allocator.alloc(u64, (@as(usize, len) + 7) / 8) catch return null;
    defer allocator.free(storage);
    const bytes = std.mem.sliceAsBytes(storage);
    if (c.GetLogicalProcessorInformationEx(relationship, @ptrCast(storage.ptr), &len) == 0 or len > bytes.len) return null;
    return topology.countRecords(bytes[0..len], @intCast(relationship), minimum);
}
