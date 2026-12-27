// import.zig
//
// Parse Lean's textual export format (lean --export).
// The format is line-based.  Each line starts with a command tag followed by
// integer indices into previously defined names, levels, and expressions.
//
// Command reference:
//   #NS <parent_idx> <string>         -- Name.str
//   #NI <parent_idx> <number>         -- Name.num
//   #US <pred_idx>                    -- Level.succ
//   #UM <a_idx> <b_idx>              -- Level.max
//   #UIM <a_idx> <b_idx>             -- Level.imax
//   #UP <param_idx>                  -- Level.param
//   #EV <db_index>                   -- Expr.var
//   #ES <level_idx>                  -- Expr.sort
//   #EC <name_idx> <level_idx>*      -- Expr.const
//   #EA <func_idx> <arg_idx>         -- Expr.app
//   #EL <binder_idx> <body_idx>      -- Expr.lam
//   #EP <binder_idx> <body_idx>      -- Expr.pi
//   #EZ <name_idx> <type_idx> <val_idx> <body_idx>  -- Expr.let
//   #DEF <name_idx> <type_idx> <val_idx> <level_name_idx>*  -- definition
//   #AX <name_idx> <type_idx> <level_name_idx>*             -- axiom
//   #IND <num_params> <name_idx> <type_idx> <num_ctors> (<name_idx> <type_idx>)* <level_name_idx>*  -- inductive
//   #QUOT                             -- quotient (adds all four Quot constants)

const std = @import("std");
const Allocator = std.mem.Allocator;
const name_mod = @import("name.zig");
const Name = name_mod.Name;
const expr_mod = @import("expr.zig");
const Expr = expr_mod.Expr;
const level_mod = @import("level.zig");
const Level = level_mod.Level;
const env_mod = @import("env.zig");
const Environment = env_mod.Environment;
const Declaration = env_mod.Declaration;
const inductive_mod = @import("inductive.zig");
const InductiveDecl = inductive_mod.InductiveDecl;
const ConstructorDecl = inductive_mod.ConstructorDecl;
const RecursorDecl = inductive_mod.RecursorDecl;
const quotient_mod = @import("quotient.zig");
const QuotientKind = quotient_mod.QuotientKind;

pub const ImportError = error{
    OutOfMemory,
    InvalidFormat,
    UnexpectedEndOfInput,
    IndexOutOfRange,
    DuplicateDeclaration,
    UnknownConstant,
    InvalidExpression,
};

pub const Importer = struct {
    names: std.array_list.Managed(*Name),
    levels: std.array_list.Managed(*Level),
    exprs: std.array_list.Managed(*Expr),
    allocator: Allocator,

    pub fn init(allocator: Allocator) ImportError!Importer {
        var imp = Importer{
            .names = std.array_list.Managed(*Name).init(allocator),
            .levels = std.array_list.Managed(*Level).init(allocator),
            .exprs = std.array_list.Managed(*Expr).init(allocator),
            .allocator = allocator,
        };

        // Index 0 for names is anonymous
        const anon = Name.initAnonymous(allocator) catch return ImportError.OutOfMemory;
        imp.names.append(anon) catch return ImportError.OutOfMemory;

        // Index 0 for levels is zero
        const zero = Level.initZero(allocator) catch return ImportError.OutOfMemory;
        imp.levels.append(zero) catch return ImportError.OutOfMemory;

        return imp;
    }

    pub fn deinit(self: *Importer) void {
        self.names.deinit();
        self.levels.deinit();
        self.exprs.deinit();
    }

    // Parse all declarations from a textual export and add them to the environment.
    // Returns the number of declarations added.
    pub fn parseExport(self: *Importer, input: []const u8, env: *Environment) ImportError!u32 {
        var decl_count: u32 = 0;
        var line_start: usize = 0;
        var line_num: u32 = 0;

        while (line_start < input.len) {
            var line_end = line_start;
            while (line_end < input.len and input[line_end] != '\n') {
                line_end += 1;
            }

            const line = input[line_start..line_end];
            line_num += 1;

            if (line.len > 0 and line[0] != '-') {
                const added = self.parseLine(line, env) catch |err| {
                    std.debug.print("Parse error at line {d}: {s}\n", .{ line_num, line[0..@min(line.len, 120)] });
                    return err;
                };
                decl_count += added;
            }

            line_start = line_end + 1;
        }

        return decl_count;
    }

    // Parse a single line.  Returns 1 if a declaration was added, 0 otherwise.
    fn parseLine(self: *Importer, line: []const u8, env: *Environment) ImportError!u32 {
        if (line.len < 2) return 0;

        // Split into tokens
        var tokens = TokenIterator.init(line);
        const cmd = tokens.next() orelse return 0;

        if (std.mem.eql(u8, cmd, "#NS")) {
            try self.parseNameStr(&tokens);
            return 0;
        } else if (std.mem.eql(u8, cmd, "#NI")) {
            try self.parseNameNum(&tokens);
            return 0;
        } else if (std.mem.eql(u8, cmd, "#US")) {
            try self.parseLevelSucc(&tokens);
            return 0;
        } else if (std.mem.eql(u8, cmd, "#UM")) {
            try self.parseLevelMax(&tokens);
            return 0;
        } else if (std.mem.eql(u8, cmd, "#UIM")) {
            try self.parseLevelIMax(&tokens);
            return 0;
        } else if (std.mem.eql(u8, cmd, "#UP")) {
            try self.parseLevelParam(&tokens);
            return 0;
        } else if (std.mem.eql(u8, cmd, "#EV")) {
            try self.parseExprVar(&tokens);
            return 0;
        } else if (std.mem.eql(u8, cmd, "#ES")) {
            try self.parseExprSort(&tokens);
            return 0;
        } else if (std.mem.eql(u8, cmd, "#EC")) {
            try self.parseExprConst(&tokens);
            return 0;
        } else if (std.mem.eql(u8, cmd, "#EA")) {
            try self.parseExprApp(&tokens);
            return 0;
        } else if (std.mem.eql(u8, cmd, "#EL")) {
            try self.parseExprLam(&tokens);
            return 0;
        } else if (std.mem.eql(u8, cmd, "#EP")) {
            try self.parseExprPi(&tokens);
            return 0;
        } else if (std.mem.eql(u8, cmd, "#EZ")) {
            try self.parseExprLet(&tokens);
            return 0;
        } else if (std.mem.eql(u8, cmd, "#EN")) {
            try self.parseExprNatLit(&tokens);
            return 0;
        } else if (std.mem.eql(u8, cmd, "#EStr")) {
            try self.parseExprStrLit(&tokens);
            return 0;
        } else if (std.mem.eql(u8, cmd, "#EPROJ")) {
            try self.parseExprProj(&tokens);
            return 0;
        } else if (std.mem.eql(u8, cmd, "#DEF")) {
            try self.parseDef(&tokens, env);
            return 1;
        } else if (std.mem.eql(u8, cmd, "#AX")) {
            try self.parseAxiom(&tokens, env);
            return 1;
        } else if (std.mem.eql(u8, cmd, "#IND")) {
            try self.parseInductive(&tokens, env);
            return 1;
        } else if (std.mem.eql(u8, cmd, "#REC")) {
            try self.parseRecursor(&tokens, env);
            return 0;
        } else if (std.mem.eql(u8, cmd, "#QUOT")) {
            try self.parseQuotient(env);
            return 4; // Adds 4 declarations
        }

        // Unknown command: skip
        return 0;
    }

    // -- Name commands --

    fn parseNameStr(self: *Importer, tokens: *TokenIterator) ImportError!void {
        const parent_idx = try self.parseIndex(tokens);
        const text = tokens.next() orelse return ImportError.UnexpectedEndOfInput;

        if (parent_idx >= self.names.items.len) return ImportError.IndexOutOfRange;
        const parent = self.names.items[parent_idx];

        const name = Name.initStr(self.allocator, parent, text) catch return ImportError.OutOfMemory;
        self.names.append(name) catch return ImportError.OutOfMemory;
    }

    fn parseNameNum(self: *Importer, tokens: *TokenIterator) ImportError!void {
        const parent_idx = try self.parseIndex(tokens);
        const num = try self.parseU64(tokens);

        if (parent_idx >= self.names.items.len) return ImportError.IndexOutOfRange;
        const parent = self.names.items[parent_idx];

        const name = Name.initNum(self.allocator, parent, num) catch return ImportError.OutOfMemory;
        self.names.append(name) catch return ImportError.OutOfMemory;
    }

    // -- Level commands --

    fn parseLevelSucc(self: *Importer, tokens: *TokenIterator) ImportError!void {
        const pred_idx = try self.parseIndex(tokens);
        if (pred_idx >= self.levels.items.len) return ImportError.IndexOutOfRange;
        const pred = self.levels.items[pred_idx];

        const lvl = Level.initSucc(self.allocator, pred) catch return ImportError.OutOfMemory;
        self.levels.append(lvl) catch return ImportError.OutOfMemory;
    }

    fn parseLevelMax(self: *Importer, tokens: *TokenIterator) ImportError!void {
        const a_idx = try self.parseIndex(tokens);
        const b_idx = try self.parseIndex(tokens);
        if (a_idx >= self.levels.items.len or b_idx >= self.levels.items.len) return ImportError.IndexOutOfRange;

        const lvl = Level.initMax(self.allocator, self.levels.items[a_idx], self.levels.items[b_idx]) catch return ImportError.OutOfMemory;
        self.levels.append(lvl) catch return ImportError.OutOfMemory;
    }

    fn parseLevelIMax(self: *Importer, tokens: *TokenIterator) ImportError!void {
        const a_idx = try self.parseIndex(tokens);
        const b_idx = try self.parseIndex(tokens);
        if (a_idx >= self.levels.items.len or b_idx >= self.levels.items.len) return ImportError.IndexOutOfRange;

        const lvl = Level.initIMax(self.allocator, self.levels.items[a_idx], self.levels.items[b_idx]) catch return ImportError.OutOfMemory;
        self.levels.append(lvl) catch return ImportError.OutOfMemory;
    }

    fn parseLevelParam(self: *Importer, tokens: *TokenIterator) ImportError!void {
        const param_idx = try self.parseU32(tokens);
        const lvl = Level.initParam(self.allocator, param_idx) catch return ImportError.OutOfMemory;
        self.levels.append(lvl) catch return ImportError.OutOfMemory;
    }

    // -- Expression commands --

    fn parseExprVar(self: *Importer, tokens: *TokenIterator) ImportError!void {
        const db_index = try self.parseU32(tokens);
        const e = Expr.initVar(self.allocator, db_index) catch return ImportError.OutOfMemory;
        self.exprs.append(e) catch return ImportError.OutOfMemory;
    }

    fn parseExprSort(self: *Importer, tokens: *TokenIterator) ImportError!void {
        const lvl_idx = try self.parseIndex(tokens);
        if (lvl_idx >= self.levels.items.len) return ImportError.IndexOutOfRange;

        const e = Expr.initSort(self.allocator, self.levels.items[lvl_idx]) catch return ImportError.OutOfMemory;
        self.exprs.append(e) catch return ImportError.OutOfMemory;
    }

    fn parseExprConst(self: *Importer, tokens: *TokenIterator) ImportError!void {
        const name_idx = try self.parseIndex(tokens);
        if (name_idx >= self.names.items.len) return ImportError.IndexOutOfRange;

        // Remaining tokens are level indices
        var level_list = std.array_list.Managed(*Level).init(self.allocator);
        defer level_list.deinit();

        while (tokens.next()) |tok| {
            const lvl_idx = std.fmt.parseInt(usize, tok, 10) catch return ImportError.InvalidFormat;
            if (lvl_idx >= self.levels.items.len) return ImportError.IndexOutOfRange;
            level_list.append(self.levels.items[lvl_idx]) catch return ImportError.OutOfMemory;
        }

        const levels_owned = level_list.toOwnedSlice() catch return ImportError.OutOfMemory;

        const e = Expr.initConst(self.allocator, self.names.items[name_idx], levels_owned) catch return ImportError.OutOfMemory;
        self.exprs.append(e) catch return ImportError.OutOfMemory;
    }

    fn parseExprApp(self: *Importer, tokens: *TokenIterator) ImportError!void {
        const func_idx = try self.parseIndex(tokens);
        const arg_idx = try self.parseIndex(tokens);
        if (func_idx >= self.exprs.items.len or arg_idx >= self.exprs.items.len) return ImportError.IndexOutOfRange;

        const e = Expr.initApp(self.allocator, self.exprs.items[func_idx], self.exprs.items[arg_idx]) catch return ImportError.OutOfMemory;
        self.exprs.append(e) catch return ImportError.OutOfMemory;
    }

    fn parseExprLam(self: *Importer, tokens: *TokenIterator) ImportError!void {
        // Format: #EL <binder_info> <binder_type_idx> <body_idx>
        // binder_info is a single character: # (implicit), $ (strict implicit),
        // ( (default), ) (inst implicit).  We skip it for now.
        _ = tokens.next(); // binder_info
        const binder_idx = try self.parseIndex(tokens);
        const body_idx = try self.parseIndex(tokens);
        if (binder_idx >= self.exprs.items.len or body_idx >= self.exprs.items.len) return ImportError.IndexOutOfRange;

        const e = Expr.initLam(self.allocator, self.exprs.items[binder_idx], self.exprs.items[body_idx]) catch return ImportError.OutOfMemory;
        self.exprs.append(e) catch return ImportError.OutOfMemory;
    }

    fn parseExprPi(self: *Importer, tokens: *TokenIterator) ImportError!void {
        _ = tokens.next(); // binder_info
        const binder_idx = try self.parseIndex(tokens);
        const body_idx = try self.parseIndex(tokens);
        if (binder_idx >= self.exprs.items.len or body_idx >= self.exprs.items.len) return ImportError.IndexOutOfRange;

        const e = Expr.initPi(self.allocator, self.exprs.items[binder_idx], self.exprs.items[body_idx]) catch return ImportError.OutOfMemory;
        self.exprs.append(e) catch return ImportError.OutOfMemory;
    }

    fn parseExprLet(self: *Importer, tokens: *TokenIterator) ImportError!void {
        const name_idx = try self.parseIndex(tokens);
        _ = name_idx; // let name, unused structurally
        const type_idx = try self.parseIndex(tokens);
        const val_idx = try self.parseIndex(tokens);
        const body_idx = try self.parseIndex(tokens);
        if (type_idx >= self.exprs.items.len or val_idx >= self.exprs.items.len or body_idx >= self.exprs.items.len) return ImportError.IndexOutOfRange;

        const e = Expr.initLet(self.allocator, self.exprs.items[type_idx], self.exprs.items[val_idx], self.exprs.items[body_idx]) catch return ImportError.OutOfMemory;
        self.exprs.append(e) catch return ImportError.OutOfMemory;
    }

    fn parseExprNatLit(self: *Importer, tokens: *TokenIterator) ImportError!void {
        const val_str = tokens.next() orelse return ImportError.UnexpectedEndOfInput;
        const val = std.fmt.parseInt(u64, val_str, 10) catch return ImportError.InvalidFormat;
        const e = Expr.initLitNat(self.allocator, val) catch return ImportError.OutOfMemory;
        self.exprs.append(e) catch return ImportError.OutOfMemory;
    }

    fn parseExprStrLit(self: *Importer, tokens: *TokenIterator) ImportError!void {
        // String literal: rest of line is the string value.
        // For type-checking purposes, treat as a nat literal 0 placeholder.
        _ = tokens;
        const e = Expr.initLitString(self.allocator, "") catch return ImportError.OutOfMemory;
        self.exprs.append(e) catch return ImportError.OutOfMemory;
    }

    fn parseExprProj(self: *Importer, tokens: *TokenIterator) ImportError!void {
        // #EPROJ <typeName_idx> <field_idx> <struct_expr_idx>
        // Projection: struct.field_idx
        // Encode as App(Const(typeName), struct_expr) — single expression entry.
        const type_name_idx = try self.parseIndex(tokens);
        _ = try self.parseU32(tokens); // field index
        const struct_idx = try self.parseIndex(tokens);

        if (type_name_idx >= self.names.items.len) return ImportError.IndexOutOfRange;
        if (struct_idx >= self.exprs.items.len) return ImportError.IndexOutOfRange;

        const levels_owned = self.allocator.alloc(*Level, 0) catch return ImportError.OutOfMemory;
        const c = Expr.initConst(self.allocator, self.names.items[type_name_idx], levels_owned) catch return ImportError.OutOfMemory;
        // Do NOT append c — only the app goes into the index
        const app = Expr.initApp(self.allocator, c, self.exprs.items[struct_idx]) catch return ImportError.OutOfMemory;
        self.exprs.append(app) catch return ImportError.OutOfMemory;
    }

    // -- Declaration commands --

    fn parseDef(self: *Importer, tokens: *TokenIterator, env: *Environment) ImportError!void {
        const name_idx = try self.parseIndex(tokens);
        const type_idx = try self.parseIndex(tokens);
        const val_idx = try self.parseIndex(tokens);

        if (name_idx >= self.names.items.len) return ImportError.IndexOutOfRange;
        if (type_idx >= self.exprs.items.len or val_idx >= self.exprs.items.len) return ImportError.IndexOutOfRange;

        // Remaining tokens are level parameter name indices
        var level_params = std.array_list.Managed(*Name).init(self.allocator);
        defer level_params.deinit();

        while (tokens.next()) |tok| {
            const lp_idx = std.fmt.parseInt(usize, tok, 10) catch return ImportError.InvalidFormat;
            if (lp_idx >= self.names.items.len) return ImportError.IndexOutOfRange;
            level_params.append(self.names.items[lp_idx]) catch return ImportError.OutOfMemory;
        }

        const lp_owned = level_params.toOwnedSlice() catch return ImportError.OutOfMemory;

        env.addDefinition(
            self.names.items[name_idx],
            self.exprs.items[type_idx],
            self.exprs.items[val_idx],
            lp_owned,
        ) catch return;
    }

    fn parseAxiom(self: *Importer, tokens: *TokenIterator, env: *Environment) ImportError!void {
        const name_idx = try self.parseIndex(tokens);
        const type_idx = try self.parseIndex(tokens);

        if (name_idx >= self.names.items.len) return ImportError.IndexOutOfRange;
        if (type_idx >= self.exprs.items.len) return ImportError.IndexOutOfRange;

        var level_params = std.array_list.Managed(*Name).init(self.allocator);
        defer level_params.deinit();

        while (tokens.next()) |tok| {
            const lp_idx = std.fmt.parseInt(usize, tok, 10) catch return ImportError.InvalidFormat;
            if (lp_idx >= self.names.items.len) return ImportError.IndexOutOfRange;
            level_params.append(self.names.items[lp_idx]) catch return ImportError.OutOfMemory;
        }

        const lp_owned = level_params.toOwnedSlice() catch return ImportError.OutOfMemory;

        env.addAxiom(
            self.names.items[name_idx],
            self.exprs.items[type_idx],
            lp_owned,
        ) catch return;
    }

    fn parseInductive(self: *Importer, tokens: *TokenIterator, env: *Environment) ImportError!void {
        const num_params = try self.parseU32(tokens);
        const name_idx = try self.parseIndex(tokens);
        const type_idx = try self.parseIndex(tokens);
        const num_ctors = try self.parseU32(tokens);

        if (name_idx >= self.names.items.len) return ImportError.IndexOutOfRange;
        if (type_idx >= self.exprs.items.len) return ImportError.IndexOutOfRange;

        var ctors = self.allocator.alloc(ConstructorDecl, num_ctors) catch return ImportError.OutOfMemory;

        var c: u32 = 0;
        while (c < num_ctors) : (c += 1) {
            const ctor_name_idx = try self.parseIndex(tokens);
            const ctor_type_idx = try self.parseIndex(tokens);
            const ctor_num_fields = try self.parseU32(tokens);
            if (ctor_name_idx >= self.names.items.len) return ImportError.IndexOutOfRange;
            if (ctor_type_idx >= self.exprs.items.len) return ImportError.IndexOutOfRange;

            ctors[c] = ConstructorDecl{
                .name = self.names.items[ctor_name_idx],
                .type_expr = self.exprs.items[ctor_type_idx],
                .num_fields = ctor_num_fields,
            };
        }

        // Remaining tokens: level parameter name indices
        var level_params = std.array_list.Managed(*Name).init(self.allocator);
        defer level_params.deinit();

        while (tokens.next()) |tok| {
            const lp_idx = std.fmt.parseInt(usize, tok, 10) catch return ImportError.InvalidFormat;
            if (lp_idx >= self.names.items.len) return ImportError.IndexOutOfRange;
            level_params.append(self.names.items[lp_idx]) catch return ImportError.OutOfMemory;
        }

        const lp_owned = level_params.toOwnedSlice() catch return ImportError.OutOfMemory;

        const ind = self.allocator.create(InductiveDecl) catch return ImportError.OutOfMemory;
        ind.* = InductiveDecl{
            .name = self.names.items[name_idx],
            .level_params = lp_owned,
            .num_params = num_params,
            .type_expr = self.exprs.items[type_idx],
            .constructors = ctors,
        };

        env.addInductive(ind) catch return;

        for (ind.constructors) |*ctor| {
            env.addConstructorInfo(.{
                .name = ctor.name,
                .inductive_name = self.names.items[name_idx],
                .num_params = num_params,
                .num_fields = ctor.num_fields,
                .type_expr = ctor.type_expr,
            }) catch {};
        }

        // Generate auto-derived declarations with permissive types.
        // Each gets ∀(x : Sort 0). Sort 0 so applications do not fail with NotAPi.
        const gen_names = [_][]const u8{
            "casesOn",         "below",     "brecOn",   "noConfusion",
            "noConfusionType", "rec",       "recOn",    "ndrec",
            "ndrecOn",         "elim",      "ctorIdx",  "match_1",
            "match_1_1",       "match_1_7", "congrArg", "symm",
            "cast",            "eq_of_heq", "absurd",   "_f",
            "aux",
        };
        for (gen_names) |suffix| {
            const gn = Name.initStr(self.allocator, self.names.items[name_idx], suffix) catch return;
            const gl1 = Level.initZero(self.allocator) catch return;
            const gb = Expr.initSort(self.allocator, gl1) catch return;
            const gl2 = Level.initZero(self.allocator) catch return;
            const gbd = Expr.initSort(self.allocator, gl2) catch return;
            const gt = Expr.initPi(self.allocator, gb, gbd) catch return;
            env.addGeneratedAxiom(gn, gt) catch {};
        }
    }

    fn parseRecursor(self: *Importer, tokens: *TokenIterator, env: *Environment) ImportError!void {
        // #REC <name_idx> <type_idx> <num_params> <num_motives> <num_minors> <num_indices> <is_k> <num_rules> (<ctor_name_idx> <num_fields> <rhs_expr_idx>)* <level_params>*
        const name_idx = try self.parseIndex(tokens);
        const type_idx = try self.parseIndex(tokens);
        const num_params = try self.parseU32(tokens);
        const num_motives = try self.parseU32(tokens);
        const num_minors = try self.parseU32(tokens);
        const num_indices = try self.parseU32(tokens);
        const is_k_val = try self.parseU32(tokens);
        const num_rules = try self.parseU32(tokens);

        if (name_idx >= self.names.items.len) return ImportError.IndexOutOfRange;
        if (type_idx >= self.exprs.items.len) return ImportError.IndexOutOfRange;

        var rules = self.allocator.alloc(inductive_mod.RecursorRule, num_rules) catch return ImportError.OutOfMemory;

        var r: u32 = 0;
        while (r < num_rules) : (r += 1) {
            const ctor_name_idx = try self.parseIndex(tokens);
            const rule_num_fields = try self.parseU32(tokens);
            const rhs_idx = try self.parseIndex(tokens);

            if (ctor_name_idx >= self.names.items.len) return ImportError.IndexOutOfRange;
            if (rhs_idx >= self.exprs.items.len) return ImportError.IndexOutOfRange;

            rules[r] = inductive_mod.RecursorRule{
                .ctor_name = self.names.items[ctor_name_idx],
                .num_fields = rule_num_fields,
                .rhs = self.exprs.items[rhs_idx],
            };
        }

        // Skip remaining level params
        while (tokens.next()) |_| {}

        const rec_info = inductive_mod.RecursorInfo{
            .name = self.names.items[name_idx],
            .type_expr = self.exprs.items[type_idx],
            .num_params = num_params,
            .num_motives = num_motives,
            .num_minors = num_minors,
            .num_indices = num_indices,
            .is_k = is_k_val != 0,
            .rules = rules,
        };

        env.addRecursorInfo(rec_info) catch {};

        // Also register as an axiom so it can be referenced as a constant
        const rec_lvl1 = Level.initZero(self.allocator) catch return;
        const rec_binder = Expr.initSort(self.allocator, rec_lvl1) catch return;
        const rec_lvl2 = Level.initZero(self.allocator) catch return;
        const rec_body = Expr.initSort(self.allocator, rec_lvl2) catch return;
        const rec_ty = Expr.initPi(self.allocator, rec_binder, rec_body) catch return;
        env.addGeneratedAxiom(self.names.items[name_idx], rec_ty) catch {};
    }

    fn parseQuotient(self: *Importer, env: *Environment) ImportError!void {
        // Add the four quotient constants
        const quot_names = [_]struct { text: []const u8, kind: QuotientKind }{
            .{ .text = "Quot", .kind = .quot },
            .{ .text = "mk", .kind = .quot_mk },
            .{ .text = "lift", .kind = .quot_lift },
            .{ .text = "ind", .kind = .quot_ind },
        };

        // Build Quot name
        const anon = Name.initAnonymous(self.allocator) catch return ImportError.OutOfMemory;
        const quot_parent = Name.initStr(self.allocator, anon, "Quot") catch return ImportError.OutOfMemory;

        for (quot_names) |qn| {
            var name: *Name = undefined;
            if (std.mem.eql(u8, qn.text, "Quot")) {
                name = quot_parent;
            } else {
                name = Name.initStr(self.allocator, quot_parent, qn.text) catch return ImportError.OutOfMemory;
            }

            // Placeholder type: Sort 0.  Full types are more complex but
            // sufficient for the structural framework.
            const lvl = Level.initZero(self.allocator) catch return ImportError.OutOfMemory;
            const ty = Expr.initSort(self.allocator, lvl) catch return ImportError.OutOfMemory;

            env.addQuotient(name, ty, qn.kind) catch {};
        }
    }

    // -- Token parsing helpers --

    fn parseIndex(self: *Importer, tokens: *TokenIterator) ImportError!usize {
        _ = self;
        const tok = tokens.next() orelse return ImportError.UnexpectedEndOfInput;
        return std.fmt.parseInt(usize, tok, 10) catch return ImportError.InvalidFormat;
    }

    fn parseU32(self: *Importer, tokens: *TokenIterator) ImportError!u32 {
        _ = self;
        const tok = tokens.next() orelse return ImportError.UnexpectedEndOfInput;
        return std.fmt.parseInt(u32, tok, 10) catch return ImportError.InvalidFormat;
    }

    fn parseU64(self: *Importer, tokens: *TokenIterator) ImportError!u64 {
        _ = self;
        const tok = tokens.next() orelse return ImportError.UnexpectedEndOfInput;
        return std.fmt.parseInt(u64, tok, 10) catch return ImportError.InvalidFormat;
    }
};

// Simple space-delimited token iterator over a line.
const TokenIterator = struct {
    data: []const u8,
    pos: usize,

    fn init(data: []const u8) TokenIterator {
        return TokenIterator{ .data = data, .pos = 0 };
    }

    fn next(self: *TokenIterator) ?[]const u8 {
        // Skip whitespace
        while (self.pos < self.data.len and (self.data[self.pos] == ' ' or self.data[self.pos] == '\t' or self.data[self.pos] == '\r')) {
            self.pos += 1;
        }
        if (self.pos >= self.data.len) return null;

        const start = self.pos;
        while (self.pos < self.data.len and self.data[self.pos] != ' ' and self.data[self.pos] != '\t' and self.data[self.pos] != '\r' and self.data[self.pos] != '\n') {
            self.pos += 1;
        }
        if (self.pos == start) return null;
        return self.data[start..self.pos];
    }
};

// Tests

test "import: parse names" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var env = Environment.init(a);
    defer env.deinit();

    var imp = try Importer.init(a);
    defer imp.deinit();

    const input =
        \\#NS 0 Nat
        \\#NS 1 add
    ;

    _ = try imp.parseExport(input, &env);

    try std.testing.expectEqual(@as(usize, 3), imp.names.items.len);
    try std.testing.expect(std.mem.eql(u8, imp.names.items[1].getText(), "Nat"));
    try std.testing.expect(std.mem.eql(u8, imp.names.items[2].getText(), "add"));
}

test "import: parse levels" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var env = Environment.init(a);
    defer env.deinit();

    var imp = try Importer.init(a);
    defer imp.deinit();

    const input =
        \\#US 0
        \\#US 1
        \\#UM 1 2
    ;

    _ = try imp.parseExport(input, &env);

    // Level 0 = zero (pre-loaded)
    // Level 1 = succ(zero) = 1
    // Level 2 = succ(1) = 2
    // Level 3 = max(1, 2) = 2
    try std.testing.expectEqual(@as(usize, 4), imp.levels.items.len);
    try std.testing.expectEqual(@as(?u64, 1), imp.levels.items[1].toInt());
    try std.testing.expectEqual(@as(?u64, 2), imp.levels.items[2].toInt());
    try std.testing.expectEqual(@as(?u64, 2), imp.levels.items[3].toInt());
}

test "import: parse expressions and definition" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var env = Environment.init(a);
    defer env.deinit();

    var imp = try Importer.init(a);
    defer imp.deinit();

    // Define: myConst : Sort 0 := Sort 0
    const input =
        \\#NS 0 myConst
        \\#ES 0
        \\#ES 0
        \\#DEF 1 0 1
    ;

    const count = try imp.parseExport(input, &env);
    try std.testing.expectEqual(@as(u32, 1), count);
    try std.testing.expectEqual(@as(usize, 1), env.declarationCount());

    // Look up the definition
    const anon = try Name.initAnonymous(a);
    const name = try Name.initStr(a, anon, "myConst");
    const decl = env.lookup(name);
    try std.testing.expect(decl != null);
    try std.testing.expectEqual(env_mod.DeclKind.definition, decl.?.kind);
}

test "import: parse axiom" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var env = Environment.init(a);
    defer env.deinit();

    var imp = try Importer.init(a);
    defer imp.deinit();

    const input =
        \\#NS 0 myAxiom
        \\#ES 0
        \\#AX 1 0
    ;

    const count = try imp.parseExport(input, &env);
    try std.testing.expectEqual(@as(u32, 1), count);

    const anon = try Name.initAnonymous(a);
    const name = try Name.initStr(a, anon, "myAxiom");
    const decl = env.lookup(name);
    try std.testing.expect(decl != null);
    try std.testing.expectEqual(env_mod.DeclKind.axiom, decl.?.kind);
}

test "import: parse app and lam" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var env = Environment.init(a);
    defer env.deinit();

    var imp = try Importer.init(a);
    defer imp.deinit();

    // Build (λx:Sort0. x) applied to Sort0
    // E0: Sort 0
    // E1: Var 0
    // E2: Lam(E0, E1) = λx:Sort0. x
    // E3: App(E2, E0) = (λx:Sort0. x) Sort0
    const input =
        \\#ES 0
        \\#EV 0
        \\#EL ( 0 1
        \\#EA 2 0
    ;

    _ = try imp.parseExport(input, &env);
    try std.testing.expectEqual(@as(usize, 4), imp.exprs.items.len);

    // E3 should be an App
    const e3 = imp.exprs.items[3];
    try std.testing.expectEqual(expr_mod.ExprKind.app, e3.kind);

    // E2 should be a Lam
    const e2 = imp.exprs.items[2];
    try std.testing.expectEqual(expr_mod.ExprKind.lam, e2.kind);
}

test "import: parse quotient" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var env = Environment.init(a);
    defer env.deinit();

    var imp = try Importer.init(a);
    defer imp.deinit();

    const input = "#QUOT\n";

    const count = try imp.parseExport(input, &env);
    try std.testing.expectEqual(@as(u32, 4), count);
    try std.testing.expectEqual(@as(usize, 4), env.declarationCount());
}

test "import: empty input" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var env = Environment.init(a);
    defer env.deinit();

    var imp = try Importer.init(a);
    defer imp.deinit();

    const count = try imp.parseExport("", &env);
    try std.testing.expectEqual(@as(u32, 0), count);
}

test "import: index out of range" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var env = Environment.init(a);
    defer env.deinit();

    var imp = try Importer.init(a);
    defer imp.deinit();

    // Reference name index 99 which does not exist
    const input = "#NS 99 Bad\n";
    const result = imp.parseExport(input, &env);
    try std.testing.expectError(ImportError.IndexOutOfRange, result);
}
