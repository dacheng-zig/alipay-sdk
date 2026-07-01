//! 示例：交易查询。演示强类型门面方法 `Query.call`（结果可 IDE 跳转/补全）。
//!
//! 运行：
//!   ALIPAY_APP_ID=... ALIPAY_APP_PRIVATE_KEY=... ALIPAY_PUBLIC_KEY=... \
//!   ALIPAY_OUT_TRADE_NO=your_order_no zig build run-trade_query
const std = @import("std");
const zio = @import("zio");
const talon = @import("talon");
const alipay = @import("alipay");

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const app_id = init.environ_map.get("ALIPAY_APP_ID") orelse return usage();
    const app_private_key = init.environ_map.get("ALIPAY_APP_PRIVATE_KEY") orelse return usage();
    const alipay_public_key = init.environ_map.get("ALIPAY_PUBLIC_KEY") orelse return usage();
    const out_trade_no = init.environ_map.get("ALIPAY_OUT_TRADE_NO") orelse "test_no_0001";
    const endpoint = init.environ_map.get("ALIPAY_ENDPOINT") orelse "https://openapi.alipay.com/gateway.do";

    const rt = try zio.Runtime.init(gpa, .{});
    defer rt.deinit();
    var store: talon.http.client.RootStore = .{};
    try store.load(gpa, rt.io());
    defer store.deinit(gpa);
    var http = talon.http.client.TlsClient.init(gpa, .{
        .gpa = gpa,
        .io = rt.io(),
        .verification = .{ .system = &store },
    }, .{});
    defer http.deinit();

    var group: zio.Group = .init;
    defer group.cancel();
    try group.spawn(run, .{ gpa, &http, rt.io(), Config{
        .app_id = app_id,
        .app_private_key = app_private_key,
        .alipay_public_key = alipay_public_key,
        .out_trade_no = out_trade_no,
        .endpoint = endpoint,
    } });
    try group.wait();
}

const Config = struct {
    app_id: []const u8,
    app_private_key: []const u8,
    alipay_public_key: []const u8,
    out_trade_no: []const u8,
    endpoint: []const u8,
};

fn run(gpa: std.mem.Allocator, http: *talon.http.client.TlsClient, io: std.Io, config: Config) void {
    runInner(gpa, http, io, config) catch |e| std.debug.print("query failed: {s}\n", .{@errorName(e)});
}

fn runInner(gpa: std.mem.Allocator, http: *talon.http.client.TlsClient, io: std.Io, config: Config) !void {
    var client = try alipay.Client.init(gpa, http, io, .{
        .app_id = config.app_id,
        .app_private_key = config.app_private_key,
        .alipay_public_key = config.alipay_public_key,
        .endpoint = config.endpoint,
    });
    defer client.deinit();

    // 强类型门面方法：结果类型可被 IDE 跳转/补全（resp.trade_status 等）。
    const resp = alipay.models.trade.Query.call(&client, .{ .out_trade_no = config.out_trade_no }, .{}) catch |e| {
        if (client.last_error) |err| std.debug.print("gateway code={s} msg={s}\n", .{ err.code, err.msg });
        return e;
    };
    std.debug.print("trade_no={?s} status={?s} amount={?s}\n", .{ resp.trade_no, resp.trade_status, resp.total_amount });
}

fn usage() void {
    std.debug.print(
        \\缺少凭据。请设置环境变量后重试：
        \\  ALIPAY_APP_ID, ALIPAY_APP_PRIVATE_KEY, ALIPAY_PUBLIC_KEY [, ALIPAY_OUT_TRADE_NO, ALIPAY_ENDPOINT]
        \\
    , .{});
}
