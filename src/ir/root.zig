const std = @import("std");
const hash = @import("../sys/hash.zig");

pub const NULL_IDX: u32 = std.math.maxInt(u32);
pub const StringId = u32;
pub const NodeId = u32;
pub const MemberId = u32;
pub const EdgeId = u32;

pub const NodeKind = enum {
    workspace,
    package,
    directory,
    file,
    namespace,
    module,
    class,
    @"struct",
    interface,
    trait,
    enum_sum,
    function,
    type_alias,
    external_stub,

    pub fn isContainer(self: NodeKind) bool {
        return switch (self) {
            .workspace, .package, .directory, .file, .namespace, .module => true,
            else => false,
        };
    }

    pub fn isDeclaration(self: NodeKind) bool {
        return !self.isContainer();
    }

    pub fn stereotype(self: NodeKind) []const u8 {
        return switch (self) {
            .workspace => "workspace",
            .package => "package",
            .directory => "directory",
            .file => "file",
            .namespace => "namespace",
            .module => "module",
            .@"struct" => "struct",
            .interface => "interface",
            .trait => "trait",
            .enum_sum => "sum-type",
            .class => "class",
            .function => "function",
            .type_alias => "type-alias",
            .external_stub => "external",
        };
    }
};

pub const Visibility = enum(u8) {
    public = 0,
    package = 1,
    private = 2,

    pub fn symbol(self: Visibility) []const u8 {
        return switch (self) {
            .public => "+",
            .package => "~",
            .private => "-",
        };
    }
};

pub const MemberKind = enum(u8) {
    field = 0,
    method = 1,
    variant = 2,
    associated_type = 3,
    @"export" = 4,
};

pub const EdgeKind = enum(u8) {
    inherits = 0,
    implements = 1,
    composes = 2,
    aggregates = 3,
    associates = 4,
    depends_on = 5,
    calls = 6,
    sync = 7,
    async = 8,
    @"return" = 9,
    self_call = 10,
    re_exports = 11,

    pub fn toStr(self: EdgeKind) []const u8 {
        return @tagName(self);
    }
};

pub const ResolutionKind = enum(u8) {
    exact_lsp = 0,
    import_resolved = 1,
    scip = 2,
    syntactic_heuristic = 3,
    unresolved = 4,

    pub fn toStr(self: ResolutionKind) []const u8 {
        return @tagName(self);
    }
};

pub const SourceSpan = struct {
    file_node: NodeId = NULL_IDX,
    line: u32 = 0,
    col: u32 = 1,
    end_line: u32 = 0,
    end_col: u32 = 0,
};

pub const Node = struct {
    canonical_id: hash.Digest,
    kind: NodeKind,
    visibility: Visibility = .public,
    parent: NodeId = NULL_IDX,
    name: StringId,
    fqn: StringId,
    rel_path: StringId = NULL_IDX,
    content_hash: hash.Digest = @splat(0),
    stereotype: StringId = NULL_IDX,
    primary_span: SourceSpan = .{},
    member_start: u32 = 0,
    member_len: u32 = 0,
};

pub const MemberNode = struct {
    owner: NodeId,
    kind: MemberKind,
    visibility: Visibility,
    name: StringId,
    signature: StringId,
    type_ref: NodeId = NULL_IDX,
};

pub const EdgeNode = struct {
    canonical_id: hash.Digest,
    from: NodeId,
    to: NodeId,
    kind: EdgeKind,
    label: StringId,
    resolution: ResolutionKind,
    source_span: SourceSpan,
};

pub const StringPool = struct {
    arena: std.mem.Allocator,
    strings: std.ArrayList([]const u8) = .empty,
    index: std.StringHashMapUnmanaged(StringId) = .{},

    pub fn init(arena: std.mem.Allocator) StringPool {
        return .{ .arena = arena };
    }

    pub fn intern(self: *StringPool, s: []const u8) !StringId {
        if (self.index.get(s)) |id| return id;
        const duped = try self.arena.dupe(u8, s);
        const id: StringId = @intCast(self.strings.items.len);
        try self.strings.append(self.arena, duped);
        try self.index.put(self.arena, duped, id);
        return id;
    }

    pub fn get(self: *const StringPool, id: StringId) []const u8 {
        if (id == NULL_IDX or id >= self.strings.items.len) return "";
        return self.strings.items[id];
    }
};

/// Single-plane containment tree and relationship graph.
/// Every workspace, directory, file, inline module, and type declaration lives in one
/// `nodes` pool connected by `parent: NodeId`, with typed relationships in `edges`.
pub const SemanticGraph = struct {
    arena: std.mem.Allocator,
    strings: StringPool,
    nodes: std.ArrayList(Node) = .empty,
    node_index: std.AutoHashMapUnmanaged(hash.Digest, NodeId) = .empty,
    members: std.ArrayList(MemberNode) = .empty,
    edges: std.ArrayList(EdgeNode) = .empty,
    frozen: bool = false,

    pub fn init(arena: std.mem.Allocator) SemanticGraph {
        return .{
            .arena = arena,
            .strings = StringPool.init(arena),
        };
    }

    pub fn addContainer(
        self: *SemanticGraph,
        kind: NodeKind,
        parent: NodeId,
        name: []const u8,
        rel_path: []const u8,
        content_hash: hash.Digest,
    ) !NodeId {
        std.debug.assert(!self.frozen);
        const cid = hash.hashTagged("scope", &.{ rel_path, @tagName(kind) });
        if (self.node_index.get(cid)) |existing_id| {
            return existing_id;
        }
        const id: NodeId = @intCast(self.nodes.items.len);
        const path_id = try self.strings.intern(rel_path);
        try self.nodes.append(self.arena, .{
            .canonical_id = cid,
            .kind = kind,
            .visibility = .public,
            .parent = parent,
            .name = try self.strings.intern(name),
            .fqn = path_id,
            .rel_path = path_id,
            .content_hash = content_hash,
            .stereotype = try self.strings.intern(kind.stereotype()),
            .primary_span = .{ .file_node = if (kind == .file) id else NULL_IDX },
        });
        try self.node_index.put(self.arena, cid, id);
        return id;
    }

    pub fn upsertNode(
        self: *SemanticGraph,
        kind: NodeKind,
        visibility: Visibility,
        parent: NodeId,
        name: []const u8,
        fqn: []const u8,
        stereotype: []const u8,
        span: SourceSpan,
    ) !NodeId {
        std.debug.assert(!self.frozen);
        const cid = hash.hashTagged("ent", &.{ fqn, @tagName(kind) });

        // O(1) normalization: merge duplicate FQN + kind (e.g., Rust struct + inherent impl)
        if (self.node_index.get(cid)) |existing_id| {
            var node = &self.nodes.items[existing_id];
            if (@backingInt(visibility) < @backingInt(node.visibility)) {
                node.visibility = visibility;
            }
            return existing_id;
        }

        const inherited_rel_path: StringId = if (parent != NULL_IDX and parent < self.nodes.items.len)
            self.nodes.items[parent].rel_path
        else if (span.file_node != NULL_IDX and span.file_node < self.nodes.items.len)
            self.nodes.items[span.file_node].rel_path
        else
            NULL_IDX;

        const id: NodeId = @intCast(self.nodes.items.len);
        try self.nodes.append(self.arena, .{
            .canonical_id = cid,
            .kind = kind,
            .visibility = visibility,
            .parent = parent,
            .name = try self.strings.intern(name),
            .fqn = try self.strings.intern(fqn),
            .rel_path = inherited_rel_path,
            .stereotype = try self.strings.intern(stereotype),
            .primary_span = span,
        });
        try self.node_index.put(self.arena, cid, id);
        return id;
    }

    pub fn fileOf(self: *const SemanticGraph, id: NodeId) ?NodeId {
        var cur = id;
        var hops: usize = 0;
        while (cur != NULL_IDX and cur < self.nodes.items.len and hops < 64) : (hops += 1) {
            const node = self.nodes.items[cur];
            if (node.kind == .file) return cur;
            if (node.primary_span.file_node != NULL_IDX and node.primary_span.file_node < self.nodes.items.len) {
                return node.primary_span.file_node;
            }
            cur = node.parent;
        }
        return null;
    }

    pub fn relPathOf(self: *const SemanticGraph, id: NodeId) []const u8 {
        if (id == NULL_IDX or id >= self.nodes.items.len) return "";
        return self.strings.get(self.nodes.items[id].rel_path);
    }

    pub fn declarationCount(self: *const SemanticGraph) usize {
        var count: usize = 0;
        for (self.nodes.items) |n| {
            if (n.kind.isDeclaration()) count += 1;
        }
        return count;
    }

    pub fn addMember(
        self: *SemanticGraph,
        owner: NodeId,
        kind: MemberKind,
        visibility: Visibility,
        name: []const u8,
        signature: []const u8,
    ) !void {
        std.debug.assert(!self.frozen);
        try self.members.append(self.arena, .{
            .owner = owner,
            .kind = kind,
            .visibility = visibility,
            .name = try self.strings.intern(name),
            .signature = try self.strings.intern(signature),
        });
    }

    pub fn addEdge(
        self: *SemanticGraph,
        from: NodeId,
        to: NodeId,
        kind: EdgeKind,
        label: []const u8,
        resolution: ResolutionKind,
        span: SourceSpan,
    ) !void {
        std.debug.assert(!self.frozen);
        const from_cid = &self.nodes.items[from].canonical_id;
        const to_cid = &self.nodes.items[to].canonical_id;
        const cid = hash.hashTagged("edge", &.{ from_cid, to_cid, @tagName(kind), label });

        try self.edges.append(self.arena, .{
            .canonical_id = cid,
            .from = from,
            .to = to,
            .kind = kind,
            .label = try self.strings.intern(label),
            .resolution = resolution,
            .source_span = span,
        });
    }

    /// Deterministically sorts all Node, Member, and Edge pools by canonical identity,
    /// remaps all dense `u32` NodeId references, and freezes the graph as read-only.
    pub fn freeze(self: *SemanticGraph) !void {
        if (self.frozen) return;

        const n_nodes = self.nodes.items.len;
        if (n_nodes > 0) {
            const IndexedNode = struct {
                old_id: u32,
                node: Node,
            };
            var tmp = try self.arena.alloc(IndexedNode, n_nodes);
            for (self.nodes.items, 0..) |node, i| {
                tmp[i] = .{ .old_id = @intCast(i), .node = node };
            }

            std.mem.sort(IndexedNode, tmp, {}, struct {
                fn lessThan(_: void, a: IndexedNode, b: IndexedNode) bool {
                    return std.mem.order(u8, &a.node.canonical_id, &b.node.canonical_id) == .lt;
                }
            }.lessThan);

            var remap = try self.arena.alloc(u32, n_nodes);
            self.node_index.clearRetainingCapacity();
            for (tmp, 0..) |item, new_idx| {
                const new_id: NodeId = @intCast(new_idx);
                remap[item.old_id] = new_id;
                self.nodes.items[new_idx] = item.node;
                try self.node_index.put(self.arena, item.node.canonical_id, new_id);
            }

            for (self.nodes.items) |*node| {
                if (node.parent != NULL_IDX and node.parent < n_nodes) {
                    node.parent = remap[node.parent];
                }
                if (node.primary_span.file_node != NULL_IDX and node.primary_span.file_node < n_nodes) {
                    node.primary_span.file_node = remap[node.primary_span.file_node];
                }
            }
            for (self.members.items) |*mem| {
                if (mem.owner < n_nodes) mem.owner = remap[mem.owner];
                if (mem.type_ref != NULL_IDX and mem.type_ref < n_nodes) mem.type_ref = remap[mem.type_ref];
            }
            for (self.edges.items) |*edge| {
                if (edge.from < n_nodes) edge.from = remap[edge.from];
                if (edge.to < n_nodes) edge.to = remap[edge.to];
                if (edge.source_span.file_node != NULL_IDX and edge.source_span.file_node < n_nodes) {
                    edge.source_span.file_node = remap[edge.source_span.file_node];
                }
            }
        }

        const Ctx = struct { strings: *const StringPool };
        const ctx: Ctx = .{ .strings = &self.strings };

        std.mem.sort(MemberNode, self.members.items, ctx, struct {
            fn lessThan(c: Ctx, a: MemberNode, b: MemberNode) bool {
                if (a.owner != b.owner) return a.owner < b.owner;
                if (@backingInt(a.kind) != @backingInt(b.kind)) return @backingInt(a.kind) < @backingInt(b.kind);
                const ord_name = std.mem.order(u8, c.strings.get(a.name), c.strings.get(b.name));
                if (ord_name != .eq) return ord_name == .lt;
                return std.mem.order(u8, c.strings.get(a.signature), c.strings.get(b.signature)) == .lt;
            }
        }.lessThan);

        // Compute contiguous member ranges per node
        for (self.nodes.items) |*node| {
            node.member_start = 0;
            node.member_len = 0;
        }
        for (self.members.items, 0..) |mem, idx| {
            if (mem.owner < self.nodes.items.len) {
                var owner = &self.nodes.items[mem.owner];
                if (owner.member_len == 0) {
                    owner.member_start = @intCast(idx);
                }
                owner.member_len += 1;
            }
        }

        std.mem.sort(EdgeNode, self.edges.items, ctx, struct {
            fn lessThan(c: Ctx, a: EdgeNode, b: EdgeNode) bool {
                if (a.from != b.from) return a.from < b.from;
                if (a.to != b.to) return a.to < b.to;
                if (@backingInt(a.kind) != @backingInt(b.kind)) return @backingInt(a.kind) < @backingInt(b.kind);
                const ord_lbl = std.mem.order(u8, c.strings.get(a.label), c.strings.get(b.label));
                if (ord_lbl != .eq) return ord_lbl == .lt;
                if (a.source_span.file_node != b.source_span.file_node) return a.source_span.file_node < b.source_span.file_node;
                if (a.source_span.line != b.source_span.line) return a.source_span.line < b.source_span.line;
                return a.source_span.col < b.source_span.col;
            }
        }.lessThan);

        self.frozen = true;
    }
};

test "SemanticGraph freeze sorts single-plane nodes and remaps parent/member/edge indices" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var g = SemanticGraph.init(arena);
    const file_id = try g.addContainer(.file, NULL_IDX, "main.rs", "src/main.rs", @splat(0));

    const e_b = try g.upsertNode(.@"struct", .public, file_id, "Beta", "crate::Beta", "struct", .{ .file_node = file_id, .line = 10 });
    const e_a = try g.upsertNode(.trait, .public, file_id, "Alpha", "crate::Alpha", "trait", .{ .file_node = file_id, .line = 1 });

    // Merge duplicate node (e.g. inherent impl block)
    const e_b2 = try g.upsertNode(.@"struct", .public, file_id, "Beta", "crate::Beta", "struct", .{ .file_node = file_id, .line = 20 });
    try std.testing.expectEqual(e_b, e_b2);

    try g.addMember(e_b, .method, .public, "run", "run(&self) -> ()");
    try g.addEdge(e_b, e_a, .implements, "Alpha", .syntactic_heuristic, .{ .file_node = file_id, .line = 20 });

    try g.freeze();
    try std.testing.expect(g.frozen);
    try std.testing.expectEqual(@as(usize, 2), g.declarationCount());
    try std.testing.expectEqual(@as(usize, 1), g.edges.items.len);

    // Verify edge endpoints point to Beta -> Alpha after canonical sort
    const edge = g.edges.items[0];
    try std.testing.expectEqualStrings("Beta", g.strings.get(g.nodes.items[edge.from].name));
    try std.testing.expectEqualStrings("Alpha", g.strings.get(g.nodes.items[edge.to].name));
    try std.testing.expectEqualStrings("src/main.rs", g.relPathOf(edge.from));
}
