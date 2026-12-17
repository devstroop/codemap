const std = @import("std");
pub const sys = @import("sys/root.zig");
pub const config = @import("config/root.zig");
pub const workspace = @import("workspace/root.zig");
pub const cache = @import("workspace/cache.zig");
pub const ir = @import("ir/root.zig");
pub const extract = @import("extract/root.zig");
pub const treesitter = @import("extract/treesitter.zig");
pub const lsp = @import("extract/lsp.zig");
pub const lsp_client = @import("extract/lsp_client.zig");
pub const view = @import("view/root.zig");
pub const guardrail = @import("guardrail/root.zig");
pub const telemetry = @import("telemetry/root.zig");
pub const scene = @import("scene/root.zig");
pub const scene_diff = @import("scene/diff.zig");
pub const emit = @import("emit/root.zig");

pub const version = "0.1.0";
pub const scene_schema_version = "0.1.0";

pub const ExitCode = enum(u8) {
    ok = 0,
    guardrail_fail = 1,
    drift_detected = 2,
    config_or_io = 3,
    strict_degraded = 4,
};

test {
    _ = sys;
    _ = config;
    _ = workspace;
    _ = cache;
    _ = ir;
    _ = extract;
    _ = extract.l1_cache;
    _ = treesitter;
    _ = lsp;
    _ = lsp_client;
    _ = view;
    _ = guardrail;
    _ = telemetry;
    _ = scene;
    _ = scene_diff;
    _ = emit;
}

test "100x permuted-order chaos determinism gate over polyglot Rust + Go inputs" {
    var ws_arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer ws_arena_state.deinit();
    const ws_arena = ws_arena_state.allocator();

    const toml_src =
        \\[project]
        \\name = "polyglot-demo"
        \\[views.core_domain_uml]
        \\mode = "clustered"
        \\lod = "L2"
        \\include = ["src/**"]
        \\visibility = "public"
        \\[output]
        \\dir = "docs/diagrams"
        \\adapters = ["d2", "mermaid"]
        \\
    ;
    const cfg = try config.parse(ws_arena, toml_src);

    const rust_src =
        \\pub trait Runner {
        \\    fn run(&self);
        \\}
        \\pub struct Engine {
        \\    pub name: String,
        \\}
        \\impl Runner for Engine {
        \\    fn run(&self) {}
        \\}
    ;
    const go_src =
        \\package api
        \\type Handler interface {
        \\    Serve()
        \\}
        \\type Server struct {
        \\    Host string
        \\}
        \\func (s *Server) Serve() {}
    ;

    const base_files = [_]workspace.FileEntry{
        .{
            .file_id = 0,
            .rel_path = "src/api/server.go",
            .language = .go,
            .content_hash = sys.hash.hashBytes(go_src),
            .l1_cache_key = sys.hash.hashBytes(go_src),
            .bytes = go_src,
        },
        .{
            .file_id = 1,
            .rel_path = "src/core/engine.rs",
            .language = .rust,
            .content_hash = sys.hash.hashBytes(rust_src),
            .l1_cache_key = sys.hash.hashBytes(rust_src),
            .bytes = rust_src,
        },
    };

    var baseline_hash: ?sys.hash.PrefixedHex = null;
    var prng = std.Random.DefaultPrng.init(0xC0DE_62A9);
    const rand = prng.random();

    var run_idx: usize = 0;
    while (run_idx < 100) : (run_idx += 1) {
        var perm = base_files;
        if (rand.boolean()) {
            const tmp = perm[0];
            perm[0] = perm[1];
            perm[1] = tmp;
        }

        var ir_arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
        defer ir_arena_state.deinit();
        var g = ir.SemanticGraph.init(ir_arena_state.allocator());

        _ = try extract.extractWorkspace(&g, &perm, cfg, std.testing.allocator);
        try g.freeze();

        var view_arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
        defer view_arena_state.deinit();
        const proj = try view.projectView(view_arena_state.allocator(), &g, cfg, cfg.views[0]);

        if (baseline_hash) |bh| {
            try std.testing.expectEqualSlices(u8, &bh, &proj.scene_ir.content_hash);
        } else {
            baseline_hash = proj.scene_ir.content_hash;
            try std.testing.expectEqual(@as(usize, 4), proj.scene_ir.nodes.len);
            try std.testing.expectEqual(@as(usize, 2), proj.scene_ir.edges.len);
        }
    }
}

test "7-language golden fixture suite (zig, rust, go, ts, python, java, cpp)" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const toml_src =
        \\[project]
        \\name = "seven-lang-golden"
        \\[views.all_langs]
        \\mode = "clustered"
        \\lod = "L2"
        \\include = ["src/**"]
        \\visibility = "public"
        \\
    ;
    const cfg = try config.parse(arena, toml_src);

    const zig_src = @embedFile("tests_zig_graph");
    const rust_src = @embedFile("tests_rust_model");
    const go_src = @embedFile("tests_go_service");
    const ts_src = @embedFile("tests_ts_types");
    const py_src = @embedFile("tests_py_protocol");
    const java_src = @embedFile("tests_java_service");
    const cpp_src = @embedFile("tests_cpp_engine");

    const files = [_]workspace.FileEntry{
        .{ .file_id = 0, .rel_path = "src/graph.zig", .language = .zig, .content_hash = sys.hash.hashBytes(zig_src), .l1_cache_key = sys.hash.hashBytes(zig_src), .bytes = zig_src },
        .{ .file_id = 1, .rel_path = "src/model.rs", .language = .rust, .content_hash = sys.hash.hashBytes(rust_src), .l1_cache_key = sys.hash.hashBytes(rust_src), .bytes = rust_src },
        .{ .file_id = 2, .rel_path = "src/service.go", .language = .go, .content_hash = sys.hash.hashBytes(go_src), .l1_cache_key = sys.hash.hashBytes(go_src), .bytes = go_src },
        .{ .file_id = 3, .rel_path = "src/types.ts", .language = .typescript, .content_hash = sys.hash.hashBytes(ts_src), .l1_cache_key = sys.hash.hashBytes(ts_src), .bytes = ts_src },
        .{ .file_id = 4, .rel_path = "src/protocol.py", .language = .python, .content_hash = sys.hash.hashBytes(py_src), .l1_cache_key = sys.hash.hashBytes(py_src), .bytes = py_src },
        .{ .file_id = 5, .rel_path = "src/Service.java", .language = .java, .content_hash = sys.hash.hashBytes(java_src), .l1_cache_key = sys.hash.hashBytes(java_src), .bytes = java_src },
        .{ .file_id = 6, .rel_path = "src/engine.hpp", .language = .cpp, .content_hash = sys.hash.hashBytes(cpp_src), .l1_cache_key = sys.hash.hashBytes(cpp_src), .bytes = cpp_src },
    };

    var g = ir.SemanticGraph.init(arena);
    _ = try extract.extractWorkspace(&g, &files, cfg, std.testing.allocator);
    try g.freeze();

    const proj = try view.projectView(arena, &g, cfg, cfg.views[0]);
    try std.testing.expectEqual(@as(usize, 14), proj.scene_ir.nodes.len);
    try std.testing.expectEqual(@as(usize, 5), proj.scene_ir.edges.len);

    var d2_buf: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer d2_buf.deinit();
    try emit.emit(.d2, &proj.scene_ir, &d2_buf.writer);
    try std.testing.expect(std.mem.startsWith(u8, d2_buf.written(), "# CodeMap D2"));

    var mmd_buf: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer mmd_buf.deinit();
    try emit.emit(.mermaid, &proj.scene_ir, &mmd_buf.writer);
    try std.testing.expect(std.mem.startsWith(u8, mmd_buf.written(), "classDiagram"));
}

test "parallel -j 4 matches -j 1 SceneIR content_hash bit-for-bit" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const toml_src =
        \\[project]
        \\name = "parallel-determinism"
        \\[views.all_langs]
        \\mode = "clustered"
        \\lod = "L2"
        \\include = ["src/**"]
        \\visibility = "public"
        \\
    ;
    const cfg = try config.parse(arena, toml_src);

    const zig_src = @embedFile("tests_zig_graph");
    const rust_src = @embedFile("tests_rust_model");
    const go_src = @embedFile("tests_go_service");
    const ts_src = @embedFile("tests_ts_types");

    const files = [_]workspace.FileEntry{
        .{ .file_id = 0, .rel_path = "src/graph.zig", .language = .zig, .content_hash = sys.hash.hashBytes(zig_src), .l1_cache_key = sys.hash.hashBytes(zig_src), .bytes = zig_src },
        .{ .file_id = 1, .rel_path = "src/model.rs", .language = .rust, .content_hash = sys.hash.hashBytes(rust_src), .l1_cache_key = sys.hash.hashBytes(rust_src), .bytes = rust_src },
        .{ .file_id = 2, .rel_path = "src/service.go", .language = .go, .content_hash = sys.hash.hashBytes(go_src), .l1_cache_key = sys.hash.hashBytes(go_src), .bytes = go_src },
        .{ .file_id = 3, .rel_path = "src/types.ts", .language = .typescript, .content_hash = sys.hash.hashBytes(ts_src), .l1_cache_key = sys.hash.hashBytes(ts_src), .bytes = ts_src },
    };

    var g1 = ir.SemanticGraph.init(arena);
    _ = try extract.extractWorkspaceParallel(&g1, &files, cfg, std.testing.allocator, 1);
    try g1.freeze();
    const p1 = try view.projectView(arena, &g1, cfg, cfg.views[0]);

    var g4 = ir.SemanticGraph.init(arena);
    _ = try extract.extractWorkspaceParallel(&g4, &files, cfg, std.testing.allocator, 4);
    try g4.freeze();
    const p4 = try view.projectView(arena, &g4, cfg, cfg.views[0]);

    try std.testing.expectEqualSlices(u8, &p1.scene_ir.content_hash, &p4.scene_ir.content_hash);
}
