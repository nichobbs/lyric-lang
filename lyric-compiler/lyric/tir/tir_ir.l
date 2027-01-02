//! tir_ir.l - Lyric.Tir: the typed IR (docs/70 §6.2, D319).
//!
//! `TExpr` is a separate set of types, not an annotated AST: a TIR value
//! cannot exist without its types.  Every implicit operation is a node
//! (`XConvert`), every call has a resolved `Callee` and its arguments in
//! parameter order with defaults filled in, and a name is a `SymbolId` or a
//! `LocalId`, never a string to look up.  `Lyric.Tir.Verify` checks the
//! invariants this model cannot state by construction.
package Lyric.Tir

import Std.Core
import Std.Collections
import Lyric.Lexer
import Lyric.Symbols

/// A field of a record, an exposed record or a union case: the declaring
/// symbol, the field's name, and its position among the declaration's fields.
pub record FieldRef {
  owner: SymbolId
  name: String
  index: Int
}

/// How a lowering words its refusal of a call to a generic it has no method for, followed by the callee's DefPath key;
/// `Lyric.Pipeline.pipeHeldBackRefusal` reads it back to explain the refusal (`I0008`, D1548).
pub func genericCallRefusal(): String {
  "a call of a generic function: "
}

/// What a host member is.
pub union HostMemberKind {
  case HMMethod
  case HMConstructor
  case HMPropertyGet
  case HMPropertySet
  case HMFieldGet
  case HMFieldSet
  case HMIndexerGet
  case HMIndexerSet
}

/// A member of a host type, resolved from the host's metadata at check time
/// (docs/70 §5.3).  `params` and `ret` are the member's signature as Lyric
/// types, with the owner's type arguments substituted.
pub record HostMemberRef {
  owner: HostTypeRef
  name: String
  kind: HostMemberKind
  isStatic: Bool
  params: List[TParamTy]
  ret: Ty
  /// How many of the last `params` the call leaves out: the host fills each with the default its
  /// metadata declares (an optional parameter).  A call has `params.count - omitted` arguments.
  omitted: Int = 0
  /// The type arguments of a generic host method, inferred from the call's arguments (`Array.IndexOf<T>`
  /// called with an `Int` array has `[Int]`, D766).  `params` and `ret` already have them substituted; a
  /// backend that instantiates the method reads them here.  Empty for a method that is not generic.
  typeArgs: List[Ty] = newList()
}

/// The operations the compiler implements itself on built-in types: the
/// arithmetic, comparison and logic of scalars, and the named built-ins.
/// Operators on declared types are calls to their `Direct` method instead.
pub union IntrinsicOp {
  case IoAdd
  case IoSub
  case IoMul
  case IoDiv
  case IoMod
  case IoNeg
  case IoNot
  case IoBitAnd
  case IoBitOr
  case IoBitXor
  case IoEq
  case IoNeq
  case IoLt
  case IoLte
  case IoGt
  case IoGte
  /// A built-in function by its name in the built-in table (`println`,
  /// `toString`, ...), whose signature is declared there.
  case IoBuiltin(name: String)
  /// `T.tryFrom(x)` on a distinct or range type `T`: the argument (the
  /// underlying type) checked into `T`, as `Result[T, String]`; `T` is the first
  /// type argument of the node's type.
  case IoTryFrom
  /// A call of a wire's generated factory (docs/01 wire blocks): `App.bootstrap(provided...)`, which
  /// builds the bindings and has type `Unit`, or `App.binding()`, the accessor of an exposed binding,
  /// which has the binding's declared type.  `owner` is the wire's `Pkg::Name` key; `member` is
  /// `bootstrap` or the binding's name.
  case IoWire(owner: String, member: String)
}

pub union Callee {
  /// A declared function or method, instantiated at `typeArgs`.
  case Direct(sym: SymbolId, typeArgs: List[Ty])
  /// A method of an interface, dispatched on the receiver; `ifaceArgs` are the
  /// interface's own type arguments.
  case Interface(iface: SymbolId, ifaceArgs: List[Ty], method: SymbolId, typeArgs: List[Ty])
  /// A call through a function value.
  case Indirect(fnValue: TExpr)
  case Extern(member: HostMemberRef)
  case Intrinsic(op: IntrinsicOp)
}

/// An argument, with its mode.  `out` and `inout` arguments are places.
pub union TArg {
  case TArgIn(value: TExpr)
  case TArgOut(place: TPlace)
  case TArgInout(place: TPlace)
}

/// How an index expression is performed.
pub union IndexKind {
  case IkArray
  case IkSlice
  case IkString
  case IkList
  case IkMap
  /// The built-in `buffer[T]`: an element read or write, bounds-checked.
  case IkBuffer
  /// A record's `index` method.
  case IkMethod(sym: SymbolId)
  case IkHost(member: HostMemberRef)
}

/// The conversions the checker accepts implicitly, made explicit.  The source
/// type is `inner.ty`; the result type is the node's `ty`.
pub union ConvKind {
  /// Numeric widening to `to`.
  case CvWiden(to: TPrimKind)
  /// A value of the underlying type becomes the distinct type `sym`.
  case CvWrapDistinct(sym: SymbolId)
  case CvUnwrapDistinct(sym: SymbolId)
  /// A check that the value lies in the node type's range; panics otherwise.  `subject` names the checked
  /// position in the panic message (`Point field x`, `argument 1`); None where the checker names nothing,
  /// which a backend reads as a position it names itself or, for a plain call argument, that the callee checks.
  case CvRangeCheck(subject: Option[String])
  /// A refined value used as its underlying type.
  case CvUnrefine
  /// A value used as an interface it implements.
  case CvUpcast(iface: SymbolId)
  /// A Lyric value passed as a host type.
  case CvBoxToHost(host: HostTypeRef)
  /// A host call's result used as the Lyric type the checker gave the call (an array as a
  /// slice, a possibly null string as `String?`, a host enum as `Int`, a host task as a
  /// `Task[T]`). The operand has the host type and the node the Lyric type.
  case CvFromHost
  case CvToSlice
  case CvToList
  /// `T` used as `T?`.
  case CvLiftNullable
  /// A `T?` read as an `Option[T]` (D1711): `None` when it is null, else `Some` of the value.
  case CvNullableToOption
  /// An expression of type `Never` used where a value is expected.
  case CvFromNever
  /// A value used at the same generic type with other type arguments each of which the
  /// original's converts to (covariant conversion, language reference 2.11): a recursive
  /// union (`Tree[English]` as `Tree[Greeter]`), a collection (`List[Result[English, String]]`
  /// as `List[Result[Greeter, String]]`).  The node type and the operand's have the same head
  /// and arity; how a backend represents the result (the same value, or one rebuilt per
  /// argument) is its own choice.
  case CvCovariant
  /// A closure passed as a C callback (docs/01 §11.6): the operand has the closure type and the
  /// node the declared callback type, which is the closure's with one extra parameter, the
  /// userdata slot (`NativeUserdata`, or a trailing `NativePtr[Byte]`).  The slot is where a
  /// backend puts the closure's own pointer.
  case CvCallback
  /// A closure passed as the userdata pointer of a C callback API (`NativeUserdata` or
  /// `NativePtr[Byte]`): the pointer is the closure itself.
  case CvClosureAsPointer
  /// A `Long` taken as a `Nat` (the argument of a `Nat`-backed distinct or range type's `from`):
  /// the value must be non-negative and panics otherwise, as `.toNat()` does.
  case CvLongToNat
  /// A function value whose result is `Never` used as one with the same parameters and another
  /// result: it never returns, so the conversion changes the type only.
  case CvNeverFn
  /// A pointer in one spelling of a C callback's userdata slot used as the other (`NativePtr[Byte]`, which
  /// `nativeKeepCallback` returns, where a `NativeUserdata` is wanted, or back): the same pointer.
  case CvUserdataSlot
  /// The same bits read at the other signedness of the same width (`ULong` as `Long`, `UInt` as `Int`, or back):
  /// no range check and no rounding, so it is the identity on the value's representation (D508).  The operand
  /// and the node are `Int`/`UInt` or `Long`/`ULong`, one each.
  case CvReinterpret
  /// A value written to an erased slot: the JVM's `Object` slot of a generic type, whose declared type is a bare
  /// type parameter (`Lyric.Tir.Erase`, docs/70 section 7.3, D930).  The node has its operand's type; the backend
  /// boxes a primitive and leaves a reference as it is.
  case CvErase
  /// A value read from an erased slot, at the type the use gives it: the backend casts (or unboxes) the `Object` it
  /// finds there to the class of that type's erasure.  The node has its operand's type.
  case CvUnerase
}

pub union ShortOp {
  case ShAnd
  case ShOr
  case ShImplies
  case ShCoalesce
}

pub union AssignKind {
  case AkSet
  case AkAdd
  case AkSub
  case AkMul
  case AkDiv
  case AkMod
}

pub union CaptureMode {
  case CmByValue
  case CmByRef
}

pub record Capture {
  local: LocalId
  mode: CaptureMode
}

/// A local variable, parameter or pattern binding.
pub record LocalDecl {
  id: LocalId
  name: String
  ty: Ty
  mutable: Bool
}

pub union TLit {
  case TLInt(value: Long)
  case TLFloat(value: Double)
  case TLChar(codepoint: Int)
  case TLString(text: String)
  case TLBool(value: Bool)
  case TLUnit
}

pub record TPlace {
  ty: Ty
  kind: TPlaceKind
  /// The source span of the place as written (the argument of an `out`/`inout` parameter, the target of an
  /// assignment); no source for a place the builder or a pass makes.  A backend reports a diagnostic about the place
  /// here (docs/70 phase 4a, #9605).
  span: Span = noSourceSpan()
  /// The name a failed range check gives a compound assignment to this place (`r.f += 1` where `f` is
  /// range-refined, #8031); None where the checker names nothing.
  rangeSubject: Option[String] = None
}

pub union TPlaceKind {
  case PlLocal(local: LocalId)
  case PlGlobal(sym: SymbolId)
  case PlField(recv: TExpr, field: FieldRef)
  case PlIndex(recv: TExpr, idx: TExpr, how: IndexKind)
}

pub record TPat {
  id: NodeId
  ty: Ty
  span: Span
  kind: TPatKind
}

pub record TFieldPat {
  field: FieldRef
  pat: TPat
}

pub union TPatKind {
  case TpWild
  /// Binds the matched value; `inner` further restricts it (`x @ pat`).
  case TpBind(decl: LocalDecl, inner: Option[TPat])
  case TpLit(lit: TLit)
  case TpRange(lo: TLit, hi: TLit, inclusive: Bool)
  /// A union or enum case, with one pattern per payload field.
  case TpCtor(sym: SymbolId, args: List[TPat])
  case TpRecord(sym: SymbolId, fields: List[TFieldPat])
  case TpTuple(elems: List[TPat])
  case TpTypeTest(inner: TPat, ty: Ty)
  /// Every alternative binds the same locals.
  case TpOr(alts: List[TPat])
  /// A reference to a compile-time constant (`@NAME`).
  case TpConst(sym: SymbolId)
}

pub record TArm {
  pat: TPat
  guard: Option[TExpr]
  body: TExpr
}

pub record TCatch {
  binding: Option[LocalDecl]
  exceptionType: String
  body: TExpr
}

/// A field a record copy replaces, with its new value.
pub record TFieldUpdate {
  field: FieldRef
  value: TExpr
}

pub record TExpr {
  id: NodeId
  ty: Ty
  span: Span
  kind: TExprKind
}

pub union TExprKind {
  case XLit(lit: TLit)
  case XLocal(local: LocalId)
  case XGlobal(sym: SymbolId, typeArgs: List[Ty])
  /// The value of a value-generic parameter of the declaration being built (`N` of `N: Nat`): the
  /// parameter `index` of `owner`, whose `TTypeParam.valueTy` is the type of the node.  Like a type
  /// parameter it is bound by a call's instantiation and removed by monomorphisation (phase 3c).
  case XValueParam(owner: SymbolId, index: Int)
  case XCall(callee: Callee, args: List[TArg])
  /// A record or union case value; `fields` are in declaration order with
  /// defaults filled in.
  case XConstruct(sym: SymbolId, fields: List[TExpr])
  case XField(recv: TExpr, field: FieldRef)
  /// A record `.copy(...)`: the value of `base` with the listed fields replaced, of the
  /// same type.  `base` is evaluated once, before the updates, which run in source order.
  case XCopy(base: TExpr, updates: List[TFieldUpdate])
  /// A copy of the array `inner`, of the same type, made where the checker's array copy sites say a
  /// stored array must not share storage with its source (`SymbolTable.arrayCopySites`, D167): a
  /// read of an array out of a place that is then stored, passed on, returned or put in a record.
  /// A read that is only inspected or written through (an index receiver, `.length`, `==`, an
  /// assignment target, an `inout` argument) is not wrapped.
  case XArrayCopy(inner: TExpr)
  /// The zero value of the array type `ty`: the value of a `var a: array[N, T]` with no
  /// initializer.  An element is zero as `zeroExprFor` defines it: `0`, `0.0`, `false`, `'\0'`, an
  /// array of zero elements, or a record of zero fields (not an all-zero bit pattern: a record
  /// element may hold a reference).  `ty` may also be a host value type (`TExtern`): its default value, the
  /// call of its implicit parameterless constructor (`TimeSpan.new()`).
  case XZeroValue(ty: Ty)
  /// The index of an array, slice, string, list or buffer is `Int` or any other integer primitive
  /// (`Long`, `Byte`, `UInt`, `ULong`), which a backend range checks before narrowing.
  case XIndex(recv: TExpr, idx: TExpr, how: IndexKind)
  case XConvert(kind: ConvKind, inner: TExpr)
  case XTuple(elems: List[TExpr])
  case XListLit(elems: List[TExpr])
  /// Every part is a `String`: literal text is an `XLit`.
  case XInterp(parts: List[TExpr])
  case XRange(lo: TExpr, hi: TExpr, inclusive: Bool)
  case XShort(op: ShortOp, lhs: TExpr, rhs: TExpr)
  case XIf(cond: TExpr, thenBranch: TExpr, elseBranch: Option[TExpr])
  case XMatch(scrutinee: TExpr, arms: List[TArm], exhaustive: Bool)
  case XBlock(stmts: List[TStmt], tail: Option[TExpr])
  case XUnsafe(body: TExpr)
  case XLambda(params: List[LocalDecl], captures: List[Capture], body: TExpr)
  case XAwait(inner: TExpr)
  case XSpawn(inner: TExpr)
  case XYield(inner: TExpr)
  /// The `?` operator on a `Result` or `Option` operand.
  case XPropagate(inner: TExpr)
  case XOld(inner: TExpr)
  case XResult
  case XForall(binders: List[LocalDecl], whereExpr: Option[TExpr], body: TExpr)
  case XExists(binders: List[LocalDecl], whereExpr: Option[TExpr], body: TExpr)
  case XAssign(place: TPlace, op: AssignKind, value: TExpr)
}

pub record TStmt {
  id: NodeId
  span: Span
  kind: TStmtKind
}

pub union TStmtKind {
  case TsLet(pat: TPat, init: TExpr)
  case TsVar(decl: LocalDecl, init: Option[TExpr])
  case TsExpr(expr: TExpr)
  case TsReturn(value: Option[TExpr])
  case TsBreak(label: Option[String])
  case TsContinue(label: Option[String])
  case TsThrow(expr: TExpr)
  case TsTry(body: TExpr, catches: List[TCatch], finallyBody: Option[TExpr])
  case TsDefer(body: TExpr)
  case TsScope(binding: Option[LocalDecl], body: TExpr)
  case TsFor(label: Option[String], pat: TPat, iter: TExpr, body: TExpr)
  case TsWhile(label: Option[String], cond: TExpr, body: TExpr)
  case TsLoop(label: Option[String], body: TExpr)
  /// A loop `invariant:` clause, at the head of the loop body, with its formatter-rendered text for the violation
  /// message (`LoopInvariantViolated: invariant <text>`).
  case TsInvariant(expr: TExpr, text: String)
}

/// A generic parameter of a declaration.  A value parameter has `valueTy`.
pub record TTypeParam {
  name: String
  bounds: List[Ty]
  valueTy: Option[Ty]
}

pub record TParamDecl {
  local: LocalDecl
  mode: TMode
  dflt: Option[TExpr]
}

/// A function or method with a body, ready to verify and lower.
pub record TFnDecl {
  sym: SymbolId
  typeParams: List[TTypeParam]
  params: List[TParamDecl]
  ret: Ty
  isAsync: Bool
  preconds: List[TExpr]
  postconds: List[TExpr]
  body: Option[TExpr]
  span: Span
  /// A protected entry's `when:` guard, a `Bool` over the receiver's fields and the entry's
  /// parameters.  The TIR carries no locks: backends lower locking and the wait from this.
  barrier: Option[TExpr] = None
  /// How many of the leading `typeParams` belong to the generic type or `impl` a member is declared
  /// in (0 for a function, or a member of a type that declares none): a call instantiates them from
  /// the receiver's type arguments, then the member's own.
  ownerParamCount: Int = 0
  /// An `async func` whose body yields: `ret` is the type of each yielded value and the body is the
  /// generator's code, a `Unit` block, not a value of `ret`.
  isGenerator: Bool = false
  /// The `"Type.Member"` of an `@externTarget` function, which has no body: what a backend that emits the function as a stub
  /// over the host member reads it from (D1095).  Empty for every other function.
  externTarget: String = ""
  /// `"static"` or `"instance"` when the function carries `@externStatic` or `@externInstance` (both: `"static"`, as the MSIL
  /// resolver reads them), the choice between overloads of one target a backend makes; empty otherwise (D1097).
  externHint: String = ""
  /// The source text of each `requires:` and `ensures:` clause as the formatter renders it, parallel to `preconds` and
  /// `postconds`: what a contract violation message prints (`PreconditionViolated: Owner.f requires x > 0`).  TIR has no
  /// source text of its own; the builder records it from the clause.  Empty for a declaration read from an interface.
  precondTexts: List[String] = newList()
  postcondTexts: List[String] = newList()
  /// Declared `pub`: a public function is an invariant boundary (docs/08 §7.1), where a value of a type
  /// that declares `invariant:` clauses is checked as it crosses (D507).
  isPublic: Bool = false
  /// Declared `internal`: visible to the whole package and the hidden-export rule does not mark it (D1345); `isPublic` stays false, so it is
  /// not an invariant boundary.
  isInternal: Bool = false
  /// The declaration carries at least one annotation.  With `isPublic` and the name this is all the hidden-export rule of the
  /// JVM and MSIL backends reads (a non-`pub` function other than `main`, a `__` helper or an annotated one, D1222), so a backend
  /// without the AST can decide it from the TIR declaration alone (D1233).
  annotated: Bool = false
  /// The `invariant:` clauses of the protected type a member belongs to, built in the member's scope (a bare field
  /// name is a field of the receiver), and their formatter-rendered text: asserted after the member's own
  /// postconditions at every way out of it (docs/08 §7.1, D509).
  invariants: List[TExpr] = newList()
  invariantTexts: List[String] = newList()
  /// Whether the member's `requires:` clauses are part of a public boundary: a `pub` function, a member of a `pub` type, an
  /// `impl` member (reached through its interface).  The release contract policy (book chapter 17, section 17.4) keeps
  /// exactly these `requires:` clauses and drops every `ensures:` (#9763).
  requiresPublic: Bool = false
  /// How many leading statements of the body, once `Tir.Contracts` has elaborated it, are the entry checks (the `old(..)` snapshots, the
  /// boundary checks and the `requires:` asserts): the body proper starts after them.  A protected member's `when:` barrier is waited on
  /// between the two (docs/08 §8.2: `requires:` first, then the barrier).  0 when the pass did not elaborate the function.
  entryChecks: Int = 0
  /// False for an `impl` member of an interface of another package whose contract the build could not read: the
  /// clauses the member must assert are not all in `preconds`/`postconds`, and a backend that lowers it without
  /// them keeps what the AST path asserts (D1170).
  inheritsKnown: Bool = true
}

/// A callable's signature, as a call checks against it.
pub record TSig {
  typeParamCount: Int
  params: List[TParamTy]
  ret: Ty
  isAsync: Bool
  /// An `async func` whose body yields (`TFnDecl.isGenerator`): a call of it is the iterable of a `for` and nothing else (D1038).
  isGenerator: Bool = false
}

pub record TFieldSig {
  name: String
  ty: Ty
  mutable: Bool
  /// The field's declared default when it is a literal (`n: Int = 0`), which a construction that leaves the field out
  /// takes.  A default that is any other expression is not recorded here.
  dflt: Option[TLit] = None
}

pub union TSymKind {
  case TSkFunc
  case TSkType
  /// A union or enum case, constructed as `XConstruct`.
  case TSkCase
  case TSkVal
  case TSkConst
  case TSkInterfaceMethod
  /// An entry or `func` of a protected type: callable like a method, with the protected
  /// value as the first parameter and the lock taken by the backend (docs/70 §6.2).
  case TSkEntry
}

/// What the verifier needs to know about a declaration it meets: this
/// package's own, and every loaded interface's.  `sig` is present for a
/// callable and for a case (its payload as parameters, result the union);
/// `fields` for a record, an exposed record and a case.  `mutable` is for a
/// `var` global.
pub record TSymEntry {
  sym: SymbolId
  kind: TSymKind
  typeParamCount: Int
  sig: Option[TSig]
  fields: List[TFieldSig]
  /// A global value's type; for a `type X = Under` (distinct) declaration the underlying type.
  ty: Option[Ty]
  mutable: Bool
  /// True for the entry of a record or exposed record declared in a package of the build (not of an opaque or
  /// protected type, which carry `fields` too): a pass may construct it from `fields` and their literal defaults (a record with a field whose default is any other
  /// expression is not marked).
  isRecord: Bool = false
  /// True for a record of the build whose `==` is identity (`isStructuralEqRecord` is false: a `ref record` that does not derive `Equals`, or a record with a `var` field): a
  /// backend gives the class of an instance of it no structural `Equals` and `GetHashCode` (#10261).  Not part of the package interface: the entry of a restored record
  /// reads false, as before.
  identityEq: Bool = false
  /// True for the entry of an interface type: `==` on two of its values is the value's own equality (D1647).
  isInterface: Bool = false
}

/// An `impl Iface[args] for Target { ... }` block (#7791, D860): which interface a type implements at which
/// arguments, and the members that implement it.  The impl's own type parameters (`impl[T] Holder[T] for Box[T]`)
/// are `TParam(owner = sym, index)`, so `target` and `ifaceArgs` are written over the same parameters and a pass
/// that instantiates the impl binds them from the target's instantiation.
pub record TImplDecl {
  /// The impl block's DefPath symbol (`Pkg::Target::$impl(Iface[args])`), the owner of its type parameters.
  sym: SymbolId
  /// The impl's own type parameter names, in order.
  typeParams: List[String]
  target: Ty
  iface: SymbolId
  ifaceArgs: List[Ty]
  /// The members the block declares, each a function the package declares.
  members: List[SymbolId]
  span: Span
}

/// A module-level `val` or `const` (D1035): its symbol (the DefPath `Pkg::name` a read `XGlobal` names), its type and
/// its initialiser as a typed expression of that type.  A value is initialised once, in the order the package
/// declares them (an initialiser may read an earlier value of the package), and a package's values are initialised after
/// those of the packages it imports.  The initialiser is built where no function is, so it has no parameters and no
/// receiver; a `@build_const` value is the literal the build substituted for its fallback.  A binding the builder cannot
/// express (a destructuring `val`) is not listed and is counted as uncovered.
pub record TModuleVal {
  sym: SymbolId
  name: String
  ty: Ty
  /// True for a `const`, false for a `val`.
  isConst: Bool
  /// True for a `pub` declaration: another package reads it.
  isPub: Bool
  init: TExpr
  span: Span
}

/// How a wire member is provided (docs/01 wire blocks): `@provided` is a parameter of the generated `bootstrap`; `singleton`, a
/// `local` and a `bind` are built once by `bootstrap`, in dependency order (a `bind` is stored under the simple name of its
/// interface).  A `scoped` binding is carried too, though no backend lowers it yet (#2972).
pub union TWireKind {
  case TwProvided
  case TwSingleton
  case TwLocal
  case TwBind
  /// `scoped[S] name = init`: one per scope of type `S` (docs/01).  No backend lowers it yet (#2972): the declaration is carried so
  /// that no member is outside the TIR, and a backend reports it by name.
  case TwScoped(scopeName: String)
}

/// One member of a wire: a symbol (the DefPath `Pkg::Wire::name`, which a read of the member inside a later initialiser names as
/// `XGlobal`), its declared type and, for every kind but `TwProvided`, the initialiser as a typed expression of that type.  An
/// initialiser reads an earlier or later member of the same wire through `XGlobal` of the member's symbol: a backend orders the
/// members by those reads.
pub record TWireMember {
  sym: SymbolId
  name: String
  kind: TWireKind
  ty: Ty
  init: Option[TExpr]
  span: Span
}

/// A `wire { ... }` block (docs/58 templates are already expanded away by `Lyric.WireExpand`): its members in declaration order
/// and the names of the exposed bindings.  The backends emit a class with a `bootstrap(provided...)` factory and an accessor per
/// exposed binding; a call of either is `IoWire` (D684).
pub record TWireDecl {
  sym: SymbolId
  name: String
  members: List[TWireMember]
  exposes: List[String]
  isPub: Bool
  span: Span
}

/// A member's initialiser as the body of a function with no parameters that returns the member's type, as `moduleValAsFn` does for a
/// module value: a pass written over functions rewrites it.  A `@provided` member has no initialiser and is returned as it is.
pub func wireMemberAsFn(m: in TWireMember): TFnDecl {
  TFnDecl(
    sym = m.sym,
    typeParams = newList(),
    params = newList(),
    ret = m.ty,
    isAsync = false,
    preconds = newList(),
    postconds = newList(),
    body = m.init,
    span = m.span
  )
}

pub func wireMemberWithBody(m: in TWireMember, f: in TFnDecl): TWireMember {
  match m.init {
    case Some(_) -> m.copy(init = f.body)
    case None -> m
  }
}

/// `wires` with `f` applied to each member's initialiser as the body of a function.
pub func mapWires(wires: in List[TWireDecl], f: in (TFnDecl) -> TFnDecl): List[TWireDecl] {
  val res: List[TWireDecl] = newList()
  for w in wires {
    val ms: List[TWireMember] = newList()
    for m in w.members {
      match m.init {
        case Some(_) -> ms.add(wireMemberWithBody(m, f(wireMemberAsFn(m))))
        case None -> ms.add(m)
      }
    }
    res.add(w.copy(members = ms))
  }
  res
}

/// Whether `name` is a function the pipeline had the checker write for a generic body's `toString` or `==` (D1093,
/// `showHelperFor`, `eqHelperFor`): it has no declaration in the source, only in the typed IR.
pub func isPipelineHelperName(name: in String): Bool = name.startsWith("__lyric_str_") or name.startsWith("__lyric_eqat_")

pub record TPackage {
  name: String
  symbols: List[TSymEntry]
  funcs: List[TFnDecl]
  /// The package's `impl` blocks (D860).  A pass that rebuilds the package keeps them.
  impls: List[TImplDecl] = newList()
  /// The package's module-level values, in declaration order (D1035).  A pass that rebuilds the package keeps them.
  vals: List[TModuleVal] = newList()
  /// The package's `wire` blocks (D1443).  A pass that rebuilds the package keeps them.
  wires: List[TWireDecl] = newList()
  /// The types the package declares, in declaration order (#8894), as written: a generic one is over its own parameters
  /// and names no instance.  A pass that rebuilds the package keeps them, but for `Lyric.Tir.Mono`, whose output has none:
  /// a backend reads them from the package it gave the pass.
  types: List[TTypeDecl] = newList()
  /// The package's `extern func` declarations, in declaration order (#8894); kept and dropped as `types`.
  externFuncs: List[TExternFuncDecl] = newList()
  /// The package's `config` blocks, in declaration order (#8894); kept and dropped as `types`.
  configs: List[TConfigDecl] = newList()
}

/// A module value's initialiser as the body of a function with no parameters (D1035): a pass written over functions
/// rewrites it, and `moduleValWithBody` puts the rewritten body back.
pub func moduleValAsFn(v: in TModuleVal): TFnDecl {
  TFnDecl(
    sym = v.sym,
    typeParams = newList(),
    params = newList(),
    ret = v.ty,
    isAsync = false,
    preconds = newList(),
    postconds = newList(),
    body = Some(value = v.init),
    span = v.span
  )
}

pub func moduleValWithBody(v: in TModuleVal, f: in TFnDecl): TModuleVal {
  match f.body {
    case Some(b) -> v.copy(init = b)
    case None -> v
  }
}

/// `vals` with `f` applied to each initialiser as the body of a function.
pub func mapModuleVals(vals: in List[TModuleVal], f: in (TFnDecl) -> TFnDecl): List[TModuleVal] {
  val res: List[TModuleVal] = newList()
  for v in vals {
    res.add(moduleValWithBody(v, f(moduleValAsFn(v))))
  }
  res
}
