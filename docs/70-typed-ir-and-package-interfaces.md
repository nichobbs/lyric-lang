# 70. Resolved names, a typed IR and checked package interfaces

_Status: **Accepted in D267** as the direction for the compiler's front and
middle end, the library boundary and cross-package contracts. Phase 1 shipped
in D280; the `Lyric.Tir` data model (§6.2) in D319, the verifier (§6.4) in D323 and node identity (§6.1) in D325 and the generic builtin signatures (§5.3) in D334; §13 is the plan for the rest. It supersedes docs/45 phases
2-5 (§9.9), the per-package import scope of docs/19 §4 step 2 and §8 (§4.1),
and the transitive bare-name half of D141 (§4.3). Open questions are §15._

## 1. Why

A review of the compiler (2026-10) looked for the cause of a recurring bug
class: a program the type checker accepts that a backend then rejects,
panics on, or miscompiles, most often across a package or library boundary,
and names that resolve in a file that never imports their package. About 85
tracker issues fall into ten classes. Every class traces back to five
structural causes. Each one is a property of the architecture, not a missing
case, so case-by-case fixes keep reopening the class on another position,
another backend or another kind of dependency.

1. **The checker's types are discarded.** `CheckResult` is
   `{file, symbols, sigs, diagnostics}` (`typechecker_checker.l:16`): no
   typed tree and no per-expression type table. The monomorphizer (about
   10.6k lines, with its own `inferExprTE` family) and the MSIL, JVM and
   native backends each infer types again from an untyped AST, and fall back
   to `Object` (`MObject` appears 711 times in MSIL codegen) or a hint when
   they cannot. About 46 `*Sites` maps on the symbol table carry individual
   facts across the gap, keyed by `"start:end"` byte offsets with no file or
   package, so synthesised nodes (`synSpan()`, all `0:0`) and bodies brought
   in from another package collide. When checker and backend disagree,
   nothing notices until the program runs.
2. **The checker has a type that equals every type.** `typeEquiv` returns
   true when either side is `TyError` or `TyVar` (`typechecker_types.l:251`).
   A heuristic count finds no nearby diagnostic at about 75% of the places
   that produce `TyError` in expression and statement checking. Unknown
   members are reported only on records and interfaces; other receivers
   yield a silent `TyError`.
3. **Errors in imported signatures are thrown away.** Imported and restored
   signatures resolve against a scratch list (`importedDiag`,
   `typechecker_checker.l:6247`) that is never reported; the comment says
   codegen tolerates the residual `TyError`. A type that fails to resolve
   across a package boundary becomes a wildcard with no error.
4. **Names are filtered at lookup, in many places, and backends look them up
   again.** One symbol table holds every loaded package and visibility is
   applied when a name is looked up, by about forty call sites with about
   fifteen that bypass the filter. Language reference §9.2 has grown a patch
   per syntactic position (#7345, #7495, #7548, #7591). A multi-file package
   is concatenated with the union of its files' imports
   (`package_merge.l`), so a file uses names only a sibling imports. Each
   backend reimplements the import rule and ends in a bundle-wide by-name
   fallback (MSIL `findBundleFqnByName`, JVM `ctorClassForBundle`).
5. **A restored library is a second front end.** Its metadata is JSON whose
   declarations are Lyric source fragments; the consumer synthesises source,
   parses it and checks it again with a whitelist of expected spurious
   diagnostics. Contracts are never emitted (`requiresClauses = newList()`
   at all three producers in `contract_meta.l`), range bounds are dropped
   (`reprForDistinct`), invariants and per-function verification levels are
   absent, an opaque type's representation is published as text, and
   generic bodies cross as text to be checked again in the consumer's scope.
   The verifier has no cross-package call rule (`vcgen.l:3`).

The design below removes each cause instead of patching its symptoms: one
resolver that binds every name once (§4), a type discipline with no wildcard
(§5), a typed IR that the checker produces and every later stage consumes
(§6-§8), a checked interface artifact instead of synthesised source (§9), and
contracts that cross the boundary as data (§10).

## 2. The pipeline today and after

Today:

```
files -> text merge -> parse -> AST passes -> check (types discarded)
      -> AST passes driven by span-keyed side tables -> mono (re-infers)
      -> weave (synthesises untyped AST) -> await-hoist
      -> backend (re-resolves names, re-infers types)
restored dep -> JSON repr strings -> synthesised source -> parse -> check
```

After:

```
files -> parse each file -> syntactic expansion (AST)
      -> resolve (names to SymbolIds, per-file scope)
      -> signatures -> declaration expansion (derive, weave) -> resolve + signatures of the expansion
      -> body check -> TIR (every node typed and resolved)
      -> TIR passes (verified after each) -> backend lowering (no inference)
dependency -> interface artifact (typed, resolved) -> symbol table and TIR
```

## 3. Goals and non-goals

Goals:

- A program that type-checks either compiles on every target or fails with a
  target diagnostic about a genuinely target-specific limit (for example a
  host API that does not exist on that target), never with a codegen panic,
  a verifier error or a wrong runtime type.
- One place decides what every name means, using the scope of the file it is
  written in.
- One place decides the type of every expression; nothing downstream infers.
- A library is consumed from a checked interface; nothing is re-parsed or
  re-checked.
- Contracts work across packages at runtime (caller-side preconditions with
  blame on the caller, naming the callee's contract) and statically (the
  verifier applies the call rule to imported functions).

Non-goals:

- Changing the surface language beyond §4.3 and the rules in §5.4.
- Changing the targets' runtime ABI beyond the contract entry points of §10.2
  and the linkage table of §9.5.
- Compatibility with metadata written by earlier compilers (§12.3). Breaking
  now is preferred to carrying two formats.

## 4. Packages, files and name resolution

### 4.1 Package model

A package stays the unit of declaration, visibility, compilation and
interface: the files of one directory (docs/19 §2-§3) that declare the same
`package`. What changes is that **imports are per file**, as in Go: a file's
imports determine which names that file may use, and the package's
declarations are visible in all of its files.

The alternatives considered:

- **One package per file.** Each file would need `pub` or `internal` on
  everything a sibling uses, private helpers could not be split across
  files, and every file would become an interface and a metadata unit.
  Rejected: it trades the import leak for a visibility tax on every split.
- **A file-private tier.** Not needed to fix the leak; deferred (§15,
  Q-TIR-004).
- **Keep the per-package union.** Rejected: it contradicts language
  reference §9.2, which already says a bare name must be made visible by
  "one of the file's imports", and it makes a file's meaning depend on its
  siblings.

The text merge goes away. Each file is parsed once; a package is a list of
parsed files. Every `Position` carries a `FileId`, so spans, diagnostics and
node identities never need the merge's line-origin table (`MergedLineOrigin`
is deleted). Lines and columns are the file's own. Offsets stay unique across
the package: file N is lexed at an offset base past the end of the files
before it (`Lyric.Parser.parseFile(source, fileId, offsetBase)`), so the
offset-keyed side tables the checker hands to later passes
(`recordCopySiteKey` and the site maps built on it) and every comparison of
spans by offset keep their meaning without carrying the file; code that
indexes a file's text subtracts the file's base. File-level annotations stay package-wide with the existing
`B0014` agreement rule; `B0012` (one alias bound two ways across files) is
no longer an error, because aliases are per file (#8690).

### 4.2 Symbol identity

Every declaration has a **`DefPath`**: the declaring package plus a path
inside it (`Std.Collections::List`, `Money::Amount::add`,
`Money::Amount::$impl(Show)::show`, a union case
`Shapes::Shape::Circle`). The DefPath is stable across compilations and is
what an interface artifact records. Within one compilation each DefPath is
interned to a dense **`SymbolId`**; every later stage refers to declarations
only by `SymbolId`. Locals, parameters and pattern bindings get a
**`LocalId`**, dense within their function. `TypeId` (today a per-compilation
counter, which let one package registered from two sources get two ids,
36d2734) is replaced by `SymbolId`.

The rendered DefPath joins the package and the path with `::`. A type is
`Pkg::Name`. An extern type bound to a host type is `extern::<host name>`
(`extern::System.Collections.Generic.List`1`), so every extern type naming
one host type is one declaration wherever it is written. A declaration with
no package (the checker's flat entry point) has no DefPath and a fresh id.
A dot-named function `func Type.m` is `Pkg::Type::m!fn(..)`: the mark keeps it
apart from a method `m` that `Type` declares in its own body, and is always
there (D1563).

### 4.3 Visibility rules

A bare name in file F of package P resolves, in order, to:

1. a local, parameter or pattern binding in scope;
2. a declaration of P (any file of P);
3. a name F imports: every `pub` name of a package F imports whole, or a name
   F imports selectively (a listed union or enum brings its cases, as
   today), under its rename if it has one;
4. the prelude (`Option`, `Result` and their cases).

Two candidates at the same step are **T0123**. A name found nowhere is
**T0020** (T0010 in type position), with the existing hint when a loaded
package declares it.

A qualified name `Q.x` resolves when `Q` is an alias F declares, or the full
path of a package F imports in any form, or `P` itself. A package F does not
import cannot be named, even when an imported package imports it.

**Change to D141.** Today a whole import makes visible, bare, every name of
each package the imported package itself imports whole, and a qualified name
may name any package reachable through imports. Both are removed. The
kernel/host idiom that relied on them (`Std.Collections` re-exporting
`Std.CollectionsHost`'s `List` and `newList`) uses the existing re-export,
`pub use` (language reference §9.3), which makes the re-exported names part
of the facade's own surface. The migration (adding `pub use` to facades,
adding imports to files that leaned on transitive reach) is mechanical and is
done in the compiler, stdlib and ecosystem sources before the rule is
switched on (§12.2).

Visibility of the declaration itself (`pub`, `internal`, package-private) is
checked at the same time, so **T0097** comes from the resolver for every
position (call, value, type, pattern head, constructor, method receiver)
without per-position code.

### 4.4 The resolver

`Lyric.Resolve` runs after the syntactic expansions (cfg erasure, build
defines, wire expansion, plugin expansion, stubbable synthesis, interface
default methods) and before type checking. Its input is the package's parsed
files plus the symbol tables of its dependencies (from their interfaces,
§9). Its output, `ResolvedPackage`, maps every name occurrence (by `NodeId`,
§6.1) to a `SymbolId`, a `LocalId`, or a deferred member name to be resolved
by the checker against a type (§4.5). It emits every name diagnostic
(T0010, T0020, T0097, T0123, T0148) and nothing after it emits one.

Rules that make it a single authority:

- **No unfiltered lookup.** The only lookup function takes the file's scope;
  there is no "find any symbol named x" entry point, so no later pass can
  reach a declaration the file cannot see.
- **No empty origin.** Every symbol has a declaring package; the flat
  `checkWithImports` shim and the LSP's `ImportedPackage(name = "")`
  flattening are removed. The LSP builds the same `ResolvedPackage` as
  `lyric build`.
- **`AliasRewriter` and `TypeAliasResolve` are folded in.** Aliases and
  `import ... as` are scope entries, not rewrites.
- **Specialisations and expansions are resolved in their own scope.** A
  generic body from another package arrives already resolved (§9.4); a
  declaration expansion (derive, weave) is resolved in the scope of the
  package that receives it, with the names the expansion introduces bound to
  the `SymbolId`s the generator chose, never by text.

### 4.5 Member resolution

`x.m(...)` and `x.f` cannot be resolved before the type of `x` is known, so
the resolver leaves them to the checker, which resolves them against the
receiver type only: the type's fields, its methods (`func T.m` and methods in
the type body), impl methods of interfaces the type implements, and UFCS
functions **visible in the file** whose first parameter accepts the receiver.
Nothing else is searched. In particular the shortcut that accepts a method
call on a union receiver when *any* loaded package has a function of that
name (`anyFunctionNamed`, `typechecker_exprs.l:4985`) is removed, and a
member that is not found is **T0113** on every receiver type (§5.3).

## 5. Types and the error discipline

### 5.1 The checker's types

The checker's internal `Type` keeps its shape with three changes:

- `TyUser(id: TypeId, ...)` becomes `TyNamed(sym: SymbolId, args)`.
- `TyVar(name)` is split into `TyParam(owner: SymbolId, index)`, a rigid
  generic parameter that equals only itself, and `TyInfer(id)`, an inference
  variable that exists only while one call or one binding is being solved.
- `TyError` carries the diagnostic that caused it: `TyError(diag: DiagId)`.

`typeEquiv` treats neither `TyParam` nor `TyInfer` as a wildcard. `TyError`
still suppresses cascades (a node whose input is an error does not report a
second error), but it can only be constructed with a recorded diagnostic.

### 5.2 Inference variables

Generic calls solve their type arguments from argument types and the
expected type. An unsolved inference variable at the end of solving is
**T0224** (`cannot infer type argument T of f; write f[...]`), never a
default. This replaces the monomorphizer's defaulting of unbound parameters
to `Object` (`mono.l:3508`), which produced `View[Object]` (afe3b73).

### 5.3 No silent acceptance

- **Imported signatures are checked fatally.** A dependency's interface is
  already checked (§9), so resolving it can only fail if the interface is
  corrupt or a dependency is missing; both are errors (**T0211**, naming the
  dependency and the unresolvable DefPath). The scratch `importedDiag` and
  `implDiag` lists are deleted.
- **Unknown members are errors on every receiver.** Extern types resolve
  members from host metadata at check time (`Msil.MetadataReader`,
  `Jvm.AutoFfi`, already used by auto-FFI); an extern member that metadata
  does not have is T0113. `isUniversalMethodName` is replaced by real
  declarations of the universal methods (`toString`, `equals`, `hash`) on
  the types that have them.
- **Polymorphic builtins get real signatures.** `println`, `toString`,
  `format1`-`format4` and the others are typed as generic functions over a
  `Show` (or `Any`) bound instead of taking `TyError` parameters.
- **Stdlib bodies are checked fatally on every target.** The JVM's advisory
  `tcFatal = false` for bundled stdlib sources goes away with §9.6.
- **A gate before the middle end.** If the checked package contains any
  `TyError` and the diagnostic list has no error, the compiler reports
  **I0001** (internal compiler error: a `TyError` with no diagnostic, naming
  the node). This turns any remaining silent degradation into a visible
  compiler bug at once.

### 5.4 Rules that move from codegen into the checker

Several behaviours are today decided by a backend because the checker
returned `TyError` for them ("codegen owns exotic receiver behaviour",
`typechecker_exprs.l:3125`). Each gets a typing rule in the checker and the
language reference: indexing of every indexable type (records with an
`index` method, host collections through extern metadata), integer literal
range and suffix rules (#7346), mixed-width arithmetic and comparison
(#7350, #7382), and the conversions in §6.3. A shape with no rule is an
error, not a pass-through.

## 6. The typed IR (TIR)

### 6.1 Node identity

The parser gives every expression, statement and pattern a `NodeId`, and
`Lyric.Resolve` renumbers the package after the syntactic expansions so ids
are dense and unique per package, whatever generated the node. The
`*Sites` side tables are replaced by tables keyed by `NodeId` while the
checker still emits them (§13 phase 3), then by TIR itself.

### 6.2 Data model

`Lyric.Tir` is a separate set of types, not an annotated AST, so that a
TIR value cannot exist without its types:

```
record TExpr  { id: NodeId, ty: Ty, span: Span, kind: TExprKind }
union  Ty     { TPrim | TTuple | TFunc(params: List[TParamTy], ret, isAsync)
              | TArray | TSlice | TNamed(sym: SymbolId, args) | TParam(owner, index)
              | TRefined(underlying, lo, hi, hiInclusive) | TLen | TNever | TExtern(host: HostTypeRef) }
union  Callee { Direct(sym, typeArgs) | Interface(iface, method, typeArgs)
              | Indirect(fnValue: TExpr) | Extern(member: HostMemberRef) | Intrinsic(op) }
union  TExprKind {
  XLit | XLocal(LocalId) | XGlobal(sym, typeArgs) | XCall(callee, args: List[TArg])
  | XConstruct(sym, fields: List[TExpr]) | XField(recv, field: FieldRef) | XIndex(recv, idx, how: IndexKind)
  | XConvert(kind: ConvKind, inner) | XIf | XMatch(scrutinee, arms: List[TArm], exhaustive: Bool)
  | XBlock | XLambda(params, captures: List[Capture], body) | XAwait | XSpawn | XPropagate
  | XOld | XResult | XAssign(place: TPlace, op, value) | ...
}
```

`Ty` has no error and no inference case: TIR is built only from a package
that type-checked without errors. A call's arguments are in parameter order
with defaults filled in, each with its mode (`in`, `out`, `inout`) and, for
`out`/`inout`, a `TPlace`. Every implicit operation is explicit:
`ConvKind` covers numeric widening, distinct-type wrap and unwrap, range
checks, interface upcasts, boxing to a host type, slice and list
conversions, and `Option` lifting. UFCS, method syntax and operator
overloading are all `XCall` with a resolved `Callee`. Closures list their
captures with capture mode. Patterns are typed and bind `LocalId`s.

A protected type's entry (or `func`) is a callable symbol of kind `TSkEntry` whose first parameter
is the protected value, passed `in`; `t.add(n)` is a direct `XCall` of it and `Total()` an
`XConstruct`. A `TFnDecl` carries the entry's `when:` guard as `barrier: Option[TExpr]`, a `Bool`
over the receiver's fields and the entry's parameters, which the verifier checks. The TIR carries
no locks: backends lower locking and the barrier wait from the declaration (D553).

A `TPackage` also declares what a backend builds its headers from (#8894): `types`, a `TTypeDecl` per
declared type (kind, type parameters with bounds, and fields, cases and members in source order, every
written type a `Ty`), `externFuncs` and `configs`. `Lyric.Tir.Build` makes them for a package of the
build and `Lyric.Iface.typeDeclsOfIface` makes the same records from a restored package's interface. A
type's parameters are owned by the type throughout its declaration and `Self` stays the type's `Self`
parameter. The declarations are the source's, never an instance: the output of `Lyric.Tir.Mono` has
none. The MSIL backend types its declaration headers from them (D1615, D1640, D1641), the standard library's
from its source through `Lyric.Tir.Build.buildDependencyDecls`, and so are the headers of the functions it adds
itself, module values, `config` fields, wires, the validation of external `impl` members and the async pre-seed
(D1642). Its `@externTarget` stubs and the type arguments of `impl` interfaces still read the AST.

### 6.3 Who builds it

The checker builds TIR. The first step (§13 phase 3) has the checker record,
per `NodeId`, the type, the resolved callee and instantiation, the chosen
conversion and the argument order, and a builder walks the AST with those
tables to produce TIR, failing with **I0002** on any node with a missing
entry. Over the same phase the checker's inference functions are changed to
return TIR directly, and the tables are deleted. Either way TIR is the only
output of checking, and its completeness is checked, not assumed.

### 6.4 The verifier

`Lyric.Tir.Verify` checks a TIR package and reports **I0003** (pass X
produced an ill-formed node, with the node and the rule) for:

- every `Ty` closed: a `TParam` only inside its owner's generic scope, and
  none at all after monomorphisation on a target that monomorphises;
- every call's argument types equal to its callee's parameter types under
  its instantiation, exactly (conversions are explicit);
- every `SymbolId` defined in the package or a loaded interface, every
  `LocalId` defined before use and owned by one function or captured;
- branch and match arm types equal to the node's type; `XAssign` to a
  mutable place; `NodeId`s unique.

It runs after building and after every TIR pass in CI, in every self-test,
and under `lyric build --verify-ir`. It is the property that turns "a
backend found the wrong type at runtime" into "this pass produced an
ill-typed node", reported at the pass.

## 7. The middle end

### 7.1 Expansion moves before body checking

Passes that generate declarations run on AST before the bodies are checked,
so everything they generate is checked like code the user wrote:

- **Syntactic** (unchanged, before resolve): cfg erasure, build defines,
  wire expansion, plugin expansion, stubbable synthesis, interface default
  methods.
- **Declaration expansion** (new placement, after signatures are resolved,
  before bodies are checked): derives and aspect weaving. Both need resolved
  signatures (field types for derives, signatures for `matches:` and
  B′-mode shapes) but not checked bodies. The weaver generates the wrapper
  and the renamed target as AST items with resolved names; their bodies,
  including advice bodies and composed contracts, are checked in the
  receiving package. `synSpan()` goes away: a generated node's span is the
  span of the declaration that caused it (the aspect clause or the
  `@derive`), which is also the right place for its diagnostics.

### 7.2 TIR passes

Each pass maps TIR to TIR and is verified after it runs:

| Pass | Today | On TIR |
|---|---|---|
| Contract elaboration | AST rewrite after check | generates contract entry points and call-site checks (§10.2) |
| `?` propagation | AST rewrite | `XPropagate` lowered to a match and early return |
| Desugars driven by side tables (covariant conversion, distinct ops, record and array lowering, overflow, range checks, format builtins) | AST rewrites keyed by span | mostly gone: the checker emits the explicit node (`XConvert`, `XCall(Intrinsic)`); what remains is a typed lowering |
| Monomorphisation | 10.6k lines with its own inference | substitutes `TParam` in typed trees using the instantiations on call nodes; no inference |
| Await hoisting | AST rewrite, last | TIR pass, last |

`recheckSpecs` and the `__lyric_origin_imports` annotation (30e5c51) are
deleted: specialised bodies are typed by substitution and resolved before
they arrive.

### 7.3 Generic strategy per target

Which generics are monomorphised is a target policy passed to the mono pass,
not a property of the IR: native monomorphises everything, MSIL keeps
reified in-bundle generics (docs/43) and monomorphises the rest, the JVM
erases with explicit `XConvert(Unerase)` nodes inserted by a JVM-specific
TIR pass, so every `checkcast` the JVM backend emits is decided from a type,
not from `scrutineeGenericArgs`-style inference.

## 8. Backends

A backend lowers TIR. It may not look up a name, infer a type, or decide an
overload; the information is on the node. Concretely:

- The `lowerExpr*`, `infer*` and hint functions (`inferCallReturnTypePB`,
  `collExpect`, `joinBranchResultType`, `erasedSlotJvmType` and their kin)
  are deleted, not adapted; types come from `TExpr.ty`.
- The backends' own import rules and bundle-wide fallbacks
  (`findBareImportedFqnMsil`, `findBundleFqnByName`, `ctorClassForBundle`,
  `typeFqnCandidates`) are deleted; callees are `SymbolId`s mapped through
  the linkage table (§9.5).
- A backend error is a target limit with a target diagnostic code, never a
  panic. A panic in a backend on verified TIR is a compiler bug (I0004) with
  the node id.

The backends are ported one at a time (§13 phase 4). The order is native,
then JVM, then MSIL: native is the newest and already monomorphises, the JVM
verifier catches mistakes MSIL silently miscompiles, and MSIL is last
because it is the target the compiler itself runs on, so stage 2 of the
bootstrap (§12) exercises it on the whole compiler.

## 9. Package interfaces

### 9.1 What replaces contract metadata

A built package carries a **package interface**: the checked, resolved
surface of the package, the way a `.swiftmodule`, an OCaml `.cmi` or Kotlin
metadata is. A consumer loads it straight into its symbol table and TIR;
nothing is synthesised as source, parsed or checked again. This replaces
`Lyric.ContractMeta`, `Lyric.ContractMetaEmit`, `Lyric.RestoredPackages`'
synthesis, `checkContractSurface` and its whitelist, and
`stdlibSourcesFromCompiledBundle`.

### 9.2 Contents

- Header: format version, package name, the package's own `[package].version`
  (format 16, D1573), the interfaces it was built against
  (package, version, interface hash), the package's verification level and
  file-level annotations that affect consumers (`@pure`/`@io`), the build's
  target set.
- Declarations, by DefPath: kind, visibility, generic parameters with bounds
  and `where` clauses, and full types (`Ty` with DefPath references). Records
  and exposed records with fields and defaults; unions and enums with cases;
  distinct types with their underlying type **and range**; interfaces with
  members, contracts and default methods; protected types with entries and
  barriers; type invariants; `pub val`s with type (and value when it is a
  constant); `pub use` re-exports as references to the original DefPath.
- Functions: signature, parameter modes, defaults as TIR expressions (shipped for functions and methods, D460: literals, names, calls, constructions, conversions, lists and tuples; another shape is not carried and the consumer counts the call),
  contracts as TIR expressions (§10), per-function verification level, proof
  status (§10.3), `@axiom`, `@pure`, async.
- Bodies: as TIR, **after** contract elaboration's declaration step, for
  generic functions, `@inline_template` and B′-mode aspect templates, and
  hidden exports (§9.4).
- Opaque types: the Lyric-visible part says only that the type exists with
  its generic parameters. Layout a backend needs (size and fields of a
  by-value opaque record on native) is in the target section (§9.5), which
  the resolver and checker never read.
  A generic (reifiable) opaque type also needs its field layout, for a
  consumer that specialises it; format 15 records it (D1565).

### 9.3 Producer validation

A library build validates its own interface before writing it:

- A `pub` (or `internal`) signature may name only types at least as visible
  (**T0212**, #7214).
- Anything a carried body, default or contract references is `pub`, or a
  hidden export (§9.4), or is reported (**T0213**).
- The interface is written, read back, and compared with the in-memory one;
  a difference is I0005. This round trip is what makes "the consumer sees
  exactly what the library's checker saw" a tested property.

### 9.4 Hidden exports

A private declaration that a carried body, default or contract reaches is a
**hidden export**: it is in the interface with its DefPath and (for bodies)
its TIR, it can be referenced from carried TIR by `SymbolId`, and the
resolver never binds a name in consumer source to it. Private records, unions, enums, distinct and opaque types a carried body, clause or default names are hidden exports too (D1602). A non-generic hidden
export is called in place, in the library's binary, through its linkage name
(emitted public at the ABI level and marked hidden: a `[LyricHidden]`
attribute on MSIL, the `ACC_SYNTHETIC` flag on the JVM, hidden visibility
for a native shared object). A generic one is specialised in the consumer
like a `pub` generic. This replaces the copying of private generic helpers
under package-unique names (#8427, `generic_carry.l`, deleted in D1543: the contract metadata no longer carries generic bodies).

### 9.5 Linkage table

Per target, the interface maps each exported and hidden-exported DefPath to
its emitted name: the CLR type and member (with signature blob shape) for
MSIL, the JVM class, member and descriptor, the native symbol and ABI
layout. A consumer's backend reads names from here and never reconstructs a
mangled name or owner class. This removes the JVM class-owner class of bugs
(#7652, #7357, #6338) at the source.

Format 13 (D1544) records the tables as `Iface.linkage`: one table per target
(`dotnet`, `jvm`, `native`), each a list of `{key, kind, owner, name, shape,
flags}` where `key` is a declaration's DefPath key or, for an instance
`Tir.Mono` made, its instance key; `owner`/`name`/`shape` are the CLR type,
member and signature text, the JVM class, member and descriptor, or the native
symbol and ABI tag; `flags` marks a hidden export, an instance and an instance
of a layout-sensitive type. The `layoutSensitive` attribute of a generic type
declaration (D1525) is in the declaration, not the table. A backend appends
its table after emission (`Lyric.IfaceBuild.withLinkageBytes`); a consumer reads
it with `lookupLink`.

### 9.6 Encoding, embedding and the stdlib

- Encoding: a canonical, deterministic binary format defined in
  `Lyric.Iface` (tagged records, LEB128 integers, one string table), with
  `lyric interface dump <dll|jar|lyri>` printing it as text. Deterministic
  bytes keep the bootstrap's reproducibility check meaningful.
- Embedding: a `Lyric.Interface.<Pkg>` manifest resource in a DLL, a
  `META-INF/lyric/<Pkg>.lyri` entry in a JAR, and a `<Pkg>.lyri` file next to
  a native library.
- Interface hash: a hash of the canonical bytes. A dependent package is
  rebuilt only when an interface it consumes changes; a body change to a
  non-generic function does not change it.
- The stdlib is consumed through its interfaces on every target. User builds
  stop compiling stdlib sources (the JVM bundler copies the prebuilt stdlib
  classes it needs instead), which removes the advisory stdlib check.

## 10. Contracts across packages

### 10.1 Contracts as data

A function's `requires:` and `ensures:`, a type's invariant and a range
subtype's bounds are TIR expressions in the interface. A contract may
reference parameters, `result`, `old(...)`, and `@pure` functions; a private
pure helper it uses becomes a hidden export (§9.4). This one representation
serves the runtime checks (§10.2), the verifier (§10.3) and generic
specialisation.

### 10.2 Runtime checks: caller blame, callee reference

Each function with a `requires:` or with parameters of a type that has an
invariant is emitted with three entry points:

- `__lyric_pre_<f>(args, site)`: evaluates the precondition and parameter
  invariants in the callee's package (so private helpers are reachable) and,
  on failure, raises `PreconditionViolated` with **the caller's call site**
  and **the callee's clause and its declaration site**, for example
  `precondition of Money.withdraw violated at app/main.l:42:7: requires
  amount <= balance (declared at money/account.l:18:3)`;
- `__lyric_body_<f>(args)`: the body with its postcondition and return-side
  invariant checks, which stay callee-side (a violated `ensures:` is the
  callee's fault and names the callee);
- `<f>`: the public, checked entry that host code (C#, Java, C), function
  values and interface dispatch use. It calls the pre-check with an
  "indirect call" site and then the body.

A direct Lyric call, in the same or another package, calls
`__lyric_pre_<f>` with its own site and then `__lyric_body_<f>`. A call
through an interface checks the interface method's precondition with the
caller's site; the clauses an implementation adds (language reference
§6.1.1 makes them additive) are checked by the implementation's checked
entry, which dispatch reaches, and report the dispatch as the site. A
generic function's specialisation in the consumer gets its pre-check
specialised from the interface's TIR. Construction-time invariant checks
keep their existing form (`__lyric_checked_<Type>` in the declaring
package) and gain the same site argument; the gaps language reference §6.2
lists (generic specialisations in another package, restored packages,
code synthesised after type checking) close because every one of those
paths now goes through TIR and the interface. docs/08 §9's rule that
public-boundary checks are never elided stays.

Status (D1600): between the packages of one build, a direct call of a `pub`
top-level function with `requires:` binds its arguments, calls
`__lyric_pre_<f>` with the caller's site and then `__lyric_body_<f>`; the
function itself keeps its check for calls within its package, through
interfaces and function values. The message is the clause's text plus
`, declared at <package>/<file>:<line> (called at <package>/<file>:<line>:<column>)`
(D1604). A function with `inout` parameters is checked the same way: the precondition entry takes them by value,
and the call is rewritten only when the argument is a place that can be read for the check without effect (a local,
global or field chain, indexed at most by a literal or local) and no later argument runs code; otherwise the callee's own
check applies. An `out` parameter is left out of the precondition entry, its place meeting the same rule; a
function whose `requires:` mentions an `out` parameter is not expanded. An `async` function is checked at the call too: the precondition entry is synchronous and runs before the
body's task is awaited; a `spawn` of one keeps the callee's own check, and async generators are not expanded.
A construction of a type with invariants in the packages of one build passes its site to a second checker, `__lyric_sitechecked_<Type>` (D1665), so the message ends `(constructed at <package>/<file>:<line>:<column>)`; a library already compiled reports the clause alone. A method of a `pub` record, generic or not, with a `self` receiver is split the same way (the entries are hidden
from the package interface). A call of another package's interface method on a value of the interface type is checked the same way, against the interface's own `requires:` (`__lyric_ipre_<n>_<Interface>_<method>`, where `<n>` is the interface name's length, D1666); the implementation's checked entry still runs its own and the inherited clauses. A `Self` parameter is typed as the interface and a bare sibling call is the call on the receiver (D1699). Clauses that call a non-`@pure` sibling, and clauses with a bare sibling call beside a binding of a member's name (in a lambda, a quantifier, a `match` arm or a block), keep the callee check alone. A call into a built library, the standard library included, is checked at the caller from format 19 on (D1687); a generic function of a built library has its generic precondition entry called with the call's type arguments and is then called itself, which keeps the public boundary's checks (its clauses are evaluated twice); its clause texts in the interface carry the declaration site; a generic whose entry a consumer cannot specialise stays callee-checked; record methods and by-reference arguments of a built library keep the callee check. Restored libraries' remaining cases and `impl` methods are tracked in
#10393; protected-type members keep the callee's own check, since their state can only be read under the lock.

docs/08 §6.1's premise order is unchanged; only who evaluates the
precondition premise, and therefore what the failure reports, changes. The
§6.1 Bug table gains the call site and clause site in the message.

#### 10.2.1 `impl` method calls and the remaining interface shapes (D1699, partly implemented)

A direct cross-package call of an `impl` method on a value of the implementing type checks the interface's clauses
through the interface's entry (the receiver converted to the interface), then the clauses the `impl` adds through an
entry of their own, then calls the method unchanged. Each failure names the caller's site and the declaring item.

A call on an interface-typed value checks the interface's clauses only; an `impl`'s added clauses stay
callee-checked, since the caller cannot know the implementation.

The interface entry is extended to `Self` parameters (typed as the interface) and bare sibling calls (rewritten
to calls on the receiver), and to generic interfaces and method type parameters (a generic entry), all
implemented. Protected-type members stay callee-checked: a clause that reads protected state must
run under the lock and its barriers.

Direct `impl` calls check both. The typed IR lowers such a call as a call through the interface on the converted
receiver when the interface is in the `impl`'s package (`rewriteIfaceCall`), and as a direct call otherwise
(`rewriteImplCall`, both in `Lyric.Tir.Callsite`). The clauses an `impl` adds have an entry of their own,
`__lyric_mpre_<Iface>_<Type>_<method>` (`implPreDecls` in `Lyric.CallsiteExpand`), a function over the record in
which a bare field name or sibling call is written through the receiver. Generic `impl`s, `impl`s from a built
library, an `impl` for a record of another file and an added clause that binds a member's name (in a lambda, a
quantifier, a `match` arm or a block) stay callee-checked.

A generic interface, or a method with type parameters, has a generic entry over the interface's parameters and then
the method's, with both `where` clauses; the caller instantiates it with the interface's arguments and the method's.
Interfaces with value parameters, and the generic interface entries of built libraries, are not called.

### 10.3 Static checks

The verifier loads imported functions' contracts from interfaces and
applies the call rule of docs/08 §10.4 to them: the precondition is a goal at
the call site, the postcondition is assumed after it. The interface records
each function's verification level and **proof status**: `Proven` (its
package was verified with `lyric prove`, and the interface records the
verifier version and goal hash), `RuntimeChecked`, or `Axiom`. The existing
rule that a `@proof_required` caller may call only `@proof_required` or
`@axiom` code is enforced per function from the interface, replacing the
package-level proxy in V0001/V0002 (`modechecker_check.l:177`). Assuming the
postcondition of a `RuntimeChecked` callee is sound for partial correctness,
because execution cannot continue past a violated `ensures:`; whether to
allow it for `@proof_required` callers was open (§15, Q-TIR-002) and is resolved conservative (D1216).  The
verifier implements that answer (D1181): such a caller assumes an
imported callee's `ensures:` only when the callee is `Proven` or `@axiom`, and
every precondition is a goal at the call.

A call site whose precondition the verifier discharges records that fact;
using it to drop the runtime pre-check in a `@proof_required` package is a
later optimisation (§15, Q-TIR-003), not part of this plan.

Status: imported functions' contracts are applied (#10383). A call the verifier cannot apply is V0033, never
dropped. Imported records, including generic ones, records with invariants over their own fields and the methods
of records read from an interface are modelled (D1631, D1660, D1664).

### 10.4 Why not plugins

The suggestion that a library's own code could be called to verify uses of
it was assessed against the plugin mechanism (docs/69):

- Static proof needs the precondition and postcondition as formulas in the
  caller's SMT context. A plugin can either return the formula (which is
  shipping it as data, produced by untrusted code) or decide the obligation
  itself, which makes every such proof as strong as a third-party `@axiom`
  and unauditable by docs/17.
- Type checking and specialisation need signatures and bodies before any
  code runs; plugin boundary types exclude generic, opaque, range and
  interface types.
- A query per call site over a pipe costs 0.1 to 1.4 ms (D231), process
  start is per dependency, and trusted in-process mode is unavailable in the
  AOT `lyric` binary.
- Build output would depend on plugin behaviour, versions and I/O, which the
  bootstrap's byte-compare cannot allow, and a JVM or native library would
  need a payload the build host can run.

The runtime part of the idea is kept, as §10.2's exported pre-check entry
points: the library's own code does evaluate its precondition, in its own
package, with the caller's site. The static part is better served by
contracts as data. Library-specific static checks (SQL strings, protocol
misuse, usage rules) are a good fit for a future advisory `CallSiteChecker`
plugin point modelled on source generators and run under wasm; that is
outside this plan (§15, Q-TIR-005).

## 11. Testing

- **TIR verification** after every pass in CI and in every self-test (§6.4).
- **A compile-fail corpus.** `lyric-compiler/lyric/testdata/reject/` holds
  programs (single- and multi-package) that must fail with a given code, run
  by a `@test_module` that checks the codes on every target's check path.
  It starts with the repros from this review: a file using a name only a
  sibling file imports, transitive bare and qualified reach, `Some(1).frob()`
  with `frob` declared in an unimported package, `val w: Nope.Widget`, an
  unknown uppercase receiver, a `pub` signature naming a private type, an
  unsolvable type argument.
- **Cross-target agreement.** The check is target-independent, so the
  corpus asserts the same diagnostics for every target; a test that is
  accepted on one target and rejected on another fails. Until the targets'
  project builds check packages in one order, a case's `expect` line may
  list alternatives (`T0211|T0010`) for an error the targets report at
  different sites: `dependency_surface_unresolved` is reported in the
  dependency itself on dotnet and against its consumer on the JVM (D306).
- **Interface round trip** on every package the bootstrap builds (§9.3).
- **Differential runs during each backend port.** The backend's self-test
  set runs on the old and new lowering in the porting PR; the old lowering
  is deleted in the same PR once they agree.
- The existing JVM fuzzer (`jvm/fuzzer.l`) is retargeted at TIR construction
  and verification.
- **A reference interpreter over TIR as a differential oracle** for whole-program
  behaviour on every target is sketched in docs/74 (unbacked).

## 12. Bootstrap, seeds and releases

### 12.1 The constraint

The compiler is compiled by the latest released `lyric` (the seed, stage
0), and the resulting compiler rebuilds itself and the stdlib (stage 2,
`scripts/bootstrap.sh`). So the compiler's own sources may use only what
the seed accepts, and the new compiler must accept the compiler's sources.

### 12.2 Stricter rules land in two steps

Per-file imports (§4.1), the D141 change (§4.3), the error discipline (§5)
and producer validation (§9.3) all reject code the current compiler accepts.
Each lands as: first, fix every source that relies on the old behaviour
(compiler, stdlib, ecosystem libraries, examples, book snippets) in a form
the seed also accepts (adding imports and `pub use` is accepted by any
seed); then switch the rule on. Where the fix itself needs a feature the
seed lacks, a release is cut between the two steps.

A dependency the seed built is read through its interface's format: a reader accepts format 7, the seed's, and up
(#10332). Format 7 lacks only the `isGenerator` flags, and carries the parameter and field defaults a consumer places
at a call, which its contract metadata's source cannot supply for a default that is not a literal.

### 12.3 The format break

The interface format replaces contract metadata outright; the new compiler
does not read the old format. Stage 2 rebuilds the stdlib and every compiler
package from source before consuming them, so it needs no old-format
reader. If phase 5 finds a stage-2 step that reads seed-emitted metadata, a
release that writes both formats is cut first and the old writer is removed
in the next release; the reader of the old format is never added to the new
compiler. Every ecosystem library and published package is rebuilt and
republished with the format change.

Format 11 (D1187, D1217) is the only change to the interface since the replacement of the contract metadata: readers of 8 to 10 stay, a version-11 header records the verifier version of a `--prove` build, and each type declaration records its invariants (absent in 10 and older: unknown, not "none").

### 12.4 Releases along the way

A release is cut after each phase that changes accepted source or the
format (phases 2, 5 and 6), so the next phase's seed has the stricter rules
and later phases can rely on them.

## 13. Plan

Each phase lists its streams; streams in one phase can run in parallel in
separate sessions. Each stream is one PR, or a small number of large PRs,
reviewed by the review workflow.

### Phase 1: strictness on the current architecture

One PR. Cheap and independent; it stops the bleeding while the rest is built.

- Report imported signature diagnostics instead of `importedDiag`
  (T0211); delete `implDiag`.
- Remove `anyFunctionNamed` for union receivers; T0113 on every receiver
  type the checker can enumerate.
- Unknown uppercase receiver and unknown type qualifier (`Nope.Widget`) are
  errors, not a fallback to a same-named type.
- The LSP keeps import origins (no `name = ""` packages).
- T0212: a `pub` signature naming a less-visible type (#7214).
- Fix the sources that each rule rejects, in the same PR.

Shipped in D280. The I0001 gate moved to phase 3a: the current checker
produces about 11.5k `TyError`s with no diagnostic on the compiler's own
sources, mostly benign callee positions, so the gate is enforced by the TIR
builder (I0002) rather than on the current checker.

### Phase 2: resolver and symbol identity

- **2a** `FileId` in `Position`; parse each file of a package separately;
  replace the text merge with a list of parsed files (docs/19 §4 is
  rewritten); per-file import scopes.
- **2b** `DefPath`, `SymbolId`, `LocalId`; `TypeId` replaced.

  Status: `SymbolId` has replaced `TypeId`, and a type's id is its
  interned DefPath (`Pkg::Name`, or `extern::<host name>` for an extern type
  with one), so every registration of one type in a compilation has one id
  (D306). DefPaths for functions and values, whose overloads need a
  discriminator, come with 2c, which is their first consumer; `LocalId`
  comes with 3a, where TIR binds locals.
- **2c** `Lyric.Resolve` with the rules of §4.3-§4.4, D141 change, folding
  in `AliasRewriter` and `TypeAliasResolve`; the checker consumes resolutions
  and its own lookups are deleted; source migration (`pub use`, imports)
  first, rule second (§12.2).

  Status: step 1 (D309) gives `pub use P` its re-export meaning (whole
  package; recorded in contract metadata) and puts the D141 change in
  warning mode: a name reached only through a whole import that is not
  re-exported, and a qualified reference to a package reached only through
  imports' imports, are `W0033`. The stdlib facades `Std.Collections` and
  `Std.Json` re-export their hosts, and the compiler, stdlib, ecosystem and
  examples were migrated. Step 2 (D311) makes it the rule: a whole import
  reaches only what the imported package re-exports, a qualified reference
  through a package resolves only to what it re-exports, and a package the
  file does not import cannot be named; `W0033` is retired. Step 3 (D313)
  adds `Lyric.Symbols` (`SymbolId`, `DefPath` and the interner, moved out of
  the checker) and `Lyric.Resolve`: the declaration table with a DefPath for
  every declaration kind (a function's path carries its parameter types as
  written, the overload discriminator), a per-file import scope, and the
  §4.3 lookup (`resolveBare`, `resolvePath`) with the tier rule of #8709, a
  name ranked by how the file sees it. Step 4 (D314) makes the checker take
  bare-name answers from the resolver for the checked package (fixing
  #8709), keeping its scan for dependency scopes, built-ins and the
  sibling-file cases. Step 5 (D315) adds `visibleDecls` and answers "what a
  bare name can mean" from it; the unfiltered name scan is renamed
  `symTableTryFindAllNamed` and left to callers that narrow by a qualifier or
  an owner id. Step 6 (D316) takes the bare-function tier, the import hint and bare-name
  ambiguity from the resolver and deletes the checker's versions. Next: the
  Step 7 (D318) takes the single lookup and T0219 from the resolver's per-file
  scopes and deletes the checker's import-rule tables and the differential
  mode. Step 8 (D322) gives each dependency a scope built from its own imports
  as declarations and deletes the checker's scan. Step 9 (D328) makes a bare
  union case need a name the file can reach (#8722) and keeps a restored
  dependency's selective and aliased imports in their form. Step 10 (D330)
  moves what an import binds (heads, renames) into `Lyric.Resolve`; the
  `AliasRewriter` tree walk becomes its projection and stays until 2d, which
  is when backends stop reading rewritten names. Step 11 (D333) resolves
  qualified type paths through `resolvePath` and deletes the checker's owner
  scans. `TypeAliasResolve` waits for 2d (D333).
- **2d** Backends receive the resolved callee `SymbolId` per call through
  the existing `MiddleEndOptions` channel, and their name lookups
  (`findBundleFqnByName` and kin) are deleted.

  Status: step 1 (D336) records each bare or package-qualified call's resolved
  declaration (`SymbolTable.calleeSites`, a rendered DefPath keyed by
  `methodCallSiteKey`) and passes it through `MiddleEndOptions.calleeSitesOut`;
  MSIL binds such a call to it before any of its own tiers, which fixed two
  calls the tiers bound to a package-private function of another package.
  Specialised generic calls and `Type.f(x)` calls keep their site too, and
  MSIL's bundle-wide name search (`findBundleFqnByName`) is deleted. MSIL's
  bare-import search (`findBareImportedFqnMsil`) is deleted; `pkgImportAliases`
  is deleted, a copy of another package's generic reads that package's sites
  (`<package>|<key>`), and defaults mean the declaring package's names; the JVM
  binds a call to its site, scoped key or qualified key, and a default
  expression's callees are qualified where their package is checked (#8850); a
  plain function has no bare key on the JVM any more, and neither has a
  dot-named one (#8869: `Type.f(x)` binds by its site, then the file's
  import-scoped type map; only a wire factory keeps a `Wire.method` key), and a
  `Type.f` call binds the function of the package whose `Type` is in scope on
  both backends (#8878). Native binds a call to its site (`sitedSig`, D336
  item 11), and a default expression of another package binds that package's
  names without a port of the JVM's qualification (#8850). The alias table the
  passes read comes from `Lyric.Resolve.aliasTargetsFor` (D344, #8888): an alias
  of a renamed-import type now names its own package. Dot-named overloads that
  both fit by argument count are chosen by type, and all three backends lower the
  declaration the site names by its own parameter count (D345, #8893).

  What 2d leaves, and where it goes. Phase 4 (backends lowering TIR) deletes:
  the `AliasRewriter` tree walk, `TypeAliasResolve` and the backends' alias layers
  (#8894); the JVM's constructor, pattern and type import-scope maps
  (`~ctor-import~`, `~selimport~`, `importAwareRegistry`'s overlays; #8895); and
  native's name lookups for bundled stdlib units, Mono-renamed specialisations and
  synthesised calls (#8896). Two overloads with the same parameter count are
  keyed alike by the backends only in the sense #8897 described: two same-arity
  dot-named functions of one package are the duplicate name `T0001`, so it cannot
  arise (pinned by the reject corpus, #8914).

  Status (D1689): the `AliasRewriter` tree walk and `TypeAliasResolve` are
  deleted; the checker expands import heads, reports T0219 for a sibling
  file's head, in types as in expressions, and names aliases in diagnostics.

  Imports are per file everywhere the phase-2 passes read them (D346, #8690):
  plugin expansion (the checked package and its dependencies), component glue, the
  weaver's A0047 row-type check and the alias rewriter's synthesised items read the
  imports of the file a name is written in, `perFileImports` lives in
  `Lyric.Resolve`, and `B0012` is retired: an alias two files bind to different
  packages is each file's own (e2e on dotnet, the JVM and native).

  Phase 2 is complete as far as it can be without TIR; what remains moved to phase
  4, with the reason (retired since, D1702: see below). At the time the cross-file `T0148` and `T0123` stayed: the checker's
  bare-name tables hold one symbol per name, so a name two files import from
  different packages (a function, or two types called `Pt`) still resolves to one
  of them and the other file is told T0219 or T0060; narrowing the candidates to
  the file's own imports is per-file symbol selection, which the TIR resolver does
  by construction (`SymbolId`s; #8894, #8896). The alias rewriter's sibling-rename
  fallback (what turns a name only a sibling imports into T0219) cannot tell a file
  that sees the name another way without the declaration table (#8894), and the JVM
  rename maps are #8895. Phase 4 therefore retires `T0148` and `T0123` when it
  deletes those lookups.

  D1702 (#8690) retires both: a bare name means what the file that writes it
  imports, for ambiguity and for which functions it may call bare, and the
  backends lower from the checker's resolved symbol (D1689).

2a and 2b can run in parallel; 2c needs both; 2d needs 2c. Release after.

Phase 2a status: positions name their file and packages assemble from
separately parsed files (steps 1-2), and every build path compiles the
assembled package, with the text merge and its line-origin table deleted
(step 3, docs/19 §4). Step 4 gave each file its own import scope in
warning mode: the checker builds one rule per file and checks each item in
its file's scope, aliases and renames rewrite per file, and a name a file
saw only through a sibling's import was the warning `W0032`; the compiler,
stdlib, ecosystem and examples were fixed to build without it. Step 5
(D300) makes it the error `T0219`. The restrictions D300 kept (`B0012`, the
cross-file `T0148`, and `T0123` for a name two files import from different
packages) are retired (D346, D1702, #8690). Phase 2a is complete.

### Phase 3: TIR and the middle end

- **3a** the I0001 gate (moved from phase 1, D280); `Lyric.Tir` types, `Lyric.Tir.Verify`, `NodeId`s, the checker's
  per-node tables and the TIR builder (§6.3); type rules of §5 (`TyParam`,
  `TyInfer`, T0224, real builtin signatures, the §5.4 rules).

  Status (one bullet per change, appended in order; keep both sides when a rebase conflicts here):
  - extern members are typed from host metadata and the silent non-callee `TyError` census of the compiler and stdlib is 0, with `tyErrorHost`, `tyErrorGeneric` and `tyErrorUnresolved` naming what is left unchecked (D354); the same census over every ecosystem library manifest, both targets, is 0 after D355 typed config field reads, enum and union cases named through their type or package, and package-qualified extern types, and named the erased generic and unresolved ones; the `TyParam(name, owner)` / `TyInfer(id)` split is in the checker's `Type` (D329); `TyParam` is rigid in `typeEquiv` and a call's arguments are checked against the signature instantiated from the call (D331; `TyInfer` and `TyError` are still wildcards), `TyParam.owner` is the declaring function, member, type or impl block for every signature, body scope and type declaration, with every site carrying its binder, an empty owner an I0001 internal error and `TyArray.sizeVar` a `TyParam` (D337, D343), substitution by binder only (D1670, #8780), T0224 is the error for an unpinned type argument of an imported generic call and Mono's `Object` default is deleted for ordinary generics (D335), `TyError` has the `TyError(diag: DiagId)` shape with `tyErrorFor`/`tyErrorSilent` (D340; construction sites record their diagnostic file by file), the polymorphic builtins have real signatures (D334), and the I0001 gate is the always-on error (the opt-in warning W0036 in D341, the error in D385; callee and qualifier positions exempt) after the last rules of D359 (an unsolved type argument is the named hole `tyErrorOpen`, extern `.new` binds the host constructor over a same-named Lyric type, host constants, conversions and protected-type field reads are typed, a generic distinct type's constructor takes its arguments from the value, a package path a local shadows is checked as the package's, and an unresolvable package-qualified read is T0020); the unchecked kinds that remain are named and inventoried by `rg` (at D385: `tyErrorHost` 8 sites, `tyErrorGeneric` 7, `tyErrorUnresolved` 13, `tyErrorOpen` 3), so growth in them stays visible.
  - D357 types a distinct type's constructor call and D358 makes `.count` on a slice the error T0228.
  - A temporary census of silent `TyError`s (D338) found 11,654 sites, about 90% callee positions, and decided Q-TIR-001 (I0001 always stops the build; callee positions exempt until the builder).
  - D342 typed the first non-callee classes (qualified builtin calls, universal method results, `Map`/`Set` `.count`): non-callee silent sites 1,163 -> 386.
  - D351 typed `default()` against its expected type (386 -> 355); D352 added host-hierarchy assignability for extern types (the bridge's `resolveBases`) and typed extern `.new` results: 355 -> 327.
  - D360 recorded each expression's type per `NodeId` (`SymbolTable.exprTypes`) and added `Lyric.Tir.Build` with the `Type` to `Ty` conversion and the I0002 census (`LYRIC_VERIFY_IR=1`); D361 added the callee table keyed by the call's `NodeId` (`calleeByNode`, beside `calleeSites`) for calls to declared functions and a callee census; method calls and record and union-case constructors record theirs too, and the census ranks the rest; D362 records built-in functions and built-in members, collection members included, by name (`builtinByNode`); D363 covers primitive-receiver members, numeric conversions and dependency union cases, D364 marks calls through function values (`indirectByNode`) and records the `Result`/`Option` accessors and integer bitwise methods, D365 records method, interface, protected-type and extern member calls (by declaration span and `externByNode`), leaving distinct-type factories, `.copy` and a few host calls in the census; D366 is the expression builder's first slice (`buildFnBody`: literals, locals, operators, `if`, blocks and the structural statements, with an I0002 per kind it cannot build and a ranked census); D367 adds calls (`buildCall`: built-ins, function values and direct calls with arguments in parameter order and widening made explicit, from `callSigByNode`); D368 adds names that are not locals (`refByNode`: vals, consts, nullary cases and non-generic function values become `XGlobal` and `XConstruct`); D369 adds `match` and patterns (pattern types, resolved case and record symbols, and a sound exhaustiveness proof per `match`; or-, range, type-test and constant patterns stay counted); D388 adds record and union-case constructions (`ctorSigByNode`, shared argument placement, `XConstruct`); D389 adds method calls (`methodCallByNode`, `recvMode`, receiver-first `XCall` with a `Direct` or `Interface` callee); D387 adds extern member calls (`ExternIterResolver.resolveMemberSigs`, overload selection from the argument types, a `HostMemberRef` with the receiver first); D394 adds calls to generic functions from non-generic bodies (`genericArgsByNode`, substituted parameters, `Direct` with its type arguments); D395 builds the bodies of generic top-level functions (the function's own generics bound to its symbol); D396 adds annotated bindings and the implicit conversions derivable from two types (`convKindOf`: widening, `Never`, nullable lift, range check, unrefine); D397 adds record field reads (`XField` with the field's declared position); D398 adds assignments and index expressions (`TPlace`, `AssignKind`, `IndexKind`); D399 adds lambdas with their captures (`XLambda`, found while building); D540 assembles `TFnDecl`s and the declarations they reach and runs the verifier in the `LYRIC_VERIFY_IR` census (I0003 is 0 over every built stdlib test body tried); D541 lets a closed expected type settle a hole-bearing expression type and builds property reads, generic union-case constructions and explicit type-argument calls; D542 adds `lyric build --verify-ir` and the TIR census (`scripts/ci/tir-census.sh`, run by the `library-tyerr-census` CI job), which fails on any I0003 over the stdlib test programs; D543 builds qualified and static calls and `out`/`inout` arguments (stdlib test bodies built 809 -> 913 of 1165); D544 builds `val` of a pattern, `var x: T` without an initializer and `for` loops (range iterators as `XRange`) and has the checker's `val`/`for` binder record pattern types and binding nodes; D545 places a literal or constant default at a call that leaves the argument out (`ResolvedParam.dfltExpr`, parameter defaults numbered by `renumberNodeIds`); D547 places a record construction's literal or constant field defaults (the kind `a defaulted argument` is 0 over the stdlib census; a package restored from a DLL still has none, phase 4); D550 has the census print where each uncovered kind was first met; D551 records a package-qualified built-in call such as `Console.println(x)` as the built-in; the other callee routes, the instantiation, conversion and argument-order tables and the rest of the expression builder are open.
  - An unsolved union-case construction is the error T0224 like an unsolved generic call (D353 reported it as the warning W0038, D381 made it the error and retired W0038); the checker reads the contexts that already fix one (D380: a `try`'s join, tuple and list elements, `?` operand branches, nested constructor fields, explicit type-argument calls, lambda bodies and their `return`s), and `Lyric.Mono`'s `ctorFill`/`importedFill` `Object` fills in result-type inference are deleted (D382).
  - The checker reports T0224 for the unsolved type arguments of package-qualified and method calls too (D383), judges `@externTarget` generic calls (D356) and records the type arguments an expected type fixes; `Lyric.Mono`'s own T0224 backstop and `noteUnpinnedTypeArgs` are deleted (D384), an unrecorded unpinned imported call is an internal M0002, and its one remaining exemption is a function value (#8760 is closed).
  - Members of generic records, generic protected types and generic `impl`s are `TFnDecl`s too (D579, calls D580, D582, D593): the owner's parameters are the member's leading type parameters (`TParam(member symbol, i)`, `typeParams` = the owner's then its own, `ownerParamCount` of them the owner's), so a call instantiates them like any generic call; a generic protected type's fields are fields of its receiver.
  - An extern call's arguments widen as the host resolves overloads, so an integer argument to a `Float` or `Double` parameter is a `CvWiden` node (D600).
  - A value passed to a host `object`, an `Int` or `Long` narrowed to a small host integer, and a `Float` passed as `Single` are `CvBoxToHost` nodes ranked below every widening (D597).
  - A host property read is a call of its getter with the receiver first and a write a call of its setter (`HMPropertyGet`/`HMFieldGet`/`HMPropertySet`, D598).
  - A host value passed as a host supertype and a `Byte` slice passed for a host array are `CvBoxToHost` arguments too (D599).
  - A stdlib collection's `clear()` is the built-in member `List.clear`/`Map.clear`/`Set.clear` (D461).
  - The fields of an opaque type read in its own package (D592).
  - A bare field name in an `impl` method is a field of the receiver (D594).
  - A member whose body does not build is still described by its declaration, as a body-less signature, not by a call site's instantiated one (D595).
  - A function that yields is a `TFnDecl` with `isGenerator`: its `ret` is the yield type and its body is the generator's `Unit` code (D590); `s += x` on a `String` appends `toString(x)`, a bare sibling call is called on the enclosing `self`, and `default()` and `wrapping*` are builtins (D590).
  - An or-pattern's alternatives bind the first alternative's locals, `@NAME` is `TpConst`, a shorthand record field is a typed binding, and an `inout`/`out` receiver is a place argument (D591).
  - A constructor pattern names every field of its case (T0229, D480), so `TpCtor` carries exactly the sub-patterns written and the builder pads none.
  - When names reorder a call's arguments, a name read before a later call argument is bound to a temporary in source order (D481).
  - A default declared in another package is read from that package's interface (format 5 carries the declarations a default names and record field defaults), renumbered into the consumer's symbols, and converted to the parameter's type at the call (D482).
  - A generic call whose type arguments the checker left open reads them from the type its context fixes, an annotated binding settles its initializer, a `match` whose branches all leave is `Never`, and a branch or construction converts like an argument (D483).
  - A method call names the declaration the checker resolved, never a dot-named function of the same arity (D484).
  - An opaque type is constructed by its fields inside its own package (D462: the checker records the construction signature, so `SqlText(...)`, `StringBuilder(host = ...)` and `SubsegmentHandle()` build).
  - `d.value` of a distinct type builds as an unwrap, and the bare `o.isSome`/`o.isNone`/`r.isOk`/`r.isErr` as calls of the `Std.Core` functions the checker records under the member node (D463).
  - An opaque type's `var` fields stay assignable in the entry a construction notes (D464, a D462 regression the wide census found).
  - A generic record is constructed at the enclosing function's own type parameter from the field types substituted at the call's arguments, not erased (D465).
  - The standard-library census builds the `*_jvm_tests.l` programs and the wide census the JVM compiler files for `--target jvm`, and an erased generic host result (`Object`) is the instantiated type through `CvFromHost` (D466).
  - The JVM resolver answers member signatures with array, `float` and `short` results, a `String` passes for a host supertype, a slice of bytes or of host values passes for a host array, and a host call the checker settles at a supertype takes an upcast (D468).
  - A default the source-loaded stdlib declares as a bare case or a suffixed integer builds from the parameter's type (D485).
  - A binding, scrutinee or pattern the checker left open (`val o = None`, `match (None, 5)`) takes the type the checker resolved from its uses (D486).
  - A union value used at the same union with other type arguments (covariant conversion) is a `match` over its cases that rebuilds each at the target arguments, a recursive union and a host collection are one `CvCovariant` node (D524).
  - A generic record value used at other type arguments is bound once and built again at the target arguments, each field converted, a record with a `var` field staying counted (D488).
  - A value-generic parameter is read in the TIR by `XValueParam(owner, index)`, typed by the parameter's `valueTy`, verified by the `value-param` rule, and monomorphised away in phase 3c with the type parameters (D467; the owner chose a kinded TIR parameter over specialising first).
  - The builder gives a value-generic parameter `valueTy` `Int` (the type docs/01 gives it in a body) and builds a bare read of one in a function or a protected-type member as `XValueParam`; the checker already binds it as an `Int` local, so it needed no table (D469).
  - A function value passes for a host functional interface or delegate, and a Lyric record passes as an extern interface it `impl`s, as `CvBoxToHost` conversions (D470).
  - A function takes the symbol of a function of its own package, so two packages written alike do not swap the symbols of a same-named function at the same position (D1036).
  - Covariant conversions of a host collection or recursive union (D211) are typed `__lyric_cov_*` helper calls in the TIR for dotnet and native, built the way the `toString` helpers are (D1037).
  - Structural `toString` (the `__lyric_str_*` helpers of D282) is carried by the TIR as ordinary typed functions: the TIR is built from the file with its show sites passed through the helpers, which are added and checked over the same interner (D1034).
  - The structural `toString` of a generic function's instance (`showIt[T](x) = toString(x)` at a record, `Option[Int]`, `List[Int]`, a tuple): `Lyric.Tir.Mono` reports each builtin `toString` it meets at a structured type (`MonoResult.showRequests`, instance arguments read back as the generic application they stand for) and rewrites it to the renderer found by type key; `Lyric.Pipeline.pipeShowHelpersTir`, run before the passes, writes the renderers through the checker's own rules (`showHelperFor`) in the first package that can name the type, checks and builds that package again (`PackageBuild.host`), and returns the renderers' symbols (D1093). Native lowers these instances from TIR; the JVM does for record and scalar instances (instances at `Option`/`List` type arguments and tuples are separate JVM gaps).
  - An `impl` member builds the `requires:`/`ensures:` it inherits from a same-file, non-generic interface method over the interface's parameter names (bound to the member's locals for the clauses only), so a function lowered from TIR asserts them; an interface of another file or package waits for phase 5, a generic one or a clash of parameter names stays on the AST path (D1032). A contract message names an `impl` member by its target type and name (D1033). A mixed-width binary operator states the widening on the narrower operand (D1031).
  - `Exception.typeName` and the `Result`/`Option` `value` and `error` projections are built-in property reads (D471).
  - A host member's array parameter or result names its element type (the array placeholder applied to it, from the JVM descriptor and the CLR signature), so a slice passes for the host array of its own element type (D472).
  - An `@externTarget` function is a declaration with no TIR body: its placeholder source body (`= ()`) is never built (D473).
  - The census counts a body shared by several programs once (D474): `LYRIC_TIR_CENSUS_BODIES=1` prints a `TIR body` line per body and `scripts/ci/tir-census.sh` reports unique bodies and kinds, and names an area it did not run.
  - The wide census judges a `@test_module` self-test that imports compiler packages by running it under `lyric test` (D475); `func main` self-tests no gate builds stay listed as unchecked.
  - `Self` inside an `impl` member is the impl's target type (D476): a member that spells its receiver or result `Self` builds instead of recording I0002.
  - A qualified enum or nullary union case read as a value (`Lv.Trace`) is a reference the checker records, built as the case (D477), not a field read of the type name.
  - A compound assignment to a host property binds the receiver once and reads, applies the operator and writes; a write to a public host field is an `HMFieldSet` call (D478).
  - `Self` inside a record or protected type member is the owner type too (D521), not only in an `impl` member.
  - A call of a method a restored record implements dispatches on the interface that declares it (D522): the receiver is converted up and the call is an interface call; the last I0003 of the census.
  - A recursive union or a host collection used at other covariant type arguments is a `CvCovariant` conversion node (D524).
  - `forall` and `exists` build as quantifier nodes over their binder locals (D525).
  - The JVM bridge registers the interfaces of restored JARs (`META-INF/lyric/*.lyri`) so a call leaving out their defaults builds on `--target jvm` (D527); the JVM sibling check order, interface-member defaults and the native bridge stay open.
  - The FFI intrinsic calls (`nativeNullPtr`, `nativeAddrOf`, the byte accessors, callback pins, `externAsObject`) build as built-in calls (D526).
  - The self-tests census judges a `func main` self-test through `LYRIC_LOAD_COMPILER=1 lyric run` (D523), so none is left unchecked.
  - An instance call of a host method passes over a same-named static overload unless no instance overload fits (D479), so the built call agrees with the checker's result type.
  - A field read through an instance at the enclosing generic's own type parameters keeps its declared type, and so does a `for` variable over it (D492): the checker erases only the parameters that are not the function's own.
  - `TIR_CENSUS_PARTIAL=1` aggregates the builds a stopped or running wide census has kept, without building (D528).
  - A host method called on a `String` value (`a.compareTo(b)`, the JVM kernels' calls on `java.lang.String`) is an extern call with the value as receiver, found through the host metadata (D493).
- A function ending in a `while true` or `loop` with no `break` out of it, and a generator body ending in `try`, build as branches (D440).
- A record that `impl`s an extern interface converts to that interface wherever a value is converted, not only as an argument (D441).
  - A closure passed to an `extern func` callback parameter is a `CvCallback` conversion (the declared type adds the userdata slot), and one passed as the userdata pointer a `CvClosureAsPointer` (D494).
  - A list literal the checker typed as a slice, used where `array[N, T]` of the same length is expected, is an array literal with each element converted (D495).
  - An array, slice, string or list index of any integer primitive keeps its own type; a backend range checks and narrows it (D496).
  - An interface method's parameter defaults are written to the package interface, so a call through a restored interface takes them (D442).
  - The JVM bridge checks a project's packages dependencies first, so the entry package finds the defaults its siblings' interfaces carry (D443).
  - An index of a range subtype or distinct type over an integer is that integer through an explicit unwrap (D497).
  - A `Long` argument of a `Nat`-backed distinct or range type's `from` is a checked `CvLongToNat` conversion (D498).
  - A function value returning `Never` used as one with the same parameters and another result is a `CvNeverFn` conversion (D499).
  - A function body's tail the checker left open (a nullary case of a union over a value parameter, `Shape.Empty` at `Shape[N]`) takes the declared return type, so it builds (D401).
  - `@projectable` views are a declaration-expansion pass before the check (`Lyric.Projectable`, D761): `<Name>View`, `Name.toView` and `<Name>View.tryInto` are ordinary AST and both backends dropped their projection twin.
  - A host call may leave out the optional trailing parameters the metadata declares: `HostMemberRef.omitted` counts them, the verifier checks the arguments against the signature less that tail, and the package interface format is 6 (D762).
  - An `extern type` named with its type arguments in brackets (`List`1[X]`) converts to the structured host type the metadata gives (`List` with the argument `X`), so a value of it and a member's result of the class are one type (D764).
  - `b.toSlice()` on a `buffer[T]` is typed as the slice it returns, as an array's is, so the call builds (D765).
  - A call through a type to a method in the type's body (`Bag.one(b)`, D181) builds as the method call `b.one()`: the checker records its callee and shape under the call's node and the builder takes the first argument as the receiver (D763).
  - A generic host method (`Array.IndexOf<T>`, `ValueTuple.Create<T1, T2>`) keeps its candidate in the metadata resolver with its own type parameters (`EIEMArg`); the builder infers the type arguments from the call's argument types and records them in `HostMemberRef.typeArgs`, which the interface format carries (format version 7). The JVM's erased descriptors give it none (D766).
  - A static constant of a host class (`ByteT.MaxValue`, `NetCharT.MaxValue`) builds from the host metadata: a candidate whose result is an interface's unbound type variable (`IMinMaxValue<T>`) no longer hides the class's own constant, a bare `extern type` name is a static receiver, a constant written as a two-segment path or read at a wider settled type builds (at its own type, converted), and a host `Char` result is `Char` (D775).
  - `x.toString()` on a record, union, tuple or collection builds as the built-in `toString` of the value, as D282 renders it; the checker records no callee for the call (D776).
  - Every field of a `foreign record` is writable in place in the TIR symbol table, as the language reference has it (T0180 judges the write), so a bindgen record filled by assignment verifies (D778).
  - The items a project package shows the packages that import it are those of its file after its derives are expanded, so a dependency's generated `toJson`/`fromJson` are typed by the checker of an importer, on dotnet and the JVM (D777).
  - The symbol entry of a method of a generic type declared in another package numbers the method's own type parameters after the owner's, as the call's type arguments are laid out (`bx.pick(Pt(...))` where `Bx[T]` declares `pick[U]`), so the call verifies (D767, extends D579).
  - A `return` inside a lambda settles its operand from the lambda's own result type (a lambda frame records it), so `return Err(error = m)` in a lambda of a generic function builds where the checker left the operand open (D768).
  - The builder's errors name a source position (the innermost expression being built, when the message has none), and an annotation the checker spelled by package for a type the file does not import resolves without the import rule, so `match ... { case Some(WElement(_, _, props, _, _)) -> props; case _ -> newList() }` over a type of an unimported package builds (D769).
  - D769 lifted only the qualified-package reachability rule (not the whole import rule, which also decides bare names) for the checker's own annotations, so a bare name keeps the file's import scopes (D779).
  - A method call on a `Std.Core` `Result` or `Option` that names a plain function in scope resolves to that function with the receiver first, so the checker records its callee and type instead of a silent `TyError` (D785).
  - A pointer in one spelling of a C callback's userdata slot (`NativePtr[Byte]`, `NativeUserdata`) used as the other is a `CvUserdataSlot` conversion (D427).
  - A numeric conversion method of a range subtype whose result is not an implicit conversion of the underlying primitive (`toInt()` of a `UInt`-backed subtype) builds as that primitive's built-in on the unwrapped value (D428).
  - The gate (§12.2, D347): `pipeCheckFront` always numbers the nodes and builds the package as TIR after a clean check; a body the builder cannot build is the error I0002 (at the node it has no case for) and a node the verifier rejects is the error I0003 (at the function), both in every package of a build, before any backend runs. `--verify-ir` only prints the census. Q-TIR-001 is resolved for I0002 and I0003: both always stop the build. Phase 3a is complete.
  - A generic record built in a lambda whose parameter types the checker erased takes its fields from the type the node settled at, as a union case does (D408).
  - `format1` to `format4` take their arguments of any type as `println` does, so a number or `Bool` argument is built as the checker typed it (D407).
  - A call on a receiver with an open type argument is typed from the method's arguments (D742); a bare `T` argument after a container fixed `T` keeps the binding (D743); `f[3](a)` on a value-generic function records its callee (D744); `Pkg.Type.from(x)` types as the distinct factory (D745).
  - A lambda parameter whose type nothing fixes (`val f = { x -> false }` with no expected function type) is the checker error T0231 (D757, owner decision of 2026-11-22).
  - A call written through its own package's name resolves to the package's function (D749); a record sharing its name with an enum case keeps its construction (D755); `.count` on a host array local reads as its length (D756).
  - A tuple literal converts element by element and a negated `Double` literal is a `Float` literal where a `Float` is wanted (D746); a function-valued binding keeps its built type and a union case's fields convert to the node's type (D747); a package-qualified distinct factory builds (D748).
  - Host members the checker leaves unchecked build: a bitwise method on a host enum, a property written as a call and a write (compound too) to a static host property (D758); `new()` on a host struct is its zero value, `XZeroValue` of the host type (D759); a generic host overload no longer hides a member's other overloads (D760).
  - A `match` whose arms all diverge is typed `Never` (the join started at a silent `TyError`), so a `Unit` function ending in one builds (D348).
  - A bare `None` (or other expression the checker left open) in a `return` outside a lambda takes the function's declared return type, as a body's tail does (D409).
  - A package-qualified enum case (`Std.Http.GET` with `import Std.Http`) is recorded as the case, so it builds (D349).
  - `x.toString()` on a range-subtype or distinct value, for which the checker records no callee, builds as the built-in `toString` of the value (D406).
  - A call of a method a restored package's generic record implements resolves to the non-generic interface's declaration and dispatches on it; the receiver's type arguments are not the callee's owner generics (D402).
  - A union case built where the checker erased an argument's type (a lambda parameter in a generic function) and recorded no signature takes its fields from the case at the type its node settled at (D429).
  - The five self-test builds the census could not check build and are judged: the compiler bundle carries `Lyric.ContractMetaEmit`, two stale tests are fixed and the JVM-bridge tests are built for dotnet (D450).
  - `toUInt()` and `toULong()` are recorded as built-in calls by the checker, so they build (D451).
  - `typeHasUnsolved` matches `TyError(_)` rather than binding the bare name `TyError`, so it answers for its argument and builds (D455).
  - `b.withPointer(f)`, `b.withMutPointer(f)` and `w.upgrade()` are recorded as built-in calls by name, so they build as `IoBuiltin` with the receiver first (D421).
  - A call through a record's function-typed field has a recorded callee type, and inside a generic function keeps the record's parameters rather than erasing them, so it builds (D456).
  - A type-test pattern `case x is T` builds as `TpTypeTest` at the inner pattern's recorded type (D459).
  - A record, opaque or protected type's construction written through an alias or a re-exporting package (`L.Leaf(v = n)`) resolves its constructor through the resolver, so it records its callee and builds (D420).
  - A call that leaves out a defaulted argument of a restored package's callable calls the package's compiled default thunk, so it builds (D457).
  - A distinct type's constructor call `T(x)` builds as a wrap of its underlying value like `T.from(x)` (D458).
  - An `exposed record`'s construction has a recorded signature like a record's, so it builds (D452).
  - A `Nat` widens to `Long`, so `toLong()` on a `Nat`-backed subtype builds (D453).
  - A generic `opaque` or `protected` type's construction has a recorded signature with its fields at the result type's arguments, so it builds (D454).
  - A derived operator on a record (`a + b`, `r += s`, D155) builds as its fields' operator in a record built from them, with no node of its own (D422).
  - A dot-named generic function called with method syntax (a value-generic record's method) builds as a call with the receiver first; an omitted array field builds as its zero value; a sibling call in a generic `impl` builds; a range pattern bounded by a constant builds as the folded value; a shared enum case read through its package records its reference (D423).
  - A function of another package used as a value through its import alias or package path (`AL.update`, `Reg.Lib.update`) records its reference under the node like a bare name, so it builds (D424).
  - A union case constructed through an alias or a package that re-exports the declaring one (`L.Circle(r = 3)`) is found through the resolver, so it records its callee and builds (D425).
  - A list literal given where a `List[T]` is wanted builds as that `List`, and a built-in member's arguments are settled by its parameter types, so `m.add(k, newList())` builds (D426).
  - A call on a host result no `extern type` names is typed by the builder from the host's metadata (`m.entrySet().iterator()`), and a host `Object`, unapplied generic or `Object` array converts to the language's erased generic type with `CvFromHost` (D444).
  - A bare case name several enums share, read where the expected type decided the enum, builds as that enum's case (D446).
  - Static host members (`JCharacter.TYPE`, `JKeyManagerFactory.getInstance(..)`), a host call's string as `String?`, `getClass()` on a type-parameter receiver, a root-`Object` result, an untyped host array as a slice, and a host result narrowed to a declared host class are typed by the builder too, with the checker unchanged (D445).
  - The host-shape e2e covers a host string argument and an untyped array result, and the array and type-parameter-receiver rules are documented (follow-up to D445).
  - The wide census builds a library's path dependencies before it, so `lyric-access`, `lyric-ui/native`, `lyric-ui` and `lyric-unicode-dict` are judged instead of listed as unchecked builds.
  - The builder's host chain typing and the checker's host result mapping read one set of host class name predicates (D449); `erasedHostKind` has unit tests.
  - A function with a doc comment or annotations used as a value is recorded by the declaration's own span, so the builder builds it (D448); the wide census prints why a build was unchecked.
  - A restored package's `impl` members that carry a default are declared in its interface, so a call on the concrete type takes the `impl` method's own default (D447).
  - The CI census clears the libraries' untracked `bin/` outputs before the typed-IR census, so a JVM build's jar is not restored as a dotnet dependency.
  - A host member's erased `Object` result on a generic host class applied to the function's type parameters (`HashMap<K, V>.get`) is typed as the host `Object` and converted with `CvFromHost` (D431).
  - A stdlib package (`ImportedPackage.stdlib`, set by the loader from the stdlib root, never from a package name) sees the `internal` items of the other stdlib packages (`Std.Tls`'s kernel accessors); every other package sees `pub` only (D432).
  - A local bound to a host result is a host chain receiver, a `void` host member is `Unit`, and a `java.util.concurrent` result that is not a future or task is a plain host class (D434).
  - A local holding a host string is read as a `String` with `CvFromHost` (D435); the JVM environment, hash and registry kernels build: declared host locals, an erased `Object` read as `String?`, a primitive or a record, and `.length` of an untyped array local (D436).
  - `Std.HttpServer`'s `ServerSslContext.rawContext` is `@experimental pub` so `lyric-web`'s `serveTls` can call it across the project boundary D432 now enforces (D437); the builder types the untyped `Future` result of a host call such as `ExecutorService.submit` as the host class (D438).
  - A host chain whose candidates differ only in compiler-generated bridge methods binds the receiver's own class, and a `Unit` function discards the value of its last expression (D439).
  - A host call whose overloads of one arity differ in their result (`Math.round`, `Thread.join`) is typed from the overload its argument types choose, a primitive host result is typed, and the empty default of `host() ?? []` takes the type of the coalesce, so `Std.TimeHost`, the thread joins and `Std.FileHost`'s directory walks build (D416).
  - A host property or static member whose declared result is a subclass of the class the context declares (`HttpRequestMessage.Headers` read as `HttpHeaders`) is read through the upcast a host call already gets, so `Std.HttpHost`'s two header accessors build, and the dotnet kernels declare the host results they bind (D417).
  - A host `float` result is a `Float`, a member the checker has no case for on a language `String` is the host string's, and an `if`/`else` whose branches are untyped void host calls is `Unit`; the JVM wide census over the 21 ecosystem libraries has 0 I0003 (D418).
  - A slice of host `Object`s (an untyped host array result) used as the slice of a type parameter is a `CvFromHost` conversion (D430), which the verifier accepts on a slice of a host type.
  - A read of a local bound to an unchecked host result (`val v = m.computeIfAbsent(..)`) takes `CvFromHost` to the type the context wants, so the local's type and its reads agree (D433); this was the wide census's one I0003.
  - A package-qualified call in advice copied from another package's aspect template (`Resilience.sleepMs(delay)` in `Resilience.Retry`) is folded by the alias rewriter after the weave, so the B-mode specialisations of lyric-resilience's tests build (D596).
  - `.toArray()` of a slice is typed as the slice, as the documented identity, so a call on one builds and a misuse of its result is reported (D601).
  - A propagated `Err(e)` or `None` never yields: the `?` is `Never`, and a field read, a left operand, a condition and a tuple element of one build (the `?` of an `if`/`match` whose branches all fail stays counted) (D326).
  - A protected type's field initialisers are carried as the defaults of its fields, and an executable's interface is embedded too, so a construction that leaves a field out reads the default from the declaring package's interface (D615). `toString`, `hashCode` and `equals` on a host value whose class the metadata cannot locate are the root object's members, and a program the host metadata shows can never link (`new` on an abstract class, an unknown member, a field a located class lacks) is a rejection under the backend's own `J005`, `J008` or `J009`, not an unbuilt body (D616).
  - `?` of an `if`, `match` or block whose every branch fails is `Never` like `Err(e)?`, a member of a value that never exists is unreachable, a bare `None` assigned into a generic protected field takes the field's type, and a protected entry's parameter defaults are numbered (D618). A `val` of another package the reader's checker cannot type takes the type its interface recorded, and a bare case name the package declares exactly once is its own (D619). A native project build shares one store of carried defaults (D617).
  - A `for` binder, a field read, an index and an assignment target of a local whose type its uses fixed take the type the builder has for the receiver, a generic opaque type's field is read and assigned at the receiver's arguments, a yield takes the generator's declared type, a literal passed as a `List` settles its elements, and `T.default()` in a generic body is the built-in `default` at the parameter (D680).
  - A package-qualified read of a sibling package's `val` is typed from that package's interface, a numeric conversion method on a distinct or refined operand, `T.default()` bound to a local and an operator on a type parameter bounded by `Add` are typed, and an unannotated module `val` the checker cannot type is the backend's F0047 rejection (D681).
  - A call statement on a generic host class applied to concrete arguments, and the last call of a `Unit` function body, settle at the host's root object when the checker left them untyped (`d.put("a", "1")`): a discarded value needs no more (D683).
  - A call of a wire's generated factory (`W.bootstrap(provided...)`, an exposed binding's accessor `W.binding()`) is the intrinsic `IoWire(wire, member)`, typed from the wire's declaration; the interface codec carries it and the native lowering reports it unsupported until phase 5 (D684).
  - A method call on a value of a bounded type parameter is typed by the checker and recorded as a call through the bound interface's member, built as an interface call (D686).
  - An interface method with type parameters of its own, called on an interface-typed value, records a call site and builds as an interface call carrying the call's type arguments (D687).
  - A package-qualified callee under explicit type arguments (`Core.unwrapOr[Int](o, 5)`) and an alias-qualified call (`Buf.fromSlice(xs)` through `import Std.Buffer as Buf`) record the function declared at the signature's span (D688).
  - `toInt` and `toLong` of a `Nat` are the built-ins `Nat.toInt` and `Nat.toLong` (D689).
  - A plain function called by method syntax on a primitive receiver (`s.equalsCaseInsensitive(t)`, docs/01 12.1) is typed from its signature and records its callee and call site (D691).
  - A lambda whose body ends in `try` yields the value of the `try` (D690).
  - A call through a function value settles a bare `None`, a bracket literal, a tuple or a construction argument to the parameter's type, and a tuple argument settles its elements (D692).
  - The loop variable of a `for` over a host collection the checker did not type is the element type the host's iteration protocol declares (D693).
  - A method receiver the hoist recorded a closed type for (`emptyCell().tagged(await five())`) takes it (D379); a receiver typed by an argument alone stays counted.
  - A bare name of a payload-bearing case of the scrutinee's union (`case Err ->`) is the case with a wildcard per payload field (D685).
  - A `for` over a value whose type is a type parameter is the checker error T0230 (D682), so the typed IR has no loop over an unknown element type.
  - A read of a `config` block field (`Settings.port`) is a module value named `Pkg::Settings::port`, and a shared enum case written `Enum.Case` (`LogLevel.Info` of two packages' enums) is the case of the enum its node settled at; builder only (D419).
  - An open element of a bracket literal (`None` in `[Some(1), None]`) takes the literal's element type, an untyped literal of `Some`/`None` or `Ok`/`Err` is typed from its payloads, and an open left operand of `==` takes the right one's type (D377).
  - The field defaults of a generic record that mention none of its parameters are carried in its interface (D740); `Alias.Type.f(x)` resolves through an import alias and a `pub use` chain (D741).
  - The self-tests census restores `lyric-grpc`'s Maven dependencies first, so its grpc-java bodies are judged as a real JVM build judges them.
- **3b** Declaration expansion before body check: derives and the weaver
  (§7.1).

  Status: designed in D370 (one expansion step before the check; generated nodes take allocator spans mapped back to the causing declaration). Shipped: derives before the check (D390), local aspects (D391) and every aspect including library templates (D392) woven before the check, and the post-weave mono pass deleted (D393). Generated nodes take their cause's positions and a `Span.gen` number instead of an allocated offset (D1707). The weaver's `synSpan()` is deleted: a woven node takes its cause's position with column 0 until it is numbered. Left: keying the checker's span-keyed `*Sites` tables by `NodeId`.
- **3c** TIR passes: contract elaboration (declaration step only; caller
  checks come in phase 6), propagation, typed lowerings, monomorphisation on
  TIR, await hoisting.

  Status (one bullet per change, appended in order; keep both sides when a rebase conflicts here):
  - Monomorphisation on TIR (`Lyric.Tir.Mono`, D500): generic functions, members, records, protected types and unions are replaced by instances (DefPath key with the arguments in brackets) in one synthetic package, value-generic parameters become lengths, the output verifies, and `lyric build --verify-ir` prints a mono census; generic interfaces and distinct types stay counted as unresolved (the checker, the TIR builder and the dotnet and JVM backends now accept an impl of a generic interface, D860; `TPackage.impls` carries each impl block's interface and arguments for mono slice 2, and native keeps T0217 until it lands).
  - Contract elaboration on TIR, the declaration step (`Lyric.Tir.Contracts`, D502): `requires:`/`ensures:` become `assert` calls in the body with `old(..)` snapshots and the AST pass's messages (the builder records each clause's text on `TFnDecl`); invariants, range checks, loop invariants, protected entries and aspect contracts are later slices.
  - `?` lowered on TIR (`Lyric.Tir.Propagate`, D503) over a shared rewriting walker (`Lyric.Tir.Walk`): each `XPropagate` becomes a bind, a match and an early `return` of the failure rebuilt at the function's type; hoisting and nullable propagation are later slices.
  - Await hoisting on TIR, the last middle-end pass (`Lyric.Tir.AwaitHoist`, D504): every operand up to and including an awaiting one is bound to a fresh local ahead of the statement so each `await` evaluates on an empty stack; conditional parts keep their preludes inside them and a `while` condition with an `await` becomes a `loop`.
  - Type invariants on TIR, constructions (D505): the builder wraps each construction of a type that declares `invariant:` in a direct call of the type's synthesized `__lyric_checked_T`, as the AST pass does (record, opaque type, `.copy`, generic records); the public-boundary and `inout` re-checks and protected-type invariants are the next slices.
  - Public-boundary invariant checks on TIR (D507): a `pub` function's `in`/`inout` parameters of another package's invariant type are checked on entry and its `inout`/`out` parameters and result at every exit through the types' `__lyric_checked_T`, ungated by the contracts switch; methods, generic types and protected-type invariants are the next slices.
  - Record `==`/`!=` on TIR, array and Float leaves (D506): an array leaf is compared element by element in a loop (D167) and a Float/Double leaf with the NaN rule (D172); records holding a tuple or union that holds an array still keep one `IoEq`.
  - `ULong.toLong`/`toDouble`/`toFloat` on TIR (`Lyric.Tir.Unsigned`, D508): one general same-width signed/unsigned reinterpretation `ConvKind` (`CvReinterpret`) with its Verify rule and native lowering, and D278's checked and corrected blocks over it.
  - Protected-type invariants on TIR (D509): each member carries its type's `invariant:` clauses, built in the member's scope with node ids of their own and asserted at every exit by `Lyric.Tir.Contracts`, ungated; protected-type invariant clauses are now numbered by `renumberNodeIds`.
  - Loop invariants on TIR (`Lyric.Tir.Loops`, D510): each `invariant:` clause is asserted at the head of every iteration and after a loop that ends normally, not after a `break` (a `while` becomes a `loop` with the exit check in its guard, a `for` uses a break flag); `TsInvariant` carries its text and `Lyric.Tir.Walk` gains a statement hook.
  - Public invariant boundary for methods and `impl` members (D512): a method of a `pub` record and every `impl` member take D507's entry and exit checks on TIR, as on the AST path.
  - Module-level values (D1035): `TPackage.vals` lists each single-name `val` as a `TModuleVal` (symbol, type, `pub`, a typed initialiser built where no function is), so a backend lowers the initialisers from TIR instead of the AST; propagate, loops, await hoisting, unsigned, erase, contracts and `Tir.Mono` rewrite an initialiser as a parameterless function body, the verifier checks it against the value's type, and a destructuring `val` or an initialiser that does not build is counted as uncovered.
  - A `for` over an async generator (D1038): the iterable is the direct call of a function whose signature says `isGenerator` (`TSig.isGenerator`, `IfDFunc.isGenerator`, interface format 8), typed by the yielded type; the verifier accepts such a call only as a `for` iterable and requires a number-typed iterable to be one. No new node or type: `Stream[T]` is the path if generators become values.
  - Default thunks (D1096): the `__lyric_default__...` functions of a public callable's parameter defaults are added to the source the TIR is built from (`pipeTirSourceWithThunks`), so they are ordinary typed functions of the TIR on every target that compiles them.
  - MSIL and standard library generics (D1094, D1095): `Pipeline.pipeBundledPackageTir` builds the TIR of a bundled package that is not a user package (native's `bundledTirOf` calls it); the MSIL bridge adds the generic functions of the imported standard library packages to the bundle as dependency-only builds, so a call of `mapKeys` is instantiated like a user generic, in the build's first package; `TFnDecl.externTarget` carries an `@externTarget` function's target string for a backend that emits it as a stub.
  - Extern stubs (D1097): `TFnDecl.externHint` (`static`, `instance` or empty) joins `externTarget`, so a backend has the target, the hint and the Lyric parameter and result types of a body-less `@externTarget` function.
  - JVM instances at array types (D1150): `astTypeKey` spells `array[N,T]` as Mono's `ArrV<N>_<T>`, so the instance is found under the AST lowering's name.
  - Mono copies stored arrays (D1152): a value typed as a type parameter that an instance binds to an array and that reads a local, field or element is wrapped in `XArrayCopy` where it is stored, assigned, put in a record or returned, as the AST path's re-check of the specialisation did.
  - JVM instances at extern types (D1098): a unit's keys name an extern type argument by its alias (`aliasExternArgs`), so `astInstanceName` reads the instance as the AST lowering names it.
  - Mono slice 2 (D513): the monomorphiser instantiates generic interfaces (a call through one names the interface's instance and its method entry, no interface argument is left), keeps the impls of non-generic targets with their interface mapped, and instantiates each `impl[T]` block at every instance of its target, over `TPackage.impls`.
  - Mono (D514): an `impl[T]` member with type parameters of its own is instantiated at its call and is no longer counted as unresolved; only a generic impl whose target is not a named generic type remains.
  - JVM instances at qualified types (D1151): `TirFnName.altName` is the instance name with each type of another package keyed as `<last package segment>_<type>`, the way the AST path names an instance at a type the source writes qualified; the lowering looks up both.
  - JVM generics of one name in two packages (D1153): a function of the unit's package outranks another package's instance of the same AST name, in the seam and in the callee table, so each package lowers its own.
  - Unchecked host values (D1155): the builder gives an operand or receiver the checker left unchecked (a host `String` result) the type its use demands (`??`: `T?` with the default's type; `+`: `String`; a `String` built-in member: `String`), with the conversions a checker-typed host call has.
  - Mono copies array elements of tuple and list literals (D1157): a literal's elements of a parameter type that is an array at the instance take the D1152 copy.
  - JVM calls of another package's generic (D1210): a TIR call of an instance looks the AST specialisation up in the calling package first (the AST emits it there; D1001 places the TIR instance in the declaring package). The JVM impl of an interface of its own file lowers from TIR with the inherited clauses (D1159).
  - Carried generic bodies (D1211, D1213): `Tir.Mono.monoBundleCarried` takes a provider of a generic function's carried body (docs/70 section 9.4, D1175) for a callee the bundle does not declare, asked once per generic; the instance lives in the package that first calls it. The provider over the registered interfaces is `Pipeline.pipeCarriedProvider` (D1232): a body that reaches a private function nothing emits yet is held back, and `--verify-ir` prints `mono carried census` (generics specialised from a carried body, held back). The backends' adoption of it, and the deletion of `generic_carry.l`, wait for their hidden exports and for emission from `instancesByPackage`.
  - `toLong()` on a range subtype over `ULong` (D1279): the builder emits `ULong.toLongBits` for the method called directly on the refined or distinct receiver, `Tir.Unsigned` reads it as the 64-bit reinterpretation and makes every other `ULong.toLong`, the explicit `.value` form included, the checked block, as the AST path has it.
  - Range-typed arithmetic (D1281): `+ - * / %` and negation on a range-typed operand are typed as the underlying type, so the existing `CvRangeCheck` applies where the result is assigned, returned or passed (`c = c + 1` in `0 ..= 3` panics on the fourth increment, on native too); an unannotated `val d = c + n` holds the underlying type.
  - JVM copy matching (D1257): the lowering takes an AST specialisation copy's TIR body from the instance whose type arguments the copy's name abbreviates (`astNameAdmits`), prefers the whole-path spelling and a lowered descriptor that agrees, and lowers a function of another package used as a value as a function reference; `examples/ui-customers` `Customers.App` 2 -> 63 of 107 lowered from TIR. Copies of two types of one short name stay on the AST path until the copy's name carries the whole-path key.
  - Whole-path copy names (D1280, #9879): `Lyric.Mono` names an AST specialisation copy by the whole package path of each type argument the checker resolved (`unbox__Same_A_Logic_Msg`), so two types of one short name never share a copy; the JVM lowering matches a copy by that name first (`astNameAdmits` stays for calls the checker recorded no closed arguments for); `Customers.App` 62 -> 106 of 107 lowered.
  - JVM census, `ui-customers` (D1282): the JVM lowering links and matches a copy carrying the `__in__<Package>` alias, and `Lyric.Mono` drops the expected types of a body's origin before it rewrites each specialisation of a generic (they are keyed by source span, which every specialisation shares); no fallback is left in `Customers.*`, `Ui.*` or `Forms.*`.
  - Generic members under functions-only (D1283): `Tir.Mono` keeps a generic method of a type or an `impl` (not only of a generic type) one generic member, so the JVM's single erased interface method has one TIR member; the lowering of the erased member is 4b's.
  - MSIL lowering (D1284): `Unit` parameters and arguments, `CvFromNever` (no materialised value) and a range-checked assignment to a local lower from TIR; they were reported as builder gaps and are lowering strings (`msil/tir_lower.l`).
  - Lambda results (D1285): a lambda's inferred result of arithmetic on a range-typed operand is not range-checked (the AST path never checks what a lambda yields); the builder retypes the body instead of inserting `CvRangeCheck`.
  - Range comparisons (D1307): a comparison of a range-typed operand reads both operands as their underlying types (no `CvRangeCheck` of the other operand into the range).
  - JVM strict by default (D1308, D1304 stage 1): `LYRIC_JVM_TIR_STRICT` is on unless `=0`; a function on the AST path is `J0010` except for the tolerated families (issues #9916-#9919; #9933 and #9934 left the set in D1347, #9931 in D1371, #9921 in D1372) and `no TIR body`. (Superseded by D1438: the switch and the tolerated families are removed and every census entry is `J0010`.)
  - Host `short` operands (D1373): an operator on an `extern java.lang.Short` or `System.Int16` result and an `Int` widens the host operand with `CvFromHost` in the builder (`Short.shortValue() + 1`).
  - Host overloads from a `Float` argument (D1374): a `Float` passed for the host's 32-bit parameter (`java.lang.Float` on the JVM, `System.Single` on .NET) ranks as an exact fit above the widening to the `double` overload (`Math.abs(x)`, `Math.round(2.6f32)`).
  - Unpinned type arguments of a same-package generic (D1380): the checker records a call of a generic of the package itself whose type argument nothing fixes, so it is T0224 as for an imported generic and not an I0002 from the builder (`unpinned_type_argument_same_package`).
  - Unpinned same-package generic calls (D1381): the checker records every call of a generic of the package itself and reports T0224 when nothing fixed it (an expected type, another argument, a written type argument or a method call on the result); `unpinned_same_package_*` in the reject corpus.
  - Host `short` results on .NET (D1390): the builder types a host call answering `System.Int16` as the host's own class, as the JVM does `java.lang.Short`, so `Int16.Parse(s) + 1` builds and lowers on dotnet (#9977).
  - Record fields read once (D1401): a package restored once for each of its packages from one assembly has each record in the symbol table twice, and `fieldsOfRecord` doubled its fields; it reads the record's one declaration (#10003), so the carried record entries are right and the verifier's `construct-arity` needs no exemption for them.
  - Floating range bounds (D1327): `TRefined` carries `loF`/`hiF` for a range over `Double` or `Float` (the integer fields stay for integer ranges), the builder reads them from the type as written (a `Float` bound rounded to binary32), interface format 12 records them (readers accept 8 to 11), and the JVM lowers the range checks over `Double` and `Float` (`dcmpl`/`dcmpg`, a NaN fails). MSIL and native do not read them yet.
  - Carried generics over generic invariant types (D1239): the consumer writes a generic construction checker `__lyric_checked_T[..]` over the type's own parameters from the clauses the interface records (D1251), `Tir.Mono` specialises it with the generic that calls it (`MCtx.paramOwner`) and places it in the consumer, so the D507 boundary checks of a carried generic over a generic invariant type run on the TIR path (D1238 held these back).
  - Interfaces (D1379): the interface records an empty, complete invariant set for an interface too, so a carried generic over one (`Ui.Host.instance` over `Outbox`) is specialised in the consumer instead of held back; `examples/ui-customers` has no MSIL fallback but the AST copies.
  - Types that declare no invariants (D1256): the interface records a complete, empty invariant set for a union, an enum and a distinct type, so a carried generic over `Box[T]` of a restored dependency is specialised in the consumer instead of held back (`Box does not record its invariants`); this was the cause of the restored-generic rows that read "0 of N have a Tir.Mono instance" in the MSIL census.
  - MSIL loop invariants (D1212): `Msil.Bridge` runs `Tir.Loops`, so the "a loop invariant" fallback is gone.
  - String `isEmpty` (D1156): `s.isEmpty` builds as `String.length == 0`, from nodes every backend already lowers.
  - Equality operands (D1158): an operand of `==`/`!=` that is a numeric conversion method call is not settled from the other side, so its node keeps the type of the value it produces.
  - Mono (D516): an upcast to an instance of a generic interface names the instance, as `Callee.Interface` does.
  - Equality (D515): `==`/`!=` on a tuple or union holding an array, in a record leaf or directly, is a match over its parts and cases on TIR; only a leaf path through a generic record keeps the single `IoEq`.
  - Verifier (D517): `CvUpcast` must name the interface its node's type is, before and after monomorphisation.
  - Contracts (D519): the TIR pass checks generic invariant types at the public boundary, at the value's type arguments; no target enforces it at run time yet (native falls back for generic record instances, #9370; dotnet and JVM use the AST path).
  - Mono (D518): each generic impl is matched against an instance once (a per-impl cursor), not once per pass.
  - Members (D880): methods and field defaults of an `exposed record` build as members, like a record's (D512's "not built as members yet").
  - Checker (D883, #9471): every interface default method body is type-checked once, in its declaring package, as a method whose `Self` is the interface; before, only an impl's inherited copy was checked.
  - Prefix (D881): a negated unsuffixed literal takes the type of the negation (`val n: Float = -0.1`), so the operator's result type is its operand's.
  - Builder (D884): `s.split(sep)` with `Std.String` in scope builds as a direct call of the standard library function, not the `String.split` built-in (native census).
  - Builder (D885): `format1`-`format4` with `Std.String` in scope build as a call of `Std.String.formatArgs` over the stringified arguments, as the AST pipeline rewrites them.
  - Builder (D886): a `return` of a value whose type implements the declared interface result is built as an upcast, so the contracts pass binds the result at the declared type (`lyric-web` wide census I0003 3 -> 0).
  - Mono (D887): `T.default()` at a `String`, a distinct type or a non-generic record is the zero as ordinary nodes (`TFieldSig.dflt`, `TSymEntry.isRecord`); a scalar keeps the built-in.
  - Native bundle (D882): a bundled stdlib package is checked as a stdlib importer (it sees other stdlib packages' `internal` functions), and the trace names why a bundled function has no TIR body.
  - Mono (D888): `==`/`!=` written at a type parameter and bound to a record calls the record's structural `__eq`, a function the builder writes per non-generic structural record from the checker's `RecordEqSite` (`PackageBuild.eqFns`); a record with identity keeps `IoEq`. Generic record instances and `List`/slice stay as before.
  - Mono (D889): the same for an instance of a generic record: a generic `__lyric_eq_R` template per generic record, instantiated by mono at the instance's arguments when they compare plainly (not `Float`/`Double`, arrays or shape-compared types); a field of a generic record is read at the value's arguments, so a comparison written at `Box[Int]` expands too.
  - Native bridge (D900): a bundled package that calls `formatN` is checked with `Std.String` visible, so the builder writes the `formatArgs` call of D885 and native lowers it from TIR. Mono (D889): a generic record instance's equality function name ends with the instance id.
  - Mono (D901): each impl's generic method is instantiated for every closed `(interface method, type arguments)` called through the interface, to a fixpoint, and exposed as `MonoResult.implMethodInsts` (one row per implementor) for the native vtable of an interface method with type parameters of its own.
  - Explicit type arguments on a method call (D903): `recv.m[T](args)` records its callee and the written arguments like the inferred form, so it builds in TIR and its impl-method instances (D901) are the same.
  - By-reference argument checks (D916, D917): an `out`/`inout` argument has the parameter's exact numeric type (T0043, not an I0003 from the builder), and T0232 pairs named arguments with their parameters.
  - A mixed overload set (D927): a call only the generic overload of a set that also holds a non-generic function takes is specialised from it by the AST monomorphiser, so it builds on dotnet and the JVM as it already did through TIR.
  - A foreign record's fields (D926): V0015 and T0157 follow docs/01's rule that its in-place writes are judged by T0180, so `d.w = 1` and `d.flags[1] = 9u8` through a `var` local have an accepted spelling.
  - A contract on another package's generic function (D928, #9484): `Lyric.Pipeline.elaborateImportedGenerics` elaborates each imported generic before mono on dotnet and the JVM, and contract metadata carries the clauses, so a violated `requires:`/`ensures:` panics in the consumer's copy as it does in the declaring package (the standard library's own generics included, D958); native and the TIR backends already cover it.
  - Generic invariant types on the AST path (D957, #9466): both bridges check them at the public boundary and specialise another package's generics from their elaborated forms (bundle packages and contract metadata), so `readCell[T]` is checked; the JVM narrows an `inout` generic record parameter.
  - Generic contracts for every package (D958, #9571, #9581, #9567): a specialisation's lowering sites start at the function, so a clause's assertions are lowered; dotnet and the JVM export a package's generics from the pre-lowering checked source and the JVM collects a project package's generics from its array-typed original; the `Std.*` exemptions of D928 and D957 are gone; the TIR contracts pass gives a cloned quantifier fresh binder ids.
  - A bare sibling-method call (D959, #9577): where a free function shares the method's name, the checker no longer records the free function as the callee, so the TIR call is the method (the method wins, as on the AST backends).
  - An extern collection argument at other type arguments (D1003, #9623): `Map[String, Int]` for a `Map[String, String]` parameter is T0043; the extern-type fallback compared only the host class.
  - Config readers and shared-case matches (D1002, #8613): a config field's `Std.ConfigHost` reader function is added before the check (`hoistConfigReaders`) so the builder builds it, and a `match` on a bare case name several enums share is proved exhaustive against the first owner that has every case the arms test; the checker's AST-only `__lyric_str_`/`__lyric_cov_` helpers are not census fallbacks.
  - AST-only helpers on the JVM seam (D1006): the checker's `__lyric_str_`, `__lyric_cov_` and `__lyric_range_` functions are appended after the TIR is built and have no TIR body by design, so `tirTryFunction` does not count them (D1002 did the same for native); `LYRIC_JVM_VIA_TIR_TRACE=1` names every fallback function.
  - `?` with a widening error type (D1007): `Lyric.Tir.Propagate` rebuilds the failure with the error converted when the operand's error type widens to the function's (`Result[T, Int]` in a `Result[U, Long]` function), instead of leaving `XPropagate` for the backend.
  - List literal elements (D1005): every element of a slice, array or `List` literal is converted to the literal's element type, so `[5000000000, 1]` as a `slice[Long]` holds a `Long` `1` (it held an `Int`, which the JVM lowering of TIR refused).
  - TIR places and `throw` (D1000, #9605, #9606): `TPlace` carries the source span of the argument or target it was built from (native's N0024 reads it), and the builder builds a `throw` statement as `TsThrow`.
  - A returned value (D929, #9559): `return 7` in a function returning `Long` is the literal at `Long`, and `return x` with `x: Int` is a `CvWiden` node, as the tail is, so a backend that takes types from the node needs no fallback.
  - Await hoisting (D956, #9374): an `await` in an `out`/`inout` argument's place is bound ahead of the call, an `old(..)` operand is hoisted as its entry snapshot, and a quantifier is left alone (never evaluated).
  - A case name an enum and a union of one package share (D919): typed from the expected type like a name two enums share, so it no longer reads as the union where the enum is expected.
  - `List[T].toList()` (D918): the checker types it as a `List[T]` shallow copy and every backend lowers it, so it builds in TIR (it was I0002 on every target).
  - Mono (D902): the zero value of a record whose field defaults are expressions (`lock: WsLock = newWsLock()`) is built from those defaults, carried per record by the builder (`PackageBuild.fieldDefaults`).
  - A native build no longer runs the AST monomorphiser (D1590): the backend lowers from TIR instances, so no backend reads an AST specialisation.
  - The specialisation re-check, the foreign-body site recomputation and the bridges' monomorphiser inputs are deleted (D1591).
  - `Lyric.Mono` and its checked-desugar walker are deleted (D1592): function bodies are lowered from the typed IR, so only the declaration-level expressions the backends read need the checker's conversions (`pipeLowerDeclConversions`), and the type substitution that survives is `Lyric.TypeSubst`.
  - The AST `?` and `await` hoists (`Lyric.Propagate`, `Lyric.AwaitHoist`, `Lyric.HoistEngine`) are deleted (D1593): `Lyric.Tir.Propagate` and `Lyric.Tir.AwaitHoist` lower both, the type checker reports F0020 and the mode check F0045 and F0046.
  - The checker tables only the desugarer read are deleted, with `JvmFuncSig.paramDefaults`, `JvmCaseField.dflt` and the JVM default refresh (D1594); `pipeCheckedModuleVals` annotates the module `val` types the backends still read.
  - Native reachability walks contract clauses, so the bundled stdlib is no longer elaborated on the AST (D1595).
  - The middle end no longer runs the AST contract elaborator or the body-only rewrites; native reachability reads the typed IR for the calls contract lowering adds (D1596).
  - The invariant-construction, distinct-operator, record, overflow and range rewrites are gone from `pipeCheckFront`, with their passes and checker tables; covariant, show and array lowering remain (D1597).
  - The render and covariant helpers are appended without rewriting their call sites, which only the typed IR makes (D1598).
  - The array lowering is gone from `pipeCheckFront` and from the native stdlib check, so every error-free stdlib check can be cached; `lowerArrays` survives only for value-generic record and union copies (D1599).
  - The AST array and `==` lowering of value-generic copies, which fed no backend, is deleted with the seven checker tables only it read (D1722).

3b can run in parallel with 3a; 3c needs 3a.

### Phase 4: backends on TIR

- **4a** native, **4b** JVM (with the erasure pass of §7.3), **4c** MSIL.
  Each is a separate stream once 3c lands, and each deletes its inference,
  lookups and the legacy AST middle-end entry it used. When 4c lands, the
  AST middle end and the side tables are deleted.

  Status of 4a: started ahead of 3c, behind a switch. `Lyric.LlvmTir` lowers a monomorphic scalar function from TIR alone (D520: arithmetic, comparisons, checked division, `if`, `match` on scalars, `while`, `loop`, `for` over ranges, direct calls), `lyric build --target native --via-tir` builds the user file as a TIR package and splices the lowered functions over the AST lowering, and every function that stays on the AST path is counted with its reason. Strings are lowered with an explicit ownership model (D520, checked under AddressSanitizer); records, by value and in the heap with their destructors (construction, field reads, `.copy`; layout stays the code generator's, checked under AddressSanitizer), are lowered too, and so are non-generic unions (inline and heap, built and matched with bindings), string interpolation, matches on strings and floats, string indexing, enums, tuples (construction, destructuring and tuple patterns), closures (function types, lambdas with by-value captures, calls through function values), `out`/`inout` parameters, assignment to heap record fields, integer overflow checks (D163), the bundled standard library packages and project builds (every own package), and lists and slices of scalar and reference elements (literals, `newList`, `add`/`removeAt`/`clear`, `count`/`length`, indexing, element assignment, `for`, D520 slice 18) and `Map[K, V]` with `String` or scalar keys and `NativePtr[T]` types (D520 slice 19), and async functions with `await`, `spawn` and `scope` (D520 slice 20), and non-generic interfaces (upcast and plain-method dispatch, D520 slice 21) with their `impl` methods (D520 slice 22), and methods declared in a record's body (D520 slice 23), and list `contains`/`indexOf`/`lastIndexOf`/`remove` of a value over scalars and strings (D520 slice 24), and the bodies of protected entries and functions and protected construction (D520 slices 25 and 27; a `when:` barrier waits on the receiver's lock from TIR, and a member of a type that has one wakes the waiters at each exit, #9588), and the sleep and fd-wait leaves in a coroutine (D520 slice 28), and record patterns, with the TIR lowering tried before the AST one (D520 slice 29), and inline arrays of by-value elements, by-value records in list and map slots, compound element assignment and `mapKeys`/`mapValues` (D520 slice 26), and arrays of references with the builder's array-copy node (D520 slice 30), and the zero value of an array of by-value records without field defaults (D520 slice 31, D530), and the monomorphised bundle: generic records, unions and functions lower from the TIR `Lyric.Tir.Mono` produces, over one shared interner, for single-file and project builds (D533, D520 slice 34), after `?` lowering and contract elaboration on TIR (D534, D520 slice 35), and module-level `val` reads (D535, D520 slice 36); records with `invariant:` clauses, per function (D854, D520 slice 43); `List.set`, the wrapping integer methods and `default()` (D855, D520 slice 44); opaque handle types and the construction checkers of bundled packages, lowered on demand (D856, D520 slice 45); `mapGet` and `mapSize` (D857, D520 slice 46); `UInt.toDouble` and `UInt.toFloat` (D858, D520 slice 47); the TIR lowering is the default, the AST path keeping the functions it does not cover (D859, D520 slice 48); an array element passed by reference is copied in and out around the call (D871, D520 slice 48 follow-up), protected types, generic records and members of types with an invariant lower without gating now that TIR carries their checks (D872), a case pattern under another case pattern lowers through the inner union (D873), and `toString` of an enum picks the case name from the code generator's name table (D874), `==` and `!=` on fixed arrays of scalars lower (D876), and a closure passed as a C callback lowers to a trampoline built from TIR with a coroutine's socket accept, read and write awaiting their async twins in place (D877), and `a.toSlice()` on an array copies it into a new slice (D879), and a call of an `async` interface method awaits the task its vtable slot returns (D893), and `==` and `!=` on unions call the synthesised `<union>.eq` the AST path uses (D892), a `defer` inside a coroutine runs at every exit like any other (D894), `==` and `!=` on a record with identity is a pointer compare (D895), a call of a C function that takes or returns a by-value record and a callback that does take the platform's C ABI form through the code generator's lowering (D896), a generic function instantiated at an extern generic type such as `List[Int]` takes the AST path's name (D897), the built-in `buffer[T]` (reads and writes with the bounds check and copy on write, `length`, `for`, `withPointer`, `withMutPointer`) and `nativeLoadByte`/`nativeStoreByte` lower from TIR (D899), and so do a bare `default()` placeholder, a declared function used as a value, `Option` of a function and the members of a qualified `impl` (D904), foreign records of plain fields, pointers to records and buffer arguments of generic instances are laid out (D905), and so are foreign records with callback fields and the private helpers a carried generic calls (D906), a `defer` runs at every exit of its scope before the scope's references are released and a list or map of `Unit` holds a zero slot (D878; `String.normalize` stays on the AST path until the Unicode tables are ported), a bare `Self`, an `out`/`inout Self` parameter and the generic-method slots of by-value implementers lower through an interface (#9550, #9579, #9569), a foreign record's field is a writable place (#9574), and a construct the AST path rejects with a diagnostic is reported from TIR (D911, #9582; a generic interface method that takes or returns the bare `Self` lowers, with a thunk that unboxes and reboxes it for a by-value implementer, D912, #9551); generic interfaces, calls into the standard library, the zero value of a record with field defaults, async lambdas and async `out`/`inout` parameters (D529, #9127) and the contracts and generic code that wait for 3c are the next slices; the AST path keeps every function the TIR path does not cover until the fallbacks reach zero, which the census over a chosen set of programs does not show: the native CI jobs report their own fallbacks through `native-fallback-report.sh` (D898), and its strict mode gates the flip. The zero value of an array held as a list, the copy of an array of arrays, `==` on arrays of records and unions, `buffer.toSlice` and buffer-element writes, binding or-patterns, destructuring `let` of a case pattern and generic instances at array types lower from TIR (D1067).
  Status of 4a, the AST path deleted (D1073, D1110): `--target native` lowers every function from TIR and a function the lowering refuses fails the build with its census reason (N0007); `LYRIC_NATIVE_TIR_SKIP`, the native via-TIR switch and `native-fallback-report.sh` are gone (a fallback is no longer a state a program can be in), and the 337 functions of `llvm_codegen.l` reachable only from the AST lowering are deleted. The sweep of the deletion moved the AST path's remaining duties into the TIR lowering: the buffer list bridges, `Std.CollectionsHost` generics, the N0099 generator diagnostic, N0024 for a captured variable passed by reference, and the `Lyric.Tir.Contracts` rule that a clause is checked without its quantified conjuncts (D1110, the AST elaborator's rule). The earlier sentence that the AST path keeps every function the TIR path does not cover is superseded. Phases 5b, 5c and 6 are next.

  Status of 4c: complete (D961 was the plan; see the concluding paragraph after part 21). The paragraphs up to it are the dated record of the transition: what they say about the AST lowering running, falling back, being tolerated or being switched on or off describes the tree at that entry, not today. `Msil.TirLower` (`lyric-compiler/msil/tir_lower.l`) lowers a `TFnDecl` to the instruction list of the `MFunc` the AST lowering produced, per function, behind `lyric build --target dotnet --via-tir` (`LYRIC_MSIL_VIA_TIR=1`; off by default so far). The AST lowering still runs first and its parameter and result types are the contract: a body that lowers from TIR replaces the AST body in the same `MFunc` header, and a function whose types do not map to the AST's, or that the lowering does not cover, keeps the AST `MFunc` and is counted with its reason (`msil via-TIR: N of M functions lowered from TIR`, `scripts/ci/msil-fallback-report.sh`). MSIL keeps generic types as declared and will instantiate generic functions (`MonoFunctionsOnly`, as the JVM does, because the CLR reifies generics), and needs no erasure pass. Lowered so far: scalar functions (`Bool`, `Int`, `Long`, `Float`, `Double`, `Char`, `String`): arithmetic with D163's overflow panics, comparisons, `if`, `match` on scalar patterns, `while`, `loop`, `for` over ranges, `break`, `continue`, `return`, widening and numeric conversions, assignment to locals, calls of the unit's functions, string `+` and interpolation, `println`; then non-generic records (construction, field reads, `.copy`, record patterns), non-generic unions and their case patterns, enums as ordinals and calls of functions of other packages (D962), records declared in other packages (D963), `toString` of the scalars and `println` of floating point (D964), reads of module-level values (D965), the methods a non-generic record declares in its body with calls of them (D966), calls of restored functions (D967), `List` values (D968), assignment to record fields with `String.length` (D969), and the members of `impl` blocks with calls through an interface (D970), and unions declared in other packages (D971), then generic unions (the standard library's `Option` and `Result`, in-bundle generic unions) with `?` through `Lyric.Tir.Propagate`, and a `return` mid-operand as a counted fallback (D972), then host `Map` values and `String.substring`/`contains` (D973), more `String` members, enums of other packages, element assignment and the standard library's `mapGet`, `isSome`, `isNone` and `unwrapOr` lowered in place (D974), then the instances `Tir.Mono` makes of generic functions (D975): the bridge runs `?` and one function-only `Tir.Mono` over the whole bundle, builds each instance's header from its TIR types (mangled name from its sorted DefPath key, `public static`), lowers it in a sibling `<package>.__TirInstances` class of the package that declares its generic, and an instance that does not lower is dropped and its callers fall back to the AST copy, then slices of scalars and strings as CLI arrays and `Byte` values (D976), then `requires:`/`ensures:` as asserts through `Tir.Contracts` (D977), then `out`/`inout` parameters and arguments as managed pointers (D978), then function values passed, returned and called with the AST lowering's erased delegates (D979), then the `Int` and `Long` bitwise methods and the wrapping `toByte` (D980) and the slice builtins `append`, `concat` and `slice` (D1103), then lambda expressions and closures (D1104, part 6): a closure class per lambda with typed capture fields and an `Invoke` method of the erased delegate's signature, a heap cell per captured `var` made at each execution of its declaration, the delegate built over the closure instance (a function value made by one path is called by the other), then extern types of no type arguments as parameter, result, local and field types (D1105), interfaces whose methods leave the receiver implicit (D1106), the `Option[Int]` `indexOf` and `lastIndexOf`, `Char.toInt`, `List.toArray` and `Exception.message` (D1107), opaque, protected, interface and distinct types of other packages with the interface and record methods of other packages (D1119) `newListWithCapacity` (D1120) and `default()` (D1121), then, in part 7, slices of records, unions and other class elements in the AST lowering's List-backed form (D1133, unification tracked in #9738), host-member calls through a plan the AST lowering shares (D1134), a census over the compiler and standard library closure (D1135), then tuples, destructuring `let`, union equality, `Map` element reads, `List.clear`, restored-package constants and a call that never returns (D1136), assignments to host properties (D1137), `String` index reads (D1138) and `implies` (D1139). The fallback census (`scripts/ci/msil-via-tir-census.sh`, D1118, D1135) lowers 13788 of 15315 functions of the ecosystem libraries and the compiler and standard library closure; the largest remaining groups are the functions the AST path synthesises (default-argument thunks and AST-monomorphised generics, 397 with no TIR body, and 145 body-less `@externTarget` stubs), the standard library's `mapKeys` and `mapValues`, equality operators on unions, `IkMethod` and `IkHost` indexing, host fields, indexers and property writes, destructuring `let` and constants of other packages. Still on the AST path: everything else (generic records, other collections, host calls, `async`), then #9502, the fallback report over all dotnet CI, the default flip, strict mode and the deletion of the AST lowering and its inference. Part 3 (D1078, D1079): `try`/`catch`/`finally`, `defer` and handle-less `scope`; `return`, `break` and `continue` out of protected regions `leave` (`return` through a function epilogue). Async, `await` in `defer` (#9502) and `spawn` remain. Still on the AST path: everything else (generic types and functions, collections, lambdas, host calls, `async`, contracts, `?`, `Option` and `Result`), then #9555 and #9502, the fallback report over all dotnet CI, the default flip, strict mode and the deletion of the AST lowering and its inference. Async state machines (D1087): the MoveNext body of an `async func` is lowered from TIR (awaits outside protected regions, locals live across a suspension saved in fields, the field count checked against Pass 1's prediction). `await` in a `defer` (#9502), a `try` in an async function, `spawn` and async generators remain. Still on the AST path: everything else (generic types and functions, collections, lambdas, host calls, `async`, contracts, `?`, `Option` and `Result`), then #9555 and #9502, the fallback report over all dotnet CI, the default flip, strict mode and the deletion of the AST lowering and its inference. Part 5 (D1088, D1089): `try`/`catch`/`finally` and `defer` in async functions (resuming into a protected region through its own dispatch; a `finally` runs once) and a `defer` block that awaits (#9502: the region catches, the deferred block runs outside it, then the exception, `return`, `break` or `continue` continues); the AST lowering refuses an await in a defer block with a precise T0120. Part 5 also lowers `spawn`, `await` of a handle and the blocking `await` of a plain function, with `Task[T]` mapped to the CLR `Task<T>` (D1090). Async generators lower too (D1091: `yield`, the dispose mode, region dispatch with the generator's `_state`; the class and the hoisting of locals stay in the code generator). `scope` with a handle binding is not a gap: the parser never produces one. A `return`, `break` or `continue` out of a `finally` or `defer` body falls back (D1080). Part 8 (D1140-D1162): reads of host constants, static fields and public instance fields (D1140), the methods of restored interfaces (D1141), `await` of a call through an interface (D1142), the operators on `Byte` (D1143) the `tryGetValue` seam under the standard library's `Map` readers (D1144), `String + scalar` and `default()` at reference types (D1145), `for` over host collections (D1146), the conversions from and to host values (D1147), closed generic classes, lists and maps through erased function values, `async` functions with contracts (D1148), the host views of a map (D1149), nullable references with `??` the slice builtins with pending operands (D1160), the `Unit` payload binding of a generic case (D1161) and C pointers as `native int` (D1162). Part 9 (D1163): `@externTarget` stubs are emitted from their TIR types (`TFnDecl.externTarget`/`externHint`) through one `ExternStub` emission shared with the AST front half, used per function when the two agree (generic stubs stay on the AST front half and are counted); D1164 extends it to function-typed parameters (named delegates and the erased `Func`/`Action`), closed generic host types, `ValueTask<T>` and nullable results; D1165: `LYRIC_MSIL_TIR_CENSUS_FILE`, `scripts/ci/msil-fallback-census.sh` and the `msil-tir-census` action give the fallback report over dotnet CI (three jobs); D1166: instances of generic `@externTarget` stubs over a closed generic host class are emitted from TIR (a generic host class applied to arguments is `object`); D1167: the typed IR is the default lowering on dotnet with a per-function fallback (`LYRIC_MSIL_VIA_TIR=0` is the AST baseline); next: `buffer[T]`/`array[N, T]`, headers and declarations from TIR, strict mode and the deletion. Part 10 (D1169): the dotnet bridge runs the await-hoist pass with its `returns` switch, so a `return` (the `?` early exit) inside an operand evaluates on an empty stack and the 16 functions the census counted as `a return while operands are on the evaluation stack` lower from TIR; the MSIL bridge uses the shared `releaseElides` of `Lyric.ContractElaborator`; #9789 (an erased `out` the host leaves null) is fixed in the shared extern-stub emission. Also in part 10: `.toChar()` and `String.codeUnitAt` lower from TIR, and distinct and range subtypes (`T.from`, the unwrap and `T.tryFrom`, D1200); the loop `invariant:` statement (`TsInvariant`) is a `Tir.Contracts` gap shared with the JVM, not a lowering one. `UInt` and `ULong` lower from TIR as signed slots with unsigned orderings, division, checked arithmetic and rendering (D1201). Part 11 (D1203-D1205): the dotnet bridge runs `Tir.Unsigned` and lowers `CvReinterpret`, so the checked `ULong.toLong` and the corrected `toDouble`/`toFloat` (D278) lower from TIR, with the zero-extending `UInt.toLong`/`toDouble`, unsigned range patterns and the operators, compound assignments, `toString` and `println` of distinct and range subtypes (D1203; `toLong` on a distinct `ULong` stays the raw 64-bit pattern, as the AST lowering has it); `IoWire` lowers as a call of the wire's generated `bootstrap` and accessors (D1204); a function without `pub` is a hidden export marked `[LyricHidden]` (D1205, a per-package attribute class counted in the method-row pre-pass; MSIL already emitted every function public). Generic records of the build lower as types, constructions and field reads (D1206). Strict mode (`LYRIC_MSIL_TIR_STRICT=1`, D1207, off by default) makes a refused function that has a TIR body the error `I0004`; the census over the compiler's self-tests is 2433 of 2457 lowered with every other function `no TIR body` (the AST-monomorphised instances, 3c part 12's name join), and 1059 of 1175 over fifteen ecosystem libraries. Still on the AST path: generic records' assignment, `.copy` and patterns and the generic records of other packages, `ListOf[T]` extern stubs, extern aliases of other packages, a few `async` functions, `buffer[T]`/`array[N, T]`; then the carried-body provider on dotnet (`hiddenEmitted` is true here, but adopting it drops the `requires:`/`ensures:` of a restored generic: the contract pass runs before `Tir.Mono`, so a carried instance made during it is never elaborated, which `generic_contract_cross_package` caught; the carried instances need the contract pass, and a body that reaches a hidden function needs the interface's hidden entries as restored callees), strict mode by default and the deletion, which wait for `Tir.Mono.instancesByPackage` to drive emission. Part 12 (D1209, D1240, D1241, D1242): slices of slices (any element), protected types with no fields and `array[N, T]` as a `List[T]` (index, length, copy, zero value, `==`, `out`/`inout` elements, arrays of arrays) lower from TIR; the hidden functions of restored packages and the adoption of the carried-body provider wait for the contract elaboration of carried instances (D1237). Part 13 (D1243, D1244): `buffer[T]` lowers as the copy-on-write handle of the AST path (reads, writes, copies at the builder's copy sites, `for`, `toSlice`, the `Std.Buffer` seams, a record `.copy`; a buffer of arrays and a write through a buffer element stay on the AST path, D226), `==` on arrays of strings, unions and arrays, `slice.toList` and generic instances with `out`/`inout` parameters. The dotnet bridge adopts `pipeCarriedProvider` and calls the hidden functions of restored packages through the declaring package's host class (D1208): a carried generic keeps its contracts and boundary invariant checks in the consumer, and a private helper that reads module state is one shared instance, not a T0123, on dotnet. Fields, parameters and results typed with an `extern type` alias of another package, `object`-registered generic call results and the members of host structs lower from TIR (D1258, D1259); what stays on the AST path is `CvNeverFn` between different delegates, host `Func` at `@externTarget`, `async` leftovers and the AST monomorphiser's copies. Part 14 (D1254, D1273, D1274): `Int` range checks lower with the AST path's `RangeViolated` text (the statement's subject or the checker's recorded one; in-range literals and operator operands need no check), async calls inside async functions are awaited in place, `default()` of a host struct, host base-class upcasts, delegates and slices through erased function values, undeclared host classes, `@NAME` patterns and the standard library's generic records (`MapEntry`, through their TypeRef) lower from TIR; the library census is down to one non-"no TIR body" fallback (an `async` method of an `impl`, lyric-search's `indexBatch`), and what remains before strict mode is the AST monomorphiser's copies. Part 15 (D1290): the dotnet bridge runs the contract pass with a policy per package (a release-elided package's functions lower from TIR instead of falling back on `a function with contracts`), and a restored generic's instance is elaborated with the policy of the consumer that placed it, as the JVM's AST copy does. Also in part 15 (D1291-D1294): the wrapping arithmetic methods and `println` of a `Byte`, `Set[T]`, a bare function used as a value (a forwarding closure) and `for` over an async generator in a plain function lower from TIR. Part 16 (D1298): lambdas in `async` functions and async generators lower from TIR (the state machine gets the captured-`var` cells and commits its closure classes; the AST lowering's lifted bodies of a function the typed IR took are stubs). D1299: a closed generic interface is an MSIL type, a call through it and a call of a method of a generic record or of an `impl` of a generic target is a `callvirt` on a MemberRef parented at the closed instantiation, and `impl` members of a closed generic interface on a non-generic target lower from TIR. D1312: the bodies of the members of a generic type or of an `impl` of one lower from TIR, the owner's type parameters being the class's `!i`. D1313: calls of the members of an `impl` of a non-generic union lower from TIR. Part 17 (D1314): the lambdas of the members of generic types lower from TIR (closure and cell classes generic over the owner's parameters, `T` boxed through the erased delegate ABI with `box !i`), and host calls with a `Char` result (the surrogate guard is emitted by the TIR lowering) or a closed generic class result the AST signature types as `object` (`Task<T>`) lower from TIR. D1315: host `Single`/`Double`/enum conversions, `Unit` vars, the C memory builtins, `for` over a tuple pattern, erased `List`-of-tuple parameters and results (#9738) and the instances of the standard library's map generics lower from TIR; the standard library bundle's census is 16 functions from clean, the compiler closure's one. D1316: the `Char`/`Byte`/`Double` conversion methods, the bitwise methods of host enums and the `object` parameters of `impl` methods lower from TIR. D1317: strict mode is on by default for the toolchain's own packages (`Std.*`, `Lyric.*`, `Msil.*`, `Jvm.*`, tests excepted), `I0004` for any fallback whose reason `strictTolerated` does not name; the tolerated set is `no TIR body` and the host-kernel shapes of the standard library with no MSIL type yet (extern stubs over `ValueTask`/host arrays/bracket-suffixed aliases, host delegate lambdas, slices of host classes, C callback userdata, `==` on a host `List`); the corpus families still on the AST path in user packages (refined `Long`/`Double`, `Nat`, restored generics' members and carried instances, structural collection `==`, ...) are the work before the default extends to every package. D1318: `==`, `!=` and `toString` on values of the owner's type parameter in the members of generic types lower from TIR. D1317: strict mode is on by default for the toolchain's own packages (`Std.*`, `Lyric.*`, `Msil.*`, `Jvm.*`, tests excepted), `I0004` for any fallback whose reason `strictTolerated` does not name; the tolerated set is `no TIR body` and the host-kernel shapes of the standard library with no MSIL type yet (extern stubs over `ValueTask`/host arrays/bracket-suffixed aliases, host delegate lambdas, slices of host classes, C callback userdata, `==` on a host `List`); the corpus families still on the AST path in user packages (refined `Long`/`Double`, `Nat`, restored generics' members and carried instances, structural collection `==`, ...) are the work before the default extends to every package. D1319: `==` and `!=` on lists of scalars, strings and unions lower from TIR (the compiler closure's last function outside the tolerated set). Part 17 (D1320): a call of a member with type parameters of its own (`Box[Int].mapTo[String]`) at closed arguments has a `Tir.Mono` instance in `__TirInstances` on MSIL, and the erased member stays as a tolerated fallback. Part 17 (D1332): strict mode tolerates the erased member with type parameters of its own by its own reason, not every "a generic function". Part 17 (D1333): an `async` function with a `Unit` parameter lowers from TIR (no local for the parameter), where the AST lowering emits invalid IL. Part 17 (D1334): a call of an async function in a plain function blocks on its task from TIR, as the AST lowering does. Part 17 (D1341): extern stubs declared with a bracket-suffixed alias (`List<SslApplicationProtocol>`, `IEnumerable<string>`) take the closed generic type from TIR (five stdlib stubs), and an extern stub that differs from the AST lowering's names the differing part. Part 17 (D1342): a slice of a host class (`Task`, `Assembly`) has the AST lowering's element type, so four stdlib functions lower from TIR; a slice of `System.Object` stays on the AST path. Part 17 (D1343): the `ValueTask<T>` result of an extern stub, and of a function-typed parameter, takes the closed value type from TIR (two `Std.HttpHost` stubs). Part 17 (D1344): a local of a range type over `Long`, `Double` or `Float` and its range check lower from TIR (NaN fails a floating check, as on the AST path). Part 17 (D1331, D1345): `Lyric.Pipeline.pipeFunctionList` lists the functions a backend emits from the typed IR (declaration order, then `Tir.Mono`'s placed instances; owner kind, hidden, instance, carried and TIR-only flags), the walk of D1304 stage 3; the MSIL code generator reads `[LyricHidden]` from it, with the AST rule as the check. Part 18 (D1353, D1354): a slice of `System.Object` is a genuine `object[]` at a host call and `externAsObject` lowers from TIR; a lambda for a typed host delegate (a closed `Func`/`Action` or a named delegate) is built as that delegate and a host `ValueTask<T>` has an MSIL type, so the stdlib's `trustedHostNewServer`, `newUnixSocketHandler` and `applyTlsOptions` lower from TIR; still tolerated: the C callback userdata conversion (`bindInstantiate`) and the `Std.Tls` `internal` accessors in a per-package build. Part 17 (D1364): a compound assignment to a field of a generic record lowers from TIR. Part 17 (D1365): `assert(cond)` without a message lowers from TIR. Part 17 (D1363): `toString` of a host value type (`DateTime` ISO form, invariant culture) lowers from TIR. Part 18 (D1355): `Result.value`, `Result.error`, `Option.value`, `hashCode`, `Char.toFloat`, `Nat` and its conversions, and `append`/`toList` of a slice of records lower from TIR. Part 18 (D1356): an `in` parameter and a result of an inline range type are checked on entry and at the result positions from TIR. Part 18 (D1358): a closure passed to a C callback (trampoline address, pinned userdata) lowers from TIR. Part 20 (D1376): the `impl` members of a plain `record` whose field default is a call (the `@stubbable` stub record) are called from TIR on MSIL, so a `Stubbable` `$impl` call and its `await` lower. Part 20 (D1377): the typed IR builder makes the implicit await of an async call in an async function an explicit `XAwait` (the checker's `asyncCallSites`), so the await-hoist pass sees it and the MSIL lowering lowers an implicit await with operands ahead of it. Part 20 (D1375): a per-package build registers the `internal` functions of a standard-library package (`registerRestoredFunc` only for `Std.*`), so the `Std.Tls` raw-handle accessors a sibling kernel calls lower from TIR and strict mode no longer tolerates them. Part 20 (D1378): an instance `Tir.Mono` made of an async generic is the `MoveNext` body of the AST copy of the generic that has its types and its callers call that copy's kickoff, so the last function of the corpus census that only the AST path covered lowers; synthesising the state machine from the `TFnDecl` is the prerequisite for skipping AST mono in such a package. Part 17 (D1366): slices of classes (records, unions) pass through an erased function value as the `List`-backed form they already are; a scalar slice with operands pending stays a fallback. Part 25 (D1439): a `for` over an async generator or a host collection in an `async func` lowers from TIR (the enumerator is saved across a suspension of the body and disposed only when the state is negative), as do an `object`-registered parameter of an async function and a program record passed as an extern interface.2): a captured local passed to an erased `inout Self` keeps an `object` cell whose field address is the argument, so the call lowers from TIR. Part 25 (D1448): the builder's `__lyric_eq_<Record>` functions are emitted from the typed IR beside the instances.0-D1442): the `impl` members of a protected type, an `out` or `inout` local ahead of a `?` or `await` argument, `print` of scalars, structural `==` on tuples, sets and maps, erased delegates, slices of tuples and `default()` at a type parameter lower from the typed IR; the strict census over the compiler self-tests is 95 refusals from the 506 files.

  Status of 4c part 19 (D1309, option C: a strict package stops running AST `Lyric.Mono` and allocates rows from `pipeFunctionList`): `mono_result_audit_self_test.l` pins the consumers of each `MonoResult` field before any diagnostic (M0001-M0009) or rewrite output is ported to the typed IR. D1346 (P-a): a module value with a declared type and a call as its initialiser is a static `__val_init_<name>()` method lowered from the typed IR (the `.cctor` calls it in source order). D1382 (P-b, interim) added an opt-in switch that skips the AST monomorphiser for strict packages; D1383 removed it. D1383: strict packages skip the AST monomorphiser by default (the opt-in switch is removed); a file with a `protected` type or an `async` generic function keeps it until their lowering lands (`astOnlyShapesMsil`, the two clauses 4c part 21 deletes, #10000). D1384: a slice's `toArray` lowers from the typed IR, and the T0121 erased-receiver refusal is a dead-body diagnostic. D1385: a call of an `impl` member of a restored record has a callee. D1403: the census of strict mode for every package found the corpus not clean (the libraries and examples are, the compiler's self-tests and their fixture packages are not), so the default stays the toolchain's packages and `LYRIC_MSIL_TIR_STRICT=1` asks for every package; a `Map` element compound assignment lowers from the typed IR; the backlog is #10043 to #10050, and the MSIL AST lowering is deleted after it. D1411 (part 22): a compound assignment to a range-refined `Int`, `Long`, `Double` or `Float` local or non-generic record field is range-checked after the operation and lowers from the typed IR (a generic record's field and a `Map`, `List` or array element still fall back with the reason `an assignment to a refined place`, #10049), and a widening of `Nat` to `Long` is the identity (#10050). D1485 (part 33): a strict package builds no erased member for an in-body method with type parameters of its own in a generic record (`Box[T].mapTo[U]`): `Lyric.Pipeline.pipeDropErasedOwnMembers` removes it from the lifted file after the package's contract is embedded (the contract keeps it, so a restored consumer's `Tir.Mono` instance is made from its body), so "an erased member with type parameters of its own" is no longer a fallback of a strict package; `main` at any arity is no hidden export for the AST rule, as for the function list (D1486; `func main(args: in slice[String])` was refused). D1487: a call of an overloaded method of a restored generic record resolves its registered parameter count from the call's argument count, so the strict refusal "a call of a generic function" no longer arises for it. D1492 (part 34): a restored dot-named generic function (the methods of a value-generic record or union, D173, and `func Foo.pick[T]`) carries its body and clauses under the key its interface declares it by (the checker names it `Pkg::Vec.total(..)`, the interface declares the method `Pkg::Vec::total(..)`, so no body was ever read), and the reader resolves a dot-named callee as a function of its own. A strict consumer calls the methods of a restored value-generic record at any length (`msil-via-tir-restored-valuegeneric-e2e.sh`). D1493 (part 35): a restored generic body that reads an opaque type's field is carried, a restored generic opaque type is a type of the lowering, and the typed-IR lowering reports the specified T0167 at the access on dotnet (the JVM and native read through accessors); the verifier does not judge a field read of a type whose entry holds no fields. D1494 (part 33): a body a restored package carries runs the `?`, `ULong` and loop-invariant passes before monomorphisation, as a package's own functions do, so a restored generic with `?` no longer reaches the lowering as `XPropagate`. D1404: strict mode is on for every package (`strictFor` is true unless `LYRIC_MSIL_TIR_STRICT=0`; `isToolchainPackage` is deleted); `==` on arrays of identity records and a scalar slice through an erased function value with operands pending lower from the typed IR; the refusal left in the fixtures is `==` on arrays of host `Map`s (#10149). D1490: a state machine the typed IR lowers with more fields than the AST pre-scan predicted is lowered on a second pass of the build (the bridge reruns it with the exact counts as the predictions), so "more state-machine fields than Pass 1 predicted" is no longer a fallback. D1489 (MSIL AST deletion step 2): `strictTolerated` is deleted, so every fallback of a strict package is `I0004`; single-file builds skip the AST monomorphiser as project builds do, `pipeDropRangeHelpers` drops the AST `__lyric_range_<n>` helpers, the members of per-length protected classes (`Ring__V3`) lower from the type's one generic member with the value bound to the class's, `==` on arrays of maps, sets, tuples and lists compares by structure (#10149), and an instance of a generic async generator is a generator class synthesised from its typed declaration, with no AST copy. D1510 (step 3 of the MSIL AST deletion): the typed IR is the only MSIL body lowering; `viaTirRequested` and `strictFor` are deleted, a function it cannot lower is `I0004` in every build, `LYRIC_MSIL_VIA_TIR=0` and `LYRIC_MSIL_TIR_STRICT` are not read and `--no-via-tir` is an error for dotnet. D1515 (step 4a): a plain function the typed IR holds is built as a header (`lowerFuncHeaderMsil`) with no AST body, and no lambda is lifted out of it (one predicate for the lift and the lowering); members of records, `impl` blocks, protected types and interfaces, async functions and generators follow in step 4b. D1527 (step 5): the MSIL AST body lowering is deleted (`codegen.l` 57,938 to about 29,000 lines); the state-machine and generator classes of plain `async` functions follow every package's predicted rows, as instance classes do, so Pass 1 predicts no row for them and the rerun of D1490 is gone; nothing is lifted, so a lambda, a function value and a lambda default are built from the typed IR where they are used; a wire, module value or member the typed IR does not lower is `I0004`. D1528 (step 6): the MSIL bridge passes the AST monomorphiser no generic functions (it has been skipped on this target since D1383), and an async instance of a generic is always a state machine of its own, with no join to an AST copy. D1529 (step 7, first slice): the 29 `CodegenCtx` registries nothing reads after D1527 are deleted with their AST seeding (`codegen.l` 29,035 to 27,720 lines); the registries still filled from the AST are the declaration headers `addPackageTokens` turns into Pass 1 rows and tokens, and `generic_carry.l` is out of the MSIL plan: the JVM and native bridges and contract-metadata emission still carry AST generics until phase 5 (#8615, tracked in #10237).

  Status of 4c part 21 (D1391): an instance `Tir.Mono` makes of an async generic with no unique AST copy is a state machine of its own, synthesised from its `TFnDecl` (kickoff in `__TirInstances`, class and `MoveNext` after the last instance method, so no predicted row moves), so a package with async generics can skip the AST monomorphiser; D1378's join to an AST copy stays while that pass runs. D1392: the members of a protected type with fields are lowered from the typed IR under the instance lock (`Monitor.Enter`, a `finally` that wakes the waiters and exits, the member's `when:` barrier waited on after its `requires:` checks per docs/08 §8.2, `TFnDecl.entryChecks`), so a package with a protected type no longer needs the AST monomorphiser either. D1393: `astOnlyShapesMsil`, the predicate that kept the AST monomorphiser for those two shapes, is deleted: every strict MSIL package skips it. Part 22 (D1413): the instances of value-generic types (`Ints[3]`) map to the declaration's one CLR class, `array.toSlice` of record or union elements and a `Long` or `Byte` index in an array element compound assignment lower from the typed IR (#10045, partly). Part 22 (D1412): range and constant patterns on `Double` and `Float` (a NaN matches none), `List.toList` and `List.remove` lower from the typed IR (#10047, partly). D1412 also lowers a `Long` index at an `inout` array element, `Byte` module values and `Int.toInt`. D1414: the await-hoist pass binds an awaiting first element of a list or slice literal (the list is created before its elements), so `[await f(), 1]` lowers from the typed IR (#10044, partly).

  Status of 4c, concluded (D1510, D1515-D1517, D1527-D1529): the typed IR is the MSIL backend's only body lowering. There is no fallback and no tolerated refusal (`strictTolerated` is empty, D1489): a function the typed IR cannot lower is `error[I0004]` naming the function and the construct, `LYRIC_MSIL_VIA_TIR=0`, `LYRIC_MSIL_TIR_STRICT` and `--no-via-tir` are gone (D1510), and `lyric build --via-tir` only asks for the report. The AST body lowering is deleted (D1527): `codegen.l` went from 57,938 to 29,213 lines, lambdas, extern stubs, module values, wires and the state machines of plain `async` functions come from the typed IR, and the AST monomorphiser is fed nothing on MSIL (D1528). What still reads the AST is the declaration headers that assign metadata rows and the registries they fill (D1529 removes the ones nothing reads), the declared return types of functions used for untyped module values and async `Task` wrapping, and the front-end passes the typed IR is built from. `generic_carry.l` was deleted with its carry paths (D1543, nichobbs/lyric-lang#10237).

  Status of 4a headers (D1620, #8894 slice 3): `CodegenUnit` carries the typed declarations (D1615), and
  non-generic records, unions, protected, distinct and opaque types and `extern func` declarations are laid out
  from them, with unchanged LLVM IR.  Function headers, module values, non-generic interface slots and protected
  wrappers are typed from TIR too (D1621), and generic instances and by-value classification are laid out from
  them (D1622).  D1650 completes slice 3: the native alias pass is deleted, `impl` targets and interfaces
  written through aliases are expanded before the check, and only `config` field types are still spelled out
  early, because the checker and the reader the backend writes go by their written names.

### Phase 5: package interfaces

- **5a** `Lyric.Iface` model, codec and `lyric interface dump`; producer
  validation (T0213) and the round trip. Can start after phase 2 for
  declarations; bodies need 3a's TIR types.
- **5b** Consumers: symbol table and TIR loaded from interfaces; linkage
  tables (§9.5) used by the backends ported in phase 4; hidden exports.
- **5c** Stdlib through interfaces on every target; JVM bundling of
  prebuilt stdlib classes; delete `ContractMeta*`, `RestoredPackages`
  synthesis and `stdlibSourcesFromCompiledBundle`.

Release after; republish the ecosystem.

  Status of 5b: started (D1170-D1179). Slice 1 (D1170): an `impl` of an interface of another package inherits the interface's clauses from the contract the package interface carries (`readCarriedMethodContracts`; the interface records every method's contract, `postComplete`), places them on the member over its own parameter names, and a member whose interface contract is not known is marked `inheritsKnown = false` and stays on the JVM AST path. Slice 2 (D1171): interface format 10 records per-declaration attributes (`IfAttrs`: source position, `ref`/`foreign`, derives, `@sendable`, `@io`, in-body methods, `@externTarget` data, extern type names, `extern func` symbols; readers accept 8 to 10); `Lyric.IfaceItems` builds a dependency's declaration items from its interface and `lyric interface census` compares them with the contract metadata's per package (the shadow stage; the checker is switched per package once its census is empty). Slice 3 (D1172): the interface records the `impl` declarations of a package's public types (`IfKImpl`, `IfDImpl`), and the census compares them. The checker switch waits for the MSIL and JVM AST lowering deletions, because those lowerings take a default from its thunk and the interface carries it as TIR (D482, D1173); until then `scripts/ci/iface-census.sh` keeps the census at parity in CI. Slice 4 (D1175): the interface carries the body of each exported generic function as typed TIR (`IfDecl.body`, a codec for every expression, statement, pattern and place kind; locals as slots, references as DefPath keys), `readCarriedBody` reads one for a consumer, and the census counts the exported generics that carry one (88 of 95 in the standard library; the others are host-bound `@externTarget` functions). `generic_carry.l` stays until Tir.Mono specialises from carried bodies and the backends emit hidden exports. Aspect/wire/config/scope content is not carried until the weaver and `Lyric.WireExpand` consume TIR (Q-TIR-006). Slice 5 (D1176): the private functions a carried body reaches are hidden exports (`IfHidden`: signature, plus a body for a generic one) and a private protected type a signature names is a hidden declaration; the census is at parity (standard library 108 of 108, compiler bundle 115 of 115). Emission of hidden exports ([LyricHidden]/ACC_SYNTHETIC) is 4b/4c's, consumption 3c's. Part 3 slice 1 (D1225): the closure also follows a private function used as a value (`XGlobal`), and exceeding its depth cap is T0223, not a silent stop. Part 3 slice 2 (D1226): the bodies of members of generic types (methods of a generic record, union or protected type) and of generic members of any type are carried on their method declarations; the implicit receiver is the first parameter, so `paramLocals` has one more local than `IfDFunc.params`, `readCarriedBody` rebuilds it with `ownerParamCount` and the owner's type parameters first (all owned by the member's symbol, indices continuing); slice 3 (D1227): the members of generic `impl`s are method declarations under the impl and carry bodies the same way, the receiver being the impl's target (no format change). Slice 4 (D1228): a carried body's entries close over the types it names, their fields and the cases of their unions, the closure 3c asked for. Slice 5 (D1229): the `IfAttrs` flag bits are named constants, an impl is recorded only when its resolved target is a type of the package (not by simple name), and the census alias renaming has a self-test. Part 4 (D1347): the JVM lowering knows the generic interfaces and the opaque types of the other packages of the bundle: a parameter, argument or local of `Holder[Int]` and a call through it (a default method included) take the declaring package's class and `invokeinterface` method, and a consumer's instance of a generic member of an opaque type reads and writes its fields through the declaring package's public `$name` accessors (#9933, #9934 closed; the five tolerated prefixes are gone from `strictTolerated`). On the JVM a restored package is a synthesised source in the same registries as a package of the build, so the interface is not read back for layout there (D1304 stage 3 builds the registries from the declarations instead). Next: generic type members' bodies, the switch after the deletions, carried bodies and hidden exports, linkage tables, the wire intrinsics.
  Status of 5b part 4 on MSIL (D1348, D1349): a method of a generic record or interface of a restored package is called through the closed instantiation of the receiver's type from the open signature the AST lowering registered for the restored declaration (`TirExtern.ExGenericMethod`), a closed use of a restored generic interface is an MSIL type (`ExGenericIface`), `.copy` of an instance of a generic record lowers from TIR, and `Tir.Mono` homes a generic a carried instance reaches (`consume` to the private `drain`, `newTank` to its construction checker) in the consumer, so `tirInstancesMsil` no longer drops it. Pinned by `scripts/ci/msil-via-tir-restored-e2e.sh`. The "Restored generics" family of #9923 is gone apart from the two-instantiation case (a restored generic record's member called on `Box[Int]` and `Box[String]` in one function is a builder `I0003`, #9952).

  Status of 5b part 5 (D1541, D1542): the checker switch. A project build on MSIL and the JVM reads each restored dependency's declarations from its embedded package interface (`pipeRestoredCheckerItems`), falling back to the contract metadata's source for an interface older than format 10, one that does not decode, or one with a default it cannot record (113 of 115 compiler packages are read from their interface). D1542 confirms no code generator takes a default from the thunk (the builder reads the carried default); the thunks stay for the fallback. The census was at parity yet four families broke consumers (interface default methods, `Self`, overloaded members whose spans collided, keys spelled with a qualified receiver, e.g. a lifted `func Box.set`), fixed in `Lyric.IfaceItems` and with `Lyric.Iface.sameKey` in the carried lookups; the `scripts/ci/msil-via-tir-restored*` fixtures are the gate for them. What the interface does not yet replace: imports and re-exports of a dependency, aspects, wires, config and scopes (Q-TIR-006), the code generators' registries (D1529), the AST generic bodies of `generic_carry.l` (#10237).

  Status of 5b part 7 (D1544): interface format 13 (readers accept 8 to 13) records the per-target linkage tables (`Iface.linkage`, `IfLink`, `lookupLink`, `withLinkTable`, `Lyric.IfaceBuild.withLinkageBytes`, `lyric interface dump`) and the `layoutSensitive` attribute of a generic type declaration, with the field shape agreed with the #10207 work (D1525). No backend writes entries yet: the MSIL and JVM backends' instance rows and the consumers' replacement of reconstructed names are the next slices. The release that writes format 13 cannot be read by older compilers (§12.3).

  Status of 5b part 6 (D1552): the linkage tables of §9.5 for functions. Each backend records, after it has emitted a package, the owner, member name and signature of every exported function, hidden export, lifted method, companion function of a distinct type and default thunk in the interface it embeds (`Msil.Linkage`, `Jvm.Linkage`; the JVM reads its class files, `Jvm.ClassReader.parseClassWith`), and a consumer binds a call of a restored function by the entry (`registerRestoredFunc` on MSIL, the hidden-export callee of the JVM lowering) instead of rebuilding the host class (`<Pkg>.Program`) or class owner from the package name; an entry missing from a table the interface records is I0009. A package whose interface has no table for the target (built before the producer wrote one) is read as before until the republish. Pinned by `scripts/ci/linkage-restored-e2e.sh` (run from `private-helper-carry-e2e.sh`). Still reconstructed: the class owner of exported functions on the JVM (the signature registries are built from the synthesised source, D1304) and every type, union case and instance name (4c38's #10207 slices); the `__priv_` helper copies of `generic_carry.l` are exempt from the lookup until D1543 deletes them.

  Status of 5b part 8 (D1550): the JVM consumer binds every call of a restored package's function (exported, hidden, lifted, companion, default thunk) by the interface's JVM linkage entry (`restoredFuncCallee`), `I0009` when the table lacks it; the owner is reconstructed only for an interface with no JVM table. The linkage writers return their problems and the bridges fail the build on them: `I0010` (an interface or class file that cannot be read, or a table that cannot be written) and `I0011` (a declared overload with no emitted method, which no longer takes another overload's entry). Open: held-back carried generics (`I0008`, after #10263), restored overloads by arity on MSIL, type and instance entries (D1553).

  Status of 5b part 9 (D1556): the MSIL consumer registers a restored package's functions by name and arity (`<pkg>.<name>/<arity>`, the bare name first-wins), so every overload by arity of a restored function is callable (#10273).

  Status of 5b part 10 (D1558): interface format 14 records the writing compiler's version and source build id (`IfHeader.compilerBuild`, `compilerBuildId`) and ends in a self-hash; a restored artifact that fails it is `I0013`. Readers accept 8 to 14. The same-compiler fast path of #10279 was withdrawn (D1565).

  Status of 5b part 11 (D1548): a restored generic the consumer cannot specialise (an `invariant:` or contract the interface cannot carry) is `I0008` at the call that needs it, naming the generic and the reason, not `I0004`/`J0010`. Open: #10299 makes those cases carriable.

  Status of 5b part 12 (D1561): the interface carries contracts, invariants and `pub` defaults that use `match`, value blocks, lambdas and interface calls, and a protected type adds no boundary check; a `pub` default that still cannot be carried is `I0015`. A call that needs a default the interface does not carry is `I0017` (D1563; the items built from an interface mark such a default, where they once held `0`). D1568: a dot-named function's defaults are carried too, with no exception from `I0015`.

  Status of 5b part 13 (#10319): the interface declares, hidden, the private `val`s (and functions) that carried defaults, generic bodies and generic contracts read; a consumer declares them without visibility.

  Status of 5c part 1 (D1551): the installed compiled standard library is a restored dependency. With no stdlib source directory reachable (a release install) `Lyric.Emitter.compiledStdlibArtifacts` loads `Lyric.Stdlib.dll` (`Lyric.Stdlib.Jvm.jar`) and every build adds it to its restored artifacts; the checker reads `Std.*` from the embedded interfaces and `Tir.Mono` takes the generic bodies from the interface provider, so the contract metadata carries no generic body for any package (owner ruling of 2026-12-21, D1543). `stdlibSourcesFromCompiledBundle`, its JVM twin and the compiled-bundle branch of `findStdlibSourcesForTarget` are deleted; `lyric prove`, the language server and `[layers]` read the interfaces and contracts. Pinned by `msil_stdlib_interfaces_self_test.l`, `restored_stdlib_async_self_test.l`, `jvm_stdlib_compiled_bundle_self_test.l`. Native is unchanged (source-loaded). Left in 5c: shipping a compiled JVM standard library (none is built today), deleting `ContractMeta*` and the `RestoredPackages` synthesis.

  Status of 5c part 2 (D1565): the deletion of the contract metadata goes in slices. The MSIL and JVM code generators build their registries for a restored package from the items of its package interface (`pipeInterfaceSource`), as the checker does, except opaque declarations and records and protected types with methods, which format 15 covers (D1566: opaque fields, written `Self` returns, and the `pub aspect`, `wire` and `config` templates; a library built with an older format is still read from its contract metadata for those). An interface item for a `pub val` whose value is not an `Int`-range integer is marked as computed by the producer, as the contract metadata marks it. Open: removing the fallback and the synthesis (needs carriable defaults, distinct keys for one DefPath key, format 15), `public-api-diff` on interfaces, and ceasing to write the metadata.

  Status of 5c part 3 (D1565 slice 5, D1571): the contract-metadata fallback, the synthesised source, the standalone re-check of a restored dependency and `@contract_source` are deleted; this closes the same-compiler fast path question of #10279. A consumer reads a restored library only from its package interface, which must be format 15 (I0014). The reader decodes 8 to 15 (the format-7 read of D1567 has lapsed). Open: the remaining non-synthesis reads of the contract metadata and `public-api-diff` (slices 2 and 3), then ceasing to write it (slice 6).

  Status of 5c part 4 (D1572): format 16 records a package's imports, whole imports and selected names, and a consumer takes them from an interface of format 16 or later; format 15 is read through the contract metadata until a seed writes 16 (done, part 5). The same format records the package's own version (D1573), which a consumer writes into its AssemblyRef and `builtAgainst` entries. It records each declaration's stability too, and `lyric public-api-diff` now compares interfaces (D1573).

  Status (D1678): format 18 keys a function by name and parameter count. A reader upgrades the keys of an older interface as it reads it and takes `paramSpellings`, the only new field, from the old key, so nothing is guessed and the oldest format a consumer reads stays 16, the format of the 0.7.18 and 0.7.19 releases.

  Status of 5c part 5 (D1565 slices 2 and 3): no consumer reads the contract metadata any more. Loading a library takes its packages, versions, `[layers]` class, imports and re-exports from the interfaces, the MSIL code generator registers types and union cases from the interface items, and the compiler-bundle check and the stage scripts read the `Lyric.Interface.*` resources. A library must have format-16 interfaces (I0014). The contract metadata is still written, and `lyric interface census` still reads it, until slice 6.

  Status of 5c part 6 (D1565 slice 6, D1574): the contract metadata is no longer written. `Lyric.ContractMeta*`, the default thunks and `lyric interface census` are deleted, and a library's resources are its interfaces (and annotation metadata). Phase 5c is complete; a release and an ecosystem republish follow.

  Status of 5b part 8 (D1543): the contract metadata carries no generic function body and `generic_carry.l` is deleted (#10237). A consumer of a restored generic reads the typed IR body and the hidden exports from the package interface; `scripts/ci/private-helper-carry-e2e.sh` pins private generic and plain helpers a `pub` generic reaches on both targets. Hidden exports are emitted on MSIL (`[LyricHidden]`, D1205) and the JVM (`ACC_SYNTHETIC`, D1222) and consumed (`readCarriedBody` through `Tir.Mono`: MSIL D1208, JVM D1232); native builds compile their dependencies from source and have no restored-dependency path to emit or consume them for (#10262).

### Phase 6: contracts across packages

- **6a** Contract entry points and caller-side checks (§10.2) on every
  target, with the blame message.
- **6b** Verifier: imported contracts, per-function level and proof status
  (§10.3); V0001/V0002 per function.

6a and 6b run in parallel. Release after.

  Status of 6b: started (D1180). Slice 1 shipped the interface side: format 9 (readers accept 8) records, per function, the verification level, the proof status (`IfPNone`, `IfPProven(verifier, goalHash)`, `IfPAxiom`) and the `requires:`/`ensures:` clauses as typed TIR with their text and a `complete` flag (a `requires:` the codec cannot record makes the contract incomplete, never absent); local ids are written as slots so the interface hash does not move with unrelated functions. Next: the verifier loads imported contracts from interfaces and applies the call rule (the policy point for Q-TIR-002 defaults to assuming only `Proven` and `Axiom` postconditions for `@proof_required` callers), `lyric prove` records `Proven`, and V0001/V0002 are decided per function. The mode checker's package-level proxy (`checkCrossPackageCallee`) was not reached in production: nothing outside its tests passed it imports.  Slices 2 and 3 (D1181, D1182): the verifier applies imported contracts from interfaces (`importScopeWithInterface`, `Lyric.VerifierIface`), and V0001/V0002 are decided per function for a package known by its interface (qualified, aliased and selector-imported callees; a callee is admitted when it is `@axiom`, `@pure` or at a proof-required level); `lyric prove` reads the interfaces of a project's restored dependencies (D1183, `scripts/ci/prove-imported-interface.sh`); `lyric build` decides V0001/V0002 per function too (D1184); V0002 for a call through a value (a method of a dependency's record, an interface method) is decided on the TIR the pipeline builds, from the callee the checker resolved (D1185); Part 2 (owner rulings of 2026-12-08, D1186, D1216): Q-TIR-002 is confirmed conservative (D1216) and Q-TIR-006 resolved (the template's TIR with its parameters, D1186). Slice 1 (D1187-D1189, D1217): interface format 11 (readers accept 8 to 11) adds the verifier version to the header and each type's `invariant:` clauses (`IfDecl.invariants`; format 10 and older read as unknown; the producer, `Lyric.Tir.Build.buildPackageInvariants`, is D1250: a record's, exposed record's, opaque type's and protected type's clauses are built over the `self` local, a generic type's are recorded over the type's own parameters, `TParam(type, i)`, D1251); `lyric build --prove` or `[build] prove = true` proves each library package as `lyric prove` does and records `IfPProven(verifier, goalHash)` per function, where a function is Proven only when every goal of its own proof discharges and every callee whose postcondition it assumes is Proven at the same verifier version or `@axiom` (`F0056` without a solver, `F0057` on a single-file build); the goal hash covers the function's goals, the same-package functions it reaches and the Proven hashes of imported callees, so a changed callee invalidates its callers; a consumer trusts a `Proven` only at its own `verifierVersion` (D1188).

  Status of 4b: started (D930 is the plan). `Jvm.TirLower` (`lyric-compiler/jvm/tir_lower.l`) lowers a `TFnDecl` to the AST lowering's `LFunc`, per function, by default since D1123 (`lyric build --target jvm --no-via-tir`, `LYRIC_JVM_VIA_TIR=0`, is the AST baseline; `--via-tir` prints the report), with the native census as its template (D520, D859, D898, D909): a function it does not cover stays on the AST path and is counted with its reason, and a lowering whose descriptor differs from the AST one is a fallback, so the two paths interoperate (D932). Lowered so far: scalars and their arithmetic, comparisons and conversions, `if`, `match` on scalars and strings, `while`, `for` over ranges, `String` values and `println` (D933), records of the unit and of other packages (D934, D942), unions and their case patterns, record patterns, destructuring `val` (D935, D937), the symbols of dependencies through the shared interner (`Option`, `Result`; D936), `?`, the `ULong` conversions and loop invariants as TIR passes (D937), `try`/`catch`, `throw`, `panic` and the line number table (D938), `requires:`/`ensures:` from `Tir.Contracts` (D939), unsigned arithmetic and module-level `val`s (D940), the integer overflow panics of D163 (D941), `async func` as the synchronous methods the JVM has (D942), enums (D944), instance methods declared in a record's body (D945), `impl` members and calls through a non-generic interface (D946), generic functions instantiated by `Tir.Mono` under the JVM policy `MonoFunctionsOnly`, which keeps generic types as declared (D947), `String` methods and integer bit operations (D948), `List` values (D949), `Map` values (D981), `out`/`inout` parameters and arguments (D982, D983), lambdas and calls through function values (D984), `toString` of `Double` and `Float` through package helpers (D985), `List` literals (D986), and the bundled packages each from their own TIR (D987), calls of host methods and constructors with plain argument and result types (D988), an opaque type as a reference to its class (D992), the members of a generic type with `T` erased to `Object` and calls of them (D1022), calls through a generic interface (D1023), a `Byte` in a boxed slot and `slice[Byte]` (D1024), interfaces and enums of other packages known to the lookups (D993), `try`/`finally` and `defer` with the finalizer replayed at every exit (D994), `scope`, `spawn` and `await` of a handle (D995), `slice[T]` other than `slice[Byte]` as an `Object[]` of boxed elements (D991), and `Tir.Mono.instancesByPackage`, the placement of an instance in the package that declares its generic that D1001 settles (D989), and the whole bundle built over one interner and monomorphised once, with an instance lowered in the package that calls it (D990: every package's middle end first, then one TIR run, then registration and code generation; the instances package is merged into every unit; a generic of another package is no longer tainted). An `@externTarget` wrapper is emitted from its declaration, so the census counts it as neither lowered nor a fallback (D1049). Then: `String` `indexOf`, `lastIndexOf`, `codeUnitAt`, `normalize` and `isNormalized` (D1050), host calls with `Char` and `Byte` values and reads of public host fields (D1051), `newListWithCapacity` and `List.clear` (D1052), tuples, `T?` in descriptors, `implies` and `??` (D1053), range patterns on `UInt` and `ULong` (D1054), `Unit` locals (D1055), `String + Char`, the checked narrowings to `Char` and `T.default` (D1056), and `array[N, T]` of a primitive element as the typed Java array (D1081). The erasure pass `Lyric.Tir.Erase` (D931) inserts `XConvert(CvErase)` and `XConvert(CvUnerase)` at every crossing of an erased slot, keeping the type on both sides, so every `checkcast` for an erased slot is decided from a type on a node; `scripts/ci/jvm-fallback-report.sh` (D943) is the inventory over JVM CI. The census over all JVM CI (D1122): the three `compiler-self-tests-jvm` jobs build every JVM step through the TIR path with `LYRIC_JVM_TIR_CENSUS_FILE` set and publish the fallbacks, by reason and family, as the `jvm-tir-census-<job>` artifact and in the job summary (`scripts/ci/jvm-fallback-census.sh`; the table of the first run is in `docs/progress/2026-12-05-jvm-tir-fallback-census.md`: 8899 of 10163 functions of the programs and 3712 of 4056 of the bundled packages lower from TIR). Comparing every step with the switch on and off (`scripts/ci/run-ci-job-steps.py`, `scripts/ci/jvm-census-diff.sh`) found the regressions the fixtures missed, fixed with it. The release contract policy (book chapter 17, section 17.4) is `Tir.Contracts`' own on every backend (D1191, #9763: `TFnDecl.requiresPublic`, `releaseElided`), so a release-elided package's functions with clauses no longer stay on the AST path. Named distinct and range types (the wrapper class), their `from`/`tryFrom`/unwrap and inline range parameters lower from TIR (D1192). A `for` over the call of an async generator lowers from TIR, closing the iterator on every exit (D1194; the generator functions themselves stay on the AST path), as do `Unit` parameters, generic methods through an interface and typed arrays in generic records (D1193). Still on the AST path: the `Tir.Mono` instances the builder does not produce (no TIR body, calls of an instance the code generator does not know, generic methods through an interface), `impl`s of an interface of another file or package (the inherited clauses), the long tail of host and builtin calls (`slice[Byte]` at the host boundary, `Char`, `String.indexOf`), `CvRangeCheck`. The default flip is done (D1123: per-function fallback, as native's D859, because the report reaches zero only with phase 5's restored-interface form, #9737), then strict mode (D1124) and the deletion of the AST lowering and its inference (D1125), both behind zero. Part 13 (D1260) clears the families of calls the code generator does not know: instances of an overloaded generic (`__o<i>` names), methods overloaded by parameter count, methods and `impl` members with by-reference parameters, and the `Std.Core` `Option`/`Result` predicates and `unwrapOr`. D1261 links functions overloaded by parameter count; D1262 passes `Byte` places by reference, lowers the operators derived for numeric records, the members of generic `impl`s, arrays of arrays, value-generic and generic opaque types, and the value equality of arrays and tuples. Part 18 (D1339) lowers method calls on union receivers, protected types over a type and a value (`Slots[String, 2]`), `var`s declared in a `spawn` operand, the fields of generic records passed by reference, and `+` with a `String?` operand, and drops their entries from `strictTolerated`. Part 19 (D1360) gives a call of a free generic from an erased member of a generic type an instance at the member's own parameters (`ident[param(Box,0)]`, `Tir.Mono`'s JVM policy only) and emits it, and every instance the AST path made no copy of, from the typed IR (`tirOnlyFunctions`, `erasedInstanceCallee`); the instances of a generic `impl` member are no longer counted as overloads of it (D1367), a closed instance the AST path made no copy of is emitted in the unit whose call needed it (D1368), an array zero above 256 elements or 4096 nodes is `arrayFill(N, zero)` and a loop (D1370), and `strictTolerated` drops the #9916 and #9919 reasons (D1369): it holds `no TIR body` (the dead AST copies) and #9933's "which has no layout"; the deletion of the AST body lowering (D1125) and stage 3 of D1304 wait for the push-run census and for `Lyric.Pipeline.pipeSkipsAstMono`. Part 20 (D1386) takes a float literal as the argument of a `Float range` parameter and refuses two instance heads that reach one JVM method name. Part 20 (D1389) runs `tir_mono_self_test.l` and seventeen other self-tests that no CI script ran, and the verifier no longer applies `closed-type` to the erased instances of D1360. D1387 makes the diagnostics of `Tir.Mono` (`MonoResult.diags`) build errors on the JVM, MSIL and native bridges (`Lyric.Pipeline.pipeMonoDiagnostics`); M0009 stays retired (D393). An instance whose substituted body fails the verifier is M0007 (D1388): `Tir.Mono` runs `Lyric.Tir.Verify` on the instances package of every bundle, at the call that demanded the instance. A carried generic's `inout`/`out` parameter locals are assignable, so `assign-mutable` is no longer exempt (#10004); the `field-exists` exemption for a value-generic opaque type's carried members stays until the interface carries the opaque layout. D1395 makes the JVM take a typed IR function or module value before lowering the AST one (`tirFirstFunc`, `tirModuleValInit`) and adds the interim `LYRIC_JVM_SKIP_AST_MONO` switch (#10007). D1396 removes its two blockers: an instance of a generic `@externTarget` wrapper calls the generic's own wrapper and a typed-IR structural renderer is a demanded function of its unit, so every via-TIR fixture builds with the switch. Part 21 (D1397, D1398) makes the JVM generics batch pass with the switch on: the members of a protected type are lowered from the typed IR first (`tirFirstProtectedMember`, `synchronized`, with the `when:` barrier waited on after the entry checks and the waiters woken on every exit), the pipeline keeps a generic `@externTarget` wrapper for the JVM (`keepGenericExternWrappers`: D1396's premise that the generic's own wrapper exists did not hold, so every program importing `Std.Environment` failed at class load), a demanded instance of a generic async generator is emitted from the typed IR as a generator class and factory (`TirLowerEnv.generatorInstances`), a `Unit` parameter of an instance is an `Object` in its callee, and the functions only the typed IR has are lowered before the package's helpers are emitted. D1406 makes the skip the default for a strict JVM package and removes `LYRIC_JVM_SKIP_AST_MONO`; D1407 asks an `impl` member of an extern interface from the typed IR (a primitive-array member, and one the builder cannot lower, stays on the AST under a tolerated reason, #10051). Record, exposed-record and `impl` methods are asked from the typed IR before the AST lowering (`tirFirstRecordMethod`, `tirFirstImplMethod`). Part 22 (D1408) builds an `impl` member of a non-generic protected type with the type's invariants and lowers it as the locked entry the contract elaborator made of it (`tirTryProtectedMember` falls back to the `impl` member). D1419 lowers the default methods of a non-generic interface from the typed IR, D1421 those of a generic interface (#10064). Part 22 (D1422, D1433) lowers an `impl` member of a host interface that returns an array (`byte[]`, `T[]`): the body returns the Lyric slice and every way out converts it; and one with a `byte[]` parameter, which is boxed once on entry. Part 22 (D1420) lowers the members of the per-value classes of a protected type over a value (`Ring__V3`) from the typed IR: the one generic member is lowered once per class with the value parameter read as the class's value. Still AST-first: extern-interface impl members with a primitive-array parameter other than `byte[]` or a host builtin (#10051), and module value initialisers the typed IR does not take. Part 23 (D1434) stops the checker from recording `isOk`, `value` and the other reserved accessor names as builtins on a host receiver, so the members of a Maven-jar class lower from the typed IR (the third shape of #10051). Part 23 (D1435) lowers the `impl` members of a host interface whose parameters or results are primitive arrays of every element type but `short` from the typed IR, boxing the host's array once on entry and unboxing the result on exit; D1436 refuses an `out` or `inout` parameter (J014) and a `short[]` (J015) of such a member, which crashed at run time on both lowerings. D1437 removes the tolerated reason of the extern-interface `impl` family from strict mode (D1125 step 1). D1438 (D1125 step 2) makes the typed IR the JVM's only body lowering: no function falls back to the AST, `J0010` is unconditional, `LYRIC_JVM_VIA_TIR` and `LYRIC_JVM_TIR_STRICT` are gone and `--no-via-tir` is an error with `--target jvm`; what still reaches the AST expression lowering is the initialisers of `wire` bindings. The AST body lowering is deleted (D1125, step 3): `jvm/codegen/02_exprs.l` to `05_stmts.l` and their inference are gone (34,816 to 15,024 lines in `jvm/codegen/`), a wire the typed IR cannot lower is `J0010` naming it, and `Jvm.Bridge.compileToJar` is the bundled build; nothing of the JVM body lowering reads the AST.

### Exit criteria

The plan is done when: no backend contains a type inference or name lookup
function; `TyError` cannot reach the middle end; every package is consumed
through its interface; the compile-fail corpus passes on every target; and a
cross-package contract violation reports the caller's site and the callee's
clause on MSIL, JVM and native.

### Measuring phases 2 to 5

The acceptance measure for the incremental-build gains of phases 2 to 5 is `scripts/ci/incremental-build-benchmark.sh` (D1538, `benchmarks/incremental_build/`): the `edit` figure of the `single` and `multi` scenarios on each target, and the `dev.selftest.*` figures, against the committed baseline. At the time of D1538 an edit costs the same as a cold build (about 3 to 4 seconds on dotnet and native, 9 on the JVM); a phase that claims an incremental gain states the new figure.

## 14. Diagnostics

| Code | Meaning |
|---|---|
| T0210 | a selective import names a declaration the package does not declare (shipped in phase 1; the "cannot infer" meaning formerly written here is T0224; T0222 is the bare-enum-case ambiguity of D312) |
| T0211 | a dependency's interface names a declaration that cannot be resolved (corrupt or missing dependency) |
| T0212 | a `pub` or `internal` signature names a less-visible type |
| T0213 | a carried body, default or contract references a declaration that is neither public nor a hidden export |
| I0009 | a restored package's interface records a linkage table for the target (§9.5) with no entry for a function the consumer calls (D1552); one code on every backend |
| I0010 | a backend's linkage writer cannot read back the interface it was handed, cannot write the table into it, or (JVM) cannot parse the class file it emitted (D1550) |
| I0011 | the interface declares more overloads of one name and arity than the backend emitted methods; the overload with none has no entry (D1550) |
| I0013 | a restored artifact's package interface does not match its self-hash: it is corrupted or was edited (D1558) |
| I0014 | a restored library's package interface is missing or older than the required format (22 for `.NET`, 16 for the JVM): it was built by an older lyric; rebuild and republish it, then restore (D1565, D1696) |
| W0033 | retired (D311): a name reached only through a whole import of a package that is not re-exported, the warning mode of §4.3's D141 change; such a name is now T0020 |
| T0224 | cannot infer a type argument; write it explicitly |
| T0219 | a name a file sees only through a sibling file's import (§4.1; the warning `W0032` until D300) |
| I0001 | internal: a `TyError` with no diagnostic reached the gate |
| I0002 | internal: the TIR builder found a node the checker did not record |
| I0003 | internal: a pass produced ill-formed TIR |
| I0004 | internal: a backend panicked on verified TIR |
| T0223 | a library's package interface cannot record a declaration (a type the checker did not resolve, `Self` outside an interface) |
| I0005 | internal: an interface did not round-trip |
| I0006 | internal: source a declaration-expansion pass generated does not parse (`Lyric.Projectable`) |
| I0051 | internal: a Method or Field token the MSIL backend predicted does not name its member (D1715, D1716) |

Existing name codes (T0010, T0020, T0097, T0123, T0148) keep their meaning
and move to the resolver. `B0012` is retired with #8690 (§4.1).

## 15. Open questions

- **Q-TIR-001:** Should the `I` internal codes stop the build in release
  builds, or only in CI and `--verify-ir`? (Proposed: I0001, I0002 and
  I0004 always stop the build; I0003 verification runs only in CI,
  self-tests and `--verify-ir` for speed.) Resolved for I0001 in D338: it
  always stops the build, callee positions exempt until the TIR builder. Resolved for I0002 and I0003 in D347: both always stop the build.
- **Q-TIR-002:** May a `@proof_required` caller assume the postcondition of
  a `RuntimeChecked` callee? It is sound for partial correctness; docs/08
  §10.4 currently forbids such calls. Resolved in D1216 (owner, 2026-12-08):
  no; the conservative policy of D1181 stands. Only a `Proven` or `@axiom`
  callee's `ensures:` is assumed.
- **Q-TIR-003:** Should a discharged precondition remove the runtime
  pre-check at that call site?
- **Q-TIR-004:** Is a file-private visibility tier wanted now that imports
  are per file?
- **Q-TIR-005:** An advisory `CallSiteChecker` plugin point for
  library-specific static checks (§10.4).
- **Q-TIR-006:** How does the interface carry a wire or config template
  (docs/58) and a `scope` declaration: the TIR of the expanded form, or the
  TIR of the template with its parameters? Resolved in D1186 (owner,
  2026-12-08): the TIR of the template with its parameters, expanded by
  `Lyric.WireExpand` in the consumer once it consumes TIR. Aspect templates
  are carried as TIR bodies (§9.2) once the weaver consumes TIR; until then
  the contract metadata stays the source of aspect, wire, config and scope
  content, and the interface records no source text for them (D1175).
- **Q-TIR-007:** How does `--target native` consume prebuilt libraries
  (interfaces, linkage table, hidden exports, ABI checks)? Resolved in D1564;
  design in docs/76.

## 16. Relationship to other documents

- docs/76: consumption of these interfaces by `--target native` from prebuilt
  libraries, and what it requires of the format (D1564).
- docs/19: §4 step 2 (the union of imports), the text merge, `B0012`, and §8's
  "no per-file visibility scopes" are superseded by §4.1.
- docs/45: phases 2-5 are superseded by §9; phase 1's v3 emitter is deleted
  with `ContractMetaEmit`.
- D141: the transitive bare-name rule and transitive qualified reach are
  superseded by §4.3.
- docs/41 (self-hosted gap analysis) and docs/59 (deep review): the
  "backends bypass the middle end" and "MSIL/JVM duplication" findings are
  addressed by §6-§8.
- docs/08: §6.1 failure reporting (§10.2) and §10.4's application across
  packages (§10.3).
