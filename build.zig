const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const enable_treesitter = b.option(bool, "treesitter", "Link host libtree-sitter C runtime") orelse true;
    const treesitter_prefix = b.option([]const u8, "treesitter-prefix", "Custom prefix for libtree-sitter (include/ and lib/)");

    const build_options = b.addOptions();
    build_options.addOption(bool, "has_treesitter", enable_treesitter);
    build_options.addOption(bool, "has_bundled_grammars", enable_treesitter);

    // Core CodeMap library module
    const core_mod = b.addModule("codemap", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    core_mod.addOptions("build_options", build_options);

    // 7-language golden fixture anonymous imports for `zig build test`
    core_mod.addAnonymousImport("tests_zig_graph", .{ .root_source_file = b.path("tests/fixtures/zig/src/graph.zig") });
    core_mod.addAnonymousImport("tests_rust_model", .{ .root_source_file = b.path("tests/fixtures/rust/src/model.rs") });
    core_mod.addAnonymousImport("tests_go_service", .{ .root_source_file = b.path("tests/fixtures/go/src/service.go") });
    core_mod.addAnonymousImport("tests_ts_types", .{ .root_source_file = b.path("tests/fixtures/typescript/src/types.ts") });
    core_mod.addAnonymousImport("tests_py_protocol", .{ .root_source_file = b.path("tests/fixtures/python/src/protocol.py") });
    core_mod.addAnonymousImport("tests_java_service", .{ .root_source_file = b.path("tests/fixtures/java/src/Service.java") });
    core_mod.addAnonymousImport("tests_cpp_engine", .{ .root_source_file = b.path("tests/fixtures/cpp/src/engine.hpp") });

    if (enable_treesitter) {
        if (resolveMacosTreesitterPrefix(b, target, treesitter_prefix)) |prefix| {
            core_mod.addIncludePath(.{ .cwd_relative = b.fmt("{s}/include", .{prefix}) });
            core_mod.addObjectFile(.{ .cwd_relative = b.fmt("{s}/lib/libtree-sitter.a", .{prefix}) });
        } else {
            core_mod.linkSystemLibrary("tree-sitter", .{});
        }
        const ts_c_flags: []const []const u8 = &.{ "-std=c11", "-fno-sanitize=undefined" };
        core_mod.addIncludePath(b.path("vendor/grammars/rust/src"));
        core_mod.addCSourceFiles(.{
            .root = b.path("vendor/grammars/rust/src"),
            .files = &.{ "parser.c", "scanner.c" },
            .flags = ts_c_flags,
        });
        core_mod.addIncludePath(b.path("vendor/grammars/go/src"));
        core_mod.addCSourceFiles(.{
            .root = b.path("vendor/grammars/go/src"),
            .files = &.{"parser.c"},
            .flags = ts_c_flags,
        });
        core_mod.addIncludePath(b.path("vendor/grammars/typescript/src"));
        core_mod.addCSourceFiles(.{
            .root = b.path("vendor/grammars/typescript/src"),
            .files = &.{ "parser.c", "scanner.c" },
            .flags = ts_c_flags,
        });
        core_mod.addIncludePath(b.path("vendor/grammars/python/src"));
        core_mod.addCSourceFiles(.{
            .root = b.path("vendor/grammars/python/src"),
            .files = &.{ "parser.c", "scanner.c" },
            .flags = ts_c_flags,
        });
        core_mod.addIncludePath(b.path("vendor/grammars/java/src"));
        core_mod.addCSourceFiles(.{
            .root = b.path("vendor/grammars/java/src"),
            .files = &.{"parser.c"},
            .flags = ts_c_flags,
        });
        core_mod.addIncludePath(b.path("vendor/grammars/cpp/src"));
        core_mod.addCSourceFiles(.{
            .root = b.path("vendor/grammars/cpp/src"),
            .files = &.{ "parser.c", "scanner.c" },
            .flags = ts_c_flags,
        });
        core_mod.link_libc = true;
    }

    // Native CLI executable
    const exe = b.addExecutable(.{
        .name = "codemap",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "codemap", .module = core_mod },
            },
        }),
    });
    b.installArtifact(exe);

    // `zig build run`
    const run_step = b.step("run", "Run the CodeMap CLI");
    const run_cmd = b.addRunArtifact(exe);
    run_step.dependOn(&run_cmd.step);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();

    // `zig build test`
    const test_step = b.step("test", "Run unit, determinism, and leak tests");

    const core_tests = b.addTest(.{
        .root_module = core_mod,
    });
    test_step.dependOn(&b.addRunArtifact(core_tests).step);

    const exe_tests = b.addTest(.{
        .root_module = exe.root_module,
    });
    test_step.dependOn(&b.addRunArtifact(exe_tests).step);
}

fn resolveMacosTreesitterPrefix(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    explicit: ?[]const u8,
) ?[]const u8 {
    if (explicit) |raw_prefix| {
        const prefix = std.mem.trimEnd(u8, raw_prefix, "/");
        if (prefix.len == 0) std.debug.panic("-Dtreesitter-prefix must not be empty", .{});
        return prefix;
    }
    if (target.result.os.tag != .macos) return null;
    if (b.graph.environ_map.get("HOMEBREW_PREFIX")) |ep| {
        const trimmed = std.mem.trimEnd(u8, ep, "/");
        if (trimmed.len > 0) return trimmed;
    }
    return switch (target.result.cpu.arch) {
        .aarch64 => "/opt/homebrew",
        .x86_64 => "/usr/local",
        else => {
            std.log.warn("unknown macOS arch '{s}'; falling back to system tree-sitter or -Dtreesitter-prefix", .{@tagName(target.result.cpu.arch)});
            return null;
        },
    };
}
