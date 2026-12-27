// arith.zig
//
// VDR arithmetic: add, sub, mul, div, negate, absValue, compare, eql.
// All operations return new VDR objects.  Caller owns the result.

const std = @import("std");
const Allocator = std.mem.Allocator;
const bigint_mod = @import("../fraction/bigint.zig");
const BigInt = bigint_mod.BigInt;
const Sign = bigint_mod.Sign;
const fraction_mod = @import("../fraction/fraction.zig");
const Fraction = fraction_mod.Fraction;
const remainder_mod = @import("remainder.zig");
const Remainder = remainder_mod.Remainder;
const VDRStorage = remainder_mod.VDRStorage;
const core_mod = @import("core.zig");
const VDR = core_mod.VDR;
const VDRError = core_mod.VDRError;

// Add two VDR objects.  Returns a new VDR.
// For closed objects: (V1*D2 + V2*D1) / (D1*D2), remainder zero.
// For active objects: same numerator formula, remainders combined via lift.
pub fn add(a: VDR, b: VDR, allocator: Allocator) VDRError!VDR {
    // new_d = a.d * b.d
    var new_d = BigInt.mul(a.d, b.d, allocator) catch return VDRError.OutOfMemory;
    errdefer new_d.deinit();

    // new_v = a.v * b.d + b.v * a.d
    var v1d2 = BigInt.mul(a.v, b.d, allocator) catch return VDRError.OutOfMemory;
    defer v1d2.deinit();
    var v2d1 = BigInt.mul(b.v, a.d, allocator) catch return VDRError.OutOfMemory;
    defer v2d1.deinit();
    var new_v = BigInt.add(v1d2, v2d1, allocator) catch return VDRError.OutOfMemory;
    errdefer new_v.deinit();

    // Combine remainders: lift each into the new frame
    // R_new = lift(a.R, b.d) + lift(b.R, a.d)
    const new_r = try combineRemainderAdd(a.r, b.r, a.d, b.d, allocator);

    return VDR{
        .v = new_v,
        .d = new_d,
        .r = new_r,
        .allocator = allocator,
    };
}

// Subtract: a - b.
pub fn sub(a: VDR, b: VDR, allocator: Allocator) VDRError!VDR {
    var neg_b = try negateFn(b, allocator);
    defer neg_b.deinit();
    return add(a, neg_b, allocator);
}

// Multiply two VDR objects.
// For closed: (V1*V2) / (D1*D2), remainder zero.
// For active: distributes cross-terms into remainder.
//   V_new = V1 * V2
//   D_new = D1 * D2
//   R_new = V1*R2 + V2*R1 + R1*R2 (each term properly lifted/combined)
// For the initial implementation, cross-terms R1*R2 for composite remainders
// are flattened to atomic form.
pub fn mul(a: VDR, b: VDR, allocator: Allocator) VDRError!VDR {
    // Both closed: simple rational multiplication
    if (a.isClosed() and b.isClosed()) {
        var new_v = BigInt.mul(a.v, b.v, allocator) catch return VDRError.OutOfMemory;
        errdefer new_v.deinit();
        var new_d = BigInt.mul(a.d, b.d, allocator) catch return VDRError.OutOfMemory;
        errdefer new_d.deinit();
        const new_r = Remainder.initZero(allocator) catch return VDRError.OutOfMemory;

        return VDR{
            .v = new_v,
            .d = new_d,
            .r = new_r,
            .allocator = allocator,
        };
    }

    // Active multiplication: distribute
    // Result D = D1 * D2
    var new_d = BigInt.mul(a.d, b.d, allocator) catch return VDRError.OutOfMemory;
    errdefer new_d.deinit();

    // Result V = V1 * V2
    var new_v = BigInt.mul(a.v, b.v, allocator) catch return VDRError.OutOfMemory;
    errdefer new_v.deinit();

    // Cross-terms for remainder:
    // term1 = V1 * R2 (lifted into D1*D2 frame)
    // term2 = V2 * R1 (lifted into D1*D2 frame)
    // term3 = R1 * R2 (the full cross product, flattened)

    var r_total = Remainder.initZero(allocator) catch return VDRError.OutOfMemory;
    errdefer {
        deinitRemainderDeep(&r_total);
    }

    // term1: V1 * R2.base (atomic part), lifted by D1
    // In the product frame D1*D2, R2 was in frame D2.
    // lift(R2, D1) puts it in frame D1*D2.
    // Then multiply by V1.
    if (!a.v.isZero() and !b.r.isZero()) {
        var r2_flat = try flattenRemainderValue(b.r, b.d, allocator);
        defer r2_flat.deinit();
        // V1 * R2_flat, in frame D2
        var v1_r2 = BigInt.mul(a.v, r2_flat, allocator) catch return VDRError.OutOfMemory;
        defer v1_r2.deinit();
        // Lift into D1*D2 frame: multiply by D1
        var v1_r2_lifted = BigInt.mul(v1_r2, a.d, allocator) catch return VDRError.OutOfMemory;
        defer v1_r2_lifted.deinit();

        var old_base = r_total.base;
        r_total.base = BigInt.add(r_total.base, v1_r2_lifted, allocator) catch return VDRError.OutOfMemory;
        old_base.deinit();
    }

    // term2: V2 * R1.base (atomic part), lifted by D2
    if (!b.v.isZero() and !a.r.isZero()) {
        var r1_flat = try flattenRemainderValue(a.r, a.d, allocator);
        defer r1_flat.deinit();
        var v2_r1 = BigInt.mul(b.v, r1_flat, allocator) catch return VDRError.OutOfMemory;
        defer v2_r1.deinit();
        var v2_r1_lifted = BigInt.mul(v2_r1, b.d, allocator) catch return VDRError.OutOfMemory;
        defer v2_r1_lifted.deinit();

        var old_base = r_total.base;
        r_total.base = BigInt.add(r_total.base, v2_r1_lifted, allocator) catch return VDRError.OutOfMemory;
        old_base.deinit();
    }

    // term3: R1 * R2 — flatten both and multiply
    if (!a.r.isZero() and !b.r.isZero()) {
        var r1_flat = try flattenRemainderValue(a.r, a.d, allocator);
        defer r1_flat.deinit();
        var r2_flat = try flattenRemainderValue(b.r, b.d, allocator);
        defer r2_flat.deinit();
        var r1r2 = BigInt.mul(r1_flat, r2_flat, allocator) catch return VDRError.OutOfMemory;
        defer r1r2.deinit();

        var old_base = r_total.base;
        r_total.base = BigInt.add(r_total.base, r1r2, allocator) catch return VDRError.OutOfMemory;
        old_base.deinit();
    }

    return VDR{
        .v = new_v,
        .d = new_d,
        .r = r_total,
        .allocator = allocator,
    };
}

// Divide: a / b.  Error if b is zero.
// For closed objects: (V1*D2) / (D1*V2).
// For active divisor: v1 compromise — project divisor to scalar, invert, multiply.
// The divisor's remainder structure is lost.
pub fn div(a: VDR, b: VDR, allocator: Allocator) VDRError!VDR {
    // Check divisor is not zero
    if (b.isValueZero()) return VDRError.DivisionByZero;

    if (b.isClosed()) {
        // Closed divisor: exact
        // (V1/D1) / (V2/D2) = (V1*D2) / (D1*V2)
        var new_v = BigInt.mul(a.v, b.d, allocator) catch return VDRError.OutOfMemory;
        errdefer new_v.deinit();
        var new_d = BigInt.mul(a.d, b.v, allocator) catch return VDRError.OutOfMemory;
        errdefer new_d.deinit();

        // Carry remainder: lift a.R by D2/V2 ratio
        // For closed divisor, the remainder transforms:
        // R_new = R_a * D2 (in frame D1 * V2)
        var new_r: Remainder = undefined;
        if (a.r.isZero()) {
            new_r = Remainder.initZero(allocator) catch return VDRError.OutOfMemory;
        } else {
            new_r = a.r.liftBase(b.d, allocator) catch return VDRError.OutOfMemory;
        }

        return VDR{
            .v = new_v,
            .d = new_d,
            .r = new_r,
            .allocator = allocator,
        };
    }

    // Active divisor: v1 compromise
    // Project b to scalar fraction, invert, multiply
    var b_frac = try b.toFraction(allocator);
    defer b_frac.deinit();

    // Create closed VDR from inverted fraction: den/num
    var inv_v = b_frac.den.clone(allocator) catch return VDRError.OutOfMemory;
    errdefer inv_v.deinit();
    var inv_d = b_frac.num.clone(allocator) catch return VDRError.OutOfMemory;
    errdefer inv_d.deinit();
    const inv_r = Remainder.initZero(allocator) catch return VDRError.OutOfMemory;

    var inv_b = VDR{
        .v = inv_v,
        .d = inv_d,
        .r = inv_r,
        .allocator = allocator,
    };
    defer inv_b.deinit();

    return mul(a, inv_b, allocator);
}

// Negate a VDR: [-V, D, -R].
pub fn negateFn(self: VDR, allocator: Allocator) VDRError!VDR {
    var neg_v = self.v.negate(allocator) catch return VDRError.OutOfMemory;
    errdefer neg_v.deinit();
    var d_copy = self.d.clone(allocator) catch return VDRError.OutOfMemory;
    errdefer d_copy.deinit();
    const neg_r = try negateRemainder(self.r, allocator);

    return VDR{
        .v = neg_v,
        .d = d_copy,
        .r = neg_r,
        .allocator = allocator,
    };
}

// Absolute value.
pub fn absValue(self: VDR, allocator: Allocator) VDRError!VDR {
    var f = try self.toFraction(allocator);
    defer f.deinit();

    // If value is negative, negate
    var zero_bi = BigInt.initZero(allocator) catch return VDRError.OutOfMemory;
    defer zero_bi.deinit();

    if (f.num.sign == .negative) {
        return negateFn(self, allocator);
    } else {
        return self.clone(allocator);
    }
}

// Compare two VDR objects by value.  Projects both to fractions.
pub fn compare(a: VDR, b: VDR, allocator: Allocator) VDRError!std.math.Order {
    var fa = try a.toFraction(allocator);
    defer fa.deinit();
    var fb = try b.toFraction(allocator);
    defer fb.deinit();
    return Fraction.compare(fa, fb, allocator) catch return VDRError.OutOfMemory;
}

// Value equality after projection.
pub fn eql(a: VDR, b: VDR, allocator: Allocator) VDRError!bool {
    const ord = try compare(a, b, allocator);
    return ord == .eq;
}

// -- Internal helpers --

// Combine two remainders for addition: lift(a.R, b.D) + lift(b.R, a.D).
fn combineRemainderAdd(r_a: Remainder, r_b: Remainder, d_a: BigInt, d_b: BigInt, allocator: Allocator) VDRError!Remainder {
    if (r_a.isZero() and r_b.isZero()) {
        return Remainder.initZero(allocator) catch return VDRError.OutOfMemory;
    }

    // lift(r_a, d_b) + lift(r_b, d_a)
    // For atomic remainders, this is r_a.base * d_b + r_b.base * d_a
    var lifted_a_base = BigInt.mul(r_a.base, d_b, allocator) catch return VDRError.OutOfMemory;
    defer lifted_a_base.deinit();
    var lifted_b_base = BigInt.mul(r_b.base, d_a, allocator) catch return VDRError.OutOfMemory;
    defer lifted_b_base.deinit();
    var combined_base = BigInt.add(lifted_a_base, lifted_b_base, allocator) catch return VDRError.OutOfMemory;
    errdefer combined_base.deinit();

    // Combine children: lift each child set into the new frame
    const total_children = r_a.children.len + r_b.children.len;
    var new_children: []VDRStorage = &.{};

    if (total_children > 0) {
        new_children = allocator.alloc(VDRStorage, total_children) catch return VDRError.OutOfMemory;
        errdefer allocator.free(new_children);

        // Lift a's children by d_b: each child VDR gets V scaled by d_b
        for (r_a.children, 0..) |*src, i| {
            const src_vdr = VDR.storageToVDRConst(src);
            var lifted = try liftVDR(src_vdr.*, d_b, allocator);
            VDR.vdrToStorage(&lifted, &new_children[i]);
        }

        // Lift b's children by d_a
        for (r_b.children, 0..) |*src, i| {
            const src_vdr = VDR.storageToVDRConst(src);
            var lifted = try liftVDR(src_vdr.*, d_a, allocator);
            VDR.vdrToStorage(&lifted, &new_children[r_a.children.len + i]);
        }
    }

    return Remainder{
        .base = combined_base,
        .children = new_children,
        .allocator = allocator,
    };
}

// Lift a VDR by factor k: [k*V, D, lift(R, k)].
fn liftVDR(self: VDR, k: BigInt, allocator: Allocator) VDRError!VDR {
    var new_v = BigInt.mul(self.v, k, allocator) catch return VDRError.OutOfMemory;
    errdefer new_v.deinit();
    var new_d = self.d.clone(allocator) catch return VDRError.OutOfMemory;
    errdefer new_d.deinit();
    const new_r = try liftRemainder(self.r, k, allocator);

    return VDR{
        .v = new_v,
        .d = new_d,
        .r = new_r,
        .allocator = allocator,
    };
}

// Lift a remainder by factor k: base * k, children lifted recursively.
fn liftRemainder(r: Remainder, k: BigInt, allocator: Allocator) VDRError!Remainder {
    var new_base = BigInt.mul(r.base, k, allocator) catch return VDRError.OutOfMemory;
    errdefer new_base.deinit();

    var new_children: []VDRStorage = &.{};
    if (r.children.len > 0) {
        new_children = allocator.alloc(VDRStorage, r.children.len) catch return VDRError.OutOfMemory;
        errdefer allocator.free(new_children);

        for (r.children, 0..) |*src, i| {
            const src_vdr = VDR.storageToVDRConst(src);
            var lifted = try liftVDR(src_vdr.*, k, allocator);
            VDR.vdrToStorage(&lifted, &new_children[i]);
        }
    }

    return Remainder{
        .base = new_base,
        .children = new_children,
        .allocator = allocator,
    };
}

// Negate a remainder: negate base and all children.
fn negateRemainder(r: Remainder, allocator: Allocator) VDRError!Remainder {
    var neg_base = r.base.negate(allocator) catch return VDRError.OutOfMemory;
    errdefer neg_base.deinit();

    var new_children: []VDRStorage = &.{};
    if (r.children.len > 0) {
        new_children = allocator.alloc(VDRStorage, r.children.len) catch return VDRError.OutOfMemory;
        errdefer allocator.free(new_children);

        for (r.children, 0..) |*src, i| {
            const src_vdr = VDR.storageToVDRConst(src);
            var neg_child = try negateFn(src_vdr.*, allocator);
            VDR.vdrToStorage(&neg_child, &new_children[i]);
        }
    }

    return Remainder{
        .base = neg_base,
        .children = new_children,
        .allocator = allocator,
    };
}

// Flatten a remainder to a single BigInt value (the total integer contribution).
// For atomic: just the base.
// For composite: base + sum of flattened children scaled to parent frame.
fn flattenRemainderValue(r: Remainder, parent_d: BigInt, allocator: Allocator) VDRError!BigInt {
    var total = r.base.clone(allocator) catch return VDRError.OutOfMemory;
    errdefer total.deinit();

    for (r.children) |*child_storage| {
        const child = VDR.storageToVDRConst(child_storage);

        var child_r_flat = try flattenRemainderValue(child.r, child.d, allocator);
        defer child_r_flat.deinit();

        var child_num = BigInt.add(child.v, child_r_flat, allocator) catch return VDRError.OutOfMemory;
        defer child_num.deinit();

        var scaled = BigInt.mul(child_num, parent_d, allocator) catch return VDRError.OutOfMemory;
        defer scaled.deinit();

        var dm = BigInt.divmod(scaled, child.d, allocator) catch return VDRError.OutOfMemory;
        defer dm.remainder.deinit();
        defer dm.quotient.deinit();

        const new_total = BigInt.add(total, dm.quotient, allocator) catch return VDRError.OutOfMemory;
        total.deinit();
        total = new_total;
    }

    return total;
}

// Deep deinit for a remainder: deinit all children recursively, then the remainder itself.
fn deinitRemainderDeep(r: *Remainder) void {
    for (r.children) |*child_storage| {
        var child = VDR.storageToVDR(child_storage);
        child.deinit();
    }
    r.deinitShallow();
}

// Tests

test "arith: add closed" {
    const allocator = std.testing.allocator;

    // 1/3 + 1/7 = 10/21
    var a = try VDR.init(allocator, 1, 3);
    defer a.deinit();
    var b = try VDR.init(allocator, 1, 7);
    defer b.deinit();

    var c = try add(a, b, allocator);
    defer c.deinit();

    var f = try c.toFraction(allocator);
    defer f.deinit();

    var expected = try Fraction.init(allocator, 10, 21);
    defer expected.deinit();
    try std.testing.expect(try Fraction.eql(f, expected, allocator));
}

test "arith: sub closed" {
    const allocator = std.testing.allocator;

    // 1/2 - 1/3 = 1/6
    var a = try VDR.init(allocator, 1, 2);
    defer a.deinit();
    var b = try VDR.init(allocator, 1, 3);
    defer b.deinit();

    var c = try sub(a, b, allocator);
    defer c.deinit();

    var f = try c.toFraction(allocator);
    defer f.deinit();

    var expected = try Fraction.init(allocator, 1, 6);
    defer expected.deinit();
    try std.testing.expect(try Fraction.eql(f, expected, allocator));
}

test "arith: mul closed" {
    const allocator = std.testing.allocator;

    // (2/3) * (3/4) = 6/12 = 1/2
    var a = try VDR.init(allocator, 2, 3);
    defer a.deinit();
    var b = try VDR.init(allocator, 3, 4);
    defer b.deinit();

    var c = try mul(a, b, allocator);
    defer c.deinit();

    var f = try c.toFraction(allocator);
    defer f.deinit();

    var expected = try Fraction.init(allocator, 1, 2);
    defer expected.deinit();
    try std.testing.expect(try Fraction.eql(f, expected, allocator));
}

test "arith: div closed" {
    const allocator = std.testing.allocator;

    // (2/3) / (4/5) = 10/12 = 5/6
    var a = try VDR.init(allocator, 2, 3);
    defer a.deinit();
    var b = try VDR.init(allocator, 4, 5);
    defer b.deinit();

    var c = try div(a, b, allocator);
    defer c.deinit();

    var f = try c.toFraction(allocator);
    defer f.deinit();

    var expected = try Fraction.init(allocator, 5, 6);
    defer expected.deinit();
    try std.testing.expect(try Fraction.eql(f, expected, allocator));
}

test "arith: div by zero" {
    const allocator = std.testing.allocator;

    var a = try VDR.init(allocator, 1, 2);
    defer a.deinit();
    var z = try VDR.initZero(allocator);
    defer z.deinit();

    const result = div(a, z, allocator);
    try std.testing.expectError(VDRError.DivisionByZero, result);
}

test "arith: negate" {
    const allocator = std.testing.allocator;

    var a = try VDR.init(allocator, 3, 7);
    defer a.deinit();

    var neg = try negateFn(a, allocator);
    defer neg.deinit();

    var f = try neg.toFraction(allocator);
    defer f.deinit();

    var expected = try Fraction.init(allocator, -3, 7);
    defer expected.deinit();
    try std.testing.expect(try Fraction.eql(f, expected, allocator));
}

test "arith: compare and eql" {
    const allocator = std.testing.allocator;

    var a = try VDR.init(allocator, 1, 3);
    defer a.deinit();
    var b = try VDR.init(allocator, 1, 2);
    defer b.deinit();
    var c = try VDR.init(allocator, 2, 6);
    defer c.deinit();

    try std.testing.expectEqual(std.math.Order.lt, try compare(a, b, allocator));
    try std.testing.expectEqual(std.math.Order.gt, try compare(b, a, allocator));
    // 1/3 == 2/6
    try std.testing.expect(try eql(a, c, allocator));
}

test "arith: add active" {
    const allocator = std.testing.allocator;

    // [1, 3, 1] + [1, 3, 1] = 2/3 + 2/3 = 4/3
    var a = try VDR.initWithRemainder(allocator, 1, 3, 1);
    defer a.deinit();
    var b = try VDR.initWithRemainder(allocator, 1, 3, 1);
    defer b.deinit();

    var c = try add(a, b, allocator);
    defer c.deinit();

    var f = try c.toFraction(allocator);
    defer f.deinit();

    var expected = try Fraction.init(allocator, 4, 3);
    defer expected.deinit();
    try std.testing.expect(try Fraction.eql(f, expected, allocator));
}

test "arith: mul active preserves value" {
    const allocator = std.testing.allocator;

    // [1, 2, 1] = (1+1)/2 = 1
    // [1, 3, 1] = (1+1)/3 = 2/3
    // product should be 1 * 2/3 = 2/3
    var a = try VDR.initWithRemainder(allocator, 1, 2, 1);
    defer a.deinit();
    var b = try VDR.initWithRemainder(allocator, 1, 3, 1);
    defer b.deinit();

    var c = try mul(a, b, allocator);
    defer c.deinit();

    var f_c = try c.toFraction(allocator);
    defer f_c.deinit();

    var expected = try Fraction.init(allocator, 2, 3);
    defer expected.deinit();
    try std.testing.expect(try Fraction.eql(f_c, expected, allocator));
}

test "arith: 200-op return to origin" {
    const allocator = std.testing.allocator;

    var x = try VDR.init(allocator, 1, 7);
    defer x.deinit();

    var step = try VDR.init(allocator, 1, 13);
    defer step.deinit();

    // Add 100 times
    var i: i32 = 0;
    while (i < 100) : (i += 1) {
        const new_x = try add(x, step, allocator);
        x.deinit();
        x = new_x;
    }

    // Subtract 100 times
    i = 0;
    while (i < 100) : (i += 1) {
        const new_x = try sub(x, step, allocator);
        x.deinit();
        x = new_x;
    }

    var f = try x.toFraction(allocator);
    defer f.deinit();

    var expected = try Fraction.init(allocator, 1, 7);
    defer expected.deinit();
    try std.testing.expect(try Fraction.eql(f, expected, allocator));
}

test "arith: VDR(0,7,3) + VDR(0,7,4) value is 1" {
    const allocator = std.testing.allocator;

    // [0, 7, 3] = (0+3)/7 = 3/7
    // [0, 7, 4] = (0+4)/7 = 4/7
    // sum = 7/7 = 1
    var a = try VDR.initWithRemainder(allocator, 0, 7, 3);
    defer a.deinit();
    var b = try VDR.initWithRemainder(allocator, 0, 7, 4);
    defer b.deinit();

    var c = try add(a, b, allocator);
    defer c.deinit();

    var f = try c.toFraction(allocator);
    defer f.deinit();

    var expected = try Fraction.init(allocator, 1, 1);
    defer expected.deinit();
    try std.testing.expect(try Fraction.eql(f, expected, allocator));
}
