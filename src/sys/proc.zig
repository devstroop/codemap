const std = @import("std");

/// Process spawning abstraction for Tier 2 LSP servers (implemented in Phase 1B).
pub const LspServerSpec = struct {
    language_id: []const u8,
    workspace_root: []const u8,
    argv: []const []const u8,
    timeout_ms: u32 = 5000,
};

test "LspServerSpec defaults to 5000ms circuit breaker" {
    const spec: LspServerSpec = .{
        .language_id = "rust",
        .workspace_root = ".",
        .argv = &.{"rust-analyzer"},
    };
    try std.testing.expectEqual(@as(u32, 5000), spec.timeout_ms);
}
