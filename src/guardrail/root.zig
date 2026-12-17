const std = @import("std");
const Io = std.Io;
const config = @import("../config/root.zig");
const workspace = @import("../workspace/root.zig");
const ir = @import("../ir/root.zig");
const scene = @import("../scene/root.zig");

pub const DenyViolation = struct {
    from_path: []const u8,
    to_path: []const u8,
    from_fqn: []const u8,
    to_fqn: []const u8,
    rule_from: []const u8,
    rule_to: []const u8,
};

pub const CycleScc = struct {
    members: []const []const u8, // sorted module/file paths in the SCC
};

pub const GuardrailReport = struct {
    violations: []DenyViolation,
    cycles: []const CycleScc,

    pub fn hasFailures(self: GuardrailReport) bool {
        return self.violations.len > 0 or self.cycles.len > 0;
    }
};

pub fn evaluate(
    arena: std.mem.Allocator,
    graph: *const ir.SemanticGraph,
    cfg: config.Config,
) !GuardrailReport {
    std.debug.assert(graph.frozen);

    var violations: std.ArrayList(DenyViolation) = .empty;
    for (graph.edges.items) |edge| {
        const from_node = graph.nodes.items[edge.from];
        const to_node = graph.nodes.items[edge.to];
        const from_path = graph.relPathOf(edge.from);
        const to_path = graph.relPathOf(edge.to);
        if (from_path.len == 0 or to_path.len == 0) continue;

        if (std.mem.eql(u8, from_path, to_path)) continue;

        var allowed = false;
        for (cfg.allow_rules) |rule| {
            if (workspace.matchGlob(rule.from_glob, from_path) and workspace.matchGlob(rule.to_glob, to_path)) {
                allowed = true;
                break;
            }
        }
        if (allowed) continue;

        for (cfg.deny_rules) |rule| {
            if (workspace.matchGlob(rule.from_glob, from_path) and workspace.matchGlob(rule.to_glob, to_path)) {
                try violations.append(arena, .{
                    .from_path = from_path,
                    .to_path = to_path,
                    .from_fqn = graph.strings.get(from_node.fqn),
                    .to_fqn = graph.strings.get(to_node.fqn),
                    .rule_from = rule.from_glob,
                    .rule_to = rule.to_glob,
                });
                break;
            }
        }
    }

    const cycles = if (cfg.forbid_cycles)
        try detectCyclesTarjan(arena, graph)
    else
        &[_]CycleScc{};

    return .{
        .violations = try violations.toOwnedSlice(arena),
        .cycles = cycles,
    };
}

/// Tarjan's Strongly Connected Components algorithm over both file-level and
/// directory/module-level dependency graphs using O(1) edge deduplication.
fn detectCyclesTarjan(arena: std.mem.Allocator, graph: *const ir.SemanticGraph) ![]CycleScc {
    const n_nodes = graph.nodes.items.len;
    if (n_nodes == 0) return &.{};

    var all_sccs: std.ArrayList(CycleScc) = .empty;

    // 1. File-level SCCs (with O(1) hash-set edge deduplication)
    var file_adj = try arena.alloc(std.ArrayList(u32), n_nodes);
    for (file_adj) |*list| list.* = .empty;
    var seen_file_edges: std.AutoHashMapUnmanaged(u64, void) = .empty;

    for (graph.edges.items) |edge| {
        const fp = graph.fileOf(edge.from) orelse continue;
        const tp = graph.fileOf(edge.to) orelse continue;
        if (fp < n_nodes and tp < n_nodes and fp != tp) {
            const key: u64 = (@as(u64, fp) << 32) | @as(u64, tp);
            const gop = try seen_file_edges.getOrPut(arena, key);
            if (!gop.found_existing) {
                try file_adj[fp].append(arena, tp);
            }
        }
    }

    var file_labels = try arena.alloc([]const u8, n_nodes);
    var file_active = try arena.alloc(bool, n_nodes);
    for (0..n_nodes) |v| {
        file_labels[v] = graph.strings.get(graph.nodes.items[v].rel_path);
        file_active[v] = graph.nodes.items[v].kind == .file;
    }

    const file_sccs = try runTarjanOnGraph(arena, file_adj, file_labels, file_active);
    for (file_sccs) |scc| try all_sccs.append(arena, scc);

    // 2. Directory/module-level SCCs (catches cross-file package cycles like
    //    src/ir/a.zig -> src/emit/b.zig and src/emit/c.zig -> src/ir/d.zig
    //    that do not form a direct file-to-file cycle).
    var dir_ids: std.StringHashMapUnmanaged(u32) = .empty;
    var dir_labels: std.ArrayList([]const u8) = .empty;
    var node_to_dir = try arena.alloc(?u32, n_nodes);
    @memset(node_to_dir, null);

    for (0..n_nodes) |v| {
        if (graph.nodes.items[v].kind != .file) continue;
        const rel = graph.strings.get(graph.nodes.items[v].rel_path);
        const dir = parentDir(rel);
        if (dir.len == 0) continue;
        const gop = try dir_ids.getOrPut(arena, dir);
        if (!gop.found_existing) {
            gop.value_ptr.* = @intCast(dir_labels.items.len);
            try dir_labels.append(arena, dir);
        }
        node_to_dir[v] = gop.value_ptr.*;
    }

    const n_dirs = dir_labels.items.len;
    if (n_dirs > 1) {
        var dir_adj = try arena.alloc(std.ArrayList(u32), n_dirs);
        for (dir_adj) |*list| list.* = .empty;
        var seen_dir_edges: std.AutoHashMapUnmanaged(u64, void) = .empty;

        for (graph.edges.items) |edge| {
            const fp = graph.fileOf(edge.from) orelse continue;
            const tp = graph.fileOf(edge.to) orelse continue;
            if (fp >= n_nodes or tp >= n_nodes) continue;
            const fd = node_to_dir[fp] orelse continue;
            const td = node_to_dir[tp] orelse continue;
            if (fd != td) {
                const key: u64 = (@as(u64, fd) << 32) | @as(u64, td);
                const gop = try seen_dir_edges.getOrPut(arena, key);
                if (!gop.found_existing) {
                    try dir_adj[fd].append(arena, td);
                }
            }
        }

        const dir_active = try arena.alloc(bool, n_dirs);
        @memset(dir_active, true);
        const dir_sccs = try runTarjanOnGraph(arena, dir_adj, dir_labels.items, dir_active);

        var file_scc_id: std.StringHashMapUnmanaged(usize) = .empty;
        for (file_sccs, 0..) |fscc, scc_idx| {
            for (fscc.members) |member_path| {
                try file_scc_id.put(arena, member_path, scc_idx);
            }
        }

        var dir_scc_id: std.StringHashMapUnmanaged(usize) = .empty;
        for (dir_sccs, 0..) |dscc, d_idx| {
            for (dscc.members) |dir_path| {
                try dir_scc_id.put(arena, dir_path, d_idx);
            }
        }

        const dir_scc_saw_edge = try arena.alloc(bool, dir_sccs.len);
        const dir_scc_uncovered = try arena.alloc(bool, dir_sccs.len);
        @memset(dir_scc_saw_edge, false);
        @memset(dir_scc_uncovered, false);

        for (graph.edges.items) |edge| {
            const fpath = graph.relPathOf(edge.from);
            const tpath = graph.relPathOf(edge.to);
            const fdir = parentDir(fpath);
            const tdir = parentDir(tpath);
            if (fdir.len == 0 or tdir.len == 0 or std.mem.eql(u8, fdir, tdir)) continue;

            const fd_scc = dir_scc_id.get(fdir) orelse continue;
            const td_scc = dir_scc_id.get(tdir) orelse continue;
            if (fd_scc != td_scc) continue;

            dir_scc_saw_edge[fd_scc] = true;
            const fs = file_scc_id.get(fpath);
            const ts = file_scc_id.get(tpath);
            if (fs == null or ts == null or fs.? != ts.?) {
                dir_scc_uncovered[fd_scc] = true;
            }
        }

        for (dir_sccs, 0..) |dscc, d_idx| {
            if (!dir_scc_saw_edge[d_idx] or dir_scc_uncovered[d_idx]) {
                try all_sccs.append(arena, dscc);
            }
        }
    }

    return all_sccs.toOwnedSlice(arena);
}

fn parentDir(rel_path: []const u8) []const u8 {
    if (std.mem.lastIndexOfScalar(u8, rel_path, '/')) |slash| {
        return rel_path[0..slash];
    }
    return "";
}

fn runTarjanOnGraph(
    arena: std.mem.Allocator,
    adj: []std.ArrayList(u32),
    labels: []const []const u8,
    active: []const bool,
) ![]CycleScc {
    const n = adj.len;
    var state: TarjanState = .{
        .arena = arena,
        .adj = adj,
        .labels = labels,
        .index = try arena.alloc(?u32, n),
        .lowlink = try arena.alloc(u32, n),
        .on_stack = try arena.alloc(bool, n),
        .stack = .empty,
        .sccs = .empty,
    };
    @memset(state.index, null);
    @memset(state.lowlink, 0);
    @memset(state.on_stack, false);

    for (0..n) |v| {
        if (!active[v]) continue;
        if (state.index[v] == null) {
            try state.strongConnect(@intCast(v));
        }
    }

    return state.sccs.toOwnedSlice(arena);
}

const TarjanState = struct {
    arena: std.mem.Allocator,
    adj: []std.ArrayList(u32),
    labels: []const []const u8,
    index: []?u32,
    lowlink: []u32,
    on_stack: []bool,
    stack: std.ArrayList(u32),
    next_index: u32 = 0,
    sccs: std.ArrayList(CycleScc),

    fn strongConnect(self: *TarjanState, v: u32) !void {
        self.index[v] = self.next_index;
        self.lowlink[v] = self.next_index;
        self.next_index += 1;
        try self.stack.append(self.arena, v);
        self.on_stack[v] = true;

        for (self.adj[v].items) |w| {
            if (self.index[w] == null) {
                try self.strongConnect(w);
                self.lowlink[v] = @min(self.lowlink[v], self.lowlink[w]);
            } else if (self.on_stack[w]) {
                self.lowlink[v] = @min(self.lowlink[v], self.index[w].?);
            }
        }

        if (self.lowlink[v] == self.index[v].?) {
            var members: std.ArrayList([]const u8) = .empty;
            while (true) {
                const w = self.stack.pop().?;
                self.on_stack[w] = false;
                try members.append(self.arena, self.labels[w]);
                if (w == v) break;
            }
            if (members.items.len > 1) {
                std.mem.sort([]const u8, members.items, {}, struct {
                    fn lt(_: void, a: []const u8, b: []const u8) bool {
                        return std.mem.order(u8, a, b) == .lt;
                    }
                }.lt);
                try self.sccs.append(self.arena, .{ .members = try members.toOwnedSlice(self.arena) });
            }
        }
    }
};

pub const DriftStatus = enum {
    in_sync,
    missing_artifact,
    hash_mismatch,
};

pub fn checkSceneDrift(
    arena: std.mem.Allocator,
    io: Io,
    output_dir: []const u8,
    s: *const scene.SceneIR,
) !DriftStatus {
    const cwd = Io.Dir.cwd();
    const scene_path = try std.fmt.allocPrint(arena, "{s}/{s}.scene.json", .{ output_dir, s.view_name });
    const committed = cwd.readFileAlloc(io, scene_path, arena, .limited(8 * 1024 * 1024)) catch {
        return .missing_artifact;
    };

    var fresh_buf: std.Io.Writer.Allocating = .init(arena);
    try s.serializeCanonical(&fresh_buf.writer);

    if (std.mem.eql(u8, committed, fresh_buf.written())) {
        return .in_sync;
    }
    return .hash_mismatch;
}

test "guardrail detects deny-rule violation and Tarjan SCC cycle" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var g = ir.SemanticGraph.init(arena);
    const f_ir = try g.addContainer(.file, ir.NULL_IDX, "ir.zig", "src/ir/graph.zig", @splat(1));
    const f_emit = try g.addContainer(.file, ir.NULL_IDX, "d2.zig", "src/emit/d2.zig", @splat(2));

    const e_ir = try g.upsertNode(.@"struct", .public, f_ir, "Graph", "ir::Graph", "struct", .{ .file_node = f_ir, .line = 1 });
    const e_emit = try g.upsertNode(.@"struct", .public, f_emit, "D2", "emit::D2", "struct", .{ .file_node = f_emit, .line = 1 });

    // Create both a forbidden edge (ir -> emit) and a back-edge (emit -> ir) forming a 2-node SCC
    try g.addEdge(e_ir, e_emit, .depends_on, "D2", .syntactic_heuristic, .{ .file_node = f_ir, .line = 5 });
    try g.addEdge(e_emit, e_ir, .depends_on, "Graph", .syntactic_heuristic, .{ .file_node = f_emit, .line = 5 });
    try g.freeze();

    const cfg: config.Config = .{
        .project_name = "test",
        .forbid_cycles = true,
        .deny_rules = &.{.{ .from_glob = "src/ir/**", .to_glob = "src/emit/**" }},
    };

    const report = try evaluate(arena, &g, cfg);
    try std.testing.expect(report.hasFailures());
    try std.testing.expectEqual(@as(usize, 1), report.violations.len);
    try std.testing.expectEqual(@as(usize, 1), report.cycles.len);
    try std.testing.expectEqual(@as(usize, 2), report.cycles[0].members.len);
}

test "guardrail detects directory-level cycle across distinct files with no file-level cycle" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var g = ir.SemanticGraph.init(arena);
    const f_ir_a = try g.addContainer(.file, ir.NULL_IDX, "a.zig", "src/ir/a.zig", @splat(1));
    const f_ir_d = try g.addContainer(.file, ir.NULL_IDX, "d.zig", "src/ir/d.zig", @splat(2));
    const f_emit_b = try g.addContainer(.file, ir.NULL_IDX, "b.zig", "src/emit/b.zig", @splat(3));
    const f_emit_c = try g.addContainer(.file, ir.NULL_IDX, "c.zig", "src/emit/c.zig", @splat(4));

    const e_a = try g.upsertNode(.@"struct", .public, f_ir_a, "A", "ir::A", "struct", .{ .file_node = f_ir_a, .line = 1 });
    const e_d = try g.upsertNode(.@"struct", .public, f_ir_d, "D", "ir::D", "struct", .{ .file_node = f_ir_d, .line = 1 });
    const e_b = try g.upsertNode(.@"struct", .public, f_emit_b, "B", "emit::B", "struct", .{ .file_node = f_emit_b, .line = 1 });
    const e_c = try g.upsertNode(.@"struct", .public, f_emit_c, "C", "emit::C", "struct", .{ .file_node = f_emit_c, .line = 1 });

    // No file-level cycle (a -> b, c -> d), but src/ir <-> src/emit forms a directory cycle
    try g.addEdge(e_a, e_b, .depends_on, "B", .syntactic_heuristic, .{ .file_node = f_ir_a, .line = 3 });
    try g.addEdge(e_c, e_d, .depends_on, "D", .syntactic_heuristic, .{ .file_node = f_emit_c, .line = 3 });
    try g.freeze();

    const report = try evaluate(arena, &g, .{
        .project_name = "dir-cycle-test",
        .forbid_cycles = true,
    });
    try std.testing.expect(report.hasFailures());
    try std.testing.expectEqual(@as(usize, 1), report.cycles.len);
    try std.testing.expectEqual(@as(usize, 2), report.cycles[0].members.len);
    try std.testing.expectEqualStrings("src/emit", report.cycles[0].members[0]);
    try std.testing.expectEqualStrings("src/ir", report.cycles[0].members[1]);
}
