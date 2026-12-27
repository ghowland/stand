## stand — Complete API Specification

### File: `src/fraction/bigint.zig`

```
Sign = enum { positive, negative }

BigIntError = error { DivisionByZero, Overflow, OutOfMemory }

BigInt = struct {
    sign: Sign
    limbs: []u64                    -- least-significant first
    allocator: Allocator

    init(allocator, value: i64) !BigInt
    initFromU64(allocator, value: u64) !BigInt
    initFromSlice(allocator, sign: Sign, source: []const u64) !BigInt
    initZero(allocator) !BigInt
    initOne(allocator) !BigInt
    deinit(*BigInt) void
    clone(BigInt, allocator) !BigInt

    add(a: BigInt, b: BigInt, allocator) !BigInt
    sub(a: BigInt, b: BigInt, allocator) !BigInt
    mul(a: BigInt, b: BigInt, allocator) !BigInt
    divmod(a: BigInt, b: BigInt, allocator) !DivModResult
    negate(BigInt, allocator) !BigInt
    absValue(BigInt, allocator) !BigInt

    compare(a: BigInt, b: BigInt) std.math.Order
    eql(a: BigInt, b: BigInt) bool
    isZero(BigInt) bool
    isPositive(BigInt) bool
    isNegative(BigInt) bool
    limbCount(BigInt) usize

    shl(BigInt, shift: u32, allocator) !BigInt
    shr(BigInt, shift: u32, allocator) !BigInt

    gcd(a: BigInt, b: BigInt, allocator) !BigInt

    toI64(BigInt) !i64
    toU64(BigInt) !u64

    compareMagnitude(a: BigInt, b: BigInt) std.math.Order
    effectiveLen(limbs: []const u64) usize

    -- internal
    addMagnitudes(a: []const u64, b: []const u64, allocator) !BigInt
    subMagnitudes(a: []const u64, b: []const u64, allocator) !BigInt
    divmodSingleLimb(a: BigInt, divisor: u64, sign: Sign, allocator) !DivModResult
    divmodMultiLimb(a: BigInt, b: BigInt, allocator) !DivModResult
    trimZeroLimbs(*BigInt) void

    DivModResult = struct { quotient: BigInt, remainder: BigInt }
}
```

### File: `src/fraction/fraction.zig`

```
FractionError = error { DivisionByZero, Overflow, OutOfMemory, NotAnInteger }

Fraction = struct {
    num: BigInt
    den: BigInt                     -- always positive after construction
    allocator: Allocator

    init(allocator, num: i64, den: i64) !Fraction
    initFromBigInt(allocator, num: BigInt, den: BigInt) !Fraction
    initZero(allocator) !Fraction
    initOne(allocator) !Fraction
    deinit(*Fraction) void
    clone(Fraction, allocator) !Fraction

    add(a: Fraction, b: Fraction, allocator) !Fraction
    sub(a: Fraction, b: Fraction, allocator) !Fraction
    mul(a: Fraction, b: Fraction, allocator) !Fraction
    div(a: Fraction, b: Fraction, allocator) !Fraction
    negateFn(Fraction, allocator) !Fraction
    absValue(Fraction, allocator) !Fraction

    compare(a: Fraction, b: Fraction, allocator) !std.math.Order
    eql(a: Fraction, b: Fraction, allocator) !bool
    isZero(Fraction) bool

    toFloat(Fraction) f64           -- lossy boundary
    toI64(Fraction) !i64

    -- internal
    reduce(*Fraction) !void
    enforcePositiveDen(*Fraction) !void
    toFloatMultiLimb(Fraction) f64
}
```

### File: `src/vdr/remainder.zig`

```
VDR_STORAGE_SIZE: usize = 256
VDR_STORAGE_ALIGN: usize = 8
VDRStorage = struct { data: [256]u8 align(8) }

RemainderError = error { OutOfMemory, DivisionByZero, Overflow }

Remainder = struct {
    base: BigInt
    children: []VDRStorage
    allocator: Allocator

    initZero(allocator) !Remainder
    initAtomic(allocator, value: i64) !Remainder
    initAtomicBigInt(allocator, value: BigInt) !Remainder
    initComposite(allocator, base_val: i64, children: []const VDRStorage) !Remainder
    initCompositeBigInt(allocator, base: BigInt, children: []const VDRStorage) !Remainder
    deinitShallow(*Remainder) void

    isZero(Remainder) bool
    isAtomic(Remainder) bool
    childCount(Remainder) usize

    negateBase(Remainder, allocator) !Remainder
    structuralEql(a: Remainder, b: Remainder) bool
    cloneShallow(Remainder, allocator) !Remainder
    combineAtomic(a: Remainder, b: Remainder, sign: i8, allocator) !Remainder
    liftBase(Remainder, k: BigInt, allocator) !Remainder
}
```

### File: `src/vdr/core.zig`

```
VDRError = error { DivisionByZero, OutOfMemory, Overflow, ZeroDenominator }

VDR = struct {
    v: BigInt
    d: BigInt
    r: Remainder
    allocator: Allocator

    init(allocator, v: i64, d: i64) !VDR
    initWithRemainder(allocator, v: i64, d: i64, r: i64) !VDR
    initFromBigInt(allocator, v: BigInt, d: BigInt, r: Remainder) !VDR
    initFromFraction(allocator, f: Fraction) !VDR
    initZero(allocator) !VDR
    initOne(allocator) !VDR
    deinit(*VDR) void
    clone(VDR, allocator) !VDR

    isClosed(VDR) bool
    isActive(VDR) bool
    isValueZero(VDR) bool
    structuralEql(a: VDR, b: VDR) bool

    -- Conversion.  Model: value = (V + R_base) / D + sum(child_value_i / D)
    toFraction(VDR, allocator) !Fraction
    toFloat(VDR, allocator) !f64

    -- storage bridge
    vdrToStorage(*VDR, *VDRStorage) void
    storageToVDR(*VDRStorage) *VDR
    storageToVDRConst(*const VDRStorage) *const VDR
    moveToStorage(VDR) VDRStorage
    readFromStorage(*const VDRStorage) VDR

    -- internal
    deinitChildren(*Remainder) void
    cloneRemainder(Remainder, allocator) !Remainder
    structuralEqlRemainder(a: Remainder, b: Remainder) bool
    flattenRemainder(r: Remainder, parent_d: BigInt, allocator) !BigInt  -- legacy, used by arith.zig
}
```

### File: `src/vdr/arith.zig`

```
add(a: VDR, b: VDR, allocator) !VDR
sub(a: VDR, b: VDR, allocator) !VDR
mul(a: VDR, b: VDR, allocator) !VDR
div(a: VDR, b: VDR, allocator) !VDR
negateFn(VDR, allocator) !VDR
absValue(VDR, allocator) !VDR
compare(a: VDR, b: VDR, allocator) !std.math.Order
eql(a: VDR, b: VDR, allocator) !bool

-- internal
combineRemainderAdd(r_a: Remainder, r_b: Remainder, d_a: BigInt, d_b: BigInt, allocator) !Remainder
liftVDR(VDR, k: BigInt, allocator) !VDR
liftRemainder(Remainder, k: BigInt, allocator) !Remainder
negateRemainder(Remainder, allocator) !Remainder
flattenRemainderValue(Remainder, parent_d: BigInt, allocator) !BigInt
deinitRemainderDeep(*Remainder) void
```

### File: `src/vdr/normalize.zig`

```
NormalizeError = error { OutOfMemory, DivisionByZero, Overflow, ZeroDenominator }

normalize(*VDR) !void

-- internal (each rule is a separate function)
applyN1(*VDR) !void                -- sign convention: D positive
applyN2(*VDR) !void                -- GCD reduction of V/D (skipped when R is nonzero)
applyN3(*VDR) !void                -- normalize children bottom-up
applyN4(*VDR) !void                -- atomic consolidation: V += Q*D, R_base = S where divmod(R_base, D) = (Q, S)
applyN5(*VDR) !void                -- canonical ordering of children
applyN6(*VDR) !void                -- same-denominator merge
applyN7(*VDR) !void                -- closed-form collapse
-- after N7: if VDR is now closed, applyN2 runs again to reduce V/D

compareChildren(*const VDRStorage, *const VDRStorage) std.math.Order
isRemainderValueZero(Remainder, parent_d: BigInt, allocator) !bool
flattenRemainderInt(Remainder, parent_d: BigInt, allocator) !BigInt
deinitRemainderDeep(*Remainder) void
compareMagnitudeViaAbs(a: BigInt, b: BigInt, allocator) !std.math.Order
```

### File: `src/vdr/basis.zig`

```
BasisError = error { OutOfMemory, DivisionByZero, Overflow, ZeroDenominator }

DEFAULT_BITS: u32 = 335
default_bits: u32                   -- module-level var

setDefault(bits: u32) void
getDefault() u32
basisDenominator(allocator, bits: u32) !BigInt

toQBasis(allocator, vdr: VDR, bits: u32) !VDR
qbMul(allocator, a: VDR, b: VDR, bits: u32) !VDR
qbDiv(allocator, a: VDR, b: VDR, bits: u32) !VDR
```

### File: `src/vdr/constants.zig`

```
ConstantError = error { OutOfMemory, DivisionByZero, Overflow, ZeroDenominator }

PI(allocator) !VDR                  -- pi at Q335 (~15 digit precision from f64)
E(allocator) !VDR                   -- e at Q335
LN2(allocator) !VDR                 -- ln(2) at Q335
SQRT2(allocator) !VDR               -- sqrt(2) at Q335
ZETA3(allocator) !VDR               -- Apéry's constant at Q335

-- internal
computeConstantFromFloat(allocator, value: f64) !VDR
```

### File: `src/vdr/export.zig`

```
ExportError = error { OutOfMemory, DivisionByZero, Overflow, ZeroDenominator }

toFraction(vdr: VDR, allocator) !Fraction
toFloat(vdr: VDR, allocator) !f64
```

### File: `src/vdr/newton.zig`

```
FnRemainderError = error { OutOfMemory, DivisionByZero, Overflow, ZeroDenominator, MaxDepthExceeded }

NewtonStepFn = *const fn (x: VDR, allocator) FnRemainderError!VDR
SeriesTermFn = *const fn (n: u32, allocator) FnRemainderError!VDR

FnRemainderKind = enum { newton, series }

FnRemainder = struct {
    kind: FnRemainderKind
    newton_step: ?NewtonStepFn
    series_term: ?SeriesTermFn
    initial_value: ?VDR

    deinit(*FnRemainder) void
}

makeNewtonFn(step: NewtonStepFn) FnRemainder
makeNewtonFnWithInit(step: NewtonStepFn, initial: VDR) FnRemainder
makeSeriesFn(term: SeriesTermFn) FnRemainder
expandNewton(fr: FnRemainder, depth: u32, allocator) !VDR
expandSeries(fr: FnRemainder, depth: u32, allocator) !VDR
resolve(fr: FnRemainder, depth: u32, allocator) !VDR
```

### File: `src/vdr/series.zig`

```
SeriesError = error { OutOfMemory, DivisionByZero, Overflow, ZeroDenominator, NotAnInteger }

expSeries(x: VDR, depth: u32, allocator) !VDR
sinSeries(x: VDR, depth: u32, allocator) !VDR
cosSeries(x: VDR, depth: u32, allocator) !VDR
arctanSeries(x: VDR, depth: u32, allocator) !VDR
arctanhSeries(x: VDR, depth: u32, allocator) !VDR
lnSeries(x: VDR, depth: u32, allocator) !VDR
piMachin(terms: u32, allocator) !VDR
```

### File: `src/kernel/name.zig`

```
TEXT_LEN_MAX: usize = 1500

NameKind = enum(i32) { anonymous = 0, str = 1, num = 2 }

Name = struct {
    kind: NameKind
    parent: ?*Name
    text: [1500]u8
    text_len: usize
    num_value: u64
    allocator: Allocator

    initAnonymous(allocator) !*Name
    initStr(allocator, parent: *Name, text: []const u8) !*Name
    initNum(allocator, parent: *Name, value: u64) !*Name
    deinit(*Name) void
    deinitDeep(*Name) void

    eql(a: *const Name, b: *const Name) bool
    getText(*const Name) []const u8
    isAnonymous(*const Name) bool
    hashName(*const Name, allocator) !BigInt

    -- internal
    hashNameRecursive(*const Name, *BigInt, allocator) !void
    mixHash(*BigInt, value: BigInt, allocator) !void
}
```

### File: `src/kernel/expr.zig`

```
ExprKind = enum(i32) {
    var_ = 0, sort = 1, const_ = 2, app = 3,
    lam = 4, pi = 5, let_ = 6, lit = 7
}

LiteralKind = enum(i32) { nat = 0, string = 1 }

Literal = struct {
    kind: LiteralKind
    nat_value: u64
    string_value: [1500]u8
    string_len: usize
}

Expr = struct {
    kind: ExprKind
    db_index: u32                   -- var_
    level: ?*Level                  -- sort
    const_name: ?*Name              -- const_
    const_levels: [](*Level)        -- const_
    func: ?*Expr                    -- app
    arg: ?*Expr                     -- app
    binder_type: ?*Expr             -- lam, pi
    body: ?*Expr                    -- lam, pi, let_
    let_type: ?*Expr                -- let_
    let_value: ?*Expr               -- let_
    literal: Literal                -- lit
    allocator: Allocator

    initVar(allocator, index: u32) !*Expr
    initSort(allocator, lvl: *Level) !*Expr
    initConst(allocator, name: *Name, levels: [](*Level)) !*Expr
    initApp(allocator, func: *Expr, arg: *Expr) !*Expr
    initLam(allocator, binder: *Expr, body: *Expr) !*Expr
    initPi(allocator, binder: *Expr, body: *Expr) !*Expr
    initLet(allocator, type_: *Expr, value: *Expr, body: *Expr) !*Expr
    initLitNat(allocator, value: u64) !*Expr
    initLitString(allocator, text: []const u8) !*Expr

    isVar(*const Expr) bool
    isSort(*const Expr) bool
    isPi(*const Expr) bool
    isLam(*const Expr) bool
    isApp(*const Expr) bool
    isLet(*const Expr) bool
    isConst(*const Expr) bool
    isProp(*const Expr) bool
}
```

### File: `src/kernel/level.zig`

```
LevelKind = enum(i32) { zero = 0, succ = 1, max = 2, imax = 3, param = 4 }

Level = struct {
    kind: LevelKind
    pred: ?*Level                   -- succ
    left: ?*Level                   -- max, imax
    right: ?*Level                  -- max, imax
    param_index: u32                -- param
    allocator: Allocator

    initZero(allocator) !*Level
    initSucc(allocator, pred: *Level) !*Level
    initMax(allocator, a: *Level, b: *Level) !*Level
    initIMax(allocator, a: *Level, b: *Level) !*Level
    initParam(allocator, index: u32) !*Level
    initFromInt(allocator, n: u32) !*Level

    isZero(*const Level) bool
    isParam(*const Level) bool
    isDefinitelyZero(*const Level) bool
    eql(a: *const Level, b: *const Level) bool
    toInt(*const Level) ?u64
    substParams(*const Level, params: []const *Level, allocator) !*Level
    cloneLevel(src: *const Level, allocator) !*Level
    leq(a: *const Level, b: *const Level) ?bool
}
```

### File: `src/kernel/subst.zig`

```
SubstError = error { OutOfMemory, InvalidExpression }

RECURSION_LIMIT: usize = 1024

shift(allocator, e: *const Expr, delta: i32, cutoff: u32) !*Expr
substitute(allocator, e: *const Expr, replacement: *const Expr) !*Expr

-- internal
shiftImpl(allocator, e: *const Expr, delta: i32, cutoff: u32, depth: usize) !*Expr
substImpl(allocator, e: *const Expr, replacement: *const Expr, target: u32, depth: usize) !*Expr
shiftExplicitStack(allocator, root: *const Expr, delta: i32, cutoff: u32) !*Expr
substExplicitStack(allocator, root: *const Expr, replacement: *const Expr, target: u32) !*Expr
processShiftItem(allocator, ShiftWork, *ArrayList(WorkItem), *ArrayList(?*Expr)) !void
processSubstItem(allocator, SubstWork, *ArrayList(WorkItem), *ArrayList(?*Expr)) !void
cloneExprShallow(allocator, e: *const Expr) !*Expr

WorkAction = enum { shift_expr, subst_expr }
ShiftWork = struct { expr, delta, cutoff, result_slot }
SubstWork = struct { expr, replacement, target, result_slot }
WorkItem = union(enum) {
    shift_item: ShiftWork
    subst_item: SubstWork
    assemble_app: struct { func_slot, arg_slot, result_slot }
    assemble_lam: struct { binder_slot, body_slot, result_slot }
    assemble_pi: struct { binder_slot, body_slot, result_slot }
    assemble_let: struct { type_slot, value_slot, body_slot, result_slot }
}
```

### File: `src/kernel/reduce.zig`

```
ReduceError = error { OutOfMemory, InvalidExpression, UnknownConstant }

EnvLookup = struct {
    ctx: *anyopaque
    lookupDefValueFn: *const fn (ctx: *anyopaque, name: *const Name, allocator) ReduceError!?*Expr

    lookupDefValue(EnvLookup, name: *const Name, allocator) ReduceError!?*Expr
}

whnf(allocator, e: *const Expr, env: ?EnvLookup) !*Expr
fullNormalize(allocator, e: *const Expr, env: ?EnvLookup) !*Expr

-- internal
cloneExpr(allocator, e: *const Expr) !*Expr
```

### File: `src/kernel/equal.zig`

```
EqualError = error { OutOfMemory, InvalidExpression, UnknownConstant, DefEqFailure }

isDefEq(allocator, a: *const Expr, b: *const Expr, env: ?EnvLookup) !bool
isPropType(e: *const Expr) bool

-- internal
isDefEqWhnf(allocator, a: *const Expr, b: *const Expr, env: ?EnvLookup) !bool
etaEql(allocator, a: *const Expr, b: *const Expr, env: ?EnvLookup) !bool
structuralEql(a: *const Expr, b: *const Expr) bool
```

### File: `src/kernel/env.zig`

```
EnvError = error { OutOfMemory, DuplicateDeclaration, UnknownConstant, InvalidExpression }

DeclKind = enum(i32) {
    definition = 0, axiom = 1, inductive = 2,
    constructor = 3, recursor = 4, quotient = 5
}

Declaration = struct {
    kind: DeclKind
    name: *Name
    type_expr: ?*Expr
    value_expr: ?*Expr
    level_params: []*Name
    inductive_decl: ?*InductiveDecl
    constructor_decl: ?*ConstructorDecl
    recursor_decl: ?*RecursorDecl
    quotient_kind: QuotientKind
}

EnvEntry = struct { decl: Declaration, hash_key: u64 }

Environment = struct {
    entries: ArrayList(EnvEntry)
    allocator: Allocator

    init(allocator) Environment
    deinit(*Environment) void

    addDefinition(*Environment, name: *Name, type_expr: *Expr, value_expr: *Expr, level_params: []*Name) !void
    addAxiom(*Environment, name: *Name, type_expr: *Expr, level_params: []*Name) !void
    addInductive(*Environment, ind: *InductiveDecl) !void
    addQuotient(*Environment, name: *Name, type_expr: *Expr, qkind: QuotientKind) !void

    lookup(*const Environment, name: *const Name) ?*const Declaration
    lookupDefValue(*const Environment, name: *const Name) ?*Expr
    asEnvLookup(*const Environment) EnvLookup
    declarationCount(*const Environment) usize

    -- internal
    lookupByName(*const Environment, name: *const Name) ?*const Declaration
}

-- module-level
envLookupBridge(ctx: *anyopaque, name: *const Name, allocator) !?*Expr
computeHashKey(name: *const Name, allocator) !u64
```

### File: `src/kernel/check.zig`

```
CheckError = error {
    OutOfMemory, InvalidExpression, TypeMismatch, DefEqFailure,
    UnknownConstant, UnknownVariable, InvalidLevel,
    BadInductive, BadRecursor, BadQuotient, SorryFound,
    NotASort, NotAPi
}

Context = struct {
    entries: ArrayList(*Expr)
    allocator: Allocator

    init(allocator) Context
    deinit(*Context) void
    push(*Context, type_expr: *Expr) !void
    pop(*Context) void
    lookup(*const Context, index: u32) ?*Expr
    depth(*const Context) u32
}

TypeChecker = struct {
    env: *const Environment
    allocator: Allocator

    init(allocator, env: *const Environment) TypeChecker

    checkVar(*TypeChecker, ctx: *const Context, index: u32) !*Expr
    checkSort(*TypeChecker, level: *Level) !*Expr
    checkConst(*TypeChecker, name: *const Name, levels: [](*Level)) !*Expr
    checkApp(*TypeChecker, ctx: *Context, func: *const Expr, arg: *const Expr) !*Expr
    checkLam(*TypeChecker, ctx: *Context, binder_type: *const Expr, body: *const Expr) !*Expr
    checkPi(*TypeChecker, ctx: *Context, binder_type: *const Expr, body: *const Expr) !*Expr
    ensureDefEq(*TypeChecker, a: *const Expr, b: *const Expr) !void
    checkLet(*TypeChecker, ctx: *Context, type_expr: *const Expr, value: *const Expr, body: *const Expr) !*Expr

    infer(*TypeChecker, ctx: *Context, e: *const Expr) !*Expr
    check(*TypeChecker, ctx: *Context, e: *const Expr, expected_type: *const Expr) !void
    checkDeclaration(*TypeChecker, decl: *const Declaration) !void

    -- internal
    ensureSort(*TypeChecker, e: *const Expr) !void
    checkInductiveDecl(*TypeChecker, ctx: *Context, ind: *const InductiveDecl) !void
}

-- module-level
cloneExpr(allocator, e: *const Expr) !*Expr
```

### File: `src/kernel/inductive.zig`

```
InductiveError = error { OutOfMemory, InvalidExpression, BadInductive, BadRecursor }

ConstructorDecl = struct {
    name: *Name
    type_expr: ?*Expr
}

RecursorRule = struct {
    constructor_name: *Name
    num_fields: u32
    rhs: ?*Expr
}

RecursorDecl = struct {
    name: *Name
    type_expr: ?*Expr
    num_params: u32
    num_indices: u32
    num_motives: u32
    num_minors: u32
    rules: []RecursorRule
    is_k: bool

    iotaReduce(*const RecursorDecl, args: []const *Expr, allocator) !?*Expr
}

InductiveDecl = struct {
    name: *Name
    level_params: []*Name
    num_params: u32
    type_expr: ?*Expr
    constructors: []ConstructorDecl
    recursor: ?*RecursorDecl
    is_recursive: bool
    is_nested: bool
}

-- module-level
cloneExpr(allocator, e: *const Expr) !*Expr
```

### File: `src/kernel/quotient.zig`

```
QuotientError = error { OutOfMemory, InvalidExpression, BadQuotient }

QuotientKind = enum(i32) { quot = 0, quot_mk = 1, quot_lift = 2, quot_ind = 3 }

isQuotMk(e: *const Expr) ?*const Expr
quotLiftReduce(args: []const *Expr, allocator) !?*Expr

-- internal
isQuotMkName(name: *const Name) bool
isQuotLiftName(name: *const Name) bool
cloneExpr(allocator, e: *const Expr) !*Expr
```

### File: `src/kernel/import.zig`

```
ImportError = error {
    OutOfMemory, InvalidFormat, UnexpectedEndOfInput,
    IndexOutOfRange, DuplicateDeclaration, UnknownConstant,
    InvalidExpression
}

Importer = struct {
    names: ArrayList(*Name)
    levels: ArrayList(*Level)
    exprs: ArrayList(*Expr)
    allocator: Allocator

    init(allocator) !Importer
    deinit(*Importer) void
    parseExport(*Importer, input: []const u8, env: *Environment) !u32

    -- internal
    parseLine(*Importer, line: []const u8, env: *Environment) !u32
    parseNameStr(*Importer, *TokenIterator) !void
    parseNameNum(*Importer, *TokenIterator) !void
    parseLevelSucc(*Importer, *TokenIterator) !void
    parseLevelMax(*Importer, *TokenIterator) !void
    parseLevelIMax(*Importer, *TokenIterator) !void
    parseLevelParam(*Importer, *TokenIterator) !void
    parseExprVar(*Importer, *TokenIterator) !void
    parseExprSort(*Importer, *TokenIterator) !void
    parseExprConst(*Importer, *TokenIterator) !void
    parseExprApp(*Importer, *TokenIterator) !void
    parseExprLam(*Importer, *TokenIterator) !void
    parseExprPi(*Importer, *TokenIterator) !void
    parseExprLet(*Importer, *TokenIterator) !void
    parseDef(*Importer, *TokenIterator, *Environment) !void
    parseAxiom(*Importer, *TokenIterator, *Environment) !void
    parseInductive(*Importer, *TokenIterator, *Environment) !void
    parseQuotient(*Importer, *Environment) !void
    parseIndex(*Importer, *TokenIterator) !usize
    parseU32(*Importer, *TokenIterator) !u32
    parseU64(*Importer, *TokenIterator) !u64
}

TokenIterator = struct {
    data: []const u8
    pos: usize

    init(data: []const u8) TokenIterator
    next(*TokenIterator) ?[]const u8
}
```

### File: `src/kernel/main.zig`

```
main() !void

-- internal
nameToText(name: *const Name) []const u8
```

### File: `src/vdr/safe_math.zig`

// Pure u64-slice arithmetic helpers for bigint divmod.
// No BigInt or Fraction dependencies. No allocations. No error returns.

mulSubInPlace(u_limbs: []u64, v_limbs: []const u64, q_hat: u128, j: usize, n: usize) bool
    -- Computes u[j..j+n] -= q_hat * v[0..n] in place.
    -- Returns true if the result went negative (add-back needed).

addBackInPlace(u_limbs: []u64, v_limbs: []const u64, j: usize, n: usize) void
    -- Computes u[j..j+n] += v[0..n] in place.

shiftLimbsLeft(dst: []u64, src: []const u64, bit_count: u6) void
    -- Shift src left by bit_count bits into dst. dst.len must equal src.len + 1.

shiftLimbsRight(dst: []u64, src: []const u64, bit_count: u6) void
    -- Shift src right by bit_count bits into dst. dst.len must equal src.len.

trialQuotient(u_limbs: []const u64, v_limbs: []const u64, j: usize, n: usize) struct { q_hat: u128, r_hat: u128 }
    -- Estimate quotient digit from top limbs of u and v. Includes Knuth refinement step.

### File: `build.zig`

```
build(b: *std.Build) void

Modules defined:
    safe_math_mod  -- src/vdr/safe_math.zig (no dependencies)
    bigint_mod     -- src/fraction/bigint.zig (imports safe_math)
    fraction_mod   -- src/fraction/fraction.zig (imports bigint)

Test targets receive bigint_mod, fraction_mod, and safe_math_mod as needed.
VDR and kernel files import bigint and fraction as named modules.
VDR files import sibling .zig files via relative @import("file.zig").

Executable:
    stand       -- src/kernel/main.zig

Steps:
    run         -- run the stand type-checker
    test        -- run all inline tests across all source files
```

### File: `build.zig.zon`

```
name: "stand"
version: "0.1.0"
minimum_zig_version: "0.14.0"
paths: build.zig, build.zig.zon, src
dependencies: (none)
```

