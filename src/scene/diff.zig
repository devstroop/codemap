const std = @import("std");
const Io = std.Io;
const scene = @import("root.zig");
const json_util = @import("../sys/json.zig");

pub const DiffStatus = enum {
    in_sync,
    missing_artifact,
    hash_mismatch,
};

pub const NodeDelta = struct {
    id: []const u8,
    title: []const u8,
    path: []const u8,
    line: u32,
};

pub const NodeModDelta = struct {
    id: []const u8,
    title: []const u8,
    path: []const u8,
    line: u32,
    detail: []const u8,
};

pub const EdgeDelta = struct {
    id: []const u8,
    from: []const u8,
    to: []const u8,
    kind: []const u8,
    label: []const u8,
};

pub const SourceDelta = struct {
    path: []const u8,
    change: []const u8, // "added" | "removed" | "modified"
    old_hash: ?[]const u8 = null,
    new_hash: ?[]const u8 = null,
};

pub const SceneDiff = struct {
    view_name: []const u8,
    status: DiffStatus,
    expected_hash: []const u8,
    committed_hash: ?[]const u8 = null,
    nodes_added: []const NodeDelta = &.{},
    nodes_removed: []const NodeDelta = &.{},
    nodes_modified: []const NodeModDelta = &.{},
    edges_added: []const EdgeDelta = &.{},
    edges_removed: []const EdgeDelta = &.{},
    sources_changed: []const SourceDelta = &.{},

    pub fn hasDrift(self: SceneDiff) bool {
        return self.status != .in_sync;
    }

    pub fn writeHuman(self: SceneDiff, writer: *std.Io.Writer) !void {
        if (self.status == .in_sync) {
            try writer.print("IN SYNC [{s}]: {s}\n", .{ self.view_name, self.expected_hash });
            return;
        }
        if (self.status == .missing_artifact) {
            try writer.print("DRIFT [{s}]: missing_artifact (expected {s})\n", .{ self.view_name, self.expected_hash });
            return;
        }
        try writer.print("DRIFT [{s}]: hash_mismatch\n", .{self.view_name});
        try writer.print("  committed: {s}\n", .{self.committed_hash orelse "<none>"});
        try writer.print("  expected:  {s}\n", .{self.expected_hash});

        for (self.sources_changed) |s| {
            const prefix: []const u8 = if (std.mem.eql(u8, s.change, "added")) "+" else if (std.mem.eql(u8, s.change, "removed")) "-" else "~";
            try writer.print("  {s} source {s} ({s})\n", .{ prefix, s.path, s.change });
        }
        for (self.nodes_added) |n| {
            try writer.print("  + node {s} ({s} @ {s}:{d})\n", .{ n.title, n.id, n.path, n.line });
        }
        for (self.nodes_removed) |n| {
            try writer.print("  - node {s} ({s} @ {s}:{d})\n", .{ n.title, n.id, n.path, n.line });
        }
        for (self.nodes_modified) |n| {
            try writer.print("  ~ node {s} ({s} @ {s}:{d}): {s}\n", .{ n.title, n.id, n.path, n.line, n.detail });
        }
        for (self.edges_added) |e| {
            try writer.print("  + edge {s} --[{s}:{s}]--> {s}\n", .{ e.from, e.kind, e.label, e.to });
        }
        for (self.edges_removed) |e| {
            try writer.print("  - edge {s} --[{s}:{s}]--> {s}\n", .{ e.from, e.kind, e.label, e.to });
        }
    }

    pub fn writeJson(self: SceneDiff, writer: *std.Io.Writer) !void {
        try writer.writeAll("{");
        try writer.writeAll("\"committed_hash\": ");
        if (self.committed_hash) |ch| {
            try json_util.writeEscapedString(writer, ch);
        } else {
            try writer.writeAll("null");
        }
        try writer.writeAll(", \"edges_added\": [");
        for (self.edges_added, 0..) |e, i| {
            if (i > 0) try writer.writeAll(", ");
            try writeEdgeDeltaJson(writer, e);
        }
        try writer.writeAll("], \"edges_removed\": [");
        for (self.edges_removed, 0..) |e, i| {
            if (i > 0) try writer.writeAll(", ");
            try writeEdgeDeltaJson(writer, e);
        }
        try writer.writeAll("], \"expected_hash\": ");
        try json_util.writeEscapedString(writer, self.expected_hash);
        try writer.writeAll(", \"nodes_added\": [");
        for (self.nodes_added, 0..) |n, i| {
            if (i > 0) try writer.writeAll(", ");
            try writeNodeDeltaJson(writer, n);
        }
        try writer.writeAll("], \"nodes_modified\": [");
        for (self.nodes_modified, 0..) |n, i| {
            if (i > 0) try writer.writeAll(", ");
            try writer.writeAll("{\"detail\": ");
            try json_util.writeEscapedString(writer, n.detail);
            try writer.writeAll(", \"id\": ");
            try json_util.writeEscapedString(writer, n.id);
            try writer.print(", \"line\": {d}, \"path\": ", .{n.line});
            try json_util.writeEscapedString(writer, n.path);
            try writer.writeAll(", \"title\": ");
            try json_util.writeEscapedString(writer, n.title);
            try writer.writeByte('}');
        }
        try writer.writeAll("], \"nodes_removed\": [");
        for (self.nodes_removed, 0..) |n, i| {
            if (i > 0) try writer.writeAll(", ");
            try writeNodeDeltaJson(writer, n);
        }
        try writer.writeAll("], \"sources_changed\": [");
        for (self.sources_changed, 0..) |s, i| {
            if (i > 0) try writer.writeAll(", ");
            try writer.writeAll("{\"change\": ");
            try json_util.writeEscapedString(writer, s.change);
            try writer.writeAll(", \"new_hash\": ");
            if (s.new_hash) |nh| try json_util.writeEscapedString(writer, nh) else try writer.writeAll("null");
            try writer.writeAll(", \"old_hash\": ");
            if (s.old_hash) |oh| try json_util.writeEscapedString(writer, oh) else try writer.writeAll("null");
            try writer.writeAll(", \"path\": ");
            try json_util.writeEscapedString(writer, s.path);
            try writer.writeByte('}');
        }
        try writer.writeAll("], \"status\": ");
        try json_util.writeEscapedString(writer, @tagName(self.status));
        try writer.writeAll(", \"view_name\": ");
        try json_util.writeEscapedString(writer, self.view_name);
        try writer.writeByte('}');
    }
};

fn writeNodeDeltaJson(writer: *std.Io.Writer, n: NodeDelta) !void {
    try writer.writeAll("{\"id\": ");
    try json_util.writeEscapedString(writer, n.id);
    try writer.print(", \"line\": {d}, \"path\": ", .{n.line});
    try json_util.writeEscapedString(writer, n.path);
    try writer.writeAll(", \"title\": ");
    try json_util.writeEscapedString(writer, n.title);
    try writer.writeByte('}');
}

fn writeEdgeDeltaJson(writer: *std.Io.Writer, e: EdgeDelta) !void {
    try writer.writeAll("{\"from\": ");
    try json_util.writeEscapedString(writer, e.from);
    try writer.writeAll(", \"id\": ");
    try json_util.writeEscapedString(writer, e.id);
    try writer.writeAll(", \"kind\": ");
    try json_util.writeEscapedString(writer, e.kind);
    try writer.writeAll(", \"label\": ");
    try json_util.writeEscapedString(writer, e.label);
    try writer.writeAll(", \"to\": ");
    try json_util.writeEscapedString(writer, e.to);
    try writer.writeByte('}');
}

/// Computes a semantic diff between `<output_dir>/<view_name>.scene.json` on disk
/// and a freshly projected `SceneIR`.
pub fn diffAgainstDisk(
    arena: std.mem.Allocator,
    io: Io,
    output_dir: []const u8,
    fresh: *const scene.SceneIR,
) !SceneDiff {
    const cwd = Io.Dir.cwd();
    const scene_path = try std.fmt.allocPrint(arena, "{s}/{s}.scene.json", .{ output_dir, fresh.view_name });
    const committed = cwd.readFileAlloc(io, scene_path, arena, .limited(8 * 1024 * 1024)) catch {
        return .{
            .view_name = fresh.view_name,
            .status = .missing_artifact,
            .expected_hash = try arena.dupe(u8, &fresh.content_hash),
            .committed_hash = null,
        };
    };
    return diffBytes(arena, committed, fresh);
}

/// Computes a semantic diff between raw committed `.scene.json` bytes and a freshly projected `SceneIR`.
pub fn diffBytes(
    arena: std.mem.Allocator,
    committed_bytes: []const u8,
    fresh: *const scene.SceneIR,
) !SceneDiff {
    var fresh_buf: std.Io.Writer.Allocating = .init(arena);
    try fresh.serializeCanonical(&fresh_buf.writer);
    const expected_hash = try arena.dupe(u8, &fresh.content_hash);

    if (std.mem.eql(u8, committed_bytes, fresh_buf.written())) {
        return .{
            .view_name = fresh.view_name,
            .status = .in_sync,
            .expected_hash = expected_hash,
            .committed_hash = expected_hash,
        };
    }

    const parsed = std.json.parseFromSlice(std.json.Value, arena, committed_bytes, .{}) catch {
        return .{
            .view_name = fresh.view_name,
            .status = .hash_mismatch,
            .expected_hash = expected_hash,
            .committed_hash = "<invalid json>",
        };
    };
    const root_obj = switch (parsed.value) {
        .object => |o| o,
        else => return .{
            .view_name = fresh.view_name,
            .status = .hash_mismatch,
            .expected_hash = expected_hash,
            .committed_hash = "<invalid json>",
        },
    };

    const committed_hash: ?[]const u8 = if (root_obj.get("content_hash")) |v| switch (v) {
        .string => |s| s,
        else => null,
    } else null;

    // 1. Diff sources
    var old_sources: std.StringHashMapUnmanaged([]const u8) = .{};
    if (root_obj.get("sources")) |sv| {
        if (sv == .object) {
            var it = sv.object.iterator();
            while (it.next()) |entry| {
                if (entry.value_ptr.* == .string) {
                    try old_sources.put(arena, entry.key_ptr.*, entry.value_ptr.string);
                }
            }
        }
    }
    var new_sources: std.StringHashMapUnmanaged([]const u8) = .{};
    for (fresh.sources) |s| {
        try new_sources.put(arena, s.path, try arena.dupe(u8, &s.content_hash));
    }

    var sources_changed: std.ArrayList(SourceDelta) = .empty;
    for (fresh.sources) |s| {
        const nh = new_sources.get(s.path).?;
        if (old_sources.get(s.path)) |oh| {
            if (!std.mem.eql(u8, oh, nh)) {
                try sources_changed.append(arena, .{ .path = s.path, .change = "modified", .old_hash = oh, .new_hash = nh });
            }
        } else {
            try sources_changed.append(arena, .{ .path = s.path, .change = "added", .old_hash = null, .new_hash = nh });
        }
    }
    {
        var it = old_sources.iterator();
        while (it.next()) |entry| {
            if (!new_sources.contains(entry.key_ptr.*)) {
                try sources_changed.append(arena, .{ .path = entry.key_ptr.*, .change = "removed", .old_hash = entry.value_ptr.*, .new_hash = null });
            }
        }
    }
    std.mem.sort(SourceDelta, sources_changed.items, {}, struct {
        fn lt(_: void, a: SourceDelta, b: SourceDelta) bool {
            return std.mem.order(u8, a.path, b.path) == .lt;
        }
    }.lt);

    // 2. Diff nodes
    const OldNode = struct {
        id: []const u8,
        title: []const u8,
        cluster_id: ?[]const u8,
        path: []const u8,
        line: u32,
        stereotypes_sig: []const u8,
        comp_items: usize,
        comp_sig: []const u8,
    };
    var old_nodes: std.StringHashMapUnmanaged(OldNode) = .{};
    if (root_obj.get("nodes")) |nv| {
        if (nv == .array) {
            for (nv.array.items) |item| {
                if (item != .object) continue;
                const obj = item.object;
                const id = getStr(obj, "id") orelse continue;
                const title = getStr(obj, "title") orelse "";
                const cluster_id = getStr(obj, "cluster_id");
                var path: []const u8 = "";
                var line: u32 = 0;
                if (obj.get("source_ref")) |sr| {
                    if (sr == .object) {
                        path = getStr(sr.object, "path") orelse "";
                        line = getU32(sr.object, "line") orelse 0;
                    }
                }
                var stereo_buf: std.ArrayList(u8) = .empty;
                if (obj.get("stereotypes")) |sv| {
                    if (sv == .array) {
                        for (sv.array.items, 0..) |st, si| {
                            if (si > 0) try stereo_buf.append(arena, '\x1f');
                            if (st == .string) try stereo_buf.appendSlice(arena, st.string);
                        }
                    }
                }
                var comp_items: usize = 0;
                var comp_buf: std.ArrayList(u8) = .empty;
                if (obj.get("compartments")) |cv| {
                    if (cv == .array) {
                        for (cv.array.items, 0..) |comp, ci| {
                            if (ci > 0) try comp_buf.append(arena, '\x1e');
                            if (comp == .object) {
                                const ckind = getStr(comp.object, "kind") orelse "";
                                try comp_buf.appendSlice(arena, ckind);
                                try comp_buf.append(arena, ':');
                                if (comp.object.get("items")) |iv| {
                                    if (iv == .array) {
                                        comp_items += iv.array.items.len;
                                        for (iv.array.items, 0..) |it_val, ii| {
                                            if (ii > 0) try comp_buf.append(arena, '\x1f');
                                            if (it_val == .string) try comp_buf.appendSlice(arena, it_val.string);
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                try old_nodes.put(arena, id, .{
                    .id = id,
                    .title = title,
                    .cluster_id = cluster_id,
                    .path = path,
                    .line = line,
                    .stereotypes_sig = try stereo_buf.toOwnedSlice(arena),
                    .comp_items = comp_items,
                    .comp_sig = try comp_buf.toOwnedSlice(arena),
                });
            }
        }
    }

    var new_node_ids: std.StringHashMapUnmanaged(void) = .{};
    var nodes_added: std.ArrayList(NodeDelta) = .empty;
    var nodes_removed: std.ArrayList(NodeDelta) = .empty;
    var nodes_modified: std.ArrayList(NodeModDelta) = .empty;

    for (fresh.nodes) |n| {
        try new_node_ids.put(arena, n.id, {});
        var new_comp_items: usize = 0;
        var new_comp_buf: std.ArrayList(u8) = .empty;
        for (n.compartments, 0..) |c, ci| {
            if (ci > 0) try new_comp_buf.append(arena, '\x1e');
            try new_comp_buf.appendSlice(arena, c.kind.toStr());
            try new_comp_buf.append(arena, ':');
            new_comp_items += c.items.len;
            for (c.items, 0..) |item, ii| {
                if (ii > 0) try new_comp_buf.append(arena, '\x1f');
                try new_comp_buf.appendSlice(arena, item);
            }
        }
        var new_stereo_buf: std.ArrayList(u8) = .empty;
        for (n.stereotypes, 0..) |st, si| {
            if (si > 0) try new_stereo_buf.append(arena, '\x1f');
            try new_stereo_buf.appendSlice(arena, st);
        }

        if (old_nodes.get(n.id)) |old| {
            const cluster_changed = !optStrEql(old.cluster_id, n.cluster_id);
            if (!std.mem.eql(u8, old.title, n.title)) {
                try nodes_modified.append(arena, .{ .id = n.id, .title = n.title, .path = n.source_ref.path, .line = n.source_ref.line, .detail = "title changed" });
            } else if (cluster_changed) {
                try nodes_modified.append(arena, .{ .id = n.id, .title = n.title, .path = n.source_ref.path, .line = n.source_ref.line, .detail = "cluster changed" });
            } else if (!std.mem.eql(u8, old.stereotypes_sig, new_stereo_buf.items)) {
                try nodes_modified.append(arena, .{ .id = n.id, .title = n.title, .path = n.source_ref.path, .line = n.source_ref.line, .detail = "stereotypes changed" });
            } else if (!std.mem.eql(u8, old.path, n.source_ref.path) or old.line != n.source_ref.line) {
                try nodes_modified.append(arena, .{ .id = n.id, .title = n.title, .path = n.source_ref.path, .line = n.source_ref.line, .detail = "source_ref moved" });
            } else if (old.comp_items != new_comp_items) {
                const detail = try std.fmt.allocPrint(arena, "members {d} -> {d}", .{ old.comp_items, new_comp_items });
                try nodes_modified.append(arena, .{ .id = n.id, .title = n.title, .path = n.source_ref.path, .line = n.source_ref.line, .detail = detail });
            } else if (!std.mem.eql(u8, old.comp_sig, new_comp_buf.items)) {
                try nodes_modified.append(arena, .{ .id = n.id, .title = n.title, .path = n.source_ref.path, .line = n.source_ref.line, .detail = "compartments changed" });
            }
        } else {
            try nodes_added.append(arena, .{ .id = n.id, .title = n.title, .path = n.source_ref.path, .line = n.source_ref.line });
        }
    }
    {
        var it = old_nodes.iterator();
        while (it.next()) |entry| {
            if (!new_node_ids.contains(entry.key_ptr.*)) {
                const old = entry.value_ptr.*;
                try nodes_removed.append(arena, .{ .id = old.id, .title = old.title, .path = old.path, .line = old.line });
            }
        }
    }
    const sortNodeDelta = struct {
        fn lt(_: void, a: NodeDelta, b: NodeDelta) bool {
            return std.mem.order(u8, a.id, b.id) == .lt;
        }
    }.lt;
    std.mem.sort(NodeDelta, nodes_added.items, {}, sortNodeDelta);
    std.mem.sort(NodeDelta, nodes_removed.items, {}, sortNodeDelta);
    std.mem.sort(NodeModDelta, nodes_modified.items, {}, struct {
        fn lt(_: void, a: NodeModDelta, b: NodeModDelta) bool {
            return std.mem.order(u8, a.id, b.id) == .lt;
        }
    }.lt);

    // 3. Diff edges (comparing all semantic edge fields)
    const OldEdge = struct {
        delta: EdgeDelta,
        multiplicity: []const u8,
        resolution: []const u8,
        seq: ?u32,
    };
    var old_edges: std.StringHashMapUnmanaged(OldEdge) = .{};
    if (root_obj.get("edges")) |ev| {
        if (ev == .array) {
            for (ev.array.items) |item| {
                if (item != .object) continue;
                const obj = item.object;
                const id = getStr(obj, "id") orelse continue;
                try old_edges.put(arena, id, .{
                    .delta = .{
                        .id = id,
                        .from = getStr(obj, "from") orelse "",
                        .to = getStr(obj, "to") orelse "",
                        .kind = getStr(obj, "kind") orelse "",
                        .label = getStr(obj, "label") orelse "",
                    },
                    .multiplicity = getStr(obj, "multiplicity") orelse "",
                    .resolution = getStr(obj, "resolution") orelse "",
                    .seq = getU32(obj, "seq"),
                });
            }
        }
    }

    var new_edge_ids: std.StringHashMapUnmanaged(void) = .{};
    var edges_added: std.ArrayList(EdgeDelta) = .empty;
    var edges_removed: std.ArrayList(EdgeDelta) = .empty;

    for (fresh.edges) |e| {
        try new_edge_ids.put(arena, e.id, {});
        const new_delta: EdgeDelta = .{ .id = e.id, .from = e.from, .to = e.to, .kind = e.kind, .label = e.label };
        if (old_edges.get(e.id)) |old| {
            const changed = !std.mem.eql(u8, old.delta.from, e.from) or
                !std.mem.eql(u8, old.delta.to, e.to) or
                !std.mem.eql(u8, old.delta.kind, e.kind) or
                !std.mem.eql(u8, old.delta.label, e.label) or
                !std.mem.eql(u8, old.multiplicity, e.multiplicity) or
                !std.mem.eql(u8, old.resolution, e.resolution) or
                old.seq != e.seq;
            if (changed) {
                try edges_removed.append(arena, old.delta);
                try edges_added.append(arena, new_delta);
            }
        } else {
            try edges_added.append(arena, new_delta);
        }
    }
    {
        var it = old_edges.iterator();
        while (it.next()) |entry| {
            if (!new_edge_ids.contains(entry.key_ptr.*)) {
                try edges_removed.append(arena, entry.value_ptr.delta);
            }
        }
    }
    const sortEdgeDelta = struct {
        fn lt(_: void, a: EdgeDelta, b: EdgeDelta) bool {
            return std.mem.order(u8, a.id, b.id) == .lt;
        }
    }.lt;
    std.mem.sort(EdgeDelta, edges_added.items, {}, sortEdgeDelta);
    std.mem.sort(EdgeDelta, edges_removed.items, {}, sortEdgeDelta);

    return .{
        .view_name = fresh.view_name,
        .status = .hash_mismatch,
        .expected_hash = expected_hash,
        .committed_hash = committed_hash,
        .nodes_added = try nodes_added.toOwnedSlice(arena),
        .nodes_removed = try nodes_removed.toOwnedSlice(arena),
        .nodes_modified = try nodes_modified.toOwnedSlice(arena),
        .edges_added = try edges_added.toOwnedSlice(arena),
        .edges_removed = try edges_removed.toOwnedSlice(arena),
        .sources_changed = try sources_changed.toOwnedSlice(arena),
    };
}

fn optStrEql(a: ?[]const u8, b: ?[]const u8) bool {
    if (a == null and b == null) return true;
    if (a == null or b == null) return false;
    return std.mem.eql(u8, a.?, b.?);
}

fn getStr(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const v = obj.get(key) orelse return null;
    return switch (v) {
        .string => |s| s,
        else => null,
    };
}

fn getU32(obj: std.json.ObjectMap, key: []const u8) ?u32 {
    const v = obj.get(key) orelse return null;
    return switch (v) {
        .integer => |n| if (n >= 0) @intCast(n) else null,
        else => null,
    };
}

test "diffBytes detects added node, removed edge, and modified source with valid JSON" {
    const hash = @import("../sys/hash.zig");
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var old_sources = [_]scene.SourceEntry{.{ .path = "src/a.zig", .content_hash = hash.formatPrefixedHex(hash.hashBytes("v1")) }};
    var old_nodes = [_]scene.Node{.{
        .id = "ent:a",
        .title = "Alpha",
        .stereotypes = &.{"struct"},
        .source_ref = .{ .path = "src/a.zig", .line = 1 },
        .compartments = &.{},
    }};
    var old_edges = [_]scene.Edge{.{ .id = "edge:1", .from = "ent:a", .to = "ent:b", .kind = "composes", .label = "Beta" }};
    var old_scene: scene.SceneIR = .{
        .view_name = "arch",
        .mode = .clustered,
        .direction = .TB,
        .config_hash = hash.formatPrefixedHex(hash.hashBytes("cfg")),
        .sources = &old_sources,
        .clusters = &.{},
        .nodes = &old_nodes,
        .edges = &old_edges,
    };
    try old_scene.finalize(arena);

    var old_json: std.Io.Writer.Allocating = .init(arena);
    try old_scene.serializeCanonical(&old_json.writer);

    var new_sources = [_]scene.SourceEntry{.{ .path = "src/a.zig", .content_hash = hash.formatPrefixedHex(hash.hashBytes("v2")) }};
    var new_nodes = [_]scene.Node{
        .{ .id = "ent:a", .title = "Alpha", .stereotypes = &.{"struct"}, .source_ref = .{ .path = "src/a.zig", .line = 1 }, .compartments = &.{} },
        .{ .id = "ent:c", .title = "Gamma", .stereotypes = &.{"struct"}, .source_ref = .{ .path = "src/a.zig", .line = 10 }, .compartments = &.{} },
    };
    var new_scene: scene.SceneIR = .{
        .view_name = "arch",
        .mode = .clustered,
        .direction = .TB,
        .config_hash = hash.formatPrefixedHex(hash.hashBytes("cfg")),
        .sources = &new_sources,
        .clusters = &.{},
        .nodes = &new_nodes,
        .edges = &.{},
    };
    try new_scene.finalize(arena);

    const d = try diffBytes(arena, old_json.written(), &new_scene);
    try std.testing.expectEqual(DiffStatus.hash_mismatch, d.status);
    try std.testing.expectEqual(@as(usize, 1), d.nodes_added.len);
    try std.testing.expectEqualStrings("Gamma", d.nodes_added[0].title);
    try std.testing.expectEqual(@as(usize, 1), d.edges_removed.len);
    try std.testing.expectEqual(@as(usize, 1), d.sources_changed.len);
    try std.testing.expectEqualStrings("modified", d.sources_changed[0].change);

    var jw: std.Io.Writer.Allocating = .init(arena);
    try d.writeJson(&jw.writer);
    const reparsed = try std.json.parseFromSlice(std.json.Value, arena, jw.written(), .{});
    try std.testing.expect(reparsed.value == .object);
}

test "diffBytes detects compartment content, cluster, stereotype, and edge metadata changes" {
    const hash = @import("../sys/hash.zig");
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const old_comp = [_]scene.Compartment{.{ .kind = .fields, .items = &.{"id: u32"} }};
    var old_nodes = [_]scene.Node{.{
        .id = "ent:a",
        .cluster_id = "cluster:src",
        .title = "Alpha",
        .stereotypes = &.{"struct"},
        .source_ref = .{ .path = "src/a.zig", .line = 1 },
        .compartments = &old_comp,
    }};
    var old_edges = [_]scene.Edge{.{
        .id = "edge:1",
        .from = "ent:a",
        .to = "ent:b",
        .kind = "composes",
        .label = "Beta",
        .multiplicity = "1",
        .resolution = "syntactic_heuristic",
    }};
    var old_scene: scene.SceneIR = .{
        .view_name = "arch",
        .mode = .clustered,
        .direction = .TB,
        .config_hash = hash.formatPrefixedHex(hash.hashBytes("cfg")),
        .sources = &.{},
        .clusters = &.{},
        .nodes = &old_nodes,
        .edges = &old_edges,
    };
    try old_scene.finalize(arena);

    var old_json: std.Io.Writer.Allocating = .init(arena);
    try old_scene.serializeCanonical(&old_json.writer);

    // Same member count (1), renamed field; edge same id, updated multiplicity/resolution.
    const new_comp = [_]scene.Compartment{.{ .kind = .fields, .items = &.{"uuid: u64"} }};
    var new_nodes = [_]scene.Node{.{
        .id = "ent:a",
        .cluster_id = "cluster:src",
        .title = "Alpha",
        .stereotypes = &.{"struct"},
        .source_ref = .{ .path = "src/a.zig", .line = 1 },
        .compartments = &new_comp,
    }};
    var new_edges = [_]scene.Edge{.{
        .id = "edge:1",
        .from = "ent:a",
        .to = "ent:b",
        .kind = "composes",
        .label = "Beta",
        .multiplicity = "1..*",
        .resolution = "lsp_exact",
    }};
    var new_scene: scene.SceneIR = .{
        .view_name = "arch",
        .mode = .clustered,
        .direction = .TB,
        .config_hash = hash.formatPrefixedHex(hash.hashBytes("cfg")),
        .sources = &.{},
        .clusters = &.{},
        .nodes = &new_nodes,
        .edges = &new_edges,
    };
    try new_scene.finalize(arena);

    const d = try diffBytes(arena, old_json.written(), &new_scene);
    try std.testing.expectEqual(DiffStatus.hash_mismatch, d.status);
    try std.testing.expectEqual(@as(usize, 1), d.nodes_modified.len);
    try std.testing.expectEqualStrings("compartments changed", d.nodes_modified[0].detail);
    try std.testing.expectEqual(@as(usize, 1), d.edges_added.len);
    try std.testing.expectEqual(@as(usize, 1), d.edges_removed.len);
}
