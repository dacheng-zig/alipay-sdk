# alipay-sdk (Zig)

支付宝开放平台 SDK for Zig 0.16.0。纯 Zig RSA2 签名/验签（零 C 依赖），基于 [talon](../talon) HTTP 客户端 + [zio](../zio) 协程驱动，时间戳用 [datetime](../datetime)。

- **高性能**：复用连接池与 TLS 会话（`TlsClient` 由调用方持有）；私钥只在初始化时解析一次；每次请求用一块独立内存池（arena），用完整体回收；RSA 签名走常量时间幂运算（防时序侧信道），并借助中国剩余定理（CRT）加速，比直接计算约快 3.2×。
- **DX 好**：接口用 comptime 强类型门面（`Api(...)` → `A.call`，返回类型具体、IDE 可跳转和补全），编译期就保证类型安全；SDK 未收录的接口照同一套 `Api` 自行定义即可，也可直接用底层通用的 `execute`。
- **安全**：默认开启同步响应验签；区分异步通知 V1/V2；证书模式 SN 自动计算，响应侧 `alipay_cert_sn` 比对可检出支付宝证书轮换（`CertMismatch`）；CRT 签名带公钥回验（Bellcore/Lenstra 故障攻击防护），异常时回退直接 modexp。

## 快速上手

```zig
const std = @import("std");
const zio = @import("zio");
const talon = @import("talon");
const alipay = @import("alipay");

fn run(gpa: std.mem.Allocator, http: *talon.http.client.TlsClient, io: std.Io) !void {
    var client = try alipay.Client.init(gpa, http, io, .{
        .app_id = "2021xxxxxxxxxxxx",
        .app_private_key = "<PKCS#8 base64>",       // PEM body，可含或不含 -----BEGIN-----
        .alipay_public_key = "<支付宝公钥 base64>",   // 验签来源
    });
    defer client.deinit();

    // 强类型门面方法：编译期类型安全，且返回类型可被 IDE 跳转/字段补全
    const r = try alipay.models.trade.Query.call(&client, .{ .out_trade_no = "T-0001" }, .{});
    std.debug.print("status={?s}\n", .{r.trade_status});
}

pub fn main(init: std.process.Init) !void {
    // 所有权契约：Runtime / RootStore / TlsClient 由调用方创建并持有，注入 SDK。
    const rt = try zio.Runtime.init(init.gpa, .{});
    defer rt.deinit();
    var store: talon.http.client.RootStore = .{};
    try store.load(init.gpa, rt.io());
    defer store.deinit(init.gpa);
    var http = talon.http.client.TlsClient.init(init.gpa, .{
        .gpa = init.gpa, .io = rt.io(), .verification = .{ .system = &store },
    }, .{});
    defer http.deinit();

    var g: zio.Group = .init;
    defer g.cancel();
    try g.spawn(run, .{ init.gpa, &http, rt.io() }); // 网络 I/O 必须在 zio 协程内
    try g.wait();
}
```

## 公共 API

**推荐：接口类型上的强类型方法**（返回类型具体，IDE 可跳转/补全）：

| 能力 | API |
|---|---|
| S2S 强类型调用 | `A.call(&client, biz, opts) !A.Resp` |
| 页面跳转（HTML 表单） | `A.page(&client, gpa, biz, opts) ![]u8` |
| App 端 orderString | `A.sdk(&client, gpa, biz, opts) ![]u8` |
| 自定义强类型接口 | `alipay.Api(method, Biz, Resp)` |

**通用底座**（`execute` 的返回 `A.Resp` 经 comptime 类型参数，IDE 通常无法回推，故优先用 `A.call`）：

| 能力 | API |
|---|---|
| S2S 强类型调用（等价 `A.call`） | `client.execute(comptime A, biz, opts) !A.Resp` |
| 异步通知验签 | `client.verifyNotify(pairs, .{ .version = .v1 }) !void` |

调用失败时业务/网关详情见 `client.last_error`（`?ErrorDetail`）。

`alipay.models` 当前已收录：`trade.{Pay,Precreate,Query,Refund,RefundQuery,Close,PagePay,WapPay,AppPay}`、`fund.{UniTransfer,CommonQuery,PagePay,AccountQuery,AccountbookCreate,AccountbookQuery}`、`agreement.{PageSign,Query}`、`bill.{DownloadUrlQuery}`。接口会持续补充；未收录的接口按下一节方式自行定义即可。

## 下游扩展任意接口

```zig
const MyBiz = struct { some_field: []const u8, opt: ?[]const u8 = null };
const MyResp = struct { code: []const u8, msg: []const u8, result: ?[]const u8 = null };
const MyApi = alipay.Api("alipay.some.new.api", MyBiz, MyResp);
const r = try MyApi.call(&client, .{ .some_field = "x" }, .{}); // r: MyResp，IDE 可跳转
```

## 新增一个接口（SDK 内置 + 示例，两步）

1. **定义接口**：在 `src/models/<domain>.zig` 增加 `Biz` / `Resp` / `Api(...)` 三元组（新 domain 需在 `src/models/root.zig` 导出）。
2. **写示例**：新建 `examples/<name>.zig`（build.zig 自动发现，无需改动），样板全部由 `examples/_harness.zig` 承担：

```zig
const std = @import("std");
const harness = @import("harness");
const alipay = @import("alipay");

pub fn main(init: std.process.Init) !void {
    return harness.run(init, demo); // 凭据加载/runtime/TLS/Client/错误打印都在 harness
}

fn demo(ctx: *harness.Ctx) !void {
    const resp = try alipay.models.trade.Query.call(ctx.client, .{
        .out_trade_no = "test_no_0001",
    }, .{});
    std.debug.print("status={?s}\n", .{resp.trade_status});
}
```

之后 `zig build` 保证示例可编译，`zig build run-<name>` 即可实测（凭据内置沙箱账号）；失败时 harness 自动打印 `client.last_error`。示例业务参数直接写死在 demo 里。

## 构建与测试

```sh
zig build                 # 编译库与全部示例（examples/*.zig 自动发现）
zig build test            # 全部单元测试 + 集成测试
zig build run-bill_query  # 示例：查询对账单下载地址
zig build run-refund_query # 示例：退款查询
zig build run-trade_app_pay # 示例：App 支付（生成 orderStr，不发起 HTTP）
zig build run-trade_close  # 示例：交易关闭
zig build run-trade_page_pay # 示例：电脑网站支付（生成跳转 HTML，不发起 HTTP）
zig build run-trade_precreate # 示例：当面付预下单（生成二维码码串）
zig build run-trade_query # 示例：交易查询
zig build run-trade_wap_pay  # 示例：手机网站支付（生成跳转 HTML，不发起 HTTP）
zig build run-transfer    # 示例：单笔转账
zig build run-verify_notify # 示例：异步通知验签（离线自证，不走 harness）
```

示例凭据默认取 `examples/_sandbox.zig` 内置沙箱账号（仅限沙箱，勿放生产凭据）；切生产/预发时用环境变量逐项覆盖：`ALIPAY_APP_ID` / `ALIPAY_APP_PRIVATE_KEY` / `ALIPAY_PUBLIC_KEY` / `ALIPAY_ENDPOINT`。

## 架构

```
alipay (src/root.zig)   公共 API 出口
├─ config.zig           一次性配置
├─ client.zig           编排：合并参数→签名→POST→envelope→验签→解码→业务码
├─ api.zig              Api(method, Biz, Resp) 强类型门面工厂
├─ crypto/              signer / rsa(自实现签名+std验签) / pkcs8 / pkcs1v15 / cert / pem
├─ wire/                canonical(待签串) / form(URL编码) / envelope(原始子串提取) / timestamp(东八区)
├─ json.zig             comptime (反)序列化（省略 null 可选字段 / 忽略未知字段）
├─ models/              已收录接口（持续补充）
└─ errors.zig           分类 error set + ErrorDetail
```

## 协议不变量（集成失败高发区）

- **待签串**：升序 / 去空 / 去 `sign` / 原值 `k=v&` 拼接，**签名前绝不 URL 编码**；`sign_type` 参与请求签名。
- **响应验签**：对 `{method}_response` 节点的**原始大括号子串**验签，禁止重新序列化。
- **异步通知**：V1（默认，标准交易/资金/协议）去 `sign`+`sign_type`；V2（仅生活号）仅去 `sign`。待验串**保留空值参数**（与官方 rsaCheckV1/V2 一致，区别于请求签名的去空语义）。验签通过后须回纯文本 `success`。
- **证书 SN**：`MD5(issuerDN_RFC2253 + serialNumber_decimal)`；issuerDN 为 RDN 相对 DER 反序、逗号后无空格。

## 非目标（本期不实现）

v3 RESTful 协议（header 签名）、AES `biz_content` 加解密、自动分页、自动重试、multipart 上传。
