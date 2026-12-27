// level.zig
//
// Universe level expressions for the type-checking kernel.
// Levels: Zero, Succ(l), Max(a,b), IMax(a,b), Param(index).
//
// imax(u, v) = 0 when v normalizes to zero, otherwise max(u, v).
// All heap-allocated through arena allocator.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const LevelKind = enum(i32) {
    zero = 0,
    succ = 1,
    max = 2,
    imax = 3,
    param = 4,
};

pub const Level = struct {
    kind: LevelKind,
    pred: ?*Level = null, // succ: predecessor
    left: ?*Level = null, // max, imax: left operand
    right: ?*Level = null, // max, imax: right operand
    param_index: u32 = 0, // param: index into universe parameter list
    allocator: Allocator,

    // -- Construction --

    pub fn initZero(allocator: Allocator) !*Level {
        const lvl = try allocator.create(Level);
        lvl.* = Level{
            .kind = .zero,
            .allocator = allocator,
        };
        return lvl;
    }

    pub fn initSucc(allocator: Allocator, pred: *Level) !*Level {
        const lvl = try allocator.create(Level);
        lvl.* = Level{
            .kind = .succ,
            .pred = pred,
            .allocator = allocator,
        };
        return lvl;
    }

    pub fn initMax(allocator: Allocator, a: *Level, b: *Level) !*Level {
        const lvl = try allocator.create(Level);
        lvl.* = Level{
            .kind = .max,
            .left = a,
            .right = b,
            .allocator = allocator,
        };
        return lvl;
    }

    pub fn initIMax(allocator: Allocator, a: *Level, b: *Level) !*Level {
        const lvl = try allocator.create(Level);
        lvl.* = Level{
            .kind = .imax,
            .left = a,
            .right = b,
            .allocator = allocator,
        };
        return lvl;
    }

    pub fn initParam(allocator: Allocator, index: u32) !*Level {
        const lvl = try allocator.create(Level);
        lvl.* = Level{
            .kind = .param,
            .param_index = index,
            .allocator = allocator,
        };
        return lvl;
    }

    // Create a concrete level from an integer: Succ^n(Zero).
    pub fn initFromInt(allocator: Allocator, n: u32) !*Level {
        var current = try initZero(allocator);
        var i: u32 = 0;
        while (i < n) : (i += 1) {
            current = try initSucc(allocator, current);
        }
        return current;
    }

    // -- Predicates --

    pub fn isZero(self: *const Level) bool {
        return self.kind == .zero;
    }

    pub fn isParam(self: *const Level) bool {
        return self.kind == .param;
    }

    // Check if this level reduces to zero (no params, all concrete).
    pub fn isDefinitelyZero(self: *const Level) bool {
        return self.kind == .zero;
    }

    // -- Structural equality --

    pub fn eql(a: *const Level, b: *const Level) bool {
        if (a.kind != b.kind) return false;
        switch (a.kind) {
            .zero => return true,
            .succ => {
                if (a.pred == null or b.pred == null) return false;
                return eql(a.pred.?, b.pred.?);
            },
            .max, .imax => {
                if (a.left == null or b.left == null) return false;
                if (a.right == null or b.right == null) return false;
                return eql(a.left.?, b.left.?) and eql(a.right.?, b.right.?);
            },
            .param => return a.param_index == b.param_index,
        }
    }

    // -- Evaluation --

    // Evaluate a concrete level (no params) to an integer.
    // Returns null if the level contains params.
    pub fn toInt(self: *const Level) ?u64 {
        switch (self.kind) {
            .zero => return 0,
            .succ => {
                if (self.pred) |p| {
                    const pval = p.toInt() orelse return null;
                    return pval + 1;
                }
                return null;
            },
            .max => {
                if (self.left == null or self.right == null) return null;
                const lval = self.left.?.toInt() orelse return null;
                const rval = self.right.?.toInt() orelse return null;
                return @max(lval, rval);
            },
            .imax => {
                if (self.left == null or self.right == null) return null;
                const rval = self.right.?.toInt() orelse return null;
                // imax(u, 0) = 0
                if (rval == 0) return 0;
                const lval = self.left.?.toInt() orelse return null;
                return @max(lval, rval);
            },
            .param => return null,
        }
    }

    // Substitute universe parameters: replace Param(i) with params[i].
    // Returns a new Level in the given allocator.
    pub fn substParams(self: *const Level, params: []const *Level, allocator: Allocator) !*Level {
        switch (self.kind) {
            .zero => return initZero(allocator),
            .succ => {
                const sub_pred = try self.pred.?.substParams(params, allocator);
                return initSucc(allocator, sub_pred);
            },
            .max => {
                const sub_left = try self.left.?.substParams(params, allocator);
                const sub_right = try self.right.?.substParams(params, allocator);
                return initMax(allocator, sub_left, sub_right);
            },
            .imax => {
                const sub_left = try self.left.?.substParams(params, allocator);
                const sub_right = try self.right.?.substParams(params, allocator);
                return initIMax(allocator, sub_left, sub_right);
            },
            .param => {
                if (self.param_index < params.len) {
                    // Deep copy the substituted level
                    return cloneLevel(params[self.param_index], allocator);
                }
                // Out of range param: keep as-is
                return initParam(allocator, self.param_index);
            },
        }
    }

    // Deep clone a Level tree.
    pub fn cloneLevel(src: *const Level, allocator: Allocator) !*Level {
        switch (src.kind) {
            .zero => return initZero(allocator),
            .succ => return initSucc(allocator, try cloneLevel(src.pred.?, allocator)),
            .max => return initMax(allocator, try cloneLevel(src.left.?, allocator), try cloneLevel(src.right.?, allocator)),
            .imax => return initIMax(allocator, try cloneLevel(src.left.?, allocator), try cloneLevel(src.right.?, allocator)),
            .param => return initParam(allocator, src.param_index),
        }
    }

    // Check if level a <= level b (for concrete levels without params).
    // Returns null if either contains params.
    pub fn leq(a: *const Level, b: *const Level) ?bool {
        const a_val = a.toInt() orelse return null;
        const b_val = b.toInt() orelse return null;
        return a_val <= b_val;
    }
};

// Tests

test "Level: zero" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var z = try Level.initZero(a);
    try std.testing.expect(z.isZero());
    try std.testing.expectEqual(@as(?u64, 0), z.toInt());
}

test "Level: succ" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var l = try Level.initFromInt(a, 3);
    try std.testing.expectEqual(@as(?u64, 3), l.toInt());
}

test "Level: max" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const l2 = try Level.initFromInt(a, 2);
    const l5 = try Level.initFromInt(a, 5);
    var m = try Level.initMax(a, l2, l5);
    try std.testing.expectEqual(@as(?u64, 5), m.toInt());
}

test "Level: imax with zero" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const l5 = try Level.initFromInt(a, 5);
    const l0 = try Level.initZero(a);
    // imax(5, 0) = 0
    var im = try Level.initIMax(a, l5, l0);
    try std.testing.expectEqual(@as(?u64, 0), im.toInt());
}

test "Level: imax with nonzero" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const l2 = try Level.initFromInt(a, 2);
    const l5 = try Level.initFromInt(a, 5);
    // imax(2, 5) = max(2, 5) = 5
    var im = try Level.initIMax(a, l2, l5);
    try std.testing.expectEqual(@as(?u64, 5), im.toInt());
}

test "Level: param returns null for toInt" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var p = try Level.initParam(a, 0);
    try std.testing.expectEqual(@as(?u64, null), p.toInt());
}

test "Level: substParams" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // Succ(Param(0)) with Param(0) = 3 => Succ(3) = 4
    const p0 = try Level.initParam(a, 0);
    var succ_p = try Level.initSucc(a, p0);

    const l3 = try Level.initFromInt(a, 3);
    var params = [_]*Level{l3};
    var result = try succ_p.substParams(&params, a);
    try std.testing.expectEqual(@as(?u64, 4), result.toInt());
}

test "Level: eql" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const l2a = try Level.initFromInt(a, 2);
    const l2b = try Level.initFromInt(a, 2);
    const l3 = try Level.initFromInt(a, 3);

    try std.testing.expect(Level.eql(l2a, l2b));
    try std.testing.expect(!Level.eql(l2a, l3));
}

test "Level: leq" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const l2 = try Level.initFromInt(a, 2);
    const l5 = try Level.initFromInt(a, 5);

    try std.testing.expectEqual(@as(?bool, true), Level.leq(l2, l5));
    try std.testing.expectEqual(@as(?bool, false), Level.leq(l5, l2));
    try std.testing.expectEqual(@as(?bool, true), Level.leq(l2, l2));
}

test "Level: clone" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const orig = try Level.initFromInt(a, 3);
    const copy = try Level.cloneLevel(orig, a);
    try std.testing.expect(Level.eql(orig, copy));
    try std.testing.expect(orig != copy); // Different pointers
}
