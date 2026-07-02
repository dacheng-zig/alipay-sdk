//! Client：持有 *talon.TlsClient + Signer + Config + io，编排一次 S2S 调用的完整数据流：
//! 合并系统参数 → biz_content 序列化 → 待签串 → 签名 → form body → POST → envelope 提取
//! → 验签 → 解码 → 业务码检查。必须在调用方 zio 协程内调用（talon 在 socket I/O 处挂起）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const talon = @import("talon");

const config = @import("config.zig");
const errors = @import("errors.zig");
const json = @import("json.zig");
const signer_mod = @import("crypto/signer.zig");
const cert = @import("crypto/cert.zig");
const canonical = @import("wire/canonical.zig");
const form = @import("wire/form.zig");
const envelope = @import("wire/envelope.zig");
const timestamp = @import("wire/timestamp.zig");

const Pair = canonical.Pair;
const Error = errors.Error;
pub const ErrorDetail = errors.ErrorDetail;

/// 响应体读取上限（解码后）。
const max_response = 8 * 1024 * 1024;

pub const NotifyVersion = enum { v1, v2 };

/// 单次调用的可选参数。为 null 的字段回退到 Config 里的同名默认值。
pub const CallOptions = struct {
    /// 异步通知回调地址，覆盖 Config.notify_url。
    notify_url: ?[]const u8 = null,
    /// 同步跳转返回地址，覆盖 Config.return_url。
    return_url: ?[]const u8 = null,
    /// 第三方代调用授权令牌，覆盖 Config.app_auth_token。
    app_auth_token: ?[]const u8 = null,
    /// 是否验证同步响应签名。默认开启；仅在沙箱/调试且未配置支付宝公钥时可关，生产勿关。
    verify_response: bool = true,
    /// 返回值的分配去处。传入自有 arena 可延长返回值生命周期；
    /// 不传则借用 Client 内部 arena，返回值在下次调用 execute 时失效。
    out_arena: ?*std.heap.ArenaAllocator = null,
};

pub const NotifyOptions = struct {
    /// v1=标准交易/资金/协议通知（默认，rsaCheckV1）；v2=仅生活号（rsaCheckV2）。
    version: NotifyVersion = .v1,
};

/// error_response / 成功节点里的公共错误头，用于填充 ErrorDetail。
const CodeHead = struct {
    code: []const u8 = "",
    msg: []const u8 = "",
    sub_code: ?[]const u8 = null,
    sub_msg: ?[]const u8 = null,
};

/// SDK 主入口。长生命周期、可跨请求复用（连接池/TLS 复用最大化）。
///
/// 所有权契约：`http` 由调用方创建并持有，须活过 Client；Client 只借用不接管。
/// 私钥在 init 时解析一次并缓存，绝不每请求重复解析 PEM。
///
/// 并发约束：会发起 HTTP 的 execute 必须在调用方的 zio 协程内调用——talon 在
/// socket I/O 处挂起。非网络方法（pageExecute/sdkExecute/verifyNotify）无此约束。
///
/// 非并发安全：execute 会重置内部 arena 并覆写 `last_error`，多协程并发调用同一
/// Client 会产生悬垂引用与竞态。并发场景请每协程各持一个 Client，或外部串行化。
///
/// 返回 GatewayError/BusinessError 时，业务码/文案见 `last_error`。
pub const Client = struct {
    gpa: Allocator,
    http: *talon.http.client.TlsClient,
    io: std.Io,
    cfg: config.Config,
    signer: signer_mod.Signer,

    // 解析并持有的 endpoint 组件（owned）。
    scheme: talon.http.client.Origin.Scheme,
    host: []u8,
    port: u16,
    target: []u8, // 形如 "/gateway.do?charset=utf-8"

    // 证书 SN（owned；预置字符串或由证书 PEM 计算所得）。
    app_cert_sn: ?[]const u8,
    root_cert_sn: ?[]const u8,
    /// 配置的支付宝公钥证书的 SN（证书模式）。用于比对响应顶层 alipay_cert_sn，
    /// 不一致说明支付宝已轮换证书（CertMismatch）。
    alipay_pub_cert_sn: ?[32]u8,

    internal_arena: std.heap.ArenaAllocator,
    /// 最近一次网关/业务错误详情。GatewayError 返回后读取；
    /// 生命周期随该次调用的结果 arena（下次调用即失效）。
    last_error: ?ErrorDetail = null,

    /// 初始化 Client：解析 endpoint、解析私钥、（若配置）计算证书 SN。
    /// `http` 须活过返回的 Client。失败返回 InvalidConfig（私钥/证书/endpoint 非法）或 OutOfMemory。
    pub fn init(gpa: Allocator, http: *talon.http.client.TlsClient, io: std.Io, cfg: config.Config) Error!Client {
        var signer = try signer_mod.Signer.init(gpa, cfg);
        errdefer signer.deinit();

        const ep = parseEndpoint(cfg.endpoint) catch return error.InvalidConfig;
        const host = try gpa.dupe(u8, ep.host);
        errdefer gpa.free(host);
        // target = path + "?charset=<charset>"
        const target = std.fmt.allocPrint(gpa, "{s}?charset={s}", .{ ep.path, cfg.charset }) catch return error.OutOfMemory;
        errdefer gpa.free(target);

        // 证书 SN：优先显式字符串，否则由证书 PEM 计算。
        var app_sn: ?[]const u8 = null;
        errdefer if (app_sn) |s| gpa.free(s);
        if (cfg.app_cert_sn) |s| {
            app_sn = try gpa.dupe(u8, s);
        } else if (cfg.app_public_cert) |pem_str| {
            const der = @import("crypto/pem.zig").decode(gpa, pem_str) catch return error.InvalidConfig;
            defer gpa.free(der);
            const sn = cert.computeSn(gpa, der) catch return error.InvalidConfig;
            app_sn = try gpa.dupe(u8, &sn);
        }

        var root_sn: ?[]const u8 = null;
        errdefer if (root_sn) |s| gpa.free(s);
        if (cfg.alipay_root_cert_sn) |s| {
            root_sn = try gpa.dupe(u8, s);
        } else if (cfg.alipay_root_cert) |pem_str| {
            root_sn = cert.computeRootSn(gpa, pem_str) catch return error.InvalidConfig;
        }

        // 证书模式：记录所配支付宝公钥证书的 SN，供响应侧 alipay_cert_sn 比对（轮换检测）。
        // signer 已解码过该证书 PEM 并持有 DER（pub_der），直接复用，避免双解码路径分叉。
        var alipay_pub_sn: ?[32]u8 = null;
        if (cfg.alipay_public_cert != null) {
            alipay_pub_sn = cert.computeSn(gpa, signer.pub_der.?) catch return error.InvalidConfig;
        }

        return .{
            .gpa = gpa,
            .http = http,
            .io = io,
            .cfg = cfg,
            .signer = signer,
            .scheme = ep.scheme,
            .host = host,
            .port = ep.port,
            .target = target,
            .app_cert_sn = app_sn,
            .root_cert_sn = root_sn,
            .alipay_pub_cert_sn = alipay_pub_sn,
            .internal_arena = .init(gpa),
        };
    }

    /// 释放 Client 持有的资源（私钥、endpoint、SN、内部 arena）。不触及注入的 `http`。
    pub fn deinit(self: *Client) void {
        self.signer.deinit();
        self.gpa.free(self.host);
        self.gpa.free(self.target);
        if (self.app_cert_sn) |s| self.gpa.free(s);
        if (self.root_cert_sn) |s| self.gpa.free(s);
        self.internal_arena.deinit();
        self.* = undefined;
    }

    /// 发起 S2S（server-to-server）调用，返回强类型响应 `A.Resp`。
    /// `A` 由 `Api(method, Biz, Resp)` 生成（预置接口见 `models`）。
    ///
    /// DX 提示：优先用等价的 `A.call(&client, biz, opts)`——其返回类型是具体的
    /// `Resp`，IDE 可对结果跳转/字段补全；本函数返回 `A.Resp` 经 comptime 类型
    /// 参数，IDE 通常无法回推类型。
    ///
    /// 数据流：合并系统参数 → biz 序列化 → 待签串 → 签名 → POST → 提取响应节点 → 验签 → 解码 → 业务码检查。
    /// 必须在 zio 协程内调用。返回值默认借用内部 arena（下次调用失效），传 `opts.out_arena` 可延长。
    ///
    /// 错误：GatewayError=业务码非 "10000"（详情见 `last_error`）；VerifyFailed=响应验签失败；
    /// CertMismatch=证书模式下支付宝公钥证书已轮换；Transport/Timeout/Tls=网络层；
    /// EnvelopeNotFound/JsonParse=响应格式异常。
    pub fn execute(self: *Client, comptime A: type, biz: A.Biz, opts: CallOptions) Error!A.Resp {
        var req_arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer req_arena.deinit();
        const ra = req_arena.allocator();

        const biz_json = try json.serializeBiz(ra, biz);
        const body = try self.buildFormBody(ra, A.api_method, biz_json, opts);
        const raw = try self.post(ra, body);

        var name_buf: [160]u8 = undefined;
        const env = envelope.parse(raw, A.api_method, &name_buf) catch |e| return mapEnvelope(e);

        const result_alloc = self.resultAllocator(opts);
        if (env.is_error) return self.gatewayError(result_alloc, env.node);
        if (opts.verify_response) try self.verifyNode(env);

        const resp = json.parseLeaky(A.Resp, result_alloc, env.node) catch return error.JsonParse;
        try self.checkBusinessCode(A.Resp, resp);
        return resp;
    }

    /// 页面跳转类接口（如 alipay.trade.page.pay）：返回自动提交到网关的 HTML 表单串。
    /// 由调用方将该 HTML 下发浏览器完成跳转。不发起 HTTP；返回值分配于 `out_gpa`，调用方负责释放。
    /// 等价方法：`A.page(&client, out_gpa, biz, opts)`。
    pub fn pageExecute(self: *Client, out_gpa: Allocator, comptime A: type, biz: A.Biz, opts: CallOptions) Error![]u8 {
        var req_arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer req_arena.deinit();
        const ra = req_arena.allocator();

        const biz_json = try json.serializeBiz(ra, biz);
        const pairs = try self.assembleSigned(ra, A.api_method, biz_json, opts);
        return self.renderHtmlForm(out_gpa, pairs);
    }

    /// App 端调用：返回 orderString（URL 编码的已签名参数串），交由客户端 App SDK 唤起支付。
    /// 不发起 HTTP；返回值分配于 `out_gpa`，调用方负责释放。
    /// 等价方法：`A.sdk(&client, out_gpa, biz, opts)`。
    pub fn sdkExecute(self: *Client, out_gpa: Allocator, comptime A: type, biz: A.Biz, opts: CallOptions) Error![]u8 {
        var req_arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer req_arena.deinit();
        const ra = req_arena.allocator();

        const biz_json = try json.serializeBiz(ra, biz);
        const pairs = try self.assembleSigned(ra, A.api_method, biz_json, opts);
        return form.build(out_gpa, pairs);
    }

    /// 异步通知验签。`pairs` 为**已 URL-decode** 的表单键值对（`.{key, value}`）。
    /// 验签通过返回 void；失败返回 VerifyFailed。不发起 HTTP。
    ///
    /// 调用方契约：SDK 只负责验签，HTTP 层解析与回执由调用方处理——
    /// 验签 + 业务校验通过后须向支付宝回纯文本 `success`，否则会被重试约 24h。
    pub fn verifyNotify(self: *Client, pairs: []const [2][]const u8, opts: NotifyOptions) Error!void {
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();
        const a = arena.allocator();

        var kept: std.ArrayList(Pair) = .empty;
        var sign: ?[]const u8 = null;
        for (pairs) |kv| {
            if (std.mem.eql(u8, kv[0], "sign")) {
                sign = kv[1];
                continue;
            }
            // v1 额外去除 sign_type；v2 保留。
            if (opts.version == .v1 and std.mem.eql(u8, kv[0], "sign_type")) continue;
            try kept.append(a, .{ .key = kv[0], .value = kv[1] });
        }
        // 通知验签串与官方 rsaCheckV1/V2 一致：保留空值参数（区别于请求签名的去空语义）。
        const content = try canonical.buildKeepEmpty(a, kept.items);
        const sig = sign orelse return error.VerifyFailed;
        return self.signer.verify(content, sig);
    }

    // ---- 内部 ----

    fn resultAllocator(self: *Client, opts: CallOptions) Allocator {
        if (opts.out_arena) |ar| return ar.allocator();
        _ = self.internal_arena.reset(.retain_capacity);
        return self.internal_arena.allocator();
    }

    /// 组装系统参数 + 签名，返回含 sign 的完整 pair 列表（分配于 arena）。
    fn assembleSigned(self: *Client, arena: Allocator, method: []const u8, biz_json: []const u8, opts: CallOptions) Error![]Pair {
        var ts_buf: [timestamp.len]u8 = undefined;
        const ts = try arena.dupe(u8, timestamp.bufWrite(&ts_buf, timestamp.now(self.io)));

        var pairs: std.ArrayList(Pair) = .empty;
        try pairs.append(arena, .{ .key = "app_id", .value = self.cfg.app_id });
        try pairs.append(arena, .{ .key = "method", .value = method });
        try pairs.append(arena, .{ .key = "format", .value = self.cfg.format });
        try pairs.append(arena, .{ .key = "charset", .value = self.cfg.charset });
        try pairs.append(arena, .{ .key = "sign_type", .value = self.cfg.sign_type.wireName() });
        try pairs.append(arena, .{ .key = "timestamp", .value = ts });
        try pairs.append(arena, .{ .key = "version", .value = self.cfg.version });
        try pairs.append(arena, .{ .key = "biz_content", .value = biz_json });

        const notify = opts.notify_url orelse self.cfg.notify_url;
        if (notify) |v| try pairs.append(arena, .{ .key = "notify_url", .value = v });
        const ret = opts.return_url orelse self.cfg.return_url;
        if (ret) |v| try pairs.append(arena, .{ .key = "return_url", .value = v });
        const token = opts.app_auth_token orelse self.cfg.app_auth_token;
        if (token) |v| try pairs.append(arena, .{ .key = "app_auth_token", .value = v });
        if (self.app_cert_sn) |v| try pairs.append(arena, .{ .key = "app_cert_sn", .value = v });
        if (self.root_cert_sn) |v| try pairs.append(arena, .{ .key = "alipay_root_cert_sn", .value = v });

        const content = try canonical.build(arena, pairs.items);
        const sig = try self.signer.sign(arena, content);
        try pairs.append(arena, .{ .key = "sign", .value = sig });
        return pairs.toOwnedSlice(arena);
    }

    fn buildFormBody(self: *Client, arena: Allocator, method: []const u8, biz_json: []const u8, opts: CallOptions) Error![]u8 {
        const pairs = try self.assembleSigned(arena, method, biz_json, opts);
        return form.build(arena, pairs);
    }

    fn post(self: *Client, arena: Allocator, body: []const u8) Error![]u8 {
        var resp = self.http.request(.{
            .method = .POST,
            .origin = .{ .scheme = self.scheme, .host = self.host, .port = self.port },
            .target = self.target,
            .extra_headers = &.{
                .{ .name = "Content-Type", .value = "application/x-www-form-urlencoded;charset=utf-8" },
            },
            .body = .{ .bytes = body },
        }) catch |e| return mapTransport(e);
        defer resp.deinit();
        return resp.readAllAlloc(arena, max_response) catch |e| return mapTransport(e);
    }

    fn verifyNode(self: *Client, env: envelope.Envelope) Error!void {
        // 先验签。alipay_cert_sn 是未签名数据，绝不能在验签前据其拒绝响应——
        // 本地 SN 渲染与网关的任何分歧都会误伤全部有效请求。仅在验签失败时
        // 用它把 VerifyFailed 细化为 CertMismatch（支付宝已轮换证书，须更新配置）。
        const sig = env.sign orelse return error.VerifyFailed;
        self.signer.verify(env.node, sig) catch {
            if (self.alipay_pub_cert_sn) |expected| if (env.cert_sn) |got|
                if (!std.mem.eql(u8, got, &expected)) return error.CertMismatch;
            return error.VerifyFailed;
        };
    }

    fn gatewayError(self: *Client, alloc: Allocator, node: []const u8) Error {
        const head = json.parseLeaky(CodeHead, alloc, node) catch {
            self.last_error = .{ .code = "unknown", .msg = "malformed error_response" };
            return error.GatewayError;
        };
        self.last_error = .{ .code = head.code, .msg = head.msg, .sub_code = head.sub_code, .sub_msg = head.sub_msg };
        return error.GatewayError;
    }

    fn checkBusinessCode(self: *Client, comptime T: type, resp: T) Error!void {
        if (!@hasField(T, "code")) return; // 无 code 字段的响应视为成功
        if (std.mem.eql(u8, resp.code, "10000")) return;
        // detail 借用 resp 字段（生命周期随结果 arena）。
        self.last_error = .{
            .code = resp.code,
            .msg = if (@hasField(T, "msg")) resp.msg else "",
            .sub_code = if (@hasField(T, "sub_code")) resp.sub_code else null,
            .sub_msg = if (@hasField(T, "sub_msg")) resp.sub_msg else null,
        };
        return error.GatewayError;
    }

    fn renderHtmlForm(self: *Client, out_gpa: Allocator, pairs: []const Pair) Error![]u8 {
        var out: std.Io.Writer.Allocating = .init(out_gpa);
        errdefer out.deinit();
        const w = &out.writer;
        const action = std.fmt.allocPrint(self.gpa, "{s}://{s}{s}", .{ @tagName(self.scheme), self.host, self.target }) catch return error.OutOfMemory;
        defer self.gpa.free(action);

        writeAll(w, "<form id=\"alipay_submit\" name=\"alipay_submit\" action=\"") catch return error.OutOfMemory;
        htmlEscape(w, action) catch return error.OutOfMemory;
        writeAll(w, "\" method=\"post\">") catch return error.OutOfMemory;
        for (pairs) |p| {
            if (p.key.len == 0 or p.value.len == 0) continue;
            writeAll(w, "<input type=\"hidden\" name=\"") catch return error.OutOfMemory;
            htmlEscape(w, p.key) catch return error.OutOfMemory;
            writeAll(w, "\" value=\"") catch return error.OutOfMemory;
            htmlEscape(w, p.value) catch return error.OutOfMemory;
            writeAll(w, "\"/>") catch return error.OutOfMemory;
        }
        writeAll(w, "</form><script>document.forms['alipay_submit'].submit();</script>") catch return error.OutOfMemory;
        return out.toOwnedSlice() catch return error.OutOfMemory;
    }
};

fn writeAll(w: *std.Io.Writer, s: []const u8) std.Io.Writer.Error!void {
    try w.writeAll(s);
}

fn htmlEscape(w: *std.Io.Writer, s: []const u8) std.Io.Writer.Error!void {
    for (s) |c| switch (c) {
        '&' => try w.writeAll("&amp;"),
        '<' => try w.writeAll("&lt;"),
        '>' => try w.writeAll("&gt;"),
        '"' => try w.writeAll("&quot;"),
        '\'' => try w.writeAll("&#39;"),
        else => try w.writeByte(c),
    };
}

const Endpoint = struct {
    scheme: talon.http.client.Origin.Scheme,
    host: []const u8,
    port: u16,
    path: []const u8,
};

fn parseEndpoint(endpoint: []const u8) !Endpoint {
    const https = std.mem.startsWith(u8, endpoint, "https://");
    const scheme_len: usize = if (https) "https://".len else if (std.mem.startsWith(u8, endpoint, "http://")) "http://".len else return error.InvalidUrl;
    const rest = endpoint[scheme_len..];
    const slash = std.mem.indexOfScalar(u8, rest, '/') orelse rest.len;
    const authority = rest[0..slash];
    const path = if (slash < rest.len) rest[slash..] else "/";

    var host = authority;
    var port: u16 = if (https) 443 else 80;
    if (std.mem.indexOfScalar(u8, authority, ':')) |colon| {
        host = authority[0..colon];
        port = std.fmt.parseInt(u16, authority[colon + 1 ..], 10) catch return error.InvalidUrl;
    }
    if (host.len == 0) return error.InvalidUrl;
    return .{
        .scheme = if (https) .https else .http,
        .host = host,
        .port = port,
        .path = path,
    };
}

/// talon 具名 error set → SDK Error（用 @errorName 分类，避免硬编码不保证存在的错误名）。
fn mapTransport(e: anyerror) Error {
    if (e == error.OutOfMemory) return error.OutOfMemory;
    const name = @errorName(e);
    if (std.mem.indexOf(u8, name, "Timeout") != null) return error.Timeout;
    if (std.mem.indexOf(u8, name, "Tls") != null) return error.Tls;
    return error.Transport;
}

fn mapEnvelope(e: envelope.Error) Error {
    return switch (e) {
        error.EnvelopeNotFound => error.EnvelopeNotFound,
        error.BadResponse, error.MethodTooLong => error.BadResponse,
    };
}

test "parseEndpoint: https default port and target path" {
    const ep = try parseEndpoint("https://openapi.alipay.com/gateway.do");
    try std.testing.expectEqual(talon.http.client.Origin.Scheme.https, ep.scheme);
    try std.testing.expectEqualStrings("openapi.alipay.com", ep.host);
    try std.testing.expectEqual(@as(u16, 443), ep.port);
    try std.testing.expectEqualStrings("/gateway.do", ep.path);
}

test "parseEndpoint: explicit port" {
    const ep = try parseEndpoint("http://127.0.0.1:8080/gw");
    try std.testing.expectEqual(talon.http.client.Origin.Scheme.http, ep.scheme);
    try std.testing.expectEqualStrings("127.0.0.1", ep.host);
    try std.testing.expectEqual(@as(u16, 8080), ep.port);
    try std.testing.expectEqualStrings("/gw", ep.path);
}
