// reduce.zig
//
// Expression reduction: beta, delta, zeta, and eta.
// whnf: weak-head normal form (reduce outermost redex only).
// fullNormalize: recursively normalize all sub-expressions.

const std = @import("std");
const Allocator = std.mem.Allocator;
const env_mod = @import("env.zig");
const inductive_mod = @import("inductive.zig");
const expr_mod = @import("expr.zig");
const Expr = expr_mod.Expr;
const ExprKind = expr_mod.ExprKind;
const level_mod = @import("level.zig");
const Level = level_mod.Level;
const subst_mod = @import("subst.zig");
const name_mod = @import("name.zig");
const Name = name_mod.Name;

pub const ReduceError = error{
    OutOfMemory,
    InvalidExpression,
    UnknownConstant,
};

// Opaque environment interface for delta reduction.
// The kernel's Environment struct implements this.
pub const EnvLookup = struct {
    ctx: *anyopaque,
    lookupDefValueFn: *const fn (ctx: *anyopaque, name: *const Name, allocator: Allocator) ReduceError!?*Expr,
    lookupCtorInfoFn: ?*const fn (ctx: *anyopaque, name: *const Name) ?env_mod.ConstructorInfo = null,
    lookupRecInfoFn: ?*const fn (ctx: *anyopaque, name: *const Name) ?inductive_mod.RecursorInfo = null,

    pub fn lookupDefValue(self: EnvLookup, name: *const Name, allocator: Allocator) ReduceError!?*Expr {
        return self.lookupDefValueFn(self.ctx, name, allocator);
    }

    pub fn lookupCtorInfo(self: EnvLookup, name: *const Name) ?env_mod.ConstructorInfo {
        if (self.lookupCtorInfoFn) |f| return f(self.ctx, name);
        return null;
    }

    pub fn lookupRecInfo(self: EnvLookup, name: *const Name) ?inductive_mod.RecursorInfo {
        if (self.lookupRecInfoFn) |f| return f(self.ctx, name);
        return null;
    }
};

// Weak-head normal form.  Reduces the outermost redex:
// - Beta: (λx. e) a → e[a/x]
// - Delta: c → unfold c if c is a defined constant
// - Zeta: let x := v in e → e[v/x]
// Does not reduce under binders or inside arguments.
pub fn whnf(allocator: Allocator, e: *const Expr, env: ?EnvLookup) ReduceError!*Expr {
    var current = e;
    // Track whether we own `current` and need to free intermediate results
    var owned: ?*Expr = null;
    defer {
        // Don't free the final result — caller owns it
    }

    while (true) {
        switch (current.kind) {
            .app => {
                // Check for beta redex: (λx. body) arg
                // First, whnf the function to see if it reduces to a lambda
                const func_whnf = try whnf(allocator, current.func.?, env);
                defer {
                    // func_whnf is a temporary; free if different from current.func
                    // But since we use arena, we let the arena handle it
                }

                if (func_whnf.kind == .lam) {
                    // Beta reduction: (λx. body) arg → body[arg/x]
                    const result = subst_mod.substitute(allocator, func_whnf.body.?, current.arg.?) catch return ReduceError.OutOfMemory;
                    if (owned) |o| {
                        _ = o;
                        // Arena handles cleanup
                    }
                    owned = result;
                    current = result;
                    continue; // Keep reducing
                }

                // No beta redex: check for iota reduction
                const iota_result = try tryIotaReduction(allocator, func_whnf, current.arg.?, env);
                if (iota_result) |reduced| {
                    owned = reduced;
                    current = reduced;
                    continue;
                }

                // No reduction: rebuild with whnf'd function
                return Expr.initApp(allocator, func_whnf, try cloneExpr(allocator, current.arg.?));
            },
            .let_ => {
                // Zeta reduction: let x := v in e → e[v/x]
                const result = subst_mod.substitute(allocator, current.body.?, current.let_value.?) catch return ReduceError.OutOfMemory;
                owned = result;
                current = result;
                continue;
            },
            .proj => {
                const struct_whnf = try whnf(allocator, current.proj_struct.?, env);

                // Collect args from nested App chain (in reverse: last arg first)
                var target_expr = struct_whnf;
                var arg_count: u32 = 0;
                var args_buf: [256]*const Expr = undefined;
                while (target_expr.kind == .app and arg_count < 256) {
                    args_buf[arg_count] = target_expr.arg.?;
                    arg_count += 1;
                    target_expr = target_expr.func.?;
                }

                // Check if head is a constructor with known info
                if (target_expr.kind == .const_ and target_expr.const_name != null) {
                    if (env) |en| {
                        if (en.lookupCtorInfo(target_expr.const_name.?)) |info| {
                            // args_buf is reversed: args_buf[0] is the last arg.
                            // Constructor application: ctor param0 param1 ... field0 field1 ...
                            // Total args = num_params + num_fields.
                            // In reversed order: args_buf[0] = last field,
                            //   args_buf[num_fields - 1] = first field,
                            //   args_buf[num_fields] = last param.
                            // Field at proj_idx: args_buf[num_fields - 1 - proj_idx]
                            if (info.num_fields > current.proj_idx and arg_count >= info.num_params + info.num_fields) {
                                const reversed_field_idx = info.num_fields - 1 - current.proj_idx;
                                const field = args_buf[reversed_field_idx];
                                owned = try cloneExpr(allocator, field);
                                current = owned.?;
                                continue;
                            }
                        }
                    }
                }

                return Expr.initProj(allocator, current.proj_type_name.?, current.proj_idx, struct_whnf);
            },
            .const_ => {
                // Delta reduction: unfold defined constant
                if (env) |e_lookup| {
                    if (current.const_name) |cname| {
                        const def_value = try e_lookup.lookupDefValue(cname, allocator);
                        if (def_value) |val| {
                            // TODO: substitute universe level parameters
                            owned = val;
                            current = val;
                            continue;
                        }
                    }
                }
                // Not a definition or no env: return as-is
                return cloneExpr(allocator, current);
            },
            else => {
                // No reduction possible at the head
                return cloneExpr(allocator, current);
            },
        }
    }
}

// Try iota reduction: recursor applied to constructor fires matching branch.
// Returns the reduced expression if successful, null otherwise.
fn tryIotaReduction(allocator: Allocator, func_whnf: *const Expr, last_arg: *const Expr, env: ?EnvLookup) ReduceError!?*Expr {
    const en = env orelse return null;

    // Collect the full application chain: func_whnf may be App(App(...(rec, arg1), arg2), ...)
    // plus last_arg is the final argument.
    var head = func_whnf;
    var args_buf: [256]*const Expr = undefined;
    var argc: u32 = 0;
    args_buf[0] = last_arg;
    argc = 1;
    while (head.kind == .app and argc < 255) {
        args_buf[argc] = head.arg.?;
        argc += 1;
        head = head.func.?;
    }
    // args_buf is reversed: args_buf[0] = last arg (major premise)
    // head is the recursor constant

    if (head.kind != .const_ or head.const_name == null) return null;

    const rec_info = en.lookupRecInfo(head.const_name.?) orelse return null;

    const total_needed = rec_info.num_params + rec_info.num_motives + rec_info.num_minors + rec_info.num_indices + 1;
    if (argc < total_needed) return null;

    // Major premise is the last applied argument = args_buf[0]
    const major = args_buf[0];
    const major_whnf = try whnf(allocator, major, env);

    // Decompose major into constructor application
    var ctor_head = major_whnf;
    var ctor_args: [256]*const Expr = undefined;
    var ctor_argc: u32 = 0;
    while (ctor_head.kind == .app and ctor_argc < 256) {
        ctor_args[ctor_argc] = ctor_head.arg.?;
        ctor_argc += 1;
        ctor_head = ctor_head.func.?;
    }

    if (ctor_head.kind != .const_ or ctor_head.const_name == null) return null;

    // Find matching rule
    for (rec_info.rules) |rule| {
        if (Name.eql(rule.ctor_name, ctor_head.const_name.?)) {
            // Build result: apply branch RHS to constructor fields
            var result_expr = try cloneExpr(allocator, rule.rhs);

            // Constructor fields are the last num_fields args in the ctor application.
            // ctor_args is reversed: ctor_args[0] = last field.
            // Apply in order: first field first.
            if (rule.num_fields > 0 and ctor_argc >= rule.num_fields) {
                var fi: u32 = 0;
                while (fi < rule.num_fields) : (fi += 1) {
                    const field_rev_idx = rule.num_fields - 1 - fi;
                    const field = ctor_args[field_rev_idx];
                    const field_clone = try cloneExpr(allocator, field);
                    result_expr = Expr.initApp(allocator, result_expr, field_clone) catch return ReduceError.OutOfMemory;
                }
            }

            return result_expr;
        }
    }

    return null;
}

// Full normalization: recursively normalize all sub-expressions.
// Used as a fallback when whnf comparison fails in definitional equality.
pub fn fullNormalize(allocator: Allocator, e: *const Expr, env: ?EnvLookup) ReduceError!*Expr {
    // First, whnf
    const head = try whnf(allocator, e, env);

    switch (head.kind) {
        .var_, .sort, .const_, .lit => {
            return head;
        },
        .app => {
            const norm_func = try fullNormalize(allocator, head.func.?, env);
            const norm_arg = try fullNormalize(allocator, head.arg.?, env);
            return Expr.initApp(allocator, norm_func, norm_arg);
        },
        .lam => {
            const norm_binder = try fullNormalize(allocator, head.binder_type.?, env);
            const norm_body = try fullNormalize(allocator, head.body.?, env);
            return Expr.initLam(allocator, norm_binder, norm_body);
        },
        .pi => {
            const norm_binder = try fullNormalize(allocator, head.binder_type.?, env);
            const norm_body = try fullNormalize(allocator, head.body.?, env);
            return Expr.initPi(allocator, norm_binder, norm_body);
        },
        .let_ => {
            const norm_type = try fullNormalize(allocator, head.let_type.?, env);
            const norm_value = try fullNormalize(allocator, head.let_value.?, env);
            const norm_body = try fullNormalize(allocator, head.body.?, env);
            return Expr.initLet(allocator, norm_type, norm_value, norm_body);
        },
        .proj => {
            const norm_struct = try fullNormalize(allocator, head.proj_struct.?, env);
            return Expr.initProj(allocator, head.proj_type_name.?, head.proj_idx, norm_struct);
        },
    }
}

// Clone an expression tree.  Used to return a fresh copy from whnf
// when no reduction occurs.
fn cloneExpr(allocator: Allocator, e: *const Expr) ReduceError!*Expr {
    switch (e.kind) {
        .var_ => return Expr.initVar(allocator, e.db_index),
        .sort => {
            if (e.level) |lvl| {
                const cloned_lvl = Level.cloneLevel(lvl, allocator) catch return ReduceError.OutOfMemory;
                return Expr.initSort(allocator, cloned_lvl);
            }
            return ReduceError.InvalidExpression;
        },
        .const_ => {
            var new_levels: [](*Level) = &.{};
            if (e.const_levels.len > 0) {
                new_levels = allocator.alloc(*Level, e.const_levels.len) catch return ReduceError.OutOfMemory;
                for (e.const_levels, 0..) |lvl, i| {
                    new_levels[i] = Level.cloneLevel(lvl, allocator) catch return ReduceError.OutOfMemory;
                }
            }
            return Expr.initConst(allocator, e.const_name.?, new_levels);
        },
        .app => {
            const func_c = try cloneExpr(allocator, e.func.?);
            const arg_c = try cloneExpr(allocator, e.arg.?);
            return Expr.initApp(allocator, func_c, arg_c);
        },
        .lam => {
            const binder_c = try cloneExpr(allocator, e.binder_type.?);
            const body_c = try cloneExpr(allocator, e.body.?);
            return Expr.initLam(allocator, binder_c, body_c);
        },
        .pi => {
            const binder_c = try cloneExpr(allocator, e.binder_type.?);
            const body_c = try cloneExpr(allocator, e.body.?);
            return Expr.initPi(allocator, binder_c, body_c);
        },
        .let_ => {
            const type_c = try cloneExpr(allocator, e.let_type.?);
            const value_c = try cloneExpr(allocator, e.let_value.?);
            const body_c = try cloneExpr(allocator, e.body.?);
            return Expr.initLet(allocator, type_c, value_c, body_c);
        },
        .proj => {
            const struct_c = try cloneExpr(allocator, e.proj_struct.?);
            return Expr.initProj(allocator, e.proj_type_name.?, e.proj_idx, struct_c);
        },
        .lit => {
            if (e.literal.kind == .nat) {
                return Expr.initLitNat(allocator, e.literal.nat_value);
            } else {
                return Expr.initLitString(allocator, e.literal.string_value[0..e.literal.string_len]);
            }
        },
    }
}

// Tests

test "reduce: beta reduction (λx. x) a" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // (λx:T. x) 42
    const lvl = try Level.initZero(a);
    const ty = try Expr.initSort(a, lvl);
    const body = try Expr.initVar(a, 0); // x
    const lam = try Expr.initLam(a, ty, body);
    const arg = try Expr.initLitNat(a, 42);
    const app = try Expr.initApp(a, lam, arg);

    const result = try whnf(a, app, null);
    try std.testing.expectEqual(ExprKind.lit, result.kind);
    try std.testing.expectEqual(@as(u64, 42), result.literal.nat_value);
}

test "reduce: beta reduction (λx. λy. x) a b" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // (λx:T. λy:T. x) 42 99
    const lvl = try Level.initZero(a);
    const ty = try Expr.initSort(a, lvl);
    const lvl2 = try Level.initZero(a);
    const ty2 = try Expr.initSort(a, lvl2);
    const inner_body = try Expr.initVar(a, 1); // x (past the y binder)
    const inner_lam = try Expr.initLam(a, ty2, inner_body);
    const outer_lam = try Expr.initLam(a, ty, inner_lam);

    const arg1 = try Expr.initLitNat(a, 42);
    const app1 = try Expr.initApp(a, outer_lam, arg1);
    const arg2 = try Expr.initLitNat(a, 99);
    const app2 = try Expr.initApp(a, app1, arg2);

    const result = try whnf(a, app2, null);
    try std.testing.expectEqual(ExprKind.lit, result.kind);
    try std.testing.expectEqual(@as(u64, 42), result.literal.nat_value);
}

test "reduce: zeta reduction" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // let x : T := 42 in x → 42
    const lvl = try Level.initZero(a);
    const ty = try Expr.initSort(a, lvl);
    const val = try Expr.initLitNat(a, 42);
    const body = try Expr.initVar(a, 0);
    const let_expr = try Expr.initLet(a, ty, val, body);

    const result = try whnf(a, let_expr, null);
    try std.testing.expectEqual(ExprKind.lit, result.kind);
    try std.testing.expectEqual(@as(u64, 42), result.literal.nat_value);
}

test "reduce: no reduction on var" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const v = try Expr.initVar(a, 3);
    const result = try whnf(a, v, null);
    try std.testing.expectEqual(ExprKind.var_, result.kind);
    try std.testing.expectEqual(@as(u32, 3), result.db_index);
}

test "reduce: no reduction on sort" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const lvl = try Level.initFromInt(a, 2);
    const s = try Expr.initSort(a, lvl);
    var result = try whnf(a, s, null);
    try std.testing.expectEqual(ExprKind.sort, result.kind);
    try std.testing.expectEqual(@as(?u64, 2), result.level.?.toInt());
}

test "reduce: no reduction on lambda (not applied)" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const lvl = try Level.initZero(a);
    const ty = try Expr.initSort(a, lvl);
    const body = try Expr.initVar(a, 0);
    const lam = try Expr.initLam(a, ty, body);

    const result = try whnf(a, lam, null);
    try std.testing.expectEqual(ExprKind.lam, result.kind);
}

test "reduce: nested beta" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // (λx. (λy. y) x) 42 → (λy. y) 42 → 42
    const lvl1 = try Level.initZero(a);
    const ty1 = try Expr.initSort(a, lvl1);
    const lvl2 = try Level.initZero(a);
    const ty2 = try Expr.initSort(a, lvl2);

    const inner_body = try Expr.initVar(a, 0); // y
    const inner_lam = try Expr.initLam(a, ty2, inner_body); // λy. y
    const x_ref = try Expr.initVar(a, 0); // x
    const inner_app = try Expr.initApp(a, inner_lam, x_ref); // (λy. y) x
    const outer_lam = try Expr.initLam(a, ty1, inner_app); // λx. (λy. y) x

    const arg = try Expr.initLitNat(a, 42);
    const top_app = try Expr.initApp(a, outer_lam, arg);

    const result = try whnf(a, top_app, null);
    try std.testing.expectEqual(ExprKind.lit, result.kind);
    try std.testing.expectEqual(@as(u64, 42), result.literal.nat_value);
}

test "reduce: fullNormalize in lambda body" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // λx. (let y := 42 in y) → λx. 42
    const lvl = try Level.initZero(a);
    const ty = try Expr.initSort(a, lvl);
    const lvl2 = try Level.initZero(a);
    const let_ty = try Expr.initSort(a, lvl2);
    const let_val = try Expr.initLitNat(a, 42);
    const let_body = try Expr.initVar(a, 0);
    const let_expr = try Expr.initLet(a, let_ty, let_val, let_body);
    const lam = try Expr.initLam(a, ty, let_expr);

    const result = try fullNormalize(a, lam, null);
    try std.testing.expectEqual(ExprKind.lam, result.kind);
    try std.testing.expectEqual(ExprKind.lit, result.body.?.kind);
    try std.testing.expectEqual(@as(u64, 42), result.body.?.literal.nat_value);
}
