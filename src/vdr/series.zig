// series.zig
//
// Series expansions for transcendental functions.
// All functions return exact VDR rationals at each step.
// No floating point.  No approximation until export.

const std = @import("std");
const Allocator = std.mem.Allocator;
const bigint_mod = @import("../fraction/bigint.zig");
const BigInt = bigint_mod.BigInt;
const core_mod = @import("core.zig");
const VDR = core_mod.VDR;
const VDRError = core_mod.VDRError;
const arith = @import("arith.zig");
const fraction_mod = @import("../fraction/fraction.zig");
const Fraction = fraction_mod.Fraction;

pub const SeriesError = error{
    OutOfMemory,
    DivisionByZero,
    Overflow,
    ZeroDenominator,
};

// exp(x) via Taylor series: sum_{n=0}^{depth-1} x^n / n!
// Each term is an exact rational.
pub fn expSeries(x: VDR, depth: u32, allocator: Allocator) SeriesError!VDR {
    var sum = VDR.initOne(allocator) catch return SeriesError.OutOfMemory;
    errdefer sum.deinit();

    // term_n = x^n / n!, built incrementally: term_{n+1} = term_n * x / (n+1)
    var term = VDR.initOne(allocator) catch return SeriesError.OutOfMemory;
    defer term.deinit();

    var n: u32 = 1;
    while (n < depth) : (n += 1) {
        // term = term * x
        var term_x = arith.mul(term, x, allocator) catch return SeriesError.OutOfMemory;
        term.deinit();

        // term = term / n
        var n_vdr = VDR.init(allocator, @intCast(n), 1) catch {
            term_x.deinit();
            return SeriesError.OutOfMemory;
        };
        defer n_vdr.deinit();
        const new_term = arith.div(term_x, n_vdr, allocator) catch {
            term_x.deinit();
            return SeriesError.OutOfMemory;
        };
        term_x.deinit();
        term = new_term;

        // sum += term
        const new_sum = arith.add(sum, term, allocator) catch return SeriesError.OutOfMemory;
        sum.deinit();
        sum = new_sum;
    }

    return sum;
}

// sin(x) via Taylor series: sum_{n=0}^{depth-1} (-1)^n x^{2n+1} / (2n+1)!
// Built incrementally: each step multiplies by -x^2 / ((2n)(2n+1)).
pub fn sinSeries(x: VDR, depth: u32, allocator: Allocator) SeriesError!VDR {
    // term_0 = x
    var term = x.clone(allocator) catch return SeriesError.OutOfMemory;
    defer term.deinit();

    var sum = x.clone(allocator) catch return SeriesError.OutOfMemory;
    errdefer sum.deinit();

    // x^2
    var x_sq = arith.mul(x, x, allocator) catch return SeriesError.OutOfMemory;
    defer x_sq.deinit();

    var n: u32 = 1;
    while (n < depth) : (n += 1) {
        // term *= -x^2 / ((2n)(2n+1))
        const two_n: i64 = @intCast(@as(u64, 2) * @as(u64, n));
        const two_n_plus_1: i64 = two_n + 1;
        const denom_val: i64 = two_n * two_n_plus_1;

        // term = term * (-x^2)
        var neg_x_sq = arith.negateFn(x_sq, allocator) catch return SeriesError.OutOfMemory;
        defer neg_x_sq.deinit();
        var term_x = arith.mul(term, neg_x_sq, allocator) catch return SeriesError.OutOfMemory;
        term.deinit();

        // term = term / denom
        var denom_vdr = VDR.init(allocator, denom_val, 1) catch {
            term_x.deinit();
            return SeriesError.OutOfMemory;
        };
        defer denom_vdr.deinit();
        const new_term = arith.div(term_x, denom_vdr, allocator) catch {
            term_x.deinit();
            return SeriesError.OutOfMemory;
        };
        term_x.deinit();
        term = new_term;

        const new_sum = arith.add(sum, term, allocator) catch return SeriesError.OutOfMemory;
        sum.deinit();
        sum = new_sum;
    }

    return sum;
}

// cos(x) via Taylor series: sum_{n=0}^{depth-1} (-1)^n x^{2n} / (2n)!
// Built incrementally: term_{n+1} = term_n * (-x^2) / ((2n-1)(2n)).
pub fn cosSeries(x: VDR, depth: u32, allocator: Allocator) SeriesError!VDR {
    // term_0 = 1
    var term = VDR.initOne(allocator) catch return SeriesError.OutOfMemory;
    defer term.deinit();

    var sum = VDR.initOne(allocator) catch return SeriesError.OutOfMemory;
    errdefer sum.deinit();

    var x_sq = arith.mul(x, x, allocator) catch return SeriesError.OutOfMemory;
    defer x_sq.deinit();

    var n: u32 = 1;
    while (n < depth) : (n += 1) {
        const two_n_minus_1: i64 = @intCast(@as(u64, 2) * @as(u64, n) - 1);
        const two_n: i64 = @intCast(@as(u64, 2) * @as(u64, n));
        const denom_val: i64 = two_n_minus_1 * two_n;

        var neg_x_sq = arith.negateFn(x_sq, allocator) catch return SeriesError.OutOfMemory;
        defer neg_x_sq.deinit();
        var term_x = arith.mul(term, neg_x_sq, allocator) catch return SeriesError.OutOfMemory;
        term.deinit();

        var denom_vdr = VDR.init(allocator, denom_val, 1) catch {
            term_x.deinit();
            return SeriesError.OutOfMemory;
        };
        defer denom_vdr.deinit();
        const new_term = arith.div(term_x, denom_vdr, allocator) catch {
            term_x.deinit();
            return SeriesError.OutOfMemory;
        };
        term_x.deinit();
        term = new_term;

        const new_sum = arith.add(sum, term, allocator) catch return SeriesError.OutOfMemory;
        sum.deinit();
        sum = new_sum;
    }

    return sum;
}

// arctan(x) via Taylor series: sum_{n=0}^{depth-1} (-1)^n x^{2n+1} / (2n+1)
// Converges for |x| <= 1.
pub fn arctanSeries(x: VDR, depth: u32, allocator: Allocator) SeriesError!VDR {
    var sum = VDR.initZero(allocator) catch return SeriesError.OutOfMemory;
    errdefer sum.deinit();

    var x_sq = arith.mul(x, x, allocator) catch return SeriesError.OutOfMemory;
    defer x_sq.deinit();

    // power = x (tracks x^{2n+1})
    var power = x.clone(allocator) catch return SeriesError.OutOfMemory;
    defer power.deinit();

    var n: u32 = 0;
    while (n < depth) : (n += 1) {
        // term = (-1)^n * power / (2n+1)
        const denom_val: i64 = @intCast(@as(u64, 2) * @as(u64, n) + 1);
        var denom_vdr = VDR.init(allocator, denom_val, 1) catch return SeriesError.OutOfMemory;
        defer denom_vdr.deinit();

        var term = arith.div(power, denom_vdr, allocator) catch return SeriesError.OutOfMemory;
        defer term.deinit();

        if (n % 2 == 0) {
            const new_sum = arith.add(sum, term, allocator) catch return SeriesError.OutOfMemory;
            sum.deinit();
            sum = new_sum;
        } else {
            const new_sum = arith.sub(sum, term, allocator) catch return SeriesError.OutOfMemory;
            sum.deinit();
            sum = new_sum;
        }

        // power *= x^2
        if (n + 1 < depth) {
            const new_power = arith.mul(power, x_sq, allocator) catch return SeriesError.OutOfMemory;
            power.deinit();
            power = new_power;
        }
    }

    return sum;
}

// arctanh(x) = sum_{n=0}^{depth-1} x^{2n+1} / (2n+1)
// Used for ln via: ln(x) = 2 * arctanh((x-1)/(x+1))
// Converges for |x| < 1.
pub fn arctanhSeries(x: VDR, depth: u32, allocator: Allocator) SeriesError!VDR {
    var sum = VDR.initZero(allocator) catch return SeriesError.OutOfMemory;
    errdefer sum.deinit();

    var x_sq = arith.mul(x, x, allocator) catch return SeriesError.OutOfMemory;
    defer x_sq.deinit();

    var power = x.clone(allocator) catch return SeriesError.OutOfMemory;
    defer power.deinit();

    var n: u32 = 0;
    while (n < depth) : (n += 1) {
        const denom_val: i64 = @intCast(@as(u64, 2) * @as(u64, n) + 1);
        var denom_vdr = VDR.init(allocator, denom_val, 1) catch return SeriesError.OutOfMemory;
        defer denom_vdr.deinit();

        var term = arith.div(power, denom_vdr, allocator) catch return SeriesError.OutOfMemory;
        defer term.deinit();

        // All terms are positive in arctanh
        const new_sum = arith.add(sum, term, allocator) catch return SeriesError.OutOfMemory;
        sum.deinit();
        sum = new_sum;

        if (n + 1 < depth) {
            const new_power = arith.mul(power, x_sq, allocator) catch return SeriesError.OutOfMemory;
            power.deinit();
            power = new_power;
        }
    }

    return sum;
}

// ln(x) via argument reduction and arctanh series.
// Method: factor x = 2^k * r where r in [1, 2).
// ln(x) = k * ln(2) + ln(r)
// ln(r) = 2 * arctanh((r-1)/(r+1))  with |(r-1)/(r+1)| < 1/3
// ln(2) = 2 * arctanh(1/3) (computed inline at same depth)
//
// This is the fix from SUBC-2 Appendix O.
pub fn lnSeries(x: VDR, depth: u32, allocator: Allocator) SeriesError!VDR {
    // For rational x > 0: find k such that 2^k <= x < 2^{k+1}
    // Then r = x / 2^k, r in [1, 2)
    //
    // For simplicity, work with the fraction value of x
    var x_frac = x.toFraction(allocator) catch return SeriesError.OutOfMemory;
    defer x_frac.deinit();

    // x must be positive
    if (x_frac.num.sign == .negative or x_frac.num.isZero()) {
        return SeriesError.DivisionByZero; // ln(0) or ln(negative) undefined
    }

    // Find k: compare x to powers of 2
    // For exact computation: k = floor(log2(x))
    // We find k by comparing x_frac to 2^k fractions
    var k: i64 = 0;
    var two_k = try Fraction.init(allocator, 1, 1);
    defer two_k.deinit();
    var two_frac = try Fraction.init(allocator, 2, 1);
    defer two_frac.deinit();

    // Handle x >= 1
    if ((try Fraction.compare(x_frac, two_frac, allocator)) != .lt) {
        // x >= 2: keep dividing by 2
        while ((try Fraction.compare(x_frac, two_frac, allocator)) != .lt) {
            const new_two_k = try Fraction.mul(two_k, two_frac, allocator);
            two_k.deinit();
            two_k = new_two_k;
            k += 1;

            // Check x < 2^(k+1)
            var next_bound = try Fraction.mul(two_k, two_frac, allocator);
            defer next_bound.deinit();
            if ((try Fraction.compare(x_frac, next_bound, allocator)) == .lt) break;
        }
    } else {
        // x < 1: not needed for initial implementation
        // Handle x in (0, 1) by using ln(x) = -ln(1/x)
        var one_frac = try Fraction.init(allocator, 1, 1);
        defer one_frac.deinit();

        if ((try Fraction.compare(x_frac, one_frac, allocator)) == .lt) {
            // ln(x) = -ln(1/x)
            var inv_x = try arith.div(
                try VDR.initOne(allocator),
                x,
                allocator,
            );
            // Need to handle the temp VDR
            var one_vdr = try VDR.initOne(allocator);
            defer one_vdr.deinit();
            var inv = try arith.div(one_vdr, x, allocator);
            defer inv.deinit();

            inv_x.deinit();

            var ln_inv = try lnSeries(inv, depth, allocator);
            defer ln_inv.deinit();
            return arith.negateFn(ln_inv, allocator) catch return SeriesError.OutOfMemory;
        }
    }

    // r = x / 2^k
    var two_k_vdr = VDR.initFromFraction(allocator, two_k) catch return SeriesError.OutOfMemory;
    defer two_k_vdr.deinit();
    var r = arith.div(x, two_k_vdr, allocator) catch return SeriesError.OutOfMemory;
    defer r.deinit();

    // z = (r-1)/(r+1)
    var one_vdr = VDR.initOne(allocator) catch return SeriesError.OutOfMemory;
    defer one_vdr.deinit();
    var r_minus_1 = arith.sub(r, one_vdr, allocator) catch return SeriesError.OutOfMemory;
    defer r_minus_1.deinit();
    var r_plus_1 = arith.add(r, one_vdr, allocator) catch return SeriesError.OutOfMemory;
    defer r_plus_1.deinit();
    var z = arith.div(r_minus_1, r_plus_1, allocator) catch return SeriesError.OutOfMemory;
    defer z.deinit();

    // ln(r) = 2 * arctanh(z)
    var atanh_z = try arctanhSeries(z, depth, allocator);
    defer atanh_z.deinit();
    var two_vdr = VDR.init(allocator, 2, 1) catch return SeriesError.OutOfMemory;
    defer two_vdr.deinit();
    var ln_r = arith.mul(two_vdr, atanh_z, allocator) catch return SeriesError.OutOfMemory;
    defer ln_r.deinit();

    if (k == 0) {
        return ln_r.clone(allocator) catch return SeriesError.OutOfMemory;
    }

    // ln(2) = 2 * arctanh(1/3)
    var one_third = VDR.init(allocator, 1, 3) catch return SeriesError.OutOfMemory;
    defer one_third.deinit();
    var atanh_third = try arctanhSeries(one_third, depth, allocator);
    defer atanh_third.deinit();
    var ln2 = arith.mul(two_vdr, atanh_third, allocator) catch return SeriesError.OutOfMemory;
    defer ln2.deinit();

    // k * ln(2)
    var k_vdr = VDR.init(allocator, k, 1) catch return SeriesError.OutOfMemory;
    defer k_vdr.deinit();
    var k_ln2 = arith.mul(k_vdr, ln2, allocator) catch return SeriesError.OutOfMemory;
    defer k_ln2.deinit();

    // ln(x) = k * ln(2) + ln(r)
    return arith.add(k_ln2, ln_r, allocator) catch return SeriesError.OutOfMemory;
}

// pi via Machin's formula: pi = 16*arctan(1/5) - 4*arctan(1/239)
// Each arctan is computed to `terms` terms of its Taylor series.
pub fn piMachin(terms: u32, allocator: Allocator) SeriesError!VDR {
    var one_fifth = VDR.init(allocator, 1, 5) catch return SeriesError.OutOfMemory;
    defer one_fifth.deinit();
    var one_239 = VDR.init(allocator, 1, 239) catch return SeriesError.OutOfMemory;
    defer one_239.deinit();

    var atan_fifth = try arctanSeries(one_fifth, terms, allocator);
    defer atan_fifth.deinit();
    var atan_239 = try arctanSeries(one_239, terms, allocator);
    defer atan_239.deinit();

    // 16 * arctan(1/5)
    var sixteen = VDR.init(allocator, 16, 1) catch return SeriesError.OutOfMemory;
    defer sixteen.deinit();
    var term1 = arith.mul(sixteen, atan_fifth, allocator) catch return SeriesError.OutOfMemory;
    defer term1.deinit();

    // 4 * arctan(1/239)
    var four = VDR.init(allocator, 4, 1) catch return SeriesError.OutOfMemory;
    defer four.deinit();
    var term2 = arith.mul(four, atan_239, allocator) catch return SeriesError.OutOfMemory;
    defer term2.deinit();

    return arith.sub(term1, term2, allocator) catch return SeriesError.OutOfMemory;
}

// Tests

test "series: exp(1) close to e" {
    const allocator = std.testing.allocator;

    var one = try VDR.initOne(allocator);
    defer one.deinit();

    var e_val = try expSeries(one, 20, allocator);
    defer e_val.deinit();

    const f = try e_val.toFloat(allocator);
    try std.testing.expectApproxEqAbs(@as(f64, std.math.e), f, 1e-14);
}

test "series: sin(1/4)" {
    const allocator = std.testing.allocator;

    var x = try VDR.init(allocator, 1, 4);
    defer x.deinit();

    var s = try sinSeries(x, 16, allocator);
    defer s.deinit();

    const f = try s.toFloat(allocator);
    try std.testing.expectApproxEqAbs(@as(f64, @sin(0.25)), f, 1e-14);
}

test "series: cos(1/4)" {
    const allocator = std.testing.allocator;

    var x = try VDR.init(allocator, 1, 4);
    defer x.deinit();

    var c = try cosSeries(x, 16, allocator);
    defer c.deinit();

    const f = try c.toFloat(allocator);
    try std.testing.expectApproxEqAbs(@as(f64, @cos(0.25)), f, 1e-14);
}

test "series: sin^2 + cos^2 = 1" {
    const allocator = std.testing.allocator;

    var x = try VDR.init(allocator, 1, 3);
    defer x.deinit();

    var s = try sinSeries(x, 20, allocator);
    defer s.deinit();
    var c = try cosSeries(x, 20, allocator);
    defer c.deinit();

    var s2 = try arith.mul(s, s, allocator);
    defer s2.deinit();
    var c2 = try arith.mul(c, c, allocator);
    defer c2.deinit();
    var sum = try arith.add(s2, c2, allocator);
    defer sum.deinit();

    const f = try sum.toFloat(allocator);
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), f, 1e-12);
}

test "series: pi via Machin" {
    const allocator = std.testing.allocator;

    // 40 terms of arctan series gives several digits of pi
    var pi = try piMachin(40, allocator);
    defer pi.deinit();

    const f = try pi.toFloat(allocator);
    try std.testing.expectApproxEqAbs(@as(f64, std.math.pi), f, 1e-10);
}

test "series: ln(2) via arctanh" {
    const allocator = std.testing.allocator;

    var two = try VDR.init(allocator, 2, 1);
    defer two.deinit();

    var ln2 = try lnSeries(two, 30, allocator);
    defer ln2.deinit();

    const f = try ln2.toFloat(allocator);
    try std.testing.expectApproxEqAbs(@as(f64, std.math.ln2), f, 1e-10);
}

test "series: ln(1) = 0" {
    const allocator = std.testing.allocator;

    var one = try VDR.initOne(allocator);
    defer one.deinit();

    var ln1 = try lnSeries(one, 20, allocator);
    defer ln1.deinit();

    const f = try ln1.toFloat(allocator);
    try std.testing.expectApproxEqAbs(@as(f64, 0.0), f, 1e-15);
}

test "series: arctan(1) = pi/4" {
    const allocator = std.testing.allocator;

    var one = try VDR.initOne(allocator);
    defer one.deinit();

    var atan1 = try arctanSeries(one, 500, allocator);
    defer atan1.deinit();

    const f = try atan1.toFloat(allocator);
    try std.testing.expectApproxEqAbs(@as(f64, std.math.pi / 4.0), f, 0.01);
}
