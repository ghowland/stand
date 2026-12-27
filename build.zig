const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{
        .default_target = .{},
    });
    const optimize = b.standardOptimizeOption(.{
        .preferred_optimize_mode = .Debug,
    });

    // ---- Executable ----

    const bigint_exe_mod = b.createModule(.{
        .root_source_file = b.path("src/fraction/bigint.zig"),
        .target = target,
        .optimize = optimize,
    });

    const exe_root = b.createModule(.{
        .root_source_file = b.path("src/kernel/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    exe_root.addImport("bigint", bigint_exe_mod);

    const exe = b.addExecutable(.{
        .name = "stand",
        .root_module = exe_root,
    });

    b.installArtifact(exe);

    // Run step
    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    if (b.args) |args| {
        run_cmd.addArgs(args);
    }
    const run_step = b.step("run", "Run the stand type-checker");
    run_step.dependOn(&run_cmd.step);

    // ---- Tests ----

    const test_step = b.step("test", "Run all tests");

    // Fraction layer
    addTest(b, test_step, "src/fraction/bigint.zig", target, optimize);
    addTest(b, test_step, "src/fraction/fraction.zig", target, optimize);

    // VDR layer
    addTest(b, test_step, "src/vdr/remainder.zig", target, optimize);
    addTest(b, test_step, "src/vdr/core.zig", target, optimize);
    addTest(b, test_step, "src/vdr/arith.zig", target, optimize);
    addTest(b, test_step, "src/vdr/normalize.zig", target, optimize);
    addTest(b, test_step, "src/vdr/basis.zig", target, optimize);
    addTest(b, test_step, "src/vdr/constants.zig", target, optimize);
    addTest(b, test_step, "src/vdr/export.zig", target, optimize);
    addTest(b, test_step, "src/vdr/newton.zig", target, optimize);
    addTest(b, test_step, "src/vdr/series.zig", target, optimize);

    // Kernel layer — needs bigint module for name hashing and env hashing
    const bigint_mod = b.createModule(.{
        .root_source_file = b.path("src/fraction/bigint.zig"),
        .target = target,
        .optimize = optimize,
    });

    addTestWithImport(b, test_step, "src/kernel/name.zig", target, optimize, "bigint", bigint_mod);
    addTest(b, test_step, "src/kernel/expr.zig", target, optimize);
    addTest(b, test_step, "src/kernel/level.zig", target, optimize);
    addTest(b, test_step, "src/kernel/subst.zig", target, optimize);
    addTest(b, test_step, "src/kernel/reduce.zig", target, optimize);
    addTestWithImport(b, test_step, "src/kernel/equal.zig", target, optimize, "bigint", bigint_mod);
    addTestWithImport(b, test_step, "src/kernel/env.zig", target, optimize, "bigint", bigint_mod);
    addTest(b, test_step, "src/kernel/check.zig", target, optimize);
    addTest(b, test_step, "src/kernel/inductive.zig", target, optimize);
    addTest(b, test_step, "src/kernel/quotient.zig", target, optimize);
    addTestWithImport(b, test_step, "src/kernel/import.zig", target, optimize, "bigint", bigint_mod);
}

fn addTest(
    b: *std.Build,
    test_step: *std.Build.Step,
    path: []const u8,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) void {
    const t = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path(path),
            .target = target,
            .optimize = optimize,
        }),
    });
    const run = b.addRunArtifact(t);
    test_step.dependOn(&run.step);
}

fn addTestWithImport(
    b: *std.Build,
    test_step: *std.Build.Step,
    path: []const u8,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    import_name: []const u8,
    import_module: *std.Build.Module,
) void {
    const mod = b.createModule(.{
        .root_source_file = b.path(path),
        .target = target,
        .optimize = optimize,
    });
    mod.addImport(import_name, import_module);
    const t = b.addTest(.{
        .root_module = mod,
    });
    const run = b.addRunArtifact(t);
    test_step.dependOn(&run.step);
}
