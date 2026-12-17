const std = @import("std");
const hash = @import("../sys/hash.zig");

pub const ExtractMode = enum {
    syntax_only,
    hybrid,
    scip,

    pub fn fromStr(s: []const u8) !ExtractMode {
        if (std.mem.eql(u8, s, "syntax-only")) return .syntax_only;
        if (std.mem.eql(u8, s, "hybrid")) return .hybrid;
        if (std.mem.eql(u8, s, "scip")) return .scip;
        return error.InvalidConfigValue;
    }

    pub fn toStr(self: ExtractMode) []const u8 {
        return switch (self) {
            .syntax_only => "syntax-only",
            .hybrid => "hybrid",
            .scip => "scip",
        };
    }
};

pub const ViewMode = enum {
    clustered,
    flat,
    c4_rollup,
    n_hop_slice,
    sequence,

    pub fn fromStr(s: []const u8) !ViewMode {
        if (std.mem.eql(u8, s, "clustered") or std.mem.eql(u8, s, "physical-clustered")) return .clustered;
        if (std.mem.eql(u8, s, "flat") or std.mem.eql(u8, s, "pure-logical")) return .flat;
        if (std.mem.eql(u8, s, "c4-rollup")) return .c4_rollup;
        if (std.mem.eql(u8, s, "n-hop-slice")) return .n_hop_slice;
        if (std.mem.eql(u8, s, "sequence")) return .sequence;
        return error.InvalidConfigValue;
    }

    pub fn toStr(self: ViewMode) []const u8 {
        return switch (self) {
            .clustered => "clustered",
            .flat => "flat",
            .c4_rollup => "c4-rollup",
            .n_hop_slice => "n-hop-slice",
            .sequence => "sequence",
        };
    }
};

pub const LodLevel = enum(u8) {
    L0 = 0,
    L1 = 1,
    L2 = 2,
    L3 = 3,

    pub fn fromStr(s: []const u8) !LodLevel {
        if (std.mem.eql(u8, s, "L0")) return .L0;
        if (std.mem.eql(u8, s, "L1")) return .L1;
        if (std.mem.eql(u8, s, "L2")) return .L2;
        if (std.mem.eql(u8, s, "L3")) return .L3;
        return error.InvalidConfigValue;
    }
};

pub const Direction = enum {
    TB,
    LR,
    BT,
    RL,

    pub fn fromStr(s: []const u8) !Direction {
        if (std.mem.eql(u8, s, "TB")) return .TB;
        if (std.mem.eql(u8, s, "LR")) return .LR;
        if (std.mem.eql(u8, s, "BT")) return .BT;
        if (std.mem.eql(u8, s, "RL")) return .RL;
        return error.InvalidConfigValue;
    }

    pub fn toStr(self: Direction) []const u8 {
        return @tagName(self);
    }
};

pub const VisibilityFilter = enum {
    public,
    package,
    all,

    pub fn fromStr(s: []const u8) !VisibilityFilter {
        if (std.mem.eql(u8, s, "public")) return .public;
        if (std.mem.eql(u8, s, "package")) return .package;
        if (std.mem.eql(u8, s, "all")) return .all;
        return error.InvalidConfigValue;
    }
};

pub const AdapterKind = enum {
    d2,
    plantuml,
    mermaid,
    dot,

    pub fn fromStr(s: []const u8) !AdapterKind {
        if (std.mem.eql(u8, s, "d2")) return .d2;
        if (std.mem.eql(u8, s, "plantuml")) return .plantuml;
        if (std.mem.eql(u8, s, "mermaid")) return .mermaid;
        if (std.mem.eql(u8, s, "dot")) return .dot;
        return error.InvalidConfigValue;
    }

    pub fn extension(self: AdapterKind) []const u8 {
        return switch (self) {
            .d2 => ".d2",
            .plantuml => ".puml",
            .mermaid => ".mmd",
            .dot => ".dot",
        };
    }
};

pub const ViewConfig = struct {
    name: []const u8,
    mode: ViewMode = .clustered,
    mode_set: bool = false,
    lod: LodLevel = .L2,
    direction: Direction = .TB,
    include: []const []const u8 = &.{"**"},
    exclude: []const []const u8 = &.{},
    visibility: VisibilityFilter = .public,
    edges: []const []const u8 = &.{ "inherits", "implements", "composes", "aggregates", "associates" },
    aggregate_multi_edges: bool = true,
    transitive_reduction: bool = false,
    collapse_external: bool = true,
    group_depth: u8 = 2,
    entry_symbols: []const []const u8 = &.{},
    max_hops: u8 = 3,
};

pub const DenyRule = struct {
    from_glob: []const u8,
    to_glob: []const u8,
};

pub const Config = struct {
    project_name: []const u8 = "",
    project_root: []const u8 = ".",
    languages: []const []const u8 = &.{},
    respect_gitignore: bool = true,

    extract_mode: ExtractMode = .hybrid,
    lsp_timeout_ms: u32 = 5000,
    max_lsp_inflight: u32 = 32,

    rust_merge_inherent_impls: bool = true,
    go_infer_implicit_interfaces: bool = true,

    forbid_cycles: bool = true,
    deny_rules: []const DenyRule = &.{},
    allow_rules: []const DenyRule = &.{},

    output_dir: []const u8 = "docs/diagrams",
    emit_scene_ir: bool = true,
    adapters: []const AdapterKind = &.{.d2},

    views: []const ViewConfig = &.{},
    config_hash: hash.PrefixedHex = undefined,
};

pub fn defaultToml(project_name: []const u8, allocator: std.mem.Allocator) ![]u8 {
    return std.fmt.allocPrint(allocator,
        \\[project]
        \\name = "{s}"
        \\root = "."
        \\respect_gitignore = true
        \\
        \\[extract]
        \\mode = "hybrid"
        \\lsp_timeout_ms = 5000
        \\
        \\[views.architecture_overview]
        \\mode = "c4-rollup"
        \\lod = "L0"
        \\include = ["src/**"]
        \\transitive_reduction = true
        \\collapse_external = true
        \\
        \\[views.core_domain_uml]
        \\mode = "clustered"
        \\lod = "L2"
        \\include = ["src/**"]
        \\visibility = "public"
        \\aggregate_multi_edges = true
        \\
        \\[guardrails]
        \\forbid_cycles = true
        \\deny = []
        \\
        \\[output]
        \\dir = "docs/diagrams"
        \\emit_scene_ir = true
        \\adapters = ["d2", "mermaid"]
        \\
    , .{project_name});
}

/// Parses a `uml.toml` file into an arena-owned `Config` and computes its canonical `BLAKE3` hash.
pub fn parse(arena: std.mem.Allocator, toml_bytes: []const u8) !Config {
    var cfg: Config = .{};
    var views: std.ArrayList(ViewConfig) = .empty;
    var deny_list: std.ArrayList(DenyRule) = .empty;
    var allow_list: std.ArrayList(DenyRule) = .empty;

    const Section = enum { none, project, extract, paradigm_rust, paradigm_go, guardrails, output, view };
    var section: Section = .none;
    var current_view: ?ViewConfig = null;
    var seen_keys: std.StringHashMapUnmanaged(void) = .empty;

    var lines = std.mem.splitScalar(u8, toml_bytes, '\n');
    while (lines.next()) |raw_line| {
        const line = stripCommentAndTrim(raw_line);
        if (line.len == 0) continue;

        if (line[0] == '[' and line[line.len - 1] == ']') {
            seen_keys.clearRetainingCapacity();
            if (current_view) |v| {
                try validateView(v);
                try views.append(arena, v);
                current_view = null;
            }
            const header = std.mem.trim(u8, line[1 .. line.len - 1], " \t");
            if (std.mem.eql(u8, header, "project")) {
                section = .project;
            } else if (std.mem.eql(u8, header, "extract")) {
                section = .extract;
            } else if (std.mem.eql(u8, header, "paradigm.rust")) {
                section = .paradigm_rust;
            } else if (std.mem.eql(u8, header, "paradigm.go")) {
                section = .paradigm_go;
            } else if (std.mem.eql(u8, header, "guardrails")) {
                section = .guardrails;
            } else if (std.mem.eql(u8, header, "output")) {
                section = .output;
            } else if (std.mem.startsWith(u8, header, "views.")) {
                const vname = header["views.".len..];
                if (!isValidViewName(vname)) return error.InvalidViewName;
                section = .view;
                current_view = .{ .name = try arena.dupe(u8, vname) };
            } else {
                return error.UnknownConfigSection;
            }
            continue;
        }

        const eq_idx = std.mem.indexOfScalar(u8, line, '=') orelse return error.InvalidTomlSyntax;
        const key = std.mem.trim(u8, line[0..eq_idx], " \t");
        if (seen_keys.contains(key)) return error.DuplicateConfigKey;
        try seen_keys.put(arena, try arena.dupe(u8, key), {});
        var val = std.mem.trim(u8, line[eq_idx + 1 ..], " \t");

        // Accumulate multi-line arrays `[ ... ]` across subsequent lines
        if (val.len > 0 and val[0] == '[' and !hasClosingArrayBracket(val)) {
            var buf: std.ArrayList(u8) = .empty;
            try buf.appendSlice(arena, val);
            var closed = false;
            while (lines.next()) |next_raw| {
                const next_line = stripCommentAndTrim(next_raw);
                if (next_line.len == 0) continue;
                try buf.append(arena, ' ');
                try buf.appendSlice(arena, next_line);
                if (hasClosingArrayBracket(buf.items)) {
                    closed = true;
                    break;
                }
            }
            if (!closed) return error.ExpectedArray;
            val = try buf.toOwnedSlice(arena);
        }

        switch (section) {
            .project => {
                if (std.mem.eql(u8, key, "name")) cfg.project_name = try parseString(arena, val) else if (std.mem.eql(u8, key, "root")) cfg.project_root = try parseString(arena, val) else if (std.mem.eql(u8, key, "respect_gitignore")) cfg.respect_gitignore = try parseBool(val) else if (std.mem.eql(u8, key, "languages")) cfg.languages = try parseStringArray(arena, val) else return error.UnknownConfigKey;
            },
            .extract => {
                if (std.mem.eql(u8, key, "mode")) cfg.extract_mode = try ExtractMode.fromStr(try parseString(arena, val)) else if (std.mem.eql(u8, key, "lsp_timeout_ms")) cfg.lsp_timeout_ms = try std.fmt.parseInt(u32, val, 10) else if (std.mem.eql(u8, key, "max_lsp_inflight")) cfg.max_lsp_inflight = try std.fmt.parseInt(u32, val, 10) else return error.UnknownConfigKey;
            },
            .paradigm_rust => {
                if (std.mem.eql(u8, key, "merge_inherent_impls")) cfg.rust_merge_inherent_impls = try parseBool(val) else return error.UnknownConfigKey;
            },
            .paradigm_go => {
                if (std.mem.eql(u8, key, "infer_implicit_interfaces")) cfg.go_infer_implicit_interfaces = try parseBool(val) else return error.UnknownConfigKey;
            },
            .guardrails => {
                if (std.mem.eql(u8, key, "forbid_cycles")) {
                    cfg.forbid_cycles = try parseBool(val);
                } else if (std.mem.eql(u8, key, "deny")) {
                    const raw_rules = try parseStringArray(arena, val);
                    for (raw_rules) |r| try deny_list.append(arena, try parseDenyRule(r));
                } else if (std.mem.eql(u8, key, "allow")) {
                    const raw_rules = try parseStringArray(arena, val);
                    for (raw_rules) |r| try allow_list.append(arena, try parseDenyRule(r));
                } else {
                    return error.UnknownConfigKey;
                }
            },
            .output => {
                if (std.mem.eql(u8, key, "dir")) {
                    cfg.output_dir = try parseString(arena, val);
                } else if (std.mem.eql(u8, key, "emit_scene_ir")) {
                    cfg.emit_scene_ir = try parseBool(val);
                } else if (std.mem.eql(u8, key, "adapters")) {
                    const strs = try parseStringArray(arena, val);
                    var list: std.ArrayList(AdapterKind) = .empty;
                    for (strs) |s| try list.append(arena, try AdapterKind.fromStr(s));
                    cfg.adapters = try list.toOwnedSlice(arena);
                } else {
                    return error.UnknownConfigKey;
                }
            },
            .view => {
                var v = &(current_view.?);
                if (std.mem.eql(u8, key, "mode")) {
                    v.mode = try ViewMode.fromStr(try parseString(arena, val));
                    v.mode_set = true;
                } else if (std.mem.eql(u8, key, "lod")) {
                    v.lod = try LodLevel.fromStr(try parseString(arena, val));
                } else if (std.mem.eql(u8, key, "direction")) {
                    v.direction = try Direction.fromStr(try parseString(arena, val));
                } else if (std.mem.eql(u8, key, "include")) {
                    v.include = try parseStringArray(arena, val);
                } else if (std.mem.eql(u8, key, "exclude")) {
                    v.exclude = try parseStringArray(arena, val);
                } else if (std.mem.eql(u8, key, "visibility")) {
                    v.visibility = try VisibilityFilter.fromStr(try parseString(arena, val));
                } else if (std.mem.eql(u8, key, "edges")) {
                    v.edges = try parseStringArray(arena, val);
                } else if (std.mem.eql(u8, key, "aggregate_multi_edges")) {
                    v.aggregate_multi_edges = try parseBool(val);
                } else if (std.mem.eql(u8, key, "transitive_reduction")) {
                    v.transitive_reduction = try parseBool(val);
                } else if (std.mem.eql(u8, key, "collapse_external")) {
                    v.collapse_external = try parseBool(val);
                } else if (std.mem.eql(u8, key, "group_depth")) {
                    v.group_depth = try std.fmt.parseInt(u8, val, 10);
                } else if (std.mem.eql(u8, key, "entry_symbols")) {
                    v.entry_symbols = try parseStringArray(arena, val);
                } else if (std.mem.eql(u8, key, "max_hops")) {
                    v.max_hops = try std.fmt.parseInt(u8, val, 10);
                } else {
                    return error.UnknownConfigKey;
                }
            },
            .none => return error.UnknownConfigSection,
        }
    }

    if (current_view) |v| {
        try validateView(v);
        try views.append(arena, v);
    }

    if (cfg.project_name.len == 0) return error.MissingProjectName;
    cfg.views = try views.toOwnedSlice(arena);
    cfg.deny_rules = try deny_list.toOwnedSlice(arena);
    cfg.allow_rules = try allow_list.toOwnedSlice(arena);
    cfg.config_hash = computeConfigHash(toml_bytes);
    return cfg;
}

fn hasClosingArrayBracket(s: []const u8) bool {
    var depth: i32 = 0;
    var in_double = false;
    var in_single = false;
    var escape = false;
    for (s) |c| {
        if (escape) {
            escape = false;
            continue;
        }
        if (c == '\\' and in_double) {
            escape = true;
            continue;
        }
        if (c == '"' and !in_single) {
            in_double = !in_double;
        } else if (c == '\'' and !in_double) {
            in_single = !in_single;
        } else if (!in_double and !in_single) {
            if (c == '[') depth += 1 else if (c == ']') {
                depth -= 1;
                if (depth <= 0) return true;
            }
        }
    }
    return false;
}

fn validateView(v: ViewConfig) !void {
    if (!v.mode_set) return error.MissingViewMode;
    if ((v.mode == .n_hop_slice or v.mode == .sequence) and v.entry_symbols.len == 0) {
        return error.MissingEntrySymbols;
    }
}

fn isValidViewName(name: []const u8) bool {
    if (name.len == 0) return false;
    const first = name[0];
    if (!((first >= 'a' and first <= 'z') or (first >= '0' and first <= '9'))) return false;
    for (name[1..]) |c| {
        const ok = (c >= 'a' and c <= 'z') or (c >= '0' and c <= '9') or c == '_' or c == '-';
        if (!ok) return false;
    }
    return true;
}

fn parseDenyRule(raw: []const u8) !DenyRule {
    const arrow = std.mem.indexOf(u8, raw, "->") orelse return error.InvalidDenyRule;
    const from_glob = std.mem.trim(u8, raw[0..arrow], " \t");
    const to_glob = std.mem.trim(u8, raw[arrow + 2 ..], " \t");
    if (from_glob.len == 0 or to_glob.len == 0) return error.InvalidDenyRule;
    return .{ .from_glob = from_glob, .to_glob = to_glob };
}

fn stripCommentAndTrim(raw: []const u8) []const u8 {
    var in_double = false;
    var in_single = false;
    var escape = false;
    var end: usize = raw.len;
    for (raw, 0..) |c, i| {
        if (escape) {
            escape = false;
            continue;
        }
        if (c == '\\' and in_double) {
            escape = true;
            continue;
        }
        if (c == '"' and !in_single) {
            in_double = !in_double;
        } else if (c == '\'' and !in_double) {
            in_single = !in_single;
        } else if (c == '#' and !in_double and !in_single) {
            end = i;
            break;
        }
    }
    return std.mem.trim(u8, raw[0..end], " \t\r");
}

fn unescapeBasicString(arena: std.mem.Allocator, content: []const u8, allow_newlines: bool) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < content.len) : (i += 1) {
        if (!allow_newlines and (content[i] == '\n' or content[i] == '\r')) {
            return error.ExpectedString;
        }
        if (content[i] == '\\') {
            if (i + 1 >= content.len) return error.ExpectedString;
            i += 1;
            switch (content[i]) {
                '"' => try out.append(arena, '"'),
                '\\' => try out.append(arena, '\\'),
                'n' => try out.append(arena, '\n'),
                'r' => try out.append(arena, '\r'),
                't' => try out.append(arena, '\t'),
                'b' => try out.append(arena, 0x08),
                'f' => try out.append(arena, 0x0c),
                ' ', '\t', '\r', '\n' => {
                    // Single-line basic strings reject escaped whitespace/newlines per TOML spec.
                    // Multiline basic strings (`allow_newlines`) trim trailing spaces/tabs, the
                    // newline, and any leading whitespace/newlines on subsequent lines.
                    if (!allow_newlines) return error.ExpectedString;
                    var j = i;
                    while (j < content.len and (content[j] == ' ' or content[j] == '\t')) : (j += 1) {}
                    if (j >= content.len or (content[j] != '\n' and content[j] != '\r')) {
                        return error.ExpectedString;
                    }
                    while (j < content.len and (content[j] == ' ' or content[j] == '\t' or content[j] == '\r' or content[j] == '\n')) : (j += 1) {}
                    i = j - 1;
                },
                'u', 'U' => {
                    const hex_len: usize = if (content[i] == 'u') 4 else 8;
                    if (i + hex_len >= content.len) return error.ExpectedString;
                    const hex_slice = content[i + 1 .. i + 1 + hex_len];
                    const cp_raw = std.fmt.parseInt(u32, hex_slice, 16) catch return error.ExpectedString;
                    if (cp_raw > 0x10FFFF or (cp_raw >= 0xD800 and cp_raw <= 0xDFFF)) {
                        return error.ExpectedString;
                    }
                    var utf8_buf: [4]u8 = undefined;
                    const encoded_len = std.unicode.utf8Encode(@intCast(cp_raw), &utf8_buf) catch return error.ExpectedString;
                    try out.appendSlice(arena, utf8_buf[0..encoded_len]);
                    i += hex_len;
                },
                else => return error.ExpectedString,
            }
        } else {
            try out.append(arena, content[i]);
        }
    }
    return out.toOwnedSlice(arena);
}

fn trimLeadingTomlNewline(s: []const u8) []const u8 {
    if (std.mem.startsWith(u8, s, "\r\n")) return s[2..];
    if (std.mem.startsWith(u8, s, "\n")) return s[1..];
    return s;
}

fn parseString(arena: std.mem.Allocator, raw: []const u8) ![]const u8 {
    if (raw.len >= 6 and std.mem.startsWith(u8, raw, "\"\"\"") and std.mem.endsWith(u8, raw, "\"\"\"")) {
        return unescapeBasicString(arena, trimLeadingTomlNewline(raw[3 .. raw.len - 3]), true);
    }
    if (raw.len >= 6 and std.mem.startsWith(u8, raw, "'''") and std.mem.endsWith(u8, raw, "'''")) {
        return arena.dupe(u8, trimLeadingTomlNewline(raw[3 .. raw.len - 3]));
    }
    if (raw.len < 2) return error.ExpectedString;
    if (raw[0] == '"' and raw[raw.len - 1] == '"') {
        return unescapeBasicString(arena, raw[1 .. raw.len - 1], false);
    }
    if (raw[0] == '\'' and raw[raw.len - 1] == '\'') {
        return arena.dupe(u8, raw[1 .. raw.len - 1]);
    }
    return error.ExpectedString;
}

fn parseBool(raw: []const u8) !bool {
    if (std.mem.eql(u8, raw, "true")) return true;
    if (std.mem.eql(u8, raw, "false")) return false;
    return error.ExpectedBool;
}

fn parseStringArray(arena: std.mem.Allocator, raw: []const u8) ![]const []const u8 {
    if (raw.len < 2 or raw[0] != '[' or raw[raw.len - 1] != ']') return error.ExpectedArray;
    const inner = std.mem.trim(u8, raw[1 .. raw.len - 1], " \t\r\n");
    if (inner.len == 0) return &.{};

    var list: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    while (i < inner.len) {
        while (i < inner.len and (inner[i] == ' ' or inner[i] == '\t' or inner[i] == '\r' or inner[i] == '\n' or inner[i] == ',')) : (i += 1) {}
        if (i >= inner.len) break;
        const quote = inner[i];
        if (quote != '"' and quote != '\'') return error.ExpectedString;
        i += 1;
        const start = i;
        var escape = false;
        while (i < inner.len) : (i += 1) {
            if (quote == '"') {
                if (escape) {
                    escape = false;
                    continue;
                }
                if (inner[i] == '\\') {
                    escape = true;
                    continue;
                }
            }
            if (inner[i] == quote) break;
        }
        if (i >= inner.len or inner[i] != quote) return error.ExpectedString;
        const elem = if (quote == '"')
            try unescapeBasicString(arena, inner[start..i], false)
        else
            try arena.dupe(u8, inner[start..i]);
        try list.append(arena, elem);
        i += 1;
    }
    return list.toOwnedSlice(arena);
}

fn computeConfigHash(toml_bytes: []const u8) hash.PrefixedHex {
    return hash.formatPrefixedHex(hash.hashTagged("config", &.{toml_bytes}));
}

test "parse TOML unicode escapes, literal strings, and multiline delimiters" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const toml_src =
        \\[project]
        \\name = "code\u004dap-\U0001F680"
        \\root = '.'
        \\languages = ['zig', "rust"]
        \\[output]
        \\dir = '''docs/diagrams'''
        \\
    ;
    const cfg = try parse(arena, toml_src);
    try std.testing.expectEqualStrings("codeMap-\u{1F680}", cfg.project_name);
    try std.testing.expectEqualStrings(".", cfg.project_root);
    try std.testing.expectEqual(@as(usize, 2), cfg.languages.len);
    try std.testing.expectEqualStrings("zig", cfg.languages[0]);
    try std.testing.expectEqualStrings("docs/diagrams", cfg.output_dir);

    const ml = try parseString(arena, "\"\"\"\nhello \\\n   \\\"world\\\"\"\"\"");
    try std.testing.expectEqualStrings("hello \"world\"", ml);
    try std.testing.expectError(error.ExpectedString, parseString(arena, "\"line1\nline2\""));
    try std.testing.expectError(error.ExpectedString, parseString(arena, "\"\\uD800\""));
}

test "parse valid uml.toml and compute deterministic config_hash" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const sample = try defaultToml("demo-app", arena);
    const cfg = try parse(arena, sample);

    try std.testing.expectEqualStrings("demo-app", cfg.project_name);
    try std.testing.expectEqual(@as(usize, 2), cfg.views.len);
    try std.testing.expectEqual(ViewMode.c4_rollup, cfg.views[0].mode);
    try std.testing.expectEqual(LodLevel.L0, cfg.views[0].lod);
    try std.testing.expectEqual(ViewMode.clustered, cfg.views[1].mode);
    try std.testing.expectEqualStrings("clustered", cfg.views[1].mode.toStr());
    try std.testing.expectEqual(ViewMode.clustered, try ViewMode.fromStr("clustered"));
    try std.testing.expectEqual(ViewMode.clustered, try ViewMode.fromStr("physical-clustered"));
    try std.testing.expectEqual(ViewMode.flat, try ViewMode.fromStr("flat"));
    try std.testing.expectEqual(ViewMode.flat, try ViewMode.fromStr("pure-logical"));
    try std.testing.expect(std.mem.startsWith(u8, &cfg.config_hash, "blake3:"));
}

test "parse multi-line TOML arrays with comments and trailing commas" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const toml_src =
        \\[project]
        \\name = "multiline-app"
        \\languages = [
        \\  "zig",
        \\  "rust", # systems
        \\]
        \\[views.slice]
        \\mode = "n-hop-slice"
        \\entry_symbols = [
        \\  "Engine",
        \\  "Runner",
        \\]
        \\[guardrails]
        \\deny = [
        \\  "src/ir/** -> src/emit/**",
        \\  "src/ir/** -> src/view/**", # no reverse dep
        \\  "src/view/** -> src/extract/**",
        \\]
        \\[output]
        \\adapters = [
        \\  "d2",
        \\  "mermaid",
        \\  "plantuml",
        \\]
        \\
    ;
    const cfg = try parse(arena, toml_src);
    try std.testing.expectEqual(@as(usize, 2), cfg.languages.len);
    try std.testing.expectEqualStrings("rust", cfg.languages[1]);
    try std.testing.expectEqual(@as(usize, 3), cfg.deny_rules.len);
    try std.testing.expectEqualStrings("src/view/**", cfg.deny_rules[1].to_glob);
    try std.testing.expectEqual(@as(usize, 3), cfg.adapters.len);
    try std.testing.expectEqual(@as(usize, 2), cfg.views[0].entry_symbols.len);
}

test "reject missing project name, unknown keys/sections, and invalid sequence view" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    try std.testing.expectError(error.MissingProjectName, parse(arena, "[output]\ndir = \"out\"\n"));
    try std.testing.expectError(error.UnknownConfigSection, parse(arena, "[unknown_sec]\nfoo = \"bar\"\n"));
    try std.testing.expectError(error.UnknownConfigKey, parse(arena,
        \\[project]
        \\name = "x"
        \\typo_key = "oops"
        \\
    ));
    try std.testing.expectError(error.DuplicateConfigKey, parse(arena,
        \\[project]
        \\name = "x"
        \\name = "y"
        \\
    ));
    try std.testing.expectError(error.MissingEntrySymbols, parse(arena,
        \\[project]
        \\name = "x"
        \\[views.seq]
        \\mode = "sequence"
        \\
    ));
}
