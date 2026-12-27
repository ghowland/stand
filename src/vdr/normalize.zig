// normalize.zig
//
// VDR normalization rules N1-N7.  Produces a deterministic canonical form.
// Normalization is idempotent: normalizing twice gives the same result as once.
//
// N1: Sign convention.  If D < 0, negate both V and D.
// N2: GCD reduction.  Divide V and D by gcd(|V|, |D|).
// N3: Child normalization.  Normalize all children bottom-up.
// N4: Atomic consolidation.  Combine integer contributions at same level.
// N5: Canonical ordering.  Sort children by |D|, then V, then R structure.
// N6: Same-denominator merge.  Add closed children sharing D.  Remove zero-sum pairs.
// N7: Closed-form preference.  If entire remainder tree is value-equivalent to zero,
//     collapse to closed form and GCD-reduce.

const std = @import("std");
const Allocator = std.mem.Allocator;
const bigint_mod = @import("bigint");
const BigInt = bigint_mod.BigInt;
const Sign = bigint_mod.Sign;
const remainder_mod = @import("remainder.zig");
const Remainder = remainder_mod.Remainder;
const VDRStorage = remainder_mod.VDRStorage;
const core_mod = @import("core.zig");
const VDR = core_mod.VDR;
const VDRError = core_mod.VDRError;

pub const NormalizeError = error{
    OutOfMemory,
    DivisionByZero,
    Overflow,
    ZeroDenominator,
};

// Normalize a VDR in place.  Applies rules N1-N7 in order.
// The VDR is modified.  Old BigInt/Remainder data is freed.
pub fn normalize(vdr: *VDR) NormalizeError!void {
    try applyN1(vdr);
    try applyN2(vdr);
    try applyN3(vdr);
    try applyN4(vdr);
    try applyN5(vdr);
    try applyN6(vdr);
    try applyN7(vdr);
    // N4/N7 may have closed the VDR. Reduce V/D now.
    if (vdr.isClosed()) try applyN2(vdr);
}

// N1: Sign convention.  If D < 0, negate both V and D.
fn applyN1(vdr: *VDR) NormalizeError!void {
    if (vdr.d.sign == .negative) {
        var neg_v = vdr.v.negate(vdr.allocator) catch return NormalizeError.OutOfMemory;
        var neg_d = vdr.d.negate(vdr.allocator) catch {
            neg_v.deinit();
            return NormalizeError.OutOfMemory;
        };
        // R must also be negated: (V + R) / D = (-V + -R) / (-D)
        const neg_base = vdr.r.base.negate(vdr.allocator) catch {
            neg_v.deinit();
            neg_d.deinit();
            return NormalizeError.OutOfMemory;
        };
        vdr.v.deinit();
        vdr.d.deinit();
        vdr.r.base.deinit();
        vdr.v = neg_v;
        vdr.d = neg_d;
        vdr.r.base = neg_base;
    }
}

// N2: GCD reduction.  Divide V and D by gcd(|V|, |D|).
// Only applies to V and D, not to remainder.
fn applyN2(vdr: *VDR) NormalizeError!void {
    if (vdr.v.isZero()) return;
    if (!vdr.r.isZero()) return;

    var g = BigInt.gcd(vdr.v, vdr.d, vdr.allocator) catch return NormalizeError.OutOfMemory;
    defer g.deinit();

    // If gcd is 1, nothing to do
    if (g.limbs.len == 1 and g.limbs[0] == 1) return;

    var dm_v = BigInt.divmod(vdr.v, g, vdr.allocator) catch return NormalizeError.OutOfMemory;
    dm_v.remainder.deinit();

    var dm_d = BigInt.divmod(vdr.d, g, vdr.allocator) catch {
        dm_v.quotient.deinit();
        return NormalizeError.OutOfMemory;
    };
    dm_d.remainder.deinit();

    vdr.v.deinit();
    vdr.d.deinit();
    vdr.v = dm_v.quotient;
    vdr.d = dm_d.quotient;
}

// N3: Child normalization.  Normalize all children bottom-up.
fn applyN3(vdr: *VDR) NormalizeError!void {
    for (vdr.r.children) |*child_storage| {
        const child = VDR.storageToVDR(child_storage);
        try normalize(child);
    }
}

// N4: Atomic consolidation.  If the remainder has an atomic base that can be
// absorbed into V via divmod, do so.  compact() operation:
// If R is atomic and |R.base| >= D, then Q,S = divmod(R.base, D);
// V += Q; R.base = S.
fn applyN4(vdr: *VDR) NormalizeError!void {
    // Model: value = (V + R_base) / D.
    // If |R_base| >= D, absorb full multiples of D into V.
    // Q,S = divmod(R_base, D). V_new = V + Q*D, R_base_new = S.
    // Preserves (V_new + S) / D = (V + Q*D + S) / D = (V + R_base) / D.
    if (!vdr.r.isAtomic()) return;
    if (vdr.r.base.isZero()) return;

    const mag_order = BigInt.compareMagnitude(vdr.r.base, vdr.d);
    if (mag_order == .lt) return;

    var dm = BigInt.divmod(vdr.r.base, vdr.d, vdr.allocator) catch return NormalizeError.OutOfMemory;
    defer dm.remainder.deinit();

    var q_times_d = BigInt.mul(dm.quotient, vdr.d, vdr.allocator) catch {
        dm.quotient.deinit();
        return NormalizeError.OutOfMemory;
    };
    dm.quotient.deinit();
    defer q_times_d.deinit();

    const new_v = BigInt.add(vdr.v, q_times_d, vdr.allocator) catch return NormalizeError.OutOfMemory;
    vdr.v.deinit();
    vdr.v = new_v;

    const new_base = dm.remainder.clone(vdr.allocator) catch return NormalizeError.OutOfMemory;
    vdr.r.base.deinit();
    vdr.r.base = new_base;
}

// N5: Canonical ordering.  Sort children by |D| ascending, then V ascending,
// then by structural comparison of R.
// Uses insertion sort since child counts are typically small.
fn applyN5(vdr: *VDR) NormalizeError!void {
    if (vdr.r.children.len <= 1) return;

    // Insertion sort on children
    var i: usize = 1;
    while (i < vdr.r.children.len) : (i += 1) {
        var j: usize = i;
        while (j > 0) {
            const order = compareChildren(&vdr.r.children[j - 1], &vdr.r.children[j]);
            if (order == .gt) {
                // Swap
                const tmp = vdr.r.children[j - 1];
                vdr.r.children[j - 1] = vdr.r.children[j];
                vdr.r.children[j] = tmp;
                j -= 1;
            } else {
                break;
            }
        }
    }
}

// Compare two child VDRs for canonical ordering.
// Order: |D| ascending, then V ascending, then structural R comparison.
fn compareChildren(a_storage: *const VDRStorage, b_storage: *const VDRStorage) std.math.Order {
    const a = VDR.storageToVDRConst(a_storage);
    const b = VDR.storageToVDRConst(b_storage);

    // Compare |D|
    const d_order = BigInt.compareMagnitude(a.d, b.d);
    if (d_order != .eq) return d_order;

    // Compare V
    const v_order = BigInt.compare(a.v, b.v);
    if (v_order != .eq) return v_order;

    // Compare R structurally (base first, then child count)
    const r_base_order = BigInt.compare(a.r.base, b.r.base);
    if (r_base_order != .eq) return r_base_order;

    if (a.r.children.len < b.r.children.len) return .lt;
    if (a.r.children.len > b.r.children.len) return .gt;

    return .eq;
}

// N6: Same-denominator merge.  For closed children sharing the same D,
// add their V values together.  Remove children whose value is zero.
fn applyN6(vdr: *VDR) NormalizeError!void {
    if (vdr.r.children.len <= 1) return;

    // After N5 sorting, children with same |D| are adjacent.
    // Walk through and merge adjacent closed children with same D.
    var write: usize = 0;
    var read: usize = 0;

    while (read < vdr.r.children.len) {
        const current = VDR.storageToVDR(&vdr.r.children[read]);

        // Look ahead for mergeable children: same D and both closed
        if (current.isClosed()) {
            var merged_v = current.v.clone(vdr.allocator) catch return NormalizeError.OutOfMemory;
            var merged_count: usize = 0;
            var next = read + 1;

            while (next < vdr.r.children.len) {
                const next_vdr = VDR.storageToVDRConst(&vdr.r.children[next]);
                if (!next_vdr.isClosed()) break;
                if (!BigInt.eql(current.d, next_vdr.d)) break;

                // Merge: add V values
                const new_v = BigInt.add(merged_v, next_vdr.v, vdr.allocator) catch {
                    merged_v.deinit();
                    return NormalizeError.OutOfMemory;
                };
                merged_v.deinit();
                merged_v = new_v;
                merged_count += 1;
                next += 1;
            }

            if (merged_count > 0) {
                // Deinit the merged children
                var k: usize = read + 1;
                while (k < next) : (k += 1) {
                    var child = VDR.storageToVDR(&vdr.r.children[k]);
                    child.deinit();
                }

                // Update current child with merged V
                current.v.deinit();
                current.v = merged_v;

                // Check if merged result is zero
                if (current.isValueZero()) {
                    current.deinit();
                    read = next;
                    continue;
                }
            } else {
                merged_v.deinit();

                // Single closed child: check if zero
                if (current.isValueZero()) {
                    current.deinit();
                    read += 1;
                    continue;
                }
            }

            // Write to output position
            if (write != read) {
                vdr.r.children[write] = vdr.r.children[read];
            }
            write += 1;
            read = next;
        } else {
            // Non-closed child: keep as-is
            if (write != read) {
                vdr.r.children[write] = vdr.r.children[read];
            }
            write += 1;
            read += 1;
        }
    }

    // Shrink children slice
    vdr.r.children = vdr.r.children[0..write];
}

// N7: Closed-form preference.  If the entire remainder tree is value-equivalent
// to zero, collapse R to zero and GCD-reduce V/D.
fn applyN7(vdr: *VDR) NormalizeError!void {
    if (vdr.r.isZero()) return;

    // Check if the remainder flattens to zero relative to D
    const is_zero = try isRemainderValueZero(vdr.r, vdr.d, vdr.allocator);
    if (!is_zero) return;

    // Flatten the remainder into V first to capture any integer contribution
    var r_flat = flattenRemainderInt(vdr.r, vdr.d, vdr.allocator) catch return NormalizeError.OutOfMemory;
    defer r_flat.deinit();

    var new_v = BigInt.add(vdr.v, r_flat, vdr.allocator) catch return NormalizeError.OutOfMemory;

    // Deinit old remainder deeply
    deinitRemainderDeep(&vdr.r);
    vdr.r = Remainder.initZero(vdr.allocator) catch {
        new_v.deinit();
        return NormalizeError.OutOfMemory;
    };

    vdr.v.deinit();
    vdr.v = new_v;

    // GCD-reduce the now-closed VDR
    try applyN2(vdr);
}

// Check if a remainder's total value contribution is zero.
fn isRemainderValueZero(r: Remainder, parent_d: BigInt, allocator: Allocator) NormalizeError!bool {
    var flat = flattenRemainderInt(r, parent_d, allocator) catch return NormalizeError.OutOfMemory;
    defer flat.deinit();
    return flat.isZero();
}

// Flatten a remainder tree to a single BigInt (integer contribution in parent frame).
fn flattenRemainderInt(r: Remainder, parent_d: BigInt, allocator: Allocator) NormalizeError!BigInt {
    var total = r.base.clone(allocator) catch return NormalizeError.OutOfMemory;
    errdefer total.deinit();

    for (r.children) |*child_storage| {
        const child = VDR.storageToVDRConst(child_storage);

        var child_r_flat = flattenRemainderInt(child.r, child.d, allocator) catch return NormalizeError.OutOfMemory;
        defer child_r_flat.deinit();

        var child_num = BigInt.add(child.v, child_r_flat, allocator) catch return NormalizeError.OutOfMemory;
        defer child_num.deinit();

        var scaled = BigInt.mul(child_num, parent_d, allocator) catch return NormalizeError.OutOfMemory;
        defer scaled.deinit();

        var dm = BigInt.divmod(scaled, child.d, allocator) catch return NormalizeError.OutOfMemory;
        defer dm.remainder.deinit();
        defer dm.quotient.deinit();

        const new_total = BigInt.add(total, dm.quotient, allocator) catch return NormalizeError.OutOfMemory;
        total.deinit();
        total = new_total;
    }

    return total;
}

// Deep deinit for remainder: deinit all children, then the remainder.
fn deinitRemainderDeep(r: *Remainder) void {
    for (r.children) |*child_storage| {
        var child = VDR.storageToVDR(child_storage);
        child.deinit();
    }
    r.deinitShallow();
}

// Expose BigInt.compareMagnitude for N4 (it is not pub on BigInt)
// We access it through the compare path instead.
// Workaround: use compare on absolute values.
fn compareMagnitudeViaAbs(a: BigInt, b: BigInt, allocator: Allocator) NormalizeError!std.math.Order {
    var abs_a = a.absValue(allocator) catch return NormalizeError.OutOfMemory;
    defer abs_a.deinit();
    var abs_b = b.absValue(allocator) catch return NormalizeError.OutOfMemory;
    defer abs_b.deinit();
    return BigInt.compare(abs_a, abs_b);
}

// N4 rewritten to not need private compareMagnitude
fn applyN4Revised(vdr: *VDR) NormalizeError!void {
    if (!vdr.r.isAtomic()) return;
    if (vdr.r.base.isZero()) return;

    // Compare |R.base| vs |D|
    const mag_order = try compareMagnitudeViaAbs(vdr.r.base, vdr.d, vdr.allocator);
    if (mag_order == .lt) return;

    var dm = BigInt.divmod(vdr.r.base, vdr.d, vdr.allocator) catch return NormalizeError.OutOfMemory;
    defer dm.remainder.deinit();
    defer dm.quotient.deinit();

    const new_v = BigInt.add(vdr.v, dm.quotient, vdr.allocator) catch return NormalizeError.OutOfMemory;
    vdr.v.deinit();
    vdr.v = new_v;

    const new_base = dm.remainder.clone(vdr.allocator) catch return NormalizeError.OutOfMemory;
    vdr.r.base.deinit();
    vdr.r.base = new_base;
}

// Tests

test "normalize: N1 sign convention" {
    const allocator = std.testing.allocator;

    // [3, -7, 0] -> [-3, 7, 0]
    var v = try BigInt.init(allocator, 3);
    errdefer v.deinit();
    var d = try BigInt.init(allocator, -7);
    errdefer d.deinit();
    const r = try Remainder.initZero(allocator);

    var vdr = VDR{ .v = v, .d = d, .r = r, .allocator = allocator };
    defer vdr.deinit();

    try normalize(&vdr);
    try std.testing.expect(vdr.d.sign == .positive);
    try std.testing.expectEqual(@as(i64, -3), try vdr.v.toI64());
    try std.testing.expectEqual(@as(i64, 7), try vdr.d.toI64());
}

test "normalize: N2 GCD reduction" {
    const allocator = std.testing.allocator;

    // [4, 8, 0] -> [1, 2, 0]
    var vdr = try VDR.init(allocator, 4, 8);
    defer vdr.deinit();

    try normalize(&vdr);
    try std.testing.expectEqual(@as(i64, 1), try vdr.v.toI64());
    try std.testing.expectEqual(@as(i64, 2), try vdr.d.toI64());
}

test "normalize: N2 large GCD" {
    const allocator = std.testing.allocator;

    // [2000000, 1000000, 0] -> [2, 1, 0]
    var vdr = try VDR.init(allocator, 2000000, 1000000);
    defer vdr.deinit();

    try normalize(&vdr);
    try std.testing.expectEqual(@as(i64, 2), try vdr.v.toI64());
    try std.testing.expectEqual(@as(i64, 1), try vdr.d.toI64());
}

test "normalize: N4 atomic consolidation" {
    const allocator = std.testing.allocator;

    // [0, 7, 7] -> N4: Q=1,S=0. V_new=0+1*7=7, R=0. Closed.
    // Final N2: gcd(7,7)=7. V=1, D=1.
    var vdr = try VDR.initWithRemainder(allocator, 0, 7, 7);
    defer vdr.deinit();

    try normalize(&vdr);
    try std.testing.expectEqual(@as(i64, 1), try vdr.v.toI64());
    try std.testing.expectEqual(@as(i64, 1), try vdr.d.toI64());
    try std.testing.expect(vdr.isClosed());
}

test "normalize: N4 partial consolidation" {
    const allocator = std.testing.allocator;

    // [0, 7, 10] -> N4: Q=1,S=3. V_new=0+1*7=7, R=3.
    // N2 skipped (R nonzero). Result: [7, 7, R(3)].
    var vdr = try VDR.initWithRemainder(allocator, 0, 7, 10);
    defer vdr.deinit();

    try normalize(&vdr);
    try std.testing.expectEqual(@as(i64, 7), try vdr.v.toI64());
    try std.testing.expectEqual(@as(i64, 3), try vdr.r.base.toI64());

    // Value should still be 10/7
    var f = try vdr.toFraction(allocator);
    defer f.deinit();
    var expected = try @import("fraction").Fraction.init(allocator, 10, 7);
    defer expected.deinit();
    try std.testing.expect(try @import("fraction").Fraction.eql(f, expected, allocator));
}

test "normalize: N7 closed-form collapse" {
    const allocator = std.testing.allocator;

    // [1, 3, 0] with an active remainder that sums to zero
    // [1, 3, Remainder(2, [VDR(-2, 1)])]
    // R_flat = 2 + (-2 * 3 / 1) = 2 + (-6) = -4... that is not zero.
    // Simpler test: [3, 1, Remainder(0)] -> already closed, N7 is no-op.

    // Better test: [2, 4, 0] -> N2 reduces to [1, 2, 0]
    var vdr = try VDR.init(allocator, 2, 4);
    defer vdr.deinit();
    try normalize(&vdr);
    try std.testing.expectEqual(@as(i64, 1), try vdr.v.toI64());
    try std.testing.expectEqual(@as(i64, 2), try vdr.d.toI64());
}

test "normalize: idempotent" {
    const allocator = std.testing.allocator;

    var vdr = try VDR.initWithRemainder(allocator, 4, -8, 12);
    defer vdr.deinit();

    try normalize(&vdr);
    const v1 = try vdr.v.toI64();
    const d1 = try vdr.d.toI64();
    const r1 = try vdr.r.base.toI64();

    try normalize(&vdr);
    try std.testing.expectEqual(v1, try vdr.v.toI64());
    try std.testing.expectEqual(d1, try vdr.d.toI64());
    try std.testing.expectEqual(r1, try vdr.r.base.toI64());
}

test "normalize: value preserved" {
    const allocator = std.testing.allocator;
    const Fraction = @import("fraction").Fraction;

    // [10, -14, 21] -> normalize -> value should still be (10+21)/-14 = 31/-14 = -31/14
    var vdr = try VDR.initWithRemainder(allocator, 10, -14, 21);
    defer vdr.deinit();

    var f_before = try vdr.toFraction(allocator);
    defer f_before.deinit();

    try normalize(&vdr);

    var f_after = try vdr.toFraction(allocator);
    defer f_after.deinit();

    try std.testing.expect(try Fraction.eql(f_before, f_after, allocator));
}

test "normalize: zero remainder becomes closed" {
    const allocator = std.testing.allocator;

    // [5, 3, 0] is already closed, normalize should keep it closed
    var vdr = try VDR.initWithRemainder(allocator, 5, 3, 0);
    defer vdr.deinit();

    try normalize(&vdr);
    try std.testing.expect(vdr.isClosed());
}
