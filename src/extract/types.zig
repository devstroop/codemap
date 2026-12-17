const ir = @import("../ir/root.zig");

pub const UnresolvedRef = struct {
    req_id: u32,
    file_node: ir.NodeId,
    line: u32,
    col: u32,
    from_node: ir.NodeId,
    kind: ir.EdgeKind,
    raw_target: []const u8,
};
