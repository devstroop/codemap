const std = @import("std");
const Io = std.Io;
const codemap = @import("codemap");

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const io = init.io;

    var stdout_buffer: [4096]u8 = undefined;
    var stdout_file_writer: Io.File.Writer = .init(.stdout(), io, &stdout_buffer);
    const stdout = &stdout_file_writer.interface;

    if (args.len <= 1 or std.mem.eql(u8, args[1], "--help") or std.mem.eql(u8, args[1], "-h")) {
        try printHelp(stdout);
        try stdout.flush();
        return @backingInt(codemap.ExitCode.ok);
    }

    if (std.mem.eql(u8, args[1], "--version") or std.mem.eql(u8, args[1], "-V")) {
        try stdout.print("codemap {s} (scene schema {s})\n", .{
            codemap.version,
            codemap.scene_schema_version,
        });
        try stdout.flush();
        return @backingInt(codemap.ExitCode.ok);
    }

    const cmd = args[1];
    if (std.mem.eql(u8, cmd, "init")) {
        return runInit(arena, io, stdout);
    } else if (std.mem.eql(u8, cmd, "gen")) {
        return runGen(arena, io, args[2..], stdout);
    } else if (std.mem.eql(u8, cmd, "check")) {
        return runCheck(arena, io, args[2..], stdout);
    } else if (std.mem.eql(u8, cmd, "diff")) {
        return runDiff(arena, io, args[2..], stdout);
    } else if (std.mem.eql(u8, cmd, "explain")) {
        return runExplain(arena, io, args[2..], stdout);
    } else if (std.mem.eql(u8, cmd, "inspect")) {
        return runInspect(arena, io, args[2..], stdout);
    }

    try stdout.print("codemap: unknown subcommand '{s}'\n", .{cmd});
    try stdout.flush();
    return @backingInt(codemap.ExitCode.config_or_io);
}

fn runInit(arena: std.mem.Allocator, io: Io, stdout: *Io.Writer) !u8 {
    const cwd = Io.Dir.cwd();
    const toml = try codemap.config.defaultToml("my-project", arena);
    try cwd.writeFile(io, .{ .sub_path = "uml.toml", .data = toml });
    try stdout.writeAll("Created uml.toml\n");
    try stdout.flush();
    return @backingInt(codemap.ExitCode.ok);
}

fn defaultJobs() u32 {
    const cpus = std.Thread.getCpuCount() catch 4;
    return @intCast(@max(1, @min(32, cpus)));
}

fn runGen(arena: std.mem.Allocator, io: Io, sub_args: []const []const u8, stdout: *Io.Writer) !u8 {
    var target_view: ?[]const u8 = null;
    var strict = false;
    var no_lsp = false;
    var no_cache = false;
    var trace_path: ?[]const u8 = null;
    var jobs: u32 = defaultJobs();
    var i: usize = 0;
    while (i < sub_args.len) : (i += 1) {
        const arg = sub_args[i];
        if (std.mem.eql(u8, arg, "--view")) {
            if (i + 1 >= sub_args.len) {
                try stdout.writeAll("error: --view requires a value\n");
                try stdout.flush();
                return @backingInt(codemap.ExitCode.config_or_io);
            }
            target_view = sub_args[i + 1];
            i += 1;
        } else if (std.mem.eql(u8, arg, "-j")) {
            if (i + 1 >= sub_args.len) {
                try stdout.writeAll("error: -j requires a positive integer\n");
                try stdout.flush();
                return @backingInt(codemap.ExitCode.config_or_io);
            }
            jobs = std.fmt.parseInt(u32, sub_args[i + 1], 10) catch {
                try stdout.print("error: invalid -j value '{s}'\n", .{sub_args[i + 1]});
                try stdout.flush();
                return @backingInt(codemap.ExitCode.config_or_io);
            };
            if (jobs == 0) jobs = 1;
            i += 1;
        } else if (std.mem.eql(u8, arg, "--strict")) {
            strict = true;
        } else if (std.mem.eql(u8, arg, "--no-lsp")) {
            no_lsp = true;
        } else if (std.mem.eql(u8, arg, "--no-cache")) {
            no_cache = true;
        } else if (std.mem.eql(u8, arg, "--trace")) {
            trace_path = ".codemap/telemetry/trace.json";
        } else if (std.mem.startsWith(u8, arg, "--trace=")) {
            const p = arg["--trace=".len..];
            trace_path = if (p.len > 0) p else ".codemap/telemetry/trace.json";
        } else {
            try stdout.print("error: unknown option '{s}' for `codemap gen`\n", .{arg});
            try stdout.flush();
            return @backingInt(codemap.ExitCode.config_or_io);
        }
    }
    const emit_trace = trace_path != null;

    const cwd = Io.Dir.cwd();
    const toml_bytes = cwd.readFileAlloc(io, "uml.toml", arena, .limited(1024 * 1024)) catch {
        try stdout.writeAll("error: uml.toml not found (run `codemap init` first)\n");
        try stdout.flush();
        return @backingInt(codemap.ExitCode.config_or_io);
    };

    const cfg = codemap.config.parse(arena, toml_bytes) catch |err| {
        try stdout.print("error: invalid uml.toml ({s})\n", .{@errorName(err)});
        try stdout.flush();
        return @backingInt(codemap.ExitCode.config_or_io);
    };

    var trace_spans: std.ArrayList(codemap.telemetry.TraceSpan) = .empty;
    const t_pipeline_start = Io.Clock.awake.now(io);

    const t_walk_start = Io.Clock.awake.now(io);
    const files = try codemap.workspace.walkWorkspaceWithOptions(arena, io, cfg.project_root, .{
        .languages = cfg.languages,
        .respect_gitignore = cfg.respect_gitignore,
    });
    if (emit_trace) try appendSpan(arena, &trace_spans, "workspace_walk", "io", t_pipeline_start, t_walk_start, Io.Clock.awake.now(io));

    var ir_arena_state: std.heap.ArenaAllocator = .init(arena);
    defer ir_arena_state.deinit();
    var g = codemap.ir.SemanticGraph.init(ir_arena_state.allocator());

    const t_extract_start = Io.Clock.awake.now(io);
    const extract_res = try codemap.extract.extractWorkspaceCached(&g, files, cfg, arena, if (!no_cache) io else null, jobs);
    if (emit_trace) try appendSpan(arena, &trace_spans, "tier1_extract", "extract", t_pipeline_start, t_extract_start, Io.Clock.awake.now(io));

    const t_lsp_start = Io.Clock.awake.now(io);
    const lsp_summary = if (!no_lsp)
        try codemap.lsp_client.applyLspResolutionCached(arena, io, &g, extract_res.unresolved, cfg, !no_cache)
    else
        codemap.lsp_client.LspRunSummary{ .remaining_unresolved = extract_res.unresolved.len };
    if (emit_trace) try appendSpan(arena, &trace_spans, "tier2_lsp", "lsp", t_pipeline_start, t_lsp_start, Io.Clock.awake.now(io));

    const t_freeze_start = Io.Clock.awake.now(io);
    try g.freeze();
    if (emit_trace) try appendSpan(arena, &trace_spans, "ir_freeze", "ir", t_pipeline_start, t_freeze_start, Io.Clock.awake.now(io));

    if (strict and (lsp_summary.remaining_unresolved > 0 or lsp_summary.servers_missing > 0)) {
        try stdout.print("error: --strict failed ({d} unresolved, {d} missing LSP server(s))\n", .{ lsp_summary.remaining_unresolved, lsp_summary.servers_missing });
        try stdout.flush();
        return @backingInt(codemap.ExitCode.strict_degraded);
    }

    try cwd.createDirPath(io, cfg.output_dir);

    for (cfg.views) |v| {
        if (target_view) |tv| {
            if (!std.mem.eql(u8, v.name, tv)) continue;
        }
        var view_arena_state: std.heap.ArenaAllocator = .init(arena);
        defer view_arena_state.deinit();
        const v_alloc = view_arena_state.allocator();

        const t_proj_start = Io.Clock.awake.now(io);
        const proj = try codemap.view.projectView(v_alloc, &g, cfg, v);
        if (emit_trace) try appendSpan(arena, &trace_spans, "view_project", "view", t_pipeline_start, t_proj_start, Io.Clock.awake.now(io));

        const t_emit_start = Io.Clock.awake.now(io);
        if (cfg.emit_scene_ir) {
            const ir_digest = try codemap.sys.hash.parsePrefixedHex(&proj.scene_ir.content_hash);
            const l3_key = codemap.cache.l3Key(ir_digest, &cfg.config_hash, codemap.scene_schema_version);
            const scene_bytes = if (!no_cache) codemap.cache.get(v_alloc, io, cfg.project_root, .l3, l3_key) else null;
            const final_bytes = if (scene_bytes) |cached| cached else blk: {
                var json_buf: std.Io.Writer.Allocating = .init(v_alloc);
                try proj.scene_ir.serializeCanonical(&json_buf.writer);
                if (!no_cache) {
                    codemap.cache.putAtomic(v_alloc, io, cfg.project_root, .l3, l3_key, json_buf.written()) catch |err| {
                        var err_buf: [256]u8 = undefined;
                        var stderr_writer: Io.File.Writer = .init(.stderr(), io, &err_buf);
                        stderr_writer.interface.print("warning: failed to write L3 cache entry ({s})\n", .{@errorName(err)}) catch {};
                        stderr_writer.interface.flush() catch {};
                    };
                }
                break :blk json_buf.written();
            };
            const scene_path = try std.fmt.allocPrint(v_alloc, "{s}/{s}.scene.json", .{ cfg.output_dir, v.name });
            try cwd.writeFile(io, .{ .sub_path = scene_path, .data = final_bytes });
            try stdout.print("wrote {s} ({s})\n", .{ scene_path, proj.scene_ir.content_hash });
        }

        for (cfg.adapters) |adapter| {
            var out_buf: std.Io.Writer.Allocating = .init(v_alloc);
            try codemap.emit.emit(adapter, &proj.scene_ir, &out_buf.writer);
            const out_path = try std.fmt.allocPrint(v_alloc, "{s}/{s}{s}", .{ cfg.output_dir, v.name, adapter.extension() });
            try cwd.writeFile(io, .{ .sub_path = out_path, .data = out_buf.written() });
            try stdout.print("wrote {s}\n", .{out_path});
        }
        if (emit_trace) try appendSpan(arena, &trace_spans, "emit_artifacts", "emit", t_pipeline_start, t_emit_start, Io.Clock.awake.now(io));
    }

    if (trace_path) |tp| {
        try appendSpan(arena, &trace_spans, "pipeline_total", "codemap", t_pipeline_start, t_pipeline_start, Io.Clock.awake.now(io));
        if (std.fs.path.dirname(tp)) |dir_name| {
            if (dir_name.len > 0) try cwd.createDirPath(io, dir_name);
        }
        var trace_buf: std.Io.Writer.Allocating = .init(arena);
        try codemap.telemetry.writePerfettoTrace(trace_spans.items, &trace_buf.writer);
        try cwd.writeFile(io, .{ .sub_path = tp, .data = trace_buf.written() });
        try stdout.print("wrote {s}\n", .{tp});
    }

    try stdout.flush();
    return @backingInt(codemap.ExitCode.ok);
}

fn appendSpan(
    arena: std.mem.Allocator,
    spans: *std.ArrayList(codemap.telemetry.TraceSpan),
    name: []const u8,
    cat: []const u8,
    origin: Io.Timestamp,
    start: Io.Timestamp,
    end: Io.Timestamp,
) !void {
    const ts_ns = origin.durationTo(start).nanoseconds;
    const dur_ns = start.durationTo(end).nanoseconds;
    const ts_us: u64 = if (ts_ns > 0) @intCast(@divTrunc(ts_ns, 1000)) else 0;
    const dur_us: u64 = if (dur_ns > 0) @intCast(@divTrunc(dur_ns, 1000)) else 1;
    try spans.append(arena, .{
        .name = name,
        .cat = cat,
        .ts_us = ts_us,
        .dur_us = dur_us,
    });
}

fn runCheck(arena: std.mem.Allocator, io: Io, sub_args: []const []const u8, stdout: *Io.Writer) !u8 {
    var fail_on_drift = false;
    var explain_drift = false;
    var json_output = false;
    var strict = false;
    var no_lsp = false;
    var no_cache = false;
    for (sub_args) |arg| {
        if (std.mem.eql(u8, arg, "--fail-on-drift")) {
            fail_on_drift = true;
        } else if (std.mem.eql(u8, arg, "--explain-drift")) {
            explain_drift = true;
        } else if (std.mem.eql(u8, arg, "--json")) {
            json_output = true;
        } else if (std.mem.eql(u8, arg, "--strict")) {
            strict = true;
        } else if (std.mem.eql(u8, arg, "--no-lsp")) {
            no_lsp = true;
        } else if (std.mem.eql(u8, arg, "--no-cache")) {
            no_cache = true;
        } else {
            try stdout.print("error: unknown option '{s}' for `codemap check`\n", .{arg});
            try stdout.flush();
            return @backingInt(codemap.ExitCode.config_or_io);
        }
    }

    const cwd = Io.Dir.cwd();
    const toml_bytes = cwd.readFileAlloc(io, "uml.toml", arena, .limited(1024 * 1024)) catch {
        try stdout.writeAll("error: uml.toml not found\n");
        try stdout.flush();
        return @backingInt(codemap.ExitCode.config_or_io);
    };
    const cfg = codemap.config.parse(arena, toml_bytes) catch |err| {
        try stdout.print("error: invalid uml.toml ({s})\n", .{@errorName(err)});
        try stdout.flush();
        return @backingInt(codemap.ExitCode.config_or_io);
    };

    const files = try codemap.workspace.walkWorkspaceWithOptions(arena, io, cfg.project_root, .{
        .languages = cfg.languages,
        .respect_gitignore = cfg.respect_gitignore,
    });
    var ir_arena_state: std.heap.ArenaAllocator = .init(arena);
    defer ir_arena_state.deinit();
    var g = codemap.ir.SemanticGraph.init(ir_arena_state.allocator());

    const extract_res = try codemap.extract.extractWorkspaceCached(&g, files, cfg, arena, if (!no_cache) io else null, defaultJobs());
    const lsp_summary = if (!no_lsp)
        try codemap.lsp_client.applyLspResolutionCached(arena, io, &g, extract_res.unresolved, cfg, !no_cache)
    else
        codemap.lsp_client.LspRunSummary{ .remaining_unresolved = extract_res.unresolved.len };
    try g.freeze();

    const strict_failed = strict and (lsp_summary.remaining_unresolved > 0 or lsp_summary.servers_missing > 0);
    const report = try codemap.guardrail.evaluate(arena, &g, cfg);
    const stats = codemap.telemetry.computeResolutionStats(&g);

    var diffs: std.ArrayList(codemap.scene_diff.SceneDiff) = .empty;
    var drifted = false;
    if (fail_on_drift or explain_drift or json_output) {
        for (cfg.views) |v| {
            const proj = try codemap.view.projectView(arena, &g, cfg, v);
            const d = try codemap.scene_diff.diffAgainstDisk(arena, io, cfg.output_dir, &proj.scene_ir);
            if (d.hasDrift()) drifted = true;
            try diffs.append(arena, d);
        }
    }

    const exit_code: codemap.ExitCode = if (strict_failed)
        .strict_degraded
    else if (report.hasFailures())
        .guardrail_fail
    else if (fail_on_drift and drifted)
        .drift_detected
    else
        .ok;

    if (json_output) {
        try writeCheckJson(stdout, exit_code, g.declarationCount(), stats, lsp_summary, report, diffs.items);
        try stdout.writeByte('\n');
        try stdout.flush();
        return @backingInt(exit_code);
    }

    if (strict_failed) {
        try stdout.print("check failed (--strict): {d} unresolved, {d} missing LSP server(s)\n", .{ lsp_summary.remaining_unresolved, lsp_summary.servers_missing });
        try stdout.flush();
        return @backingInt(codemap.ExitCode.strict_degraded);
    }

    if (report.hasFailures()) {
        for (report.violations) |v| {
            try stdout.print("DENY VIOLATION: {s} -> {s} ({s} -> {s}, rule: {s} -> {s})\n", .{
                v.from_path, v.to_path, v.from_fqn, v.to_fqn, v.rule_from, v.rule_to,
            });
        }
        for (report.cycles) |c| {
            try stdout.writeAll("CYCLE DETECTED (Tarjan SCC): ");
            for (c.members, 0..) |m, idx| {
                if (idx > 0) try stdout.writeAll(" <-> ");
                try stdout.writeAll(m);
            }
            try stdout.writeByte('\n');
        }
        try stdout.flush();
        return @backingInt(codemap.ExitCode.guardrail_fail);
    }

    if (fail_on_drift and drifted) {
        for (diffs.items) |d| {
            if (!d.hasDrift()) continue;
            if (explain_drift) {
                try d.writeHuman(stdout);
            } else {
                try stdout.print("DRIFT [{s}]: {s}\n", .{ d.view_name, @tagName(d.status) });
            }
        }
        try stdout.flush();
        return @backingInt(codemap.ExitCode.drift_detected);
    }

    try stdout.print("check OK ({d} entities, {d} edges [{d} import-resolved], {d} unresolved)\n", .{
        g.declarationCount(), stats.total_edges, stats.import_resolved, lsp_summary.remaining_unresolved,
    });
    try stdout.flush();
    return @backingInt(codemap.ExitCode.ok);
}

fn writeCheckJson(
    writer: *Io.Writer,
    exit_code: codemap.ExitCode,
    entities: usize,
    stats: codemap.telemetry.ResolutionStats,
    lsp_summary: codemap.lsp_client.LspRunSummary,
    report: codemap.guardrail.GuardrailReport,
    diffs: []const codemap.scene_diff.SceneDiff,
) !void {
    const j = codemap.sys.json;
    try writer.writeAll("{");
    try writer.writeAll("\"cycles\": [");
    for (report.cycles, 0..) |c, ci| {
        if (ci > 0) try writer.writeAll(", ");
        try writer.writeByte('[');
        for (c.members, 0..) |m, mi| {
            if (mi > 0) try writer.writeAll(", ");
            try j.writeEscapedString(writer, m);
        }
        try writer.writeByte(']');
    }
    try writer.writeAll("], \"drift\": [");
    for (diffs, 0..) |d, di| {
        if (di > 0) try writer.writeAll(", ");
        try d.writeJson(writer);
    }
    try writer.print("], \"edges\": {d}, \"entities\": {d}, \"exit_code\": {d}, \"import_resolved\": {d}, \"ok\": {s}, \"schema_version\": ", .{
        stats.total_edges,
        entities,
        @backingInt(exit_code),
        stats.import_resolved,
        if (exit_code == .ok) "true" else "false",
    });
    try j.writeEscapedString(writer, codemap.scene_schema_version);
    try writer.print(", \"unresolved\": {d}, \"violations\": [", .{lsp_summary.remaining_unresolved});
    for (report.violations, 0..) |v, vi| {
        if (vi > 0) try writer.writeAll(", ");
        try writer.writeAll("{\"from_fqn\": ");
        try j.writeEscapedString(writer, v.from_fqn);
        try writer.writeAll(", \"from_path\": ");
        try j.writeEscapedString(writer, v.from_path);
        try writer.writeAll(", \"rule_from\": ");
        try j.writeEscapedString(writer, v.rule_from);
        try writer.writeAll(", \"rule_to\": ");
        try j.writeEscapedString(writer, v.rule_to);
        try writer.writeAll(", \"to_fqn\": ");
        try j.writeEscapedString(writer, v.to_fqn);
        try writer.writeAll(", \"to_path\": ");
        try j.writeEscapedString(writer, v.to_path);
        try writer.writeByte('}');
    }
    try writer.writeAll("]}");
}

fn runDiff(arena: std.mem.Allocator, io: Io, sub_args: []const []const u8, stdout: *Io.Writer) !u8 {
    var target_view: ?[]const u8 = null;
    var json_output = false;
    var no_lsp = false;
    var no_cache = false;
    var jobs: u32 = defaultJobs();
    var i: usize = 0;
    while (i < sub_args.len) : (i += 1) {
        const arg = sub_args[i];
        if (std.mem.eql(u8, arg, "--view")) {
            if (i + 1 >= sub_args.len) {
                try stdout.writeAll("error: --view requires a value\n");
                try stdout.flush();
                return @backingInt(codemap.ExitCode.config_or_io);
            }
            target_view = sub_args[i + 1];
            i += 1;
        } else if (std.mem.eql(u8, arg, "-j")) {
            if (i + 1 >= sub_args.len) {
                try stdout.writeAll("error: -j requires a positive integer\n");
                try stdout.flush();
                return @backingInt(codemap.ExitCode.config_or_io);
            }
            jobs = std.fmt.parseInt(u32, sub_args[i + 1], 10) catch {
                try stdout.print("error: invalid -j value '{s}'\n", .{sub_args[i + 1]});
                try stdout.flush();
                return @backingInt(codemap.ExitCode.config_or_io);
            };
            if (jobs == 0) jobs = 1;
            i += 1;
        } else if (std.mem.eql(u8, arg, "--json")) {
            json_output = true;
        } else if (std.mem.eql(u8, arg, "--no-lsp")) {
            no_lsp = true;
        } else if (std.mem.eql(u8, arg, "--no-cache")) {
            no_cache = true;
        } else {
            try stdout.print("error: unknown option '{s}' for `codemap diff`\n", .{arg});
            try stdout.flush();
            return @backingInt(codemap.ExitCode.config_or_io);
        }
    }

    const cwd = Io.Dir.cwd();
    const toml_bytes = cwd.readFileAlloc(io, "uml.toml", arena, .limited(1024 * 1024)) catch {
        try stdout.writeAll("error: uml.toml not found\n");
        try stdout.flush();
        return @backingInt(codemap.ExitCode.config_or_io);
    };
    const cfg = codemap.config.parse(arena, toml_bytes) catch |err| {
        try stdout.print("error: invalid uml.toml ({s})\n", .{@errorName(err)});
        try stdout.flush();
        return @backingInt(codemap.ExitCode.config_or_io);
    };

    const files = try codemap.workspace.walkWorkspaceWithOptions(arena, io, cfg.project_root, .{
        .languages = cfg.languages,
        .respect_gitignore = cfg.respect_gitignore,
    });
    var g = codemap.ir.SemanticGraph.init(arena);
    const extract_res = try codemap.extract.extractWorkspaceCached(&g, files, cfg, arena, if (!no_cache) io else null, jobs);
    if (!no_lsp) {
        _ = try codemap.lsp_client.applyLspResolutionCached(arena, io, &g, extract_res.unresolved, cfg, !no_cache);
    }
    try g.freeze();

    var diffs: std.ArrayList(codemap.scene_diff.SceneDiff) = .empty;
    var drifted = false;
    for (cfg.views) |v| {
        if (target_view) |tv| {
            if (!std.mem.eql(u8, v.name, tv)) continue;
        }
        const proj = try codemap.view.projectView(arena, &g, cfg, v);
        const d = try codemap.scene_diff.diffAgainstDisk(arena, io, cfg.output_dir, &proj.scene_ir);
        if (d.hasDrift()) drifted = true;
        try diffs.append(arena, d);
    }

    if (json_output) {
        try stdout.writeAll("{\"drifted\": ");
        try stdout.writeAll(if (drifted) "true" else "false");
        try stdout.writeAll(", \"schema_version\": ");
        try codemap.sys.json.writeEscapedString(stdout, codemap.scene_schema_version);
        try stdout.writeAll(", \"views\": [");
        for (diffs.items, 0..) |d, di| {
            if (di > 0) try stdout.writeAll(", ");
            try d.writeJson(stdout);
        }
        try stdout.writeAll("]}\n");
    } else {
        for (diffs.items) |d| {
            try d.writeHuman(stdout);
        }
    }
    try stdout.flush();
    return @backingInt(if (drifted) codemap.ExitCode.drift_detected else codemap.ExitCode.ok);
}

fn runExplain(arena: std.mem.Allocator, io: Io, sub_args: []const []const u8, stdout: *Io.Writer) !u8 {
    var view_name: ?[]const u8 = null;
    var no_lsp = false;
    for (sub_args) |arg| {
        if (std.mem.eql(u8, arg, "--no-lsp")) {
            no_lsp = true;
        } else if (std.mem.startsWith(u8, arg, "-")) {
            try stdout.print("error: unknown option '{s}' for `codemap explain`\n", .{arg});
            try stdout.flush();
            return @backingInt(codemap.ExitCode.config_or_io);
        } else if (view_name == null) {
            view_name = arg;
        } else {
            try stdout.print("error: unexpected argument '{s}' for `codemap explain`\n", .{arg});
            try stdout.flush();
            return @backingInt(codemap.ExitCode.config_or_io);
        }
    }
    if (view_name == null) {
        try stdout.writeAll("usage: codemap explain <view> [--no-lsp]\n");
        try stdout.flush();
        return @backingInt(codemap.ExitCode.config_or_io);
    }
    const target_view_name = view_name.?;
    const cwd = Io.Dir.cwd();
    const toml_bytes = try cwd.readFileAlloc(io, "uml.toml", arena, .limited(1024 * 1024));
    const cfg = try codemap.config.parse(arena, toml_bytes);
    const files = try codemap.workspace.walkWorkspaceWithOptions(arena, io, cfg.project_root, .{
        .languages = cfg.languages,
        .respect_gitignore = cfg.respect_gitignore,
    });

    var g = codemap.ir.SemanticGraph.init(arena);
    const extract_res = try codemap.extract.extractWorkspaceCached(&g, files, cfg, arena, io, defaultJobs());
    if (!no_lsp) {
        _ = try codemap.lsp_client.applyLspResolutionCached(arena, io, &g, extract_res.unresolved, cfg, true);
    }
    try g.freeze();

    for (cfg.views) |v| {
        if (!std.mem.eql(u8, v.name, target_view_name)) continue;
        const proj = try codemap.view.projectView(arena, &g, cfg, v);
        try stdout.print("view {s}: {d} nodes, {d} edges, {d} dropped\n", .{
            v.name,
            proj.scene_ir.nodes.len,
            proj.scene_ir.edges.len,
            proj.drops.len,
        });
        for (proj.drops) |d| {
            try stdout.print("  drop {s} {s}: {s} ({s})\n", .{ d.target_kind, d.target_id, d.reason.toStr(), d.rule });
        }
        try stdout.flush();
        return @backingInt(codemap.ExitCode.ok);
    }
    try stdout.print("view '{s}' not found\n", .{target_view_name});
    try stdout.flush();
    return @backingInt(codemap.ExitCode.config_or_io);
}

fn runInspect(arena: std.mem.Allocator, io: Io, sub_args: []const []const u8, stdout: *Io.Writer) !u8 {
    var sym_opt: ?[]const u8 = null;
    var no_lsp = false;
    for (sub_args) |arg| {
        if (std.mem.eql(u8, arg, "--no-lsp")) {
            no_lsp = true;
        } else if (std.mem.startsWith(u8, arg, "-")) {
            try stdout.print("error: unknown option '{s}' for `codemap inspect`\n", .{arg});
            try stdout.flush();
            return @backingInt(codemap.ExitCode.config_or_io);
        } else if (sym_opt == null) {
            sym_opt = arg;
        } else {
            try stdout.print("error: unexpected argument '{s}' for `codemap inspect`\n", .{arg});
            try stdout.flush();
            return @backingInt(codemap.ExitCode.config_or_io);
        }
    }
    if (sym_opt == null) {
        try stdout.writeAll("usage: codemap inspect <symbol> [--no-lsp]\n");
        try stdout.flush();
        return @backingInt(codemap.ExitCode.config_or_io);
    }
    const sym = sym_opt.?;
    const cwd = Io.Dir.cwd();
    const toml_bytes = try cwd.readFileAlloc(io, "uml.toml", arena, .limited(1024 * 1024));
    const cfg = try codemap.config.parse(arena, toml_bytes);
    const files = try codemap.workspace.walkWorkspaceWithOptions(arena, io, cfg.project_root, .{
        .languages = cfg.languages,
        .respect_gitignore = cfg.respect_gitignore,
    });

    var g = codemap.ir.SemanticGraph.init(arena);
    const extract_res = try codemap.extract.extractWorkspaceCached(&g, files, cfg, arena, io, defaultJobs());
    if (!no_lsp) {
        _ = try codemap.lsp_client.applyLspResolutionCached(arena, io, &g, extract_res.unresolved, cfg, true);
    }
    try g.freeze();

    for (g.nodes.items, 0..) |node, idx| {
        if (!node.kind.isDeclaration()) continue;
        const name = g.strings.get(node.name);
        const fqn = g.strings.get(node.fqn);
        if (std.mem.eql(u8, name, sym) or std.mem.eql(u8, fqn, sym)) {
            const path = g.relPathOf(@intCast(idx));
            try stdout.print("{s} ({s}) @ {s}:{d}\n", .{ fqn, @tagName(node.kind), path, node.primary_span.line });
            try stdout.flush();
            return @backingInt(codemap.ExitCode.ok);
        }
    }
    try stdout.print("symbol '{s}' not found\n", .{sym});
    try stdout.flush();
    return @backingInt(codemap.ExitCode.config_or_io);
}

fn printHelp(writer: *Io.Writer) !void {
    try writer.writeAll(
        \\codemap - Deterministic polyglot UML & architecture generator
        \\
        \\Usage:
        \\  codemap <command> [options]
        \\
        \\Commands:
        \\  init       Scaffold a starter uml.toml
        \\  gen        Generate Scene IR and UML diagram outputs (D2, Mermaid, PlantUML, DOT)
        \\  check      Verify [guardrails] and CI drift (--fail-on-drift, --explain-drift, --json)
        \\  diff       Compare current code against committed Scene IR (--view, --json)
        \\  inspect    Inspect a symbol's containment and edges
        \\  explain    Explain dropped/folded elements in a view
        \\
        \\Options:
        \\  -h, --help      Show this help message
        \\  -V, --version   Show version information
        \\
    );
}

test "main module compiles and links codemap" {
    try std.testing.expectEqualStrings("0.1.0", codemap.version);
}
