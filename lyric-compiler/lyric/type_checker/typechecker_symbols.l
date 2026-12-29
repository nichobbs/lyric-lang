//! typechecker_symbols.l — symbol table entries and symbol table.
//! Mirrors compiler/src/Lyric.TypeChecker/Symbol.fs.
package Lyric.TypeChecker

import Std.Core
import Std.Collections
import Std.String
import Lyric.Lexer
import Lyric.Parser
import Lyric.Symbols
import Lyric.Resolve.{SKMethod, hiddenDecl, ReachDirect, ReachReexport, ResolverContext, bareVia, externVia, qualifiedVia, resolveBare, resolvePath, scopeOfFile, declOfId, funcDefPath, visibleDecls, importHint, ambiguousPackages, winningPackages, NameUse, UseValue, expandImportHead, FileScope, Resolution, RSymbol, ROverloads, RUnresolved, RPackage, RDeferred}

// ─────────────────────────────────────────────────────────────────────────────
// §1. DeclKind — what kind of declaration each symbol represents.
// ─────────────────────────────────────────────────────────────────────────────
@stable(since = "0.1")
pub union DeclKind {
  // Type-level declarations.
  case DKRecord(id: SymbolId, decl: RecordDecl)
  case DKExposedRec(id: SymbolId, decl: RecordDecl)
  case DKUnion(id: SymbolId, decl: UnionDecl)
  case DKEnum(id: SymbolId, decl: EnumDecl)
  case DKOpaque(id: SymbolId, decl: OpaqueTypeDecl)
  case DKProtected(id: SymbolId, decl: ProtectedTypeDecl)
  case DKDistinctType(id: SymbolId, decl: DistinctTypeDecl)
  case DKTypeAlias(decl: TypeAliasDecl)
  case DKInterface(id: SymbolId, decl: InterfaceDecl)
  case DKExternType(id: SymbolId, decl: ExternTypeDecl)
  // Term-level declarations.
  case DKConst(decl: ConstDecl)
  case DKVal(decl: ValDecl)
  case DKFunc(decl: FunctionDecl)
  case DKWire(decl: WireDecl)
  case DKExtern(decl: ExternPackageDecl)
  case DKScopeKind(decl: ScopeKindDecl)
  // Test-only declarations.  A `fixture` is registered as the `DKVal` it
  // becomes under `lyric test` (#8308).
  case DKTest(decl: TestDecl)
  case DKProperty(decl: PropertyDecl)
  /// `config Name { ... }` per `docs/25-config-blocks.md` (D046).
  /// Treated as a static namespace whose fields are read once at
  /// process startup; field access is resolved like a record's
  /// fields with an implicit instance.
  case DKConfig(decl: ConfigDecl)
  /// `aspect Name { ... }` per `docs/26-aspects.md` (D047).  v1
  /// surface registers the aspect under its name; the weaver
  /// (deferred slice) walks the AST directly.
  case DKAspect(decl: AspectDecl)
  // Union / enum variant cases.
  case DKUnionCase(parentId: SymbolId, uc: UnionCase)
  case DKEnumCase(parentId: SymbolId, ec: EnumCase)
  // ─────────────────────────────────────────────────────────────────────────────
  // §2. Symbol — one entry in the symbol table.
  // ─────────────────────────────────────────────────────────────────────────────
}

@stable(since = "0.1")
pub record Symbol {
  name: String
  kind: DeclKind
  declSpan: Span
  visibility: Option[Visibility]
  isImported: Bool
  /// Dotted declaring-package name; empty = no package context (the flat
  /// `checkWithImports` shim, i.e. historical last-registered-wins).
  originPackage: String
  /// Derive markers extracted from `@derive(...)` annotations on the item.
  /// Non-empty only for records, unions, and distinct types.
  derives: List[String]
  // ─────────────────────────────────────────────────────────────────────────────
  // §3. Symbol helpers.
  // ─────────────────────────────────────────────────────────────────────────────
}

pub func symbolIsType(s: in Symbol): Bool {
  match s.kind {
    case DKRecord(_, _) -> true
    case DKExposedRec(_, _) -> true
    case DKUnion(_, _) -> true
    case DKEnum(_, _) -> true
    case DKOpaque(_, _) -> true
    case DKProtected(_, _) -> true
    case DKDistinctType(_, _) -> true
    case DKTypeAlias(_) -> true
    case DKInterface(_, _) -> true
    case DKExternType(_, _) -> true
    case _ -> false
  }
}

pub func symbolTypeIdOpt(s: in Symbol): Option[SymbolId] {
  match s.kind {
    case DKRecord(id, _) -> Some(value = id)
    case DKExposedRec(id, _) -> Some(value = id)
    case DKUnion(id, _) -> Some(value = id)
    case DKEnum(id, _) -> Some(value = id)
    case DKOpaque(id, _) -> Some(value = id)
    case DKProtected(id, _) -> Some(value = id)
    case DKDistinctType(id, _) -> Some(value = id)
    case DKInterface(id, _) -> Some(value = id)
    case DKExternType(id, _) -> Some(value = id)
    case _ -> None
  }
}

// Check if an extern type is a Func or Action delegate (Phase 1 scope).
// Phase 1 (M5.2-M5.3) supports only System.Func and System.Action delegates.
// Other delegate types (Predicate, EventHandler, Comparison, Converter, etc.)
// are deferred to Phase 2 for proper support with metadata-based detection.
// For other extern types, conservatively reject to prevent assigning lambdas
// to non-delegate types (System.Exception, System.String, HttpClientHandler,
// etc.).  Unknown delegate types should be wrapped in a Lyric interface
// (docs/51) until metadata-based detection is available.
// O(1) via `externDelegateFlags`, a side index `symTableAdd` maintains
// alongside `importedOpaqueNames`/`unionDeclIndex` (#2027, #2178) — this
// function is called from `argSatisfiesParam` for every `TyUser`-typed call
// argument, so a full symbol scan per call does not scale (#3903).
pub func symTableIsExternDelegateType(tbl: in SymbolTable, id: in SymbolId): Bool {
  match mapGet(tbl.externDelegateFlags, toString(id.id)) {
    case Some(v) -> v
    case None -> false
  }
}

// #6720: is `id` the SymbolId of a `DKExternType` (an `extern type` binding,
// e.g. `Set[T]`/`JHttpStringCollection[T]`)?  Used by `SFor`'s single-type-
// param generic element-typing fallback (D-progress-818) to distinguish a
// genuine extern collection (the phantom-type-param FFI idiom this fallback
// exists for) from a Lyric-native single-param generic that merely happens
// to have one type parameter (e.g. `Option[T]`) but isn't iterable.  A
// linear scan — called once per `for` statement, not per element access —
// so no side index is warranted (contrast `externDelegateFlags`, consulted
// per call argument).
pub func symTableIsExternTypeId(tbl: in SymbolTable, id: in SymbolId): Bool {
  var i = 0
  while i < tbl.symbols.count {
    match tbl.symbols[i].kind {
      case DKExternType(tid, _) -> if symbolIdEq(tid, id) { return true }
      case _ -> {
      }
    }
    i = i + 1
  }
  false
}

// The `ExternTypeDecl` an extern type id names, or None.
pub func symTableExternDeclOf(tbl: in SymbolTable, id: in SymbolId): Option[ExternTypeDecl] {
  match symTableTypeSymbolOf(tbl, id) {
    case Some(sym) -> match sym.kind { case DKExternType(_, decl) -> Some(value = decl); case _ -> None }
    case None -> None
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §4. SymbolTable — package-level symbol store (bootstrap: linear scan).
// ─────────────────────────────────────────────────────────────────────────────
/// A call to an `@io` function (`isEntry` false) or to a protected type's
/// `entry` (`isEntry` true), for the layer rules (D149).
pub record EffectCallSite {
  span: Span
  callee: String
  isEntry: Bool
}

/// A module-level `val` holding shared mutable state; `what` names its kind
/// for the diagnostic ("a List", "an instance of protected type Cell").
pub record MutableModuleVal {
  name: String
  span: Span
  what: String
}

/// A module-level `val` of a non-`Send` type read by a function body (D404).
pub record SendModuleRead {
  name: String
  ty: String
  why: String
}

/// One argument of a resolved call, for T0225 (D404): `label` names it in a
/// diagnostic (`argument 'xs'`, `the receiver`).
pub record SendCallArg {
  label: String
  ty: Type
  mode: ParamMode
}

/// A resolved call, keyed by its span in `SymbolTable.sendCallInfo`.
pub record SendCallInfo {
  calleeKey: String
  calleeName: String
  args: List[SendCallArg]
}

/// A `spawn` of a resolved call, for T0226 (D404).
pub record SendSpawnSite {
  calleeKey: String
  calleeName: String
  span: Span
}

/// A call to a generic dot-named function: the function's name, and whether
/// it was written as a method call, whose receiver becomes the first
/// argument (`b.get()`), rather than through the type (`Box.get(b)`).
pub record DottedGenericCall {
  name: String
  receiverFirst: Bool
  /// The declaring package when it is not the calling one, so the call is
  /// written through it and a caller's same-named function or type cannot
  /// capture it (#8179); "" for the calling package's own function.
  originPkg: String
}

/// A call of a dot-named function with an `out`/`inout` parameter (#8179,
/// #8183), written as a method call (`p.m(x)`, `receiverFirst`) or through
/// its type (`T.m(p, x)`): the function's name (`T.m`), and the package that
/// declares it when that is another package and the function is not generic
/// ("" otherwise).  `Lyric.Pipeline` rewrites the call into a plain call of
/// the function, so the receiver is an ordinary argument and an `out`/`inout`
/// one is passed by reference.
pub record ByRefDotCall {
  name: String
  receiverFirst: Bool
  originPkg: String
  /// A call through the type that binds a method in the type's body
  /// (D181): `T.m(x, args)` becomes the method call `x.m(args)`, `name`
  /// being `m`.
  asMethod: Bool = false
}

/// A construction of a case of a union with value generic parameters
/// (#8149): the union, and the value arguments of the instance it builds, in
/// parameter order, as a literal length or the name of an enclosing value
/// generic parameter.
pub record ValueUnionCtorSite {
  unionName: String
  lengths: List[TypeArg]
}

/// A `?` operand that fixes no success type (see
/// `SymbolTable.openPropagateOperands`): the operand, the enclosing function's
/// own monad instantiation it takes when nothing consuming it gives it a
/// success type, and that function's type parameters.
pub record OpenPropagateOperand {
  operand: Expr
  fallback: Type
  typeParams: List[String]
}

/// Which methods a `String` receiver has on the target being checked for
/// (#7204, docs/01 §12.1).  The two backends do not share a surface: the
/// `--target dotnet` lowering is a closed cascade, so a name outside it
/// can never be lowered, while `--target jvm` falls back to the JDK's own
/// `java.lang.String` by auto-FFI, so any method the JDK has is valid.
pub union StringMethodSurface {
  /// The target is unknown (the language server, the contract checks, a
  /// direct `check`) or does not say: no method call on a `String` is
  /// reported as unknown.
  case SMSUnchecked
  /// Only the built-in methods (`stringHostMethodType`, `indexOf`,
  /// `lastIndexOf`, `length`, `isEmpty`, the universal methods), the
  /// dot-named `String` functions and the extensions the imports reach.
  case SMSClosed
  /// The above, and every instance method of `java.lang.String` and its
  /// supertypes, named in `hostMethods`.
  case SMSOpen(hostMethods: List[String])
}

/// What a `for` loop over an extern type binds, as one element type the host
/// declares for the type's iteration protocol, written in terms of the extern
/// type's own type parameters and host types (docs/42 section 9, D302).  A
/// bridge reads the host metadata (`Msil.MetadataReader`, `Jvm.AutoFfi`);
/// `Lyric.TypeChecker` is target-agnostic and cannot.
pub union ExternIterElem {
  /// The extern type's own type argument at this position (`Dict[K, V]`'s `K`).
  case EIEArg(index: Int)
  /// The member's own type parameter at this position (`Array.IndexOf<T>`'s `T`, D766); only in the
  /// signature of a generic method, which the builder instantiates from the call's argument types.
  case EIEMArg(index: Int)
  /// A Lyric primitive the host element type maps to (`Int`, `String`, ...).
  case EIEPrim(name: String)
  /// A host class or interface, by its host name without the arity suffix
  /// (`System.Collections.Generic.KeyValuePair`), applied to element types.
  /// It types as the `extern type` bound to that host name in scope.
  case EIEHost(hostName: String, args: List[ExternIterElem])
}

/// Answers, on demand, how the host type behind an `extern type` iterates.
/// A backend bridge implements it over the host metadata it can read; the
/// checker asks only for the types a `for` actually iterates, so a build does
/// not read the metadata of every extern type it imports.  None means the
/// bridge cannot say (a type it cannot locate): the loop variable is then left
/// unchecked.
pub interface ExternIterResolver {
  func resolveIter(clrName: in String, arity: in Int): Option[ExternIterInfo]

  /// Every host supertype (base classes and interfaces, transitively) of the
  /// host type behind an `extern type`, as host names (`java.io.InputStream`,
  /// `System.IO.Stream`), nearest first.  The checker asks it whether one
  /// extern type is assignable to another (docs/70 5.3, #8787).  None means
  /// the bridge cannot say (a type it cannot locate): the checker then leaves
  /// the assignment unchecked, as it does an iteration it cannot resolve.
  func resolveBases(clrName: in String): Option[List[String]]

  /// The type a member of the host type behind an `extern type` has, read from
  /// the host's metadata (docs/70 5.3): a method called with `argc` arguments
  /// (`isProperty` false), or a property or field read (`isProperty` true),
  /// looked up on the type and its supertypes.  None when the bridge cannot
  /// say: the type or a supertype is not located, no member of that name and
  /// shape exists, a generic method's result depends on its type arguments, or
  /// the overloads of that arity disagree on the result.  The checker then
  /// leaves the member's value unchecked.
  func resolveMember(clrName: in String, member: in String, argc: in Int, isProperty: in Bool): Option[ExternMemberType]

  /// Every candidate overload of a member, with its parameter and result types
  /// (docs/70 6.3, D387): the methods named `member` taking `argc` arguments
  /// (`isProperty` false), or the property or field read (`isProperty` true),
  /// looked up on the type and its supertypes; the member `new` is the host
  /// type's own constructors.  An overload with more parameters than `argc` is a
  /// candidate when its last parameters beyond `argc` are all optional.
  /// `Lyric.Tir.Build` picks the overload from the call's argument types and
  /// records it in a `HostMemberRef`.  None when the bridge cannot say: the type
  /// or a supertype is not located, or a candidate's signature cannot be read.  A
  /// generic method is a candidate with its own type parameters as `EIEMArg` (D766).
  func resolveMemberSigs(clrName: in String, member: in String, argc: in Int, isProperty: in Bool): Option[List[ExternMemberSig]]

  /// Whether the host class behind an `extern type` is abstract (an interface included), so that
  /// `T.new(...)` cannot construct it and the backend rejects the call (the JVM's error[J005], D616).
  /// None when the bridge cannot say: the class is not located, or the host has no such rule.
  func resolveIsAbstract(clrName: in String): Option[Bool]
}

/// One overload of a host member: whether it is static, its parameter types
/// (host types as `ExternIterElem`s; a by-reference, pointer or array type is
/// the host name "an array, pointer or by-reference type", which matches no
/// Lyric type) and its result.
pub record ExternMemberSig {
  isStatic: Bool
  params: List[ExternIterElem]
  ret: ExternMemberType
  /// A property read that is a public field of the host type, not a getter method.
  isField: Bool = false
  /// How many of the last `params` the host declares optional (a default value), so a call may leave
  /// them out; the host fills each with its declared default (D762, docs/70 5.3).  0 for a
  /// member with no optional parameters, and on a host with none (the JVM).
  optionalTrailing: Int = 0
  /// How many type parameters the method declares itself (`Array.IndexOf<T>` has 1); its signature
  /// names them `EIEMArg`.  0 for a method that is not generic, and on the JVM, whose descriptors erase them.
  genericArity: Int = 0
}

/// What a host member yields.
pub union ExternMemberType {
  /// A `void` method: the call is a `Unit`.
  case EMTVoid
  /// A value of this host type, written like an iteration element.
  case EMTType(elem: ExternIterElem)
}

/// The cache key of one member question, for a bridge's answer cache.  The
/// unit separator cannot occur in a host type or member name.
pub func externMemberCacheKey(clrName: in String, member: in String, argc: in Int, isProperty: in Bool): String {
  clrName + "\u{001f}" + member + "\u{001f}" + toString(argc) + "\u{001f}" + (if isProperty { "p" } else { "m" })
}

/// The one result every overload of a host member agrees on, or None when
/// there is no candidate or they differ (the bridge cannot say).
pub func externMemberAgreed(results: in List[ExternMemberType]): Option[ExternMemberType] {
  if results.count == 0 {
    return None
  }
  val first = externMemberKey(results[0])
  var i = 1
  while i < results.count {
    if externMemberKey(results[i]) != first {
      return None
    }
    i = i + 1
  }
  Some(value = results[0])
}

func externMemberKey(m: in ExternMemberType): String {
  match m {
    case EMTVoid -> "void"
    case EMTType(e) -> externIterElemKey(e)
  }
}

/// A comparable spelling of a host element type, so a bridge can check that
/// every overload of a member agrees on its result.
pub func externIterElemKey(e: in ExternIterElem): String {
  match e {
    case EIEArg(i) -> "#" + toString(i)
    case EIEMArg(i) -> "##" + toString(i)
    case EIEPrim(n) -> n
    case EIEHost(h, args) -> {
      var acc = h + "["
      for a in args {
        acc = acc + externIterElemKey(a) + ","
      }
      acc + "]"
    }
  }
}

/// How a host type iterates: what a bridge found in its metadata.
pub union ExternIterInfo {
  /// Neither `IEnumerable` nor `Iterable`: not iterable (T0126).
  case EIINone
  /// Only the untyped protocol (`System.Collections.IEnumerable`, a raw
  /// `Iterable`): the elements are the host's `Object`.
  case EIIObject
  /// The typed protocol: `IEnumerable<T>` / `Iterable<T>` with this `T`.
  case EIIElem(elem: ExternIterElem)
}

/// A call to a member of an `extern type`, keyed by the call's `NodeId` in
/// `SymbolTable.externByNode` (docs/70 §5.3, D365): the host type's name, the
/// receiver's type arguments, the member's name and the call's argument count.
/// `Lyric.Tir.Build` resolves the member from the host's metadata with these,
/// as the checker did to type the call.  A constructor is the member `new`.
pub record ExternCallSite {
  hostType: String
  targs: List[Type]
  name: String
  argCount: Int
}

/// What a name that is not a local resolved to (`SymbolTable.refByNode`, docs/70
/// §6.3, D368).
pub union RefKind {
  /// A non-generic function used as a value.
  case RkFunc
  /// A module-level `val` or `const`.
  case RkValue
  /// A union or enum case with no payload.
  case RkNullaryCase
}

/// The declaration a bare or package-qualified name resolved to, keyed by the
/// name expression's `NodeId`: its `SymbolId` (the DefPath the resolver interns,
/// docs/70 §4.2) and what kind of declaration it is.  `Lyric.Tir.Build` makes
/// `XGlobal` of a value or function and `XConstruct` of a nullary case.
pub record RefSite {
  sym: SymbolId
  kind: RefKind
}

/// A method call's resolved shape, keyed by the call's `NodeId` in
/// `SymbolTable.methodCallByNode` (D389): the receiver-dropped signature (with
/// `recvMode`), the receiver's declared type, and the interface when the
/// receiver is an interface-typed value (the call is then dispatched on it).
pub record MethodCallSite {
  sig: ResolvedSignature
  recvTy: Type
  iface: Option[SymbolId]
  /// The full signature (receiver first) of a dot-named function the call resolved to, when
  /// it is generic or its receiver is an instance of a generic type: such a call is a call of
  /// that function with the receiver as its first argument, instantiated from the
  /// receiver's and the arguments' types (a value-generic record's methods, D173).
  full: Option[ResolvedSignature] = None
}

@stable(since = "0.1")
pub record SymbolTable {
  symbols: List[Symbol]
  /// Preferred-package marker, boxed as a 0/1-element list (the
  /// list-boxing idiom); empty = no scope = last-registered-wins.
  scopePkg: List[String]
  /// Dotted names the current scope imports (second-tier resolution preference).
  scopeImports: List[String]
  /// Interface-conformance relations from `impl I for T` declarations, used
  /// for interface subtyping at argument positions (#1488): an arg of type `T`
  /// is accepted where the parameter is interface `I` when `(T, I)` is present.
  /// Keyed by `SymbolId` (not simple name) so a same-simple-name interface in a
  /// different package can never satisfy the check (#2303 soundness).
  impls: List[ImplPair]
  /// `toString(SymbolId.id)` → declared name of an *imported* opaque type.
  /// Side index populated by `symTableAdd` so `importedOpaqueName` (called
  /// once per `EMatch`) is O(1) instead of a full symbol scan (#2027).
  importedOpaqueNames: Map[String, String]
  /// `toString(SymbolId.id)` → index into `unionDeclList`.  Side index populated
  /// by `symTableAdd` so `parentUnionDeclOf` (called at least twice per
  /// union-constructor call) is O(1) instead of a full symbol scan (#2178).
  /// The decl itself lives in the parallel `unionDeclList` because the stage-0
  /// bootstrap emitter miscompiles `Map` values of cross-package record types
  /// (`UnionDecl` is a `Lyric.Parser` record); an `Int` map value plus a
  /// `List` read is the established safe pattern.
  unionDeclIndex: Map[String, Int]
  unionDeclList: List[UnionDecl]
  /// `toString(SymbolId.id)` → whether the `DKExternType` with that id is a
  /// `System.Func`/`System.Action` delegate.  Side index populated by
  /// `symTableAdd` so `symTableIsExternDelegateType` (called on every
  /// `TyUser`-typed call argument in `argSatisfiesParam`) is O(1) instead of
  /// a full symbol scan (#3903).
  externDelegateFlags: Map[String, Bool]
  /// Method-signature space for value-receiver method calls (docs/59 A4).
  /// Entries live in `methodSigs`; `methodSigIndex` maps the probing key
  /// `toString(owner.id) + "#" + name + "@" + i` to an index (the
  /// `registerOverloadCandidate` idiom, so same-name overloads on one type
  /// occupy `@0`, `@1`, …).  An `Int`-valued map plus a `List` read is the
  /// established safe pattern (see `unionDeclIndex`).
  methodSigs: List[MethodEntry]
  methodSigIndex: Map[String, Int]
  /// `toString(SymbolId.id)` present ⇒ the type is declared in the file being
  /// checked (not imported) AND its full member surface is known to the
  /// checker (records, exposed records, interfaces).  Unknown-member
  /// diagnostics (docs/59 A5) fire only for these types: imported records
  /// may originate from a restored interface, which can leave out
  /// method members, so an unknown-member error there would be a false
  /// positive.
  memberCompleteTypes: Map[String, Bool]
  /// Packages supplied to the checker as two or more entries declaring the same
  /// type: each copy hides the other's members, so the TIR builder names them
  /// when a call is left unresolved (#10315).
  duplicatedPackages: List[String]
  /// `"<originPackage>|<name>"` present ⇒ `name` is declared as a member of
  /// an `extern package <Path> { ... }` block somewhere in package
  /// `originPackage` (#6361). `registerItem`'s `IExtern` arm never adds these
  /// to `symbols` — the block's body-less signatures are resolved by codegen
  /// directly, not through the ordinary symbol table — so without this index
  /// a fully-qualified call into one (e.g. `Grpc.Kernel.Net.netOpenChannel`,
  /// called from the enclosing file's own package path) would look
  /// indistinguishable from a genuine unknown name to
  /// `resolveExprPath`'s qualified-name check.
  externBlockMembers: Map[String, Bool]
  /// `<originPackage>` present ⇒ at least one ordinary symbol (via
  /// `symTableAdd`, any `DeclKind`) was registered under that package.
  /// Side index so `symTablePackageHasAnySymbol` (consulted on every
  /// multi-segment qualified reference the checker resolves, #6361) is O(1)
  /// instead of a linear scan over `symbols`.
  symbolPackages: Map[String, Bool]
  /// `<originPackage>|<name>` present ⇒ a symbol named `name` was registered
  /// under that package. Side index so `symTablePackageHasMember` is O(1)
  /// instead of a linear scan over `symbols`.
  symbolPackageMembers: Map[String, Bool]
  /// `<originPackage>` present ⇒ that package contributed at least one
  /// `extern package { ... }` block member to `externBlockMembers` (#6378).
  /// A package whose file consists ENTIRELY of `extern package { ... }`
  /// block(s) — e.g. `AwsXRay.Kernel.Net` in `lyric-aws-xray/src/_kernel/
  /// xray_kernel_jvm.l` — never adds anything to `symbols` at all, so
  /// `symTablePackageHasAnySymbol` alone can't tell "package known, name
  /// typo'd" apart from "package never even resolved" for it;
  /// `resolveExprPath`'s #6361 T0020 gate consults this side index too so a
  /// typo'd qualified call into such a package is still flagged instead of
  /// silently falling through (the exact #6361 bug, reopened for this one
  /// package shape).
  externBlockPackages: Map[String, Bool]
  /// `<path>` present ⇒ `path` is the declared path of an `extern package
  /// <path> { ... }` block (`lyric.db.Postgres`).  Such a path is a host
  /// binding named by its own spelling, never an importable Lyric package,
  /// so a qualified call through it is not subject to the import-reachability
  /// check (#7934).
  externPathPackages: Map[String, Bool]
  // One `impl Iface for Target` conformance, by resolved `SymbolId`.
  /// `<originPackage>` -> the dotted import names that package's own file
  /// declared (#6689).  Populated once, per package, during signature
  /// collection (mirroring `symTableSetScope`'s `ip2.name`/`ip2.imports`
  /// pair). Consulted by `collectCtorFields` so a record/opaque's field
  /// TYPES resolve under the DECLARING package's own scope, not whatever
  /// scope happens to be active at the call site that triggered the lookup
  /// (a constructor call, field read, …) — without this, a field typed
  /// `List[Item]` in package A resolves `Item` against the CALLING file's
  /// imports, so a caller that transitively imports an unrelated same-named
  /// `Item` from package B silently picks B's `Item` instead of A's.
  packageImports: Map[String, List[String]]
  /// Each package's whole re-exports (`pub use P`), as registered with
  /// `symTableRegisterPackageReexports`.
  packageReexports: Map[String, List[String]]
  /// Every validated record `.copy(...)` call, keyed by `recordCopySiteKey`
  /// of the call expression's span (see `Lyric.Parser.RecordCopySite`).
  recordCopySites: Map[String, RecordCopySite]
  /// Every construction (constructor call or `.copy(...)`) of a record or
  /// opaque type that declares `invariant:` clauses, keyed by
  /// `recordCopySiteKey` of the call's span, mapped to the dotted path of
  /// the type's synthesized construction checker (#7222).  Consumed by
  /// `Lyric.ContractElaborator.wrapInvariantConstructions`.
  invariantCtorSites: Map[String, String]
  /// Every cross-package function reference used as a value, keyed like
  /// `recordCopySites` (see `Lyric.Parser.FuncRefSite`).
  funcRefSites: Map[String, FuncRefSite]
  /// Span keys of call callees, whose function reference is a call rather
  /// than a value and is never desugared.
  funcRefCallees: Map[String, Bool]
  /// Every function of the package being checked referenced bare as a value
  /// (never a call callee), keyed like `funcRefSites`.  A package's own
  /// function values need no desugar in its own code (a forwarding thunk
  /// stands for them); this is read for a specialisation of this package's
  /// generic in another package, whose body must name the function there
  /// (`Lyric.Pipeline.foreignFuncValueSites`, #8329).
  ownFuncValueSites: Map[String, FuncRefSite]
  /// Callees of the form `f[A, B]` (an index of a name, as the parser leaves
  /// explicit type arguments written in source) that name a generic
  /// function under type arguments, keyed by `recordCopySiteKey` of the
  /// callee's span (#8279).  The `?` and `await` hoists leave such a callee
  /// in its call: it evaluates nothing.  Any other indexed callee
  /// (`handlers[i](x)`, including an imported `pub val`) is a value, read
  /// before the arguments.
  typeArgCalleeSites: Map[String, Bool]
  /// The function each bare or package-qualified call resolved to, keyed by
  /// `Lyric.Parser.methodCallSiteKey` of its callee, as the rendered DefPath of
  /// the declaration (`Pkg::name(paramTypes)`, docs/70 §4.2).  The backends
  /// bind the call to it instead of searching the bundle by name (docs/70
  /// phase 2d, D336).
  calleeSites: Map[String, String]
  /// The type of every expression the checker typed, keyed by the expression's
  /// `NodeId` (docs/70 §6.3, D360).  An expression inferred again (speculative
  /// checking, an expected-type retry) replaces its earlier entry.  The type
  /// is the checker's own `Type`; `Lyric.Tir.Build` converts it to `Ty`.
  exprTypes: Map[Int, Type]
  /// The function each call resolved to, keyed by the call expression's
  /// `NodeId` (docs/70 §6.3, D361): the `SymbolId` of its DefPath.  Filled at
  /// the points that fill `calleeSites`, which it does not replace.  A call to
  /// a built-in is in `builtinByNode` and a call through a function value in
  /// `indirectByNode`; an interface or extern member call has no entry yet.
  calleeByNode: Map[Int, SymbolId]
  /// The built-in a call resolved to, keyed by the call's `NodeId` (D362): its
  /// name in TIR's built-in table, `println` or `List.add`.
  builtinByNode: Map[Int, String]
  /// The enums that own each shared case name read as a value (`Lib.On` for
  /// `Beam.On` and `Ray.On`): a `TyError` whose `DiagId` index is
  /// `sharedCaseIndexBase - k` stands for `sharedCaseOwners[k]`, so an argument
  /// of that type fits the parameters of the enums that own the case and no
  /// others (#8872).
  sharedCaseOwners: List[List[SymbolId]]
  /// The type a bare case name an enum and a union of one package share was read as,
  /// keyed by the node's `NodeId` (#9544): the pipeline writes the read as `Type.Case`, which
  /// every backend resolves, where a bare name each would resolve by its own lookup.
  qualifiedCaseReads: Map[Int, String]
  /// The function type the checker gave a built-in member call's callee (`s.substring`),
  /// keyed by the call's `NodeId`: its parameters are what the call's arguments meet.
  builtinFnTyByNode: Map[Int, Type]
  /// The calls whose callee is a function value, keyed by the call's `NodeId`
  /// (D364).  Only `true` is stored; membership is the mark.
  indirectByNode: Map[Int, Bool]
  /// The signature each call to a declared function resolved against, keyed by
  /// the call's `NodeId` (D367): the parameters' names, types, modes and
  /// defaults, which the builder orders the arguments by.
  callSigByNode: Map[Int, ResolvedSignature]
  /// The member of an `extern type` each call resolved to (D365).
  externByNode: Map[Int, ExternCallSite]
  /// The declaration each name expression that is not a local resolved to,
  /// keyed by its `NodeId` (D368).
  refByNode: Map[Int, RefSite]
  /// The fields of the record or union case a constructor call built, as the
  /// parameters of a signature (names, types, defaults), keyed by the call's
  /// `NodeId` (D388).  Only non-generic constructions: a generic one waits for
  /// the generic-call step.
  ctorSigByNode: Map[Int, ResolvedSignature]
  /// The method each member call resolved to, keyed by the call's `NodeId`
  /// (D389), recorded beside `calleeByNode`.
  methodCallByNode: Map[Int, MethodCallSite]
  /// The type each pattern is matched at, keyed by the pattern's `NodeId`
  /// (docs/70 §6.3, D369): a binding's local has this type, a constructor
  /// pattern's payload is read from it.
  patTypes: Map[Int, Type]
  /// The union or enum case, or the record type, a constructor, record or
  /// bare-case pattern resolved to, keyed by the pattern's `NodeId` (D369).
  patSymByNode: Map[Int, SymbolId]
  /// The `PBinding` patterns the checker bound as a local rather than read as a
  /// bare case name (D369).  Only `true` is stored.
  patBindingNodes: Map[Int, Bool]
  /// The `match` expressions whose arms are proved to cover every value, keyed
  /// by the `match`'s `NodeId` (D369): a catch-all arm, or every case of a
  /// finite-case scrutinee covered by unguarded arms whose payloads match
  /// anything.  `false` says nothing was proved, never that a case is missing.
  matchExhaustive: Map[Int, Bool]
  /// Implicit conversions made explicit after the check, keyed like
  /// `recordCopySites` (see `Lyric.Parser.ArgConversionSite`): widenings
  /// the backends cannot see, and unsigned operands whose lowering depends
  /// on signedness (#7812).
  argConversionSites: Map[String, ArgConversionSite]
  /// Values of a generic type that flow into a place of the same type over
  /// a supertype of its type argument (`Result[English, E]` into a
  /// `Result[Greeter, E]` place, D211), keyed like `recordCopySites`, with
  /// the name of the helper in `covariantHelpers` that converts the value.
  /// A backend whose instantiations are distinct runtime types applies
  /// them after the check (`Lyric.Pipeline`).
  covariantSites: Map[String, String]
  /// The conversion functions `covariantSites` name, synthesized by the
  /// checker (`covariantHelperName`) for the file being checked.
  covariantHelpers: List[FunctionDecl]
  /// `covariantHelpers` by the source and target types they convert between.
  covariantHelperNames: Map[String, String]
  /// Stringified operands of a structured type (a record, union, enum,
  /// tuple, `List`, `Map`, `Set` or slice), keyed like `recordCopySites`, with
  /// the name of the function in `showHelpers` that renders the operand
  /// (D282).  `Lyric.Pipeline` wraps each in a call of it.
  showSites: Map[String, String]
  /// The rendering functions `showSites` name, synthesized by the checker
  /// (`showHelperName`) for the file being checked.
  showHelpers: List[FunctionDecl]
  /// `showHelpers` by the rendered type.
  showHelperNames: Map[String, String]
  /// Result types of qualified and method calls and of field reads, keyed
  /// like `recordCopySites`: evidence for `Lyric.Mono`, which cannot see the
  /// signatures of other packages' non-generic functions (D-progress-969) or
  /// the fields of a restored package's records, so `mapKeys(o.inner.m)`
  /// infers its type arguments from the checked type of `o.inner.m` (#7441).
  callResultTypes: Map[String, TypeExpr]
  /// The checked type of an unannotated `val`/`var`/`let`, keyed by
  /// `recordCopySiteKey` of the initializer's span, where a backend needs it
  /// spelled out.  `Lyric.Mono.desugarCheckedFile` writes it onto the binding
  /// as its annotation.  Two kinds of binding are recorded:
  ///   * one whose initializer is a function value: a backend that erases
  ///     function values to a uniform boxed delegate must know a call's
  ///     result type to unbox it, and cannot infer it from a lambda body that
  ///     reads captured locals (#7711);
  ///   * an open binding (`openBindingSites`) whose later uses fixed its type
  ///     arguments: a backend with reified generics (MSIL) must build
  ///     `List<Seed>`, not `List<object>`, where it is constructed (#7788).
  /// A tuple literal matched directly is recorded as an open binding's
  /// initializer is, keyed by the literal's span; Mono binds it to an
  /// annotated local (#7863).
  localBindingTypeSites: Map[String, TypeExpr]
  /// Each open binding, keyed by `recordCopySiteKey` of its initializer's
  /// span (see `OpenBindingSite`, #7788); a tuple literal matched directly,
  /// by its own span; a name a pattern binds to a sub-tuple holding open
  /// elements, by the name's span (#7863).
  openBindingSites: Map[String, OpenBindingSite]
  /// Calls to an imported generic with a type argument the arguments leave
  /// unsolved (see `UnsolvedCallSite`, D339), keyed by `recordCopySiteKey` of
  /// the callee's span.
  unsolvedCallSites: Map[String, UnsolvedCallSite]
  /// Each call that is an argument of a generic call, keyed by
  /// `recordCopySiteKey` of the argument call's span (see `CallParent`, D339).
  callParents: Map[String, CallParent]
  /// Constructions that are branches of an `if`/`match` used as a `?` operand
  /// (D380), keyed like `callParents`.
  operandBranchCtors: Map[String, Bool]
  /// The type expected of each call, keyed by `recordCopySiteKey` of the
  /// call's span, as `noteExpectedFlow` saw it (D339).
  callExpectedSeen: Map[String, Type]
  /// Each call through a function value, keyed by `recordCopySiteKey` of the
  /// call's span (see `Lyric.Parser.FuncValueCallSite`, #7716).
  funcValueCallSites: Map[String, FuncValueCallSite]
  /// Each name a tuple pattern binds, and the name a `for` over a generator
  /// binds, keyed by `recordCopySiteKey` of the binding's span (see
  /// `Lyric.Parser.TuplePatternBindingSite`, #7728, #7750).
  tuplePatternBindingSites: Map[String, TuplePatternBindingSite]
  /// Each list literal checked with no collection type expected of it,
  /// keyed by `recordCopySiteKey` of the literal's span (see
  /// `Lyric.Parser.ListLiteralTypeSite`, #7818).
  listLiteralTypeSites: Map[String, ListLiteralTypeSite]
  /// Each operand evaluated before an `await` or a `?` in the same
  /// expression whose type is a generic instantiation, each argument of
  /// a generic constructor that leaves its own type open (#7844), and each
  /// operand of `?` built at an instantiation its context would otherwise
  /// give it (#8181), keyed by `recordCopySiteKey` of the operand's span (see
  /// `Lyric.Parser.HoistOperandTypeSite`, #7823).
  hoistOperandTypeSites: Map[String, HoistOperandTypeSite]
  /// Each `?` operand that fixes no success type (`Err(error = x)?`,
  /// `None?`) and has none expected yet, keyed like `hoistOperandTypeSites`:
  /// what consumes the value gives it one (#8181).
  openPropagateOperands: Map[String, OpenPropagateOperand]
  /// The never-taken instantiation each operand left in
  /// `openPropagateOperands` takes on a native build, keyed like
  /// `hoistOperandTypeSites` (see `collectPropagateFallbacks`, #8181).
  propagateFallbackSites: Map[String, HoistOperandTypeSite]
  /// Each `?` whose operand's error type widens to the enclosing function's
  /// (`Int` into a `Result[_, Long]`), keyed by `recordCopySiteKey` of the
  /// `?` expression's span: the conversion method (`toLong`) the lowering
  /// applies to the re-wrapped error (#8181).
  propagateErrWidenings: Map[String, PropagateErrWidening]
  /// Each call whose arguments must be evaluated into temporaries to run in
  /// source order (D171), keyed by `recordCopySiteKey` of the call's span
  /// (see `Lyric.Parser.ArgOrderSite`).
  argOrderSites: Map[String, ArgOrderSite]
  /// The type expected of a method call's result, keyed by
  /// `recordCopySiteKey` of the call's span, while the call is checked
  /// against it: the hoisted receiver's type can come from it (#7844).
  methodCallResultExpected: Map[String, Type]
  /// One frame per lambda being checked with no expected return type: the
  /// types of the values its `return` statements produce.  A lambda body that
  /// ends in `return` has the type `Never`; its function type's result is the
  /// type of the returned values (`inferLambda`).
  lambdaReturnFrames: List[List[Type]]
  /// The result type expected of each enclosing lambda without a closed declared
  /// one (`TyError` when it has none), parallel to `lambdaReturnFrames`: a
  /// `return e` in its body takes it as the expected type of `e` (D381).
  lambdaExpectedReturns: List[Type]
  /// The type arguments of each call to a generic function whose type
  /// arguments are all closed, keyed by `recordCopySiteKey` of the callee's span
  /// (see `Lyric.Parser.GenericCallTypeArgsSite`, #7865).
  genericCallTypeArgSites: Map[String, GenericCallTypeArgsSite]
  /// The type arguments of the generic call at a `NodeId`, one per generic of the callee
  /// in order (docs/70 6.3, D394): only a call with no value generic parameter whose
  /// arguments are closed or mention only the enclosing function's own parameters.
  genericArgsByNode: Map[Int, List[Type]]
  /// Each call to a generic dot-named function (`func Box.get[T](self: in
  /// Box[T])`), written as a method call (`b.get()`) or through its type
  /// (`Box.get(b)`), keyed by `recordCopySiteKey` of the callee's span.
  /// `Lyric.Pipeline` rewrites such a call into a plain call of the
  /// function, which `Lyric.Mono` specialises (#8173).
  dottedGenericCallSites: Map[String, DottedGenericCall]
  /// Each call of a dot-named function with an `out`/`inout` parameter
  /// (#8179), and each method call of one on a primitive receiver (#8217),
  /// keyed by `recordCopySiteKey` of the callee's span: `Lyric.Pipeline`
  /// rewrites it into a plain call of the function.
  byRefDotCallSites: Map[String, ByRefDotCall]
  /// Each dot-named function declared through a type alias (`func Num.neg`
  /// for `alias Num = Int`), keyed `<package>|<declared name>`, to the name
  /// it is registered and compiled under, the aliased type's (`Int.neg`,
  /// #8217): `Lyric.Pipeline` renames the declaration.
  dotNameRenames: Map[String, String]
  /// Each bare identifier pattern in a `match` arm that names a union or
  /// enum case rather than binding a name, keyed by `recordCopySiteKey` of
  /// the pattern's span.  `Lyric.SelfFields` reads it: such a pattern hides
  /// no field of a member's type (#8264).
  casePatternSites: Map[String, Bool]
  /// The enum a bare case-name pattern matches (`case Select ->` against a
  /// `WidgetKind`), keyed by `recordCopySiteKey` of the pattern's span, as
  /// `<originPackage>.<EnumName>`.  A backend that erases an enum to its
  /// ordinal resolves a bare case name bundle-wide, first enum wins; the
  /// pipeline qualifies the pattern from this table instead (#8421).
  enumCasePatternSites: Map[String, String]
  /// The types each lambda's unannotated parameters took from the function
  /// type it was checked against, keyed by `recordCopySiteKey` of the lambda's
  /// span (see `Lyric.Parser.LambdaParamTypesSite`, #7865).
  lambdaParamTypeSites: Map[String, LambdaParamTypesSite]
  /// Whether each lambda's checked type returns `Unit`, keyed by
  /// `recordCopySiteKey` of the lambda's span: `true` when every check of the
  /// lambda gave it a `Unit` result, `false` when one did not.  `Lyric.Mono`
  /// ends the body of each `true` lambda in `()`, so every backend builds it as
  /// the `Unit`-returning function its type is, wherever it is copied
  /// (#8299).
  lambdaUnitSites: Map[String, Bool]
  /// The checked type of each unannotated module `val` the destructuring
  /// desugaring synthesized, keyed by its name; `annotateModuleVals` writes
  /// it onto the declaration (#7763).
  moduleValTypes: Map[String, TypeExpr]
  /// Span keys (`recordCopySiteKey`) of the calls whose resolved callee is a
  /// generator (a yield-bearing `async func`), written by the `ECall` arm
  /// from the signature the call actually binds to.  A `for` over a call
  /// consults it to decide whether the call's type is the loop's element
  /// type (#7771): a same-named method, type-associated function or local
  /// function value never counts.
  generatorCallSites: Map[String, Bool]
  /// How each extern type's host type iterates, keyed by the `clrName` its
  /// `extern type` spells (D302).  Filled by the backend bridge before the
  /// check from host metadata; a `for` over an extern type of no type
  /// parameters or of two or more consults it.  An absent key means the
  /// bridge could not say (a check with no references): the loop variable is
  /// then left unchecked rather than guessed.
  externIterElems: Map[String, ExternIterInfo]
  /// The bridge's lazy answer for an extern type `externIterElems` lacks: a
  /// 0/1-element list holding the resolver (the `scopePkg` idiom).
  externIterResolver: List[ExternIterResolver]
  /// Span keys (`recordCopySiteKey`) of the `for` iterables whose extern type
  /// the checker typed from `externIterElems`, each with the iterable's start
  /// offset: `Lyric.Mono` marks the loop for the backends and binds its loop
  /// variable through a local annotated with the element type (D302).
  externHostLoopSites: Map[String, Int]
  /// One entry per enclosing lenient first pass of a deferred call argument
  /// (the scratch-diagnostics pass of `ECall`, A2 / #7865).  A call checked
  /// inside one skips its own lambda-argument second pass: the enclosing
  /// argument is re-checked against its expectation anyway, which re-runs this
  /// call with both passes, so repeating the second pass here made nested
  /// lambda arguments cost 2^depth checks (#7879).
  lenientArgDepth: List[Int]
  /// Span keys (`recordCopySiteKey`) of the calls whose resolved callee is
  /// one of the stdlib's evidence-free collection constructors
  /// (`Std.CollectionsHost.newList` / `newListWithCapacity` / `newMap`),
  /// written by the `ECall` arm from the signature the call binds to.  An
  /// unannotated binding initialized by one is open (#7788); a same-named
  /// function of another package never is (#7801).
  emptyCollectionCtorSites: Map[String, Bool]
  /// Span keys (`recordCopySiteKey`) of the expressions that are the callee of
  /// a call, written before the callee is typed.  The silent-`TyError` gate
  /// exempts them: the call is typed from the signature, not from the callee
  /// expression, until the TIR builder carries a `Callee` (D338, D341).
  calleePositionSites: Map[String, Bool]
  /// The expressions typed `TyError` with no diagnostic added while they were
  /// typed and that are not a callee, keyed by `recordCopySiteKey` plus the
  /// expression form.  `reportSilentTyErrors` reports them (D341).
  silentTyErrorSites: Map[String, SilentTyErrorSite]
  /// Span keys (`recordCopySiteKey`) of the calls whose resolved callee is an
  /// `async func` (not a generator), written by the `ECall` arm from the
  /// signature the call binds to.  A direct call to an async function awaits
  /// in place (docs/01 §7.1); `Lyric.Propagate` makes that await explicit on
  /// targets whose lowering needs it (#7838).
  asyncCallSites: Map[String, Bool]
  /// The calls whose resolved callee is an `@io` function or a protected
  /// type's `entry`, keyed like `asyncCallSites` and written by the same
  /// arm (D149).  `Lyric.Pipeline` reports them in a package that may not
  /// do I/O (Y0003, Y0008).
  effectCallSites: Map[String, EffectCallSite]
  /// Module-level values that are shared mutable state (D149): a collection
  /// or other extern host object, or a protected-type instance.
  /// `Lyric.Pipeline` reports them in a package that may not do I/O (Y0007).
  mutableModuleVals: List[MutableModuleVal]
  /// The `spawn` rules (D404).  `sendFnStack` holds the key (`sendFnKey`) of
  /// the function whose body is being checked; `sendCallEdges` maps it to
  /// the keys of the functions its body calls, `sendModuleReads` to the
  /// module-level values of a non-`Send` type it reads, `sendCallInfo` holds
  /// each resolved call's callee and argument types by the call's span, and
  /// `sendSpawns` every spawned call, for T0226 once every body is checked.
  sendFnStack: List[String] = newList()
  sendFnNames: Map[String, String] = newMap()
  sendCallEdges: Map[String, List[String]] = newMap()
  sendModuleReads: Map[String, List[SendModuleRead]] = newMap()
  sendCallInfo: Map[String, SendCallInfo] = newMap()
  sendSpawns: List[SendSpawnSite] = newList()
  /// Whether the package being checked is annotated `@axiom`, where
  /// `@sendable` may be asserted (T0227).
  sendAxiomPackage: List[Bool] = newList()
  /// The ids of the types some declaration marks `@sendable`, and the
  /// symbol count they were collected at (`declaredSendable` rebuilds the set
  /// when more symbols have been added since).
  sendableIds: Map[String, Bool] = newMap()
  sendableIdsAt: List[Int] = newList()
  /// The declaring package and name (`Pkg.Sub.Name`) of the record, union,
  /// opaque, protected or distinct type each field-access or method-call receiver
  /// has, keyed like
  /// `recordCopySites` by the receiver's span.  The JVM backend erases
  /// generics, so a receiver read out of a generic container or a generic
  /// call is statically `Object` there; this is the type it narrows to
  /// (#7378).  Also keyed by the span of each union-case pattern (never an
  /// expression's span): the union the pattern matches, which the JVM
  /// resolves the case name in before the enclosing package's unions (#7761).
  memberRecvClasses: Map[String, String]
  /// The callee each method call resolved to, keyed by `methodCallSiteKey`
  /// of its callee (`Lyric.Parser.methodCallTargetCode`: its parameter count
  /// with the receiver not counted, negated for a dot-named function), for
  /// every call that leaves out a defaulted argument or resolves to a
  /// dot-named function.  A backend looks the callee up by this entry, not
  /// by the number of arguments written, so the call binds to the overload
  /// the checker chose (#7828), and to a dot-named function even when the
  /// type has a same-named method (#8098).
  methodCallArities: Map[String, Int]
  /// The first symbol declaring each type id, keyed by the id, filled lazily
  /// by `symTableTypeSymbolOf` as symbols are appended.
  typeSymbolsById: Map[String, Symbol]
  /// One entry per symbol already folded into `typeSymbolsById` (its count is
  /// the index cursor).
  typeSymbolsIndexed: List[Int]
  /// The resolver's method declarations by `<package>|<name>|<span>`, and how
  /// many of its declarations are indexed (D365).
  methodDeclBySpan: Map[String, List[SymbolId]]
  methodDeclIndexed: List[Int]
  /// The `SymbolId` of each type `Std.CollectionsHost` declares (`List`, `Map`,
  /// `MapKeyCollection`, `MapValueCollection`, ...), keyed by name, filled
  /// lazily by `symTableStdCollectionsHostTypeId` as symbols are appended
  /// (#7765).
  stdCollectionsHostTypeIds: Map[String, SymbolId]
  /// A one-element cursor: how many of `symbols` have been folded into
  /// `stdCollectionsHostTypeIds`.
  stdCollectionsHostIndexed: List[Int]
  /// Every operator applied to distinct-typed operands, keyed by
  /// `recordCopySiteKey` of the binop's span: `arith:<T>.from` for derived
  /// arithmetic (`a + b` via `derives Add`), `cmp` for `==`/`!=` and the
  /// derived comparisons.  A distinct value is a wrapper on the managed
  /// targets, so `Lyric.ContractElaborator.lowerDistinctOps` rewrites each
  /// site through `.value` and `T.from`, which also re-checks a range
  /// subtype's result (#7361, #7226).
  distinctOpSites: Map[String, String]
  /// A compound assignment (`c += d`) whose target is distinct-typed, keyed
  /// by the statement's span, mapped to `<T>.from`.
  distinctCompoundSites: Map[String, String]
  /// Derived component-wise arithmetic on a homogeneous numeric record
  /// (`a + b` on a `Vec3` that derives `Add`, D155), keyed by the binop's
  /// span, or by the statement's span for `a += b`.  Lowered by
  /// `Lyric.ContractElaborator.lowerRecordArith`.
  recordArithSites: Map[String, RecordArithSite]
  recordEqSites: Map[String, RecordEqSite]
  /// `==` / `!=` on two `array[N, T]` operands (D167), keyed by the binop's
  /// span.
  arrayEqSites: Map[String, ArrayEqSite]
  wrapEqSites: Map[String, WrapEqSite]
  /// One entry per `buildEqShape` call in progress: the nesting across the
  /// record and array sites it builds, which restart their own depth.
  eqShapeNesting: List[Int]
  /// One entry per value-generic function body being checked (D167 item 6):
  /// an array whose length is a value generic parameter has no length there,
  /// and each specialisation is checked again with the length bound.
  valueGenericBodies: List[Int]
  /// The value generic parameters a call binds from its array arguments'
  /// lengths, keyed by the callee's span, for `Lyric.Mono`.
  valueGenericCallSites: Map[String, Map[String, Int]]
  /// Values flowing into an inline range type at a position nothing else
  /// checks, keyed by the value's span (`RangeCheckSite`, #8031).
  rangeCheckSites: Map[String, RangeCheckSite]
  /// Compound assignments (`r.f += 1`) whose target is a range-refined
  /// field or element, keyed by the assignment's span (#8031).
  rangeCompoundSites: Map[String, RangeCheckSite]
  /// Every `a[i]` on an `array[N, T]` (D167), keyed by the index
  /// expression's span.
  arrayIndexSites: Map[String, ArrayIndexSite]
  /// `a.length` on an `array[N, T]`, keyed by the member expression's span,
  /// mapped to `N`.
  arrayLenSites: Map[String, Int]
  /// `a.toSlice()`, keyed by the span of the `a.toSlice` member expression.
  arraySliceSites: Map[String, ArraySite]
  /// The iterable of a `for x in a` over an array, keyed by its span.
  arrayForSites: Map[String, ArraySite]
  /// A place read (`a`, `r.f`, `xs[i]`) of array type, keyed by its span:
  /// storing it anywhere copies it (D167).  A read whose consumer only
  /// inspects the array (an index receiver, `.length`, an `==` operand, an
  /// assignment target) is removed again.
  arrayCopySites: Map[String, ArraySite]
  /// The place reads (by span) no consumer ever stores, so none is copied;
  /// kept apart from `arrayCopySites` because an expression the checker
  /// infers again (a scratch inference of a receiver) is recorded again.
  arrayCopyExempt: Map[String, Bool]
  /// The `var` declarations of array type with no initializer in a value-generic body whose length is the unresolved `N`, by span: the
  /// AST path records their zero value again when it checks the specialisation that binds `N`, and the typed IR, which builds the
  /// generic body itself, reads them to give the declaration an `XZeroValue` (D1235).
  arrayZeroGenericSites: Map[String, Bool]
  /// The place reads of array type in a value-generic body whose length is the unresolved `N`, by span: copy sites the AST
  /// path records again when it checks the specialisation that binds `N`, which the typed IR builds from the generic body
  /// itself and so needs at the generic span.  Removed like `arrayCopySites` when no consumer stores the read.
  arrayCopyGenericSites: Map[String, Bool]
  /// The resolved length of each `array[N, T]` type expression of the file
  /// whose `N` is a constant or an expression rather than a literal, keyed by
  /// `recordCopySiteKey` of the type expression; the pipeline rewrites each to
  /// its literal before a backend runs.  `arrayLenPkg` names the file's own
  /// package: a type expression resolved in another package's scope (an
  /// imported record's field) has a span of another file and is not recorded.
  arrayTypeLens: Map[String, Int]
  arrayLenPkg: List[String]
  /// Non-empty when the check is for a backend that erases `Char` to the same
  /// machine integer as `Int` and keeps no static types (native, #9089): each
  /// stringified operand whose checked type is `Char` is then recorded in
  /// `argConversionSites` as the identity `.toChar()` (`recordCharOperand`).
  markCharOperands: List[Bool]
  /// The zero value of an initializer-less array-typed local (keyed by the
  /// statement's span) or of an array-typed field with no default (keyed by
  /// the field declaration's span).
  arrayZeroSites: Map[String, Expr]
  /// The zero-valued named arguments a record construction leaves out,
  /// keyed by the construction's span (D167, #8042).
  arrayCtorZeroArgs: Map[String, List[CallArg]]
  /// The `array[N, T]` each bracket literal typed as an array builds, keyed
  /// by the literal's span: a backend with typed primitive arrays builds it
  /// through `arrayOfIntrinsic` (#8041).
  arrayLiteralSites: Map[String, TypeExpr]
  /// The result type of each `b.withPointer(f)` / `b.withMutPointer(f)` call, by
  /// the call's span, for `lowerArrays` to bind the closure to an annotated
  /// `val` (D187): the backends need a closure literal's function type.
  bufferPointerSites: Map[String, TypeExpr]
  /// Each construction of a value-generic record (D169), keyed by the call's
  /// span: the value arguments of the instance it builds, in parameter order,
  /// as a literal length or the name of an enclosing value generic
  /// parameter.  The middle end spells them on the call before
  /// monomorphisation, so a specialised body's constructions are concrete.
  valueRecordCtorSites: Map[String, List[TypeArg]]
  /// Each construction of a case of a union with value generic parameters,
  /// keyed by the construction's span, at the instance it is typed as
  /// (#8149).  Native specialises such a union per length, so the middle end
  /// names the specialisation on each construction.
  valueUnionCtorSites: Map[String, ValueUnionCtorSite]
  /// A value-generic record's length argument written as a constant
  /// (`Grid[Width, 2]`), keyed by the argument's span: its value.
  valueTypeArgSites: Map[String, Int]
  /// Integer arithmetic that can overflow (D163), keyed by span:
  /// `add:<T>` / `sub:<T>` / `mul:<T>` for a binop, `neg:<T>` for unary
  /// minus, `compound:<T>` for `x += y` / `-=` / `*=` (keyed by the
  /// statement), and `wrap:<T>` for a `.wrappingAdd(...)`-style call.  `<T>` is
  /// `Int`, `Long`, `UInt`, `ULong` or `Byte`.  Lowered by
  /// `Lyric.ContractElaborator.lowerOverflowChecks`.
  overflowSites: Map[String, String]
  /// For a `compound:<T>` site whose target is not a side-effect-free path,
  /// the types of its receiver and index temporaries (D163).
  overflowCompoundTemps: Map[String, CompoundTemps]
  /// The package whose bare-name lookups obey its file's import list
  /// (docs/01 §9.2, #7463), boxed as a 0/1-element list; empty = no
  /// restriction.  Set for the file being checked only: an imported
  /// package's signatures were checked under the same rule when that
  /// package was itself compiled.
  importRulePkg: List[String]
  /// One entry while a pass after the check resolves a type the checker spelled itself (`symTableLiftQualifiedRule`).
  qualifiedRuleLifted: List[Bool]
  /// The file whose scope is entered, boxed as a 0/1-element list; empty =
  /// the package union (`symTableEnterFile`).
  curFile: List[Int]
  /// T0219: names a file uses that only a sibling file's import makes
  /// visible, keyed `<fileId>|<name>` so each is reported once per file.
  siblingImportKeys: Map[String, Bool]
  siblingImportErrors: List[Diagnostic]
  /// The `String` method surface of the target being checked for (one slot,
  /// empty while unset, which is `SMSUnchecked`).
  stringSurface: List[StringMethodSurface]
  /// The native target's FFI intrinsic types (`NativePtr`, `NativeWeak`,
  /// docs/01 §11.6), by name, when the file is checked for `--target
  /// native`; empty for every other target, which has no representation for
  /// them.
  nativeIntrinsicTypes: Map[String, SymbolId]
  /// SymbolId interning (docs/70 §4.2): DefPath key -> id, and by id - 1
  /// the key of each id ("" for one no DefPath names).
  /// The DefPath interner, shared with the resolver (docs/70 §4.2).
  interner: DefPathInterner
  /// The resolver's context for the checked package (docs/70 phase 2c, D314):
  /// bare names are answered from it.
  resolveCtx: List[ResolverContext]
  /// The span of the item being checked, for a diagnostic with no node of its own.
  curItemSpan: List[Span]
  /// Symbols indexed by the DefPath id the resolver gives their declaration
  /// (`toString(SymbolId.id)`), newest registration winning; `defIdIndexed`
  /// counts the symbols already indexed.
  symByDefId: Map[String, Symbol]
  symByDefIdName: Map[String, Symbol]
  defIdIndexed: List[Int]
  /// Resolutions of a bare name per file (`<file>|<name>`): an index into
  /// `resolutionList`.
  resolutionIndex: Map[String, Int]
  resolutionList: List[Resolution]
}

/// An expression typed `TyError` with no diagnostic (D341).
pub record SilentTyErrorSite {
  /// The expression form (`exprKindTag`).
  kind: String
  span: Span
}

/// An unannotated local binding whose initializer builds an empty
/// collection or `None` (`newList()`, `newListWithCapacity(n)`, `newMap()`,
/// `None`, #7788).  Nothing at the initializer fixes its type arguments, so
/// it types as `List[<error>]` / `Option[<error>]` and every later use is
/// accepted leniently.  Its uses do fix them, and are recorded here: a sink is
/// a position with a declared type the binding flows into (a call argument, a
/// returned or trailing value, a typed binding's initializer, a constructor
/// field, an assignment's value); a store is a value put into it
/// (`xs.add(x)`, `xs.add(i, x)`, `m.add(k, v)`, `xs[i] = x`, `o = Some(x)`).
/// `resolveOpenBindingSites` turns them into the binding's annotation.  Each
/// `List` field is a mutable 0/1-element box.
/// A call to an imported generic whose arguments left a type argument
/// unsolved (D339), keyed in `SymbolTable.unsolvedCallSites` by
/// `recordCopySiteKey` of the callee's span.  The call's expected type, a
/// recorded `genericCallTypeArgSites` entry or an open binding fixes it later;
/// `reportUnsolvedTypeArgs` reports what is still open at the end of the file.
pub record UnsolvedCallSite {
  fname: String
  /// The type parameters of the call's type-argument list left open.
  unsolved: List[String]
  /// The callee's generics (type and value) and declared result, to unify
  /// against the call's expected type.
  generics: List[String]
  returnTy: Type
  /// `recordCopySiteKey` of the whole call's span, the key of an open
  /// binding that has the call as its initializer.
  callKey: String
  span: Span
  /// The generic names in scope at the call; a solution may mention only these
  /// (the callee's own type parameters solve nothing).
  callerGenerics: List[String]
  /// The checker cannot tell whether the call is unsolved: an argument it
  /// typed `TyError`, or an open binding it passes. Never reported.
  indeterminate: Bool
  /// A constructor call (`Ok(value = 7)`), not a function call: an open
  /// binding that holds it counts as fixing it only once the binding got an
  /// annotation. Both are the error T0224 (D353, D381).
  ctor: Bool
  /// The callee's type arguments as the arguments bound them, one per generic
  /// with a hole where they bound none (empty when the checker cannot say, as
  /// for a method).  The expected type's solution fills the holes when the
  /// end of the file records the call's type arguments for the monomorphiser.
  argTargs: List[Type] = newList()
  /// The callee's value generic parameters, which are not type arguments.
  valueGenerics: List[String] = newList()
}

/// A call that is an argument of a generic call (D339): the parent's callee,
/// its type arguments as the arguments bound them (holes left), and the
/// parameter the argument fills. The argument's expected type is that
/// parameter once the parent's own expected type has solved its holes.
pub record CallParent {
  parentKey: String
  generics: List[String]
  returnTy: Type
  ownTargs: List[Type]
  paramTy: Type
}

pub record OpenBindingSite {
  /// The initializer's span; the resolved annotation carries it, so
  /// `Lyric.Mono.desugarCheckedFile` finds the binding it belongs to.
  initSpan: Span
  /// The type the initializer inferred: the constructor, with holes.
  initTy: Type
  /// The first sink's type, and its source spelling.
  sinkTy: List[Type]
  sinkTe: List[TypeExpr]
  /// The type the first store fixes, and its source spelling.
  storeTy: List[Type]
  storeTe: List[TypeExpr]
  /// Non-empty once two sinks, or two stores, disagree.
  sinkConflict: List[Bool]
  storeConflict: List[Bool]
  /// A tuple literal's site (#7855): `(None, 5)`, `(newList(), (None, 1))`.
  /// Each element whose type is open is itself an open site: an element
  /// the site owns (an evidence-free construction), or an open local the
  /// literal holds.  `childKeys[i]` is that site's key and `childPaths[i]`
  /// its position, the element index at each nesting level (`[1, 0]`).  A type recorded
  /// for the tuple is recorded for each child at its position, a name a
  /// tuple pattern binds to a child's position is bound open to the child,
  /// and the tuple's annotation is its own type with each child's resolved
  /// type in place.  Empty for any other site.
  childKeys: List[String]
  childPaths: List[List[Int]]
  /// The tuple site owning this element's site, or "".  Only the tuple's
  /// annotation is written; an element has no binding of its own.  A site
  /// for a name bound to a sub-tuple (`inner` in `val (inner, n) = t`) is
  /// owned by the site it was bound from, and its children are that site's
  /// children under the name's position (#7863).
  parentKey: String
  /// The elements of the tuple the await / `?` hoist binds one by one, with
  /// their positions, and the enclosing function's type parameters: the
  /// resolved annotation records each one's type at its position in
  /// `SymbolTable.hoistOperandTypeSites`, which the checker could not do
  /// while nothing fixed it (#7823).
  hoistExprs: List[Expr]
  hoistPaths: List[List[Int]]
  typeParams: List[String]
  /// Each name a tuple pattern binds at a child's position (its pattern's
  /// span, and the position): once the tuple is typed, the name is recorded
  /// in `SymbolTable.tuplePatternBindingSites` at its element's type (#7728),
  /// so a backend that erases the element (the JVM) reads it at that type.
  patSpans: List[Span]
  patPaths: List[List[Int]]
  /// A name a `match` arm's constructor pattern binds to a payload typed by a
  /// type parameter of an open union value (`case Err(e)` on `val r = Ok(value = true)`)
  /// is open to that type argument (#8250).  `argKeys[i]` is the site of the
  /// name bound to type argument `argIdx[i]` of this site's type; its sink or
  /// store type fixes that argument, and `resolveOpenBindingSites` folds the
  /// fixed arguments into this site's own type.  Empty for any other site.
  argKeys: List[String]
  argIdx: List[Int]
}

pub record ImplPair {
  target: SymbolId
  iface: SymbolId
  /// The interface's type arguments as the impl writes them (`impl[T] Holder[T] for Box[T]`
  /// gives `[T]`), and the target type's own (`[T]`): a generic interface's default method is
  /// instantiated at the first, with the target's parameters taken from a receiver's arguments.
  ifaceArgs: List[Type] = newList()
  targetArgs: List[Type] = newList()
}

/// One method signature attached to a nominal type — a record-body method
/// (`RMFunc`, leading `self` dropped), an `impl` block method (`IMplFunc`,
/// receiver implicit), or an interface member (`IMSig`/`IMFunc`).  The stored
/// `sig` is the *call-facing* signature: its params never include the
/// receiver, so a call site validates `x.m(a, b)`'s two arguments directly
/// against `sig.params` (docs/59 A4).
pub record MethodEntry {
  owner: SymbolId
  ownerName: String
  /// The owning type's generic parameter names (`Box[T]` → `["T"]`), so a
  /// call site can substitute the receiver's type args into `sig`.
  ownerGenerics: List[String]
  name: String
  sig: ResolvedSignature
}

pub func newSymbolTable(): SymbolTable {
  newSymbolTableWith(newDefPathInterner())
}

/// A table whose DefPath interner is `interner`: shared by the tables of a bundle's packages.
pub func newSymbolTableWith(interner: in DefPathInterner): SymbolTable {
  val stdCollectionsHostIndexed: List[Int] = newList()
  stdCollectionsHostIndexed.add(0)
  SymbolTable(
    symbols = newList(),
    stringSurface = newList(),
    scopePkg = newList(),
    scopeImports = newList(),
    impls = newList(),
    importedOpaqueNames = newMap(),
    unionDeclIndex = newMap(),
    unionDeclList = newList(),
    externDelegateFlags = newMap(),
    methodSigs = newList(),
    methodSigIndex = newMap(),
    memberCompleteTypes = newMap(),
    duplicatedPackages = newList(),
    externBlockMembers = newMap(),
    externBlockPackages = newMap(),
    externPathPackages = newMap(),
    symbolPackages = newMap(),
    symbolPackageMembers = newMap(),
    packageImports = newMap(),
    packageReexports = newMap(),
    recordCopySites = newMap(),
    invariantCtorSites = newMap(),
    funcRefSites = newMap(),
    funcRefCallees = newMap(),
    ownFuncValueSites = newMap(),
    typeArgCalleeSites = newMap(),
    calleeSites = newMap(),
    exprTypes = newMap(),
    calleeByNode = newMap(),
    builtinByNode = newMap(),
    sharedCaseOwners = newList(),
    qualifiedCaseReads = newMap(),
    builtinFnTyByNode = newMap(),
    indirectByNode = newMap(),
    callSigByNode = newMap(),
    externByNode = newMap(),
    refByNode = newMap(),
    ctorSigByNode = newMap(),
    methodCallByNode = newMap(),
    patTypes = newMap(),
    patSymByNode = newMap(),
    patBindingNodes = newMap(),
    matchExhaustive = newMap(),
    argConversionSites = newMap(),
    covariantSites = newMap(),
    covariantHelpers = newList(),
    covariantHelperNames = newMap(),
    showSites = newMap(),
    showHelpers = newList(),
    showHelperNames = newMap(),
    callResultTypes = newMap(),
    localBindingTypeSites = newMap(),
    openBindingSites = newMap(),
    unsolvedCallSites = newMap(),
    callParents = newMap(),
    operandBranchCtors = newMap(),
    callExpectedSeen = newMap(),
    funcValueCallSites = newMap(),
    tuplePatternBindingSites = newMap(),
    listLiteralTypeSites = newMap(),
    hoistOperandTypeSites = newMap(),
    openPropagateOperands = newMap(),
    propagateFallbackSites = newMap(),
    propagateErrWidenings = newMap(),
    argOrderSites = newMap(),
    methodCallResultExpected = newMap(),
    lambdaReturnFrames = newList(),
    lambdaExpectedReturns = newList(),
    genericCallTypeArgSites = newMap(),
    genericArgsByNode = newMap(),
    dottedGenericCallSites = newMap(),
    byRefDotCallSites = newMap(),
    dotNameRenames = newMap(),
    casePatternSites = newMap(),
    enumCasePatternSites = newMap(),
    lambdaParamTypeSites = newMap(),
    lambdaUnitSites = newMap(),
    moduleValTypes = newMap(),
    generatorCallSites = newMap(),
    externIterElems = newMap(),
    externIterResolver = newList(),
    externHostLoopSites = newMap(),
    lenientArgDepth = newList(),
    emptyCollectionCtorSites = newMap(),
    calleePositionSites = newMap(),
    silentTyErrorSites = newMap(),
    asyncCallSites = newMap(),
    effectCallSites = newMap(),
    mutableModuleVals = newList(),
    memberRecvClasses = newMap(),
    methodCallArities = newMap(),
    typeSymbolsById = newMap(),
    typeSymbolsIndexed = newList(),
    methodDeclBySpan = newMap(),
    methodDeclIndexed = newList(),
    stdCollectionsHostTypeIds = newMap(),
    stdCollectionsHostIndexed = stdCollectionsHostIndexed,
    distinctOpSites = newMap(),
    distinctCompoundSites = newMap(),
    recordArithSites = newMap(),
    recordEqSites = newMap(),
    arrayEqSites = newMap(),
    wrapEqSites = newMap(),
    eqShapeNesting = newList(),
    valueGenericBodies = newList(),
    valueGenericCallSites = newMap(),
    rangeCheckSites = newMap(),
    rangeCompoundSites = newMap(),
    arrayIndexSites = newMap(),
    arrayLenSites = newMap(),
    arraySliceSites = newMap(),
    arrayForSites = newMap(),
    arrayCopySites = newMap(),
    arrayCopyExempt = newMap(),
    arrayZeroGenericSites = newMap(),
    arrayCopyGenericSites = newMap(),
    arrayTypeLens = newMap(),
    arrayLenPkg = newList(),
    markCharOperands = newList(),
    arrayZeroSites = newMap(),
    arrayCtorZeroArgs = newMap(),
    arrayLiteralSites = newMap(),
    bufferPointerSites = newMap(),
    valueRecordCtorSites = newMap(),
    valueUnionCtorSites = newMap(),
    valueTypeArgSites = newMap(),
    overflowSites = newMap(),
    overflowCompoundTemps = newMap(),
    importRulePkg = newList(),
    qualifiedRuleLifted = newList(),
    curFile = newList(),
    siblingImportKeys = newMap(),
    siblingImportErrors = newList(),
    nativeIntrinsicTypes = newMap(),
    interner = interner,
    resolveCtx = newList(),
    curItemSpan = newList(),
    symByDefId = newMap(),
    symByDefIdName = newMap(),
    defIdIndexed = newList(),
    resolutionIndex = newMap(),
    resolutionList = newList()
  )
}

/// The `SymbolId` of the declaration at `path`: the same id for every
/// registration of it in this compilation (docs/70 §4.2).
pub func symTableInternDefPath(tbl: in SymbolTable, path: in DefPath): SymbolId {
  internDefPath(tbl.interner, path)
}

/// A fresh `SymbolId` for a declaration with no DefPath: one registered with
/// no package (the checker's flat `checkWithImports` form), whose identity is
/// its registration.
pub func symTableFreshSymbolId(tbl: in SymbolTable): SymbolId {
  freshSymbolId(tbl.interner)
}

/// The DefPath key `id` was interned from, or `None` for an id no DefPath
/// names (a fresh id, or a built-in type's).
pub func symTableDefPathKeyOf(tbl: in SymbolTable, id: in SymbolId): Option[String] {
  defPathKeyOf(tbl.interner, id)
}

/// The `SymbolId` of the type `name` that package `pkg` declares: interned
/// from its DefPath, or fresh when `pkg` is "" (no package context).
pub func symTableTypeSymbolId(tbl: in SymbolTable, pkg: in String, name: in String): SymbolId {
  if pkg.length == 0 {
    symTableFreshSymbolId(tbl)
  } else {
    symTableInternDefPath(tbl, typeDefPath(pkg, name))
  }
}

/// The resolver id of the method `name` that package `pkg` declares at `span`: a
/// record-body, `impl` or interface method, which no dot-named function stands
/// for.  `None` when the resolver has no such method, or two files of the
/// package declare a method of that name at the same offsets.
pub func symTableMethodDeclId(
  tbl: in SymbolTable, pkg: in String, name: in String, span: in Span, owner: in String
): Option[SymbolId] {
  if tbl.resolveCtx.count == 0 {
    return None
  }
  val decls = tbl.resolveCtx[0].tbl
  if tbl.methodDeclIndexed.count == 0 {
    tbl.methodDeclIndexed.add(0)
  }
  var done = tbl.methodDeclIndexed[0]
  while done < decls.decls.count {
    val d = decls.decls[done]
    match d.kind {
      case SKMethod -> {
        val key = d.pkg + "|" + d.name + "|" + spanKey(d.span)
        match mapGet(tbl.methodDeclBySpan, key) {
          case Some(ids) -> ids.add(d.id)
          case None -> {
            val ids: List[SymbolId] = newList()
            ids.add(d.id)
            tbl.methodDeclBySpan.add(key, ids)
          }
        }
      }
      case _ -> ()
    }
    done = done + 1
  }
  tbl.methodDeclIndexed[0] = done
  match mapGet(tbl.methodDeclBySpan, pkg + "|" + name + "|" + spanKey(span)) {
    case Some(ids) -> if ids.count == 1 {
      Some(value = ids[0])
    } else if owner.length > 0 {
      // Synthesized members (a `@stubbable` interface's stub `impl`) carry the span of the
      // member they stand for, so two declarations share a key: the one owned by the
      // receiver's type is the callee.
      val want = spanKey(span)
      var found: Option[SymbolId] = None
      var n = 0
      for d in decls.decls {
        match d.kind {
          case SKMethod -> if d.pkg == pkg and d.name == name and spanKey(d.span) == want and d.path.segments.count > 0 and d.path.segments[0] == owner {
            found = Some(value = d.id)
            n = n + 1
          }
          case _ -> ()
        }
      }
      if n == 1 {
        found
      } else {
        None
      }
    } else {
      None
    }
    case None -> None
  }
}

/// The newest symbol that declares the type with id `tid`: when a type is
/// registered more than once (one DefPath, docs/70 §4.2), the registration
/// every name lookup picks (`symTableTryFindOne`, `symTableTryFindInPackage`
/// scan newest-first).  Symbols appended since the last lookup are indexed
/// first, so a lookup costs amortised constant time rather than a scan of
/// the whole table.
pub func symTableTypeSymbolOf(tbl: in SymbolTable, tid: in SymbolId): Option[Symbol] {
  while tbl.typeSymbolsIndexed.count < tbl.symbols.count {
    val sym = tbl.symbols[tbl.typeSymbolsIndexed.count]
    match symbolTypeIdOpt(sym) {
      case Some(sid) -> {
        val key = toString(sid.id)
        if tbl.typeSymbolsById.containsKey(key) {
          tbl.typeSymbolsById.remove(key)
        }
        tbl.typeSymbolsById.add(key, sym)
      }
      case None -> ()
    }
    tbl.typeSymbolsIndexed.add(0)
  }
  mapGet(tbl.typeSymbolsById, toString(tid.id))
}

/// The `SymbolId` of the type named `name` that the stdlib's
/// `Std.CollectionsHost` package declares, or `None` when no such type is
/// registered.  Equivalent to `symTableTryFindInPackage(tbl,
/// "Std.CollectionsHost", name)` followed by `symbolTypeIdOpt` -- the most
/// recently registered symbol wins -- but each symbol is examined once per
/// table instead of once per query: the stdlib-collection checks
/// (`isStdCollectionsHostType`) run on every iterated, indexed or
/// bracket-literal-typed collection, and a linear scan of the whole table at
/// each of them dominated large files (#7765).
pub func symTableStdCollectionsHostTypeId(tbl: in SymbolTable, name: in String): Option[SymbolId] {
  var cursor = tbl.stdCollectionsHostIndexed[0]
  while cursor < tbl.symbols.count {
    val sym = tbl.symbols[cursor]
    if sym.originPackage == "Std.CollectionsHost" {
      if tbl.stdCollectionsHostTypeIds.containsKey(sym.name) {
        tbl.stdCollectionsHostTypeIds.remove(sym.name)
      }
      match symbolTypeIdOpt(sym) {
        case Some(tid) -> tbl.stdCollectionsHostTypeIds.add(sym.name, tid)
        case None -> ()
      }
    }
    cursor = cursor + 1
  }
  tbl.stdCollectionsHostIndexed[0] = cursor
  mapGet(tbl.stdCollectionsHostTypeIds, name)
}

// #6689: record `pkg`'s own declared import list, so a later cross-package
// field-type resolution (`collectCtorFields`) can temporarily resolve under
// `pkg`'s scope instead of the caller's. Idempotent — the first registration
// for a given `pkg` wins (mirrors `addSigsFromItems`'s imported-first-wins
// policy; a package's import list does not change mid-build).
pub func symTableRegisterPackageImports(tbl: in SymbolTable, pkg: in String, imports: in List[String]): Unit {
  if not tbl.packageImports.containsKey(pkg) {
    tbl.packageImports.add(pkg, imports)
  }
}

// The import list registered for `pkg` via `symTableRegisterPackageImports`,
// or an empty list if `pkg` was never registered (e.g. a synthesised/
// contract-surface check that never ran the T3 signature-collection pass).
pub func symTablePackageImportsOf(tbl: in SymbolTable, pkg: in String): List[String] {
  match mapGet(tbl.packageImports, pkg) {
    case Some(imports) -> imports
    case None -> newList()
  }
}

/// Record the packages `pkg` re-exports whole (`pub use P`).  The first
/// registration for a package wins, as for its imports.
pub func symTableRegisterPackageReexports(tbl: in SymbolTable, pkg: in String, reexports: in List[String]): Unit {
  if not tbl.packageReexports.containsKey(pkg) {
    tbl.packageReexports.add(pkg, reexports)
  }
}

/// The packages `pkg` re-exports, directly or through their own re-exports
/// (`pub use`).
pub func symTableReexportClosure(tbl: in SymbolTable, pkg: in String): List[String] {
  val acc: List[String] = newList()
  val queue: List[String] = newList()
  queue.add(pkg)
  var qi = 0
  while qi < queue.count {
    match mapGet(tbl.packageReexports, queue[qi]) {
      case Some(rs) -> {
        for r in rs {
          if r != pkg and not acc.contains(r) {
            acc.add(r)
            queue.add(r)
          }
        }
      }
      case None -> ()
    }
    qi = qi + 1
  }
  acc
}

/// Whether package `pkg` re-exports package `dep` whole.
pub func symTablePackageReexports(tbl: in SymbolTable, pkg: in String, dep: in String): Bool {
  match mapGet(tbl.packageReexports, pkg) {
    case Some(rs) -> rs.contains(dep)
    case None -> false
  }
}

// Record that `name` is a member of an `extern package { ... }` block
// declared within package `pkg` (#6361). Idempotent.
pub func symTableAddExternBlockMember(tbl: in SymbolTable, pkg: in String, name: in String): Unit {
  val key = pkg + "|" + name
  if not tbl.externBlockMembers.containsKey(key) {
    tbl.externBlockMembers.add(key, true)
  }
  if not tbl.externBlockPackages.containsKey(pkg) {
    tbl.externBlockPackages.add(pkg, true)
  }
}

// Record `path` as the declared path of an `extern package` block (#7934).
pub func symTableAddExternPathPackage(tbl: in SymbolTable, path: in String): Unit {
  if not tbl.externPathPackages.containsKey(path) {
    tbl.externPathPackages.add(path, true)
  }
}

// True when `pkg` is the declared path of an `extern package` block.
pub func symTableIsExternPathPackage(tbl: in SymbolTable, pkg: in String): Bool {
  tbl.externPathPackages.containsKey(pkg)
}

// True when `name` was registered as an extern-package-block member of `pkg`.
pub func symTableHasExternBlockMember(tbl: in SymbolTable, pkg: in String, name: in String): Bool {
  tbl.externBlockMembers.containsKey(pkg + "|" + name)
}

// True when `pkg` contributed at least one `extern package { ... }` block
// member (#6378) — i.e. the package is known to the checker even though it
// may have added nothing to `tbl.symbols` (a file that is nothing but one
// or more `extern package { ... }` blocks never does).
pub func symTablePackageHasAnyExternBlockMember(tbl: in SymbolTable, pkg: in String): Bool {
  tbl.externBlockPackages.containsKey(pkg)
}

// Register one method signature for `entry.owner`, probing `@0`, `@1`, … for
// the first free slot (same-name overloads on one type append).
pub func symTableAddMethodSig(tbl: in SymbolTable, entry: in MethodEntry): Unit {
  val base = toString(entry.owner.id) + "#" + entry.name + "@"
  var i = 0
  var placed = false
  while not placed {
    val k = base + toString(i)
    if not tbl.methodSigIndex.containsKey(k) {
      tbl.methodSigs.add(entry)
      tbl.methodSigIndex.add(k, tbl.methodSigs.count - 1)
      placed = true
    } else {
      i = i + 1
    }
  }
}

// Every method entry registered for (`owner`, `name`), in registration order.
pub func symTableMethodSigs(tbl: in SymbolTable, owner: in SymbolId, name: in String): List[MethodEntry] {
  val acc: List[MethodEntry] = newList()
  val base = toString(owner.id) + "#" + name + "@"
  var i = 0
  var more = true
  while more {
    match mapGet(tbl.methodSigIndex, base + toString(i)) {
      case Some(ix) -> {
        acc.add(tbl.methodSigs[ix])
        i = i + 1
      }
      case None -> {
        more = false
      }
    }
  }
  acc
}

// True when unknown-member diagnostics may fire for the type `tid`: a record,
// exposed record or interface, whose member surface is fully known whether it
// is declared in the file being checked or imported.  Imported types were once
// exempt because contract reprs dropped record-body methods; the repr carries
// them since #6440, so the exemption only hid typos (#7575).
pub func symTableIsMemberComplete(tbl: in SymbolTable, tid: in SymbolId): Bool {
  tbl.memberCompleteTypes.containsKey(toString(tid.id))
}

// Record that the type with id `target` implements the interface with id
// `iface` (idempotent).
pub func symTableAddImpl(tbl: in SymbolTable, target: in SymbolId, iface: in SymbolId): Unit {
  var i = 0
  while i < tbl.impls.count {
    if symbolIdEq(tbl.impls[i].target, target) and symbolIdEq(tbl.impls[i].iface, iface) {
      return
    }
    i = i + 1
  }
  tbl.impls.add(ImplPair(target = target, iface = iface))
}

// `symTableAddImpl` for an impl that names its interface's and target's type arguments (#7791).
pub func symTableAddImplWithArgs(
  tbl: in SymbolTable,
  target: in SymbolId,
  iface: in SymbolId,
  ifaceArgs: in List[Type],
  targetArgs: in List[Type],
): Unit {
  var i = 0
  while i < tbl.impls.count {
    if symbolIdEq(tbl.impls[i].target, target) and symbolIdEq(tbl.impls[i].iface, iface) and typeListEquiv(tbl.impls[i].ifaceArgs, ifaceArgs) {
      return
    }
    i = i + 1
  }
  tbl.impls.add(ImplPair(target = target, iface = iface, ifaceArgs = ifaceArgs, targetArgs = targetArgs))
}

func typeListEquiv(a: in List[Type], b: in List[Type]): Bool {
  if a.count != b.count {
    return false
  }
  var i = 0
  while i < a.count {
    if not typeEquiv(a[i], b[i]) {
      return false
    }
    i = i + 1
  }
  true
}

// The interface arguments of `pair` at a receiver applied to `targetArgs` (see `implIfaceArgsAt`).
pub func symTableImplIfaceArgs(pair: in ImplPair, targetArgs: in List[Type]): List[Type] {
  if pair.ifaceArgs.count == 0 or pair.targetArgs.count != targetArgs.count {
    return pair.ifaceArgs
  }
  val names: List[String] = newList()
  for ta in pair.targetArgs {
    names.add(match ta { case TyParam(n, _) -> n; case _ -> "" })
  }
  val args: List[Type] = newList()
  for ia in pair.ifaceArgs {
    args.add(substituteTyParams(ia, names, targetArgs))
  }
  args
}

// True when `target` applied to `targetArgs` implements `iface` at `ifaceArgs` (#7791): some `impl` of the
// interface for the target gives those arguments, a type parameter standing for any.  An impl or a use of
// the interface that names no argument accepts any (a non-generic interface, or one a restored package registers).
pub func symTableTypeImplementsAt(
  tbl: in SymbolTable,
  target: in SymbolId,
  targetArgs: in List[Type],
  iface: in SymbolId,
  ifaceArgs: in List[Type],
): Bool {
  var i = 0
  while i < tbl.impls.count {
    val p = tbl.impls[i]
    if symbolIdEq(p.target, target) and symbolIdEq(p.iface, iface) {
      if ifaceArgs.count == 0 or p.ifaceArgs.count == 0 {
        return true
      }
      val have = symTableImplIfaceArgs(p, targetArgs)
      if have.count != ifaceArgs.count or typeListEquiv(have, ifaceArgs) {
        return true
      }
    }
    i = i + 1
  }
  false
}

// The type arguments of a user type (`Box[Int]` gives `[Int]`), none for any other.
pub func userTypeArgsOf(t: in Type): List[Type] {
  match unrefine(t) {
    case TyUser(_, _, a) -> a
    case _ -> newList()
  }
}

// True when some `impl iface for target` was registered.
pub func symTableTypeImplements(tbl: in SymbolTable, target: in SymbolId, iface: in SymbolId): Bool {
  var i = 0
  while i < tbl.impls.count {
    if symbolIdEq(tbl.impls[i].target, target) and symbolIdEq(tbl.impls[i].iface, iface) {
      return true
    }
    i = i + 1
  }
  false
}

pub func symTableAdd(tbl: in SymbolTable, sym: in Symbol): Unit {
  // Maintain the SymbolId-keyed side indexes (#2027, #2178, #3903).  Each
  // registration gets a fresh SymbolId, so first-in-wins guards only against
  // pathological double-adds of the same symbol.
  match sym.kind {
    case DKOpaque(oid, _) -> {
      if sym.isImported {
        val key = toString(oid.id)
        if not tbl.importedOpaqueNames.containsKey(key) {
          tbl.importedOpaqueNames.add(key, sym.name)
        }
      }
    }
    case DKRecord(rid, _) -> {
      val key = toString(rid.id)
      if not tbl.memberCompleteTypes.containsKey(key) {
        tbl.memberCompleteTypes.add(key, true)
      }
    }
    case DKExposedRec(xid, _) -> {
      val key = toString(xid.id)
      if not tbl.memberCompleteTypes.containsKey(key) {
        tbl.memberCompleteTypes.add(key, true)
      }
    }
    case DKInterface(iid, _) -> {
      val key = toString(iid.id)
      if not tbl.memberCompleteTypes.containsKey(key) {
        tbl.memberCompleteTypes.add(key, true)
      }
    }
    case DKUnion(uid, decl) -> {
      val key = toString(uid.id)
      if not tbl.unionDeclIndex.containsKey(key) {
        tbl.unionDeclList.add(decl)
        tbl.unionDeclIndex.add(key, tbl.unionDeclList.count - 1)
      }
    }
    case DKExternType(tid, decl) -> {
      val key = toString(tid.id)
      if not tbl.externDelegateFlags.containsKey(key) {
        val clr = decl.clrName
        val isDelegate = clr.startsWith("System.Func") or clr.startsWith("System.Action")
        tbl.externDelegateFlags.add(key, isDelegate)
      }
    }
    case _ -> {
    }
  }
  if not tbl.symbolPackages.containsKey(sym.originPackage) {
    tbl.symbolPackages.add(sym.originPackage, true)
  }
  val memberKey = sym.originPackage + "|" + sym.name
  if not tbl.symbolPackageMembers.containsKey(memberKey) {
    tbl.symbolPackageMembers.add(memberKey, true)
  }
  tbl.symbols.add(sym)
}

// ─────────────────────────────────────────────────────────────────────────────
// §4a. Resolution scope — package preference for name lookup.
// ─────────────────────────────────────────────────────────────────────────────
// Set the current resolution scope: `pkg` is the package whose declarations
// take precedence, and `imports` are the packages it explicitly imports (used
// as the second-tier preference).  Passing `pkg = ""` clears the
// current-package preference, restoring pure last-registered-wins resolution.
pub func symTableSetScope(tbl: in SymbolTable, pkg: in String, imports: in List[String]): Unit {
  while tbl.scopePkg.count > 0 {
    tbl.scopePkg.removeAt(tbl.scopePkg.count - 1)
  }
  if pkg.length > 0 {
    tbl.scopePkg.add(pkg)
  }
  while tbl.scopeImports.count > 0 {
    tbl.scopeImports.removeAt(tbl.scopeImports.count - 1)
  }
  var i = 0
  while i < imports.count {
    tbl.scopeImports.add(imports[i])
    i = i + 1
  }
}

pub func symTableScopePkg(tbl: in SymbolTable): String {
  if tbl.scopePkg.count > 0 {
    tbl.scopePkg[0]
  } else {
    ""
  }
}

pub func symTableScopeAllows(tbl: in SymbolTable, pkg: in String): Bool {
  if pkg.length == 0 {
    return false
  }
  var i = 0
  while i < tbl.scopeImports.count {
    if tbl.scopeImports[i] == pkg {
      return true
    }
    i = i + 1
  }
  false
}

/// Resolve `name` to a symbol declared by EXACTLY the package `pkg`
/// (dotted origin-package name), newest-first.  The package-qualified
/// counterpart of `symTableTryFindOne`: a qualified reference must never
/// fall back to a same-named symbol from a different package (#6287 —
/// last-registered-wins silently resolved `PkgA.Ping(...)` to a colliding
/// case from PkgB, despite the explicit qualifier).
pub func symTableTryFindInPackage(tbl: in SymbolTable, pkg: in String, name: in String): Option[Symbol] {
  var i = tbl.symbols.count - 1
  while i >= 0 {
    val s = tbl.symbols[i]
    if s.name == name and s.originPackage == pkg {
      return Some(value = s)
    }
    i = i - 1
  }
  None
}

/// Every symbol named `name`, whatever file or package it is reached from.
/// For a caller that narrows the answer itself by something the declaration is
/// known by: a package qualifier the file was already allowed to write, the
/// `SymbolId` of an owner type, a declaring package.  A caller that means "what
/// the name means here" uses `symTableTryFindAllVisible`.
pub func symTableTryFindAllNamed(tbl: in SymbolTable, name: in String): List[Symbol] {
  val result: List[Symbol] = newList()
  var i = 0
  while i < tbl.symbols.count {
    if tbl.symbols[i].name == name {
      result.add(tbl.symbols[i])
    }
    i = i + 1
  }
  result
}

// Every symbol a bare `name` may mean in the file being checked (docs/70 §4.3):
// under the checked package's import rule, what the resolver says the file can
// reach (D314, D315), with the symbols that name no package (built-ins, `import
// extern` bindings); in a dependency's signature scope, every symbol of the
// name.
pub func symTableTryFindAllVisible(tbl: in SymbolTable, name: in String): List[Symbol] {
  match resolverVisible(tbl, name) {
    case Some(found) -> found
    case None -> symTableTryFindAllNamed(tbl, name)
  }
}

// What the resolver says the file can reach under `name`, as symbols: the
// current file's, or the union of the package's files for a synthesised item or
// a package of one file.  `None` outside the checked package's own scope.
func resolverVisible(tbl: in SymbolTable, name: in String): Option[List[Symbol]] {
  val files = match resolverVisibleFiles(tbl) { case Some(f) -> f; case None -> return None }
  val ctx = tbl.resolveCtx[0]
  val found: List[Symbol] = newList()
  val seen: Map[String, Bool] = newMap()
  for fid in files {
    for d in visibleDecls(ctx.tbl, scopeOfFile(ctx, fid), name, UseValue) {
      match symbolOfDefIdNamed(tbl, d.id, d.name) {
        case Some(s) -> if not seen.containsKey(toString(d.id.id)) { seen.add(toString(d.id.id), true); found.add(s) }
        case None -> ()
      }
    }
  }
  // A symbol that names no package is a built-in or an `import extern`
  // binding; the resolver has no declaration for those it did not bind.
  for b in packagelessSymbols(tbl, name) {
    found.add(b)
  }
  Some(value = found)
}

// The symbols named `name` that name no package, oldest first.
func packagelessSymbols(tbl: in SymbolTable, name: in String): List[Symbol] {
  val acc: List[Symbol] = newList()
  var i = 0
  while i < tbl.symbols.count {
    val s = tbl.symbols[i]
    if s.name == name and s.originPackage.length == 0 {
      acc.add(s)
    }
    i = i + 1
  }
  acc
}

pub func symTableTryFindOne(tbl: in SymbolTable, name: in String): Option[Symbol] {
  match resolverFileOrder(tbl) {
    case None -> {
      match dependencyLookup(tbl, name) {
        case Some(found) -> found
        case None -> newestSymbolNamed(tbl, name)
      }
    }
    case Some(order) -> {
      for fid in order {
        match resolverPickIn(tbl, fid, name) {
          case Some(s) -> return Some(value = s)
          case None -> ()
        }
      }
      // A built-in or an `import extern` binding names no package.
      val bare = packagelessSymbols(tbl, name)
      if bare.count > 0 {
        Some(value = bare[bare.count - 1])
      } else {
        None
      }
    }
  }
}

// A dependency's bare-name lookup: what its own imports make visible to it,
// with the package-less fallback of the checked package's lookup.
func dependencyLookup(tbl: in SymbolTable, name: in String): Option[Option[Symbol]] {
  if tbl.resolveCtx.count == 0 {
    return None
  }
  val ctx = tbl.resolveCtx[0]
  match mapGet(ctx.depScopes, symTableScopePkg(tbl)) {
    case None -> None
    case Some(fsc) -> {
      val found: Option[Symbol] = match resolveBare(ctx.tbl, fsc, name, UseValue) {
        case RSymbol(id) -> symbolOfDefIdNamed(tbl, id, name)
        case ROverloads(ids) -> {
          var r: Option[Symbol] = None
          var i = ids.count - 1
          while i >= 0 and not isSome(r) {
            r = symbolOfDefIdNamed(tbl, ids[i], name)
            i = i - 1
          }
          r
        }
        case RUnresolved(code, _) -> {
          if code == "T0097" {
            match hiddenDecl(ctx.tbl, fsc, name, UseValue) {
              case Some(d) -> symbolOfDefIdNamed(tbl, d.id, name)
              case None -> None
            }
          } else {
            None
          }
        }
        case _ -> None
      }
      match found {
        case Some(_) -> Some(value = found)
        case None -> {
          val bare = packagelessSymbols(tbl, name)
          if bare.count > 0 {
            Some(value = Some(value = bare[bare.count - 1]))
          } else {
            Some(value = None)
          }
        }
      }
    }
  }
}

// A dotted path written in a dependency's signature, resolved in the scope its
// own imports make (an alias, the full path of a package it imports, or its
// own package).  `None` outside a dependency's scope or when nothing matches.
pub func symTableDepPath(tbl: in SymbolTable, segs: in List[String], nameUse: in NameUse): Option[Symbol] {
  if tbl.resolveCtx.count == 0 {
    return None
  }
  val ctx = tbl.resolveCtx[0]
  match mapGet(ctx.depScopes, symTableScopePkg(tbl)) {
    case None -> None
    case Some(fsc) -> {
      val pr = resolvePath(ctx.tbl, fsc, segs, nameUse)
      if pr.consumed != segs.count {
        return None
      }
      match pr.res {
        case RSymbol(id) -> symbolOfDefIdNamed(tbl, id, segs[segs.count - 1])
        case ROverloads(ids) -> symbolOfDefIdNamed(tbl, ids[ids.count - 1], segs[segs.count - 1])
        case _ -> None
      }
    }
  }
}

// A qualified type path (`Owner.Name`, `Alias.Name`) written in the checked
// package, resolved in the scope of the file that contains it (the files of the
// package nearest first, every file for a synthesised item): the owner is an
// alias, the full path of a package the file imports, or its own package, and
// `Name` is what that package declares or re-exports (docs/70 §4.3, D311).
// `None` outside the checked package's scope, or when nothing there matches.
pub func symTableQualifiedType(tbl: in SymbolTable, segs: in List[String]): Option[Symbol] {
  val order = match resolverFileOrder(tbl) { case Some(o) -> o; case None -> return None }
  val ctx = tbl.resolveCtx[0]
  val name = segs[segs.count - 1]
  for fid in order {
    val pr = resolvePath(ctx.tbl, scopeOfFile(ctx, fid), segs, UseType)
    if pr.consumed == segs.count {
      match pr.res {
        case RSymbol(id) -> match symbolOfDefIdNamed(tbl, id, name) {
          case Some(sym) -> if symbolIsType(sym) { return Some(value = sym) }
          case None -> ()
        }
        case _ -> ()
      }
    }
  }
  None
}

// Whether the resolver binds the qualified name `segs` to a declaration, through an alias or a package that
// re-exports the declaring one (`pub use`): a facade package with no declarations of its own still provides
// what it re-exports (#9141).
pub func symTableQualifiedNameResolves(tbl: in SymbolTable, segs: in List[String]): Bool {
  val order = match resolverFileOrder(tbl) { case Some(o) -> o; case None -> return false }
  val ctx = tbl.resolveCtx[0]
  for fid in order {
    for nu in [UseValue, UseType] {
      val pr = resolvePath(ctx.tbl, scopeOfFile(ctx, fid), segs, nu)
      if pr.consumed == segs.count {
        match pr.res {
          case RSymbol(_) -> return true
          case _ -> ()
        }
      }
    }
  }
  false
}

// The union case the qualified name `segs` (`L.Circle`) denotes, as the resolver answers it: through an
// alias, and through a package that re-exports the declaring one (`pub use`).  None when it names no case.
pub func symTableQualifiedCase(tbl: in SymbolTable, segs: in List[String]): Option[Symbol] {
  val order = match resolverFileOrder(tbl) { case Some(o) -> o; case None -> return None }
  val ctx = tbl.resolveCtx[0]
  val name = segs[segs.count - 1]
  for fid in order {
    val pr = resolvePath(ctx.tbl, scopeOfFile(ctx, fid), segs, UseValue)
    if pr.consumed == segs.count {
      match pr.res {
        case RSymbol(id) -> match symbolOfDefIdNamed(tbl, id, name) {
          case Some(sym) -> match sym.kind {
            case DKUnionCase(_, _) -> return Some(value = sym)
            case _ -> ()
          }
          case None -> ()
        }
        case _ -> ()
      }
    }
  }
  // `Facade.Union.Case`: the resolver consumes the package and the union, and the case is the union's own (#10229).
  if segs.count >= 3 {
    val unionSegs: List[String] = newList()
    var k = 0
    while k < segs.count - 1 {
      unionSegs.add(segs[k])
      k = k + 1
    }
    for fid in order {
      val pr = resolvePath(ctx.tbl, scopeOfFile(ctx, fid), unionSegs, UseValue)
      if pr.consumed == unionSegs.count {
        match pr.res {
          case RSymbol(id) -> match symbolOfDefIdNamed(tbl, id, unionSegs[unionSegs.count - 1]) {
            case Some(usym) -> match usym.kind {
              case DKUnion(uid, _) -> {
                for cand in symTableTryFindAllNamed(tbl, name) {
                  match cand.kind {
                    case DKUnionCase(parentId, _) -> if parentId.id == uid.id { return Some(value = cand) }
                    case _ -> ()
                  }
                }
              }
              case _ -> ()
            }
            case None -> ()
          }
          case _ -> ()
        }
      }
    }
  }
  None
}

func resolverFileFor(tbl: in SymbolTable): Option[Int] {
  match resolverFileOrder(tbl) {
    case Some(order) -> Some(value = order[0])
    case None -> None
  }
}

// The files whose scopes judge a bare name, nearest first, when the resolver
// answers: the file being checked, then its siblings (a name only a sibling
// imports still resolves, and T0219 says to import it); every file for a
// synthesised item.  `None` outside the checked package's own scope.
func resolverFileOrder(tbl: in SymbolTable): Option[List[Int]] {
  match resolverAllFiles(tbl) {
    case None -> None
    case Some(all) -> {
      val cur = symTableCurrentFile(tbl)
      if symTableIsSpliceFile(tbl, cur) {
        val splice: List[Int] = newList()
        splice.add(cur)
        return Some(value = splice)
      }
      if cur >= 0 and cur < all.count {
        val order: List[Int] = newList()
        order.add(cur)
        for f in all {
          if f != cur {
            order.add(f)
          }
        }
        Some(value = order)
      } else {
        Some(value = all)
      }
    }
  }
}

// The files whose reachable names a lookup collects: the file being checked,
// or every file for a synthesised item and a package of one file.
func resolverVisibleFiles(tbl: in SymbolTable): Option[List[Int]] {
  match resolverAllFiles(tbl) {
    case None -> None
    case Some(all) -> {
      val cur = symTableCurrentFile(tbl)
      if symTableIsSpliceFile(tbl, cur) {
        val splice: List[Int] = newList()
        splice.add(cur)
        return Some(value = splice)
      }
      if cur >= 0 and cur < all.count {
        val one: List[Int] = newList()
        one.add(cur)
        Some(value = one)
      } else {
        Some(value = all)
      }
    }
  }
}

// What the resolver says `name` means in file `fid`, cached per file and name.
func resolutionOf(tbl: in SymbolTable, fid: in Int, name: in String): Resolution {
  val key = toString(fid) + "|" + name
  match mapGet(tbl.resolutionIndex, key) {
    case Some(ix) -> return tbl.resolutionList[ix]
    case None -> ()
  }
  val ctx = tbl.resolveCtx[0]
  val res = resolveBare(ctx.tbl, scopeOfFile(ctx, fid), name, UseValue)
  tbl.resolutionIndex.add(key, tbl.resolutionList.count)
  tbl.resolutionList.add(res)
  res
}

// The `SymbolId` the resolver gives the declaration `sym` registers, when it
// has one (docs/70 §4.2).
func symbolDefId(tbl: in SymbolTable, sym: in Symbol): Option[SymbolId] {
  match sym.kind {
    case DKRecord(id, _) -> return Some(value = id)
    case DKExposedRec(id, _) -> return Some(value = id)
    case DKUnion(id, _) -> return Some(value = id)
    case DKEnum(id, _) -> return Some(value = id)
    case DKOpaque(id, _) -> return Some(value = id)
    case DKProtected(id, _) -> return Some(value = id)
    case DKDistinctType(id, _) -> return Some(value = id)
    case DKInterface(id, _) -> return Some(value = id)
    case DKExternType(id, _) -> return Some(value = id)
    case DKUnionCase(pid, uc) -> return caseDefId(tbl, pid, uc.name)
    case DKEnumCase(pid, ec) -> return caseDefId(tbl, pid, ec.name)
    case DKFunc(decl) -> {
      return symbolIdOfKey(tbl.interner, defPathKey(funcDefPath(sym.originPackage, sym.name, decl.params)))
    }
    case _ -> ()
  }
  if sym.originPackage.length == 0 {
    return None
  }
  symbolIdOfKey(tbl.interner, defPathKey(topDefPath(sym.originPackage, sym.name)))
}

func caseDefId(tbl: in SymbolTable, parent: in SymbolId, caseName: in String): Option[SymbolId] {
  match defPathKeyOf(tbl.interner, parent) {
    case Some(pk) -> symbolIdOfKey(tbl.interner, pk + "::" + caseName)
    case None -> None
  }
}

// The newest symbol that registers the declaration with resolver id `id`.
// Symbols registered since the last call are indexed first.
pub func symbolOfDefId(tbl: in SymbolTable, id: in SymbolId): Option[Symbol] {
  indexDefIds(tbl)
  mapGet(tbl.symByDefId, toString(id.id))
}

// `symbolOfDefId` for the declaration named `name`: an extern type two packages
// declare under two names is one id and two symbols, and a lookup of one name
// must not return the other's.
func symbolOfDefIdNamed(tbl: in SymbolTable, id: in SymbolId, name: in String): Option[Symbol] {
  indexDefIds(tbl)
  match mapGet(tbl.symByDefIdName, toString(id.id) + "|" + name) {
    case Some(s) -> Some(value = s)
    case None -> mapGet(tbl.symByDefId, toString(id.id))
  }
}

// Index the symbols registered since the last call by the id the resolver
// gives their declaration, newest registration winning.
func indexDefIds(tbl: in SymbolTable): Unit {
  while tbl.defIdIndexed.count < tbl.symbols.count {
    val sym = tbl.symbols[tbl.defIdIndexed.count]
    match symbolDefId(tbl, sym) {
      case Some(did) -> {
        val key = toString(did.id)
        if tbl.symByDefId.containsKey(key) {
          tbl.symByDefId.remove(key)
        }
        tbl.symByDefId.add(key, sym)
        val nkey = key + "|" + sym.name
        if tbl.symByDefIdName.containsKey(nkey) {
          tbl.symByDefIdName.remove(nkey)
        }
        tbl.symByDefIdName.add(nkey, sym)
      }
      case None -> ()
    }
    tbl.defIdIndexed.add(0)
  }
}

func resolverPickIn(tbl: in SymbolTable, fid: in Int, name: in String): Option[Symbol] {
  match resolutionOf(tbl, fid, name) {
    case RSymbol(id) -> symbolOfDefIdNamed(tbl, id, name)
    case ROverloads(ids) -> {
      var i = ids.count - 1
      while i >= 0 {
        match symbolOfDefIdNamed(tbl, ids[i], name) {
          case Some(s) -> return Some(value = s)
          case None -> ()
        }
        i = i - 1
      }
      None
    }
    case RUnresolved(code, _) -> {
      // A package-private declaration the file reached through an import: the
      // symbol is returned so its use is reported as T0097 where it is used.
      if code == "T0097" {
        val ctx = tbl.resolveCtx[0]
        match hiddenDecl(ctx.tbl, scopeOfFile(ctx, fid), name, UseValue) {
          case Some(d) -> symbolOfDefIdNamed(tbl, d.id, name)
          case None -> None
        }
      } else {
        None
      }
    }
    case _ -> None
  }
}

func declPkgOf(ctx: in ResolverContext, id: in SymbolId): String {
  match declOfId(ctx.tbl, id) {
    case Some(d) -> d.pkg
    case None -> "unknown declaration"
  }
}

/// The rendered DefPath of the function `sig` is the signature of, named
/// `name` in its declaring package: the declaration whose span is the
/// signature's.  None for a signature with no declaration of that name and
/// span (a built-in, an `extern` member the resolver does not table).  With
/// `allowArityMatch`, a signature whose span no declaration has (a
/// dependency's) takes the one same-named function of its package with its
/// parameter count.
pub func symTableFuncDefPathKey(
  tbl: in SymbolTable,
  sig: in ResolvedSignature,
  name: in String,
  allowArityMatch: in Bool,
): Option[String] {
  if sig.originPackage.length == 0 {
    return None
  }
  val sameArity: List[String] = newList()
  for s in symTableTryFindAllNamed(tbl, name) {
    if s.originPackage == sig.originPackage {
      match s.kind {
        case DKFunc(decl) -> {
          val key = defPathKey(funcDefPath(s.originPackage, s.name, decl.params))
          // `declSpan` is the item's span, which starts at its doc comment and annotations; the
          // signature's span is the declaration's own (`decl.span`), so a documented function
          // matches only by the latter.
          if spanKey(decl.span) == spanKey(sig.span) or spanKey(s.declSpan) == spanKey(sig.span) {
            return Some(value = key)
          }
          if decl.params.count == sig.params.count and not sameArity.contains(key) {
            sameArity.add(key)
          }
        }
        case _ -> ()
      }
    }
  }
  // Two same-arity overloads cannot be told apart without the span: record
  // nothing, and the backend keeps its own lookup for the call.
  if allowArityMatch and sameArity.count == 1 {
    return Some(value = sameArity[0])
  }
  None
}

/// The DefPath key of the top-level function named `member` that is declared at the signature's span, or
/// "" when none is: the callee of a package-qualified call (`Pkg.f(x)`, `Alias.f(x)`), found by its
/// declaration rather than by the path that names it.
pub func symTableQualifiedFuncDefPathKey(tbl: in SymbolTable, sig: in ResolvedSignature, member: in String): String {
  match symTableFuncDefPathKey(tbl, sig, member, false) {
    case Some(k) -> k
    case None -> ""
  }
}

/// The resolver's id of the top-level function `fn` declares: the symbol of its
/// name whose declaration is at `fn`'s span (D395).  None for a function the table
/// does not hold (a method, a local function or one that never registered).
pub func symTableFuncSymOf(tbl: in SymbolTable, fn: in FunctionDecl): Option[SymbolId] {
  for s in symTableTryFindAllNamed(tbl, fn.name) {
    match s.kind {
      case DKFunc(decl) -> if spanKey(decl.span) == spanKey(fn.span) {
        return Some(value = internDefPath(tbl.interner, funcDefPath(s.originPackage, s.name, decl.params)))
      }
      case _ -> ()
    }
  }
  None
}

/// `symTableFuncSymOf` for a function of the package `pkg`: when the table holds the items of other packages as well
/// (a package built after its dependencies sees them), a function of another package with the same name and the same
/// position in its file (two packages written alike) is not the function (D1036).  A `pkg` that declares no such
/// function leaves the answer to `symTableFuncSymOf`.
pub func symTableFuncSymOfIn(tbl: in SymbolTable, pkg: in String, fn: in FunctionDecl): Option[SymbolId] {
  for s in symTableTryFindAllNamed(tbl, fn.name) {
    match s.kind {
      case DKFunc(decl) -> if s.originPackage == pkg and spanKey(decl.span) == spanKey(fn.span) {
        return Some(value = internDefPath(tbl.interner, funcDefPath(s.originPackage, s.name, decl.params)))
      }
      case _ -> ()
    }
  }
  symTableFuncSymOf(tbl, fn)
}

// The symbol named `name` when no scope judges the lookup (a synthesised
// contract surface, or no package being checked): the checked package's own
// first, else the newest registration.
func newestSymbolNamed(tbl: in SymbolTable, name: in String): Option[Symbol] {
  val curPkg = symTableScopePkg(tbl)
  var newest: Option[Symbol] = None
  var i = tbl.symbols.count - 1
  while i >= 0 {
    val s = tbl.symbols[i]
    if s.name == name {
      if curPkg.length > 0 and s.originPackage == curPkg {
        return Some(value = s)
      }
      if not isSome(newest) {
        newest = Some(value = s)
      }
    }
    i = i - 1
  }
  newest
}

// ─────────────────────────────────────────────────────────────────────────────
// §4b. Import visibility (docs/01 §9.2, #7463).
// ─────────────────────────────────────────────────────────────────────────────
// Record that bare names written in `pkg`, the package being checked, are
// answered by its files' import scopes (`Lyric.Resolve`) rather than by the
// scope-priority scan.
pub func symTableSetImportRule(tbl: in SymbolTable, pkg: in String): Unit {
  while tbl.importRulePkg.count > 0 {
    tbl.importRulePkg.removeAt(tbl.importRulePkg.count - 1)
  }
  tbl.importRulePkg.add(pkg)
}

/// A pass after the check resolves a type the checker spelled itself (a `TypeExpr` in
/// `localBindingTypeSites`, `hoistOperandTypeSites`: a type of a package the file does not import is
/// spelled by its package, `Ui.Core.Prop`) with the qualified-package reachability rule lifted
/// (`checkQualifiedTypePackageRef`): that spelling is a reference to a known declaration, not source the
/// rule judges.  Bare names still resolve through the file's import scopes (D769, D779).
pub func symTableLiftQualifiedRule(tbl: in SymbolTable): Unit {
  tbl.qualifiedRuleLifted.add(true)
}

pub func symTableRestoreQualifiedRule(tbl: in SymbolTable): Unit {
  if tbl.qualifiedRuleLifted.count > 0 {
    tbl.qualifiedRuleLifted.removeAt(tbl.qualifiedRuleLifted.count - 1)
  }
}

pub func symTableQualifiedRuleLifted(tbl: in SymbolTable): Bool {
  tbl.qualifiedRuleLifted.count > 0
}

func symTableImportRuleApplies(tbl: in SymbolTable, pkg: in String): Bool {
  tbl.importRulePkg.count > 0 and tbl.importRulePkg[0] == pkg
}

func typeNameOfId(tbl: in SymbolTable, tid: in SymbolId): String {
  match symTableTypeSymbolOf(tbl, tid) {
    case Some(parent) -> parent.name
    case None -> ""
  }
}

// The files of the checked package whose scopes judge a bare name, when the
// resolver answers: all of them.  A package of several files is judged by the
// union of its files' imports, as the backends resolve a bare name
// package-wide (#8690); T0219 then tells a file to add a sibling's import.
// `None` outside the checked package's own scope (a dependency's signatures).
func resolverAllFiles(tbl: in SymbolTable): Option[List[Int]] {
  if tbl.resolveCtx.count == 0 {
    return None
  }
  val curPkg = symTableScopePkg(tbl)
  if curPkg.length == 0 or not symTableImportRuleApplies(tbl, curPkg) {
    return None
  }
  val files: List[Int] = newList()
  // A spliced node is judged by its splice file's scope alone.
  val cur = symTableCurrentFile(tbl)
  if symTableIsSpliceFile(tbl, cur) {
    files.add(cur)
    return Some(value = files)
  }
  val n = tbl.resolveCtx[0].ownFiles
  var i = 0
  while i < n {
    files.add(i)
    i = i + 1
  }
  Some(value = files)
}

// Whether a function `name` declared in `origin` may be called bare under the
// current scope's import rule: some file of the package reaches a declaration
// of that name in `origin`, at any tier.  True outside the checked package's
// own scope.
pub func symTableBareFuncVisible(tbl: in SymbolTable, origin: in String, name: in String): Bool {
  val files = match resolverAllFiles(tbl) { case Some(f) -> f; case None -> return true }
  if origin.length == 0 or origin == symTableScopePkg(tbl) {
    return true
  }
  val ctx = tbl.resolveCtx[0]
  for fid in files {
    for d in visibleDecls(ctx.tbl, scopeOfFile(ctx, fid), name, UseValue) {
      if d.pkg == origin {
        return true
      }
    }
  }
  false
}

// The resolution tier of a function `name` declared in `origin` for a bare
// reference: 0 when `origin` declares what the name means (the step of §4.3
// that decides it), -1 when it is shadowed by a nearer step or hidden.  Always
// 0 outside the checked package's own scope.
pub func symTableBareFuncTier(tbl: in SymbolTable, origin: in String, name: in String): Int {
  val files = match resolverAllFiles(tbl) { case Some(f) -> f; case None -> return 0 }
  if origin.length == 0 {
    return 0
  }
  val ctx = tbl.resolveCtx[0]
  for fid in files {
    if winningPackages(ctx.tbl, scopeOfFile(ctx, fid), name, UseValue).contains(origin) {
      return 0
    }
  }
  -1
}

// When a bare `name` failed to resolve only because the file's imports hide
// it, the hint that says how to import it (with a leading space); otherwise
// "".  Used by the unknown-name diagnostics.
pub func symTableHiddenImportHint(tbl: in SymbolTable, name: in String): String {
  val files = match resolverAllFiles(tbl) { case Some(f) -> f; case None -> return "" }
  val ctx = tbl.resolveCtx[0]
  val cur = symTableCurrentFile(tbl)
  if cur >= 0 and cur < files.count {
    return importHint(ctx.tbl, scopeOfFile(ctx, cur), name, UseValue)
  }
  importHint(ctx.tbl, scopeOfFile(ctx, 0), name, UseValue)
}

// ─────────────────────────────────────────────────────────────────────────────
// §4c. Per-file import scopes (docs/70 §4.1, phase 2a).
// ─────────────────────────────────────────────────────────────────────────────
/// The number of files of the package being checked when it has a file table
/// of its own (two or more: a package of one file has only the union).
func fileTableSize(tbl: in SymbolTable): Int {
  if tbl.resolveCtx.count == 0 {
    return 0
  }
  val n = tbl.resolveCtx[0].ownFiles
  if n >= 2 {
    n
  } else {
    0
  }
}

/// Whether `f` is the id of a splice file (`SourceFile.spliceFiles`).
pub func symTableIsSpliceFile(tbl: in SymbolTable, f: in Int): Bool {
  tbl.resolveCtx.count > 0 and f >= tbl.resolveCtx[0].ownFiles and f < tbl.resolveCtx[0].scopes.count
}

/// Enter the scope of file `fileId` of the package being checked: a name
/// written at no source position of its own (a synthesised node) is judged
/// by that file's imports.  -2 enters a synthesised item, whose every name
/// (whatever positions its nodes were copied from) is judged by the package
/// union; any other id with no rule (-1) leaves no file entered, so a name is
/// judged by the file its own position lies in.
pub func symTableEnterFile(tbl: in SymbolTable, fileId: in Int): Unit {
  while tbl.curFile.count > 0 {
    tbl.curFile.removeAt(tbl.curFile.count - 1)
  }
  if fileId == -2 or (fileId >= 0 and fileId < fileTableSize(tbl)) or symTableIsSpliceFile(tbl, fileId) {
    tbl.curFile.add(fileId)
  }
}

/// The file whose scope is entered, -2 for a synthesised item, or -1 for
/// none.
pub func symTableCurrentFile(tbl: in SymbolTable): Int {
  if tbl.curFile.count > 0 {
    tbl.curFile[0]
  } else {
    -1
  }
}

/// The file of the package being checked that `sp` lies in, or -1 when the
/// span has no source position (a synthesised item or node: an empty span,
/// or line 0) or the package has no file table.
pub func symTableFileOfSpan(tbl: in SymbolTable, sp: in Span): Int {
  if sp.startPos.line == 0 or sp.startPos.offset == sp.endPos.offset {
    return -1
  }
  val f = sp.startPos.fileId
  if (f >= 0 and f < fileTableSize(tbl)) or symTableIsSpliceFile(tbl, f) {
    f
  } else {
    -1
  }
}

/// Enter the file `sp` lies in: the file an item is checked in.  A
/// synthesised item (no source position) enters the package union (-2).
pub func symTableEnterSpanFile(tbl: in SymbolTable, sp: in Span): Unit {
  while tbl.curItemSpan.count > 0 {
    tbl.curItemSpan.removeAt(tbl.curItemSpan.count - 1)
  }
  tbl.curItemSpan.add(sp)
  val f = symTableFileOfSpan(tbl, sp)
  if f < 0 and fileTableSize(tbl) > 0 {
    symTableEnterFile(tbl, -2)
  } else {
    symTableEnterFile(tbl, f)
  }
}

/// Enter the file a node was written in when it differs from the entered one:
/// the advice and contract nodes a weave copied from a template are judged by
/// that file's imports (docs/70 §4.1, #8894).  Returns the file to restore
/// with `symTableRestoreNodeFile`, or -3 when nothing changed.
pub func symTableEnterNodeFile(tbl: in SymbolTable, sp: in Span): Int {
  val cur = symTableCurrentFile(tbl)
  val f = symTableFileOfSpan(tbl, sp)
  if f < 0 or f == cur or cur == -2 {
    return -3
  }
  if cur < 0 and not symTableIsSpliceFile(tbl, f) {
    return -3
  }
  symTableEnterFile(tbl, f)
  cur
}

/// Undo `symTableEnterNodeFile`.
pub func symTableRestoreNodeFile(tbl: in SymbolTable, saved: in Int): Unit {
  if saved != -3 {
    symTableEnterFile(tbl, saved)
  }
}

// The file whose imports judge a name written at `sp`, when T0219 applies:
// the file the span lies in, else the entered file; -1 when no per-file rule
// applies (fewer than two files, a synthetic item, or a scope other than the
// checked package's own).
func useFileForSiblingCheck(tbl: in SymbolTable, sp: in Span): Int {
  if fileTableSize(tbl) < 2 {
    return -1
  }
  val curPkg = symTableScopePkg(tbl)
  if curPkg.length == 0 or not symTableImportRuleApplies(tbl, curPkg) {
    return -1
  }
  val cur = symTableCurrentFile(tbl)
  if cur == -2 or symTableIsSpliceFile(tbl, cur) {
    return -1
  }
  val f = symTableFileOfSpan(tbl, sp)
  if f >= 0 {
    f
  } else {
    cur
  }
}

// Whether some file of the package binds `name` with an `import extern`.
func anyFileExternImports(tbl: in SymbolTable, name: in String): Bool {
  val ctx = tbl.resolveCtx[0]
  for fsc in ctx.scopes {
    match externVia(fsc, name) {
      case Some(_) -> return true
      case None -> ()
    }
  }
  false
}

// How file `fid` lets `sym` be written bare: `Some("")` when no import is
// needed (a declaration of the package, the prelude, a binding with no
// package), `Some(import)` through one of the file's imports, `None` when the
// file's imports do not reach it.
func fileBareVia(tbl: in SymbolTable, fid: in Int, sym: in Symbol): Option[String] {
  val ctx = tbl.resolveCtx[0]
  val fsc = scopeOfFile(ctx, fid)
  if sym.originPackage.length == 0 {
    val isExtern = match sym.kind { case DKExternType(_, _) -> true; case _ -> false }
    if isExtern and anyFileExternImports(tbl, sym.name) {
      return externVia(fsc, sym.name)
    }
    return Some(value = "")
  }
  bareVia(ctx.tbl, fsc, sym.name, UseValue, sym.originPackage)
}

// `fileBareVia` for a function `name` declared in `origin`.
func fileBareFuncVia(tbl: in SymbolTable, fid: in Int, origin: in String, name: in String): Option[String] {
  if origin.length == 0 {
    return Some(value = "")
  }
  val ctx = tbl.resolveCtx[0]
  bareVia(ctx.tbl, scopeOfFile(ctx, fid), name, UseValue, origin)
}

// How file `fid` lets a qualified reference name package `pkg`: an import of it
// in any form, or, when `transitive`, one whose own imports reach it.
func fileQualifiedVia(tbl: in SymbolTable, fid: in Int, pkg: in String, transitive: in Bool): Option[String] {
  val ctx = tbl.resolveCtx[0]
  val fsc = scopeOfFile(ctx, fid)
  match qualifiedVia(fsc, pkg) {
    case Some(via) -> return Some(value = via)
    case None -> ()
  }
  if not transitive {
    return None
  }
  val seen: Map[String, Bool] = newMap()
  val pending: List[String] = newList()
  val pendingVia: List[String] = newList()
  for root in mapKeys(fsc.directPkgs) {
    pending.add(root)
    pendingVia.add(fsc.directPkgs[root])
  }
  var r = 0
  while r < pending.count {
    val cur = pending[r]
    if not seen.containsKey(cur) {
      seen.add(cur, true)
      if cur == pkg {
        return Some(value = pendingVia[r])
      }
      for dep in symTablePackageImportsOf(tbl, cur) {
        pending.add(dep)
        pendingVia.add(pendingVia[r])
      }
    }
    r = r + 1
  }
  None
}

// T0219 for the name `shown`, written in file `f`, that only file `other`'s
// import `via` makes visible.  One error per name and file.
func reportSiblingImport(
  tbl: in SymbolTable, f: in Int, other: in Int, shown: in String, via: in String, sp: in Span
): Unit {
  val key = toString(f) + "|" + shown
  if tbl.siblingImportKeys.containsKey(key) {
    return
  }
  tbl.siblingImportKeys.add(key, true)
  val otherPath = scopeOfFile(tbl.resolveCtx[0], other).path
  val location = if otherPath.length > 0 { otherPath } else { "another file of this package" }
  tbl.siblingImportErrors.add(
    errorDiagnostic(
      "T0219",
      "'" + shown + "' is not imported by this file; only `" + via + "` in " + location +
        " makes it visible, and a file's imports are its own: add `" +
        via +
        "` to this file",
      sp
    )
  )
}

/// Note a bare name, written at `sp`, that resolved to `sym` through the
/// union of the package's imports: T0219 when the file it is written in does
/// not make it visible and a sibling file's import does (docs/70 §4.1).  The
/// name still resolves, so the use is reported once rather than as an
/// unknown name.  Candidates stay the union's, so a name two files import
/// from different packages is T0123, as the backends still resolve bare
/// names package-wide (#8690).
pub func symTableNoteBareUse(tbl: in SymbolTable, sym: in Symbol, sp: in Span): Unit {
  val f = useFileForSiblingCheck(tbl, sp)
  if f < 0 {
    return
  }
  match fileBareVia(tbl, f, sym) {
    case Some(_) -> {
      return
    }
    case None -> ()
  }
  var j = 0
  while j < fileTableSize(tbl) {
    if j != f {
      match fileBareVia(tbl, j, sym) {
        case Some(via) -> if via.length > 0 { reportSiblingImport(tbl, f, j, sym.name, via, sp); return }
        case None -> ()
      }
    }
    j = j + 1
  }
}

/// `symTableNoteBareUse` for a bare call or function value `name` bound to a
/// function of `origin`.
pub func symTableNoteBareFuncUse(tbl: in SymbolTable, origin: in String, name: in String, sp: in Span): Unit {
  val f = useFileForSiblingCheck(tbl, sp)
  if f < 0 {
    return
  }
  if not symTableBareFuncVisible(tbl, origin, name) {
    return
  }
  match fileBareFuncVia(tbl, f, origin, name) {
    case Some(_) -> {
      return
    }
    case None -> ()
  }
  var j = 0
  while j < fileTableSize(tbl) {
    if j != f {
      match fileBareFuncVia(tbl, j, origin, name) {
        case Some(via) -> if via.length > 0 { reportSiblingImport(tbl, f, j, name, via, sp); return }
        case None -> ()
      }
    }
    j = j + 1
  }
}

/// `symTableNoteBareUse` for a qualified reference `pkg.member` written at
/// `sp` that the union of the package's imports lets name `pkg`: an import
/// of `pkg` in any form, or, when `transitive`, one whose own imports reach
/// it.  An alias rewritten to its package (`Q.f` to `P.f`) is checked here
/// too, so the advice names the sibling's `import P as Q`.
pub func symTableNoteQualifiedUse(
  tbl: in SymbolTable,
  pkg: in String,
  member: in String,
  sp: in Span,
  transitive: in Bool,
): Unit {
  val f = useFileForSiblingCheck(tbl, sp)
  if f < 0 {
    return
  }
  match fileQualifiedVia(tbl, f, pkg, transitive) {
    case Some(_) -> {
      return
    }
    case None -> ()
  }
  var j = 0
  while j < fileTableSize(tbl) {
    if j != f {
      match fileQualifiedVia(tbl, j, pkg, transitive) {
        case Some(via) -> if via.length > 0 { reportSiblingImport(tbl, f, j, pkg + "." + member, via, sp); return }
        case None -> ()
      }
    }
    j = j + 1
  }
}

/// Whether the file a name written at `sp` is judged by imports, itself,
/// every package of `pkgs`; true outside a package of several files.  A
/// T0123 between packages that different files import says so.
pub func symTableFileImportsAll(tbl: in SymbolTable, pkgs: in List[String], sp: in Span): Bool {
  val f = useFileForSiblingCheck(tbl, sp)
  if f < 0 {
    return true
  }
  val fsc = scopeOfFile(tbl.resolveCtx[0], f)
  for p in pkgs {
    if not fsc.whole.containsKey(p) and not fsc.directPkgs.containsKey(p) {
      return false
    }
  }
  true
}

/// The T0219 errors noted while checking the package, in the order noted.
pub func symTableSiblingImportErrors(tbl: in SymbolTable): List[Diagnostic] {
  tbl.siblingImportErrors
}

// The interface a `where` constraint names: a bare name resolves in scope, a
// package-qualified one (`Std.Log.Logger`, also what an aliased
// `Log.Logger` becomes) in that package.
pub func constraintInterfaceSym(tbl: in SymbolTable, name: in String): Option[Symbol] {
  var dot = -1
  var i = 0
  while i < name.length {
    if name.substring(i, 1) == "." {
      dot = i
    }
    i = i + 1
  }
  val found = if dot > 0 {
    symTableTryFindInPackage(tbl, name.substring(0, dot), name.substring(dot + 1))
  } else {
    symTableTryFindOne(tbl, name)
  }
  match found {
    case Some(sym) -> match sym.kind { case DKInterface(_, _) -> found; case _ -> None }
    case None -> None
  }
}

// True when `sym` is reachable from another package (`pub` or `internal`) —
// mirrors the visibility gate `checkImportedVisibility` (T0097) already
// enforces post-resolution; a package-private symbol in some other imported
// package was never a *legal* candidate, so it must not count toward an
// ambiguity diagnosis either (#6287).
func symIsCrossPackageVisible(sym: in Symbol): Bool {
  match sym.visibility {
    case Some(_) -> true
    case None -> false
  }
}

// The distinct packages, in encounter order, whose declarations a bare `name`
// collides between in the checked package (#6287): the packages the resolver
// finds at the step that decides the name, in any file.  Length 0 or 1 means
// `name` is not ambiguous; 2+ means a bare reference cannot tell which
// package's declaration is meant and must be qualified.  A declaration of the
// package itself wins its step outright and is never ambiguous.
pub func symTableAmbiguousImportPackages(tbl: in SymbolTable, name: in String): List[String] {
  val pkgs: List[String] = newList()
  val files = match resolverAllFiles(tbl) { case Some(f) -> f; case None -> return pkgs }
  val ctx = tbl.resolveCtx[0]
  val perFile: List[String] = newList()
  for fid in files {
    val fsc = scopeOfFile(ctx, fid)
    val colliding = ambiguousPackages(ctx.tbl, fsc, name, UseValue)
    for p in colliding {
      if not pkgs.contains(p) {
        pkgs.add(p)
      }
    }
    for p in winningPackages(ctx.tbl, fsc, name, UseValue) {
      if not perFile.contains(p) {
        perFile.add(p)
      }
    }
  }
  // Two files that each reach a different package for the name collide too.
  if pkgs.count == 0 and perFile.count >= 2 {
    return perFile
  }
  pkgs
}

// Whether `pkg` is one of the current scope's direct imports, as opposed to
// a package it reaches through a whole import's own imports.
pub func symTableIsDirectImport(tbl: in SymbolTable, pkg: in String): Bool {
  symTableScopeAllows(tbl, pkg)
}

// The alias the checked package's files give the package `pkg` (`import P as
// Q`), when any file does.
pub func symTableAliasOfPackage(tbl: in SymbolTable, pkg: in String): Option[String] {
  if tbl.resolveCtx.count == 0 {
    return None
  }
  for fsc in tbl.resolveCtx[0].scopes {
    for alias in mapKeys(fsc.aliases) {
      if fsc.aliases[alias] == pkg {
        return Some(value = alias)
      }
    }
  }
  None
}

/// `segs`, written at `sp`, with an import alias or renamed import of the file
/// being checked expanded to the package path it names
/// (`Lyric.Resolve.expandImportHead`, docs/70 §4.4).  A head only another file
/// of the package binds expands too, and is T0219 when this file imports the
/// package it names (when it does not, the qualified reference is reported
/// instead).  A synthetic item, which lies in no file, reads every file's
/// imports.
pub func symTableExpandImportHead(tbl: in SymbolTable, segs: in List[String], sp: in Span): Option[List[String]] {
  val order = match resolverFileOrder(tbl) { case Some(o) -> o; case None -> return None }
  val ctx = tbl.resolveCtx[0]
  val own = symTableCurrentFile(tbl)
  if own < 0 {
    for fid in order {
      match expandImportHead(scopeOfFile(ctx, fid), segs) {
        case Some(full) -> return Some(value = full)
        case None -> ()
      }
    }
    return None
  }
  val ownScope = scopeOfFile(ctx, own)
  match expandImportHead(ownScope, segs) {
    case Some(full) -> return Some(value = full)
    case None -> ()
  }
  if symTableIsSpliceFile(tbl, own) {
    return None
  }
  // A head the file gives a meaning of its own is not a sibling's.
  match resolveBare(ctx.tbl, ownScope, segs[0], UseValue) {
    case RUnresolved(_, _) -> ()
    case _ -> return None
  }
  for fid in order {
    if fid != own {
      val other = scopeOfFile(ctx, fid)
      match expandImportHead(other, segs) {
        case Some(full) -> {
          reportSiblingHead(tbl, ownScope, other, segs[0], own, fid, sp)
          return Some(value = full)
        }
        case None -> ()
      }
    }
  }
  None
}

// T0219 for the head `head` that only the file scope `other` binds, when the
// file `own` imports the package it names.
func reportSiblingHead(
  tbl: in SymbolTable,
  ownScope: in FileScope,
  other: in FileScope,
  head: in String,
  own: in Int,
  fid: in Int,
  sp: in Span,
): Unit {
  match mapGet(other.heads, head) {
    case Some(pkg) -> if ownScope.directPkgs.containsKey(pkg) {
      match mapGet(other.directPkgs, pkg) {
        case Some(via) -> reportSiblingImport(tbl, own, fid, head, via, sp)
        case None -> ()
      }
    }
    case None -> match mapGet(other.names, head) {
      case Some(bs) -> if bs.count == 1 and ownScope.directPkgs.containsKey(bs[0].pkg) {
        reportSiblingImport(tbl, own, fid, head, bs[0].via, sp)
      }
      case None -> ()
    }
  }
}

// The package the alias `name` of an aliased import (`import P as name`) stands for, in the
// checked package's files.
pub func symTablePackageOfAlias(tbl: in SymbolTable, name: in String): Option[String] {
  if tbl.resolveCtx.count == 0 {
    return None
  }
  for fsc in tbl.resolveCtx[0].scopes {
    match mapGet(fsc.aliases, name) {
      case Some(pkg) -> return Some(value = pkg)
      case None -> ()
    }
  }
  None
}

// Whether any file of the checked package binds `name` as the alias of an
// aliased import.
pub func symTableIsImportAlias(tbl: in SymbolTable, name: in String): Bool {
  if tbl.resolveCtx.count == 0 {
    return false
  }
  for fsc in tbl.resolveCtx[0].scopes {
    if fsc.aliases.containsKey(name) {
      return true
    }
  }
  false
}

// How near a package imported whole is to the checked package: 1 when a file
// imports it whole, 2 when it is reached only through the re-export of one a
// file imports whole, -1 when no file imports it whole.
pub func symTableWholeImportTier(tbl: in SymbolTable, pkg: in String): Int {
  if tbl.resolveCtx.count == 0 {
    return -1
  }
  var tier = -1
  for fsc in tbl.resolveCtx[0].scopes {
    match mapGet(fsc.whole, pkg) {
      case Some(r) -> match r { case ReachDirect(_) -> return 1; case ReachReexport(_) -> { tier = 2 } }
      case None -> ()
    }
  }
  tier
}
