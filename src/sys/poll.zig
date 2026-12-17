const std = @import("std");
const builtin = @import("builtin");

/// Event-readiness multiplexing configuration for concurrent LSP requests.
pub const MultiplexerConfig = struct {
    max_inflight: u32 = 32,
    poll_interval_ms: u32 = 10,
};

/// Waits up to `timeout_ms` milliseconds for `fd` (pipe/socket/file) to become readable
/// or reach EOF/HUP. Returns `true` if a read will not block indefinitely, or `false`
/// if `timeout_ms` elapsed with no data available.
pub fn waitReadable(fd: std.posix.fd_t, timeout_ms: u32) bool {
    if (builtin.os.tag == .windows) {
        return waitReadableWindows(fd, timeout_ms);
    }
    var fds = [_]std.posix.pollfd{.{
        .fd = fd,
        .events = std.posix.POLL.IN,
        .revents = 0,
    }};
    const clamped: i32 = @intCast(@min(timeout_ms, @as(u32, std.math.maxInt(i32))));
    const ready = std.posix.poll(&fds, clamped) catch return false;
    return ready > 0;
}

const win_api = if (builtin.os.tag == .windows) struct {
    const w = std.os.windows;
    const FILE_TYPE_DISK: w.DWORD = 0x0001;
    const FILE_TYPE_PIPE: w.DWORD = 0x0003;
    const WAIT_OBJECT_0: w.DWORD = 0x00000000;
    const ERROR_BROKEN_PIPE: w.DWORD = 109;
    const ERROR_PIPE_NOT_CONNECTED: w.DWORD = 233;

    extern "kernel32" fn GetFileType(hFile: w.HANDLE) callconv(.winapi) w.DWORD;
    extern "kernel32" fn GetLastError() callconv(.winapi) w.DWORD;
    extern "kernel32" fn WaitForSingleObject(hHandle: w.HANDLE, dwMilliseconds: w.DWORD) callconv(.winapi) w.DWORD;
    extern "kernel32" fn PeekNamedPipe(
        hNamedPipe: w.HANDLE,
        lpBuffer: ?*anyopaque,
        nBufferSize: w.DWORD,
        lpBytesRead: ?*w.DWORD,
        lpTotalBytesAvail: ?*w.DWORD,
        lpBytesLeftThisMessage: ?*w.DWORD,
    ) callconv(.winapi) w.BOOL;
    extern "kernel32" fn Sleep(dwMilliseconds: w.DWORD) callconv(.winapi) void;
} else struct {};

fn waitReadableWindows(handle: std.posix.fd_t, timeout_ms: u32) bool {
    if (builtin.os.tag != .windows) unreachable;
    const w = std.os.windows;
    const file_type = win_api.GetFileType(handle);

    if (file_type == win_api.FILE_TYPE_DISK) {
        // Disk files are always immediately readable without blocking.
        return true;
    }
    if (file_type != win_api.FILE_TYPE_PIPE) {
        // Console or other waitable handles: use WaitForSingleObject with timeout.
        return win_api.WaitForSingleObject(handle, timeout_ms) == win_api.WAIT_OBJECT_0;
    }

    var waited_ms: u32 = 0;
    const step_ms: u32 = 10;
    while (true) {
        var avail: w.DWORD = 0;
        const ok = win_api.PeekNamedPipe(handle, null, 0, null, &avail, null);
        if (ok != 0) {
            if (avail > 0) return true;
        } else {
            const err = win_api.GetLastError();
            if (err == win_api.ERROR_BROKEN_PIPE or err == win_api.ERROR_PIPE_NOT_CONNECTED) {
                // Pipe EOF: subsequent read will return 0 immediately without blocking.
                return true;
            }
            return false;
        }
        if (waited_ms >= timeout_ms) return false;
        const sleep_for = @min(step_ms, timeout_ms - waited_ms);
        win_api.Sleep(sleep_for);
        waited_ms += sleep_for;
    }
}

test "MultiplexerConfig defaults to 32 inflight requests" {
    const cfg: MultiplexerConfig = .{};
    try std.testing.expectEqual(@as(u32, 32), cfg.max_inflight);
}
