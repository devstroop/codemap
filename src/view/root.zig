const std = @import("std");
const config = @import("../config/root.zig");
const workspace = @import("../workspace/root.zig");
const ir = @import("../ir/root.zig");
const scene = @import("../scene/root.zig");
const hash = @import("../sys/hash.zig");

pub const DropReason = enum {
    lod_filtered,
    visibility_filtered,
    exclude_glob,
    hop_limit,
    multi_edge_aggregated,

    pub fn toStr(self: DropReason) []const u8 {
        return @tagName(self);
    }
};

pub const DropRecord = struct {
    target_id: []const u8,
    target_kind: []const u8, // "node" | "edge"
    reason: DropReason,
    rule: []const u8,
};

pub const ProjectionOutput = struct {
    scene_ir: scene.SceneIR,
    drops: []DropRecord,
};

/// Projects a frozen single-plane `SemanticGraph` into a `SceneIR` for a single `[views.<name>]`
/// inside `view_arena`, recording `DropRecord` provenance for every filtered element.
pub fn projectView(
    view_arena: std.mem.Allocator,
    graph: *const ir.SemanticGraph,
    cfg: config.Config,
    view: config.ViewConfig,
) !ProjectionOutput {
    std.debug.assert(graph.frozen);

    if (view.mode == .c4_rollup) {
        return projectC4Rollup(view_arena, graph, cfg, view);
    }

    var clusters: std.ArrayList(scene.Cluster) = .empty;
    var cluster_seen: std.StringHashMapUnmanaged(void) = .{};
    var sources: std.ArrayList(scene.SourceEntry) = .empty;
    var source_seen: std.StringHashMapUnmanaged(void) = .{};
    var nodes: std.ArrayList(scene.Node) = .empty;
    var edges: std.ArrayList(scene.Edge) = .empty;
    var drops: std.ArrayList(DropRecord) = .empty;

    // Pre-compute reachability sets for n-hop-slice (undirected) and sequence (directed)
    var reachable: std.AutoHashMapUnmanaged(ir.NodeId, u8) = .{};
    var seq_edge_order: std.ArrayList(usize) = .empty;
    if (view.mode == .n_hop_slice) {
        try computeNHopReachability(view_arena, graph, view, false, &reachable, null);
    } else if (view.mode == .sequence) {
        try computeNHopReachability(view_arena, graph, view, true, &reachable, &seq_edge_order);
    }

    var included_nodes: std.AutoHashMapUnmanaged(ir.NodeId, []const u8) = .{};

    // Pass 1: Filter declaration nodes by globs, visibility, reachability, and build clusters
    for (graph.nodes.items, 0..) |node, idx| {
        if (!node.kind.isDeclaration()) continue;
        const nid: ir.NodeId = @intCast(idx);
        const rel_path = graph.relPathOf(nid);
        const fqn = graph.strings.get(node.fqn);

        if (view.include.len > 0 and !workspace.matchesAnyGlob(view.include, rel_path)) {
            try drops.append(view_arena, .{ .target_id = fqn, .target_kind = "node", .reason = .exclude_glob, .rule = "include" });
            continue;
        }
        if (view.exclude.len > 0 and workspace.matchesAnyGlob(view.exclude, rel_path)) {
            try drops.append(view_arena, .{ .target_id = fqn, .target_kind = "node", .reason = .exclude_glob, .rule = "exclude" });
            continue;
        }
        if (!matchesVisibility(node.visibility, view.visibility)) {
            try drops.append(view_arena, .{ .target_id = fqn, .target_kind = "node", .reason = .visibility_filtered, .rule = @tagName(view.visibility) });
            continue;
        }
        if ((view.mode == .n_hop_slice or view.mode == .sequence) and !reachable.contains(nid)) {
            try drops.append(view_arena, .{ .target_id = fqn, .target_kind = "node", .reason = .hop_limit, .rule = "max_hops" });
            continue;
        }

        const cid_hex = hash.formatPrefixedHex(node.canonical_id);
        const node_id = try std.fmt.allocPrint(view_arena, "ent:{s}", .{cid_hex[7..23]});
        try included_nodes.put(view_arena, nid, node_id);

        if (rel_path.len > 0 and !source_seen.contains(rel_path)) {
            try source_seen.put(view_arena, rel_path, {});
            const file_hash: hash.Digest = if (graph.fileOf(nid)) |fid|
                graph.nodes.items[fid].content_hash
            else
                @splat(0);
            try sources.append(view_arena, .{
                .path = rel_path,
                .content_hash = hash.formatPrefixedHex(file_hash),
            });
        }

        const cluster_id: ?[]const u8 = switch (view.mode) {
            .flat, .sequence => null,
            else => blk: {
                const folder = clusterPath(rel_path, view.group_depth);
                const cid = try std.fmt.allocPrint(view_arena, "cluster:{s}", .{folder});
                if (!cluster_seen.contains(cid)) {
                    try cluster_seen.put(view_arena, cid, {});
                    try clusters.append(view_arena, .{
                        .id = cid,
                        .parent_id = null,
                        .label = folder,
                        .kind = .folder,
                    });
                }
                break :blk cid;
            },
        };

        var comps: std.ArrayList(scene.Compartment) = .empty;
        if (view.mode != .sequence and @backingInt(view.lod) >= @backingInt(config.LodLevel.L2)) {
            var fields: std.ArrayList([]const u8) = .empty;
            var methods: std.ArrayList([]const u8) = .empty;
            var variants: std.ArrayList([]const u8) = .empty;
            const end = node.member_start + node.member_len;
            for (graph.members.items[node.member_start..end]) |mem| {
                if (!matchesVisibility(mem.visibility, view.visibility)) continue;
                const line = try std.fmt.allocPrint(view_arena, "{s} {s}", .{ mem.visibility.symbol(), graph.strings.get(mem.signature) });
                switch (mem.kind) {
                    .field => try fields.append(view_arena, line),
                    .method => try methods.append(view_arena, line),
                    .variant => try variants.append(view_arena, line),
                    else => {},
                }
            }
            if (fields.items.len > 0) try comps.append(view_arena, .{ .kind = .fields, .items = try fields.toOwnedSlice(view_arena) });
            if (methods.items.len > 0) try comps.append(view_arena, .{ .kind = .methods, .items = try methods.toOwnedSlice(view_arena) });
            if (variants.items.len > 0) try comps.append(view_arena, .{ .kind = .variants, .items = try variants.toOwnedSlice(view_arena) });
        }

        const st = graph.strings.get(node.stereotype);
        const sts = if (st.len > 0) blk: {
            const arr = try view_arena.alloc([]const u8, 1);
            arr[0] = st;
            break :blk arr;
        } else &[_][]const u8{};

        try nodes.append(view_arena, .{
            .id = node_id,
            .cluster_id = cluster_id,
            .title = graph.strings.get(node.name),
            .stereotypes = sts,
            .source_ref = .{
                .path = rel_path,
                .line = node.primary_span.line,
                .col = node.primary_span.col,
                .end_line = node.primary_span.end_line,
                .end_col = node.primary_span.end_col,
            },
            .compartments = try comps.toOwnedSlice(view_arena),
        });
    }

    // Pass 2: Project edges
    if (view.mode == .sequence) {
        var seq_counter: u32 = 1;
        for (seq_edge_order.items) |edge_idx| {
            const edge = graph.edges.items[edge_idx];
            const from_id = included_nodes.get(edge.from) orelse continue;
            const to_id = included_nodes.get(edge.to) orelse continue;
            const kind_str = edge.kind.toStr();
            const eid_hex = hash.formatPrefixedHex(edge.canonical_id);
            const edge_id = try std.fmt.allocPrint(view_arena, "edge:{s}", .{eid_hex[7..23]});

            try edges.append(view_arena, .{
                .id = edge_id,
                .from = from_id,
                .to = to_id,
                .kind = kind_str,
                .label = graph.strings.get(edge.label),
                .multiplicity = "",
                .seq = seq_counter,
                .resolution = edge.resolution.toStr(),
            });
            seq_counter += 1;
        }
    } else {
        for (graph.edges.items) |edge| {
            const from_id = included_nodes.get(edge.from) orelse continue;
            const to_id = included_nodes.get(edge.to) orelse continue;
            const kind_str = edge.kind.toStr();

            if (!edgeKindAllowed(view.edges, kind_str)) continue;

            const eid_hex = hash.formatPrefixedHex(edge.canonical_id);
            const edge_id = try std.fmt.allocPrint(view_arena, "edge:{s}", .{eid_hex[7..23]});

            try edges.append(view_arena, .{
                .id = edge_id,
                .from = from_id,
                .to = to_id,
                .kind = kind_str,
                .label = graph.strings.get(edge.label),
                .multiplicity = "",
                .seq = null,
                .resolution = edge.resolution.toStr(),
            });
        }
    }

    var scene_ir: scene.SceneIR = .{
        .diagram_kind = if (view.mode == .sequence) "sequence" else "class",
        .view_name = view.name,
        .mode = view.mode,
        .direction = view.direction,
        .config_hash = cfg.config_hash,
        .sources = try sources.toOwnedSlice(view_arena),
        .clusters = try clusters.toOwnedSlice(view_arena),
        .nodes = try nodes.toOwnedSlice(view_arena),
        .edges = try edges.toOwnedSlice(view_arena),
    };
    try scene_ir.finalize(view_arena);

    return .{
        .scene_ir = scene_ir,
        .drops = try drops.toOwnedSlice(view_arena),
    };
}

fn projectC4Rollup(
    view_arena: std.mem.Allocator,
    graph: *const ir.SemanticGraph,
    cfg: config.Config,
    view: config.ViewConfig,
) !ProjectionOutput {
    var sources: std.ArrayList(scene.SourceEntry) = .empty;
    var source_seen: std.StringHashMapUnmanaged(void) = .{};
    var nodes: std.ArrayList(scene.Node) = .empty;
    var edges: std.ArrayList(scene.Edge) = .empty;
    var drops: std.ArrayList(DropRecord) = .empty;

    var node_container: std.AutoHashMapUnmanaged(ir.NodeId, []const u8) = .{};
    var container_seen: std.StringHashMapUnmanaged(void) = .{};
    const include_file_deps = edgeKindAllowed(view.edges, "depends_on");

    for (graph.nodes.items, 0..) |node, idx| {
        const is_decl = node.kind.isDeclaration();
        const is_file = node.kind == .file;
        if (!is_decl and !(is_file and include_file_deps)) continue;
        const nid: ir.NodeId = @intCast(idx);
        const rel_path = graph.relPathOf(nid);
        const fqn = graph.strings.get(node.fqn);

        if (view.include.len > 0 and !workspace.matchesAnyGlob(view.include, rel_path)) {
            if (is_decl) try drops.append(view_arena, .{ .target_id = fqn, .target_kind = "node", .reason = .exclude_glob, .rule = "include" });
            continue;
        }
        if (view.exclude.len > 0 and workspace.matchesAnyGlob(view.exclude, rel_path)) {
            if (is_decl) try drops.append(view_arena, .{ .target_id = fqn, .target_kind = "node", .reason = .exclude_glob, .rule = "exclude" });
            continue;
        }
        if (is_decl and !matchesVisibility(node.visibility, view.visibility)) {
            try drops.append(view_arena, .{ .target_id = fqn, .target_kind = "node", .reason = .visibility_filtered, .rule = @tagName(view.visibility) });
            continue;
        }

        if (rel_path.len > 0 and !source_seen.contains(rel_path)) {
            try source_seen.put(view_arena, rel_path, {});
            const file_hash: hash.Digest = if (graph.fileOf(nid)) |fid|
                graph.nodes.items[fid].content_hash
            else
                @splat(0);
            try sources.append(view_arena, .{
                .path = rel_path,
                .content_hash = hash.formatPrefixedHex(file_hash),
            });
        }

        const folder = clusterPath(rel_path, view.group_depth);
        const container_id = try std.fmt.allocPrint(view_arena, "c4:{s}", .{folder});
        try node_container.put(view_arena, nid, container_id);

        if (!container_seen.contains(container_id)) {
            try container_seen.put(view_arena, container_id, {});
            const sts = try view_arena.alloc([]const u8, 1);
            sts[0] = "container";
            try nodes.append(view_arena, .{
                .id = container_id,
                .cluster_id = null,
                .title = folder,
                .stereotypes = sts,
                .source_ref = .{
                    .path = rel_path,
                    .line = node.primary_span.line,
                    .col = node.primary_span.col,
                    .end_line = node.primary_span.end_line,
                    .end_col = node.primary_span.end_col,
                },
                .compartments = &.{},
            });
        }
    }

    var edge_agg_seen: std.StringHashMapUnmanaged(void) = .{};
    for (graph.edges.items) |edge| {
        const from_c = node_container.get(edge.from) orelse continue;
        const to_c = node_container.get(edge.to) orelse continue;
        const kind_str = edge.kind.toStr();
        if (!edgeKindAllowed(view.edges, kind_str)) continue;

        const eid_hex = hash.formatPrefixedHex(edge.canonical_id);
        const raw_edge_id = try std.fmt.allocPrint(view_arena, "edge:{s}", .{eid_hex[7..23]});

        if (std.mem.eql(u8, from_c, to_c)) {
            try drops.append(view_arena, .{ .target_id = raw_edge_id, .target_kind = "edge", .reason = .lod_filtered, .rule = "c4_rollup" });
            continue;
        }

        if (view.aggregate_multi_edges) {
            const agg_key = try std.fmt.allocPrint(view_arena, "{s}->{s}:{s}", .{ from_c, to_c, kind_str });
            if (edge_agg_seen.contains(agg_key)) {
                try drops.append(view_arena, .{ .target_id = raw_edge_id, .target_kind = "edge", .reason = .multi_edge_aggregated, .rule = "aggregate_multi_edges" });
                continue;
            }
            try edge_agg_seen.put(view_arena, agg_key, {});
        }

        const c4_edge_hash = hash.formatPrefixedHex(hash.hashTagged("c4_edge", &.{ from_c, to_c, kind_str }));
        const c4_edge_id = try std.fmt.allocPrint(view_arena, "edge:{s}", .{c4_edge_hash[7..23]});
        try edges.append(view_arena, .{
            .id = c4_edge_id,
            .from = from_c,
            .to = to_c,
            .kind = kind_str,
            .label = if (view.aggregate_multi_edges) kind_str else graph.strings.get(edge.label),
            .multiplicity = "",
            .seq = null,
            .resolution = edge.resolution.toStr(),
        });
    }

    var scene_ir: scene.SceneIR = .{
        .diagram_kind = "c4",
        .view_name = view.name,
        .mode = view.mode,
        .direction = view.direction,
        .config_hash = cfg.config_hash,
        .sources = try sources.toOwnedSlice(view_arena),
        .clusters = &.{},
        .nodes = try nodes.toOwnedSlice(view_arena),
        .edges = try edges.toOwnedSlice(view_arena),
    };
    try scene_ir.finalize(view_arena);

    return .{
        .scene_ir = scene_ir,
        .drops = try drops.toOwnedSlice(view_arena),
    };
}

fn computeNHopReachability(
    arena: std.mem.Allocator,
    graph: *const ir.SemanticGraph,
    view: config.ViewConfig,
    directed_only: bool,
    reachable: *std.AutoHashMapUnmanaged(ir.NodeId, u8),
    seq_edge_order: ?*std.ArrayList(usize),
) !void {
    const QueueItem = struct { id: ir.NodeId, dist: u8 };
    var queue: std.ArrayList(QueueItem) = .empty;

    for (graph.nodes.items, 0..) |node, idx| {
        if (!node.kind.isDeclaration()) continue;
        const nid: ir.NodeId = @intCast(idx);
        const name = graph.strings.get(node.name);
        const fqn = graph.strings.get(node.fqn);
        for (view.entry_symbols) |sym| {
            if (std.mem.eql(u8, name, sym) or std.mem.eql(u8, fqn, sym)) {
                if (!reachable.contains(nid)) {
                    try reachable.put(arena, nid, 0);
                    try queue.append(arena, .{ .id = nid, .dist = 0 });
                }
                break;
            }
        }
    }

    var head: usize = 0;
    while (head < queue.items.len) : (head += 1) {
        const cur = queue.items[head];
        if (cur.dist >= view.max_hops) continue;

        for (graph.edges.items, 0..) |edge, edge_idx| {
            if (!edgeKindAllowed(view.edges, edge.kind.toStr())) continue;

            if (edge.from == cur.id) {
                if (seq_edge_order) |ord| try ord.append(arena, edge_idx);
                if (!reachable.contains(edge.to)) {
                    try reachable.put(arena, edge.to, cur.dist + 1);
                    try queue.append(arena, .{ .id = edge.to, .dist = cur.dist + 1 });
                }
            } else if (!directed_only and edge.to == cur.id) {
                if (!reachable.contains(edge.from)) {
                    try reachable.put(arena, edge.from, cur.dist + 1);
                    try queue.append(arena, .{ .id = edge.from, .dist = cur.dist + 1 });
                }
            }
        }
    }
}

fn matchesVisibility(actual: ir.Visibility, filter: config.VisibilityFilter) bool {
    return switch (filter) {
        .all => true,
        .package => actual == .public or actual == .package,
        .public => actual == .public,
    };
}

fn edgeKindAllowed(allowed: []const []const u8, kind: []const u8) bool {
    for (allowed) |k| {
        if (std.mem.eql(u8, k, kind)) return true;
    }
    return false;
}

fn clusterPath(rel_path: []const u8, depth: u8) []const u8 {
    const dir = std.fs.path.dirname(rel_path) orelse ".";
    if (depth == 0) return ".";
    var count: u8 = 0;
    for (dir, 0..) |c, i| {
        if (c == '/') {
            count += 1;
            if (count >= depth) return dir[0..i];
        }
    }
    return dir;
}

test "projectView n-hop-slice limits graph to max_hops from entry_symbols" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var g = ir.SemanticGraph.init(arena);
    const f0 = try g.addContainer(.file, ir.NULL_IDX, "a.zig", "src/a.zig", @splat(1));
    const sp: ir.SourceSpan = .{ .file_node = f0, .line = 1 };
    const a = try g.upsertNode(.@"struct", .public, f0, "A", "src/a.zig::A", "struct", sp);
    const b = try g.upsertNode(.@"struct", .public, f0, "B", "src/a.zig::B", "struct", sp);
    const c = try g.upsertNode(.@"struct", .public, f0, "C", "src/a.zig::C", "struct", sp);
    const d = try g.upsertNode(.@"struct", .public, f0, "D", "src/a.zig::D", "struct", sp);
    try g.addEdge(a, b, .associates, "uses", .syntactic_heuristic, sp);
    try g.addEdge(b, c, .associates, "calls", .syntactic_heuristic, sp);
    try g.addEdge(c, d, .associates, "calls", .syntactic_heuristic, sp);
    try g.freeze();

    const cfg: config.Config = .{
        .project_name = "test",
        .config_hash = @splat('0'),
    };
    const v: config.ViewConfig = .{
        .name = "slice_1hop",
        .mode = .n_hop_slice,
        .mode_set = true,
        .entry_symbols = &.{"A"},
        .max_hops = 1,
    };

    const proj = try projectView(arena, &g, cfg, v);
    try std.testing.expectEqual(@as(usize, 2), proj.scene_ir.nodes.len);
    try std.testing.expectEqual(@as(usize, 1), proj.scene_ir.edges.len);
    try std.testing.expectEqual(@as(usize, 1), proj.scene_ir.sources.len);
    try std.testing.expectEqual(@as(usize, 2), proj.drops.len);
    try std.testing.expectEqual(DropReason.hop_limit, proj.drops[0].reason);
}

test "projectView c4-rollup collapses entities into containers and aggregates cross-container edges" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var g = ir.SemanticGraph.init(arena);
    const f_api = try g.addContainer(.file, ir.NULL_IDX, "handler.zig", "src/api/handler.zig", @splat(1));
    const f_core = try g.addContainer(.file, ir.NULL_IDX, "engine.zig", "src/core/engine.zig", @splat(2));
    const sp_api: ir.SourceSpan = .{ .file_node = f_api, .line = 1 };
    const sp_core: ir.SourceSpan = .{ .file_node = f_core, .line = 1 };
    const h = try g.upsertNode(.@"struct", .public, f_api, "Handler", "src/api/handler.zig::Handler", "struct", sp_api);
    const r = try g.upsertNode(.@"struct", .public, f_api, "Router", "src/api/handler.zig::Router", "struct", sp_api);
    const e = try g.upsertNode(.@"struct", .public, f_core, "Engine", "src/core/engine.zig::Engine", "struct", sp_core);
    try g.addEdge(h, r, .associates, "routes", .syntactic_heuristic, sp_api);
    try g.addEdge(h, e, .associates, "invokes", .syntactic_heuristic, sp_api);
    try g.addEdge(r, e, .associates, "dispatches", .syntactic_heuristic, sp_api);
    try g.freeze();

    const cfg: config.Config = .{ .project_name = "test", .config_hash = @splat('0') };
    const v: config.ViewConfig = .{
        .name = "c4",
        .mode = .c4_rollup,
        .mode_set = true,
        .group_depth = 2,
        .aggregate_multi_edges = true,
    };

    const proj = try projectView(arena, &g, cfg, v);
    try std.testing.expectEqual(@as(usize, 2), proj.scene_ir.nodes.len);
    try std.testing.expectEqual(@as(usize, 1), proj.scene_ir.edges.len);
    try std.testing.expectEqual(@as(usize, 2), proj.scene_ir.sources.len);
    try std.testing.expectEqual(@as(usize, 2), proj.drops.len);
}

test "projectView sequence traces directed call chain with monotonic seq numbers" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var g = ir.SemanticGraph.init(arena);
    const f0 = try g.addContainer(.file, ir.NULL_IDX, "flow.zig", "src/flow.zig", @splat(1));
    const sp: ir.SourceSpan = .{ .file_node = f0, .line = 1 };
    const cli = try g.upsertNode(.@"struct", .public, f0, "Client", "src/flow.zig::Client", "struct", sp);
    const svc = try g.upsertNode(.@"struct", .public, f0, "Service", "src/flow.zig::Service", "struct", sp);
    const repo = try g.upsertNode(.@"struct", .public, f0, "Repo", "src/flow.zig::Repo", "struct", sp);
    _ = try g.upsertNode(.@"struct", .public, f0, "Worker", "src/flow.zig::Worker", "struct", sp);
    try g.addEdge(cli, svc, .associates, "request", .syntactic_heuristic, sp);
    try g.addEdge(svc, repo, .associates, "query", .syntactic_heuristic, sp);
    try g.freeze();

    const cfg: config.Config = .{ .project_name = "test", .config_hash = @splat('0') };
    const v: config.ViewConfig = .{
        .name = "flow_seq",
        .mode = .sequence,
        .mode_set = true,
        .entry_symbols = &.{"Client"},
        .max_hops = 3,
    };

    const proj = try projectView(arena, &g, cfg, v);
    try std.testing.expectEqual(@as(usize, 3), proj.scene_ir.nodes.len);
    try std.testing.expectEqual(@as(usize, 2), proj.scene_ir.edges.len);
    try std.testing.expectEqual(@as(?u32, 1), proj.scene_ir.edges[0].seq);
    try std.testing.expectEqual(@as(?u32, 2), proj.scene_ir.edges[1].seq);
    try std.testing.expectEqualStrings("request", proj.scene_ir.edges[0].label);
    try std.testing.expectEqualStrings("query", proj.scene_ir.edges[1].label);
}
