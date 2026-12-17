const std = @import("std");
const config = @import("../config/root.zig");
const scene = @import("../scene/root.zig");

/// Translates a canonical `SceneIR` into any supported UML / diagram text format
/// for external rendering engines (D2, Mermaid, PlantUML, Graphviz DOT).
pub fn emit(adapter: config.AdapterKind, s: *const scene.SceneIR, writer: *std.Io.Writer) !void {
    switch (adapter) {
        .d2 => try emitD2(s, writer),
        .mermaid => try emitMermaid(s, writer),
        .plantuml => try emitPlantUml(s, writer),
        .dot => try emitDot(s, writer),
    }
}

pub fn emitD2(s: *const scene.SceneIR, writer: *std.Io.Writer) !void {
    try writer.print("# CodeMap D2 ({s}, {s})\n", .{ s.view_name, s.content_hash });
    try writer.print("direction: {s}\n\n", .{switch (s.direction) {
        .TB => "down",
        .BT => "up",
        .LR => "right",
        .RL => "left",
    }});

    for (s.clusters) |c| {
        try writeSafeId(c.id, writer);
        try writer.writeAll(": ");
        try writeQuoted(c.label, writer);
        try writer.writeAll(" {\n");
        for (s.nodes) |n| {
            if (n.cluster_id) |ncid| {
                if (std.mem.eql(u8, ncid, c.id)) try writeD2Node(n, "  ", writer);
            }
        }
        try writer.writeAll("}\n\n");
    }

    for (s.nodes) |n| {
        if (n.cluster_id == null) try writeD2Node(n, "", writer);
    }

    const nodes_sorted = isNodesSortedById(s.nodes);
    for (s.edges) |e| {
        const from_path = fullD2NodePath(s, e.from, nodes_sorted);
        const to_path = fullD2NodePath(s, e.to, nodes_sorted);
        const is_implements = std.mem.eql(u8, e.kind, "implements");
        const is_inherits = std.mem.eql(u8, e.kind, "inherits");
        const is_composes = std.mem.eql(u8, e.kind, "composes");
        const is_aggregates = std.mem.eql(u8, e.kind, "aggregates");

        if (from_path.cluster) |fc| {
            try writeSafeId(fc, writer);
            try writer.writeByte('.');
        }
        try writeSafeId(e.from, writer);
        try writer.writeAll(if (is_composes or is_aggregates) " <-> " else " -> ");
        if (to_path.cluster) |tc| {
            try writeSafeId(tc, writer);
            try writer.writeByte('.');
        }
        try writeSafeId(e.to, writer);
        try writer.writeAll(": ");
        try writeQuoted(if (e.label.len > 0) e.label else e.kind, writer);
        if (is_implements) {
            try writer.writeAll(" { style.stroke-dash: 4; target-arrowhead.shape: triangle; target-arrowhead.style.filled: false }");
        } else if (is_inherits) {
            try writer.writeAll(" { target-arrowhead.shape: triangle; target-arrowhead.style.filled: false }");
        } else if (is_composes) {
            try writer.writeAll(" { source-arrowhead.shape: diamond; source-arrowhead.style.filled: true }");
        } else if (is_aggregates) {
            try writer.writeAll(" { source-arrowhead.shape: diamond; source-arrowhead.style.filled: false }");
        }
        try writer.writeByte('\n');
    }
}

fn writeD2Node(n: scene.Node, indent: []const u8, writer: *std.Io.Writer) !void {
    try writer.writeAll(indent);
    try writeSafeId(n.id, writer);
    try writer.writeAll(": ");
    try writeQuoted(n.title, writer);
    try writer.writeAll(" {\n");
    try writer.print("{s}  shape: class\n", .{indent});
    for (n.stereotypes) |st| {
        try writer.print("{s}  \"<<", .{indent});
        try writeQuotedInner(st, writer);
        try writer.writeAll(">>\": \"\"\n");
    }
    for (n.compartments) |comp| {
        for (comp.items) |item| {
            const parts = splitD2ClassMember(comp.kind, item);
            try writer.print("{s}  ", .{indent});
            try writeQuoted(parts.key, writer);
            try writer.writeAll(": ");
            try writeQuoted(parts.val, writer);
            try writer.writeByte('\n');
        }
    }
    try writer.print("{s}}}\n", .{indent});
}

const D2MemberParts = struct {
    key: []const u8,
    val: []const u8,
};

/// Splits a UML member string into D2 `shape: class` `"key": "value"` form.
/// Methods keep their parameter list in `key` (ending with `)`) so D2 places
/// them in the methods compartment, and move the return type into `val`.
/// Fields/variants split on the first `:` outside parentheses.
fn splitD2ClassMember(kind: scene.CompartmentKind, item: []const u8) D2MemberParts {
    if (kind == .methods) {
        // Go methods with receivers have two `(...)` groups: `func (r *Recv) Name(args) Ret`
        const has_go_recv = std.mem.indexOf(u8, item, "func (") != null;
        var paren_depth: usize = 0;
        var closed_groups: usize = 0;
        const target_group: usize = if (has_go_recv) 2 else 1;
        var split_idx: ?usize = null;

        for (item, 0..) |c, i| {
            if (c == '(') {
                paren_depth += 1;
            } else if (c == ')') {
                if (paren_depth > 0) {
                    paren_depth -= 1;
                    if (paren_depth == 0) {
                        closed_groups += 1;
                        if (closed_groups == target_group) {
                            split_idx = i + 1;
                            break;
                        }
                    }
                }
            }
        }

        if (split_idx) |idx| {
            const key = std.mem.trimEnd(u8, item[0..idx], " \t");
            var val = std.mem.trim(u8, item[idx..], " \t\r\n");
            if (std.mem.startsWith(u8, val, "->") or std.mem.startsWith(u8, val, "=>")) {
                val = std.mem.trimStart(u8, val[2..], " \t");
            } else if (std.mem.startsWith(u8, val, ":")) {
                val = std.mem.trimStart(u8, val[1..], " \t");
            }
            val = std.mem.trimEnd(u8, val, ":;");
            return .{ .key = key, .val = val };
        }
        return .{ .key = item, .val = "" };
    }

    // Fields / variants / exports: split on first `:` outside parentheses
    var paren_depth: usize = 0;
    for (item, 0..) |c, i| {
        if (c == '(') {
            paren_depth += 1;
        } else if (c == ')') {
            if (paren_depth > 0) paren_depth -= 1;
        } else if (c == ':' and paren_depth == 0) {
            return .{
                .key = std.mem.trimEnd(u8, item[0..i], " \t"),
                .val = std.mem.trimStart(u8, item[i + 1 ..], " \t"),
            };
        }
    }
    return .{ .key = item, .val = "" };
}

fn isNodesSortedById(nodes: []const scene.Node) bool {
    if (nodes.len <= 1) return true;
    for (nodes[0 .. nodes.len - 1], nodes[1..]) |a, b| {
        if (std.mem.order(u8, a.id, b.id) == .gt) return false;
    }
    return true;
}

fn fullD2NodePath(s: *const scene.SceneIR, node_id: []const u8, nodes_sorted: bool) struct { cluster: ?[]const u8 } {
    if (nodes_sorted) {
        var lo: usize = 0;
        var hi: usize = s.nodes.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            switch (std.mem.order(u8, s.nodes[mid].id, node_id)) {
                .eq => return .{ .cluster = s.nodes[mid].cluster_id },
                .lt => lo = mid + 1,
                .gt => hi = mid,
            }
        }
        return .{ .cluster = null };
    }
    for (s.nodes) |n| {
        if (std.mem.eql(u8, n.id, node_id)) return .{ .cluster = n.cluster_id };
    }
    return .{ .cluster = null };
}

pub fn emitMermaid(s: *const scene.SceneIR, writer: *std.Io.Writer) !void {
    if (s.mode == .sequence) {
        try writer.writeAll("sequenceDiagram\n");
        for (s.nodes) |n| {
            try writer.writeAll("  participant ");
            try writeSafeId(n.id, writer);
            try writer.writeAll(" as ");
            try writeMermaidLabel(n.title, writer);
            try writer.writeByte('\n');
        }
        for (s.edges) |e| {
            try writer.writeAll("  ");
            try writeSafeId(e.from, writer);
            try writer.writeAll("->>");
            try writeSafeId(e.to, writer);
            try writer.writeAll(": ");
            try writeMermaidLabel(if (e.label.len > 0) e.label else e.kind, writer);
            try writer.writeByte('\n');
        }
        return;
    }

    try writer.writeAll("classDiagram\n");
    try writer.print("  direction {s}\n", .{s.direction.toStr()});

    for (s.clusters) |c| {
        try writer.writeAll("  namespace ");
        try writeSafeId(if (c.label.len > 0) c.label else c.id, writer);
        try writer.writeAll(" {\n");
        for (s.nodes) |n| {
            if (n.cluster_id) |ncid| {
                if (std.mem.eql(u8, ncid, c.id)) {
                    try writeMermaidNode(n, "    ", writer);
                }
            }
        }
        try writer.writeAll("  }\n");
    }

    for (s.nodes) |n| {
        if (n.cluster_id == null) {
            try writeMermaidNode(n, "  ", writer);
        }
    }

    for (s.edges) |e| {
        const arrow = if (std.mem.eql(u8, e.kind, "implements"))
            "..|>"
        else if (std.mem.eql(u8, e.kind, "inherits"))
            "--|>"
        else if (std.mem.eql(u8, e.kind, "composes"))
            "*--"
        else
            "-->";
        try writer.writeAll("  ");
        try writeSafeId(e.from, writer);
        try writer.print(" {s} ", .{arrow});
        try writeSafeId(e.to, writer);
        try writer.writeAll(" : ");
        try writeMermaidLabel(if (e.label.len > 0) e.label else e.kind, writer);
        try writer.writeByte('\n');
    }
}

fn writeMermaidNode(n: scene.Node, indent: []const u8, writer: *std.Io.Writer) !void {
    try writer.print("{s}class ", .{indent});
    try writeSafeId(n.id, writer);
    try writer.writeAll("[\"");
    try writeMermaidLabel(n.title, writer);
    try writer.writeAll("\"] {\n");
    for (n.stereotypes) |st| {
        try writer.print("{s}  <<", .{indent});
        try writeMermaidLabel(st, writer);
        try writer.writeAll(">>\n");
    }
    for (n.compartments) |comp| {
        for (comp.items) |item| {
            try writer.print("{s}  ", .{indent});
            try writeMermaidMember(item, writer);
            try writer.writeByte('\n');
        }
    }
    try writer.print("{s}}}\n", .{indent});
}

pub fn emitPlantUml(s: *const scene.SceneIR, writer: *std.Io.Writer) !void {
    try writer.writeAll("@startuml\n");
    for (s.nodes) |n| {
        try writer.writeAll("class ");
        try writeQuoted(n.title, writer);
        try writer.writeAll(" as ");
        try writeSafeId(n.id, writer);
        try writer.writeAll(" {\n");
        for (n.compartments) |comp| {
            for (comp.items) |item| try writer.print("  {s}\n", .{item});
        }
        try writer.writeAll("}\n");
    }
    for (s.edges) |e| {
        try writeSafeId(e.from, writer);
        try writer.writeAll(" --> ");
        try writeSafeId(e.to, writer);
        try writer.print(" : {s}\n", .{if (e.label.len > 0) e.label else e.kind});
    }
    try writer.writeAll("@enduml\n");
}

pub fn emitDot(s: *const scene.SceneIR, writer: *std.Io.Writer) !void {
    try writer.writeAll("digraph ");
    try writeQuoted(s.view_name, writer);
    try writer.print(" {{\n  rankdir={s};\n  node [shape=record];\n", .{s.direction.toStr()});
    for (s.nodes) |n| {
        try writer.writeAll("  ");
        try writeSafeId(n.id, writer);
        try writer.writeAll(" [label=");
        try writeDotRecordQuoted(n.title, writer);
        try writer.writeAll("];\n");
    }
    for (s.edges) |e| {
        try writer.writeAll("  ");
        try writeSafeId(e.from, writer);
        try writer.writeAll(" -> ");
        try writeSafeId(e.to, writer);
        try writer.writeAll(" [label=");
        try writeQuoted(if (e.label.len > 0) e.label else e.kind, writer);
        try writer.writeAll("];\n");
    }
    try writer.writeAll("}\n");
}

/// Writes a strictly `[A-Za-z][A-Za-z0-9_]*` identifier valid across D2, Mermaid,
/// PlantUML, and Graphviz DOT.
fn writeSafeId(id: []const u8, writer: *std.Io.Writer) !void {
    if (id.len == 0) {
        try writer.writeAll("n_");
        return;
    }
    if (!std.ascii.isAlphabetic(id[0])) {
        try writer.writeAll("n_");
    }
    for (id) |c| {
        if (std.ascii.isAlphanumeric(c) or c == '_') {
            try writer.writeByte(c);
        } else {
            try writer.writeByte('_');
        }
    }
}

fn writeQuoted(text: []const u8, writer: *std.Io.Writer) !void {
    try writer.writeByte('"');
    try writeQuotedInner(text, writer);
    try writer.writeByte('"');
}

fn writeQuotedInner(text: []const u8, writer: *std.Io.Writer) !void {
    for (text) |c| {
        switch (c) {
            '\\' => try writer.writeAll("\\\\"),
            '"' => try writer.writeAll("\\\""),
            '\n' => try writer.writeAll("\\n"),
            '\r' => {},
            else => try writer.writeByte(c),
        }
    }
}

/// Escapes Graphviz `shape=record` structural metacharacters (`{`, `}`, `<`, `>`, `|`)
/// in addition to standard quoted string escapes.
fn writeDotRecordQuoted(text: []const u8, writer: *std.Io.Writer) !void {
    try writer.writeByte('"');
    for (text) |c| {
        switch (c) {
            '\\' => try writer.writeAll("\\\\"),
            '"' => try writer.writeAll("\\\""),
            '{', '}', '<', '>', '|' => {
                try writer.writeByte('\\');
                try writer.writeByte(c);
            },
            '\n' => try writer.writeAll("\\n"),
            '\r' => {},
            else => try writer.writeByte(c),
        }
    }
    try writer.writeByte('"');
}

fn writeMermaidLabel(text: []const u8, writer: *std.Io.Writer) !void {
    for (text) |c| {
        switch (c) {
            '"', '`' => try writer.writeByte('\''),
            '<', '>' => try writer.writeByte('~'),
            '#' => try writer.writeByte('_'),
            ';' => try writer.writeByte(','),
            '\n' => try writer.writeByte(' '),
            '\r' => {},
            else => try writer.writeByte(c),
        }
    }
}

/// Sanitizes a UML class member line for Mermaid `classDiagram` blocks:
/// replaces `->`/`=>` with `:`, `<`/`>` with Mermaid's generic `~`,
/// `{`/`}` with `[`/`]`, `"` with `'`, strips newlines, and closes
/// any truncated `(` parameter list with `...)`.
fn writeMermaidMember(item: []const u8, writer: *std.Io.Writer) !void {
    var paren_depth: usize = 0;
    var i: usize = 0;
    while (i < item.len) {
        if (i + 1 < item.len and ((item[i] == '-' and item[i + 1] == '>') or (item[i] == '=' and item[i + 1] == '>'))) {
            try writer.writeByte(':');
            i += 2;
            continue;
        }
        const c = item[i];
        switch (c) {
            '<', '>' => try writer.writeByte('~'),
            '{' => try writer.writeByte('['),
            '}' => try writer.writeByte(']'),
            '"' => try writer.writeByte('\''),
            '\r' => {},
            '\n' => try writer.writeByte(' '),
            '(' => {
                paren_depth += 1;
                try writer.writeByte('(');
            },
            ')' => {
                if (paren_depth > 0) paren_depth -= 1;
                try writer.writeByte(')');
            },
            else => try writer.writeByte(c),
        }
        i += 1;
    }
    if (paren_depth > 0) {
        try writer.writeAll("...");
        while (paren_depth > 0) : (paren_depth -= 1) {
            try writer.writeByte(')');
        }
    }
}

test "emitMermaid sanitizes C4 slash IDs, numeric IDs, members, and emits namespaces" {
    const hash = @import("../sys/hash.zig");

    var clusters = [_]scene.Cluster{
        .{ .id = "cluster:services/billing", .label = "services/billing", .kind = .folder },
    };
    const comps_a = [_]scene.Compartment{
        .{
            .kind = .methods,
            .items = &.{
                "+ fn charge(&self, invoice: &Invoice) -> Result<Receipt, Error>",
                "+ fn addContainer(",
                "+ fn build(cfg: { k: \"v\" }) => Promise<void>",
            },
        },
    };
    var nodes = [_]scene.Node{
        .{
            .id = "c4:apps/web-api",
            .cluster_id = null,
            .title = "apps/web-api",
            .stereotypes = &.{"container"},
            .source_ref = .{ .path = "apps/web-api/main.ts", .line = 1 },
            .compartments = &.{},
        },
        .{
            .id = "052eb7e15b8640b6",
            .cluster_id = "cluster:services/billing",
            .title = "BillingService",
            .stereotypes = &.{"struct"},
            .source_ref = .{ .path = "services/billing/service.rs", .line = 1 },
            .compartments = &comps_a,
        },
    };
    var edges = [_]scene.Edge{
        .{
            .id = "edge:1",
            .from = "c4:apps/web-api",
            .to = "052eb7e15b8640b6",
            .kind = "uses",
        },
    };

    var s: scene.SceneIR = .{
        .view_name = "test_view",
        .mode = .clustered,
        .direction = .TB,
        .config_hash = hash.formatPrefixedHex(hash.hashBytes("cfg")),
        .clusters = &clusters,
        .nodes = &nodes,
        .edges = &edges,
    };
    try s.finalize(std.testing.allocator);

    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try emitMermaid(&s, &out.writer);
    const mmd = out.written();

    try std.testing.expect(std.mem.indexOf(u8, mmd, "namespace services_billing {") != null);
    try std.testing.expect(std.mem.indexOf(u8, mmd, "class c4_apps_web_api[\"apps/web-api\"]") != null);
    try std.testing.expect(std.mem.indexOf(u8, mmd, "class n_052eb7e15b8640b6[\"BillingService\"]") != null);
    try std.testing.expect(std.mem.indexOf(u8, mmd, "+ fn charge(&self, invoice: &Invoice) : Result~Receipt, Error~") != null);
    try std.testing.expect(std.mem.indexOf(u8, mmd, "+ fn addContainer(...)") != null);
    try std.testing.expect(std.mem.indexOf(u8, mmd, "+ fn build(cfg: [ k: 'v' ]) : Promise~void~") != null);
    try std.testing.expect(std.mem.indexOf(u8, mmd, "c4_apps_web_api --> n_052eb7e15b8640b6 : uses") != null);
}

test "emitD2 emits UML shape: class stereotypes, clean member rows, and arrowheads" {
    const hash = @import("../sys/hash.zig");

    const comps = [_]scene.Compartment{
        .{ .kind = .fields, .items = &.{"+ tag: \"v1\""} },
        .{ .kind = .methods, .items = &.{
            "+ run()",
            "+ fn charge(&self, x: u32) -> Result<Ok, Err>",
            "+ func (r *Repo) Get(id string) (Item, error)",
        } },
    };
    var nodes = [_]scene.Node{
        .{
            .id = "c4:apps/web-api",
            .cluster_id = null,
            .title = "Web \"API\"",
            .stereotypes = &.{"struct"},
            .source_ref = .{ .path = "apps/web-api/main.ts", .line = 1 },
            .compartments = &comps,
        },
        .{
            .id = "ent:iface",
            .cluster_id = null,
            .title = "Runner",
            .stereotypes = &.{"interface"},
            .source_ref = .{ .path = "apps/web-api/runner.ts", .line = 1 },
            .compartments = &.{},
        },
    };
    var edges = [_]scene.Edge{
        .{ .id = "e1", .from = "c4:apps/web-api", .to = "ent:iface", .kind = "implements", .label = "Runner" },
        .{ .id = "e2", .from = "c4:apps/web-api", .to = "ent:iface", .kind = "composes", .label = "runner" },
    };

    var s: scene.SceneIR = .{
        .view_name = "d2_test",
        .mode = .flat,
        .direction = .LR,
        .config_hash = hash.formatPrefixedHex(hash.hashBytes("cfg")),
        .clusters = &.{},
        .nodes = &nodes,
        .edges = &edges,
    };
    try s.finalize(std.testing.allocator);

    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try emitD2(&s, &out.writer);
    const d2 = out.written();

    try std.testing.expect(std.mem.indexOf(u8, d2, "c4_apps_web_api: \"Web \\\"API\\\"\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, d2, "\"<<struct>>\": \"\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, d2, "\"+ tag\": \"\\\"v1\\\"\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, d2, "\"+ run()\": \"\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, d2, "\"+ fn charge(&self, x: u32)\": \"Result<Ok, Err>\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, d2, "\"+ func (r *Repo) Get(id string)\": \"(Item, error)\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, d2, "c4_apps_web_api -> ent_iface: \"Runner\" { style.stroke-dash: 4; target-arrowhead.shape: triangle; target-arrowhead.style.filled: false }") != null);
    try std.testing.expect(std.mem.indexOf(u8, d2, "c4_apps_web_api <-> ent_iface: \"runner\" { source-arrowhead.shape: diamond; source-arrowhead.style.filled: true }") != null);
}

test "emitDot escapes shape=record metacharacters and emitMermaid escapes label specials" {
    const hash = @import("../sys/hash.zig");

    var nodes = [_]scene.Node{
        .{
            .id = "ent:1",
            .cluster_id = null,
            .title = "Map<K, V> {a|b} `c` #1",
            .stereotypes = &.{"type<T>"},
            .source_ref = .{ .path = "src/map.rs", .line = 1 },
            .compartments = &.{
                .{ .kind = .methods, .items = &.{"+ fn bar)"} },
            },
        },
    };
    var s: scene.SceneIR = .{
        .view_name = "escape_test",
        .mode = .flat,
        .direction = .TB,
        .config_hash = hash.formatPrefixedHex(hash.hashBytes("cfg")),
        .clusters = &.{},
        .nodes = &nodes,
        .edges = &.{},
    };
    try s.finalize(std.testing.allocator);

    var dot_out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer dot_out.deinit();
    try emitDot(&s, &dot_out.writer);
    try std.testing.expect(std.mem.indexOf(u8, dot_out.written(), "label=\"Map\\<K, V\\> \\{a\\|b\\} `c` #1\"") != null);

    var mmd_out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer mmd_out.deinit();
    try emitMermaid(&s, &mmd_out.writer);
    try std.testing.expect(std.mem.indexOf(u8, mmd_out.written(), "class ent_1[\"Map~K, V~ {a|b} 'c' _1\"]") != null);
    try std.testing.expect(std.mem.indexOf(u8, mmd_out.written(), "<<type~T~>>") != null);
    // Unmatched ')' must not trigger '...)' suffix
    try std.testing.expect(std.mem.indexOf(u8, mmd_out.written(), "+ fn bar)\n") != null);
}
