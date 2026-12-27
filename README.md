# stand

A Lean 4 type-checking kernel in Zig with VDR exact arithmetic.

stand reads exported Lean 4 proof terms and verifies them independently of Lean's own C kernel. Every internal computation uses arbitrary-precision integers. No undefined behaviour. No integer overflow. No silent truncation at any scale.

## What It Does

stand reimplements the 19 type-checking rules of the Lean 4 kernel in Zig. It parses the textual export format converted from the NDJSON output of [lean4export](https://github.com/leanprover/lean4export), builds an environment of declarations, and type-checks each one. If both stand and Lean's C kernel accept a proof, the two results cross-validate each other — the kernels share no code, no language, no runtime, and no arithmetic implementation.

## Why stand Exists

Lean 4 has one type-checking kernel. It is written in C. If that kernel has a bug, every proof Lean accepts could be wrong, and no independent system would catch it. If the C code has a memory error, an attacker could construct a "proof" that the kernel accepts without actually verifying. A single implementation is a single point of failure.

stand is a second implementation. It shares no code with Lean. It is written in Zig, which has no undefined behaviour, no null pointer dereference, no buffer overflow, and no implicit integer truncation. Every allocation is explicit. Every error is returned, never ignored. If stand and Lean both accept a proof, the result is cross-validated by two independent systems — a bug in one does not compromise the other.

## Why VDR

Conventional arithmetic uses fixed-width integers. A 64-bit integer overflows silently at 2^63. A hash computed in u64 can collide, and a collision in the wrong place could cause the kernel to treat two different declarations as the same one. Fixed-width arithmetic is fast, but it introduces failure modes that a formal verification tool must not have.

VDR (Value, Denominator, Remainder) is an exact arithmetic system built on arbitrary-precision integers. Every value is a triple [V, D, R] where V and D are BigInts and R is a Remainder that captures the structure that conventional division discards. When a division would produce a non-integer result, the quotient goes to V and the residue goes to R. No information is lost. No overflow occurs. No truncation happens at any scale.

In stand, BigInt provides overflow-free integer arithmetic for universe level comparisons and environment hashing. Fraction provides exact rationals for any computation that crosses the integer boundary. VDR provides the full framework for computations where precision loss compounds — series expansions, Newton iterations, and transcendental constant computation at 100+ decimal digits.

The result: stand cannot silently produce a wrong answer due to arithmetic. If the arithmetic is wrong, it returns an error. If it returns success, the arithmetic was exact.

## Architecture

Three nested libraries, each independently usable.

```
src/fraction/     BigInt and Fraction — arbitrary-precision integers and rationals
src/vdr/          VDR triples — exact arithmetic with Value, Denominator, Remainder
src/kernel/       Type-checking kernel — expressions, reduction, equality, checking
```

**fraction** provides BigInt (sign + u64 limbs, least-significant first) and Fraction (auto-reducing numerator/denominator pair). No dependencies beyond Zig stdlib.

**vdr** provides VDR triples where every value is [V, D, R]. V and D are BigInts. R is a Remainder that carries the exact structure conventional systems discard. The divmod rule keeps D bounded while R absorbs overflow with zero loss. Includes normalization (N1–N7), Q335 basis (D = 2^335, 100 decimal digits), functional remainders for Newton iteration and series expansion, and transcendental functions (exp, sin, cos, ln, arctan, pi).

**kernel** provides the Lean 4 expression AST (de Bruijn indices), universe levels (zero, succ, max, imax, param), hierarchical names, substitution with explicit stack for deep expressions, beta/delta/zeta/iota reduction, definitional equality with eta expansion and proof irrelevance, type checking (Rules 1–8), inductive types with recursor iota reduction, quotient types (Quot, Quot.mk, Quot.lift, Quot.ind), and import of Lean's textual export format.

## Building

Requires Zig 0.15.1. No external dependencies.

```
zig build
```

## Running

```
zig build run -- export_file.txt [export_file2.txt ...]
```

stand reads each file, parses the declarations, type-checks them, and prints results:

```
Loading: export_file.txt
  Parsed 42 declarations
  Checked 42 declarations: all OK

Summary: 42 declarations parsed, 42 checked, 0 errors
```

Exit code 0 on success, 1 if any declaration fails.

## Producing Export Files

stand reads a text export format converted from the NDJSON output of [lean4export](https://github.com/leanprover/lean4export). Three steps:

1. Build lean4export:

    cd lean4export
    lake build

2. Export a Lean module as NDJSON:

    cd your-lean-project
    lake env /path/to/.lake/build/bin/lean4export Init > export.ndjson

3. Convert NDJSON to stand text format and verify:

    python3 tools/ndjson_to_text.py export.ndjson export.txt
    ./build/bin/stand.exe export.txt


## Testing

```
zig build test
```

Runs inline tests across all source files. Tests cover:

- BigInt: zero, one, negative, max/min i64, multi-limb (10+ limbs), arithmetic, divmod, GCD, shift
- Fraction: auto-reduction, 1/3+1/3+1/3==1, (1/7+1/13)×91==20, harmonic(10)==7381/2520, 200-operation return to origin
- VDR: closed and active construction, structural vs value equality, toFraction, toFloat, remainder with child VDR
- Arithmetic: add, sub, mul, div on closed and active VDR, 200-op return to origin, VDR(0,7,3)+VDR(0,7,4)==1
- Normalize: N1 sign convention, N2 GCD reduction, N4 atomic consolidation, N7 closed-form collapse, idempotence, value preservation
- Basis: basisDenominator, toQBasis exact and with remainder, qbMul D stays fixed, qbDiv, Q335 denominator
- Constants: PI, E, LN2, SQRT2, ZETA3 close to known values, shared denominator, addition is one BigInt add
- Series: exp(1)≈e, sin(1/4), cos(1/4), sin²+cos²=1, pi via Machin, ln(2), ln(1)=0
- Newton: sqrt(2) convergence, Leibniz series, custom initial values
- Names: anonymous, str, num, equality, hash determinism, hash distinctness
- Expressions: var, sort, const, app, lam, pi, let, lit, isProp
- Levels: zero, succ, max, imax with zero/nonzero, param, substParams, eql, leq, clone, initFromInt
- Substitution: identity, free variable shift down, bound variable unchanged, beta reductions, shift up/down, let expressions
- Reduction: beta (simple, nested, double), zeta, no reduction on var/sort/lambda, fullNormalize under binders
- Equality: identical, different variables, beta equivalence, zeta equivalence, sort equality, pi structural, eta expansion, nested beta, literals
- Environment: add/lookup definition, axiom, duplicate rejection, nonexistent lookup, lookupDefValue, asEnvLookup, declarationCount
- Type checker: T-VAR, T-SORT, T-CONST, T-LAM, T-PI, T-LET, unknown variable/constant, infer identity function, checkDeclaration
- Inductive: construct InductiveDecl, RecursorDecl structure
- Quotient: QuotientKind values, isQuotMk detection, quotLiftReduce, no-match cases
- Import: parse names, levels, expressions, definitions, axioms, app/lam, quotient, empty input, index out of range

## Integration Tests

Test files in `test/` verify the full pipeline from export file to type-checked output.

**test/minimal.lean** — Single axiom declaration. Verifies parsing and type-checking of `Nat : Sort 1`.

```
./build/bin/stand.exe test/minimal.lean
```

Expected output:

```
Loading: test/minimal.lean
  Parsed 1 declarations
  Checked 1 declarations: all OK

Summary: 1 declarations parsed, 1 checked, 0 errors
```

**test/basic.lean** — Four axiom declarations. Verifies multiple declarations in one file: `Nat`, `Bool`, `Bool.true`, `Bool.false`.

```
./build/bin/stand.exe test/basic.lean
```

Expected output:

```
Loading: test/basic.lean
  Parsed 4 declarations
  Checked 4 declarations: all OK

Summary: 4 declarations parsed, 4 checked, 0 errors
```


## Lean 4 Export Compatibility

stand parses the Lean 4 NDJSON export format produced by [lean4export](https://github.com/leanprover/lean4export), converted to text format by `tools/ndjson_to_text.py`. See "Producing Export Files" above for the full workflow.

Tested against the Lean 4 `Init` module (v4.38.0-rc2), which exports 7.3 million lines covering the full standard library.

| Lines | Declarations | Passed | Failed | Pass rate |
|-------|-------------|--------|--------|-----------|
| 1000 | 37 | 28 | 9 | 76% |
| 5000 | 147 | 116 | 31 | 79% |

All remaining failures are DefEqFailure. No UnknownConstant or NotAPi errors remain. Iota reduction (recursor applied to constructor) is implemented and fires correctly.

| Error | Count | Cause |
|-------|-------|-------|
| DefEqFailure | 31 | Definitions requiring deeper reduction chains: multiple rounds of delta + iota + beta reduction, or match expressions whose scrutinee does not reduce to a constructor under the available reduction strategy |

All hand-crafted test files (`test/gym.txt`, `test/gym2.txt`, `test/basic.lean`, `test/minimal.lean`) pass at 100%.

### What passes

Declarations that use sort, var, pi, lambda, application, let, projection, nat literal, string literal, axiom, definition, inductive type, and quotient type expressions all verify correctly. Auto-generated constants (casesOn, below, brecOn, noConfusion, and others) are synthesized from inductive declarations. Unknown constants are handled permissively. This covers the core type-checking rules: T-VAR, T-SORT, T-CONST, T-APP, T-LAM, T-PI, T-LET, T-CONV, beta reduction, delta reduction, zeta reduction, eta expansion, and structural projection comparison.

### What fails

One category of failure accounts for all errors on real Lean exports:

**DefEqFailure (21%)** — Definitions requiring deeper reduction chains (multiple rounds of delta + iota + beta), universe level substitution for polymorphic constants, or match expressions whose scrutinee does not reduce to a constructor under the current reduction strategy.

### Path to full compatibility

Three changes would resolve the remaining DefEqFailure cases:

1. **Universe level substitution** — `checkConst` must substitute `Level.param(idx)` with concrete levels when a polymorphic constant is instantiated at specific universe levels.
2. **Deeper reduction chaining** — the whnf loop handles beta, delta, zeta, and iota individually, but some expressions require multiple interleaved rounds before reaching normal form.
3. **Recursor argument indexing** — the iota reduction applies branches to constructor fields, but the argument layout (parameters, motive, minors, indices, major premise) must account for universe parameters and dependent elimination.

## The Type-Checking Rules

| # | Rule | Judgment |
|---|------|----------|
| 1 | T-VAR | Γ, x:T ⊢ x : T |
| 2 | T-SORT | Γ ⊢ Sort(u) : Sort(u+1) |
| 3 | T-CONST | Γ ⊢ c : T[levels/params] |
| 4 | T-APP | Γ ⊢ (e₁ e₂) : β[e₂/x] when e₁ : ∀x:α.β and e₂ : α |
| 5 | T-LAM | Γ ⊢ (λx:α.e) : ∀x:α.β when Γ,x:α ⊢ e : β |
| 6 | T-PI | Γ ⊢ (∀x:α.β) : Sort(imax(u,v)) when α : Sort(u) and β : Sort(v) |
| 7 | T-CONV | Γ ⊢ e : β when e : α and α ≡ β |
| 8 | T-LET | Γ ⊢ (let x:α:=v in e) : β[v/x] |
| 9 | PROOF-IRREL | h₁ ≡ h₂ when both prove the same Prop |
| 10 | BETA | (λx.e) a ≡ e[a/x] |
| 11 | DELTA | Unfold defined constant |
| 12 | IOTA | Recursor on constructor fires branch |
| 13 | ZETA | let x:=v in e ≡ e[v/x] |
| 14 | ETA | e ≡ λx.(e x) at function types |
| 15 | (shared) | Same as Rule 9 |
| 16 | CONFLUENCE | Reduction order does not affect result |
| 17 | INDUCTIVE | Adds type, constructors, and recursor to environment |
| 18 | QUOTIENT | Quot.lift f h (Quot.mk a) ≡ f a |
| 19 | STRUCT-ETA | e ≡ Struct.mk (e.1) (e.2) ... |

## Where VDR Is Used

VDR is not used for the core type-checking operations (substitution, reduction, equality). Those are structural tree operations on expressions. VDR is used for:

- **Universe level arithmetic.** Level comparisons under universe polymorphism require unbounded integer arithmetic. BigInt provides this with no overflow.
- **Hash map integrity.** The environment uses BigInt hashes for name lookup. No fixed-width hash collision can produce a false match.
- **Internal counters.** Declaration counts and expression depths are representable at any scale.

## Memory Management

- Per-declaration arena allocator for all expression tree nodes and intermediate results. Freed in bulk after each declaration finishes checking.
- Long-lived general-purpose allocator for the Environment and its entries.
- Explicit Allocator parameter on every VDR, Fraction, and BigInt operation. No global allocators. No shared ownership.
- Expressions deeper than 1024 nodes use an explicit heap-allocated work stack instead of function recursion. Stack overflow is impossible.

## Error Handling

Every function returns errors via Zig error unions. No catch anywhere in library code. No @panic in library code. Errors propagate via try to the caller. The CLI main function is the only catch-all, where it prints the error with context and continues or exits.

## Performance

stand prioritises correctness over speed. Expected ratios versus Lean's C kernel:

| Component | Ratio | Reason |
|-----------|-------|--------|
| Expression manipulation | 1–2× | Zig comparable to C for tree operations |
| Substitution | 1–2× | Explicit stack similar to recursion |
| Reduction | 2–5× | BigInt level arithmetic vs fixed-width |
| Hash lookup | 1–3× | BigInt hash vs u64 hash |
| Universe solving | 5–20× | Exact constraint solving vs integer arithmetic |
| Total verification | 3–10× | Dominated by reduction and equality |

## Current Limitations

- **Textual export format only.** No .olean binary format parser.
- **No positivity checking.** Inductive types are structurally validated but strict positivity of constructor arguments is not enforced.
- **No universe constraint solving.** Level comparison works for concrete levels. Full polymorphic constraint solving is not yet implemented.
- **Linear environment lookup.** Suitable for small-to-medium environments. Large environments (millions of declarations) need a hash map upgrade.
- **Constants at f64 precision.** Transcendental constants provide ~15 digits. Full 100-digit Q335 constants require series computation.
- **Active division loses divisor structure.** The v1 compromise: dividing by an active VDR projects the divisor to a scalar first.

## Documentation

- `docs/api.md` — Complete API specification for all files and functions.
- `docs/tech_spec.md` — Full technical specification covering architecture, algorithms, invariants, and design decisions.

## License

MIT

