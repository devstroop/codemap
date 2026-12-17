const std = @import("std");
const Io = std.Io;
const hash = @import("../sys/hash.zig");

pub const CacheLevel = enum {
    l1,
    l2,
    l3,

    pub fn dirName(self: CacheLevel) []const u8 {
        return switch (self) {
            .l1 => ".codemap/cache/l1",
            .l2 => ".codemap/cache/l2",
            .l3 => ".codemap/cache/l3",
        };
    }

    pub fn ext(self: CacheLevel) []const u8 {
        return switch (self) {
            .l1, .l2 => ".bin",
            .l3 => ".scene.json",
        };
    }

    pub fn maxReadBytes(self: CacheLevel) usize {
        return switch (self) {
            .l1, .l2 => 16 * 1024 * 1024,
            .l3 => 256 * 1024 * 1024,
        };
    }
};

pub fn l1Key(file_hash: hash.Digest, grammar_ver: []const u8, engine_ver: []const u8) hash.Digest {
    return hash.hashTagged("l1", &.{ &file_hash, grammar_ver, engine_ver });
}

pub fn l2Key(file_hash: hash.Digest, dep_closure_hash: hash.Digest, lsp_server_ver: []const u8) hash.Digest {
    return hash.hashTagged("l2", &.{ &file_hash, &dep_closure_hash, lsp_server_ver });
}

pub fn l3Key(ir_hash: hash.Digest, view_config_hash: []const u8, layout_lock_hash: []const u8) hash.Digest {
    return hash.hashTagged("l3", &.{ &ir_hash, view_config_hash, layout_lock_hash });
}

pub fn entryFileName(arena: std.mem.Allocator, level: CacheLevel, key: hash.Digest) ![]u8 {
    const hex = hash.formatPrefixedHex(key);
    return std.fmt.allocPrint(arena, "{s}{s}", .{ hash.stripPrefix(&hex), level.ext() });
}

pub fn entryPath(arena: std.mem.Allocator, level: CacheLevel, key: hash.Digest) ![]u8 {
    const fname = try entryFileName(arena, level, key);
    defer arena.free(fname);
    return std.fmt.allocPrint(arena, "{s}/{s}", .{ level.dirName(), fname });
}

pub fn get(
    arena: std.mem.Allocator,
    io: Io,
    root_path: []const u8,
    level: CacheLevel,
    key: hash.Digest,
) ?[]u8 {
    const fname = entryFileName(arena, level, key) catch return null;
    const cwd = Io.Dir.cwd();
    var root_dir = cwd.openDir(io, root_path, .{}) catch return null;
    defer root_dir.close(io);
    var cache_dir = root_dir.openDir(io, level.dirName(), .{}) catch return null;
    defer cache_dir.close(io);
    return cache_dir.readFileAlloc(io, fname, arena, .limited(level.maxReadBytes())) catch null;
}

/// Atomically writes a cache entry via a relative temp file + `Io.Dir.rename` inside
/// the workspace-root cache directory so interrupted runs never leave corrupted files.
pub fn putAtomic(
    arena: std.mem.Allocator,
    io: Io,
    root_path: []const u8,
    level: CacheLevel,
    key: hash.Digest,
    data: []const u8,
) !void {
    const cwd = Io.Dir.cwd();
    var root_dir = try cwd.openDir(io, root_path, .{});
    defer root_dir.close(io);
    try root_dir.createDirPath(io, level.dirName());
    var cache_dir = try root_dir.openDir(io, level.dirName(), .{});
    defer cache_dir.close(io);

    var rand_buf: [16]u8 = undefined;
    io.random(&rand_buf);
    const rand_hex = std.fmt.bytesToHex(rand_buf, .lower);

    const final_name = try entryFileName(arena, level, key);
    const tmp_name = try std.fmt.allocPrint(arena, "{s}.{s}.tmp", .{ final_name, &rand_hex });
    errdefer cache_dir.deleteFile(io, tmp_name) catch {};
    try cache_dir.writeFile(io, .{ .sub_path = tmp_name, .data = data });
    try cache_dir.rename(tmp_name, cache_dir, final_name, io);
}

test "L1-L3 cache keys are deterministic and distinct across levels" {
    const fh = hash.hashBytes("fn main() {}");
    const k1 = l1Key(fh, "ts-rust-0.1", "0.1.0");
    const k2 = l2Key(fh, fh, "rust-analyzer");
    const k3 = l3Key(fh, "blake3:cfg", "blake3:lock");

    try std.testing.expect(!std.mem.eql(u8, &k1, &k2));
    try std.testing.expect(!std.mem.eql(u8, &k2, &k3));

    const p3 = try entryPath(std.testing.allocator, .l3, k3);
    defer std.testing.allocator.free(p3);
    try std.testing.expect(std.mem.startsWith(u8, p3, ".codemap/cache/l3/"));
    try std.testing.expect(std.mem.endsWith(u8, p3, ".scene.json"));
}
