// remainder.zig
//
// Remainder type for VDR triples.  Three forms:
//   Atomic:    a single BigInt integer component
//   Composite: BigInt base plus child VDR objects
//   Functional: reserved for Turn 4 (newton.zig)
//
// Remainder is interpreted within the parent VDR's denominator frame.
// It is divided by D, not added externally.

const std = @import("std");
const Allocator = std.mem.Allocator;
const bigint_mod = @import("../fraction/bigint.zig");
const BigInt = bigint_mod.BigInt;
const Sign = bigint_mod.Sign;

// Forward declaration: VDR is defined in core.zig, which imports this file.
// We break the cycle by storing children as an opaque slice and providing
// typed access through core.zig.  Each child is stored as a VDRStorage blob.
// core.zig provides the bridge functions.

// Opaque storage for one VDR child.  Sized and aligned to match VDR.
// core.zig sets these values at comptime and provides typed access.
pub const VDR_STORAGE_SIZE: usize = 128; // Conservative upper bound, adjusted by core.zig if needed
pub const VDR_STORAGE_ALIGN: usize = 8;

pub const VDRStorage = struct {
    data: [VDR_STORAGE_SIZE]u8 align(VDR_STORAGE_ALIGN) = undefined,
};

pub const RemainderError = error{
    OutOfMemory,
    DivisionByZero,
    Overflow,
};

pub const Remainder = struct {
    base: BigInt,
    children: []VDRStorage,
    allocator: Allocator,

    // -- Construction --

    pub fn initZero(allocator: Allocator) RemainderError!Remainder {
        const base = BigInt.initZero(allocator) catch return RemainderError.OutOfMemory;
        return Remainder{
            .base = base,
            .children = &.{},
            .allocator = allocator,
        };
    }

    pub fn initAtomic(allocator: Allocator, value: i64) RemainderError!Remainder {
        const base = BigInt.init(allocator, value) catch return RemainderError.OutOfMemory;
        return Remainder{
            .base = base,
            .children = &.{},
            .allocator = allocator,
        };
    }

    pub fn initAtomicBigInt(allocator: Allocator, value: BigInt) RemainderError!Remainder {
        const base = value.clone(allocator) catch return RemainderError.OutOfMemory;
        return Remainder{
            .base = base,
            .children = &.{},
            .allocator = allocator,
        };
    }

    // Create a composite remainder with a base integer and child VDR objects.
    // Children are provided as raw VDRStorage bytes.  Caller must have written
    // valid VDR data into each slot using core.zig bridge functions.
    pub fn initComposite(allocator: Allocator, base_val: i64, children: []const VDRStorage) RemainderError!Remainder {
        var base = BigInt.init(allocator, base_val) catch return RemainderError.OutOfMemory;
        errdefer base.deinit();

        var owned_children: []VDRStorage = &.{};
        if (children.len > 0) {
            owned_children = allocator.alloc(VDRStorage, children.len) catch return RemainderError.OutOfMemory;
            @memcpy(owned_children, children);
        }

        return Remainder{
            .base = base,
            .children = owned_children,
            .allocator = allocator,
        };
    }

    pub fn initCompositeBigInt(allocator: Allocator, base: BigInt, children: []const VDRStorage) RemainderError!Remainder {
        var base_copy = base.clone(allocator) catch return RemainderError.OutOfMemory;
        errdefer base_copy.deinit();

        var owned_children: []VDRStorage = &.{};
        if (children.len > 0) {
            owned_children = allocator.alloc(VDRStorage, children.len) catch return RemainderError.OutOfMemory;
            @memcpy(owned_children, children);
        }

        return Remainder{
            .base = base_copy,
            .children = owned_children,
            .allocator = allocator,
        };
    }

    // -- Destruction --

    // Free base and children.  Each child VDR must be deinited through core.zig
    // bridge before calling this, or use deinitDeep which does both.
    pub fn deinitShallow(self: *Remainder) void {
        self.base.deinit();
        if (self.children.len > 0) {
            self.allocator.free(self.children);
        }
        self.children = &.{};
    }

    // -- Predicates --

    pub fn isZero(self: Remainder) bool {
        return self.base.isZero() and self.children.len == 0;
    }

    pub fn isAtomic(self: Remainder) bool {
        return self.children.len == 0;
    }

    pub fn childCount(self: Remainder) usize {
        return self.children.len;
    }

    // -- Operations --

    // Negate: negate the base.  Children are negated by core.zig bridge.
    // This only negates the atomic base.  For full negation of a composite
    // remainder, use core.zig negateRemainder which handles children.
    pub fn negateBase(self: Remainder, allocator: Allocator) RemainderError!Remainder {
        var neg_base = self.base.negate(allocator) catch return RemainderError.OutOfMemory;

        // Clone children array (shallow copy of storage bytes)
        var new_children: []VDRStorage = &.{};
        if (self.children.len > 0) {
            new_children = allocator.alloc(VDRStorage, self.children.len) catch {
                neg_base.deinit();
                return RemainderError.OutOfMemory;
            };
            @memcpy(new_children, self.children);
        }

        return Remainder{
            .base = neg_base,
            .children = new_children,
            .allocator = allocator,
        };
    }

    // Structural equality: base and children match slot-by-slot.
    // Children are compared as raw bytes.  For value equality, use
    // core.zig which normalizes first.
    pub fn structuralEql(a: Remainder, b: Remainder) bool {
        if (!BigInt.eql(a.base, b.base)) return false;
        if (a.children.len != b.children.len) return false;

        for (a.children, b.children) |ac, bc| {
            if (!std.mem.eql(u8, &ac.data, &bc.data)) return false;
        }
        return true;
    }

    // Clone the base only.  Children must be deep-cloned through core.zig.
    pub fn cloneShallow(self: Remainder, allocator: Allocator) RemainderError!Remainder {
        var base_copy = self.base.clone(allocator) catch return RemainderError.OutOfMemory;
        errdefer base_copy.deinit();

        var new_children: []VDRStorage = &.{};
        if (self.children.len > 0) {
            new_children = allocator.alloc(VDRStorage, self.children.len) catch {
                return RemainderError.OutOfMemory;
            };
            @memcpy(new_children, self.children);
        }

        return Remainder{
            .base = base_copy,
            .children = new_children,
            .allocator = allocator,
        };
    }

    // Combine two atomic remainders: a.base + sign * b.base.
    // sign is 1 for addition, -1 for subtraction.
    // Only valid for atomic remainders (no children).
    pub fn combineAtomic(a: Remainder, b: Remainder, sign: i8, allocator: Allocator) RemainderError!Remainder {
        if (sign >= 0) {
            const new_base = BigInt.add(a.base, b.base, allocator) catch return RemainderError.OutOfMemory;
            return Remainder{
                .base = new_base,
                .children = &.{},
                .allocator = allocator,
            };
        } else {
            const new_base = BigInt.sub(a.base, b.base, allocator) catch return RemainderError.OutOfMemory;
            return Remainder{
                .base = new_base,
                .children = &.{},
                .allocator = allocator,
            };
        }
    }

    // Lift: scale the base by factor k.  For composite remainders,
    // children must also be lifted through core.zig bridge.
    pub fn liftBase(self: Remainder, k: BigInt, allocator: Allocator) RemainderError!Remainder {
        var new_base = BigInt.mul(self.base, k, allocator) catch return RemainderError.OutOfMemory;
        errdefer new_base.deinit();

        var new_children: []VDRStorage = &.{};
        if (self.children.len > 0) {
            new_children = allocator.alloc(VDRStorage, self.children.len) catch {
                return RemainderError.OutOfMemory;
            };
            @memcpy(new_children, self.children);
        }

        return Remainder{
            .base = new_base,
            .children = new_children,
            .allocator = allocator,
        };
    }
};

// Tests

test "Remainder: zero" {
    const allocator = std.testing.allocator;

    var r = try Remainder.initZero(allocator);
    defer r.deinitShallow();
    try std.testing.expect(r.isZero());
    try std.testing.expect(r.isAtomic());
    try std.testing.expectEqual(@as(usize, 0), r.childCount());
}

test "Remainder: atomic" {
    const allocator = std.testing.allocator;

    var r = try Remainder.initAtomic(allocator, 42);
    defer r.deinitShallow();
    try std.testing.expect(!r.isZero());
    try std.testing.expect(r.isAtomic());
    try std.testing.expectEqual(@as(i64, 42), try r.base.toI64());
}

test "Remainder: combineAtomic add" {
    const allocator = std.testing.allocator;

    var a = try Remainder.initAtomic(allocator, 3);
    defer a.deinitShallow();
    var b = try Remainder.initAtomic(allocator, 4);
    defer b.deinitShallow();

    var c = try Remainder.combineAtomic(a, b, 1, allocator);
    defer c.deinitShallow();
    try std.testing.expectEqual(@as(i64, 7), try c.base.toI64());
}

test "Remainder: combineAtomic subtract" {
    const allocator = std.testing.allocator;

    var a = try Remainder.initAtomic(allocator, 10);
    defer a.deinitShallow();
    var b = try Remainder.initAtomic(allocator, 3);
    defer b.deinitShallow();

    var c = try Remainder.combineAtomic(a, b, -1, allocator);
    defer c.deinitShallow();
    try std.testing.expectEqual(@as(i64, 7), try c.base.toI64());
}

test "Remainder: liftBase" {
    const allocator = std.testing.allocator;

    var r = try Remainder.initAtomic(allocator, 5);
    defer r.deinitShallow();

    var k = try BigInt.init(allocator, 3);
    defer k.deinit();

    var lifted = try r.liftBase(k, allocator);
    defer lifted.deinitShallow();
    try std.testing.expectEqual(@as(i64, 15), try lifted.base.toI64());
}

test "Remainder: negateBase" {
    const allocator = std.testing.allocator;

    var r = try Remainder.initAtomic(allocator, 7);
    defer r.deinitShallow();

    var neg = try r.negateBase(allocator);
    defer neg.deinitShallow();
    try std.testing.expectEqual(@as(i64, -7), try neg.base.toI64());
}

test "Remainder: structuralEql" {
    const allocator = std.testing.allocator;

    var a = try Remainder.initAtomic(allocator, 5);
    defer a.deinitShallow();
    var b = try Remainder.initAtomic(allocator, 5);
    defer b.deinitShallow();
    var c = try Remainder.initAtomic(allocator, 6);
    defer c.deinitShallow();

    try std.testing.expect(Remainder.structuralEql(a, b));
    try std.testing.expect(!Remainder.structuralEql(a, c));
}

test "Remainder: cloneShallow" {
    const allocator = std.testing.allocator;

    var r = try Remainder.initAtomic(allocator, 42);
    defer r.deinitShallow();

    var c = try r.cloneShallow(allocator);
    defer c.deinitShallow();

    try std.testing.expect(Remainder.structuralEql(r, c));
    try std.testing.expect(r.base.limbs.ptr != c.base.limbs.ptr);
}
