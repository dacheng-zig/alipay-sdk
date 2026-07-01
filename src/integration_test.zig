//! 集成测试：离线端到端协议管线（不含 socket）。
//! 请求方向：系统参数 → 待签串 → 签名 → 验签 roundtrip。
//! 响应方向：构造已签名 envelope → 提取原始节点 → 验签 → 强类型解析 → 业务码判定。
//! 用同一测试密钥对（app_priv/app_pub）模拟签名与验签，验证各层拼装正确。
const std = @import("std");
const canonical = @import("wire/canonical.zig");
const form = @import("wire/form.zig");
const envelope = @import("wire/envelope.zig");
const Signer = @import("crypto/signer.zig").Signer;
const json = @import("json.zig");
const models = @import("models/root.zig");

const priv_pem = @embedFile("crypto/testdata/app_priv_pkcs8.pem");
const pub_pem = @embedFile("crypto/testdata/app_pub.pem");

fn testSigner(gpa: std.mem.Allocator) !Signer {
    return Signer.init(gpa, .{
        .app_id = "2021000000000000",
        .app_private_key = priv_pem,
        .alipay_public_key = pub_pem,
    });
}

test "request pipeline: assemble -> canonical -> sign -> verify roundtrip" {
    const gpa = std.testing.allocator;
    var signer = try testSigner(gpa);
    defer signer.deinit();

    const biz = try json.serializeBiz(gpa, models.trade.QueryBiz{ .out_trade_no = "T-0001" });
    defer gpa.free(biz);

    const pairs = [_]canonical.Pair{
        .{ .key = "app_id", .value = "2021000000000000" },
        .{ .key = "method", .value = "alipay.trade.query" },
        .{ .key = "format", .value = "JSON" },
        .{ .key = "charset", .value = "utf-8" },
        .{ .key = "sign_type", .value = "RSA2" },
        .{ .key = "timestamp", .value = "2026-07-01 12:34:56" },
        .{ .key = "version", .value = "1.0" },
        .{ .key = "biz_content", .value = biz },
    };
    const content = try canonical.build(gpa, &pairs);
    defer gpa.free(content);

    const sig = try signer.sign(gpa, content);
    defer gpa.free(sig);
    // 请求签名可被对应公钥验证（协议自洽）。
    try signer.verify(content, sig);

    // form body 应对 biz_content 做 URL 编码且包含 sign。
    var all = try gpa.alloc(canonical.Pair, pairs.len + 1);
    defer gpa.free(all);
    @memcpy(all[0..pairs.len], &pairs);
    all[pairs.len] = .{ .key = "sign", .value = sig };
    const body = try form.build(gpa, all);
    defer gpa.free(body);
    try std.testing.expect(std.mem.indexOf(u8, body, "biz_content=%7B") != null);
    try std.testing.expect(std.mem.indexOf(u8, body, "&sign=") != null);
}

test "response pipeline: signed envelope -> verify -> typed parse -> success code" {
    const gpa = std.testing.allocator;
    var signer = try testSigner(gpa);
    defer signer.deinit();

    // 支付宝对 {method}_response 节点原始字节签名。
    const node = "{\"code\":\"10000\",\"msg\":\"Success\",\"trade_no\":\"2026070122001400000000000001\",\"out_trade_no\":\"T-0001\",\"trade_status\":\"TRADE_SUCCESS\",\"total_amount\":\"0.10\"}";
    const node_sig = try signer.sign(gpa, node);
    defer gpa.free(node_sig);

    const raw = try std.fmt.allocPrint(gpa, "{{\"alipay_trade_query_response\":{s},\"sign\":\"{s}\"}}", .{ node, node_sig });
    defer gpa.free(raw);

    var name_buf: [160]u8 = undefined;
    const env = try envelope.parse(raw, "alipay.trade.query", &name_buf);
    try std.testing.expect(!env.is_error);

    // 用原始子串验签（禁止重新序列化）。
    try signer.verify(env.node, env.sign.?);

    const parsed = try json.parse(models.trade.QueryResp, gpa, env.node);
    defer parsed.deinit();
    try std.testing.expectEqualStrings("10000", parsed.value.code);
    try std.testing.expectEqualStrings("TRADE_SUCCESS", parsed.value.trade_status.?);
    try std.testing.expectEqualStrings("0.10", parsed.value.total_amount.?);
}

test "response pipeline: tampered node fails verification" {
    const gpa = std.testing.allocator;
    var signer = try testSigner(gpa);
    defer signer.deinit();

    const node = "{\"code\":\"10000\",\"msg\":\"Success\",\"total_amount\":\"0.10\"}";
    const node_sig = try signer.sign(gpa, node);
    defer gpa.free(node_sig);

    // 篡改金额后，原签名对新节点必然验签失败。
    const tampered = "{\"code\":\"10000\",\"msg\":\"Success\",\"total_amount\":\"9999.00\"}";
    const raw = try std.fmt.allocPrint(gpa, "{{\"alipay_trade_query_response\":{s},\"sign\":\"{s}\"}}", .{ tampered, node_sig });
    defer gpa.free(raw);

    var name_buf: [160]u8 = undefined;
    const env = try envelope.parse(raw, "alipay.trade.query", &name_buf);
    try std.testing.expectError(error.VerifyFailed, signer.verify(env.node, env.sign.?));
}

test "response pipeline: error_response extraction" {
    const gpa = std.testing.allocator;
    const raw =
        \\{"error_response":{"code":"40004","msg":"Business Failed","sub_code":"ACQ.TRADE_NOT_EXIST","sub_msg":"交易不存在"},"sign":"x"}
    ;
    var name_buf: [160]u8 = undefined;
    const env = try envelope.parse(raw, "alipay.trade.query", &name_buf);
    try std.testing.expect(env.is_error);

    const Head = struct { code: []const u8, msg: []const u8, sub_code: ?[]const u8 = null, sub_msg: ?[]const u8 = null };
    const p = try json.parse(Head, gpa, env.node);
    defer p.deinit();
    try std.testing.expectEqualStrings("40004", p.value.code);
    try std.testing.expectEqualStrings("ACQ.TRADE_NOT_EXIST", p.value.sub_code.?);
}

test "notify V1 vs V2 canonical differ on sign_type" {
    const gpa = std.testing.allocator;
    // 已 URL-decode 的通知键值（去 sign 后）。
    const pairs = [_]canonical.Pair{
        .{ .key = "out_trade_no", .value = "T-0001" },
        .{ .key = "trade_status", .value = "TRADE_SUCCESS" },
        .{ .key = "sign_type", .value = "RSA2" },
    };
    // V2 保留 sign_type。
    const v2 = try canonical.build(gpa, &pairs);
    defer gpa.free(v2);
    try std.testing.expect(std.mem.indexOf(u8, v2, "sign_type=RSA2") != null);

    // V1 去除 sign_type（调用方过滤后再 build）。
    var v1_pairs: std.ArrayList(canonical.Pair) = .empty;
    defer v1_pairs.deinit(gpa);
    for (pairs) |p| {
        if (std.mem.eql(u8, p.key, "sign_type")) continue;
        try v1_pairs.append(gpa, p);
    }
    const v1 = try canonical.build(gpa, v1_pairs.items);
    defer gpa.free(v1);
    try std.testing.expect(std.mem.indexOf(u8, v1, "sign_type") == null);
}
