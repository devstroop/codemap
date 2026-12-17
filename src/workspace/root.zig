const std = @import("std");
const Io = std.Io;
const fs = @import("../sys/fs.zig");
const hash = @import("../sys/hash.zig");

pub const engine_version = "0.1.0";

pub const Language = enum {
    zig,
    rust,
    go,
    typescript,
    python,
    java,
    cpp,
    unknown,

    pub fn fromExtension(rel_path: []const u8) Language {
        if (std.mem.endsWith(u8, rel_path, ".zig")) return .zig;
        if (std.mem.endsWith(u8, rel_path, ".rs")) return .rust;
        if (std.mem.endsWith(u8, rel_path, ".go")) return .go;
        if (std.mem.endsWith(u8, rel_path, ".ts") or std.mem.endsWith(u8, rel_path, ".tsx")) return .typescript;
        if (std.mem.endsWith(u8, rel_path, ".py")) return .python;
        if (std.mem.endsWith(u8, rel_path, ".java")) return .java;
        if (std.mem.endsWith(u8, rel_path, ".cpp") or std.mem.endsWith(u8, rel_path, ".hpp") or std.mem.endsWith(u8, rel_path, ".cc") or std.mem.endsWith(u8, rel_path, ".h")) return .cpp;
        return .unknown;
    }

    pub fn grammarVersion(self: Language) []const u8 {
        return switch (self) {
            .zig => "ts-zig-0.1",
            .rust => "ts-rust-0.1",
            .go => "ts-go-0.1",
            .typescript => "ts-ts-0.1",
            .python => "ts-py-0.1",
            .java => "ts-java-0.1",
            .cpp => "ts-cpp-0.1",
            .unknown => "none",
        };
    }

    pub fn defaultLspCommand(self: Language) ?[]const []const u8 {
        return switch (self) {
            .zig => &.{"zls"},
            .rust => &.{"rust-analyzer"},
            .go => &.{"gopls"},
            .typescript => &.{ "typescript-language-server", "--stdio" },
            .python => &.{ "pyright-langserver", "--stdio" },
            .java => &.{"jdtls"},
            .cpp => &.{"clangd"},
            .unknown => null,
        };
    }
};

pub const FileEntry = struct {
    file_id: u32,
    rel_path: []const u8,
    language: Language,
    content_hash: hash.Digest,
    l1_cache_key: hash.Digest,
    bytes: []const u8,
};

pub const WalkOptions = struct {
    include_globs: []const []const u8 = &.{},
    exclude_globs: []const []const u8 = &.{},
    languages: []const []const u8 = &.{},
    respect_gitignore: bool = true,
};

/// Deterministic O(|pattern| * |path|) glob matcher supporting `*`, `**`, and `?` over POSIX paths.
/// Uses iterative two-row DP with zero exponential backtracking.
pub fn matchGlob(pattern: []const u8, path: []const u8) bool {
    const max_stack = 4096;
    if (path.len >= max_stack) {
        return matchGlobFallback(pattern, path);
    }

    var row_a: [max_stack]bool = undefined;
    var row_b: [max_stack]bool = undefined;
    const n = path.len;
    var prev = row_a[0 .. n + 1];
    var next = row_b[0 .. n + 1];
    @memset(prev, false);
    prev[0] = true;

    var pi: usize = 0;
    while (pi < pattern.len) {
        if (std.mem.startsWith(u8, pattern[pi..], "**/")) {
            var seen_prev = false;
            for (0..n + 1) |j| {
                if (prev[j]) seen_prev = true;
                next[j] = prev[j] or (seen_prev and j > 0 and path[j - 1] == '/');
            }
            pi += 3;
        } else if (std.mem.eql(u8, pattern[pi..], "**")) {
            for (prev) |ok| {
                if (ok) return true;
            }
            return false;
        } else if (pattern[pi] == '*') {
            var active = false;
            for (0..n + 1) |j| {
                if (j > 0 and path[j - 1] == '/') active = false;
                if (prev[j]) active = true;
                next[j] = active;
            }
            pi += 1;
        } else if (pattern[pi] == '?') {
            next[0] = false;
            for (1..n + 1) |j| {
                next[j] = prev[j - 1] and path[j - 1] != '/';
            }
            pi += 1;
        } else {
            const c = pattern[pi];
            next[0] = false;
            for (1..n + 1) |j| {
                next[j] = prev[j - 1] and path[j - 1] == c;
            }
            pi += 1;
        }
        const tmp = prev;
        prev = next;
        next = tmp;
    }

    return prev[n];
}

fn matchGlobFallback(pat: []const u8, s: []const u8) bool {
    // Non-recursive iterative dual-checkpoint matcher for paths >= 4096 bytes.
    // Tracks independent checkpoints for `**/` (segment-level) and `*` (intra-segment)
    // so patterns like `**/*.zig` match both zero segments (`main.zig`) and nested paths.
    var pi: usize = 0;
    var si: usize = 0;
    var ds_pi: ?usize = null;
    var ds_si: usize = 0;
    var star_pi: ?usize = null;
    var star_si: usize = 0;

    while (si < s.len) {
        if (pi < pat.len and std.mem.startsWith(u8, pat[pi..], "**/")) {
            ds_pi = pi + 3;
            ds_si = si;
            star_pi = null;
            pi += 3;
        } else if (pi < pat.len and std.mem.eql(u8, pat[pi..], "**")) {
            return true;
        } else if (pi < pat.len and pat[pi] == '*') {
            star_pi = pi + 1;
            star_si = si;
            pi += 1;
        } else if (pi < pat.len and pat[pi] == '?' and s[si] != '/') {
            pi += 1;
            si += 1;
        } else if (pi < pat.len and pat[pi] == s[si]) {
            pi += 1;
            si += 1;
        } else if (star_pi != null and star_si < s.len and s[star_si] != '/') {
            star_si += 1;
            si = star_si;
            pi = star_pi.?;
        } else if (ds_pi) |dp| {
            const next_slash = std.mem.indexOfScalarPos(u8, s, ds_si, '/') orelse return false;
            ds_si = next_slash + 1;
            si = ds_si;
            pi = dp;
            star_pi = null;
        } else {
            return false;
        }
    }

    while (pi < pat.len) {
        if (std.mem.startsWith(u8, pat[pi..], "**/")) {
            pi += 3;
        } else if (std.mem.eql(u8, pat[pi..], "**")) {
            return true;
        } else if (pat[pi] == '*') {
            pi += 1;
        } else {
            return false;
        }
    }
    return true;
}

pub fn matchesAnyGlob(patterns: []const []const u8, rel_path: []const u8) bool {
    for (patterns) |p| {
        if (matchGlob(p, rel_path)) return true;
    }
    return false;
}

fn languageAllowed(languages: []const []const u8, lang: Language) bool {
    if (languages.len == 0) return true;
    const tag = @tagName(lang);
    for (languages) |l| {
        if (std.mem.eql(u8, l, tag)) return true;
        if (std.mem.eql(u8, l, "ts") and lang == .typescript) return true;
        if (std.mem.eql(u8, l, "c++") and lang == .cpp) return true;
    }
    return false;
}

const GitignoreRule = struct {
    pattern: []const u8,
    base_dir: []const u8 = "",
    is_negated: bool,
    dir_only: bool,
    anchored: bool,
};

fn parseGitignoreLine(arena: std.mem.Allocator, raw: []const u8, base_dir: []const u8) !?GitignoreRule {
    var line = std.mem.trimEnd(u8, raw, "\r");
    // Trim unescaped trailing spaces (odd number of preceding backslashes means escaped).
    while (line.len > 0 and line[line.len - 1] == ' ') {
        var bs: usize = 0;
        var j: usize = line.len - 1;
        while (j > 0 and line[j - 1] == '\\') : (j -= 1) {
            bs += 1;
        }
        if (bs % 2 == 1) break;
        line = line[0 .. line.len - 1];
    }
    if (line.len == 0 or line[0] == '#') return null;

    var is_negated = false;
    if (line[0] == '!') {
        is_negated = true;
        line = line[1..];
        if (line.len == 0) return null;
    }

    // Gitignore only treats backslash as an escape before '#', '!', ' ', and '\\'.
    var unescaped: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < line.len) : (i += 1) {
        if (line[i] == '\\' and i + 1 < line.len) {
            const next = line[i + 1];
            if (next == '#' or next == '!' or next == ' ' or next == '\\') {
                i += 1;
                try unescaped.append(arena, next);
                continue;
            }
        }
        try unescaped.append(arena, line[i]);
    }
    var pat = try unescaped.toOwnedSlice(arena);
    if (pat.len == 0) return null;

    var dir_only = false;
    if (pat[pat.len - 1] == '/') {
        dir_only = true;
        pat = pat[0 .. pat.len - 1];
        if (pat.len == 0) return null;
    }

    // Leading '/' anchors to base_dir and is stripped from pattern so matchGitignoreRule
    // always compares relative paths without a leading '/'.
    var anchored = false;
    if (pat[0] == '/') {
        anchored = true;
        pat = pat[1..];
    } else if (std.mem.indexOfScalar(u8, pat, '/') != null) {
        anchored = true;
    }
    if (pat.len == 0) return null;

    return .{
        .pattern = pat,
        .base_dir = base_dir,
        .is_negated = is_negated,
        .dir_only = dir_only,
        .anchored = anchored,
    };
}

fn matchGitignoreRule(rule: GitignoreRule, norm_path: []const u8) bool {
    const rel = if (rule.base_dir.len > 0) blk: {
        if (!std.mem.startsWith(u8, norm_path, rule.base_dir)) return false;
        if (norm_path.len <= rule.base_dir.len or norm_path[rule.base_dir.len] != '/') return false;
        break :blk norm_path[rule.base_dir.len + 1 ..];
    } else norm_path;

    if (rule.dir_only) {
        if (rule.anchored) {
            if (std.mem.startsWith(u8, rel, rule.pattern) and
                rel.len > rule.pattern.len and rel[rule.pattern.len] == '/')
                return true;
            var buf: [512]u8 = undefined;
            if (rule.pattern.len + 3 <= buf.len) {
                @memcpy(buf[0..rule.pattern.len], rule.pattern);
                @memcpy(buf[rule.pattern.len .. rule.pattern.len + 3], "/**");
                return matchGlob(buf[0 .. rule.pattern.len + 3], rel);
            }
            return false;
        }
        return hasIgnoredSegment(rel, rule.pattern);
    }

    if (rule.anchored) {
        return matchGlob(rule.pattern, rel);
    }
    if (matchGlob(rule.pattern, rel)) return true;
    const base = if (std.mem.lastIndexOfScalar(u8, rel, '/')) |idx| rel[idx + 1 ..] else rel;
    return matchGlob(rule.pattern, base);
}

fn isGitignored(rules: []const GitignoreRule, norm_path: []const u8) bool {
    var ignored = false;
    for (rules) |rule| {
        if (matchGitignoreRule(rule, norm_path)) {
            ignored = !rule.is_negated;
        }
    }
    return ignored;
}

fn loadGitignoreRulesFromDir(arena: std.mem.Allocator, io: Io, dir: Io.Dir, base_dir: []const u8) ![]const GitignoreRule {
    const bytes = dir.readFileAlloc(io, ".gitignore", arena, .limited(256 * 1024)) catch return &.{};
    var rules: std.ArrayList(GitignoreRule) = .empty;
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    while (lines.next()) |raw| {
        if (try parseGitignoreLine(arena, raw, base_dir)) |rule| {
            try rules.append(arena, rule);
        }
    }
    return rules.toOwnedSlice(arena);
}

/// Walks `root_path` deterministically using default options, sorting all discovered
/// source files lexicographically by normalized workspace-relative POSIX path.
pub fn walkWorkspace(
    arena: std.mem.Allocator,
    io: Io,
    root_path: []const u8,
    include_globs: []const []const u8,
    exclude_globs: []const []const u8,
) ![]FileEntry {
    return walkWorkspaceWithOptions(arena, io, root_path, .{
        .include_globs = include_globs,
        .exclude_globs = exclude_globs,
    });
}

/// Walks `root_path` deterministically with directory pruning, language filtering, and nested `.gitignore` support.
pub fn walkWorkspaceWithOptions(
    arena: std.mem.Allocator,
    io: Io,
    root_path: []const u8,
    opts: WalkOptions,
) ![]FileEntry {
    const cwd = Io.Dir.cwd();
    var root_dir = try cwd.openDir(io, root_path, .{ .iterate = true });
    defer root_dir.close(io);

    const gitignore_rules = if (opts.respect_gitignore)
        try loadGitignoreRulesFromDir(arena, io, root_dir, "")
    else
        &[_]GitignoreRule{};

    var entries: std.ArrayList(FileEntry) = .empty;
    try walkDirPruned(arena, io, root_dir, root_dir, "", opts, gitignore_rules, &entries);

    std.mem.sort(FileEntry, entries.items, {}, struct {
        fn lessThan(_: void, a: FileEntry, b: FileEntry) bool {
            return std.mem.order(u8, a.rel_path, b.rel_path) == .lt;
        }
    }.lessThan);

    for (entries.items, 0..) |*e, idx| {
        e.file_id = @intCast(idx);
    }
    return entries.toOwnedSlice(arena);
}

fn walkDirPruned(
    arena: std.mem.Allocator,
    io: Io,
    root_dir: Io.Dir,
    dir: Io.Dir,
    rel_prefix: []const u8,
    opts: WalkOptions,
    gitignore_rules: []const GitignoreRule,
    entries: *std.ArrayList(FileEntry),
) !void {
    var iter = dir.iterate();
    while (try iter.next(io)) |entry| {
        if (entry.kind == .directory) {
            if (isIgnoredDirName(entry.name)) continue;
            const child_rel = if (rel_prefix.len == 0)
                try arena.dupe(u8, entry.name)
            else
                try std.fmt.allocPrint(arena, "{s}/{s}", .{ rel_prefix, entry.name });

            if (gitignore_rules.len > 0) {
                const probe = try std.fmt.allocPrint(arena, "{s}/_", .{child_rel});
                if (isGitignored(gitignore_rules, probe)) continue;
            }

            var sub = dir.openDir(io, entry.name, .{ .iterate = true }) catch continue;
            defer sub.close(io);

            var child_rules = gitignore_rules;
            if (opts.respect_gitignore) {
                const local_rules = try loadGitignoreRulesFromDir(arena, io, sub, child_rel);
                if (local_rules.len > 0) {
                    const combined = try arena.alloc(GitignoreRule, gitignore_rules.len + local_rules.len);
                    @memcpy(combined[0..gitignore_rules.len], gitignore_rules);
                    @memcpy(combined[gitignore_rules.len..], local_rules);
                    child_rules = combined;
                }
            }

            try walkDirPruned(arena, io, root_dir, sub, child_rel, opts, child_rules, entries);
            continue;
        }
        if (entry.kind != .file) continue;

        const norm_path = if (rel_prefix.len == 0)
            try fs.normalizeRelPath(arena, entry.name)
        else
            try std.fmt.allocPrint(arena, "{s}/{s}", .{ rel_prefix, entry.name });

        const lang = Language.fromExtension(norm_path);
        if (lang == .unknown) continue;
        if (!languageAllowed(opts.languages, lang)) continue;

        if (opts.include_globs.len > 0 and !matchesAnyGlob(opts.include_globs, norm_path)) continue;
        if (opts.exclude_globs.len > 0 and matchesAnyGlob(opts.exclude_globs, norm_path)) continue;
        if (gitignore_rules.len > 0 and isGitignored(gitignore_rules, norm_path)) continue;

        const file_bytes = try root_dir.readFileAlloc(io, norm_path, arena, .limited(16 * 1024 * 1024));
        const c_hash = hash.hashBytes(file_bytes);
        const l1_key = hash.hashTagged("l1", &.{ &c_hash, lang.grammarVersion(), engine_version });

        try entries.append(arena, .{
            .file_id = 0,
            .rel_path = norm_path,
            .language = lang,
            .content_hash = c_hash,
            .l1_cache_key = l1_key,
            .bytes = file_bytes,
        });
    }
}

fn isIgnoredDirName(name: []const u8) bool {
    return std.mem.eql(u8, name, ".git") or
        std.mem.eql(u8, name, ".zig-cache") or
        std.mem.eql(u8, name, "zig-out") or
        std.mem.eql(u8, name, ".codemap") or
        std.mem.eql(u8, name, "target") or
        std.mem.eql(u8, name, "node_modules") or
        std.mem.eql(u8, name, "vendor") or
        std.mem.eql(u8, name, ".cache");
}

fn hasIgnoredSegment(path: []const u8, dir_name: []const u8) bool {
    if (std.mem.startsWith(u8, path, dir_name) and path.len > dir_name.len and path[dir_name.len] == '/') return true;
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, path, i, dir_name)) |pos| {
        const at_start = (pos == 0) or (path[pos - 1] == '/');
        const end = pos + dir_name.len;
        const at_end = (end < path.len) and (path[end] == '/');
        if (at_start and at_end) return true;
        i = pos + 1;
    }
    return false;
}

test "glob matcher handles **, *, ?, and edge cases deterministically" {
    try std.testing.expect(matchGlob("src/**", "src/ir/graph.zig"));
    try std.testing.expect(matchGlob("src/**/*.zig", "src/ir/graph.zig"));
    try std.testing.expect(!matchGlob("src/*.zig", "src/ir/graph.zig"));
    try std.testing.expect(matchGlob("**/generated/**", "a/b/generated/foo.rs"));
    try std.testing.expect(matchGlob("src/??/graph.zig", "src/ir/graph.zig"));
    try std.testing.expect(!matchGlob("src?ir/graph.zig", "src/ir/graph.zig"));
    try std.testing.expect(matchGlob("", ""));
    try std.testing.expect(!matchGlob("", "a"));
    try std.testing.expect(matchGlob("exact.zig", "exact.zig"));
    try std.testing.expect(!matchGlob("exact.zig", "other.zig"));
    try std.testing.expect(hasIgnoredSegment("vendor/.git/config", ".git"));
    try std.testing.expect(hasIgnoredSegment(".git/HEAD", ".git"));
    try std.testing.expect(!hasIgnoredSegment("src/git_helper.zig", ".git"));

    // Cross-check iterative DP (`matchGlob`) against non-recursive `matchGlobFallback`
    // across tricky `**/` and `*` combinations.
    const patterns = [_][]const u8{
        "**/foo",
        "**/*.zig",
        "**/a*b",
        "**/**/foo",
        "a/**/b/*.zig",
        "src/**/*.zig",
        "a/b/**/c*d/e?f",
        "**/generated/**",
    };
    const paths = [_][]const u8{
        "foo",
        "main.zig",
        "a/main.zig",
        "a/b/main.zig",
        "a/b/main.rs",
        "a123b",
        "x/y/a123b",
        "x/y/a/b",
        "a/b/foo.zig",
        "a/x/y/b/foo.zig",
        "a/b/cZZd/e1f",
        "a/b/mid/cZZd/e1f",
        "a/b/generated/foo.rs",
        "generated/foo.rs",
    };
    for (patterns) |pat| {
        for (paths) |p| {
            try std.testing.expectEqual(matchGlob(pat, p), matchGlobFallback(pat, p));
        }
    }
}

test "gitignore rules support negation, escapes, and anchored directory patterns" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const lines = [_][]const u8{
        "# comment",
        "*.log",
        "!important.log",
        "\\#notes.zig",
        "my\\ file.zig",
        "trail\\\\ ",
        "\\*.tmp",
        "/build/",
        "dist/",
    };
    var rules: std.ArrayList(GitignoreRule) = .empty;
    for (lines) |l| {
        if (try parseGitignoreLine(arena, l, "")) |r| try rules.append(arena, r);
    }
    if (try parseGitignoreLine(arena, "/local_only.zig", "sub")) |r| {
        try rules.append(arena, r);
    }
    try std.testing.expect(isGitignored(rules.items, "sub/local_only.zig"));
    try std.testing.expect(!isGitignored(rules.items, "local_only.zig"));

    try std.testing.expect(isGitignored(rules.items, "debug.log"));
    try std.testing.expect(isGitignored(rules.items, "sub/debug.log"));
    try std.testing.expect(!isGitignored(rules.items, "important.log"));
    try std.testing.expect(isGitignored(rules.items, "#notes.zig"));
    try std.testing.expect(isGitignored(rules.items, "my file.zig"));
    try std.testing.expect(isGitignored(rules.items, "trail\\"));
    try std.testing.expect(!isGitignored(rules.items, "a.tmp"));
    try std.testing.expect(isGitignored(rules.items, "build/out.zig"));
    try std.testing.expect(!isGitignored(rules.items, "sub/build/out.zig"));
    try std.testing.expect(isGitignored(rules.items, "sub/dist/bundle.js"));
}
