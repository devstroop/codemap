const std = @import("std");
const ir = @import("../ir/root.zig");
const json = @import("../sys/json.zig");

pub const TraceSpan = struct {
    name: []const u8,
    cat: []const u8,
    ts_us: u64,
    dur_us: u64,
    tid: u32 = 1,
};

pub const CouplingMetric = struct {
    rel_path: []const u8,
    ca: u32, // Afferent coupling (incoming edges from other files)
    ce: u32, // Efferent coupling (outgoing edges to other files)
    instability: f64, // Ce / (Ca + Ce)
};

pub const ResolutionStats = struct {
    total_edges: usize,
    exact_lsp: usize,
    import_resolved: usize,
    scip: usize,
    syntactic: usize,
    unresolved: usize,
};

/// Plane A: Computes edge resolution coverage without mutating the Semantic IR.
pub fn computeResolutionStats(graph: *const ir.SemanticGraph) ResolutionStats {
    var stats: ResolutionStats = .{
        .total_edges = graph.edges.items.len,
        .exact_lsp = 0,
        .import_resolved = 0,
        .scip = 0,
        .syntactic = 0,
        .unresolved = 0,
    };
    for (graph.edges.items) |edge| {
        switch (edge.resolution) {
            .exact_lsp => stats.exact_lsp += 1,
            .import_resolved => stats.import_resolved += 1,
            .scip => stats.scip += 1,
            .syntactic_heuristic => stats.syntactic += 1,
            .unresolved => stats.unresolved += 1,
        }
    }
    return stats;
}

/// Plane B: Computes Robert C. Martin Ca, Ce, and Instability (I) per source file.
pub fn computeCouplingMetrics(arena: std.mem.Allocator, graph: *const ir.SemanticGraph) ![]CouplingMetric {
    const n_nodes = graph.nodes.items.len;
    var ca = try arena.alloc(u32, n_nodes);
    var ce = try arena.alloc(u32, n_nodes);
    @memset(ca, 0);
    @memset(ce, 0);

    for (graph.edges.items) |edge| {
        const fp = graph.fileOf(edge.from) orelse continue;
        const tp = graph.fileOf(edge.to) orelse continue;
        if (fp != tp and fp < n_nodes and tp < n_nodes) {
            ce[fp] += 1;
            ca[tp] += 1;
        }
    }

    var out: std.ArrayList(CouplingMetric) = .empty;
    for (graph.nodes.items, 0..) |node, idx| {
        if (node.kind != .file) continue;
        const a = ca[idx];
        const e = ce[idx];
        const denom: f64 = @floatFromInt(a + e);
        const inst: f64 = if (denom > 0.0) @as(f64, @floatFromInt(e)) / denom else 0.0;
        try out.append(arena, .{
            .rel_path = graph.strings.get(node.rel_path),
            .ca = a,
            .ce = e,
            .instability = inst,
        });
    }
    return out.toOwnedSlice(arena);
}

/// Emits Chrome/Perfetto TraceEvent JSON (`traceEvents` array) for out-of-band profiling.
pub fn writePerfettoTrace(spans: []const TraceSpan, writer: *std.Io.Writer) !void {
    try writer.writeAll("{\"traceEvents\":[");
    for (spans, 0..) |sp, i| {
        if (i > 0) try writer.writeByte(',');
        try writer.writeAll("{\"name\":");
        try json.writeEscapedString(writer, sp.name);
        try writer.writeAll(",\"cat\":");
        try json.writeEscapedString(writer, sp.cat);
        try writer.print(",\"ph\":\"X\",\"ts\":{d},\"dur\":{d},\"pid\":1,\"tid\":{d}}}", .{
            sp.ts_us,
            sp.dur_us,
            sp.tid,
        });
    }
    try writer.writeAll("]}\n");
}

test "telemetry computes Ca/Ce/I coupling and emits valid Perfetto JSON" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var g = ir.SemanticGraph.init(arena);
    const f1 = try g.addContainer(.file, ir.NULL_IDX, "a.rs", "src/a.rs", @splat(1));
    const f2 = try g.addContainer(.file, ir.NULL_IDX, "b.rs", "src/b.rs", @splat(2));
    const e1 = try g.upsertNode(.@"struct", .public, f1, "A", "a::A", "struct", .{ .file_node = f1, .line = 1 });
    const e2 = try g.upsertNode(.@"struct", .public, f2, "B", "b::B", "struct", .{ .file_node = f2, .line = 1 });
    try g.addEdge(e1, e2, .depends_on, "B", .exact_lsp, .{ .file_node = f1, .line = 2 });
    try g.freeze();

    const metrics = try computeCouplingMetrics(arena, &g);
    try std.testing.expectEqual(@as(usize, 2), metrics.len);
    // Find src/a.rs (instability 1.0) and src/b.rs (instability 0.0) regardless of canonical hash order
    var found_a = false;
    var found_b = false;
    for (metrics) |m| {
        if (std.mem.eql(u8, m.rel_path, "src/a.rs")) {
            try std.testing.expectEqual(@as(f64, 1.0), m.instability);
            found_a = true;
        } else if (std.mem.eql(u8, m.rel_path, "src/b.rs")) {
            try std.testing.expectEqual(@as(f64, 0.0), m.instability);
            found_b = true;
        }
    }
    try std.testing.expect(found_a and found_b);

    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    try writePerfettoTrace(&.{.{ .name = "stage_extract", .cat = "pipeline", .ts_us = 0, .dur_us = 420 }}, &aw.writer);
    try std.testing.expect(std.mem.indexOf(u8, aw.written(), "\"traceEvents\"") != null);
}
