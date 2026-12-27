// env.zig
//
// Global environment: declarations, definitions, inductives, quotients.
// The environment is a map from Name to Declaration, keyed by BigInt hash.
// Collisions are resolved by exact structural comparison on Name.

const std = @import("std");
const Allocator = std.mem.Allocator;
const name_mod_for_hash = @import("name.zig");
const name_mod = @import("name.zig");
const Name = name_mod.Name;
const expr_mod = @import("expr.zig");
const Expr = expr_mod.Expr;
const level_mod = @import("level.zig");
const Level = level_mod.Level;
const reduce_mod = @import("reduce.zig");
const EnvLookup = reduce_mod.EnvLookup;
const inductive_mod = @import("inductive.zig");
const InductiveDecl = inductive_mod.InductiveDecl;
const ConstructorDecl = inductive_mod.ConstructorDecl;
const RecursorDecl = inductive_mod.RecursorDecl;
const quotient_mod = @import("quotient.zig");
const QuotientKind = quotient_mod.QuotientKind;

pub const EnvError = error{
    OutOfMemory,
    DuplicateDeclaration,
    UnknownConstant,
    InvalidExpression,
};

pub const DeclKind = enum(i32) {
    definition = 0,
    axiom = 1,
    inductive = 2,
    constructor = 3,
    recursor = 4,
    quotient = 5,
};

pub const Declaration = struct {
    kind: DeclKind,
    name: *Name,
    is_generated: bool = false,

    // definition, axiom: type expression
    type_expr: ?*Expr = null,

    // definition: value expression
    value_expr: ?*Expr = null,

    // definition, axiom: universe level parameter names
    level_params: []*Name = &.{},

    // inductive
    inductive_decl: ?*InductiveDecl = null,

    // constructor
    constructor_decl: ?*ConstructorDecl = null,

    // recursor
    recursor_decl: ?*RecursorDecl = null,

    // quotient
    quotient_kind: QuotientKind = .quot,
};

// Entry in the environment hash map.
// Stores the declaration and the original Name for collision resolution.
const EnvEntry = struct {
    decl: Declaration,
    hash_key: u64, // Truncated hash for HashMap indexing
};

pub const ConstructorInfo = struct {
    name: *Name,
    inductive_name: *Name,
    num_params: u32,
    num_fields: u32,
    type_expr: ?*Expr = null,
};

pub const Environment = struct {
    // Storage for declarations, indexed by name hash.
    // Uses a simple ArrayList of entries with linear probe on collision.
    // For 17 million declarations this is replaced with a proper hash map,
    // but for correctness the linear scan suffices.
    entries: std.array_list.Managed(EnvEntry),
    ctor_infos: std.array_list.Managed(ConstructorInfo),
    rec_infos: std.array_list.Managed(inductive_mod.RecursorInfo),
    allocator: Allocator,

    pub fn init(allocator: Allocator) Environment {
        return Environment{
            .entries = std.array_list.Managed(EnvEntry).init(allocator),
            .ctor_infos = std.array_list.Managed(ConstructorInfo).init(allocator),
            .rec_infos = std.array_list.Managed(inductive_mod.RecursorInfo).init(allocator),
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *Environment) void {
        self.entries.deinit();
        self.ctor_infos.deinit();
        self.rec_infos.deinit();
    }

    pub fn addDefinition(
        self: *Environment,
        name: *Name,
        type_expr: *Expr,
        value_expr: *Expr,
        level_params: []*Name,
    ) EnvError!void {
        if (self.lookupByName(name) != null) return EnvError.DuplicateDeclaration;

        const hash_key = computeHashKey(name, self.allocator) catch return EnvError.OutOfMemory;

        try self.entries.append(EnvEntry{
            .decl = Declaration{
                .kind = .definition,
                .name = name,
                .type_expr = type_expr,
                .value_expr = value_expr,
                .level_params = level_params,
            },
            .hash_key = hash_key,
        });
    }

    pub fn addAxiom(
        self: *Environment,
        name: *Name,
        type_expr: *Expr,
        level_params: []*Name,
    ) EnvError!void {
        if (self.lookupByName(name) != null) return EnvError.DuplicateDeclaration;

        const hash_key = computeHashKey(name, self.allocator) catch return EnvError.OutOfMemory;

        try self.entries.append(EnvEntry{
            .decl = Declaration{
                .kind = .axiom,
                .name = name,
                .type_expr = type_expr,
                .level_params = level_params,
            },
            .hash_key = hash_key,
        });
    }

    pub fn addInductive(self: *Environment, ind: *InductiveDecl) EnvError!void {
        if (self.lookupByName(ind.name) != null) return EnvError.DuplicateDeclaration;

        const hash_key = computeHashKey(ind.name, self.allocator) catch return EnvError.OutOfMemory;

        // Add the inductive type itself
        try self.entries.append(EnvEntry{
            .decl = Declaration{
                .kind = .inductive,
                .name = ind.name,
                .type_expr = ind.type_expr,
                .level_params = ind.level_params,
                .inductive_decl = ind,
            },
            .hash_key = hash_key,
        });

        // Add each constructor
        for (ind.constructors) |*ctor| {
            const ctor_hash = computeHashKey(ctor.name, self.allocator) catch return EnvError.OutOfMemory;
            try self.entries.append(EnvEntry{
                .decl = Declaration{
                    .kind = .constructor,
                    .name = ctor.name,
                    .type_expr = ctor.type_expr,
                    .constructor_decl = ctor,
                },
                .hash_key = ctor_hash,
            });
        }

        // Add the recursor if present
        if (ind.recursor) |rec| {
            const rec_hash = computeHashKey(rec.name, self.allocator) catch return EnvError.OutOfMemory;
            try self.entries.append(EnvEntry{
                .decl = Declaration{
                    .kind = .recursor,
                    .name = rec.name,
                    .type_expr = rec.type_expr,
                    .recursor_decl = rec,
                },
                .hash_key = rec_hash,
            });
        }
    }

    pub fn addQuotient(self: *Environment, name: *Name, type_expr: *Expr, qkind: QuotientKind) EnvError!void {
        if (self.lookupByName(name) != null) return EnvError.DuplicateDeclaration;

        const hash_key = computeHashKey(name, self.allocator) catch return EnvError.OutOfMemory;

        try self.entries.append(EnvEntry{
            .decl = Declaration{
                .kind = .quotient,
                .name = name,
                .type_expr = type_expr,
                .quotient_kind = qkind,
            },
            .hash_key = hash_key,
        });
    }

    pub fn addGeneratedAxiom(
        self: *Environment,
        name: *Name,
        type_expr: *Expr,
    ) EnvError!void {
        if (self.lookupByName(name) != null) return EnvError.DuplicateDeclaration;
        const hash_key = computeHashKey(name, self.allocator) catch return EnvError.OutOfMemory;
        try self.entries.append(EnvEntry{
            .decl = Declaration{
                .kind = .axiom,
                .name = name,
                .type_expr = type_expr,
                .is_generated = true,
            },
            .hash_key = hash_key,
        });
    }

    // Register constructor info for projection reduction.
    pub fn addConstructorInfo(self: *Environment, info: ConstructorInfo) EnvError!void {
        self.ctor_infos.append(info) catch return EnvError.OutOfMemory;
    }

    // Look up constructor info by name.
    pub fn lookupConstructorInfo(self: *const Environment, name: *const Name) ?ConstructorInfo {
        for (self.ctor_infos.items) |info| {
            if (Name.eql(info.name, name)) return info;
        }
        return null;
    }

    // Check if a name is a constructor.
    pub fn isConstructor(self: *const Environment, name: *const Name) bool {
        return self.lookupConstructorInfo(name) != null;
    }

    // Register recursor info for iota reduction.
    pub fn addRecursorInfo(self: *Environment, info: inductive_mod.RecursorInfo) EnvError!void {
        self.rec_infos.append(info) catch return EnvError.OutOfMemory;
    }

    // Look up recursor info by name.
    pub fn lookupRecursorInfo(self: *const Environment, name: *const Name) ?inductive_mod.RecursorInfo {
        for (self.rec_infos.items) |info| {
            if (Name.eql(info.name, name)) return info;
        }
        return null;
    }

    // Look up a declaration by Name.  Returns null if not found.
    // Uses exact structural comparison for collision resolution.
    pub fn lookup(self: *const Environment, name: *const Name) ?*const Declaration {
        return self.lookupByName(name);
    }

    fn lookupByName(self: *const Environment, name: *const Name) ?*const Declaration {
        for (self.entries.items) |*entry| {
            if (Name.eql(entry.decl.name, name)) {
                return &entry.decl;
            }
        }
        return null;
    }

    // Look up a definition's value expression by Name.
    // Returns null if not found or not a definition.
    pub fn lookupDefValue(self: *const Environment, name: *const Name) ?*Expr {
        const decl = self.lookupByName(name) orelse return null;
        if (decl.kind != .definition) return null;
        return decl.value_expr;
    }

    // Create an EnvLookup interface for use with reduce.zig.
    pub fn asEnvLookup(self: *const Environment) EnvLookup {
        return EnvLookup{
            .ctx = @ptrCast(@constCast(self)),
            .lookupDefValueFn = envLookupBridge,
            .lookupCtorInfoFn = envCtorInfoBridge,
            .lookupRecInfoFn = envRecInfoBridge,
        };
    }

    pub fn declarationCount(self: *const Environment) usize {
        return self.entries.items.len;
    }
};

fn envLookupBridge(ctx: *anyopaque, name: *const Name, allocator: Allocator) reduce_mod.ReduceError!?*Expr {
    _ = allocator;
    const env: *const Environment = @ptrCast(@alignCast(ctx));
    return env.lookupDefValue(name);
}

fn envCtorInfoBridge(ctx: *anyopaque, name: *const Name) ?ConstructorInfo {
    const env: *const Environment = @ptrCast(@alignCast(ctx));
    return env.lookupConstructorInfo(name);
}

fn envRecInfoBridge(ctx: *anyopaque, name: *const Name) ?inductive_mod.RecursorInfo {
    const env: *const Environment = @ptrCast(@alignCast(ctx));
    return env.lookupRecursorInfo(name);
}

fn computeHashKey(name: *const Name, allocator: Allocator) !u64 {
    var hash = try name_mod_for_hash.Name.hashName(name, allocator);
    defer hash.deinit();
    return hash.limbs[0];
}

// Tests

test "env: add and lookup definition" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var env = Environment.init(a);
    defer env.deinit();

    const anon = try Name.initAnonymous(a);
    const name = try Name.initStr(a, anon, "myDef");

    const lvl = try Level.initZero(a);
    const ty = try Expr.initSort(a, lvl);
    const val = try Expr.initLitNat(a, 42);

    try env.addDefinition(name, ty, val, &.{});

    const found = env.lookup(name);
    try std.testing.expect(found != null);
    try std.testing.expectEqual(DeclKind.definition, found.?.kind);
    try std.testing.expect(Name.eql(found.?.name, name));
    try std.testing.expectEqual(@as(u64, 42), found.?.value_expr.?.literal.nat_value);
}

test "env: add and lookup axiom" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var env = Environment.init(a);
    defer env.deinit();

    const anon = try Name.initAnonymous(a);
    const name = try Name.initStr(a, anon, "myAxiom");
    const lvl = try Level.initZero(a);
    const ty = try Expr.initSort(a, lvl);

    try env.addAxiom(name, ty, &.{});

    const found = env.lookup(name);
    try std.testing.expect(found != null);
    try std.testing.expectEqual(DeclKind.axiom, found.?.kind);
}

test "env: duplicate declaration rejected" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var env = Environment.init(a);
    defer env.deinit();

    const anon = try Name.initAnonymous(a);
    const name = try Name.initStr(a, anon, "dup");
    const lvl = try Level.initZero(a);
    const ty = try Expr.initSort(a, lvl);
    const val = try Expr.initLitNat(a, 1);

    try env.addDefinition(name, ty, val, &.{});

    const anon2 = try Name.initAnonymous(a);
    const name2 = try Name.initStr(a, anon2, "dup");
    const lvl2 = try Level.initZero(a);
    const ty2 = try Expr.initSort(a, lvl2);
    const val2 = try Expr.initLitNat(a, 2);

    const result = env.addDefinition(name2, ty2, val2, &.{});
    try std.testing.expectError(EnvError.DuplicateDeclaration, result);
}

test "env: lookup nonexistent returns null" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var env = Environment.init(a);
    defer env.deinit();

    const anon = try Name.initAnonymous(a);
    const name = try Name.initStr(a, anon, "nonexistent");

    try std.testing.expect(env.lookup(name) == null);
}

test "env: lookupDefValue" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var env = Environment.init(a);
    defer env.deinit();

    const anon = try Name.initAnonymous(a);
    const name = try Name.initStr(a, anon, "def1");
    const lvl = try Level.initZero(a);
    const ty = try Expr.initSort(a, lvl);
    const val = try Expr.initLitNat(a, 99);

    try env.addDefinition(name, ty, val, &.{});

    const val_found = env.lookupDefValue(name);
    try std.testing.expect(val_found != null);
    try std.testing.expectEqual(@as(u64, 99), val_found.?.literal.nat_value);

    // Axiom should not return a value
    const anon2 = try Name.initAnonymous(a);
    const ax_name = try Name.initStr(a, anon2, "ax1");
    const lvl2 = try Level.initZero(a);
    const ty2 = try Expr.initSort(a, lvl2);
    try env.addAxiom(ax_name, ty2, &.{});

    try std.testing.expect(env.lookupDefValue(ax_name) == null);
}

test "env: asEnvLookup for delta reduction" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var env = Environment.init(a);
    defer env.deinit();

    // Define: id := λx. x
    const anon = try Name.initAnonymous(a);
    const name = try Name.initStr(a, anon, "id");
    const lvl = try Level.initZero(a);
    const ty = try Expr.initSort(a, lvl);
    const lvl2 = try Level.initZero(a);
    const binder = try Expr.initSort(a, lvl2);
    const body = try Expr.initVar(a, 0);
    const val = try Expr.initLam(a, binder, body);

    try env.addDefinition(name, ty, val, &.{});

    // Create a const reference to id and reduce
    const anon2 = try Name.initAnonymous(a);
    const ref_name = try Name.initStr(a, anon2, "id");
    const const_expr = try Expr.initConst(a, ref_name, &.{});

    const lookup = env.asEnvLookup();
    const reduced = try reduce_mod.whnf(a, const_expr, lookup);
    try std.testing.expectEqual(expr_mod.ExprKind.lam, reduced.kind);
}

test "env: declarationCount" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var env = Environment.init(a);
    defer env.deinit();

    try std.testing.expectEqual(@as(usize, 0), env.declarationCount());

    const anon = try Name.initAnonymous(a);
    const n1 = try Name.initStr(a, anon, "a");
    const lvl = try Level.initZero(a);
    const ty = try Expr.initSort(a, lvl);
    try env.addAxiom(n1, ty, &.{});

    try std.testing.expectEqual(@as(usize, 1), env.declarationCount());
}
