// expr.zig
//
// Expression AST for the type-checking kernel.
// All Expr nodes are heap-allocated through an arena allocator.
// No stack-allocated expression trees.

const std = @import("std");
const Allocator = std.mem.Allocator;
const name_mod = @import("name.zig");
const Name = name_mod.Name;
const level_mod = @import("level.zig");
const Level = level_mod.Level;

pub const ExprKind = enum(i32) {
    var_ = 0, // de Bruijn variable
    sort = 1, // Sort u
    const_ = 2, // constant reference
    app = 3, // function application
    lam = 4, // lambda abstraction
    pi = 5, // dependent function type (forall)
    let_ = 6, // let binding
    lit = 7, // string/nat literal
    proj = 8, // projection: typeName.idx struct
};

pub const LiteralKind = enum(i32) {
    nat = 0,
    string = 1,
};

pub const Literal = struct {
    kind: LiteralKind = .nat,
    nat_value: u64 = 0,
    string_value: [name_mod.TEXT_LEN_MAX]u8 = [_]u8{0} ** name_mod.TEXT_LEN_MAX,
    string_len: usize = 0,
};

pub const Expr = struct {
    kind: ExprKind,

    // var_
    db_index: u32 = 0,

    // sort
    level: ?*Level = null,

    // const_
    const_name: ?*Name = null,
    const_levels: [](*Level) = &.{},

    // app, lam, pi
    func: ?*Expr = null, // app: function; unused for lam/pi
    arg: ?*Expr = null, // app: argument; unused for lam/pi
    binder_type: ?*Expr = null, // lam, pi: the type of the bound variable
    body: ?*Expr = null, // lam, pi, let_: the body expression

    // let_
    let_type: ?*Expr = null, // let: type annotation
    let_value: ?*Expr = null, // let: the value being bound

    // lit
    literal: Literal = .{},

    // proj
    proj_type_name: ?*Name = null,
    proj_idx: u32 = 0,
    proj_struct: ?*Expr = null,

    allocator: Allocator,

    // -- Construction --

    pub fn initVar(allocator: Allocator, index: u32) !*Expr {
        const e = try allocator.create(Expr);
        e.* = Expr{
            .kind = .var_,
            .db_index = index,
            .allocator = allocator,
        };
        return e;
    }

    pub fn initSort(allocator: Allocator, lvl: *Level) !*Expr {
        const e = try allocator.create(Expr);
        e.* = Expr{
            .kind = .sort,
            .level = lvl,
            .allocator = allocator,
        };
        return e;
    }

    pub fn initConst(allocator: Allocator, cname: *Name, levels: [](*Level)) !*Expr {
        const e = try allocator.create(Expr);
        e.* = Expr{
            .kind = .const_,
            .const_name = cname,
            .const_levels = levels,
            .allocator = allocator,
        };
        return e;
    }

    pub fn initApp(allocator: Allocator, func_expr: *Expr, arg_expr: *Expr) !*Expr {
        const e = try allocator.create(Expr);
        e.* = Expr{
            .kind = .app,
            .func = func_expr,
            .arg = arg_expr,
            .allocator = allocator,
        };
        return e;
    }

    pub fn initLam(allocator: Allocator, binder: *Expr, body_expr: *Expr) !*Expr {
        const e = try allocator.create(Expr);
        e.* = Expr{
            .kind = .lam,
            .binder_type = binder,
            .body = body_expr,
            .allocator = allocator,
        };
        return e;
    }

    pub fn initPi(allocator: Allocator, binder: *Expr, body_expr: *Expr) !*Expr {
        const e = try allocator.create(Expr);
        e.* = Expr{
            .kind = .pi,
            .binder_type = binder,
            .body = body_expr,
            .allocator = allocator,
        };
        return e;
    }

    pub fn initLet(allocator: Allocator, type_expr: *Expr, value_expr: *Expr, body_expr: *Expr) !*Expr {
        const e = try allocator.create(Expr);
        e.* = Expr{
            .kind = .let_,
            .let_type = type_expr,
            .let_value = value_expr,
            .body = body_expr,
            .allocator = allocator,
        };
        return e;
    }

    pub fn initLitNat(allocator: Allocator, value: u64) !*Expr {
        const e = try allocator.create(Expr);
        e.* = Expr{
            .kind = .lit,
            .literal = Literal{
                .kind = .nat,
                .nat_value = value,
            },
            .allocator = allocator,
        };
        return e;
    }

    pub fn initLitString(allocator: Allocator, text: []const u8) !*Expr {
        const e = try allocator.create(Expr);
        e.* = Expr{
            .kind = .lit,
            .allocator = allocator,
        };
        e.literal.kind = .string;
        const copy_len = @min(text.len, name_mod.TEXT_LEN_MAX);
        @memcpy(e.literal.string_value[0..copy_len], text[0..copy_len]);
        e.literal.string_len = copy_len;
        return e;
    }

    pub fn initProj(allocator: Allocator, type_name: *Name, idx: u32, struct_expr: *Expr) !*Expr {
        const e = try allocator.create(Expr);
        e.* = Expr{
            .kind = .proj,
            .proj_type_name = type_name,
            .proj_idx = idx,
            .proj_struct = struct_expr,
            .allocator = allocator,
        };
        return e;
    }

    // -- Predicates --

    pub fn isVar(self: *const Expr) bool {
        return self.kind == .var_;
    }

    pub fn isSort(self: *const Expr) bool {
        return self.kind == .sort;
    }

    pub fn isPi(self: *const Expr) bool {
        return self.kind == .pi;
    }

    pub fn isLam(self: *const Expr) bool {
        return self.kind == .lam;
    }

    pub fn isApp(self: *const Expr) bool {
        return self.kind == .app;
    }

    pub fn isLet(self: *const Expr) bool {
        return self.kind == .let_;
    }

    pub fn isConst(self: *const Expr) bool {
        return self.kind == .const_;
    }

    // Check if this is Sort(Prop), i.e. Sort(Level.zero).
    pub fn isProp(self: *const Expr) bool {
        if (self.kind != .sort) return false;
        if (self.level) |lvl| {
            return lvl.kind == .zero;
        }
        return false;
    }
};

// Tests

test "Expr: var" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var e = try Expr.initVar(a, 0);
    try std.testing.expect(e.isVar());
    try std.testing.expectEqual(@as(u32, 0), e.db_index);
}

test "Expr: sort" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const lvl = try Level.initZero(a);
    var e = try Expr.initSort(a, lvl);
    try std.testing.expect(e.isSort());
    try std.testing.expect(e.isProp());
}

test "Expr: app" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const f = try Expr.initVar(a, 0);
    const x = try Expr.initVar(a, 1);
    var app = try Expr.initApp(a, f, x);
    try std.testing.expect(app.isApp());
    try std.testing.expectEqual(@as(u32, 0), app.func.?.db_index);
    try std.testing.expectEqual(@as(u32, 1), app.arg.?.db_index);
}

test "Expr: lam" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const lvl = try Level.initZero(a);
    const ty = try Expr.initSort(a, lvl);
    const body = try Expr.initVar(a, 0);
    var lam = try Expr.initLam(a, ty, body);
    try std.testing.expect(lam.isLam());
}

test "Expr: pi" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const lvl = try Level.initZero(a);
    const ty = try Expr.initSort(a, lvl);
    const body = try Expr.initVar(a, 0);
    var pi = try Expr.initPi(a, ty, body);
    try std.testing.expect(pi.isPi());
}

test "Expr: let" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const lvl = try Level.initZero(a);
    const ty = try Expr.initSort(a, lvl);
    const val = try Expr.initLitNat(a, 42);
    const body = try Expr.initVar(a, 0);
    var let_expr = try Expr.initLet(a, ty, val, body);
    try std.testing.expect(let_expr.isLet());
}

test "Expr: lit nat" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const e = try Expr.initLitNat(a, 42);
    try std.testing.expectEqual(ExprKind.lit, e.kind);
    try std.testing.expectEqual(@as(u64, 42), e.literal.nat_value);
}

test "Expr: const" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const anon = try Name.initAnonymous(a);
    const nat_name = try Name.initStr(a, anon, "Nat");
    var e = try Expr.initConst(a, nat_name, &.{});
    try std.testing.expect(e.isConst());
}
