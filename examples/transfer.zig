//! 示例：单笔转账 alipay.fund.trans.uni.transfer（强类型门面 + S2S 调用）。
//!
//! 运行：需沙箱/生产凭据（不入库，走环境变量）：
//!   ALIPAY_APP_ID=... ALIPAY_APP_PRIVATE_KEY=<PKCS8 base64> ALIPAY_PUBLIC_KEY=<支付宝公钥 base64> \
//!   ALIPAY_ENDPOINT=https://openapipre.alipay.com/gateway.do \
//!   zig build run-transfer
const std = @import("std");
const zio = @import("zio");
const talon = @import("talon");
const alipay = @import("alipay");

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const app_id = init.environ_map.get("ALIPAY_APP_ID") orelse return usage();
    const app_private_key = init.environ_map.get("ALIPAY_APP_PRIVATE_KEY") orelse return usage();
    const alipay_public_key = init.environ_map.get("ALIPAY_PUBLIC_KEY") orelse return usage();
    const endpoint = init.environ_map.get("ALIPAY_ENDPOINT") orelse "https://openapi.alipay.com/gateway.do";

    // 所有权契约：Runtime / RootStore / TlsClient 由调用方创建并持有，注入 SDK。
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
        .endpoint = endpoint,
    } });
    try group.wait();
}

const Config = struct { app_id: []const u8, app_private_key: []const u8, alipay_public_key: []const u8, endpoint: []const u8 };

fn run(gpa: std.mem.Allocator, http: *talon.http.client.TlsClient, io: std.Io, config: Config) void {
    runInner(gpa, http, io, config) catch |e| std.debug.print("transfer failed: {s}\n", .{@errorName(e)});
}

fn runInner(gpa: std.mem.Allocator, http: *talon.http.client.TlsClient, io: std.Io, config: Config) !void {
    var client = try alipay.Client.init(gpa, http, io, .{
        .app_id = config.app_id,
        .app_private_key = config.app_private_key,
        .alipay_public_key = config.alipay_public_key,
        .endpoint = config.endpoint,
    });
    defer client.deinit();

    // 强类型门面方法：返回类型可被 IDE 跳转/补全。
    const resp = alipay.models.fund.UniTransfer.call(&client, .{
        .out_biz_no = "demo-20260701-0001",
        .trans_amount = "0.10",
        .order_title = "示例转账",
        .payee_info = .{ .identity = "receiver@example.com", .identity_type = "ALIPAY_LOGON_ID" },
    }, .{}) catch |e| {
        if (client.last_error) |err| std.debug.print("gateway code={s} msg={s}\n", .{ err.code, err.msg });
        return e;
    };
    std.debug.print("transfer ok: status={?s} order_id={?s} pay_fund_order_id={?s}\n", .{ resp.status, resp.order_id, resp.pay_fund_order_id });
}

fn usage() void {
    std.debug.print(
        \\缺少凭据。请设置环境变量后重试：
        \\  ALIPAY_APP_ID, ALIPAY_APP_PRIVATE_KEY, ALIPAY_PUBLIC_KEY [, ALIPAY_ENDPOINT]
        \\
    , .{});
}
