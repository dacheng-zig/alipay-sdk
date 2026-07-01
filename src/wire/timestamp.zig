//! 东八区时间戳 `yyyy-MM-dd HH:mm:ss`（无 DST，固定 +8 偏移）。
//! 用同仓库 datetime 的固定偏移 OffsetDateTime + 模式格式化，规避机器本地时区隐患。
const std = @import("std");
const dt = @import("datetime");

/// 支付宝时间戳固定长度：`2026-07-01 12:34:56`。
pub const len = 19;

const cst = dt.Offset{ .seconds = 8 * 3600 };

/// 将 inst 以东八区墙钟写入 w，格式 `yyyy-MM-dd HH:mm:ss`。
pub fn write(w: *std.Io.Writer, inst: dt.Instant) std.Io.Writer.Error!void {
    const odt = dt.OffsetDateTime.fromInstant(inst, cst);
    try dt.format(odt, "{YYYY}-{MM}-{DD} {HH}:{mm}:{ss}", w);
}

/// 写入固定缓冲（buf.len 须 >= len），返回时间戳切片。
pub fn bufWrite(buf: []u8, inst: dt.Instant) []const u8 {
    var w = std.Io.Writer.fixed(buf);
    write(&w, inst) catch unreachable; // 19 字节固定，缓冲足够时不会失败
    return w.buffered();
}

/// 当前时刻（需注入 io）。
pub fn now(io: std.Io) dt.Instant {
    const clock: dt.Clock = .system;
    return clock.now(io);
}

test "timestamp: fixed epoch -> +8 wall clock string" {
    // 1782880496 = 2026-07-01 04:34:56 UTC = 2026-07-01 12:34:56 +08:00
    const inst = dt.Instant.fromUnixSecs(1782880496);
    var buf: [len]u8 = undefined;
    try std.testing.expectEqualStrings("2026-07-01 12:34:56", bufWrite(&buf, inst));
}
