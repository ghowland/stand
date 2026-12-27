// quotient.zig
//
// Quotient types: Quot, Quot.mk, Quot.lift, Quot.ind.
// Rule 18: four constants with specific typing and reduction rules.
// Quot.lift applied to Quot.mk reduces: Quot.lift f h (Quot.mk a) ≡ f a.

const std = @import("std");
const Allocator = std.mem.Allocator;
const name_mod = @import("name.zig");
const Name = name_mod.Name;
const expr_mod = @import("expr.zig");
const Expr = expr_mod.Expr;
const ExprKind = expr_mod.ExprKind;

pub const QuotientError = error{
    OutOfMemory,
    InvalidExpression,
    BadQuotient,
};

pub const QuotientKind = enum(i32) {
    // Quot (α : Sort u) (r : α → α → Prop) : Sort u
    quot = 0,

    // Quot.mk : α → Quot α r
    quot_mk = 1,

    // Quot.lift : (f : α → β) → (∀ a b, r a b → f a = f b) → Quot α r → β
    quot_lift = 2,

    // Quot.ind : (∀ a, motive (Quot.mk a)) → ∀ q, motive q
    quot_ind = 3,
};

// Check if an expression is a Quot.mk application.
// Returns the inner value `a` from `Quot.mk a`, or null if not a Quot.mk application.
pub fn isQuotMk(e: *const Expr) ?*const Expr {
    // Quot.mk a is App(Const("Quot.mk"), a)
    // But in practice, Quot.mk takes more arguments (α, r, a).
    // The innermost application's argument is a.
    if (e.kind != .app) return null;

    // Check if the function head is Quot.mk
    var head = e.func orelse return null;
    // Peel off applications to find the const head
    // Quot.mk α r a = App(App(App(Const(Quot.mk), α), r), a)
    // The argument of the outermost app is `a`
    while (head.kind == .app) {
        head = head.func orelse return null;
    }
    if (head.kind != .const_) return null;

    const cname = head.const_name orelse return null;
    if (!isQuotMkName(cname)) return null;

    // The outermost argument is the value being quoted
    return e.arg;
}

// Quot.lift reduction: Quot.lift f h (Quot.mk a) ≡ f a
// Given the arguments to a Quot.lift application, check if the last argument
// is Quot.mk and reduce if so.
// args should contain: [α, r, β, f, h, Quot.mk a]
// Returns App(f, a) or null if no reduction applies.
pub fn quotLiftReduce(args: []const *Expr, allocator: Allocator) QuotientError!?*Expr {
    if (args.len < 6) return null;

    // The last argument should be Quot.mk a
    const last_arg = args[args.len - 1];
    const inner_a = isQuotMk(last_arg) orelse return null;

    // f is at index 3 (after α, r, β)
    const f = args[3];

    // Result: f a
    const f_clone = cloneExpr(allocator, f) catch return QuotientError.OutOfMemory;
    const a_clone = cloneExpr(allocator, inner_a) catch return QuotientError.OutOfMemory;
    return Expr.initApp(allocator, f_clone, a_clone) catch return QuotientError.OutOfMemory;
}

fn isQuotMkName(name: *const Name) bool {
    if (name.kind != .str) return false;
    if (!std.mem.eql(u8, name.text[0..name.text_len], "mk")) return false;

    // Parent should be "Quot"
    if (name.parent) |parent| {
        if (parent.kind != .str) return false;
        return std.mem.eql(u8, parent.text[0..parent.text_len], "Quot");
    }
    return false;
}

fn isQuotLiftName(name: *const Name) bool {
    if (name.kind != .str) return false;
    if (!std.mem.eql(u8, name.text[0..name.text_len], "lift")) return false;

    if (name.parent) |parent| {
        if (parent.kind != .str) return false;
        return std.mem.eql(u8, parent.text[0..parent.text_len], "Quot");
    }
    return false;
}

fn cloneExpr(allocator: Allocator, e: *const Expr) QuotientError!*Expr {
    switch (e.kind) {
        .var_ => return Expr.initVar(allocator, e.db_index) catch return QuotientError.OutOfMemory,
        .sort => {
            if (e.level) |lvl| {
                const level_mod = @import("level.zig");
                const cloned = level_mod.Level.cloneLevel(lvl, allocator) catch return QuotientError.OutOfMemory;
                return Expr.initSort(allocator, cloned) catch return QuotientError.OutOfMemory;
            }
            return QuotientError.InvalidExpression;
        },
        .const_ => {
            const level_mod = @import("level.zig");
            var new_levels: [](*level_mod.Level) = &.{};
            if (e.const_levels.len > 0) {
                new_levels = allocator.alloc(*level_mod.Level, e.const_levels.len) catch return QuotientError.OutOfMemory;
                for (e.const_levels, 0..) |lvl, i| {
                    new_levels[i] = level_mod.Level.cloneLevel(lvl, allocator) catch return QuotientError.OutOfMemory;
                }
            }
            return Expr.initConst(allocator, e.const_name.?, new_levels) catch return QuotientError.OutOfMemory;
        },
        .app => {
            const f = try cloneExpr(allocator, e.func.?);
            const a = try cloneExpr(allocator, e.arg.?);
            return Expr.initApp(allocator, f, a) catch return QuotientError.OutOfMemory;
        },
        .lam => {
            const bt = try cloneExpr(allocator, e.binder_type.?);
            const bd = try cloneExpr(allocator, e.body.?);
            return Expr.initLam(allocator, bt, bd) catch return QuotientError.OutOfMemory;
        },
        .pi => {
            const bt = try cloneExpr(allocator, e.binder_type.?);
            const bd = try cloneExpr(allocator, e.body.?);
            return Expr.initPi(allocator, bt, bd) catch return QuotientError.OutOfMemory;
        },
        .let_ => {
            const t = try cloneExpr(allocator, e.let_type.?);
            const v = try cloneExpr(allocator, e.let_value.?);
            const b = try cloneExpr(allocator, e.body.?);
            return Expr.initLet(allocator, t, v, b) catch return QuotientError.OutOfMemory;
        },
        .lit => {
            if (e.literal.kind == .nat) {
                return Expr.initLitNat(allocator, e.literal.nat_value) catch return QuotientError.OutOfMemory;
            } else {
                return Expr.initLitString(allocator, e.literal.string_value[0..e.literal.string_len]) catch return QuotientError.OutOfMemory;
            }
        },
    }
}

// Tests

test "quotient: QuotientKind values" {
    try std.testing.expectEqual(@as(i32, 0), @intFromEnum(QuotientKind.quot));
    try std.testing.expectEqual(@as(i32, 1), @intFromEnum(QuotientKind.quot_mk));
    try std.testing.expectEqual(@as(i32, 2), @intFromEnum(QuotientKind.quot_lift));
    try std.testing.expectEqual(@as(i32, 3), @intFromEnum(QuotientKind.quot_ind));
}

test "quotient: isQuotMk detection" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // Build Quot.mk name: str(str(anonymous, "Quot"), "mk")
    const anon = try Name.initAnonymous(a);
    const quot_name = try Name.initStr(a, anon, "Quot");
    const mk_name = try Name.initStr(a, quot_name, "mk");

    // Quot.mk applied to arg: App(Const(Quot.mk), arg)
    const mk_const = try Expr.initConst(a, mk_name, &.{});
    const arg = try Expr.initLitNat(a, 42);
    const mk_app = try Expr.initApp(a, mk_const, arg);

    const inner = isQuotMk(mk_app);
    try std.testing.expect(inner != null);
    try std.testing.expectEqual(ExprKind.lit, inner.?.kind);
    try std.testing.expectEqual(@as(u64, 42), inner.?.literal.nat_value);
}

test "quotient: isQuotMk on non-quot returns null" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const v = try Expr.initVar(a, 0);
    try std.testing.expect(isQuotMk(v) == null);

    const anon = try Name.initAnonymous(a);
    const other_name = try Name.initStr(a, anon, "Other");
    const other_const = try Expr.initConst(a, other_name, &.{});
    const arg = try Expr.initLitNat(a, 1);
    const app = try Expr.initApp(a, other_const, arg);
    try std.testing.expect(isQuotMk(app) == null);
}

test "quotient: quotLiftReduce" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // Build: Quot.lift α r β f h (Quot.mk a)
    // We need 6 args: [α, r, β, f, h, Quot.mk(a)]

    const alpha = try Expr.initVar(a, 10); // placeholder α
    const r = try Expr.initVar(a, 11); // placeholder r
    const beta = try Expr.initVar(a, 12); // placeholder β
    const f = try Expr.initVar(a, 13); // the function f
    const h = try Expr.initVar(a, 14); // the proof h

    // Quot.mk a
    const anon = try Name.initAnonymous(a);
    const quot_name = try Name.initStr(a, anon, "Quot");
    const mk_name = try Name.initStr(a, quot_name, "mk");
    const mk_const = try Expr.initConst(a, mk_name, &.{});
    const inner_a = try Expr.initLitNat(a, 42);
    const mk_app = try Expr.initApp(a, mk_const, inner_a);

    var args = [_]*Expr{ alpha, r, beta, f, h, mk_app };

    const result = try quotLiftReduce(&args, a);
    try std.testing.expect(result != null);
    // Result should be App(f, 42)
    try std.testing.expectEqual(ExprKind.app, result.?.kind);
    try std.testing.expectEqual(ExprKind.var_, result.?.func.?.kind);
    try std.testing.expectEqual(@as(u32, 13), result.?.func.?.db_index); // f
    try std.testing.expectEqual(ExprKind.lit, result.?.arg.?.kind);
    try std.testing.expectEqual(@as(u64, 42), result.?.arg.?.literal.nat_value);
}

test "quotient: quotLiftReduce no match" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // Args where last arg is NOT Quot.mk
    var args_arr = [_]*Expr{
        try Expr.initVar(a, 0),
        try Expr.initVar(a, 1),
        try Expr.initVar(a, 2),
        try Expr.initVar(a, 3),
        try Expr.initVar(a, 4),
        try Expr.initVar(a, 5), // Not Quot.mk
    };

    const result = try quotLiftReduce(&args_arr, a);
    try std.testing.expect(result == null);
}
