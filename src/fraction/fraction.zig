// fraction.zig
//
// Arbitrary-precision rational fraction.  Numerator and denominator are BigInts.
// Auto-reduces on construction.  Denominator is always positive.
// Every function returns errors.  No catch.

const std = @import("std");
const Allocator = std.mem.Allocator;
const bigint_mod = @import("bigint.zig");
const BigInt = bigint_mod.BigInt;
const BigIntError = bigint_mod.BigIntError;
const Sign = bigint_mod.Sign;

pub const FractionError = error{
    DivisionByZero,
    Overflow,
    OutOfMemory,
    NotAnInteger,
};

pub const Fraction = struct {
    num: BigInt,
    den: BigInt,
    allocator: Allocator,

    // -- Construction --

    // Create a fraction from two i64 values.  Denominator must not be zero.
    // Auto-reduces and enforces positive denominator.
    pub fn init(allocator: Allocator, num: i64, den: i64) FractionError!Fraction {
        if (den == 0) return FractionError.DivisionByZero;

        var n = BigInt.init(allocator, num) catch return FractionError.OutOfMemory;
        errdefer n.deinit();
        var d = BigInt.init(allocator, den) catch return FractionError.OutOfMemory;
        errdefer d.deinit();

        var result = Fraction{
            .num = n,
            .den = d,
            .allocator = allocator,
        };
        try result.enforcePositiveDen();
        try result.reduce();
        return result;
    }

    // Create a fraction from two BigInts.  Takes ownership of both.
    // Denominator must not be zero.  Auto-reduces and enforces positive denominator.
    pub fn initFromBigInt(allocator: Allocator, num: BigInt, den: BigInt) FractionError!Fraction {
        if (den.isZero()) return FractionError.DivisionByZero;

        var result = Fraction{
            .num = num,
            .den = den,
            .allocator = allocator,
        };
        try result.enforcePositiveDen();
        try result.reduce();
        return result;
    }

    pub fn initZero(allocator: Allocator) FractionError!Fraction {
        return init(allocator, 0, 1);
    }

    pub fn initOne(allocator: Allocator) FractionError!Fraction {
        return init(allocator, 1, 1);
    }

    pub fn deinit(self: *Fraction) void {
        self.num.deinit();
        self.den.deinit();
    }

    pub fn clone(self: Fraction, allocator: Allocator) FractionError!Fraction {
        var n = self.num.clone(allocator) catch return FractionError.OutOfMemory;
        errdefer n.deinit();
        const d = self.den.clone(allocator) catch return FractionError.OutOfMemory;
        return Fraction{
            .num = n,
            .den = d,
            .allocator = allocator,
        };
    }

    // -- Reduction --

    // Divide num and den by their GCD.  Called by init and all arithmetic operations.
    fn reduce(self: *Fraction) FractionError!void {
        if (self.num.isZero()) {
            // 0/N -> 0/1
            self.den.deinit();
            self.den = BigInt.initOne(self.allocator) catch return FractionError.OutOfMemory;
            return;
        }

        var g = BigInt.gcd(self.num, self.den, self.allocator) catch return FractionError.OutOfMemory;
        defer g.deinit();

        // If gcd is 1, nothing to do
        if (g.limbs.len == 1 and g.limbs[0] == 1) return;

        // num = num / g
        var dm_num = BigInt.divmod(self.num, g, self.allocator) catch return FractionError.OutOfMemory;
        dm_num.remainder.deinit();

        // den = den / g
        var dm_den = BigInt.divmod(self.den, g, self.allocator) catch {
            dm_num.quotient.deinit();
            return FractionError.OutOfMemory;
        };
        dm_den.remainder.deinit();

        self.num.deinit();
        self.num = dm_num.quotient;

        self.den.deinit();
        self.den = dm_den.quotient;
    }

    // If den is negative, negate both num and den.
    fn enforcePositiveDen(self: *Fraction) FractionError!void {
        if (self.den.sign == .negative) {
            var neg_num = self.num.negate(self.allocator) catch return FractionError.OutOfMemory;
            const neg_den = self.den.negate(self.allocator) catch {
                neg_num.deinit();
                return FractionError.OutOfMemory;
            };
            self.num.deinit();
            self.den.deinit();
            self.num = neg_num;
            self.den = neg_den;
        }
    }

    // -- Arithmetic --

    // a/b + c/d = (a*d + c*b) / (b*d)
    pub fn add(a: Fraction, b: Fraction, allocator: Allocator) FractionError!Fraction {
        // a.num * b.den
        var ad = BigInt.mul(a.num, b.den, allocator) catch return FractionError.OutOfMemory;
        defer ad.deinit();
        // b.num * a.den
        var cb = BigInt.mul(b.num, a.den, allocator) catch return FractionError.OutOfMemory;
        defer cb.deinit();
        // numerator = ad + cb
        var new_num = BigInt.add(ad, cb, allocator) catch return FractionError.OutOfMemory;
        errdefer new_num.deinit();
        // denominator = a.den * b.den
        const new_den = BigInt.mul(a.den, b.den, allocator) catch return FractionError.OutOfMemory;

        return initFromBigInt(allocator, new_num, new_den);
    }

    // a/b - c/d = (a*d - c*b) / (b*d)
    pub fn sub(a: Fraction, b: Fraction, allocator: Allocator) FractionError!Fraction {
        var ad = BigInt.mul(a.num, b.den, allocator) catch return FractionError.OutOfMemory;
        defer ad.deinit();
        var cb = BigInt.mul(b.num, a.den, allocator) catch return FractionError.OutOfMemory;
        defer cb.deinit();
        var new_num = BigInt.sub(ad, cb, allocator) catch return FractionError.OutOfMemory;
        errdefer new_num.deinit();
        const new_den = BigInt.mul(a.den, b.den, allocator) catch return FractionError.OutOfMemory;

        return initFromBigInt(allocator, new_num, new_den);
    }

    // (a/b) * (c/d) = (a*c) / (b*d)
    pub fn mul(a: Fraction, b: Fraction, allocator: Allocator) FractionError!Fraction {
        var new_num = BigInt.mul(a.num, b.num, allocator) catch return FractionError.OutOfMemory;
        errdefer new_num.deinit();
        const new_den = BigInt.mul(a.den, b.den, allocator) catch return FractionError.OutOfMemory;

        return initFromBigInt(allocator, new_num, new_den);
    }

    // (a/b) / (c/d) = (a*d) / (b*c).  Error if c is zero.
    pub fn div(a: Fraction, b: Fraction, allocator: Allocator) FractionError!Fraction {
        if (b.num.isZero()) return FractionError.DivisionByZero;

        var new_num = BigInt.mul(a.num, b.den, allocator) catch return FractionError.OutOfMemory;
        errdefer new_num.deinit();
        const new_den = BigInt.mul(a.den, b.num, allocator) catch return FractionError.OutOfMemory;

        return initFromBigInt(allocator, new_num, new_den);
    }

    pub fn negateFn(self: Fraction, allocator: Allocator) FractionError!Fraction {
        var neg_num = self.num.negate(allocator) catch return FractionError.OutOfMemory;
        errdefer neg_num.deinit();
        const den_copy = self.den.clone(allocator) catch return FractionError.OutOfMemory;

        return Fraction{
            .num = neg_num,
            .den = den_copy,
            .allocator = allocator,
        };
    }

    pub fn absValue(self: Fraction, allocator: Allocator) FractionError!Fraction {
        var abs_num = self.num.absValue(allocator) catch return FractionError.OutOfMemory;
        errdefer abs_num.deinit();
        const den_copy = self.den.clone(allocator) catch return FractionError.OutOfMemory;

        return Fraction{
            .num = abs_num,
            .den = den_copy,
            .allocator = allocator,
        };
    }

    // -- Comparison --

    // Compare by cross-multiplying: a/b vs c/d is a*d vs c*b.
    // Requires allocation for the products.
    pub fn compare(a: Fraction, b: Fraction, allocator: Allocator) FractionError!std.math.Order {
        // a.num * b.den
        var lhs = BigInt.mul(a.num, b.den, allocator) catch return FractionError.OutOfMemory;
        defer lhs.deinit();
        // b.num * a.den
        var rhs = BigInt.mul(b.num, a.den, allocator) catch return FractionError.OutOfMemory;
        defer rhs.deinit();

        return BigInt.compare(lhs, rhs);
    }

    pub fn eql(a: Fraction, b: Fraction, allocator: Allocator) FractionError!bool {
        const ord = try compare(a, b, allocator);
        return ord == .eq;
    }

    pub fn isZero(self: Fraction) bool {
        return self.num.isZero();
    }

    // -- Conversion --

    // Lossy conversion to f64.  The loss belongs to float, not to Fraction.
    pub fn toFloat(self: Fraction) f64 {
        // For single-limb values, convert directly
        const num_i64 = self.num.toI64() catch {
            // Multi-limb: approximate by converting top limbs
            return toFloatMultiLimb(self);
        };
        const den_u64 = self.den.toU64() catch {
            return toFloatMultiLimb(self);
        };
        return @as(f64, @floatFromInt(num_i64)) / @as(f64, @floatFromInt(den_u64));
    }

    fn toFloatMultiLimb(self: Fraction) f64 {
        // Approximate: take the ratio of the top limbs, adjusted by limb count difference
        const num_eff = BigInt.effectiveLen(self.num.limbs);
        const den_eff = BigInt.effectiveLen(self.den.limbs);

        if (num_eff == 0) return 0.0;
        if (den_eff == 0) return std.math.inf(f64); // Should not happen (den != 0)

        // Use top 2 limbs of each for approximation
        var num_f: f64 = 0;
        if (num_eff >= 2) {
            num_f = @as(f64, @floatFromInt(self.num.limbs[num_eff - 1])) * @as(f64, @floatFromInt(@as(u64, 1) << 63)) * 2.0 + @as(f64, @floatFromInt(self.num.limbs[num_eff - 2]));
        } else {
            num_f = @as(f64, @floatFromInt(self.num.limbs[num_eff - 1]));
        }

        var den_f: f64 = 0;
        if (den_eff >= 2) {
            den_f = @as(f64, @floatFromInt(self.den.limbs[den_eff - 1])) * @as(f64, @floatFromInt(@as(u64, 1) << 63)) * 2.0 + @as(f64, @floatFromInt(self.den.limbs[den_eff - 2]));
        } else {
            den_f = @as(f64, @floatFromInt(self.den.limbs[den_eff - 1]));
        }

        // Adjust for limb count difference
        const limb_diff: i64 = @as(i64, @intCast(num_eff)) - @as(i64, @intCast(den_eff));
        const sign_f: f64 = if (self.num.sign == .negative) -1.0 else 1.0;

        return sign_f * (num_f / den_f) * std.math.pow(f64, @as(f64, @floatFromInt(@as(u64, 1) << 63)) * 2.0, @floatFromInt(limb_diff));
    }

    // Convert to i64.  Error if not an integer or does not fit.
    pub fn toI64(self: Fraction) FractionError!i64 {
        // Must be integer: den == 1
        if (!(self.den.limbs.len == 1 and self.den.limbs[0] == 1)) {
            return FractionError.NotAnInteger;
        }
        return self.num.toI64() catch FractionError.Overflow;
    }
};

// Tests

test "Fraction: basic construction" {
    const allocator = std.testing.allocator;

    // 1/2
    var half = try Fraction.init(allocator, 1, 2);
    defer half.deinit();
    try std.testing.expectEqual(@as(i64, 1), try half.num.toI64());
    try std.testing.expectEqual(@as(u64, 2), try half.den.toU64());

    // 2/4 reduces to 1/2
    var two_fourths = try Fraction.init(allocator, 2, 4);
    defer two_fourths.deinit();
    try std.testing.expect(try Fraction.eql(half, two_fourths, allocator));

    // -1/2 from negative denominator: 1/-2 becomes -1/2
    var neg_half = try Fraction.init(allocator, 1, -2);
    defer neg_half.deinit();
    try std.testing.expect(neg_half.num.sign == .negative);
    try std.testing.expect(neg_half.den.sign == .positive);

    // Zero
    var zero = try Fraction.initZero(allocator);
    defer zero.deinit();
    try std.testing.expect(zero.isZero());

    // Division by zero error
    const result = Fraction.init(allocator, 1, 0);
    try std.testing.expectError(FractionError.DivisionByZero, result);
}

test "Fraction: 1/3 + 1/3 + 1/3 == 1" {
    const allocator = std.testing.allocator;

    var third = try Fraction.init(allocator, 1, 3);
    defer third.deinit();

    var two_thirds = try Fraction.add(third, third, allocator);
    defer two_thirds.deinit();

    var one = try Fraction.add(two_thirds, third, allocator);
    defer one.deinit();

    var expected = try Fraction.initOne(allocator);
    defer expected.deinit();

    try std.testing.expect(try Fraction.eql(one, expected, allocator));
}

test "Fraction: (1/7 + 1/13) * 91 == 14" {
    const allocator = std.testing.allocator;

    var a = try Fraction.init(allocator, 1, 7);
    defer a.deinit();
    var b = try Fraction.init(allocator, 1, 13);
    defer b.deinit();

    var sum = try Fraction.add(a, b, allocator);
    defer sum.deinit();

    var ninety_one = try Fraction.init(allocator, 91, 1);
    defer ninety_one.deinit();

    var product = try Fraction.mul(sum, ninety_one, allocator);
    defer product.deinit();

    var expected = try Fraction.init(allocator, 14, 1);
    defer expected.deinit();

    try std.testing.expect(try Fraction.eql(product, expected, allocator));
}

test "Fraction: harmonic(10) == 7381/2520" {
    const allocator = std.testing.allocator;

    // H(10) = 1 + 1/2 + 1/3 + ... + 1/10
    var sum = try Fraction.init(allocator, 0, 1);
    defer sum.deinit();

    var i: i64 = 1;
    while (i <= 10) : (i += 1) {
        var term = try Fraction.init(allocator, 1, i);
        defer term.deinit();
        const new_sum = try Fraction.add(sum, term, allocator);
        sum.deinit();
        sum = new_sum;
    }

    var expected = try Fraction.init(allocator, 7381, 2520);
    defer expected.deinit();

    try std.testing.expect(try Fraction.eql(sum, expected, allocator));
}

test "Fraction: subtraction" {
    const allocator = std.testing.allocator;

    // 1/2 - 1/3 = 1/6
    var a = try Fraction.init(allocator, 1, 2);
    defer a.deinit();
    var b = try Fraction.init(allocator, 1, 3);
    defer b.deinit();
    var diff = try Fraction.sub(a, b, allocator);
    defer diff.deinit();
    var expected = try Fraction.init(allocator, 1, 6);
    defer expected.deinit();
    try std.testing.expect(try Fraction.eql(diff, expected, allocator));

    // 1/3 - 1/2 = -1/6
    var diff2 = try Fraction.sub(b, a, allocator);
    defer diff2.deinit();
    var expected2 = try Fraction.init(allocator, -1, 6);
    defer expected2.deinit();
    try std.testing.expect(try Fraction.eql(diff2, expected2, allocator));
}

test "Fraction: division" {
    const allocator = std.testing.allocator;

    // (2/3) / (4/5) = 10/12 = 5/6
    var a = try Fraction.init(allocator, 2, 3);
    defer a.deinit();
    var b = try Fraction.init(allocator, 4, 5);
    defer b.deinit();
    var result = try Fraction.div(a, b, allocator);
    defer result.deinit();
    var expected = try Fraction.init(allocator, 5, 6);
    defer expected.deinit();
    try std.testing.expect(try Fraction.eql(result, expected, allocator));

    // Division by zero
    var zero = try Fraction.initZero(allocator);
    defer zero.deinit();
    const err_result = Fraction.div(a, zero, allocator);
    try std.testing.expectError(FractionError.DivisionByZero, err_result);
}

test "Fraction: comparison" {
    const allocator = std.testing.allocator;

    var a = try Fraction.init(allocator, 1, 3);
    defer a.deinit();
    var b = try Fraction.init(allocator, 1, 2);
    defer b.deinit();

    try std.testing.expectEqual(std.math.Order.lt, try Fraction.compare(a, b, allocator));
    try std.testing.expectEqual(std.math.Order.gt, try Fraction.compare(b, a, allocator));
    try std.testing.expect(!try Fraction.eql(a, b, allocator));

    // 2/4 == 1/2
    var c = try Fraction.init(allocator, 2, 4);
    defer c.deinit();
    try std.testing.expect(try Fraction.eql(b, c, allocator));
}

test "Fraction: negate and absValue" {
    const allocator = std.testing.allocator;

    var a = try Fraction.init(allocator, 3, 7);
    defer a.deinit();
    var neg = try a.negateFn(allocator);
    defer neg.deinit();

    var expected_neg = try Fraction.init(allocator, -3, 7);
    defer expected_neg.deinit();
    try std.testing.expect(try Fraction.eql(neg, expected_neg, allocator));

    var abs_val = try neg.absValue(allocator);
    defer abs_val.deinit();
    try std.testing.expect(try Fraction.eql(abs_val, a, allocator));
}

test "Fraction: toFloat" {
    const allocator = std.testing.allocator;

    var half = try Fraction.init(allocator, 1, 2);
    defer half.deinit();
    try std.testing.expectApproxEqAbs(@as(f64, 0.5), half.toFloat(), 1e-15);

    var third = try Fraction.init(allocator, 1, 3);
    defer third.deinit();
    try std.testing.expectApproxEqAbs(@as(f64, 1.0 / 3.0), third.toFloat(), 1e-15);
}

test "Fraction: toI64" {
    const allocator = std.testing.allocator;

    var five = try Fraction.init(allocator, 5, 1);
    defer five.deinit();
    try std.testing.expectEqual(@as(i64, 5), try five.toI64());

    // Non-integer returns error
    var half = try Fraction.init(allocator, 1, 2);
    defer half.deinit();
    try std.testing.expectError(FractionError.NotAnInteger, half.toI64());
}

test "Fraction: clone independence" {
    const allocator = std.testing.allocator;

    var a = try Fraction.init(allocator, 3, 7);
    defer a.deinit();
    var b = try a.clone(allocator);
    defer b.deinit();
    try std.testing.expect(try Fraction.eql(a, b, allocator));
    try std.testing.expect(a.num.limbs.ptr != b.num.limbs.ptr);
}

test "Fraction: 200-operation return to origin" {
    const allocator = std.testing.allocator;

    var x = try Fraction.init(allocator, 1, 7);
    defer x.deinit();

    var step = try Fraction.init(allocator, 1, 13);
    defer step.deinit();

    // Add 100 times
    var i: i32 = 0;
    while (i < 100) : (i += 1) {
        const new_x = try Fraction.add(x, step, allocator);
        x.deinit();
        x = new_x;
    }

    // Subtract 100 times
    i = 0;
    while (i < 100) : (i += 1) {
        const new_x = try Fraction.sub(x, step, allocator);
        x.deinit();
        x = new_x;
    }

    var expected = try Fraction.init(allocator, 1, 7);
    defer expected.deinit();
    try std.testing.expect(try Fraction.eql(x, expected, allocator));
}
