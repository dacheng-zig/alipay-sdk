//! 示例：异步通知验签（V1 标准交易通知）。
//!
//! 演示 client.verifyNotify 的用法与「验签通过后回纯文本 success」契约。
//! 为可离线自证，用同一测试密钥对：以私钥对 V1 待验串签名，再用其公钥验签。
//! 生产中签名来自支付宝，公钥应配置为支付宝公钥。
//!
//! 运行（自证需一对匹配密钥；缺省则仅打印契约说明）：
//!   ALIPAY_DEMO_PRIVATE_KEY=<PKCS8 base64> ALIPAY_DEMO_PUBLIC_KEY=<对应公钥 base64> \
//!   zig build run-verify_notify
const std = @import("std");
const zio = @import("zio");
const talon = @import("talon");
const alipay = @import("alipay");

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    printContract();

    const demo_private_key = init.environ_map.get("ALIPAY_DEMO_PRIVATE_KEY");
    const demo_public_key = init.environ_map.get("ALIPAY_DEMO_PUBLIC_KEY");
    if (demo_private_key == null or demo_public_key == null) {
        std.debug.print("\n未提供 ALIPAY_DEMO_PRIVATE_KEY / ALIPAY_DEMO_PUBLIC_KEY，跳过离线自证。\n", .{});
        return;
    }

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
    try group.spawn(run, .{ gpa, &http, rt.io(), demo_private_key.?, demo_public_key.? });
    try group.wait();
}

fn run(gpa: std.mem.Allocator, http: *talon.http.client.TlsClient, io: std.Io, demo_private_key: []const u8, demo_public_key: []const u8) void {
    runInner(gpa, http, io, demo_private_key, demo_public_key) catch |e| std.debug.print("verify_notify failed: {s}\n", .{@errorName(e)});
}

fn runInner(gpa: std.mem.Allocator, http: *talon.http.client.TlsClient, io: std.Io, demo_private_key: []const u8, demo_public_key: []const u8) !void {
    var client = try alipay.Client.init(gpa, http, io, .{
        .app_id = "demo",
        .app_private_key = demo_private_key,
        .alipay_public_key = demo_public_key,
    });
    defer client.deinit();

    // 模拟支付宝回调（已 URL-decode）的表单键值对。
    const notify = [_][2][]const u8{
        .{ "gmt_create", "2026-07-01 12:00:00" },
        .{ "charset", "utf-8" },
        .{ "trade_no", "2026070122001400000000000001" },
        .{ "out_trade_no", "demo-20260701-0001" },
        .{ "trade_status", "TRADE_SUCCESS" },
        .{ "total_amount", "0.10" },
        .{ "sign_type", "RSA2" },
    };

    // 用私钥对 V1 待验串签名（V1 去 sign+sign_type）。
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var kept: std.ArrayList(alipay.wire.canonical.Pair) = .empty;
    for (notify) |kv| {
        if (std.mem.eql(u8, kv[0], "sign_type")) continue;
        try kept.append(a, .{ .key = kv[0], .value = kv[1] });
    }
    const content = try alipay.wire.canonical.build(a, kept.items);

    var signer = try alipay.crypto.Signer.init(gpa, .{ .app_id = "demo", .app_private_key = demo_private_key });
    defer signer.deinit();
    const sign = try signer.sign(a, content);

    // 组装带 sign 的完整回调，交给 verifyNotify。
    var pairs: std.ArrayList([2][]const u8) = .empty;
    for (notify) |kv| try pairs.append(a, kv);
    try pairs.append(a, .{ "sign", sign });

    client.verifyNotify(pairs.items, .{ .version = .v1 }) catch {
        std.debug.print("verifyNotify(v1): FAILED\n", .{});
        return;
    };
    std.debug.print("verifyNotify(v1): OK  -> 业务校验通过后应回复纯文本 success\n", .{});
}

fn printContract() void {
    std.debug.print(
        \\异步通知验签契约：
        \\  - 通知为 form-urlencoded POST；框架先 URL-decode，对解码后值验签。
        \\  - V1（默认，标准交易/资金/协议）：待验串去除 sign 与 sign_type。
        \\  - V2（仅生活号）：仅去除 sign，保留 sign_type。
        \\  - 验签 + 业务校验通过后，须回复纯文本 success（否则支付宝重试约 24h）。
        \\
    , .{});
}
