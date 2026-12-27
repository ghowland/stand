const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{
        .default_target = .{},
    });
    const optimize = b.standardOptimizeOption(.{
        .preferred_optimize_mode = .Debug,
    });

    // Shared modules that multiple layers need
    const safe_math_mod = b.createModule(.{
        .root_source_file = b.path("src/vdr/safe_math.zig"),
        .target = target,
        .optimize = optimize,
    });

    const bigint_mod = b.createModule(.{
        .root_source_file = b.path("src/fraction/bigint.zig"),
        .target = target,
        .optimize = optimize,
    });
    bigint_mod.addImport("safe_math", safe_math_mod);

    const fraction_mod = b.createModule(.{
        .root_source_file = b.path("src/fraction/fraction.zig"),
        .target = target,
        .optimize = optimize,
    });
    fraction_mod.addImport("bigint", bigint_mod);

    // ---- Executable ----

    const exe_root = b.createModule(.{
        .root_source_file = b.path("src/kernel/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    exe_root.addImport("bigint", bigint_mod);
    exe_root.addImport("fraction", fraction_mod);
    exe_root.addImport("safe_math", safe_math_mod);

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

    // Fraction layer — no extra imports needed
    addTest(b, test_step, "src/fraction/bigint.zig", target, optimize, null, null, safe_math_mod);
    addTest(b, test_step, "src/fraction/fraction.zig", target, optimize, bigint_mod, null, null);

    // VDR layer — needs bigint and fraction
    addTest(b, test_step, "src/vdr/remainder.zig", target, optimize, bigint_mod, fraction_mod, null);
    addTest(b, test_step, "src/vdr/core.zig", target, optimize, bigint_mod, fraction_mod, null);
    addTest(b, test_step, "src/vdr/arith.zig", target, optimize, bigint_mod, fraction_mod, null);
    addTest(b, test_step, "src/vdr/normalize.zig", target, optimize, bigint_mod, fraction_mod, null);
    addTest(b, test_step, "src/vdr/basis.zig", target, optimize, bigint_mod, fraction_mod, null);
    addTest(b, test_step, "src/vdr/constants.zig", target, optimize, bigint_mod, fraction_mod, null);
    addTest(b, test_step, "src/vdr/export.zig", target, optimize, bigint_mod, fraction_mod, null);
    addTest(b, test_step, "src/vdr/newton.zig", target, optimize, bigint_mod, fraction_mod, null);
    addTest(b, test_step, "src/vdr/series.zig", target, optimize, bigint_mod, fraction_mod, null);

    // Kernel layer — needs bigint and fraction
    addTest(b, test_step, "src/kernel/name.zig", target, optimize, bigint_mod, fraction_mod, null);
    addTest(b, test_step, "src/kernel/expr.zig", target, optimize, bigint_mod, fraction_mod, null);
    addTest(b, test_step, "src/kernel/level.zig", target, optimize, bigint_mod, fraction_mod, null);
    addTest(b, test_step, "src/kernel/subst.zig", target, optimize, bigint_mod, fraction_mod, null);
    addTest(b, test_step, "src/kernel/reduce.zig", target, optimize, bigint_mod, fraction_mod, null);
    addTest(b, test_step, "src/kernel/equal.zig", target, optimize, bigint_mod, fraction_mod, null);
    addTest(b, test_step, "src/kernel/env.zig", target, optimize, bigint_mod, fraction_mod, null);
    addTest(b, test_step, "src/kernel/check.zig", target, optimize, bigint_mod, fraction_mod, null);
    addTest(b, test_step, "src/kernel/inductive.zig", target, optimize, bigint_mod, fraction_mod, null);
    addTest(b, test_step, "src/kernel/quotient.zig", target, optimize, bigint_mod, fraction_mod, null);
    addTest(b, test_step, "src/kernel/import.zig", target, optimize, bigint_mod, fraction_mod, null);
}

fn addTest(
    b: *std.Build,
    test_step: *std.Build.Step,
    path: []const u8,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    bigint_mod: ?*std.Build.Module,
    fraction_mod: ?*std.Build.Module,
    safe_math_mod: ?*std.Build.Module,
) void {
    const mod = b.createModule(.{
        .root_source_file = b.path(path),
        .target = target,
        .optimize = optimize,
    });
    if (bigint_mod) |m| mod.addImport("bigint", m);
    if (fraction_mod) |m| mod.addImport("fraction", m);
    if (safe_math_mod) |m| mod.addImport("safe_math", m);
    const t = b.addTest(.{
        .root_module = mod,
    });
    const run = b.addRunArtifact(t);
    test_step.dependOn(&run.step);
}
