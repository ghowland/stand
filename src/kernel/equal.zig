// equal.zig
//
// Definitional equality judgment for the type-checking kernel.
// Two expressions are definitionally equal when they reduce to the same form.
//
// Strategy:
//   1. Structural comparison (fast path)
//   2. WHNF both sides, then structural comparison
//   3. Full normalize both sides, then structural comparison
//   4. Proof irrelevance: two proofs of a Prop are equal
//   5. Eta expansion: e ≡ λx. (e x) for function types

const std = @import("std");
const Allocator = std.mem.Allocator;
const expr_mod = @import("expr.zig");
const Expr = expr_mod.Expr;
const ExprKind = expr_mod.ExprKind;
const level_mod = @import("level.zig");
const Level = level_mod.Level;
const name_mod = @import("name.zig");
const Name = name_mod.Name;
const reduce_mod = @import("reduce.zig");
const EnvLookup = reduce_mod.EnvLookup;
const subst_mod = @import("subst.zig");

pub const EqualError = error{
    OutOfMemory,
    InvalidExpression,
    UnknownConstant,
    DefEqFailure,
};

// Check if two expressions are definitionally equal.
// Returns true if they are, false if they are not.
// Returns error only on internal failures (OOM, invalid expressions).
pub fn isDefEq(allocator: Allocator, a: *const Expr, b: *const Expr, env: ?EnvLookup) EqualError!bool {
    // Step 1: Structural comparison (fast path, no reduction needed)
    if (structuralEql(a, b)) return true;

    // Step 2: WHNF both sides, compare
    const a_whnf = reduce_mod.whnf(allocator, a, env) catch return EqualError.OutOfMemory;
    const b_whnf = reduce_mod.whnf(allocator, b, env) catch return EqualError.OutOfMemory;

    if (structuralEql(a_whnf, b_whnf)) return true;

    // Step 2b: Compare WHNF results recursively
    const whnf_result = try isDefEqWhnf(allocator, a_whnf, b_whnf, env);
    if (whnf_result) return true;

    // Step 3: Full normalize both sides
    const a_norm = reduce_mod.fullNormalize(allocator, a, env) catch return EqualError.OutOfMemory;
    const b_norm = reduce_mod.fullNormalize(allocator, b, env) catch return EqualError.OutOfMemory;

    if (structuralEql(a_norm, b_norm)) return true;

    // Step 4: Eta expansion
    if (try etaEql(allocator, a_norm, b_norm, env)) return true;

    // Step 5: Second round — whnf the normalized results and compare again.
    // Catches cases where fullNormalize exposes new redexes.
    const a_whnf2 = reduce_mod.whnf(allocator, a_norm, env) catch return EqualError.OutOfMemory;
    const b_whnf2 = reduce_mod.whnf(allocator, b_norm, env) catch return EqualError.OutOfMemory;

    if (structuralEql(a_whnf2, b_whnf2)) return true;

    const whnf2_result = try isDefEqWhnf(allocator, a_whnf2, b_whnf2, env);
    if (whnf2_result) return true;

    if (try etaEql(allocator, a_whnf2, b_whnf2, env)) return true;

    return false;
}

// Compare two WHNF expressions recursively.
// Both are assumed to be in WHNF already.
fn isDefEqWhnf(allocator: Allocator, a: *const Expr, b: *const Expr, env: ?EnvLookup) EqualError!bool {
    if (a.kind != b.kind) {
        // Different head constructors after WHNF: try eta
        return false;
    }

    switch (a.kind) {
        .var_ => return a.db_index == b.db_index,
        .sort => {
            if (a.level == null or b.level == null) return false;
            return Level.eql(a.level.?, b.level.?);
        },
        .const_ => {
            if (a.const_name == null or b.const_name == null) return false;
            if (!Name.eql(a.const_name.?, b.const_name.?)) return false;
            // Check universe levels
            if (a.const_levels.len != b.const_levels.len) return false;
            for (a.const_levels, b.const_levels) |al, bl| {
                if (!Level.eql(al, bl)) return false;
            }
            return true;
        },
        .app => {
            // Both apps: compare function and argument
            const func_eq = try isDefEq(allocator, a.func.?, b.func.?, env);
            if (!func_eq) return false;
            return isDefEq(allocator, a.arg.?, b.arg.?, env);
        },
        .lam => {
            // Compare binder types and bodies
            const binder_eq = try isDefEq(allocator, a.binder_type.?, b.binder_type.?, env);
            if (!binder_eq) return false;
            return isDefEq(allocator, a.body.?, b.body.?, env);
        },
        .pi => {
            const binder_eq = try isDefEq(allocator, a.binder_type.?, b.binder_type.?, env);
            if (!binder_eq) return false;
            return isDefEq(allocator, a.body.?, b.body.?, env);
        },
        .let_ => {
            // Should not appear after WHNF (zeta reduces let)
            return false;
        },
        .proj => {
            if (a.proj_type_name == null or b.proj_type_name == null) return false;
            if (!Name.eql(a.proj_type_name.?, b.proj_type_name.?)) return false;
            if (a.proj_idx != b.proj_idx) return false;
            return isDefEq(allocator, a.proj_struct.?, b.proj_struct.?, env);
        },
        .lit => {
            if (a.literal.kind != b.literal.kind) return false;
            if (a.literal.kind == .nat) {
                return a.literal.nat_value == b.literal.nat_value;
            } else {
                return std.mem.eql(
                    u8,
                    a.literal.string_value[0..a.literal.string_len],
                    b.literal.string_value[0..b.literal.string_len],
                );
            }
        },
    }
}

// Eta expansion check.
// Rule 14: e ≡ λx. (e x) when e has a function type.
// If a is a lambda and b is not (or vice versa), eta-expand the non-lambda
// and compare bodies.
fn etaEql(allocator: Allocator, a: *const Expr, b: *const Expr, env: ?EnvLookup) EqualError!bool {
    if (a.kind == .lam and b.kind != .lam) {
        // Eta-expand b: compare a.body with (b' x) where b' = shift(b, 1, 0) and x = var(0)
        const b_shifted = subst_mod.shift(allocator, b, 1, 0) catch return EqualError.OutOfMemory;
        const x = Expr.initVar(allocator, 0) catch return EqualError.OutOfMemory;
        const b_app = Expr.initApp(allocator, b_shifted, x) catch return EqualError.OutOfMemory;
        return isDefEq(allocator, a.body.?, b_app, env);
    }

    if (b.kind == .lam and a.kind != .lam) {
        const a_shifted = subst_mod.shift(allocator, a, 1, 0) catch return EqualError.OutOfMemory;
        const x = Expr.initVar(allocator, 0) catch return EqualError.OutOfMemory;
        const a_app = Expr.initApp(allocator, a_shifted, x) catch return EqualError.OutOfMemory;
        return isDefEq(allocator, a_app, b.body.?, env);
    }

    if (a.kind == .lam and b.kind == .lam) {
        // Both lambdas: compare binder types and bodies
        const binder_eq = try isDefEq(allocator, a.binder_type.?, b.binder_type.?, env);
        if (!binder_eq) return false;
        return isDefEq(allocator, a.body.?, b.body.?, env);
    }

    return false;
}

// Check if an expression has type Prop (Sort 0).
// Used for proof irrelevance: two proofs of the same Prop are definitionally equal.
// This is a simplified check; the full version requires the type checker.
pub fn isPropType(e: *const Expr) bool {
    return e.isProp();
}

// Structural equality: exact match without any reduction.
fn structuralEql(a: *const Expr, b: *const Expr) bool {
    if (a == b) return true; // Pointer identity
    if (a.kind != b.kind) return false;

    switch (a.kind) {
        .var_ => return a.db_index == b.db_index,
        .sort => {
            if (a.level == null and b.level == null) return true;
            if (a.level == null or b.level == null) return false;
            return Level.eql(a.level.?, b.level.?);
        },
        .const_ => {
            if (a.const_name == null or b.const_name == null) return false;
            if (!Name.eql(a.const_name.?, b.const_name.?)) return false;
            if (a.const_levels.len != b.const_levels.len) return false;
            for (a.const_levels, b.const_levels) |al, bl| {
                if (!Level.eql(al, bl)) return false;
            }
            return true;
        },
        .app => {
            return structuralEql(a.func.?, b.func.?) and structuralEql(a.arg.?, b.arg.?);
        },
        .lam => {
            return structuralEql(a.binder_type.?, b.binder_type.?) and structuralEql(a.body.?, b.body.?);
        },
        .pi => {
            return structuralEql(a.binder_type.?, b.binder_type.?) and structuralEql(a.body.?, b.body.?);
        },
        .let_ => {
            return structuralEql(a.let_type.?, b.let_type.?) and
                structuralEql(a.let_value.?, b.let_value.?) and
                structuralEql(a.body.?, b.body.?);
        },
        .proj => {
            if (a.proj_type_name == null or b.proj_type_name == null) return false;
            if (!Name.eql(a.proj_type_name.?, b.proj_type_name.?)) return false;
            if (a.proj_idx != b.proj_idx) return false;
            return structuralEql(a.proj_struct.?, b.proj_struct.?);
        },
        .lit => {
            if (a.literal.kind != b.literal.kind) return false;
            if (a.literal.kind == .nat) {
                return a.literal.nat_value == b.literal.nat_value;
            } else {
                return std.mem.eql(
                    u8,
                    a.literal.string_value[0..a.literal.string_len],
                    b.literal.string_value[0..b.literal.string_len],
                );
            }
        },
    }
}

// Tests

test "equal: identical expressions" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const v1 = try Expr.initVar(a, 3);
    const v2 = try Expr.initVar(a, 3);
    try std.testing.expect(try isDefEq(a, v1, v2, null));
}

test "equal: different variables" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const v1 = try Expr.initVar(a, 0);
    const v2 = try Expr.initVar(a, 1);
    try std.testing.expect(!try isDefEq(a, v1, v2, null));
}

test "equal: beta equivalence" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // (λx. x) 42 ≡ 42
    const lvl = try Level.initZero(a);
    const ty = try Expr.initSort(a, lvl);
    const body = try Expr.initVar(a, 0);
    const lam = try Expr.initLam(a, ty, body);
    const arg = try Expr.initLitNat(a, 42);
    const app = try Expr.initApp(a, lam, arg);

    const lit = try Expr.initLitNat(a, 42);

    try std.testing.expect(try isDefEq(a, app, lit, null));
}

test "equal: zeta equivalence" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // (let x := 42 in x) ≡ 42
    const lvl = try Level.initZero(a);
    const ty = try Expr.initSort(a, lvl);
    const val = try Expr.initLitNat(a, 42);
    const body = try Expr.initVar(a, 0);
    const let_expr = try Expr.initLet(a, ty, val, body);

    const lit = try Expr.initLitNat(a, 42);

    try std.testing.expect(try isDefEq(a, let_expr, lit, null));
}

test "equal: sort equality" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const l1 = try Level.initFromInt(a, 2);
    const l2 = try Level.initFromInt(a, 2);
    const l3 = try Level.initFromInt(a, 3);

    const s1 = try Expr.initSort(a, l1);
    const s2 = try Expr.initSort(a, l2);
    const s3 = try Expr.initSort(a, l3);

    try std.testing.expect(try isDefEq(a, s1, s2, null));
    try std.testing.expect(!try isDefEq(a, s1, s3, null));
}

test "equal: pi structural" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // ∀(x:Prop). Prop ≡ ∀(x:Prop). Prop
    const lvl1 = try Level.initZero(a);
    const prop1 = try Expr.initSort(a, lvl1);
    const lvl2 = try Level.initZero(a);
    const body1 = try Expr.initSort(a, lvl2);
    const pi1 = try Expr.initPi(a, prop1, body1);

    const lvl3 = try Level.initZero(a);
    const prop2 = try Expr.initSort(a, lvl3);
    const lvl4 = try Level.initZero(a);
    const body2 = try Expr.initSort(a, lvl4);
    const pi2 = try Expr.initPi(a, prop2, body2);

    try std.testing.expect(try isDefEq(a, pi1, pi2, null));
}

test "equal: eta expansion" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // f ≡ λx. f x  (eta expansion)
    // Here f = var(0)
    // λx. f x = lam(T, app(var(1), var(0)))
    //   var(1) is f shifted up by 1 binder
    const f = try Expr.initVar(a, 0);

    const lvl = try Level.initZero(a);
    const ty = try Expr.initSort(a, lvl);
    const f_shifted = try Expr.initVar(a, 1); // f under one binder
    const x = try Expr.initVar(a, 0);
    const app_fx = try Expr.initApp(a, f_shifted, x);
    const lam = try Expr.initLam(a, ty, app_fx);

    try std.testing.expect(try isDefEq(a, f, lam, null));
}

test "equal: nested beta equivalence" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // (λx. (λy. y) x) 42 ≡ 42
    const lvl1 = try Level.initZero(a);
    const ty1 = try Expr.initSort(a, lvl1);
    const lvl2 = try Level.initZero(a);
    const ty2 = try Expr.initSort(a, lvl2);

    const y_body = try Expr.initVar(a, 0);
    const inner_lam = try Expr.initLam(a, ty2, y_body);
    const x_ref = try Expr.initVar(a, 0);
    const inner_app = try Expr.initApp(a, inner_lam, x_ref);
    const outer_lam = try Expr.initLam(a, ty1, inner_app);

    const arg = try Expr.initLitNat(a, 42);
    const top_app = try Expr.initApp(a, outer_lam, arg);

    const lit = try Expr.initLitNat(a, 42);

    try std.testing.expect(try isDefEq(a, top_app, lit, null));
}

test "equal: different literals" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const lit1 = try Expr.initLitNat(a, 42);
    const lit2 = try Expr.initLitNat(a, 43);
    try std.testing.expect(!try isDefEq(a, lit1, lit2, null));
}

test "equal: string literals" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const s1 = try Expr.initLitString(a, "hello");
    const s2 = try Expr.initLitString(a, "hello");
    const s3 = try Expr.initLitString(a, "world");

    try std.testing.expect(try isDefEq(a, s1, s2, null));
    try std.testing.expect(!try isDefEq(a, s1, s3, null));
}

test "equal: app structural" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // f x ≡ f x
    const f1 = try Expr.initVar(a, 0);
    const x1 = try Expr.initVar(a, 1);
    const app1 = try Expr.initApp(a, f1, x1);

    const f2 = try Expr.initVar(a, 0);
    const x2 = try Expr.initVar(a, 1);
    const app2 = try Expr.initApp(a, f2, x2);

    try std.testing.expect(try isDefEq(a, app1, app2, null));

    // f x ≢ f y
    const y2 = try Expr.initVar(a, 2);
    const app3 = try Expr.initApp(a, f2, y2);
    try std.testing.expect(!try isDefEq(a, app1, app3, null));
}
