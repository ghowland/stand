// export.zig
//
// Lossy boundary: convert VDR to external formats.
// Any loss belongs to the target format, not to VDR.

const std = @import("std");
const Allocator = std.mem.Allocator;
const fraction_mod = @import("fraction");
const Fraction = fraction_mod.Fraction;
const core_mod = @import("core.zig");
const VDR = core_mod.VDR;

pub const ExportError = error{
    OutOfMemory,
    DivisionByZero,
    Overflow,
    ZeroDenominator,
};

/// Convert VDR to Fraction.  Exact for closed VDR.
/// For active VDR, flattens the remainder tree (legacy projection).
pub fn toFraction(vdr: VDR, allocator: Allocator) ExportError!Fraction {
    return vdr.toFraction(allocator) catch return ExportError.OutOfMemory;
}

/// Convert VDR to f64.  Lossy.  The loss belongs to float, not to VDR.
pub fn toFloat(vdr: VDR, allocator: Allocator) ExportError!f64 {
    var f = vdr.toFraction(allocator) catch return ExportError.OutOfMemory;
    defer f.deinit();
    return f.toFloat();
}

// Tests

test "export: toFraction closed" {
    const allocator = std.testing.allocator;

    var vdr = try VDR.init(allocator, 3, 7);
    defer vdr.deinit();

    var f = try toFraction(vdr, allocator);
    defer f.deinit();

    try std.testing.expectEqual(@as(i64, 3), try f.num.toI64());
    try std.testing.expectEqual(@as(u64, 7), try f.den.toU64());
}

test "export: toFraction active" {
    const allocator = std.testing.allocator;

    var vdr = try VDR.initWithRemainder(allocator, 1, 3, 1);
    defer vdr.deinit();

    var f = try toFraction(vdr, allocator);
    defer f.deinit();

    try std.testing.expectEqual(@as(i64, 2), try f.num.toI64());
    try std.testing.expectEqual(@as(u64, 3), try f.den.toU64());
}

test "export: toFloat" {
    const allocator = std.testing.allocator;

    var vdr = try VDR.init(allocator, 1, 3);
    defer vdr.deinit();

    const f = try toFloat(vdr, allocator);
    try std.testing.expectApproxEqAbs(@as(f64, 1.0 / 3.0), f, 1e-15);
}

test "export: toFloat active" {
    const allocator = std.testing.allocator;

    var vdr = try VDR.initWithRemainder(allocator, 1, 2, 1);
    defer vdr.deinit();

    const f = try toFloat(vdr, allocator);
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), f, 1e-15);
}
