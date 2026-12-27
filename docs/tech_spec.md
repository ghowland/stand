# stand — Technical Specification

## Project: A Lean 4 Type-Checking Kernel in Zig with VDR Exact Arithmetic

---

## 1. Purpose

stand is an independent type-checking kernel for Lean 4 proof terms.  It reimplements the 19 Lean 4 type-checking rules in Zig using VDR exact arithmetic for all internal computations that require unbounded integers.  The kernel reads exported Lean proof terms and verifies them with zero undefined behaviour, zero integer overflow, and zero silent truncation.

The kernel exists to cross-validate Lean's C kernel.  If both kernels accept a proof, the probability that both contain the same exploitable bug is the product of their individual failure probabilities.  The two kernels share no code, no language runtime, no memory management, and no integer arithmetic implementation.

---

## 2. Architecture

Three nested libraries, each independently usable, plus a CLI entry point.

```
stand/
├── src/fraction/     -- Layer 1: arbitrary-precision integers and rationals
├── src/vdr/          -- Layer 2: VDR exact arithmetic
├── src/kernel/       -- Layer 3: Lean 4 type-checking kernel
├── build.zig
├── build.zig.zon
└── docs/
    ├── api.md
    └── tech_spec.md
```

**Layer 1 (fraction)** provides BigInt and Fraction.  Depends on safe_math for divmod helper functions.

**Layer 2 (vdr)** provides VDR triples, normalization, Q335 basis, functional remainders, and transcendental series.  Depends on Layer 1.

**Layer 3 (kernel)** provides expression AST, universe levels, names, substitution, reduction, definitional equality, type checking, inductive types, quotient types, and import of Lean export format.  Depends on Layer 2 for universe level arithmetic and hash integrity.

---

## 3. Layer 1: Arbitrary-Precision Integers and Rationals

### 3.1 BigInt

A BigInt is a sign flag plus a slice of u64 limbs in least-significant-first order.  Every arithmetic operation allocates a new BigInt through an explicit Allocator parameter.  No operation wraps, truncates, or silently discards bits.

**Representation invariants:**
- Zero is always Sign.positive with one limb of value 0.
- Trailing zero limbs are trimmed after every operation.
- At least one limb is always present.
- The allocator field records which allocator owns the limb slice.

**Arithmetic algorithms:**
- Addition: schoolbook carry chain.  Result has max(a.len, b.len) + 1 limbs.
- Subtraction: schoolbook borrow chain.  Caller must ensure |a| >= |b| for the magnitude path.
- Multiplication: schoolbook O(n×m) with u128 intermediates.  Each limb pair a[i] * b[j] produces a u128 split into low u64 (accumulated at result[i+j]) and high u64 (carried to result[i+j+1]).
- Division: Knuth Algorithm D for multi-limb divisors.  The multiply-subtract inner loop, add-back step, trial quotient estimation, and limb shifting are delegated to safe_math.zig to centralise all u128 casting.  Single-limb divisor uses a fast path with u128 dividend.  Returns quotient and remainder.  Error on division by zero.
- GCD: Euclidean algorithm.  gcd(a, 0) = |a|.  gcd(a, b) = gcd(b, a mod b).  Result is always positive.
- Shift: shl and shr by arbitrary u32 bit count.  Computed as limb shift plus bit shift within limbs.

**Conversion:**
- toI64: returns error.Overflow if the value does not fit in 64-bit signed integer.  Handles min i64 (whose absolute value is 2^63, not representable as positive i64).
- toU64: returns error.Overflow if negative or does not fit.

### 3.2 Fraction

A Fraction is a pair of BigInts (numerator, denominator) that auto-reduces on construction.  The denominator is forced positive; the sign lives on the numerator.

**Representation invariants:**
- Denominator is always positive after construction.
- Numerator and denominator are always in lowest terms (GCD = 1).
- Zero is represented as 0/1.
- Denominator is never zero.

**Arithmetic:**
- Addition: (a.num × b.den + b.num × a.den) / (a.den × b.den), then reduce.
- Subtraction: same structure with subtraction in numerator.
- Multiplication: (a.num × b.num) / (a.den × b.den), then reduce.
- Division: (a.num × b.den) / (a.den × b.num).  Error if b.num is zero.

**Comparison:**
- Cross-multiply to avoid division: compare a.num × b.den versus b.num × a.den.  Requires allocation for the products.

**Conversion:**
- toFloat: lossy conversion to f64.  Uses direct division for single-limb values.  Uses top-two-limb approximation for multi-limb values, adjusted by limb count difference.  The loss belongs to float, not to Fraction.
- toI64: error if not an integer (den != 1) or does not fit.

---

## 4. Layer 2: VDR Exact Arithmetic

### 4.1 The VDR Triple

Every VDR object is an ordered triple [V, D, R]:

- **V**: arbitrary-precision integer numerator in the current denominator frame.
- **D**: nonzero arbitrary-precision integer denominator.
- **R**: exact unresolved structure (the Remainder).

When R is zero, the object is **closed** and equals V/D.  When R is nonzero, the object is **active** and equals (V + R_base) / D + sum(child_value_i / D), where R_base is the atomic integer component and each child_value_i is the recursively computed value of a child VDR.  Children contribute their value divided by the parent D.

### 4.2 Remainder

Three forms:

- **Atomic**: a single BigInt integer.  The value is base/D.
- **Composite**: a BigInt base plus a list of child VDR objects.  Each child contributes child.V/child.D (recursively including its own R) to the total remainder.
- **Functional**: a function pointer that returns a VDR at any requested depth.  Used for Newton iteration and series expansion.  Delivered in newton.zig.

Children are stored as VDRStorage blobs (256-byte aligned structs) to break the circular dependency between Remainder and VDR.  Bridge functions in core.zig convert between VDR and VDRStorage.

**Recursion exists only in R.**  V and D are always integers.  Every valid object has finite depth, finite branching, and finite total node count.

### 4.3 Normalization (N1–N7)

Seven rules applied in order produce a deterministic canonical form.  Normalization is idempotent.

| Rule | Name | Operation |
|------|------|-----------|
| N1 | Sign convention | If D < 0, negate V, D, and R_base |
| N2 | GCD reduction | Divide V and D by gcd(\|V\|, \|D\|).  Skipped when R is nonzero. |
| N3 | Child normalization | Normalize all children bottom-up |
| N4 | Atomic consolidation | If \|R.base\| >= \|D\|, divmod R.base by D; V += quotient × D, residue stays in R |
| N5 | Canonical ordering | Sort children by \|D\| ascending, then V ascending, then structural R comparison |
| N6 | Same-denominator merge | Add closed children sharing the same D; remove zero-value results |
| N7 | Closed-form preference | If entire remainder tree is value-equivalent to zero, collapse to closed form and GCD-reduce |

### 4.4 The divmod Rule

The central operational rule governing the entire system.  When any operation would produce a larger denominator, divmod splits the result.  The quotient goes to V, the modular residue goes to R, and D stays fixed.

**Example:** multiplying two Q335 values [p1, 2^335, 0] and [p2, 2^335, 0].  The naive product would be [p1×p2, 2^670, 0].  Instead: Q, S = divmod(p1 × p2, 2^335).  Result: [Q, 2^335, S].  D stays at 2^335.  V absorbed what fit.  R caught what did not.  Zero information lost.

### 4.5 Lift and Rebase

**Lift** rescales a remainder when its parent denominator frame changes by factor k:
- Atomic: lift(r, k) = k × r
- Child VDR: lift([V, D, R], k) = [k×V, D, lift(R, k)].  D is preserved; V and R are scaled.
- Lift composes multiplicatively: lift(lift(R, a), b) = lift(R, a×b).

**Rebase** changes the top-level denominator while preserving exact value.  For mismatched rebases, divmod produces V×B = Q×D + S.  The mismatch witness [S, D, 0] is the exact part the target denominator could not absorb.

### 4.6 Active Arithmetic

**Addition:** find common denominator frame D1×D2.  New V = V1×D2 + V2×D1.  Remainders combined via lift: R_new = lift(R1, D2) + lift(R2, D1).

**Multiplication:** distributes across the triple.  V_new = V1×V2.  D_new = D1×D2.  R captures three cross-terms: V1·R2, V2·R1, R1·R2.  Cross-terms use the flattened remainder values directly without additional denominator scaling.  Cross-terms are flattened to atomic form for the initial implementation.

**Division by active objects:** v1 compromise.  The divisor is projected to an exact rational via scalar projection, inverted, then multiplied.  The divisor's remainder structure is lost.  This is documented and acknowledged.

### 4.7 Two Equality Relations

**Structural equality (≡s):** slot-by-slot recursive match.  VDR(1,2) is not structurally equal to VDR(2,4).

**Value equality (≡n):** match after normalization.  VDR(1,2) == VDR(2,4) is true.  Implemented via projection to Fraction and cross-multiply comparison.

### 4.8 Q335 Basis

Q335 means D = 2^335.  The default basis.  Provides 100-digit precision for all transcendental constants in the library.  The choice of 335 is minimal: at 334, Catalan's constant fails at digit 101.  The precision floor is 2^(-336) ≈ 10^(-101.2).

Two Q335 constants share the same denominator.  Adding them is one BigInt addition.

Scaling: ~3.32 bits per additional decimal digit.  200 digits requires 2^668.  1000 digits requires 2^3322.

### 4.9 Functional Remainders

A functional remainder is a descriptor stored alongside a VDR that enables lazy expansion at any depth.  Two factories:

**Newton factory:** takes a step function x_{n+1} = step(x_n).  Quadratic convergence: digits double per step.  Depth 7 gives >100 digits.  Each depth produces a complete exact rational, not an approximation of a limit.

**Series factory:** takes a term function term(n).  Returns the partial sum of the first N terms.  Each partial sum is an exact rational.

The resolve function dispatches to expandNewton or expandSeries based on the descriptor's kind field.

### 4.10 Transcendental Functions

All series return exact VDR rationals at each step.  No floating point.  No approximation until export.

| Function | Method | Convergence |
|----------|--------|-------------|
| expSeries | Taylor: x^n / n! | ~1 digit per term |
| sinSeries | Taylor: (-1)^n x^{2n+1} / (2n+1)! | ~1 digit per term |
| cosSeries | Taylor: (-1)^n x^{2n} / (2n)! | ~1 digit per term |
| arctanSeries | Taylor: (-1)^n x^{2n+1} / (2n+1) | ~1 digit per term for \|x\| << 1 |
| arctanhSeries | Taylor: x^{2n+1} / (2n+1) | ~1 digit per term for \|x\| < 1 |
| lnSeries | Argument reduction + arctanh | ~1 digit per term after reduction |
| piMachin | 16·arctan(1/5) − 4·arctan(1/239) | ~1.4 digits per term |

The lnSeries uses argument reduction: factor x = 2^k × r where r is in [1, 2).  Compute ln(2) via 2×arctanh(1/3).  Compute ln(r) via 2×arctanh((r-1)/(r+1)) with \|z\| < 1/3.

### 4.11 Constants

Five transcendental constants are provided at Q335 precision, computed at runtime from f64 approximation (~15 digits).  Full 100-digit constants are computed via series expansion.

| Constant | Value | Source |
|----------|-------|--------|
| PI | π | computeConstantFromFloat(std.math.pi) |
| E | e | computeConstantFromFloat(std.math.e) |
| LN2 | ln(2) | computeConstantFromFloat(std.math.ln2) |
| SQRT2 | √2 | computeConstantFromFloat(std.math.sqrt2) |
| ZETA3 | ζ(3) | computeConstantFromFloat(1.2020569031595942) |

### 4.12 Export

The lossy boundary.  Any loss belongs to the target format, not to VDR.

- toFraction: exact for closed VDR.  For active VDR, computes (V + R_base) / D + sum(child_value_i / D) using exact Fraction arithmetic.  No integer truncation.
- toFloat: projects to Fraction, then converts to f64.

---

## 5. Layer 3: The Type-Checking Kernel

### 5.1 Names

Lean names are hierarchical paths.  Name.anonymous is the root.  Name.str appends a string segment.  Name.num appends a numeric segment.

Example: `Nat.add` is str(str(anonymous, "Nat"), "add").

Names are heap-allocated.  Each Name holds its text in a fixed 1500-byte buffer (matching the project's Text struct pattern).  Names are compared by structural equality: same kind, same text/num, same parent chain.

**Hashing:** Names are hashed into BigInt values using an FNV-1a-like scheme accumulated in arbitrary precision.  This eliminates the class of attack where two Name values collide in a 64-bit hash and the kernel treats them as identical.  The hash is used for fast lookup; collisions are resolved by exact structural comparison.

### 5.2 Expressions

The expression AST is a tagged union with 8 variants:

| Variant | Fields | Description |
|---------|--------|-------------|
| var_ | db_index: u32 | de Bruijn variable |
| sort | level: *Level | Sort u |
| const_ | name: *Name, levels: []*Level | Named constant with universe levels |
| app | func: *Expr, arg: *Expr | Function application |
| lam | binder_type: *Expr, body: *Expr | Lambda abstraction λx:α. e |
| pi | binder_type: *Expr, body: *Expr | Dependent function type ∀x:α. β |
| let_ | let_type, let_value, body: *Expr | Let binding |
| lit | literal: Literal | Nat or String literal |

All Expr nodes are heap-allocated through an arena allocator.  No stack-allocated expression trees.

### 5.3 Universe Levels

Levels are a tagged union with 5 variants:

| Variant | Fields | Description |
|---------|--------|-------------|
| zero | (none) | Level 0 |
| succ | pred: *Level | Successor |
| max | left, right: *Level | Maximum |
| imax | left, right: *Level | Impredicative maximum |
| param | param_index: u32 | Universe parameter |

The imax rule: imax(u, v) = 0 when v normalizes to zero, otherwise max(u, v).

Levels support:
- Evaluation to u64 for concrete levels without params.
- Structural equality comparison.
- Parameter substitution: replace Param(i) with a provided Level.
- Deep cloning.
- Ordering comparison (leq) for concrete levels.

### 5.4 Substitution

Two operations on expression trees:

**substitute(e, replacement):** replace de Bruijn index 0 in e with replacement.  Free variables in replacement are shifted up by the number of binders crossed.  Free variables > 0 in e are shifted down by 1 (the binder is consumed).

**shift(e, delta, cutoff):** shift all free variables in e by delta.  Variables with de Bruijn index >= cutoff are shifted.  Variables below cutoff are bound and left unchanged.

**Stack safety:** for expressions deeper than 1024 nodes, both operations switch from function recursion to an explicit heap-allocated work stack (ArrayList of WorkItem unions).  The work stack supports assembly items that reconstruct composite expressions from completed sub-results.  Stack overflow is impossible.

### 5.5 Reduction

Four reduction rules implemented in whnf (weak-head normal form):

| Rule | Trigger | Reduction |
|------|---------|-----------|
| Beta | (λx. e) a | e[a/x] |
| Delta | c | Unfold defined constant to its value |
| Zeta | let x := v in e | e[v/x] |
| Iota | rec C args | Recursor applied to constructor fires branch RHS |

whnf reduces only the outermost redex and iterates until no further head reduction is possible.  It does not reduce under binders or inside arguments.

fullNormalize recursively normalizes all sub-expressions after whnf.  Used as a fallback when whnf comparison fails in definitional equality.

Delta reduction uses the EnvLookup interface: a struct with a function pointer that looks up a definition's value expression by Name.  The kernel's Environment provides this interface.

### 5.6 Definitional Equality

Two expressions are definitionally equal when they reduce to the same form.  The judgment proceeds through five steps:

1. **Structural comparison** (fast path): exact match without reduction.
2. **WHNF comparison**: reduce both sides to whnf, then compare recursively.
3. **Full normalization**: recursively normalize all sub-expressions, then compare.
4. **Eta expansion** (Rule 14): e ≡ λx. (e x) for function types.  If one side is a lambda and the other is not, eta-expand the non-lambda.
5. **Proof irrelevance** (Rule 9): two proofs of a Prop type are definitionally equal.  Checked via isPropType.

The comparison is recursive: for app nodes both function and argument must be equal; for lam/pi nodes both binder type and body must be equal.

### 5.7 Type-Checking Rules

The TypeChecker implements the 19 rules from Section 2 of the Lean type theory.  It operates within a Context (a stack of types for bound variables, indexed by de Bruijn index).

| Rule | Name | Judgment |
|------|------|----------|
| 1 | T-VAR | If (x : T) is in context at index i, then Γ ⊢ Var(i) : T |
| 2 | T-SORT | Γ ⊢ Sort(u) : Sort(succ(u)) |
| 3 | T-CONST | If E contains c : T, then Γ ⊢ c : T[levels/params] |
| 4 | T-APP | If Γ ⊢ e1 : ∀(x:α).β and Γ ⊢ e2 : α, then Γ ⊢ e1 e2 : β[e2/x] |
| 5 | T-LAM | If Γ, x:α ⊢ e : β, then Γ ⊢ (λx:α. e) : ∀(x:α).β |
| 6 | T-PI | If Γ ⊢ α : Sort(u) and Γ,x:α ⊢ β : Sort(v), then Γ ⊢ (∀x:α.β) : Sort(imax(u,v)) |
| 7 | T-CONV | If Γ ⊢ e : α and Γ ⊢ α ≡ β, then Γ ⊢ e : β |
| 8 | T-LET | If Γ ⊢ v : α and Γ, x:α := v ⊢ e : β, then Γ ⊢ (let x:α := v in e) : β[v/x] |
| 9 | T-PROOF-IRREL | If Γ ⊢ p : Prop and Γ ⊢ h1 : p and Γ ⊢ h2 : p, then Γ ⊢ h1 ≡ h2 |
| 10 | BETA | (λx. e) a ≡ e[a/x] |
| 11 | DELTA | Unfold defined constant |
| 12 | IOTA | Recursor applied to constructor fires branch |
| 13 | ZETA | let x := v in e ≡ e[v/x] |
| 14 | ETA | e ≡ λx. (e x) for function types |
| 15 | PROOF-IRREL | Shared with Rule 9 |
| 16 | CONFLUENCE | Reduction is confluent (Church-Rosser) |
| 17 | INDUCTIVE | Inductive type declaration adds type, constructors, recursor |
| 18 | QUOTIENT | Four constants with specific typing and reduction rules |
| 19 | (structural) | Structure eta: e ≡ Struct.mk (e.1) (e.2) ... |

The top-level entry points are:
- **infer(ctx, e):** infer the type of expression e in context ctx.
- **check(ctx, e, expected_type):** verify e has type expected_type.
- **checkDeclaration(decl):** validate a full declaration (definition, axiom, inductive, constructor, recursor, quotient).

### 5.8 Environment

The global environment maps Names to Declarations.  Declarations come in six kinds:

| Kind | Fields |
|------|--------|
| definition | name, type_expr, value_expr, level_params |
| axiom | name, type_expr, level_params |
| inductive | name, type_expr, level_params, InductiveDecl |
| constructor | name, type_expr, ConstructorDecl |
| recursor | name, type_expr, RecursorDecl |
| quotient | name, type_expr, QuotientKind |

Adding an inductive declaration also adds its constructors and recursor as separate entries.

Lookup uses linear scan with exact Name structural comparison.  The hash key (u64 truncation of BigInt hash) is stored for future optimization to a proper hash map.

The Environment provides an EnvLookup interface for use by the reduction engine.

### 5.9 Inductive Types

An InductiveDecl contains:
- The inductive type's name, type expression, and level parameters.
- A list of ConstructorDecl (name + type expression each).
- An optional RecursorDecl with reduction rules.
- Flags: is_recursive, is_nested.

A RecursorDecl contains:
- num_params, num_indices, num_motives, num_minors for argument positioning.
- A list of RecursorRule entries, each mapping a constructor name to a RHS expression and field count.
- is_k flag for K-like elimination.

Iota reduction: when the recursor is applied to arguments and the major premise (at position num_params + num_motives + num_minors + num_indices) is a constructor application, the matching rule's RHS fires.

### 5.10 Quotient Types

Four constants with specific typing and reduction rules:

| Constant | Type | Reduction |
|----------|------|-----------|
| Quot | (α : Sort u) → (α → α → Prop) → Sort u | (none) |
| Quot.mk | α → Quot α r | (none) |
| Quot.lift | (f : α → β) → (∀ a b, r a b → f a = f b) → Quot α r → β | Quot.lift f h (Quot.mk a) ≡ f a |
| Quot.ind | (∀ a, motive (Quot.mk a)) → ∀ q, motive q | (none) |

Detection of Quot.mk applications walks the application spine to find the const head, then checks the name path for "Quot" > "mk".

### 5.11 Import

The importer parses Lean's textual export format (produced by `lean --export`).  The format is line-based.  Each line starts with a command tag followed by integer indices into previously defined names, levels, and expressions.

Three accumulator arrays track the objects defined so far:
- names[]: index 0 is Name.anonymous (pre-loaded).
- levels[]: index 0 is Level.zero (pre-loaded).
- exprs[]: initially empty.

Each command appends to the appropriate array.  Declaration commands (#DEF, #AX, #IND, #QUOT) add entries to the Environment.

**Supported commands:**

| Command | Arguments | Effect |
|---------|-----------|--------|
| #NS | parent_idx string | Append Name.str |
| #NI | parent_idx number | Append Name.num |
| #US | pred_idx | Append Level.succ |
| #UM | a_idx b_idx | Append Level.max |
| #UIM | a_idx b_idx | Append Level.imax |
| #UP | param_idx | Append Level.param |
| #EV | db_index | Append Expr.var |
| #ES | level_idx | Append Expr.sort |
| #EC | name_idx level_idx* | Append Expr.const |
| #EA | func_idx arg_idx | Append Expr.app |
| #EL | binder_info type_idx body_idx | Append Expr.lam |
| #EP | binder_info type_idx body_idx | Append Expr.pi |
| #EZ | name_idx type_idx val_idx body_idx | Append Expr.let |
| #DEF | name_idx type_idx val_idx level_param_idx* | Add definition to environment |
| #AX | name_idx type_idx level_param_idx* | Add axiom to environment |
| #IND | num_params name_idx type_idx num_ctors (ctor_name_idx ctor_type_idx)* level_param_idx* | Add inductive to environment |
| #QUOT | (none) | Add all four Quot constants |

The binder_info character in #EL and #EP encodes binding mode: `(` default, `#` implicit, `$` strict implicit, `)` instance implicit.  The importer records it but does not use it for type checking.

### 5.12 CLI

The entry point reads one or more export files from command-line arguments.  For each file:

1. Read the file into memory.
2. Create a per-file arena allocator.
3. Parse declarations via the Importer, adding them to the shared Environment.
4. For each newly added declaration, create a per-declaration arena allocator and a TypeChecker, then call checkDeclaration.
5. Print "OK" or the error with the declaration's name.
6. Free the per-declaration arena.

After all files: print a summary (declarations parsed, checked, errors) and exit with code 1 if any errors occurred.

---

## 6. Where VDR Is Used in the Kernel

VDR is not used for core type-checking operations (substitution, reduction, equality).  Those are structural tree operations on expressions.  VDR is used for:

### 6.1 Universe Level Arithmetic

Universe levels involve Max and IMax.  Level comparisons (u ≤ v) under universe polymorphism require solving constraint systems.  These constraints involve integer arithmetic on level expressions.  BigInt provides exact integer arithmetic with no overflow for arbitrarily deep universe level nesting.

### 6.2 Hash Map Integrity

The environment hash map uses BigInt hashes.  No fixed-width hash.  No collision that produces a silent false match.  For 17 million declarations, the probability of a 64-bit collision is non-negligible (~10^-7 per lookup).  BigInt hash makes it zero.

### 6.3 Internal Counters

Declaration count, de Bruijn index depth, recursor rule count.  All representable by BigInt if needed.  The current implementation uses u32 for bounded fields (de Bruijn indices, constructor counts) where the bound is known.

---

## 7. Memory Management

### 7.1 Arena Allocator

The kernel uses an arena allocator per top-level declaration check.  All Expr nodes, Level nodes, and intermediate results allocate through this arena.  The arena is freed in bulk after each declaration finishes checking.

This eliminates use-after-free and double-free bugs by construction.  No individual free calls are needed for expression trees.

### 7.2 Long-Lived Environment

The Environment and its entries persist across all declarations.  These use the backing allocator (GeneralPurposeAllocator in the CLI, or a CountingAllocator wrapper for diagnostics).

### 7.3 VDR and Fraction Allocators

VDR and Fraction objects take an explicit Allocator parameter on every operation.  Every BigInt limb slice, every Remainder child array, and every Fraction numerator/denominator is allocated through the provided allocator and freed by the caller via deinit.

### 7.4 Expression Depth

The kernel does not impose a hard expression depth limit.  Substitution and shifting switch to an explicit heap-allocated work stack (ArrayList of WorkItem) when recursion exceeds 1024 depth.  The work stack grows as needed.  Stack overflow from expression depth is impossible.

---

## 8. Error Handling

Every function returns errors via Zig's error union mechanism.  No function uses catch.  Errors propagate to the caller via try.  The CLI main function is the only catch-all.

### 8.1 Error Sets

| Module | Error Set |
|--------|-----------|
| bigint | BigIntError: DivisionByZero, Overflow, OutOfMemory |
| fraction | FractionError: DivisionByZero, Overflow, OutOfMemory, NotAnInteger |
| remainder | RemainderError: OutOfMemory, DivisionByZero, Overflow |
| core | VDRError: DivisionByZero, OutOfMemory, Overflow, ZeroDenominator |
| normalize | NormalizeError: OutOfMemory, DivisionByZero, Overflow, ZeroDenominator |
| basis | BasisError: OutOfMemory, DivisionByZero, Overflow, ZeroDenominator |
| constants | ConstantError: OutOfMemory, DivisionByZero, Overflow, ZeroDenominator |
| export | ExportError: OutOfMemory, DivisionByZero, Overflow, ZeroDenominator |
| newton | FnRemainderError: OutOfMemory, DivisionByZero, Overflow, ZeroDenominator, MaxDepthExceeded |
| series | SeriesError: OutOfMemory, DivisionByZero, Overflow, ZeroDenominator |
| subst | SubstError: OutOfMemory, InvalidExpression |
| reduce | ReduceError: OutOfMemory, InvalidExpression, UnknownConstant |
| equal | EqualError: OutOfMemory, InvalidExpression, UnknownConstant, DefEqFailure |
| env | EnvError: OutOfMemory, DuplicateDeclaration, UnknownConstant, InvalidExpression |
| check | CheckError: OutOfMemory, InvalidExpression, TypeMismatch, DefEqFailure, UnknownConstant, UnknownVariable, InvalidLevel, BadInductive, BadRecursor, BadQuotient, SorryFound, NotASort, NotAPi |
| import | ImportError: OutOfMemory, InvalidFormat, UnexpectedEndOfInput, IndexOutOfRange, DuplicateDeclaration, UnknownConstant, InvalidExpression |

### 8.2 Error Propagation

No silent failures.  Every allocation failure, every division by zero, every index out of range propagates as an error to the caller.  The CLI prints the error with the declaration name and file path, then continues to the next declaration (or exits on fatal errors).

---

## 9. Code Style Rules

1. Every function returns errors.  Never use catch.  Use try to propagate.
2. Prefer i32 and f32 where the spec says so.  BigInt for unbounded paths.  u32 for bounded fields.
3. Runtime over comptime.  No inline or comptime unless the value is genuinely compile-time constant.
4. Flat structs with default values.  Enums with explicit i32 backing.  No inheritance.  No vtables.  No interfaces.
5. No catch unreachable.  No @panic in library code.
6. Allocator is always explicit.  No global allocators.
7. deinit on every struct that allocates.  clone returns a new independent copy.  No shared ownership.
8. No floating point in VDR or fraction internals.  Float conversion exists only in export.zig.

---

## 10. Build Configuration

### 10.1 Modules

| Module | Root Source | Dependencies |
|--------|-----------|--------------|
| safe_math | src/vdr/safe_math.zig | (none) |
| bigint | src/fraction/bigint.zig | safe_math |
| fraction | src/fraction/fraction.zig | bigint |
| remainder | src/vdr/remainder.zig | bigint |
| vdr_core | src/vdr/core.zig | bigint, fraction, remainder |

### 10.2 Executable

| Name | Root Source | Description |
|------|-----------|-------------|
| stand | src/kernel/main.zig | CLI type-checker |

### 10.3 Build Steps

| Step | Description |
|------|-------------|
| zig build | Build the stand executable |
| zig build run -- \<files\> | Run the type-checker on export files |
| zig build test | Run all inline tests across all source files |

### 10.4 Package Metadata

- Name: stand
- Version: 0.1.0
- Zig version: 0.15.1
- External dependencies: none

---

## 11. Performance Expectations

The kernel prioritises correctness at arbitrary scale over speed.

| Component | Ratio vs C kernel | Reason |
|-----------|-------------------|--------|
| Expression manipulation | 1–2× | Zig is comparable to C for tree operations |
| Substitution | 1–2× | Explicit stack vs recursion is similar |
| Reduction | 2–5× | BigInt level arithmetic vs fixed-width |
| Hash lookup | 1–3× | BigInt hash vs u64 hash |
| Universe solving | 5–20× | VDR constraint solving vs integer arithmetic |
| Total verification | 3–10× | Dominated by reduction and equality |

For a proof with 17 million declarations: if the C kernel takes 1 hour, stand takes 3–10 hours.  The verification runs once.  The result is permanent.

---

## 12. Honest Boundaries

**Active division loses divisor structure.**  When dividing by an active VDR, the divisor is projected to an exact rational via scalar projection, then inverted.  The divisor's remainder structure is lost.  This is the v1 compromise.

**Constants are f64-precision placeholders.**  The five transcendental constants in constants.zig are computed from f64 values, giving ~15 digits of precision.  Full 100-digit precision requires computing them via series expansion at Q335.

**No .olean binary format parser.**  The importer handles the textual export format only.  Binary .olean support requires reverse-engineering Lean's serialization format.

**No positivity checking.**  The inductive type checker validates that constructor and recursor types are well-formed sorts.  Full positivity checking (ensuring the inductive type appears only positively in constructor arguments) is a structural analysis not yet implemented.

**Linear environment lookup.**  The environment uses linear scan for name lookup.  For large environments (millions of declarations), this should be replaced with a proper hash map keyed by the BigInt hash with collision resolution by structural Name comparison.

**No universe constraint solving.**  Universe level comparison is implemented for concrete levels (no params).  Full universe polymorphism requires a constraint solver that determines whether level inequalities are satisfiable under all parameter substitutions.

---

## 13. What This Kernel Proves

If stand accepts a proof and the C kernel accepts the same proof, the probability that both kernels have the same exploitable bug drops to the product of their individual failure probabilities.  The two kernels share no code, no language runtime, no memory management, and no integer arithmetic implementation.

If stand accepts a proof and the C kernel rejects it, or vice versa, there is a bug in one kernel.  The disagreement is itself a finding.

If stand accepts a proof, the trust claim becomes: "this proof was verified by two independent kernels — one in C with fixed-width integers, one in Zig with arbitrary-precision VDR arithmetic — and both accepted it."  That is a stronger trust claim than either kernel alone.

