// core.zig
//
// VDR triple: Value, Denominator, Remainder.
// Every value is [V, D, R] where V and D are BigInts and R is a Remainder.
// When R is zero the object is closed and equals V/D.
// When R is nonzero the object is active and equals (V + R) / D.

const std = @import("std");
const Allocator = std.mem.Allocator;
const bigint_mod = @import("bigint");
const BigInt = bigint_mod.BigInt;
const Sign = bigint_mod.Sign;
const fraction_mod = @import("fraction");
const Fraction = fraction_mod.Fraction;
const remainder_mod = @import("remainder.zig");
const Remainder = remainder_mod.Remainder;
const VDRStorage = remainder_mod.VDRStorage;

pub const VDRError = error{
    DivisionByZero,
    OutOfMemory,
    Overflow,
    ZeroDenominator,
};

pub const VDR = struct {
    v: BigInt,
    d: BigInt,
    r: Remainder,
    allocator: Allocator,

    // -- Construction --

    // Create a closed VDR from two i64 values.  d must not be zero.
    pub fn init(allocator: Allocator, v_val: i64, d_val: i64) VDRError!VDR {
        if (d_val == 0) return VDRError.ZeroDenominator;

        var v = BigInt.init(allocator, v_val) catch return VDRError.OutOfMemory;
        errdefer v.deinit();
        var d = BigInt.init(allocator, d_val) catch return VDRError.OutOfMemory;
        errdefer d.deinit();
        const r = Remainder.initZero(allocator) catch return VDRError.OutOfMemory;

        return VDR{
            .v = v,
            .d = d,
            .r = r,
            .allocator = allocator,
        };
    }

    // Create an active VDR with an atomic remainder.
    pub fn initWithRemainder(allocator: Allocator, v_val: i64, d_val: i64, r_val: i64) VDRError!VDR {
        if (d_val == 0) return VDRError.ZeroDenominator;

        var v = BigInt.init(allocator, v_val) catch return VDRError.OutOfMemory;
        errdefer v.deinit();
        var d = BigInt.init(allocator, d_val) catch return VDRError.OutOfMemory;
        errdefer d.deinit();
        const r = Remainder.initAtomic(allocator, r_val) catch return VDRError.OutOfMemory;

        return VDR{
            .v = v,
            .d = d,
            .r = r,
            .allocator = allocator,
        };
    }

    // Create a VDR from BigInt values.  Takes ownership of v and d.
    // Remainder is cloned.
    pub fn initFromBigInt(allocator: Allocator, v: BigInt, d: BigInt, r: Remainder) VDRError!VDR {
        if (d.isZero()) return VDRError.ZeroDenominator;

        const r_clone = r.cloneShallow(allocator) catch return VDRError.OutOfMemory;

        return VDR{
            .v = v,
            .d = d,
            .r = r_clone,
            .allocator = allocator,
        };
    }

    // Create a closed VDR from a Fraction.
    pub fn initFromFraction(allocator: Allocator, f: Fraction) VDRError!VDR {
        var v = f.num.clone(allocator) catch return VDRError.OutOfMemory;
        errdefer v.deinit();
        var d = f.den.clone(allocator) catch return VDRError.OutOfMemory;
        errdefer d.deinit();
        const r = Remainder.initZero(allocator) catch return VDRError.OutOfMemory;

        return VDR{
            .v = v,
            .d = d,
            .r = r,
            .allocator = allocator,
        };
    }

    // Create a closed VDR representing zero: [0, 1, 0]
    pub fn initZero(allocator: Allocator) VDRError!VDR {
        return init(allocator, 0, 1);
    }

    // Create a closed VDR representing one: [1, 1, 0]
    pub fn initOne(allocator: Allocator) VDRError!VDR {
        return init(allocator, 1, 1);
    }

    // -- Destruction --

    pub fn deinit(self: *VDR) void {
        // Deinit children first (deep)
        deinitChildren(&self.r);
        self.r.deinitShallow();
        self.v.deinit();
        self.d.deinit();
    }

    fn deinitChildren(r: *Remainder) void {
        for (r.children) |*child_storage| {
            var child = storageToVDR(child_storage);
            child.deinit();
        }
    }

    // -- Clone --

    pub fn clone(self: VDR, allocator: Allocator) VDRError!VDR {
        var v = self.v.clone(allocator) catch return VDRError.OutOfMemory;
        errdefer v.deinit();
        var d = self.d.clone(allocator) catch return VDRError.OutOfMemory;
        errdefer d.deinit();
        const r = try cloneRemainder(self.r, allocator);

        return VDR{
            .v = v,
            .d = d,
            .r = r,
            .allocator = allocator,
        };
    }

    fn cloneRemainder(r: Remainder, allocator: Allocator) VDRError!Remainder {
        var base = r.base.clone(allocator) catch return VDRError.OutOfMemory;
        errdefer base.deinit();

        var new_children: []VDRStorage = &.{};
        if (r.children.len > 0) {
            new_children = allocator.alloc(VDRStorage, r.children.len) catch return VDRError.OutOfMemory;
            errdefer allocator.free(new_children);

            for (r.children, new_children) |*src_storage, *dst_storage| {
                const src_vdr = storageToVDRConst(src_storage);
                var child_clone = try src_vdr.clone(allocator);
                vdrToStorage(&child_clone, dst_storage);
            }
        }

        return Remainder{
            .base = base,
            .children = new_children,
            .allocator = allocator,
        };
    }

    // -- Predicates --

    pub fn isClosed(self: VDR) bool {
        return self.r.isZero();
    }

    pub fn isActive(self: VDR) bool {
        return !self.r.isZero();
    }

    pub fn isValueZero(self: VDR) bool {
        return self.v.isZero() and self.r.isZero();
    }

    // -- Equality --

    // Structural equality: slot-by-slot match without normalization.
    pub fn structuralEql(a: VDR, b: VDR) bool {
        if (!BigInt.eql(a.v, b.v)) return false;
        if (!BigInt.eql(a.d, b.d)) return false;
        return structuralEqlRemainder(a.r, b.r);
    }

    fn structuralEqlRemainder(a: Remainder, b: Remainder) bool {
        if (!BigInt.eql(a.base, b.base)) return false;
        if (a.children.len != b.children.len) return false;

        for (a.children, b.children) |*ac, *bc| {
            const a_vdr = storageToVDRConst(ac);
            const b_vdr = storageToVDRConst(bc);
            if (!structuralEql(a_vdr.*, b_vdr.*)) return false;
        }
        return true;
    }

    // -- Conversion --

    // Convert to Fraction.  Exact for closed VDR.  For active VDR, flattens
    // the remainder tree into the numerator (legacy projection).
    pub fn toFraction(self: VDR, allocator: Allocator) VDRError!Fraction {
        if (self.isClosed()) {
            var num = self.v.clone(allocator) catch return VDRError.OutOfMemory;
            errdefer num.deinit();
            const den = self.d.clone(allocator) catch return VDRError.OutOfMemory;
            return Fraction.initFromBigInt(allocator, num, den) catch return VDRError.OutOfMemory;
        }

        // Active: compute value as V/D + remainderToFraction(R, D)
        // Start with V/D
        var v_num = self.v.clone(allocator) catch return VDRError.OutOfMemory;
        errdefer v_num.deinit();
        var v_den = self.d.clone(allocator) catch return VDRError.OutOfMemory;
        errdefer v_den.deinit();
        var result = Fraction.initFromBigInt(allocator, v_num, v_den) catch return VDRError.OutOfMemory;
        errdefer result.deinit();

        // Add R.base / D
        if (!self.r.base.isZero()) {
            var r_num = self.r.base.clone(allocator) catch return VDRError.OutOfMemory;
            errdefer r_num.deinit();
            const r_den = self.d.clone(allocator) catch return VDRError.OutOfMemory;
            var r_frac = Fraction.initFromBigInt(allocator, r_num, r_den) catch return VDRError.OutOfMemory;
            defer r_frac.deinit();
            const new_result = Fraction.add(result, r_frac, allocator) catch return VDRError.OutOfMemory;
            result.deinit();
            result = new_result;
        }

        // Add each child's value / D
        for (self.r.children) |*child_storage| {
            const child = storageToVDRConst(child_storage);
            var child_frac = try child.toFraction(allocator);
            defer child_frac.deinit();
            // child_frac is the child's value. Divide by parent D.
            var d_num = BigInt.initOne(allocator) catch return VDRError.OutOfMemory;
            errdefer d_num.deinit();
            const d_den = self.d.clone(allocator) catch return VDRError.OutOfMemory;
            var d_frac = Fraction.initFromBigInt(allocator, d_num, d_den) catch return VDRError.OutOfMemory;
            defer d_frac.deinit();
            var child_contrib = Fraction.mul(child_frac, d_frac, allocator) catch return VDRError.OutOfMemory;
            defer child_contrib.deinit();
            const new_result = Fraction.add(result, child_contrib, allocator) catch return VDRError.OutOfMemory;
            result.deinit();
            result = new_result;
        }

        return result;
    }

    // Flatten a remainder tree into a single BigInt value relative to the parent D.
    // For atomic remainder: just the base value.
    // For composite: base + sum of (child.V + child.R_flat) * (D / child.D) for each child.
    fn flattenRemainder(r: Remainder, parent_d: BigInt, allocator: Allocator) VDRError!BigInt {
        var total = r.base.clone(allocator) catch return VDRError.OutOfMemory;
        errdefer total.deinit();

        for (r.children) |*child_storage| {
            const child = storageToVDRConst(child_storage);

            // Child contributes: (child.V + child.R_flat) / child.D relative to parent frame
            // But remainder children are already in the parent's D frame by definition.
            // The child VDR value is child.V / child.D + child.R / child.D
            // In the parent frame, this becomes a fraction with numerator (child.V + child.R_flat) and denominator child.D

            var child_r_flat = try flattenRemainder(child.r, child.d, allocator);
            defer child_r_flat.deinit();

            var child_num = BigInt.add(child.v, child_r_flat, allocator) catch return VDRError.OutOfMemory;
            defer child_num.deinit();

            // The child contributes child_num / child.D to the parent remainder
            // We need to express this relative to parent_d:
            // contribution = child_num * (parent_d / child.D) if parent_d is divisible by child.D
            // For now: contribution = child_num * parent_d / child.D
            // This keeps everything in integer arithmetic
            var scaled = BigInt.mul(child_num, parent_d, allocator) catch return VDRError.OutOfMemory;
            defer scaled.deinit();

            var dm = BigInt.divmod(scaled, child.d, allocator) catch return VDRError.OutOfMemory;
            defer dm.remainder.deinit();
            defer dm.quotient.deinit();

            // Add the integer part (quotient) to total
            const new_total = BigInt.add(total, dm.quotient, allocator) catch return VDRError.OutOfMemory;
            total.deinit();
            total = new_total;
        }

        return total;
    }

    // Lossy conversion to f64.
    pub fn toFloat(self: VDR, allocator: Allocator) VDRError!f64 {
        var f = try self.toFraction(allocator);
        defer f.deinit();
        return f.toFloat();
    }

    // -- Storage bridge --
    // These functions convert between VDR and VDRStorage for remainder children.

    pub fn vdrToStorage(vdr: *VDR, storage: *VDRStorage) void {
        const bytes = std.mem.asBytes(vdr);
        @memcpy(storage.data[0..bytes.len], bytes);
    }

    pub fn storageToVDR(storage: *VDRStorage) *VDR {
        return @ptrCast(@alignCast(&storage.data));
    }

    pub fn storageToVDRConst(storage: *const VDRStorage) *const VDR {
        return @ptrCast(@alignCast(&storage.data));
    }

    // Create a VDRStorage from a VDR by moving.  The VDR should not be used
    // after this call (its fields are now owned by the storage).
    pub fn moveToStorage(vdr: VDR) VDRStorage {
        var storage = VDRStorage{};
        const bytes = std.mem.asBytes(&vdr);
        @memcpy(storage.data[0..bytes.len], bytes);
        return storage;
    }

    // Create a VDR from storage by copying the bytes.  The storage still holds
    // a copy.  Use this for read access; the caller does NOT own the result
    // and must not deinit it.
    pub fn readFromStorage(storage: *const VDRStorage) VDR {
        return storageToVDRConst(storage).*;
    }
};

// Tests

test "VDR: init closed" {
    const allocator = std.testing.allocator;

    // [3, 7, 0] = 3/7
    var a = try VDR.init(allocator, 3, 7);
    defer a.deinit();
    try std.testing.expect(a.isClosed());
    try std.testing.expect(!a.isActive());

    var f = try a.toFraction(allocator);
    defer f.deinit();
    try std.testing.expectEqual(@as(i64, 3), try f.num.toI64());
    try std.testing.expectEqual(@as(u64, 7), try f.den.toU64());
}

test "VDR: init with remainder" {
    const allocator = std.testing.allocator;

    // [1, 3, 1] = (1+1)/3 = 2/3
    var a = try VDR.initWithRemainder(allocator, 1, 3, 1);
    defer a.deinit();
    try std.testing.expect(a.isActive());
    try std.testing.expect(!a.isClosed());

    var f = try a.toFraction(allocator);
    defer f.deinit();
    try std.testing.expectEqual(@as(i64, 2), try f.num.toI64());
    try std.testing.expectEqual(@as(u64, 3), try f.den.toU64());
}

test "VDR: initZero" {
    const allocator = std.testing.allocator;

    var z = try VDR.initZero(allocator);
    defer z.deinit();
    try std.testing.expect(z.isClosed());
    try std.testing.expect(z.isValueZero());
}

test "VDR: initOne" {
    const allocator = std.testing.allocator;

    var one = try VDR.initOne(allocator);
    defer one.deinit();
    try std.testing.expect(one.isClosed());

    var f = try one.toFraction(allocator);
    defer f.deinit();
    try std.testing.expectEqual(@as(i64, 1), try f.toI64());
}

test "VDR: clone independence" {
    const allocator = std.testing.allocator;

    var a = try VDR.initWithRemainder(allocator, 5, 3, 2);
    defer a.deinit();

    var b = try a.clone(allocator);
    defer b.deinit();

    try std.testing.expect(VDR.structuralEql(a, b));
    try std.testing.expect(a.v.limbs.ptr != b.v.limbs.ptr);
}

test "VDR: structuralEql" {
    const allocator = std.testing.allocator;

    var a = try VDR.init(allocator, 1, 2);
    defer a.deinit();
    var b = try VDR.init(allocator, 1, 2);
    defer b.deinit();
    var c = try VDR.init(allocator, 2, 4);
    defer c.deinit();

    try std.testing.expect(VDR.structuralEql(a, b));
    // 1/2 and 2/4 are NOT structurally equal
    try std.testing.expect(!VDR.structuralEql(a, c));
}

test "VDR: toFloat" {
    const allocator = std.testing.allocator;

    var half = try VDR.init(allocator, 1, 2);
    defer half.deinit();
    const f = try half.toFloat(allocator);
    try std.testing.expectApproxEqAbs(@as(f64, 0.5), f, 1e-15);
}

test "VDR: initFromFraction" {
    const allocator = std.testing.allocator;

    var frac = try Fraction.init(allocator, 3, 7);
    defer frac.deinit();

    var vdr = try VDR.initFromFraction(allocator, frac);
    defer vdr.deinit();
    try std.testing.expect(vdr.isClosed());

    var f = try vdr.toFraction(allocator);
    defer f.deinit();
    try std.testing.expectEqual(@as(i64, 3), try f.num.toI64());
    try std.testing.expectEqual(@as(u64, 7), try f.den.toU64());
}

test "VDR: zero denominator rejected" {
    const allocator = std.testing.allocator;
    const result = VDR.init(allocator, 1, 0);
    try std.testing.expectError(VDRError.ZeroDenominator, result);
}

test "VDR: remainder with child VDR" {
    const allocator = std.testing.allocator;

    // Build [1, 6, [1, 3, 0]] = (1 + (1/3)) / 6 = (1 + 1*6/3) / 6 = (1 + 2) / 6 = 3/6 = 1/2
    // But remainder children are in parent frame: child contributes child.V/child.D * parent.D
    // Actually: remainder R is added to V, divided by D.
    // For a composite remainder with a child VDR [cv, cd, cr]:
    //   the child contributes cv/cd (plus cr/cd recursively)
    //   this is added to the base, then everything is divided by parent D.
    //
    // So [1, 6, Remainder(0, [VDR(1, 3)])] means:
    //   V=1, D=6, R has base=0 and one child VDR(1,3)
    //   Flatten: R_flat = 0 + (1 * 6 / 3) = 2
    //   total_num = V + R_flat = 1 + 2 = 3
    //   value = 3/6 = 1/2

    const child = try VDR.init(allocator, 1, 3);
    const child_storage = VDR.moveToStorage(child);

    var children = [_]remainder_mod.VDRStorage{child_storage};
    var base_zero = try BigInt.initZero(allocator);
    const r = try Remainder.initCompositeBigInt(
        allocator,
        base_zero,
        &children,
    );
    base_zero.deinit();

    var v = try BigInt.init(allocator, 1);
    errdefer v.deinit();
    var d = try BigInt.init(allocator, 6);
    errdefer d.deinit();

    var vdr = VDR{
        .v = v,
        .d = d,
        .r = r,
        .allocator = allocator,
    };
    defer vdr.deinit();

    var f = try vdr.toFraction(allocator);
    defer f.deinit();
    try std.testing.expectEqual(@as(i64, 1), try f.num.toI64());
    try std.testing.expectEqual(@as(u64, 2), try f.den.toU64());
}
