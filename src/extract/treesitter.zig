const std = @import("std");
const builtin = @import("builtin");
const build_options = @import("build_options");
const workspace = @import("../workspace/root.zig");
const ir = @import("../ir/root.zig");
const extract = @import("types.zig");

pub const TSParser = opaque {};
pub const TSLanguage = opaque {};
pub const TSTree = opaque {};
pub const TSQuery = opaque {};
pub const TSQueryCursor = opaque {};

pub const TSPoint = extern struct {
    row: u32,
    column: u32,
};

pub const TSNode = extern struct {
    context: [4]u32,
    id: ?*const anyopaque,
    tree: ?*const TSTree,
};

pub const TSQueryCapture = extern struct {
    node: TSNode,
    index: u32,
};

pub const TSQueryMatch = extern struct {
    id: u32,
    pattern_index: u16,
    capture_count: u16,
    captures: [*]const TSQueryCapture,
};

extern "c" fn ts_parser_new() ?*TSParser;
extern "c" fn ts_parser_delete(self: *TSParser) void;
extern "c" fn ts_parser_set_language(self: *TSParser, language: ?*const TSLanguage) bool;
extern "c" fn ts_parser_parse_string(self: *TSParser, old_tree: ?*const TSTree, string: [*]const u8, length: u32) ?*TSTree;
extern "c" fn ts_tree_delete(self: *TSTree) void;
extern "c" fn ts_tree_root_node(self: *const TSTree) TSNode;
extern "c" fn ts_node_type(self: TSNode) [*:0]const u8;
extern "c" fn ts_node_is_null(self: TSNode) bool;
extern "c" fn ts_node_start_byte(self: TSNode) u32;
extern "c" fn ts_node_end_byte(self: TSNode) u32;
extern "c" fn ts_node_start_point(self: TSNode) TSPoint;
extern "c" fn ts_node_end_point(self: TSNode) TSPoint;
extern "c" fn ts_node_child_count(self: TSNode) u32;
extern "c" fn ts_node_named_child_count(self: TSNode) u32;
extern "c" fn ts_node_named_child(self: TSNode, child_index: u32) TSNode;
extern "c" fn ts_node_child_by_field_name(self: TSNode, name: [*]const u8, name_length: u32) TSNode;
extern "c" fn ts_query_new(
    language: *const TSLanguage,
    source: [*]const u8,
    source_len: u32,
    error_offset: *u32,
    error_type: *u32,
) ?*TSQuery;
extern "c" fn ts_query_delete(self: *TSQuery) void;
extern "c" fn ts_query_capture_name_for_id(self: *const TSQuery, index: u32, length: *u32) [*]const u8;
extern "c" fn ts_query_cursor_new() ?*TSQueryCursor;
extern "c" fn ts_query_cursor_delete(self: *TSQueryCursor) void;
extern "c" fn ts_query_cursor_exec(self: *TSQueryCursor, query: *const TSQuery, node: TSNode) void;
extern "c" fn ts_query_cursor_next_match(self: *TSQueryCursor, match: *TSQueryMatch) bool;
extern "c" fn ts_query_cursor_next_capture(self: *TSQueryCursor, match: *TSQueryMatch, capture_index: *u32) bool;

// Bundled C grammars compiled via build.zig when -Dtreesitter=true
extern "c" fn tree_sitter_rust() *const TSLanguage;
extern "c" fn tree_sitter_go() *const TSLanguage;
extern "c" fn tree_sitter_typescript() *const TSLanguage;
extern "c" fn tree_sitter_python() *const TSLanguage;
extern "c" fn tree_sitter_java() *const TSLanguage;
extern "c" fn tree_sitter_cpp() *const TSLanguage;

pub const LanguageFn = *const fn () callconv(.c) *const TSLanguage;

pub const GrammarPack = struct {
    language: workspace.Language,
    ts_language_fn: LanguageFn,
    query_scm: []const u8,
};

pub const rust_query_scm =
    \\(struct_item name: (type_identifier) @type.name) @type.struct
    \\(enum_item name: (type_identifier) @type.name) @type.enum
    \\(trait_item name: (type_identifier) @type.name) @type.trait
;

pub const go_query_scm =
    \\(type_spec name: (type_identifier) @type.name type: (struct_type)) @type.struct
    \\(type_spec name: (type_identifier) @type.name type: (interface_type)) @type.interface
;

pub const ts_query_scm =
    \\(class_declaration name: (type_identifier) @type.name) @type.class
    \\(interface_declaration name: (type_identifier) @type.name) @type.interface
;

pub const zig_query_scm =
    \\(VarDecl (IDENTIFIER) @type.name (ContainerDecl)) @type.struct
;

pub fn queryForLanguage(lang: workspace.Language) ?[]const u8 {
    return switch (lang) {
        .rust => rust_query_scm,
        .go => go_query_scm,
        .typescript => ts_query_scm,
        .zig => zig_query_scm,
        else => null,
    };
}

pub const Tree = struct {
    raw: *TSTree,

    pub fn deinit(self: *Tree) void {
        ts_tree_delete(self.raw);
    }

    pub fn rootNode(self: *const Tree) Node {
        return .{ .raw = ts_tree_root_node(self.raw) };
    }
};

pub const Node = struct {
    raw: TSNode,

    pub fn isNull(self: Node) bool {
        return ts_node_is_null(self.raw);
    }

    pub fn kind(self: Node) []const u8 {
        return std.mem.span(ts_node_type(self.raw));
    }

    pub fn startByte(self: Node) u32 {
        return ts_node_start_byte(self.raw);
    }

    pub fn endByte(self: Node) u32 {
        return ts_node_end_byte(self.raw);
    }

    pub fn startPoint(self: Node) TSPoint {
        return ts_node_start_point(self.raw);
    }

    pub fn endPoint(self: Node) TSPoint {
        return ts_node_end_point(self.raw);
    }

    pub fn slice(self: Node, source: []const u8) []const u8 {
        const s = @min(@as(usize, self.startByte()), source.len);
        const e = @min(@as(usize, self.endByte()), source.len);
        if (e < s) return "";
        return source[s..e];
    }

    pub fn namedChildCount(self: Node) u32 {
        return ts_node_named_child_count(self.raw);
    }

    pub fn namedChild(self: Node, idx: u32) Node {
        return .{ .raw = ts_node_named_child(self.raw, idx) };
    }

    pub fn childByFieldName(self: Node, name: []const u8) ?Node {
        const child = ts_node_child_by_field_name(self.raw, name.ptr, @intCast(name.len));
        if (ts_node_is_null(child)) return null;
        return .{ .raw = child };
    }
};

pub const Query = struct {
    raw: *TSQuery,

    pub fn init(lang: *const TSLanguage, source: []const u8) !Query {
        var err_offset: u32 = 0;
        var err_type: u32 = 0;
        const q = ts_query_new(lang, source.ptr, @intCast(source.len), &err_offset, &err_type) orelse {
            return error.TreeSitterQueryCompileFailed;
        };
        return .{ .raw = q };
    }

    pub fn deinit(self: *Query) void {
        ts_query_delete(self.raw);
    }

    pub fn captureName(self: *const Query, index: u32) []const u8 {
        var len: u32 = 0;
        const ptr = ts_query_capture_name_for_id(self.raw, index, &len);
        return ptr[0..len];
    }
};

pub const QueryCursor = struct {
    raw: *TSQueryCursor,

    pub fn init() !QueryCursor {
        const c = ts_query_cursor_new() orelse return error.TreeSitterCursorFailed;
        return .{ .raw = c };
    }

    pub fn deinit(self: *QueryCursor) void {
        ts_query_cursor_delete(self.raw);
    }

    pub fn exec(self: *QueryCursor, query: *const Query, root: Node) void {
        ts_query_cursor_exec(self.raw, query.raw, root.raw);
    }

    pub fn nextMatch(self: *QueryCursor) ?TSQueryMatch {
        var m: TSQueryMatch = undefined;
        if (!ts_query_cursor_next_match(self.raw, &m)) return null;
        return m;
    }

    pub fn nextCapture(self: *QueryCursor, out_match: *TSQueryMatch) ?u32 {
        var cap_idx: u32 = 0;
        if (!ts_query_cursor_next_capture(self.raw, out_match, &cap_idx)) return null;
        return cap_idx;
    }
};

pub const Parser = struct {
    raw: *TSParser,

    pub fn init() !Parser {
        if (!build_options.has_treesitter) return error.TreeSitterDisabled;
        const p = ts_parser_new() orelse return error.TreeSitterInitFailed;
        return .{ .raw = p };
    }

    pub fn deinit(self: *Parser) void {
        ts_parser_delete(self.raw);
    }

    pub fn setLanguage(self: *Parser, lang: *const TSLanguage) bool {
        return ts_parser_set_language(self.raw, lang);
    }

    pub fn parseString(self: *Parser, source: []const u8) !Tree {
        const t = ts_parser_parse_string(self.raw, null, source.ptr, @intCast(source.len)) orelse {
            return error.TreeSitterParseFailed;
        };
        return .{ .raw = t };
    }
};

fn bundledLanguage(lang: workspace.Language) ?*const TSLanguage {
    if (!build_options.has_bundled_grammars) return null;
    return switch (lang) {
        .rust => tree_sitter_rust(),
        .go => tree_sitter_go(),
        .typescript => tree_sitter_typescript(),
        .python => tree_sitter_python(),
        .java => tree_sitter_java(),
        .cpp => tree_sitter_cpp(),
        else => null,
    };
}

fn dynLibSuffix() []const u8 {
    return switch (builtin.os.tag) {
        .macos => ".dylib",
        .windows => ".dll",
        else => ".so",
    };
}

fn languageSymbolName(lang: workspace.Language) ?[:0]const u8 {
    return switch (lang) {
        .rust => "tree_sitter_rust",
        .go => "tree_sitter_go",
        .typescript => "tree_sitter_typescript",
        .zig => "tree_sitter_zig",
        .python => "tree_sitter_python",
        .java => "tree_sitter_java",
        .cpp => "tree_sitter_cpp",
        .unknown => null,
    };
}

fn languageLibStem(lang: workspace.Language) ?[]const u8 {
    return switch (lang) {
        .rust => "libtree-sitter-rust",
        .go => "libtree-sitter-go",
        .typescript => "libtree-sitter-typescript",
        .zig => "libtree-sitter-zig",
        .python => "libtree-sitter-python",
        .java => "libtree-sitter-java",
        .cpp => "libtree-sitter-cpp",
        .unknown => null,
    };
}

/// Primary Tier 1 Tree-sitter extractor.
/// Uses bundled C grammars (Rust, Go, TypeScript) out of the box, or dynamic grammars
/// from `CODEMAP_GRAMMAR_DIR`. Returns `false` if no Tree-sitter grammar applies
/// (e.g. Zig uses native `std.zig.Ast.parse`; Wave 2 languages use structural extractors).
pub fn tryExtractFile(
    g: *ir.SemanticGraph,
    file_node: ir.NodeId,
    file: workspace.FileEntry,
    unresolved: *std.ArrayList(extract.UnresolvedRef),
    req_id: *u32,
    scratch: std.mem.Allocator,
) !bool {
    if (!build_options.has_treesitter) return false;

    if (bundledLanguage(file.language)) |ts_lang| {
        var parser = try Parser.init();
        defer parser.deinit();
        if (!parser.setLanguage(ts_lang)) return error.TreeSitterLanguageMismatch;

        var tree = try parser.parseString(file.bytes);
        defer tree.deinit();

        switch (file.language) {
            .rust => try extractRustTree(g, file_node, file, tree.rootNode(), unresolved, req_id, scratch),
            .go => try extractGoTree(g, file_node, file, tree.rootNode(), unresolved, req_id, scratch),
            .typescript => try extractTsTree(g, file_node, file, tree.rootNode(), unresolved, req_id, scratch),
            .python => try extractPythonTree(g, file_node, file, tree.rootNode(), unresolved, req_id, scratch),
            .java => try extractJavaTree(g, file_node, file, tree.rootNode(), unresolved, req_id, scratch),
            .cpp => try extractCppTree(g, file_node, file, tree.rootNode(), unresolved, req_id, scratch),
            else => return false,
        }
        return true;
    }

    // Optional dynamic grammar loading when CODEMAP_GRAMMAR_DIR is set
    const query_scm = queryForLanguage(file.language) orelse return false;
    const sym_name = languageSymbolName(file.language) orelse return false;
    const lib_stem = languageLibStem(file.language) orelse return false;

    const grammar_dir_z = std.c.getenv("CODEMAP_GRAMMAR_DIR") orelse return false;
    const grammar_dir = std.mem.span(grammar_dir_z);
    if (grammar_dir.len == 0) return false;

    const lib_name = try std.fmt.allocPrint(scratch, "{s}{s}", .{ lib_stem, dynLibSuffix() });
    const lib_path = try std.fs.path.join(scratch, &.{ grammar_dir, lib_name });
    var lib = std.DynLib.open(lib_path) catch return false;
    defer lib.close();

    const lang_fn = lib.lookup(LanguageFn, sym_name) orelse return false;
    try extractWithGrammar(g, file_node, file, lang_fn(), query_scm, unresolved, req_id);
    return true;
}

// ---------------------------------------------------------------------------
// Bundled Tree-sitter CST Extractors (Rust, Go, TypeScript)
// ---------------------------------------------------------------------------

fn makeSpan(file_node: ir.NodeId, node: Node) ir.SourceSpan {
    const sp = node.startPoint();
    const ep = node.endPoint();
    return .{
        .file_node = file_node,
        .line = sp.row + 1,
        .col = sp.column + 1,
        .end_line = ep.row + 1,
        .end_col = ep.column + 1,
    };
}

fn moduleStem(rel_path: []const u8) []const u8 {
    const dot = std.mem.lastIndexOfScalar(u8, rel_path, '.') orelse rel_path.len;
    return rel_path[0..dot];
}

fn isUpperStart(s: []const u8) bool {
    return s.len > 0 and s[0] >= 'A' and s[0] <= 'Z';
}

fn firstIdent(s: []const u8) []const u8 {
    const trimmed = std.mem.trimStart(u8, s, " \t&*[]");
    var end: usize = 0;
    while (end < trimmed.len) : (end += 1) {
        const c = trimmed[end];
        const ok = (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9') or c == '_';
        if (!ok) break;
    }
    return trimmed[0..end];
}

fn firstLineTrimmed(s: []const u8) []const u8 {
    const nl = std.mem.indexOfScalar(u8, s, '\n') orelse s.len;
    return std.mem.trim(u8, s[0..nl], " \t\r{;");
}

fn rustVisibility(node: Node) ir.Visibility {
    const n = node.namedChildCount();
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        if (std.mem.eql(u8, node.namedChild(i).kind(), "visibility_modifier")) return .public;
    }
    return .private;
}

fn emitFileDep(
    g: *ir.SemanticGraph,
    file_node: ir.NodeId,
    from_rel_path: []const u8,
    target_hint: []const u8,
    line: u32,
    col: u32,
    seen_files: *std.StringHashMapUnmanaged(void),
    unresolved: *std.ArrayList(extract.UnresolvedRef),
    req_id: *u32,
    scratch: std.mem.Allocator,
) !void {
    if (target_hint.len == 0) return;
    if (std.mem.eql(u8, target_hint, from_rel_path) or std.mem.eql(u8, target_hint, moduleStem(from_rel_path))) return;
    const gop = try seen_files.getOrPut(scratch, target_hint);
    if (gop.found_existing) return;
    try unresolved.append(g.arena, .{
        .req_id = req_id.*,
        .file_node = file_node,
        .line = line,
        .col = col,
        .from_node = file_node,
        .kind = .depends_on,
        .raw_target = try std.fmt.allocPrint(g.arena, "file::{s}", .{target_hint}),
    });
    req_id.* += 1;
}

fn collectRustImports(
    g: *ir.SemanticGraph,
    file_node: ir.NodeId,
    scratch: std.mem.Allocator,
    file: workspace.FileEntry,
    root: Node,
    symbol_imports: *std.StringHashMapUnmanaged([]const u8),
    seen_files: *std.StringHashMapUnmanaged(void),
    unresolved: *std.ArrayList(extract.UnresolvedRef),
    req_id: *u32,
) !void {
    const n = root.namedChildCount();
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        const ch = root.namedChild(i);
        if (!std.mem.eql(u8, ch.kind(), "use_declaration")) continue;
        const raw = std.mem.trim(u8, ch.slice(file.bytes), " \t\r\n;");
        const after_use = if (std.mem.indexOf(u8, raw, "use ")) |u_idx| std.mem.trimStart(u8, raw[u_idx + 4 ..], " \t") else continue;
        const sp = ch.startPoint();
        try parseRustUseExpr(g, file_node, scratch, file.rel_path, "", after_use, sp.row + 1, sp.column + 1, symbol_imports, seen_files, unresolved, req_id);
    }
}

fn parseRustUseExpr(
    g: *ir.SemanticGraph,
    file_node: ir.NodeId,
    scratch: std.mem.Allocator,
    from_rel_path: []const u8,
    prefix: []const u8,
    expr_raw: []const u8,
    line: u32,
    col: u32,
    symbol_imports: *std.StringHashMapUnmanaged([]const u8),
    seen_files: *std.StringHashMapUnmanaged(void),
    unresolved: *std.ArrayList(extract.UnresolvedRef),
    req_id: *u32,
) !void {
    const expr = std.mem.trim(u8, expr_raw, " \t\r\n");
    if (expr.len == 0) return;
    if (std.mem.indexOfScalar(u8, expr, '{')) |lb| {
        if (std.mem.lastIndexOfScalar(u8, expr, '}')) |rb| {
            const head = std.mem.trimEnd(u8, expr[0..lb], ": \t");
            const combined_prefix = if (prefix.len > 0 and head.len > 0)
                try std.fmt.allocPrint(scratch, "{s}::{s}", .{ prefix, head })
            else if (head.len > 0)
                head
            else
                prefix;
            var it = std.mem.splitScalar(u8, expr[lb + 1 .. rb], ',');
            while (it.next()) |item| {
                try parseRustUseExpr(g, file_node, scratch, from_rel_path, combined_prefix, item, line, col, symbol_imports, seen_files, unresolved, req_id);
            }
            return;
        }
    }
    var path_part = expr;
    var alias_override: ?[]const u8 = null;
    if (std.mem.indexOf(u8, expr, " as ")) |as_idx| {
        path_part = std.mem.trim(u8, expr[0..as_idx], " \t");
        alias_override = firstIdent(expr[as_idx + 4 ..]);
    }
    const full = if (prefix.len > 0) try std.fmt.allocPrint(scratch, "{s}::{s}", .{ prefix, path_part }) else path_part;
    const last_sep = std.mem.lastIndexOf(u8, full, "::") orelse return;
    const mod_part = full[0..last_sep];
    const sym = firstIdent(full[last_sep + 2 ..]);

    const path_hint = try resolveRustModuleHint(scratch, from_rel_path, mod_part);
    if (path_hint.len > 0) {
        try emitFileDep(g, file_node, from_rel_path, path_hint, line, col, seen_files, unresolved, req_id, scratch);
        if (sym.len > 0 and isUpperStart(sym)) {
            const alias = alias_override orelse sym;
            const target = try std.fmt.allocPrint(scratch, "{s}::{s}", .{ path_hint, sym });
            try symbol_imports.put(scratch, alias, target);
        }
    }
}

fn resolveRustModuleHint(scratch: std.mem.Allocator, from_rel_path: []const u8, mod_part: []const u8) ![]const u8 {
    var parts: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitSequence(u8, mod_part, "::");
    const first = it.next() orelse return "";
    if (std.mem.eql(u8, first, "crate")) {
        if (std.mem.startsWith(u8, from_rel_path, "src/")) try parts.append(scratch, "src");
    } else if (std.mem.eql(u8, first, "super")) {
        if (std.fs.path.dirname(from_rel_path)) |dir| {
            if (!std.mem.eql(u8, dir, ".")) {
                var dit = std.mem.splitScalar(u8, dir, '/');
                while (dit.next()) |seg| if (seg.len > 0) try parts.append(scratch, seg);
                if (std.mem.endsWith(u8, from_rel_path, "/mod.rs") or std.mem.eql(u8, from_rel_path, "mod.rs")) {
                    if (parts.items.len > 0) parts.items.len -= 1;
                }
            }
        }
    } else if (std.mem.eql(u8, first, "self")) {
        if (std.fs.path.dirname(from_rel_path)) |dir| {
            if (!std.mem.eql(u8, dir, ".")) {
                var dit = std.mem.splitScalar(u8, dir, '/');
                while (dit.next()) |seg| if (seg.len > 0) try parts.append(scratch, seg);
            }
        }
    } else {
        return "";
    }
    while (it.next()) |seg| {
        if (seg.len == 0) continue;
        if (std.mem.eql(u8, seg, "super")) {
            if (parts.items.len > 0) parts.items.len -= 1;
        } else {
            try parts.append(scratch, seg);
        }
    }
    var out: std.ArrayList(u8) = .empty;
    for (parts.items, 0..) |seg, idx| {
        if (idx > 0) try out.append(scratch, '/');
        try out.appendSlice(scratch, seg);
    }
    return out.toOwnedSlice(scratch);
}

fn extractRustTree(
    g: *ir.SemanticGraph,
    file_node: ir.NodeId,
    file: workspace.FileEntry,
    root: Node,
    unresolved: *std.ArrayList(extract.UnresolvedRef),
    req_id: *u32,
    scratch: std.mem.Allocator,
) !void {
    const stem = moduleStem(file.rel_path);
    var symbol_imports: std.StringHashMapUnmanaged([]const u8) = .{};
    var seen_files: std.StringHashMapUnmanaged(void) = .{};
    try collectRustImports(g, file_node, scratch, file, root, &symbol_imports, &seen_files, unresolved, req_id);

    const n_children = root.namedChildCount();
    var i: u32 = 0;
    while (i < n_children) : (i += 1) {
        const child = root.namedChild(i);
        const k = child.kind();

        if (std.mem.eql(u8, k, "struct_item") or std.mem.eql(u8, k, "enum_item") or std.mem.eql(u8, k, "trait_item")) {
            const name_node = child.childByFieldName("name") orelse continue;
            const name = name_node.slice(file.bytes);
            if (name.len == 0) continue;

            const nk: ir.NodeKind = if (std.mem.eql(u8, k, "struct_item"))
                .@"struct"
            else if (std.mem.eql(u8, k, "enum_item"))
                .enum_sum
            else
                .trait;
            const vis = rustVisibility(child);
            const fqn = try std.fmt.allocPrint(g.arena, "{s}::{s}", .{ stem, name });
            const owner = try g.upsertNode(nk, vis, file_node, name, fqn, nk.stereotype(), makeSpan(file_node, child));

            if (child.childByFieldName("body")) |body| {
                const bn = body.namedChildCount();
                var bi: u32 = 0;
                while (bi < bn) : (bi += 1) {
                    const mem = body.namedChild(bi);
                    const mk = mem.kind();
                    if (std.mem.eql(u8, mk, "field_declaration")) {
                        const fn_node = mem.childByFieldName("name") orelse continue;
                        const fname = fn_node.slice(file.bytes);
                        const fvis = rustVisibility(mem);
                        const sig = firstLineTrimmed(mem.slice(file.bytes));
                        try g.addMember(owner, .field, fvis, fname, std.mem.trimEnd(u8, sig, ","));
                        if (mem.childByFieldName("type")) |tnode| {
                            const ftype = firstIdent(tnode.slice(file.bytes));
                            if (ftype.len > 0 and isUpperStart(ftype)) {
                                const target = symbol_imports.get(ftype) orelse ftype;
                                const sp = tnode.startPoint();
                                try unresolved.append(g.arena, .{
                                    .req_id = req_id.*,
                                    .file_node = file_node,
                                    .line = sp.row + 1,
                                    .col = sp.column + 1,
                                    .from_node = owner,
                                    .kind = .composes,
                                    .raw_target = try g.arena.dupe(u8, target),
                                });
                                req_id.* += 1;
                            }
                        }
                    } else if (std.mem.eql(u8, mk, "enum_variant")) {
                        if (mem.childByFieldName("name")) |vn| {
                            const vname = vn.slice(file.bytes);
                            try g.addMember(owner, .variant, .public, vname, vname);
                        }
                    } else if (std.mem.eql(u8, mk, "function_signature_item") or std.mem.eql(u8, mk, "function_item")) {
                        if (mem.childByFieldName("name")) |mn| {
                            const mname = mn.slice(file.bytes);
                            const mvis = if (nk == .trait) ir.Visibility.public else rustVisibility(mem);
                            try g.addMember(owner, .method, mvis, mname, firstLineTrimmed(mem.slice(file.bytes)));
                        }
                    }
                }
            }
        } else if (std.mem.eql(u8, k, "impl_item")) {
            const type_node = child.childByFieldName("type") orelse continue;
            const target_name = firstIdent(type_node.slice(file.bytes));
            if (target_name.len == 0) continue;

            const fqn = try std.fmt.allocPrint(g.arena, "{s}::{s}", .{ stem, target_name });
            const owner = try g.upsertNode(.@"struct", .public, file_node, target_name, fqn, "struct", makeSpan(file_node, child));

            const is_trait_impl = child.childByFieldName("trait") != null;
            if (child.childByFieldName("trait")) |trait_node| {
                const trait_name = firstIdent(trait_node.slice(file.bytes));
                if (trait_name.len > 0) {
                    const target = symbol_imports.get(trait_name) orelse trait_name;
                    const sp = trait_node.startPoint();
                    try unresolved.append(g.arena, .{
                        .req_id = req_id.*,
                        .file_node = file_node,
                        .line = sp.row + 1,
                        .col = sp.column + 1,
                        .from_node = owner,
                        .kind = .implements,
                        .raw_target = try g.arena.dupe(u8, target),
                    });
                    req_id.* += 1;
                }
            }

            if (child.childByFieldName("body")) |body| {
                const bn = body.namedChildCount();
                var bi: u32 = 0;
                while (bi < bn) : (bi += 1) {
                    const mem = body.namedChild(bi);
                    if (std.mem.eql(u8, mem.kind(), "function_item")) {
                        if (mem.childByFieldName("name")) |mn| {
                            const mname = mn.slice(file.bytes);
                            const mvis = if (is_trait_impl) ir.Visibility.public else rustVisibility(mem);
                            try g.addMember(owner, .method, mvis, mname, firstLineTrimmed(mem.slice(file.bytes)));
                        }
                    }
                }
            }
        }
    }
}

fn collectGoImports(
    g: *ir.SemanticGraph,
    file_node: ir.NodeId,
    from_rel_path: []const u8,
    scratch: std.mem.Allocator,
    src: []const u8,
    node: Node,
    pkg_imports: *std.StringHashMapUnmanaged([]const u8),
    seen_files: *std.StringHashMapUnmanaged(void),
    unresolved: *std.ArrayList(extract.UnresolvedRef),
    req_id: *u32,
) !void {
    if (std.mem.eql(u8, node.kind(), "import_spec")) {
        const path_node = node.childByFieldName("path") orelse return;
        const pkg_path = std.mem.trim(u8, path_node.slice(src), "\"`");
        if (pkg_path.len == 0) return;
        const sp = path_node.startPoint();
        try emitFileDep(g, file_node, from_rel_path, pkg_path, sp.row + 1, sp.column + 1, seen_files, unresolved, req_id, scratch);
        const alias = if (node.childByFieldName("name")) |nn| blk: {
            const a = nn.slice(src);
            if (std.mem.eql(u8, a, "_") or std.mem.eql(u8, a, ".")) return;
            break :blk a;
        } else blk: {
            const slash = std.mem.lastIndexOfScalar(u8, pkg_path, '/');
            break :blk if (slash) |idx| pkg_path[idx + 1 ..] else pkg_path;
        };
        if (alias.len > 0) try pkg_imports.put(scratch, alias, pkg_path);
        return;
    }
    const n = node.namedChildCount();
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        try collectGoImports(g, file_node, from_rel_path, scratch, src, node.namedChild(i), pkg_imports, seen_files, unresolved, req_id);
    }
}

fn extractGoTree(
    g: *ir.SemanticGraph,
    file_node: ir.NodeId,
    file: workspace.FileEntry,
    root: Node,
    unresolved: *std.ArrayList(extract.UnresolvedRef),
    req_id: *u32,
    scratch: std.mem.Allocator,
) !void {
    const stem = moduleStem(file.rel_path);
    var pkg_imports: std.StringHashMapUnmanaged([]const u8) = .{};
    var seen_files: std.StringHashMapUnmanaged(void) = .{};
    const n_children = root.namedChildCount();
    var i: u32 = 0;
    while (i < n_children) : (i += 1) {
        const child = root.namedChild(i);
        if (std.mem.eql(u8, child.kind(), "import_declaration")) {
            try collectGoImports(g, file_node, file.rel_path, scratch, file.bytes, child, &pkg_imports, &seen_files, unresolved, req_id);
        }
    }

    i = 0;
    while (i < n_children) : (i += 1) {
        const child = root.namedChild(i);
        const k = child.kind();

        if (std.mem.eql(u8, k, "type_declaration")) {
            const tn = child.namedChildCount();
            var ti: u32 = 0;
            while (ti < tn) : (ti += 1) {
                const spec = child.namedChild(ti);
                if (!std.mem.eql(u8, spec.kind(), "type_spec")) continue;
                const name_node = spec.childByFieldName("name") orelse continue;
                const type_node = spec.childByFieldName("type") orelse continue;
                const name = name_node.slice(file.bytes);
                if (name.len == 0) continue;

                const vis: ir.Visibility = if (isUpperStart(name)) .public else .package;
                const fqn = try std.fmt.allocPrint(g.arena, "{s}.{s}", .{ stem, name });
                const tk = type_node.kind();

                if (std.mem.eql(u8, tk, "struct_type")) {
                    const owner = try g.upsertNode(.@"struct", vis, file_node, name, fqn, "struct", makeSpan(file_node, spec));
                    try extractGoStructFields(g, file_node, file, owner, type_node, &pkg_imports, unresolved, req_id);
                } else if (std.mem.eql(u8, tk, "interface_type")) {
                    const owner = try g.upsertNode(.interface, vis, file_node, name, fqn, "interface", makeSpan(file_node, spec));
                    const in = type_node.namedChildCount();
                    var ii: u32 = 0;
                    while (ii < in) : (ii += 1) {
                        const elem = type_node.namedChild(ii);
                        if (std.mem.eql(u8, elem.kind(), "method_elem")) {
                            if (elem.childByFieldName("name")) |mn| {
                                const mname = mn.slice(file.bytes);
                                const mvis: ir.Visibility = if (isUpperStart(mname)) .public else .package;
                                try g.addMember(owner, .method, mvis, mname, firstLineTrimmed(elem.slice(file.bytes)));
                            }
                        }
                    }
                }
            }
        } else if (std.mem.eql(u8, k, "method_declaration")) {
            const recv = child.childByFieldName("receiver") orelse continue;
            const mname_node = child.childByFieldName("name") orelse continue;
            const mname = mname_node.slice(file.bytes);
            if (mname.len == 0) continue;

            const recv_text = recv.slice(file.bytes);
            const after_star = std.mem.lastIndexOfScalar(u8, recv_text, '*') orelse std.mem.lastIndexOfScalar(u8, recv_text, ' ');
            const type_name = if (after_star) |idx| firstIdent(recv_text[idx + 1 ..]) else firstIdent(recv_text);
            if (type_name.len == 0) continue;

            const mvis: ir.Visibility = if (isUpperStart(mname)) .public else .package;
            const fqn = try std.fmt.allocPrint(g.arena, "{s}.{s}", .{ stem, type_name });
            const owner = try g.upsertNode(.@"struct", .public, file_node, type_name, fqn, "struct", makeSpan(file_node, child));
            try g.addMember(owner, .method, mvis, mname, firstLineTrimmed(child.slice(file.bytes)));
        }
    }
}

fn extractGoStructFields(
    g: *ir.SemanticGraph,
    file_node: ir.NodeId,
    file: workspace.FileEntry,
    owner: ir.NodeId,
    struct_node: Node,
    pkg_imports: *const std.StringHashMapUnmanaged([]const u8),
    unresolved: *std.ArrayList(extract.UnresolvedRef),
    req_id: *u32,
) !void {
    const n = struct_node.namedChildCount();
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        const list = struct_node.namedChild(i);
        if (!std.mem.eql(u8, list.kind(), "field_declaration_list")) continue;
        const fn_count = list.namedChildCount();
        var fi: u32 = 0;
        while (fi < fn_count) : (fi += 1) {
            const fdecl = list.namedChild(fi);
            if (!std.mem.eql(u8, fdecl.kind(), "field_declaration")) continue;
            const fname_node = fdecl.childByFieldName("name") orelse continue;
            const ftype_node = fdecl.childByFieldName("type") orelse continue;
            const fname = fname_node.slice(file.bytes);
            const fvis: ir.Visibility = if (isUpperStart(fname)) .public else .package;
            try g.addMember(owner, .field, fvis, fname, firstLineTrimmed(fdecl.slice(file.bytes)));

            const raw_type = std.mem.trimStart(u8, ftype_node.slice(file.bytes), " \t*[]");
            const first = firstIdent(raw_type);
            if (first.len > 0 and first.len < raw_type.len and raw_type[first.len] == '.') {
                const sym = firstIdent(raw_type[first.len + 1 ..]);
                if (sym.len > 0 and isUpperStart(sym)) {
                    const target = if (pkg_imports.get(first)) |pkg_path|
                        try std.fmt.allocPrint(g.arena, "{s}::{s}", .{ pkg_path, sym })
                    else
                        try g.arena.dupe(u8, sym);
                    const sp = ftype_node.startPoint();
                    try unresolved.append(g.arena, .{
                        .req_id = req_id.*,
                        .file_node = file_node,
                        .line = sp.row + 1,
                        .col = sp.column + 1,
                        .from_node = owner,
                        .kind = .associates,
                        .raw_target = target,
                    });
                    req_id.* += 1;
                }
            } else if (first.len > 0 and isUpperStart(first)) {
                const sp = ftype_node.startPoint();
                try unresolved.append(g.arena, .{
                    .req_id = req_id.*,
                    .file_node = file_node,
                    .line = sp.row + 1,
                    .col = sp.column + 1,
                    .from_node = owner,
                    .kind = .associates,
                    .raw_target = try g.arena.dupe(u8, first),
                });
                req_id.* += 1;
            }
        }
    }
}

fn extractTsTree(
    g: *ir.SemanticGraph,
    file_node: ir.NodeId,
    file: workspace.FileEntry,
    root: Node,
    unresolved: *std.ArrayList(extract.UnresolvedRef),
    req_id: *u32,
    scratch: std.mem.Allocator,
) !void {
    const stem = moduleStem(file.rel_path);
    var symbol_imports: std.StringHashMapUnmanaged([]const u8) = .{};
    var seen_files: std.StringHashMapUnmanaged(void) = .{};

    // Pass 1: collect relative `import { ... } from "./..."` bindings for Tier 1.5
    const n_children = root.namedChildCount();
    var i: u32 = 0;
    while (i < n_children) : (i += 1) {
        const child = root.namedChild(i);
        if (std.mem.eql(u8, child.kind(), "import_statement")) {
            const src_node = child.childByFieldName("source") orelse continue;
            const spec = std.mem.trim(u8, src_node.slice(file.bytes), "\"'");
            if (spec.len == 0 or !std.mem.startsWith(u8, spec, ".")) continue;
            const resolved_path = try resolveRelativeImportPath(scratch, file.rel_path, spec, ".ts");
            const sp = child.startPoint();
            try emitFileDep(g, file_node, file.rel_path, resolved_path, sp.row + 1, sp.column + 1, &seen_files, unresolved, req_id, scratch);
            try collectTsNamedImports(scratch, file.bytes, child, resolved_path, &symbol_imports);
        }
    }

    // Pass 2: extract classes and interfaces (top-level or inside export_statement)
    i = 0;
    while (i < n_children) : (i += 1) {
        const child = root.namedChild(i);
        const k = child.kind();
        if (std.mem.eql(u8, k, "export_statement")) {
            if (child.childByFieldName("declaration")) |decl| {
                try extractTsDecl(g, file_node, file, stem, decl, .public, &symbol_imports, unresolved, req_id);
            }
        } else if (std.mem.eql(u8, k, "class_declaration") or std.mem.eql(u8, k, "interface_declaration")) {
            try extractTsDecl(g, file_node, file, stem, child, .private, &symbol_imports, unresolved, req_id);
        }
    }
}

fn collectTsNamedImports(
    scratch: std.mem.Allocator,
    src: []const u8,
    node: Node,
    resolved_path: []const u8,
    symbol_imports: *std.StringHashMapUnmanaged([]const u8),
) !void {
    if (std.mem.eql(u8, node.kind(), "import_specifier")) {
        const name_node = node.childByFieldName("name") orelse return;
        const orig = name_node.slice(src);
        const alias = if (node.childByFieldName("alias")) |an| an.slice(src) else orig;
        if (orig.len > 0 and alias.len > 0) {
            const target = try std.fmt.allocPrint(scratch, "{s}::{s}", .{ resolved_path, orig });
            try symbol_imports.put(scratch, alias, target);
        }
        return;
    }
    const n = node.namedChildCount();
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        try collectTsNamedImports(scratch, src, node.namedChild(i), resolved_path, symbol_imports);
    }
}

fn extractTsDecl(
    g: *ir.SemanticGraph,
    file_node: ir.NodeId,
    file: workspace.FileEntry,
    stem: []const u8,
    decl: Node,
    vis: ir.Visibility,
    symbol_imports: *const std.StringHashMapUnmanaged([]const u8),
    unresolved: *std.ArrayList(extract.UnresolvedRef),
    req_id: *u32,
) !void {
    const dk = decl.kind();
    const is_class = std.mem.eql(u8, dk, "class_declaration");
    const is_iface = std.mem.eql(u8, dk, "interface_declaration");
    if (!is_class and !is_iface) return;

    const name_node = decl.childByFieldName("name") orelse return;
    const name = name_node.slice(file.bytes);
    if (name.len == 0) return;

    const nk: ir.NodeKind = if (is_class) .class else .interface;
    const fqn = try std.fmt.allocPrint(g.arena, "{s}.{s}", .{ stem, name });
    const owner = try g.upsertNode(nk, vis, file_node, name, fqn, nk.stereotype(), makeSpan(file_node, decl));

    // Check heritage clauses (extends / implements)
    const dn = decl.namedChildCount();
    var di: u32 = 0;
    while (di < dn) : (di += 1) {
        const ch = decl.namedChild(di);
        const ck = ch.kind();
        if (std.mem.eql(u8, ck, "class_heritage") or std.mem.eql(u8, ck, "extends_type_clause")) {
            try extractTsHeritage(g, file_node, file, owner, ch, symbol_imports, unresolved, req_id);
        }
    }

    // Extract members from class_body / interface_body
    if (decl.childByFieldName("body")) |body| {
        const bn = body.namedChildCount();
        var bi: u32 = 0;
        while (bi < bn) : (bi += 1) {
            const mem = body.namedChild(bi);
            const mk = mem.kind();
            if (std.mem.eql(u8, mk, "method_definition") or std.mem.eql(u8, mk, "method_signature")) {
                const mn = mem.childByFieldName("name") orelse continue;
                const mname = mn.slice(file.bytes);
                const mvis = tsMemberVisibility(mem, file.bytes);
                try g.addMember(owner, .method, mvis, mname, firstLineTrimmed(mem.slice(file.bytes)));
            } else if (std.mem.eql(u8, mk, "public_field_definition") or std.mem.eql(u8, mk, "property_signature")) {
                const fn_node = mem.childByFieldName("name") orelse continue;
                const fname = fn_node.slice(file.bytes);
                const mvis = tsMemberVisibility(mem, file.bytes);
                try g.addMember(owner, .field, mvis, fname, firstLineTrimmed(mem.slice(file.bytes)));
                if (mem.childByFieldName("type")) |type_ann| {
                    const raw_t = std.mem.trimStart(u8, type_ann.slice(file.bytes), ": \t");
                    const ftype = firstIdent(raw_t);
                    if (ftype.len > 0 and isUpperStart(ftype)) {
                        const target = symbol_imports.get(ftype) orelse ftype;
                        const sp = type_ann.startPoint();
                        try unresolved.append(g.arena, .{
                            .req_id = req_id.*,
                            .file_node = file_node,
                            .line = sp.row + 1,
                            .col = sp.column + 1,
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
}

fn tsMemberVisibility(mem: Node, src: []const u8) ir.Visibility {
    const n = mem.namedChildCount();
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        const ch = mem.namedChild(i);
        if (std.mem.eql(u8, ch.kind(), "accessibility_modifier")) {
            const s = ch.slice(src);
            if (std.mem.eql(u8, s, "private")) return .private;
            if (std.mem.eql(u8, s, "protected")) return .package;
        }
    }
    return .public;
}

fn extractTsHeritage(
    g: *ir.SemanticGraph,
    file_node: ir.NodeId,
    file: workspace.FileEntry,
    owner: ir.NodeId,
    node: Node,
    symbol_imports: *const std.StringHashMapUnmanaged([]const u8),
    unresolved: *std.ArrayList(extract.UnresolvedRef),
    req_id: *u32,
) !void {
    const nk = node.kind();
    if (std.mem.eql(u8, nk, "extends_clause") or std.mem.eql(u8, nk, "extends_type_clause")) {
        const n = node.namedChildCount();
        var i: u32 = 0;
        while (i < n) : (i += 1) {
            const ch = node.namedChild(i);
            const base = firstIdent(ch.slice(file.bytes));
            if (base.len > 0 and isUpperStart(base)) {
                const target = symbol_imports.get(base) orelse base;
                const sp = ch.startPoint();
                try unresolved.append(g.arena, .{
                    .req_id = req_id.*,
                    .file_node = file_node,
                    .line = sp.row + 1,
                    .col = sp.column + 1,
                    .from_node = owner,
                    .kind = .inherits,
                    .raw_target = try g.arena.dupe(u8, target),
                });
                req_id.* += 1;
            }
        }
        return;
    }
    if (std.mem.eql(u8, nk, "implements_clause")) {
        const n = node.namedChildCount();
        var i: u32 = 0;
        while (i < n) : (i += 1) {
            const ch = node.namedChild(i);
            const iface = firstIdent(ch.slice(file.bytes));
            if (iface.len > 0 and isUpperStart(iface)) {
                const target = symbol_imports.get(iface) orelse iface;
                const sp = ch.startPoint();
                try unresolved.append(g.arena, .{
                    .req_id = req_id.*,
                    .file_node = file_node,
                    .line = sp.row + 1,
                    .col = sp.column + 1,
                    .from_node = owner,
                    .kind = .implements,
                    .raw_target = try g.arena.dupe(u8, target),
                });
                req_id.* += 1;
            }
        }
        return;
    }
    const n = node.namedChildCount();
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        try extractTsHeritage(g, file_node, file, owner, node.namedChild(i), symbol_imports, unresolved, req_id);
    }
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

/// Generic S-expression query runner for dynamically loaded grammar packs (`CODEMAP_GRAMMAR_DIR`).
pub fn extractWithGrammar(
    g: *ir.SemanticGraph,
    file_node: ir.NodeId,
    file: workspace.FileEntry,
    ts_lang: *const TSLanguage,
    query_scm: []const u8,
    unresolved: *std.ArrayList(extract.UnresolvedRef),
    req_id: *u32,
) !void {
    _ = unresolved;
    _ = req_id;
    var parser = try Parser.init();
    defer parser.deinit();
    if (!parser.setLanguage(ts_lang)) return error.TreeSitterLanguageMismatch;

    var tree = try parser.parseString(file.bytes);
    defer tree.deinit();

    var query = try Query.init(ts_lang, query_scm);
    defer query.deinit();

    var cursor = try QueryCursor.init();
    defer cursor.deinit();
    cursor.exec(&query, tree.rootNode());

    const stem = moduleStem(file.rel_path);
    const sep: []const u8 = switch (file.language) {
        .rust, .cpp => "::",
        else => ".",
    };

    while (cursor.nextMatch()) |match| {
        var decl_kind: ?ir.NodeKind = null;
        var decl_node: ?Node = null;
        var name_node: ?Node = null;

        for (match.captures[0..match.capture_count]) |cap| {
            const cap_name = query.captureName(cap.index);
            const node: Node = .{ .raw = cap.node };
            if (std.mem.eql(u8, cap_name, "type.struct")) {
                decl_kind = .@"struct";
                decl_node = node;
            } else if (std.mem.eql(u8, cap_name, "type.enum")) {
                decl_kind = .enum_sum;
                decl_node = node;
            } else if (std.mem.eql(u8, cap_name, "type.trait")) {
                decl_kind = .trait;
                decl_node = node;
            } else if (std.mem.eql(u8, cap_name, "type.interface")) {
                decl_kind = .interface;
                decl_node = node;
            } else if (std.mem.eql(u8, cap_name, "type.class")) {
                decl_kind = .class;
                decl_node = node;
            } else if (std.mem.eql(u8, cap_name, "type.name")) {
                name_node = node;
            }
        }

        if (decl_kind) |dk| {
            if (name_node) |nn| {
                const name = nn.slice(file.bytes);
                const span_node = decl_node orelse nn;
                const fqn = try std.fmt.allocPrint(g.arena, "{s}{s}{s}", .{ stem, sep, name });
                _ = try g.upsertNode(dk, .public, file_node, name, fqn, dk.stereotype(), makeSpan(file_node, span_node));
            }
        }
    }
}

fn collectPythonImports(
    g: *ir.SemanticGraph,
    file_node: ir.NodeId,
    scratch: std.mem.Allocator,
    file: workspace.FileEntry,
    root: Node,
    symbol_imports: *std.StringHashMapUnmanaged([]const u8),
    seen_files: *std.StringHashMapUnmanaged(void),
    unresolved: *std.ArrayList(extract.UnresolvedRef),
    req_id: *u32,
) !void {
    const n = root.namedChildCount();
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        const ch = root.namedChild(i);
        const ck = ch.kind();
        if (std.mem.eql(u8, ck, "import_statement")) {
            const cn = ch.namedChildCount();
            var ci: u32 = 0;
            while (ci < cn) : (ci += 1) {
                const item = ch.namedChild(ci);
                const ik = item.kind();
                const name_node = if (std.mem.eql(u8, ik, "aliased_import"))
                    (item.childByFieldName("name") orelse continue)
                else if (std.mem.eql(u8, ik, "dotted_name"))
                    item
                else
                    continue;
                const mod_raw = std.mem.trim(u8, name_node.slice(file.bytes), " \t");
                if (mod_raw.len == 0) continue;
                const mod_path = try resolvePythonModuleHint(scratch, file.rel_path, mod_raw);
                if (mod_path.len == 0) continue;
                const sp = name_node.startPoint();
                try emitFileDep(g, file_node, file.rel_path, mod_path, sp.row + 1, sp.column + 1, seen_files, unresolved, req_id, scratch);
            }
            continue;
        }
        if (!std.mem.eql(u8, ck, "import_from_statement")) continue;
        const mod_node = ch.childByFieldName("module_name") orelse continue;
        const mod_raw = std.mem.trim(u8, mod_node.slice(file.bytes), " \t");
        if (mod_raw.len == 0) continue;

        const mod_path = try resolvePythonModuleHint(scratch, file.rel_path, mod_raw);
        if (mod_path.len == 0) continue;
        const sp = ch.startPoint();
        try emitFileDep(g, file_node, file.rel_path, mod_path, sp.row + 1, sp.column + 1, seen_files, unresolved, req_id, scratch);

        const cn = ch.namedChildCount();
        var ci: u32 = 0;
        while (ci < cn) : (ci += 1) {
            const item = ch.namedChild(ci);
            if (item.startByte() == mod_node.startByte()) continue;
            const ik = item.kind();
            if (std.mem.eql(u8, ik, "dotted_name")) {
                const sym = firstIdent(item.slice(file.bytes));
                if (sym.len > 0 and isUpperStart(sym)) {
                    const target = try std.fmt.allocPrint(scratch, "{s}::{s}", .{ mod_path, sym });
                    try symbol_imports.put(scratch, sym, target);
                }
            } else if (std.mem.eql(u8, ik, "aliased_import")) {
                const orig_n = item.childByFieldName("name") orelse continue;
                const alias_n = item.childByFieldName("alias") orelse orig_n;
                const orig = firstIdent(orig_n.slice(file.bytes));
                const alias = firstIdent(alias_n.slice(file.bytes));
                if (orig.len > 0 and alias.len > 0 and isUpperStart(orig)) {
                    const target = try std.fmt.allocPrint(scratch, "{s}::{s}", .{ mod_path, orig });
                    try symbol_imports.put(scratch, alias, target);
                }
            }
        }
    }
}

fn resolvePythonModuleHint(scratch: std.mem.Allocator, from_rel_path: []const u8, mod_raw: []const u8) ![]const u8 {
    var dots: usize = 0;
    while (dots < mod_raw.len and mod_raw[dots] == '.') : (dots += 1) {}
    const rest = mod_raw[dots..];

    var parts: std.ArrayList([]const u8) = .empty;
    if (dots > 0) {
        if (std.fs.path.dirname(from_rel_path)) |dir| {
            if (!std.mem.eql(u8, dir, ".")) {
                var dit = std.mem.splitScalar(u8, dir, '/');
                while (dit.next()) |seg| if (seg.len > 0) try parts.append(scratch, seg);
            }
        }
        var up: usize = 1;
        while (up < dots and parts.items.len > 0) : (up += 1) {
            parts.items.len -= 1;
        }
    }
    var rit = std.mem.splitScalar(u8, rest, '.');
    while (rit.next()) |seg| {
        if (seg.len > 0) try parts.append(scratch, seg);
    }
    var out: std.ArrayList(u8) = .empty;
    for (parts.items, 0..) |seg, idx| {
        if (idx > 0) try out.append(scratch, '/');
        try out.appendSlice(scratch, seg);
    }
    return out.toOwnedSlice(scratch);
}

fn extractPythonTree(
    g: *ir.SemanticGraph,
    file_node: ir.NodeId,
    file: workspace.FileEntry,
    root: Node,
    unresolved: *std.ArrayList(extract.UnresolvedRef),
    req_id: *u32,
    scratch: std.mem.Allocator,
) !void {
    const stem = moduleStem(file.rel_path);
    var symbol_imports: std.StringHashMapUnmanaged([]const u8) = .{};
    var seen_files: std.StringHashMapUnmanaged(void) = .{};
    try collectPythonImports(g, file_node, scratch, file, root, &symbol_imports, &seen_files, unresolved, req_id);

    const n_children = root.namedChildCount();
    var i: u32 = 0;
    while (i < n_children) : (i += 1) {
        var child = root.namedChild(i);
        if (std.mem.eql(u8, child.kind(), "decorated_definition")) {
            child = child.childByFieldName("definition") orelse continue;
        }
        if (!std.mem.eql(u8, child.kind(), "class_definition")) continue;

        const name_node = child.childByFieldName("name") orelse continue;
        const name = name_node.slice(file.bytes);
        if (name.len == 0) continue;

        const vis: ir.Visibility = if (std.mem.startsWith(u8, name, "_")) .private else .public;
        const fqn = try std.fmt.allocPrint(g.arena, "{s}.{s}", .{ stem, name });
        const owner = try g.upsertNode(.class, vis, file_node, name, fqn, "class", makeSpan(file_node, child));

        if (child.childByFieldName("superclasses")) |supers| {
            const sn = supers.namedChildCount();
            var si: u32 = 0;
            while (si < sn) : (si += 1) {
                const base_node = supers.namedChild(si);
                const base = firstIdent(base_node.slice(file.bytes));
                if (base.len > 0 and !std.mem.eql(u8, base, "object")) {
                    const target = symbol_imports.get(base) orelse base;
                    const sp = base_node.startPoint();
                    try unresolved.append(g.arena, .{
                        .req_id = req_id.*,
                        .file_node = file_node,
                        .line = sp.row + 1,
                        .col = sp.column + 1,
                        .from_node = owner,
                        .kind = .inherits,
                        .raw_target = try g.arena.dupe(u8, target),
                    });
                    req_id.* += 1;
                }
            }
        }

        if (child.childByFieldName("body")) |body| {
            const bn = body.namedChildCount();
            var bi: u32 = 0;
            while (bi < bn) : (bi += 1) {
                var mem = body.namedChild(bi);
                if (std.mem.eql(u8, mem.kind(), "decorated_definition")) {
                    mem = mem.childByFieldName("definition") orelse continue;
                }
                if (std.mem.eql(u8, mem.kind(), "function_definition")) {
                    const mn = mem.childByFieldName("name") orelse continue;
                    const mname = mn.slice(file.bytes);
                    const mvis: ir.Visibility = if (std.mem.startsWith(u8, mname, "_")) .private else .public;
                    try g.addMember(owner, .method, mvis, mname, firstLineTrimmed(mem.slice(file.bytes)));
                } else if (std.mem.eql(u8, mem.kind(), "expression_statement")) {
                    if (mem.namedChildCount() > 0) {
                        const inner = mem.namedChild(0);
                        if (std.mem.eql(u8, inner.kind(), "assignment")) {
                            const lhs = inner.childByFieldName("left") orelse continue;
                            const fname = firstIdent(lhs.slice(file.bytes));
                            if (fname.len > 0) {
                                if (inner.childByFieldName("type")) |tnode| {
                                    const fvis: ir.Visibility = if (std.mem.startsWith(u8, fname, "_")) .private else .public;
                                    try g.addMember(owner, .field, fvis, fname, firstLineTrimmed(inner.slice(file.bytes)));
                                    const ftype = firstIdent(tnode.slice(file.bytes));
                                    if (ftype.len > 0 and isUpperStart(ftype)) {
                                        const target = symbol_imports.get(ftype) orelse ftype;
                                        const sp = tnode.startPoint();
                                        try unresolved.append(g.arena, .{
                                            .req_id = req_id.*,
                                            .file_node = file_node,
                                            .line = sp.row + 1,
                                            .col = sp.column + 1,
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
                }
            }
        }
    }
}

fn javaVisibility(node: Node, src: []const u8) ir.Visibility {
    const n = node.namedChildCount();
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        const ch = node.namedChild(i);
        if (std.mem.eql(u8, ch.kind(), "modifiers")) {
            const text = ch.slice(src);
            if (std.mem.indexOf(u8, text, "public") != null) return .public;
            if (std.mem.indexOf(u8, text, "private") != null) return .private;
            return .package;
        }
    }
    return .package;
}

fn collectJavaImports(
    g: *ir.SemanticGraph,
    file_node: ir.NodeId,
    from_rel_path: []const u8,
    scratch: std.mem.Allocator,
    src: []const u8,
    root: Node,
    symbol_imports: *std.StringHashMapUnmanaged([]const u8),
    seen_files: *std.StringHashMapUnmanaged(void),
    unresolved: *std.ArrayList(extract.UnresolvedRef),
    req_id: *u32,
) !void {
    const n = root.namedChildCount();
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        const ch = root.namedChild(i);
        if (!std.mem.eql(u8, ch.kind(), "import_declaration")) continue;
        const raw = std.mem.trim(u8, ch.slice(src), " \t\r\n;");
        if (!std.mem.startsWith(u8, raw, "import ")) continue;
        const rest = std.mem.trimStart(u8, raw["import ".len..], " \t");
        if (std.mem.endsWith(u8, rest, ".*")) continue;
        const is_static = std.mem.startsWith(u8, rest, "static ");
        const path_expr = if (is_static) blk: {
            const after_static = std.mem.trimStart(u8, rest["static ".len..], " \t");
            const member_dot = std.mem.lastIndexOfScalar(u8, after_static, '.') orelse continue;
            break :blk after_static[0..member_dot];
        } else rest;
        const last_dot = std.mem.lastIndexOfScalar(u8, path_expr, '.') orelse continue;
        const sym = firstIdent(path_expr[last_dot + 1 ..]);
        var file_buf: std.ArrayList(u8) = .empty;
        for (path_expr) |c| try file_buf.append(scratch, if (c == '.') '/' else c);
        try file_buf.appendSlice(scratch, ".java");
        const file_hint = try file_buf.toOwnedSlice(scratch);
        const sp = ch.startPoint();
        try emitFileDep(g, file_node, from_rel_path, file_hint, sp.row + 1, sp.column + 1, seen_files, unresolved, req_id, scratch);
        if (is_static or sym.len == 0 or !isUpperStart(sym)) continue;
        const target = try std.fmt.allocPrint(scratch, "{s}::{s}", .{ file_hint, sym });
        try symbol_imports.put(scratch, sym, target);
    }
}

fn extractJavaTree(
    g: *ir.SemanticGraph,
    file_node: ir.NodeId,
    file: workspace.FileEntry,
    root: Node,
    unresolved: *std.ArrayList(extract.UnresolvedRef),
    req_id: *u32,
    scratch: std.mem.Allocator,
) !void {
    const stem = moduleStem(file.rel_path);
    var symbol_imports: std.StringHashMapUnmanaged([]const u8) = .{};
    var seen_files: std.StringHashMapUnmanaged(void) = .{};
    try collectJavaImports(g, file_node, file.rel_path, scratch, file.bytes, root, &symbol_imports, &seen_files, unresolved, req_id);

    const n_children = root.namedChildCount();
    var i: u32 = 0;
    while (i < n_children) : (i += 1) {
        const child = root.namedChild(i);
        const k = child.kind();
        const nk: ir.NodeKind = if (std.mem.eql(u8, k, "class_declaration")) .class else if (std.mem.eql(u8, k, "interface_declaration")) .interface else if (std.mem.eql(u8, k, "enum_declaration")) .enum_sum else continue;

        const name_node = child.childByFieldName("name") orelse continue;
        const name = name_node.slice(file.bytes);
        if (name.len == 0) continue;

        const vis = javaVisibility(child, file.bytes);
        const fqn = try std.fmt.allocPrint(g.arena, "{s}.{s}", .{ stem, name });
        const owner = try g.upsertNode(nk, vis, file_node, name, fqn, nk.stereotype(), makeSpan(file_node, child));

        if (child.childByFieldName("superclass")) |sc| {
            const sn = sc.namedChildCount();
            var si: u32 = 0;
            while (si < sn) : (si += 1) {
                const t = sc.namedChild(si);
                const base = firstIdent(t.slice(file.bytes));
                if (base.len > 0 and isUpperStart(base)) {
                    const target = symbol_imports.get(base) orelse base;
                    const sp = t.startPoint();
                    try unresolved.append(g.arena, .{
                        .req_id = req_id.*,
                        .file_node = file_node,
                        .line = sp.row + 1,
                        .col = sp.column + 1,
                        .from_node = owner,
                        .kind = .inherits,
                        .raw_target = try g.arena.dupe(u8, target),
                    });
                    req_id.* += 1;
                }
            }
        }
        if (child.childByFieldName("interfaces")) |ifaces| {
            try extractJavaTypeList(g, file_node, file, owner, ifaces, if (nk == .interface) .inherits else .implements, &symbol_imports, unresolved, req_id);
        }
        const cn = child.namedChildCount();
        var ci: u32 = 0;
        while (ci < cn) : (ci += 1) {
            const ch = child.namedChild(ci);
            if (std.mem.eql(u8, ch.kind(), "extends_interfaces")) {
                try extractJavaTypeList(g, file_node, file, owner, ch, .inherits, &symbol_imports, unresolved, req_id);
            }
        }

        if (child.childByFieldName("body")) |body| {
            const bn = body.namedChildCount();
            var bi: u32 = 0;
            while (bi < bn) : (bi += 1) {
                const mem = body.namedChild(bi);
                const mk = mem.kind();
                if (std.mem.eql(u8, mk, "method_declaration")) {
                    const mn = mem.childByFieldName("name") orelse continue;
                    const mname = mn.slice(file.bytes);
                    const mvis = if (nk == .interface) ir.Visibility.public else javaVisibility(mem, file.bytes);
                    try g.addMember(owner, .method, mvis, mname, firstLineTrimmed(mem.slice(file.bytes)));
                } else if (std.mem.eql(u8, mk, "field_declaration")) {
                    const fvis = javaVisibility(mem, file.bytes);
                    if (mem.childByFieldName("declarator")) |decl| {
                        if (decl.childByFieldName("name")) |fn_node| {
                            try g.addMember(owner, .field, fvis, fn_node.slice(file.bytes), firstLineTrimmed(mem.slice(file.bytes)));
                        }
                    }
                    if (mem.childByFieldName("type")) |tnode| {
                        const ftype = firstIdent(tnode.slice(file.bytes));
                        if (ftype.len > 0 and isUpperStart(ftype)) {
                            const target = symbol_imports.get(ftype) orelse ftype;
                            const sp = tnode.startPoint();
                            try unresolved.append(g.arena, .{
                                .req_id = req_id.*,
                                .file_node = file_node,
                                .line = sp.row + 1,
                                .col = sp.column + 1,
                                .from_node = owner,
                                .kind = .associates,
                                .raw_target = try g.arena.dupe(u8, target),
                            });
                            req_id.* += 1;
                        }
                    }
                } else if (std.mem.eql(u8, mk, "enum_constant")) {
                    if (mem.childByFieldName("name")) |vn| {
                        const vname = vn.slice(file.bytes);
                        try g.addMember(owner, .variant, .public, vname, vname);
                    }
                }
            }
        }
    }
}

fn extractJavaTypeList(
    g: *ir.SemanticGraph,
    file_node: ir.NodeId,
    file: workspace.FileEntry,
    owner: ir.NodeId,
    node: Node,
    edge_kind: ir.EdgeKind,
    symbol_imports: *const std.StringHashMapUnmanaged([]const u8),
    unresolved: *std.ArrayList(extract.UnresolvedRef),
    req_id: *u32,
) !void {
    const nk = node.kind();
    if (std.mem.eql(u8, nk, "type_identifier") or std.mem.eql(u8, nk, "generic_type")) {
        const name = firstIdent(node.slice(file.bytes));
        if (name.len > 0 and isUpperStart(name)) {
            const target = symbol_imports.get(name) orelse name;
            const sp = node.startPoint();
            try unresolved.append(g.arena, .{
                .req_id = req_id.*,
                .file_node = file_node,
                .line = sp.row + 1,
                .col = sp.column + 1,
                .from_node = owner,
                .kind = edge_kind,
                .raw_target = try g.arena.dupe(u8, target),
            });
            req_id.* += 1;
        }
        return;
    }
    const n = node.namedChildCount();
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        try extractJavaTypeList(g, file_node, file, owner, node.namedChild(i), edge_kind, symbol_imports, unresolved, req_id);
    }
}

fn collectCppLocalIncludes(
    g: *ir.SemanticGraph,
    file_node: ir.NodeId,
    scratch: std.mem.Allocator,
    file: workspace.FileEntry,
    root: Node,
    seen_files: *std.StringHashMapUnmanaged(void),
    unresolved: *std.ArrayList(extract.UnresolvedRef),
    req_id: *u32,
) ![]const u8 {
    var hints: std.ArrayList([]const u8) = .empty;
    const n = root.namedChildCount();
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        const ch = root.namedChild(i);
        if (!std.mem.eql(u8, ch.kind(), "preproc_include")) continue;
        const path_node = ch.childByFieldName("path") orelse continue;
        if (!std.mem.eql(u8, path_node.kind(), "string_literal")) continue;
        const spec = std.mem.trim(u8, path_node.slice(file.bytes), "\" ");
        if (spec.len == 0) continue;
        const resolved = try resolveRelativeImportPath(scratch, file.rel_path, spec, "");
        const sp = ch.startPoint();
        if (resolved.len > 0) {
            try hints.append(scratch, resolved);
            try emitFileDep(g, file_node, file.rel_path, resolved, sp.row + 1, sp.column + 1, seen_files, unresolved, req_id, scratch);
        }
        if (!std.mem.eql(u8, resolved, spec)) try hints.append(scratch, spec);
    }
    if (hints.items.len == 0) return "";
    return std.mem.join(scratch, "|", hints.items);
}

fn extractCppTree(
    g: *ir.SemanticGraph,
    file_node: ir.NodeId,
    file: workspace.FileEntry,
    root: Node,
    unresolved: *std.ArrayList(extract.UnresolvedRef),
    req_id: *u32,
    scratch: std.mem.Allocator,
) !void {
    const stem = moduleStem(file.rel_path);
    var seen_files: std.StringHashMapUnmanaged(void) = .{};
    const include_hints = try collectCppLocalIncludes(g, file_node, scratch, file, root, &seen_files, unresolved, req_id);
    try walkCppNode(g, file_node, file, stem, root, include_hints, unresolved, req_id);
}

fn walkCppNode(
    g: *ir.SemanticGraph,
    file_node: ir.NodeId,
    file: workspace.FileEntry,
    stem: []const u8,
    node: Node,
    include_hints: []const u8,
    unresolved: *std.ArrayList(extract.UnresolvedRef),
    req_id: *u32,
) !void {
    const k = node.kind();
    if (std.mem.eql(u8, k, "class_specifier") or std.mem.eql(u8, k, "struct_specifier")) {
        const body = node.childByFieldName("body") orelse return;
        const name_node = node.childByFieldName("name") orelse return;
        const name = firstIdent(name_node.slice(file.bytes));
        if (name.len == 0) return;

        const nk: ir.NodeKind = if (std.mem.eql(u8, k, "class_specifier")) .class else .@"struct";
        const fqn = try std.fmt.allocPrint(g.arena, "{s}::{s}", .{ stem, name });
        const owner = try g.upsertNode(nk, .public, file_node, name, fqn, nk.stereotype(), makeSpan(file_node, node));

        const nn = node.namedChildCount();
        var ni: u32 = 0;
        while (ni < nn) : (ni += 1) {
            const ch = node.namedChild(ni);
            if (std.mem.eql(u8, ch.kind(), "base_class_clause")) {
                const bn = ch.namedChildCount();
                var bi: u32 = 0;
                while (bi < bn) : (bi += 1) {
                    const bch = ch.namedChild(bi);
                    if (std.mem.eql(u8, bch.kind(), "type_identifier") or std.mem.eql(u8, bch.kind(), "qualified_identifier") or std.mem.eql(u8, bch.kind(), "template_type")) {
                        const raw = bch.slice(file.bytes);
                        const after_scope = if (std.mem.lastIndexOf(u8, raw, "::")) |idx| raw[idx + 2 ..] else raw;
                        const base = firstIdent(after_scope);
                        if (base.len > 0) {
                            const target = if (include_hints.len > 0)
                                try std.fmt.allocPrint(g.arena, "{s}::{s}", .{ include_hints, base })
                            else
                                try g.arena.dupe(u8, base);
                            const sp = bch.startPoint();
                            try unresolved.append(g.arena, .{
                                .req_id = req_id.*,
                                .file_node = file_node,
                                .line = sp.row + 1,
                                .col = sp.column + 1,
                                .from_node = owner,
                                .kind = .inherits,
                                .raw_target = target,
                            });
                            req_id.* += 1;
                        }
                    }
                }
            }
        }

        var cur_vis: ir.Visibility = if (nk == .class) .private else .public;
        const mn = body.namedChildCount();
        var mi: u32 = 0;
        while (mi < mn) : (mi += 1) {
            const mem = body.namedChild(mi);
            const mk = mem.kind();
            if (std.mem.eql(u8, mk, "access_specifier")) {
                const text = mem.slice(file.bytes);
                if (std.mem.startsWith(u8, text, "public")) cur_vis = .public else if (std.mem.startsWith(u8, text, "private")) cur_vis = .private else if (std.mem.startsWith(u8, text, "protected")) cur_vis = .package;
            } else if (std.mem.eql(u8, mk, "function_definition")) {
                if (mem.childByFieldName("declarator")) |decl| {
                    const mname = extractCppDeclaratorName(decl, file.bytes);
                    if (mname.len > 0) {
                        try g.addMember(owner, .method, cur_vis, mname, firstLineTrimmed(mem.slice(file.bytes)));
                    }
                }
            } else if (std.mem.eql(u8, mk, "field_declaration")) {
                if (mem.childByFieldName("declarator")) |decl| {
                    const dname = extractCppDeclaratorName(decl, file.bytes);
                    if (dname.len > 0) {
                        const is_method = containsKind(decl, "function_declarator");
                        try g.addMember(owner, if (is_method) .method else .field, cur_vis, dname, firstLineTrimmed(mem.slice(file.bytes)));
                        if (!is_method) {
                            if (mem.childByFieldName("type")) |tnode| {
                                const ftype = firstIdent(tnode.slice(file.bytes));
                                if (ftype.len > 0 and isUpperStart(ftype)) {
                                    const target = if (include_hints.len > 0)
                                        try std.fmt.allocPrint(g.arena, "{s}::{s}", .{ include_hints, ftype })
                                    else
                                        try g.arena.dupe(u8, ftype);
                                    const sp = tnode.startPoint();
                                    try unresolved.append(g.arena, .{
                                        .req_id = req_id.*,
                                        .file_node = file_node,
                                        .line = sp.row + 1,
                                        .col = sp.column + 1,
                                        .from_node = owner,
                                        .kind = .composes,
                                        .raw_target = target,
                                    });
                                    req_id.* += 1;
                                }
                            }
                        }
                    }
                }
            }
        }
        return;
    }

    const n = node.namedChildCount();
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        try walkCppNode(g, file_node, file, stem, node.namedChild(i), include_hints, unresolved, req_id);
    }
}

fn containsKind(node: Node, target_kind: []const u8) bool {
    if (std.mem.eql(u8, node.kind(), target_kind)) return true;
    const n = node.namedChildCount();
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        if (containsKind(node.namedChild(i), target_kind)) return true;
    }
    return false;
}

fn extractCppDeclaratorName(node: Node, src: []const u8) []const u8 {
    const k = node.kind();
    if (std.mem.eql(u8, k, "field_identifier") or std.mem.eql(u8, k, "identifier") or std.mem.eql(u8, k, "destructor_name")) {
        return node.slice(src);
    }
    if (node.childByFieldName("declarator")) |inner| {
        const r = extractCppDeclaratorName(inner, src);
        if (r.len > 0) return r;
    }
    const n = node.namedChildCount();
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        const r = extractCppDeclaratorName(node.namedChild(i), src);
        if (r.len > 0) return r;
    }
    return "";
}

test "bundled Tree-sitter grammars parse Rust, Go, TypeScript, Python, Java, and C++ into exact CSTs" {
    if (!build_options.has_bundled_grammars) return;

    var parser = try Parser.init();
    defer parser.deinit();

    // Rust
    try std.testing.expect(parser.setLanguage(tree_sitter_rust()));
    var r_tree = try parser.parseString("pub struct Foo { pub x: Bar }");
    defer r_tree.deinit();
    try std.testing.expectEqualStrings("source_file", r_tree.rootNode().kind());

    // Go
    try std.testing.expect(parser.setLanguage(tree_sitter_go()));
    var g_tree = try parser.parseString("package p\ntype S struct { X int }");
    defer g_tree.deinit();
    try std.testing.expectEqualStrings("source_file", g_tree.rootNode().kind());

    // TypeScript
    try std.testing.expect(parser.setLanguage(tree_sitter_typescript()));
    var t_tree = try parser.parseString("export class A implements B { run(): void {} }");
    defer t_tree.deinit();
    try std.testing.expectEqualStrings("program", t_tree.rootNode().kind());

    // Python
    try std.testing.expect(parser.setLanguage(tree_sitter_python()));
    var p_tree = try parser.parseString("class Child(Base):\n    def run(self):\n        pass\n");
    defer p_tree.deinit();
    try std.testing.expectEqualStrings("module", p_tree.rootNode().kind());

    // Java
    try std.testing.expect(parser.setLanguage(tree_sitter_java()));
    var j_tree = try parser.parseString("public class Impl implements Api { public void run() {} }");
    defer j_tree.deinit();
    try std.testing.expectEqualStrings("program", j_tree.rootNode().kind());

    // C++
    try std.testing.expect(parser.setLanguage(tree_sitter_cpp()));
    var c_tree = try parser.parseString("class Derived : public Base { public: void run() {} };");
    defer c_tree.deinit();
    try std.testing.expectEqualStrings("translation_unit", c_tree.rootNode().kind());
}

test "Rust trait impl methods are public while inherent private methods stay private" {
    if (!build_options.has_bundled_grammars) return;

    const hash = @import("../sys/hash.zig");
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const rust_src =
        \\pub trait Gateway {
        \\    fn charge(&self) -> bool;
        \\    fn default_currency(&self) -> u8 { 0 }
        \\}
        \\pub struct Stripe {}
        \\impl Gateway for Stripe {
        \\    fn charge(&self) -> bool { true }
        \\}
        \\impl Stripe {
        \\    pub fn new() -> Self { Self {} }
        \\    fn helper(&self) {}
        \\    pub fn ping(&self) {}
        \\}
    ;

    var g = ir.SemanticGraph.init(arena);
    const file_node = try g.addContainer(.file, ir.NULL_IDX, "stripe.rs", "src/stripe.rs", @splat(0));
    var unresolved: std.ArrayList(extract.UnresolvedRef) = .empty;
    var req_id: u32 = 1;
    const entry: workspace.FileEntry = .{
        .file_id = 0,
        .rel_path = "src/stripe.rs",
        .language = .rust,
        .content_hash = hash.hashBytes(rust_src),
        .l1_cache_key = hash.hashBytes(rust_src),
        .bytes = rust_src,
    };

    const ok = try tryExtractFile(&g, file_node, entry, &unresolved, &req_id, arena);
    try std.testing.expect(ok);

    var found_charge = false;
    var found_default = false;
    var found_new = false;
    var found_helper = false;
    var found_ping = false;
    for (g.members.items) |m| {
        const name = g.strings.get(m.name);
        if (std.mem.eql(u8, name, "charge") and m.kind == .method) {
            try std.testing.expectEqual(ir.Visibility.public, m.visibility);
            found_charge = true;
        } else if (std.mem.eql(u8, name, "default_currency")) {
            try std.testing.expectEqual(ir.Visibility.public, m.visibility);
            found_default = true;
        } else if (std.mem.eql(u8, name, "new")) {
            try std.testing.expectEqual(ir.Visibility.public, m.visibility);
            found_new = true;
        } else if (std.mem.eql(u8, name, "helper")) {
            try std.testing.expectEqual(ir.Visibility.private, m.visibility);
            found_helper = true;
        } else if (std.mem.eql(u8, name, "ping")) {
            try std.testing.expectEqual(ir.Visibility.public, m.visibility);
            found_ping = true;
        }
    }
    try std.testing.expect(found_charge and found_default and found_new and found_helper and found_ping);
}
