const std = @import("std");
const config = @import("../config/root.zig");
const hash = @import("../sys/hash.zig");
const json = @import("../sys/json.zig");
pub const diff = @import("diff.zig");

pub const schema_version = "0.1.0";

pub const ClusterKind = enum {
    folder,
    package,
    namespace,
    external_group,

    pub fn toStr(self: ClusterKind) []const u8 {
        return @tagName(self);
    }
};

pub const Cluster = struct {
    id: []const u8,
    parent_id: ?[]const u8 = null,
    label: []const u8,
    kind: ClusterKind = .folder,
};

pub const SourceRef = struct {
    path: []const u8,
    line: u32,
    col: u32 = 1,
    end_line: u32 = 0,
    end_col: u32 = 0,
};

pub const SourceEntry = struct {
    path: []const u8,
    content_hash: hash.PrefixedHex,
};

pub const CompartmentKind = enum {
    fields,
    methods,
    variants,
    exports,

    pub fn toStr(self: CompartmentKind) []const u8 {
        return @tagName(self);
    }
};

pub const Compartment = struct {
    kind: CompartmentKind,
    items: []const []const u8,
};

pub const Node = struct {
    id: []const u8,
    cluster_id: ?[]const u8 = null,
    title: []const u8,
    stereotypes: []const []const u8,
    source_ref: SourceRef,
    compartments: []const Compartment,
};

pub const Edge = struct {
    id: []const u8,
    from: []const u8,
    to: []const u8,
    kind: []const u8,
    label: []const u8 = "",
    multiplicity: []const u8 = "",
    seq: ?u32 = null,
    resolution: []const u8 = "syntactic_heuristic",
};

pub const SceneIR = struct {
    schema_version: []const u8 = schema_version,
    diagram_kind: []const u8 = "class",
    view_name: []const u8,
    mode: config.ViewMode,
    direction: config.Direction,
    config_hash: hash.PrefixedHex,
    content_hash: hash.PrefixedHex = undefined,
    finalized: bool = false,
    sources: []SourceEntry = &.{},
    clusters: []Cluster,
    nodes: []Node,
    edges: []Edge,

    /// Sorts sources, clusters, nodes, and edges canonically and computes `content_hash`.
    pub fn finalize(self: *SceneIR, allocator: std.mem.Allocator) !void {
        std.mem.sort(SourceEntry, self.sources, {}, struct {
            fn lt(_: void, a: SourceEntry, b: SourceEntry) bool {
                return std.mem.order(u8, a.path, b.path) == .lt;
            }
        }.lt);
        std.mem.sort(Cluster, self.clusters, {}, struct {
            fn lt(_: void, a: Cluster, b: Cluster) bool {
                return std.mem.order(u8, a.id, b.id) == .lt;
            }
        }.lt);
        std.mem.sort(Node, self.nodes, {}, struct {
            fn lt(_: void, a: Node, b: Node) bool {
                return std.mem.order(u8, a.id, b.id) == .lt;
            }
        }.lt);
        std.mem.sort(Edge, self.edges, {}, struct {
            fn lt(_: void, a: Edge, b: Edge) bool {
                if (a.seq != null and b.seq != null and a.seq.? != b.seq.?) {
                    return a.seq.? < b.seq.?;
                }
                return std.mem.order(u8, a.id, b.id) == .lt;
            }
        }.lt);

        var preimage: std.Io.Writer.Allocating = .init(allocator);
        defer preimage.deinit();
        try self.writeJsonBody(&preimage.writer, false);
        self.content_hash = hash.formatPrefixedHex(hash.hashBytes(preimage.written()));
        self.finalized = true;
    }

    pub fn serializeCanonical(self: *const SceneIR, writer: *std.Io.Writer) !void {
        if (!self.finalized) return error.SceneNotFinalized;
        try self.writeJsonBody(writer, true);
        try writer.writeByte('\n');
    }

    fn writeJsonBody(self: *const SceneIR, writer: *std.Io.Writer, include_content_hash: bool) !void {
        try writer.writeAll("{\n");
        try writer.writeAll("  \"clusters\": [");
        for (self.clusters, 0..) |c, i| {
            if (i > 0) try writer.writeByte(',');
            try writer.writeAll("\n    {\"id\": ");
            try json.writeEscapedString(writer, c.id);
            try writer.writeAll(", \"kind\": ");
            try json.writeEscapedString(writer, c.kind.toStr());
            try writer.writeAll(", \"label\": ");
            try json.writeEscapedString(writer, c.label);
            try writer.writeAll(", \"parent_id\": ");
            if (c.parent_id) |pid| {
                try json.writeEscapedString(writer, pid);
            } else {
                try writer.writeAll("null");
            }
            try writer.writeByte('}');
        }
        if (self.clusters.len > 0) try writer.writeAll("\n  ");
        try writer.writeAll("],\n");

        try writer.writeAll("  \"config_hash\": ");
        try json.writeEscapedString(writer, &self.config_hash);
        try writer.writeAll(",\n");

        if (include_content_hash) {
            try writer.writeAll("  \"content_hash\": ");
            try json.writeEscapedString(writer, &self.content_hash);
            try writer.writeAll(",\n");
        }

        try writer.writeAll("  \"diagram_kind\": ");
        try json.writeEscapedString(writer, self.diagram_kind);
        try writer.writeAll(",\n");

        try writer.writeAll("  \"direction\": ");
        try json.writeEscapedString(writer, self.direction.toStr());
        try writer.writeAll(",\n");

        try writer.writeAll("  \"edges\": [");
        for (self.edges, 0..) |e, i| {
            if (i > 0) try writer.writeByte(',');
            try writer.writeAll("\n    {\"from\": ");
            try json.writeEscapedString(writer, e.from);
            try writer.writeAll(", \"id\": ");
            try json.writeEscapedString(writer, e.id);
            try writer.writeAll(", \"kind\": ");
            try json.writeEscapedString(writer, e.kind);
            try writer.writeAll(", \"label\": ");
            try json.writeEscapedString(writer, e.label);
            try writer.writeAll(", \"multiplicity\": ");
            try json.writeEscapedString(writer, e.multiplicity);
            try writer.writeAll(", \"resolution\": ");
            try json.writeEscapedString(writer, e.resolution);
            if (e.seq) |s| {
                try writer.print(", \"seq\": {d}", .{s});
            }
            try writer.writeAll(", \"to\": ");
            try json.writeEscapedString(writer, e.to);
            try writer.writeByte('}');
        }
        if (self.edges.len > 0) try writer.writeAll("\n  ");
        try writer.writeAll("],\n");

        try writer.writeAll("  \"mode\": ");
        try json.writeEscapedString(writer, self.mode.toStr());
        try writer.writeAll(",\n");

        try writer.writeAll("  \"nodes\": [");
        for (self.nodes, 0..) |n, i| {
            if (i > 0) try writer.writeByte(',');
            try writer.writeAll("\n    {\"cluster_id\": ");
            if (n.cluster_id) |cid| {
                try json.writeEscapedString(writer, cid);
            } else {
                try writer.writeAll("null");
            }
            try writer.writeAll(", \"compartments\": [");
            for (n.compartments, 0..) |comp, ci| {
                if (ci > 0) try writer.writeAll(", ");
                try writer.writeAll("{\"items\": [");
                for (comp.items, 0..) |item, ii| {
                    if (ii > 0) try writer.writeAll(", ");
                    try json.writeEscapedString(writer, item);
                }
                try writer.writeAll("], \"kind\": ");
                try json.writeEscapedString(writer, comp.kind.toStr());
                try writer.writeByte('}');
            }
            try writer.writeAll("], \"id\": ");
            try json.writeEscapedString(writer, n.id);
            const eff_end_line = if (n.source_ref.end_line > 0) n.source_ref.end_line else n.source_ref.line;
            const eff_end_col = if (n.source_ref.end_col > 0) n.source_ref.end_col else n.source_ref.col;
            try writer.writeAll(", \"source_ref\": {\"col\": ");
            try writer.print("{d}", .{n.source_ref.col});
            try writer.writeAll(", \"end_col\": ");
            try writer.print("{d}", .{eff_end_col});
            try writer.writeAll(", \"end_line\": ");
            try writer.print("{d}", .{eff_end_line});
            try writer.writeAll(", \"line\": ");
            try writer.print("{d}", .{n.source_ref.line});
            try writer.writeAll(", \"path\": ");
            try json.writeEscapedString(writer, n.source_ref.path);
            try writer.writeAll("}, \"stereotypes\": [");
            for (n.stereotypes, 0..) |st, si| {
                if (si > 0) try writer.writeAll(", ");
                try json.writeEscapedString(writer, st);
            }
            try writer.writeAll("], \"title\": ");
            try json.writeEscapedString(writer, n.title);
            try writer.writeByte('}');
        }
        if (self.nodes.len > 0) try writer.writeAll("\n  ");
        try writer.writeAll("],\n");

        try writer.writeAll("  \"schema_version\": ");
        try json.writeEscapedString(writer, self.schema_version);
        try writer.writeAll(",\n");

        try writer.writeAll("  \"sources\": {");
        for (self.sources, 0..) |s, si| {
            if (si > 0) try writer.writeByte(',');
            try writer.writeAll("\n    ");
            try json.writeEscapedString(writer, s.path);
            try writer.writeAll(": ");
            try json.writeEscapedString(writer, &s.content_hash);
        }
        if (self.sources.len > 0) try writer.writeAll("\n  ");
        try writer.writeAll("},\n");

        try writer.writeAll("  \"view_name\": ");
        try json.writeEscapedString(writer, self.view_name);
        try writer.writeAll("\n}");
    }
};

test "SceneIR finalize computes deterministic content_hash and canonical JSON" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var clusters = [_]Cluster{.{ .id = "cluster:src", .label = "src", .kind = .folder }};
    var nodes = [_]Node{.{
        .id = "ent:1",
        .cluster_id = "cluster:src",
        .title = "Engine",
        .stereotypes = &.{"struct"},
        .source_ref = .{ .path = "src/engine.rs", .line = 1 },
        .compartments = &.{},
    }};
    var scene_ir: SceneIR = .{
        .view_name = "core_domain_uml",
        .mode = .clustered,
        .direction = .TB,
        .config_hash = hash.formatPrefixedHex(hash.hashBytes("cfg")),
        .clusters = &clusters,
        .nodes = &nodes,
        .edges = &.{},
    };
    try scene_ir.finalize(arena);

    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    try scene_ir.serializeCanonical(&aw.writer);

    try std.testing.expect(std.mem.indexOf(u8, aw.written(), "\"schema_version\": \"0.1.0\"") != null);
    try std.testing.expect(std.mem.startsWith(u8, &scene_ir.content_hash, "blake3:"));
}

test "SceneIR serializeCanonical rejects unfinalized scene" {
    var scene_ir: SceneIR = .{
        .view_name = "v",
        .mode = .flat,
        .direction = .TB,
        .config_hash = hash.formatPrefixedHex(hash.hashBytes("cfg")),
        .clusters = &.{},
        .nodes = &.{},
        .edges = &.{},
    };
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    try std.testing.expectError(error.SceneNotFinalized, scene_ir.serializeCanonical(&aw.writer));
}
