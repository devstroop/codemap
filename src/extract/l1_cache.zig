const std = @import("std");
const ir = @import("../ir/root.zig");
const extract = @import("types.zig");

const magic = "CML1";
const format_version: u8 = 2;
const FILE_LOCAL_IDX: u32 = std.math.maxInt(u32) - 1;

/// Encodes a single-file extracted `SemanticGraph` + `unresolved` slice into a
/// compact deterministic binary payload for `.codemap/cache/l1/<key>.bin`.
pub fn encode(
    alloc: std.mem.Allocator,
    g: *const ir.SemanticGraph,
    unresolved: []const extract.UnresolvedRef,
) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);

    try out.appendSlice(alloc, magic);
    try out.append(alloc, format_version);

    // Build local index map for declaration nodes only (skipping workspace/file containers)
    var decl_indices: std.ArrayList(u32) = .empty;
    defer decl_indices.deinit(alloc);
    var old_to_local = try alloc.alloc(u32, g.nodes.items.len);
    defer alloc.free(old_to_local);
    @memset(old_to_local, ir.NULL_IDX);

    for (g.nodes.items, 0..) |node, idx| {
        if (!node.kind.isDeclaration()) continue;
        old_to_local[idx] = @intCast(decl_indices.items.len);
        try decl_indices.append(alloc, @intCast(idx));
    }

    try writeU32(alloc, &out, @intCast(decl_indices.items.len));
    for (decl_indices.items) |ni| {
        const node = g.nodes.items[ni];
        try out.append(alloc, @backingInt(node.kind));
        try out.append(alloc, @backingInt(node.visibility));
        try writeStr(alloc, &out, g.strings.get(node.name));
        try writeStr(alloc, &out, g.strings.get(node.fqn));
        try writeStr(alloc, &out, g.strings.get(node.stereotype));
        try writeU32(alloc, &out, node.primary_span.line);
        try writeU32(alloc, &out, node.primary_span.col);
        try writeU32(alloc, &out, node.primary_span.end_line);
        try writeU32(alloc, &out, node.primary_span.end_col);
    }

    // Count & encode members belonging to declaration nodes
    var valid_members: u32 = 0;
    for (g.members.items) |m| {
        if (m.owner < old_to_local.len and old_to_local[m.owner] != ir.NULL_IDX) valid_members += 1;
    }
    try writeU32(alloc, &out, valid_members);
    for (g.members.items) |m| {
        if (m.owner >= old_to_local.len or old_to_local[m.owner] == ir.NULL_IDX) continue;
        try writeU32(alloc, &out, old_to_local[m.owner]);
        try out.append(alloc, @backingInt(m.kind));
        try out.append(alloc, @backingInt(m.visibility));
        try writeStr(alloc, &out, g.strings.get(m.name));
        try writeStr(alloc, &out, g.strings.get(m.signature));
    }

    // Count & encode intra-file resolved edges
    var valid_edges: u32 = 0;
    for (g.edges.items) |e| {
        if (e.from < old_to_local.len and e.to < old_to_local.len and
            old_to_local[e.from] != ir.NULL_IDX and old_to_local[e.to] != ir.NULL_IDX)
        {
            valid_edges += 1;
        }
    }
    try writeU32(alloc, &out, valid_edges);
    for (g.edges.items) |e| {
        if (e.from >= old_to_local.len or e.to >= old_to_local.len or
            old_to_local[e.from] == ir.NULL_IDX or old_to_local[e.to] == ir.NULL_IDX) continue;
        try writeU32(alloc, &out, old_to_local[e.from]);
        try writeU32(alloc, &out, old_to_local[e.to]);
        try out.append(alloc, @backingInt(e.kind));
        try out.append(alloc, @backingInt(e.resolution));
        try writeStr(alloc, &out, g.strings.get(e.label));
        try writeU32(alloc, &out, e.source_span.line);
        try writeU32(alloc, &out, e.source_span.col);
    }

    // Count & encode unresolved refs (supporting both declaration nodes and file-level refs)
    var valid_refs: u32 = 0;
    for (unresolved) |u| {
        if (u.from_node >= old_to_local.len) continue;
        if (old_to_local[u.from_node] != ir.NULL_IDX or g.nodes.items[u.from_node].kind == .file) valid_refs += 1;
    }
    try writeU32(alloc, &out, valid_refs);
    for (unresolved) |u| {
        if (u.from_node >= old_to_local.len) continue;
        const local_from: u32 = if (old_to_local[u.from_node] != ir.NULL_IDX)
            old_to_local[u.from_node]
        else if (g.nodes.items[u.from_node].kind == .file)
            FILE_LOCAL_IDX
        else
            continue;
        try writeU32(alloc, &out, local_from);
        try out.append(alloc, @backingInt(u.kind));
        try writeU32(alloc, &out, u.line);
        try writeU32(alloc, &out, u.col);
        try writeStr(alloc, &out, u.raw_target);
    }

    return out.toOwnedSlice(alloc);
}

/// Decodes a cached L1 payload directly into `ir_graph` under `file_node`,
/// appending any unresolved refs to `unresolved`. Returns `false` on corrupt/mismatched data.
pub fn decodeInto(
    bytes: []const u8,
    ir_graph: *ir.SemanticGraph,
    file_node: ir.NodeId,
    unresolved: *std.ArrayList(extract.UnresolvedRef),
    req_id: *u32,
    scratch: std.mem.Allocator,
) !bool {
    if (bytes.len < magic.len + 1) return false;
    if (!std.mem.eql(u8, bytes[0..magic.len], magic)) return false;
    if (bytes[magic.len] != format_version) return false;

    var cur: Cursor = .{ .buf = bytes, .pos = magic.len + 1 };

    const n_nodes = cur.readU32() orelse return false;
    // Each encoded declaration node requires at least 30 bytes (2 enum bytes + 3 string lengths + 4 u32 spans).
    const min_node_bytes: usize = 30;
    if (n_nodes > (bytes.len - cur.pos) / min_node_bytes) return false;
    const local_to_global = try scratch.alloc(ir.NodeId, n_nodes);

    for (0..n_nodes) |i| {
        const kind_b = cur.readU8() orelse return false;
        const vis_b = cur.readU8() orelse return false;
        const kind = std.enums.fromInt(ir.NodeKind, kind_b) orelse return false;
        const vis = std.enums.fromInt(ir.Visibility, vis_b) orelse return false;
        const name = cur.readStr() orelse return false;
        const fqn = cur.readStr() orelse return false;
        const stereotype = cur.readStr() orelse return false;
        const line = cur.readU32() orelse return false;
        const col = cur.readU32() orelse return false;
        const end_line = cur.readU32() orelse return false;
        const end_col = cur.readU32() orelse return false;

        local_to_global[i] = try ir_graph.upsertNode(kind, vis, file_node, name, fqn, stereotype, .{
            .file_node = file_node,
            .line = line,
            .col = col,
            .end_line = end_line,
            .end_col = end_col,
        });
    }

    const n_members = cur.readU32() orelse return false;
    for (0..n_members) |_| {
        const owner_local = cur.readU32() orelse return false;
        if (owner_local >= n_nodes) return false;
        const mkind_b = cur.readU8() orelse return false;
        const mvis_b = cur.readU8() orelse return false;
        const mkind = std.enums.fromInt(ir.MemberKind, mkind_b) orelse return false;
        const mvis = std.enums.fromInt(ir.Visibility, mvis_b) orelse return false;
        const name = cur.readStr() orelse return false;
        const sig = cur.readStr() orelse return false;
        try ir_graph.addMember(local_to_global[owner_local], mkind, mvis, name, sig);
    }

    const n_edges = cur.readU32() orelse return false;
    for (0..n_edges) |_| {
        const from_local = cur.readU32() orelse return false;
        const to_local = cur.readU32() orelse return false;
        if (from_local >= n_nodes or to_local >= n_nodes) return false;
        const ekind_b = cur.readU8() orelse return false;
        const res_b = cur.readU8() orelse return false;
        const ekind = std.enums.fromInt(ir.EdgeKind, ekind_b) orelse return false;
        const res = std.enums.fromInt(ir.ResolutionKind, res_b) orelse return false;
        const label = cur.readStr() orelse return false;
        const line = cur.readU32() orelse return false;
        const col = cur.readU32() orelse return false;
        try ir_graph.addEdge(local_to_global[from_local], local_to_global[to_local], ekind, label, res, .{
            .file_node = file_node,
            .line = line,
            .col = col,
        });
    }

    const n_refs = cur.readU32() orelse return false;
    for (0..n_refs) |_| {
        const from_local = cur.readU32() orelse return false;
        const from_global: ir.NodeId = if (from_local == FILE_LOCAL_IDX)
            file_node
        else if (from_local < n_nodes)
            local_to_global[from_local]
        else
            return false;
        const ekind_b = cur.readU8() orelse return false;
        const ekind = std.enums.fromInt(ir.EdgeKind, ekind_b) orelse return false;
        const line = cur.readU32() orelse return false;
        const col = cur.readU32() orelse return false;
        const raw_target = cur.readStr() orelse return false;
        try unresolved.append(ir_graph.arena, .{
            .req_id = req_id.*,
            .file_node = file_node,
            .line = line,
            .col = col,
            .from_node = from_global,
            .kind = ekind,
            .raw_target = try ir_graph.arena.dupe(u8, raw_target),
        });
        req_id.* += 1;
    }

    return cur.pos == bytes.len;
}

const Cursor = struct {
    buf: []const u8,
    pos: usize,

    fn readU8(self: *Cursor) ?u8 {
        if (self.pos >= self.buf.len) return null;
        const v = self.buf[self.pos];
        self.pos += 1;
        return v;
    }

    fn readU32(self: *Cursor) ?u32 {
        if (self.pos + 4 > self.buf.len) return null;
        const v = std.mem.readInt(u32, self.buf[self.pos..][0..4], .little);
        self.pos += 4;
        return v;
    }

    fn readStr(self: *Cursor) ?[]const u8 {
        const len = self.readU32() orelse return null;
        if (self.pos + len > self.buf.len) return null;
        const s = self.buf[self.pos .. self.pos + len];
        self.pos += len;
        return s;
    }
};

fn writeU32(alloc: std.mem.Allocator, out: *std.ArrayList(u8), v: u32) !void {
    var buf: [4]u8 = undefined;
    std.mem.writeInt(u32, &buf, v, .little);
    try out.appendSlice(alloc, &buf);
}

fn writeStr(alloc: std.mem.Allocator, out: *std.ArrayList(u8), s: []const u8) !void {
    try writeU32(alloc, out, @intCast(s.len));
    try out.appendSlice(alloc, s);
}

test "L1 cache codec round-trips declarations, members, edges, and unresolved refs" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var g1 = ir.SemanticGraph.init(arena);
    const f1 = try g1.addContainer(.file, ir.NULL_IDX, "a.zig", "src/a.zig", @splat(1));
    const n1 = try g1.upsertNode(.@"struct", .public, f1, "Alpha", "src/a.Alpha", "struct", .{ .file_node = f1, .line = 1, .col = 1, .end_line = 5, .end_col = 2 });
    try g1.addMember(n1, .field, .public, "count", "count: u32");
    const refs = [_]extract.UnresolvedRef{
        .{
            .req_id = 0,
            .file_node = f1,
            .line = 2,
            .col = 5,
            .from_node = n1,
            .kind = .composes,
            .raw_target = "src/b.zig::Beta",
        },
        .{
            .req_id = 1,
            .file_node = f1,
            .line = 1,
            .col = 1,
            .from_node = f1,
            .kind = .depends_on,
            .raw_target = "file::src/b.zig",
        },
    };

    const payload = try encode(arena, &g1, &refs);

    var g2 = ir.SemanticGraph.init(arena);
    const f2 = try g2.addContainer(.file, ir.NULL_IDX, "a.zig", "src/a.zig", @splat(1));
    var out_refs: std.ArrayList(extract.UnresolvedRef) = .empty;
    var req_id: u32 = 0;
    const ok = try decodeInto(payload, &g2, f2, &out_refs, &req_id, arena);
    try std.testing.expect(ok);
    try std.testing.expectEqual(@as(usize, 1), g2.declarationCount());
    try std.testing.expectEqual(@as(usize, 1), g2.members.items.len);
    try std.testing.expectEqual(@as(usize, 2), out_refs.items.len);
    try std.testing.expectEqualStrings("src/b.zig::Beta", out_refs.items[0].raw_target);
    try std.testing.expectEqual(f2, out_refs.items[1].from_node);
    try std.testing.expectEqualStrings("file::src/b.zig", out_refs.items[1].raw_target);
}

test "L1 cache decoder rejects absurd n_nodes without allocating" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const corrupt = [_]u8{ 'C', 'M', 'L', '1', format_version, 0xFF, 0xFF, 0xFF, 0xFF };
    var g = ir.SemanticGraph.init(arena);
    const f = try g.addContainer(.file, ir.NULL_IDX, "a.zig", "src/a.zig", @splat(1));
    var out_refs: std.ArrayList(extract.UnresolvedRef) = .empty;
    var req_id: u32 = 0;
    const ok = try decodeInto(&corrupt, &g, f, &out_refs, &req_id, arena);
    try std.testing.expect(!ok);
}
