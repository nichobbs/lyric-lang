//! lyric/mono.l — self-hosted monomorphizer (Phase 5 §M5.2).
//!
//! Call-site monomorphizer for generic functions.  Specialises same-package
//! generic functions plus any caller-supplied "imported" generic decls
//! (cross-package, opt-in via `monoFileWithImports`) into concrete copies
//! the self-hosted PE/JVM emitter can lower without paramaterised IL.
//!
//! Algorithm:
//!   1. Collect all generic IFunc items from the SourceFile into a lookup map.
//!      Merge any caller-supplied `importedGenDecls` into the same lookup so
//!      cross-package call sites become eligible.
//!   2. Walk non-generic function bodies, rewriting call sites that reference
//!      known generic functions.  At each such call site, infer the concrete
//!      type arguments by unifying the function's TypeExpr parameter types
//!      against the known types of the argument expressions (literals and
//!      variables declared with explicit type annotations).  Explicit
//!      `f[T1, …](args)` type applications bypass inference and carry both
//!      `TAType` and `TAValue` arguments straight into the substitution maps.
//!   3. If all type parameters and value parameters are resolved, compute a
//!      mangled specialised name (e.g. `mapFoo__Int__String`,
//!      `ones__V_3`), queue a SpecRequest, and rewrite the call to use the
//!      specialised name.
//!   4. Process the worklist: for each SpecRequest, substitute the type and
//!      value vars in the generic FunctionDecl's param/ret TypeExprs *and*
//!      in its body, validate any declared `where` bounds against the
//!      substituted types, then walk the specialised body (which may
//!      enqueue further SpecRequests for nested generic calls).
//!   5. Return a MonoResult carrying the rewritten SourceFile (generic IFunc
//!      items removed, specialised items appended) and a rewrites map.
//!
//! Capabilities (#858, docs/41 §9 Band 5):
//!   • Type-level generics (`GPType`) — full call-site inference + explicit
//!     type-app specialisation.
//!   • Value-level generics (`GPValue`) — explicit-type-app specialisation
//!     only.  Each unique value (literal or path) produces a distinct
//!     specialisation keyed by its source text.  Value-param references
//!     are substituted inside the body (EPath sites + TypeArg shapes such
//!     as `Array[Int, N]` / `Foo[Int, N]`).
//!   • Cross-package generics — accepted via `monoFileWithImports`; the
//!     specialised copy is appended to the user's file.  Soundness depends
//!     on the imported function's body referencing only items the user's
//!     compilation unit can resolve (BCL primitives, imported types,
//!     other already-specialised generics).  The wider Band 6 plumbing
//!     of `Lyric.RestoredPackages` is what unlocks consuming non-trivial
//!     stdlib generics across the boundary.
//!   • Constraint validation — best-effort: when a `where T: Marker` bound
//!     is declared and `T` substitutes to a primitive, the marker
//!     vocabulary shared with the type checker (`Add`, `Sub`, `Mul`,
//!     `Div`, `Mod`, `Compare`, `Hash`, `Equals`, `Default` — see
//!     `isKnownDeriveMarker` in `typechecker_checker.l`) is checked
//!     against the primitive's capabilities and an `M0001` diagnostic is
//!     emitted on confirmed mismatch (e.g. `String` against `Div`).
//!     Non-primitive concrete types accept silently — the type checker's
//!     `checkBoundsSatisfied` (T0108) owns `@derive`-list and interface
//!     satisfaction, which need the symbol table.
//!
//! Limitations (still Phase 5 bootstrap grade):
//!   • Type inference covers literals, explicitly-annotated variables,
//!     function parameters, structural binary ops, same-package
//!     function-call returns (after substituting inferred or explicit
//!     type args, including default methods on impl / interface
//!     blocks), and field projections into same-package records.
//!     Lambdas, BCL method returns, and impl-block dispatch via the
//!     type-class targeting layer still fall through to un-specialised
//!     — those call sites stay generic in the emitted IL, which is
//!     correct only for imported generics (which use real CLR
//!     generics).  A call site whose type arguments this inference leaves
//!     unbound takes them from the type checker's resolved type arguments
//!     for the call (`SymbolTable.genericCallTypeArgSites`, #7865) when the
//!     checker recorded closed ones, before any Object default or `M0002`.
//!   • Constraint dispatch (re-routing a `T.compare(x)` call inside a
//!     specialised body to the concrete type's compare implementation) is
//!     not yet implemented — it relies on cross-package symbol resolution
//!     (`docs/41` §9 Band 6) and the trait dispatch table emitted by the
//!     F# bootstrap compiler today.
package Lyric.Mono

import Std.Core
import Std.Collections
import Std.String as Str
import Lyric.Lexer
import Lyric.Parser

// ─────────────────────────────────────────────────────────────────────────────
// §1. Public types
// ─────────────────────────────────────────────────────────────────────────────
/// A specialisation to re-check (#7842): `specDecl` is the generic with its
/// type arguments substituted throughout, named `specName`, its body as this
/// pass received it.  `originPkg` is the package the generic is declared in,
/// "" for the file being specialised.  The generic's own declaration has the
/// span `specDecl.span`.
pub record UnsignedSpecRequest {
  specName: String
  originPkg: String
  specDecl: FunctionDecl
  subst: Map[String, TypeExpr]
  valueSubst: Map[String, Expr]
  /// The call that first required the specialisation.
  callSpan: Span
  /// The generic bounds a type parameter by an operator marker (`Add`,
  /// `Sub`, `Mul`, `Div`, `Mod`, `Compare`) and this specialisation binds it
  /// to a type that is not a scalar primitive (#7996, #8017).  The body's
  /// operators on that parameter are lowered per type (a distinct type, a
  /// homogeneous numeric record), which only the specialised body's own
  /// check can record, so `Lyric.Pipeline` re-checks it.
  opBound: Bool = false
}

/// Result of the monomorphisation pass.
pub record MonoResult {
  /// Rewritten SourceFile: generic IFunc items are removed, specialised
  /// IFunc items are appended, and call sites in non-generic items are
  /// rewritten to use the specialised names.
  file: SourceFile
  /// Maps generic function names to the last-seen specialised name (for
  /// downstream diagnostics; not needed for correctness).
  rewrites: Map[String, String]
  /// Monomorphisation diagnostics:
  ///   • `M0001` — a concrete type argument fails its declared
  ///     `where T: Marker` constraint.
  ///   • `M0002` — a call site targeting a same-package generic could not
  ///     be rewritten to a specialisation; the generic's declaration is
  ///     erased from the output, so the surviving call would be a dangling
  ///     reference at codegen (a silent runtime crash before this
  ///     diagnostic existed — docs/59 §5.2 B2).
  ///   • `M0003` — the specialisation worklist exhausted its budget
  ///     (unbounded recursive instantiation), formerly a compiler panic.
  ///   • `M0004` — a call site targeting an IMPORTED generic (e.g. a stdlib
  ///     `Result`/`Map`-consuming function) could not have its type
  ///     argument(s) inferred, and the callee's parameter shape makes the
  ///     usual Object-defaulted fallback specialisation unsafe (a runtime
  ///     `InvalidCastException`/`ClassCastException` or "match not
  ///     exhaustive" panic before this diagnostic existed — #5970).
  /// Inference gaps on calls to IMPORTED generics whose parameter shape
  /// tolerates the erased `Object` ABI (e.g. a plain `slice`/`Array`
  /// parameter — real CLR/JVM array, reference-type covariance) still fall
  /// back silently to an `Object`-defaulted specialisation, same as before
  /// #5970 — that remains the conservative behaviour by design for those.
  /// The bridges route this list through `reportAndAbort` so M-errors abort
  /// codegen the same way parse/type-check/mode-check diagnostics do.
  diagnostics: List[Diagnostic]
  /// Each specialisation whose type arguments mention `UInt` or `ULong`
  /// (#7842).  A generic body is type-checked once, over its type
  /// parameters, so an operand typed `T` is only known to be unsigned in the
  /// specialisation.  `Lyric.Pipeline` re-checks each of these and passes the
  /// conversions the checker records for it back in as `specSites`.
  unsignedSpecs: List[UnsignedSpecRequest]
  /// Each specialisation binding a type parameter to a named type or a tuple,
  /// which `==` in its body may compare by structure (D172).  `Lyric.Pipeline`
  /// re-checks those whose body uses `==`/`!=`, so the comparison is lowered
  /// as the bound type's.
  structSpecs: List[UnsignedSpecRequest]
  /// Each specialisation whose type arguments mention `Char` (#9089).  A
  /// backend that cannot tell a `Char` from an `Int` (native) needs the
  /// stringified `Char` operands of its body marked, which only a check of
  /// the specialisation records; `Lyric.Pipeline` re-checks those that may
  /// stringify a value when it builds for such a backend.
  charSpecs: List[UnsignedSpecRequest] = newList()
  /// Each specialisation of a generic declared in another package, its body
  /// as it was before its calls were rewritten.  That package's type checker
  /// resolved the body's method calls, so `Lyric.Pipeline` re-checks those
  /// whose dispatch depends on it in that package's scope.
  foreignSpecs: List[UnsignedSpecRequest]
  // ─────────────────────────────────────────────────────────────────────────────
  // §2. Internal state
  // ─────────────────────────────────────────────────────────────────────────────
}

record SpecRequest {
  specName: String
  baseDecl: FunctionDecl
  subst: Map[String, TypeExpr]
  valueSubst: Map[String, Expr]
  callSpan: Span
  opBound: Bool
  opOverflow: Bool
}

record MonoState {
  /// Same-package module-level `val` declared types, keyed by simple
  /// name — only entries with an explicit type ANNOTATION (`ValDecl.ty`)
  /// are populated; an unannotated module-level binding stays uninferable
  /// here, same "safe degradation" philosophy the rest of this file uses.
  /// Used by `inferExprTE`'s `EPath` case so a generic call passing a
  /// module-level value as an argument (`monitorEnter(jobHandleCounter)`)
  /// can infer its type argument — before this, `env` was seeded only from
  /// function parameters/locals, so ANY same-package generic call whose
  /// argument was a module-level `val` silently failed to specialise
  /// (#6594).
  moduleValTypes: Map[String, TypeExpr]
  /// Generic functions defined in this package (callable from anywhere
  /// in the file).  Used to look up specialisation candidates.
  genDecls: Map[String, FunctionDecl]
  /// All functions visible to the file (same-package + cross-package
  /// imports merged through `monoFileWithImports`).  Used by
  /// `inferExprTE` to look up the return type of a callee when
  /// inferring type arguments through nested calls (#349).
  funcDecls: Map[String, FunctionDecl]
  /// Same-package record decls (and exposed records), keyed by simple
  /// name.  Used by `inferExprTE` to resolve field projections
  /// (`recv.field`) to the field's declared TypeExpr, after
  /// substituting the record's generic parameters with the receiver's
  /// concrete type arguments (#349).
  recordDecls: Map[String, RecordDecl]
  /// Interface decls visible to the file (same-package + cross-package
  /// imports), keyed by simple name.  Used by `inferExprTE` to resolve a
  /// method-call return type (`recv.method(...)`) when `recv` is an
  /// interface-typed value, after substituting the interface's generic
  /// parameters with the receiver's concrete type arguments (#3813).
  ifaceDecls: Map[String, InterfaceDecl]
  /// Same-package distinct/range-subtype decls (`type Age = Int range 0
  /// ..= 150`), keyed by simple name.  Used by `inferCallReturnTE` to
  /// recognise the compiler-synthesised static factories `Type.from(x)` /
  /// `Type.tryFrom(x)` (#1501) — these dispatch directly on the type NAME
  /// rather than through normal method resolution, so `recv` never
  /// resolves to a value the general inferer can see through (#5841).
  distinctDecls: Map[String, DistinctTypeDecl]
  /// Simple names of same-package `union`, `enum`, `opaque` and `protected`
  /// type decls (#6774, #7162). `indexExprToTypeArgMono`
  /// consults this — alongside `recordDecls`/`ifaceDecls`/`distinctDecls` — to
  /// recognise an explicit type-application call site (`f[MyUnion](x)`) whose
  /// type argument names a union: without it, a union type argument failed the
  /// "is this actually a type" whitelist and the call silently fell through
  /// UNCHANGED (never reaching `noteUnspecialisableLocalCall`), leaving a
  /// dangling reference to a generic Phase 2 erases.
  unionDecls: Map[String, Bool]
  /// Simple names of same-package `extern type` decls (#6891).
  /// `indexExprToTypeArgMono` consults this alongside `recordDecls`/
  /// `ifaceDecls`/`distinctDecls`/`unionDecls` to recognise an explicit
  /// type-application call site (`f[JExternClient](x)`) whose type argument
  /// names an extern type: without it, an extern-type argument failed the
  /// "is this actually a type" whitelist and the call silently fell through
  /// UNCHANGED (never reaching `noteUnspecialisableLocalCall`), leaving a
  /// dangling reference to a generic Phase 2 erases — the exact #6774
  /// failure mode `unionDecls` was added to close, for a different item
  /// kind.
  externTypeDecls: Map[String, Bool]
  /// Simple names of top-level generic functions declared in THIS file
  /// that Phase 2 will drop from the output (neither `@externTarget`-kept
  /// nor `@axiom`).  A call site still referencing one of these after the
  /// rewrite failed to specialise would reference a function that no
  /// longer exists at codegen; `M0002` fires instead of the former silent
  /// dangling-reference miscompile (docs/59 §5.2 B2).
  droppedLocalGenerics: Map[String, Bool]
  /// Cross-package function names whose imported candidates have
  /// genuinely differing signatures (#5843/#5961/#5962), keyed to every
  /// distinct-signature candidate collected under that bare name.  Never
  /// populated for a name a same-package local shadows (#5961 — the local
  /// is what the type checker resolves at every call site, so the
  /// ambiguity among imports of that name is moot).  Superseding the prior
  /// "evict the name from `funcDecls`/`genDecls` entirely" degradation
  /// (which pushed every ambiguous call onto the Object-fallback
  /// specialisation path — a path that crashes at runtime against a real
  /// generic instantiation, not just an inference dead end): inference
  /// paths consult this table to resolve the correct candidate AT EACH
  /// CALL SITE (by argument count, then by argument type), only falling
  /// back to the Object-defaulted degradation when a call site is
  /// genuinely irresolvable (e.g. an untyped argument).  See
  /// `resolveAmbiguousOverload`.
  ambiguousFuncOverloads: Map[String, List[FunctionDecl]]
  /// The root file's direct imports, for breaking a tie in
  /// `resolveAmbiguousOverload`: a whole import `P` is keyed `P`, a
  /// selective `P.{f}` is keyed `P#f`.  Two imported functions can share a
  /// bare name when only one of their packages is imported by the file
  /// (the other reaches Mono through the stdlib bundle or a transitive
  /// dependency); the type checker resolves the call to the imported one
  /// (docs/01 §9.2), so Mono prefers it too.
  rootImports: Map[String, Bool]
  /// The imports of each package whose generic bodies Mono specialises, from
  /// their `originImportsAnnotationName()` annotations, keyed like
  /// `rootImports` behind the declaring package and a `|`: `P|Q` for a whole
  /// import of `Q` by `P`, `P|Q#f` for a selective one.  Breaks the same tie
  /// as `rootImports` inside a body specialised from `P`.
  originImports: Map[String, Bool]
  /// Every union-case (and generic-record) inference-only constructor synth
  /// visible to the file, keyed by bare case name, WITHOUT the first-wins
  /// collapse `funcDecls` applies (#6669). `funcDecls`/`genDecls` only ever
  /// keep one representative per bare name, so a same-named case belonging
  /// to a DIFFERENT union than the one actually being matched could
  /// silently win the bare-name lookup and donate its (wrong) field types
  /// into `env`. `bindPatternEnvMono`'s `PConstructor` arm consults this
  /// table instead, filters candidates down to the ones whose declared
  /// owning type actually matches the scrutinee (or the pattern's own
  /// qualifier), and only binds fields when exactly one candidate survives
  /// — never guessing among an unresolved tie. See `addCtorCandidateMono`.
  ctorCandidates: Map[String, List[FunctionDecl]]
  /// Qualified call spellings of imported generics, keyed
  /// `"<qualifier>.<name>"` (every qualifier the file's imports make valid
  /// for the declaring package: its full path, its `as` alias, and its last
  /// segment), mapped to the bare name the generic is registered under in
  /// `genDecls` (D-progress-946).  The bare name is the generic's own name
  /// when that name resolves to the same declaration, otherwise a synthetic
  /// `<name>__in__<Pkg_Path>` alias registered alongside it, so two packages'
  /// same-named generics never collide.  `rewriteExpr` routes a qualified
  /// call through this table and then through the ordinary bare-name
  /// inference and specialisation path.
  qualifiedGenNames: Map[String, String]
  /// The type each call expression's POSITION expects, keyed by
  /// `spanKeyMono` of the call's span (D-progress-947): an annotated
  /// binding's initializer, a `return` value or trailing expression (the
  /// enclosing function's declared return type), an assignment to a typed
  /// variable, or an argument to a parameter of known type.  Recorded
  /// through parentheses, `if`/`match` arms and block tails by
  /// `markExpectedMono` before the position is rewritten, and consulted when
  /// a generic call's arguments leave some type parameter unbound: the
  /// generic's declared return type is unified with the expected type, so a
  /// type parameter that appears only in the return type (`stay[M, E](m)`,
  /// `heading[Msg](...)`) is inferred from context.
  expectedAt: Map[String, TypeExpr]
  /// The keys added to `expectedAt`, in order: a specialisation of a generic body drops the ones its own rewrite added once it is
  /// done, since every specialisation of the body shares its source spans.
  expectedKeys: List[String]
  /// Declared return type of each enclosing function/lambda being
  /// rewritten, innermost last (`None` for an unannotated lambda).
  returnTEs: List[Option[TypeExpr]]
  /// Origin package of the body being rewritten, innermost last: "" for the
  /// file's own items and local generics, the declaring package for a
  /// specialised copy of an imported generic.  `spanKeyMono` prefixes it,
  /// because an imported body's spans are offsets into ANOTHER package's
  /// source and can equal offsets in this file.
  originScope: List[String]
  /// Validated record `.copy(...)` sites from the type checker, keyed by
  /// `recordCopySiteKey`; `rewriteExpr` desugars each into a constructor
  /// call (`desugarRecordCopyMono`).
  copySites: Map[String, RecordCopySite]
  /// Cross-package function values from the type checker, keyed like
  /// `copySites`; `rewriteExpr` replaces each with its forwarding lambda
  /// (D-progress-963).
  funcRefSites: Map[String, FuncRefSite]
  /// Widened function-value call arguments from the type checker; each is
  /// rewritten to `arg.<method>()` once (D-progress-964).
  argConversionSites: Map[String, ArgConversionSite]
  /// The function type of each lambda that stands for another package's
  /// function (D-progress-963), keyed by `recordCopySiteKey` of the lambda's
  /// span, so a generic call or record taking one infers from it.
  lambdaTypes: Map[String, TypeExpr]
  /// The checked result type of each qualified or method call
  /// (D-progress-969), keyed by `recordCopySiteKey` of the call's span: the
  /// fallback when `inferCallReturnTE` cannot see the callee's signature
  /// (another package's non-generic function).
  callResultTypes: Map[String, TypeExpr]
  /// The checked type of each unannotated local binding the type checker
  /// needs spelled out (`SymbolTable.localBindingTypeSites`): a function-valued
  /// one (#7711) or an open one whose uses fixed its type arguments (#7788).
  /// Keyed by `recordCopySiteKey` of the initializer's span; `rewriteBinding`
  /// makes it the binding's annotation.  A tuple literal matched directly is
  /// keyed the same way; `tupleScrutineeTypedMono` binds it through a local
  /// annotated with the type (#7863).
  localBindingTypeSites: Map[String, TypeExpr]
  /// Each call through a function value the type checker typed
  /// (`SymbolTable.funcValueCallSites`), keyed by `recordCopySiteKey` of the
  /// call's span; `funcValueCallMono` calls it through a local annotated with
  /// the callee's type (#7716).
  funcValueCallSites: Map[String, FuncValueCallSite]
  /// Each name a tuple pattern binds that the type checker typed
  /// (`SymbolTable.tuplePatternBindingSites`), keyed by `recordCopySiteKey` of
  /// the binding's span; `renameTuplePatternBindingsMono` binds it through a
  /// local annotated with the element type (#7728).
  tuplePatternBindingSites: Map[String, TuplePatternBindingSite]
  /// Each `for` iterable the type checker typed from an extern type's host
  /// collection protocol (`SymbolTable.externHostLoopSites`, D302), keyed by
  /// `recordCopySiteKey` of the iterable's span; the loop is rewritten to
  /// iterate `__lyric_host_iter(<iterable>)`, which the backends lower
  /// through the host's `IEnumerable` / `Iterable` instead of guessing the
  /// protocol from the erased runtime type.
  externHostLoopSites: Map[String, Int]
  /// Each list literal the type checker typed with no collection type
  /// expected of it (`SymbolTable.listLiteralTypeSites`), keyed by
  /// `recordCopySiteKey` of the literal's span; `listLiteralTypedMono` binds
  /// it through a local annotated with its checked type (#7818).
  listLiteralTypeSites: Map[String, ListLiteralTypeSite]
  /// Each operand evaluated before an `await` or a `?` whose type the type
  /// checker recorded (`SymbolTable.hoistOperandTypeSites`), keyed by
  /// `recordCopySiteKey` of the operand's span; `hoistOperandTypedMono`
  /// binds it through a local annotated with that type (#7823).
  hoistOperandTypeSites: Map[String, HoistOperandTypeSite]
  /// Each call whose arguments the type checker found must be evaluated into
  /// temporaries to run in source order (`SymbolTable.argOrderSites`, D171),
  /// keyed by `recordCopySiteKey` of the call's span; `argOrderCallMono`
  /// rewrites it.
  argOrderSites: Map[String, ArgOrderSite]
  /// The type arguments the type checker resolved for each call to a generic
  /// function (`SymbolTable.genericCallTypeArgSites`), keyed by
  /// `recordCopySiteKey` of the callee's span.  A call whose type arguments
  /// this pass cannot infer from its argument expressions takes the unbound
  /// ones from here (`fillCheckedTypeArgsMono`, #7865).
  genericCallTypeArgSites: Map[String, GenericCallTypeArgsSite]
  /// The value generic parameters the type checker bound for each call to a
  /// value-generic function from its array arguments' lengths
  /// (`SymbolTable.valueGenericCallSites`, D167 item 6), keyed like
  /// `genericCallTypeArgSites`.
  valueGenericCallSites: Map[String, Map[String, Int]]
  /// The types the type checker gave each lambda's unannotated parameters
  /// (`SymbolTable.lambdaParamTypeSites`), keyed by `recordCopySiteKey` of the
  /// lambda's span; the `ELambda` rewrite writes each onto its parameter as
  /// the annotation (#7865).
  lambdaParamTypeSites: Map[String, LambdaParamTypesSite]
  /// Counter for the fresh locals a copy desugar binds (length = next id).
  copyTicker: List[Int]
  seenSpecs: Map[String, Bool]
  allSpecs: List[SpecRequest]
  /// The conversions the type checker recorded for each specialisation it
  /// re-checked, keyed by specialisation name (#7842); see
  /// `MonoResult.unsignedSpecs`.
  specSites: Map[String, Map[String, ArgConversionSite]]
  /// The `specSites` entry of each specialised body being rewritten,
  /// innermost last (an empty map for a body with none).
  activeSpecSites: List[Map[String, ArgConversionSite]]
  unsignedSpecs: List[UnsignedSpecRequest]
  structSpecs: List[UnsignedSpecRequest]
  charSpecs: List[UnsignedSpecRequest]
  foreignSpecs: List[UnsignedSpecRequest]
  /// The generic record whose in-body methods are being rewritten (empty
  /// outside one).  A generic call whose type arguments name the record's own
  /// type parameters cannot become a top-level specialisation, which has no
  /// such parameter in scope; it is specialised as a method of the record
  /// instead (`memberSpecCallMono`, #8271, #8370).
  enclosingRec: List[RecordDecl]
  /// Same-package protected types by simple name, for `inferMethodReturnTE`
  /// to type a call of one of their entries or functions (#7531).
  protectedDecls: Map[String, ProtectedTypeDecl]
  /// Those methods, appended to the record once its own methods are rewritten.
  memberSpecs: List[FunctionDecl]
  /// The generic protected type whose members are being rewritten, and the
  /// functions added to it for calls at its type parameters.
  enclosingProtected: List[ProtectedTypeDecl]
  protectedMemberSpecs: List[FunctionDecl]
  diags: List[Diagnostic]
}

func newMonoState(
  moduleValTypes: in Map[String, TypeExpr],
  genDecls: in Map[String, FunctionDecl],
  funcDecls: in Map[String, FunctionDecl],
  recordDecls: in Map[String, RecordDecl],
  ifaceDecls: in Map[String, InterfaceDecl],
  distinctDecls: in Map[String, DistinctTypeDecl],
  unionDecls: in Map[String, Bool],
  externTypeDecls: in Map[String, Bool],
  droppedLocalGenerics: in Map[String, Bool],
  ambiguousFuncOverloads: in Map[String, List[FunctionDecl]],
  ctorCandidates: in Map[String, List[FunctionDecl]],
  qualifiedGenNames: in Map[String, String],
  copySites: in Map[String, RecordCopySite],
): MonoState {
  MonoState(
    moduleValTypes = moduleValTypes,
    genDecls = genDecls,
    funcDecls = funcDecls,
    recordDecls = recordDecls,
    ifaceDecls = ifaceDecls,
    distinctDecls = distinctDecls,
    unionDecls = unionDecls,
    externTypeDecls = externTypeDecls,
    droppedLocalGenerics = droppedLocalGenerics,
    ambiguousFuncOverloads = ambiguousFuncOverloads,
    rootImports = newMap(),
    originImports = newMap(),
    ctorCandidates = ctorCandidates,
    qualifiedGenNames = qualifiedGenNames,
    expectedAt = newMap(),
    expectedKeys = newList(),
    returnTEs = newList(),
    originScope = singletonStrMono(""),
    copySites = copySites,
    funcRefSites = newMap(),
    argConversionSites = newMap(),
    lambdaTypes = newMap(),
    callResultTypes = newMap(),
    localBindingTypeSites = newMap(),
    funcValueCallSites = newMap(),
    tuplePatternBindingSites = newMap(),
    externHostLoopSites = newMap(),
    listLiteralTypeSites = newMap(),
    hoistOperandTypeSites = newMap(),
    argOrderSites = newMap(),
    genericCallTypeArgSites = newMap(),
    valueGenericCallSites = newMap(),
    lambdaParamTypeSites = newMap(),
    copyTicker = newList(),
    seenSpecs = newMap(),
    allSpecs = newList(),
    specSites = newMap(),
    activeSpecSites = newList(),
    unsignedSpecs = newList(),
    structSpecs = newList(),
    charSpecs = newList(),
    foreignSpecs = newList(),
    enclosingRec = newList(),
    protectedDecls = newMap(),
    memberSpecs = newList(),
    enclosingProtected = newList(),
    protectedMemberSpecs = newList(),
    diags = newList()
  )
}

// Append `decl` to `table[decl.name]`'s candidate list (#6669), deduping
// against any existing candidate with the same structural signature so the
// same synth re-collected from two merge passes (e.g. a local union's ctor
// AND that same package re-imported) doesn't accumulate duplicate entries.
func addCtorCandidateMono(table: in Map[String, List[FunctionDecl]], decl: in FunctionDecl): Unit {
  val sigKey = funcSigKeyMono(decl)
  match mapGet(table, decl.name) {
    case None -> {
      val lst: List[FunctionDecl] = newList()
      lst.add(decl)
      table.add(decl.name, lst)
    }
    case Some(lst) -> {
      var isDup = false
      var i = 0
      while i < lst.count {
        if funcSigKeyMono(lst[i]) == sigKey {
          isDup = true
        }
        i = i + 1
      }
      if not isDup {
        lst.add(decl)
      }
    }
  }
}

// #349: collect generic IFunc methods nested inside `interface I { … }`
// blocks so the inferer (and the specialisation worklist) can see
// generic default methods that the bootstrap F# compiler dispatches
// through CLR runtime generics.  Only default-bodied (`IMFunc`)
// methods are candidates; pure signatures (`IMSig`) are abstract.
func collectIfaceGenerics(
  decl: in InterfaceDecl,
  genDecls: in Map[String, FunctionDecl],
  funcDecls: in Map[String, FunctionDecl],
): Unit {
  var i = 0
  while i < decl.members.count {
    match decl.members[i] {
      case IMFunc(fdecl) -> {
        if not funcDecls.containsKey(fdecl.name) {
          funcDecls.add(fdecl.name, fdecl)
        }
        match fdecl.generics {
          case Some(_) -> {
            if not genDecls.containsKey(fdecl.name) {
              genDecls.add(fdecl.name, fdecl)
            }
          }
          case None -> ()
        }
      }
      case _ -> ()
    }
    i = i + 1
  }
}

// #349: collect generic IFunc methods nested inside `impl T for X { … }`
// blocks.  Mirror of collectIfaceGenerics — see that comment.
func collectImplGenerics(
  decl: in ImplDecl,
  genDecls: in Map[String, FunctionDecl],
  funcDecls: in Map[String, FunctionDecl],
): Unit {
  var i = 0
  while i < decl.members.count {
    match decl.members[i] {
      case IMplFunc(fdecl) -> {
        if not funcDecls.containsKey(fdecl.name) {
          funcDecls.add(fdecl.name, fdecl)
        }
        match fdecl.generics {
          case Some(_) -> {
            if not genDecls.containsKey(fdecl.name) {
              genDecls.add(fdecl.name, fdecl)
            }
          }
          case None -> ()
        }
      }
      case _ -> ()
    }
    i = i + 1
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §3. Synthetic span / path helpers
// ─────────────────────────────────────────────────────────────────────────────
func synPos(): Position {
  Position(offset = 0, line = 1, column = 1)
}

func synSpan(): Span {
  Span(startPos = synPos(), endPos = synPos())
}

/// True for the copy of a private non-generic helper that
/// `Lyric.ContractElaborator.carryPrivateGenerics` hands over under its
/// package-unique `__priv_` name: a function with a body, no type parameters
/// and an origin package, which this pass specialises (once) wherever a
/// carried body calls it.
pub func isCarriedPlainMono(decl: in FunctionDecl): Bool {
  val noGenerics = match decl.generics { case Some(_) -> false; case None -> true }
  val hasBody = match decl.body { case Some(_) -> true; case None -> false }
  noGenerics and hasBody and Str.startsWith(decl.name, "__priv_") and originPkgOf(decl.annotations).length > 0
}

/// `decl` annotated with the imports of the package it was declared in
/// (`originImportsAnnotationName()`): `P` for a whole import, `P::f` for a
/// name imported selectively.  Left as it is when `imports` is empty or the
/// annotation is already present.
pub func withOriginImportsMono(decl: in FunctionDecl, imports: in List[String]): FunctionDecl {
  if imports.count == 0 or hasMarkerAnnotation(decl.annotations, originImportsAnnotationName()) {
    return decl
  }
  val anns: List[Annotation] = newList()
  for a in decl.annotations {
    anns.add(a)
  }
  val segs: List[String] = newList()
  segs.add(originImportsAnnotationName())
  val args: List[AnnotationArg] = newList()
  for imp in imports {
    args.add(ALiteral(value = AVString(value = imp, span = decl.span), span = decl.span))
  }
  anns.add(Annotation(name = ModulePath(segments = segs, span = decl.span), args = args, span = decl.span))
  decl.copy(annotations = anns)
}

/// `decl` tagged with its origin package (`originAnnotationName()`).  An empty
/// `pkgName`, or a decl already tagged, is returned unchanged.
pub func withOriginPkgMono(decl: in FunctionDecl, pkgName: in String): FunctionDecl {
  if pkgName.length == 0 or originPkgOf(decl.annotations).length > 0 {
    return decl
  }
  val anns: List[Annotation] = newList()
  var ai = 0
  while ai < decl.annotations.count {
    anns.add(decl.annotations[ai])
    ai = ai + 1
  }
  val segs: List[String] = newList()
  segs.add(originAnnotationName())
  val args: List[AnnotationArg] = newList()
  args.add(ALiteral(value = AVString(value = pkgName, span = decl.span), span = decl.span))
  anns.add(Annotation(name = ModulePath(segments = segs, span = decl.span), args = args, span = decl.span))
  FunctionDecl(
    docComments = decl.docComments,
    annotations = anns,
    visibility = decl.visibility,
    isAsync = decl.isAsync,
    name = decl.name,
    generics = decl.generics,
    params = decl.params,
    ret = decl.ret,
    whereClause = decl.whereClause,
    contracts = decl.contracts,
    body = decl.body,
    span = decl.span
  )
}

func singleSegPath(name: in String): ModulePath {
  val segs: List[String] = newList()
  segs.add(name)
  ModulePath(segments = segs, span = synSpan())
}

// The callee `fn` of a call renamed to the specialisation `name`.  A path keeps
// its own span, which is what the checker keyed the callee's resolved
// declaration by (`calleeSites`, D336): an alias-qualified call (`C.f`) is
// flattened to a path whose span is its head's, not the whole expression's.
func renamedCalleeExpr(name: in String, fn: in Expr): Expr {
  match fn.kind {
    case EPath(p) -> {
      val segs: List[String] = newList()
      segs.add(name)
      Expr(kind = EPath(path = ModulePath(segments = segs, span = p.span)), span = fn.span)
    }
    case _ -> singleSegPathExpr(name, fn.span)
  }
}

func singleSegPathExpr(name: in String, span: in Span): Expr {
  val segs: List[String] = newList()
  segs.add(name)
  val path = ModulePath(segments = segs, span = span)
  Expr(kind = EPath(path = path), span = span)
}

// ─────────────────────────────────────────────────────────────────────────────
// §4. TypeExpr key (for mangled specialisation names)
// ─────────────────────────────────────────────────────────────────────────────
func typeExprKey(te: in TypeExpr): String {
  match te.kind {
    case TRef(path) -> identSafePathKey(path.segments)
    case TGenericApp(h, gargs) -> identSafePathKey(h.segments) + "_" + typeArgListKey(gargs)
    case TUnit -> "Unit"
    case TNever -> "Never"
    case TSelf -> "Self"
    // The length is part of the type: `array[2, Int]` and `array[3, Int]`
    // are different specialisations.
    case TArray(sz, elem) -> "Arr" + typeArgListKey(singleTypeArg(sz)) + "_" + typeExprKey(elem)
    case TSlice(elem) -> "Slice_" + typeExprKey(elem)
    case TNullable(inner) -> "Nullable_" + typeExprKey(inner)
    case TTuple(ts) -> "Tup_" + typeExprListKey(ts)
    case TFunction(ps, r) -> "Fn_" + typeExprListKey(ps) + "_" + typeExprKey(r)
    case TParen(inner) -> typeExprKey(inner)
    case TRefined(p, _) -> identSafePathKey(p.segments)
    case TError -> "Err"
  }
}

func pathSegsKey(segs: in List[String]): String {
  var acc = ""
  var i = 0
  while i < segs.count {
    if i > 0 {
      acc = acc + "."
    }
    acc = acc + segs[i]
    i = i + 1
  }
  acc
}

// #6773: a mangled specialisation name must be a valid bare JVM/MSIL
// identifier -- no `.` characters. `Lyric.AliasRewriter` routinely expands a
// short type reference to its fully-qualified `TRef` (`Mf.MavenEntry` ->
// `Lyric.Manifest.MavenEntry`), and such qualified annotations are pervasive
// in this codebase, so `pathSegsKey`'s dot-joined form leaking into
// `typeExprKey`/`valueExprKey` produced a mangled name like
// `isSome__Lyric.Cli.ResolvedManifestDeps`. Because that SAME string names
// both the specialised declaration and every rewritten call site, JVM
// codegen's declaration-side emission (which must strip everything up to the
// last `.`, per JVMS 4.2.2) and the call-site's `invokestatic` (which used
// the untouched dotted string) silently disagreed on the real method name.
// Sanitizing here -- the single place a qualified path's segments become
// part of an identifier-safe mangled key -- means declaration and call site
// are built from the same already-dot-free string, so they can no longer
// diverge; `renderTypeExpr`'s human-readable diagnostic text (which wants
// the real dotted name) and the plain path-equality check on `pathSegsKey`
// deliberately keep calling `pathSegsKey` directly, unaffected by this.
func identSafePathKey(segs: in List[String]): String {
  Str.replace(pathSegsKey(segs), ".", "_")
}

// The bare (last-segment) name of a TypeExpr's head, when it has one —
// `MyUnion` for `TRef(MyUnion)` / `TGenericApp(MyUnion, […])`, unwrapping
// `TParen`/`TNullable` transparently.  Used by `bindPatternEnvMono`'s
// `PConstructor` arm (#6669) to verify a case-registry lookup's resolved
// owner actually matches the type being pattern-matched, rather than
// trusting a first-wins bare-name hit.  `None` for any other TypeExpr shape
// (tuple, slice, function, …) — those never name a union/record owner.
func typeExprHeadNameMono(te: in TypeExpr): Option[String] {
  match te.kind {
    case TRef(path) -> if path.segments.count > 0 { Some(value = path.segments[path.segments.count - 1]) } else { None }
    case TGenericApp(h, _) -> if h.segments.count > 0 { Some(value = h.segments[h.segments.count - 1]) } else { None }
    case TParen(inner) -> typeExprHeadNameMono(inner)
    case TNullable(inner) -> typeExprHeadNameMono(inner)
    case _ -> None
  }
}

// Extracts a `TGenericApp`'s type-argument list, unwrapping a `TParen`/
// `TNullable` wrapper first -- mirrors `typeExprHeadNameMono`'s own
// recursion so a parenthesized generic type expression (`(Box[T])`) yields
// its real args instead of silently degrading to an empty list (which would
// otherwise leave an unresolved type parameter unsubstituted, review finding
// on #6743's `PRecord` arm).
func genericAppArgsMono(te: in TypeExpr): List[TypeArg] {
  match te.kind {
    case TGenericApp(_, a) -> a
    case TParen(inner) -> genericAppArgsMono(inner)
    case TNullable(inner) -> genericAppArgsMono(inner)
    case _ -> newList()
  }
}

func singleTypeArg(a: in TypeArg): List[TypeArg] {
  val xs: List[TypeArg] = newList()
  xs.add(a)
  xs
}

func typeArgListKey(args: in List[TypeArg]): String {
  var acc = ""
  var i = 0
  while i < args.count {
    if i > 0 {
      acc = acc + "_"
    }
    match args[i] {
      case TAType(te) -> {
        acc = acc + typeExprKey(te)
      }
      case TAValue(e) -> {
        acc = acc + "V" + valueExprKey(e)
      }
    }
    i = i + 1
  }
  acc
}

// Mangle a value-generic argument expression into a stable identifier
// fragment.  Covers the literal forms the type checker accepts as a
// `TAValue` source (integer/bool/char/string) plus single-segment paths
// (`EPath([N])`) used to forward an outer value generic into a nested
// call.  Falls back to "Vx" for shapes mono can't render verbatim — the
// Flatten a pure path expression (`EPath` / nested `EMember` over `EPath`)
// to its dotted-segment list.  Returns an empty list as soon as a non-path
// node is hit, so the result is safe to test with `count > 0` for "this
// looked like a qualified path" (issue #3852-adjacent).
func flattenPathExprSegsMono(e: in Expr): List[String] {
  match e.kind {
    case EPath(path) -> {
      val segs: List[String] = newList()
      var i = 0
      while i < path.segments.count {
        segs.add(path.segments[i])
        i = i + 1
      }
      segs
    }
    case EMember(receiver, memberName) -> {
      val pre = flattenPathExprSegsMono(receiver)
      if pre.count == 0 {
        return newList()
      }
      val segs: List[String] = newList()
      var i = 0
      while i < pre.count {
        segs.add(pre[i])
        i = i + 1
      }
      segs.add(memberName)
      segs
    }
    case _ -> newList()
  }
}

// True iff `state.funcDecls` has an entry for `name` whose declared parameter
// count exactly matches `callArity`.  Used by `inferCallReturnTE`'s qualified-
// call fall-through to guard against same-named functions in a different
// package having an incompatible signature (issue #3852-adjacent).
//
// `name` ambiguous (#5843/#5961/#5962): `state.funcDecls` holds only a single
// first-seen representative, which may have the WRONG arity for this call
// site while a different overload matches — checking every overload catches
// that case instead of spuriously blocking a resolvable qualified call.
func funcDeclArityMatches(state: in MonoState, name: in String, callArity: in Int): Bool {
  match mapGet(state.ambiguousFuncOverloads, name) {
    case Some(cands) -> {
      var i = 0
      while i < cands.count {
        if cands[i].params.count == callArity {
          return true
        }
        i = i + 1
      }
      false
    }
    case None -> match mapGet(state.funcDecls, name) {
      case None -> true
      case Some(decl) -> decl.params.count == callArity
    }
  }
}

// resulting specialisation still has a unique name within the file
// because callers de-duplicate via `state.seenSpecs`.
func valueExprKey(e: in Expr): String {
  match e.kind {
    case ELiteral(lit) -> {
      match lit {
        case LInt(value, _, _) -> longLitKey(value)
        case LBool(b) -> if b { "true" } else { "false" }
        case LChar(cp) -> "c" + toString(cp)
        case LString(s) -> stringLitKey(s)
        case LTripleString(s) -> stringLitKey(s)
        case LRawString(s) -> stringLitKey(s)
        case LFloat(_, _, raw) -> floatLitKey(raw)
        case LUnit -> "u"
      }
    }
    case EPath(path) -> identSafePathKey(path.segments)
    case EParen(inner) -> valueExprKey(inner)
    case _ -> "x"
  }
}

// Injective key for a string-valued generic argument.  The prior `"s" +
// length` collided for any two equal-length strings (and across the
// triple/raw variants), so the second distinct value reused the first's
// specialisation via `seenSpecs` — baking the wrong constant into the
// emitted IL.  Encode the length plus every UTF-16 code unit (surrogate
// halves of an emoji included — read as units, not `Char`s) so distinct
// strings always produce distinct, identifier-safe keys.
func stringLitKey(s: in String): String {
  var acc = "s" + toString(s.length)
  var i = 0
  while i < s.length {
    acc = acc + "_" + toString(Str.codeUnitAt(s, i))
    i = i + 1
  }
  acc
}

// Injective key for a float-valued generic argument.  The prior `"f"`
// collided for every float literal.  Use the literal's raw source text with
// the non-identifier characters remapped (`.`->d, `-`->n, `+`->p) so distinct
// literals stay distinct.
func floatLitKey(raw: in String): String {
  "f" + Str.replace(Str.replace(Str.replace(raw, ".", "d"), "-", "n"), "+", "p")
}

// Render a Long with a leading 'n' for negatives so the mangled name
// stays a valid identifier (no `-` characters).
func longLitKey(v: in Long): String {
  if v < 0i64 {
    "n" + toString(0i64 - v)
  } else {
    toString(v)
  }
}

func typeExprListKey(ts: in List[TypeExpr]): String {
  var acc = ""
  var i = 0
  while i < ts.count {
    if i > 0 {
      acc = acc + "_"
    }
    acc = acc + typeExprKey(ts[i])
    i = i + 1
  }
  acc
}

// A structural signature key for a `FunctionDecl` — its parameter modes and
// types joined with its return type — used to tell apart two DIFFERENT
// functions that merely share a bare name (#5843) from genuine duplicate
// collections of the SAME declaration (which must keep comparing equal).
// Generic type parameters are folded in verbatim via `typeExprKey` (their
// names are part of the structural shape, so `f[T](x: T): T` and
// `f[U](x: U): Bool` still compare unequal on the return type), and each
// parameter's `in`/`out`/`inout` mode is part of the key too (#5962 — two
// differently-moded overloads sharing a name are a genuine ambiguity, not a
// duplicate) — this key is for name-collision detection only, never for
// specialisation mangling.
func funcSigKeyMono(decl: in FunctionDecl): String {
  var acc = ""
  var i = 0
  while i < decl.params.count {
    val p = decl.params[i]
    val modeKey = match p.mode { case PMIn -> "in "; case PMOut -> "out "; case PMInout -> "inout " }
    if i > 0 {
      acc = acc + ","
    }
    acc = acc + modeKey + typeExprKey(p.ty)
    i = i + 1
  }
  val retKey = match decl.ret { case Some(r) -> typeExprKey(r); case None -> "Unit" }
  "(" + acc + ")->" + retKey
}

// Append `decl` to `table[decl.name]`'s overload list, deduping against any
// existing candidate with the same structural signature (`sigKey`) so a
// name re-seeded across several loop iterations doesn't accumulate
// duplicate entries.  See `MonoState.ambiguousFuncOverloads`.
func addAmbiguousOverloadCandidate(
  table: in Map[String, List[FunctionDecl]], decl: in FunctionDecl, sigKey: in String
): Unit {
  match mapGet(table, decl.name) {
    case None -> {
      val lst: List[FunctionDecl] = newList()
      lst.add(decl)
      table.add(decl.name, lst)
    }
    case Some(lst) -> {
      var isDup = false
      var i = 0
      while i < lst.count {
        if funcSigKeyMono(lst[i]) == sigKey {
          isDup = true
        }
        i = i + 1
      }
      if not isDup {
        lst.add(decl)
      }
    }
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §5. TypeExpr substitution (type-var name → concrete TypeExpr,
//     value-var name → concrete Expr)
// ─────────────────────────────────────────────────────────────────────────────
func substTypeExpr(subst: in Map[String, TypeExpr], valueSubst: in Map[String, Expr], te: in TypeExpr): TypeExpr {
  val s = te.span
  match te.kind {
    case TRef(path) -> {
      if path.segments.count == 1 {
        match mapGet(subst, path.segments[0]) {
          case Some(concrete) -> concrete
          case None -> te
        }
      } else {
        te
      }
    }
    case TGenericApp(h, args) -> {
      val newArgs: List[TypeArg] = newList()
      var i = 0
      while i < args.count {
        newArgs.add(substTypeArg(subst, valueSubst, args[i]))
        i = i + 1
      }
      TypeExpr(kind = TGenericApp(head = h, args = newArgs), span = s)
    }
    case TTuple(ts) -> {
      val newTs: List[TypeExpr] = newList()
      var i = 0
      while i < ts.count {
        newTs.add(substTypeExpr(subst, valueSubst, ts[i]))
        i = i + 1
      }
      TypeExpr(kind = TTuple(types = newTs), span = s)
    }
    case TNullable(inner) -> TypeExpr(kind = TNullable(inner = substTypeExpr(subst, valueSubst, inner)), span = s)
    case TSlice(elem) -> TypeExpr(kind = TSlice(element = substTypeExpr(subst, valueSubst, elem)), span = s)
    case TArray(sz, elem) -> TypeExpr(
      kind = TArray(
        size = substTypeArg(subst, valueSubst, sz),
        element = substTypeExpr(subst, valueSubst, elem)
      ),
      span = s
    )
    case TFunction(ps, r) -> {
      val newPs: List[TypeExpr] = newList()
      var i = 0
      while i < ps.count {
        newPs.add(substTypeExpr(subst, valueSubst, ps[i]))
        i = i + 1
      }
      TypeExpr(kind = TFunction(parameters = newPs, retTy = substTypeExpr(subst, valueSubst, r)), span = s)
    }
    case TParen(inner) -> TypeExpr(kind = TParen(inner = substTypeExpr(subst, valueSubst, inner)), span = s)
    // `Self` is replaced by a substitution that binds the name "Self" (an interface's default method moved to a
    // free function over the interface type, #9451).
    case TSelf -> match mapGet(subst, "Self") { case Some(concrete) -> concrete; case None -> te }
    case _ -> te
  }
}

// Substitute inside a TypeArg.  `TAType` recurses into `substTypeExpr`
// (which itself walks nested type args).  `TAValue` carries an Expr that
// may reference a value-generic parameter (`Array[Int, N]` shape); we
// rewrite that Expr via `substExprValue` so the specialised TypeArg
// carries the substituted concrete value.
func substTypeArg(subst: in Map[String, TypeExpr], valueSubst: in Map[String, Expr], arg: in TypeArg): TypeArg {
  match arg {
    // `array[N, T]` parses its length `N` as a type name; a bound value
    // generic parameter there is its value.
    case TAType(inner) -> match inner.kind {
      case TRef(p) -> if p.segments.count == 1 and valueSubst.containsKey(p.segments[0]) {
        TAValue(expr = valueSubst[p.segments[0]])
      } else {
        TAType(ty = substTypeExpr(subst, valueSubst, inner))
      }
      case _ -> TAType(ty = substTypeExpr(subst, valueSubst, inner))
    }
    case TAValue(e) -> TAValue(expr = substExprValue(valueSubst, e))
  }
}

// Walk an Expr and replace any single-segment `EPath([name])` whose name
// is bound in `valueSubst` with the substituted concrete Expr.  This is
// the value-generic counterpart of `substTypeExpr`: it handles the
// occurrences of a value-generic param inside the function body
// (e.g. `for i in 0..N` becomes `for i in 0..3` after `N := 3`).
//
// The walk is recursive across the Expr grammar but conservative: only
// shapes the parser actually produces in non-pathological code are
// expanded.  Sub-expressions that contain Blocks (EIf, EMatch, ELambda)
// recurse via dedicated block/arm helpers below.
func substExprValue(valueSubst: in Map[String, Expr], expr: in Expr): Expr {
  val s = expr.span
  match expr.kind {
    case EPath(path) -> {
      if path.segments.count == 1 {
        match mapGet(valueSubst, path.segments[0]) {
          case Some(replacement) -> replacement
          case None -> expr
        }
      } else {
        expr
      }
    }
    case EParen(inner) -> Expr(kind = EParen(inner = substExprValue(valueSubst, inner)), span = s)
    case EBinop(op, lhs, rhs) -> Expr(
      kind = EBinop(
        op = op,
        lhs = substExprValue(valueSubst, lhs),
        rhs = substExprValue(valueSubst, rhs)
      ),
      span = s
    )
    case EPrefix(op, operand) -> Expr(kind = EPrefix(op = op, operand = substExprValue(valueSubst, operand)), span = s)
    case EMember(recv, name) -> Expr(
      kind = EMember(receiver = substExprValue(valueSubst, recv), memberName = name),
      span = s
    )
    case EIndex(recv, idxs) -> {
      val newIdxs: List[Expr] = newList()
      var i = 0
      while i < idxs.count {
        newIdxs.add(substExprValue(valueSubst, idxs[i]))
        i = i + 1
      }
      Expr(kind = EIndex(receiver = substExprValue(valueSubst, recv), indices = newIdxs), span = s)
    }
    case ECall(fn, args) -> {
      val newArgs: List[CallArg] = newList()
      var i = 0
      while i < args.count {
        match args[i] {
          case CAPositional(e) -> newArgs.add(CAPositional(expr = substExprValue(valueSubst, e)))
          case CANamed(n, e, span) -> newArgs.add(CANamed(name = n, value = substExprValue(valueSubst, e), span = span))
        }
        i = i + 1
      }
      Expr(kind = ECall(fn = substExprValue(valueSubst, fn), args = newArgs), span = s)
    }
    case ETuple(es) -> {
      val newEs: List[Expr] = newList()
      var i = 0
      while i < es.count {
        newEs.add(substExprValue(valueSubst, es[i]))
        i = i + 1
      }
      Expr(kind = ETuple(exprs = newEs), span = s)
    }
    case EList(es) -> {
      val newEs: List[Expr] = newList()
      var i = 0
      while i < es.count {
        newEs.add(substExprValue(valueSubst, es[i]))
        i = i + 1
      }
      Expr(kind = EList(exprs = newEs), span = s)
    }
    case ETypeApp(fn, targs) -> {
      val newTargs: List[TypeArg] = newList()
      var i = 0
      while i < targs.count {
        // A bound value generic parameter spelled as a type argument (the
        // length of a value-generic record's construction, D169) is its
        // value.
        val noTypes: Map[String, TypeExpr] = newMap()
        newTargs.add(substTypeArg(noTypes, valueSubst, targs[i]))
        i = i + 1
      }
      Expr(kind = ETypeApp(fn = substExprValue(valueSubst, fn), args = newTargs), span = s)
    }
    case EAssign(target, op, value) -> Expr(
      kind = EAssign(
        target = substExprValue(valueSubst, target),
        op = op,
        value = substExprValue(valueSubst, value)
      ),
      span = s
    )
    case EAwait(inner) -> Expr(kind = EAwait(inner = substExprValue(valueSubst, inner)), span = s)
    case EYield(inner) -> Expr(kind = EYield(inner = substExprValue(valueSubst, inner)), span = s)
    case ESpawn(inner) -> Expr(kind = ESpawn(inner = substExprValue(valueSubst, inner)), span = s)
    case ETry(inner) -> Expr(kind = ETry(inner = substExprValue(valueSubst, inner)), span = s)
    case EPropagate(inner) -> Expr(kind = EPropagate(inner = substExprValue(valueSubst, inner)), span = s)
    case EIf(cond, thenB, elseB, form) -> {
      // Typed `var` + assignment, not a two-arm match: a bare-`None`
      // arm widens to `None<object>` and corrupts an else-less `if`.
      var newElse: Option[ExprOrBlock] = None
      match elseB {
        case None -> {
        }
        case Some(e) -> {
          newElse = Some(value = substEOBValue(valueSubst, e))
        }
      }
      Expr(
        kind = EIf(
          cond = substExprValue(valueSubst, cond),
          thenBranch = substEOBValue(valueSubst, thenB),
          elseBranch = newElse,
          thenForm = form
        ),
        span = s
      )
    }
    case EMatch(scrut, arms) -> {
      val newArms: List[MatchArm] = newList()
      var i = 0
      while i < arms.count {
        val arm = arms[i]
        // Typed `var` + assignment, not a two-arm match: a bare-`None`
        // arm widens to `None<object>` and corrupts a guardless match arm.
        var newGuard: Option[Expr] = None
        match arm.guard {
          case None -> {
          }
          case Some(g) -> {
            newGuard = Some(value = substExprValue(valueSubst, g))
          }
        }
        newArms.add(
          MatchArm(pattern = arm.pattern, guard = newGuard, body = substEOBValue(valueSubst, arm.body), span = arm.span)
        )
        i = i + 1
      }
      Expr(kind = EMatch(scrutinee = substExprValue(valueSubst, scrut), arms = newArms), span = s)
    }
    case EBlock(blk) -> Expr(kind = EBlock(block = substBlockValue(valueSubst, blk)), span = s)
    case EUnsafe(blk) -> Expr(kind = EUnsafe(block = substBlockValue(valueSubst, blk)), span = s)
    case ERange(rb) -> Expr(
      kind = ERange(
        bound = match rb {
          case RBClosed(lo, hi) -> RBClosed(
            lo = substExprValue(valueSubst, lo),
            hi = substExprValue(valueSubst, hi)
          )
          case RBHalfOpen(lo, hi, bare) -> RBHalfOpen(
            lo = substExprValue(valueSubst, lo),
            hi = substExprValue(valueSubst, hi),
            bareDotDot = bare
          )
          case RBLowerOpen(hi) -> RBLowerOpen(hi = substExprValue(valueSubst, hi))
          case RBUpperOpen(lo) -> RBUpperOpen(lo = substExprValue(valueSubst, lo))
        }
      ),
      span = s
    )
    case ELambda(lparams, body) -> Expr(
      kind = ELambda(lambdaParams = lparams, body = substBlockValue(valueSubst, body)),
      span = s
    )
    case EInterpolated(segs) -> {
      val newSegs: List[InterpolatedSegment] = newList()
      var i = 0
      while i < segs.count {
        match segs[i] {
          case ISText(t, sp) -> newSegs.add(ISText(text = t, span = sp))
          case ISExpr(e) -> newSegs.add(ISExpr(expr = substExprValue(valueSubst, e)))
        }
        i = i + 1
      }
      Expr(kind = EInterpolated(segments = newSegs), span = s)
    }
    case _ -> expr
  }
}

func substEOBValue(valueSubst: in Map[String, Expr], eob: in ExprOrBlock): ExprOrBlock {
  match eob {
    case EOBExpr(e) -> EOBExpr(expr = substExprValue(valueSubst, e))
    case EOBBlock(b) -> EOBBlock(block = substBlockValue(valueSubst, b))
  }
}

func substBlockValue(valueSubst: in Map[String, Expr], blk: in Block): Block {
  val newStmts: List[Statement] = newList()
  var i = 0
  while i < blk.statements.count {
    newStmts.add(substStmtValue(valueSubst, blk.statements[i]))
    i = i + 1
  }
  Block(statements = newStmts, span = blk.span)
}

func substStmtValue(valueSubst: in Map[String, Expr], stmt: in Statement): Statement {
  val s = stmt.span
  match stmt.kind {
    case SLocal(binding) -> Statement(kind = SLocal(binding = substBindingValue(valueSubst, binding)), span = s)
    case SAssign(target, op, value) -> Statement(
      kind = SAssign(
        target = substExprValue(valueSubst, target),
        op = op,
        value = substExprValue(valueSubst, value)
      ),
      span = s
    )
    case SReturn(opt) -> {
      // Typed `var` + assignment, not a two-arm match.
      var newOpt: Option[Expr] = None
      match opt {
        case None -> {
        }
        case Some(e) -> {
          newOpt = Some(value = substExprValue(valueSubst, e))
        }
      }
      Statement(kind = SReturn(value = newOpt), span = s)
    }
    case SThrow(e) -> Statement(kind = SThrow(expr = substExprValue(valueSubst, e)), span = s)
    case SExpr(e) -> Statement(kind = SExpr(expr = substExprValue(valueSubst, e)), span = s)
    case SWhile(lbl, cond, body) -> Statement(
      kind = SWhile(
        label = lbl,
        cond = substExprValue(valueSubst, cond),
        body = substBlockValue(valueSubst, body)
      ),
      span = s
    )
    case SFor(lbl, pat, iter, body) -> Statement(
      kind = SFor(
        label = lbl,
        pat = pat,
        iter = substExprValue(valueSubst, iter),
        body = substBlockValue(valueSubst, body)
      ),
      span = s
    )
    case SLoop(lbl, body) -> Statement(kind = SLoop(label = lbl, body = substBlockValue(valueSubst, body)), span = s)
    case SDefer(body) -> Statement(kind = SDefer(body = substBlockValue(valueSubst, body)), span = s)
    case SScope(lbl, body) -> Statement(
      kind = SScope(binding = lbl, body = substBlockValue(valueSubst, body)),
      span = s
    )
    case SInvariant(e) -> Statement(kind = SInvariant(expr = substExprValue(valueSubst, e)), span = s)
    case SRule(lhs, rhs) -> Statement(
      kind = SRule(lhs = substExprValue(valueSubst, lhs), rhs = substExprValue(valueSubst, rhs)),
      span = s
    )
    case STry(body, catches, finally_) -> {
      val newBody = substBlockValue(valueSubst, body)
      val newCatches: List[CatchClause] = newList()
      var i = 0
      while i < catches.count {
        val cc = catches[i]
        newCatches.add(
          CatchClause(
            typeName = cc.typeName,
            bindName = cc.bindName,
            body = substBlockValue(valueSubst, cc.body),
            span = cc.span
          )
        )
        i = i + 1
      }
      // Typed `var` + assignment, not a two-arm match.
      var newFinally: Option[Block] = None
      match finally_ {
        case None -> {
        }
        case Some(fb) -> {
          newFinally = Some(value = substBlockValue(valueSubst, fb))
        }
      }
      Statement(kind = STry(body = newBody, catches = newCatches, finally_ = newFinally), span = s)
    }
    case _ -> stmt
  }
}

func substBindingValue(valueSubst: in Map[String, Expr], binding: in LocalBinding): LocalBinding {
  match binding {
    case LBVal(pat, tyOpt, init) -> LBVal(pat = pat, ty = tyOpt, init = substExprValue(valueSubst, init))
    case LBVar(name, tyOpt, initOpt) -> {
      // Typed `var` + assignment, not a two-arm match.
      var newInit: Option[Expr] = None
      match initOpt {
        case None -> {
        }
        case Some(e) -> {
          newInit = Some(value = substExprValue(valueSubst, e))
        }
      }
      LBVar(name = name, ty = tyOpt, init = newInit)
    }
    case LBLet(name, tyOpt, init) -> LBLet(name = name, ty = tyOpt, init = substExprValue(valueSubst, init))
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §6. Unification — TypeExpr-level, structural, one-sided
// ─────────────────────────────────────────────────────────────────────────────
// Unify `paramTE` (may contain TRef to a type param name listed in
// `typeParams`) against `argTE` (concrete caller type).  Bindings are
// accumulated in `subst` (map from type-param name → concrete TypeExpr).
// Conflicts are silently ignored (first-binding wins).
// The rank of a primitive type name within its numeric widening family
// (mirroring the checker's `widenPrimArithmetic`): signed `Byte < Int <
// Long`, unsigned `Byte < UInt < ULong`, float `Float < Double`; -1 when the
// name is not in `family`.
func numericRankMono(name: in String, family: in Int): Int {
  if family == 0 {
    if name == "Byte" {
      0
    } else if name == "Int" {
      1
    } else if name == "Long" {
      2
    } else {
      -1
    }
  } else if family == 1 {
    if name == "Byte" {
      0
    } else if name == "UInt" {
      1
    } else if name == "ULong" {
      2
    } else {
      -1
    }
  } else {
    if name == "Float" {
      0
    } else if name == "Double" {
      1
    } else {
      -1
    }
  }
}

// True when `cand` and `prev` are primitive types of one numeric widening
// family and `cand` is the wider.
func widerNumericTEMono(prev: in TypeExpr, cand: in TypeExpr): Bool {
  val pn = match prev.kind { case TRef(p) -> if p.segments.count == 1 { p.segments[0] } else { "" }; case _ -> "" }
  val cn = match cand.kind { case TRef(p) -> if p.segments.count == 1 { p.segments[0] } else { "" }; case _ -> "" }
  if pn.length == 0 or cn.length == 0 or pn == cn {
    return false
  }
  var fam = 0
  while fam < 3 {
    val pr = numericRankMono(pn, fam)
    val cr = numericRankMono(cn, fam)
    if pr >= 0 and cr >= 0 {
      return cr > pr
    }
    fam = fam + 1
  }
  false
}

// Unify one call argument with its parameter, merging the bindings into
// `subst` by the checker's rule (`inferOneGenericArg`, D-progress-969): a
// later binding of a type parameter replaces an earlier one only when it is
// the wider numeric type and every earlier binding came from a bare `T`
// parameter. `bareBound` records, per bound name, whether its binding is
// still bare-only, and under `"inout:" + name` whether an `out`/`inout`
// parameter pinned it: the binding is then the place's type, which a later
// argument (a literal that adapts to it) never replaces (#8238).
func unifyArgMono(
  typeParams: in List[String],
  paramTE: in TypeExpr,
  mode: in ParamMode,
  argTE: in TypeExpr,
  subst: in Map[String, TypeExpr],
  bareBound: in Map[String, Bool],
): Unit {
  val byRef = match mode { case PMIn -> false; case _ -> true }
  val fresh: Map[String, TypeExpr] = newMap()
  unifyTE(typeParams, paramTE, argTE, fresh)
  val bareName = match paramTE.kind {
    case TRef(p) -> if p.segments.count == 1 { p.segments[0] } else { "" }
    case _ -> ""
  }
  for name in mapKeys(fresh) {
    match mapGet(fresh, name) {
      case Some(te) -> {
        val bare = name == bareName
        val pinKey = "inout:" + name
        if bareBound.containsKey(pinKey) {
          // An `out`/`inout` parameter already fixed this parameter to its
          // place's type; a flexible argument (an integer literal) adapts.
          continue
        }
        if byRef and bare {
          if subst.containsKey(name) {
            subst.remove(name)
          }
          subst.add(name, te)
          if bareBound.containsKey(name) {
            bareBound.remove(name)
          }
          bareBound.add(name, false)
          bareBound.add(pinKey, true)
          continue
        }
        match mapGet(subst, name) {
          case None -> {
            subst.add(name, te)
            if bareBound.containsKey(name) {
              bareBound.remove(name)
            }
            bareBound.add(name, bare)
          }
          case Some(prev) -> {
            val prevBare = match mapGet(bareBound, name) { case Some(b) -> b; case None -> false }
            if widerNumericTEMono(prev, te) and prevBare {
              subst.remove(name)
              subst.add(name, te)
              bareBound.remove(name)
              bareBound.add(name, bare)
            } else if not widerNumericTEMono(te, prev) and not widerNumericTEMono(prev, te) {
              if bareBound.containsKey(name) {
                bareBound.remove(name)
              }
              bareBound.add(name, prevBare and bare)
            }
          }
        }
      }
      case None -> ()
    }
  }
}

func unifyTE(
  typeParams: in List[String], paramTE: in TypeExpr, argTE: in TypeExpr, subst: in Map[String, TypeExpr]
): Unit {
  match paramTE.kind {
    case TRef(path) -> {
      if path.segments.count == 1 {
        val name = path.segments[0]
        if listContainsStr(typeParams, name) {
          if not subst.containsKey(name) {
            subst.add(name, argTE)
          }
        }
      }
    }
    case TGenericApp(h1, a1) -> {
      match argTE.kind {
        case TGenericApp(h2, a2) -> {
          if typeHeadsMatchMono(h1.segments, h2.segments) and a1.count == a2.count {
            var i = 0
            while i < a1.count {
              match a1[i] {
                case TAType(te1) -> {
                  match a2[i] {
                    case TAType(te2) -> unifyTE(typeParams, te1, te2, subst)
                    case _ -> ()
                  }
                }
                case _ -> ()
              }
              i = i + 1
            }
          }
        }
        case _ -> ()
      }
    }
    case TNullable(inner1) -> {
      match argTE.kind {
        case TNullable(inner2) -> unifyTE(typeParams, inner1, inner2, subst)
        case _ -> ()
      }
    }
    case TTuple(ts1) -> {
      match argTE.kind {
        case TTuple(ts2) -> {
          if ts1.count == ts2.count {
            var i = 0
            while i < ts1.count {
              unifyTE(typeParams, ts1[i], ts2[i], subst)
              i = i + 1
            }
          }
        }
        case _ -> ()
      }
    }
    case TSlice(elem1) -> {
      // Unify the element types of `slice[T]` against `slice[Int]` so a generic
      // `slice[T]` parameter binds `T` from a slice/list-literal argument and the
      // call monomorphises (#2557).
      match argTE.kind {
        case TSlice(elem2) -> unifyTE(typeParams, elem1, elem2, subst)
        case TArray(_, elem2) -> unifyTE(typeParams, elem1, elem2, subst)
        case _ -> ()
      }
    }
    // `array[N, T]` against `array[3, Int]` binds `T`; the length `N` is a
    // value generic parameter, bound from the type checker's call site.
    case TArray(_, elem1) -> match argTE.kind {
      case TArray(_, elem2) -> unifyTE(typeParams, elem1, elem2, subst)
      case _ -> ()
    }
    case TFunction(ps1, r1) -> {
      match argTE.kind {
        case TFunction(ps2, r2) -> {
          if ps1.count == ps2.count {
            var i = 0
            while i < ps1.count {
              unifyTE(typeParams, ps1[i], ps2[i], subst)
              i = i + 1
            }
            unifyTE(typeParams, r1, r2, subst)
          }
        }
        case _ -> ()
      }
    }
    case _ -> ()
  }
}

// Whether two generic-application heads name the same type.  A declaring
// package spells its own type bare (`Node`) while a consumer may qualify it
// (`Pkg.Node`, or the full path once `Lyric.AliasRewriter` has expanded an
// alias), so a head matches when the shorter one is a segment-wise suffix of
// the longer.  Unification only runs on calls the type checker has accepted,
// so two heads that agree on their trailing segments already denote the same
// type here.
func typeHeadsMatchMono(a: in List[String], b: in List[String]): Bool {
  if a.count == 0 or b.count == 0 {
    return false
  }
  val n = if a.count < b.count { a.count } else { b.count }
  var i = 1
  while i <= n {
    if a[a.count - i] != b[b.count - i] {
      return false
    }
    i = i + 1
  }
  true
}

// The type of a bare nullary union case used as a value (`Go`): its union,
// when exactly one non-generic union in scope declares that case.  A
// generic union's nullary case (`Miss` of `Found[T]`) does not pin its type
// arguments, and a case name several unions share is left to the type
// checker's resolution, so both give `None`.
func nullaryCaseTEMono(state: in MonoState, name: in String): Option[TypeExpr] {
  match mapGet(state.ctorCandidates, name) {
    case Some(cands) -> if cands.count == 1 and cands[0].params.count == 0 {
      match cands[0].generics {
        case Some(_) -> None
        case None -> cands[0].ret
      }
    } else {
      None
    }
    case None -> None
  }
}

// The function type of a bare reference to a known, non-generic,
// unambiguous function `name`: `(P1, ..., Pn) -> R`, `R` being `Unit` when
// the function declares no return type.
func funcRefTEMono(state: in MonoState, name: in String, sp: in Span): Option[TypeExpr] {
  // A union case name (`Go`) is a VALUE even when nullary; its synthesised
  // constructor sits in `funcDecls` but is never a function reference.
  if state.ambiguousFuncOverloads.containsKey(name) or state.ctorCandidates.containsKey(name) {
    return None
  }
  match mapGet(state.funcDecls, name) {
    case Some(decl) -> {
      match decl.generics {
        case Some(_) -> return None
        case None -> ()
      }
      val ps: List[TypeExpr] = newList()
      var i = 0
      while i < decl.params.count {
        ps.add(decl.params[i].ty)
        i = i + 1
      }
      val ret = match decl.ret {
        case Some(r) -> r
        case None -> TypeExpr(kind = TRef(path = singleSegPath("Unit")), span = sp)
      }
      Some(value = TypeExpr(kind = TFunction(parameters = ps, retTy = ret), span = sp))
    }
    case None -> None
  }
}

func listContainsStr(xs: in List[String], s: in String): Bool {
  var i = 0
  while i < xs.count {
    if xs[i] == s {
      return true
    }
    i = i + 1
  }
  false
}

// The subset of `typeParams` `subst` has NOT yet bound, in declaration
// order (#5970). Fed into `hasOpaqueErasureUnsafeGenericParam` right before
// the call rewriter's erased-default fallback would otherwise fill them.
func collectUnpinnedTypeParams(typeParams: in List[String], subst: in Map[String, TypeExpr]): List[String] {
  val acc: List[String] = newList()
  var i = 0
  while i < typeParams.count {
    if not subst.containsKey(typeParams[i]) {
      acc.add(typeParams[i])
    }
    i = i + 1
  }
  acc
}

// True when a still-unpinned type parameter occurs inside `te` in a
// position whose CLR/JVM representation is instantiation-specific (#5970):
// a same-package/imported `record`/`union` type or an `extern`-aliased BCL
// generic class (`List[T]`, `Map[K, V]`, `Result[T, E]`, …) closes over a
// concrete, non-covariant type at codegen — a reified closed generic
// (docs/43) on MSIL, or a checked-cast BCL/JDK generic class instance on
// both targets. Defaulting the missing argument(s) to `Object` and
// specialising against that assumed shape produces a function whose
// `isinst`/`castclass`/pattern-match sites can never structurally accept a
// REAL argument closed over a genuinely different instantiation — an
// `InvalidCastException`/`ClassCastException` or a "match not exhaustive"
// panic at runtime (the #5970 crash mode) instead of a compile error.
//
// `slice[T]` / `Array[N, T]` are the deliberate exception: the self-hosted
// backends lower `slice` to a real CLR/JVM array, and reference-type array
// covariance means an `Object[]`-typed parameter genuinely accepts (and
// reads back safely from) a real `SomeClass[]` argument with no cast
// anywhere on the read path — this is the shape `map`/`filter`/`fold`-style
// higher-order functions over a `List`/`slice` use, and it must keep
// specialising exactly as before (the reverted PR #6141 diagnostic's false
// positive on `examples/product-catalog`'s `map(rows, rowToProduct)`).
// Only a NESTED unsafe shape inside the element position — `slice[Result[T,
// E]]` — is flagged; see `typeExprNestedUnsafe`.
func typeExprUnsafeUnderErasure(te: in TypeExpr, unpinned: in List[String]): Bool {
  match te.kind {
    case TGenericApp(_, args) -> {
      var i = 0
      var found = false
      while i < args.count {
        match args[i] {
          case TAType(inner) -> {
            if typeArgOccursUnsafely(inner, unpinned) {
              found = true
            }
          }
          case TAValue(_) -> ()
        }
        i = i + 1
      }
      found
    }
    case TSlice(elem) -> typeExprNestedUnsafe(elem, unpinned)
    case TArray(_, elem) -> typeExprNestedUnsafe(elem, unpinned)
    case TNullable(inner) -> typeExprUnsafeUnderErasure(inner, unpinned)
    case TParen(inner) -> typeExprUnsafeUnderErasure(inner, unpinned)
    // A function-typed parameter (`f: (E) -> Option[U[Msg]]`): the delegate
    // itself is erased, so a BARE unpinned parameter or result is safe, but
    // the specialised body casts what the function returns (and what it is
    // given) to the defaulted instantiation, so an unsafe shape in any
    // parameter or the result is unsafe for the whole parameter.
    case TFunction(ps, r) -> {
      var found = typeExprUnsafeUnderErasure(r, unpinned)
      var i = 0
      while i < ps.count {
        if typeExprUnsafeUnderErasure(ps[i], unpinned) {
          found = true
        }
        i = i + 1
      }
      found
    }
    case _ -> false
  }
}

// A bare occurrence of an unpinned type parameter (`T`) is unsafe exactly
// when it is itself a type ARGUMENT to another generic (`Result[T, E]`,
// `List[T]`); nested further inside another shape, recurse.
//
// `TSlice`/`TArray`/`TNullable`/`TParen` are handled directly HERE (#6940),
// recursing through `typeArgOccursUnsafely` itself rather than falling
// through to `typeExprUnsafeUnderErasure`: that function's own `TSlice`/
// `TArray` arms delegate to `typeExprNestedUnsafe`, which re-applies the
// top-level array-covariance exemption (a bare unpinned ref inside a slice/
// array element is safe -- see `typeExprUnsafeUnderErasure`'s doc comment).
// That exemption is sound only when the slice/array IS the parameter's own
// static type; once a slice/array is itself nested as a type ARGUMENT to
// another generic (`Result[slice[T], E]`, `Map[K, slice[T]]`), the exemption
// must NOT be re-applied, because a closed generic type is invariant over
// ALL of its type arguments on both MSIL and JVM regardless of whether one
// of them happens to be an array -- `Result<Object[], E>` does not accept a
// real `Result<Foo[], E>` the way a bare `Object[]` parameter accepts a real
// `Foo[]` argument. Threading straight through `typeArgOccursUnsafely` here
// (instead of `typeExprNestedUnsafe`) keeps a bare unpinned ref anywhere
// along the slice/array/nullable/paren chain flagged unsafe once we're
// already inside a type-argument position; only an unrelated shape (another
// `TGenericApp`) falls through to `typeExprUnsafeUnderErasure`'s own
// argument-list walk.
func typeArgOccursUnsafely(te: in TypeExpr, unpinned: in List[String]): Bool {
  match te.kind {
    case TRef(path) -> path.segments.count == 1 and listContainsStr(unpinned, path.segments[0])
    case TSlice(elem) -> typeArgOccursUnsafely(elem, unpinned)
    case TArray(_, elem) -> typeArgOccursUnsafely(elem, unpinned)
    case TNullable(inner) -> typeArgOccursUnsafely(inner, unpinned)
    case TParen(inner) -> typeArgOccursUnsafely(inner, unpinned)
    case _ -> typeExprUnsafeUnderErasure(te, unpinned)
  }
}

// Inside a `slice[...]`/`Array[N, ...]` element position, a BARE unpinned
// type parameter is safe (array covariance — see
// `typeExprUnsafeUnderErasure`'s doc comment); only a NESTED unsafe generic
// shape is flagged.
func typeExprNestedUnsafe(te: in TypeExpr, unpinned: in List[String]): Bool {
  match te.kind {
    case TRef(_) -> false
    case _ -> typeExprUnsafeUnderErasure(te, unpinned)
  }
}

// For each of `params`, the index in `args` of the argument a call pairs
// with it, or -1 when the call leaves it to its default: each named argument
// with the parameter it names, then the positional ones with the remaining
// parameters in order (D171), as the type checker pairs them.  Inference
// unifies each parameter with its own argument, so a named argument written
// out of order binds the type parameters of the parameter it names (#8240).
// A call that does not pair, which the type checker has reported, pairs
// positionally.
func argSlotsMono(params: in List[Param], args: in List[CallArg]): List[Int] {
  val names: List[String] = newList()
  for p in params {
    names.add(p.name)
  }
  match pairCallArgs(names, 0, args) {
    case Ok(slots) -> slots
    case Err(_) -> {
      val slots: List[Int] = newList()
      var i = 0
      while i < params.count {
        slots.add(if i < args.count { i } else { -1 })
        i = i + 1
      }
      slots
    }
  }
}

// True when ANY of `decl`'s parameters is BOTH erasure-unsafe to specialise
// with `unpinned`'s names defaulted to `Object` AND backed, at this call
// site, by an OPAQUE argument — one `argOpaque` marks as having given
// inference no evidence at all (index `i` with no corresponding entry, i.e.
// `i >= argOpaque.count`, counts as opaque too — a missing/default-valued
// argument carries no evidence either). A freshly-constructed argument (a
// union-case ctor call, a lambda literal) is exempt even against an unsafe
// shape: its unpinned slots are self-consistent with whatever gets
// defaulted, since the value genuinely IS that instantiation (#5970).
func hasOpaqueErasureUnsafeGenericParam(
  decl: in FunctionDecl, unpinned: in List[String], argOpaque: in List[Bool]
): Bool {
  var i = 0
  var found = false
  while i < decl.params.count {
    val isOpaqueArg = i >= argOpaque.count or argOpaque[i]
    if isOpaqueArg and typeExprUnsafeUnderErasure(decl.params[i].ty, unpinned) {
      found = true
    }
    i = i + 1
  }
  found
}

func quotedStringList(xs: in List[String]): String {
  var acc = ""
  var i = 0
  while i < xs.count {
    if acc.length > 0 {
      acc = acc + ", "
    }
    acc = acc + "'" + xs[i] + "'"
    i = i + 1
  }
  acc
}

// ─────────────────────────────────────────────────────────────────────────────
// §7. Generic parameter name extraction
// ─────────────────────────────────────────────────────────────────────────────
// Names of `GPType` (type-level) generic parameters in source order.
func extractTypeParamNames(gps: in Option[GenericParams]): List[String] {
  val names: List[String] = newList()
  match gps {
    case None -> ()
    case Some(gp) -> {
      var i = 0
      while i < gp.params.count {
        match gp.params[i] {
          case GPType(name, _) -> names.add(name)
          case GPValue(_, _, _) -> ()
        }
        i = i + 1
      }
    }
  }
  names
}

// Names of `GPValue` (value-level) generic parameters in source order.
func extractValueParamNames(gps: in Option[GenericParams]): List[String] {
  val names: List[String] = newList()
  match gps {
    case None -> ()
    case Some(gp) -> {
      var i = 0
      while i < gp.params.count {
        match gp.params[i] {
          case GPType(_, _) -> ()
          case GPValue(name, _, _) -> names.add(name)
        }
        i = i + 1
      }
    }
  }
  names
}

// All generic params in source order, paired with a flag (true = GPValue,
// false = GPType).  Used by the explicit-type-app path to dispatch each
// supplied TypeArg into either `subst` or `valueSubst`.
record GenericParamInfo {
  name: String
  isValue: Bool
}

func extractAllParamInfo(gps: in Option[GenericParams]): List[GenericParamInfo] {
  val infos: List[GenericParamInfo] = newList()
  match gps {
    case None -> ()
    case Some(gp) -> {
      var i = 0
      while i < gp.params.count {
        match gp.params[i] {
          case GPType(name, _) -> infos.add(GenericParamInfo(name = name, isValue = false))
          case GPValue(name, _, _) -> infos.add(GenericParamInfo(name = name, isValue = true))
        }
        i = i + 1
      }
    }
  }
  infos
}

// ─────────────────────────────────────────────────────────────────────────────
// §8. Specialised function name mangling
// ─────────────────────────────────────────────────────────────────────────────
// The generic declaration a call `fname(args)` binds to.  A name with one
// generic declaration is that declaration; a same-package overload set
// (`ambiguousFuncOverloads`, #8461) resolves per call site, and a call that
// resolves to a non-generic overload is not a generic call at all.
func genDeclForCallSiteMono(
  state: in MonoState, env: in Map[String, TypeExpr], fname: in String, args: in List[CallArg]
): Option[FunctionDecl] {
  match mapGet(state.genDecls, fname) {
    case None -> None
    case Some(first) -> {
      if originPkgOf(first.annotations).length > 0 or not state.ambiguousFuncOverloads.containsKey(fname) {
        return Some(value = first)
      }
      match resolveAmbiguousOverload(state, env, fname, args) {
        case Some(resolved) -> match resolved.generics { case Some(_) -> Some(value = resolved); case None -> None }
        case None -> Some(value = first)
      }
    }
  }
}

// The base name specialisations of `decl` are mangled from: its own name, or,
// for one of a same-package overload set, the name qualified by its position
// in the set so two overloads never share a specialisation (#8461).
func specBaseNameMono(state: in MonoState, fname: in String, decl: in FunctionDecl): String {
  if originPkgOf(decl.annotations).length > 0 {
    return fname
  }
  match mapGet(state.ambiguousFuncOverloads, fname) {
    case Some(cands) -> {
      val key = funcSigKeyMono(decl)
      var i = 0
      while i < cands.count {
        if funcSigKeyMono(cands[i]) == key {
          return if i == 0 { fname } else { fname + "__o" + toString(i) }
        }
        i = i + 1
      }
      fname
    }
    case None -> fname
  }
}

// Mangle the specialised function name from the base name + the ordered
// list of generic params, looking up each substitution in either
// `subst` (for `GPType`) or `valueSubst` (for `GPValue`).  Value-arg
// segments are prefixed with `V` to keep them disjoint from type keys.
func specFuncName(
  base: in String,
  allParams: in List[GenericParamInfo],
  subst: in Map[String, TypeExpr],
  valueSubst: in Map[String, Expr],
): String {
  // The copy of a private non-generic helper has no type argument to name it by, and must not share
  // its name with the restored signature of the same helper.
  if allParams.count == 0 {
    return base + "__copy"
  }
  var acc = base
  var i = 0
  while i < allParams.count {
    val p = allParams[i]
    acc = acc + "__"
    if p.isValue {
      acc = acc + "V"
      match mapGet(valueSubst, p.name) {
        case Some(e) -> {
          acc = acc + valueExprKey(e)
        }
        case None -> {
          acc = acc + "Unknown"
        }
      }
    } else {
      match mapGet(subst, p.name) {
        case Some(te) -> {
          acc = acc + typeExprKey(te)
        }
        case None -> {
          acc = acc + "Unknown"
        }
      }
    }
    i = i + 1
  }
  acc
}

// ─────────────────────────────────────────────────────────────────────────────
// §9. Simplified type inference — expression → TypeExpr option
// ─────────────────────────────────────────────────────────────────────────────
// Returns the declared TypeExpr for an expression when it can be determined
// from the local type environment or literal shape alone.  Returns None for
// complex sub-expressions (calls, field projections, binary ops, etc.).
func inferLitTE(lit: in Literal, span: in Span): Option[TypeExpr] {
  match lit {
    case LInt(value, suffix, _) -> {
      // `I16`/`U16` name their surrogate `TypeExpr` "Int"/"UInt", NOT
      // "Short"/"UShort" (#6661 residual, D-progress-840): the suffix only
      // constrains the literal's VALUE range at parse time — the
      // type-checker's own literal typing (`typechecker_exprs.l`'s `LInt`
      // arm) widens every signed sub-32-bit suffix to `Int` (`I8`/`I16 ->
      // PtInt`, #7847) and `U16` to `PtUInt`, because `Short`/`UShort` are not
      // Lyric surface types at all (no `PrimType` case; excluded from
      // docs/01 §2.1's primitive table). This inference helper must mirror
      // that widening exactly — before this fix it invented a phantom
      // "Short"/"UShort" `TRef` that never matched the type checker's real
      // `UInt`/`Int` typing, corrupting call-site type inference (mono
      // overload disambiguation, generic-arg specialization) for any
      // `i16`/`u16`-suffixed literal argument.
      val name = match suffix {
        case I8 -> "Int"
        case I16 -> "Int"
        case I32 -> "Int"
        case I64 -> "Long"
        case U8 -> "Byte"
        case U16 -> "UInt"
        case U32 -> "UInt"
        case U64 -> "ULong"
        // An unsuffixed literal is an `Int` only when its value fits, as the
        // type checker types it (#7346): `pick(a, 5000000000)` specialises
        // its type parameter at `Long`, not at a truncating `Int` (#8240).
        case NoIntSuffix -> if value >= 0i64 - 2147483648i64 and value <= 2147483647i64 { "Int" } else { "Long" }
      }
      Some(value = TypeExpr(kind = TRef(path = singleSegPath(name)), span = span))
    }
    case LFloat(_, suffix, _) -> {
      val name = match suffix { case F32 -> "Float"; case F64 -> "Double"; case NoFloatSuffix -> "Double" }
      Some(value = TypeExpr(kind = TRef(path = singleSegPath(name)), span = span))
    }
    case LBool(_) -> Some(value = TypeExpr(kind = TRef(path = singleSegPath("Bool")), span = span))
    case LString(_) | LTripleString(_) | LRawString(_) -> Some(
      value = TypeExpr(
        kind = TRef(path = singleSegPath("String")),
        span = span
      )
    )
    case LChar(_) -> Some(value = TypeExpr(kind = TRef(path = singleSegPath("Char")), span = span))
    case LUnit -> Some(value = TypeExpr(kind = TUnit, span = span))
  }
}

// The type of a `spawn <async call>` handle, `Task[R]`, as the type checker
// recorded it (`recordTaskHandleTypeAt`, docs/68 §3).  Any generic called with
// the handle specialises over the task, not over the callee's result (a `void`
// receiver for `Unit`, a mistyped primitive for a value-returning callee).
// Nothing is inferred when `R` has no source spelling.
func spawnHandleTEMono(state: in MonoState, spawnExpr: in Expr): Option[TypeExpr] {
  if state.callResultTypes.count > 0 and checkerSitesApplyMono(state) {
    mapGet(state.callResultTypes, recordCopySiteKey(spawnExpr.span))
  } else {
    None
  }
}

// #349: best-effort TypeExpr inference during monomorphisation.
// Threading `MonoState` lets the helper resolve same-package
// function returns, explicit type applications, and record field
// projections (the ECall / ETypeApp / EMember arms below).
// Lambdas, BCL method returns, and impl-block dispatch fall
// through to `None` — those calls stay generic in the emitted IL,
// which is the same fall-back behaviour the pre-#349 code shipped
// (and remains correct for imported generics that use CLR generics).
func inferExprTE(state: in MonoState, env: in Map[String, TypeExpr], expr: in Expr): Option[TypeExpr] {
  match expr.kind {
    case ELiteral(lit) -> inferLitTE(lit, expr.span)
    case EParen(inner) -> inferExprTE(state, env, inner)
    case EPath(path) -> {
      if path.segments.count == 1 {
        match mapGet(env, path.segments[0]) {
          case Some(te) -> Some(value = te)
          // A param/local shadows a module-level `val` of the same name,
          // so `env` (params/locals) is consulted first; only fall back to
          // `moduleValTypes` when no local binding exists (#6594).
          case None -> match mapGet(state.moduleValTypes, path.segments[0]) {
            case Some(vte) -> Some(value = vte)
            // A bare reference to a known non-generic function passed as a
            // value (`describeFn(toUi, xs)`) has that function's type, so a
            // generic callee's `(E) -> Option[U[Msg]]` parameter binds its
            // type parameters from it instead of defaulting them to Object.
            case None -> match nullaryCaseTEMono(state, path.segments[0]) {
              case Some(cte) -> Some(value = cte)
              case None -> funcRefTEMono(state, path.segments[0], expr.span)
            }
          }
        }
      } else {
        None
      }
    }
    case EBinop(op, lhs, _) -> {
      match op {
        case BAdd -> inferExprTE(state, env, lhs)
        case BSub -> inferExprTE(state, env, lhs)
        case BMul -> inferExprTE(state, env, lhs)
        case BDiv -> inferExprTE(state, env, lhs)
        case BMod -> inferExprTE(state, env, lhs)
        case BEq -> Some(value = TypeExpr(kind = TRef(path = singleSegPath("Bool")), span = expr.span))
        case BNeq -> Some(value = TypeExpr(kind = TRef(path = singleSegPath("Bool")), span = expr.span))
        case BLt -> Some(value = TypeExpr(kind = TRef(path = singleSegPath("Bool")), span = expr.span))
        case BLte -> Some(value = TypeExpr(kind = TRef(path = singleSegPath("Bool")), span = expr.span))
        case BGt -> Some(value = TypeExpr(kind = TRef(path = singleSegPath("Bool")), span = expr.span))
        case BGte -> Some(value = TypeExpr(kind = TRef(path = singleSegPath("Bool")), span = expr.span))
        case BAnd -> Some(value = TypeExpr(kind = TRef(path = singleSegPath("Bool")), span = expr.span))
        case BOr -> Some(value = TypeExpr(kind = TRef(path = singleSegPath("Bool")), span = expr.span))
        case _ -> None
      }
    }
    case ECall(fn, args) -> match inferCallReturnTE(state, env, fn, args) {
      case Some(te) -> Some(value = te)
      case None -> if state.callResultTypes.count > 0 and state.originScope[state.originScope.count - 1] == "" {
        mapGet(state.callResultTypes, recordCopySiteKey(expr.span))
      } else {
        None
      }
    }
    case ETypeApp(fn, targs) -> inferTypeAppValueTE(state, env, fn, targs)
    case ESpawn(_) -> spawnHandleTEMono(state, expr)
    // A field read Mono cannot resolve itself (a restored package's record)
    // falls back to the type checker's recorded type, as a call does (#7441).
    case EMember(recv, name) -> match inferSelfMemberTE(env, recv, name) {
      case Some(te) -> Some(value = te)
      case None -> inferMemberOrRecordedTE(state, env, expr, recv, name)
    }
    // `self` in an impl / interface method body — its type is seeded into
    // `env` under the reserved "self" key by the Phase-2 IImpl / IInterface
    // rewrite, so `self.field` projections resolve (#1727).
    case ESelf -> mapGet(env, "self")
    // Indexing a `Map[K, V]` yields `V`; a `List[T]` / slice / array yields
    // the element type.  Without this, `val data = self.sessions[id]` left
    // `data` un-typed and a later generic call on `data.field` could not
    // infer its type arguments (#1727).
    case EIndex(recv, _) -> inferIndexTE(state, env, recv)
    // A list/slice literal `[e0, …]` infers to `slice[ElemType]` from its first
    // element, so a generic call whose parameter is `slice[T]` (e.g.
    // `glen([1,2,3])` / `Sort.sortInts([3,1,2])`) unifies `T` and monomorphises
    // into a concrete `__Int` copy rather than staying a generic method whose
    // `slice[T]` parameter cannot name a real CLR type.  An empty literal
    // carries no element type, so it stays `None` (the call falls back to the
    // generic erased path, as before).
    // Note: only the first element is sampled.  If `es[0]` is not inferable
    // (e.g. `nil`, an untyped variable, or a nested generic call with no type
    // annotation) but later elements are, inference still returns `None` and
    // the call falls through to the erased path — a safe degradation.
    case EList(es) -> {
      if es.count == 0 {
        None
      } else {
        match inferExprTE(state, env, es[0]) {
          case Some(elemTE) -> Some(value = TypeExpr(kind = TSlice(element = elemTE), span = expr.span))
          case None -> None
        }
      }
    }
    // A lambda standing for another package's function carries the type the
    // checker resolved for it (D-progress-963).  Only this file's own spans
    // are keyed; a specialised body from another package never matches.
    case ELambda(_, _) -> if state.lambdaTypes.count > 0 and state.originScope[state.originScope.count - 1] == "" {
      mapGet(state.lambdaTypes, recordCopySiteKey(expr.span))
    } else {
      None
    }
    case EBlock(blk) -> typedLocalBlockTE(blk)
    case _ -> None
  }
}

// The annotation of a block that ends in a local it declared with one,
// `{ val n: T = e; n }` (the shape `listLiteralTypedMono` produces, #7818)
// or `{ val a: T = x; ...; val r: T = a + b; ...; r }` (an overflow-checked
// operator, D163), so a generic call taking such a block as an argument
// still infers its type arguments.  `None` for any other block.
func typedLocalBlockTE(blk: in Block): Option[TypeExpr] {
  val n = blk.statements.count
  if n < 2 {
    return None
  }
  val tailName = match blk.statements[n - 1].kind {
    case SExpr(tail) -> match tail.kind {
      case EPath(p) -> if p.segments.count == 1 { p.segments[0] } else { "" }
      case _ -> ""
    }
    case _ -> ""
  }
  if tailName == "" {
    return None
  }
  var i = n - 2
  while i >= 0 {
    match blk.statements[i].kind {
      case SLocal(binding) -> match binding {
        case LBVal(pat, ty, _) -> match pat.kind {
          case PBinding(name, None) -> if name == tailName { return ty }
          case _ -> ()
        }
        case _ -> ()
      }
      case _ -> ()
    }
    i = i - 1
  }
  None
}

// Infer the element type produced by indexing `recv` (`recv[i]`).  Map -> V,
// List / slice / array -> element type.  Returns None for any other receiver
// shape or when the receiver type can't be inferred.
func inferIndexTE(state: in MonoState, env: in Map[String, TypeExpr], recv: in Expr): Option[TypeExpr] {
  match inferExprTE(state, env, recv) {
    case None -> None
    case Some(recvTy) -> {
      match recvTy.kind {
        case TGenericApp(head, args) -> {
          if head.segments.count == 1 {
            val h = head.segments[0]
            if h == "Map" and args.count == 2 {
              match args[1] {
                case TAType(v) -> Some(value = v)
                case TAValue(_) -> None
              }
            } else if h == "List" and args.count == 1 {
              match args[0] {
                case TAType(t) -> Some(value = t)
                case TAValue(_) -> None
              }
            } else {
              None
            }
          } else {
            None
          }
        }
        case TSlice(elem) -> Some(value = elem)
        case TArray(_, elem) -> Some(value = elem)
        case _ -> None
      }
    }
  }
}

// Recognise a call to a distinct/range-subtype's compiler-synthesised
// static factory — `Type.from(x): Type` or `Type.tryFrom(x): Result[Type,
// String]` (#1501, codegen.l's `lowerMethodCallMsil`) — and return its real
// instantiated return type.  `recv` must be a bare single-segment path
// naming a same-package distinct type; any other receiver shape (a value,
// an imported/cross-package type, a qualified path) yields `None` so the
// caller falls through to the general inference paths (#5841).
func inferDistinctStaticFactoryTE(
  state: in MonoState, recv: in Expr, methodName: in String, span: in Span
): Option[TypeExpr] {
  match recv.kind {
    case EPath(rp) -> {
      if rp.segments.count == 1 {
        match mapGet(state.distinctDecls, rp.segments[0]) {
          case Some(dt) -> {
            if methodName == "from" {
              Some(value = TypeExpr(kind = TRef(path = singleSegPath(dt.name)), span = span))
            } else if methodName == "tryFrom" {
              val targs: List[TypeArg] = newList()
              targs.add(TAType(ty = TypeExpr(kind = TRef(path = singleSegPath(dt.name)), span = span)))
              targs.add(TAType(ty = TypeExpr(kind = TRef(path = singleSegPath("String")), span = span)))
              Some(value = TypeExpr(kind = TGenericApp(head = singleSegPath("Result"), args = targs), span = span))
            } else {
              None
            }
          }
          case None -> None
        }
      } else {
        None
      }
    }
    case _ -> None
  }
}

// Resolve a qualified call site by its trailing simple name (`methodName`)
// against same-package record constructors, then the generic worklist
// (skipped, to avoid a cross-package mis-specialisation), then the
// non-generic inference surface (arity-guarded, #3852-adjacent).  Shared by
// both AST shapes a qualified call can take at this point in the pipeline:
// a nested `EMember` chain the parser produced directly, and a flattened
// multi-segment `EPath` `Lyric.AliasRewriter` produces from `Alias.method(…)`
// (`import X as Alias` + `Alias.method(...)` rewrites to the full dotted
// `EPath([...,"method"])` — see `inferCallReturnTE`'s `EPath` arm below).
// `None` when nothing on the inference surface resolves; callers with a
// receiver expression (the `EMember` case) fall back further to
// `inferMethodReturnTE` — a bare qualified `EPath` has no receiver value to
// fall back through, so `None` is final there.
func inferQualifiedFuncByTailNameTE(
  state: in MonoState,
  env: in Map[String, TypeExpr],
  methodName: in String,
  args: in List[CallArg],
  span: in Span,
): Option[TypeExpr] {
  match inferRecordCtorTE(state, methodName, None, span) {
    case Some(te) -> Some(value = te)
    case None -> {
      if state.genDecls.containsKey(methodName) {
        None
      } else if funcDeclArityMatches(state, methodName, args.count) {
        inferReturnFromName(state, env, methodName, args, None, span)
      } else {
        None
      }
    }
  }
}

// Infer the return type of `fn(args)` when `fn` is a same-package
// function reference.  Record literals share Lyric's call syntax
// (`Box(value = 11)`) — when the name resolves to a record decl the
// call's type is that record (or `TGenericApp(RecName, supplied
// targs)` for generics).  Returns None for unknown callees or
// inference shapes the helper can't handle.
func inferCallReturnTE(
  state: in MonoState, env: in Map[String, TypeExpr], fn: in Expr, args: in List[CallArg]
): Option[TypeExpr] {
  match fn.kind {
    case EPath(path) -> {
      if path.segments.count == 1 {
        val name = path.segments[0]
        match inferGenericRecordCtorArgsTE(state, env, name, args, fn.span) {
          case Some(gte) -> return Some(value = gte)
          case None -> ()
        }
        match inferRecordCtorTE(state, name, None, fn.span) {
          case Some(te) -> Some(value = te)
          case None -> inferReturnFromName(state, env, name, args, None, fn.span)
        }
      } else {
        // A qualified call surviving to a multi-segment `EPath` at this
        // point is a stdlib/package call `Lyric.AliasRewriter` flattened
        // from `Alias.method(...)` (`import X as Alias`) into the full
        // dotted path — resolve it by its trailing simple name exactly like
        // the `EMember` qualified-call case below.  Without this, e.g.
        // `File.writeText(...)` (imported `as File`) never fed its return
        // type into inference, so a later `isOk(r)` on the untracked
        // binding degraded to the Object-fallback specialisation and
        // crashed against the real `Result[Unit, IOError]` instance.
        val methodName = path.segments[path.segments.count - 1]
        inferQualifiedFuncByTailNameTE(state, env, methodName, args, fn.span)
      }
    }
    case ETypeApp(innerFn, targs) -> {
      match innerFn.kind {
        case EPath(p) -> {
          if p.segments.count == 1 {
            val name = p.segments[0]
            match inferRecordCtorTE(state, name, Some(value = targs), fn.span) {
              case Some(te) -> Some(value = te)
              case None -> inferReturnFromName(state, env, name, args, Some(value = targs), fn.span)
            }
          } else {
            None
          }
        }
        case _ -> None
      }
    }
    // Method call `recv.method(args)` — the callee is an `EMember`.  Infer
    // the receiver's type, find the method on its interface/record decl, and
    // return the method's declared return type with the receiver's generic
    // type-args substituted.  Without this a call like
    // `isOk(bucket.exists(...))` (where `bucket: StorageBucket`) could not
    // infer its argument type, so the generic `isOk` stayed type-erased and
    // failed at runtime (#3813, same failure mode as #3705).
    case EMember(recv, methodName) -> {
      // The unsigned-chain conversions the type checker spells out at
      // widening and signedness-sensitive operand sites (#7805, #7812).
      if args.count == 0 and (methodName == "toUInt" or methodName == "toULong") {
        val convName = if methodName == "toUInt" { "UInt" } else { "ULong" }
        return Some(value = TypeExpr(kind = TRef(path = singleSegPath(convName)), span = fn.span))
      }
      // Distinct/range-subtype static factories (#1501) dispatch directly on
      // the type NAME (`Age.tryFrom(x)`), not through normal method
      // resolution — `recv` is a bare type reference that never resolves to
      // a value, so none of the general inference paths below can see
      // through it. Recognise `Type.from`/`Type.tryFrom` up front against
      // the real synthesised return type so a caller like
      // `isOk(Age.tryFrom(x))` monomorphises against the concrete
      // `Result[Age, String]` instantiation instead of leaving `T`/`E`
      // unbound (which previously defaulted the specialisation to `Object`
      // and mismatched the real runtime instantiation at the match site,
      // #5841).
      match inferDistinctStaticFactoryTE(state, recv, methodName, fn.span) {
        case Some(te) -> return Some(value = te)
        case None -> {
        }
      }
      // Detect when the EMember chain flattens to a pure dotted path
      // (e.g. `JobQueue.Domain.jobStatusFromString`) the parser left as
      // nested `EMember(EMember(EPath["Pkg"], "Sub"), "fn")` rather than a
      // multi-segment EPath.  Look up `<methodName>` in funcDecls /
      // recordDecls by simple name so generic call sites like
      // `isNone(Pkg.parse("x"))` can specialise off `parse`'s return type
      // (issue #3852-adjacent).  Two safety guards: skip when a same-named
      // generic exists (the rewriter would otherwise mis-specialise across
      // packages) and require an exact arity match against funcDecls.
      //
      // `recv`'s own method resolution is tried FIRST, not the qualified
      // free-function guess: `flattenPathExprSegsMono` can't distinguish a
      // genuine qualified package path (`Pkg.Sub.fn`, no receiver VALUE)
      // from an ordinary `recv.method(args)` call whose single-segment
      // receiver happens to flatten the same way (`bucket.exists(...)` — one
      // segment for `bucket`, one for `exists`, `flatSegs.count == 2` too).
      // `Lyric.AliasRewriter` already rewrites every genuine import-aliased
      // qualified call into a multi-segment `EPath` before mono runs (see
      // `inferCallReturnTE`'s `EPath` arm above), so by the time an `EMember`
      // reaches here its head is never a real package alias — trying the
      // real method call first (and only falling back to the qualified-name
      // guess when `recv`'s type can't be resolved, or has no such method)
      // avoids an unrelated same-named free function hijacking a genuine
      // method call purely because their arities happen to coincide (e.g.
      // `bucket.exists("k")`, one explicit arg, colliding by pure chance with
      // arity-1 `Std.Directory.exists(path: String): Bool` while the real
      // free-function counterpart `Storage.exists(bucket, key)` is arity 2 —
      // the ambiguity table's arity-only fast path would otherwise resolve
      // uniquely to the WRONG, unrelated `Directory.exists`).
      val flatSegs = flattenPathExprSegsMono(fn)
      if flatSegs.count >= 2 {
        match inferMethodReturnTE(state, env, recv, methodName, args) {
          case Some(te) -> Some(value = te)
          case None -> inferQualifiedFuncByTailNameTE(state, env, methodName, args, fn.span)
        }
      } else {
        inferMethodReturnTE(state, env, recv, methodName, args)
      }
    }
    case _ -> None
  }
}

// Infer the return type of `recv.method(args)`.  Resolves `recv`'s type to a
// known interface (or record) decl, locates `method`, and returns its
// declared return type after substituting the type's generic parameters with
// the receiver's concrete type arguments and inferring any method-level
// generics from the call arguments.  Returns None when the receiver type is
// unknown, the method has no declared return, or a method-level type param
// cannot be inferred.
func inferMethodReturnTE(
  state: in MonoState,
  env: in Map[String, TypeExpr],
  recv: in Expr,
  methodName: in String,
  args: in List[CallArg],
): Option[TypeExpr] {
  match inferExprTE(state, env, recv) {
    case None -> None
    case Some(recvTy) -> {
      // A consumer may spell an imported type qualified (`Pkg.Box[Int]`,
      // alias-expanded); declarations are keyed by their simple name.
      val typeName = match recvTy.kind {
        case TRef(path) -> path.segments[path.segments.count - 1]
        case TGenericApp(head, _) -> head.segments[head.segments.count - 1]
        case _ -> ""
      }
      if typeName.length == 0 {
        None
      } else {
        val recvArgs: List[TypeArg] = match recvTy.kind { case TGenericApp(_, a) -> a; case _ -> newList() }
        // Interfaces first (the common case — `bucket.exists` on
        // `StorageBucket`), then records (methods declared in a record body).
        val ifaceOpt: Option[InterfaceDecl] = mapGet(state.ifaceDecls, typeName)
        match ifaceOpt {
          case Some(idecl) -> lookupIfaceMethodRetTE(state, env, idecl, methodName, recvArgs, args)
          case None -> {
            val recOpt: Option[RecordDecl] = mapGet(state.recordDecls, typeName)
            match recOpt {
              case None -> match mapGet(state.protectedDecls, typeName) {
                case Some(pdecl) -> lookupProtectedMethodRetTE(state, env, pdecl, methodName, recvArgs, args)
                case None -> None
              }
              case Some(rdecl) -> lookupRecordMethodRetTE(state, env, rdecl, methodName, recvArgs, args)
            }
          }
        }
      }
    }
  }
}

// Look up `methodName` among an interface's members and return its declared
// return type, substituted for the interface's generic params (bound to
// `recvArgs`) plus any method-level generics inferred from `args`.
func lookupIfaceMethodRetTE(
  state: in MonoState,
  env: in Map[String, TypeExpr],
  idecl: in InterfaceDecl,
  methodName: in String,
  recvArgs: in List[TypeArg],
  args: in List[CallArg],
): Option[TypeExpr] {
  val typeParams = extractTypeParamNames(idecl.generics)
  var i = 0
  while i < idecl.members.count {
    match idecl.members[i] {
      case IMSig(sig) -> {
        if sig.name == methodName {
          return substMethodRetTE(state, env, typeParams, recvArgs, sig.generics, sig.params, sig.ret, args)
        }
      }
      case IMFunc(fn) -> {
        if fn.name == methodName {
          return substMethodRetTE(state, env, typeParams, recvArgs, fn.generics, fn.params, fn.ret, args)
        }
      }
      case IMAssoc(_) -> ()
    }
    i = i + 1
  }
  None
}

// Counterpart of `lookupRecordMethodRetTE` for a protected type's entries and
// functions (#7531).
func lookupProtectedMethodRetTE(
  state: in MonoState,
  env: in Map[String, TypeExpr],
  pdecl: in ProtectedTypeDecl,
  methodName: in String,
  recvArgs: in List[TypeArg],
  args: in List[CallArg],
): Option[TypeExpr] {
  val typeParams = extractTypeParamNames(pdecl.generics)
  for m in pdecl.members {
    match m {
      case PMEntry(ed) -> if ed.name == methodName {
        return substMethodRetTE(state, env, typeParams, recvArgs, None, ed.params, ed.ret, args)
      }
      case PMFunc(fn) -> if fn.name == methodName {
        return substMethodRetTE(state, env, typeParams, recvArgs, fn.generics, fn.params, fn.ret, args)
      }
      case _ -> ()
    }
  }
  None
}

// Counterpart of `lookupIfaceMethodRetTE` for methods declared inside a
// record body (`RMFunc`).
func lookupRecordMethodRetTE(
  state: in MonoState,
  env: in Map[String, TypeExpr],
  rdecl: in RecordDecl,
  methodName: in String,
  recvArgs: in List[TypeArg],
  args: in List[CallArg],
): Option[TypeExpr] {
  val typeParams = extractTypeParamNames(rdecl.generics)
  var i = 0
  while i < rdecl.members.count {
    match rdecl.members[i] {
      case RMFunc(fn) -> {
        if fn.name == methodName {
          return substMethodRetTE(state, env, typeParams, recvArgs, fn.generics, fn.params, fn.ret, args)
        }
      }
      case _ -> ()
    }
    i = i + 1
  }
  // No method of that name: `r.f(args)` calls the function held in a
  // function-typed FIELD `f` (D-progress-952); its result type is the
  // field's, substituted for the record's type parameters.
  var fi = 0
  while fi < rdecl.members.count {
    match rdecl.members[fi] {
      case RMField(f) -> if f.name == methodName {
        match fieldFuncRetTEMono(f.ty) {
          case Some(r) -> {
            val noParams: List[Param] = newList()
            val noArgs: List[CallArg] = newList()
            return substMethodRetTE(state, env, typeParams, recvArgs, None, noParams, Some(value = r), noArgs)
          }
          case None -> ()
        }
      }
      case _ -> ()
    }
    fi = fi + 1
  }
  None
}

func fieldFuncRetTEMono(te: in TypeExpr): Option[TypeExpr] {
  match te.kind {
    case TFunction(_, r) -> Some(value = r)
    case TParen(inner) -> fieldFuncRetTEMono(inner)
    case _ -> None
  }
}

// Build the substitution for a method's return type: the declaring type's
// generic params bind to `recvArgs`; method-level generics are inferred from
// the call `args` (via `unifyTE`).  Returns the substituted return type, or
// None when there is no declared return or a method generic stays unbound.
func substMethodRetTE(
  state: in MonoState,
  env: in Map[String, TypeExpr],
  typeParams: in List[String],
  recvArgs: in List[TypeArg],
  methodGenerics: in Option[GenericParams],
  params: in List[Param],
  ret: in Option[TypeExpr],
  args: in List[CallArg],
): Option[TypeExpr] {
  match ret {
    case None -> None
    case Some(r) -> {
      val subst: Map[String, TypeExpr] = newMap()
      val bareBound: Map[String, Bool] = newMap()
      val valueSubst: Map[String, Expr] = newMap()
      // Bind the declaring type's params to the receiver's concrete args.
      if typeParams.count == recvArgs.count {
        var i = 0
        while i < typeParams.count {
          match recvArgs[i] {
            case TAType(te) -> subst.add(typeParams[i], te)
            case TAValue(_) -> ()
          }
          i = i + 1
        }
      }
      // Infer method-level generics from the call arguments.
      val methodParams = extractTypeParamNames(methodGenerics)
      if methodParams.count > 0 {
        val slots = argSlotsMono(params, args)
        var pi = 0
        while pi < slots.count {
          val ai = slots[pi]
          if ai >= 0 {
            match argTEForParamMono(state, env, callArgExpr(args[ai]), params[pi].ty) {
              case Some(argTE) -> unifyArgMono(methodParams, params[pi].ty, params[pi].mode, argTE, subst, bareBound)
              case None -> ()
            }
          }
          pi = pi + 1
        }
        if not substIsComplete(methodParams, subst) {
          return None
        }
      }
      Some(value = substTypeExpr(subst, valueSubst, r))
    }
  }
}

// `f[T1, T2]` in value position — treat as if it were `f[T1, T2]()`
// would-return.  Only fires when the type-app appears outside an
// ECall (the ECall arm of inferCallReturnTE above handles the
// callable shape itself).
func inferTypeAppValueTE(
  state: in MonoState, env: in Map[String, TypeExpr], fn: in Expr, targs: in List[TypeArg]
): Option[TypeExpr] {
  match fn.kind {
    case EPath(p) -> {
      if p.segments.count == 1 {
        inferReturnFromName(state, env, p.segments[0], newList(), Some(value = targs), fn.span)
      } else {
        None
      }
    }
    case _ -> None
  }
}

// If `name` is a same-package record, return its TypeExpr (with
// `targs` supplied for the generic params).  Otherwise None.
// A generic record constructed without type arguments (`Box(v = 0.5)`,
// `Program(update = f)`) is `Box[Double]` / `Program[A, B]` when unifying
// each field's declared type with its argument's inferred type binds every
// type parameter (D-progress-963, #8440).  A binding built from a lambda is
// also annotated with this type (`rewriteBinding`), so mono's
// specialisations and codegen's construction agree; any other binding only
// records it in `env`, so a generic call on `b.v` specialises instead of
// staying erased.
func inferGenericRecordCtorArgsTE(
  state: in MonoState,
  env: in Map[String, TypeExpr],
  name: in String,
  args: in List[CallArg],
  span: in Span,
): Option[TypeExpr] {
  val recOpt: Option[RecordDecl] = mapGet(state.recordDecls, name)
  match recOpt {
    case None -> None
    case Some(rd) -> {
      val tps = extractTypeParamNames(rd.generics)
      if tps.count == 0 {
        return None
      }
      val fields: List[FieldDecl] = newList()
      var mi = 0
      while mi < rd.members.count {
        match rd.members[mi] {
          case RMField(f) -> fields.add(f)
          case _ -> ()
        }
        mi = mi + 1
      }
      val subst: Map[String, TypeExpr] = newMap()
      var ai = 0
      while ai < args.count {
        var fieldTe: Option[TypeExpr] = None
        var argExpr: Option[Expr] = None
        match args[ai] {
          case CANamed(an, ae, _) -> {
            argExpr = Some(value = ae)
            var fi = 0
            while fi < fields.count {
              if fields[fi].name == an {
                fieldTe = Some(value = fields[fi].ty)
              }
              fi = fi + 1
            }
          }
          case CAPositional(ae) -> {
            argExpr = Some(value = ae)
            if ai < fields.count {
              fieldTe = Some(value = fields[ai].ty)
            }
          }
        }
        match fieldTe {
          case Some(fte) -> match argExpr {
            case Some(ae) -> match inferExprTE(state, env, ae) {
              case Some(ate) -> unifyTE(tps, fte, ate, subst)
              case None -> ()
            }
            case None -> ()
          }
          case None -> ()
        }
        ai = ai + 1
      }
      val targs: List[TypeArg] = newList()
      var ti = 0
      while ti < tps.count {
        match mapGet(subst, tps[ti]) {
          case Some(bound) -> targs.add(TAType(ty = bound))
          case None -> return None
        }
        ti = ti + 1
      }
      Some(value = TypeExpr(kind = TGenericApp(head = singleSegPath(name), args = targs), span = span))
    }
  }
}

func inferRecordCtorTE(
  state: in MonoState, name: in String, targs: in Option[List[TypeArg]], span: in Span
): Option[TypeExpr] {
  // Bootstrap-grade emitter quirk: hold the lookup in a typed
  // binding so the F# type checker doesn't unify V in mapGet[String, V]
  // with the enclosing function's Option[TypeExpr] return type
  // (otherwise downstream `.field` access routes through TypeExpr
  // and fails codegen).
  val recOpt: Option[RecordDecl] = mapGet(state.recordDecls, name)
  match recOpt {
    case None -> None
    case Some(_) -> {
      val path = singleSegPath(name)
      match targs {
        case None -> Some(value = TypeExpr(kind = TRef(path = path), span = span))
        case Some(args) -> {
          if args.count == 0 {
            Some(value = TypeExpr(kind = TRef(path = path), span = span))
          } else {
            Some(value = TypeExpr(kind = TGenericApp(head = path, args = args), span = span))
          }
        }
      }
    }
  }
}

// True when `te` mentions any name in `typeParams` (i.e. it is not yet a
// fully concrete type under the current substitution).
func teMentionsTypeParam(typeParams: in List[String], te: in TypeExpr): Bool {
  match te.kind {
    case TRef(path) -> path.segments.count == 1 and listContainsStr(typeParams, path.segments[0])
    case TGenericApp(_, args) -> {
      var i = 0
      while i < args.count {
        match args[i] {
          case TAType(inner) -> {
            if teMentionsTypeParam(typeParams, inner) {
              return true
            }
          }
          case TAValue(_) -> ()
        }
        i = i + 1
      }
      false
    }
    case TNullable(inner) -> teMentionsTypeParam(typeParams, inner)
    case TSlice(elem) -> teMentionsTypeParam(typeParams, elem)
    case TArray(_, elem) -> teMentionsTypeParam(typeParams, elem)
    case TFunction(ps, ret) -> {
      var i = 0
      while i < ps.count {
        if teMentionsTypeParam(typeParams, ps[i]) {
          return true
        }
        i = i + 1
      }
      teMentionsTypeParam(typeParams, ret)
    }
    case TTuple(elems) -> {
      var i = 0
      while i < elems.count {
        if teMentionsTypeParam(typeParams, elems[i]) {
          return true
        }
        i = i + 1
      }
      false
    }
    case TParen(inner) -> teMentionsTypeParam(typeParams, inner)
    case _ -> false
  }
}

// The result TypeExpr of a lambda's block body, when the block ends in a
// single inferable trailing expression (`SExpr` fall-off or `return e`).
// Bounded on purpose: multi-branch bodies return None and the caller's
// unification simply skips the return slot.
func lambdaBodyResultTE(state: in MonoState, env: in Map[String, TypeExpr], body: in Block): Option[TypeExpr] {
  if body.statements.count == 0 {
    return None
  }
  match body.statements[body.statements.count - 1].kind {
    case SExpr(e) -> inferExprTE(state, env, e)
    case SReturn(valOpt) -> {
      match valOpt {
        case Some(e) -> inferExprTE(state, env, e)
        case None -> None
      }
    }
    case _ -> None
  }
}

// Unify a lambda argument against its declared `(P0, …) -> R` parameter type,
// binding any of `typeParams` reachable from the lambda's ANNOTATED parameter
// types and (when the body ends in an inferable trailing expression) its
// result type.  This is what lets a call whose only type-argument source is
// the lambda — `forEach([], { x: Int -> () })`, `mapOption(None, { x: Int ->
// x * 2 })` — specialise instead of silently staying generic (#5604).
// Unannotated lambda params are seeded from the declared parameter type when
// the substitution built so far already makes it concrete (earlier arguments
// bound it), so `{ x -> x * 2 }` still types its body against a `T` pinned by
// a preceding argument.  The caller's `env` is temporarily extended for the
// body inference and restored before returning (params shadow outer names).
func unifyLambdaArgTE(
  state: in MonoState,
  env: in Map[String, TypeExpr],
  typeParams: in List[String],
  declParamTy: in TypeExpr,
  lambdaParams: in List[LambdaParam],
  body: in Block,
  subst: in Map[String, TypeExpr],
): Unit {
  match declParamTy.kind {
    case TFunction(dParams, dRet) -> {
      val emptyValueSubst: Map[String, Expr] = newMap()
      // Save shadowed outer bindings so env can be restored afterwards.
      val addedNames: List[String] = newList()
      val shadowedNames: List[String] = newList()
      val shadowedVals: List[TypeExpr] = newList()
      var j = 0
      while j < lambdaParams.count and j < dParams.count {
        val lp = lambdaParams[j]
        var seedTy: Option[TypeExpr] = None
        match lp.ty {
          case Some(annTy) -> {
            unifyTE(typeParams, dParams[j], annTy, subst)
            seedTy = Some(value = annTy)
          }
          case None -> {
            val substituted = substTypeExpr(subst, emptyValueSubst, dParams[j])
            if not teMentionsTypeParam(typeParams, substituted) {
              seedTy = Some(value = substituted)
            }
          }
        }
        match seedTy {
          case Some(sty) -> {
            match mapGet(env, lp.name) {
              case Some(prev) -> {
                shadowedNames.add(lp.name)
                shadowedVals.add(prev)
                // `val _ =`: Map.remove returns Bool; a value-returning call as
                // the arm's trailing statement leaves Int32 on one merge path
                // while the None arm's () leaves a null objref — ILVerify
                // PathStackUnexpected (#3943 emitter family).
                val _ = env.remove(lp.name)
              }
              case None -> ()
            }
            env.add(lp.name, sty)
            addedNames.add(lp.name)
          }
          case None -> {
            // #6775: this param is unseedable (either untyped with a
            // substitution that still mentions an unbound type parameter, or
            // an annotated param whose `unifyTE` call above left `subst`
            // incomplete) -- there is nothing positive to record, but if
            // `lp.name` SHADOWS an outer binding, that outer entry must
            // still be evicted for the body's duration.  Without this,
            // `lambdaBodyResultTE` below silently reads the STALE outer
            // type instead of treating the name as unresolved, producing a
            // wrong, closed instantiation (mirrors the `ELambda` rewrite
            // arm's own #6666 untyped-param fix — same shadow-save/no-add
            // shape, just through this function's own manual
            // shadowedNames/shadowedVals restore list instead of
            // `snapshotEnv`/`restoreEnv`).
            match mapGet(env, lp.name) {
              case Some(prev) -> {
                shadowedNames.add(lp.name)
                shadowedVals.add(prev)
                val _ = env.remove(lp.name)
              }
              case None -> ()
            }
          }
        }
        j = j + 1
      }
      if teMentionsTypeParam(typeParams, dRet) {
        match lambdaBodyResultTE(state, env, body) {
          case Some(bodyTE) -> unifyTE(typeParams, dRet, bodyTE, subst)
          case None -> ()
        }
      }
      var ai = 0
      while ai < addedNames.count {
        if env.containsKey(addedNames[ai]) {
          val _ = env.remove(addedNames[ai])
        }
        ai = ai + 1
      }
      var si = 0
      while si < shadowedNames.count {
        env.add(shadowedNames[si], shadowedVals[si])
        si = si + 1
      }
    }
    case _ -> {
    }
  }
}

// A call argument's lambda shape, unwrapped through parens; `None` for any
// other expression.
func lambdaShapeOfArg(e: in Expr): Option[Expr] {
  match e.kind {
    case ELambda(_, _) -> Some(value = e)
    case EParen(inner) -> lambdaShapeOfArg(inner)
    case _ -> None
  }
}

// The inference-only union-case ctor decl a call argument names, when the
// argument is a direct `CaseName(...)` construction; `None` otherwise.
func ctorSynthOfArg(state: in MonoState, e: in Expr): Option[FunctionDecl] {
  match e.kind {
    case EParen(inner) -> ctorSynthOfArg(state, inner)
    case ECall(fn, _) -> {
      match fn.kind {
        case EPath(path) -> {
          if path.segments.count == 1 {
            match mapGet(state.funcDecls, path.segments[0]) {
              case Some(d) -> {
                if annsInferenceOnlyMono(d.annotations) {
                  Some(value = d)
                } else {
                  None
                }
              }
              case None -> None
            }
          } else {
            None
          }
        }
        case _ -> None
      }
    }
    case _ -> None
  }
}

// True when `e` is a BARE (no-call-parens) reference to a nullary
// inference-only union-case constructor (`NoneLike`, `None`, …) — the
// zero-field counterpart of `ctorSynthOfArg`'s `MkOk(v = 7)` shape (#5970).
// `ctorSynthOfArg` only matches `ECall`, so a bare nullary case reference
// falls through as unrecognised; but it is exactly as "freshly constructed
// at this call site, self-consistent with whatever gets Object-defaulted"
// as a ctor CALL is — there is simply no field list to partially pin.
// Consulted alongside `ctorSynthOfArg` when tracking argument opacity for
// `hasOpaqueErasureUnsafeGenericParam`: without it, `isEmptyLike(NoneLike)`
// would wrongly count as opaque and lose its (correct, safe) Object-defaulted
// specialisation.
func bareInferenceOnlyCtorRef(state: in MonoState, e: in Expr): Bool {
  match stripExprParens(e).kind {
    case EPath(path) -> {
      if path.segments.count == 1 {
        match mapGet(state.funcDecls, path.segments[0]) {
          case Some(d) -> annsInferenceOnlyMono(d.annotations)
          case None -> false
        }
      } else {
        false
      }
    }
    case _ -> false
  }
}

// Unify a union-case constructor ARGUMENT against its declared parameter
// type, binding only the slots the constructor's fields actually PIN
// (`isOk(Ok(value = 7))` binds T=Int and leaves E untouched).  A
// construction in argument position takes the surrounding parameter's
// instantiation as its per-slot HINT for every slot its fields don't pin,
// so the unpinned slots agree with WHATEVER the outer params finally
// resolve to (a later argument, or the final Object default) — binding
// them eagerly to the Object fill here would poison a later, more precise
// binding (`andThenResult(Ok(5), { x: Int -> Err(error = 42) })`: E must
// come from the lambda body's Err, not from Ok's unpinned slot).  Only the
// matching-generic-head shape partial-binds; any other declared parameter
// shape falls back to the caller's full-TE path (where the fill is the
// correct construction model).  Returns true when the partial path applied.
func partialUnifyCtorArg(
  state: in MonoState,
  env: in Map[String, TypeExpr],
  outerTypeParams: in List[String],
  declParamTy: in TypeExpr,
  ctorDecl: in FunctionDecl,
  ctorArgs: in List[CallArg],
  subst: in Map[String, TypeExpr],
): Bool {
  val innerParams = extractTypeParamNames(ctorDecl.generics)
  if innerParams.count == 0 {
    return false
  }
  val declShape = match declParamTy.kind { case TGenericApp(dHead, dArgs) -> Some(value = dArgs); case _ -> None }
  match declShape {
    case None -> false
    case Some(dArgs) -> {
      match ctorDecl.ret {
        case None -> false
        case Some(retTe) -> {
          match retTe.kind {
            case TGenericApp(retHead, retArgs) -> {
              val dHeadName = match declParamTy.kind {
                case TGenericApp(h, _) -> if h.segments.count > 0 { h.segments[h.segments.count - 1] } else { "" }
                case _ -> ""
              }
              val rHeadName = if retHead.segments.count > 0 { retHead.segments[retHead.segments.count - 1] } else { "" }
              if dHeadName.length == 0 or dHeadName != rHeadName or dArgs.count != retArgs.count {
                return false
              }
              val innerSubst: Map[String, TypeExpr] = newMap()
              var k = 0
              while k < ctorArgs.count and k < ctorDecl.params.count {
                match argTEForParamMono(state, env, callArgExpr(ctorArgs[k]), ctorDecl.params[k].ty) {
                  case Some(argTE) -> unifyTE(innerParams, ctorDecl.params[k].ty, argTE, innerSubst)
                  case None -> ()
                }
                k = k + 1
              }
              var q = 0
              while q < retArgs.count {
                match retArgs[q] {
                  case TAType(rte) -> {
                    match rte.kind {
                      case TRef(rp) -> {
                        if rp.segments.count == 1 {
                          match mapGet(innerSubst, rp.segments[0]) {
                            case Some(pinnedTE) -> {
                              match dArgs[q] {
                                case TAType(dte) -> unifyTE(outerTypeParams, dte, pinnedTE, subst)
                                case TAValue(_) -> ()
                              }
                            }
                            case None -> ()
                          }
                        }
                      }
                      case _ -> {
                      }
                    }
                  }
                  case TAValue(_) -> {
                  }
                }
                q = q + 1
              }
              true
            }
            case _ -> false
          }
        }
      }
    }
  }
}

// True iff `argTE`'s structural key equals `paramTy`'s — used to match a
// call argument's inferred type against one candidate overload's declared
// parameter type.  Structural (not identity) comparison so e.g. two
// `Result[Unit, IOError]` TypeExprs built from different AST nodes still
// compare equal.
func teKeysEqual(argTE: in TypeExpr, paramTy: in TypeExpr): Bool {
  typeExprKey(argTE) == typeExprKey(paramTy)
}

// True iff `cand` is a plausible resolution of a call site's arguments:
// no argument whose type IS inferable conflicts with `cand`'s declared
// parameter type at that position, AND at least one argument's inferred
// type positively matches — an all-unknown-argument call matches every
// candidate equally and must not be treated as "resolved" (that would
// silently guess, exactly the failure mode #5843 exists to prevent).
func candidateArgsCompatible(
  state: in MonoState,
  env: in Map[String, TypeExpr],
  cand: in FunctionDecl,
  args: in List[CallArg],
): Bool {
  var matchCount = 0
  var conflict = false
  val slots = argSlotsMono(cand.params, args)
  var i = 0
  while i < slots.count {
    val ai = slots[i]
    if ai >= 0 {
      match argTEForParamMono(state, env, callArgExpr(args[ai]), cand.params[i].ty) {
        case Some(argTE) -> {
          if teKeysEqual(argTE, cand.params[i].ty) {
            matchCount = matchCount + 1
          } else {
            conflict = true
          }
        }
        case None -> {
        }
      }
    }
    i = i + 1
  };
  (not conflict) and matchCount > 0
}

// True iff `cand` is generic and can take the call: no argument whose type is inferable contradicts a
// parameter written without the candidate's own type parameters, and at least one inferable argument
// meets a parameter written with one (`gen("a")` against `gen[T](x: T, y: Int = 1)`, #9444).
// `candidateArgsCompatible` reads such a parameter as a conflict, so a call only a generic overload takes
// finds no compatible candidate; this is its fallback, tried only when there is none.
func genericCandidateTakesCall(
  state: in MonoState,
  env: in Map[String, TypeExpr],
  cand: in FunctionDecl,
  args: in List[CallArg],
): Bool {
  val ownGenerics: List[String] = newList()
  for gi in extractAllParamInfo(cand.generics) {
    ownGenerics.add(gi.name)
  }
  if ownGenerics.count == 0 {
    return false
  }
  var genericHits = 0
  val slots = argSlotsMono(cand.params, args)
  var i = 0
  while i < slots.count {
    val ai = slots[i]
    if ai >= 0 {
      match argTEForParamMono(state, env, callArgExpr(args[ai]), cand.params[i].ty) {
        case Some(argTE) -> {
          if teMentionsTypeParam(ownGenerics, cand.params[i].ty) {
            genericHits = genericHits + 1
          } else if not teKeysEqual(argTE, cand.params[i].ty) {
            return false
          }
        }
        case None -> {
        }
      }
    }
    i = i + 1
  }
  genericHits > 0
}

// How many parameters of `decl` a call writing `args` leaves to their
// defaults, or -1 when the call does not fit it (`callDefaultsFilled`).
func declDefaultsFilledMono(decl: in FunctionDecl, args: in List[CallArg]): Int {
  val names: List[String] = newList()
  val defaults: List[Bool] = newList()
  for p in decl.params {
    names.add(p.name)
    defaults.add(isSome(p.dflt))
  }
  callDefaultsFilled(names, defaults, 0, args)
}

// Resolve a call site against `fname`'s ambiguous overload set (see
// `MonoState.ambiguousFuncOverloads`): filter by argument COUNT first
// (`del1(s: String)` vs `del2(b: SomeRecord, k: String)` sharing the name
// `del` — a 2-argument call site can only mean `del2`); if more than one
// candidate still ties on arity, attempt to type the call's arguments via
// the existing inference environment (an annotated lambda param, a
// literal, a known local's tracked type) and keep only the candidate(s)
// whose declared parameter types don't conflict with what's known.  A
// UNIQUE surviving candidate resolves the call; zero or several surviving
// candidates give up (`None`) rather than guess — the caller degrades to
// the existing Object-defaulted behaviour, same as an unknown callee.
func resolveAmbiguousOverload(
  state: in MonoState,
  env: in Map[String, TypeExpr],
  fname: in String,
  args: in List[CallArg],
): Option[FunctionDecl] {
  match mapGet(state.ambiguousFuncOverloads, fname) {
    case None -> None
    case Some(cands) -> {
      // The rule the type checker binds the call by (#8355): of the
      // declarations the call fits, those whose parameter types the known
      // argument types do not contradict, and of those the ones that leave the
      // fewest parameters to their defaults.
      val fitting: List[FunctionDecl] = newList()
      for c in cands {
        if declDefaultsFilledMono(c, args) >= 0 {
          fitting.add(c)
        }
      }
      val typeFit: List[FunctionDecl] = newList()
      if fitting.count > 1 {
        for c in fitting {
          if candidateArgsCompatible(state, env, c, args) {
            typeFit.add(c)
          }
        }
      }
      // No candidate is a type fit: a call only a generic overload can take reads its generic
      // parameters as conflicts above, so a generic candidate that takes the call is tried before the
      // fewest-defaults rule picks among every fitting candidate (#9444).
      if typeFit.count == 0 and fitting.count > 1 {
        for c in fitting {
          if genericCandidateTakesCall(state, env, c, args) {
            typeFit.add(c)
          }
        }
      }
      val pool = if typeFit.count > 0 { typeFit } else { fitting }
      val arityMatched: List[FunctionDecl] = newList()
      val fills: List[Int] = newList()
      for c in pool {
        fills.add(declDefaultsFilledMono(c, args))
      }
      for i in fewestDefaultsCandidates(fills) {
        arityMatched.add(pool[i])
      }
      val bodyOrigin = state.originScope[state.originScope.count - 1]
      val ownPkg: List[FunctionDecl] = newList()
      if bodyOrigin.length > 0 {
        var k = 0
        while k < arityMatched.count {
          if originPkgOf(arityMatched[k].annotations) == bodyOrigin {
            ownPkg.add(arityMatched[k])
          }
          k = k + 1
        }
      }
      if arityMatched.count == 0 {
        None
      } else if arityMatched.count == 1 {
        Some(value = arityMatched[0])
      } else if ownPkg.count == 1 {
        // A generic body specialised from package P was type-checked in P's
        // scope, where P's own declaration shadows every imported one of the
        // same name (D-progress-954).
        Some(value = ownPkg[0])
      } else {
        val compatible: List[FunctionDecl] = newList()
        var j = 0
        while j < arityMatched.count {
          if candidateArgsCompatible(state, env, arityMatched[j], args) {
            compatible.add(arityMatched[j])
          }
          j = j + 1
        }
        if compatible.count == 1 {
          Some(value = compatible[0])
        } else {
          uniqueImportedBy(state, bodyOrigin, if compatible.count == 0 { arityMatched } else { compatible })
        }
      }
    }
  }
}

// The single candidate whose package the body's scope imports (whole, or
// selectively by this name), if exactly one qualifies: the root file's
// imports when `origin` is "", else the imports of package `origin`, whose
// generic body is being specialised.
func uniqueImportedBy(state: in MonoState, origin: in String, cands: in List[FunctionDecl]): Option[FunctionDecl] {
  var found: Option[FunctionDecl] = None
  var hits = 0
  var i = 0
  while i < cands.count {
    val pkg = originPkgOf(cands[i].annotations)
    val imported = if origin.length == 0 {
      state.rootImports.containsKey(pkg) or state.rootImports.containsKey(pkg + "#" + cands[i].name)
    } else {
      state.originImports.containsKey(origin + "|" + pkg) or
        state.originImports.containsKey(origin + "|" + pkg + "#" + cands[i].name)
    }
    if pkg.length > 0 and imported {
      found = Some(value = cands[i])
      hits = hits + 1
    }
    i = i + 1
  }
  if hits == 1 {
    found
  } else {
    None
  }
}

// Record `file`'s direct imports into `state.rootImports`.
func seedRootImports(state: in MonoState, file: in SourceFile): Unit {
  var i = 0
  while i < file.imports.count {
    val imp = file.imports[i]
    if not imp.isExtern {
      val pkg = joinSegmentsMono(imp.path.segments)
      match imp.selector {
        case None -> {
          state.rootImports[pkg] = true
        }
        case Some(sel) -> match sel {
          case ISSingle(item) -> {
            state.rootImports[pkg + "#" + item.name] = true
          }
          case ISGroup(items) -> {
            var k = 0
            while k < items.count {
              state.rootImports[pkg + "#" + items[k].name] = true
              k = k + 1
            }
          }
        }
      }
    }
    i = i + 1
  }
}

// Record the imports each imported decl's package declared
// (`withOriginImportsMono`) into `state.originImports`.
func seedOriginImports(state: in MonoState, decls: in List[FunctionDecl]): Unit {
  for d in decls {
    val origin = originPkgOf(d.annotations)
    if origin.length > 0 {
      for a in d.annotations {
        if a.name.segments.count == 1 and a.name.segments[0] == originImportsAnnotationName() {
          for arg in a.args {
            match arg {
              case ALiteral(v, _) -> match v {
                case AVString(imp, _) -> {
                  val sep = Str.indexOfRaw(imp, "::")
                  val key = if sep >= 0 { imp.substring(0, sep) + "#" + imp.substring(sep + 2) } else { imp }
                  state.originImports[origin + "|" + key] = true
                }
                case _ -> ()
              }
              case _ -> ()
            }
          }
        }
      }
    }
  }
}

func joinSegmentsMono(segs: in List[String]): String {
  var acc = ""
  var i = 0
  while i < segs.count {
    if i > 0 {
      acc = acc + "."
    }
    acc = acc + segs[i]
    i = i + 1
  }
  acc
}

// Look up `fname` in funcDecls and return its return TypeExpr after
// substituting either explicit type args or args inferred from
// positional arguments.  None when the callee is unknown, has no
// declared return type, or inference leaves any type param unbound.
//
// `fname` ambiguous (#5843/#5961/#5962): resolve the call site's specific
// overload via `resolveAmbiguousOverload` instead of trusting
// `state.funcDecls`' single first-seen representative (which may be the
// WRONG overload for this call site) — and if the call site can't be
// resolved, give up outright (`None`) rather than fall back to that
// arbitrary representative, which is exactly the mis-specialisation
// #5843 was written to prevent.
func inferReturnFromName(
  state: in MonoState,
  env: in Map[String, TypeExpr],
  fname: in String,
  args: in List[CallArg],
  explicitArgs: in Option[List[TypeArg]],
  calleeSpan: in Span,
): Option[TypeExpr] {
  val declOpt: Option[FunctionDecl] = if state.ambiguousFuncOverloads.containsKey(fname) {
    resolveAmbiguousOverload(state, env, fname, args)
  } else {
    mapGet(state.funcDecls, fname)
  }
  match declOpt {
    case None -> None
    case Some(decl) -> if decl.isAsync {
      // #5xxx: an un-awaited call to an `async func` evaluates to the
      // physical Task/Task<T> the codegen backend produces for it, not
      // to `decl.ret` (the function's logical Lyric return type). Feeding
      // `decl.ret` into generic-parameter unification here mis-inferred
      // `T=Unit` for `taskWaitMs(asyncGreet(name), ms)` (asyncGreet's
      // logical return is Unit), producing a specialisation whose
      // parameter type lowers to the illegal MSIL `ELEMENT_TYPE_VOID` in
      // a parameter position (`TypeLoadException: The signature is
      // incorrect.` at type-load time, unconditionally).
      //
      // For a `Unit`-returning async func the physical value is a bare
      // `System.Threading.Tasks.Task` — nameable via the same `Task`
      // extern type `Std.Task` already exposes (D-progress-541 and
      // friends), so report that instead of the misleading `Unit`. A
      // non-`Unit` async return would physically be `Task<T>`, which has
      // no corresponding public Lyric generic type to name safely here;
      // fall back to the same `None` degradation used for lambdas, BCL
      // returns, and impl-block dispatch so the call stays generic/erased
      // instead of guessing at a shape that might not resolve.
      val isUnitRet = match decl.ret {
        case None -> true
        case Some(r) -> match r.kind {
          case TUnit -> true
          // `: Unit` written explicitly parses as `TRef(["Unit"])` — only the
          // `()` spelling produces `TUnit` (see parser_exprs.l's
          // parseTypeExpr/parseTypeExprNoArrow); `async func f(): Unit` is the
          // common spelling, so both must count as Unit here.
          case TRef(path) -> path.segments.count == 1 and path.segments[0] == "Unit"
          case _ -> false
        }
      }
      if isUnitRet {
        Some(value = TypeExpr(kind = TRef(path = singleSegPath("Task")), span = decl.span))
      } else {
        None
      }
    } else {
      val typeParams = extractTypeParamNames(decl.generics)
      val subst: Map[String, TypeExpr] = newMap()
      val bareBound: Map[String, Bool] = newMap()
      val valueSubst: Map[String, Expr] = newMap()
      match explicitArgs {
        case Some(targs) -> {
          if targs.count == typeParams.count {
            var i = 0
            while i < typeParams.count {
              match targs[i] {
                case TAType(te) -> subst.add(typeParams[i], te)
                case TAValue(_) -> ()
              }
              i = i + 1
            }
          }
        }
        case None -> {
          if typeParams.count > 0 {
            val slots = argSlotsMono(decl.params, args)
            var i = 0
            while i < slots.count {
              val ai = slots[i]
              if ai >= 0 {
                match lambdaShapeOfArg(callArgExpr(args[ai])) {
                  case Some(lamE) -> {
                    match lamE.kind {
                      case ELambda(lps, lbody) -> {
                        unifyLambdaArgTE(state, env, typeParams, decl.params[i].ty, lps, lbody, subst)
                      }
                      case _ -> ()
                    }
                  }
                  case None -> {
                    // Direct union-case construction: bind only field-pinned
                    // slots (see partialUnifyCtorArg); everything else takes the
                    // full inferred TE.
                    var handled = false
                    match ctorSynthOfArg(state, callArgExpr(args[ai])) {
                      case Some(ctorD) -> {
                        val ctorCallArgs = match stripExprParens(callArgExpr(args[ai])).kind {
                          case ECall(_, cas) -> cas
                          case _ -> newList()
                        }
                        handled = partialUnifyCtorArg(state, env, typeParams, decl.params[i].ty, ctorD, ctorCallArgs, subst)
                      }
                      case None -> ()
                    }
                    if not handled {
                      match argTEForParamMono(state, env, callArgExpr(args[ai]), decl.params[i].ty) {
                        case Some(argTE) -> {
                          unifyArgMono(typeParams, decl.params[i].ty, decl.params[i].mode, argTE, subst, bareBound)
                        }
                        case None -> ()
                      }
                    }
                  }
                }
              }
              i = i + 1
            }
          }
        }
      }
      // A type parameter nothing pins is left open: the checker reports it as
      // T0224 (D339, D381), so no `Object` fill stands in for it here and a call
      // whose parameters stay open is not typed (docs/70 section 5.2).
      if typeParams.count > 0 {
        adoptCheckedTypeArgsMono(state, typeParams, subst, calleeSpan)
      }
      if typeParams.count > 0 and not substIsComplete(typeParams, subst) {
        fillCheckedTypeArgsMono(state, typeParams, subst, calleeSpan)
      }
      if typeParams.count > 0 and not substIsComplete(typeParams, subst) {
        None
      } else {
        match decl.ret {
          case None -> None
          case Some(r) -> Some(value = substTypeExpr(subst, valueSubst, r))
        }
      }
    }
  }
}

// Infer the type of `recv.field` when `recv` resolves to a
// same-package record (or exposed record) type.  Returns None for
// imported records, method projections, or undeclared field names.
func inferMemberTE(state: in MonoState, env: in Map[String, TypeExpr], recv: in Expr, name: in String): Option[TypeExpr] {
  match inferExprTE(state, env, recv) {
    case None -> None
    case Some(recvTy) -> {
      match recvTy.kind {
        case TRef(path) -> {
          if path.segments.count == 1 {
            lookupFieldTE(state, path.segments[0], name, newList())
          } else {
            None
          }
        }
        case TGenericApp(head, args) -> {
          if head.segments.count == 1 {
            lookupFieldTE(state, head.segments[0], name, args)
          } else {
            None
          }
        }
        case _ -> None
      }
    }
  }
}

// A record's generic parameters bound to an instance's arguments, by
// position: a type parameter to its type, a value parameter (D169) to its
// length, whether a literal or another value parameter's name.
func bindRecordArgsMono(
  generics: in Option[GenericParams],
  recordArgs: in List[TypeArg],
  subst: in Map[String, TypeExpr],
  valueSubst: in Map[String, Expr],
): Unit {
  val ps = match generics { case Some(g) -> g.params; case None -> return }
  if ps.count != recordArgs.count {
    return
  }
  var i = 0
  while i < ps.count {
    match ps[i] {
      case GPType(n, _) -> match recordArgs[i] { case TAType(te) -> subst.add(n, te); case TAValue(_) -> () }
      case GPValue(n, _, _) -> match recordArgs[i] {
        case TAValue(e) -> valueSubst.add(n, e)
        case TAType(te) -> match te.kind {
          case TRef(p) -> if p.segments.count == 1 {
            valueSubst.add(n, singleSegPathExpr(p.segments[0], te.span))
          }
          case _ -> ()
        }
      }
    }
    i = i + 1
  }
}

// Walk a same-package record decl's fields for one named `field`.
// `recordArgs` is the receiver's concrete type-argument list (empty
// when the record has no generic parameters).  The looked-up field's
// declared TypeExpr is substituted using the record's GPType params
// → recordArgs binding before being returned.
func lookupFieldTE(
  state: in MonoState, recordName: in String, field: in String, recordArgs: in List[TypeArg]
): Option[TypeExpr] {
  // Same emitter quirk as inferRecordCtorTE — keep the binding typed.
  val recOpt: Option[RecordDecl] = mapGet(state.recordDecls, recordName)
  match recOpt {
    case None -> None
    case Some(rdecl) -> {
      val subst: Map[String, TypeExpr] = newMap()
      val valueSubst: Map[String, Expr] = newMap()
      bindRecordArgsMono(rdecl.generics, recordArgs, subst, valueSubst)
      var i = 0
      while i < rdecl.members.count {
        match rdecl.members[i] {
          case RMField(fd) -> {
            if fd.name == field {
              return Some(value = substTypeExpr(subst, valueSubst, fd.ty))
            }
          }
          case _ -> ()
        }
        i = i + 1
      }
      None
    }
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §10. Substitution completeness check
// ─────────────────────────────────────────────────────────────────────────────
func substIsComplete(typeParams: in List[String], subst: in Map[String, TypeExpr]): Bool {
  var i = 0
  while i < typeParams.count {
    if not subst.containsKey(typeParams[i]) {
      return false
    }
    i = i + 1
  }
  true
}

func allParamsBound(
  allParams: in List[GenericParamInfo],
  subst: in Map[String, TypeExpr],
  valueSubst: in Map[String, Expr],
): Bool {
  var i = 0
  while i < allParams.count {
    val p = allParams[i]
    if p.isValue {
      if not valueSubst.containsKey(p.name) {
        return false
      }
    } else {
      if not subst.containsKey(p.name) {
        return false
      }
    }
    i = i + 1
  }
  true
}

// ─────────────────────────────────────────────────────────────────────────────
// §10b. Body type-annotation substitution (#2557)
// ─────────────────────────────────────────────────────────────────────────────
// `specializeFunc` substitutes type variables in the signature (params / return)
// but, before this pass, shared the body verbatim.  A typed local in the body —
// `val acc: List[T] = newList()` — therefore kept its `T`, and codegen lowered
// `List[T]` to a `List<Pkg.T>` instance over a non-existent CLR type ("Common
// Language Runtime detected an invalid program").  These helpers rewrite every
// TypeExpr annotation reachable from the body (local bindings, lambda parameter
// annotations, explicit type applications) with `substTypeExpr`, leaving the
// rest of the AST structurally unchanged.
func substTypesBlock(subst: in Map[String, TypeExpr], valueSubst: in Map[String, Expr], blk: in Block): Block {
  val newStmts: List[Statement] = newList()
  var i = 0
  while i < blk.statements.count {
    newStmts.add(substTypesStmt(subst, valueSubst, blk.statements[i]))
    i = i + 1
  }
  Block(statements = newStmts, span = blk.span)
}

func substTypesOptTy(
  subst: in Map[String, TypeExpr], valueSubst: in Map[String, Expr], oty: in Option[TypeExpr]
): Option[TypeExpr] {
  match oty {
    case Some(te) -> Some(value = substTypeExpr(subst, valueSubst, te))
    case None -> None
  }
}

// #6776: `PatternKind` embeds a raw `TypeExpr` in exactly one shape --
// `PTypeTest(inner, ty)`, the `case v is T -> …` match-arm form both backends
// lower to a real runtime type test (MSIL `MIsinstByName`, JVM `instanceof`).
// `substTypesStmt`'s `SFor` arm and `substTypesExpr`'s `EMatch` arm used to
// pass `pat`/`arm.pattern` through UNCHANGED, so a specialised copy of a
// generic function whose body matched on its OWN type parameter (`case v: T
// -> …`) kept the unsubstituted generic `T` in the specialised output --
// this file's own header claims the pass "rewrites every TypeExpr
// annotation reachable from the body", so `PTypeTest` was a real gap in
// that claim, not a deliberately out-of-scope shape. Recurses through
// every `Pattern` shape so a `PTypeTest` nested inside a `PConstructor` /
// `PRecord` / `PTuple` / `POr` / `PParen` / `PBinding` still gets found.
func substTypesPattern(subst: in Map[String, TypeExpr], valueSubst: in Map[String, Expr], pat: in Pattern): Pattern {
  val s = pat.span
  val k = match pat.kind {
    case PWildcard -> PWildcard
    case PLiteral(lit) -> PLiteral(lit = lit)
    case PRange(lo, inclusive, hi, bareDotDot) -> PRange(
      lo = substTypesExpr(subst, valueSubst, lo),
      inclusive = inclusive,
      hi = substTypesExpr(subst, valueSubst, hi),
      bareDotDot = bareDotDot
    )
    case PBinding(name, inner) -> {
      val ni = match inner { case Some(p) -> Some(value = substTypesPattern(subst, valueSubst, p)); case None -> None }
      PBinding(name = name, inner = ni)
    }
    case PConstructor(head, args) -> {
      val na: List[Pattern] = newList()
      var i = 0
      while i < args.count {
        na.add(substTypesPattern(subst, valueSubst, args[i]))
        i = i + 1
      }
      PConstructor(head = head, args = na)
    }
    case PRecord(head, fields, ignoreRest) -> {
      val nf: List[RecordPatternField] = newList()
      var i = 0
      while i < fields.count {
        match fields[i] {
          case RPFNamed(fname, p, fspan) -> nf.add(
            RPFNamed(
              name = fname,
              pattern = substTypesPattern(subst, valueSubst, p),
              span = fspan
            )
          )
          case RPFShort(fname, fspan) -> nf.add(RPFShort(name = fname, span = fspan))
        }
        i = i + 1
      }
      PRecord(head = head, fields = nf, ignoreRest = ignoreRest)
    }
    case PTuple(patterns) -> {
      val np: List[Pattern] = newList()
      var i = 0
      while i < patterns.count {
        np.add(substTypesPattern(subst, valueSubst, patterns[i]))
        i = i + 1
      }
      PTuple(patterns = np)
    }
    case PParen(inner) -> PParen(inner = substTypesPattern(subst, valueSubst, inner))
    case PTypeTest(inner, ty) -> PTypeTest(
      inner = substTypesPattern(subst, valueSubst, inner),
      ty = substTypeExpr(subst, valueSubst, ty)
    )
    case POr(patterns) -> {
      val np: List[Pattern] = newList()
      var i = 0
      while i < patterns.count {
        np.add(substTypesPattern(subst, valueSubst, patterns[i]))
        i = i + 1
      }
      POr(patterns = np)
    }
    case PConstRef(name) -> PConstRef(name = name)
    case PError -> PError
  }
  Pattern(kind = k, span = s)
}

func substTypesStmt(subst: in Map[String, TypeExpr], valueSubst: in Map[String, Expr], stmt: in Statement): Statement {
  val s = stmt.span
  val k = match stmt.kind {
    case SLocal(binding) -> {
      val nb = match binding {
        case LBVal(pat, ty, init) -> LBVal(
          pat = pat,
          ty = substTypesOptTy(subst, valueSubst, ty),
          init = substTypesExpr(subst, valueSubst, init)
        )
        case LBVar(name, ty, init) -> {
          val ni = match init { case Some(e) -> Some(value = substTypesExpr(subst, valueSubst, e)); case None -> None }
          LBVar(name = name, ty = substTypesOptTy(subst, valueSubst, ty), init = ni)
        }
        case LBLet(name, ty, init) -> LBLet(
          name = name,
          ty = substTypesOptTy(subst, valueSubst, ty),
          init = substTypesExpr(subst, valueSubst, init)
        )
      }
      SLocal(binding = nb)
    }
    case SAssign(target, op, value) -> SAssign(
      target = substTypesExpr(subst, valueSubst, target),
      op = op,
      value = substTypesExpr(subst, valueSubst, value)
    )
    case SReturn(value) -> {
      match value {
        case Some(e) -> SReturn(value = Some(value = substTypesExpr(subst, valueSubst, e)))
        case None -> SReturn(value = None)
      }
    }
    case SBreak(label) -> SBreak(label = label)
    case SContinue(label) -> SContinue(label = label)
    case SThrow(expr) -> SThrow(expr = substTypesExpr(subst, valueSubst, expr))
    case STry(body, catches, finally_) -> {
      val newCatches: List[CatchClause] = newList()
      var ci = 0
      while ci < catches.count {
        val c = catches[ci]
        newCatches.add(
          CatchClause(
            typeName = c.typeName,
            bindName = c.bindName,
            body = substTypesBlock(subst, valueSubst, c.body),
            span = c.span
          )
        )
        ci = ci + 1
      }
      val newFin = match finally_ { case Some(b) -> Some(value = substTypesBlock(subst, valueSubst, b)); case None -> None }
      STry(body = substTypesBlock(subst, valueSubst, body), catches = newCatches, finally_ = newFin)
    }
    case SDefer(body) -> SDefer(body = substTypesBlock(subst, valueSubst, body))
    case SScope(binding, body) -> SScope(binding = binding, body = substTypesBlock(subst, valueSubst, body))
    case SFor(label, pat, iter, body) -> SFor(
      label = label,
      pat = substTypesPattern(subst, valueSubst, pat),
      iter = substTypesExpr(subst, valueSubst, iter),
      body = substTypesBlock(subst, valueSubst, body)
    )
    case SWhile(label, cond, body) -> SWhile(
      label = label,
      cond = substTypesExpr(subst, valueSubst, cond),
      body = substTypesBlock(subst, valueSubst, body)
    )
    case SLoop(label, body) -> SLoop(label = label, body = substTypesBlock(subst, valueSubst, body))
    case SInvariant(expr) -> SInvariant(expr = substTypesExpr(subst, valueSubst, expr))
    case SExpr(expr) -> SExpr(expr = substTypesExpr(subst, valueSubst, expr))
    case SRule(lhs, rhs) -> SRule(
      lhs = substTypesExpr(subst, valueSubst, lhs),
      rhs = substTypesExpr(subst, valueSubst, rhs)
    )
    case SItem(item) -> SItem(item = item)
  }
  Statement(kind = k, span = s)
}

func substTypesEOB(subst: in Map[String, TypeExpr], valueSubst: in Map[String, Expr], eob: in ExprOrBlock): ExprOrBlock {
  match eob {
    case EOBExpr(e) -> EOBExpr(expr = substTypesExpr(subst, valueSubst, e))
    case EOBBlock(b) -> EOBBlock(block = substTypesBlock(subst, valueSubst, b))
  }
}

// `T.default()` over a type parameter bound to a scalar primitive is that
// primitive's zero value (#8017): `0`, `0i64`, `0u32`, `0.0`, `false`, `""`, ...
// Any other binding keeps the call, which names the bound type.
func scalarDefaultOfParamMono(subst: in Map[String, TypeExpr], fn: in Expr, args: in List[CallArg]): Option[ExprKind] {
  if args.count != 0 {
    return None
  }
  match fn.kind {
    case EMember(recv, memberName) -> {
      if memberName != "default" {
        return None
      }
      match recv.kind {
        case EPath(p) -> {
          if p.segments.count != 1 {
            return None
          }
          match mapGet(subst, p.segments[0]) {
            case Some(te) -> scalarZeroMono(te)
            case None -> None
          }
        }
        case _ -> None
      }
    }
    case _ -> None
  }
}

// `T.default()` over a type parameter bound to a named (distinct or record)
// type is `X.default()` on that type, which `namedTypeDefaultCallMono` lowers
// once the specialised body is rewritten (#8531).
func namedDefaultOfParamMono(subst: in Map[String, TypeExpr], fn: in Expr, args: in List[CallArg]): Option[ExprKind] {
  if args.count != 0 {
    return None
  }
  match fn.kind {
    case EMember(recv, memberName) -> {
      if memberName != "default" {
        return None
      }
      match recv.kind {
        case EPath(p) -> {
          if p.segments.count != 1 {
            return None
          }
          match mapGet(subst, p.segments[0]) {
            case Some(te) -> match te.kind {
              case TRef(tp) -> {
                if tp.segments.count != 1 {
                  return None
                }
                val tyPath = singleSegPathExpr(tp.segments[0], recv.span)
                Some(value = ECall(fn = Expr(kind = EMember(receiver = tyPath, memberName = "default"), span = fn.span), args = args))
              }
              case _ -> None
            }
            case None -> None
          }
        }
        case _ -> None
      }
    }
    case _ -> None
  }
}

func scalarZeroMono(te: in TypeExpr): Option[ExprKind] {
  match te.kind {
    case TParen(inner) -> scalarZeroMono(inner)
    case TRef(path) -> {
      if path.segments.count != 1 {
        return None
      }
      val n = path.segments[0]
      if n == "Int" or n == "Nat" {
        return Some(value = ELiteral(lit = LInt(value = 0i64, suffix = NoIntSuffix, raw = "")))
      }
      if n == "Long" {
        return Some(value = ELiteral(lit = LInt(value = 0i64, suffix = I64, raw = "")))
      }
      if n == "UInt" {
        return Some(value = ELiteral(lit = LInt(value = 0i64, suffix = U32, raw = "")))
      }
      if n == "ULong" {
        return Some(value = ELiteral(lit = LInt(value = 0i64, suffix = U64, raw = "")))
      }
      if n == "Byte" {
        return Some(value = ELiteral(lit = LInt(value = 0i64, suffix = U8, raw = "")))
      }
      if n == "Float" {
        return Some(value = ELiteral(lit = LFloat(value = 0.0, suffix = F32, raw = "")))
      }
      if n == "Double" {
        return Some(value = ELiteral(lit = LFloat(value = 0.0, suffix = F64, raw = "")))
      }
      if n == "Bool" {
        return Some(value = ELiteral(lit = LBool(value = false)))
      }
      if n == "String" {
        return Some(value = ELiteral(lit = LString(text = "")))
      }
      if n == "Char" {
        return Some(value = ELiteral(lit = LChar(codepoint = 0)))
      }
      if n == "Unit" {
        return Some(value = ELiteral(lit = LUnit))
      }
      None
    }
    case _ -> None
  }
}

// The zero value of `te` for `X.default()` on a type that derives `Default`
// (#8531): a scalar's literal zero, a distinct type's `X.from(<zero of its
// underlying type>)`, a non-generic record's constructor with each field at its
// declared default or its own zero.  `None` when some part has no zero here
// (a generic or recursive type, a collection), which leaves the call alone.
func defaultExprOfTypeMono(state: in MonoState, te: in TypeExpr, span: in Span, depth: in Int): Option[Expr] {
  if depth > 8 {
    return None
  }
  match scalarZeroMono(te) {
    case Some(k) -> return Some(value = Expr(kind = k, span = span))
    case None -> ()
  }
  match te.kind {
    case TParen(inner) -> defaultExprOfTypeMono(state, inner, span, depth)
    case TRef(path) -> if path.segments.count == 1 {
      defaultExprOfNamedMono(state, path.segments[0], span, depth)
    } else {
      None
    }
    case _ -> None
  }
}

func defaultExprOfNamedMono(state: in MonoState, name: in String, span: in Span, depth: in Int): Option[Expr] {
  match mapGet(state.distinctDecls, name) {
    case Some(d) -> {
      match d.generics {
        case Some(_) -> return None
        case None -> ()
      }
      match defaultExprOfTypeMono(state, d.underlying, span, depth + 1) {
        case Some(inner) -> {
          val fromFn = Expr(kind = EMember(receiver = singleSegPathExpr(name, span), memberName = "from"), span = span)
          val fromArgs: List[CallArg] = newList()
          fromArgs.add(CAPositional(expr = inner))
          return Some(value = Expr(kind = ECall(fn = fromFn, args = fromArgs), span = span))
        }
        case None -> return None
      }
    }
    case None -> ()
  }
  match mapGet(state.recordDecls, name) {
    case Some(r) -> {
      match r.generics {
        case Some(_) -> return None
        case None -> ()
      }
      val ctorArgs: List[CallArg] = newList()
      var i = 0
      while i < r.members.count {
        match r.members[i] {
          case RMField(f) -> match f.dflt {
            case Some(_) -> ()
            case None -> match defaultExprOfTypeMono(state, f.ty, span, depth + 1) {
              case Some(z) -> ctorArgs.add(CANamed(name = f.name, value = z, span = span))
              case None -> return None
            }
          }
          case _ -> ()
        }
        i = i + 1
      }
      Some(value = Expr(kind = ECall(fn = singleSegPathExpr(name, span), args = ctorArgs), span = span))
    }
    case None -> None
  }
}

// `X.default()` written on a concrete distinct type or record, or reached by
// substituting `T.default()` at one (#8531).
func namedTypeDefaultCallMono(
  state: in MonoState,
  env: in Map[String, TypeExpr],
  fn: in Expr,
  args: in List[CallArg],
  span: in Span,
): Option[Expr] {
  if args.count != 0 {
    return None
  }
  match fn.kind {
    case EMember(recv, memberName) -> {
      if memberName != "default" {
        return None
      }
      match recv.kind {
        case EPath(p) -> {
          if p.segments.count != 1 or env.containsKey(p.segments[0]) or state.moduleValTypes.containsKey(p.segments[0]) {
            return None
          }
          defaultExprOfNamedMono(state, p.segments[0], span, 0)
        }
        case _ -> None
      }
    }
    case _ -> None
  }
}

// `f[T](...)` inside a generic whose own parameter `T` is an explicit type
// argument of the call: the parser spells the type application as an index,
// whose `T` is a name, not a type, so specialising the enclosing generic
// rewrites the call to a type application over the substituted types
// (#8280).  Only when every index is a bare name and at least one is a
// substituted parameter; any other index is a genuine value index.
func explicitTypeArgsOverParamsMono(subst: in Map[String, TypeExpr], fn: in Expr): Option[Expr] {
  match fn.kind {
    case EIndex(recv, idxs) -> {
      if idxs.count == 0 {
        return None
      }
      val targs: List[TypeArg] = newList()
      var any = false
      for ix in idxs {
        match ix.kind {
          case EPath(p) -> {
            if p.segments.count != 1 {
              return None
            }
            match mapGet(subst, p.segments[0]) {
              case Some(te) -> {
                any = true
                targs.add(TAType(ty = te))
              }
              case None -> targs.add(TAType(ty = TypeExpr(kind = TRef(path = p), span = ix.span)))
            }
          }
          case _ -> return None
        }
      }
      if any {
        Some(value = Expr(kind = ETypeApp(fn = recv, args = targs), span = fn.span))
      } else {
        None
      }
    }
    case _ -> None
  }
}

func substQuantBinders(
  subst: in Map[String, TypeExpr],
  valueSubst: in Map[String, Expr],
  binders: in List[PropertyBinder],
): List[PropertyBinder] {
  val res: List[PropertyBinder] = newList()
  var i = 0
  while i < binders.count {
    val b = binders[i]
    res.add(PropertyBinder(name = b.name, ty = substTypeExpr(subst, valueSubst, b.ty), span = b.span))
    i = i + 1
  }
  return res
}

func substTypesOptExpr(
  subst: in Map[String, TypeExpr], valueSubst: in Map[String, Expr], oe: in Option[Expr]
): Option[Expr] {
  match oe {
    case Some(e) -> Some(value = substTypesExpr(subst, valueSubst, e))
    case None -> None
  }
}

func substTypesExpr(subst: in Map[String, TypeExpr], valueSubst: in Map[String, Expr], expr: in Expr): Expr {
  val s = expr.span
  val k = match expr.kind {
    case EParen(inner) -> EParen(inner = substTypesExpr(subst, valueSubst, inner))
    case ETuple(es) -> {
      val ne: List[Expr] = newList()
      var i = 0
      while i < es.count {
        ne.add(substTypesExpr(subst, valueSubst, es[i]))
        i = i + 1
      }
      ETuple(exprs = ne)
    }
    case EList(es) -> {
      val ne: List[Expr] = newList()
      var i = 0
      while i < es.count {
        ne.add(substTypesExpr(subst, valueSubst, es[i]))
        i = i + 1
      }
      EList(exprs = ne)
    }
    case EIf(cond, thenBranch, elseBranch, thenForm) -> {
      val ne = match elseBranch { case Some(eb) -> Some(value = substTypesEOB(subst, valueSubst, eb)); case None -> None }
      EIf(
        cond = substTypesExpr(subst, valueSubst, cond),
        thenBranch = substTypesEOB(subst, valueSubst, thenBranch),
        elseBranch = ne,
        thenForm = thenForm
      )
    }
    case EMatch(scrutinee, arms) -> {
      val na: List[MatchArm] = newList()
      var i = 0
      while i < arms.count {
        val arm = arms[i]
        val ng = match arm.guard { case Some(g) -> Some(value = substTypesExpr(subst, valueSubst, g)); case None -> None }
        na.add(
          MatchArm(
            pattern = substTypesPattern(subst, valueSubst, arm.pattern),
            guard = ng,
            body = substTypesEOB(subst, valueSubst, arm.body),
            span = arm.span
          )
        )
        i = i + 1
      }
      EMatch(scrutinee = substTypesExpr(subst, valueSubst, scrutinee), arms = na)
    }
    case EAwait(inner) -> EAwait(inner = substTypesExpr(subst, valueSubst, inner))
    case EYield(inner) -> EYield(inner = substTypesExpr(subst, valueSubst, inner))
    case ESpawn(inner) -> ESpawn(inner = substTypesExpr(subst, valueSubst, inner))
    case ETry(inner) -> ETry(inner = substTypesExpr(subst, valueSubst, inner))
    case EOld(inner) -> EOld(inner = substTypesExpr(subst, valueSubst, inner))
    case EForall(binders, whereExpr, body, bf) -> EForall(
      binders = substQuantBinders(subst, valueSubst, binders),
      whereExpr = substTypesOptExpr(subst, valueSubst, whereExpr),
      body = substTypesExpr(subst, valueSubst, body),
      bodyForm = bf
    )
    case EExists(binders, whereExpr, body, bf) -> EExists(
      binders = substQuantBinders(subst, valueSubst, binders),
      whereExpr = substTypesOptExpr(subst, valueSubst, whereExpr),
      body = substTypesExpr(subst, valueSubst, body),
      bodyForm = bf
    )
    case ELambda(lambdaParams, body) -> {
      val nps: List[LambdaParam] = newList()
      var i = 0
      while i < lambdaParams.count {
        val lp = lambdaParams[i]
        nps.add(LambdaParam(name = lp.name, ty = substTypesOptTy(subst, valueSubst, lp.ty), span = lp.span))
        i = i + 1
      }
      ELambda(lambdaParams = nps, body = substTypesBlock(subst, valueSubst, body))
    }
    case ECall(fn, args) -> {
      val na: List[CallArg] = newList()
      var i = 0
      while i < args.count {
        match args[i] {
          case CAPositional(e) -> na.add(CAPositional(expr = substTypesExpr(subst, valueSubst, e)))
          case CANamed(n, e, span) -> na.add(CANamed(name = n, value = substTypesExpr(subst, valueSubst, e), span = span))
        }
        i = i + 1
      }
      match scalarDefaultOfParamMono(subst, fn, na) {
        case Some(zero) -> zero
        case None -> match namedDefaultOfParamMono(subst, fn, na) {
          case Some(named) -> named
          case None -> match explicitTypeArgsOverParamsMono(subst, fn) {
            case Some(typeApp) -> ECall(fn = typeApp, args = na)
            case None -> ECall(fn = substTypesExpr(subst, valueSubst, fn), args = na)
          }
        }
      }
    }
    case ETypeApp(fn, args) -> {
      val na: List[TypeArg] = newList()
      var i = 0
      while i < args.count {
        match args[i] {
          case TAType(_) -> na.add(substTypeArg(subst, valueSubst, args[i]))
          case TAValue(e) -> na.add(TAValue(expr = substTypesExpr(subst, valueSubst, e)))
        }
        i = i + 1
      }
      ETypeApp(fn = substTypesExpr(subst, valueSubst, fn), args = na)
    }
    case EIndex(receiver, indices) -> {
      val ni: List[Expr] = newList()
      var i = 0
      while i < indices.count {
        ni.add(substTypesExpr(subst, valueSubst, indices[i]))
        i = i + 1
      }
      EIndex(receiver = substTypesExpr(subst, valueSubst, receiver), indices = ni)
    }
    case EMember(receiver, memberName) -> EMember(
      receiver = substTypesExpr(subst, valueSubst, receiver),
      memberName = memberName
    )
    case EPropagate(inner) -> EPropagate(inner = substTypesExpr(subst, valueSubst, inner))
    case EPrefix(op, operand) -> EPrefix(op = op, operand = substTypesExpr(subst, valueSubst, operand))
    case EBinop(op, lhs, rhs) -> EBinop(
      op = op,
      lhs = substTypesExpr(subst, valueSubst, lhs),
      rhs = substTypesExpr(subst, valueSubst, rhs)
    )
    case ERange(bound) -> {
      val nb = match bound {
        case RBClosed(lo, hi) -> RBClosed(
          lo = substTypesExpr(subst, valueSubst, lo),
          hi = substTypesExpr(subst, valueSubst, hi)
        )
        case RBHalfOpen(lo, hi, bareDotDot) -> RBHalfOpen(
          lo = substTypesExpr(subst, valueSubst, lo),
          hi = substTypesExpr(subst, valueSubst, hi),
          bareDotDot = bareDotDot
        )
        case RBLowerOpen(hi) -> RBLowerOpen(hi = substTypesExpr(subst, valueSubst, hi))
        case RBUpperOpen(lo) -> RBUpperOpen(lo = substTypesExpr(subst, valueSubst, lo))
      }
      ERange(bound = nb)
    }
    case EAssign(target, op, value) -> EAssign(
      target = substTypesExpr(subst, valueSubst, target),
      op = op,
      value = substTypesExpr(subst, valueSubst, value)
    )
    case EBlock(block) -> EBlock(block = substTypesBlock(subst, valueSubst, block))
    case EUnsafe(block) -> EUnsafe(block = substTypesBlock(subst, valueSubst, block))
    case EInterpolated(segments) -> {
      val ns: List[InterpolatedSegment] = newList()
      var i = 0
      while i < segments.count {
        match segments[i] {
          case ISText(text, span) -> ns.add(ISText(text = text, span = span))
          case ISExpr(e) -> ns.add(ISExpr(expr = substTypesExpr(subst, valueSubst, e)))
        }
        i = i + 1
      }
      EInterpolated(segments = ns)
    }
    // All remaining ExprKind variants (ELiteral, ECall, EIndex, EBinOp, etc.)
    // pass through unchanged.  None of the unlisted variants embed a TypeExpr
    // directly — type annotations are carried at the statement level
    // (SLocal with a declared type) and handled by substTypesStmt.  If new
    // expression forms with embedded TypeExprs are added to ExprKind, they
    // must be listed explicitly here.
    case _ -> expr.kind
  }
  Expr(kind = k, span = s)
}

func substTypesFunctionBody(
  subst: in Map[String, TypeExpr], valueSubst: in Map[String, Expr], body: in FunctionBody
): FunctionBody {
  match body {
    case FBExpr(e) -> FBExpr(expr = substTypesExpr(subst, valueSubst, e))
    case FBBlock(b) -> FBBlock(block = substTypesBlock(subst, valueSubst, b))
  }
}

/// `fn` with each of `names` replaced by the matching entry of `args` in its parameter and result
/// types and in the type annotations of its body, keeping its name, own generics, annotations and
/// contracts.  A default method of a generic interface is copied into `impl Holder[Int] for X` this
/// way, with the interface's parameters replaced by the impl's arguments (#7791).  `fn` itself when
/// the counts differ.
pub func substGenericsInDecl(fn: in FunctionDecl, names: in List[String], args: in List[TypeExpr]): FunctionDecl {
  if names.count != args.count or names.count == 0 {
    return fn
  }
  val subst: Map[String, TypeExpr] = newMap()
  val valueSubst: Map[String, Expr] = newMap()
  var i = 0
  while i < names.count {
    subst.add(names[i], args[i])
    i = i + 1
  }
  val newParams: List[Param] = newList()
  for p in fn.params {
    newParams.add(p.copy(ty = substTypeExpr(subst, valueSubst, p.ty)))
  }
  var newRet: Option[TypeExpr] = None
  match fn.ret {
    case Some(r) -> {
      newRet = Some(value = substTypeExpr(subst, valueSubst, r))
    }
    case None -> ()
  }
  var newBody: Option[FunctionBody] = None
  match fn.body {
    case Some(b) -> {
      newBody = Some(value = substTypesFunctionBody(subst, valueSubst, b))
    }
    case None -> ()
  }
  fn.copy(params = newParams, ret = newRet, body = newBody)
}

// ─────────────────────────────────────────────────────────────────────────────
// §11. Function specialisation — substitute type vars in decl structure
// ─────────────────────────────────────────────────────────────────────────────
// The `"Type.Member"` string of an `@externTarget(...)` annotation, or "".
func externTargetStringMono(anns: in List[Annotation]): String {
  var i = 0
  while i < anns.count {
    val segs = anns[i].name.segments
    if segs.count == 1 and segs[0] == "externTarget" {
      var j = 0
      while j < anns[i].args.count {
        match anns[i].args[j] {
          case ALiteral(v, _) -> match v { case AVString(s, _) -> { return s }; case _ -> () }
          case AAName(_, v, _) -> match v { case AVString(s, _) -> { return s }; case _ -> () }
          case _ -> ()
        }
        j = j + 1
      }
    }
    i = i + 1
  }
  ""
}

// True iff the function is an `@externTarget` over a *generic declaring type*
// (the target's type name carries a `\`N` arity suffix, e.g.
// `ConcurrentDictionary\`2`).  Only such externs are kept un-specialised by the
// monomorphizer: the MSIL backend's `emitGenericExternMember` can emit them, and
// a zero-arg ctor extern invoked from a module-`val` initializer (never walked
// by the monomorphizer) needs the generic definition to survive.  An extern over
// a NON-generic type (`Monitor.Enter`) is always reachable through its
// specialised call-site copies and never needs keeping; keeping it broadly would
// also force the JVM backend — which has no generic-extern emission — to compile
// erased collection-kernel externs (`newList` → `java.util.ArrayList.<init>`)
// it previously dropped, tripping F0015-J.
func annsKeepGenericExternMono(anns: in List[Annotation]): Bool {
  Str.contains(externTargetStringMono(anns), "`")
}

// True iff the annotation list carries `@axiom(...)`.
func annsHaveAxiomMono(anns: in List[Annotation]): Bool {
  var i = 0
  while i < anns.count {
    val segs = anns[i].name.segments
    if segs.count == 1 and segs[0] == "axiom" {
      return true
    }
    i = i + 1
  }
  false
}

// True iff the annotation list carries `@externTarget(...)` (regardless of
// whether the target string names a generic declaring type — that finer
// distinction is `annsKeepGenericExternMono`'s job).
func annsHaveExternTargetMono(anns: in List[Annotation]): Bool {
  externTargetStringMono(anns).length > 0
}

// True iff a generic tagged `@axiom` is a genuinely PROOF-ONLY declaration —
// no `@externTarget`, so it has no real runtime FFI body for codegen to ever
// emit and is legitimately exempt from specialisation/M0002 entirely.  A
// generic carrying BOTH `@axiom` and `@externTarget` (the documented,
// spec-sanctioned pattern for a real per-function FFI boundary — docs/01
// §6.5 — as opposed to the more common PACKAGE-level `@axiom` covering a
// whole `_kernel/*.l` file) is real runtime code and must NOT get this
// exemption: it needs the same specialisation (and, on inference failure,
// the same M0002 diagnostic) as any other same-package generic, just like
// `annsKeepGenericExternMono` already carves out generic-declaring-type
// externs from the DROP decision for the same reason.  Before this,
// `@axiom` alone silently suppressed both the diagnostic AND (Phase 2)
// the specialised replacement for calls mono failed to infer, so a call
// site was left referencing a declaration codegen had already dropped —
// the exact #5621/#5516 silent-drop symptom class, for a class of generic
// this file's own axiom check was never meant to protect (#6594).
func annsAxiomOnlyMono(anns: in List[Annotation]): Bool {
  annsHaveAxiomMono(anns) and not annsHaveExternTargetMono(anns)
}

// Reserved compiler-internal marker (never parseable from source — `__lyric_`
// names are reserved): tags a FunctionDecl synthesized by
// `unionCtorInferenceDecls` purely so `inferExprTE` can type a union-case
// constructor call (`Some(value = 1)` → `Option[Int]`).  Marked decls join
// `funcDecls` (the inference surface) but NEVER `genDecls`: rewriting the
// call site to a specialised name (`Some__Int`) would break codegen's
// by-case-name union-construction resolution, and the decl has no body to
// specialise.
func annsInferenceOnlyMono(anns: in List[Annotation]): Bool {
  var i = 0
  while i < anns.count {
    val segs = anns[i].name.segments
    if segs.count == 1 and (segs[0] == "__lyric_union_ctor_infer" or segs[0] == "__lyric_inference_only") {
      return true
    }
    i = i + 1
  }
  false
}

// Append one inference-only constructor FunctionDecl for `decl` to
// `ctorDecls` when `decl` is generic — see `unionCtorInferenceDecls`'s
// docstring (the record half of #4870/#5604's synthesis).  Skipped for
// non-generic records: there is no type parameter to pin.
func recordCtorInferenceDecl(decl: in RecordDecl, ctorDecls: in List[FunctionDecl]): Unit {
  val typeParamNames = extractTypeParamNames(decl.generics)
  if typeParamNames.count == 0 {
    return
  }
  val retArgs: List[TypeArg] = newList()
  var gi = 0
  while gi < typeParamNames.count {
    retArgs.add(TAType(ty = TypeExpr(kind = TRef(path = singleSegPath(typeParamNames[gi])), span = decl.span)))
    gi = gi + 1
  }
  val retTe = TypeExpr(kind = TGenericApp(head = singleSegPath(decl.name), args = retArgs), span = decl.span)
  val marker: List[Annotation] = newList()
  val markerArgs: List[AnnotationArg] = newList()
  marker.add(Annotation(name = singleSegPath("__lyric_union_ctor_infer"), args = markerArgs, span = decl.span))
  val ctorParams: List[Param] = newList()
  var fi = 0
  while fi < decl.members.count {
    match decl.members[fi] {
      case RMField(f) -> {
        val pAnns: List[Annotation] = newList()
        ctorParams.add(
          Param(mode = PMIn, modeExplicit = false, name = f.name, ty = f.ty, dflt = None, annotations = pAnns, span = f.span)
        )
      }
      case _ -> {
      }
    }
    fi = fi + 1
  }
  val noDocs: List[DocComment] = newList()
  val noContracts: List[ContractClause] = newList()
  ctorDecls.add(
    FunctionDecl(
      docComments = noDocs,
      annotations = marker,
      visibility = None,
      isAsync = false,
      name = decl.name,
      generics = decl.generics,
      params = ctorParams,
      ret = Some(value = retTe),
      whereClause = None,
      contracts = noContracts,
      body = None,
      span = decl.span
    )
  )
}

/// Synthesize one inference-only constructor FunctionDecl per union case
/// AND per generic record/exposed-record in `items` (`case Some(value: T)`
/// of `union Option[T]` -> `func Some[T](value: T): Option[T]`; `record
/// Box[T] { item: T }` -> `func Box[T](item: T): Box[T]`; both body-less,
/// tagged with the reserved `__lyric_union_ctor_infer` annotation).  Feed
/// the result into the monomorphizer's imported-generics list so a generic
/// call whose only type-argument source is a constructor-call argument
/// (`isSome(Some(value = 1))`) can bind its type parameters instead of
/// silently staying generic (#5604).  Positional case fields synthesize
/// `field<i>` parameter names; inference unifies positionally, so the names
/// only need to be distinct.
///
/// The record half (#4870) closes a companion gap: `ctorSynthOfArg` /
/// `partialUnifyCtorArg` recognise a NESTED constructor-call argument
/// (`Branch(left = Box(item = 10), …)`) and pin the outer type parameter
/// from the inner constructor's own inferred field types — but only when
/// the inner constructor has an entry in `state.funcDecls` (checked by
/// bare name).  Before this, only union cases got such an entry, so a
/// GENERIC RECORD used as a case-field type (`left: Box[T]` on `Tree[T]`)
/// never pinned `T` from `Box(item = 10)`'s own `10` argument — `T` fell
/// through to the `fillsUnpinned` Object default, so a same-package generic
/// function receiving the value (`rightItem(t, 0)`) specialised against the
/// wrong (Object-erased) instantiation while codegen's REIFIED in-bundle
/// generics (docs/43) constructed the real `Tree<Int32>` — a mismatch the
/// CLR verifier rejects (`StackUnexpected`, `Tree`1<int32>` vs
/// `Tree`1<object>`) and the JIT faults as `InvalidProgramException`.
/// Non-generic records are skipped — they have no type parameter for this
/// mechanism to pin.
pub func unionCtorInferenceDecls(items: in List[Item]): List[FunctionDecl] {
  val ctorDecls: List[FunctionDecl] = newList()
  var i = 0
  while i < items.count {
    match items[i].kind {
      case IRecord(decl) -> recordCtorInferenceDecl(decl, ctorDecls)
      case IExposedRec(decl) -> recordCtorInferenceDecl(decl, ctorDecls)
      case IUnion(decl) -> {
        val typeParamNames = extractTypeParamNames(decl.generics)
        val retTe = if typeParamNames.count > 0 {
          val retArgs: List[TypeArg] = newList()
          var gi = 0
          while gi < typeParamNames.count {
            retArgs.add(TAType(ty = TypeExpr(kind = TRef(path = singleSegPath(typeParamNames[gi])), span = decl.span)))
            gi = gi + 1
          }
          TypeExpr(kind = TGenericApp(head = singleSegPath(decl.name), args = retArgs), span = decl.span)
        } else {
          TypeExpr(kind = TRef(path = singleSegPath(decl.name)), span = decl.span)
        }
        val marker: List[Annotation] = newList()
        val markerArgs: List[AnnotationArg] = newList()
        marker.add(Annotation(name = singleSegPath("__lyric_union_ctor_infer"), args = markerArgs, span = decl.span))
        var ci = 0
        while ci < decl.cases.count {
          val c = decl.cases[ci]
          val ctorParams: List[Param] = newList()
          var fi = 0
          while fi < c.fields.count {
            val pName = match c.fields[fi] { case UFNamed(fname, _, _) -> fname; case UFPos(_, _) -> "field" + toString(fi) }
            val pTy = match c.fields[fi] { case UFNamed(_, fty, _) -> fty; case UFPos(fty, _) -> fty }
            val pAnns: List[Annotation] = newList()
            ctorParams.add(
              Param(mode = PMIn, modeExplicit = false, name = pName, ty = pTy, dflt = None, annotations = pAnns, span = c.span)
            )
            fi = fi + 1
          }
          val noDocs: List[DocComment] = newList()
          val noContracts: List[ContractClause] = newList()
          ctorDecls.add(
            FunctionDecl(
              docComments = noDocs,
              annotations = marker,
              visibility = None,
              isAsync = false,
              name = c.name,
              generics = decl.generics,
              params = ctorParams,
              ret = Some(value = retTe),
              whereClause = None,
              contracts = noContracts,
              body = None,
              span = c.span
            )
          )
          ci = ci + 1
        }
      }
      case _ -> ()
    }
    i = i + 1
  }
  ctorDecls
}

/// `decl`, a generic function, as the non-generic `specName` with `subst`
/// and `valueSubst` applied to its signature and its whole body: the
/// declaration a specialisation is type-checked as (#7842).
/// A value-generic record's declaration with its value generic parameters
/// replaced by `valueSubst` (D169): field types, invariants, and each
/// method's parameters, result, contracts and body.  The record's type
/// parameters and each method's own generics are kept, so the result is an
/// ordinary type-generic record named `specName`.
pub func specializeRecordValues(decl: in RecordDecl, specName: in String, valueSubst: in Map[String, Expr]): RecordDecl {
  val noTypes: Map[String, TypeExpr] = newMap()
  val typeParams: List[GenericParam] = newList()
  match decl.generics {
    case Some(g) -> {
      for gp in g.params {
        match gp {
          case GPType(_, _) -> typeParams.add(gp)
          case GPValue(_, _, _) -> ()
        }
      }
    }
    case None -> ()
  }
  val generics: Option[GenericParams] = match decl.generics {
    case Some(g) -> if typeParams.count > 0 {
      Some(value = g.copy(params = typeParams))
    } else {
      None
    }
    case None -> None
  }
  val members: List[RecordMember] = newList()
  for m in decl.members {
    match m {
      case RMField(fd) -> members.add(
        RMField(
          field = fd.copy(
            ty = substTypeExpr(noTypes, valueSubst, fd.ty),
            dflt = match fd.dflt {
              case Some(d) -> Some(value = substExprValue(valueSubst, d))
              case None -> None
            }
          )
        )
      )
      case RMInvariant(inv) -> members.add(RMInvariant(inv = inv.copy(expr = substExprValue(valueSubst, inv.expr))))
      case RMFunc(fn) -> members.add(RMFunc(fn = substValueGenericsInMethod(fn, valueSubst)))
    }
  }
  decl.copy(name = specName, generics = generics, members = members)
}

func substValueGenericsInMethod(fn: in FunctionDecl, valueSubst: in Map[String, Expr]): FunctionDecl {
  val noTypes: Map[String, TypeExpr] = newMap()
  val params: List[Param] = newList()
  for p in fn.params {
    params.add(
      p.copy(
        ty = substTypeExpr(noTypes, valueSubst, p.ty),
        dflt = match p.dflt { case Some(d) -> Some(value = substExprValue(valueSubst, d)); case None -> None }
      )
    )
  }
  var ret: Option[TypeExpr] = None
  match fn.ret {
    case Some(r) -> {
      ret = Some(value = substTypeExpr(noTypes, valueSubst, r))
    }
    case None -> ()
  }
  val contracts: List[ContractClause] = newList()
  for c in fn.contracts {
    contracts.add(
      match c {
        case CCRequires(e, sp) -> CCRequires(expr = substExprValue(valueSubst, e), span = sp)
        case CCEnsures(e, sp) -> CCEnsures(expr = substExprValue(valueSubst, e), span = sp)
        case CCWhen(e, sp) -> CCWhen(expr = substExprValue(valueSubst, e), span = sp)
        case CCDecreases(e, sp) -> CCDecreases(expr = substExprValue(valueSubst, e), span = sp)
        case CCRaises(_, _) -> c
      }
    )
  }
  fn.copy(params = params, ret = ret, contracts = contracts, body = substValueInBody(valueSubst, fn.body))
}

pub func specializeFuncDecl(
  decl: in FunctionDecl,
  specName: in String,
  subst: in Map[String, TypeExpr],
  valueSubst: in Map[String, Expr],
): FunctionDecl {
  val sd = specializeFunc(decl, specName, subst, valueSubst)
  FunctionDecl(
    docComments = sd.docComments,
    annotations = sd.annotations,
    visibility = sd.visibility,
    isAsync = sd.isAsync,
    name = sd.name,
    generics = None,
    params = sd.params,
    ret = sd.ret,
    whereClause = None,
    contracts = sd.contracts,
    body = substValueInBody(valueSubst, sd.body),
    span = sd.span
  )
}

func specializeFunc(
  decl: in FunctionDecl,
  specName: in String,
  subst: in Map[String, TypeExpr],
  valueSubst: in Map[String, Expr],
): FunctionDecl {
  val newParams: List[Param] = newList()
  var i = 0
  while i < decl.params.count {
    val p = decl.params[i]
    newParams.add(
      Param(
        mode = p.mode,
        modeExplicit = p.modeExplicit,
        name = p.name,
        ty = substTypeExpr(subst, valueSubst, p.ty),
        dflt = p.dflt,
        annotations = p.annotations,
        span = p.span
      )
    )
    i = i + 1
  }
  // Build `newRet` via a typed `var` + assignment rather than a `match`
  // expression whose two arms (`None` / `Some(...)`) the bootstrap F# emitter
  // unifies to `Option<object>` instead of `Option<TypeExpr>`.  A widened
  // `Option<object>` value stored in the `ret: Option[TypeExpr]` slot then
  // matches neither `case Some` nor `case None` in the self-hosted codegen's
  // `lowerFuncMsil` (isinst against `Option<TypeExpr>` fails), the match falls
  // through, and `retTy` is left null — an NRE on every called generic.
  // Constructing `Some(...)` in assignment position (expected type
  // `Option[TypeExpr]`) keeps the type argument concrete.
  var newRet: Option[TypeExpr] = None
  match decl.ret {
    case None -> {
    }
    case Some(r) -> {
      newRet = Some(value = substTypeExpr(subst, valueSubst, r))
    }
  }
  val emptyDocs: List[DocComment] = newList()
  // Preserve `@externTarget` (and the `@externStatic` / `@externInstance`
  // resolve hints) on the specialised copy: a monomorphised generic extern
  // wrapper (`cdSetItem[K, V]` -> `cdSetItem__String__RateEntry`) must keep
  // its kernel-boundary annotation, or codegen falls through to the
  // placeholder `= ()` body and emits a broken `ldnull; ret` stub — invalid
  // IL for a `Unit`/void return, and a silent always-false for a `Bool`
  // return (#3392 / #3175).  Every other annotation (`@stable`, `@axiom`,
  // doc markers, …) is intentionally dropped — a specialised copy is a fresh
  // codegen target, not a re-published surface.
  val keptAnns: List[Annotation] = newList()
  var ai = 0
  while ai < decl.annotations.count {
    val segs = decl.annotations[ai].name.segments
    // `originAnnotationName()` too: codegen resolves the specialised body's
    // unqualified names against the declaring package (D-progress-946).
    if segs.count == 1 and (segs[0] == "externTarget" or segs[0] == "externStatic" or segs[0] == "externInstance" or segs[0] == originAnnotationName()) {
      keptAnns.add(decl.annotations[ai])
    }
    ai = ai + 1
  }
  // Substitute type-variable annotations inside the body too (#2557): a typed
  // local such as `val acc: List[T]` must become `List[Int]` in the specialised
  // copy, otherwise codegen emits a `List<Pkg.T>` over a non-existent CLR type.
  val newBody = match decl.body {
    case Some(b) -> Some(value = substTypesFunctionBody(subst, valueSubst, b))
    case None -> None
  }
  FunctionDecl(
    docComments = emptyDocs,
    annotations = keptAnns,
    visibility = None,
    isAsync = decl.isAsync,
    name = specName,
    generics = None,
    params = newParams,
    ret = newRet,
    whereClause = None,
    contracts = decl.contracts,
    body = newBody,
    span = decl.span
  )
}

// ─────────────────────────────────────────────────────────────────────────────
// §11b. Constraint validation
// ─────────────────────────────────────────────────────────────────────────────
// Validate that the type substitution satisfies the function's declared
// `where T: …` bounds.  This is a best-effort spot check: when the bound
// names a well-known derive marker (the same closed vocabulary the type
// checker's `isKnownDeriveMarker` validates with T0051) and the type
// argument is a primitive, the primitive's capability set decides —
// every primitive carries Equals/Hash/Compare/Default, only numerics
// carry Sub/Mul/Div/Mod, and Add additionally holds for String
// (concatenation).  Everything else (user types, opaque types,
// interfaces, generic instantiations) accepts silently: mono operates on
// pre-resolution syntax and cannot see `@derive(...)` lists or impls —
// the type checker's `checkBoundsSatisfied` (T0108) owns that half.
// Confirmed mismatches produce an `M0001` error diagnostic at the call
// site span.
func validateWhereBounds(
  decl: in FunctionDecl,
  subst: in Map[String, TypeExpr],
  callSpan: in Span,
  diags: in List[Diagnostic],
): Unit {
  match decl.whereClause {
    case None -> ()
    case Some(wc) -> {
      var i = 0
      while i < wc.bounds.count {
        val bound = wc.bounds[i]
        match mapGet(subst, bound.name) {
          case None -> ()
          case Some(concrete) -> {
            var j = 0
            while j < bound.constraints.count {
              val cref = bound.constraints[j]
              if cref.head.segments.count == 1 {
                val markerName = cref.head.segments[0]
                if isKnownMarker(markerName) and not satisfiesMarker(concrete, markerName) {
                  diags.add(
                    errorDiagnostic(
                      "M0001",
                      "generic call '" + decl.name + "': type argument '" + bound.name + " = " + renderTypeExpr(concrete) +
                        "' does not satisfy 'where " +
                        bound.name +
                        ": " +
                        markerName +
                        "'",
                      callSpan
                    )
                  )
                }
              }
              j = j + 1
            }
          }
        }
        i = i + 1
      }
    }
  }
}

// Mirror of the type checker's `isKnownDeriveMarker`
// (`typechecker_checker.l`) — the single marker vocabulary T0051
// validates `where` bounds against.  A constraint name outside this set
// is either a user interface (accepted silently here; T0108 owns it) or
// was already rejected at the declaration.
func isKnownMarker(name: in String): Bool {
  name == "Add" or name == "Sub" or name == "Mul" or name == "Div" or name == "Mod" or name == "Compare" or
    name == "Hash" or
    name == "Equals" or
    name == "Default"
}

// A concrete type argument satisfies a well-known derive marker unless
// the mismatch can be ruled out syntactically: primitives carry a fixed
// capability set (see `primitiveSatisfiesMarker`).  Any non-primitive
// concrete type passes silently — without a resolver we can't tell
// whether a user-defined type carries the corresponding `@derive(X)`
// annotation; the type checker's T0108 covers that case.
func satisfiesMarker(te: in TypeExpr, marker: in String): Bool {
  match te.kind {
    case TRef(path) -> {
      if path.segments.count == 1 {
        val nm = path.segments[0]
        if isPrimitiveName(nm) {
          primitiveSatisfiesMarker(nm, marker)
        } else {
          // Unknown user type: accept silently (best-effort).
          true
        }
      } else {
        // Qualified name (e.g. `Std.Time.Instant`): accept silently.
        true
      }
    }
    case TParen(inner) -> satisfiesMarker(inner, marker)
    case _ -> true
  }
}

// Which well-known markers a primitive satisfies: equality, hashing,
// ordering, and defaults hold for every primitive; the arithmetic
// markers only for numerics — with `Add` extended to `String`, whose
// `+` is concatenation.  `marker` is already `isKnownMarker`-filtered,
// so the fall-through covers exactly Sub / Mul / Div / Mod.
func primitiveSatisfiesMarker(name: in String, marker: in String): Bool {
  if marker == "Equals" or marker == "Hash" or marker == "Compare" or marker == "Default" {
    return true
  }
  if marker == "Add" {
    return isNumericPrimitiveName(name) or name == "String"
  }
  isNumericPrimitiveName(name)
}

// `Short`/`UShort`/`UByte` deliberately excluded — not real Lyric surface
// types (no `PrimType` backing; see `Lyric.TypeChecker.isNumericPrimitiveName`
// for the full rationale, #6661 residual, D-progress-840). `inferLitTE`
// above is the only producer of a numeric-suffix `TypeExpr` name and never
// emits these three, so this list matching them was always dead.
func isNumericPrimitiveName(name: in String): Bool {
  name == "Int" or name == "Long" or name == "Byte" or name == "UInt" or name == "ULong" or name == "Float" or
    name == "Double"
}

func isPrimitiveName(name: in String): Bool {
  isNumericPrimitiveName(name) or name == "Bool" or name == "Char" or name == "String" or name == "Unit"
}

// `{ __fnref_p0: T0, ... -> Pkg.f(__fnref_p0, ...) }` for a cross-package
// function value (D-progress-963): a lambda every backend lowers, whose body
// is an ordinary qualified call.
pub func funcRefLambdaMono(site: in FuncRefSite, sp: in Span): Expr {
  val lparams: List[LambdaParam] = newList()
  val args: List[CallArg] = newList()
  var i = 0
  while i < site.paramTypes.count {
    val pname = "__fnref_p" + toString(i)
    lparams.add(LambdaParam(name = pname, ty = Some(value = site.paramTypes[i]), span = sp))
    val pseg: List[String] = newList()
    pseg.add(pname)
    args.add(CAPositional(expr = Expr(kind = EPath(path = ModulePath(segments = pseg, span = sp)), span = sp)))
    i = i + 1
  }
  val callee = Expr(kind = EPath(path = ModulePath(segments = site.calleeSegs, span = sp)), span = sp)
  val stmts: List[Statement] = newList()
  stmts.add(Statement(kind = SExpr(expr = Expr(kind = ECall(fn = callee, args = args), span = sp)), span = sp))
  Expr(kind = ELambda(lambdaParams = lparams, body = Block(statements = stmts, span = sp)), span = sp)
}

// ─── Record copy (docs/01 §2.4) ─────────────────────────────────────────────
/// Desugar every record `.copy(...)` call the type checker validated
/// (`sites`, from `SymbolTable.recordCopySites`) into a full constructor
/// call.  Runs directly after type checking, on exactly the file the checker
/// saw, so each site's span key identifies one call: every later pass,
/// contract metadata included, sees the constructor form, and a generic
/// body exported to another package never carries a `.copy` its consumer
/// could not lower.  Only items containing a site are rewritten, and no
/// generic is registered, so nothing is specialised here.
pub func desugarRecordCopiesFile(file: in SourceFile, sites: in Map[String, RecordCopySite]): MonoResult {
  desugarCheckedFile(file, sites, newMap(), newMap(), newMap(), newMap(), newMap(), newMap(), newMap(), newMap())
}

/// The post-type-check desugars: record `.copy(...)` calls (D-progress-948),
/// cross-package function values (D-progress-963), widened function-value
/// call arguments (D-progress-964), the annotations of unannotated
/// function-valued (#7711) and open (#7788) locals, the callee types of calls through
/// function values (#7716) and the element types of the names tuple patterns
/// bind (#7728), the checked types of list literals no collection type
/// was expected of (#7818), the types of the operands the await and `?`
/// hoists bind (#7823), and the calls whose arguments must be evaluated
/// into temporaries to run in source order (D171), each keyed by the type
/// checker's span key.
pub func desugarCheckedFile(
  file: in SourceFile,
  sites: in Map[String, RecordCopySite],
  funcRefSites: in Map[String, FuncRefSite],
  argConversionSites: in Map[String, ArgConversionSite],
  localBindingTypeSites: in Map[String, TypeExpr],
  funcValueCallSites: in Map[String, FuncValueCallSite],
  tuplePatternBindingSites: in Map[String, TuplePatternBindingSite],
  listLiteralTypeSites: in Map[String, ListLiteralTypeSite],
  hoistOperandTypeSites: in Map[String, HoistOperandTypeSite],
  argOrderSites: in Map[String, ArgOrderSite],
  externHostLoopSites: in Map[String, Int] = newMap(),
): MonoResult {
  val noRewrites: Map[String, String] = newMap()
  if sites.count == 0 and funcRefSites.count == 0 and argConversionSites.count == 0 and localBindingTypeSites.count == 0 and funcValueCallSites.count == 0 and tuplePatternBindingSites.count == 0 and listLiteralTypeSites.count == 0 and hoistOperandTypeSites.count == 0 and argOrderSites.count == 0 and externHostLoopSites.count == 0 {
    val noDiags: List[Diagnostic] = newList()
    return MonoResult(
      file = file,
      rewrites = noRewrites,
      diagnostics = noDiags,
      unsignedSpecs = newList(),
      structSpecs = newList(),
      foreignSpecs = newList()
    )
  }
  val offsets: List[Int] = newList()
  val siteKeys = mapKeys(sites)
  var ki = 0
  while ki < siteKeys.count {
    match mapGet(sites, siteKeys[ki]) {
      case Some(site) -> offsets.add(site.startOffset)
      case None -> ()
    }
    ki = ki + 1
  }
  val refKeys = mapKeys(funcRefSites)
  var ri = 0
  while ri < refKeys.count {
    match mapGet(funcRefSites, refKeys[ri]) {
      case Some(site) -> offsets.add(site.startOffset)
      case None -> ()
    }
    ri = ri + 1
  }
  val convKeys = mapKeys(argConversionSites)
  var ci = 0
  while ci < convKeys.count {
    match mapGet(argConversionSites, convKeys[ci]) {
      case Some(site) -> offsets.add(site.startOffset)
      case None -> ()
    }
    ci = ci + 1
  }
  val state = newMonoState(
    newMap(),
    newMap(),
    newMap(),
    newMap(),
    newMap(),
    newMap(),
    newMap(),
    newMap(),
    newMap(),
    newMap(),
    newMap(),
    newMap(),
    sites
  )
  var fi = 0
  while fi < refKeys.count {
    match mapGet(funcRefSites, refKeys[fi]) {
      case Some(site) -> state.funcRefSites.add(refKeys[fi], site)
      case None -> ()
    }
    fi = fi + 1
  }
  var cj = 0
  while cj < convKeys.count {
    match mapGet(argConversionSites, convKeys[cj]) {
      case Some(site) -> state.argConversionSites.add(convKeys[cj], site)
      case None -> ()
    }
    cj = cj + 1
  }
  // Each recorded type carries its initializer's span (`recordLocalFuncType`,
  // `resolveOpenBindingSites`).
  val localKeys = mapKeys(localBindingTypeSites)
  var li = 0
  while li < localKeys.count {
    match mapGet(localBindingTypeSites, localKeys[li]) {
      case Some(te) -> {
        state.localBindingTypeSites.add(localKeys[li], te)
        offsets.add(te.span.startPos.offset)
      }
      case None -> ()
    }
    li = li + 1
  }
  val callKeys = mapKeys(funcValueCallSites)
  var vi = 0
  while vi < callKeys.count {
    match mapGet(funcValueCallSites, callKeys[vi]) {
      case Some(site) -> if not site.conflicting {
        state.funcValueCallSites.add(callKeys[vi], site)
        offsets.add(site.startOffset)
      }
      case None -> ()
    }
    vi = vi + 1
  }
  for hk in mapKeys(externHostLoopSites) {
    match mapGet(externHostLoopSites, hk) {
      case Some(startOffset) -> {
        state.externHostLoopSites.add(hk, startOffset)
        offsets.add(startOffset)
      }
      case None -> ()
    }
  }
  val tupleKeys = mapKeys(tuplePatternBindingSites)
  var ti = 0
  while ti < tupleKeys.count {
    match mapGet(tuplePatternBindingSites, tupleKeys[ti]) {
      case Some(site) -> if not site.conflicting {
        state.tuplePatternBindingSites.add(tupleKeys[ti], site)
        offsets.add(site.startOffset)
      }
      case None -> ()
    }
    ti = ti + 1
  }
  val litKeys = mapKeys(listLiteralTypeSites)
  var ei = 0
  while ei < litKeys.count {
    match mapGet(listLiteralTypeSites, litKeys[ei]) {
      case Some(site) -> if not site.conflicting {
        state.listLiteralTypeSites.add(litKeys[ei], site)
        offsets.add(site.startOffset)
      }
      case None -> ()
    }
    ei = ei + 1
  }
  val hoistKeys = mapKeys(hoistOperandTypeSites)
  var hi = 0
  while hi < hoistKeys.count {
    match mapGet(hoistOperandTypeSites, hoistKeys[hi]) {
      case Some(site) -> if not site.conflicting {
        state.hoistOperandTypeSites.add(hoistKeys[hi], site)
        offsets.add(site.startOffset)
      }
      case None -> ()
    }
    hi = hi + 1
  }
  val orderKeys = mapKeys(argOrderSites)
  var oi = 0
  while oi < orderKeys.count {
    match mapGet(argOrderSites, orderKeys[oi]) {
      case Some(site) -> {
        state.argOrderSites.add(orderKeys[oi], site)
        offsets.add(site.startOffset)
      }
      case None -> ()
    }
    oi = oi + 1
  }
  val items: List[Item] = newList()
  var i = 0
  while i < file.items.count {
    val item = file.items[i]
    if spanContainsAnyOffset(item.span, offsets) {
      items.add(
        Item(
          docComments = item.docComments,
          annotations = item.annotations,
          visibility = item.visibility,
          kind = desugarCopiesInItemKind(state, item.kind),
          span = item.span
        )
      )
    } else {
      items.add(item)
    }
    i = i + 1
  }
  val desugared = SourceFile(
    moduleDoc = file.moduleDoc,
    files = file.files,
    fileAnnotations = file.fileAnnotations,
    packageDecl = file.packageDecl,
    imports = file.imports,
    items = items,
    span = file.span
  )
  MonoResult(
    file = desugared,
    rewrites = noRewrites,
    diagnostics = state.diags,
    unsignedSpecs = newList(),
    structSpecs = newList(),
    foreignSpecs = newList()
  )
}

// The `.copy` site for a call inside a specialised generic from another
// package: the receiver's type, as inferred in the specialised body, names a
// record this file knows that declares no `copy` method of its own.
func foreignCopySiteMono(
  state: in MonoState, env: in Map[String, TypeExpr], recv: in Expr, sp: in Span
): Option[RecordCopySite] {
  match inferExprTE(state, env, recv) {
    case Some(te) -> {
      val head = typeHeadSegsMono(te)
      if head.count == 0 {
        return None
      }
      match mapGet(state.recordDecls, head[head.count - 1]) {
        case Some(rd) -> {
          val fields: List[String] = newList()
          val fieldTes: List[Option[TypeExpr]] = newList()
          val isGenericRecord = match rd.generics { case Some(_) -> true; case None -> false }
          var mi = 0
          while mi < rd.members.count {
            match rd.members[mi] {
              case RMField(f) -> {
                fields.add(f.name)
                // A generic record's field types name its type parameters,
                // which have no meaning at the use site.
                fieldTes.add(if isGenericRecord { None } else { Some(value = f.ty) })
              }
              case RMFunc(fn) -> if fn.name == "copy" { return None }
              case _ -> ()
            }
            mi = mi + 1
          }
          Some(
            value = RecordCopySite(
              recordName = Str.joinList(".", head),
              fields = fields,
              fieldTypes = fieldTes,
              startOffset = sp.startPos.offset,
              conflicting = false
            )
          )
        }
        case None -> None
      }
    }
    case None -> None
  }
}

// Whether `recv`'s inferred type is known and is not a record, so a `.copy`
// on it is some other type's method rather than a record copy.
func receiverIsKnownNonRecordMono(state: in MonoState, env: in Map[String, TypeExpr], recv: in Expr): Bool {
  match inferExprTE(state, env, recv) {
    case Some(te) -> {
      val head = typeHeadSegsMono(te)
      head.count > 0 and not state.recordDecls.containsKey(head[head.count - 1])
    }
    case None -> false
  }
}

func typeHeadSegsMono(te: in TypeExpr): List[String] {
  match te.kind {
    case TRef(path) -> path.segments
    case TGenericApp(head, _) -> head.segments
    case _ -> newList()
  }
}

func spanContainsAnyOffset(sp: in Span, offsets: in List[Int]): Bool {
  var i = 0
  while i < offsets.count {
    if offsets[i] >= sp.startPos.offset and offsets[i] < sp.endPos.offset {
      return true
    }
    i = i + 1
  }
  false
}

func desugarCopiesInFunc(state: in MonoState, env: in Map[String, TypeExpr], fn: in FunctionDecl): FunctionDecl {
  FunctionDecl(
    docComments = fn.docComments,
    annotations = fn.annotations,
    visibility = fn.visibility,
    isAsync = fn.isAsync,
    name = fn.name,
    generics = fn.generics,
    params = desugarParamDefaults(state, fn.params),
    ret = fn.ret,
    whereClause = fn.whereClause,
    contracts = desugarContracts(state, env, fn.contracts),
    body = rewriteFuncBodyWithRet(state, env, fn.body, fn.ret),
    span = fn.span
  )
}

// Contract clauses are type-checked like expressions in the body, so their
// conversion sites (a widened operand, a literal adopted as a `Float`, D155)
// are rewritten the same way; the contract elaborator then copies the
// rewritten clause into the body.
func desugarContracts(
  state: in MonoState, env: in Map[String, TypeExpr], cs: in List[ContractClause]
): List[ContractClause] {
  val rewritten: List[ContractClause] = newList()
  for c in cs {
    match c {
      case CCRequires(e, sp) -> rewritten.add(CCRequires(expr = rewriteExpr(state, env, e), span = sp))
      case CCEnsures(e, sp) -> rewritten.add(CCEnsures(expr = rewriteExpr(state, env, e), span = sp))
      case CCWhen(e, sp) -> rewritten.add(CCWhen(expr = rewriteExpr(state, env, e), span = sp))
      case CCDecreases(e, sp) -> rewritten.add(CCDecreases(expr = rewriteExpr(state, env, e), span = sp))
      case CCRaises(_, _) -> rewritten.add(c)
    }
  }
  rewritten
}

// A parameter's default and a field's default are checked in the declaring
// package like an annotated binding's initialiser, so their widenings are
// conversion sites too (#7811).  A backend splices a default into each call
// that omits the argument, so converting it here converts every such use.
// Neither sees locals: they are rewritten against an empty environment.
func desugarParamDefaults(state: in MonoState, params: in List[Param]): List[Param] {
  val rewritten: List[Param] = newList()
  for p in params {
    match p.dflt {
      case Some(d) -> {
        val env: Map[String, TypeExpr] = newMap()
        rewritten.add(
          Param(
            mode = p.mode,
            modeExplicit = p.modeExplicit,
            name = p.name,
            ty = p.ty,
            dflt = Some(value = rewriteExpr(state, env, d)),
            annotations = p.annotations,
            span = p.span
          )
        )
      }
      case None -> rewritten.add(p)
    }
  }
  rewritten
}

func desugarOptDefault(state: in MonoState, dflt: in Option[Expr]): Option[Expr] {
  match dflt {
    case Some(d) -> {
      val env: Map[String, TypeExpr] = newMap()
      Some(value = rewriteExpr(state, env, d))
    }
    case None -> None
  }
}

func desugarFieldDefault(state: in MonoState, fd: in FieldDecl): FieldDecl {
  FieldDecl(
    docComments = fd.docComments,
    annotations = fd.annotations,
    visibility = fd.visibility,
    isMutable = fd.isMutable,
    name = fd.name,
    ty = fd.ty,
    dflt = desugarOptDefault(state, fd.dflt),
    span = fd.span,
    trailingAnnotationCount = fd.trailingAnnotationCount
  )
}

func desugarFunctionSig(state: in MonoState, sig: in FunctionSig): FunctionSig {
  FunctionSig(
    docComments = sig.docComments,
    isAsync = sig.isAsync,
    name = sig.name,
    generics = sig.generics,
    params = desugarParamDefaults(state, sig.params),
    ret = sig.ret,
    whereClause = sig.whereClause,
    contracts = sig.contracts,
    span = sig.span,
    annotations = sig.annotations
  )
}

// The type `self` has in a record's in-body method: the record applied to
// its own type parameters.
func recordSelfTEMono(decl: in RecordDecl, sp: in Span): TypeExpr {
  match decl.generics {
    case None -> TypeExpr(kind = TRef(path = singleSegPath(decl.name)), span = sp)
    case Some(gps) -> {
      val args: List[TypeArg] = newList()
      for gp in gps.params {
        match gp {
          case GPType(nm, _) -> args.add(TAType(ty = TypeExpr(kind = TRef(path = singleSegPath(nm)), span = sp)))
          case GPValue(nm, _, _) -> args.add(TAValue(expr = singleSegPathExpr(nm, sp)))
        }
      }
      TypeExpr(kind = TGenericApp(head = singleSegPath(decl.name), args = args), span = sp)
    }
  }
}

// A record's field defaults and its in-body methods (parameter defaults and
// bodies, `self` typed as the record).
func desugarCopiesInRecord(state: in MonoState, decl: in RecordDecl): RecordDecl {
  val members: List[RecordMember] = newList()
  for m in decl.members {
    match m {
      case RMField(fd) -> members.add(RMField(field = desugarFieldDefault(state, fd)))
      case RMFunc(fn) -> {
        val env = seedEnvFromParams(fn.params)
        if not env.containsKey("self") {
          env.add("self", recordSelfTEMono(decl, fn.span))
        }
        members.add(RMFunc(fn = desugarCopiesInFunc(state, env, fn)))
      }
      // Checked, and rewritten, as its synthesized `__lyric_checked_*`
      // function (`Lyric.ContractElaborator.synthesizeInvariantCheckers`);
      // rewriting it here too would consume that copy's conversion sites.
      case RMInvariant(_) -> members.add(m)
    }
  }
  RecordDecl(
    name = decl.name,
    generics = decl.generics,
    whereClause = decl.whereClause,
    members = members,
    span = decl.span,
    isForeign = decl.isForeign,
    isRef = decl.isRef
  )
}

func desugarCopiesInItemKind(state: in MonoState, kind: in ItemKind): ItemKind {
  match kind {
    case IFunc(decl) -> IFunc(decl = desugarCopiesInFunc(state, seedEnvFromParams(decl.params), decl))
    case IImpl(decl) -> {
      val members: List[ImplMember] = newList()
      var mi = 0
      while mi < decl.members.count {
        match decl.members[mi] {
          case IMplFunc(fn) -> {
            val env = seedEnvFromParams(fn.params)
            if env.containsKey("self") {
              env.remove("self")
            }
            env.add("self", decl.target)
            members.add(IMplFunc(fn = desugarCopiesInFunc(state, env, fn)))
          }
          case IMplAssoc(a) -> members.add(IMplAssoc(assoc = a))
        }
        mi = mi + 1
      }
      IImpl(
        decl = ImplDecl(
          generics = decl.generics,
          iface = decl.iface,
          target = decl.target,
          whereClause = decl.whereClause,
          members = members,
          span = decl.span
        )
      )
    }
    case IInterface(decl) -> {
      val members: List[InterfaceMember] = newList()
      var mi = 0
      while mi < decl.members.count {
        match decl.members[mi] {
          case IMFunc(fn) -> members.add(IMFunc(fn = desugarCopiesInFunc(state, seedEnvFromParams(fn.params), fn)))
          case IMSig(sig) -> members.add(IMSig(sig = desugarFunctionSig(state, sig)))
          case IMAssoc(a) -> members.add(IMAssoc(assoc = a))
        }
        mi = mi + 1
      }
      IInterface(
        decl = InterfaceDecl(
          name = decl.name,
          generics = decl.generics,
          whereClause = decl.whereClause,
          members = members,
          span = decl.span
        )
      )
    }
    case IVal(decl) -> {
      val env: Map[String, TypeExpr] = newMap()
      IVal(
        decl = ValDecl(pattern = decl.pattern, ty = decl.ty, init = rewriteExpr(state, env, decl.init), span = decl.span)
      )
    }
    case IRecord(decl) -> IRecord(decl = desugarCopiesInRecord(state, decl))
    case IExposedRec(decl) -> IExposedRec(decl = desugarCopiesInRecord(state, decl))
    case IOpaque(decl) -> {
      val members: List[OpaqueMember] = newList()
      for m in decl.members {
        match m {
          case OMField(fd) -> members.add(OMField(field = desugarFieldDefault(state, fd)))
          // See `desugarCopiesInRecord`'s `RMInvariant` arm.
          case OMInvariant(_) -> members.add(m)
        }
      }
      IOpaque(
        decl = OpaqueTypeDecl(
          name = decl.name,
          generics = decl.generics,
          whereClause = decl.whereClause,
          annotations = decl.annotations,
          members = members,
          hasBody = decl.hasBody,
          span = decl.span
        )
      )
    }
    case IProtected(decl) -> {
      val members: List[ProtectedMember] = newList()
      for m in decl.members {
        match m {
          case PMField(pf) -> match pf {
            case PFVar(nm, ty, init, docs, anns, sp) -> members.add(
              PMField(
                field = PFVar(
                  name = nm,
                  ty = ty,
                  init = desugarOptDefault(
                    state,
                    init
                  ),
                  docComments = docs,
                  annotations = anns,
                  span = sp
                )
              )
            )
            case PFLet(nm, ty, init, docs, anns, sp) -> members.add(
              PMField(
                field = PFLet(
                  name = nm,
                  ty = ty,
                  init = desugarOptDefault(
                    state,
                    init
                  ),
                  docComments = docs,
                  annotations = anns,
                  span = sp
                )
              )
            )
            case PFImmutable(fd) -> members.add(
              PMField(field = PFImmutable(field = desugarFieldDefault(state, fd)))
            )
          }
          case PMEntry(ed) -> {
            val env = protectedMemberEnvMono(decl, ed.params)
            val newBody = match rewriteFuncBodyWithRet(state, env, Some(value = ed.body), ed.ret) {
              case Some(b) -> b
              case None -> ed.body
            }
            members.add(
              PMEntry(
                entryDecl = EntryDecl(
                  docComments = ed.docComments,
                  annotations = ed.annotations,
                  visibility = ed.visibility,
                  name = ed.name,
                  params = desugarParamDefaults(state, ed.params),
                  ret = ed.ret,
                  contracts = desugarContracts(state, env, ed.contracts),
                  body = newBody,
                  span = ed.span,
                  hasBody = ed.hasBody
                )
              )
            )
          }
          case PMFunc(fn) -> members.add(PMFunc(fn = desugarCopiesInFunc(state, protectedMemberEnvMono(decl, fn.params), fn)))
          case PMInvariant(inv) -> {
            val noParams: List[Param] = newList()
            members.add(
              PMInvariant(
                inv = InvariantClause(
                  expr = rewriteExpr(state, protectedMemberEnvMono(decl, noParams), inv.expr),
                  span = inv.span,
                  message = inv.message
                )
              )
            )
          }
        }
      }
      IProtected(
        decl = ProtectedTypeDecl(
          name = decl.name,
          generics = decl.generics,
          whereClause = decl.whereClause,
          members = members,
          span = decl.span
        )
      )
    }
    case _ -> kind
  }
}

// `recv.copy(b = eb, a = ea)` for `record R { a; b; c }` becomes
//
//   {
//     val __lyric_copy_<n> = recv
//     val __lyric_copy_<n>_b = eb      // arguments in source order
//     val __lyric_copy_<n>_a = ea
//     R(a = __lyric_copy_<n>_a, b = __lyric_copy_<n>_b, c = __lyric_copy_<n>.c)
//   }
//
// so the receiver and each argument are evaluated exactly once, left to
// right, as written.
func desugarRecordCopyMono(
  state: in MonoState,
  env: in Map[String, TypeExpr],
  recv: in Expr,
  args: in List[CallArg],
  site: in RecordCopySite,
  sp: in Span,
): Expr {
  val id = state.copyTicker.count
  state.copyTicker.add(0)
  val base = "__lyric_copy_" + toString(id)
  val stmts: List[Statement] = newList()
  // Type the receiver temp when its type is known: a backend that erases
  // an unannotated local (the JVM) cannot read the unchanged fields back
  // off an `Object`.
  stmts.add(copyTypedValStmtMono(base, inferExprTE(state, env, recv), rewriteExpr(state, env, recv), sp))
  val given: Map[String, String] = newMap()
  var ai = 0
  while ai < args.count {
    match args[ai] {
      case CANamed(nm, v, _) -> {
        val tmp = base + "_" + nm
        // Typed with the field's type, so a bare `None` / `newList()`
        // argument is built at that type rather than erased.
        stmts.add(copyTypedValStmtMono(tmp, copyFieldTypeMono(site, nm), rewriteExpr(state, env, v), sp))
        given.add(nm, tmp)
      }
      case CAPositional(_) -> ()
    }
    ai = ai + 1
  }
  val ctorArgs: List[CallArg] = newList()
  var fi = 0
  while fi < site.fields.count {
    val fname = site.fields[fi]
    val value = match mapGet(given, fname) {
      case Some(tmp) -> singleSegPathExpr(tmp, sp)
      case None -> copyArrayFieldRead(
        Expr(
          kind = EMember(receiver = singleSegPathExpr(base, sp), memberName = fname),
          span = sp
        ),
        copyFieldTypeMono(site, fname),
        sp
      )
    }
    ctorArgs.add(CANamed(name = fname, value = value, span = sp))
    fi = fi + 1
  }
  val nameParts = Str.split(site.recordName, ".")
  val ctorSegs: List[String] = newList()
  var npi = 0
  while npi < nameParts.length {
    ctorSegs.add(nameParts[npi])
    npi = npi + 1
  }
  val ctorPath = ModulePath(segments = ctorSegs, span = sp)
  val ctor = Expr(kind = ECall(fn = Expr(kind = EPath(path = ctorPath), span = sp), args = ctorArgs), span = sp)
  stmts.add(Statement(kind = SExpr(expr = ctor), span = sp))
  Expr(kind = EBlock(block = Block(statements = stmts, span = sp)), span = sp)
}

// A call through a function value, `callee(args)`, becomes
//
//   {
//     val __lyric_fv_<n>: <callee's checked function type> = callee
//     __lyric_fv_<n>(args)
//   }
//
// so the call goes through a binding of known function type however the
// callee was bound: a backend that invokes function values through a uniform
// boxed delegate unboxes the result by that type (#7716).  The callee is
// evaluated before the arguments, as written.
func funcValueCallMono(
  state: in MonoState,
  env: in Map[String, TypeExpr],
  callee: in Expr,
  args: in List[CallArg],
  site: in FuncValueCallSite,
  sp: in Span,
): Expr {
  val id = state.copyTicker.count
  state.copyTicker.add(0)
  val name = "__lyric_fv_" + toString(id)
  val stmts: List[Statement] = newList()
  stmts.add(copyTypedValStmtMono(name, Some(value = site.calleeType), rewriteExpr(state, env, callee), sp))
  val call = Expr(
    kind = ECall(fn = singleSegPathExpr(name, callee.span), args = rewriteCallArgs(state, env, args)),
    span = sp
  )
  stmts.add(Statement(kind = SExpr(expr = call), span = sp))
  Expr(kind = EBlock(block = Block(statements = stmts, span = sp)), span = sp)
}

// A call whose arguments must run in source order (D171), `o.m(b = eb, a = ea)`
// for `func m(self, a, b)`, becomes
//
//   {
//     val __lyric_ao_<n>_r = o        // when `o` is not a place
//     val __lyric_ao_<n>_0 = eb       // arguments in source order
//     val __lyric_ao_<n>_1 = ea
//     __lyric_ao_<n>_r.m(b = __lyric_ao_<n>_0, a = __lyric_ao_<n>_1)
//   }
//
// The arguments keep their names and positions, so every backend pairs them
// with the parameters as before and passes them in parameter order, filling
// each omitted parameter from its default after all of them.  An argument
// the site leaves in the call is an inert one, the place an `out`/`inout`
// argument names, or one written after every argument that needs a
// temporary, which runs in its own turn anyway (`recordArgOrderSite`).  The
// index operands of a by-reference place (`a[i()]`, `r.xs[j()]`) are
// evaluated into temporaries at the place's position in source order, so
// each runs once and in order while the place itself (its root and the path
// to it) is still passed by reference (#8171); a by-value argument left in
// the call keeps its indices inline.  A receiver that is a place is left in
// the call the same way, with its index operands evaluated first.  A temporary for an
// operand whose type the checker recorded (`hoistOperandTypedMono`) takes that
// type as its annotation.  An argument's temporary is read through a
// zero-width span, which no span-keyed site names, so the read is never
// rewritten as the argument itself was; the receiver's keeps the receiver's
// span, which the backends key its class by.
//
// An element of an array passed to an `out`/`inout` parameter (`site.elemCopy`,
// #8180) has no address on every target (an array is a `List` on dotnet and
// the JVM), so it is passed the way the JVM passes any place, by copy in and
// copy out:
//
//   {
//     val __lyric_ao_<n>_x0 = i()      // its computed indices, in source order
//     ...                               // the other arguments, in source order
//     var __lyric_ao_<n>_e0: T = a[__lyric_ao_<n>_x0]
//     val __lyric_ao_<n>_v = f(__lyric_ao_<n>_e0, ...)
//     a[__lyric_ao_<n>_x0] = __lyric_ao_<n>_e0
//     __lyric_ao_<n>_v
//   }
//
// The array is never copied: the element is read from and stored into the
// place itself.  An element that is itself an array is copied into the
// temporary (`__lyric_array_copy`), so the callee writes its own row, as
// D179 requires.  A `Unit` call keeps no value, and a `Never` call stores
// nothing back.  The value of a call whose result is a generic
// instantiation is kept in a temporary annotated with it (#7823).
func argOrderCallMono(
  state: in MonoState,
  env: in Map[String, TypeExpr],
  callee: in Expr,
  args: in List[CallArg],
  site: in ArgOrderSite,
  sp: in Span,
): Expr {
  val id = state.copyTicker.count
  state.copyTicker.add(0)
  val base = "__lyric_ao_" + toString(id)
  val stmts: List[Statement] = newList()
  var fn = callee
  match callee.kind {
    case EMember(recv, mname) -> if site.bindRecv {
      val rname = base + "_r"
      stmts.add(copyTypedValStmtMono(rname, inferExprTE(state, env, recv), rewriteExpr(state, env, recv), recv.span))
      fn = Expr(kind = EMember(receiver = singleSegPathExpr(rname, recv.span), memberName = mname), span = callee.span)
    } else {
      fn = Expr(
        kind = EMember(receiver = bindPlaceIndicesMono(state, env, recv, base, stmts), memberName = mname),
        span = callee.span
      )
    }
    case _ -> ()
  }
  val callArgs: List[CallArg] = newList()
  val elemPlaces: List[Expr] = newList()
  val elemTemps: List[String] = newList()
  val elemArgIdx: List[Int] = newList()
  var i = 0
  while i < args.count {
    if i < site.bound.count and site.bound[i] {
      val ae = callArgExpr(args[i])
      val tmp = base + "_" + toString(i)
      stmts.add(argOrderValStmtMono(tmp, rewriteExpr(state, env, ae), ae.span))
      val read = singleSegPathExpr(tmp, Span(startPos = ae.span.startPos, endPos = ae.span.startPos))
      callArgs.add(
        match args[i] {
          case CANamed(nm, _, asp) -> CANamed(name = nm, value = read, span = asp)
          case CAPositional(_) -> CAPositional(expr = read)
        }
      )
    } else if i < site.byRef.count and site.byRef[i] {
      val place = bindPlaceIndicesMono(state, env, callArgExpr(args[i]), base, stmts)
      val passed = if i < site.elemCopy.count and site.elemCopy[i] {
        val tmp = base + "_e" + toString(i)
        elemPlaces.add(rewriteExpr(state, env, place))
        elemTemps.add(tmp)
        elemArgIdx.add(i)
        singleSegPathExpr(tmp, Span(startPos = place.span.startPos, endPos = place.span.startPos))
      } else {
        place
      }
      callArgs.add(
        match args[i] {
          case CANamed(nm, _, asp) -> CANamed(name = nm, value = passed, span = asp)
          case CAPositional(_) -> CAPositional(expr = passed)
        }
      )
    } else {
      callArgs.add(args[i])
    }
    i = i + 1
  }
  // Each element passed by reference is copied into a `var` the call writes,
  // after every argument has run, and stored back after the call (#8180).
  var ei = 0
  while ei < elemPlaces.count {
    val ai = elemArgIdx[ei]
    val ety: Option[TypeExpr] = if ai < site.elemTyped.count and site.elemTyped[ai] {
      Some(value = site.elemTypes[ai])
    } else {
      None
    }
    // An element that is an array is copied in (D167, D179): the read of a
    // writable place escapes into the temporary, so the callee must not
    // write the caller's row while the call runs.  The store back needs no
    // copy: the temporary is dead after it.  The element type is the checked
    // type of the argument, so a row is always seen as an array here.  An
    // element of type `T` in generic code is not copied; the callee cannot
    // write into a `T` in place, only replace it, so no row is shared.
    val copyIn = copyArrayFieldRead(elemPlaces[ei], ety, Span(startPos = sp.startPos, endPos = sp.startPos))
    stmts.add(
      Statement(
        kind = SLocal(binding = LBVar(name = elemTemps[ei], ty = ety, init = Some(value = copyIn))),
        span = Span(startPos = sp.startPos, endPos = sp.startPos)
      )
    )
    ei = ei + 1
  }
  val call = rewriteExpr(state, env, Expr(kind = ECall(fn = fn, args = callArgs), span = sp))
  if elemPlaces.count == 0 or site.resultKind == 2 {
    stmts.add(Statement(kind = SExpr(expr = call), span = sp))
    return Expr(kind = EBlock(block = Block(statements = stmts, span = sp)), span = sp)
  }
  val resultName = base + "_v"
  if site.resultKind == 1 {
    stmts.add(Statement(kind = SExpr(expr = call), span = sp))
  } else {
    val resultTy: Option[TypeExpr] = if site.resultType.count > 0 { Some(value = site.resultType[0]) } else { None }
    stmts.add(copyTypedValStmtMono(resultName, resultTy, call, sp))
  }
  ei = 0
  while ei < elemPlaces.count {
    val wsp = Span(startPos = sp.startPos, endPos = sp.startPos)
    stmts.add(
      Statement(
        kind = SAssign(target = elemPlaces[ei], op = AssEq, value = singleSegPathExpr(elemTemps[ei], wsp)),
        span = wsp
      )
    )
    ei = ei + 1
  }
  if site.resultKind == 0 {
    stmts.add(Statement(kind = SExpr(expr = singleSegPathExpr(resultName, sp)), span = sp))
  }
  Expr(kind = EBlock(block = Block(statements = stmts, span = sp)), span = sp)
}

// `e` with each index operand of the place it names (`a[i()]`, `r.xs[j()]`,
// `m[i()][j()]`) evaluated into a fresh temporary appended to `stmts`, in
// evaluation order (the outer place's operands before its own indices); the
// root and the field path are kept, so the result still denotes the same
// place (#8171).  A literal index runs nowhere and stays.  An expression that
// is not a place (`argIsPlace`'s shapes: a name or `self`, then fields and
// elements of one) is returned unchanged.  The temporary is read through a
// zero-width span, as an argument's is, and the place keeps its own span,
// which the array lowering keys an element access by.
func bindPlaceIndicesMono(
  state: in MonoState,
  env: in Map[String, TypeExpr],
  e: in Expr,
  base: in String,
  stmts: in List[Statement],
): Expr {
  if not exprIsPlaceMono(e) {
    return e
  }
  match e.kind {
    case EParen(inner) -> Expr(
      kind = EParen(inner = bindPlaceIndicesMono(state, env, inner, base, stmts)),
      span = e.span
    )
    case EMember(recv, name) -> Expr(
      kind = EMember(
        receiver = bindPlaceIndicesMono(state, env, recv, base, stmts),
        memberName = name
      ),
      span = e.span
    )
    case EIndex(recv, indices) -> {
      val recv2 = bindPlaceIndicesMono(state, env, recv, base, stmts)
      val idx2: List[Expr] = newList()
      for ix in indices {
        if exprIsLiteralMono(ix) {
          idx2.add(ix)
        } else {
          val tmp = base + "_x" + toString(stmts.count)
          stmts.add(argOrderValStmtMono(tmp, rewriteExpr(state, env, ix), ix.span))
          idx2.add(singleSegPathExpr(tmp, Span(startPos = ix.span.startPos, endPos = ix.span.startPos)))
        }
      }
      Expr(kind = EIndex(receiver = recv2, indices = idx2), span = e.span)
    }
    case _ -> e
  }
}

// Whether `e` names a place: a name or `self`, or a field or element of one
// (the type checker's `argIsPlace`).
func exprIsPlaceMono(e: in Expr): Bool {
  match e.kind {
    case EPath(_) -> true
    case ESelf -> true
    case EParen(inner) -> exprIsPlaceMono(inner)
    case EMember(recv, _) -> exprIsPlaceMono(recv)
    case EIndex(recv, _) -> exprIsPlaceMono(recv)
    case _ -> false
  }
}

// A literal, or a negated one: the same value wherever it is evaluated.
func exprIsLiteralMono(e: in Expr): Bool {
  match e.kind {
    case ELiteral(_) -> true
    case EParen(inner) -> exprIsLiteralMono(inner)
    case EPrefix(op, operand) -> match op {
      case PreNeg -> match operand.kind { case ELiteral(_) -> true; case _ -> false }
      case _ -> false
    }
    case _ -> false
  }
}

// `val <name> = init`, or `val <name>: T = x` when `init` is the
// `{ val n: T = x; n }` that `hoistOperandTypedMono` gave an operand whose
// type the checker recorded.
func argOrderValStmtMono(name: in String, init: in Expr, sp: in Span): Statement {
  match init.kind {
    case EBlock(blk) -> if blk.statements.count == 2 {
      match blk.statements[0].kind {
        case SLocal(binding) -> match binding {
          case LBVal(pat, ty, x) -> match ty {
            case Some(te) -> match pat.kind {
              case PBinding(n, None) -> {
                val readsIt = match blk.statements[1].kind {
                  case SExpr(tail) -> match tail.kind {
                    case EPath(p) -> p.segments.count == 1 and p.segments[0] == n
                    case _ -> false
                  }
                  case _ -> false
                }
                if readsIt {
                  return copyTypedValStmtMono(name, Some(value = te), x, sp)
                }
              }
              case _ -> ()
            }
            case None -> ()
          }
          case _ -> ()
        }
        case _ -> ()
      }
    }
    case _ -> ()
  }
  val noTy: Option[TypeExpr] = None
  copyTypedValStmtMono(name, noTy, init, sp)
}

// A list literal the type checker typed with no collection type expected of
// it (#7818) becomes
//
//   {
//     val __lyric_ll_<n>: <its checked slice type> = [elements]
//     __lyric_ll_<n>
//   }
//
// so a backend with reified generics builds every element at the literal's
// joined element type (`None` beside `Some(1)` is the same `Option<int>`) and
// reads the value back at that type.
func listLiteralTypedMono(state: in MonoState, env: in Map[String, TypeExpr], lit: in Expr, elems: in List[Expr]): Expr {
  val sp = lit.span
  val newEs: List[Expr] = newList()
  var i = 0
  while i < elems.count {
    newEs.add(rewriteExpr(state, env, elems[i]))
    i = i + 1
  }
  val rebuilt = Expr(kind = EList(exprs = newEs), span = sp)
  val site: Option[ListLiteralTypeSite] = if state.listLiteralTypeSites.count > 0 and checkerSitesApplyMono(state) {
    mapGet(state.listLiteralTypeSites, recordCopySiteKey(sp))
  } else {
    None
  }
  match site {
    case Some(st) -> {
      val id = state.copyTicker.count
      state.copyTicker.add(0)
      val name = "__lyric_ll_" + toString(id)
      val stmts: List[Statement] = newList()
      stmts.add(copyTypedValStmtMono(name, Some(value = st.literalType), rebuilt, sp))
      stmts.add(Statement(kind = SExpr(expr = singleSegPathExpr(name, sp)), span = sp))
      Expr(kind = EBlock(block = Block(statements = stmts, span = sp)), span = sp)
    }
    case None -> rebuilt
  }
}

// A tuple literal matched directly whose open elements the arms' bindings
// typed (`localBindingTypeSites`, keyed by the literal's span, #7863)
// becomes
//
//   {
//     val __lyric_ts_<n>: <its resolved tuple type> = (elements)
//     __lyric_ts_<n>
//   }
//
// so a backend with reified generics builds `(None, 5)` at the type the
// arms read it at, as it does a tuple local's initializer.  Any other
// scrutinee is returned as written, for the caller to rewrite.
func tupleScrutineeTypedMono(state: in MonoState, scrut: in Expr): Expr {
  if state.localBindingTypeSites.count == 0 or not checkerSitesApplyMono(state) {
    return scrut
  }
  val isTuple = match stripExprParens(scrut).kind { case ETuple(_) -> true; case _ -> false }
  if not isTuple {
    return scrut
  }
  match mapGet(state.localBindingTypeSites, recordCopySiteKey(scrut.span)) {
    case Some(te) -> {
      val sp = scrut.span
      val id = state.copyTicker.count
      state.copyTicker.add(0)
      val name = "__lyric_ts_" + toString(id)
      val stmts: List[Statement] = newList()
      stmts.add(copyTypedValStmtMono(name, Some(value = te), scrut, sp))
      stmts.add(Statement(kind = SExpr(expr = singleSegPathExpr(name, sp)), span = sp))
      Expr(kind = EBlock(block = Block(statements = stmts, span = sp)), span = sp)
    }
    case None -> scrut
  }
}

// An operand evaluated before an `await` or a `?` in the same expression
// (#7823), already rewritten to `e`, becomes
//
//   {
//     val __lyric_ho_<n>: <the type the checker gave its position> = e
//     __lyric_ho_<n>
//   }
//
// which `Lyric.HoistEngine.hzBind` binds as `val <fresh>: T = e`.  Without
// the annotation the hoisted local of a `None`, `Ok(2)` or `newList()` was
// typed from the value alone, which a backend with reified generics builds
// at an open instantiation (`Option<object>`).
func hoistOperandTypedMono(state: in MonoState, site: in HoistOperandTypeSite, e: in Expr, sp: in Span): Expr {
  val id = state.copyTicker.count
  state.copyTicker.add(0)
  val name = "__lyric_ho_" + toString(id)
  val stmts: List[Statement] = newList()
  stmts.add(copyTypedValStmtMono(name, Some(value = site.operandType), e, sp))
  stmts.add(Statement(kind = SExpr(expr = singleSegPathExpr(name, sp)), span = sp))
  Expr(kind = EBlock(block = Block(statements = stmts, span = sp)), span = sp)
}

// A field of array or buffer type that `.copy(...)` carries over unchanged is
// stored in a new record, so it is copied (D167): the record has identity when
// it has a `var` field, and the two must not share the storage.
func copyArrayFieldRead(read: in Expr, fieldTy: in Option[TypeExpr], sp: in Span): Expr {
  match fieldTy {
    case Some(te) -> match te.kind {
      case TArray(_, _) -> {
        copyIntrinsicCallMono(te, read, sp)
      }
      case TGenericApp(head, _) -> if head.segments.count == 1 and head.segments[0] == "buffer" {
        copyIntrinsicCallMono(te, read, sp)
      } else {
        read
      }
      case _ -> read
    }
    case None -> read
  }
}

func copyIntrinsicCallMono(te: in TypeExpr, read: in Expr, sp: in Span): Expr {
  val targs: List[TypeArg] = newList()
  targs.add(TAType(ty = te))
  val segs: List[String] = newList()
  segs.add(arrayCopyIntrinsic())
  val callee = Expr(
    kind = ETypeApp(
      fn = Expr(kind = EPath(path = ModulePath(segments = segs, span = sp)), span = sp),
      args = targs
    ),
    span = sp
  )
  val cargs: List[CallArg] = newList()
  cargs.add(CAPositional(expr = read))
  Expr(kind = ECall(fn = callee, args = cargs), span = sp)
}

// The type of field `name` recorded on a copy site, when it has one.
func copyFieldTypeMono(site: in RecordCopySite, name: in String): Option[TypeExpr] {
  var i = 0
  while i < site.fields.count and i < site.fieldTypes.count {
    if site.fields[i] == name {
      return site.fieldTypes[i]
    }
    i = i + 1
  }
  None
}

func copyTypedValStmtMono(name: in String, ty: in Option[TypeExpr], init: in Expr, sp: in Span): Statement {
  val pat = Pattern(kind = PBinding(name = name, inner = None), span = sp)
  Statement(kind = SLocal(binding = LBVal(pat = pat, ty = ty, init = init)), span = sp)
}

// `pat` with each name it binds to a tuple element renamed to a fresh
// `__lyric_tp_<n>`, adding
//
//   val <name>: <element type> = __lyric_tp_<n>
//
// to `binds` for each, so the source name is bound at the element type the
// type checker gave it: a backend that reads a tuple element back as an
// erased object narrows it through the annotation (#7728, #7730).  Only the
// shapes `recordTuplePatternBindings` records are entered (a name, its
// as-pattern, a tuple, parentheses), so an or-pattern's alternatives keep
// the names they share.
func renameTuplePatternBindingsMono(state: in MonoState, pat: in Pattern, binds: in List[Statement]): Pattern {
  match pat.kind {
    case PBinding(name, innerOpt) -> {
      val newInner: Option[Pattern] = match innerOpt {
        case Some(inner) -> Some(
          value = renameTuplePatternBindingsMono(state, inner, binds)
        )
        case None -> None
      }
      val tupleSite: Option[TuplePatternBindingSite] = if checkerSitesApplyMono(state) {
        mapGet(state.tuplePatternBindingSites, recordCopySiteKey(pat.span))
      } else {
        None
      }
      match tupleSite {
        case Some(site) -> {
          val id = state.copyTicker.count
          state.copyTicker.add(0)
          val fresh = "__lyric_tp_" + toString(id)
          binds.add(copyTypedValStmtMono(name, Some(value = site.bindingType), singleSegPathExpr(fresh, pat.span), pat.span))
          Pattern(kind = PBinding(name = fresh, inner = newInner), span = pat.span)
        }
        case None -> Pattern(kind = PBinding(name = name, inner = newInner), span = pat.span)
      }
    }
    case PTuple(patterns) -> {
      val ps: List[Pattern] = newList()
      var i = 0
      while i < patterns.count {
        ps.add(renameTuplePatternBindingsMono(state, patterns[i], binds))
        i = i + 1
      }
      Pattern(kind = PTuple(patterns = ps), span = pat.span)
    }
    case PParen(inner) -> Pattern(
      kind = PParen(inner = renameTuplePatternBindingsMono(state, inner, binds)),
      span = pat.span
    )
    case _ -> pat
  }
}

// `iter` as the iterable of a `for` over an extern type's host collection
// protocol (D302): `__lyric_host_iter(iter)`.  The backends lower the call
// as the host enumerator loop (`IEnumerable` on .NET, `Iterable` on the
// JVM) rather than infer the protocol from the iterable's erased runtime
// type, which is `object` for most generic externs.
func hostIterWrapMono(iter: in Expr): Expr {
  val callee = Expr(
    kind = EPath(path = ModulePath(segments = [hostIterCallName()], span = iter.span)),
    span = iter.span
  )
  Expr(kind = ECall(fn = callee, args = [CAPositional(expr = iter)]), span = iter.span)
}

// `binds` followed by the statements of `blk`.
func prependStmtsMono(binds: in List[Statement], blk: in Block): Block {
  val stmts: List[Statement] = newList()
  var i = 0
  while i < binds.count {
    stmts.add(binds[i])
    i = i + 1
  }
  var j = 0
  while j < blk.statements.count {
    stmts.add(blk.statements[j])
    j = j + 1
  }
  Block(statements = stmts, span = blk.span)
}

// `binds` followed by `e` as the block's value.
func bindsThenExprMono(binds: in List[Statement], e: in Expr): Block {
  val stmts: List[Statement] = newList()
  var i = 0
  while i < binds.count {
    stmts.add(binds[i])
    i = i + 1
  }
  stmts.add(Statement(kind = SExpr(expr = e), span = e.span))
  Block(statements = stmts, span = e.span)
}

// ─── Expected types (D-progress-947) ───────────────────────────────────────
// Key for `MonoState.expectedAt`: the origin scope plus the span's offsets,
// or "" for a synthesized (zero-width) span, which never identifies one call.
func spanKeyMono(state: in MonoState, sp: in Span): String {
  if sp.endPos.offset <= sp.startPos.offset {
    return ""
  }
  state.originScope[state.originScope.count - 1] + "@" + spanKey(sp)
}

// Whether the type checker's span-keyed sites (`copySites`, `funcRefSites`,
// `argConversionSites`, `funcValueCallSites`, `localBindingTypeSites`,
// `tuplePatternBindingSites`) may apply to the body being rewritten.  Their
// keys are offsets into this file's source; a specialised copy of another
// package's generic carries offsets into that package's source, which can
// equal a key here.  The same guard `callResultTypes` and `lambdaTypes`
// take.
func checkerSitesApplyMono(state: in MonoState): Bool {
  state.originScope[state.originScope.count - 1] == ""
}

// `lparams`, the parameters of the lambda at `sp`, with each unannotated one
// annotated with the type the type checker gave it (see
// `MonoState.lambdaParamTypeSites`, #7865).
func annotateLambdaParamsMono(state: in MonoState, lparams: in List[LambdaParam], sp: in Span): List[LambdaParam] {
  match mapGet(state.lambdaParamTypeSites, recordCopySiteKey(sp)) {
    case Some(site) -> {
      if site.paramTypes.count != lparams.count {
        return lparams
      }
      val annotated: List[LambdaParam] = newList()
      var i = 0
      while i < lparams.count {
        val lp = lparams[i]
        match lp.ty {
          case None -> if site.known[i] {
            annotated.add(
              LambdaParam(name = lp.name, ty = Some(value = site.paramTypes[i]), span = lp.span, parenthesized = lp.parenthesized)
            )
          } else {
            annotated.add(lp)
          }
          case Some(_) -> annotated.add(lp)
        }
        i = i + 1
      }
      annotated
    }
    case None -> lparams
  }
}

// A method call `recv.m(args)` on a record whose `m` is a generic function
// named after it (`func Ints.sum[N: Nat](self: in Ints[N])`, D173): the
// function's name.  The type checker rewrites such calls in the file it
// checks (#8173); a generic body from another package, or one specialised
// here, reaches this pass with the method spelling still in place.
func dottedGenericMethodMono(state: in MonoState, env: in Map[String, TypeExpr], fn: in Expr): Option[String] {
  val recv = match fn.kind { case EMember(r, _) -> r; case _ -> return None }
  val m = match fn.kind { case EMember(_, mn) -> mn; case _ -> return None }
  val head = match inferExprTE(state, env, recv) { case Some(te) -> typeHeadNameMono(te); case None -> return None }
  if head.length == 0 {
    return None
  }
  val name = head + "." + m
  if not state.genDecls.containsKey(name) {
    return None
  }
  match mapGet(state.recordDecls, head) {
    case Some(rd) -> {
      for mem in rd.members {
        match mem {
          case RMFunc(own) -> if own.name == m { return None }
          case _ -> ()
        }
      }
    }
    case None -> ()
  }
  Some(value = name)
}

func typeHeadNameMono(te: in TypeExpr): String {
  match te.kind {
    case TRef(p) -> if p.segments.count > 0 { p.segments[p.segments.count - 1] } else { "" }
    case TGenericApp(h, _) -> if h.segments.count > 0 { h.segments[h.segments.count - 1] } else { "" }
    case TParen(inner) -> typeHeadNameMono(inner)
    case _ -> ""
  }
}

// A call through the type name, `Ints.sum(v)`, of a generic function named
// after a record (#8173): the function's name.  As with
// `dottedGenericMethodMono`, a generic body from another package keeps this
// spelling, which the type checker rewrites only in the file it checks.
func typeQualifiedGenericMono(state: in MonoState, env: in Map[String, TypeExpr], fn: in Expr): Option[String] {
  val name = match fn.kind {
    case EMember(r, m) -> match r.kind {
      case EPath(p) -> if p.segments.count == 1 and not env.containsKey(p.segments[0]) {
        p.segments[0] + "." + m
      } else {
        ""
      }
      case _ -> ""
    }
    case EPath(p) -> if p.segments.count == 2 and not env.containsKey(p.segments[0]) {
      p.segments[0] + "." + p.segments[1]
    } else {
      ""
    }
    case _ -> ""
  }
  if name.length > 0 and state.genDecls.containsKey(name) {
    Some(value = name)
  } else {
    None
  }
}

// `recv.m(args)` as `name(recv, args)`, the callee keeping the member's span.
func receiverFirstCallMono(fn: in Expr, name: in String, args: in List[CallArg], s: in Span): Expr {
  val recv = match fn.kind { case EMember(r, _) -> r; case _ -> fn }
  val all: List[CallArg] = newList()
  all.add(CAPositional(expr = recv))
  for a in args {
    all.add(a)
  }
  Expr(kind = ECall(fn = singleSegPathExpr(name, fn.span), args = all), span = s)
}

// Value generic parameters the type checker recorded no length for, bound
// from the arguments' type expressions where they spell the length as a
// literal: an `array[3, Int]` argument for an `array[N, Int]` parameter, or
// an `Ints[3]` for an `Ints[N]`.  This is how a call inside a specialised
// generic body (whose lengths are literals once specialised) or inside a
// generic from another package binds its lengths.
func inferValueArgsMono(
  state: in MonoState,
  env: in Map[String, TypeExpr],
  decl: in FunctionDecl,
  valueParams: in List[String],
  args: in List[CallArg],
  acc: in Map[String, Expr],
): Unit {
  val slots = argSlotsMono(decl.params, args)
  var i = 0
  while i < slots.count {
    val ai = slots[i]
    if ai >= 0 {
      match inferExprTE(state, env, callArgExpr(args[ai])) {
        case Some(argTe) -> bindValueArgsTE(decl.params[i].ty, argTe, valueParams, acc)
        case None -> ()
      }
    }
    i = i + 1
  }
}

func bindValueArgsTE(
  paramTe: in TypeExpr, argTe: in TypeExpr, valueParams: in List[String], acc: in Map[String, Expr]
): Unit {
  match paramTe.kind {
    case TParen(inner) -> bindValueArgsTE(inner, argTe, valueParams, acc)
    case TArray(psize, pel) -> match argTe.kind {
      case TArray(asize, ael) -> {
        bindValueArgTA(psize, asize, valueParams, acc)
        bindValueArgsTE(pel, ael, valueParams, acc)
      }
      case _ -> ()
    }
    case TSlice(pel) -> match argTe.kind {
      case TSlice(ael) -> bindValueArgsTE(pel, ael, valueParams, acc)
      case _ -> ()
    }
    case TTuple(pts) -> match argTe.kind {
      case TTuple(ats) -> bindValueArgsTEList(pts, ats, valueParams, acc)
      case _ -> ()
    }
    case TGenericApp(_, pargs) -> match argTe.kind {
      case TGenericApp(_, aargs) -> if pargs.count == aargs.count {
        var i = 0
        while i < pargs.count {
          bindValueArgTA(pargs[i], aargs[i], valueParams, acc)
          i = i + 1
        }
      }
      case _ -> ()
    }
    case _ -> ()
  }
}

func bindValueArgsTEList(
  pts: in List[TypeExpr],
  ats: in List[TypeExpr],
  valueParams: in List[String],
  acc: in Map[String, Expr],
): Unit {
  if pts.count != ats.count {
    return
  }
  var i = 0
  while i < pts.count {
    bindValueArgsTE(pts[i], ats[i], valueParams, acc)
    i = i + 1
  }
}

// One type argument position: a parameter spelled as a value parameter's
// name against an integer literal binds it; two type expressions recurse.
func bindValueArgTA(p: in TypeArg, a: in TypeArg, valueParams: in List[String], acc: in Map[String, Expr]): Unit {
  val pname = match p {
    case TAType(pt) -> match pt.kind {
      case TRef(pp) -> if pp.segments.count == 1 { pp.segments[0] } else { "" }
      case _ -> ""
    }
    case TAValue(pe) -> match pe.kind {
      case EPath(pp) -> if pp.segments.count == 1 { pp.segments[0] } else { "" }
      case _ -> ""
    }
  }
  if pname.length > 0 and valueParams.contains(pname) {
    if not acc.containsKey(pname) {
      match integerLiteralArgMono(a) {
        case Some(lit) -> acc.add(pname, lit)
        case None -> ()
      }
    }
    return
  }
  match p {
    case TAType(pt) -> match a { case TAType(at) -> bindValueArgsTE(pt, at, valueParams, acc); case TAValue(_) -> () }
    case TAValue(_) -> ()
  }
}

func integerLiteralArgMono(a: in TypeArg): Option[Expr] {
  match a {
    case TAValue(e) -> match e.kind {
      case ELiteral(lit) -> match lit { case LInt(_, _, _) -> Some(value = e); case _ -> None }
      case _ -> None
    }
    case TAType(_) -> None
  }
}

// The value generic parameters the type checker bound for the call whose
// callee is at `calleeSpan` from its array arguments' lengths (D167 item 6),
// as integer literals; empty when it bound none of `valueParams`.
func checkedValueArgsMono(state: in MonoState, valueParams: in List[String], calleeSpan: in Span): Map[String, Expr] {
  val acc: Map[String, Expr] = newMap()
  if valueParams.count == 0 or not checkerSitesApplyMono(state) {
    return acc
  }
  match mapGet(state.valueGenericCallSites, recordCopySiteKey(calleeSpan)) {
    case Some(bound) -> {
      for vp in valueParams {
        match mapGet(bound, vp) {
          case Some(n) -> acc.add(
            vp,
            Expr(
              kind = ELiteral(lit = LInt(value = n.toLong(), suffix = NoIntSuffix, raw = toString(n))),
              span = calleeSpan
            )
          )
          case None -> ()
        }
      }
    }
    case None -> ()
  }
  acc
}

// Bind each of `typeParams` that `subst` leaves unbound to the type argument
// the type checker resolved for the call whose callee is at `calleeSpan`
// (see `MonoState.genericCallTypeArgSites`, #7865).  The checker typed every
// argument, including a lambda whose body this pass cannot type (one reading
// an unannotated module `val`, or ending in an `if`, a `match` or a block).
// A binding this pass inferred itself is kept.
func fillCheckedTypeArgsMono(
  state: in MonoState,
  typeParams: in List[String],
  subst: in Map[String, TypeExpr],
  calleeSpan: in Span,
): Unit {
  if state.genericCallTypeArgSites.count == 0 or not checkerSitesApplyMono(state) {
    return
  }
  match mapGet(state.genericCallTypeArgSites, recordCopySiteKey(calleeSpan)) {
    case Some(site) -> {
      if site.conflicting or site.mentionsVars or site.typeParams.count != typeParams.count {
        return
      }
      var i = 0
      while i < typeParams.count {
        if site.typeParams[i] != typeParams[i] {
          return
        }
        i = i + 1
      }
      var j = 0
      while j < typeParams.count {
        if not subst.containsKey(typeParams[j]) {
          subst.add(typeParams[j], site.typeArgs[j])
        }
        j = j + 1
      }
    }
    case None -> ()
  }
}

// Replace each of `typeParams` this pass bound by the type argument the type checker
// resolved for the call at `calleeSpan`, when the checker recorded a closed one (#9879).  This
// pass infers an argument's type from its expression and spells a record constructed through
// an import alias (`A.Msg(...)`) by its last segment, so `A.Msg` and `B.Msg` both bound `Msg`
// and one specialisation served both; the checker spells a type by its whole package path
// whenever the bare name does not denote it at the call.  A binding the checker did not
// record, or recorded as conflicting, is kept.
func adoptCheckedTypeArgsMono(
  state: in MonoState,
  typeParams: in List[String],
  subst: in Map[String, TypeExpr],
  calleeSpan: in Span,
): Unit {
  if state.genericCallTypeArgSites.count == 0 or not checkerSitesApplyMono(state) {
    return
  }
  match mapGet(state.genericCallTypeArgSites, recordCopySiteKey(calleeSpan)) {
    case Some(site) -> {
      if site.conflicting or site.mentionsVars or site.typeParams.count != typeParams.count {
        return
      }
      var i = 0
      while i < typeParams.count {
        if site.typeParams[i] != typeParams[i] {
          return
        }
        i = i + 1
      }
      var j = 0
      while j < typeParams.count {
        if subst.containsKey(typeParams[j]) {
          subst.remove(typeParams[j])
        }
        subst.add(typeParams[j], site.typeArgs[j])
        j = j + 1
      }
    }
    case None -> ()
  }
}

func singletonStrMono(v: in String): List[String] {
  val xs: List[String] = newList()
  xs.add(v)
  xs
}

// Record `te` as the expected type of every call in a tail position of `e`
// (see `MonoState.expectedAt`).  First mark wins, so an inner, more specific
// position recorded earlier is never overwritten.
func markExpectedMono(state: in MonoState, e: in Expr, te: in TypeExpr): Unit {
  match e.kind {
    case ECall(_, _) -> {
      val k = spanKeyMono(state, e.span)
      if k.length > 0 and not state.expectedAt.containsKey(k) {
        state.expectedAt.add(k, te)
        state.expectedKeys.add(k)
      }
    }
    case EParen(inner) -> markExpectedMono(state, inner, te)
    case EIf(_, thenB, elseB, _) -> {
      markExpectedEobMono(state, thenB, te)
      match elseB {
        case Some(eb) -> markExpectedEobMono(state, eb, te)
        case None -> ()
      }
    }
    case EMatch(_, arms) -> {
      var i = 0
      while i < arms.count {
        markExpectedEobMono(state, arms[i].body, te)
        i = i + 1
      }
    }
    case EBlock(b) -> markExpectedBlockTailMono(state, b, te)
    case _ -> ()
  }
}

func markExpectedEobMono(state: in MonoState, eob: in ExprOrBlock, te: in TypeExpr): Unit {
  match eob {
    case EOBExpr(e) -> markExpectedMono(state, e, te)
    case EOBBlock(b) -> markExpectedBlockTailMono(state, b, te)
  }
}

func markExpectedBlockTailMono(state: in MonoState, b: in Block, te: in TypeExpr): Unit {
  if b.statements.count > 0 {
    match b.statements[b.statements.count - 1].kind {
      case SExpr(e) -> markExpectedMono(state, e, te)
      case _ -> ()
    }
  }
}

// A `Unit` return type expects nothing useful.
func isUnitTEMono(te: in TypeExpr): Bool {
  match te.kind {
    case TUnit -> true
    case TRef(p) -> p.segments.count == 1 and p.segments[0] == "Unit"
    case _ -> false
  }
}

func currentReturnTEMono(state: in MonoState): Option[TypeExpr] {
  if state.returnTEs.count == 0 {
    return None
  }
  state.returnTEs[state.returnTEs.count - 1]
}

// Rewrite a function body with `ret` as the enclosing return type: marks
// the trailing expression, and `return` statements consult it.
func rewriteFuncBodyWithRet(
  state: in MonoState,
  env: in Map[String, TypeExpr],
  body: in Option[FunctionBody],
  ret: in Option[TypeExpr],
): Option[FunctionBody] {
  val useful: Option[TypeExpr] = match ret {
    case Some(te) -> if isUnitTEMono(te) { None } else { Some(value = te) }
    case None -> None
  }
  match useful {
    case Some(te) -> match body {
      case Some(fb) -> match fb {
        case FBExpr(e) -> markExpectedMono(state, e, te)
        case FBBlock(blk) -> markExpectedBlockTailMono(state, blk, te)
      }
      case None -> ()
    }
    case None -> ()
  }
  state.returnTEs.add(useful)
  val rewritten = rewriteFuncBody(state, env, body)
  state.returnTEs.removeAt(state.returnTEs.count - 1)
  rewritten
}

// Mark each argument of a call to `callee` with its declared parameter type.
// For a generic callee the parameter types mention its type variables, so
// they are first bound from the arguments whose types are already known
// (literals, typed locals, non-generic calls), and an argument is marked only
// when its parameter type is then fully concrete. That lets a context-typed
// generic argument such as `plistEmpty()` in `plistCons(1, plistEmpty())` be
// specialised at `Int` rather than defaulted to `Object` (#7280).  When the
// arguments leave a type variable unbound, the type the call's own position
// expects (`callSpan` in `expectedAt`) binds it through the declared return
// type, as it does for the call itself: `keyed("k", paragraph("p"))` in a
// `View[Msg]` position marks `paragraph("p")` with `View[Msg]`.
func markArgsExpectedMono(
  state: in MonoState,
  env: in Map[String, TypeExpr],
  callee: in FunctionDecl,
  args: in List[CallArg],
  callSpan: in Span,
): Unit {
  val isGeneric = match callee.generics { case Some(_) -> true; case None -> false }
  val slots = argSlotsMono(callee.params, args)
  if not isGeneric {
    var i = 0
    while i < slots.count {
      if slots[i] >= 0 {
        markExpectedMono(state, callArgExpr(args[slots[i]]), callee.params[i].ty)
      }
      i = i + 1
    }
    return
  }
  val typeParams = extractTypeParamNames(callee.generics)
  if typeParams.count == 0 {
    return
  }
  // Only an argument that is itself a generic call needs context; without
  // one there is nothing to mark (marking any other call would change how
  // the outer inference reads that argument's type).
  var anyGenericArg = false
  var g = 0
  while g < args.count {
    if isGenericCallExprMono(state, callArgExpr(args[g])) {
      anyGenericArg = true
    }
    g = g + 1
  }
  if not anyGenericArg {
    return
  }
  val subst: Map[String, TypeExpr] = newMap()
  val bareBound: Map[String, Bool] = newMap()
  var j = 0
  while j < slots.count {
    // A call to another generic is the kind of argument this pass exists to
    // type; its own inferred type may still mention that generic's type
    // variables, so it is never evidence here.
    if slots[j] >= 0 and not isGenericCallExprMono(state, callArgExpr(args[slots[j]])) {
      match argTEForParamMono(state, env, callArgExpr(args[slots[j]]), callee.params[j].ty) {
        case Some(argTE) -> if not teMentionsTypeParam(typeParams, argTE) {
          unifyArgMono(typeParams, callee.params[j].ty, callee.params[j].mode, argTE, subst, bareBound)
        }
        case None -> ()
      }
    }
    j = j + 1
  }
  if not substIsComplete(typeParams, subst) {
    match mapGet(state.expectedAt, spanKeyMono(state, callSpan)) {
      case Some(expTe) -> match callee.ret {
        case Some(retTe) -> unifyTE(typeParams, retTe, expTe, subst)
        case None -> ()
      }
      case None -> ()
    }
  }
  if subst.count == 0 {
    return
  }
  // A parameter type is concrete once every type variable in it is bound.
  // Checking the substituted type for type-variable names instead would
  // refuse `View[Msg]` when the caller's own type is named like the
  // callee's type variable.
  val unpinned = collectUnpinnedTypeParams(typeParams, subst)
  val noValues: Map[String, Expr] = newMap()
  var k = 0
  while k < slots.count {
    if slots[k] >= 0 and isGenericCallExprMono(state, callArgExpr(args[slots[k]])) {
      if not teMentionsTypeParam(unpinned, callee.params[k].ty) {
        markExpectedMono(state, callArgExpr(args[slots[k]]), substTypeExpr(subst, noValues, callee.params[k].ty))
      }
    }
    k = k + 1
  }
}

// True when `e` (through parentheses) is a call whose callee is a generic
// function this pass specialises.
func isGenericCallExprMono(state: in MonoState, e: in Expr): Bool {
  match e.kind {
    case EParen(inner) -> isGenericCallExprMono(state, inner)
    case ECall(callee, _) -> match callee.kind {
      case EPath(p) -> p.segments.count == 1 and state.genDecls.containsKey(p.segments[0])
      case ETypeApp(_, _) -> true
      case _ -> false
    }
    case _ -> false
  }
}

// The type the call argument `argE` gives a parameter of type `paramTE`
// when inferring the callee's type arguments: its own type, except that a
// bracket literal passed where a `List` is expected is built as that `List`
// (docs/01 §2.7), so `size([1, 2, 3])` binds `T` in `size[T](xs: List[T])`
// to `Int` (#8193).  The type checker accepted such a call only where the
// parameter is the stdlib `List`.
func argTEForParamMono(
  state: in MonoState, env: in Map[String, TypeExpr], argE: in Expr, paramTE: in TypeExpr
): Option[TypeExpr] {
  val own = inferExprTE(state, env, argE)
  val isLiteral = match stripExprParens(argE).kind { case EList(_) -> true; case _ -> false }
  if not isLiteral {
    return own
  }
  match own {
    case Some(te) -> match te.kind {
      case TSlice(elemTE) -> match paramTE.kind {
        case TGenericApp(head, _) -> match listElemTEMono(paramTE) {
          case Some(_) -> {
            val targs: List[TypeArg] = newList()
            targs.add(TAType(ty = elemTE))
            Some(value = TypeExpr(kind = TGenericApp(head = head, args = targs), span = te.span))
          }
          case None -> own
        }
        case _ -> own
      }
      case _ -> own
    }
    case None -> None
  }
}

// The element type of a `List[T]` TypeExpr.
func listElemTEMono(te: in TypeExpr): Option[TypeExpr] {
  match te.kind {
    case TGenericApp(head, targs) -> {
      if head.segments.count >= 1 and head.segments[head.segments.count - 1] == "List" and targs.count == 1 {
        match targs[0] {
          case TAType(t) -> Some(value = t)
          case _ -> None
        }
      } else {
        None
      }
    }
    case _ -> None
  }
}

// ─── Qualified calls to imported generics (D-progress-946) ─────────────────
// Every qualifier `file`'s imports make valid for package `pkg`: the full
// dotted path, the `as` alias, and the last path segment.
func qualifiersForPkgMono(file: in SourceFile, pkg: in String): List[String] {
  val quals: List[String] = newList()
  var i = 0
  while i < file.imports.count {
    val imp = file.imports[i]
    if Str.joinList(".", imp.path.segments) == pkg {
      addUniqueMono(quals, pkg)
      match imp.asAlias {
        case Some(a) -> addUniqueMono(quals, a)
        case None -> ()
      }
      addUniqueMono(quals, imp.path.segments[imp.path.segments.count - 1])
    }
    i = i + 1
  }
  quals
}

func addUniqueMono(xs: in List[String], x: in String): Unit {
  var i = 0
  while i < xs.count {
    if xs[i] == x {
      return
    }
    i = i + 1
  }
  xs.add(x)
}

// Builds `MonoState.qualifiedGenNames` (see its doc comment), registering a
// synthetic `<name>__in__<Pkg_Path>` alias in `genDecls`/`funcDecls` for an
// imported generic whose bare name resolves to a different declaration (a
// same-package local, or another package's same-named generic).
func buildQualifiedGenNames(
  file: in SourceFile,
  importedGenDecls: in List[FunctionDecl],
  genDecls: in Map[String, FunctionDecl],
  funcDecls: in Map[String, FunctionDecl],
  localFuncNames: in Map[String, Bool],
): Map[String, String] {
  val acc: Map[String, String] = newMap()
  var i = 0
  while i < importedGenDecls.count {
    val idecl = importedGenDecls[i]
    val isGeneric = match idecl.generics { case Some(_) -> true; case None -> false }
    val origin = originPkgOf(idecl.annotations)
    if isGeneric and origin.length > 0 and not annsInferenceOnlyMono(idecl.annotations) {
      val quals = qualifiersForPkgMono(file, origin)
      if quals.count > 0 {
        val bareIsThis = (not localFuncNames.containsKey(idecl.name)) and
          match mapGet(genDecls, idecl.name) {
            case Some(d) -> originPkgOf(d.annotations) == origin
            case None -> false
          }
        val target = if bareIsThis { idecl.name } else { idecl.name + "__in__" + Str.replace(origin, ".", "_") }
        if not bareIsThis and not genDecls.containsKey(target) {
          val renamed = FunctionDecl(
            docComments = idecl.docComments,
            annotations = idecl.annotations,
            visibility = idecl.visibility,
            isAsync = idecl.isAsync,
            name = target,
            generics = idecl.generics,
            params = idecl.params,
            ret = idecl.ret,
            whereClause = idecl.whereClause,
            contracts = idecl.contracts,
            body = idecl.body,
            span = idecl.span
          )
          genDecls.add(target, renamed)
          if not funcDecls.containsKey(target) {
            funcDecls.add(target, renamed)
          }
        }
        var q = 0
        while q < quals.count {
          val key = quals[q] + "." + idecl.name
          if not acc.containsKey(key) {
            acc.add(key, target)
          }
          q = q + 1
        }
      }
    }
    i = i + 1
  }
  acc
}

// Whether qualified call path `path` names, by its qualifier (every segment
// but the last), a package the root file imports that is not `origin`, the
// declaring package of the generic its last segment matches.  The import
// rewriter has already expanded an `as` name to the full package path, so
// the qualifier is compared as spelled.  An unknown origin is never another
// package.
func qualifierNamesOtherImportedPkgMono(state: in MonoState, path: in ModulePath, origin: in String): Bool {
  if origin.length == 0 or path.segments.count < 2 {
    return false
  }
  val quals: List[String] = newList()
  var i = 0
  while i < path.segments.count - 1 {
    quals.add(path.segments[i])
    i = i + 1
  }
  val qualifier = Str.joinList(".", quals)
  if qualifier == origin {
    return false
  }
  if state.rootImports.containsKey(qualifier) {
    return true
  }
  for k in mapKeys(state.rootImports) {
    if Str.startsWith(k, qualifier + "#") {
      return true
    }
  }
  false
}

// The bare generic name a qualified call path targets, or "" when `path` is
// not a qualified call to an imported generic.
func qualifiedGenTargetMono(state: in MonoState, path: in ModulePath): String {
  if path.segments.count < 2 {
    return ""
  }
  match mapGet(state.qualifiedGenNames, Str.joinList(".", path.segments)) {
    case Some(t) -> t
    case None -> ""
  }
}

// Emit `M0002` when a call site targeting a same-package generic function
// could not be rewritten to a specialisation.  Phase 2 erases the generic's
// declaration from the output, so leaving the call site referencing the
// generic name would hand codegen a dangling reference that lowers to a
// broken fallback call (a runtime crash on both managed targets) instead
// of a compile-time error (docs/59 §5.2 B2).  Only single-segment call
// sites are diagnosed: a qualified `Pkg.f(...)` may legitimately target a
// same-named function in another package (#3627), and a name shadowed by
// a typed local binding in `env` is a lambda/function-value call, not a
// call to the generic.
func noteUnspecialisableLocalCall(
  state: in MonoState,
  env: in Map[String, TypeExpr],
  fname: in String,
  reason: in String,
  callSpan: in Span,
): Unit {
  if not state.droppedLocalGenerics.containsKey(fname) {
    return
  }
  if env.containsKey(fname) {
    return
  }
  state.diags.add(
    errorDiagnostic(
      "M0002",
      "call to generic function '" + fname + "' could not be monomorphised: " + reason +
        "; the generic declaration is erased after monomorphisation, so this call would not resolve at code generation — make the argument types inferable (e.g. bind the arguments to explicitly-typed locals) or wrap the call in a non-generic helper with annotated parameters",
      callSpan
    )
  )
}

// Emit `M0004` when a call to an IMPORTED generic function could not have
// its type argument(s) inferred, AND those unpinned params are only reached
// through an OPAQUE argument against a parameter shape that makes the usual
// Object-defaulted fallback specialisation unsafe
// (`hasOpaqueErasureUnsafeGenericParam`, #5970): a `Result`/`Map`/user-
// `union`/`record` parameter closes over a non-covariant concrete
// instantiation at codegen, so a specialisation built against `Object` can
// never structurally accept a real argument closed over the actual,
// different instantiation the value has at runtime — this crashes
// (`InvalidCastException`/`ClassCastException`, or a "match not exhaustive"
// panic) rather than merely producing an untyped binding. Diagnosing here
// trades that runtime crash for a compile-time error, mirroring `M0002`'s
// trade for same-package generics. A name shadowed by a typed local binding
// in `env` is a lambda/function-value call, not a call to the generic — skip
// it, same as `noteUnspecialisableLocalCall`.
func noteUnsafeImportedFallback(
  state: in MonoState,
  env: in Map[String, TypeExpr],
  fname: in String,
  unpinned: in List[String],
  callSpan: in Span,
): Unit {
  if env.containsKey(fname) {
    return
  }
  state.diags.add(
    errorDiagnostic(
      "M0004",
      "call to imported generic function '" + fname + "' could not infer type argument(s) " + quotedStringList(unpinned) +
        " from the call's arguments; '" +
        fname +
        "' takes a parameter whose representation depends on the exact type argument (a record, union, or collection type — not a plain array), so defaulting the missing type argument(s) to 'Object' would emit a specialisation that crashes at runtime against the real argument's actual instantiation instead of compiling to a working call — make the argument types inferable (e.g. bind the argument to an explicitly-typed local) or supply the type argument(s) explicitly (e.g. '" +
        fname +
        "[...](...)')",
      callSpan
    )
  )
}

// A name the local environment binds is a function value, not a named generic:
// its call has no type arguments to infer, so an unpinned one keeps the erased
// `Object` default instead of being reported.  The other two exemptions of
// D335 are gone (D356): an `@externTarget` generic is judged like any other
// (the checker reports and records it), and so is a call generated by an
// expansion, which carries a source position and is checked like user code.
func callsFunctionValueMono(env: in Map[String, TypeExpr], fname: in String): Bool {
  env.containsKey(fname)
}

// An imported generic call whose type argument(s) nothing fixed reaches the
// monomorphiser only when the checker did not record it: the checker reports
// every such call as T0224 (D339, D381, D383), so this is an internal
// invariant failure, reported loudly because leaving the call generic would
// make codegen drop it silently (#5604).  M0002 is the code of the same
// condition for a local generic.
func noteUnrecordedImportedCall(
  state: in MonoState, fname: in String, unpinned: in List[String], callSpan: in Span
): Unit {
  state.diags.add(
    errorDiagnostic(
      "M0002",
      "internal: call to imported generic function '" + fname + "' left type argument(s) " + quotedStringList(unpinned) +
        " unresolved and the type checker did not report it (T0224); this is a compiler bug, please report it with the call's source",
      callSpan
    )
  )
}

// The subset of `typeParams` that `subst` failed to bind, rendered as a
// quoted comma-separated list for the M0002 message. Delegates to the same
// `collectUnpinnedTypeParams` + `quotedStringList` pair the M0004 path
// (#5970/#6940) uses, rather than re-walking `typeParams`/`subst` itself.
func unresolvedTypeParamList(typeParams: in List[String], subst: in Map[String, TypeExpr]): String {
  quotedStringList(collectUnpinnedTypeParams(typeParams, subst))
}

func renderTypeExpr(te: in TypeExpr): String {
  match te.kind {
    case TRef(path) -> pathSegsKey(path.segments)
    case TGenericApp(h, args) -> pathSegsKey(h.segments) + "[" + typeArgListKey(args) + "]"
    case TUnit -> "Unit"
    case TNever -> "Never"
    case TSelf -> "Self"
    case TArray(_, elem) -> "Array[…, " + renderTypeExpr(elem) + "]"
    case TSlice(elem) -> "slice[" + renderTypeExpr(elem) + "]"
    case TNullable(inner) -> renderTypeExpr(inner) + "?"
    case TTuple(ts) -> "(" + typeExprListKey(ts) + ")"
    case TFunction(ps, r) -> "(" + typeExprListKey(ps) + ") -> " + renderTypeExpr(r)
    case TParen(inner) -> renderTypeExpr(inner)
    case TRefined(p, _) -> pathSegsKey(p.segments)
    case TError -> "<error>"
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §12. AST rewriting — call-site replacement and subtree walk
// ─────────────────────────────────────────────────────────────────────────────
func callArgExpr(arg: in CallArg): Expr {
  match arg {
    case CAPositional(e) -> e
    case CANamed(_, e, _) -> e
  }
}

func rewriteCallArgs(state: in MonoState, env: in Map[String, TypeExpr], args: in List[CallArg]): List[CallArg] {
  val buf: List[CallArg] = newList()
  var i = 0
  while i < args.count {
    match args[i] {
      case CAPositional(e) -> buf.add(CAPositional(expr = rewriteExpr(state, env, e)))
      case CANamed(n, e, span) -> buf.add(CANamed(name = n, value = rewriteExpr(state, env, e), span = span))
    }
    i = i + 1
  }
  buf
}

// #6121: `eob` is always a NESTED scope (an `if`/`match` branch) relative
// to whatever scope `env` already reflects, so any `val` it binds must not
// survive past this call — snapshot/restore around the recursion (see the
// scope-isolation note above `snapshotEnv`).
func rewriteEOB(state: in MonoState, env: in Map[String, TypeExpr], eob: in ExprOrBlock): ExprOrBlock {
  val snap = snapshotEnv(env)
  val result = match eob {
    case EOBExpr(e) -> EOBExpr(expr = rewriteExpr(state, env, e))
    case EOBBlock(b) -> EOBBlock(block = rewriteBlock(state, env, b))
  }
  restoreEnv(env, snap)
  result
}

// True when `name` is a registered union/record constructor SYNTH (see
// `unionCtorInferenceDecls`/`recordCtorInferenceDecl`) rather than a real
// function — mirrors the type checker's `isConstructorPatternName`. A bare
// uppercase pattern like `case None ->` / `case Empty ->` parses as
// `PBinding`, but names a nullary CASE, not a fresh variable; without this
// guard `bindPatternEnvMono` would track a bogus `env["None"] = <scrutinee
// type>` entry instead of correctly binding no variable at all.
func isKnownConstructorNameMono(state: in MonoState, name: in String): Bool {
  match mapGet(state.funcDecls, name) {
    case Some(d) -> annsInferenceOnlyMono(d.annotations)
    case None -> false
  }
}

// Bind a `match` arm pattern's destructured variables into `env`, typed from
// the scrutinee's own (possibly generic) instantiation — the match-arm
// counterpart of `rewriteBinding`'s `val`/`var`/`let` tracking (#5422/#5423).
// Without this, a name bound by `case Some(mm) -> …` / `case Ok(json) -> …`
// carried NO entry in `env`, so a generic call argument sourced from it
// (`mapKeys(mm)`) could not unify its type parameters from the argument and
// either stayed un-specialised or — for an IMPORTED generic whose erased
// call must always specialise (the "default unbound params to Object"
// fallback below in the caller) — silently specialised against the WRONG,
// Object-erased instantiation (`mapKeys__Object__Object` called with a real
// `Dictionary<string,string>` argument: `InvalidCastException` at runtime,
// #5422). `scrutTe` is the scrutinee's inferred TypeExpr (`None` when
// unresolved, in which case nothing is tracked here — the pre-existing
// degradation, unchanged).
// #6666 residual: recurse into every field pattern with an unresolved
// (`None`) scrutinee type when a `PConstructor`'s owner/case candidate
// can't be trusted (ambiguous, unmatched qualifier, or incomplete generic
// substitution) — NOT a no-op.  `bindPatternEnvMono`'s own `PBinding` arm
// evicts any outer binding a nested name would otherwise shadow once it
// sees `None`, so routing every skipped field through here closes the same
// silent-wrong-type-leak class the untyped-lambda-param fix closes, at
// every nesting depth (`Circle(Point(x, y))` evicts `x`/`y` too, not just
// the outer pattern's own names).
func evictPatternArgsMono(state: in MonoState, env: in Map[String, TypeExpr], args: in List[Pattern]): Unit {
  var i = 0
  while i < args.count {
    bindPatternEnvMono(state, env, args[i], None)
    i = i + 1
  }
}

func bindPatternEnvMono(
  state: in MonoState,
  env: in Map[String, TypeExpr],
  pat: in Pattern,
  scrutTe: in Option[TypeExpr],
): Unit {
  match pat.kind {
    case PBinding(name, inner) -> {
      match scrutTe {
        case Some(te) -> {
          if not isKnownConstructorNameMono(state, name) {
            trackPatternEnv(env, pat, te)
          }
        }
        case None -> {
          // #6666 residual: an unresolvable scrutinee type (or a
          // PConstructor field whose owner/case couldn't be trusted) has no
          // positive type to record, but a name binding here can still
          // SHADOW an outer binding of the same name — evict it from `env`
          // for the duration of this pattern's scope regardless, mirroring
          // `trackPatternEnv`'s own remove-before-add discipline (just
          // without the add half, since there's nothing concrete to add).
          // Without this, the outer binding's type silently leaks into the
          // arm body wherever `name` is referenced — wrong, not merely
          // imprecise (the same class of gap the PConstructor arm below and
          // the untyped-lambda-param fix above both close).
          if not isKnownConstructorNameMono(state, name) and env.containsKey(name) {
            env.remove(name)
          }
        }
      }
      match inner {
        case Some(p) -> bindPatternEnvMono(state, env, p, scrutTe)
        case None -> ()
      }
    }
    case PParen(inner) -> bindPatternEnvMono(state, env, inner, scrutTe)
    case PTypeTest(inner, tyExpr) -> bindPatternEnvMono(state, env, inner, Some(value = tyExpr))
    case PConstructor(head, args) -> {
      match scrutTe {
        case None -> evictPatternArgsMono(state, env, args)
        case Some(te) -> {
          val caseName = head.segments[head.segments.count - 1]
          // #6669: `state.ctorCandidates` holds EVERY case in scope named
          // `caseName`, not just a first-wins representative — a qualified
          // pattern (`Shape.Circle(r)`) names its owner directly via the
          // segment before the case name; an unqualified one (`Circle(r)`)
          // falls back to the scrutinee's own inferred type. Filter the
          // candidate list down to whichever ones' declared return type
          // actually matches that owner: exactly one match is trustworthy,
          // zero or several is an unresolved/ambiguous hit — skip binding
          // rather than guess a possibly-wrong field type into `env` (the
          // same conservative degradation this file uses whenever inference
          // can't be trusted, e.g. `substIsComplete` below).
          val expectedOwner: Option[String] = if head.segments.count > 1 {
            Some(value = head.segments[head.segments.count - 2])
          } else {
            typeExprHeadNameMono(te)
          }
          val candidates: List[FunctionDecl] = match mapGet(state.ctorCandidates, caseName) {
            case Some(lst) -> lst
            case None -> newList()
          }
          var matched: Option[FunctionDecl] = None
          var matchCount = 0
          match expectedOwner {
            case None -> ()
            case Some(exp) -> {
              var ci = 0
              while ci < candidates.count {
                val cand = candidates[ci]
                val ownerName = match cand.ret { case Some(retTe) -> typeExprHeadNameMono(retTe); case None -> None }
                match ownerName {
                  case Some(actual) -> {
                    if actual == exp {
                      matched = Some(value = cand)
                      matchCount = matchCount + 1
                    }
                  }
                  case None -> ()
                }
                ci = ci + 1
              }
            }
          }
          if matchCount == 1 {
            match matched {
              // Unreachable in practice (`matchCount` only increments
              // alongside `matched`), but evict defensively rather than
              // silently trust a stale env entry if that ever changes.
              case None -> evictPatternArgsMono(state, env, args)
              case Some(ctorDecl) -> {
                val typeParamNames = extractTypeParamNames(ctorDecl.generics)
                val subst: Map[String, TypeExpr] = newMap()
                match ctorDecl.ret {
                  case Some(retTe) -> unifyTE(typeParamNames, retTe, te, subst)
                  case None -> ()
                }
                // Only bind fields when EVERY generic parameter resolved: a
                // partial/failed unification (arity mismatch or a scrutinee
                // type shape that doesn't structurally match) would
                // otherwise substitute a dangling bare type-var name (`T`)
                // into `env` instead of a real type — worse than tracking
                // nothing.
                if substIsComplete(typeParamNames, subst) {
                  val emptyValueSubst: Map[String, Expr] = newMap()
                  var fi = 0
                  while fi < args.count {
                    // A field index past the resolved ctor's own declared
                    // arity (a mismatched-arity pattern) has no real field
                    // type either — evict rather than leave it untouched.
                    if fi < ctorDecl.params.count {
                      val fieldTe = substTypeExpr(subst, emptyValueSubst, ctorDecl.params[fi].ty)
                      bindPatternEnvMono(state, env, args[fi], Some(value = fieldTe))
                    } else {
                      bindPatternEnvMono(state, env, args[fi], None)
                    }
                    fi = fi + 1
                  }
                } else {
                  evictPatternArgsMono(state, env, args)
                }
              }
            }
          } else {
            // Zero or several owner-matching candidates (an unqualified
            // pattern with no resolvable owner, a qualifier that doesn't
            // spell any candidate's owner, or a genuinely ambiguous hit) —
            // #6666 residual: this used to be a silent no-op, which left any
            // outer binding a field name shadowed fully intact and visible
            // inside the arm body.  Evict every field name instead.
            evictPatternArgsMono(state, env, args)
          }
        }
      }
    }
    case PRecord(_, fields, _) -> {
      // #6743: record-destructuring patterns (`case Shape { n } -> …`)
      // previously fell through to the catch-all `case _ -> {}` no-op
      // below, so a field binding that SHADOWS an outer generic-typed
      // local left the outer entry sitting untouched in `env` for the
      // whole arm body -- the same silent-wrong-type-leak class the
      // `PConstructor`/`PBinding` arms above already guard against.
      // `lookupFieldTE` mirrors `inferMemberTE`'s own field-projection
      // resolution (a same-package record's declared field type,
      // substituted through the scrutinee's own type arguments), so a
      // resolvable field gets tracked with its REAL type exactly like a
      // `PConstructor` case-field does; an unresolved record name or field
      // (imported record, undeclared field) degrades to `None`, which the
      // reused `PBinding` arm still evicts rather than leaving stale.
      val recordName = match scrutTe {
        case Some(te) -> match typeExprHeadNameMono(te) { case Some(n) -> n; case None -> "" }
        case None -> ""
      }
      val recordArgs: List[TypeArg] = match scrutTe { case Some(te) -> genericAppArgsMono(te); case None -> newList() }
      var fi = 0
      while fi < fields.count {
        match fields[fi] {
          case RPFNamed(fname, p, _) -> {
            val fieldTe = if recordName.length > 0 { lookupFieldTE(state, recordName, fname, recordArgs) } else { None }
            bindPatternEnvMono(state, env, p, fieldTe)
          }
          case RPFShort(nm, fspan) -> {
            val fieldTe = if recordName.length > 0 { lookupFieldTE(state, recordName, nm, recordArgs) } else { None }
            val bindPat = Pattern(kind = PBinding(name = nm, inner = None), span = fspan)
            bindPatternEnvMono(state, env, bindPat, fieldTe)
          }
        }
        fi = fi + 1
      }
    }
    case PTuple(patterns) -> {
      val elemTes: List[TypeExpr] = match scrutTe {
        case Some(te) -> match te.kind { case TTuple(es) -> es; case _ -> newList() }
        case None -> newList()
      }
      var ti = 0
      while ti < patterns.count {
        val et: Option[TypeExpr] = if ti < elemTes.count { Some(value = elemTes[ti]) } else { None }
        bindPatternEnvMono(state, env, patterns[ti], et)
        ti = ti + 1
      }
    }
    case POr(patterns) -> {
      // All alternatives bind the same names by language rule (mirrors the
      // type checker's `bindPatternTyped`); the first is representative.
      if patterns.count > 0 {
        bindPatternEnvMono(state, env, patterns[0], scrutTe)
      }
    }
    case _ -> {
    }
  }
}

// `arm` with the names its pattern binds to tuple elements bound through
// annotated locals (`renameTuplePatternBindingsMono`) at the start of its
// guard and of its body.
func tuplePatternArmMono(state: in MonoState, arm: in MatchArm): MatchArm {
  if state.tuplePatternBindingSites.count == 0 {
    return arm
  }
  val binds: List[Statement] = newList()
  val pat = renameTuplePatternBindingsMono(state, arm.pattern, binds)
  if binds.count == 0 {
    return arm
  }
  val guard: Option[Expr] = match arm.guard {
    case Some(g) -> Some(
      value = Expr(
        kind = EBlock(block = bindsThenExprMono(binds, g)),
        span = g.span
      )
    )
    case None -> None
  }
  val body = match arm.body {
    case EOBExpr(e) -> EOBBlock(block = bindsThenExprMono(binds, e))
    case EOBBlock(b) -> EOBBlock(block = prependStmtsMono(binds, b))
  }
  MatchArm(pattern = pat, guard = guard, body = body, span = arm.span)
}

func rewriteMatchArms(
  state: in MonoState,
  env: in Map[String, TypeExpr],
  arms: in List[MatchArm],
  scrutTe: in Option[TypeExpr],
): List[MatchArm] {
  val buf: List[MatchArm] = newList()
  var i = 0
  while i < arms.count {
    val arm = tuplePatternArmMono(state, arms[i])
    // #6121: each arm is its own nested scope, same as an `if`/`match`
    // branch body — `bindPatternEnvMono`'s destructured names (#5422/#5423)
    // must not leak into a SIBLING arm or survive past this whole `match`
    // once every arm has been processed. Snapshot BEFORE binding the
    // pattern (not just around the body, as `rewriteEOB` does on its own)
    // so the restore below also evicts the pattern bindings themselves —
    // `rewriteEOB`'s own inner snapshot/restore around `arm.body` is still
    // correct and left in place, it just has nothing extra left to do here.
    val snap = snapshotEnv(env)
    bindPatternEnvMono(state, env, arm.pattern, scrutTe)
    // Typed `var` + assignment (not a two-arm `None`/`Some` match): the bootstrap
    // F# emitter widens such a match to `Option<object>`, which then matches
    // neither arm of codegen's instantiation-sensitive `match guard`.
    var newGuard: Option[Expr] = None
    match arm.guard {
      case None -> {
      }
      case Some(g) -> {
        newGuard = Some(value = rewriteExpr(state, env, g))
      }
    }
    val newBody = rewriteEOB(state, env, arm.body)
    restoreEnv(env, snap)
    buf.add(
      MatchArm(
        pattern = rewritePatternSitesMono(state, env, arm.pattern),
        guard = newGuard,
        body = newBody,
        span = arm.span
      )
    )
    i = i + 1
  }
  buf
}

func rewriteInterpolSegs(
  state: in MonoState, env: in Map[String, TypeExpr], segs: in List[InterpolatedSegment]
): List[InterpolatedSegment] {
  val buf: List[InterpolatedSegment] = newList()
  var i = 0
  while i < segs.count {
    match segs[i] {
      case ISText(t, sp) -> buf.add(ISText(text = t, span = sp))
      case ISExpr(e) -> buf.add(ISExpr(expr = rewriteExpr(state, env, e)))
    }
    i = i + 1
  }
  buf
}

// #6774: a qualified type argument (`f[Pkg.Type](x)`) never parses as a
// multi-segment `EPath` at all — expression grammar's primary-identifier
// rule (`parser_exprs.l`) only ever builds a SINGLE-segment `EPath`; every
// `.name` postfix builds an `EMember(receiver, name)` chain instead
// (multi-segment `EPath`s only arise later, from `Lyric.AliasRewriter`
// flattening a qualified alias call — a pass this compilation unit's own
// AST never sees for an index-position type argument). Flatten such a
// chain back into a `ModulePath`, bottoming out at a single-segment
// `EPath`; `None` for anything else (a real member-access value
// expression, a call, …), which correctly stays a non-type-argument.
func flattenMemberChainToPath(e: in Expr): Option[ModulePath] {
  match e.kind {
    case EPath(p) -> if p.segments.count == 1 { Some(value = p) } else { None }
    case EMember(recv, name) -> {
      match flattenMemberChainToPath(recv) {
        case Some(basePath) -> {
          val segs: List[String] = newList()
          var i = 0
          while i < basePath.segments.count {
            segs.add(basePath.segments[i])
            i = i + 1
          }
          segs.add(name)
          Some(value = ModulePath(segments = segs, span = e.span))
        }
        case None -> None
      }
    }
    case _ -> None
  }
}

// Convert one index of a surface explicit type application
// (`f[String, WebRateEntry](...)`) to a `TypeArg`: a bare single-segment
// name that resolves as a type in this file's mono tables.  `None` for
// anything else so a genuine indexed-value call is never hijacked (a local
// value name, a literal, a qualified constant all stay indices).
// #6774: recognise every type-shape a bare single-segment name can name in
// this compilation unit -- records/interfaces (pre-existing), plus
// distinct/range-subtype decls and unions (previously missing, so
// `f[MyUnion](x)` / `f[Age](x)` failed this whitelist and fell through to
// an UNCHANGED call site with no diagnostic).  A MULTI-segment path
// (`f[Pkg.Type](x)`) can never be a local variable reference (dots only
// ever spell a qualified type/value path, never a bare local name), so it
// is unambiguously a type argument here -- unlike the single-segment case,
// there is no "is this actually a type, or a value being indexed" ambiguity
// to resolve against a local table; the sibling `ETypeApp` arm above
// already trusts an explicit type argument's shape with no registry check
// at all, so trusting a qualified `TRef` here is consistent with that.
// `EMember` chains (`Pkg.Type`) route through `flattenMemberChainToPath`
// above.
// The collection type an explicitly applied builtin collection constructor
// builds, `newList[Int]()` -> `List[Int]`, when `recv` names the builtin
// (not shadowed by a value or a same-file declaration) and every index is a
// type this pass can spell.  Neither backend's call lowering sees the written
// type arguments (the parser reads `newList[Int]` as an index), so
// `explicitCollectionCtorMono` hands them over as an annotation.
func builtinCollectionCtorTypeMono(
  state: in MonoState,
  env: in Map[String, TypeExpr],
  recv: in Expr,
  idxExprs: in List[Expr],
): Option[TypeExpr] {
  match recv.kind {
    case EPath(p) -> {
      if p.segments.count != 1 {
        return None
      }
      val nm = p.segments[0]
      val head = if nm == "newList" or nm == "newListWithCapacity" {
        "List"
      } else if nm == "newMap" {
        "Map"
      } else if nm == "newSet" {
        "Set"
      } else {
        return None
      }
      val arity = if head == "Map" { 2 } else { 1 }
      if idxExprs.count != arity or env.containsKey(nm) or state.moduleValTypes.containsKey(nm) or state.genDecls.containsKey(nm) {
        return None
      }
      val targs: List[TypeArg] = newList()
      var i = 0
      while i < idxExprs.count {
        match indexExprToTypeArgMono(state, idxExprs[i]) {
          case Some(ta) -> match ta { case TAType(_) -> targs.add(ta); case _ -> return None }
          case None -> return None
        }
        i = i + 1
      }
      val headPath = ModulePath(segments = [head], span = recv.span)
      Some(value = TypeExpr(kind = TGenericApp(head = headPath, args = targs), span = recv.span))
    }
    case _ -> None
  }
}

// `newList[Int]()` becomes
//
//   {
//     val __lyric_nc_<n>: List[Int] = newList()
//     __lyric_nc_<n>
//   }
//
// so the construction is built at the written element type on every backend
// (#7293).
func explicitCollectionCtorMono(
  state: in MonoState,
  callee: in Expr,
  collTe: in TypeExpr,
  args: in List[CallArg],
  sp: in Span,
): Expr {
  val id = state.copyTicker.count
  state.copyTicker.add(0)
  val name = "__lyric_nc_" + toString(id)
  val call = Expr(kind = ECall(fn = callee, args = args), span = sp)
  val stmts: List[Statement] = newList()
  stmts.add(copyTypedValStmtMono(name, Some(value = collTe), call, sp))
  stmts.add(Statement(kind = SExpr(expr = singleSegPathExpr(name, sp)), span = sp))
  Expr(kind = EBlock(block = Block(statements = stmts, span = sp)), span = sp)
}

func indexExprToTypeArgMono(state: in MonoState, e: in Expr): Option[TypeArg] {
  match e.kind {
    case EPath(p) -> {
      if p.segments.count == 1 {
        val nm = p.segments[0]
        if isPrimitiveName(nm) or state.recordDecls.containsKey(nm) or state.ifaceDecls.containsKey(nm) or state.distinctDecls.containsKey(nm) or state.unionDecls.containsKey(nm) or state.externTypeDecls.containsKey(nm) {
          Some(value = TAType(ty = TypeExpr(kind = TRef(path = p), span = e.span)))
        } else {
          None
        }
      } else {
        Some(value = TAType(ty = TypeExpr(kind = TRef(path = p), span = e.span)))
      }
    }
    case EMember(_, _) -> {
      match flattenMemberChainToPath(e) {
        case Some(p) -> Some(value = TAType(ty = TypeExpr(kind = TRef(path = p), span = e.span)))
        case None -> None
      }
    }
    // An integer literal is a value generic argument (`total[3](a)`).
    case ELiteral(lit) -> match lit { case LInt(_, _, _) -> Some(value = TAValue(expr = e)); case _ -> None }
    case _ -> None
  }
}

// True iff, when `fname` is one of an ambiguous overload set, THIS call
// site's arguments actually resolve to `baseDecl` — the specific decl
// sitting in `state.genDecls` under that bare name.  `state.genDecls` is a
// first-wins slot exactly like `state.funcDecls` (see the collector in
// `monoFileWithImportsAndTypeDecls`): an ambiguous name's GENERIC candidate
// can occupy that slot even when a DIFFERENT, non-generic (or
// different-arity) overload is what a given call site actually means —
// e.g. `Validation.all(errors: in slice[slice[ValidationError]])` (arity 1,
// non-generic) and `Std.Iter.all[T](xs: in slice[T], pred: (T) -> Bool)`
// (arity 2, generic) share the bare name `all`.  Whichever is collected
// first wins the `genDecls` slot; if it's the generic, an unrelated arity-1
// call would otherwise be attempted against it — the call-site arity
// guards below (`args.count <= baseDecl.params.count`) only reject MORE
// args than params (the #3627/#3677 same-named-generic-with-fewer-params
// collision), never FEWER, so a 1-argument call against a 2-parameter
// generic slips through, gets "specialised" with an argument list that
// doesn't match the specialisation's real signature, and produces invalid
// IL at runtime.  When `fname` is unambiguous this is a no-op (`true`);
// when ambiguous, only a call site `resolveAmbiguousOverload` confirms
// targets THIS SPECIFIC (generic) candidate is allowed to proceed through
// the specialisation path below — any other outcome (the call resolves to
// a different overload, or can't be resolved at all) leaves the call
// untouched so it binds through normal, non-generic cross-package
// resolution at codegen, mirroring the existing "uninferable call to an
// imported generic stays silent" degradation.
func genDeclResolvesForCallSite(
  state: in MonoState,
  env: in Map[String, TypeExpr],
  fname: in String,
  args: in List[CallArg],
  baseDecl: in FunctionDecl,
): Bool {
  match mapGet(state.ambiguousFuncOverloads, fname) {
    case None -> true
    case Some(_) -> {
      match resolveAmbiguousOverload(state, env, fname, args) {
        case None -> false
        case Some(resolved) -> funcSigKeyMono(resolved) == funcSigKeyMono(baseDecl)
      }
    }
  }
}

func rewriteExpr(state: in MonoState, env: in Map[String, TypeExpr], expr: in Expr): Expr {
  rewriteExprInner(state, env, expr)
}

// An unsuffixed float literal the type checker found where a `Float` is
// required, rewritten to its `f32` form holding the binary32 value (D155).
func float32Literal(e: in Expr): Expr {
  match e.kind {
    case ELiteral(lit) -> match lit {
      case LFloat(v, _, raw) -> Expr(
        kind = ELiteral(
          lit = LFloat(
            value = float32LiteralValue(raw, v),
            suffix = F32,
            raw = raw
          )
        ),
        span = e.span
      )
      case _ -> e
    }
    case EPrefix(op, operand) -> Expr(kind = EPrefix(op = op, operand = float32Literal(operand)), span = e.span)
    case EParen(inner) -> Expr(kind = EParen(inner = float32Literal(inner)), span = e.span)
    case _ -> e
  }
}

// The conversion the type checker recorded at `sp`, removed so the
// expression it was recorded for is converted once: the innermost
// specialisation's re-checked sites (#7842), then, in this file's own
// bodies, the sites of the file's own check.
func takeConversionSiteMono(state: in MonoState, sp: in Span, ownSites: in Bool): Option[ArgConversionSite] {
  if state.activeSpecSites.count > 0 {
    val top = state.activeSpecSites[state.activeSpecSites.count - 1]
    if top.count > 0 {
      val key = recordCopySiteKey(sp)
      match mapGet(top, key) {
        case Some(conv) -> {
          top.remove(key)
          return Some(value = conv)
        }
        case None -> ()
      }
    }
  }
  if ownSites and state.argConversionSites.count > 0 {
    val key = recordCopySiteKey(sp)
    match mapGet(state.argConversionSites, key) {
      case Some(conv) -> {
        state.argConversionSites.remove(key)
        return Some(value = conv)
      }
      case None -> ()
    }
  }
  None
}

// True when `e` already carries the conversion `conv` records: a
// specialisation of a generic from this file is the generic's body after
// the file's own check spelled its concrete operands, which its re-check
// records again (#7842).
func conversionSpelledMono(e: in Expr, conv: in ArgConversionSite): Bool {
  if conv.method == floatLiteralSiteMethod() {
    return not isUnsuffixedLiteralMono(e, true)
  }
  match intLiteralSiteSuffix(conv.method) {
    case Some(_) -> return not isUnsuffixedLiteralMono(e, false)
    case None -> ()
  }
  match e.kind {
    case ECall(fn, cargs) -> cargs.count == 0 and
      (match fn.kind { case EMember(_, m) -> m == conv.method; case _ -> false })
    // A literal already of the type an identity `.toUInt()`/`.toULong()`
    // names; a `u32` literal widening to `ULong` still needs its conversion.
    case ELiteral(lit) -> match lit {
      case LInt(_, sfx, _) -> match sfx {
        case U32 -> conv.method == "toUInt"
        case U64 -> conv.method == "toULong"
        case _ -> false
      }
      case _ -> false
    }
    case EParen(inner) -> conversionSpelledMono(inner, conv)
    case _ -> false
  }
}

// An unsuffixed float (`isFloat`) or integer literal, possibly negated or
// parenthesised.
func isUnsuffixedLiteralMono(e: in Expr, isFloat: in Bool): Bool {
  match e.kind {
    case ELiteral(lit) -> match lit {
      case LInt(_, sfx, _) -> not isFloat and
        (match sfx { case NoIntSuffix -> true; case _ -> false })
      case LFloat(_, sfx, _) -> isFloat and
        (match sfx { case NoFloatSuffix -> true; case _ -> false })
      case _ -> false
    }
    case EParen(inner) -> isUnsuffixedLiteralMono(inner, isFloat)
    case EPrefix(op, operand) -> match op { case PreNeg -> isUnsuffixedLiteralMono(operand, isFloat); case _ -> false }
    case _ -> false
  }
}

func copySitesMono(sites: in Map[String, ArgConversionSite]): Map[String, ArgConversionSite] {
  val acc: Map[String, ArgConversionSite] = newMap()
  for k in mapKeys(sites) {
    match mapGet(sites, k) {
      case Some(v) -> acc.add(k, v)
      case None -> ()
    }
  }
  acc
}

// `pat` with the conversions the type checker recorded inside it applied:
// an unsuffixed literal pattern against a `Byte`/`UInt`/`ULong` scrutinee
// takes its suffix, and a range pattern's bounds are rewritten as
// expressions (#7842).
func rewritePatternSitesMono(state: in MonoState, env: in Map[String, TypeExpr], pat: in Pattern): Pattern {
  val sp = pat.span
  match pat.kind {
    case PLiteral(lit) -> match takeConversionSiteMono(state, sp, checkerSitesApplyMono(state)) {
      case Some(conv) -> match intLiteralSiteSuffix(conv.method) {
        case Some(sfx) -> match lit {
          case LInt(v, oldSfx, raw) -> match oldSfx {
            case NoIntSuffix -> Pattern(
              kind = PLiteral(
                lit = LInt(
                  value = v,
                  suffix = sfx,
                  raw = raw +
                    intSuffixText(
                      sfx
                    )
                )
              ),
              span = sp
            )
            case _ -> pat
          }
          case _ -> pat
        }
        case None -> pat
      }
      case None -> pat
    }
    case PRange(lo, inclusive, hi, bareDotDot) -> Pattern(
      kind = PRange(
        lo = rewriteExpr(state, env, lo),
        inclusive = inclusive,
        hi = rewriteExpr(state, env, hi),
        bareDotDot = bareDotDot
      ),
      span = sp
    )
    case PBinding(name, inner) -> match inner {
      case Some(ip) -> Pattern(
        kind = PBinding(
          name = name,
          inner = Some(
            value = rewritePatternSitesMono(
              state,
              env,
              ip
            )
          )
        ),
        span = sp
      )
      case None -> pat
    }
    case PConstructor(head, args) -> Pattern(
      kind = PConstructor(head = head, args = rewritePatternListMono(state, env, args)),
      span = sp
    )
    case PRecord(head, fields, ignoreRest) -> {
      val nf: List[RecordPatternField] = newList()
      for f in fields {
        match f {
          case RPFNamed(n, fp, fsp) -> nf.add(
            RPFNamed(name = n, pattern = rewritePatternSitesMono(state, env, fp), span = fsp)
          )
          case RPFShort(n, fsp) -> nf.add(RPFShort(name = n, span = fsp))
        }
      }
      Pattern(kind = PRecord(head = head, fields = nf, ignoreRest = ignoreRest), span = sp)
    }
    case PTuple(ps) -> Pattern(kind = PTuple(patterns = rewritePatternListMono(state, env, ps)), span = sp)
    case PParen(inner) -> Pattern(kind = PParen(inner = rewritePatternSitesMono(state, env, inner)), span = sp)
    case PTypeTest(inner, ty) -> Pattern(
      kind = PTypeTest(inner = rewritePatternSitesMono(state, env, inner), ty = ty),
      span = sp
    )
    case POr(ps) -> Pattern(kind = POr(patterns = rewritePatternListMono(state, env, ps)), span = sp)
    case _ -> pat
  }
}

func rewritePatternListMono(state: in MonoState, env: in Map[String, TypeExpr], ps: in List[Pattern]): List[Pattern] {
  val acc: List[Pattern] = newList()
  for p in ps {
    acc.add(rewritePatternSitesMono(state, env, p))
  }
  acc
}

// An unsuffixed integer literal the type checker found where a `Byte`,
// `UInt` or `ULong` is required, given that type's suffix (#7841).
func suffixedIntLiteral(e: in Expr, sfx: in IntSuffix): Expr {
  match e.kind {
    case ELiteral(lit) -> match lit {
      case LInt(v, _, raw) -> Expr(
        kind = ELiteral(
          lit = LInt(
            value = v,
            suffix = sfx,
            raw = raw + intSuffixText(sfx)
          )
        ),
        span = e.span
      )
      case _ -> e
    }
    case EParen(inner) -> Expr(kind = EParen(inner = suffixedIntLiteral(inner, sfx)), span = e.span)
    case _ -> e
  }
}

func intSuffixText(sfx: in IntSuffix): String {
  match sfx {
    case U8 -> "u8"
    case U16 -> "u16"
    case U32 -> "u32"
    case U64 -> "u64"
    case I8 -> "i8"
    case I16 -> "i16"
    case I32 -> "i32"
    case I64 -> "i64"
    case NoIntSuffix -> ""
  }
}

// True when a generic call inside a generic record's method is instantiated
// at one of the record's own type parameters.
func substMentionsEnclosingTypeParamMono(state: in MonoState, subst: in Map[String, TypeExpr]): Bool {
  val tps: List[String] = newList()
  if state.enclosingRec.count > 0 {
    for tp in extractTypeParamNames(state.enclosingRec[state.enclosingRec.count - 1].generics) {
      tps.add(tp)
    }
  }
  if state.enclosingProtected.count > 0 {
    for tp in extractTypeParamNames(state.enclosingProtected[state.enclosingProtected.count - 1].generics) {
      tps.add(tp)
    }
  }
  if tps.count == 0 {
    return false
  }
  val keys = mapKeys(subst)
  var i = 0
  while i < keys.count {
    match mapGet(subst, keys[i]) {
      case Some(te) -> if teMentionsTypeParam(tps, te) { return true }
      case None -> ()
    }
    i = i + 1
  }
  false
}

// A record method always has `self` (the parser injects it); a protected
// type's member calls a sibling function by name.
func memberSpecAvailableMono(state: in MonoState, env: in Map[String, TypeExpr]): Bool {
  if state.enclosingProtected.count > 0 {
    return true
  }
  state.enclosingRec.count > 0 and env.containsKey("self")
}

// A generic call whose type arguments name the enclosing generic record's
// type parameters.  The specialisation cannot be a top-level function: the
// record's `T` is only in scope in the record, where backends already reify
// it.  It becomes a method of the record, taking the receiver, and the call
// becomes `self.<method>(args)`.
func memberSpecCallMono(
  state: in MonoState,
  baseDecl: in FunctionDecl,
  specName: in String,
  subst: in Map[String, TypeExpr],
  valueSubst: in Map[String, Expr],
  calleeSpan: in Span,
  newArgs: in List[CallArg],
  callSpan: in Span,
): Expr {
  val inProtected = state.enclosingProtected.count > 0
  val ownerName = if inProtected {
    state.enclosingProtected[state.enclosingProtected.count - 1].name
  } else {
    state.enclosingRec[state.enclosingRec.count - 1].name
  }
  val name = "__spec_" + ownerName + "_" + specName
  if not state.seenSpecs.containsKey(name) {
    state.seenSpecs.add(name, true)
    // specializeFunc reads no enclosing-type state; it only substitutes types.
    val sd = specializeFunc(baseDecl, name, subst, valueSubst)
    val params: List[Param] = newList()
    if not inProtected {
      params.add(
        Param(
          mode = PMIn,
          modeExplicit = true,
          name = "self",
          ty = recordSelfTEMono(state.enclosingRec[state.enclosingRec.count - 1], sd.span),
          dflt = None,
          annotations = newList(),
          span = sd.span
        )
      )
    }
    for p in sd.params {
      params.add(p)
    }
    val env = if inProtected {
      protectedMemberEnvMono(state.enclosingProtected[state.enclosingProtected.count - 1], params)
    } else {
      seedEnvFromParams(params)
    }
    state.originScope.add(originPkgOf(sd.annotations))
    val body = rewriteFuncBodyWithRet(state, env, substValueInBody(valueSubst, sd.body), sd.ret)
    state.originScope.removeAt(state.originScope.count - 1)
    val member = FunctionDecl(
      docComments = sd.docComments,
      annotations = sd.annotations,
      visibility = None,
      isAsync = sd.isAsync,
      name = name,
      generics = None,
      params = params,
      ret = sd.ret,
      whereClause = None,
      contracts = sd.contracts,
      body = body,
      span = sd.span
    )
    if inProtected {
      state.protectedMemberSpecs.add(member)
    } else {
      state.memberSpecs.add(member)
    }
  }
  if inProtected {
    return Expr(kind = ECall(fn = singleSegPathExpr(name, calleeSpan), args = newArgs), span = callSpan)
  }
  val selfSpan = Span(startPos = calleeSpan.startPos, endPos = calleeSpan.startPos)
  val callee = Expr(
    kind = EMember(receiver = Expr(kind = ESelf, span = selfSpan), memberName = name),
    span = calleeSpan
  )
  Expr(kind = ECall(fn = callee, args = newArgs), span = callSpan)
}

func rewriteExprInner(state: in MonoState, env: in Map[String, TypeExpr], expr: in Expr): Expr {
  val s = expr.span
  val ownSites = checkerSitesApplyMono(state)
  if ownSites and state.funcRefSites.count > 0 {
    match mapGet(state.funcRefSites, recordCopySiteKey(s)) {
      case Some(site) -> return funcRefLambdaMono(site, s)
      case None -> ()
    }
  }
  match takeConversionSiteMono(state, s, ownSites) {
    case Some(conv) -> if not conversionSpelledMono(expr, conv) {
      if conv.method == floatLiteralSiteMethod() {
        return float32Literal(expr)
      }
      match intLiteralSiteSuffix(conv.method) {
        case Some(sfx) -> return suffixedIntLiteral(expr, sfx)
        case None -> ()
      }
      val inner = rewriteExpr(state, env, expr)
      val noArgs: List[CallArg] = newList()
      return Expr(
        kind = ECall(fn = Expr(kind = EMember(receiver = inner, memberName = conv.method), span = s), args = noArgs),
        span = s
      )
    }
    case None -> ()
  }
  if ownSites and state.hoistOperandTypeSites.count > 0 {
    val hoistKey = recordCopySiteKey(s)
    match mapGet(state.hoistOperandTypeSites, hoistKey) {
      // A site applies only to an expression of the kind it was recorded
      // for: synthesized code can give the expressions inside one the same
      // span (see `HoistOperandTypeSite.operandKind`).
      case Some(site) -> if site.operandKind == exprKindTag(expr) {
        state.hoistOperandTypeSites.remove(hoistKey)
        return hoistOperandTypedMono(state, site, rewriteExpr(state, env, expr), s)
      }
      case None -> ()
    }
  }
  if ownSites and state.funcValueCallSites.count > 0 {
    match mapGet(state.funcValueCallSites, recordCopySiteKey(s)) {
      case Some(site) -> match expr.kind {
        case ECall(callee, callArgs) -> return funcValueCallMono(state, env, callee, callArgs, site, s)
        case _ -> ()
      }
      case None -> ()
    }
  }
  if ownSites and state.argOrderSites.count > 0 {
    val orderKey = recordCopySiteKey(s)
    match mapGet(state.argOrderSites, orderKey) {
      case Some(site) -> match expr.kind {
        case ECall(callee, callArgs) -> {
          state.argOrderSites.remove(orderKey)
          return argOrderCallMono(state, env, callee, callArgs, site, s)
        }
        case _ -> ()
      }
      case None -> ()
    }
  }
  match expr.kind {

    // ── Generic call sites ────────────────────────────────────────────────
    //
    // Two callable shapes are recognised:
    //
    //   * `EPath([fname])` — bare name; infer type args by unifying the
    //     declared param types against argument types pulled from
    //     `inferExprTE`.  Falls through unchanged when inference is
    //     incomplete (the un-specialised call survives to the emitter,
    //     which handles imported generics via real CLR generics).
    //
    //   * `ETypeApp(EPath([fname]), [T1, …])` — explicit type
    //     application `fname[T1, …](args)`.  Use the supplied targs
    //     directly; no inference needed.  This unblocks any call site
    //     where the user already wrote the type arguments inline (#349
    //     called out that `ETypeApp` was pass-through before).
    case ECall(fn, args) -> {
      match namedTypeDefaultCallMono(state, env, fn, args, s) {
        case Some(zero) -> return rewriteExpr(state, env, zero)
        case None -> ()
      }
      match dottedGenericMethodMono(state, env, fn) {
        case Some(direct) -> return rewriteExpr(state, env, receiverFirstCallMono(fn, direct, args, s))
        case None -> ()
      }
      match typeQualifiedGenericMono(state, env, fn) {
        case Some(direct) -> return rewriteExpr(state, env, Expr(kind = ECall(fn = singleSegPathExpr(direct, fn.span), args = args), span = s))
        case None -> ()
      }
      match fn.kind {
        case EMember(copyRecv, copyName) -> if copyName == "copy" {
          val ownCopySite: Option[RecordCopySite] = if ownSites { mapGet(state.copySites, recordCopySiteKey(s)) } else { None }
          match ownCopySite {
            case Some(site) -> if site.conflicting {
              state.diags.add(
                errorDiagnostic(
                  "M0005",
                  "cannot lower this record `.copy(...)`: another `.copy` call validated for a different record shares its source position (synthesized code); write the constructor call explicitly",
                  s
                )
              )
            } else {
              return desugarRecordCopyMono(state, env, copyRecv, args, site, s)
            }
            case None -> {
              // A generic body from another package reaches this file
              // unchecked (its package's type checker validated the call),
              // so its `.copy` has no site here: lower it from the
              // receiver's type in the specialised body instead.
              val bodyOrigin = state.originScope[state.originScope.count - 1]
              if bodyOrigin.length > 0 {
                match foreignCopySiteMono(state, env, copyRecv, s) {
                  case Some(site) -> return desugarRecordCopyMono(state, env, copyRecv, args, site, s)
                  case None -> if not state.funcDecls.containsKey("copy") and not receiverIsKnownNonRecordMono(state, env, copyRecv) {
                    state.diags.add(
                      errorDiagnostic(
                        "M0006",
                        "cannot lower record `.copy(...)` in a generic from package '" + bodyOrigin +
                          "': the receiver's record type is not known after specialisation; give the receiver an explicit record type in that generic",
                        s
                      )
                    )
                  }
                }
              }
            }
          }
        }
        case _ -> ()
      }
      // Arguments to a parameter of known type expect that type (D-progress-947):
      // mark them before `rewriteCallArgs` rewrites them.
      match fn.kind {
        case EPath(cpath) -> if cpath.segments.count == 1 and not env.containsKey(cpath.segments[0]) {
          match mapGet(state.funcDecls, cpath.segments[0]) {
            case Some(calleeDecl) -> if not state.ambiguousFuncOverloads.containsKey(cpath.segments[0]) {
              markArgsExpectedMono(state, env, calleeDecl, args, s)
            }
            case None -> ()
          }
        }
        case EMember(mrecv, mname) -> if mname == "add" and args.count == 1 {
          match inferExprTE(state, env, mrecv) {
            case Some(rte) -> match listElemTEMono(rte) {
              case Some(elemTe) -> markExpectedMono(state, callArgExpr(args[0]), elemTe)
              case None -> ()
            }
            case None -> ()
          }
        }
        case _ -> ()
      }
      val newArgs = rewriteCallArgs(state, env, args)
      match fn.kind {
        case ETypeApp(innerFn, targs) -> {
          match innerFn.kind {
            case EPath(path) -> {
              if path.segments.count == 1 {
                val fname = path.segments[0]
                match genDeclForCallSiteMono(state, env, fname, args) {
                  case Some(baseDecl) -> {
                    val allParams = extractAllParamInfo(baseDecl.generics)
                    if allParams.count > 0 and targs.count == allParams.count {
                      // An ambiguous `fname` resolving to a DIFFERENT overload
                      // than the one sitting in `genDecls` is not a targs-count
                      // mismatch — silently leave the call untouched (no
                      // diagnostic) rather than firing the misleading "expected
                      // N explicit type argument(s)" message below.
                      if genDeclResolvesForCallSite(state, env, fname, args, baseDecl) {
                        val subst: Map[String, TypeExpr] = newMap()
                        val valueSubst: Map[String, Expr] = newMap()
                        var i = 0
                        while i < allParams.count {
                          val p = allParams[i]
                          match targs[i] {
                            case TAType(te) -> {
                              if not p.isValue {
                                subst.add(p.name, te)
                              }
                            }
                            case TAValue(e) -> {
                              if p.isValue {
                                valueSubst.add(p.name, e)
                              }
                            }
                          }
                          i = i + 1
                        }
                        if allParamsBound(allParams, subst, valueSubst) {
                          val name = specFuncName(specBaseNameMono(state, fname, baseDecl), allParams, subst, valueSubst)
                          validateWhereBounds(baseDecl, subst, fn.span, state.diags)
                          if substMentionsEnclosingTypeParamMono(state, subst) and memberSpecAvailableMono(state, env) {
                            return memberSpecCallMono(state, baseDecl, name, subst, valueSubst, fn.span, newArgs, s)
                          }
                          if not state.seenSpecs.containsKey(name) {
                            state.seenSpecs.add(name, true)
                            val specDecl = specializeFunc(baseDecl, name, subst, valueSubst)
                            state.allSpecs.add(
                              SpecRequest(
                                specName = name,
                                baseDecl = specDecl,
                                subst = subst,
                                valueSubst = valueSubst,
                                callSpan = fn.span,
                                opBound = operatorBoundToStructured(baseDecl, subst),
                                opOverflow = operatorBoundToOverflowScalar(baseDecl, subst)
                              )
                            )
                            // A specialised copy's concrete signature joins the inference
                            // surface, so `val v = f(...)` types `v` once `f` is rewritten.
                            if not state.funcDecls.containsKey(name) {
                              state.funcDecls.add(name, specDecl)
                            }
                          }
                          val newFn = renamedCalleeExpr(name, fn)
                          return Expr(kind = ECall(fn = newFn, args = newArgs), span = s)
                        }
                        noteUnspecialisableLocalCall(
                          state,
                          env,
                          fname,
                          "the explicit type arguments do not bind every generic parameter",
                          fn.span
                        )
                      }
                    } else {
                      noteUnspecialisableLocalCall(
                        state,
                        env,
                        fname,
                        "expected " + toString(allParams.count) + " explicit type argument(s), got " + toString(targs.count),
                        fn.span
                      )
                    }
                    Expr(kind = ECall(fn = fn, args = newArgs), span = s)
                  }
                  case None -> Expr(kind = ECall(fn = fn, args = newArgs), span = s)
                }
              } else {
                Expr(kind = ECall(fn = fn, args = newArgs), span = s)
              }
            }
            case _ -> Expr(kind = ECall(fn = rewriteExpr(state, env, fn), args = newArgs), span = s)
          }
        }
        case EPath(path) -> {
          if path.segments.count == 1 {
            val fname = path.segments[0]
            match genDeclForCallSiteMono(state, env, fname, args) {
              case Some(baseDecl) -> {
                val typeParams = extractTypeParamNames(baseDecl.generics)
                val valueParams = extractValueParamNames(baseDecl.generics)
                // A genuine call to this generic can never supply more arguments
                // than it has parameters; reject that case so an unrelated
                // same-named function isn't hijacked into a broken specialisation
                // (the unqualified sibling of the #3627 collision).  When `fname`
                // is ambiguous, `genDeclResolvesForCallSite` additionally confirms
                // THIS call site's arguments actually target the generic sitting
                // in `genDecls` (not, say, an unrelated non-generic overload that
                // merely has fewer params — #3677's guard above only rejects
                // MORE args than params, never fewer; see that helper's doc
                // comment for the `Validation.all`/`Std.Iter.all` shape this
                // closes).  A call that fails this check falls all the way
                // through to the final `Expr(...)` below, untouched — same as
                // the `case None` arm — so it binds through normal, non-generic
                // cross-package resolution at codegen instead of being rewritten
                // with an argument list that doesn't match the specialisation's
                // real signature (invalid IL at runtime).
                // Value generic parameters are bound here only by the array
                // lengths the type checker read off this call's arguments
                // (D167 item 6); otherwise they need an explicit `f[N]`.
                val checkedValues = checkedValueArgsMono(state, valueParams, fn.span)
                if checkedValues.count < valueParams.count {
                  inferValueArgsMono(state, env, baseDecl, valueParams, args, checkedValues)
                }
                val valuesBound = valueParams.count == 0 or checkedValues.count == valueParams.count
                if (typeParams.count > 0 or valueParams.count > 0 or isCarriedPlainMono(baseDecl)) and valuesBound and args.count <= baseDecl.params.count {
                  if genDeclResolvesForCallSite(state, env, fname, args, baseDecl) {
                    // Type parameters are inferred below; value parameters
                    // come from `checkedValues`.
                    val subst: Map[String, TypeExpr] = newMap()
                    val bareBound: Map[String, Bool] = newMap()
                    // Tracks, per processed argument index, whether that
                    // argument gave inference NO evidence at all — see the
                    // matching comment in `inferReturnFromName` (#5970).
                    val argOpaque: List[Bool] = newList()
                    val slots = argSlotsMono(baseDecl.params, args)
                    var i = 0
                    while i < slots.count {
                      var evidenced = false
                      val ai = slots[i]
                      if ai >= 0 {
                        match lambdaShapeOfArg(callArgExpr(args[ai])) {
                          case Some(lamE) -> {
                            match lamE.kind {
                              case ELambda(lps, lbody) -> {
                                unifyLambdaArgTE(state, env, typeParams, baseDecl.params[i].ty, lps, lbody, subst)
                                evidenced = true
                              }
                              case _ -> ()
                            }
                          }
                          case None -> {
                            // Direct union-case construction: bind only
                            // field-pinned slots (see partialUnifyCtorArg).
                            var handled = false
                            match ctorSynthOfArg(state, callArgExpr(args[ai])) {
                              case Some(ctorD) -> {
                                val ctorCallArgs = match stripExprParens(callArgExpr(args[ai])).kind {
                                  case ECall(_, cas) -> cas
                                  case _ -> newList()
                                }
                                handled = partialUnifyCtorArg(state, env, typeParams, baseDecl.params[i].ty, ctorD, ctorCallArgs, subst)
                              }
                              case None -> ()
                            }
                            if handled {
                              evidenced = true
                            } else {
                              // A generic call argument is read after its own
                              // rewrite: `markArgsExpectedMono` may have given it
                              // a type the unspecialised call cannot show
                              // (`paragraph("p")` is `View[Object]` before,
                              // `paragraph__Msg("p")` a `View[Msg]` after).
                              val evidenceArg = if isGenericCallExprMono(state, callArgExpr(args[ai])) {
                                callArgExpr(newArgs[ai])
                              } else {
                                callArgExpr(args[ai])
                              }
                              match argTEForParamMono(state, env, evidenceArg, baseDecl.params[i].ty) {
                                case Some(argTE) -> {
                                  unifyArgMono(typeParams, baseDecl.params[i].ty, baseDecl.params[i].mode, argTE, subst, bareBound)
                                  evidenced = true
                                }
                                case None -> ()
                              }
                            }
                            if not evidenced and bareInferenceOnlyCtorRef(state, callArgExpr(args[ai])) {
                              evidenced = true
                            }
                          }
                        }
                      }
                      argOpaque.add(not evidenced)
                      i = i + 1
                    }
                    // An IMPORTED generic whose declaration is erased from every
                    // assembly (generic pub funcs are never emitted — the bundle
                    // drops them and `registerStdlibFunc` skips them) has exactly
                    // one executable form: a local specialisation.  When the
                    // arguments pin only some (or none) of the type parameters,
                    // default the unbound ones to `Object` — the erased
                    // uniform-ABI meaning the un-specialised call always had —
                    // instead of leaving the call generic, which codegen then
                    // silently DROPPED (arguments lowered, no call emitted:
                    // `isNone(None)` returned its own argument, #5604).  Local
                    // generics keep the loud M0002 below: their declaration is
                    // still in the file, so the erased-default is never the
                    // user's intent there.
                    //
                    // BUT this Object-default is only sound when the unpinned
                    // params are reached through an OPAQUE argument (no
                    // lambda/ctor-synth/inferred-TE evidence at all) against a
                    // parameter shape that can't tolerate an `Object`-erased
                    // argument (#5970): a `slice`/`Array` parameter is safe (real
                    // CLR/JVM array, reference-type covariance), but a `Result`/
                    // `Map`/user-`union`/`record` parameter closes over a
                    // non-covariant concrete instantiation at codegen — an
                    // `Object`-defaulted specialisation's `isinst`/`castclass`/
                    // pattern-match sites can never structurally accept a REAL
                    // argument closed over a genuinely different instantiation
                    // (observed as `InvalidCastException`/`ClassCastException` or
                    // a "match not exhaustive" panic at runtime). A
                    // freshly-constructed argument (a union-case ctor call, a
                    // lambda literal) stays exempt — its unpinned slots are
                    // self-consistent with whatever gets defaulted, since the
                    // value genuinely IS that instantiation. When
                    // `hasOpaqueErasureUnsafeGenericParam` flags an opaque
                    // argument against an unsafe shape, refuse the default and
                    // raise `M0004` instead of emitting a specialisation that
                    // compiles clean and crashes later.
                    // Context (D-progress-947): a type parameter the arguments leave
                    // unbound — typically one that appears only in the return
                    // type — is inferred by unifying the declared return type
                    // with the type this call's position expects.
                    if not substIsComplete(typeParams, subst) {
                      match mapGet(state.expectedAt, spanKeyMono(state, s)) {
                        case Some(expTe) -> match baseDecl.ret {
                          case Some(retTe) -> unifyTE(typeParams, retTe, expTe, subst)
                          case None -> ()
                        }
                        case None -> ()
                      }
                    }
                    // The type checker's resolved type arguments name the types
                    // this pass inferred (#9879), and fill what the arguments and
                    // the context leave unbound (#7865).
                    if typeParams.count > 0 {
                      adoptCheckedTypeArgsMono(state, typeParams, subst, fn.span)
                    }
                    if not substIsComplete(typeParams, subst) {
                      fillCheckedTypeArgsMono(state, typeParams, subst, fn.span)
                    }
                    var unsafeImportedFallback = false
                    var reportedUnpinned = false
                    if not substIsComplete(typeParams, subst) {
                      if not state.droppedLocalGenerics.containsKey(fname) and not annsHaveAxiomMono(baseDecl.annotations) {
                        val unpinnedNow = collectUnpinnedTypeParams(typeParams, subst)
                        if hasOpaqueErasureUnsafeGenericParam(baseDecl, unpinnedNow, argOpaque) {
                          unsafeImportedFallback = true
                        } else if callsFunctionValueMono(env, fname) {
                          var du = 0
                          while du < typeParams.count {
                            if not subst.containsKey(typeParams[du]) {
                              subst.add(typeParams[du], TypeExpr(kind = TRef(path = singleSegPath("Object")), span = fn.span))
                            }
                            du = du + 1
                          }
                        } else {
                          reportedUnpinned = true
                          noteUnrecordedImportedCall(state, fname, unpinnedNow, fn.span)
                        }
                      }
                    }
                    if substIsComplete(typeParams, subst) {
                      val allParams = extractAllParamInfo(baseDecl.generics)
                      val name = specFuncName(specBaseNameMono(state, fname, baseDecl), allParams, subst, checkedValues)
                      validateWhereBounds(baseDecl, subst, fn.span, state.diags)
                      if substMentionsEnclosingTypeParamMono(state, subst) and memberSpecAvailableMono(state, env) {
                        return memberSpecCallMono(state, baseDecl, name, subst, checkedValues, fn.span, newArgs, s)
                      }
                      if not state.seenSpecs.containsKey(name) {
                        state.seenSpecs.add(name, true)
                        val specDecl = specializeFunc(baseDecl, name, subst, checkedValues)
                        state.allSpecs.add(
                          SpecRequest(
                            specName = name,
                            baseDecl = specDecl,
                            subst = subst,
                            valueSubst = checkedValues,
                            callSpan = fn.span,
                            opBound = operatorBoundToStructured(baseDecl, subst),
                            opOverflow = operatorBoundToOverflowScalar(baseDecl, subst)
                          )
                        )
                        // A specialised copy's concrete signature joins the inference
                        // surface, so `val v = f(...)` types `v` once `f` is rewritten.
                        if not state.funcDecls.containsKey(name) {
                          state.funcDecls.add(name, specDecl)
                        }
                      }
                      val newFn = renamedCalleeExpr(name, fn)
                      return Expr(kind = ECall(fn = newFn, args = newArgs), span = s)
                    }
                    if unsafeImportedFallback {
                      noteUnsafeImportedFallback(state, env, fname, collectUnpinnedTypeParams(typeParams, subst), fn.span)
                    } else if not reportedUnpinned {
                      noteUnspecialisableLocalCall(
                        state,
                        env,
                        fname,
                        "could not infer type argument(s) " + unresolvedTypeParamList(typeParams, subst) + " from the call's arguments",
                        fn.span
                      )
                    }
                  }
                } else {
                  // The arity guard above deliberately skips calls with MORE
                  // args than the generic has params (they target an unrelated
                  // same-named function, #3677) — those stay silent.  A call
                  // with compatible arity to a value-generic function has no
                  // surface syntax for the explicit type application it needs,
                  // so it can never specialise: diagnose instead of leaving
                  // the dangling reference.
                  if valueParams.count > 0 and args.count <= baseDecl.params.count {
                    noteUnspecialisableLocalCall(
                      state,
                      env,
                      fname,
                      "value-generic parameters require an explicit type application, which this call site does not carry",
                      fn.span
                    )
                  }
                }
                Expr(kind = ECall(fn = fn, args = newArgs), span = s)
              }
              case None -> Expr(kind = ECall(fn = fn, args = newArgs), span = s)
            }
          } else {
            // A qualified call whose qualifier the file's imports resolve to
            // the generic's declaring package takes the full bare-name path
            // above (lambda / constructor evidence, the imported-generic
            // fallback, M0002/M0004), under the name `qualifiedGenNames`
            // registered for it (D-progress-946).
            val qTarget = qualifiedGenTargetMono(state, path)
            if qTarget.length > 0 {
              return rewriteExpr(state, env, Expr(kind = ECall(fn = renamedCalleeExpr(qTarget, fn), args = args), span = s))
            }
            // Otherwise (a generic with no recorded origin): try the last
            // segment as a generic so `Validation.toResult(42,[])` specialises
            // when `toResult[T]` is in genDecls (imported from the
            // `Validation` in-bundle package) (#2932).
            val qfname = path.segments[path.segments.count - 1]
            match mapGet(state.genDecls, qfname) {
              case Some(qBaseDecl) -> {
                // The qualifier names a package the file imports, and the
                // generic is declared in another one: the call is to that
                // package's own (non-generic) `qfname`, never to this
                // generic.  `Ui.Plugins.Build.button(l, m)` must not become
                // a specialisation of `Ui.Widgets.button[Msg]`.
                if qualifierNamesOtherImportedPkgMono(state, path, originPkgOf(qBaseDecl.annotations)) {
                  return Expr(kind = ECall(fn = fn, args = newArgs), span = s)
                }
                val qTypeParams = extractTypeParamNames(qBaseDecl.generics)
                val qValueParams = extractValueParamNames(qBaseDecl.generics)
                // Guard against a bare-name collision: `genDecls` is keyed by
                // last segment only, so `Pkg.fn(a, b, c)` could otherwise match
                // an unrelated generic `fn[T](x)` in a *different* package (e.g.
                // `Testing.assertEq(a, b, msg)` vs `Std.Core.Proof.assertEq[T](x)`,
                // #3627).  A genuine call to this generic can never supply more
                // arguments than it has parameters, so reject that case and leave
                // the call for normal (non-generic) resolution.  `genDeclResolvesForCallSite`
                // closes the same-arity ambiguous-name hole (see its doc comment)
                // for a qualified call too.
                if qTypeParams.count > 0 and qValueParams.count == 0 and args.count <= qBaseDecl.params.count and genDeclResolvesForCallSite(state, env, qfname, args, qBaseDecl) {
                  val qSubst: Map[String, TypeExpr] = newMap()
                  val qBareBound: Map[String, Bool] = newMap()
                  val qSlots = argSlotsMono(qBaseDecl.params, args)
                  var qi = 0
                  while qi < qSlots.count {
                    if qSlots[qi] >= 0 {
                      match argTEForParamMono(state, env, callArgExpr(args[qSlots[qi]]), qBaseDecl.params[qi].ty) {
                        case Some(qArgTE) -> unifyArgMono(
                          qTypeParams,
                          qBaseDecl.params[qi].ty,
                          qBaseDecl.params[qi].mode,
                          qArgTE,
                          qSubst,
                          qBareBound
                        )
                        case None -> ()
                      }
                    }
                    qi = qi + 1
                  }
                  if substIsComplete(qTypeParams, qSubst) {
                    val qAllParams = extractAllParamInfo(qBaseDecl.generics)
                    val qEmptyVS: Map[String, Expr] = newMap()
                    val qName = specFuncName(qfname, qAllParams, qSubst, qEmptyVS)
                    validateWhereBounds(qBaseDecl, qSubst, fn.span, state.diags)
                    if not state.seenSpecs.containsKey(qName) {
                      state.seenSpecs.add(qName, true)
                      val qSpecDecl = specializeFunc(qBaseDecl, qName, qSubst, qEmptyVS)
                      state.allSpecs.add(
                        SpecRequest(
                          specName = qName,
                          baseDecl = qSpecDecl,
                          subst = qSubst,
                          valueSubst = qEmptyVS,
                          callSpan = fn.span,
                          opBound = operatorBoundToStructured(qBaseDecl, qSubst),
                          opOverflow = operatorBoundToOverflowScalar(qBaseDecl, qSubst)
                        )
                      )
                      // A specialised copy's concrete signature joins the inference
                      // surface, so `val v = f(...)` types `v` once `f` is rewritten.
                      if not state.funcDecls.containsKey(qName) {
                        state.funcDecls.add(qName, qSpecDecl)
                      }
                    }
                    val qNewFn = renamedCalleeExpr(qName, fn)
                    return Expr(kind = ECall(fn = qNewFn, args = newArgs), span = s)
                  }
                }
                Expr(kind = ECall(fn = fn, args = newArgs), span = s)
              }
              case None -> Expr(kind = ECall(fn = fn, args = newArgs), span = s)
            }
          }
        }
        case EIndex(idxRecv, idxExprs) -> {
          // Surface explicit type application: `f[T, U](args)` parses as
          // `ECall(EIndex(EPath([f]), [T, U]))` — the parser never builds
          // `ETypeApp` (see mono_self_test.l's synthetic-AST note), so the
          // ETypeApp arm above was unreachable from real source.  Recognise
          // the shape when `f` names a known generic AND every index is a
          // bare single-segment name resolvable as a type in this file's
          // tables (primitive / record / interface) — then route through the
          // ETypeApp arm via a synthetic node.  Anything else (a genuine
          // indexed-value call, a value-generic literal index, an
          // unresolvable name) falls through unchanged, exactly as before.
          match idxRecv.kind {
            case EPath(ipath) -> {
              // `Pkg.f[T](args)`: resolve the qualifier as for a plain
              // qualified call, then take the bare explicit-application path.
              val qiTarget = qualifiedGenTargetMono(state, ipath)
              if qiTarget.length > 0 {
                val bareRecv = singleSegPathExpr(qiTarget, idxRecv.span)
                val bareCallee = Expr(kind = EIndex(receiver = bareRecv, indices = idxExprs), span = fn.span)
                return rewriteExpr(state, env, Expr(kind = ECall(fn = bareCallee, args = args), span = s))
              }
              // A local or module-level value of the generic's name hides it:
              // `isSome[0](x)` indexes that value (#8283).
              val shadowedByValue = ipath.segments.count == 1 and
                (env.containsKey(ipath.segments[0]) or state.moduleValTypes.containsKey(ipath.segments[0]))
              if ipath.segments.count == 1 and not shadowedByValue and state.genDecls.containsKey(ipath.segments[0]) and idxExprs.count > 0 {
                val targsConv: List[TypeArg] = newList()
                var convOk = true
                var xi = 0
                while xi < idxExprs.count {
                  match indexExprToTypeArgMono(state, idxExprs[xi]) {
                    case Some(ta) -> targsConv.add(ta)
                    case None -> {
                      convOk = false
                    }
                  }
                  xi = xi + 1
                }
                if convOk {
                  val taFn = Expr(kind = ETypeApp(fn = idxRecv, args = targsConv), span = fn.span)
                  return rewriteExpr(state, env, Expr(kind = ECall(fn = taFn, args = args), span = s))
                }
                // #6774: the callee is a KNOWN same-file generic and every
                // index looks like an attempted type argument (this arm only
                // ever fires when the callee itself resolved via
                // `state.genDecls`) -- a failed conversion here means the
                // call intended an explicit type application that this pass
                // could not resolve, not a genuine value-index expression.
                // Previously this fell through completely silently: Phase 2
                // still erases the generic declaration, so the surviving
                // call site became a dangling reference with no diagnostic
                // ever raised (`noteUnspecialisableLocalCall` was never
                // reached from this arm at all).  `noteUnspecialisableLocalCall`
                // itself no-ops when `ipath.segments[0]` is shadowed by a
                // local binding in `env`, so a genuine same-named value index
                // still degrades silently, exactly as before.
                noteUnspecialisableLocalCall(
                  state,
                  env,
                  ipath.segments[0],
                  "an explicit type argument does not resolve to a known type in this compilation unit",
                  fn.span
                )
              }
            }
            case _ -> ()
          }
          match builtinCollectionCtorTypeMono(state, env, idxRecv, idxExprs) {
            case Some(collTe) -> return explicitCollectionCtorMono(state, idxRecv, collTe, newArgs, s)
            case None -> ()
          }
          Expr(kind = ECall(fn = rewriteExpr(state, env, fn), args = newArgs), span = s)
        }
        case _ -> Expr(kind = ECall(fn = rewriteExpr(state, env, fn), args = newArgs), span = s)
      }
    }

    // ── Recursive sub-expression rewriting ───────────────────────────────
    case EBinop(op, lhs, rhs) -> Expr(
      kind = EBinop(
        op = op,
        lhs = rewriteExpr(state, env, lhs),
        rhs = rewriteExpr(state, env, rhs)
      ),
      span = s
    )

    case EPrefix(op, operand) -> Expr(kind = EPrefix(op = op, operand = rewriteExpr(state, env, operand)), span = s)

    case EMember(recv, name) -> Expr(
      kind = EMember(receiver = rewriteExpr(state, env, recv), memberName = name),
      span = s
    )

    case EIndex(recv, idxs) -> {
      val newIdxs: List[Expr] = newList()
      var i = 0
      while i < idxs.count {
        newIdxs.add(rewriteExpr(state, env, idxs[i]))
        i = i + 1
      }
      Expr(kind = EIndex(receiver = rewriteExpr(state, env, recv), indices = newIdxs), span = s)
    }

    case EIf(cond, thenB, elseB, form) -> {
      // Typed `var` + assignment, not a `match` expression: the bootstrap F#
      // emitter unifies a `None` / `Some(...)` two-arm match to `Option<object>`
      // instead of `Option[ExprOrBlock]`.  A widened `None<object>` stored in the
      // `elseBranch` slot matches neither arm of codegen's `match elseBranch`,
      // so an else-less `if` lowers with an unresolved branch target and a stray
      // pop — corrupting any function the monomorphizer rewrites.
      var newElse: Option[ExprOrBlock] = None
      match elseB {
        case None -> {
        }
        case Some(e) -> {
          newElse = Some(value = rewriteEOB(state, env, e))
        }
      }
      Expr(
        kind = EIf(
          cond = rewriteExpr(state, env, cond),
          thenBranch = rewriteEOB(state, env, thenB),
          elseBranch = newElse,
          thenForm = form
        ),
        span = s
      )
    }

    case EMatch(scrut, arms) -> {
      // Infer the scrutinee's type BEFORE rewriting it (mirrors `rewriteBinding`'s
      // LBVal: infer off the original expr, then rewrite separately) so each arm's
      // pattern bindings can be tracked into `env` (#5422/#5423) — otherwise a
      // generic call argument or native-method receiver sourced from a `match`-
      // pattern-bound name (`case Some(mm) -> mapKeys(mm)`) has no entry in `env`
      // and either fails to specialise or (for an imported generic whose erased
      // call MUST specialise, see the "default unbound params to Object" fallback
      // below) silently specialises against the wrong, Object-erased instantiation.
      val typedScrut = tupleScrutineeTypedMono(state, scrut)
      val scrutTe = inferExprTE(state, env, typedScrut)
      Expr(
        kind = EMatch(scrutinee = rewriteExpr(state, env, typedScrut), arms = rewriteMatchArms(state, env, arms, scrutTe)),
        span = s
      )
    }

    case EBlock(blk) -> Expr(kind = EBlock(block = rewriteBlockScoped(state, env, blk)), span = s)

    case EUnsafe(blk) -> Expr(kind = EUnsafe(block = rewriteBlockScoped(state, env, blk)), span = s)

    case EAwait(inner) -> Expr(kind = EAwait(inner = rewriteExpr(state, env, inner)), span = s)

    case EYield(inner) -> Expr(kind = EYield(inner = rewriteExpr(state, env, inner)), span = s)

    case ESpawn(inner) -> Expr(kind = ESpawn(inner = rewriteExpr(state, env, inner)), span = s)

    case ETry(inner) -> Expr(kind = ETry(inner = rewriteExpr(state, env, inner)), span = s)

    case EPropagate(inner) -> Expr(kind = EPropagate(inner = rewriteExpr(state, env, inner)), span = s)

    case EParen(inner) -> Expr(kind = EParen(inner = rewriteExpr(state, env, inner)), span = s)

    case ETuple(es) -> {
      val newEs: List[Expr] = newList()
      var i = 0
      while i < es.count {
        newEs.add(rewriteExpr(state, env, es[i]))
        i = i + 1
      }
      Expr(kind = ETuple(exprs = newEs), span = s)
    }

    case EList(es) -> listLiteralTypedMono(state, env, expr, es)

    case EAssign(target, op, value) -> Expr(
      kind = EAssign(
        target = rewriteExpr(state, env, target),
        op = op,
        value = rewriteExpr(state, env, value)
      ),
      span = s
    )

    case EInterpolated(segs) -> Expr(kind = EInterpolated(segments = rewriteInterpolSegs(state, env, segs)), span = s)

    case ELambda(lparams0, body) -> {
      // #7865: an unannotated parameter takes the type the type checker gave
      // it from the function type expected of the lambda.
      val lparams = if ownSites and state.lambdaParamTypeSites.count > 0 {
        annotateLambdaParamsMono(state, lparams0, s)
      } else {
        lparams0
      }
      // #6666: an explicitly-typed lambda parameter shadowing an outer
      // binding of the same name must be tracked into `env` for the
      // duration of the lambda body — otherwise a generic call inside the
      // body that references the parameter by name still sees the OUTER
      // binding's (possibly different) type.  Scope-isolated by the same
      // snapshot/restore pair `rewriteBlockScoped` uses, so the shadow is
      // correctly evicted (or the outer binding restored) once the lambda
      // body ends.
      //
      // An UNTYPED param (`ty = None`) left after the annotation above is one
      // the type checker could not type either (no function type was expected
      // of the lambda, or the expected parameter type names an unbound type
      // parameter), so there is nothing positive to record: any generic call
      // inside the body that references it by name stays unspecialised/erased,
      // same as an unannotated `val` with no inferrable initializer.
      //
      // What MUST still happen even without a positive type, though: if the
      // untyped name happens to SHADOW an outer binding, that outer entry
      // has to be evicted from `env` for the body's duration — otherwise a
      // generic call referencing the (shadowing, untyped) name resolves to
      // the OUTER binding's type, which is silently WRONG, not merely
      // imprecise (a strictly worse failure mode than "stays erased"). This
      // is the fix: `env.remove` with no replacing `add`, so `restoreEnv`
      // below still puts the outer binding back once the lambda body ends.
      val snap = snapshotEnv(env)
      var pi = 0
      while pi < lparams.count {
        val lp = lparams[pi]
        match lp.ty {
          case None -> {
            if env.containsKey(lp.name) {
              env.remove(lp.name)
            }
          }
          case Some(pty) -> {
            val bindPat = Pattern(kind = PBinding(name = lp.name, inner = None), span = lp.span)
            trackPatternEnv(env, bindPat, pty)
          }
        }
        pi = pi + 1
      }
      // A lambda's `return`s return from the lambda, whose result type this
      // stage does not know: mask the enclosing function's return type.
      val noRet: Option[TypeExpr] = None
      state.returnTEs.add(noRet)
      val newBody = rewriteBlock(state, env, body)
      state.returnTEs.removeAt(state.returnTEs.count - 1)
      restoreEnv(env, snap)
      Expr(kind = ELambda(lambdaParams = lparams, body = newBody), span = s)
    }

    case ETypeApp(fn, targs) -> Expr(kind = ETypeApp(fn = rewriteExpr(state, env, fn), args = targs), span = s)

    // #6968: `ERange`/`EForall`/`EExists` were leaves here too, same gap
    // D-progress-904 fixed for the weaver's own `rewriteExpr` (#6833/#6863)
    // — a generic call site inside a range bound or a `forall(...)`/
    // `exists(...)` binder's `whereExpr`/`body` never got rewritten to its
    // specialised name. `EOld` is included for the same reason the weaver's
    // fix includes it (consistency with every other AST walker in this
    // codebase), though in practice it never reaches this walker: the
    // contract elaborator (`elaborateFile`, which runs before `monoFile` in
    // `pipeCheckAndMono`) replaces every `EOld(inner)` node in a `requires:`/
    // `ensures:` clause with a snapshot-local `EPath` reference before mono
    // ever sees the body.
    case EOld(inner) -> Expr(kind = EOld(inner = rewriteExpr(state, env, inner)), span = s)

    case ERange(bound) -> Expr(kind = ERange(bound = rewriteRangeBound(state, env, bound)), span = s)

    case EForall(binders, whereExpr, body, bf) -> Expr(
      kind = EForall(
        binders = binders,
        whereExpr = match whereExpr {
          case Some(e) -> Some(
            value = rewriteExpr(
              state,
              env,
              e
            )
          )
          case None -> None
        },
        body = rewriteExpr(state, env, body),
        bodyForm = bf
      ),
      span = s
    )

    case EExists(binders, whereExpr, body, bf) -> Expr(
      kind = EExists(
        binders = binders,
        whereExpr = match whereExpr {
          case Some(e) -> Some(
            value = rewriteExpr(
              state,
              env,
              e
            )
          )
          case None -> None
        },
        body = rewriteExpr(state, env, body),
        bodyForm = bf
      ),
      span = s
    )

    // Leaves: literals, EPath, ESelf, EResult, EError
    case _ -> expr
  }
}

func rewriteRangeBound(state: in MonoState, env: in Map[String, TypeExpr], bound: in RangeBound): RangeBound {
  match bound {
    case RBClosed(lo, hi) -> RBClosed(lo = rewriteExpr(state, env, lo), hi = rewriteExpr(state, env, hi))
    case RBHalfOpen(lo, hi, bareDotDot) -> RBHalfOpen(
      lo = rewriteExpr(state, env, lo),
      hi = rewriteExpr(state, env, hi),
      bareDotDot = bareDotDot
    )
    case RBLowerOpen(hi) -> RBLowerOpen(hi = rewriteExpr(state, env, hi))
    case RBUpperOpen(lo) -> RBUpperOpen(lo = rewriteExpr(state, env, lo))
  }
}

func rewriteBlock(state: in MonoState, env: in Map[String, TypeExpr], blk: in Block): Block {
  val newStmts: List[Statement] = newList()
  var i = 0
  while i < blk.statements.count {
    val stmt = blk.statements[i]
    val binds: List[Statement] = newList()
    // A destructuring `val` binds the names its tuple pattern binds through
    // annotated locals right after it (`renameTuplePatternBindingsMono`).
    val renamed: Option[Statement] = if state.tuplePatternBindingSites.count == 0 {
      None
    } else {
      match stmt.kind {
        case SLocal(binding) -> match binding {
          case LBVal(pat, tyOpt, init) -> {
            val newPat = renameTuplePatternBindingsMono(state, pat, binds)
            if binds.count == 0 {
              None
            } else {
              Some(value = Statement(kind = SLocal(binding = LBVal(pat = newPat, ty = tyOpt, init = init)), span = stmt.span))
            }
          }
          case _ -> None
        }
        case _ -> None
      }
    }
    match renamed {
      case Some(valStmt) -> {
        newStmts.add(rewriteStmt(state, env, valStmt))
        var bi = 0
        while bi < binds.count {
          newStmts.add(rewriteStmt(state, env, binds[bi]))
          bi = bi + 1
        }
      }
      case None -> newStmts.add(rewriteStmt(state, env, stmt))
    }
    i = i + 1
  }
  Block(statements = newStmts, span = blk.span)
}

// #6121: like `rewriteEOB`, every loop/`scope`/`defer`/bare-block body is a
// NESTED scope relative to `env` — wrap the recursion in snapshot/restore
// so a `val` bound inside doesn't leak into the caller's scope once the
// body ends.
func rewriteBlockScoped(state: in MonoState, env: in Map[String, TypeExpr], blk: in Block): Block {
  val snap = snapshotEnv(env)
  val result = rewriteBlock(state, env, blk)
  restoreEnv(env, snap)
  result
}

func rewriteStmt(state: in MonoState, env: in Map[String, TypeExpr], stmt: in Statement): Statement {
  val s = stmt.span
  match stmt.kind {
    case SLocal(binding) -> Statement(kind = SLocal(binding = rewriteBinding(state, env, binding)), span = s)

    case SAssign(target, op, value) -> {
      match target.kind {
        case EPath(tp) -> if tp.segments.count == 1 {
          match mapGet(env, tp.segments[0]) {
            case Some(tte) -> markExpectedMono(state, value, tte)
            case None -> ()
          }
        }
        case _ -> ()
      }
      val newTarget = rewriteExpr(state, env, target)
      val newValue = rewriteExpr(state, env, value)
      Statement(kind = SAssign(target = newTarget, op = op, value = newValue), span = s)
    }

    case SReturn(opt) -> {
      // Typed `var` + assignment, not a two-arm `None`/`Some` match — see the
      // `EIf` else-branch note above: the F# emitter would otherwise
      // widen the match to `Option<object>` and corrupt the rewritten `return`.
      var newOpt: Option[Expr] = None
      match opt {
        case None -> {
        }
        case Some(e) -> {
          match currentReturnTEMono(state) {
            case Some(rte) -> markExpectedMono(state, e, rte)
            case None -> ()
          }
          newOpt = Some(value = rewriteExpr(state, env, e))
        }
      }
      Statement(kind = SReturn(value = newOpt), span = s)
    }

    case SThrow(e) -> Statement(kind = SThrow(expr = rewriteExpr(state, env, e)), span = s)

    case SExpr(e) -> Statement(kind = SExpr(expr = rewriteExpr(state, env, e)), span = s)

    case SWhile(lbl, cond, body) -> Statement(
      kind = SWhile(
        label = lbl,
        cond = rewriteExpr(state, env, cond),
        body = rewriteBlockScoped(state, env, body)
      ),
      span = s
    )

    case SFor(lbl, origPat, iter, origBody) -> {
      // The names a tuple pattern binds are bound through annotated locals at
      // the start of the body (`renameTuplePatternBindingsMono`).
      val tupleBinds: List[Statement] = newList()
      val pat = if state.tuplePatternBindingSites.count == 0 {
        origPat
      } else {
        renameTuplePatternBindingsMono(state, origPat, tupleBinds)
      }
      val body = if tupleBinds.count == 0 { origBody } else { prependStmtsMono(tupleBinds, origBody) }
      // #6666: a `for` loop's pattern variable shadowing an outer binding of
      // the same name must be tracked into `env` (typed from the iterable's
      // own element type, mirroring `EMatch`'s scrutinee-type inference)
      // for the duration of the loop body, then evicted/restored once it
      // ends — same scope-isolation contract as a `val`/match-arm binding.
      // Infer off the ORIGINAL (pre-rewrite) `iter` expression, then rewrite
      // it separately, matching `EMatch`'s own infer-before-rewrite order.
      val elemTe = inferIndexTE(state, env, iter)
      val rewrittenIter = rewriteExpr(state, env, iter)
      val newIter = if state.externHostLoopSites.count > 0 and checkerSitesApplyMono(state) and state.externHostLoopSites.containsKey(recordCopySiteKey(iter.span)) {
        hostIterWrapMono(rewrittenIter)
      } else {
        rewrittenIter
      }
      val snap = snapshotEnv(env)
      bindPatternEnvMono(state, env, pat, elemTe)
      val newBody = rewriteBlock(state, env, body)
      restoreEnv(env, snap)
      Statement(kind = SFor(label = lbl, pat = pat, iter = newIter, body = newBody), span = s)
    }

    case SLoop(lbl, body) -> Statement(kind = SLoop(label = lbl, body = rewriteBlockScoped(state, env, body)), span = s)

    case SDefer(body) -> Statement(kind = SDefer(body = rewriteBlockScoped(state, env, body)), span = s)

    case SScope(lbl, body) -> Statement(
      kind = SScope(binding = lbl, body = rewriteBlockScoped(state, env, body)),
      span = s
    )

    case SInvariant(e) -> Statement(kind = SInvariant(expr = rewriteExpr(state, env, e)), span = s)

    case SRule(lhs, rhs) -> Statement(
      kind = SRule(lhs = rewriteExpr(state, env, lhs), rhs = rewriteExpr(state, env, rhs)),
      span = s
    )

    case STry(body, catches, finally_) -> {
      // #6665: the `try` body, each `catch` body, and `finally` are each
      // their own nested scope, exactly like a loop/`scope`/`defer` body —
      // a `val`/pattern binding inside any of them must not leak into a
      // sibling clause or survive past the whole `try` statement.  Every
      // clause gets its own snapshot/restore pair (not one shared around
      // the whole statement) so a name bound in `body` doesn't leak into
      // `catches`/`finally_` either, matching how sibling `match` arms are
      // isolated from each other in `rewriteMatchArms`.
      val newBody = rewriteBlockScoped(state, env, body)
      val newCatches: List[CatchClause] = newList()
      var i = 0
      while i < catches.count {
        val cc = catches[i]
        // #6666: a `catch T as e` binding shadows any outer `e` for the
        // duration of the catch body — track its (exception) type into
        // `env` before rewriting the body, scope-isolated by the same
        // snapshot/restore pair so the binding (and anything it shadowed)
        // is correctly evicted/restored once the catch body ends.
        val catchSnap = snapshotEnv(env)
        match cc.bindName {
          case None -> ()
          case Some(bn) -> {
            val excTe = TypeExpr(kind = TRef(path = singleSegPath(cc.typeName)), span = cc.span)
            val bindPat = Pattern(kind = PBinding(name = bn, inner = None), span = cc.span)
            trackPatternEnv(env, bindPat, excTe)
          }
        }
        val newCatchBody = rewriteBlock(state, env, cc.body)
        restoreEnv(env, catchSnap)
        newCatches.add(CatchClause(typeName = cc.typeName, bindName = cc.bindName, body = newCatchBody, span = cc.span))
        i = i + 1
      }
      // Typed `var` + assignment, not a two-arm match — see the `EIf` note
      // above: a widened `Option<object>` would corrupt the rewritten
      // try/finally lowering.
      var newFinally: Option[Block] = None
      match finally_ {
        case None -> {
        }
        case Some(fb) -> {
          newFinally = Some(value = rewriteBlockScoped(state, env, fb))
        }
      }
      Statement(kind = STry(body = newBody, catches = newCatches, finally_ = newFinally), span = s)
    }

    // SBreak, SContinue, SItem: pass through unchanged
    case _ -> stmt
  }
}

// Track variables bound in this statement into `env`.
// #349: when the binding has no explicit annotation, fall back to
// `inferExprTE(init)` so callers like `val b = Box(...)` can still
// reach record field projections through `b.<field>` later.  Re-binding
// `var` / `let` with a fresh annotation drops the prior env entry so
// shadows reflect the new type (closes the MEDIUM #349 gap).
// The env TE for an ANNOTATED binding: when the initializer is a call to a
// known (non-ctor-synth) single-segment function, the runtime value's closed
// instantiation is decided by the CALLEE's specialisation — not by the
// binding annotation.  `val err: Result[Int, Int] = andThenResult(...)`
// annotates a value that actually carries the callee's `Result[Object, Int]`
// instantiation; tracking the annotation would make a later `isErr(err)`
// specialise (and closed-isinst) at an instantiation the value never had
// (#5604).  A DIRECT construction initializer keeps the annotation: codegen
// threads the annotation into the construction as its per-slot hint, so
// there the annotation IS the runtime instantiation.
// The single-call check `bindingEnvTE` applies to its top-level `init`,
// factored out so `ifMatchBranchesAgreeTE` (#5631) can apply the exact same
// check to each branch of an `if`/`match` initializer.  `None` means "not a
// direct call to a known non-ctor-synth function" — the caller should keep
// looking (or bail to the annotation), not treat it as a resolved `Unit`/etc.
func directCallEnvTE(state: in MonoState, env: in Map[String, TypeExpr], init: in Expr): Option[TypeExpr] {
  var callArgCount = 0
  val callFnName = match stripExprParens(init).kind {
    case ECall(fn, callArgs) -> {
      callArgCount = callArgs.count
      match fn.kind {
        case EPath(fp) -> if fp.segments.count == 1 { fp.segments[0] } else { "" }
        case _ -> ""
      }
    }
    case _ -> ""
  }
  if callFnName.length == 0 {
    return None
  }
  val calleeDecl = mapGet(state.funcDecls, callFnName)
  // A ZERO-ARGUMENT call to a GENERIC function (e.g. `newMap()`, `newList()`,
  // `newSet()`) can pin none of its type parameters from real argument
  // evidence — every one of them is necessarily filled by
  // `inferReturnFromName`'s Object-defaulting fallback (#5604; deleted in
  // D382, the checker reports an unpinned argument as T0224), so the
  // "trust the callee's instantiation" rationale this function exists for
  // does not apply: there is no real
  // instantiation to trust, only an all-`Object` placeholder.  Worse, these
  // three constructors are never actually monomorphised — codegen
  // intrinsically inlines them using the surrounding CONTEXT HINT (the
  // binding's own annotation, via `collExpectTop`), so the runtime value's
  // true instantiation IS the annotation, not this all-`Object` guess.
  // Overriding the annotation with it corrupted a LATER generic call's own
  // inference (e.g. `mapValues(m)` unifying against `Map[Object, Object]`
  // instead of the real `Map[String, Widget]`, specialising the wrong,
  // uncallable instantiation and crashing at runtime — #6364).  Falling
  // through to `None` here lets `bindingEnvTE` fall back to the annotation.
  //
  // Scoped to GENERIC callees only (#5631 regression guard): a zero-arg
  // call to a NON-generic function (`val v: String = leftInt()`) has no type
  // parameters to default at all — its return type is a concrete, correct
  // fact about the runtime value, and #5631 depends on exactly this case
  // overriding a stale/misleading annotation.
  if callArgCount == 0 {
    val calleeIsGeneric = match calleeDecl {
      case Some(d) -> match d.generics { case Some(_) -> true; case None -> false }
      case None -> false
    }
    if calleeIsGeneric {
      return None
    }
  }
  val isNonCtorCall = match calleeDecl { case Some(d) -> not annsInferenceOnlyMono(d.annotations); case None -> false }
  if not isNonCtorCall {
    return None
  }
  inferExprTE(state, env, init)
}

// The tail expression of an `if`/`match` branch body: a bare expression
// form's own expr, or a block's own trailing expression-statement / explicit
// `return` (the implicit-return shapes `directCallEnvTE`'s single-call check
// can actually see). Anything else (a block with no trailing expr, or one
// ending in some other statement kind) yields `None` — there is no call to
// check, so the branch cannot contribute a call-derived type.
func tailExprOfEOB(eob: in ExprOrBlock): Option[Expr] {
  match eob {
    case EOBExpr(e) -> Some(value = e)
    case EOBBlock(blk) -> tailExprOfBlock(blk)
  }
}

func tailExprOfBlock(blk: in Block): Option[Expr] {
  if blk.statements.count == 0 {
    return None
  }
  match blk.statements[blk.statements.count - 1].kind {
    case SExpr(e) -> Some(value = e)
    case SReturn(valOpt) -> valOpt
    case _ -> None
  }
}

// `directCallEnvTE` applied to one branch's tail expression.
func branchCallEnvTE(state: in MonoState, env: in Map[String, TypeExpr], eob: in ExprOrBlock): Option[TypeExpr] {
  match tailExprOfEOB(eob) {
    case None -> None
    case Some(e) -> directCallEnvTE(state, env, e)
  }
}

// `Some` only when both sides are `Some` AND structurally the same type
// (`teKeysEqual`) — either side missing, or the two disagreeing, yields
// `None` so the caller bails to the conservative default.
func agreeTE(a: in Option[TypeExpr], b: in Option[TypeExpr]): Option[TypeExpr] {
  match a {
    case None -> None
    case Some(ta) -> {
      match b {
        case None -> None
        case Some(tb) -> if teKeysEqual(ta, tb) { Some(value = ta) } else { None }
      }
    }
  }
}

// #5631: when a `val x: T = <init>` initializer is an `if`/`match` (rather
// than a direct call itself), look through EVERY branch with the same
// single-call check `directCallEnvTE` applies to a plain initializer.
// Overrides the annotation only when every branch agrees on the exact same
// call-derived type — e.g. `val r: Result[Int, Int] = if c { andThenResult(a) }
// else { andThenResult(b) }` — so the same #5604 concern (the annotation
// naming an instantiation the runtime value never actually has) is caught
// through a conditional initializer, not just a bare call. Any branch that
// doesn't resolve to a call-derived type (an unrelated expression, a
// non-call branch, disagreement between branches) makes the whole
// initializer bail to `annoTe`, preserving today's conservative default.
func ifMatchBranchesAgreeTE(state: in MonoState, env: in Map[String, TypeExpr], init: in Expr): Option[TypeExpr] {
  match stripExprParens(init).kind {
    case EIf(_, thenBranch, elseBranch, _) -> {
      match elseBranch {
        case None -> None
        case Some(eb) -> agreeTE(branchCallEnvTE(state, env, thenBranch), branchCallEnvTE(state, env, eb))
      }
    }
    case EMatch(_, arms) -> {
      if arms.count == 0 {
        return None
      }
      var acc = branchCallEnvTE(state, env, arms[0].body)
      var i = 1
      while i < arms.count {
        acc = agreeTE(acc, branchCallEnvTE(state, env, arms[i].body))
        i = i + 1
      }
      acc
    }
    case _ -> None
  }
}

func bindingEnvTE(state: in MonoState, env: in Map[String, TypeExpr], annoTe: in TypeExpr, init: in Expr): TypeExpr {
  match directCallEnvTE(state, env, init) {
    case Some(te) -> return te
    case None -> ()
  }
  match ifMatchBranchesAgreeTE(state, env, init) {
    case Some(te) -> te
    case None -> annoTe
  }
}

// True when `init` constructs a generic record with at least one lambda
// argument (`Program(update = { ... })`).
func genericRecordCtorWithLambdaArgMono(state: in MonoState, init: in Expr): Bool {
  match init.kind {
    case ECall(fn, args) -> {
      val recName = match fn.kind {
        case EPath(p) -> if p.segments.count > 0 { p.segments[p.segments.count - 1] } else { "" }
        case _ -> ""
      }
      val isGenericRecord = match mapGet(state.recordDecls, recName) {
        case Some(rd) -> match rd.generics { case Some(_) -> true; case None -> false }
        case None -> false
      }
      if not isGenericRecord {
        return false
      }
      var i = 0
      while i < args.count {
        val ae = match args[i] { case CAPositional(ex) -> ex; case CANamed(_, ex, _) -> ex }
        match ae.kind {
          case ELambda(_, _) -> return true
          case _ -> ()
        }
        i = i + 1
      }
      false
    }
    case _ -> false
  }
}

// `binding` with its checked type as the annotation, when it has none and the
// type checker recorded one for its initializer (#7711, #7788).
func checkedLocalBindingTypeMono(state: in MonoState, binding: in LocalBinding): Option[LocalBinding] {
  match binding {
    case LBVal(pat, None, init) -> match mapGet(state.localBindingTypeSites, recordCopySiteKey(init.span)) {
      case Some(te) -> Some(value = LBVal(pat = pat, ty = Some(value = te), init = init))
      case None -> None
    }
    case LBVar(name, None, Some(init)) -> match mapGet(state.localBindingTypeSites, recordCopySiteKey(init.span)) {
      case Some(te) -> Some(
        value = LBVar(
          name = name,
          ty = Some(value = te),
          init = Some(value = init)
        )
      )
      case None -> None
    }
    case LBLet(name, None, init) -> match mapGet(state.localBindingTypeSites, recordCopySiteKey(init.span)) {
      case Some(te) -> Some(
        value = LBLet(name = name, ty = Some(value = te), init = init)
      )
      case None -> None
    }
    case _ -> None
  }
}

// #6698: every arm below rewrites `init`/`initOpt` against `env` BEFORE
// this binding's own name is added to (or re-added to, for a shadowing
// same-named binding) `env` — never after.  A shadowing binding whose
// initializer expression references the OUTER same-named binding (`val x:
// Int = 5; { val x: String = someGenericCall(x) }`) must resolve that `x`
// inside `someGenericCall(x)` against the outer `Int` entry, not the
// not-yet-visible-to-its-own-initializer inner `String` one.  Mutating
// `env` first (the pre-fix order) made the inner binding visible to its
// OWN initializer, so a generic call inside `init` that referenced the
// shadowed name silently specialised against the WRONG (inner, not-yet-
// bound) type.  An annotated binding's `bindingEnvTE` is handed the
// REWRITTEN `init`, so a specialised generic call in it reports its
// specialisation's return type rather than the generic one (D-progress-969);
// an unannotated binding infers from the original `init` first and falls back
// to the rewritten one.
func rewriteBinding(state: in MonoState, env: in Map[String, TypeExpr], binding: in LocalBinding): LocalBinding {
  if state.localBindingTypeSites.count > 0 and checkerSitesApplyMono(state) {
    match checkedLocalBindingTypeMono(state, binding) {
      case Some(annotated) -> return rewriteBinding(state, env, annotated)
      case None -> ()
    }
  }
  match binding {
    case LBVal(pat, tyOpt, init) -> {
      match tyOpt {
        case Some(te) -> markExpectedMono(state, init, te)
        case None -> ()
      }
      val newInit = rewriteExpr(state, env, init)
      // #6772: route through `bindPatternEnvMono` rather than
      // `trackPatternEnv` directly. `trackPatternEnv`'s catch-all
      // (`case _ -> ()`) is a no-op for every pattern kind besides
      // `PBinding`, so a destructuring `val (k, v) = …` neither tracked
      // its element types NOR evicted a stale outer binding a shadowed
      // element name (`k` or `v`) left in `env` -- a value bound to the
      // WRONG (outer, shadowed) type could then leak into a later generic
      // call. `bindPatternEnvMono` already handles `PTuple` / `PRecord` /
      // `PConstructor` correctly (tracking a resolvable element type,
      // evicting on an unresolvable `None` otherwise) for match arms and
      // `for`-loop patterns; reusing it here closes the same gap for
      // plain `val` destructuring.
      match tyOpt {
        // The REWRITTEN initializer names the specialisation the call actually
        // got (`textInput__Msg`), so its type is the value's real
        // instantiation; the original generic call may infer less (a lambda
        // argument's return type is unknown in a foreign body), and must not
        // override the annotation with `View[Object]` (D-progress-969).
        case Some(te) -> bindPatternEnvMono(state, env, pat, Some(value = bindingEnvTE(state, env, te, newInit)))
        case None -> {
          val inferred = match inferExprTE(state, env, init) {
            case Some(t) -> Some(value = t)
            case None -> inferExprTE(state, env, newInit)
          }
          bindPatternEnvMono(state, env, pat, inferred)
          // A generic record built from function values (`val p =
          // Program(update = Logic.update)`) takes its type arguments from
          // the binding: codegen cannot recover them from a lambda argument
          // and would build `Program<object, object>` (D-progress-963).
          match inferred {
            case Some(ite) -> if genericRecordCtorWithLambdaArgMono(state, init) {
              match ite.kind {
                case TGenericApp(_, _) -> return LBVal(pat = pat, ty = Some(value = ite), init = newInit)
                case _ -> ()
              }
            }
            case None -> ()
          }
        }
      }
      LBVal(pat = pat, ty = tyOpt, init = newInit)
    }
    case LBVar(name, tyOpt, initOpt) -> {
      // Typed `var` + assignment, not a two-arm match: a bare-`None`
      // arm would be `None<object>` and corrupt an init-less `var` binding.
      var newInit: Option[Expr] = None
      match initOpt {
        case None -> {
        }
        case Some(e) -> {
          match tyOpt {
            case Some(te) -> markExpectedMono(state, e, te)
            case None -> ()
          }
          newInit = Some(value = rewriteExpr(state, env, e))
        }
      }
      match tyOpt {
        case Some(te) -> {
          val envTe = match newInit { case Some(ie) -> bindingEnvTE(state, env, te, ie); case None -> te }
          if env.containsKey(name) {
            env.remove(name)
          }
          env.add(name, envTe)
        }
        case None -> {
          match initOpt {
            case Some(init) -> {
              match inferExprTE(state, env, init) {
                case Some(inferred) -> {
                  if env.containsKey(name) {
                    env.remove(name)
                  }
                  env.add(name, inferred)
                }
                case None -> ()
              }
            }
            case None -> ()
          }
        }
      }
      LBVar(name = name, ty = tyOpt, init = newInit)
    }
    case LBLet(name, tyOpt, init) -> {
      match tyOpt {
        case Some(te) -> markExpectedMono(state, init, te)
        case None -> ()
      }
      val newInit = rewriteExpr(state, env, init)
      match tyOpt {
        case Some(te) -> {
          if env.containsKey(name) {
            env.remove(name)
          }
          env.add(name, bindingEnvTE(state, env, te, init))
        }
        case None -> {
          match inferExprTE(state, env, init) {
            case Some(inferred) -> {
              if env.containsKey(name) {
                env.remove(name)
              }
              env.add(name, inferred)
            }
            case None -> ()
          }
        }
      }
      LBLet(name = name, ty = tyOpt, init = newInit)
    }
  }
}

// A `val` binding SHADOWS any earlier binding of the same name in this
// scope (Lyric allows `val r = ...; val r = ...` — each `val` introduces a
// fresh binding, not a rebind of the first).  `Map.add` throws on a
// duplicate key, so a stale entry from an earlier same-named `val` must be
// evicted before recording this one's type — mirroring the remove-then-add
// pattern `rewriteBinding`'s `LBVar`/`LBLet` arms already use.  Before this
// fix the guard was "only add if absent," which SILENTLY KEPT the first
// binding's type for every later use of the name (#6121): a file that
// calls a generic helper (`isSome`/`unwrapOption`/a user-defined generic)
// through several `val`s sharing one name but binding DIFFERENT concrete
// `Option[T]` instantiations had every call after the first specialise
// against the FIRST val's type instead of its own — producing a
// specialisation whose parameter type doesn't match the runtime value's
// real (reified) generic instantiation, which panics "match not
// exhaustive" at the mismatched `isinst` (the same failure family as
// #1442/#1602/#1731/#2592/#3332/#6231). Removing and re-adding here makes
// each shadowing `val` correctly override the tracked type for every
// reference after it, so the SAME name reused across several concrete
// instantiations in one scope specialises each call against its own real
// argument type instead of an earlier shadowed binding's.
func trackPatternEnv(env: in Map[String, TypeExpr], pat: in Pattern, te: in TypeExpr): Unit {
  match pat.kind {
    case PBinding(name, _) -> {
      if env.containsKey(name) {
        env.remove(name)
      }
      env.add(name, te)
    }
    case _ -> ()
  }
}

// Nested-block scope isolation (#6121 follow-up): `env` is one mutable Map
// threaded through the whole rewrite, so a `val` bound inside a nested
// scope (an `if`/`match` branch, a loop body, a `scope { }` body) must not
// leak its type into the ENCLOSING scope once that nested block ends —
// the same lexical-shadowing rule `block_shadow_self_test.l` (#5191)
// already enforces at codegen for runtime values.  `snapshotEnv` copies
// every current binding; `restoreEnv` puts `env` back to exactly that
// snapshot afterwards (evicting anything the nested block added, and
// resetting anything it shadowed back to the outer binding). Every call
// site that recurses into a nested `Block`/`ExprOrBlock` (`rewriteEOB`,
// the loop/scope arms of `rewriteStmt`, a lambda body) wraps the
// recursive call in a snapshot/restore pair; the top-level function body
// itself is never wrapped, since there is no enclosing scope to restore
// into.
func snapshotEnv(env: in Map[String, TypeExpr]): Map[String, TypeExpr] {
  val snap: Map[String, TypeExpr] = newMap()
  val ks = mapKeys(env)
  var i = 0
  while i < ks.count {
    match mapGet(env, ks[i]) {
      case Some(te) -> snap.add(ks[i], te)
      case None -> ()
    }
    i = i + 1
  }
  snap
}

func restoreEnv(env: in Map[String, TypeExpr], snap: in Map[String, TypeExpr]): Unit {
  // Evict anything the nested block introduced that wasn't there before.
  val curKeys = mapKeys(env)
  var i = 0
  while i < curKeys.count {
    if not snap.containsKey(curKeys[i]) {
      env.remove(curKeys[i])
    }
    i = i + 1
  }
  // Reset every snapshotted binding back to its pre-block type (covers
  // both a shadowed-and-changed key and one the block removed outright).
  val snapKeys = mapKeys(snap)
  var j = 0
  while j < snapKeys.count {
    val k = snapKeys[j]
    match mapGet(snap, k) {
      case Some(te) -> {
        if env.containsKey(k) {
          env.remove(k)
        }
        env.add(k, te)
      }
      case None -> ()
    }
    j = j + 1
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §13. Parameter-seeded type environment
// ─────────────────────────────────────────────────────────────────────────────
func seedEnvFromParams(params: in List[Param]): Map[String, TypeExpr] {
  val env: Map[String, TypeExpr] = newMap()
  var i = 0
  while i < params.count {
    env.add(params[i].name, params[i].ty)
    i = i + 1
  }
  env
}

// ─────────────────────────────────────────────────────────────────────────────
// §14. Rewrite a FunctionBody
// ─────────────────────────────────────────────────────────────────────────────
func rewriteFuncBody(
  state: in MonoState, env: in Map[String, TypeExpr], body: in Option[FunctionBody]
): Option[FunctionBody] {
  // Typed `var` + assignment, not a two-arm match: a bare-`None` arm
  // would be `None<object>` and corrupt a body-less function's `decl.body`.
  var newBody: Option[FunctionBody] = None
  match body {
    case None -> {
    }
    case Some(fb) -> {
      newBody = Some(
        value = match fb {
          case FBBlock(blk) -> FBBlock(block = rewriteBlock(state, env, blk))
          case FBExpr(e) -> FBExpr(expr = rewriteExpr(state, env, e))
        }
      )
    }
  }
  newBody
}

// A protected field read through `self` (`protectedMemberEnvMono`).
func inferSelfMemberTE(env: in Map[String, TypeExpr], recv: in Expr, name: in String): Option[TypeExpr] {
  match recv.kind {
    case ESelf -> mapGet(env, selfFieldKeyMono(name))
    case _ -> None
  }
}

func inferMemberOrRecordedTE(
  state: in MonoState,
  env: in Map[String, TypeExpr],
  expr: in Expr,
  recv: in Expr,
  name: in String,
): Option[TypeExpr] {
  match inferMemberTE(state, env, recv, name) {
    case Some(te) -> Some(value = te)
    case None -> if state.callResultTypes.count > 0 and state.originScope[state.originScope.count - 1] == "" {
      mapGet(state.callResultTypes, recordCopySiteKey(expr.span))
    } else {
      None
    }
  }
}

// A protected member's scope: its parameters, then every protected field a
// parameter does not shadow.  Each field is also keyed `self.<name>`, so a
// field read written through `self` — as `Lyric.SelfFields` writes a
// contract clause's bare field (#8264) — types too.
func protectedMemberEnvMono(decl: in ProtectedTypeDecl, params: in List[Param]): Map[String, TypeExpr] {
  val env = seedEnvFromParams(params)
  var i = 0
  while i < decl.members.count {
    match decl.members[i] {
      case PMField(pf) -> match pf {
        case PFVar(nm, ty, _, _, _, _) -> addProtectedFieldEnvMono(env, nm, ty)
        case PFLet(nm, ty, _, _, _, _) -> addProtectedFieldEnvMono(env, nm, ty)
        case PFImmutable(fd) -> addProtectedFieldEnvMono(env, fd.name, fd.ty)
      }
      case _ -> ()
    }
    i = i + 1
  }
  env
}

func addProtectedFieldEnvMono(env: in Map[String, TypeExpr], name: in String, ty: in TypeExpr): Unit {
  if not env.containsKey(name) {
    env.add(name, ty)
  }
  val selfKey = selfFieldKeyMono(name)
  if not env.containsKey(selfKey) {
    env.add(selfKey, ty)
  }
}

// The `env` key of a protected field read through `self`; `.` never occurs
// in a binding name, so it cannot collide with one.
func selfFieldKeyMono(name: in String): String {
  "self." + name
}

// A protected type's entries and functions with their generic calls
// specialised.  In a generic protected type a call at the type's own
// parameters is specialised into a function of the type
// (`memberSpecCallMono`, #8271).
func rewriteProtectedItemMono(state: in MonoState, item: in Item, decl: in ProtectedTypeDecl): Item {
  val isGenericPt = match decl.generics { case Some(_) -> true; case None -> false }
  if isGenericPt {
    state.enclosingProtected.add(decl)
  }
  val newMembers: List[ProtectedMember] = newList()
  var mi = 0
  while mi < decl.members.count {
    match decl.members[mi] {
      case PMEntry(ed) -> {
        val env = protectedMemberEnvMono(decl, ed.params)
        val newBody = match rewriteFuncBodyWithRet(state, env, Some(value = ed.body), ed.ret) {
          case Some(b) -> b
          case None -> ed.body
        }
        newMembers.add(
          PMEntry(
            entryDecl = EntryDecl(
              docComments = ed.docComments,
              annotations = ed.annotations,
              visibility = ed.visibility,
              name = ed.name,
              params = ed.params,
              ret = ed.ret,
              contracts = ed.contracts,
              body = newBody,
              span = ed.span,
              hasBody = ed.hasBody
            )
          )
        )
      }
      case PMFunc(fn) -> newMembers.add(
        PMFunc(fn = rewriteMethodDecl(state, protectedMemberEnvMono(decl, fn.params), fn))
      )
      case _ -> newMembers.add(decl.members[mi])
    }
    mi = mi + 1
  }
  if isGenericPt {
    state.enclosingProtected.removeAt(state.enclosingProtected.count - 1)
    while state.protectedMemberSpecs.count > 0 {
      newMembers.add(PMFunc(fn = state.protectedMemberSpecs[0]))
      state.protectedMemberSpecs.removeAt(0)
    }
  }
  Item(
    docComments = item.docComments,
    annotations = item.annotations,
    visibility = item.visibility,
    kind = IProtected(
      decl = ProtectedTypeDecl(
        name = decl.name,
        generics = decl.generics,
        whereClause = decl.whereClause,
        members = newMembers,
        span = decl.span
      )
    ),
    span = item.span
  )
}

// Reconstruct a method `FunctionDecl` with its body rewritten (generic call
// sites specialised), preserving every other field.  Shared by the Phase-2
// `IImpl` / `IInterface` arms so impl and interface default-method bodies get
// the same generic-call rewriting as free functions (#1727).
func rewriteMethodDecl(state: in MonoState, env: in Map[String, TypeExpr], fn: in FunctionDecl): FunctionDecl {
  val newBody = rewriteFuncBodyWithRet(state, env, fn.body, fn.ret)
  FunctionDecl(
    docComments = fn.docComments,
    annotations = fn.annotations,
    visibility = fn.visibility,
    isAsync = fn.isAsync,
    name = fn.name,
    generics = fn.generics,
    params = fn.params,
    ret = fn.ret,
    whereClause = fn.whereClause,
    contracts = fn.contracts,
    body = newBody,
    span = fn.span
  )
}

// One-shot value-generic substitution over a FunctionBody.  Replaces every
// `EPath([N])` whose name `N` is in `valueSubst` with the bound Expr.
// Skipped when the substitution map is empty (the common case for pure
// type-generic specialisations).
func substValueInBody(valueSubst: in Map[String, Expr], body: in Option[FunctionBody]): Option[FunctionBody] {
  if valueSubst.count == 0 {
    return body
  }
  // Typed `var` + assignment, not a two-arm match.
  var newBody: Option[FunctionBody] = None
  match body {
    case None -> {
    }
    case Some(fb) -> {
      newBody = Some(
        value = match fb {
          case FBBlock(blk) -> FBBlock(block = substBlockValue(valueSubst, blk))
          case FBExpr(e) -> FBExpr(expr = substExprValue(valueSubst, e))
        }
      )
    }
  }
  newBody
}

// ─────────────────────────────────────────────────────────────────────────────
// §15. Main entry point
// ─────────────────────────────────────────────────────────────────────────────
/// Monomorphise all same-package generic functions in `file`.
///
/// Returns a `MonoResult` whose `file` field contains:
///  - All non-generic items (with generic call sites rewritten to specialised
///    names).
///  - Specialised (non-generic) copies of every reachable generic function
///    instantiation, appended at the end of the item list.
///  - Generic IFunc items are *removed* from the output (they have been
///    expanded into one or more specialisations).
///
/// If no same-package generic functions are found, the input file is returned
/// unchanged.
pub func monoFile(file: in SourceFile): MonoResult {
  val emptyImports: List[FunctionDecl] = newList()
  monoFileWithImports(file, emptyImports)
}

/// Monomorphise generics in `file`, treating `importedGenDecls` as if they
/// were declared in the same compilation unit.  Soundness is the caller's
/// responsibility: the imported function's body must reference only items
/// the user's compilation unit can resolve.  Used by the MSIL / JVM bridges
/// once Band 6 (`Lyric.RestoredPackages`) is wired through.
pub func monoFileWithImports(file: in SourceFile, importedGenDecls: in List[FunctionDecl]): MonoResult {
  val emptyIfaces: List[InterfaceDecl] = newList()
  monoFileWithImportsAndIfaces(file, importedGenDecls, emptyIfaces)
}

/// As `monoFileWithImports`, but also takes the interface decls visible to
/// `file` (same-package interfaces are collected from the file itself;
/// `importedIfaceDecls` carries cross-package ones).  These let the inferer
/// resolve a method-call return type (`recv.method(...)`) on an
/// interface-typed receiver, which is what lets a generic predicate over the
/// method's result — e.g. `isOk(bucket.exists(...))` — specialise instead of
/// staying type-erased (#3813).
pub func monoFileWithImportsAndIfaces(
  file: in SourceFile,
  importedGenDecls: in List[FunctionDecl],
  importedIfaceDecls: in List[InterfaceDecl],
): MonoResult {
  val emptyRecs: List[RecordDecl] = newList()
  monoFileWithImportsAndTypeDecls(file, importedGenDecls, importedIfaceDecls, emptyRecs)
}

/// As `monoFileWithImportsAndIfaces`, but also takes cross-package *record*
/// decls.  These let the inferer resolve a field projection (`recv.field`) on
/// a value whose record type is declared in another package, so a generic
/// predicate over that field — e.g. `isSome(page.nextContinuationToken)` where
/// `page: ListResult` is an imported record and `nextContinuationToken:
/// Option[String]` — specialises instead of staying type-erased (#3813
/// follow-up; the lyric-storage `list` pagination case).
pub func monoFileWithImportsAndTypeDecls(
  file: in SourceFile,
  importedGenDecls: in List[FunctionDecl],
  importedIfaceDecls: in List[InterfaceDecl],
  importedRecordDecls: in List[RecordDecl],
): MonoResult {
  monoFileWithLambdaTypes(
    file,
    importedGenDecls,
    importedIfaceDecls,
    importedRecordDecls,
    newMap(),
    newMap(),
    newMap(),
    newMap(),
    newMap(),
    newMap()
  )
}

/// `monoFileWithImportsAndTypeDecls`, with the function type of each
/// desugared function-value lambda in this file (D-progress-963), keyed by
/// `recordCopySiteKey` of its span.  `specSites` holds, for each
/// specialisation a previous run reported in `unsignedSpecs` and the caller
/// re-checked, the conversions the type checker recorded in it (#7842).
pub func monoFileWithLambdaTypes(
  file: in SourceFile,
  importedGenDecls: in List[FunctionDecl],
  importedIfaceDecls: in List[InterfaceDecl],
  importedRecordDecls: in List[RecordDecl],
  lambdaTypes: in Map[String, TypeExpr],
  callResultTypes: in Map[String, TypeExpr],
  genericCallTypeArgSites: in Map[String, GenericCallTypeArgsSite],
  valueGenericCallSites: in Map[String, Map[String, Int]],
  lambdaParamTypeSites: in Map[String, LambdaParamTypesSite],
  specSites: in Map[String, Map[String, ArgConversionSite]],
): MonoResult {
  // ── Phase 1: collect generic function decls ─────────────────────────────
  // #349: also collect every IFunc (generic + non-generic) and every
  // record decl so `inferExprTE` can resolve call returns and field
  // projections through `state.funcDecls` / `state.recordDecls`.
  // Generic methods nested inside interface / impl blocks are walked
  // by `collectIfaceGenerics` / `collectImplGenerics` so default-bodied
  // generic methods also become specialisation candidates.
  val genDecls: Map[String, FunctionDecl] = newMap()
  val funcDecls: Map[String, FunctionDecl] = newMap()
  val recordDecls: Map[String, RecordDecl] = newMap()
  // #3813: interface decls keyed by simple name, for method-return inference.
  val ifaceDecls: Map[String, InterfaceDecl] = newMap()
  // #5841: same-package distinct/range-subtype decls, for the
  // `Type.from`/`Type.tryFrom` static-factory return-type special case.
  val distinctDecls: Map[String, DistinctTypeDecl] = newMap()
  // #6774: same-package union decls, so `indexExprToTypeArgMono` recognises
  // a union name as a legitimate explicit type argument (`f[MyUnion](x)`).
  val unionDecls: Map[String, Bool] = newMap()
  // #6891: same-package extern type decls, so `indexExprToTypeArgMono`
  // recognises an extern type name as a legitimate explicit type argument
  // (`f[JExternClient](x)`) — mirrors `unionDecls` for a different item kind.
  val externTypeDecls: Map[String, Bool] = newMap()
  // Same-file generic functions that Phase 2 will erase from the output —
  // an unrewritten call site to one of these is a dangling reference and
  // must raise M0002 (docs/59 §5.2 B2).  `@externTarget`-kept generics
  // survive Phase 2 and `@axiom` generics are proof-only, so neither is
  // eligible.
  val droppedLocalGenerics: Map[String, Bool] = newMap()
  // Module-level `val`/`var` declared types (annotated only — see
  // `MonoState.moduleValTypes`'s doc comment), for `inferExprTE`'s `EPath`
  // case (#6594).
  val moduleValTypes: Map[String, TypeExpr] = newMap()
  var i = 0
  while i < file.items.count {
    match file.items[i].kind {
      case IVal(decl) -> {
        match decl.ty {
          case Some(te) -> {
            match decl.pattern.kind {
              case PBinding(name, None) -> {
                if not moduleValTypes.containsKey(name) {
                  moduleValTypes.add(name, te)
                }
              }
              case _ -> ()
            }
          }
          case None -> ()
        }
      }
      case IFunc(decl) -> {
        if not funcDecls.containsKey(decl.name) {
          funcDecls.add(decl.name, decl)
        }
        match decl.generics {
          case Some(_) -> {
            if not genDecls.containsKey(decl.name) {
              genDecls.add(decl.name, decl)
            }
            if not annsAxiomOnlyMono(decl.annotations) and not annsKeepGenericExternMono(decl.annotations) {
              if not droppedLocalGenerics.containsKey(decl.name) {
                droppedLocalGenerics.add(decl.name, true)
              }
            }
          }
          case None -> ()
        }
      }
      case IRecord(decl) -> {
        if not recordDecls.containsKey(decl.name) {
          recordDecls.add(decl.name, decl)
        }
      }
      case IExposedRec(decl) -> {
        if not recordDecls.containsKey(decl.name) {
          recordDecls.add(decl.name, decl)
        }
      }
      case IInterface(decl) -> {
        if not ifaceDecls.containsKey(decl.name) {
          ifaceDecls.add(decl.name, decl)
        }
        collectIfaceGenerics(decl, genDecls, funcDecls)
      }
      case IImpl(decl) -> collectImplGenerics(decl, genDecls, funcDecls)
      case IDistinctType(decl) -> {
        if not distinctDecls.containsKey(decl.name) {
          distinctDecls.add(decl.name, decl)
        }
      }
      case IUnion(decl) -> {
        if not unionDecls.containsKey(decl.name) {
          unionDecls.add(decl.name, true)
        }
      }
      // #7162: enum, opaque and protected types are legitimate explicit type
      // arguments too; they share the union whitelist because the lookup only
      // asks "is this simple name a user-declared type".
      case IEnum(decl) -> {
        if not unionDecls.containsKey(decl.name) {
          unionDecls.add(decl.name, true)
        }
      }
      case IOpaque(decl) -> {
        if not unionDecls.containsKey(decl.name) {
          unionDecls.add(decl.name, true)
        }
      }
      case IProtected(decl) -> {
        if not unionDecls.containsKey(decl.name) {
          unionDecls.add(decl.name, true)
        }
      }
      case IExternType(decl) -> {
        if not externTypeDecls.containsKey(decl.name) {
          externTypeDecls.add(decl.name, true)
        }
      }
      case _ -> ()
    }
    i = i + 1
  }

  // Merge imported (cross-package) interface decls.  Same-package wins on
  // name collision, mirroring the imported-generic merge below.
  var ii2 = 0
  while ii2 < importedIfaceDecls.count {
    val idf = importedIfaceDecls[ii2]
    if not ifaceDecls.containsKey(idf.name) {
      ifaceDecls.add(idf.name, idf)
    }
    ii2 = ii2 + 1
  }

  // Merge imported (cross-package) record decls — same-package wins.  Lets
  // `recv.field` projections resolve when `recv`'s record type is declared in
  // another package (#3813 follow-up).
  var ir2 = 0
  while ir2 < importedRecordDecls.count {
    val rdf = importedRecordDecls[ir2]
    if not recordDecls.containsKey(rdf.name) {
      recordDecls.add(rdf.name, rdf)
    }
    ir2 = ir2 + 1
  }

  // Merge imported generic decls (cross-package surface).  Same-package
  // wins on name collision so user-local shadows take precedence.
  //
  // The `genDecls.add` MUST stay inside the `not funcDecls.containsKey`
  // guard: a local function of the same name — generic OR non-generic —
  // shadows the imported generic.  A non-generic local is recorded in
  // `funcDecls` but not `genDecls`, so seeding the import into `genDecls`
  // unconditionally would let the import hijack the local call site and
  // mis-specialise it.  #1855: a user `func tag(o: in Opt): Int` was
  // monomorphised against the stdlib proof generic `tag[T](x: in T): T`
  // (from `Std.Core` via `core_proof.l`), producing a broken identity
  // specialisation `tag__Opt` that the call site then targeted instead of
  // the user's `match`-bearing function.
  // #5843: two distinct cross-package functions sharing a bare name (e.g.
  // `Std.String.toUpper(String): String` and `Std.Char.toUpper(Char): Char`
  // — `pipeAddNonGenericFuncs` collects every stdlib package's `pub func`s
  // into one flat pool regardless of what the compiled file actually
  // imports) previously resolved to whichever decl happened to be collected
  // first — an arbitrary, package-iteration-order artefact, not the
  // signature the type checker actually resolved at any given call site.
  // A generic caller inferring its type argument off the WRONG overload's
  // return type (e.g. `mapOption(opt, { s: String -> toUpper(s) })`
  // specialising against `Char` instead of `String`) mis-specialises into a
  // real closed instantiation the runtime value never had, crashing with an
  // `InvalidCastException`/`InvalidProgramException` at the call site.
  //
  // A prior fix (#5843, superseded here) tracked the first-seen signature
  // per name and, on a genuine conflict, evicted the name from both
  // `funcDecls` and `genDecls` entirely so `inferReturnFromName` safely
  // missed instead of guessing.  That is too blunt for common cross-package
  // code: real programs routinely have several DIFFERENT functions sharing
  // a name (`Std.Directory.delete(String)`, `Storage.delete(bucket, key)`,
  // `Cache.delete(store, key)`) where the call site itself already
  // disambiguates (argument count, argument types) — evicting the name
  // outright threw away that information and pushed the call onto the
  // Object-fallback specialisation path, which does not merely leave the
  // call un-specialised — it CRASHES at runtime
  // (`InvalidProgramException`/non-exhaustive match) against a real generic
  // instantiation the erased `Object`/`Object` arms can never match.  Track
  // every distinct-signature candidate per ambiguous name in
  // `ambiguousFuncOverloads` instead, and resolve each CALL SITE against
  // that table (`resolveAmbiguousOverload`) — only a call site that
  // genuinely can't be resolved (e.g. an untyped argument) still degrades
  // to the Object fallback, same as an unknown callee.  Inference-only
  // union-ctor synths never participate: they are appended last
  // specifically so a real function's entry always wins their name
  // collision (see the comment below), not a queue of equally-weighted
  // "real" candidates.
  val importedFuncSigKeys: Map[String, String] = newMap()
  val ambiguousImportedFuncNames: Map[String, Bool] = newMap()
  val ambiguousFuncOverloads: Map[String, List[FunctionDecl]] = newMap()
  // #8461: same-package functions of one name whose signatures differ, at least
  // one of them generic (`two[T](x)` and `two[T](x, y)`), are an overload set
  // resolved per call site like an imported one.  Without it the first
  // declaration owned the name and a call to any other specialised against the
  // wrong body.
  val localOverloadGroups: Map[String, List[FunctionDecl]] = newMap()
  for lit in file.items {
    match lit.kind {
      case IFunc(lfd) -> if not annsInferenceOnlyMono(lfd.annotations) {
        match mapGet(localOverloadGroups, lfd.name) {
          case Some(grp) -> grp.add(lfd)
          case None -> {
            val grp: List[FunctionDecl] = newList()
            grp.add(lfd)
            localOverloadGroups.add(lfd.name, grp)
          }
        }
      }
      case _ -> ()
    }
  }
  for lname in mapKeys(localOverloadGroups) {
    match mapGet(localOverloadGroups, lname) {
      case Some(grp) -> {
        var anyGeneric = false
        for gd in grp {
          match gd.generics {
            case Some(_) -> {
              anyGeneric = true
            }
            case None -> ()
          }
        }
        if grp.count > 1 and anyGeneric {
          for gd in grp {
            addAmbiguousOverloadCandidate(ambiguousFuncOverloads, gd, funcSigKeyMono(gd))
          }
        }
      }
      case None -> ()
    }
  }
  // #6669: every union-case ctor synth in scope, keyed by bare case name,
  // WITHOUT the first-wins collapse `funcDecls` applies below — lets
  // `bindPatternEnvMono`'s `PConstructor` arm verify a match pattern's case
  // actually belongs to the type being matched instead of trusting whichever
  // same-named case happened to win the `funcDecls` slot.
  val ctorCandidates: Map[String, List[FunctionDecl]] = newMap()
  // Snapshot the names Phase 1 already registered from the SAME package
  // before any imported decl is merged (#5961): a same-package local always
  // shadows every import ("same-package wins on name collision"), so an
  // ambiguity between two IMPORTS of that name is irrelevant to inference
  // (the local is what the type checker resolves at every local call site)
  // — never build an overload table for it, and never let an import
  // overwrite its `funcDecls`/`genDecls` entry.  During the loop,
  // `funcDecls.containsKey` alone can't make this distinction: an earlier
  // iteration may have added an IMPORTED decl under the same name.
  val localFuncNames: Map[String, Bool] = newMap()
  val preImportNames = mapKeys(funcDecls)
  var pin = 0
  while pin < preImportNames.count {
    localFuncNames.add(preImportNames[pin], true)
    pin = pin + 1
  }
  var ig = 0
  while ig < importedGenDecls.count {
    val idecl = importedGenDecls[ig]
    if annsInferenceOnlyMono(idecl.annotations) {
      addCtorCandidateMono(ctorCandidates, idecl)
    }
    if not annsInferenceOnlyMono(idecl.annotations) {
      val sigKey = funcSigKeyMono(idecl)
      match mapGet(importedFuncSigKeys, idecl.name) {
        case None -> importedFuncSigKeys.add(idecl.name, sigKey)
        case Some(prevKey) -> {
          if prevKey != sigKey {
            if not ambiguousImportedFuncNames.containsKey(idecl.name) {
              ambiguousImportedFuncNames.add(idecl.name, true)
            }
            if not localFuncNames.containsKey(idecl.name) {
              // Seed the overload table with the first-seen representative
              // (already sitting in `funcDecls`, added on this name's first
              // iteration below) — `addAmbiguousOverloadCandidate` dedupes
              // by signature, so re-seeding on a 3rd/4th distinct overload
              // is a harmless no-op.
              match mapGet(funcDecls, idecl.name) {
                case Some(firstDecl) -> addAmbiguousOverloadCandidate(ambiguousFuncOverloads, firstDecl, funcSigKeyMono(firstDecl))
                case None -> ()
              }
              addAmbiguousOverloadCandidate(ambiguousFuncOverloads, idecl, sigKey)
            }
          }
        }
      }
    }
    // First-seen representative wins (unconditionally kept, never evicted)
    // so non-inference-precision-critical consumers — `funcDeclArityMatches`'
    // fallback, `ctorSynthOfArg`, `bindingEnvTE`'s non-ctor-call check — see
    // a real function under this name.  Every entry `ambiguousFuncOverloads`
    // ever holds is a non-inference-only real function (inference-only
    // union-ctor synths are excluded above from ambiguity detection
    // entirely), so those consumers' `annsInferenceOnlyMono` checks are
    // correct regardless of which representative they see.
    if not funcDecls.containsKey(idecl.name) {
      funcDecls.add(idecl.name, idecl)
      // Inference-only union-ctor synths (see `annsInferenceOnlyMono`) join
      // the inference surface but must never become specialisation
      // candidates.
      match idecl.generics {
        case Some(_) -> {
          if not genDecls.containsKey(idecl.name) and not annsInferenceOnlyMono(idecl.annotations) {
            genDecls.add(idecl.name, idecl)
          }
        }
        case None -> ()
      }
    }
    // A private non-generic helper a `pub` generic reaches (`Lyric.ContractElaborator.carryPrivateGenerics`)
    // is specialised, once per package, like a generic with no type parameters.
    if isCarriedPlainMono(idecl) and not genDecls.containsKey(idecl.name) {
      genDecls.add(idecl.name, idecl)
      if not funcDecls.containsKey(idecl.name) {
        funcDecls.add(idecl.name, idecl)
      }
    }
    ig = ig + 1
  }

  // Same-file union-case constructors join the inference surface too, so a
  // generic call typed only by a local union's constructor argument
  // (`isSome(MyCase(x = 1))` against a same-file union) infers exactly like
  // the imported-union path above.  Real functions win name collisions (the
  // `containsKey` guard), and none of these enter `genDecls`.
  val localUnionCtors = unionCtorInferenceDecls(file.items)
  var lu = 0
  while lu < localUnionCtors.count {
    val ldecl = localUnionCtors[lu]
    if not funcDecls.containsKey(ldecl.name) {
      funcDecls.add(ldecl.name, ldecl)
    }
    addCtorCandidateMono(ctorCandidates, ldecl)
    lu = lu + 1
  }

  val qualifiedGenNames = buildQualifiedGenNames(file, importedGenDecls, genDecls, funcDecls, localFuncNames)

  // If nothing to monomorphise or desugar, return early.
  if genDecls.count == 0 {
    val emptyRewrites: Map[String, String] = newMap()
    val emptyDiags: List[Diagnostic] = newList()
    return MonoResult(
      file = file,
      rewrites = emptyRewrites,
      diagnostics = emptyDiags,
      unsignedSpecs = newList(),
      structSpecs = newList(),
      foreignSpecs = newList()
    )
  }

  val state = newMonoState(
    moduleValTypes,
    genDecls,
    funcDecls,
    recordDecls,
    ifaceDecls,
    distinctDecls,
    unionDecls,
    externTypeDecls,
    droppedLocalGenerics,
    ambiguousFuncOverloads,
    ctorCandidates,
    qualifiedGenNames,
    newMap()
  )
  seedRootImports(state, file)
  seedOriginImports(state, importedGenDecls)
  for pit in file.items {
    match pit.kind {
      case IProtected(pd) -> if not state.protectedDecls.containsKey(pd.name) { state.protectedDecls.add(pd.name, pd) }
      case _ -> ()
    }
  }
  val ltKeys = mapKeys(lambdaTypes)
  var lti = 0
  while lti < ltKeys.count {
    match mapGet(lambdaTypes, ltKeys[lti]) {
      case Some(lt) -> state.lambdaTypes.add(ltKeys[lti], lt)
      case None -> ()
    }
    lti = lti + 1
  }
  val crKeys = mapKeys(callResultTypes)
  var cri = 0
  while cri < crKeys.count {
    match mapGet(callResultTypes, crKeys[cri]) {
      case Some(ct) -> state.callResultTypes.add(crKeys[cri], ct)
      case None -> ()
    }
    cri = cri + 1
  }
  val gcKeys = mapKeys(genericCallTypeArgSites)
  var gci = 0
  while gci < gcKeys.count {
    match mapGet(genericCallTypeArgSites, gcKeys[gci]) {
      case Some(gs) -> state.genericCallTypeArgSites.add(gcKeys[gci], gs)
      case None -> ()
    }
    gci = gci + 1
  }
  for vk in mapKeys(valueGenericCallSites) {
    match mapGet(valueGenericCallSites, vk) {
      case Some(vs) -> state.valueGenericCallSites.add(vk, vs)
      case None -> ()
    }
  }
  val lpKeys = mapKeys(lambdaParamTypeSites)
  var lpi = 0
  while lpi < lpKeys.count {
    match mapGet(lambdaParamTypeSites, lpKeys[lpi]) {
      case Some(lps) -> if not lps.conflicting { state.lambdaParamTypeSites.add(lpKeys[lpi], lps) }
      case None -> ()
    }
    lpi = lpi + 1
  }
  for sk in mapKeys(specSites) {
    match mapGet(specSites, sk) {
      case Some(sites) -> state.specSites.add(sk, sites)
      case None -> ()
    }
  }

  // ── Phase 2: rewrite non-generic items ──────────────────────────────────
  val rewrittenItems: List[Item] = newList()
  var j = 0
  while j < file.items.count {
    val item = file.items[j]
    match item.kind {
      case IFunc(decl) -> {
        match decl.generics {
          case Some(_) -> {
            // Generic functions are dropped here; specialisations are added below.
            //
            // Exception: a generic `@externTarget` kernel wrapper is kept (with
            // its type parameters erased by codegen's generic-extern path).  A
            // call site reached by the monomorphizer is still rewritten to a
            // concrete copy, but call sites the monomorphizer does NOT walk —
            // e.g. a zero-argument ctor extern (`newConcurrentDict()`) invoked
            // from a module-level `val` initializer — keep calling the generic
            // name, which would resolve to nothing if it were dropped.
            // Proof-only `@axiom` generics (no `@externTarget`) stay dropped —
            // never emitted as runtime code — but a generic-declaring-type
            // extern also carrying `@axiom` (the real, spec-sanctioned
            // per-function FFI boundary pattern, docs/01 §6.5) is real
            // runtime code and must still be kept here like any other
            // `annsKeepGenericExternMono` extern (#6594).
            if annsKeepGenericExternMono(decl.annotations) and not annsAxiomOnlyMono(decl.annotations) {
              rewrittenItems.add(item)
            }
          }
          // Wildcard (not `case None`): a `@derive`-synthesised `None` lowers to a bare null that `isinst` misses — see #1796.
          case _ -> {
            val env = seedEnvFromParams(decl.params)
            val newBody = rewriteFuncBodyWithRet(state, env, decl.body, decl.ret)
            val newDecl = FunctionDecl(
              docComments = decl.docComments,
              annotations = decl.annotations,
              visibility = decl.visibility,
              isAsync = decl.isAsync,
              name = decl.name,
              generics = None,
              params = decl.params,
              ret = decl.ret,
              whereClause = decl.whereClause,
              contracts = decl.contracts,
              body = newBody,
              span = decl.span
            )
            rewrittenItems.add(
              Item(
                docComments = item.docComments,
                annotations = item.annotations,
                visibility = item.visibility,
                kind = IFunc(decl = newDecl),
                span = item.span
              )
            )
          }
        }
      }
      // Impl / interface method bodies are rewritten too — generic call
      // sites inside an `impl` method (e.g. `Ok(mapGet(data.entries, key))`
      // in a `SessionStore` impl) must specialise just like calls in a
      // free function, or the generic return erases to `object` and the
      // consumer `match` panics "match not exhaustive" (#1727).
      case IImpl(decl) -> {
        val newMembers: List[ImplMember] = newList()
        var mi = 0
        while mi < decl.members.count {
          match decl.members[mi] {
            case IMplFunc(fn) -> {
              val env = seedEnvFromParams(fn.params)
              // Seed `self` so `self.field` projections in the method body
              // resolve to the impl target's record fields.  Impl methods
              // declare the receiver as an explicit `self: in Target` param
              // (D037), so seedEnvFromParams may already have bound the name —
              // rebind with the authoritative impl target rather than double-add.
              if env.containsKey("self") {
                env.remove("self")
              }
              env.add("self", decl.target)
              newMembers.add(IMplFunc(fn = rewriteMethodDecl(state, env, fn)))
            }
            case IMplAssoc(a) -> newMembers.add(IMplAssoc(assoc = a))
          }
          mi = mi + 1
        }
        rewrittenItems.add(
          Item(
            docComments = item.docComments,
            annotations = item.annotations,
            visibility = item.visibility,
            kind = IImpl(
              decl = ImplDecl(
                generics = decl.generics,
                iface = decl.iface,
                target = decl.target,
                whereClause = decl.whereClause,
                members = newMembers,
                span = decl.span
              )
            ),
            span = item.span
          )
        )
      }
      // #8271/#8370: a record's in-body methods are function bodies like an
      // `impl`'s; their generic call sites need the same rewriting.
      case IRecord(decl) -> {
        val newMembers: List[RecordMember] = newList()
        state.enclosingRec.add(decl)
        for m in decl.members {
          match m {
            case RMFunc(fn) -> newMembers.add(RMFunc(fn = rewriteMethodDecl(state, seedEnvFromParams(fn.params), fn)))
            case _ -> newMembers.add(m)
          }
        }
        state.enclosingRec.removeAt(state.enclosingRec.count - 1)
        while state.memberSpecs.count > 0 {
          newMembers.add(RMFunc(fn = state.memberSpecs[0]))
          state.memberSpecs.removeAt(0)
        }
        rewrittenItems.add(
          item.copy(
            kind = IRecord(
              decl = RecordDecl(
                name = decl.name,
                generics = decl.generics,
                whereClause = decl.whereClause,
                members = newMembers,
                span = decl.span,
                isForeign = decl.isForeign,
                isRef = decl.isRef
              )
            )
          )
        )
      }
      case IInterface(decl) -> {
        val newMembers: List[InterfaceMember] = newList()
        var mi = 0
        while mi < decl.members.count {
          match decl.members[mi] {
            case IMFunc(fn) -> {
              val env = seedEnvFromParams(fn.params)
              newMembers.add(IMFunc(fn = rewriteMethodDecl(state, env, fn)))
            }
            case IMSig(sig) -> newMembers.add(IMSig(sig = sig))
            case IMAssoc(a) -> newMembers.add(IMAssoc(assoc = a))
          }
          mi = mi + 1
        }
        rewrittenItems.add(
          Item(
            docComments = item.docComments,
            annotations = item.annotations,
            visibility = item.visibility,
            kind = IInterface(
              decl = InterfaceDecl(
                name = decl.name,
                generics = decl.generics,
                whereClause = decl.whereClause,
                members = newMembers,
                span = decl.span
              )
            ),
            span = item.span
          )
        )
      }
      // Protected-type `entry`/`func` bodies specialise their generic calls
      // like any method body, with the protected fields in scope
      // (`mapValues(rows)` in a `func values()`) (D-progress-965).  A generic
      // protected type's members mention its type parameters and are left
      // as they are.
      case IProtected(decl) -> rewrittenItems.add(rewriteProtectedItemMono(state, item, decl))
      // Module-level `val` initializers are function-free bodies too: a
      // generic call in one (`val m: Dict[String, Entry] = newDict[String,
      // Entry]()`) must specialise exactly like a call inside a function
      // body — without this arm the init passed through untouched, its
      // explicit type application never produced a specialisation, and the
      // call site dangled against a generic that phase 2 erases
      // (NoSuchMethodError at class init on the JVM, which emits only
      // specialised copies).
      case IVal(decl) -> {
        val env: Map[String, TypeExpr] = newMap()
        match decl.ty {
          case Some(te) -> trackPatternEnv(env, decl.pattern, te)
          case None -> ()
        }
        rewrittenItems.add(
          Item(
            docComments = item.docComments,
            annotations = item.annotations,
            visibility = item.visibility,
            kind = IVal(
              decl = ValDecl(
                pattern = decl.pattern,
                ty = decl.ty,
                init = rewriteExpr(state, env, decl.init),
                span = decl.span
              )
            ),
            span = item.span
          )
        )
      }
      case _ -> rewrittenItems.add(item)
    }
    j = j + 1
  }

  // ── Phase 3: process worklist (fixpoint over allSpecs) ──────────────────
  // Each iteration picks up the next SpecRequest.  Rewriting the body may
  // add further requests; the while condition re-evaluates count each round.
  //
  // Recursion budget (#349): cap the worklist size so a pathological
  // nested-generic recursion (`f[T] = … g[List[T]] …` that always
  // adds a deeper specialisation) terminates with a clear M0003 error
  // (formerly a compiler panic) instead of OOM'ing the compiler.
  // 10_000 specialisations is well beyond any reasonable program; real
  // codebases land in the low hundreds.
  val finalSpecDecls: List[FunctionDecl] = newList()
  val specBudget = 10000

  var wi = 0
  while wi < state.allSpecs.count {
    if wi >= specBudget {
      val overReq = state.allSpecs[wi]
      state.diags.add(
        errorDiagnostic(
          "M0003",
          "monomorphisation budget exhausted (" + toString(specBudget) +
            " specialisations) while expanding generic function '" +
            extractBaseName(overReq.specName) +
            "' — a generic most likely recurses with an unbounded type-argument shape (e.g. `f[T]` instantiating `f[List[T]]`); refactor the recursion to stop instantiating with strictly larger types",
          overReq.callSpan
        )
      )
      // Stop expanding; the error diagnostic aborts the build in every
      // bridge, so the truncated specialisation list is never emitted.
      break
    }
    val req = state.allSpecs[wi]
    // The baseDecl already has type-var and value-var substitution applied
    // to its params/ret.  Substitute value-generic Expr references inside
    // the body too (e.g. `for i in 0..N` → `for i in 0..3`), then walk
    // for nested generic calls.
    val substitutedBody = substValueInBody(req.valueSubst, req.baseDecl.body)
    val env = seedEnvFromParams(req.baseDecl.params)
    val specOrigin = originPkgOf(req.baseDecl.annotations)
    // Another package's generic is lowered only when its specialisation is
    // checked again, so one whose signature holds a buffer (D185) is.
    val foreignBufferSpec = specOrigin.length > 0 and declMentionsBufferMono(req.baseDecl)
    // `+`, `-` and `*` on a parameter bound to an overflow-checked integer type
    // are checked only on the specialised body (D163, #8532); the standard
    // library always wraps, so its generics are left as they are.
    val overflowSpec = req.opOverflow and specOrigin != "Std" and not Str.startsWith(specOrigin, "Std.")
    val unsignedSpec = substMentionsUnsignedMono(req.subst) or substMentionsArrayMono(req.subst) or
      req.valueSubst.count > 0 or
      foreignBufferSpec or
      overflowSpec
    val structSpec = not unsignedSpec and substMentionsStructuredMono(req.subst)
    val charSpec = substMentionsCharMono(req.subst)
    if unsignedSpec or structSpec or charSpec or specOrigin.length > 0 {
      val specReq = UnsignedSpecRequest(
        specName = req.specName,
        originPkg = specOrigin,
        specDecl = FunctionDecl(
          docComments = req.baseDecl.docComments,
          annotations = req.baseDecl.annotations,
          visibility = req.baseDecl.visibility,
          isAsync = req.baseDecl.isAsync,
          name = req.baseDecl.name,
          generics = None,
          params = req.baseDecl.params,
          ret = req.baseDecl.ret,
          whereClause = None,
          contracts = req.baseDecl.contracts,
          body = substitutedBody,
          span = req.baseDecl.span
        ),
        subst = req.subst,
        valueSubst = req.valueSubst,
        callSpan = req.callSpan,
        opBound = req.opBound
      )
      if unsignedSpec {
        state.unsignedSpecs.add(specReq)
      }
      if structSpec {
        state.structSpecs.add(specReq)
      }
      if charSpec {
        state.charSpecs.add(specReq)
      }
      if specOrigin.length > 0 {
        state.foreignSpecs.add(specReq)
      }
    }
    state.originScope.add(specOrigin)
    state.activeSpecSites.add(
      match mapGet(state.specSites, req.specName) { case Some(sites) -> copySitesMono(sites); case None -> newMap() }
    )
    // The expected types this body records are keyed by source spans, which every specialisation of the generic shares: they are this
    // specialisation's alone, so they go once it is rewritten (`dialogButton` in `dialogView[Edit.Msg]` took `dialogView[List.Msg]`'s
    // type).  Only the keys the rewrite added are visited.
    val expectedStart = state.expectedKeys.count
    val newBody = rewriteFuncBodyWithRet(state, env, substitutedBody, req.baseDecl.ret)
    while state.expectedKeys.count > expectedStart {
      state.expectedAt.remove(state.expectedKeys[state.expectedKeys.count - 1])
      state.expectedKeys.removeAt(state.expectedKeys.count - 1)
    }
    state.activeSpecSites.removeAt(state.activeSpecSites.count - 1)
    state.originScope.removeAt(state.originScope.count - 1)
    val finalDecl = FunctionDecl(
      docComments = req.baseDecl.docComments,
      annotations = req.baseDecl.annotations,
      visibility = req.baseDecl.visibility,
      isAsync = req.baseDecl.isAsync,
      name = req.baseDecl.name,
      generics = None,
      params = req.baseDecl.params,
      ret = req.baseDecl.ret,
      whereClause = None,
      contracts = req.baseDecl.contracts,
      body = newBody,
      span = req.baseDecl.span
    )
    finalSpecDecls.add(finalDecl)
    wi = wi + 1
  }

  // ── Phase 4: build output SourceFile ────────────────────────────────────
  val allItems: List[Item] = newList()

  // Non-generic items (rewritten call sites)
  var ri = 0
  while ri < rewrittenItems.count {
    allItems.add(rewrittenItems[ri])
    ri = ri + 1
  }

  // Specialised function items (each gets a fresh empty doc/ann list)
  var si = 0
  while si < finalSpecDecls.count {
    val sd = finalSpecDecls[si]
    val specDocs: List[DocComment] = newList()
    val specAnns: List[Annotation] = newList()
    allItems.add(
      Item(docComments = specDocs, annotations = specAnns, visibility = None, kind = IFunc(decl = sd), span = sd.span)
    )
    si = si + 1
  }

  // Build rewrites map (generic name → last specialised name emitted).
  val rewrites: Map[String, String] = newMap()
  var wj = 0
  while wj < state.allSpecs.count {
    val req = state.allSpecs[wj]
    val baseName = extractBaseName(req.specName)
    if rewrites.containsKey(baseName) {
      // Multiple specialisations: just record the last one (best-effort).
    } else {
      rewrites.add(baseName, req.specName)
    }
    wj = wj + 1
  }

  val newFile = SourceFile(
    moduleDoc = file.moduleDoc,
    files = file.files,
    fileAnnotations = file.fileAnnotations,
    packageDecl = file.packageDecl,
    imports = file.imports,
    items = allItems,
    span = file.span
  )

  MonoResult(
    file = newFile,
    rewrites = rewrites,
    diagnostics = state.diags,
    unsignedSpecs = state.unsignedSpecs,
    structSpecs = state.structSpecs,
    charSpecs = state.charSpecs,
    foreignSpecs = state.foreignSpecs
  )
}

// Extract the base function name from a mangled specialisation name.
// e.g. "mapFoo__Int__String" → "mapFoo"
func extractBaseName(specName: in String): String {
  // Skip leading underscore runs (e.g. `__lyric_helper`) so we don't
  // truncate the base name to empty when the source name itself begins
  // with `__`.  The monomorphizer appends `__<TyArg>__<TyArg>` to
  // specialised names, so a real specialisation marker must appear
  // after at least one non-underscore character.
  var start = 0
  while start < specName.length and specName[start] == '_' {
    start = start + 1
  }
  var i = start
  while i + 1 < specName.length {
    if specName[i] == '_' and specName[i + 1] == '_' {
      return Str.substring(specName, 0, i)
    }
    i = i + 1
  }
  specName
}

// ─────────────────────────────────────────────────────────────────────────────
// Unsigned operands of specialised bodies (#7812, #7842)
// ─────────────────────────────────────────────────────────────────────────────
// The type checker spells every `UInt`/`ULong` operand whose lowering depends
// on signedness as the identity `.toUInt()`/`.toULong()` (see
// `recordUnsignedOperand` in `Lyric.TypeChecker`).  A generic body is checked
// once, over its type parameters, so an operand typed `T` is known to be
// unsigned only in a specialisation that binds `T` to `UInt`/`ULong`.  Such a
// specialisation is reported in `MonoResult.unsignedSpecs`;
// `Lyric.Pipeline` type-checks it and passes the conversions back in.
// True when a type argument of `subst` mentions `UInt` or `ULong`.
func substMentionsUnsignedMono(subst: in Map[String, TypeExpr]): Bool {
  for k in mapKeys(subst) {
    match mapGet(subst, k) {
      case Some(te) -> if teMentionsUnsignedMono(te) { return true }
      case None -> ()
    }
  }
  false
}

// True when a type argument of `subst` mentions `Char` (#9089).
func substMentionsCharMono(subst: in Map[String, TypeExpr]): Bool {
  for k in mapKeys(subst) {
    match mapGet(subst, k) {
      case Some(te) -> if teMentionsCharMono(te) { return true }
      case None -> ()
    }
  }
  false
}

func isCharPathMono(p: in ModulePath): Bool {
  p.segments.count == 1 and p.segments[0] == "Char"
}

func teMentionsCharMono(te: in TypeExpr): Bool {
  match te.kind {
    case TRef(p) -> isCharPathMono(p)
    case TRefined(p, _) -> isCharPathMono(p)
    case TParen(inner) -> teMentionsCharMono(inner)
    case TGenericApp(_, args) -> {
      for a in args {
        match a {
          case TAType(ate) -> if teMentionsCharMono(ate) { return true }
          case TAValue(_) -> ()
        }
      }
      false
    }
    case TTuple(elems) -> {
      for el in elems {
        if teMentionsCharMono(el) {
          return true
        }
      }
      false
    }
    case TSlice(elem) -> teMentionsCharMono(elem)
    case TArray(_, elem) -> teMentionsCharMono(elem)
    case TFunction(ps, r) -> {
      for pte in ps {
        if teMentionsCharMono(pte) {
          return true
        }
      }
      teMentionsCharMono(r)
    }
    case _ -> false
  }
}

// True when a type argument of `subst` mentions `array[N, T]`: such a
// specialisation is re-checked too, so the array operations on its operands
// of type `T` are lowered (D167).
func substMentionsArrayMono(subst: in Map[String, TypeExpr]): Bool {
  for k in mapKeys(subst) {
    match mapGet(subst, k) {
      case Some(te) -> if teMentionsArrayMono(te) { return true }
      case None -> ()
    }
  }
  false
}

// True when `decl` bounds a type parameter by an operator marker and `subst`
// binds that parameter to a type that is not a scalar primitive (#7996,
// #8017).  A scalar primitive needs no lowering: the operator is the
// primitive's own.
func operatorBoundToStructured(decl: in FunctionDecl, subst: in Map[String, TypeExpr]): Bool {
  match decl.whereClause {
    case None -> false
    case Some(wc) -> {
      for bound in wc.bounds {
        match mapGet(subst, bound.name) {
          case Some(te) -> if teMentionsStructuredMono(te) {
            for cref in bound.constraints {
              if cref.head.segments.count == 1 and isOperatorMarker(cref.head.segments[0]) {
                return true
              }
            }
          }
          case None -> ()
        }
      }
      false
    }
  }
}

// True when `decl` bounds a type parameter by `Add`, `Sub` or `Mul` and
// `subst` binds it to `Int`, `Long`, `UInt`, `ULong` or `Byte`: the operators
// the bound allows are overflow-checked (D163) at that type, which the
// generic body, checked over the parameter, could not record (#8532).
func operatorBoundToOverflowScalar(decl: in FunctionDecl, subst: in Map[String, TypeExpr]): Bool {
  match decl.whereClause {
    case None -> false
    case Some(wc) -> {
      for bound in wc.bounds {
        match mapGet(subst, bound.name) {
          case Some(te) -> if isOverflowScalarTypeExpr(te) {
            for cref in bound.constraints {
              if cref.head.segments.count == 1 {
                val m = cref.head.segments[0]
                if m == "Add" or m == "Sub" or m == "Mul" {
                  return true
                }
              }
            }
          }
          case None -> ()
        }
      }
      false
    }
  }
}

// Type aliases are already resolved to their targets before monomorphisation
// (`bounded_generic_ops_self_test.l` pins an alias of `Int` and of `Long`), so
// the bare primitive names are the only spelling that reaches here.
func isOverflowScalarTypeExpr(te: in TypeExpr): Bool {
  match te.kind {
    case TRef(p) -> if p.segments.count == 1 {
      val n = p.segments[0]
      n == "Int" or n == "Long" or n == "UInt" or n == "ULong" or n == "Byte"
    } else {
      false
    }
    case _ -> false
  }
}

// Keep in sync with the checker's `operatorMarker` (typechecker_exprs.l) and
// `isBuiltinMarkerName` (contract_meta.l); the packages cannot share a helper.
pub func isOperatorMarker(name: in String): Bool {
  name == "Add" or name == "Sub" or name == "Mul" or name == "Div" or name == "Mod" or name == "Compare"
}

// True when a type argument of `subst` is or holds a named type other than a
// scalar, or a tuple: `==` on it may compare by structure (D172).
func substMentionsStructuredMono(subst: in Map[String, TypeExpr]): Bool {
  for k in mapKeys(subst) {
    match mapGet(subst, k) {
      case Some(te) -> if teMentionsStructuredMono(te) { return true }
      case None -> ()
    }
  }
  false
}

func teMentionsStructuredMono(te: in TypeExpr): Bool {
  match te.kind {
    case TRef(p) -> not isScalarPathMono(p)
    case TRefined(p, _) -> not isScalarPathMono(p)
    case TParen(inner) -> teMentionsStructuredMono(inner)
    case TGenericApp(_, _) -> true
    case TTuple(_) -> true
    case TArray(_, _) -> true
    case _ -> false
  }
}

func isScalarPathMono(p: in ModulePath): Bool {
  if p.segments.count != 1 {
    return false
  }
  val n = p.segments[0]
  n == "Int" or n == "Long" or n == "UInt" or n == "ULong" or n == "Nat" or n == "Byte" or n == "Bool" or n == "Char" or
    n == "String" or
    n == "Float" or
    n == "Double" or
    n == "Unit"
}

// True when a parameter or the result of `fd` is or holds a `buffer[T]`.
func declMentionsBufferMono(fd: in FunctionDecl): Bool {
  for p in fd.params {
    if teMentionsBufferMono(p.ty) {
      return true
    }
  }
  match fd.ret {
    case Some(rt) -> teMentionsBufferMono(rt)
    case None -> false
  }
}

func teMentionsBufferMono(te: in TypeExpr): Bool {
  match te.kind {
    case TParen(inner) -> teMentionsBufferMono(inner)
    case TGenericApp(head, args) -> {
      if head.segments.count == 1 and head.segments[0] == "buffer" and args.count == 1 {
        return true
      }
      for a in args {
        match a {
          case TAType(ate) -> if teMentionsBufferMono(ate) { return true }
          case TAValue(_) -> ()
        }
      }
      false
    }
    case TTuple(elems) -> {
      for el in elems {
        if teMentionsBufferMono(el) {
          return true
        }
      }
      false
    }
    case TSlice(elem) -> teMentionsBufferMono(elem)
    case TArray(_, elem) -> teMentionsBufferMono(elem)
    case TNullable(inner) -> teMentionsBufferMono(inner)
    case TFunction(ps, r) -> {
      for pte in ps {
        if teMentionsBufferMono(pte) {
          return true
        }
      }
      teMentionsBufferMono(r)
    }
    case _ -> false
  }
}

func teMentionsArrayMono(te: in TypeExpr): Bool {
  match te.kind {
    case TArray(_, _) -> true
    case TParen(inner) -> teMentionsArrayMono(inner)
    case TGenericApp(head, args) -> {
      // A `buffer[T]` (D185) is lowered with the array sites, so a generic that
      // mentions one is checked again per specialisation like an array's.
      if head.segments.count == 1 and head.segments[0] == "buffer" and args.count == 1 {
        return true
      }
      for a in args {
        match a {
          case TAType(ate) -> if teMentionsArrayMono(ate) { return true }
          case TAValue(_) -> ()
        }
      }
      false
    }
    case TTuple(elems) -> {
      for el in elems {
        if teMentionsArrayMono(el) {
          return true
        }
      }
      false
    }
    case TSlice(elem) -> teMentionsArrayMono(elem)
    case TNullable(inner) -> teMentionsArrayMono(inner)
    case TFunction(ps, r) -> {
      for pte in ps {
        if teMentionsArrayMono(pte) {
          return true
        }
      }
      teMentionsArrayMono(r)
    }
    case _ -> false
  }
}

pub func teMentionsUnsignedMono(te: in TypeExpr): Bool {
  match te.kind {
    case TRef(p) -> isUnsignedPathMono(p)
    case TRefined(p, _) -> isUnsignedPathMono(p)
    case TParen(inner) -> teMentionsUnsignedMono(inner)
    case TGenericApp(head, args) -> {
      if isUnsignedPathMono(head) {
        return true
      }
      for a in args {
        match a {
          case TAType(ate) -> if teMentionsUnsignedMono(ate) { return true }
          case TAValue(_) -> ()
        }
      }
      false
    }
    case TTuple(elems) -> {
      for el in elems {
        if teMentionsUnsignedMono(el) {
          return true
        }
      }
      false
    }
    case TSlice(elem) -> teMentionsUnsignedMono(elem)
    case TArray(_, elem) -> teMentionsUnsignedMono(elem)
    case TFunction(ps, r) -> {
      for pte in ps {
        if teMentionsUnsignedMono(pte) {
          return true
        }
      }
      teMentionsUnsignedMono(r)
    }
    case _ -> false
  }
}

func isUnsignedPathMono(p: in ModulePath): Bool {
  if p.segments.count == 0 {
    return false
  }
  val last = p.segments[p.segments.count - 1]
  last == "UInt" or last == "ULong"
}
