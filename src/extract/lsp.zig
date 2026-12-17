const std = @import("std");
const ir = @import("../ir/root.zig");

pub const PatchStatus = enum {
    resolved,
    not_found,
    timeout,
    server_missing,
};

pub const LspPatch = struct {
    req_id: u32,
    status: PatchStatus,
    target_uri: ?[]const u8 = null,
    target_line: u32 = 0, // 1-indexed line extracted from LSP Location/LocationLink
    target_col: u32 = 0, // 1-indexed column extracted from LSP Location/LocationLink
    target_node: ?ir.NodeId = null,
    resolved_kind: ir.EdgeKind = .depends_on,
};

/// Encodes a JSON-RPC 2.0 payload with an LSP `Content-Length` header.
pub fn encodeJsonRpcFrame(writer: *std.Io.Writer, payload: []const u8) !void {
    try writer.print("Content-Length: {d}\r\n\r\n{s}", .{ payload.len, payload });
}

pub const DecodedFrame = struct {
    payload: []const u8,
    consumed: usize,
};

/// Parses an LSP `Content-Length` framed message and returns both the JSON payload slice
/// and the total number of bytes consumed (headers + `\r\n\r\n` + payload).
pub fn decodeNextJsonRpcFrame(raw: []const u8) !DecodedFrame {
    const header_end = std.mem.indexOf(u8, raw, "\r\n\r\n") orelse return error.IncompleteFrame;
    const headers = raw[0..header_end];
    const prefix = "Content-Length:";
    const cl_idx = std.mem.indexOf(u8, headers, prefix) orelse return error.MissingContentLength;
    const line_end = std.mem.indexOfScalarPos(u8, headers, cl_idx, '\r') orelse headers.len;
    const len_str = std.mem.trim(u8, headers[cl_idx + prefix.len .. line_end], " \t");
    const content_len = try std.fmt.parseInt(usize, len_str, 10);

    const body_start = header_end + 4;
    if (raw.len < body_start + content_len) return error.IncompleteFrame;
    return .{
        .payload = raw[body_start .. body_start + content_len],
        .consumed = body_start + content_len,
    };
}

/// Parses an LSP `Content-Length` framed message and returns the JSON payload slice.
pub fn decodeJsonRpcFrame(raw: []const u8) ![]const u8 {
    return (try decodeNextJsonRpcFrame(raw)).payload;
}

test "LSP JSON-RPC frame encode and decode roundtrip" {
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();

    const body = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"textDocument/definition\"}";
    try encodeJsonRpcFrame(&aw.writer, body);

    const decoded = try decodeJsonRpcFrame(aw.written());
    try std.testing.expectEqualStrings(body, decoded);
}
