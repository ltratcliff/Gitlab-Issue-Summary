const std = @import("std");

const cross_targets = [_]struct { name: []const u8, triple: []const u8 }{
    .{ .name = "aarch64-macos",   .triple = "aarch64-macos" },
    .{ .name = "x86_64-windows",  .triple = "x86_64-windows" },
    .{ .name = "x86_64-linux",    .triple = "x86_64-linux" },
};

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const clap_dep = b.dependency("clap", .{});

    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "clap", .module = clap_dep.module("clap") },
        },
    });

    const exe = b.addExecutable(.{
        .name = "gliz",
        .root_module = exe_mod,
    });

    b.installArtifact(exe);

    // zig build all — cross-compile for all platforms into dist/
    const all_step = b.step("all", "Build for aarch64-macos, x86_64-macos, x86_64-windows, x86_64-linux");
    inline for (cross_targets) |ct| {
        const cross_target = b.resolveTargetQuery(
            std.Target.Query.parse(.{ .arch_os_abi = ct.triple }) catch
                @panic("invalid target: " ++ ct.triple),
        );
        const cross_mod = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = cross_target,
            .optimize = .ReleaseSafe,
            .imports = &.{
                .{ .name = "clap", .module = clap_dep.module("clap") },
            },
        });
        const cross_exe = b.addExecutable(.{
            .name = "gliz",
            .root_module = cross_mod,
        });
        const install = b.addInstallArtifact(cross_exe, .{
            .dest_dir = .{ .override = .{ .custom = "dist/" ++ ct.name } },
        });
        all_step.dependOn(&install.step);
    }

    const clean = b.addSystemCommand(&.{ "rm", "-rf", "zig-out", ".zig-cache" });
    const clean_step = b.step("clean", "Remove zig-out and .zig-cache");
    clean_step.dependOn(&clean.step);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    if (b.args) |args| run_cmd.addArgs(args);

    const run_step = b.step("run", "Run gliz");
    run_step.dependOn(&run_cmd.step);

    const test_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "clap", .module = clap_dep.module("clap") },
        },
    });

    const exe_tests = b.addTest(.{ .root_module = test_mod });
    const run_tests = b.addRunArtifact(exe_tests);
    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&run_tests.step);
}
