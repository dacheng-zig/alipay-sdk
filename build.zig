const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const talon_dep = b.dependency("talon", .{ .target = target, .optimize = optimize });
    // zio 是具体 async runtime，仅在 examples（组合根）直接使用；SDK 库与主程序
    // 只依赖 talon + std.Io 抽象，保持 runtime 无关。
    const zio_dep = b.dependency("zio", .{ .target = target, .optimize = optimize });
    const datetime_dep = b.dependency("datetime", .{ .target = target, .optimize = optimize });
    const talon_mod = talon_dep.module("talon");
    const zio_mod = zio_dep.module("zio");
    const datetime_mod = datetime_dep.module("datetime");

    const alipay_mod = b.addModule("alipay", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .imports = &.{
            .{ .name = "talon", .module = talon_mod },
            .{ .name = "datetime", .module = datetime_mod },
        },
    });

    // 单元测试。
    const mod_tests = b.addTest(.{ .root_module = alipay_mod });
    const run_mod_tests = b.addRunArtifact(mod_tests);
    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&run_mod_tests.step);

    // 示例程序：examples/*.zig -> run-<name>。
    const examples = [_][]const u8{ "transfer", "trade_query", "verify_notify" };
    inline for (examples) |name| {
        const ex = b.addExecutable(.{
            .name = "example-" ++ name,
            .root_module = b.createModule(.{
                .root_source_file = b.path("examples/" ++ name ++ ".zig"),
                .target = target,
                .optimize = optimize,
                .imports = &.{
                    .{ .name = "alipay", .module = alipay_mod },
                    .{ .name = "talon", .module = talon_mod },
                    .{ .name = "zio", .module = zio_mod },
                },
            }),
        });
        const ex_run = b.addRunArtifact(ex);
        if (b.args) |args| ex_run.addArgs(args);
        const ex_step = b.step("run-" ++ name, "Run example: " ++ name);
        ex_step.dependOn(&ex_run.step);
        // 纳入构建产物，保证示例始终可编译。
        b.getInstallStep().dependOn(&ex.step);
    }
}
