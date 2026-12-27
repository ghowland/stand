// subst.zig
//
// Substitution and shifting on expression trees.
// substitute(e, replacement): replace de Bruijn index 0 in e with replacement.
// shift(e, delta, cutoff): shift all free variables in e by delta.
//
// For expressions deeper than 1024 nodes, uses an explicit heap-allocated
// work stack instead of function recursion to prevent stack overflow.

const std = @import("std");
const Allocator = std.mem.Allocator;
const expr_mod = @import("expr.zig");
const Expr = expr_mod.Expr;
const ExprKind = expr_mod.ExprKind;
const level_mod = @import("level.zig");
const Level = level_mod.Level;
const name_mod = @import("name.zig");
const Name = name_mod.Name;

pub const SubstError = error{
    OutOfMemory,
    InvalidExpression,
};

const RECURSION_LIMIT: usize = 1024;

// -- Shifting --

// Shift all free variables in e by delta.
// Variables with de Bruijn index >= cutoff are shifted.
// Variables below cutoff are bound and left unchanged.
// delta > 0: shift up (inserting a binder above).
// delta < 0: shift down (removing a binder above).
pub fn shift(allocator: Allocator, e: *const Expr, delta: i32, cutoff: u32) SubstError!*Expr {
    return shiftImpl(allocator, e, delta, cutoff, 0);
}

fn shiftImpl(allocator: Allocator, e: *const Expr, delta: i32, cutoff: u32, depth: usize) SubstError!*Expr {
    if (depth > RECURSION_LIMIT) {
        return shiftExplicitStack(allocator, e, delta, cutoff);
    }

    switch (e.kind) {
        .var_ => {
            if (e.db_index >= cutoff) {
                // Free variable: shift
                const new_index = @as(i64, @intCast(e.db_index)) + @as(i64, delta);
                if (new_index < 0) return SubstError.InvalidExpression;
                return Expr.initVar(allocator, @intCast(new_index));
            } else {
                // Bound variable: keep
                return Expr.initVar(allocator, e.db_index);
            }
        },
        .sort => {
            // Sorts contain no variables
            if (e.level) |lvl| {
                const cloned = try Level.cloneLevel(lvl, allocator);
                return Expr.initSort(allocator, cloned);
            }
            return SubstError.InvalidExpression;
        },
        .const_ => {
            // Constants contain no de Bruijn variables
            return cloneExprShallow(allocator, e);
        },
        .app => {
            const new_func = try shiftImpl(allocator, e.func.?, delta, cutoff, depth + 1);
            const new_arg = try shiftImpl(allocator, e.arg.?, delta, cutoff, depth + 1);
            return Expr.initApp(allocator, new_func, new_arg);
        },
        .lam => {
            // Under a binder: cutoff increases by 1
            const new_binder = try shiftImpl(allocator, e.binder_type.?, delta, cutoff, depth + 1);
            const new_body = try shiftImpl(allocator, e.body.?, delta, cutoff + 1, depth + 1);
            return Expr.initLam(allocator, new_binder, new_body);
        },
        .pi => {
            const new_binder = try shiftImpl(allocator, e.binder_type.?, delta, cutoff, depth + 1);
            const new_body = try shiftImpl(allocator, e.body.?, delta, cutoff + 1, depth + 1);
            return Expr.initPi(allocator, new_binder, new_body);
        },
        .let_ => {
            const new_type = try shiftImpl(allocator, e.let_type.?, delta, cutoff, depth + 1);
            const new_value = try shiftImpl(allocator, e.let_value.?, delta, cutoff, depth + 1);
            const new_body = try shiftImpl(allocator, e.body.?, delta, cutoff + 1, depth + 1);
            return Expr.initLet(allocator, new_type, new_value, new_body);
        },
        .lit => {
            // Literals have no variables
            return cloneExprShallow(allocator, e);
        },
        .proj => {
            const new_struct = try shiftImpl(allocator, e.proj_struct.?, delta, cutoff, depth + 1);
            return Expr.initProj(allocator, e.proj_type_name.?, e.proj_idx, new_struct);
        },
    }
}

// -- Substitution --

// Substitute: replace de Bruijn index 0 in e with replacement.
// After substitution, free variables in replacement are shifted up
// by the number of binders crossed.
// Free variables > 0 in e are shifted down by 1 (the binder is consumed).
pub fn substitute(allocator: Allocator, e: *const Expr, replacement: *const Expr) SubstError!*Expr {
    return substImpl(allocator, e, replacement, 0, 0);
}

fn substImpl(allocator: Allocator, e: *const Expr, replacement: *const Expr, target: u32, depth: usize) SubstError!*Expr {
    if (depth > RECURSION_LIMIT) {
        return substExplicitStack(allocator, e, replacement, target);
    }

    switch (e.kind) {
        .var_ => {
            if (e.db_index == target) {
                // This is the variable being substituted.
                // Shift the replacement up by `target` to account for binders crossed.
                return shift(allocator, replacement, @intCast(target), 0);
            } else if (e.db_index > target) {
                // Free variable above the target: shift down by 1
                return Expr.initVar(allocator, e.db_index - 1);
            } else {
                // Bound variable below target: keep
                return Expr.initVar(allocator, e.db_index);
            }
        },
        .sort => {
            if (e.level) |lvl| {
                const cloned = try Level.cloneLevel(lvl, allocator);
                return Expr.initSort(allocator, cloned);
            }
            return SubstError.InvalidExpression;
        },
        .const_ => {
            return cloneExprShallow(allocator, e);
        },
        .app => {
            const new_func = try substImpl(allocator, e.func.?, replacement, target, depth + 1);
            const new_arg = try substImpl(allocator, e.arg.?, replacement, target, depth + 1);
            return Expr.initApp(allocator, new_func, new_arg);
        },
        .lam => {
            const new_binder = try substImpl(allocator, e.binder_type.?, replacement, target, depth + 1);
            // Under a binder: target increases by 1
            const new_body = try substImpl(allocator, e.body.?, replacement, target + 1, depth + 1);
            return Expr.initLam(allocator, new_binder, new_body);
        },
        .pi => {
            const new_binder = try substImpl(allocator, e.binder_type.?, replacement, target, depth + 1);
            const new_body = try substImpl(allocator, e.body.?, replacement, target + 1, depth + 1);
            return Expr.initPi(allocator, new_binder, new_body);
        },
        .let_ => {
            const new_type = try substImpl(allocator, e.let_type.?, replacement, target, depth + 1);
            const new_value = try substImpl(allocator, e.let_value.?, replacement, target, depth + 1);
            const new_body = try substImpl(allocator, e.body.?, replacement, target + 1, depth + 1);
            return Expr.initLet(allocator, new_type, new_value, new_body);
        },
        .lit => {
            return cloneExprShallow(allocator, e);
        },
        .proj => {
            const new_struct = try substImpl(allocator, e.proj_struct.?, replacement, target, depth + 1);
            return Expr.initProj(allocator, e.proj_type_name.?, e.proj_idx, new_struct);
        },
    }
}

// -- Explicit stack versions for deep expressions --

const WorkAction = enum {
    shift_expr,
    subst_expr,
};

const ShiftWork = struct {
    expr: *const Expr,
    delta: i32,
    cutoff: u32,
    result_slot: usize, // index into results array where output goes
};

const SubstWork = struct {
    expr: *const Expr,
    replacement: *const Expr,
    target: u32,
    result_slot: usize,
};

const WorkItem = union(enum) {
    shift_item: ShiftWork,
    subst_item: SubstWork,
    // Assembly items: take completed sub-results and build composite expressions
    assemble_app: struct { func_slot: usize, arg_slot: usize, result_slot: usize },
    assemble_lam: struct { binder_slot: usize, body_slot: usize, result_slot: usize },
    assemble_pi: struct { binder_slot: usize, body_slot: usize, result_slot: usize },
    assemble_let: struct { type_slot: usize, value_slot: usize, body_slot: usize, result_slot: usize },
};

fn shiftExplicitStack(allocator: Allocator, root: *const Expr, delta: i32, cutoff: u32) SubstError!*Expr {
    var work_stack = std.array_list.Managed(WorkItem).init(allocator);
    defer work_stack.deinit();

    var results = std.array_list.Managed(?*Expr).init(allocator);
    defer results.deinit();

    // Reserve slot 0 for final result
    try results.append(null);

    try work_stack.append(.{ .shift_item = .{
        .expr = root,
        .delta = delta,
        .cutoff = cutoff,
        .result_slot = 0,
    } });

    while (work_stack.items.len > 0) {
        const item = work_stack.pop() orelse break;
        switch (item) {
            .shift_item => |si| {
                try processShiftItem(allocator, si, &work_stack, &results);
            },
            .subst_item => |si| {
                try processSubstItem(allocator, si, &work_stack, &results);
            },
            .assemble_app => |ai| {
                const func_expr = results.items[ai.func_slot] orelse return SubstError.InvalidExpression;
                const arg_expr = results.items[ai.arg_slot] orelse return SubstError.InvalidExpression;
                results.items[ai.result_slot] = try Expr.initApp(allocator, func_expr, arg_expr);
            },
            .assemble_lam => |ai| {
                const binder_expr = results.items[ai.binder_slot] orelse return SubstError.InvalidExpression;
                const body_expr = results.items[ai.body_slot] orelse return SubstError.InvalidExpression;
                results.items[ai.result_slot] = try Expr.initLam(allocator, binder_expr, body_expr);
            },
            .assemble_pi => |ai| {
                const binder_expr = results.items[ai.binder_slot] orelse return SubstError.InvalidExpression;
                const body_expr = results.items[ai.body_slot] orelse return SubstError.InvalidExpression;
                results.items[ai.result_slot] = try Expr.initPi(allocator, binder_expr, body_expr);
            },
            .assemble_let => |ai| {
                const type_expr = results.items[ai.type_slot] orelse return SubstError.InvalidExpression;
                const value_expr = results.items[ai.value_slot] orelse return SubstError.InvalidExpression;
                const body_expr = results.items[ai.body_slot] orelse return SubstError.InvalidExpression;
                results.items[ai.result_slot] = try Expr.initLet(allocator, type_expr, value_expr, body_expr);
            },
        }
    }

    return results.items[0] orelse SubstError.InvalidExpression;
}

fn processShiftItem(
    allocator: Allocator,
    si: ShiftWork,
    work_stack: *std.array_list.Managed(WorkItem),
    results: *std.array_list.Managed(?*Expr),
) SubstError!void {
    const e = si.expr;
    switch (e.kind) {
        .var_ => {
            if (e.db_index >= si.cutoff) {
                const new_index = @as(i64, @intCast(e.db_index)) + @as(i64, si.delta);
                if (new_index < 0) return SubstError.InvalidExpression;
                results.items[si.result_slot] = try Expr.initVar(allocator, @intCast(new_index));
            } else {
                results.items[si.result_slot] = try Expr.initVar(allocator, e.db_index);
            }
        },
        .sort => {
            if (e.level) |lvl| {
                const cloned = try Level.cloneLevel(lvl, allocator);
                results.items[si.result_slot] = try Expr.initSort(allocator, cloned);
            } else {
                return SubstError.InvalidExpression;
            }
        },
        .const_, .lit => {
            results.items[si.result_slot] = try cloneExprShallow(allocator, e);
        },
        .app => {
            const func_slot = results.items.len;
            try results.append(null);
            const arg_slot = results.items.len;
            try results.append(null);

            // Push assembly first (processed after children)
            try work_stack.append(.{ .assemble_app = .{
                .func_slot = func_slot,
                .arg_slot = arg_slot,
                .result_slot = si.result_slot,
            } });
            // Push children (processed before assembly due to stack order)
            try work_stack.append(.{ .shift_item = .{
                .expr = e.arg.?,
                .delta = si.delta,
                .cutoff = si.cutoff,
                .result_slot = arg_slot,
            } });
            try work_stack.append(.{ .shift_item = .{
                .expr = e.func.?,
                .delta = si.delta,
                .cutoff = si.cutoff,
                .result_slot = func_slot,
            } });
        },
        .lam => {
            const binder_slot = results.items.len;
            try results.append(null);
            const body_slot = results.items.len;
            try results.append(null);

            try work_stack.append(.{ .assemble_lam = .{
                .binder_slot = binder_slot,
                .body_slot = body_slot,
                .result_slot = si.result_slot,
            } });
            try work_stack.append(.{ .shift_item = .{
                .expr = e.body.?,
                .delta = si.delta,
                .cutoff = si.cutoff + 1,
                .result_slot = body_slot,
            } });
            try work_stack.append(.{ .shift_item = .{
                .expr = e.binder_type.?,
                .delta = si.delta,
                .cutoff = si.cutoff,
                .result_slot = binder_slot,
            } });
        },
        .pi => {
            const binder_slot = results.items.len;
            try results.append(null);
            const body_slot = results.items.len;
            try results.append(null);

            try work_stack.append(.{ .assemble_pi = .{
                .binder_slot = binder_slot,
                .body_slot = body_slot,
                .result_slot = si.result_slot,
            } });
            try work_stack.append(.{ .shift_item = .{
                .expr = e.body.?,
                .delta = si.delta,
                .cutoff = si.cutoff + 1,
                .result_slot = body_slot,
            } });
            try work_stack.append(.{ .shift_item = .{
                .expr = e.binder_type.?,
                .delta = si.delta,
                .cutoff = si.cutoff,
                .result_slot = binder_slot,
            } });
        },
        .let_ => {
            const type_slot = results.items.len;
            try results.append(null);
            const value_slot = results.items.len;
            try results.append(null);
            const body_slot = results.items.len;
            try results.append(null);

            try work_stack.append(.{ .assemble_let = .{
                .type_slot = type_slot,
                .value_slot = value_slot,
                .body_slot = body_slot,
                .result_slot = si.result_slot,
            } });
            try work_stack.append(.{ .shift_item = .{
                .expr = e.body.?,
                .delta = si.delta,
                .cutoff = si.cutoff + 1,
                .result_slot = body_slot,
            } });
            try work_stack.append(.{ .shift_item = .{
                .expr = e.let_value.?,
                .delta = si.delta,
                .cutoff = si.cutoff,
                .result_slot = value_slot,
            } });
            try work_stack.append(.{ .shift_item = .{
                .expr = e.let_type.?,
                .delta = si.delta,
                .cutoff = si.cutoff,
                .result_slot = type_slot,
            } });
        },
        .proj => {
            const shifted_struct = try shiftImpl(allocator, e.proj_struct.?, si.delta, si.cutoff, 0);
            results.items[si.result_slot] = try Expr.initProj(allocator, e.proj_type_name.?, e.proj_idx, shifted_struct);
        },
    }
}

fn substExplicitStack(allocator: Allocator, root: *const Expr, replacement: *const Expr, target: u32) SubstError!*Expr {
    var work_stack = std.array_list.Managed(WorkItem).init(allocator);
    defer work_stack.deinit();

    var results = std.array_list.Managed(?*Expr).init(allocator);
    defer results.deinit();

    try results.append(null);

    try work_stack.append(.{ .subst_item = .{
        .expr = root,
        .replacement = replacement,
        .target = target,
        .result_slot = 0,
    } });

    while (work_stack.items.len > 0) {
        const item = work_stack.pop() orelse break;
        switch (item) {
            .shift_item => |si| {
                try processShiftItem(allocator, si, &work_stack, &results);
            },
            .subst_item => |si| {
                try processSubstItem(allocator, si, &work_stack, &results);
            },
            .assemble_app => |ai| {
                const func_expr = results.items[ai.func_slot] orelse return SubstError.InvalidExpression;
                const arg_expr = results.items[ai.arg_slot] orelse return SubstError.InvalidExpression;
                results.items[ai.result_slot] = try Expr.initApp(allocator, func_expr, arg_expr);
            },
            .assemble_lam => |ai| {
                const binder_expr = results.items[ai.binder_slot] orelse return SubstError.InvalidExpression;
                const body_expr = results.items[ai.body_slot] orelse return SubstError.InvalidExpression;
                results.items[ai.result_slot] = try Expr.initLam(allocator, binder_expr, body_expr);
            },
            .assemble_pi => |ai| {
                const binder_expr = results.items[ai.binder_slot] orelse return SubstError.InvalidExpression;
                const body_expr = results.items[ai.body_slot] orelse return SubstError.InvalidExpression;
                results.items[ai.result_slot] = try Expr.initPi(allocator, binder_expr, body_expr);
            },
            .assemble_let => |ai| {
                const type_expr = results.items[ai.type_slot] orelse return SubstError.InvalidExpression;
                const value_expr = results.items[ai.value_slot] orelse return SubstError.InvalidExpression;
                const body_expr = results.items[ai.body_slot] orelse return SubstError.InvalidExpression;
                results.items[ai.result_slot] = try Expr.initLet(allocator, type_expr, value_expr, body_expr);
            },
        }
    }

    return results.items[0] orelse SubstError.InvalidExpression;
}

fn processSubstItem(
    allocator: Allocator,
    si: SubstWork,
    work_stack: *std.array_list.Managed(WorkItem),
    results: *std.array_list.Managed(?*Expr),
) SubstError!void {
    const e = si.expr;
    switch (e.kind) {
        .var_ => {
            if (e.db_index == si.target) {
                // Use the recursive shift since replacement is typically small
                results.items[si.result_slot] = try shift(allocator, si.replacement, @intCast(si.target), 0);
            } else if (e.db_index > si.target) {
                results.items[si.result_slot] = try Expr.initVar(allocator, e.db_index - 1);
            } else {
                results.items[si.result_slot] = try Expr.initVar(allocator, e.db_index);
            }
        },
        .sort => {
            if (e.level) |lvl| {
                const cloned = try Level.cloneLevel(lvl, allocator);
                results.items[si.result_slot] = try Expr.initSort(allocator, cloned);
            } else {
                return SubstError.InvalidExpression;
            }
        },
        .const_, .lit => {
            results.items[si.result_slot] = try cloneExprShallow(allocator, e);
        },
        .app => {
            const func_slot = results.items.len;
            try results.append(null);
            const arg_slot = results.items.len;
            try results.append(null);

            try work_stack.append(.{ .assemble_app = .{
                .func_slot = func_slot,
                .arg_slot = arg_slot,
                .result_slot = si.result_slot,
            } });
            try work_stack.append(.{ .subst_item = .{
                .expr = e.arg.?,
                .replacement = si.replacement,
                .target = si.target,
                .result_slot = arg_slot,
            } });
            try work_stack.append(.{ .subst_item = .{
                .expr = e.func.?,
                .replacement = si.replacement,
                .target = si.target,
                .result_slot = func_slot,
            } });
        },
        .lam => {
            const binder_slot = results.items.len;
            try results.append(null);
            const body_slot = results.items.len;
            try results.append(null);

            try work_stack.append(.{ .assemble_lam = .{
                .binder_slot = binder_slot,
                .body_slot = body_slot,
                .result_slot = si.result_slot,
            } });
            try work_stack.append(.{ .subst_item = .{
                .expr = e.body.?,
                .replacement = si.replacement,
                .target = si.target + 1,
                .result_slot = body_slot,
            } });
            try work_stack.append(.{ .subst_item = .{
                .expr = e.binder_type.?,
                .replacement = si.replacement,
                .target = si.target,
                .result_slot = binder_slot,
            } });
        },
        .pi => {
            const binder_slot = results.items.len;
            try results.append(null);
            const body_slot = results.items.len;
            try results.append(null);

            try work_stack.append(.{ .assemble_pi = .{
                .binder_slot = binder_slot,
                .body_slot = body_slot,
                .result_slot = si.result_slot,
            } });
            try work_stack.append(.{ .subst_item = .{
                .expr = e.body.?,
                .replacement = si.replacement,
                .target = si.target + 1,
                .result_slot = body_slot,
            } });
            try work_stack.append(.{ .subst_item = .{
                .expr = e.binder_type.?,
                .replacement = si.replacement,
                .target = si.target,
                .result_slot = binder_slot,
            } });
        },
        .let_ => {
            const type_slot = results.items.len;
            try results.append(null);
            const value_slot = results.items.len;
            try results.append(null);
            const body_slot = results.items.len;
            try results.append(null);

            try work_stack.append(.{ .assemble_let = .{
                .type_slot = type_slot,
                .value_slot = value_slot,
                .body_slot = body_slot,
                .result_slot = si.result_slot,
            } });
            try work_stack.append(.{ .subst_item = .{
                .expr = e.body.?,
                .replacement = si.replacement,
                .target = si.target + 1,
                .result_slot = body_slot,
            } });
            try work_stack.append(.{ .subst_item = .{
                .expr = e.let_value.?,
                .replacement = si.replacement,
                .target = si.target,
                .result_slot = value_slot,
            } });
            try work_stack.append(.{ .subst_item = .{
                .expr = e.let_type.?,
                .replacement = si.replacement,
                .target = si.target,
                .result_slot = type_slot,
            } });
        },
        .proj => {
            const new_struct = try substImpl(allocator, e.proj_struct.?, si.replacement, si.target, 0);
            results.items[si.result_slot] = try Expr.initProj(allocator, e.proj_type_name.?, e.proj_idx, new_struct);
        },
    }
}

// -- Helpers --

// Shallow clone: copies kind and immediate data, shares pointers for sub-expressions.
// Used for const_ and lit which have no de Bruijn variables.
fn cloneExprShallow(allocator: Allocator, e: *const Expr) SubstError!*Expr {
    switch (e.kind) {
        .const_ => {
            // Clone level list
            var new_levels: [](*Level) = &.{};
            if (e.const_levels.len > 0) {
                new_levels = try allocator.alloc(*Level, e.const_levels.len);
                for (e.const_levels, 0..) |lvl, i| {
                    new_levels[i] = try Level.cloneLevel(lvl, allocator);
                }
            }
            return Expr.initConst(allocator, e.const_name.?, new_levels);
        },
        .lit => {
            if (e.literal.kind == .nat) {
                return Expr.initLitNat(allocator, e.literal.nat_value);
            } else {
                return Expr.initLitString(allocator, e.literal.string_value[0..e.literal.string_len]);
            }
        },
        .proj => {
            const struct_c = try cloneExprShallow(allocator, e.proj_struct.?);
            return Expr.initProj(allocator, e.proj_type_name.?, e.proj_idx, struct_c);
        },
        else => return SubstError.InvalidExpression,
    }
}

// Substitute universe level parameters in an expression.
// Replaces Level.param(idx) with the corresponding level from args.
// param_names maps param_index to position in args.
pub fn substExprLevels(allocator: Allocator, e: *const Expr, level_args: [](*Level)) SubstError!*Expr {
    switch (e.kind) {
        .var_ => return Expr.initVar(allocator, e.db_index),
        .sort => {
            if (e.level) |lvl| {
                const new_lvl = lvl.substParams(level_args, allocator) catch return SubstError.OutOfMemory;
                return Expr.initSort(allocator, new_lvl);
            }
            return SubstError.InvalidExpression;
        },
        .const_ => {
            var new_levels: [](*Level) = &.{};
            if (e.const_levels.len > 0) {
                new_levels = allocator.alloc(*Level, e.const_levels.len) catch return SubstError.OutOfMemory;
                for (e.const_levels, 0..) |lvl, i| {
                    new_levels[i] = lvl.substParams(level_args, allocator) catch return SubstError.OutOfMemory;
                }
            }
            return Expr.initConst(allocator, e.const_name.?, new_levels);
        },
        .app => {
            const new_func = try substExprLevels(allocator, e.func.?, level_args);
            const new_arg = try substExprLevels(allocator, e.arg.?, level_args);
            return Expr.initApp(allocator, new_func, new_arg);
        },
        .lam => {
            const new_binder = try substExprLevels(allocator, e.binder_type.?, level_args);
            const new_body = try substExprLevels(allocator, e.body.?, level_args);
            return Expr.initLam(allocator, new_binder, new_body);
        },
        .pi => {
            const new_binder = try substExprLevels(allocator, e.binder_type.?, level_args);
            const new_body = try substExprLevels(allocator, e.body.?, level_args);
            return Expr.initPi(allocator, new_binder, new_body);
        },
        .let_ => {
            const new_type = try substExprLevels(allocator, e.let_type.?, level_args);
            const new_value = try substExprLevels(allocator, e.let_value.?, level_args);
            const new_body = try substExprLevels(allocator, e.body.?, level_args);
            return Expr.initLet(allocator, new_type, new_value, new_body);
        },
        .proj => {
            const new_struct = try substExprLevels(allocator, e.proj_struct.?, level_args);
            return Expr.initProj(allocator, e.proj_type_name.?, e.proj_idx, new_struct);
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

test "subst: identity" {
    // (λx. x) applied to y: substitute var(0) with var(42) in var(0) -> var(42)
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const body = try Expr.initVar(a, 0);
    const replacement = try Expr.initVar(a, 42);

    const result = try substitute(a, body, replacement);
    try std.testing.expectEqual(ExprKind.var_, result.kind);
    try std.testing.expectEqual(@as(u32, 42), result.db_index);
}

test "subst: free variable shift down" {
    // In (λx. y), y is var(1).  After substituting x (var(0)),
    // var(1) becomes var(0) because the lambda binder is consumed.
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const free_var = try Expr.initVar(a, 1);
    const replacement = try Expr.initLitNat(a, 99); // unused, var(1) != target 0

    const result = try substitute(a, free_var, replacement);
    try std.testing.expectEqual(ExprKind.var_, result.kind);
    try std.testing.expectEqual(@as(u32, 0), result.db_index);
}

test "subst: bound variable unchanged" {
    // var(0) below target is kept.  But target is 0, so this would match.
    // Test a variable that is bound below the target:
    // In body of a lambda, var(0) refers to the lambda's binder.
    // substitute at target=0 on the outer body:
    //   lam(T, var(0)) -> after subst on outer level, inner var(0) is bound.
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const lvl = try Level.initZero(a);
    const ty = try Expr.initSort(a, lvl);
    const inner_var = try Expr.initVar(a, 0); // bound by the lambda
    const lam_expr = try Expr.initLam(a, ty, inner_var);

    const replacement = try Expr.initLitNat(a, 99);

    // Substituting var(0) in lam(Sort0, var(0)):
    // The binder_type Sort0 has no vars.
    // The body var(0) is under one binder, so target becomes 1.
    // var(0) < target=1, so it stays var(0).
    const result = try substitute(a, lam_expr, replacement);
    try std.testing.expectEqual(ExprKind.lam, result.kind);
    try std.testing.expectEqual(ExprKind.var_, result.body.?.kind);
    try std.testing.expectEqual(@as(u32, 0), result.body.?.db_index);
}

test "subst: beta reduction (λx. x) a = a" {
    // (λx. x) applied to some term `a`:
    // body is var(0), replacement is a.
    // Result should be a.
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const body = try Expr.initVar(a, 0);
    const arg = try Expr.initLitNat(a, 42);

    const result = try substitute(a, body, arg);
    try std.testing.expectEqual(ExprKind.lit, result.kind);
    try std.testing.expectEqual(@as(u64, 42), result.literal.nat_value);
}

test "subst: beta reduction (λx. λy. x) a = λy. a" {
    // body = var(1) (x under two binders, x is at index 1 from inner perspective)
    // Wait, in de Bruijn: λx. λy. x has body λy.x where x = var(1)
    // The outer body is lam(T, var(1))
    // Substitute var(0) with `a` in lam(T, var(1)):
    //   binder: T has no vars, stays T
    //   body var(1): target becomes 1 under the binder, var(1) == target, so substitute.
    //   replacement `a` = litnat(42) shifted up by 1 = litnat(42) (no vars in literal)
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const al = arena.allocator();

    const lvl = try Level.initZero(al);
    const ty = try Expr.initSort(al, lvl);
    const inner_body = try Expr.initVar(al, 1); // refers to outer lambda's x
    const inner_lam = try Expr.initLam(al, ty, inner_body);

    const arg = try Expr.initLitNat(al, 42);

    const result = try substitute(al, inner_lam, arg);
    try std.testing.expectEqual(ExprKind.lam, result.kind);
    try std.testing.expectEqual(ExprKind.lit, result.body.?.kind);
    try std.testing.expectEqual(@as(u64, 42), result.body.?.literal.nat_value);
}

test "subst: app" {
    // substitute in (f x) where f=var(0) x=var(1)
    // with replacement = litnat(10)
    // f matches target 0 -> litnat(10)
    // x = var(1) > target 0 -> var(0) (shifted down)
    // result: app(litnat(10), var(0))
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const f = try Expr.initVar(a, 0);
    const x = try Expr.initVar(a, 1);
    const app = try Expr.initApp(a, f, x);

    const replacement = try Expr.initLitNat(a, 10);

    const result = try substitute(a, app, replacement);
    try std.testing.expectEqual(ExprKind.app, result.kind);
    try std.testing.expectEqual(ExprKind.lit, result.func.?.kind);
    try std.testing.expectEqual(@as(u64, 10), result.func.?.literal.nat_value);
    try std.testing.expectEqual(ExprKind.var_, result.arg.?.kind);
    try std.testing.expectEqual(@as(u32, 0), result.arg.?.db_index);
}

test "shift: shift up" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // var(0) shifted up by 1 from cutoff 0 -> var(1)
    const e = try Expr.initVar(a, 0);
    const result = try shift(a, e, 1, 0);
    try std.testing.expectEqual(@as(u32, 1), result.db_index);
}

test "shift: bound variable unaffected" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // var(0) with cutoff 1 is bound, stays var(0)
    const e = try Expr.initVar(a, 0);
    const result = try shift(a, e, 5, 1);
    try std.testing.expectEqual(@as(u32, 0), result.db_index);
}

test "shift: in lambda body" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // lam(T, var(1)) shifted up by 1: binder T unaffected,
    // body var(1) is free (index 1 >= cutoff 1 inside binder),
    // so becomes var(2)
    const lvl = try Level.initZero(a);
    const ty = try Expr.initSort(a, lvl);
    const body = try Expr.initVar(a, 1);
    const lam_expr = try Expr.initLam(a, ty, body);

    const result = try shift(a, lam_expr, 1, 0);
    try std.testing.expectEqual(ExprKind.lam, result.kind);
    try std.testing.expectEqual(@as(u32, 2), result.body.?.db_index);
}

test "shift: sort unchanged" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const lvl = try Level.initFromInt(a, 3);
    const e = try Expr.initSort(a, lvl);
    var result = try shift(a, e, 5, 0);
    try std.testing.expectEqual(ExprKind.sort, result.kind);
    try std.testing.expectEqual(@as(?u64, 3), result.level.?.toInt());
}

test "shift: let expression" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // let x : T = var(0) in var(1)
    // shift up by 1:
    //   type T (sort): unchanged
    //   value var(0): free, becomes var(1)
    //   body var(1): under binder, cutoff becomes 1, index 1 >= 1, becomes var(2)
    const lvl = try Level.initZero(a);
    const ty = try Expr.initSort(a, lvl);
    const val = try Expr.initVar(a, 0);
    const body = try Expr.initVar(a, 1);
    const let_expr = try Expr.initLet(a, ty, val, body);

    const result = try shift(a, let_expr, 1, 0);
    try std.testing.expectEqual(ExprKind.let_, result.kind);
    try std.testing.expectEqual(@as(u32, 1), result.let_value.?.db_index);
    try std.testing.expectEqual(@as(u32, 2), result.body.?.db_index);
}
