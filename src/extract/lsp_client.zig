const std = @import("std");
const Io = std.Io;
const proc = @import("../sys/proc.zig");
const poll = @import("../sys/poll.zig");
const json = @import("../sys/json.zig");
const hash = @import("../sys/hash.zig");
const config = @import("../config/root.zig");
const workspace = @import("../workspace/root.zig");
const cache = @import("../workspace/cache.zig");
const ir = @import("../ir/root.zig");
const lsp = @import("lsp.zig");
const extract = @import("root.zig");

pub const LspRunSummary = struct {
    attempted: usize = 0,
    resolved: usize = 0,
    servers_missing: usize = 0,
    remaining_unresolved: usize = 0,
};

/// Groups unresolved references by `Language`, spawns each language's default
/// LSP server (if installed), completes `initialize` -> `initialized` -> `textDocument/didOpen`,
/// pipelines `textDocument/definition` requests, extracts target `Location`/`LocationLink` data,
/// maps `(uri, line, col)` back to `ir.NodeId`, and patches `.exact_lsp` edges into
/// `SemanticGraph` before `freeze()`.
pub fn applyLspResolution(
    arena: std.mem.Allocator,
    io: Io,
    g: *ir.SemanticGraph,
    refs: []const extract.UnresolvedRef,
    cfg: config.Config,
) !LspRunSummary {
    return applyLspResolutionCached(arena, io, g, refs, cfg, false);
}

/// Tier 2 LSP resolution with optional L2 per-file binary response caching
/// under `.codemap/cache/l2/<key>.bin`. Cache hits skip spawning the LSP server.
pub fn applyLspResolutionCached(
    arena: std.mem.Allocator,
    io: Io,
    g: *ir.SemanticGraph,
    refs: []const extract.UnresolvedRef,
    cfg: config.Config,
    use_cache: bool,
) !LspRunSummary {
    return applyLspResolutionInternal(arena, io, g, refs, cfg, use_cache, null);
}

fn applyLspResolutionInternal(
    arena: std.mem.Allocator,
    io: Io,
    g: *ir.SemanticGraph,
    refs: []const extract.UnresolvedRef,
    cfg: config.Config,
    use_cache: bool,
    server_override: ?[]const []const u8,
) !LspRunSummary {
    var summary: LspRunSummary = .{
        .attempted = refs.len,
        .remaining_unresolved = refs.len,
    };
    if (refs.len == 0 or cfg.extract_mode == .syntax_only) return summary;

    const langs = [_]workspace.Language{ .zig, .rust, .go, .typescript, .python, .java, .cpp };
    for (langs) |lang| {
        const cmd = server_override orelse (lang.defaultLspCommand() orelse continue);

        var lang_refs: std.ArrayList(extract.UnresolvedRef) = .empty;
        var lang_paths: std.ArrayList([]const u8) = .empty;
        for (refs) |r| {
            const rel_path = g.relPathOf(r.file_node);
            if (workspace.Language.fromExtension(rel_path) == lang) {
                try lang_refs.append(arena, r);
                try lang_paths.append(arena, rel_path);
            }
        }
        if (lang_refs.items.len == 0) continue;

        const patches = try arena.alloc(lsp.LspPatch, lang_refs.items.len);
        const dep_closure = try computeLangClosureHash(arena, g, lang);
        const server_id = try std.mem.join(arena, " ", cmd);

        var miss_indices: std.ArrayList(usize) = .empty;
        var miss_refs: std.ArrayList(extract.UnresolvedRef) = .empty;
        var miss_paths: std.ArrayList([]const u8) = .empty;

        var seen_files: std.AutoHashMapUnmanaged(ir.NodeId, void) = .{};
        var file_order: std.ArrayList(ir.NodeId) = .empty;
        for (lang_refs.items) |r| {
            if (!seen_files.contains(r.file_node)) {
                try seen_files.put(arena, r.file_node, {});
                try file_order.append(arena, r.file_node);
            }
        }

        const FileCacheGroup = struct {
            file_node: ir.NodeId,
            l2_key: hash.Digest,
            indices: []usize,
            file_refs: []extract.UnresolvedRef,
        };
        var missed_groups: std.ArrayList(FileCacheGroup) = .empty;

        for (file_order.items) |fnode| {
            var group_indices: std.ArrayList(usize) = .empty;
            var group_refs: std.ArrayList(extract.UnresolvedRef) = .empty;
            for (lang_refs.items, 0..) |r, idx| {
                if (r.file_node == fnode) {
                    try group_indices.append(arena, idx);
                    try group_refs.append(arena, r);
                }
            }
            const file_hash = if (fnode < g.nodes.items.len) g.nodes.items[fnode].content_hash else @as(hash.Digest, @splat(0));
            const l2_key = cache.l2Key(file_hash, dep_closure, server_id);

            var hit = false;
            if (use_cache) {
                if (cache.get(arena, io, cfg.project_root, .l2, l2_key)) |cached_bytes| {
                    if (try decodeL2Patches(cached_bytes, group_refs.items, arena)) |decoded| {
                        for (group_indices.items, 0..) |gi, di| {
                            patches[gi] = decoded[di];
                        }
                        hit = true;
                    }
                }
            }
            if (!hit) {
                for (group_indices.items) |gi| {
                    try miss_indices.append(arena, gi);
                    try miss_refs.append(arena, lang_refs.items[gi]);
                    try miss_paths.append(arena, lang_paths.items[gi]);
                }
                try missed_groups.append(arena, .{
                    .file_node = fnode,
                    .l2_key = l2_key,
                    .indices = try group_indices.toOwnedSlice(arena),
                    .file_refs = try group_refs.toOwnedSlice(arena),
                });
            }
        }

        if (miss_refs.items.len > 0) {
            const live_patches = try resolveRefsWithLsp(arena, io, .{
                .language_id = @tagName(lang),
                .workspace_root = cfg.project_root,
                .argv = cmd,
                .timeout_ms = cfg.lsp_timeout_ms,
            }, miss_refs.items, miss_paths.items);
            for (miss_indices.items, 0..) |gi, li| {
                patches[gi] = live_patches[li];
            }

            if (use_cache) {
                for (missed_groups.items) |grp| {
                    var grp_patches = try arena.alloc(lsp.LspPatch, grp.indices.len);
                    var cacheable = true;
                    for (grp.indices, 0..) |gi, k| {
                        grp_patches[k] = patches[gi];
                        if (patches[gi].status == .server_missing or patches[gi].status == .timeout) {
                            cacheable = false;
                        }
                    }
                    if (cacheable) {
                        if (encodeL2Patches(arena, grp.file_refs, grp_patches)) |encoded| {
                            cache.putAtomic(arena, io, cfg.project_root, .l2, grp.l2_key, encoded) catch {};
                        } else |_| {}
                    }
                }
            }
        }

        var saw_missing = false;
        for (patches, 0..) |*p, idx| {
            if (p.status == .server_missing) {
                saw_missing = true;
            } else if (p.status == .resolved) {
                const ref = lang_refs.items[idx];
                if (p.target_node == null) {
                    if (p.target_uri) |uri| {
                        p.target_node = resolveTargetNode(
                            g,
                            cfg.project_root,
                            uri,
                            p.target_line,
                            p.target_col,
                            ref.raw_target,
                        );
                    }
                }
                if (p.target_node) |target_id| {
                    p.resolved_kind = ref.kind;
                    try g.addEdge(
                        ref.from_node,
                        target_id,
                        ref.kind,
                        ref.raw_target,
                        .exact_lsp,
                        .{ .file_node = ref.file_node, .line = ref.line, .col = ref.col },
                    );
                    summary.resolved += 1;
                    summary.remaining_unresolved -|= 1;
                } else {
                    p.status = .not_found;
                }
            }
        }
        if (saw_missing) summary.servers_missing += 1;
    }

    return summary;
}

const l2_magic = "CML2";
const l2_format_version: u8 = 1;

fn computeLangClosureHash(arena: std.mem.Allocator, g: *const ir.SemanticGraph, lang: workspace.Language) !hash.Digest {
    const FilePair = struct { rel: []const u8, digest: hash.Digest };
    var pairs: std.ArrayList(FilePair) = .empty;
    for (g.nodes.items) |node| {
        if (node.kind != .file) continue;
        const rel = g.strings.get(node.rel_path);
        if (workspace.Language.fromExtension(rel) == lang) {
            try pairs.append(arena, .{ .rel = rel, .digest = node.content_hash });
        }
    }
    std.mem.sort(FilePair, pairs.items, {}, struct {
        fn lt(_: void, a: FilePair, b: FilePair) bool {
            return std.mem.lessThan(u8, a.rel, b.rel);
        }
    }.lt);

    var hasher = std.crypto.hash.Blake3.init(.{});
    hasher.update("codemap:l2-closure:");
    hasher.update(@tagName(lang));
    for (pairs.items) |p| {
        hasher.update("\x00");
        hasher.update(p.rel);
        hasher.update("\x00");
        hasher.update(&p.digest);
    }
    var out: hash.Digest = undefined;
    hasher.final(&out);
    return out;
}

pub fn encodeL2Patches(
    alloc: std.mem.Allocator,
    refs: []const extract.UnresolvedRef,
    patches: []const lsp.LspPatch,
) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    try out.appendSlice(alloc, l2_magic);
    try out.append(alloc, l2_format_version);
    try l2WriteU32(alloc, &out, @intCast(refs.len));
    for (refs, 0..) |r, idx| {
        const p = patches[idx];
        try l2WriteU32(alloc, &out, r.line);
        try l2WriteU32(alloc, &out, r.col);
        try l2WriteStr(alloc, &out, r.raw_target);
        try out.append(alloc, @backingInt(p.status));
        try l2WriteStr(alloc, &out, p.target_uri orelse "");
        try l2WriteU32(alloc, &out, p.target_line);
        try l2WriteU32(alloc, &out, p.target_col);
    }
    return out.toOwnedSlice(alloc);
}

pub fn decodeL2Patches(
    bytes: []const u8,
    refs: []const extract.UnresolvedRef,
    arena: std.mem.Allocator,
) !?[]lsp.LspPatch {
    if (bytes.len < l2_magic.len + 1) return null;
    if (!std.mem.eql(u8, bytes[0..l2_magic.len], l2_magic)) return null;
    if (bytes[l2_magic.len] != l2_format_version) return null;

    var pos: usize = l2_magic.len + 1;
    const count = l2ReadU32(bytes, &pos) orelse return null;
    if (count != refs.len) return null;

    var patches = try arena.alloc(lsp.LspPatch, count);
    for (refs, 0..) |r, idx| {
        const line = l2ReadU32(bytes, &pos) orelse return null;
        const col = l2ReadU32(bytes, &pos) orelse return null;
        const raw_target = l2ReadStr(bytes, &pos) orelse return null;
        if (line != r.line or col != r.col or !std.mem.eql(u8, raw_target, r.raw_target)) return null;
        if (pos >= bytes.len) return null;
        const status = std.enums.fromInt(lsp.PatchStatus, bytes[pos]) orelse return null;
        pos += 1;
        const uri = l2ReadStr(bytes, &pos) orelse return null;
        const tline = l2ReadU32(bytes, &pos) orelse return null;
        const tcol = l2ReadU32(bytes, &pos) orelse return null;
        patches[idx] = .{
            .req_id = r.req_id,
            .status = status,
            .target_uri = if (uri.len > 0) try arena.dupe(u8, uri) else null,
            .target_line = tline,
            .target_col = tcol,
        };
    }
    if (pos != bytes.len) return null;
    return patches;
}

fn l2WriteU32(alloc: std.mem.Allocator, out: *std.ArrayList(u8), v: u32) !void {
    var buf: [4]u8 = undefined;
    std.mem.writeInt(u32, &buf, v, .little);
    try out.appendSlice(alloc, &buf);
}

fn l2WriteStr(alloc: std.mem.Allocator, out: *std.ArrayList(u8), s: []const u8) !void {
    try l2WriteU32(alloc, out, @intCast(s.len));
    try out.appendSlice(alloc, s);
}

fn l2ReadU32(buf: []const u8, pos: *usize) ?u32 {
    if (pos.* + 4 > buf.len) return null;
    const v = std.mem.readInt(u32, buf[pos.*..][0..4], .little);
    pos.* += 4;
    return v;
}

fn l2ReadStr(buf: []const u8, pos: *usize) ?[]const u8 {
    const len = l2ReadU32(buf, pos) orelse return null;
    if (pos.* + len > buf.len) return null;
    const s = buf[pos.* .. pos.* + len];
    pos.* += len;
    return s;
}

test "L2 LSP response cache codec round-trips patches and rejects stale ref mismatches" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const refs = [_]extract.UnresolvedRef{
        .{ .req_id = 0, .file_node = 1, .line = 12, .col = 4, .from_node = 2, .kind = .implements, .raw_target = "Runner" },
        .{ .req_id = 1, .file_node = 1, .line = 15, .col = 9, .from_node = 2, .kind = .composes, .raw_target = "String" },
    };
    const patches = [_]lsp.LspPatch{
        .{ .req_id = 0, .status = .resolved, .target_uri = "file:///repo/src/runner.rs", .target_line = 3, .target_col = 11 },
        .{ .req_id = 1, .status = .not_found },
    };

    const encoded = try encodeL2Patches(arena, &refs, &patches);
    const decoded = (try decodeL2Patches(encoded, &refs, arena)).?;
    try std.testing.expectEqual(@as(usize, 2), decoded.len);
    try std.testing.expectEqual(lsp.PatchStatus.resolved, decoded[0].status);
    try std.testing.expectEqualStrings("file:///repo/src/runner.rs", decoded[0].target_uri.?);
    try std.testing.expectEqual(@as(u32, 3), decoded[0].target_line);
    try std.testing.expectEqual(@as(u32, 11), decoded[0].target_col);
    try std.testing.expectEqual(lsp.PatchStatus.not_found, decoded[1].status);
    try std.testing.expectEqual(@as(?[]const u8, null), decoded[1].target_uri);

    // Mutating a ref target invalidates decode
    var stale_refs = refs;
    stale_refs[0].raw_target = "OtherRunner";
    try std.testing.expectEqual(@as(?[]lsp.LspPatch, null), try decodeL2Patches(encoded, &stale_refs, arena));
}

/// Maps an LSP `file://` target URI and 1-indexed `(line, col)` position to the matching
/// declaration `ir.NodeId` in `SemanticGraph`, using `workspace_root` for exact relative-path
/// matching when available and column coordinates to disambiguate same-line declarations.
pub fn resolveTargetNode(
    g: *const ir.SemanticGraph,
    workspace_root: []const u8,
    target_uri: []const u8,
    target_line: u32,
    target_col: u32,
    raw_target: []const u8,
) ?ir.NodeId {
    const uri_path = stripFileScheme(target_uri);
    const matched_file: ir.NodeId = findFileNodeByUriPath(g, workspace_root, uri_path) orelse return null;

    var best_exact: ?ir.NodeId = null;
    var best_exact_col_dist: u32 = std.math.maxInt(u32);
    var best_name: ?ir.NodeId = null;
    var best_preceding: ?ir.NodeId = null;
    var best_preceding_line: u32 = 0;

    for (g.nodes.items, 0..) |node, idx| {
        if (!node.kind.isDeclaration()) continue;
        const nid: ir.NodeId = @intCast(idx);
        if (g.fileOf(nid) != matched_file) continue;
        const ename = g.strings.get(node.name);

        if (target_line > 0 and node.primary_span.line == target_line) {
            if (target_col > 0 and node.primary_span.col > 0) {
                const dist = if (target_col >= node.primary_span.col)
                    target_col - node.primary_span.col
                else
                    node.primary_span.col - target_col;
                if (dist < best_exact_col_dist) {
                    best_exact_col_dist = dist;
                    best_exact = nid;
                }
            } else if (best_exact == null) {
                best_exact = nid;
            }
        }
        if (raw_target.len > 0 and std.mem.eql(u8, ename, raw_target)) {
            best_name = nid;
        }
        if (target_line > 0 and node.primary_span.line <= target_line and node.primary_span.line >= best_preceding_line) {
            best_preceding = nid;
            best_preceding_line = node.primary_span.line;
        }
    }

    return best_exact orelse best_name orelse best_preceding;
}

fn stripFileScheme(uri: []const u8) []const u8 {
    var path = uri;
    if (std.mem.startsWith(u8, path, "file://")) {
        path = path["file://".len..];
    }
    if (path.len >= 3 and path[0] == '/' and path[2] == ':') {
        path = path[1..];
    }
    return path;
}

fn findFileNodeByUriPath(g: *const ir.SemanticGraph, workspace_root: []const u8, uri_path: []const u8) ?ir.NodeId {
    const clean_root = std.mem.trimEnd(u8, workspace_root, "/\\");

    if (clean_root.len > 0 and !std.mem.eql(u8, clean_root, ".")) {
        if (std.mem.startsWith(u8, uri_path, clean_root)) {
            var rel_candidate = uri_path[clean_root.len..];
            if (rel_candidate.len > 0 and (rel_candidate[0] == '/' or rel_candidate[0] == '\\')) {
                rel_candidate = rel_candidate[1..];
                for (g.nodes.items, 0..) |node, idx| {
                    if (node.kind != .file) continue;
                    const rel = g.strings.get(node.rel_path);
                    if (std.mem.eql(u8, rel, rel_candidate)) {
                        return @intCast(idx);
                    }
                }
                return null;
            }
        }
    }

    var best: ?ir.NodeId = null;
    var best_len: usize = 0;
    for (g.nodes.items, 0..) |node, idx| {
        if (node.kind != .file) continue;
        const rel = g.strings.get(node.rel_path);
        if (rel.len == 0 or rel.len > uri_path.len) continue;
        if (std.mem.eql(u8, uri_path, rel)) return @intCast(idx);
        if (std.mem.endsWith(u8, uri_path, rel)) {
            const sep = uri_path[uri_path.len - rel.len - 1];
            if ((sep == '/' or sep == '\\') and rel.len > best_len) {
                best = @intCast(idx);
                best_len = rel.len;
            }
        }
    }
    return best;
}

/// Spawns a configured LSP server over stdio JSON-RPC 2.0, completes the `initialize`
/// handshake (bounded by `spec.timeout_ms`), sends `initialized` and `textDocument/didOpen`
/// for each touched file, pipelines `textDocument/definition` requests, waits for `shutdown`,
/// sends `exit`, and returns `LspPatch[]` with extracted target locations.
pub fn resolveRefsWithLsp(
    arena: std.mem.Allocator,
    io: Io,
    spec: proc.LspServerSpec,
    refs: []const extract.UnresolvedRef,
    ref_paths: []const []const u8,
) ![]lsp.LspPatch {
    var patches = try arena.alloc(lsp.LspPatch, refs.len);
    for (refs, 0..) |r, idx| {
        patches[idx] = .{
            .req_id = r.req_id,
            .status = .server_missing,
        };
    }
    if (refs.len == 0) return patches;

    var child = std.process.spawn(io, .{
        .argv = spec.argv,
        .stdin = .pipe,
        .stdout = .pipe,
        .stderr = .ignore,
    }) catch {
        return patches;
    };
    defer child.kill(io);
    defer if (child.stdin) |f| {
        f.close(io);
        child.stdin = null;
    };
    defer if (child.stdout) |f| {
        f.close(io);
        child.stdout = null;
    };

    for (patches) |*p| p.status = .not_found;

    const stdin_file = child.stdin orelse return patches;
    const stdout_file = child.stdout orelse return patches;

    var w_buf: [4096]u8 = undefined;
    var sw = stdin_file.writer(io, &w_buf);
    const w = &sw.interface;

    var recv_buf: std.ArrayList(u8) = .empty;
    var malformed: usize = 0;

    // 1. Send `initialize` (id=0) and wait for its response (bounded by timeout_ms).
    const root_uri = try buildFileUri(arena, spec.workspace_root, "");
    const init_req = try std.fmt.allocPrint(
        arena,
        "{{\"jsonrpc\":\"2.0\",\"id\":0,\"method\":\"initialize\",\"params\":{{\"processId\":null,\"rootUri\":\"{s}\",\"capabilities\":{{}}}}}}",
        .{root_uri},
    );
    try lsp.encodeJsonRpcFrame(w, init_req);
    try w.flush();

    const init_wait = try waitForResponseId(arena, io, stdout_file, &recv_buf, 0, spec.timeout_ms, patches, &malformed);
    if (init_wait != .matched) {
        if (init_wait == .timed_out) {
            for (patches) |*p| p.status = .timeout;
        }
        stdin_file.close(io);
        child.stdin = null;
        return patches;
    }

    // 2. Send `initialized` notification, `textDocument/didOpen` for each unique touched file,
    //    and pipelined `textDocument/definition` requests (id=1..N).
    const initialized_notif = "{\"jsonrpc\":\"2.0\",\"method\":\"initialized\",\"params\":{}}";
    try lsp.encodeJsonRpcFrame(w, initialized_notif);

    var opened_files: std.StringHashMapUnmanaged(void) = .{};
    for (ref_paths) |rel| {
        if (rel.len == 0 or opened_files.contains(rel)) continue;
        try opened_files.put(arena, rel, {});
        if (try buildDidOpenNotification(arena, io, spec.workspace_root, rel, spec.language_id)) |notif| {
            try lsp.encodeJsonRpcFrame(w, notif);
        }
    }

    for (refs, 0..) |r, idx| {
        const rel = if (idx < ref_paths.len) ref_paths[idx] else "";
        const doc_uri = try buildFileUri(arena, spec.workspace_root, rel);
        const req_json = try std.fmt.allocPrint(
            arena,
            "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"method\":\"textDocument/definition\",\"params\":{{\"textDocument\":{{\"uri\":\"{s}\"}},\"position\":{{\"line\":{d},\"character\":{d}}}}}}}",
            .{ idx + 1, doc_uri, r.line -| 1, r.col -| 1 },
        );
        try lsp.encodeJsonRpcFrame(w, req_json);
    }

    // 3. Send `shutdown` (id=N+1), wait for its response (bounded by timeout_ms), then `exit`.
    const shutdown_id: i64 = @intCast(refs.len + 1);
    const shutdown_req = try std.fmt.allocPrint(
        arena,
        "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"method\":\"shutdown\"}}",
        .{shutdown_id},
    );
    try lsp.encodeJsonRpcFrame(w, shutdown_req);
    try w.flush();

    const shutdown_wait = try waitForResponseId(arena, io, stdout_file, &recv_buf, shutdown_id, spec.timeout_ms, patches, &malformed);
    if (shutdown_wait == .timed_out) {
        for (patches) |*p| {
            if (p.status == .not_found) p.status = .timeout;
        }
    }

    const exit_notif = "{\"jsonrpc\":\"2.0\",\"method\":\"exit\",\"params\":null}";
    lsp.encodeJsonRpcFrame(w, exit_notif) catch {};
    w.flush() catch {};
    stdin_file.close(io);
    child.stdin = null;

    if (malformed > 0) {
        std.log.warn("codemap: skipped {d} malformed LSP JSON-RPC frame(s)", .{malformed});
    }
    return patches;
}

fn buildDidOpenNotification(
    arena: std.mem.Allocator,
    io: Io,
    workspace_root: []const u8,
    rel_path: []const u8,
    language_id: []const u8,
) !?[]u8 {
    const disk_path = if (std.mem.eql(u8, workspace_root, ".") or workspace_root.len == 0)
        rel_path
    else
        try std.fmt.allocPrint(arena, "{s}/{s}", .{ std.mem.trimEnd(u8, workspace_root, "/"), rel_path });

    const content = Io.Dir.cwd().readFileAlloc(io, disk_path, arena, .limited(4 * 1024 * 1024)) catch return null;
    const doc_uri = try buildFileUri(arena, workspace_root, rel_path);

    var aw: std.Io.Writer.Allocating = .init(arena);
    try aw.writer.writeAll("{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didOpen\",\"params\":{\"textDocument\":{\"uri\":");
    try json.writeEscapedString(&aw.writer, doc_uri);
    try aw.writer.writeAll(",\"languageId\":");
    try json.writeEscapedString(&aw.writer, language_id);
    try aw.writer.writeAll(",\"version\":1,\"text\":");
    try json.writeEscapedString(&aw.writer, content);
    try aw.writer.writeAll("}}}");
    return aw.written();
}

fn buildFileUri(arena: std.mem.Allocator, root: []const u8, rel_path: []const u8) ![]u8 {
    const clean_root = std.mem.trimEnd(u8, root, "/");
    if (rel_path.len == 0) {
        if (std.mem.startsWith(u8, clean_root, "/")) {
            return std.fmt.allocPrint(arena, "file://{s}", .{clean_root});
        }
        return std.fmt.allocPrint(arena, "file:///{s}", .{clean_root});
    }
    if (std.mem.startsWith(u8, clean_root, "/")) {
        return std.fmt.allocPrint(arena, "file://{s}/{s}", .{ clean_root, rel_path });
    }
    if (std.mem.eql(u8, clean_root, ".") or clean_root.len == 0) {
        return std.fmt.allocPrint(arena, "file:///{s}", .{rel_path});
    }
    return std.fmt.allocPrint(arena, "file:///{s}/{s}", .{ clean_root, rel_path });
}

const WaitOutcome = enum { matched, eof_or_error, timed_out };

fn waitForResponseId(
    arena: std.mem.Allocator,
    io: Io,
    stdout_file: Io.File,
    recv_buf: *std.ArrayList(u8),
    target_id: i64,
    timeout_ms: u32,
    patches: []lsp.LspPatch,
    malformed: *usize,
) !WaitOutcome {
    const max_bytes: usize = 8 * 1024 * 1024;
    var tmp: [4096]u8 = undefined;
    const start_ns = Io.Clock.awake.now(io).nanoseconds;
    const budget_ns: i128 = @as(i128, timeout_ms) * std.time.ns_per_ms;

    while (true) {
        while (true) {
            const frame = lsp.decodeNextJsonRpcFrame(recv_buf.items) catch |err| switch (err) {
                error.IncompleteFrame => break,
                else => {
                    malformed.* += 1;
                    const skip = skipCorruptFrame(recv_buf.items);
                    const rem = recv_buf.items.len - skip;
                    if (rem > 0) {
                        std.mem.copyForwards(u8, recv_buf.items[0..rem], recv_buf.items[skip..]);
                    }
                    recv_buf.items.len = rem;
                    continue;
                },
            };
            const payload = try arena.dupe(u8, frame.payload);
            const remaining = recv_buf.items.len - frame.consumed;
            if (remaining > 0) {
                std.mem.copyForwards(u8, recv_buf.items[0..remaining], recv_buf.items[frame.consumed..]);
            }
            recv_buf.items.len = remaining;

            const resp_id = try applySinglePayload(arena, payload, patches, malformed);
            if (resp_id) |rid| {
                if (rid == target_id) return .matched;
            }
        }

        if (recv_buf.items.len >= max_bytes) return .eof_or_error;

        const elapsed_ns = Io.Clock.awake.now(io).nanoseconds - start_ns;
        if (elapsed_ns >= budget_ns) return .timed_out;
        const rem_ms: u32 = @intCast(@max(@as(i128, 1), @divTrunc(budget_ns - elapsed_ns, std.time.ns_per_ms)));

        if (!poll.waitReadable(stdout_file.handle, rem_ms)) return .timed_out;

        var bufs = [_][]u8{&tmp};
        const n = stdout_file.readStreaming(io, &bufs) catch return .eof_or_error;
        if (n == 0) return .eof_or_error;
        try recv_buf.appendSlice(arena, tmp[0..n]);
    }
}

fn skipCorruptFrame(buf: []const u8) usize {
    if (std.mem.indexOfPos(u8, buf, 1, "Content-Length:")) |next_cl| {
        return next_cl;
    }
    return buf.len;
}

pub fn applyFramesToPatches(
    arena: std.mem.Allocator,
    raw_out: []const u8,
    patches: []lsp.LspPatch,
) !usize {
    var offset: usize = 0;
    var malformed: usize = 0;
    while (offset < raw_out.len) {
        const frame = lsp.decodeNextJsonRpcFrame(raw_out[offset..]) catch |err| switch (err) {
            error.IncompleteFrame => break,
            else => {
                malformed += 1;
                offset += skipCorruptFrame(raw_out[offset..]);
                continue;
            },
        };
        offset += frame.consumed;
        _ = try applySinglePayload(arena, frame.payload, patches, &malformed);
    }
    return malformed;
}

fn applySinglePayload(
    arena: std.mem.Allocator,
    payload: []const u8,
    patches: []lsp.LspPatch,
    malformed: *usize,
) !?i64 {
    const parsed = std.json.parseFromSlice(std.json.Value, arena, payload, .{}) catch |err| {
        if (err == error.OutOfMemory) return err;
        malformed.* += 1;
        return null;
    };
    const obj = switch (parsed.value) {
        .object => |o| o,
        else => return null,
    };
    const id_val = obj.get("id") orelse return null;
    const resp_id: i64 = switch (id_val) {
        .integer => |n| n,
        else => return null,
    };
    if (resp_id < 1 or resp_id > @as(i64, @intCast(patches.len))) return resp_id;
    const idx: usize = @intCast(resp_id - 1);

    if (obj.get("error") != null) {
        patches[idx].status = .not_found;
        return resp_id;
    }
    if (obj.get("result")) |res| {
        if (extractLocation(res)) |loc| {
            patches[idx].target_uri = try arena.dupe(u8, loc.uri);
            patches[idx].target_line = loc.line;
            patches[idx].target_col = loc.col;
            patches[idx].status = .resolved;
        } else {
            patches[idx].status = .not_found;
        }
    }
    return resp_id;
}

const ExtractedLocation = struct {
    uri: []const u8,
    line: u32,
    col: u32,
};

fn extractLocation(res: std.json.Value) ?ExtractedLocation {
    return switch (res) {
        .object => |o| extractLocationFromObject(o),
        .array => |arr| blk: {
            for (arr.items) |item| {
                if (item == .object) {
                    if (extractLocationFromObject(item.object)) |loc| break :blk loc;
                }
            }
            break :blk null;
        },
        else => null,
    };
}

fn extractLocationFromObject(obj: std.json.ObjectMap) ?ExtractedLocation {
    const uri_val = obj.get("uri") orelse obj.get("targetUri") orelse return null;
    const uri_str = switch (uri_val) {
        .string => |s| s,
        else => return null,
    };
    if (uri_str.len == 0) return null;

    const range_val = obj.get("range") orelse obj.get("targetSelectionRange") orelse obj.get("targetRange");
    const pos = if (range_val) |rv| extractStartPos(rv) else StartPos{};
    return .{ .uri = uri_str, .line = pos.line, .col = pos.col };
}

const StartPos = struct {
    line: u32 = 0,
    col: u32 = 0,
};

fn extractStartPos(range_val: std.json.Value) StartPos {
    const range_obj = switch (range_val) {
        .object => |o| o,
        else => return .{},
    };
    const start_val = range_obj.get("start") orelse return .{};
    const start_obj = switch (start_val) {
        .object => |o| o,
        else => return .{},
    };
    const line: u32 = if (start_obj.get("line")) |lv| switch (lv) {
        .integer => |n| if (n >= 0) @intCast(n + 1) else 0,
        else => 0,
    } else 0;
    const col: u32 = if (start_obj.get("character")) |cv| switch (cv) {
        .integer => |n| if (n >= 0) @intCast(n + 1) else 0,
        else => 0,
    } else 0;
    return .{ .line = line, .col = col };
}

test "applyFramesToPatches recovers from corrupt headers and resolves Location/LocationLink with col" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var patches = [_]lsp.LspPatch{
        .{ .req_id = 0, .status = .not_found },
        .{ .req_id = 1, .status = .not_found },
        .{ .req_id = 2, .status = .not_found },
        .{ .req_id = 3, .status = .not_found },
    };

    var framed: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer framed.deinit();
    try framed.writer.writeAll("Bad-Header: oops\r\n\r\n");
    try lsp.encodeJsonRpcFrame(&framed.writer, "{\"jsonrpc\":\"2.0\",\"id\": 1,\"result\": [{\"uri\":\"file:///repo/src/a.rs\",\"range\":{\"start\":{\"line\":9,\"character\":19}}}]}");
    try lsp.encodeJsonRpcFrame(&framed.writer, "{malformed-json");
    try lsp.encodeJsonRpcFrame(&framed.writer, "{\"jsonrpc\":\"2.0\",\"id\": 2,\"error\": {\"code\":-32601,\"message\":\"not found\"}}");
    try lsp.encodeJsonRpcFrame(&framed.writer, "{\"jsonrpc\":\"2.0\",\"id\": 3,\"result\": null}");
    try lsp.encodeJsonRpcFrame(&framed.writer, "{\"jsonrpc\":\"2.0\",\"id\": 4,\"result\": {\"targetUri\":\"file:///repo/src/b.rs\",\"targetSelectionRange\":{\"start\":{\"line\":3,\"character\":4}}}}");

    const malformed = try applyFramesToPatches(arena, framed.written(), &patches);
    try std.testing.expectEqual(@as(usize, 2), malformed);
    try std.testing.expectEqual(lsp.PatchStatus.resolved, patches[0].status);
    try std.testing.expectEqualStrings("file:///repo/src/a.rs", patches[0].target_uri.?);
    try std.testing.expectEqual(@as(u32, 10), patches[0].target_line);
    try std.testing.expectEqual(@as(u32, 20), patches[0].target_col);
    try std.testing.expectEqual(lsp.PatchStatus.not_found, patches[1].status);
    try std.testing.expectEqual(lsp.PatchStatus.not_found, patches[2].status);
    try std.testing.expectEqual(lsp.PatchStatus.resolved, patches[3].status);
    try std.testing.expectEqual(@as(u32, 4), patches[3].target_line);
    try std.testing.expectEqual(@as(u32, 5), patches[3].target_col);

    var g = ir.SemanticGraph.init(arena);
    const fa = try g.addContainer(.file, ir.NULL_IDX, "a.rs", "src/a.rs", @splat(1));
    const fb = try g.addContainer(.file, ir.NULL_IDX, "b.rs", "src/b.rs", @splat(2));
    _ = try g.upsertNode(.@"struct", .public, fa, "First", "a::First", "struct", .{ .file_node = fa, .line = 10, .col = 1 });
    const ea2 = try g.upsertNode(.@"struct", .public, fa, "Second", "a::Second", "struct", .{ .file_node = fa, .line = 10, .col = 20 });
    const eb = try g.upsertNode(.trait, .public, fb, "Beta", "b::Beta", "trait", .{ .file_node = fb, .line = 4, .col = 5 });

    try std.testing.expectEqual(@as(?ir.NodeId, ea2), resolveTargetNode(&g, "/repo", patches[0].target_uri.?, patches[0].target_line, patches[0].target_col, "Second"));
    try std.testing.expectEqual(@as(?ir.NodeId, eb), resolveTargetNode(&g, "/repo", patches[3].target_uri.?, patches[3].target_line, patches[3].target_col, "Beta"));
    try std.testing.expectEqual(@as(?ir.NodeId, null), resolveTargetNode(&g, "/repo", "file:///repo/src/bar/a.rs", 10, 20, "Second"));
}

test "resolveRefsWithLsp degrades gracefully when server binary is missing" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const refs = [_]extract.UnresolvedRef{.{
        .req_id = 0,
        .file_node = 0,
        .line = 10,
        .col = 4,
        .from_node = 0,
        .kind = .depends_on,
        .raw_target = "ExternalType",
    }};
    const paths = [_][]const u8{"src/a.rs"};

    const patches = try resolveRefsWithLsp(arena, std.testing.io, .{
        .language_id = "rust",
        .workspace_root = ".",
        .argv = &.{"nonexistent-lsp-binary-12345"},
    }, &refs, &paths);

    try std.testing.expectEqual(@as(usize, 1), patches.len);
    try std.testing.expectEqual(lsp.PatchStatus.server_missing, patches[0].status);
}

test "applyLspResolution skips when extract_mode is syntax_only" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var g = ir.SemanticGraph.init(arena);
    const f = try g.addContainer(.file, ir.NULL_IDX, "a.rs", "src/a.rs", @splat(1));
    const e = try g.upsertNode(.@"struct", .public, f, "A", "a::A", "struct", .{ .file_node = f, .line = 1 });

    const refs = [_]extract.UnresolvedRef{.{
        .req_id = 0,
        .file_node = f,
        .line = 2,
        .col = 1,
        .from_node = e,
        .kind = .depends_on,
        .raw_target = "String",
    }};

    const summary = try applyLspResolution(arena, std.testing.io, &g, &refs, .{
        .project_name = "demo",
        .extract_mode = .syntax_only,
    });
    try std.testing.expectEqual(@as(usize, 1), summary.remaining_unresolved);
    try std.testing.expectEqual(@as(usize, 0), summary.servers_missing);
}

test "end-to-end Tier 2 LSP subprocess resolves .exact_lsp and L2 cache avoids respawn" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const io = std.testing.io;

    const tmp_root = "/tmp/codemap_lsp_e2e_test";
    Io.Dir.cwd().deleteTree(io, tmp_root) catch {};
    defer Io.Dir.cwd().deleteTree(io, tmp_root) catch {};
    try Io.Dir.cwd().createDirPath(io, tmp_root ++ "/src");

    const caller_src = "pub struct Caller { target: Target }\n";
    const target_src = "// header\n// line 2\npub trait Target {}\n";
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp_root ++ "/src/caller.rs", .data = caller_src });
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp_root ++ "/src/target.rs", .data = target_src });

    const spawn_log = tmp_root ++ "/spawns.log";
    const mock_script_path = tmp_root ++ "/mock_lsp.py";
    const mock_script =
        \\import json, sys
        \\spawn_log = sys.argv[1]
        \\target_uri = sys.argv[2]
        \\with open(spawn_log, "a") as f:
        \\    f.write("spawn\n")
        \\def read_msg():
        \\    headers = {}
        \\    while True:
        \\        line = sys.stdin.buffer.readline()
        \\        if not line:
        \\            return None
        \\        if line in (b"\r\n", b"\n"):
        \\            break
        \\        k, v = line.decode("ascii").split(":", 1)
        \\        headers[k.strip().lower()] = v.strip()
        \\    cl = int(headers.get("content-length", "0"))
        \\    if cl <= 0:
        \\        return None
        \\    return json.loads(sys.stdin.buffer.read(cl).decode("utf-8"))
        \\def send_msg(obj):
        \\    body = json.dumps(obj).encode("utf-8")
        \\    sys.stdout.buffer.write(f"Content-Length: {len(body)}\r\n\r\n".encode("ascii") + body)
        \\    sys.stdout.buffer.flush()
        \\while True:
        \\    msg = read_msg()
        \\    if msg is None:
        \\        break
        \\    method = msg.get("method")
        \\    mid = msg.get("id")
        \\    if method == "initialize":
        \\        send_msg({"jsonrpc": "2.0", "id": mid, "result": {"capabilities": {"definitionProvider": True}}})
        \\    elif method == "textDocument/definition":
        \\        send_msg({"jsonrpc": "2.0", "id": mid, "result": [{"uri": target_uri, "range": {"start": {"line": 2, "character": 10}, "end": {"line": 2, "character": 16}}}]})
        \\    elif method == "shutdown":
        \\        send_msg({"jsonrpc": "2.0", "id": mid, "result": None})
        \\    elif method == "exit":
        \\        break
        \\
    ;
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = mock_script_path, .data = mock_script });

    const target_uri = "file://" ++ tmp_root ++ "/src/target.rs";
    const server_cmd = [_][]const u8{ "python3", mock_script_path, spawn_log, target_uri };
    const cfg: config.Config = .{
        .project_name = "lsp-e2e",
        .project_root = tmp_root,
        .extract_mode = .hybrid,
        .lsp_timeout_ms = 5000,
    };

    // Cold run: spawns mock LSP, resolves .exact_lsp edge, writes L2 cache.
    var g1 = ir.SemanticGraph.init(arena);
    const f_caller1 = try g1.addContainer(.file, ir.NULL_IDX, "caller.rs", "src/caller.rs", @splat(11));
    const f_target1 = try g1.addContainer(.file, ir.NULL_IDX, "target.rs", "src/target.rs", @splat(22));
    const e_caller1 = try g1.upsertNode(.@"struct", .public, f_caller1, "Caller", "caller::Caller", "struct", .{ .file_node = f_caller1, .line = 1, .col = 12 });
    const e_target1 = try g1.upsertNode(.trait, .public, f_target1, "Target", "target::Target", "trait", .{ .file_node = f_target1, .line = 3, .col = 11 });
    const refs1 = [_]extract.UnresolvedRef{.{
        .req_id = 0,
        .file_node = f_caller1,
        .line = 1,
        .col = 29,
        .from_node = e_caller1,
        .kind = .composes,
        .raw_target = "Target",
    }};

    const s1 = try applyLspResolutionInternal(arena, io, &g1, &refs1, cfg, true, &server_cmd);
    try std.testing.expectEqual(@as(usize, 1), s1.attempted);
    try std.testing.expectEqual(@as(usize, 1), s1.resolved);
    try std.testing.expectEqual(@as(usize, 0), s1.remaining_unresolved);
    try std.testing.expectEqual(@as(usize, 0), s1.servers_missing);
    try std.testing.expectEqual(@as(usize, 1), g1.edges.items.len);
    try std.testing.expect(g1.edges.items[0].resolution == .exact_lsp);
    try std.testing.expectEqual(e_caller1, g1.edges.items[0].from);
    try std.testing.expectEqual(e_target1, g1.edges.items[0].to);

    const log_after_cold = try Io.Dir.cwd().readFileAlloc(io, spawn_log, arena, .limited(4096));
    try std.testing.expectEqualStrings("spawn\n", log_after_cold);

    // Warm run: hits L2 cache without spawning mock LSP again.
    var g2 = ir.SemanticGraph.init(arena);
    const f_caller2 = try g2.addContainer(.file, ir.NULL_IDX, "caller.rs", "src/caller.rs", @splat(11));
    const f_target2 = try g2.addContainer(.file, ir.NULL_IDX, "target.rs", "src/target.rs", @splat(22));
    const e_caller2 = try g2.upsertNode(.@"struct", .public, f_caller2, "Caller", "caller::Caller", "struct", .{ .file_node = f_caller2, .line = 1, .col = 12 });
    const e_target2 = try g2.upsertNode(.trait, .public, f_target2, "Target", "target::Target", "trait", .{ .file_node = f_target2, .line = 3, .col = 11 });
    const refs2 = [_]extract.UnresolvedRef{.{
        .req_id = 0,
        .file_node = f_caller2,
        .line = 1,
        .col = 29,
        .from_node = e_caller2,
        .kind = .composes,
        .raw_target = "Target",
    }};

    const s2 = try applyLspResolutionInternal(arena, io, &g2, &refs2, cfg, true, &server_cmd);
    try std.testing.expectEqual(@as(usize, 1), s2.resolved);
    try std.testing.expectEqual(@as(usize, 0), s2.remaining_unresolved);
    try std.testing.expectEqual(@as(usize, 1), g2.edges.items.len);
    try std.testing.expect(g2.edges.items[0].resolution == .exact_lsp);
    try std.testing.expectEqual(e_caller2, g2.edges.items[0].from);
    try std.testing.expectEqual(e_target2, g2.edges.items[0].to);

    // Spawn count must still be 1 (zero subprocesses spawned on L2 cache hit).
    const log_after_warm = try Io.Dir.cwd().readFileAlloc(io, spawn_log, arena, .limited(4096));
    try std.testing.expectEqualStrings("spawn\n", log_after_warm);
}
