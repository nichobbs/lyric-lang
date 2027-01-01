//! tir_lower.l - Msil.TirLower: the MSIL backend lowers TIR (docs/70 phase 4c, D961).
//!
//! `lowerTirFunction(env, fn, sig)` turns one `TFnDecl` into the body of the `MFunc` the AST lowering would have
//! produced, reading every type from `TExpr.ty` and every callee from the linkage table in `env`.  It looks up no name
//! and infers no type.  A function it does not cover returns `Err(TirFallback)` and keeps the AST lowering's `MFunc`;
//! the reason is counted (`TirCensus`) and printed by the build.  The code generator owns the ABI: the signature the
//! AST lowering gave the function (`TirSig`) is the signature of the lowered one, and a TIR function whose parameter
//! or result types do not map to it is refused, so a function lowered from TIR and one lowered from the AST call each
//! other freely.
//!
//! Slice 1 covers scalar functions: `Bool`, `Int`, `Long`, `Float`, `Double`, `Char` and `String` parameters, locals and
//! results, the arithmetic (checked as D163 says), comparison and logic of those types, `if`, `match` on scalar
//! patterns, `while`, `loop`, `for` over ranges, `break`, `continue`, `return`, widening conversions, assignment to
//! locals, direct calls of the unit's functions, string concatenation and `println`.
package Msil.TirLower

import Std.Core
import Std.Collections
import Std.String as Str
import Std.Environment as Environment
import Std.Parse as Parse
import Lyric.Lexer
import Lyric.Symbols
import Lyric.Tir
import Lyric.Tir.Walk
import Lyric.Tir.Build.{hostArrayName, recordEqFnKey, isHostSliceCollection, hostSliceNeedsArray}
import Msil.Lowering

/// Why a function stayed on the AST path.
pub record TirFallback {
  sym: SymbolId
  reason: String
}

/// How a callee is invoked: the MethodDef token and the signature the AST lowering registered for it.
pub record TirCallee {
  token: Int
  params: List[MsilType]
  ret: MsilType
  /// An instance method (`callvirt`): the receiver is the first argument of the TIR call and is not in `params`.
  isInstance: Bool = false
  /// The type arguments of a generic interface method (`!!n` in `params` and `ret` are over them), none otherwise.
  methodArgs: List[MsilType] = newList()
}

/// The type parameters of the generic method being lowered: its symbol `owner` binds them from index `base`.
/// `classOffset` is -1 in the method itself and, in the body of a lambda it contains, the position of the first of them
/// among the closure class's parameters.
pub record MethodVars {
  owner: Int
  base: Int
  count: Int
  classOffset: Int = -1
}

/// The runtime tokens the lowering emits by itself, taken from the code generator's context.
pub record TirTokens {
  writeLineStr: Int
  writeLineInt: Int
  writeLineLong: Int
  writeLineChar: Int
  writeStr: Int
  concat2: Int
  objectStaticEquals: Int
  stringCompareOrdinal: Int
  exceptionCtor: Int
  /// The TypeRef token of `System.Exception`, the type every `catch` clause names.
  exceptionType: Int
  /// `Exception.get_Message`, `Object.GetType` and `Type.get_Name`: `message` and `typeName` of a caught exception.
  excGetMessage: Int
  objGetType: Int
  typeGetName: Int
  objToString: Int
  /// `Object.GetHashCode()`: the `hashCode` builtin of a value (boxed when it is a scalar).
  objGetHashCode: Int
  boxInt: Int
  boxLong: Int
  boxChar: Int
  invariantCulture: Int
  doubleToStringInv: Int
  singleToStringInv: Int
  stringGetLength: Int
  stringSubstring: Int
  stringSubstring1: Int
  stringContains: Int
  stringStartsWith: Int
  stringEndsWith: Int
  stringIndexOf: Int
  stringLastIndexOf: Int
  stringReplace: Int
  stringTrim: Int
  stringTrimStart: Int
  stringTrimEnd: Int
  stringNormalize: Int
  stringIsNormalized: Int
  stringToLower: Int
  stringToUpper: Int
  /// The TypeRef tokens of the element types of a slice array (`newarr`, `stelem`).
  elemInt: Int
  elemLong: Int
  elemDouble: Int
  elemFloat: Int
  elemBool: Int
  elemChar: Int
  elemByte: Int
  elemString: Int
  /// The `System.Object` TypeRef, the element of the `object[]` a slice of `T?` is.
  elemObject: Int
  /// `Func`N+1::Invoke` and `Action`N::Invoke` of the erased delegate types, by the number of parameters N (0 to 6).
  funcInvoke: List[Int]
  actionInvoke: List[Int]
  /// The constructors of the same delegate types, `Func`N+1::.ctor(object, native int)` and `Action`N::.ctor(object, native int)`.
  funcCtor: List[Int]
  actionCtor: List[Int]
  /// `castclass System.Collections.IList`, `ICollection.get_Count` and `IList.get_Item`: a slice is a genuine array or a
  /// `List`-backed one (#2539), and the reads test which.
  ilistCast: Int
  icollGetCount: Int
  ilistGetItem: Int
  ilistClear: Int = 0
  /// `castclass System.Collections.IDictionary` and `IDictionary.Clear()`, for `Map.clear` on a `Dictionary<K, V>` of any instantiation.
  idictCast: Int = 0
  idictClear: Int = 0
  /// `HashSet<object>` (the AST lowering's erased `Set[T]`): the TypeSpec to cast a receiver with, the constructor, `get_Count`,
  /// `Add`, `Contains` and `Remove` (0 when the unit has none).
  setCast: Int = 0
  setCtor: Int = 0
  setCount: Int = 0
  setAdd: Int = 0
  setContains: Int = 0
  setRemove: Int = 0
  setClear: Int = 0
  /// `String.get_Chars(int32)`, the constructor of `IndexOutOfRangeException(string)` and the message of a read that lands on a
  /// surrogate half (the AST lowering's guard, docs/01 section 2.1, D1138).
  stringGetChars: Int = 0
  indexOorCtor: Int = 0
  surrogateIndexMsg: String = ""
  /// The constructor of `OverflowException(string)` and the message of a `toChar` outside the BMP scalar range, which the
  /// checked narrowing to `Char` throws (D-progress-1006).
  overflowCtor: Int = 0
  toCharRangeMsg: String = ""
  /// `DateTime.ToString(string)` (the ISO "o" form of `toString(DateTime)`, #2184), the `IFormattable` type and its
  /// `ToString(string, IFormatProvider)`, which render a host value type in the invariant culture (#7902).
  dateTimeToStringO: Int = 0
  iformattableType: Int = 0
  iformattableToString: Int = 0
  /// The TypeSpec tokens of `T[]` for the element types of a slice array, in the order of `arraySpecIndex`.
  arraySpecs: List[Int]
  /// The enumerator protocol of a `for` over a host collection (D1146): `castclass IEnumerable`, `IEnumerable.GetEnumerator`,
  /// `IEnumerator.MoveNext`, `IEnumerator.get_Current`, `IDisposable` as a type and its `Dispose`, and the type of the enumerator's slot.
  ienumerableCast: Int = 0
  ienumerableGetEnumerator: Int = 0
  ienumeratorMoveNext: Int = 0
  ienumeratorGetCurrent: Int = 0
  idisposableCast: Int = 0
  idisposableDispose: Int = 0
  ienumeratorTy: MsilType = MObject
  /// `Array.Copy(Array, int, Array, int, int)`, the copy of the slice builtins (D1160).
  arrayCopy: Int = 0
  /// `ICollection.CopyTo(Array, int)`, the loop-free copy of a `List`-backed slice into an array (D1160).
  icollCopyTo: Int = 0
  /// The TypeRefs of `System.UInt32` and `System.UInt64`, which an unsigned value is boxed as to render it (`toString`, `println`).
  boxUInt: Int = 0
  boxULong: Int = 0
  /// The TypeRef of `System.IntPtr`, which a `NativePtr[T]` (a `native int`) is boxed as through the erased delegate ABI.
  boxNativeInt: Int = 0
  /// `GCHandle.Alloc(object)`, `GCHandle.ToIntPtr`, `GCHandle.FromIntPtr` and `GCHandle.Free`, and the handle's value type: the C callback
  /// intrinsics `nativeKeepCallback` and `nativeReleaseCallback` pin a closure for C and free it (D229).
  gcAlloc: Int = 0
  gcToIntPtr: Int = 0
  gcFromIntPtr: Int = 0
  gcFree: Int = 0
  gcHandleTy: MsilType = MObject
  /// The MemberRef row of `Unsafe.As<TFrom, TTo>(ref TFrom)`, which reinterprets a managed pointer to a reference type as another (D183).
  unsafeAsRow: Int = 0
}

/// A distinct or range subtype as the code generator laid it out (`lowerMDistinctType`): a sealed class wrapping one `value`
/// field, with the static `from(x)` factory (a range subtype's bounds check throws there), the static `tryFrom(x)` returning
/// `Result[Self, String]` (token 0 when `Std.Core.Result` is not imported) and the field read by an unwrap.
pub record TirDistinct {
  className: String
  inner: MsilType
  fromTok: Int
  tryFromTok: Int
  tryFromRet: MsilType
  valueTok: Int
  /// The underlying type is `UInt` or `ULong`, held in a signed slot (D1201).
  isUnsigned: Bool = false
}

/// A generic interface of the build as the code generator registered it: its class (`Pkg.Holder`) and the number of its
/// type parameters.  A closed use of it is the CLR generic interface instantiated by name (D1299).
pub record TirGenericIface {
  className: String
  arity: Int
}

/// A method of a generic type of the build (a generic interface, record or union), or an `impl` member of one: the type's class
/// (`Pkg.Holder`) and arity, the method's name, and its parameter types (without the receiver) and result type in the open
/// form the code generator registered, the type's own parameters as `MTypeVar`.  A call goes through a MemberRef parented at
/// the closed instantiation of the receiver's type (`MCallvirtGeneric`, ECMA-335 III.4.21).
pub record TirGenericMethod {
  className: String
  arity: Int
  name: String
  params: List[MsilType]
  ret: MsilType
  /// Which parameters are `out` or `inout` (their `params` entry is the pointee type): empty when none is (D1428).
  byref: List[Bool] = newList()
  /// The method returns `Self`: the slot's result is the erased `object`, narrowed by the call to the closed type (D1429).
  retSelf: Bool = false
}

/// What the lowering needs from the code generator: the callable symbols of the unit, keyed by `SymbolId.id`, the
/// runtime tokens, the user-string heap and the DefPath key of each symbol.
pub record TirLowerEnv {
  pkg: String
  callees: Map[Int, TirCallee]
  tokens: TirTokens
  internString: (String) -> Int
  keys: Map[Int, String]
  keyOf: (Int) -> Option[String]
  contractsElaborated: Bool
  checkedArith: Bool
  /// The unit's non-generic records by symbol id.
  records: Map[Int, TirRecord] = newMap()
  /// The declared field types of the unit's records by symbol id, in declaration order: what tells an `array[N, T]` field from a `List[T]`
  /// one, which share a representation.
  recordFieldTys: Map[Int, List[Ty]] = newMap()
  /// The value-generic protected types of the unit (`Ring[N: Nat]`, D169) by symbol id, to the class name the declaration is specialised
  /// from: each length is its own class, `<class>__V<n>` (`Ring__V3`), as on the AST path.
  valueClasses: Map[Int, String] = newMap()
  /// The layout of each per-length class of such a type by class name (`Pkg.Ring__V3`).
  valueClassRecs: Map[String, TirRecord] = newMap()
  /// The generic per-length classes (`Slots[T, N: Nat]` at length 2 is the generic class `Slots__V2` over `T`) by class name, and their members by
  /// `<class>#<method symbol id>`.
  valueGenericRecs: Map[String, TirGenericRecord] = newMap()
  valueGenericMethods: Map[String, TirGenericMethod] = newMap()
  /// The members of those types by method symbol id, to the class name of the declaration they belong to.
  valueMembers: Map[Int, String] = newMap()
  /// The members of each per-length class as the code generator registered them, by `<class>/<name>` (`Pkg.Ring__V3/push`).
  valueCallees: Map[String, TirCallee] = newMap()
  /// The unit's non-generic unions (symbol id to class) and their cases (case symbol id to case).
  unions: Map[Int, String] = newMap()
  cases: Map[Int, TirCase] = newMap()
  /// The unit's enums (symbol id), represented as `Int` ordinals, and the ordinal of each enum case by case symbol id.
  enums: Map[Int, Bool] = newMap()
  enumCases: Map[Int, Int] = newMap()
  /// The unit's non-generic interfaces (symbol id to class).
  ifaces: Map[Int, String] = newMap()
  /// Every interface the unit's types name, generic and imported ones included (symbol ids).
  interfaceSyms: Map[Int, Bool] = newMap()
  /// The generic declarations whose parameters a member being lowered is written over (`TParam(owner, i)` is the CLR type parameter
  /// `!i` for these owners), set around the lowering of a member of a generic type (D1312).
  genericOwners: List[Int] = newList()
  /// The number of type parameters the owner declares (`ownerParamCount` of the member), as a one-element list when a member of a generic
  /// type is being lowered and empty otherwise: the closure and cell classes the member's lambdas need are generic over them (D1314).
  genericArity: List[Int] = newList()
  /// The unit's generic interfaces by symbol id, and the methods of generic types and of their `impl` blocks by method symbol id (D1299).
  genericIfaces: Map[Int, TirGenericIface] = newMap()
  genericMethods: Map[Int, TirGenericMethod] = newMap()
  /// The owner instances (D1425), by instance symbol id: a free generic called inside a member of a generic type at that type's
  /// parameters is a static method of a generic class of the build, over the same parameters; `arity` is the class's.
  ownerCallees: Map[Int, TirGenericMethod] = newMap()
  /// One element while a member with type parameters of its own (a method of an interface, a record or an `impl`) is
  /// lowered: those parameters are the method's `!!i`, or, in a lambda's closure class, the class parameters after the
  /// owner's (#9555).  Empty otherwise.
  methodVars: List[MethodVars] = newList()
  /// A function or a non-generic record of another package of the build or of the bundled standard library, by symbol
  /// id: a function's token and signature as the code generator registered them under `<package>.<name>/<arity>`, a
  /// record's class, constructor and fields.
  externOf: (Int) -> TirExtern = { id: Int -> ExNone }
  /// A method of a generic record or interface of another package that `externOf` could not tell from an overload of another
  /// parameter count (the key lists the receiver only where the declaration writes `self`): the method the call resolves to, from the
  /// call's own argument count, receiver included (D1487).
  externGenericAt: (Int, Int) -> Option[TirGenericMethod] = { id: Int, argc: Int -> None }
  /// The layouts of the standard library's `Option` cases, which the inlined `mapGet`, `isSome`, `isNone` and `unwrapOr`
  /// build and test (not closures: a record literal of the stage-0 seed cannot take a third closure field, #9682).
  optionSome: Option[TirGenericCase] = None
  optionNone: Option[TirGenericCase] = None
  /// The closure classes of the lambdas lowered so far and the heap cells of the captured `var`s, by class name, and the
  /// cell class of each local type by `<package>|<type key>`: shared by every unit of the build and drained into the
  /// module once every function is lowered (D1104).
  closures: Map[String, MRecord] = newMap()
  cellClasses: Map[String, String] = newMap()
  /// The `extern type` aliases of the build by bare name to the host class they name: a record field the AST lowering registered as the alias's
  /// placeholder class (`Db.DbConn`) is the host class (`System.Data.Common.DbConnection`) in the emitted metadata (D1258).
  externAliases: Map[String, String] = newMap()
  /// The MSIL type of an extern (host) type of no type arguments by its CLR name, as the AST lowering gives a parameter,
  /// result, local or field declared with it (docs/66, D1105): a `valuetype` for a struct or enum, a class reference
  /// otherwise; `None` for a name no `extern type` of the build declares.
  hostTy: (String) -> Option[MsilType] = { n: String -> None }
  /// The `box` token of a closed host struct (`MValueTypeGenericInst`, its TypeSpec), for a host call result a generic struct holds as `object` (D1465).
  valueTypeToken: (MsilType) -> Int = { t: MsilType -> 0 }
  /// The plan of a host call (static, instance, constructor or property read) the code generator resolves from the host's
  /// metadata with the AST lowering's own resolution (D1134); `None` when it resolves nothing or needs more than the plan can
  /// express (a generic method, a value-type receiver, a `Char` result, a default that needs a scratch local).
  hostCall: (HostCallQuery) -> Option[HostCallPlan] = { q: HostCallQuery -> None }
  /// The structural `==` of two collections of an MSIL type on the stack, as the AST lowering emits it (D172): asked with the number of locals and
  /// labels the function has so far, so the instructions refer to the next ones; `None` for a type it does not cover (D1442).
  structuralEq: (MsilType, Int, Int) -> Option[StructEqPlan] = { t: MsilType, locals: Int, labels: Int -> None }
  /// While a member of a per-length class of a value-generic protected type (`Ring__V3`) is lowered: the class's value and the position of the value
  /// parameter among the type's parameters.  The one generic member the typed IR has reads the length as a value parameter; here that is a literal.
  valueBinding: List[Int] = newList()
  /// The `.ctor(object, native int)` token of a typed host delegate (a closed `Func`/`Action` or a named delegate) as the AST lowering builds it
  /// for a lambda passed to an extern stub (D122, D1353); 0 for a type that is no delegate.
  delegateCtor: (MsilType) -> Int = { t: MsilType -> 0 }
  /// The MethodDef token the code generator registered under a function's qualified name (`<package>.<name>`), 0 for none: the trampolines of C callbacks.
  funcToken: (String) -> Int = { n: String -> 0 }
  /// The read of the case a `Result` or `Option` receiver on the stack must be (`.value`, `.error`) as the code generator lowers it for the AST path: appends the
  /// instructions to the list and answers the type left on the stack, `None` for a receiver or member it does not know (D1355).
  monadAccessor: (List[MInsn], MsilType, String) -> Option[MsilType] = { ins: List[MInsn], t: MsilType, m: String -> None }
  /// The task operations of the code generator (D1090); `None` leaves `await` outside a state machine and `spawn` on the AST path.
  tasks: Option[TirTaskEnv] = None
  /// The tokens of a `for` over an async generator (a record of one closure, built by a function for the stage-0 seed, #9682).
  genLoops: Option[TirGenLoopEnv] = None
  /// The distinct and range subtypes of the build and of the restored packages by class name (`Package.Name`); `None` for a
  /// class that is not one (a closure value, put behind a function for the stage-0 seed, #9682).
  distinct: (String) -> Option[TirDistinct] = { n: String -> None }
  /// A wire's generated static (`bootstrap` or an exposed binding's accessor) by `<package>.<Wire>.<member>/<arity>`, as the code
  /// generator registered it (a closure value, put behind a function for the stage-0 seed, #9682).
  wireMember: (String) -> Option[TirCallee] = { k: String -> None }
  /// The token of the static field a wire stores an exposed binding to, by `<package>.<Wire>/<binding>`; 0 for a name with none (D1445).
  wireField: (String) -> Int = { k: String -> 0 }
  /// See `TirUnitInput.rangeSubjects`.
  rangeSubjects: Map[String, String] = newMap()
}

/// The runtime tokens a `for` over an async generator uses, in the AST lowering's protocol (`emitCollectionForMsil`): the generator
/// is cast to `IAsyncEnumerable<object>`, `GetAsyncEnumerator(default)` gives the enumerator, each step reads
/// `MoveNextAsync().get_Result()` and `get_Current()`, and the loop disposes it with `DisposeAsync()` waited to completion.
pub record TirGenLoopTokens {
  iaeCast: Int
  iaetCast: Int
  getEnumerator: Int
  moveNext: Int
  getCurrent: Int
  /// `ValueTask<bool>.get_Result`, called on the address of a `ValueTask<bool>` local of type `vtBoolTy`.
  vtResult: Int
  vtBoolTy: MsilType
  /// The `CancellationToken` argument of `GetAsyncEnumerator`: a local of type `ctTy` zeroed with `initobj` of `ctInit`.
  ctTy: MsilType
  ctInit: Int
  asyncDisposableCast: Int
  disposeAsync: Int
  /// The `ValueTask` `DisposeAsync` returns and its `AsTask`, a `Task` of type `taskTy` whose awaiter the loop blocks on.
  vtTy: MsilType
  asTask: Int
  taskTy: MsilType
}

/// What `lowerForGenerator` asks the code generator for: the tokens, interned when the first loop over a generator needs them.
pub record TirGenLoopEnv {
  build: (Int) -> TirGenLoopTokens
}

/// How the lowering handles tasks outside a state machine: a blocking `await` in a plain function and `spawn` (D1090).
pub record TirTaskEnv {
  isTask: (MsilType) -> Bool
  awaiterTy: (MsilType) -> Option[MsilType]
  taskResultTy: (MsilType) -> MsilType
  /// `Task<T>` for a result type `T`, and the non-generic `Task` for `MVoid`.
  taskOf: (MsilType) -> MsilType
  emitGetAwaiter: (List[MInsn], MsilType) -> Unit
  emitGetResult: (List[MInsn], MsilType) -> Unit
  /// Wraps the value of type `t` on the stack as an already completed task (a callee that resolves synchronously).
  wrapResolved: (List[MInsn], MsilType) -> MsilType
}

/// What the code generator knows of a symbol of another package.
pub union TirExtern {
  case ExCallee(target: TirCallee)
  case ExRecord(layout: TirRecord)
  /// A module-level `val`: an inlined literal (`isInlined`, `inlined`) or a static field (`token`) of MSIL type `ty`.
  case ExGlobal(inlined: Int, isInlined: Bool, token: Int, ty: MsilType)
  /// A non-generic union of another package (its class), and one of its cases.
  case ExUnion(className: String)
  case ExCase(layout: TirCase)
  /// A generic union (the unit's own, another package's or the standard library's `Option` and `Result`) and one of its
  /// cases (D972).
  /// An enum of another package, represented as `Int` ordinals, and the ordinal of one of its cases (D974).
  case ExEnum
  case ExEnumCase(ordinal: Int)
  case ExGenericUnion(layout: TirGenericUnion)
  case ExGenericCase(layout: TirGenericCase)
  case ExGenericRecord(layout: TirGenericRecord)
  /// A method of a generic record or interface of another package (restored or of the build), called through the closed instantiation
  /// of the receiver's type (D1347).
  case ExGenericMethod(method: TirGenericMethod)
  /// A generic interface of a restored package, closed over its arguments as a unit's own is (D1348).
  case ExGenericIface(layout: TirGenericIface)
  case ExNone
}

/// A field of a record as the code generator laid it out: its name, FieldDef token and MSIL type.
pub record TirField {
  name: String
  token: Int
  ty: MsilType
}

/// A non-generic record of the unit as the code generator registered it: the class, the constructor token (its
/// parameters are the fields in declaration order) and the fields.
pub record TirRecord {
  className: String
  ctor: Int
  fields: List[TirField]
}

/// A case of a non-generic union of the unit: its class (`<union>_<case>`), constructor token, the token of the
/// instanceTok instance of a nullary case (0 for a case with fields) and the fields.
pub record TirCase {
  className: String
  /// The union's class: a value of the case is converted to it, so the branches of an `if` or `match` that build different
  /// cases agree on a type.
  unionClass: String
  ctor: Int
  instanceTok: Int
  fields: List[TirField]
}

/// A generic union as the code generator registered it (docs/43). A union declared in the build is a generic TypeDef
/// named `<class>`<arity>` and instantiated by name (`byName`, `MGenericInstByName`); the standard library's is a generic
/// type of another assembly instantiated through its TypeRef (`unionRef`, `MGenericInst`).
pub record TirGenericUnion {
  className: String
  arity: Int
  byName: Bool
  unionRef: Int
}

/// A generic record declared in the build (docs/43): a generic TypeDef named `<class>`<arity>`, instantiated by name.  `fieldTys` are
/// the field types as declared, the constructor's parameters too (a type parameter of the record is `MTypeVar`).
pub record TirGenericRecord {
  className: String
  arity: Int
  fieldNames: List[String]
  fieldTys: List[MsilType]
  /// False for a generic record of the standard library (another assembly, reached through its TypeRef `typeRef`, row `typeRefRow`):
  /// its closed instance is `MGenericInst` and it is built by `MNewobjGenericCase`, as a generic union case of that assembly is.
  byName: Bool = true
  typeRef: Int = 0
  typeRefRow: Int = 0
  /// A generic opaque type of a separately built assembly (D1492): the layout names the type and no field, as its representation is
  /// private to the declaring assembly (#8187), so a read of one is T0167 where it is written.
  foreignOpaque: Bool = false
}

/// A case of a generic union. `ctorParams` are the constructor's parameter types as the producer declared them (a
/// type parameter of the union is `MTypeVar`), which are also the field types; `fieldNames` are the declared names.
/// `caseRow` is the TypeRef row of the case class of another assembly (the case is built by `MNewobjGenericCase`)
/// and `byName` is false for it; a case of the build is built by `MNewobjGenericByName`.
pub record TirGenericCase {
  className: String
  owner: TirGenericUnion
  byName: Bool
  caseRow: Int
  ctorParams: List[MsilType]
  fieldNames: List[String]
}

/// The signature the AST lowering gave a function, which the lowered one must have.
pub record TirSig {
  params: List[MsilType]
  ret: MsilType
}

/// A lowered function body: the instructions and the types of the locals after the parameters.
pub record TirBody {
  insns: List[MInsn]
  locals: List[MsilType]
}

/// What came of lowering a unit's functions from TIR.
pub record TirCensus {
  lowered: List[String]
  fallbacks: List[String]
  /// The generic functions `Tir.Mono` made instances of, by the function's own name, with the most type arguments any instance
  /// has: what a `no TIR body` copy the AST monomorphiser made (`isSome__String`) is matched against (D1234).
  instArgs: Map[String, Int] = newMap()
  /// The `wire` blocks whose `bootstrap` the AST lowering emits because the typed IR's lowering does not cover one, as `<Wire>: <reason>` (D1445).
  wireFallbacks: List[String] = newList()
  /// The `wire` blocks whose `bootstrap` was lowered from the typed IR, by name.
  wiresLowered: List[String] = newList()
}

pub func newTirCensus(): TirCensus {
  TirCensus(lowered = newList(), fallbacks = newList())
}

/// A package's built TIR as one unit of the code generator.
pub record TirUnitInput {
  pkg: TPackage
  names: Map[Int, String]
  census: TirCensus
  keyOf: (Int) -> Option[String]
  contractsElaborated: Bool
  /// Whether `+`, `-`, `*` and unary `-` on `Int` and `Long` panic on overflow (D163: a user package not marked as
  /// wrapping); false wraps (the standard library).
  checkedArith: Bool
  /// Each union's and enum's case symbols in declaration order, by the type's symbol id.
  cases: Map[Int, List[SymbolId]] = newMap()
  /// The subject a failed range check names, by `Lex.spanKey` of the checked value's span (`PipelineOptions.rangeSubjectsOut`).
  rangeSubjects: Map[String, String] = newMap()
  /// Whether each top-level function of the package is a hidden export, by `name/arity`: what `Lyric.Pipeline.pipeFunctionList` says (D1331).
  hiddenFns: Map[String, Bool] = newMap()
}

/// The instructions of a structural `==` over two collections on the stack, leaving a `Bool`, with the types of the locals they added (numbered from the
/// count the lowering gave) and how many labels they used (numbered from its next label).
pub record StructEqPlan {
  insns: List[MInsn]
  locals: List[MsilType]
  labels: Int
}

/// A top-level function's DefPath key, `Pkg::name(P1,P2)` (docs/70 section 4.2), read.
pub record TirFnName {
  pkg: String
  name: String
  arity: Int
  /// Whether the key names an instance of a generic function (`name[Int]`).
  isInstance: Bool
}

/// Whether the build reports its census: `lyric build --target dotnet --via-tir` (`LYRIC_MSIL_VIA_TIR=1`), the per-function lines
/// (`LYRIC_MSIL_VIA_TIR_VERBOSE=1`) or a census file (`LYRIC_MSIL_TIR_CENSUS_FILE`) ask for it.  A default build prints none.
pub func censusRequested(): Bool {
  Environment.getVarOrDefault("LYRIC_MSIL_VIA_TIR", "") == "1" or
    Environment.getVarOrDefault("LYRIC_MSIL_VIA_TIR_VERBOSE", "") == "1" or
    Environment.getVarOrDefault("LYRIC_MSIL_TIR_CENSUS_FILE", "") != ""
}

/// The fallbacks of the census, each the error `I0004` (D1207, D1489, D1510): the typed IR is the only body lowering, so no reason is tolerated.
pub func strictFailures(c: in TirCensus): List[String] {
  val refused: List[String] = newList()
  for f in c.fallbacks {
    refused.add(f)
  }
  for w in c.wireFallbacks {
    refused.add("wire " + w)
  }
  refused
}

/// The census as report lines: the totals, then each fallback reason with how many functions it kept on the AST path,
/// most frequent first; with `LYRIC_MSIL_VIA_TIR_VERBOSE=1` (or `LYRIC_MSIL_TIR_CENSUS_FILE`), then each function that fell back with its reason.
pub func tirCensusLines(c: in TirCensus): List[String] {
  val total = c.lowered.count + c.fallbacks.count
  val lines: List[String] = newList()
  lines.add("msil via-TIR: " + toString(c.lowered.count) + " of " + toString(total) + " functions lowered from TIR")
  val counts: Map[String, Int] = newMap()
  val order: List[String] = newList()
  for f in c.fallbacks {
    val reason = match Str.indexOf(f, ": ") { case Some(i) -> Str.substring(f, i + 2); case None -> f }
    match mapGet(counts, reason) {
      case Some(n) -> counts.add(reason, n + 1)
      case None -> {
        counts.add(reason, 1)
        order.add(reason)
      }
    }
  }
  var remaining = order.count
  val emitted: Map[String, Bool] = newMap()
  while remaining > 0 {
    var best = ""
    var bestN = -1
    for r in order {
      if not emitted.containsKey(r) {
        val n = match mapGet(counts, r) { case Some(x) -> x; case None -> 0 }
        if n > bestN {
          best = r
          bestN = n
        }
      }
    }
    emitted.add(best, true)
    lines.add("  fallback: " + best + " x " + toString(bestN))
    remaining = remaining - 1
  }
  if Environment.getVarOrDefault("LYRIC_MSIL_VIA_TIR_VERBOSE", "") == "1" or Environment.getVarOrDefault("LYRIC_MSIL_TIR_CENSUS_FILE", "") != "" {
    for f in c.fallbacks {
      lines.add("  fallback-fn: " + f)
    }
  }
  val cover = astCopyCoverage(c)
  if cover.total > 0 {
    lines.add(
      "  no TIR body, AST specialisation copies: " + toString(cover.covered) + " of " + toString(cover.total) +
        " have a Tir.Mono instance of the same generic"
    )
    for u in cover.uncovered {
      lines.add("  uncovered copy: " + u)
    }
  }
  if c.wiresLowered.count > 0 {
    lines.add("  wires lowered from TIR: " + toString(c.wiresLowered.count))
  }
  if c.wireFallbacks.count > 0 {
    lines.add("  wire fallback: " + toString(c.wireFallbacks.count) + " wires kept on the AST path")
    for w in c.wireFallbacks {
      lines.add("    fallback wire " + w)
    }
  }
  lines
}

/// How many of a census's `no TIR body` functions are copies the AST monomorphiser made of a generic (`base__Arg`, D1234) and
/// how many of those have a `Tir.Mono` instance of the same generic: the copy's base name is the generic's own name and it has
/// at least as many `__`-separated parts as the instance has type arguments.  A copy with an instance is redundant once every
/// caller is lowered from TIR; `uncovered` names the others.
record CopyCoverage {
  total: Int
  covered: Int
  uncovered: List[String]
}

func astCopyCoverage(c: in TirCensus): CopyCoverage {
  var total = 0
  var covered = 0
  val uncovered: List[String] = newList()
  for f in c.fallbacks {
    if Str.endsWith(f, ": no TIR body") {
      val name = Str.substring(f, 0, f.length - 13)
      // A private helper copied into the package under its carried name (`__priv_<Pkg>_<name>__copy`, D215, D273), as the contract
      // metadata of a library built before D1543 holds it: the
      // carried instance calls the declaring package's hidden export (D1208), so the copy is dead and has a callee in the build (D1208).
      if Str.startsWith(name, "__priv_") and Str.endsWith(name, "__copy") {
        total = total + 1
        covered = covered + 1
        continue
      }
      match Str.indexOf(name, "__") {
        case None -> ()
        case Some(sep) -> if sep > 0 {
          total = total + 1
          val base = Str.substring(name, 0, sep)
          val parts = partsBetween(Str.substring(name, sep + 2), "__")
          val args = match mapGet(c.instArgs, base) { case Some(n) -> n; case None -> -1 }
          if args >= 0 and parts >= args {
            covered = covered + 1
          } else {
            uncovered.add(name)
          }
        }
      }
    }
  }
  CopyCoverage(total = total, covered = covered, uncovered = uncovered)
}

/// The number of `sep`-separated parts of `s`.
func partsBetween(s: in String, sep: in String): Int {
  var n = 1
  var i = 0
  while i + sep.length <= s.length {
    if Str.substring(s, i, sep.length) == sep {
      n = n + 1
      i = i + sep.length
    } else {
      i = i + 1
    }
  }
  n
}

func paramCount(params: in String): Int {
  if params.length == 0 {
    return 0
  }
  var depth = 0
  var n = 1
  var i = 0
  while i < params.length {
    val ch = params[i]
    if ch == '[' or ch == '(' {
      depth = depth + 1
    } else if ch == ']' or ch == ')' {
      depth = depth - 1
    } else if ch == ',' and depth == 0 {
      n = n + 1
    }
    i = i + 1
  }
  n
}

/// Reads a top-level function's DefPath key, `Pkg::name(P1,P2)`; `None` for the key of a type, a method declared in a
/// type's body, an `impl` member or anything else.
pub func tirTopLevelFn(key: in String): Option[TirFnName] {
  match Str.indexOf(key, "::") {
    case None -> None
    case Some(sep) -> {
      val rest = Str.substring(key, sep + 2)
      match Str.indexOf(rest, "(") {
        case None -> None
        case Some(open) -> {
          val head = Str.substring(rest, 0, open)
          if Str.contains(head, "::") or Str.contains(head, "[") or not Str.endsWith(rest, ")") {
            return None
          }
          val params = Str.substring(rest, open + 1, rest.length - open - 2)
          Some(value = TirFnName(pkg = Str.substring(key, 0, sep), name = head, arity = paramCount(params), isInstance = false))
        }
      }
    }
  }
}

/// Reads the DefPath key of a type, `Pkg::Name`: the package and the name; `None` for the key of a function, a method or
/// anything else.
pub func tirTypeKey(key: in String): Option[TirFnName] {
  match Str.indexOf(key, "::") {
    case None -> None
    case Some(sep) -> {
      val rest = Str.substring(key, sep + 2)
      if Str.contains(rest, "::") or Str.contains(rest, "(") or Str.contains(rest, "[") or rest.length == 0 {
        return None
      }
      Some(value = TirFnName(pkg = Str.substring(key, 0, sep), name = rest, arity = 0, isInstance = false))
    }
  }
}

/// The name of a case from its DefPath key, `Pkg::Union::Case`.
pub func tirCaseName(key: in String): Option[String] {
  match Str.lastIndexOf(key, "::") {
    case Some(i) -> if i + 2 < key.length and not Str.contains(Str.substring(key, i + 2), "(") {
      Some(value = Str.substring(key, i + 2))
    } else {
      None
    }
    case None -> None
  }
}

/// A method declared in a type's body, `Pkg::Type::name(P1,P2)` (the receiver is the first parameter).
pub record TirMethodName {
  pkg: String
  owner: String
  name: String
  arity: Int
}

/// `target`, an `impl` target as written, without its package's own prefix: the type is named by its simple name
/// wherever the backend keys it (#10490).
func ownImplTarget(target: in String, pkg: in String): String {
  if Str.startsWith(target, pkg + ".") {
    Str.substring(target, pkg.length + 1)
  } else {
    target
  }
}

/// An `impl` member's DefPath key, `Pkg::Target::$impl(Iface)::name(P1,P2)`, read; `None` for any other key, and for an
/// impl of a generic target.  The interface may be a closed generic one (`Holder[Int]`, D1299).
pub func tirImplMethodKey(key: in String): Option[TirMethodName] {
  match Str.indexOf(key, "::") {
    case None -> None
    case Some(sep) -> {
      val pkg = Str.substring(key, 0, sep)
      val rest = Str.substring(key, sep + 2)
      match Str.indexOf(rest, "::$impl(") {
        case None -> None
        case Some(m) -> {
          val target = ownImplTarget(Str.substring(rest, 0, m), pkg)
          val after = Str.substring(rest, m + 8)
          match Str.indexOf(after, ")::") {
            case None -> None
            case Some(close) -> {
              val iface = Str.substring(after, 0, close)
              val tail = Str.substring(after, close + 3)
              match Str.indexOf(tail, "(") {
                case None -> None
                case Some(open) -> {
                  val name = Str.substring(tail, 0, open)
                  if not Str.endsWith(tail, ")") or Str.contains(target, "[") or Str.contains(target, "::") or Str.contains(name, "::") or Str.contains(name, "[") {
                    return None
                  }
                  val params = Str.substring(tail, open + 1, tail.length - open - 2)
                  Some(value = TirMethodName(pkg = pkg, owner = target, name = name, arity = paramCount(params)))
                }
              }
            }
          }
        }
      }
    }
  }
}

/// An `impl` member of a generic target, `Pkg::Box[T]::$impl(Holder[T])::put(Box[T],T)`, read with the target's plain name as the
/// owner (D1299); `None` for any other key.
pub func tirGenericImplMethodKey(key: in String): Option[TirMethodName] {
  match Str.indexOf(key, "::") {
    case None -> None
    case Some(sep) -> {
      val pkg = Str.substring(key, 0, sep)
      val rest = Str.substring(key, sep + 2)
      match Str.indexOf(rest, "::$impl(") {
        case None -> None
        case Some(m) -> {
          val target = ownImplTarget(Str.substring(rest, 0, m), pkg)
          val after = Str.substring(rest, m + 8)
          match Str.indexOf(target, "[") {
            case None -> None
            case Some(lb) -> match Str.indexOf(after, ")::") {
              case None -> None
              case Some(close) -> {
                val tail = Str.substring(after, close + 3)
                match Str.indexOf(tail, "(") {
                  case None -> None
                  case Some(open) -> {
                    val name = Str.substring(tail, 0, open)
                    val owner = Str.substring(target, 0, lb)
                    if not Str.endsWith(tail, ")") or Str.contains(owner, "::") or Str.contains(name, "::") or Str.contains(name, "[") {
                      return None
                    }
                    val params = Str.substring(tail, open + 1, tail.length - open - 2)
                    Some(value = TirMethodName(pkg = pkg, owner = owner, name = name, arity = paramCount(params)))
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

/// Reads the DefPath key of a method declared in a type's body; `None` for anything else, an `impl` member included.
pub func tirMethodKey(key: in String): Option[TirMethodName] {
  match Str.indexOf(key, "::") {
    case None -> None
    case Some(sep) -> {
      val pkg = Str.substring(key, 0, sep)
      val rest = Str.substring(key, sep + 2)
      match Str.indexOf(rest, "(") {
        case None -> None
        case Some(open) -> {
          val head = Str.substring(rest, 0, open)
          if not Str.endsWith(rest, ")") or Str.contains(head, "$") or Str.contains(head, "[") {
            return None
          }
          match Str.indexOf(head, "::") {
            case None -> None
            case Some(hs) -> {
              val owner = Str.substring(head, 0, hs)
              val name = Str.substring(head, hs + 2)
              if Str.contains(name, "::") or Str.contains(owner, "::") {
                return None
              }
              val params = Str.substring(rest, open + 1, rest.length - open - 2)
              Some(value = TirMethodName(pkg = pkg, owner = owner, name = name, arity = paramCount(params)))
            }
          }
        }
      }
    }
  }
}

/// A field the state machine of an `async func` needs beyond `__state`, `__builder` and the parameters.
pub record TirSmField {
  name: String
  ty: MsilType
}

/// What the code generator gives the lowering of an `async func` (docs/70 phase 4c, D1087): the state machine's class and
/// labels, and the instruction sequences of the awaiter protocol, which depend on the runtime tokens it owns.
pub record TirAsyncEnv {
  smFqn: String
  /// The first label number the body may use; the code generator's own labels are below it.
  labelBase: Int
  /// The label of the normal-completion epilogue and the label every suspension `leave`s to.
  normalDone: Int
  suspendLeave: Int
  /// The state machine's result type (`MVoid` for a function that returns nothing) and its parameters' types.
  retTy: MsilType
  paramTys: List[MsilType]
  isTask: (MsilType) -> Bool
  awaiterTy: (MsilType) -> Option[MsilType]
  taskResultTy: (MsilType) -> MsilType
  emitGetAwaiter: (List[MInsn], MsilType) -> Unit
  emitIsCompleted: (List[MInsn], MsilType) -> Unit
  emitGetResult: (List[MInsn], MsilType) -> Unit
  awaiterInitobjToken: (MsilType) -> Int
  awaitUnsafe: (MsilType) -> MInsn
  /// Set for an async generator (D1091): the body is lowered into the generator class's MoveNext, `smFqn` is that class and
  /// `normalDone` its completion epilogue.
  gen: Option[TirGenEnv] = None
}

/// A parameter of an async generator that the AST lowering registers as `object` and the body reads at its TIR type: its raw local and the type.
record NarrowedParam {
  raw: Int
  ty: MsilType
  id: Int
}

/// What the lowering of an async generator needs of the code generator: the instruction sequences that box a yielded value
/// and complete the `MoveNextAsync` task of the consumer with `true`, which depend on the runtime tokens it owns.
pub record TirGenEnv {
  box: (List[MInsn], MsilType) -> Unit
  completeYield: (List[MInsn]) -> Unit
}

/// Whether the state machine being lowered is an async generator.
func isGenSm(c: in LCtx): Bool {
  c.aw.count > 0 and isSome(c.aw[0].env.gen)
}

/// The field the suspension state lives in: `_state` of a generator class, `__state` of an async state machine.
func stateFieldOf(c: in LCtx): String {
  if isGenSm(c) {
    "_state"
  } else {
    "__state"
  }
}

/// The MoveNext body of an `async func` lowered from TIR: its instructions (a `ret` stands for "complete with the value on
/// the stack", the code generator patches it), its locals (the parameters first, then the result, then the rest), the label
/// each suspension resumes at, in await order, and the fields it needs.
pub record TirAsyncBody {
  insns: List[MInsn]
  locals: List[MsilType]
  nextLabel: Int
  resumeLabels: List[Int]
  /// Where the state switch at the top of MoveNext sends each suspension: its resume label, or the entry of the outermost
  /// protected region enclosing it, which re-dispatches (D1088).  Parallel to `resumeLabels`.
  dispatchLabels: List[Int]
  fields: List[TirSmField]
  /// The local index of the result (-1 when the function returns nothing).
  resultLocal: Int
  /// The closure classes the body's lambdas made, committed to the build's closure table (D1298): dropped with the body when
  /// the code generator takes the AST lowering instead.
  closures: List[String]
}

/// A `defer` whose block awaits (D1089).  The deferred block cannot suspend inside a `finally` handler, so the region
/// is `try { rest } catch { pending = ex }` and the block runs after it, outside any protected region; what the region
/// was doing is then continued: the pending exception rethrown, or the `return`, `break` or `continue` that left it.
record PendRegion {
  /// Where the deferred block starts: every way out of the region `leave`s here with `kindLocal` saying which.
  runLabel: Int
  /// 0: ran to its end; 1: an exception (in `exLocal`); 2: `return`; 3 and up: `exits[kind - 3]`.
  kindLocal: Int
  /// The protected-region depth the region was entered at.
  depth: Int
  exits: List[PendExit]
  /// Whether some `return` left the region (`[true]`): only then does the deferred block's continuation re-route one.
  returned: List[Bool]
}

record PendExit {
  label: Int
  /// The depth of the loop the jump targets.
  depth: Int
}

/// The state of an `async func` being lowered: awaiter fields, resume labels, and the locals that are kept in state-machine
/// fields across suspensions (every local is: each store to one is also a store to its field, each resume reloads them).
record AwState {
  env: TirAsyncEnv
  resumeLabels: List[Int]
  /// The label the state switch of each suspension targets (see `TirAsyncBody.dispatchLabels`).
  dispatch: List[Int]
  /// How many catch or finally handler bodies enclose the code being lowered: a handler cannot be re-entered, so a
  /// suspension there is refused.
  handlers: List[Int]
  /// The enclosing `defer` regions whose block awaits, innermost last.
  pend: List[PendRegion]
  fields: List[TirSmField]
  /// The locals reloaded on resume, with the field each lives in.
  reloadSlots: List[Int]
  reloadFields: List[String]
  /// 0: save every local; 1: save none (the pass that finds which locals live across a suspension); 2: save the locals in
  /// `onlySlots`.
  mode: Int
  onlySlots: List[Int]
}

record LoopLabels {
  label: Option[String]
  breakLabel: Int
  continueLabel: Int
  /// The protected-region depth the loop was entered at: a jump out of a deeper region must `leave`.
  tryDepth: Int
  /// How many `finally` bodies enclose the loop: a jump out of a `finally` is invalid CIL (only `endfinally` leaves one).
  finallyDepth: Int
}

record LCtx {
  env: TirLowerEnv
  fnSym: SymbolId
  retTy: MsilType
  retTirTy: Ty
  insns: List[MInsn]
  locals: List[MsilType]
  /// A parameter's index by local id.
  params: Map[Int, Int]
  /// A local's index (among the locals after the parameters) by local id.
  localIx: Map[Int, Int]
  slotTys: Map[Int, MsilType]
  nextLabel: List[Int]
  failures: List[String]
  loops: List[LoopLabels]
  /// Whether control cannot reach the next instruction (after a return, a throw or a jump).
  dead: List[Bool]
  /// The labels some emitted jump targets.
  targets: Map[Int, Bool]
  /// How many protected regions (try bodies, catch handlers) enclose the code being lowered.
  tryDepth: List[Int]
  /// The local a `return` inside a protected region stashes its value in (-1: none yet).
  retSlot: List[Int]
  /// The function epilogue label a `return` inside a protected region leaves to (-1: none yet).
  epilogue: List[Int]
  /// How many `finally` or `defer` bodies enclose the code being lowered.
  inFinally: List[Int]
  /// How many operands of enclosing expressions are on the evaluation stack while an operand is lowered: a `return` then
  /// would leave the stack non-empty at `ret`, which CIL does not allow (D972).
  pending: List[Int]
  /// The state machine being lowered into (empty for a plain function).
  aw: List[AwState]
  /// Lambdas, closures and heap cells (D1104).
  lam: LamState
  /// The name of each `var` of the function by local id: the subject of a range check at an assignment to it.
  localNames: Map[Int, String] = newMap()
  /// The `out` or `inout` parameters (by local id) the signature holds as `object&` (an interface method's `Self`, #7783): the class the body
  /// narrows each load through the pointer to.
  erasedByref: Map[Int, MsilType] = newMap()
}

/// What lowering lambdas needs beyond the function's own tables.  `next` and `records` are shared by a function and the
/// lambdas written in it (a nested lambda continues the numbering); `cellIds`, `cells` and `boxRet` belong to one body.
record LamState {
  /// The ordinal of the next lambda of the function.
  next: List[Int]
  /// The closure classes the function's lambdas made; committed to `TirLowerEnv.closures` when the function lowers.
  records: List[MRecord]
  /// The locals declared in this body that a lambda captures by reference: each lives in a heap cell.
  cellIds: Map[Int, Bool]
  /// The cell locals of `cellIds` that some call passes by reference to an erased `inout Self` parameter (`object&`): their cell keeps the
  /// value in an `object` field, whose address is the argument, and each read narrows it back.  Shared by a function and its lambdas.
  objCells: Map[Int, Bool]
  /// The locals that are cells now (declared here, or taken from a closure field): the class of the cell.  The local's slot
  /// holds the cell and `slotTys` the type of its value.
  cells: Map[Int, String]
  /// In the body of a lambda whose result is not `Unit`: the type of the value, which is boxed where the body returns.
  boxRet: List[MsilType]
}

func lamStateFor(env: in TirLowerEnv, body: in TExpr): LamState {
  val ids = cellIdsOf(body)
  LamState(
    next = [0],
    records = newList(),
    cellIds = ids,
    objCells = objectCellIdsOf(env, body, ids),
    cells = newMap(),
    boxRet = newList()
  )
}

/// The state of a lambda body of the function whose state is `outer`.
func lamStateInside(outer: in LamState, body: in TExpr, boxRet: in List[MsilType]): LamState {
  LamState(
    next = outer.next,
    records = outer.records,
    cellIds = cellIdsOf(body),
    objCells = outer.objCells,
    cells = newMap(),
    boxRet = boxRet
  )
}

/// The locals of `cellIds` a call in `body` passes as an `out` or `inout` argument to a parameter the callee erased to `object&` (the
/// `Self` of an interface method, #7783) when the local's type is a reference the lowering narrows back (`erasedByrefTemp`).
func objectCellIdsOf(env: in TirLowerEnv, body: in TExpr, cellIds: in Map[Int, Bool]): Map[Int, Bool] {
  val found: Map[Int, Bool] = newMap()
  if mapSize(cellIds) == 0 {
    return found
  }
  val w = newWalker(
    { e: TExpr ->
      match e.kind {
        case XCall(callee, args) -> {
          val sym = match callee {
            case Direct(s, targs) -> if targs.count == 0 { Some(value = s) } else { None }
            case Interface(_, ifaceArgs, m, targs) -> if targs.count == 0 and ifaceArgs.count == 0 {
              Some(value = m)
            } else {
              None
            }
            case _ -> None
          }
          match sym {
            case Some(s) -> match mapGet(env.callees, s.id) {
              case Some(cl) -> {
                val skip = if cl.isInstance { 1 } else { 0 }
                var ai = 0
                for a in args {
                  val place = match a {
                    case TArgOut(p) -> Some(value = p)
                    case TArgInout(p) -> Some(value = p)
                    case TArgIn(_) -> None
                  }
                  match place {
                    case Some(p) -> match p.kind {
                      case PlLocal(id) -> if cellIds.containsKey(id.id) and ai >= skip and ai - skip < cl.params.count and cl.params[ai - skip] == MObject {
                        match msilTyOf(env, p.ty) {
                          case Some(inner) -> if erasedByrefTemp(inner, MObject) { found.add(id.id, true) }
                          case None -> ()
                        }
                      }
                      case _ -> ()
                    }
                    case None -> ()
                  }
                  ai = ai + 1
                }
              }
              case None -> ()
            }
            case None -> ()
          }
          None
        }
        case _ -> None
      }
    },
    { e: TExpr -> e }
  )
  walkExpr(w, body)
  found
}

/// The locals some lambda in `body` captures by reference (every captured `var`), by local id.
func cellIdsOf(body: in TExpr): Map[Int, Bool] {
  val found: Map[Int, Bool] = newMap()
  val w = newWalker(
    { e: TExpr ->
      match e.kind {
        case XLambda(_, caps, _) -> {
          for cap in caps {
            match cap.mode {
              case CmByRef -> if not found.containsKey(cap.local.id) { found.add(cap.local.id, true) }
              case CmByValue -> ()
            }
          }
          None
        }
        case _ -> None
      }
    },
    { e: TExpr -> e }
  )
  walkExpr(w, body)
  found
}

/// What keeps a function with a range refinement on the AST path: the AST lowering checks a refined parameter on entry, a refined
/// result and every assignment to a refined variable or field with asserts its contract elaborator inserts, which the typed IR (built
/// before the elaboration) does not carry.  A refined `val` initializer, an argument, an element or a field at construction is a
/// `CvRangeCheck` node and is lowered (D1254).
func refinedHazard(fn: in TFnDecl, checksEntryAndResult: in Bool = false): Option[String] {
  if not checksEntryAndResult {
    match fn.ret {
      case TRefined(_, _, _, _, _, _) -> return Some(value = "a refined result")
      case _ -> ()
    }
  }
  for p in fn.params {
    match p.local.ty {
      case TRefined(_, _, _, _, _, _) -> {
        // The plain lowering checks an `in` parameter on entry (`emitParamRangeGuards`).  An `out` or `inout` one holds the caller's
        // place, which is in its range already, and a write to it in the body is an assignment to a refined place, checked where it
        // is lowered like any other: the AST lowering emits no other check for it (D1470).
        if not checksEntryAndResult {
          return Some(value = "a refined parameter")
        }
      }
      case _ -> ()
    }
  }
  val body = match fn.body { case Some(b) -> b; case None -> return None }
  val found: List[Bool] = newList()
  val w = newWalker(
    { e: TExpr ->
      match e.kind {
        case XAssign(place, op, value) -> match place.ty {
          case TRefined(_, _, _, _, _, _) -> {
            // A plain assignment of a value the builder checked into the range (`CvRangeCheck`, D1281) lowers; a compound one, or
            // a value of the range type already, keeps the AST path's check at every assignment.
            val checked = match op {
              case AkSet -> match value.kind {
                case XConvert(k, _) -> match k { case CvRangeCheck -> true; case _ -> false }
                case _ -> false
              }
              // A compound one is guarded where it is lowered (`guardRefinedResult`), or refused there with this reason.
              case _ -> true
            }
            if not checked {
              found.add(true)
            }
            None
          }
          case _ -> None
        }
        case _ -> None
      }
    },
    { e: TExpr -> e }
  )
  walkExpr(w, body)
  if found.count > 0 {
    Some(value = "an assignment to a refined place")
  } else {
    None
  }
}

/// Lowers `e` while `n` operands of the enclosing expression are already on the evaluation stack.
func lowerExprAhead(c: in LCtx, e: in TExpr, n: in Int): Unit {
  c.pending[0] = c.pending[0] + n
  lowerExpr(c, e)
  c.pending[0] = c.pending[0] - n
}

/// The prefix of the reason of a refusal that is a user error with a code of its own, not a gap of the lowering (T0167, D1492).
pub func opaqueFieldReason(): String {
  "[T0167] "
}

/// The prefix of the reason of a refusal that is the user error T0115: a qualified read of a module value no registered global holds,
/// which a restored dependency's non-literal `pub val` is (docs/45), not a gap of the lowering.
pub func unreadableModuleValueReason(): String {
  "[T0115] "
}

func fail(c: in LCtx, reason: in String): Unit {
  if c.failures.count == 0 {
    c.failures.add(reason)
  }
}

func freshLabel(c: in LCtx): Int {
  val n = c.nextLabel[0]
  c.nextLabel[0] = n + 1
  n
}

func isDead(c: in LCtx): Bool {
  c.dead[0]
}

func target(c: in LCtx, label: in Int): Unit {
  c.targets.add(label, true)
}

func intIn(xs: in List[Int], x: in Int): Bool {
  var i = 0
  while i < xs.count {
    if xs[i] == x {
      return true
    }
    i = i + 1
  }
  false
}

/// In a state machine, a store to a local is also a store to its field, registered on the first store.
func syncPromoted(c: in LCtx, slot: in Int): Unit {
  if c.aw.count == 0 {
    return
  }
  val a = c.aw[0]
  if a.mode == 1 or (a.mode == 2 and not intIn(a.onlySlots, slot)) {
    return
  }
  val name = "__l" + toString(slot)
  var known = false
  var k = 0
  while k < a.reloadSlots.count {
    if a.reloadSlots[k] == slot {
      known = true
    }
    k = k + 1
  }
  if not known {
    a.reloadSlots.add(slot)
    a.reloadFields.add(name)
    a.fields.add(TirSmField(name = name, ty = c.locals[slot]))
  }
  c.insns.add(MLdarg(slot = 0))
  c.insns.add(MLdloc(slot = slot))
  c.insns.add(MStfldByName(ownerFqn = a.env.smFqn, fieldName = name))
}

func emit(c: in LCtx, i: in MInsn): Unit {
  c.insns.add(i)
  match i {
    case MStloc(sl) -> syncPromoted(c, sl)
    case MRet -> {
      c.dead[0] = true
    }
    case MThrow -> {
      c.dead[0] = true
    }
    case MBr(l) -> {
      target(c, l)
      c.dead[0] = true
    }
    case MLeave(l) -> {
      target(c, l)
      c.dead[0] = true
    }
    case MBrTrue(l) -> target(c, l)
    case MBrFalse(l) -> target(c, l)
    case MBrEq(l) -> target(c, l)
    case MBrNe(l) -> target(c, l)
    case MBrLt(l) -> target(c, l)
    case MBrGt(l) -> target(c, l)
    case MBrLe(l) -> target(c, l)
    case MBrGe(l) -> target(c, l)
    case MLabel(l) -> {
      if c.dead[0] and c.targets.containsKey(l) {
        c.dead[0] = false
      }
    }
    case _ -> ()
  }
}

/// A label emitted before any jump to it (a loop's head) is live only if control falls into it.
func emitBackLabel(c: in LCtx, label: in Int): Unit {
  c.insns.add(MLabel(id = label))
}

func showTy(c: in LCtx, t: in Ty): String {
  showTyEnv(c.env, t)
}

/// `t` for a fallback reason: the DefPath key of every named type in it (a symbol id means nothing across builds).
func showTyEnv(env: in TirLowerEnv, t: in Ty): String {
  match t {
    case TNamed(sym, args) -> {
      val head = match env.keyOf(sym.id) { case Some(k) -> k; case None -> "#" + toString(sym.id) }
      if args.count == 0 {
        head
      } else {
        head + "[" + showTysEnv(env, args) + "]"
      }
    }
    case TSlice(el) -> "slice[" + showTyEnv(env, el) + "]"
    case TTuple(els) -> "(" + showTysEnv(env, els) + ")"
    case TNullable(inner) -> showTyEnv(env, inner) + "?"
    case TFunc(ps, ret, _) -> {
      val tys: List[Ty] = newList()
      for p in ps {
        tys.add(p.ty)
      }
      "func(" + showTysEnv(env, tys) + "): " + showTyEnv(env, ret)
    }
    case _ -> renderTy(t)
  }
}

func showTysEnv(env: in TirLowerEnv, ts: in List[Ty]): String {
  var res = ""
  var i = 0
  while i < ts.count {
    if i > 0 {
      res = res + ", "
    }
    res = res + showTyEnv(env, ts[i])
    i = i + 1
  }
  res
}

/// The record of the symbol `id`: one of the unit's, or one of another package.
func recordById(env: in TirLowerEnv, id: in Int): Option[TirRecord] {
  match mapGet(env.records, id) {
    case Some(r) -> Some(value = r)
    case None -> match env.externOf(id) { case ExRecord(r) -> Some(value = r); case _ -> None }
  }
}

/// The class of the union of the symbol `id`: one of the unit's, or one of another package.
func unionClassOf(env: in TirLowerEnv, id: in Int): Option[String] {
  match mapGet(env.unions, id) {
    case Some(u) -> Some(value = u)
    case None -> match env.externOf(id) { case ExUnion(k) -> Some(value = k); case _ -> None }
  }
}

/// The union case of the symbol `id`: one of the unit's, or one of another package.
func caseById(env: in TirLowerEnv, id: in Int): Option[TirCase] {
  match mapGet(env.cases, id) {
    case Some(cs) -> Some(value = cs)
    case None -> match env.externOf(id) { case ExCase(cs) -> Some(value = cs); case _ -> None }
  }
}

/// A value-generic protected type applied to lengths and, beside them, to type arguments (`Slots[String, 2]`): the per-length class and those
/// type arguments in order.
record ValueInst {
  cls: String
  rest: List[Ty]
}

/// The per-length class (`Ring[3]` is `Pkg.Ring__V3`, as on the AST path) a type names and its type arguments, when the code generator
/// registered the class; `None` for any other type, for an argument that is a parameter of an enclosing declaration, and for a length it has no
/// class for.
func valueInstOf(env: in TirLowerEnv, sym: in SymbolId, args: in List[Ty]): Option[ValueInst] {
  match mapGet(env.valueClasses, sym.id) {
    case Some(base) -> {
      var name = base
      var lengths = 0
      val rest: List[Ty] = newList()
      var ai = 0
      for a in args {
        match a {
          case TLen(n) -> {
            name = name + "__V" + toString(n)
            lengths = lengths + 1
          }
          case TParam(_, _) -> {
            // The value parameter of the per-length class being lowered is that class's value.
            if env.valueBinding.count == 2 and env.valueBinding[1] == ai {
              name = name + "__V" + toString(env.valueBinding[0])
              lengths = lengths + 1
            } else if env.valueBinding.count == 2 {
              // A type parameter of the per-length class (`T` of `Slots__V2`) is a type argument beside its length.
              rest.add(a)
            } else {
              return None
            }
          }
          case _ -> rest.add(a)
        }
        ai = ai + 1
      }
      if lengths == 0 {
        return None
      }
      if rest.count == 0 and env.valueClassRecs.containsKey(name) {
        return Some(value = ValueInst(cls = name, rest = rest))
      }
      match mapGet(env.valueGenericRecs, name) {
        case Some(g) -> if g.arity == rest.count { Some(value = ValueInst(cls = name, rest = rest)) } else { None }
        case None -> None
      }
    }
    case None -> None
  }
}

/// The class of a value-generic protected type applied to lengths alone (`Ring[3]`).
func valueClassOf(env: in TirLowerEnv, sym: in SymbolId, args: in List[Ty]): Option[String] {
  match valueInstOf(env, sym, args) {
    case Some(vi) -> if vi.rest.count == 0 { Some(value = vi.cls) } else { None }
    case None -> None
  }
}

/// The MSIL type of `t`: a scalar (`Unit` and `Never` are `MVoid`), or a non-generic record, union or enum.
/// A generic host type of type arguments, a class or a struct, as the AST lowering holds a value of it: `object`, its type arguments erased
/// (D1166, D1465).  A host call that returns the struct boxes it (`lowerHostCall`).
func hostGenericErased(env: in TirLowerEnv, host: in HostTypeRef): Option[MsilType] {
  match env.hostTy(host.name) {
    case Some(MClassRef(_, _)) -> Some(value = MObject)
    case Some(MValueTypeRef(_, _)) -> Some(value = MObject)
    case _ -> None
  }
}

/// The type arguments to construct and call a generic host class of type `t` at, when its values are held as `object`
/// (`hostGenericErased`): the instance is the closed class (`Stack<int>`), so a constructor and every member of it name
/// the same one (#10387).  `plain` is the MSIL type a value of a type has, `isClass` whether a host name is a class.
/// `None` for a type the lowering types closed itself (a `List`, `Dictionary` or `HashSet`), a struct (D1465), an
/// `AsyncLocal` (its `.cctor` builds the erased one) or an argument with no MSIL type.
pub func closedHostClassArgsWith(
  plain: (Ty) -> Option[MsilType], isClass: (String) -> Bool, t: in Ty
): Option[List[MsilType]] {
  match t {
    case TExtern(host) -> {
      if host.args.count == 0 or host.name == "System.Threading.AsyncLocal`1" or not isClass(host.name) {
        return None
      }
      match plain(t) {
        case Some(MObject) -> ()
        case _ -> return None
      }
      val res: List[MsilType] = newList()
      for a in host.args {
        match plain(a) {
          case Some(MVoid) -> return None
          case Some(m) -> res.add(hostPrimitive(m))
          case None -> return None
        }
      }
      Some(value = res)
    }
    case _ -> None
  }
}

/// The type arguments a constructor of the generic host type `t` is closed at: those of the class or struct the call's result names.  Unlike
/// `closedHostClassArgs` a struct counts, since its constructor is the one place its arguments cannot come from a receiver; the value it
/// builds is boxed like any other result of the type (D1465).
func closedHostCtorArgs(env: in TirLowerEnv, t: in Ty): Option[List[MsilType]] {
  closedHostClassArgsWith(
    { x: Ty -> msilTyOf(env, x) },
    { name: String ->
      match env.hostTy(name) {
        case Some(MClassRef(_, _)) -> true
        case Some(MValueTypeRef(_, _)) -> true
        case _ -> false
      }
    },
    t
  )
}

pub func closedHostClassArgs(env: in TirLowerEnv, t: in Ty): Option[List[MsilType]] {
  closedHostClassArgsWith(
    { x: Ty -> msilTyOf(env, x) },
    { name: String -> match env.hostTy(name) { case Some(MClassRef(_, _)) -> true; case _ -> false } },
    t
  )
}

pub func msilTyOf(env: in TirLowerEnv, t: in Ty): Option[MsilType] {
  match t {
    case TNamed(sym, args) -> {
      if sym.id == -1 and args.count == 1 {
        // The checker's built-in `Task[T]` (`builtinTaskTypeId`): the CLR `Task<T>` (`Task` for `Unit`).
        match env.tasks {
          case Some(te) -> match msilTyOf(env, args[0]) {
            case Some(t) -> return Some(value = te.taskOf(t))
            case None -> return None
          }
          case None -> return None
        }
      }
      if sym.id == -2 and args.count == 1 {
        // The checker's built-in `buffer[T]`: the copy-on-write handle of docs/67 section 4.4 (`List<List<T>>`), D1243.
        match bufferElemTy(env, t) {
          case Some(el) -> return Some(value = MConcreteList(elemTy = MConcreteList(elemTy = el)))
          case None -> return None
        }
      }
      match valueInstOf(env, sym, args) {
        case Some(vi) -> {
          if vi.rest.count == 0 {
            return Some(value = MClass(className = vi.cls))
          }
          match mapGet(env.valueGenericRecs, vi.cls) {
            case Some(g) -> {
              val targs: List[MsilType] = newList()
              for a in vi.rest {
                match msilTyOf(env, a) {
                  case Some(t) -> targs.add(t)
                  case None -> return None
                }
              }
              return Some(value = MGenericInstByName(headFqn = g.className + "`" + toString(g.arity), typeArgs = targs))
            }
            case None -> ()
          }
        }
        case None -> ()
      }
      // A value-generic type's instance (`Ints[3]`, `FixedVec[String, 2]`, D169) is the CLR type of the declaration with its length
      // arguments erased (D173): one class for every length.
      if args.count > 0 {
        val typeArgs: List[Ty] = newList()
        for a in args {
          match a {
            case TLen(_) -> ()
            case _ -> typeArgs.add(a)
          }
        }
        if typeArgs.count < args.count {
          return msilTyOf(env, TNamed(sym = sym, args = typeArgs))
        }
      }
      if args.count > 0 {
        match genericUnionTy(env, sym, args) {
          case Some(t) -> return Some(value = t)
          case None -> match genericRecordTy(env, sym, args) {
            case Some(t) -> return Some(value = t)
            case None -> return genericIfaceTy(env, sym, args)
          }
        }
      }
      match recordById(env, sym.id) {
        case Some(r) -> Some(value = MClass(className = r.className))
        case None -> match unionClassOf(env, sym.id) {
          case Some(u) -> Some(value = MClass(className = u))
          case None -> match mapGet(env.ifaces, sym.id) {
            case Some(k) -> Some(value = MClass(className = k))
            case None -> if isEnumSym(env, sym.id) {
              Some(value = MInt)
            } else {
              nominalClassOf(env, sym)
            }
          }
        }
      }
    }
    case TFunc(ps, ret, isAsync) -> funcValueTy(env, ps, ret, isAsync)
    // A refined `Int` (`Int range 1 ..= 65535`, the type a bounds check or a range-typed read gives) is an `Int`: the builder writes
    // its checks as `CvRangeCheck` nodes, which `lowerRangeCheck` lowers.  A refined `Long` or `Double` has no node (its bounds are not
    // recorded), so a function over one stays on the AST path, which checks it (D1253).
    case TRefined(u, _, _, _, _, _) -> match u {
      case TPrim(TPInt) -> msilTyOf(env, u)
      case TPrim(TPLong) -> msilTyOf(env, u)
      case TPrim(TPUInt) -> msilTyOf(env, u)
      case TPrim(TPULong) -> msilTyOf(env, u)
      case TPrim(TPByte) -> msilTyOf(env, u)
      case TPrim(TPDouble) -> msilTyOf(env, u)
      case TPrim(TPFloat) -> msilTyOf(env, u)
      case _ -> None
    }
    case TTuple(els) -> {
      val tys: List[MsilType] = newList()
      for el in els {
        match msilTyOf(env, el) {
          case Some(m) -> tys.add(m)
          case None -> return None
        }
      }
      Some(value = MTuple(elems = tys))
    }
    case TSlice(_) -> match sliceElemTy(env, t) {
      case Some(el) -> Some(value = MArray(elemTy = el))
      case None -> match sliceListElemTy(env, t) {
        case Some(el) -> Some(value = MArray(elemTy = el))
        case None -> None
      }
    }
    case TArray(_, _) -> match listElemTy(env, t) {
      case Some(el) -> Some(value = MConcreteList(elemTy = el))
      case None -> None
    }
    case TExtern(host) -> match listElemTy(env, t) {
      case Some(el) -> Some(value = MConcreteList(elemTy = el))
      case None -> match mapTys(env, t) {
        case Some(kv) -> Some(value = MConcreteMap(keyTy = kv[0], valTy = kv[1]))
        case None -> if isSetHost(host) {
          match setElemTy(env, t) {
            case Some(el) -> Some(value = MSetOf(elemTy = el))
            case None -> None
          }
        } else if host.name == "lyric.native.NativePtr`1" and host.args.count == 1 {
          Some(value = MNativeInt)
        } else if host.name == hostArrayName() and host.args.count == 1 {
          // A host array of a scalar or `String` element is the CLR array a slice of that element is (D1147).
          match msilTyOf(env, host.args[0]) {
            case Some(el0) -> if sliceElemHasArrayTokenMsil(hostPrimitive(el0)) {
              val el = hostPrimitive(el0)
              Some(value = MArray(elemTy = el))
            } else {
              match el0 {
                // An array of a host class is the `T[]` a slice of the class is.
                case MClassRef(_, _) -> Some(value = MArray(elemTy = el0))
                case _ -> None
              }
            }
            case None -> None
          }
        } else if host.args.count == 0 {
          env.hostTy(host.name)
        } else if (host.name == valueTaskName() or host.name == "System.Threading.Tasks.ValueTask") and host.args.count == 1 {
          // `ValueTask<T>` of a host class is the closed value type the AST lowering gives its result (`valueTaskTypeOfFqnMsil`, D1353).
          val ofClass = match host.args[0] {
            case TExtern(a) -> if a.args.count == 0 {
              env.hostTy(valueTaskName() + "[" + a.name + "]")
            } else {
              None
            }
            case _ -> None
          }
          // Over any other argument it is `object`, the type its type arguments erased as the AST lowering holds it (D1465).
          match ofClass {
            case Some(vt) -> Some(value = vt)
            case None -> hostGenericErased(env, host)
          }
        } else {
          // A generic host class (`ConcurrentDictionary`2` over its arguments) is `object` where the AST lowering holds a value
          // of it, its type arguments erased (D1166); a host struct keeps its own type and has none here.
          // The counterpart guard is `externHasTypedCollectionMsil` (codegen.l): an instance whose signature is a `List` or
          // `Dictionary` host type, which the AST erases differently, is refused.
          hostGenericErased(env, host)
        }
      }
    }
    // A `T?` is `object`, as the headers declare it: the reference itself, or the scalar boxed, `null` being absent
    // (D1160, D1711).  `??` and the `Option` conversion cast or unbox it to `T`.
    case TNullable(inner) -> match msilTyOf(env, inner) { case Some(_) -> Some(value = MObject); case None -> None }
    // A type parameter of the generic type or `impl` the member being lowered belongs to is the CLR type parameter of the class.
    case TParam(owner, index) -> if index >= 0 and index < ownerArity(env) and env.genericOwners.contains(owner.id) {
      Some(value = MTypeVar(index = index))
    } else {
      methodParamTy(env, owner.id, index)
    }
    case _ -> msilOfTy(t)
  }
}

/// The type of the method type parameter at `index` of `owner`, when it is one of the method being lowered.
func methodParamTy(env: in TirLowerEnv, owner: in Int, index: in Int): Option[MsilType] {
  if env.methodVars.count == 0 {
    return None
  }
  val mv = env.methodVars[0]
  if owner != mv.owner or index < mv.base or index >= mv.base + mv.count {
    return None
  }
  if mv.classOffset < 0 {
    Some(value = MMethodTypeVar(index = index - mv.base))
  } else {
    Some(value = MTypeVar(index = mv.classOffset + index - mv.base))
  }
}

/// The `box` of a value whose type is a type parameter of the class or of the method, and `None` for any other type.
func typeParamBox(t: in Option[MsilType]): Option[MInsn] {
  match t {
    case Some(MTypeVar(i)) -> Some(value = MBoxTypeVar(index = i))
    case Some(MMethodTypeVar(i)) -> Some(value = MBoxMethodVar(index = i))
    case _ -> None
  }
}

/// A named type no table above covers is, on the AST path, a class named after its package and declaration: an `opaque`
/// or `protected` type, an interface or a distinct type of another package (D1119).  `None` for a symbol the key table
/// does not know and for a key that is not a plain `Package::Name`.
func nominalClassOf(env: in TirLowerEnv, sym: in SymbolId): Option[MsilType] {
  match env.keyOf(sym.id) {
    case Some(k) -> match tirTypeKey(k) {
      case Some(tn) -> Some(value = MClass(className = tn.pkg + "." + tn.name))
      case None -> None
    }
    case None -> None
  }
}

/// Whether the symbol is an enum: one of the unit's or one of another package.
func isEnumSym(env: in TirLowerEnv, id: in Int): Bool {
  if env.enums.containsKey(id) {
    return true
  }
  match env.externOf(id) {
    case ExEnum -> true
    case _ -> false
  }
}

/// The ordinal of the enum case of the symbol `id`: one of the unit's or one of another package.
func enumOrdinal(env: in TirLowerEnv, id: in Int): Option[Int] {
  match mapGet(env.enumCases, id) {
    case Some(o) -> Some(value = o)
    case None -> match env.externOf(id) { case ExEnumCase(o) -> Some(value = o); case _ -> None }
  }
}

/// The closed instance `g` over the MSIL types `targs`; a `Unit` argument stays `MVoid`, which the signature encoders write as `object`.
func genericInst(g: in TirGenericUnion, targs: in List[MsilType]): MsilType {
  if g.byName {
    MGenericInstByName(headFqn = g.className + "`" + toString(g.arity), typeArgs = targs)
  } else {
    MGenericInst(typeRefCode = g.unionRef, headFqn = g.className, typeArgs = targs)
  }
}

/// The MSIL type of an instance of a generic union, when the symbol is one and every argument has an MSIL type.
func genericUnionTy(env: in TirLowerEnv, sym: in SymbolId, args: in List[Ty]): Option[MsilType] {
  match env.externOf(sym.id) {
    case ExGenericUnion(g) -> {
      if g.arity != args.count {
        return None
      }
      val targs: List[MsilType] = newList()
      for a in args {
        match msilTyOf(env, a) {
          case Some(t) -> targs.add(t)
          case None -> return None
        }
      }
      Some(value = genericInst(g, targs))
    }
    case _ -> None
  }
}

/// The MSIL type of an instance of a generic record of the build, when the symbol is one and every argument has an MSIL type.
/// A closed use of a generic interface of the unit (`Holder[Int]`): the CLR interface instantiated by name (D1299).
func genericIfaceTy(env: in TirLowerEnv, sym: in SymbolId, args: in List[Ty]): Option[MsilType] {
  val own: Option[TirGenericIface] = match mapGet(env.genericIfaces, sym.id) {
    case Some(g) -> Some(value = g)
    case None -> match env.externOf(sym.id) {
      case ExGenericIface(g) -> Some(value = g)
      case _ -> None
    }
  }
  match own {
    case None -> None
    case Some(g) -> {
      if g.arity != args.count {
        return None
      }
      val targs: List[MsilType] = newList()
      for a in args {
        match msilTyOf(env, a) {
          case Some(t) -> targs.add(t)
          case None -> return None
        }
      }
      Some(value = MGenericInstByName(headFqn = g.className + "`" + toString(g.arity), typeArgs = targs))
    }
  }
}

func genericRecordTy(env: in TirLowerEnv, sym: in SymbolId, args: in List[Ty]): Option[MsilType] {
  match env.externOf(sym.id) {
    case ExGenericRecord(g) -> {
      if g.arity != args.count {
        return None
      }
      val targs: List[MsilType] = newList()
      for a in args {
        match msilTyOf(env, a) {
          case Some(t) -> targs.add(t)
          case None -> return None
        }
      }
      if not g.byName {
        return Some(value = MGenericInst(typeRefCode = g.typeRef, headFqn = g.className, typeArgs = targs))
      }
      Some(value = MGenericInstByName(headFqn = g.className + "`" + toString(g.arity), typeArgs = targs))
    }
    case _ -> None
  }
}

/// The type arguments of the MSIL type `t` when it is an instance of the union `g`.
func instanceArgs(t: in MsilType, g: in TirGenericUnion): Option[List[MsilType]] {
  match t {
    case MGenericInst(_, head, targs) -> if not g.byName and head == g.className { Some(value = targs) } else { None }
    case MGenericInstByName(head, targs) -> if g.byName and head == g.className + "`" + toString(g.arity) {
      Some(value = targs)
    } else {
      None
    }
    case _ -> None
  }
}

/// `t` with each parameter `MTypeVar` of the generic union replaced by its argument.
func substTypeVars(t: in MsilType, targs: in List[MsilType]): MsilType {
  match t {
    case MTypeVar(i) -> if i < targs.count { unitStorageSlotType(targs[i]) } else { t }
    case MArray(e) -> MArray(elemTy = substTypeVars(e, targs))
    case MConcreteList(e) -> MConcreteList(elemTy = substTypeVars(e, targs))
    case MConcreteMap(k, v) -> MConcreteMap(keyTy = substTypeVars(k, targs), valTy = substTypeVars(v, targs))
    case MGenericInst(trc, head, args) -> MGenericInst(
      typeRefCode = trc,
      headFqn = head,
      typeArgs = substAll(args, targs)
    )
    case MGenericInstByName(head, args) -> MGenericInstByName(headFqn = head, typeArgs = substAll(args, targs))
    case MTuple(es) -> MTuple(elems = substAll(es, targs))
    case _ -> t
  }
}

/// `t` with each method type parameter `!!i` replaced by `margs[i]`.
func substMethodVars(t: in MsilType, margs: in List[MsilType]): MsilType {
  match t {
    case MMethodTypeVar(i) -> if i < margs.count { margs[i] } else { t }
    case MByRef(e) -> MByRef(inner = substMethodVars(e, margs))
    case MArray(e) -> MArray(elemTy = substMethodVars(e, margs))
    case MListOf(e) -> MListOf(elemTy = substMethodVars(e, margs))
    case MSetOf(e) -> MSetOf(elemTy = substMethodVars(e, margs))
    case MConcreteList(e) -> MConcreteList(elemTy = substMethodVars(e, margs))
    case MConcreteMap(k, v) -> MConcreteMap(keyTy = substMethodVars(k, margs), valTy = substMethodVars(v, margs))
    case MMapOf(k, v) -> MMapOf(keyTy = substMethodVars(k, margs), valTy = substMethodVars(v, margs))
    case MGenericInst(trc, head, args) -> MGenericInst(
      typeRefCode = trc,
      headFqn = head,
      typeArgs = substAllMethodVars(args, margs)
    )
    case MValueTypeGenericInst(trc, head, args) -> MValueTypeGenericInst(
      typeRefCode = trc,
      headFqn = head,
      typeArgs = substAllMethodVars(args, margs)
    )
    case MGenericInstByName(head, args) -> MGenericInstByName(
      headFqn = head,
      typeArgs = substAllMethodVars(args, margs)
    )
    case MTuple(es) -> MTuple(elems = substAllMethodVars(es, margs))
    case _ -> t
  }
}

func substAllMethodVars(ts: in List[MsilType], margs: in List[MsilType]): List[MsilType] {
  val res: List[MsilType] = newList()
  for t in ts {
    res.add(substMethodVars(t, margs))
  }
  res
}

func substAll(ts: in List[MsilType], targs: in List[MsilType]): List[MsilType] {
  val res: List[MsilType] = newList()
  for t in ts {
    res.add(substTypeVars(t, targs))
  }
  res
}

/// The type of a function value: the delegate the AST lowering builds, every parameter and the result erased to `object`
/// (docs/52): `System.Action` for `() -> Unit`, `Action`N<object,...>` for a `Unit` result, `Func`N+1<object,...>` otherwise.
/// An async function value is a `Func` whatever its result: the delegate returns the callee's task, erased to `object` like every
/// other result, and the call site (`lowerIndirectCall`, an await's operand) narrows it back to `Task<T>` (D1402).
/// `None` for one with an `out` or `inout` parameter, and one that never returns.
func funcValueTy(env: in TirLowerEnv, ps: in List[TParamTy], ret: in Ty, isAsync: in Bool): Option[MsilType] {
  if ps.count > 6 {
    return None
  }
  for p in ps {
    match p.mode {
      case TMIn -> ()
      case _ -> return None
    }
    match msilTyOf(env, p.ty) {
      // A `Unit` parameter of a function value is the `object` slot of the erased delegate, holding `null` (D271).
      case Some(_) -> ()
      case None -> return None
    }
  }
  // `Never` is `void` as `Unit` is (the AST lowering erases both to `MVoid`): a `func(): Never` is an `Action` (D1258).
  val objs: List[MsilType] = newList()
  for _p in ps {
    objs.add(MObject)
  }
  if isAsync {
    // The task type must exist (`Task<T>` of a result the lowering types); the delegate's own result is `object`.
    match msilTyOf(env, asyncResultTy(ret)) {
      case Some(_) -> {
        objs.add(MObject)
        return Some(value = MGenericInstByName(headFqn = "System.Func`" + toString(ps.count + 1), typeArgs = objs))
      }
      case None -> return None
    }
  }
  match msilTyOf(env, ret) {
    case Some(MVoid) -> if ps.count == 0 {
      Some(value = MClass(className = "System.Action"))
    } else {
      Some(value = MGenericInstByName(headFqn = "System.Action`" + toString(ps.count), typeArgs = objs))
    }
    case Some(_) -> {
      objs.add(MObject)
      Some(value = MGenericInstByName(headFqn = "System.Func`" + toString(ps.count + 1), typeArgs = objs))
    }
    case None -> None
  }
}

/// The checker's built-in `Task[ret]` (`builtinTaskTypeId`, id -1): what a call of an async function is before it is awaited, and what an
/// async function value's delegate returns.
func asyncResultTy(ret: in Ty): Ty = TNamed(sym = SymbolId(id = -1), args = [ret])

/// The position of the element type `el` of a slice array in `TirTokens.arraySpecs`.
func arraySpecIndex(el: in MsilType): Int {
  match el {
    case MInt -> 0
    case MLong -> 1
    case MDouble -> 2
    case MFloat -> 3
    case MBool -> 4
    case MChar -> 5
    case MByte -> 6
    case _ -> 7
  }
}

/// The TypeSpec token of `T[]` for the element type `el` of a slice array.
func arraySpecTok(env: in TirLowerEnv, el: in MsilType): Int {
  env.tokens.arraySpecs[arraySpecIndex(el)]
}

/// The element type of a `slice[T]`, which is a genuine CLI array `T[]` for a scalar or `String` element (docs/09, #2539, D976):
/// the elements `sliceElemHasArrayTokenMsil` accepts, the predicate the AST lowering uses.  A slice of any other element is
/// `sliceListElemTy`'s.
func sliceElemTy(env: in TirLowerEnv, t: in Ty): Option[MsilType] {
  match t {
    // A slice of `T?` is the `object[]` the headers declare.
    case TSlice(TNullable(e)) -> match msilTyOf(env, e) {
      case Some(_) -> Some(value = MObject)
      case None -> None
    }
    case TSlice(e) -> match msilTyOf(env, e) {
      case Some(el) -> if sliceElemHasArrayTokenMsil(el) { Some(value = el) } else { None }
      case None -> None
    }
    case _ -> None
  }
}

/// The element type of a `slice[T]` whose element is a record, union or other class: the AST lowering's erased form, a
/// `List<object>` behind a `T[]`-typed signature (docs/59, #2539).  TIR- and AST-lowered functions exchange these values, so the
/// TIR lowering reads and builds the same representation (reads through `IList`, literals as `List<object>`, `length` through
/// `ICollection`).  Once the AST lowering is gone, making this a real `T[]` is a change at the sites that call this function
/// (docs/70 section 13, nichobbs/lyric-lang#2539).
func sliceListElemTy(env: in TirLowerEnv, t: in Ty): Option[MsilType] {
  match t {
    case TSlice(e) -> match msilTyOf(env, e) {
      case Some(MClass(cn)) -> Some(value = MClass(className = cn))
      // A slice of slices: each element is the slice it is behind the `object` the `List` holds, a genuine array for a scalar or
      // `String` element and the `List`-backed form for any other.
      case Some(MArray(inner)) -> Some(value = MArray(elemTy = inner))
      // A host class (`Task`, `Assembly`): a slice of it is the same erased form, `T[]` in the signature (docs/66).  `System.Object` is not
      // one: a call of a host member over `object[]` (`String.Join`) faults at run time from TIR, so a slice of it stays on the AST path.
      case Some(MClassRef(code, f)) -> Some(value = MClassRef(typeRefCode = code, clrFqn = f))
      // An `array[N, T]` is a `List<T>`: a slice of arrays holds each as the `List` it is.
      case Some(MConcreteList(inner)) -> Some(value = MConcreteList(elemTy = inner))
      // A tuple is a reference like any class (the `LyricTuple` the AST lowering builds), so a slice of tuples is the same erased form (D1442).
      case Some(MTuple(es)) -> Some(value = MTuple(elems = es))
      // A closed generic union or record (`Option[Int]`) is a reference like any class.
      case Some(MGenericInst(code, h, ta)) -> Some(
        value = MGenericInst(
          typeRefCode = code,
          headFqn = h,
          typeArgs = ta
        )
      )
      case Some(MGenericInstByName(h, ta)) -> Some(
        value = MGenericInstByName(headFqn = h, typeArgs = ta)
      )
      case _ -> None
    }
    case _ -> None
  }
}

/// The TypeRef token of the element type `el` of a slice array, for `newarr` and `stelem`.
func arrayElemTok(env: in TirLowerEnv, el: in MsilType): Int {
  match el {
    case MInt -> env.tokens.elemInt
    case MLong -> env.tokens.elemLong
    case MDouble -> env.tokens.elemDouble
    case MFloat -> env.tokens.elemFloat
    case MBool -> env.tokens.elemBool
    case MChar -> env.tokens.elemChar
    case MByte -> env.tokens.elemByte
    case MObject -> env.tokens.elemObject
    case _ -> env.tokens.elemString
  }
}

/// `ldelem` of the element type `el` of a slice array.
func emitSliceLdelem(c: in LCtx, el: in MsilType): Unit {
  match el {
    case MInt -> emit(c, MLdelemI4)
    case MLong -> emit(c, MLdelemI8)
    case MDouble -> emit(c, MLdelemR8)
    case MFloat -> emit(c, MLdelemR4)
    case MBool -> emit(c, MLdelemU1)
    case MChar -> emit(c, MLdelemU2)
    case MByte -> emit(c, MLdelemU1)
    case _ -> emit(c, MLdelemRef)
  }
}

/// The element type of a host `List[T]` (`System.Collections.Generic.List`1`), when `T` has an MSIL type that is not `Unit`.
/// The length `N` of `array[N, T]`, when the type fixes it.
func arrayLenOf(t: in Ty): Option[Int] {
  match t {
    case TArray(len, _) -> match len { case ALKnown(n) -> Some(value = n); case _ -> None }
    case _ -> None
  }
}

/// `arrayLenOf` where the length may be the value parameter of the per-length class being lowered (`array[N, Int]` in `Ring__V3` is `array[3, Int]`).
func arrayLenIn(c: in LCtx, t: in Ty): Option[Int] {
  match t {
    case TArray(len, _) -> match len {
      case ALKnown(n) -> Some(value = n)
      case ALParam(_, i) -> if c.env.valueBinding.count == 2 and c.env.valueBinding[1] == i {
        Some(value = c.env.valueBinding[0])
      } else {
        None
      }
      case _ -> None
    }
    case _ -> None
  }
}

func listElemTy(env: in TirLowerEnv, t: in Ty): Option[MsilType] {
  match t {
    // `array[N, T]` is a `List[T]` on this target (D167).
    case TArray(_, el) -> match msilTyOf(env, el) {
      case Some(MVoid) -> None
      case Some(m) -> Some(value = m)
      case None -> None
    }
    case TExtern(host) -> {
      if host.name == "System.Collections.Generic.List`1" and host.args.count == 1 {
        match msilTyOf(env, host.args[0]) {
          case Some(MVoid) -> unitSlotTy(host.args[0])
          case Some(el) -> Some(value = el)
          case None -> None
        }
      } else {
        None
      }
    }
    case _ -> None
  }
}

/// The storage type of a `Unit` element of a `List` or `Map` value: an `object` slot holding `null` (the AST lowering's `List<object>`, D1450); `None` for a
/// `Never`, which has no value to store.
func unitSlotTy(t: in Ty): Option[MsilType] {
  match t {
    case TPrim(TPUnit) -> Some(value = MObject)
    case _ -> None
  }
}

func isUnitTy(t: in Ty): Bool {
  match t {
    case TPrim(TPUnit) -> true
    case _ -> false
  }
}

func isSetHost(host: in HostTypeRef): Bool {
  host.name == "System.Collections.Generic.HashSet`1" and host.args.count == 1
}

/// The element type the AST lowering tracks for a `Set[T]` (`HashSet<object>`, every element boxed in the storage): a scalar
/// keeps its type, a string or class is `object`, so the unit's signatures agree.  `None` for an element of any other shape.
func setElemTy(env: in TirLowerEnv, t: in Ty): Option[MsilType] {
  match t {
    case TExtern(host) -> if isSetHost(host) {
      match msilTyOf(env, host.args[0]) {
        case Some(MInt) -> Some(value = MInt)
        case Some(MLong) -> Some(value = MLong)
        case Some(MDouble) -> Some(value = MDouble)
        case Some(MFloat) -> Some(value = MFloat)
        case Some(MBool) -> Some(value = MBool)
        case Some(MChar) -> Some(value = MChar)
        case Some(MByte) -> Some(value = MByte)
        case Some(MString) -> Some(value = MObject)
        case Some(MClass(_)) -> Some(value = MObject)
        // A tuple is an `object` in the set's storage, as a class is (D1466).
        case Some(MTuple(_)) -> Some(value = MObject)
        case _ -> None
      }
    } else {
      None
    }
    case _ -> None
  }
}

/// The key and value types a map is held with, from the MSIL types of its key and value: a map with a tuple in either position is the AST lowering's
/// `Dictionary<object, object>` (`MMapOf(O, O)` in its signatures), every element boxed, so a function of either lowering reads the other's maps
/// (D1466).  The one place that mapping lives: every map operation takes its element types from `mapTys`.
func mapElemTys(k: in MsilType, v: in MsilType): List[MsilType] {
  val isTuple = match k { case MTuple(_) -> true; case _ -> match v { case MTuple(_) -> true; case _ -> false } }
  if isTuple {
    [MObject, MObject]
  } else {
    [k, v]
  }
}

/// Whether the signature slot `slot` the AST lowering registered holds a value the typed IR holds as `got` erased: an `object`, or a map with a
/// tuple in a position (`MMapOf(O, O)`, the same `Dictionary<object, object>` as the typed IR's `MConcreteMap(O, O)`, D1466).  A parameter is
/// narrowed with a cast on entry and a result after the call.
func erasesTo(slot: in MsilType, got: in MsilType): Bool {
  slot == MObject or erasedMapAgrees(slot, got)
}

/// Whether the map `slot` of a signature the AST lowering registered (`MMapOf(O, O)`) and the map `got` the typed-IR lowering holds
/// (`MConcreteMap(O, O)`) are the same `Dictionary<object, object>` (D1466).
func erasedMapAgrees(slot: in MsilType, got: in MsilType): Bool {
  match (slot, got) {
    case (MMapOf(MObject, MObject), MConcreteMap(MObject, MObject)) -> true
    case _ -> false
  }
}

/// The key and value types of a host `Map[K, V]` (`System.Collections.Generic.Dictionary`2`), when both have an MSIL type
/// that is not `Unit`.
func mapTys(env: in TirLowerEnv, t: in Ty): Option[List[MsilType]] {
  match t {
    case TExtern(host) -> {
      if host.name == "System.Collections.Generic.Dictionary`2" and host.args.count == 2 {
        match msilTyOf(env, host.args[0]) {
          case Some(MVoid) -> None
          case Some(k) -> match msilTyOf(env, host.args[1]) {
            case Some(MVoid) -> match unitSlotTy(host.args[1]) {
              case Some(v) -> Some(value = mapElemTys(k, v))
              case None -> None
            }
            case Some(v) -> Some(value = mapElemTys(k, v))
            case None -> None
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

/// The MSIL type of a scalar `Ty`; `Unit` and `Never` are `MVoid`.
pub func msilOfTy(t: in Ty): Option[MsilType] {
  match t {
    case TPrim(k) -> match k {
      case TPBool -> Some(value = MBool)
      case TPInt -> Some(value = MInt)
      case TPLong -> Some(value = MLong)
      // `Nat` is an `int64` whose invariant (non-negative) the AST lowering checks at the conversions that make one, not at the operators (D1355).
      case TPNat -> Some(value = MLong)
      // `UInt` and `ULong` erase to the signed slots, as the AST lowering has them (#6756); the unsigned operations are chosen
      // from the TIR type.
      case TPUInt -> Some(value = MInt)
      case TPULong -> Some(value = MLong)
      case TPDouble -> Some(value = MDouble)
      case TPFloat -> Some(value = MFloat)
      case TPChar -> Some(value = MChar)
      case TPByte -> Some(value = MByte)
      case TPString -> Some(value = MString)
      case TPUnit -> Some(value = MVoid)
      case _ -> None
    }
    case TNever -> Some(value = MVoid)
    case TException -> Some(value = MObject)
    case _ -> None
  }
}

func hasValue(t: in Ty): Bool {
  match t {
    case TPrim(TPUnit) -> false
    case TNever -> false
    case _ -> true
  }
}

func exprMsil(c: in LCtx, e: in TExpr): Option[MsilType] {
  match msilTyOf(c.env, e.ty) {
    case Some(t) -> Some(value = t)
    case None -> {
      fail(c, "a value of type " + showTy(c, e.ty))
      None
    }
  }
}

func primOf(c: in LCtx, t: in Ty, what: in String): Option[TPrimKind] {
  match t {
    case TPrim(k) -> match k {
      case TPBool -> Some(value = k)
      case TPInt -> Some(value = k)
      case TPLong -> Some(value = k)
      case TPUInt -> Some(value = k)
      case TPULong -> Some(value = k)
      case TPDouble -> Some(value = k)
      case TPFloat -> Some(value = k)
      case TPChar -> Some(value = k)
      case TPString -> Some(value = k)
      case TPByte -> Some(value = k)
      // A `Nat` is operated on as the `Long` it is held as.
      case TPNat -> Some(value = TPLong)
      case _ -> {
        fail(c, what + " on " + renderTy(t))
        None
      }
    }
    case TRefined(u, _, _, _, _, _) -> match u {
      case TPrim(TPInt) -> primOf(c, u, what)
      case TPrim(TPLong) -> primOf(c, u, what)
      case TPrim(TPUInt) -> primOf(c, u, what)
      case TPrim(TPULong) -> primOf(c, u, what)
      case TPrim(TPByte) -> primOf(c, u, what)
      case TPrim(TPDouble) -> primOf(c, u, what)
      case TPrim(TPFloat) -> primOf(c, u, what)
      case _ -> {
        fail(c, what + " on " + showTy(c, t))
        None
      }
    }
    case _ -> {
      fail(c, what + " on " + showTy(c, t))
      None
    }
  }
}

/// `requireSameTy` for a value flowing into a range type: a literal of the underlying type is as good as the range type, the checker having checked it
/// against the range (T0015) and the builder written no check node for it.
func requireSameTyOrLiteral(c: in LCtx, x: in TExpr, expected: in Ty, what: in String): Unit {
  match x.kind {
    case XLit(_) -> match expected { case TRefined(u, _, _, _, _, _) -> if tyEq(x.ty, u) { return }; case _ -> () }
    case _ -> ()
  }
  requireSameTy(c, x.ty, expected, what)
}

/// An argument of a call.  A range check the builder wrote around it that names no subject (the checker records none for a plain call argument) is not
/// emitted: the callee checks the parameter on entry (`emitParamRangeGuards`), which is the only check the AST lowering's caller has.
func lowerCallArg(c: in LCtx, v: in TExpr, ai: in Int): Unit {
  match v.kind {
    case XConvert(k, inner) -> match k {
      case CvRangeCheck -> {
        val sp = if c.env.rangeSubjects.containsKey(spanKey(v.span)) { v.span } else { inner.span }
        match rangeSubjectOf(c, sp) {
          case Some(_) -> lowerExprAhead(c, v, ai)
          case None -> lowerExprAhead(c, inner, ai)
        }
      }
      case _ -> lowerExprAhead(c, v, ai)
    }
    case _ -> lowerExprAhead(c, v, ai)
  }
}

func requireSameTy(c: in LCtx, actual: in Ty, expected: in Ty, what: in String): Unit {
  if not tyEq(actual, expected) {
    fail(c, what + " whose type " + showTy(c, actual) + " is not the destination's " + showTy(c, expected))
  }
}

func newLocal(c: in LCtx, t: in MsilType): Int {
  c.locals.add(t)
  c.locals.count - 1
}

/// Declares a `var`: a local, or the local that holds the heap cell of a `var` some lambda captures.
func declareVar(c: in LCtx, id: in LocalId, t: in MsilType): Int {
  if not c.lam.cellIds.containsKey(id.id) {
    return declareLocal(c, id, t)
  }
  val cls = cellClassFor(c, if c.lam.objCells.containsKey(id.id) { MObject } else { t })
  val ix = newLocal(c, closureTyOf(c.env, cls))
  c.localIx.add(id.id, ix)
  c.slotTys.add(id.id, t)
  c.lam.cells.add(id.id, cls)
  ix
}

/// Stores the value on the stack into a local `declareVar` declared: into the cell a new execution of the declaration makes.
func storeDeclared(c: in LCtx, id: in LocalId, ix: in Int): Unit {
  match mapGet(c.lam.cells, id.id) {
    case Some(cls) -> {
      val tmp = newLocal(c, match mapGet(c.slotTys, id.id) { case Some(t) -> t; case None -> MObject })
      emit(c, MStloc(slot = tmp))
      emitClosureNew(c, cls)
      emit(c, MDup)
      emit(c, MLdloc(slot = tmp))
      emitClosureFieldStore(c, cls, "v")
      emit(c, MStloc(slot = ix))
    }
    case None -> emit(c, MStloc(slot = ix))
  }
}

/// The class of the heap cells that hold a captured `var` of MSIL type `t`: one field `v`.  One class per type of the
/// package, registered in the build's closure table.
func cellClassFor(c: in LCtx, t: in MsilType): String {
  val arity = hostArity(c.env)
  val declared = toClosureTy(c.env, t)
  val key = c.env.pkg + "|" + (if arity > 0 { toString(arity) + "|" } else { "" }) + msilTypeKey(declared)
  match mapGet(c.env.cellClasses, key) {
    case Some(name) -> name
    case None -> {
      val name = c.env.pkg + ".__TirCell_" + toString(mapSize(c.env.cellClasses))
      c.env.cellClasses.add(key, name)
      val fields: List[MField] = newList()
      fields.add(MField(flags = 0x0006, name = "v", fieldType = declared))
      c.env.closures.add(
        name,
        MRecord(
          className = name,
          namespace = c.env.pkg,
          baseClass = "System.Object",
          fields = fields,
          methods = newList(),
          useDefaultCtor = true,
          generics = ownerGenericNames(arity)
        )
      )
      name
    }
  }
}

/// The type parameters a closure or cell class declares when the member that needs it belongs to a generic type of `n` parameters
/// (the AST lowering hosts such a lambda in a closure class generic over the same parameters, #8284); none otherwise.
func ownerGenericNames(n: in Int): List[String] {
  val names: List[String] = newList()
  var i = 0
  while i < n {
    names.add("T" + toString(i))
    i = i + 1
  }
  names
}

func ownerOpenArgs(n: in Int): List[MsilType] {
  val args: List[MsilType] = newList()
  var i = 0
  while i < n {
    args.add(MTypeVar(index = i))
    i = i + 1
  }
  args
}

/// The number of type parameters a closure or cell class of the member being lowered declares: the owner's and then the
/// method's own.
func hostArity(env: in TirLowerEnv): Int {
  ownerArity(env) + (if env.methodVars.count > 0 { env.methodVars[0].count } else { 0 })
}

/// The arguments such a class is instantiated at from the code being lowered: the owner's `!i`, then the method's `!!i`,
/// or, inside a closure class, its own `!i`.
func hostArgs(env: in TirLowerEnv): List[MsilType] {
  val args = ownerOpenArgs(ownerArity(env))
  if env.methodVars.count > 0 {
    val mv = env.methodVars[0]
    var i = 0
    while i < mv.count {
      args.add(if mv.classOffset < 0 { MMethodTypeVar(index = i) } else { MTypeVar(index = mv.classOffset + i) })
      i = i + 1
    }
  }
  args
}

/// Type the code lowered next as the body of a closure class (the method's parameters are the class's) and return the
/// previous setting for `leaveClosureTypes`: a lambda inside a lambda keeps its outer closure's.
func enterClosureTypes(env: in TirLowerEnv): Int {
  val previous = if env.methodVars.count > 0 { env.methodVars[0].classOffset } else { -1 }
  setClosureOffset(env, ownerArity(env))
  previous
}

func leaveClosureTypes(env: in TirLowerEnv, previous: in Int): Unit {
  setClosureOffset(env, previous)
}

func setClosureOffset(env: in TirLowerEnv, offset: in Int): Unit {
  if env.methodVars.count > 0 {
    val mv = env.methodVars[0]
    env.methodVars.clear()
    env.methodVars.add(mv.copy(classOffset = offset))
  }
}

/// `t` as a closure class declares it: the method's `!!i` are the class's parameters after the owner's.
func toClosureTy(env: in TirLowerEnv, t: in MsilType): MsilType {
  if env.methodVars.count == 0 {
    return t
  }
  val cls: List[MsilType] = newList()
  var i = 0
  while i < env.methodVars[0].count {
    cls.add(MTypeVar(index = ownerArity(env) + i))
    i = i + 1
  }
  substMethodVars(t, cls)
}

/// The number of parameters of the generic type the member being lowered belongs to, 0 for any other function.
func ownerArity(env: in TirLowerEnv): Int {
  if env.genericArity.count > 0 {
    env.genericArity[0]
  } else {
    0
  }
}

/// The arity of a closure or cell class the build registered, 0 for a plain one.
func closureArityOf(env: in TirLowerEnv, cls: in String): Int {
  match mapGet(env.closures, cls) {
    case Some(r) -> r.generics.count
    case None -> 0
  }
}

/// The CLR name of a closure or cell class: with the arity suffix a generic TypeDef has.
func closureHeadOf(cls: in String, arity: in Int): String {
  if arity > 0 {
    cls + "`" + toString(arity)
  } else {
    cls
  }
}

/// The type of a reference to a closure or cell class from inside the member that hosts it: the open instantiation `Cls<!0..>`
/// when the class is generic.
func closureTyOf(env: in TirLowerEnv, cls: in String): MsilType {
  val n = closureArityOf(env, cls)
  if n > 0 {
    MGenericInstByName(headFqn = closureHeadOf(cls, n), typeArgs = hostArgs(env))
  } else {
    MClass(className = cls)
  }
}

func closureFieldTy(env: in TirLowerEnv, cls: in String, field: in String): MsilType {
  match mapGet(env.closures, cls) {
    case Some(r) -> {
      for f in r.fields {
        if f.name == field {
          return f.fieldType
        }
      }
      MObject
    }
    case None -> MObject
  }
}

func emitClosureNew(c: in LCtx, cls: in String): Unit {
  val n = closureArityOf(c.env, cls)
  if n > 0 {
    emit(c, MNewobjGenericByName(headFqn = closureHeadOf(cls, n), typeArgs = hostArgs(c.env), ctorParams = newList()))
  } else {
    emit(c, MNewobjByName(className = cls))
  }
}

func emitClosureFieldStore(c: in LCtx, cls: in String, field: in String): Unit {
  val n = closureArityOf(c.env, cls)
  if n > 0 {
    emit(
      c,
      MStfldGeneric(
        baseClassName = closureHeadOf(cls, n),
        typeArgs = hostArgs(c.env),
        fieldName = field,
        fieldMsilType = closureFieldTy(c.env, cls, field)
      )
    )
  } else {
    emit(c, MStfldByName(ownerFqn = cls, fieldName = field))
  }
}

func emitClosureFieldLoad(c: in LCtx, cls: in String, field: in String): Unit {
  val n = closureArityOf(c.env, cls)
  if n > 0 {
    emit(
      c,
      MLdfldGeneric(
        baseClassName = closureHeadOf(cls, n),
        typeArgs = hostArgs(c.env),
        fieldName = field,
        fieldMsilType = closureFieldTy(c.env, cls, field)
      )
    )
  } else {
    emit(c, MLdfldByName(ownerFqn = cls, fieldName = field))
  }
}

func emitClosureFieldAddr(c: in LCtx, cls: in String, field: in String): Unit {
  val n = closureArityOf(c.env, cls)
  if n > 0 {
    emit(
      c,
      MLdfldaGeneric(
        baseClassName = closureHeadOf(cls, n),
        typeArgs = hostArgs(c.env),
        fieldName = field,
        fieldMsilType = closureFieldTy(c.env, cls, field)
      )
    )
  } else {
    emit(c, MLdfldaByName(ownerFqn = cls, fieldName = field))
  }
}

func declareLocal(c: in LCtx, id: in LocalId, t: in MsilType): Int {
  val ix = newLocal(c, t)
  c.localIx.add(id.id, ix)
  c.slotTys.add(id.id, t)
  ix
}

func emitPanicMessage(c: in LCtx, msg: in String): Unit {
  emit(c, MLdStr(token = c.env.internString(msg)))
  emit(c, MNewobj(ctorToken = c.env.tokens.exceptionCtor))
  emit(c, MThrow)
}

func lowerLit(c: in LCtx, e: in TExpr, lit: in TLit): Unit {
  match lit {
    case TLInt(v) -> match e.ty {
      case TPrim(TPInt) -> emit(c, MLdcI4(v = v.toInt()))
      case TPrim(TPLong) -> emit(c, MLdcI8(v = v))
      case TPrim(TPUInt) -> emit(c, MLdcI4(v = v.toInt()))
      case TPrim(TPULong) -> emit(c, MLdcI8(v = v))
      // The checker has rejected a `Byte` literal outside 0..255 (D976).
      case TPrim(TPByte) -> emit(c, MLdcI4(v = v.toInt()))
      case _ -> fail(c, "an integer literal of type " + showTy(c, e.ty))
    }
    case TLFloat(v) -> match e.ty {
      case TPrim(TPDouble) -> emit(c, MLdcR8(v = v))
      case TPrim(TPFloat) -> emit(c, MLdcR4(v = v))
      case _ -> fail(c, "a float literal of type " + showTy(c, e.ty))
    }
    case TLChar(cp) -> emit(c, MLdcI4(v = cp))
    case TLBool(b) -> emit(c, MLdcI4(v = if b { 1 } else { 0 }))
    case TLString(s) -> emit(c, MLdStr(token = c.env.internString(s)))
    case TLUnit -> ()
  }
}

func isCheckedKind(k: in TPrimKind): Bool {
  match k {
    case TPInt -> true
    case TPLong -> true
    case TPUInt -> true
    case TPULong -> true
    case _ -> false
  }
}

func isCheckedOp(op: in IntrinsicOp): Bool {
  match op {
    case IoAdd -> true
    case IoSub -> true
    case IoMul -> true
    case _ -> false
  }
}

func zeroOf(k: in TPrimKind): MInsn {
  match k {
    case TPLong -> MLdcI8(v = 0i64)
    case TPULong -> MLdcI8(v = 0i64)
    case _ -> MLdcI4(v = 0)
  }
}

func opWord(op: in IntrinsicOp): String {
  match op {
    case IoAdd -> "addition"
    case IoSub -> "subtraction"
    case _ -> "multiplication"
  }
}

func typeName(k: in TPrimKind): String {
  match k {
    case TPLong -> "Long"
    case TPUInt -> "UInt"
    case TPULong -> "ULong"
    case _ -> "Int"
  }
}

/// `a op b` on `Int` or `Long` with D163's overflow panic: both operands are on the stack.  The wrapping result is
/// computed and tested.
func lowerCheckedArith(c: in LCtx, k: in TPrimKind, op: in IntrinsicOp): Unit {
  val ty = match k { case TPLong -> MLong; case _ -> MInt }
  val long = match k { case TPLong -> true; case _ -> false }
  val msg = "arithmetic overflow: " + typeName(k) + " " + opWord(op)
  val b = newLocal(c, ty)
  val a = newLocal(c, ty)
  emit(c, MStloc(slot = b))
  emit(c, MStloc(slot = a))
  val ok = freshLabel(c)
  match op {
    case IoMul -> if not long {
      // The product in 64 bits cannot overflow; it is checked against the `Int` range.
      val w = newLocal(c, MLong)
      emit(c, MLdloc(slot = a))
      emit(c, MConvI8)
      emit(c, MLdloc(slot = b))
      emit(c, MConvI8)
      emit(c, MMul)
      emit(c, MStloc(slot = w))
      emit(c, MLdloc(slot = w))
      emit(c, MLdcI8(v = 0i64 - 2147483648i64))
      emit(c, MClt)
      emit(c, MLdloc(slot = w))
      emit(c, MLdcI8(v = 2147483647i64))
      emit(c, MCgt)
      emit(c, MOr)
      emit(c, MBrFalse(label = ok))
      emitPanicMessage(c, msg)
      emit(c, MLabel(id = ok))
      emit(c, MLdloc(slot = w))
      emit(c, MConvI4)
    } else {
      val r = newLocal(c, MLong)
      val failL = freshLabel(c)
      emit(c, MLdloc(slot = a))
      emit(c, MLdloc(slot = b))
      emit(c, MMul)
      emit(c, MStloc(slot = r))
      // `-1 * MinValue` overflows without a wrong quotient the division check could see.
      emit(c, MLdloc(slot = a))
      emit(c, MLdcI8(v = 0i64 - 1i64))
      emit(c, MCeq)
      emit(c, MLdloc(slot = b))
      emit(c, MLdcI8(v = 0i64 - 9223372036854775807i64 - 1i64))
      emit(c, MCeq)
      emit(c, MAnd)
      emit(c, MBrTrue(label = failL))
      emit(c, MLdloc(slot = a))
      emit(c, MLdcI8(v = 0i64))
      emit(c, MCeq)
      emit(c, MBrTrue(label = ok))
      emit(c, MLdloc(slot = a))
      emit(c, MLdcI8(v = 0i64 - 1i64))
      emit(c, MCeq)
      emit(c, MBrTrue(label = ok))
      emit(c, MLdloc(slot = r))
      emit(c, MLdloc(slot = a))
      emit(c, MDiv)
      emit(c, MLdloc(slot = b))
      emit(c, MCeq)
      emit(c, MBrTrue(label = ok))
      emit(c, MLabel(id = failL))
      emitPanicMessage(c, msg)
      emit(c, MLabel(id = ok))
      emit(c, MLdloc(slot = r))
    }
    case _ -> {
      val r = newLocal(c, ty)
      emit(c, MLdloc(slot = a))
      emit(c, MLdloc(slot = b))
      match op {
        case IoAdd -> emit(c, MAdd)
        case _ -> emit(c, MSub)
      }
      emit(c, MStloc(slot = r))
      // add: (a ^ r) & (b ^ r) < 0; sub: (a ^ b) & (a ^ r) < 0.
      match op {
        case IoAdd -> {
          emit(c, MLdloc(slot = a))
          emit(c, MLdloc(slot = r))
          emit(c, MXor)
          emit(c, MLdloc(slot = b))
          emit(c, MLdloc(slot = r))
          emit(c, MXor)
        }
        case _ -> {
          emit(c, MLdloc(slot = a))
          emit(c, MLdloc(slot = b))
          emit(c, MXor)
          emit(c, MLdloc(slot = a))
          emit(c, MLdloc(slot = r))
          emit(c, MXor)
        }
      }
      emit(c, MAnd)
      emit(c, zeroOf(k))
      emit(c, MClt)
      emit(c, MBrFalse(label = ok))
      emitPanicMessage(c, msg)
      emit(c, MLabel(id = ok))
      emit(c, MLdloc(slot = r))
    }
  }
}

func isUnsignedKind(k: in TPrimKind): Bool {
  match k {
    case TPUInt -> true
    case TPULong -> true
    case _ -> false
  }
}

func isUnsignedTy(t: in Ty): Bool {
  match t {
    case TPrim(k) -> isUnsignedKind(k)
    case _ -> false
  }
}

/// `a + b`, `a - b` and `a * b` on `UInt` or `ULong` with D163's overflow panic, tested as the AST path's rewrite tests it: a
/// carry (the sum is below an operand), a borrow (the minuend is below the subtrahend), and for a product the 64-bit product of
/// two `UInt`s above `UInt.MAX`, or a `ULong` quotient that does not give the other factor back.  Both operands are on the stack.
func lowerCheckedUnsignedArith(c: in LCtx, k: in TPrimKind, op: in IntrinsicOp): Unit {
  val long = match k { case TPULong -> true; case _ -> false }
  val ty = if long { MLong } else { MInt }
  val msg = "arithmetic overflow: " + typeName(k) + " " + opWord(op)
  val b = newLocal(c, ty)
  val a = newLocal(c, ty)
  emit(c, MStloc(slot = b))
  emit(c, MStloc(slot = a))
  val ok = freshLabel(c)
  match op {
    case IoMul -> if long {
      val r = newLocal(c, MLong)
      val failL = freshLabel(c)
      emit(c, MLdloc(slot = a))
      emit(c, MLdloc(slot = b))
      emit(c, MMul)
      emit(c, MStloc(slot = r))
      emit(c, MLdloc(slot = a))
      emit(c, MLdcI8(v = 0i64))
      emit(c, MCeq)
      emit(c, MBrTrue(label = ok))
      emit(c, MLdloc(slot = r))
      emit(c, MLdloc(slot = a))
      emit(c, MDivUn)
      emit(c, MLdloc(slot = b))
      emit(c, MCeq)
      emit(c, MBrTrue(label = ok))
      emit(c, MLabel(id = failL))
      emitPanicMessage(c, msg)
      emit(c, MLabel(id = ok))
      emit(c, MLdloc(slot = r))
    } else {
      val w = newLocal(c, MLong)
      emit(c, MLdloc(slot = a))
      emit(c, MConvU8)
      emit(c, MLdloc(slot = b))
      emit(c, MConvU8)
      emit(c, MMul)
      emit(c, MStloc(slot = w))
      emit(c, MLdloc(slot = w))
      emit(c, MLdcI8(v = 4294967295i64))
      emit(c, MCgt_Un)
      emit(c, MBrFalse(label = ok))
      emitPanicMessage(c, msg)
      emit(c, MLabel(id = ok))
      emit(c, MLdloc(slot = w))
      emit(c, MConvI4)
    }
    case _ -> {
      val r = newLocal(c, ty)
      emit(c, MLdloc(slot = a))
      emit(c, MLdloc(slot = b))
      match op {
        case IoAdd -> emit(c, MAdd)
        case _ -> emit(c, MSub)
      }
      emit(c, MStloc(slot = r))
      match op {
        case IoAdd -> {
          // A carry: the wrapped sum is below an operand.
          emit(c, MLdloc(slot = r))
          emit(c, MLdloc(slot = a))
        }
        case _ -> {
          // A borrow: the minuend is below the subtrahend.
          emit(c, MLdloc(slot = a))
          emit(c, MLdloc(slot = b))
        }
      }
      emit(c, MClt_Un)
      emit(c, MBrFalse(label = ok))
      emitPanicMessage(c, msg)
      emit(c, MLabel(id = ok))
      emit(c, MLdloc(slot = r))
    }
  }
}

func lowerCheckedNeg(c: in LCtx, k: in TPrimKind): Unit {
  val ty = match k { case TPLong -> MLong; case _ -> MInt }
  val a = newLocal(c, ty)
  emit(c, MStloc(slot = a))
  val ok = freshLabel(c)
  emit(c, MLdloc(slot = a))
  match k {
    case TPLong -> emit(c, MLdcI8(v = 0i64 - 9223372036854775807i64 - 1i64))
    case _ -> emit(c, MLdcI4(v = 0 - 2147483647 - 1))
  }
  emit(c, MCeq)
  emit(c, MBrFalse(label = ok))
  emitPanicMessage(c, "arithmetic overflow: " + typeName(k) + " negation")
  emit(c, MLabel(id = ok))
  emit(c, MLdloc(slot = a))
  emit(c, MNeg)
}

/// The arithmetic instruction of `op` on the operands on the stack.
func lowerArith(c: in LCtx, k: in TPrimKind, op: in IntrinsicOp): Unit {
  match k {
    case TPByte -> {
      lowerByteArith(c, op)
      return
    }
    case _ -> ()
  }
  val floating = match k { case TPDouble -> true; case TPFloat -> true; case _ -> false }
  val integer = match k {
    case TPInt -> true
    case TPLong -> true
    case TPUInt -> true
    case TPULong -> true
    case _ -> false
  }
  if integer and c.env.checkedArith and isCheckedOp(op) {
    if isUnsignedKind(k) {
      lowerCheckedUnsignedArith(c, k, op)
    } else {
      lowerCheckedArith(c, k, op)
    }
    return
  }
  match op {
    case IoAdd -> if floating or integer { emit(c, MAdd) } else { fail(c, "addition on " + renderTy(TPrim(kind = k))) }
    case IoSub -> if floating or integer {
      emit(c, MSub)
    } else {
      fail(c, "subtraction on " + renderTy(TPrim(kind = k)))
    }
    case IoMul -> if floating or integer {
      emit(c, MMul)
    } else {
      fail(c, "multiplication on " + renderTy(TPrim(kind = k)))
    }
    case IoDiv -> if isUnsignedKind(k) {
      emit(c, MDivUn)
    } else if floating or integer {
      emit(c, MDiv)
    } else {
      fail(c, "division on " + renderTy(TPrim(kind = k)))
    }
    case IoMod -> if isUnsignedKind(k) {
      emit(c, MRemUn)
    } else if floating or integer {
      emit(c, MRem)
    } else {
      fail(c, "remainder on " + renderTy(TPrim(kind = k)))
    }
    case IoBitAnd -> if integer { emit(c, MAnd) } else { fail(c, "a bit operation on " + renderTy(TPrim(kind = k))) }
    case IoBitOr -> if integer { emit(c, MOr) } else { fail(c, "a bit operation on " + renderTy(TPrim(kind = k))) }
    case IoBitXor -> if integer { emit(c, MXor) } else { fail(c, "a bit operation on " + renderTy(TPrim(kind = k))) }
    case _ -> fail(c, "an arithmetic operator")
  }
  // A `Float` operation is computed in at least 32 bits and rounded back, as the AST path does.
  match k {
    case TPFloat -> emit(c, MConvR4)
    case _ -> ()
  }
}

func isOrdering(op: in IntrinsicOp): Bool {
  match op {
    case IoLt -> true
    case IoLte -> true
    case IoGt -> true
    case IoGte -> true
    case _ -> false
  }
}

/// An operator on two `Byte`s (unsigned values 0..255 on the stack as `int`s), as the AST lowering does it: `+`, `-` and `*` are
/// computed in an `int` and a result outside 0..255 panics in a checked unit (`arithmetic overflow: Byte addition`) or wraps modulo 256 (`conv.u1`, `wrapByteArithMsil`) in an unchecked one; `/` and `%`
/// are unsigned and stay in range (D1143).
func lowerByteArith(c: in LCtx, op: in IntrinsicOp): Unit {
  match op {
    case IoDiv -> emit(c, MDivUn)
    case IoMod -> emit(c, MRemUn)
    case IoAdd -> lowerByteWrapOrCheck(c, op, MAdd)
    case IoSub -> lowerByteWrapOrCheck(c, op, MSub)
    case IoMul -> lowerByteWrapOrCheck(c, op, MMul)
    case _ -> fail(c, "an operator on Byte")
  }
}

func lowerByteWrapOrCheck(c: in LCtx, op: in IntrinsicOp, insn: in MInsn): Unit {
  emit(c, insn)
  if not c.env.checkedArith {
    emit(c, MConvU1)
    return
  }
  val r = newLocal(c, MInt)
  val ok = freshLabel(c)
  emit(c, MStloc(slot = r))
  emit(c, MLdloc(slot = r))
  emit(c, MLdcI4(v = 8))
  emit(c, MShrUn)
  emit(c, MBrFalse(label = ok))
  emitPanicMessage(c, "arithmetic overflow: Byte " + opWord(op))
  emit(c, MLabel(id = ok))
  emit(c, MLdloc(slot = r))
}

/// The comparison of the two operands on the stack, leaving a `Bool`.
func lowerCompare(c: in LCtx, k: in TPrimKind, op: in IntrinsicOp): Unit {
  val floating = match k { case TPDouble -> true; case TPFloat -> true; case _ -> false }
  match k {
    case TPString -> {
      match op {
        case IoEq -> emit(c, MCall(methodToken = c.env.tokens.objectStaticEquals))
        case IoNeq -> {
          emit(c, MCall(methodToken = c.env.tokens.objectStaticEquals))
          emit(c, MLdcI4(v = 1))
          emit(c, MXor)
        }
        case _ -> {
          emit(c, MCall(methodToken = c.env.tokens.stringCompareOrdinal))
          emit(c, MLdcI4(v = 0))
          match op {
            case IoLt -> emit(c, MClt)
            case IoGt -> emit(c, MCgt)
            case IoLte -> {
              emit(c, MCgt)
              emit(c, MLdcI4(v = 1))
              emit(c, MXor)
            }
            case _ -> {
              emit(c, MClt)
              emit(c, MLdcI4(v = 1))
              emit(c, MXor)
            }
          }
        }
      }
    }
    case _ -> match op {
      case IoEq -> emit(c, MCeq)
      case IoNeq -> {
        emit(c, MCeq)
        emit(c, MLdcI4(v = 1))
        emit(c, MXor)
      }
      // `UInt` and `ULong` order unsigned (`clt.un`, `cgt.un`), as the AST lowering's `spellsUnsigned` operands do.
      case IoLt -> if isUnsignedKind(k) { emit(c, MClt_Un) } else { emit(c, MClt) }
      case IoGt -> if isUnsignedKind(k) { emit(c, MCgt_Un) } else { emit(c, MCgt) }
      // `a <= b` is `!(a > b)`; on floating point `cgt.un` is "greater or unordered", so NaN compares false.
      case IoLte -> {
        if floating or isUnsignedKind(k) {
          emit(c, MCgt_Un)
        } else {
          emit(c, MCgt)
        }
        emit(c, MLdcI4(v = 1))
        emit(c, MXor)
      }
      case IoGte -> {
        if floating or isUnsignedKind(k) {
          emit(c, MClt_Un)
        } else {
          emit(c, MClt)
        }
        emit(c, MLdcI4(v = 1))
        emit(c, MXor)
      }
      case _ -> fail(c, "a comparison operator")
    }
  }
}

/// The scalar kind of the value a distinct or range subtype wraps, from its layout.
func distinctPrimKind(d: in TirDistinct): Option[TPrimKind] {
  match d.inner {
    case MInt -> Some(value = if d.isUnsigned { TPUInt } else { TPInt })
    case MLong -> Some(value = if d.isUnsigned { TPULong } else { TPLong })
    case MDouble -> Some(value = TPDouble)
    case MFloat -> Some(value = TPFloat)
    case MByte -> Some(value = TPByte)
    case MString -> Some(value = TPString)
    case MBool -> Some(value = TPBool)
    case MChar -> Some(value = TPChar)
    case _ -> None
  }
}

/// The distinct or range subtype `t` as the code generator laid it out, or None for any other type (no failure).
func distinctOfTy(c: in LCtx, t: in Ty): Option[TirDistinct] {
  match t {
    case TNamed(sym, targs) -> if targs.count != 0 {
      None
    } else {
      match nominalClassOf(c.env, sym) {
        case Some(MClass(cls)) -> c.env.distinct(cls)
        case _ -> None
      }
    }
    case _ -> None
  }
}

/// `v`, a value of a distinct or range subtype with a scalar underlying type, as that scalar: the unwrap (a read of the `value`
/// field) the AST lowering applies before an operator, `toString` or `println`.  None for any other value.
func distinctUnwrapped(c: in LCtx, v: in TExpr): Option[(TirDistinct, TExpr)] {
  val d = match distinctOfTy(c, v.ty) { case Some(d) -> d; case None -> return None }
  val k = match distinctPrimKind(d) { case Some(k) -> k; case None -> return None }
  val sym = match v.ty { case TNamed(s, _) -> s; case _ -> return None }
  Some(
    value = (
      d,
      TExpr(
        id = v.id,
        ty = TPrim(kind = k),
        span = v.span,
        kind = XConvert(kind = CvUnwrapDistinct(sym), inner = v)
      )
    )
  )
}

/// The distinct or range subtypes `t` is built from, outermost first (`type Wrapped = Cents` over `type Cents = Long` is two);
/// empty for any other type.
func distinctChain(c: in LCtx, t: in Ty): List[TirDistinct] {
  val chain: List[TirDistinct] = newList()
  var cur = distinctOfTy(c, t)
  var more = true
  while more {
    match cur {
      case Some(d) -> {
        chain.add(d)
        cur = match d.inner { case MClass(cls) -> c.env.distinct(cls); case _ -> None }
      }
      case None -> more = false
    }
  }
  chain
}

/// The tail of a compound assignment whose current value, of type `ty`, is on the stack: the operand and the operation.  A
/// distinct or range target unwraps the current value and the operand through every level, operates on the scalar underneath
/// (`String +=` concatenates), and wraps the result back through each `from` (a range violation panics there).  False, after a
/// counted failure, for a type it does not operate on.
func emitCompoundTail(c: in LCtx, ty: in Ty, value: in TExpr, ahead: in Int, op: in AssignKind): Bool {
  val chain = distinctChain(c, ty)
  val k = if chain.count > 0 {
    match distinctPrimKind(chain[chain.count - 1]) {
      case Some(k) -> k
      case None -> {
        fail(c, "a compound assignment on " + showTy(c, ty))
        return false
      }
    }
  } else {
    match primOf(c, ty, "a compound assignment") {
      case Some(k) -> k
      case None -> return false
    }
  }
  if k == TPBool or k == TPChar or (k == TPString and op != AkAdd) {
    fail(c, "a compound assignment on " + showTy(c, ty))
    return false
  }
  for d in chain {
    emit(c, MLdfld(fieldToken = d.valueTok))
  }
  lowerExprAhead(c, value, ahead)
  if chain.count > 0 {
    val operand = distinctChain(c, value.ty)
    if operand.count != chain.count {
      fail(c, "a compound assignment of " + showTy(c, value.ty) + " to a distinct type")
      return false
    }
    for d in operand {
      emit(c, MLdfld(fieldToken = d.valueTok))
    }
  }
  if k == TPString {
    emit(c, MCall(methodToken = c.env.tokens.concat2))
  } else {
    val iop = match op {
      case AkAdd -> IoAdd
      case AkSub -> IoSub
      case AkMul -> IoMul
      case AkDiv -> IoDiv
      case _ -> IoMod
    }
    lowerArith(c, k, iop)
  }
  var i = chain.count - 1
  while i >= 0 {
    emit(c, MCall(methodToken = chain[i].fromTok))
    i = i - 1
  }
  true
}

/// `x` without the range check the builder wrote around it where the other operand's refined type was wanted: an operator acts on
/// the values and the AST path checks no operand of one (a comparison with a literal outside the range is how a bound is tested).
func withoutRangeCheck(x: in TExpr): TExpr {
  match x.kind {
    case XConvert(k, inner) -> match k { case CvRangeCheck -> inner; case _ -> x }
    case _ -> x
  }
}

/// `t` as the type an operator acts on: a refined number is its underlying type.
func withoutRefinement(t: in Ty): Ty {
  match t {
    case TRefined(u, _, _, _, _, _) -> u
    case _ -> t
  }
}

/// A record a derived operator applies to and the kind of each of its fields.
record DerivedLayout {
  rec: TirRecord
  kinds: List[TPrimKind]
}

/// The layout and field kinds of the record type `t` a derived operator (`@derive(Add, Sub)`: a homogeneous numeric record, language reference
/// section on derives) applies to, or `None` when `t` is not such a record.
func derivedRecordLayout(c: in LCtx, t: in Ty): Option[DerivedLayout] {
  val sym = match t { case TNamed(sym, args) -> if args.count == 0 { sym } else { return None }; case _ -> return None }
  val r = match mapGet(c.env.records, sym.id) { case Some(r) -> r; case None -> return None }
  val tys = match mapGet(c.env.recordFieldTys, sym.id) { case Some(x) -> x; case None -> return None }
  if tys.count != r.fields.count or tys.count == 0 {
    return None
  }
  val kinds: List[TPrimKind] = newList()
  for ft in tys {
    match ft {
      case TPrim(TPInt) -> kinds.add(TPInt)
      case TPrim(TPLong) -> kinds.add(TPLong)
      case TPrim(TPDouble) -> kinds.add(TPDouble)
      case TPrim(TPFloat) -> kinds.add(TPFloat)
      case _ -> return None
    }
  }
  Some(value = DerivedLayout(rec = r, kinds = kinds))
}

/// The two records on the stack (the left one below) combined field by field with `op`, left on the stack as a new record, as the JVM
/// lowering does.
func emitDerivedRecordArith(c: in LCtx, layout: in DerivedLayout, op: in IntrinsicOp): Unit {
  val r = layout.rec
  val kinds = layout.kinds
  val recTy = MClass(className = r.className)
  val a = newLocal(c, recTy)
  val b = newLocal(c, recTy)
  emit(c, MStloc(slot = b))
  emit(c, MStloc(slot = a))
  var i = 0
  while i < r.fields.count {
    emit(c, MLdloc(slot = a))
    emit(c, MLdfld(fieldToken = r.fields[i].token))
    emit(c, MLdloc(slot = b))
    emit(c, MLdfld(fieldToken = r.fields[i].token))
    lowerArith(c, kinds[i], op)
    i = i + 1
  }
  emit(c, MNewobj(ctorToken = r.ctor))
}

/// `a op b` of a record with a derived operator.  False, with nothing emitted, when the operands are not such a record.
func lowerDerivedRecordArith(c: in LCtx, vals: in List[TExpr], op: in IntrinsicOp): Bool {
  if not tyEq(vals[0].ty, vals[1].ty) {
    return false
  }
  val layout = match derivedRecordLayout(c, vals[0].ty) { case Some(l) -> l; case None -> return false }
  lowerExpr(c, vals[0])
  lowerExprAhead(c, vals[1], 1)
  emitDerivedRecordArith(c, layout, op)
  true
}

func isInterfaceTy(env: in TirLowerEnv, t: in Ty): Bool {
  match t {
    case TNamed(sym, _) -> env.interfaceSyms.containsKey(sym.id)
    case _ -> false
  }
}

/// Whether `==` on two values of type `t` the earlier cases did not claim is reference identity: a class, or an instance of a generic record
/// or opaque type, which is a reference type too (`Cell[Int]`, #10425).  A generic union or host generic type is not: a union is structural
/// and a host instance may be a value type.
func comparesByReference(c: in LCtx, t: in Ty): Bool {
  match msilTyOf(c.env, t) {
    case Some(MClass(_)) -> true
    case Some(MGenericInst(_, _, _)) -> isGenericReference(c, t)
    case Some(MGenericInstByName(_, _)) -> isGenericReference(c, t)
    case _ -> false
  }
}

func isGenericReference(c: in LCtx, t: in Ty): Bool {
  match t {
    case TNamed(sym, targs) -> isSome(valueInstOf(c.env, sym, targs)) or
      match c.env.externOf(sym.id) { case ExGenericRecord(_) -> true; case _ -> false }
    case _ -> false
  }
}

func lowerBinary(c: in LCtx, vals0: in List[TExpr], op: in IntrinsicOp, compare: in Bool): Unit {
  val vals: List[TExpr] = newList()
  for v in vals0 {
    vals.add(withoutRangeCheck(v))
  }
  if vals.count != 2 {
    fail(c, "a malformed binary operator")
    return
  }
  // An operator on distinct or range subtypes acts on the underlying values; an arithmetic result is wrapped again through
  // `from`, which re-checks a range (D1203).
  match distinctUnwrapped(c, vals[0]) {
    case Some((d, u0)) -> {
      match distinctUnwrapped(c, vals[1]) {
        case Some((_, u1)) -> if tyEq(vals[0].ty, vals[1].ty) {
          val unwrapped: List[TExpr] = newList()
          unwrapped.add(u0)
          unwrapped.add(u1)
          lowerBinary(c, unwrapped, op, compare)
          if not compare {
            emit(c, MCall(methodToken = d.fromTok))
          }
        } else {
          fail(c, "an operator on operands of different types: " + showTy(c, vals[0].ty) + " and " + showTy(c, vals[1].ty))
        }
        case None -> fail(c, "an operator on " + showTy(c, vals[0].ty) + " and " + showTy(c, vals[1].ty))
      }
      return
    }
    case None -> ()
  }
  // `==` and `!=` on two interface values use the value's own equality (D1647): `Object.Equals`, which a value record and a union case
  // override to compare by value and every identity type inherits.
  if compare and (op == IoEq or op == IoNeq) and tyEq(vals[0].ty, vals[1].ty) and isInterfaceTy(c.env, vals[0].ty) {
    lowerExpr(c, vals[0])
    lowerExprAhead(c, vals[1], 1)
    emit(c, MCall(methodToken = c.env.tokens.objectStaticEquals))
    if op == IoNeq {
      emit(c, MLdcI4(v = 1))
      emit(c, MXor)
    }
    return
  }
  // `==` and `!=` on two slices compare the references (#8218: a slice is immutable and shared).
  match vals[0].ty {
    case TSlice(_) -> if tyEq(vals[0].ty, vals[1].ty) and (op == IoEq or op == IoNeq) {
      lowerExpr(c, vals[0])
      lowerExprAhead(c, vals[1], 1)
      emit(c, MCeq)
      if op == IoNeq {
        emit(c, MLdcI4(v = 1))
        emit(c, MXor)
      }
      return
    }
    case _ -> ()
  }
  if not compare and lowerDerivedRecordArith(c, vals, op) {
    return
  }
  val isEnum = match vals[0].ty { case TNamed(sym, _) -> isEnumSym(c.env, sym.id); case _ -> false }
  if isEnum and tyEq(vals[0].ty, vals[1].ty) {
    match op {
      case IoEq -> {
        lowerExpr(c, vals[0])
        lowerExprAhead(c, vals[1], 1)
        emit(c, MCeq)
        return
      }
      case IoNeq -> {
        lowerExpr(c, vals[0])
        lowerExprAhead(c, vals[1], 1)
        emit(c, MCeq)
        emit(c, MLdcI4(v = 1))
        emit(c, MXor)
        return
      }
      case _ -> ()
    }
  }
  // `==` and `!=` on two `List`s of scalars, strings or unions compare element by element (D172's relation).
  match msilTyOf(c.env, vals[0].ty) {
    case Some(MConcreteList(el)) -> if isHostListTy(vals[0].ty) and tyEq(vals[0].ty, vals[1].ty) and (op == IoEq or op == IoNeq) {
      if listElemEqualable(c.env, listElemTyOf(vals[0].ty), el) {
        lowerExpr(c, vals[0])
        lowerExprAhead(c, vals[1], 1)
        lowerListEq(c, el)
        if op == IoNeq {
          emit(c, MLdcI4(v = 1))
          emit(c, MXor)
        }
      } else if not lowerStructuralEq(c, vals, msilTyOf(c.env, vals[0].ty), op == IoNeq) {
        fail(c, "an operator on a List of " + msilTypeKey(el))
      }
      return
    }
    case _ -> ()
  }
  // `==` and `!=` on two tuples, sets and maps are structural (D172).
  match msilTyOf(c.env, vals[0].ty) {
    case Some(t) -> if (op == IoEq or op == IoNeq) and tyEq(vals[0].ty, vals[1].ty) and isStructuralCollTy(t) {
      if lowerStructuralEq(c, vals, Some(value = t), op == IoNeq) {
        return
      }
    }
    case None -> ()
  }
  // `==` and `!=` on values of the type parameter of the enclosing generic type are `Object.Equals` over the two boxed values (a real box for a
  // value-type instantiation, a no-op for a reference type), as the AST lowering compares them.
  match typeParamBox(msilTyOf(c.env, vals[0].ty)) {
    case Some(box) -> if tyEq(vals[0].ty, vals[1].ty) and (op == IoEq or op == IoNeq) {
      lowerExpr(c, vals[0])
      emit(c, box)
      lowerExprAhead(c, vals[1], 1)
      emit(c, box)
      emit(c, MCall(methodToken = c.env.tokens.objectStaticEquals))
      if op == IoNeq {
        emit(c, MLdcI4(v = 1))
        emit(c, MXor)
      }
      return
    }
    case _ -> ()
  }
  // `==` and `!=` on a host value type of the same type (a host enum such as `SslPolicyErrors`, a `Guid`) are `Object.Equals` over the two
  // boxed values, as the AST lowering compares them.
  val hostValue = match msilTyOf(c.env, vals[0].ty) {
    case Some(MValueTypeRef(code, fqn)) -> Some(value = MValueTypeRef(typeRefCode = code, clrFqn = fqn))
    case _ -> None
  }
  match hostValue {
    case Some(vt) -> if tyEq(vals[0].ty, vals[1].ty) and (op == IoEq or op == IoNeq) {
      lowerExpr(c, vals[0])
      emitBoxForErased(c, vt)
      lowerExprAhead(c, vals[1], 1)
      emitBoxForErased(c, vt)
      emit(c, MCall(methodToken = c.env.tokens.objectStaticEquals))
      if op == IoNeq {
        emit(c, MLdcI4(v = 1))
        emit(c, MXor)
      }
      return
    }
    case None -> ()
  }
  // `==` and `!=` on a union of the unit are structural: `Object.Equals` over the `Equals` override every case class carries, as
  // the AST lowering compares them (D1136).
  val isUnion = match vals[0].ty {
    case TNamed(sym, targs) -> targs.count == 0 and isSome(unionClassOf(c.env, sym.id))
    case _ -> false
  }
  if isUnion and tyEq(vals[0].ty, vals[1].ty) {
    match op {
      case IoEq -> {
        lowerExpr(c, vals[0])
        lowerExprAhead(c, vals[1], 1)
        emit(c, MCall(methodToken = c.env.tokens.objectStaticEquals))
        return
      }
      case IoNeq -> {
        lowerExpr(c, vals[0])
        lowerExprAhead(c, vals[1], 1)
        emit(c, MCall(methodToken = c.env.tokens.objectStaticEquals))
        emit(c, MLdcI4(v = 1))
        emit(c, MXor)
        return
      }
      case _ -> ()
    }
  }
  // `==` and `!=` on an instance of a generic union (`Option[Int]`) are structural, as on a union of the unit: `Object.Equals` over the `Equals`
  // override every case class carries.
  if compare and (op == IoEq or op == IoNeq) and tyEq(vals[0].ty, vals[1].ty) {
    val isGenericUnion = match vals[0].ty {
      case TNamed(sym, targs) -> targs.count > 0 and
        match c.env.externOf(sym.id) {
          case ExGenericUnion(_) -> true
          case _ -> false
        }
      case _ -> false
    }
    if isGenericUnion {
      lowerExpr(c, vals[0])
      lowerExprAhead(c, vals[1], 1)
      emit(c, MCall(methodToken = c.env.tokens.objectStaticEquals))
      if op == IoNeq {
        emit(c, MLdcI4(v = 1))
        emit(c, MXor)
      }
      return
    }
  }
  // `==` and `!=` on a record the checker left as an operator (a record with a `var` field that does not derive `Equals`, an opaque or protected
  // type) compare identity: the structural ones were rewritten to calls of their `equals` before the typed IR (D164, D1442).
  if compare and (op == IoEq or op == IoNeq) and tyEq(vals[0].ty, vals[1].ty) and comparesByReference(c, vals[0].ty) {
    lowerExpr(c, vals[0])
    lowerExprAhead(c, vals[1], 1)
    emit(c, MCeq)
    if op == IoNeq {
      emit(c, MLdcI4(v = 1))
      emit(c, MXor)
    }
    return
  }
  // C pointers compare by address (D1162).
  if compare and (op == IoEq or op == IoNeq) {
    match (msilTyOf(c.env, vals[0].ty), msilTyOf(c.env, vals[1].ty)) {
      case (Some(MNativeInt), Some(MNativeInt)) -> {
        lowerExpr(c, vals[0])
        lowerExprAhead(c, vals[1], 1)
        emit(c, MCeq)
        if op == IoNeq {
          emit(c, MLdcI4(v = 1))
          emit(c, MXor)
        }
        return
      }
      case _ -> ()
    }
  }
  // `==` and `!=` on two arrays of one fixed length compare the elements pairwise (D167).
  match vals[0].ty {
    case TArray(_, _) -> if compare and (op == IoEq or op == IoNeq) and tyEq(vals[0].ty, vals[1].ty) {
      lowerArrayEq(c, vals, op == IoNeq)
      return
    }
    case _ -> ()
  }
  val k = match primOf(c, vals[0].ty, "an operator") { case Some(k) -> k; case None -> return }
  // `s + x` with a scalar `x` is the concatenation of `s` and `x.toString()`, as the AST lowering's `+` on a `String` does (D1145).
  if not compare and k == TPString and op == IoAdd and not tyEq(vals[0].ty, vals[1].ty) {
    val rhsTy = match distinctUnwrapped(c, vals[1]) {
      case Some((_, u)) -> u.ty
      case None -> withoutRefinement(vals[1].ty)
    }
    match rhsTy {
      case TPrim(TPUnit) -> ()
      // A distinct type or range subtype of a scalar renders as the scalar (D1442).
      case TPrim(_) -> {
        lowerExpr(c, vals[0])
        c.pending[0] = c.pending[0] + 1
        lowerToString(c, vals[1])
        c.pending[0] = c.pending[0] - 1
        emit(c, MCall(methodToken = c.env.tokens.concat2))
        return
      }
      case _ -> ()
    }
  }
  if not tyEq(withoutRefinement(vals[0].ty), withoutRefinement(vals[1].ty)) {
    fail(c, "an operator on operands of different types: " + showTy(c, vals[0].ty) + " and " + showTy(c, vals[1].ty))
    return
  }
  if not compare {
    match k {
      case TPString -> match op {
        case IoAdd -> {
          lowerExpr(c, vals[0])
          lowerExprAhead(c, vals[1], 1)
          emit(c, MCall(methodToken = c.env.tokens.concat2))
        }
        case _ -> fail(c, "an arithmetic operator on String")
      }
      // `xor` of two `Bool`s is the exclusive or of their 0 and 1 (D1442); `and` and `or` are the short-circuit forms.
      case TPBool -> if op == IoBitXor {
        lowerExpr(c, vals[0])
        lowerExprAhead(c, vals[1], 1)
        emit(c, MXor)
      } else {
        fail(c, "an arithmetic operator on Bool")
      }
      case TPChar -> fail(c, "an arithmetic operator on Char")
      case _ -> {
        lowerExpr(c, vals[0])
        lowerExprAhead(c, vals[1], 1)
        lowerArith(c, k, op)
      }
    }
    return
  }
  val ordered = isOrdering(op)
  match k {
    case TPBool -> if ordered { fail(c, "an ordering of Bool"); return }
    case _ -> ()
  }
  lowerExpr(c, vals[0])
  lowerExprAhead(c, vals[1], 1)
  lowerCompare(c, k, op)
}

func lowerPrint(c: in LCtx, name: in String, vals: in List[TExpr]): Unit {
  if vals.count == 0 {
    if name == "println" {
      emit(c, MLdStr(token = c.env.internString("")))
      emit(c, MCall(methodToken = c.env.tokens.writeLineStr))
    } else {
      fail(c, "a print with no argument")
    }
    return
  }
  if vals.count != 1 {
    fail(c, "a malformed " + name)
    return
  }
  match distinctUnwrapped(c, vals[0]) {
    case Some((_, u)) -> {
      val unwrapped: List[TExpr] = newList()
      unwrapped.add(u)
      lowerPrint(c, name, unwrapped)
      return
    }
    case None -> ()
  }
  val v = vals[0]
  // A host value (`TimeSpan`, `DateTime`) prints as its `toString` (D1442).
  match v.ty {
    case TExtern(_) -> {
      lowerToString(c, v)
      emit(c, MCall(methodToken = if name == "println" { c.env.tokens.writeLineStr } else { c.env.tokens.writeStr }))
      return
    }
    case _ -> ()
  }
  val k = match primOf(c, v.ty, name) { case Some(k) -> k; case None -> return }
  if name == "println" and (k == TPDouble or k == TPFloat or k == TPUInt or k == TPULong) {
    lowerToString(c, v)
    emit(c, MCall(methodToken = c.env.tokens.writeLineStr))
  } else if name == "println" {
    lowerExpr(c, v)
    match k {
      case TPString -> emit(c, MCall(methodToken = c.env.tokens.writeLineStr))
      case TPInt -> emit(c, MCall(methodToken = c.env.tokens.writeLineInt))
      // A `Byte` is its unsigned value in an `int32`, which `Console.WriteLine(int)` prints as it is.
      case TPByte -> emit(c, MCall(methodToken = c.env.tokens.writeLineInt))
      case TPLong -> emit(c, MCall(methodToken = c.env.tokens.writeLineLong))
      case TPChar -> emit(c, MCall(methodToken = c.env.tokens.writeLineChar))
      case TPBool -> {
        // Lowercase "true" and "false", not `Console.WriteLine(bool)`'s (#5552).
        val falseL = freshLabel(c)
        val afterL = freshLabel(c)
        emit(c, MBrFalse(label = falseL))
        emit(c, MLdStr(token = c.env.internString("true")))
        emit(c, MBr(label = afterL))
        emit(c, MLabel(id = falseL))
        c.dead[0] = false
        emit(c, MLdStr(token = c.env.internString("false")))
        emit(c, MLabel(id = afterL))
        c.dead[0] = false
        emit(c, MCall(methodToken = c.env.tokens.writeLineStr))
      }
      case _ -> fail(c, "println of " + renderTy(v.ty))
    }
  } else if name == "print" {
    match k {
      case TPString -> {
        lowerExpr(c, v)
        emit(c, MCall(methodToken = c.env.tokens.writeStr))
      }
      // Any other scalar prints as its `toString`, as `println` renders it (D1442).
      case TPUnit -> fail(c, "print of " + renderTy(v.ty))
      case _ -> {
        lowerToString(c, v)
        emit(c, MCall(methodToken = c.env.tokens.writeStr))
      }
    }
  }
}

/// The instruction of a numeric conversion method (`x.toLong()`), as the AST lowering emits it.
/// The instruction of an `Int` or `Long` bitwise method (`and`, `or`, `xor`, `shl`, `shr`).
func bitwiseBuiltin(name: in String): Option[MInsn] {
  if name == "Int.and" or name == "Long.and" or name == "UInt.and" or name == "ULong.and" or name == "hostEnum.and" {
    Some(value = MAnd)
  } else if name == "Int.or" or name == "Long.or" or name == "UInt.or" or name == "ULong.or" or name == "hostEnum.or" {
    Some(value = MOr)
  } else if name == "Int.xor" or name == "Long.xor" or name == "UInt.xor" or name == "ULong.xor" or name == "hostEnum.xor" {
    Some(value = MXor)
  } else if name == "Int.shl" or name == "Long.shl" or name == "UInt.shl" or name == "ULong.shl" or name == "hostEnum.shl" {
    Some(value = MShl)
  } else if name == "Int.shr" or name == "Long.shr" or name == "hostEnum.shr" {
    Some(value = MShr)
  } else if name == "UInt.shr" or name == "ULong.shr" {
    // An unsigned receiver shifts logically (docs/01 section 5).
    Some(value = MShrUn)
  } else {
    None
  }
}

func convBuiltin(name: in String): Option[MInsn] {
  if name == "Int.toLong" or name == "Double.toLong" or name == "Float.toLong" or name == "Byte.toLong" or name == "Char.toLong" or name == "Nat.toLong" {
    Some(value = MConvI8)
  } else if name == "Int.toDouble" or name == "Long.toDouble" or name == "Float.toDouble" or name == "Byte.toDouble" or name == "Char.toDouble" or name == "Nat.toDouble" {
    Some(value = MConvR8)
  } else if name == "Int.toFloat" or name == "Long.toFloat" or name == "Double.toFloat" or name == "Byte.toFloat" or name == "Char.toFloat" or name == "Nat.toFloat" {
    Some(value = MConvR4)
  } else if name == "Long.toInt" or name == "Double.toInt" or name == "Float.toInt" or name == "Char.toInt" or name == "Nat.toInt" {
    Some(value = MConvI4)
  } else if name == "Int.toByte" or name == "Long.toByte" or name == "Char.toByte" {
    // Wraps modulo 256, as the AST lowering's `conv.u1` does.
    Some(value = MConvU1)
  } else if name == "UInt.toULong" or name == "Byte.toULong" {
    // The zero-extending widening of the unsigned chain (#7805).
    Some(value = MConvU8)
  } else {
    None
  }
}

/// The `String` of the scalar value `v`, as the AST lowering renders it: `true` and `false` in lowercase, floating point
/// in the invariant culture, the other scalars through `Object.ToString()` of the boxed value.
func lowerToString(c: in LCtx, v: in TExpr): Unit {
  match v.ty {
    // A value that never exists (`"${Err(error = e)?}"`): the operand ends the path and there is nothing to render (D1453).
    case TNever -> {
      lowerExpr(c, v)
      if not isDead(c) {
        emit(c, MLdNull)
        emit(c, MThrow)
      }
      return
    }
    case TPrim(TPUnit) -> {
      // The operand runs for its effects before the text is pushed, as the AST lowering has it.
      lowerExpr(c, v)
      if not isDead(c) {
        emit(c, MLdStr(token = c.env.internString("()")))
      }
      return
    }
    case _ -> ()
  }
  match distinctUnwrapped(c, v) {
    case Some((_, u)) -> {
      lowerToString(c, u)
      return
    }
    case None -> ()
  }
  // A value of the type parameter of the enclosing generic type: boxed through its VAR TypeSpec and rendered by `Object.ToString()`, `()` for
  // a `null`, as the AST lowering does.
  match typeParamBox(msilTyOf(c.env, v.ty)) {
    case Some(box) -> {
      lowerExpr(c, v)
      emit(c, box)
      val nonNull = freshLabel(c)
      val after = freshLabel(c)
      emit(c, MDup)
      emit(c, MBrTrue(label = nonNull))
      emit(c, MPop)
      emit(c, MLdStr(token = c.env.internString("()")))
      emit(c, MBr(label = after))
      emit(c, MLabel(id = nonNull))
      c.dead[0] = false
      emit(c, MCallvirt(methodToken = c.env.tokens.objToString))
      emit(c, MLabel(id = after))
      return
    }
    case _ -> ()
  }
  match v.ty {
    case TExtern(_) -> {
      lowerHostValueToString(c, v)
      return
    }
    case _ -> ()
  }
  val k = match primOf(c, v.ty, "toString") { case Some(k) -> k; case None -> return }
  lowerExpr(c, v)
  match k {
    case TPString -> ()
    // A `Byte` is its unsigned value in an `int32`, which renders as the `Int` of the same digits.
    case TPInt -> {
      emit(c, MBox(typeToken = c.env.tokens.boxInt))
      emit(c, MCallvirt(methodToken = c.env.tokens.objToString))
    }
    case TPByte -> {
      emit(c, MBox(typeToken = c.env.tokens.boxInt))
      emit(c, MCallvirt(methodToken = c.env.tokens.objToString))
    }
    case TPLong -> {
      emit(c, MBox(typeToken = c.env.tokens.boxLong))
      emit(c, MCallvirt(methodToken = c.env.tokens.objToString))
    }
    // An unsigned value is boxed as `UInt32` or `UInt64` so that `Object.ToString()` reads it unsigned (D-progress-1006).
    case TPUInt -> {
      if c.env.tokens.boxUInt == 0 {
        fail(c, "toString of UInt")
        return
      }
      emit(c, MBox(typeToken = c.env.tokens.boxUInt))
      emit(c, MCallvirt(methodToken = c.env.tokens.objToString))
    }
    case TPULong -> {
      if c.env.tokens.boxULong == 0 {
        fail(c, "toString of ULong")
        return
      }
      emit(c, MBox(typeToken = c.env.tokens.boxULong))
      emit(c, MCallvirt(methodToken = c.env.tokens.objToString))
    }
    case TPChar -> {
      emit(c, MBox(typeToken = c.env.tokens.boxChar))
      emit(c, MCallvirt(methodToken = c.env.tokens.objToString))
    }
    case TPBool -> {
      val falseL = freshLabel(c)
      val afterL = freshLabel(c)
      emit(c, MBrFalse(label = falseL))
      emit(c, MLdStr(token = c.env.internString("true")))
      emit(c, MBr(label = afterL))
      emit(c, MLabel(id = falseL))
      emit(c, MLdStr(token = c.env.internString("false")))
      emit(c, MLabel(id = afterL))
      c.dead[0] = false
    }
    case TPDouble -> {
      val slot = newLocal(c, MDouble)
      emit(c, MStloc(slot = slot))
      emit(c, MLdloca(slot = slot))
      emit(c, MCall(methodToken = c.env.tokens.invariantCulture))
      emit(c, MCall(methodToken = c.env.tokens.doubleToStringInv))
    }
    case TPFloat -> {
      val slot = newLocal(c, MFloat)
      emit(c, MStloc(slot = slot))
      emit(c, MLdloca(slot = slot))
      emit(c, MCall(methodToken = c.env.tokens.invariantCulture))
      emit(c, MCall(methodToken = c.env.tokens.singleToStringInv))
    }
    case _ -> lowerHostValueToString(c, v)
  }
}

/// `toString` of a host value type, as the AST lowering renders it (`emitStackValueToStringMsil`): a `DateTime` in the ISO round-trip
/// form (`ToString("o")`), any other host value type through `IFormattable.ToString(null, InvariantCulture)` when it has one, so that a
/// `Decimal` reads the same under every culture, and `Object.ToString()` otherwise.
func lowerHostValueToString(c: in LCtx, v: in TExpr): Unit {
  val t = match msilTyOf(c.env, v.ty) {
    case Some(t) -> t
    case None -> {
      fail(c, "toString of " + renderTy(v.ty))
      return
    }
  }
  // A generic host struct is held boxed as `object` (D1465): its own `ToString`.
  val isGenericHost = match v.ty { case TExtern(h) -> h.args.count > 0; case _ -> false }
  if t == MObject and isGenericHost {
    lowerExpr(c, v)
    emit(c, MCallvirt(methodToken = c.env.tokens.objToString))
    return
  }
  val isDateTime = match t { case MValueTypeRef(_, fqn) -> fqn == "System.DateTime"; case _ -> false }
  val isValue = match t { case MValueTypeRef(_, _) -> true; case _ -> false }
  if (not isValue) or c.env.tokens.dateTimeToStringO == 0 or c.env.tokens.iformattableType == 0 {
    fail(c, "toString of " + renderTy(v.ty))
    return
  }
  lowerExpr(c, v)
  if isDateTime {
    val slot = newLocal(c, t)
    emit(c, MStloc(slot = slot))
    emit(c, MLdloca(slot = slot))
    emit(c, MLdStr(token = c.env.internString("o")))
    emit(c, MCall(methodToken = c.env.tokens.dateTimeToStringO))
    return
  }
  emitBoxForErased(c, t)
  val fmt = freshLabel(c)
  val after = freshLabel(c)
  emit(c, MDup)
  emit(c, MIsinst(typeToken = c.env.tokens.iformattableType))
  emit(c, MBrTrue(label = fmt))
  emit(c, MCallvirt(methodToken = c.env.tokens.objToString))
  emit(c, MBr(label = after))
  emit(c, MLabel(id = fmt))
  // The `br after` above ended the straight-line path, which marks the code dead; `fmt` is a branch target, so it is live again.
  c.dead[0] = false
  emit(c, MCastclass(typeToken = c.env.tokens.iformattableType))
  emit(c, MLdNull)
  emit(c, MCall(methodToken = c.env.tokens.invariantCulture))
  emit(c, MCallvirt(methodToken = c.env.tokens.iformattableToString))
  emit(c, MLabel(id = after))
}

/// The `List` members the builder records by name (`List.count`, `List.add`, ...): the `List<T>` calls of the AST lowering.
/// True when `name` is one and was lowered.
func lowerListBuiltin(c: in LCtx, name: in String, vals: in List[TExpr]): Bool {
  if not Str.startsWith(name, "List.") or vals.count == 0 {
    return false
  }
  val el = match listElemTy(c.env, vals[0].ty) { case Some(el) -> el; case None -> return false }
  val m = Str.substring(name, 5)
  if m == "count" and vals.count == 1 {
    lowerExpr(c, vals[0])
    emit(c, MListOp(op = LoGetCount, elemTy = el))
    return true
  }
  if m == "add" and vals.count == 2 {
    lowerExpr(c, vals[0])
    lowerElem(c, el, vals[1], 1)
    emit(c, MListOp(op = LoAdd, elemTy = el))
    return true
  }
  if m == "add" and vals.count == 3 {
    lowerExpr(c, vals[0])
    lowerExprAhead(c, vals[1], 1)
    lowerElem(c, el, vals[2], 2)
    emit(c, MListOp(op = LoInsert, elemTy = el))
    return true
  }
  if m == "set" and vals.count == 3 {
    lowerExpr(c, vals[0])
    lowerExprAhead(c, vals[1], 1)
    lowerElem(c, el, vals[2], 2)
    emit(c, MListOp(op = LoSetItem, elemTy = el))
    return true
  }
  if m == "contains" and vals.count == 2 {
    lowerExpr(c, vals[0])
    lowerElem(c, el, vals[1], 1)
    emit(c, MListOp(op = LoContains, elemTy = el))
    return true
  }
  // `xs.indexOf(x)` and `xs.lastIndexOf(x)`: `-1` when absent, as `List<T>.IndexOf` gives it (D1244).
  if (m == "indexOf" or m == "lastIndexOf") and vals.count == 2 {
    lowerExpr(c, vals[0])
    lowerElem(c, el, vals[1], 1)
    emit(c, MListOp(op = if m == "indexOf" { LoIndexOf } else { LoLastIndexOf }, elemTy = el))
    return true
  }
  if m == "clear" and vals.count == 1 and c.env.tokens.ilistClear != 0 {
    lowerExpr(c, vals[0])
    emit(c, MCastclass(typeToken = c.env.tokens.ilistCast))
    emit(c, MCallvirt(methodToken = c.env.tokens.ilistClear))
    return true
  }
  if m == "removeAt" and vals.count == 2 {
    lowerExpr(c, vals[0])
    lowerExprAhead(c, vals[1], 1)
    emit(c, MListOp(op = LoRemoveAt, elemTy = el))
    return true
  }
  // `xs.remove(x)`: the first equal element, and whether there was one (`List<T>.Remove`).
  if m == "remove" and vals.count == 2 {
    lowerExpr(c, vals[0])
    lowerElem(c, el, vals[1], 1)
    emit(c, MListOp(op = LoRemove, elemTy = el))
    return true
  }
  // `xs.toList()`: a shallow copy, `GetRange(0, Count)` (D918).
  if m == "toList" and vals.count == 1 {
    val list = newLocal(c, MConcreteList(elemTy = el))
    lowerExpr(c, vals[0])
    emit(c, MStloc(slot = list))
    emit(c, MLdloc(slot = list))
    emit(c, MLdcI4(v = 0))
    emit(c, MLdloc(slot = list))
    emit(c, MListOp(op = LoGetCount, elemTy = el))
    emit(c, MListOp(op = LoGetRange, elemTy = el))
    return true
  }
  false
}

/// Lowers `v` as an element of a `List` whose element type is `el`: its type must be the element type.
func lowerElem(c: in LCtx, el: in MsilType, v: in TExpr, ahead: in Int): Unit {
  // A `Unit` element runs for its effects and is stored as `null` (D1456).
  if isUnitTy(v.ty) and el == MObject {
    lowerExprAhead(c, v, ahead)
    if not isDead(c) {
      emit(c, MLdNull)
    }
    return
  }
  match msilTyOf(c.env, v.ty) {
    case Some(t) -> if t != el {
      // A collection of erased elements (a map with a tuple in a position, D1466) holds each as `object`: a scalar is boxed on the way in.
      if el == MObject and not isUnitTy(v.ty) {
        lowerExprAhead(c, v, ahead)
        if not isDead(c) {
          emitBoxForErased(c, t)
        }
        return
      }
      fail(c, "a list element whose type is not the list's")
      return
    }
    case None -> {
      fail(c, "a list element of type " + showTy(c, v.ty))
      return
    }
  }
  lowerExprAhead(c, v, ahead)
}

/// The `Map` members the builder records by name, as the `Dictionary` operations of the AST lowering: `add` and `set` are
/// `set_Item` (insert or replace on every target, docs/01), `remove` says whether the key was present. True when `name` is one.
func lowerMapBuiltin(c: in LCtx, name: in String, vals: in List[TExpr]): Bool {
  if not Str.startsWith(name, "Map.") or vals.count == 0 {
    return false
  }
  val kv = match mapTys(c.env, vals[0].ty) { case Some(kv) -> kv; case None -> return false }
  val k = kv[0]
  val v = kv[1]
  val m = Str.substring(name, 4)
  if m == "count" and vals.count == 1 {
    lowerExpr(c, vals[0])
    emit(c, MDictOp(op = DoGetCount, keyTy = k, valTy = v))
    return true
  }
  if (m == "add" or m == "set") and vals.count == 3 {
    lowerExpr(c, vals[0])
    lowerElem(c, k, vals[1], 1)
    lowerElem(c, v, vals[2], 2)
    emit(c, MDictOp(op = DoSetItem, keyTy = k, valTy = v))
    return true
  }
  if (m == "containsKey" or m == "remove") and vals.count == 2 {
    lowerExpr(c, vals[0])
    lowerElem(c, k, vals[1], 1)
    emit(c, MDictOp(op = if m == "containsKey" { DoContainsKey } else { DoRemove }, keyTy = k, valTy = v))
    return true
  }
  if m == "clear" and vals.count == 1 and c.env.tokens.idictClear != 0 {
    lowerExpr(c, vals[0])
    emit(c, MCastclass(typeToken = c.env.tokens.idictCast))
    emit(c, MCallvirt(methodToken = c.env.tokens.idictClear))
    return true
  }
  if m == "containsValue" and vals.count == 2 {
    lowerExpr(c, vals[0])
    lowerElem(c, v, vals[1], 1)
    emit(c, MDictOp(op = DoContainsValue, keyTy = k, valTy = v))
    return true
  }
  false
}

/// The `Set` members the builder records by name (`Set.count`, `add`, `contains`, `remove`) as the `HashSet<object>` calls the AST
/// lowering makes: the receiver is cast to the erased set and an element crosses boxed.  `add` and `remove` answer a `Bool`
/// that a statement discards.  True when `name` is one.
func lowerSetBuiltin(c: in LCtx, resTy: in Ty, name: in String, vals: in List[TExpr]): Bool {
  if not Str.startsWith(name, "Set.") or vals.count == 0 or c.env.tokens.setCast == 0 {
    return false
  }
  val el = match setElemTy(c.env, vals[0].ty) { case Some(el) -> el; case None -> return false }
  val m = Str.substring(name, 4)
  if m == "count" and vals.count == 1 {
    lowerExpr(c, vals[0])
    emit(c, MCastclass(typeToken = c.env.tokens.setCast))
    emit(c, MCallvirt(methodToken = c.env.tokens.setCount))
    return true
  }
  if m == "clear" and vals.count == 1 and c.env.tokens.setClear != 0 {
    lowerExpr(c, vals[0])
    emit(c, MCastclass(typeToken = c.env.tokens.setCast))
    emit(c, MCallvirt(methodToken = c.env.tokens.setClear))
    return true
  }
  if (m == "add" or m == "contains" or m == "remove") and vals.count == 2 {
    val et = match msilTyOf(c.env, vals[1].ty) {
      case Some(t) -> t
      case None -> {
        fail(c, "a set element of type " + showTy(c, vals[1].ty))
        return true
      }
    }
    lowerExpr(c, vals[0])
    emit(c, MCastclass(typeToken = c.env.tokens.setCast))
    lowerExprAhead(c, vals[1], 1)
    emitBoxForErased(c, et)
    val tok = if m == "add" {
      c.env.tokens.setAdd
    } else if m == "contains" {
      c.env.tokens.setContains
    } else {
      c.env.tokens.setRemove
    }
    emit(c, MCallvirt(methodToken = tok))
    if m != "contains" {
      match resTy {
        case TPrim(TPUnit) -> emit(c, MPop)
        case _ -> ()
      }
    }
    return true
  }
  false
}

/// `.toNat()` on a numeric receiver, as the AST lowering does it (`emitCheckedToNatMsil`): a `Byte` or `Char` widens; an `Int` or `Long` must be
/// non-negative and a `Double` (a `Float` is widened first) greater than `-1.0` (it is truncated toward zero, NaN failing), else the program throws
/// `OverflowException`.  The receiver is on the stack.
func lowerToNat(c: in LCtx, recv: in String): Unit {
  if recv == "Byte" or recv == "Char" {
    emit(c, MConvI8)
    return
  }
  if c.env.tokens.overflowCtor == 0 or not (recv == "Int" or recv == "Long" or recv == "Double" or recv == "Float") {
    fail(c, "the builtin " + recv + ".toNat")
    return
  }
  val msg = c.env.internString(toNatRangeMessage())
  val ok = freshLabel(c)
  val bad = freshLabel(c)
  if recv == "Float" {
    emit(c, MConvR8)
  }
  emit(c, MDup)
  if recv == "Double" or recv == "Float" {
    emit(c, MLdcR8(v = 0.0 - 1.0))
    emit(c, MCgt)
    emit(c, MBrFalse(label = bad))
  } else if recv == "Long" {
    emit(c, MLdcI8(v = 0i64))
    emit(c, MClt)
    emit(c, MBrTrue(label = bad))
  } else {
    emit(c, MLdcI4(v = 0))
    emit(c, MClt)
    emit(c, MBrTrue(label = bad))
  }
  emit(c, MBr(label = ok))
  emit(c, MLabel(id = bad))
  emit(c, MLdStr(token = msg))
  emit(c, MNewobj(ctorToken = c.env.tokens.overflowCtor))
  emit(c, MThrow)
  emit(c, MLabel(id = ok))
  if recv != "Long" {
    emit(c, MConvI8)
  }
}

/// `.toChar()` on a numeric receiver, as the AST lowering does it (`emitCheckedToCharMsil`): a `Byte` or `Char` is always a valid
/// BMP scalar; an `Int`, `Long` or `Double` (a `Float` is widened to a `Double` first) is range-checked (a `Double` truncated toward
/// zero, NaN failing) and then surrogate-checked, throwing `OverflowException`.  The receiver is on the stack.
func lowerToChar(c: in LCtx, recv: in String): Unit {
  if recv == "Byte" or recv == "Char" {
    emit(c, MConvU2)
    return
  }
  if c.env.tokens.overflowCtor == 0 {
    fail(c, "the builtin " + recv + ".toChar")
    return
  }
  val msg = c.env.internString(c.env.tokens.toCharRangeMsg)
  val ok = freshLabel(c)
  val failWide = freshLabel(c)
  val failInt = freshLabel(c)
  val wide = recv == "Long" or recv == "Double" or recv == "Float"
  if recv == "Float" {
    emit(c, MConvR8)
  }
  if recv == "Long" {
    emit(c, MDup)
    emit(c, MLdcI8(v = 65535i64))
    emit(c, MCgt_Un)
    emit(c, MBrTrue(label = failWide))
    emit(c, MConvI4)
  } else if recv == "Double" or recv == "Float" {
    emit(c, MDup)
    emit(c, MLdcR8(v = 0.0 - 1.0))
    emit(c, MCgt)
    emit(c, MBrFalse(label = failWide))
    emit(c, MDup)
    emit(c, MLdcR8(v = 65536.0))
    emit(c, MClt)
    emit(c, MBrFalse(label = failWide))
    emit(c, MConvI4)
  } else {
    emit(c, MDup)
    emit(c, MLdcI4(v = 65535))
    emit(c, MCgt_Un)
    emit(c, MBrTrue(label = failInt))
  }
  emit(c, MDup)
  emit(c, MLdcI4(v = 55296))
  emit(c, MSub)
  emit(c, MLdcI4(v = 2048))
  emit(c, MClt_Un)
  emit(c, MBrTrue(label = failInt))
  emit(c, MConvU2)
  emit(c, MBr(label = ok))
  if wide {
    emit(c, MLabel(id = failWide))
    emit(c, MLdStr(token = msg))
    emit(c, MNewobj(ctorToken = c.env.tokens.overflowCtor))
    emit(c, MThrow)
  }
  emit(c, MLabel(id = failInt))
  emit(c, MLdStr(token = msg))
  emit(c, MNewobj(ctorToken = c.env.tokens.overflowCtor))
  emit(c, MThrow)
  emit(c, MLabel(id = ok))
}

/// `a.wrappingAdd(b)`, `.wrappingSub`, `.wrappingMul` and `.wrappingNeg()` on `Byte`, `Int`, `Long`, `UInt` and `ULong`: the plain
/// two's complement operation whatever the unit's overflow policy (docs/01 section 5, D163).  A `Byte` is an unsigned value in an
/// `int32`, so its result is reduced modulo 256; the other four are the CLR's wrapping `add`, `sub`, `mul` and `neg` on their slot
/// width (a `UInt` or `ULong` is a signed slot holding the unsigned bits, D1201).  `false` when `name` is not one of them.
func lowerWrappingBuiltin(c: in LCtx, name: in String, vals: in List[TExpr]): Bool {
  val isBin = Str.endsWith(name, ".wrappingAdd") or Str.endsWith(name, ".wrappingSub") or
    Str.endsWith(name, ".wrappingMul")
  val isNeg = Str.endsWith(name, ".wrappingNeg")
  if not (isBin or isNeg) {
    return false
  }
  if vals.count != (if isNeg { 1 } else { 2 }) {
    fail(c, "a malformed " + name)
    return true
  }
  val k = match vals[0].ty {
    case TPrim(k) -> k
    case _ -> {
      fail(c, name + " on " + showTy(c, vals[0].ty))
      return true
    }
  }
  val ok = match k {
    case TPByte -> true
    case TPInt -> true
    case TPLong -> true
    case TPUInt -> true
    case TPULong -> true
    case _ -> false
  }
  if not ok or (isBin and not tyEq(vals[0].ty, vals[1].ty)) {
    fail(c, name + " on " + showTy(c, vals[0].ty))
    return true
  }
  lowerExpr(c, vals[0])
  if isNeg {
    emit(c, MNeg)
  } else {
    lowerExprAhead(c, vals[1], 1)
    if Str.endsWith(name, ".wrappingAdd") {
      emit(c, MAdd)
    } else if Str.endsWith(name, ".wrappingSub") {
      emit(c, MSub)
    } else {
      emit(c, MMul)
    }
  }
  match k {
    case TPByte -> emit(c, MConvU1)
    case _ -> ()
  }
  true
}

func lowerMonadAccessor(c: in LCtx, resTy: in Ty, name: in String, recv: in TExpr): Unit {
  val member = match Str.indexOf(name, ".") { case Some(i) -> Str.substring(name, i + 1); case None -> name }
  val rt = match msilTyOf(c.env, recv.ty) {
    case Some(t) -> t
    case None -> {
      fail(c, "the builtin " + name + " of " + showTy(c, recv.ty))
      return
    }
  }
  val want = match msilTyOf(c.env, resTy) {
    case Some(t) -> t
    case None -> {
      fail(c, "the builtin " + name + " with a result of type " + showTy(c, resTy))
      return
    }
  }
  lowerExpr(c, recv)
  if isDead(c) {
    return
  }
  match c.env.monadAccessor(c.insns, rt, member) {
    case Some(got) -> if got != want {
      fail(c, "the builtin " + name + " whose payload " + msilTypeKey(got) + " is not the node's " + msilTypeKey(want))
    }
    case None -> fail(c, "the builtin " + name + " on " + msilTypeKey(rt))
  }
}

func lowerBuiltin(c: in LCtx, resTy: in Ty, name: in String, vals: in List[TExpr]): Unit {
  if lowerListBuiltin(c, name, vals) or lowerMapBuiltin(c, name, vals) or lowerSliceBuiltin(c, name, vals) or lowerSliceListBuiltin(c, name, vals) {
    return
  }
  if lowerWrappingBuiltin(c, name, vals) or lowerSetBuiltin(c, resTy, name, vals) {
    return
  }
  // The bitwise methods of `Int` and `Long`: the shift count is an `Int`, `shr` is the arithmetic shift of the signed types.
  if vals.count == 2 {
    val bitInsn = bitwiseBuiltin(name)
    match bitInsn {
      case Some(insn) -> {
        lowerExpr(c, vals[0])
        lowerExprAhead(c, vals[1], 1)
        emit(c, insn)
        return
      }
      case None -> ()
    }
  }
  // A `Byte` is the unsigned value in an `int32` on the stack, so widening to `Int` is the value as it is.
  // `UInt.toInt` keeps the 32 bits; `Byte.toUInt` is already zero-extended; `toUInt` on a `UInt` and `toULong` on a `ULong` are the
  // markers the middle end writes on an unsigned operand: the value as it is (#7812).  `ULong.toLong` reaches here only on the unwrap of a
  // distinct type over `ULong` (a plain `ULong` is the checked block of `Tir.Unsigned`, D278): the 64-bit pattern, as the AST lowering has it.
  if (name == "UInt.toInt" or name == "Byte.toUInt" or name == "UInt.toUInt" or name == "ULong.toULong" or name == "ULong.toLong") and vals.count == 1 {
    lowerExpr(c, vals[0])
    return
  }
  if (name == "Byte.toInt" or name == "Int.toInt") and vals.count == 1 {
    lowerExpr(c, vals[0])
    return
  }
  // A `UInt` is an `int32` slot holding the unsigned bits: zero-extend it to 64 bits before reading it as a `Long` or a floating
  // point value, as the AST lowering does (`conv.i8` would sign-extend a value past `Int.MaxValue`).
  if (name == "UInt.toLong" or name == "UInt.toDouble" or name == "UInt.toFloat") and vals.count == 1 {
    lowerExpr(c, vals[0])
    emit(c, MConvU8)
    if name == "UInt.toDouble" {
      emit(c, MConvR8)
    } else if name == "UInt.toFloat" {
      emit(c, MConvR4)
    }
    return
  }
  // `s.codeUnitAt(i)`: the raw UTF-16 code unit as an `Int`, surrogates included; `get_Chars` already yields an `int32`.
  if name == "String.codeUnitAt" and vals.count == 2 and c.env.tokens.stringGetChars != 0 {
    lowerExpr(c, vals[0])
    lowerExprAhead(c, vals[1], 1)
    emit(c, MCallvirt(methodToken = c.env.tokens.stringGetChars))
    return
  }
  if vals.count == 1 and Str.endsWith(name, ".toNat") {
    lowerExpr(c, vals[0])
    lowerToNat(c, Str.substring(name, 0, name.length - 6))
    return
  }
  if vals.count == 1 and Str.endsWith(name, ".toChar") {
    lowerExpr(c, vals[0])
    lowerToChar(c, Str.substring(name, 0, name.length - 7))
    return
  }
  // `a.length` of an `array[N, T]` is `N` (D167: the receiver is not evaluated); `a.toSlice()` is a fresh `T[]` of the list.
  if name == "array.length" and vals.count == 1 {
    match arrayLenIn(c, vals[0].ty) {
      case Some(n) -> {
        emit(c, MLdcI4(v = n))
        return
      }
      case None -> ()
    }
  }
  // `buffer[T]` (D1243): the handle's storage is the list `Std.Buffer` moves to and from.
  if name == "buffer.length" and vals.count == 1 {
    match bufferElemTy(c.env, vals[0].ty) {
      case Some(el) -> {
        lowerExpr(c, vals[0])
        emitBufferStorage(c, el)
        emit(c, MListOp(op = LoGetCount, elemTy = el))
        return
      }
      case None -> ()
    }
  }
  if name == "buffer.toSlice" and vals.count == 1 {
    match bufferElemTy(c.env, vals[0].ty) {
      case Some(el) -> match sliceElemTy(c.env, resTy) {
        case Some(_) -> {
          lowerExpr(c, vals[0])
          emitBufferStorage(c, el)
          emit(c, MListOp(op = LoToArray, elemTy = el))
          return
        }
        case None -> ()
      }
      case None -> ()
    }
  }
  if Str.endsWith(name, "__lyric_buffer_as_list") and vals.count == 1 {
    match bufferElemTy(c.env, vals[0].ty) {
      case Some(el) -> {
        lowerExpr(c, vals[0])
        emitBufferStorage(c, el)
        return
      }
      case None -> ()
    }
  }
  if Str.endsWith(name, "__lyric_buffer_from_list") and vals.count == 1 {
    match bufferElemTy(c.env, resTy) {
      case Some(el) -> {
        val l = newLocal(c, MConcreteList(elemTy = el))
        lowerExpr(c, vals[0])
        emit(c, MStloc(slot = l))
        emit(c, MListOp(op = LoCtor, elemTy = MConcreteList(elemTy = el)))
        emit(c, MDup)
        emit(c, MLdloc(slot = l))
        emit(c, MListOp(op = LoAdd, elemTy = MConcreteList(elemTy = el)))
        return
      }
      case None -> ()
    }
  }
  // A bracket literal (`[1, 2, 3].toSlice()`) is already the slice of its elements, and a slice is immutable: its `toSlice` is the value.
  if name == "array.toSlice" and vals.count == 1 {
    match vals[0].ty {
      case TSlice(_) -> if tyEq(vals[0].ty, resTy) { lowerExpr(c, vals[0]); return }
      case _ -> ()
    }
  }
  if name == "array.toSlice" and vals.count == 1 {
    match listElemTy(c.env, vals[0].ty) {
      case Some(el) -> {
        lowerExpr(c, vals[0])
        // The slice owns its elements: an element that is itself an array is copied, as a stored array is.
        match vals[0].ty {
          case TArray(_, TArray(_, _)) -> emitArrayCopyOnStack(c, vals[0].ty)
          case _ -> ()
        }
        // A slice of records or unions is the `List` of its elements (D1133): the copy of the list is the slice.
        match sliceElemTy(c.env, resTy) {
          case Some(_) -> emit(c, MListOp(op = LoToArray, elemTy = el))
          case None -> match sliceListElemTy(c.env, resTy) {
            case Some(sel) -> if sel == el {
              val list = newLocal(c, MConcreteList(elemTy = el))
              emit(c, MStloc(slot = list))
              emit(c, MLdloc(slot = list))
              emit(c, MLdcI4(v = 0))
              emit(c, MLdloc(slot = list))
              emit(c, MListOp(op = LoGetCount, elemTy = el))
              emit(c, MListOp(op = LoGetRange, elemTy = el))
            } else {
              fail(c, "the builtin array.toSlice into " + showTy(c, resTy))
            }
            case None -> fail(c, "the builtin array.toSlice into " + showTy(c, resTy))
          }
        }
        return
      }
      case None -> ()
    }
  }
  if name == "slice.length" and vals.count == 1 {
    match sliceListElemTy(c.env, vals[0].ty) {
      case Some(_) -> {
        lowerExpr(c, vals[0])
        emit(c, MCastclass(typeToken = c.env.tokens.ilistCast))
        emit(c, MCallvirt(methodToken = c.env.tokens.icollGetCount))
        return
      }
      case None -> ()
    }
    match sliceElemTy(c.env, vals[0].ty) {
      case Some(sel) -> {
        val obj = newLocal(c, MObject)
        val listL = freshLabel(c)
        val endL = freshLabel(c)
        lowerExpr(c, vals[0])
        emit(c, MStloc(slot = obj))
        emit(c, MLdloc(slot = obj))
        emit(c, MIsinst(typeToken = arraySpecTok(c.env, sel)))
        emit(c, MBrFalse(label = listL))
        emit(c, MLdloc(slot = obj))
        emit(c, MCastclass(typeToken = arraySpecTok(c.env, sel)))
        emit(c, MLdlen)
        emit(c, MConvI4)
        emit(c, MBr(label = endL))
        emit(c, MLabel(id = listL))
        emit(c, MLdloc(slot = obj))
        emit(c, MCastclass(typeToken = c.env.tokens.ilistCast))
        emit(c, MCallvirt(methodToken = c.env.tokens.icollGetCount))
        emit(c, MLabel(id = endL))
        return
      }
      case None -> ()
    }
  }
  if name == "String.substring" and (vals.count == 2 or vals.count == 3) and isStringTy(vals[0].ty) {
    lowerExpr(c, vals[0])
    lowerExprAhead(c, vals[1], 1)
    if vals.count == 3 {
      lowerExprAhead(c, vals[2], 2)
    }
    emit(
      c,
      MCallvirt(methodToken = if vals.count == 3 { c.env.tokens.stringSubstring } else { c.env.tokens.stringSubstring1 })
    )
    return
  }
  // `indexOf` is the raw search (`-1` when absent) only where the node is an `Int`; the `Option[Int]` spelling of `Std.String` is
  // another function.
  // C memory (D158): a `NativePtr[T]` is a `native int` on .NET and the null pointer is zero (D1162).
  if name == "nativeNullPtr" and vals.count == 0 {
    emit(c, MLdcI4(v = 0))
    emit(c, MConvI)
    return
  }
  // `externAsObject(x)` (D212): the extern operand as the CLR root object; a host struct is boxed, a reference needs no code.
  if name == "externAsObject" and vals.count == 1 {
    match msilTyOf(c.env, vals[0].ty) {
      case Some(MVoid) -> fail(c, "externAsObject of a Unit")
      case Some(t) -> {
        lowerExpr(c, vals[0])
        emitBoxForErased(c, t)
      }
      case None -> fail(c, "externAsObject of type " + showTy(c, vals[0].ty))
    }
    return
  }
  // C callbacks (D229): the closure pinned by a `GCHandle` whose `native int` form is the userdata C holds, and freed by its release.
  if name == "nativeKeepCallback" and vals.count == 1 and c.env.tokens.gcAlloc != 0 {
    lowerExpr(c, vals[0])
    emit(c, MCall(methodToken = c.env.tokens.gcAlloc))
    emit(c, MCall(methodToken = c.env.tokens.gcToIntPtr))
    return
  }
  if name == "nativeReleaseCallback" and vals.count == 1 and c.env.tokens.gcAlloc != 0 {
    lowerExpr(c, vals[0])
    emit(c, MCall(methodToken = c.env.tokens.gcFromIntPtr))
    val handle = newLocal(c, c.env.tokens.gcHandleTy)
    emit(c, MStloc(slot = handle))
    emit(c, MLdloca(slot = handle))
    emit(c, MCall(methodToken = c.env.tokens.gcFree))
    return
  }
  // The byte at `p + offset` and its store, through a `native int` address (D161; `ldind.u1` keeps a `Byte` unsigned).
  if (name == "nativeLoadByte" and vals.count == 2) or (name == "nativeStoreByte" and vals.count == 3) {
    lowerExpr(c, vals[0])
    lowerExprAhead(c, vals[1], 1)
    emit(c, MConvI)
    emit(c, MAdd)
    if name == "nativeLoadByte" {
      emit(c, MLdind(ty = MByte))
    } else {
      lowerExprAhead(c, vals[2], 1)
      emit(c, MStind(ty = MByte))
    }
    return
  }
  // `default()`: the zero value of the node's type, a number or `null` (the AST lowering's, D1121).
  if name == "default" and vals.count == 0 {
    match msilTyOf(c.env, resTy) {
      case Some(t) -> match t {
        case MLong -> emit(c, MLdcI8(v = 0i64))
        case MDouble -> emit(c, MLdcR8(v = 0.0))
        case MFloat -> emit(c, MLdcR4(v = 0.0))
        case MInt -> emit(c, MLdcI4(v = 0))
        case MBool -> emit(c, MLdcI4(v = 0))
        case MChar -> emit(c, MLdcI4(v = 0))
        case MByte -> emit(c, MLdcI4(v = 0))
        case MString -> emit(c, MLdNull)
        case MClass(_) -> emit(c, MLdNull)
        case MObject -> emit(c, MLdNull)
        case MArray(_) -> emit(c, MLdNull)
        // A reference to a generic class, a concrete list or map, a host class or a tuple: `null`, as the AST lowering's (D1145).
        case MConcreteList(_) -> emit(c, MLdNull)
        case MConcreteMap(_, _) -> emit(c, MLdNull)
        case MGenericInst(_, _, _) -> emit(c, MLdNull)
        case MGenericInstByName(_, _) -> emit(c, MLdNull)
        case MClassRef(_, _) -> emit(c, MLdNull)
        case MTuple(_) -> emit(c, MLdNull)
        // A host struct (`DateTime`): the zero value, initialised in a scratch local as the AST lowering's `pushDefaultValueMsil` does.
        case MValueTypeRef(code, _) -> {
          val tmp = newLocalRaw(c, t)
          emit(c, MLdloca(slot = tmp))
          emit(c, MInitobj(typeToken = 0x01000000 + code / 4))
          emit(c, MLdloc(slot = tmp))
        }
        // A type parameter of the enclosing generic class: the zero of whatever it is instantiated with (`null` for a reference type).
        case MTypeVar(i) -> {
          val tmp = newLocalRaw(c, t)
          emit(c, MLdloca(slot = tmp))
          emit(c, MInitobjTypeVar(index = i))
          emit(c, MLdloc(slot = tmp))
        }
        case MMethodTypeVar(i) -> {
          val tmp = newLocalRaw(c, t)
          emit(c, MLdloca(slot = tmp))
          emit(c, MInitobjMethodVar(index = i))
          emit(c, MLdloc(slot = tmp))
        }
        case _ -> fail(c, "the builtin default at type " + msilTypeKey(t))
      }
      case None -> fail(c, "the builtin default at type " + showTy(c, resTy))
    }
    return
  }
  // A slice's `.toArray()` is the identity (docs/01 section 2.7), as on the JVM.
  if name == "slice.toArray" and vals.count == 1 {
    lowerExpr(c, vals[0])
    return
  }
  // `List[T].toArray()` of a scalar or `String` element is a fresh `T[]` (`List.ToArray`), the slice the AST lowering makes.
  if name == "List.toArray" and vals.count == 1 {
    match listElemTy(c.env, vals[0].ty) {
      case Some(el) -> match sliceElemTy(c.env, resTy) {
        case Some(sel) -> if sel == el {
          lowerExpr(c, vals[0])
          emit(c, MListOp(op = LoToArray, elemTy = el))
          return
        }
        // A class element: `List<e>.ToArray()` is a genuine `e[]`, which the List-backed slice's `IList` reads accept (D1133).
        case None -> match sliceListElemTy(c.env, resTy) {
          case Some(sel) -> if sel == el {
            lowerExpr(c, vals[0])
            emit(c, MListOp(op = LoToArray, elemTy = el))
            return
          }
          case None -> ()
        }
      }
      case None -> ()
    }
  }
  // The members of a caught exception (held as an `object`): the CLR exception's message, and its type's simple name.
  if (name == "Exception.message" or name == "Exception.typeName") and vals.count == 1 {
    lowerExpr(c, vals[0])
    if name == "Exception.message" {
      emit(c, MCastclass(typeToken = c.env.tokens.exceptionType))
      emit(c, MCallvirt(methodToken = c.env.tokens.excGetMessage))
    } else {
      emit(c, MCallvirt(methodToken = c.env.tokens.objGetType))
      emit(c, MCallvirt(methodToken = c.env.tokens.typeGetName))
    }
    return
  }
  val isSearch = name == "String.indexOf" or name == "String.lastIndexOf"
  val rawIndexOf = not isSearch or tyEq(resTy, TPrim(TPInt))
  if (name == "String.startsWith" or name == "String.endsWith" or isSearch) and rawIndexOf and vals.count == 2 and isStringTy(vals[0].ty) and isStringTy(vals[1].ty) {
    lowerExpr(c, vals[0])
    lowerExprAhead(c, vals[1], 1)
    emit(c, MLdcI4(v = 4))
    emit(
      c,
      MCallvirt(
        methodToken = if name == "String.startsWith" {
          c.env.tokens.stringStartsWith
        } else if name == "String.endsWith" {
          c.env.tokens.stringEndsWith
        } else if name == "String.lastIndexOf" {
          c.env.tokens.stringLastIndexOf
        } else {
          c.env.tokens.stringIndexOf
        }
      )
    )
    return
  }
  // The `Option[Int]` spelling (`import Std.String`): `None` when the search finds nothing (`-1`), else `Some(index)`.
  if isSearch and vals.count == 2 and isStringTy(vals[0].ty) and isStringTy(vals[1].ty) {
    val ol = match optionOf(c, resTy) {
      case Some(o) -> o
      case None -> {
        fail(c, "the builtin " + name + " at a result type the code generator does not lay out")
        return
      }
    }
    if ol.targs.count != 1 or ol.targs[0] != MInt {
      fail(c, "the builtin " + name + " at a result that is not an Option[Int]")
      return
    }
    val found = newLocal(c, MInt)
    val res = newLocal(c, ol.ty)
    val noneL = freshLabel(c)
    val endL = freshLabel(c)
    lowerExpr(c, vals[0])
    lowerExprAhead(c, vals[1], 1)
    emit(c, MLdcI4(v = 4))
    emit(
      c,
      MCallvirt(
        methodToken = if name == "String.lastIndexOf" {
          c.env.tokens.stringLastIndexOf
        } else {
          c.env.tokens.stringIndexOf
        }
      )
    )
    emit(c, MStloc(slot = found))
    emit(c, MLdloc(slot = found))
    emit(c, MLdcI4(v = -1))
    emit(c, MBrEq(label = noneL))
    emit(c, MLdloc(slot = found))
    emitGenericCaseNew(c, ol.some, ol.targs)
    emit(c, MStloc(slot = res))
    emit(c, MBr(label = endL))
    emit(c, MLabel(id = noneL))
    c.dead[0] = false
    emitGenericCaseNew(c, ol.none, ol.targs)
    emit(c, MStloc(slot = res))
    emit(c, MLabel(id = endL))
    c.dead[0] = false
    emit(c, MLdloc(slot = res))
    return
  }
  if name == "String.replace" and vals.count == 3 and isStringTy(vals[0].ty) and isStringTy(vals[1].ty) and isStringTy(vals[2].ty) {
    lowerExpr(c, vals[0])
    lowerExprAhead(c, vals[1], 1)
    lowerExprAhead(c, vals[2], 2)
    emit(c, MCallvirt(methodToken = c.env.tokens.stringReplace))
    return
  }
  if (name == "String.trim" or name == "String.trimStart" or name == "String.trimEnd" or name == "String.toLower" or name == "String.toUpper") and vals.count == 1 and isStringTy(vals[0].ty) {
    lowerExpr(c, vals[0])
    emit(
      c,
      MCallvirt(
        methodToken = if name == "String.trim" {
          c.env.tokens.stringTrim
        } else if name == "String.trimStart" {
          c.env.tokens.stringTrimStart
        } else if name == "String.trimEnd" {
          c.env.tokens.stringTrimEnd
        } else if name == "String.toLower" {
          c.env.tokens.stringToLower
        } else {
          c.env.tokens.stringToUpper
        }
      )
    )
    return
  }
  // `s.normalize()` and `s.isNormalized()`: `String.Normalize()` and `String.IsNormalized()` (NFC), as the AST lowering calls them (D1244).
  if (name == "String.normalize" or name == "String.isNormalized") and vals.count == 1 and isStringTy(vals[0].ty) {
    lowerExpr(c, vals[0])
    emit(
      c,
      MCallvirt(
        methodToken = if name == "String.normalize" {
          c.env.tokens.stringNormalize
        } else {
          c.env.tokens.stringIsNormalized
        }
      )
    )
    return
  }
  // A floating-point receiver truncates to `Int` first and then wraps modulo 256 (`conv.u1` straight from a float is unspecified outside
  // 0..255): the AST lowering's `toByte`.
  if (name == "Double.toByte" or name == "Float.toByte") and vals.count == 1 {
    lowerExpr(c, vals[0])
    emit(c, MConvI4)
    emit(c, MConvU1)
    return
  }
  // `r.value` and `r.error` of a `Result` and `o.value` of an `Option`: the receiver cast to the case it must be and the payload read (a receiver of the other
  // case is an `InvalidCastException`, as on the AST path, where the contract guards the access with `isOk` or `isSome`).
  if (name == "Result.value" or name == "Result.error" or name == "Option.value") and vals.count == 1 {
    lowerMonadAccessor(c, resTy, name, vals[0])
    return
  }
  // `hashCode(x)`: `Object.GetHashCode()` of the value, boxed when it is a scalar.
  if name == "hashCode" and vals.count == 1 {
    match msilTyOf(c.env, vals[0].ty) {
      case Some(MVoid) -> fail(c, "the builtin hashCode of a Unit")
      case Some(mt) -> {
        lowerExpr(c, vals[0])
        emitBoxForErased(c, mt)
        emit(c, MCallvirt(methodToken = c.env.tokens.objGetHashCode))
      }
      case None -> fail(c, "the builtin hashCode of " + showTy(c, vals[0].ty))
    }
    return
  }
  if name == "String.contains" and vals.count == 2 and isStringTy(vals[0].ty) and isStringTy(vals[1].ty) {
    lowerExpr(c, vals[0])
    lowerExprAhead(c, vals[1], 1)
    emit(c, MCallvirt(methodToken = c.env.tokens.stringContains))
    return
  }
  if name == "String.length" and vals.count == 1 and isStringTy(vals[0].ty) {
    lowerExpr(c, vals[0])
    emit(c, MCallvirt(methodToken = c.env.tokens.stringGetLength))
    return
  }
  if (name == "toString" or Str.endsWith(name, ".toString")) and vals.count == 1 {
    lowerToString(c, vals[0])
    return
  }
  if name == "println" or name == "print" {
    lowerPrint(c, name, vals)
  } else if name == "panic" {
    if vals.count == 1 and isStringTy(vals[0].ty) {
      lowerExpr(c, vals[0])
      emit(c, MNewobj(ctorToken = c.env.tokens.exceptionCtor))
      emit(c, MThrow)
    } else {
      fail(c, "a malformed panic")
    }
  } else if name == "assert" {
    // `if not cond { panic(msg) }`, as the AST lowering of `assert` has it; without a message the text is "assertion failed".
    val withMessage = vals.count == 2 and isStringTy(vals[1].ty)
    if not (withMessage or vals.count == 1) {
      fail(c, "an assert that is not given a condition and a message")
      return
    }
    val okL = freshLabel(c)
    lowerExpr(c, vals[0])
    emit(c, MBrTrue(label = okL))
    if withMessage {
      lowerExprAhead(c, vals[1], 1)
    } else {
      emit(c, MLdStr(token = c.env.internString("assertion failed")))
    }
    emit(c, MNewobj(ctorToken = c.env.tokens.exceptionCtor))
    emit(c, MThrow)
    emit(c, MLabel(id = okL))
  } else {
    match convBuiltin(name) {
      case None -> fail(c, "the builtin " + name)
      case Some(i) -> {
        if vals.count != 1 {
          fail(c, "a malformed " + name)
          return
        }
        lowerExpr(c, vals[0])
        emit(c, i)
      }
    }
  }
}

func isStringTy(t: in Ty): Bool {
  match t {
    case TPrim(TPString) -> true
    case _ -> false
  }
}

func lowerIntrinsic(c: in LCtx, e: in TExpr, op: in IntrinsicOp, args: in List[TArg]): Unit {
  val vals: List[TExpr] = newList()
  for a in args {
    match a {
      case TArgIn(v) -> vals.add(v)
      case _ -> fail(c, "an out or inout argument of an intrinsic")
    }
  }
  if c.failures.count > 0 {
    return
  }
  match op {
    case IoNot -> {
      if vals.count != 1 {
        fail(c, "a malformed not")
        return
      }
      lowerExpr(c, vals[0])
      emit(c, MLdcI4(v = 1))
      emit(c, MXor)
    }
    case IoNeg -> {
      if vals.count != 1 {
        fail(c, "a malformed negation")
        return
      }
      val k = match primOf(c, vals[0].ty, "negation") { case Some(k) -> k; case None -> return }
      // `-2147483648` is the literal negated: there is no `Int.MIN` value to negate with a check.
      val folded = match vals[0].kind {
        case XLit(TLInt(v)) -> match k {
          case TPInt -> {
            emit(c, MLdcI4(v = (0 - v).toInt()))
            true
          }
          case TPLong -> {
            emit(c, MLdcI8(v = 0 - v))
            true
          }
          case _ -> false
        }
        case _ -> false
      }
      if folded {
        return
      }
      lowerExpr(c, vals[0])
      match k {
        case TPInt -> if c.env.checkedArith { lowerCheckedNeg(c, k) } else { emit(c, MNeg) }
        case TPLong -> if c.env.checkedArith { lowerCheckedNeg(c, k) } else { emit(c, MNeg) }
        case TPDouble -> emit(c, MNeg)
        case TPFloat -> emit(c, MNeg)
        case _ -> fail(c, "negation of " + renderTy(vals[0].ty))
      }
    }
    case IoAdd -> lowerBinary(c, vals, op, false)
    case IoSub -> lowerBinary(c, vals, op, false)
    case IoMul -> lowerBinary(c, vals, op, false)
    case IoDiv -> lowerBinary(c, vals, op, false)
    case IoMod -> lowerBinary(c, vals, op, false)
    case IoBitAnd -> lowerBinary(c, vals, op, false)
    case IoBitOr -> lowerBinary(c, vals, op, false)
    case IoBitXor -> lowerBinary(c, vals, op, false)
    case IoEq -> lowerBinary(c, vals, op, true)
    case IoNeq -> lowerBinary(c, vals, op, true)
    case IoLt -> lowerBinary(c, vals, op, true)
    case IoLte -> lowerBinary(c, vals, op, true)
    case IoGt -> lowerBinary(c, vals, op, true)
    case IoGte -> lowerBinary(c, vals, op, true)
    case IoBuiltin(name) -> lowerBuiltin(c, e.ty, name, vals)
    case IoTryFrom -> lowerTryFrom(c, e, vals)
    case IoWire(owner, member) -> lowerWire(c, e, owner, member, args)
    case _ -> fail(c, "an intrinsic operator")
  }
}

func keyOfSym(c: in LCtx, sym: in SymbolId): String {
  match c.env.keyOf(sym.id) {
    case Some(k) -> k
    case None -> "#" + toString(sym.id)
  }
}

/// An `out` or `inout` argument that is a local: its address (D183, D978).  A local of the caller is `ldloca`, a parameter of
/// the caller `ldarga`, and an `out` or `inout` parameter of the caller is the pointer it already holds.
/// The write-back of an `out` or `inout` argument that is an element of a list or an array: the element is passed through a temporary
/// local's address and stored back after the call returns (a call that panics stores nothing), as the AST lowering does.
record ElemWriteBack {
  recvSlot: Int
  idxSlot: Int
  tmpSlot: Int
  el: MsilType
  /// 0: an element of a list or array (`recvSlot`, `idxSlot`); 1: a local that is not captured, the temporary narrowed to `el` and stored back
  /// (the erased `object&` parameter of an interface method that takes `Self`)
  kind: Int = 0
  local: Option[LocalId] = None
}

/// Whether a value of `t` is passed where an erased `object&` parameter is declared through a temporary of the parameter's type, which is
/// narrowed back to `t` and stored into the caller's place after the call (the AST lowering's `inout Self` handling, #7783).
func erasedByrefTemp(inner: in MsilType, param: in MsilType): Bool {
  param == MObject and
    match inner {
      // A map with a tuple in a position holds every element as `object` (`mapElemTys`, D1466), so `tryGetValue` writes a tuple or
      // value-type value through an `object&`.
      case MTuple(_) -> true
      case MInt -> true
      case MLong -> true
      case MDouble -> true
      case MFloat -> true
      case MBool -> true
      case MChar -> true
      case MByte -> true
      case MClass(_) -> true
      case MString -> true
      case MGenericInst(_, _, _) -> true
      case MGenericInstByName(_, _) -> true
      case MConcreteList(_) -> true
      case MConcreteMap(_, _) -> true
      case _ -> false
    }
}

func lowerByrefArg(
  c: in LCtx,
  place: in TPlace,
  ai: in Int,
  skip: in Int,
  cl: in TirCallee,
  isOut: in Bool,
  wbs: in List[ElemWriteBack],
): Unit {
  match place.kind {
    case PlLocal(id) -> {
      val inner = match msilTyOf(c.env, place.ty) {
        case Some(t) -> t
        case None -> {
          fail(c, "an out or inout argument of type " + showTy(c, place.ty))
          return
        }
      }
      // An erased `inout Self` parameter of the caller is an `object&`, which a callee that takes the class by reference does not accept
      // (managed pointers are invariant): the callee gets a temporary of the class, narrowed from the pointer and stored back after the call.
      if isSome(mapGet(c.erasedByref, id.id)) and (ai < skip or inner == cl.params[ai - skip]) {
        val tmp = newLocal(c, inner)
        if not isOut {
          loadLocal(c, id)
          emit(c, MStloc(slot = tmp))
        }
        emit(c, MLdloca(slot = tmp))
        wbs.add(ElemWriteBack(recvSlot = 0, idxSlot = 0, tmpSlot = tmp, el = inner, kind = 1, local = Some(value = id)))
        return
      }
      // A captured local whose cell holds an `object`: the address of the cell's field is the `object&` the callee takes, so the closure and
      // the callee see each other's writes.
      if ai >= skip and cl.params[ai - skip] == MObject and c.lam.objCells.containsKey(id.id) {
        match mapGet(c.lam.cells, id.id) {
          case Some(cls) -> match mapGet(c.localIx, id.id) {
            case Some(ix) -> {
              emit(c, MLdloc(slot = ix))
              emitClosureFieldAddr(c, cls, "v")
              return
            }
            case None -> ()
          }
          case None -> ()
        }
      }
      // The same local passed to a typed parameter of another call: its cell holds an `object`, so the callee gets a copy that is stored back
      // after the call, as the AST lowering's cell argument does.
      if ai >= skip and inner == cl.params[ai - skip] and c.lam.objCells.containsKey(id.id) and isSome(mapGet(c.lam.cells, id.id)) {
        val tmp = newLocal(c, inner)
        if not isOut {
          loadLocal(c, id)
          emit(c, MStloc(slot = tmp))
        }
        emit(c, MLdloca(slot = tmp))
        wbs.add(ElemWriteBack(recvSlot = 0, idxSlot = 0, tmpSlot = tmp, el = inner, kind = 1, local = Some(value = id)))
        return
      }
      // `cl.params` holds the pointee types: the AST lowering registers a by-reference parameter without its `MByRef`.
      if ai >= skip and inner != cl.params[ai - skip] {
        // A captured local lives in a heap cell the closure writes during the call, which a temporary would not see: one passed to an erased
        // `object&` has an `object` cell and is handled above (D1432); another stays on the AST path.
        if erasedByrefTemp(inner, cl.params[ai - skip]) and not isSome(mapGet(c.lam.cells, id.id)) {
          val tmp = newLocal(c, MObject)
          if not isOut {
            loadLocal(c, id)
            emit(c, MStloc(slot = tmp))
          }
          emit(c, MLdloca(slot = tmp))
          wbs.add(ElemWriteBack(recvSlot = 0, idxSlot = 0, tmpSlot = tmp, el = inner, kind = 1, local = Some(value = id)))
          return
        }
        fail(
          c,
          "an argument whose type " + msilTypeKey(inner) + " is not the parameter's " + msilTypeKey(cl.params[ai - skip])
        )
        return
      }
      match mapGet(c.params, id.id) {
        case Some(p) -> match byrefInner(c, id) {
          case Some(_) -> emit(c, MLdarg(slot = p))
          case None -> emit(c, MLdarga(slot = p))
        }
        case None -> match mapGet(c.localIx, id.id) {
          // The address of the value in the heap cell of a captured local.
          case Some(ix) -> match mapGet(c.lam.cells, id.id) {
            case Some(cls) -> {
              emit(c, MLdloc(slot = ix))
              emitClosureFieldAddr(c, cls, "v")
            }
            case None -> emit(c, MLdloca(slot = ix))
          }
          case None -> fail(c, "an out or inout argument that is a local with no slot")
        }
      }
    }
    case PlField(recv, f) -> {
      // A field of a generic record: the address of the field of the closed instance, at the receiver's type arguments.
      match c.env.externOf(f.owner.id) {
        case ExGenericRecord(g) -> {
          val targs = match genericRecordInstance(c, recv.ty, g, "an out or inout field argument") {
            case Some(a) -> a
            case None -> return
          }
          if f.index < 0 or f.index >= g.fieldTys.count or g.fieldNames[f.index] != f.name {
            fail(c, "an out or inout argument for the field " + f.name + " that the code generator does not know")
            return
          }
          val want = substTypeVars(g.fieldTys[f.index], targs)
          if ai >= skip and want != cl.params[ai - skip] {
            fail(
              c,
              "an argument whose type " + msilTypeKey(want) + " is not the parameter's " + msilTypeKey(cl.params[ai - skip])
            )
            return
          }
          val head = if g.byName { g.className + "`" + toString(g.arity) } else { g.className }
          lowerExprAhead(c, recv, ai)
          emit(c, MCastclassGeneric(className = head, typeArgs = targs))
          emit(
            c,
            MLdfldaGeneric(baseClassName = head, typeArgs = targs, fieldName = f.name, fieldMsilType = g.fieldTys[f.index])
          )
          return
        }
        case _ -> ()
      }
      val r = match recordOf(c, f.owner, "an out or inout field argument") { case Some(r) -> r; case None -> return }
      if f.index < 0 or f.index >= r.fields.count or r.fields[f.index].name != f.name {
        fail(c, "an out or inout argument for the field " + f.name + " that the code generator does not know")
        return
      }
      val fld = r.fields[f.index]
      match msilTyOf(c.env, recv.ty) {
        case Some(MClass(cn)) -> if cn != r.className {
          fail(c, "an out or inout field argument through a receiver of another class")
          return
        }
        case _ -> {
          fail(c, "an out or inout field argument through a receiver of type " + showTy(c, recv.ty))
          return
        }
      }
      // A field passed to an erased `object&` parameter (an interface method taking `Self` by reference): its own address, reinterpreted as the
      // parameter's pointee as the AST lowering does (`emitByrefReinterpretMsil`, D183), so the callee and the field alias and a write the callee makes
      // to the field another way is not overwritten by a write-back (D1453).
      if ai >= skip and fld.ty != cl.params[ai - skip] and erasedByrefTemp(fld.ty, cl.params[ai - skip]) {
        lowerExprAhead(c, recv, ai)
        emit(c, MLdflda(fieldToken = fld.token))
        emit(c, MCallUnsafeAsByref(asMrRow = c.env.tokens.unsafeAsRow, fromTy = fld.ty, toTy = cl.params[ai - skip]))
        return
      }
      if ai >= skip and fld.ty != cl.params[ai - skip] {
        // A field is not copied through a temporary: the callee may reach the same place another way, and the write-back would overwrite it.
        fail(
          c,
          "an argument whose type " + msilTypeKey(fld.ty) + " is not the parameter's " + msilTypeKey(cl.params[ai - skip])
        )
        return
      }
      lowerExprAhead(c, recv, ai)
      emit(c, MLdflda(fieldToken = fld.token))
    }
    case PlIndex(recv, idx, how) -> {
      val el = match listElemTy(c.env, recv.ty) {
        case Some(el) -> el
        case None -> {
          fail(c, "an out or inout argument that is an element of " + showTy(c, recv.ty))
          return
        }
      }
      val arrayLen: Option[Int] = match how {
        case IkList -> None
        case IkArray -> arrayLenIn(c, recv.ty)
        case _ -> {
          fail(c, "an out or inout argument that is an element of this kind")
          return
        }
      }
      match how {
        case IkArray -> if not isSome(arrayLen) {
          fail(c, "an out or inout argument that is an element of an array whose length the type does not fix")
          return
        }
        case _ -> ()
      }
      // An array index may be a `Byte` or a `Long` (checked at its own width, then narrowed); a list index is an `Int`.
      val wideIdx = match arrayLen {
        case Some(_) -> match arrayIndexWide(idx.ty) {
          case Some(w) -> w
          case None -> {
            fail(c, "a list index that is not an Int")
            return
          }
        }
        case None -> match idx.ty {
          case TPrim(TPInt) -> false
          case _ -> {
            fail(c, "a list index that is not an Int")
            return
          }
        }
      }
      if msilTyOf(c.env, place.ty) != Some(value = el) or (ai >= skip and el != cl.params[ai - skip]) {
        fail(c, "an argument whose type is not the parameter's")
        return
      }
      val r = newLocal(c, MConcreteList(elemTy = el))
      val i = newLocal(c, MInt)
      val t = newLocal(c, el)
      lowerExprAhead(c, recv, ai)
      emit(c, MStloc(slot = r))
      lowerExprAhead(c, idx, ai)
      match arrayLen {
        case Some(n) -> emitArrayIndexCheckAs(c, n, wideIdx, isULongTy(idx.ty))
        case None -> ()
      }
      emit(c, MStloc(slot = i))
      if not isOut {
        emit(c, MLdloc(slot = r))
        emit(c, MLdloc(slot = i))
        emit(c, MListOp(op = LoGetItem, elemTy = el))
        // An element that is itself an array is passed as the callee's own copy, which is stored back after the call.
        match place.ty {
          case TArray(_, _) -> emitArrayCopyOnStack(c, place.ty)
          case _ -> ()
        }
        emit(c, MStloc(slot = t))
      }
      emit(c, MLdloca(slot = t))
      wbs.add(ElemWriteBack(recvSlot = r, idxSlot = i, tmpSlot = t, el = el))
    }
    case _ -> fail(c, "an out or inout argument that is not a local, a field or an element")
  }
}

/// A call of a wire's generated factory: `App.bootstrap(provided...)` or the accessor of an exposed binding, the static the code
/// generator emitted for the wire (docs/01 wire blocks, #5021).  `owner` is the wire's `Pkg::Name` key.
func lowerWire(c: in LCtx, e: in TExpr, owner: in String, member: in String, args: in List[TArg]): Unit {
  val split = match Str.lastIndexOf(owner, "::") {
    case Some(i) -> i
    case None -> {
      fail(c, "a wire call on the owner " + owner)
      return
    }
  }
  if Str.startsWith(member, "$store$") {
    lowerWireStore(c, owner, split, Str.substring(member, 7), args)
    return
  }
  val key = Str.substring(owner, 0, split) + "." + Str.substring(owner, split + 2) + "." + member + "/" +
    toString(args.count)
  match c.env.wireMember(key) {
    case Some(cl) -> lowerKnownCall(c, e, cl, args)
    case None -> fail(c, "a call of the wire member " + key + " the code generator does not know")
  }
}

/// The store of an exposed binding to the wire's static field, at the end of the `bootstrap` the typed IR builds for a wire (`tirWireBootstrap`):
/// the binding's value, then `stsfld`.  A call of the wire intrinsic that no source program writes (D1445).
func lowerWireStore(c: in LCtx, owner: in String, split: in Int, binding: in String, args: in List[TArg]): Unit {
  val key = Str.substring(owner, 0, split) + "." + Str.substring(owner, split + 2) + "/" + binding
  val tok = c.env.wireField(key)
  if tok == 0 or args.count != 1 {
    fail(c, "a store of the wire binding " + key + " the code generator has no field for")
    return
  }
  match args[0] {
    case TArgIn(v) -> {
      lowerExpr(c, v)
      if not isDead(c) {
        emit(c, MStsfld(fieldToken = tok))
      }
    }
    case _ -> fail(c, "an out or inout argument of a wire store")
  }
}

/// Whether `t` is how the AST lowering registers the parameter of type `Unit`: its header makes the slot an `object` (the value is the
/// `null` of D271), its registered signature keeps the type's own `void`.
func isUnitSlotTy(t: in MsilType): Bool {
  match t {
    case MVoid -> true
    case MObject -> true
    case _ -> false
  }
}

/// An argument of a call of a C binding that is a closure converted to the callback type (`CvCallback`) or a userdata pointer spelled as the other
/// slot type (`CvUserdataSlot`), or `false` when it is neither.  The closure is evaluated for its effects and replaced by the address of the binding's
/// trampoline for that parameter, `__lyric_cbt_<binding>_<index>`, an `UnmanagedCallersOnly` method the pipeline's `pipeCBindingsToFuncs` adds and
/// the code generator emits (D229), as the AST lowering's `__lyric_cb_fnptr` does; the userdata pointer is the same `native int` (D1358).
func lowerCallbackArg(c: in LCtx, e: in TExpr, v: in TExpr, ai: in Int, pins: in List[Int]): Bool {
  match v.kind {
    case XConvert(kind, inner) -> match kind {
      case CvUserdataSlot -> {
        lowerExprAhead(c, inner, ai)
        true
      }
      // A closure passed as the userdata pointer is pinned by a `GCHandle` for the call, its `native int` form the pointer; the handle is left in a local
      // the call frees afterwards (`__lyric_cb_ud` and `__lyric_cb_call` of the AST lowering).
      case CvClosureAsPointer -> {
        if c.env.tokens.gcAlloc == 0 {
          fail(c, "a closure passed as a pointer without the GCHandle members")
          return true
        }
        val pin = newLocal(c, MNativeInt)
        lowerExprAhead(c, inner, ai)
        if not isDead(c) {
          emit(c, MCall(methodToken = c.env.tokens.gcAlloc))
          emit(c, MCall(methodToken = c.env.tokens.gcToIntPtr))
          emit(c, MDup)
          emit(c, MStloc(slot = pin))
          pins.add(pin)
        }
        true
      }
      case CvCallback -> {
        val name = match e.kind {
          case XCall(callee, _) -> match callee {
            case Direct(sym, _) -> match tirTopLevelFn(keyOfSym(c, sym)) {
              case Some(n) -> n.name
              case None -> ""
            }
            case _ -> ""
          }
          case _ -> ""
        }
        if name == "" {
          fail(c, "a callback argument of a call that is not a call of a top-level C binding")
          return true
        }
        val tok = c.env.funcToken(c.env.pkg + ".__lyric_cbt_" + name + "_" + toString(ai))
        if tok == 0 {
          fail(c, "a callback argument with no trampoline for " + name + " parameter " + toString(ai))
          return true
        }
        lowerExprAhead(c, inner, ai)
        if not isDead(c) {
          popValue(c, inner.ty)
          emit(c, MLdftn(methodToken = tok))
        }
        true
      }
      case _ -> false
    }
    case _ -> false
  }
}

/// Whether the argument `v` is a lambda for a parameter the host types as a delegate.
func takesTypedDelegate(param: in MsilType, v: in TExpr): Bool {
  match v.kind {
    case XLambda(_, _, _) -> isTypedDelegateTy(param) and not isErasedDelegateTy(param)
    case _ -> false
  }
}

/// Whether `v` is a function value that is not a lambda literal (a local, a function reference, a call's result) passed for a parameter the host types as
/// a delegate: it is the erased `Func`/`Action` of docs/52, which is not the host's delegate type (D1474).
func takesAdaptedDelegate(param: in MsilType, v: in TExpr): Bool {
  if not (isTypedDelegateTy(param) and not isErasedDelegateTy(param)) {
    return false
  }
  match v.kind {
    case XLambda(_, _, _) -> false
    case _ -> match v.ty { case TFunc(_, _, isAsync) -> not isAsync; case _ -> false }
  }
}

/// A function value `f` for a parameter the host types as the delegate `delegate`, as `{ p0, p1 -> f(p0, p1) }` built as that delegate (D1474): `f` is
/// evaluated once, where the argument is, and held by the closure; the delegate's `Invoke` has the parameter and result types of the function's own,
/// so a delegate whose types differ is refused by the lambda lowering with the types named.  The same re-wrapping a C# method-group conversion of a
/// delegate's `Invoke` makes, with the unboxing of the erased `Func` done inside the closure.
func lowerAdaptedDelegateArg(c: in LCtx, v: in TExpr, ai: in Int, delegate: in MsilType): Unit {
  val fps: List[TParamTy] = newList()
  var fret = tyUnit()
  match v.ty {
    case TFunc(ps, r, _) -> {
      for p in ps {
        fps.add(p)
      }
      fret = r
    }
    case _ -> {
      fail(c, "a function value of type " + showTy(c, v.ty))
      return
    }
  }
  val fmt = match msilTyOf(c.env, v.ty) {
    case Some(t) -> t
    case None -> {
      fail(c, "a function value of type " + showTy(c, v.ty))
      return
    }
  }
  val ord = c.lam.next[0]
  c.lam.next[0] = ord + 1
  val fid = LocalId(id = 1980000000 + ord)
  lowerExprAhead(c, v, ai)
  val ix = declareLocal(c, fid, fmt)
  emit(c, MStloc(slot = ix))
  var nid = 1990000000 + ord * 1000
  val lps: List[LocalDecl] = newList()
  val callArgs: List[TArg] = newList()
  var pi = 0
  for fp in fps {
    val pid = LocalId(id = 1981000000 + ord * 100 + pi)
    lps.add(LocalDecl(id = pid, name = "p" + toString(pi), ty = fp.ty, mutable = false))
    callArgs.add(TArgIn(value = TExpr(id = NodeId(id = nid), ty = fp.ty, span = v.span, kind = XLocal(local = pid))))
    nid = nid + 1
    pi = pi + 1
  }
  val fref = TExpr(id = NodeId(id = nid), ty = v.ty, span = v.span, kind = XLocal(local = fid))
  nid = nid + 1
  val call = TExpr(
    id = NodeId(id = nid),
    ty = fret,
    span = v.span,
    kind = XCall(callee = Indirect(fnValue = fref), args = callArgs)
  )
  nid = nid + 1
  val caps: List[Capture] = newList()
  caps.add(Capture(local = fid, mode = CmByValue))
  val lam = TExpr(
    id = NodeId(id = nid),
    ty = v.ty,
    span = v.span,
    kind = XLambda(params = lps, captures = caps, body = call)
  )
  c.pending[0] = c.pending[0] + ai
  lowerLambdaAs(c, lam, lps, caps, call, Some(value = delegate))
  c.pending[0] = c.pending[0] - ai
}

/// Whether two closed generic types are the same type spelled with a TypeRef (`MGenericInst`) in one place and by name (`MGenericInstByName`)
/// in the other: the erased `Func<object, object>` of a lambda and of a host parameter (D1442).
func sameClosedGeneric(a: in MsilType, b: in MsilType): Bool {
  match (a, b) {
    case (MGenericInst(_, ha, ta), MGenericInstByName(hb, tb)) -> ha == hb and ta == tb
    case (MGenericInstByName(ha, ta), MGenericInst(_, hb, tb)) -> ha == hb and ta == tb
    case _ -> false
  }
}

/// Whether `d` is the erased `Func<object, ..., object>` or `Action<object, ...>` of docs/52, which a lambda written without a delegate type already is.
func isErasedDelegateTy(d: in MsilType): Bool {
  match delegateSigOf(d) {
    case Some(sig) -> {
      if sig.count == 0 {
        return false
      }
      for t in sig {
        if t != MObject {
          return false
        }
      }
      true
    }
    case None -> false
  }
}

func lowerTypedDelegateArg(c: in LCtx, v: in TExpr, ai: in Int, delegate: in MsilType): Unit {
  c.pending[0] = c.pending[0] + ai
  match v.kind {
    case XLambda(ps, caps, body) -> lowerLambdaAs(c, v, ps, caps, body, Some(value = delegate))
    case _ -> ()
  }
  c.pending[0] = c.pending[0] - ai
}

/// A call of a callee the code generator registered: the arguments in order (the receiver of an instance callee first,
/// unchecked), each of the callee's parameter type, then the call.
func lowerKnownCall(c: in LCtx, e: in TExpr, cl: in TirCallee, args: in List[TArg]): Unit {
  lowerKnownCallWith(c, e, cl, args, true)
}

/// `checkResult` false: the callee returns a `Task` the caller awaits, so its MSIL result is not the TIR type of the call.
func lowerKnownCallWith(c: in LCtx, e: in TExpr, cl: in TirCallee, args: in List[TArg], checkResult: in Bool): Unit {
  val skip = if cl.isInstance { 1 } else { 0 }
  if cl.params.count + skip != args.count {
    fail(
      c,
      "a call with defaulted or omitted arguments: " + toString(args.count) + " arguments for " +
        toString(cl.params.count) +
        " parameters" +
        if cl.isInstance { " of an instance method" } else { "" }
    )
    return
  }
  val wbs: List[ElemWriteBack] = newList()
  val pins: List[Int] = newList()
  var ai = 0
  for a in args {
    match a {
      case TArgIn(v) -> {
        match v.ty {
          case TPrim(TPUnit) -> {
            // A `Unit` argument is evaluated for its effects and passed as the `null` of the `object` parameter (D271).
            if ai < skip or not isUnitSlotTy(cl.params[ai - skip]) {
              fail(c, "a Unit argument for a parameter that is not an object")
              return
            }
            lowerExprAhead(c, v, ai)
            if not isDead(c) {
              emit(c, MLdNull)
            }
          }
          case _ -> {
            if ai >= skip and lowerCallbackArg(c, e, v, ai, pins) {
              // A closure converted to a C callback, or a userdata pointer in the other spelling (D1358).
            } else if ai >= skip and takesTypedDelegate(cl.params[ai - skip], v) {
              // A lambda for a parameter the host types as a delegate is built as that delegate (D1353).
              lowerTypedDelegateArg(c, v, ai, cl.params[ai - skip])
            } else if ai >= skip and takesAdaptedDelegate(cl.params[ai - skip], v) {
              // A function value that is not a lambda literal, for a parameter the host types as a delegate (D1474).
              lowerAdaptedDelegateArg(c, v, ai, cl.params[ai - skip])
            } else {
              lowerCallArg(c, v, ai)
              if ai >= skip {
                match msilTyOf(c.env, v.ty) {
                  case Some(mt) -> if isHostStructOverObject(cl.params[ai - skip], mt) {
                    // A parameter the callee takes as the closed host struct, held here as `object` (D1465).
                    emit(c, MUnboxAny(typeToken = c.env.valueTypeToken(cl.params[ai - skip])))
                  } else if not (slotTyAgrees(c.env, cl.params[ai - skip], mt) or erasedParamTakes(cl.params[ai - skip], mt) or sameClosedGeneric(cl.params[ai - skip], mt)) {
                    fail(c, "an argument whose type " + msilTypeKey(mt) + " is not the parameter's " + msilTypeKey(cl.params[ai - skip]))
                  }
                  case None -> fail(c, "an argument of type " + showTy(c, v.ty))
                }
              }
            }
          }
        }
      }
      case TArgOut(place) -> lowerByrefArg(c, place, ai, skip, cl, true, wbs)
      case TArgInout(place) -> lowerByrefArg(c, place, ai, skip, cl, false, wbs)
    }
    ai = ai + 1
  }
  // A callee the AST lowering registered as returning `object` (a generic result it erases) has its result narrowed to the closed
  // reference type the TIR gives the call, as the AST lowering's `castObjectToMsil` does (D1258).
  var narrow: Option[MsilType] = None
  var boxStruct = false
  if checkResult {
    match msilTyOf(c.env, e.ty) {
      case Some(rt) -> if isHostStructOverObject(cl.ret, rt) {
        boxStruct = true
      } else if not slotTyAgrees(c.env, cl.ret, rt) {
        if erasesTo(cl.ret, rt) and narrowableErasedResult(rt) {
          narrow = Some(value = rt)
        } else {
          fail(c, "a call whose result type " + msilTypeKey(rt) + " is not the callee's " + msilTypeKey(cl.ret))
        }
      }
      case None -> fail(c, "a call result of type " + showTy(c, e.ty))
    }
  }
  if cl.isInstance {
    if cl.methodArgs.count > 0 {
      emit(c, MCallvirtSpec(methodToken = cl.token, typeArgs = cl.methodArgs))
    } else {
      emit(c, MCallvirt(methodToken = cl.token))
    }
  } else {
    emit(c, MCall(methodToken = cl.token))
  }
  match narrow {
    case Some(rt) -> emitUnboxFromErased(c, rt)
    case None -> ()
  }
  if boxStruct {
    emit(c, MBox(typeToken = c.env.valueTypeToken(cl.ret)))
  }
  for pin in pins {
    val skip = freshLabel(c)
    emit(c, MLdloc(slot = pin))
    emit(c, MBrFalse(label = skip))
    emit(c, MLdloc(slot = pin))
    emit(c, MCall(methodToken = c.env.tokens.gcFromIntPtr))
    val handle = newLocal(c, c.env.tokens.gcHandleTy)
    emit(c, MStloc(slot = handle))
    emit(c, MLdloca(slot = handle))
    emit(c, MCall(methodToken = c.env.tokens.gcFree))
    emit(c, MLabel(id = skip))
  }
  for wb in wbs {
    if wb.kind == 1 {
      // A value type is unboxed only when the callee wrote one (a missed lookup leaves the temporary null, and `unbox.any` of
      // null throws); the caller's local then keeps the value it held.
      val unwritten = freshLabel(c)
      if isScalarSliceElem(wb.el) and wb.el != MString {
        emit(c, MLdloc(slot = wb.tmpSlot))
        emit(c, MBrFalse(label = unwritten))
      }
      emit(c, MLdloc(slot = wb.tmpSlot))
      emitUnboxFromErased(c, wb.el)
      match wb.local {
        case Some(id) -> storeLocal(c, id)
        case None -> ()
      }
      emit(c, MLabel(id = unwritten))
    } else {
      emit(c, MLdloc(slot = wb.recvSlot))
      emit(c, MLdloc(slot = wb.idxSlot))
      emit(c, MLdloc(slot = wb.tmpSlot))
      emit(c, MListOp(op = LoSetItem, elemTy = wb.el))
    }
  }
}

/// Builds the closed case `gc` at `targs`: its fields are on the stack already.
func emitGenericCaseNew(c: in LCtx, gc: in TirGenericCase, targs: in List[MsilType]): Unit {
  if gc.byName {
    emit(
      c,
      MNewobjGenericByName(
        headFqn = gc.className + "`" + toString(gc.owner.arity),
        typeArgs = targs,
        ctorParams = gc.ctorParams
      )
    )
  } else {
    emit(c, MNewobjGenericCase(typeRefRow = gc.caseRow, typeArgs = targs, ctorParams = gc.ctorParams))
  }
}

/// The standard library's `Option[T]` at the type of `t`: the instance's arguments and the layouts of `Some` and `None`.
func optionOf(c: in LCtx, t: in Ty): Option[OptionLayout] {
  val ot = match msilTyOf(c.env, t) { case Some(x) -> x; case None -> return None }
  val some = match c.env.optionSome { case Some(g) -> g; case None -> return None }
  val none = match c.env.optionNone { case Some(g) -> g; case None -> return None }
  match instanceArgs(ot, some.owner) {
    case Some(targs) -> Some(value = OptionLayout(ty = ot, targs = targs, some = some, none = none))
    case None -> None
  }
}

record OptionLayout {
  ty: MsilType
  targs: List[MsilType]
  some: TirGenericCase
  none: TirGenericCase
}

/// `tryGetValue(map, key, out value)` of the standard library's host seam, the body of the instances of `mapGet` and the other `Map`
/// readers: `Dictionary.TryGetValue` with the value written through the `out` argument's address, leaving the `Bool` (D1144).
func lowerTryGetValue(c: in LCtx, args: in List[TArg]): Bool {
  val m = match args[0] { case TArgIn(v) -> v; case _ -> return false }
  val k = match args[1] { case TArgIn(v) -> v; case _ -> return false }
  val place = match args[2] { case TArgOut(p) -> p; case _ -> return false }
  val kv = match mapTys(c.env, m.ty) {
    case Some(kv) -> kv
    case None -> {
      fail(c, "tryGetValue at types the code generator does not lay out")
      return true
    }
  }
  val params: List[MsilType] = newList()
  params.add(MObject)
  params.add(kv[0])
  params.add(kv[1])
  lowerExpr(c, m)
  lowerElem(c, kv[0], k, 1)
  lowerByrefArg(c, place, 2, 0, TirCallee(token = 0, params = params, ret = MBool), true, newList())
  emit(c, MDictOp(op = DoTryGetValue, keyTy = kv[0], valTy = kv[1]))
  true
}

/// Calls of the standard library's generic helpers on `Option` and `Map` that every program uses, lowered in place
/// instead of through an instance of the generic function: `mapGet`, `isSome`, `isNone`, `unwrapOr` (D974). True when
/// `key` names one, whether or not it lowered.
func lowerStdGeneric(c: in LCtx, e: in TExpr, fullKey: in String, args: in List[TArg]): Bool {
  // The key carries the parameter types of the overload: `Std.Core::isSome(Option[T])`.
  val headKey = match Str.indexOf(fullKey, "(") { case Some(i) -> Str.substring(fullKey, 0, i); case None -> fullKey }
  // An instance of the generic (`Std.Collections::mapGet[Int,Bool]`, made by `Tir.Mono` where the standard library is part of the
  // build) is the same operation at its closed types.
  val key = match Str.indexOf(headKey, "[") { case Some(i) -> Str.substring(headKey, 0, i); case None -> headKey }
  if key == "Std.CollectionsHost::tryGetValue" and args.count == 3 {
    return lowerTryGetValue(c, args)
  }
  // `dictGetKeys(m)` and `dictGetValues(m)`: the host's key and value views, `m.get_Keys()` and `m.get_Values()` (D1149).  The view has
  // no MSIL type (`msilTyOf` of the host's `KeyCollection` is `None`), so any consumer but the `for` of `lowerForHost` fails on it.
  if (key == "Std.CollectionsHost::dictGetKeys" or key == "Std.CollectionsHost::dictGetValues") and args.count == 1 {
    match args[0] {
      case TArgIn(m) -> match mapTys(c.env, m.ty) {
        case Some(kv) -> {
          lowerExpr(c, m)
          emit(
            c,
            MDictOp(
              op = if key == "Std.CollectionsHost::dictGetKeys" { DoGetKeys } else { DoGetValues },
              keyTy = kv[0],
              valTy = kv[1]
            )
          )
        }
        case None -> fail(c, key + " at types the code generator does not lay out")
      }
      case _ -> return false
    }
    return true
  }
  val vals: List[TExpr] = newList()
  for a in args {
    match a {
      case TArgIn(v) -> vals.add(v)
      case _ -> return false
    }
  }
  val known = key == "Std.Collections::mapGet" or key == "Std.Core::isSome" or key == "Std.Core::isNone" or
    key == "Std.Core::unwrapOr"
  if not known {
    return false
  }
  if key == "Std.Collections::mapGet" and vals.count == 2 {
    val kv = match mapTys(c.env, vals[0].ty) {
      case Some(kv) -> kv
      case None -> {
        fail(c, "the inlined " + key + " at types the code generator does not lay out")
        return true
      }
    }
    val ol = match optionOf(c, e.ty) {
      case Some(o) -> o
      case None -> {
        fail(c, "the inlined " + key + " at types the code generator does not lay out")
        return true
      }
    }
    // A map with a tuple in a position holds `object` (`mapElemTys`, D1466); the value is narrowed to the option's type after it is read.
    val erased = ol.targs.count == 1 and kv[1] == MObject and unitStorageSlotType(ol.targs[0]) != MObject
    if ol.targs.count != 1 or (unitStorageSlotType(ol.targs[0]) != kv[1] and not erased) {
      fail(c, "the inlined mapGet at a value type that is not the option's")
      return true
    }
    val tmp = newLocal(c, kv[1])
    val res = newLocal(c, ol.ty)
    val noneL = freshLabel(c)
    val endL = freshLabel(c)
    lowerExpr(c, vals[0])
    lowerElem(c, kv[0], vals[1], 1)
    emit(c, MLdloca(slot = tmp))
    emit(c, MDictOp(op = DoTryGetValue, keyTy = kv[0], valTy = kv[1]))
    emit(c, MBrFalse(label = noneL))
    emit(c, MLdloc(slot = tmp))
    if erased {
      emitUnboxFromErased(c, unitStorageSlotType(ol.targs[0]))
    }
    emitGenericCaseNew(c, ol.some, ol.targs)
    emit(c, MStloc(slot = res))
    emit(c, MBr(label = endL))
    emit(c, MLabel(id = noneL))
    c.dead[0] = false
    emitGenericCaseNew(c, ol.none, ol.targs)
    emit(c, MStloc(slot = res))
    emit(c, MLabel(id = endL))
    c.dead[0] = false
    emit(c, MLdloc(slot = res))
    return true
  }
  if (key == "Std.Core::isSome" or key == "Std.Core::isNone") and vals.count == 1 {
    val ol = match optionOf(c, vals[0].ty) {
      case Some(o) -> o
      case None -> {
        fail(c, "the inlined " + key + " at types the code generator does not lay out")
        return true
      }
    }
    val g = if key == "Std.Core::isSome" { ol.some } else { ol.none }
    lowerExpr(c, vals[0])
    emit(c, MIsinstGeneric(className = genericClassName(g, ol.ty), typeArgs = ol.targs))
    emit(c, MLdNull)
    emit(c, MCeq)
    emit(c, MLdcI4(v = 1))
    emit(c, MXor)
    return true
  }
  if key == "Std.Core::unwrapOr" and vals.count == 2 {
    val ol = match optionOf(c, vals[0].ty) {
      case Some(o) -> o
      case None -> {
        fail(c, "the inlined " + key + " at types the code generator does not lay out")
        return true
      }
    }
    val vt = match msilTyOf(c.env, e.ty) {
      case Some(t) -> t
      case None -> {
        fail(c, "the inlined " + key + " at types the code generator does not lay out")
        return true
      }
    }
    if ol.targs.count != 1 or unitStorageSlotType(ol.targs[0]) != vt or vt == MVoid {
      fail(c, "the inlined unwrapOr at a value type that is not the option's")
      return true
    }
    val oSlot = newLocal(c, ol.ty)
    val dSlot = newLocal(c, vt)
    val noneL = freshLabel(c)
    val endL = freshLabel(c)
    val cls = genericClassName(ol.some, ol.ty)
    lowerExpr(c, vals[0])
    emit(c, MStloc(slot = oSlot))
    lowerExpr(c, vals[1])
    emit(c, MStloc(slot = dSlot))
    emit(c, MLdloc(slot = oSlot))
    emit(c, MIsinstGeneric(className = cls, typeArgs = ol.targs))
    emit(c, MBrFalse(label = noneL))
    emit(c, MLdloc(slot = oSlot))
    emit(c, MCastclassGeneric(className = cls, typeArgs = ol.targs))
    emit(
      c,
      MLdfldGeneric(
        baseClassName = cls,
        typeArgs = ol.targs,
        fieldName = ol.some.fieldNames[0],
        fieldMsilType = ol.some.ctorParams[0]
      )
    )
    emit(c, MBr(label = endL))
    emit(c, MLabel(id = noneL))
    c.dead[0] = false
    emit(c, MLdloc(slot = dSlot))
    emit(c, MLabel(id = endL))
    c.dead[0] = false
    return true
  }
  false
}

/// Whether the call `e` of `cl` is an unawaited call of an async function: the callee's result is a task of the type the checker gave the call.
func isImplicitAwait(c: in LCtx, e: in TExpr, cl: in TirCallee): Bool {
  val aenv = c.aw[0].env
  if not aenv.isTask(cl.ret) {
    return false
  }
  match msilTyOf(c.env, e.ty) {
    case Some(rt) -> not aenv.isTask(rt) and
      (
        msilTypeKey(aenv.taskResultTy(cl.ret)) == msilTypeKey(rt) or
          (aenv.taskResultTy(cl.ret) == MObject and narrowableErasedResult(rt))
      )
    case None -> false
  }
}

/// Whether the call `e` of `cl`, outside a state machine, is an unawaited call of an async function: the callee's result is a task of the
/// type the checker gave the call (D1090).
func isImplicitBlockingAwait(c: in LCtx, e: in TExpr, cl: in TirCallee): Bool {
  val te = match c.env.tasks { case Some(t) -> t; case None -> return false }
  if not te.isTask(cl.ret) {
    return false
  }
  match msilTyOf(c.env, e.ty) {
    case Some(rt) -> not te.isTask(rt) and
      (
        msilTypeKey(te.taskResultTy(cl.ret)) == msilTypeKey(rt) or
          (te.taskResultTy(cl.ret) == MObject and narrowableErasedResult(rt))
      )
    case None -> false
  }
}

/// The member of a per-length class of a value-generic protected type that a call names (`push` of `Ring[3]` is `Ring__V3`'s), from the type
/// of its receiver.
func perLengthCalleeOf(c: in LCtx, sym: in SymbolId, args: in List[TArg]): Option[ValueInst] {
  if args.count == 0 or not c.env.valueMembers.containsKey(sym.id) {
    return None
  }
  val recvTy = match args[0] { case TArgIn(v) -> v.ty; case TArgInout(p) -> p.ty; case TArgOut(p) -> p.ty }
  match recvTy {
    case TNamed(ts, targs) -> valueInstOf(c.env, ts, targs)
    case _ -> None
  }
}

/// The call of a member of a generic per-length class (`Slots[String, 2].put`): through the closed instantiation of the receiver's class.
func lowerPerLengthGenericCall(c: in LCtx, e: in TExpr, sym: in SymbolId, args: in List[TArg]): Bool {
  match perLengthCalleeOf(c, sym, args) {
    case Some(vi) -> if vi.rest.count > 0 {
      match mapGet(c.env.valueGenericMethods, vi.cls + "#" + toString(sym.id)) {
        case Some(gm) -> {
          lowerGenericMethodCall(c, e, gm, vi.rest, args)
          return true
        }
        case None -> ()
      }
    }
    case None -> ()
  }
  false
}

func perLengthCallee(c: in LCtx, sym: in SymbolId, args: in List[TArg]): Option[TirCallee] {
  if args.count == 0 or not c.env.valueMembers.containsKey(sym.id) {
    return None
  }
  val recvTy = match args[0] { case TArgIn(v) -> v.ty; case TArgInout(p) -> p.ty; case TArgOut(p) -> p.ty }
  match recvTy {
    case TNamed(ts, targs) -> match valueClassOf(c.env, ts, targs) {
      case Some(cn) -> mapGet(c.env.valueCallees, cn + "#" + toString(sym.id))
      case None -> None
    }
    case _ -> None
  }
}

func lowerCall(c: in LCtx, e: in TExpr, callee: in Callee, args: in List[TArg]): Unit {
  match callee {
    case Intrinsic(op) -> lowerIntrinsic(c, e, op, args)
    case Direct(sym, typeArgs) -> {
      if args.count == 0 and Str.startsWith(keyOfSym(c, sym), "Std.CollectionsHost::newList") {
        match listElemTy(c.env, e.ty) {
          case Some(el) -> {
            emit(c, MListOp(op = LoCtor, elemTy = el))
            return
          }
          case None -> ()
        }
      }
      // `newListWithCapacity(n)`: the capacity is a hint; the argument is evaluated for its effects and dropped (D1120).
      if args.count == 1 and Str.startsWith(keyOfSym(c, sym), "Std.CollectionsHost::newListWithCapacity") {
        match listElemTy(c.env, e.ty) {
          case Some(el) -> match args[0] {
            case TArgIn(v) -> {
              lowerExpr(c, v)
              popValue(c, v.ty)
              emit(c, MListOp(op = LoCtor, elemTy = el))
              return
            }
            case _ -> ()
          }
          case None -> ()
        }
      }
      if args.count == 0 and Str.startsWith(keyOfSym(c, sym), "Std.CollectionsHost::newSet") and c.env.tokens.setCtor != 0 {
        match setElemTy(c.env, e.ty) {
          case Some(_) -> {
            emit(c, MNewobj(ctorToken = c.env.tokens.setCtor))
            return
          }
          case None -> ()
        }
      }
      if args.count == 0 and Str.startsWith(keyOfSym(c, sym), "Std.CollectionsHost::newMap") {
        match mapTys(c.env, e.ty) {
          case Some(kv) -> {
            emit(c, MDictOp(op = DoCtor, keyTy = kv[0], valTy = kv[1]))
            return
          }
          case None -> ()
        }
      }
      if (typeArgs.count > 0 or Str.contains(keyHead(keyOfSym(c, sym)), "[")) and lowerStdGeneric(c, e, keyOfSym(c, sym), args) {
        return
      }
      // A method of an `impl` for another package's generic type is a static method of a class generic over the
      // `impl`'s parameters (#10456).
      if typeArgs.count > 0 {
        match mapGet(c.env.ownerCallees, sym.id) {
          case Some(gm) -> {
            lowerOwnerInstanceCall(c, e, gm, args, typeArgs)
            return
          }
          case None -> ()
        }
      }
      if typeArgs.count > 0 {
        match mapGet(c.env.genericMethods, sym.id) {
          case Some(gm) -> {
            lowerGenericDirectCall(c, e, gm, typeArgs, args)
            return
          }
          case None -> ()
        }
      }
      if typeArgs.count > 0 {
        match c.env.externOf(sym.id) {
          case ExGenericMethod(gm) -> {
            lowerGenericDirectCall(c, e, gm, typeArgs, args)
            return
          }
          case _ -> ()
        }
      }
      if typeArgs.count > 0 {
        // A member of a per-length class of a value-generic protected type: the lengths are the class, not type arguments of the call.
        match perLengthCallee(c, sym, args) {
          case Some(cl) -> {
            lowerKnownCall(c, e, cl, args)
            return
          }
          case None -> ()
        }
        if lowerPerLengthGenericCall(c, e, sym, args) {
          return
        }
      }
      if typeArgs.count > 0 {
        // A method of an `impl` with type parameters of its own is a generic instance method (#9555).
        match mapGet(c.env.callees, sym.id) {
          case Some(cl) -> if cl.isInstance { lowerMethodInstCall(c, e, cl, typeArgs, args); return }
          case None -> ()
        }
        match c.env.externGenericAt(sym.id, args.count) {
          case Some(gm) -> {
            lowerGenericDirectCall(c, e, gm, typeArgs, args)
            return
          }
          case None -> ()
        }
        fail(c, genericCallRefusal() + keyOfSym(c, sym))
        return
      }
      match mapGet(c.env.ownerCallees, sym.id) {
        case Some(gm) -> {
          lowerOwnerInstanceCall(c, e, gm, args)
          return
        }
        case None -> ()
      }
      val neverReturns = isNever(e.ty)
      val known = match perLengthCallee(c, sym, args) {
        case Some(cl) -> Some(value = cl)
        case None -> match mapGet(c.env.callees, sym.id) {
          case Some(cl) -> Some(value = cl)
          case None -> match c.env.externOf(sym.id) {
            case ExCallee(cl) -> Some(value = cl)
            case _ -> None
          }
        }
      }
      match known {
        case None -> fail(c, "a call of a function the code generator does not know: " + keyOfSym(c, sym))
        case Some(cl) -> {
          // A call of an async function inside an async function is awaited in place (the AST lowering's `awaitAsyncCalls`): the
          // checker gives the call the awaited type, so it lowers as the `await` of itself.
          if c.aw.count > 0 and not isGenSm(c) and isImplicitAwait(c, e, cl) {
            lowerAwait(c, e, e)
            return
          }
          // A call of an async function in a plain function (or an async generator) blocks on the task, as the AST lowering does.
          if (c.aw.count == 0 or isGenSm(c)) and isImplicitBlockingAwait(c, e, cl) {
            lowerBlockingAwait(c, e, e)
            return
          }
          lowerKnownCall(c, e, cl, args)
          // A call that never returns ends the path: the `throw` after it is never reached, and gives the code after it the
          // empty stack a join point needs.
          if neverReturns {
            emit(c, MLdNull)
            emit(c, MThrow)
          }
        }
      }
    }
    case Interface(iface, ifaceArgs, method, typeArgs) -> {
      if typeArgs.count > 0 {
        if ifaceArgs.count > 0 {
          match mapGet(c.env.genericMethods, method.id) {
            case Some(gm) -> lowerGenericMethodCallWith(c, e, gm, ifaceArgs, args, typeArgs)
            case None -> match c.env.externOf(method.id) {
              case ExGenericMethod(gm) -> lowerGenericMethodCallWith(c, e, gm, ifaceArgs, args, typeArgs)
              case _ -> fail(
                c,
                "a call of a generic method of a generic interface the code generator does not know: " +
                  keyOfSym(c, method)
              )
            }
          }
          return
        }
        val callee = match mapGet(c.env.callees, method.id) {
          case Some(cl) -> Some(value = cl)
          case None -> match c.env.externOf(method.id) { case ExCallee(cl) -> Some(value = cl); case _ -> None }
        }
        match callee {
          case Some(cl) -> lowerMethodInstCall(c, e, cl, typeArgs, args)
          case None -> fail(
            c,
            "a call of a generic method of an interface the code generator does not know: " + keyOfSym(c, method)
          )
        }
        return
      }
      if ifaceArgs.count > 0 {
        match mapGet(c.env.genericMethods, method.id) {
          case Some(gm) -> lowerGenericMethodCall(c, e, gm, ifaceArgs, args)
          case None -> match c.env.externOf(method.id) {
            case ExGenericMethod(gm) -> lowerGenericMethodCall(c, e, gm, ifaceArgs, args)
            case _ -> fail(
              c,
              "a call of a generic interface method the code generator does not know: " +
                keyOfSym(c, method)
            )
          }
        }
        return
      }
      val known = match mapGet(c.env.callees, method.id) {
        case Some(cl) -> Some(value = cl)
        case None -> match c.env.externOf(method.id) { case ExCallee(cl) -> Some(value = cl); case _ -> None }
      }
      match known {
        case Some(cl) -> lowerKnownCall(c, e, cl, args)
        case None -> fail(c, "a call of an interface method the code generator does not know: " + keyOfSym(c, method))
      }
    }
    case Indirect(fnValue) -> lowerIndirectCall(c, e, fnValue, args, false)
    case Extern(member) -> lowerHostCall(c, e, member, args)
    case _ -> fail(c, "a call of this kind")
  }
}

/// A call of a method of a generic type on a receiver of its closed type (D1299): the receiver and the arguments in order, each
/// of the method's parameter type at the type's arguments, then a `callvirt` of a MemberRef parented at the closed instantiation
/// with the method's open signature, as the AST lowering's `lowerGenericRecvCallMsil`.  `ownerArgs` are the type's arguments: an
/// interface call's own, a direct call's those of the receiver's type.
func lowerGenericMethodCall(
  c: in LCtx,
  e: in TExpr,
  gm: in TirGenericMethod,
  ownerArgs: in List[Ty],
  args: in List[TArg],
): Unit {
  val none: List[Ty] = newList()
  lowerGenericMethodCallWith(c, e, gm, ownerArgs, args, none)
}

func lowerGenericMethodCallWith(
  c: in LCtx,
  e: in TExpr,
  gm: in TirGenericMethod,
  ownerArgs: in List[Ty],
  args: in List[TArg],
  methodTypeArgs: in List[Ty],
): Unit {
  if gm.arity != ownerArgs.count or gm.params.count + 1 != args.count {
    fail(c, "a call of a method of a generic type with defaulted or omitted arguments")
    return
  }
  val targs: List[MsilType] = newList()
  for a in ownerArgs {
    match msilTyOf(c.env, a) {
      case Some(t) -> targs.add(t)
      case None -> {
        fail(c, "a generic type argument of type " + showTy(c, a))
        return
      }
    }
  }
  val margs = match methodArgTys(c, methodTypeArgs) { case Some(m) -> m; case None -> return }
  var ai = 0
  for a in args {
    match a {
      case TArgIn(v) -> {
        match v.ty {
          case TPrim(TPUnit) -> {
            fail(c, "a Unit argument")
            return
          }
          case _ -> ()
        }
        lowerExprAhead(c, v, ai)
        if ai >= 1 {
          val want = substMethodVars(substTypeVars(gm.params[ai - 1], targs), margs)
          match msilTyOf(c.env, v.ty) {
            case Some(mt) -> if not (slotTyAgrees(c.env, want, mt) or erasedParamTakes(want, mt)) {
              fail(c, "an argument whose type " + msilTypeKey(mt) + " is not the parameter's " + msilTypeKey(want))
              return
            }
            case None -> {
              fail(c, "an argument of type " + showTy(c, v.ty))
              return
            }
          }
        }
      }
      case TArgOut(place) -> {
        if not lowerGenericByrefArg(c, gm, targs, margs, place, ai, true) {
          return
        }
      }
      case TArgInout(place) -> {
        if not lowerGenericByrefArg(c, gm, targs, margs, place, ai, false) {
          return
        }
      }
    }
    ai = ai + 1
  }
  val closedRet = substMethodVars(substTypeVars(gm.ret, targs), margs)
  var narrowErased: Option[MsilType] = None
  match msilTyOf(c.env, e.ty) {
    case Some(rt) -> if gm.retSelf and closedRet == MObject and rt != MObject {
      narrowErased = Some(value = rt)
    } else if not slotTyAgrees(c.env, closedRet, rt) {
      fail(
        c,
        "a call of a method of a generic type whose result type " + msilTypeKey(rt) + " is not " + msilTypeKey(closedRet)
      )
      return
    }
    case None -> {
      fail(c, "a call result of type " + showTy(c, e.ty))
      return
    }
  }
  val sigParams: List[MsilType] = newList()
  var pi = 0
  for pt in gm.params {
    if pi < gm.byref.count and gm.byref[pi] {
      sigParams.add(MByRef(inner = pt))
    } else {
      sigParams.add(pt)
    }
    pi = pi + 1
  }
  if margs.count > 0 {
    emit(
      c,
      MCallvirtGenericSpec(
        baseClassName = gm.className + "`" + toString(gm.arity),
        typeArgs = targs,
        methodName = gm.name,
        paramTypes = sigParams,
        retType = gm.ret,
        methodArgs = margs
      )
    )
  } else {
    emit(
      c,
      MCallvirtGeneric(
        baseClassName = gm.className + "`" + toString(gm.arity),
        typeArgs = targs,
        methodName = gm.name,
        paramTypes = sigParams,
        retType = gm.ret
      )
    )
  }
  match narrowErased {
    case Some(rt) -> emitUnboxFromErased(c, rt)
    case None -> ()
  }
}

/// An `out` or `inout` argument of a method of a generic type (D1428): the address of the place, whose type must be the parameter's at the type's
/// arguments.  A place that needs a temporary and a write-back stays on the AST path.  False after a failure.
func lowerGenericByrefArg(
  c: in LCtx,
  gm: in TirGenericMethod,
  targs: in List[MsilType],
  margs: in List[MsilType],
  place: in TPlace,
  ai: in Int,
  isOut: in Bool,
): Bool {
  if ai < 1 or ai - 1 >= gm.byref.count or not gm.byref[ai - 1] {
    fail(c, "an out or inout argument of a call of a method of a generic type")
    return false
  }
  val closed: List[MsilType] = newList()
  for p in gm.params {
    closed.add(substMethodVars(substTypeVars(p, targs), margs))
  }
  val cl = TirCallee(token = 0, params = closed, ret = MVoid, isInstance = true)
  val wbs: List[ElemWriteBack] = newList()
  lowerByrefArg(c, place, ai, 1, cl, isOut, wbs)
  if wbs.count > 0 {
    fail(c, "an out or inout argument of a method of a generic type that needs a temporary")
    return false
  }
  true
}

/// The MSIL types of a call's method type arguments, or `None` after a failure.  `Unit` cannot be one.
func methodArgTys(c: in LCtx, typeArgs: in List[Ty]): Option[List[MsilType]] {
  val margs: List[MsilType] = newList()
  for a in typeArgs {
    match msilTyOf(c.env, a) {
      case Some(MVoid) -> {
        fail(c, "a method type argument of type Unit")
        return None
      }
      case Some(t) -> margs.add(t)
      case None -> {
        fail(c, "a method type argument of type " + showTy(c, a))
        return None
      }
    }
  }
  Some(value = margs)
}

/// A call of a method with type parameters of its own (#9555): `cl` closed over the call's type arguments, reached through a
/// MethodSpec.
func lowerMethodInstCall(c: in LCtx, e: in TExpr, cl: in TirCallee, typeArgs: in List[Ty], args: in List[TArg]): Unit {
  match closedMethodCallee(c, cl, typeArgs) {
    case Some(closed) -> lowerKnownCall(c, e, closed, args)
    case None -> ()
  }
}

/// `cl`, a method with type parameters of its own, closed over `typeArgs`; `None` after a failure.
func closedMethodCallee(c: in LCtx, cl: in TirCallee, typeArgs: in List[Ty]): Option[TirCallee] {
  val margs = match methodArgTys(c, typeArgs) { case Some(m) -> m; case None -> return None }
  val params: List[MsilType] = newList()
  for p in cl.params {
    params.add(substMethodVars(p, margs))
  }
  Some(value = cl.copy(params = params, ret = substMethodVars(cl.ret, margs), methodArgs = margs))
}

/// A call of an owner instance (D1425): the arguments in order, each of the instance's own parameter type (the caller is itself a member of
/// the same generic type, or another owner instance, so its `!i` are the class's), then a `call` of the static method through the open
/// instantiation of its generic class.
func lowerOwnerInstanceCall(
  c: in LCtx,
  e: in TExpr,
  gm: in TirGenericMethod,
  args: in List[TArg],
  closedArgs: in List[Ty] = newList(),
): Unit {
  // From inside the generic type the class arguments are its own parameters; from outside they are the call's type
  // arguments (a method of an `impl` for another package's generic type, #10456).
  val inside = ownerArity(c.env) == gm.arity
  if (not inside and closedArgs.count != gm.arity) or gm.params.count != args.count {
    fail(c, "a call of an owner instance from outside its generic type")
    return
  }
  val classArgs: List[MsilType] = newList()
  if inside {
    for t in ownerOpenArgs(gm.arity) {
      classArgs.add(t)
    }
  } else {
    for t in closedArgs {
      match msilTyOf(c.env, t) {
        case Some(mt) -> classArgs.add(mt)
        case None -> {
          fail(c, "a type argument " + showTy(c, t) + " of an owner instance")
          return
        }
      }
    }
  }
  var ai = 0
  for a in args {
    match a {
      case TArgIn(v) -> {
        lowerExprAhead(c, v, ai)
        val want = gm.params[ai]
        match msilTyOf(c.env, v.ty) {
          case Some(mt) -> if inside and not (slotTyAgrees(c.env, want, mt) or erasedParamTakes(want, mt)) {
            fail(c, "an argument whose type " + msilTypeKey(mt) + " is not the parameter's " + msilTypeKey(want))
            return
          }
          case None -> {
            fail(c, "an argument of type " + showTy(c, v.ty))
            return
          }
        }
      }
      case _ -> {
        fail(c, "an out or inout argument of a call of an owner instance")
        return
      }
    }
    ai = ai + 1
  }
  match msilTyOf(c.env, e.ty) {
    case Some(rt) -> if inside and not slotTyAgrees(c.env, gm.ret, rt) {
      fail(c, "a call of an owner instance whose result type " + msilTypeKey(rt) + " is not " + msilTypeKey(gm.ret))
      return
    }
    case None -> {
      fail(c, "a call result of type " + showTy(c, e.ty))
      return
    }
  }
  emit(
    c,
    MCallStaticGeneric(
      baseClassName = closureHeadOf(gm.className, gm.arity),
      typeArgs = classArgs,
      methodName = gm.name,
      paramTypes = gm.params,
      retType = gm.ret
    )
  )
}

/// A direct call of a method of a generic type: the type arguments are those of the receiver's type.
func lowerGenericDirectCall(
  c: in LCtx, e: in TExpr, gm: in TirGenericMethod, typeArgs: in List[Ty], args: in List[TArg]
): Unit {
  // The call's type arguments are the receiver's, then the method's own (#9555).
  if typeArgs.count < gm.arity or args.count == 0 {
    fail(c, "a generic method of a generic type")
    return
  }
  val methodTypeArgs: List[Ty] = newList()
  for k in gm.arity ..< typeArgs.count {
    methodTypeArgs.add(typeArgs[k])
  }
  match args[0] {
    case TArgIn(recv) -> match recv.ty {
      case TNamed(_, rargs) -> if rargs.count == gm.arity {
        lowerGenericMethodCallWith(c, e, gm, rargs, args, methodTypeArgs)
      } else {
        fail(c, "a method of a generic type called on a receiver of type " + showTy(c, recv.ty))
      }
      case _ -> fail(
        c,
        "a method of a generic type called on a receiver of type " + showTy(c, recv.ty)
      )
    }
    case _ -> fail(c, "a method of a generic type called on an out or inout receiver")
  }
}

/// The key of a function without its parameter list: `Pkg::name[Targs]` of `Pkg::name[Targs](Params)`.
func keyHead(key: in String): String {
  match Str.indexOf(key, "(") {
    case Some(i) -> Str.substring(key, 0, i)
    case None -> key
  }
}

/// The element or key and value types of a `List` or `Dictionary` value of type `t`, when `fqn` is that class, appended to `into`
/// (D1449: the two host collections are typed closed; other generic host types are not).
func addCollectionOwnerArgs(t: in MsilType, fqn: in String, into: in List[MsilType]): Unit {
  match t {
    case MConcreteList(e) -> if fqn == "System.Collections.Generic.List`1" { into.add(e) }
    case MConcreteMap(k, v) -> if fqn == "System.Collections.Generic.Dictionary`2" { into.add(k); into.add(v) }
    case _ -> ()
  }
}

/// The type of an argument that is a slice passed as a generic collection interface (D1680), for choosing the
/// member: the closed interface, so that `Sum(IEnumerable<int>)` is told from `Sum(IEnumerable<long>)`.  Such a
/// type is otherwise erased to `object` (D1166).  None for any other argument.
func hostSliceArgTy(c: in LCtx, v: in TExpr): Option[MsilType] {
  match v.kind {
    case XConvert(k, inner) -> match k {
      case CvBoxToHost(h) -> {
        val isSlice = match inner.ty { case TSlice(_) -> true; case _ -> false }
        if not isSlice or h.args.count != 1 or not isHostSliceCollection(h) {
          return None
        }
        // A member's parameter type carries its type argument apart from the name, without the arity suffix.
        val head = if h.name.contains("`") { h.name } else { h.name + "`1" }
        match (c.env.hostTy(head), msilTyOf(c.env, h.args[0])) {
          case (Some(MClassRef(code, _)), Some(el)) -> {
            val targs: List[MsilType] = newList()
            targs.add(hostPrimitive(el))
            Some(value = MGenericInst(typeRefCode = code, headFqn = head, typeArgs = targs))
          }
          case _ -> None
        }
      }
      case _ -> None
    }
    case _ -> None
  }
}

/// A call of a host member: the receiver (an instance member's first argument) and the arguments are lowered in place, each
/// followed by the coercion the code generator's plan gives it, then the plan's tail makes the call (D1134).
func lowerHostCall(c: in LCtx, e: in TExpr, member: in HostMemberRef, args: in List[TArg]): Unit {
  val instanceMember = not member.isStatic and
    match member.kind {
      case HMMethod -> true
      case HMPropertyGet -> true
      case HMFieldGet -> true
      case HMFieldSet -> true
      case _ -> false
    }
  if member.owner.args.count > 0 and not instanceMember {
    fail(c, "a call of a static member or a constructor of a generic host type")
    return
  }
  val kind = match member.kind {
    case HMMethod -> if member.isStatic { 0 } else { 1 }
    case HMConstructor -> 2
    case HMPropertyGet -> if member.isStatic { 4 } else { 3 }
    case HMFieldGet -> if member.isStatic { 7 } else { 8 }
    case HMFieldSet -> {
      if member.isStatic {
        fail(c, "a write of a static host field")
        return
      }
      9
    }
    case HMPropertySet -> if member.isStatic { 6 } else { 5 }
    case _ -> {
      fail(c, "a host indexer")
      return
    }
  }
  val skip = if kind == 1 or kind == 3 or kind == 5 or kind == 8 or kind == 9 { 1 } else { 0 }
  val tys: List[MsilType] = newList()
  for a in args {
    match a {
      case TArgIn(v) -> match msilTyOf(c.env, v.ty) {
        case Some(MVoid) -> {
          fail(c, "a Unit argument of a host call")
          return
        }
        case Some(t) -> tys.add(
          match hostSliceArgTy(c, v) {
            case Some(it) -> it
            case None -> hostPrimitive(t)
          }
        )
        case None -> {
          fail(c, "a host call argument of type " + showTy(c, v.ty))
          return
        }
      }
      case _ -> {
        fail(c, "an out or inout argument of a host call")
        return
      }
    }
  }
  if tys.count < skip {
    fail(c, "a host call without its receiver")
    return
  }
  val recvTy = if skip == 1 { Some(value = tys[0]) } else { None }
  val argTys: List[MsilType] = newList()
  var k = skip
  while k < tys.count {
    argTys.add(tys[k])
    k = k + 1
  }
  val ownerArgs: List[MsilType] = newList()
  for oa in member.owner.args {
    match msilTyOf(c.env, oa) {
      case Some(ot) -> ownerArgs.add(ot)
      case None -> {
        fail(c, "a host owner type argument of type " + showTy(c, oa))
        return
      }
    }
  }
  // `ListOf.new()` on a generic alias names the open host type; the closed type it constructs is the call's own result
  // type, and its arguments close the constructor's signature.
  if kind == 2 and ownerArgs.count == 0 {
    match msilTyOf(c.env, e.ty) {
      case Some(rt) -> addCollectionOwnerArgs(rt, member.owner.name, ownerArgs)
      case None -> ()
    }
    if ownerArgs.count == 0 {
      match closedHostCtorArgs(c.env, e.ty) {
        case Some(cargs) -> {
          for ca in cargs {
            ownerArgs.add(ca)
          }
        }
        case None -> ()
      }
    }
  }
  val q = HostCallQuery(
    clrFqn = member.owner.name,
    name = member.name,
    kind = kind,
    recvTy = recvTy,
    argTys = argTys,
    ownerArgs = ownerArgs
  )
  val plan = match c.env.hostCall(q) {
    case Some(p) -> p
    case None if kind == 9 -> {
      fail(
        c,
        "a write of a host field that is not writable (not public, read-only, of a value type, or taking a value of another type): " +
          member.owner.name +
          "." +
          member.name
      )
      return
    }
    case None -> {
      fail(
        c,
        "a host call the code generator does not resolve (no matching overload, a generic method, a value-type receiver or a Char result): " +
          member.owner.name +
          "." +
          member.name
      )
      return
    }
  }
  if plan.coercions.count != argTys.count {
    fail(c, "a host call whose plan covers a different number of arguments")
    return
  }
  // A generic struct the host returns (`ValueTuple<int, int>` from `ValueTuple.Create`) is held as `object`, its type arguments erased as the AST
  // lowering holds it: the result is boxed (D1465).
  var boxResult = false
  match msilTyOf(c.env, e.ty) {
    // A reference the host returns where the AST lowering's signature says `object` (a `Task[T]`, whose MSIL type is erased) is the same
    // reference: no conversion is needed to widen it.
    case Some(MObject) -> match plan.ret {
      case MValueTypeGenericInst(_, _, _) -> {
        boxResult = true
      }
      case _ -> if not isHostReference(plan.ret) and not isObjectTy(plan.ret) {
        fail(c, "a host call whose result type " + msilTypeKey(plan.ret) + " is not " + msilTypeKey(MObject))
        return
      }
    }
    case Some(rt) -> if rt != plan.ret and not (rt == MObject and isHostReference(plan.ret)) and not (isObjectTy(rt) and isObjectTy(plan.ret)) and not isInt16ForInt(rt, plan.ret) and not (rt == MByte and plan.ret == MInt) and not (kind == 7 and rt == MChar and plan.ret == MInt) {
      fail(c, "a host call whose result type " + msilTypeKey(plan.ret) + " is not " + msilTypeKey(rt))
      return
    }
    case None -> {
      fail(c, "a host call result of type " + showTy(c, e.ty))
      return
    }
  }
  if c.aw.count > 0 and isTaskResult(c, plan.ret) {
    fail(c, "a host call that returns a Task in an async function")
    return
  }
  var ai = 0
  for a in args {
    match a {
      case TArgIn(v) -> {
        lowerExprAhead(c, v, ai)
        if ai >= skip {
          for ins in plan.coercions[ai - skip] {
            emit(c, ins)
          }
        } else if plan.recvTypeTok != 0 {
          // A closed generic host type is held as `object`: a class is cast to its closed type, a struct unboxed into a temporary whose address
          // the call takes.
          match plan.recvLocalTy {
            case Some(lt) -> {
              emit(c, MUnboxAny(typeToken = plan.recvTypeTok))
              val tmp = newLocal(c, lt)
              emit(c, MStloc(slot = tmp))
              emit(c, MLdloca(slot = tmp))
            }
            case None -> emit(c, MCastclass(typeToken = plan.recvTypeTok))
          }
        } else if hostValueReceiver(recvTy) and plan.boxReceiver {
          // A method the struct inherits from a reference type is called on the boxed value (D1465).
          emitBoxForErased(c, tys[0])
        } else if hostValueReceiver(recvTy) {
          // The method of a value type takes its receiver by address: the value goes in a temporary whose address is passed (D1259).
          val tmp = newLocal(c, tys[0])
          emit(c, MStloc(slot = tmp))
          emit(c, MLdloca(slot = tmp))
        }
      }
      case _ -> ()
    }
    ai = ai + 1
  }
  val scratchSlots: List[Int] = newList()
  for st in plan.scratchTys {
    scratchSlots.add(newLocal(c, st))
  }
  for ins in plan.tail {
    emit(c, withScratchSlots(ins, scratchSlots))
  }
  if plan.charGuardCtor != 0 {
    emitSurrogateGuard(c, plan.charGuardCtor, plan.charGuardMsg)
  }
  if boxResult {
    emit(c, MBox(typeToken = c.env.valueTypeToken(plan.ret)))
  }
}

/// The instruction `ins` of a host call plan's tail with a scratch slot of the plan (`hostScratchSlotBase() + i`) named by the local the lowering
/// allocated for it (`scratchSlots[i]`).
func withScratchSlots(ins: in MInsn, scratchSlots: in List[Int]): MInsn {
  val base = hostScratchSlotBase()
  match ins {
    case MLdloca(slot) -> if slot >= base { MLdloca(slot = scratchSlots[slot - base]) } else { ins }
    case MLdloc(slot) -> if slot >= base { MLdloc(slot = scratchSlots[slot - base]) } else { ins }
    case MStloc(slot) -> if slot >= base { MStloc(slot = scratchSlots[slot - base]) } else { ins }
    case _ -> ins
  }
}

/// Whether a callee's slot `slot` is a closed host struct (`ValueTask<int>`) that the TIR lowering holds as `object` (`got`): the value is unboxed
/// where it is passed and boxed where it is returned (D1465).
func isHostStructOverObject(slot: in MsilType, got: in MsilType): Bool {
  match slot {
    case MValueTypeGenericInst(_, _, _) -> got == MObject
    case _ -> false
  }
}

/// With a `Char` (an int32 code unit) on the stack, throws `new <exception>(message)` when it lies in the surrogate range U+D800..U+DFFF
/// and leaves it on the stack otherwise: one unsigned compare, `(uint)(c - 0xD800) < 0x800`, as the AST lowering's guard of a host `Char` result.
func emitSurrogateGuard(c: in LCtx, ctor: in Int, msgTok: in Int): Unit {
  val ok = freshLabel(c)
  emit(c, MDup)
  emit(c, MLdcI4(v = 55296))
  emit(c, MSub)
  emit(c, MLdcI4(v = 2048))
  emit(c, MClt_Un)
  emit(c, MBrFalse(label = ok))
  emit(c, MLdStr(token = msgTok))
  emit(c, MNewobj(ctorToken = ctor))
  emit(c, MThrow)
  emit(c, MLabel(id = ok))
}

/// The primitive a host alias of one stands for: an argument the checker typed `extern System.Single` is the `Float` it converts from, and the
/// resolver scores overloads by primitives (the AST lowering passes the `Float` itself).
/// Only `System.Single` and `System.Double` are mapped: they are the host spellings the checker gives a `Float` or `Double` passed to a host
/// member; another host alias reaches the overload resolver as the host type it is, and a signature it does not score declines (safe).
func hostPrimitive(t: in MsilType): MsilType {
  match t {
    case MValueTypeRef(_, "System.Single") -> MFloat
    case MValueTypeRef(_, "System.Double") -> MDouble
    case _ -> t
  }
}

/// Whether `t` is the root type `object`, written as the language's own or as the host's `System.Object`.
func isObjectTy(t: in MsilType): Bool {
  match t {
    case MObject -> true
    case MClassRef(_, "System.Object") -> true
    case _ -> false
  }
}

/// Whether `t` is the host `List` a `List[T]` is (an `array[N, T]` is a list as well, with its own equality).
func isHostListTy(t: in Ty): Bool {
  match t {
    case TExtern(host) -> host.name == "System.Collections.Generic.List`1" and host.args.count == 1
    case _ -> false
  }
}

/// The element type of a `List` type, or `Unit` for any other.
func listElemTyOf(t: in Ty): Ty {
  match t {
    case TExtern(host) -> if host.args.count == 1 { host.args[0] } else { tyUnit() }
    case _ -> tyUnit()
  }
}

/// Whether a `List` of `el` (MSIL type) / `elTy` (TIR type) compares by element through `Object.Equals` of the boxed elements: scalars (not
/// floating point, whose `Equals` differs from `==` at `NaN`), strings and the unions of the unit or of another package, whose case classes
/// override `Equals` structurally (D1136).
func listElemEqualable(env: in TirLowerEnv, elTy: in Ty, el: in MsilType): Bool {
  match el {
    case MInt -> true
    case MLong -> true
    case MBool -> true
    case MChar -> true
    case MByte -> true
    case MString -> true
    // `Double.Equals` and `Single.Equals` are D172's relation: `NaN` equals itself and `0.0` equals `-0.0`.
    case MDouble -> true
    case MFloat -> true
    case MClass(_) -> match elTy {
      case TNamed(sym, targs) -> targs.count == 0 and isSome(unionClassOf(env, sym.id))
      case _ -> false
    }
    // A `List` of lists compares each pair of elements as lists.
    case MConcreteList(inner) -> isHostListTy(elTy) and listElemEqualable(env, listElemTyOf(elTy), inner)
    case _ -> false
  }
}

/// Whether `t` is a tuple, set or map: the collections `==` compares by structure (D172).
func isStructuralCollTy(t: in MsilType): Bool {
  match t {
    case MTuple(_) -> true
    case MSetOf(_) -> true
    case MMapOf(_, _) -> true
    case MConcreteMap(_, _) -> true
    case _ -> false
  }
}

/// Lowers `vals[0] == vals[1]` (or `!=`) through the code generator's structural-equality instructions; false, with nothing emitted, when it has none for `t`.
func lowerStructuralEq(c: in LCtx, vals: in List[TExpr], t: in Option[MsilType], negate: in Bool): Bool {
  val mt = match t { case Some(x) -> x; case None -> return false }
  val plan = match c.env.structuralEq(mt, c.locals.count, c.nextLabel[0]) {
    case Some(p) -> p
    case None -> return false
  }
  lowerExpr(c, vals[0])
  lowerExprAhead(c, vals[1], 1)
  for lt in plan.locals {
    c.locals.add(lt)
  }
  c.nextLabel[0] = c.nextLabel[0] + plan.labels
  for i in plan.insns {
    c.insns.add(i)
  }
  c.dead[0] = false
  if negate {
    emit(c, MLdcI4(v = 1))
    emit(c, MXor)
  }
  true
}

/// `a == b` on two `List`s of `el` on the stack: the same count and, element by element, `Object.Equals` of the boxed elements.
func lowerListEq(c: in LCtx, el: in MsilType): Unit {
  val lt = MConcreteList(elemTy = el)
  val lb = newLocal(c, lt)
  val la = newLocal(c, lt)
  val idx = newLocal(c, MInt)
  val n = newLocal(c, MInt)
  val head = freshLabel(c)
  val done = freshLabel(c)
  val fail = freshLabel(c)
  val over = freshLabel(c)
  emit(c, MStloc(slot = lb))
  emit(c, MStloc(slot = la))
  emit(c, MLdloc(slot = la))
  emit(c, MListOp(op = LoGetCount, elemTy = el))
  emit(c, MStloc(slot = n))
  emit(c, MLdloc(slot = n))
  emit(c, MLdloc(slot = lb))
  emit(c, MListOp(op = LoGetCount, elemTy = el))
  emit(c, MBrNe(label = fail))
  emit(c, MLdcI4(v = 0))
  emit(c, MStloc(slot = idx))
  emitBackLabel(c, head)
  emit(c, MLdloc(slot = idx))
  emit(c, MLdloc(slot = n))
  emit(c, MBrGe(label = done))
  match el {
    case MConcreteList(inner) -> {
      emit(c, MLdloc(slot = la))
      emit(c, MLdloc(slot = idx))
      emit(c, MListOp(op = LoGetItem, elemTy = el))
      emit(c, MLdloc(slot = lb))
      emit(c, MLdloc(slot = idx))
      emit(c, MListOp(op = LoGetItem, elemTy = el))
      lowerListEq(c, inner)
    }
    case _ -> {
      emit(c, MLdloc(slot = la))
      emit(c, MLdloc(slot = idx))
      emit(c, MListOp(op = LoGetItem, elemTy = el))
      emitBoxForErased(c, el)
      emit(c, MLdloc(slot = lb))
      emit(c, MLdloc(slot = idx))
      emit(c, MListOp(op = LoGetItem, elemTy = el))
      emitBoxForErased(c, el)
      emit(c, MCall(methodToken = c.env.tokens.objectStaticEquals))
    }
  }
  emit(c, MBrFalse(label = fail))
  emit(c, MLdloc(slot = idx))
  emit(c, MLdcI4(v = 1))
  emit(c, MAdd)
  emit(c, MStloc(slot = idx))
  emit(c, MBr(label = head))
  emit(c, MLabel(id = done))
  emit(c, MLdcI4(v = 1))
  emit(c, MBr(label = over))
  emit(c, MLabel(id = fail))
  emit(c, MLdcI4(v = 0))
  emit(c, MLabel(id = over))
}

/// Whether the MSIL type `t` is a reference the host hands back (a class, a closed generic class, a string, an array), which widens to
/// `object` without a conversion.
func isHostReference(t: in MsilType): Bool {
  match t {
    case MString -> true
    case MClassRef(_, _) -> true
    case MGenericInst(_, _, _) -> true
    case MGenericInstByName(_, _) -> true
    case MClass(_) -> true
    case MArray(_) -> true
    case MConcreteList(_) -> true
    case MConcreteMap(_, _) -> true
    case _ -> false
  }
}

/// Whether the receiver of a host call is a value type of the host, which the call takes by address.
func hostValueReceiver(recvTy: in Option[MsilType]): Bool {
  match recvTy {
    case Some(MValueTypeRef(_, _)) -> true
    case Some(MValueTypeGenericInst(_, _, _)) -> true
    case _ -> false
  }
}

/// Whether a call result the callee registered as `object` can be narrowed to `t`: a closed generic class (a record or union of the
/// standard library or of the build), not a scalar, a delegate or a task.
func narrowableErasedResult(t: in MsilType): Bool {
  match t {
    case MString -> true
    case MClass(_) -> true
    case MConcreteList(_) -> true
    case MConcreteMap(_, _) -> true
    case MGenericInst(_, h, _) -> not isDelegateHead(h)
    case MGenericInstByName(h, _) -> not isDelegateHead(h)
    case _ -> false
  }
}

/// Whether the MSIL type `t` is a `Task` the AST lowering's auto-FFI call would block on in an async function.
func isTaskResult(c: in LCtx, t: in MsilType): Bool {
  match c.env.tasks {
    case Some(te) -> te.isTask(t)
    case None -> false
  }
}

/// The box instruction of a value of MSIL type `t` stored as `object` (a reference needs none), or a failure.
func emitBoxForErased(c: in LCtx, t: in MsilType): Unit {
  match t {
    case MInt -> emit(c, MBox(typeToken = c.env.tokens.elemInt))
    case MLong -> emit(c, MBox(typeToken = c.env.tokens.elemLong))
    case MDouble -> emit(c, MBox(typeToken = c.env.tokens.elemDouble))
    case MFloat -> emit(c, MBox(typeToken = c.env.tokens.elemFloat))
    case MBool -> emit(c, MBox(typeToken = c.env.tokens.elemBool))
    case MChar -> emit(c, MBox(typeToken = c.env.tokens.elemChar))
    case MByte -> emit(c, MBox(typeToken = c.env.tokens.elemByte))
    case MString -> ()
    case MClass(_) -> ()
    case MObject -> ()
    case MArray(_) -> ()
    case MTuple(_) -> ()
    // A reference to a closed generic class, a concrete list or map or a host class needs no box (D1148).
    case MGenericInst(_, _, _) -> ()
    case MGenericInstByName(_, _) -> ()
    case MConcreteList(_) -> ()
    case MConcreteMap(_, _) -> ()
    case MClassRef(_, _) -> ()
    // The parameter of the generic type the member belongs to: a real box when it is instantiated with a value type, a no-op for a
    // reference type (the AST lowering's `boxIfNeededMsil`).
    case MTypeVar(i) -> emit(c, MBoxTypeVar(index = i))
    case MMethodTypeVar(i) -> emit(c, MBoxMethodVar(index = i))
    // A host struct or enum is boxed with its own TypeRef.
    case MValueTypeRef(code, _) -> emit(c, MBox(typeToken = 0x01000000 + code / 4))
    case MNativeInt -> emit(c, MBox(typeToken = c.env.tokens.boxNativeInt))
    case _ -> fail(c, "a function argument of type " + msilTypeKey(t))
  }
}

/// Whether `fqn` is the head of a delegate type: `Func`N`, `Action`N` and the delegate base classes.
func isDelegateHead(fqn: in String): Bool {
  Str.startsWith(fqn, "System.Func`") or Str.startsWith(fqn, "System.Action") or fqn == "System.Delegate" or
    fqn == "System.MulticastDelegate"
}

/// Whether a slice of `el` is a genuine CLI array (scalars and strings).
func isScalarSliceElem(el: in MsilType): Bool {
  match el {
    case MInt -> true
    case MLong -> true
    case MDouble -> true
    case MFloat -> true
    case MBool -> true
    case MChar -> true
    case MByte -> true
    case MString -> true
    case _ -> false
  }
}

/// The `object` on the stack as a value of MSIL type `t`.
func emitUnboxFromErased(c: in LCtx, t: in MsilType): Unit {
  match t {
    case MInt -> emit(c, MUnboxAny(typeToken = c.env.tokens.elemInt))
    case MLong -> emit(c, MUnboxAny(typeToken = c.env.tokens.elemLong))
    case MDouble -> emit(c, MUnboxAny(typeToken = c.env.tokens.elemDouble))
    case MFloat -> emit(c, MUnboxAny(typeToken = c.env.tokens.elemFloat))
    case MBool -> emit(c, MUnboxAny(typeToken = c.env.tokens.elemBool))
    case MChar -> emit(c, MUnboxAny(typeToken = c.env.tokens.elemChar))
    case MByte -> emit(c, MUnboxAny(typeToken = c.env.tokens.elemByte))
    case MString -> emit(c, MCastclass(typeToken = c.env.tokens.elemString))
    case MClass(cn) -> emit(c, MCastclassByName(className = cn))
    case MTuple(_) -> emit(c, MCastclassByName(className = tupleClassFqn()))
    case MObject -> ()
    // The closed generic class, concrete list or map and host class an erased delegate or a tuple carries as an `object`, narrowed back
    // as the AST lowering's `castObjectToMsil` does; a function value keeps its own handling (`castObjectToDelegateMsil`) and stays
    // a fallback (D1148).
    case MGenericInst(_, headFqn, targs) -> emit(c, MCastclassGeneric(className = headFqn, typeArgs = targs))
    case MGenericInstByName(headFqn, targs) -> emit(c, MCastclassGeneric(className = headFqn, typeArgs = targs))
    case MConcreteList(el) -> emit(c, MListOp(op = LoCastclass, elemTy = el))
    case MConcreteMap(k, v) -> emit(c, MDictOp(op = DoCastclass, keyTy = k, valTy = v))
    case MClassRef(code, fqn) -> if fqn != "System.Object" { emit(c, MCastclass(typeToken = 0x01000000 + code / 4)) }
    case MTypeVar(i) -> emit(c, MUnboxAnyTypeVar(index = i))
    case MMethodTypeVar(i) -> emit(c, MUnboxAnyMethodVar(index = i))
    case MValueTypeRef(code, _) -> emit(c, MUnboxAny(typeToken = 0x01000000 + code / 4))
    case MNativeInt -> emit(c, MUnboxAny(typeToken = c.env.tokens.boxNativeInt))
    // A slice an erased delegate returns or receives may be a `List`-backed one (#2539), which only the AST lowering's
    // coercions read: it is not cast to `T[]` here.
    // A slice of scalars or strings is a genuine array; any other element is the `List`-backed form (D1133) the AST lowering's own
    // coercions read, which is not narrowed here.
    // A slice of records, unions and other classes is left as it is: it is the AST lowering's `List<object>` form behind a `T[]`-typed
    // signature, which `castObjectToMsil` does not narrow either (D1133).
    case MArray(el) -> if not isScalarSliceElem(el) {
      ()
    } else {
      val dest = newLocal(c, MArray(elemTy = el))
      narrowSliceInto(c, el, dest)
      emit(c, MLdloc(slot = dest))
    }
    case _ -> fail(c, "a function result of type " + msilTypeKey(t))
  }
}

/// An element read out of a `List`-backed slice (an `object`) as the element type `el`: a slice element is a genuine array here,
/// which an erased function value's result is not (`emitUnboxFromErased`).
func emitListSliceElem(c: in LCtx, el: in MsilType): Unit {
  match el {
    case MArray(inner) -> if sliceElemHasArrayTokenMsil(inner) {
      emit(c, MCastclass(typeToken = arraySpecTok(c.env, inner)))
    }
    case _ -> emitUnboxFromErased(c, el)
  }
}

/// A call through a function value (D979): the delegate, then each argument boxed as `object`, then `Invoke`; a result is
/// `object` and is unboxed (or cast) to the type the TIR gives the call.  A `Unit` function is an `Action` and leaves nothing.
/// With `awaited`, `fnValue` is an async function value and the call is an await's operand: the call leaves the `Task<T>` its delegate
/// returns (the erased `object` narrowed), which the await consumes (D1402).  An async function value called anywhere else is refused.
func lowerIndirectCall(c: in LCtx, e: in TExpr, fnValue: in TExpr, args: in List[TArg], awaited: in Bool): Unit {
  var asyncRet: Option[Ty] = None
  val ps = match fnValue.ty {
    case TFunc(ps, r, isAsync) -> {
      if isAsync {
        if not awaited {
          fail(c, "a call of an async function value that is not awaited")
          return
        }
        asyncRet = Some(value = r)
      }
      ps
    }
    case _ -> {
      fail(c, "a call through a value of type " + showTy(c, fnValue.ty))
      return
    }
  }
  match msilTyOf(c.env, fnValue.ty) {
    case Some(_) -> ()
    case None -> {
      fail(c, "a call through a function value of type " + showTy(c, fnValue.ty))
      return
    }
  }
  if ps.count != args.count {
    fail(c, "a call through a function value with defaulted or omitted arguments")
    return
  }
  lowerExpr(c, fnValue)
  var ai = 0
  for a in args {
    match a {
      case TArgIn(v) -> {
        lowerExprAhead(c, v, ai + 1)
        match msilTyOf(c.env, v.ty) {
          case Some(MVoid) -> emit(c, MLdNull)
          case Some(mt) -> emitBoxForErased(c, mt)
          case None -> fail(c, "an argument of type " + showTy(c, v.ty))
        }
      }
      case _ -> fail(c, "an out or inout argument of a function value")
    }
    ai = ai + 1
  }
  match asyncRet {
    case Some(r) -> {
      emit(c, MCallvirt(methodToken = c.env.tokens.funcInvoke[ps.count]))
      match msilTyOf(c.env, asyncResultTy(r)) {
        case Some(tt) -> emitUnboxFromErased(c, tt)
        case None -> fail(c, "a task of type " + showTy(c, r))
      }
      return
    }
    case None -> ()
  }
  val unitResult = match msilTyOf(c.env, e.ty) { case Some(MVoid) -> true; case _ -> false }
  val tok = if unitResult { c.env.tokens.actionInvoke[ps.count] } else { c.env.tokens.funcInvoke[ps.count] }
  emit(c, MCallvirt(methodToken = tok))
  if not unitResult {
    match msilTyOf(c.env, e.ty) {
      case Some(rt) -> emitUnboxFromErased(c, rt)
      case None -> fail(c, "a call result of type " + showTy(c, e.ty))
    }
  }
  // A call that never returns ends the path, as a direct one does.
  if isNever(e.ty) {
    emit(c, MLdNull)
    emit(c, MThrow)
  }
}

/// A lambda expression (D1104).  Its body is the `Invoke` method of a closure class of its own, `object`-typed as the erased
/// delegate of docs/52 (so a function value made here is called by the AST path and the reverse): the prologue unboxes the
/// parameters into locals and reads the captures from the closure's fields, a captured `var` as its heap cell, which the
/// enclosing function holds as well.  The delegate is built over the closure instance: `newobj` the class, store each
/// capture, `ldftn Invoke`, `newobj` the `Func` or `Action`.
func lowerLambda(c: in LCtx, e: in TExpr, params: in List[LocalDecl], captures: in List[Capture], body: in TExpr): Unit {
  lowerLambdaAs(c, e, params, captures, body, None)
}

/// The parameter and result types of the `Invoke` of a closed `Func` or `Action` type, when `d` is one.
func delegateSigOf(d: in MsilType): Option[List[MsilType]] {
  match d {
    case MClass(n) -> if n == "System.Action" { Some(value = newList()) } else { None }
    case MGenericInst(_, h, targs) -> {
      if Str.startsWith(h, "System.Action`") {
        Some(value = targs)
      } else if Str.startsWith(h, "System.Func`") and targs.count > 0 {
        Some(value = targs)
      } else {
        None
      }
    }
    case _ -> None
  }
}

func valueTaskName(): String = "System.Threading.Tasks.ValueTask`1"

/// Whether `d` is a typed host delegate the lambda passed for it is built as (`Func`/`Action` over host types, or a named delegate).
func isTypedDelegateTy(d: in MsilType): Bool {
  match d {
    case MClass(n) -> n == "System.Action"
    case MGenericInst(_, _, _) -> true
    case MClassRef(_, _) -> true
    case _ -> false
  }
}

/// A lambda built as the typed delegate `delegate` (D1353): the `Invoke` of its closure class has the parameter and result types of the lambda itself
/// (no boxing) and the delegate is the closed type the host member declares, as the AST lowering builds a lambda passed to an extern stub.  With `None`
/// the delegate is the erased `Func<object, ...>` of docs/52.
func lowerLambdaAs(
  c: in LCtx,
  e: in TExpr,
  params: in List[LocalDecl],
  captures: in List[Capture],
  body: in TExpr,
  delegate: in Option[MsilType],
): Unit {
  val typed = match delegate { case Some(_) -> true; case None -> false }
  // In a member of a generic type the closure class is generic over the owner's parameters, as the AST lowering hosts such a lambda
  // (#8284): a capture or a parameter of type `T` is a field or a local of type `!i`, and the class is built at `!0..` inside the member.
  val arity = hostArity(c.env)
  val openArgs0 = hostArgs(c.env)
  val fnRet = match e.ty {
    // An async function value is the forwarding closure `lowerFuncRef` builds: its body is the call, typed as the task it returns.
    case TFunc(_, r, isAsync) -> if isAsync {
      // A lambda written in the source has the plain result type as its body's: it stays refused.
      if not tyEq(body.ty, asyncResultTy(r)) {
        fail(c, "an async lambda")
        return
      }
      asyncResultTy(r)
    } else {
      r
    }
    case _ -> {
      fail(c, "a lambda of type " + showTy(c, e.ty))
      return
    }
  }
  match msilTyOf(c.env, e.ty) {
    case Some(_) -> ()
    case None -> if not typed { fail(c, "a lambda of type " + showTy(c, e.ty)); return }
  }
  val retMt = match msilTyOf(c.env, fnRet) {
    case Some(t) -> toClosureTy(c.env, t)
    case None -> {
      fail(c, "a lambda that returns " + showTy(c, fnRet))
      return
    }
  }
  val ord = c.lam.next[0]
  c.lam.next[0] = ord + 1
  val cls = c.env.pkg + ".__TirLambda_" + toString(c.fnSym.id) + "_" + toString(ord)
  val head = closureHeadOf(cls, arity)
  val openArgs = openArgs0
  val innerArgs = ownerOpenArgs(arity)
  val isVoidRet = match retMt { case MVoid -> true; case _ -> false }
  val boxRet: List[MsilType] = newList()
  match retMt {
    case MVoid -> ()
    case _ -> if not typed { boxRet.add(retMt) }
  }
  val bc = LCtx(
    env = c.env,
    fnSym = c.fnSym,
    retTy = retMt,
    retTirTy = fnRet,
    insns = newList(),
    locals = newList(),
    params = newMap(),
    localIx = newMap(),
    slotTys = newMap(),
    nextLabel = [0],
    failures = newList(),
    loops = newList(),
    dead = [false],
    targets = newMap(),
    tryDepth = [0],
    retSlot = [-1],
    epilogue = [-1],
    inFinally = [0],
    pending = [0],
    aw = newList(),
    lam = lamStateInside(c.lam, body, boxRet),
    localNames = c.localNames
  )
  val objs: List[MsilType] = newList()
  var pi = 0
  val paramMts: List[MsilType] = newList()
  for p in params {
    val mt = match msilTyOf(c.env, p.ty) {
      case Some(t) -> toClosureTy(c.env, t)
      case None -> {
        fail(c, "a lambda parameter of type " + showTy(c, p.ty))
        return
      }
    }
    match mt {
      case MVoid -> {
        if typed {
          fail(c, "a Unit parameter of a lambda built as a typed delegate")
          return
        }
        // The slot holds `null` and a read of a `Unit` local leaves nothing: no local is declared.
        paramMts.add(mt)
        objs.add(MObject)
        bc.slotTys.add(p.id.id, MVoid)
        pi = pi + 1
        continue
      }
      case _ -> ()
    }
    paramMts.add(mt)
    objs.add(if typed { mt } else { MObject })
    val outer = enterClosureTypes(c.env)
    emit(bc, MLdarg(slot = pi + 1))
    if not typed {
      emitUnboxFromErased(bc, mt)
    }
    val ix = declareLocal(bc, p.id, mt)
    emit(bc, MStloc(slot = ix))
    leaveClosureTypes(c.env, outer)
    pi = pi + 1
  }
  match delegate {
    case Some(d) -> {
      // A closed `Func`/`Action` has the lambda's own parameter and result types; a named delegate's `Invoke` is not read here.
      match delegateSigOf(d) {
        case Some(sig) -> {
          val want: List[MsilType] = newList()
          for t in paramMts {
            want.add(t)
          }
          if not isVoidRet {
            want.add(retMt)
          }
          val declaredSig: List[MsilType] = newList()
          for t in sig {
            declaredSig.add(toClosureTy(c.env, t))
          }
          if declaredSig != want {
            fail(
              c,
              "a lambda whose parameter or result types are not the delegate's: " + msilTypeKeysOf(want) + " against " +
                msilTypeKeysOf(sig)
            )
            return
          }
        }
        case None -> ()
      }
    }
    case None -> ()
  }
  // The captures: the closure is built where the lambda is, so its fields are stored after `newobj` and `dup`.
  val fields: List[MField] = newList()
  if arity > 0 {
    emit(c, MNewobjGenericByName(headFqn = head, typeArgs = openArgs, ctorParams = newList()))
  } else {
    emit(c, MNewobjByName(className = cls))
  }
  var ci = 0
  for cap in captures {
    val id = cap.local
    val lt = match mapGet(c.slotTys, id.id) {
      case Some(t) -> t
      case None -> {
        fail(c, "a captured local with no slot")
        return
      }
    }
    // An `out` or `inout` parameter is captured by value: the closure holds the value the place had when it was created (D1453).
    val ft = toClosureTy(c.env, match lt { case MByRef(inner) -> inner; case _ -> lt })
    match lt {
      case MByRef(_) -> {
        if isSome(mapGet(c.erasedByref, id.id)) or isSome(mapGet(c.lam.cells, id.id)) {
          fail(c, "a captured out or inout parameter that is erased or celled")
          return
        }
      }
      case MVoid -> {
        // A read of a `Unit` local leaves nothing, so the closure keeps no field for it.
        bc.slotTys.add(id.id, MVoid)
        continue
      }
      case _ -> ()
    }
    val fname = "c" + toString(ci)
    emit(c, MDup)
    match mapGet(c.lam.cells, id.id) {
      case Some(cellCls) -> {
        match cap.mode {
          case CmByRef -> {
            // The cell itself: both bodies read and write through it.
            val cellTy = toClosureTy(c.env, closureTyOf(c.env, cellCls))
            fields.add(MField(flags = 0x0006, name = fname, fieldType = cellTy))
            emit(c, MLdloc(slot = match mapGet(c.localIx, id.id) { case Some(ix) -> ix; case None -> 0 }))
            emitLambdaFieldStore(c, cls, arity, head, openArgs, fname, cellTy)
            emit(bc, MLdarg(slot = 0))
            emitLambdaFieldLoad(bc, cls, arity, head, innerArgs, fname, cellTy)
            val ix = newLocal(bc, cellTy)
            emit(bc, MStloc(slot = ix))
            bc.localIx.add(id.id, ix)
            bc.slotTys.add(id.id, toClosureTy(c.env, lt))
            bc.lam.cells.add(id.id, cellCls)
          }
          case CmByValue -> {
            fields.add(MField(flags = 0x0006, name = fname, fieldType = ft))
            loadLocal(c, id)
            emitLambdaFieldStore(c, cls, arity, head, openArgs, fname, ft)
            val outer = enterClosureTypes(c.env)
            emit(bc, MLdarg(slot = 0))
            emitLambdaFieldLoad(bc, cls, arity, head, innerArgs, fname, ft)
            val ix = declareLocal(bc, id, ft)
            emit(bc, MStloc(slot = ix))
            leaveClosureTypes(c.env, outer)
          }
        }
      }
      case None -> {
        match cap.mode {
          case CmByRef -> {
            // An `out` or `inout` parameter has no cell: the closure holds its value (above).
            match lt {
              case MByRef(_) -> ()
              case _ -> {
                fail(c, "a local captured by reference that has no cell")
                return
              }
            }
          }
          case CmByValue -> ()
        }
        fields.add(MField(flags = 0x0006, name = fname, fieldType = ft))
        loadLocal(c, id)
        emitLambdaFieldStore(c, cls, arity, head, openArgs, fname, ft)
        val outer = enterClosureTypes(c.env)
        emit(bc, MLdarg(slot = 0))
        emitLambdaFieldLoad(bc, cls, arity, head, innerArgs, fname, ft)
        val ix = declareLocal(bc, id, ft)
        emit(bc, MStloc(slot = ix))
        leaveClosureTypes(c.env, outer)
      }
    }
    ci = ci + 1
  }
  val outer = enterClosureTypes(c.env)
  finishBody(bc, body)
  leaveClosureTypes(c.env, outer)
  if bc.failures.count > 0 {
    fail(c, bc.failures[0])
    return
  }
  val invoke = MFunc(
    flags = 0x0086,
    name = "Invoke",
    params = objs,
    ret = if isVoidRet { MVoid } else if typed { retMt } else { MObject },
    insns = bc.insns,
    maxStack = 8,
    locals = bc.locals,
    paramNames = newList()
  )
  val methods: List[MFunc] = newList()
  methods.add(invoke)
  c.lam.records.add(
    MRecord(
      className = cls,
      namespace = c.env.pkg,
      baseClass = "System.Object",
      fields = fields,
      methods = methods,
      useDefaultCtor = true,
      generics = ownerGenericNames(arity)
    )
  )
  if arity > 0 {
    emit(
      c,
      MLdftnGeneric(
        baseClassName = head,
        typeArgs = openArgs,
        methodName = "Invoke",
        paramTypes = objs,
        retType = if isVoidRet { MVoid } else if typed { retMt } else { MObject }
      )
    )
  } else {
    emit(c, MLdftnByName(className = cls, methodName = "Invoke"))
  }
  val isUnit = match retMt { case MVoid -> true; case _ -> false }
  val ctor = lambdaDelegateCtor(c, delegate, isUnit, params.count)
  emit(c, MNewobj(ctorToken = ctor))
}

func msilTypeKeysOf(ts: in List[MsilType]): String {
  var names = ""
  for t in ts {
    names = names + (if names == "" { "" } else { ", " }) + msilTypeKey(t)
  }
  names
}

/// The delegate constructor of a lambda: the typed delegate's when it is built as one, else the erased `Func` or `Action` of its arity.
func lambdaDelegateCtor(c: in LCtx, delegate: in Option[MsilType], isUnit: in Bool, nparams: in Int): Int {
  match delegate {
    case Some(d) -> {
      val tok = c.env.delegateCtor(d)
      if tok == 0 {
        fail(c, "a typed delegate with no constructor: " + msilTypeKey(d))
      }
      tok
    }
    case None -> if isUnit { c.env.tokens.actionCtor[nparams] } else { c.env.tokens.funcCtor[nparams] }
  }
}

/// A field of the closure class of the lambda being lowered, which is not in `closures` yet: through the open instantiation when the
/// class is generic over the owner's parameters.
func emitLambdaFieldStore(
  c: in LCtx,
  cls: in String,
  arity: in Int,
  head: in String,
  openArgs: in List[MsilType],
  field: in String,
  ty: in MsilType,
): Unit {
  if arity > 0 {
    emit(c, MStfldGeneric(baseClassName = head, typeArgs = openArgs, fieldName = field, fieldMsilType = ty))
  } else {
    emit(c, MStfldByName(ownerFqn = cls, fieldName = field))
  }
}

func emitLambdaFieldLoad(
  c: in LCtx,
  cls: in String,
  arity: in Int,
  head: in String,
  openArgs: in List[MsilType],
  field: in String,
  ty: in MsilType,
): Unit {
  if arity > 0 {
    emit(c, MLdfldGeneric(baseClassName = head, typeArgs = openArgs, fieldName = field, fieldMsilType = ty))
  } else {
    emit(c, MLdfldByName(ownerFqn = cls, fieldName = field))
  }
}

/// The name of a conversion kind, for the fallback report.
func convKindName(kind: in ConvKind): String {
  match kind {
    case CvWiden(_) -> "CvWiden"
    case CvWrapDistinct(_) -> "CvWrapDistinct"
    case CvUnwrapDistinct(_) -> "CvUnwrapDistinct"
    case CvRangeCheck -> "CvRangeCheck"
    case CvUnrefine -> "CvUnrefine"
    case CvUpcast(_) -> "CvUpcast"
    case CvBoxToHost(_) -> "CvBoxToHost"
    case CvFromHost -> "CvFromHost"
    case CvToSlice -> "CvToSlice"
    case CvToList -> "CvToList"
    case CvLiftNullable -> "CvLiftNullable"
    case CvFromNever -> "CvFromNever"
    case CvNullableToOption -> "CvNullableToOption"
    case CvCovariant -> "CvCovariant"
    case _ -> "another kind"
  }
}

/// The distinct or range subtype `sym` as the code generator laid it out.
func distinctOfSym(c: in LCtx, sym: in SymbolId, what: in String): Option[TirDistinct] {
  match nominalClassOf(c.env, sym) {
    case Some(MClass(cls)) -> match c.env.distinct(cls) {
      case Some(d) -> Some(value = d)
      case None -> {
        fail(c, what + " of a type the code generator does not know as a distinct type")
        None
      }
    }
    case _ -> {
      fail(c, what + " of a type with no class")
      None
    }
  }
}

/// A host `short`, `sbyte`, `ushort` or `uint` result (`System.Int16`, D1390; D1431) where the plan's signature says `int32` (`int64` for the `uint`): a method returning `short` leaves the value
/// sign-extended on the evaluation stack, the same one, and the `CvFromHost` that reads it as an `Int` is a `conv.i4`.
func isInt16ForInt(rt: in MsilType, ret: in MsilType): Bool {
  match rt {
    case MValueTypeRef(_, fqn) -> (
      (fqn == "System.Int16" or fqn == "System.SByte" or fqn == "System.UInt16") and
        ret == MInt
    ) or
      (fqn == "System.UInt32" and ret == MLong)
    case _ -> false
  }
}

/// `T.tryFrom(x)` on a distinct or range type `T`: the argument checked into `T`, as `Result[T, String]` (the synthesised
/// static `tryFrom` of the type, as the AST lowering calls it).
func lowerTryFrom(c: in LCtx, e: in TExpr, vals: in List[TExpr]): Unit {
  if vals.count != 1 {
    fail(c, "a malformed tryFrom")
    return
  }
  val target = match e.ty { case TNamed(_, args) -> if args.count == 2 { args[0] } else { e.ty }; case _ -> e.ty }
  val sym = match target { case TNamed(s, _) -> s; case _ -> { fail(c, "a tryFrom of " + showTy(c, target)); return } }
  val d = match distinctOfSym(c, sym, "a tryFrom") { case Some(d) -> d; case None -> return }
  if d.tryFromTok == 0 {
    fail(c, "a tryFrom of a type with no tryFrom factory")
    return
  }
  match (msilTyOf(c.env, vals[0].ty), msilTyOf(c.env, e.ty)) {
    case (Some(a), Some(r)) -> if a != d.inner or r != d.tryFromRet {
      fail(c, "a tryFrom whose types are not the factory's")
      return
    }
    case _ -> {
      fail(c, "a tryFrom of " + showTy(c, vals[0].ty))
      return
    }
  }
  lowerExpr(c, vals[0])
  emit(c, MCall(methodToken = d.tryFromTok))
}

/// The subject the checker recorded for the value at `sp`: the exact span, else the only recorded one inside it.
func rangeSubjectOf(c: in LCtx, sp: in Span): Option[String] {
  match mapGet(c.env.rangeSubjects, spanKey(sp)) {
    case Some(s) -> return Some(value = s)
    case None -> ()
  }
  var found = ""
  var n = 0
  for k in mapKeys(c.env.rangeSubjects) {
    match Str.indexOf(k, ":") {
      case Some(i) -> match Parse.parseOptInt(Str.substring(k, 0, i)) {
        case Some(lo) -> match Parse.parseOptInt(Str.substring(k, i + 1, k.length - i - 1)) {
          case Some(hi) -> if lo >= sp.startPos.offset and hi <= sp.endPos.offset {
            match mapGet(c.env.rangeSubjects, k) {
              case Some(s) -> {
                found = s
                n = n + 1
              }
              case None -> ()
            }
          }
          case None -> ()
        }
        case None -> ()
      }
      case None -> ()
    }
  }
  if n == 1 {
    Some(value = found)
  } else {
    None
  }
}

/// The function's name as a violation message names it (`Pkg.f`): its DefPath key without the parameter list, `::` as `.`.
func rangeOwnerOf(c: in LCtx): String {
  val key = keyOfSym(c, c.fnSym)
  val head = match Str.indexOf(key, "(") { case Some(i) -> Str.substring(key, 0, i); case None -> key }
  Str.replace(head, "::", ".")
}

/// The range type as the source spells it: `Int range 1 ..= 65535`, `Int range 0 .. 10`, `Int range 0 ..`.
func rangeTypeText(c: in LCtx, u: in Ty, lo: in Option[Long], hi: in Option[Long], inclusive: in Bool): String {
  val isULong = match u { case TPrim(TPULong) -> true; case _ -> false }
  val loText = match lo { case Some(l) -> rangeBoundText(l, isULong) + " "; case None -> "" }
  val op = if inclusive { "..=" } else { ".." }
  val hiText = match hi { case Some(h) -> " " + rangeBoundText(h, isULong); case None -> "" }
  showTy(c, u) + " range " + loText + op + hiText
}

/// The sign bit of a `Long`: flipping it orders two unsigned bit patterns as signed values.
func signBitLong(): Long = -9223372036854775808

/// A `UInt` range bound is stored as the `Long` it is; a `ULong` one as its 64-bit pattern, which prints as the unsigned value (`-1` is
/// 18446744073709551615): 2^63 is 922337203685477580 tens and 8, so the pattern without its sign bit adds to that.
func rangeBoundText(v: in Long, isULong: in Bool): String {
  if not isULong or v >= 0 {
    return toString(v)
  }
  val m = v.and(9223372036854775807)
  var q = m / 10 + 922337203685477580
  var r = m % 10 + 8
  if r >= 10 {
    q = q + 1
    r = r - 10
  }
  toString(q) + toString(r)
}

/// The `int` holding the unsigned 32-bit value `v` (0 to 2^32 - 1): the two's-complement pattern, which a checked `toInt` would refuse above
/// 2^31 - 1.
func unsignedIntBits(v: in Long): Int {
  if v > 2147483647i64 {
    (v - 4294967296i64).toInt()
  } else {
    v.toInt()
  }
}

/// `x` lowered, a value checked against an inline range type (a binding's initializer, a returned value) naming `subject` when
/// it fails: the AST path checks these positions with the contract elaborator's assert, whose text is `<function> <subject>`.
func lowerExprChecked(c: in LCtx, x: in TExpr, subject: in String): Unit {
  match x.kind {
    case XConvert(k, inner) -> match k {
      case CvRangeCheck -> lowerRangeCheckAs(
        c,
        x,
        inner,
        Some(value = rangeOwnerOf(c) + " " + subject)
      )
      case _ -> lowerExpr(c, x)
    }
    case _ -> lowerExpr(c, x)
  }
}

func lowerRangeCheck(c: in LCtx, e: in TExpr, inner: in TExpr): Unit {
  lowerRangeCheckAs(c, e, inner, None)
}

/// The guard of an inline range type: the value in local `slot` (of the type `refinedTy`'s underlying `Int`, `Long`, `Double` or `Float`) lies in the
/// range, else the program panics with `RangeViolated: <subject> must be in <range>`, the AST path's text.
func emitRangeGuardOnSlot(c: in LCtx, slot: in Int, refinedTy: in Ty, subject: in String): Unit {
  match refinedTy {
    case TRefined(u, lo, hi, inclusive, loF, hiF) -> {
      val kind = match u { case TPrim(k) -> k; case _ -> { fail(c, "a range check on " + showTy(c, u)); return } }
      val isFloating = match kind { case TPDouble -> true; case TPFloat -> true; case _ -> false }
      val isLong = match kind { case TPLong -> true; case _ -> false }
      val isFloat32 = match kind { case TPFloat -> true; case _ -> false }
      val isInt = match kind { case TPInt -> true; case _ -> false }
      val isUInt = match kind { case TPUInt -> true; case _ -> false }
      val isULong = match kind { case TPULong -> true; case _ -> false }
      val isByte = match kind { case TPByte -> true; case _ -> false }
      val unsigned = isUInt or isULong
      if not (isFloating or isLong or isInt or unsigned or isByte) {
        fail(c, "a range check on " + showTy(c, u))
        return
      }
      val wide = isLong or isULong
      val bad = freshLabel(c)
      val ok = freshLabel(c)
      if isFloating {
        emitFloatRangeBounds(c, slot, isFloat32, loF, hiF, inclusive, bad)
      } else {
        match lo {
          case Some(l) -> {
            emit(c, MLdloc(slot = slot))
            emit(c, if wide { MLdcI8(v = l) } else if unsigned { MLdcI4(v = unsignedIntBits(l)) } else { MLdcI4(v = l.toInt()) })
            emit(c, if unsigned { MClt_Un } else { MClt })
            emit(c, MBrTrue(label = bad))
          }
          case None -> ()
        }
        match hi {
          case Some(h) -> {
            emit(c, MLdloc(slot = slot))
            emit(c, if wide { MLdcI8(v = h) } else if unsigned { MLdcI4(v = unsignedIntBits(h)) } else { MLdcI4(v = h.toInt()) })
            if inclusive {
              emit(c, if unsigned { MCgt_Un } else { MCgt })
              emit(c, MBrTrue(label = bad))
            } else {
              emit(c, if unsigned { MClt_Un } else { MClt })
              emit(c, MBrFalse(label = bad))
            }
          }
          case None -> ()
        }
      }
      emit(c, MBr(label = ok))
      emit(c, MLabel(id = bad))
      val rangeText = if isFloating {
        floatRangeTypeText(c, u, loF, hiF, inclusive)
      } else {
        rangeTypeText(c, u, lo, hi, inclusive)
      }
      emitPanicMessage(c, "RangeViolated: " + subject + " must be in " + rangeText)
      emit(c, MLabel(id = ok))
    }
    case _ -> fail(c, "a range check to " + showTy(c, refinedTy))
  }
}

/// `inner` checked against the inline `Int` range type of `e`: the value stays as it is when it lies in the range, else the program
/// panics with `RangeViolated: <subject> must be in <range>`, the AST path's text.  The subject is the one the statement gives
/// (`known`) or the checker recorded for the value's span; a check with neither stays on the AST path, as does a refined `Long` or
/// `Double` (its bounds are not recorded on the node).  A literal in range needs no check (out of range it is T0015).
/// A refined `Int`'s bounds are `Int` literals, so the `toInt` conversions below do not truncate.
func lowerRangeCheckAs(c: in LCtx, e: in TExpr, inner: in TExpr, known: in Option[String]): Unit {
  match e.ty {
    case TRefined(u, lo, hi, inclusive, loF, hiF) -> {
      val kind = match u { case TPrim(k) -> k; case _ -> { fail(c, "a range check on " + showTy(c, u)); return } }
      val isFloating = match kind { case TPDouble -> true; case TPFloat -> true; case _ -> false }
      val isLong = match kind { case TPLong -> true; case _ -> false }
      val isFloat32 = match kind { case TPFloat -> true; case _ -> false }
      val isInt = match kind { case TPInt -> true; case _ -> false }
      val isUInt = match kind { case TPUInt -> true; case _ -> false }
      val isULong = match kind { case TPULong -> true; case _ -> false }
      val isByte = match kind { case TPByte -> true; case _ -> false }
      if not (isFloating or isLong or isInt or isUInt or isULong or isByte) {
        fail(c, "a range check on " + showTy(c, u))
        return
      }
      match inner.kind {
        case XLit(TLInt(v)) -> if isInt or isLong or isUInt or isULong or isByte {
          // A `UInt` literal and its bounds are 0 to 2^32 - 1 in a `Long`; a `ULong` one is the unsigned bit pattern, ordered with the
          // sign bit flipped.
          val key = if isULong { v.xor(signBitLong()) } else { v }
          val aboveLo = match lo { case Some(l) -> key >= (if isULong { l.xor(signBitLong()) } else { l }); case None -> true }
          val belowHi = match hi {
            case Some(h) -> {
              val hk = if isULong { h.xor(signBitLong()) } else { h }
              if inclusive {
                key <= hk
              } else {
                key < hk
              }
            }
            case None -> true
          }
          if aboveLo and belowHi {
            lowerExpr(c, inner)
            return
          }
        }
        // A floating literal in its range needs no check either (out of range it is T0015).
        case XLit(TLFloat(v)) -> if isFloating {
          val aboveLo = match loF { case Some(l) -> v >= l; case None -> true }
          val belowHi = match hiF { case Some(h) -> if inclusive { v <= h } else { v < h }; case None -> true }
          if aboveLo and belowHi {
            lowerExpr(c, inner)
            return
          }
        }
        case _ -> ()
      }
      val subject = match known {
        case Some(s) -> s
        case None -> match mapGet(c.env.rangeSubjects, resultCheckKey(c, e)) {
          case Some(s) -> s
          case None -> {
            val sp = if c.env.rangeSubjects.containsKey(spanKey(e.span)) { e.span } else { inner.span }
            match rangeSubjectOf(c, sp) {
              case Some(s) -> s
              case None -> {
                fail(c, "a range check at a position whose subject the checker does not record")
                return
              }
            }
          }
        }
      }
      lowerExpr(c, inner)
      val slotTy = if isFloating {
        if isFloat32 {
          MFloat
        } else {
          MDouble
        }
      } else if isLong or isULong {
        MLong
      } else if isByte {
        MByte
      } else {
        MInt
      }
      val slot = newLocal(c, slotTy)
      emit(c, MStloc(slot = slot))
      emitRangeGuardOnSlot(c, slot, e.ty, subject)
      emit(c, MLdloc(slot = slot))
    }
    case _ -> fail(c, "a range check to " + showTy(c, e.ty))
  }
}

/// The bound checks of a `Double` or `Float` range: the AST path tests `v >= lo and v <= hi`, which is false for a NaN, so each
/// comparison is built from the ordered `cgt`, `clt` and `ceq` (all false for a NaN) and a NaN falls to `bad`.  `isFloat`: the value
/// and the bounds are binary32.
func emitFloatRangeBounds(
  c: in LCtx,
  slot: in Int,
  isFloat: in Bool,
  loF: in Option[Double],
  hiF: in Option[Double],
  inclusive: in Bool,
  bad: in Int,
): Unit {
  match loF {
    case Some(l) -> {
      val lowOk = freshLabel(c)
      emit(c, MLdloc(slot = slot))
      emit(c, if isFloat { MLdcR4(v = l) } else { MLdcR8(v = l) })
      emit(c, MCgt)
      emit(c, MBrTrue(label = lowOk))
      emit(c, MLdloc(slot = slot))
      emit(c, if isFloat { MLdcR4(v = l) } else { MLdcR8(v = l) })
      emit(c, MCeq)
      emit(c, MBrFalse(label = bad))
      emit(c, MLabel(id = lowOk))
    }
    case None -> ()
  }
  match hiF {
    case Some(h) -> {
      emit(c, MLdloc(slot = slot))
      emit(c, if isFloat { MLdcR4(v = h) } else { MLdcR8(v = h) })
      emit(c, MClt)
      if inclusive {
        val highOk = freshLabel(c)
        emit(c, MBrTrue(label = highOk))
        emit(c, MLdloc(slot = slot))
        emit(c, if isFloat { MLdcR4(v = h) } else { MLdcR8(v = h) })
        emit(c, MCeq)
        emit(c, MBrFalse(label = bad))
        emit(c, MLabel(id = highOk))
      } else {
        emit(c, MBrFalse(label = bad))
      }
    }
    case None -> ()
  }
}

/// `Double range 0.0 ..= 1.0`: the type's text in a range-violation message.  The bounds are the folded values (a `Float` bound is the
/// binary32 value's text), so a bound written other than as `toString` of its value prints differently from the AST path (D1327).
func floatRangeTypeText(
  c: in LCtx, u: in Ty, loF: in Option[Double], hiF: in Option[Double], inclusive: in Bool
): String {
  val loText = match loF { case Some(l) -> floatBoundText(l) + " "; case None -> "" }
  val op = if inclusive { "..=" } else { ".." }
  val hiText = match hiF { case Some(h) -> " " + floatBoundText(h); case None -> "" }
  showTy(c, u) + " range " + loText + op + hiText
}

/// A floating bound as the source writes a plain one: an integral value keeps its `.0` (`toString` on this target prints `1`).
func floatBoundText(v: in Double): String {
  val t = toString(v)
  if Str.contains(t, ".") or Str.contains(t, "E") or Str.contains(t, "e") or Str.contains(t, "N") or Str.contains(t, "I") {
    t
  } else {
    t + ".0"
  }
}

func lowerConvert(c: in LCtx, e: in TExpr, kind: in ConvKind, inner: in TExpr): Unit {
  match kind {
    case CvWiden(to) -> {
      val from = match primOf(c, inner.ty, "a widening") { case Some(k) -> k; case None -> return }
      lowerExpr(c, inner)
      match to {
        case TPLong -> match from {
          case TPInt -> emit(c, MConvI8)
          case TPChar -> emit(c, MConvI8)
          case TPByte -> emit(c, MConvU8)
          // A `Nat` is held as the `Long` it widens to (`primOf` reads it as one): the same bits, nothing to convert.
          case TPLong -> ()
          case _ -> fail(c, "a widening of " + renderTy(inner.ty) + " to Long")
        }
        case TPDouble -> match from {
          case TPInt -> emit(c, MConvR8)
          case TPLong -> emit(c, MConvR8)
          case TPFloat -> emit(c, MConvR8)
          case _ -> fail(c, "a widening of " + renderTy(inner.ty) + " to Double")
        }
        case TPFloat -> match from {
          case TPInt -> emit(c, MConvR4)
          case TPLong -> emit(c, MConvR4)
          case _ -> fail(c, "a widening of " + renderTy(inner.ty) + " to Float")
        }
        case TPInt -> match from {
          case TPChar -> ()
          case TPByte -> ()
          case _ -> fail(c, "a widening of " + renderTy(inner.ty) + " to Int")
        }
        // The zero-extending widenings of the unsigned chain `Byte < UInt < ULong` (#7805, #7812): a `UInt` shares `int32` with
        // `Int`, so `conv.i8` would sign-extend it; a `Byte` is already zero-extended in its `int32` slot.
        case TPULong -> match from {
          case TPUInt -> emit(c, MConvU8)
          case TPByte -> emit(c, MConvU8)
          case TPULong -> ()
          case _ -> fail(c, "a widening of " + renderTy(inner.ty) + " to ULong")
        }
        case TPUInt -> match from {
          case TPByte -> ()
          case TPUInt -> ()
          case _ -> fail(c, "a widening of " + renderTy(inner.ty) + " to UInt")
        }
        case _ -> fail(c, "a widening to " + renderTy(e.ty))
      }
    }
    // The same bits at the other signedness: unsigned values are signed slots (D1201), so it is the identity.
    case CvReinterpret -> lowerExpr(c, inner)
    // `T.from(x)`: the static factory of the distinct or range type (a range violation throws there).
    case CvWrapDistinct(sym) -> {
      val d = match distinctOfSym(c, sym, "a wrap") { case Some(d) -> d; case None -> return }
      match msilTyOf(c.env, inner.ty) {
        case Some(a) -> if a != d.inner {
          fail(c, "a wrap of " + showTy(c, inner.ty) + " that is not the underlying type")
          return
        }
        case None -> {
          fail(c, "a wrap of " + showTy(c, inner.ty))
          return
        }
      }
      lowerExpr(c, inner)
      emit(c, MCall(methodToken = d.fromTok))
    }
    // The underlying value of a distinct or range type: a read of its `value` field.
    case CvUnwrapDistinct(sym) -> {
      val d = match distinctOfSym(c, sym, "an unwrap") { case Some(d) -> d; case None -> return }
      lowerExpr(c, inner)
      emit(c, MLdfld(fieldToken = d.valueTok))
    }
    // A range subtype read as its base type moves no bits when both lower to the same type (D1258); a distinct class is read through
    // its value field.
    case CvUnrefine -> match (msilTyOf(c.env, inner.ty), msilTyOf(c.env, e.ty)) {
      case (Some(a), Some(b)) -> if a == b {
        lowerExpr(c, inner)
      } else {
        match distinctOfTy(c, inner.ty) {
          case Some(d) -> if d.inner == b {
            lowerExpr(c, inner)
            emit(c, MLdfld(fieldToken = d.valueTok))
          } else {
            fail(c, "an unrefine of " + showTy(c, inner.ty) + " to " + showTy(c, e.ty))
          }
          case None -> fail(c, "an unrefine of " + showTy(c, inner.ty) + " to " + showTy(c, e.ty))
        }
      }
      case _ -> fail(c, "an unrefine of " + showTy(c, inner.ty))
    }
    case CvRangeCheck -> lowerRangeCheck(c, e, inner)
    // A `Long` taken as a `Nat` (the argument of a `Nat`-backed `from`): checked as `.toNat()` is (D1355).
    case CvLongToNat -> {
      lowerExpr(c, inner)
      lowerToNat(c, "Long")
    }
    // A reference is its own nullable form (D1160).
    case CvLiftNullable -> match msilTyOf(c.env, inner.ty) {
      case Some(value) -> {
        lowerExpr(c, inner)
        emitBoxForErased(c, value)
      }
      case None -> fail(c, "a nullable of " + showTy(c, inner.ty))
    }
    // A `T?` as an `Option[T]` (D1711): `None` when the reference is null, else `Some` of it.
    case CvNullableToOption -> match (msilTyOf(c.env, inner.ty), optionOf(c, e.ty)) {
      case (Some(_), Some(opt)) -> {
        val some = freshLabel(c)
        val done = freshLabel(c)
        lowerExpr(c, inner)
        emit(c, MDup)
        emit(c, MBrTrue(label = some))
        emit(c, MPop)
        emitGenericCaseNew(c, opt.none, opt.targs)
        emit(c, MBr(label = done))
        emit(c, MLabel(id = some))
        match nullableValueTy(c.env, inner.ty) {
          case Some(value) -> emitUnboxFromErased(c, value)
          case None -> ()
        }
        emitGenericCaseNew(c, opt.some, opt.targs)
        emit(c, MLabel(id = done))
      }
      case _ -> fail(c, "an Option of " + showTy(c, inner.ty))
    }
    case CvUpcast(_) -> {
      match msilTyOf(c.env, inner.ty) {
        case Some(MClass(_)) -> lowerExpr(c, inner)
        case Some(MGenericInstByName(_, _)) -> lowerExpr(c, inner)
        case _ -> fail(c, "an upcast of " + showTy(c, inner.ty))
      }
    }
    // A host value used where the language has its own type (D1147): the same CLR value when the two types lower alike (a host
    // `byte[]` and a `slice[Byte]`, a `Task<T>` and the built-in `Task[T]`), a host `Object` unboxed or cast to the type the
    // checker wants, as the AST lowering's `coerceArgTo` does.
    case CvFromHost -> {
      val from = match msilTyOf(c.env, inner.ty) {
        case Some(t) -> t
        case None -> {
          fail(c, "a host result of type " + showTy(c, inner.ty))
          return
        }
      }
      val to = match msilTyOf(c.env, e.ty) {
        case Some(t) -> t
        case None -> {
          fail(c, "a host result converted to " + showTy(c, e.ty))
          return
        }
      }
      lowerExpr(c, inner)
      if from != to {
        match from {
          case MObject -> emitUnboxFromErased(c, to)
          case MClassRef(_, "System.Object") -> emitUnboxFromErased(c, to)
          // A host enum is its underlying integer on the evaluation stack: `Int` takes it with a `conv.i4` (the AST lowering's
          // `widenNarrowPrimResult`), and the host's own `Single` and `Double` are the `Float` and `Double` they are.
          case MValueTypeRef(_, fqn) -> if to == MInt {
            emit(c, MConvI4)
          } else if (fqn == "System.Single" and to == MFloat) or (fqn == "System.Double" and to == MDouble) or (fqn == "System.UInt32" and to == MLong) {
            // A `uint` the host call plan widened to `int64` (zero-extended) is the `Long` already (D1431).
            ()
          } else {
            fail(c, "a host result converted from " + showTy(c, inner.ty) + " to " + showTy(c, e.ty))
          }
          case _ -> fail(c, "a host result converted from " + showTy(c, inner.ty) + " to " + showTy(c, e.ty))
        }
      }
    }
    // A value passed where a host member wants its own type: a slice as the host array it is, a scalar boxed where the host
    // wants an `Object`, anything else as it is when the two lower alike.
    case CvBoxToHost(host) -> {
      if lowerSliceAsHostCollection(c, inner, host) {
        return
      }
      val from = match msilTyOf(c.env, inner.ty) {
        case Some(t) -> t
        case None -> {
          fail(c, "a value of type " + showTy(c, inner.ty) + " passed to the host")
          return
        }
      }
      val to = match msilTyOf(c.env, e.ty) {
        case Some(t) -> t
        case None -> {
          fail(c, "a value passed as the host type " + showTy(c, e.ty))
          return
        }
      }
      lowerExpr(c, inner)
      if from != to {
        match to {
          case MObject -> emitBoxForErased(c, from)
          case MClassRef(_, "System.Object") -> emitBoxForErased(c, from)
          // A `Float` or `Double` passed as the host's own `Single` or `Double`: the same stack value.
          case MValueTypeRef(_, fqn) -> if (fqn == "System.Single" and from == MFloat) or (fqn == "System.Double" and from == MDouble) {
            ()
          } else if (from == MInt or from == MLong) and lowerNarrowHostInt(c, fqn, from) {
            // An `Int` or `Long` narrowed to a CLR integer Lyric has no type for, with the range check the AST lowering makes (D1451).
          } else {
            fail(c, "a value of type " + showTy(c, inner.ty) + " passed as " + showTy(c, e.ty))
          }
          // A host class used as its base class or interface (`MemoryStream` as `Stream`): the checker accepted the pair, and a reference
          // needs no instruction.
          case MClassRef(_, _) -> match from {
            case MClassRef(_, _) -> ()
            // A closed generic host class as its non-generic base (`Task<T>` as `Task`).
            case MGenericInst(_, _, _) -> ()
            // A record or union of the program as the extern interface its `impl` implements (`IDisposable`, `IEnumerable`): the class has
            // the `InterfaceImpl` row, so the reference is the interface value as it is (D1439).
            case MClass(_) -> ()
            case MGenericInstByName(_, _) -> ()
            case _ -> fail(
              c,
              "a value of type " + showTy(c, inner.ty) + " passed as " + showTy(c, e.ty)
            )
          }
          case _ -> fail(c, "a value of type " + showTy(c, inner.ty) + " passed as " + showTy(c, e.ty))
        }
      }
    }
    // A function value that never returns is one at any result type (docs/01 section 2.11): the two function types lower to the same
    // delegate when `Never` and `Unit` are both `void`, and the value is then used as it is (D1244).
    case CvNeverFn -> match (msilTyOf(c.env, inner.ty), msilTyOf(c.env, e.ty)) {
      case (Some(a), Some(b)) -> if a == b {
        lowerExpr(c, inner)
      } else {
        fail(
          c,
          "a conversion: CvNeverFn of " + showTy(c, inner.ty) + " to " + showTy(c, e.ty) +
            ", which lower to different delegates"
        )
      }
      case _ -> fail(
        c,
        "a conversion: CvNeverFn of " + showTy(c, inner.ty) + " to " + showTy(c, e.ty)
      )
    }
    // A value that never exists (`val n = None?; n.length`, an arm that returns or panics at a join) is made by no instruction: the
    // operand ends the path, and the join takes its stack shape from the arms that reach it (D1284).
    case CvFromNever -> {
      lowerExpr(c, inner)
      if not isDead(c) {
        emit(c, MLdNull)
        emit(c, MThrow)
      }
    }
    case _ -> fail(c, "a conversion: " + convKindName(kind) + " of " + showTy(c, inner.ty) + " to " + showTy(c, e.ty))
  }
}

func lowerIf(c: in LCtx, e: in TExpr, cond: in TExpr, thenB: in TExpr, elseB: in Option[TExpr]): Unit {
  val elseL = freshLabel(c)
  val endL = freshLabel(c)
  lowerExpr(c, cond)
  emit(c, MBrFalse(label = elseL))
  lowerExpr(c, thenB)
  match elseB {
    case None -> {
      if hasValue(thenB.ty) {
        fail(c, "an if with a value and no else")
      }
      emit(c, MLabel(id = elseL))
    }
    case Some(eb) -> {
      if not isDead(c) {
        emit(c, MBr(label = endL))
      }
      emit(c, MLabel(id = elseL))
      lowerExpr(c, eb)
      emit(c, MLabel(id = endL))
      if hasValue(e.ty) {
        if not (hasValue(thenB.ty) or isNever(thenB.ty)) or not (hasValue(eb.ty) or isNever(eb.ty)) {
          fail(c, "an if whose branches do not both have a value")
        }
      }
    }
  }
}

func isNever(t: in Ty): Bool {
  match t {
    case TNever -> true
    case _ -> false
  }
}

func lowerShort(c: in LCtx, op: in ShortOp, lhs: in TExpr, rhs: in TExpr): Unit {
  match op {
    case ShAnd -> {
      val falseL = freshLabel(c)
      val afterL = freshLabel(c)
      lowerExpr(c, lhs)
      emit(c, MBrFalse(label = falseL))
      lowerExpr(c, rhs)
      emit(c, MBrFalse(label = falseL))
      emit(c, MLdcI4(v = 1))
      emit(c, MBr(label = afterL))
      emit(c, MLabel(id = falseL))
      emit(c, MLdcI4(v = 0))
      emit(c, MLabel(id = afterL))
      c.dead[0] = false
    }
    case ShOr -> {
      val trueL = freshLabel(c)
      val afterL = freshLabel(c)
      lowerExpr(c, lhs)
      emit(c, MBrTrue(label = trueL))
      lowerExpr(c, rhs)
      emit(c, MBrTrue(label = trueL))
      emit(c, MLdcI4(v = 0))
      emit(c, MBr(label = afterL))
      emit(c, MLabel(id = trueL))
      emit(c, MLdcI4(v = 1))
      emit(c, MLabel(id = afterL))
      c.dead[0] = false
    }
    // `a implies b` is `not a or b`: true as soon as `a` is false, else `b`.
    case ShImplies -> {
      val trueL = freshLabel(c)
      val afterL = freshLabel(c)
      lowerExpr(c, lhs)
      emit(c, MBrFalse(label = trueL))
      lowerExpr(c, rhs)
      emit(c, MBrTrue(label = trueL))
      emit(c, MLdcI4(v = 0))
      emit(c, MBr(label = afterL))
      emit(c, MLabel(id = trueL))
      emit(c, MLdcI4(v = 1))
      emit(c, MLabel(id = afterL))
      c.dead[0] = false
    }
    // `a ?? b` over a nullable reference: the value when it is not `null`, else `b` (D1160).
    case ShCoalesce -> match msilTyOf(c.env, lhs.ty) {
      case Some(_) -> {
        val keepL = freshLabel(c)
        val endL = freshLabel(c)
        lowerExpr(c, lhs)
        emit(c, MDup)
        emit(c, MBrTrue(label = keepL))
        emit(c, MPop)
        lowerExpr(c, rhs)
        emit(c, MBr(label = endL))
        emit(c, MLabel(id = keepL))
        match nullableValueTy(c.env, lhs.ty) {
          case Some(value) -> emitUnboxFromErased(c, value)
          case None -> ()
        }
        emit(c, MLabel(id = endL))
        c.dead[0] = false
      }
      case None -> fail(c, "a coalescing operator over " + showTy(c, lhs.ty))
    }
  }
}

/// The MSIL type of the value a `T?` holds as `object`; `None` for any other type.
func nullableValueTy(env: in TirLowerEnv, t: in Ty): Option[MsilType] {
  match t {
    case TNullable(inner) -> msilTyOf(env, inner)
    case _ -> None
  }
}

func popValue(c: in LCtx, t: in Ty): Unit {
  if hasValue(t) and not isDead(c) {
    emit(c, MPop)
  }
}

/// The type the managed pointer of an `out` or `inout` parameter points to; `None` for every other local.
func byrefInner(c: in LCtx, id: in LocalId): Option[MsilType] {
  match mapGet(c.slotTys, id.id) {
    case Some(MByRef(inner)) -> Some(value = inner)
    case _ -> None
  }
}

func loadLocal(c: in LCtx, id: in LocalId): Unit {
  match mapGet(c.params, id.id) {
    case Some(p) -> {
      emit(c, MLdarg(slot = p))
      match byrefInner(c, id) {
        case Some(inner) -> {
          emit(c, MLdind(ty = inner))
          match mapGet(c.erasedByref, id.id) {
            case Some(real) -> emitUnboxFromErased(c, real)
            case None -> ()
          }
        }
        case None -> ()
      }
    }
    case None -> match mapGet(c.localIx, id.id) {
      case Some(ix) -> {
        emit(c, MLdloc(slot = ix))
        match mapGet(c.lam.cells, id.id) {
          case Some(cls) -> {
            emitClosureFieldLoad(c, cls, "v")
            if c.lam.objCells.containsKey(id.id) {
              match mapGet(c.slotTys, id.id) {
                case Some(t) -> emitUnboxFromErased(c, t)
                case None -> ()
              }
            }
          }
          case None -> ()
        }
      }
      case None -> match mapGet(c.slotTys, id.id) {
        case Some(MVoid) -> ()
        case _ -> fail(c, "a read of a local with no slot")
      }
    }
  }
}

func storeLocal(c: in LCtx, id: in LocalId): Unit {
  match mapGet(c.params, id.id) {
    case Some(p) -> match byrefInner(c, id) {
      // The value is on the stack and the pointer must go under it: park it in a local.
      case Some(inner) -> {
        val tmp = newLocal(c, inner)
        emit(c, MStloc(slot = tmp))
        emit(c, MLdarg(slot = p))
        emit(c, MLdloc(slot = tmp))
        emit(c, MStind(ty = inner))
      }
      case None -> emit(c, MStarg(slot = p))
    }
    case None -> match mapGet(c.localIx, id.id) {
      case Some(ix) -> match mapGet(c.lam.cells, id.id) {
        // The value is on the stack and the cell must go under it: park it in a local.
        case Some(cls) -> {
          val tmp = newLocal(c, match mapGet(c.slotTys, id.id) { case Some(t) -> t; case None -> MObject })
          emit(c, MStloc(slot = tmp))
          emit(c, MLdloc(slot = ix))
          emit(c, MLdloc(slot = tmp))
          emitClosureFieldStore(c, cls, "v")
        }
        case None -> emit(c, MStloc(slot = ix))
      }
      // A `Unit` `var` has no slot (`TsVar`): the value of an assignment to it is `Unit`, which leaves nothing on the stack to store.
      case None -> match mapGet(c.slotTys, id.id) {
        case Some(MVoid) -> ()
        case _ -> fail(c, "an assignment to a local with no slot")
      }
    }
  }
}

/// Whether `ty` is a range-refined place and `op` a compound assignment: the result must be checked against the range, which the
/// builder's `CvRangeCheck` (a plain `=` only) does not express.
func refusesRefinedCompound(ty: in Ty, op: in AssignKind): Bool {
  match ty {
    case TRefined(_, _, _, _, _, _) -> match op { case AkSet -> false; case _ -> true }
    case _ -> false
  }
}

/// The result of a compound assignment is on the stack: when the target is a range-refined `Int`, `Long`, `Double` or `Float`, it is
/// checked against the range (the AST path's assert after the operation, the checker's `subject` text: `Dial field level`, or
/// `<function> <variable>`) and left on the stack.  A range type of any other kind, or a target the checker named no subject for, stays
/// on the AST path (the tolerated reason of #10049).
func guardRefinedResult(c: in LCtx, placeTy: in Ty, subject: in Option[String]): Unit {
  match placeTy {
    case TRefined(u, _, _, _, _, _) -> {
      val kind = match u { case TPrim(k) -> Some(value = k); case _ -> None }
      val slotTy = match kind {
        case Some(TPInt) -> Some(value = MInt)
        case Some(TPLong) -> Some(value = MLong)
        case Some(TPUInt) -> Some(value = MInt)
        case Some(TPULong) -> Some(value = MLong)
        case Some(TPByte) -> Some(value = MByte)
        case Some(TPDouble) -> Some(value = MDouble)
        case Some(TPFloat) -> Some(value = MFloat)
        case _ -> None
      }
      match slotTy {
        case Some(st) -> match subject {
          case Some(s) -> {
            val slot = newLocal(c, st)
            emit(c, MStloc(slot = slot))
            emitRangeGuardOnSlot(c, slot, placeTy, s)
            emit(c, MLdloc(slot = slot))
          }
          case None -> fail(c, "an assignment to a refined place")
        }
        case None -> fail(c, "an assignment to a refined place")
      }
    }
    case _ -> ()
  }
}

/// `recv.f = value` and `recv.f op= value` on a field of a non-generic record: the receiver is evaluated once.
func lowerFieldAssign(
  c: in LCtx,
  sp: in Span,
  placeTy: in Ty,
  recv: in TExpr,
  f: in FieldRef,
  op: in AssignKind,
  value: in TExpr,
): Unit {
  match c.env.externOf(f.owner.id) {
    case ExGenericRecord(g) -> {
      lowerGenericRecordFieldSet(c, sp, placeTy, g, recv, f, op, value)
      return
    }
    case _ -> ()
  }
  // A field of the generic per-length class being lowered (`Slots__V2`, over `T`) is set as a field of a generic record.
  match perLengthGenericRecordOf(c, f.owner) {
    case Some(g) -> {
      lowerGenericRecordFieldSet(c, sp, placeTy, g, recv, f, op, value)
      return
    }
    case None -> ()
  }
  val r = match recordOf(c, f.owner, "a field assignment") { case Some(r) -> r; case None -> return }
  if f.index < 0 or f.index >= r.fields.count or r.fields[f.index].name != f.name {
    fail(c, "a field assignment to " + f.name + " that the code generator does not know")
    return
  }
  val fld = r.fields[f.index]
  match msilTyOf(c.env, recv.ty) {
    case Some(MClass(cn)) -> if cn != r.className {
      fail(c, "a field assignment through a receiver of another class")
      return
    }
    case _ -> {
      fail(c, "a field assignment through a receiver of type " + showTy(c, recv.ty))
      return
    }
  }
  match op {
    case AkSet -> {
      lowerExpr(c, recv)
      lowerFieldValue(c, fld, value, 1)
      emit(c, MStfld(fieldToken = fld.token))
    }
    case _ -> {
      match msilTyOf(c.env, value.ty) {
        case Some(t) -> if not slotTyAgrees(c.env, fld.ty, t) {
          fail(c, "a compound assignment whose type is not the field's")
          return
        }
        case None -> return
      }
      val tmp = newLocal(c, MClass(className = r.className))
      lowerExpr(c, recv)
      emit(c, MStloc(slot = tmp))
      emit(c, MLdloc(slot = tmp))
      emit(c, MLdloc(slot = tmp))
      emit(c, MLdfld(fieldToken = fld.token))
      if not emitCompoundTail(c, value.ty, value, 2, op) {
        return
      }
      guardRefinedResult(c, placeTy, mapGet(c.env.rangeSubjects, spanKey(sp)))
      emit(c, MStfld(fieldToken = fld.token))
    }
  }
}

/// With an index on the stack above the array's list: panics unless `0 <= i < n`, with the AST lowering's message
/// (`index i out of range for array[N]`, `Lyric.ContractElaborator`'s array lowering), and leaves the index in place as an `Int`.
/// `wide` says the index is a `Long`, which is compared at its own width and then narrowed.
func emitArrayIndexCheckAs(c: in LCtx, n: in Int, wide: in Bool, unsigned: in Bool = false): Unit {
  val ix = newLocal(c, if wide { MLong } else { MInt })
  val okL = freshLabel(c)
  val failL = freshLabel(c)
  emit(c, MStloc(slot = ix))
  emit(c, MLdloc(slot = ix))
  if wide {
    emit(c, MLdcI8(v = 0))
  } else {
    emit(c, MLdcI4(v = 0))
  }
  emit(c, MBrLt(label = failL))
  emit(c, MLdloc(slot = ix))
  if wide {
    emit(c, MLdcI8(v = n.toLong()))
  } else {
    emit(c, MLdcI4(v = n))
  }
  emit(c, MBrGe(label = failL))
  emit(c, MLdloc(slot = ix))
  if wide {
    emit(c, MConvI4)
  }
  emit(c, MBr(label = okL))
  emit(c, MLabel(id = failL))
  emit(c, MLdStr(token = c.env.internString("index ")))
  emit(c, MLdloc(slot = ix))
  emit(
    c,
    MBox(
      typeToken = if unsigned and c.env.tokens.boxULong != 0 {
        c.env.tokens.boxULong
      } else if wide {
        c.env.tokens.boxLong
      } else {
        c.env.tokens.boxInt
      }
    )
  )
  emit(c, MCallvirt(methodToken = c.env.tokens.objToString))
  emit(c, MCall(methodToken = c.env.tokens.concat2))
  emit(c, MLdStr(token = c.env.internString(" out of range for array[" + toString(n) + "]")))
  emit(c, MCall(methodToken = c.env.tokens.concat2))
  emit(c, MNewobj(ctorToken = c.env.tokens.exceptionCtor))
  emit(c, MThrow)
  emit(c, MLabel(id = okL))
  c.dead[0] = false
}

func emitArrayIndexCheck(c: in LCtx, n: in Int): Unit {
  emitArrayIndexCheckAs(c, n, false)
}

/// Whether an array index of type `t` is one the check lowers: an `Int`, a `Byte` (an `int32` already) or a `Long`.
func arrayIndexWide(t: in Ty): Option[Bool] {
  match t {
    case TPrim(TPInt) -> Some(value = false)
    case TPrim(TPByte) -> Some(value = false)
    case TPrim(TPLong) -> Some(value = true)
    // A `ULong` is compared as the `int64` it is stored in: a value of 2^63 or more is negative there, which is out of range as it is (D1455).
    case TPrim(TPULong) -> Some(value = true)
    case _ -> None
  }
}

func isULongTy(t: in Ty): Bool {
  match t {
    case TPrim(TPULong) -> true
    case _ -> false
  }
}

/// Whether `t` is an instance of a generic union (`Option[Int]`) whose payloads compare by `Object.Equals` as `==` does: every type argument is a
/// scalar or a `String` (a record or union payload may hold a list, which the same `Equals` would compare by reference).  A list, an array or a tuple inside the payload is compared by reference there, which `==` is not
/// (D1430).
func isGenericUnionTy(c: in LCtx, t: in Ty): Bool {
  match t {
    case TNamed(sym, targs) -> if targs.count > 0 {
      for a in targs {
        match a {
          case TPrim(_) -> ()
          case _ -> return false
        }
      }
      match c.env.externOf(sym.id) {
        case ExGenericUnion(_) -> true
        case _ -> false
      }
    } else {
      false
    }
    case _ -> false
  }
}

/// The structural equality function of the record `sym` (`Pkg::__lyric_eq_R(R,R)`, `Lyric.Tir.Build.buildRecordEqFn`), as the code generator
/// registered it; `None` for a record without one (compared by identity) and for one declared in another package.
func recordEqCallee(c: in LCtx, sym: in SymbolId): Option[TirCallee] {
  val rk = match c.env.keyOf(sym.id) { case Some(k) -> k; case None -> return None }
  val ek = match recordEqFnKey(rk) { case Some(k) -> k; case None -> return None }
  // An equality function is an instance the typed IR added to the unit (D1448): its callee is known by the symbol the instance was given,
  // and the key table answers for it.
  for id in mapKeys(c.env.callees) {
    match c.env.keyOf(id) {
      case Some(k) -> if k == ek { return mapGet(c.env.callees, id) }
      case None -> ()
    }
  }
  None
}

/// The two `Option[T]` on the stack replaced by whether they are equal: both `None`, or both `Some` of equal payloads, which compare as an element
/// of an array does (a payload that holds a list or an array is compared by its elements, which the `Equals` override of the case classes does not do).
func emitOptionEqOnStack(c: in LCtx, ty: in Ty): Bool {
  val ol = match optionOf(c, ty) {
    case Some(o) -> o
    case None -> {
      fail(c, "an equality of " + showTy(c, ty))
      return false
    }
  }
  val pty = match ty {
    case TNamed(_, a) -> if a.count == 1 {
      a[0]
    } else {
      fail(c, "an equality of " + showTy(c, ty))
      return false
    }
    case _ -> {
      fail(c, "an equality of " + showTy(c, ty))
      return false
    }
  }
  val x = newLocal(c, ol.ty)
  val y = newLocal(c, ol.ty)
  val xs = newLocal(c, MBool)
  val ys = newLocal(c, MBool)
  val cls = genericClassName(ol.some, ol.ty)
  val falseL = freshLabel(c)
  val trueL = freshLabel(c)
  val endL = freshLabel(c)
  emit(c, MStloc(slot = y))
  emit(c, MStloc(slot = x))
  emit(c, MLdloc(slot = x))
  emit(c, MIsinstGeneric(className = cls, typeArgs = ol.targs))
  emit(c, MLdNull)
  emit(c, MCeq)
  emit(c, MLdcI4(v = 1))
  emit(c, MXor)
  emit(c, MStloc(slot = xs))
  emit(c, MLdloc(slot = y))
  emit(c, MIsinstGeneric(className = cls, typeArgs = ol.targs))
  emit(c, MLdNull)
  emit(c, MCeq)
  emit(c, MLdcI4(v = 1))
  emit(c, MXor)
  emit(c, MStloc(slot = ys))
  emit(c, MLdloc(slot = xs))
  emit(c, MLdloc(slot = ys))
  emit(c, MCeq)
  emit(c, MBrFalse(label = falseL))
  emit(c, MLdloc(slot = xs))
  emit(c, MBrFalse(label = trueL))
  var k = 0
  while k < 2 {
    emit(c, MLdloc(slot = if k == 0 { x } else { y }))
    emit(c, MCastclassGeneric(className = cls, typeArgs = ol.targs))
    emit(
      c,
      MLdfldGeneric(
        baseClassName = cls,
        typeArgs = ol.targs,
        fieldName = ol.some.fieldNames[0],
        fieldMsilType = ol.some.ctorParams[0]
      )
    )
    k = k + 1
  }
  match pty {
    case TArray(_, _) -> if not emitArrayEqOnStack(c, pty) { return false }
    case TPrim(TPInt) -> emit(c, MCeq)
    case TPrim(TPLong) -> emit(c, MCeq)
    case TPrim(TPBool) -> emit(c, MCeq)
    case TPrim(TPChar) -> emit(c, MCeq)
    case TPrim(TPByte) -> emit(c, MCeq)
    case TPrim(TPString) -> emit(c, MCall(methodToken = c.env.tokens.objectStaticEquals))
    case _ -> {
      fail(c, "an equality of an option of " + showTy(c, pty))
      return false
    }
  }
  emit(c, MBr(label = endL))
  emit(c, MLabel(id = trueL))
  emit(c, MLdcI4(v = 1))
  emit(c, MBr(label = endL))
  emit(c, MLabel(id = falseL))
  emit(c, MLdcI4(v = 0))
  emit(c, MLabel(id = endL))
  c.dead[0] = false
  true
}

/// `a == b` (`negate` false) or `a != b` of two arrays of `N` elements.
func lowerArrayEq(c: in LCtx, vals: in List[TExpr], negate: in Bool): Unit {
  lowerExpr(c, vals[0])
  lowerExprAhead(c, vals[1], 1)
  if not emitArrayEqOnStack(c, vals[0].ty) {
    return
  }
  if negate {
    emit(c, MLdcI4(v = 1))
    emit(c, MXor)
  }
}

/// The two `List<el>` of an array type `ty` on the stack replaced by whether their elements are pairwise equal: a loop over the
/// positions, the operands in locals.  Scalars compare by `ceq` (floating point structurally: a NaN equals a NaN, and zero equals
/// negative zero, as `==` on a tuple does), a `String` and a union by `Object.Equals`, an array by this loop in turn, and a map, a set, a tuple
/// or a `List` as `==` on one does (D172, D206: two maps are equal when their sizes match and every key of one is in the other with an equal value,
/// whatever the order; never by reference).  False (after a counted failure) for an element of any other kind.
func emitArrayEqOnStack(c: in LCtx, ty: in Ty): Bool {
  val n = match arrayLenIn(c, ty) {
    case Some(n) -> n
    case None -> {
      fail(c, "an equality of arrays whose length the type does not fix")
      return false
    }
  }
  val el = match listElemTy(c.env, ty) {
    case Some(el) -> el
    case None -> {
      fail(c, "an equality of " + showTy(c, ty))
      return false
    }
  }
  val elTy = match ty { case TArray(_, t) -> t; case _ -> ty }
  // How an element pair on the stack is compared: 0 scalar, 1 `Object.Equals`, 2 a nested array, 5 a map, set or tuple (the code generator's
  // structural plan), 6 a `List`.
  val kind = match el {
    case MInt | MLong | MDouble | MFloat | MBool | MChar | MByte -> 0
    case MString -> 1
    case MConcreteList(inner) -> match elTy {
      case TArray(_, _) -> 2
      case _ -> if isHostListTy(elTy) and listElemEqualable(c.env, listElemTyOf(elTy), inner) {
        6
      } else {
        -1
      }
    }
    case MTuple(_) | MSetOf(_) | MMapOf(_, _) | MConcreteMap(_, _) -> if isSome(c.env.structuralEq(el, c.locals.count, c.nextLabel[0])) {
      5
    } else {
      -1
    }
    case MClass(_) -> match elTy {
      case TNamed(sym, targs) -> if targs.count == 0 and isSome(unionClassOf(c.env, sym.id)) {
        1
      } else if targs.count == 0 and isSome(recordEqCallee(c, sym)) {
        3
      } else if targs.count == 0 and c.env.records.containsKey(sym.id) {
        // A record of the unit with no structural equality function (a `var` field, D1462) compares by identity, as `==` on one does:
        // the class has no `Equals` override, so `Object.Equals` is the reference comparison.
        1
      } else {
        -1
      }
      case _ -> -1
    }
    // An instance of a generic union (`Option[List[Int]]`) is structural through the `Equals` override its case classes carry (D1430).
    case MGenericInst(_, _, _) | MGenericInstByName(_, _) -> if isGenericUnionTy(c, elTy) {
      1
    } else if isSome(optionOf(c, elTy)) {
      4
    } else {
      -1
    }
    case _ -> -1
  }
  if kind < 0 {
    fail(c, "an equality of arrays of " + msilTypeKey(el) + " (" + showTy(c, elTy) + ")")
    return false
  }
  val a = newLocal(c, MConcreteList(elemTy = el))
  val b = newLocal(c, MConcreteList(elemTy = el))
  val i = newLocal(c, MInt)
  val loopL = freshLabel(c)
  val trueL = freshLabel(c)
  val falseL = freshLabel(c)
  val endL = freshLabel(c)
  emit(c, MStloc(slot = b))
  emit(c, MStloc(slot = a))
  emit(c, MLdcI4(v = 0))
  emit(c, MStloc(slot = i))
  emit(c, MLabel(id = loopL))
  emit(c, MLdloc(slot = i))
  emit(c, MLdcI4(v = n))
  emit(c, MBrGe(label = trueL))
  emit(c, MLdloc(slot = a))
  emit(c, MLdloc(slot = i))
  emit(c, MListOp(op = LoGetItem, elemTy = el))
  emit(c, MLdloc(slot = b))
  emit(c, MLdloc(slot = i))
  emit(c, MListOp(op = LoGetItem, elemTy = el))
  if kind == 2 {
    if not emitArrayEqOnStack(c, elTy) {
      return false
    }
    emit(c, MBrFalse(label = falseL))
  } else if kind == 1 {
    emit(c, MCall(methodToken = c.env.tokens.objectStaticEquals))
    emit(c, MBrFalse(label = falseL))
  } else if kind == 4 {
    if not emitOptionEqOnStack(c, elTy) {
      return false
    }
    emit(c, MBrFalse(label = falseL))
  } else if kind == 5 {
    val plan = match c.env.structuralEq(el, c.locals.count, c.nextLabel[0]) {
      case Some(p) -> p
      case None -> {
        fail(c, "an equality of arrays of " + msilTypeKey(el) + " (" + showTy(c, elTy) + ")")
        return false
      }
    }
    for lt in plan.locals {
      c.locals.add(lt)
    }
    c.nextLabel[0] = c.nextLabel[0] + plan.labels
    for ins in plan.insns {
      c.insns.add(ins)
    }
    emit(c, MBrFalse(label = falseL))
  } else if kind == 6 {
    val inner = match el { case MConcreteList(x) -> x; case _ -> el }
    lowerListEq(c, inner)
    emit(c, MBrFalse(label = falseL))
  } else if kind == 3 {
    // A record compares through its own `__lyric_eq_` function, as `==` on one record does (D888).
    val eqTok = match elTy {
      case TNamed(sym, _) -> match recordEqCallee(c, sym) { case Some(cl) -> cl.token; case None -> 0 }
      case _ -> 0
    }
    emit(c, MCall(methodToken = eqTok))
    emit(c, MBrFalse(label = falseL))
  } else {
    match el {
      // Aggregates compare floating-point elements structurally: a NaN equals a NaN, and zero equals negative zero (as `==` on a tuple does).
      case MDouble | MFloat -> {
        val x = newLocal(c, el)
        val y = newLocal(c, el)
        val sameL = freshLabel(c)
        emit(c, MStloc(slot = y))
        emit(c, MStloc(slot = x))
        emit(c, MLdloc(slot = x))
        emit(c, MLdloc(slot = y))
        emit(c, MCeq)
        emit(c, MBrTrue(label = sameL))
        emit(c, MLdloc(slot = x))
        emit(c, MLdloc(slot = x))
        emit(c, MCeq)
        emit(c, MBrTrue(label = falseL))
        emit(c, MLdloc(slot = y))
        emit(c, MLdloc(slot = y))
        emit(c, MCeq)
        emit(c, MBrTrue(label = falseL))
        emit(c, MLabel(id = sameL))
      }
      case _ -> {
        emit(c, MCeq)
        emit(c, MBrFalse(label = falseL))
      }
    }
  }
  emit(c, MLdloc(slot = i))
  emit(c, MLdcI4(v = 1))
  emit(c, MAdd)
  emit(c, MStloc(slot = i))
  emit(c, MBr(label = loopL))
  emit(c, MLabel(id = trueL))
  emit(c, MLdcI4(v = 1))
  emit(c, MBr(label = endL))
  emit(c, MLabel(id = falseL))
  emit(c, MLdcI4(v = 0))
  emit(c, MLabel(id = endL))
  c.dead[0] = false
  true
}

/// The `List<el>` on the stack replaced by a copy of it as an array of type `ty` is copied: an element that is itself an array is
/// copied in turn (a loop over the elements), any other is shared, a record keeping its identity.  An array of anything else
/// is `GetRange(0, Count)`.
func emitArrayCopyOnStack(c: in LCtx, ty: in Ty): Unit {
  val elTy = match ty { case TArray(_, t) -> t; case _ -> { fail(c, "a copy of " + showTy(c, ty)); return } }
  val el = match listElemTy(c.env, ty) {
    case Some(el) -> el
    case None -> {
      fail(c, "a copy of " + showTy(c, ty))
      return
    }
  }
  match elTy {
    case TArray(_, _) -> emitListCopyEach(c, el, elTy)
    // An array of buffers shares each buffer in turn (D226).
    case _ -> if isSome(bufferElemTy(c.env, elTy)) { emitListCopyEach(c, el, elTy) } else { emitListCopyOnStack(c, el) }
  }
}

/// The `List<el>` on the stack replaced by a new list of its elements each copied: an element that is an array is copied as an array is,
/// one that is a buffer is shared (a fresh handle over the same storage, D226).
func emitListCopyEach(c: in LCtx, el: in MsilType, elTy: in Ty): Unit {
  val src = newLocal(c, MConcreteList(elemTy = el))
  val dst = newLocal(c, MConcreteList(elemTy = el))
  val i = newLocal(c, MInt)
  val inner = newLocal(c, el)
  val loopL = freshLabel(c)
  val doneL = freshLabel(c)
  emit(c, MStloc(slot = src))
  emit(c, MListOp(op = LoCtor, elemTy = el))
  emit(c, MStloc(slot = dst))
  emit(c, MLdcI4(v = 0))
  emit(c, MStloc(slot = i))
  emit(c, MLabel(id = loopL))
  emit(c, MLdloc(slot = i))
  emit(c, MLdloc(slot = src))
  emit(c, MListOp(op = LoGetCount, elemTy = el))
  emit(c, MBrGe(label = doneL))
  emit(c, MLdloc(slot = src))
  emit(c, MLdloc(slot = i))
  emit(c, MListOp(op = LoGetItem, elemTy = el))
  match bufferElemTy(c.env, elTy) {
    case Some(be) -> emitBufferShareOnStack(c, be)
    case None -> emitArrayCopyOnStack(c, elTy)
  }
  emit(c, MStloc(slot = inner))
  emit(c, MLdloc(slot = dst))
  emit(c, MLdloc(slot = inner))
  emit(c, MListOp(op = LoAdd, elemTy = el))
  emit(c, MLdloc(slot = i))
  emit(c, MLdcI4(v = 1))
  emit(c, MAdd)
  emit(c, MStloc(slot = i))
  emit(c, MBr(label = loopL))
  emit(c, MLabel(id = doneL))
  emit(c, MLdloc(slot = dst))
}

/// `XArrayCopy`: a new array with the elements of `inner` (see `emitArrayCopyOnStack`).
func lowerArrayCopy(c: in LCtx, inner: in TExpr): Unit {
  match bufferElemTy(c.env, inner.ty) {
    case Some(el) -> {
      lowerExpr(c, inner)
      emitBufferShareOnStack(c, el)
      return
    }
    case None -> ()
  }
  lowerExpr(c, inner)
  emitArrayCopyOnStack(c, inner.ty)
}

/// The element type of `buffer[T]` (symbol id -2): `None` for another type and for `Unit`.
func bufferElemTy(env: in TirLowerEnv, t: in Ty): Option[MsilType] {
  match t {
    case TNamed(sym, args) -> if sym.id == -2 and args.count == 1 {
      match msilTyOf(env, args[0]) {
        case Some(MVoid) -> None
        case Some(m) -> Some(value = m)
        case None -> None
      }
    } else {
      None
    }
    case _ -> None
  }
}

/// A buffer is a handle (docs/67 section 4.4, D185): a `List<List<T>>` whose first slot is the storage and whose second slot, present
/// when the storage may be shared with another handle, is a copy of the first.  A copy of a buffer is a fresh handle over the same
/// storage with both handles marked; a write meets a marked handle by replacing its storage with a private copy and dropping the mark.
/// This is `Lyric.ContractElaborator`'s handle (`shareHandle`, `ensureUniqueStmt`), which the AST lowering runs as rewritten source
/// and the JVM's TIR lowering builds the same way (D1246).
/// The storage of the handle on the stack.
func emitBufferStorage(c: in LCtx, el: in MsilType): Unit {
  emit(c, MLdcI4(v = 0))
  emit(c, MListOp(op = LoGetItem, elemTy = MConcreteList(elemTy = el)))
}

/// The handle in `h` marked as shared, when it is not: a second slot holding its storage.
func emitBufferMark(c: in LCtx, el: in MsilType, h: in Int): Unit {
  val handleEl = MConcreteList(elemTy = el)
  val markedL = freshLabel(c)
  emit(c, MLdloc(slot = h))
  emit(c, MListOp(op = LoGetCount, elemTy = handleEl))
  emit(c, MLdcI4(v = 1))
  emit(c, MBrNe(label = markedL))
  emit(c, MLdloc(slot = h))
  emit(c, MLdloc(slot = h))
  emitBufferStorage(c, el)
  emit(c, MListOp(op = LoAdd, elemTy = handleEl))
  emit(c, MLabel(id = markedL))
}

/// `copy[buffer[T]](h)` of the handle on the stack: a fresh handle over the same storage, both handles marked.
func emitBufferShareOnStack(c: in LCtx, el: in MsilType): Unit {
  val handleEl = MConcreteList(elemTy = el)
  val src = newLocal(c, MConcreteList(elemTy = handleEl))
  val dst = newLocal(c, MConcreteList(elemTy = handleEl))
  emit(c, MStloc(slot = src))
  emitBufferMark(c, el, src)
  emit(c, MListOp(op = LoCtor, elemTy = handleEl))
  emit(c, MStloc(slot = dst))
  var k = 0
  while k < 2 {
    emit(c, MLdloc(slot = dst))
    emit(c, MLdloc(slot = src))
    emitBufferStorage(c, el)
    emit(c, MListOp(op = LoAdd, elemTy = handleEl))
    k = k + 1
  }
  emit(c, MLdloc(slot = dst))
}

/// Before a write: a handle marked as shared takes a private copy of its storage and drops the mark.  The handle is in `h`.
func emitBufferUnique(c: in LCtx, bufTy: in Ty, el: in MsilType, h: in Int): Unit {
  val handleEl = MConcreteList(elemTy = el)
  val doneL = freshLabel(c)
  emit(c, MLdloc(slot = h))
  emit(c, MListOp(op = LoGetCount, elemTy = handleEl))
  emit(c, MLdcI4(v = 1))
  emit(c, MBrLe(label = doneL))
  emit(c, MLdloc(slot = h))
  emit(c, MLdcI4(v = 0))
  emit(c, MLdloc(slot = h))
  emitBufferStorage(c, el)
  // A buffer of arrays copies its arrays with its storage, since a write reaches the row it holds (D226).
  match bufferRowTy(bufTy) {
    case Some(row) -> emitListCopyEach(c, el, row)
    case None -> emitListCopyOnStack(c, el)
  }
  emit(c, MListOp(op = LoSetItem, elemTy = handleEl))
  emit(c, MLdloc(slot = h))
  emit(c, MLdcI4(v = 1))
  emit(c, MListOp(op = LoRemoveAt, elemTy = handleEl))
  emit(c, MLabel(id = doneL))
}

/// The element type of `buffer[array[N, T]]` as the array type, `None` for any other type.
func bufferRowTy(t: in Ty): Option[Ty] {
  match t {
    case TNamed(sym, args) -> if sym.id == -2 and args.count == 1 {
      match args[0] {
        case TArray(len, el) -> Some(value = TArray(len = len, element = el))
        case _ -> None
      }
    } else {
      None
    }
    case _ -> None
  }
}

/// Whether the place `e` reads a place with no side effect, so evaluating it twice is the same as once: a local or a global, or a field or an
/// array element of one.
func isPurePlaceRead(e: in TExpr): Bool {
  match e.kind {
    case XLocal(_) -> true
    case XGlobal(_, _) -> true
    case XField(recv, _) -> isPurePlaceRead(recv)
    case XIndex(recv, idx, how) -> match how {
      case IkBuffer -> false
      case _ -> isPurePlaceRead(recv) and isSimpleIndexExpr(idx)
    }
    case _ -> false
  }
}

func isSimpleIndexExpr(idx: in TExpr): Bool {
  match idx.kind {
    case XLit(_) -> true
    case XLocal(_) -> true
    case _ -> false
  }
}

/// A write to an element of an array that is itself an element of a buffer (`rows[0][1] = v`): the buffer's storage is made private first,
/// copying its arrays with it (D226), so the write reaches only this handle's row; the row is then read from the private storage as the
/// write's receiver is lowered.  False, with nothing emitted, for a shape this does not cover (a field of the element, a buffer expression
/// with a side effect).
func makeBufferElementPrivate(c: in LCtx, recv: in TExpr): Bool {
  match recv.kind {
    case XIndex(buf, _, how) -> match how {
      case IkBuffer -> {
        if not isPurePlaceRead(buf) {
          return false
        }
        match recv.ty {
          case TArray(_, _) -> ()
          case _ -> return false
        }
        val el = match bufferElemTy(c.env, buf.ty) { case Some(el) -> el; case None -> return false }
        val handle = newLocal(c, MConcreteList(elemTy = MConcreteList(elemTy = el)))
        lowerExpr(c, buf)
        emit(c, MStloc(slot = handle))
        emitBufferUnique(c, buf.ty, el, handle)
        true
      }
      case _ -> false
    }
    case _ -> false
  }
}

/// A check of the `Int` in `ix` against the length of the storage in `store` that panics as the AST lowering's checked index does:
/// `index <i> out of range for buffer of length <n>`.
func emitBufferIndexCheck(c: in LCtx, el: in MsilType, store: in Int, ix: in Int): Unit {
  val okL = freshLabel(c)
  val failL = freshLabel(c)
  emit(c, MLdloc(slot = ix))
  emit(c, MLdcI4(v = 0))
  emit(c, MBrLt(label = failL))
  emit(c, MLdloc(slot = ix))
  emit(c, MLdloc(slot = store))
  emit(c, MListOp(op = LoGetCount, elemTy = el))
  emit(c, MBrLt(label = okL))
  emit(c, MLabel(id = failL))
  emit(c, MLdStr(token = c.env.internString("index ")))
  emit(c, MLdloc(slot = ix))
  emit(c, MBox(typeToken = c.env.tokens.boxInt))
  emit(c, MCallvirt(methodToken = c.env.tokens.objToString))
  emit(c, MCall(methodToken = c.env.tokens.concat2))
  emit(c, MLdStr(token = c.env.internString(" out of range for buffer of length ")))
  emit(c, MCall(methodToken = c.env.tokens.concat2))
  emit(c, MLdloc(slot = store))
  emit(c, MListOp(op = LoGetCount, elemTy = el))
  emit(c, MBox(typeToken = c.env.tokens.boxInt))
  emit(c, MCallvirt(methodToken = c.env.tokens.objToString))
  emit(c, MCall(methodToken = c.env.tokens.concat2))
  emit(c, MNewobj(ctorToken = c.env.tokens.exceptionCtor))
  emit(c, MThrow)
  emit(c, MLabel(id = okL))
  c.dead[0] = false
}

/// `b[i]` of a buffer: the element of the storage at the checked index.
func lowerBufferIndex(c: in LCtx, e: in TExpr, recv: in TExpr, idx: in TExpr): Unit {
  val el = match bufferElemTy(c.env, recv.ty) {
    case Some(el) -> el
    case None -> {
      fail(c, "an index of " + showTy(c, recv.ty))
      return
    }
  }
  match idx.ty {
    case TPrim(TPInt) -> ()
    case _ -> {
      fail(c, "a buffer index of type " + showTy(c, idx.ty))
      return
    }
  }
  match msilTyOf(c.env, e.ty) {
    case Some(t) -> if t != el { fail(c, "a buffer element read whose type is not the buffer's"); return }
    case None -> {
      fail(c, "a buffer element read of type " + showTy(c, e.ty))
      return
    }
  }
  val store = newLocal(c, MConcreteList(elemTy = el))
  val ix = newLocal(c, MInt)
  lowerExpr(c, recv)
  emitBufferStorage(c, el)
  emit(c, MStloc(slot = store))
  lowerExprAhead(c, idx, 0)
  emit(c, MStloc(slot = ix))
  emitBufferIndexCheck(c, el, store, ix)
  emit(c, MLdloc(slot = store))
  emit(c, MLdloc(slot = ix))
  emit(c, MListOp(op = LoGetItem, elemTy = el))
}

/// `b[i] = v` and `b[i] op= v`: the handle, the index and the operand are evaluated first, then the handle takes a private storage if it
/// is shared, then the index is checked and the element written.
func lowerBufferWrite(c: in LCtx, recv: in TExpr, idx: in TExpr, op: in AssignKind, value: in TExpr): Unit {
  val el = match bufferElemTy(c.env, recv.ty) {
    case Some(el) -> el
    case None -> {
      fail(c, "an assignment to an index of " + showTy(c, recv.ty))
      return
    }
  }
  match idx.ty {
    case TPrim(TPInt) -> ()
    case _ -> {
      fail(c, "a buffer index of type " + showTy(c, idx.ty))
      return
    }
  }
  val iop = match op {
    case AkSet -> IoAdd
    case AkAdd -> IoAdd
    case AkSub -> IoSub
    case AkMul -> IoMul
    case AkDiv -> IoDiv
    case _ -> IoMod
  }
  var k = TPInt
  match op {
    case AkSet -> ()
    case _ -> {
      k = match primOf(c, value.ty, "a compound assignment") { case Some(k) -> k; case None -> return }
      if k == TPBool or k == TPChar or (k == TPString and op != AkAdd) {
        fail(c, "a compound assignment on " + showTy(c, value.ty))
        return
      }
    }
  }
  val handle = newLocal(c, MConcreteList(elemTy = MConcreteList(elemTy = el)))
  val store = newLocal(c, MConcreteList(elemTy = el))
  val ix = newLocal(c, MInt)
  val v = newLocal(c, el)
  lowerExpr(c, recv)
  emit(c, MStloc(slot = handle))
  lowerExprAhead(c, idx, 0)
  emit(c, MStloc(slot = ix))
  lowerElem(c, el, value, 0)
  emit(c, MStloc(slot = v))
  emitBufferUnique(c, recv.ty, el, handle)
  emit(c, MLdloc(slot = handle))
  emitBufferStorage(c, el)
  emit(c, MStloc(slot = store))
  emitBufferIndexCheck(c, el, store, ix)
  emit(c, MLdloc(slot = store))
  emit(c, MLdloc(slot = ix))
  match op {
    case AkSet -> emit(c, MLdloc(slot = v))
    case _ -> {
      emit(c, MLdloc(slot = store))
      emit(c, MLdloc(slot = ix))
      emit(c, MListOp(op = LoGetItem, elemTy = el))
      emit(c, MLdloc(slot = v))
      match k {
        case TPString -> emit(c, MCall(methodToken = c.env.tokens.concat2))
        case _ -> lowerArith(c, k, iop)
      }
    }
  }
  emit(c, MListOp(op = LoSetItem, elemTy = el))
}

/// Whether the place `e` is, or goes through, an element of a buffer: a write to it must make that buffer's storage private first.
func throughBuffer(e: in TExpr): Bool {
  match e.kind {
    case XIndex(recv, _, how) -> match how { case IkBuffer -> true; case _ -> throughBuffer(recv) }
    case XField(recv, _) -> throughBuffer(recv)
    case _ -> false
  }
}

/// The zero value of the type `ty` on the stack, as `zeroExprFor` defines it: `0`, `0.0`, `false`, `'\0'`, an enum's first case, an array
/// of zeros, a record of zeros.  False (after a counted failure) for a type that has none the lowering knows.
func emitZeroOfTy(c: in LCtx, ty: in Ty): Bool {
  match ty {
    case TArray(_, _) -> {
      lowerZeroValue(c, ty)
      return true
    }
    case TNamed(sym, args) -> if not isEnumSym(c.env, sym.id) {
      if args.count > 0 {
        return false
      }
      // A distinct type of a scalar is its underlying zero wrapped through its `from` (D1430).
      match distinctOfTy(c, ty) {
        case Some(d) -> {
          val zero: Ty = match distinctPrimKind(d) { case Some(k) -> TPrim(kind = k); case None -> return false }
          if not emitZeroOfTy(c, zero) {
            return false
          }
          emit(c, MCall(methodToken = d.fromTok))
          return true
        }
        case None -> ()
      }
      match recordById(c.env, sym.id) {
        case Some(r) -> {
          val tys = match mapGet(c.env.recordFieldTys, sym.id) { case Some(t) -> t; case None -> return false }
          if tys.count != r.fields.count {
            return false
          }
          for t in tys {
            if not emitZeroOfTy(c, t) {
              return false
            }
          }
          emit(c, MNewobj(ctorToken = r.ctor))
          return true
        }
        case None -> ()
      }
    }
    case _ -> ()
  }
  val el = match msilTyOf(c.env, ty) { case Some(t) -> t; case None -> return false }
  match ty {
    case TPrim(_) -> ()
    case TNamed(_, _) -> ()
    case TExtern(_) -> ()
    case _ -> return false
  }
  match el {
    case MInt | MBool | MChar | MByte -> emit(c, MLdcI4(v = 0))
    case MLong -> emit(c, MLdcI8(v = 0))
    case MDouble -> emit(c, MLdcR8(v = 0.0))
    case MFloat -> emit(c, MLdcR4(v = 0.0))
    // A host struct (`TimeSpan`): the zero value, initialised in a scratch local (D1442).
    case MValueTypeRef(code, _) -> {
      val tmp = newLocalRaw(c, el)
      emit(c, MLdloca(slot = tmp))
      emit(c, MInitobj(typeToken = 0x01000000 + code / 4))
      emit(c, MLdloc(slot = tmp))
    }
    case _ -> return false
  }
  true
}

/// `XZeroValue` of `array[N, T]`: a list of `N` zeros, filled by a loop (`N` any length), the way the AST lowering fills it.  The loop's
/// operands are locals, so the evaluation stack is the one the expression had.
func lowerZeroValue(c: in LCtx, ty: in Ty): Unit {
  // The zero of a host value type (`TimeSpan`, `Guid`): a local initialised in place, as `default(T)` is (D1455).
  match msilTyOf(c.env, ty) {
    case Some(vt) -> match vt {
      case MValueTypeRef(code, _) -> {
        val slot = newLocal(c, vt)
        emit(c, MLdloca(slot = slot))
        emit(c, MInitobj(typeToken = 0x01000000 + code / 4))
        emit(c, MLdloc(slot = slot))
        return
      }
      case _ -> ()
    }
    case None -> ()
  }
  val n = match arrayLenIn(c, ty) {
    case Some(n) -> n
    case None -> {
      fail(c, "the zero value of " + showTy(c, ty))
      return
    }
  }
  val elTy = match ty { case TArray(_, t) -> t; case _ -> { fail(c, "the zero value of " + showTy(c, ty)); return } }
  val el = match listElemTy(c.env, ty) {
    case Some(el) -> el
    case None -> {
      fail(c, "the zero value of " + showTy(c, ty))
      return
    }
  }
  val lst = newLocal(c, MConcreteList(elemTy = el))
  val i = newLocal(c, MInt)
  val one = newLocal(c, el)
  val loopL = freshLabel(c)
  val doneL = freshLabel(c)
  emit(c, MListOp(op = LoCtor, elemTy = el))
  emit(c, MStloc(slot = lst))
  emit(c, MLdcI4(v = 0))
  emit(c, MStloc(slot = i))
  emit(c, MLabel(id = loopL))
  emit(c, MLdloc(slot = i))
  emit(c, MLdcI4(v = n))
  emit(c, MBrGe(label = doneL))
  if not emitZeroOfTy(c, elTy) {
    fail(c, "the zero value of an array of " + showTy(c, elTy))
    return
  }
  emit(c, MStloc(slot = one))
  emit(c, MLdloc(slot = lst))
  emit(c, MLdloc(slot = one))
  emit(c, MListOp(op = LoAdd, elemTy = el))
  emit(c, MLdloc(slot = i))
  emit(c, MLdcI4(v = 1))
  emit(c, MAdd)
  emit(c, MStloc(slot = i))
  emit(c, MBr(label = loopL))
  emit(c, MLabel(id = doneL))
  emit(c, MLdloc(slot = lst))
}

/// `map[k] op= v`: the map, the key and the value once (in that order, as the list form does), the entry read, combined with `v`,
/// and stored back with `set_Item`.  An absent key is the read's own failure, as `map[k]` is.
func lowerMapElemCompound(
  c: in LCtx, placeTy: in Ty, recv: in TExpr, idx: in TExpr, op: in AssignKind, value: in TExpr
): Unit {
  val kv = match mapTys(c.env, recv.ty) {
    case Some(kv) -> kv
    case None -> {
      fail(c, "a compound assignment to an element of " + showTy(c, recv.ty))
      return
    }
  }
  val mapTy = match msilTyOf(c.env, recv.ty) {
    case Some(t) -> t
    case None -> {
      fail(c, "a compound assignment to an element of " + showTy(c, recv.ty))
      return
    }
  }
  val k = match primOf(c, value.ty, "a compound assignment") { case Some(k) -> k; case None -> return }
  if k == TPBool or k == TPChar or (k == TPString and op != AkAdd) {
    fail(c, "a compound assignment on " + showTy(c, value.ty))
    return
  }
  val iop = match op {
    case AkAdd -> IoAdd
    case AkSub -> IoSub
    case AkMul -> IoMul
    case AkDiv -> IoDiv
    case _ -> IoMod
  }
  // A map with a tuple in a position holds `object` (`mapElemTys`, D1466): the value is read and combined as its own type and
  // boxed to be stored back.
  val elTy = match msilTyOf(c.env, value.ty) {
    case Some(t) -> if kv[1] == MObject { t } else { kv[1] }
    case None -> {
      fail(c, "a compound assignment of type " + showTy(c, value.ty))
      return
    }
  }
  val m = newLocal(c, mapTy)
  val key = newLocal(c, kv[0])
  val v = newLocal(c, elTy)
  lowerExpr(c, recv)
  emit(c, MStloc(slot = m))
  lowerElem(c, kv[0], idx, 0)
  emit(c, MStloc(slot = key))
  lowerElem(c, elTy, value, 0)
  emit(c, MStloc(slot = v))
  emit(c, MLdloc(slot = m))
  emit(c, MLdloc(slot = key))
  emit(c, MLdloc(slot = m))
  emit(c, MLdloc(slot = key))
  emit(c, MDictOp(op = DoGetItem, keyTy = kv[0], valTy = kv[1]))
  if kv[1] == MObject and elTy != MObject {
    emitUnboxFromErased(c, elTy)
  }
  emit(c, MLdloc(slot = v))
  match k {
    case TPString -> emit(c, MCall(methodToken = c.env.tokens.concat2))
    case _ -> lowerArith(c, k, iop)
  }
  guardRefinedResult(c, placeTy, Some(value = "element"))
  if kv[1] == MObject and elTy != MObject {
    emitBoxForErased(c, elTy)
  }
  emit(c, MDictOp(op = DoSetItem, keyTy = kv[0], valTy = kv[1]))
}

/// `list[i] op= v` and `array[i] op= v`: the receiver and the index once, the element read, combined with `v` as a local of the same
/// type is, and stored back.  A scalar element: `+` also concatenates `String`s.
func lowerElemCompound(
  c: in LCtx,
  placeTy: in Ty,
  recv: in TExpr,
  idx: in TExpr,
  how: in IndexKind,
  op: in AssignKind,
  value: in TExpr,
): Unit {
  match how {
    case IkMap -> {
      lowerMapElemCompound(c, placeTy, recv, idx, op, value)
      return
    }
    case _ -> ()
  }
  val el = match listElemTy(c.env, recv.ty) {
    case Some(el) -> el
    case None -> {
      fail(c, "a compound assignment to an element of " + showTy(c, recv.ty))
      return
    }
  }
  val arrayLen: Option[Int] = match how {
    case IkList -> None
    case IkArray -> arrayLenIn(c, recv.ty)
    case _ -> {
      fail(c, "a compound assignment to an element")
      return
    }
  }
  match how {
    case IkArray -> if not isSome(arrayLen) {
      fail(c, "a compound assignment to an element of an array whose length the type does not fix")
      return
    }
    case _ -> ()
  }
  // An array index may be a `Byte` or a `Long` (checked at its own width, then narrowed); a list index is an `Int`.
  val wideIdx = match arrayLen {
    case Some(_) -> match arrayIndexWide(idx.ty) {
      case Some(w) -> w
      case None -> {
        fail(c, "a list index that is not an Int")
        return
      }
    }
    case None -> match idx.ty {
      case TPrim(TPInt) -> false
      case _ -> {
        fail(c, "a list index that is not an Int")
        return
      }
    }
  }
  val k = match primOf(c, value.ty, "a compound assignment") { case Some(k) -> k; case None -> return }
  if k == TPBool or k == TPChar or (k == TPString and op != AkAdd) {
    fail(c, "a compound assignment on " + showTy(c, value.ty))
    return
  }
  val iop = match op {
    case AkAdd -> IoAdd
    case AkSub -> IoSub
    case AkMul -> IoMul
    case AkDiv -> IoDiv
    case _ -> IoMod
  }
  val r = newLocal(c, MConcreteList(elemTy = el))
  val i = newLocal(c, MInt)
  lowerExpr(c, recv)
  emit(c, MStloc(slot = r))
  lowerExpr(c, idx)
  match arrayLen {
    case Some(n) -> emitArrayIndexCheckAs(c, n, wideIdx, isULongTy(idx.ty))
    case None -> ()
  }
  emit(c, MStloc(slot = i))
  // The right-hand side runs before the element is read (#7005): a write it makes to the same slot is seen by the read.
  val v = newLocal(c, el)
  lowerExpr(c, value)
  emit(c, MStloc(slot = v))
  emit(c, MLdloc(slot = r))
  emit(c, MLdloc(slot = i))
  emit(c, MLdloc(slot = r))
  emit(c, MLdloc(slot = i))
  emit(c, MListOp(op = LoGetItem, elemTy = el))
  emit(c, MLdloc(slot = v))
  match k {
    case TPString -> emit(c, MCall(methodToken = c.env.tokens.concat2))
    case _ -> lowerArith(c, k, iop)
  }
  // A range-typed element is checked after the operation, as the AST path's assert is: `element must be in <range>` (the checker's subject).
  guardRefinedResult(c, placeTy, Some(value = "element"))
  emit(c, MListOp(op = LoSetItem, elemTy = el))
}

/// `list[i] = v` and `map[k] = v`: `set_Item`, as the AST lowering's index assignment does.
func lowerIndexAssign(
  c: in LCtx,
  placeTy: in Ty,
  recv: in TExpr,
  idx: in TExpr,
  how: in IndexKind,
  op: in AssignKind,
  value: in TExpr,
): Unit {
  match how {
    case IkBuffer -> {
      lowerBufferWrite(c, recv, idx, op, value)
      return
    }
    case _ -> ()
  }
  match op {
    case AkSet -> ()
    case _ -> {
      lowerElemCompound(c, placeTy, recv, idx, how, op, value)
      return
    }
  }
  match how {
    case IkList -> {
      val el = match listElemTy(c.env, recv.ty) {
        case Some(el) -> el
        case None -> {
          fail(c, "an element assignment through " + showTy(c, recv.ty))
          return
        }
      }
      match idx.ty {
        case TPrim(TPInt) -> ()
        case _ -> {
          fail(c, "a list index that is not an Int")
          return
        }
      }
      lowerExpr(c, recv)
      lowerExprAhead(c, idx, 1)
      lowerElem(c, el, value, 2)
      emit(c, MListOp(op = LoSetItem, elemTy = el))
    }
    case IkArray -> {
      val el = match listElemTy(c.env, recv.ty) {
        case Some(el) -> el
        case None -> {
          fail(c, "an element assignment through " + showTy(c, recv.ty))
          return
        }
      }
      val n = match arrayLenIn(c, recv.ty) {
        case Some(n) -> n
        case None -> {
          fail(c, "an element assignment through an array whose length the type does not fix")
          return
        }
      }
      val wide = match arrayIndexWide(idx.ty) {
        case Some(w) -> w
        case None -> {
          fail(c, "an array index of type " + showTy(c, idx.ty))
          return
        }
      }
      lowerExpr(c, recv)
      lowerExprAhead(c, idx, 1)
      emitArrayIndexCheckAs(c, n, wide, isULongTy(idx.ty))
      lowerElem(c, el, value, 2)
      emit(c, MListOp(op = LoSetItem, elemTy = el))
    }
    case IkMap -> {
      val kv = match mapTys(c.env, recv.ty) {
        case Some(kv) -> kv
        case None -> {
          fail(c, "an element assignment through " + showTy(c, recv.ty))
          return
        }
      }
      lowerExpr(c, recv)
      lowerElem(c, kv[0], idx, 1)
      lowerElem(c, kv[1], value, 2)
      emit(c, MDictOp(op = DoSetItem, keyTy = kv[0], valTy = kv[1]))
    }
    case _ -> fail(c, "an element assignment of this kind")
  }
}

func lowerAssign(c: in LCtx, sp: in Span, place: in TPlace, op: in AssignKind, value: in TExpr): Unit {
  // A write through an element of a buffer (an array or a record inside it) would have to make the buffer's storage private first
  // (D226): the AST lowering keeps those.
  match place.kind {
    case PlIndex(recv, _, _) -> if throughBuffer(recv) and not makeBufferElementPrivate(c, recv) {
      fail(c, "a write through an element of a buffer")
      return
    }
    case PlField(recv, _) -> if throughBuffer(recv) { fail(c, "a write through an element of a buffer"); return }
    case _ -> ()
  }
  match place.kind {
    case PlLocal(id) -> {
      // A compound operand has the refined target's underlying type; the result is checked into the range below.
      match op {
        case AkSet -> requireSameTy(c, value.ty, place.ty, "an assignment")
        case _ -> requireSameTy(c, value.ty, withoutRefinement(place.ty), "an assignment")
      }
      match op {
        case AkSet -> {
          // A value checked into a range names the variable it is assigned to (the AST path's `<function> <variable> must be in ..`).
          match mapGet(c.localNames, id.id) {
            case Some(name) -> lowerExprChecked(c, value, name)
            case None -> lowerExpr(c, value)
          }
          if isDead(c) {
            return
          }
          storeLocal(c, id)
        }
        case _ -> {
          match derivedRecordLayout(c, place.ty) {
            case Some(layout) -> {
              requireSameTy(c, value.ty, place.ty, "a compound assignment")
              loadLocal(c, id)
              lowerExprAhead(c, value, 1)
              emitDerivedRecordArith(
                c,
                layout,
                match op { case AkAdd -> IoAdd; case AkSub -> IoSub; case AkMul -> IoMul; case AkDiv -> IoDiv; case _ -> IoMod }
              )
              storeLocal(c, id)
              return
            }
            case None -> ()
          }
          loadLocal(c, id)
          if not emitCompoundTail(c, place.ty, value, 1, op) {
            return
          }
          guardRefinedResult(
            c,
            place.ty,
            match mapGet(c.localNames, id.id) { case Some(n) -> Some(value = rangeOwnerOf(c) + " " + n); case None -> None }
          )
          storeLocal(c, id)
        }
      }
    }
    case PlField(recv, f) -> lowerFieldAssign(c, sp, place.ty, recv, f, op, value)
    case PlIndex(recv, idx, how) -> lowerIndexAssign(c, place.ty, recv, idx, how, op, value)
    case _ -> fail(c, "an assignment to a place that is not a local, a field or a list or map element")
  }
}

/// Tests the scalar pattern `pat` against the value in local `slot` (of MSIL type `t`), jumping to `onFail` when it does
/// not match; binds what it binds.
/// A case pattern on an instance of a generic union: the case test is `isinst` on the closed case class, and a field
/// the pattern does not ignore is read through the instantiation (`castclass`, `ldfld` on the closed TypeSpec).
func lowerGenericCasePattern(
  c: in LCtx,
  gc: in TirGenericCase,
  args: in List[TPat],
  slot: in Int,
  t: in MsilType,
  onFail: in Int,
): Unit {
  val targs = match instanceArgs(t, gc.owner) {
    case Some(a) -> a
    case None -> {
      fail(c, "a pattern on the case " + gc.className + " of a scrutinee that is not its union")
      return
    }
  }
  if args.count != gc.ctorParams.count {
    fail(c, "a case pattern with " + toString(args.count) + " fields of a case of " + toString(gc.ctorParams.count))
    return
  }
  val cls = genericClassName(gc, t)
  emit(c, MLdloc(slot = slot))
  emit(c, MIsinstGeneric(className = cls, typeArgs = targs))
  emit(c, MBrFalse(label = onFail))
  var i = 0
  for a in args {
    match a.kind {
      case TpWild -> ()
      case _ -> {
        val fty = substTypeVars(gc.ctorParams[i], targs)
        val fslot = newLocal(c, fty)
        emit(c, MLdloc(slot = slot))
        emit(c, MCastclassGeneric(className = cls, typeArgs = targs))
        emit(
          c,
          MLdfldGeneric(baseClassName = cls, typeArgs = targs, fieldName = gc.fieldNames[i], fieldMsilType = gc.ctorParams[i])
        )
        emit(c, MStloc(slot = fslot))
        lowerPatTest(c, a, fslot, fty, onFail)
      }
    }
    i = i + 1
  }
}

func lowerPatTest(c: in LCtx, pat: in TPat, slot: in Int, t: in MsilType, onFail: in Int): Unit {
  match pat.kind {
    case TpWild -> ()
    case TpBind(decl, inner) -> {
      match inner {
        case Some(ip) -> lowerPatTest(c, ip, slot, t, onFail)
        case None -> ()
      }
      match msilTyOf(c.env, decl.ty) {
        // The `Unit` payload of a generic case is stored as an `object`: the binding carries no value and has no slot (D1161).
        case Some(MVoid) -> if t == MObject {
          return
        } else {
          fail(c, "a binding whose type V is not the scrutinee's " + msilTypeKey(t))
          return
        }
        case Some(mt) -> if mt != t {
          fail(c, "a binding whose type " + msilTypeKey(mt) + " is not the scrutinee's " + msilTypeKey(t))
          return
        }
        case None -> {
          fail(c, "a binding of type " + showTy(c, decl.ty))
          return
        }
      }
      // The alternatives of an or-pattern bind the same locals: the second alternative stores into the slot the first declared.
      val ix = match mapGet(c.localIx, decl.id.id) {
        case Some(prev) -> {
          match mapGet(c.slotTys, decl.id.id) {
            case Some(st) -> if st != t { fail(c, "an or-pattern whose alternatives bind a local at different types"); return }
            case None -> ()
          }
          prev
        }
        case None -> declareLocal(c, decl.id, t)
      }
      emit(c, MLdloc(slot = slot))
      emit(c, MStloc(slot = ix))
    }
    case TpLit(lit) -> {
      emit(c, MLdloc(slot = slot))
      match lit {
        case TLInt(v) -> match t {
          case MInt -> emit(c, MLdcI4(v = v.toInt()))
          case MByte -> emit(c, MLdcI4(v = v.toInt()))
          case MLong -> emit(c, MLdcI8(v = v))
          case _ -> fail(c, "an integer pattern on " + renderTy(pat.ty))
        }
        case TLChar(cp) -> emit(c, MLdcI4(v = cp))
        case TLBool(b) -> emit(c, MLdcI4(v = if b { 1 } else { 0 }))
        case TLString(s) -> emit(c, MLdStr(token = c.env.internString(s)))
        case TLFloat(v) -> match t {
          case MDouble -> emit(c, MLdcR8(v = v))
          case MFloat -> emit(c, MLdcR4(v = v))
          case _ -> fail(c, "a float pattern on " + renderTy(pat.ty))
        }
        case _ -> fail(c, "a pattern literal")
      }
      match t {
        case MString -> {
          emit(c, MCall(methodToken = c.env.tokens.objectStaticEquals))
          emit(c, MBrFalse(label = onFail))
        }
        case _ -> emit(c, MBrNe(label = onFail))
      }
    }
    case TpRange(lo, hi, inclusive) -> {
      val isDouble = match t { case MDouble -> true; case _ -> false }
      val isFloat32 = match t { case MFloat -> true; case _ -> false }
      if isDouble or isFloat32 {
        // The AST path tests `x >= lo and x <= hi` (or `< hi`), which is false for a NaN: the ordered comparisons of
        // `emitFloatRangeBounds` send a NaN to the failure branch.
        match floatRangeEnd(lo) {
          case Some(l) -> match floatRangeEnd(hi) {
            case Some(h) -> emitFloatRangeBounds(
              c,
              slot,
              isFloat32,
              Some(value = l),
              Some(value = h),
              inclusive,
              onFail
            )
            case None -> fail(c, "a range pattern end")
          }
          case None -> fail(c, "a range pattern end")
        }
        return
      }
      val unsigned = isUnsignedTy(pat.ty)
      match t {
        case MInt -> ()
        case MLong -> ()
        case MChar -> ()
        case MByte -> ()
        case _ -> {
          fail(c, "a range pattern on " + renderTy(pat.ty))
          return
        }
      }
      // lo <= x; an unsigned subject compares with `clt.un` and `cgt.un` (a `UInt` or `ULong` is a signed slot, D1201).
      emit(c, MLdloc(slot = slot))
      pushRangeEnd(c, lo, t)
      if unsigned {
        emit(c, MClt_Un)
        emit(c, MBrTrue(label = onFail))
      } else {
        emit(c, MBrLt(label = onFail))
      }
      emit(c, MLdloc(slot = slot))
      pushRangeEnd(c, hi, t)
      if unsigned {
        if inclusive {
          emit(c, MCgt_Un)
          emit(c, MBrTrue(label = onFail))
        } else {
          emit(c, MClt_Un)
          emit(c, MBrFalse(label = onFail))
        }
      } else if inclusive {
        emit(c, MBrGt(label = onFail))
      } else {
        emit(c, MBrGe(label = onFail))
      }
    }
    case TpCtor(sym, args) -> {
      match enumOrdinal(c.env, sym.id) {
        case Some(ord) -> {
          if args.count != 0 {
            fail(c, "an enum case pattern with a payload")
            return
          }
          emit(c, MLdloc(slot = slot))
          emit(c, MLdcI4(v = ord))
          emit(c, MBrNe(label = onFail))
          return
        }
        case None -> ()
      }
      match env_genericCase(c.env, sym.id) {
        case Some(gc) -> {
          lowerGenericCasePattern(c, gc, args, slot, t, onFail)
          return
        }
        case None -> ()
      }
      val cs = match caseById(c.env, sym.id) {
        case Some(cs) -> cs
        case None -> {
          fail(c, "a pattern on the case " + keyOfSym(c, sym))
          return
        }
      }
      if msilTyOf(c.env, pat.ty) != Some(value = MClass(className = cs.unionClass)) {
        fail(c, "a pattern on the case " + keyOfSym(c, sym) + " of a generic union")
        return
      }
      if args.count != cs.fields.count {
        fail(c, "a case pattern with " + toString(args.count) + " fields of a case of " + toString(cs.fields.count))
        return
      }
      emit(c, MLdloc(slot = slot))
      emit(c, MIsinstByName(className = cs.className))
      emit(c, MBrFalse(label = onFail))
      var needs = false
      for a in args {
        match a.kind {
          case TpWild -> ()
          case _ -> {
            needs = true
          }
        }
      }
      if needs {
        val cslot = newLocal(c, MClass(className = cs.className))
        emit(c, MLdloc(slot = slot))
        emit(c, MCastclassByName(className = cs.className))
        emit(c, MStloc(slot = cslot))
        var i = 0
        for a in args {
          match a.kind {
            case TpWild -> ()
            case _ -> {
              val f = cs.fields[i]
              val fslot = newLocal(c, f.ty)
              emit(c, MLdloc(slot = cslot))
              emit(c, MLdfld(fieldToken = f.token))
              emit(c, MStloc(slot = fslot))
              lowerPatTest(c, a, fslot, f.ty, onFail)
            }
          }
          i = i + 1
        }
      }
    }
    case TpRecord(sym, fieldPats) -> {
      // A record of the build that has type parameters: each field read through the closed instance, as `lowerGenericRecordField` reads it (D1453).
      match c.env.externOf(sym.id) {
        case ExGenericRecord(g) -> {
          val targs = match genericRecordInstance(c, pat.ty, g, "a record pattern") { case Some(a) -> a; case None -> return }
          val head = if g.byName { g.className + "`" + toString(g.arity) } else { g.className }
          for fp in fieldPats {
            match fp.pat.kind {
              case TpWild -> ()
              case _ -> {
                if fp.field.index < 0 or fp.field.index >= g.fieldTys.count or g.fieldNames[fp.field.index] != fp.field.name {
                  fail(c, "a record pattern on a field the code generator does not know")
                  return
                }
                val want = substTypeVars(g.fieldTys[fp.field.index], targs)
                val fslot = newLocal(c, want)
                emit(c, MLdloc(slot = slot))
                emit(c, MCastclassGeneric(className = head, typeArgs = targs))
                emit(
                  c,
                  MLdfldGeneric(
                    baseClassName = head,
                    typeArgs = targs,
                    fieldName = fp.field.name,
                    fieldMsilType = g.fieldTys[fp.field.index]
                  )
                )
                emit(c, MStloc(slot = fslot))
                lowerPatTest(c, fp.pat, fslot, want, onFail)
              }
            }
          }
          return
        }
        case _ -> ()
      }
      val r = match recordOf(c, sym, "a record pattern") { case Some(r) -> r; case None -> return }
      for fp in fieldPats {
        match fp.pat.kind {
          case TpWild -> ()
          case _ -> {
            if fp.field.index < 0 or fp.field.index >= r.fields.count or r.fields[fp.field.index].name != fp.field.name {
              fail(c, "a record pattern on a field the code generator does not know")
              return
            }
            val f = r.fields[fp.field.index]
            val fslot = newLocal(c, f.ty)
            emit(c, MLdloc(slot = slot))
            emit(c, MLdfld(fieldToken = f.token))
            emit(c, MStloc(slot = fslot))
            lowerPatTest(c, fp.pat, fslot, f.ty, onFail)
          }
        }
      }
    }
    case TpTuple(elems) -> {
      val tys = match t {
        case MTuple(tys) -> tys
        case _ -> {
          fail(c, "a tuple pattern on " + showTy(c, pat.ty))
          return
        }
      }
      if tys.count != elems.count {
        fail(c, "a tuple pattern whose arity is not its type's")
        return
      }
      var i = 0
      for sub in elems {
        match sub.kind {
          case TpWild -> ()
          case _ -> {
            val fslot = newLocal(c, tys[i])
            emit(c, MLdloc(slot = slot))
            emit(c, MCastclass(typeToken = c.env.tokens.ilistCast))
            emit(c, MLdcI4(v = i))
            emit(c, MCallvirt(methodToken = c.env.tokens.ilistGetItem))
            emitUnboxFromErased(c, tys[i])
            emit(c, MStloc(slot = fslot))
            lowerPatTest(c, sub, fslot, tys[i], onFail)
          }
        }
        i = i + 1
      }
    }
    case TpOr(alts) -> {
      val okL = freshLabel(c)
      var i = 0
      while i < alts.count {
        val last = i == alts.count - 1
        val nextL = freshLabel(c)
        lowerPatTest(c, alts[i], slot, t, if last { onFail } else { nextL })
        if not last {
          emit(c, MBr(label = okL))
          emit(c, MLabel(id = nextL))
          c.dead[0] = false
        }
        i = i + 1
      }
      emit(c, MLabel(id = okL))
      c.dead[0] = false
    }
    // `@NAME`: the compile-time constant read as a literal (an inlined value) or a static field, compared as a literal pattern is.
    case TpConst(sym) -> match c.env.externOf(sym.id) {
      case ExGlobal(v, inl, tok, ty) -> {
        if ty != t {
          fail(c, "a constant pattern whose type is not the scrutinee's")
          return
        }
        emit(c, MLdloc(slot = slot))
        if inl {
          match t {
            case MInt -> emit(c, MLdcI4(v = v))
            case MChar -> emit(c, MLdcI4(v = v))
            case MBool -> emit(c, MLdcI4(v = v))
            case MByte -> emit(c, MLdcI4(v = v))
            case MLong -> emit(c, MLdcI8(v = v.toLong()))
            case _ -> {
              fail(c, "a constant pattern on " + renderTy(pat.ty))
              return
            }
          }
        } else {
          emit(c, MLdsfld(fieldToken = tok))
        }
        match t {
          case MString -> {
            emit(c, MCall(methodToken = c.env.tokens.objectStaticEquals))
            emit(c, MBrFalse(label = onFail))
          }
          case _ -> emit(c, MBrNe(label = onFail))
        }
      }
      case _ -> fail(c, "a constant pattern the code generator does not know: " + keyOfSym(c, sym))
    }
    // `p is T` on a scrutinee that is a `T` already always holds: the inner pattern tests the scrutinee itself (D1442).
    case TpTypeTest(inner, ty) -> match msilTyOf(c.env, ty) {
      case Some(tt) -> if tt == t {
        lowerPatTest(c, inner, slot, t, onFail)
      } else {
        // An interface value tested for the class that implements it: the test, then the inner pattern on the value
        // cast to that class.
        match (t, tt) {
          case (MClass(_), MClass(cls)) -> {
            emit(c, MLdloc(slot = slot))
            emit(c, MIsinstByName(className = cls))
            emit(c, MBrFalse(label = onFail))
            val narrowed = newLocal(c, tt)
            emit(c, MLdloc(slot = slot))
            emit(c, MCastclassByName(className = cls))
            emit(c, MStloc(slot = narrowed))
            lowerPatTest(c, inner, narrowed, tt, onFail)
          }
          case _ -> fail(c, "a type test of a scrutinee that is not of the tested type")
        }
      }
      case None -> fail(c, "a type test against " + showTy(c, ty))
    }
    case _ -> fail(c, "a pattern of this kind")
  }
}

/// Whether the pattern matches every value of its type, so a `let` can destructure with it and no failure branch is taken.
func irrefutable(p: in TPat): Bool {
  match p.kind {
    case TpWild -> true
    case TpBind(_, inner) -> match inner { case Some(ip) -> irrefutable(ip); case None -> true }
    case TpTuple(elems) -> {
      for x in elems {
        if not irrefutable(x) {
          return false
        }
      }
      true
    }
    case TpRecord(_, fields) -> {
      for f in fields {
        if not irrefutable(f.pat) {
          return false
        }
      }
      true
    }
    case _ -> false
  }
}

func hasBinding(p: in TPat): Bool {
  match p.kind {
    case TpBind(_, _) -> true
    case TpOr(alts) -> anyBinding(alts)
    case TpCtor(_, args) -> anyBinding(args)
    case TpTuple(elems) -> anyBinding(elems)
    case TpRecord(_, fields) -> {
      for f in fields {
        if hasBinding(f.pat) {
          return true
        }
      }
      false
    }
    case _ -> false
  }
}

func anyBinding(ps: in List[TPat]): Bool {
  for p in ps {
    if hasBinding(p) {
      return true
    }
  }
  false
}

/// The value of a floating range pattern's end: a floating literal, or an integer one written for a floating subject.
func floatRangeEnd(lit: in TLit): Option[Double] {
  match lit {
    case TLFloat(v) -> Some(value = v)
    case TLInt(v) -> Some(value = v.toDouble())
    case _ -> None
  }
}

func pushRangeEnd(c: in LCtx, lit: in TLit, t: in MsilType): Unit {
  match lit {
    case TLInt(v) -> match t { case MLong -> emit(c, MLdcI8(v = v)); case _ -> emit(c, MLdcI4(v = v.toInt())) }
    case TLChar(cp) -> emit(c, MLdcI4(v = cp))
    case _ -> fail(c, "a range pattern end")
  }
}

func lowerMatch(c: in LCtx, e: in TExpr, scrut: in TExpr, arms: in List[TArm]): Unit {
  val st = match exprMsil(c, scrut) { case Some(t) -> t; case None -> return }
  match st {
    case MVoid -> {
      fail(c, "a match on Unit")
      return
    }
    case _ -> ()
  }
  val slot = newLocal(c, st)
  lowerExpr(c, scrut)
  emit(c, MStloc(slot = slot))
  val endL = freshLabel(c)
  for arm in arms {
    if isDead(c) {
      break
    }
    val nextL = freshLabel(c)
    lowerPatTest(c, arm.pat, slot, st, nextL)
    match arm.guard {
      case Some(g) -> {
        lowerExpr(c, g)
        emit(c, MBrFalse(label = nextL))
      }
      case None -> ()
    }
    lowerExpr(c, arm.body)
    if hasValue(e.ty) and not isNever(arm.body.ty) {
      if not hasValue(arm.body.ty) {
        fail(c, "a match arm without a value")
      }
    }
    if not isDead(c) {
      emit(c, MBr(label = endL))
    }
    emit(c, MLabel(id = nextL))
  }
  // No arm matched: an exhaustive match cannot get here, but the instruction stream must not fall through.
  if not isDead(c) {
    emitPanicMessage(c, "match failed")
  }
  emit(c, MLabel(id = endL))
}

func lowerForRange(
  c: in LCtx,
  label: in Option[String],
  pat: in TPat,
  lo: in TExpr,
  hi: in TExpr,
  inclusive: in Bool,
  body: in TExpr,
): Unit {
  val ty = match exprMsil(c, lo) { case Some(t) -> t; case None -> return }
  // The checker gives a `for` over a range of `UInt` or `ULong` no type (I0002), so none reaches here.
  if isUnsignedTy(lo.ty) {
    fail(c, "a for loop over a range of " + renderTy(lo.ty))
    return
  }
  match ty {
    case MInt -> ()
    case MLong -> ()
    case _ -> {
      fail(c, "a for loop over a range of " + renderTy(lo.ty))
      return
    }
  }
  if not tyEq(lo.ty, hi.ty) {
    fail(c, "a range whose ends differ in type")
    return
  }
  val counter = newLocal(c, ty)
  val bound = newLocal(c, ty)
  lowerExpr(c, lo)
  emit(c, MStloc(slot = counter))
  lowerExpr(c, hi)
  emit(c, MStloc(slot = bound))
  val head = freshLabel(c)
  val cont = freshLabel(c)
  val done = freshLabel(c)
  c.loops.add(
    LoopLabels(
      label = label,
      breakLabel = done,
      continueLabel = cont,
      tryDepth = c.tryDepth[0],
      finallyDepth = c.inFinally[0]
    )
  )
  emitBackLabel(c, head)
  emit(c, MLdloc(slot = counter))
  emit(c, MLdloc(slot = bound))
  if inclusive {
    emit(c, MBrGt(label = done))
  } else {
    emit(c, MBrGe(label = done))
  }
  match pat.kind {
    case TpWild -> ()
    case TpBind(decl, None) -> {
      val ix = declareLocal(c, decl.id, ty)
      emit(c, MLdloc(slot = counter))
      emit(c, MStloc(slot = ix))
    }
    case _ -> fail(c, "a for loop pattern")
  }
  lowerExpr(c, body)
  popValue(c, body.ty)
  // `continue` lands on the increment.
  c.targets.add(cont, true)
  emit(c, MLabel(id = cont))
  if inclusive {
    // `i == bound` ends an inclusive loop before the increment, so `bound == MaxValue` does not wrap around.
    emit(c, MLdloc(slot = counter))
    emit(c, MLdloc(slot = bound))
    emit(c, MBrEq(label = done))
  }
  emit(c, MLdloc(slot = counter))
  match ty {
    case MLong -> emit(c, MLdcI8(v = 1i64))
    case _ -> emit(c, MLdcI4(v = 1))
  }
  emit(c, MAdd)
  emit(c, MStloc(slot = counter))
  emit(c, MBr(label = head))
  target(c, head)
  c.dead[0] = true
  emit(c, MLabel(id = done))
  c.loops.removeAt(c.loops.count - 1)
}

/// A jump to `label` of a loop entered at region depth `loopDepth`: `leave` out of a deeper protected region, else `br`.
func emitJump(c: in LCtx, label: in Int, loopDepth: in Int): Unit {
  if c.aw.count > 0 and c.aw[0].pend.count > 0 {
    val ps = c.aw[0].pend
    val p = ps[ps.count - 1]
    if p.depth >= loopDepth {
      var ix = -1
      var k = 0
      while k < p.exits.count {
        if p.exits[k].label == label and p.exits[k].depth == loopDepth {
          ix = k
        }
        k = k + 1
      }
      if ix < 0 {
        p.exits.add(PendExit(label = label, depth = loopDepth))
        ix = p.exits.count - 1
      }
      leaveToPending(c, p, 3 + ix)
      return
    }
  }
  if c.tryDepth[0] > loopDepth {
    emit(c, MLeave(label = label))
  } else {
    emit(c, MBr(label = label))
  }
}

/// Leaves a `defer` region to its deferred block, which then continues the way out `kind` names.
func leaveToPending(c: in LCtx, p: in PendRegion, kind: in Int): Unit {
  emit(c, MLdcI4(v = kind))
  emit(c, MStloc(slot = p.kindLocal))
  target(c, p.runLabel)
  emit(c, MLeave(label = p.runLabel))
}

/// A `return` whose value (if any) is stashed in `retSlot`: through the innermost `defer` region that awaits, else to the
/// function's epilogue.
func leaveToEpilogue(c: in LCtx): Unit {
  if c.aw.count > 0 and c.aw[0].pend.count > 0 {
    val ps = c.aw[0].pend
    ps[ps.count - 1].returned[0] = true
    leaveToPending(c, ps[ps.count - 1], 2)
    return
  }
  if c.epilogue[0] < 0 {
    c.epilogue[0] = freshLabel(c)
  }
  emit(c, MLeave(label = c.epilogue[0]))
}

/// Places a handler's first label: control enters it from the CLR's unwinder, whatever precedes it.
func beginHandler(c: in LCtx, label: in Int): Unit {
  emit(c, MLabel(id = label))
  c.dead[0] = false
}

func leaveTo(c: in LCtx, label: in Int): Unit {
  if not isDead(c) {
    emit(c, MLeave(label = label))
  }
}

/// `finally` handler [start, end) over the try region starting at `tryStart`.
func enterHandler(c: in LCtx): Unit {
  if c.aw.count > 0 {
    c.aw[0].handlers[0] = c.aw[0].handlers[0] + 1
  }
}

func exitHandler(c: in LCtx): Unit {
  if c.aw.count > 0 {
    c.aw[0].handlers[0] = c.aw[0].handlers[0] - 1
  }
}

func lowerFinallyHandler(c: in LCtx, tryStart: in Int, fb: in TExpr, mark: in Int): Unit {
  val finStart = freshLabel(c)
  val finEnd = freshLabel(c)
  beginHandler(c, finStart)
  // A region that suspends is left by the suspending `leave` too, with the state at the await's index: the handler runs
  // only while the state is negative, that is, when the function finishes or unwinds (D1088).
  var skip = -1
  if regionHasAwait(c, mark) {
    skip = freshLabel(c)
    emit(c, MLdarg(slot = 0))
    emit(c, MLdfldByName(ownerFqn = c.aw[0].env.smFqn, fieldName = stateFieldOf(c)))
    emit(c, MLdcI4(v = 0))
    emit(c, MClt)
    emit(c, MBrFalse(label = skip))
  }
  enterHandler(c)
  c.inFinally[0] = c.inFinally[0] + 1
  lowerExpr(c, fb)
  c.inFinally[0] = c.inFinally[0] - 1
  exitHandler(c)
  popValue(c, fb.ty)
  if skip >= 0 {
    target(c, skip)
    emit(c, MLabel(id = skip))
    c.dead[0] = false
  }
  emit(c, MEndfinally)
  c.dead[0] = true
  emit(c, MLabel(id = finEnd))
  emit(
    c,
    MEHClause(
      flags = 2,
      tryStart = tryStart,
      tryEnd = finStart,
      handlerStart = finStart,
      handlerEnd = finEnd,
      catchToken = 0
    )
  )
}

/// The index of the next suspension: the first one a protected region entered now contains (-1 outside a state machine).
func regionMark(c: in LCtx): Int {
  if c.aw.count == 0 {
    -1
  } else {
    c.aw[0].resumeLabels.count
  }
}

func regionHasAwait(c: in LCtx, mark: in Int): Bool {
  mark >= 0 and c.aw[0].resumeLabels.count > mark
}

/// Closes a protected region whose body has been lowered.  The CLR forbids a branch into a protected region anywhere but
/// its first instruction, so when the body suspends, the region's first instruction becomes a switch on the state that
/// sends each of its suspensions to its resume label (a nested region's entry for a nested one), and the state switch at
/// the top of MoveNext is redirected to the region's entry.  A running state machine has a negative state, which
/// `state - mark` turns into a huge unsigned value that falls through the switch (D1088).
func closeRegion(c: in LCtx, mark: in Int, bodyAt: in Int, tryStart: in Int): Unit {
  if not regionHasAwait(c, mark) {
    return
  }
  val a = c.aw[0]
  val targets: List[Int] = newList()
  var k = mark
  while k < a.resumeLabels.count {
    targets.add(a.dispatch[k])
    a.dispatch[k] = tryStart
    k = k + 1
  }
  target(c, tryStart)
  val sw: List[MInsn] = newList()
  sw.add(MLdarg(slot = 0))
  sw.add(MLdfldByName(ownerFqn = a.env.smFqn, fieldName = stateFieldOf(c)))
  sw.add(MLdcI4(v = mark))
  sw.add(MSub)
  sw.add(MSwitch(labels = targets))
  val tail: List[MInsn] = newList()
  var i = bodyAt
  while i < c.insns.count {
    tail.add(c.insns[i])
    i = i + 1
  }
  while c.insns.count > bodyAt {
    c.insns.removeAt(c.insns.count - 1)
  }
  for ins in sw {
    c.insns.add(ins)
  }
  for ins in tail {
    c.insns.add(ins)
  }
}

func lowerTry(c: in LCtx, body: in TExpr, catches: in List[TCatch], fin: in Option[TExpr]): Unit {
  if c.pending[0] > 0 {
    fail(c, "a try while operands are on the evaluation stack")
    return
  }
  val hasFin = match fin { case Some(_) -> true; case None -> false }
  if catches.count == 0 and not hasFin {
    lowerExpr(c, body)
    popValue(c, body.ty)
    return
  }
  val tryStart = freshLabel(c)
  val after = freshLabel(c)
  val tryEnd = freshLabel(c)
  emit(c, MLabel(id = tryStart))
  val mark = regionMark(c)
  val bodyAt = c.insns.count
  c.tryDepth[0] = c.tryDepth[0] + 1
  lowerExpr(c, body)
  popValue(c, body.ty)
  c.tryDepth[0] = c.tryDepth[0] - 1
  closeRegion(c, mark, bodyAt, tryStart)
  leaveTo(c, after)
  emit(c, MLabel(id = tryEnd))
  for k in catches {
    val hStart = freshLabel(c)
    val hEnd = freshLabel(c)
    beginHandler(c, hStart)
    match k.binding {
      case Some(d) -> {
        val ix = declareLocal(c, d.id, MObject)
        emit(c, MStloc(slot = ix))
      }
      case None -> emit(c, MPop)
    }
    c.tryDepth[0] = c.tryDepth[0] + 1
    enterHandler(c)
    lowerExpr(c, k.body)
    exitHandler(c)
    popValue(c, k.body.ty)
    c.tryDepth[0] = c.tryDepth[0] - 1
    leaveTo(c, after)
    emit(c, MLabel(id = hEnd))
    emit(
      c,
      MEHClause(
        flags = 0,
        tryStart = tryStart,
        tryEnd = tryEnd,
        handlerStart = hStart,
        handlerEnd = hEnd,
        catchToken = c.env.tokens.exceptionType
      )
    )
  }
  match fin {
    case Some(fb) -> lowerFinallyHandler(c, tryStart, fb, mark)
    case None -> ()
  }
  emit(c, MLabel(id = after))
}

/// The statements of a block from `start`, then its tail.  A `defer` makes the rest of the block (and the tail) the body
/// of a `try` whose `finally` is the deferred block, so it runs last-in first-out on every way out of the block.
func lowerBlockFrom(c: in LCtx, stmts: in List[TStmt], start: in Int, tail: in Option[TExpr]): Unit {
  var i = start
  while i < stmts.count {
    match stmts[i].kind {
      case TsDefer(db) -> {
        if not isDead(c) and c.failures.count == 0 {
          lowerDefer(c, stmts, i, db, tail)
        }
        return
      }
      case _ -> lowerStmt(c, stmts[i])
    }
    i = i + 1
  }
  match tail {
    case Some(t) -> if not isDead(c) { lowerExpr(c, t) }
    case None -> ()
  }
}

func noteAwait(found: in List[Bool], e: in TExpr): TExpr {
  match e.kind {
    case XAwait(_) -> found.add(true)
    case _ -> ()
  }
  e
}

/// Whether `e` contains an `await`.
func exprHasAwait(e: in TExpr): Bool {
  val found: List[Bool] = newList()
  val w = newWalker({ x: TExpr -> None }, { x: TExpr -> noteAwait(found, x) })
  val r = walkExpr(w, e)
  found.count > 0
}

/// A `defer` whose block awaits inside an async function (D1089): see `PendRegion`.
func lowerPendingDefer(
  c: in LCtx,
  stmts: in List[TStmt],
  at: in Int,
  db: in TExpr,
  tail: in Option[TExpr],
  resultSlot: in Int,
): Unit {
  val a = c.aw[0]
  val kind = newLocal(c, MInt)
  val exSlot = newLocal(c, MObject)
  emit(c, MLdcI4(v = 0))
  emit(c, MStloc(slot = kind))
  val tryStart = freshLabel(c)
  val tryEnd = freshLabel(c)
  val runD = freshLabel(c)
  val region = PendRegion(
    runLabel = runD,
    kindLocal = kind,
    depth = c.tryDepth[0],
    exits = newList(),
    returned = [false]
  )
  emit(c, MLabel(id = tryStart))
  val mark = regionMark(c)
  val bodyAt = c.insns.count
  a.pend.add(region)
  c.tryDepth[0] = c.tryDepth[0] + 1
  lowerBlockFrom(c, stmts, at + 1, tail)
  if resultSlot >= 0 and not isDead(c) {
    emit(c, MStloc(slot = resultSlot))
  }
  c.tryDepth[0] = c.tryDepth[0] - 1
  a.pend.removeAt(a.pend.count - 1)
  closeRegion(c, mark, bodyAt, tryStart)
  if not isDead(c) {
    target(c, runD)
    emit(c, MLeave(label = runD))
  }
  emit(c, MLabel(id = tryEnd))
  val hStart = freshLabel(c)
  val hEnd = freshLabel(c)
  beginHandler(c, hStart)
  emit(c, MStloc(slot = exSlot))
  leaveToPending(c, region, 1)
  emit(c, MLabel(id = hEnd))
  emit(
    c,
    MEHClause(
      flags = 0,
      tryStart = tryStart,
      tryEnd = tryEnd,
      handlerStart = hStart,
      handlerEnd = hEnd,
      catchToken = c.env.tokens.exceptionType
    )
  )
  target(c, runD)
  emit(c, MLabel(id = runD))
  c.dead[0] = false
  c.inFinally[0] = c.inFinally[0] + 1
  lowerExpr(c, db)
  c.inFinally[0] = c.inFinally[0] - 1
  popValue(c, db.ty)
  // Continue the way the region was left.
  val notEx = freshLabel(c)
  emit(c, MLdloc(slot = kind))
  emit(c, MLdcI4(v = 1))
  emit(c, MBrNe(label = notEx))
  emit(c, MLdloc(slot = exSlot))
  emit(c, MThrow)
  emit(c, MLabel(id = notEx))
  c.dead[0] = false
  if region.returned[0] {
    val notRet = freshLabel(c)
    emit(c, MLdloc(slot = kind))
    emit(c, MLdcI4(v = 2))
    emit(c, MBrNe(label = notRet))
    leaveToEpilogue(c)
    emit(c, MLabel(id = notRet))
    c.dead[0] = false
  }
  var k = 0
  while k < region.exits.count {
    val skip = freshLabel(c)
    emit(c, MLdloc(slot = kind))
    emit(c, MLdcI4(v = 3 + k))
    emit(c, MBrNe(label = skip))
    emitJump(c, region.exits[k].label, region.exits[k].depth)
    emit(c, MLabel(id = skip))
    c.dead[0] = false
    k = k + 1
  }
  if resultSlot >= 0 {
    emit(c, MLdloc(slot = resultSlot))
  }
}

func lowerDefer(c: in LCtx, stmts: in List[TStmt], at: in Int, db: in TExpr, tail: in Option[TExpr]): Unit {
  if c.pending[0] > 0 {
    fail(c, "a defer while operands are on the evaluation stack")
    return
  }
  var resultSlot = -1
  match tail {
    case Some(t) -> if hasValue(t.ty) {
      match exprMsil(c, t) {
        case Some(mt) -> {
          resultSlot = newLocal(c, mt)
        }
        case None -> return
      }
    }
    case None -> ()
  }
  if c.aw.count > 0 and not isGenSm(c) and exprHasAwait(db) {
    lowerPendingDefer(c, stmts, at, db, tail, resultSlot)
    return
  }
  val tryStart = freshLabel(c)
  val after = freshLabel(c)
  val tryEnd = freshLabel(c)
  emit(c, MLabel(id = tryStart))
  val mark = regionMark(c)
  val bodyAt = c.insns.count
  c.tryDepth[0] = c.tryDepth[0] + 1
  lowerBlockFrom(c, stmts, at + 1, tail)
  if resultSlot >= 0 and not isDead(c) {
    emit(c, MStloc(slot = resultSlot))
  }
  c.tryDepth[0] = c.tryDepth[0] - 1
  closeRegion(c, mark, bodyAt, tryStart)
  leaveTo(c, after)
  emit(c, MLabel(id = tryEnd))
  lowerFinallyHandler(c, tryStart, db, mark)
  emit(c, MLabel(id = after))
  if resultSlot >= 0 and not isDead(c) {
    emit(c, MLdloc(slot = resultSlot))
  }
}

func findLoop(c: in LCtx, label: in Option[String]): Option[LoopLabels] {
  if c.loops.count == 0 {
    return None
  }
  match label {
    case None -> Some(value = c.loops[c.loops.count - 1])
    case Some(name) -> {
      var i = c.loops.count - 1
      while i >= 0 {
        match c.loops[i].label {
          case Some(l) -> if l == name { return Some(value = c.loops[i]) }
          case None -> ()
        }
        i = i - 1
      }
      None
    }
  }
}

func lowerStmt(c: in LCtx, s: in TStmt): Unit {
  if isDead(c) or c.failures.count > 0 {
    return
  }
  match s.kind {
    case TsLet(pat, init) -> {
      match pat.kind {
        case TpWild -> {
          lowerExpr(c, init)
          // An initializer every path of which leaves (`return`, `throw`) has no value to pop.
          if isDead(c) {
            return
          }
          popValue(c, init.ty)
        }
        case TpBind(decl, None) -> {
          val mt = match msilTyOf(c.env, decl.ty) {
            case Some(t) -> t
            case None -> {
              fail(c, "a local of type " + showTy(c, decl.ty))
              return
            }
          }
          match mt {
            // A `Unit` binding holds no value: the initializer runs for its effects and a read of the name is nothing.
            case MVoid -> {
              requireSameTy(c, init.ty, decl.ty, "a let initializer")
              lowerExpr(c, init)
              c.slotTys.add(decl.id.id, MVoid)
              return
            }
            case _ -> ()
          }
          requireSameTy(c, init.ty, decl.ty, "a let initializer")
          lowerExprChecked(c, init, decl.name)
          // Every path of the initializer leaves (a trailing `if` or `match` whose arms all `return`, bound by the contracts
          // pass): there is no value to store, and a store on an empty stack is an invalid program.
          if isDead(c) {
            return
          }
          val ix = declareLocal(c, decl.id, mt)
          emit(c, MStloc(slot = ix))
        }
        case _ -> {
          // An irrefutable tuple or record pattern: the initializer into a local, then the pattern's bindings.
          val certain = irrefutable(pat)
          val mt = match msilTyOf(c.env, init.ty) {
            case Some(t) -> t
            case None -> {
              fail(c, "a destructuring let of type " + showTy(c, init.ty))
              return
            }
          }
          val tmp = newLocal(c, mt)
          lowerExpr(c, init)
          if isDead(c) {
            return
          }
          emit(c, MStloc(slot = tmp))
          if certain {
            // `irrefutable` guarantees no sub-pattern branches to this label, so it is never placed.
            lowerPatTest(c, pat, tmp, mt, freshLabel(c))
          } else {
            // The checker admits only a pattern that cannot fail here (a constructor of a union with one case): the test the lowering
            // makes for the case still branches somewhere, to a failure that is never taken.
            val failL = freshLabel(c)
            val okL = freshLabel(c)
            lowerPatTest(c, pat, tmp, mt, failL)
            if isDead(c) {
              return
            }
            emit(c, MBr(label = okL))
            emit(c, MLabel(id = failL))
            c.dead[0] = false
            emit(c, MLdStr(token = c.env.internString("a destructuring let did not match its pattern")))
            emit(c, MNewobj(ctorToken = c.env.tokens.exceptionCtor))
            emit(c, MThrow)
            emit(c, MLabel(id = okL))
            c.dead[0] = false
          }
        }
      }
    }
    case TsVar(decl, init) -> {
      val mt = match msilTyOf(c.env, decl.ty) {
        case Some(t) -> t
        case None -> {
          fail(c, "a local of type " + showTy(c, decl.ty))
          return
        }
      }
      match mt {
        // A `Unit` `var` (the builder declares one for a `try` or `match` that yields `Unit`) holds no value: the initializer runs for
        // its effects, a read of the name is nothing and an assignment stores nothing.
        case MVoid -> {
          match init {
            case Some(i) -> {
              requireSameTy(c, i.ty, decl.ty, "a var initializer")
              lowerExpr(c, i)
            }
            case None -> ()
          }
          c.slotTys.add(decl.id.id, MVoid)
          return
        }
        case _ -> ()
      }
      match init {
        case Some(i) -> {
          requireSameTy(c, i.ty, decl.ty, "a var initializer")
          lowerExprChecked(c, i, decl.name)
          if isDead(c) {
            return
          }
          val ix = declareVar(c, decl.id, mt)
          storeDeclared(c, decl.id, ix)
        }
        // The locals are zero-initialised (`.locals init`): a `var` the builder declares for a `try` that yields a value.
        case None -> {
          val ix = declareVar(c, decl.id, mt)
          match mapGet(c.lam.cells, decl.id.id) {
            case Some(cls) -> {
              emitClosureNew(c, cls)
              emit(c, MStloc(slot = ix))
            }
            case None -> ()
          }
        }
      }
    }
    case TsExpr(x) -> {
      lowerExpr(c, x)
      if isDead(c) {
        return
      }
      popValue(c, x.ty)
    }
    case TsReturn(v) -> {
      if c.pending[0] > 0 {
        fail(c, "a return while operands are on the evaluation stack")
        return
      }
      if c.inFinally[0] > 0 {
        fail(c, "a return out of a finally or defer body")
        return
      }
      val inRegion = c.tryDepth[0] > 0
      // `return match n { ... every arm returns ... }`, the body `@derive(Hash)` writes for a union, has type `Never`: it ends the path and
      // returns nothing itself (D1454).
      match v {
        case Some(x) -> if isNever(x.ty) { lowerExpr(c, x); if not isDead(c) { emit(c, MLdNull); emit(c, MThrow) }; return }
        case None -> ()
      }
      match v {
        case Some(x) -> {
          requireSameTyOrLiteral(c, x, c.retTirTy, "a return value")
          lowerExprChecked(c, x, "result")
        }
        case None -> ()
      }
      if inRegion {
        // A `ret` inside a protected region is invalid IL: stash the value and `leave` to the epilogue.
        if c.retTy != MVoid {
          if c.retSlot[0] < 0 {
            c.retSlot[0] = newLocal(c, c.retTy)
          }
          emit(c, MStloc(slot = c.retSlot[0]))
        }
        leaveToEpilogue(c)
      } else {
        emitRet(c)
      }
    }
    case TsBreak(label) -> match findLoop(c, label) {
      case Some(l) -> if c.inFinally[0] > l.finallyDepth {
        fail(c, "a break out of a finally or defer body")
      } else {
        emitJump(c, l.breakLabel, l.tryDepth)
      }
      case None -> fail(c, "a break outside a loop")
    }
    case TsContinue(label) -> match findLoop(c, label) {
      case Some(l) -> if c.inFinally[0] > l.finallyDepth {
        fail(c, "a continue out of a finally or defer body")
      } else {
        emitJump(c, l.continueLabel, l.tryDepth)
      }
      case None -> fail(c, "a continue outside a loop")
    }
    case TsWhile(label, cond, body) -> {
      val head = freshLabel(c)
      val done = freshLabel(c)
      c.loops.add(
        LoopLabels(
          label = label,
          breakLabel = done,
          continueLabel = head,
          tryDepth = c.tryDepth[0],
          finallyDepth = c.inFinally[0]
        )
      )
      emitBackLabel(c, head)
      c.targets.add(head, true)
      val alwaysTrue = match cond.kind { case XLit(TLBool(b)) -> b; case _ -> false }
      if not alwaysTrue {
        lowerExpr(c, cond)
        emit(c, MBrFalse(label = done))
      }
      lowerExpr(c, body)
      popValue(c, body.ty)
      if not isDead(c) {
        emit(c, MBr(label = head))
      }
      emit(c, MLabel(id = done))
      c.loops.removeAt(c.loops.count - 1)
    }
    case TsLoop(label, body) -> {
      val head = freshLabel(c)
      val done = freshLabel(c)
      c.loops.add(
        LoopLabels(
          label = label,
          breakLabel = done,
          continueLabel = head,
          tryDepth = c.tryDepth[0],
          finallyDepth = c.inFinally[0]
        )
      )
      emitBackLabel(c, head)
      c.targets.add(head, true)
      lowerExpr(c, body)
      popValue(c, body.ty)
      if not isDead(c) {
        emit(c, MBr(label = head))
      }
      emit(c, MLabel(id = done))
      c.loops.removeAt(c.loops.count - 1)
    }
    case TsFor(label, pat, iter, body) -> match generatorLoop(c, iter) {
      case Some(gcl) -> lowerForGenerator(c, label, pat, iter, gcl, body)
      case None -> match iter.kind {
        case XRange(lo, hi, inclusive) -> lowerForRange(
          c,
          label,
          pat,
          lo,
          hi,
          inclusive,
          body
        )
        case _ -> match iter.ty {
          case TNamed(bsym, _) -> if bsym.id == -2 {
            match bufferElemTy(c.env, iter.ty) {
              case Some(el) -> lowerForList(c, label, pat, iter, el, true, body)
              case None -> fail(c, "a for loop over " + showTy(c, iter.ty))
            }
          } else {
            match listElemTy(c.env, iter.ty) {
              case Some(el) -> lowerForList(c, label, pat, iter, el, false, body)
              case None -> fail(c, "a for loop over " + showTy(c, iter.ty))
            }
          }
          case TSlice(_) -> match sliceElemTy(c.env, iter.ty) {
            case Some(el) -> lowerForSlice(
              c,
              label,
              pat,
              iter,
              el,
              false,
              body
            )
            case None -> match sliceListElemTy(c.env, iter.ty) {
              case Some(el) -> lowerForSlice(
                c,
                label,
                pat,
                iter,
                el,
                true,
                body
              )
              case None -> fail(
                c,
                "a for loop over " +
                  showTy(
                    c,
                    iter.ty
                  )
              )
            }
          }
          case _ -> match listElemTy(c.env, iter.ty) {
            case Some(el) -> lowerForList(
              c,
              label,
              pat,
              iter,
              el,
              false,
              body
            )
            case None -> match iter.ty {
              case TExtern(_) -> lowerForHost(
                c,
                label,
                pat,
                iter,
                body
              )
              case _ -> fail(
                c,
                "a for loop over " +
                  showTy(
                    c,
                    iter.ty
                  )
              )
            }
          }
        }
      }
    }
    case TsThrow(x) -> {
      match x.ty {
        case TException -> {
          lowerExpr(c, x)
          emit(c, MThrow)
        }
        case _ -> fail(c, "a throw of " + showTy(c, x.ty))
      }
    }
    case TsTry(body, catches, fin) -> lowerTry(c, body, catches, fin)
    case TsDefer(_) -> fail(c, "a defer outside a block")
    case TsScope(binding, body) -> match binding {
      case Some(_) -> fail(c, "a scope with a handle")
      case None -> {
        lowerExpr(c, body)
        popValue(c, body.ty)
      }
    }
    case TsInvariant(_, _) -> fail(c, "a loop invariant")
  }
}

func lowerInterp(c: in LCtx, parts: in List[TExpr]): Unit {
  if parts.count == 0 {
    emit(c, MLdStr(token = c.env.internString("")))
    return
  }
  var i = 0
  for p in parts {
    if not isStringTy(p.ty) {
      fail(c, "an interpolation part of type " + showTy(c, p.ty))
      return
    }
    lowerExprAhead(c, p, if i > 0 { 1 } else { 0 })
    if i > 0 {
      emit(c, MCall(methodToken = c.env.tokens.concat2))
    }
    i = i + 1
  }
}

func exprKindName(e: in TExpr): String {
  match e.kind {
    case XLit(_) -> "XLit"
    case XLocal(_) -> "XLocal"
    case XGlobal(_, _) -> "XGlobal"
    case XValueParam(_, _) -> "XValueParam"
    case XCall(_, _) -> "XCall"
    case XConstruct(_, _) -> "XConstruct"
    case XField(_, _) -> "XField"
    case XCopy(_, _) -> "XCopy"
    case XArrayCopy(_) -> "XArrayCopy"
    case XZeroValue(_) -> "XZeroValue"
    case XIndex(_, _, _) -> "XIndex"
    case XConvert(_, _) -> "XConvert"
    case XTuple(_) -> "XTuple"
    case XListLit(_) -> "XListLit"
    case XInterp(_) -> "XInterp"
    case XRange(_, _, _) -> "XRange"
    case XShort(_, _, _) -> "XShort"
    case XIf(_, _, _) -> "XIf"
    case XMatch(_, _, _) -> "XMatch"
    case XBlock(_, _) -> "XBlock"
    case XUnsafe(_) -> "XUnsafe"
    case XLambda(_, _, _) -> "XLambda"
    case XAwait(_) -> "XAwait"
    case XSpawn(_) -> "XSpawn"
    case XYield(_) -> "XYield"
    case XPropagate(_) -> "XPropagate"
    case XOld(_) -> "XOld"
    case XResult -> "XResult"
    case XForall(_, _, _) -> "XForall"
    case XExists(_, _, _) -> "XExists"
    case XAssign(_, _, _) -> "XAssign"
  }
}

func recordOf(c: in LCtx, sym: in SymbolId, what: in String): Option[TirRecord] {
  match recordById(c.env, sym.id) {
    case Some(r) -> Some(value = r)
    // The record of the per-length class being lowered (`Ring__V3`) is the type's record at that length.
    case None -> match perLengthRecordOf(c, sym) {
      case Some(r) -> Some(value = r)
      case None -> {
        fail(c, what + " of " + keyOfSym(c, sym))
        None
      }
    }
  }
}

func perLengthGenericRecordOf(c: in LCtx, sym: in SymbolId): Option[TirGenericRecord] {
  if c.env.valueBinding.count != 2 {
    return None
  }
  match mapGet(c.env.valueClasses, sym.id) {
    case Some(base) -> mapGet(c.env.valueGenericRecs, base + "__V" + toString(c.env.valueBinding[0]))
    case None -> None
  }
}

func perLengthRecordOf(c: in LCtx, sym: in SymbolId): Option[TirRecord] {
  if c.env.valueBinding.count != 2 {
    return None
  }
  match mapGet(c.env.valueClasses, sym.id) {
    case Some(base) -> mapGet(c.env.valueClassRecs, base + "__V" + toString(c.env.valueBinding[0]))
    case None -> None
  }
}

/// Whether a value of type `got` is a value of the field, parameter or result type `slot` the AST lowering registered: the same type, or the host class an
/// `extern type` alias names, which the registry records as the alias's placeholder class and the emitted signature names as the host
/// class (D1258).
/// A `List` or `Map` passed to a parameter the callee registered as erased `object` is the same reference (an argument, not a result: an
/// `object` result the checker types as a `List` is narrowed with a `castclass`).
func erasedParamTakes(param: in MsilType, got: in MsilType): Bool {
  match (param, got) {
    case (MObject, MConcreteList(_)) -> true
    case (MObject, MConcreteMap(_, _)) -> true
    case (MMapOf(MObject, MObject), MConcreteMap(MObject, MObject)) -> true
    // A class passed to the `object` parameter the AST lowering registers for a `Self` in a non-receiver position of an `impl` method.
    case (MObject, MClass(_)) -> true
    case (MObject, MGenericInstByName(_, _)) -> true
    case _ -> false
  }
}

func slotTyAgrees(env: in TirLowerEnv, slot: in MsilType, got: in MsilType): Bool {
  if slot == got {
    return true
  }
  match (slot, got) {
    case (MClass(cn), MClassRef(_, fqn)) -> {
      var cut = cn.length
      while cut > 0 and Str.substring(cn, cut - 1, 1) != "." {
        cut = cut - 1
      }
      match mapGet(env.externAliases, Str.substring(cn, cut)) {
        case Some(host) -> host == fqn
        case None -> false
      }
    }
    case _ -> false
  }
}

/// The conversion of the `Int` or `Long` on the stack to the host's own `System.SByte`, `Int16`, `UInt16`, `UInt32` or `UInt64` (a CLR integer Lyric has
/// no type for): a checked narrowing, so a value outside the range throws `OverflowException` as the AST lowering has it (#8482); a `UInt64` is the bit
/// pattern of a `Long` and an `Int` sign-extends to it.  False for another host type.
func lowerNarrowHostInt(c: in LCtx, fqn: in String, from: in MsilType): Bool {
  if fqn == "System.SByte" {
    emit(c, MConvOvfI1)
  } else if fqn == "System.Int16" {
    emit(c, MConvOvfI2)
  } else if fqn == "System.UInt16" {
    emit(c, MConvOvfU2)
  } else if fqn == "System.UInt32" {
    emit(c, MConvOvfU4)
  } else if fqn == "System.UInt64" {
    if from == MInt {
      emit(c, MConvI8)
    }
  } else {
    return false
  }
  true
}

/// Lowers `value` for the field `f` of a record: its type must be the type the field was registered with.
func lowerFieldValue(c: in LCtx, f: in TirField, value: in TExpr, ahead: in Int): Unit {
  match msilTyOf(c.env, value.ty) {
    // A `Unit` value for an `object` slot is its `null` (D271, D1325).
    case Some(MVoid) -> if f.ty == MObject {
      lowerExprAhead(c, value, ahead)
      emit(c, MLdNull)
      return
    } else {
      fail(c, "a Unit value for field " + f.name + " of type " + msilTypeKey(f.ty))
      return
    }
    case Some(t) -> if not slotTyAgrees(c.env, f.ty, t) {
      fail(c, "a value for field " + f.name + " whose type " + msilTypeKey(t) + " is not the field's " + msilTypeKey(f.ty))
      return
    }
    case None -> {
      fail(c, "a field value of type " + showTy(c, value.ty))
      return
    }
  }
  lowerExprAhead(c, value, ahead)
}

func lowerCaseConstruct(c: in LCtx, cs: in TirCase, fields: in List[TExpr]): Unit {
  if cs.fields.count != fields.count {
    fail(c, "a construction with " + toString(fields.count) + " fields of a case of " + toString(cs.fields.count))
    return
  }
  if fields.count == 0 and cs.instanceTok != 0 {
    emit(c, MLdsfld(fieldToken = cs.instanceTok))
    emit(c, MCastclassByName(className = cs.unionClass))
    return
  }
  var i = 0
  for v in fields {
    lowerFieldValue(c, cs.fields[i], v, i)
    i = i + 1
  }
  emit(c, MNewobj(ctorToken = cs.ctor))
  emit(c, MCastclassByName(className = cs.unionClass))
}

func env_genericCase(env: in TirLowerEnv, id: in Int): Option[TirGenericCase] {
  match env.externOf(id) {
    case ExGenericCase(gc) -> Some(value = gc)
    case _ -> None
  }
}

/// The class name a generic instruction of the case names: the arity-suffixed name for a union instantiated by name, the
/// plain name for one of another assembly (as the AST lowering does).
func genericClassName(gc: in TirGenericCase, scrutinee: in MsilType): String {
  match scrutinee {
    case MGenericInstByName(_, _) -> gc.className + "`" + toString(gc.owner.arity)
    case _ -> gc.className
  }
}

/// Lowers `value` into a slot of the MSIL type `slotTy` of a generic case: a `Unit` value is the `null` an `object` slot holds.
func lowerGenericFieldValue(c: in LCtx, slotTy: in MsilType, value: in TExpr, ahead: in Int): Unit {
  match msilTyOf(c.env, value.ty) {
    case Some(MVoid) -> {
      if slotTy != MObject {
        fail(c, "a Unit value for a field that is not of type object")
        return
      }
      lowerExprAhead(c, value, ahead)
      emit(c, MLdNull)
    }
    case Some(t) -> {
      if t != slotTy {
        fail(c, "a value of type " + msilTypeKey(t) + " for a generic case field of type " + msilTypeKey(slotTy))
        return
      }
      lowerExprAhead(c, value, ahead)
    }
    case None -> fail(c, "a field value of type " + showTy(c, value.ty))
  }
}

func lowerGenericCaseConstruct(c: in LCtx, e: in TExpr, gc: in TirGenericCase, fields: in List[TExpr]): Unit {
  val targs = match msilTyOf(c.env, e.ty) {
    case Some(t) -> match instanceArgs(t, gc.owner) {
      case Some(a) -> a
      case None -> {
        fail(c, "a construction of the case " + gc.className + " at a type that is not its union's")
        return
      }
    }
    case None -> {
      fail(c, "a construction of type " + showTy(c, e.ty))
      return
    }
  }
  if gc.ctorParams.count != fields.count {
    fail(c, "a construction with " + toString(fields.count) + " fields of a case of " + toString(gc.ctorParams.count))
    return
  }
  var i = 0
  for v in fields {
    lowerGenericFieldValue(c, substTypeVars(gc.ctorParams[i], targs), v, i)
    i = i + 1
  }
  if gc.byName {
    emit(
      c,
      MNewobjGenericByName(
        headFqn = gc.className + "`" + toString(gc.owner.arity),
        typeArgs = targs,
        ctorParams = gc.ctorParams
      )
    )
  } else {
    emit(c, MNewobjGenericCase(typeRefRow = gc.caseRow, typeArgs = targs, ctorParams = gc.ctorParams))
  }
}

/// The closed instance of a generic record of the build that the node's type names, and its type arguments.
func genericRecordInstance(c: in LCtx, t: in Ty, g: in TirGenericRecord, what: in String): Option[List[MsilType]] {
  match msilTyOf(c.env, t) {
    case Some(MGenericInstByName(head, targs)) -> if g.byName and head == g.className + "`" + toString(g.arity) {
      Some(value = targs)
    } else {
      fail(c, what + " of " + g.className + " at the type " + showTy(c, t))
      None
    }
    case Some(MGenericInst(_, head, targs)) -> if not g.byName and head == g.className {
      Some(value = targs)
    } else {
      fail(c, what + " of " + g.className + " at the type " + showTy(c, t))
      None
    }
    case _ -> {
      fail(c, what + " of " + g.className + " at the type " + showTy(c, t))
      None
    }
  }
}

/// `R(f = v, ...)` of a generic record of the build: the fields in declaration order, then `newobj` through the closed instance's
/// constructor (a TypeSpec-parented MemberRef, built when the TypeDef exists).
func lowerGenericRecordConstruct(c: in LCtx, e: in TExpr, g: in TirGenericRecord, fields: in List[TExpr]): Unit {
  val targs = match genericRecordInstance(c, e.ty, g, "a construction") { case Some(a) -> a; case None -> return }
  if g.fieldTys.count != fields.count {
    fail(c, "a construction with " + toString(fields.count) + " fields of a record of " + toString(g.fieldTys.count))
    return
  }
  var i = 0
  for v in fields {
    lowerGenericFieldValue(c, substTypeVars(g.fieldTys[i], targs), v, i)
    i = i + 1
  }
  if g.byName {
    emit(
      c,
      MNewobjGenericByName(headFqn = g.className + "`" + toString(g.arity), typeArgs = targs, ctorParams = g.fieldTys)
    )
  } else {
    emit(c, MNewobjGenericCase(typeRefRow = g.typeRefRow, typeArgs = targs, ctorParams = g.fieldTys))
  }
}

/// `recv.f = value` on an instance of a generic record of the build: the receiver narrowed to the closed instance, then the field
/// written through a TypeSpec-parented MemberRef with the field's declared (open) type, as the read is (`MStfldGeneric`, #7663).
/// A compound assignment reads the field first (D1364).
func lowerGenericRecordFieldSet(
  c: in LCtx,
  sp: in Span,
  placeTy: in Ty,
  g: in TirGenericRecord,
  recv: in TExpr,
  f: in FieldRef,
  op: in AssignKind,
  value: in TExpr,
): Unit {
  val targs = match genericRecordInstance(c, recv.ty, g, "a field assignment") {
    case Some(a) -> a
    case None -> return
  }
  if f.index < 0 or f.index >= g.fieldTys.count or g.fieldNames[f.index] != f.name {
    fail(c, "a field assignment to " + f.name + " that the code generator does not know")
    return
  }
  val want = substTypeVars(g.fieldTys[f.index], targs)
  match msilTyOf(c.env, value.ty) {
    case Some(t) -> if not slotTyAgrees(c.env, want, t) {
      fail(c, "a field assignment whose type " + msilTypeKey(t) + " is not the field's " + msilTypeKey(want))
      return
    }
    case None -> {
      fail(c, "a field assignment of type " + showTy(c, value.ty))
      return
    }
  }
  lowerExpr(c, recv)
  val head = if g.byName { g.className + "`" + toString(g.arity) } else { g.className }
  emit(c, MCastclassGeneric(className = head, typeArgs = targs))
  match op {
    case AkSet -> lowerExprAhead(c, value, 1)
    case _ -> {
      // `recv.f op= value`: the receiver is on the stack twice, once for the read of the field and once for the store.  A field
      // of the type parameter's type is read at the closed type of the instance, as a plain read is.
      emit(c, MDup)
      emit(
        c,
        MLdfldGeneric(baseClassName = head, typeArgs = targs, fieldName = f.name, fieldMsilType = g.fieldTys[f.index])
      )
      if not emitCompoundTail(c, value.ty, value, 2, op) {
        return
      }
      // A range-typed field is checked after the operation, with the subject the checker recorded for the assignment.
      guardRefinedResult(c, placeTy, mapGet(c.env.rangeSubjects, spanKey(sp)))
    }
  }
  emit(
    c,
    MStfldGeneric(baseClassName = head, typeArgs = targs, fieldName = f.name, fieldMsilType = g.fieldTys[f.index])
  )
}

/// `recv.f` on an instance of a generic record of the build: the receiver narrowed to the closed instance, then the field read through
/// a TypeSpec-parented MemberRef with the field's declared (open) type.
func lowerGenericRecordField(c: in LCtx, e: in TExpr, g: in TirGenericRecord, recv: in TExpr, f: in FieldRef): Unit {
  if g.foreignOpaque {
    fail(
      c,
      opaqueFieldReason() + "field '" + f.name + "' of the opaque type '" + g.className +
        "' is not accessible here: the type comes from a separately built package, whose opaque representation is not visible to a generic function specialised in this package. Call it through a non-generic function in the declaring package."
    )
    return
  }
  val targs = match genericRecordInstance(c, recv.ty, g, "a field read") { case Some(a) -> a; case None -> return }
  if f.index < 0 or f.index >= g.fieldTys.count or g.fieldNames[f.index] != f.name {
    fail(c, "a field read of " + f.name + " that the code generator does not know")
    return
  }
  val want = substTypeVars(g.fieldTys[f.index], targs)
  var unitRead = false
  match msilTyOf(c.env, e.ty) {
    case Some(MVoid) -> if want == MObject {
      unitRead = true
    } else {
      fail(c, "a Unit field read of a field of type " + msilTypeKey(want))
      return
    }
    case Some(t) -> if t != want {
      fail(c, "a field read whose type " + msilTypeKey(t) + " is not the field's " + msilTypeKey(want))
      return
    }
    case None -> {
      fail(c, "a field read of type " + showTy(c, e.ty))
      return
    }
  }
  lowerExpr(c, recv)
  val head = if g.byName { g.className + "`" + toString(g.arity) } else { g.className }
  emit(c, MCastclassGeneric(className = head, typeArgs = targs))
  emit(
    c,
    MLdfldGeneric(baseClassName = head, typeArgs = targs, fieldName = f.name, fieldMsilType = g.fieldTys[f.index])
  )
  if unitRead {
    emit(c, MPop)
  }
}

func lowerConstruct(c: in LCtx, e: in TExpr, sym: in SymbolId, fields: in List[TExpr]): Unit {
  match enumOrdinal(c.env, sym.id) {
    case Some(ord) -> {
      if fields.count != 0 {
        fail(c, "an enum case with a payload")
        return
      }
      emit(c, MLdcI4(v = ord))
      return
    }
    case None -> ()
  }
  match env_genericCase(c.env, sym.id) {
    case Some(gc) -> {
      lowerGenericCaseConstruct(c, e, gc, fields)
      return
    }
    case None -> ()
  }
  match caseById(c.env, sym.id) {
    case Some(cs) -> {
      if msilTyOf(c.env, e.ty) != Some(value = MClass(className = cs.unionClass)) {
        fail(c, "a construction of the case " + keyOfSym(c, sym) + " of a generic union")
        return
      }
      lowerCaseConstruct(c, cs, fields)
      return
    }
    case None -> ()
  }
  match c.env.externOf(sym.id) {
    case ExGenericRecord(g) -> {
      lowerGenericRecordConstruct(c, e, g, fields)
      return
    }
    case _ -> ()
  }
  val inst = match e.ty { case TNamed(ts, targs) -> valueInstOf(c.env, ts, targs); case _ -> None }
  match inst {
    case Some(vi) -> match mapGet(c.env.valueGenericRecs, vi.cls) {
      case Some(g) -> {
        lowerGenericRecordConstruct(c, e, g, fields)
        return
      }
      case None -> ()
    }
    case None -> ()
  }
  val perLength = match inst { case Some(vi) -> mapGet(c.env.valueClassRecs, vi.cls); case None -> None }
  val r = match perLength {
    case Some(vr) -> vr
    case None -> match recordOf(c, sym, "a construction") { case Some(r) -> r; case None -> return }
  }
  if r.fields.count != fields.count {
    fail(c, "a construction with " + toString(fields.count) + " fields of a record of " + toString(r.fields.count))
    return
  }
  var i = 0
  for v in fields {
    lowerFieldValue(c, r.fields[i], v, i)
    i = i + 1
  }
  emit(c, MNewobj(ctorToken = r.ctor))
}

func lowerField(c: in LCtx, e: in TExpr, recv: in TExpr, f: in FieldRef): Unit {
  match c.env.externOf(f.owner.id) {
    case ExGenericRecord(g) -> {
      lowerGenericRecordField(c, e, g, recv, f)
      return
    }
    case _ -> ()
  }
  // A field of the generic per-length class being lowered (`Slots__V2`, over `T`) is read as a field of a generic record.
  match perLengthGenericRecordOf(c, f.owner) {
    case Some(g) -> {
      lowerGenericRecordField(c, e, g, recv, f)
      return
    }
    case None -> ()
  }
  val r = match recordOf(c, f.owner, "a field read") { case Some(r) -> r; case None -> return }
  if f.index < 0 or f.index >= r.fields.count or r.fields[f.index].name != f.name {
    fail(c, "a field read of " + f.name + " that the code generator does not know")
    return
  }
  match msilTyOf(c.env, recv.ty) {
    case Some(MClass(cn)) -> if cn != r.className {
      fail(c, "a field read through a receiver of another class")
      return
    }
    case _ -> {
      fail(c, "a field read through a receiver of type " + showTy(c, recv.ty))
      return
    }
  }
  var unitRead = false
  match msilTyOf(c.env, e.ty) {
    case Some(MVoid) -> if r.fields[f.index].ty == MObject {
      unitRead = true
    } else {
      fail(c, "a Unit field read of a field of type " + msilTypeKey(r.fields[f.index].ty))
      return
    }
    case Some(t) -> if not slotTyAgrees(c.env, r.fields[f.index].ty, t) {
      fail(c, "a field read whose type " + msilTypeKey(t) + " is not the field's " + msilTypeKey(r.fields[f.index].ty))
      return
    }
    case None -> {
      fail(c, "a field read of type " + showTy(c, e.ty))
      return
    }
  }
  lowerExpr(c, recv)
  emit(c, MLdfld(fieldToken = r.fields[f.index].token))
  if unitRead {
    emit(c, MPop)
  }
}

/// `base.copy(f = v, ...)` of an instance of a generic record: the closed instance's fields read through TypeSpec-parented MemberRefs
/// (as `lowerGenericRecordField` does), the updated ones taken from the new values, then `newobj` of the closed instance (D1348).  A
/// field that may hold an `array[N, T]` or a `buffer[T]` has value semantics a plain read does not give, so a record with a list field stays on
/// the AST path.
func lowerGenericRecordCopy(
  c: in LCtx,
  e: in TExpr,
  g: in TirGenericRecord,
  base: in TExpr,
  updates: in List[TFieldUpdate],
): Unit {
  val targs = match genericRecordInstance(c, e.ty, g, "a copy") { case Some(a) -> a; case None -> return }
  val head = if g.byName { g.className + "`" + toString(g.arity) } else { g.className }
  val baseTy = match msilTyOf(c.env, base.ty) { case Some(t) -> t; case None -> return }
  // A carried field of a list type may hold an `array[N, T]` (or be a `buffer[T]`), which a copy must not share: the declared field type,
  // with the instance's arguments for a bare type parameter, says which (an array and a `List[T]` are the same MSIL type).
  val tyArgs: List[Ty] = match base.ty { case TNamed(_, a) -> a; case _ -> newList() }
  val declTys: List[Ty] = match base.ty {
    case TNamed(sym, _) -> match mapGet(c.env.recordFieldTys, sym.id) {
      case Some(tys) -> tys
      case None -> newList()
    }
    case _ -> newList()
  }
  val carried: List[Option[Ty]] = newList()
  var ci = 0
  for ft in g.fieldTys {
    var actual: Option[Ty] = None
    match substTypeVars(ft, targs) {
      case MConcreteList(_) -> {
        if ci >= declTys.count {
          fail(c, "a copy of a record whose list field may be an array")
          return
        }
        match declTys[ci] {
          case TParam(_, ix) -> if ix >= 0 and ix < tyArgs.count {
            actual = Some(value = tyArgs[ix])
          } else {
            fail(c, "a copy of a record whose list field may be an array")
            return
          }
          case dt -> {
            actual = Some(value = match base.ty { case TNamed(sym, _) -> substOwnerArgs(dt, sym, tyArgs); case _ -> dt })
          }
        }
      }
      case _ -> ()
    }
    carried.add(actual)
    ci = ci + 1
  }
  val baseSlot = newLocal(c, baseTy)
  lowerExpr(c, base)
  emit(c, MStloc(slot = baseSlot))
  val slots: Map[Int, Int] = newMap()
  for u in updates {
    if u.field.index < 0 or u.field.index >= g.fieldTys.count or g.fieldNames[u.field.index] != u.field.name {
      fail(c, "a copy of a field that the code generator does not know")
      return
    }
    val want = substTypeVars(g.fieldTys[u.field.index], targs)
    val slot = newLocal(c, want)
    lowerGenericFieldValue(c, want, u.value, 0)
    emit(c, MStloc(slot = slot))
    slots.add(u.field.index, slot)
  }
  var i = 0
  while i < g.fieldTys.count {
    match mapGet(slots, i) {
      case Some(slot) -> emit(c, MLdloc(slot = slot))
      case None -> {
        emit(c, MLdloc(slot = baseSlot))
        emit(c, MCastclassGeneric(className = head, typeArgs = targs))
        emit(
          c,
          MLdfldGeneric(baseClassName = head, typeArgs = targs, fieldName = g.fieldNames[i], fieldMsilType = g.fieldTys[i])
        )
        match carried[i] {
          case Some(ft) -> match ft {
            case TArray(_, _) -> emitArrayCopyOnStack(c, ft)
            case _ -> match bufferElemTy(c.env, ft) {
              case Some(be) -> emitBufferShareOnStack(c, be)
              case None -> ()
            }
          }
          case None -> ()
        }
      }
    }
    i = i + 1
  }
  if g.byName {
    emit(
      c,
      MNewobjGenericByName(headFqn = g.className + "`" + toString(g.arity), typeArgs = targs, ctorParams = g.fieldTys)
    )
  } else {
    emit(c, MNewobjGenericCase(typeRefRow = g.typeRefRow, typeArgs = targs, ctorParams = g.fieldTys))
  }
}

/// `base.copy(f = v, ...)`: `base` is evaluated once, then the updates in source order, then the record is built from the
/// updated values and the other fields of `base`.
func lowerCopy(c: in LCtx, e: in TExpr, base: in TExpr, updates: in List[TFieldUpdate]): Unit {
  val sym = match base.ty { case TNamed(s, _) -> s; case _ -> { fail(c, "a copy of " + showTy(c, base.ty)); return } }
  match c.env.externOf(sym.id) {
    case ExGenericRecord(g) -> {
      lowerGenericRecordCopy(c, e, g, base, updates)
      return
    }
    case _ -> ()
  }
  val r = match recordOf(c, sym, "a copy") { case Some(r) -> r; case None -> return }
  val baseTy = match msilTyOf(c.env, base.ty) { case Some(t) -> t; case None -> return }
  val baseSlot = newLocal(c, baseTy)
  lowerExpr(c, base)
  emit(c, MStloc(slot = baseSlot))
  val slots: Map[Int, Int] = newMap()
  for u in updates {
    if u.field.index < 0 or u.field.index >= r.fields.count or r.fields[u.field.index].name != u.field.name {
      fail(c, "a copy of a field that the code generator does not know")
      return
    }
    val slot = newLocal(c, r.fields[u.field.index].ty)
    lowerFieldValue(c, r.fields[u.field.index], u.value, 0)
    emit(c, MStloc(slot = slot))
    slots.add(u.field.index, slot)
  }
  var i = 0
  for f in r.fields {
    match mapGet(slots, i) {
      case Some(slot) -> emit(c, MLdloc(slot = slot))
      case None -> {
        emit(c, MLdloc(slot = baseSlot))
        emit(c, MLdfld(fieldToken = f.token))
        // A carried `array[N, T]` field has value semantics: the copy holds a list of its own.  An array and a `List[T]` are the same
        // MSIL type, so the declared field type says which.
        match f.ty {
          case MConcreteList(el) -> match mapGet(c.env.recordFieldTys, sym.id) {
            case Some(tys) -> if i < tys.count {
              match tys[i] {
                case TArray(_, _) -> emitArrayCopyOnStack(c, tys[i])
                // A `buffer[T]` field is shared by the copy (copy on write), as a stored buffer is (D1243).
                case _ -> match bufferElemTy(c.env, tys[i]) { case Some(be) -> emitBufferShareOnStack(c, be); case None -> () }
              }
            }
            case None -> {
              fail(c, "a copy of a record whose list field may be an array")
              return
            }
          }
          case _ -> ()
        }
      }
    }
    i = i + 1
  }
  emit(c, MNewobj(ctorToken = r.ctor))
}

/// The `List<el>` on the stack replaced by a shallow copy of it (`GetRange(0, Count)`).
func emitListCopyOnStack(c: in LCtx, el: in MsilType): Unit {
  val t = newLocal(c, MConcreteList(elemTy = el))
  emit(c, MStloc(slot = t))
  emit(c, MLdloc(slot = t))
  emit(c, MLdcI4(v = 0))
  emit(c, MLdloc(slot = t))
  emit(c, MListOp(op = LoGetCount, elemTy = el))
  emit(c, MListOp(op = LoGetRange, elemTy = el))
}

/// A bare function used as a value (`apply(double, 5)`): the forwarding closure `{ p0, p1 -> f(p0, p1) }` over the erased delegate
/// ABI, as the AST lowering's thunk (`synthesizeBareFuncRefThunksMsil`, #5362) is.  The function must be one the unit calls and
/// take only `in` parameters; the closure is a lambda of the same machinery, so a function value made here is called like any other.
func lowerFuncRef(c: in LCtx, e: in TExpr, sym: in SymbolId): Unit {
  val label = "a module value the code generator does not know: " + keyOfSym(c, sym)
  match e.ty {
    case TFunc(ps, ret, isAsync) -> {
      val known = match mapGet(c.env.callees, sym.id) {
        case Some(_) -> true
        case None -> match c.env.externOf(sym.id) { case ExCallee(_) -> true; case _ -> false }
      }
      if not known {
        fail(c, label)
        return
      }
      val decls: List[LocalDecl] = newList()
      val args: List[TArg] = newList()
      var i = 0
      for p in ps {
        match p.mode {
          case TMIn -> ()
          case _ -> {
            fail(c, "a function value of a function with out or inout parameters: " + keyOfSym(c, sym))
            return
          }
        }
        val id = LocalId(id = 2000000000 + i)
        decls.add(LocalDecl(id = id, name = "p" + toString(i), ty = p.ty, mutable = false))
        args.add(TArgIn(value = TExpr(id = e.id, ty = p.ty, span = e.span, kind = XLocal(local = id))))
        i = i + 1
      }
      val body = TExpr(
        id = e.id,
        ty = if isAsync { asyncResultTy(ret) } else { ret },
        span = e.span,
        kind = XCall(callee = Direct(sym = sym, typeArgs = newList()), args = args)
      )
      lowerLambda(c, e, decls, newList(), body)
    }
    case _ -> {
      val qualified = Str.replace(keyOfSym(c, sym), "::", ".")
      fail(
        c,
        unreadableModuleValueReason() + "cannot resolve qualified reference '" + qualified +
          "': it does not name a value, function, type, or member this compilation can verify. If it names a `pub val`/`pub const` in a workspace or restored " +
          "dependency, only a literal-foldable initializer round-trips across the assembly boundary today (docs/45); a non-literal `pub val` cannot be read this way. " +
          "Workaround: wrap the value in a `pub func` in the producing package and call that instead of reading the field directly."
      )
    }
  }
}

func lowerGlobal(c: in LCtx, e: in TExpr, sym: in SymbolId, typeArgs: in List[Ty]): Unit {
  if typeArgs.count > 0 {
    fail(c, "a read of a generic module value")
    return
  }
  val want = match msilTyOf(c.env, e.ty) {
    case Some(t) -> t
    case None -> {
      fail(c, "a module value of type " + showTy(c, e.ty))
      return
    }
  }
  match c.env.externOf(sym.id) {
    case ExGlobal(v, inl, tok, ty) -> {
      // An integer literal initialiser of a `Long` value is registered by the AST lowering at the literal's own `Int`; the checker's type is the
      // value's, so the inlined constant is pushed at that width (D1454).
      val widened = inl and ty == MInt and want == MLong
      if ty != want and not widened {
        fail(c, "a module value whose type " + msilTypeKey(want) + " is not the registered " + msilTypeKey(ty))
        return
      }
      if inl {
        match want {
          case MInt -> emit(c, MLdcI4(v = v))
          case MChar -> emit(c, MLdcI4(v = v))
          case MBool -> emit(c, MLdcI4(v = v))
          case MLong -> emit(c, MLdcI8(v = v.toLong()))
          case MByte -> emit(c, MLdcI4(v = v))
          case _ -> fail(c, "an inlined module value of type " + showTy(c, e.ty))
        }
      } else {
        emit(c, MLdsfld(fieldToken = tok))
      }
    }
    case _ -> lowerFuncRef(c, e, sym)
  }
}

/// The element read out of a `List`-backed slice (an `object`) as the element type `el`.
func emitObjectToElem(c: in LCtx, el: in MsilType): Unit {
  match el {
    case MString -> emit(c, MCastclass(typeToken = c.env.tokens.elemString))
    case _ -> emit(c, MUnboxAny(typeToken = arrayElemTok(c.env, el)))
  }
}

/// A slice passed as a host collection interface (D1680).  A scalar or `String` slice is the CLR array, which
/// implements the generic interfaces.  A `List`-backed slice (#2539) is its `List<object>`, which implements the
/// non-generic ones and `IEnumerable<object>`; for a generic interface at a host class it is copied into a `T[]`.
/// False when `inner` is not a slice.
func lowerSliceAsHostCollection(c: in LCtx, inner: in TExpr, host: in HostTypeRef): Bool {
  val isSlice = match inner.ty { case TSlice(_) -> true; case _ -> false }
  if not isSlice or not isHostSliceCollection(host) {
    return false
  }
  match sliceElemTy(c.env, inner.ty) {
    case Some(el) -> {
      lowerExpr(c, inner)
      val dest = newLocal(c, MArray(elemTy = el))
      narrowSliceInto(c, el, dest)
      emit(c, MLdloc(slot = dest))
    }
    case None -> {
      lowerExpr(c, inner)
      match sliceListElemTy(c.env, inner.ty) {
        case Some(MClassRef(code, f)) -> if hostSliceNeedsArray(host) {
          emitSliceCopyToHostArray(c, MClassRef(typeRefCode = code, clrFqn = f), 0x01000000 + code / 4)
        }
        case _ -> ()
      }
    }
  }
  true
}

/// The `List`-backed slice on the stack copied into a new `T[]` of the host class `el`, whose TypeRef token is `tok`
/// (`ICollection.CopyTo` casts each element).
func emitSliceCopyToHostArray(c: in LCtx, el: in MsilType, tok: in Int): Unit {
  val obj = newLocal(c, MObject)
  val dest = newLocal(c, MArray(elemTy = el))
  emit(c, MStloc(slot = obj))
  emit(c, MLdloc(slot = obj))
  emit(c, MCastclass(typeToken = c.env.tokens.ilistCast))
  emit(c, MCallvirt(methodToken = c.env.tokens.icollGetCount))
  emit(c, MNewarr(typeToken = tok))
  emit(c, MStloc(slot = dest))
  emit(c, MLdloc(slot = obj))
  emit(c, MCastclass(typeToken = c.env.tokens.ilistCast))
  emit(c, MLdloc(slot = dest))
  emit(c, MLdcI4(v = 0))
  emit(c, MCallvirt(methodToken = c.env.tokens.icollCopyTo))
  emit(c, MLdloc(slot = dest))
}

/// The `object` on the stack, which the checker types as a slice, as the genuine array `dest`: the value itself when it is an
/// array, otherwise a copy of the `List`-backed slice an extern binding or a restored function can return (#2539, #7259).
/// The copy is one `CopyTo` call and one forward branch, so operands pending on the evaluation stack stay as they are.
func narrowSliceInto(c: in LCtx, el: in MsilType, dest: in Int): Unit {
  val obj = newLocal(c, MObject)
  val done = freshLabel(c)
  emit(c, MStloc(slot = obj))
  emit(c, MLdloc(slot = obj))
  emit(c, MIsinst(typeToken = arraySpecTok(c.env, el)))
  emit(c, MStloc(slot = dest))
  emit(c, MLdloc(slot = dest))
  emit(c, MBrTrue(label = done))
  // `ICollection.CopyTo` unboxes each element into the new array (`Array.Copy` semantics): no loop, so no backward branch.
  emit(c, MLdloc(slot = obj))
  emit(c, MCastclass(typeToken = c.env.tokens.ilistCast))
  emit(c, MCallvirt(methodToken = c.env.tokens.icollGetCount))
  emit(c, MNewarr(typeToken = arrayElemTok(c.env, el)))
  emit(c, MStloc(slot = dest))
  emit(c, MLdloc(slot = obj))
  emit(c, MCastclass(typeToken = c.env.tokens.ilistCast))
  emit(c, MLdloc(slot = dest))
  emit(c, MLdcI4(v = 0))
  emit(c, MCallvirt(methodToken = c.env.tokens.icollCopyTo))
  emit(c, MLabel(id = done))
}

/// `stelem` of the element type `el` of a slice array: the value is on the stack above the array and the index.
func emitSliceStelem(c: in LCtx, el: in MsilType): Unit {
  match el {
    case MChar -> emit(c, MStelemI2)
    case MBool -> emit(c, MStelemI1)
    case _ -> emit(c, MStelem(typeToken = arrayElemTok(c.env, el)))
  }
}

/// `dst[dstStart + i] = src[srcStart + i]` for `i` in `0 ..< count`, the slots holding the arrays and the `Int`s: the copy loop
/// of the AST lowering's `append`, `concat` and `slice`.
func emitSliceCopy(
  c: in LCtx,
  el: in MsilType,
  src: in Int,
  srcStart: in Int,
  count: in Int,
  dst: in Int,
  dstStart: in Int,
): Unit {
  // `Array.Copy(src, srcStart, dst, dstStart, count)`: one call, so the copy needs no backward branch and the slice builtins lower
  // with operands on the evaluation stack (D1160).
  emit(c, MLdloc(slot = src))
  emit(c, MLdloc(slot = srcStart))
  emit(c, MLdloc(slot = dst))
  emit(c, MLdloc(slot = dstStart))
  emit(c, MLdloc(slot = count))
  emit(c, MCall(methodToken = c.env.tokens.arrayCopy))
}

/// `a.concat(b)` of slices held as a `List<object>` (D1133): a fresh `List<object>` of the elements of `a` and then of `b`.
func lowerListSliceConcat(c: in LCtx, vals: in List[TExpr]): Unit {
  val fresh = newLocal(c, MConcreteList(elemTy = MObject))
  val srcs: List[Int] = newList()
  srcs.add(newLocal(c, MObject))
  srcs.add(newLocal(c, MObject))
  lowerExpr(c, vals[0])
  emit(c, MStloc(slot = srcs[0]))
  lowerExprAhead(c, vals[1], 0)
  emit(c, MStloc(slot = srcs[1]))
  emit(c, MListOp(op = LoCtor, elemTy = MObject))
  emit(c, MStloc(slot = fresh))
  for src in srcs {
    val len = newLocal(c, MInt)
    val i = newLocal(c, MInt)
    val head = freshLabel(c)
    val done = freshLabel(c)
    emit(c, MLdloc(slot = src))
    emit(c, MCastclass(typeToken = c.env.tokens.ilistCast))
    emit(c, MCallvirt(methodToken = c.env.tokens.icollGetCount))
    emit(c, MStloc(slot = len))
    emit(c, MLdcI4(v = 0))
    emit(c, MStloc(slot = i))
    emitBackLabel(c, head)
    emit(c, MLdloc(slot = i))
    emit(c, MLdloc(slot = len))
    emit(c, MBrGe(label = done))
    emit(c, MLdloc(slot = fresh))
    emit(c, MLdloc(slot = src))
    emit(c, MCastclass(typeToken = c.env.tokens.ilistCast))
    emit(c, MLdloc(slot = i))
    emit(c, MCallvirt(methodToken = c.env.tokens.ilistGetItem))
    emit(c, MListOp(op = LoAdd, elemTy = MObject))
    emit(c, MLdloc(slot = i))
    emit(c, MLdcI4(v = 1))
    emit(c, MAdd)
    emit(c, MStloc(slot = i))
    emit(c, MBr(label = head))
    target(c, head)
    emit(c, MLabel(id = done))
  }
  emit(c, MLdloc(slot = fresh))
}

/// `s.slice(start, end)` of a slice held as a `List<object>` (D1133): a fresh `List<object>` of the elements `start ..< end`, which panics
/// unless `0 <= start <= end <= length`, with the message of the array slices.
func lowerListSliceSlice(c: in LCtx, vals: in List[TExpr]): Unit {
  val src = newLocal(c, MObject)
  val fresh = newLocal(c, MConcreteList(elemTy = MObject))
  val len = newLocal(c, MInt)
  val start = newLocal(c, MInt)
  val stop = newLocal(c, MInt)
  val i = newLocal(c, MInt)
  val head = freshLabel(c)
  val done = freshLabel(c)
  val bad = freshLabel(c)
  val ok = freshLabel(c)
  lowerExpr(c, vals[0])
  emit(c, MStloc(slot = src))
  lowerExprAhead(c, vals[1], 0)
  emit(c, MStloc(slot = start))
  lowerExprAhead(c, vals[2], 0)
  emit(c, MStloc(slot = stop))
  emit(c, MLdloc(slot = src))
  emit(c, MCastclass(typeToken = c.env.tokens.ilistCast))
  emit(c, MCallvirt(methodToken = c.env.tokens.icollGetCount))
  emit(c, MStloc(slot = len))
  emit(c, MLdloc(slot = start))
  emit(c, MLdcI4(v = 0))
  emit(c, MClt)
  emit(c, MBrTrue(label = bad))
  emit(c, MLdloc(slot = stop))
  emit(c, MLdloc(slot = start))
  emit(c, MClt)
  emit(c, MBrTrue(label = bad))
  emit(c, MLdloc(slot = stop))
  emit(c, MLdloc(slot = len))
  emit(c, MCgt)
  emit(c, MBrTrue(label = bad))
  emit(c, MBr(label = ok))
  target(c, bad)
  emit(c, MLabel(id = bad))
  emitPanicMessage(c, "slice(start, end) requires 0 <= start <= end <= length")
  target(c, ok)
  emit(c, MLabel(id = ok))
  emit(c, MListOp(op = LoCtor, elemTy = MObject))
  emit(c, MStloc(slot = fresh))
  emit(c, MLdloc(slot = start))
  emit(c, MStloc(slot = i))
  emitBackLabel(c, head)
  emit(c, MLdloc(slot = i))
  emit(c, MLdloc(slot = stop))
  emit(c, MBrGe(label = done))
  emit(c, MLdloc(slot = fresh))
  emit(c, MLdloc(slot = src))
  emit(c, MCastclass(typeToken = c.env.tokens.ilistCast))
  emit(c, MLdloc(slot = i))
  emit(c, MCallvirt(methodToken = c.env.tokens.ilistGetItem))
  emit(c, MListOp(op = LoAdd, elemTy = MObject))
  emit(c, MLdloc(slot = i))
  emit(c, MLdcI4(v = 1))
  emit(c, MAdd)
  emit(c, MStloc(slot = i))
  emit(c, MBr(label = head))
  target(c, head)
  emit(c, MLabel(id = done))
  emit(c, MLdloc(slot = fresh))
}

/// `append` and `toList` of a slice whose elements are classes, held as the AST lowering's `List<object>` behind a `T[]`-typed signature (D1133): `append` is
/// a fresh `List<object>` of the elements and the new one, `toList` a fresh `List<T>` of them (D1355).  `false` for any other receiver or member.
func lowerSliceListBuiltin(c: in LCtx, name: in String, vals: in List[TExpr]): Bool {
  if not Str.startsWith(name, "slice.") or vals.count == 0 {
    return false
  }
  val el = match sliceListElemTy(c.env, vals[0].ty) { case Some(el) -> el; case None -> return false }
  val m = Str.substring(name, 6)
  val isAppend = m == "append" and vals.count == 2
  val isToList = m == "toList" and vals.count == 1
  if m == "slice" and vals.count == 3 {
    lowerListSliceSlice(c, vals)
    return true
  }
  if m == "concat" and vals.count == 2 {
    lowerListSliceConcat(c, vals)
    return true
  }
  if not (isAppend or isToList) {
    return false
  }
  val listTy = if isAppend { MConcreteList(elemTy = MObject) } else { MConcreteList(elemTy = el) }
  val src = newLocal(c, MObject)
  val fresh = newLocal(c, listTy)
  val len = newLocal(c, MInt)
  val i = newLocal(c, MInt)
  val head = freshLabel(c)
  val done = freshLabel(c)
  lowerExpr(c, vals[0])
  emit(c, MStloc(slot = src))
  emit(c, MLdloc(slot = src))
  emit(c, MCastclass(typeToken = c.env.tokens.ilistCast))
  emit(c, MCallvirt(methodToken = c.env.tokens.icollGetCount))
  emit(c, MStloc(slot = len))
  emit(c, MListOp(op = LoCtor, elemTy = if isAppend { MObject } else { el }))
  emit(c, MStloc(slot = fresh))
  emit(c, MLdcI4(v = 0))
  emit(c, MStloc(slot = i))
  emitBackLabel(c, head)
  emit(c, MLdloc(slot = i))
  emit(c, MLdloc(slot = len))
  emit(c, MBrGe(label = done))
  emit(c, MLdloc(slot = fresh))
  emit(c, MLdloc(slot = src))
  emit(c, MCastclass(typeToken = c.env.tokens.ilistCast))
  emit(c, MLdloc(slot = i))
  emit(c, MCallvirt(methodToken = c.env.tokens.ilistGetItem))
  if isToList {
    emitListSliceElem(c, el)
  }
  emit(c, MListOp(op = LoAdd, elemTy = if isAppend { MObject } else { el }))
  emit(c, MLdloc(slot = i))
  emit(c, MLdcI4(v = 1))
  emit(c, MAdd)
  emit(c, MStloc(slot = i))
  emit(c, MBr(label = head))
  target(c, head)
  emit(c, MLabel(id = done))
  if isAppend {
    emit(c, MLdloc(slot = fresh))
    lowerElem(c, el, vals[1], 1)
    emit(c, MListOp(op = LoAdd, elemTy = MObject))
  }
  emit(c, MLdloc(slot = fresh))
  true
}

/// The slice builtins `append`, `concat` and `slice`: each makes a fresh array, so a slice value is never aliased, and
/// `slice(start, end)` panics unless `0 <= start <= end <= length`, with the AST lowering's message.  True when `name` is one.
func lowerSliceBuiltin(c: in LCtx, name: in String, vals: in List[TExpr]): Bool {
  if not Str.startsWith(name, "slice.") or vals.count == 0 {
    return false
  }
  val el = match sliceElemTy(c.env, vals[0].ty) { case Some(el) -> el; case None -> return false }
  val m = Str.substring(name, 6)
  val arrTy = MArray(elemTy = el)
  val tok = arrayElemTok(c.env, el)
  val zero = newLocal(c, MInt)
  emit(c, MLdcI4(v = 0))
  emit(c, MStloc(slot = zero))
  val recv = newLocal(c, arrTy)
  val len = newLocal(c, MInt)
  if m == "append" and vals.count == 2 {
    val elem = newLocal(c, el)
    lowerExpr(c, vals[0])
    narrowSliceInto(c, el, recv)
    lowerElem(c, el, vals[1], 0)
    emit(c, MStloc(slot = elem))
    emit(c, MLdloc(slot = recv))
    emit(c, MLdlen)
    emit(c, MConvI4)
    emit(c, MStloc(slot = len))
    val fresh = newLocal(c, arrTy)
    emit(c, MLdloc(slot = len))
    emit(c, MLdcI4(v = 1))
    emit(c, MAdd)
    emit(c, MNewarr(typeToken = tok))
    emit(c, MStloc(slot = fresh))
    emitSliceCopy(c, el, recv, zero, len, fresh, zero)
    emit(c, MLdloc(slot = fresh))
    emit(c, MLdloc(slot = len))
    emit(c, MLdloc(slot = elem))
    emitSliceStelem(c, el)
    emit(c, MLdloc(slot = fresh))
    return true
  }
  // `s.toList()`: a fresh `List<el>` of the elements, as the AST lowering's loop makes it (D1244).
  if m == "toList" and vals.count == 1 {
    val list = newLocal(c, MConcreteList(elemTy = el))
    val i = newLocal(c, MInt)
    val head = freshLabel(c)
    val done = freshLabel(c)
    lowerExpr(c, vals[0])
    narrowSliceInto(c, el, recv)
    emit(c, MLdloc(slot = recv))
    emit(c, MLdlen)
    emit(c, MConvI4)
    emit(c, MStloc(slot = len))
    emit(c, MListOp(op = LoCtor, elemTy = el))
    emit(c, MStloc(slot = list))
    emit(c, MLdcI4(v = 0))
    emit(c, MStloc(slot = i))
    emitBackLabel(c, head)
    emit(c, MLdloc(slot = i))
    emit(c, MLdloc(slot = len))
    emit(c, MBrGe(label = done))
    emit(c, MLdloc(slot = list))
    emit(c, MLdloc(slot = recv))
    emit(c, MLdloc(slot = i))
    emitSliceLdelem(c, el)
    emit(c, MListOp(op = LoAdd, elemTy = el))
    emit(c, MLdloc(slot = i))
    emit(c, MLdcI4(v = 1))
    emit(c, MAdd)
    emit(c, MStloc(slot = i))
    emit(c, MBr(label = head))
    target(c, head)
    emit(c, MLabel(id = done))
    emit(c, MLdloc(slot = list))
    return true
  }
  if m == "concat" and vals.count == 2 {
    match sliceElemTy(c.env, vals[1].ty) {
      case Some(el2) -> if el2 != el { fail(c, "a concat of slices of different element types"); return true }
      case None -> {
        fail(c, "a concat with " + showTy(c, vals[1].ty))
        return true
      }
    }
    val other = newLocal(c, arrTy)
    val olen = newLocal(c, MInt)
    lowerExpr(c, vals[0])
    narrowSliceInto(c, el, recv)
    lowerExprAhead(c, vals[1], 0)
    narrowSliceInto(c, el, other)
    emit(c, MLdloc(slot = recv))
    emit(c, MLdlen)
    emit(c, MConvI4)
    emit(c, MStloc(slot = len))
    emit(c, MLdloc(slot = other))
    emit(c, MLdlen)
    emit(c, MConvI4)
    emit(c, MStloc(slot = olen))
    val fresh = newLocal(c, arrTy)
    emit(c, MLdloc(slot = len))
    emit(c, MLdloc(slot = olen))
    emit(c, MAdd)
    emit(c, MNewarr(typeToken = tok))
    emit(c, MStloc(slot = fresh))
    emitSliceCopy(c, el, recv, zero, len, fresh, zero)
    emitSliceCopy(c, el, other, zero, olen, fresh, len)
    emit(c, MLdloc(slot = fresh))
    return true
  }
  if m == "slice" and vals.count == 3 {
    val start = newLocal(c, MInt)
    val stop = newLocal(c, MInt)
    val count = newLocal(c, MInt)
    lowerExpr(c, vals[0])
    narrowSliceInto(c, el, recv)
    lowerExprAhead(c, vals[1], 0)
    emit(c, MStloc(slot = start))
    lowerExprAhead(c, vals[2], 0)
    emit(c, MStloc(slot = stop))
    emit(c, MLdloc(slot = recv))
    emit(c, MLdlen)
    emit(c, MConvI4)
    emit(c, MStloc(slot = len))
    emit(c, MLdloc(slot = stop))
    emit(c, MLdloc(slot = start))
    emit(c, MSub)
    emit(c, MStloc(slot = count))
    val bad = freshLabel(c)
    val ok = freshLabel(c)
    emit(c, MLdloc(slot = start))
    emit(c, MLdcI4(v = 0))
    emit(c, MClt)
    emit(c, MBrTrue(label = bad))
    emit(c, MLdloc(slot = stop))
    emit(c, MLdloc(slot = start))
    emit(c, MClt)
    emit(c, MBrTrue(label = bad))
    emit(c, MLdloc(slot = stop))
    emit(c, MLdloc(slot = len))
    emit(c, MCgt)
    emit(c, MBrTrue(label = bad))
    emit(c, MBr(label = ok))
    target(c, bad)
    emit(c, MLabel(id = bad))
    emitPanicMessage(c, "slice(start, end) requires 0 <= start <= end <= length")
    target(c, ok)
    emit(c, MLabel(id = ok))
    val fresh = newLocal(c, arrTy)
    emit(c, MLdloc(slot = count))
    emit(c, MNewarr(typeToken = tok))
    emit(c, MStloc(slot = fresh))
    emitSliceCopy(c, el, recv, start, count, fresh, zero)
    emit(c, MLdloc(slot = fresh))
    return true
  }
  false
}

func lowerSliceLit(c: in LCtx, el: in MsilType, elems: in List[TExpr]): Unit {
  val tok = arrayElemTok(c.env, el)
  emit(c, MLdcI4(v = elems.count))
  emit(c, MNewarr(typeToken = tok))
  var i = 0
  for v in elems {
    emit(c, MDup)
    emit(c, MLdcI4(v = i))
    lowerElem(c, el, v, 3)
    // `stelem.i2` and `stelem.i1` pair with the `ldelem.u2` and `ldelem.u1` of `emitSliceLdelem`; a slice is never written
    // through (docs/01 section 2), so a literal is the only store.
    emitSliceStelem(c, el)
    i = i + 1
  }
}

/// A tuple is the AST lowering's `Lyric.Internal.LyricTuple`, a `List<object>` holding each element boxed (D1136).
func lowerTuple(c: in LCtx, e: in TExpr, elems: in List[TExpr]): Unit {
  match msilTyOf(c.env, e.ty) {
    case Some(MTuple(tys)) -> {
      if tys.count != elems.count {
        fail(c, "a tuple whose arity is not its type's")
        return
      }
      emit(c, MNewobjByName(className = tupleClassFqn()))
      var i = 0
      for v in elems {
        match msilTyOf(c.env, v.ty) {
          case Some(t) -> if t != tys[i] { fail(c, "a tuple element whose type is not the tuple's"); return }
          case None -> {
            fail(c, "a tuple element of type " + showTy(c, v.ty))
            return
          }
        }
        emit(c, MDup)
        lowerExprAhead(c, v, 2)
        if isNever(v.ty) {
          // An element that never exists (`(Err(error = e)?, 1)`) ends the path; nothing is boxed or added (D1453).
          if not isDead(c) {
            emit(c, MLdNull)
            emit(c, MThrow)
          }
        } else {
          emitBoxForErased(c, tys[i])
          emit(c, MListOp(op = LoAdd, elemTy = MObject))
        }
        i = i + 1
      }
    }
    case _ -> fail(c, "a tuple of type " + showTy(c, e.ty))
  }
}

/// The class of a tuple value (`buildTupleClassMsil`).
func tupleClassFqn(): String = "Lyric.Internal.LyricTuple"

func lowerListLit(c: in LCtx, e: in TExpr, elems: in List[TExpr]): Unit {
  match e.ty {
    case TSlice(_) -> match sliceElemTy(c.env, e.ty) {
      case Some(sel) -> {
        lowerSliceLit(c, sel, elems)
        return
      }
      case None -> match sliceListElemTy(c.env, e.ty) {
        case Some(MClassRef(code, f)) -> {
          // A host class (`Task`, `Object`) is passed to host members as a genuine `T[]`: a `List<T>` built element by element, then `ToArray()`.
          val el = MClassRef(typeRefCode = code, clrFqn = f)
          emit(c, MListOp(op = LoCtor, elemTy = el))
          for v in elems {
            emit(c, MDup)
            lowerElem(c, el, v, 2)
            emit(c, MListOp(op = LoAdd, elemTy = el))
          }
          emit(c, MListOp(op = LoToArray, elemTy = el))
          return
        }
        case Some(el) -> {
          emit(c, MListOp(op = LoCtor, elemTy = MObject))
          for v in elems {
            emit(c, MDup)
            lowerElem(c, el, v, 2)
            emit(c, MListOp(op = LoAdd, elemTy = MObject))
          }
          return
        }
        case None -> {
          fail(c, "a slice literal of type " + showTy(c, e.ty))
          return
        }
      }
    }
    case _ -> ()
  }
  val el = match listElemTy(c.env, e.ty) {
    case Some(el) -> el
    case None -> {
      fail(c, "a list literal of type " + showTy(c, e.ty))
      return
    }
  }
  emit(c, MListOp(op = LoCtor, elemTy = el))
  for v in elems {
    emit(c, MDup)
    lowerElem(c, el, v, 2)
    emit(c, MListOp(op = LoAdd, elemTy = el))
  }
}

func lowerIndex(c: in LCtx, e: in TExpr, recv: in TExpr, idx: in TExpr, how: in IndexKind): Unit {
  match how {
    case IkSlice -> {
      match sliceListElemTy(c.env, recv.ty) {
        case Some(el) -> {
          match idx.ty {
            case TPrim(TPInt) -> ()
            case _ -> {
              fail(c, "a slice index that is not an Int")
              return
            }
          }
          match msilTyOf(c.env, e.ty) {
            case Some(t) -> if t != el { fail(c, "a slice element read whose type is not the slice's"); return }
            case None -> {
              fail(c, "a slice element read of type " + showTy(c, e.ty))
              return
            }
          }
          lowerExpr(c, recv)
          emit(c, MCastclass(typeToken = c.env.tokens.ilistCast))
          lowerExprAhead(c, idx, 1)
          emit(c, MCallvirt(methodToken = c.env.tokens.ilistGetItem))
          emitListSliceElem(c, el)
          return
        }
        case None -> ()
      }
      val el = match sliceElemTy(c.env, recv.ty) {
        case Some(el) -> el
        case None -> {
          fail(c, "an index of " + showTy(c, recv.ty))
          return
        }
      }
      match idx.ty {
        case TPrim(TPInt) -> ()
        case _ -> {
          fail(c, "a slice index that is not an Int")
          return
        }
      }
      match msilTyOf(c.env, e.ty) {
        case Some(t) -> if t != el { fail(c, "a slice element read whose type is not the slice's"); return }
        case None -> {
          fail(c, "a slice element read of type " + showTy(c, e.ty))
          return
        }
      }
      // The slice is a genuine array or a `List`-backed one (#2539): test which, with forward branches only, so the read is
      // valid with operands of an enclosing expression on the stack.
      val obj = newLocal(c, MObject)
      val ix = newLocal(c, MInt)
      val listL = freshLabel(c)
      val endL = freshLabel(c)
      lowerExpr(c, recv)
      emit(c, MStloc(slot = obj))
      lowerExprAhead(c, idx, 0)
      emit(c, MStloc(slot = ix))
      emit(c, MLdloc(slot = obj))
      emit(c, MIsinst(typeToken = arraySpecTok(c.env, el)))
      emit(c, MBrFalse(label = listL))
      emit(c, MLdloc(slot = obj))
      emit(c, MCastclass(typeToken = arraySpecTok(c.env, el)))
      emit(c, MLdloc(slot = ix))
      emitSliceLdelem(c, el)
      emit(c, MBr(label = endL))
      emit(c, MLabel(id = listL))
      emit(c, MLdloc(slot = obj))
      emit(c, MCastclass(typeToken = c.env.tokens.ilistCast))
      emit(c, MLdloc(slot = ix))
      emit(c, MCallvirt(methodToken = c.env.tokens.ilistGetItem))
      emitObjectToElem(c, el)
      emit(c, MLabel(id = endL))
    }
    case IkList -> {
      val el = match listElemTy(c.env, recv.ty) {
        case Some(el) -> el
        case None -> {
          fail(c, "an index of " + showTy(c, recv.ty))
          return
        }
      }
      match idx.ty {
        case TPrim(TPInt) -> ()
        case _ -> {
          fail(c, "a list index that is not an Int")
          return
        }
      }
      val unitRead = isUnitTy(e.ty) and el == MObject
      match msilTyOf(c.env, e.ty) {
        case Some(t) -> if t != el and not unitRead { fail(c, "a list element read whose type is not the list's"); return }
        case None -> {
          fail(c, "a list element read of type " + showTy(c, e.ty))
          return
        }
      }
      lowerExpr(c, recv)
      lowerExprAhead(c, idx, 1)
      emit(c, MListOp(op = LoGetItem, elemTy = el))
      if unitRead {
        emit(c, MPop)
      }
    }
    case IkMap -> {
      val kv = match mapTys(c.env, recv.ty) {
        case Some(kv) -> kv
        case None -> {
          fail(c, "an index of " + showTy(c, recv.ty))
          return
        }
      }
      val unitMapRead = isUnitTy(e.ty) and kv[1] == MObject
      val readTy = match msilTyOf(c.env, e.ty) {
        case Some(t) -> t
        case None -> {
          fail(c, "a map element read of type " + showTy(c, e.ty))
          return
        }
      }
      // A map with a tuple in a position holds `object` (`mapElemTys`, D1466); the value is narrowed after it is read.
      val narrow = not unitMapRead and kv[1] == MObject and readTy != MObject
      if readTy != kv[1] and not unitMapRead and not narrow {
        fail(c, "a map element read whose type is not the map's")
        return
      }
      lowerExpr(c, recv)
      lowerElem(c, kv[0], idx, 1)
      emit(c, MDictOp(op = DoGetItem, keyTy = kv[0], valTy = kv[1]))
      if unitMapRead {
        emit(c, MPop)
      } else if narrow {
        emitUnboxFromErased(c, readTy)
      }
    }
    case IkString -> {
      if c.env.tokens.stringGetChars == 0 or c.env.tokens.indexOorCtor == 0 {
        fail(c, "an index of a String")
        return
      }
      match idx.ty {
        case TPrim(TPInt) -> ()
        case _ -> {
          fail(c, "a string index that is not an Int")
          return
        }
      }
      match e.ty {
        case TPrim(TPChar) -> ()
        case _ -> {
          fail(c, "a string index whose result is not a Char")
          return
        }
      }
      // A surrogate half is not a `Char` (docs/01 section 2.1): the unit read fails like an index out of range does.
      val okL = freshLabel(c)
      lowerExpr(c, recv)
      lowerExprAhead(c, idx, 1)
      emit(c, MCallvirt(methodToken = c.env.tokens.stringGetChars))
      emit(c, MDup)
      emit(c, MLdcI4(v = 55296))
      emit(c, MSub)
      emit(c, MLdcI4(v = 2048))
      emit(c, MClt_Un)
      emit(c, MBrFalse(label = okL))
      emit(c, MLdStr(token = c.env.internString(c.env.tokens.surrogateIndexMsg)))
      emit(c, MNewobj(ctorToken = c.env.tokens.indexOorCtor))
      emit(c, MThrow)
      emit(c, MLabel(id = okL))
      c.dead[0] = false
    }
    case IkBuffer -> lowerBufferIndex(c, e, recv, idx)
    case IkArray -> {
      val el = match listElemTy(c.env, recv.ty) {
        case Some(el) -> el
        case None -> {
          fail(c, "an index of " + showTy(c, recv.ty))
          return
        }
      }
      val n = match arrayLenIn(c, recv.ty) {
        case Some(n) -> n
        case None -> {
          fail(c, "an index of an array whose length the type does not fix")
          return
        }
      }
      val wide = match arrayIndexWide(idx.ty) {
        case Some(w) -> w
        case None -> {
          fail(c, "an array index of type " + showTy(c, idx.ty))
          return
        }
      }
      match msilTyOf(c.env, e.ty) {
        case Some(t) -> if t != el { fail(c, "an array element read whose type is not the array's"); return }
        case None -> {
          fail(c, "an array element read of type " + showTy(c, e.ty))
          return
        }
      }
      lowerExpr(c, recv)
      lowerExprAhead(c, idx, 1)
      emitArrayIndexCheckAs(c, n, wide, isULongTy(idx.ty))
      emit(c, MListOp(op = LoGetItem, elemTy = el))
    }
    case _ -> fail(c, "an index of this kind")
  }
}

/// `for x in list { body }`: the list is read once, then each element by index, as the AST lowering's loop does.
func lowerForList(
  c: in LCtx,
  label: in Option[String],
  pat: in TPat,
  iter: in TExpr,
  el: in MsilType,
  buffer: in Bool,
  body: in TExpr,
): Unit {
  val listTy = if buffer {
    MConcreteList(elemTy = el)
  } else {
    match msilTyOf(c.env, iter.ty) {
      case Some(t) -> t
      case None -> return
    }
  }
  val listSlot = newLocal(c, listTy)
  val idx = newLocal(c, MInt)
  lowerExpr(c, iter)
  if buffer {
    // The handle is marked as shared first, so a write to the buffer inside the body takes a private storage and does not reach the
    // loop, which reads the storage it held when it began.
    val h = newLocal(c, MConcreteList(elemTy = MConcreteList(elemTy = el)))
    emit(c, MStloc(slot = h))
    emitBufferMark(c, el, h)
    emit(c, MLdloc(slot = h))
    emitBufferStorage(c, el)
  }
  emit(c, MStloc(slot = listSlot))
  emit(c, MLdcI4(v = 0))
  emit(c, MStloc(slot = idx))
  val head = freshLabel(c)
  val cont = freshLabel(c)
  val done = freshLabel(c)
  c.loops.add(
    LoopLabels(
      label = label,
      breakLabel = done,
      continueLabel = cont,
      tryDepth = c.tryDepth[0],
      finallyDepth = c.inFinally[0]
    )
  )
  emitBackLabel(c, head)
  emit(c, MLdloc(slot = idx))
  emit(c, MLdloc(slot = listSlot))
  emit(c, MListOp(op = LoGetCount, elemTy = el))
  emit(c, MBrGe(label = done))
  match pat.kind {
    case TpWild -> ()
    case TpBind(decl, None) -> {
      match msilTyOf(c.env, decl.ty) {
        case Some(t) -> if t != el { fail(c, "a for loop variable whose type is not the list's"); return }
        case None -> {
          fail(c, "a for loop variable of type " + showTy(c, decl.ty))
          return
        }
      }
      val ix = declareLocal(c, decl.id, el)
      emit(c, MLdloc(slot = listSlot))
      emit(c, MLdloc(slot = idx))
      emit(c, MListOp(op = LoGetItem, elemTy = el))
      emit(c, MStloc(slot = ix))
    }
    // An irrefutable tuple or record pattern: the element into a local, then the pattern's bindings.
    case _ -> {
      if not irrefutable(pat) {
        fail(c, "a for loop pattern")
        return
      }
      val tmp = newLocal(c, el)
      emit(c, MLdloc(slot = listSlot))
      emit(c, MLdloc(slot = idx))
      emit(c, MListOp(op = LoGetItem, elemTy = el))
      emit(c, MStloc(slot = tmp))
      lowerPatTest(c, pat, tmp, el, freshLabel(c))
    }
  }
  lowerExpr(c, body)
  popValue(c, body.ty)
  c.targets.add(cont, true)
  emit(c, MLabel(id = cont))
  emit(c, MLdloc(slot = idx))
  emit(c, MLdcI4(v = 1))
  emit(c, MAdd)
  emit(c, MStloc(slot = idx))
  emit(c, MBr(label = head))
  target(c, head)
  emit(c, MLabel(id = done))
  c.loops.removeAt(c.loops.count - 1)
}

/// `for x in host { body }` over a host collection that is neither a `List` nor a slice (a `Dictionary`'s key view, a `HashSet`,
/// `File.ReadLines`): the untyped `IEnumerable` protocol of the AST lowering's `emitIEnumerableProtocolForMsil`, `GetEnumerator`,
/// then `MoveNext` and `get_Current` cast to the loop variable's type in a `try` whose `finally` disposes the enumerator when it is
/// `IDisposable` (D1146).  In an async function the enumerator and the unwinding flag are saved like any local read after a suspension,
/// and Pass 1's reservation for a collection loop (`forCollectionAwaitFieldsUpperBoundMsil`) covers them (D1439).
func lowerForHost(c: in LCtx, label: in Option[String], pat: in TPat, iter: in TExpr, body: in TExpr): Unit {
  if c.env.tokens.ienumerableCast == 0 {
    fail(c, "a for loop over " + showTy(c, iter.ty))
    return
  }
  if c.pending[0] > 0 {
    fail(c, "a for loop over a host collection with operands on the evaluation stack")
    return
  }
  val el = match pat.kind {
    case TpWild -> MObject
    case TpBind(decl, None) -> match msilTyOf(c.env, decl.ty) {
      case Some(t) -> t
      case None -> {
        fail(c, "a for loop variable of type " + showTy(c, decl.ty))
        return
      }
    }
    // An irrefutable tuple or record pattern destructures each element (D1442).
    case _ -> if irrefutable(pat) {
      match msilTyOf(c.env, pat.ty) {
        case Some(t) -> t
        case None -> {
          fail(c, "a for loop pattern of type " + showTy(c, pat.ty))
          return
        }
      }
    } else {
      fail(c, "a for loop pattern")
      return
    }
  }
  val enumSlot = newLocal(c, c.env.tokens.ienumeratorTy)
  val unwinding = newLocal(c, MInt)
  lowerExpr(c, iter)
  emit(c, MCastclass(typeToken = c.env.tokens.ienumerableCast))
  emit(c, MCallvirt(methodToken = c.env.tokens.ienumerableGetEnumerator))
  emit(c, MStloc(slot = enumSlot))
  emit(c, MLdcI4(v = 0))
  emit(c, MStloc(slot = unwinding))
  lowerEnumLoop(
    c,
    label,
    pat,
    el,
    enumSlot,
    unwinding,
    body,
    { cc: LCtx ->
      emit(cc, MLdloc(slot = enumSlot))
      emit(cc, MCallvirt(methodToken = cc.env.tokens.ienumeratorMoveNext))
    },
    { cc: LCtx ->
      emit(cc, MLdloc(slot = enumSlot))
      emit(cc, MCallvirt(methodToken = cc.env.tokens.ienumeratorGetCurrent))
      match el {
        // The host's own `Object` is what the protocol yields: no cast.
        case MClassRef(_, "System.Object") -> ()
        case _ -> emitUnboxFromErased(cc, el)
      }
    },
    { cc: LCtx -> val disp = newLocal(cc, MObject); emitDisposeEnumerator(cc, enumSlot, disp) }
  )
}

/// The loop of a `for` over an enumerator held in `enumSlot` (`unwinding` is its exception flag, zero on entry): `moveNext` leaves
/// the `Bool` of the next step, `current` leaves the element as the loop variable's type `el`, and `dispose` disposes the enumerator.
/// The loop is a protected region: a fault handler flags an exception in flight and the `finally` disposes (D1146).
func lowerEnumLoop(
  c: in LCtx,
  label: in Option[String],
  pat: in TPat,
  el: in MsilType,
  enumSlot: in Int,
  unwinding: in Int,
  body: in TExpr,
  moveNext: in (LCtx) -> Unit,
  current: in (LCtx) -> Unit,
  dispose: in (LCtx) -> Unit,
): Unit {
  val tryStart = freshLabel(c)
  val after = freshLabel(c)
  emit(c, MLabel(id = tryStart))
  val mark = regionMark(c)
  val bodyAt = c.insns.count
  c.tryDepth[0] = c.tryDepth[0] + 1
  val head = freshLabel(c)
  val cont = freshLabel(c)
  val done = freshLabel(c)
  c.loops.add(
    LoopLabels(
      label = label,
      breakLabel = done,
      continueLabel = cont,
      tryDepth = c.tryDepth[0],
      finallyDepth = c.inFinally[0]
    )
  )
  emitBackLabel(c, head)
  moveNext(c)
  emit(c, MBrFalse(label = done))
  match pat.kind {
    case TpBind(decl, None) -> {
      val ix = declareLocal(c, decl.id, el)
      current(c)
      emit(c, MStloc(slot = ix))
    }
    case TpWild -> ()
    // An irrefutable tuple or record pattern: the element into a local, then the pattern's bindings.
    case _ -> {
      val tmp = newLocal(c, el)
      current(c)
      emit(c, MStloc(slot = tmp))
      lowerPatTest(c, pat, tmp, el, freshLabel(c))
    }
  }
  lowerExpr(c, body)
  popValue(c, body.ty)
  c.targets.add(cont, true)
  emit(c, MLabel(id = cont))
  emit(c, MBr(label = head))
  target(c, head)
  emit(c, MLabel(id = done))
  c.dead[0] = false
  c.loops.removeAt(c.loops.count - 1)
  c.tryDepth[0] = c.tryDepth[0] - 1
  closeRegion(c, mark, bodyAt, tryStart)
  leaveTo(c, after)
  // A fault handler flags an exception in flight; the `finally` then disposes inside a `try`/`catch` that swallows what `Dispose` throws,
  // so the loop's own exception reaches the caller (the AST lowering's `endForDisposeRegionMsil`, ECMA-334 section 13.9.5).
  val faultStart = freshLabel(c)
  val faultEnd = freshLabel(c)
  beginHandler(c, faultStart)
  emit(c, MLdcI4(v = 1))
  emit(c, MStloc(slot = unwinding))
  emit(c, MEndfinally)
  c.dead[0] = true
  emit(c, MLabel(id = faultEnd))
  emit(
    c,
    MEHClause(
      flags = 4,
      tryStart = tryStart,
      tryEnd = faultStart,
      handlerStart = faultStart,
      handlerEnd = faultEnd,
      catchToken = 0
    )
  )
  val finStart = freshLabel(c)
  val finEnd = freshLabel(c)
  val suppressTry = freshLabel(c)
  val suppressCatch = freshLabel(c)
  val suppressEnd = freshLabel(c)
  val disposed = freshLabel(c)
  beginHandler(c, finStart)
  // A loop whose body suspends is left by the suspending `leave` too: the enumerator is disposed only while the state is negative, that is,
  // when the loop ends or unwinds (D1088, as `lowerFinallyHandler`).
  var skip = -1
  if regionHasAwait(c, mark) {
    skip = freshLabel(c)
    emit(c, MLdarg(slot = 0))
    emit(c, MLdfldByName(ownerFqn = c.aw[0].env.smFqn, fieldName = stateFieldOf(c)))
    emit(c, MLdcI4(v = 0))
    emit(c, MClt)
    emit(c, MBrFalse(label = skip))
  }
  emit(c, MLdloc(slot = unwinding))
  emit(c, MBrTrue(label = suppressTry))
  dispose(c)
  emit(c, MBr(label = disposed))
  emit(c, MLabel(id = suppressTry))
  c.dead[0] = false
  dispose(c)
  emit(c, MLeave(label = disposed))
  beginHandler(c, suppressCatch)
  emit(c, MPop)
  emit(c, MLeave(label = disposed))
  emit(c, MLabel(id = suppressEnd))
  emit(
    c,
    MEHClause(
      flags = 0,
      tryStart = suppressTry,
      tryEnd = suppressCatch,
      handlerStart = suppressCatch,
      handlerEnd = suppressEnd,
      catchToken = c.env.tokens.exceptionType
    )
  )
  emit(c, MLabel(id = disposed))
  c.dead[0] = false
  if skip >= 0 {
    target(c, skip)
    emit(c, MLabel(id = skip))
  }
  emit(c, MEndfinally)
  c.dead[0] = true
  emit(c, MLabel(id = finEnd))
  emit(
    c,
    MEHClause(
      flags = 2,
      tryStart = tryStart,
      tryEnd = finStart,
      handlerStart = finStart,
      handlerEnd = finEnd,
      catchToken = 0
    )
  )
  emit(c, MLabel(id = after))
}

/// The callee of `iter` when it is a call of an async generator (`for x in gen(args)`): the AST lowering registers such a function as
/// returning `MIAsyncEnumerable`, the TIR types the call as the element.
func generatorLoop(c: in LCtx, iter: in TExpr): Option[TirCallee] {
  match iter.kind {
    case XCall(callee, _) -> match callee {
      case Direct(sym, typeArgs) -> {
        if typeArgs.count > 0 {
          return None
        }
        val known = match mapGet(c.env.callees, sym.id) {
          case Some(cl) -> Some(value = cl)
          case None -> match c.env.externOf(sym.id) { case ExCallee(cl) -> Some(value = cl); case _ -> None }
        }
        match known {
          case Some(cl) -> match cl.ret { case MIAsyncEnumerable(_) -> Some(value = cl); case _ -> None }
          case None -> None
        }
      }
      case _ -> None
    }
    case _ -> None
  }
}

/// `for x in gen(args) { body }` over an async generator in a plain function, as the AST lowering's `emitCollectionForMsil`: the
/// generator object is asked for its enumerator, each step blocks on `MoveNextAsync().get_Result()`, and the enumerator is disposed
/// (its pending `finally` blocks run) whichever way the loop is left.  In an async function the enumerator is saved across a suspension of
/// the body like any other local (D1439).
func lowerForGenerator(
  c: in LCtx,
  label: in Option[String],
  pat: in TPat,
  iter: in TExpr,
  cl: in TirCallee,
  body: in TExpr,
): Unit {
  val args = match iter.kind { case XCall(_, a) -> a; case _ -> newList() }
  val gt = match c.env.genLoops {
    case Some(g) -> g.build(0)
    case None -> {
      fail(c, "a for loop over an async generator")
      return
    }
  }
  val te = match c.env.tasks {
    case Some(t) -> t
    case None -> {
      fail(c, "a for loop over an async generator")
      return
    }
  }
  if c.pending[0] > 0 {
    fail(c, "a for loop over an async generator with operands on the evaluation stack")
    return
  }
  val genEl = match cl.ret { case MIAsyncEnumerable(e) -> e; case _ -> MObject }
  val el = match pat.kind {
    case TpWild -> genEl
    case TpBind(decl, None) -> match msilTyOf(c.env, decl.ty) {
      case Some(t) -> t
      case None -> {
        fail(c, "a for loop variable of type " + showTy(c, decl.ty))
        return
      }
    }
    case _ -> if irrefutable(pat) {
      match msilTyOf(c.env, pat.ty) {
        case Some(t) -> t
        case None -> {
          fail(c, "a for loop pattern of type " + showTy(c, pat.ty))
          return
        }
      }
    } else {
      fail(c, "a for loop pattern")
      return
    }
  }
  if el != genEl {
    fail(c, "a for loop over an async generator whose element type is not the loop variable's")
    return
  }
  val awTy = match te.awaiterTy(gt.taskTy) {
    case Some(t) -> t
    case None -> {
      fail(c, "an awaiter of this task type")
      return
    }
  }
  val genSlot = newLocal(c, MObject)
  val enumSlot = newLocal(c, MObject)
  val unwinding = newLocal(c, MInt)
  val ctSlot = newLocalRaw(c, gt.ctTy)
  val vtSlot = newLocalRaw(c, gt.vtBoolTy)
  val dispVt = newLocalRaw(c, gt.vtTy)
  val dispAw = newLocalRaw(c, awTy)
  lowerKnownCallWith(c, iter, cl, args, false)
  emit(c, MStloc(slot = genSlot))
  emit(c, MLdloca(slot = ctSlot))
  emit(c, MInitobj(typeToken = gt.ctInit))
  emit(c, MLdloc(slot = genSlot))
  emit(c, MCastclass(typeToken = gt.iaeCast))
  emit(c, MLdloc(slot = ctSlot))
  emit(c, MCallvirt(methodToken = gt.getEnumerator))
  emit(c, MStloc(slot = enumSlot))
  emit(c, MLdcI4(v = 0))
  emit(c, MStloc(slot = unwinding))
  lowerEnumLoop(
    c,
    label,
    pat,
    el,
    enumSlot,
    unwinding,
    body,
    { cc: LCtx ->
      emit(cc, MLdloc(slot = enumSlot))
      emit(cc, MCastclass(typeToken = gt.iaetCast))
      emit(cc, MCallvirt(methodToken = gt.moveNext))
      emit(cc, MStloc(slot = vtSlot))
      emit(cc, MLdloca(slot = vtSlot))
      emit(cc, MCall(methodToken = gt.vtResult))
    },
    { cc: LCtx ->
      emit(cc, MLdloc(slot = enumSlot))
      emit(cc, MCastclass(typeToken = gt.iaetCast))
      emit(cc, MCallvirt(methodToken = gt.getCurrent))
      emitUnboxFromErased(cc, el)
    },
    { cc: LCtx ->
      emit(cc, MLdloc(slot = enumSlot))
      emit(cc, MCastclass(typeToken = gt.asyncDisposableCast))
      emit(cc, MCallvirt(methodToken = gt.disposeAsync))
      emit(cc, MStloc(slot = dispVt))
      emit(cc, MLdloca(slot = dispVt))
      emit(cc, MCall(methodToken = gt.asTask))
      te.emitGetAwaiter(cc.insns, gt.taskTy)
      emit(cc, MStloc(slot = dispAw))
      emit(cc, MLdloca(slot = dispAw))
      te.emitGetResult(cc.insns, awTy)
    }
  )
}

/// Disposes the enumerator in `enumSlot` when it is `IDisposable`; `disp` holds the `isinst` result.
func emitDisposeEnumerator(c: in LCtx, enumSlot: in Int, disp: in Int): Unit {
  val skip = freshLabel(c)
  emit(c, MLdloc(slot = enumSlot))
  emit(c, MIsinst(typeToken = c.env.tokens.idisposableCast))
  emit(c, MStloc(slot = disp))
  emit(c, MLdloc(slot = disp))
  emit(c, MBrFalse(label = skip))
  emit(c, MLdloc(slot = disp))
  emit(c, MCastclass(typeToken = c.env.tokens.idisposableCast))
  emit(c, MCallvirt(methodToken = c.env.tokens.idisposableDispose))
  emit(c, MLabel(id = skip))
  c.dead[0] = false
}

/// The element of a slice at `idx` on the stack: the erased `List` form is read through `IList`, a genuine array by `ldelem`.
func emitSliceElemAt(c: in LCtx, el: in MsilType, listBacked: in Bool, arrSlot: in Int, idx: in Int): Unit {
  emit(c, MLdloc(slot = arrSlot))
  if listBacked {
    emit(c, MCastclass(typeToken = c.env.tokens.ilistCast))
    emit(c, MLdloc(slot = idx))
    emit(c, MCallvirt(methodToken = c.env.tokens.ilistGetItem))
    emitListSliceElem(c, el)
  } else {
    emit(c, MLdloc(slot = idx))
    emitSliceLdelem(c, el)
  }
}

/// `for x in slice { body }` over a `T[]` array: by index up to the array's length, each element read once.  With `listBacked`
/// the slice is the `List<object>` of `sliceListElemTy`: read through `IList`, its count taken once.
func lowerForSlice(
  c: in LCtx,
  label: in Option[String],
  pat: in TPat,
  iter: in TExpr,
  el: in MsilType,
  listBacked: in Bool,
  body: in TExpr,
): Unit {
  val arrSlot = newLocal(c, if listBacked { MObject } else { MArray(elemTy = el) })
  val idx = newLocal(c, MInt)
  val cnt = if listBacked { newLocal(c, MInt) } else { 0 - 1 }
  lowerExpr(c, iter)
  if listBacked {
    emit(c, MStloc(slot = arrSlot))
    emit(c, MLdloc(slot = arrSlot))
    emit(c, MCastclass(typeToken = c.env.tokens.ilistCast))
    emit(c, MCallvirt(methodToken = c.env.tokens.icollGetCount))
    emit(c, MStloc(slot = cnt))
  } else {
    narrowSliceInto(c, el, arrSlot)
  }
  emit(c, MLdcI4(v = 0))
  emit(c, MStloc(slot = idx))
  val head = freshLabel(c)
  val cont = freshLabel(c)
  val done = freshLabel(c)
  c.loops.add(
    LoopLabels(
      label = label,
      breakLabel = done,
      continueLabel = cont,
      tryDepth = c.tryDepth[0],
      finallyDepth = c.inFinally[0]
    )
  )
  emitBackLabel(c, head)
  emit(c, MLdloc(slot = idx))
  if listBacked {
    emit(c, MLdloc(slot = cnt))
  } else {
    emit(c, MLdloc(slot = arrSlot))
    emit(c, MLdlen)
    emit(c, MConvI4)
  }
  emit(c, MBrGe(label = done))
  match pat.kind {
    case TpWild -> ()
    case TpBind(decl, None) -> {
      match msilTyOf(c.env, decl.ty) {
        case Some(t) -> if t != el { fail(c, "a for loop variable whose type is not the slice's"); return }
        case None -> {
          fail(c, "a for loop variable of type " + showTy(c, decl.ty))
          return
        }
      }
      val ix = declareLocal(c, decl.id, el)
      emitSliceElemAt(c, el, listBacked, arrSlot, idx)
      emit(c, MStloc(slot = ix))
    }
    // An irrefutable tuple or record pattern: the element into a local, then the pattern's bindings.
    case _ -> {
      if not irrefutable(pat) {
        fail(c, "a for loop pattern")
        return
      }
      val tmp = newLocal(c, el)
      emitSliceElemAt(c, el, listBacked, arrSlot, idx)
      emit(c, MStloc(slot = tmp))
      lowerPatTest(c, pat, tmp, el, freshLabel(c))
    }
  }
  lowerExpr(c, body)
  popValue(c, body.ty)
  c.targets.add(cont, true)
  emit(c, MLabel(id = cont))
  emit(c, MLdloc(slot = idx))
  emit(c, MLdcI4(v = 1))
  emit(c, MAdd)
  emit(c, MStloc(slot = idx))
  emit(c, MBr(label = head))
  target(c, head)
  emit(c, MLabel(id = done))
  c.loops.removeAt(c.loops.count - 1)
}

func lowerExpr(c: in LCtx, e: in TExpr): Unit {
  if c.failures.count > 0 {
    return
  }
  match e.kind {
    case XLit(lit) -> lowerLit(c, e, lit)
    // A `Unit` local is the binding of a `Unit` payload (D1161): it has no slot and reads as nothing.
    case XLocal(l) -> if hasValue(e.ty) { loadLocal(c, l) }
    case XCall(callee, args) -> lowerCall(c, e, callee, args)
    case XConvert(kind, inner) -> lowerConvert(c, e, kind, inner)
    case XShort(op, lhs, rhs) -> lowerShort(c, op, lhs, rhs)
    case XIf(cond, t, f) -> lowerIf(c, e, cond, t, f)
    case XBlock(stmts, tail) -> lowerBlockFrom(c, stmts, 0, tail)
    case XAwait(inner) -> lowerAwait(c, e, inner)
    case XYield(inner) -> lowerYield(c, inner)
    case XSpawn(inner) -> lowerSpawn(c, e, inner)
    case XAssign(place, op, value) -> lowerAssign(c, e.span, place, op, value)
    case XMatch(scrut, arms, _) -> lowerMatch(c, e, scrut, arms)
    case XInterp(parts) -> lowerInterp(c, parts)
    case XListLit(elems) -> lowerListLit(c, e, elems)
    case XTuple(elems) -> lowerTuple(c, e, elems)
    case XIndex(recv, idx, how) -> lowerIndex(c, e, recv, idx, how)
    case XConstruct(sym, fields) -> lowerConstruct(c, e, sym, fields)
    case XGlobal(sym, typeArgs) -> lowerGlobal(c, e, sym, typeArgs)
    case XField(recv, f) -> lowerField(c, e, recv, f)
    case XCopy(base, updates) -> lowerCopy(c, e, base, updates)
    case XArrayCopy(inner) -> lowerArrayCopy(c, inner)
    case XZeroValue(ty) -> lowerZeroValue(c, ty)
    case XLambda(ps, caps, body) -> lowerLambda(c, e, ps, caps, body)
    case XValueParam(_, _) -> lowerValueParam(c, e)
    case _ -> fail(c, "expression " + exprKindName(e))
  }
}

/// A read of a value parameter inside a member lowered for a per-length class: the class's value as a literal of the parameter's type.
func lowerValueParam(c: in LCtx, e: in TExpr): Unit {
  if c.env.valueBinding.count < 1 {
    fail(c, "a value parameter outside a class of its value")
    return
  }
  lowerExpr(
    c,
    TExpr(id = e.id, ty = e.ty, span = e.span, kind = XLit(lit = TLInt(value = c.env.valueBinding[0].toLong())))
  )
}

/// Which parameters of `f` are `out` or `inout`, passed as managed pointers (D1244).
pub func tirParamByRefs(f: in TFnDecl): List[Bool] {
  val r: List[Bool] = newList()
  for p in f.params {
    r.add(match p.mode { case TMIn -> false; case _ -> true })
  }
  r
}

/// Why a function with type parameters is not lowered: the erased member of a generic type that has type parameters of its own stays
/// beside the instances every call uses (D1320), which strict mode tolerates; any other generic function is an instance `Tir.Mono`
/// should have made.
func genericFnReason(f: in TFnDecl): String {
  if f.ownerParamCount > 0 and f.typeParams.count > f.ownerParamCount {
    "an erased member with type parameters of its own"
  } else {
    "a generic function"
  }
}

/// Why the instance `f` cannot be given a header from its TIR types: `""` when it can.
pub func tirInstanceHeaderProblem(env: in TirLowerEnv, f: in TFnDecl): String {
  if f.typeParams.count > 0 {
    return genericFnReason(f)
  }
  for p in f.params {
    match msilTyOf(env, p.local.ty) {
      // A `Unit` parameter is an `object` slot holding its `null` (D271, D1284); it cannot be passed by reference.
      case Some(MVoid) -> match p.mode {
        case TMIn -> ()
        case _ -> return "a Unit parameter that is not passed by value"
      }
      case Some(_) -> ()
      case None -> return "a parameter of type " + showTyEnv(env, p.local.ty)
    }
  }
  match msilTyOf(env, f.ret) {
    case Some(_) -> ""
    case None -> "a result of type " + showTyEnv(env, f.ret)
  }
}

/// The header of an owner instance (D1425): the instance of a free generic made at the parameters of the generic type `owner` (of `arity`
/// parameters), as a static method of a class generic over them.  `Err` names what keeps it from being one.
pub func tirOwnerInstanceSig(
  env: in TirLowerEnv, f: in TFnDecl, owner: in SymbolId, arity: in Int
): Result[TirSig, String] {
  if f.typeParams.count > 0 {
    return Err(error = genericFnReason(f))
  }
  if f.isAsync or f.isGenerator or f.externTarget != "" {
    return Err(error = "an owner instance that is async, a generator or an extern stub")
  }
  val savedOwners: List[Int] = newList()
  for o in env.genericOwners {
    savedOwners.add(o)
  }
  val savedArity: List[Int] = newList()
  for a in env.genericArity {
    savedArity.add(a)
  }
  env.genericOwners.clear()
  env.genericArity.clear()
  env.genericOwners.add(owner.id)
  env.genericArity.add(arity)
  var why = ""
  val ps: List[MsilType] = newList()
  for p in f.params {
    match p.mode {
      case TMIn -> ()
      case _ -> if why == "" { why = "an out or inout parameter of an owner instance" }
    }
    match msilTyOf(env, p.local.ty) {
      case Some(MVoid) -> if why == "" { why = "a Unit parameter" }
      case Some(t) -> ps.add(t)
      case None -> if why == "" { why = "a parameter of type " + showTyEnv(env, p.local.ty) }
    }
  }
  val ret = match msilTyOf(env, f.ret) {
    case Some(t) -> t
    case None -> {
      if why == "" {
        why = "a result of type " + showTyEnv(env, f.ret)
      }
      MVoid
    }
  }
  env.genericOwners.clear()
  env.genericArity.clear()
  for o in savedOwners {
    env.genericOwners.add(o)
  }
  for a in savedArity {
    env.genericArity.add(a)
  }
  if why != "" {
    Err(error = why)
  } else {
    Ok(value = TirSig(params = ps, ret = ret))
  }
}

/// The body of an owner instance (D1425): a static method of a class generic over the parameters of `owner`, lowered as a member of that type
/// is, with `TParam(owner, i)` the class's `!i`.
pub func lowerTirOwnerInstance(
  env: in TirLowerEnv, fn: in TFnDecl, sig: in TirSig, owner: in SymbolId, arity: in Int
): Result[TirBody, TirFallback] {
  val savedOwners: List[Int] = newList()
  for o in env.genericOwners {
    savedOwners.add(o)
  }
  val savedArity: List[Int] = newList()
  for a in env.genericArity {
    savedArity.add(a)
  }
  env.genericOwners.clear()
  env.genericArity.clear()
  env.genericOwners.add(owner.id)
  env.genericArity.add(arity)
  val r = lowerTirFunctionInner(env, fn, sig, false, None)
  env.genericOwners.clear()
  env.genericArity.clear()
  for o in savedOwners {
    env.genericOwners.add(o)
  }
  for a in savedArity {
    env.genericArity.add(a)
  }
  r
}

/// Lowers one function body.  `sig` is the signature the AST lowering gave the function: each parameter and the result of
/// the TIR must have the MSIL type it has there.
pub func lowerTirFunction(env: in TirLowerEnv, fn: in TFnDecl, sig: in TirSig): Result[TirBody, TirFallback] {
  lowerTirFunctionAs(env, fn, sig, false)
}

/// Lowers a function, or with `isMethod` an instance method: the first parameter is the receiver (argument 0, not in `sig`).
pub func lowerTirFunctionAs(
  env: in TirLowerEnv, fn: in TFnDecl, sig: in TirSig, isMethod: in Bool
): Result[TirBody, TirFallback] {
  lowerTirFunctionLocked(env, fn, sig, isMethod, None)
}

/// How the body of a protected member holds its instance's lock (docs/01 §7.5, #7363): `Monitor.Enter(this)`, the body in a `try` whose
/// `finally` wakes the waiters (`notify`: the type has a `when:` barrier) and exits the monitor, and the member's own barrier waited on
/// after its `requires:` checks (docs/08 §8.2).  The tokens are the `System.Threading.Monitor` MemberRefs.
pub record ProtLock {
  enterTok: Int
  exitTok: Int
  waitTok: Int
  pulseAllTok: Int
  notify: Bool
}

/// `lowerTirFunctionAs` for a member of a protected type when `plock` is given: the instance method holds the instance lock for its whole body.
pub func lowerTirFunctionLocked(
  env: in TirLowerEnv,
  fn: in TFnDecl,
  sig: in TirSig,
  isMethod: in Bool,
  plock: in Option[ProtLock],
): Result[TirBody, TirFallback] {
  // The owner state is saved and restored, not cleared: a lowering started while another is open (a lambda body, a nested member) must
  // leave the outer one's owners in place.
  val savedOwners: List[Int] = newList()
  for o in env.genericOwners {
    savedOwners.add(o)
  }
  val savedArity: List[Int] = newList()
  for a in env.genericArity {
    savedArity.add(a)
  }
  env.genericOwners.clear()
  env.genericArity.clear()
  // A member of a generic type or `impl` is written over the owner's parameters, which its receiver names.
  if isMethod and fn.ownerParamCount > 0 and fn.typeParams.count >= fn.ownerParamCount and fn.params.count > 0 {
    match fn.params[0].local.ty {
      case TNamed(_, rargs) -> {
        for a in rargs {
          match a {
            case TParam(o, _) -> env.genericOwners.add(o.id)
            case _ -> ()
          }
        }
        if env.genericOwners.count > 0 {
          // The per-length class of a value-generic type is generic over the type's type parameters alone (`Slots__V2` over `T`).
          env.genericArity.add(if env.valueBinding.count == 2 { fn.ownerParamCount - 1 } else { fn.ownerParamCount })
        }
      }
      case _ -> ()
    }
  }
  val r = lowerTirFunctionInner(env, fn, sig, isMethod, plock)
  env.genericOwners.clear()
  env.genericArity.clear()
  for o in savedOwners {
    env.genericOwners.add(o)
  }
  for a in savedArity {
    env.genericArity.add(a)
  }
  r
}

func lowerTirFunctionInner(
  env: in TirLowerEnv,
  fn: in TFnDecl,
  sig: in TirSig,
  isMethod: in Bool,
  plock: in Option[ProtLock],
): Result[TirBody, TirFallback] {
  val body = match fn.body {
    case Some(b) -> b
    case None -> return Err(error = TirFallback(sym = fn.sym, reason = "no body"))
  }
  // A member with type parameters of its own is a generic method (#9555): they are its `!!i`.
  val ownParams = if isMethod { fn.typeParams.count - fn.ownerParamCount } else { 0 }
  if fn.typeParams.count > 0 and env.genericOwners.count == 0 and ownParams <= 0 {
    return Err(error = TirFallback(sym = fn.sym, reason = genericFnReason(fn)))
  }
  val saved: List[MethodVars] = newList()
  for mv in env.methodVars {
    saved.add(mv)
  }
  env.methodVars.clear()
  if ownParams > 0 {
    env.methodVars.add(MethodVars(owner = fn.sym.id, base = fn.ownerParamCount, count = ownParams))
  }
  val r = lowerTirFunctionBody(env, fn, sig, isMethod, plock, body)
  env.methodVars.clear()
  for mv in saved {
    env.methodVars.add(mv)
  }
  r
}

func lowerTirFunctionBody(
  env: in TirLowerEnv,
  fn: in TFnDecl,
  sig: in TirSig,
  isMethod: in Bool,
  plock: in Option[ProtLock],
  body: in TExpr,
): Result[TirBody, TirFallback] {
  if fn.isGenerator {
    return Err(error = TirFallback(sym = fn.sym, reason = "an async generator"))
  }
  match refinedHazard(fn, true) {
    case Some(why) -> return Err(error = TirFallback(sym = fn.sym, reason = why))
    case None -> ()
  }
  // An `async` method of a record or an `impl` is a plain method on the AST path, its awaits blocking, so the plain lowering covers it when
  // the result type is the AST lowering's; an async function of the package is a state machine (`lowerTirAsync`).
  if fn.isAsync and not isMethod {
    return Err(error = TirFallback(sym = fn.sym, reason = "an async function"))
  }
  val hasClauses = fn.preconds.count > 0 or fn.postconds.count > 0 or fn.invariants.count > 0
  val hasBarrier = match fn.barrier { case Some(_) -> true; case None -> false }
  if (hasBarrier and not isSome(plock)) or (hasClauses and not env.contractsElaborated) {
    return Err(error = TirFallback(sym = fn.sym, reason = "a function with contracts"))
  }
  val retTy = match msilTyOf(env, fn.ret) {
    case Some(t) -> t
    case None -> return Err(error = TirFallback(sym = fn.sym, reason = "a result of type " + showTyEnv(env, fn.ret)))
  }
  // A reference result the AST lowering registers as `object` (a nullable `String` of an extern stub, a host `Task`) is the same reference.
  if retTy != sig.ret and not (sig.ret == MObject and isHostReference(retTy)) and not erasedMapAgrees(sig.ret, retTy) {
    return Err(
      error = TirFallback(
        sym = fn.sym,
        reason = "its result type " + msilTypeKey(retTy) + " differs from the AST lowering's " +
          msilTypeKey(sig.ret)
      )
    )
  }
  if fn.params.count != sig.params.count + (if isMethod { 1 } else { 0 }) {
    return Err(error = TirFallback(sym = fn.sym, reason = "its parameter count differs from the AST lowering's"))
  }
  val c = LCtx(
    env = env,
    fnSym = fn.sym,
    retTy = retTy,
    retTirTy = fn.ret,
    insns = newList(),
    locals = newList(),
    params = newMap(),
    localIx = newMap(),
    slotTys = newMap(),
    nextLabel = [0],
    failures = newList(),
    loops = newList(),
    dead = [false],
    targets = newMap(),
    tryDepth = [0],
    retSlot = [-1],
    epilogue = [-1],
    inFinally = [0],
    pending = [0],
    aw = newList(),
    lam = lamStateFor(env, body),
    localNames = declaredLocalNames(body)
  )
  // A write to a parameter of a range type is checked with the parameter's name as the subject, as one to a `var` is.
  for p in fn.params {
    c.localNames.add(p.local.id.id, p.local.name)
  }
  var pi = 0
  for p in fn.params {
    val byref = match p.mode { case TMIn -> false; case _ -> true }
    if byref and isMethod and pi == 0 {
      return Err(error = TirFallback(sym = fn.sym, reason = "an out or inout receiver"))
    }
    val mt = match msilTyOf(env, p.local.ty) {
      case Some(t) -> t
      case None -> return Err(error = TirFallback(sym = fn.sym, reason = "a parameter of type " + showTyEnv(env, p.local.ty)))
    }
    // A `Unit` parameter is an `object` of the signature (D271) that nothing reads: a read of a `Unit` local leaves nothing.
    val unitParam = match mt { case MVoid -> true; case _ -> false }
    if unitParam and (byref or (isMethod and pi == 0)) {
      return Err(error = TirFallback(sym = fn.sym, reason = "a Unit parameter that is not passed by value"))
    }
    if isMethod and pi == 0 {
      match mt {
        case MClass(_) -> ()
        case MGenericInstByName(_, _) -> ()
        case _ -> return Err(error = TirFallback(sym = fn.sym, reason = "a receiver that is not a class"))
      }
    } else if unitParam {
      if not isUnitSlotTy(sig.params[if isMethod { pi - 1 } else { pi }]) {
        return Err(
          error = TirFallback(
            sym = fn.sym,
            reason = "a Unit parameter that the AST lowering gives the type " +
              msilTypeKey(sig.params[if isMethod { pi - 1 } else { pi }])
          )
        )
      }
    } else if not byref and erasesTo(sig.params[if isMethod { pi - 1 } else { pi }], mt) and narrowableErasedResult(mt) {
      // A reference the AST lowering registers as `object` (a `List` of tuples, a closed generic class): narrowed to the TIR type in a local
      // the body reads in place of the argument.
      emit(c, MLdarg(slot = pi))
      emitUnboxFromErased(c, mt)
      val ix = newLocal(c, mt)
      emit(c, MStloc(slot = ix))
      c.localIx.add(p.local.id.id, ix)
      c.slotTys.add(p.local.id.id, mt)
      pi = pi + 1
      continue
    } else if byref and sig.params[if isMethod { pi - 1 } else { pi }] == MByRef(inner = MObject) and erasedByrefTemp(mt, MObject) {
      // The interface slot erases `Self` to `object&`: the parameter is the pointer as declared, and each load through it narrows to the class.
      c.erasedByref.add(p.local.id.id, mt)
      c.params.add(p.local.id.id, pi)
      c.slotTys.add(p.local.id.id, MByRef(inner = MObject))
      pi = pi + 1
      continue
    } else if mt != sig.params[if isMethod { pi - 1 } else { pi }] and not (byref and MByRef(inner = mt) == sig.params[if isMethod { pi - 1 } else { pi }]) {
      return Err(
        error = TirFallback(
          sym = fn.sym,
          reason = "a parameter type " + msilTypeKey(mt) + " that differs from the AST lowering's " +
            msilTypeKey(sig.params[if isMethod { pi - 1 } else { pi }])
        )
      )
    }
    c.params.add(p.local.id.id, pi)
    // An `out` or `inout` parameter is a managed pointer to the caller's place (D183): its slot type is the pointer.
    c.slotTys.add(p.local.id.id, if byref { MByRef(inner = mt) } else if unitParam { MObject } else { mt })
    pi = pi + 1
  }
  emitParamRangeGuards(c, fn)
  match fn.ret {
    case TRefined(_, _, _, _, _, _) -> registerResultChecks(c, body)
    case _ -> ()
  }
  match plock {
    case Some(l) -> finishLockedBody(c, fn, body, l)
    case None -> finishBody(c, body)
  }
  if c.failures.count > 0 {
    return Err(error = TirFallback(sym = fn.sym, reason = c.failures[0]))
  }
  for r in c.lam.records {
    if c.env.closures.containsKey(r.className) {
      c.env.closures.remove(r.className)
    }
    c.env.closures.add(r.className, r)
  }
  Ok(value = TirBody(insns = c.insns, locals = c.locals))
}

/// The end of the body of a protected member (`ProtLock`): the lock is taken, the body runs in a `try` (a `return` stashes its value and
/// leaves to the epilogue, as in any protected region) with the member's own `when:` barrier waited on after the entry checks, and the
/// `finally` wakes the waiters of the type's barriers and releases the lock on every way out, an exception included.
func finishLockedBody(c: in LCtx, fn: in TFnDecl, body: in TExpr, plock: in ProtLock): Unit {
  val after = freshLabel(c)
  c.epilogue[0] = after
  emit(c, MLdarg(slot = 0))
  emit(c, MCall(methodToken = plock.enterTok))
  val tryStart = freshLabel(c)
  val finStart = freshLabel(c)
  val finEnd = freshLabel(c)
  emit(c, MLabel(id = tryStart))
  c.tryDepth[0] = c.tryDepth[0] + 1
  match body.kind {
    case XBlock(stmts, tail) -> {
      var i = 0
      while i < fn.entryChecks and i < stmts.count and c.failures.count == 0 {
        lowerStmt(c, stmts[i])
        i = i + 1
      }
      emitBarrierWait(c, fn, plock)
      lowerBlockFrom(c, stmts, i, tail)
    }
    case _ -> {
      emitBarrierWait(c, fn, plock)
      lowerExpr(c, body)
    }
  }
  if hasValue(body.ty) {
    requireSameTyOrLiteral(c, body, c.retTirTy, "a result")
  }
  if c.failures.count > 0 {
    return
  }
  if not isDead(c) {
    if c.retTy != MVoid {
      if c.retSlot[0] < 0 {
        c.retSlot[0] = newLocal(c, c.retTy)
      }
      emit(c, MStloc(slot = c.retSlot[0]))
    }
    emit(c, MLeave(label = after))
  }
  c.tryDepth[0] = c.tryDepth[0] - 1
  emit(c, MLabel(id = finStart))
  if plock.notify {
    emit(c, MLdarg(slot = 0))
    emit(c, MCall(methodToken = plock.pulseAllTok))
  }
  emit(c, MLdarg(slot = 0))
  emit(c, MCall(methodToken = plock.exitTok))
  emit(c, MEndfinally)
  emit(c, MLabel(id = finEnd))
  emit(
    c,
    MEHClause(
      flags = 2,
      tryStart = tryStart,
      tryEnd = finStart,
      handlerStart = finStart,
      handlerEnd = finEnd,
      catchToken = 0
    )
  )
  c.dead[0] = false
  emit(c, MLabel(id = after))
  if c.retSlot[0] >= 0 {
    emit(c, MLdloc(slot = c.retSlot[0]))
  }
  emitRet(c)
}

/// `while not (barrier) { Monitor.Wait(this) }`: waiting releases the lock and blocks until a member's exit wakes the waiters.
func emitBarrierWait(c: in LCtx, fn: in TFnDecl, plock: in ProtLock): Unit {
  match fn.barrier {
    case None -> ()
    case Some(b) -> {
      val head = freshLabel(c)
      val done = freshLabel(c)
      emitBackLabel(c, head)
      c.targets.add(head, true)
      lowerExpr(c, b)
      emit(c, MBrTrue(label = done))
      emit(c, MLdarg(slot = 0))
      emit(c, MCall(methodToken = plock.waitTok))
      emit(c, MPop)
      emit(c, MBr(label = head))
      emit(c, MLabel(id = done))
    }
  }
}

/// The entry checks of the inline range parameters of the function, in declaration order and before the body, as the AST lowering's contract elaborator
/// writes them: `RangeViolated: <function> parameter <name> must be in <range>` (D1356).
func emitParamRangeGuards(c: in LCtx, fn: in TFnDecl): Unit {
  for p in fn.params {
    match p.local.ty {
      case TRefined(u, _, _, _, _, _) -> {
        val isIn = match p.mode { case TMIn -> true; case _ -> false }
        if isIn {
          match mapGet(c.params, p.local.id.id) {
            case Some(ix) -> match msilTyOf(c.env, u) {
              case Some(mt) -> {
                val tmp = newLocal(c, mt)
                emit(c, MLdarg(slot = ix))
                emit(c, MStloc(slot = tmp))
                emitRangeGuardOnSlot(c, tmp, p.local.ty, rangeOwnerOf(c) + " parameter " + p.local.name)
              }
              case None -> fail(c, "a range parameter of type " + showTy(c, p.local.ty))
            }
            case None -> fail(c, "a range parameter with no slot")
          }
        }
      }
      case _ -> ()
    }
  }
}

/// The key under which the subject of the check at a result position is recorded: a range check there reads `<function> result`, not a subject the
/// checker recorded for the span.
func resultCheckKey(c: in LCtx, e: in TExpr): String = "tail:" + toString(c.fnSym.id) + ":" + toString(e.id)

/// Records `<function> result` as the subject of the range checks the builder wrote at the value positions of the body's tail: the tail itself and, through
/// `if`, `match`, blocks and `unsafe`, the values of its branches (an explicit `return` names it itself).
func registerResultChecks(c: in LCtx, e: in TExpr): Unit {
  match e.kind {
    case XConvert(k, _) -> match k {
      case CvRangeCheck -> {
        val key = resultCheckKey(c, e)
        if not c.env.rangeSubjects.containsKey(key) {
          c.env.rangeSubjects.add(key, rangeOwnerOf(c) + " result")
        }
      }
      case _ -> ()
    }
    case XIf(_, t, el) -> {
      registerResultChecks(c, t)
      match el {
        case Some(x) -> registerResultChecks(c, x)
        case None -> ()
      }
    }
    case XMatch(_, arms, _) -> {
      for a in arms {
        registerResultChecks(c, a.body)
      }
    }
    case XBlock(_, tail) -> match tail { case Some(t) -> registerResultChecks(c, t); case None -> () }
    case XUnsafe(b) -> registerResultChecks(c, b)
    case _ -> ()
  }
}

/// Returns the value on the stack: a lambda boxes it as the `object` its erased delegate returns (D1104).
func emitRet(c: in LCtx): Unit {
  if c.lam.boxRet.count > 0 {
    emitBoxForErased(c, c.lam.boxRet[0])
  }
  emit(c, MRet)
}

/// The end of a body: its value is on the stack unless the body leaves, and the epilogue returns what `return`s inside
/// protected regions stashed.  A failure is left in `c.failures`.
func finishBody(c: in LCtx, body: in TExpr): Unit {
  lowerExpr(c, body)
  if hasValue(body.ty) {
    requireSameTyOrLiteral(c, body, c.retTirTy, "a result")
  }
  if c.failures.count > 0 {
    return
  }
  if not isDead(c) {
    emitRet(c)
  } else if c.insns.count > 0 {
    // A body whose end is dead code (the rest of an expression after a value that never exists, D1284) must not fall off the end of the
    // method: the last instruction is a terminator.
    match c.insns[c.insns.count - 1] {
      case MRet -> ()
      case MThrow -> ()
      case _ -> {
        emit(c, MLdNull)
        emit(c, MThrow)
      }
    }
  }
  if c.epilogue[0] >= 0 {
    emit(c, MLabel(id = c.epilogue[0]))
    if c.retSlot[0] >= 0 {
      emit(c, MLdloc(slot = c.retSlot[0]))
    }
    emitRet(c)
  }
}

/// The callee of an awaited call and the lowering of its arguments: the call leaves a `Task` (or, for a callee the code
/// generator resolves synchronously, the value itself) on the stack.  Returns the MSIL type left there.
func lowerAwaitOperand(c: in LCtx, e: in TExpr, inner: in TExpr): Option[MsilType] {
  match inner.kind {
    case XCall(callee, args) -> match callee {
      case Direct(sym, typeArgs) -> {
        if typeArgs.count > 0 {
          fail(c, "an await of a generic function")
          return None
        }
        val known = match mapGet(c.env.callees, sym.id) {
          case Some(cl) -> Some(value = cl)
          case None -> match c.env.externOf(sym.id) { case ExCallee(cl) -> Some(value = cl); case _ -> None }
        }
        match known {
          case None -> {
            fail(c, "an await of a function the code generator does not know: " + keyOfSym(c, sym))
            None
          }
          case Some(cl) -> {
            lowerKnownCallWith(c, inner, cl, args, false)
            Some(value = cl.ret)
          }
        }
      }
      case Interface(iface, ifaceArgs, method, typeArgs) -> {
        if ifaceArgs.count == 0 and typeArgs.count > 0 {
          val callee = match mapGet(c.env.callees, method.id) {
            case Some(cl) -> Some(value = cl)
            case None -> match c.env.externOf(method.id) { case ExCallee(cl) -> Some(value = cl); case _ -> None }
          }
          match callee {
            case None -> {
              fail(c, "an await of a generic method the code generator does not know: " + keyOfSym(c, method))
              return None
            }
            case Some(cl) -> match closedMethodCallee(c, cl, typeArgs) {
              case Some(closed) -> {
                lowerKnownCallWith(c, inner, closed, args, false)
                return Some(value = closed.ret)
              }
              case None -> return None
            }
          }
        }
        if ifaceArgs.count > 0 {
          fail(c, "an await of a call through a generic interface")
          return None
        }
        val known = match mapGet(c.env.callees, method.id) {
          case Some(cl) -> Some(value = cl)
          case None -> match c.env.externOf(method.id) { case ExCallee(cl) -> Some(value = cl); case _ -> None }
        }
        match known {
          case None -> {
            fail(c, "an await of an interface method the code generator does not know: " + keyOfSym(c, method))
            None
          }
          case Some(cl) -> {
            lowerKnownCallWith(c, inner, cl, args, false)
            Some(value = cl.ret)
          }
        }
      }
      case Indirect(fnValue) -> {
        match fnValue.ty {
          case TFunc(_, r, isAsync) -> if isAsync {
            lowerIndirectCall(c, inner, fnValue, args, true)
            msilTyOf(c.env, asyncResultTy(r))
          } else {
            fail(c, "an await of a call of a function value that is not async")
            None
          }
          case _ -> {
            fail(c, "an await of a call through a value of type " + showTy(c, fnValue.ty))
            None
          }
        }
      }
      case Extern(_) -> {
        fail(c, "an await of a host call")
        None
      }
      case _ -> {
        fail(c, "an await of a call of this kind")
        None
      }
    }
    case _ -> {
      // A handle of a spawned task: a local, a field or any other expression of the built-in `Task[T]` type.
      match inner.ty {
        case TNamed(sym, args) -> if sym.id == -1 and args.count == 1 {
          match msilTyOf(c.env, inner.ty) {
            case Some(t) -> {
              lowerExpr(c, inner)
              return Some(value = t)
            }
            case None -> ()
          }
        }
        case _ -> ()
      }
      fail(c, "an await of an operand that is not a call: of type " + showTy(c, inner.ty))
      None
    }
  }
}

/// `yield e` in an async generator: stash the boxed value in `__current`, record the resume state, complete the consumer's
/// `MoveNextAsync` task with `true` and leave MoveNext; the resume label is a target of the state switch (D1091).  A
/// resumed generator sets the state back to -1, and `DisposeAsync` resumes a suspended one in dispose mode, which leaves
/// to the completion epilogue so every enclosing `finally` runs.
func lowerYield(c: in LCtx, inner: in TExpr): Unit {
  if not isGenSm(c) {
    fail(c, "a yield outside an async generator")
    return
  }
  if c.pending[0] > 0 {
    fail(c, "a yield while operands are on the evaluation stack")
    return
  }
  val a = c.aw[0]
  val ge = match a.env.gen { case Some(g) -> g; case None -> return }
  if a.handlers[0] > 0 {
    fail(c, "a yield in a catch or finally body")
    return
  }
  val elemTy = match msilTyOf(c.env, inner.ty) {
    case Some(t) -> t
    case None -> {
      fail(c, "a yield of type " + showTy(c, inner.ty))
      return
    }
  }
  val idx = a.resumeLabels.count
  val resumeL = freshLabel(c)
  a.resumeLabels.add(resumeL)
  a.dispatch.add(resumeL)
  val sm = a.env.smFqn
  emit(c, MLdarg(slot = 0))
  lowerExprAhead(c, inner, 1)
  ge.box(c.insns, elemTy)
  emit(c, MStfldByName(ownerFqn = sm, fieldName = "__current"))
  emit(c, MLdarg(slot = 0))
  emit(c, MLdcI4(v = idx))
  emit(c, MStfldByName(ownerFqn = sm, fieldName = "_state"))
  ge.completeYield(c.insns)
  emit(c, MLeave(label = a.env.suspendLeave))
  target(c, resumeL)
  emit(c, MLabel(id = resumeL))
  c.dead[0] = false
  emit(c, MLdarg(slot = 0))
  emit(c, MLdcI4(v = -1))
  emit(c, MStfldByName(ownerFqn = sm, fieldName = "_state"))
  val runOn = freshLabel(c)
  emit(c, MLdarg(slot = 0))
  emit(c, MLdfldByName(ownerFqn = sm, fieldName = "_disposeMode"))
  emit(c, MBrFalse(label = runOn))
  emit(c, MLeave(label = a.env.normalDone))
  target(c, runOn)
  emit(c, MLabel(id = runOn))
  c.dead[0] = false
}

/// `await e` outside a state machine (a plain function, a test body): the awaiter's `GetResult` blocks the thread until the task
/// finishes, as `emitBlockingAwait` does (D1090).
func lowerBlockingAwait(c: in LCtx, e: in TExpr, inner: in TExpr): Unit {
  val te = match c.env.tasks {
    case Some(t) -> t
    case None -> {
      fail(c, "an await outside an async state machine")
      return
    }
  }
  val taskTy = match lowerAwaitOperand(c, e, inner) { case Some(t) -> t; case None -> return }
  if not te.isTask(taskTy) {
    match msilTyOf(c.env, e.ty) {
      case Some(rt) -> if rt != taskTy { fail(c, "an await whose result type is not the callee's") }
      case None -> fail(c, "an await result of type " + showTy(c, e.ty))
    }
    return
  }
  val resTy = te.taskResultTy(taskTy)
  // The checker types an await of a host `Task` as the task itself: the value is the completed task's, which nothing reads.
  var nullResult = false
  match msilTyOf(c.env, e.ty) {
    case Some(rt) -> if rt == taskTy and resTy == MVoid {
      nullResult = true
    } else if rt != resTy {
      fail(c, "an await whose result type " + msilTypeKey(rt) + " is not the task's " + msilTypeKey(resTy))
      return
    }
    case None -> {
      fail(c, "an await result of type " + showTy(c, e.ty))
      return
    }
  }
  val awTy = match te.awaiterTy(taskTy) {
    case Some(t) -> t
    case None -> {
      fail(c, "an awaiter of this task type")
      return
    }
  }
  te.emitGetAwaiter(c.insns, taskTy)
  val awLocal = newLocalRaw(c, awTy)
  emit(c, MStloc(slot = awLocal))
  emit(c, MLdloca(slot = awLocal))
  te.emitGetResult(c.insns, awTy)
  if nullResult {
    emit(c, MLdNull)
  }
}

/// `spawn e`: the call starts its task and the handle is the `Task` it returns; a callee that resolved synchronously is wrapped as
/// a completed task, as the AST lowering does (D1090).
func lowerSpawn(c: in LCtx, e: in TExpr, inner: in TExpr): Unit {
  val te = match c.env.tasks { case Some(t) -> t; case None -> { fail(c, "a spawn"); return } }
  // An operand that is not a call (`spawn if c { 1 } else { 2 }`) runs in place and its value is wrapped in a resolved task, as the AST
  // lowering does (D1453); a call is awaited by `lowerAwaitOperand` and a local of a `Task[T]` type is the handle itself.
  val notCall = match inner.kind { case XCall(_, _) -> false; case _ -> true }
  val taskTy = if notCall and not isTaskHandleTy(inner.ty) {
    match msilTyOf(c.env, inner.ty) {
      case Some(t) -> {
        lowerExpr(c, inner)
        t
      }
      case None -> {
        fail(c, "a spawn of an operand of type " + showTy(c, inner.ty))
        return
      }
    }
  } else {
    match lowerAwaitOperand(c, e, inner) {
      case Some(t) -> t
      case None -> return
    }
  }
  val handleTy = if te.isTask(taskTy) { taskTy } else { te.wrapResolved(c.insns, taskTy) }
  match msilTyOf(c.env, e.ty) {
    case Some(rt) -> if rt != handleTy { fail(c, "a spawn whose handle type is not the call's task") }
    case None -> fail(c, "a spawn of type " + showTy(c, e.ty))
  }
}

/// Whether `t` is the built-in `Task[T]` handle type of a spawn.
func isTaskHandleTy(t: in Ty): Bool {
  match t {
    case TNamed(sym, args) -> sym.id == -1 and args.count == 1
    case _ -> false
  }
}

/// `await e` in a state machine: the suspend and resume sequence of the AST lowering's `emitPhaseBAwait`, with the awaiter in
/// a field of its own, the state set to the await's index, and every local reloaded from its field on resume.
func lowerAwait(c: in LCtx, e: in TExpr, inner: in TExpr): Unit {
  // An async generator awaits by blocking, as its AST lowering does: it suspends only at a `yield`.
  if c.aw.count == 0 or isGenSm(c) {
    lowerBlockingAwait(c, e, inner)
    return
  }
  if c.pending[0] > 0 {
    fail(c, "an await while operands are on the evaluation stack")
    return
  }
  val a = c.aw[0]
  if a.handlers[0] > 0 {
    fail(c, "an await in a catch or finally body")
    return
  }
  val taskTy = match lowerAwaitOperand(c, e, inner) { case Some(t) -> t; case None -> return }
  if not a.env.isTask(taskTy) {
    // The callee resolved the value already (a blocking host call): nothing to await.
    match msilTyOf(c.env, e.ty) {
      case Some(rt) -> if rt != taskTy { fail(c, "an await whose result type is not the callee's") }
      case None -> fail(c, "an await result of type " + showTy(c, e.ty))
    }
    return
  }
  val resTy = a.env.taskResultTy(taskTy)
  // A task of `object` (a result the callee's registration erases) is narrowed to the closed type the checker gave the await.
  var awaitNarrow: Option[MsilType] = None
  var nullResult = false
  match msilTyOf(c.env, e.ty) {
    case Some(rt) -> if rt == taskTy and resTy == MVoid {
      nullResult = true
    } else if rt != resTy {
      if resTy == MObject and narrowableErasedResult(rt) {
        awaitNarrow = Some(value = rt)
      } else {
        fail(c, "an await whose result type " + msilTypeKey(rt) + " is not the task's " + msilTypeKey(resTy))
        return
      }
    }
    case None -> {
      fail(c, "an await result of type " + showTy(c, e.ty))
      return
    }
  }
  val awTy = match a.env.awaiterTy(taskTy) {
    case Some(t) -> t
    case None -> {
      fail(c, "an awaiter of this task type")
      return
    }
  }
  val n = a.resumeLabels.count
  val resumeL = freshLabel(c)
  a.resumeLabels.add(resumeL)
  a.dispatch.add(resumeL)
  val awFld = "__aw" + toString(n)
  a.fields.add(TirSmField(name = awFld, ty = awTy))
  val sm = a.env.smFqn
  val awLocal = newLocalRaw(c, awTy)
  val smLocal = newLocalRaw(c, MClass(sm))
  val afterL = freshLabel(c)
  a.env.emitGetAwaiter(c.insns, taskTy)
  c.insns.add(MStloc(slot = awLocal))
  c.insns.add(MLdloca(slot = awLocal))
  a.env.emitIsCompleted(c.insns, awTy)
  emit(c, MBrTrue(label = afterL))
  c.insns.add(MLdarg(slot = 0))
  c.insns.add(MLdcI4(v = n))
  c.insns.add(MStfldByName(ownerFqn = sm, fieldName = "__state"))
  c.insns.add(MLdarg(slot = 0))
  c.insns.add(MLdloc(slot = awLocal))
  c.insns.add(MStfldByName(ownerFqn = sm, fieldName = awFld))
  c.insns.add(MLdarg(slot = 0))
  c.insns.add(MStloc(slot = smLocal))
  c.insns.add(MLdarg(slot = 0))
  c.insns.add(MLdfldaByName(ownerFqn = sm, fieldName = "__builder"))
  c.insns.add(MLdarg(slot = 0))
  c.insns.add(MLdfldaByName(ownerFqn = sm, fieldName = awFld))
  c.insns.add(MLdloca(slot = smLocal))
  c.insns.add(a.env.awaitUnsafe(awTy))
  emit(c, MLeave(label = a.env.suspendLeave))
  // The resume label is reached through the state switch.
  target(c, resumeL)
  emit(c, MLabel(id = resumeL))
  c.dead[0] = false
  c.insns.add(MLdarg(slot = 0))
  c.insns.add(MLdfldByName(ownerFqn = sm, fieldName = awFld))
  c.insns.add(MStloc(slot = awLocal))
  c.insns.add(MLdarg(slot = 0))
  c.insns.add(MLdfldaByName(ownerFqn = sm, fieldName = awFld))
  c.insns.add(MInitobj(typeToken = a.env.awaiterInitobjToken(taskTy)))
  c.insns.add(MLdarg(slot = 0))
  c.insns.add(MLdcI4(v = -1))
  c.insns.add(MStfldByName(ownerFqn = sm, fieldName = "__state"))
  var k = 0
  while k < a.reloadSlots.count {
    c.insns.add(MLdarg(slot = 0))
    c.insns.add(MLdfldByName(ownerFqn = sm, fieldName = a.reloadFields[k]))
    c.insns.add(MStloc(slot = a.reloadSlots[k]))
    k = k + 1
  }
  target(c, afterL)
  emit(c, MLabel(id = afterL))
  c.dead[0] = false
  c.insns.add(MLdloca(slot = awLocal))
  a.env.emitGetResult(c.insns, awTy)
  match awaitNarrow {
    case Some(rt) -> emitUnboxFromErased(c, rt)
    case None -> ()
  }
  if nullResult {
    emit(c, MLdNull)
  }
}

/// A local that is not part of the program's own variables (an awaiter, the state machine reference): never saved.
func newLocalRaw(c: in LCtx, t: in MsilType): Int {
  c.locals.add(t)
  c.locals.count - 1
}

/// Lowers the body of an `async func` into a state machine's MoveNext (docs/70 phase 4c, D1087).  Parameters are copied from
/// their fields into the first locals; every local is saved to a field when stored and reloaded after each suspension.
pub func lowerTirAsync(env: in TirLowerEnv, fn: in TFnDecl, aenv: in TirAsyncEnv): Result[TirAsyncBody, TirFallback] {
  val noSlots: List[Int] = newList()
  if isSome(aenv.gen) {
    // A generator saves nothing here: the code generator hoists every local of its MoveNext into a field around each yield.
    return lowerAsyncPass(env, fn, aenv, 1, noSlots)
  }
  // The first pass saves nothing and only finds out which locals are read after a suspension that they were set before.
  val probe = match lowerAsyncPass(env, fn, aenv, 1, noSlots) {
    case Err(fb) -> return Err(error = fb)
    case Ok(b) -> b
  }
  val needed = slotsAcrossAwaits(probe)
  lowerAsyncPass(env, fn, aenv, 2, needed)
}

/// A branch instruction's target label.
func branchTarget(i: in MInsn): Option[Int] {
  match i {
    case MBr(l) -> Some(value = l)
    case MBrTrue(l) -> Some(value = l)
    case MBrFalse(l) -> Some(value = l)
    case MBrEq(l) -> Some(value = l)
    case MBrNe(l) -> Some(value = l)
    case MBrLt(l) -> Some(value = l)
    case MBrGt(l) -> Some(value = l)
    case MBrLe(l) -> Some(value = l)
    case MBrGe(l) -> Some(value = l)
    case _ -> None
  }
}

/// The locals that hold a value across some suspension: set before it and read after it in the instruction order, or read
/// anywhere in a loop that contains it (a back branch makes the later iteration read what the earlier one set).
func slotsAcrossAwaits(b: in TirAsyncBody): List[Int] {
  val res: List[Int] = newList()
  if b.resumeLabels.count == 0 {
    return res
  }
  val labelPos: Map[Int, Int] = newMap()
  var i = 0
  while i < b.insns.count {
    match b.insns[i] {
      case MLabel(id) -> {
        labelPos.add(id, i)
      }
      case _ -> ()
    }
    i = i + 1
  }
  val loopStart: List[Int] = newList()
  val loopEnd: List[Int] = newList()
  i = 0
  while i < b.insns.count {
    match branchTarget(b.insns[i]) {
      case Some(t) -> match mapGet(labelPos, t) {
        case Some(lp) -> if lp <= i { loopStart.add(lp); loopEnd.add(i) }
        case None -> ()
      }
      case None -> ()
    }
    i = i + 1
  }
  val awaitPos: List[Int] = newList()
  for r in b.resumeLabels {
    match mapGet(labelPos, r) {
      case Some(p) -> awaitPos.add(p)
      case None -> ()
    }
  }
  val firstStore: Map[Int, Int] = newMap()
  val loads: Map[Int, List[Int]] = newMap()
  i = 0
  while i < b.insns.count {
    match b.insns[i] {
      case MStloc(sl) -> if not firstStore.containsKey(sl) { firstStore.add(sl, i) }
      case MLdloc(sl) -> addLoad(loads, sl, i)
      case MLdloca(sl) -> addLoad(loads, sl, i)
      case _ -> ()
    }
    i = i + 1
  }
  for sl in mapKeys(firstStore) {
    val fs = match mapGet(firstStore, sl) { case Some(v) -> v; case None -> 0 }
    val ls = match mapGet(loads, sl) { case Some(v) -> v; case None -> newList() }
    var live = false
    for a in awaitPos {
      if fs < a and not live {
        for l in ls {
          if l > a {
            live = true
          } else {
            var r = 0
            while r < loopStart.count {
              if loopStart[r] <= a and a <= loopEnd[r] and loopStart[r] <= l and l <= loopEnd[r] {
                live = true
              }
              r = r + 1
            }
          }
        }
      }
    }
    if live {
      res.add(sl)
    }
  }
  res
}

func addLoad(loads: in Map[Int, List[Int]], sl: in Int, pos: in Int): Unit {
  match mapGet(loads, sl) {
    case Some(xs) -> xs.add(pos)
    case None -> {
      val xs: List[Int] = newList()
      xs.add(pos)
      loads.add(sl, xs)
    }
  }
}

func lowerAsyncPass(
  env: in TirLowerEnv, fn: in TFnDecl, aenv: in TirAsyncEnv, mode: in Int, only: in List[Int]
): Result[TirAsyncBody, TirFallback] {
  val body = match fn.body {
    case Some(b) -> b
    case None -> return Err(error = TirFallback(sym = fn.sym, reason = "no body"))
  }
  if fn.typeParams.count > 0 {
    return Err(error = TirFallback(sym = fn.sym, reason = genericFnReason(fn)))
  }
  match refinedHazard(fn) {
    case Some(why) -> return Err(error = TirFallback(sym = fn.sym, reason = why))
    case None -> ()
  }
  val isGen = isSome(aenv.gen)
  if fn.isGenerator != isGen {
    return Err(error = TirFallback(sym = fn.sym, reason = "an async generator"))
  }
  val hasClauses = fn.preconds.count > 0 or fn.postconds.count > 0 or fn.invariants.count > 0
  val hasBarrier = match fn.barrier { case Some(_) -> true; case None -> false }
  // The clauses of an async function are asserts in the body the elaborator wrote, as for a plain one (D1148).
  if hasBarrier or (hasClauses and not env.contractsElaborated) {
    return Err(error = TirFallback(sym = fn.sym, reason = "a function with contracts"))
  }
  val retTy = match msilTyOf(env, fn.ret) {
    case Some(t) -> t
    case None -> return Err(error = TirFallback(sym = fn.sym, reason = "a result of type " + showTyEnv(env, fn.ret)))
  }
  if retTy != aenv.retTy {
    return Err(error = TirFallback(sym = fn.sym, reason = "its result type differs from the AST lowering's"))
  }
  if fn.params.count != aenv.paramTys.count {
    return Err(error = TirFallback(sym = fn.sym, reason = "its parameter count differs from the AST lowering's"))
  }
  val st = AwState(
    env = aenv,
    resumeLabels = newList(),
    dispatch = newList(),
    handlers = [0],
    pend = newList(),
    fields = newList(),
    reloadSlots = newList(),
    reloadFields = newList(),
    mode = mode,
    onlySlots = only
  )
  val c = LCtx(
    env = env,
    fnSym = fn.sym,
    retTy = if isGen { MVoid } else { retTy },
    retTirTy = if isGen { tyUnit() } else { fn.ret },
    insns = newList(),
    locals = newList(),
    params = newMap(),
    localIx = newMap(),
    slotTys = newMap(),
    nextLabel = [aenv.labelBase],
    failures = newList(),
    loops = newList(),
    dead = [false],
    targets = newMap(),
    tryDepth = [0],
    retSlot = [-1],
    epilogue = [-1],
    inFinally = [0],
    pending = [0],
    aw = [st],
    lam = lamStateFor(env, body)
  )
  val narrowedGen: List[NarrowedParam] = newList()
  var pi = 0
  for p in fn.params {
    match p.mode {
      case TMIn -> ()
      case _ -> return Err(error = TirFallback(sym = fn.sym, reason = "an out or inout parameter"))
    }
    val mt = match msilTyOf(env, p.local.ty) {
      case Some(t) -> t
      case None -> return Err(error = TirFallback(sym = fn.sym, reason = "a parameter of type " + showTyEnv(env, p.local.ty)))
    }
    // A `Unit` parameter is an `object` field of the state machine (D271) that nothing reads: no local, nothing to reload.
    val unitParam = match mt { case MVoid -> true; case _ -> false }
    if unitParam {
      if not isUnitSlotTy(aenv.paramTys[pi]) {
        return Err(
          error = TirFallback(
            sym = fn.sym,
            reason = "a Unit parameter that the AST lowering gives the type " + msilTypeKey(aenv.paramTys[pi])
          )
        )
      }
      pi = pi + 1
      continue
    }
    // A reference the AST lowering registers as `object` (a `List` of tuples, a closed generic class) is narrowed to the TIR type when the
    // parameter is read from its field, as a plain function's parameter is (`lowerTirFunctionAs`).
    val erasedField = not isGen and erasesTo(aenv.paramTys[pi], mt) and narrowableErasedResult(mt)
    // A generator's parameters are the first locals of its `MoveNext`, which the code generator reads from the class's own fields: the
    // erased one stays an `object` local and the body reads a narrowed copy made after the parameters (below).
    val erasedGenParam = isGen and erasesTo(aenv.paramTys[pi], mt) and narrowableErasedResult(mt)
    if mt != aenv.paramTys[pi] and not erasedField and not erasedGenParam {
      return Err(error = TirFallback(sym = fn.sym, reason = "a parameter type that differs from the AST lowering's"))
    }
    if erasedGenParam {
      val raw = newLocalRaw(c, MObject)
      narrowedGen.add(NarrowedParam(raw = raw, ty = mt, id = p.local.id.id))
      pi = pi + 1
      continue
    }
    val ix = newLocalRaw(c, mt)
    c.localIx.add(p.local.id.id, ix)
    c.slotTys.add(p.local.id.id, mt)
    if not erasedField and (st.mode == 0 or (st.mode == 2 and intIn(st.onlySlots, ix))) {
      st.reloadSlots.add(ix)
      st.reloadFields.add("__p" + toString(pi))
    }
    if not isGen {
      c.insns.add(MLdarg(slot = 0))
      c.insns.add(MLdfldByName(ownerFqn = aenv.smFqn, fieldName = "__p" + toString(pi)))
      if erasedField {
        // The narrowed value lives in a field of its own type, saved by the store like any local (the `__p` field holds the `object`).
        emitUnboxFromErased(c, mt)
        emit(c, MStloc(slot = ix))
      } else {
        c.insns.add(MStloc(slot = ix))
      }
    }
    pi = pi + 1
  }
  for np in narrowedGen {
    val nx = newLocalRaw(c, np.ty)
    c.insns.add(MLdloc(slot = np.raw))
    emitUnboxFromErased(c, np.ty)
    c.insns.add(MStloc(slot = nx))
    c.localIx.add(np.id, nx)
    c.slotTys.add(np.id, np.ty)
  }
  var resultLocal = -1
  if retTy != MVoid and not isGen {
    resultLocal = newLocalRaw(c, retTy)
  }
  lowerExpr(c, body)
  if hasValue(body.ty) {
    if isGen {
      fail(c, "a generator body that yields a value")
    } else {
      requireSameTy(c, body.ty, fn.ret, "a result")
    }
  }
  if c.failures.count > 0 {
    return Err(error = TirFallback(sym = fn.sym, reason = c.failures[0]))
  }
  if not isDead(c) {
    emit(c, MRet)
  }
  if c.epilogue[0] >= 0 {
    emit(c, MLabel(id = c.epilogue[0]))
    if c.retSlot[0] >= 0 {
      emit(c, MLdloc(slot = c.retSlot[0]))
    }
    emit(c, MRet)
  }
  val closureNames: List[String] = newList()
  for r in c.lam.records {
    if c.env.closures.containsKey(r.className) {
      c.env.closures.remove(r.className)
    }
    c.env.closures.add(r.className, r)
    closureNames.add(r.className)
  }
  Ok(
    value = TirAsyncBody(
      insns = c.insns,
      locals = c.locals,
      nextLabel = c.nextLabel[0],
      resumeLabels = st.resumeLabels,
      dispatchLabels = st.dispatch,
      fields = st.fields,
      resultLocal = resultLocal,
      closures = closureNames
    )
  )
}

/// The seam of the code generator for an `async func`: `declName` with `arity` parameters lowered from the unit's TIR into a
/// MoveNext body, or `None` (counted with its reason).
pub func tirTryAsync(
  unit: in TirUnitInput,
  env: in TirLowerEnv,
  declName: in String,
  arity: in Int,
  aenv: in TirAsyncEnv,
): Option[TirAsyncBody] {
  val found: List[TFnDecl] = newList()
  for f in unit.pkg.funcs {
    match mapGet(unit.names, f.sym.id) {
      case Some(key) -> match tirTopLevelFn(key) {
        case Some(n) -> if n.pkg == env.pkg and n.name == declName and f.params.count == arity {
          found.add(f)
        }
        case None -> ()
      }
      case None -> ()
    }
  }
  if found.count == 0 {
    return fallbackAsync(unit, declName, "no TIR body")
  }
  if found.count > 1 {
    return fallbackAsync(unit, declName, "an overloaded function")
  }
  match lowerTirAsync(env, found[0], aenv) {
    case Err(fb) -> fallbackAsync(unit, declName, fb.reason)
    case Ok(body) -> Some(value = body)
  }
}

/// The seam for an async generator (D1091): as `tirTryAsync`, with `aenv.gen` set.
pub func tirTryGenerator(
  unit: in TirUnitInput,
  env: in TirLowerEnv,
  declName: in String,
  arity: in Int,
  aenv: in TirAsyncEnv,
): Option[TirAsyncBody] {
  tirTryAsync(unit, env, declName, arity, aenv)
}

/// Counts an async function the code generator turned away after the lowering covered it, with its reason.
pub func tirNoteAsyncFallback(unit: in TirUnitInput, declName: in String, reason: in String): Unit {
  unit.census.fallbacks.add(declName + ": " + reason)
}

/// The unit counts an async function as lowered once the code generator accepts its body.
pub func tirCountAsyncLowered(unit: in TirUnitInput, declName: in String): Unit {
  unit.census.lowered.add(declName)
}

/// Counts an `@externTarget` stub the TIR does not describe, with its reason.
pub func tirNoteStubFallback(unit: in TirUnitInput, declName: in String, reason: in String): Unit {
  unit.census.fallbacks.add(declName + ": " + reason)
}

/// Counts an `@externTarget` stub emitted from its TIR types (D1163).
pub func tirCountStubLowered(unit: in TirUnitInput, declName: in String): Unit {
  unit.census.lowered.add(declName)
}

func fallbackAsync(unit: in TirUnitInput, name: in String, reason: in String): Option[TirAsyncBody] {
  unit.census.fallbacks.add(name + ": " + reason)
  None
}

func fallbackOf(unit: in TirUnitInput, name: in String, reason: in String): Option[TirBody] {
  unit.census.fallbacks.add(name + ": " + reason)
  None
}

/// The declaration of the top-level function `declName` with `arity` parameters in the unit's TIR, or why there is none
/// (`"no TIR body"`, `"an overloaded function"`).
pub func tirFindFunction(
  unit: in TirUnitInput, env: in TirLowerEnv, declName: in String, arity: in Int
): Result[TFnDecl, String] {
  tirFindFunctionIn(unit, env.pkg, declName, arity)
}

/// `tirFindFunction` by the package's name, for a caller that has no `TirLowerEnv` yet (one is built from the rows the code generator has
/// reserved, so it must not be made before they are: D1515).
pub func tirFindFunctionIn(
  unit: in TirUnitInput, pkg: in String, declName: in String, arity: in Int
): Result[TFnDecl, String] {
  val found: List[TFnDecl] = newList()
  for f in unit.pkg.funcs {
    match mapGet(unit.names, f.sym.id) {
      case Some(key) -> match tirTopLevelFn(key) {
        case Some(n) -> if n.pkg == pkg and n.name == declName and f.params.count == arity {
          found.add(f)
        }
        case None -> ()
      }
      case None -> ()
    }
  }
  if found.count == 0 {
    return Err(error = "no TIR body")
  }
  if found.count > 1 {
    return Err(error = "an overloaded function")
  }
  Ok(value = found[0])
}

/// The seam of the code generator: `declName` with `arity` parameters, lowered from the unit's TIR with the signature
/// `sig` the AST lowering gave it, or `None` (counted with its reason) when the TIR has no body for it or the lowering
/// does not cover it.
pub func tirTryFunction(
  unit: in TirUnitInput, env: in TirLowerEnv, declName: in String, arity: in Int, sig: in TirSig
): Option[TirBody] {
  match tirFindFunction(unit, env, declName, arity) {
    case Err(why) -> fallbackOf(unit, declName, why)
    case Ok(fn) -> match lowerTirFunction(env, fn, sig) {
      case Err(fb) -> fallbackOf(unit, declName, fb.reason)
      case Ok(body) -> {
        unit.census.lowered.add(declName)
        Some(value = body)
      }
    }
  }
}

/// The seam for the instance methods a record declares in its body: `declName` of the record `owner` (its simple name),
/// lowered from the unit's TIR with the signature the AST lowering gave it (without the receiver), or `None` (counted
/// with its reason).
pub func tirTryMethod(
  unit: in TirUnitInput, env: in TirLowerEnv, owner: in String, declName: in String, sig: in TirSig
): Option[TirBody] {
  tryMethodWith(unit, env, owner, declName, sig, false)
}

/// The declaration of the member (`entry` or `func`) `declName` of the protected type `owner` (or of its per-length class, `Ring__V3`) of package `pkg` with
/// `paramCount` parameters besides the receiver, in the unit's TIR, or why there is none (`"no TIR body"`, `"an overloaded method"`).  Pure, like
/// `tirFindMemberIn`, so the lift of lambdas can ask it before any row is reserved (D1516).
pub func tirFindProtectedMemberIn(
  unit: in TirUnitInput,
  pkg: in String,
  owner: in String,
  declName: in String,
  paramCount: in Int,
): Result[TFnDecl, String] {
  val typeName = perLengthOwner(owner).base
  val found: List[TFnDecl] = newList()
  for f in unit.pkg.funcs {
    match mapGet(unit.names, f.sym.id) {
      case Some(key) -> match tirMethodKey(key) {
        case Some(n) -> if n.pkg == pkg and n.owner == typeName and n.name == declName and f.params.count == paramCount + 1 {
          found.add(f)
        }
        case None -> ()
      }
      case None -> ()
    }
  }
  // The type has no member of that name in its body: a member of an `impl` block of the type, which the AST lowering moved into it as an
  // entry (`mergeProtectedImpls`), carries the type's `invariant:` clauses in the typed IR (D1440).
  if found.count == 0 {
    for f in unit.pkg.funcs {
      match mapGet(unit.names, f.sym.id) {
        case Some(key) -> match tirImplMethodKey(key) {
          case Some(n) -> if n.pkg == pkg and n.owner == typeName and n.name == declName and f.params.count == paramCount + 1 {
            found.add(f)
          }
          case None -> ()
        }
        case None -> ()
      }
    }
  }
  if found.count == 0 {
    return Err(error = "no TIR body")
  }
  if found.count > 1 {
    return Err(error = "an overloaded method")
  }
  Ok(value = found[0])
}

/// The seam for a member (`entry` or `func`) of the protected type `owner`: `declName` lowered from the unit's TIR as an instance method that
/// holds the type's lock (`ProtLock`), with the signature the AST lowering gave it (without the receiver), or `None` (counted with its reason).
pub func tirTryProtectedMember(
  unit: in TirUnitInput,
  env: in TirLowerEnv,
  owner: in String,
  declName: in String,
  sig: in TirSig,
  plock: in ProtLock,
): Option[TirBody] {
  val label = owner + "." + declName
  // The member of a per-length class (`Ring__V3`) is the type's one generic member lowered with its value parameter read as the class's value.
  val perLength = perLengthOwner(owner)
  val found: List[TFnDecl] = newList()
  match tirFindProtectedMemberIn(unit, env.pkg, owner, declName, sig.params.count) {
    case Err(why) -> return fallbackOf(unit, label, why)
    case Ok(f) -> found.add(f)
  }
  var lenv = env
  if perLength.value >= 0 {
    // The value parameter must follow the type parameters, so that the per-length class's own type parameters keep their positions.
    var valueAt = -1
    var i = 0
    while i < found[0].typeParams.count and i < found[0].ownerParamCount {
      if isSome(found[0].typeParams[i].valueTy) {
        if valueAt >= 0 {
          return fallbackOf(unit, label, "a protected type with two value parameters")
        }
        valueAt = i
      }
      i = i + 1
    }
    if valueAt < 0 or valueAt != found[0].ownerParamCount - 1 {
      return fallbackOf(unit, label, "a value parameter before a type parameter")
    }
    val bound: List[Int] = newList()
    bound.add(perLength.value)
    bound.add(valueAt)
    lenv = env.copy(valueBinding = bound)
  }
  match lowerTirFunctionLocked(lenv, found[0], sig, true, Some(value = plock)) {
    case Err(fb) -> fallbackOf(unit, label, fb.reason)
    case Ok(body) -> {
      unit.census.lowered.add(label)
      Some(value = body)
    }
  }
}

/// The protected type a class name is a per-length class of, and the length: `Ring__V3` is `Ring` and 3, any other name itself and -1.
pub record PerLengthOwner {
  base: String
  value: Int
}

pub func perLengthOwner(owner: in String): PerLengthOwner {
  val at = Str.lastIndexOfRaw(owner, "__V")
  if at <= 0 {
    return PerLengthOwner(base = owner, value = -1)
  }
  val digits = Str.substring(owner, at + 3)
  if digits.length == 0 {
    return PerLengthOwner(base = owner, value = -1)
  }
  match Parse.parseOptInt(digits) {
    case Some(n) -> PerLengthOwner(base = Str.substring(owner, 0, at), value = n)
    case None -> PerLengthOwner(base = owner, value = -1)
  }
}

/// The seam for the members of an `impl` block of the non-generic type `owner` (D970): as `tirTryMethod`, for the member
/// `declName` of an impl.
pub func tirTryImplMethod(
  unit: in TirUnitInput,
  env: in TirLowerEnv,
  owner: in String,
  declName: in String,
  sig: in TirSig,
): Option[TirBody] {
  tryMethodWith(unit, env, owner, declName, sig, true)
}

/// The member key `key` names: an `impl` member of a type of the build (generic or not), or a method declared in a type's body.
func memberKeyOf(key: in String, isImpl: in Bool): Option[TirMethodName] {
  if not isImpl {
    return tirMethodKey(key)
  }
  match tirImplMethodKey(key) {
    case Some(m) -> Some(value = m)
    case None -> tirGenericImplMethodKey(key)
  }
}

/// The declaration of the member `declName` of the type `owner` of package `pkg` with `paramCount` parameters besides the receiver, in the unit's TIR,
/// or why there is none: `"no TIR body"`, `"an overloaded method"`, or (for an `impl` member) `"an impl method of an interface whose contracts are not
/// known"`.  `isImpl` selects the members of `impl` blocks over the methods a type declares in its body.  Pure (no lowering environment), so the lift of
/// lambdas can ask which members the typed IR holds before any row is reserved (D1516); `tryMethodWith` is its one other caller.
pub func tirFindMemberIn(
  unit: in TirUnitInput,
  pkg: in String,
  owner: in String,
  declName: in String,
  paramCount: in Int,
  isImpl: in Bool,
): Result[TFnDecl, String] {
  val found: List[TFnDecl] = newList()
  for f in unit.pkg.funcs {
    match mapGet(unit.names, f.sym.id) {
      case Some(key) -> match memberKeyOf(key, isImpl) {
        case Some(n) -> if n.pkg == pkg and n.owner == owner and n.name == declName and f.params.count == paramCount + 1 {
          found.add(f)
        }
        case None -> ()
      }
      case None -> ()
    }
  }
  if found.count == 0 {
    return Err(error = "no TIR body")
  }
  if found.count > 1 {
    return Err(error = "an overloaded method")
  }
  // The builder carries the clauses an `impl` inherits (D1032 from an interface of the file, D1170 from the package interface of
  // another package) and marks a member whose clauses it could not read; the AST lowering keeps those.
  if isImpl and not found[0].inheritsKnown {
    return Err(error = "an impl method of an interface whose contracts are not known")
  }
  Ok(value = found[0])
}

func tryMethodWith(
  unit: in TirUnitInput,
  env: in TirLowerEnv,
  owner: in String,
  declName: in String,
  sig: in TirSig,
  isImpl: in Bool,
): Option[TirBody] {
  val label = owner + "." + declName
  val fn = match tirFindMemberIn(unit, env.pkg, owner, declName, sig.params.count, isImpl) {
    case Err(why) -> return fallbackOf(unit, label, why)
    case Ok(f) -> f
  }
  match lowerTirFunctionAs(env, fn, sig, true) {
    case Err(fb) -> fallbackOf(unit, label, fb.reason)
    case Ok(body) -> {
      unit.census.lowered.add(label)
      Some(value = body)
    }
  }
}

/// The `bootstrap` of a wire lowered from the typed IR (docs/70 phase 4c part 26, D1445): the `TWireDecl`'s members as one function.  Its
/// parameters are the `@provided` members in declaration order, its body binds each other member to a local in the order `wireBuildOrder`
/// gives (a read of a member is a read of its local, a lambda that reads one captures its cell) and ends by storing each exposed binding to the
/// wire's static field with the `$store$<binding>` wire intrinsic (`lowerWireStore`).  `exposedTys` has the type of each exposed binding for
/// the code generator to compare with the field's.  None, counted as a wire fallback with the reason (a strict failure), when the unit has
/// no such wire, a member is a `scoped` binding (#2972) or not covered, or the lowering refuses the body.
pub record TirWireBoot {
  body: TirBody
  exposedTys: Map[String, MsilType]
}

pub func tirWireBootstrap(
  unit: in TirUnitInput,
  env: in TirLowerEnv,
  pkgName: in String,
  name: in String,
  sig: in TirSig,
  expected: in Map[String, MsilType],
): Option[TirWireBoot] {
  var found: Option[TWireDecl] = None
  for w in unit.pkg.wires {
    if w.name == name {
      found = Some(value = w)
    }
  }
  val w = match found {
    case Some(x) -> x
    case None -> {
      unit.census.wireFallbacks.add(name + ": the typed IR has no such wire")
      return None
    }
  }
  val order = match wireBuildOrder(w) {
    case Ok(o) -> o
    case Err(stuck) -> {
      unit.census.wireFallbacks.add(name + ": a dependency cycle through " + stuck[0])
      return None
    }
  }
  val locals: Map[Int, LocalDecl] = newMap()
  val params: List[TParamDecl] = newList()
  var li = 0
  for m in w.members {
    val isBinding = match m.kind { case TwProvided -> false; case _ -> true }
    val d = LocalDecl(id = LocalId(id = 2000000 + li), name = m.name, ty = m.ty, mutable = isBinding)
    li = li + 1
    locals.add(m.sym.id, d)
    match m.kind {
      case TwProvided -> params.add(TParamDecl(local = d, mode = TMIn, dflt = None))
      case TwScoped(_) -> {
        unit.census.wireFallbacks.add(name + ": the scoped binding " + m.name + " (#2972: no backend lowers scoped bindings)")
        return None
      }
      case _ -> ()
    }
  }
  val memberIds: Map[Int, Bool] = newMap()
  for k in mapKeys(locals) {
    match mapGet(locals, k) {
      case Some(d) -> memberIds.add(d.id.id, d.mutable)
      case None -> ()
    }
  }
  val stmts: List[TStmt] = newList()
  var nid = 900000000
  // Every binding is a variable declared before any is built and assigned in build order: a lambda that reads one captures its cell (by
  // reference), so it sees the value when it runs, as the JVM's lambda reads the wire's field, and a read inside a lambda is not an ordering
  // dependency (D1445).
  for m in w.members {
    match m.kind {
      case TwProvided -> ()
      case _ -> {
        val d = match mapGet(locals, m.sym.id) { case Some(x) -> x; case None -> return None }
        stmts.add(TStmt(id = NodeId(id = nid), span = m.span, kind = TsVar(decl = d, init = None)))
        nid = nid + 1
      }
    }
  }
  val exposedTys: Map[String, MsilType] = newMap()
  for idx in order {
    val m = w.members[idx]
    match m.kind {
      case TwProvided -> ()
      case _ -> {
        val init = match m.init { case Some(x) -> x; case None -> return None }
        val d = match mapGet(locals, m.sym.id) { case Some(x) -> x; case None -> return None }
        val assign = TExpr(
          id = NodeId(id = nid),
          ty = tyUnit(),
          span = m.span,
          kind = XAssign(
            place = TPlace(ty = m.ty, kind = PlLocal(local = d.id)),
            op = AkSet,
            value = wireReadsAsLocals(init, locals, memberIds)
          )
        )
        nid = nid + 1
        stmts.add(TStmt(id = NodeId(id = nid), span = m.span, kind = TsExpr(expr = assign)))
        nid = nid + 1
      }
    }
  }
  val ownerKey = pkgName + "::" + name
  for x in w.exposes {
    for m in w.members {
      if m.name == x {
        // A `@provided` member may be exposed too, as the AST path stores every exposed name: its local is the parameter.
        val d = match mapGet(locals, m.sym.id) { case Some(l) -> l; case None -> return None }
        match msilTyOf(env, m.ty) {
          case Some(mt) -> {
            match mapGet(expected, x) {
              case Some(want) -> if msilTypeKey(want) != msilTypeKey(mt) {
                unit.census.wireFallbacks.add(
                  name + ": the exposed binding " + x + " is " + msilTypeKey(mt) + " in the typed IR and " + msilTypeKey(want) +
                    " in the AST"
                )
                return None
              }
              case None -> ()
            }
            exposedTys.add(x, mt)
          }
          case None -> {
            unit.census.wireFallbacks.add(name + ": the exposed binding " + x + " of type " + showTyEnv(env, m.ty))
            return None
          }
        }
        val read = TExpr(id = NodeId(id = nid), ty = m.ty, span = m.span, kind = XLocal(local = d.id))
        nid = nid + 1
        val store = TExpr(
          id = NodeId(id = nid),
          ty = tyUnit(),
          span = m.span,
          kind = XCall(
            callee = Intrinsic(op = IoWire(owner = ownerKey, member = "$store$" + x)),
            args = [TArgIn(value = read)]
          )
        )
        nid = nid + 1
        stmts.add(TStmt(id = NodeId(id = nid), span = m.span, kind = TsExpr(expr = store)))
        nid = nid + 1
      }
    }
  }
  val block = TExpr(id = NodeId(id = nid), ty = tyUnit(), span = w.span, kind = XBlock(stmts = stmts, tail = None))
  val fn = TFnDecl(
    sym = w.sym,
    typeParams = newList(),
    params = params,
    ret = tyUnit(),
    isAsync = false,
    preconds = newList(),
    postconds = newList(),
    body = Some(value = block),
    span = w.span
  )
  match lowerTirFunction(env, fn, sig) {
    case Ok(b) -> {
      unit.census.wiresLowered.add(name)
      Some(value = TirWireBoot(body = b, exposedTys = exposedTys))
    }
    case Err(fb) -> {
      unit.census.wireFallbacks.add(name + ": " + fb.reason)
      None
    }
  }
}

/// `e` with each read of a wire member (`XGlobal` of its symbol) a read of the member's local, and each lambda that reads one capturing it.
func wireReadsAsLocals(e: in TExpr, locals: in Map[Int, LocalDecl], ids: in Map[Int, Bool]): TExpr {
  val w = newWalker(pre = { x: TExpr -> None }, post = { x: TExpr -> wireReadNode(x, locals, ids) })
  walkExpr(w, e)
}

/// How a lambda captures a wire member's local: by reference for a binding (a variable assigned in build order), by value for a `@provided` parameter.
func captureModeOf(ids: in Map[Int, Bool], id: in Int): CaptureMode {
  match mapGet(ids, id) {
    case Some(isBinding) -> if isBinding { CmByRef } else { CmByValue }
    case None -> CmByValue
  }
}

func wireReadNode(x: in TExpr, locals: in Map[Int, LocalDecl], ids: in Map[Int, Bool]): TExpr {
  match x.kind {
    case XGlobal(sym, _) -> match mapGet(locals, sym.id) {
      case Some(d) -> TExpr(id = x.id, ty = x.ty, span = x.span, kind = XLocal(local = d.id))
      case None -> x
    }
    case XLambda(ps, caps, body) -> {
      val used: List[Int] = newList()
      val seen: Map[Int, Bool] = newMap()
      for cp in caps {
        seen.add(cp.local.id, true)
      }
      val scan = newWalker(
        pre = { y: TExpr -> None },
        post = { y: TExpr ->
          match y.kind {
            case XLocal(l) -> if ids.containsKey(l.id) and not seen.containsKey(l.id) { seen.add(l.id, true); used.add(l.id) }
            case XLambda(_, inner, _) -> {
              for ic in inner {
                if ids.containsKey(ic.local.id) and not seen.containsKey(ic.local.id) {
                  seen.add(ic.local.id, true)
                  used.add(ic.local.id)
                }
              }
            }
            case _ -> ()
          }
          y
        }
      )
      val _ = walkExpr(scan, body)
      if used.count == 0 {
        x
      } else {
        val all: List[Capture] = newList()
        for cp in caps {
          all.add(cp)
        }
        for u in used {
          all.add(Capture(local = LocalId(id = u), mode = captureModeOf(ids, u)))
        }
        TExpr(id = x.id, ty = x.ty, span = x.span, kind = XLambda(params = ps, captures = all, body = body))
      }
    }
    case _ -> x
  }
}
