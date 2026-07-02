//! 示例共享骨架：凭据加载、zio Runtime / TLS 初始化、Client 构建、统一错误打印。
//! 凭据默认取 `_sandbox.zig` 内置沙箱账号，环境变量可逐项覆盖（切生产/预发时用）。
//! 文件名以 `_` 开头——build.zig 自动发现示例时跳过此类共享模块。
//!
//! 新示例只需两段（业务函数里 client 已就绪、运行在 zio 协程内）：
//!   pub fn main(init: std.process.Init) !void {
//!       return harness.run(init, demo);
//!   }
//!   fn demo(ctx: *harness.Ctx) !void {
//!       const resp = try alipay.models.xxx.Yyy.call(ctx.client, .{ ... }, .{});
//!   }
const std = @import("std");
const zio = @import("zio");
const talon = @import("talon");
const alipay = @import("alipay");
const sandbox = @import("_sandbox.zig");

/// 传给示例业务函数的上下文。gpa 供 `Api.page`/`Api.sdk` 这类需要 out_gpa 的调用使用。
pub const Ctx = struct {
    gpa: std.mem.Allocator,
    client: *alipay.Client,
};

const Credentials = struct {
    app_id: []const u8,
    app_private_key: []const u8,
    alipay_public_key: []const u8,
    endpoint: []const u8,
};

/// 骨架入口：加载标准凭据 → 初始化 runtime/TLS → 在 zio 协程内构建 Client 并执行 demo。
/// demo 签名：`fn (*Ctx) !void`；demo 报错时自动打印 `client.last_error`（若有）。
pub fn run(init: std.process.Init, comptime demo: anytype) !void {
    const gpa = init.gpa;
    const environ = init.environ_map;
    const creds: Credentials = .{
        .app_id = environ.get("ALIPAY_APP_ID") orelse sandbox.app_id,
        .app_private_key = environ.get("ALIPAY_APP_PRIVATE_KEY") orelse sandbox.app_private_key,
        .alipay_public_key = environ.get("ALIPAY_PUBLIC_KEY") orelse sandbox.alipay_public_key,
        .endpoint = environ.get("ALIPAY_ENDPOINT") orelse sandbox.endpoint,
    };
    inline for (.{ "app_id", "app_private_key", "alipay_public_key" }) |field| {
        const v = @field(creds, field);
        if (v.len == 0) {
            std.debug.print("内置沙箱凭据缺 {s}，请编辑 examples/_sandbox.zig 补全。\n", .{field});
            return error.MissingCredentials;
        }
    }

    // 所有权契约：Runtime / RootStore / TlsClient 由组合根创建并持有，注入 SDK。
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

    const Task = struct {
        fn go(gpa_: std.mem.Allocator, http_: *talon.http.client.TlsClient, io: std.Io, creds_: Credentials) void {
            inner(gpa_, http_, io, creds_) catch |e| std.debug.print("example failed: {s}\n", .{@errorName(e)});
        }

        fn inner(gpa_: std.mem.Allocator, http_: *talon.http.client.TlsClient, io: std.Io, creds_: Credentials) !void {
            var client = try alipay.Client.init(gpa_, http_, io, .{
                .app_id = creds_.app_id,
                .app_private_key = creds_.app_private_key,
                .alipay_public_key = creds_.alipay_public_key,
                .endpoint = creds_.endpoint,
            });
            defer client.deinit();

            var ctx: Ctx = .{ .gpa = gpa_, .client = &client };
            demo(&ctx) catch |e| {
                if (client.last_error) |err| std.debug.print("{f}\n", .{err});
                return e;
            };
        }
    };

    var group: zio.Group = .init;
    defer group.cancel();
    try group.spawn(Task.go, .{ gpa, &http, rt.io(), creds });
    try group.wait();
}
