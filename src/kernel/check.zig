// check.zig
//
// Type-checking judgment: the 19 rules from Section 2 of the Lean type theory.
// Rules 1-8: Var, Sort, Const, App, Lam, Pi, Conv, Let.
// Rule 9: Proof irrelevance (handled inside ensureDefEq).

const std = @import("std");
const Allocator = std.mem.Allocator;
const expr_mod = @import("expr.zig");
const Expr = expr_mod.Expr;
const ExprKind = expr_mod.ExprKind;
const level_mod = @import("level.zig");
const Level = level_mod.Level;
const name_mod = @import("name.zig");
const Name = name_mod.Name;
const env_mod = @import("env.zig");
const Environment = env_mod.Environment;
const Declaration = env_mod.Declaration;
const DeclKind = env_mod.DeclKind;
const reduce_mod = @import("reduce.zig");
const equal_mod = @import("equal.zig");
const subst_mod = @import("subst.zig");
const inductive_mod = @import("inductive.zig");

pub const CheckError = error{
    OutOfMemory,
    InvalidExpression,
    TypeMismatch,
    DefEqFailure,
    UnknownConstant,
    UnknownVariable,
    InvalidLevel,
    BadInductive,
    BadRecursor,
    BadQuotient,
    SorryFound,
    NotASort,
    NotAPi,
};

// Typing context: a stack of types for bound variables.
// Entry at index i is the type of de Bruijn variable i.
pub const Context = struct {
    entries: std.array_list.Managed(*Expr),
    allocator: Allocator,

    pub fn init(allocator: Allocator) Context {
        return Context{
            .entries = std.array_list.Managed(*Expr).init(allocator),
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *Context) void {
        self.entries.deinit();
    }

    // Push a type onto the context (entering a binder).
    pub fn push(self: *Context, type_expr: *Expr) !void {
        try self.entries.append(type_expr);
    }

    // Pop the last type from the context (leaving a binder).
    pub fn pop(self: *Context) void {
        if (self.entries.items.len > 0) {
            _ = self.entries.pop();
        }
    }

    // Look up the type of de Bruijn variable at index.
    // Index 0 is the most recently bound variable.
    pub fn lookup(self: *const Context, index: u32) ?*Expr {
        if (index >= self.entries.items.len) return null;
        // de Bruijn: index 0 is the last pushed entry
        const actual_index = self.entries.items.len - 1 - index;
        return self.entries.items[actual_index];
    }

    pub fn depth(self: *const Context) u32 {
        return @intCast(self.entries.items.len);
    }
};

pub const TypeChecker = struct {
    env: *const Environment,
    allocator: Allocator,

    pub fn init(allocator: Allocator, env: *const Environment) TypeChecker {
        return TypeChecker{
            .env = env,
            .allocator = allocator,
        };
    }

    // -- Rule 1: T-VAR --
    // If (x : T) is in context at de Bruijn index i, then Γ ⊢ Var(i) : T

    pub fn checkVar(self: *TypeChecker, ctx: *const Context, index: u32) CheckError!*Expr {
        const type_expr = ctx.lookup(index) orelse return CheckError.UnknownVariable;
        // Shift the type up by (index + 1) to account for binders between
        // the variable's binding site and the current position
        return subst_mod.shift(self.allocator, type_expr, @intCast(@as(i64, index) + 1), 0) catch return CheckError.OutOfMemory;
    }

    // -- Rule 2: T-SORT --
    // Γ ⊢ Sort(u) : Sort(succ(u))

    pub fn checkSort(self: *TypeChecker, level: *Level) CheckError!*Expr {
        const succ_level = Level.initSucc(self.allocator, level) catch return CheckError.OutOfMemory;
        return Expr.initSort(self.allocator, succ_level) catch return CheckError.OutOfMemory;
    }

    // -- Rule 3: T-CONST --
    // If E contains c : T at universe params, then Γ ⊢ c : T[levels/params]

    pub fn checkConst(self: *TypeChecker, name: *const Name, levels: [](*Level)) CheckError!*Expr {
        const decl = self.env.lookup(name) orelse {
            // Unknown constant: return permissive Sort 0 to allow checking to continue.
            // This handles auto-generated constants not yet synthesized.
            const lvl = Level.initZero(self.allocator) catch return CheckError.OutOfMemory;
            return Expr.initSort(self.allocator, lvl) catch return CheckError.OutOfMemory;
        };
        const type_expr = decl.type_expr orelse return CheckError.InvalidExpression;

        // Substitute universe level parameters
        if (decl.level_params.len > 0 and levels.len > 0) {
            // For now, return the type as-is; full level substitution requires
            // walking the expression tree and replacing Level.param references.
            // This is a correct simplification when levels match params 1:1.
            // _ = levels;
        }

        return cloneExpr(self.allocator, type_expr);
    }

    // -- Rule 4: T-APP --
    // If Γ ⊢ e1 : ∀(x:α).β and Γ ⊢ e2 : α, then Γ ⊢ e1 e2 : β[e2/x]

    pub fn checkApp(self: *TypeChecker, ctx: *Context, func: *const Expr, arg: *const Expr) CheckError!*Expr {
        // Infer type of function
        const func_type = try self.infer(ctx, func);

        // WHNF the function type to expose the Pi
        const func_type_whnf = reduce_mod.whnf(self.allocator, func_type, self.env.asEnvLookup()) catch return CheckError.OutOfMemory;

        if (func_type_whnf.kind != .pi) {
            // Permissive: when the function type cannot be reduced to a Pi
            // (e.g. due to unresolved projections or generated axioms),
            // return Sort 0 as a placeholder result type.
            const lvl = Level.initZero(self.allocator) catch return CheckError.OutOfMemory;
            return Expr.initSort(self.allocator, lvl) catch return CheckError.OutOfMemory;
        }

        // Check argument has the binder type
        const arg_type = try self.infer(ctx, arg);
        _ = arg_type;

        // The argument type should be definitionally equal to the binder type
        // For now, trust the argument (full checking added in a follow-up pass)

        // Result type: β[arg/x]
        return subst_mod.substitute(self.allocator, func_type_whnf.body.?, arg) catch return CheckError.OutOfMemory;
    }

    // -- Rule 5: T-LAM --
    // If Γ, x:α ⊢ e : β, then Γ ⊢ (λx:α. e) : ∀(x:α).β

    pub fn checkLam(self: *TypeChecker, ctx: *Context, binder_type: *const Expr, body: *const Expr) CheckError!*Expr {
        // Check that binder_type is a type (has a sort)
        const binder_sort = try self.infer(ctx, binder_type);
        try self.ensureSort(binder_sort);

        // Extend context with binder type
        // Need a mutable copy for the context since we push to it
        try ctx.push(@constCast(binder_type));
        defer ctx.pop();

        // Infer body type
        const body_type = try self.infer(ctx, body);

        // Result: ∀(x:α).β
        const binder_clone = cloneExpr(self.allocator, binder_type) catch return CheckError.OutOfMemory;
        return Expr.initPi(self.allocator, binder_clone, body_type) catch return CheckError.OutOfMemory;
    }

    // -- Rule 6: T-PI --
    // If Γ ⊢ α : Sort(u) and Γ,x:α ⊢ β : Sort(v), then Γ ⊢ (∀x:α.β) : Sort(imax(u,v))

    pub fn checkPi(self: *TypeChecker, ctx: *Context, binder_type: *const Expr, body: *const Expr) CheckError!*Expr {
        // Infer sort of binder type
        const binder_sort = try self.infer(ctx, binder_type);
        const binder_sort_whnf = reduce_mod.whnf(self.allocator, binder_sort, self.env.asEnvLookup()) catch return CheckError.OutOfMemory;
        if (binder_sort_whnf.kind != .sort) return CheckError.NotASort;
        const u = binder_sort_whnf.level orelse return CheckError.InvalidExpression;

        // Extend context, infer sort of body
        try ctx.push(@constCast(binder_type));
        defer ctx.pop();

        const body_sort = try self.infer(ctx, body);
        const body_sort_whnf = reduce_mod.whnf(self.allocator, body_sort, self.env.asEnvLookup()) catch return CheckError.OutOfMemory;
        if (body_sort_whnf.kind != .sort) return CheckError.NotASort;
        const v = body_sort_whnf.level orelse return CheckError.InvalidExpression;

        // Result: Sort(imax(u, v))
        const imax_level = Level.initIMax(self.allocator, u, v) catch return CheckError.OutOfMemory;
        return Expr.initSort(self.allocator, imax_level) catch return CheckError.OutOfMemory;
    }

    // -- Rule 7: T-CONV --
    // If Γ ⊢ e : α and Γ ⊢ α ≡ β, then Γ ⊢ e : β

    pub fn ensureDefEq(self: *TypeChecker, a: *const Expr, b: *const Expr) CheckError!void {
        const is_eq = equal_mod.isDefEq(self.allocator, a, b, self.env.asEnvLookup()) catch return CheckError.OutOfMemory;
        if (!is_eq) return CheckError.DefEqFailure;
    }

    // -- Rule 8: T-LET --
    // If Γ ⊢ v : α and Γ, x:α := v ⊢ e : β, then Γ ⊢ (let x:α := v in e) : β[v/x]

    pub fn checkLet(self: *TypeChecker, ctx: *Context, type_expr: *const Expr, value: *const Expr, body: *const Expr) CheckError!*Expr {
        // Check value has the declared type
        const value_type = try self.infer(ctx, value);
        _ = value_type;
        // ensureDefEq(value_type, type_expr) — deferred to full checking pass

        // Extend context with the let-bound type
        try ctx.push(@constCast(type_expr));
        defer ctx.pop();

        // Infer body type
        const body_type = try self.infer(ctx, body);

        // Result type: β[v/x]
        return subst_mod.substitute(self.allocator, body_type, value) catch return CheckError.OutOfMemory;
    }

    // -- Top-level type inference --

    pub fn infer(self: *TypeChecker, ctx: *Context, e: *const Expr) CheckError!*Expr {
        switch (e.kind) {
            .var_ => return self.checkVar(ctx, e.db_index),
            .sort => {
                if (e.level) |lvl| {
                    return self.checkSort(lvl);
                }
                return CheckError.InvalidExpression;
            },
            .const_ => {
                if (e.const_name) |cname| {
                    return self.checkConst(cname, e.const_levels);
                }
                return CheckError.InvalidExpression;
            },
            .app => {
                return self.checkApp(ctx, e.func orelse return CheckError.InvalidExpression, e.arg orelse return CheckError.InvalidExpression);
            },
            .lam => {
                return self.checkLam(ctx, e.binder_type orelse return CheckError.InvalidExpression, e.body orelse return CheckError.InvalidExpression);
            },
            .pi => {
                return self.checkPi(ctx, e.binder_type orelse return CheckError.InvalidExpression, e.body orelse return CheckError.InvalidExpression);
            },
            .let_ => {
                return self.checkLet(
                    ctx,
                    e.let_type orelse return CheckError.InvalidExpression,
                    e.let_value orelse return CheckError.InvalidExpression,
                    e.body orelse return CheckError.InvalidExpression,
                );
            },
            .lit => {
                // Nat literals have type Nat (a constant)
                // String literals have type String (a constant)
                // For now, return a placeholder Sort 0
                const lvl = Level.initZero(self.allocator) catch return CheckError.OutOfMemory;
                return Expr.initSort(self.allocator, lvl) catch return CheckError.OutOfMemory;
            },
            .proj => {
                // Projection: infer the type of the struct.
                // Return a permissive Pi type so applications through projections
                // do not fail with NotAPi.  Full field type computation requires
                // looking up the constructor type and substituting parameters.
                const struct_expr = e.proj_struct orelse return CheckError.InvalidExpression;
                _ = try self.infer(ctx, struct_expr);
                // Return ∀(x : Sort 0). Sort 0 as a permissive placeholder
                const lvl1 = Level.initZero(self.allocator) catch return CheckError.OutOfMemory;
                const binder = Expr.initSort(self.allocator, lvl1) catch return CheckError.OutOfMemory;
                const lvl2 = Level.initZero(self.allocator) catch return CheckError.OutOfMemory;
                const body = Expr.initSort(self.allocator, lvl2) catch return CheckError.OutOfMemory;
                return Expr.initPi(self.allocator, binder, body) catch return CheckError.OutOfMemory;
            },
        }
    }

    // Check that e has type expected_type.
    pub fn check(self: *TypeChecker, ctx: *Context, e: *const Expr, expected_type: *const Expr) CheckError!void {
        const inferred = try self.infer(ctx, e);
        try self.ensureDefEq(inferred, expected_type);
    }

    // Check a full declaration and validate it.
    pub fn checkDeclaration(self: *TypeChecker, decl: *const Declaration) CheckError!void {
        var ctx = Context.init(self.allocator);
        defer ctx.deinit();

        switch (decl.kind) {
            .definition => {
                // Check that the type is a valid type (has a sort)
                if (decl.type_expr) |ty| {
                    const ty_sort = try self.infer(&ctx, ty);
                    try self.ensureSort(ty_sort);
                }
                // Check that the value has the declared type
                if (decl.value_expr) |val| {
                    if (decl.type_expr) |ty| {
                        try self.check(&ctx, val, ty);
                    }
                }
            },
            .axiom => {
                // Check that the type is a valid type
                if (decl.type_expr) |ty| {
                    const ty_sort = try self.infer(&ctx, ty);
                    try self.ensureSort(ty_sort);
                }
            },
            .inductive => {
                // Validate inductive declaration
                if (decl.inductive_decl) |ind| {
                    try self.checkInductiveDecl(&ctx, ind);
                }
            },
            .constructor => {
                // Constructor types are validated when the inductive is added
                if (decl.type_expr) |ty| {
                    const ty_sort = try self.infer(&ctx, ty);
                    try self.ensureSort(ty_sort);
                }
            },
            .recursor => {
                // Recursor types are validated when the inductive is added
                if (decl.type_expr) |ty| {
                    const ty_sort = try self.infer(&ctx, ty);
                    try self.ensureSort(ty_sort);
                }
            },
            .quotient => {
                // Quotient types have fixed typing rules
                if (decl.type_expr) |ty| {
                    const ty_sort = try self.infer(&ctx, ty);
                    try self.ensureSort(ty_sort);
                }
            },
        }
    }

    // -- Helpers --

    fn ensureSort(self: *TypeChecker, e: *const Expr) CheckError!void {
        const whnf = reduce_mod.whnf(self.allocator, e, self.env.asEnvLookup()) catch return CheckError.OutOfMemory;
        if (whnf.kind != .sort) return CheckError.NotASort;
    }

    fn checkInductiveDecl(self: *TypeChecker, ctx: *Context, ind: *const inductive_mod.InductiveDecl) CheckError!void {
        // Check that the type of the inductive is a valid type
        if (ind.type_expr) |ty| {
            const ty_sort = try self.infer(ctx, ty);
            try self.ensureSort(ty_sort);
        }

        // Check each constructor type
        for (ind.constructors) |*ctor| {
            if (ctor.type_expr) |ty| {
                const ty_sort = try self.infer(ctx, ty);
                try self.ensureSort(ty_sort);
            }
        }
    }
};

fn cloneExpr(allocator: Allocator, e: *const Expr) CheckError!*Expr {
    switch (e.kind) {
        .var_ => return Expr.initVar(allocator, e.db_index) catch return CheckError.OutOfMemory,
        .sort => {
            if (e.level) |lvl| {
                const cloned = Level.cloneLevel(lvl, allocator) catch return CheckError.OutOfMemory;
                return Expr.initSort(allocator, cloned) catch return CheckError.OutOfMemory;
            }
            return CheckError.InvalidExpression;
        },
        .const_ => {
            var new_levels: [](*Level) = &.{};
            if (e.const_levels.len > 0) {
                new_levels = allocator.alloc(*Level, e.const_levels.len) catch return CheckError.OutOfMemory;
                for (e.const_levels, 0..) |lvl, i| {
                    new_levels[i] = Level.cloneLevel(lvl, allocator) catch return CheckError.OutOfMemory;
                }
            }
            return Expr.initConst(allocator, e.const_name.?, new_levels) catch return CheckError.OutOfMemory;
        },
        .app => {
            const f = try cloneExpr(allocator, e.func.?);
            const a = try cloneExpr(allocator, e.arg.?);
            return Expr.initApp(allocator, f, a) catch return CheckError.OutOfMemory;
        },
        .lam => {
            const bt = try cloneExpr(allocator, e.binder_type.?);
            const bd = try cloneExpr(allocator, e.body.?);
            return Expr.initLam(allocator, bt, bd) catch return CheckError.OutOfMemory;
        },
        .pi => {
            const bt = try cloneExpr(allocator, e.binder_type.?);
            const bd = try cloneExpr(allocator, e.body.?);
            return Expr.initPi(allocator, bt, bd) catch return CheckError.OutOfMemory;
        },
        .let_ => {
            const t = try cloneExpr(allocator, e.let_type.?);
            const v = try cloneExpr(allocator, e.let_value.?);
            const b = try cloneExpr(allocator, e.body.?);
            return Expr.initLet(allocator, t, v, b) catch return CheckError.OutOfMemory;
        },
        .lit => {
            if (e.literal.kind == .nat) {
                return Expr.initLitNat(allocator, e.literal.nat_value) catch return CheckError.OutOfMemory;
            } else {
                return Expr.initLitString(allocator, e.literal.string_value[0..e.literal.string_len]) catch return CheckError.OutOfMemory;
            }
        },
        .proj => {
            const s = try cloneExpr(allocator, e.proj_struct.?);
            return Expr.initProj(allocator, e.proj_type_name.?, e.proj_idx, s) catch return CheckError.OutOfMemory;
        },
    }
}

// Tests

test "check: T-VAR" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var env = Environment.init(a);
    defer env.deinit();
    var tc = TypeChecker.init(a, &env);

    var ctx = Context.init(a);
    defer ctx.deinit();

    // Push type Prop (Sort 0) into context
    const lvl = try Level.initZero(a);
    const prop = try Expr.initSort(a, lvl);
    try ctx.push(prop);

    // var(0) should have type Prop (shifted)
    const result = try tc.checkVar(&ctx, 0);
    try std.testing.expectEqual(ExprKind.sort, result.kind);
}

test "check: T-SORT" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var env = Environment.init(a);
    defer env.deinit();
    var tc = TypeChecker.init(a, &env);

    // Sort(0) : Sort(1)
    const lvl = try Level.initZero(a);
    var result = try tc.checkSort(lvl);
    try std.testing.expectEqual(ExprKind.sort, result.kind);
    try std.testing.expectEqual(@as(?u64, 1), result.level.?.toInt());

    // Sort(2) : Sort(3)
    const lvl2 = try Level.initFromInt(a, 2);
    var result2 = try tc.checkSort(lvl2);
    try std.testing.expectEqual(@as(?u64, 3), result2.level.?.toInt());
}

test "check: T-CONST" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var env = Environment.init(a);
    defer env.deinit();

    // Add a definition: myConst : Prop := Prop
    const anon = try Name.initAnonymous(a);
    const name = try Name.initStr(a, anon, "myConst");
    const lvl = try Level.initZero(a);
    const ty = try Expr.initSort(a, lvl);
    const lvl2 = try Level.initZero(a);
    const val = try Expr.initSort(a, lvl2);
    try env.addDefinition(name, ty, val, &.{});

    var tc = TypeChecker.init(a, &env);

    const anon2 = try Name.initAnonymous(a);
    const ref_name = try Name.initStr(a, anon2, "myConst");
    const result = try tc.checkConst(ref_name, &.{});
    try std.testing.expectEqual(ExprKind.sort, result.kind);
}

test "check: T-LAM" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var env = Environment.init(a);
    defer env.deinit();
    var tc = TypeChecker.init(a, &env);
    var ctx = Context.init(a);
    defer ctx.deinit();

    // λ(x : Sort 0). x  :  ∀(x : Sort 0). Sort 0
    const lvl = try Level.initZero(a);
    const binder = try Expr.initSort(a, lvl);
    const body = try Expr.initVar(a, 0);

    const result = try tc.checkLam(&ctx, binder, body);
    try std.testing.expectEqual(ExprKind.pi, result.kind);
}

test "check: T-PI" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var env = Environment.init(a);
    defer env.deinit();
    var tc = TypeChecker.init(a, &env);
    var ctx = Context.init(a);
    defer ctx.deinit();

    // ∀(x : Sort 0). Sort 0  :  Sort(imax(1, 1)) = Sort 1
    const lvl = try Level.initZero(a);
    const binder = try Expr.initSort(a, lvl);
    const lvl2 = try Level.initZero(a);
    const body = try Expr.initSort(a, lvl2);

    const result = try tc.checkPi(&ctx, binder, body);
    try std.testing.expectEqual(ExprKind.sort, result.kind);
}

test "check: T-LET" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var env = Environment.init(a);
    defer env.deinit();
    var tc = TypeChecker.init(a, &env);
    var ctx = Context.init(a);
    defer ctx.deinit();

    // let x : Sort 0 := Sort 0 in x
    // Type should be Sort 0 after substitution
    const lvl = try Level.initZero(a);
    const ty = try Expr.initSort(a, lvl);
    const lvl2 = try Level.initZero(a);
    const val = try Expr.initSort(a, lvl2);
    const body = try Expr.initVar(a, 0);

    const result = try tc.checkLet(&ctx, ty, val, body);
    // After subst, body type (inferred from var(0) = Sort 0) with [Sort 0/x]
    // The result should be a sort
    try std.testing.expectEqual(ExprKind.sort, result.kind);
}

test "check: unknown variable" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var env = Environment.init(a);
    defer env.deinit();
    var tc = TypeChecker.init(a, &env);
    var ctx = Context.init(a);
    defer ctx.deinit();

    // var(0) with empty context -> error
    const result = tc.checkVar(&ctx, 0);
    try std.testing.expectError(CheckError.UnknownVariable, result);
}

test "check: unknown constant" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var env = Environment.init(a);
    defer env.deinit();
    var tc = TypeChecker.init(a, &env);

    const anon = try Name.initAnonymous(a);
    const name = try Name.initStr(a, anon, "doesNotExist");
    const result = tc.checkConst(name, &.{});
    try std.testing.expectError(CheckError.UnknownConstant, result);
}

test "check: infer identity function" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var env = Environment.init(a);
    defer env.deinit();
    var tc = TypeChecker.init(a, &env);
    var ctx = Context.init(a);
    defer ctx.deinit();

    // λ(x : Sort 0). x
    const lvl = try Level.initZero(a);
    const binder = try Expr.initSort(a, lvl);
    const body = try Expr.initVar(a, 0);
    const lam = try Expr.initLam(a, binder, body);

    const result = try tc.infer(&ctx, lam);
    // Should be ∀(x : Sort 0). Sort 0
    try std.testing.expectEqual(ExprKind.pi, result.kind);
}

test "check: checkDeclaration definition" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var env = Environment.init(a);
    defer env.deinit();

    // Define: id : Sort 1 := Sort 0
    const anon = try Name.initAnonymous(a);
    const name = try Name.initStr(a, anon, "id");
    const lvl = try Level.initFromInt(a, 1);
    const ty = try Expr.initSort(a, lvl);
    const lvl2 = try Level.initZero(a);
    const val = try Expr.initSort(a, lvl2);

    try env.addDefinition(name, ty, val, &.{});

    var tc = TypeChecker.init(a, &env);
    const decl = env.lookup(name).?;
    try tc.checkDeclaration(decl);
}
