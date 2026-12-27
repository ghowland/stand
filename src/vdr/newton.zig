// newton.zig
//
// Functional remainders: Newton iteration and series expansion.
// A functional remainder is a function pointer stored in the R slot
// that returns a VDR at any requested depth.
//
// Each depth produces a complete exact rational, not an approximation.
// Newton iteration gives quadratic convergence: digits double per step.

const std = @import("std");
const Allocator = std.mem.Allocator;
const bigint_mod = @import("../fraction/bigint.zig");
const BigInt = bigint_mod.BigInt;
const Sign = bigint_mod.Sign;
const fraction_mod = @import("../fraction/fraction.zig");
const Fraction = fraction_mod.Fraction;
const remainder_mod = @import("remainder.zig");
const Remainder = remainder_mod.Remainder;
const core_mod = @import("core.zig");
const VDR = core_mod.VDR;
const arith = @import("arith.zig");

pub const FnRemainderError = error{
    OutOfMemory,
    DivisionByZero,
    Overflow,
    ZeroDenominator,
    MaxDepthExceeded,
};

// Function type for Newton iteration step: x_{n+1} = step(x_n)
pub const NewtonStepFn = *const fn (x: VDR, allocator: Allocator) FnRemainderError!VDR;

// Function type for series term: term(n) returns the nth term
pub const SeriesTermFn = *const fn (n: u32, allocator: Allocator) FnRemainderError!VDR;

pub const FnRemainderKind = enum {
    newton,
    series,
};

// Functional remainder descriptor.  Stored alongside a VDR to enable
// lazy expansion at any depth.
pub const FnRemainder = struct {
    kind: FnRemainderKind,
    newton_step: ?NewtonStepFn = null,
    series_term: ?SeriesTermFn = null,
    initial_value: ?VDR = null, // Newton: starting approximation

    pub fn deinit(self: *FnRemainder) void {
        if (self.initial_value) |*iv| {
            iv.deinit();
        }
        self.initial_value = null;
    }
};

// Create a Newton functional remainder.
// step: the iteration function x_{n+1} = step(x_n)
// Returns a FnRemainder descriptor.  The caller stores it and calls
// expandNewton to get a VDR at any depth.
pub fn makeNewtonFn(step: NewtonStepFn) FnRemainder {
    return FnRemainder{
        .kind = .newton,
        .newton_step = step,
    };
}

// Create a Newton functional remainder with a custom initial value.
pub fn makeNewtonFnWithInit(step: NewtonStepFn, initial: VDR) FnRemainder {
    return FnRemainder{
        .kind = .newton,
        .newton_step = step,
        .initial_value = initial,
    };
}

// Create a series functional remainder.
// term: returns the nth partial sum term.
pub fn makeSeriesFn(term: SeriesTermFn) FnRemainder {
    return FnRemainder{
        .kind = .series,
        .series_term = term,
    };
}

// Expand a Newton iteration to the given depth.
// depth 0: returns the initial approximation.
// depth n: applies the step function n times.
pub fn expandNewton(fr: FnRemainder, depth: u32, allocator: Allocator) FnRemainderError!VDR {
    if (depth > 1000) return FnRemainderError.MaxDepthExceeded;

    const step_fn = fr.newton_step orelse return FnRemainderError.DivisionByZero;

    // Initial value: use stored initial or default to 1
    var current: VDR = undefined;
    if (fr.initial_value) |iv| {
        current = iv.clone(allocator) catch return FnRemainderError.OutOfMemory;
    } else {
        current = VDR.initOne(allocator) catch return FnRemainderError.OutOfMemory;
    }
    errdefer current.deinit();

    var i: u32 = 0;
    while (i < depth) : (i += 1) {
        const next = try step_fn(current, allocator);
        current.deinit();
        current = next;
    }

    return current;
}

// Expand a series to the given depth (number of terms).
// Returns the partial sum: sum_{n=0}^{depth-1} term(n).
pub fn expandSeries(fr: FnRemainder, depth: u32, allocator: Allocator) FnRemainderError!VDR {
    if (depth > 100000) return FnRemainderError.MaxDepthExceeded;

    const term_fn = fr.series_term orelse return FnRemainderError.DivisionByZero;

    var sum = VDR.initZero(allocator) catch return FnRemainderError.OutOfMemory;
    errdefer sum.deinit();

    var n: u32 = 0;
    while (n < depth) : (n += 1) {
        var term = try term_fn(n, allocator);
        defer term.deinit();

        const new_sum = arith.add(sum, term, allocator) catch return FnRemainderError.OutOfMemory;
        sum.deinit();
        sum = new_sum;
    }

    return sum;
}

// Resolve a functional remainder at the given depth.
// Dispatches to expandNewton or expandSeries based on kind.
pub fn resolve(fr: FnRemainder, depth: u32, allocator: Allocator) FnRemainderError!VDR {
    return switch (fr.kind) {
        .newton => expandNewton(fr, depth, allocator),
        .series => expandSeries(fr, depth, allocator),
    };
}

// Tests

// Newton step for sqrt(2): x_{n+1} = (x + 2/x) / 2
fn sqrtTwoStep(x: VDR, allocator: Allocator) FnRemainderError!VDR {
    // 2/x
    var two = VDR.init(allocator, 2, 1) catch return FnRemainderError.OutOfMemory;
    defer two.deinit();
    var two_over_x = arith.div(two, x, allocator) catch return FnRemainderError.OutOfMemory;
    defer two_over_x.deinit();

    // x + 2/x
    var sum = arith.add(x, two_over_x, allocator) catch return FnRemainderError.OutOfMemory;
    defer sum.deinit();

    // (x + 2/x) / 2
    var half = VDR.init(allocator, 2, 1) catch return FnRemainderError.OutOfMemory;
    defer half.deinit();
    return arith.div(sum, half, allocator) catch return FnRemainderError.OutOfMemory;
}

test "newton: sqrt(2) convergence" {
    const allocator = std.testing.allocator;

    const fr = makeNewtonFn(sqrtTwoStep);

    // Depth 0: initial value = 1
    var v0 = try resolve(fr, 0, allocator);
    defer v0.deinit();
    const f0 = try v0.toFloat(allocator);
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), f0, 1e-10);

    // Depth 1: (1 + 2/1) / 2 = 3/2 = 1.5
    var v1 = try resolve(fr, 1, allocator);
    defer v1.deinit();
    const f1 = try v1.toFloat(allocator);
    try std.testing.expectApproxEqAbs(@as(f64, 1.5), f1, 1e-10);

    // Depth 5: should be very close to sqrt(2)
    var v5 = try resolve(fr, 5, allocator);
    defer v5.deinit();
    const f5 = try v5.toFloat(allocator);
    try std.testing.expectApproxEqAbs(@as(f64, std.math.sqrt2), f5, 1e-15);

    // Verify exactness: v5^2 should be very close to 2
    var v5_sq = try arith.mul(v5, v5, allocator);
    defer v5_sq.deinit();
    var frac_sq = try v5_sq.toFraction(allocator);
    defer frac_sq.deinit();
    var two_frac = try Fraction.init(allocator, 2, 1);
    defer two_frac.deinit();
    // The residual v5^2 - 2 is an exact rational we can inspect
    var residual = try Fraction.sub(frac_sq, two_frac, allocator);
    defer residual.deinit();
    const residual_f = residual.toFloat();
    // After 5 Newton steps, residual should be tiny
    try std.testing.expect(@abs(residual_f) < 1e-15);
}

// Series term for Leibniz pi/4: (-1)^n / (2n+1)
fn leibnizTerm(n: u32, allocator: Allocator) FnRemainderError!VDR {
    const sign: i64 = if (n % 2 == 0) 1 else -1;
    const denom: i64 = @as(i64, @intCast(2 * @as(u64, n) + 1));
    return VDR.init(allocator, sign, denom) catch return FnRemainderError.OutOfMemory;
}

test "newton: Leibniz series partial sum" {
    const allocator = std.testing.allocator;

    const fr = makeSeriesFn(leibnizTerm);

    // 1000 terms: pi/4 ≈ 0.7853981...  (slow convergence)
    var v = try resolve(fr, 1000, allocator);
    defer v.deinit();
    const f = try v.toFloat(allocator);
    // Leibniz converges slowly, ~3 digits at 1000 terms
    try std.testing.expectApproxEqAbs(@as(f64, std.math.pi / 4.0), f, 0.001);
}

test "newton: depth 0 returns initial" {
    const allocator = std.testing.allocator;

    const fr = makeNewtonFn(sqrtTwoStep);
    var v = try resolve(fr, 0, allocator);
    defer v.deinit();
    // Default initial is 1
    var f = try v.toFraction(allocator);
    defer f.deinit();
    try std.testing.expectEqual(@as(i64, 1), try f.toI64());
}

test "newton: custom initial value" {
    const allocator = std.testing.allocator;

    const init_val = try VDR.init(allocator, 3, 2);
    var fr = makeNewtonFnWithInit(sqrtTwoStep, init_val);
    defer fr.deinit();

    // Depth 0: returns 3/2
    var v = try resolve(fr, 0, allocator);
    defer v.deinit();
    const f = try v.toFloat(allocator);
    try std.testing.expectApproxEqAbs(@as(f64, 1.5), f, 1e-10);

    // Depth 3 from better initial should converge faster
    var v3 = try resolve(fr, 3, allocator);
    defer v3.deinit();
    const f3 = try v3.toFloat(allocator);
    try std.testing.expectApproxEqAbs(@as(f64, std.math.sqrt2), f3, 1e-15);
}
