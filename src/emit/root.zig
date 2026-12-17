const std = @import("std");
const config = @import("../config/root.zig");
const scene = @import("../scene/root.zig");

/// Translates a canonical `SceneIR` into any supported UML / diagram text format
/// for external rendering engines (D2, Mermaid, PlantUML, Graphviz DOT).
pub fn emit(adapter: config.AdapterKind, s: *const scene.SceneIR, writer: *std.Io.Writer) !void {
    switch (adapter) {
        .d2 => try emitD2(s, writer),
        .mermaid => try emitMermaid(s, writer),
        .plantuml => try emitPlantUml(s, writer),
        .dot => try emitDot(s, writer),
    }
}

pub fn emitD2(s: *const scene.SceneIR, writer: *std.Io.Writer) !void {
    try writer.print("# CodeMap D2 ({s}, {s})\n", .{ s.view_name, s.content_hash });
    try writer.print("direction: {s}\n\n", .{switch (s.direction) {
        .TB => "down",
        .BT => "up",
        .LR => "right",
        .RL => "left",
    }});

    for (s.clusters) |c| {
        const cid = sanitizeId(c.id);
        try writer.print("{s}: \"{s}\" {{\n", .{ cid, c.label });
        for (s.nodes) |n| {
            if (n.cluster_id) |ncid| {
                if (std.mem.eql(u8, ncid, c.id)) try writeD2Node(n, "  ", writer);
            }
        }
        try writer.writeAll("}\n\n");
    }

    for (s.nodes) |n| {
        if (n.cluster_id == null) try writeD2Node(n, "", writer);
    }

    const nodes_sorted = isNodesSortedById(s.nodes);
    for (s.edges) |e| {
        const from_path = fullD2NodePath(s, e.from, nodes_sorted);
        const to_path = fullD2NodePath(s, e.to, nodes_sorted);
        if (from_path.cluster) |fc| try writer.print("{s}.", .{sanitizeId(fc)});
        try writer.print("{s} -> ", .{sanitizeId(e.from)});
        if (to_path.cluster) |tc| try writer.print("{s}.", .{sanitizeId(tc)});
        try writer.print("{s}: \"{s}\"\n", .{ sanitizeId(e.to), if (e.label.len > 0) e.label else e.kind });
    }
}

fn writeD2Node(n: scene.Node, indent: []const u8, writer: *std.Io.Writer) !void {
    const nid = sanitizeId(n.id);
    try writer.print("{s}{s}: \"{s}\" {{\n", .{ indent, nid, n.title });
    try writer.print("{s}  shape: class\n", .{indent});
    for (n.compartments) |comp| {
        for (comp.items, 0..) |item, idx| {
            try writer.print("{s}  m{d}: \"{s}\"\n", .{ indent, idx, item });
        }
    }
    try writer.print("{s}}}\n", .{indent});
}

fn isNodesSortedById(nodes: []const scene.Node) bool {
    if (nodes.len <= 1) return true;
    for (nodes[0 .. nodes.len - 1], nodes[1..]) |a, b| {
        if (std.mem.order(u8, a.id, b.id) == .gt) return false;
    }
    return true;
}

fn fullD2NodePath(s: *const scene.SceneIR, node_id: []const u8, nodes_sorted: bool) struct { cluster: ?[]const u8 } {
    if (nodes_sorted) {
        var lo: usize = 0;
        var hi: usize = s.nodes.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            switch (std.mem.order(u8, s.nodes[mid].id, node_id)) {
                .eq => return .{ .cluster = s.nodes[mid].cluster_id },
                .lt => lo = mid + 1,
                .gt => hi = mid,
            }
        }
        return .{ .cluster = null };
    }
    for (s.nodes) |n| {
        if (std.mem.eql(u8, n.id, node_id)) return .{ .cluster = n.cluster_id };
    }
    return .{ .cluster = null };
}

pub fn emitMermaid(s: *const scene.SceneIR, writer: *std.Io.Writer) !void {
    if (s.mode == .sequence) {
        try writer.writeAll("sequenceDiagram\n");
        for (s.nodes) |n| {
            try writer.print("  participant {s} as {s}\n", .{ sanitizeId(n.id), n.title });
        }
        for (s.edges) |e| {
            try writer.print("  {s}->>{s}: {s}\n", .{ sanitizeId(e.from), sanitizeId(e.to), if (e.label.len > 0) e.label else e.kind });
        }
        return;
    }

    try writer.writeAll("classDiagram\n");
    try writer.print("  direction {s}\n", .{s.direction.toStr()});
    for (s.nodes) |n| {
        try writer.print("  class {s}[\"{s}\"] {{\n", .{ sanitizeId(n.id), n.title });
        for (n.stereotypes) |st| try writer.print("    <<{s}>>\n", .{st});
        for (n.compartments) |comp| {
            for (comp.items) |item| try writer.print("    {s}\n", .{item});
        }
        try writer.writeAll("  }\n");
    }
    for (s.edges) |e| {
        const arrow = if (std.mem.eql(u8, e.kind, "implements")) "..|>" else if (std.mem.eql(u8, e.kind, "inherits")) "--|>" else if (std.mem.eql(u8, e.kind, "composes")) "*--" else "-->";
        try writer.print("  {s} {s} {s} : {s}\n", .{ sanitizeId(e.from), arrow, sanitizeId(e.to), if (e.label.len > 0) e.label else e.kind });
    }
}

pub fn emitPlantUml(s: *const scene.SceneIR, writer: *std.Io.Writer) !void {
    try writer.writeAll("@startuml\n");
    for (s.nodes) |n| {
        try writer.print("class \"{s}\" as {s} {{\n", .{ n.title, sanitizeId(n.id) });
        for (n.compartments) |comp| {
            for (comp.items) |item| try writer.print("  {s}\n", .{item});
        }
        try writer.writeAll("}\n");
    }
    for (s.edges) |e| {
        try writer.print("{s} --> {s} : {s}\n", .{ sanitizeId(e.from), sanitizeId(e.to), if (e.label.len > 0) e.label else e.kind });
    }
    try writer.writeAll("@enduml\n");
}

pub fn emitDot(s: *const scene.SceneIR, writer: *std.Io.Writer) !void {
    try writer.print("digraph \"{s}\" {{\n  rankdir={s};\n  node [shape=record];\n", .{ s.view_name, s.direction.toStr() });
    for (s.nodes) |n| {
        try writer.print("  {s} [label=\"{s}\"];\n", .{ sanitizeId(n.id), n.title });
    }
    for (s.edges) |e| {
        try writer.print("  {s} -> {s} [label=\"{s}\"];\n", .{ sanitizeId(e.from), sanitizeId(e.to), if (e.label.len > 0) e.label else e.kind });
    }
    try writer.writeAll("}\n");
}

fn sanitizeId(id: []const u8) []const u8 {
    // Scene IDs are `ent:<hex>` or `cluster:<path>`; D2/Mermaid/DOT safe prefix when colon-free,
    // so skip up to `:` when present, or return as-is if already clean.
    if (std.mem.indexOfScalar(u8, id, ':')) |idx| {
        return id[idx + 1 ..];
    }
    return id;
}
