const std = @import("std");
const Io = std.Io;
const workspace = @import("../workspace/root.zig");
const cache = @import("../workspace/cache.zig");
const ir = @import("../ir/root.zig");
const config = @import("../config/root.zig");
const treesitter = @import("treesitter.zig");
pub const l1_cache = @import("l1_cache.zig");

pub const UnresolvedRef = struct {
    req_id: u32,
    file_node: ir.NodeId,
    line: u32,
    col: u32,
    from_node: ir.NodeId,
    kind: ir.EdgeKind,
    raw_target: []const u8,
};

pub const ExtractResult = struct {
    unresolved: []UnresolvedRef,
};

/// Tier 1 structural skeleton extractor + Tier 1.5 offline import & scope graph resolver.
/// Runs with per-file `parse_scratch_arena` reset so peak RSS stays bounded.
pub fn extractWorkspace(
    ir_graph: *ir.SemanticGraph,
    files: []const workspace.FileEntry,
    cfg: config.Config,
    gpa: std.mem.Allocator,
) !ExtractResult {
    var scratch_state: std.heap.ArenaAllocator = .init(gpa);
    defer scratch_state.deinit();

    var unresolved: std.ArrayList(UnresolvedRef) = .empty;
    var req_id: u32 = 0;

    // Single-plane containment root
    const ws_node = try ir_graph.addContainer(.workspace, ir.NULL_IDX, cfg.project_name, ".", @splat(0));

    for (files) |file| {
        _ = scratch_state.reset(.retain_capacity);
        const scratch = scratch_state.allocator();

        const file_node = try ir_graph.addContainer(
            .file,
            ws_node,
            std.fs.path.basename(file.rel_path),
            file.rel_path,
            file.content_hash,
        );

        // Tier 1 primary path: Tree-sitter grammar pack (static or CODEMAP_GRAMMAR_DIR)
        if (try treesitter.tryExtractFile(ir_graph, file_node, file, &unresolved, &req_id, scratch)) {
            continue;
        }

        // Tier 1 native fallback (Zig uses std.zig.Ast; other languages use structural extractors)
        switch (file.language) {
            .rust => try extractRustFile(ir_graph, file_node, file, &unresolved, &req_id, scratch),
            .go => try extractGoFile(ir_graph, file_node, file, &unresolved, &req_id, scratch),
            .typescript => try extractTsFile(ir_graph, file_node, file, &unresolved, &req_id, scratch),
            .zig => try extractZigFile(ir_graph, file_node, file, &unresolved, &req_id, scratch),
            .python => try extractPythonFile(ir_graph, file_node, file, &unresolved, &req_id, scratch),
            .java => try extractJavaFile(ir_graph, file_node, file, &unresolved, &req_id, scratch),
            .cpp => try extractCppFile(ir_graph, file_node, file, &unresolved, &req_id, scratch),
            .unknown => {},
        }
    }

    const remaining = try resolveLocalTargets(ir_graph, unresolved.items, ir_graph.arena);
    return .{ .unresolved = remaining };
}

/// Lock-free `-j N` parallel Tier 1 extractor. Each worker parses into its own
/// pre-indexed `results[file_id]` slot with a thread-local arena, then a single
/// deterministic barrier merges slots `0..F` in canonical order and runs Tier 1.5 resolution.
pub fn extractWorkspaceParallel(
    ir_graph: *ir.SemanticGraph,
    files: []const workspace.FileEntry,
    cfg: config.Config,
    gpa: std.mem.Allocator,
    thread_count: u32,
) !ExtractResult {
    return extractWorkspaceCached(ir_graph, files, cfg, gpa, null, thread_count);
}

/// L1-cached, lock-free `-j N` parallel Tier 1 extractor.
/// When `io_opt` is non-null, checks `.codemap/cache/l1/<l1_cache_key>.bin` per file
/// before parsing and atomically writes misses back to L1 cache.
pub fn extractWorkspaceCached(
    ir_graph: *ir.SemanticGraph,
    files: []const workspace.FileEntry,
    cfg: config.Config,
    gpa: std.mem.Allocator,
    io_opt: ?Io,
    thread_count: u32,
) !ExtractResult {
    if (io_opt == null and (thread_count <= 1 or files.len <= 1)) {
        return extractWorkspace(ir_graph, files, cfg, gpa);
    }

    const Slot = struct {
        arena: std.heap.ArenaAllocator,
        graph: ir.SemanticGraph,
        unresolved: []UnresolvedRef,
        err: ?anyerror = null,
    };

    const slots = try gpa.alloc(Slot, files.len);
    defer {
        for (slots) |*s| s.arena.deinit();
        gpa.free(slots);
    }
    for (slots) |*s| {
        s.* = .{
            .arena = std.heap.ArenaAllocator.init(gpa),
            .graph = undefined,
            .unresolved = &.{},
        };
        s.graph = ir.SemanticGraph.init(s.arena.allocator());
    }

    var next_idx = std.atomic.Value(usize).init(0);
    const n_workers: usize = @min(@as(usize, thread_count), files.len);

    const WorkerCtx = struct {
        files: []const workspace.FileEntry,
        cfg: config.Config,
        slots: []Slot,
        next_idx: *std.atomic.Value(usize),
        gpa: std.mem.Allocator,
        io_opt: ?Io,

        fn run(ctx: *@This()) void {
            while (true) {
                const idx = ctx.next_idx.fetchAdd(1, .monotonic);
                if (idx >= ctx.files.len) break;
                const file = ctx.files[idx];
                const slot = &ctx.slots[idx];
                const s_alloc = slot.arena.allocator();

                if (ctx.io_opt) |io| {
                    if (cache.get(s_alloc, io, ctx.cfg.project_root, .l1, file.l1_cache_key)) |cached_bytes| {
                        const ws_n = slot.graph.addContainer(.workspace, ir.NULL_IDX, ctx.cfg.project_name, ".", @splat(0)) catch |e| {
                            slot.err = e;
                            return;
                        };
                        const f_n = slot.graph.addContainer(.file, ws_n, std.fs.path.basename(file.rel_path), file.rel_path, file.content_hash) catch |e| {
                            slot.err = e;
                            return;
                        };
                        var refs: std.ArrayList(UnresolvedRef) = .empty;
                        var req_id_local: u32 = 0;
                        const ok = l1_cache.decodeInto(cached_bytes, &slot.graph, f_n, &refs, &req_id_local, s_alloc) catch false;
                        if (ok) {
                            slot.unresolved = refs.toOwnedSlice(s_alloc) catch |e| {
                                slot.err = e;
                                return;
                            };
                            continue;
                        }
                        // Corrupt L1 entry: reset slot graph and fall through to fresh extract
                        slot.graph = ir.SemanticGraph.init(s_alloc);
                    }
                }

                const single = [_]workspace.FileEntry{file};
                const res = extractWorkspace(&slot.graph, &single, ctx.cfg, ctx.gpa) catch |e| {
                    slot.err = e;
                    return;
                };
                slot.unresolved = res.unresolved;

                if (ctx.io_opt) |io| {
                    if (l1_cache.encode(s_alloc, &slot.graph, res.unresolved)) |encoded| {
                        cache.putAtomic(s_alloc, io, ctx.cfg.project_root, .l1, file.l1_cache_key, encoded) catch {};
                    } else |_| {}
                }
            }
        }
    };

    var ctx: WorkerCtx = .{
        .files = files,
        .cfg = cfg,
        .slots = slots,
        .next_idx = &next_idx,
        .gpa = gpa,
        .io_opt = io_opt,
    };

    const threads = try gpa.alloc(std.Thread, n_workers);
    defer gpa.free(threads);
    var spawned: usize = 0;
    errdefer for (threads[0..spawned]) |t| t.join();

    while (spawned < n_workers) : (spawned += 1) {
        threads[spawned] = try std.Thread.spawn(.{}, WorkerCtx.run, .{&ctx});
    }
    for (threads[0..spawned]) |t| t.join();

    for (slots) |s| {
        if (s.err) |e| return e;
    }

    // Single-thread canonical barrier: merge slots 0..F in deterministic order
    const ws_node = try ir_graph.addContainer(.workspace, ir.NULL_IDX, cfg.project_name, ".", @splat(0));
    var all_unresolved: std.ArrayList(UnresolvedRef) = .empty;
    var req_id: u32 = 0;

    for (slots, 0..) |*s, f_idx| {
        const file = files[f_idx];
        const file_node = try ir_graph.addContainer(
            .file,
            ws_node,
            std.fs.path.basename(file.rel_path),
            file.rel_path,
            file.content_hash,
        );

        var node_map = try gpa.alloc(ir.NodeId, s.graph.nodes.items.len);
        defer gpa.free(node_map);
        @memset(node_map, ir.NULL_IDX);

        for (s.graph.nodes.items, 0..) |node, ni| {
            if (node.kind == .workspace) {
                node_map[ni] = ws_node;
            } else if (node.kind == .file) {
                node_map[ni] = file_node;
            } else {
                const new_nid = try ir_graph.upsertNode(
                    node.kind,
                    node.visibility,
                    file_node,
                    s.graph.strings.get(node.name),
                    s.graph.strings.get(node.fqn),
                    s.graph.strings.get(node.stereotype),
                    .{
                        .file_node = file_node,
                        .line = node.primary_span.line,
                        .col = node.primary_span.col,
                        .end_line = node.primary_span.end_line,
                        .end_col = node.primary_span.end_col,
                    },
                );
                node_map[ni] = new_nid;
            }
        }
        for (s.graph.members.items) |mem| {
            if (node_map[mem.owner] == ir.NULL_IDX) continue;
            try ir_graph.addMember(
                node_map[mem.owner],
                mem.kind,
                mem.visibility,
                s.graph.strings.get(mem.name),
                s.graph.strings.get(mem.signature),
            );
        }
        for (s.graph.edges.items) |edge| {
            if (node_map[edge.from] == ir.NULL_IDX or node_map[edge.to] == ir.NULL_IDX) continue;
            try ir_graph.addEdge(
                node_map[edge.from],
                node_map[edge.to],
                edge.kind,
                s.graph.strings.get(edge.label),
                edge.resolution,
                .{ .file_node = file_node, .line = edge.source_span.line, .col = edge.source_span.col },
            );
        }
        for (s.unresolved) |u| {
            if (node_map[u.from_node] == ir.NULL_IDX) continue;
            try all_unresolved.append(ir_graph.arena, .{
                .req_id = req_id,
                .file_node = file_node,
                .line = u.line,
                .col = u.col,
                .from_node = node_map[u.from_node],
                .kind = u.kind,
                .raw_target = try ir_graph.arena.dupe(u8, u.raw_target),
            });
            req_id += 1;
        }
    }

    const remaining = try resolveLocalTargets(ir_graph, all_unresolved.items, ir_graph.arena);
    return .{ .unresolved = remaining };
}

fn extractRustFile(
    g: *ir.SemanticGraph,
    file_node: ir.NodeId,
    file: workspace.FileEntry,
    unresolved: *std.ArrayList(UnresolvedRef),
    req_id: *u32,
    scratch: std.mem.Allocator,
) !void {
    _ = scratch;
    var current_owner: ?ir.NodeId = null;
    var brace_depth: i32 = 0;
    var owner_depth: i32 = 0;

    var lines = std.mem.splitScalar(u8, file.bytes, '\n');
    var line_no: u32 = 1;
    while (lines.next()) |raw| : (line_no += 1) {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or std.mem.startsWith(u8, line, "//")) continue;

        const is_pub = std.mem.startsWith(u8, line, "pub ");
        const vis: ir.Visibility = if (is_pub) .public else .private;
        const body = if (is_pub) std.mem.trimStart(u8, line[4..], " \t") else line;

        if (std.mem.startsWith(u8, body, "struct ")) {
            const name = extractIdent(body["struct ".len..]);
            if (name.len > 0) {
                const fqn = try std.fmt.allocPrint(g.arena, "{s}::{s}", .{ moduleStem(file.rel_path), name });
                current_owner = try g.upsertNode(.@"struct", vis, file_node, name, fqn, "struct", .{ .file_node = file_node, .line = line_no });
                owner_depth = brace_depth;
            }
        } else if (std.mem.startsWith(u8, body, "enum ")) {
            const name = extractIdent(body["enum ".len..]);
            if (name.len > 0) {
                const fqn = try std.fmt.allocPrint(g.arena, "{s}::{s}", .{ moduleStem(file.rel_path), name });
                current_owner = try g.upsertNode(.enum_sum, vis, file_node, name, fqn, "sum-type", .{ .file_node = file_node, .line = line_no });
                owner_depth = brace_depth;
            }
        } else if (std.mem.startsWith(u8, body, "trait ")) {
            const name = extractIdent(body["trait ".len..]);
            if (name.len > 0) {
                const fqn = try std.fmt.allocPrint(g.arena, "{s}::{s}", .{ moduleStem(file.rel_path), name });
                current_owner = try g.upsertNode(.trait, vis, file_node, name, fqn, "trait", .{ .file_node = file_node, .line = line_no });
                owner_depth = brace_depth;
            }
        } else if (std.mem.startsWith(u8, body, "impl ")) {
            if (std.mem.indexOf(u8, body, " for ")) |for_idx| {
                const trait_name = extractIdent(std.mem.trim(u8, body["impl ".len..for_idx], " \t"));
                const target_name = extractIdent(std.mem.trim(u8, body[for_idx + 5 ..], " \t"));
                if (target_name.len > 0) {
                    const fqn = try std.fmt.allocPrint(g.arena, "{s}::{s}", .{ moduleStem(file.rel_path), target_name });
                    const owner = try g.upsertNode(.@"struct", .public, file_node, target_name, fqn, "struct", .{ .file_node = file_node, .line = line_no });
                    current_owner = owner;
                    owner_depth = brace_depth;
                    if (trait_name.len > 0) {
                        try unresolved.append(g.arena, .{
                            .req_id = req_id.*,
                            .file_node = file_node,
                            .line = line_no,
                            .col = 1,
                            .from_node = owner,
                            .kind = .implements,
                            .raw_target = try g.arena.dupe(u8, trait_name),
                        });
                        req_id.* += 1;
                    }
                }
            } else {
                const target_name = extractIdent(body["impl ".len..]);
                if (target_name.len > 0) {
                    const fqn = try std.fmt.allocPrint(g.arena, "{s}::{s}", .{ moduleStem(file.rel_path), target_name });
                    current_owner = try g.upsertNode(.@"struct", .public, file_node, target_name, fqn, "struct", .{ .file_node = file_node, .line = line_no });
                    owner_depth = brace_depth;
                }
            }
        } else if (current_owner) |owner| {
            if (brace_depth > owner_depth) {
                if (std.mem.startsWith(u8, body, "fn ")) {
                    const m_name = extractIdent(body["fn ".len..]);
                    if (m_name.len > 0) {
                        try g.addMember(owner, .method, vis, m_name, body);
                    }
                } else if (std.mem.indexOfScalar(u8, body, ':')) |colon_idx| {
                    const f_name = extractIdent(body[0..colon_idx]);
                    const f_type = extractIdent(std.mem.trimStart(u8, body[colon_idx + 1 ..], " \t"));
                    if (f_name.len > 0 and !std.mem.startsWith(u8, body, "fn ")) {
                        try g.addMember(owner, .field, vis, f_name, std.mem.trimEnd(u8, body, ","));
                        if (f_type.len > 0 and isUpperStart(f_type)) {
                            try unresolved.append(g.arena, .{
                                .req_id = req_id.*,
                                .file_node = file_node,
                                .line = line_no,
                                .col = 1,
                                .from_node = owner,
                                .kind = .composes,
                                .raw_target = try g.arena.dupe(u8, f_type),
                            });
                            req_id.* += 1;
                        }
                    }
                }
            }
        }

        brace_depth += countBraces(line);
        if (current_owner) |owner| {
            if (brace_depth <= owner_depth) {
                if (g.nodes.items[owner].primary_span.end_line == 0) {
                    g.nodes.items[owner].primary_span.end_line = line_no;
                }
                current_owner = null;
            }
        }
    }
}

fn extractGoFile(
    g: *ir.SemanticGraph,
    file_node: ir.NodeId,
    file: workspace.FileEntry,
    unresolved: *std.ArrayList(UnresolvedRef),
    req_id: *u32,
    scratch: std.mem.Allocator,
) !void {
    _ = scratch;
    var current_owner: ?ir.NodeId = null;
    var brace_depth: i32 = 0;
    var owner_depth: i32 = 0;

    var lines = std.mem.splitScalar(u8, file.bytes, '\n');
    var line_no: u32 = 1;
    while (lines.next()) |raw| : (line_no += 1) {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or std.mem.startsWith(u8, line, "//")) continue;

        if (std.mem.startsWith(u8, line, "type ")) {
            const rest = std.mem.trimStart(u8, line["type ".len..], " \t");
            const name = extractIdent(rest);
            if (name.len > 0) {
                const vis: ir.Visibility = if (isUpperStart(name)) .public else .package;
                const fqn = try std.fmt.allocPrint(g.arena, "{s}.{s}", .{ moduleStem(file.rel_path), name });
                if (std.mem.indexOf(u8, rest, " struct ") != null or std.mem.endsWith(u8, rest, " struct {")) {
                    current_owner = try g.upsertNode(.@"struct", vis, file_node, name, fqn, "struct", .{ .file_node = file_node, .line = line_no });
                    owner_depth = brace_depth;
                } else if (std.mem.indexOf(u8, rest, " interface ") != null or std.mem.endsWith(u8, rest, " interface {")) {
                    current_owner = try g.upsertNode(.interface, vis, file_node, name, fqn, "interface", .{ .file_node = file_node, .line = line_no });
                    owner_depth = brace_depth;
                }
            }
        } else if (std.mem.startsWith(u8, line, "func (")) {
            if (std.mem.indexOfScalar(u8, line, ')')) |close_paren| {
                const recv = line["func (".len..close_paren];
                const after_star = std.mem.lastIndexOfScalar(u8, recv, '*') orelse std.mem.lastIndexOfScalar(u8, recv, ' ');
                const type_name = if (after_star) |idx| extractIdent(recv[idx + 1 ..]) else extractIdent(recv);
                const m_name = extractIdent(std.mem.trimStart(u8, line[close_paren + 1 ..], " \t"));
                if (type_name.len > 0 and m_name.len > 0) {
                    const vis: ir.Visibility = if (isUpperStart(m_name)) .public else .package;
                    const fqn = try std.fmt.allocPrint(g.arena, "{s}.{s}", .{ moduleStem(file.rel_path), type_name });
                    const owner = try g.upsertNode(.@"struct", .public, file_node, type_name, fqn, "struct", .{ .file_node = file_node, .line = line_no });
                    try g.addMember(owner, .method, vis, m_name, line);
                }
            }
        } else if (current_owner) |owner| {
            if (brace_depth > owner_depth and !std.mem.startsWith(u8, line, "}")) {
                var tok = std.mem.tokenizeAny(u8, line, " \t");
                if (tok.next()) |f_name| {
                    if (tok.next()) |f_type| {
                        const clean_type = extractIdent(std.mem.trimStart(u8, f_type, "*[]"));
                        const vis: ir.Visibility = if (isUpperStart(f_name)) .public else .package;
                        try g.addMember(owner, .field, vis, f_name, line);
                        if (clean_type.len > 0 and isUpperStart(clean_type)) {
                            try unresolved.append(g.arena, .{
                                .req_id = req_id.*,
                                .file_node = file_node,
                                .line = line_no,
                                .col = 1,
                                .from_node = owner,
                                .kind = .associates,
                                .raw_target = try g.arena.dupe(u8, clean_type),
                            });
                            req_id.* += 1;
                        }
                    }
                }
            }
        }

        brace_depth += countBraces(line);
        if (current_owner) |owner| {
            if (brace_depth <= owner_depth) {
                g.nodes.items[owner].primary_span.end_line = line_no;
                current_owner = null;
            }
        }
    }
}

fn extractTsFile(
    g: *ir.SemanticGraph,
    file_node: ir.NodeId,
    file: workspace.FileEntry,
    unresolved: *std.ArrayList(UnresolvedRef),
    req_id: *u32,
    scratch: std.mem.Allocator,
) !void {
    var symbol_imports: std.StringHashMapUnmanaged([]const u8) = .{};
    var current_owner: ?ir.NodeId = null;
    var brace_depth: i32 = 0;
    var owner_depth: i32 = 0;

    var lines = std.mem.splitScalar(u8, file.bytes, '\n');
    var line_no: u32 = 1;
    while (lines.next()) |raw| : (line_no += 1) {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or std.mem.startsWith(u8, line, "//")) continue;

        if (std.mem.startsWith(u8, line, "import ")) {
            if (std.mem.indexOf(u8, line, " from ")) |from_idx| {
                const spec = extractQuotedPath(line[from_idx + 6 ..]);
                if (spec.len > 0 and std.mem.startsWith(u8, spec, ".")) {
                    const resolved_path = try resolveRelativeImportPath(scratch, file.rel_path, spec, ".ts");
                    if (std.mem.indexOfScalar(u8, line[0..from_idx], '{')) |lb| {
                        if (std.mem.indexOfScalarPos(u8, line[0..from_idx], lb + 1, '}')) |rb| {
                            var it = std.mem.splitScalar(u8, line[lb + 1 .. rb], ',');
                            while (it.next()) |item| {
                                const clean = std.mem.trim(u8, item, " \t");
                                if (clean.len == 0) continue;
                                if (std.mem.indexOf(u8, clean, " as ")) |as_idx| {
                                    const orig = extractIdent(clean[0..as_idx]);
                                    const alias = extractIdent(clean[as_idx + 4 ..]);
                                    if (alias.len > 0 and orig.len > 0) {
                                        const target = try std.fmt.allocPrint(scratch, "{s}::{s}", .{ resolved_path, orig });
                                        try symbol_imports.put(scratch, alias, target);
                                    }
                                } else {
                                    const sym = extractIdent(clean);
                                    if (sym.len > 0) {
                                        const target = try std.fmt.allocPrint(scratch, "{s}::{s}", .{ resolved_path, sym });
                                        try symbol_imports.put(scratch, sym, target);
                                    }
                                }
                            }
                        }
                    }
                }
            }
            continue;
        }

        const is_export = std.mem.startsWith(u8, line, "export ");
        const vis: ir.Visibility = if (is_export) .public else .private;
        const body = if (is_export) std.mem.trimStart(u8, line["export ".len..], " \t") else line;

        if (std.mem.startsWith(u8, body, "class ")) {
            const rest = body["class ".len..];
            const name = extractIdent(rest);
            if (name.len > 0) {
                const fqn = try std.fmt.allocPrint(g.arena, "{s}.{s}", .{ moduleStem(file.rel_path), name });
                const owner = try g.upsertNode(.class, vis, file_node, name, fqn, "class", .{ .file_node = file_node, .line = line_no });
                current_owner = owner;
                owner_depth = brace_depth;

                if (std.mem.indexOf(u8, rest, " extends ")) |ext_idx| {
                    const base = extractIdent(rest[ext_idx + " extends ".len ..]);
                    if (base.len > 0) {
                        const target = symbol_imports.get(base) orelse base;
                        try unresolved.append(g.arena, .{
                            .req_id = req_id.*,
                            .file_node = file_node,
                            .line = line_no,
                            .col = 1,
                            .from_node = owner,
                            .kind = .inherits,
                            .raw_target = try g.arena.dupe(u8, target),
                        });
                        req_id.* += 1;
                    }
                }
                if (std.mem.indexOf(u8, rest, " implements ")) |imp_idx| {
                    const iface = extractIdent(rest[imp_idx + " implements ".len ..]);
                    if (iface.len > 0) {
                        const target = symbol_imports.get(iface) orelse iface;
                        try unresolved.append(g.arena, .{
                            .req_id = req_id.*,
                            .file_node = file_node,
                            .line = line_no,
                            .col = 1,
                            .from_node = owner,
                            .kind = .implements,
                            .raw_target = try g.arena.dupe(u8, target),
                        });
                        req_id.* += 1;
                    }
                }
            }
        } else if (std.mem.startsWith(u8, body, "interface ")) {
            const rest = body["interface ".len..];
            const name = extractIdent(rest);
            if (name.len > 0) {
                const fqn = try std.fmt.allocPrint(g.arena, "{s}.{s}", .{ moduleStem(file.rel_path), name });
                const owner = try g.upsertNode(.interface, vis, file_node, name, fqn, "interface", .{ .file_node = file_node, .line = line_no });
                current_owner = owner;
                owner_depth = brace_depth;

                if (std.mem.indexOf(u8, rest, " extends ")) |ext_idx| {
                    const base = extractIdent(rest[ext_idx + " extends ".len ..]);
                    if (base.len > 0) {
                        const target = symbol_imports.get(base) orelse base;
                        try unresolved.append(g.arena, .{
                            .req_id = req_id.*,
                            .file_node = file_node,
                            .line = line_no,
                            .col = 1,
                            .from_node = owner,
                            .kind = .inherits,
                            .raw_target = try g.arena.dupe(u8, target),
                        });
                        req_id.* += 1;
                    }
                }
            }
        } else if (current_owner) |owner| {
            if (brace_depth > owner_depth and !std.mem.startsWith(u8, body, "}")) {
                const is_priv = std.mem.startsWith(u8, body, "private ");
                const m_vis: ir.Visibility = if (is_priv) .private else .public;
                if (std.mem.indexOfScalar(u8, body, '(')) |lp| {
                    const m_name = extractIdentBefore(body[0..lp]);
                    if (m_name.len > 0 and !std.mem.eql(u8, m_name, "if") and !std.mem.eql(u8, m_name, "for") and !std.mem.eql(u8, m_name, "while")) {
                        try g.addMember(owner, .method, m_vis, m_name, std.mem.trimEnd(u8, body, " {"));
                    }
                } else if (std.mem.indexOfScalar(u8, body, ':')) |colon| {
                    const f_name = extractIdentBefore(body[0..colon]);
                    const f_type = extractIdent(std.mem.trimStart(u8, body[colon + 1 ..], " \t"));
                    if (f_name.len > 0) {
                        try g.addMember(owner, .field, m_vis, f_name, std.mem.trimEnd(u8, body, ";"));
                        if (f_type.len > 0 and isUpperStart(f_type)) {
                            const target = symbol_imports.get(f_type) orelse f_type;
                            try unresolved.append(g.arena, .{
                                .req_id = req_id.*,
                                .file_node = file_node,
                                .line = line_no,
                                .col = 1,
                                .from_node = owner,
                                .kind = .associates,
                                .raw_target = try g.arena.dupe(u8, target),
                            });
                            req_id.* += 1;
                        }
                    }
                }
            }
        }

        brace_depth += countBraces(line);
        if (current_owner) |owner| {
            if (brace_depth <= owner_depth) {
                g.nodes.items[owner].primary_span.end_line = line_no;
                current_owner = null;
            }
        }
    }
}

fn extractZigFile(
    g: *ir.SemanticGraph,
    file_node: ir.NodeId,
    file: workspace.FileEntry,
    unresolved: *std.ArrayList(UnresolvedRef),
    req_id: *u32,
    scratch: std.mem.Allocator,
) !void {
    const src_z = try scratch.allocSentinel(u8, file.bytes.len, 0);
    @memcpy(src_z, file.bytes);
    var ast = try std.zig.Ast.parse(scratch, src_z, .{});
    defer ast.deinit(scratch);

    var imports: std.StringHashMapUnmanaged([]const u8) = .{};

    // Pass 1: collect top-level `const alias = @import("...zig")` bindings
    for (ast.rootDecls()) |decl| {
        const vd = ast.fullVarDecl(decl) orelse continue;
        const init_node = vd.ast.init_node.unwrap() orelse continue;
        const init_src = std.mem.trim(u8, ast.getNodeSource(init_node), " \t\r\n");
        if (std.mem.startsWith(u8, init_src, "@import(")) {
            const name_tok = vd.ast.mut_token + 1;
            const alias = ast.tokenSlice(name_tok);
            const spec = extractQuotedPath(init_src["@import(".len..]);
            if (alias.len > 0 and spec.len > 0 and std.mem.endsWith(u8, spec, ".zig")) {
                const resolved = try resolveRelativeImportPath(scratch, file.rel_path, spec, "");
                try imports.put(scratch, alias, resolved);
            }
        }
    }

    // Pass 2: extract top-level container declarations (`struct`, `enum`, `union`, `opaque`)
    for (ast.rootDecls()) |decl| {
        const vd = ast.fullVarDecl(decl) orelse continue;
        const init_node = vd.ast.init_node.unwrap() orelse continue;
        var container_buf: [2]std.zig.Ast.Node.Index = undefined;
        const cdecl = ast.fullContainerDecl(&container_buf, init_node) orelse continue;

        const kw = ast.tokenTag(cdecl.ast.main_token);
        const node_kind: ir.NodeKind = switch (kw) {
            .keyword_struct, .keyword_opaque => .@"struct",
            .keyword_enum, .keyword_union => .enum_sum,
            else => continue,
        };
        const stereotype: []const u8 = if (node_kind == .enum_sum) "sum-type" else "struct";
        const vis: ir.Visibility = if (ast.tokenTag(vd.firstToken()) == .keyword_pub) .public else .private;
        const name = ast.tokenSlice(vd.ast.mut_token + 1);
        if (name.len == 0) continue;

        const start_loc = ast.tokenLocation(0, ast.firstToken(decl));
        const end_loc = ast.tokenLocation(0, ast.lastToken(decl));
        const fqn = try std.fmt.allocPrint(g.arena, "{s}.{s}", .{ moduleStem(file.rel_path), name });
        const owner = try g.upsertNode(node_kind, vis, file_node, name, fqn, stereotype, .{
            .file_node = file_node,
            .line = @intCast(start_loc.line + 1),
            .col = @intCast(start_loc.column + 1),
            .end_line = @intCast(end_loc.line + 1),
            .end_col = @intCast(end_loc.column + 1),
        });

        for (cdecl.ast.members) |member| {
            if (ast.fullContainerField(member)) |cf| {
                if (cf.ast.tuple_like) continue;
                const f_name = ast.tokenSlice(cf.ast.main_token);
                if (f_name.len == 0) continue;

                if (cf.ast.type_expr.unwrap()) |type_node| {
                    const type_src = std.mem.trim(u8, ast.getNodeSource(type_node), " \t\r\n");
                    const sig = try std.fmt.allocPrint(g.arena, "{s}: {s}", .{ f_name, type_src });
                    try g.addMember(owner, .field, .public, f_name, sig);

                    const raw_type_tail = std.mem.trimStart(u8, type_src, " \t?*[]const ");
                    const ref_info = extractZigTypeTarget(raw_type_tail, &imports, g.arena) catch null;
                    if (ref_info) |target_str| {
                        const f_loc = ast.tokenLocation(0, cf.ast.main_token);
                        try unresolved.append(g.arena, .{
                            .req_id = req_id.*,
                            .file_node = file_node,
                            .line = @intCast(f_loc.line + 1),
                            .col = @intCast(f_loc.column + 1),
                            .from_node = owner,
                            .kind = .composes,
                            .raw_target = target_str,
                        });
                        req_id.* += 1;
                    }
                } else if (node_kind == .enum_sum) {
                    try g.addMember(owner, .variant, .public, f_name, f_name);
                }
            } else if (ast.nodeTag(member) == .fn_decl) {
                const proto_node = ast.nodeData(member).node_and_node[0];
                var fn_buf: [1]std.zig.Ast.Node.Index = undefined;
                if (ast.fullFnProto(&fn_buf, proto_node)) |fp| {
                    const name_tok = fp.name_token orelse continue;
                    const m_name = ast.tokenSlice(name_tok);
                    if (m_name.len == 0) continue;
                    const m_vis: ir.Visibility = if (ast.tokenTag(fp.firstToken()) == .keyword_pub) .public else .private;
                    const proto_raw = std.mem.trim(u8, ast.getNodeSource(proto_node), " \t\r\n");
                    const first_line = if (std.mem.indexOfScalar(u8, proto_raw, '\n')) |nl|
                        std.mem.trimEnd(u8, proto_raw[0..nl], " \t\r")
                    else
                        proto_raw;
                    const clean_sig = if (std.mem.startsWith(u8, first_line, "pub "))
                        first_line["pub ".len..]
                    else
                        first_line;
                    try g.addMember(owner, .method, m_vis, m_name, clean_sig);
                }
            }
        }
    }
}

fn extractPythonFile(
    g: *ir.SemanticGraph,
    file_node: ir.NodeId,
    file: workspace.FileEntry,
    unresolved: *std.ArrayList(UnresolvedRef),
    req_id: *u32,
    scratch: std.mem.Allocator,
) !void {
    _ = scratch;
    var current_owner: ?ir.NodeId = null;
    var lines = std.mem.splitScalar(u8, file.bytes, '\n');
    var line_no: u32 = 1;
    while (lines.next()) |raw| : (line_no += 1) {
        const trimmed = std.mem.trim(u8, raw, " \t\r");
        if (trimmed.len == 0 or std.mem.startsWith(u8, trimmed, "#")) continue;
        const is_top_level = raw.len > 0 and raw[0] != ' ' and raw[0] != '\t';
        if (is_top_level and std.mem.startsWith(u8, trimmed, "class ")) {
            const rest = trimmed["class ".len..];
            const name = extractIdent(rest);
            if (name.len > 0) {
                const fqn = try std.fmt.allocPrint(g.arena, "{s}.{s}", .{ moduleStem(file.rel_path), name });
                const owner = try g.upsertNode(.class, .public, file_node, name, fqn, "class", .{ .file_node = file_node, .line = line_no });
                current_owner = owner;
                if (std.mem.indexOfScalar(u8, rest, '(')) |lp| {
                    if (std.mem.indexOfScalarPos(u8, rest, lp + 1, ')')) |rp| {
                        const base = extractIdent(rest[lp + 1 .. rp]);
                        if (base.len > 0 and !std.mem.eql(u8, base, "object")) {
                            try unresolved.append(g.arena, .{
                                .req_id = req_id.*,
                                .file_node = file_node,
                                .line = line_no,
                                .col = 1,
                                .from_node = owner,
                                .kind = .inherits,
                                .raw_target = try g.arena.dupe(u8, base),
                            });
                            req_id.* += 1;
                        }
                    }
                }
            }
        } else if (!is_top_level and current_owner != null and std.mem.startsWith(u8, trimmed, "def ")) {
            const m_name = extractIdent(trimmed["def ".len..]);
            if (m_name.len > 0) {
                const vis: ir.Visibility = if (std.mem.startsWith(u8, m_name, "_")) .private else .public;
                try g.addMember(current_owner.?, .method, vis, m_name, trimmed);
            }
        } else if (is_top_level) {
            current_owner = null;
        }
    }
}

fn extractJavaFile(
    g: *ir.SemanticGraph,
    file_node: ir.NodeId,
    file: workspace.FileEntry,
    unresolved: *std.ArrayList(UnresolvedRef),
    req_id: *u32,
    scratch: std.mem.Allocator,
) !void {
    _ = scratch;
    var current_owner: ?ir.NodeId = null;
    var lines = std.mem.splitScalar(u8, file.bytes, '\n');
    var line_no: u32 = 1;
    while (lines.next()) |raw| : (line_no += 1) {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or std.mem.startsWith(u8, line, "//")) continue;
        const is_pub = std.mem.startsWith(u8, line, "public ");
        const vis: ir.Visibility = if (is_pub) .public else .package;
        const body = if (is_pub) std.mem.trimStart(u8, line["public ".len..], " \t") else line;

        if (std.mem.startsWith(u8, body, "interface ")) {
            const name = extractIdent(body["interface ".len..]);
            if (name.len > 0) {
                const fqn = try std.fmt.allocPrint(g.arena, "{s}.{s}", .{ moduleStem(file.rel_path), name });
                current_owner = try g.upsertNode(.interface, vis, file_node, name, fqn, "interface", .{ .file_node = file_node, .line = line_no });
            }
        } else if (std.mem.startsWith(u8, body, "class ")) {
            const rest = body["class ".len..];
            const name = extractIdent(rest);
            if (name.len > 0) {
                const fqn = try std.fmt.allocPrint(g.arena, "{s}.{s}", .{ moduleStem(file.rel_path), name });
                const owner = try g.upsertNode(.class, vis, file_node, name, fqn, "class", .{ .file_node = file_node, .line = line_no });
                current_owner = owner;
                if (std.mem.indexOf(u8, rest, " implements ")) |imp_idx| {
                    const iface = extractIdent(rest[imp_idx + " implements ".len ..]);
                    if (iface.len > 0) {
                        try unresolved.append(g.arena, .{
                            .req_id = req_id.*,
                            .file_node = file_node,
                            .line = line_no,
                            .col = 1,
                            .from_node = owner,
                            .kind = .implements,
                            .raw_target = try g.arena.dupe(u8, iface),
                        });
                        req_id.* += 1;
                    }
                }
            }
        } else if (current_owner) |owner| {
            if (std.mem.indexOfScalar(u8, body, '(') != null and !std.mem.startsWith(u8, body, "if") and !std.mem.startsWith(u8, body, "return")) {
                if (std.mem.indexOfScalar(u8, body, '(')) |lp| {
                    const m_name = extractIdentBefore(body[0..lp]);
                    if (m_name.len > 0) try g.addMember(owner, .method, vis, m_name, body);
                }
            }
        }
    }
}

fn extractCppFile(
    g: *ir.SemanticGraph,
    file_node: ir.NodeId,
    file: workspace.FileEntry,
    unresolved: *std.ArrayList(UnresolvedRef),
    req_id: *u32,
    scratch: std.mem.Allocator,
) !void {
    _ = scratch;
    var lines = std.mem.splitScalar(u8, file.bytes, '\n');
    var line_no: u32 = 1;
    while (lines.next()) |raw| : (line_no += 1) {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or std.mem.startsWith(u8, line, "//") or std.mem.startsWith(u8, line, "#")) continue;
        const is_class = std.mem.startsWith(u8, line, "class ");
        const is_struct = std.mem.startsWith(u8, line, "struct ");
        if (is_class or is_struct) {
            const rest = if (is_class) line["class ".len..] else line["struct ".len..];
            const name = extractIdent(rest);
            if (name.len > 0) {
                const fqn = try std.fmt.allocPrint(g.arena, "{s}::{s}", .{ moduleStem(file.rel_path), name });
                const kind: ir.NodeKind = if (is_class) .class else .@"struct";
                const owner = try g.upsertNode(kind, .public, file_node, name, fqn, kind.stereotype(), .{ .file_node = file_node, .line = line_no });
                if (std.mem.indexOfScalar(u8, rest, ':')) |colon| {
                    var base_slice = std.mem.trimStart(u8, rest[colon + 1 ..], " \t");
                    if (std.mem.startsWith(u8, base_slice, "public ")) base_slice = base_slice["public ".len..];
                    const base = extractIdent(base_slice);
                    if (base.len > 0) {
                        try unresolved.append(g.arena, .{
                            .req_id = req_id.*,
                            .file_node = file_node,
                            .line = line_no,
                            .col = 1,
                            .from_node = owner,
                            .kind = .inherits,
                            .raw_target = try g.arena.dupe(u8, base),
                        });
                        req_id.* += 1;
                    }
                }
            }
        }
    }
}

fn extractIdentBefore(s: []const u8) []const u8 {
    const trimmed = std.mem.trimEnd(u8, s, " \t");
    var start = trimmed.len;
    while (start > 0) : (start -= 1) {
        const c = trimmed[start - 1];
        const ok = (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9') or c == '_';
        if (!ok) break;
    }
    return trimmed[start..];
}

fn resolveLocalTargets(
    g: *ir.SemanticGraph,
    refs: []const UnresolvedRef,
    arena: std.mem.Allocator,
) ![]UnresolvedRef {
    var fqn_map: std.StringHashMapUnmanaged(ir.NodeId) = .{};
    var file_sym_map: std.StringHashMapUnmanaged(ir.NodeId) = .{};
    var name_map: std.StringHashMapUnmanaged(std.ArrayList(ir.NodeId)) = .{};

    for (g.nodes.items, 0..) |node, idx| {
        if (!node.kind.isDeclaration()) continue;
        const nid: ir.NodeId = @intCast(idx);
        const fqn = g.strings.get(node.fqn);
        if (!fqn_map.contains(fqn)) try fqn_map.put(arena, fqn, nid);

        const rel_path = g.relPathOf(nid);
        const name = g.strings.get(node.name);
        if (rel_path.len > 0) {
            const file_sym_key = try std.fmt.allocPrint(arena, "{s}::{s}", .{ rel_path, name });
            if (!file_sym_map.contains(file_sym_key)) try file_sym_map.put(arena, file_sym_key, nid);
        }

        const gop = try name_map.getOrPut(arena, name);
        if (!gop.found_existing) gop.value_ptr.* = .empty;
        try gop.value_ptr.append(arena, nid);
    }

    var still_unresolved: std.ArrayList(UnresolvedRef) = .empty;
    for (refs) |ref| {
        var matched: ?ir.NodeId = null;
        var resolution: ir.ResolutionKind = .syntactic_heuristic;
        var edge_label = ref.raw_target;
        var bare_sym = ref.raw_target;

        // Tier 1.5: Exact or hint-matched `path_hint[|path_hint2]::Symbol` lookup
        if (file_sym_map.get(ref.raw_target)) |nid| {
            matched = nid;
            resolution = .import_resolved;
            if (std.mem.indexOf(u8, ref.raw_target, "::")) |sep| {
                edge_label = ref.raw_target[sep + 2 ..];
            }
        } else if (std.mem.indexOf(u8, ref.raw_target, "::")) |sep| {
            const hints_raw = ref.raw_target[0..sep];
            const sym = ref.raw_target[sep + 2 ..];
            bare_sym = sym;
            edge_label = sym;
            if (name_map.get(sym)) |candidates| {
                if (matchImportHints(g, candidates.items, hints_raw)) |nid| {
                    matched = nid;
                    resolution = .import_resolved;
                }
            }
        } else if (fqn_map.get(ref.raw_target)) |nid| {
            matched = nid;
        }

        if (matched == null) {
            if (name_map.get(bare_sym)) |candidates| {
                for (candidates.items) |cid| {
                    if (g.fileOf(cid) == ref.file_node) {
                        matched = cid;
                        break;
                    }
                }
                if (matched == null and candidates.items.len == 1) {
                    matched = candidates.items[0];
                }
            }
        }

        if (matched) |to_id| {
            if (to_id != ref.from_node) {
                try g.addEdge(
                    ref.from_node,
                    to_id,
                    ref.kind,
                    edge_label,
                    resolution,
                    .{ .file_node = ref.file_node, .line = ref.line, .col = ref.col },
                );
            }
        } else {
            try still_unresolved.append(arena, ref);
        }
    }
    return still_unresolved.toOwnedSlice(arena);
}

fn matchImportHints(g: *const ir.SemanticGraph, candidates: []const ir.NodeId, hints_raw: []const u8) ?ir.NodeId {
    var it = std.mem.splitScalar(u8, hints_raw, '|');
    while (it.next()) |hint_raw| {
        const hint = std.mem.trim(u8, hint_raw, "/ \t");
        if (hint.len == 0) continue;
        var found: ?ir.NodeId = null;
        var count: usize = 0;
        for (candidates) |cid| {
            const rel = g.relPathOf(cid);
            if (rel.len == 0) continue;
            if (relPathMatchesHint(rel, hint)) {
                found = cid;
                count += 1;
            }
        }
        if (count == 1) return found;
    }
    return null;
}

fn relPathMatchesHint(rel: []const u8, hint: []const u8) bool {
    if (std.mem.eql(u8, rel, hint)) return true;
    if (endsWithPathSuffix(rel, hint)) return true;

    const stem = moduleStem(rel);
    if (std.mem.eql(u8, stem, hint) or endsWithPathSuffix(stem, hint)) return true;

    if (std.fs.path.dirname(rel)) |dir| {
        if (!std.mem.eql(u8, dir, ".")) {
            if (std.mem.eql(u8, dir, hint) or endsWithPathSuffix(dir, hint)) return true;
            // Handle module-prefixed Go import paths against local workspace directories
            if (endsWithPathSuffix(hint, dir)) return true;
        }
    }
    return false;
}

fn endsWithPathSuffix(path: []const u8, suffix: []const u8) bool {
    if (path.len <= suffix.len) return false;
    return std.mem.endsWith(u8, path, suffix) and path[path.len - suffix.len - 1] == '/';
}

fn extractQuotedPath(s: []const u8) []const u8 {
    const q1 = std.mem.indexOfAny(u8, s, "\"'") orelse return "";
    const quote = s[q1];
    const q2 = std.mem.indexOfScalarPos(u8, s, q1 + 1, quote) orelse return "";
    return s[q1 + 1 .. q2];
}

fn resolveRelativeImportPath(
    alloc: std.mem.Allocator,
    from_rel_path: []const u8,
    import_spec: []const u8,
    default_ext: []const u8,
) ![]const u8 {
    var parts: std.ArrayList([]const u8) = .empty;
    if (std.fs.path.dirname(from_rel_path)) |dir| {
        if (!std.mem.eql(u8, dir, ".")) {
            var dit = std.mem.splitScalar(u8, dir, '/');
            while (dit.next()) |seg| {
                if (seg.len > 0) try parts.append(alloc, seg);
            }
        }
    }
    var iit = std.mem.splitScalar(u8, import_spec, '/');
    while (iit.next()) |seg| {
        if (seg.len == 0 or std.mem.eql(u8, seg, ".")) continue;
        if (std.mem.eql(u8, seg, "..")) {
            if (parts.items.len > 0) parts.items.len -= 1;
        } else {
            try parts.append(alloc, seg);
        }
    }
    var out: std.ArrayList(u8) = .empty;
    for (parts.items, 0..) |seg, idx| {
        if (idx > 0) try out.append(alloc, '/');
        try out.appendSlice(alloc, seg);
    }
    if (default_ext.len > 0 and std.mem.lastIndexOfScalar(u8, out.items, '.') == null) {
        try out.appendSlice(alloc, default_ext);
    }
    return out.toOwnedSlice(alloc);
}

fn extractZigTypeTarget(
    raw_type: []const u8,
    imports: *const std.StringHashMapUnmanaged([]const u8),
    arena: std.mem.Allocator,
) !?[]const u8 {
    var s = raw_type;
    if (std.mem.indexOfScalar(u8, s, '(')) |lp| {
        if (std.mem.indexOfScalarPos(u8, s, lp + 1, ')')) |rp| {
            s = std.mem.trim(u8, s[lp + 1 .. rp], " \t?*[]const ");
        }
    }
    const first = extractIdent(s);
    if (first.len == 0) return null;
    if (first.len < s.len and s[first.len] == '.') {
        const sym = extractIdent(s[first.len + 1 ..]);
        if (sym.len > 0 and isUpperStart(sym)) {
            if (imports.get(first)) |rel_path| {
                return try std.fmt.allocPrint(arena, "{s}::{s}", .{ rel_path, sym });
            }
        }
        return null;
    }
    if (isUpperStart(first)) {
        return try arena.dupe(u8, first);
    }
    return null;
}

fn moduleStem(rel_path: []const u8) []const u8 {
    const dot = std.mem.lastIndexOfScalar(u8, rel_path, '.') orelse rel_path.len;
    return rel_path[0..dot];
}

fn extractIdent(s: []const u8) []const u8 {
    const trimmed = std.mem.trimStart(u8, s, " \t");
    var end: usize = 0;
    while (end < trimmed.len) : (end += 1) {
        const c = trimmed[end];
        const ok = (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9') or c == '_';
        if (!ok) break;
    }
    return trimmed[0..end];
}

fn isUpperStart(s: []const u8) bool {
    return s.len > 0 and s[0] >= 'A' and s[0] <= 'Z';
}

fn countBraces(line: []const u8) i32 {
    var delta: i32 = 0;
    for (line) |c| {
        if (c == '{') delta += 1 else if (c == '}') delta -= 1;
    }
    return delta;
}

test "extractRustFile merges struct and impl blocks and resolves trait edge" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var g = ir.SemanticGraph.init(arena);
    const rust_src =
        \\pub trait Runner {
        \\    fn run(&self);
        \\}
        \\pub struct Engine {
        \\    pub name: String,
        \\}
        \\impl Engine {
        \\    pub fn new() -> Engine {}
        \\}
        \\impl Runner for Engine {
        \\    fn run(&self) {}
        \\}
    ;
    const files = [_]workspace.FileEntry{.{
        .file_id = 0,
        .rel_path = "src/engine.rs",
        .language = .rust,
        .content_hash = @splat(1),
        .l1_cache_key = @splat(2),
        .bytes = rust_src,
    }};

    const res = try extractWorkspace(&g, &files, .{ .project_name = "demo" }, std.testing.allocator);
    try g.freeze();

    try std.testing.expectEqual(@as(usize, 1), res.unresolved.len);
    try std.testing.expectEqualStrings("String", res.unresolved[0].raw_target);
    try std.testing.expectEqual(@as(usize, 2), g.declarationCount());
    try std.testing.expectEqual(@as(usize, 1), g.edges.items.len);
}

test "Tier 1.5 resolves Zig @import cross-file struct composition as import_resolved" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const ir_src =
        \\pub const Graph = struct {
        \\    count: u32,
        \\};
    ;
    const view_src =
        \\const ir = @import("../ir/root.zig");
        \\pub const Projection = struct {
        \\    graph: *const ir.Graph,
        \\};
    ;
    const files = [_]workspace.FileEntry{
        .{ .file_id = 0, .rel_path = "src/ir/root.zig", .language = .zig, .content_hash = @splat(1), .l1_cache_key = @splat(1), .bytes = ir_src },
        .{ .file_id = 1, .rel_path = "src/view/root.zig", .language = .zig, .content_hash = @splat(2), .l1_cache_key = @splat(2), .bytes = view_src },
    };

    var g = ir.SemanticGraph.init(arena);
    const res = try extractWorkspace(&g, &files, .{ .project_name = "codemap" }, std.testing.allocator);
    try g.freeze();

    try std.testing.expectEqual(@as(usize, 0), res.unresolved.len);
    try std.testing.expectEqual(@as(usize, 2), g.declarationCount());
    try std.testing.expectEqual(@as(usize, 1), g.edges.items.len);
    try std.testing.expectEqual(ir.ResolutionKind.import_resolved, g.edges.items[0].resolution);
    try std.testing.expectEqualStrings("Graph", g.strings.get(g.edges.items[0].label));
}

test "Zig std.zig.Ast extractor ignores multiline fn parameters and extracts exact fields/methods" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const zig_src =
        \\pub const Graph = struct {
        \\    count: u32,
        \\
        \\    pub fn addNode(
        \\        self: *Graph,
        \\        name: []const u8,
        \\    ) void {
        \\        _ = self;
        \\        _ = name;
        \\    }
        \\};
    ;
    const files = [_]workspace.FileEntry{.{
        .file_id = 0,
        .rel_path = "src/graph.zig",
        .language = .zig,
        .content_hash = @splat(1),
        .l1_cache_key = @splat(1),
        .bytes = zig_src,
    }};

    var g = ir.SemanticGraph.init(arena);
    _ = try extractWorkspace(&g, &files, .{ .project_name = "codemap" }, std.testing.allocator);
    try g.freeze();

    try std.testing.expectEqual(@as(usize, 1), g.declarationCount());
    try std.testing.expectEqual(@as(usize, 2), g.members.items.len);
    var fields: usize = 0;
    var methods: usize = 0;
    for (g.members.items) |m| {
        if (m.kind == .field) fields += 1;
        if (m.kind == .method) methods += 1;
    }
    try std.testing.expectEqual(@as(usize, 1), fields);
    try std.testing.expectEqual(@as(usize, 1), methods);
}

test "Tier 1.5 resolves cross-file imports as import_resolved for Rust, Go, Python, Java, and C++" {
    if (!@import("build_options").has_bundled_grammars) return error.SkipZigTest;

    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // Rust: use crate::model::Order;
    {
        const files = [_]workspace.FileEntry{
            .{ .file_id = 0, .rel_path = "src/model.rs", .language = .rust, .content_hash = @splat(1), .l1_cache_key = @splat(1), .bytes = "pub struct Order { pub id: u64 }" },
            .{ .file_id = 1, .rel_path = "src/service.rs", .language = .rust, .content_hash = @splat(2), .l1_cache_key = @splat(2), .bytes = "use crate::model::Order;\npub struct Service { pub order: Order }" },
        };
        var g = ir.SemanticGraph.init(arena);
        const res = try extractWorkspace(&g, &files, .{ .project_name = "demo" }, std.testing.allocator);
        try g.freeze();
        try std.testing.expectEqual(@as(usize, 0), res.unresolved.len);
        try std.testing.expectEqual(@as(usize, 1), g.edges.items.len);
        try std.testing.expectEqual(ir.ResolutionKind.import_resolved, g.edges.items[0].resolution);
    }

    // Go: import "myproj/internal/store" -> store.Repo
    {
        const files = [_]workspace.FileEntry{
            .{ .file_id = 0, .rel_path = "internal/store/repo.go", .language = .go, .content_hash = @splat(3), .l1_cache_key = @splat(3), .bytes = "package store\ntype Repo struct {}" },
            .{ .file_id = 1, .rel_path = "cmd/app/main.go", .language = .go, .content_hash = @splat(4), .l1_cache_key = @splat(4), .bytes = "package main\nimport \"myproj/internal/store\"\ntype App struct { R *store.Repo }" },
        };
        var g = ir.SemanticGraph.init(arena);
        const res = try extractWorkspace(&g, &files, .{ .project_name = "demo" }, std.testing.allocator);
        try g.freeze();
        try std.testing.expectEqual(@as(usize, 0), res.unresolved.len);
        try std.testing.expectEqual(@as(usize, 1), g.edges.items.len);
        try std.testing.expectEqual(ir.ResolutionKind.import_resolved, g.edges.items[0].resolution);
    }

    // Python: from .base import BaseHandler
    {
        const files = [_]workspace.FileEntry{
            .{ .file_id = 0, .rel_path = "pkg/base.py", .language = .python, .content_hash = @splat(5), .l1_cache_key = @splat(5), .bytes = "class BaseHandler:\n    def handle(self):\n        pass\n" },
            .{ .file_id = 1, .rel_path = "pkg/json_handler.py", .language = .python, .content_hash = @splat(6), .l1_cache_key = @splat(6), .bytes = "from .base import BaseHandler\nclass JsonHandler(BaseHandler):\n    def handle(self):\n        pass\n" },
        };
        var g = ir.SemanticGraph.init(arena);
        const res = try extractWorkspace(&g, &files, .{ .project_name = "demo" }, std.testing.allocator);
        try g.freeze();
        try std.testing.expectEqual(@as(usize, 0), res.unresolved.len);
        try std.testing.expectEqual(@as(usize, 1), g.edges.items.len);
        try std.testing.expectEqual(ir.ResolutionKind.import_resolved, g.edges.items[0].resolution);
    }

    // Java: import com.acme.repo.Repository;
    {
        const files = [_]workspace.FileEntry{
            .{ .file_id = 0, .rel_path = "src/main/java/com/acme/repo/Repository.java", .language = .java, .content_hash = @splat(7), .l1_cache_key = @splat(7), .bytes = "public interface Repository { void save(); }" },
            .{ .file_id = 1, .rel_path = "src/main/java/com/acme/svc/SqlRepository.java", .language = .java, .content_hash = @splat(8), .l1_cache_key = @splat(8), .bytes = "import com.acme.repo.Repository;\npublic class SqlRepository implements Repository { public void save() {} }" },
        };
        var g = ir.SemanticGraph.init(arena);
        const res = try extractWorkspace(&g, &files, .{ .project_name = "demo" }, std.testing.allocator);
        try g.freeze();
        try std.testing.expectEqual(@as(usize, 0), res.unresolved.len);
        try std.testing.expectEqual(@as(usize, 1), g.edges.items.len);
        try std.testing.expectEqual(ir.ResolutionKind.import_resolved, g.edges.items[0].resolution);
    }

    // C++: #include "codec.hpp"
    {
        const files = [_]workspace.FileEntry{
            .{ .file_id = 0, .rel_path = "include/codec.hpp", .language = .cpp, .content_hash = @splat(9), .l1_cache_key = @splat(9), .bytes = "class Codec { public: virtual void encode() = 0; };" },
            .{ .file_id = 1, .rel_path = "include/json_codec.hpp", .language = .cpp, .content_hash = @splat(10), .l1_cache_key = @splat(10), .bytes = "#include \"codec.hpp\"\nclass JsonCodec : public Codec { public: void encode() {} };" },
        };
        var g = ir.SemanticGraph.init(arena);
        const res = try extractWorkspace(&g, &files, .{ .project_name = "demo" }, std.testing.allocator);
        try g.freeze();
        try std.testing.expectEqual(@as(usize, 0), res.unresolved.len);
        try std.testing.expectEqual(@as(usize, 1), g.edges.items.len);
        try std.testing.expectEqual(ir.ResolutionKind.import_resolved, g.edges.items[0].resolution);
    }
}
