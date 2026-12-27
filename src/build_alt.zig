const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // ---- Modules ----

    // fraction module: BigInt and Fraction
    const bigint_mod = b.addModule("bigint", .{
        .root_source_file = b.path("src/fraction/bigint.zig"),
    });

    const fraction_mod = b.addModule("fraction", .{
        .root_source_file = b.path("src/fraction/fraction.zig"),
    });
    fraction_mod.addImport("bigint", bigint_mod);

    // VDR modules
    const remainder_mod = b.addModule("remainder", .{
        .root_source_file = b.path("src/vdr/remainder.zig"),
    });
    remainder_mod.addImport("bigint", bigint_mod);

    const vdr_core_mod = b.addModule("vdr_core", .{
        .root_source_file = b.path("src/vdr/core.zig"),
    });
    vdr_core_mod.addImport("bigint", bigint_mod);
    vdr_core_mod.addImport("fraction", fraction_mod);
    vdr_core_mod.addImport("remainder", remainder_mod);

    // ---- Executable ----

    const exe = b.addExecutable(.{
        .name = "stand",
        .root_source_file = b.path("src/kernel/main.zig"),
        .target = target,
        .optimize = optimize,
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

    // Fraction tests
    const bigint_tests = b.addTest(.{
        .root_source_file = b.path("src/fraction/bigint.zig"),
        .target = target,
        .optimize = optimize,
    });
    const run_bigint_tests = b.addRunArtifact(bigint_tests);
    test_step.dependOn(&run_bigint_tests.step);

    const fraction_tests = b.addTest(.{
        .root_source_file = b.path("src/fraction/fraction.zig"),
        .target = target,
        .optimize = optimize,
    });
    const run_fraction_tests = b.addRunArtifact(fraction_tests);
    test_step.dependOn(&run_fraction_tests.step);

    // VDR tests
    const remainder_tests = b.addTest(.{
        .root_source_file = b.path("src/vdr/remainder.zig"),
        .target = target,
        .optimize = optimize,
    });
    const run_remainder_tests = b.addRunArtifact(remainder_tests);
    test_step.dependOn(&run_remainder_tests.step);

    const core_tests = b.addTest(.{
        .root_source_file = b.path("src/vdr/core.zig"),
        .target = target,
        .optimize = optimize,
    });
    const run_core_tests = b.addRunArtifact(core_tests);
    test_step.dependOn(&run_core_tests.step);

    const arith_tests = b.addTest(.{
        .root_source_file = b.path("src/vdr/arith.zig"),
        .target = target,
        .optimize = optimize,
    });
    const run_arith_tests = b.addRunArtifact(arith_tests);
    test_step.dependOn(&run_arith_tests.step);

    const normalize_tests = b.addTest(.{
        .root_source_file = b.path("src/vdr/normalize.zig"),
        .target = target,
        .optimize = optimize,
    });
    const run_normalize_tests = b.addRunArtifact(normalize_tests);
    test_step.dependOn(&run_normalize_tests.step);

    const basis_tests = b.addTest(.{
        .root_source_file = b.path("src/vdr/basis.zig"),
        .target = target,
        .optimize = optimize,
    });
    const run_basis_tests = b.addRunArtifact(basis_tests);
    test_step.dependOn(&run_basis_tests.step);

    const constants_tests = b.addTest(.{
        .root_source_file = b.path("src/vdr/constants.zig"),
        .target = target,
        .optimize = optimize,
    });
    const run_constants_tests = b.addRunArtifact(constants_tests);
    test_step.dependOn(&run_constants_tests.step);

    const export_tests = b.addTest(.{
        .root_source_file = b.path("src/vdr/export.zig"),
        .target = target,
        .optimize = optimize,
    });
    const run_export_tests = b.addRunArtifact(export_tests);
    test_step.dependOn(&run_export_tests.step);

    const newton_tests = b.addTest(.{
        .root_source_file = b.path("src/vdr/newton.zig"),
        .target = target,
        .optimize = optimize,
    });
    const run_newton_tests = b.addRunArtifact(newton_tests);
    test_step.dependOn(&run_newton_tests.step);

    const series_tests = b.addTest(.{
        .root_source_file = b.path("src/vdr/series.zig"),
        .target = target,
        .optimize = optimize,
    });
    const run_series_tests = b.addRunArtifact(series_tests);
    test_step.dependOn(&run_series_tests.step);

    // Kernel tests
    const name_tests = b.addTest(.{
        .root_source_file = b.path("src/kernel/name.zig"),
        .target = target,
        .optimize = optimize,
    });
    const run_name_tests = b.addRunArtifact(name_tests);
    test_step.dependOn(&run_name_tests.step);

    const expr_tests = b.addTest(.{
        .root_source_file = b.path("src/kernel/expr.zig"),
        .target = target,
        .optimize = optimize,
    });
    const run_expr_tests = b.addRunArtifact(expr_tests);
    test_step.dependOn(&run_expr_tests.step);

    const level_tests = b.addTest(.{
        .root_source_file = b.path("src/kernel/level.zig"),
        .target = target,
        .optimize = optimize,
    });
    const run_level_tests = b.addRunArtifact(level_tests);
    test_step.dependOn(&run_level_tests.step);

    const subst_tests = b.addTest(.{
        .root_source_file = b.path("src/kernel/subst.zig"),
        .target = target,
        .optimize = optimize,
    });
    const run_subst_tests = b.addRunArtifact(subst_tests);
    test_step.dependOn(&run_subst_tests.step);

    const reduce_tests = b.addTest(.{
        .root_source_file = b.path("src/kernel/reduce.zig"),
        .target = target,
        .optimize = optimize,
    });
    const run_reduce_tests = b.addRunArtifact(reduce_tests);
    test_step.dependOn(&run_reduce_tests.step);

    const equal_tests = b.addTest(.{
        .root_source_file = b.path("src/kernel/equal.zig"),
        .target = target,
        .optimize = optimize,
    });
    const run_equal_tests = b.addRunArtifact(equal_tests);
    test_step.dependOn(&run_equal_tests.step);

    const env_tests = b.addTest(.{
        .root_source_file = b.path("src/kernel/env.zig"),
        .target = target,
        .optimize = optimize,
    });
    const run_env_tests = b.addRunArtifact(env_tests);
    test_step.dependOn(&run_env_tests.step);

    const check_tests = b.addTest(.{
        .root_source_file = b.path("src/kernel/check.zig"),
        .target = target,
        .optimize = optimize,
    });
    const run_check_tests = b.addRunArtifact(check_tests);
    test_step.dependOn(&run_check_tests.step);

    const inductive_tests = b.addTest(.{
        .root_source_file = b.path("src/kernel/inductive.zig"),
        .target = target,
        .optimize = optimize,
    });
    const run_inductive_tests = b.addRunArtifact(inductive_tests);
    test_step.dependOn(&run_inductive_tests.step);

    const quotient_tests = b.addTest(.{
        .root_source_file = b.path("src/kernel/quotient.zig"),
        .target = target,
        .optimize = optimize,
    });
    const run_quotient_tests = b.addRunArtifact(quotient_tests);
    test_step.dependOn(&run_quotient_tests.step);

    const import_tests = b.addTest(.{
        .root_source_file = b.path("src/kernel/import.zig"),
        .target = target,
        .optimize = optimize,
    });
    const run_import_tests = b.addRunArtifact(import_tests);
    test_step.dependOn(&run_import_tests.step);
}

