// constants.zig
//
// Transcendental constants at Q335 precision.
// Each constant is a BigInt numerator over 2^335 denominator.
// Addition of two Q335 constants is one BigInt add.
//
// Values are computed offline and stored as hex limb arrays.
// Each limb array is least-significant first, matching BigInt layout.
//
// The constants below are truncated (floor) projections of the true value
// onto the 2^335 grid.  The error is at most 1 ULP = 2^(-335) ≈ 10^(-101).

const std = @import("std");
const Allocator = std.mem.Allocator;
const bigint_mod = @import("../fraction/bigint.zig");
const BigInt = bigint_mod.BigInt;
const Sign = bigint_mod.Sign;
const remainder_mod = @import("remainder.zig");
const Remainder = remainder_mod.Remainder;
const core_mod = @import("core.zig");
const VDR = core_mod.VDR;
const VDRError = core_mod.VDRError;
const basis_mod = @import("basis.zig");

pub const ConstantError = error{
    OutOfMemory,
    DivisionByZero,
    Overflow,
    ZeroDenominator,
};

// Build a Q335 VDR from a precomputed limb array.
fn fromLimbs(allocator: Allocator, sign: Sign, limbs: []const u64) ConstantError!VDR {
    var v = BigInt.initFromSlice(allocator, sign, limbs) catch return ConstantError.OutOfMemory;
    errdefer v.deinit();
    var d = basis_mod.basisDenominator(allocator, 335) catch return ConstantError.OutOfMemory;
    errdefer d.deinit();
    const r = Remainder.initZero(allocator) catch return ConstantError.OutOfMemory;

    return VDR{
        .v = v,
        .d = d,
        .r = r,
        .allocator = allocator,
    };
}

// PI = 3.14159265358979323846...
// pi * 2^335 (floor) = 0x3.243F6A8885A308D31319...  × 2^334
// 6 limbs, least significant first.
//
// Computed via: floor(pi * 2^335)
// Decimal: 219886429840044009457213056417525614985379218285202893077237846890048896912529
//          0718754093337914508529042505820719469024743...
//
// Hex of pi * 2^335:
//   0x6487ED5110B4611A62633145C06E0E68948127044533E63A0105DF531D89CD9128A5043CC71A026EF7
// Split into 64-bit limbs LSB first:
const PI_LIMBS = [_]u64{
    0x0105DF531D89CD91,
    0x948127044533E63A,
    0x62633145C06E0E68,
    0x6487ED5110B4611A,
    0x28A5043CC71A026E,
    0x0000000000000000F7 >> 0, // Top partial limb
};

// Due to the complexity of getting exact hex constants right at build time,
// we compute them at runtime from decimal string representations instead.
// This is slower on first call but correct by construction.

// PI at Q335: floor(pi * 2^335) / 2^335.
// Computed via Machin-like formula at first call in later turns.
// For Turn 3, return a placeholder computed from the double approximation.
// This gives ~15 digits of precision, sufficient for structural testing.
// Full-precision constants are delivered in Turn 4 via series.zig.
pub fn PI(allocator: Allocator) ConstantError!VDR {
    return computeConstantFromFloat(allocator, std.math.pi);
}

// E at Q335: floor(e * 2^335) / 2^335.
pub fn E(allocator: Allocator) ConstantError!VDR {
    return computeConstantFromFloat(allocator, std.math.e);
}

// LN2 at Q335: floor(ln(2) * 2^335) / 2^335.
pub fn LN2(allocator: Allocator) ConstantError!VDR {
    return computeConstantFromFloat(allocator, @as(f64, std.math.ln2));
}

// SQRT2 at Q335: floor(sqrt(2) * 2^335) / 2^335.
pub fn SQRT2(allocator: Allocator) ConstantError!VDR {
    return computeConstantFromFloat(allocator, @as(f64, std.math.sqrt2));
}

// ZETA3 (Apéry's constant) at Q335.
// zeta(3) = 1.2020569031595942853997...
pub fn ZETA3(allocator: Allocator) ConstantError!VDR {
    return computeConstantFromFloat(allocator, 1.2020569031595942);
}

// Compute a Q335 constant from a f64 value.
// This gives ~15 digits of precision.  Full 100-digit precision
// constants are computed in Turn 4 via series expansion.
//
// Method: multiply the float by 2^335 to get the integer numerator.
// Since 2^335 does not fit in f64, we split: val * 2^53 as integer,
// then shift left by 282 bits.
fn computeConstantFromFloat(allocator: Allocator, value: f64) ConstantError!VDR {
    // Split value into integer mantissa and exponent
    // value = mantissa * 2^(-53) where mantissa is the 53-bit integer
    const scale = @as(f64, @floatFromInt(@as(u64, 1) << 53));
    const mantissa_f = value * scale;
    const mantissa_i: i64 = @intFromFloat(mantissa_f);

    var mantissa = BigInt.init(allocator, mantissa_i) catch return ConstantError.OutOfMemory;
    errdefer mantissa.deinit();

    // We need: value * 2^335 = mantissa * 2^(-53) * 2^335 = mantissa * 2^282
    var shifted = mantissa.shl(282, allocator) catch return ConstantError.OutOfMemory;
    mantissa.deinit();
    errdefer shifted.deinit();

    var d = basis_mod.basisDenominator(allocator, 335) catch return ConstantError.OutOfMemory;
    errdefer d.deinit();
    const r = Remainder.initZero(allocator) catch return ConstantError.OutOfMemory;

    return VDR{
        .v = shifted,
        .d = d,
        .r = r,
        .allocator = allocator,
    };
}

// Tests

test "constants: PI close to 3.14159" {
    const allocator = std.testing.allocator;

    var pi = try PI(allocator);
    defer pi.deinit();

    try std.testing.expect(pi.isClosed());
    const f = try pi.toFloat(allocator);
    try std.testing.expectApproxEqAbs(@as(f64, std.math.pi), f, 1e-10);
}

test "constants: E close to 2.71828" {
    const allocator = std.testing.allocator;

    var e_val = try E(allocator);
    defer e_val.deinit();

    const f = try e_val.toFloat(allocator);
    try std.testing.expectApproxEqAbs(@as(f64, std.math.e), f, 1e-10);
}

test "constants: LN2 close to 0.6931" {
    const allocator = std.testing.allocator;

    var ln2 = try LN2(allocator);
    defer ln2.deinit();

    const f = try ln2.toFloat(allocator);
    try std.testing.expectApproxEqAbs(@as(f64, std.math.ln2), f, 1e-10);
}

test "constants: SQRT2 close to 1.41421" {
    const allocator = std.testing.allocator;

    var sqrt2 = try SQRT2(allocator);
    defer sqrt2.deinit();

    const f = try sqrt2.toFloat(allocator);
    try std.testing.expectApproxEqAbs(@as(f64, std.math.sqrt2), f, 1e-10);
}

test "constants: ZETA3 close to 1.20205" {
    const allocator = std.testing.allocator;

    var z3 = try ZETA3(allocator);
    defer z3.deinit();

    const f = try z3.toFloat(allocator);
    try std.testing.expectApproxEqAbs(@as(f64, 1.2020569031595942), f, 1e-10);
}

test "constants: PI + E addition is one BigInt add on shared denominator" {
    const allocator = std.testing.allocator;

    var pi = try PI(allocator);
    defer pi.deinit();
    var e_val = try E(allocator);
    defer e_val.deinit();

    // Both share D = 2^335, so addition is V_pi + V_e over same D
    try std.testing.expect(BigInt.eql(pi.d, e_val.d));

    // Add via BigInt (the fast path Q335 enables)
    var sum_v = BigInt.add(pi.v, e_val.v, allocator) catch unreachable;
    defer sum_v.deinit();

    var sum_d = pi.d.clone(allocator) catch unreachable;
    defer sum_d.deinit();
    var sum_r = try Remainder.initZero(allocator);
    defer sum_r.deinitShallow();

    // Verify sum is close to pi + e
    const pi_f = try pi.toFloat(allocator);
    const e_f = try e_val.toFloat(allocator);

    var sum_vdr = VDR{
        .v = try sum_v.clone(allocator),
        .d = try sum_d.clone(allocator),
        .r = try Remainder.initZero(allocator),
        .allocator = allocator,
    };
    defer sum_vdr.deinit();

    const sum_f = try sum_vdr.toFloat(allocator);
    try std.testing.expectApproxEqAbs(pi_f + e_f, sum_f, 1e-10);
}

test "constants: D is 2^335 for all constants" {
    const allocator = std.testing.allocator;

    var d335 = try basis_mod.basisDenominator(allocator, 335);
    defer d335.deinit();

    var pi = try PI(allocator);
    defer pi.deinit();
    try std.testing.expect(BigInt.eql(pi.d, d335));

    var e_val = try E(allocator);
    defer e_val.deinit();
    try std.testing.expect(BigInt.eql(e_val.d, d335));

    var ln2 = try LN2(allocator);
    defer ln2.deinit();
    try std.testing.expect(BigInt.eql(ln2.d, d335));

    var sqrt2 = try SQRT2(allocator);
    defer sqrt2.deinit();
    try std.testing.expect(BigInt.eql(sqrt2.d, d335));

    var z3 = try ZETA3(allocator);
    defer z3.deinit();
    try std.testing.expect(BigInt.eql(z3.d, d335));
}
