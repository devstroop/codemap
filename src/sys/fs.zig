const std = @import("std");
const builtin = @import("builtin");

pub const is_wasm = builtin.cpu.arch == .wasm32 or builtin.cpu.arch == .wasm64;

/// Normalizes a workspace-relative path to POSIX forward slashes and rejects
/// parent-directory escapes or absolute host paths.
pub fn normalizeRelPath(allocator: std.mem.Allocator, raw_path: []const u8) ![]u8 {
    if (raw_path.len == 0) return error.InvalidRelativePath;
    if (raw_path[0] == '/' or raw_path[0] == '\\') return error.AbsolutePathNotAllowed;
    if (raw_path.len >= 2 and raw_path[1] == ':') return error.AbsolutePathNotAllowed;

    var buf: std.ArrayList(u8) = .empty;
    errdefer buf.deinit(allocator);

    var it = std.mem.tokenizeAny(u8, raw_path, "/\\");
    while (it.next()) |seg| {
        if (std.mem.eql(u8, seg, ".")) continue;
        if (std.mem.eql(u8, seg, "..")) return error.PathEscapeNotAllowed;
        if (buf.items.len > 0) try buf.append(allocator, '/');
        try buf.appendSlice(allocator, seg);
    }

    if (buf.items.len == 0) {
        try buf.append(allocator, '.');
    }
    return buf.toOwnedSlice(allocator);
}

test "normalizeRelPath enforces workspace-relative POSIX paths" {
    const gpa = std.testing.allocator;

    const p1 = try normalizeRelPath(gpa, ".\\src\\ir\\graph.zig");
    defer gpa.free(p1);
    try std.testing.expectEqualStrings("src/ir/graph.zig", p1);

    try std.testing.expectError(error.AbsolutePathNotAllowed, normalizeRelPath(gpa, "/Users/dev/repo"));
    try std.testing.expectError(error.AbsolutePathNotAllowed, normalizeRelPath(gpa, "C:\\repo\\a.zig"));
    try std.testing.expectError(error.PathEscapeNotAllowed, normalizeRelPath(gpa, "../secret.txt"));
}
