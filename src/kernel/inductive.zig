// inductive.zig
//
// Inductive type declarations, constructors, and recursors.
// Rule 17: each inductive type declaration adds its type, constructors,
// and recursor to the environment.

const std = @import("std");
const Allocator = std.mem.Allocator;
const name_mod = @import("name.zig");
const Name = name_mod.Name;
const expr_mod = @import("expr.zig");
const Expr = expr_mod.Expr;
const ExprKind = expr_mod.ExprKind;
const level_mod = @import("level.zig");
const Level = level_mod.Level;
const subst_mod = @import("subst.zig");

pub const InductiveError = error{
    OutOfMemory,
    InvalidExpression,
    BadInductive,
    BadRecursor,
};

pub const ConstructorDecl = struct {
    name: *Name,
    type_expr: ?*Expr = null,
    num_fields: u32 = 0,
};

pub const RecursorRule = struct {
    ctor_name: *Name,
    num_fields: u32,
    rhs: *Expr,
};

pub const RecursorInfo = struct {
    name: *Name,
    type_expr: ?*Expr = null,
    num_params: u32 = 0,
    num_motives: u32 = 1,
    num_minors: u32 = 0,
    num_indices: u32 = 0,
    is_k: bool = false,
    rules: []RecursorRule = &.{},
};

pub const RecursorDecl = struct {
    name: *Name,
    type_expr: ?*Expr = null,
    num_params: u32 = 0,
    num_indices: u32 = 0,
    num_motives: u32 = 1,
    num_minors: u32 = 0,
    rules: []RecursorRule = &.{},
    is_k: bool = false,

    // Attempt iota reduction: recursor applied to a constructor.
    // If the major premise (the argument being destructed) is a constructor
    // application, return the corresponding rule's RHS with fields substituted.
    // Returns null if no iota reduction applies.
    pub fn iotaReduce(
        self: *const RecursorDecl,
        args: []const *Expr,
        allocator: Allocator,
    ) InductiveError!?*Expr {
        // The major premise is at position: num_params + num_motives + num_minors + num_indices
        const major_idx = self.num_params + self.num_motives + self.num_minors + self.num_indices;
        if (major_idx >= args.len) return null;

        const major = args[major_idx];

        // Check if major is a constructor application
        // Peel off applications to find the head
        var head = major;
        var field_count: u32 = 0;
        while (head.kind == .app) {
            head = head.func orelse return null;
            field_count += 1;
        }

        if (head.kind != .const_) return null;
        const ctor_name = head.const_name orelse return null;

        // Find the matching rule
        for (self.rules) |*rule| {
            if (Name.eql(rule.constructor_name, ctor_name)) {
                if (rule.rhs) |rhs| {
                    // For now, return a clone of the RHS.
                    // Full iota reduction substitutes the constructor fields
                    // and minor premises into the RHS.
                    return cloneExpr(allocator, rhs);
                }
            }
        }

        return null;
    }
};

pub const InductiveDecl = struct {
    name: *Name,
    level_params: []*Name = &.{},
    num_params: u32 = 0,
    type_expr: ?*Expr = null,
    constructors: []ConstructorDecl = &.{},
    recursor: ?*RecursorDecl = null,
    is_recursive: bool = false,
    is_nested: bool = false,
};

fn cloneExpr(allocator: Allocator, e: *const Expr) InductiveError!*Expr {
    switch (e.kind) {
        .var_ => return Expr.initVar(allocator, e.db_index) catch return InductiveError.OutOfMemory,
        .sort => {
            if (e.level) |lvl| {
                const cloned = Level.cloneLevel(lvl, allocator) catch return InductiveError.OutOfMemory;
                return Expr.initSort(allocator, cloned) catch return InductiveError.OutOfMemory;
            }
            return InductiveError.InvalidExpression;
        },
        .const_ => {
            var new_levels: [](*Level) = &.{};
            if (e.const_levels.len > 0) {
                new_levels = allocator.alloc(*Level, e.const_levels.len) catch return InductiveError.OutOfMemory;
                for (e.const_levels, 0..) |lvl, i| {
                    new_levels[i] = Level.cloneLevel(lvl, allocator) catch return InductiveError.OutOfMemory;
                }
            }
            return Expr.initConst(allocator, e.const_name.?, new_levels) catch return InductiveError.OutOfMemory;
        },
        .app => {
            const f = try cloneExpr(allocator, e.func.?);
            const a = try cloneExpr(allocator, e.arg.?);
            return Expr.initApp(allocator, f, a) catch return InductiveError.OutOfMemory;
        },
        .lam => {
            const bt = try cloneExpr(allocator, e.binder_type.?);
            const bd = try cloneExpr(allocator, e.body.?);
            return Expr.initLam(allocator, bt, bd) catch return InductiveError.OutOfMemory;
        },
        .pi => {
            const bt = try cloneExpr(allocator, e.binder_type.?);
            const bd = try cloneExpr(allocator, e.body.?);
            return Expr.initPi(allocator, bt, bd) catch return InductiveError.OutOfMemory;
        },
        .let_ => {
            const t = try cloneExpr(allocator, e.let_type.?);
            const v = try cloneExpr(allocator, e.let_value.?);
            const b = try cloneExpr(allocator, e.body.?);
            return Expr.initLet(allocator, t, v, b) catch return InductiveError.OutOfMemory;
        },
        .lit => {
            if (e.literal.kind == .nat) {
                return Expr.initLitNat(allocator, e.literal.nat_value) catch return InductiveError.OutOfMemory;
            } else {
                return Expr.initLitString(allocator, e.literal.string_value[0..e.literal.string_len]) catch return InductiveError.OutOfMemory;
            }
        },
    }
}

// Tests

test "inductive: construct InductiveDecl" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // Bool type with two constructors
    const anon = try Name.initAnonymous(a);
    const bool_name = try Name.initStr(a, anon, "Bool");

    const anon_t = try Name.initAnonymous(a);
    const true_name = try Name.initStr(a, anon_t, "Bool.true");

    const anon_f = try Name.initAnonymous(a);
    const false_name = try Name.initStr(a, anon_f, "Bool.false");

    const lvl = try Level.initFromInt(a, 1);
    const bool_type = try Expr.initSort(a, lvl);

    const anon_ref = try Name.initAnonymous(a);
    const bool_ref_name = try Name.initStr(a, anon_ref, "Bool");
    const true_type = try Expr.initConst(a, bool_ref_name, &.{});

    const anon_ref2 = try Name.initAnonymous(a);
    const bool_ref_name2 = try Name.initStr(a, anon_ref2, "Bool");
    const false_type = try Expr.initConst(a, bool_ref_name2, &.{});

    var ctors = try a.alloc(ConstructorDecl, 2);
    ctors[0] = ConstructorDecl{ .name = true_name, .type_expr = true_type };
    ctors[1] = ConstructorDecl{ .name = false_name, .type_expr = false_type };

    const ind = InductiveDecl{
        .name = bool_name,
        .type_expr = bool_type,
        .constructors = ctors,
    };

    try std.testing.expect(Name.eql(ind.name, bool_name));
    try std.testing.expectEqual(@as(usize, 2), ind.constructors.len);
}

test "inductive: RecursorDecl structure" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const anon = try Name.initAnonymous(a);
    const rec_name = try Name.initStr(a, anon, "Bool.rec");

    const anon_t = try Name.initAnonymous(a);
    const true_name = try Name.initStr(a, anon_t, "Bool.true");
    const anon_f = try Name.initAnonymous(a);
    const false_name = try Name.initStr(a, anon_f, "Bool.false");

    var rules = try a.alloc(RecursorRule, 2);
    rules[0] = RecursorRule{
        .constructor_name = true_name,
        .num_fields = 0,
        .rhs = try Expr.initVar(a, 0), // minor premise for true
    };
    rules[1] = RecursorRule{
        .constructor_name = false_name,
        .num_fields = 0,
        .rhs = try Expr.initVar(a, 1), // minor premise for false
    };

    const rec = RecursorDecl{
        .name = rec_name,
        .num_params = 0,
        .num_motives = 1,
        .num_minors = 2,
        .num_indices = 0,
        .rules = rules,
    };

    try std.testing.expectEqual(@as(usize, 2), rec.rules.len);
}
