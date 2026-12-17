const std = @import("std");
const Blake3 = std.crypto.hash.Blake3;

pub const Digest = [32]u8;
pub const PrefixedHex = [7 + 64]u8; // "blake3:" + 64 lowercase hex chars

pub fn hashBytes(data: []const u8) Digest {
    var out: Digest = undefined;
    Blake3.hash(data, &out, .{});
    return out;
}

pub fn hashTagged(tag: []const u8, parts: []const []const u8) Digest {
    var hasher = Blake3.init(.{});
    hasher.update(tag);
    hasher.update(&[_]u8{0});
    for (parts) |part| {
        hasher.update(part);
        hasher.update(&[_]u8{0});
    }
    var out: Digest = undefined;
    hasher.final(&out);
    return out;
}

pub fn formatPrefixedHex(digest: Digest) PrefixedHex {
    var buf: PrefixedHex = undefined;
    @memcpy(buf[0..7], "blake3:");
    const hex_chars = "0123456789abcdef";
    for (digest, 0..) |byte, i| {
        buf[7 + i * 2] = hex_chars[byte >> 4];
        buf[7 + i * 2 + 1] = hex_chars[byte & 0x0f];
    }
    return buf;
}

pub fn stripPrefix(prefixed: []const u8) []const u8 {
    if (std.mem.indexOfScalar(u8, prefixed, ':')) |idx| {
        return prefixed[idx + 1 ..];
    }
    return prefixed;
}

pub fn parsePrefixedHex(prefixed: []const u8) !Digest {
    if (!std.mem.startsWith(u8, prefixed, "blake3:")) return error.InvalidHashPrefix;
    const hex = prefixed["blake3:".len..];
    if (hex.len != 64) return error.InvalidDigestLength;
    var out: Digest = undefined;
    for (&out, 0..) |*byte, i| {
        const hi = try hexNibble(hex[i * 2]);
        const lo = try hexNibble(hex[i * 2 + 1]);
        byte.* = (hi << 4) | lo;
    }
    return out;
}

fn hexNibble(c: u8) !u8 {
    return switch (c) {
        '0'...'9' => c - '0',
        'a'...'f' => c - 'a' + 10,
        'A'...'F' => c - 'A' + 10,
        else => error.InvalidHexCharacter,
    };
}

test "blake3 deterministic tagged hash and hex format" {
    const d1 = hashTagged("ent", &.{ "core::Graph", "struct" });
    const d2 = hashTagged("ent", &.{ "core::Graph", "struct" });
    const d3 = hashTagged("ent", &.{ "core::Graph", "enum" });

    try std.testing.expectEqualSlices(u8, &d1, &d2);
    try std.testing.expect(!std.mem.eql(u8, &d1, &d3));

    const hex = formatPrefixedHex(d1);
    try std.testing.expect(std.mem.startsWith(u8, &hex, "blake3:"));
    try std.testing.expectEqual(@as(usize, 71), hex.len);

    const parsed = try parsePrefixedHex(&hex);
    try std.testing.expectEqualSlices(u8, &d1, &parsed);

    try std.testing.expectError(error.InvalidHashPrefix, parsePrefixedHex(stripPrefix(&hex)));
    try std.testing.expectError(error.InvalidHashPrefix, parsePrefixedHex("sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"));
}
