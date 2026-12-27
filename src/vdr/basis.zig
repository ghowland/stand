// basis.zig
//
// D-frame management and Q335 basis.
// Q335 means D = 2^335.  All constants share this denominator.
// Addition of two Q335 values is one BigInt add.
//
// The divmod rule: when any operation would increase D beyond the basis,
// divmod the product.  Quotient goes to V, residue goes to R.  D stays fixed.
// Zero information lost.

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
const fraction_mod = @import("../fraction/fraction.zig");
const Fraction = fraction_mod.Fraction;

pub const BasisError = error{
    OutOfMemory,
    DivisionByZero,
    Overflow,
    ZeroDenominator,
};

pub const DEFAULT_BITS: u32 = 335;

var default_bits: u32 = DEFAULT_BITS;

pub fn setDefault(bits: u32) void {
    default_bits = bits;
}

pub fn getDefault() u32 {
    return default_bits;
}

// Compute 2^bits as a BigInt.
pub fn basisDenominator(allocator: Allocator, bits: u32) BasisError!BigInt {
    var one = BigInt.initOne(allocator) catch return BasisError.OutOfMemory;
    errdefer one.deinit();
    const result = one.shl(bits, allocator) catch return BasisError.OutOfMemory;
    one.deinit();
    return result;
}

// Project a VDR onto the Q-basis: express V/D as V_new / 2^bits with remainder.
// V_new = V * 2^bits / D (integer part), R captures the residue.
pub fn toQBasis(allocator: Allocator, vdr: VDR, bits: u32) BasisError!VDR {
    var basis_d = try basisDenominator(allocator, bits);
    errdefer basis_d.deinit();

    if (vdr.isClosed()) {
        // V/D -> V * 2^bits / D = Q remainder S
        // Result: [Q, 2^bits, S]
        var scaled = BigInt.mul(vdr.v, basis_d, allocator) catch return BasisError.OutOfMemory;
        defer scaled.deinit();

        var dm = BigInt.divmod(scaled, vdr.d, allocator) catch return BasisError.OutOfMemory;
        errdefer dm.quotient.deinit();
        errdefer dm.remainder.deinit();

        // If remainder is zero, closed result
        if (dm.remainder.isZero()) {
            dm.remainder.deinit();
            const r = Remainder.initZero(allocator) catch {
                dm.quotient.deinit();
                basis_d.deinit();
                return BasisError.OutOfMemory;
            };
            return VDR{
                .v = dm.quotient,
                .d = basis_d,
                .r = r,
                .allocator = allocator,
            };
        }

        // Active result: remainder carries the residue
        // The residue S means: true value = (Q + S/D_orig) / (2^bits / D_orig)
        // But we express it as: [Q, 2^bits, Remainder with child [S, D_orig, 0]]
        // Simpler: use atomic remainder = S, but then the frame is 2^bits
        // and R is divided by 2^bits.  That loses the D_orig context.
        //
        // Correct approach: remainder is atomic S where the value is
        // Q/2^bits + S/(2^bits * D_orig)
        // But VDR remainder is (V + R) / D, so:
        // value = (Q + R) / 2^bits where R needs to equal S * 2^bits / D_orig
        // which may not be integer.
        //
        // Simplest correct approach: use the original D as the child denominator
        var child_v = dm.remainder;
        var child_d = vdr.d.clone(allocator) catch {
            dm.quotient.deinit();
            dm.remainder.deinit();
            basis_d.deinit();
            return BasisError.OutOfMemory;
        };
        errdefer child_d.deinit();
        const child_r = Remainder.initZero(allocator) catch {
            dm.quotient.deinit();
            child_v.deinit();
            child_d.deinit();
            basis_d.deinit();
            return BasisError.OutOfMemory;
        };

        const child_vdr = VDR{
            .v = child_v,
            .d = child_d,
            .r = child_r,
            .allocator = allocator,
        };
        const child_storage = VDR.moveToStorage(child_vdr);

        var children = try allocator.alloc(remainder_mod.VDRStorage, 1);
        children[0] = child_storage;

        const base = BigInt.initZero(allocator) catch {
            // Need to clean up the child we moved
            var restore = VDR.storageToVDR(&children[0]);
            restore.deinit();
            allocator.free(children);
            dm.quotient.deinit();
            basis_d.deinit();
            return BasisError.OutOfMemory;
        };

        const r = Remainder{
            .base = base,
            .children = children,
            .allocator = allocator,
        };

        return VDR{
            .v = dm.quotient,
            .d = basis_d,
            .r = r,
            .allocator = allocator,
        };
    }

    // Active input: flatten to fraction first, then project
    var frac = vdr.toFraction(allocator) catch return BasisError.OutOfMemory;
    defer frac.deinit();

    var closed_vdr = VDR.initFromFraction(allocator, frac) catch return BasisError.OutOfMemory;
    defer closed_vdr.deinit();

    return toQBasis(allocator, closed_vdr, bits);
}

// Multiply two Q-basis VDRs.  D stays at 2^bits.
// V1 * V2 may overflow the basis.  divmod keeps D fixed.
// Result: [Q, 2^bits, [S, 2^bits, 0]] where Q,S = divmod(V1*V2, 2^bits).
pub fn qbMul(allocator: Allocator, a: VDR, b: VDR, bits: u32) BasisError!VDR {
    var basis_d = try basisDenominator(allocator, bits);
    errdefer basis_d.deinit();

    // For closed Q-basis values: V1 * V2 / 2^bits gives the product numerator
    // over 2^(2*bits).  divmod by 2^bits brings D back to 2^bits.
    var product = BigInt.mul(a.v, b.v, allocator) catch return BasisError.OutOfMemory;
    defer product.deinit();

    var dm = BigInt.divmod(product, basis_d, allocator) catch return BasisError.OutOfMemory;
    errdefer dm.quotient.deinit();

    // Handle remainders from inputs
    // For active inputs, their remainders contribute cross-terms.
    // For the initial implementation, flatten active inputs first.
    if (a.isActive() or b.isActive()) {
        dm.remainder.deinit();
        dm.quotient.deinit();
        basis_d.deinit();

        // Flatten both to fractions, multiply, re-project
        var fa = a.toFraction(allocator) catch return BasisError.OutOfMemory;
        defer fa.deinit();
        var fb = b.toFraction(allocator) catch return BasisError.OutOfMemory;
        defer fb.deinit();
        var fp = Fraction.mul(fa, fb, allocator) catch return BasisError.OutOfMemory;
        defer fp.deinit();
        var closed_product = VDR.initFromFraction(allocator, fp) catch return BasisError.OutOfMemory;
        defer closed_product.deinit();
        return toQBasis(allocator, closed_product, bits);
    }

    if (dm.remainder.isZero()) {
        dm.remainder.deinit();
        const r = Remainder.initZero(allocator) catch {
            dm.quotient.deinit();
            basis_d.deinit();
            return BasisError.OutOfMemory;
        };
        return VDR{
            .v = dm.quotient,
            .d = basis_d,
            .r = r,
            .allocator = allocator,
        };
    }

    // Remainder goes into R as atomic
    const r = Remainder.initAtomicBigInt(allocator, dm.remainder) catch {
        dm.quotient.deinit();
        dm.remainder.deinit();
        basis_d.deinit();
        return BasisError.OutOfMemory;
    };
    dm.remainder.deinit();

    return VDR{
        .v = dm.quotient,
        .d = basis_d,
        .r = r,
        .allocator = allocator,
    };
}

// Divide two Q-basis VDRs.  D stays at 2^bits.
// (V1/2^bits) / (V2/2^bits) = V1/V2.
// Re-express as V1 * 2^bits / V2, divmod by 2^bits to stay in frame.
pub fn qbDiv(allocator: Allocator, a: VDR, b: VDR, bits: u32) BasisError!VDR {
    if (b.v.isZero() and b.r.isZero()) return BasisError.DivisionByZero;

    var basis_d = try basisDenominator(allocator, bits);
    errdefer basis_d.deinit();

    // For active inputs, flatten first
    if (a.isActive() or b.isActive()) {
        basis_d.deinit();
        var fa = a.toFraction(allocator) catch return BasisError.OutOfMemory;
        defer fa.deinit();
        var fb = b.toFraction(allocator) catch return BasisError.OutOfMemory;
        defer fb.deinit();
        var fq = Fraction.div(fa, fb, allocator) catch return BasisError.OutOfMemory;
        defer fq.deinit();
        var closed_q = VDR.initFromFraction(allocator, fq) catch return BasisError.OutOfMemory;
        defer closed_q.deinit();
        return toQBasis(allocator, closed_q, bits);
    }

    // V1 * 2^bits / V2
    var scaled = BigInt.mul(a.v, basis_d, allocator) catch return BasisError.OutOfMemory;
    defer scaled.deinit();

    var dm = BigInt.divmod(scaled, b.v, allocator) catch return BasisError.OutOfMemory;
    errdefer dm.quotient.deinit();

    if (dm.remainder.isZero()) {
        dm.remainder.deinit();
        const r = Remainder.initZero(allocator) catch {
            dm.quotient.deinit();
            basis_d.deinit();
            return BasisError.OutOfMemory;
        };
        return VDR{
            .v = dm.quotient,
            .d = basis_d,
            .r = r,
            .allocator = allocator,
        };
    }

    // Remainder: the residue from V1*2^bits / V2
    // This is S/V2 in the 2^bits frame.  Store as child [S, V2, 0].
    var child_v = dm.remainder;
    var child_d = b.v.clone(allocator) catch {
        dm.quotient.deinit();
        dm.remainder.deinit();
        basis_d.deinit();
        return BasisError.OutOfMemory;
    };
    errdefer child_d.deinit();
    const child_r = Remainder.initZero(allocator) catch {
        dm.quotient.deinit();
        child_v.deinit();
        child_d.deinit();
        basis_d.deinit();
        return BasisError.OutOfMemory;
    };

    const child_vdr = VDR{
        .v = child_v,
        .d = child_d,
        .r = child_r,
        .allocator = allocator,
    };
    var child_storage = VDR.moveToStorage(child_vdr);

    var children = allocator.alloc(remainder_mod.VDRStorage, 1) catch {
        var restore = VDR.storageToVDR(&child_storage);
        restore.deinit();
        dm.quotient.deinit();
        basis_d.deinit();
        return BasisError.OutOfMemory;
    };
    children[0] = child_storage;

    const base = BigInt.initZero(allocator) catch {
        var restore = VDR.storageToVDR(&children[0]);
        restore.deinit();
        allocator.free(children);
        dm.quotient.deinit();
        basis_d.deinit();
        return BasisError.OutOfMemory;
    };

    const r = Remainder{
        .base = base,
        .children = children,
        .allocator = allocator,
    };

    return VDR{
        .v = dm.quotient,
        .d = basis_d,
        .r = r,
        .allocator = allocator,
    };
}

// Tests

test "basis: basisDenominator" {
    const allocator = std.testing.allocator;

    // 2^10 = 1024
    var d = try basisDenominator(allocator, 10);
    defer d.deinit();
    try std.testing.expectEqual(@as(u64, 1024), try d.toU64());

    // 2^0 = 1
    var d0 = try basisDenominator(allocator, 0);
    defer d0.deinit();
    try std.testing.expectEqual(@as(u64, 1), try d0.toU64());

    // 2^335 should have multiple limbs
    var d335 = try basisDenominator(allocator, 335);
    defer d335.deinit();
    try std.testing.expect(d335.limbCount() > 1);
}

test "basis: toQBasis exact" {
    const allocator = std.testing.allocator;

    // 1/2 on Q10 basis: 1/2 = 512/1024
    var vdr = try VDR.init(allocator, 1, 2);
    defer vdr.deinit();

    var projected = try toQBasis(allocator, vdr, 10);
    defer projected.deinit();

    try std.testing.expectEqual(@as(u64, 1024), try projected.d.toU64());
    try std.testing.expectEqual(@as(i64, 512), try projected.v.toI64());
    try std.testing.expect(projected.isClosed());
}

test "basis: toQBasis with remainder" {
    const allocator = std.testing.allocator;

    // 1/3 on Q10 basis: 1/3 * 1024 = 341 remainder 1
    // So [341, 1024, [1, 3, 0]]
    var vdr = try VDR.init(allocator, 1, 3);
    defer vdr.deinit();

    var projected = try toQBasis(allocator, vdr, 10);
    defer projected.deinit();

    try std.testing.expectEqual(@as(u64, 1024), try projected.d.toU64());
    try std.testing.expectEqual(@as(i64, 341), try projected.v.toI64());
    try std.testing.expect(projected.isActive());

    // Value should still be 1/3
    var f = try projected.toFraction(allocator);
    defer f.deinit();
    var expected = try Fraction.init(allocator, 1, 3);
    defer expected.deinit();
    try std.testing.expect(try Fraction.eql(f, expected, allocator));
}

test "basis: qbMul D stays fixed" {
    const allocator = std.testing.allocator;

    // Project 22/7 and 1/3 onto Q10, multiply, D must stay 1024
    var a_raw = try VDR.init(allocator, 22, 7);
    defer a_raw.deinit();
    var b_raw = try VDR.init(allocator, 1, 3);
    defer b_raw.deinit();

    var a = try toQBasis(allocator, a_raw, 10);
    defer a.deinit();
    var b = try toQBasis(allocator, b_raw, 10);
    defer b.deinit();

    var product = try qbMul(allocator, a, b, 10);
    defer product.deinit();

    try std.testing.expectEqual(@as(u64, 1024), try product.d.toU64());

    // Value should be 22/21
    var f = try product.toFraction(allocator);
    defer f.deinit();
    var expected = try Fraction.init(allocator, 22, 21);
    defer expected.deinit();
    try std.testing.expect(try Fraction.eql(f, expected, allocator));
}

test "basis: qbDiv" {
    const allocator = std.testing.allocator;

    // Project 1/2 and 1/3 onto Q10, divide
    // (1/2) / (1/3) = 3/2
    var a_raw = try VDR.init(allocator, 1, 2);
    defer a_raw.deinit();
    var b_raw = try VDR.init(allocator, 1, 3);
    defer b_raw.deinit();

    var a = try toQBasis(allocator, a_raw, 10);
    defer a.deinit();
    var b = try toQBasis(allocator, b_raw, 10);
    defer b.deinit();

    var result = try qbDiv(allocator, a, b, 10);
    defer result.deinit();

    try std.testing.expectEqual(@as(u64, 1024), try result.d.toU64());

    var f = try result.toFraction(allocator);
    defer f.deinit();
    var expected = try Fraction.init(allocator, 3, 2);
    defer expected.deinit();
    try std.testing.expect(try Fraction.eql(f, expected, allocator));
}

test "basis: setDefault and getDefault" {
    const original = getDefault();
    setDefault(668);
    try std.testing.expectEqual(@as(u32, 668), getDefault());
    setDefault(original);
    try std.testing.expectEqual(original, getDefault());
}

test "basis: Q335 denominator" {
    const allocator = std.testing.allocator;

    var d = try basisDenominator(allocator, 335);
    defer d.deinit();

    // 335 bits requires ceil(335/64) = 6 limbs
    try std.testing.expectEqual(@as(usize, 6), d.limbCount());

    // Shift back to verify: 2^335 >> 335 = 1
    var one = try d.shr(335, allocator);
    defer one.deinit();
    try std.testing.expectEqual(@as(u64, 1), try one.toU64());
}
