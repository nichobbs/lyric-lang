//! llvm/codegen.l — Lyric.LlvmCodegen: AST → LLVM IR lowering (Phase N1).
//!
//! Walks parsed + middle-ended `SourceFile`s and produces an `NPackage`
//! for `Lyric.LlvmLowering.lowerPackage`.  Phase N1 scope (scalar codegen,
//! docs/native-plan/08-work-items.md):
//!
//!   * Int/Long/Float/Bool/Char/Byte scalars, String references.
//!   * Arithmetic, comparison, short-circuit `and`/`or`, `not`,
//!     bitwise `.and/.or/.xor/.shl/.shr`, checked integer division.
//!   * `val`/`var` locals (alloca-based; LLVM's mem2reg promotes),
//!     assignment (plain + compound), if/else (statement and
//!     expression), `while`, `break`/`continue`, blocks, `return`.
//!   * Function definitions and cross-package static calls (positional
//!     and named arguments; overloads disambiguated by arity).
//!   * String literals (static `LyricString` globals), concatenation,
//!     equality/ordering, `.length`, `.substring`, interpolation, and
//!     `.toString()` on every scalar.
//!   * `extern func` C-ABI declarations and calls (D-N-007).
//!   * `panic(msg)` / `assert(cond)` via `lyric_panic_msg`.
//!   * `func main(): Int | Unit` entry-point synthesis (C `main`).
//!
//! Style constraint: value-position if/else whose other branch panics is
//! written in return style throughout this file — the self-hosted MSIL
//! emitter miscompiles that shape (ilverify ReturnMissing/StackUnderflow,
//! #4625); `typeExprToNType`, `lowerExpr`'s EPath arm, and
//! `assignTargetName` hit it before the rewrite.
//!
//! Phase N2 (records, unions, enums, distinct types, pattern matching,
//! ARC insertion) lowers here too:
//!
//!   * Records: `{ i32 rc, i32 weak, i8* dtor, fields... }` heap structs with
//!     synthesised destructors (Rule 7) and inline construction
//!     (Rules 1/2).  Methods in record bodies lower as package
//!     functions with the explicit `self` receiver (D037), resolved
//!     via UFCS.
//!   * Unions: `{ header, i32 disc, i32 pad, [W x i64] payload }` with
//!     per-case payload structs; `match` lowers to discriminant tests
//!     with payload-field bindings, literal/range/string tests,
//!     guards, and a non-exhaustive panic backstop.
//!   * ARC: value-provenance bookkeeping — constructors and
//!     ref-returning calls yield OWNED temps (Rule 6) released at
//!     region end unless transferred to a binding (Rule 4), a heap
//!     store (Rules 2/3), or a return; borrows retain on binding;
//!     scope stacks release locals on block exit, `return`, `break`,
//!     and `continue`.  `in` params are borrows (Rule 5).
//!
//! Later slices lower here too: closures with by-value ARC captures
//! and synthesised capture-releasing destructors (N2.6),
//! `NativeWeak[T]` with `upgrade(): Option[T]` (N2.5), generic
//! records/unions/functions via lazy per-type-argument-tuple
//! instantiation (N3.1), tuples as synthesised `__tuple<...>` records
//! (N3.3), the `nativeAddrOf` builtin (N4.2), `List[T]` / `Map[K, V]`
//! on the lyric-rt kernels with `for` over lists (N5.8), Unit-typed
//! union/record payload fields (`Result[Unit, E]`), and diverging
//! (`panic`) branches in value-position `if`/`match` (N5.9).
//!
//! Not yet lowered (each panics with a construct-naming message, per
//! the MSIL/JVM backend convention for backend gaps): interfaces and
//! protected types (rest of N3), function references (`&f`),
//! module-level `val`, list literals, async (Phase 2).  `slice[T]`
//! shares the RC'd list representation (D-N-015).
package Lyric.LlvmCodegen

import Std.Core
import Std.Collections
import Std.String as Str
import Std.Parse as Parse
import Std.Encoding as Encoding
import Std.Console as Console
import Lyric.Lexer
import Lyric.Parser
import Lyric.LlvmTypes
import Lyric.LlvmIr
import Lyric.LlvmTir as LlvmTir
import Lyric.Tir as Tir
import Lyric.Tir.Mono as TirMono
import Lyric.SelfFields as SelfFields
import Lyric.Resolve as Resolve
import Lyric.TypeChecker
import Lyric.Tir.Build as TirBuild

// ─────────────────────────────────────────────────────────────────────────────
// §1. Codegen inputs and cross-package call registry.
// ─────────────────────────────────────────────────────────────────────────────
/// One package's contribution to the native module.  `fns` are the
/// function bodies to lower (the bridge pre-filters to the reachable
/// set for bundled stdlib packages); `externs` are the reachable
/// `extern func` declarations.
/// An `extern func` marked `@wasmImport("module")` (docs/35 W3 slice 3): on a
/// `--shape module` build its symbol becomes a wasm import named `symbol` from
/// `module`, satisfied by the JS the host passes to `instantiate`.
pub record WasmImportDecl {
  symbol: String
  module: String
  /// Why the `@wasmImport` annotation is unusable, or "" when it is well formed.
  problem: String
  /// `@wasmImport("module", promise)`: the host function may return a Promise,
  /// and a call suspends the calling task until it settles (docs/35 section 11).
  /// With an empty `module` the symbol is instead a C function that returns the
  /// pending host task (a component's async-lowered host import, D184).
  isPromise: Bool
}

pub record CodegenUnit {
  pkgName: String
  fns: List[FunctionDecl]
  externs: List[ExternFuncDecl]
  // Libraries the reachable externs name with `@library("name")` (D158),
  // linked as `-l<name>`; "c" is the C library the link already has.
  nativeLibs: List[String]
  /// The reachable externs marked `@wasmImport` (see `WasmImportDecl`).
  wasmImports: List[WasmImportDecl]
  // Type declarations register unfiltered (layouts are cheap and other
  // packages' signatures may reference them); generic declarations are
  // skipped at registration and panic only when actually used.
  records: List[RecordDecl]
  // Names of the `records` that were declared `opaque type`: they keep the
  // heap form (docs/67 §4.2) even when every field is by-value.
  opaqueNames: List[String]
  // Names of the `records` that compare field by field (no `var` field, or
  // `@derive(Equals)`): a heap one gets a synthesised equality function, so
  // a union payload or array element compares it by structure (D172).
  eqByFields: List[String]
  unions: List[UnionDecl]
  enums: List[EnumDecl]
  distincts: List[DistinctTypeDecl]
  // Interface declarations and `impl I for T` blocks (N3.2).  Interfaces
  // synthesise a per-interface vtable struct + heap-boxed fat-pointer type;
  // impls synthesise a vtable constant and contribute their methods as
  // self-receiving functions (collected into `fns` by `collectImplMethods`).
  interfaces: List[InterfaceDecl]
  impls: List[ImplDecl]
  // Protected types (N3.4): a record-shaped heap object with a trailing
  // runtime-sized mutex buffer (D-N-017).  Entries/funcs contribute a
  // desugared inner body (collected into `fns` by `collectProtectedMethods`)
  // plus a codegen-synthesised lock/unlock wrapper (`registerProtectedMethods`).
  protecteds: List[ProtectedTypeDecl]
  // Module-level `val` / `const` bindings (#5977 part 2). Native has no
  // static-global storage yet, so a reference to a module-level binding is
  // resolved by inlining its initializer at the use site — supported only for
  // a literal initializer (which is exactly what `@build_const` produces). A
  // non-literal initializer is collected too, so `loadLocal` can surface a
  // clean diagnostic instead of an "unknown name" one.
  moduleVals: List[ModuleValDef]
  // Whether this package's own source file has `import Std.String` in
  // scope (#6588 review follow-up, #6752) — see `Ctx.pkgImportsStdString`.
  importsStdString: Bool
  // The packages this unit's source file imports (dotted paths), for resolving
  // a bare function name that several packages declare to the one the caller
  // imports (`bareSig`).
  imports: List[String]
  // The packages this unit's source file re-exports whole (`pub use P`,
  // docs/01 §9.3): `Ctx.reexportAlias` is built from them.
  reexports: List[String] = newList()
  // Names of the `protecteds` whose members the bridge did not lower because
  // nothing reachable uses them (a pruned dependency package, #8429): the
  // type itself registers, since a signature or field may still name it, but
  // its lock/unlock wrappers would call member bodies that are not in the
  // bundle.
  deadProtecteds: List[String] = newList()
  // `opaque type` name -> the C symbol its `@nativeDtor("symbol")` names
  // (#6234 part 2): the destructor calls it with the type's first field
  // before releasing the ref-typed fields.
  nativeDtors: Map[String, String] = newMap()
  /// The unit's functions as TIR (docs/70 phase 4a, D520): empty unless the build asked for
  /// the TIR path, otherwise one entry.  A function it lowers replaces the AST lowering;
  /// the others stay on the AST path and are counted in its census.
  tir: List[LlvmTir.TirUnitInput] = newList()
  /// The unit is a prebuilt library read from its interface (docs/76 N-P1): its functions are declared, not
  /// lowered (the archive defines them), and it has no TIR.
  prebuilt: Bool = false
  /// The package's type and `extern func` declarations with every written type resolved (docs/70 §8, #8894): from
  /// `Lyric.Tir.Build` for a package of the build and `Lyric.Iface.typeDeclsOfIface` for a prebuilt one.  Layouts are
  /// built from these; the AST declarations above give names, defaults and annotations.
  typeDecls: List[Tir.TTypeDecl] = newList()
  externFuncDecls: List[Tir.TExternFuncDecl] = newList()
  /// The package's typed functions and `impl` blocks, as written (empty for a prebuilt library).
  typedFuncs: List[Tir.TFnDecl] = newList()
  typedImpls: List[Tir.TImplDecl] = newList()
  /// A prebuilt library's function signatures, module value types and `impl` blocks, from its interface.
  ifaceFuncs: List[Tir.TMemberDecl] = newList()
  ifaceValues: List[NValueType] = newList()
  ifaceImpls: List[NImplSig] = newList()
}

/// A module value and its declared type.
pub record NValueType {
  name: String
  ty: Tir.Ty
}

/// An `impl` block of a prebuilt library: its members are the interface's, at these arguments and this target.
pub record NImplSig {
  target: Tir.Ty
  iface: Int
  ifaceArgs: List[Tir.Ty]
}

/// An interface's typed declaration and its written one, which alone says where `Self` stands.
record NIfaceDecls {
  typed: Tir.TTypeDecl
  written: InterfaceDecl
}

/// A module-level `val`/`const` binding. A literal initializer is inlined at
/// each use site (#5977); any other initializer becomes a static global that a
/// synthesised function (`mvInitFnName`, hoisted by the native bridge before
/// monomorphisation) fills in before `main` runs. `ty` is the declared type when present (a `const` always has one;
/// a `val` may not) — used as the expected type when lowering the initializer.
pub record ModuleValDef {
  name: String
  init: Expr
  ty: Option[TypeExpr]
  // The declaring package: a non-literal initializer's global is keyed by it.
  pkg: String
}

/// Call-registry entry: how a resolvable callee lowers.  `isExternSym`
/// selects between a Lyric function (`irName` = `Pkg.name`, possibly
/// arity-suffixed) and a C symbol from an `extern func`.
record NFuncSig {
  irName: String
  pkg: String
  paramNames: List[String]
  paramTys: List[TypeExpr]
  // Per-parameter mode (N9.6): `out`/`inout` parameters are passed as an
  // address to the caller's storage rather than by value — see
  // `paramArgNType` and `lowerByRefArg`.  Always `PMIn` for extern funcs
  // (no `_kernel_native/` declaration uses `out`/`inout`; enforced in
  // `buildSigs`).
  paramModes: List[ParamMode]
  // Each parameter's default expression, lowered at a call that leaves the
  // parameter out (#7985).  Always `None` for extern funcs and receivers.
  paramDefaults: List[Option[Expr]]
  retTy: Option[TypeExpr]
  isExternSym: Bool
  // Async callee (stage B2): the define returns a LyricTask* (as i8*) and
  // call sites unwrap (or hold the task under `spawn`) — see emitAsyncCall.
  isAsync: Bool
}

/// The result of lowering one expression: its LLVM type and operand.
record NVal {
  ty: NType
  value: NValue
}

/// Registered (non-generic) record type: IR struct name plus the field
/// layout in declaration order.
record NRecInfo {
  irName: String
  fieldNames: List[String]
  fieldTys: List[NType]
  fieldDefaults: List[Option[Expr]]
  // The package that declares the record ("" for a tuple): a field default
  // is written there and is lowered in its scope (`enterDeclaringPkg`).
  declPkg: String = ""
  // docs/67 §4.2: a record with no `var` field whose fields are all by-value
  // lowers to a plain LLVM struct VALUE (no ARC header, no allocation, no
  // destructor); every other record is the shared heap form behind a pointer.
  byValue: Bool
  // A `foreign record`'s callback-typed fields (D193): the field's written type, by
  // field index, so a construction stores the closure's trampoline there.  Empty
  // for every other record.
  fieldCallbackTys: List[Option[TypeExpr]] = newList()
  // The C symbol a `@nativeDtor` opaque type's destructor calls with field 0
  // before releasing the ref-typed fields (#6234 part 2); "" for every other record.
  customDtor: String = ""
}

record NUnionCaseInfo {
  name: String
  fieldNames: List[String]
  fieldTys: List[NType]
}

/// Registered (non-generic) interface (N3.2).  `irName` is the heap-boxed
/// fat-pointer struct name (`__iface.<mangled>`), `vtName` the vtable
/// struct name (`__ifacevt.<mangled>`).  Methods are in IMSig declaration
/// order — the vtable slot index.  `methodParamTys` excludes the implicit
/// `self` receiver (arg 0 at the call site); `methodRetTys` is `NVoid` for
/// a Unit return.  `methodRetIsSelf` (#7585, D-progress-1016) marks a bare-`Self`
/// DECLARED return (erased in `methodRetTys` to `i8*` like every other
/// bare `Self`) so `lowerIfaceDispatch` knows to REBOX the erased result
/// into a fresh interface value — a call through the interface receiver
/// types the whole expression as the interface itself (T0113 receiver
/// substitution), not the erased raw pointer. `methodParamIsSelf` (#7618
/// review follow-up to #7616) is the per-parameter twin of
/// `methodRetIsSelf`: `methodParamIsSelf[m][p]` is true exactly when
/// parameter `p` of method `m` is a bare `Self` (erased in
/// `methodParamTys[m][p]` to `i8*`, same as the return case) — the ONLY
/// fact `lowerIfaceDispatch` may use to unbox an argument to the erased
/// slot (`unboxToSelfSlot`). This is checked EXPLICITLY, never inferred
/// from a parameter's erased type happening to be `i8*` (a real, unrelated
/// `NativePtr[Byte]` parameter erases to the exact same `NType` and must
/// NOT be treated as a `Self` slot).
record NIfaceInfo {
  key: String
  irName: String
  vtName: String
  methodNames: List[String]
  methodParamTys: List[List[NType]]
  methodRetTys: List[NType]
  // `Some(declared result type)` for an `async` method, whose vtable slot
  // returns the task handle (`i8*`, recorded in `methodRetTys`); `None` for a
  // synchronous one.  A call site unwraps the task like any async call.
  methodAsyncElem: List[Option[NType]]
  methodRetIsSelf: List[Bool]
  methodParamIsSelf: List[List[Bool]]
  // True for each `out`/`inout` parameter of a representable type other
  // than a bare `Self` (#8183): its slot in `methodParamTys` is a pointer to
  // the declared type, and a call through the interface passes the
  // argument's place, as a direct call does (`isByRefParam`).
  methodParamByRef: List[List[Bool]]
  // True for each `out`/`inout` bare `Self` parameter.  Its slot keeps the
  // erased `i8*` shape; a call through the interface is rejected (see
  // `lowerIfaceDispatch`), while a direct call of the impl method is not.
  methodParamSelfByRef: List[List[Bool]]
  // Each method's parameter names and defaults, binding a call's named and
  // omitted arguments (#7985).
  methodParamNames: List[List[String]]
  methodParamDefaults: List[List[Option[Expr]]]
  // The vtable slots after the methods' own, one per (method with type parameters, closed type arguments) a
  // call through the interface names (N0007), as `LlvmTir.tirGenericSlotKey`.
  genericSlots: List[String] = newList()
}

/// A vtable whose generic-method slots are filled once the impl methods they name are lowered (N0007).
record PendingGenericVt {
  gname: String
  pkg: String
  recordName: String
  recIr: String
  selfPtrTy: NType
  ifaceName: String
  info: NIfaceInfo
  /// Some(layout) for a by-value implementer: each slot is a thunk reading the record out of the interface value's box.
  byValueRec: Option[NRecInfo] = None
}

/// Registered (non-generic) union type: cases plus the payload area
/// size in 8-byte words (max over the cases' payload struct layouts).
record NUnionInfo {
  irName: String
  cases: List[NUnionCaseInfo]
  payloadWords: Int
  // docs/67 §4.2: a union whose every payload field is by-value is an inline
  // tagged struct VALUE `{ i32 disc, i32 pad, [W x i64] payload }` (no ARC
  // header, no allocation, no destructor); every other union is a heap object.
  inline: Bool
}

/// Resolves a case name to its union and discriminant index.
record NCaseRef {
  unionKey: String
  caseIdx: Int
}

/// Registered distinct type: the underlying representation plus the
/// optional literal range bounds (range subtypes check on construction).
record NDistinctInfo {
  underlying: NType
  hasRange: Bool
  lo: Long
  hi: Long
  /// `[lo, hi]` or `[lo, hi)` as written, for the range-violation message.
  boundsText: String
  /// `Byte`/`UInt`/`ULong`-backed: bounds compare unsigned.
  isUnsigned: Bool
  /// A `Double`/`Float` range: `loF ..= hiF` (or `..<` when `hiExclusive`),
  /// rounded to binary32 for `Float` (D155).
  isFloat: Bool = false
  loF: Double = 0.0
  hiF: Double = 0.0
  hiExclusive: Bool = false
}

/// Reverse metadata for a type instantiation: which generic declaration
/// and argument tuple produced it (drives call-site unification).
record NInstInfo {
  gkey: String
  argTys: List[NType]
}

/// One generic-function instantiation: concrete signature + IR symbol.
record NFnInst {
  irName: String
  paramTys: List[NType]
  retTy: NType
  // Async instance (stage B2): the define returns a LyricTask* — call
  // sites go through emitAsyncCall like non-generic async callees.
  isAsync: Bool
}

/// The call signature behind a closure type (keyed by the closure
/// struct name).
record NClosureSig {
  paramTys: List[NType]
  retTy: NType
}

/// A ref-typed local owned by a lexical scope (released on scope exit).
record NOwnedLocal {
  slot: String
  ty: NType
}

/// An owned ref-typed temporary (rc transferred by a constructor or a
/// call); released at the end of its evaluation region unless
/// transferred to a binding, a heap store, or a return.
record NOwnedTemp {
  value: NValue
  ty: NType
}

/// A `Ctx.varEnumTypes` rebind recorded BEFORE `registerVarEnumType`
/// overwrites `name`'s mapping, so the enclosing scope's mapping can be
/// restored on scope exit (#6994, mirroring MSIL's `ScopeUndoMsil`
/// "enumty" kind / #6595 fix). `priorHint` is `None` when `name` had no
/// mapping before this scope's binding (restore = clear).
record NEnumTypeUndo {
  name: String
  priorHint: Option[String]
}

/// A `Ctx.varSlots`/`Ctx.varTypes` rebind recorded BEFORE `bindLocal`
/// overwrites `name`'s mapping, so an enclosing scope's binding can be
/// restored on scope exit — the general native shadowing gap `varEnumTypes`
/// (above) inherited: `bindLocal` always allocates a fresh slot for a
/// rebind (never reuses an enclosing scope's slot the way MSIL's
/// `allocSlotMsil` does), but never restored the enclosing name->slot/type
/// mapping either, so a nested block's same-named shadow permanently
/// leaked its slot past the block's own exit (mirrors MSIL's D-progress-602
/// / #5191 fix — native never got the equivalent). `priorSlot`/`priorType`
/// are `None` when `name` had no mapping before this scope's binding
/// (restore = clear).
record NBindingUndo {
  name: String
  priorSlot: Option[String]
  priorType: Option[NType]
}

/// Per-module mutable codegen state, threaded through all lowering.
/// Tickers use the singleton-list idiom (`.count` is the next index)
/// shared with `Jvm.Codegen.FuncCtx`.
record Ctx {
  /// Each declared type's symbol id to its package-qualified registry name (`Pkg.Name`).
  typeKeys: Map[Int, String] = newMap()
  /// Each interface by symbol id, and the type of each module value with an initialiser function, or of a prebuilt
  /// library, by `pkg.__lyric_mvinit_name`.
  ifaceDecls: Map[Int, NIfaceDecls] = newMap()
  moduleValueTys: Map[String, Tir.Ty] = newMap()
  mainPkg: String
  // Target pointer width in bytes (ptrBytesForTriple).
  ptrBytes: Int
  /// The target triple, which decides how a by-value record crosses the C
  /// boundary (#8009); empty when the caller named none.
  abiTriple: String = ""
  tmpTicker: List[Int]
  labelTicker: List[Int]
  strTicker: List[Int]
  // Current function state.
  varSlots: Map[String, String]
  varTypes: Map[String, NType]
  // A local/param's declared enum type's bare name, when its type
  // annotation names a known enum (#6969) — enums erase to bare `NI32`
  // at the IR level, indistinguishable from a real `Int`/`Char` by
  // `varTypes` alone, so a match scrutinee needs this SEPARATE hint to
  // scope a bare-case-name pattern test to its own enum instead of any
  // same-named case in the whole bundle. Absent (no entry) means "not
  // known to be a specific enum" — never a `Map.add` duplicate-key
  // panic on rebind, since every write site removes first.
  varEnumTypes: Map[String, String]
  // #6237: `Char` and `Int` both erase to `NI32` with no runtime tag
  // (docs/native-plan/03-type-mapping.md), so `NVal.ty` alone can never
  // distinguish them. Local bindings with an explicit `Char` type
  // annotation (or a `Char`-literal initializer) are recorded here so
  // `.toString()` and `String + Char` concatenation — the two codegen
  // shapes that must actually tell Char and Int apart — can consult the
  // AST at the use site instead of the erased `NVal`. This tracking is the
  // backend's own and covers only what it can see (literals, annotations,
  // one level of binding); the complete answer is the type checker's, which
  // spells every stringified `Char` operand of a native build as the
  // identity `.toChar()` (`recordCharOperand`, #9089), a shape
  // `exprIsCharTyped` reads whatever bound the operand.
  varIsChar: Map[String, Bool]
  // #7891 item 4: the non-generic record fields declared `Char`, keyed
  // `<record irName>.<field>`, so `r.c.toString()` and `"${r.c}"` render the
  // character. Module-wide (every function ctx shares it).
  recFieldChars: Map[String, Bool]
  allocas: List[NInsn]
  loopBreak: List[String]
  loopCont: List[String]
  // Module accumulators.
  globals: List[NGlobalDef]
  sigs: Map[String, NFuncSig]
  // Per-package `import Std.String` gate (#6588 review follow-up, #6752):
  // whether the package's own source file has `import Std.String` in
  // scope, mirroring `Msil.Codegen.pkgImports` / `Jvm.Codegen.importsStdString`.
  // Consulted by `.indexOf`'s scalar-method arm so the import-sensitive
  // `Option[Int]` UFCS form (`Lyric.TypeChecker.stringIndexOfMember`) is
  // never shadowed by the raw `Int`-returning runtime intrinsic.
  pkgImportsStdString: Map[String, Bool]
  pkgImports: Map[String, List[String]]
  // `<facade>.<name>` to `<declaring package>.<name>` for each top-level name
  // a package re-exports with `pub use` (docs/01 §9.3), through any chain of
  // re-exports: `Lib.configFromEnv` where `Lib` has `pub use Lib.Client`
  // (`buildReexportAlias`).  The registries key a declaration by its
  // declaring package only, so a path written through the facade is spelled
  // through this before it is looked up (`canonReexport`).
  reexportAlias: Map[String, String]
  // Package the function being lowered belongs to (self-package call
  // resolution).
  curPkg: List[String]
  // Source name of the function being lowered (singleton list, empty outside
  // one), for a diagnostic that says where an unsupported construct is.
  curFn: List[String]
  // Return type of the function being lowered (singleton list).
  curRet: List[NType]
  // Module-level `val`/`const` bindings by name (#5977 part 2), for use-site
  // inlining (native has no static-global storage yet).
  moduleVals: Map[String, ModuleValDef]
  /// The build compiles each package to its own object, so every symbol is one the signatures name.
  stableNames: Bool
  // The static globals referenced so far, in discovery order: each entry is the
  // IR name of a hoisted initializer function (`mvInitFnName`), its global
  // being `mv.<name>`, with its type in the parallel `mvInitTys`. Shared by
  // every function context, like `globals`.
  mvInits: List[String]
  mvInitTys: List[NType]
  // Heap-type registries (module-wide, shared across functions).
  recordDefs: Map[String, NRecInfo]
  unionDefs: Map[String, NUnionInfo]
  caseRefs: Map[String, NCaseRef]
  enumDefs: Map[String, Int]
  distinctDefs: Map[String, NDistinctInfo]
  // Generic type declarations (N3.1): instantiated on demand per
  // concrete type-argument tuple.  `caseToGenericUnion` maps a case
  // name to its generic union's registry key for constructor-call
  // inference; `genericDeclPkg` records the declaring package.
  genericRecordDefs: Map[String, RecordDecl]
  genericUnionDefs: Map[String, UnionDecl]
  /// Generic interface declarations (#7791): `instantiateGenericIfaceOpt` lays one out per concrete argument tuple.
  genericIfaceDefs: Map[String, InterfaceDecl] = newMap()
  /// The LLVM type of every record, union, enum and distinct type the TIR lowering has laid out in any unit
  /// so far, by symbol: a generic instance in one unit may take a type argument another unit declares.
  tirKnownAll: Map[Int, NType] = newMap()
  /// The functions that exist only on TIR (the synthesised `__lyric_checked_T` construction checkers of the bundled
  /// packages, D856), lowered on demand by `instantiateTirOnlyFn`, by IR name.
  tirOnlyFns: Map[String, Bool] = newMap()
  /// The declarations and DefPath keys of the construction checkers of every unit's TIR package, by symbol: a
  /// call into another unit, or from a function the monomorphised bundle does not list, finds its checker here.
  tirOnlyDecls: Map[Int, Tir.TFnDecl] = newMap()
  tirOnlyKeys: Map[Int, String] = newMap()
  /// The vtable slots of each non-generic interface (by key) that stand for a method with type parameters of its
  /// own at one argument list (N0007), and the vtables waiting to fill them.
  genericIfaceSlots: Map[String, List[String]] = newMap()
  /// The bare-`Self` facts of each interface method's signature, by method symbol (#9551): a generic slot has no layout row.
  ifaceSelfFacts: Map[String, LlvmTir.TirSelfFacts] = newMap()
  pendingGenericVts: List[PendingGenericVt] = newList()
  genericDeclPkg: Map[String, String]
  caseToGenericUnion: Map[String, String]
  // Module accumulators for lazy instantiation: type definitions and
  // synthesised functions (destructors) appended during lowering.
  moduleTypeDefs: List[NTypeDefn]
  moduleFns: List[NFunc]
  // Union equality functions already synthesised (or being synthesised),
  // by union IR name.
  unionEqFns: Map[String, Bool]
  // Heap records that compare field by field (D172), by IR name, and their
  // equality functions already synthesised.
  heapValueRecords: Map[String, Bool]
  recordEqFns: Map[String, Bool]
  // Generic functions (N3.1): declarations by call key, instantiation
  // cache, and reverse instantiation metadata for unification.
  genericFnDefs: Map[String, FunctionDecl]
  genericFnPkg: Map[String, String]
  fnInstCache: Map[String, NFnInst]
  instMeta: Map[String, NInstInfo]
  // One-shot expected type for the call `lowerExprExpecting` is about to
  // lower (0 or 1 element). `lowerCallEx` takes it on entry, before any
  // argument is lowered, so only that call's own generic instantiation can
  // use it to bind type parameters that appear only in its return type (#7413).
  pendingCallRetWant: List[NType]
  // Per-function type-parameter environment (set when lowering a
  // generic function instantiation; consulted by typeToN).
  fnTyEnvNames: List[String]
  fnTyEnvTys: List[NType]
  // Closure signatures by closure-struct name (N2.6).
  closureSigs: Map[String, NClosureSig]
  // Callback trampolines by raw C-callback signature (N4.5): the ccc
  // wrapper synthesised when a Lyric closure is passed to an extern
  // func parameter of function type.
  trampolines: Map[String, String]
  // NativeWeak target types by weak-struct name (N2.5).
  weakTargets: Map[String, NType]
  // Collection instantiations (N5.8): element type by list-struct name;
  // key / value types by map-struct name.  All share the fixed
  // LyricList / LyricMap C layouts — the per-instantiation struct name
  // only preserves the Lyric-level element typing for method lowering.
  listElems: Map[String, NType]
  // `buffer[T]` instantiations already given a struct definition, by struct name
  // (D185); the element type is read back from the struct's own last field.
  bufferElems: Map[String, NType]
  mapKeyTys: Map[String, NType]
  mapValTys: Map[String, NType]
  // Interface registries (N3.2), module-wide.  `ifaceInfos` maps both the
  // qualified (`Pkg.Name`) and bare (`Name`) interface name to its
  // NIfaceInfo; `ifaceVtables` maps `<recordIrName>|<ifaceKey>` to the
  // emitted vtable-constant global name, resolved at upcast sites.
  // `ifaceBareNameOwners` maps a bare interface name to the qualified name
  // that currently owns it in `ifaceInfos`, so `registerIfaceInfo` (#4900)
  // can detect two different in-scope interfaces sharing a bare name
  // (reachable via a multi-package `--target native` build, #6809) and fail
  // loudly instead of silently letting the second registration win.
  ifaceInfos: Map[String, NIfaceInfo]
  ifaceBareNameOwners: Map[String, String]
  ifaceVtables: Map[String, String]
  // Direct-receiver impl-method resolution (#7600, review follow-up
  // #7627). Maps the receiver's PACKAGE-QUALIFIED
  // `<pkg>.<Record>.<methodName>/<arity>` (matching `tyName` — the same
  // qualification every other `lowerUfcsCall` tier already uses) to the
  // `ctx.sigs` key of the collision-free impl-method symbol
  // (`implMethodName`) a call through the CONCRETE record receiver
  // resolves to. A bare (unqualified) record name would alias two
  // same-named records in different packages of a multi-package native
  // bundle to whichever package's impl happened to register first
  // (#7627). Populated by `registerImplDirectMethods` in the same
  // unit/impl/member order the type checker's own `tbl.impls` builds up
  // (`methodCandidatesFor`), so the first-declared `impl` wins a
  // same-named-method tie the same way the checker's first-match
  // selection does. A record's own-body method can never collide with an
  // impl method of the same name any more — the type checker rejects
  // that shape as T0139 (#7626) — so this map holds impl methods only,
  // and this has to run BEFORE the bare `curPkg + "." + name` lookup in
  // `lowerUfcsCall`: that lookup matches ANY same-arity function in the
  // current package regardless of its receiver type (it does not verify
  // the match is actually a method of THIS record), so an unrelated free
  // function sharing the impl method's bare name and arity would
  // otherwise shadow it.
  implDirectMethods: Map[String, String]
  // The member of each non-generic `impl` of every package, keyed `<type symbol>|<interface symbol>|<method>`
  // (`LlvmTir.TirLowerEnv.implDirect`); an `impl` of a dependency's type lives in the dependency's TIR.
  implDirectMembers: Map[String, Int]
  // Protected-type record irNames (N3.4): marks which `recordDefs` entries
  // are protected types (a trailing `__mutex: i8*` field, construction
  // routes through `lowerProtectedConstructArgs`) rather than plain records.
  protectedRecNames: Map[String, Bool]
  // Package-qualified record names that keep the heap form even when every
  // field is by-value: opaque types and the target of any `impl I for R` (an
  // interface box holds a heap object, docs/67 §4.2; boxing a value record at
  // the upcast is #8010).
  heapOnlyRecs: Map[String, Bool]
  // Package-qualified record name -> the C symbol its `@nativeDtor` names
  // (`CodegenUnit.nativeDtors`, #6234 part 2).
  nativeDtors: Map[String, String]
  // By-value record boxes (`__box<R>`) already defined: a by-value record
  // stored in a List/Map/Task slot lives in a refcounted box.
  byValueBoxes: Map[String, Bool]
  // Per-function: the stack slot already holding a spilled inline-union value,
  // by the SSA name of the value (`pinInlineUnion`), so a match addresses its
  // scrutinee once rather than once per arm.
  inlineAddrs: Map[String, String]
  // ARC state (per function).  `scopeRefs` stacks the ref-typed locals
  // each lexical scope owns; `tempScopes` stacks the owned temporaries
  // of each evaluation region; the depth lists snapshot both stacks at
  // loop entry so break/continue release exactly the loop-inner scopes.
  scopeRefs: List[List[NOwnedLocal]]
  tempScopes: List[List[NOwnedTemp]]
  loopVarDepth: List[Int]
  loopTempDepth: List[Int]
  // Labelled loops currently being lowered (#7349): label -> the loop's index
  // in loopBreak/loopCont/loopVarDepth/loopTempDepth.
  loopLabelIndex: Map[String, Int]
  // `defer` (P2.D1): pending deferred `Block`s per lexical scope, mirroring `scopeRefs` — see D-N-020.
  deferStack: List[List[Block]]
  // `varEnumTypes` scope-undo log, one list per open lexical scope, mirroring
  // `scopeRefs`/`deferStack` (#6994, MSIL analog: `FuncCtx.scopeUndoMsil`'s
  // "enumty" entries / #6595). `registerVarEnumType` pushes an undo entry
  // onto the innermost open scope before it rebinds a name; `popVarScope`
  // replays that scope's entries (innermost binding first) to restore
  // whatever mapping the block's own bindings shadowed.
  enumTypeUndo: List[List[NEnumTypeUndo]]
  // `varSlots`/`varTypes` scope-undo log (general shadowing fix, mirroring
  // MSIL's D-progress-602/#5191, ported to native alongside #6994's
  // `enumTypeUndo` above since the two bugs are otherwise inseparable: a
  // same-named shadow rebinds both maps together, so restoring only the
  // enum hint while the slot/type mapping still leaks left the outer
  // binding reading the inner shadow's storage). Same push/pop shape as
  // `enumTypeUndo`.
  bindingUndo: List[List[NBindingUndo]]
  // Async coroutines (stage B2).  `taskElems` maps `__task<...>` struct
  // names to their element NType (mirrors `listElems`); `curAsyncTask` is
  // a per-function cell holding the SSA name of the current coroutine's
  // LyricTask* (empty = not lowering an async body); `usesAsync` is a
  // module-shared cell marking that coro wrappers/attrs must be emitted.
  taskElems: Map[String, NType]
  curAsyncTask: List[String]
  usesAsync: List[Int]
}

func freshTmp(ctx: in Ctx): String {
  val n = ctx.tmpTicker.count
  ctx.tmpTicker.add(0)
  "t" + n.toString()
}

// ─────────────────────────────────────────────────────────────────────────────
// §2. Type mapping (03-type-mapping.md).
// ─────────────────────────────────────────────────────────────────────────────
/// Every heap object starts with the ARC header `{ i32 rc, i32 weak, i8* dtor }`,
/// mirroring the C `LyricObjectHeader`.  The three fields are named in the LLVM
/// struct (rather than leaving `weak` in LP64 alignment padding) so the layout
/// is identical on every target pointer width, including wasm32 where there is
/// no padding.  A field declared after the header is at GEP index
/// `arcHeaderSlots + k`.
val arcRcSlot: Long = 0i64

val arcDtorSlot: Long = 2i64

val arcHeaderSlots: Int = 3

/// GEP index of the closure's function-pointer slot (the first field after
/// the header) and of its first capture.
val closureFnSlot: Long = 3i64

val closureCaptureBase: Int = 4

/// GEP indices of a union's discriminant and its payload word array.
val unionDiscSlot: Long = 3i64

val unionPayloadSlot: Long = 5i64

func isStringNType(t: in NType): Bool {
  match t {
    case NPtr(pointee) -> match pointee { case NStruct(name, _) -> name == "LyricString"; case _ -> false }
    case _ -> false
  }
}

/// Whether a surface `TypeExpr` names `Char` (#6237's Char/Int erasure
/// tracking — see `Ctx.varIsChar`'s header comment).
func isCharTypeExpr(te: in TypeExpr): Bool {
  match te.kind {
    case TRef(path) -> path.segments.count == 1 and path.segments[0] == "Char"
    case TParen(inner) -> isCharTypeExpr(inner)
    case TRefined(under, _) -> isCharTypeExpr(TypeExpr(kind = TRef(path = under), span = te.span))
    case _ -> false
  }
}

func lastSeg(path: in ModulePath): String {
  if path.segments.count == 0 {
    ""
  } else {
    path.segments[path.segments.count - 1]
  }
}

/// Map a surface type to its LLVM lowering.  Panics (naming the type)
/// for constructs outside the N1 scalar scope.
pub func typeExprToNType(te: in TypeExpr): NType {
  match te.kind {
    case TRef(path) -> {
      val n = lastSeg(path)
      if n == "Int" {
        return NI32
      }
      if n == "Long" {
        return NI64
      }
      // `ULong` and `UInt` share `Long`'s and `Int`'s lowering, as on MSIL and
      // the JVM: layout, ARC, the C ABI and collections are the signed ones,
      // and the operations whose result depends on signedness read it from
      // the identity `.toULong()` / `.toUInt()` the type checker spells on
      // each such operand (`isUnsignedExpr`).
      if n == "ULong" {
        return NI64
      }
      if n == "UInt" {
        return NI32
      }
      // `Nat` is a non-negative `Long` (language reference, numeric types).
      if n == "Nat" {
        return NI64
      }
      if n == "Double" {
        return NDouble
      }
      if n == "Float" {
        return NFloat
      }
      if n == "Bool" {
        return NI1
      }
      if n == "Unit" {
        return NVoid
      }
      if n == "Byte" {
        return NI8
      }
      if n == "Char" {
        return NI32
      }
      if n == "NativeUserdata" {
        return NPtr(pointee = NI8)
      }
      if n == "String" {
        return lyricStringNType()
      }
      panic(
        "Lyric.LlvmCodegen: type '" + n +
          "' is not yet supported for --target native (Phase N1 lowers scalars and String only)"
      )
    }
    case TGenericApp(head, args) -> {
      val n = lastSeg(head)
      if n == "NativePtr" and args.count == 1 {
        match args[0] {
          case TAType(inner) -> return NPtr(pointee = typeExprToNType(inner))
          case TAValue(_) -> panic("Lyric.LlvmCodegen: NativePtr takes a type argument")
        }
      }
      panic("Lyric.LlvmCodegen: generic type '" + n + "' is not yet supported for --target native (Phase N1)")
    }
    case TUnit -> NVoid
    // `Never` (a function that does not return, `Std.Environment.exitCode`): the
    // function lowers as a void function; its callers use the call as a
    // statement, and the body ends in a call that does not return.
    case TNever -> NVoid
    // A bare `Self` reaching this fallback is always an INTERFACE's own
    // declared method signature (#7585): a record/protected impl method's
    // own `Self` is substituted to the concrete type before it ever reaches
    // codegen (`substSelfInType`/`substSelfInFn`/`collectImplMethods`), so
    // the only remaining caller is `registerInterfaceTypes` resolving the
    // vtable slot's param/return types. Every implementer of `Self` on this
    // backend (record or protected type) is a heap-boxed, pointer-width
    // object (`03-type-mapping.md`), so erasing to a raw `i8*` — the SAME
    // erased representation the interface box's own `obj` slot already
    // uses — is ABI-compatible with any concrete impl's pointer type via
    // the unchecked function-pointer bitcast `ifaceVtableInitStr` already
    // performs for every vtable slot (see D-progress-1016).
    case TSelf -> NPtr(pointee = NI8)
    case TParen(inner) -> typeExprToNType(inner)
    // An inline range type (`Int range 0 ..= 3`) is its base type.
    case TRefined(under, _) -> typeExprToNType(TypeExpr(kind = TRef(path = under), span = te.span))
    case TFunction(parameters, retTy) -> {
      // A raw C function-pointer type (N4.5): only meaningful in extern
      // func parameter positions, where a Lyric closure argument is
      // wrapped in a synthesised ccc trampoline.
      val ps: List[NType] = newList()
      var i = 0
      while i < parameters.count {
        ps.add(typeExprToNType(parameters[i]))
        i = i + 1
      }
      NFnPtr(params = ps, ret = typeExprToNType(retTy))
    }
    case _ -> panic(
      "Lyric.LlvmCodegen: " + typeFormName(te) + " at " + te.span.startPos.line.toString() + ":" +
        te.span.startPos.column.toString() +
        " is not yet supported for --target native (Phase N1)"
    )
  }
}

// The user-facing name of a type form `typeExprToNType` cannot lower, for its diagnostic.
func typeFormName(te: in TypeExpr): String {
  match te.kind {
    case TArray(_, _) -> "an array type here"
    case TSlice(_) -> "a slice type here"
    case TRefined(_, _) -> "a range-refined type"
    case TTuple(_) -> "a tuple type here"
    case TNullable(_) -> "a nullable type (T?)"
    case TNever -> "the Never type"
    case TError -> "an erroneous type"
    case _ -> "this type form"
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §2.4. A resolved type (`Lyric.Tir.Ty`) as its LLVM type (docs/70 §8).
//
// No name is looked up here: a `TNamed` symbol maps to the registry key of its
// declaration (`Ctx.typeKeys`), a host type to the runtime representation its
// name fixes.
// ─────────────────────────────────────────────────────────────────────────────
/// The scalar (and `String`) representation of a primitive.
func primNType(k: in Tir.TPrimKind): NType {
  match k {
    case Tir.TPBool -> NI1
    case Tir.TPByte -> NI8
    case Tir.TPInt -> NI32
    case Tir.TPLong -> NI64
    case Tir.TPUInt -> NI32
    case Tir.TPULong -> NI64
    case Tir.TPNat -> NI64
    case Tir.TPFloat -> NFloat
    case Tir.TPDouble -> NDouble
    case Tir.TPChar -> NI32
    case Tir.TPString -> lyricStringNType()
    case Tir.TPUnit -> NVoid
  }
}

/// `t` as `typeToNOpt` lowers the same written type, or None for a type native has no layout for.
func tyToNOpt(ctx: in Ctx, t: in Tir.Ty): Option[NType] {
  match t {
    case Tir.TPrim(k) -> Some(value = primNType(k))
    case Tir.TRefined(u, _, _, _, _, _) -> tyToNOpt(ctx, u)
    case Tir.TNever -> Some(value = NVoid)
    case Tir.TTuple(es) -> match tysToNOpt(ctx, es) {
      case Some(tys) -> Some(value = recPtrType(tupleRecInfo(ctx, tys)))
      case None -> None
    }
    case Tir.TSlice(e) -> match tyToNOpt(ctx, e) { case Some(n) -> Some(value = listNType(ctx, n)); case None -> None }
    // `array[N, T]`: the inline LLVM array when `T` is by-value, otherwise the list representation (D167).
    case Tir.TArray(len, e) -> match len {
      case Tir.ALKnown(k) -> match tyToNOpt(ctx, e) {
        case Some(n) -> Some(
          value = if isByValueFieldNType(n) and not isVoidNType(n) {
            NArray(elem = n, size = k)
          } else {
            listNType(ctx, n)
          }
        )
        case None -> None
      }
      case _ -> None
    }
    case Tir.TFunc(ps, r, _) -> {
      val ptys: List[NType] = newList()
      for p in ps {
        match tyToNOpt(ctx, p.ty) {
          case Some(n) -> ptys.add(n)
          case None -> return None
        }
      }
      match tyToNOpt(ctx, r) {
        case Some(rn) -> Some(value = closureNType(ctx, ptys, rn))
        case None -> None
      }
    }
    case Tir.TExtern(h) -> hostTyToNOpt(ctx, h)
    case Tir.TNamed(sym, args) -> namedTyToNOpt(ctx, sym.id, args)
    case _ -> None
  }
}

func tysToNOpt(ctx: in Ctx, ts: in List[Tir.Ty]): Option[List[NType]] {
  val res: List[NType] = newList()
  for t in ts {
    match tyToNOpt(ctx, t) {
      case Some(n) -> res.add(n)
      case None -> return None
    }
  }
  Some(value = res)
}

/// The built-in host types with a native representation.
func hostTyToNOpt(ctx: in Ctx, h: in Tir.HostTypeRef): Option[NType] {
  if h.name == "lyric.native.NativeUserdata" {
    return Some(value = NPtr(pointee = NI8))
  }
  val args = match tysToNOpt(ctx, h.args) { case Some(a) -> a; case None -> return None }
  if args.count == 1 {
    if h.name == "lyric.native.NativePtr`1" {
      return Some(value = NPtr(pointee = args[0]))
    }
    if h.name == "lyric.native.NativeWeak`1" {
      return Some(value = weakNType(ctx, args[0]))
    }
    if h.name == "System.Collections.Generic.List`1" {
      return Some(value = listNType(ctx, args[0]))
    }
  }
  if args.count == 2 and h.name == "System.Collections.Generic.Dictionary`2" {
    return Some(value = mapNType(ctx, args[0], args[1]))
  }
  None
}

/// A declared type: a non-generic one from its registry, a generic one instantiated at its arguments, a
/// value-generic one as its specialisation (`Ring__V3`, D169).
func namedTyToNOpt(ctx: in Ctx, id: in Int, args: in List[Tir.Ty]): Option[NType] {
  // The built-in `buffer[T]` (D185).
  if id == -2 and args.count == 1 {
    return match tyToNOpt(ctx, args[0]) {
      case Some(n) -> {
        if isRefNType(n) {
          panic("error[N0021]: a buffer element must be a `Plain` value type with no native reference (docs/67 §4.4)")
        }
        Some(value = bufferNType(ctx, n))
      }
      case None -> None
    }
  }
  var key = match mapGet(ctx.typeKeys, id) { case Some(k) -> k; case None -> return None }
  val lens: List[Int] = newList()
  val typeArgs: List[Tir.Ty] = newList()
  for a in args {
    match a {
      case Tir.TLen(n) -> lens.add(n)
      case other -> typeArgs.add(other)
    }
  }
  if lens.count > 0 {
    key = tirValueSpecKey(key, lens)
  }
  if typeArgs.count == 0 {
    return lookupDeclaredType(ctx, key)
  }
  val argTys = match tysToNOpt(ctx, typeArgs) { case Some(a) -> a; case None -> return None }
  if ctx.genericUnionDefs.containsKey(key) {
    return match instantiateGenericUnionOpt(ctx, key, argTys) {
      case Some(ui) -> Some(value = unionPtrType(ui))
      case None -> None
    }
  }
  if ctx.genericRecordDefs.containsKey(key) {
    return match instantiateGenericRecordOpt(ctx, key, argTys) {
      case Some(ri) -> Some(value = recPtrType(ri))
      case None -> None
    }
  }
  if ctx.genericIfaceDefs.containsKey(key) {
    return match instantiateGenericIfaceOpt(ctx, key, argTys) {
      case Some(info) -> Some(value = ifaceBoxPtrType(info))
      case None -> None
    }
  }
  None
}

/// The registered non-generic type under its qualified name.
func lookupDeclaredType(ctx: in Ctx, key: in String): Option[NType] {
  match mapGet(ctx.recordDefs, key) {
    case Some(ri) -> return Some(value = recPtrType(ri))
    case None -> ()
  }
  match mapGet(ctx.unionDefs, key) {
    case Some(ui) -> return Some(value = unionPtrType(ui))
    case None -> ()
  }
  if ctx.enumDefs.containsKey(key + ".__enum") {
    return Some(value = NI32)
  }
  match mapGet(ctx.distinctDefs, key) {
    case Some(di) -> return Some(value = distinctUnderlying(di))
    case None -> ()
  }
  match mapGet(ctx.ifaceInfos, key) {
    case Some(info) -> return Some(value = ifaceBoxPtrType(info))
    case None -> ()
  }
  None
}

/// `tyToNOpt`, failing the build for the declaration `what` of a user package.
func tyToN(ctx: in Ctx, t: in Tir.Ty, what: in String): NType {
  match tyToNOpt(ctx, t) {
    case Some(n) -> n
    case None -> panic(
      "Lyric.LlvmCodegen: type '" + Tir.renderTy(t) + "' of " + what +
        " is not yet supported for --target native"
    )
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §2.5. Heap types: registries, layout, and ARC bookkeeping (Phase N2).
// ─────────────────────────────────────────────────────────────────────────────
/// Registry-aware type resolution: scalars first, then records, unions,
/// enums (i32), and distinct types (their underlying representation).
func typeToN(ctx: in Ctx, te: in TypeExpr): NType {
  match te.kind {
    case TRef(path) -> {
      if path.segments.count == 1 {
        val envIdx = envIndexOf(ctx.fnTyEnvNames, path.segments[0])
        if envIdx >= 0 {
          return ctx.fnTyEnvTys[envIdx]
        }
      }
      val joined = qualifiedPathJoin(ctx, path)
      val n = lastSeg(path)
      match lookupHeapType(ctx, joined, n) {
        case Some(t) -> return t
        case None -> {
        }
      }
      typeExprToNType(te)
    }
    case TGenericApp(_, _) -> {
      // Generic applications (Option[Int], user generics) instantiate
      // lazily (N3.1); NativePtr passes through typeExprToNType.
      val emptyNames: List[String] = newList()
      val emptyTys: List[NType] = newList()
      match typeToNEnvOpt(ctx, te, emptyNames, emptyTys) {
        case Some(t) -> return t
        case None -> {
        }
      }
      match te.kind {
        case TGenericApp(gh, _) -> {
          if lastSeg(gh) != "NativePtr" {
            panic(
              "Lyric.LlvmCodegen: generic type '" + lastSeg(gh) + "' (in " + ctx.curPkg[0] + " at line " +
                te.span.startPos.line.toString() +
                ") cannot be instantiated for --target native: a field or argument type of it has no native lowering"
            )
          }
        }
        case _ -> {
        }
      }
      typeExprToNType(te)
    }
    case TFunction(_, _) -> {
      val emptyNames: List[String] = newList()
      val emptyTys: List[NType] = newList()
      match typeToNEnvOpt(ctx, te, emptyNames, emptyTys) {
        case Some(t) -> return t
        case None -> {
        }
      }
      typeExprToNType(te)
    }
    case TTuple(_) -> {
      val emptyNames: List[String] = newList()
      val emptyTys: List[NType] = newList()
      match typeToNEnvOpt(ctx, te, emptyNames, emptyTys) {
        case Some(t) -> return t
        case None -> {
        }
      }
      typeExprToNType(te)
    }
    case TSlice(_) -> {
      val emptyNames: List[String] = newList()
      val emptyTys: List[NType] = newList()
      match typeToNEnvOpt(ctx, te, emptyNames, emptyTys) {
        case Some(t) -> return t
        case None -> {
        }
      }
      typeExprToNType(te)
    }
    case TArray(_, _) -> {
      val emptyNames: List[String] = newList()
      val emptyTys: List[NType] = newList()
      match typeToNEnvOpt(ctx, te, emptyNames, emptyTys) {
        case Some(t) -> return t
        case None -> panic(
          "error[N0020] " + te.span.startPos.line.toString() + ":" + te.span.startPos.column.toString() +
            ": this `array[N, T]` has no native layout: its length must be a compile-time constant (a value-generic length is not supported) and its element type must have a native lowering (docs/67 §4.3)"
        )
      }
    }
    case TParen(inner) -> typeToN(ctx, inner)
    case TRefined(under, _) -> typeToN(ctx, TypeExpr(kind = TRef(path = under), span = te.span))
    case _ -> typeExprToNType(te)
  }
}

/// `typeToN` / `typeToNOpt` for a type written inside a declaration of package
/// `pkg`: a bare name there is that package's own, not a same-named type of
/// another package (`Customers.List.Logic.Status` vs `Customers.Edit.Logic`'s,
/// #8155).  Registration runs on the module-wide context, whose current
/// package is not the declaring one.
func typeToNIn(ctx: in Ctx, pkg: in String, te: in TypeExpr): NType {
  val had = ctx.curPkg.count > 0
  var saved = ""
  if had {
    saved = ctx.curPkg[0]
    ctx.curPkg[0] = pkg
  } else {
    ctx.curPkg.add(pkg)
  }
  val t = typeToN(ctx, te)
  if had {
    ctx.curPkg[0] = saved
  } else {
    ctx.curPkg.clear()
  }
  t
}

func typeToNOptIn(ctx: in Ctx, pkg: in String, te: in TypeExpr): Option[NType] {
  val had = ctx.curPkg.count > 0
  var saved = ""
  if had {
    saved = ctx.curPkg[0]
    ctx.curPkg[0] = pkg
  } else {
    ctx.curPkg.add(pkg)
  }
  val t = typeToNOpt(ctx, te)
  if had {
    ctx.curPkg[0] = saved
  } else {
    ctx.curPkg.clear()
  }
  t
}

/// Non-panicking variant of `typeToN`, used when registering bundled
/// (stdlib) type declarations: a bundled record whose field types the
/// native backend cannot lower yet must not break unrelated programs —
/// it stays unregistered, so a *use* panics with the resolution
/// message while non-users compile fine.
func typeToNOpt(ctx: in Ctx, te: in TypeExpr): Option[NType] {
  match te.kind {
    case TRef(path) -> {
      if path.segments.count == 1 {
        val envIdx = envIndexOf(ctx.fnTyEnvNames, path.segments[0])
        if envIdx >= 0 {
          return Some(value = ctx.fnTyEnvTys[envIdx])
        }
      }
      val joined = qualifiedPathJoin(ctx, path)
      val n = lastSeg(path)
      match lookupHeapType(ctx, joined, n) {
        case Some(t) -> return Some(value = t)
        case None -> {
        }
      }
      if n == "Int" or n == "Char" or n == "UInt" {
        return Some(value = NI32)
      }
      if n == "Long" or n == "ULong" {
        return Some(value = NI64)
      }
      if n == "Double" {
        return Some(value = NDouble)
      }
      if n == "Float" {
        return Some(value = NFloat)
      }
      if n == "Bool" {
        return Some(value = NI1)
      }
      if n == "Unit" {
        return Some(value = NVoid)
      }
      if n == "Byte" {
        return Some(value = NI8)
      }
      if n == "NativeUserdata" {
        return Some(value = NPtr(pointee = NI8))
      }
      if n == "String" {
        return Some(value = lyricStringNType())
      }
      None
    }
    case TGenericApp(_, _) -> {
      val emptyNames: List[String] = newList()
      val emptyTys: List[NType] = newList()
      typeToNEnvOpt(ctx, te, emptyNames, emptyTys)
    }
    case TFunction(_, _) -> {
      val emptyNames: List[String] = newList()
      val emptyTys: List[NType] = newList()
      typeToNEnvOpt(ctx, te, emptyNames, emptyTys)
    }
    case TTuple(_) -> {
      val emptyNames: List[String] = newList()
      val emptyTys: List[NType] = newList()
      typeToNEnvOpt(ctx, te, emptyNames, emptyTys)
    }
    case TSlice(_) -> {
      val emptyNames: List[String] = newList()
      val emptyTys: List[NType] = newList()
      typeToNEnvOpt(ctx, te, emptyNames, emptyTys)
    }
    case TArray(_, _) -> {
      val emptyNames: List[String] = newList()
      val emptyTys: List[NType] = newList()
      typeToNEnvOpt(ctx, te, emptyNames, emptyTys)
    }
    case TUnit -> Some(value = NVoid)
    case TParen(inner) -> typeToNOpt(ctx, inner)
    case TRefined(under, _) -> typeToNOpt(ctx, TypeExpr(kind = TRef(path = under), span = te.span))
    case _ -> None
  }
}

/// `modulePathJoin(path.segments)`, except a single-segment (unqualified)
/// path is qualified with the CALLER's OWN `ctx.curPkg[0]` instead of
/// being left bare (#7627). An unqualified type reference such as `self:
/// Widget` or `Widget(n = 10)` always means the record named `Widget` IN
/// THE CURRENT PACKAGE — `modulePathJoin` alone returns just `"Widget"`
/// for a one-segment path, which is indistinguishable from the GLOBAL
/// bare `"Widget"` key every package's `Widget` record also registers
/// (`addRecKey`'s "first-wins shadowing across packages" fallback slot);
/// `lookupHeapType(ctx, joined, bare)` tries `joined` first, so passing
/// the truly qualified name here means the caller's OWN package's
/// `Widget` is always preferred, and the plain bare key is only ever
/// reached as a last resort (kept for forms this function does not
/// itself qualify, e.g. a name synthesised without any package context).
func qualifiedPathJoin(ctx: in Ctx, path: in ModulePath): String {
  if path.segments.count == 1 and ctx.curPkg.count > 0 {
    ctx.curPkg[0] + "." + path.segments[0]
  } else {
    canonReexport(ctx, modulePathJoin(path.segments))
  }
}

func lookupHeapType(ctx: in Ctx, joined: in String, bare: in String): Option[NType] {
  match mapGet(ctx.recordDefs, joined) {
    case Some(ri) -> return Some(value = recPtrType(ri))
    case None -> {
    }
  }
  match mapGet(ctx.unionDefs, joined) {
    case Some(ui) -> return Some(value = unionPtrType(ui))
    case None -> {
    }
  }
  // A bare name the own package does not declare: prefer the declaration in
  // a package the caller imports over the first-registered same-named type
  // elsewhere in the bundle (`Customers.Routes.Route` vs `Web.Route`, #8155).
  if ctx.curPkg.count > 0 {
    match mapGet(ctx.pkgImports, ctx.curPkg[0]) {
      case Some(imps) -> {
        for p in imps {
          match mapGet(ctx.recordDefs, p + "." + bare) {
            case Some(ri) -> return Some(value = recPtrType(ri))
            case None -> {
            }
          }
          match mapGet(ctx.unionDefs, p + "." + bare) {
            case Some(ui) -> return Some(value = unionPtrType(ui))
            case None -> {
            }
          }
        }
      }
      case None -> {
      }
    }
  }
  match mapGet(ctx.recordDefs, bare) {
    case Some(ri) -> return Some(value = recPtrType(ri))
    case None -> {
    }
  }
  match mapGet(ctx.unionDefs, bare) {
    case Some(ui) -> return Some(value = unionPtrType(ui))
    case None -> {
    }
  }
  if ctx.enumDefs.containsKey(joined + ".__enum") or ctx.enumDefs.containsKey(bare + ".__enum") {
    return Some(value = NI32)
  }
  // Field access goes through a helper: the stage-0 seed mis-infers
  // the `Some(di)` binding against this function's Option[NType]
  // return type and rejects `di.underlying` (#4631 family).
  match mapGet(ctx.distinctDefs, joined) {
    case Some(di) -> return Some(value = distinctUnderlying(di))
    case None -> {
    }
  }
  match mapGet(ctx.distinctDefs, bare) {
    case Some(di) -> return Some(value = distinctUnderlying(di))
    case None -> {
    }
  }
  match mapGet(ctx.ifaceInfos, joined) {
    case Some(info) -> return Some(value = ifaceBoxPtrType(info))
    case None -> {
    }
  }
  match mapGet(ctx.ifaceInfos, bare) {
    case Some(info) -> return Some(value = ifaceBoxPtrType(info))
    case None -> {
    }
  }
  None
}

/// The reserved `Ctx.varEnumTypes`/`scrutineeHasCase` sentinel meaning
/// "this scrutinee's declared type is `Int` or `Char` — concretely
/// known NOT to be any enum." Never collides with a real enum's bare
/// name: enum names are identifiers (lexer-restricted to XID_Start/
/// XID_Continue), which can't start with `#`.
val nonEnumScrutHint = "#nonenum"

func distinctUnderlying(di: in NDistinctInfo): NType {
  di.underlying
}

/// The type of a registered record's value.  A heap record is a pointer whose
/// struct body carries the ARC header (rc, weak, dtor) followed by the fields,
/// so GEP field indices are `arcHeaderSlots + declIndex`; a by-value record is
/// the header-less struct itself, read with `extractvalue`.
func recPtrType(ri: in NRecInfo): NType {
  if ri.byValue {
    return NStruct(name = ri.irName, fields = layoutFieldTys(ri.fieldTys))
  }
  val fields: List[NType] = newList()
  addArcHeader(fields)
  var i = 0
  while i < ri.fieldTys.count {
    fields.add(ri.fieldTys[i])
    i = i + 1
  }
  NPtr(pointee = NStruct(name = ri.irName, fields = fields))
}

/// The pointer type for a registered union: header, i32 discriminant,
/// i32 pad (so the payload is 8-aligned on LP64), then the payload words.
func unionPtrType(ui: in NUnionInfo): NType {
  if ui.inline {
    return NStruct(name = ui.irName, fields = unionInlineFields(ui.payloadWords))
  }
  NPtr(pointee = NStruct(name = ui.irName, fields = unionBodyFields(ui.payloadWords)))
}

/// The struct body of an inline union value: discriminant, pad, payload words.
func unionInlineFields(payloadWords: in Int): List[NType] {
  val fields: List[NType] = newList()
  fields.add(NI32)
  fields.add(NI32)
  fields.add(NArray(elem = NI64, size = payloadWords))
  fields
}

/// The struct definition's body: with the ARC header for a heap union.
func unionStructFields(ui: in NUnionInfo): List[NType] {
  if ui.inline {
    return unionInlineFields(ui.payloadWords)
  }
  unionBodyFields(ui.payloadWords)
}

/// GEP indices of the discriminant and payload words of a union object.
func unionDiscIdx(ui: in NUnionInfo): Long {
  if ui.inline {
    return 0i64
  }
  unionDiscSlot
}

func unionPayloadIdx(ui: in NUnionInfo): Long {
  if ui.inline {
    return 2i64
  }
  unionPayloadSlot
}

func unionBodyFields(payloadWords: in Int): List[NType] {
  val fields: List[NType] = newList()
  addArcHeader(fields)
  fields.add(NI32)
  fields.add(NI32)
  fields.add(NArray(elem = NI64, size = payloadWords))
  fields
}

/// Pointer width in bytes for a target triple.  Only used to size union payload
/// word arrays at type-definition time; allocation sizes come from LLVM
/// (`NSizeOf`).  wasm32 is the one 32-bit target the backend supports.
func ptrBytesForTriple(triple: in String): Int {
  if Str.startsWith(triple, "wasm32") {
    return 4
  }
  8
}

/// Natural-alignment sizes (x86-64 / AArch64 System V, wasm32) for the types
/// that can appear in heap-struct fields (aggregates are always behind
/// pointers).
func sizeOfN(ctx: in Ctx, t: in NType): Int {
  match t {
    case NI1 -> 1
    case NI8 -> 1
    case NI32 -> 4
    case NI64 -> 8
    case NDouble -> 8
    case NFloat -> 4
    case NPtr(_) -> ctx.ptrBytes
    case NArray(elem, size) -> sizeOfN(ctx, elem) * size
    // A Unit field (e.g. `Result[Unit, E]`'s Ok payload) occupies one
    // undef byte — see layoutFieldTys.
    case NVoid -> 1
    // A by-value record (docs/67 §4.2): C layout of its fields.  Looked up by
    // name because a struct value's own `fields` may come from a stub.
    case NStruct(name, _) -> structSize(ctx, byValueLayoutOf(ctx, name))
    case _ -> panic("Lyric.LlvmCodegen: this aggregate type cannot be sized for a native heap layout")
  }
}

/// The layout field types of the by-value record `name`.
func byValueLayoutOf(ctx: in Ctx, name: in String): List[NType] {
  match mapGet(ctx.unionDefs, name) {
    case Some(ui) -> {
      if ui.inline {
        return unionInlineFields(ui.payloadWords)
      }
    }
    case None -> {
    }
  }
  match mapGet(ctx.recordDefs, name) {
    case Some(ri) -> {
      if ri.byValue {
        return layoutFieldTys(ri.fieldTys)
      }
    }
    case None -> {
    }
  }
  panic("Lyric.LlvmCodegen: internal — '" + name + "' is not a registered by-value record")
}

/// Struct-definition field types for a record/union-case layout:
/// Unit-typed fields keep their slot (GEP indices must line up with the
/// NRecInfo/NUnionCaseInfo field positions) but `void` is not a valid
/// LLVM field type, so each lowers to one undef `i8`.  Construction and
/// reads skip Unit fields entirely — a Unit value carries no data.
func layoutFieldTys(tys: in List[NType]): List[NType] {
  val mapped: List[NType] = newList()
  var i = 0
  while i < tys.count {
    match tys[i] {
      case NVoid -> mapped.add(NI8)
      case t -> mapped.add(t)
    }
    i = i + 1
  }
  mapped
}

func isVoidNType(t: in NType): Bool {
  match t {
    case NVoid -> true
    case _ -> false
  }
}

func alignOfN(ctx: in Ctx, t: in NType): Int {
  match t {
    case NArray(elem, _) -> alignOfN(ctx, elem)
    case NStruct(name, _) -> {
      val fields = byValueLayoutOf(ctx, name)
      var maxA = 1
      var i = 0
      while i < fields.count {
        val a = alignOfN(ctx, fields[i])
        if a > maxA {
          maxA = a
        }
        i = i + 1
      }
      maxA
    }
    case _ -> sizeOfN(ctx, t)
  }
}

func roundUpTo(off: in Int, a: in Int): Int {
  if a <= 1 {
    return off
  }
  // Binds first: a trailing line starting with '(' would parse as a
  // call continuing the if statement.
  val rounded = ((off + a - 1) / a) * a
  rounded
}

/// Struct layout size (C rules): field offsets aligned per field, total
/// rounded up to the max field alignment.
func structSize(ctx: in Ctx, fields: in List[NType]): Int {
  var off = 0
  var maxA = 1
  var i = 0
  while i < fields.count {
    val a = alignOfN(ctx, fields[i])
    if a > maxA {
      maxA = a
    }
    off = roundUpTo(off, a)
    off = off + sizeOfN(ctx, fields[i])
    i = i + 1
  }
  roundUpTo(off, maxA)
}

/// A `NativeWeak[T]` value — a pointer to the synthesised empty `__weak<…>`
/// struct.  Weak values are ARC-tracked like strong refs (registered as
/// temps, released at scope end, released as record/union fields), but the
/// retain/release they emit is the weak-count variant (`lyric_weak_retain` /
/// `lyric_weak_release`), so the object header outlives the last strong ref
/// while any weak reference is held (issue #5504).
func isWeakNType(t: in NType): Bool {
  match t {
    case NPtr(pointee) -> {
      match pointee {
        case NStruct(name, _) -> Str.startsWith(name, "__weak<")
        case _ -> false
      }
    }
    case _ -> false
  }
}

/// ARC-managed values are pointers to named structs (LyricString, records,
/// unions, and `NativeWeak[T]`).  Raw c-strings (`i8*`) and `NativePtr[T]`
/// are not.  Weak values ARE refs (so the ownership machinery counts them);
/// `emitRetain` / `emitRelease` dispatch to the weak-count runtime helpers
/// for them.
func isRefNType(t: in NType): Bool {
  match t {
    case NPtr(pointee) -> {
      match pointee {
        case NStruct(name, fields) -> isArcHeaderFields(fields) or Str.startsWith(name, "__weak<")
        case _ -> false
      }
    }
    case _ -> false
  }
}

/// Whether a struct body starts with the ARC header `{ i32, i32, i8* }`: true
/// of every heap object, never of a by-value record, so a raw `NativePtr` to a
/// by-value record (`NPtr` of its struct) is not an ARC-managed reference
/// (docs/67 §4.2).  A `NativeWeak[T]` marker has no body and is recognised by
/// its name.
func isArcHeaderFields(fields: in List[NType]): Bool {
  if fields.count < 3 {
    return false
  }
  match fields[0] {
    case NI32 -> {
    }
    case _ -> return false
  }
  match fields[1] {
    case NI32 -> {
    }
    case _ -> return false
  }
  match fields[2] {
    case NPtr(pointee) -> match pointee { case NI8 -> true; case _ -> false }
    case _ -> false
  }
}

func asI8Ptr(ctx: in Ctx, insns: in List[NInsn], v: in NVal): NValue {
  match v.ty {
    case NPtr(pointee) -> {
      match pointee {
        case NI8 -> return v.value
        case _ -> {
        }
      }
    }
    case _ -> {
    }
  }
  val dest = freshTmp(ctx)
  insns.add(NBitcast(dest = dest, fromTy = v.ty, value = v.value, toTy = NPtr(pointee = NI8)))
  NLocal(name = dest)
}

func emitRelease(ctx: in Ctx, insns: in List[NInsn], v: in NVal): Unit {
  val p = asI8Ptr(ctx, insns, v)
  val fn = if isWeakNType(v.ty) { "lyric_weak_release" } else { "lyric_release" }
  insns.add(NCallVoid(fn = NGlobal(name = fn), args = arg1(NPtr(pointee = NI8), p)))
}

/// Register an owned ref-typed value in the current temp scope.  No-op
/// for scalars and when no temp scope is active (module-level paths).
func registerTemp(ctx: in Ctx, v: in NVal): Unit {
  if not isRefNType(v.ty) {
    return
  }
  if ctx.tempScopes.count == 0 {
    return
  }
  ctx.tempScopes[ctx.tempScopes.count - 1].add(NOwnedTemp(value = v.value, ty = v.ty))
}

// ─────────────────────────────────────────────────────────────────────────────
// §3. Registry construction.
// ─────────────────────────────────────────────────────────────────────────────
func paramNamesOf(params: in List[Param]): List[String] {
  val names: List[String] = newList()
  var i = 0
  while i < params.count {
    names.add(params[i].name)
    i = i + 1
  }
  names
}

func paramTysOf(params: in List[Param]): List[TypeExpr] {
  val tys: List[TypeExpr] = newList()
  var i = 0
  while i < params.count {
    tys.add(params[i].ty)
    i = i + 1
  }
  tys
}

func paramDefaultsOf(params: in List[Param]): List[Option[Expr]] {
  val ds: List[Option[Expr]] = newList()
  for p in params {
    ds.add(p.dflt)
  }
  ds
}

func noParamDefaults(n: in Int): List[Option[Expr]] {
  val ds: List[Option[Expr]] = newList()
  var i = 0
  while i < n {
    val none: Option[Expr] = None
    ds.add(none)
    i = i + 1
  }
  ds
}

/// The fewest arguments a call to `sig` may write: its parameters without a
/// default.  A defaulted parameter may be left out wherever it is, the
/// arguments after it being named (`mid(a = 1, b = 2)` for
/// `func mid(a: Int, d: Int = 4, b: Int)`).
func requiredArgCount(sig: in NFuncSig): Int {
  var n = 0
  for d in sig.paramDefaults {
    match d {
      case Some(_) -> ()
      case None -> {
        n = n + 1
      }
    }
  }
  n
}

func paramModesOf(params: in List[Param]): List[ParamMode] {
  val modes: List[ParamMode] = newList()
  var i = 0
  while i < params.count {
    modes.add(params[i].mode)
    i = i + 1
  }
  modes
}

/// `out`/`inout` are unsupported on `extern func` (C-ABI) declarations: the
/// native FFI boundary already has an explicit pointer idiom
/// (`NativePtr[T]`), and no `_kernel_native/` package declares one. Loud
/// diagnostic instead of silently treating the C symbol's parameter as
/// pass-by-value (which would be a real ABI mismatch against the address
/// a caller-side by-ref lowering would otherwise pass).
func checkExternNoByRefParams(ef: in ExternFuncDecl): Unit {
  var i = 0
  while i < ef.params.count {
    match ef.params[i].mode {
      case PMIn -> {
      }
      case _ -> panic(
        "Lyric.LlvmCodegen: extern func '" + ef.name + "' declares '" + ef.params[i].name +
          "' as out/inout, which is not supported for --target native extern declarations (use NativePtr[T] for C-ABI pointer parameters)"
      )
    }
    i = i + 1
  }
}

func addSig(sigs: in Map[String, NFuncSig], key: in String, sig: in NFuncSig): Unit {
  if not sigs.containsKey(key) {
    sigs.add(key, sig)
  }
}

/// The IR symbol for a Lyric function.  A name that is overloaded by
/// arity within its package gets a stable `.<arity>` suffix so each
/// overload owns a distinct symbol.  A separately compiled build (docs/76)
/// passes `overloaded` always, so adding an overload renames no exported symbol.
func irNameFor(pkg: in String, name: in String, arity: in Int, overloaded: in Bool): String {
  if overloaded {
    pkg + "." + name + "." + arity.toString()
  } else {
    pkg + "." + name
  }
}

/// Build the cross-package call registry over every unit's functions
/// and extern funcs.  Keys: `<name>/<arity>` (bare) and
/// `<Pkg>.<name>/<arity>` (qualified); first registration wins, and the
/// main package registers first so its names shadow stdlib bare names,
/// matching source scoping.
func buildSigs(units: in List[CodegenUnit], stableNames: in Bool): Map[String, NFuncSig] {
  val sigs: Map[String, NFuncSig] = newMap()
  val defaulted: List[NFuncSig] = newList()
  val defaultedKeys: List[String] = newList()
  val defaultedBare: List[String] = newList()
  // Pass 1: count same-package name+arity groups to detect overloads.
  val nameCount: Map[String, Int] = newMap()
  var ui = 0
  while ui < units.count {
    val u = units[ui]
    var fi = 0
    while fi < u.fns.count {
      match u.fns[fi].generics {
        case Some(_) -> {
        }
        case None -> {
          val key = u.pkgName + "." + u.fns[fi].name
          val prior = match mapGet(nameCount, key) { case Some(c) -> c; case None -> 0 }
          if nameCount.containsKey(key) {
            nameCount.remove(key)
          }
          nameCount.add(key, prior + 1)
        }
      }
      fi = fi + 1
    }
    ui = ui + 1
  }
  // A record-body method and a top-level dot-named function of one package
  // with the same name and arity (`Acc.trim/2` twice) are different
  // functions (D181): the dot-named one keeps the plain key, the body method
  // is reached through the `@m` key and gets its own symbol (#8360).
  val plainKeys: Map[String, Bool] = newMap()
  val bodyKeys: Map[String, Bool] = newMap()
  for cu in units {
    for cf in cu.fns {
      if not isGenericFn(cf) {
        val ck = cu.pkgName + "." + cf.name + "/" + cf.params.count.toString()
        if isBodyMethodFn(cf) {
          bodyKeys[ck] = true
        } else {
          plainKeys[ck] = true
        }
      }
    }
  }
  var ui2 = 0
  while ui2 < units.count {
    val u = units[ui2]
    var fi = 0
    while fi < u.fns.count {
      val fn = u.fns[fi]
      if isGenericFn(fn) {
        fi = fi + 1
        continue
      }
      val groupKey = u.pkgName + "." + fn.name
      val overloaded = stableNames or match mapGet(nameCount, groupKey) { case Some(c) -> c > 1; case None -> false }
      val arity = fn.params.count
      val baseKey = u.pkgName + "." + fn.name + "/" + arity.toString()
      val isMethodTwin = isBodyMethodFn(fn) and plainKeys.containsKey(baseKey) and bodyKeys.containsKey(baseKey)
      val baseIr = irNameFor(u.pkgName, fn.name, arity, overloaded)
      val sig = NFuncSig(
        irName = if isMethodTwin { baseIr + ".m" } else { baseIr },
        pkg = u.pkgName,
        paramNames = paramNamesOf(fn.params),
        paramTys = paramTysOf(fn.params),
        paramModes = paramModesOf(fn.params),
        paramDefaults = paramDefaultsOf(fn.params),
        retTy = fn.ret,
        isExternSym = false,
        isAsync = fn.isAsync
      )
      val keyName = if isMethodTwin { fn.name + "@m" } else { fn.name }
      addSig(sigs, u.pkgName + "." + keyName + "/" + arity.toString(), sig)
      addSig(sigs, keyName + "/" + arity.toString(), sig)
      defaulted.add(sig)
      defaultedKeys.add(u.pkgName + "." + keyName)
      defaultedBare.add(keyName)
      fi = fi + 1
    }
    var ei = 0
    while ei < u.externs.count {
      val ef = u.externs[ei]
      val arity = ef.params.count
      checkExternNoByRefParams(ef)
      val sig = NFuncSig(
        irName = externLlName(u.wasmImports, ef.symbol),
        pkg = u.pkgName,
        paramNames = paramNamesOf(ef.params),
        paramTys = paramTysOf(ef.params),
        paramModes = paramModesOf(ef.params),
        paramDefaults = noParamDefaults(ef.params.count),
        retTy = ef.ret,
        isExternSym = true,
        isAsync = wasmImportIsPromise(u.wasmImports, ef.symbol)
      )
      addSig(sigs, u.pkgName + "." + ef.name + "/" + arity.toString(), sig)
      addSig(sigs, ef.name + "/" + arity.toString(), sig)
      ei = ei + 1
    }
    ui2 = ui2 + 1
  }
  // A call that leaves out defaulted parameters writes fewer arguments than
  // the declaration has: register each function under every shorter arity it
  // accepts (#7985).  This runs after every exact arity is
  // registered, so an overload declared with exactly the written arity wins.
  var di = 0
  while di < defaulted.count {
    val sig = defaulted[di]
    var k = requiredArgCount(sig)
    while k < sig.paramTys.count {
      addSig(sigs, defaultedKeys[di] + "/" + k.toString(), sig)
      addSig(sigs, defaultedBare[di] + "/" + k.toString(), sig)
      k = k + 1
    }
    di = di + 1
  }
  sigs
}

func buildPkgImports(units: in List[CodegenUnit]): Map[String, List[String]] {
  val m: Map[String, List[String]] = newMap()
  for u in units {
    if not m.containsKey(u.pkgName) {
      m.add(u.pkgName, u.imports)
    }
  }
  m
}

/// The packages `pkg` re-exports, directly or through the re-exports of those
/// (`pub use` chains), nearest first; `pkg` itself is not among them.
pub func reexportClosureOf(reexports: in Map[String, List[String]], pkg: in String): List[String] {
  val closure: List[String] = newList()
  val seen: Map[String, Bool] = newMap()
  seen.add(pkg, true)
  val work: List[String] = newList()
  work.add(pkg)
  var wi = 0
  while wi < work.count {
    val cur = work[wi]
    wi = wi + 1
    match mapGet(reexports, cur) {
      case Some(rs) -> {
        for r in rs {
          if not seen.containsKey(r) {
            seen.add(r, true)
            closure.add(r)
            work.add(r)
          }
        }
      }
      case None -> ()
    }
  }
  closure
}

/// The top-level names a unit declares: what a path `<package>.<name>` can
/// name.  A union or enum case is one (`Pkg.Some`), and so is a dot-named
/// function or a method lowered as one (`Type.method`).
func unitDeclaredNames(u: in CodegenUnit, names: in Map[String, Bool]): Unit {
  for fn in u.fns {
    names[fn.name] = true
  }
  for ef in u.externs {
    names[ef.name] = true
  }
  for rd in u.records {
    names[rd.name] = true
  }
  for ud in u.unions {
    names[ud.name] = true
    for c in ud.cases {
      names[c.name] = true
    }
  }
  for ed in u.enums {
    names[ed.name] = true
    for c in ed.cases {
      names[c.name] = true
    }
  }
  for dd in u.distincts {
    names[dd.name] = true
  }
  for idl in u.interfaces {
    names[idl.name] = true
  }
  for pd in u.protecteds {
    names[pd.name] = true
  }
  for mv in u.moduleVals {
    names[mv.name] = true
  }
}

/// `Ctx.reexportAlias` for a bundle: for each package with a `pub use`, each
/// name of a package it re-exports (through any chain) under the facade's own
/// name.  A name the facade declares itself is the facade's, a nearer
/// re-export wins over a further one, and `<facade>.<name>` that is itself a
/// package of the bundle stays that package.
func buildReexportAlias(units: in List[CodegenUnit]): Map[String, String] {
  val alias: Map[String, String] = newMap()
  val reexports: Map[String, List[String]] = newMap()
  var any = false
  for u in units {
    if u.reexports.count > 0 {
      any = true
      match mapGet(reexports, u.pkgName) {
        case Some(have) -> {
          for r in u.reexports {
            if not have.contains(r) {
              have.add(r)
            }
          }
        }
        case None -> {
          val copy: List[String] = newList()
          for r in u.reexports {
            copy.add(r)
          }
          reexports.add(u.pkgName, copy)
        }
      }
    }
  }
  if not any {
    return alias
  }
  val declared: Map[String, Map[String, Bool]] = newMap()
  for u in units {
    val names: Map[String, Bool] = match mapGet(declared, u.pkgName) {
      case Some(m) -> m
      case None -> {
        val m: Map[String, Bool] = newMap()
        declared.add(u.pkgName, m)
        m
      }
    }
    unitDeclaredNames(u, names)
  }
  for facade in mapKeys(reexports) {
    val own: Map[String, Bool] = match mapGet(declared, facade) {
      case Some(m) -> m
      case None -> {
        val none: Map[String, Bool] = newMap()
        none
      }
    }
    for target in reexportClosureOf(reexports, facade) {
      match mapGet(declared, target) {
        case Some(names) -> {
          for n in mapKeys(names) {
            val key = facade + "." + n
            if not own.containsKey(n) and not alias.containsKey(key) and not declared.containsKey(key) {
              alias.add(key, target + "." + n)
            }
          }
        }
        case None -> ()
      }
    }
  }
  alias
}

/// `dotted` with its longest prefix that `alias` (`Ctx.reexportAlias`) holds
/// replaced by the declaring package's spelling: `Lib.Config.describe` gives
/// `Lib.Client.Config.describe` when `Lib` re-exports `Lib.Client`.  Any other
/// path is returned as written.
pub func reexportCanonical(alias: in Map[String, String], dotted: in String): String {
  if alias.count == 0 {
    return dotted
  }
  var cut = dotted.length
  while cut > 0 {
    match mapGet(alias, Str.substring(dotted, 0, cut)) {
      case Some(target) -> return target + Str.substring(dotted, cut, dotted.length - cut)
      case None -> ()
    }
    cut = Str.lastIndexOfRaw(Str.substring(dotted, 0, cut), ".")
  }
  dotted
}

func canonReexport(ctx: in Ctx, dotted: in String): String {
  reexportCanonical(ctx.reexportAlias, dotted)
}

/// Recursively flattens an `EPath`, or a chain of `EMember`s over an
/// `EPath` base, into its full dotted segment list at any depth — e.g.
/// `Pkg.Sub.Type` (always parsed as nested `EMember`s over an `EPath`,
/// per `parsePostfixExpr`) flattens to `["Pkg", "Sub", "Type"]` whether
/// or not `Lyric.AliasRewriter` collapsed it into a flat `EPath` ahead of
/// codegen. `None` for any other expression shape (a call, index,
/// literal, etc. anywhere in the chain).
func flattenMemberPathSegs(e: in Expr): Option[List[String]] {
  match e.kind {
    case EPath(path) -> {
      if path.segments.count == 0 {
        None
      } else {
        Some(value = path.segments)
      }
    }
    case EMember(recv, memberName) -> {
      match flattenMemberPathSegs(recv) {
        case Some(segs) -> {
          val built: List[String] = newList()
          var i = 0
          while i < segs.count {
            built.add(segs[i])
            i = i + 1
          }
          built.add(memberName)
          Some(value = built)
        }
        case None -> None
      }
    }
    case _ -> None
  }
}

/// The registry key for a call target, or "" when the callee shape is
/// not a static function reference.  Exported so the bridge's
/// reachability walk resolves call sites identically to the codegen.
pub func callKeyOf(fnExpr: in Expr, argc: in Int): String {
  val inner = match fnExpr.kind { case ETypeApp(f, _) -> f; case _ -> fnExpr }
  match flattenMemberPathSegs(inner) {
    case Some(segs) -> modulePathJoin(segs) + "/" + argc.toString()
    case None -> ""
  }
}

// True iff `e` is a compile-time literal — possibly parenthesized, or a negated
// numeric literal (`-1`, the common `val MIN: Int = -1` form) — the only
// module-level initializer form native can inline at a use site (#5977).
/// The hoisted function that computes a non-literal module-level `val`'s
/// initial value (`Lyric.LlvmBridge.hoistModuleValInits` adds it, before
/// monomorphisation, so generic initializers instantiate like any call).
pub func mvInitFnName(name: in String): String {
  // A config field's `val` is named `Block.field`; a `.` in a function name
  // would read as a method of a type.
  "__lyric_mvinit_" + Str.replace(name, ".", "__")
}

/// Register the static global behind a non-literal module-level `val` (its zero-initialised storage, its
/// "initialised" flag and its initialiser) on first reference, and give its type.
func registerModuleGlobal(ctx: in Ctx, sig: in NFuncSig, ty: in NType): NType {
  val gname = "mv." + sig.irName
  var known = false
  for n in ctx.mvInits {
    if n == sig.irName {
      known = true
    }
  }
  if not known {
    ctx.mvInits.add(sig.irName)
    ctx.mvInitTys.add(ty)
    ctx.globals.add(
      NGlobalDef(
        name = gname,
        linkage = "internal global",
        tyStr = nTypeToIrString(ty),
        initStr = "zeroinitializer",
        align = 8
      )
    )
    ctx.globals.add(
      NGlobalDef(
        name = "mvf." + sig.irName,
        linkage = "internal global",
        tyStr = "i1",
        initStr = "zeroinitializer",
        align = 1
      )
    )
  }
  ty
}

// The functions behind the module globals: one `mvensure.<init>` per global,
// which runs the global's initializer the first time it is called (the flag is
// set before the initializer runs, so a cycle reads zero instead of recursing),
// and the start-up function that ensures every one before `main`.
func synthModuleGlobalFns(name: in String, inits: in List[String], tys: in List[NType]): List[NFunc] {
  val fns: List[NFunc] = newList()
  val noArgs: List[NArg] = newList()
  val noParams: List[NParam] = newList()
  val noAttrs: List[String] = newList()
  var i = 0
  while i < inits.count {
    val flag = NGlobal(name = "mvf." + inits[i])
    val slot = NGlobal(name = "mv." + inits[i])
    val body: List[NInsn] = newList()
    body.add(NLabel(name = "entry"))
    body.add(NLoad(dest = "done", ty = NI1, ptr = flag))
    body.add(NCondBr(cond = NLocal(name = "done"), thenLabel = "exit", elseLabel = "run"))
    body.add(NLabel(name = "run"))
    body.add(NStore(ty = NI1, value = NLitInt(v = 1i64, ty = NI1), ptr = flag))
    body.add(NCall(dest = "value", retTy = tys[i], fn = NGlobal(name = inits[i]), args = noArgs))
    body.add(NStore(ty = tys[i], value = NLocal(name = "value"), ptr = slot))
    body.add(NBr(label = "exit"))
    body.add(NLabel(name = "exit"))
    body.add(NRetVoid)
    fns.add(
      NFunc(
        name = "mvensure." + inits[i],
        params = noParams,
        retTy = NVoid,
        isPublic = false,
        isExtern = false,
        body = body,
        attributes = noAttrs
      )
    )
    i = i + 1
  }
  val start: List[NInsn] = newList()
  start.add(NLabel(name = "entry"))
  var j = 0
  while j < inits.count {
    start.add(NCallVoid(fn = NGlobal(name = "mvensure." + inits[j]), args = noArgs))
    j = j + 1
  }
  start.add(NRetVoid)
  fns.add(
    NFunc(
      name = name,
      params = noParams,
      retTy = NVoid,
      isPublic = false,
      isExtern = false,
      body = start,
      attributes = noAttrs
    )
  )
  fns
}

// True iff `e` is a compile-time literal — possibly parenthesized, or a negated
// numeric literal (`-1`, the common `val MIN: Int = -1` form) — the only
// module-level initializer form native inlines at a use site (#5977); any other
// initializer becomes a static global.
pub func isLiteralInit(e: in Expr): Bool {
  match e.kind {
    case ELiteral(_) -> true
    case EParen(inner) -> isLiteralInit(inner)
    case EPrefix(op, operand) -> {
      match op {
        case PreNeg -> isLiteralInit(operand)
        case _ -> false
      }
    }
    case _ -> false
  }
}

/// Both operands of a binary op at the type the checker gives it.
record WidenedOperands {
  a: NVal
  b: NVal
  ty: NType
}

// ─────────────────────────────────────────────────────────────────────────────
// §7. Runtime call helper.
// ─────────────────────────────────────────────────────────────────────────────
func callRuntime(ctx: in Ctx, insns: in List[NInsn], sym: in String, retTy: in NType, args: in List[NArg]): NVal {
  match retTy {
    case NVoid -> {
      insns.add(NCallVoid(fn = NGlobal(name = sym), args = args))
      NVal(ty = NVoid, value = NUndef(ty = NVoid))
    }
    case _ -> {
      val dest = freshTmp(ctx)
      insns.add(NCall(dest = dest, retTy = retTy, fn = NGlobal(name = sym), args = args))
      val outV = NVal(ty = retTy, value = NLocal(name = dest))
      // ARC Rule 6: a ref-returning call transfers ownership here.
      registerTemp(ctx, outV)
      outV
    }
  }
}

func arg1(ty: in NType, v: in NValue): List[NArg] {
  val args: List[NArg] = newList()
  args.add(NArg(ty = ty, value = v))
  args
}

func arg2(ty1: in NType, v1: in NValue, ty2: in NType, v2: in NValue): List[NArg] {
  val args: List[NArg] = newList()
  args.add(NArg(ty = ty1, value = v1))
  args.add(NArg(ty = ty2, value = v2))
  args
}

/// True for the binary floating-point types, `Double` and `Float`.
func isFloatingNType(t: in NType): Bool {
  match t {
    case NDouble -> true
    case NFloat -> true
    case _ -> false
  }
}

func recFieldIndex(ri: in NRecInfo, fieldName: in String): Int {
  var i = 0
  while i < ri.fieldNames.count {
    if ri.fieldNames[i] == fieldName {
      return i
    }
    i = i + 1
  }
  0 - 1
}

func lowerRecordFieldLoad(ctx: in Ctx, insns: in List[NInsn], ri: in NRecInfo, v: in NVal, fieldName: in String): NVal {
  val idx = recFieldIndex(ri, fieldName)
  if idx < 0 {
    panic("Lyric.LlvmCodegen: record '" + ri.irName + "' has no field '" + fieldName + "'")
  }
  // A Unit field has no stored data (layoutFieldTys).
  if isVoidNType(ri.fieldTys[idx]) {
    return NVal(ty = NVoid, value = NUndef(ty = NVoid))
  }
  // A by-value record is read straight out of the aggregate.
  if ri.byValue {
    val ext = freshTmp(ctx)
    insns.add(NExtractValue(dest = ext, aggTy = v.ty, agg = v.value, index = idx))
    return NVal(ty = ri.fieldTys[idx], value = NLocal(name = ext))
  }
  val structTy = match v.ty { case NPtr(pointee) -> pointee; case _ -> panic("unreachable") }
  val fieldPtr = freshTmp(ctx)
  val fArgs: List[NArg] = newList()
  fArgs.add(NArg(ty = NI32, value = NLitInt(v = 0i64, ty = NI32)))
  fArgs.add(NArg(ty = NI32, value = NLitInt(v = (arcHeaderSlots + idx).toLong(), ty = NI32)))
  insns.add(NGEP(dest = fieldPtr, ty = structTy, ptr = v.value, indices = fArgs))
  val dest = freshTmp(ctx)
  insns.add(NLoad(dest = dest, ty = ri.fieldTys[idx], ptr = NLocal(name = fieldPtr)))
  NVal(ty = ri.fieldTys[idx], value = NLocal(name = dest))
}

func isByRefMode(m: in ParamMode): Bool {
  match m {
    case PMIn -> false
    case _ -> true
  }
}

/// The index of the last `.` in `s`, or -1 if none. Exported so the
/// bridge's reachability walk (`llvm_bridge.l`'s `registerFileFns`) can
/// split an extension-method-style declared name ("Identity.rawHandle")
/// into its trailing segment, mirroring this file's own `lowerUfcsCall`
/// resolution.
pub func lastDotIndex(s: in String): Int {
  var i = s.length - 1
  while i >= 0 {
    if Str.substring(s, i, 1) == "." {
      return i
    }
    i = i - 1
  }
  0 - 1
}

// ─────────────────────────────────────────────────────────────────────────────
// §10.5. Heap-type registration, destructors, and construction (Phase N2).
// ─────────────────────────────────────────────────────────────────────────────
func addRecKey(ctx: in Ctx, key: in String, ri: in NRecInfo): Unit {
  if not ctx.recordDefs.containsKey(key) {
    ctx.recordDefs.add(key, ri)
  }
}

func replaceRecKey(ctx: in Ctx, key: in String, ri: in NRecInfo): Unit {
  if ctx.recordDefs.containsKey(key) {
    match mapGet(ctx.recordDefs, key) {
      case Some(prior) -> {
        // Only replace the stub for the same declaration (first-wins
        // shadowing across packages must hold for bare names).
        if prior.irName != ri.irName {
          return
        }
      }
      case None -> {
      }
    }
    ctx.recordDefs.remove(key)
  }
  ctx.recordDefs.add(key, ri)
}

func addUnionKey(ctx: in Ctx, key: in String, ui: in NUnionInfo): Unit {
  if not ctx.unionDefs.containsKey(key) {
    ctx.unionDefs.add(key, ui)
  }
}

func replaceUnionKey(ctx: in Ctx, key: in String, ui: in NUnionInfo): Unit {
  if ctx.unionDefs.containsKey(key) {
    match mapGet(ctx.unionDefs, key) {
      case Some(prior) -> {
        if prior.irName != ui.irName {
          return
        }
      }
      case None -> {
      }
    }
    ctx.unionDefs.remove(key)
  }
  ctx.unionDefs.add(key, ui)
}

func recFieldsOf(decl: in RecordDecl): List[FieldDecl] {
  val fields: List[FieldDecl] = newList()
  var i = 0
  while i < decl.members.count {
    match decl.members[i] {
      case RMField(f) -> fields.add(f)
      case RMInvariant(_) -> {
      }
      case RMFunc(_) -> {
        // Methods in type bodies desugar to package functions (D037);
        // native lowering of record methods lands with the stdlib port.
      }
    }
    i = i + 1
  }
  fields
}

func unionFieldName(f: in UnionField, idx: in Int): String {
  match f {
    case UFNamed(name, _, _) -> name
    case UFPos(_, _) -> "_" + idx.toString()
  }
}

func unionFieldTy(f: in UnionField): TypeExpr {
  match f {
    case UFNamed(_, ty, _) -> ty
    case UFPos(ty, _) -> ty
  }
}

/// Literal Long value of a range bound expression, or None when the
/// bound is not an integer literal.
func rangeBoundLit(e: in Expr): Option[Long] {
  match e.kind {
    case ELiteral(lit) -> {
      match lit {
        case LInt(v, _, _) -> Some(value = v)
        case _ -> None
      }
    }
    case EPrefix(op, operand) -> {
      match op {
        case PreNeg -> {
          match rangeBoundLit(operand) {
            case Some(v) -> Some(value = 0i64 - v)
            case None -> None
          }
        }
        case _ -> None
      }
    }
    case EParen(inner) -> rangeBoundLit(inner)
    case _ -> None
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §10.4. By-value records (docs/67 §4.2).
// ─────────────────────────────────────────────────────────────────────────────
// A record with no `var` field whose fields are all by-value (scalars, enums,
// distinct types over those, and other by-value records) lowers to a plain LLVM
// struct VALUE: no ARC header, no heap allocation, no retain/release, no
// destructor.  The decision is made once per record declaration, before any
// layout is computed, so every other record's field types and every type
// mapping agree.  Records with a `var` field keep the shared heap form (D157);
// so do opaque types and the target of an `impl I for R` (an interface box
// holds a heap object).
record NByValState {
  decls: Map[String, RecordDecl]
  declPkgs: Map[String, String]
  distincts: Map[String, DistinctTypeDecl]
  distinctPkgs: Map[String, String]
  enums: Map[String, Bool]
  // Names that resolve to a non-record heap type, prefixed by kind: "r:" for a
  // protected type or generic record, "u:" for a union, "i:" for an interface.
  heapNames: Map[String, Bool]
  heapOnly: Map[String, Bool]
  results: Map[String, NRecInfo]
  failed: Map[String, Bool]
  visiting: Map[String, Bool]
  typeDefs: List[NTypeDefn]
  // `Ctx.reexportAlias`, for a field type written through a facade.
  reexportAlias: Map[String, String]
  // Non-generic unions: declarations by qualified and bare name, and the ones
  // that classify as inline (docs/67 §4.2) by IR name.
  unionDecls: Map[String, UnionDecl]
  unionPkgs: Map[String, String]
  uresults: Map[String, NUnionInfo]
  // Generic declarations by qualified and bare name (first wins, as the
  // generic registries), for classifying instantiated field types.
  genUnionDecls: Map[String, UnionDecl]
  genUnionPkgs: Map[String, String]
  genRecDecls: Map[String, RecordDecl]
  genRecPkgs: Map[String, String]
  // The generic instantiations classified by-value, in registration order:
  // their layouts and metadata, registered with the other by-value types
  // before any layout, exactly as codegen's lazy instantiation would.
  instRecs: List[NRecInfo]
  instUnions: List[NUnionInfo]
  instMetaNames: List[String]
  instMetaInfos: List[NInstInfo]
}

/// Fill `heapOnly` (`Ctx.heapOnlyRecs`) with the package-qualified names of
/// the records that keep the heap form whatever their fields: opaque types.
/// An `impl I for R` target is classified like any record: a by-value one is
/// boxed when it is upcast to the interface (`buildIfaceBox`), and its vtable
/// slots are thunks that read it out of the box (#8010).
func fillHeapOnlyRecs(heapOnly: in Map[String, Bool], units: in List[CodegenUnit]): Unit {
  for u in units {
    for n in u.opaqueNames {
      putOnce(heapOnly, u.pkgName + "." + n)
    }
  }
  // A union that is the target of an `impl` stays a heap object (#9470): its vtable is laid out like a record's,
  // over the union pointer, where an inline union is a value with no object to hand an interface box.
  for u in units {
    for decl in u.impls {
      val targetName = match implTargetRecordName(decl.target) {
        case Some(n) -> Some(value = n)
        case None -> genericImplTargetRecord(decl.target)
      }
      match targetName {
        case None -> ()
        case Some(name) -> {
          for uu in units {
            for ud in uu.unions {
              if ud.name == name {
                putOnce(heapOnly, uu.pkgName + "." + ud.name)
              }
            }
          }
        }
      }
    }
  }
}

func isHeapOnlyRec(ctx: in Ctx, pkg: in String, name: in String): Bool {
  ctx.heapOnlyRecs.containsKey(pkg + "." + name)
}

func recordHasVarField(rd: in RecordDecl): Bool {
  if rd.isRef {
    return true
  }
  for f in recFieldsOf(rd) {
    if f.isMutable {
      return true
    }
  }
  false
}

/// A field type that keeps a record by-value once resolved: a scalar, a
/// Unit placeholder, or another by-value record's struct value.
func isByValueFieldNType(t: in NType): Bool {
  match t {
    case NArray(e, _) -> isByValueFieldNType(e)
    case NI1 -> true
    case NI8 -> true
    case NI32 -> true
    case NI64 -> true
    case NFloat -> true
    case NDouble -> true
    case NVoid -> true
    case NStruct(_, _) -> true
    case _ -> false
  }
}

func byValuePathKey(st: in NByValState, pkg: in String, path: in ModulePath): String {
  if path.segments.count == 1 {
    pkg + "." + path.segments[0]
  } else {
    reexportCanonical(st.reexportAlias, modulePathJoin(path.segments))
  }
}

/// The NType of a by-value field written as `te`, as a zero- or one-element
/// list (empty: the field is not by-value, so the record keeps the heap form).
func classifyByValueField(st: in NByValState, pkg: in String, te: in TypeExpr): List[NType] {
  val noNames: List[String] = newList()
  val noTys: List[NType] = newList()
  classifyByValueFieldEnv(st, pkg, te, noNames, noTys)
}

/// `classifyByValueField` under a generic environment: `envNames[i]` stands for
/// the by-value type `envTys[i]` (the substituted arguments of an instantiation).
func classifyByValueFieldEnv(
  st: in NByValState,
  pkg: in String,
  te: in TypeExpr,
  envNames: in List[String],
  envTys: in List[NType],
): List[NType] {
  val res: List[NType] = newList()
  match te.kind {
    case TParen(inner) -> return classifyByValueFieldEnv(st, pkg, inner, envNames, envTys)
    case TRefined(under, _) -> return classifyByValueFieldEnv(st, pkg, TypeExpr(kind = TRef(path = under), span = te.span), envNames, envTys)
    case TUnit -> {
      res.add(NVoid)
      return res
    }
    case TGenericApp(head, args) -> return classifyGenericApp(st, pkg, head, args, envNames, envTys)
    // `array[N, T]` of a by-value element is itself by-value (D167).
    case TArray(size, elem) -> {
      match arrayLenOfSize(size) {
        case Some(n) -> {
          val ft = classifyByValueFieldEnv(st, pkg, elem, envNames, envTys)
          if ft.count == 1 and isByValueFieldNType(ft[0]) and not isVoidNType(ft[0]) {
            res.add(NArray(elem = ft[0], size = n))
          }
        }
        case None -> ()
      }
      return res
    }
    case TRef(path) -> {
      if path.segments.count == 1 {
        val ei = envIndexOf(envNames, path.segments[0])
        if ei >= 0 {
          res.add(envTys[ei])
          return res
        }
      }
      val joined = byValuePathKey(st, pkg, path)
      val bare = lastSeg(path)
      // The same precedence as `lookupHeapType`: records (protected types
      // included), unions, enums, distinct types, interfaces — each tried by
      // the qualified name, then the bare one — before the scalar names.
      var declKey = ""
      if st.decls.containsKey(joined) {
        declKey = joined
      } else if st.heapNames.containsKey("r:" + joined) {
        return res
      } else if st.decls.containsKey(bare) {
        declKey = bare
      } else if st.heapNames.containsKey("r:" + bare) {
        return res
      }
      if declKey.length > 0 {
        val rd = st.decls[declKey]
        val rpkg = st.declPkgs[declKey]
        if classifyByValueRecord(st, rpkg, rd) {
          val ri = st.results[rpkg + "." + rd.name]
          res.add(NStruct(name = ri.irName, fields = layoutFieldTys(ri.fieldTys)))
        }
        return res
      }
      var unionKey = ""
      if st.unionDecls.containsKey(joined) {
        unionKey = joined
      } else if st.unionDecls.containsKey(bare) {
        unionKey = bare
      }
      if unionKey.length > 0 {
        val ud = st.unionDecls[unionKey]
        val upkg = st.unionPkgs[unionKey]
        if classifyInlineUnion(st, upkg, ud) {
          val ui = st.uresults[upkg + "." + ud.name]
          res.add(NStruct(name = ui.irName, fields = unionInlineFields(ui.payloadWords)))
        }
        return res
      }
      if st.enums.containsKey(joined) or st.enums.containsKey(bare) {
        res.add(NI32)
        return res
      }
      var distKey = ""
      if st.distincts.containsKey(joined) {
        distKey = joined
      } else if st.distincts.containsKey(bare) {
        distKey = bare
      }
      if distKey.length > 0 {
        val dd = st.distincts[distKey]
        match dd.generics {
          case Some(_) -> return res
          case None -> return classifyByValueField(st, st.distinctPkgs[distKey], dd.underlying)
        }
      }
      if st.heapNames.containsKey("i:" + joined) or st.heapNames.containsKey("i:" + bare) {
        return res
      }
      if bare == "Int" or bare == "Char" or bare == "UInt" {
        res.add(NI32)
      } else if bare == "Long" or bare == "ULong" {
        res.add(NI64)
      } else if bare == "Double" {
        res.add(NDouble)
      } else if bare == "Float" {
        res.add(NFloat)
      } else if bare == "Bool" {
        res.add(NI1)
      } else if bare == "Byte" {
        res.add(NI8)
      }
      res
    }
    case _ -> res
  }
}

/// Classify one non-generic record declaration; a by-value record's full
/// `NRecInfo` lands in `st.results` and its struct definition in `st.typeDefs`
/// (nested by-value records first, so a definition never precedes the ones it
/// embeds).
/// A foreign record's field: the by-value classification, plus `NativePtr[T]`
/// as a raw pointer (a foreign record is a C struct, so a pointer field keeps
/// it by-value; an ordinary record holding one stays on the heap).
func classifyForeignField(st: in NByValState, pkg: in String, te: in TypeExpr): List[NType] {
  match te.kind {
    case TParen(inner) -> return classifyForeignField(st, pkg, inner)
    // A callback is stored as a function pointer; a `NativeUserdata` is a `void*`.
    case TFunction(_, _) -> {
      val fp: List[NType] = newList()
      fp.add(NPtr(pointee = NI8))
      return fp
    }
    case TRef(path) -> if lastSeg(path) == "NativeUserdata" {
      val ud: List[NType] = newList()
      ud.add(NPtr(pointee = NI8))
      return ud
    }
    case TGenericApp(head, args) -> if lastSeg(head) == "NativePtr" and args.count == 1 {
      val res: List[NType] = newList()
      match args[0] {
        case TAType(inner) -> {
          val it = classifyByValueField(st, pkg, inner)
          if it.count == 1 {
            res.add(NPtr(pointee = it[0]))
          } else {
            res.add(NPtr(pointee = NI8))
          }
        }
        case TAValue(_) -> ()
      }
      return res
    }
    case _ -> ()
  }
  classifyByValueField(st, pkg, te)
}

func classifyByValueRecord(st: in NByValState, pkg: in String, rd: in RecordDecl): Bool {
  val irName = pkg + "." + rd.name
  if st.results.containsKey(irName) {
    return true
  }
  if st.failed.containsKey(irName) or st.visiting.containsKey(irName) {
    return false
  }
  match rd.generics {
    case Some(_) -> return false
    case None -> {
    }
  }
  if recordHasVarField(rd) or st.heapOnly.containsKey(irName) {
    st.failed.add(irName, true)
    return false
  }
  val fields = recFieldsOf(rd)
  if fields.count == 0 and rd.isForeign {
    panic("Lyric.LlvmCodegen: foreign record '" + irName + "' has no fields: a C struct needs at least one")
  }
  if fields.count == 0 {
    st.failed.add(irName, true)
    return false
  }
  st.visiting.add(irName, true)
  val names: List[String] = newList()
  val tys: List[NType] = newList()
  val dflts: List[Option[Expr]] = newList()
  var ok = true
  var i = 0
  while i < fields.count and ok {
    val ft = if rd.isForeign {
      classifyForeignField(st, pkg, fields[i].ty)
    } else {
      classifyByValueField(st, pkg, fields[i].ty)
    }
    if ft.count == 0 {
      if rd.isForeign {
        panic(
          "Lyric.LlvmCodegen: field '" + fields[i].name + "' of foreign record '" + irName +
            "' has no C layout on --target native"
        )
      }
      ok = false
    } else {
      names.add(fields[i].name)
      tys.add(ft[0])
      dflts.add(fields[i].dflt)
    }
    i = i + 1
  }
  st.visiting.remove(irName)
  if not ok {
    st.failed.add(irName, true)
    return false
  }
  val callbackTys: List[Option[TypeExpr]] = newList()
  if rd.isForeign {
    for f in fields {
      match f.ty.kind {
        case TFunction(_, _) -> callbackTys.add(Some(value = f.ty))
        case _ -> {
          val none: Option[TypeExpr] = None
          callbackTys.add(none)
        }
      }
    }
  }
  st.results.add(
    irName,
    NRecInfo(
      irName = irName,
      fieldNames = names,
      fieldTys = tys,
      fieldDefaults = dflts,
      declPkg = pkg,
      byValue = true,
      fieldCallbackTys = callbackTys
    )
  )
  st.typeDefs.add(NTypeDefn(name = irName, fields = layoutFieldTys(tys)))
  true
}

/// A generic application written as a field type: resolved like
/// `typeToNEnvOpt` (generic unions, then generic records, by the written name
/// then the bare one) and, when every argument is by-value, instantiated and
/// classified by the per-instantiation rule, so a record or union holding
/// `Option[Vec3]` or `Option[Int]` embeds it inline.
func classifyGenericApp(
  st: in NByValState,
  pkg: in String,
  head: in ModulePath,
  args: in List[TypeArg],
  envNames: in List[String],
  envTys: in List[NType],
): List[NType] {
  val res: List[NType] = newList()
  val joined = reexportCanonical(st.reexportAlias, modulePathJoin(head.segments))
  val bare = lastSeg(head)
  if bare == "NativePtr" or bare == "NativeWeak" {
    return res
  }
  val argTys: List[NType] = newList()
  for a in args {
    match a {
      case TAType(inner) -> {
        val ft = classifyByValueFieldEnv(st, pkg, inner, envNames, envTys)
        if ft.count == 0 {
          return res
        }
        argTys.add(ft[0])
      }
      case TAValue(_) -> return res
    }
  }
  var uKey = ""
  if st.genUnionDecls.containsKey(joined) {
    uKey = joined
  } else if st.genUnionDecls.containsKey(bare) {
    uKey = bare
  }
  if uKey.length > 0 {
    val ud = st.genUnionDecls[uKey]
    val upkg = st.genUnionPkgs[uKey]
    val gkey = upkg + "." + ud.name
    val instName = instIrName(gkey, argTys)
    if classifyGenericUnionInst(st, upkg, gkey, ud, instName, argTys) {
      val ui = st.uresults[instName]
      res.add(NStruct(name = instName, fields = unionInlineFields(ui.payloadWords)))
    }
    return res
  }
  var rKey = ""
  if st.genRecDecls.containsKey(joined) {
    rKey = joined
  } else if st.genRecDecls.containsKey(bare) {
    rKey = bare
  }
  if rKey.length > 0 {
    val rd = st.genRecDecls[rKey]
    val rpkg = st.genRecPkgs[rKey]
    val gkey = rpkg + "." + rd.name
    val instName = instIrName(gkey, argTys)
    if classifyGenericRecordInst(st, rpkg, gkey, rd, instName, argTys) {
      val ri = st.results[instName]
      res.add(NStruct(name = instName, fields = layoutFieldTys(ri.fieldTys)))
    }
  }
  res
}

func recordInstMeta(st: in NByValState, instName: in String, gkey: in String, argTys: in List[NType]): Unit {
  st.instMetaNames.add(instName)
  st.instMetaInfos.add(NInstInfo(gkey = gkey, argTys = argTys))
}

/// One instantiation of a generic union: inline when it is not an `impl`
/// target and every case field, with the arguments substituted, is by-value.
func classifyGenericUnionInst(
  st: in NByValState,
  pkg: in String,
  gkey: in String,
  ud: in UnionDecl,
  instName: in String,
  argTys: in List[NType],
): Bool {
  if st.uresults.containsKey(instName) {
    return true
  }
  if st.failed.containsKey(instName) or st.visiting.containsKey(instName) {
    return false
  }
  val envNames = genericParamNamesOf(ud.generics)
  if envNames.count != argTys.count or st.heapOnly.containsKey(pkg + "." + ud.name) {
    st.failed.add(instName, true)
    return false
  }
  st.visiting.add(instName, true)
  val cases: List[NUnionCaseInfo] = newList()
  var maxBytes = 0
  var ok = true
  var ci = 0
  while ci < ud.cases.count and ok {
    val cd = ud.cases[ci]
    val names: List[String] = newList()
    val tys: List[NType] = newList()
    var fi = 0
    while fi < cd.fields.count and ok {
      val ft = classifyByValueFieldEnv(st, pkg, unionFieldTy(cd.fields[fi]), envNames, argTys)
      if ft.count == 0 {
        ok = false
      } else {
        names.add(unionFieldName(cd.fields[fi], fi))
        tys.add(ft[0])
      }
      fi = fi + 1
    }
    if ok {
      val sz = stStructSize(st, layoutFieldTys(tys))
      if sz > maxBytes {
        maxBytes = sz
      }
      cases.add(NUnionCaseInfo(name = cd.name, fieldNames = names, fieldTys = tys))
    }
    ci = ci + 1
  }
  st.visiting.remove(instName)
  if not ok {
    st.failed.add(instName, true)
    return false
  }
  val words = (maxBytes + 7) / 8
  val ui = NUnionInfo(irName = instName, cases = cases, payloadWords = words, inline = true)
  st.uresults.add(instName, ui)
  st.instUnions.add(ui)
  recordInstMeta(st, instName, gkey, argTys)
  st.typeDefs.add(NTypeDefn(name = instName, fields = unionInlineFields(words)))
  for c in cases {
    if c.fieldTys.count > 0 {
      st.typeDefs.add(NTypeDefn(name = casePayloadStructName(ui, c.name), fields = layoutFieldTys(c.fieldTys)))
    }
  }
  true
}

/// One instantiation of a generic record: by-value when it has no `var` field,
/// at least one field, is not an `impl` target, and every field is by-value.
func classifyGenericRecordInst(
  st: in NByValState,
  pkg: in String,
  gkey: in String,
  rd: in RecordDecl,
  instName: in String,
  argTys: in List[NType],
): Bool {
  if st.results.containsKey(instName) {
    return true
  }
  if st.failed.containsKey(instName) or st.visiting.containsKey(instName) {
    return false
  }
  val envNames = genericParamNamesOf(rd.generics)
  val fields = recFieldsOf(rd)
  if envNames.count != argTys.count or fields.count == 0 or recordHasVarField(rd) or st.heapOnly.containsKey(pkg + "." + rd.name) {
    st.failed.add(instName, true)
    return false
  }
  st.visiting.add(instName, true)
  val names: List[String] = newList()
  val tys: List[NType] = newList()
  val dflts: List[Option[Expr]] = newList()
  var ok = true
  var i = 0
  while i < fields.count and ok {
    val ft = classifyByValueFieldEnv(st, pkg, fields[i].ty, envNames, argTys)
    if ft.count == 0 {
      ok = false
    } else {
      names.add(fields[i].name)
      tys.add(ft[0])
      dflts.add(fields[i].dflt)
    }
    i = i + 1
  }
  st.visiting.remove(instName)
  if not ok {
    st.failed.add(instName, true)
    return false
  }
  val ri = NRecInfo(
    irName = instName,
    fieldNames = names,
    fieldTys = tys,
    fieldDefaults = dflts,
    declPkg = pkg,
    byValue = true
  )
  st.results.add(instName, ri)
  st.instRecs.add(ri)
  recordInstMeta(st, instName, gkey, argTys)
  st.typeDefs.add(NTypeDefn(name = instName, fields = layoutFieldTys(tys)))
  true
}

/// Size and alignment of a by-value field type during classification, before
/// the registries exist (the same C rules as `sizeOfN`/`alignOfN`).
func stSizeOf(st: in NByValState, t: in NType): Int {
  match t {
    case NI1 -> 1
    case NI8 -> 1
    case NI32 -> 4
    case NI64 -> 8
    case NDouble -> 8
    case NFloat -> 4
    case NVoid -> 1
    case NArray(elem, size) -> stSizeOf(st, elem) * size
    case NStruct(name, _) -> {
      if st.uresults.containsKey(name) {
        return 8 + 8 * st.uresults[name].payloadWords
      }
      stStructSize(st, layoutFieldTys(st.results[name].fieldTys))
    }
    case _ -> panic("Lyric.LlvmCodegen: internal — unsizable by-value field type")
  }
}

func stAlignOf(st: in NByValState, t: in NType): Int {
  match t {
    case NArray(elem, _) -> stAlignOf(st, elem)
    case NStruct(name, _) -> {
      if st.uresults.containsKey(name) {
        return 8
      }
      val fields = layoutFieldTys(st.results[name].fieldTys)
      var maxA = 1
      for f in fields {
        val a = stAlignOf(st, f)
        if a > maxA {
          maxA = a
        }
      }
      maxA
    }
    case _ -> stSizeOf(st, t)
  }
}

func stStructSize(st: in NByValState, fields: in List[NType]): Int {
  var off = 0
  var maxA = 1
  for f in fields {
    val a = stAlignOf(st, f)
    if a > maxA {
      maxA = a
    }
    off = roundUpTo(off, a)
    off = off + stSizeOf(st, f)
  }
  roundUpTo(off, maxA)
}

/// Classify one non-generic union declaration: inline when no `impl` targets
/// it and every case payload field is by-value (scalars, enums, distinct
/// types, by-value records, other inline unions).  A union that holds itself,
/// directly or through another union, is a cycle and stays heap.  The full
/// `NUnionInfo` lands in `st.uresults` and its struct definitions in
/// `st.typeDefs`, inner types first.
func classifyInlineUnion(st: in NByValState, pkg: in String, ud: in UnionDecl): Bool {
  val irName = pkg + "." + ud.name
  if st.uresults.containsKey(irName) {
    return true
  }
  if st.failed.containsKey(irName) or st.visiting.containsKey(irName) {
    return false
  }
  match ud.generics {
    case Some(_) -> return false
    case None -> {
    }
  }
  if st.heapOnly.containsKey(irName) {
    st.failed.add(irName, true)
    return false
  }
  st.visiting.add(irName, true)
  val cases: List[NUnionCaseInfo] = newList()
  var maxBytes = 0
  var ok = true
  var ci = 0
  while ci < ud.cases.count and ok {
    val cd = ud.cases[ci]
    val names: List[String] = newList()
    val tys: List[NType] = newList()
    var fi = 0
    while fi < cd.fields.count and ok {
      val ft = classifyByValueField(st, pkg, unionFieldTy(cd.fields[fi]))
      if ft.count == 0 {
        ok = false
      } else {
        names.add(unionFieldName(cd.fields[fi], fi))
        tys.add(ft[0])
      }
      fi = fi + 1
    }
    if ok {
      val sz = stStructSize(st, layoutFieldTys(tys))
      if sz > maxBytes {
        maxBytes = sz
      }
      cases.add(NUnionCaseInfo(name = cd.name, fieldNames = names, fieldTys = tys))
    }
    ci = ci + 1
  }
  st.visiting.remove(irName)
  if not ok {
    st.failed.add(irName, true)
    return false
  }
  val words = (maxBytes + 7) / 8
  val ui = NUnionInfo(irName = irName, cases = cases, payloadWords = words, inline = true)
  st.uresults.add(irName, ui)
  st.typeDefs.add(NTypeDefn(name = irName, fields = unionInlineFields(words)))
  for c in cases {
    if c.fieldTys.count > 0 {
      st.typeDefs.add(NTypeDefn(name = casePayloadStructName(ui, c.name), fields = layoutFieldTys(c.fieldTys)))
    }
  }
  true
}

/// Classify every non-generic record of the bundle; the by-value records'
/// `NRecInfo`s land in the result's `results` (by IR name) and their struct
/// definitions are appended to `typeDefs`.
func putOnce(m: in Map[String, Bool], key: in String): Unit {
  if not m.containsKey(key) {
    m.add(key, true)
  }
}

func classifyByValueRecords(
  heapOnly: in Map[String, Bool], units: in List[CodegenUnit], typeDefs: in List[NTypeDefn]
): NByValState {
  val st = NByValState(
    decls = newMap(),
    declPkgs = newMap(),
    distincts = newMap(),
    distinctPkgs = newMap(),
    enums = newMap(),
    heapNames = newMap(),
    heapOnly = heapOnly,
    results = newMap(),
    failed = newMap(),
    visiting = newMap(),
    typeDefs = typeDefs,
    reexportAlias = buildReexportAlias(units),
    unionDecls = newMap(),
    unionPkgs = newMap(),
    uresults = newMap(),
    genUnionDecls = newMap(),
    genUnionPkgs = newMap(),
    genRecDecls = newMap(),
    genRecPkgs = newMap(),
    instRecs = newList(),
    instUnions = newList(),
    instMetaNames = newList(),
    instMetaInfos = newList()
  )
  for u in units {
    for rd in u.records {
      match rd.generics {
        case Some(_) -> {
          // Resolved through the generic registry, never `recordDefs`.
          continue
        }
        case None -> {
        }
      }
      if not st.decls.containsKey(u.pkgName + "." + rd.name) {
        st.decls.add(u.pkgName + "." + rd.name, rd)
        st.declPkgs.add(u.pkgName + "." + rd.name, u.pkgName)
      }
      if not st.decls.containsKey(rd.name) {
        st.decls.add(rd.name, rd)
        st.declPkgs.add(rd.name, u.pkgName)
      }
    }
    for dd in u.distincts {
      if not st.distincts.containsKey(u.pkgName + "." + dd.name) {
        st.distincts.add(u.pkgName + "." + dd.name, dd)
        st.distinctPkgs.add(u.pkgName + "." + dd.name, u.pkgName)
      }
      if not st.distincts.containsKey(dd.name) {
        st.distincts.add(dd.name, dd)
        st.distinctPkgs.add(dd.name, u.pkgName)
      }
    }
    for gd in u.records {
      match gd.generics {
        case Some(_) -> {
          if not st.genRecDecls.containsKey(u.pkgName + "." + gd.name) {
            st.genRecDecls.add(u.pkgName + "." + gd.name, gd)
            st.genRecPkgs.add(u.pkgName + "." + gd.name, u.pkgName)
          }
          if not st.genRecDecls.containsKey(gd.name) {
            st.genRecDecls.add(gd.name, gd)
            st.genRecPkgs.add(gd.name, u.pkgName)
          }
        }
        case None -> {
        }
      }
    }
    for gu in u.unions {
      match gu.generics {
        case Some(_) -> {
          if not st.genUnionDecls.containsKey(u.pkgName + "." + gu.name) {
            st.genUnionDecls.add(u.pkgName + "." + gu.name, gu)
            st.genUnionPkgs.add(u.pkgName + "." + gu.name, u.pkgName)
          }
          if not st.genUnionDecls.containsKey(gu.name) {
            st.genUnionDecls.add(gu.name, gu)
            st.genUnionPkgs.add(gu.name, u.pkgName)
          }
        }
        case None -> {
        }
      }
    }
    for ed in u.enums {
      putOnce(st.enums, u.pkgName + "." + ed.name)
      putOnce(st.enums, ed.name)
    }
    for ud in u.unions {
      match ud.generics {
        case Some(_) -> {
        }
        case None -> {
          if not st.unionDecls.containsKey(u.pkgName + "." + ud.name) {
            st.unionDecls.add(u.pkgName + "." + ud.name, ud)
            st.unionPkgs.add(u.pkgName + "." + ud.name, u.pkgName)
          }
          if not st.unionDecls.containsKey(ud.name) {
            st.unionDecls.add(ud.name, ud)
            st.unionPkgs.add(ud.name, u.pkgName)
          }
        }
      }
    }
    for pd in u.protecteds {
      putOnce(st.heapNames, "r:" + u.pkgName + "." + pd.name)
      putOnce(st.heapNames, "r:" + pd.name)
    }
    for idl in u.interfaces {
      putOnce(st.heapNames, "i:" + u.pkgName + "." + idl.name)
      putOnce(st.heapNames, "i:" + idl.name)
    }
  }
  for u in units {
    for rd in u.records {
      val _ = classifyByValueRecord(st, u.pkgName, rd)
    }
    for ud in u.unions {
      val _ = classifyInlineUnion(st, u.pkgName, ud)
    }
  }
  st
}

/// Whether a generic record instantiated at `argTys` is by-value: no `var`
/// field, not opaque / interface-implementing, and every instantiated field a
/// by-value type.
func genericRecordByValue(ctx: in Ctx, gkey: in String, rd: in RecordDecl, tys: in List[NType]): Bool {
  val pkg = match mapGet(ctx.genericDeclPkg, gkey) { case Some(p) -> p; case None -> "" }
  if recordHasVarField(rd) or isHeapOnlyRec(ctx, pkg, rd.name) or tys.count == 0 {
    return false
  }
  for t in tys {
    if not isByValueFieldNType(t) {
      return false
    }
  }
  true
}

// ─────────────────────────────────────────────────────────────────────────────
// `array[N, T]` (D167, docs/67 §4.3).
//
// `Lyric.ContractElaborator.lowerArrays` has already lowered bounds checks (a
// panic before the access), `.length`, `for`, `==` and `.toSlice()`; what is
// left for the backend is the type, the literal, the element read and write, and
// the three intrinsics (`arrayFillIntrinsic`, `arrayCopyIntrinsic`,
// `arrayUncheckedIntrinsic`).
// ─────────────────────────────────────────────────────────────────────────────
/// The integer a (possibly parenthesised, possibly negated) literal expression is.
func literalIntOfExpr(e: in Expr): Option[Int] {
  match e.kind {
    case ELiteral(lit) -> match lit { case LInt(v, _, _) -> Some(value = v.toInt()); case _ -> None }
    case EParen(inner) -> literalIntOfExpr(inner)
    case EPrefix(op, operand) -> match op {
      case PreNeg -> match literalIntOfExpr(operand) {
        case Some(v) -> Some(value = 0 - v)
        case None -> None
      }
      case _ -> None
    }
    case _ -> None
  }
}

/// The compile-time length written in an `array[N, T]` type: an integer
/// literal.  The pipeline rewrites every length it resolved (a constant, an
/// expression that folds) to its literal before a backend runs, so codegen
/// never looks a name up.
func arrayLenOfSize(size: in TypeArg): Option[Int] {
  match size {
    case TAValue(ve) -> literalIntOfExpr(ve)
    case TAType(_) -> None
  }
}

/// `array[N, T]`: the inline LLVM array `[N x T]` when `T` is by-value, so an
/// array of by-value elements is itself by-value (and can sit in a by-value
/// record, with no allocation); otherwise the reference-counted `List`
/// representation, which shares its index, assignment and iteration paths.
func arrayNType(ctx: in Ctx, size: in TypeArg, el: in NType): Option[NType] {
  match arrayLenOfSize(size) {
    case Some(n) -> if isByValueFieldNType(el) and not isVoidNType(el) {
      Some(value = NArray(elem = el, size = n))
    } else {
      Some(value = listNType(ctx, el))
    }
    case None -> None
  }
}

/// An aggregate stored by value that a `List` / `Map` / `Task` slot holds boxed:
/// a by-value record or union's struct, or an inline array.
func isBoxedValueNType(t: in NType): Bool {
  match t {
    case NStruct(_, _) -> true
    case NArray(_, _) -> true
    case _ -> false
  }
}

/// True when `t` is a by-value record's struct value (never a pointer): a bare
/// named struct appears as a value type for by-value records only.
func isByValueStructNType(t: in NType): Bool {
  match t {
    case NStruct(_, _) -> true
    case _ -> false
  }
}

func byValueRecName(t: in NType): String {
  match t {
    case NStruct(name, _) -> name
    case _ -> ""
  }
}

/// A unit's type declarations by name.
func unitTypeDecls(u: in CodegenUnit): Map[String, Tir.TTypeDecl] {
  val res: Map[String, Tir.TTypeDecl] = newMap()
  for d in u.typeDecls {
    res[d.name] = d
  }
  res
}

/// The declaration of `name` in `decls`, or None.  A value-generic record's specialisation (`Ring__V3`, D169)
/// has no declaration of its own: it is the generic one instantiated at the lengths its name carries.
func declOfName(decls: in Map[String, Tir.TTypeDecl], name: in String): Option[Tir.TTypeDecl] {
  match mapGet(decls, name) {
    case Some(d) -> return Some(value = d)
    case None -> ()
  }
  val parts = Str.split(name, "__V")
  if parts.length < 2 {
    return None
  }
  val base = match mapGet(decls, parts[0]) { case Some(d) -> d; case None -> return None }
  val args: List[Tir.Ty] = newList()
  var next = 1
  var i = 0
  while i < base.typeParams.count {
    match base.typeParams[i].valueTy {
      case Some(_) -> {
        if next >= parts.length {
          return None
        }
        val len = match Parse.tryParseInt(parts[next]) { case Ok(n) -> n; case Err(_) -> return None }
        args.add(Tir.TLen(n = len))
        next = next + 1
      }
      case None -> return None
    }
    i = i + 1
  }
  if next != parts.length {
    return None
  }
  match Tir.instantiateTypeDecl(base, args) {
    case Ok(d) -> Some(value = d)
    case Err(why) -> panic("error[N0034]: internal: the specialisation '" + name + "': " + why)
  }
}

func requireDecl(decls: in Map[String, Tir.TTypeDecl], pkg: in String, name: in String): Tir.TTypeDecl {
  match declOfName(decls, name) {
    case Some(d) -> d
    case None -> panic("error[N0034]: internal: no typed declaration of '" + pkg + "." + name + "'")
  }
}

/// Register every non-generic record/union/enum/distinct declaration in
/// the bundle.  Two phases: names first (so pointer-typed fields can
/// reference any registered type, including cyclically), then field
/// layouts, IR type definitions, and synthesised destructors.
func registerHeapTypes(
  ctx: in Ctx, units: in List[CodegenUnit], typeDefs: in List[NTypeDefn], fns: in List[NFunc]
): Unit {
  fillHeapOnlyRecs(ctx.heapOnlyRecs, units)
  for u in units {
    for k in mapKeys(u.nativeDtors) {
      match mapGet(u.nativeDtors, k) {
        case Some(sym) -> ctx.nativeDtors.add(u.pkgName + "." + k, sym)
        case None -> ()
      }
    }
  }
  val byValState = classifyByValueRecords(ctx.heapOnlyRecs, units, typeDefs)
  val byVal = byValState.results
  val byValU = byValState.uresults
  // Generic instantiations classified by-value are registered up front, like
  // the non-generic ones, so a later lazy instantiation finds them.
  for ri in byValState.instRecs {
    ctx.recordDefs.add(ri.irName, ri)
  }
  for ui in byValState.instUnions {
    ctx.unionDefs.add(ui.irName, ui)
  }
  var mi = 0
  while mi < byValState.instMetaNames.count {
    ctx.instMeta.add(byValState.instMetaNames[mi], byValState.instMetaInfos[mi])
    mi = mi + 1
  }
  // Phase A: allocate names.
  var ui = 0
  while ui < units.count {
    val u = units[ui]
    var ri = 0
    while ri < u.records.count {
      val rd = u.records[ri]
      match rd.generics {
        case Some(_) -> registerGenericRecord(ctx, u.pkgName, rd)
        case None -> {
          for cf in recFieldsOf(rd) {
            if isCharTypeExpr(cf.ty) {
              ctx.recFieldChars[u.pkgName + "." + rd.name + "." + cf.name] = true
            }
          }
          val emptyNames: List[String] = newList()
          val emptyTys: List[NType] = newList()
          val emptyDflts: List[Option[Expr]] = newList()
          // A by-value record is registered with its full layout up front, so
          // other layouts (union payload sizes, other records' fields) can
          // size and name it before Phase B reaches its declaration.
          val stub = match mapGet(byVal, u.pkgName + "." + rd.name) {
            case Some(full) -> full
            case None -> NRecInfo(
              irName = u.pkgName + "." + rd.name,
              fieldNames = emptyNames,
              fieldTys = emptyTys,
              fieldDefaults = emptyDflts,
              byValue = false
            )
          }
          addRecKey(ctx, u.pkgName + "." + rd.name, stub)
          addRecKey(ctx, rd.name, stub)
        }
      }
      ri = ri + 1
    }
    var ci = 0
    while ci < u.unions.count {
      val ud = u.unions[ci]
      match ud.generics {
        case Some(_) -> registerGenericUnion(ctx, u.pkgName, ud)
        case None -> {
          val emptyCases: List[NUnionCaseInfo] = newList()
          // An inline union is registered with its full layout up front, like a
          // by-value record.
          val stub = match mapGet(byValU, u.pkgName + "." + ud.name) {
            case Some(full) -> full
            case None -> NUnionInfo(
              irName = u.pkgName + "." + ud.name,
              cases = emptyCases,
              payloadWords = 0,
              inline = false
            )
          }
          addUnionKey(ctx, u.pkgName + "." + ud.name, stub)
          addUnionKey(ctx, ud.name, stub)
        }
      }
      ci = ci + 1
    }
    // Protected types (N3.4) are record-shaped, so they share the record
    // stub registry — allocates the name before field layouts (Phase B)
    // resolve, same as records above.
    var pdi = 0
    while pdi < u.protecteds.count {
      val pd = u.protecteds[pdi]
      match pd.generics {
        case Some(_) -> registerGenericProtected(ctx, u.pkgName, pd)
        case None -> {
          val emptyNames: List[String] = newList()
          val emptyTys: List[NType] = newList()
          val emptyDflts: List[Option[Expr]] = newList()
          val stub = NRecInfo(
            irName = u.pkgName + "." + pd.name,
            fieldNames = emptyNames,
            fieldTys = emptyTys,
            fieldDefaults = emptyDflts,
            byValue = false
          )
          addRecKey(ctx, u.pkgName + "." + pd.name, stub)
          addRecKey(ctx, pd.name, stub)
        }
      }
      pdi = pdi + 1
    }
    var gfi = 0
    while gfi < u.fns.count {
      val gfn = u.fns[gfi]
      match gfn.generics {
        case Some(_) -> {
          val akey = "/" + gfn.params.count.toString()
          if not ctx.genericFnDefs.containsKey(u.pkgName + "." + gfn.name + akey) {
            ctx.genericFnDefs.add(u.pkgName + "." + gfn.name + akey, gfn)
            ctx.genericFnPkg.add(u.pkgName + "." + gfn.name + akey, u.pkgName)
          }
          if not ctx.genericFnDefs.containsKey(gfn.name + akey) {
            ctx.genericFnDefs.add(gfn.name + akey, gfn)
            if not ctx.genericFnPkg.containsKey(gfn.name + akey) {
              ctx.genericFnPkg.add(gfn.name + akey, u.pkgName)
            }
          }
        }
        case None -> {
        }
      }
      gfi = gfi + 1
    }
    var ei = 0
    while ei < u.enums.count {
      val ed = u.enums[ei]
      if not ctx.enumDefs.containsKey(ed.name + ".__enum") {
        ctx.enumDefs.add(ed.name + ".__enum", 0)
      }
      if not ctx.enumDefs.containsKey(u.pkgName + "." + ed.name + ".__enum") {
        ctx.enumDefs.add(u.pkgName + "." + ed.name + ".__enum", 0)
      }
      var eci = 0
      while eci < ed.cases.count {
        val caseKey = ed.name + "." + ed.cases[eci].name
        if not ctx.enumDefs.containsKey(caseKey) {
          ctx.enumDefs.add(caseKey, eci)
        }
        val qKey = u.pkgName + "." + caseKey
        val enumSeenBefore = ctx.enumDefs.containsKey(qKey)
        if not enumSeenBefore {
          ctx.enumDefs.add(qKey, eci)
        }
        // Bare case name (#6589): a reference with no qualifying prefix
        // at all (`Http1_1` rather than `HttpVersion.Http1_1`), whether
        // in the same file or a different package — the common idiom
        // for a value assigned against an explicit type annotation
        // (`var v: HttpVersion = Http1_1`) or returned as a function's
        // trailing block value. Mirrors `Msil.Codegen.registerEnumDeclMsil`'s
        // `cn` key exactly, including its first-wins collision policy
        // across the whole bundle: whichever enum is scanned first claims
        // a case name two different enums both use, so an ambiguous bare
        // name must still be qualified at the use site. This lets the
        // existing bare-`EPath` lookup in `lowerExpr` (previously only
        // ever hit by an already-qualified multi-segment path) resolve a
        // truly bare case reference too.
        val bareKey = ed.cases[eci].name
        if not ctx.enumDefs.containsKey(bareKey) {
          ctx.enumDefs.add(bareKey, eci)
        }
        // Package-qualified case name (#8579): `File.RegularFile` under
        // `import Std.File as File` reaches codegen as
        // `Std.File.RegularFile`, the spelling the type checker requires
        // for a case of an aliased import (the enum twin of #7933's
        // union-case `pkg.Case` key).
        val pkgCaseKey = u.pkgName + "." + bareKey
        if not ctx.enumDefs.containsKey(pkgCaseKey) {
          ctx.enumDefs.add(pkgCaseKey, eci)
        }
        eci = eci + 1
      }
      ei = ei + 1
    }
    ui = ui + 1
  }
  // Phase B: field layouts, case tables, type definitions, destructors.
  // The user package (units[0]) registers strictly (unresolvable field
  // types panic with the precise message); bundled stdlib declarations
  // register tolerantly (skipped so a use, not the bundle, fails).
  var ui2 = 0
  while ui2 < units.count {
    val u = units[ui2]
    val strict = ui2 == 0
    val decls = unitTypeDecls(u)
    var di = 0
    while di < u.distincts.count {
      val dd = u.distincts[di]
      match dd.generics {
        case Some(_) -> {
        }
        case None -> registerDistinct(ctx, u.pkgName, dd, requireDecl(decls, u.pkgName, dd.name), strict)
      }
      di = di + 1
    }
    var ri = 0
    while ri < u.records.count {
      val rd = u.records[ri]
      match rd.generics {
        case Some(_) -> {
        }
        case None -> {
          registerRecordLayout(ctx, u.pkgName, rd, decls, typeDefs, fns, strict)
          if listContains(u.eqByFields, rd.name) and not listContains(u.opaqueNames, rd.name) {
            ctx.heapValueRecords[u.pkgName + "." + rd.name] = true
          }
        }
      }
      ri = ri + 1
    }
    var ci = 0
    while ci < u.unions.count {
      val ud = u.unions[ci]
      match ud.generics {
        case Some(_) -> {
        }
        case None -> registerUnionLayout(ctx, u.pkgName, ud, decls, typeDefs, fns, strict)
      }
      ci = ci + 1
    }
    var pdi2 = 0
    while pdi2 < u.protecteds.count {
      val pd = u.protecteds[pdi2]
      match pd.generics {
        case Some(_) -> {
        }
        case None -> registerProtectedLayout(ctx, u.pkgName, pd, decls, typeDefs, fns, strict)
      }
      pdi2 = pdi2 + 1
    }
    ui2 = ui2 + 1
  }
}

func registerDistinct(
  ctx: in Ctx, pkg: in String, dd: in DistinctTypeDecl, decl: in Tir.TTypeDecl, strict: in Bool
): Unit {
  val underTy = match decl.kind {
    case Tir.TdDistinct(t) -> match t {
      case Tir.TRefined(base, _, _, _, _, _) -> base
      case other -> other
    }
    case _ -> panic("error[N0034]: internal: '" + pkg + "." + dd.name + "' is not a distinct type")
  }
  var under = NVoid
  var underOk = false
  match tyToNOpt(ctx, underTy) {
    case Some(t) -> {
      under = t
      underOk = true
    }
    case None -> {
    }
  }
  if not underOk {
    if strict {
      // Re-run through the panicking path for the precise message.
      val _ = tyToN(ctx, underTy, "distinct type '" + pkg + "." + dd.name + "'")
    }
    return
  }
  var hasRange = false
  var lo = 0i64
  var hi = 0i64
  var boundsText = ""
  var isFloatRange = false
  var loF = 0.0
  var hiF = 0.0
  var hiExclusive = false
  match dd.rangeClause {
    case Some(rb) -> {
      var loExprOpt: Option[Expr] = None
      var hiExprOpt: Option[Expr] = None
      var hiInclusive = true
      var openEnded = false
      match rb {
        case RBClosed(l, h) -> {
          loExprOpt = Some(value = l)
          hiExprOpt = Some(value = h)
        }
        case RBHalfOpen(l, h, _) -> {
          loExprOpt = Some(value = l)
          hiExprOpt = Some(value = h)
          hiInclusive = false
        }
        case RBLowerOpen(_) -> {
          openEnded = true
        }
        case RBUpperOpen(_) -> {
          openEnded = true
        }
      }
      if openEnded {
        if strict {
          panic("Lyric.LlvmCodegen: range subtype '" + dd.name + "' needs closed literal bounds for --target native")
        }
        return
      }
      var boundsOk = false
      if isFloatingNType(under) {
        // A floating-point range: ordered compares against the bounds (a NaN
        // is in no range), rounded to binary32 for a `Float` range (D155).
        // var-mutation shape (#4631).
        match loExprOpt {
          case Some(le) -> {
            match hiExprOpt {
              case Some(he) -> {
                val lb = foldLiteralBound(le)
                val hb = foldLiteralBound(he)
                if lb.ok and hb.ok {
                  val single = match under { case NFloat -> true; case _ -> false }
                  hasRange = true
                  boundsOk = true
                  isFloatRange = true
                  loF = if single { lb.f32 } else { lb.d }
                  hiF = if single { hb.f32 } else { hb.d }
                  hiExclusive = not hiInclusive
                  boundsText = "[" + floatBoundText(lb) + ", " + floatBoundText(hb) + (if hiInclusive { "]" } else { ")" })
                }
              }
              case None -> {
              }
            }
          }
          case None -> {
          }
        }
      } else {
        // var-mutation shape (#4631: value-position match over Option
        // mis-lowers in the stage-0 seed).
        var loOpt: Option[Long] = None
        match loExprOpt {
          case Some(e) -> {
            loOpt = rangeBoundLit(e)
          }
          case None -> {
          }
        }
        var hiOpt: Option[Long] = None
        match hiExprOpt {
          case Some(e) -> {
            hiOpt = rangeBoundLit(e)
          }
          case None -> {
          }
        }
        match loOpt {
          case Some(l) -> {
            match hiOpt {
              case Some(h) -> {
                hasRange = true
                boundsOk = true
                lo = l
                hi = if hiInclusive { h } else { h - 1i64 }
                boundsText = "[" + toString(l) + ", " + toString(h) + (if hiInclusive { "]" } else { ")" })
              }
              case None -> {
              }
            }
          }
          case None -> {
          }
        }
      }
      if not boundsOk {
        if strict {
          panic("Lyric.LlvmCodegen: range subtype '" + dd.name + "' needs literal bounds for --target native")
        }
        return
      }
    }
    case None -> {
    }
  }
  val isUnsigned = match underTy {
    case Tir.TPrim(k) -> match k {
      case Tir.TPByte -> true
      case Tir.TPUInt -> true
      case Tir.TPULong -> true
      case _ -> false
    }
    case _ -> false
  }
  val info = NDistinctInfo(
    underlying = under,
    hasRange = hasRange,
    lo = lo,
    hi = hi,
    boundsText = boundsText,
    isUnsigned = isUnsigned,
    isFloat = isFloatRange,
    loF = loF,
    hiF = hiF,
    hiExclusive = hiExclusive
  )
  if not ctx.distinctDefs.containsKey(pkg + "." + dd.name) {
    ctx.distinctDefs.add(pkg + "." + dd.name, info)
  }
  if not ctx.distinctDefs.containsKey(dd.name) {
    ctx.distinctDefs.add(dd.name, info)
  }
}

func recDtorName(ri: in NRecInfo): String {
  ri.irName + ".dtor"
}

func recHasNoDefaults(ri: in NRecInfo): Bool {
  for d in ri.fieldDefaults {
    match d {
      case Some(e) -> if not isSynthArrayZero(e) { return false }
      case None -> ()
    }
  }
  true
}

/// The default `lowerArrays` gives an array field the source left without one: a call of the array-fill intrinsic, so the
/// field is zero-filled like the zero value of its type.
func isSynthArrayZero(e: in Expr): Bool {
  match e.kind {
    case ECall(fn, _) -> match fn.kind {
      case ETypeApp(f, _) -> match f.kind {
        case EPath(p) -> p.segments.count == 1 and
          p.segments[0] == arrayFillIntrinsic()
        case _ -> false
      }
      case _ -> false
    }
    case _ -> false
  }
}

func recHasRefFields(ri: in NRecInfo): Bool {
  if ri.customDtor.length > 0 {
    return true
  }
  var i = 0
  while i < ri.fieldTys.count {
    if isRefNType(ri.fieldTys[i]) {
      return true
    }
    i = i + 1
  }
  false
}

/// Drop a stub registration (tolerant mode) so uses of the type fail
/// with the type-resolution message rather than a bad layout.
func unregisterRecStub(ctx: in Ctx, key: in String, irName: in String): Unit {
  match mapGet(ctx.recordDefs, key) {
    case Some(prior) -> {
      if prior.irName == irName {
        ctx.recordDefs.remove(key)
      }
    }
    case None -> {
    }
  }
}

func unregisterUnionStub(ctx: in Ctx, key: in String, irName: in String): Unit {
  match mapGet(ctx.unionDefs, key) {
    case Some(prior) -> {
      if prior.irName == irName {
        ctx.unionDefs.remove(key)
      }
    }
    case None -> {
    }
  }
}

func registerRecordLayout(
  ctx: in Ctx,
  pkg: in String,
  rd: in RecordDecl,
  decls: in Map[String, Tir.TTypeDecl],
  typeDefs: in List[NTypeDefn],
  fns: in List[NFunc],
  strict: in Bool,
): Unit {
  val irName = pkg + "." + rd.name
  // A by-value record was fully registered (layout and struct definition)
  // before Phase A; there is no header, destructor, or heap layout to add.
  match mapGet(ctx.recordDefs, irName) {
    case Some(pre) -> {
      if pre.byValue and pre.irName == irName {
        return
      }
    }
    case None -> {
    }
  }
  val typed = requireDecl(decls, pkg, rd.name)
  val fields = recFieldsOf(rd)
  val names: List[String] = newList()
  val tys: List[NType] = newList()
  val dflts: List[Option[Expr]] = newList()
  var i = 0
  while i < typed.fields.count {
    val f = typed.fields[i]
    names.add(f.name)
    match tyToNOpt(ctx, f.ty) {
      case Some(t) -> tys.add(t)
      case None -> {
        if strict {
          // Panicking path for the precise field-type message.
          tys.add(tyToN(ctx, f.ty, "field '" + f.name + "' of '" + irName + "'"))
        } else {
          unregisterRecStub(ctx, irName, irName)
          unregisterRecStub(ctx, rd.name, irName)
          return
        }
      }
    }
    dflts.add(fields[i].dflt)
    i = i + 1
  }
  val customDtor = match mapGet(ctx.nativeDtors, irName) { case Some(sym) -> sym; case None -> "" }
  checkNativeDtorField(rd.name, customDtor, tys)
  val ri = NRecInfo(
    irName = irName,
    fieldNames = names,
    fieldTys = tys,
    fieldDefaults = dflts,
    declPkg = pkg,
    byValue = false,
    customDtor = customDtor
  )
  replaceRecKey(ctx, pkg + "." + rd.name, ri)
  replaceRecKey(ctx, rd.name, ri)
  val defnFields: List[NType] = newList()
  addArcHeader(defnFields)
  val layoutTys = layoutFieldTys(tys)
  var fi = 0
  while fi < layoutTys.count {
    defnFields.add(layoutTys[fi])
    fi = fi + 1
  }
  typeDefs.add(NTypeDefn(name = ri.irName, fields = defnFields))
  if recHasRefFields(ri) {
    fns.add(synthRecordDtor(ctx, ri))
  }
}

func unionDtorName(ui: in NUnionInfo): String {
  ui.irName + ".dtor"
}

func unionHasRefFields(ui: in NUnionInfo): Bool {
  var ci = 0
  while ci < ui.cases.count {
    var fi = 0
    while fi < ui.cases[ci].fieldTys.count {
      if isRefNType(ui.cases[ci].fieldTys[fi]) {
        return true
      }
      fi = fi + 1
    }
    ci = ci + 1
  }
  false
}

func casePayloadStructName(ui: in NUnionInfo, caseName: in String): String {
  ui.irName + "." + caseName
}

func casePayloadStructType(ui: in NUnionInfo, ci: in NUnionCaseInfo): NType {
  NStruct(name = casePayloadStructName(ui, ci.name), fields = ci.fieldTys)
}

func registerUnionLayout(
  ctx: in Ctx,
  pkg: in String,
  ud: in UnionDecl,
  decls: in Map[String, Tir.TTypeDecl],
  typeDefs: in List[NTypeDefn],
  fns: in List[NFunc],
  strict: in Bool,
): Unit {
  val cases: List[NUnionCaseInfo] = newList()
  val irName = pkg + "." + ud.name
  // An inline union was fully registered (layout and struct definitions)
  // before Phase A; only its case names remain to register.
  match mapGet(ctx.unionDefs, irName) {
    case Some(pre) -> {
      if pre.inline and pre.irName == irName {
        registerUnionCaseRefs(ctx, pkg, ud.name, pre)
        return
      }
    }
    case None -> {
    }
  }
  val typed = requireDecl(decls, pkg, ud.name)
  var maxBytes = 0
  var ci = 0
  while ci < typed.cases.count {
    val cd = typed.cases[ci]
    val names: List[String] = newList()
    val tys: List[NType] = newList()
    var fi = 0
    while fi < cd.fields.count {
      names.add(cd.fields[fi].name)
      match tyToNOpt(ctx, cd.fields[fi].ty) {
        case Some(t) -> tys.add(t)
        case None -> {
          if strict {
            tys.add(tyToN(ctx, cd.fields[fi].ty, "case '" + cd.name + "' of '" + irName + "'"))
          } else {
            unregisterUnionStub(ctx, irName, irName)
            unregisterUnionStub(ctx, ud.name, irName)
            return
          }
        }
      }
      fi = fi + 1
    }
    val sz = structSize(ctx, tys)
    if sz > maxBytes {
      maxBytes = sz
    }
    cases.add(NUnionCaseInfo(name = cd.name, fieldNames = names, fieldTys = tys))
    ci = ci + 1
  }
  val words = (maxBytes + 7) / 8
  val ui = NUnionInfo(irName = irName, cases = cases, payloadWords = words, inline = false)
  replaceUnionKey(ctx, pkg + "." + ud.name, ui)
  replaceUnionKey(ctx, ud.name, ui)
  typeDefs.add(NTypeDefn(name = ui.irName, fields = unionBodyFields(words)))
  var ci2 = 0
  while ci2 < cases.count {
    if cases[ci2].fieldTys.count > 0 {
      typeDefs.add(
        NTypeDefn(name = casePayloadStructName(ui, cases[ci2].name), fields = layoutFieldTys(cases[ci2].fieldTys))
      )
    }
    ci2 = ci2 + 1
  }
  registerUnionCaseRefs(ctx, pkg, ud.name, ui)
  if unionHasRefFields(ui) {
    fns.add(synthUnionDtor(ctx, ui))
  }
}

/// Case-name entries resolve constructor calls and patterns.  The
/// unqualified name mirrors source scoping (first-wins).
func registerUnionCaseRefs(ctx: in Ctx, pkg: in String, unionName: in String, ui: in NUnionInfo): Unit {
  var ci2 = 0
  while ci2 < ui.cases.count {
    val cref = NCaseRef(unionKey = ui.irName, caseIdx = ci2)
    val bare = ui.cases[ci2].name
    if not ctx.caseRefs.containsKey(bare) {
      ctx.caseRefs.add(bare, cref)
    }
    if not ctx.caseRefs.containsKey(unionName + "." + bare) {
      ctx.caseRefs.add(unionName + "." + bare, cref)
    }
    if not ctx.caseRefs.containsKey(pkg + "." + unionName + "." + bare) {
      ctx.caseRefs.add(pkg + "." + unionName + "." + bare, cref)
    }
    // A case qualified by its package alone (`Tls.TlsTrustInsecure` under
    // `import Std.Tls as Tls`, which the alias rewrite makes
    // `Std.Tls.TlsTrustInsecure`), as the type checker resolves it.
    if not ctx.caseRefs.containsKey(pkg + "." + bare) {
      ctx.caseRefs.add(pkg + "." + bare, cref)
    }
    ci2 = ci2 + 1
  }
}

// ── Generic type instantiation (N3.1) ────────────────────────────────────────
/// Remember a generic interface's declaration under its package-qualified and bare names (#7791).
func registerGenericIface(ctx: in Ctx, pkg: in String, idecl: in InterfaceDecl): Unit {
  val qualified = pkg + "." + idecl.name
  if not ctx.genericIfaceDefs.containsKey(qualified) {
    ctx.genericIfaceDefs.add(qualified, idecl)
    ctx.genericDeclPkg.add(qualified, pkg)
  }
  if not ctx.genericIfaceDefs.containsKey(idecl.name) {
    ctx.genericIfaceDefs.add(idecl.name, idecl)
    if not ctx.genericDeclPkg.containsKey(idecl.name) {
      ctx.genericDeclPkg.add(idecl.name, pkg)
    }
  }
}

func resolveGenericIfaceKey(ctx: in Ctx, joined: in String, bare: in String): Option[String] {
  if ctx.genericIfaceDefs.containsKey(joined) {
    return Some(value = genericQualifiedKey(ctx, joined))
  }
  if ctx.genericIfaceDefs.containsKey(bare) {
    return Some(value = genericQualifiedKey(ctx, bare))
  }
  None
}

/// The type of a parameter or result of a generic interface's method at the interface's arguments: a type the
/// instantiation cannot lay out is None, so the interface stays uninstantiated and its users report it.
func ifaceSigTyOpt(ctx: in Ctx, te: in TypeExpr, envNames: in List[String], envTys: in List[NType]): Option[NType] {
  typeToNEnvOpt(ctx, te, envNames, envTys)
}

/// A generic interface laid out at `argTys` (#7791): the box and vtable types, the box destructor and each
/// method's erased signature with the interface's parameters replaced by the arguments, registered under the
/// instance's name like a generic record.  Mirrors `registerInterfaceNames` and `registerInterfaceTypes`, which
/// lay out a non-generic interface in two phases because records refer to it; an instance is laid out on first use.
func instantiateGenericIfaceOpt(ctx: in Ctx, gkey: in String, argTys: in List[NType]): Option[NIfaceInfo] {
  val idecl = match mapGet(ctx.genericIfaceDefs, gkey) { case Some(d) -> d; case None -> return None }
  val instKey = instIrName(gkey, argTys)
  match mapGet(ctx.ifaceInfos, instKey) {
    case Some(existing) -> return Some(value = existing)
    case None -> {
    }
  }
  val envNames = genericParamNamesOf(idecl.generics)
  if envNames.count != argTys.count {
    return None
  }
  val mangled = mangleIfaceName(instKey)
  val sigs = nonGenericVtableSigs(idecl)
  val mnames: List[String] = newList()
  val mretSelf: List[Bool] = newList()
  val mparamSelf: List[List[Bool]] = newList()
  val mparamNames: List[List[String]] = newList()
  val mparamDefaults: List[List[Option[Expr]]] = newList()
  for sig in sigs {
    mnames.add(sig.name)
    val paramSelf: List[Bool] = newList()
    for prm in sig.params {
      paramSelf.add(isBareSelfTypeExpr(prm.ty))
    }
    mparamSelf.add(paramSelf)
    mretSelf.add(match sig.ret { case Some(r) -> isBareSelfTypeExpr(r); case None -> false })
    mparamNames.add(paramNamesOf(sig.params))
    mparamDefaults.add(paramDefaultsOf(sig.params))
  }
  val noTys: List[List[NType]] = newList()
  val noRets: List[NType] = newList()
  val noAsync: List[Option[NType]] = newList()
  val noByRef: List[List[Bool]] = newList()
  val pre = NIfaceInfo(
    key = instKey,
    irName = "__iface." + mangled,
    vtName = "__ifacevt." + mangled,
    methodNames = mnames,
    methodParamTys = noTys,
    methodRetTys = noRets,
    methodAsyncElem = noAsync,
    methodRetIsSelf = mretSelf,
    methodParamIsSelf = mparamSelf,
    methodParamByRef = noByRef,
    methodParamSelfByRef = noByRef,
    methodParamNames = mparamNames,
    methodParamDefaults = mparamDefaults
  )
  // A method that mentions the interface itself finds this placeholder, as a non-generic interface's phase A allows.
  ctx.ifaceInfos.add(instKey, pre)
  ctx.ifaceInfos.add(pre.irName, pre)
  val pTys: List[List[NType]] = newList()
  val pByRef: List[List[Bool]] = newList()
  val pSelfByRef: List[List[Bool]] = newList()
  val rTys: List[NType] = newList()
  val asyncElems: List[Option[NType]] = newList()
  var mi = 0
  while mi < sigs.count {
    val sig = sigs[mi]
    val ps: List[NType] = newList()
    val byRef: List[Bool] = newList()
    val selfByRef: List[Bool] = newList()
    var pi = 0
    while pi < sig.params.count {
      val pty = match ifaceSigTyOpt(ctx, sig.params[pi].ty, envNames, argTys) {
        case Some(t) -> t
        case None -> {
          ctx.ifaceInfos.remove(instKey)
          ctx.ifaceInfos.remove(pre.irName)
          return None
        }
      }
      val modeByRef = isByRefMode(sig.params[pi].mode) and match pty { case NVoid -> false; case _ -> true }
      val isSelf = pre.methodParamIsSelf[mi][pi]
      val isRef = modeByRef and not isSelf
      ps.add(if isRef { NPtr(pointee = pty) } else { pty })
      byRef.add(isRef)
      selfByRef.add(modeByRef and isSelf)
      pi = pi + 1
    }
    val retTy: NType = match sig.ret {
      case Some(te) -> match ifaceSigTyOpt(ctx, te, envNames, argTys) {
        case Some(t) -> t
        case None -> {
          ctx.ifaceInfos.remove(instKey)
          ctx.ifaceInfos.remove(pre.irName)
          return None
        }
      }
      case None -> NVoid
    }
    pTys.add(ps)
    pByRef.add(byRef)
    pSelfByRef.add(selfByRef)
    if sig.isAsync {
      rTys.add(NPtr(pointee = NI8))
      asyncElems.add(Some(value = retTy))
    } else {
      rTys.add(retTy)
      asyncElems.add(None)
    }
    mi = mi + 1
  }
  val info = NIfaceInfo(
    key = pre.key,
    irName = pre.irName,
    vtName = pre.vtName,
    methodNames = pre.methodNames,
    methodParamTys = pTys,
    methodRetTys = rTys,
    methodAsyncElem = asyncElems,
    methodRetIsSelf = pre.methodRetIsSelf,
    methodParamIsSelf = pre.methodParamIsSelf,
    methodParamByRef = pByRef,
    methodParamSelfByRef = pSelfByRef,
    methodParamNames = pre.methodParamNames,
    methodParamDefaults = pre.methodParamDefaults
  )
  ctx.ifaceInfos.remove(instKey)
  ctx.ifaceInfos.remove(pre.irName)
  ctx.ifaceInfos.add(instKey, info)
  ctx.ifaceInfos.add(info.irName, info)
  val vtFields: List[NType] = newList()
  var vf = 0
  while vf < info.methodNames.count {
    vtFields.add(NPtr(pointee = NI8))
    vf = vf + 1
  }
  ctx.moduleTypeDefs.add(NTypeDefn(name = info.vtName, fields = vtFields))
  val boxFields: List[NType] = newList()
  addArcHeader(boxFields)
  boxFields.add(NPtr(pointee = NI8))
  boxFields.add(NPtr(pointee = ifaceVtStructType(info)))
  ctx.moduleTypeDefs.add(NTypeDefn(name = info.irName, fields = boxFields))
  ctx.moduleFns.add(synthIfaceBoxDtor(ctx, info))
  Some(value = info)
}

func registerGenericRecord(ctx: in Ctx, pkg: in String, rd: in RecordDecl): Unit {
  val qualified = pkg + "." + rd.name
  if not ctx.genericRecordDefs.containsKey(qualified) {
    ctx.genericRecordDefs.add(qualified, rd)
    ctx.genericDeclPkg.add(qualified, pkg)
  }
  if not ctx.genericRecordDefs.containsKey(rd.name) {
    ctx.genericRecordDefs.add(rd.name, rd)
    if not ctx.genericDeclPkg.containsKey(rd.name) {
      ctx.genericDeclPkg.add(rd.name, pkg)
    }
  }
  registerGenericRecordMethods(ctx, pkg, rd)
}

// A generic record's methods are generic functions over the record's type
// parameters (and their own), named `<Record>.<method>` with the receiver
// `self: <Record>[T, ...]`, and instantiated per call like any generic
// function.  A member call on an instance finds them through the instance's
// generic key (`lowerMethodCallOnInstance`).
func registerGenericRecordMethods(ctx: in Ctx, pkg: in String, rd: in RecordDecl): Unit {
  val recParams = match rd.generics { case Some(gp) -> gp.params; case None -> return }
  val selfArgs: List[TypeArg] = newList()
  for gp in recParams {
    match gp {
      case GPType(n, sp) -> {
        val segs: List[String] = newList()
        segs.add(n)
        selfArgs.add(TAType(ty = TypeExpr(kind = TRef(path = ModulePath(segments = segs, span = sp)), span = sp)))
      }
      // A value generic parameter cannot be a native type argument here.
      case GPValue(_, _, _) -> return
    }
  }
  for m in rd.members {
    match m {
      case RMFunc(fn) -> {
        val allParams: List[GenericParam] = newList()
        for gp in recParams {
          allParams.add(gp)
        }
        match fn.generics {
          case Some(fg) -> {
            for gp in fg.params {
              allParams.add(gp)
            }
          }
          case None -> ()
        }
        val headSegs: List[String] = newList()
        headSegs.add(rd.name)
        val selfTe = TypeExpr(
          kind = TGenericApp(head = ModulePath(segments = headSegs, span = fn.span), args = selfArgs),
          span = fn.span
        )
        val params: List[Param] = newList()
        for p in fn.params {
          params.add(p.copy(ty = substSelfWith(p.ty, selfTe)))
        }
        val ret = match fn.ret { case Some(r) -> Some(value = substSelfWith(r, selfTe)); case None -> None }
        val gspan = match rd.generics { case Some(gp) -> gp.span; case None -> fn.span }
        val gfn = fn.copy(
          name = rd.name + "." + fn.name,
          generics = Some(value = GenericParams(params = allParams, span = gspan, legacyPrefixForm = false)),
          params = params,
          ret = ret
        )
        val akey = "." + fn.name + "/" + params.count.toString()
        for k in [pkg + "." + rd.name + akey, rd.name + akey] {
          if not ctx.genericFnDefs.containsKey(k) {
            ctx.genericFnDefs.add(k, gfn)
            ctx.genericFnPkg.add(k, pkg)
          }
        }
      }
      case _ -> ()
    }
  }
}

/// A generic protected type (#7864) registers as a generic record over its
/// fields, flagged in `protectedRecNames` under its own key so that
/// `instantiateGenericRecordOpt` adds the mutex field and destructor and
/// `lowerGenericRecordConstruct` allocates the mutex.  Its entries and funcs
/// are generic functions (`collectGenericProtectedMethods`).
func registerGenericProtected(ctx: in Ctx, pkg: in String, pd: in ProtectedTypeDecl): Unit {
  val members: List[RecordMember] = newList()
  for f in protFieldsOf(pd) {
    members.add(RMField(field = f))
  }
  val rd = RecordDecl(
    name = pd.name,
    generics = pd.generics,
    whereClause = pd.whereClause,
    members = members,
    span = pd.span
  )
  registerGenericRecord(ctx, pkg, rd)
  val qualified = pkg + "." + pd.name
  if not ctx.protectedRecNames.containsKey(qualified) {
    ctx.protectedRecNames.add(qualified, true)
  }
  if not ctx.protectedRecNames.containsKey(pd.name) {
    ctx.protectedRecNames.add(pd.name, true)
  }
}

func substSelfWith(te: in TypeExpr, replacement: in TypeExpr): TypeExpr {
  match te.kind {
    case TSelf -> replacement
    case TParen(inner) -> TypeExpr(kind = TParen(inner = substSelfWith(inner, replacement)), span = te.span)
    case _ -> te
  }
}

func registerGenericUnion(ctx: in Ctx, pkg: in String, ud: in UnionDecl): Unit {
  val qualified = pkg + "." + ud.name
  if not ctx.genericUnionDefs.containsKey(qualified) {
    ctx.genericUnionDefs.add(qualified, ud)
    ctx.genericDeclPkg.add(qualified, pkg)
  }
  if not ctx.genericUnionDefs.containsKey(ud.name) {
    ctx.genericUnionDefs.add(ud.name, ud)
    if not ctx.genericDeclPkg.containsKey(ud.name) {
      ctx.genericDeclPkg.add(ud.name, pkg)
    }
  }
  var ci = 0
  while ci < ud.cases.count {
    val caseName = ud.cases[ci].name
    if not ctx.caseToGenericUnion.containsKey(caseName) {
      ctx.caseToGenericUnion.add(caseName, qualified)
    }
    if not ctx.caseToGenericUnion.containsKey(ud.name + "." + caseName) {
      ctx.caseToGenericUnion.add(ud.name + "." + caseName, qualified)
    }
    if not ctx.caseToGenericUnion.containsKey(qualified + "." + caseName) {
      ctx.caseToGenericUnion.add(qualified + "." + caseName, qualified)
    }
    // A case qualified by its package alone, as `registerUnionCaseRefs` keys
    // a non-generic one: the scoped lookups of `tryLowerConstruct` read it.
    if not ctx.caseToGenericUnion.containsKey(pkg + "." + caseName) {
      ctx.caseToGenericUnion.add(pkg + "." + caseName, qualified)
    }
    ci = ci + 1
  }
}

func genericParamNamesOf(gp: in Option[GenericParams]): List[String] {
  val names: List[String] = newList()
  match gp {
    case Some(g) -> {
      var i = 0
      while i < g.params.count {
        match g.params[i] {
          case GPType(name, _) -> names.add(name)
          case GPValue(_, _, _) -> {
          }
        }
        i = i + 1
      }
    }
    case None -> {
    }
  }
  names
}

/// The IR name of one instantiation: `Pkg.Name<i64,LyricString*>`.
/// Type args mangle without `%`/quotes — nested instantiations would
/// otherwise nest IR quoting and produce unparsable type names.
func instIrName(baseIr: in String, argTys: in List[NType]): String {
  var acc = baseIr + "<"
  var i = 0
  while i < argTys.count {
    if i > 0 {
      acc = acc + ","
    }
    acc = acc + mangleNTypeArg(argTys[i])
    i = i + 1
  }
  acc + ">"
}

func mangleNTypeArg(t: in NType): String {
  match t {
    case NPtr(pointee) -> {
      match pointee {
        case NStruct(name, _) -> name + "*"
        case _ -> mangleNTypeArg(pointee) + "*"
      }
    }
    case NArray(elem, size) -> "arr" + size.toString() + "." + mangleNTypeArg(elem)
    // A by-value record: its IR name (`V*` is the pointer to a heap `V`).
    case NStruct(name, _) -> name
    case _ -> nTypeToIrString(t)
  }
}

/// The uniform closure type for a call signature: a heap object
/// `{ rc, dtor, fnptr }` (captures live behind it in the per-lambda
/// impl struct).  Registered by struct name so call sites recover the
/// signature.
func closureNType(ctx: in Ctx, paramTys: in List[NType], retTy: in NType): NType {
  var nm = "__closure<" + mangleNTypeArg(retTy) + "("
  var i = 0
  while i < paramTys.count {
    if i > 0 {
      nm = nm + ","
    }
    nm = nm + mangleNTypeArg(paramTys[i])
    i = i + 1
  }
  nm = nm + ")>"
  if not ctx.closureSigs.containsKey(nm) {
    ctx.closureSigs.add(nm, NClosureSig(paramTys = paramTys, retTy = retTy))
    ctx.moduleTypeDefs.add(NTypeDefn(name = nm, fields = closureHeaderFields()))
  }
  NPtr(pointee = NStruct(name = nm, fields = closureHeaderFields()))
}

func closureHeaderFields(): List[NType] {
  val fields: List[NType] = newList()
  addArcHeader(fields)
  fields.add(NPtr(pointee = NI8))
  fields
}

// ─── Callback trampolines (N4.5) ─────────────────────────────────────────────
// An extern func parameter of function type takes a Lyric closure.  The
// callback's C signature must carry the closure pointer as its LAST
// parameter, declared `NativePtr[Byte]` — the userdata slot every
// callback-driven C API provides.  The Lyric closure's own signature is
// the callback's minus that slot: for `start: func(NativePtr[Byte]):
// NativePtr[Byte]` (pthread_create's start routine) the argument is a
// `func(): NativePtr[Byte]` closure, and the SAME closure value is
// passed for the API's userdata argument (a closure in a
// `NativePtr[Byte]` extern-argument position lowers to a bitcast of the
// closure pointer).  The synthesised trampoline rebuilds the Lyric
// calling convention from the raw side:
//
//   define <R> @__lyric_cb_tramp.N(<P1..Pk-1>, i8* %ud) {
//     %fn = load the fnptr slot of (%ud as closure header)
//     call <R> %fn(i8* %ud, <P1..Pk-1>)
//   }
//
// The call-duration borrow needs no retain; a C API that holds the
// callback beyond the call takes the pointer `nativeKeepCallback` returns
// (an ARC retain) as its userdata, released by `nativeReleaseCallback`
// (D229, `lowerNativeCallbackPin`).
// Structural NativePtr[Byte] (i8*) test — string-comparing the IR
// spelling would silently stop matching under an opaque-pointer
// (`ptr`) rendering (#4733).
func isBytePtrNType(t: in NType): Bool {
  match t {
    case NPtr(pointee) -> {
      match pointee {
        case NI8 -> true
        case _ -> false
      }
    }
    case _ -> false
  }
}

/// The index of the parameter of an extern callback signature that carries the
/// closure pointer: the first `NativeUserdata`, else a trailing `NativePtr[Byte]`
/// (the older spelling); -1 when there is neither.
func callbackUserdataIndex(parameters: in List[Tir.Ty]): Int {
  var i = 0
  while i < parameters.count {
    match parameters[i] {
      case Tir.TExtern(h) -> if h.name == "lyric.native.NativeUserdata" { return i }
      case _ -> ()
    }
    i = i + 1
  }
  if parameters.count > 0 and Tir.isUserdataSlotTy(parameters[parameters.count - 1]) {
    return parameters.count - 1
  }
  -1
}

/// `NativeWeak[T]`: shares T's representation behind a marker struct name.
/// It does not keep the target's payload alive, but it IS weak-counted —
/// `isRefNType` returns true for the marker so the value is retained/released
/// through the ordinary ARC machinery, dispatched to `lyric_weak_retain` /
/// `lyric_weak_release` by `emitRetain` / `emitRelease` (#5504).
func listHeaderFields(): List[NType] {
  // ─── Collections (N5.8) ──────────────────────────────────────────────────────
  // `List[T]` / `Map[K, V]` lower to the lyric-rt C kernels
  // (`lyric_list_*` / `lyric_map_*`): a single fixed layout storing every
  // element in a 64-bit slot, with ref-typed entries retained by the
  // container itself (`elems_are_refs` / `vals_are_refs`, declared at
  // construction).  Each instantiation gets its own struct NAME so the
  // Lyric-level element types survive to method lowering, but the fields
  // mirror the one C layout and all access goes through runtime calls —
  // the emitted struct definitions are never GEPed.
  val fields: List[NType] = newList()
  addArcHeader(fields)
  fields.add(NPtr(pointee = NI64))
  fields.add(NI64)
  fields.add(NI64)
  fields.add(NI32)
  fields
}

func listNType(ctx: in Ctx, elem: in NType): NType {
  val nm = "__list<" + mangleNTypeArg(elem) + ">"
  val fields = listHeaderFields()
  if not ctx.listElems.containsKey(nm) {
    ctx.listElems.add(nm, elem)
    ctx.moduleTypeDefs.add(NTypeDefn(name = nm, fields = fields))
  }
  NPtr(pointee = NStruct(name = nm, fields = fields))
}

// The C LyricMap is opaque; only the ARC header prefix is declared.
func mapHeaderFields(): List[NType] {
  val fields: List[NType] = newList()
  addArcHeader(fields)
  fields
}

func mapNType(ctx: in Ctx, k: in NType, v: in NType): NType {
  val nm = "__map<" + mangleNTypeArg(k) + "," + mangleNTypeArg(v) + ">"
  val fields = mapHeaderFields()
  if not ctx.mapKeyTys.containsKey(nm) {
    ctx.mapKeyTys.add(nm, k)
    ctx.mapValTys.add(nm, v)
    ctx.moduleTypeDefs.add(NTypeDefn(name = nm, fields = fields))
  }
  NPtr(pointee = NStruct(name = nm, fields = fields))
}

func listElemOfType(ctx: in Ctx, t: in NType): Option[NType] {
  match t {
    case NPtr(pointee) -> {
      match pointee {
        case NStruct(name, _) -> mapGet(ctx.listElems, name)
        case _ -> None
      }
    }
    case _ -> None
  }
}

// ─── buffer[T] (D185, docs/67 §4.4) ──────────────────────────────────────────
// A refcounted block `{ header, i64 len, i64 elem_size, [0 x T] data }` mirroring
// the C `LyricBuffer`: the elements are `Plain`, so they are packed by value
// after the header and carry no ownership of their own.
val bufferLenSlot: Int = 3

val bufferDataSlot: Int = 5

func bufferNType(ctx: in Ctx, elem: in NType): NType {
  val nm = "__buffer<" + mangleNTypeArg(elem) + ">"
  val fields: List[NType] = newList()
  addArcHeader(fields)
  fields.add(NI64)
  fields.add(NI64)
  fields.add(NArray(elem = elem, size = 0))
  if not ctx.bufferElems.containsKey(nm) {
    ctx.bufferElems.add(nm, elem)
    ctx.moduleTypeDefs.add(NTypeDefn(name = nm, fields = fields))
  }
  NPtr(pointee = NStruct(name = nm, fields = fields))
}

func mapKeyOfType(ctx: in Ctx, t: in NType): Option[NType] {
  match t {
    case NPtr(pointee) -> {
      match pointee {
        case NStruct(name, _) -> mapGet(ctx.mapKeyTys, name)
        case _ -> None
      }
    }
    case _ -> None
  }
}

func mapValOfType(ctx: in Ctx, t: in NType): Option[NType] {
  match t {
    case NPtr(pointee) -> {
      match pointee {
        case NStruct(name, _) -> mapGet(ctx.mapValTys, name)
        case _ -> None
      }
    }
    case _ -> None
  }
}

// The C LyricTask is opaque; only the ARC header prefix is declared.
// Each `__task<T>` instantiation names the same layout so the awaited
// result type survives to await/unwrap lowering (mirrors `__map<...>`);
// all access goes through the lyric_task_* / lyric_async_* runtime calls.
func taskNType(ctx: in Ctx, elem: in NType): NType {
  val nm = "__task<" + mangleNTypeArg(elem) + ">"
  val fields = mapHeaderFields()
  if not ctx.taskElems.containsKey(nm) {
    ctx.taskElems.add(nm, elem)
    ctx.moduleTypeDefs.add(NTypeDefn(name = nm, fields = fields))
  }
  NPtr(pointee = NStruct(name = nm, fields = fields))
}

/// The asynchronous twin of a synchronous socket kernel function (the async
/// I/O reactor, #8494): inside a coroutine, an awaited call of the first is
/// lowered as a call of the second, which takes the same arguments, returns
/// the same type and parks only the calling task while the socket is not
/// ready.  "" when `irName`/`arity` has none.  The bridge's reachability walk
/// keeps the twin alive through the same table.
pub func nativeAsyncTwin(irName: in String, arity: in Int): String {
  if irName == "Std.TcpHost.hostAccept" and arity == 1 {
    "Std.TcpHost.hostAcceptAsync"
  } else if irName == "Std.TcpHost.hostRead" and arity == 2 {
    "Std.TcpHost.hostReadAsync"
  } else if irName == "Std.TcpHost.hostWrite" and arity == 2 {
    "Std.TcpHost.hostWriteAsync"
  } else if irName == "Std.Process.runCapture" and arity == 3 {
    "Std.Process.runCaptureAsync"
  } else if irName == "Std.Process.runCaptureWithInput" and arity == 4 {
    "Std.Process.runCaptureWithInputAsync"
  } else {
    ""
  }
}

/// `nativeAsyncTwin` over the `Name/arity` keys of the bridge's reachability
/// walk: the twin's key, or "".
pub func nativeAsyncTwinKey(key: in String): String {
  if key == "Std.TcpHost.hostAccept/1" {
    "Std.TcpHost.hostAcceptAsync/1"
  } else if key == "Std.TcpHost.hostRead/2" {
    "Std.TcpHost.hostReadAsync/2"
  } else if key == "Std.TcpHost.hostWrite/2" {
    "Std.TcpHost.hostWriteAsync/2"
  } else if key == "Std.Process.runCapture/3" {
    "Std.Process.runCaptureAsync/3"
  } else if key == "Std.Process.runCaptureWithInput/4" {
    "Std.Process.runCaptureWithInputAsync/4"
  } else {
    ""
  }
}

/// An inline union value viewed as a pointer to a hoisted stack copy, so the
/// pointer-based discriminant and payload GEPs apply to it.
func inlineUnionAddr(ctx: in Ctx, insns: in List[NInsn], v: in NVal): NVal {
  match v.value {
    case NLocal(n) -> {
      if ctx.inlineAddrs.containsKey(n) {
        return NVal(ty = NPtr(pointee = v.ty), value = NLocal(name = ctx.inlineAddrs[n]))
      }
    }
    case _ -> {
    }
  }
  val slot = "iu.addr." + freshTmp(ctx)
  ctx.allocas.add(NAlloca(dest = slot, ty = v.ty))
  insns.add(NStore(ty = v.ty, value = v.value, ptr = NLocal(name = slot)))
  NVal(ty = NPtr(pointee = v.ty), value = NLocal(name = slot))
}

/// The refcounted box (`__box<R>`) a by-value record occupies in a
/// List/Map/Task slot: the ARC header followed by the struct.  The box holds
/// no references (a by-value record's fields are all by-value), so it has no
/// destructor and the runtime frees it when the last reference drops.
func byValueBoxType(ctx: in Ctx, t: in NType): NType {
  val nm = "__box<" + mangleNTypeArg(t) + ">"
  val fields: List[NType] = newList()
  addArcHeader(fields)
  fields.add(t)
  if not ctx.byValueBoxes.containsKey(nm) {
    ctx.byValueBoxes.add(nm, true)
    ctx.moduleTypeDefs.add(NTypeDefn(name = nm, fields = fields))
  }
  NPtr(pointee = NStruct(name = nm, fields = fields))
}

/// Allocate a box holding the by-value record `v`: an OWNED (rc = 1) pointer,
/// not registered with any temp scope.
func boxByValue(ctx: in Ctx, insns: in List[NInsn], v: in NVal): NVal {
  val boxTy = byValueBoxType(ctx, v.ty)
  val boxStructTy = match boxTy { case NPtr(pointee) -> pointee; case _ -> panic("unreachable") }
  val obj = emitHeapAlloc(ctx, insns, boxTy, "")
  val payloadPtr = freshTmp(ctx)
  val gArgs: List[NArg] = newList()
  gArgs.add(NArg(ty = NI32, value = NLitInt(v = 0i64, ty = NI32)))
  gArgs.add(NArg(ty = NI32, value = NLitInt(v = arcHeaderSlots.toLong(), ty = NI32)))
  insns.add(NGEP(dest = payloadPtr, ty = boxStructTy, ptr = NLocal(name = obj), indices = gArgs))
  insns.add(NStore(ty = v.ty, value = v.value, ptr = NLocal(name = payloadPtr)))
  NVal(ty = boxTy, value = NLocal(name = obj))
}

// Narrow a 64-bit slot back to the element type.  Ref-typed results are
// BORROWS (the kernel get does not retain); binding retains, matching
// record-field reads.
func valOfSlot(ctx: in Ctx, insns: in List[NInsn], slot: in NValue, elemTy: in NType): NVal {
  if isRefNType(elemTy) {
    val dest = freshTmp(ctx)
    insns.add(NIntToPtr(dest = dest, fromTy = NI64, value = slot, toTy = elemTy))
    return NVal(ty = elemTy, value = NLocal(name = dest))
  }
  match elemTy {
    // A by-value record or array is loaded out of its box (a copy: values have no identity).
    case NStruct(_, _) | NArray(_, _) -> {
      val boxTy = byValueBoxType(ctx, elemTy)
      val boxStructTy = match boxTy { case NPtr(pointee) -> pointee; case _ -> panic("unreachable") }
      val box = freshTmp(ctx)
      insns.add(NIntToPtr(dest = box, fromTy = NI64, value = slot, toTy = boxTy))
      val payloadPtr = freshTmp(ctx)
      val gArgs: List[NArg] = newList()
      gArgs.add(NArg(ty = NI32, value = NLitInt(v = 0i64, ty = NI32)))
      gArgs.add(NArg(ty = NI32, value = NLitInt(v = arcHeaderSlots.toLong(), ty = NI32)))
      insns.add(NGEP(dest = payloadPtr, ty = boxStructTy, ptr = NLocal(name = box), indices = gArgs))
      val dest = freshTmp(ctx)
      insns.add(NLoad(dest = dest, ty = elemTy, ptr = NLocal(name = payloadPtr)))
      NVal(ty = elemTy, value = NLocal(name = dest))
    }
    case NI64 -> NVal(ty = NI64, value = slot)
    case NDouble -> {
      val dest = freshTmp(ctx)
      insns.add(NBitcast(dest = dest, fromTy = NI64, value = slot, toTy = NDouble))
      NVal(ty = NDouble, value = NLocal(name = dest))
    }
    case NFloat -> {
      val bits = freshTmp(ctx)
      insns.add(NTrunc(dest = bits, fromTy = NI64, value = slot, toTy = NI32))
      val dest = freshTmp(ctx)
      insns.add(NBitcast(dest = dest, fromTy = NI32, value = NLocal(name = bits), toTy = NFloat))
      NVal(ty = NFloat, value = NLocal(name = dest))
    }
    case NI32 -> {
      val dest = freshTmp(ctx)
      insns.add(NTrunc(dest = dest, fromTy = NI64, value = slot, toTy = NI32))
      NVal(ty = NI32, value = NLocal(name = dest))
    }
    case NI8 -> {
      val dest = freshTmp(ctx)
      insns.add(NTrunc(dest = dest, fromTy = NI64, value = slot, toTy = NI8))
      NVal(ty = NI8, value = NLocal(name = dest))
    }
    case NI1 -> {
      val dest = freshTmp(ctx)
      insns.add(NTrunc(dest = dest, fromTy = NI64, value = slot, toTy = NI1))
      NVal(ty = NI1, value = NLocal(name = dest))
    }
    case NVoid -> NVal(ty = NVoid, value = NUndef(ty = NVoid))
    case _ -> panic(
      "Lyric.LlvmCodegen: this element type cannot be read from a List/Map slot for --target native: " +
        nTypeToIrString(elemTy)
    )
  }
}

/// `i64 hash(i64 slot)` / `i32 eq(i64 a, i64 b)` over a map's key slots, one
/// pair per key type, named by the key type and synthesised once.
func ensureMapKeyHash(ctx: in Ctx, k: in NType): String {
  val fnName = "__map.hash." + mangleNTypeArg(k)
  if not ctx.unionEqFns.containsKey(fnName) {
    ctx.unionEqFns.add(fnName, true)
    val fctx = freshFnCtx(ctx, ctx.mainPkg, NI64)
    val body: List[NInsn] = newList()
    body.add(NLabel(name = "entry"))
    val key = valOfSlot(fctx, body, NLocal(name = "slot"), k)
    val h = emitValueHashN(fctx, body, k, localNameOf(key))
    body.add(NRet(ty = NI64, value = NLocal(name = h)))
    val params: List[NParam] = newList()
    params.add(NParam(name = "slot", ty = NI64))
    ctx.moduleFns.add(finishSynthFn(fctx, fnName, params, NI64, body))
  }
  fnName
}

func ensureMapKeyEq(ctx: in Ctx, k: in NType): String {
  val fnName = "__map.eq." + mangleNTypeArg(k)
  if not ctx.unionEqFns.containsKey(fnName) {
    ctx.unionEqFns.add(fnName, true)
    val fctx = freshFnCtx(ctx, ctx.mainPkg, NI32)
    val body: List[NInsn] = newList()
    body.add(NLabel(name = "entry"))
    val a = valOfSlot(fctx, body, NLocal(name = "a"), k)
    val b = valOfSlot(fctx, body, NLocal(name = "b"), k)
    val eq = emitValueEqN(fctx, body, k, localNameOf(a), localNameOf(b))
    val wide = freshTmp(fctx)
    body.add(NZExt(dest = wide, fromTy = NI1, value = NLocal(name = eq), toTy = NI32))
    body.add(NRet(ty = NI32, value = NLocal(name = wide)))
    val params: List[NParam] = newList()
    params.add(NParam(name = "a", ty = NI64))
    params.add(NParam(name = "b", ty = NI64))
    ctx.moduleFns.add(finishSynthFn(fctx, fnName, params, NI32, body))
  }
  fnName
}

/// A synthesised function from its body: the entry block, then the stack slots
/// the body asked for, then the rest of the body.
func finishSynthFn(fctx: in Ctx, name: in String, params: in List[NParam], retTy: in NType, body: in List[NInsn]): NFunc {
  val attrs: List[String] = newList()
  val finalBody: List[NInsn] = newList()
  finalBody.add(NLabel(name = "entry"))
  appendInsns(finalBody, fctx.allocas)
  var bi = 1
  while bi < body.count {
    finalBody.add(body[bi])
    bi = bi + 1
  }
  NFunc(
    name = name,
    params = params,
    retTy = retTy,
    isPublic = false,
    isExtern = false,
    body = finalBody,
    attributes = attrs
  )
}

/// An `i64` local holding the hash of a value of IR type `t`, agreeing with
/// `emitValueEqN`: values that compare equal hash alike (a `String` by its
/// text, a float with both zeros and every `NaN` alike, a union or value record
/// structurally, an array element by element, any other reference by address).
func emitValueHashN(ctx: in Ctx, body: in List[NInsn], t: in NType, a: in String): String {
  if isStringNType(t) {
    return localOfValue(callRuntime(ctx, body, "lyric_string_hash", NI64, arg1(t, NLocal(name = a))).value)
  }
  match t {
    case NDouble -> return localOfValue(callRuntime(ctx, body, "lyric_hash_double", NI64, arg1(NDouble, NLocal(name = a))).value)
    case NFloat -> return localOfValue(callRuntime(ctx, body, "lyric_hash_float", NI64, arg1(NFloat, NLocal(name = a))).value)
    case NArray(el, n) -> {
      var acc = ""
      var i = 0
      while i < n {
        val ea = freshTmp(ctx)
        body.add(NExtractValue(dest = ea, aggTy = t, agg = NLocal(name = a), index = i))
        acc = foldHash(ctx, body, acc, emitValueHashN(ctx, body, el, ea))
        i = i + 1
      }
      return hashOrZero(ctx, body, acc)
    }
    case _ -> ()
  }
  match unionInfoOfNType(ctx, t) {
    case Some(inner) -> {
      val fnName = ensureUnionHash(ctx, inner)
      val pa = if inner.inline {
        inlineUnionAddr(ctx, body, NVal(ty = t, value = NLocal(name = a)))
      } else {
        NVal(ty = t, value = NLocal(name = a))
      }
      val ra = freshTmp(ctx)
      body.add(NBitcast(dest = ra, fromTy = pa.ty, value = pa.value, toTy = NPtr(pointee = NI8)))
      val dest = freshTmp(ctx)
      body.add(
        NCall(dest = dest, retTy = NI64, fn = NGlobal(name = fnName), args = arg1(NPtr(pointee = NI8), NLocal(name = ra)))
      )
      return dest
    }
    case None -> ()
  }
  if isByValueStructNType(t) {
    val ri = match mapGet(ctx.recordDefs, byValueRecName(t)) {
      case Some(r) -> r
      case None -> panic("Lyric.LlvmCodegen: internal — hash of unregistered struct '" + byValueRecName(t) + "'")
    }
    var acc = ""
    var fi = 0
    while fi < ri.fieldTys.count {
      if not isVoidNType(ri.fieldTys[fi]) {
        val fa = freshTmp(ctx)
        body.add(NExtractValue(dest = fa, aggTy = t, agg = NLocal(name = a), index = fi))
        acc = foldHash(ctx, body, acc, emitValueHashN(ctx, body, ri.fieldTys[fi], fa))
      }
      fi = fi + 1
    }
    return hashOrZero(ctx, body, acc)
  }
  match listElemOfType(ctx, t) {
    case Some(el) -> return emitCollectionHash(ctx, body, t, a, "lyric_list_hash", el, None)
    case None -> ()
  }
  match mapKeyOfType(ctx, t) {
    case Some(kt) -> {
      val vt = match mapValOfType(ctx, t) {
        case Some(v) -> v
        case None -> panic("Lyric.LlvmCodegen: internal - a map type without a value type")
      }
      return emitCollectionHash(ctx, body, t, a, "lyric_map_hash", kt, Some(value = vt))
    }
    case None -> ()
  }
  match recInfoOfType(ctx, t) {
    case Some(ri) -> if not ri.byValue and ctx.heapValueRecords.containsKey(ri.irName) {
      val fnName = ensureRecordHash(ctx, ri)
      val ra = freshTmp(ctx)
      body.add(NBitcast(dest = ra, fromTy = t, value = NLocal(name = a), toTy = NPtr(pointee = NI8)))
      val dest = freshTmp(ctx)
      body.add(
        NCall(dest = dest, retTy = NI64, fn = NGlobal(name = fnName), args = arg1(NPtr(pointee = NI8), NLocal(name = ra)))
      )
      return dest
    }
    case None -> ()
  }
  // A scalar by value (widened to 64 bits) or a reference by address.
  val dest = freshTmp(ctx)
  match t {
    case NI64 -> {
      body.add(NAdd(dest = dest, ty = NI64, a = NLocal(name = a), b = NLitInt(v = 0i64, ty = NI64)))
    }
    case NI32 -> body.add(NSExt(dest = dest, fromTy = NI32, value = NLocal(name = a), toTy = NI64))
    case NI8 | NI1 -> body.add(NZExt(dest = dest, fromTy = t, value = NLocal(name = a), toTy = NI64))
    case _ -> body.add(NPtrToInt(dest = dest, fromTy = t, value = NLocal(name = a), toTy = NI64))
  }
  dest
}

/// `lyric_list_hash` / `lyric_map_hash` over the slot-hash function of each
/// element (key and value) type, so a collection hashes by contents (D172).
func emitCollectionHash(
  ctx: in Ctx,
  body: in List[NInsn],
  t: in NType,
  a: in String,
  sym: in String,
  first: in NType,
  second: in Option[NType],
): String {
  val p8 = NPtr(pointee = NI8)
  val hashParams: List[NType] = newList()
  hashParams.add(NI64)
  val hashTy = NFnPtr(params = hashParams, ret = NI64)
  val args: List[NArg] = newList()
  val ra = freshTmp(ctx)
  body.add(NBitcast(dest = ra, fromTy = t, value = NLocal(name = a), toTy = p8))
  args.add(NArg(ty = p8, value = NLocal(name = ra)))
  val p1 = freshTmp(ctx)
  body.add(NBitcast(dest = p1, fromTy = hashTy, value = NGlobal(name = ensureMapKeyHash(ctx, first)), toTy = p8))
  args.add(NArg(ty = p8, value = NLocal(name = p1)))
  match second {
    case Some(v) -> {
      val p2 = freshTmp(ctx)
      body.add(NBitcast(dest = p2, fromTy = hashTy, value = NGlobal(name = ensureMapKeyHash(ctx, v)), toTy = p8))
      args.add(NArg(ty = p8, value = NLocal(name = p2)))
    }
    case None -> ()
  }
  localOfValue(callRuntime(ctx, body, sym, NI64, args).value)
}

func localOfValue(v: in NValue): String {
  match v {
    case NLocal(n) -> n
    case _ -> panic("Lyric.LlvmCodegen: internal — a runtime hash call did not produce a local")
  }
}

/// `acc` folded with `x` (`x` alone when `acc` is empty).
func foldHash(ctx: in Ctx, body: in List[NInsn], acc: in String, x: in String): String {
  if acc.length == 0 {
    return x
  }
  localOfValue(
    callRuntime(ctx, body, "lyric_hash_mix", NI64, arg2(NI64, NLocal(name = acc), NI64, NLocal(name = x))).value
  )
}

func hashOrZero(ctx: in Ctx, body: in List[NInsn], acc: in String): String {
  if acc.length > 0 {
    return acc
  }
  val z = freshTmp(ctx)
  body.add(NAdd(dest = z, ty = NI64, a = NLitInt(v = 0i64, ty = NI64), b = NLitInt(v = 0i64, ty = NI64)))
  z
}

func unionHashName(ui: in NUnionInfo): String {
  ui.irName + ".hash"
}

/// The name of union `ui`'s hash function, synthesised on first use.
func ensureUnionHash(ctx: in Ctx, ui: in NUnionInfo): String {
  val fnName = unionHashName(ui)
  if not ctx.unionEqFns.containsKey(fnName) {
    ctx.unionEqFns.add(fnName, true)
    ctx.moduleFns.add(synthUnionHash(ctx, ui))
  }
  fnName
}

/// `i64 Union.hash(i8* p)`: the discriminant folded with each payload field
/// of the case, as `synthUnionEq` compares them.
func synthUnionHash(mctx: in Ctx, ui: in NUnionInfo): NFunc {
  val ctx = freshFnCtx(mctx, mctx.mainPkg, NI64)
  val body: List[NInsn] = newList()
  body.add(NLabel(name = "entry"))
  val structTy = if ui.inline {
    unionPtrType(ui)
  } else {
    match unionPtrType(ui) {
      case NPtr(pointee) -> pointee
      case _ -> panic("unreachable")
    }
  }
  val objTy = NPtr(pointee = structTy)
  body.add(NBitcast(dest = "oa", fromTy = NPtr(pointee = NI8), value = NLocal(name = "ra"), toTy = objTy))
  val disc = loadUnionDisc(ctx, body, ui, structTy, "oa")
  val disc64 = freshTmp(ctx)
  body.add(NSExt(dest = disc64, fromTy = NI32, value = NLocal(name = disc), toTy = NI64))
  val switchCases: List[NSwitchCase] = newList()
  var ci = 0
  while ci < ui.cases.count {
    switchCases.add(NSwitchCase(matchVal = ci.toLong(), label = "hash.case." + ci.toString()))
    ci = ci + 1
  }
  body.add(NSwitch(ty = NI32, scrutinee = NLocal(name = disc), defaultLabel = "hash.done", cases = switchCases))
  var cj = 0
  while cj < ui.cases.count {
    body.add(NLabel(name = "hash.case." + cj.toString()))
    val caseTy = casePayloadStructType(ui, ui.cases[cj])
    val hasFields = ui.cases[cj].fieldTys.count > 0
    val pa = if hasFields { loadCasePayloadPtr(ctx, body, ui, structTy, caseTy, "oa") } else { "" }
    var acc = disc64
    var fi = 0
    while fi < ui.cases[cj].fieldTys.count {
      val fty = ui.cases[cj].fieldTys[fi]
      if not isVoidNType(fty) {
        val va = loadCaseField(ctx, body, caseTy, pa, fi, fty)
        acc = foldHash(ctx, body, acc, emitValueHashN(ctx, body, fty, va))
      }
      fi = fi + 1
    }
    body.add(NRet(ty = NI64, value = NLocal(name = acc)))
    cj = cj + 1
  }
  body.add(NLabel(name = "hash.done"))
  body.add(NRet(ty = NI64, value = NLocal(name = disc64)))
  val params: List[NParam] = newList()
  params.add(NParam(name = "ra", ty = NPtr(pointee = NI8)))
  finishSynthFn(ctx, unionHashName(ui), params, NI64, body)
}

/// The name of heap record `ri`'s hash function, synthesised on first use.
func ensureRecordHash(ctx: in Ctx, ri: in NRecInfo): String {
  val fnName = ri.irName + ".hash"
  if not ctx.recordEqFns.containsKey(fnName) {
    ctx.recordEqFns.add(fnName, true)
    ctx.moduleFns.add(synthRecordHash(ctx, ri))
  }
  fnName
}

/// `i64 Record.hash(i8* p)` for a heap record that compares field by field.
func synthRecordHash(mctx: in Ctx, ri: in NRecInfo): NFunc {
  val ctx = freshFnCtx(mctx, mctx.mainPkg, NI64)
  val body: List[NInsn] = newList()
  body.add(NLabel(name = "entry"))
  val objTy = recPtrType(ri)
  body.add(NBitcast(dest = "oa", fromTy = NPtr(pointee = NI8), value = NLocal(name = "ra"), toTy = objTy))
  var acc = ""
  var fi = 0
  while fi < ri.fieldTys.count {
    val fty = ri.fieldTys[fi]
    if not isVoidNType(fty) {
      val va = lowerRecordFieldLoad(ctx, body, ri, NVal(ty = objTy, value = NLocal(name = "oa")), ri.fieldNames[fi])
      acc = foldHash(ctx, body, acc, emitValueHashN(ctx, body, fty, localNameOf(va)))
    }
    fi = fi + 1
  }
  val result = hashOrZero(ctx, body, acc)
  body.add(NRet(ty = NI64, value = NLocal(name = result)))
  val params: List[NParam] = newList()
  params.add(NParam(name = "ra", ty = NPtr(pointee = NI8)))
  finishSynthFn(ctx, ri.irName + ".hash", params, NI64, body)
}

func weakNType(ctx: in Ctx, target: in NType): NType {
  val nm = "__weak<" + mangleNTypeArg(target) + ">"
  if not ctx.weakTargets.containsKey(nm) {
    ctx.weakTargets.add(nm, target)
    val noFields: List[NType] = newList()
    ctx.moduleTypeDefs.add(NTypeDefn(name = nm, fields = noFields))
  }
  val noFields2: List[NType] = newList()
  NPtr(pointee = NStruct(name = nm, fields = noFields2))
}

/// Tuples are synthesised records `__tuple<elems>` with fields
/// `_0.._n` (N3.3): construction, field access, destructors, and ARC
/// reuse the record machinery wholesale.
func tupleRecInfo(ctx: in Ctx, elemTys: in List[NType]): NRecInfo {
  var nm = "__tuple<"
  var i = 0
  while i < elemTys.count {
    if i > 0 {
      nm = nm + ","
    }
    nm = nm + mangleNTypeArg(elemTys[i])
    i = i + 1
  }
  nm = nm + ">"
  match mapGet(ctx.recordDefs, nm) {
    case Some(existing) -> return existing
    case None -> {
    }
  }
  val names: List[String] = newList()
  val dflts: List[Option[Expr]] = newList()
  var fi = 0
  while fi < elemTys.count {
    names.add("_" + fi.toString())
    val noD: Option[Expr] = None
    dflts.add(noD)
    fi = fi + 1
  }
  val ri = NRecInfo(irName = nm, fieldNames = names, fieldTys = elemTys, fieldDefaults = dflts, byValue = false)
  ctx.recordDefs.add(nm, ri)
  // A tuple is immutable, so it compares element by element (D172): `==`,
  // `List.contains`/`indexOf`/`lastIndexOf`/`remove` use `Record.eq`, not identity (#8668).
  ctx.heapValueRecords[nm] = true
  val defnFields: List[NType] = newList()
  addArcHeader(defnFields)
  val layoutTys = layoutFieldTys(elemTys)
  var di = 0
  while di < layoutTys.count {
    defnFields.add(layoutTys[di])
    di = di + 1
  }
  ctx.moduleTypeDefs.add(NTypeDefn(name = nm, fields = defnFields))
  if recHasRefFields(ri) {
    ctx.moduleFns.add(synthRecordDtor(ctx, ri))
  }
  ri
}

func envIndexOf(envNames: in List[String], name: in String): Int {
  var i = 0
  while i < envNames.count {
    if envNames[i] == name {
      return i
    }
    i = i + 1
  }
  0 - 1
}

/// `typeToNOpt` with a type-parameter environment: `T` resolves through
/// the env; generic applications instantiate recursively.
func typeToNEnvOpt(ctx: in Ctx, te: in TypeExpr, envNames: in List[String], envTys: in List[NType]): Option[NType] {
  match te.kind {
    case TRef(path) -> {
      if path.segments.count == 1 {
        val idx = envIndexOf(envNames, path.segments[0])
        if idx >= 0 {
          return Some(value = envTys[idx])
        }
      }
      typeToNOpt(ctx, te)
    }
    case TGenericApp(head, args) -> {
      val joined = canonReexport(ctx, modulePathJoin(head.segments))
      val bare = lastSeg(head)
      if bare == "NativePtr" and args.count == 1 {
        match args[0] {
          case TAType(inner) -> {
            match typeToNEnvOpt(ctx, inner, envNames, envTys) {
              case Some(t) -> return Some(value = NPtr(pointee = t))
              case None -> return None
            }
          }
          case TAValue(_) -> return None
        }
      }
      if bare == "NativeWeak" and args.count == 1 {
        match args[0] {
          case TAType(inner) -> {
            match typeToNEnvOpt(ctx, inner, envNames, envTys) {
              case Some(t) -> return Some(value = weakNType(ctx, t))
              case None -> return None
            }
          }
          case TAValue(_) -> return None
        }
      }
      val argTys: List[NType] = newList()
      var ai = 0
      while ai < args.count {
        match args[ai] {
          case TAType(inner) -> {
            match typeToNEnvOpt(ctx, inner, envNames, envTys) {
              case Some(t) -> argTys.add(t)
              case None -> return None
            }
          }
          case TAValue(_) -> return None
        }
        ai = ai + 1
      }
      match resolveGenericUnionKey(ctx, joined, bare) {
        case Some(gkey) -> {
          match instantiateGenericUnionOpt(ctx, gkey, argTys) {
            case Some(ui) -> return Some(value = unionPtrType(ui))
            case None -> return None
          }
        }
        case None -> {
        }
      }
      match resolveGenericRecordKey(ctx, joined, bare) {
        case Some(gkey) -> {
          match instantiateGenericRecordOpt(ctx, gkey, argTys) {
            case Some(ri) -> return Some(value = recPtrType(ri))
            case None -> return None
          }
        }
        case None -> {
        }
      }
      match resolveGenericIfaceKey(ctx, joined, bare) {
        case Some(gkey) -> {
          match instantiateGenericIfaceOpt(ctx, gkey, argTys) {
            case Some(info) -> return Some(value = ifaceBoxPtrType(info))
            case None -> return None
          }
        }
        case None -> {
        }
      }
      // The reserved stdlib collections (N5.8) — user-declared generic
      // records/unions of the same name win above.
      if bare == "List" and argTys.count == 1 {
        return Some(value = listNType(ctx, argTys[0]))
      }
      if bare == "Map" and argTys.count == 2 {
        return Some(value = mapNType(ctx, argTys[0], argTys[1]))
      }
      // The built-in `buffer[T]` (D185): `T` is `Plain`, so it has no
      // ownership of its own.
      if bare == "buffer" and argTys.count == 1 {
        if isRefNType(argTys[0]) {
          panic(
            "error[N0021] " + te.span.startPos.line.toString() + ":" + te.span.startPos.column.toString() +
              ": a buffer element must be a `Plain` value type with no native reference (docs/67 §4.4)"
          )
        }
        return Some(value = bufferNType(ctx, argTys[0]))
      }
      // NativePtr[T] with a registry-resolved pointee (kernel out-params
      // like NativePtr[slice[Byte]]; the plain-scalar cases also resolve
      // here identically to typeExprToNType's arm).
      if bare == "NativePtr" and argTys.count == 1 {
        return Some(value = NPtr(pointee = argTys[0]))
      }
      None
    }
    case TFunction(parameters, retTy) -> {
      val ptys: List[NType] = newList()
      var pi = 0
      while pi < parameters.count {
        match typeToNEnvOpt(ctx, parameters[pi], envNames, envTys) {
          case Some(t) -> ptys.add(t)
          case None -> return None
        }
        pi = pi + 1
      }
      match typeToNEnvOpt(ctx, retTy, envNames, envTys) {
        case Some(rt) -> Some(value = closureNType(ctx, ptys, rt))
        case None -> None
      }
    }
    case TTuple(types) -> {
      val etys: List[NType] = newList()
      var tti = 0
      while tti < types.count {
        match typeToNEnvOpt(ctx, types[tti], envNames, envTys) {
          case Some(t) -> etys.add(t)
          case None -> return None
        }
        tti = tti + 1
      }
      Some(value = recPtrType(tupleRecInfo(ctx, etys)))
    }
    case TSlice(element) -> {
      // `slice[T]` shares the RC'd LyricList kernel representation,
      // immutable by construction (D-N-015 — the plan's borrowed
      // {ptr,len} fat pointer cannot safely back a returned slice
      // without lifetime checking; the RC'd repr is memory-safe under
      // the existing ARC rules with no new runtime code).  The type
      // checker owns the mutability distinction; here `for`, indexing,
      // and `.length` reuse the list paths wholesale.
      match typeToNEnvOpt(ctx, element, envNames, envTys) {
        case Some(el) -> Some(value = listNType(ctx, el))
        case None -> None
      }
    }
    case TArray(size, element) -> {
      match typeToNEnvOpt(ctx, element, envNames, envTys) {
        case Some(el) -> arrayNType(ctx, size, el)
        case None -> None
      }
    }
    case TParen(inner) -> typeToNEnvOpt(ctx, inner, envNames, envTys)
    case _ -> typeToNOpt(ctx, te)
  }
}

func resolveGenericUnionKey(ctx: in Ctx, joined: in String, bare: in String): Option[String] {
  if ctx.genericUnionDefs.containsKey(joined) {
    return Some(value = genericQualifiedKey(ctx, joined))
  }
  if ctx.genericUnionDefs.containsKey(bare) {
    return Some(value = genericQualifiedKey(ctx, bare))
  }
  None
}

func resolveGenericRecordKey(ctx: in Ctx, joined: in String, bare: in String): Option[String] {
  if ctx.genericRecordDefs.containsKey(joined) {
    return Some(value = genericQualifiedKey(ctx, joined))
  }
  if ctx.genericRecordDefs.containsKey(bare) {
    return Some(value = genericQualifiedKey(ctx, bare))
  }
  None
}

/// Normalise a generic registry key to its declaring-package qualified
/// form so every instantiation of the same declaration shares a cache
/// entry regardless of how the source spelled the reference.
func genericQualifiedKey(ctx: in Ctx, key: in String): String {
  val pkg = match mapGet(ctx.genericDeclPkg, key) { case Some(p) -> p; case None -> return key }
  if Str.startsWith(key, pkg + ".") {
    return key
  }
  pkg + "." + key
}

/// Registry accessors that never bind a pattern under an Option-typed
/// return context (the stage-0 seed mis-types such bindings, #4631
/// family — see lookupHeapType's note).
func mustGetGenericUnion(ctx: in Ctx, key: in String): UnionDecl {
  match mapGet(ctx.genericUnionDefs, key) {
    case Some(d) -> d
    case None -> panic("Lyric.LlvmCodegen: internal — generic union '" + key + "' not registered")
  }
}

func mustGetGenericRecord(ctx: in Ctx, key: in String): RecordDecl {
  match mapGet(ctx.genericRecordDefs, key) {
    case Some(d) -> d
    case None -> panic("Lyric.LlvmCodegen: internal — generic record '" + key + "' not registered")
  }
}

/// Whether a generic union instantiated with these case field types is inline:
/// not an `impl` target, and every payload field by-value (a self-reference is
/// still a pointer to the registration stub, so a recursive union stays heap).
func genericUnionInline(ctx: in Ctx, gkey: in String, ud: in UnionDecl, cases: in List[NUnionCaseInfo]): Bool {
  val pkg = match mapGet(ctx.genericDeclPkg, gkey) { case Some(p) -> p; case None -> "" }
  if isHeapOnlyRec(ctx, pkg, ud.name) {
    return false
  }
  for c in cases {
    for t in c.fieldTys {
      if not isByValueFieldNType(t) {
        return false
      }
    }
  }
  true
}

func instantiateGenericUnionOpt(ctx: in Ctx, gkey: in String, argTys: in List[NType]): Option[NUnionInfo] {
  if not ctx.genericUnionDefs.containsKey(gkey) {
    return None
  }
  val ud = mustGetGenericUnion(ctx, gkey)
  val instName = instIrName(gkey, argTys)
  match mapGet(ctx.unionDefs, instName) {
    case Some(existing) -> return Some(value = existing)
    case None -> {
    }
  }
  val envNames = genericParamNamesOf(ud.generics)
  if envNames.count != argTys.count {
    return None
  }
  // A self-referential case field (`tail: PersistentList[T]`) instantiates
  // this same union again while its fields are being lowered. Register a
  // zero-payload stub first so that recursion finds it instead of
  // re-entering (a compiler stack overflow before, #7280), exactly as the
  // non-generic registration does; the stub is replaced below.
  val emptyCases: List[NUnionCaseInfo] = newList()
  ctx.unionDefs.add(instName, NUnionInfo(irName = instName, cases = emptyCases, payloadWords = 0, inline = false))
  val cases: List[NUnionCaseInfo] = newList()
  var maxBytes = 0
  var ci = 0
  while ci < ud.cases.count {
    val cd = ud.cases[ci]
    val names: List[String] = newList()
    val tys: List[NType] = newList()
    var fi = 0
    while fi < cd.fields.count {
      names.add(unionFieldName(cd.fields[fi], fi))
      match typeToNEnvOpt(ctx, unionFieldTy(cd.fields[fi]), envNames, argTys) {
        case Some(t) -> tys.add(t)
        case None -> {
          ctx.unionDefs.remove(instName)
          return None
        }
      }
      fi = fi + 1
    }
    val sz = structSize(ctx, tys)
    if sz > maxBytes {
      maxBytes = sz
    }
    cases.add(NUnionCaseInfo(name = cd.name, fieldNames = names, fieldTys = tys))
    ci = ci + 1
  }
  val words = (maxBytes + 7) / 8
  val inlineU = genericUnionInline(ctx, gkey, ud, cases)
  val ui = NUnionInfo(irName = instName, cases = cases, payloadWords = words, inline = inlineU)
  ctx.unionDefs.remove(instName)
  ctx.unionDefs.add(instName, ui)
  ctx.instMeta.add(instName, NInstInfo(gkey = gkey, argTys = argTys))
  ctx.moduleTypeDefs.add(NTypeDefn(name = instName, fields = unionStructFields(ui)))
  var ci2 = 0
  while ci2 < cases.count {
    if cases[ci2].fieldTys.count > 0 {
      ctx.moduleTypeDefs.add(
        NTypeDefn(name = casePayloadStructName(ui, cases[ci2].name), fields = layoutFieldTys(cases[ci2].fieldTys))
      )
    }
    ci2 = ci2 + 1
  }
  if unionHasRefFields(ui) and not ui.inline {
    ctx.moduleFns.add(synthUnionDtor(ctx, ui))
  }
  Some(value = ui)
}

func instantiateGenericRecordOpt(ctx: in Ctx, gkey: in String, argTys: in List[NType]): Option[NRecInfo] {
  if not ctx.genericRecordDefs.containsKey(gkey) {
    return None
  }
  val rd = mustGetGenericRecord(ctx, gkey)
  val instName = instIrName(gkey, argTys)
  match mapGet(ctx.recordDefs, instName) {
    case Some(existing) -> return Some(value = existing)
    case None -> {
    }
  }
  val envNames = genericParamNamesOf(rd.generics)
  if envNames.count != argTys.count {
    return None
  }
  val fields = recFieldsOf(rd)
  val names: List[String] = newList()
  val tys: List[NType] = newList()
  val dflts: List[Option[Expr]] = newList()
  // Stub first, for a field that refers back to this instantiation (see
  // `instantiateGenericUnionOpt`, #7280).
  val stubNames: List[String] = newList()
  val stubTys: List[NType] = newList()
  val stubDflts: List[Option[Expr]] = newList()
  ctx.recordDefs.add(
    instName,
    NRecInfo(irName = instName, fieldNames = stubNames, fieldTys = stubTys, fieldDefaults = stubDflts, byValue = false)
  )
  var i = 0
  while i < fields.count {
    names.add(fields[i].name)
    match typeToNEnvOpt(ctx, fields[i].ty, envNames, argTys) {
      case Some(t) -> tys.add(t)
      case None -> {
        ctx.recordDefs.remove(instName)
        return None
      }
    }
    dflts.add(fields[i].dflt)
    i = i + 1
  }
  // A generic protected type (#7864) is registered under its own key in
  // `protectedRecNames`; each instantiation gets the trailing `__mutex`
  // field and the mutex-tearing-down destructor of a non-generic one.
  val isProtected = ctx.protectedRecNames.containsKey(gkey)
  if isProtected {
    names.add("__mutex")
    tys.add(NPtr(pointee = NI8))
    val noDflt: Option[Expr] = None
    dflts.add(noDflt)
  }
  val byValue = if isProtected { false } else { genericRecordByValue(ctx, gkey, rd, tys) }
  val ri = NRecInfo(
    irName = instName,
    fieldNames = names,
    fieldTys = tys,
    fieldDefaults = dflts,
    declPkg = match mapGet(ctx.genericDeclPkg, gkey) { case Some(gp) -> gp; case None -> "" },
    byValue = byValue
  )
  ctx.recordDefs.remove(instName)
  ctx.recordDefs.add(instName, ri)
  ctx.instMeta.add(instName, NInstInfo(gkey = gkey, argTys = argTys))
  if isProtected {
    ctx.protectedRecNames.add(instName, true)
  }
  if byValue {
    ctx.moduleTypeDefs.add(NTypeDefn(name = instName, fields = layoutFieldTys(tys)))
    return Some(value = ri)
  }
  val defnFields: List[NType] = newList()
  addArcHeader(defnFields)
  val layoutTys = layoutFieldTys(tys)
  var fi = 0
  while fi < layoutTys.count {
    defnFields.add(layoutTys[fi])
    fi = fi + 1
  }
  ctx.moduleTypeDefs.add(NTypeDefn(name = instName, fields = defnFields))
  if isProtected {
    ctx.moduleFns.add(synthProtectedDtor(ctx, ri))
  } else if recHasRefFields(ri) {
    ctx.moduleFns.add(synthRecordDtor(ctx, ri))
  }
  Some(value = ri)
}

func isGenericFn(fn: in FunctionDecl): Bool {
  match fn.generics {
    case Some(_) -> true
    case None -> false
  }
}

func synthClosureDtor(
  ctx: in Ctx,
  dtorName: in String,
  implName: in String,
  implFields: in List[NType],
  capTys: in List[NType],
): NFunc {
  val body: List[NInsn] = newList()
  body.add(NLabel(name = "entry"))
  val structTy = NStruct(name = implName, fields = implFields)
  body.add(
    NBitcast(dest = "obj", fromTy = NPtr(pointee = NI8), value = NLocal(name = "raw"), toTy = NPtr(pointee = structTy))
  )
  var i = 0
  while i < capTys.count {
    if isRefNType(capTys[i]) {
      val fieldPtr = freshTmp(ctx)
      val gArgs: List[NArg] = newList()
      gArgs.add(NArg(ty = NI32, value = NLitInt(v = 0i64, ty = NI32)))
      gArgs.add(NArg(ty = NI32, value = NLitInt(v = (closureCaptureBase + i).toLong(), ty = NI32)))
      body.add(NGEP(dest = fieldPtr, ty = structTy, ptr = NLocal(name = "obj"), indices = gArgs))
      val fieldVal = freshTmp(ctx)
      body.add(NLoad(dest = fieldVal, ty = capTys[i], ptr = NLocal(name = fieldPtr)))
      // Weak-dispatching release: a captured `NativeWeak[T]` field drops its
      // weak count, everything else its strong count (#5504).
      emitRelease(ctx, body, NVal(ty = capTys[i], value = NLocal(name = fieldVal)))
    }
    i = i + 1
  }
  body.add(NRetVoid)
  val params: List[NParam] = newList()
  params.add(NParam(name = "raw", ty = NPtr(pointee = NI8)))
  val attrs: List[String] = newList()
  NFunc(
    name = dtorName,
    params = params,
    retTy = NVoid,
    isPublic = false,
    isExtern = false,
    body = body,
    attributes = attrs
  )
}

/// Add the `declare` `decl` unless `fns` already declares that symbol.
func declareExternOnce(fns: in List[NFunc], decl: in NFunc): Unit {
  for f in fns {
    if f.isExtern and f.name == decl.name {
      return
    }
  }
  fns.add(decl)
}

/// `define internal void @<T>.dtor(i8*)`: release each ref-typed field
/// (ARC Rule 7).  `lyric_release` frees the object afterwards.
func synthRecordDtor(ctx: in Ctx, ri: in NRecInfo): NFunc {
  val body: List[NInsn] = newList()
  body.add(NLabel(name = "entry"))
  val objTy = recPtrType(ri)
  val structTy = match objTy { case NPtr(pointee) -> pointee; case _ -> panic("unreachable") }
  body.add(NBitcast(dest = "obj", fromTy = NPtr(pointee = NI8), value = NLocal(name = "raw"), toTy = objTy))
  if ri.customDtor.length > 0 {
    // The raw resource is released first, while every field is still valid
    // (ARC Rule 7); the ref-typed fields follow.
    val handlePtr = freshTmp(ctx)
    val handleIdx: List[NArg] = newList()
    handleIdx.add(NArg(ty = NI32, value = NLitInt(v = 0i64, ty = NI32)))
    handleIdx.add(NArg(ty = NI32, value = NLitInt(v = arcHeaderSlots.toLong(), ty = NI32)))
    body.add(NGEP(dest = handlePtr, ty = structTy, ptr = NLocal(name = "obj"), indices = handleIdx))
    val handleVal = freshTmp(ctx)
    body.add(NLoad(dest = handleVal, ty = ri.fieldTys[0], ptr = NLocal(name = handlePtr)))
    body.add(NCallVoid(fn = NGlobal(name = ri.customDtor), args = arg1(ri.fieldTys[0], NLocal(name = handleVal))))
    declareExternOnce(ctx.moduleFns, mkDecl1(ri.customDtor, NVoid, ri.fieldTys[0]))
  }
  var i = 0
  while i < ri.fieldTys.count {
    if isRefNType(ri.fieldTys[i]) {
      val fieldPtr = freshTmp(ctx)
      val idxArgs: List[NArg] = newList()
      idxArgs.add(NArg(ty = NI32, value = NLitInt(v = 0i64, ty = NI32)))
      idxArgs.add(NArg(ty = NI32, value = NLitInt(v = (arcHeaderSlots + i).toLong(), ty = NI32)))
      body.add(NGEP(dest = fieldPtr, ty = structTy, ptr = NLocal(name = "obj"), indices = idxArgs))
      val fieldVal = freshTmp(ctx)
      body.add(NLoad(dest = fieldVal, ty = ri.fieldTys[i], ptr = NLocal(name = fieldPtr)))
      // Weak-dispatching release: a `NativeWeak[T]` field drops its weak
      // count, everything else its strong count (#5504).
      emitRelease(ctx, body, NVal(ty = ri.fieldTys[i], value = NLocal(name = fieldVal)))
    }
    i = i + 1
  }
  body.add(NRetVoid)
  val params: List[NParam] = newList()
  params.add(NParam(name = "raw", ty = NPtr(pointee = NI8)))
  val attrs: List[String] = newList()
  NFunc(
    name = recDtorName(ri),
    params = params,
    retTy = NVoid,
    isPublic = false,
    isExtern = false,
    body = body,
    attributes = attrs
  )
}

/// Union destructor: switch on the discriminant; each ref-carrying case
/// releases its ref fields through the case payload view.
func synthUnionDtor(ctx: in Ctx, ui: in NUnionInfo): NFunc {
  val body: List[NInsn] = newList()
  body.add(NLabel(name = "entry"))
  val objTy = unionPtrType(ui)
  val structTy = match objTy { case NPtr(pointee) -> pointee; case _ -> panic("unreachable") }
  body.add(NBitcast(dest = "obj", fromTy = NPtr(pointee = NI8), value = NLocal(name = "raw"), toTy = objTy))
  val discPtr = freshTmp(ctx)
  val discArgs: List[NArg] = newList()
  discArgs.add(NArg(ty = NI32, value = NLitInt(v = 0i64, ty = NI32)))
  discArgs.add(NArg(ty = NI32, value = NLitInt(v = unionDiscSlot, ty = NI32)))
  body.add(NGEP(dest = discPtr, ty = structTy, ptr = NLocal(name = "obj"), indices = discArgs))
  val disc = freshTmp(ctx)
  body.add(NLoad(dest = disc, ty = NI32, ptr = NLocal(name = discPtr)))
  val endL = "dtor.end"
  val switchCases: List[NSwitchCase] = newList()
  val caseLabels: List[String] = newList()
  var ci = 0
  while ci < ui.cases.count {
    var hasRef = false
    var fi = 0
    while fi < ui.cases[ci].fieldTys.count {
      if isRefNType(ui.cases[ci].fieldTys[fi]) {
        hasRef = true
      }
      fi = fi + 1
    }
    if hasRef {
      val label = "dtor.case." + ci.toString()
      caseLabels.add(label)
      switchCases.add(NSwitchCase(matchVal = ci.toLong(), label = label))
    } else {
      caseLabels.add("")
    }
    ci = ci + 1
  }
  body.add(NSwitch(ty = NI32, scrutinee = NLocal(name = disc), defaultLabel = endL, cases = switchCases))
  var ci2 = 0
  while ci2 < ui.cases.count {
    if caseLabels[ci2].length > 0 {
      body.add(NLabel(name = caseLabels[ci2]))
      val payloadPtr = freshTmp(ctx)
      val pArgs: List[NArg] = newList()
      pArgs.add(NArg(ty = NI32, value = NLitInt(v = 0i64, ty = NI32)))
      pArgs.add(NArg(ty = NI32, value = NLitInt(v = unionPayloadSlot, ty = NI32)))
      body.add(NGEP(dest = payloadPtr, ty = structTy, ptr = NLocal(name = "obj"), indices = pArgs))
      val caseTy = casePayloadStructType(ui, ui.cases[ci2])
      val casePtr = freshTmp(ctx)
      body.add(
        NBitcast(
          dest = casePtr,
          fromTy = NPtr(pointee = NArray(elem = NI64, size = ui.payloadWords)),
          value = NLocal(name = payloadPtr),
          toTy = NPtr(pointee = caseTy)
        )
      )
      var fi = 0
      while fi < ui.cases[ci2].fieldTys.count {
        if isRefNType(ui.cases[ci2].fieldTys[fi]) {
          val fieldPtr = freshTmp(ctx)
          val fArgs: List[NArg] = newList()
          fArgs.add(NArg(ty = NI32, value = NLitInt(v = 0i64, ty = NI32)))
          fArgs.add(NArg(ty = NI32, value = NLitInt(v = fi.toLong(), ty = NI32)))
          body.add(NGEP(dest = fieldPtr, ty = caseTy, ptr = NLocal(name = casePtr), indices = fArgs))
          val fieldVal = freshTmp(ctx)
          body.add(NLoad(dest = fieldVal, ty = ui.cases[ci2].fieldTys[fi], ptr = NLocal(name = fieldPtr)))
          // Weak-dispatching release: a `NativeWeak[T]` case field drops its
          // weak count, everything else its strong count (#5504).
          emitRelease(ctx, body, NVal(ty = ui.cases[ci2].fieldTys[fi], value = NLocal(name = fieldVal)))
        }
        fi = fi + 1
      }
      body.add(NBr(label = endL))
    }
    ci2 = ci2 + 1
  }
  body.add(NLabel(name = endL))
  body.add(NRetVoid)
  val params: List[NParam] = newList()
  params.add(NParam(name = "raw", ty = NPtr(pointee = NI8)))
  val attrs: List[String] = newList()
  NFunc(
    name = unionDtorName(ui),
    params = params,
    retTy = NVoid,
    isPublic = false,
    isExtern = false,
    body = body,
    attributes = attrs
  )
}

// ── Union equality ──────────────────────────────────────────────────────────
/// The registered union a heap pointer type points at, if any.
func unionInfoOfNType(ctx: in Ctx, t: in NType): Option[NUnionInfo] {
  val name = match t {
    case NPtr(pointee) -> match pointee { case NStruct(n, _) -> n; case _ -> return None }
    case NStruct(n, _) -> n
    case _ -> return None
  }
  for k in mapKeys(ctx.unionDefs) {
    match mapGet(ctx.unionDefs, k) {
      case Some(ui) -> {
        if ui.irName == name {
          // A pointer to an inline union is a raw `NativePtr`; a bare struct
          // is a union only when inline.
          val isPtr = match t { case NPtr(_) -> true; case _ -> false }
          if isPtr == ui.inline {
            return None
          }
          return Some(value = ui)
        }
      }
      case None -> ()
    }
  }
  None
}

/// The name of the linear-scan function for a list of `elemTy`
/// (`i64 scan(i8* list, i64 needleSlot)`: the first matching index or -1),
/// synthesising it into the module on first use.
func ensureListIndexOf(ctx: in Ctx, elemTy: in NType): String {
  val fnName = "__list.indexof." + mangleNTypeArg(elemTy)
  if not ctx.unionEqFns.containsKey(fnName) {
    ctx.unionEqFns.add(fnName, true)
    ctx.moduleFns.add(synthListIndexOf(ctx, elemTy, fnName, false))
  }
  fnName
}

/// `i64 lastindexof(i8* list, i64 needle)`: the scan of `ensureListIndexOf`
/// from the end, -1 when absent (#8668).
func ensureListLastIndexOf(ctx: in Ctx, elemTy: in NType): String {
  val fnName = "__list.lastindexof." + mangleNTypeArg(elemTy)
  if not ctx.unionEqFns.containsKey(fnName) {
    ctx.unionEqFns.add(fnName, true)
    ctx.moduleFns.add(synthListIndexOf(ctx, elemTy, fnName, true))
  }
  fnName
}

/// `i1 removevalue(i8* list, i64 needle)`: removes the first element equal to
/// `needle` and says whether there was one (#8668).
func ensureListRemoveValue(ctx: in Ctx, elemTy: in NType): String {
  val fnName = "__list.removevalue." + mangleNTypeArg(elemTy)
  if not ctx.unionEqFns.containsKey(fnName) {
    ctx.unionEqFns.add(fnName, true)
    val scanFn = ensureListIndexOf(ctx, elemTy)
    ctx.moduleFns.add(synthListRemoveValue(ctx, scanFn, fnName))
  }
  fnName
}

func synthListRemoveValue(mctx: in Ctx, scanFn: in String, fnName: in String): NFunc {
  val ctx = freshFnCtx(mctx, mctx.mainPkg, NI1)
  val body: List[NInsn] = newList()
  body.add(NLabel(name = "entry"))
  val p8 = NPtr(pointee = NI8)
  val sArgs: List[NArg] = newList()
  sArgs.add(NArg(ty = p8, value = NLocal(name = "list")))
  sArgs.add(NArg(ty = NI64, value = NLocal(name = "needle")))
  val found = freshTmp(ctx)
  body.add(NCall(dest = found, retTy = NI64, fn = NGlobal(name = scanFn), args = sArgs))
  val hit = freshTmp(ctx)
  body.add(NICmp(dest = hit, pred = ISge, ty = NI64, a = NLocal(name = found), b = NLitInt(v = 0i64, ty = NI64)))
  body.add(NCondBr(cond = NLocal(name = hit), thenLabel = "rm.hit", elseLabel = "rm.miss"))
  body.add(NLabel(name = "rm.hit"))
  callRuntime(ctx, body, "lyric_list_remove_at", NVoid, arg2(p8, NLocal(name = "list"), NI64, NLocal(name = found)))
  body.add(NRet(ty = NI1, value = NLitInt(v = 1i64, ty = NI1)))
  body.add(NLabel(name = "rm.miss"))
  body.add(NRet(ty = NI1, value = NLitInt(v = 0i64, ty = NI1)))
  val params: List[NParam] = newList()
  params.add(NParam(name = "list", ty = p8))
  params.add(NParam(name = "needle", ty = NI64))
  val attrs: List[String] = newList()
  val finalBody: List[NInsn] = newList()
  finalBody.add(NLabel(name = "entry"))
  appendInsns(finalBody, ctx.allocas)
  var bi = 1
  while bi < body.count {
    finalBody.add(body[bi])
    bi = bi + 1
  }
  NFunc(
    name = fnName,
    params = params,
    retTy = NI1,
    isPublic = false,
    isExtern = false,
    body = finalBody,
    attributes = attrs
  )
}

func synthListIndexOf(mctx: in Ctx, elemTy: in NType, fnName: in String, fromEnd: in Bool): NFunc {
  val ctx = freshFnCtx(mctx, mctx.mainPkg, NI64)
  val body: List[NInsn] = newList()
  body.add(NLabel(name = "entry"))
  val p8 = NPtr(pointee = NI8)
  val idxSlot = "scan.idx"
  ctx.allocas.add(NAlloca(dest = idxSlot, ty = NI64))
  val lenV = callRuntime(ctx, body, "lyric_list_len", NI64, arg1(p8, NLocal(name = "list")))
  if fromEnd {
    val last = freshTmp(ctx)
    body.add(NAdd(dest = last, ty = NI64, a = lenV.value, b = NLitInt(v = -1i64, ty = NI64)))
    body.add(NStore(ty = NI64, value = NLocal(name = last), ptr = NLocal(name = idxSlot)))
  } else {
    body.add(NStore(ty = NI64, value = NLitInt(v = 0i64, ty = NI64), ptr = NLocal(name = idxSlot)))
  }
  val needle = valOfSlot(ctx, body, NLocal(name = "needle"), elemTy)
  val condL = "scan.cond"
  val bodyL = "scan.body"
  val nextL = "scan.next"
  val foundL = "scan.found"
  val missL = "scan.miss"
  body.add(NBr(label = condL))
  body.add(NLabel(name = condL))
  val cur = freshTmp(ctx)
  body.add(NLoad(dest = cur, ty = NI64, ptr = NLocal(name = idxSlot)))
  val inRange = freshTmp(ctx)
  if fromEnd {
    body.add(NICmp(dest = inRange, pred = ISge, ty = NI64, a = NLocal(name = cur), b = NLitInt(v = 0i64, ty = NI64)))
  } else {
    body.add(NICmp(dest = inRange, pred = ISlt, ty = NI64, a = NLocal(name = cur), b = lenV.value))
  }
  body.add(NCondBr(cond = NLocal(name = inRange), thenLabel = bodyL, elseLabel = missL))
  body.add(NLabel(name = bodyL))
  val slot = callRuntime(ctx, body, "lyric_list_get", NI64, arg2(p8, NLocal(name = "list"), NI64, NLocal(name = cur)))
  val elemV = valOfSlot(ctx, body, slot.value, elemTy)
  val eq = emitValueEqN(ctx, body, elemTy, localNameOf(elemV), localNameOf(needle))
  body.add(NCondBr(cond = NLocal(name = eq), thenLabel = foundL, elseLabel = nextL))
  body.add(NLabel(name = nextL))
  val bumped = freshTmp(ctx)
  body.add(
    NAdd(
      dest = bumped,
      ty = NI64,
      a = NLocal(name = cur),
      b = NLitInt(v = if fromEnd { -1i64 } else { 1i64 }, ty = NI64)
    )
  )
  body.add(NStore(ty = NI64, value = NLocal(name = bumped), ptr = NLocal(name = idxSlot)))
  body.add(NBr(label = condL))
  body.add(NLabel(name = foundL))
  body.add(NRet(ty = NI64, value = NLocal(name = cur)))
  body.add(NLabel(name = missL))
  body.add(NRet(ty = NI64, value = NLitInt(v = -1i64, ty = NI64)))
  val params: List[NParam] = newList()
  params.add(NParam(name = "list", ty = p8))
  params.add(NParam(name = "needle", ty = NI64))
  val attrs: List[String] = newList()
  val finalBody: List[NInsn] = newList()
  finalBody.add(NLabel(name = "entry"))
  appendInsns(finalBody, ctx.allocas)
  var bi = 1
  while bi < body.count {
    finalBody.add(body[bi])
    bi = bi + 1
  }
  NFunc(
    name = fnName,
    params = params,
    retTy = NI64,
    isPublic = false,
    isExtern = false,
    body = finalBody,
    attributes = attrs
  )
}

/// The name of the equality function for two lists of `elemTy`
/// (`i1 eq(i8* a, i8* b)`: equal lengths and every element pair equal under
/// `emitValueEqN`, so a `Double` element follows D172), synthesising it into
/// the module on first use.
func ensureListEq(ctx: in Ctx, elemTy: in NType): String {
  val fnName = "__list.eq." + mangleNTypeArg(elemTy)
  if not ctx.unionEqFns.containsKey(fnName) {
    ctx.unionEqFns.add(fnName, true)
    ctx.moduleFns.add(synthListEq(ctx, elemTy, fnName))
  }
  fnName
}

func synthListEq(mctx: in Ctx, elemTy: in NType, fnName: in String): NFunc {
  val ctx = freshFnCtx(mctx, mctx.mainPkg, NI1)
  val body: List[NInsn] = newList()
  body.add(NLabel(name = "entry"))
  val p8 = NPtr(pointee = NI8)
  val idxSlot = "leq.idx"
  ctx.allocas.add(NAlloca(dest = idxSlot, ty = NI64))
  body.add(NStore(ty = NI64, value = NLitInt(v = 0i64, ty = NI64), ptr = NLocal(name = idxSlot)))
  val lenA = callRuntime(ctx, body, "lyric_list_len", NI64, arg1(p8, NLocal(name = "a")))
  val lenB = callRuntime(ctx, body, "lyric_list_len", NI64, arg1(p8, NLocal(name = "b")))
  val sameLen = freshTmp(ctx)
  body.add(NICmp(dest = sameLen, pred = IEq, ty = NI64, a = lenA.value, b = lenB.value))
  body.add(NCondBr(cond = NLocal(name = sameLen), thenLabel = "leq.cond", elseLabel = "leq.false"))
  body.add(NLabel(name = "leq.cond"))
  val cur = freshTmp(ctx)
  body.add(NLoad(dest = cur, ty = NI64, ptr = NLocal(name = idxSlot)))
  val inRange = freshTmp(ctx)
  body.add(NICmp(dest = inRange, pred = ISlt, ty = NI64, a = NLocal(name = cur), b = lenA.value))
  body.add(NCondBr(cond = NLocal(name = inRange), thenLabel = "leq.body", elseLabel = "leq.true"))
  body.add(NLabel(name = "leq.body"))
  val sa = callRuntime(ctx, body, "lyric_list_get", NI64, arg2(p8, NLocal(name = "a"), NI64, NLocal(name = cur)))
  val sb = callRuntime(ctx, body, "lyric_list_get", NI64, arg2(p8, NLocal(name = "b"), NI64, NLocal(name = cur)))
  val ea = valOfSlot(ctx, body, sa.value, elemTy)
  val eb = valOfSlot(ctx, body, sb.value, elemTy)
  val eq = emitValueEqN(ctx, body, elemTy, localNameOf(ea), localNameOf(eb))
  body.add(NCondBr(cond = NLocal(name = eq), thenLabel = "leq.next", elseLabel = "leq.false"))
  body.add(NLabel(name = "leq.next"))
  val bumped = freshTmp(ctx)
  body.add(NAdd(dest = bumped, ty = NI64, a = NLocal(name = cur), b = NLitInt(v = 1i64, ty = NI64)))
  body.add(NStore(ty = NI64, value = NLocal(name = bumped), ptr = NLocal(name = idxSlot)))
  body.add(NBr(label = "leq.cond"))
  body.add(NLabel(name = "leq.true"))
  body.add(NRet(ty = NI1, value = NLitInt(v = 1i64, ty = NI1)))
  body.add(NLabel(name = "leq.false"))
  body.add(NRet(ty = NI1, value = NLitInt(v = 0i64, ty = NI1)))
  val params: List[NParam] = newList()
  params.add(NParam(name = "a", ty = p8))
  params.add(NParam(name = "b", ty = p8))
  val attrs: List[String] = newList()
  val finalBody: List[NInsn] = newList()
  finalBody.add(NLabel(name = "entry"))
  appendInsns(finalBody, ctx.allocas)
  var bi = 1
  while bi < body.count {
    finalBody.add(body[bi])
    bi = bi + 1
  }
  NFunc(
    name = fnName,
    params = params,
    retTy = NI1,
    isPublic = false,
    isExtern = false,
    body = finalBody,
    attributes = attrs
  )
}

/// `a == b` (or `!=`) on two maps whose values are `valTy`: equal sizes, and
/// every key of `a` present in `b` with an equal value (D172), through
/// `lyric_map_equal` over the synthesised value-slot equality.
func lowerMapEq(ctx: in Ctx, insns: in List[NInsn], valTy: in NType, a: in NVal, b: in NVal, negate: in Bool): NVal {
  val p8 = NPtr(pointee = NI8)
  val eqFn = ensureMapKeyEq(ctx, valTy)
  val eqParams: List[NType] = newList()
  eqParams.add(NI64)
  eqParams.add(NI64)
  val eqPtr = freshTmp(ctx)
  insns.add(
    NBitcast(dest = eqPtr, fromTy = NFnPtr(params = eqParams, ret = NI32), value = NGlobal(name = eqFn), toTy = p8)
  )
  val ra = freshTmp(ctx)
  insns.add(NBitcast(dest = ra, fromTy = a.ty, value = a.value, toTy = p8))
  val rb = freshTmp(ctx)
  insns.add(NBitcast(dest = rb, fromTy = b.ty, value = b.value, toTy = p8))
  val args: List[NArg] = newList()
  args.add(NArg(ty = p8, value = NLocal(name = ra)))
  args.add(NArg(ty = p8, value = NLocal(name = rb)))
  args.add(NArg(ty = p8, value = NLocal(name = eqPtr)))
  val raw = callRuntime(ctx, insns, "lyric_map_equal", NI32, args)
  val eq = freshTmp(ctx)
  insns.add(NICmp(dest = eq, pred = INe, ty = NI32, a = raw.value, b = NLitInt(v = 0i64, ty = NI32)))
  if not negate {
    return NVal(ty = NI1, value = NLocal(name = eq))
  }
  val ne = freshTmp(ctx)
  insns.add(NXor(dest = ne, ty = NI1, a = NLocal(name = eq), b = NLitInt(v = 1i64, ty = NI1)))
  NVal(ty = NI1, value = NLocal(name = ne))
}

/// `i1 <name>(i8* a, i8* b)` over two by-value values of type `t` (a record or an inline array), compared field by field
/// under `emitValueEqN`'s rules (D172: a `Float` is equal when `==` holds or both are `NaN`).  For a TIR lowering that
/// compares two by-value records the monomorphiser left as an `==` (`LlvmTir.lowerValueEq`).
func ensureValueEqOfType(ctx: in Ctx, t: in NType): String {
  val fnName = "__value.eq." + mangleNTypeArg(t)
  if not ctx.unionEqFns.containsKey(fnName) {
    ctx.unionEqFns.add(fnName, true)
    ctx.moduleFns.add(synthValueEq(ctx, t, fnName))
  }
  fnName
}

func synthValueEq(mctx: in Ctx, t: in NType, fnName: in String): NFunc {
  val ctx = freshFnCtx(mctx, mctx.mainPkg, NI1)
  val body: List[NInsn] = newList()
  body.add(NLabel(name = "entry"))
  val p8 = NPtr(pointee = NI8)
  body.add(NBitcast(dest = "pa", fromTy = p8, value = NLocal(name = "ra"), toTy = NPtr(pointee = t)))
  body.add(NBitcast(dest = "pb", fromTy = p8, value = NLocal(name = "rb"), toTy = NPtr(pointee = t)))
  body.add(NLoad(dest = "va", ty = t, ptr = NLocal(name = "pa")))
  body.add(NLoad(dest = "vb", ty = t, ptr = NLocal(name = "pb")))
  val eq = emitValueEqN(ctx, body, t, "va", "vb")
  body.add(NRet(ty = NI1, value = NLocal(name = eq)))
  val params: List[NParam] = newList()
  params.add(NParam(name = "ra", ty = p8))
  params.add(NParam(name = "rb", ty = p8))
  val attrs: List[String] = newList()
  val finalBody: List[NInsn] = newList()
  finalBody.add(NLabel(name = "entry"))
  appendInsns(finalBody, ctx.allocas)
  var bi = 1
  while bi < body.count {
    finalBody.add(body[bi])
    bi = bi + 1
  }
  NFunc(
    name = fnName,
    params = params,
    retTy = NI1,
    isPublic = false,
    isExtern = false,
    body = finalBody,
    attributes = attrs
  )
}

/// The synthesised equality function of the union whose object type is `t` (the heap pointer or the
/// inline struct), for a TIR lowering that compares two unions (`LlvmTir.lowerUnionEq`).
func ensureUnionEqOfType(ctx: in Ctx, t: in NType): String {
  val name = match t {
    case NPtr(pointee) -> match pointee { case NStruct(n, _) -> n; case _ -> "" }
    case NStruct(n, _) -> n
    case _ -> ""
  }
  match mapGet(ctx.unionDefs, name) {
    case Some(ui) -> ensureUnionEq(ctx, ui)
    case None -> panic("Lyric.LlvmCodegen: internal - no union '" + name + "' to compare")
  }
}

func unionEqName(ui: in NUnionInfo): String {
  ui.irName + ".eq"
}

/// The name of union `ui`'s equality function, synthesising it into the
/// module on first use.  The name is registered before the body is built,
/// so a union whose payload holds the same union refers to it recursively.
func ensureUnionEq(ctx: in Ctx, ui: in NUnionInfo): String {
  val fnName = unionEqName(ui)
  if not ctx.unionEqFns.containsKey(ui.irName) {
    ctx.unionEqFns.add(ui.irName, true)
    ctx.moduleFns.add(synthUnionEq(ctx, ui))
  }
  fnName
}

/// `i1 Union.eq(i8* a, i8* b)`: the same instance, or the same case with
/// each payload field equal by its own type's `==` (a `String` by its text,
/// a union or by-value record structurally, a float by `==` or both `NaN`
/// (D172), any other reference by identity).
func synthUnionEq(mctx: in Ctx, ui: in NUnionInfo): NFunc {
  // A function-level view of the module ctx: it owns the stack slots an inline
  // union field's comparison spills into, hoisted to the entry block below.
  val ctx = freshFnCtx(mctx, mctx.mainPkg, NI1)
  val body: List[NInsn] = newList()
  body.add(NLabel(name = "entry"))
  val structTy = if ui.inline {
    unionPtrType(ui)
  } else {
    match unionPtrType(ui) {
      case NPtr(pointee) -> pointee
      case _ -> panic("unreachable")
    }
  }
  val objTy = NPtr(pointee = structTy)
  val trueL = "eq.true"
  val falseL = "eq.false"
  val sameL = "eq.cmp"
  // Equality is structural for heap and inline unions alike, under D172's
  // rule for a `Float`/`Double` payload, so `x == x` holds for both.
  body.add(NBr(label = sameL))
  body.add(NLabel(name = sameL))
  body.add(NBitcast(dest = "oa", fromTy = NPtr(pointee = NI8), value = NLocal(name = "ra"), toTy = objTy))
  body.add(NBitcast(dest = "ob", fromTy = NPtr(pointee = NI8), value = NLocal(name = "rb"), toTy = objTy))
  val discA = loadUnionDisc(ctx, body, ui, structTy, "oa")
  val discB = loadUnionDisc(ctx, body, ui, structTy, "ob")
  val discEq = freshTmp(ctx)
  body.add(NICmp(dest = discEq, pred = IEq, ty = NI32, a = NLocal(name = discA), b = NLocal(name = discB)))
  val switchL = "eq.switch"
  body.add(NCondBr(cond = NLocal(name = discEq), thenLabel = switchL, elseLabel = falseL))
  body.add(NLabel(name = switchL))
  val switchCases: List[NSwitchCase] = newList()
  var ci = 0
  while ci < ui.cases.count {
    switchCases.add(NSwitchCase(matchVal = ci.toLong(), label = "eq.case." + ci.toString()))
    ci = ci + 1
  }
  body.add(NSwitch(ty = NI32, scrutinee = NLocal(name = discA), defaultLabel = trueL, cases = switchCases))
  var cj = 0
  while cj < ui.cases.count {
    body.add(NLabel(name = "eq.case." + cj.toString()))
    val caseTy = casePayloadStructType(ui, ui.cases[cj])
    val hasFields = ui.cases[cj].fieldTys.count > 0
    val pa = if hasFields { loadCasePayloadPtr(ctx, body, ui, structTy, caseTy, "oa") } else { "" }
    val pb = if hasFields { loadCasePayloadPtr(ctx, body, ui, structTy, caseTy, "ob") } else { "" }
    var fi = 0
    while fi < ui.cases[cj].fieldTys.count {
      val fty = ui.cases[cj].fieldTys[fi]
      if not isVoidNType(fty) {
        val va = loadCaseField(ctx, body, caseTy, pa, fi, fty)
        val vb = loadCaseField(ctx, body, caseTy, pb, fi, fty)
        val eq = emitValueEqN(ctx, body, fty, va, vb)
        val nextL = "eq.case." + cj.toString() + ".f" + fi.toString()
        body.add(NCondBr(cond = NLocal(name = eq), thenLabel = nextL, elseLabel = falseL))
        body.add(NLabel(name = nextL))
      }
      fi = fi + 1
    }
    body.add(NBr(label = trueL))
    cj = cj + 1
  }
  body.add(NLabel(name = trueL))
  body.add(NRet(ty = NI1, value = NLitInt(v = 1i64, ty = NI1)))
  body.add(NLabel(name = falseL))
  body.add(NRet(ty = NI1, value = NLitInt(v = 0i64, ty = NI1)))
  val params: List[NParam] = newList()
  params.add(NParam(name = "ra", ty = NPtr(pointee = NI8)))
  params.add(NParam(name = "rb", ty = NPtr(pointee = NI8)))
  val attrs: List[String] = newList()
  val finalBody: List[NInsn] = newList()
  finalBody.add(NLabel(name = "entry"))
  appendInsns(finalBody, ctx.allocas)
  var bi = 1
  while bi < body.count {
    finalBody.add(body[bi])
    bi = bi + 1
  }
  NFunc(
    name = unionEqName(ui),
    params = params,
    retTy = NI1,
    isPublic = false,
    isExtern = false,
    body = finalBody,
    attributes = attrs
  )
}

func loadUnionDisc(ctx: in Ctx, body: in List[NInsn], ui: in NUnionInfo, structTy: in NType, obj: in String): String {
  val discPtr = freshTmp(ctx)
  val args: List[NArg] = newList()
  args.add(NArg(ty = NI32, value = NLitInt(v = 0i64, ty = NI32)))
  args.add(NArg(ty = NI32, value = NLitInt(v = unionDiscIdx(ui), ty = NI32)))
  body.add(NGEP(dest = discPtr, ty = structTy, ptr = NLocal(name = obj), indices = args))
  val disc = freshTmp(ctx)
  body.add(NLoad(dest = disc, ty = NI32, ptr = NLocal(name = discPtr)))
  disc
}

func loadCasePayloadPtr(
  ctx: in Ctx,
  body: in List[NInsn],
  ui: in NUnionInfo,
  structTy: in NType,
  caseTy: in NType,
  obj: in String,
): String {
  val payloadPtr = freshTmp(ctx)
  val args: List[NArg] = newList()
  args.add(NArg(ty = NI32, value = NLitInt(v = 0i64, ty = NI32)))
  args.add(NArg(ty = NI32, value = NLitInt(v = unionPayloadIdx(ui), ty = NI32)))
  body.add(NGEP(dest = payloadPtr, ty = structTy, ptr = NLocal(name = obj), indices = args))
  val casePtr = freshTmp(ctx)
  body.add(
    NBitcast(
      dest = casePtr,
      fromTy = NPtr(pointee = NArray(elem = NI64, size = ui.payloadWords)),
      value = NLocal(name = payloadPtr),
      toTy = NPtr(pointee = caseTy)
    )
  )
  casePtr
}

func loadCaseField(
  ctx: in Ctx, body: in List[NInsn], caseTy: in NType, casePtr: in String, fi: in Int, fty: in NType
): String {
  val fieldPtr = freshTmp(ctx)
  val args: List[NArg] = newList()
  args.add(NArg(ty = NI32, value = NLitInt(v = 0i64, ty = NI32)))
  args.add(NArg(ty = NI32, value = NLitInt(v = fi.toLong(), ty = NI32)))
  body.add(NGEP(dest = fieldPtr, ty = caseTy, ptr = NLocal(name = casePtr), indices = args))
  val v = freshTmp(ctx)
  body.add(NLoad(dest = v, ty = fty, ptr = NLocal(name = fieldPtr)))
  v
}

/// An `i1` local holding `a == b` for two by-value record values: every field
/// equal by its own type's `==` (a struct field recursively).
func emitStructEq(ctx: in Ctx, body: in List[NInsn], t: in NType, a: in NValue, b: in NValue): String {
  val ri = match mapGet(ctx.recordDefs, byValueRecName(t)) {
    case Some(r) -> r
    case None -> panic(
      "Lyric.LlvmCodegen: internal — equality on unregistered struct '" + byValueRecName(t) + "'"
    )
  }
  var acc = ""
  var fi = 0
  while fi < ri.fieldTys.count {
    if not isVoidNType(ri.fieldTys[fi]) {
      val ea = freshTmp(ctx)
      body.add(NExtractValue(dest = ea, aggTy = t, agg = a, index = fi))
      val eb = freshTmp(ctx)
      body.add(NExtractValue(dest = eb, aggTy = t, agg = b, index = fi))
      val eq = emitValueEqN(ctx, body, ri.fieldTys[fi], ea, eb)
      if acc.length == 0 {
        acc = eq
      } else {
        val both = freshTmp(ctx)
        body.add(NAnd(dest = both, ty = NI1, a = NLocal(name = acc), b = NLocal(name = eq)))
        acc = both
      }
    }
    fi = fi + 1
  }
  if acc.length == 0 {
    val tru = freshTmp(ctx)
    body.add(NICmp(dest = tru, pred = IEq, ty = NI1, a = NLitInt(v = 1i64, ty = NI1), b = NLitInt(v = 1i64, ty = NI1)))
    acc = tru
  }
  acc
}

/// An `i1` local holding `a == b` for two inline arrays `[n x el]`: every
/// element pair equal by the element type's `==`.
func emitArrayEq(
  ctx: in Ctx, body: in List[NInsn], t: in NType, el: in NType, n: in Int, a: in String, b: in String
): String {
  var acc = ""
  var i = 0
  while i < n {
    val ea = freshTmp(ctx)
    body.add(NExtractValue(dest = ea, aggTy = t, agg = NLocal(name = a), index = i))
    val eb = freshTmp(ctx)
    body.add(NExtractValue(dest = eb, aggTy = t, agg = NLocal(name = b), index = i))
    val eq = emitValueEqN(ctx, body, el, ea, eb)
    if acc.length == 0 {
      acc = eq
    } else {
      val both = freshTmp(ctx)
      body.add(NAnd(dest = both, ty = NI1, a = NLocal(name = acc), b = NLocal(name = eq)))
      acc = both
    }
    i = i + 1
  }
  if acc.length == 0 {
    val tru = freshTmp(ctx)
    body.add(NICmp(dest = tru, pred = IEq, ty = NI1, a = NLitInt(v = 1i64, ty = NI1), b = NLitInt(v = 1i64, ty = NI1)))
    acc = tru
  }
  acc
}

/// An `i1` local holding `a == b` for two values of IR type `t`, by the
/// rules `synthUnionEq` documents.
func emitValueEqN(ctx: in Ctx, body: in List[NInsn], t: in NType, a: in String, b: in String): String {
  val dest = freshTmp(ctx)
  if isStringNType(t) {
    val r = freshTmp(ctx)
    val args: List[NArg] = newList()
    args.add(NArg(ty = t, value = NLocal(name = a)))
    args.add(NArg(ty = t, value = NLocal(name = b)))
    body.add(NCall(dest = r, retTy = NI32, fn = NGlobal(name = "lyric_string_eq"), args = args))
    body.add(NICmp(dest = dest, pred = INe, ty = NI32, a = NLocal(name = r), b = NLitInt(v = 0i64, ty = NI32)))
    return dest
  }
  match t {
    // A `Float`/`Double` inside a structured value is equal when `==` holds
    // or both are `NaN` (D172); `une x, x` is true exactly for a `NaN`.
    case NDouble | NFloat -> {
      val same = freshTmp(ctx)
      body.add(NFCmp(dest = same, pred = FOeq, ty = t, a = NLocal(name = a), b = NLocal(name = b)))
      val aNan = freshTmp(ctx)
      body.add(NFCmp(dest = aNan, pred = FUne, ty = t, a = NLocal(name = a), b = NLocal(name = a)))
      val bNan = freshTmp(ctx)
      body.add(NFCmp(dest = bNan, pred = FUne, ty = t, a = NLocal(name = b), b = NLocal(name = b)))
      val both = freshTmp(ctx)
      body.add(NAnd(dest = both, ty = NI1, a = NLocal(name = aNan), b = NLocal(name = bNan)))
      body.add(NOr(dest = dest, ty = NI1, a = NLocal(name = same), b = NLocal(name = both)))
      return dest
    }
    case _ -> ()
  }
  match t {
    // An inline `array[N, T]` (D167) is equal when every element is, each by
    // its own type's rules (a nested array element by element).
    case NArray(el, n) -> return emitArrayEq(ctx, body, t, el, n, a, b)
    case _ -> ()
  }
  match unionInfoOfNType(ctx, t) {
    case Some(inner) -> {
      val fnName = ensureUnionEq(ctx, inner)
      // An inline union compares through stack copies of both values.
      val pa = if inner.inline {
        inlineUnionAddr(ctx, body, NVal(ty = t, value = NLocal(name = a)))
      } else {
        NVal(ty = t, value = NLocal(name = a))
      }
      val pb = if inner.inline {
        inlineUnionAddr(ctx, body, NVal(ty = t, value = NLocal(name = b)))
      } else {
        NVal(ty = t, value = NLocal(name = b))
      }
      val ra = freshTmp(ctx)
      body.add(NBitcast(dest = ra, fromTy = pa.ty, value = pa.value, toTy = NPtr(pointee = NI8)))
      val rb = freshTmp(ctx)
      body.add(NBitcast(dest = rb, fromTy = pb.ty, value = pb.value, toTy = NPtr(pointee = NI8)))
      val args: List[NArg] = newList()
      args.add(NArg(ty = NPtr(pointee = NI8), value = NLocal(name = ra)))
      args.add(NArg(ty = NPtr(pointee = NI8), value = NLocal(name = rb)))
      body.add(NCall(dest = dest, retTy = NI1, fn = NGlobal(name = fnName), args = args))
      return dest
    }
    case None -> ()
  }
  if isByValueStructNType(t) {
    return emitStructEq(ctx, body, t, NLocal(name = a), NLocal(name = b))
  }
  match listElemOfType(ctx, t) {
    case Some(el) -> {
      val fnName = ensureListEq(ctx, el)
      val ra = freshTmp(ctx)
      body.add(NBitcast(dest = ra, fromTy = t, value = NLocal(name = a), toTy = NPtr(pointee = NI8)))
      val rb = freshTmp(ctx)
      body.add(NBitcast(dest = rb, fromTy = t, value = NLocal(name = b), toTy = NPtr(pointee = NI8)))
      val args: List[NArg] = newList()
      args.add(NArg(ty = NPtr(pointee = NI8), value = NLocal(name = ra)))
      args.add(NArg(ty = NPtr(pointee = NI8), value = NLocal(name = rb)))
      body.add(NCall(dest = dest, retTy = NI1, fn = NGlobal(name = fnName), args = args))
      return dest
    }
    case None -> ()
  }
  match mapValOfType(ctx, t) {
    case Some(vt) -> {
      val r = lowerMapEq(
        ctx,
        body,
        vt,
        NVal(ty = t, value = NLocal(name = a)),
        NVal(ty = t, value = NLocal(name = b)),
        false
      )
      return localOfValue(r.value)
    }
    case None -> ()
  }
  // A heap record that compares field by field goes through its equality
  // function; a mutable one keeps identity (D164, D172).
  match recInfoOfType(ctx, t) {
    case Some(ri) -> if not ri.byValue and ctx.heapValueRecords.containsKey(ri.irName) {
      val fnName = ensureRecordEq(ctx, ri)
      val ra = freshTmp(ctx)
      body.add(NBitcast(dest = ra, fromTy = t, value = NLocal(name = a), toTy = NPtr(pointee = NI8)))
      val rb = freshTmp(ctx)
      body.add(NBitcast(dest = rb, fromTy = t, value = NLocal(name = b), toTy = NPtr(pointee = NI8)))
      val args: List[NArg] = newList()
      args.add(NArg(ty = NPtr(pointee = NI8), value = NLocal(name = ra)))
      args.add(NArg(ty = NPtr(pointee = NI8), value = NLocal(name = rb)))
      body.add(NCall(dest = dest, retTy = NI1, fn = NGlobal(name = fnName), args = args))
      return dest
    }
    case None -> ()
  }
  body.add(NICmp(dest = dest, pred = IEq, ty = t, a = NLocal(name = a), b = NLocal(name = b)))
  dest
}

/// The name of heap record `ri`'s equality function, synthesising it into
/// the module on first use (registered first, so a record reaching itself
/// through a union field refers to it recursively).
func ensureRecordEq(ctx: in Ctx, ri: in NRecInfo): String {
  val fnName = ri.irName + ".eq"
  if not ctx.recordEqFns.containsKey(ri.irName) {
    ctx.recordEqFns.add(ri.irName, true)
    ctx.moduleFns.add(synthRecordEq(ctx, ri))
  }
  fnName
}

/// `i1 Record.eq(i8* a, i8* b)` for a heap record that compares field by
/// field: every field equal under `emitValueEqN`'s rules.
func synthRecordEq(mctx: in Ctx, ri: in NRecInfo): NFunc {
  val ctx = freshFnCtx(mctx, mctx.mainPkg, NI1)
  val body: List[NInsn] = newList()
  body.add(NLabel(name = "entry"))
  val objTy = recPtrType(ri)
  val falseL = "eq.false"
  body.add(NBitcast(dest = "oa", fromTy = NPtr(pointee = NI8), value = NLocal(name = "ra"), toTy = objTy))
  body.add(NBitcast(dest = "ob", fromTy = NPtr(pointee = NI8), value = NLocal(name = "rb"), toTy = objTy))
  var fi = 0
  while fi < ri.fieldTys.count {
    val fty = ri.fieldTys[fi]
    if not isVoidNType(fty) {
      val va = lowerRecordFieldLoad(ctx, body, ri, NVal(ty = objTy, value = NLocal(name = "oa")), ri.fieldNames[fi])
      val vb = lowerRecordFieldLoad(ctx, body, ri, NVal(ty = objTy, value = NLocal(name = "ob")), ri.fieldNames[fi])
      val eq = emitValueEqN(ctx, body, fty, localNameOf(va), localNameOf(vb))
      val nextL = "eq.f" + fi.toString()
      body.add(NCondBr(cond = NLocal(name = eq), thenLabel = nextL, elseLabel = falseL))
      body.add(NLabel(name = nextL))
    }
    fi = fi + 1
  }
  body.add(NRet(ty = NI1, value = NLitInt(v = 1i64, ty = NI1)))
  body.add(NLabel(name = falseL))
  body.add(NRet(ty = NI1, value = NLitInt(v = 0i64, ty = NI1)))
  val params: List[NParam] = newList()
  params.add(NParam(name = "ra", ty = NPtr(pointee = NI8)))
  params.add(NParam(name = "rb", ty = NPtr(pointee = NI8)))
  val attrs: List[String] = newList()
  val finalBody: List[NInsn] = newList()
  finalBody.add(NLabel(name = "entry"))
  appendInsns(finalBody, ctx.allocas)
  var bi = 1
  while bi < body.count {
    finalBody.add(body[bi])
    bi = bi + 1
  }
  NFunc(
    name = ri.irName + ".eq",
    params = params,
    retTy = NI1,
    isPublic = false,
    isExtern = false,
    body = finalBody,
    attributes = attrs
  )
}

// The local a field load produced (`lowerRecordFieldLoad` always loads into
// a fresh local for a non-Unit field).
func localNameOf(v: in NVal): String {
  match v.value {
    case NLocal(n) -> n
    case _ -> panic("Lyric.LlvmCodegen: internal — a record field load did not produce a local")
  }
}

/// Whether a record compares field by field (D164): it derives `Equals`, or
/// none of its fields is `var`.
pub func recordComparesByFieldsNative(decl: in RecordDecl, anns: in List[Annotation]): Bool {
  for a in anns {
    if a.name.segments.count == 1 and a.name.segments[0] == "derive" {
      for arg in a.args {
        match arg {
          case ABare(n, _) -> if n == "Equals" { return true }
          case _ -> ()
        }
      }
    }
  }
  not recordHasVarField(decl)
}

// ── Construction ─────────────────────────────────────────────────────────────
/// Allocate a heap object and initialise its ARC header (rc = 1 per
/// Rule 1; dtor null when the type owns no refs).
func emitHeapAlloc(ctx: in Ctx, insns: in List[NInsn], objTy: in NType, dtorName: in String): String {
  val allocStructTy = match objTy { case NPtr(pointee) -> pointee; case _ -> panic("unreachable") }
  val size = freshTmp(ctx)
  insns.add(NSizeOf(dest = size, ty = allocStructTy))
  val raw = freshTmp(ctx)
  insns.add(
    NCall(
      dest = raw,
      retTy = NPtr(pointee = NI8),
      fn = NGlobal(name = "lyric_alloc"),
      args = arg1(NI64, NLocal(name = size))
    )
  )
  val obj = freshTmp(ctx)
  insns.add(NBitcast(dest = obj, fromTy = NPtr(pointee = NI8), value = NLocal(name = raw), toTy = objTy))
  val structTy = match objTy { case NPtr(pointee) -> pointee; case _ -> panic("unreachable") }
  val rcPtr = freshTmp(ctx)
  val rcArgs: List[NArg] = newList()
  rcArgs.add(NArg(ty = NI32, value = NLitInt(v = 0i64, ty = NI32)))
  rcArgs.add(NArg(ty = NI32, value = NLitInt(v = arcRcSlot, ty = NI32)))
  insns.add(NGEP(dest = rcPtr, ty = structTy, ptr = NLocal(name = obj), indices = rcArgs))
  insns.add(NStore(ty = NI32, value = NLitInt(v = 1i64, ty = NI32), ptr = NLocal(name = rcPtr)))
  val dtorPtr = freshTmp(ctx)
  val dtorArgs: List[NArg] = newList()
  dtorArgs.add(NArg(ty = NI32, value = NLitInt(v = 0i64, ty = NI32)))
  dtorArgs.add(NArg(ty = NI32, value = NLitInt(v = arcDtorSlot, ty = NI32)))
  insns.add(NGEP(dest = dtorPtr, ty = structTy, ptr = NLocal(name = obj), indices = dtorArgs))
  if dtorName.length == 0 {
    insns.add(NStore(ty = NPtr(pointee = NI8), value = NLitNull(ty = NPtr(pointee = NI8)), ptr = NLocal(name = dtorPtr)))
  } else {
    val fnParams: List[NType] = newList()
    fnParams.add(NPtr(pointee = NI8))
    val cast = freshTmp(ctx)
    insns.add(
      NBitcast(
        dest = cast,
        fromTy = NFnPtr(params = fnParams, ret = NVoid),
        value = NGlobal(name = dtorName),
        toTy = NPtr(pointee = NI8)
      )
    )
    insns.add(NStore(ty = NPtr(pointee = NI8), value = NLocal(name = cast), ptr = NLocal(name = dtorPtr)))
  }
  // Seed the weak count to 1 (the implicit weak held while strong refs live).
  // Set through the runtime helper so the weak-count protocol (#5504) stays
  // defined in one place, lyric_weak.c.
  insns.add(NCallVoid(fn = NGlobal(name = "lyric_weak_init"), args = arg1(NPtr(pointee = NI8), NLocal(name = raw))))
  obj
}

/// What `enterDeclaringPkg` replaced, for `leaveDeclaringPkg`.
record NDeclScope {
  switched: Bool
  pkg: String
  origin: List[String]
}

// A floating-point range bound as the managed targets name it in the
// violation message: the bound as written, an integer bound without a
// fractional part.
func floatBoundText(b: in LiteralBound): String {
  if b.isFloat {
    b.d.toString()
  } else {
    b.l.toString()
  }
}

func recInfoOfType(ctx: in Ctx, t: in NType): Option[NRecInfo] {
  match t {
    case NPtr(pointee) -> {
      match pointee {
        case NStruct(name, _) -> match mapGet(ctx.recordDefs, name) {
          // A pointer to a by-value record is a raw `NativePtr`, not a record.
          case Some(ri) -> if ri.byValue { None } else { Some(value = ri) }
          case None -> None
        }
        case _ -> None
      }
    }
    // A by-value record is the struct itself, never behind a pointer.
    case NStruct(name, _) -> mapGet(ctx.recordDefs, name)
    case _ -> None
  }
}

func appendInsns(dest: in List[NInsn], src: in List[NInsn]): Unit {
  var i = 0
  while i < src.count {
    dest.add(src[i])
    i = i + 1
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §13. Function lowering and the package entry point.
// ─────────────────────────────────────────────────────────────────────────────
/// A fresh per-function view over the module-wide ctx: tickers,
/// globals, and the signature registry are shared (same underlying
/// lists/maps); variable scope, alloca hoisting, and loop stacks start
/// empty.
func freshFnCtx(mod: in Ctx, pkg: in String, retTy: in NType): Ctx {
  val slots: Map[String, String] = newMap()
  val types: Map[String, NType] = newMap()
  val enumTypes: Map[String, String] = newMap()
  val isChar: Map[String, Bool] = newMap()
  val curPkg: List[String] = newList()
  curPkg.add(pkg)
  val curFn: List[String] = newList()
  for f in mod.curFn {
    curFn.add(f)
  }
  val curRet: List[NType] = newList()
  curRet.add(retTy)
  Ctx(
    mainPkg = mod.mainPkg,
    tmpTicker = mod.tmpTicker,
    labelTicker = mod.labelTicker,
    ptrBytes = mod.ptrBytes,
    abiTriple = mod.abiTriple,
    strTicker = mod.strTicker,
    varSlots = slots,
    varTypes = types,
    varEnumTypes = enumTypes,
    varIsChar = isChar,
    recFieldChars = mod.recFieldChars,
    allocas = newList(),
    loopBreak = newList(),
    loopCont = newList(),
    globals = mod.globals,
    sigs = mod.sigs,
    pkgImportsStdString = mod.pkgImportsStdString,
    pkgImports = mod.pkgImports,
    reexportAlias = mod.reexportAlias,
    curPkg = curPkg,
    curFn = curFn,
    curRet = curRet,
    moduleVals = mod.moduleVals,
    stableNames = mod.stableNames,
    mvInits = mod.mvInits,
    mvInitTys = mod.mvInitTys,
    recordDefs = mod.recordDefs,
    unionDefs = mod.unionDefs,
    caseRefs = mod.caseRefs,
    enumDefs = mod.enumDefs,
    distinctDefs = mod.distinctDefs,
    genericRecordDefs = mod.genericRecordDefs,
    genericUnionDefs = mod.genericUnionDefs,
    genericIfaceDefs = mod.genericIfaceDefs,
    tirKnownAll = mod.tirKnownAll,
    tirOnlyFns = mod.tirOnlyFns,
    tirOnlyDecls = mod.tirOnlyDecls,
    tirOnlyKeys = mod.tirOnlyKeys,
    genericIfaceSlots = mod.genericIfaceSlots,
    pendingGenericVts = mod.pendingGenericVts,
    genericDeclPkg = mod.genericDeclPkg,
    typeKeys = mod.typeKeys,
    ifaceDecls = mod.ifaceDecls,
    moduleValueTys = mod.moduleValueTys,
    caseToGenericUnion = mod.caseToGenericUnion,
    moduleTypeDefs = mod.moduleTypeDefs,
    moduleFns = mod.moduleFns,
    unionEqFns = mod.unionEqFns,
    heapValueRecords = mod.heapValueRecords,
    recordEqFns = mod.recordEqFns,
    genericFnDefs = mod.genericFnDefs,
    genericFnPkg = mod.genericFnPkg,
    fnInstCache = mod.fnInstCache,
    instMeta = mod.instMeta,
    fnTyEnvNames = newList(),
    fnTyEnvTys = newList(),
    pendingCallRetWant = newList(),
    closureSigs = mod.closureSigs,
    trampolines = mod.trampolines,
    weakTargets = mod.weakTargets,
    listElems = mod.listElems,
    bufferElems = mod.bufferElems,
    mapKeyTys = mod.mapKeyTys,
    mapValTys = mod.mapValTys,
    ifaceInfos = mod.ifaceInfos,
    ifaceBareNameOwners = mod.ifaceBareNameOwners,
    ifaceVtables = mod.ifaceVtables,
    implDirectMethods = mod.implDirectMethods,
    implDirectMembers = mod.implDirectMembers,
    protectedRecNames = mod.protectedRecNames,
    heapOnlyRecs = mod.heapOnlyRecs,
    nativeDtors = mod.nativeDtors,
    byValueBoxes = mod.byValueBoxes,
    inlineAddrs = newMap(),
    scopeRefs = newList(),
    tempScopes = newList(),
    loopVarDepth = newList(),
    loopTempDepth = newList(),
    loopLabelIndex = newMap(),
    deferStack = newList(),
    enumTypeUndo = newList(),
    bindingUndo = newList(),
    taskElems = mod.taskElems,
    curAsyncTask = newList(),
    usesAsync = mod.usesAsync
  )
}

/// The fixed lyric-rt declarations every module carries.
func runtimeDecls(): List[NFunc] {
  val decls: List[NFunc] = newList()
  val sTy = lyricStringNType()
  decls.add(mkDecl1("lyric_retain", NVoid, NPtr(pointee = NI8)))
  decls.add(mkDecl1("lyric_release", NVoid, NPtr(pointee = NI8)))
  decls.add(mkDecl1("lyric_alloc", NPtr(pointee = NI8), NI64))
  decls.add(mkDecl3("lyric_panic_msg", NVoid, NPtr(pointee = NI8), NPtr(pointee = NI8), NI32))
  val noParams: List[NType] = newList()
  decls.add(mkDeclN("lyric_guard_shadow_enter", NPtr(pointee = NI8), noParams))
  decls.add(mkDecl1("lyric_guard_shadow_leave", NVoid, NPtr(pointee = NI8)))
  decls.add(mkDecl2("lyric_string_concat", sTy, sTy, sTy))
  decls.add(mkDecl1("lyric_string_len", NI64, sTy))
  decls.add(mkDecl2("lyric_string_char_at", NI32, sTy, NI64))
  decls.add(mkDecl2("lyric_string_byte_at", NI8, sTy, NI64))
  decls.add(mkDecl2("lyric_string_eq", NI32, sTy, sTy))
  // Same signature as `Std.ConsoleHost.consoleWriteLineFd` (Lyric `Int` fd,
  // `int32_t fd` in C), which this declaration shadows when the kernel is also
  // bundled.  The width matters: wasm-ld rejects a call whose signature differs
  // from the definition's, where x86-64 silently tolerates it.
  decls.add(mkDecl2("lyric_console_write_line", NVoid, NI32, sTy))
  decls.add(mkDecl2("lyric_console_write", NVoid, NI32, sTy))
  decls.add(mkDecl2("lyric_string_cmp", NI32, sTy, sTy))
  decls.add(mkDecl1("lyric_string_from_int", sTy, NI64))
  decls.add(mkDecl1("lyric_string_from_uint", sTy, NI64))
  decls.add(mkDecl1("lyric_string_from_float", sTy, NDouble))
  decls.add(mkDecl1("lyric_string_from_float32", sTy, NFloat))
  decls.add(mkDecl1("lyric_string_from_bool", sTy, NI32))
  decls.add(mkDecl1("lyric_string_from_char", sTy, NI32))
  decls.add(mkDecl3("lyric_string_substring", sTy, sTy, NI64, NI64))
  decls.add(mkDecl1("lyric_string_trim", sTy, sTy))
  decls.add(mkDecl1("lyric_string_trim_start", sTy, sTy))
  decls.add(mkDecl1("lyric_string_trim_end", sTy, sTy))
  decls.add(mkDecl3("lyric_string_replace", sTy, sTy, sTy, sTy))
  decls.add(mkDecl1("lyric_string_to_lower", sTy, sTy))
  decls.add(mkDecl1("lyric_string_to_upper", sTy, sTy))
  decls.add(mkDecl2("lyric_string_index_of", NI64, sTy, sTy))
  decls.add(mkDecl2("lyric_string_last_index_of", NI64, sTy, sTy))
  decls.add(mkDecl2("lyric_string_starts_with", NI32, sTy, sTy))
  decls.add(mkDecl2("lyric_string_contains", NI32, sTy, sTy))
  decls.add(mkDecl2("lyric_string_ends_with", NI32, sTy, sTy))
  decls.add(mkDecl1("lyric_string_to_cstring", NPtr(pointee = NI8), sTy))
  decls.add(mkDecl1("lyric_cstring_free", NVoid, NPtr(pointee = NI8)))
  decls.add(mkDecl1("lyric_weak_upgrade", NPtr(pointee = NI8), NPtr(pointee = NI8)))
  decls.add(mkDecl1("lyric_weak_retain", NVoid, NPtr(pointee = NI8)))
  decls.add(mkDecl1("lyric_weak_release", NVoid, NPtr(pointee = NI8)))
  decls.add(mkDecl1("lyric_weak_init", NVoid, NPtr(pointee = NI8)))
  val p8 = NPtr(pointee = NI8)
  decls.add(mkDecl1("lyric_list_new", p8, NI32))
  decls.add(mkDecl2("lyric_list_push", NVoid, p8, NI64))
  decls.add(mkDecl2("lyric_list_get", NI64, p8, NI64))
  decls.add(mkDecl3("lyric_list_set", NVoid, p8, NI64, NI64))
  decls.add(mkDecl3("lyric_list_insert", NVoid, p8, NI64, NI64))
  decls.add(mkDecl2("lyric_list_remove_at", NVoid, p8, NI64))
  decls.add(mkDecl1("lyric_list_len", NI64, p8))
  decls.add(mkDecl1("lyric_list_clear", NVoid, p8))
  decls.add(mkDecl1("lyric_list_copy", p8, p8))
  decls.add(mkDecl3("lyric_list_slice", p8, p8, NI64, NI64))
  decls.add(mkDecl2("lyric_list_concat", p8, p8, p8))
  decls.add(mkDecl2("lyric_list_append", p8, p8, NI64))
  decls.add(mkDecl2("lyric_buffer_new", p8, NI64, NI64))
  decls.add(mkDecl1("lyric_buffer_copy", p8, p8))
  decls.add(mkDecl1("lyric_buffer_unique", p8, p8))
  decls.add(mkDecl2("lyric_args_set", NVoid, NI32, NPtr(pointee = p8)))
  decls.add(mkDecl2("lyric_map_new", p8, NI32, NI32))
  decls.add(mkDecl3("lyric_map_new_custom", p8, NI32, p8, p8))
  decls.add(mkDecl2("lyric_hash_mix", NI64, NI64, NI64))
  decls.add(mkDecl1("lyric_string_hash", NI64, lyricStringNType()))
  decls.add(mkDecl1("lyric_hash_double", NI64, NDouble))
  decls.add(mkDecl1("lyric_hash_float", NI64, NFloat))
  decls.add(mkDecl3("lyric_map_set", NVoid, p8, NI64, NI64))
  decls.add(mkDecl3("lyric_map_get", NI32, p8, NI64, NPtr(pointee = NI64)))
  decls.add(mkDecl2("lyric_map_contains", NI32, p8, NI64))
  decls.add(mkDecl2("lyric_map_remove", NI32, p8, NI64))
  decls.add(mkDecl1("lyric_map_len", NI64, p8))
  decls.add(mkDecl1("lyric_map_clear", NVoid, p8))
  decls.add(mkDecl2("lyric_map_contains_value", NI32, p8, NI64))
  decls.add(mkDecl2("lyric_map_contains_string_value", NI32, p8, NI64))
  decls.add(mkDecl1("lyric_map_keys", p8, p8))
  decls.add(mkDecl3("lyric_map_equal", NI32, p8, p8, p8))
  decls.add(mkDecl3("lyric_map_hash", NI64, p8, p8, p8))
  decls.add(mkDecl2("lyric_list_hash", NI64, p8, p8))
  decls.add(mkDecl1("lyric_map_values", p8, p8))
  // Protected-type mutex kernel (N3.4) + raw free for the runtime-sized
  // mutex buffer (D-N-017).  `lyric_mutex_size()` is nullary.
  val noArgs: List[NType] = newList()
  decls.add(mkDeclN("lyric_mutex_size", NI32, noArgs))
  decls.add(mkDecl1("lyric_mutex_init", NVoid, p8))
  decls.add(mkDecl1("lyric_mutex_lock", NVoid, p8))
  decls.add(mkDecl1("lyric_mutex_unlock", NVoid, p8))
  decls.add(mkDecl1("lyric_mutex_destroy", NVoid, p8))
  decls.add(mkDecl1("lyric_mutex_wait", NVoid, p8))
  decls.add(mkDecl1("lyric_mutex_notify_all", NVoid, p8))
  decls.add(mkDecl1("lyric_free", NVoid, p8))
  // Every `NFPToSI` renders as a saturating intrinsic call (#8375); the
  // codegen converts from `double` only (a `Float` widens first).
  decls.add(mkDecl1(fpToSISatIntrinsic(NDouble, NI32), NI32, NDouble))
  decls.add(mkDecl1(fpToSISatIntrinsic(NDouble, NI64), NI64, NDouble))
  decls
}

/// The `llvm.coro.*` intrinsics and lyric-rt scheduler entry points an
/// async-using module needs (stage B2); appended to the extern
/// declarations only when the bundle lowered at least one coroutine.
func asyncRuntimeDecls(): List[NFunc] {
  val decls: List[NFunc] = newList()
  val p8 = NPtr(pointee = NI8)
  val idTys: List[NType] = newList()
  idTys.add(NI32)
  idTys.add(p8)
  idTys.add(p8)
  idTys.add(p8)
  decls.add(mkDeclN("llvm.coro.id", NToken, idTys))
  decls.add(mkDecl1("llvm.coro.alloc", NI1, NToken))
  val noTys: List[NType] = newList()
  decls.add(mkDeclN("llvm.coro.size.i64", NI64, noTys))
  decls.add(mkDecl2("llvm.coro.begin", p8, NToken, p8))
  decls.add(mkDecl2("llvm.coro.suspend", NI8, NToken, NI1))
  decls.add(mkDecl2("llvm.coro.free", p8, NToken, p8))
  // Stays `i1`: LLVM 18 rejects a `void` declaration, and LLVM 23 auto-upgrades
  // this one (the call site leaves the result unnamed for that reason).
  decls.add(mkDecl2("llvm.coro.end", NI1, p8, NI1))
  decls.add(mkDecl1("llvm.coro.resume", NVoid, p8))
  decls.add(mkDecl1("llvm.coro.destroy", NVoid, p8))
  decls.add(mkDecl1("lyric_task_new", p8, p8))
  decls.add(mkDecl1("lyric_task_defer_start", NI32, p8))
  decls.add(mkDeclN("lyric_spawn_hint", NVoid, noTys))
  decls.add(mkDeclN("lyric_ramp_done", NVoid, noTys))
  decls.add(mkDecl3("lyric_task_complete", NVoid, p8, NI64, NI32))
  decls.add(mkDecl1("lyric_task_result", NI64, p8))
  decls.add(mkDecl1("lyric_task_is_complete", NI32, p8))
  decls.add(mkDecl2("lyric_async_await", NVoid, p8, p8))
  decls.add(mkDecl2("lyric_async_sleep", NVoid, p8, NI64))
  val waitFdTys: List[NType] = newList()
  waitFdTys.add(p8)
  waitFdTys.add(NI64)
  waitFdTys.add(NI32)
  waitFdTys.add(NI64)
  decls.add(mkDeclN("lyric_async_wait_fd", NVoid, waitFdTys))
  val waitFd2Tys: List[NType] = newList()
  waitFd2Tys.add(p8)
  waitFd2Tys.add(NI64)
  waitFd2Tys.add(NI32)
  waitFd2Tys.add(NI64)
  waitFd2Tys.add(NI32)
  waitFd2Tys.add(NI64)
  decls.add(mkDeclN("lyric_async_wait_fd2", NVoid, waitFd2Tys))
  decls.add(mkDecl1("lyric_async_wait_fd_result", NI32, p8))
  decls.add(mkDecl1("lyric_task_block_on", NVoid, p8))
  decls
}

/// A thin `define` wrapping one `llvm.coro.resume`/`llvm.coro.destroy`
/// intrinsic.  The scheduler (C) resumes frames through these symbols:
/// CoroSplit emits the frame's resume/destroy function pointers as
/// `internal fastcc`, so C code must not call through the frame
/// directly — the LLVM-compiled wrapper gets the calling convention
/// right by construction (see lyric_async.c).
func coroWrapperDefine(name: in String, intrinsic: in String): NFunc {
  val p8 = NPtr(pointee = NI8)
  val params: List[NParam] = newList()
  params.add(NParam(name = "hdl", ty = p8))
  val body: List[NInsn] = newList()
  body.add(NLabel(name = "entry"))
  body.add(NCallVoid(fn = NGlobal(name = intrinsic), args = arg1(p8, NLocal(name = "hdl"))))
  body.add(NRetVoid)
  val attrs: List[String] = newList()
  NFunc(name = name, params = params, retTy = NVoid, isPublic = true, isExtern = false, body = body, attributes = attrs)
}

func mkParamList(tys: in List[NType]): List[NParam] {
  val ps: List[NParam] = newList()
  var i = 0
  while i < tys.count {
    ps.add(NParam(name = "a" + i.toString(), ty = tys[i]))
    i = i + 1
  }
  ps
}

func mkDeclN(name: in String, ret: in NType, tys: in List[NType]): NFunc {
  val noBody: List[NInsn] = newList()
  val noAttrs: List[String] = newList()
  NFunc(
    name = name,
    params = mkParamList(tys),
    retTy = ret,
    isPublic = true,
    isExtern = true,
    body = noBody,
    attributes = noAttrs
  )
}

func mkDecl1(name: in String, ret: in NType, t0: in NType): NFunc {
  val tys: List[NType] = newList()
  tys.add(t0)
  mkDeclN(name, ret, tys)
}

func mkDecl2(name: in String, ret: in NType, t0: in NType, t1: in NType): NFunc {
  val tys: List[NType] = newList()
  tys.add(t0)
  tys.add(t1)
  mkDeclN(name, ret, tys)
}

func mkDecl3(name: in String, ret: in NType, t0: in NType, t1: in NType, t2: in NType): NFunc {
  val tys: List[NType] = newList()
  tys.add(t0)
  tys.add(t1)
  tys.add(t2)
  mkDeclN(name, ret, tys)
}

func externDeclOf(ctx: in Ctx, ef: in ExternFuncDecl, typed: in Tir.TExternFuncDecl): NFunc {
  val tys: List[NType] = newList()
  // What `cAbiCovers` judges: a callback type the ABI lowering handled is already in its
  // C form (an AArch64 homogeneous float aggregate is an `[N x float]` array there), so it
  // stands in as a plain pointer instead of being mistaken for an inline array.
  val coverTys: List[NType] = newList()
  var i = 0
  val what = "extern func '" + ef.name + "'"
  while i < typed.params.count {
    // Function-typed params stay raw C function pointers (N4.5 — the
    // ctx-aware mapping would produce a closure struct); everything
    // else resolves through the registry so collection-typed extern
    // params/returns (slice/List/Map kernels, D-N-015) get the same
    // struct pointer type their call sites use.
    match typed.params[i].ty {
      case Tir.TFunc(cbParams, cbRet, _) -> {
        val cbTys: List[Tir.Ty] = newList()
        for prm in cbParams {
          cbTys.add(prm.ty)
        }
        val cbN = externCallbackNType(ctx, cbTys, cbRet, what)
        tys.add(cbN)
        coverTys.add(match callbackCAbi(ctx, cbTys, cbRet, what) { case Some(_) -> NPtr(pointee = NI8); case None -> cbN })
      }
      case t -> {
        val plain = tyToN(ctx, t, what)
        tys.add(plain)
        coverTys.add(plain)
      }
    }
    i = i + 1
  }
  val retN = tyToN(ctx, typed.ret, what)
  // A by-value record crosses as the platform's C ABI passes the struct
  // (#8009), on a target `cAbiArch` knows.
  if cAbiArch(ctx.abiTriple).length > 0 and cAbiCovers(coverTys, retN) {
    return cAbiExternDecl(ctx, ef.symbol, tys, retN)
  }
  // Backstop for `nativeByValueExternDiagnostics`: never emit an LLVM
  // aggregate where the C ABI expects the platform's struct passing.
  var k = 0
  while k < tys.count {
    if isByValueStructNType(tys[k]) {
      panic(
        "N0010: " + byValueExternMessage(ef.name, byValueRecName(tys[k]), ctx.unionDefs.containsKey(byValueRecName(tys[k])))
      )
    }
    match tys[k] {
      case NArray(_, _) -> panic("N0010: " + byValueExternMessage(ef.name, "array", false))
      case _ -> ()
    }
    k = k + 1
  }
  match retN {
    case NArray(_, _) -> panic("N0010: " + byValueExternMessage(ef.name, "array", false))
    case _ -> ()
  }
  if isByValueStructNType(retN) {
    panic(
      "N0010: " + byValueExternMessage(ef.name, byValueRecName(retN), ctx.unionDefs.containsKey(byValueRecName(retN)))
    )
  }
  mkDeclN(ef.symbol, retN, tys)
}

/// The symbol the platform's startup code calls with `(argc, argv)`.  wasi-libc's
/// `_start` reaches the program through `__main_argc_argv` (clang renames a C
/// `main(int, char**)` to it); a plain `main` there is an undefined weak
/// symbol that traps on entry.
func entryNameForTriple(triple: in String): String {
  if Str.startsWith(triple, "wasm32") {
    return "__main_argc_argv"
  }
  "main"
}

/// Synthesise the C-ABI `main` wrapper around the user's `func main`.
/// An `async func main` returns its task: drive the scheduler until it
/// completes, read the exit code, and drop the caller's task ref.
func synthCMain(
  mainPkg: in String,
  userMainRet: in NType,
  userMainIr: in String,
  mainIsAsync: in Bool,
  entryName: in String,
  initGlobalsIr: in String,
): NFunc {
  val p8 = NPtr(pointee = NI8)
  val params: List[NParam] = newList()
  params.add(NParam(name = "argc", ty = NI32))
  params.add(NParam(name = "argv", ty = NPtr(pointee = NPtr(pointee = NI8))))
  val body: List[NInsn] = newList()
  body.add(NLabel(name = "entry"))
  // Capture argc/argv before Lyric main runs so Std.Environment.args()
  // can materialise them on demand (lyric_args_get).
  val argArgs: List[NArg] = newList()
  argArgs.add(NArg(ty = NI32, value = NLocal(name = "argc")))
  argArgs.add(NArg(ty = NPtr(pointee = NPtr(pointee = NI8)), value = NLocal(name = "argv")))
  body.add(NCallVoid(fn = NGlobal(name = "lyric_args_set"), args = argArgs))
  val noArgs: List[NArg] = newList()
  if initGlobalsIr.length > 0 {
    body.add(NCallVoid(fn = NGlobal(name = initGlobalsIr), args = noArgs))
  }
  if mainIsAsync {
    body.add(NCall(dest = "task", retTy = p8, fn = NGlobal(name = userMainIr), args = noArgs))
    body.add(NCallVoid(fn = NGlobal(name = "lyric_task_block_on"), args = arg1(p8, NLocal(name = "task"))))
    match userMainRet {
      case NI32 -> {
        body.add(
          NCall(dest = "slot", retTy = NI64, fn = NGlobal(name = "lyric_task_result"), args = arg1(p8, NLocal(name = "task")))
        )
        body.add(NTrunc(dest = "code", fromTy = NI64, value = NLocal(name = "slot"), toTy = NI32))
        body.add(NCallVoid(fn = NGlobal(name = "lyric_release"), args = arg1(p8, NLocal(name = "task"))))
        body.add(NRet(ty = NI32, value = NLocal(name = "code")))
      }
      case NVoid -> {
        body.add(NCallVoid(fn = NGlobal(name = "lyric_release"), args = arg1(p8, NLocal(name = "task"))))
        body.add(NRet(ty = NI32, value = NLitInt(v = 0i64, ty = NI32)))
      }
      case _ -> panic("Lyric.LlvmCodegen: `func main` must return Int or Unit for --target native")
    }
    val asyncAttrs: List[String] = newList()
    return NFunc(
      name = entryName,
      params = params,
      retTy = NI32,
      isPublic = true,
      isExtern = false,
      body = body,
      attributes = asyncAttrs
    )
  }
  match userMainRet {
    case NI32 -> {
      body.add(NCall(dest = "code", retTy = NI32, fn = NGlobal(name = userMainIr), args = noArgs))
      body.add(NRet(ty = NI32, value = NLocal(name = "code")))
    }
    case NVoid -> {
      body.add(NCallVoid(fn = NGlobal(name = userMainIr), args = noArgs))
      body.add(NRet(ty = NI32, value = NLitInt(v = 0i64, ty = NI32)))
    }
    case _ -> panic("Lyric.LlvmCodegen: `func main` must return Int or Unit for --target native")
  }
  val attrs: List[String] = newList()
  NFunc(
    name = entryName,
    params = params,
    retTy = NI32,
    isPublic = true,
    isExtern = false,
    body = body,
    attributes = attrs
  )
}

/// The case names of the enum `Pkg.Name`, in ordinal order, from the codegen's `Pkg.Name.Case` ordinals.
func enumCaseNames(ctx: in Ctx, enumKey: in String): List[String] {
  val prefix = enumKey + "."
  val byOrdinal: Map[Int, String] = newMap()
  for k in mapKeys(ctx.enumDefs) {
    if Str.startsWith(k, prefix) {
      val rest = Str.substring(k, prefix.length)
      if not Str.contains(rest, ".") and not Str.startsWith(rest, "__") {
        match mapGet(ctx.enumDefs, k) {
          case Some(o) -> byOrdinal.add(o, rest)
          case None -> ()
        }
      }
    }
  }
  val names: List[String] = newList()
  var i = 0
  while i < byOrdinal.count {
    match mapGet(byOrdinal, i) {
      case Some(n) -> names.add(n)
      case None -> names.add("")
    }
    i = i + 1
  }
  names
}

/// `ast`, the AST path's lowering of `fn`, or its lowering from TIR when the unit carries
/// the TIR path's input and the TIR lowering covers `fn` (docs/70 phase 4a, D520).  The
/// IR name, linkage and attributes stay the AST path's; every function that stays on the
/// AST path is counted in the unit's census with the reason.
/// What the TIR lowering needs from the code generator for one unit, built once per unit: the
/// IR name of each function symbol, and the layout of each record it registered.
record TirUnitMaps {
  /// The module-level values of the bundle, by symbol (D1035): a literal one is inlined from its typed initialiser.
  modVals: Map[Int, Tir.TModuleVal] = newMap()
  fnNames: Map[Int, String]
  recs: Map[Int, LlvmTir.TirRecLayout]
  unions: Map[Int, LlvmTir.TirUnionLayout]
  cases: Map[Int, LlvmTir.TirCaseRef]
  enums: Map[Int, Bool]
  enumCases: Map[Int, Int]
  enumNames: Map[Int, List[String]] = newMap()
  /// The distinct types, by symbol, as their underlying types, and what the lowering reads of each.
  distincts: Map[Int, NType] = newMap()
  distinctInfos: Map[Int, LlvmTir.TirDistinct] = newMap()
  /// The tuple layouts registered for this unit so far, keyed as `LlvmTir.TirLowerEnv.tuples` is.
  tuples: Map[String, LlvmTir.TirRecLayout] = newMap()
  funcs: Map[String, NType] = newMap()
  lists: Map[String, NType] = newMap()
  maps: Map[String, NType] = newMap()
  tasks: Map[String, NType] = newMap()
  buffers: Map[String, NType] = newMap()
  weaks: Map[String, NType] = newMap()
  scans: Map[String, String] = newMap()
  asyncFns: Map[Int, String] = newMap()
  protRecs: Map[Int, LlvmTir.TirRecLayout] = newMap()
  /// The bodies of the members of value-generic type instances, keyed `pkg.Type__Vn.member/arity` as `sigs` is.
  instFns: Map[String, Tir.TFnDecl] = newMap()
  /// Every instance of a generic function: its symbol's table row, declaration and DefPath key, for
  /// the instantiation a call asks for (`instantiateTirFnInst`).
  instInfos: Map[Int, TirMono.InstanceInfo] = newMap()
  instDecls: Map[Int, Tir.TFnDecl] = newMap()
  instKeys: Map[Int, String] = newMap()
  /// The unit's census, which an instance of one of its own generics is counted in when it is lowered on demand.
  census: LlvmTir.TirCensus = LlvmTir.newTirCensus()
  unitPkg: String = ""
  symNames: Map[Int, String] = newMap()
  ifaces: Map[Int, LlvmTir.TirIfaceLayout] = newMap()
  ifaceMethods: Map[Int, LlvmTir.TirIfaceMethodRef] = newMap()
  ifaceVts: Map[String, String] = newMap()
  /// `LlvmTir.TirLowerEnv.implDirect`.
  implDirect: Map[String, Int] = newMap()
  /// `LlvmTir.TirLowerEnv.notifyFns`.
  notifyFns: Map[Int, Bool] = newMap()
  intrinsics: Map[Int, String] = newMap()
  /// D163: this unit's integer arithmetic panics on overflow.
  checkedArith: Bool = false
  /// `LlvmTir.TirUnitInput.rangeSubjects`.
  rangeSubjects: Map[String, String] = newMap()
  /// `LlvmTir.TirUnitInput.contractsElaborated`.
  contractsElaborated: Bool = false
  /// The IR names of the `extern func` symbols (`LlvmTir.TirLowerEnv.cExterns`).
  cExterns: Map[String, Bool] = newMap()
  /// The module-level values resolved so far, by symbol (`resolveTirGlobal`).
  globals: Map[Int, LlvmTir.TirGlobalRef] = newMap()
  /// `LlvmTir.TirLowerEnv.wireSlots`: the slot of each member of the unit's wires, by the member's symbol.
  wireSlots: Map[Int, String] = newMap()
}

/// An interface as the TIR lowering reads it: the box and vtable types the code generator chose
/// and, per method, the erased call's types and whether it is a plain method.
func tirIfaceLayout(info: in NIfaceInfo): LlvmTir.TirIfaceLayout {
  val ms: List[LlvmTir.TirIfaceMethod] = newList()
  var i = 0
  while i < info.methodNames.count {
    var plain = true
    var anySelf = info.methodRetIsSelf[i]
    for b in info.methodParamIsSelf[i] {
      if b {
        anySelf = true
      }
    }
    val selfByRef: List[Bool] = newList()
    var anySelfByRef = false
    for b in info.methodParamSelfByRef[i] {
      selfByRef.add(b)
      if b {
        anySelfByRef = true
      }
    }
    var anyByRef = false
    for b in info.methodParamByRef[i] {
      if b {
        anyByRef = true
      }
    }
    match info.methodAsyncElem[i] {
      case Some(_) -> if anyByRef or info.methodRetIsSelf[i] or anySelfByRef { plain = false }
      case None -> ()
    }
    val selfParams: List[Bool] = newList()
    for b in info.methodParamIsSelf[i] {
      selfParams.add(b)
    }
    ms.add(
      LlvmTir.TirIfaceMethod(
        name = info.methodNames[i],
        paramTys = info.methodParamTys[i],
        retTy = info.methodRetTys[i],
        plain = plain,
        byRef = if anyByRef { info.methodParamByRef[i] } else { newList() },
        selfParams = if anySelf { selfParams } else { newList() },
        selfByRef = if anySelfByRef { selfByRef } else { newList() },
        paramNames = info.methodParamNames[i],
        retIsSelf = info.methodRetIsSelf[i],
        asyncElem = info.methodAsyncElem[i]
      )
    )
    i = i + 1
  }
  LlvmTir.TirIfaceLayout(
    key = info.key,
    boxTy = ifaceBoxPtrType(info),
    structTy = ifaceBoxStructType(info),
    vtTy = ifaceVtStructType(info),
    dtor = ifaceBoxDtorName(info),
    methods = ms,
    genericSlots = info.genericSlots
  )
}

/// A union as the TIR lowering reads it: the type of a value, the struct behind it, where the
/// discriminant and the payload area sit, and each case's payload struct.
func tirUnionLayout(ui: in NUnionInfo): LlvmTir.TirUnionLayout {
  val ty = unionPtrType(ui)
  val cases: List[LlvmTir.TirCaseLayout] = newList()
  for ci in ui.cases {
    cases.add(LlvmTir.TirCaseLayout(payloadTy = casePayloadStructType(ui, ci), fieldTys = ci.fieldTys))
  }
  LlvmTir.TirUnionLayout(
    ty = ty,
    structTy = if ui.inline { ty } else { match ty { case NPtr(p) -> p; case t -> t } },
    inline = ui.inline,
    payloadWords = ui.payloadWords,
    discIdx = unionDiscIdx(ui).toInt(),
    payloadIdx = unionPayloadIdx(ui).toInt(),
    dtor = if not ui.inline and unionHasRefFields(ui) { unionDtorName(ui) } else { "" },
    cases = cases
  )
}

/// The LLVM type of each record, union and enum laid out so far, by symbol.
func tirKnownTypes(
  recs: in Map[Int, LlvmTir.TirRecLayout],
  unions: in Map[Int, LlvmTir.TirUnionLayout],
  enums: in Map[Int, Bool],
  distincts: in Map[Int, NType],
  protRecs: in Map[Int, LlvmTir.TirRecLayout],
): Map[Int, NType] {
  val known: Map[Int, NType] = newMap()
  for id in mapKeys(protRecs) {
    match mapGet(protRecs, id) {
      case Some(l) -> known.add(id, l.ty)
      case None -> ()
    }
  }
  for id in mapKeys(recs) {
    match mapGet(recs, id) {
      case Some(l) -> known.add(id, l.ty)
      case None -> ()
    }
  }
  for id in mapKeys(unions) {
    match mapGet(unions, id) {
      case Some(l) -> known.add(id, l.ty)
      case None -> ()
    }
  }
  for id in mapKeys(enums) {
    known.add(id, NI32)
  }
  for id in mapKeys(distincts) {
    match mapGet(distincts, id) {
      case Some(t) -> known.add(id, t)
      case None -> ()
    }
  }
  known
}

/// A type argument of a generic instance as the code generator lays it out: `LlvmTir.tirInstArgN`'s
/// scalars and known types, and the tuples, slices, lists and maps of those.
func tirInstArg(ctx: in Ctx, known: in Map[Int, NType], t: in Tir.Ty): Option[NType] {
  match t {
    case Tir.TTuple(es) -> {
      val tys: List[NType] = newList()
      for e in es {
        match tirInstArg(ctx, known, e) {
          case Some(n) -> tys.add(n)
          case None -> return None
        }
      }
      Some(value = recPtrType(tupleRecInfo(ctx, tys)))
    }
    case Tir.TSlice(e) -> match tirInstArg(ctx, known, e) {
      case Some(n) -> Some(value = listNType(ctx, n))
      case None -> None
    }
    // `array[N, T]` at a known length is the inline array `[N x T]` when its element is held by value and the list
    // the AST path uses otherwise (`LlvmTir.arrayType`).
    case Tir.TArray(len, el) -> match len {
      case Tir.ALKnown(k) -> match tirInstArg(ctx, known, el) {
        case Some(n) -> if LlvmTir.tirInlineElemOk(n) {
          Some(value = NArray(elem = n, size = k))
        } else {
          Some(value = listNType(ctx, n))
        }
        case None -> None
      }
      case _ -> None
    }
    case Tir.TNamed(bs, bargs) -> {
      // The built-in `buffer[T]` (D185): a counted block registered per element type.
      if bs.id == -2 and bargs.count == 1 {
        match tirInstArg(ctx, known, bargs[0]) {
          case Some(en) -> Some(value = bufferNType(ctx, en))
          case None -> None
        }
      } else {
        match LlvmTir.tirInstArgN(known, t) {
          case Some(n) -> Some(value = n)
          case None -> LlvmTir.tirInstArgN(ctx.tirKnownAll, t)
        }
      }
    }
    // `Never` is `Unit`'s void in a layout (`typeToN`), so `Result[Never, String]` is laid out as the AST path does.
    case Tir.TNever -> Some(value = NVoid)
    case Tir.TFunc(ps, r, isAsync) -> {
      if isAsync {
        return None
      }
      val ptys: List[NType] = newList()
      for p in ps {
        match p.mode {
          case Tir.TMIn -> ()
          case _ -> return None
        }
        match tirInstArg(ctx, known, p.ty) {
          case Some(n) -> ptys.add(n)
          case None -> return None
        }
      }
      match tirInstArg(ctx, known, r) {
        case Some(rn) -> Some(value = closureNType(ctx, ptys, rn))
        case None -> None
      }
    }
    case Tir.TExtern(h) -> if h.name == "lyric.native.NativePtr`1" and h.args.count == 1 {
      match tirInstArg(ctx, known, h.args[0]) {
        case Some(n) -> LlvmTir.tirNativePtrOf(n)
        case None -> None
      }
    } else if h.name == "lyric.native.NativeWeak`1" and h.args.count == 1 {
      match tirInstArg(ctx, known, h.args[0]) {
        case Some(n) -> if LlvmTir.tirWeakTargetOk(n) { Some(value = weakNType(ctx, n)) } else { None }
        case None -> None
      }
    } else if h.name == "System.Collections.Generic.List`1" and h.args.count == 1 {
      match tirInstArg(ctx, known, h.args[0]) {
        case Some(n) -> if LlvmTir.tirListElemOk(n) { Some(value = listNType(ctx, n)) } else { None }
        case None -> None
      }
    } else if h.name == "System.Collections.Generic.Dictionary`2" and h.args.count == 2 {
      match tirInstArg(ctx, known, h.args[0]) {
        case Some(kn) -> match tirInstArg(ctx, known, h.args[1]) {
          case Some(vn) -> if LlvmTir.tirMapKeyOk(kn) and LlvmTir.tirListElemOk(vn) {
            Some(value = mapNType(ctx, kn, vn))
          } else {
            None
          }
          case None -> None
        }
        case None -> None
      }
    } else {
      None
    }
    case _ -> match LlvmTir.tirInstArgN(known, t) {
      case Some(n) -> Some(value = n)
      case None -> LlvmTir.tirInstArgN(ctx.tirKnownAll, t)
    }
  }
}

/// Whether the function `name` of `pkg` is one the TIR lowering replaces by name (`LlvmTir.lowerCollectionIntrinsic`): the
/// collection constructors and the map snapshot, size and lookup accessors, whose Lyric bodies the native backend does not
/// lower.  The one table both the per-unit and the instance registration read.
func tirCollectionIntrinsic(pkg: in String, name: in String): Bool {
  if pkg == "Std.CollectionsHost" {
    return name == "newList" or name == "newListWithCapacity" or name == "newMap" or name == "dictGetKeys" or
      name == "dictGetValues"
  }
  pkg == "Std.Collections" and (name == "mapKeys" or name == "mapValues" or name == "mapGet" or name == "mapSize")
}

/// The code generator's key of the specialisation of the value-generic type `gkey` (`Pkg.Ring`) at `lens`:
/// `Pkg.Ring__V3` (`valueRecordSpecName`).
func tirValueSpecKey(gkey: in String, lens: in List[Int]): String {
  val dot = Str.lastIndexOfRaw(gkey, ".")
  if dot < 0 {
    return valueRecordSpecName(gkey, lens)
  }
  Str.substring(gkey, 0, dot + 1) + valueRecordSpecName(Str.substring(gkey, dot + 1), lens)
}

/// Register the layouts of the generic records and unions the monomorphiser instantiated (docs/70
/// section 7.2, D500).  The layout is the one the AST path gives the same instantiation: the code
/// generator instantiates the generic over the argument types (`instantiateGenericUnionOpt`), so a
/// function lowered from TIR and one lowered from the AST agree on the LLVM type of `Option[Int]`.
/// An instance with an argument the registration does not cover stays unregistered.
func registerTirInstances(
  ctx: in Ctx,
  inst: in LlvmTir.TirUnitInput,
  recs: in Map[Int, LlvmTir.TirRecLayout],
  protRecs: in Map[Int, LlvmTir.TirRecLayout],
  unions: in Map[Int, LlvmTir.TirUnionLayout],
  enums: in Map[Int, Bool],
  distincts: in Map[Int, NType],
  cases: in Map[Int, LlvmTir.TirCaseRef],
  ifaces: in Map[Int, LlvmTir.TirIfaceLayout],
  instIr: in Map[Int, String],
): Unit {
  val known = tirKnownTypes(recs, unions, enums, distincts, protRecs)
  // An interface value is its box, so `Option[Loader]` is laid out over it.
  for iid in mapKeys(ifaces) {
    match mapGet(ifaces, iid) {
      case Some(il) -> known.add(iid, il.boxTy)
      case None -> ()
    }
  }
  for kid in mapKeys(known) {
    match mapGet(known, kid) {
      case Some(kt) -> if not ctx.tirKnownAll.containsKey(kid) { ctx.tirKnownAll.add(kid, kt) }
      case None -> ()
    }
  }
  var progress = true
  var rounds = 0
  while progress and rounds < 32 {
    progress = false
    rounds = rounds + 1
    for ii in inst.instances {
      if known.containsKey(ii.inst.id) {
        continue
      }
      val key = match mapGet(inst.names, ii.inst.id) { case Some(k) -> k; case None -> "" }
      val head = match Str.indexOf(key, "[") { case Some(b) -> Str.substring(key, 0, b); case None -> "" }
      var gkey = match Str.indexOf(head, "::") {
        case Some(sep) -> Str.substring(head, 0, sep) + "." + Str.substring(head, sep + 2)
        case None -> ""
      }
      if gkey.length == 0 {
        continue
      }
      val argTys: List[NType] = newList()
      val lens: List[Int] = newList()
      var ok = true
      for a in ii.args {
        match a {
          case TLen(n) -> lens.add(n)
          case _ -> match tirInstArg(ctx, known, a) {
            case Some(n) -> argTys.add(n)
            case None -> {
              ok = false
              if rounds == 1 and LlvmTir.tirTraceRequested() {
                Console.error("native via-TIR: instance " + key + " has an unregistered argument " + Tir.renderTy(a))
              }
            }
          }
        }
      }
      if not ok {
        continue
      }
      // A value-generic type written in source is specialised per length before the code generator sees it
      // (`Ring__V3`, D169), and the instance is that specialisation over its remaining type arguments.  A length the
      // source never writes (one only a value-generic function's instance names) has no specialisation: the layout is
      // built from the instance's own field types, the lengths substituted.
      val bareKey = gkey
      if lens.count > 0 {
        gkey = tirValueSpecKey(gkey, lens)
      }
      if lens.count > 0 and not ctx.genericUnionDefs.containsKey(gkey) and not ctx.unionDefs.containsKey(gkey) and not ctx.genericRecordDefs.containsKey(gkey) and not ctx.recordDefs.containsKey(gkey) {
        if registerTirValueType(ctx, inst, ii, known, bareKey, instIrName(gkey, argTys), recs, unions, cases, instIr) {
          progress = true
        }
      } else if ctx.genericUnionDefs.containsKey(gkey) or (lens.count > 0 and argTys.count == 0 and ctx.unionDefs.containsKey(gkey)) {
        val uiOpt = if ctx.genericUnionDefs.containsKey(gkey) {
          instantiateGenericUnionOpt(ctx, gkey, argTys)
        } else {
          mapGet(ctx.unionDefs, gkey)
        }
        match uiOpt {
          case Some(ui) -> {
            val lay = tirUnionLayout(ui)
            unions.add(ii.inst.id, lay)
            known.add(ii.inst.id, lay.ty)
            if not ui.inline {
              instIr.add(ii.inst.id, ui.irName)
              if not ctx.instMeta.containsKey(ui.irName) {
                ctx.instMeta.add(ui.irName, NInstInfo(gkey = gkey, argTys = argTys))
              }
            }
            match mapGet(inst.instCases, ii.inst.id) {
              case Some(cs) -> {
                var ci = 0
                while ci < cs.count {
                  cases.add(cs[ci].id, LlvmTir.TirCaseRef(unionId = ii.inst.id, index = ci))
                  ci = ci + 1
                }
              }
              case None -> ()
            }
            progress = true
          }
          case None -> ()
        }
      } else if ctx.genericRecordDefs.containsKey(gkey) or (lens.count > 0 and argTys.count == 0 and ctx.recordDefs.containsKey(gkey)) {
        val riOpt = if ctx.genericRecordDefs.containsKey(gkey) {
          instantiateGenericRecordOpt(ctx, gkey, argTys)
        } else {
          mapGet(ctx.recordDefs, gkey)
        }
        match riOpt {
          case Some(ri) -> {
            if ctx.protectedRecNames.containsKey(ri.irName) {
              // A protected type's instance is a heap object with its lock last, like a non-generic one
              // (`protRecs`); `known` makes locals and constructions of it lower.
              val pty = recPtrType(ri)
              protRecs.add(
                ii.inst.id,
                LlvmTir.TirRecLayout(ty = pty, fieldTys = ri.fieldTys, byValue = false, dtor = recDtorName(ri))
              )
              known.add(ii.inst.id, pty)
              progress = true
            } else {
              val lay = LlvmTir.TirRecLayout(
                ty = recPtrType(ri),
                fieldTys = ri.fieldTys,
                byValue = ri.byValue,
                dtor = if not ri.byValue and recHasRefFields(ri) { recDtorName(ri) } else { "" },
                zeroBits = ri.byValue and recHasNoDefaults(ri),
                noDefaults = recHasNoDefaults(ri),
                // An instance of a record that compares by identity does so too (`Cell[Int]`, #10425).
                identityEq = not ri.byValue and
                  match tirEntryOf(inst, ii.inst.id) { case Some(en) -> en.identityEq; case None -> false }
              )
              recs.add(ii.inst.id, lay)
              known.add(ii.inst.id, lay.ty)
              instIr.add(ii.inst.id, ri.irName)
              if not ctx.instMeta.containsKey(ri.irName) {
                ctx.instMeta.add(ri.irName, NInstInfo(gkey = gkey, argTys = argTys))
              }
              progress = true
            }
          }
          case None -> ()
        }
      }
    }
  }
  for kid in mapKeys(known) {
    match mapGet(known, kid) {
      case Some(kt) -> if not ctx.tirKnownAll.containsKey(kid) { ctx.tirKnownAll.add(kid, kt) }
      case None -> ()
    }
  }
}

/// The layout of a value-generic record or union instance that no AST specialisation declares, built from the
/// instance's entry and case entries (`Tir.Mono` has substituted the lengths in their field types).  False while a field
/// names a type not laid out yet (the caller retries), and for a protected type, whose lock this does not add.
func registerTirValueType(
  ctx: in Ctx,
  inst: in LlvmTir.TirUnitInput,
  ii: in TirMono.InstanceInfo,
  known: in Map[Int, NType],
  bareKey: in String,
  irName: in String,
  recs: in Map[Int, LlvmTir.TirRecLayout],
  unions: in Map[Int, LlvmTir.TirUnionLayout],
  cases: in Map[Int, LlvmTir.TirCaseRef],
  instIr: in Map[Int, String],
): Bool {
  val pkg = match Str.lastIndexOf(bareKey, ".") { case Some(i) -> Str.substring(bareKey, 0, i); case None -> "" }
  val typeName = match Str.lastIndexOf(bareKey, ".") {
    case Some(i) -> Str.substring(bareKey, i + 1)
    case None -> bareKey
  }
  if ctx.protectedRecNames.containsKey(bareKey) {
    return false
  }
  match mapGet(inst.instCases, ii.inst.id) {
    case Some(caseSyms) -> {
      val caseInfos: List[NUnionCaseInfo] = newList()
      var maxBytes = 0
      var byValueFields = true
      // A case field may refer back to this union; a stub lets the reference resolve (as for a generic union).
      known.add(ii.inst.id, NPtr(pointee = NI8))
      for cs in caseSyms {
        val names: List[String] = newList()
        val tys: List[NType] = newList()
        match tirEntryOf(inst, cs.id) {
          case Some(en) -> {
            for f in en.fields {
              names.add(f.name)
              match tirInstArg(ctx, known, f.ty) {
                case Some(t) -> {
                  tys.add(t)
                  if not isByValueFieldNType(t) {
                    byValueFields = false
                  }
                }
                case None -> {
                  known.remove(ii.inst.id)
                  return false
                }
              }
            }
          }
          case None -> {
            known.remove(ii.inst.id)
            return false
          }
        }
        val sz = structSize(ctx, tys)
        if sz > maxBytes {
          maxBytes = sz
        }
        val caseKey = match mapGet(inst.names, cs.id) { case Some(k) -> k; case None -> "" }
        val caseName = match Str.lastIndexOf(caseKey, "::") {
          case Some(i) -> Str.substring(caseKey, i + 2)
          case None -> caseKey
        }
        caseInfos.add(NUnionCaseInfo(name = caseName, fieldNames = names, fieldTys = tys))
      }
      known.remove(ii.inst.id)
      val inline = byValueFields and not isHeapOnlyRec(ctx, pkg, typeName)
      val ui = NUnionInfo(irName = irName, cases = caseInfos, payloadWords = (maxBytes + 7) / 8, inline = inline)
      if not ctx.unionDefs.containsKey(irName) {
        ctx.unionDefs.add(irName, ui)
        ctx.moduleTypeDefs.add(NTypeDefn(name = irName, fields = unionStructFields(ui)))
        for c in caseInfos {
          if c.fieldTys.count > 0 {
            ctx.moduleTypeDefs.add(NTypeDefn(name = casePayloadStructName(ui, c.name), fields = layoutFieldTys(c.fieldTys)))
          }
        }
        if unionHasRefFields(ui) and not ui.inline {
          ctx.moduleFns.add(synthUnionDtor(ctx, ui))
        }
      }
      val lay = tirUnionLayout(ui)
      unions.add(ii.inst.id, lay)
      known.add(ii.inst.id, lay.ty)
      if not ui.inline {
        instIr.add(ii.inst.id, irName)
      }
      var ci = 0
      while ci < caseSyms.count {
        cases.add(caseSyms[ci].id, LlvmTir.TirCaseRef(unionId = ii.inst.id, index = ci))
        ci = ci + 1
      }
      true
    }
    case None -> match tirEntryOf(inst, ii.inst.id) {
      case None -> false
      case Some(en) -> {
        val names: List[String] = newList()
        val tys: List[NType] = newList()
        val dflts: List[Option[Expr]] = newList()
        var mutable = false
        var byValueFields = en.fields.count > 0
        for f in en.fields {
          names.add(f.name)
          match tirInstArg(ctx, known, f.ty) {
            case Some(t) -> {
              tys.add(t)
              if not isByValueFieldNType(t) {
                byValueFields = false
              }
            }
            case None -> return false
          }
          if f.mutable {
            mutable = true
          }
          val noDflt: Option[Expr] = None
          dflts.add(noDflt)
        }
        val byValue = byValueFields and not mutable and not isHeapOnlyRec(ctx, pkg, typeName)
        val ri = NRecInfo(irName = irName, fieldNames = names, fieldTys = tys, fieldDefaults = dflts, byValue = byValue)
        if not ctx.recordDefs.containsKey(irName) {
          ctx.recordDefs.add(irName, ri)
          if not en.identityEq {
            ctx.heapValueRecords[irName] = true
          }
          if byValue {
            ctx.moduleTypeDefs.add(NTypeDefn(name = irName, fields = layoutFieldTys(tys)))
          } else {
            val defnFields: List[NType] = newList()
            addArcHeader(defnFields)
            for t in layoutFieldTys(tys) {
              defnFields.add(t)
            }
            ctx.moduleTypeDefs.add(NTypeDefn(name = irName, fields = defnFields))
            if recHasRefFields(ri) {
              ctx.moduleFns.add(synthRecordDtor(ctx, ri))
            }
          }
        }
        val lay = LlvmTir.TirRecLayout(
          ty = recPtrType(ri),
          fieldTys = ri.fieldTys,
          byValue = ri.byValue,
          dtor = if not ri.byValue and recHasRefFields(ri) { recDtorName(ri) } else { "" },
          zeroBits = ri.byValue,
          noDefaults = true
        )
        recs.add(ii.inst.id, lay)
        known.add(ii.inst.id, lay.ty)
        instIr.add(ii.inst.id, irName)
        true
      }
    }
  }
}

func tirEntryOf(inst: in LlvmTir.TirUnitInput, id: in Int): Option[Tir.TSymEntry] {
  for en in inst.pkg.symbols {
    if en.sym.id == id {
      return Some(value = en)
    }
  }
  None
}

/// The type arguments of each monomorphised instance, by the instance's symbol.
func instArgsOf(infos: in Map[Int, TirMono.InstanceInfo]): Map[Int, List[Tir.Ty]] {
  val table: Map[Int, List[Tir.Ty]] = newMap()
  for id in mapKeys(infos) {
    match mapGet(infos, id) {
      case Some(ii) -> table.add(id, ii.args)
      case None -> ()
    }
  }
  table
}

/// The names of the instances the typed IR made that do not come from their own lowering: a standard-library collection
/// generic is an intrinsic, and a member of a value-generic type's instance (`Pkg::Ring::push[3](Int)`) is a member of
/// that type's specialisation (`Ring__V3`, D169), whose symbol is named by the specialisation's own signature and whose
/// body is the instance's.
func registerTirInstanceFns(
  sigs: in Map[String, NFuncSig],
  inputs: in List[LlvmTir.TirUnitInput],
  fnNames: in Map[Int, String],
  intrinsics: in Map[Int, String],
  instFns: in Map[String, Tir.TFnDecl],
) {
  val inst = inputs[1]
  val byInst: Map[Int, TirMono.InstanceInfo] = newMap()
  for ii in inst.instances {
    byInst.add(ii.inst.id, ii)
  }
  for f in inst.pkg.funcs {
    if byInst.containsKey(f.sym.id) {
      match mapGet(inst.names, f.sym.id) {
        case None -> ()
        case Some(key) -> match Str.indexOf(key, "::") {
          case None -> ()
          case Some(sep) -> match Str.indexOf(key, "[") {
            case None -> ()
            case Some(b) -> if b > sep + 2 {
              val bare = Str.substring(key, sep + 2, b - sep - 2)
              if tirCollectionIntrinsic(Str.substring(key, 0, sep), bare) and not intrinsics.containsKey(f.sym.id) {
                intrinsics.add(f.sym.id, bare)
              }
            }
          }
        }
      }
    }
  }
  // The members of a value-generic type's instance (`Pkg::Ring::push[3](Int)`) are the members of its specialisation
  // (`Ring__V3`, D169): the symbol is named by the specialisation's own signature and its body is the instance's, found by the
  // name the AST path gives the member (`Ring__V3.push.__inner` for a protected type's, `Ints__V3.sum` for a record's).
  for f in inst.pkg.funcs {
    match mapGet(byInst, f.sym.id) {
      case None -> ()
      case Some(ii) -> match mapGet(inst.names, f.sym.id) {
        case None -> ()
        case Some(key) -> match Str.indexOf(key, "::") {
          case None -> ()
          case Some(sep) -> match Str.indexOf(key, "[") {
            case None -> ()
            case Some(b) -> if b > sep + 2 and not f.isAsync {
              val bare = Str.substring(key, sep + 2, b - sep - 2)
              val lens: List[Int] = newList()
              var typeArgs = 0
              for a in ii.args {
                match a {
                  case TLen(n) -> lens.add(n)
                  case _ -> {
                    typeArgs = typeArgs + 1
                  }
                }
              }
              match Str.indexOf(bare, "::") {
                case None -> ()
                case Some(m) -> if lens.count > 0 and typeArgs == 0 {
                  val owner = valueRecordSpecName(Str.substring(bare, 0, m), lens)
                  val member = Str.substring(bare, m + 2)
                  val base = Str.substring(key, 0, sep) + "." + owner + "." + member
                  val arity = f.params.count.toString()
                  match mapGet(sigs, base + "/" + arity) {
                    case Some(sg) -> if not sg.isAsync {
                      if not fnNames.containsKey(f.sym.id) {
                        fnNames.add(f.sym.id, sg.irName)
                      }
                      if not instFns.containsKey(base + ".__inner/" + arity) {
                        instFns.add(base + ".__inner/" + arity, f)
                      }
                      if not instFns.containsKey(base + "/" + arity) {
                        instFns.add(base + "/" + arity, f)
                      }
                    }
                    case None -> ()
                  }
                }
              }
            }
          }
        }
      }
    }
  }
}

/// `unit` with the names of the instances unit added (every package's names, `monoTirInputs`): a type an
/// instance's arguments mention is laid out like the unit's own types.
func withInstanceNames(unit: in LlvmTir.TirUnitInput, inst: in LlvmTir.TirUnitInput): LlvmTir.TirUnitInput {
  val names: Map[Int, String] = newMap()
  for id in mapKeys(unit.names) {
    match mapGet(unit.names, id) {
      case Some(k) -> names.add(id, k)
      case None -> ()
    }
  }
  for id in mapKeys(inst.names) {
    match mapGet(inst.names, id) {
      case Some(k) -> if not names.containsKey(id) { names.add(id, k) }
      case None -> ()
    }
  }
  LlvmTir.TirUnitInput(
    pkg = unit.pkg,
    names = names,
    census = unit.census,
    checkedArith = unit.checkedArith,
    rangeSubjects = unit.rangeSubjects,
    contractsElaborated = unit.contractsElaborated
  )
}

func tirUnitMaps(
  ctx: in Ctx, sigs: in Map[String, NFuncSig], inputs: in List[LlvmTir.TirUnitInput], unitPkg: in String
): TirUnitMaps {
  // A wire member is an assignable global slot the wire's `bootstrap` fills (D1469); a `scoped` binding has no lowering on any
  // backend (#2972) and is refused where it is declared, so a wire nothing calls is not skipped.
  val wireSlots: Map[Int, String] = newMap()
  for w in inputs[0].pkg.wires {
    for m in w.members {
      match m.kind {
        case Tir.TwScoped(_) -> panic(
          "Lyric.LlvmCodegen: the wire " + unitPkg + "." + w.name + " binding " + m.name +
            " is scoped; no backend lowers scoped bindings yet (#2972)"
        )
        case _ -> ()
      }
      wireSlots.add(m.sym.id, LlvmTir.wireSlotIrName(unitPkg + "::" + w.name, m.name))
    }
  }
  val input = if inputs.count > 1 { withInstanceNames(inputs[0], inputs[1]) } else { inputs[0] }
  val fnNames: Map[Int, String] = newMap()
  // A type's DefPath key is `Pkg::Name` and a union case's `Pkg::Union::Case`: the code
  // generator keeps the layout and the lowering only reads it.  Heap records come with their
  // destructor; a protected type, a foreign record and a `@nativeDtor` type stay on the AST path.
  val recs: Map[Int, LlvmTir.TirRecLayout] = newMap()
  val unions: Map[Int, LlvmTir.TirUnionLayout] = newMap()
  val unionIds: Map[String, Int] = newMap()
  val enums: Map[Int, Bool] = newMap()
  val enumNames: Map[Int, List[String]] = newMap()
  val distincts: Map[Int, NType] = newMap()
  val distinctInfos: Map[Int, LlvmTir.TirDistinct] = newMap()
  val enumCases: Map[Int, Int] = newMap()
  val caseIds: List[Int] = newList()
  val caseKeys: List[String] = newList()
  val intrinsics: Map[Int, String] = newMap()
  val asyncFns: Map[Int, String] = newMap()
  val protRecs: Map[Int, LlvmTir.TirRecLayout] = newMap()
  // The interface, record and member lookups below read the DefPath keys that
  // `Lyric.Resolve.resolve_collect` writes (`Pkg::Type`, `Pkg::Type::method(P1)`,
  // `Pkg::Type::$impl(Iface)::method(P1)`); a change there changes these parsers.
  // A member's IR name is the AST path's: `Target.Iface.name` for an `impl` method and
  // `Record.name` for a method of a record's body, in a table keyed by the arity with the
  // receiver, which is the declaration's own parameter count.  A body method owns the `@m`
  // twin when a top-level function of the same dotted name and arity sits beside it.
  val declArity: Map[Int, Int] = newMap()
  for f in input.pkg.funcs {
    declArity.add(f.sym.id, f.params.count)
  }
  for id in mapKeys(input.names) {
    match mapGet(input.names, id) {
      case None -> ()
      case Some(key) -> match mapGet(declArity, id) {
        case None -> ()
        case Some(ar) -> {
          var sigKey = ""
          match LlvmTir.tirImplMember(key) {
            case Some(im) -> {
              sigKey = implSigKey(sigs, im, ar)
              // A protected type's members, an `impl` method's included, are registered under the bare name (D1013).
              if not sigs.containsKey(sigKey) and ctx.protectedRecNames.containsKey(im.pkg + "." + im.owner) {
                sigKey = im.pkg + "." + im.owner + "." + im.name + "/" + ar.toString()
              }
            }
            case None -> match LlvmTir.tirTypeMember(key) {
              case Some(tm) -> {
                val twinKey = tm.pkg + "." + tm.owner + "." + tm.name + "@m/" + ar.toString()
                sigKey = if sigs.containsKey(twinKey) {
                  twinKey
                } else {
                  tm.pkg + "." + tm.owner + "." + tm.name + "/" + ar.toString()
                }
              }
              case None -> ()
            }
          }
          if sigKey.length > 0 {
            match mapGet(sigs, sigKey) {
              case Some(sg) -> if not sg.isAsync { fnNames.add(id, sg.irName) }
              case None -> ()
            }
          }
        }
      }
    }
  }
  // A member of another package's type (`Df.B::Counter::bump()`): the declaration is in that package's TIR, so its arity
  // is the key's parameter count, plus the receiver a protected type's member leaves implicit.
  for id in mapKeys(input.names) {
    if declArity.containsKey(id) or fnNames.containsKey(id) {
      continue
    }
    match mapGet(input.names, id) {
      case None -> ()
      case Some(key) -> {
        val kn = LlvmTir.tirKeyParamCount(key)
        if kn >= 0 {
          var sigKey = ""
          match LlvmTir.tirImplMember(key) {
            case Some(im) -> {
              val ar = if ctx.protectedRecNames.containsKey(im.pkg + "." + im.owner) { kn + 1 } else { kn }
              sigKey = implSigKey(sigs, im, ar)
              // An `impl` method written without a receiver parameter has it implicit: the key lists the declared
              // parameters, the function the AST path names takes the receiver as well.
              if not sigs.containsKey(sigKey) {
                val withSelf = implSigKey(sigs, im, ar + 1)
                if sigs.containsKey(withSelf) {
                  sigKey = withSelf
                }
              }
              if not sigs.containsKey(sigKey) and ctx.protectedRecNames.containsKey(im.pkg + "." + im.owner) {
                sigKey = im.pkg + "." + im.owner + "." + im.name + "/" + ar.toString()
              }
            }
            case None -> match LlvmTir.tirTypeMember(key) {
              case Some(tm) -> {
                val ar = if ctx.protectedRecNames.containsKey(tm.pkg + "." + tm.owner) { kn + 1 } else { kn }
                val twinKey = tm.pkg + "." + tm.owner + "." + tm.name + "@m/" + ar.toString()
                sigKey = if sigs.containsKey(twinKey) {
                  twinKey
                } else {
                  tm.pkg + "." + tm.owner + "." + tm.name + "/" + ar.toString()
                }
              }
              case None -> ()
            }
          }
          if sigKey.length > 0 {
            match mapGet(sigs, sigKey) {
              case Some(sg) -> if not sg.isAsync { fnNames.add(id, sg.irName) }
              case None -> ()
            }
          }
        }
      }
    }
  }
  for id in mapKeys(input.names) {
    match mapGet(input.names, id) {
      case None -> ()
      case Some(key) -> match LlvmTir.tirTopLevelFn(key) {
        case Some(n) -> {
          if tirCollectionIntrinsic(n.pkg, n.name) {
            intrinsics.add(id, n.name)
          }
        }
        case None -> ()
      }
    }
  }
  for id in mapKeys(input.names) {
    match mapGet(input.names, id) {
      case None -> ()
      case Some(key) -> match LlvmTir.tirTopLevelFn(key) {
        case Some(n) -> match mapGet(sigs, n.pkg + "." + n.name + "/" + n.arity.toString()) {
          // An async callee returns a task the call site unwraps: it has its own table.
          case Some(sg) -> if sg.isAsync {
            asyncFns.add(id, sg.irName)
          } else {
            fnNames.add(id, sg.irName)
          }
          case None -> ()
        }
        case None -> match Str.indexOf(key, "::") {
          case None -> ()
          case Some(sep) -> {
            val rest = Str.substring(key, sep + 2)
            val pkg = Str.substring(key, 0, sep)
            if Str.contains(rest, "(") {
              ()
            } else if not Str.contains(rest, "::") {
              match mapGet(ctx.recordDefs, pkg + "." + rest) {
                // A record with an invariant is laid out like any other: TIR carries its construction
                // checks (D505), the boundary checks of `pub` functions and members (D507, D512) and a
                // protected type's checks at each member's exit (D509).
                case Some(ri) -> if ctx.protectedRecNames.containsKey(ri.irName) {
                  protRecs.add(
                    id,
                    LlvmTir.TirRecLayout(ty = recPtrType(ri), fieldTys = ri.fieldTys, byValue = false, dtor = recDtorName(ri))
                  )
                } else if not ctx.protectedRecNames.containsKey(ri.irName) {
                  recs.add(
                    id,
                    LlvmTir.TirRecLayout(
                      ty = recPtrType(ri),
                      fieldTys = ri.fieldTys,
                      byValue = ri.byValue,
                      dtor = if not ri.byValue and recHasRefFields(ri) { recDtorName(ri) } else { "" },
                      zeroBits = ri.byValue and recHasNoDefaults(ri),
                      noDefaults = recHasNoDefaults(ri),
                      identityEq = not ri.byValue and not ctx.heapValueRecords.containsKey(ri.irName),
                      valueBoxTy = if ri.byValue and recImplementsInterface(ctx, ri.irName) {
                        byValueBoxType(ctx, recPtrType(ri))
                      } else {
                        NVoid
                      }
                    )
                  )
                }
                case None -> match mapGet(ctx.unionDefs, pkg + "." + rest) {
                  case Some(ui) -> {
                    unions.add(id, tirUnionLayout(ui))
                    unionIds.add(pkg + "." + rest, id)
                  }
                  case None -> match mapGet(ctx.distinctDefs, pkg + "." + rest) {
                    case Some(di) -> {
                      distincts.add(id, di.underlying)
                      distinctInfos.add(
                        id,
                        LlvmTir.TirDistinct(
                          ty = di.underlying,
                          unsigned = di.isUnsigned,
                          hasRange = di.hasRange,
                          lo = di.lo,
                          hi = di.hi,
                          isFloat = di.isFloat,
                          loF = di.loF,
                          hiF = di.hiF,
                          hiExclusive = di.hiExclusive,
                          boundsText = di.boundsText,
                          name = rest
                        )
                      )
                    }
                    case None -> if ctx.enumDefs.containsKey(pkg + "." + rest + ".__enum") {
                      enums.add(id, true)
                      enumNames.add(id, enumCaseNames(ctx, pkg + "." + rest))
                    }
                  }
                }
              }
            } else {
              caseIds.add(id)
              caseKeys.add(key)
            }
          }
        }
      }
    }
  }
  val cases: Map[Int, LlvmTir.TirCaseRef] = newMap()
  var k = 0
  while k < caseIds.count {
    val key = caseKeys[k]
    match Str.indexOf(key, "::") {
      case None -> ()
      case Some(sep) -> {
        val rest = Str.substring(key, sep + 2)
        match Str.indexOf(rest, "::") {
          case None -> ()
          case Some(sep2) -> {
            val unionKey = Str.substring(key, 0, sep) + "." + Str.substring(rest, 0, sep2)
            val caseName = Str.substring(rest, sep2 + 2)
            match mapGet(unionIds, unionKey) {
              case None -> match mapGet(ctx.enumDefs, unionKey + "." + caseName) {
                case Some(ordinal) -> if ctx.enumDefs.containsKey(unionKey + ".__enum") {
                  enumCases.add(caseIds[k], ordinal)
                }
                case None -> ()
              }
              case Some(uid) -> match mapGet(ctx.unionDefs, unionKey) {
                case None -> ()
                case Some(ui) -> {
                  var ci = 0
                  while ci < ui.cases.count {
                    if ui.cases[ci].name == caseName {
                      cases.add(caseIds[k], LlvmTir.TirCaseRef(unionId = uid, index = ci))
                    }
                    ci = ci + 1
                  }
                }
              }
            }
          }
        }
      }
    }
    k = k + 1
  }
  // Non-generic interfaces (`Pkg::Name`), the heap records that may implement them and each
  // interface method's slot (`Pkg::Iface::method(...)`), then the vtable constant per pair.
  val ifaces: Map[Int, LlvmTir.TirIfaceLayout] = newMap()
  val ifaceMethods: Map[Int, LlvmTir.TirIfaceMethodRef] = newMap()
  val ifaceVts: Map[String, String] = newMap()
  val ifaceIdByName: Map[String, Int] = newMap()
  val ifaceInfoById: Map[Int, NIfaceInfo] = newMap()
  val recIrById: Map[Int, String] = newMap()
  val instIr: Map[Int, String] = newMap()
  for id in mapKeys(input.names) {
    match mapGet(input.names, id) {
      case None -> ()
      case Some(key) -> match Str.indexOf(key, "::") {
        case None -> ()
        case Some(sep) -> {
          val pkg = Str.substring(key, 0, sep)
          val rest = Str.substring(key, sep + 2)
          if not Str.contains(rest, "(") and not Str.contains(rest, "::") {
            match mapGet(ctx.ifaceInfos, pkg + "." + rest) {
              case Some(info) -> {
                ifaces.add(id, tirIfaceLayout(info))
                ifaceIdByName.add(pkg + "." + rest, id)
                ifaceInfoById.add(id, info)
              }
              case None -> match mapGet(ctx.recordDefs, pkg + "." + rest) {
                case Some(ri) -> match mapGet(recs, id) {
                  case Some(_) -> recIrById.add(id, ri.irName)
                  // A protected type is a heap object the TIR record layouts do not list; its vtable is keyed like a record's.
                  case None -> if ctx.protectedRecNames.containsKey(pkg + "." + rest) {
                    recIrById.add(id, ri.irName)
                  }
                }
                // A heap union that implements an interface (#9470) is keyed like a record.
                case None -> match mapGet(ctx.unionDefs, pkg + "." + rest) {
                  case Some(ui) -> if not ui.inline { recIrById.add(id, ui.irName) }
                  case None -> ()
                }
              }
            }
          }
        }
      }
    }
  }
  for id in mapKeys(input.names) {
    match mapGet(input.names, id) {
      case None -> ()
      case Some(key) -> match Str.indexOf(key, "::") {
        case None -> ()
        case Some(sep) -> {
          val pkg = Str.substring(key, 0, sep)
          val rest = Str.substring(key, sep + 2)
          if Str.contains(rest, "(") {
            match Str.indexOf(rest, "::") {
              case None -> ()
              case Some(m) -> {
                val owner = Str.substring(rest, 0, m)
                val after = Str.substring(rest, m + 2)
                match Str.indexOf(after, "(") {
                  case None -> ()
                  case Some(open) -> match mapGet(ifaceIdByName, pkg + "." + owner) {
                    case Some(ifaceId) -> match mapGet(ifaceInfoById, ifaceId) {
                      case Some(info) -> {
                        val mname = Str.substring(after, 0, open)
                        val slot = ifaceMethodSlot(info, mname)
                        if slot >= 0 {
                          ifaceMethods.add(id, LlvmTir.TirIfaceMethodRef(ifaceId = ifaceId, slot = slot))
                        } else {
                          for gs in info.genericSlots {
                            if Str.startsWith(gs, mname + "|") and not ifaceMethods.containsKey(id) {
                              ifaceMethods.add(
                                id,
                                LlvmTir.TirIfaceMethodRef(
                                  ifaceId = ifaceId,
                                  slot = -1,
                                  name = mname,
                                  selfFacts = match mapGet(ctx.ifaceSelfFacts, info.key + "." + mname) {
                                    case Some(f) -> f
                                    case None -> LlvmTir.TirSelfFacts()
                                  }
                                )
                              )
                            }
                          }
                        }
                      }
                      case None -> ()
                    }
                    case None -> ()
                  }
                }
              }
            }
          }
        }
      }
    }
  }
  for rid in mapKeys(recIrById) {
    match mapGet(recIrById, rid) {
      case None -> ()
      case Some(rir) -> {
        for iid in mapKeys(ifaceInfoById) {
          match mapGet(ifaceInfoById, iid) {
            case None -> ()
            case Some(info) -> if ctx.ifaceVtables.containsKey(rir + "|" + info.key) {
              ifaceVts.add(rid.toString() + "|" + iid.toString(), ifaceVtableGlobalName(rir, info))
            }
          }
        }
      }
    }
  }
  val instFns: Map[String, Tir.TFnDecl] = newMap()
  val instInfos: Map[Int, TirMono.InstanceInfo] = newMap()
  val instDecls: Map[Int, Tir.TFnDecl] = newMap()
  val instKeys: Map[Int, String] = newMap()
  if inputs.count > 1 {
    registerTirInstances(ctx, inputs[1], recs, protRecs, unions, enums, distincts, cases, ifaces, instIr)
    registerTirInstanceFns(sigs, inputs, fnNames, intrinsics, instFns)
    for ii in inputs[1].instances {
      instInfos.add(ii.inst.id, ii)
    }
    for fd in inputs[1].pkg.funcs {
      instDecls.add(fd.sym.id, fd)
    }
    for id in mapKeys(inputs[1].names) {
      match mapGet(inputs[1].names, id) {
        case Some(k) -> instKeys.add(id, k)
        case None -> ()
      }
    }
    // A body specialised from a prebuilt library's interface calls functions of that library (its private ones
    // included) that no unit's own code names (docs/76 N-P1).
    for id in mapKeys(inputs[1].names) {
      if fnNames.containsKey(id) or asyncFns.containsKey(id) {
        continue
      }
      match mapGet(inputs[1].names, id) {
        case None -> ()
        case Some(key) -> match LlvmTir.tirTopLevelFn(key) {
          case Some(n) -> match mapGet(sigs, n.pkg + "." + n.name + "/" + n.arity.toString()) {
            case Some(sg) -> if sg.isAsync {
              asyncFns.add(id, sg.irName)
            } else {
              fnNames.add(id, sg.irName)
            }
            case None -> ()
          }
          case None -> ()
        }
      }
    }
    registerTirIfaceInstances(
      ctx,
      inputs[1],
      recs,
      protRecs,
      unions,
      enums,
      distincts,
      ifaces,
      ifaceMethods,
      ifaceVts,
      ifaceInfoById,
      recIrById
    )
  }
  val modVals: Map[Int, Tir.TModuleVal] = newMap()
  for mv in input.pkg.vals {
    modVals.add(mv.sym.id, mv)
  }
  if inputs.count > 1 {
    for mv in inputs[1].sharedVals {
      if not modVals.containsKey(mv.sym.id) {
        modVals.add(mv.sym.id, mv)
      }
    }
  }
  val maps = TirUnitMaps(
    modVals = modVals,
    fnNames = fnNames,
    recs = recs,
    unions = unions,
    cases = cases,
    enums = enums,
    enumCases = enumCases,
    enumNames = enumNames,
    distincts = distincts,
    distinctInfos = distinctInfos,
    intrinsics = intrinsics,
    asyncFns = asyncFns,
    protRecs = protRecs,
    ifaces = ifaces,
    ifaceMethods = ifaceMethods,
    ifaceVts = ifaceVts,
    implDirect = ctx.implDirectMembers,
    instFns = instFns,
    instInfos = instInfos,
    instDecls = instDecls,
    instKeys = instKeys,
    census = if inputs.count > 0 { inputs[0].census } else { LlvmTir.newTirCensus() },
    unitPkg = unitPkg,
    symNames = input.names,
    checkedArith = input.checkedArith,
    rangeSubjects = input.rangeSubjects,
    contractsElaborated = input.contractsElaborated,
    cExterns = externIrNames(sigs),
    wireSlots = wireSlots
  )
  if inputs.count > 1 {
    tirGenericImplVtables(ctx, maps, inputs[1], instIr, ifaceInfoById)
  }
  maps
}

/// The vtables of the instances of generic records and unions that implement an interface through `impl[T] I for R[T]`
/// (#8300): each slot names the TIR instance of the impl's member (D1108), lowered here under the name the AST copy of
/// the member would have, so the instance and an AST call of it are one function whichever is reached first.  An
/// impl whose members the TIR does not hold, or whose member does not lower, fails the build (`tirVtableMiss`).
/// Runs once `maps` exists, since lowering a member needs it.  The by-value instances an interface value boxes (#8010)
/// are laid out with their box afterwards, as a non-generic one is.
func tirGenericImplVtables(
  ctx: in Ctx,
  maps: in TirUnitMaps,
  inst: in LlvmTir.TirUnitInput,
  instIr: in Map[Int, String],
  ifaceInfoById: in Map[Int, NIfaceInfo],
): Unit {
  for rid in mapKeys(instIr) {
    match mapGet(instIr, rid) {
      case Some(rir) -> {
        for iid in mapKeys(ifaceInfoById) {
          match mapGet(ifaceInfoById, iid) {
            case Some(info) -> {
              val k = rid.toString() + "|" + iid.toString()
              if not maps.ifaceVts.containsKey(k) {
                if ctx.ifaceVtables.containsKey(rir + "|" + info.key) {
                  maps.ifaceVts.add(k, ifaceVtableGlobalName(rir, info))
                } else {
                  match tirImplVtable(ctx, maps, inst, rid, iid, rir, info) {
                    case Some(g) -> maps.ifaceVts.add(k, g)
                    case None -> ()
                  }
                }
              }
            }
            case None -> ()
          }
        }
      }
      case None -> ()
    }
  }
  for rid in mapKeys(instIr) {
    match mapGet(instIr, rid) {
      case Some(rir) -> match mapGet(maps.recs, rid) {
        case Some(lay) -> if lay.byValue and recImplementsInterface(ctx, rir) {
          maps.recs.remove(rid)
          maps.recs.add(rid, lay.copy(valueBoxTy = byValueBoxType(ctx, lay.ty)))
        }
        case None -> ()
      }
      case None -> ()
    }
  }
}

/// The instance `rir` has a TIR impl of `info` but no vtable can be built from it.  There is no other lowering to stand in
/// (D1073), so the slot left empty would be a miscompile: the build fails naming the impl, the member and the reason.
func tirVtableMiss(rir: in String, info: in NIfaceInfo, member: in String, why: in String): Option[String] {
  panic(
    "Lyric.LlvmCodegen: the vtable of " + rir + " for " + info.key + " cannot be built from its TIR impl: member '" +
      member +
      "': " +
      why
  )
}

/// The method name an instance key of an `impl` member spells.  The key grammar is
/// `<Pkg>::<Type>[<args>]::$impl[<impl args>](<Interface>[<args>])::<method>(<parameter types>)`, so `get` of
/// `Pkg::Box[T]::$impl[Int](Holder[T])::get(Box[T])`: the method is what follows the first `)::` after `::$impl[` up to the
/// next `(`.  An interface or type argument that itself holds `)::` is not part of the grammar (type arguments are
/// bracketed, never parenthesised).
func tirImplInstanceMethod(key: in String): Option[String] {
  val marker = match Str.indexOf(key, "::$impl[") { case Some(i) -> i; case None -> return None }
  val rest = Str.substring(key, marker)
  val close = match Str.indexOf(rest, ")::") { case Some(i) -> i; case None -> return None }
  val tail = Str.substring(rest, close + 3)
  match Str.indexOf(tail, "(") {
    case Some(open) -> Some(value = Str.substring(tail, 0, open))
    case None -> None
  }
}

/// The method name a member key of a non-generic `impl` spells: `<Pkg>::<Type>::$impl(<Interface>)::<method>(<parameter types>)`.
func tirImplMemberName(key: in String): Option[String] {
  val marker = match Str.indexOf(key, "::$impl") { case Some(i) -> i; case None -> return None }
  val rest = Str.substring(key, marker)
  val close = match Str.indexOf(rest, ")::") { case Some(i) -> i; case None -> return None }
  val tail = Str.substring(rest, close + 3)
  match Str.indexOf(tail, "(") {
    case Some(open) -> Some(value = Str.substring(tail, 0, open))
    case None -> None
  }
}

/// The vtable of the instance `rir` (symbol `rid`) of a generic record or union for the interface `iid` over the TIR impl
/// of that instance: one slot per interface method, naming the member's TIR instance.  None when the instance has no such
/// impl, a method has no member in it, or a member's body does not lower (the AST specialisation stands in).
func tirImplVtable(
  ctx: in Ctx,
  maps: in TirUnitMaps,
  inst: in LlvmTir.TirUnitInput,
  rid: in Int,
  iid: in Int,
  rir: in String,
  info: in NIfaceInfo,
): Option[String] {
  val im = match mapGet(ctx.instMeta, rir) { case Some(x) -> x; case None -> return None }
  val recOpt = mapGet(ctx.recordDefs, rir)
  val selfTy = match recOpt {
    case Some(ri) -> recPtrType(ri)
    case None -> match mapGet(ctx.unionDefs, rir) {
      case Some(ui) -> unionPtrType(ui)
      case None -> return None
    }
  }
  var implDecl: Option[Tir.TImplDecl] = None
  for d in inst.pkg.impls {
    match d.target {
      case Tir.TNamed(tsym, _) -> if tsym.id == rid and d.iface.id == iid { implDecl = Some(value = d) }
      case _ -> ()
    }
  }
  val decl = match implDecl { case Some(d) -> d; case None -> return None }
  val ifDot = lastDotIndex(info.key)
  val ifaceNamed = if ifDot > 0 { Str.substring(info.key, ifDot + 1, info.key.length - ifDot - 1) } else { info.key }
  val ifaceBare = match Str.indexOf(ifaceNamed, "<") {
    case Some(lt) -> Str.substring(ifaceNamed, 0, lt)
    case None -> ifaceNamed
  }
  val recDot = lastDotIndex(im.gkey)
  if recDot <= 0 {
    return tirVtableMiss(rir, info, "", "the instance's generic key '" + im.gkey + "' has no package")
  }
  val recBare = Str.substring(im.gkey, recDot + 1, im.gkey.length - recDot - 1)
  val pkg = Str.substring(im.gkey, 0, recDot)
  val known = tirKnownTypes(maps.recs, maps.unions, maps.enums, maps.distincts, maps.protRecs)
  val implIrs: List[String] = newList()
  var i = 0
  while i < info.methodNames.count {
    var member: Option[Int] = None
    for m in decl.members {
      match mapGet(inst.names, m.id) {
        case Some(mk) -> match tirImplInstanceMethod(mk) {
          case Some(n) -> if n == info.methodNames[i] { member = Some(value = m.id) }
          case None -> ()
        }
        case None -> ()
      }
    }
    val mname = info.methodNames[i]
    val msym = match member {
      case Some(x) -> x
      case None -> return tirVtableMiss(rir, info, mname, "the impl declares no such member")
    }
    match mapGet(maps.fnNames, msym) {
      case Some(nm) -> implIrs.add(nm)
      case None -> {
        val mdecl = match mapGet(maps.instDecls, msym) {
          case Some(x) -> x
          case None -> return tirVtableMiss(rir, info, mname, "its instance has no declaration")
        }
        val mii = match mapGet(maps.instInfos, msym) {
          case Some(x) -> x
          case None -> return tirVtableMiss(rir, info, mname, "its instance has no type arguments")
        }
        if mdecl.isAsync or mdecl.params.count != info.methodParamTys[i].count + 1 {
          return tirVtableMiss(rir, info, mname, "it is async or its parameters do not match the interface method")
        }
        val envTys: List[NType] = newList()
        for a in mii.args {
          match tirInstArg(ctx, known, a) {
            case Some(n) -> envTys.add(n)
            case None -> return tirVtableMiss(rir, info, mname, "a type argument of its instance has no native layout")
          }
        }
        val irName = instIrName(
          pkg + "." + implMethodName(recBare, ifaceBare, info.methodNames[i]) + "." +
            mdecl.params.count.toString(),
          envTys
        )
        if not instantiateTirBody(ctx, maps, msym, mdecl, irName) {
          return tirVtableMiss(rir, info, mname, "its body does not lower from TIR")
        }
        implIrs.add(irName)
      }
    }
    i = i + 1
  }
  Some(value = emitGenericImplVtable(ctx, rir, info, recOpt, selfTy, implIrs))
}

/// The IR names of the signatures that are `extern func` symbols.
func externIrNames(sigs: in Map[String, NFuncSig]): Map[String, Bool] {
  val names: Map[String, Bool] = newMap()
  for k in mapKeys(sigs) {
    match mapGet(sigs, k) {
      case Some(sg) -> if sg.isExternSym { names.add(sg.irName, true) }
      case None -> ()
    }
  }
  names
}

/// The C ABI lowering the TIR lowering calls into for a by-value record at the C boundary (D896).
/// Its function-level context shares the lowering's temporary counter and alloca list, so the names it
/// picks are unique in the function.
func tirCAbiHooks(ctx: in Ctx): LlvmTir.TirCAbi {
  LlvmTir.TirCAbi(
    call = { insns: List[NInsn], allocas: List[NInsn], ticker: List[Int], callee: String, args: List[NArg], ret: NType ->
      val fctx = freshFnCtx(ctx, ctx.mainPkg, ret).copy(tmpTicker = ticker, allocas = allocas)
      cAbiExternCall(fctx, insns, callee, args, ret).value
    },
    trampoline = { name: String, closTy: NType, params: List[NType], ret: NType, userdata: Int ->
      val fctx = freshFnCtx(ctx, ctx.mainPkg, ret)
      val plan = cAbiPlanOf(fctx, params, ret)
      val cb = CCallbackAbi(params = params, ret = ret, plan = plan, userdata = userdata)
      val ptys: List[NType] = newList()
      for prm in cAbiParams(fctx, plan, params, ret) {
        ptys.add(prm.ty)
      }
      LlvmTir.TirCTramp(
        fn = cAbiTrampoline(fctx, name, closTy, cb),
        ptrTy = NFnPtr(params = ptys, ret = cRetNType(plan.ret, ret))
      )
    }
  )
}

/// The generic interfaces the monomorphised bundle instantiates (`Holder[Int]`, #7791): each instance's symbol
/// gets the layout the AST path lays out for the interface at those arguments, its method entries their vtable
/// slots, and each heap record the AST path built a vtable of it for the vtable's constant.  An instance whose
/// arguments have no native layout stays unregistered, and its users stay on the AST path with a census reason.
func registerTirIfaceInstances(
  ctx: in Ctx,
  inst: in LlvmTir.TirUnitInput,
  recs: in Map[Int, LlvmTir.TirRecLayout],
  protRecs: in Map[Int, LlvmTir.TirRecLayout],
  unions: in Map[Int, LlvmTir.TirUnionLayout],
  enums: in Map[Int, Bool],
  distincts: in Map[Int, NType],
  ifaces: in Map[Int, LlvmTir.TirIfaceLayout],
  ifaceMethods: in Map[Int, LlvmTir.TirIfaceMethodRef],
  ifaceVts: in Map[String, String],
  ifaceInfoById: in Map[Int, NIfaceInfo],
  recIrById: in Map[Int, String],
): Unit {
  val known = tirKnownTypes(recs, unions, enums, distincts, protRecs)
  for kid in mapKeys(ctx.tirKnownAll) {
    match mapGet(ctx.tirKnownAll, kid) {
      case Some(kt) -> if not known.containsKey(kid) { known.add(kid, kt) }
      case None -> ()
    }
  }
  for ii in inst.instances {
    val key = match mapGet(inst.names, ii.inst.id) { case Some(k) -> k; case None -> "" }
    val head = match Str.indexOf(key, "[") { case Some(b) -> Str.substring(key, 0, b); case None -> "" }
    val gkey = match Str.indexOf(head, "::") {
      case Some(sep) -> Str.substring(head, 0, sep) + "." + Str.substring(head, sep + 2)
      case None -> ""
    }
    if gkey.length == 0 or not ctx.genericIfaceDefs.containsKey(gkey) {
      continue
    }
    val argTys: List[NType] = newList()
    var ok = true
    for a in ii.args {
      match tirInstArg(ctx, known, a) {
        case Some(n) -> argTys.add(n)
        case None -> {
          ok = false
        }
      }
    }
    if not ok {
      continue
    }
    match instantiateGenericIfaceOpt(ctx, genericQualifiedKey(ctx, gkey), argTys) {
      case None -> ()
      case Some(info) -> {
        ifaces.add(ii.inst.id, tirIfaceLayout(info))
        ifaceInfoById.add(ii.inst.id, info)
        // The instance's method entries are `<instance key>::<method>(...)`.
        val prefix = key + "::"
        for id in mapKeys(inst.names) {
          match mapGet(inst.names, id) {
            case Some(mk) -> if Str.startsWith(mk, prefix) {
              match Str.indexOf(Str.substring(mk, prefix.length), "(") {
                case Some(open) -> {
                  val slot = ifaceMethodSlot(info, Str.substring(mk, prefix.length, open))
                  if slot >= 0 {
                    ifaceMethods.add(id, LlvmTir.TirIfaceMethodRef(ifaceId = ii.inst.id, slot = slot))
                  }
                }
                case None -> ()
              }
            }
            case None -> ()
          }
        }
        for rid in mapKeys(recIrById) {
          match mapGet(recIrById, rid) {
            case Some(rir) -> if ctx.ifaceVtables.containsKey(rir + "|" + info.key) {
              ifaceVts.add(rid.toString() + "|" + ii.inst.id.toString(), ifaceVtableGlobalName(rir, info))
            }
            case None -> ()
          }
        }
      }
    }
  }
}

/// False, after a trace line naming the check of `resolveTirGlobal` that refused the module-level value `sym`.
func tirGlobalMiss(sym: in Int, why: in String): Bool {
  if LlvmTir.tirTraceRequested() {
    Console.error("native via-TIR: no module-level value for symbol #" + toString(sym) + " (check " + why + ")")
  }
  false
}

/// The module-level `val` or `const` a TIR read names, found by the symbol's DefPath key (`Pkg::name`): a literal
/// initialiser is the constant `LlvmTir.lowerConstInit` makes of its typed initialiser (D1076), inlined at each use; any
/// other initialiser is the hoisted function whose global `registerModuleGlobal` sets up.  False when the symbol is no
/// module value the code generator holds, or its literal has no typed initialiser (the function then stays on the AST path).
func resolveTirGlobal(ctx: in Ctx, maps: in TirUnitMaps, sym: in Int): Bool {
  if maps.globals.containsKey(sym) {
    return false
  }
  val key = match mapGet(maps.symNames, sym) { case Some(k) -> k; case None -> return tirGlobalMiss(sym, "2") }
  val sep = match Str.indexOf(key, "::") { case Some(i) -> i; case None -> return tirGlobalMiss(sym, "3") }
  val rest = Str.substring(key, sep + 2)
  if Str.contains(rest, "(") or Str.contains(rest, "[") {
    return tirGlobalMiss(sym, "4")
  }
  val pkg = Str.substring(key, 0, sep)
  val mv = match mapGet(ctx.moduleVals, pkg + "." + Str.replace(rest, "::", ".")) {
    case Some(m) -> m
    case None -> return tirGlobalMiss(sym, "5")
  }
  if isLiteralInit(mv.init) {
    // The typed initialiser the builder gives the value, when it has one (D1076); the AST literal below is the fallback.
    match mapGet(maps.modVals, sym) {
      case Some(tmv) -> match LlvmTir.lowerConstInit(ctx.mainPkg, tmv.init) {
        case Some(cv) -> {
          if cv.hasText {
            maps.globals.add(
              sym,
              LlvmTir.TirGlobalRef(ty = cv.ty, initIr = "", lit = NUndef(ty = NVoid), hasText = true, text = cv.text)
            )
          } else {
            maps.globals.add(sym, LlvmTir.TirGlobalRef(ty = cv.ty, initIr = "", lit = cv.value))
          }
          return true
        }
        case None -> ()
      }
      case None -> ()
    }
    // A prebuilt library's literal value has no typed initialiser; the literal it inlines is here.
    match declaredValueTy(ctx, maps, sym, mv) {
      case Some(t) -> match literalGlobal(mv, moduleValueNType(ctx, maps, t, mv.name)) {
        case Some(g) -> {
          maps.globals.add(sym, g)
          return true
        }
        case None -> ()
      }
      case None -> ()
    }
    // No typed initialiser (the builder did not list the value) or no constant: the function stays on the AST path.
    return tirGlobalMiss(sym, "6")
  }
  val sig = match mapGet(ctx.sigs, mv.pkg + "." + mvInitFnName(mv.name) + "/0") {
    case Some(sg) -> sg
    case None -> return tirGlobalMiss(sym, "7")
  }
  val valueTy = match declaredValueTy(ctx, maps, sym, mv) {
    case Some(t) -> t
    case None -> panic(
      "error[N0036]: internal: no typed declaration of the value '" + mv.pkg + "." + mv.name +
        "'"
    )
  }
  val declared = moduleValueNType(ctx, maps, valueTy, mv.name)
  val ty = registerModuleGlobal(ctx, sig, declared)
  maps.globals.add(sym, LlvmTir.TirGlobalRef(ty = ty, initIr = sig.irName, lit = NUndef(ty = NVoid)))
  true
}

/// A module value's declared type: from the typed declaration, its initialiser function's, or a prebuilt library's
/// interface.
func declaredValueTy(ctx: in Ctx, maps: in TirUnitMaps, sym: in Int, mv: in ModuleValDef): Option[Tir.Ty] {
  match mapGet(maps.modVals, sym) {
    case Some(tmv) -> Some(value = tmv.ty)
    case None -> mapGet(ctx.moduleValueTys, mv.pkg + "." + mvInitFnName(mv.name))
  }
}

/// The type of a module-level value; it may name a generic instance, which `maps` lays out.
func moduleValueNType(ctx: in Ctx, maps: in TirUnitMaps, ty: in Tir.Ty, name: in String): NType {
  val known = tirKnownTypes(maps.recs, maps.unions, maps.enums, maps.distincts, maps.protRecs)
  match tirInstArg(ctx, known, ty) {
    case Some(n) -> n
    case None -> tyToN(ctx, ty, "module value '" + name + "'")
  }
}

/// The constant of a module-level value whose initialiser is a literal, at the value's declared type.
func literalGlobal(mv: in ModuleValDef, declared: in NType): Option[LlvmTir.TirGlobalRef] {
  val lit = match mv.init.kind { case ELiteral(l) -> l; case _ -> return None }
  match lit {
    case LString(text) -> Some(
      value = LlvmTir.TirGlobalRef(
        ty = lyricStringNType(),
        initIr = "",
        lit = NUndef(ty = NVoid),
        hasText = true,
        text = text
      )
    )
    case LFloat(v, _, _) -> Some(
      value = LlvmTir.TirGlobalRef(
        ty = declared,
        initIr = "",
        lit = NLitFloat(v = v, ty = declared)
      )
    )
    case LInt(v, _, _) -> Some(
      value = LlvmTir.TirGlobalRef(
        ty = declared,
        initIr = "",
        lit = NLitInt(v = v, ty = declared)
      )
    )
    case LBool(v) -> Some(
      value = LlvmTir.TirGlobalRef(
        ty = declared,
        initIr = "",
        lit = NLitInt(v = if v { 1i64 } else { 0i64 }, ty = declared)
      )
    )
    case LChar(cp) -> Some(
      value = LlvmTir.TirGlobalRef(
        ty = declared,
        initIr = "",
        lit = NLitInt(v = cp.toLong(), ty = declared)
      )
    )
    case _ -> None
  }
}

/// The IR name of a function that exists only on TIR: the construction checker `__lyric_checked_T` of a type with
/// `invariant:` clauses in a bundled package, which the contracts pass adds to the TIR bundle but the AST path never
/// synthesises for a bundled package.  It is lowered once, on the first call that asks for it, into the module.
/// False when `fsym` is no such function or its lowering falls back (the caller then keeps the AST path).
/// A checker lowered for a caller that later falls back to the AST path stays in the module, unused, as does anything
/// a checker whose lowering then falls back added to the module (a closure, a global).
func instantiateTirOnlyFn(ctx: in Ctx, maps: in TirUnitMaps, fsym: in Int): Bool {
  val trace = LlvmTir.tirTraceRequested()
  val key = match mapGet(maps.instKeys, fsym) {
    case Some(x) -> x
    case None -> match mapGet(ctx.tirOnlyKeys, fsym) { case Some(x) -> x; case None -> return false }
  }
  val decl = match mapGet(maps.instDecls, fsym) {
    case Some(x) -> x
    case None -> match mapGet(ctx.tirOnlyDecls, fsym) {
      case Some(x) -> x
      case None -> {
        if trace and Str.contains(key, "__lyric_checked_") {
          Console.error("native via-TIR: " + key + " has no declaration in the bundle")
        }
        return false
      }
    }
  }
  val n = match LlvmTir.tirTopLevelFn(key) {
    case Some(x) -> x
    case None -> {
      if trace and Str.contains(key, "__lyric_checked_") {
        Console.error("native via-TIR: " + key + " is not a top-level function key")
      }
      return false
    }
  }
  // The renderers a structural `toString` of a generic instance calls (D1093) are typed functions too.
  if decl.isAsync or decl.typeParams.count > 0 or not (Str.startsWith(n.name, "__lyric_checked_") or Str.startsWith(n.name, "__lyric_eq_") or Str.startsWith(n.name, "__lyric_str_")) {
    return false
  }
  if maps.fnNames.containsKey(fsym) {
    return false
  }
  val irName = n.pkg + "." + n.name
  if ctx.tirOnlyFns.containsKey(irName) {
    maps.fnNames.add(fsym, irName)
    return true
  }
  ctx.tirOnlyFns.add(irName, true)
  maps.fnNames.add(fsym, irName)
  match lowerWithTuples(ctx, maps, decl) {
    case Err(f) -> {
      if f.hard {
        panic(f.reason)
      }
      if LlvmTir.tirTraceRequested() {
        Console.error("native via-TIR: " + irName + " stays off the module: " + f.reason)
      }
      maps.fnNames.remove(fsym)
      ctx.tirOnlyFns.remove(irName)
      false
    }
    case Ok(l) -> {
      for g in l.globals {
        ctx.globals.add(g)
      }
      for xf in l.extraFns {
        ctx.moduleFns.add(xf)
      }
      for cd in l.closures {
        ctx.moduleTypeDefs.add(NTypeDefn(name = cd.implName, fields = cd.implFields))
        if cd.dtor.length > 0 {
          ctx.moduleFns.add(synthClosureDtor(ctx, cd.dtor, cd.implName, cd.implFields, cd.capTys))
        }
      }
      ctx.moduleFns.add(
        NFunc(
          name = irName,
          params = l.fn.params,
          retTy = l.fn.retTy,
          isPublic = false,
          isExtern = false,
          body = l.fn.body,
          attributes = l.fn.attributes
        )
      )
      // A renderer of one of the unit's own types is one of its functions (the record equality and construction checkers
      // are not counted).
      if Str.startsWith(n.name, "__lyric_str_") and n.pkg == maps.unitPkg {
        maps.census.lowered.add(irName)
      }
      true
    }
  }
}

/// The IR name of the instance of a generic function a TIR call names, which is instantiated
/// on demand: `fsym` is looked up among the bundle's instances, its type arguments are laid out as `tirInstArg`
/// lays them out, and the instantiation is registered under the symbol.  False when `fsym` is no instance of a generic function the code generator holds, or an
/// argument is outside what `LlvmTir.tirInstArgN` covers.
/// False, after a trace line naming the check of `instantiateTirFnInst` that refused symbol `fsym`.
func tirInstMiss(fsym: in Int, why: in String): Bool {
  if LlvmTir.tirTraceRequested() {
    Console.error("native via-TIR: no instance for symbol #" + toString(fsym) + " (check " + why + ")")
  }
  false
}

func instantiateTirFnInst(ctx: in Ctx, maps: in TirUnitMaps, fsym: in Int): Bool {
  val ii = match mapGet(maps.instInfos, fsym) {
    case Some(x) -> x
    case None -> {
      if instantiateTirOnlyFn(ctx, maps, fsym) {
        return true
      }
      return tirInstMiss(fsym, "0 (no instance info)")
    }
  }
  val decl = match mapGet(maps.instDecls, fsym) { case Some(x) -> x; case None -> return tirInstMiss(fsym, "0a") }
  val key = match mapGet(maps.instKeys, fsym) { case Some(x) -> x; case None -> return tirInstMiss(fsym, "101") }
  val sep = match Str.indexOf(key, "::") { case Some(i) -> i; case None -> return tirInstMiss(fsym, "102") }
  val br = match Str.indexOf(key, "[") { case Some(i) -> i; case None -> return tirInstMiss(fsym, "103") }
  if br <= sep + 2 {
    return tirInstMiss(fsym, "2")
  }
  val bare = Str.substring(key, sep + 2, br - sep - 2)
  if Str.contains(bare, "::") {
    val ownerName = Str.substring(bare, 0, match Str.indexOf(bare, "::") { case Some(i) -> i; case None -> bare.length })
    val ownerPkg = Str.substring(key, 0, sep)
    val ownerLens: List[Int] = newList()
    for a in ii.args {
      match a {
        case TLen(n) -> ownerLens.add(n)
        case _ -> ()
      }
    }
    val specOwner = if ownerLens.count > 0 { valueRecordSpecName(ownerName, ownerLens) } else { ownerName }
    if ctx.protectedRecNames.containsKey(ownerPkg + "." + specOwner) {
      return instantiateTirProtectedMember(ctx, maps, fsym, ii, decl, key, sep, bare)
    }
    return instantiateTirMemberInst(ctx, maps, fsym, ii, decl, ownerPkg, bare)
  }
  // The reserved map and list accessors (check 4) and the host package's extern functions have no body to
  // instantiate; the host package's ordinary generics (`dictForEachEntry`) and the other `Std.Collections`
  // generics (`mapPutAll`) are instantiated from their TIR like any other.
  val ipkg = Str.substring(key, 0, sep)
  if ipkg == "Std.CollectionsHost" and not isSomeExpr(decl.body) {
    return tirInstMiss(fsym, "3")
  }
  if bare == "mapGet" or bare == "dictGetKeys" or bare == "dictGetValues" or bare == "newList" or bare == "newListWithCapacity" or bare == "newMap" or bare == "panic" or bare == "print" or bare == "println" {
    return tirInstMiss(fsym, "4")
  }
  val gkey = ipkg + "." + bare + "/" + decl.params.count.toString()
  val known = tirKnownTypes(maps.recs, maps.unions, maps.enums, maps.distincts, maps.protRecs)
  val envTys: List[NType] = newList()
  var hasValueArg = false
  for a in ii.args {
    match a {
      case TLen(_) -> {
        hasValueArg = true
      }
      case _ -> match tirInstArg(ctx, known, a) {
        case Some(n) -> envTys.add(n)
        case None -> return tirInstMiss(fsym, "5")
      }
    }
  }
  // Two arguments of one layout (`Char` and `Int`) read differently (#9186), and a value argument has no layout, so
  // the arguments' own types and lengths are part of the instance's name.
  val tags = tirInstNameTags(ii.args)
  val mark = if tags.length > 0 { "#" + tags } else { "" }
  // A value generic has no generic definition the code generator could instantiate: the instance's own TIR body,
  // with the lengths already substituted, is lowered.
  if hasValueArg {
    return instantiateTirBody(
      ctx,
      maps,
      fsym,
      decl,
      instIrName(ipkg + "." + bare + mark + "." + decl.params.count.toString(), envTys)
    )
  }
  // The AST monomorphiser specialised the generic away (a call made from the body of a generic protected type is
  // rewritten to a function of the type's parameter), so no generic definition is held: the instance's own TIR
  // body is lowered, under the name the AST path would give the instantiation.
  val fd = match mapGet(ctx.genericFnDefs, gkey) {
    case Some(x) -> x
    case None -> return instantiateTirBody(
      ctx,
      maps,
      fsym,
      decl,
      instIrName(ipkg + "." + bare + mark + "." + decl.params.count.toString(), envTys)
    )
  }
  val pkg = match mapGet(ctx.genericFnPkg, gkey) { case Some(x) -> x; case None -> return tirInstMiss(fsym, "105") }
  val paramNames = genericParamNamesOf(fd.generics)
  if paramNames.count != envTys.count {
    return tirInstMiss(fsym, "6")
  }
  // The instance's own TIR body is lowered under the name of the generic definition and the argument layouts; a body that does
  // not lower leaves the instance unregistered, and the call that needs it fails the build with its reason.
  val tirIr = instIrName(pkg + "." + fd.name + mark + "." + fd.params.count.toString(), envTys)
  instantiateTirBody(ctx, maps, fsym, decl, tirIr)
}

/// The instance of a generic member (a method with type parameters of its own, or a method of a generic type) lowered from its
/// own TIR body under a name of the owner, the method and the arguments.  A protected type's members and the members of a
/// value-generic specialisation have their own paths.  False when an argument is outside what `tirInstArg` covers or the body does
/// not lower (the caller stays on the AST path).
func instantiateTirMemberInst(
  ctx: in Ctx,
  maps: in TirUnitMaps,
  fsym: in Int,
  ii: in TirMono.InstanceInfo,
  decl: in Tir.TFnDecl,
  pkg: in String,
  bare: in String,
): Bool {
  val known = tirKnownTypes(maps.recs, maps.unions, maps.enums, maps.distincts, maps.protRecs)
  val envTys: List[NType] = newList()
  for a in ii.args {
    match a {
      case TLen(_) -> ()
      case _ -> match tirInstArg(ctx, known, a) {
        case Some(n) -> envTys.add(n)
        case None -> return tirInstMiss(fsym, "member-argument")
      }
    }
  }
  val name = Str.replace(bare, "::", ".")
  val tags = tirInstNameTags(ii.args)
  val tagged = if tags.length > 0 { name + "#" + tags } else { name }
  instantiateTirBody(ctx, maps, fsym, decl, instIrName(pkg + "." + tagged + "." + decl.params.count.toString(), envTys))
}

/// What names an instance beyond its argument layouts.  Two arguments of one layout read differently (`Char` and `Int`
/// are both `i32`, `UInt` and `Int` differ in how they render and compare), so the arguments' own types are marked
/// (#9186); a value argument (`Vec[3]`) has no layout, so its length is written.
func tirInstNameTags(args: in List[Tir.Ty]): String {
  var tags = ""
  var marked = false
  for a in args {
    val tag = match a { case TLen(n) -> "V" + n.toString(); case _ -> tirArgSemanticTag(a) }
    if tag.length > 0 {
      marked = true
    }
    // The position of each mark is part of the name: `[Char, Int]` and `[Int, Char]` are two instances.
    tags = tags + tag + ";"
  }
  if marked {
    tags
  } else {
    ""
  }
}

/// The marks of the types in `t` that share an LLVM layout with another type but not its meaning: `c` for `Char`, `u` for `UInt`,
/// `U` for `ULong`, `n` for `Nat`, `b` for `Byte`.  Empty for a type with none of them, so an instance of an ordinary argument keeps its name.
func tirArgSemanticTag(t: in Tir.Ty): String {
  match t {
    case Tir.TPrim(k) -> match k {
      case Tir.TPChar -> "c"
      case Tir.TPUInt -> "u"
      case Tir.TPULong -> "U"
      case Tir.TPNat -> "n"
      case Tir.TPByte -> "b"
      case _ -> ""
    }
    case Tir.TTuple(es) -> tirArgSemanticTags("t", es)
    case Tir.TSlice(e) -> tirArgSemanticTags("s", [e])
    case Tir.TNullable(e) -> tirArgSemanticTags("q", [e])
    case Tir.TArray(_, e) -> tirArgSemanticTags("a", [e])
    case Tir.TNamed(_, args) -> tirArgSemanticTags("g", args)
    case _ -> ""
  }
}

func tirArgSemanticTags(open: in String, ts: in List[Tir.Ty]): String {
  var inner = ""
  for t in ts {
    inner = inner + tirArgSemanticTag(t) + ","
  }
  if inner.length == ts.count {
    return ""
  }
  open + "(" + inner + ")"
}

/// The instance `decl` of a generic function lowered from its own TIR body under `irName`, once (`fnInstCache`).
/// False when the body does not lower: the caller stays on the AST path and nothing is left in the module.
func instantiateTirBody(ctx: in Ctx, maps: in TirUnitMaps, fsym: in Int, decl: in Tir.TFnDecl, irName: in String): Bool {
  // An `async` instance is named in the coroutine table, which its call sites read.
  val table = if decl.isAsync { maps.asyncFns } else { maps.fnNames }
  if table.containsKey(fsym) {
    return tirInstMiss(fsym, "8")
  }
  if ctx.fnInstCache.containsKey(irName) {
    table.add(fsym, irName)
    return true
  }
  table.add(fsym, irName)
  match lowerWithTuples(ctx, maps, decl) {
    case Err(f) -> {
      if f.hard {
        panic(f.reason)
      }
      if LlvmTir.tirTraceRequested() {
        Console.error("native via-TIR: " + irName + " stays on the AST path: " + f.reason)
      }
      table.remove(fsym)
      false
    }
    case Ok(l) -> {
      for g in l.globals {
        ctx.globals.add(g)
      }
      for xf in l.extraFns {
        ctx.moduleFns.add(xf)
      }
      for cd in l.closures {
        ctx.moduleTypeDefs.add(NTypeDefn(name = cd.implName, fields = cd.implFields))
        if cd.dtor.length > 0 {
          ctx.moduleFns.add(synthClosureDtor(ctx, cd.dtor, cd.implName, cd.implFields, cd.capTys))
        }
      }
      ctx.moduleFns.add(
        NFunc(
          name = irName,
          params = l.fn.params,
          retTy = l.fn.retTy,
          isPublic = false,
          isExtern = false,
          body = l.fn.body,
          attributes = l.fn.attributes
        )
      )
      val pts: List[NType] = newList()
      for pp in l.fn.params {
        pts.add(pp.ty)
      }
      ctx.fnInstCache.add(irName, NFnInst(irName = irName, paramTys = pts, retTy = l.fn.retTy, isAsync = decl.isAsync))
      // An instance of a generic of the unit's own package is one of its functions.
      match mapGet(maps.instKeys, fsym) {
        case Some(k) -> if Str.startsWith(k, maps.unitPkg + "::") { maps.census.lowered.add(irName) }
        case None -> ()
      }
      true
    }
  }
}

/// The member of an instance of a generic protected type (`Pkg::Store::hit[Int](...)`), which the AST path lowers as the
/// generic pair `Type.m` (lock, call, unlock) and `Type.m.__inner` (D176, D922).  The symbol takes
/// the wrapper's IR name; the TIR body is lowered once per instance as the `__inner` function, and the wrapper is the one
/// `registerProtectedMethods` builds for a non-generic type, over the instance's layout.  Both are recorded in
/// `fnInstCache`, so an AST call site of the same instance reuses them.  False when the type is not a generic protected
/// type, an argument is outside what `tirInstArg` covers, or the body does not lower (the caller stays on the AST path).
func instantiateTirProtectedMember(
  ctx: in Ctx,
  maps: in TirUnitMaps,
  fsym: in Int,
  ii: in TirMono.InstanceInfo,
  decl: in Tir.TFnDecl,
  key: in String,
  sep: in Int,
  bare: in String,
): Bool {
  val m = match Str.indexOf(bare, "::") { case Some(i) -> i; case None -> return false }
  val declOwner = Str.substring(bare, 0, m)
  val member = Str.substring(bare, m + 2)
  val pkg = Str.substring(key, 0, sep)
  val known = tirKnownTypes(maps.recs, maps.unions, maps.enums, maps.distincts, maps.protRecs)
  val envTys: List[NType] = newList()
  val lens: List[Int] = newList()
  for a in ii.args {
    match a {
      case TLen(n) -> lens.add(n)
      case _ -> match tirInstArg(ctx, known, a) { case Some(n) -> envTys.add(n); case None -> return false }
    }
  }
  // A value-generic protected type is specialised per length before the code generator sees it (`Slots__V2`, D169).
  val owner = if lens.count > 0 { valueRecordSpecName(declOwner, lens) } else { declOwner }
  val gkey = pkg + "." + owner
  if not ctx.protectedRecNames.containsKey(gkey) or not ctx.genericRecordDefs.containsKey(gkey) or decl.params.count == 0 {
    return false
  }
  val ri = match instantiateGenericRecordOpt(ctx, gkey, envTys) { case Some(r) -> r; case None -> return false }
  val arity = decl.params.count.toString()
  val wrapperIr = instIrName(gkey + "." + member + "." + arity, envTys)
  val innerIr = instIrName(gkey + "." + member + ".__inner." + arity, envTys)
  if maps.fnNames.containsKey(fsym) {
    return false
  }
  if ctx.fnInstCache.containsKey(wrapperIr) {
    maps.fnNames.add(fsym, wrapperIr)
    return true
  }
  // Every member of a type with a `when:` barrier wakes the waiting entries at its exit.
  val prefix = pkg + "::" + declOwner + "::"
  for did in mapKeys(maps.instDecls) {
    match mapGet(maps.instDecls, did) {
      case Some(d) -> if isSomeExpr(d.barrier) {
        match mapGet(maps.instKeys, did) {
          case Some(k) -> if Str.startsWith(k, prefix) and Str.contains(k, "[") { maps.notifyFns.add(fsym, true) }
          case None -> ()
        }
      }
      case None -> ()
    }
  }
  maps.fnNames.add(fsym, wrapperIr)
  match lowerWithTuples(ctx, maps, decl) {
    case Err(f) -> {
      if f.hard {
        panic(f.reason)
      }
      if LlvmTir.tirTraceRequested() {
        Console.error("native via-TIR: " + wrapperIr + " stays on the AST path: " + f.reason)
      }
      maps.fnNames.remove(fsym)
      maps.notifyFns.remove(fsym)
      false
    }
    case Ok(l) -> {
      for g in l.globals {
        ctx.globals.add(g)
      }
      for xf in l.extraFns {
        ctx.moduleFns.add(xf)
      }
      for cd in l.closures {
        ctx.moduleTypeDefs.add(NTypeDefn(name = cd.implName, fields = cd.implFields))
        if cd.dtor.length > 0 {
          ctx.moduleFns.add(synthClosureDtor(ctx, cd.dtor, cd.implName, cd.implFields, cd.capTys))
        }
      }
      ctx.moduleFns.add(
        NFunc(
          name = innerIr,
          params = l.fn.params,
          retTy = l.fn.retTy,
          isPublic = false,
          isExtern = false,
          body = l.fn.body,
          attributes = l.fn.attributes
        )
      )
      val pnames: List[String] = newList()
      val ptys: List[NType] = newList()
      val pts: List[NType] = newList()
      var pi = 0
      while pi < l.fn.params.count {
        pts.add(l.fn.params[pi].ty)
        if pi > 0 {
          pnames.add(l.fn.params[pi].name)
          ptys.add(l.fn.params[pi].ty)
        }
        pi = pi + 1
      }
      ctx.moduleFns.add(synthProtectedWrapper(ctx, ri, recPtrType(ri), wrapperIr, innerIr, pnames, ptys, l.fn.retTy))
      ctx.fnInstCache.add(wrapperIr, NFnInst(irName = wrapperIr, paramTys = pts, retTy = l.fn.retTy, isAsync = false))
      true
    }
  }
}

/// The vtables of the implementors of an interface with methods that have type parameters of their own (N0007): each
/// slot after the methods' own holds the impl member `Tir.Mono` instantiated for that argument list, lowered here from
/// its TIR under a name of the implementor, the interface, the method and the slot.  The slots' function types come
/// from the lowered instance, so the constants are written after every function is lowered.
func finishGenericVtables(ctx: in Ctx, units: in List[CodegenUnit], mapsByPkg: in Map[String, TirUnitMaps]): Unit {
  if ctx.pendingGenericVts.count == 0 {
    return
  }
  var inst: Option[LlvmTir.TirUnitInput] = None
  for u in units {
    if u.tir.count > 1 and u.tir[1].implMethodInsts.count > 0 and not isSomeInput(inst) {
      inst = Some(value = u.tir[1])
    }
  }
  val ti = match inst { case Some(x) -> x; case None -> return }
  var genericVtFnCount = 0
  for pv in ctx.pendingGenericVts {
    val info = pv.info
    var init = match pv.byValueRec {
      case Some(bri) -> byValueVtableInitStr(
        ctx,
        nonGenericImplIrs(ctx, pv.pkg, pv.recordName, pv.ifaceName, info),
        bri,
        info,
        ctx.moduleFns
      )
      case None -> ifaceVtableInitStr(ctx, pv.pkg, pv.recordName, pv.selfPtrTy, pv.ifaceName, info)
    }
    init = Str.substring(init, 0, init.length - 2)
    var first = info.methodNames.count == 0
    for gs in info.genericSlots {
      var slotStr = "i8* null"
      for r in ti.implMethodInsts {
        val ik = match mapGet(ti.names, r.iface.id) { case Some(k) -> Str.replace(k, "::", "."); case None -> "" }
        val mk = match mapGet(ti.names, r.method.id) { case Some(k) -> k; case None -> "" }
        val bare = match Str.indexOf(mk, "(") { case Some(o) -> Str.substring(mk, 0, o); case None -> mk }
        val mname = match Str.lastIndexOf(bare, "::") { case Some(i) -> Str.substring(bare, i + 2); case None -> bare }
        val tgt = match r.target {
          case TNamed(sym, _) -> match mapGet(ti.names, sym.id) {
            case Some(k) -> Str.replace(k, "::", ".")
            case None -> ""
          }
          case _ -> ""
        }
        if ik == info.key and tgt == pv.recIr and LlvmTir.tirGenericSlotKey(mname, r.typeArgs) == gs {
          var decl: Option[Tir.TFnDecl] = None
          for fd in ti.pkg.funcs {
            if fd.sym.id == r.fn.id {
              decl = Some(value = fd)
            }
          }
          val d = match decl {
            case Some(x) -> x
            case None -> panic(
              "error[N0007]: native codegen failed: the instance of " + pv.ifaceName + "." + mname +
                " for " +
                pv.recordName +
                " has no TIR body"
            )
          }
          val maps = match mapGet(mapsByPkg, pv.pkg) {
            case Some(m) -> m
            case None -> panic("error[N0007]: native codegen failed: no TIR layout for the package " + pv.pkg)
          }
          val fname = pv.recIr + "." + pv.ifaceName + "." + mname + "__g" + toString(genericVtFnCount)
          genericVtFnCount = genericVtFnCount + 1
          if not maps.fnNames.containsKey(d.sym.id) {
            maps.fnNames.add(d.sym.id, fname)
          }
          match lowerWithTuples(ctx, maps, d) {
            case Err(f) -> panic(
              if f.hard {
                f.reason
              } else {
                "error[N0007]: native codegen failed: the instance " + gs + " of " + pv.recIr + " does not lower: " + f.reason
              }
            )
            case Ok(l) -> {
              for g in l.globals {
                ctx.globals.add(g)
              }
              for xf in l.extraFns {
                ctx.moduleFns.add(xf)
              }
              for cd in l.closures {
                ctx.moduleTypeDefs.add(NTypeDefn(name = cd.implName, fields = cd.implFields))
                if cd.dtor.length > 0 {
                  ctx.moduleFns.add(synthClosureDtor(ctx, cd.dtor, cd.implName, cd.implFields, cd.capTys))
                }
              }
              ctx.moduleFns.add(
                NFunc(
                  name = fname,
                  params = l.fn.params,
                  retTy = l.fn.retTy,
                  isPublic = false,
                  isExtern = false,
                  body = l.fn.body,
                  attributes = l.fn.attributes
                )
              )
              val pts: List[NType] = newList()
              for pp in l.fn.params {
                pts.add(pp.ty)
              }
              var slotFn = fname
              var slotRet = l.fn.retTy
              match pv.byValueRec {
                case Some(bri) -> {
                  // The slot receives the interface value's box as `self`: the thunk reads the record out of it and
                  // calls the instance with the record and the remaining arguments.
                  val thunkName = fname + ".vthunk"
                  val sf = match mapGet(ctx.ifaceSelfFacts, ik + "." + mname) { case Some(f) -> f; case None -> LlvmTir.TirSelfFacts() }
                  ctx.moduleFns.add(genericByValueThunk(ctx, thunkName, fname, l.fn.params, l.fn.retTy, bri, sf.params, sf.ret))
                  slotFn = thunkName
                  slotRet = if sf.ret { NPtr(pointee = NI8) } else { l.fn.retTy }
                  pts.clear()
                  pts.add(NPtr(pointee = NI8))
                  var pj = 1
                  while pj < l.fn.params.count {
                    pts.add(if pj - 1 < sf.params.count and sf.params[pj - 1] { NPtr(pointee = NI8) } else { l.fn.params[pj].ty })
                    pj = pj + 1
                  }
                }
                case None -> ()
              }
              slotStr = "i8* bitcast (" + nTypeToIrString(NFnPtr(params = pts, ret = slotRet)) + " @" + quoteIrIdent(slotFn) +
                " to i8*)"
            }
          }
        }
      }
      init = init + (if first { " " } else { ", " }) + slotStr
      first = false
    }
    init = init + " }"
    ctx.globals.add(
      NGlobalDef(
        name = pv.gname,
        linkage = "internal constant",
        tyStr = nTypeToIrString(ifaceVtStructType(info)),
        initStr = init,
        align = 8
      )
    )
  }
}

func isSomeInput(o: in Option[LlvmTir.TirUnitInput]): Bool {
  match o {
    case Some(_) -> true
    case None -> false
  }
}

/// Lower `d`; tuples are synthesised records, so a lowering that finds a tuple layout missing
/// reports it, the layout is registered here and the lowering runs again.  Each retry adds at
/// least one layout, and a nested tuple needs one per level.
func lowerWithTuples(
  ctx: in Ctx, maps: in TirUnitMaps, d: in Tir.TFnDecl
): Result[LlvmTir.TirLowered, LlvmTir.TirFallback] {
  var attempt = 0
  while true {
    val env = LlvmTir.TirLowerEnv(
      fnNames = maps.fnNames,
      panicFile = ctx.mainPkg,
      recs = maps.recs,
      unions = maps.unions,
      cases = maps.cases,
      enums = maps.enums,
      enumCases = maps.enumCases,
      enumNames = maps.enumNames,
      distincts = maps.distincts,
      distinctInfos = maps.distinctInfos,
      instArgs = instArgsOf(maps.instInfos),
      tuples = maps.tuples,
      funcs = maps.funcs,
      lists = maps.lists,
      maps = maps.maps,
      tasks = maps.tasks,
      buffers = maps.buffers,
      weaks = maps.weaks,
      scans = maps.scans,
      asyncFns = maps.asyncFns,
      protRecs = maps.protRecs,
      ifaces = maps.ifaces,
      ifaceMethods = maps.ifaceMethods,
      ifaceVts = maps.ifaceVts,
      implDirect = maps.implDirect,
      notifyFns = maps.notifyFns,
      intrinsics = maps.intrinsics,
      symNames = maps.symNames,
      checkedArith = maps.checkedArith,
      rangeSubjects = maps.rangeSubjects,
      contractsElaborated = maps.contractsElaborated,
      globals = maps.globals,
      wireSlots = maps.wireSlots,
      cExterns = maps.cExterns,
      cabi = if cAbiArch(ctx.abiTriple).length > 0 { Some(value = tirCAbiHooks(ctx)) } else { None }
    )
    match LlvmTir.lowerTirFunction(env, d) {
      case Ok(l) -> return Ok(value = l)
      case Err(f) -> {
        var instantiated = 0
        for gsym in f.needGlobals {
          if resolveTirGlobal(ctx, maps, gsym) {
            instantiated = instantiated + 1
          }
        }
        for fsym in f.needFns {
          if instantiateTirFnInst(ctx, maps, fsym) {
            instantiated = instantiated + 1
          }
        }
        if (f.needTuples.count == 0 and f.needFuncs.count == 0 and f.needLists.count == 0 and f.needMaps.count == 0 and f.needTasks.count == 0 and f.needBuffers.count == 0 and f.needWeaks.count == 0 and f.needScans.count == 0 and instantiated == 0) or attempt >= 8 {
          return Err(error = f)
        }
        for n in f.needTuples {
          val ri = tupleRecInfo(ctx, n.elemTys)
          maps.tuples.add(
            n.key,
            LlvmTir.TirRecLayout(
              ty = recPtrType(ri),
              fieldTys = ri.fieldTys,
              byValue = false,
              dtor = if recHasRefFields(ri) { recDtorName(ri) } else { "" }
            )
          )
        }
        for n in f.needFuncs {
          maps.funcs.add(n.key, closureNType(ctx, n.paramTys, n.retTy))
        }
        for n in f.needLists {
          maps.lists.add(n.key, listNType(ctx, n.elemTy))
        }
        for n in f.needMaps {
          maps.maps.add(n.key, mapNType(ctx, n.keyTy, n.valTy))
        }
        for n in f.needTasks {
          maps.tasks.add(n.key, taskNType(ctx, n.elemTy))
        }
        for n in f.needBuffers {
          maps.buffers.add(n.key, bufferNType(ctx, n.elemTy))
        }
        for n in f.needWeaks {
          maps.weaks.add(n.key, weakNType(ctx, n.elemTy))
        }
        for n in f.needScans {
          val scanName = if n.kind == "unionEq" {
            ensureUnionEqOfType(ctx, n.elemTy)
          } else if n.kind == "listEq" {
            ensureListEq(ctx, n.elemTy)
          } else if n.kind == "valueEq" {
            ensureValueEqOfType(ctx, n.elemTy)
          } else if n.kind == "mapKeyHash" {
            ensureMapKeyHash(ctx, n.elemTy)
          } else if n.kind == "mapKeyEq" {
            ensureMapKeyEq(ctx, n.elemTy)
          } else if n.kind == "remove" {
            ensureListRemoveValue(ctx, n.elemTy)
          } else if n.kind == "lastIndexOf" {
            ensureListLastIndexOf(ctx, n.elemTy)
          } else {
            ensureListIndexOf(ctx, n.elemTy)
          }
          maps.scans.add(n.key, scanName)
        }
        attempt = attempt + 1
      }
    }
  }
  panic("unreachable")
}

func isSomeDecl(o: in Option[Tir.TFnDecl]): Bool {
  match o {
    case Some(_) -> true
    case None -> false
  }
}

func isSomeExpr(o: in Option[Tir.TExpr]): Bool {
  match o {
    case Some(_) -> true
    case None -> false
  }
}

/// Whether some member of the protected type `owner` of `pkg` has a `when:` barrier.
func typeHasBarrierMember(input: in LlvmTir.TirUnitInput, pkg: in String, owner: in String): Bool {
  for g in input.pkg.funcs {
    if isSomeExpr(g.barrier) {
      match mapGet(input.names, g.sym.id) {
        case Some(k) -> match LlvmTir.tirTypeMember(k) {
          case Some(m) -> if m.pkg == pkg and m.owner == owner { return true }
          case None -> ()
        }
        case None -> ()
      }
    }
  }
  false
}

/// Whether the AST path's name for an `impl` method, `Target.Iface.name`, names the impl member of `owner`'s
/// `iface`: the interface is spelled as the impl wrote it, so a qualified one (`Web.Handler`) has dots of its own,
/// and the bare name stands for a qualified one too (an instance of a generic interface is named without its
/// arguments, #7791).
func implMemberNameMatches(astName: in String, owner: in String, iface: in String, name: in String): Bool {
  if astName == owner + "." + iface + "." + name {
    return true
  }
  val dot = Str.lastIndexOfRaw(iface, ".")
  val bare = if dot >= 0 { Str.substring(iface, dot + 1) } else { iface }
  astName == owner + "." + bare + "." + name
}

/// The signature-table key of an `impl` method, `Pkg.Target.Iface.name/arity`.  The interface is spelled as the impl wrote
/// it, so a key that names it qualified (`Mq.QueueConsumer`, #10222) finds the entry the AST path registered under the
/// bare name too.
func implSigKey(sigs: in Map[String, NFuncSig], im: in LlvmTir.TirImplMember, arity: in Int): String {
  val full = im.pkg + "." + im.owner + "." + im.iface + "." + im.name + "/" + arity.toString()
  if sigs.containsKey(full) {
    return full
  }
  val dot = Str.lastIndexOfRaw(im.iface, ".")
  if dot < 0 {
    return full
  }
  val bare = im.pkg + "." + im.owner + "." + Str.substring(im.iface, dot + 1) + "." + im.name + "/" + arity.toString()
  if sigs.containsKey(bare) {
    return bare
  }
  full
}

/// Whether some member of the type that the member instance `fsym` belongs to has a `when:` barrier: every member of
/// such a type wakes the waiting entries at its exit (`notifyFns`).
func instanceTypeHasBarrier(maps: in TirUnitMaps, fsym: in Int): Bool {
  val key = match mapGet(maps.instKeys, fsym) { case Some(k) -> k; case None -> return false }
  val b = match Str.indexOf(key, "[") { case Some(i) -> i; case None -> return false }
  val head = Str.substring(key, 0, b)
  val last = match Str.lastIndexOf(head, "::") { case Some(i) -> i; case None -> return false }
  val prefix = Str.substring(head, 0, last + 2)
  for did in mapKeys(maps.instDecls) {
    match mapGet(maps.instDecls, did) {
      case Some(d) -> if isSomeExpr(d.barrier) {
        match mapGet(maps.instKeys, did) {
          case Some(k) -> if Str.startsWith(k, prefix) and Str.contains(k, "[") { return true }
          case None -> ()
        }
      }
      case None -> ()
    }
  }
  false
}

/// `__lyric_str_N` and `__lyric_range_N`: the numbered helpers appended to the AST after the TIR is built.  A
/// monomorphised renderer (`__lyric_str_<mangled instance>`) is a typed function of the TIR with a body, so only the
/// all-digit suffix names the AST-only helper.
func isAstOnlyHelperName(name: in String): Bool {
  val prefix = if Str.startsWith(name, "__lyric_str_") {
    "__lyric_str_"
  } else if Str.startsWith(name, "__lyric_range_") {
    "__lyric_range_"
  } else {
    return false
  }
  if name.length == prefix.length {
    return false
  }
  var i = prefix.length
  while i < name.length {
    val ch = Str.substring(name, i, 1)
    if ch < "0" or ch > "9" {
      return false
    }
    i = i + 1
  }
  true
}

/// A function the TIR lowering refused: the build fails with the reasons it recorded (`tirTry` adds one per refusal to the census).
func nativeLoweringFailure(u: in CodegenUnit, fn: in FunctionDecl, censusBefore: in Int): NFunc {
  panic(
    "Lyric.LlvmCodegen: " + u.pkgName + "." + fn.name + " cannot be lowered for --target native: " +
      nativeLoweringReason(u, censusBefore)
  )
}

/// Why TIR lowering refused a function: the census entries added since `censusBefore`.
func nativeLoweringReason(u: in CodegenUnit, censusBefore: in Int): String {
  val reasons: List[String] = newList()
  if u.tir.count > 0 {
    val all = u.tir[0].census.fallbacks
    var k = censusBefore
    while k < all.count {
      reasons.add(all[k])
      k = k + 1
    }
  }
  var why = if reasons.count == 0 { "the typed IR of package " + u.pkgName + " was not built" } else { reasons[0] }
  var r = 1
  while r < reasons.count {
    why = why + "; " + reasons[r]
    r = r + 1
  }
  why
}

/// `sig` with a body that panics with `why`, for a standard-library function native cannot lower.
func unavailableStub(ctx: in Ctx, sig: in NFunc, why: in String): NFunc {
  val bytes = Encoding.encodeUtf8(sig.name + " is not available on --target native: " + why)
  val gname = "unavailable." + sig.name
  ctx.globals.add(
    NGlobalDef(
      name = gname,
      linkage = "private unnamed_addr constant",
      tyStr = "[" + toString(bytes.length + 1) + " x i8]",
      initStr = "c\"" + escapeIrBytes(bytes) + "\\00\"",
      align = 1
    )
  )
  val body: List[NInsn] = newList()
  body.add(NLabel(name = "entry"))
  body.add(
    NBitcast(
      dest = "why",
      fromTy = NPtr(pointee = NArray(elem = NI8, size = bytes.length + 1)),
      value = NGlobal(name = gname),
      toTy = NPtr(pointee = NI8)
    )
  )
  val args: List[NArg] = newList()
  args.add(NArg(ty = NPtr(pointee = NI8), value = NLocal(name = "why")))
  args.add(NArg(ty = NPtr(pointee = NI8), value = NLocal(name = "why")))
  args.add(NArg(ty = NI32, value = NLitInt(v = 0i64, ty = NI32)))
  body.add(NCallVoid(fn = NGlobal(name = "lyric_panic_msg"), args = args))
  body.add(NUnreachable)
  val noAttrs: List[String] = newList()
  sig.copy(body = body, isExtern = false, attributes = noAttrs)
}

/// The lowering of `fn` from TIR, tried before the AST lowering: `sig` is the signature the AST
/// path would give it, and None means the function stays on the AST path (the reason is in the
/// census).  A function the AST lowering cannot lower at all (a record pattern) is reached this way.
/// The typed IR declaration the backend lowers for `fn` of `u`: a top-level function, a record, `impl` or protected
/// member, or a member of a value-generic instance.  None when the unit has no TIR or the builder built no body.
func findTirDecl(ctx: in Ctx, u: in CodegenUnit, maps: in TirUnitMaps, fn: in FunctionDecl): Option[Tir.TFnDecl] {
  if u.tir.count == 0 {
    return None
  }
  val input = u.tir[0]
  val arity = fn.params.count
  var decl: Option[Tir.TFnDecl] = None
  var isMember = false
  // An `impl` method is named `Target.Iface.name` on the AST path, a method declared in a
  // record's body `Record.name`.
  val parts = Str.split(fn.name, ".")
  for f in input.pkg.funcs {
    match mapGet(input.names, f.sym.id) {
      case None -> ()
      case Some(key) -> match LlvmTir.tirTopLevelFn(key) {
        case None -> match LlvmTir.tirImplMember(key) {
          case None -> match LlvmTir.tirTypeMember(key) {
            case None -> ()
            case Some(tm) -> {
              // A protected entry or function is lowered as `Type.name.__inner`, its body without
              // the lock the AST path's wrapper takes.  A `when:` barrier is waited on at its entry, and every member
              // of a type that has one wakes the waiting entries at each exit (`notifyFns`).
              if parts.length == 3 and parts[2] == "__inner" and tm.pkg == u.pkgName and tm.owner == parts[0] and tm.name == parts[1] and f.params.count == arity {
                decl = Some(value = f)
                isMember = true
                if typeHasBarrierMember(input, tm.pkg, tm.owner) {
                  maps.notifyFns.add(f.sym.id, true)
                }
              }
              if isBodyMethodFn(fn) and parts.length == 2 and tm.pkg == u.pkgName and tm.owner == parts[0] and tm.name == parts[1] and f.params.count == arity {
                decl = Some(value = f)
                isMember = true
              }
            }
          }
          case Some(im) -> {
            if im.pkg == u.pkgName and implMemberNameMatches(fn.name, im.owner, im.iface, im.name) and f.params.count == arity {
              decl = Some(value = f)
              isMember = true
            }
            // A member `impl I for P` gives a protected type `P` is lowered as `P.name.__inner`, like its own entries:
            // the AST path's wrapper takes the lock and calls it.
            if parts.length == 3 and parts[2] == "__inner" and im.pkg == u.pkgName and im.owner == parts[0] and im.name == parts[1] and f.params.count == arity and ctx.protectedRecNames.containsKey(u.pkgName + "." + im.owner) {
              decl = Some(value = f)
              isMember = true
              if typeHasBarrierMember(input, im.pkg, im.owner) {
                maps.notifyFns.add(f.sym.id, true)
              }
            }
          }
        }
        case Some(n) -> {
          if n.pkg == u.pkgName and n.name == fn.name and n.arity == arity {
            decl = Some(value = f)
          }
        }
      }
    }
  }
  if not isSomeDecl(decl) {
    match mapGet(maps.instFns, u.pkgName + "." + fn.name + "/" + arity.toString()) {
      case Some(inst) -> {
        decl = Some(value = inst)
        if Str.endsWith(fn.name, ".__inner") and instanceTypeHasBarrier(maps, inst.sym.id) {
          maps.notifyFns.add(inst.sym.id, true)
        }
      }
      case None -> ()
    }
  }
  decl
}

/// The attributes of the LLVM function `fn` lowers to, an `async` one a coroutine.
func fnAttrs(ctx: in Ctx, fn: in FunctionDecl): List[String] {
  val attrs: List[String] = newList()
  if fn.isAsync {
    attrs.add("presplitcoroutine")
    if ctx.usesAsync.count == 0 {
      ctx.usesAsync.add(1)
    }
  }
  attrs
}

func isPublicFn(ctx: in Ctx, pkg: in String, fn: in FunctionDecl): Bool {
  match fn.visibility {
    case Some(_) -> true
    case None -> pkg == ctx.mainPkg
  }
}

/// The header of a function the backend does not lower: from the typed declaration as written, or from the
/// interface of the prebuilt library that defines it.
func declaredSignature(
  ctx: in Ctx, u: in CodegenUnit, maps: in TirUnitMaps, fn: in FunctionDecl, irName: in String
): NFunc {
  if u.prebuilt {
    return prebuiltSignature(ctx, u, fn, irName)
  }
  // The declaration as written: the monomorphised one names generic instances, which have no layout until a body
  // that uses them is lowered.
  match findTirDecl(ctx, u, maps, fn) {
    case Some(d) -> {
      for w in u.typedFuncs {
        if w.sym.id == d.sym.id {
          return declSignature(ctx, u.pkgName, fn, w, irName)
        }
      }
      panic("error[N0036]: internal: no typed declaration of '" + irName + "'")
    }
    case None -> panic("error[N0036]: internal: no typed declaration of '" + irName + "'")
  }
}

/// The header of a prebuilt library's function, from its interface.
func prebuiltSignature(ctx0: in Ctx, u: in CodegenUnit, fn: in FunctionDecl, irName: in String): NFunc {
  val ctx = freshFnCtx(ctx0, u.pkgName, NVoid)
  val sig = prebuiltMemberTys(ctx, u, fn)
  val retTy = tyToN(ctx, sig.ret, "the result of '" + irName + "'")
  val params: List[NParam] = newList()
  var i = 0
  while i < fn.params.count {
    val pty = tyToN(ctx, sig.params[i], "parameter '" + fn.params[i].name + "' of '" + irName + "'")
    val byRef = match fn.params[i].mode { case PMIn -> false; case _ -> true }
    val isVoid = match pty { case NVoid -> true; case _ -> false }
    params.add(
      NParam(name = "arg." + fn.params[i].name, ty = if byRef and not isVoid { NPtr(pointee = pty) } else { pty })
    )
    i = i + 1
  }
  val noBody: List[NInsn] = newList()
  NFunc(
    name = irName,
    params = params,
    retTy = if fn.isAsync { NPtr(pointee = NI8) } else { retTy },
    isPublic = isPublicFn(ctx0, u.pkgName, fn),
    isExtern = false,
    body = noBody,
    attributes = fnAttrs(ctx0, fn)
  )
}

/// The parameter types, receiver included, and result of the function `fn` of a prebuilt unit: a module value's
/// initialiser, a free function, or a member of a record, protected type or `impl`, named `Type.m`,
/// `Type.m.__inner` or `Target.Iface.m` (see `collectRecordMethods`, `collectImplMethods`).
func prebuiltMemberTys(ctx: in Ctx, u: in CodegenUnit, fn: in FunctionDecl): NMemberTys {
  val missing = "error[N0035]: internal: the interface of '" + u.pkgName + "' gives no signature for '" + fn.name + "'"
  if Str.startsWith(fn.name, mvInitFnName("")) {
    for v in u.ifaceValues {
      if mvInitFnName(v.name) == fn.name {
        return NMemberTys(params = newList(), ret = v.ty)
      }
    }
    panic(missing)
  }
  for f in u.ifaceFuncs {
    if f.name == fn.name and f.params.count == fn.params.count {
      val params: List[Tir.Ty] = newList()
      for p in f.params {
        params.add(p.ty)
      }
      return NMemberTys(params = params, ret = f.ret)
    }
  }
  val parts = Str.split(fn.name, ".")
  if parts.length < 2 {
    panic(missing)
  }
  val isInner = parts.length == 3 and parts[2] == "__inner"
  val decls = unitTypeDecls(u)
  if parts.length == 2 or isInner {
    match mapGet(decls, parts[0]) {
      case Some(decl) -> match declaredMember(decl, parts[1], fn.params.count - 1) {
        case Some(m) -> {
          val params: List[Tir.Ty] = newList()
          params.add(Tir.TNamed(sym = decl.sym, args = newList()))
          for p in m.params {
            params.add(p.ty)
          }
          return NMemberTys(params = params, ret = m.ret)
        }
        case None -> ()
      }
      case None -> ()
    }
  }
  // A member an `impl` gives its target: the interface's, at the impl's arguments.
  val owner = parts[0]
  val member = if isInner { parts[1] } else { parts[parts.length - 1] }
  for im in u.ifaceImpls {
    val target = match im.target {
      case Tir.TNamed(t, _) -> match mapGet(ctx.typeKeys, t.id) { case Some(k) -> k; case None -> "" }
      case _ -> ""
    }
    if target != u.pkgName + "." + owner {
      continue
    }
    match mapGet(ctx.ifaceDecls, im.iface) {
      case Some(iface) -> {
        if not isInner and parts.length == 3 and iface.typed.name != parts[1] {
          continue
        }
        match implMemberTys(iface, im, member, fn.params.count - 1) {
          case Some(sig) -> return sig
          case None -> ()
        }
      }
      case None -> ()
    }
  }
  panic(missing)
}

/// The signature `iface.member` has in the `impl` block `im`, receiver included.
func implMemberTys(iface: in NIfaceDecls, im: in NImplSig, member: in String, arity: in Int): Option[NMemberTys] {
  val typed = if im.ifaceArgs.count == 0 {
    iface.typed
  } else {
    match Tir.instantiateTypeDecl(iface.typed, im.ifaceArgs) {
      case Ok(d) -> d
      case Err(why) -> panic("error[N0036]: internal: the interface '" + iface.typed.name + "': " + why)
    }
  }
  val m = match declaredMember(typed, member, arity) { case Some(x) -> x; case None -> return None }
  var selfParams: List[Bool] = newList()
  var selfRet = false
  for sig in nonGenericVtableSigs(iface.written) {
    if sig.name == member and sig.params.count == arity {
      for p in sig.params {
        selfParams.add(isBareSelfTypeExpr(p.ty))
      }
      selfRet = match sig.ret { case Some(r) -> isBareSelfTypeExpr(r); case None -> false }
    }
  }
  val params: List[Tir.Ty] = newList()
  params.add(im.target)
  var i = 0
  while i < m.params.count {
    params.add(if i < selfParams.count and selfParams[i] { im.target } else { m.params[i].ty })
    i = i + 1
  }
  Some(value = NMemberTys(params = params, ret = if selfRet { im.target } else { m.ret }))
}

/// The header of a function the backend declares without lowering it (a stub), from its typed declaration.
func declSignature(modCtx: in Ctx, pkg: in String, fn: in FunctionDecl, decl: in Tir.TFnDecl, irName: in String): NFunc {
  val ctx = freshFnCtx(modCtx, pkg, NVoid)
  val retTy = tyToN(ctx, decl.ret, "the result of '" + irName + "'")
  val params: List[NParam] = newList()
  for p in decl.params {
    val pty = tyToN(ctx, p.local.ty, "parameter '" + p.local.name + "' of '" + irName + "'")
    val byRef = match p.mode { case Tir.TMIn -> false; case _ -> true }
    val isVoid = match pty { case NVoid -> true; case _ -> false }
    if byRef and not isVoid {
      params.add(NParam(name = "arg." + p.local.name, ty = NPtr(pointee = pty)))
    } else {
      params.add(NParam(name = "arg." + p.local.name, ty = pty))
    }
  }
  val noBody: List[NInsn] = newList()
  NFunc(
    name = irName,
    params = params,
    retTy = if fn.isAsync { NPtr(pointee = NI8) } else { retTy },
    isPublic = isPublicFn(modCtx, pkg, fn),
    isExtern = false,
    body = noBody,
    attributes = fnAttrs(modCtx, fn)
  )
}

/// `fn` of `u` lowered from its typed declaration as `irName`, or None (with the reason in the census) when the
/// lowering refuses it.
func tirTry(ctx: in Ctx, u: in CodegenUnit, maps: in TirUnitMaps, fn: in FunctionDecl, irName: in String): Option[NFunc] {
  if u.tir.count == 0 {
    return None
  }
  val census = u.tir[0].census
  val fnNames = maps.fnNames
  match findTirDecl(ctx, u, maps, fn) {
    case None -> {
      census.fallbacks.add(fn.name + ": no TIR body (the builder did not build it)")
      None
    }
    case Some(d) -> {
      // The AST path's name for the function stands: the lowering finds it by symbol.
      if d.isAsync {
        if not maps.asyncFns.containsKey(d.sym.id) {
          maps.asyncFns.add(d.sym.id, irName)
        }
      } else if not fnNames.containsKey(d.sym.id) {
        fnNames.add(d.sym.id, irName)
      }
      // A protected member's inner body (`.__inner`) shares the symbol of its wrapper; it is lowered under its own
      // name, or its constants and closures would take the wrapper's names a second time.
      val symTable = if d.isAsync { maps.asyncFns } else { fnNames }
      val prevName = match mapGet(symTable, d.sym.id) { case Some(n) -> n; case None -> irName }
      val renamed = prevName != irName
      if renamed {
        symTable.remove(d.sym.id)
        symTable.add(d.sym.id, irName)
      }
      val lowered = lowerWithTuples(ctx, maps, d)
      if renamed {
        symTable.remove(d.sym.id)
        symTable.add(d.sym.id, prevName)
      }
      match lowered {
        case Err(f) -> {
          if f.hard {
            panic(f.reason)
          }
          census.fallbacks.add(fn.name + ": " + f.reason)
          None
        }
        case Ok(l) -> {
          for g in l.globals {
            ctx.globals.add(g)
          }
          for xf in l.extraFns {
            ctx.moduleFns.add(xf)
          }
          for cd in l.closures {
            ctx.moduleTypeDefs.add(NTypeDefn(name = cd.implName, fields = cd.implFields))
            if cd.dtor.length > 0 {
              ctx.moduleFns.add(synthClosureDtor(ctx, cd.dtor, cd.implName, cd.implFields, cd.capTys))
            }
          }
          census.lowered.add(fn.name)
          Some(
            value = NFunc(
              name = irName,
              params = l.fn.params,
              retTy = l.fn.retTy,
              isPublic = isPublicFn(ctx, u.pkgName, fn),
              isExtern = false,
              body = l.fn.body,
              attributes = fnAttrs(ctx, fn)
            )
          )
        }
      }
    }
  }
}

/// `tirTry` with a hard refusal (a panic) recorded in the census like any other.
func tirTryTolerant(
  ctx: in Ctx, u: in CodegenUnit, maps: in TirUnitMaps, fn: in FunctionDecl, irName: in String
): Option[NFunc] {
  var lowered: Option[NFunc] = None
  try {
    lowered = tirTry(ctx, u, maps, fn, irName)
  } catch Bug as b {
    u.tir[0].census.fallbacks.add(fn.name + ": " + b.message)
  }
  lowered
}

/// Lower each wire of `u` (D1469): the zero-initialised global slot behind each member, `bootstrap` and the accessor of each exposed member.
/// Every wire is lowered, called or not; one the lowering refuses fails the build with the wire's name.  The synthetic symbols of the
/// functions are numbered above every real symbol and are never reused.
func lowerUnitWires(ctx: in Ctx, maps: in TirUnitMaps, u: in CodegenUnit, fns: in List[NFunc]): Unit {
  for w in u.tir[0].pkg.wires {
    val key = u.pkgName + "::" + w.name
    val label = u.pkgName + "." + w.name
    val symBase = 1900000000 + maps.fnNames.count
    val built = match LlvmTir.tirWireFns(w, symBase) {
      case Ok(x) -> x
      case Err(why) -> panic(
        "Lyric.LlvmCodegen: the wire " + label + " cannot be built for --target native: " +
          why
      )
    }
    var ai = 0
    for m in w.members {
      val accessor = built.accessors[ai]
      val name = LlvmTir.wireFnIrName(key, m.name)
      maps.fnNames.add(accessor.sym.id, name)
      val l = lowerWireFn(ctx, maps, label, accessor)
      match l.fn.retTy {
        case NVoid -> panic(
          "Lyric.LlvmCodegen: the wire " + label + " member " + m.name + " has type Unit, which has no slot"
        )
        case slotTy -> ctx.globals.add(
          NGlobalDef(
            name = LlvmTir.wireSlotIrName(key, m.name),
            linkage = "internal global",
            tyStr = nTypeToIrString(slotTy),
            initStr = "zeroinitializer",
            align = 8
          )
        )
      }
      var isOut = false
      for x in w.exposes {
        if x == m.name {
          isOut = true
        }
      }
      if isOut {
        fns.add(
          NFunc(
            name = name,
            params = l.fn.params,
            retTy = l.fn.retTy,
            isPublic = false,
            isExtern = false,
            body = l.fn.body,
            attributes = l.fn.attributes
          )
        )
      }
      ai = ai + 1
    }
    val bootName = LlvmTir.wireFnIrName(key, "bootstrap")
    maps.fnNames.add(built.bootstrap.sym.id, bootName)
    val b = lowerWireFn(ctx, maps, label, built.bootstrap)
    fns.add(
      NFunc(
        name = bootName,
        params = b.fn.params,
        retTy = b.fn.retTy,
        isPublic = false,
        isExtern = false,
        body = b.fn.body,
        attributes = b.fn.attributes
      )
    )
  }
}

/// One function of a wire lowered from its synthesised declaration, its globals and closures added to the module.
func lowerWireFn(ctx: in Ctx, maps: in TirUnitMaps, label: in String, d: in Tir.TFnDecl): LlvmTir.TirLowered {
  match lowerWithTuples(ctx, maps, d) {
    case Err(f) -> panic("Lyric.LlvmCodegen: the wire " + label + " cannot be built for --target native: " + f.reason)
    case Ok(l) -> {
      for g in l.globals {
        ctx.globals.add(g)
      }
      for xf in l.extraFns {
        ctx.moduleFns.add(xf)
      }
      for cd in l.closures {
        ctx.moduleTypeDefs.add(NTypeDefn(name = cd.implName, fields = cd.implFields))
        if cd.dtor.length > 0 {
          ctx.moduleFns.add(synthClosureDtor(ctx, cd.dtor, cd.implName, cd.implFields, cd.capTys))
        }
      }
      l
    }
  }
}

/// Lower a bundle of packages into one native module.  `units[0]` must
/// be the user's main package (its functions are all lowered and its
/// `func main` becomes the process entry point); the remaining units
/// carry the reachable slices of bundled stdlib packages.
pub func codegenNativeBundle(
  units: in List[CodegenUnit], triple: in String, separate: in Option[NativeSeparate] = None
): NPackage {
  if units.count == 0 {
    panic("Lyric.LlvmCodegen: empty compilation bundle")
  }
  val mainPkg = units[0].pkgName
  val sigs = buildSigs(units, isSome(separate))
  // Module-level `val`/`const` bindings across the whole bundle (#5977 part 2),
  // keyed BOTH by qualified name (`Pkg.name`) and bare name (`name`) — the same
  // two-part scheme `buildSigs` uses for functions (and `loadLocal` looks up
  // self-package-qualified FIRST, so a package's own binding always wins over a
  // same-named one in another bundled package — #6225). Bare keys are a
  // first-wins fallback for an imported/cross-package bare reference; `units[0]`
  // (the user package) registers first so its bare names shadow bundled ones.
  // The `containsKey` guard is required, not just policy: `Map.add` throws on a
  // duplicate key rather than overwriting (see `addSig`, and
  // `Std.Collections.mapPutAll`'s remove-then-add workaround), so an unguarded
  // `.add` would crash native compilation on any bare-name collision (#6224).
  val moduleVals: Map[String, ModuleValDef] = newMap()
  var mvUi = 0
  while mvUi < units.count {
    val upkg = units[mvUi].pkgName
    val mvs = units[mvUi].moduleVals
    var mvI = 0
    while mvI < mvs.count {
      val qkey = upkg + "." + mvs[mvI].name
      if not moduleVals.containsKey(qkey) {
        moduleVals.add(qkey, mvs[mvI])
      }
      if not moduleVals.containsKey(mvs[mvI].name) {
        moduleVals.add(mvs[mvI].name, mvs[mvI])
      }
      mvI = mvI + 1
    }
    mvUi = mvUi + 1
  }
  // Per-package `import Std.String` gate (#6588 review follow-up, #6752) —
  // see `Ctx.pkgImportsStdString`.
  val pkgImportsStdString: Map[String, Bool] = newMap()
  var impUi = 0
  while impUi < units.count {
    if not pkgImportsStdString.containsKey(units[impUi].pkgName) {
      pkgImportsStdString.add(units[impUi].pkgName, units[impUi].importsStdString)
    }
    impUi = impUi + 1
  }
  val emptySlots: Map[String, String] = newMap()
  val emptyTypes: Map[String, NType] = newMap()
  val emptyEnumTypes: Map[String, String] = newMap()
  val emptyIsChar: Map[String, Bool] = newMap()
  val emptyRecChars: Map[String, Bool] = newMap()
  val emptyRecs: Map[String, NRecInfo] = newMap()
  val emptyUnions: Map[String, NUnionInfo] = newMap()
  val emptyCases: Map[String, NCaseRef] = newMap()
  val emptyEnums: Map[String, Int] = newMap()
  val emptyDistincts: Map[String, NDistinctInfo] = newMap()
  val emptyGenRecs: Map[String, RecordDecl] = newMap()
  val emptyGenUnions: Map[String, UnionDecl] = newMap()
  val emptyGenPkg: Map[String, String] = newMap()
  val emptyCaseGen: Map[String, String] = newMap()
  val emptyGenFns: Map[String, FunctionDecl] = newMap()
  val emptyGenFnPkg: Map[String, String] = newMap()
  val emptyFnInsts: Map[String, NFnInst] = newMap()
  val emptyInstMeta: Map[String, NInstInfo] = newMap()
  val emptyClosureSigs: Map[String, NClosureSig] = newMap()
  val emptyWeakTargets: Map[String, NType] = newMap()
  val ctx = Ctx(
    mainPkg = mainPkg,
    tmpTicker = newList(),
    labelTicker = newList(),
    ptrBytes = ptrBytesForTriple(triple),
    abiTriple = triple,
    strTicker = newList(),
    varSlots = emptySlots,
    varTypes = emptyTypes,
    varEnumTypes = emptyEnumTypes,
    varIsChar = emptyIsChar,
    recFieldChars = emptyRecChars,
    allocas = newList(),
    loopBreak = newList(),
    loopCont = newList(),
    globals = newList(),
    sigs = sigs,
    pkgImportsStdString = pkgImportsStdString,
    pkgImports = buildPkgImports(units),
    reexportAlias = buildReexportAlias(units),
    curPkg = newList(),
    curFn = newList(),
    curRet = newList(),
    moduleVals = moduleVals,
    stableNames = isSome(separate),
    mvInits = newList(),
    mvInitTys = newList(),
    recordDefs = emptyRecs,
    unionDefs = emptyUnions,
    caseRefs = emptyCases,
    enumDefs = emptyEnums,
    distinctDefs = emptyDistincts,
    genericRecordDefs = emptyGenRecs,
    genericUnionDefs = emptyGenUnions,
    genericDeclPkg = emptyGenPkg,
    caseToGenericUnion = emptyCaseGen,
    moduleTypeDefs = newList(),
    moduleFns = newList(),
    unionEqFns = newMap(),
    heapValueRecords = newMap(),
    recordEqFns = newMap(),
    genericFnDefs = emptyGenFns,
    genericFnPkg = emptyGenFnPkg,
    fnInstCache = emptyFnInsts,
    instMeta = emptyInstMeta,
    fnTyEnvNames = newList(),
    fnTyEnvTys = newList(),
    pendingCallRetWant = newList(),
    closureSigs = emptyClosureSigs,
    trampolines = newMap(),
    weakTargets = emptyWeakTargets,
    listElems = newMap(),
    bufferElems = newMap(),
    mapKeyTys = newMap(),
    mapValTys = newMap(),
    ifaceInfos = newMap(),
    ifaceBareNameOwners = newMap(),
    ifaceVtables = newMap(),
    implDirectMethods = newMap(),
    implDirectMembers = newMap(),
    protectedRecNames = newMap(),
    heapOnlyRecs = newMap(),
    nativeDtors = newMap(),
    byValueBoxes = newMap(),
    inlineAddrs = newMap(),
    scopeRefs = newList(),
    tempScopes = newList(),
    loopVarDepth = newList(),
    loopTempDepth = newList(),
    loopLabelIndex = newMap(),
    deferStack = newList(),
    enumTypeUndo = newList(),
    bindingUndo = newList(),
    taskElems = newMap(),
    curAsyncTask = newList(),
    usesAsync = newList()
  )
  // Type definitions and synthesised functions accumulate on the ctx so
  // lazy generic instantiation (typeToN during lowering) can append.
  val fns = ctx.moduleFns
  val types = ctx.moduleTypeDefs
  val sFields: List[NType] = newList()
  addArcHeader(sFields)
  sFields.add(NI64)
  sFields.add(NI64)
  types.add(NTypeDefn(name = "LyricString", fields = sFields))
  // Interface box-type names first, so a record with an interface-typed
  // field resolves the interface during layout (#4917); then records; then
  // interface method sigs + type defs (may reference records); then impl
  // vtables (reference registered records).
  for u in units {
    for d in u.typeDecls {
      if not ctx.typeKeys.containsKey(d.sym.id) {
        ctx.typeKeys.add(d.sym.id, u.pkgName + "." + d.name)
      }
    }
    for v in u.ifaceValues {
      ctx.moduleValueTys[u.pkgName + "." + mvInitFnName(v.name)] = v.ty
    }
    if u.tir.count > 0 {
      for f in u.typedFuncs {
        match mapGet(u.tir[0].names, f.sym.id) {
          case Some(key) -> match LlvmTir.tirTopLevelFn(key) {
            case Some(n) -> if Str.startsWith(n.name, mvInitFnName("")) {
              ctx.moduleValueTys[u.pkgName + "." + n.name] = f.ret
            }
            case None -> ()
          }
          case None -> ()
        }
      }
    }
    for idecl in u.interfaces {
      for d in u.typeDecls {
        if d.name == idecl.name and not ctx.ifaceDecls.containsKey(d.sym.id) {
          ctx.ifaceDecls.add(d.sym.id, NIfaceDecls(typed = d, written = idecl))
        }
      }
    }
  }
  registerInterfaceNames(ctx, units)
  registerHeapTypes(ctx, units, types, fns)
  registerInterfaceTypes(ctx, units, types, fns)
  registerImplVtables(ctx, units, fns)
  registerImplDirectMethods(ctx, units)
  registerGenericImplMethods(ctx, units)
  registerProtectedMethods(ctx, units, fns)
  val externDecls: List[NFunc] = newList()
  val declaredExterns: Map[String, Bool] = newMap()
  // A `@nativeDtor` symbol is declared when its destructor is synthesised; an
  // `extern func` naming the same symbol must not declare it a second time.
  var dti = fns.count - 1
  while dti >= 0 {
    if fns[dti].isExtern {
      externDecls.add(fns[dti])
      declaredExterns.add(fns[dti].name, true)
      fns.removeAt(dti)
    }
    dti = dti - 1
  }
  var di = 0
  val rtDecls = runtimeDecls()
  while di < rtDecls.count {
    if not declaredExterns.containsKey(rtDecls[di].name) {
      externDecls.add(rtDecls[di])
      declaredExterns.add(rtDecls[di].name, true)
    }
    di = di + 1
  }
  for tu in units {
    // The unit's own TIR holds the construction checkers; the instances unit after it holds the record equality
    // functions the monomorphiser added (D888).
    var tix = 0
    while tix < tu.tir.count and tix < 2 {
      val tin = tu.tir[tix]
      tix = tix + 1
      for tf in tin.pkg.funcs {
        match mapGet(tin.names, tf.sym.id) {
          case Some(tk) -> if (Str.contains(tk, "::__lyric_checked_") or Str.contains(tk, "::__lyric_eq_") or Str.contains(tk, "::__lyric_str_")) and not ctx.tirOnlyDecls.containsKey(tf.sym.id) {
            ctx.tirOnlyDecls.add(tf.sym.id, tf)
            ctx.tirOnlyKeys.add(tf.sym.id, tk)
          }
          case None -> ()
        }
      }
    }
  }
  var mainRet = NVoid
  var mainIr = ""
  val owners: Map[String, String] = newMap()
  val exported: Map[String, Bool] = newMap()
  var mainIsAsync = false
  val mapsByPkg: Map[String, TirUnitMaps] = newMap()
  for pu in units {
    if pu.tir.count > 0 {
      for d in pu.tir[0].pkg.impls {
        match d.target {
          case Tir.TNamed(tsym, targs) -> if targs.count == 0 and d.typeParams.count == 0 {
            for m in d.members {
              match mapGet(pu.tir[0].names, m.id) {
                case Some(mk) -> match tirImplMemberName(mk) {
                  case Some(n) -> ctx.implDirectMembers.add(
                    tsym.id.toString() + "|" + d.iface.id.toString() + "|" + n,
                    m.id
                  )
                  case None -> ()
                }
                case None -> ()
              }
            }
          }
          case _ -> ()
        }
      }
    }
  }
  var ui = 0
  while ui < units.count {
    val u = units[ui]
    val externDeclsByName: Map[String, Tir.TExternFuncDecl] = newMap()
    for d in u.externFuncDecls {
      externDeclsByName[d.name + "/" + d.params.count.toString()] = d
    }
    var ei = 0
    while ei < u.externs.count {
      val ef = u.externs[ei]
      val llName = externLlName(u.wasmImports, ef.symbol)
      if not declaredExterns.containsKey(llName) {
        declaredExterns.add(llName, true)
        val typedExtern = match mapGet(externDeclsByName, ef.name + "/" + ef.params.count.toString()) {
          case Some(d) -> d
          case None -> panic(
            "error[N0034]: internal: no typed declaration of extern func '" + ef.name + "'"
          )
        }
        val plain = externDeclOf(ctx, ef, typedExtern)
        val importModule = wasmImportModule(u.wasmImports, ef.symbol)
        if importModule.length > 0 {
          val attrs: List[String] = newList()
          attrs.add("\"wasm-import-module\"=\"" + importModule + "\"")
          attrs.add("\"wasm-import-name\"=\"" + ef.symbol + "\"")
          // A promise import hands back the pending task, awaited like an async call.
          val declRet = if wasmImportIsPromise(u.wasmImports, ef.symbol) { NPtr(pointee = NI8) } else { plain.retTy }
          externDecls.add(
            NFunc(
              name = llName,
              params = plain.params,
              retTy = declRet,
              isPublic = plain.isPublic,
              isExtern = plain.isExtern,
              body = plain.body,
              attributes = attrs
            )
          )
        } else if wasmImportIsPromise(u.wasmImports, ef.symbol) {
          // A module-less promise import is a C function returning the pending
          // host task (the component shape's async-lowered host imports).
          externDecls.add(
            NFunc(
              name = llName,
              params = plain.params,
              retTy = NPtr(pointee = NI8),
              isPublic = plain.isPublic,
              isExtern = plain.isExtern,
              body = plain.body,
              attributes = plain.attributes
            )
          )
        } else {
          externDecls.add(plain)
        }
      }
      ei = ei + 1
    }
    val tirMaps = if u.tir.count > 0 {
      tirUnitMaps(ctx, sigs, u.tir, u.pkgName)
    } else {
      TirUnitMaps(
        fnNames = newMap(),
        recs = newMap(),
        unions = newMap(),
        cases = newMap(),
        enums = newMap(),
        enumCases = newMap()
      )
    }
    var fi = 0
    while fi < u.fns.count {
      val fn = u.fns[fi]
      // Generic functions lower on demand, per call-site instantiation
      // (N3.1).
      if isGenericFn(fn) {
        fi = fi + 1
        continue
      }
      // The helpers the checker (`__lyric_str_N`, structural `toString`, D282) and the contract elaborator
      // (`__lyric_range_N`, #8031) append to the AST after the TIR is built have no TIR body and no caller: the TIR
      // carries the rendering and the range check as nodes at the use (D1093, `CvRangeCheck`).  They are not emitted,
      // so a stray reference to one is a link error, never a silent success.
      if isAstOnlyHelperName(fn.name) {
        fi = fi + 1
        continue
      }
      var key = u.pkgName + "." + fn.name + "/" + fn.params.count.toString()
      if isBodyMethodFn(fn) {
        // A body method whose name a dot-named function of the package shares
        // owns the `@m` symbol (#8360).
        val twinKey = u.pkgName + "." + fn.name + "@m/" + fn.params.count.toString()
        if sigs.containsKey(twinKey) {
          key = twinKey
        }
      }
      val irName = match mapGet(sigs, key) { case Some(s) -> s.irName; case None -> u.pkgName + "." + fn.name }
      if u.prebuilt {
        // The archive holds the body; the partition keeps only the declaration (docs/76 N-P1).
        fns.add(declaredSignature(ctx, u, tirMaps, fn, irName))
        owners[irName] = u.pkgName
        if not mapsByPkg.containsKey(u.pkgName) {
          mapsByPkg.add(u.pkgName, tirMaps)
        }
        fi = fi + 1
        continue
      }
      // Every function is lowered from its TIR; one the lowering refuses fails the build with the reason.
      val censusBefore = if u.tir.count > 0 { u.tir[0].census.fallbacks.count } else { 0 }
      // A hard refusal panics; the standard-library build records it as a stub instead.
      val tolerate = match separate { case Some(sep) -> sep.tolerateUnlowerable; case None -> false }
      val viaTir = if u.tir.count == 0 {
        None
      } else if tolerate {
        tirTryTolerant(ctx, u, tirMaps, fn, irName)
      } else {
        tirTry(ctx, u, tirMaps, fn, irName)
      }
      fns.add(
        match viaTir {
          case Some(f) -> f
          case None -> match separate {
            case Some(sep) -> if sep.tolerateUnlowerable {
              val why = nativeLoweringReason(u, censusBefore)
              sep.unlowerable[irName] = why
              unavailableStub(ctx, declaredSignature(ctx, u, tirMaps, fn, irName), why)
            } else {
              nativeLoweringFailure(u, fn, censusBefore)
            }
            case None -> nativeLoweringFailure(u, fn, censusBefore)
          }
        }
      )
      owners[irName] = u.pkgName
      // Every member (a dot-named function, a record, impl or protected method) and every declaration with a
      // visibility is exported; a private top-level function only when the interface names it (the bridge adds those).
      // The caller-side entry points of a `pub` function (docs/70 §10.2) are called from other packages.
      if isSome(fn.visibility) or isBodyMethodFn(fn) or Str.contains(fn.name, ".") or (ui == 0 and fn.name == "main") or Str.startsWith(fn.name, "__lyric_pre_") or Str.startsWith(fn.name, "__lyric_body_") {
        exported[irName] = true
      }
      if not mapsByPkg.containsKey(u.pkgName) {
        mapsByPkg.add(u.pkgName, tirMaps)
      }
      if ui == 0 and fn.name == "main" and fn.params.count == 0 {
        mainRet = match findTirDecl(ctx, u, tirMaps, fn) {
          case Some(d) -> tyToN(ctx, d.ret, "the result of 'main'")
          case None -> panic("error[N0036]: internal: 'main' has no typed declaration")
        }
        mainIr = irName
        mainIsAsync = fn.isAsync
      }
      fi = fi + 1
    }
    if u.tir.count > 0 {
      val fnsBefore = fns.count
      val globalsBefore = ctx.globals.count
      lowerUnitWires(ctx, tirMaps, u, fns)
      var wf = fnsBefore
      while wf < fns.count {
        if fns[wf].isPublic {
          owners[fns[wf].name] = u.pkgName
          exported[fns[wf].name] = true
        }
        wf = wf + 1
      }
      var wg = globalsBefore
      while wg < ctx.globals.count {
        if ctx.globals[wg].linkage == "internal global" and Str.startsWith(ctx.globals[wg].name, "wireslot.") {
          owners[ctx.globals[wg].name] = u.pkgName
          exported[ctx.globals[wg].name] = true
        }
        wg = wg + 1
      }
    }
    ui = ui + 1
  }
  finishGenericVtables(ctx, units, mapsByPkg)
  // The globals' ensure functions are referenced by every read, so they are
  // emitted for a library (no `main`) too.
  var initGlobalsIr = ""
  match separate {
    case None -> if ctx.mvInits.count > 0 {
      initGlobalsIr = "lyric_init_module_globals"
      for gf in synthModuleGlobalFns(initGlobalsIr, ctx.mvInits, ctx.mvInitTys) {
        fns.add(gf)
      }
    }
    case Some(sep) -> {
      // A consumer may read a `val` the library itself never does, so every one is registered, and each package
      // gets its own initialiser that `main` calls in dependency order.
      for u in units {
        for fn in u.fns {
          if Str.startsWith(fn.name, mvInitFnName("")) {
            match mapGet(sigs, u.pkgName + "." + fn.name + "/0") {
              case Some(sig) -> {
                val maps = match mapGet(mapsByPkg, u.pkgName) {
                  case Some(m) -> m
                  case None -> panic("error[N0036]: internal: no unit maps for package '" + u.pkgName + "'")
                }
                val header = declaredSignature(ctx, u, maps, fn, sig.irName)
                val _ = registerModuleGlobal(ctx, sig, header.retTy)
              }
              case None -> ()
            }
          }
        }
      }
      val perPkg = synthPackageInits(
        sep.initOrder,
        sigs,
        ctx.mvInits,
        ctx.mvInitTys,
        sep.prebuiltInits,
        fns,
        externDecls,
        owners,
        exported
      )
      if perPkg.length > 0 {
        initGlobalsIr = perPkg
      }
    }
  }
  if mainIr.length > 0 {
    fns.add(synthCMain(mainPkg, mainRet, mainIr, mainIsAsync, entryNameForTriple(triple), initGlobalsIr))
  }
  // Coroutine plumbing lands only in async-using modules: the coro
  // intrinsics + scheduler declares, and the resume/destroy wrapper
  // defines the C scheduler calls back through (see coroWrapperDefine).
  if ctx.usesAsync.count > 0 {
    val aDecls = asyncRuntimeDecls()
    var adi = 0
    while adi < aDecls.count {
      if not declaredExterns.containsKey(aDecls[adi].name) {
        declaredExterns.add(aDecls[adi].name, true)
        externDecls.add(aDecls[adi])
      }
      adi = adi + 1
    }
    // Every separately compiled object that uses async defines these, so they are `weak_odr`.
    // COFF merges the copies only when each is in a COMDAT; Mach-O has none and needs none.
    val coroLinkage = if isSome(separate) { "weak_odr" } else { "" }
    val comdat = isSome(separate) and Str.contains(triple, "windows")
    for wrapper in [coroWrapperDefine("lyric_coro_resume", "llvm.coro.resume"), coroWrapperDefine("lyric_coro_destroy", "llvm.coro.destroy")] {
      val attributes: List[String] = newList()
      for a in wrapper.attributes {
        attributes.add(a)
      }
      if comdat {
        attributes.add("comdat")
      }
      fns.add(wrapper.copy(linkage = coroLinkage, attributes = attributes))
    }
  }
  val libs: List[String] = newList()
  for u in units {
    for lib in u.nativeLibs {
      if not listContains(libs, lib) {
        libs.add(lib)
      }
    }
  }
  NPackage(
    name = mainPkg,
    triple = triple,
    types = types,
    globals = ctx.globals,
    functions = fns,
    externDecls = externDecls,
    nativeLibs = libs,
    owners = owners,
    exported = exported
  )
}

/// The settings of a separately compiled build (docs/76 N-P0): stable symbol names and one initialiser per
/// package, called in `initOrder` (dependencies first).
pub record NativeSeparate {
  initOrder: List[String]
  /// The prebuilt packages of the build, each mapped to whether its archive has a `<Pkg>.__lyric_init` of its own.
  prebuiltInits: Map[String, Bool] = newMap()
  /// A function TIR lowering refuses becomes a panicking stub recorded in `unlowerable` (symbol to reason) instead
  /// of failing the build: the standard library built to archives, where a program only needs what it calls.
  tolerateUnlowerable: Bool = false
  unlowerable: Map[String, String] = newMap()
}

/// `<Pkg>.__lyric_init` for each package that has module globals, and the start-up function that calls them in
/// `order`; returns that function's name, or "" when there are no globals.
func synthPackageInits(
  order: in List[String],
  sigs: in Map[String, NFuncSig],
  inits: in List[String],
  tys: in List[NType],
  prebuilt: in Map[String, Bool],
  fns: in List[NFunc],
  externDecls: in List[NFunc],
  owners: in Map[String, String],
  exported: in Map[String, Bool],
): String {
  val pkgOf: Map[String, String] = newMap()
  for key in mapKeys(sigs) {
    match mapGet(sigs, key) {
      case Some(s) -> {
        pkgOf[s.irName] = s.pkg
      }
      case None -> ()
    }
  }
  val calls: List[NInsn] = newList()
  calls.add(NLabel(name = "entry"))
  val noArgs: List[NArg] = newList()
  for pkg in order {
    val mine: List[String] = newList()
    val mineTys: List[NType] = newList()
    var i = 0
    while i < inits.count {
      if mapGet(pkgOf, inits[i]) == Some(value = pkg) {
        mine.add(inits[i])
        mineTys.add(tys[i])
      }
      i = i + 1
    }
    val initName = pkg + ".__lyric_init"
    val archived = prebuilt.containsKey(pkg)
    if mine.count > 0 {
      // A prebuilt package's archive holds its own initialiser (below); the accessors synthesised here only
      // name the ones it defines, and the partition turns them into declarations.
      for gf in synthModuleGlobalFns(if archived { initName + ".local" } else { initName }, mine, mineTys) {
        fns.add(gf)
        owners[gf.name] = pkg
        exported[gf.name] = true
      }
      for init in mine {
        for g in ["mv." + init, "mvf." + init] {
          owners[g] = pkg
          exported[g] = true
        }
      }
      if not archived {
        calls.add(NCallVoid(fn = NGlobal(name = initName), args = noArgs))
      }
    }
    if mapGet(prebuilt, pkg) == Some(value = true) {
      val noParams: List[NParam] = newList()
      val noAttrs: List[String] = newList()
      val noBody: List[NInsn] = newList()
      externDecls.add(
        NFunc(
          name = initName,
          params = noParams,
          retTy = NVoid,
          isPublic = false,
          isExtern = true,
          body = noBody,
          attributes = noAttrs,
          linkage = "hidden"
        )
      )
      calls.add(NCallVoid(fn = NGlobal(name = initName), args = noArgs))
    }
  }
  if calls.count == 1 {
    return ""
  }
  calls.add(NRetVoid)
  val name = "lyric_init_module_globals"
  val noParams: List[NParam] = newList()
  val noAttrs: List[String] = newList()
  fns.add(
    NFunc(
      name = name,
      params = noParams,
      retTy = NVoid,
      isPublic = false,
      isExtern = false,
      body = calls,
      attributes = noAttrs
    )
  )
  name
}

/// Single-file convenience entry (self-tests, ad-hoc compiles): every
/// function in `file` is lowered; there are no bundled dependencies.
pub func codegenNativePackage(file: in SourceFile, triple: in String): NPackage {
  val units: List[CodegenUnit] = newList()
  units.add(unitOfFile(dottedPkgName(file), file))
  codegenNativeBundle(units, triple)
}

/// Mirrors `Msil.Codegen.hasAnnotationMsil` / `Jvm.Codegen.hasAnnotationJvm`
/// (each backend keeps its own private copy; there is no shared
/// AST-utility package for this today). Checks the annotation's leading
/// path segment, e.g. `@projectable` or `@projectable(json, sql)`.
func hasAnnotationNative(anns: in List[Annotation], headName: in String): Bool {
  var i = 0
  while i < anns.count {
    val segs = anns[i].name.segments
    if segs.count > 0 and segs[0] == headName {
      return true
    }
    i = i + 1
  }
  false
}

/// The C symbol an `opaque type`'s `@nativeDtor("symbol")` names, or "" when
/// it has none (#6234 part 2).  The destructor calls `void symbol(<field 0>)`
/// when the last reference drops, before releasing the ref-typed fields, so a
/// type wrapping a raw OS handle gets ARC-driven cleanup.  The symbol must be
/// a C identifier (it lands in the emitted IR) and the type must be
/// non-generic; anything else is `N0104`, a panic led by the code like
/// `N0101` above.
pub func nativeDtorOf(od: in OpaqueTypeDecl): String {
  for a in od.annotations {
    if a.name.segments.count == 1 and a.name.segments[0] == "nativeDtor" {
      var sym = ""
      if a.args.count == 1 {
        match a.args[0] {
          case ALiteral(value, _) -> match value { case AVString(v, _) -> { sym = v }; case _ -> () }
          case _ -> ()
        }
      }
      if not isCIdentifier(sym) {
        panic(
          "N0104: @nativeDtor on opaque type '" + od.name + "' needs exactly one string argument naming a C function, " +
            "for example @nativeDtor(\"lyric_cstring_free\")"
        )
      }
      match od.generics {
        case Some(_) -> panic(
          "N0104: @nativeDtor is not supported on the generic opaque type '" + od.name +
            "' (the destructor symbol " +
            "takes one concrete field type)"
        )
        case None -> ()
      }
      return sym
    }
  }
  ""
}

func isCIdentifier(s: in String): Bool {
  if s.length == 0 {
    return false
  }
  var i = 0
  while i < s.length {
    val c = s[i]
    val letter = (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or c == '_'
    val digit = c >= '0' and c <= '9'
    if not letter and not (digit and i > 0) {
      return false
    }
    i = i + 1
  }
  true
}

/// `N0104` when a `@nativeDtor` type cannot hand its first field to the C
/// symbol: it needs one, and it must be a scalar or a raw pointer, not an
/// ARC-managed value.
func checkNativeDtorField(typeName: in String, sym: in String, tys: in List[NType]): Unit {
  if sym.length == 0 {
    return
  }
  if tys.count == 0 or isRefNType(tys[0]) or isVoidNType(tys[0]) {
    panic(
      "N0104: @nativeDtor(\"" + sym + "\") on opaque type '" + typeName +
        "' needs a first field holding the raw handle (an Int/Long or NativePtr value) to pass to the C function"
    )
  }
}

/// #6239 (review follow-up to #6234 part 1): `opaqueToRecordDecl` only
/// carries over an opaque type's fields — `RecordDecl` has no
/// `annotations` field, so EVERY annotation on the source
/// `OpaqueTypeDecl` (`decl.annotations`, the trailing-position list
/// `parseOpaqueTypeBody` populates) is dropped. Most annotations are
/// harmless to drop at the codegen layer (e.g. `@stable(since = ...)`
/// is front-end/doc/contract-meta-only on every target — it carries no
/// codegen semantics on `Msil.Codegen`/`Jvm.Codegen` either). But
/// `@projectable` is a real, both-targets-shipped feature (D015):
/// `Msil.Codegen`/`Jvm.Codegen` synthesise a `<Name>View` exposed-record
/// twin plus `toView()`/`tryInto()` conversion functions whenever
/// `hasAnnotationMsil`/`hasAnnotationJvm(decl.annotations,
/// "projectable")` is true. Silently dropping `@projectable` here would
/// let a `@projectable opaque type` compile "successfully" for
/// `--target native` with zero diagnostic while quietly losing that
/// projection surface — an undocumented cross-target parity gap, which
/// CLAUDE.md's production-readiness standard rules out. `@projectable`
/// native codegen is real, separate feature work (a `<Name>View` twin
/// has no native-IR analog yet); until that lands, fail loud rather
/// than silently: `N0101`, mirroring the existing `N0099` "construct
/// not yet lowered on this target" convention used elsewhere in this
/// file (native codegen has no diagnostics-collection mechanism, so
/// house style for a target-unsupported construct is a `panic` whose
/// message leads with the code, not a collected `Diagnostic` — that's
/// the mode checker's own mechanism, e.g. `N0100`).
func checkOpaqueNativeSupported(od: in OpaqueTypeDecl): Unit {
  if hasAnnotationNative(od.annotations, "projectable") {
    panic(
      "N0101: @projectable opaque type '" + od.name + "' is not supported for --target native (the <Name>View projection " +
        "type plus toView()/tryInto() codegen exists on --target dotnet and " +
        "--target jvm only; native has no synthesized-view codegen yet, " +
        "tracked in #6234). Drop @projectable, or use --target dotnet / " +
        "--target jvm for this type."
    )
  }
}

/// `opaque type` has no native codegen of its own (#6234 part 1):
/// opacity is a front-end visibility concern enforced by the type
/// checker's cross-package field-read restriction
/// (`Lyric.TypeChecker.checkOpaqueDeclTypes`), not a codegen concern —
/// the underlying heap layout, construction, field access, and ARC
/// destructor synthesis are structurally identical to a record's, the
/// same premise `Msil.Codegen`/`Jvm.Codegen` already act on (an opaque
/// type lowers to an ordinary class with private fields there). This
/// reshapes an `OpaqueTypeDecl` into the equivalent `RecordDecl` so
/// every existing record code path — `registerRecordLayout`,
/// `lowerRecordConstructArgs`, `lowerRecordFieldLoad`,
/// `recHasRefFields`/`synthRecordDtor`, generic record instantiation —
/// handles opaque types for free, with zero duplicated logic. A
/// custom-destructor hook for opaque types wrapping a raw resource
/// (e.g. a `NativePtr` OS handle) is a separate, unimplemented gap
/// (#6234 part 2, deliberately out of scope here): this conversion only
/// makes an opaque type's ARC-managed fields (Strings, other heap
/// objects) release correctly, exactly like a record's — a future
/// opaque type wrapping an inert resource still leaks it, same as a
/// record would today. Calls `checkOpaqueNativeSupported` first (#6239):
/// a `RecordDecl` has no `annotations` field, so this reshape would
/// otherwise silently drop `@projectable` along with every other
/// annotation — see that function's comment for why `@projectable`
/// specifically must fail loud instead.
pub func opaqueToRecordDecl(od: in OpaqueTypeDecl): RecordDecl {
  checkOpaqueNativeSupported(od)
  val members: List[RecordMember] = newList()
  var i = 0
  while i < od.members.count {
    match od.members[i] {
      case OMField(f) -> members.add(RMField(field = f))
      case OMInvariant(inv) -> members.add(RMInvariant(inv = inv))
    }
    i = i + 1
  }
  RecordDecl(name = od.name, generics = od.generics, whereClause = od.whereClause, members = members, span = od.span)
}

/// True when `file` has `import Std.String` (or `import Std.String as X`)
/// in scope — the per-package gate `.indexOf`'s and `.lastIndexOf`'s
/// shared scalar-method arm consults (#6588 review follow-up, #6752;
/// `.lastIndexOf` joined the same gate in #6755), mirroring
/// `Jvm.Codegen.fileImportsStdString` / `Msil.Codegen`'s `pkgImports`
/// check (both exist for the identical reason: routing `.indexOf`/
/// `.lastIndexOf` unconditionally through the raw host/runtime intrinsic
/// when the caller's file imports `Std.String` — and therefore expects
/// the real `Option[Int]`-returning `Std.String.indexOf`/`.lastIndexOf`
/// per `Lyric.TypeChecker.stringIndexOfMember` — reintroduces the #6348
/// class of memory corruption).
pub func fileImportsStdString(file: in SourceFile): Bool {
  var i = 0
  while i < file.imports.count {
    if modulePathJoin(file.imports[i].path.segments) == "Std.String" {
      return true
    }
    i = i + 1
  }
  false
}

/// The dotted package paths `file` imports, except those imported only under an
/// alias (their names are not in scope bare).
pub func fileImportPackages(file: in SourceFile): List[String] {
  val pkgs: List[String] = newList()
  for imp in file.imports {
    // `import X as Alias` with no selector brings in the package under its
    // alias only: its names are not in scope bare.
    val aliasOnly = match imp.asAlias {
      case Some(_) -> match imp.selector { case Some(_) -> false; case None -> true }
      case None -> false
    }
    if not aliasOnly {
      pkgs.add(modulePathJoin(imp.path.segments))
    }
  }
  pkgs
}

/// Collect one source file's lowerable items into a CodegenUnit.  A member
/// body's bare field references are written `self.<name>` first
/// (`Lyric.SelfFields`, #8264).  The middle end has already done so for a
/// file it processed; this covers a caller that lowers a file directly.
pub func unitOfFile(pkgName: in String, file0: in SourceFile): CodegenUnit {
  val noRecords: List[RecordDecl] = newList()
  val noCases: Map[String, Bool] = newMap()
  val file = SelfFields.resolveSelfFieldsInFile(file0, noRecords, noCases)
  val typed = fileDeclarations(pkgName, file)
  val fns: List[FunctionDecl] = newList()
  val externs: List[ExternFuncDecl] = newList()
  val nativeLibs: List[String] = newList()
  val wasmImports: List[WasmImportDecl] = newList()
  val records: List[RecordDecl] = newList()
  val opaqueNames: List[String] = newList()
  val nativeDtors: Map[String, String] = newMap()
  val eqByFields: List[String] = newList()
  val unions: List[UnionDecl] = newList()
  val enums: List[EnumDecl] = newList()
  val distincts: List[DistinctTypeDecl] = newList()
  val interfaces: List[InterfaceDecl] = newList()
  val impls: List[ImplDecl] = newList()
  val protecteds: List[ProtectedTypeDecl] = newList()
  val moduleVals: List[ModuleValDef] = newList()
  var i = 0
  while i < file.items.count {
    match file.items[i].kind {
      case IFunc(decl) -> fns.add(decl)
      case IExternFunc(decl) -> {
        externs.add(decl)
        addExternLibrary(nativeLibs, file.items[i].annotations)
        addWasmImport(wasmImports, decl.symbol, file.items[i].annotations)
      }
      // Module-level `val`/`const` (#5977 part 2): collect for use-site
      // inlining. A `val` with a non-binding (destructuring) pattern is not a
      // named module binding, so it is skipped here — consistent with the
      // bundle path (`unitOf` in llvm_bridge.l); a reference to it then surfaces
      // the `loadLocal` "unknown name" diagnostic at the use site rather than
      // failing an otherwise-unrelated compile at collection time.
      case IVal(decl) -> {
        match decl.pattern.kind {
          case PBinding(vn, _) -> moduleVals.add(ModuleValDef(name = vn, init = decl.init, ty = decl.ty, pkg = pkgName))
          case _ -> ()
        }
      }
      case IConst(decl) -> moduleVals.add(
        ModuleValDef(name = decl.name, init = decl.init, ty = Some(value = decl.ty), pkg = pkgName)
      )
      // An exposed record is a record whose host-visible shape matters only
      // to a host with reflection (docs/01 §2.10); natively it is a record.
      case IRecord(decl) -> {
        records.add(decl)
        if recordComparesByFieldsNative(decl, file.items[i].annotations) {
          eqByFields.add(decl.name)
        }
        collectRecordMethods(pkgName, decl, fns)
      }
      case IExposedRec(decl) -> {
        records.add(decl)
        collectRecordMethods(pkgName, decl, fns)
      }
      case IUnion(decl) -> unions.add(decl)
      case IEnum(decl) -> enums.add(decl)
      case IDistinctType(decl) -> distincts.add(decl)
      case IInterface(decl) -> interfaces.add(decl)
      case IImpl(decl) -> {
        impls.add(decl)
        collectImplMethods(pkgName, decl, fns)
      }
      case IProtected(decl) -> {
        protecteds.add(decl)
        collectProtectedMethods(pkgName, decl, fns)
      }
      // A body-less forward declaration (`opaque type Foo` with no `{ ... }`)
      // has no fields and no runtime representation on any target (matches
      // the MSIL/JVM `decl.hasBody` guard) — nothing to lower.  Opaque
      // methods are ordinary UFCS functions (D037: `self: in Foo` receiver),
      // already collected above via `IFunc` regardless of the receiver
      // type's opacity, so no method collection is needed here.
      case IOpaque(decl) -> {
        if decl.hasBody {
          records.add(opaqueToRecordDecl(decl))
          opaqueNames.add(decl.name)
          val dtorSym = nativeDtorOf(decl)
          if dtorSym.length > 0 {
            nativeDtors.add(decl.name, dtorSym)
          }
        }
      }
      case ITypeAlias(_) -> {
      }
      case IExternType(_) -> {
      }
      case _ -> panic(
        "Lyric.LlvmCodegen: this item form is not yet supported for --target native (Phase N2/N3 lowers functions, extern funcs, records, unions, enums, distinct types, interfaces, impls, and protected types)"
      )
    }
    i = i + 1
  }
  CodegenUnit(
    pkgName = pkgName,
    fns = fns,
    externs = externs,
    nativeLibs = nativeLibs,
    wasmImports = wasmImports,
    records = records,
    opaqueNames = opaqueNames,
    nativeDtors = nativeDtors,
    eqByFields = eqByFields,
    unions = unions,
    enums = enums,
    distincts = distincts,
    interfaces = interfaces,
    impls = impls,
    protecteds = protecteds,
    moduleVals = moduleVals,
    importsStdString = fileImportsStdString(file),
    imports = fileImportPackages(file),
    typeDecls = typed.types,
    externFuncDecls = typed.externFuncs,
    typedFuncs = typed.funcs,
    typedImpls = typed.impls
  )
}

/// The declarations of a file lowered directly, with no imported packages: what the pipeline's TIR build gives
/// a package of a build.
func fileDeclarations(pkgName: in String, file: in SourceFile): Tir.TPackage {
  val numbered = Resolve.renumberNodeIds(file).file
  val checked = check(numbered)
  val ctx = TirBuild.newTyConvCtxWith(checked.symbols, TirBuild.newDepDefaults())
  TirBuild.buildPackage(ctx, checked.symbols, numbered, pkgName).pkg
}

/// Record the library an extern func's `@library("name")` names (D158),
/// once, leaving out "c", which every native link already includes.
pub func addExternLibrary(libs: in List[String], anns: in List[Annotation]): Unit {
  for a in anns {
    if a.name.segments.count == 1 and a.name.segments[0] == "library" and a.args.count == 1 {
      match a.args[0] {
        case ALiteral(value, _) -> match value {
          case AVString(lib, _) -> if lib != "c" and not listContains(libs, lib) {
            libs.add(lib)
          }
          case _ -> ()
        }
        case _ -> ()
      }
    }
  }
}

/// Why a `@wasmImport` module string cannot be used, or "" when it can.  The
/// string lands inside LLVM attribute quotes, so `"` and `\\` are rejected.
func wasmImportModuleProblem(module: in String): String {
  if module.length == 0 {
    return "the module name is empty"
  }
  if Str.contains(module, "\"") or Str.contains(module, "\\") {
    return "the module name must not contain a quote or backslash"
  }
  ""
}

/// Record `symbol` as a wasm import when `anns` carry `@wasmImport("module")`.
/// A malformed annotation is recorded with its `problem` so the glue reports it
/// (`N0014`) instead of silently treating the extern as an ordinary C one.
pub func addWasmImport(imports: in List[WasmImportDecl], symbol: in String, anns: in List[Annotation]): Unit {
  match findAnnotation(anns, "wasmImport") {
    case None -> ()
    case Some(a) -> {
      var module = ""
      var problem = "it needs a string literal first argument, the module name"
      var isPromise = false
      match annotationLeadingString(a) {
        case Some(m) -> {
          module = m
          problem = wasmImportModuleProblem(m)
        }
        case None -> ()
      }
      for flag in annotationTrailingFlags(a) {
        if flag == "promise" {
          isPromise = true
        } else if problem.length == 0 {
          problem = "the only flag after the module name is `promise`, not `" + flag + "`"
        }
      }
      imports.add(
        WasmImportDecl(
          symbol = symbol,
          module = if problem.length == 0 { module } else { "" },
          problem = problem,
          isPromise = problem.length == 0 and isPromise
        )
      )
    }
  }
}

/// Whether the host function behind `symbol` may return a Promise the caller
/// waits for (`@wasmImport("module", promise)`).
pub func wasmImportIsPromise(imports: in List[WasmImportDecl], symbol: in String): Bool {
  for w in imports {
    if w.symbol == symbol {
      return w.isPromise
    }
  }
  false
}

/// The LLVM symbol an extern is declared and called under.  A wasm import keeps
/// its JS-visible name in the `wasm-import-name` attribute, so its LLVM name is
/// namespaced: a host function called `log` must not collide with libm's.
pub func externLlName(imports: in List[WasmImportDecl], symbol: in String): String {
  val module = wasmImportModule(imports, symbol)
  if module.length > 0 {
    "wasmimport." + module + "." + symbol
  } else {
    symbol
  }
}

/// Why the `@wasmImport` on `symbol` is unusable, or "" when it is absent or fine.
pub func wasmImportProblem(imports: in List[WasmImportDecl], symbol: in String): String {
  for w in imports {
    if w.symbol == symbol and w.problem.length > 0 {
      return w.problem
    }
  }
  ""
}

/// The module `symbol` is imported from, or "" when it is an ordinary extern.
pub func wasmImportModule(imports: in List[WasmImportDecl], symbol: in String): String {
  for w in imports {
    if w.symbol == symbol {
      return w.module
    }
  }
  ""
}

/// Methods declared inside a record body desugar to package functions
/// with the explicit `self` receiver already in their parameter list
/// (D037), named `<Record>.<method>` as a dot-named function is; they lower
/// like any other function, and one with its own type parameters
/// (`func echo[U]`) is specialised per call like a generic function.  The
/// parser's synthesised receiver is typed `Self` — substitute the
/// concrete record reference so the native type mapping resolves it.
pub func collectRecordMethods(pkgName: in String, decl: in RecordDecl, fns: in List[FunctionDecl]): Unit {
  var i = 0
  while i < decl.members.count {
    match decl.members[i] {
      case RMFunc(fn) -> {
        match decl.generics {
          case Some(_) -> {
          }
          case None -> {
            // Registered as `<Record>.<method>`, so a same-named method of
            // another record in the package is a different function.
            val lifted = substSelfInFn(fn, decl.name)
            val marked: List[Annotation] = newList()
            for an in lifted.annotations {
              marked.add(an)
            }
            marked.add(bodyMethodMarker(fn.span))
            fns.add(lifted.copy(name = decl.name + "." + fn.name, annotations = marked))
          }
        }
      }
      case _ -> {
      }
    }
    i = i + 1
  }
}

/// The annotation that tells a lifted record-body method from a top-level
/// dot-named function of the same name (`func Acc.trim`), which lowers to the
/// same `Acc.trim` and may sit beside it in a package (D181, #8360).
func bodyMethodMarker(span: in Span): Annotation {
  val segs: List[String] = newList()
  segs.add("__lyric_body_method")
  val noArgs: List[AnnotationArg] = newList()
  Annotation(name = ModulePath(segments = segs, span = span), args = noArgs, span = span)
}

func isBodyMethodFn(fn: in FunctionDecl): Bool {
  for an in fn.annotations {
    if an.name.segments.count == 1 and an.name.segments[0] == "__lyric_body_method" {
      return true
    }
  }
  false
}

func selfTypeRef(recordName: in String, span: in Span): TypeExpr {
  val segs: List[String] = newList()
  segs.add(recordName)
  TypeExpr(kind = TRef(path = ModulePath(segments = segs, span = span)), span = span)
}

/// True for a bare `Self` (optionally paren-wrapped) — the only nesting
/// depth `typeExprToNType`'s `TSelf` arm erases to `i8*` (#7585, D-progress-1016).
func isBareSelfTypeExpr(te: in TypeExpr): Bool {
  match te.kind {
    case TSelf -> true
    case TParen(inner) -> isBareSelfTypeExpr(inner)
    case _ -> false
  }
}

/// The by-value record a type written as `te` names, or "" when it names
/// anything else.
func byValueRecordNameOf(st: in NByValState, pkg: in String, te: in TypeExpr): String {
  match te.kind {
    // A callback type: its parameters and return cross the C boundary too.
    case TFunction(parameters, retTy) -> {
      for pt in parameters {
        val n = byValueRecordNameOf(st, pkg, pt)
        if n.length > 0 {
          return n
        }
      }
      return byValueRecordNameOf(st, pkg, retTy)
    }
    case TParen(inner) -> return byValueRecordNameOf(st, pkg, inner)
    case _ -> {
    }
  }
  val ft = classifyByValueField(st, pkg, te)
  if ft.count == 1 {
    match ft[0] {
      case NArray(_, _) -> return "array"
      case _ -> ()
    }
    return byValueRecName(ft[0])
  }
  ""
}

// ─────────────────────────────────────────────────────────────────────────────
// C ABI for by-value records at the extern boundary (#8009).
//
// A by-value record is an LLVM struct value, and LLVM passes a first-class
// aggregate argument field by field, which is not how C passes a struct.  An
// `extern func` taking or returning one is declared and called the way clang
// lowers the matching C prototype:
//
//   x86-64 System V: a record of at most 16 bytes travels in one or two
//     eightbytes, each a `double` (only float/double fields, in an SSE
//     register) or an `i64` (in a general register); a larger one, or one
//     the remaining registers cannot hold, is `byval` memory; a large
//     result is returned through an `sret` pointer.
//   AArch64 (AAPCS64): a homogeneous aggregate of one to four floats or
//     doubles is an `[N x T]` in FP registers; any other record of at most
//     16 bytes is an `i64` or `[2 x i64]`; a larger one is passed as a pointer
//     to a copy the caller makes, and returned through `sret`.
//   wasm32 (basic C ABI): a record of a single scalar is that scalar; any
//     other is `byval`, and returned through `sret`.
//
// A coerced value goes through a 16-byte stack buffer, so an eightbyte that
// runs past the end of the record never reads beyond its storage; the callee
// never reads the bytes past the record (System V and AAPCS64 leave a
// register's upper bits unspecified).
// ─────────────────────────────────────────────────────────────────────────────
union CArgAbi {
  case CAPlain
  case CAParts(parts: List[NType])
  case CAArray(elem: NType, count: Int, attrs: String)
  case CAByval
  case CAPtr
}

union CRetAbi {
  case CRPlain
  case CRParts(parts: List[NType])
  case CRArray(elem: NType, count: Int)
  case CRSret
}

record CAbiPlan {
  args: List[CArgAbi]
  ret: CRetAbi
}

/// The C ABI family of `triple`: "x86_64" (System V), "win64" (the Microsoft
/// x64 convention, docs/67 G9), "aarch64", "wasm32", or "" for a target
/// whose struct passing the backend does not lower (N0010 there).
pub func cAbiArch(triple: in String): String {
  if Str.contains(triple, "windows") or Str.contains(triple, "mingw") {
    if Str.startsWith(triple, "x86_64") {
      return "win64"
    }
    return ""
  }
  if Str.startsWith(triple, "x86_64") {
    return "x86_64"
  }
  if Str.startsWith(triple, "aarch64") or Str.startsWith(triple, "arm64") {
    return "aarch64"
  }
  if Str.startsWith(triple, "wasm32") {
    return "wasm32"
  }
  ""
}

// Whether every by-value aggregate in a signature is a record the C ABI
// lowering covers: an inline array or union, or a by-value record inside a
// callback type, keeps N0010.
func cAbiCovers(tys: in List[NType], ret: in NType): Bool {
  for t in tys {
    if not cAbiTypeCovered(t) {
      return false
    }
  }
  cAbiTypeCovered(ret)
}

func cAbiTypeCovered(t: in NType): Bool {
  match t {
    case NArray(_, _) -> false
    case NStruct(name, _) -> not Str.startsWith(name, "__")
    case NFnPtr(ps, r) -> {
      for p in ps {
        if isBoxedValueNType(p) {
          return false
        }
      }
      not isBoxedValueNType(r)
    }
    case _ -> true
  }
}

// One scalar of a by-value record, at its byte offset.
record CScalar {
  offset: Int
  ty: NType
}

// The scalars of `t` at their offsets from `base`, nested records and inline
// arrays flattened.
func cFlatten(ctx: in Ctx, t: in NType, base: in Int, acc: in List[CScalar]): Unit {
  match t {
    case NStruct(name, _) -> {
      val fields = layoutFieldTys(byValueLayoutOf(ctx, name))
      var off = 0
      for f in fields {
        off = roundUpTo(off, alignOfN(ctx, f))
        cFlatten(ctx, f, base + off, acc)
        off = off + sizeOfN(ctx, f)
      }
    }
    case NArray(elem, n) -> {
      val sz = sizeOfN(ctx, elem)
      var i = 0
      while i < n {
        cFlatten(ctx, elem, base + i * sz, acc)
        i = i + 1
      }
    }
    case _ -> acc.add(CScalar(offset = base, ty = t))
  }
}

func isCFloatNType(t: in NType): Bool {
  match t {
    case NFloat -> true
    case NDouble -> true
    case _ -> false
  }
}

// AArch64 homogeneous floating-point aggregate: one to four scalars, all
// `float` or all `double`.
func cHfaElem(scalars: in List[CScalar]): Option[NType] {
  if scalars.count == 0 or scalars.count > 4 {
    return None
  }
  val first = scalars[0].ty
  if not isCFloatNType(first) {
    return None
  }
  for sc in scalars {
    if nTypeToIrString(sc.ty) != nTypeToIrString(first) {
      return None
    }
  }
  Some(value = first)
}

// x86-64: the eightbytes of a record of at most 16 bytes, `double` for an
// SSE one (only floating-point scalars) and `i64` for an INTEGER one.
func cSysvParts(ctx: in Ctx, t: in NType): List[NType] {
  val scalars: List[CScalar] = newList()
  cFlatten(ctx, t, 0, scalars)
  val size = sizeOfN(ctx, t)
  val parts: List[NType] = newList()
  var eb = 0
  while eb * 8 < size {
    var allFloat = true
    var any = false
    for sc in scalars {
      if sc.offset >= eb * 8 and sc.offset < eb * 8 + 8 {
        any = true
        if not isCFloatNType(sc.ty) {
          allFloat = false
        }
      }
    }
    parts.add(if any and allFloat { NDouble } else { NI64 })
    eb = eb + 1
  }
  parts
}

// Microsoft x64: a record of 1, 2, 4 or 8 bytes travels in one integer
// register, whatever its fields (a float record too); any other size is
// passed as a pointer to a copy the caller makes, and returned through a
// hidden result pointer.  The register's type is the record's width, except
// that a 2-byte record crosses as `i32`: a callee reads only the low 16 bits
// of the register and a caller only the low 16 bits of the result, the
// upper bits being unspecified, as for every narrower-than-register value.
func cWin64Reg(size: in Int): Option[NType] {
  if size == 1 {
    Some(value = NI8)
  } else if size == 2 or size == 4 {
    Some(value = NI32)
  } else if size == 8 {
    Some(value = NI64)
  } else {
    None
  }
}

func cRetAbiOf(ctx: in Ctx, arch: in String, ret: in NType): CRetAbi {
  if not isByValueStructNType(ret) {
    return CRPlain
  }
  val size = sizeOfN(ctx, ret)
  val scalars: List[CScalar] = newList()
  cFlatten(ctx, ret, 0, scalars)
  if arch == "win64" {
    match cWin64Reg(size) {
      case Some(t) -> return CRParts(parts = listOfNType(t))
      case None -> return CRSret
    }
  }
  if arch == "x86_64" {
    if size > 16 {
      return CRSret
    }
    return CRParts(parts = cSysvParts(ctx, ret))
  }
  if arch == "aarch64" {
    // A homogeneous aggregate is returned as the record itself, which LLVM
    // returns in consecutive FP registers, as clang does.
    match cHfaElem(scalars) {
      case Some(_) -> return CRPlain
      case None -> ()
    }
    if size > 16 {
      return CRSret
    }
    if size > 8 {
      return CRArray(elem = NI64, count = 2)
    }
    return CRParts(parts = listOfNType(NI64))
  }
  if scalars.count == 1 {
    return CRParts(parts = listOfNType(scalars[0].ty))
  }
  CRSret
}

/// How each parameter and the result of a C call cross the boundary.
func cAbiPlanOf(ctx: in Ctx, params: in List[NType], ret: in NType): CAbiPlan {
  val arch = cAbiArch(ctx.abiTriple)
  val args: List[CArgAbi] = newList()
  val retAbi = cRetAbiOf(ctx, arch, ret)
  // System V register budget: six general and eight SSE argument registers;
  // an `sret` pointer takes the first general one.  Only x86-64 needs it: on
  // AArch64 an aggregate the registers cannot hold still takes the same
  // coerced form and LLVM places it on the stack, as clang's own lowering
  // does, and wasm32 has no argument registers.
  var intLeft = 6
  var sseLeft = 8
  match retAbi {
    case CRSret -> {
      intLeft = intLeft - 1
    }
    case _ -> ()
  }
  for p in params {
    if not isByValueStructNType(p) {
      if isCFloatNType(p) {
        sseLeft = sseLeft - 1
      } else {
        intLeft = intLeft - 1
      }
      args.add(CAPlain)
      continue
    }
    val size = sizeOfN(ctx, p)
    val scalars: List[CScalar] = newList()
    cFlatten(ctx, p, 0, scalars)
    if arch == "win64" {
      match cWin64Reg(size) {
        case Some(t) -> args.add(CAParts(parts = listOfNType(t)))
        case None -> args.add(CAPtr)
      }
    } else if arch == "x86_64" {
      if size > 16 {
        args.add(CAByval)
      } else {
        val parts = cSysvParts(ctx, p)
        var needInt = 0
        var needSse = 0
        for pt in parts {
          if isCFloatNType(pt) {
            needSse = needSse + 1
          } else {
            needInt = needInt + 1
          }
        }
        if needInt <= intLeft and needSse <= sseLeft {
          intLeft = intLeft - needInt
          sseLeft = sseLeft - needSse
          args.add(CAParts(parts = parts))
        } else {
          args.add(CAByval)
        }
      }
    } else if arch == "aarch64" {
      match cHfaElem(scalars) {
        case Some(el) -> args.add(CAArray(elem = el, count = scalars.count, attrs = "alignstack(8)"))
        case None -> if size > 16 {
          args.add(CAPtr)
        } else if size > 8 {
          args.add(CAArray(elem = NI64, count = 2, attrs = ""))
        } else {
          args.add(CAParts(parts = listOfNType(NI64)))
        }
      }
    } else if scalars.count == 1 {
      args.add(CAParts(parts = listOfNType(scalars[0].ty)))
    } else {
      args.add(CAByval)
    }
  }
  CAbiPlan(args = args, ret = retAbi)
}

func listOfNType(t: in NType): List[NType] {
  val xs: List[NType] = newList()
  xs.add(t)
  xs
}

func cAggregateAttr(ctx: in Ctx, kind: in String, t: in NType): String {
  kind + "(" + nTypeToIrString(t) + ") align " + toString(alignOfN(ctx, t))
}

// The LLVM return type a plan's result crosses as.
func cRetNType(ret: in CRetAbi, declared: in NType): NType {
  match ret {
    case CRPlain -> declared
    case CRParts(parts) -> if parts.count == 1 { parts[0] } else { NLitStruct(fields = parts) }
    case CRArray(el, n) -> NArray(elem = el, size = n)
    case CRSret -> NVoid
  }
}

/// The `declare` of an extern whose signature carries a by-value record.
func cAbiExternDecl(ctx: in Ctx, name: in String, tys: in List[NType], ret: in NType): NFunc {
  val plan = cAbiPlanOf(ctx, tys, ret)
  NFunc(
    name = name,
    params = cAbiParams(ctx, plan, tys, ret),
    retTy = cRetNType(plan.ret, ret),
    isPublic = false,
    isExtern = true,
    body = newList(),
    attributes = newList()
  )
}

// The C-facing parameters of a signature under `plan`: an `sret` pointer
// first, then each parameter as one or more LLVM arguments, `p<i>` (a
// coerced record's parts `p<i>_<k>`).
func cAbiParams(ctx: in Ctx, plan: in CAbiPlan, tys: in List[NType], ret: in NType): List[NParam] {
  val params: List[NParam] = newList()
  match plan.ret {
    case CRSret -> params.add(NParam(name = "sret", ty = NPtr(pointee = ret), attrs = cAggregateAttr(ctx, "sret", ret)))
    case _ -> ()
  }
  var i = 0
  while i < tys.count {
    val nm = "p" + toString(i)
    match plan.args[i] {
      case CAPlain -> params.add(NParam(name = nm, ty = tys[i]))
      case CAParts(parts) -> {
        var k = 0
        while k < parts.count {
          params.add(NParam(name = nm + "_" + toString(k), ty = parts[k]))
          k = k + 1
        }
      }
      case CAArray(el, n, at) -> params.add(NParam(name = nm, ty = NArray(elem = el, size = n), attrs = at))
      case CAByval -> params.add(
        NParam(name = nm, ty = NPtr(pointee = tys[i]), attrs = cAggregateAttr(ctx, "byval", tys[i]))
      )
      case CAPtr -> params.add(NParam(name = nm, ty = NPtr(pointee = tys[i])))
    }
    i = i + 1
  }
  params
}

/// The C-facing function-pointer type of an extern callback parameter: a
/// signature carrying a by-value record crosses as C passes it (#8009).
func externCallbackNType(ctx: in Ctx, parameters: in List[Tir.Ty], retTy: in Tir.Ty, what: in String): NType {
  match callbackCAbi(ctx, parameters, retTy, what) {
    case Some(cb) -> {
      val ptys: List[NType] = newList()
      for prm in cAbiParams(ctx, cb.plan, cb.params, cb.ret) {
        ptys.add(prm.ty)
      }
      NFnPtr(params = ptys, ret = cRetNType(cb.plan.ret, cb.ret))
    }
    case None -> {
      val ptys: List[NType] = newList()
      for pt in parameters {
        ptys.add(tyToN(ctx, pt, what))
      }
      NFnPtr(params = ptys, ret = tyToN(ctx, retTy, what))
    }
  }
}

record CCallbackAbi {
  params: List[NType]
  ret: NType
  plan: CAbiPlan
  userdata: Int
}

// A callback signature's own types and C ABI plan, when one of them is a
// by-value record on a target the lowering covers.
func callbackCAbi(ctx: in Ctx, parameters: in List[Tir.Ty], retTy: in Tir.Ty, what: in String): Option[CCallbackAbi] {
  if cAbiArch(ctx.abiTriple).length == 0 {
    return None
  }
  val ps: List[NType] = newList()
  var any = false
  for pt in parameters {
    val t = tyToN(ctx, pt, what)
    if isByValueStructNType(t) {
      any = true
    }
    ps.add(t)
  }
  val r = tyToN(ctx, retTy, what)
  if isByValueStructNType(r) {
    any = true
  }
  if not any {
    return None
  }
  Some(
    value = CCallbackAbi(
      params = ps,
      ret = r,
      plan = cAbiPlanOf(ctx, ps, r),
      userdata = callbackUserdataIndex(parameters)
    )
  )
}

/// The argument of `lyric_guard_shadow_leave` in a callback trampoline: the value `lyric_guard_shadow_enter` returned.
func guardLeaveArgs(): List[NArg] {
  val a: List[NArg] = newList()
  a.add(NArg(ty = NPtr(pointee = NI8), value = NLocal(name = "guard")))
  a
}

/// The trampoline for a callback whose signature carries a by-value record:
/// it takes the C-ABI form, rebuilds each record, calls the closure, and
/// returns the result as C expects it.
func cAbiTrampoline(ctx: in Ctx, name: in String, closTy: in NType, cb: in CCallbackAbi): NFunc {
  val closStruct = match closTy { case NPtr(pointee) -> pointee; case _ -> panic("unreachable") }
  val n = cb.params.count
  val allocas: List[NInsn] = newList()
  val body: List[NInsn] = newList()
  val udName = "p" + toString(cb.userdata)
  body.add(NBitcast(dest = "hdr", fromTy = NPtr(pointee = NI8), value = NLocal(name = udName), toTy = closTy))
  val gArgs: List[NArg] = newList()
  gArgs.add(NArg(ty = NI32, value = NLitInt(v = 0i64, ty = NI32)))
  gArgs.add(NArg(ty = NI32, value = NLitInt(v = closureFnSlot, ty = NI32)))
  body.add(NGEP(dest = "slot", ty = closStruct, ptr = NLocal(name = "hdr"), indices = gArgs))
  body.add(NLoad(dest = "fnraw", ty = NPtr(pointee = NI8), ptr = NLocal(name = "slot")))
  val lyricParams: List[NType] = newList()
  lyricParams.add(NPtr(pointee = NI8))
  val callArgs: List[NArg] = newList()
  callArgs.add(NArg(ty = NPtr(pointee = NI8), value = NLocal(name = udName)))
  val scratchTy = NArray(elem = NI64, size = 2)
  var i = 0
  while i < n {
    if i == cb.userdata {
      i = i + 1
      continue
    }
    val t = cb.params[i]
    val nm = "p" + toString(i)
    lyricParams.add(t)
    val v: NValue = match cb.plan.args[i] {
      case CAPlain -> NLocal(name = nm)
      case CAParts(parts) -> {
        val buf = cScratchSlot(ctx, allocas)
        var k = 0
        while k < parts.count {
          cStoreAt(ctx, body, buf, scratchTy, k * 8, parts[k], NLocal(name = nm + "_" + toString(k)))
          k = k + 1
        }
        cLoadAt(ctx, body, buf, scratchTy, 0, t)
      }
      case CAArray(el, cnt, _) -> {
        val arrTy = NArray(elem = el, size = cnt)
        if isCFloatNType(el) {
          val slot = freshTmp(ctx)
          allocas.add(NAlloca(dest = slot, ty = t))
          cStoreAt(ctx, body, slot, t, 0, arrTy, NLocal(name = nm))
          val rv = freshTmp(ctx)
          body.add(NLoad(dest = rv, ty = t, ptr = NLocal(name = slot)))
          NLocal(name = rv)
        } else {
          val buf = cScratchSlot(ctx, allocas)
          cStoreAt(ctx, body, buf, scratchTy, 0, arrTy, NLocal(name = nm))
          cLoadAt(ctx, body, buf, scratchTy, 0, t)
        }
      }
      case CAByval -> {
        val rv = freshTmp(ctx)
        body.add(NLoad(dest = rv, ty = t, ptr = NLocal(name = nm)))
        NLocal(name = rv)
      }
      case CAPtr -> {
        val rv = freshTmp(ctx)
        body.add(NLoad(dest = rv, ty = t, ptr = NLocal(name = nm)))
        NLocal(name = rv)
      }
    }
    callArgs.add(NArg(ty = t, value = v))
    i = i + 1
  }
  body.add(
    NBitcast(
      dest = "fn",
      fromTy = NPtr(pointee = NI8),
      value = NLocal(name = "fnraw"),
      toTy = NFnPtr(params = lyricParams, ret = cb.ret)
    )
  )
  val cRet = cRetNType(cb.plan.ret, cb.ret)
  // C called this: a panic in the closure must abort, not unwind over C's frames (D1509).
  val noArgs: List[NArg] = newList()
  body.add(
    NCall(dest = "guard", retTy = NPtr(pointee = NI8), fn = NGlobal(name = "lyric_guard_shadow_enter"), args = noArgs)
  )
  match cb.ret {
    case NVoid -> {
      body.add(NCallVoid(fn = NLocal(name = "fn"), args = callArgs))
      body.add(NCallVoid(fn = NGlobal(name = "lyric_guard_shadow_leave"), args = guardLeaveArgs()))
      body.add(NRetVoid)
    }
    case rt -> {
      body.add(NCall(dest = "r", retTy = rt, fn = NLocal(name = "fn"), args = callArgs))
      body.add(NCallVoid(fn = NGlobal(name = "lyric_guard_shadow_leave"), args = guardLeaveArgs()))
      match cb.plan.ret {
        case CRPlain -> body.add(NRet(ty = rt, value = NLocal(name = "r")))
        case CRSret -> {
          body.add(NStore(ty = rt, value = NLocal(name = "r"), ptr = NLocal(name = "sret")))
          body.add(NRetVoid)
        }
        case _ -> {
          val buf = cScratchSlot(ctx, allocas)
          cStoreAt(ctx, body, buf, scratchTy, 0, rt, NLocal(name = "r"))
          body.add(NRet(ty = cRet, value = cLoadAt(ctx, body, buf, scratchTy, 0, cRet)))
        }
      }
    }
  }
  val full: List[NInsn] = newList()
  for a in allocas {
    full.add(a)
  }
  for b in body {
    full.add(b)
  }
  NFunc(
    name = name,
    params = cAbiParams(ctx, cb.plan, cb.params, cb.ret),
    retTy = cRet,
    isPublic = false,
    isExtern = false,
    body = full,
    attributes = newList()
  )
}

// Store `v` of type `vTy` `byteOffset` bytes into the slot `slot` of type
// `slotTy`.
func cStoreAt(
  ctx: in Ctx,
  insns: in List[NInsn],
  slot: in String,
  slotTy: in NType,
  byteOffset: in Int,
  vTy: in NType,
  v: in NValue,
): Unit {
  val raw = freshTmp(ctx)
  insns.add(
    NBitcast(dest = raw, fromTy = NPtr(pointee = slotTy), value = NLocal(name = slot), toTy = NPtr(pointee = NI8))
  )
  val at = freshTmp(ctx)
  val idx: List[NArg] = newList()
  idx.add(NArg(ty = NI64, value = NLitInt(v = byteOffset.toLong(), ty = NI64)))
  insns.add(NGEP(dest = at, ty = NI8, ptr = NLocal(name = raw), indices = idx))
  val typed = freshTmp(ctx)
  insns.add(NBitcast(dest = typed, fromTy = NPtr(pointee = NI8), value = NLocal(name = at), toTy = NPtr(pointee = vTy)))
  insns.add(NStore(ty = vTy, value = v, ptr = NLocal(name = typed)))
}

// A 16-byte, 8-aligned stack buffer that a record of at most 16 bytes is
// stored into and read back out of as its coerced parts.
func cScratchSlot(ctx: in Ctx, allocas: in List[NInsn]): String {
  val slot = freshTmp(ctx)
  allocas.add(NAlloca(dest = slot, ty = NArray(elem = NI64, size = 2)))
  slot
}

// A stack slot of the record's own type holding `v`.
func cSpill(ctx: in Ctx, allocas: in List[NInsn], insns: in List[NInsn], ty: in NType, v: in NValue): String {
  val slot = freshTmp(ctx)
  allocas.add(NAlloca(dest = slot, ty = ty))
  insns.add(NStore(ty = ty, value = v, ptr = NLocal(name = slot)))
  slot
}

// The value of type `asTy` stored `byteOffset` bytes into the slot `slot`
// of type `slotTy`.
func cLoadAt(
  ctx: in Ctx, insns: in List[NInsn], slot: in String, slotTy: in NType, byteOffset: in Int, asTy: in NType
): NValue {
  val raw = freshTmp(ctx)
  insns.add(
    NBitcast(dest = raw, fromTy = NPtr(pointee = slotTy), value = NLocal(name = slot), toTy = NPtr(pointee = NI8))
  )
  val at = freshTmp(ctx)
  val idx: List[NArg] = newList()
  idx.add(NArg(ty = NI64, value = NLitInt(v = byteOffset.toLong(), ty = NI64)))
  insns.add(NGEP(dest = at, ty = NI8, ptr = NLocal(name = raw), indices = idx))
  val typed = freshTmp(ctx)
  insns.add(
    NBitcast(dest = typed, fromTy = NPtr(pointee = NI8), value = NLocal(name = at), toTy = NPtr(pointee = asTy))
  )
  val v = freshTmp(ctx)
  insns.add(NLoad(dest = v, ty = asTy, ptr = NLocal(name = typed)))
  NLocal(name = v)
}

// Store `v` of type `vTy` at the start of the slot `slot` of type `slotTy`.
func cStoreInto(
  ctx: in Ctx, insns: in List[NInsn], slot: in String, slotTy: in NType, vTy: in NType, v: in NValue
): Unit {
  val typed = freshTmp(ctx)
  insns.add(
    NBitcast(dest = typed, fromTy = NPtr(pointee = slotTy), value = NLocal(name = slot), toTy = NPtr(pointee = vTy))
  )
  insns.add(NStore(ty = vTy, value = v, ptr = NLocal(name = typed)))
}

/// A call to an extern whose signature carries a by-value record, lowered
/// as `cAbiExternDecl` declares it.
func cAbiExternCall(ctx: in Ctx, insns: in List[NInsn], callee: in String, args: in List[NArg], ret: in NType): NVal {
  val tys: List[NType] = newList()
  for a in args {
    tys.add(a.ty)
  }
  val plan = cAbiPlanOf(ctx, tys, ret)
  val lowered: List[NArg] = newList()
  var sretSlot = ""
  match plan.ret {
    case CRSret -> {
      sretSlot = freshTmp(ctx)
      ctx.allocas.add(NAlloca(dest = sretSlot, ty = ret))
      lowered.add(NArg(ty = NPtr(pointee = ret), value = NLocal(name = sretSlot), attrs = cAggregateAttr(ctx, "sret", ret)))
    }
    case _ -> ()
  }
  val scratchTy = NArray(elem = NI64, size = 2)
  var i = 0
  while i < args.count {
    val a = args[i]
    match plan.args[i] {
      case CAPlain -> lowered.add(a)
      case CAParts(parts) -> {
        val buf = cScratchSlot(ctx, ctx.allocas)
        cStoreInto(ctx, insns, buf, scratchTy, a.ty, a.value)
        var k = 0
        while k < parts.count {
          lowered.add(NArg(ty = parts[k], value = cLoadAt(ctx, insns, buf, scratchTy, k * 8, parts[k])))
          k = k + 1
        }
      }
      case CAArray(el, n, at) -> {
        val arrTy = NArray(elem = el, size = n)
        if isCFloatNType(el) {
          // A homogeneous aggregate has exactly the array's layout, and may
          // be larger than the scratch buffer.
          val slot = cSpill(ctx, ctx.allocas, insns, a.ty, a.value)
          lowered.add(NArg(ty = arrTy, value = cLoadAt(ctx, insns, slot, a.ty, 0, arrTy), attrs = at))
        } else {
          val buf = cScratchSlot(ctx, ctx.allocas)
          cStoreInto(ctx, insns, buf, scratchTy, a.ty, a.value)
          lowered.add(NArg(ty = arrTy, value = cLoadAt(ctx, insns, buf, scratchTy, 0, arrTy), attrs = at))
        }
      }
      case CAByval -> {
        val slot = cSpill(ctx, ctx.allocas, insns, a.ty, a.value)
        lowered.add(NArg(ty = NPtr(pointee = a.ty), value = NLocal(name = slot), attrs = cAggregateAttr(ctx, "byval", a.ty)))
      }
      case CAPtr -> {
        val slot = cSpill(ctx, ctx.allocas, insns, a.ty, a.value)
        lowered.add(NArg(ty = NPtr(pointee = a.ty), value = NLocal(name = slot)))
      }
    }
    i = i + 1
  }
  val callRet = cRetNType(plan.ret, ret)
  match plan.ret {
    case CRSret -> {
      insns.add(NCallVoid(fn = NGlobal(name = callee), args = lowered))
      val v = freshTmp(ctx)
      insns.add(NLoad(dest = v, ty = ret, ptr = NLocal(name = sretSlot)))
      NVal(ty = ret, value = NLocal(name = v))
    }
    case CRPlain -> match ret {
      case NVoid -> {
        insns.add(NCallVoid(fn = NGlobal(name = callee), args = lowered))
        NVal(ty = NVoid, value = NUndef(ty = NVoid))
      }
      case _ -> {
        val dest = freshTmp(ctx)
        insns.add(NCall(dest = dest, retTy = ret, fn = NGlobal(name = callee), args = lowered))
        val outV = NVal(ty = ret, value = NLocal(name = dest))
        registerTemp(ctx, outV)
        outV
      }
    }
    case _ -> {
      // The coerced result goes through the scratch buffer and is read back
      // as the record.
      val r = freshTmp(ctx)
      insns.add(NCall(dest = r, retTy = callRet, fn = NGlobal(name = callee), args = lowered))
      val buf = cScratchSlot(ctx, ctx.allocas)
      cStoreInto(ctx, insns, buf, scratchTy, callRet, NLocal(name = r))
      NVal(ty = ret, value = cLoadAt(ctx, insns, buf, scratchTy, 0, ret))
    }
  }
}

/// Message for `N0010`: a by-value aggregate in an `extern func` signature
/// that the C ABI lowering does not cover.
func byValueExternMessage(fnName: in String, recName: in String, isUnion: in Bool): String {
  if recName == "array" {
    return "extern func '" + fnName +
      "' passes an inline `array[N, T]` across the C boundary, and C passes no array by value (docs/67 §4.3); " +
      "pass a NativePtr to its first element"
  }
  if isUnion {
    return "extern func '" + fnName + "' passes by-value union '" + recName +
      "' across the C boundary, and a union has no C struct equivalent (docs/67 §4.2); pass a NativePtr, or " +
      "give a case a reference payload so the union keeps its heap form"
  }
  "extern func '" + fnName + "' passes by-value record '" + recName +
    "' across the C boundary, and this target's C struct ABI is not lowered (x86-64 System V and Windows, AArch64 and wasm32 are; docs/67 §4.2); " +
    "pass a NativePtr, or declare the record with a `var` field so it keeps its heap form"
}

// The by-value aggregate `te` names that cannot cross the C boundary: a
// record, at a parameter, the result or in a callback type, crosses when
// `lowered`; an inline array or union never does.
func uncoveredByValueName(st: in NByValState, pkg: in String, te: in TypeExpr, lowered: in Bool): String {
  val n = byValueRecordNameOf(st, pkg, te)
  if n.length == 0 or not lowered or n == "array" or st.uresults.containsKey(n) {
    return n
  }
  ""
}

/// Pre-pass: every `extern func` parameter or return of a by-value aggregate
/// (docs/67 §4.2) the C ABI lowering does not cover, as an `N0010` diagnostic
/// at the declaration.  On a target `cAbiArch` knows, a by-value record
/// crosses as C passes the struct, in a callback type too (#8009); an inline
/// array or union, and any by-value record on another target (or with no
/// target named), is rejected instead of emitting a mismatched call.
pub func nativeByValueExternDiagnostics(units: in List[CodegenUnit], triple: in String = ""): List[Diagnostic] {
  val lowered = cAbiArch(triple).length > 0
  val diags: List[Diagnostic] = newList()
  val heapOnly: Map[String, Bool] = newMap()
  fillHeapOnlyRecs(heapOnly, units)
  val sink: List[NTypeDefn] = newList()
  val st = classifyByValueRecords(heapOnly, units, sink)
  for u in units {
    for ef in u.externs {
      var bad = ""
      for p in ef.params {
        if bad.length == 0 {
          bad = uncoveredByValueName(st, u.pkgName, p.ty, lowered)
        }
      }
      match ef.ret {
        case Some(rt) -> {
          if bad.length == 0 {
            bad = uncoveredByValueName(st, u.pkgName, rt, lowered)
          }
        }
        case None -> {
        }
      }
      if bad.length > 0 {
        diags.add(errorDiagnostic("N0010", byValueExternMessage(ef.name, bad, st.uresults.containsKey(bad)), ef.span))
      }
    }
  }
  diags
}

func substSelfInType(te: in TypeExpr, recordName: in String): TypeExpr {
  match te.kind {
    case TSelf -> selfTypeRef(recordName, te.span)
    case TParen(inner) -> TypeExpr(kind = TParen(inner = substSelfInType(inner, recordName)), span = te.span)
    case _ -> te
  }
}

func substSelfInFn(fn: in FunctionDecl, recordName: in String): FunctionDecl {
  val newParams: List[Param] = newList()
  var i = 0
  while i < fn.params.count {
    val p = fn.params[i]
    newParams.add(
      Param(
        mode = p.mode,
        modeExplicit = p.modeExplicit,
        name = p.name,
        ty = substSelfInType(p.ty, recordName),
        dflt = p.dflt,
        annotations = p.annotations,
        span = p.span
      )
    )
    i = i + 1
  }
  // var-mutation shape (#4631).
  var newRet: Option[TypeExpr] = None
  match fn.ret {
    case Some(r) -> {
      newRet = Some(value = substSelfInType(r, recordName))
    }
    case None -> {
    }
  }
  FunctionDecl(
    docComments = fn.docComments,
    annotations = fn.annotations,
    visibility = fn.visibility,
    isAsync = fn.isAsync,
    name = fn.name,
    generics = fn.generics,
    params = newParams,
    ret = newRet,
    whereClause = fn.whereClause,
    contracts = fn.contracts,
    body = fn.body,
    span = fn.span
  )
}

// ─────────────────────────────────────────────────────────────────────────────
// §N3.4  Protected types.
//
// A protected type lowers to the same record-shaped heap object as a plain
// record (`{ i32 rc, i32 weak, i8* dtor, ...user fields }`), plus one trailing
// `__mutex: i8*` field: a pointer to a separately lyric_alloc'd buffer sized
// at runtime via `lyric_mutex_size()` (LLVM structs are fixed-size, and the
// self-hosted compiler runs on .NET so it cannot call the target runtime's
// lyric_mutex_size() at codegen time — see the decision log, D-N-017).
// `ctx.protectedRecNames` marks which `recordDefs` entries need this
// treatment; `typeToN` / field access / construction otherwise reuse the
// exact record machinery unchanged (`self: in ProtectedType` resolves
// through `ctx.recordDefs` exactly like a record receiver).
//
// The language reference (§7.5) makes both `entry` and `func` members
// mutually exclusive (an Ada-style monitor); native has no built-in
// monitor primitive (unlike MSIL's `Monitor.Enter(this)`/try/finally or a
// JVM `ReentrantLock` field), so each member lowers to TWO functions:
//   - an "inner" function: the body with its bare field references and
//     bare sibling-member calls written on `self` (`Lyric.SelfFields`,
//     under the type checker's scoping, #8264), lowered through the normal
//     FunctionDecl -> NFunc pipeline like any record/impl method.
//   - a hand-built "wrapper" NFunc: GEP+load the mutex pointer, call
//     lyric_mutex_lock, call the inner function, call lyric_mutex_unlock,
//     return.  Native's statement lowering emits scattered NRet/NRetVoid
//     with no unified epilogue (no try/finally), so a single lock/unlock
//     pair around one call site — rather than one per return point —
//     needs the call boundary the wrapper/inner split provides.
// UFCS call sites (`x.increment()`) resolve to the wrapper: its NFuncSig is
// registered directly into `ctx.sigs` (bypassing `buildSigs`, since the
// wrapper is never parsed Lyric source) under the plain method name,
// exactly where a record method of that name would be.
// ─────────────────────────────────────────────────────────────────────────────
/// Protected-type fields (`PMField` members) as a uniform `FieldDecl` list,
/// mirroring `recFieldsOf` for records.  `PFVar`/`PFLet` synthesise a
/// `FieldDecl` (annotations/visibility are unused by codegen; docComments
/// carry through for consistency but are likewise not read here);
/// `PFImmutable` already wraps one.
func protFieldsOf(decl: in ProtectedTypeDecl): List[FieldDecl] {
  val fields: List[FieldDecl] = newList()
  var i = 0
  while i < decl.members.count {
    match decl.members[i] {
      case PMField(pf) -> {
        match pf {
          case PFVar(name, ty, initOpt, docs, anns, span) -> {
            fields.add(
              FieldDecl(
                docComments = docs,
                annotations = anns,
                visibility = None,
                isMutable = true,
                name = name,
                ty = ty,
                dflt = initOpt,
                span = span
              )
            )
          }
          case PFLet(name, ty, initOpt, docs, anns, span) -> {
            fields.add(
              FieldDecl(
                docComments = docs,
                annotations = anns,
                visibility = None,
                isMutable = false,
                name = name,
                ty = ty,
                dflt = initOpt,
                span = span
              )
            )
          }
          case PFImmutable(fd) -> fields.add(fd)
        }
      }
      case _ -> {
      }
    }
    i = i + 1
  }
  fields
}

/// The implicit `self: in <ProtectedType>` receiver injected as the first
/// parameter of every entry/func's inner function (entries/funcs parse
/// without an explicit receiver, unlike record/impl methods — D037).
func protectedSelfParam(pd: in ProtectedTypeDecl, span: in Span): Param {
  Param(
    mode = PMIn,
    modeExplicit = false,
    name = "self",
    ty = selfTypeRef(pd.name, span),
    dflt = None,
    annotations = newList(),
    span = span
  )
}

/// Collect a protected type's entries/funcs as self-receiving "inner"
/// functions (mirrors `collectRecordMethods`/`collectImplMethods`): each
/// gets the implicit self param prepended, its body's bare field references
/// and sibling-member calls written on `self`, and a collision-free
/// `<Type>.<method>.__inner` name.  The lock/unlock wrapper that UFCS call
/// sites actually resolve to is built directly as an NFunc by
/// `registerProtectedMethods`, once the type's NRecInfo (and so its mutex
/// field index) is registered.
pub func collectProtectedMethods(pkgName: in String, decl: in ProtectedTypeDecl, fns: in List[FunctionDecl]): Unit {
  match decl.generics {
    case Some(gp) -> {
      collectGenericProtectedMethods(decl, gp, fns)
      return
    }
    case None -> {
    }
  }
  val fieldNames = SelfFields.protectedFieldNames(decl.members)
  val methodNames = SelfFields.protectedMethodNames(decl.members)
  var i = 0
  while i < decl.members.count {
    match decl.members[i] {
      case PMEntry(ed) -> {
        // An explicit `self` receiver (D037 spelling, as an impl method
        // moved into the type writes it) is the implicit one prepended here.
        val ownParams = withoutExplicitSelf(ed.params)
        val params: List[Param] = newList()
        params.add(protectedSelfParam(decl, ed.span))
        var pi = 0
        while pi < ownParams.count {
          params.add(ownParams[pi])
          pi = pi + 1
        }
        // #7585: an entry's own `Self`-typed params/return (e.g. `other: in
        // Self`, `fresh(): Self`) are NOT substituted upstream the way a
        // record impl method's are (`collectImplMethods`); substitute here
        // so the inner function's declared signature — resolved via
        // `typeToN` like any other function — is the concrete protected
        // type, not a bare `TSelf` (which only the INTERFACE's own erased
        // vtable slot signature should ever see).
        fns.add(
          substSelfInFn(
            FunctionDecl(
              docComments = ed.docComments,
              annotations = ed.annotations,
              visibility = None,
              isAsync = false,
              name = decl.name + "." + ed.name + ".__inner",
              generics = None,
              params = params,
              ret = ed.ret,
              whereClause = None,
              contracts = newList(),
              body = Some(value = SelfFields.resolveUnmarkedBody(fieldNames, methodNames, ed.annotations, ed.params, ed.body)),
              span = ed.span
            ),
            decl.name
          )
        )
      }
      case PMFunc(fn) -> {
        match fn.generics {
          case Some(_) -> {
          }
          case None -> {
            if not fn.isAsync {
              val ownParams = withoutExplicitSelf(fn.params)
              val params: List[Param] = newList()
              params.add(protectedSelfParam(decl, fn.span))
              var pi = 0
              while pi < ownParams.count {
                params.add(ownParams[pi])
                pi = pi + 1
              }
              val newBody = match fn.body {
                case Some(b) -> Some(
                  value = SelfFields.resolveUnmarkedBody(
                    fieldNames,
                    methodNames,
                    fn.annotations,
                    fn.params,
                    b
                  )
                )
                case None -> None
              }
              // #7585: same `Self` substitution as the `PMEntry` arm above.
              fns.add(
                substSelfInFn(
                  FunctionDecl(
                    docComments = fn.docComments,
                    annotations = fn.annotations,
                    visibility = fn.visibility,
                    isAsync = fn.isAsync,
                    name = decl.name + "." + fn.name + ".__inner",
                    generics = fn.generics,
                    params = params,
                    ret = fn.ret,
                    whereClause = fn.whereClause,
                    contracts = fn.contracts,
                    body = newBody,
                    span = fn.span
                  ),
                  decl.name
                )
              )
            }
          }
        }
      }
      case _ -> {
      }
    }
    i = i + 1
  }
}

/// A generic protected type's entries/funcs (#7864) are generic functions over
/// the type's parameters, registered like a generic record's methods: for each
/// member `m`, `<Type>.m.__inner` is the desugared body and `<Type>.m` the
/// wrapper that holds the lock around a call to it.  Instantiated per call by
/// the generic-function machinery, so there is no per-instantiation NFunc
/// plumbing beyond the layout.
func collectGenericProtectedMethods(decl: in ProtectedTypeDecl, gp: in GenericParams, fns: in List[FunctionDecl]): Unit {
  val selfArgs: List[TypeArg] = newList()
  for p in gp.params {
    match p {
      case GPType(n, sp) -> {
        val segs: List[String] = newList()
        segs.add(n)
        selfArgs.add(TAType(ty = TypeExpr(kind = TRef(path = ModulePath(segments = segs, span = sp)), span = sp)))
      }
      case GPValue(_, _, _) -> return
    }
  }
  val headSegs: List[String] = newList()
  headSegs.add(decl.name)
  val selfTe = TypeExpr(
    kind = TGenericApp(head = ModulePath(segments = headSegs, span = decl.span), args = selfArgs),
    span = decl.span
  )
  val fieldNames = SelfFields.protectedFieldNames(decl.members)
  val methodNames = SelfFields.protectedMethodNames(decl.members)
  for m in decl.members {
    match m {
      case PMEntry(ed) -> addGenericProtectedMember(
        decl,
        gp,
        selfTe,
        ed.name,
        ed.docComments,
        ed.annotations,
        None,
        ed.params,
        ed.ret,
        newList(),
        SelfFields.resolveUnmarkedBody(fieldNames, methodNames, ed.annotations, ed.params, ed.body),
        ed.span,
        fns
      )
      case PMFunc(fn) -> {
        match fn.generics {
          case Some(_) -> ()
          case None -> {
            if not fn.isAsync {
              match fn.body {
                case Some(b) -> addGenericProtectedMember(
                  decl,
                  gp,
                  selfTe,
                  fn.name,
                  fn.docComments,
                  fn.annotations,
                  fn.visibility,
                  fn.params,
                  fn.ret,
                  fn.contracts,
                  SelfFields.resolveUnmarkedBody(fieldNames, methodNames, fn.annotations, fn.params, b),
                  fn.span,
                  fns
                )
                case None -> ()
              }
            }
          }
        }
      }
      case _ -> ()
    }
  }
}

func addGenericProtectedMember(
  decl: in ProtectedTypeDecl,
  gp: in GenericParams,
  selfTe: in TypeExpr,
  name: in String,
  docs: in List[DocComment],
  anns: in List[Annotation],
  vis: in Option[Visibility],
  mparams: in List[Param],
  mret: in Option[TypeExpr],
  contracts: in List[ContractClause],
  body: in FunctionBody,
  sp: in Span,
  fns: in List[FunctionDecl],
): Unit {
  val params: List[Param] = newList()
  params.add(
    Param(
      mode = PMIn,
      modeExplicit = false,
      name = "self",
      ty = selfTe,
      dflt = None,
      annotations = newList(),
      span = sp
    )
  )
  for p in withoutExplicitSelf(mparams) {
    params.add(p.copy(ty = substSelfWith(p.ty, selfTe)))
  }
  val ret = match mret { case Some(r) -> Some(value = substSelfWith(r, selfTe)); case None -> None }
  val innerName = decl.name + "." + name + ".__inner"
  fns.add(
    FunctionDecl(
      docComments = docs,
      annotations = anns,
      visibility = vis,
      isAsync = false,
      name = innerName,
      generics = Some(value = gp),
      params = params,
      ret = ret,
      whereClause = decl.whereClause,
      contracts = contracts,
      body = Some(value = body),
      span = sp
    )
  )
  val stmts: List[Statement] = newList()
  stmts.add(Statement(kind = SExpr(expr = intrinsicCallExpr("__lyric_protected_lock", newList(), sp)), span = sp))
  val callArgs: List[CallArg] = newList()
  for p in params {
    callArgs.add(CAPositional(expr = identExpr(p.name, sp)))
  }
  val call = Expr(kind = ECall(fn = identExpr(innerName, sp), args = callArgs), span = sp)
  val unlock = Statement(kind = SExpr(expr = intrinsicCallExpr("__lyric_protected_unlock", newList(), sp)), span = sp)
  val returnsValue = match ret { case Some(r) -> not isUnitTypeExpr(r); case None -> false }
  if returnsValue {
    val pat = Pattern(kind = PBinding(name = "__protected_result", inner = None), span = sp)
    stmts.add(Statement(kind = SLocal(binding = LBVal(pat = pat, ty = None, init = call)), span = sp))
    stmts.add(unlock)
    stmts.add(Statement(kind = SExpr(expr = identExpr("__protected_result", sp)), span = sp))
  } else {
    stmts.add(Statement(kind = SExpr(expr = call), span = sp))
    stmts.add(unlock)
  }
  fns.add(
    FunctionDecl(
      docComments = newList(),
      annotations = newList(),
      visibility = vis,
      isAsync = false,
      name = decl.name + "." + name,
      generics = Some(value = gp),
      params = params,
      ret = ret,
      whereClause = decl.whereClause,
      contracts = newList(),
      body = Some(value = FBBlock(block = Block(statements = stmts, span = sp))),
      span = sp
    )
  )
}

func identExpr(name: in String, sp: in Span): Expr {
  val segs: List[String] = newList()
  segs.add(name)
  Expr(kind = EPath(path = ModulePath(segments = segs, span = sp)), span = sp)
}

func intrinsicCallExpr(name: in String, args: in List[CallArg], sp: in Span): Expr {
  Expr(kind = ECall(fn = identExpr(name, sp), args = args), span = sp)
}

func isUnitTypeExpr(te: in TypeExpr): Bool {
  match te.kind {
    case TRef(path) -> path.segments.count == 1 and path.segments[0] == "Unit"
    case TParen(inner) -> isUnitTypeExpr(inner)
    case _ -> false
  }
}

// ── Protected-type layout, destructor, construction ─────────────────────────
/// Register a non-generic protected type's layout: user fields (from
/// `PMField` members) plus a trailing `__mutex: i8*` field, then always
/// synthesise a destructor (a protected type must tear down its mutex
/// buffer regardless of whether its user fields hold any ARC refs) —
/// unlike `registerRecordLayout`, which only synthesises one when needed.
func registerProtectedLayout(
  ctx: in Ctx,
  pkg: in String,
  pd: in ProtectedTypeDecl,
  decls: in Map[String, Tir.TTypeDecl],
  typeDefs: in List[NTypeDefn],
  fns: in List[NFunc],
  strict: in Bool,
): Unit {
  val typed = requireDecl(decls, pkg, pd.name)
  val fields = protFieldsOf(pd)
  val names: List[String] = newList()
  val tys: List[NType] = newList()
  val dflts: List[Option[Expr]] = newList()
  val irName = pkg + "." + pd.name
  var i = 0
  while i < typed.fields.count {
    val f = typed.fields[i]
    names.add(f.name)
    match tyToNOpt(ctx, f.ty) {
      case Some(t) -> tys.add(t)
      case None -> {
        if strict {
          tys.add(tyToN(ctx, f.ty, "field '" + f.name + "' of '" + irName + "'"))
        } else {
          unregisterRecStub(ctx, irName, irName)
          unregisterRecStub(ctx, pd.name, irName)
          return
        }
      }
    }
    dflts.add(fields[i].dflt)
    i = i + 1
  }
  names.add("__mutex")
  tys.add(NPtr(pointee = NI8))
  val noDflt: Option[Expr] = None
  dflts.add(noDflt)
  val ri = NRecInfo(
    irName = irName,
    fieldNames = names,
    fieldTys = tys,
    fieldDefaults = dflts,
    declPkg = pkg,
    byValue = false
  )
  replaceRecKey(ctx, pkg + "." + pd.name, ri)
  replaceRecKey(ctx, pd.name, ri)
  if not ctx.protectedRecNames.containsKey(ri.irName) {
    ctx.protectedRecNames.add(ri.irName, true)
  }
  val defnFields: List[NType] = newList()
  addArcHeader(defnFields)
  val layoutTys = layoutFieldTys(tys)
  var fi = 0
  while fi < layoutTys.count {
    defnFields.add(layoutTys[fi])
    fi = fi + 1
  }
  typeDefs.add(NTypeDefn(name = ri.irName, fields = defnFields))
  fns.add(synthProtectedDtor(ctx, ri))
}

/// `define internal void @<T>.dtor(i8*)`: release each ref-typed user
/// field (ARC Rule 7, as `synthRecordDtor`), then destroy and free the
/// mutex buffer (D-N-017 — `lyric_free`, not `lyric_release`: the buffer
/// is a raw lyric_alloc, not an ARC object with a header).
func synthProtectedDtor(ctx: in Ctx, ri: in NRecInfo): NFunc {
  val body: List[NInsn] = newList()
  body.add(NLabel(name = "entry"))
  val objTy = recPtrType(ri)
  val structTy = match objTy { case NPtr(pointee) -> pointee; case _ -> panic("unreachable") }
  body.add(NBitcast(dest = "obj", fromTy = NPtr(pointee = NI8), value = NLocal(name = "raw"), toTy = objTy))
  // User fields only — the trailing __mutex field (index count - 1) is
  // torn down explicitly below via lyric_mutex_destroy + lyric_free, never
  // lyric_release, regardless of what isRefNType(NPtr(NI8)) happens to say.
  val mutexIdx = ri.fieldTys.count - 1
  var i = 0
  while i < mutexIdx {
    if isRefNType(ri.fieldTys[i]) {
      val fieldPtr = freshTmp(ctx)
      val idxArgs: List[NArg] = newList()
      idxArgs.add(NArg(ty = NI32, value = NLitInt(v = 0i64, ty = NI32)))
      idxArgs.add(NArg(ty = NI32, value = NLitInt(v = (arcHeaderSlots + i).toLong(), ty = NI32)))
      body.add(NGEP(dest = fieldPtr, ty = structTy, ptr = NLocal(name = "obj"), indices = idxArgs))
      val fieldVal = freshTmp(ctx)
      body.add(NLoad(dest = fieldVal, ty = ri.fieldTys[i], ptr = NLocal(name = fieldPtr)))
      // Weak-dispatching release: a `NativeWeak[T]` field drops its weak
      // count, everything else its strong count (#5504).
      emitRelease(ctx, body, NVal(ty = ri.fieldTys[i], value = NLocal(name = fieldVal)))
    }
    i = i + 1
  }
  val mutexFieldPtr = freshTmp(ctx)
  val mIdxArgs: List[NArg] = newList()
  mIdxArgs.add(NArg(ty = NI32, value = NLitInt(v = 0i64, ty = NI32)))
  mIdxArgs.add(NArg(ty = NI32, value = NLitInt(v = (arcHeaderSlots + mutexIdx).toLong(), ty = NI32)))
  body.add(NGEP(dest = mutexFieldPtr, ty = structTy, ptr = NLocal(name = "obj"), indices = mIdxArgs))
  val mutexVal = freshTmp(ctx)
  body.add(NLoad(dest = mutexVal, ty = NPtr(pointee = NI8), ptr = NLocal(name = mutexFieldPtr)))
  body.add(
    NCallVoid(fn = NGlobal(name = "lyric_mutex_destroy"), args = arg1(NPtr(pointee = NI8), NLocal(name = mutexVal)))
  )
  body.add(NCallVoid(fn = NGlobal(name = "lyric_free"), args = arg1(NPtr(pointee = NI8), NLocal(name = mutexVal))))
  body.add(NRetVoid)
  val params: List[NParam] = newList()
  params.add(NParam(name = "raw", ty = NPtr(pointee = NI8)))
  val attrs: List[String] = newList()
  NFunc(
    name = recDtorName(ri),
    params = params,
    retTy = NVoid,
    isPublic = false,
    isExtern = false,
    body = body,
    attributes = attrs
  )
}

func isDeadProtected(u: in CodegenUnit, name: in String): Bool {
  for dead in u.deadProtecteds {
    if dead == name {
      return true
    }
  }
  false
}

// ── Protected-method wrapper: lock, call inner, unlock ──────────────────────
/// For every non-generic protected type's entries/funcs, register the
/// lock/unlock wrapper's `NFuncSig` directly into `ctx.sigs` (so UFCS call
/// sites resolve to it, exactly where a record method of that name would
/// be) and hand-build its `NFunc` body.  Must run after `registerHeapTypes`
/// (the type's `NRecInfo` — and so its mutex field index — has to already
/// be registered).
func registerProtectedMethods(ctx: in Ctx, units: in List[CodegenUnit], fns: in List[NFunc]): Unit {
  var ui = 0
  while ui < units.count {
    val u = units[ui]
    val decls = unitTypeDecls(u)
    var pi = 0
    while pi < u.protecteds.count {
      val pd = u.protecteds[pi]
      match pd.generics {
        case Some(_) -> {
        }
        case None -> {
          if not isDeadProtected(u, pd.name) {
            registerProtectedMethodsFor(ctx, u, pd, requireDecl(decls, u.pkgName, pd.name), fns)
          }
        }
      }
      pi = pi + 1
    }
    ui = ui + 1
  }
}

func registerProtectedMethodsFor(
  ctx: in Ctx,
  u: in CodegenUnit,
  pd: in ProtectedTypeDecl,
  decl: in Tir.TTypeDecl,
  fns: in List[NFunc],
): Unit {
  val pkg = u.pkgName
  val riOpt = mapGet(ctx.recordDefs, pkg + "." + pd.name)
  val ri = match riOpt { case Some(r) -> r; case None -> { return } }
  val selfTy = recPtrType(ri)
  var mi = 0
  while mi < pd.members.count {
    match pd.members[mi] {
      case PMEntry(ed) -> registerProtectedMember(ctx, u, pd, decl, ri, selfTy, ed.name, ed.params, ed.ret, fns)
      case PMFunc(fn) -> {
        match fn.generics {
          case Some(_) -> {
          }
          case None -> {
            if not fn.isAsync {
              registerProtectedMember(ctx, u, pd, decl, ri, selfTy, fn.name, fn.params, fn.ret, fns)
            }
          }
        }
      }
      case _ -> {
      }
    }
    mi = mi + 1
  }
}

func registerProtectedMember(
  ctx: in Ctx,
  u: in CodegenUnit,
  pd: in ProtectedTypeDecl,
  decl: in Tir.TTypeDecl,
  ri: in NRecInfo,
  selfTy: in NType,
  methodName: in String,
  params: in List[Param],
  ret: in Option[TypeExpr],
  fns: in List[NFunc],
): Unit {
  // `Self` in the member's own parameters and result is the protected type (#7585), as `collectImplMethods` does
  // for record impls.
  // An explicit `self` receiver is the wrapper's own `self` (as in
  // `collectProtectedMethods`).
  val ownParams = withoutExplicitSelf(params)
  val sParams: List[Param] = newList()
  var spi = 0
  while spi < ownParams.count {
    val p = ownParams[spi]
    sParams.add(
      Param(
        mode = p.mode,
        modeExplicit = p.modeExplicit,
        name = p.name,
        ty = substSelfInType(p.ty, pd.name),
        dflt = p.dflt,
        annotations = p.annotations,
        span = p.span
      )
    )
    spi = spi + 1
  }
  val sRet = match ret { case Some(r) -> Some(value = substSelfInType(r, pd.name)); case None -> None }
  val arity = 1 + sParams.count
  val pkg = u.pkgName
  val wrapperIrName = pkg + "." + pd.name + "." + methodName
  val innerIrName = memberIrName(ctx, pkg, pd.name + "." + methodName + ".__inner", arity)
  val sigParamTys: List[TypeExpr] = newList()
  sigParamTys.add(selfTypeRef(pd.name, pd.span))
  val sigParamNames: List[String] = newList()
  sigParamNames.add("self")
  val sigParamModes: List[ParamMode] = newList()
  sigParamModes.add(PMIn)
  val sigParamDefaults: List[Option[Expr]] = newList()
  val noSelfDefault: Option[Expr] = None
  sigParamDefaults.add(noSelfDefault)
  var i = 0
  while i < sParams.count {
    sigParamTys.add(sParams[i].ty)
    sigParamNames.add(sParams[i].name)
    sigParamModes.add(sParams[i].mode)
    sigParamDefaults.add(sParams[i].dflt)
    i = i + 1
  }
  val sig = NFuncSig(
    irName = wrapperIrName,
    pkg = pkg,
    paramNames = sigParamNames,
    paramTys = sigParamTys,
    paramModes = sigParamModes,
    paramDefaults = sigParamDefaults,
    retTy = sRet,
    isExternSym = false,
    isAsync = false
  )
  addSig(ctx.sigs, pkg + "." + methodName + "/" + arity.toString(), sig)
  addSig(ctx.sigs, methodName + "/" + arity.toString(), sig)
  // Also under the receiver's own type name, which a call on a concrete
  // receiver resolves first, so two protected types sharing a member name
  // (the specialisations of one value-generic type, #8149) each reach their
  // own member.
  addSig(ctx.sigs, pkg + "." + pd.name + "." + methodName + "/" + arity.toString(), sig)
  addSig(ctx.sigs, pd.name + "." + methodName + "/" + arity.toString(), sig)
  var shorter = requiredArgCount(sig)
  while shorter < arity {
    addSig(ctx.sigs, pkg + "." + methodName + "/" + shorter.toString(), sig)
    addSig(ctx.sigs, methodName + "/" + shorter.toString(), sig)
    addSig(ctx.sigs, pkg + "." + pd.name + "." + methodName + "/" + shorter.toString(), sig)
    addSig(ctx.sigs, pd.name + "." + methodName + "/" + shorter.toString(), sig)
    shorter = shorter + 1
  }
  // The wrapper's types are the member's resolved ones (`Self` is the protected type there).
  val member = protectedMemberTys(ctx, u, decl, methodName, sParams.count)
  val retTyN = tyToN(ctx, member.ret, "the result of '" + wrapperIrName + "'")
  val paramTysN: List[NType] = newList()
  val paramNamesN: List[String] = newList()
  var j = 0
  while j < sParams.count {
    // An `out`/`inout` parameter is a pointer, as in `lowerFunctionEnv`
    // (the inner function's own lowering): the wrapper forwards it, so the
    // inner function writes through the forwarded pointer under the lock.
    // That pointer may be a call-site temporary (an array element, D179),
    // stored to the caller's place after the call returns (#8184).  A `Unit`
    // one carries no address.
    val pty = tyToN(ctx, member.params[j], "parameter '" + sParams[j].name + "' of '" + wrapperIrName + "'")
    val byRef = isByRefMode(sParams[j].mode) and match pty { case NVoid -> false; case _ -> true }
    paramTysN.add(if byRef { NPtr(pointee = pty) } else { pty })
    paramNamesN.add(sParams[j].name)
    j = j + 1
  }
  fns.add(synthProtectedWrapper(ctx, ri, selfTy, wrapperIrName, innerIrName, paramNamesN, paramTysN, retTyN))
}

/// The parameter types (the receiver aside) and result of a member.
record NMemberTys {
  params: List[Tir.Ty]
  ret: Tir.Ty
}

/// The member `name` of `decl` with `arity` parameters (the receiver aside).
func requireMember(decl: in Tir.TTypeDecl, pkg: in String, name: in String, arity: in Int): Tir.TMemberDecl {
  match declaredMember(decl, name, arity) {
    case Some(m) -> m
    case None -> panic(
      "error[N0035]: internal: no typed declaration of the member '" + pkg + "." + decl.name + "." + name +
        "'"
    )
  }
}

func declaredMember(decl: in Tir.TTypeDecl, name: in String, arity: in Int): Option[Tir.TMemberDecl] {
  for m in decl.members {
    if m.name == name and m.params.count == arity {
      return Some(value = m)
    }
  }
  None
}

/// The types of a protected type's member: one its declaration writes, or one an `impl` gives it (#7457), whose
/// typed function takes the receiver first.  None for a prebuilt unit and the latter, whose synthesised declarations
/// spell resolved types.
func protectedMemberTys(
  ctx: in Ctx, u: in CodegenUnit, decl: in Tir.TTypeDecl, name: in String, arity: in Int
): NMemberTys {
  match declaredMember(decl, name, arity) {
    case Some(m) -> {
      val params: List[Tir.Ty] = newList()
      for p in m.params {
        params.add(p.ty)
      }
      return NMemberTys(params = params, ret = m.ret)
    }
    case None -> ()
  }
  if u.prebuilt {
    for im in u.ifaceImpls {
      val isTarget = match im.target { case Tir.TNamed(t, _) -> t.id == decl.sym.id; case _ -> false }
      if not isTarget {
        continue
      }
      match mapGet(ctx.ifaceDecls, im.iface) {
        case Some(iface) -> match implMemberTys(iface, im, name, arity) {
          case Some(sig) -> {
            val params: List[Tir.Ty] = newList()
            var i = 1
            while i < sig.params.count {
              params.add(sig.params[i])
              i = i + 1
            }
            return NMemberTys(params = params, ret = sig.ret)
          }
          case None -> ()
        }
        case None -> ()
      }
    }
    panic("error[N0035]: internal: no typed declaration of the member '" + decl.name + "." + name + "'")
  }
  if u.tir.count == 0 {
    panic("error[N0035]: internal: no typed declaration of the member '" + decl.name + "." + name + "'")
  }
  val names = u.tir[0].names
  for d in u.typedImpls {
    val isTarget = match d.target { case Tir.TNamed(t, _) -> t.id == decl.sym.id; case _ -> false }
    if not isTarget {
      continue
    }
    for id in d.members {
      val named = match mapGet(names, id.id) {
        case Some(key) -> match tirImplMemberName(key) { case Some(n) -> n == name; case None -> false }
        case None -> false
      }
      if not named {
        continue
      }
      for f in u.typedFuncs {
        if f.sym.id == id.id and f.params.count == arity + 1 {
          val params: List[Tir.Ty] = newList()
          var i = 1
          while i < f.params.count {
            params.add(f.params[i].local.ty)
            i = i + 1
          }
          return NMemberTys(params = params, ret = f.ret)
        }
      }
    }
  }
  panic("error[N0035]: internal: no typed declaration of the member '" + decl.name + "." + name + "'")
}

/// Hand-built wrapper body: GEP+load the mutex field, lock, call the
/// inner function (forwarding self and every param unchanged, an
/// `out`/`inout` parameter's pointer included — a plain forward, not a
/// borrow/ownership transfer, so no extra retain is needed), unlock, return.
func synthProtectedWrapper(
  ctx: in Ctx,
  ri: in NRecInfo,
  selfTy: in NType,
  wrapperIrName: in String,
  innerIrName: in String,
  paramNames: in List[String],
  paramTys: in List[NType],
  retTy: in NType,
): NFunc {
  val body: List[NInsn] = newList()
  body.add(NLabel(name = "entry"))
  val structTy = match selfTy { case NPtr(pointee) -> pointee; case _ -> panic("unreachable") }
  val mutexIdx = ri.fieldTys.count - 1
  val mutexFieldPtr = freshTmp(ctx)
  val idxArgs: List[NArg] = newList()
  idxArgs.add(NArg(ty = NI32, value = NLitInt(v = 0i64, ty = NI32)))
  idxArgs.add(NArg(ty = NI32, value = NLitInt(v = (arcHeaderSlots + mutexIdx).toLong(), ty = NI32)))
  body.add(NGEP(dest = mutexFieldPtr, ty = structTy, ptr = NLocal(name = "self"), indices = idxArgs))
  val mutexVal = freshTmp(ctx)
  body.add(NLoad(dest = mutexVal, ty = NPtr(pointee = NI8), ptr = NLocal(name = mutexFieldPtr)))
  body.add(
    NCallVoid(fn = NGlobal(name = "lyric_mutex_lock"), args = arg1(NPtr(pointee = NI8), NLocal(name = mutexVal)))
  )
  val callArgs: List[NArg] = newList()
  callArgs.add(NArg(ty = selfTy, value = NLocal(name = "self")))
  var i = 0
  while i < paramNames.count {
    callArgs.add(NArg(ty = paramTys[i], value = NLocal(name = paramNames[i])))
    i = i + 1
  }
  match retTy {
    case NVoid -> {
      body.add(NCallVoid(fn = NGlobal(name = innerIrName), args = callArgs))
      body.add(
        NCallVoid(fn = NGlobal(name = "lyric_mutex_unlock"), args = arg1(NPtr(pointee = NI8), NLocal(name = mutexVal)))
      )
      body.add(NRetVoid)
    }
    case rt -> {
      val resTmp = freshTmp(ctx)
      body.add(NCall(dest = resTmp, retTy = rt, fn = NGlobal(name = innerIrName), args = callArgs))
      body.add(
        NCallVoid(fn = NGlobal(name = "lyric_mutex_unlock"), args = arg1(NPtr(pointee = NI8), NLocal(name = mutexVal)))
      )
      body.add(NRet(ty = rt, value = NLocal(name = resTmp)))
    }
  }
  val params: List[NParam] = newList()
  params.add(NParam(name = "self", ty = selfTy))
  var pi = 0
  while pi < paramNames.count {
    params.add(NParam(name = paramNames[pi], ty = paramTys[pi]))
    pi = pi + 1
  }
  val attrs: List[String] = newList()
  NFunc(
    name = wrapperIrName,
    params = params,
    retTy = retTy,
    isPublic = false,
    isExtern = false,
    body = body,
    attributes = attrs
  )
}

// ─────────────────────────────────────────────────────────────────────────────
// §N3.2  Interface vtable dispatch.
//
// An interface value lowers to a heap-boxed fat pointer (uniform with the
// record/closure representation, since the IR layer has no by-value
// aggregate ABI): `__iface.<m>` = `{ i32 rc, i32 weak, i8* dtor, i8* obj, vtable* }`.
// The `obj` slot holds the (type-erased) implementing object; a per-interface
// dtor releases it, so standard ARC on the box gives Rule-8 semantics for
// free.  Each interface has a vtable struct of one `i8*` slot per method; each
// `impl I for R` emits a constant vtable of `bitcast`ed concrete-method
// pointers.  Dispatch loads the slot, bitcasts to the method's function type,
// and calls with `obj` as arg 0.  This diverges from the by-value fat pointer
// in 03-type-mapping.md / 04-arc-design.md Rule 8 — see the decision log.
// ─────────────────────────────────────────────────────────────────────────────
func mangleIfaceName(key: in String): String {
  Str.replace(key, ".", "_")
}

/// The record name an `impl` targets, when it is a plain (non-generic)
/// record reference; generic targets are deferred (N3.2 first slice).
pub func implTargetRecordName(target: in TypeExpr): Option[String] {
  match target.kind {
    case TRef(path) -> Some(value = lastSeg(path))
    case TParen(inner) -> implTargetRecordName(inner)
    case _ -> None
  }
}

func implIfaceName(iface: in ConstraintRef): String {
  lastSeg(iface.head)
}

/// The synthetic, collision-free name of an impl method: qualified by both
/// the target record and the interface so `impl A for R` and `impl B for R`
/// (or a record method of the same name) never share an IR symbol.
func implMethodName(recordName: in String, ifaceName: in String, methodName: in String): String {
  recordName + "." + ifaceName + "." + methodName
}

/// An interface or impl method may write its receiver as an explicit first
/// parameter (`func area(self: in Self, ...)`); the receiver is supplied
/// separately here, so that parameter is dropped.
func withoutExplicitSelf(params: in List[Param]): List[Param] {
  if params.count > 0 and params[0].name == "self" {
    val rest: List[Param] = newList()
    var i = 1
    while i < params.count {
      rest.add(params[i])
      i = i + 1
    }
    return rest
  }
  params
}

/// Rewrite an `impl I for R` method into a self-receiving package function:
/// prepend `self: in R` (impl methods parse without an injected receiver —
/// the body's `self` keyword lowers to `loadLocal("self")`), substitute any
/// `Self` in the remaining signature, and give it the collision-free name.
func implMethodToFn(recordName: in String, ifaceName: in String, fn: in FunctionDecl): FunctionDecl {
  val ownParams = withoutExplicitSelf(fn.params)
  val newParams: List[Param] = newList()
  newParams.add(
    Param(
      mode = PMIn,
      modeExplicit = false,
      name = "self",
      ty = selfTypeRef(recordName, fn.span),
      dflt = None,
      annotations = newList(),
      span = fn.span
    )
  )
  var i = 0
  while i < ownParams.count {
    val p = ownParams[i]
    newParams.add(
      Param(
        mode = p.mode,
        modeExplicit = p.modeExplicit,
        name = p.name,
        ty = substSelfInType(p.ty, recordName),
        dflt = p.dflt,
        annotations = p.annotations,
        span = p.span
      )
    )
    i = i + 1
  }
  var newRet: Option[TypeExpr] = None
  match fn.ret {
    case Some(r) -> {
      newRet = Some(value = substSelfInType(r, recordName))
    }
    case None -> {
    }
  }
  FunctionDecl(
    docComments = fn.docComments,
    annotations = fn.annotations,
    visibility = fn.visibility,
    isAsync = fn.isAsync,
    name = implMethodName(recordName, ifaceName, fn.name),
    generics = fn.generics,
    params = newParams,
    ret = newRet,
    whereClause = fn.whereClause,
    contracts = fn.contracts,
    body = fn.body,
    span = fn.span
  )
}

/// Collect an `impl` block's methods as self-receiving functions (mirrors
/// `collectRecordMethods`).  Generic impls / generic methods and impls for
/// non-record targets are skipped here and rejected at use.
pub func collectImplMethods(pkgName: in String, decl: in ImplDecl, fns: in List[FunctionDecl]): Unit {
  match decl.generics {
    case Some(_) -> {
      return
    }
    case None -> {
    }
  }
  val recordName = match implTargetRecordName(decl.target) { case Some(n) -> n; case None -> { return } }
  val ifaceName = implIfaceName(decl.iface)
  var i = 0
  while i < decl.members.count {
    match decl.members[i] {
      case IMplFunc(fn) -> {
        match fn.generics {
          case Some(_) -> {
          }
          case None -> {
            fns.add(implMethodToFn(recordName, ifaceName, fn))
          }
        }
      }
      case IMplAssoc(_) -> {
      }
    }
    i = i + 1
  }
}

/// The vtable struct type for an interface: `{ i8*, i8*, ... }`, one erased
/// function-pointer slot per method.
func ifaceVtStructType(ii: in NIfaceInfo): NType {
  val fields: List[NType] = newList()
  var i = 0
  while i < ii.methodNames.count + ii.genericSlots.count {
    fields.add(NPtr(pointee = NI8))
    i = i + 1
  }
  NStruct(name = ii.vtName, fields = fields)
}

/// GEP field indices into the interface box struct
/// `{ i32 rc, i32 weak, i8* dtor, i8* obj, vtable* }` (fields 0-2 are the shared
/// ARC header, so only the obj/vtable slots need names here).
val ifaceBoxObjSlot: Long = 3i64

val ifaceBoxVtblSlot: Long = 4i64

/// The heap-boxed fat-pointer type for an interface value:
/// `{ i32 rc, i32 weak, i8* dtor, i8* obj, vtable* }`.
func ifaceBoxStructType(ii: in NIfaceInfo): NType {
  val fields: List[NType] = newList()
  addArcHeader(fields)
  fields.add(NPtr(pointee = NI8))
  fields.add(NPtr(pointee = ifaceVtStructType(ii)))
  NStruct(name = ii.irName, fields = fields)
}

func ifaceBoxPtrType(ii: in NIfaceInfo): NType {
  NPtr(pointee = ifaceBoxStructType(ii))
}

/// Whether some `impl` makes the record with IR name `recordIr` an interface (a vtable was registered for it).
func recImplementsInterface(ctx: in Ctx, recordIr: in String): Bool {
  val prefix = recordIr + "|"
  for k in mapKeys(ctx.ifaceVtables) {
    if k.startsWith(prefix) {
      return true
    }
  }
  false
}

func ifaceVtableGlobalName(recordIr: in String, ii: in NIfaceInfo): String {
  "ifacevt_" + mangleIfaceName(recordIr) + "_" + mangleIfaceName(ii.key)
}

func ifaceBoxDtorName(ii: in NIfaceInfo): String {
  ii.irName + ".dtor"
}

func registerIfaceInfo(ctx: in Ctx, pkg: in String, name: in String, info: in NIfaceInfo): Unit {
  val qualified = pkg + "." + name
  if ctx.ifaceInfos.containsKey(qualified) {
    ctx.ifaceInfos.remove(qualified)
  }
  ctx.ifaceInfos.add(qualified, info)
  // #4900: `typeToN`'s `TRef` case joins a single-segment type path to
  // itself (`modulePathJoin` of one segment is that segment), so the bare
  // name below is not a mere fallback — it is the ONLY key consulted for
  // the overwhelmingly common unqualified interface reference (`x: in
  // Shape`, not `x: in Pkg.Shape`).  Silently letting a second same-bare-
  // name interface from a different package overwrite it (now reachable
  // via a multi-package `--target native` build, `compileProjectToNativeWithFlags`
  // fully lowers every own package, #6809) would route calls through the
  // wrong vtable with no diagnostic.  Fail loudly at registration instead.
  match mapGet(ctx.ifaceBareNameOwners, name) {
    case Some(owner) -> {
      if owner != qualified {
        panic(
          "Lyric.LlvmCodegen: ambiguous interface name '" + name + "' for --target native — both '" + owner + "' and '" +
            qualified +
            "' are interfaces in scope for this build, and an unqualified reference to '" +
            name +
            "' cannot tell them apart (#4900); rename one of them"
        )
      }
    }
    case None -> {
      ctx.ifaceBareNameOwners.add(name, qualified)
    }
  }
  // Bare and box-struct-name keys are refreshed on every call so phase B's
  // full method signatures replace phase A's names-only placeholder.
  if ctx.ifaceInfos.containsKey(name) {
    ctx.ifaceInfos.remove(name)
  }
  ctx.ifaceInfos.add(name, info)
  if ctx.ifaceInfos.containsKey(info.irName) {
    ctx.ifaceInfos.remove(info.irName)
  }
  ctx.ifaceInfos.add(info.irName, info)
}

func ifaceMethodSlot(ii: in NIfaceInfo, name: in String): Int {
  var i = 0
  while i < ii.methodNames.count {
    if ii.methodNames[i] == name {
      return i
    }
    i = i + 1
  }
  -1
}

/// Synthesise the box destructor: release the erased `obj` (slot 2).  The
/// runtime frees the box itself once its refcount reaches zero.
func synthIfaceBoxDtor(ctx: in Ctx, ii: in NIfaceInfo): NFunc {
  val body: List[NInsn] = newList()
  body.add(NLabel(name = "entry"))
  val boxTy = ifaceBoxPtrType(ii)
  val structTy = ifaceBoxStructType(ii)
  body.add(NBitcast(dest = "obj", fromTy = NPtr(pointee = NI8), value = NLocal(name = "raw"), toTy = boxTy))
  val objSlot = freshTmp(ctx)
  val idxArgs: List[NArg] = newList()
  idxArgs.add(NArg(ty = NI32, value = NLitInt(v = 0i64, ty = NI32)))
  idxArgs.add(NArg(ty = NI32, value = NLitInt(v = ifaceBoxObjSlot, ty = NI32)))
  body.add(NGEP(dest = objSlot, ty = structTy, ptr = NLocal(name = "obj"), indices = idxArgs))
  val objVal = freshTmp(ctx)
  body.add(NLoad(dest = objVal, ty = NPtr(pointee = NI8), ptr = NLocal(name = objSlot)))
  body.add(NCallVoid(fn = NGlobal(name = "lyric_release"), args = arg1(NPtr(pointee = NI8), NLocal(name = objVal))))
  body.add(NRetVoid)
  val params: List[NParam] = newList()
  params.add(NParam(name = "raw", ty = NPtr(pointee = NI8)))
  NFunc(
    name = ifaceBoxDtorName(ii),
    params = params,
    retTy = NVoid,
    isPublic = false,
    isExtern = false,
    body = body,
    attributes = newList()
  )
}

/// The ordered subset of `idecl.members` that the native backend's vtable
/// layout covers: non-generic `IMSig` signatures and default methods
/// (`IMFunc`), with any explicit `self` parameter dropped, skipping any
/// method with its own generics (MVAR is unbuildable, docs/43 Q-GEN-002).
/// `registerInterfaceNames` (phase A, method-name list) and
/// `registerInterfaceTypes` (phase B, param/return types + vtable field
/// count) both derive from this SAME filtered, in-order list — the vtable
/// slot at index `i` in phase A's `methodNames` must be the same method as
/// index `i` in phase B's `methodParamTys`/`methodRetTys`, so any drift
/// between the two filters would silently misalign a slot.
func nonGenericVtableSigs(idecl: in InterfaceDecl): List[FunctionSig] {
  val sigs: List[FunctionSig] = newList()
  var mi = 0
  while mi < idecl.members.count {
    match idecl.members[mi] {
      case IMSig(sig) -> {
        match sig.generics {
          case Some(_) -> {
          }
          case None -> {
            sigs.add(sig.copy(params = withoutExplicitSelf(sig.params)))
          }
        }
      }
      // A default method takes a slot too: `Lyric.ImplDefaults` copies its
      // body into every impl that does not override it, so each impl's
      // vtable has a method to point the slot at.
      case IMFunc(fn) -> {
        match fn.generics {
          case Some(_) -> {
          }
          case None -> {
            sigs.add(
              FunctionSig(
                docComments = fn.docComments,
                isAsync = fn.isAsync,
                name = fn.name,
                generics = None,
                params = withoutExplicitSelf(fn.params),
                ret = fn.ret,
                whereClause = None,
                contracts = fn.contracts,
                span = fn.span,
                annotations = fn.annotations
              )
            )
          }
        }
      }
      case _ -> {
      }
    }
    mi = mi + 1
  }
  sigs
}

/// Record which parameters (receiver aside) and whether the result of the interface method `iface.name` that has type
/// parameters of its own are a bare `Self` (#9551): its vtable slots have no layout row to say so.  `ifaceSelfFacts` is
/// keyed `<interface>.<method>`.
func noteGenericMethodSelf(
  ctx: in Ctx,
  iface: in String,
  name: in String,
  generics: in Option[GenericParams],
  params: in List[Param],
  ret: in Option[TypeExpr],
): Unit {
  if not isSome(generics) {
    return
  }
  val ps: List[Bool] = newList()
  var any = false
  for prm in withoutExplicitSelf(params) {
    val isSelf = isBareSelfTypeExpr(prm.ty)
    if isSelf {
      any = true
    }
    ps.add(isSelf)
  }
  val retSelf = match ret { case Some(r) -> isBareSelfTypeExpr(r); case None -> false }
  if any or retSelf {
    ctx.ifaceSelfFacts.add(iface + "." + name, LlvmTir.TirSelfFacts(params = ps, ret = retSelf))
  }
}

/// The vtable slots for the methods with type parameters of their own that the program calls through an interface
/// (N0007): one per distinct `(method, closed type arguments)` row of `Tir.Mono`'s table, in the table's order,
/// keyed by the interface.  A generic interface instance keeps none (its generic methods stay refused).
func collectGenericIfaceSlots(ctx: in Ctx, units: in List[CodegenUnit]): Unit {
  for u in units {
    for idecl in u.interfaces {
      match idecl.generics {
        case Some(_) -> ()
        case None -> {
          for mem in idecl.members {
            match mem {
              case IMSig(sg) -> noteGenericMethodSelf(ctx, u.pkgName + "." + idecl.name, sg.name, sg.generics, sg.params, sg.ret)
              case IMFunc(fn) -> noteGenericMethodSelf(ctx, u.pkgName + "." + idecl.name, fn.name, fn.generics, fn.params, fn.ret)
              case _ -> ()
            }
          }
        }
      }
    }
  }
  for u in units {
    if u.tir.count > 1 and u.tir[1].implMethodInsts.count > 0 {
      val inst = u.tir[1]
      for r in inst.implMethodInsts {
        match mapGet(inst.names, r.iface.id) {
          case None -> ()
          case Some(ik) -> match mapGet(inst.names, r.method.id) {
            case None -> ()
            case Some(mk) -> if not Str.contains(ik, "[") {
              val ifaceKey = Str.replace(ik, "::", ".")
              val bare = match Str.indexOf(mk, "(") { case Some(o) -> Str.substring(mk, 0, o); case None -> mk }
              val mname = match Str.lastIndexOf(bare, "::") { case Some(i) -> Str.substring(bare, i + 2); case None -> bare }
              val slot = LlvmTir.tirGenericSlotKey(mname, r.typeArgs)
              val have: List[String] = match mapGet(ctx.genericIfaceSlots, ifaceKey) {
                case Some(l) -> l
                case None -> {
                  val fresh: List[String] = newList()
                  ctx.genericIfaceSlots.add(ifaceKey, fresh)
                  fresh
                }
              }
              var seen = false
              for h in have {
                if h == slot {
                  seen = true
                }
              }
              if not seen {
                have.add(slot)
              }
            }
          }
        }
      }
      return
    }
  }
}

/// Register interface box + vtable NAMES and method-name lists (phase A).
/// Runs BEFORE records are registered so a record with an interface-typed
/// field resolves the interface to its box type during layout (#4917), and
/// before phase B so an interface-typed method parameter resolves there.
func registerInterfaceNames(ctx: in Ctx, units: in List[CodegenUnit]): Unit {
  collectGenericIfaceSlots(ctx, units)
  var ua = 0
  while ua < units.count {
    val u = units[ua]
    var ii = 0
    while ii < u.interfaces.count {
      val idecl = u.interfaces[ii]
      match idecl.generics {
        case Some(_) -> {
          registerGenericIface(ctx, u.pkgName, idecl)
        }
        case None -> {
          val qualified = u.pkgName + "." + idecl.name
          val mangled = mangleIfaceName(qualified)
          val sigs = nonGenericVtableSigs(idecl)
          val mnames: List[String] = newList()
          val mretSelf: List[Bool] = newList()
          val mparamSelf: List[List[Bool]] = newList()
          var mi = 0
          while mi < sigs.count {
            val sig = sigs[mi]
            mnames.add(sig.name)
            // #7618: record whether each parameter is a bare `Self` —
            // `lowerIfaceDispatch` consults this explicitly, never the
            // erased `i8*` shape, to decide whether to unbox an argument
            // (a real `NativePtr[Byte]` parameter erases identically).
            val paramSelf: List[Bool] = newList()
            var pi = 0
            while pi < sig.params.count {
              paramSelf.add(isBareSelfTypeExpr(sig.params[pi].ty))
              pi = pi + 1
            }
            mparamSelf.add(paramSelf)
            var retIsSelf = false
            match sig.ret {
              case Some(r) -> {
                retIsSelf = isBareSelfTypeExpr(r)
              }
              case None -> {
              }
            }
            mretSelf.add(retIsSelf)
            mi = mi + 1
          }
          val mparamNames: List[List[String]] = newList()
          val mparamDefaults: List[List[Option[Expr]]] = newList()
          for sg in sigs {
            mparamNames.add(paramNamesOf(sg.params))
            mparamDefaults.add(paramDefaultsOf(sg.params))
          }
          val info = NIfaceInfo(
            key = qualified,
            irName = "__iface." + mangled,
            vtName = "__ifacevt." + mangled,
            methodNames = mnames,
            methodParamTys = newList(),
            methodRetTys = newList(),
            methodAsyncElem = newList(),
            methodRetIsSelf = mretSelf,
            methodParamIsSelf = mparamSelf,
            methodParamByRef = newList(),
            methodParamSelfByRef = newList(),
            methodParamNames = mparamNames,
            methodParamDefaults = mparamDefaults,
            genericSlots = match mapGet(ctx.genericIfaceSlots, qualified) {
              case Some(l) -> l
              case None -> newList()
            }
          )
          registerIfaceInfo(ctx, u.pkgName, idecl.name, info)
        }
      }
      ii = ii + 1
    }
    ua = ua + 1
  }
}

/// The type of a parameter or result of an interface method: the resolved one, except where `Self` is written.
/// The vtable slot erases a bare `Self`, and the resolved type no longer says which occurrences were `Self`.
func ifaceSigNType(ctx: in Ctx, written: in TypeExpr, resolved: in Tir.Ty, what: in String): NType {
  if mentionsSelfType(written) {
    typeToN(ctx, written)
  } else {
    tyToN(ctx, resolved, "the signature of '" + what + "'")
  }
}

func mentionsSelfType(te: in TypeExpr): Bool {
  match te.kind {
    case TSelf -> true
    case TParen(inner) -> mentionsSelfType(inner)
    case TRef(_) -> false
    case TGenericApp(_, args) -> {
      for a in args {
        match a {
          case TAType(t) -> if mentionsSelfType(t) { return true }
          case TAValue(_) -> ()
        }
      }
      false
    }
    case TArray(_, e) -> mentionsSelfType(e)
    case TSlice(e) -> mentionsSelfType(e)
    case TNullable(e) -> mentionsSelfType(e)
    case TTuple(es) -> {
      for t in es {
        if mentionsSelfType(t) {
          return true
        }
      }
      false
    }
    case TFunction(ps, r) -> {
      for t in ps {
        if mentionsSelfType(t) {
          return true
        }
      }
      mentionsSelfType(r)
    }
    case _ -> false
  }
}

/// Fill interface method signatures and emit the vtable/box type definitions
/// and box destructors (phase B).  Runs AFTER records are registered so a
/// method parameter/return type that references a record resolves.
func registerInterfaceTypes(
  ctx: in Ctx, units: in List[CodegenUnit], types: in List[NTypeDefn], fns: in List[NFunc]
): Unit {
  var ub = 0
  while ub < units.count {
    val u = units[ub]
    val decls = unitTypeDecls(u)
    var ii = 0
    while ii < u.interfaces.count {
      val idecl = u.interfaces[ii]
      match idecl.generics {
        case Some(_) -> {
        }
        case None -> {
          val qualified = u.pkgName + "." + idecl.name
          val pre = match mapGet(ctx.ifaceInfos, qualified) {
            case Some(x) -> x
            case None -> panic("Lyric.LlvmCodegen: interface '" + qualified + "' lost between registration phases")
          }
          val pTys: List[List[NType]] = newList()
          val pByRef: List[List[Bool]] = newList()
          val pSelfByRef: List[List[Bool]] = newList()
          val rTys: List[NType] = newList()
          val asyncElems: List[Option[NType]] = newList()
          val sigs = nonGenericVtableSigs(idecl)
          val decl = requireDecl(decls, u.pkgName, idecl.name)
          var mi = 0
          while mi < sigs.count {
            val sig = sigs[mi]
            val member = requireMember(decl, u.pkgName, sig.name, sig.params.count)
            val ps: List[NType] = newList()
            val byRef: List[Bool] = newList()
            val selfByRef: List[Bool] = newList()
            var pi = 0
            while pi < sig.params.count {
              val pty = ifaceSigNType(ctx, sig.params[pi].ty, member.params[pi].ty, qualified + "." + sig.name)
              val modeByRef = isByRefMode(sig.params[pi].mode) and match pty { case NVoid -> false; case _ -> true }
              val isSelf = pre.methodParamIsSelf[mi][pi]
              val isRef = modeByRef and not isSelf
              ps.add(if isRef { NPtr(pointee = pty) } else { pty })
              byRef.add(isRef)
              selfByRef.add(modeByRef and isSelf)
              pi = pi + 1
            }
            pTys.add(ps)
            pByRef.add(byRef)
            pSelfByRef.add(selfByRef)
            val retTy = match sig.ret {
              case Some(r) -> ifaceSigNType(ctx, r, member.ret, qualified + "." + sig.name)
              case None -> NVoid
            }
            if sig.isAsync {
              rTys.add(NPtr(pointee = NI8))
              asyncElems.add(Some(value = retTy))
            } else {
              rTys.add(retTy)
              asyncElems.add(None)
            }
            mi = mi + 1
          }
          val info = NIfaceInfo(
            key = pre.key,
            irName = pre.irName,
            vtName = pre.vtName,
            methodNames = pre.methodNames,
            methodParamTys = pTys,
            methodRetTys = rTys,
            methodAsyncElem = asyncElems,
            methodRetIsSelf = pre.methodRetIsSelf,
            methodParamIsSelf = pre.methodParamIsSelf,
            methodParamByRef = pByRef,
            methodParamSelfByRef = pSelfByRef,
            methodParamNames = pre.methodParamNames,
            methodParamDefaults = pre.methodParamDefaults,
            genericSlots = pre.genericSlots
          )
          registerIfaceInfo(ctx, u.pkgName, idecl.name, info)
          val vtFields: List[NType] = newList()
          var vf = 0
          while vf < info.methodNames.count + info.genericSlots.count {
            vtFields.add(NPtr(pointee = NI8))
            vf = vf + 1
          }
          types.add(NTypeDefn(name = info.vtName, fields = vtFields))
          val boxFields: List[NType] = newList()
          addArcHeader(boxFields)
          boxFields.add(NPtr(pointee = NI8))
          boxFields.add(NPtr(pointee = ifaceVtStructType(info)))
          types.add(NTypeDefn(name = info.irName, fields = boxFields))
          fns.add(synthIfaceBoxDtor(ctx, info))
        }
      }
      ii = ii + 1
    }
    ub = ub + 1
  }
}

/// Build the `{ i8* bitcast(...), ... }` constant initialiser for one
/// `impl I for R` vtable.  Each slot bitcasts the concrete impl method
/// (whose real first parameter is `R*`) to a raw `i8*`.
func ifaceVtableInitStr(
  ctx: in Ctx,
  pkg: in String,
  recordName: in String,
  selfPtrTy: in NType,
  ifaceName: in String,
  ii: in NIfaceInfo,
): String {
  var acc = "{ "
  var i = 0
  while i < ii.methodNames.count {
    if i > 0 {
      acc = acc + ", "
    }
    // #7457: an impl for a protected type has its methods moved into the
    // type as entries by the contract elaborator, so the slot points at the
    // entry's lock wrapper (`<Type>.<method>`), not an impl-method symbol.
    val arity = ii.methodParamTys[i].count + 1
    // The wrapper's name carries no arity, and it is not registered until the
    // protected type is lowered, which can be after this vtable.
    val implIr = if ctx.protectedRecNames.containsKey(pkg + "." + recordName) {
      pkg + "." + recordName + "." + ii.methodNames[i]
    } else {
      memberIrName(ctx, pkg, implMethodName(recordName, ifaceName, ii.methodNames[i]), arity)
    }
    val fnParams: List[NType] = newList()
    fnParams.add(selfPtrTy)
    var pi = 0
    while pi < ii.methodParamTys[i].count {
      fnParams.add(ii.methodParamTys[i][pi])
      pi = pi + 1
    }
    val fnTyStr = nTypeToIrString(NFnPtr(params = fnParams, ret = ii.methodRetTys[i]))
    acc = acc + "i8* bitcast (" + fnTyStr + " @" + quoteIrIdent(implIr) + " to i8*)"
    i = i + 1
  }
  acc + " }"
}

/// The thunk of one generic slot of a by-value implementer (N0007): it takes the interface value's box as the erased
/// `self`, reads the record out of it and calls the instance `target` with the record and the remaining arguments.
func genericByValueThunk(
  ctx: in Ctx,
  thunkName: in String,
  target: in String,
  instParams: in List[NParam],
  retTy: in NType,
  ri: in NRecInfo,
  selfParams: in List[Bool],
  retIsSelf: in Bool,
): NFunc {
  val recTy = recPtrType(ri)
  val boxTy = byValueBoxType(ctx, recTy)
  val boxStructTy = match boxTy { case NPtr(pointee) -> pointee; case _ -> panic("unreachable") }
  val i8p = NPtr(pointee = NI8)
  val body: List[NInsn] = newList()
  body.add(NLabel(name = "entry"))
  val params: List[NParam] = newList()
  params.add(NParam(name = "self", ty = i8p))
  val args: List[NArg] = newList()
  args.add(NArg(ty = recTy, value = loadFromByValueBox(ctx, body, NLocal(name = "self"), boxTy, boxStructTy, recTy)))
  var pi = 1
  while pi < instParams.count {
    val pname = "a" + toString(pi)
    val isSelf = pi - 1 < selfParams.count and selfParams[pi - 1]
    if isSelf {
      params.add(NParam(name = pname, ty = i8p))
      args.add(NArg(ty = recTy, value = loadFromByValueBox(ctx, body, NLocal(name = pname), boxTy, boxStructTy, recTy)))
    } else {
      params.add(NParam(name = pname, ty = instParams[pi].ty))
      args.add(NArg(ty = instParams[pi].ty, value = NLocal(name = pname)))
    }
    pi = pi + 1
  }
  val thunkRetTy = if retIsSelf { i8p } else { retTy }
  match retTy {
    case NVoid -> {
      body.add(NCallVoid(fn = NGlobal(name = target), args = args))
      body.add(NRetVoid)
    }
    case _ -> {
      val r = freshTmp(ctx)
      body.add(NCall(dest = r, retTy = retTy, fn = NGlobal(name = target), args = args))
      if retIsSelf {
        val held = boxByValue(ctx, body, NVal(ty = recTy, value = NLocal(name = r)))
        val raw = freshTmp(ctx)
        body.add(NBitcast(dest = raw, fromTy = held.ty, value = held.value, toTy = i8p))
        body.add(NRet(ty = i8p, value = NLocal(name = raw)))
      } else {
        body.add(NRet(ty = retTy, value = NLocal(name = r)))
      }
    }
  }
  NFunc(
    name = thunkName,
    params = params,
    retTy = thunkRetTy,
    isPublic = false,
    isExtern = false,
    body = body,
    attributes = newList()
  )
}

/// The vtable of a by-value implementer `R` (#8010): an interface value holds
/// it in a `__box<R>`, so each slot is a thunk taking the box as its erased
/// `self`.  The thunk reads the record out of the box, does the same for each
/// `Self` parameter, calls the impl method with the values, and boxes a
/// `Self` result, which the caller owns.
func byValueVtableInitStr(
  ctx: in Ctx, implIrs: in List[String], ri: in NRecInfo, ii: in NIfaceInfo, fns: in List[NFunc]
): String {
  val recTy = recPtrType(ri)
  val boxTy = byValueBoxType(ctx, recTy)
  val boxStructTy = match boxTy { case NPtr(pointee) -> pointee; case _ -> panic("unreachable") }
  val i8p = NPtr(pointee = NI8)
  var acc = "{ "
  var i = 0
  while i < ii.methodNames.count {
    if i > 0 {
      acc = acc + ", "
    }
    val implIr = implIrs[i]
    val thunkName = implIr + ".vthunk"
    val body: List[NInsn] = newList()
    body.add(NLabel(name = "entry"))
    val params: List[NParam] = newList()
    params.add(NParam(name = "self", ty = i8p))
    val implArgs: List[NArg] = newList()
    implArgs.add(
      NArg(ty = recTy, value = loadFromByValueBox(ctx, body, NLocal(name = "self"), boxTy, boxStructTy, recTy))
    )
    val implParamTys: List[NType] = newList()
    implParamTys.add(recTy)
    val thunkParamTys: List[NType] = newList()
    thunkParamTys.add(i8p)
    // An `out`/`inout` `Self` parameter arrives as a pointer to a cell holding
    // the interface value's box (#8252).  The thunk reads the record into a
    // local the impl method writes, then boxes the local into a fresh box
    // (the old one may be shared with another interface value), stores it in
    // the cell and releases the box the cell owned.
    val cellParams: List[String] = newList()
    val cellLocals: List[String] = newList()
    var pi = 0
    while pi < ii.methodParamTys[i].count {
      val pty = ii.methodParamTys[i][pi]
      val pname = "a" + toString(pi)
      params.add(NParam(name = pname, ty = pty))
      thunkParamTys.add(pty)
      if ii.methodParamSelfByRef[i][pi] {
        val cellPtr = freshTmp(ctx)
        body.add(NBitcast(dest = cellPtr, fromTy = i8p, value = NLocal(name = pname), toTy = NPtr(pointee = i8p)))
        val oldBox = freshTmp(ctx)
        body.add(NLoad(dest = oldBox, ty = i8p, ptr = NLocal(name = cellPtr)))
        val local = "selfcell." + freshTmp(ctx)
        body.add(NAlloca(dest = local, ty = recTy))
        body.add(
          NStore(
            ty = recTy,
            value = loadFromByValueBox(ctx, body, NLocal(name = oldBox), boxTy, boxStructTy, recTy),
            ptr = NLocal(name = local)
          )
        )
        implArgs.add(NArg(ty = NPtr(pointee = recTy), value = NLocal(name = local)))
        implParamTys.add(NPtr(pointee = recTy))
        cellParams.add(cellPtr)
        cellLocals.add(local)
      } else if ii.methodParamIsSelf[i][pi] {
        implArgs.add(NArg(ty = recTy, value = loadFromByValueBox(ctx, body, NLocal(name = pname), boxTy, boxStructTy, recTy)))
        implParamTys.add(recTy)
      } else {
        implArgs.add(NArg(ty = pty, value = NLocal(name = pname)))
        implParamTys.add(pty)
      }
      pi = pi + 1
    }
    val retTy = ii.methodRetTys[i]
    val retIsSelf = ii.methodRetIsSelf[i]
    val implRetTy = if retIsSelf { recTy } else { retTy }
    val writeBack: List[NInsn] = newList()
    var wi = 0
    while wi < cellParams.count {
      val written = freshTmp(ctx)
      writeBack.add(NLoad(dest = written, ty = recTy, ptr = NLocal(name = cellLocals[wi])))
      val newBox = boxByValue(ctx, writeBack, NVal(ty = recTy, value = NLocal(name = written)))
      val newRaw = freshTmp(ctx)
      writeBack.add(NBitcast(dest = newRaw, fromTy = newBox.ty, value = newBox.value, toTy = i8p))
      val oldAgain = freshTmp(ctx)
      writeBack.add(NLoad(dest = oldAgain, ty = i8p, ptr = NLocal(name = cellParams[wi])))
      writeBack.add(NStore(ty = i8p, value = NLocal(name = newRaw), ptr = NLocal(name = cellParams[wi])))
      writeBack.add(NCallVoid(fn = NGlobal(name = "lyric_release"), args = arg1(i8p, NLocal(name = oldAgain))))
      wi = wi + 1
    }
    match implRetTy {
      case NVoid -> {
        body.add(NCallVoid(fn = NGlobal(name = implIr), args = implArgs))
        for w in writeBack {
          body.add(w)
        }
        body.add(NRetVoid)
      }
      case _ -> {
        val r = freshTmp(ctx)
        body.add(NCall(dest = r, retTy = implRetTy, fn = NGlobal(name = implIr), args = implArgs))
        for w in writeBack {
          body.add(w)
        }
        if retIsSelf {
          val held = boxByValue(ctx, body, NVal(ty = recTy, value = NLocal(name = r)))
          val raw = freshTmp(ctx)
          body.add(NBitcast(dest = raw, fromTy = held.ty, value = held.value, toTy = i8p))
          body.add(NRet(ty = retTy, value = NLocal(name = raw)))
        } else {
          body.add(NRet(ty = retTy, value = NLocal(name = r)))
        }
      }
    }
    fns.add(
      NFunc(
        name = thunkName,
        params = params,
        retTy = retTy,
        isPublic = false,
        isExtern = false,
        body = body,
        attributes = newList()
      )
    )
    val fnTyStr = nTypeToIrString(NFnPtr(params = thunkParamTys, ret = retTy))
    acc = acc + "i8* bitcast (" + fnTyStr + " @" + quoteIrIdent(thunkName) + " to i8*)"
    i = i + 1
  }
  acc + " }"
}

// The record a `__box<R>` at `raw` holds, read into a value.
func loadFromByValueBox(
  ctx: in Ctx,
  body: in List[NInsn],
  raw: in NValue,
  boxTy: in NType,
  boxStructTy: in NType,
  recTy: in NType,
): NValue {
  val b = freshTmp(ctx)
  body.add(NBitcast(dest = b, fromTy = NPtr(pointee = NI8), value = raw, toTy = boxTy))
  val payload = freshTmp(ctx)
  val gArgs: List[NArg] = newList()
  gArgs.add(NArg(ty = NI32, value = NLitInt(v = 0i64, ty = NI32)))
  gArgs.add(NArg(ty = NI32, value = NLitInt(v = arcHeaderSlots.toLong(), ty = NI32)))
  body.add(NGEP(dest = payload, ty = boxStructTy, ptr = NLocal(name = b), indices = gArgs))
  val v = freshTmp(ctx)
  body.add(NLoad(dest = v, ty = recTy, ptr = NLocal(name = payload)))
  NLocal(name = v)
}

func nonGenericImplIrs(
  ctx: in Ctx, pkg: in String, recordName: in String, ifaceName: in String, ii: in NIfaceInfo
): List[String] {
  val names: List[String] = newList()
  var i = 0
  while i < ii.methodNames.count {
    names.add(
      memberIrName(ctx, pkg, implMethodName(recordName, ifaceName, ii.methodNames[i]), ii.methodParamTys[i].count + 1)
    )
    i = i + 1
  }
  names
}

/// The symbol of the member `name` (`Record.iface.method`) of `pkg` that takes `arity` parameters, as
/// `buildSigs` named it.
func memberIrName(ctx: in Ctx, pkg: in String, name: in String, arity: in Int): String {
  match mapGet(ctx.sigs, pkg + "." + name + "/" + arity.toString()) {
    case Some(s) -> s.irName
    // Without a signature the name is missing its arity: a separately built object would name a symbol no other
    // object defines, and fail only at link time.
    case None -> if ctx.stableNames {
      panic("N0007: native codegen failed: no signature for the member " + pkg + "." + name + "/" + arity.toString())
    } else {
      pkg + "." + name
    }
  }
}

/// The vtable global of the instance `rir` for `info` over the IR names of the impl's members, once; its name.
func emitGenericImplVtable(
  ctx: in Ctx,
  rir: in String,
  info: in NIfaceInfo,
  recOpt: in Option[NRecInfo],
  selfTy: in NType,
  implIrs: in List[String],
): String {
  val vtName = ifaceVtableGlobalName(rir, info)
  if not ctx.ifaceVtables.containsKey(rir + "|" + info.key) {
    val byValueRec = match recOpt { case Some(ri) -> if ri.byValue { Some(value = ri) } else { None }; case None -> None }
    val initStr = match byValueRec {
      case Some(bri) -> byValueVtableInitStr(ctx, implIrs, bri, info, ctx.moduleFns)
      case None -> {
        var acc = "{ "
        var k = 0
        while k < info.methodNames.count {
          if k > 0 {
            acc = acc + ", "
          }
          val fnParams: List[NType] = newList()
          fnParams.add(selfTy)
          for pty in info.methodParamTys[k] {
            fnParams.add(pty)
          }
          acc = acc + "i8* bitcast (" + nTypeToIrString(NFnPtr(params = fnParams, ret = info.methodRetTys[k])) + " @" +
            quoteIrIdent(implIrs[k]) +
            " to i8*)"
          k = k + 1
        }
        acc + " }"
      }
    }
    ctx.globals.add(
      NGlobalDef(
        name = vtName,
        linkage = "internal constant",
        tyStr = nTypeToIrString(ifaceVtStructType(info)),
        initStr = initStr,
        align = 8
      )
    )
    ctx.ifaceVtables.add(rir + "|" + info.key, vtName)
  }
  vtName
}

/// Every method of the interface needs a function in the impl: `Lyric.ImplDefaults` copies a default method into an
/// impl of an interface declared in the same file, but an interface declared in another package keeps its default
/// out of the impl, and the vtable slot would name a function that does not exist (a clang `undefined value`).  That is
/// `N0106` here, naming the method; protected types take their methods as entries and are skipped.
func checkImplDefinesEveryMethod(
  ctx: in Ctx,
  pkg: in String,
  recordName: in String,
  decl: in ImplDecl,
  info: in NIfaceInfo,
): Unit {
  if ctx.protectedRecNames.containsKey(pkg + "." + recordName) {
    return
  }
  val defined: List[String] = newList()
  for m in decl.members {
    match m {
      case IMplFunc(fn) -> defined.add(fn.name)
      case IMplAssoc(_) -> ()
    }
  }
  for name in info.methodNames {
    var found = false
    for d in defined {
      if d == name {
        found = true
      }
    }
    if not found {
      panic(
        "error[N0106] " + decl.span.startPos.line.toString() + ":" + decl.span.startPos.column.toString() +
          ": this impl of '" +
          implIfaceName(decl.iface) +
          "' for '" +
          recordName +
          "' does not define '" +
          name +
          "', a default method of an interface declared in another package: --target native does not inherit another package's default methods yet, so define '" +
          name +
          "' in the impl"
      )
    }
  }
}

/// An `impl` of a generic interface this backend cannot lay out is `N0105`, so the build stops instead of
/// producing a program whose interface calls have no vtable (#7791): the checker's `T0217` is dropped for
/// native, which lays out the impls it reports nothing for.
func checkGenericIfaceImpl(ctx: in Ctx, pkg: in String, decl: in ImplDecl): Unit {
  if decl.iface.args.count == 0 {
    return
  }
  val bare = implIfaceName(decl.iface)
  val joined = canonReexport(ctx, modulePathJoin(decl.iface.head.segments))
  if not isSome(resolveGenericIfaceKey(ctx, joined, bare)) {
    return
  }
  val where_ = decl.span.startPos.line.toString() + ":" + decl.span.startPos.column.toString()
  match decl.generics {
    case Some(gp) -> {
      // `impl[T, ...] I[...] for R[T, ...]` over a generic record, whose arguments are the impl's own parameters in
      // order, is laid out per instance of `R` (`tirGenericImplVtables`); any other generic impl names a family of
      // instantiations the code generator does not lay out.
      val supported = match genericImplTargetRecord(decl.target) {
        case Some(n) -> implTargetArgsAreParams(decl.target, gp.params) and
          (
            ctx.genericRecordDefs.containsKey(pkg + "." + n) or
              ctx.genericRecordDefs.containsKey(n) or
              ctx.genericUnionDefs.containsKey(pkg + "." + n) or
              ctx.genericUnionDefs.containsKey(n)
          )
        case None -> false
      }
      if not supported {
        panic(
          "error[N0105] " + where_ + ": an impl of the generic interface '" + bare +
            "' for this generic target is not supported by --target native yet (#7791): the target must be a generic record or union applied to the impl's own type parameters, in order (`impl[T] I[T] for R[T]`)"
        )
      }
      return
    }
    case None -> ()
  }
  if not isSome(implIfaceInfo(ctx, pkg, decl.iface)) {
    panic(
      "error[N0105] " + where_ + ": an argument of the generic interface '" + bare +
        "' in this impl has no native layout (a value argument, or a type the backend cannot lay out) (#7791)"
    )
  }
}

/// The interface an `impl` names: the registered interface, or a generic one laid out at the arguments the
/// impl gives it (`impl Holder[Int] for IntBox`, #7791).  None when it is neither, or an argument has no native
/// layout.
func implIfaceInfo(ctx: in Ctx, pkg: in String, iface: in ConstraintRef): Option[NIfaceInfo] {
  val bare = implIfaceName(iface)
  if iface.args.count == 0 {
    return mapGet(ctx.ifaceInfos, bare)
  }
  val joined = canonReexport(ctx, modulePathJoin(iface.head.segments))
  val gkey = match resolveGenericIfaceKey(ctx, joined, bare) { case Some(k) -> k; case None -> return None }
  val argTys: List[NType] = newList()
  for a in iface.args {
    match a {
      case TAType(te) -> match typeToNOptIn(ctx, pkg, te) { case Some(t) -> argTys.add(t); case None -> return None }
      case TAValue(_) -> return None
    }
  }
  instantiateGenericIfaceOpt(ctx, gkey, argTys)
}

/// Emit a vtable constant global for every `impl I for R` and record the
/// `<recordIr>|<ifaceKey>` -> global-name mapping consulted at upcast sites.
func registerImplVtables(ctx: in Ctx, units: in List[CodegenUnit], fns: in List[NFunc]): Unit {
  var ua = 0
  while ua < units.count {
    val u = units[ua]
    var ii = 0
    while ii < u.impls.count {
      val decl = u.impls[ii]
      checkGenericIfaceImpl(ctx, u.pkgName, decl)
      match decl.generics {
        case Some(_) -> {
        }
        case None -> {
          match implTargetRecordName(decl.target) {
            case None -> {
            }
            case Some(recordName) -> {
              val ifaceName = implIfaceName(decl.iface)
              match implIfaceInfo(ctx, u.pkgName, decl.iface) {
                case None -> {
                }
                case Some(info) -> {
                  checkImplDefinesEveryMethod(ctx, u.pkgName, recordName, decl, info)
                  // The impl's own package's record of that name before
                  // the first one declared anywhere.
                  val target = match mapGet(ctx.recordDefs, u.pkgName + "." + recordName) {
                    case Some(own) -> Some(value = own)
                    case None -> mapGet(ctx.recordDefs, recordName)
                  }
                  match target {
                    case None -> {
                      // An impl whose target is a union (#9470): a union that is an impl target is a heap object
                      // (`classifyInlineUnion`), so its vtable is built like a record's, over the union pointer.
                      val unionTarget = match mapGet(ctx.unionDefs, u.pkgName + "." + recordName) {
                        case Some(own) -> Some(value = own)
                        case None -> mapGet(ctx.unionDefs, recordName)
                      }
                      match unionTarget {
                        case None -> {
                        }
                        case Some(ui) -> {
                          if not ui.inline and not ctx.ifaceVtables.containsKey(ui.irName + "|" + info.key) {
                            val ugname = ifaceVtableGlobalName(ui.irName, info)
                            ctx.globals.add(
                              NGlobalDef(
                                name = ugname,
                                linkage = "internal constant",
                                tyStr = nTypeToIrString(ifaceVtStructType(info)),
                                initStr = ifaceVtableInitStr(ctx, u.pkgName, recordName, unionPtrType(ui), ifaceName, info),
                                align = 8
                              )
                            )
                            ctx.ifaceVtables.add(ui.irName + "|" + info.key, ugname)
                          }
                        }
                      }
                    }
                    case Some(ri) -> {
                      val selfPtrTy = recPtrType(ri)
                      val gname = ifaceVtableGlobalName(ri.irName, info)
                      if info.genericSlots.count > 0 {
                        if ctx.protectedRecNames.containsKey(u.pkgName + "." + recordName) {
                          panic(
                            "error[N0007]: native codegen failed: the interface '" + info.key +
                              "' has methods with type parameters of their own, which a protected implementer ('" +
                              recordName +
                              "') does not support yet for --target native"
                          )
                        }
                        if not ctx.ifaceVtables.containsKey(ri.irName + "|" + info.key) {
                          ctx.ifaceVtables.add(ri.irName + "|" + info.key, gname)
                          ctx.pendingGenericVts.add(
                            PendingGenericVt(
                              gname = gname,
                              pkg = u.pkgName,
                              recordName = recordName,
                              recIr = ri.irName,
                              selfPtrTy = selfPtrTy,
                              ifaceName = ifaceName,
                              info = info,
                              byValueRec = if ri.byValue { Some(value = ri) } else { None }
                            )
                          )
                        }
                      } else if not ctx.ifaceVtables.containsKey(ri.irName + "|" + info.key) {
                        val initStr = if ri.byValue {
                          byValueVtableInitStr(ctx, nonGenericImplIrs(ctx, u.pkgName, recordName, ifaceName, info), ri, info, fns)
                        } else {
                          ifaceVtableInitStr(ctx, u.pkgName, recordName, selfPtrTy, ifaceName, info)
                        }
                        ctx.globals.add(
                          NGlobalDef(
                            name = gname,
                            linkage = "internal constant",
                            tyStr = nTypeToIrString(ifaceVtStructType(info)),
                            initStr = initStr,
                            align = 8
                          )
                        )
                        ctx.ifaceVtables.add(ri.irName + "|" + info.key, gname)
                      }
                    }
                  }
                }
              }
            }
          }
        }
      }
      ii = ii + 1
    }
    ua = ua + 1
  }
}

/// Index every non-generic `impl I for R` method under
/// `<pkg>.<R>.<method>/<arity>` (PACKAGE-QUALIFIED, #7627 — a bare record
/// name would alias two same-named records in different packages in a
/// multi-package native bundle) -> its collision-free `ctx.sigs` key
/// (`implMethodName`, #7600), so a call on the CONCRETE record receiver can
/// find it (`lowerUfcsCall` has no other lookup that reaches the
/// `<Record>.<Iface>.<method>` name `collectImplMethods` gives it). Walked in
/// the same units/impls/members order the type checker's `symTableAddImpl` +
/// `methodCandidatesFor` build and consult `tbl.impls`, and `addSig`-style
/// first-wins on a duplicate key. In practice a duplicate key never
/// reaches this pass any more: the type checker now rejects both a
/// record's own-body method sharing a name with one of its impl methods
/// and two impls of the same target sharing a method name (T0139), the
/// same way it already rejects the protected-type analog (T0136) —
/// #7626/#7627's review follow-ups. The first-wins tie-break below is
/// therefore a defensive fallback only, kept in case a caller ever feeds
/// this function units that bypassed the checker. Protected-type impls
/// never reach here regardless: the contract elaborator moves them into
/// the type's own entries before codegen sees the `IImpl` item (#7457) —
/// `protectedRecNames` is still consulted defensively in case a future
/// caller feeds this function units before that elaboration runs.
func registerImplDirectMethods(ctx: in Ctx, units: in List[CodegenUnit]): Unit {
  var ua = 0
  while ua < units.count {
    val u = units[ua]
    var ii = 0
    while ii < u.impls.count {
      val decl = u.impls[ii]
      match decl.generics {
        case Some(_) -> {
        }
        case None -> {
          match implTargetRecordName(decl.target) {
            case None -> {
            }
            case Some(recordName) -> {
              if not ctx.protectedRecNames.containsKey(u.pkgName + "." + recordName) {
                val ifaceName = implIfaceName(decl.iface)
                var mi = 0
                while mi < decl.members.count {
                  match decl.members[mi] {
                    case IMplFunc(fn) -> {
                      match fn.generics {
                        case Some(_) -> {
                        }
                        case None -> {
                          if not fn.isAsync {
                            val arity = (withoutExplicitSelf(fn.params).count + 1).toString()
                            val key = u.pkgName + "." + recordName + "." + fn.name + "/" + arity
                            val sigKey = u.pkgName + "." + implMethodName(recordName, ifaceName, fn.name) + "/" + arity
                            if not ctx.implDirectMethods.containsKey(key) {
                              ctx.implDirectMethods.add(key, sigKey)
                            }
                          }
                        }
                      }
                    }
                    case IMplAssoc(_) -> {
                    }
                  }
                  mi = mi + 1
                }
              }
            }
          }
        }
      }
      ii = ii + 1
    }
    ua = ua + 1
  }
}

/// `impl[T] I for R[T] { func m(...) }` (#8300): the impl's methods are generic
/// functions over the impl's type parameters (and their own), registered as
/// `<Pkg>.<R>.<m>/<arity>` with the receiver `self: R[T]`, exactly where a
/// generic record's own methods live, so a member call on an instance of
/// `R[Int]` finds and specialises them (`genericRecordMethodKey`).  An impl
/// whose target is not an application of a generic record to the impl's own
/// type parameters (`impl I for R[Int]`) is not a generic impl and is left to
/// the non-generic paths.
func registerGenericImplMethods(ctx: in Ctx, units: in List[CodegenUnit]): Unit {
  for u in units {
    for decl in u.impls {
      registerGenericImpl(ctx, u.pkgName, decl)
    }
  }
}

func registerGenericImpl(ctx: in Ctx, pkg: in String, decl: in ImplDecl): Unit {
  val implParams = match decl.generics { case Some(gp) -> gp.params; case None -> return }
  val recName = match genericImplTargetRecord(decl.target) { case Some(n) -> n; case None -> return }
  // Only `impl[T, ...] I for R[T, ...]`, whose target arguments are exactly the
  // impl's own type parameters in order: a narrower target
  // (`impl[T] I for R[Option[T]]`) names one instantiation family, which two
  // impls of an interface could split between them.
  if not implTargetArgsAreParams(decl.target, implParams) {
    return
  }
  if not (ctx.genericRecordDefs.containsKey(pkg + "." + recName) or ctx.genericRecordDefs.containsKey(recName) or ctx.genericUnionDefs.containsKey(pkg + "." + recName) or ctx.genericUnionDefs.containsKey(recName)) {
    return
  }
  for m in decl.members {
    match m {
      case IMplFunc(fn) -> {
        val allParams: List[GenericParam] = newList()
        for gp in implParams {
          allParams.add(gp)
        }
        match fn.generics {
          case Some(fg) -> {
            for gp in fg.params {
              allParams.add(gp)
            }
          }
          case None -> ()
        }
        val params: List[Param] = newList()
        params.add(
          Param(
            mode = PMIn,
            modeExplicit = false,
            name = "self",
            ty = decl.target,
            dflt = None,
            annotations = newList(),
            span = fn.span
          )
        )
        for p in withoutExplicitSelf(fn.params) {
          params.add(p.copy(ty = substSelfWith(p.ty, decl.target)))
        }
        val ret = match fn.ret { case Some(r) -> Some(value = substSelfWith(r, decl.target)); case None -> None }
        val gspan = match decl.generics { case Some(gp) -> gp.span; case None -> fn.span }
        val gfn = fn.copy(
          name = recName + "." + fn.name,
          generics = Some(value = GenericParams(params = allParams, span = gspan, legacyPrefixForm = false)),
          params = params,
          ret = ret
        )
        val akey = "." + fn.name + "/" + params.count.toString()
        val ikey = "." + implIfaceName(decl.iface) + akey
        for k in [pkg + "." + recName + akey, recName + akey, pkg + "." + recName + ikey, recName + ikey] {
          if not ctx.genericFnDefs.containsKey(k) {
            ctx.genericFnDefs.add(k, gfn)
            ctx.genericFnPkg.add(k, pkg)
          }
        }
      }
      case IMplAssoc(_) -> ()
    }
  }
}

/// Whether `target` is `R[P1, ..., Pn]` with `Pi` the impl's own type
/// parameters, in declaration order.
func implTargetArgsAreParams(target: in TypeExpr, implParams: in List[GenericParam]): Bool {
  match target.kind {
    case TParen(inner) -> implTargetArgsAreParams(inner, implParams)
    case TGenericApp(_, args) -> {
      if args.count != implParams.count {
        return false
      }
      var i = 0
      while i < args.count {
        val pname = match implParams[i] { case GPType(n, _) -> n; case GPValue(_, _, _) -> return false }
        match args[i] {
          case TAType(ty) -> match ty.kind {
            case TRef(path) -> if path.segments.count != 1 or path.segments[0] != pname { return false }
            case _ -> return false
          }
          case TAValue(_) -> return false
        }
        i = i + 1
      }
      true
    }
    case _ -> false
  }
}

/// The record `R` of an impl target `R[T, ...]` (a generic application).
func genericImplTargetRecord(target: in TypeExpr): Option[String] {
  match target.kind {
    case TGenericApp(head, _) -> Some(value = lastSeg(head))
    case TParen(inner) -> genericImplTargetRecord(inner)
    case _ -> None
  }
}

/// One `out`/`inout` `Self` argument of a call through an interface value
/// (#8252): `place` is the address of the caller's interface-typed place and
/// `cell` the stack slot the callee receives instead.
record NIfaceSelfCell {
  place: NVal
  cell: String
}

pub func dottedPkgName(file: in SourceFile): String {
  modulePathJoin(file.packageDecl.path.segments)
}
