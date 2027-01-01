//! tir_lower.l - Jvm.TirLower: the JVM backend lowers TIR (docs/70 phase 4b, D930).
//!
//! `lowerTirFunction(env, fn)` turns one `TFnDecl` into the `LFunc` the AST lowering would have produced, reading
//! every type from `TExpr.ty`, every callee from the linkage table in `env` and every conversion from `ConvKind`.
//! It looks up no name and infers no type.  A function it does not cover returns `Err(TirFallback)` and keeps the AST
//! lowering's `LFunc`; the reason is counted (`TirCensus`) and printed by the build.  The code generator owns the
//! ABI: a TIR lowering whose parameter or result descriptor differs from the AST lowering's is refused by the caller,
//! so a function lowered from TIR and one lowered from the AST call each other freely.
//!
//! Slice 1 covers scalar functions: `Bool`, `Int`, `Long`, `Float`, `Double` and `Char` parameters, locals and
//! results, the arithmetic, comparison and logic of those types, `if`, `while`, `loop`, `break`, `continue`,
//! `return`, widening conversions, assignment to locals and direct calls of static functions of the unit.
package Jvm.TirLower

import Std.Core
import Std.Collections
import Std.String as Str
import Std.Console as Console
import Std.Environment as Environment
import Std.File as File
import Std.Time as Time
import Std.Parse as Parse
import Lyric.Lexer
import Lyric.Symbols
import Lyric.Tir
import Lyric.Tir.Erase
import Lyric.Tir.Walk
import Lyric.Tir.Build.{hostArrayName, isHostSliceCollection}
import Jvm.Lowering
import Jvm.Linkage.{restoredJvmLinksOfPackage, jvmFuncLinkOf}

/// Why a function stayed on the AST path.
pub record TirFallback {
  sym: SymbolId
  reason: String
}

/// How a callee is invoked: the JVM owner, method name and descriptor types the AST lowering registered for it.
pub record TirCallee {
  owner: String
  name: String
  params: List[JvmType]
  ret: JvmType
  /// An instance method of a class (`invokevirtual`): the receiver is the first argument of the TIR call and is not in
  /// `params`.
  isInstance: Bool = false
  /// The method is an interface's (`invokeinterface`).
  isInterface: Bool = false
}

/// A field of a record or union case class as the code generator laid it out: its name and JVM type.
pub record TirField {
  name: String
  ty: JvmType
}

/// A member of a host (JDK or library) class as the code generator's auto-FFI resolves it from the class's metadata:
/// the JVM class, the method's own parameter and result types, whether it is static, and whether the class is an interface.
pub record TirHostMember {
  owner: String
  name: String
  params: List[JvmType]
  ret: JvmType
  isStatic: Bool
  isInterface: Bool
}

/// A public field of a host class as the metadata gives it: the class it was looked up on (the JVM resolves the field on its
/// superclasses), its JVM type and whether it is static.
pub record TirHostField {
  owner: String
  ty: JvmType
  isStatic: Bool
  isFinal: Bool
}

/// What the code generator answers from its own registries (docs/70 section 9.5): the invocation of a function by
/// `<jvm package path>/<name>`, the fields of a class by its JVM name, and whether a class is an opaque type.
pub record TirImportedVal {
  owner: String
  ty: JvmType
}

pub record TirLookups {
  callee: (String) -> Option[TirCallee]
  /// An instance method by `<jvm class>#<method>`, the code generator's key for it.
  method: (String) -> Option[TirCallee]
  layout: (String) -> Option[List[TirField]]
  isOpaque: (String) -> Bool
  /// The JVM type of a module-level `val` of the unit's package, by its bare name (a `getstatic` of the package class).
  global: (String) -> Option[JvmType]
  /// The JVM class and type of a module-level `val` of another package, by `<class path>/val:<name>` (the code
  /// generator's registry): a `getstatic` of the declaring package's class.
  importedVal: (String) -> Option[TirImportedVal]
  /// The class of the enum that declares a case, by `enumpkg:<dotted package>.<case>`: the enums of other packages.
  enumCaseOwner: (String) -> Option[String]
  /// Whether a JVM class is an enum the code generator emits (a class with one static field per case).
  isEnum: (String) -> Bool
  /// Whether a JVM class is an interface the code generator emits.
  isInterface: (String) -> Bool
  /// A member of a host class by the class's dotted name, the member's name, its kind (0 static method, 1 instance method,
  /// 2 constructor) and the JVM types of the arguments after the receiver: the overload the metadata gives.
  hostMember: (String, String, Int, List[JvmType]) -> Option[TirHostMember]
  /// A member of a wire's generated factory class (`bootstrap` or an exposed binding's accessor), by `<Wire>.<member>` and the
  /// number of arguments: a static method of the wire's class.
  wireMember: (String, Int) -> Option[TirCallee]
  /// The JVM type of a field of a `config { }` block of the unit's package, by `<block>/<field>`: a `getstatic` of the block's class.
  configField: (String) -> Option[JvmType]
  /// A public field of a host class by the class's dotted name and the field's name, looked up on the class and its superclasses.
  hostField: (String, String) -> Option[TirHostField]
  /// The adapter class that makes a Lyric lambda an instance of a host functional interface (a binary class name), as a closure
  /// class to emit: `None` for a class that is not a functional interface.  Its constructor takes the `Lyric$Lambda`.
  hostSamAdapter: (String) -> Option[LClosure]
}

pub func noTirLookups(): TirLookups {
  TirLookups(
    callee = { k: String -> None },
    method = { k: String -> None },
    layout = { k: String -> None },
    isOpaque = { k: String -> false },
    global = { k: String -> None },
    importedVal = { k: String -> None },
    enumCaseOwner = { k: String -> None },
    isEnum = { k: String -> false },
    isInterface = { k: String -> false },
    hostMember = { cls: String, name: String, kind: Int, args: List[JvmType] -> None },
    wireMember = { k: String, n: Int -> None },
    configField = { k: String -> None },
    hostField = { cls: String, name: String -> None },
    hostSamAdapter = { cls: String -> None }
  )
}

/// What the lowering adds to the package beyond the function itself: the classes it synthesised (the place references
/// of by-reference arguments) waiting for the code generator to take them, and the runtime helper classes it uses.  A
/// class is named by its shape, so a shape met again reuses the class.
pub record TirEmitted {
  closures: List[LClosure]
  helpers: List[String]
  shapes: Map[String, String]
}

pub func newTirEmitted(): TirEmitted {
  TirEmitted(closures = newList(), helpers = newList(), shapes = newMap())
}

/// What the lowering needs from the code generator: the callable symbols of the unit, keyed by `SymbolId.id`, the
/// unit's declarations, the DefPath key of each symbol and the code generator's lookups.
pub record TirLowerEnv {
  pkg: String
  callees: Map[Int, TirCallee]
  entries: Map[Int, TSymEntry]
  keys: Map[Int, String]
  keyOf: (Int) -> Option[String]
  contractsElaborated: Bool
  checkedArith: Bool
  cases: Map[Int, List[SymbolId]]
  lookups: TirLookups
  /// `Pkg::Owner::name` of each method name that two members of the unit share (a type-body method and an `impl`
  /// member, or the members of two `impl`s): the code generator's `<class>#<method>` registry keeps one signature for
  /// the name, so a call of it is not linked from TIR.
  dupMethods: Map[String, Bool] = newMap()
  /// The async generator functions of the unit, by symbol id: a call of one has the element's type in the TIR, not the
  /// generator's, so it stays on the AST path.
  generators: Map[Int, Bool] = newMap()
  /// The classes and helpers the lowered functions of the package need, drained by the code generator after each function.
  emitted: TirEmitted = newTirEmitted()
  /// The subject a failed range check names, by `Lex.spanKey` of the checked value's span (`PipelineOptions.rangeSubjectsOut`).
  rangeSubjects: Map[String, String] = newMap()
  /// The closed instances of generics the unit's functions need from the typed IR (shared with the census): `closedInstanceFallback`.
  demanded: Map[Int, Bool] = newMap()
  /// The instances that have a body to emit and no type parameters left, by symbol id.
  bodiedInstances: Map[Int, Bool] = newMap()
  /// The generator instances `tirOnlyFunctions` lowered (a demanded instance of a generic async generator has no AST copy), for the code
  /// generator to emit as generator classes with their factories.
  generatorInstances: List[TirGeneratorInstance] = newList()
  /// The instances of a generic `@externTarget` wrapper (a host constructor or method declared once with type parameters), by symbol id: no
  /// copy of one is emitted, the generic's own wrapper (one erased method) serves every instance (`hostInstanceCallee`).
  hostInstances: Map[Int, Bool] = newMap()
  /// The names of the functions the unit's TIR declares: a function of the unit that is not among them has no TIR declaration (a C
  /// function bound with `extern func`), and the code generator's registry knows it by name.
  declared: Map[String, Bool] = newMap()
  /// The short names (`TirFnName.name`) more than one instance of the unit answers to: an AST copy under such a name is one of
  /// them only, so a call is not linked to the copy by that name (D1257).
  sharedInstanceNames: Map[String, Bool] = newMap()
  /// The functions of the unit that share a name: `name` for each name two declare, `name/<parameter count>` for each pair of the
  /// same count.  The registry keeps one signature per name and one per `name@<count>`, so an overload is linked by its count unless
  /// another has the same.
  overloadedFns: Map[String, Bool] = newMap()
  /// For the members of a protected type's per-value class (`Ring__V3`): the value of its one value parameter and that parameter's position
  /// among the type's parameters.  A read of the parameter (`XValueParam`) is this constant, the type applied to its own parameter (`Ring[N]`)
  /// is the class, and the type's one generic member serves every class (D1420).  Empty elsewhere.
  valueBinding: List[Int] = newList()
  /// While the initialisers of a wire are lowered (empty or one entry): the wire's class.  A lambda made in one is a class of the wire's own
  /// runtime package (`<wire class>$TirLam$<n>`), so it reads another binding's package-private field with `getstatic` when it runs (D1444).
  lambdaOwner: List[String] = newList()
  /// The DefPath key (`Pkg::Wire::member`) of each member of a `wire` of the unit: a read of one inside a binding initialiser is a `getstatic`
  /// of the wire class's field (`wireMemberOf`, D1444).
  wireMembers: Map[String, Bool] = newMap()
  /// The class of each record type instance of the build (`typeInstClassName`), by the instance's symbol id (D1540).
  typeInstClass: Map[Int, String] = newMap()
  /// The package that holds each record or union type instance's class, by symbol id: the owner of its members' static methods.
  typeInstHome: Map[Int, String] = newMap()
  /// The base class (the sealed interface) of each union type instance of the build, by the instance's symbol id (D1547).
  typeInstUnion: Map[Int, String] = newMap()
  /// The class of each case of a union type instance, by the case's symbol id (D1547): `<union class>$<case>`.
  typeInstCase: Map[Int, String] = newMap()
  /// The members of the `impl` blocks of the record type instances, by member symbol id, to the instance's symbol id.
  instMembers: Map[Int, Int] = newMap()
  /// See `TirUnitInput.layoutPolicy`.
  layoutPolicy: Bool = false
}

pub func emptyTirLowerEnv(): TirLowerEnv {
  TirLowerEnv(
    pkg = "",
    callees = newMap(),
    entries = newMap(),
    keys = newMap(),
    keyOf = { id: Int -> None },
    contractsElaborated = false,
    checkedArith = false,
    cases = newMap(),
    lookups = noTirLookups()
  )
}

/// What came of lowering a unit's functions from TIR.
pub record TirCensus {
  lowered: List[String]
  fallbacks: List[String]
  /// The `@externTarget` functions, whose wrapper the code generator emits from the declaration (it names a host member
  /// and has no expression to lower): neither lowered from TIR nor a fallback.
  externs: List[String] = newList()
  /// The closed instances (by symbol id) a call of the unit needed and no AST copy stood for: the unit emits them from the typed IR
  /// (`tirOnlyFunctions`, D1368).
  demandedInstances: Map[Int, Bool] = newMap()
  /// The module values whose initialiser the AST lowering initialises because the typed IR's lowering does not cover it, with the reason
  /// (`tirModuleValInit`).  Not a function of the program, so not a strict violation; the trace names them.
  valFallbacks: List[String] = newList()
  /// The `wire` blocks whose binding initialisers the AST lowering emits because the typed IR's lowering does not cover one (`tirWireInits`),
  /// as `<Wire>: <reason>`.  Unlike a module value this is a strict violation: a wire has no AST-only reason to stay (D1444).
  wireFallbacks: List[String] = newList()
  /// The `wire` blocks whose binding initialisers were lowered from the typed IR, by name.
  wiresLowered: List[String] = newList()
}

pub func newTirCensus(): TirCensus {
  TirCensus(lowered = newList(), fallbacks = newList())
}

/// A package's built TIR as one unit of the code generator: the declarations, the DefPath key of each symbol and the
/// census the unit's functions are counted in.
pub record TirUnitInput {
  pkg: TPackage
  names: Map[Int, String]
  census: TirCensus
  /// Each union's and enum's case symbols in declaration order, by the type's symbol id.
  cases: Map[Int, List[SymbolId]]
  /// The DefPath key of any symbol of the compilation, a dependency's included (the interner the packages were
  /// checked with); `names` answers for the unit's own.
  keyOf: (Int) -> Option[String]
  /// Whether the unit went through `Lyric.Tir.Contracts` (docs/70 section 7.2, D502): its functions' `requires:` and
  /// `ensures:` are asserts in the body.  False for TIR the pass has not seen, whose functions with clauses stay on the
  /// AST path.
  contractsElaborated: Bool
  /// Whether `+`, `-`, `*` and unary `-` on `Int`, `Long`, `UInt` and `ULong` panic on overflow (D163: a user package
  /// not marked as wrapping); false wraps (the standard library).
  checkedArith: Bool
  /// See `TirLowerEnv.rangeSubjects`.
  rangeSubjects: Map[String, String] = newMap()
  /// Every record type `Tir.Mono` made at a layout-divergent argument in the build (D1525), the same list for every unit: the unit that is
  /// its `home` emits the class and the members of its `impl` blocks, and every unit names the class from it (`typeInstClassName`).
  typeInsts: List[TirTypeInstIn] = newList()
  /// Whether `Tir.Mono` ran with the layout policy (D1540): a layout-sensitive generic type's erased members then run only at arguments whose
  /// layout the erased form tells, so a parameter-typed value is rendered as the host object it is.
  layoutPolicy: Bool = false
}

/// A record type `Tir.Mono` made at a layout-divergent argument (`App::Box[uint]`, D1525): its entry, its instance key and the unit
/// (a package name of the build) that holds its class and the members of its `impl` blocks.
pub record TirTypeInstIn {
  tsym: TSymEntry
  key: String
  home: String
  /// The home unit's package as the DefPath keys and the class path spell it (`App.Core`); `home` is the build's own label for the unit,
  /// which for a package built from a file is not the package name.
  homePkg: String
  /// The case symbols of a union instance, in declaration order; empty for a record instance (D1547).
  cases: List[SymbolId] = newList()
}

/// A top-level function's DefPath key, `Pkg::name(P1,P2)` (docs/70 section 4.2), read.
pub record TirFnName {
  pkg: String
  name: String
  arity: Int
  /// Whether the key names an instance of a generic function (`name[Int]`): `Tir.Mono` makes one instance for every package that
  /// calls it, and each package's class lowers it under its own `name__Int` (D990).
  isInstance: Bool
  /// The instance name when a type argument from another package is keyed the way the AST path keys a type written
  /// qualified (`concat__Ws_WsEndpoint` for `Ws.WsEndpoint`, whose bare spelling is `concat__WsEndpoint`); `name` otherwise.
  /// The AST names an instance by the spelling in the source, which the TIR does not keep, so both are looked up.
  altName: String
  /// The generic's own name without type arguments (`two` for `two[String]`): the AST path names the instance of the second and later
  /// overloads of a same-package set `two__o1__String` (`Lyric.Tir.Mono`'s `specBaseNameMono`).
  base: String
  /// The key's function head (`start[Customers.List.Logic::Model]`), kept so a copy's name can be matched against every way the AST
  /// path abbreviates a type argument's package (`astNameAdmits`, D1257).
  head: String = ""
  /// The instance name with every type argument written with its whole package path (`start__Customers_List_Logic_Model`), the spelling
  /// the AST path gives a type it must tell from another of one short name; `name` for a key that is not an instance.
  fullName: String = ""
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

/// The top-level comma-separated parts of `s` (commas inside brackets or parentheses do not split).
func splitTopLevel(s: in String): List[String] {
  val parts: List[String] = newList()
  var depth = 0
  var cur = ""
  var i = 0
  while i < s.length {
    val ch = s[i]
    if ch == '[' or ch == '(' {
      depth = depth + 1
    } else if ch == ']' or ch == ')' {
      depth = depth - 1
    }
    if ch == ',' and depth == 0 {
      parts.add(cur)
      cur = ""
    } else {
      cur = cur + Str.substring(s, i, 1)
    }
    i = i + 1
  }
  parts.add(cur)
  parts
}

func lastSegment(path: in String): String {
  match Str.lastIndexOf(path, "::") {
    case Some(ix) -> Str.substring(path, ix + 2)
    case None -> path
  }
}

/// `lastSegment` with the last segment of the package kept in front (`Std.Core::Option` is `Core_Option`): the key the AST
/// path gives a type the source writes as `Core.Option`.
func qualifiedSegment(path: in String): String {
  match Str.lastIndexOf(path, "::") {
    case Some(ix) -> {
      val pkg = Str.substring(path, 0, ix)
      val tail = match Str.lastIndexOf(pkg, ".") { case Some(d) -> Str.substring(pkg, d + 1); case None -> pkg }
      tail + "_" + Str.substring(path, ix + 2)
    }
    case None -> path
  }
}

func isDigitString(s: in String): Bool {
  if s.length == 0 {
    return false
  }
  var i = 0
  while i < s.length {
    if s[i] < '0' or s[i] > '9' {
      return false
    }
    i = i + 1
  }
  true
}

/// `Lyric.Tir.Mono`'s `typeExprKey` of the type written `ty` in a DefPath key: a type of a package is its bare name, an
/// application `Head[A,B]` is `Head_A_B`, `T?` is `Nullable_T`, `slice[T]` is `Slice_T` and `(A,B)` is `Tup_A_B`.  `None`
/// for a shape this does not mangle (a function type, a type with a space or an array length).
func astTypeKey(ty: in String, qualified: in Bool = false): Option[String] {
  // The TIR spells `List[T]` and `Map[K, V]` by their JVM classes; the AST lowering's instance names use the Lyric names.
  val listHead = "extern java.util.ArrayList`1["
  val mapHead = "extern java.util.HashMap`2["
  if Str.startsWith(ty, listHead) and Str.endsWith(ty, "]") {
    return astTypeKey("List[" + Str.substring(ty, listHead.length), qualified)
  }
  if Str.startsWith(ty, mapHead) and Str.endsWith(ty, "]") {
    return astTypeKey("Map[" + Str.substring(ty, mapHead.length), qualified)
  }
  // The checker's built-in `Task[T]` handle (symbol -1) is spelled `#-1[T]` in a DefPath key; `Lyric.Tir.Mono` names it `Task_<T>`.
  if Str.startsWith(ty, "#-1[") and Str.endsWith(ty, "]") {
    return astTypeKey("Task[" + Str.substring(ty, 4), qualified)
  }
  // A function type, `func(in A, in B):R`, is `Fn_<A>_<B>_<R>` in `Lyric.Tir.Mono`'s `typeExprKey` (no `_` between an empty parameter list and the
  // result's separator is dropped: `Fn__R`).
  if Str.startsWith(ty, "func(") {
    return astFuncKey(ty, qualified)
  }
  if ty.length == 0 or Str.contains(ty, " ") {
    return None
  }
  // A value type argument (`first[3, Int]`) is named `V<n>` by `Lyric.Tir.Mono`'s `typeExprKey` (D1247).
  if isDigitString(ty) {
    return Some(value = "V" + ty)
  }
  if Str.endsWith(ty, "?") {
    return match astTypeKey(Str.substring(ty, 0, ty.length - 1), qualified) {
      case Some(k) -> Some(value = "Nullable_" + k)
      case None -> None
    }
  }
  if ty[0] == '(' {
    if not Str.endsWith(ty, ")") {
      return None
    }
    return match astTypeKeys(Str.substring(ty, 1, ty.length - 2), qualified) {
      case Some(k) -> Some(value = "Tup_" + k)
      case None -> None
    }
  }
  match Str.indexOf(ty, "[") {
    case None -> Some(value = if qualified { qualifiedSegment(ty) } else { lastSegment(ty) })
    case Some(open) -> {
      if not Str.endsWith(ty, "]") {
        return None
      }
      val headPath = Str.substring(ty, 0, open)
      val head = if qualified { qualifiedSegment(headPath) } else { lastSegment(headPath) }
      val inner = Str.substring(ty, open + 1, ty.length - open - 2)
      if head == "array" {
        return astArrayKey(inner, qualified)
      }
      match astTypeKeys(inner, qualified) {
        case None -> None
        case Some(k) -> Some(value = if head == "slice" { "Slice_" + k } else { head + "_" + k })
      }
    }
  }
}

/// `Lyric.Tir.Mono`'s key of `array[N, T]`: `Arr` and the length as a value argument (`V2`), `_`, the element's key.  The length
/// is a literal in the TIR key; an element this does not mangle, or a length that is not a number, gives `None`.
func astArrayKey(inner: in String, qualified: in Bool = false): Option[String] {
  val parts = splitTopLevel(inner)
  if parts.count != 2 or parts[0].length == 0 {
    return None
  }
  var i = 0
  while i < parts[0].length {
    val ch = parts[0][i]
    if ch < '0' or ch > '9' {
      return None
    }
    i = i + 1
  }
  match astTypeKey(parts[1], qualified) {
    case Some(k) -> Some(value = "ArrV" + parts[0] + "_" + k)
    case None -> None
  }
}

/// The instance-name key of a function type written `func(in A, in B):R`.
func astFuncKey(ty: in String, qualified: in Bool): Option[String] {
  val close = closingParen(ty, 4)
  if close < 0 or not Str.startsWith(Str.substring(ty, close), "):") {
    return None
  }
  val params = Str.substring(ty, 5, close - 5)
  val ret = Str.substring(ty, close + 2)
  var acc = ""
  if params.length > 0 {
    var first = true
    for part in splitTopLevel(params) {
      var p = Str.trim(part)
      for mode in ["inout ", "out ", "in "] {
        if Str.startsWith(p, mode) {
          p = Str.substring(p, mode.length)
        }
      }
      match astTypeKey(p, qualified) {
        case None -> return None
        case Some(k) -> {
          acc = if first { k } else { acc + "_" + k }
          first = false
        }
      }
    }
  }
  match astTypeKey(ret, qualified) {
    case None -> None
    case Some(r) -> Some(value = "Fn_" + acc + "_" + r)
  }
}

func astTypeKeys(list: in String, qualified: in Bool = false): Option[String] {
  val parts = splitTopLevel(list)
  var acc = ""
  var i = 0
  while i < parts.count {
    match astTypeKey(parts[i], qualified) {
      case None -> {
        return None
      }
      case Some(k) -> {
        acc = if i == 0 { k } else { acc + "_" + k }
      }
    }
    i = i + 1
  }
  Some(value = acc)
}

/// Every name the AST path may give a type: its path (`Customers.List.Logic::Msg`) written with the last `k` segments for each `k`
/// (the AST qualifies a type argument as far as it must to tell two types of one short name apart), and an application with every
/// combination of its head's and arguments' spellings (`SessionMsg_Customers_List_Logic_Msg`).  A type with no path spelling
/// (a tuple, a nullable, an array, a host type) has the AST's one name for it.
func astTypeSpellings(ty: in String): List[String] {
  val res: List[String] = newList()
  val single = astTypeKey(ty)
  if ty.length == 0 or ty[0] == '(' or Str.endsWith(ty, "?") or Str.startsWith(ty, "extern ") or isDigitString(ty) {
    match single {
      case Some(k) -> res.add(k)
      case None -> ()
    }
    return res
  }
  match Str.indexOf(ty, "[") {
    case None -> {
      val parts = pathSegments(ty)
      var k = 1
      while k <= parts.count {
        var acc = ""
        var i = parts.count - k
        while i < parts.count {
          acc = if i == parts.count - k { parts[i] } else { acc + "_" + parts[i] }
          i = i + 1
        }
        res.add(acc)
        k = k + 1
      }
      res
    }
    case Some(open) -> {
      if not Str.endsWith(ty, "]") {
        return res
      }
      val headPath = Str.substring(ty, 0, open)
      if headPath == "array" or headPath == "slice" {
        match single {
          case Some(k) -> res.add(k)
          case None -> ()
        }
        return res
      }
      val inner = Str.substring(ty, open + 1, ty.length - open - 2)
      val heads = astTypeSpellings(headPath)
      var combos: List[String] = newList()
      var first = true
      for part in splitTopLevel(inner) {
        val vs = astTypeSpellings(part)
        val next: List[String] = newList()
        if first {
          for v in vs {
            next.add(v)
          }
        } else {
          for c in combos {
            for v in vs {
              if next.count < 512 {
                next.add(c + "_" + v)
              }
            }
          }
        }
        combos = next
        first = false
      }
      for h in heads {
        for c in combos {
          if res.count < 512 {
            res.add(h + "_" + c)
          }
        }
      }
      res
    }
  }
}

/// The segments of a type path: `Customers.List.Logic::Msg` is `Customers`, `List`, `Logic`, `Msg`; `Msg` is `Msg`.
func pathSegments(path: in String): List[String] {
  val res: List[String] = newList()
  var cur = ""
  var i = 0
  while i < path.length {
    val ch = path[i]
    if ch == '.' {
      res.add(cur)
      cur = ""
    } else if ch == ':' {
      if i + 1 < path.length and path[i + 1] == ':' {
        res.add(cur)
        cur = ""
        i = i + 1
      }
    } else {
      cur = cur + Str.substring(path, i, 1)
    }
    i = i + 1
  }
  res.add(cur)
  res
}

/// `head` (`start[Customers.List.Logic::Model]`) named with each type argument written with its whole package path: the longest of
/// `astTypeSpellings`.  `astInstanceName` of the head when an argument has no path spelling.
func astFullInstanceName(head: in String): String {
  match Str.indexOf(head, "[") {
    case None -> head
    case Some(open) -> {
      if not Str.endsWith(head, "]") {
        return head
      }
      var res = Str.substring(head, 0, open)
      for part in splitTopLevel(Str.substring(head, open + 1, head.length - open - 2)) {
        val vs = astTypeSpellings(part)
        if vs.count == 0 {
          return astInstanceName(head)
        }
        res = res + "__" + vs[vs.count - 1]
      }
      res
    }
  }
}

/// Whether the AST copy `declName` is an instance of the generic function written `head` (`start[Customers.List.Logic::Model]`): the
/// base name, then each type argument spelled any way the AST abbreviates it, `__`-separated (D1257).
pub func astNameAdmits(head: in String, declName: in String): Bool {
  match Str.indexOf(head, "[") {
    case None -> false
    case Some(open) -> {
      if not Str.endsWith(head, "]") {
        return false
      }
      val prefix = Str.substring(head, 0, open) + "__"
      if not Str.startsWith(declName, prefix) {
        return false
      }
      val parts = splitTopLevel(Str.substring(head, open + 1, head.length - open - 2))
      astArgsAdmit(parts, 0, Str.substring(declName, prefix.length))
    }
  }
}

func astArgsAdmit(parts: in List[String], idx: in Int, rest: in String): Bool {
  if idx >= parts.count {
    return rest.length == 0
  }
  for v in astTypeSpellings(parts[idx]) {
    if idx == parts.count - 1 {
      if rest == v {
        return true
      }
    } else if Str.startsWith(rest, v + "__") {
      if astArgsAdmit(parts, idx + 1, Str.substring(rest, v.length + 2)) {
        return true
      }
    }
  }
  false
}

/// The name the AST lowering gives the instance `base[A,B]` of a generic function (`base__A__B`, `Lyric.Tir.Mono`'s
/// `specFuncName`: one `__` segment per type argument, each mangled by `astTypeKey`).  A key with an argument this does not
/// mangle is returned unchanged and finds no function.
pub func astInstanceName(name: in String, qualified: in Bool = false): String {
  match Str.indexOf(name, "[") {
    case None -> name
    case Some(open) -> {
      if not Str.endsWith(name, "]") {
        return name
      }
      val base = Str.substring(name, 0, open)
      val inner = Str.substring(name, open + 1, name.length - open - 2)
      val parts = splitTopLevel(inner)
      var res = base
      var i = 0
      while i < parts.count {
        match astTypeKey(parts[i], qualified) {
          case None -> {
            return name
          }
          case Some(k) -> {
            res = res + "__" + k
          }
        }
        i = i + 1
      }
      res
    }
  }
}

/// `key` with each `extern <host>` type argument written by the alias of an `extern type` of that host: the TIR names a host
/// type by the host's name (`keepFirst[extern java.lang.Object]`), the AST lowering names an instance by the type as the call
/// wrote it (`keepFirst__JObj`), so a key rewritten with `alias` (host name to the alias, from the program's `extern type`
/// declarations) reads as that name.  An argument with no alias, or a host applied to arguments, is left as it is.
pub func aliasExternArgs(key: in String, alias: in Map[String, String]): String {
  if not Str.contains(key, "extern ") {
    return key
  }
  var res = ""
  var i = 0
  while i < key.length {
    if Str.startsWith(Str.substring(key, i), "extern ") {
      var j = i + 7
      while j < key.length and key[j] != ',' and key[j] != ']' and key[j] != ')' and key[j] != '[' {
        j = j + 1
      }
      val host = Str.substring(key, i + 7, j - i - 7)
      val applied = j < key.length and key[j] == '['
      match mapGet(alias, host) {
        case Some(a) -> {
          if applied {
            res = res + "extern "
            i = i + 7
          } else {
            res = res + a
            i = j
          }
        }
        case None -> {
          res = res + "extern "
          i = i + 7
        }
      }
    } else {
      res = res + Str.substring(key, i, 1)
      i = i + 1
    }
  }
  res
}

/// The index of the first `(` of `s` that is not inside `[...]`: a type argument written as a tuple (`name[(Int,String)](T)`) holds one.
func parenOutsideBrackets(s: in String): Option[Int] {
  var depth = 0
  var i = 0
  while i < s.length {
    val ch = s[i]
    if ch == '[' {
      depth = depth + 1
    } else if ch == ']' {
      depth = depth - 1
    } else if ch == '(' and depth == 0 {
      return Some(value = i)
    }
    i = i + 1
  }
  None
}

/// Whether `s` has a `::` that is not inside `[...]`: the key of a member of a generic type (`Box[T]::$impl(Named)::label()`) writes the
/// type's parameters before the separator, a type argument that is a qualified name (`f[Pkg::Rec]`) has one inside.
func hasPathSeparatorOutsideBrackets(s: in String): Bool {
  var depth = 0
  var i = 0
  while i + 1 < s.length {
    if s[i] == '[' {
      depth = depth + 1
    } else if s[i] == ']' {
      depth = depth - 1
    } else if depth == 0 and s[i] == ':' and s[i + 1] == ':' {
      return true
    }
    i = i + 1
  }
  false
}

/// Whether `head` (the key from after the package to the first `(`) names an instance of a member of a type, `Owner::name[Args]`: it has
/// arguments and its base holds exactly one `::`, which is not that of an `impl` member.
func isMemberInstanceHead(head: in String, base: in String): Bool {
  if not Str.contains(head, "[") or Str.contains(base, "$") {
    return false
  }
  match Str.indexOf(base, "::") {
    case Some(ix) -> not Str.contains(Str.substring(base, ix + 2), "::") and ix > 0 and ix + 2 < base.length
    case None -> false
  }
}

/// `head` without its owner and the `::` after it, whose arguments are then checked as any function's are.
func memberPartOfHead(base: in String, head: in String): String {
  match Str.indexOf(base, "::") {
    case Some(ix) -> Str.substring(head, ix + 2)
    case None -> head
  }
}

/// Reads a top-level function's DefPath key, `Pkg::name(P1,P2)`; `None` for the key of a type, a method declared in a
/// type's body (an instance method of its class, lowered by a different path of the AST lowering), an `impl` member or
/// anything else.
pub func tirTopLevelFn(key: in String): Option[TirFnName] {
  match Str.indexOf(key, "::") {
    case None -> None
    case Some(sep) -> {
      val rest = Str.substring(key, sep + 2)
      match parenOutsideBrackets(rest) {
        case None -> None
        case Some(open) -> {
          val head = Str.substring(rest, 0, open)
          val base = match Str.indexOf(head, "[") { case Some(b) -> Str.substring(head, 0, b); case None -> head }
          // The instance of a member of a generic type at closed owner arguments (`Box::label[char]`, D1512) is a function like any
          // instance: its owner's name is part of the head.
          val ownerInstance = isMemberInstanceHead(head, base)
          val checked = if ownerInstance { memberPartOfHead(base, head) } else { head }
          if (Str.contains(base, "::") and not ownerInstance) or not Str.endsWith(rest, ")") or hasPathSeparatorOutsideBrackets(checked) {
            return None
          }
          val params = Str.substring(rest, open + 1, rest.length - open - 2)
          Some(
            value = TirFnName(
              pkg = Str.substring(key, 0, sep),
              name = astInstanceName(head),
              arity = paramCount(params),
              isInstance = Str.contains(head, "["),
              altName = astInstanceName(head, true),
              base = base,
              head = head,
              fullName = astFullInstanceName(head)
            )
          )
        }
      }
    }
  }
}

/// A method declared in a type's body, `Pkg::Type::name(P1,P2)` (the receiver is the first parameter), or an `impl` member,
/// `Pkg::Target::$impl(Iface)::name(P1,P2)`.
pub record TirMethodName {
  pkg: String
  owner: String
  name: String
  arity: Int
  isImpl: Bool
}

/// The index of the `)` that closes the `(` at `open` in `s`, or -1.
func closingBracket(s: in String, open: in Int): Int {
  var depth = 0
  var i = open
  while i < s.length {
    if s[i] == '[' {
      depth = depth + 1
    } else if s[i] == ']' {
      depth = depth - 1
      if depth == 0 {
        return i
      }
    }
    i = i + 1
  }
  -1
}

func closingParen(s: in String, open: in Int): Int {
  var depth = 0
  var i = open
  while i < s.length {
    if s[i] == '(' {
      depth = depth + 1
    } else if s[i] == ')' {
      depth = depth - 1
      if depth == 0 {
        return i
      }
    }
    i = i + 1
  }
  -1
}

/// The simple name of the class of `pkg` that holds the members of an `impl` whose target is written `target`: the
/// target's name without `pkg`'s own prefix, a target of another package written qualified keeping its path with `_`
/// for `.` (#10490).
pub func implClassNameJvm(target: in String, pkg: in String): String {
  val local = if Str.startsWith(target, pkg + ".") { Str.substring(target, pkg.length + 1) } else { target }
  var res = ""
  var i = 0
  while i < local.length {
    if local[i] == '.' {
      res = res + "_"
    } else {
      res = res + local.substring(i, 1)
    }
    i = i + 1
  }
  res
}

/// Reads a method's DefPath key (see `TirMethodName`); `None` for anything else.
pub func tirMethodKey(key: in String): Option[TirMethodName] {
  match Str.indexOf(key, "::") {
    case None -> None
    case Some(sep) -> {
      val pkg = Str.substring(key, 0, sep)
      val rest = Str.substring(key, sep + 2)
      match Str.indexOf(rest, "::$impl") {
        case Some(ix) -> {
          // The type of an `impl` of a generic type is written with its parameters (`Box[T]::$impl(Named)`), and an `impl` can have
          // arguments of its own (`Label::$impl[Int](Echo)`); the class the member belongs to is the type's name.
          val ownerKey = Str.substring(rest, 0, ix)
          val written = match Str.indexOf(ownerKey, "[") {
            case Some(b) -> Str.substring(ownerKey, 0, b)
            case None -> ownerKey
          }
          val owner = implClassNameJvm(written, pkg)
          if Str.contains(owner, "::") {
            return None
          }
          var open = ix + 7
          if open < rest.length and rest[open] == '[' {
            val cb = closingBracket(rest, open)
            if cb < 0 {
              return None
            }
            open = cb + 1
          }
          if open >= rest.length or rest[open] != '(' {
            return None
          }
          val close = closingParen(rest, open)
          if close < 0 {
            return None
          }
          val tail = Str.substring(rest, close + 1)
          if not Str.startsWith(tail, "::") {
            return None
          }
          match tirTopLevelFn(pkg + "::" + Str.substring(tail, 2)) {
            case Some(n) -> Some(value = TirMethodName(pkg = pkg, owner = owner, name = n.name, arity = n.arity, isImpl = true))
            case None -> None
          }
        }
        case None -> match Str.indexOf(rest, "(") {
          case None -> None
          case Some(open) -> {
            val head = Str.substring(rest, 0, open)
            if not Str.endsWith(rest, ")") or Str.contains(head, "$") {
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
                Some(value = TirMethodName(pkg = pkg, owner = owner, name = name, arity = paramCount(params), isImpl = false))
              }
            }
          }
        }
      }
    }
  }
}

pub func dottedOfJvmPath(path: in String): String {
  var res = ""
  var i = 0
  while i < path.length {
    if path[i] == '/' {
      res = res + "."
    } else {
      res = res + path.substring(i, 1)
    }
    i = i + 1
  }
  res
}

/// The callable symbols of the unit's package: each top-level function that no other of the same name overloads,
/// looked up as `<jvm package path>/<name>` through `lookup`, which answers from the code generator's signature
/// registry.
pub func buildTirLowerEnv(unit: in TirUnitInput, pkgPath: in String, lookups: in TirLookups): TirLowerEnv {
  val unitPkg = dottedOfJvmPath(pkgPath)
  // A name the unit's own package declares is not made ambiguous by another package's instance of the same name.
  val ownNames: Map[String, Bool] = newMap()
  for f in unit.pkg.funcs {
    match mapGet(unit.names, f.sym.id) {
      case Some(key) -> match tirTopLevelFn(key) {
        case Some(n) -> if n.pkg == unitPkg { ownNames.add(n.name, true) }
        case None -> ()
      }
      case None -> ()
    }
  }
  val counts: Map[String, Int] = newMap()
  // Instances that share a head (`CarryLib::__lyric_checked_Tank[String]`) are one function under the AST lowering's name: a carried
  // generic reaches the declaring package's own checker and the checker the consumer writes for its boundary (D1371), two syms of
  // one name and one instantiation, so they are counted once and every call of either links to the one copy.
  val seenHeads: Map[String, Bool] = newMap()
  for f in unit.pkg.funcs {
    match mapGet(unit.names, f.sym.id) {
      case Some(key) -> match tirTopLevelFn(key) {
        case Some(n) -> if n.pkg == unitPkg or not ownNames.containsKey(n.name) {
          val dup = n.isInstance and n.head != "" and seenHeads.containsKey(n.head + "/" + toString(n.arity))
          if n.isInstance and n.head != "" {
            seenHeads.add(n.head + "/" + toString(n.arity), true)
          }
          if not dup {
            match mapGet(counts, n.name) {
              case Some(k) -> counts.add(n.name, k + 1)
              case None -> counts.add(n.name, 1)
            }
          }
        }
        case None -> ()
      }
      case None -> ()
    }
  }
  val declared: Map[String, Bool] = newMap()
  for nm in mapKeys(counts) {
    declared.add(nm, true)
  }
  val instanceCounts: Map[String, Int] = newMap()
  for f in unit.pkg.funcs {
    match mapGet(unit.names, f.sym.id) {
      case Some(key) -> match tirTopLevelFn(key) {
        case Some(n) -> if n.isInstance {
          match mapGet(instanceCounts, n.name) {
            case Some(k) -> instanceCounts.add(n.name, k + 1)
            case None -> instanceCounts.add(n.name, 1)
          }
        }
        case None -> ()
      }
      case None -> ()
    }
  }
  val overloadedFns: Map[String, Bool] = newMap()
  val arities: Map[String, Bool] = newMap()
  for f in unit.pkg.funcs {
    match mapGet(unit.names, f.sym.id) {
      case Some(key) -> match tirTopLevelFn(key) {
        case Some(n) -> if n.pkg == unitPkg {
          match mapGet(counts, n.name) {
            case Some(k) -> if k > 1 {
              overloadedFns.add(n.name, true)
              val ak = n.name + "/" + toString(n.arity)
              if arities.containsKey(ak) {
                overloadedFns.add(ak, true)
              } else {
                arities.add(ak, true)
              }
            }
            case None -> ()
          }
        }
        case None -> ()
      }
      case None -> ()
    }
  }
  val sharedInstanceNames: Map[String, Bool] = newMap()
  for nm in mapKeys(instanceCounts) {
    match mapGet(instanceCounts, nm) {
      case Some(k) -> if k > 1 { sharedInstanceNames.add(nm, true) }
      case None -> ()
    }
  }
  val callees: Map[Int, TirCallee] = newMap()
  for f in unit.pkg.funcs {
    match mapGet(unit.names, f.sym.id) {
      case Some(key) -> match tirTopLevelFn(key) {
        case Some(n) -> {
          val unique = match mapGet(counts, n.name) { case Some(k) -> k == 1; case None -> false }
          if unique and (n.pkg == unitPkg or not ownNames.containsKey(n.name)) {
            if n.isInstance {
              match instanceCalleeAmong(lookups, pkgPath + "/", n, f.params.count, false) {
                case Some(cl) -> callees.add(f.sym.id, cl)
                case None -> ()
              }
            } else {
              match lookups.callee(pkgPath + "/" + n.name) {
                case Some(cl) -> callees.add(f.sym.id, cl)
                case None -> if n.altName != n.name {
                  match lookups.callee(pkgPath + "/" + n.altName) {
                    case Some(cl) -> callees.add(f.sym.id, cl)
                    case None -> ()
                  }
                }
              }
            }
          }
        }
        case None -> ()
      }
      case None -> ()
    }
  }
  val entries: Map[Int, TSymEntry] = newMap()
  for en in unit.pkg.symbols {
    entries.add(en.sym.id, en)
  }
  val dup: Map[String, Bool] = newMap()
  val seen: Map[String, Bool] = newMap()
  // A generic member stays one erased method, and the instances `Tir.Mono` made of it for a call through an interface
  // (`Label::$impl[Int](Echo)::id(Label,V)`) read as members of the same name: they are that method, not overloads of it.
  val genericMemberNames: Map[String, Bool] = newMap()
  val instanceIds: Map[Int, Bool] = newMap()
  for f in unit.pkg.funcs {
    match mapGet(unit.names, f.sym.id) {
      case Some(k) -> match tirMethodKey(k) {
        case Some(m) -> if f.typeParams.count > 0 {
          genericMemberNames.add(m.pkg + "::" + m.owner + "::" + m.name + "/" + toString(m.arity), true)
        }
        case None -> ()
      }
      case None -> ()
    }
  }
  for f in unit.pkg.funcs {
    match mapGet(unit.names, f.sym.id) {
      case Some(k) -> match tirMethodKey(k) {
        case Some(m) -> if f.typeParams.count == 0 and genericMemberNames.containsKey(m.pkg + "::" + m.owner + "::" + m.name + "/" + toString(m.arity)) {
          instanceIds.add(f.sym.id, true)
        }
        case None -> ()
      }
      case None -> ()
    }
  }
  for id in mapKeys(unit.names) {
    if instanceIds.containsKey(id) {
      continue
    }
    match mapGet(unit.names, id) {
      case Some(k) -> match tirMethodKey(k) {
        case Some(m) -> {
          val mk = m.pkg + "::" + m.owner + "::" + m.name
          if seen.containsKey(mk) {
            dup.add(mk, true)
          } else {
            seen.add(mk, true)
          }
          val ak = mk + "/" + toString(m.arity)
          if seen.containsKey(ak) {
            dup.add(ak, true)
          } else {
            seen.add(ak, true)
          }
        }
        case None -> ()
      }
      case None -> ()
    }
  }
  val typeInstClass: Map[Int, String] = newMap()
  val typeInstHome: Map[Int, String] = newMap()
  val typeInstUnion: Map[Int, String] = newMap()
  val typeInstCase: Map[Int, String] = newMap()
  val instMembers: Map[Int, Int] = newMap()
  val instLayouts: Map[String, List[TirField]] = newMap()
  val claimedClasses: Map[String, String] = newMap()
  val symEntryById: Map[Int, TSymEntry] = newMap()
  for en in unit.pkg.symbols {
    symEntryById.add(en.sym.id, en)
  }
  for ti in unit.typeInsts {
    val cls = typeInstClassName(dottedToPath(ti.homePkg), ti.key, ti.homePkg)
    match mapGet(claimedClasses, cls) {
      case Some(other) -> if other != ti.key {
        unit.census.fallbacks.add(
          "the type instance " + ti.key + " has the class name " + cls + ", which is also that of " + other
        )
      }
      case None -> {
        claimedClasses.add(cls, ti.key)
        typeInstHome.add(ti.tsym.sym.id, ti.homePkg)
        if ti.cases.count > 0 {
          typeInstUnion.add(ti.tsym.sym.id, cls)
          for cs in ti.cases {
            match mapGet(symEntryById, cs.id) {
              case Some(_) -> match instCaseNameOf(unit.keyOf(cs.id)) {
                case Some(cn) -> {
                  val ccls = caseClassName(cls, cn)
                  match mapGet(claimedClasses, ccls) {
                    case Some(other) -> if other != ti.key + "::" + cn {
                      unit.census.fallbacks.add(
                        "the case " + cn + " of the type instance " + ti.key + " has the class name " + ccls + ", which is also that of " +
                          other
                      )
                    }
                    case None -> {
                      claimedClasses.add(ccls, ti.key + "::" + cn)
                      typeInstCase.add(cs.id, ccls)
                    }
                  }
                }
                case None -> unit.census.fallbacks.add(
                  "a case of the type instance " + ti.key + " that has no name"
                )
              }
              case None -> unit.census.fallbacks.add(
                "a case of the type instance " + ti.key + " that the typed IR does not declare"
              )
            }
          }
        } else {
          typeInstClass.add(ti.tsym.sym.id, cls)
        }
      }
    }
  }
  for im in unit.pkg.impls {
    match im.target {
      case TNamed(ts, targs) -> if targs.count == 0 and (typeInstClass.containsKey(ts.id) or typeInstUnion.containsKey(ts.id)) {
        for m in im.members {
          instMembers.add(m.id, ts.id)
        }
      }
      case _ -> ()
    }
  }
  val instLookups = lookups.copy(
    layout = { k: String ->
      match mapGet(instLayouts, k) {
        case Some(l) -> Some(value = l)
        case None -> lookups.layout(k)
      }
    }
  )
  val env0 = TirLowerEnv(
    pkg = dottedOfJvmPath(pkgPath),
    callees = callees,
    entries = entries,
    keys = unit.names,
    keyOf = unit.keyOf,
    contractsElaborated = unit.contractsElaborated,
    checkedArith = unit.checkedArith,
    cases = unionCasesOf(unit),
    lookups = instLookups,
    dupMethods = dup,
    overloadedFns = overloadedFns,
    generators = generatorsOf(unit),
    rangeSubjects = unit.rangeSubjects,
    declared = declared,
    sharedInstanceNames = sharedInstanceNames,
    demanded = unit.census.demandedInstances,
    bodiedInstances = bodiedInstancesOf(unit),
    hostInstances = hostInstancesOf(unit),
    wireMembers = wireMemberKeysOf(unit),
    typeInstClass = typeInstClass,
    typeInstHome = typeInstHome,
    typeInstUnion = typeInstUnion,
    typeInstCase = typeInstCase,
    instMembers = instMembers,
    layoutPolicy = unit.layoutPolicy
  )
  // The layouts, once every instance has its class (a field may be another instance).
  for ti in unit.typeInsts {
    match mapGet(typeInstClass, ti.tsym.sym.id) {
      case Some(cls) -> {
        val fs: List[TirField] = newList()
        var ok = true
        for f in ti.tsym.fields {
          match jvmTyOf(env0, f.ty) {
            case Some(JVoid) -> fs.add(TirField(name = f.name, ty = objectJvm()))
            case Some(t) -> fs.add(TirField(name = f.name, ty = t))
            case None -> {
              ok = false
            }
          }
        }
        if ok {
          instLayouts.add(cls, fs)
        } else {
          unit.census.fallbacks.add("the type instance " + ti.key + " has a field the code generator has no type for")
        }
      }
      case None -> ()
    }
    for cs in ti.cases {
      match mapGet(typeInstCase, cs.id) {
        case Some(ccls) -> match mapGet(symEntryById, cs.id) {
          case Some(cen) -> {
            val fs: List[TirField] = newList()
            var ok = true
            var fi = 0
            for f in cen.fields {
              match jvmTyOf(env0, f.ty) {
                case Some(JVoid) -> fs.add(TirField(name = caseFieldName(f.name, fi), ty = objectJvm()))
                case Some(t) -> fs.add(TirField(name = caseFieldName(f.name, fi), ty = t))
                case None -> {
                  ok = false
                }
              }
              fi = fi + 1
            }
            if ok {
              instLayouts.add(ccls, fs)
            } else {
              unit.census.fallbacks.add("a case of the type instance " + ti.key + " has a field the code generator has no type for")
            }
          }
          case None -> ()
        }
        case None -> ()
      }
    }
  }
  env0
}

/// The field name of a payload field of a case: its declared name, or `field<i>` for a positional one (as `lowerUnion` names it).
func caseFieldName(name: in String, index: in Int): String {
  if name.length > 0 {
    name
  } else {
    "field" + toString(index)
  }
}

/// The case name of a union instance's case from its DefPath key (`App::Wrap[uint]::Two`): the text after the last `::`.
pub func instCaseNameOf(key: in Option[String]): Option[String] {
  match key {
    case None -> None
    case Some(k) -> match Str.lastIndexOf(k, "::") {
      case Some(i) -> if i + 2 < k.length { Some(value = Str.substring(k, i + 2)) } else { None }
      case None -> None
    }
  }
}

func wireMemberKeysOf(unit: in TirUnitInput): Map[String, Bool] {
  val res: Map[String, Bool] = newMap()
  for w in unit.pkg.wires {
    for m in w.members {
      match mapGet(unit.names, m.sym.id) {
        case Some(k) -> res.add(k, true)
        case None -> ()
      }
    }
  }
  res
}

func bodiedInstancesOf(unit: in TirUnitInput): Map[Int, Bool] {
  val res: Map[Int, Bool] = newMap()
  for f in unit.pkg.funcs {
    if f.typeParams.count == 0 and isSome(f.body) {
      match mapGet(unit.names, f.sym.id) {
        case Some(key) -> match tirTopLevelFn(key) {
          case Some(n) -> if n.isInstance or isShowHelper(n) { res.add(f.sym.id, true) }
          case None -> ()
        }
        case None -> ()
      }
    }
  }
  res
}

/// A function of another package that its interface does not export, called from a carried generic's body (`CarryLib::scale` from the instance
/// `outer2[Int]` in the consumer): the function is a hidden export of the package's class, `public static` under its own name with the
/// signature the checker gave it (docs/70 section 9.4, D1222).  Only a plain function with `in` parameters is called this way.
func hiddenExportCallee(c: in LCtx, sym: in SymbolId): Option[TirCallee] {
  val sig = match mapGet(c.env.entries, sym.id) {
    case Some(en) -> match en.sig { case Some(sg) -> sg; case None -> return None }
    case None -> return None
  }
  match keyOfSym(c.env, sym) {
    case Some(key) -> match tirTopLevelFn(key) {
      case Some(n) -> if not n.isInstance and n.pkg != c.env.pkg and not Str.contains(n.name, ".") and not c.env.overloadedFns.containsKey(n.name) {
        val ps: List[JvmType] = newList()
        for p in sig.params {
          match p.mode {
            case TMIn -> ()
            case _ -> return None
          }
          match jvmTyOf(c.env, p.ty) {
            case Some(t) -> ps.add(match t { case JVoid -> objectJvm(); case _ -> t })
            case None -> return None
          }
        }
        match jvmTyOf(c.env, sig.ret) {
          case Some(r) -> restoredFuncCallee(
            c,
            n,
            TirCallee(owner = dottedToPath(n.pkg), name = n.name, params = ps, ret = r),
            sig.params.count
          )
          case None -> None
        }
      } else {
        None
      }
      case None -> None
    }
    case None -> None
  }
}

/// The callee `found` (what the signature registry holds for the function `n` of another package), bound by the linkage table of the
/// package's interface when it records one for the JVM: the class and member name the producer emitted (docs/70 section 9.5, D1550,
/// D1552).  The parameter and result types stay the checker's.  A function the table lacks is reported (I0009), never guessed; a
/// package whose interface records no table (built before its producer wrote one) keeps the reconstructed names.
func restoredFuncCallee(c: in LCtx, n: in TirFnName, found: in TirCallee, argCount: in Int): Option[TirCallee] {
  match restoredJvmLinksOfPackage(n.pkg) {
    case None -> Some(value = found)
    case Some(links) -> match jvmFuncLinkOf(links, n.name, argCount) {
      case Some(entry) -> Some(
        value = TirCallee(
          owner = entry.owner,
          name = entry.name,
          params = found.params,
          ret = found.ret
        )
      )
      case None -> {
        fail(
          c,
          "I0009: the interface of package '" + n.pkg + "' records no jvm linkage for the function '" + n.name + "' with " +
            toString(argCount) +
            " parameter(s); rebuild the package with a compiler that records it"
        )
        None
      }
    }
  }
}

/// A structural renderer the typed IR synthesises for a generic type (`__lyric_str_<type>`): a function with no AST copy, emitted from the
/// typed IR into the class of the unit that calls it, as a closed instance is (D1304 stage 3, D1396).
func isShowHelper(n: in TirFnName): Bool {
  not n.isInstance and isPipelineHelperName(n.name)
}

func hostInstancesOf(unit: in TirUnitInput): Map[Int, Bool] {
  val res: Map[Int, Bool] = newMap()
  for f in unit.pkg.funcs {
    if f.externTarget != "" and f.typeParams.count == 0 {
      match mapGet(unit.names, f.sym.id) {
        case Some(key) -> match tirTopLevelFn(key) {
          case Some(n) -> if n.isInstance { res.add(f.sym.id, true) }
          case None -> ()
        }
        case None -> ()
      }
    }
  }
  res
}

func generatorsOf(unit: in TirUnitInput): Map[Int, Bool] {
  val res: Map[Int, Bool] = newMap()
  for f in unit.pkg.funcs {
    if f.isGenerator {
      res.add(f.sym.id, true)
    }
  }
  res
}

/// The case symbols of each union the unit's TIR reaches, a dependency's included: the unit's own table, and every case
/// entry by the union its result names.
func unionCasesOf(unit: in TirUnitInput): Map[Int, List[SymbolId]] {
  val res: Map[Int, List[SymbolId]] = newMap()
  for id in mapKeys(unit.cases) {
    match mapGet(unit.cases, id) {
      case Some(cs) -> res.add(id, cs)
      case None -> ()
    }
  }
  for en in unit.pkg.symbols {
    match en.kind {
      case TSkCase -> match en.sig {
        case Some(sg) -> match sg.ret {
          case TNamed(u, _) -> match mapGet(res, u.id) {
            case Some(cs) -> {
              var known = false
              for k in cs {
                if k.id == en.sym.id {
                  known = true
                }
              }
              if not known {
                cs.add(en.sym)
              }
            }
            case None -> {
              val cs: List[SymbolId] = newList()
              cs.add(en.sym)
              res.add(u.id, cs)
            }
          }
          case _ -> ()
        }
        case None -> ()
      }
      case _ -> ()
    }
  }
  res
}

/// The DefPath key of `sym`: the unit's own table first, then the interner's.
func keyOfSym(env: in TirLowerEnv, sym: in SymbolId): Option[String] {
  match mapGet(env.keys, sym.id) {
    case Some(k) -> Some(value = k)
    case None -> env.keyOf(sym.id)
  }
}

/// Whether the build reports how many functions were lowered from TIR and why the others were not: `--via-tir`
/// (`LYRIC_JVM_TIR_REPORT=1`), the per-function trace or a census file asks for it.  A build that lowers every function prints nothing.
pub func tirCensusRequested(): Bool {
  Environment.getVarOrDefault("LYRIC_JVM_TIR_REPORT", "") == "1" or
    Environment.getVarOrDefault("LYRIC_JVM_VIA_TIR_TRACE", "") == "1" or
    Environment.getVarOrDefault("LYRIC_JVM_TIR_CENSUS_FILE", "") != ""
}

/// The functions and module values of `label`'s census that have no typed-IR lowering, one line each: `<label>: <function>: <reason>`.  The
/// typed IR is the only lowering (D1125, D1438), so each one is a `J0010`.
pub func tirStrictViolations(label: in String, c: in TirCensus): List[String] {
  val bad: List[String] = newList()
  for f in c.fallbacks {
    bad.add(label + ": " + f)
  }
  for v in c.valFallbacks {
    bad.add(label + ": " + v)
  }
  for w in c.wireFallbacks {
    bad.add(label + ": wire " + w)
  }
  bad
}

/// Prints census lines to stderr, or, when `LYRIC_JVM_TIR_CENSUS_FILE` names a path, writes them to `<path>.<millis>.<tag>` instead under the
/// build's label (the package or file being built; stderr stays as it was, so a test that compares a build's stderr is
/// unaffected), so a CI job that sets the variable collects the census of every `--target jvm` build it runs and
/// `scripts/ci/jvm-fallback-census.sh` can aggregate them (D1122).
pub func reportCensus(label: in String, lines: in List[String]) {
  val base = Environment.getVarOrDefault("LYRIC_JVM_TIR_CENSUS_FILE", "")
  if base == "" {
    for line in lines {
      Console.error(line)
    }
  } else if lines.count > 0 {
    // One file per call, `<base>.<millis>-<nanos>.<header>`: builds run concurrently in a job (parallel test batches), and a
    // shared file read and rewritten by each of them loses lines.  The header names the package the lines belong to.
    val head = lines[0]
    var tag = ""
    var ti = 0
    while ti < head.length and ti < 60 {
      tag = tag + (if isAlnumChar(head[ti]) { Str.substring(head, ti, 1) } else { "_" })
      ti = ti + 1
    }
    var text = ""
    for line in lines {
      text = text + label + "\t" + line + "\n"
    }
    val file = base + "." + toString(Time.nowEpochMillis()) + "-" + toString(Time.monotonicNanos()) + "." + tag
    match File.writeText(file, text) {
      case Ok(_) -> ()
      case Err(_) -> Console.error("warning: the JVM TIR census could not be written to " + file)
    }
  }
}

func isAlnumChar(ch: in Char): Bool {
  (ch >= 'a' and ch <= 'z') or (ch >= 'A' and ch <= 'Z') or (ch >= '0' and ch <= '9')
}

/// The census as report lines: the totals, then each fallback reason with how many functions it kept on the AST path,
/// most frequent first.
/// The census of a bundled package (a dependency or sibling of the user's package) in the form the user package's is not
/// printed in, so a script that wants the user package's own lines does not see them: a header and one
/// `  bundled fallback: <package>: <reason> x <count>` line per reason.
pub func tirBundledCensusLines(pkg: in String, c: in TirCensus): List[String] {
  val lines: List[String] = newList()
  var first = true
  for l in tirCensusLines(c) {
    if first {
      first = false
      lines.add("jvm via-TIR bundled " + pkg + ": " + Str.substring(l, "jvm via-TIR: ".length))
    } else if Str.startsWith(l, "    fallback fn ") {
      lines.add("    bundled fallback fn " + pkg + ": " + Str.substring(l, "    fallback fn ".length))
    } else {
      lines.add("  bundled fallback: " + pkg + ": " + Str.substring(l, "  fallback: ".length))
    }
  }
  lines
}

pub func tirCensusLines(c: in TirCensus): List[String] {
  val total = c.lowered.count + c.fallbacks.count
  val lines: List[String] = newList()
  val externNote = if c.externs.count > 0 {
    " (" + toString(c.externs.count) + " extern wrappers emitted from their declarations)"
  } else {
    ""
  }
  lines.add(
    "jvm via-TIR: " + toString(c.lowered.count) + " of " + toString(total) + " functions lowered from TIR" + externNote
  )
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
  // `LYRIC_JVM_VIA_TIR_TRACE=1` names each function with no typed-IR lowering and its reason, as the native trace does.
  if Environment.getVarOrDefault("LYRIC_JVM_VIA_TIR_TRACE", "") == "1" or Environment.getVarOrDefault("LYRIC_JVM_TIR_CENSUS_FILE", "") != "" {
    for f in c.fallbacks {
      lines.add("    fallback fn " + f)
    }
    for v in c.valFallbacks {
      lines.add("    fallback val " + v)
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

/// The JVM type of a scalar `Ty`; `None` for a type the slice does not lower.  Matches `jvmSigTy`: `UInt` and
/// `ULong` erase to `int` and `long`, `Nat` to `long`.
pub func jvmTypeOfTy(t: in Ty): Option[JvmType] {
  match t {
    case TPrim(k) -> match k {
      case TPBool -> Some(value = JBoolean)
      case TPByte -> Some(value = JByte)
      case TPInt -> Some(value = JInt)
      case TPUInt -> Some(value = JInt)
      case TPLong -> Some(value = JLong)
      case TPULong -> Some(value = JLong)
      case TPNat -> Some(value = JLong)
      case TPFloat -> Some(value = JFloat)
      case TPDouble -> Some(value = JDouble)
      case TPChar -> Some(value = JChar)
      case TPString -> Some(value = stringJvm())
      case TPUnit -> Some(value = JVoid)
    }
    case TException -> Some(value = JRef(className = "java/lang/Throwable"))
    case _ -> None
  }
}

func dottedToPath(dotted: in String): String {
  var res = ""
  var i = 0
  while i < dotted.length {
    if dotted[i] == '.' {
      res = res + "/"
    } else {
      res = res + dotted.substring(i, 1)
    }
    i = i + 1
  }
  res
}

/// The JVM class of a record of the unit, `Pkg/Name`, from the DefPath key `Pkg::Name`; `None` for a symbol that is not a
/// record of the unit (a type of another package, a union, an enum, an opaque type).
func recordClassOf(env: in TirLowerEnv, sym: in SymbolId): Option[String] {
  match mapGet(env.typeInstClass, sym.id) {
    case Some(cls) -> return Some(value = cls)
    case None -> ()
  }
  match mapGet(env.entries, sym.id) {
    case None -> None
    case Some(en) -> {
      val isType = match en.kind { case TSkType -> true; case _ -> false }
      if not isType {
        return None
      }
      match keyOfSym(env, sym) {
        case None -> None
        case Some(key) -> match Str.indexOf(key, "::") {
          case None -> None
          case Some(sep) -> {
            val name = Str.substring(key, sep + 2)
            if Str.contains(name, "::") {
              return None
            }
            val cls = dottedToPath(Str.substring(key, 0, sep)) + "/" + name
            if env.lookups.isOpaque(cls) {
              return None
            }
            // A record of the unit is one; a type of another package is one when the code generator laid out a class
            // with fields for it (a union's base class, an enum and a distinct type have none).
            if en.isRecord {
              Some(value = cls)
            } else {
              match env.lookups.layout(cls) {
                case Some(_) -> Some(value = cls)
                case None -> None
              }
            }
          }
        }
      }
    }
  }
}

/// A named distinct or range type (`type Age = Int range 0 ..= 150`, `type Cents = Long`): a wrapper class with a private `$value`
/// field behind a `$value()` accessor and the static `from` and `tryFrom` that check the range (`Jvm.Lowering.lowerDistinctType`).
record DistinctRep {
  cls: String
  under: JvmType
  underTy: Ty
}

/// The wrapper class and the underlying type of the distinct type `sym`; None for any other type (a distinct type declared inside another
/// item has a nested DefPath key and so stays on the AST path).  The builder records a distinct
/// type's underlying type on its entry (`ty`), which no other type does.
func distinctRepOf(env: in TirLowerEnv, sym: in SymbolId): Option[DistinctRep] {
  match mapGet(env.entries, sym.id) {
    case None -> None
    case Some(en) -> {
      val isType = match en.kind { case TSkType -> true; case _ -> false }
      if not isType or en.isRecord {
        return None
      }
      val underTy = match en.ty { case Some(u) -> u; case None -> return None }
      val under = match jvmTyOf(env, underTy) { case Some(t) -> t; case None -> return None }
      match keyOfSym(env, sym) {
        case None -> None
        case Some(key) -> match Str.indexOf(key, "::") {
          case None -> None
          case Some(sep) -> {
            val name = Str.substring(key, sep + 2)
            if Str.contains(name, "::") {
              return None
            }
            Some(
              value = DistinctRep(cls = dottedToPath(Str.substring(key, 0, sep)) + "/" + name, under = under, underTy = underTy)
            )
          }
        }
      }
    }
  }
}

/// The JVM class of an opaque type, `Pkg/Name`, when the code generator emits one.  An opaque type is a value of its class
/// wherever it appears (a local, a parameter, a result); its fields are private behind `$name` accessors, so a construction
/// or a field access still falls back (`recordClassOf` does not name it).
func opaqueClassOf(env: in TirLowerEnv, sym: in SymbolId): Option[String] {
  match mapGet(env.entries, sym.id) {
    case None -> None
    case Some(en) -> {
      val isType = match en.kind { case TSkType -> true; case _ -> false }
      if not isType {
        return None
      }
      match keyOfSym(env, sym) {
        case None -> None
        case Some(key) -> match Str.indexOf(key, "::") {
          case None -> None
          case Some(sep) -> {
            val name = Str.substring(key, sep + 2)
            if Str.contains(name, "::") {
              return None
            }
            val cls = dottedToPath(Str.substring(key, 0, sep)) + "/" + name
            if env.lookups.isOpaque(cls) {
              Some(value = cls)
            } else {
              None
            }
          }
        }
      }
    }
  }
}

/// The JVM class of a union case of the unit, `Pkg/Union$Case`, from the DefPath key `Pkg::Union::Case`.
func caseClassOf(env: in TirLowerEnv, sym: in SymbolId): Option[String] {
  match mapGet(env.typeInstCase, sym.id) {
    case Some(cls) -> return Some(value = cls)
    case None -> ()
  }
  match keyOfSym(env, sym) {
    case None -> None
    case Some(key) -> match Str.indexOf(key, "::") {
      case None -> None
      case Some(sep) -> {
        val rest = Str.substring(key, sep + 2)
        match Str.indexOf(rest, "::") {
          case None -> None
          case Some(sep2) -> {
            val union = Str.substring(rest, 0, sep2)
            val name = Str.substring(rest, sep2 + 2)
            if Str.contains(name, "::") {
              return None
            }
            Some(value = dottedToPath(Str.substring(key, 0, sep)) + "/" + union + "$" + name)
          }
        }
      }
    }
  }
}

/// The JVM class of an enum, `Pkg/Name`, from the DefPath key `Pkg::Name`, when the code generator emits one.
func enumClassOf(env: in TirLowerEnv, sym: in SymbolId): Option[String] {
  match keyOfSym(env, sym) {
    case None -> None
    case Some(key) -> match Str.indexOf(key, "::") {
      case None -> None
      case Some(sep) -> {
        val name = Str.substring(key, sep + 2)
        if Str.contains(name, "::") {
          return None
        }
        val cls = dottedToPath(Str.substring(key, 0, sep)) + "/" + name
        if env.lookups.isEnum(cls) {
          Some(value = cls)
        } else {
          None
        }
      }
    }
  }
}

/// The JVM class of a non-generic interface the code generator emits, `Pkg/Name`, from the DefPath key `Pkg::Name`.
func ifaceClassOf(env: in TirLowerEnv, sym: in SymbolId): Option[String] {
  match keyOfSym(env, sym) {
    case None -> None
    case Some(key) -> match Str.indexOf(key, "::") {
      case None -> None
      case Some(sep) -> {
        val name = Str.substring(key, sep + 2)
        if Str.contains(name, "::") {
          return None
        }
        val cls = dottedToPath(Str.substring(key, 0, sep)) + "/" + name
        if env.lookups.isInterface(cls) {
          Some(value = cls)
        } else {
          None
        }
      }
    }
  }
}

/// The JVM base class of a union of the unit, when the code generator laid out its first case (an enum has no case
/// class), `Pkg/Union`.
func unionBaseOf(env: in TirLowerEnv, sym: in SymbolId): Option[String] {
  match mapGet(env.typeInstUnion, sym.id) {
    case Some(base) -> return Some(value = base)
    case None -> ()
  }
  match mapGet(env.cases, sym.id) {
    case None -> None
    case Some(cases) -> {
      if cases.count == 0 {
        return None
      }
      match caseClassOf(env, cases[0]) {
        case None -> None
        case Some(cls) -> match env.lookups.layout(cls) {
          case None -> None
          case Some(_) -> match Str.indexOf(cls, "$") {
            case Some(d) -> Some(value = Str.substring(cls, 0, d))
            case None -> None
          }
        }
      }
    }
  }
}

/// The JVM element type of an `array[N, T]` whose element is a primitive (`Int`, `Long`, `Float`, `Double`, `Byte`, `Bool`, `Char`,
/// `UInt`, `ULong`, `Nat`), which is the typed Java array of D167; `None` for any other array.
func primArrayElemOf(t: in Ty): Option[JvmType] {
  match t {
    case TArray(_, el) -> match el {
      case TPrim(k) -> match k {
        case TPUnit -> None
        case TPString -> None
        case _ -> jvmTypeOfTy(el)
      }
      case _ -> None
    }
    case _ -> None
  }
}

/// The JVM type of a value of type `t`: a scalar or `String` as `jvmTypeOfTy` says, a record of the unit as its class
/// (`Object` once it is applied to type arguments, as every descriptor of the AST lowering spells it), `None` otherwise.
pub func jvmTyOf(env: in TirLowerEnv, t: in Ty): Option[JvmType] {
  // D995: a `Task[T]` handle is an `Object`: a `Future` from a `spawn` in a `scope`, the value itself from one outside.
  if isTaskTy(t) {
    return Some(value = objectJvm())
  }
  // D1246: a `buffer[T]` is the copy-on-write handle of docs/67 section 4.4, a `List[List[T]]` (an `ArrayList`).
  if isSome(bufferElemOf(t)) {
    return Some(value = listJvm())
  }
  match t {
    case TNamed(sym, args) -> match valueClassOf(env, sym, args) {
      case Some(vcls) -> return Some(value = JRef(className = vcls))
      case None -> ()
    }
    case _ -> ()
  }
  match t {
    // D1022: a type parameter is the `Object` every generic signature erases it to (never the `Self` of an interface).
    case TParam(_, index) -> if index >= 0 { Some(value = objectJvm()) } else { None }
    case TNamed(sym, args) -> match recordClassOf(env, sym) {
      // A record over value parameters alone (`Ints[3]`) is its one class: only a type argument erases it to `Object`.
      case Some(cls) -> if args.count == 0 or (onlyLenArgs(args) and isDeclaredRecord(env, sym)) {
        Some(value = JRef(className = cls))
      } else {
        Some(value = objectJvm())
      }
      case None -> match unionBaseOf(env, sym) {
        case Some(base) -> if onlyLenArgs(args) {
          Some(value = JRef(className = base))
        } else {
          Some(value = objectJvm())
        }
        case None -> match enumClassOf(env, sym) {
          case Some(cls) -> Some(value = JRef(className = cls))
          case None -> match ifaceClassOf(env, sym) {
            case Some(cls) -> if args.count == 0 {
              Some(value = JRef(className = cls))
            } else {
              Some(value = objectJvm())
            }
            case None -> if onlyLenArgs(args) {
              match opaqueClassOf(env, sym) {
                case Some(cls) -> Some(value = JRef(className = cls))
                case None -> match distinctRepOf(env, sym) {
                  case Some(d) -> Some(value = JRef(className = d.cls))
                  case None -> None
                }
              }
            } else {
              // A generic opaque type applied to arguments is an `Object` in a descriptor, as a generic record is.
              match opaqueClassOf(env, sym) {
                case Some(_) -> Some(value = objectJvm())
                case None -> None
              }
            }
          }
        }
      }
    }
    case TExtern(h) -> if h.name == hostArrayName() {
      // A host array of scalars, strings or host classes crosses (converted to and from a `slice[T]`); an array of arrays keeps
      // the fallback.
      match hostArrayElemJvm(t) {
        case Some(el) -> Some(value = JArray(elem = el))
        case None -> None
      }
    } else if hostClassOf(h.name) == "lyric/native/NativePtr" or h.name == "lyric.native.NativeUserdata" {
      // A `NativePtr[T]` is a `long` address on the JVM (D158).
      Some(value = JLong)
    } else {
      Some(value = JRef(className = hostClassOf(h.name)))
    }
    // A range subtype is its underlying numeric type; the check sits in the `CvRangeCheck` nodes.
    case TRefined(u, _, _, _, _, _) -> jvmTyOf(env, u)
    // The code generator's descriptors erase a function type to `Object` (the interface is checked at the call).  An async function
    // value is the same: an `async func` is a synchronous method on the JVM, so its closure returns the result itself (D1410).
    case TFunc(_, _, _) -> Some(value = objectJvm())
    // D167: an `array[N, T]` of a primitive is the typed Java array (`int[]`, `double[]`, ...); any other is an `ArrayList`.
    case TArray(_, _) -> match primArrayElemOf(t) {
      case Some(el) -> Some(value = JArray(elem = el))
      case None -> Some(value = JRef(className = "java/util/ArrayList"))
    }
    // A tuple is an `Object` in a descriptor, an `ArrayList` of boxed elements at runtime (`lowerTuple`).
    case TTuple(_) -> Some(value = objectJvm())
    // A nullable is an `Object` in a descriptor: `null` or the value (a reference as it is).
    case TNullable(_) -> Some(value = objectJvm())
    // D991: a slice is an `Object[]` of boxed elements; D1521, D1524: a `slice` of a scalar is that scalar's primitive array (`byte[]`,
    // `int[]`, ...), and a `slice[T]` over a type parameter, which may be either at run time, is an erased `Object` slot
    // (`Tir.Erase.erasesToObject`).
    case TSlice(el) -> if isSome(slicePrimElemOf(el)) {
      Some(value = JArray(elem = unwrapOr(slicePrimElemOf(el), JByte)))
    } else if isParamTy(el) {
      Some(value = objectJvm())
    } else {
      Some(value = objectArrayJvm())
    }
    // The code generator's descriptors give a `Never` result the `void` of a `Unit` one: the call never returns.
    case TNever -> Some(value = JVoid)
    case _ -> jvmTypeOfTy(t)
  }
}

/// The JVM element type of a `slice[el]` whose element is a scalar other than `Unit` and `String` (D1521, D1524): the type of the
/// primitive array the slice is (`Int` and `UInt` `int`, `Long` and `ULong` `long`, `Byte` `byte`, ...), the rule `primArrayElemOf` and
/// `bufferPrimElem` use; `None` for any other element, whose slice is an `Object[]` of boxed elements.
func slicePrimElemOf(el: in Ty): Option[JvmType] {
  match el {
    case TPrim(k) -> match k { case TPUnit -> None; case TPString -> None; case _ -> jvmTypeOfTy(el) }
    case _ -> None
  }
}

/// The element type of the primitive array a slice of type `t` is, `None` for any other type, including an `Object[]` slice.
func slicePrimElem(t: in Ty): Option[JvmType] {
  match t {
    case TSlice(el) -> slicePrimElemOf(el)
    case _ -> None
  }
}

/// Whether `t` is a bare type parameter: a `slice[T]` is then an `Object` that is a `byte[]` or an `Object[]` at run time (D1521).
func isParamTy(t: in Ty): Bool {
  match t {
    case TParam(_, _) -> true
    case _ -> false
  }
}

/// Whether `t` is a slice that is a primitive array (`slice[Byte]`, `slice[Int]`, ..., D1524).
func isPrimSliceTy(t: in Ty): Bool {
  isSome(slicePrimElem(t))
}

/// Whether `t` is a `slice[T]` over a type parameter, an `Object` that holds either representation.
func isErasedSliceTy(t: in Ty): Bool {
  match t {
    case TSlice(el) -> isParamTy(el)
    case _ -> false
  }
}

/// The JVM class of a host type: its name without the arity suffix of a generic one (`java.util.ArrayList`1`), as a
/// binary name.  The type arguments are erased on the JVM, so every instantiation is the same class.
func hostClassOf(name: in String): String {
  val bare = match Str.indexOf(name, "`") { case Some(i) -> Str.substring(name, 0, i); case None -> name }
  dottedToPath(bare)
}

/// The JVM type of the value `e` leaves on the stack: its type's, except that a `CvErase` marker leaves a boxed
/// `Object` (D931).
func exprJvmTy(c: in LCtx, e: in TExpr): Option[JvmType] {
  match e.kind {
    case XConvert(CvErase, _) -> Some(value = objectJvm())
    case _ -> jvmTyOf(c.env, e.ty)
  }
}

/// Whether `t` is applied to a value argument (`Ring[3]`).
/// The class of a protected type applied to one value argument (`Ring[3]`): the AST lowering emits one class per value, `Ring__V3`.
func valueClassOf(env: in TirLowerEnv, sym: in SymbolId, args: in List[Ty]): Option[String] {
  if args.count == 0 or isDeclaredRecord(env, sym) {
    return None
  }
  // The one value argument names the class; a type argument beside it (`Slots[String, 2]`) is erased in the class's members.  Inside a
  // per-value class the type's own value parameter (`Ring[N]`) is that class's value.
  var len: Option[Int] = None
  var ai = 0
  for a in args {
    match a {
      case TLen(n) -> {
        if isSome(len) {
          return None
        }
        len = Some(value = n)
      }
      case TParam(_, _) -> if env.valueBinding.count == 2 and env.valueBinding[1] == ai {
        if isSome(len) {
          return None
        }
        len = Some(value = env.valueBinding[0])
      }
      case _ -> ()
    }
    ai = ai + 1
  }
  match len {
    case Some(n) -> match recordClassOf(env, sym) {
      case Some(cls) -> Some(value = cls + "__V" + toString(n))
      case None -> None
    }
    case None -> None
  }
}

/// Whether `sym` is a record declared in a package of the build, as opposed to a protected or opaque type, a class per value on the AST path.
func isDeclaredRecord(env: in TirLowerEnv, sym: in SymbolId): Bool {
  match mapGet(env.entries, sym.id) {
    case Some(en) -> en.isRecord
    case None -> false
  }
}

/// Whether every argument of a type is a value (an array length), including when there are none.
func onlyLenArgs(args: in List[Ty]): Bool {
  for a in args {
    match a {
      case TLen(_) -> ()
      case _ -> return false
    }
  }
  true
}

func hasLenArg(t: in Ty): Bool {
  match t {
    case TNamed(_, args) -> {
      for a in args {
        match a {
          case TLen(_) -> return true
          case _ -> ()
        }
      }
      false
    }
    case _ -> false
  }
}

/// Whether `t` is the checker's built-in `Task[T]`, the built-in type with id -1 (`builtinTaskTypeId`).
func isTaskTy(t: in Ty): Bool {
  match t {
    case TNamed(sym, args) -> sym.id == -1 and args.count == 1
    case _ -> false
  }
}

/// The element type of a `buffer[T]` (the checker's built-in type, symbol id -2).
func bufferElemOf(t: in Ty): Option[Ty] {
  match t {
    case TNamed(sym, args) -> if sym.id == -2 and args.count == 1 { Some(value = args[0]) } else { None }
    case _ -> None
  }
}

func isBufferTy(t: in Ty): Bool {
  isSome(bufferElemOf(t))
}

func objectJvm(): JvmType {
  JRef(className = "java/lang/Object")
}

func isObjectJvm(t: in JvmType): Bool {
  match t {
    case JRef(cls) -> cls == "java/lang/Object"
    case _ -> false
  }
}

func isArrayListJvmTy(t: in JvmType): Bool {
  match t {
    case JRef(cls) -> cls == "java/util/ArrayList"
    case _ -> false
  }
}

/// An element type the package's `__lyricArrToList_*` / `__lyricListToArr_*` helpers exist for (`primitiveArrayHelperElems`).
func isPrimArrayElem(el: in JvmType): Bool {
  match el {
    case JInt -> true
    case JLong -> true
    case JFloat -> true
    case JDouble -> true
    case JBoolean -> true
    case JByte -> true
    case JChar -> true
    case JShort -> true
    case _ -> false
  }
}

/// The primitive array of element `el` on the stack as a fresh `ArrayList` of its boxed elements, through the package's helper.
func emitPrimArrayToList(c: in LCtx, el: in JvmType): Unit {
  val name = "__lyricArrToList_" + typeDescriptor(el)
  markHelper(c, name)
  emit(
    c,
    LInvokestatic(
      owner = dottedToPath(c.env.pkg),
      name = name,
      params = [JArray(elem = el)],
      ret = JRef(className = "java/util/ArrayList")
    )
  )
}

/// The `ArrayList` of boxed elements on the stack as a fresh primitive array of element `el`, through the package's helper.
func emitListToPrimArray(c: in LCtx, el: in JvmType): Unit {
  val name = "__lyricListToArr_" + typeDescriptor(el)
  markHelper(c, name)
  emit(
    c,
    LInvokestatic(
      owner = dottedToPath(c.env.pkg),
      name = name,
      params = [JRef(className = "java/util/ArrayList")],
      ret = JArray(elem = el)
    )
  )
}

/// A value of JVM type `from` where `to` is wanted: a reference passed where a class is wanted is cast to it (the
/// types the nodes carry say the cast holds), a primitive must already be the same primitive.
func adaptTo(c: in LCtx, from: in JvmType, to: in JvmType, what: in String): Unit {
  match from {
    // The one `Unit` value is a `null` in an `Object` slot (D271); the argument was evaluated for its effects.
    case JVoid -> {
      if isObjectJvm(to) {
        emit(c, LAconstNull)
      } else {
        fail(c, what + " of type Unit where " + typeDescriptor(to) + " is wanted")
      }
      return
    }
    case _ -> ()
  }
  if typeDescriptor(from) == typeDescriptor(to) {
    return
  }
  // A typed primitive array crossing into or out of the `ArrayList` of a generic record's `array[N, T]` field is converted, as the AST
  // lowering's `emitPrimArrayToListJvm` / `emitListToPrimArrayJvm` have it (#8041).
  match (from, to) {
    case (JArray(el), JRef(cls)) -> if cls == "java/util/ArrayList" and isPrimArrayElem(el) {
      emitPrimArrayToList(c, el)
      return
    }
    case (JRef(cls), JArray(el)) -> if cls == "java/util/ArrayList" and isPrimArrayElem(el) {
      emitListToPrimArray(c, el)
      return
    }
    // A slice of a primitive is an `Object[]` of boxed elements (D991, D1024), and a host `byte[]` / `int[]` is the typed array: the
    // slice crossing into a host signature is copied into one, and a typed array coming back is boxed into a slice.
    // A host class's array (`Callback[]`) is wanted from a slice of its elements the same way: a copy through the element class's cast.
    case (JArray(JRef(cls)), JArray(el)) -> if cls == "java/lang/Object" and (isPrimArrayElem(el) or isClassElem(el)) {
      emitUnboxHostArray(c, el)
      return
    }
    case (JArray(el), JArray(JRef(cls))) -> if cls == "java/lang/Object" and isPrimArrayElem(el) {
      emitBoxHostArrayObjs(c, el)
      return
    }
    case _ -> ()
  }
  // A reference array where an `Object[]` is wanted: JVM arrays are covariant, so a `String[]` is one.  The other way round (an
  // `Object[]` slice where a `String[]` is wanted) needs a copy into an array of that class, which stays with the host conversions.
  match (from, to) {
    case (JArray(JRef(_)), JArray(JRef(toCls))) -> if toCls == "java/lang/Object" { return }
    case _ -> ()
  }
  match to {
    case JRef(cls) -> match from {
      case JRef(_) -> if cls != "java/lang/Object" { emit(c, LCheckcast(className = cls)) }
      case JArray(_) -> if cls != "java/lang/Object" { emit(c, LCheckcast(className = cls)) }
      case _ -> fail(c, what + " of a primitive where a reference is stored")
    }
    case _ -> fail(
      c,
      what + " whose representation is not the destination's: " + typeDescriptor(from) + " for " +
        typeDescriptor(to)
    )
  }
}

func stringJvm(): JvmType {
  JRef(className = "java/lang/String")
}

func isStringTy(t: in Ty): Bool {
  match t {
    case TPrim(TPString) -> true
    case _ -> false
  }
}

func isIntTy(t: in Ty): Bool {
  match t {
    case TPrim(TPInt) -> true
    case _ -> false
  }
}

record LCtx {
  env: TirLowerEnv
  fnSym: SymbolId
  retTy: JvmType
  retTirTy: Ty
  insns: List[LInsn]
  slots: Map[Int, Int]
  slotTys: Map[Int, JvmType]
  nextSlot: List[Int]
  nextLabel: List[Int]
  failures: List[String]
  loops: List[LoopLabels]
  /// The labels some live jump targets (or that code reaches by an exception-table entry): in code after a return, a throw
  /// or a jump, only these start live code again.
  targets: Map[String, Bool]
  /// The `out` and `inout` parameters, by local id: the JVM type of the place each refers to.  The parameter's slot holds
  /// a `Lyric$Ref$<K>`, read through `get()` and written through `set(v)`.
  refParams: Map[Int, JvmType] = newMap()
  /// The locals passed by reference (`out`/`inout` arguments), by local id: the JVM type of the place.  Such a local
  /// lives in a one-element array (its heap cell), so the callee's place reference and every other path reach one
  /// location; the slot holds the array and `slotTys` the local's own type.
  cells: Map[Int, JvmType] = newMap()
  /// The locals that need a cell, found before lowering (`byRefLocalsOf`): the ones passed by reference and the ones a
  /// lambda captures by reference.  `cells` records each one's type when its declaration is lowered.
  cellIds: Map[Int, Bool] = newMap()
  /// In a lambda body: the lambda's result type.  The body returns an `Object` (the closure ABI), so a value returned is
  /// boxed and a `Unit` is `null`.
  lambdaRet: Option[Ty] = None
  /// The `finally` and `defer` bodies of the regions being lowered, innermost last (D994): each runs when its region ends,
  /// is replayed before a `return` or a `break` / `continue` that leaves the region, and runs in a catch-all handler that
  /// rethrows.
  fins: List[Fin] = newList()
  /// The slots of the `ExecutorService`s of the `scope` blocks being lowered, innermost last: a `spawn` submits to the last.
  execs: List[Int] = newList()
  /// The `Unit` locals, by local id.  A `Unit` is a value on the AST path (D271); here it has no slot and nothing to read:
  /// the initializer and each assignment are lowered for their effects, a read leaves nothing, as every `Unit` expression.
  unitLocals: Map[Int, Bool] = newMap()
  /// The span of the assignment being lowered, under key 0: the subject a range check of a compound assignment's result names.
  assignSpan: Map[Int, Span] = newMap()
  /// The name of each `var` and parameter of the function, by local id (`declaredLocalNames`): a compound assignment to a range-typed local
  /// names it in the violation message.
  localNames: Map[Int, String] = newMap()
  /// The subject, under key 0, a range check of a compound assignment's result names when the place is a local: `<function> <variable>`.
  assignSubject: Map[Int, String] = newMap()
  /// In an async generator's body: the JVM type each `yield` boxes its operand from (the generator class's element type).
  genElem: Option[JvmType] = None
  /// An `impl` member of a host interface that returns an array the Lyric value (a boxed `Object[]`) is not: the host's array type, which
  /// every way out converts the result to (D1422).
  retNarrow: Option[JvmType] = None
}

/// A region protected by a finalizer: `cur` is the label opening the current exception-table segment (a replay of the
/// finalizer splits the range, so the replay itself is not protected by its own handler), `segStarts` and `segEnds`
/// the closed segments.
record Fin {
  /// The finalizer's code, or `None` for a `scope`'s (closing the executor in `execSlot`) or a `for` over a generator's (closing
  /// the iterator in `iterSlot` when it is `AutoCloseable`, D143).
  body: Option[TExpr]
  execSlot: Int
  iterSlot: Int
  /// A protected member's region: the finalizer wakes the waiters of the receiver's `when:` barriers (`this.notifyAll()`).
  notifyThis: Bool = false
  cur: List[String]
  segStarts: List[String]
  segEnds: List[String]
}

record LoopLabels {
  label: Option[String]
  breakLabel: String
  continueLabel: String
  /// How many finalizers were open when the loop began: a `break` or `continue` replays the ones opened since.
  finDepth: Int = 0
}

/// A value the lowering is about to store, pass or return must already have the type its destination has: the builder
/// writes every implicit conversion as a node, so a mismatch is a conversion it did not write (nichobbs/lyric-lang#9559)
/// and is a fallback, never a guess.
func requireSameTy(c: in LCtx, actual: in Ty, expected: in Ty, what: in String): Unit {
  if not tyEq(actual, expected) {
    fail(c, what + " whose type is not the destination's: " + showTy(c.env, actual) + " for " + showTy(c.env, expected))
  }
}

func fail(c: in LCtx, reason: in String): Unit {
  if c.failures.count == 0 {
    c.failures.add(reason)
  }
}

func freshLabel(c: in LCtx): String {
  val n = c.nextLabel[0]
  c.nextLabel[0] = n + 1
  "T" + toString(n)
}

/// Whether the instructions so far end where control cannot continue: a return, a throw or a jump.  Code after one is
/// unreachable, and a jump emitted there would be checked against a frame that has no stack the jump's target expects.
func endsInJump(c: in LCtx): Bool {
  if c.insns.count == 0 {
    return false
  }
  match c.insns[c.insns.count - 1] {
    case LReturn -> true
    case LIreturn -> true
    case LLreturn -> true
    case LDreturn -> true
    case LFreturn -> true
    case LAreturn -> true
    case LAthrow -> true
    case LGoto(_) -> true
    case _ -> false
  }
}

/// Whether some instruction jumps to `name`.
func labelIsTargeted(c: in LCtx, name: in String): Bool {
  for i in c.insns {
    val target = match i {
      case LGoto(l) -> l
      case LIfeq(l) -> l
      case LIfne(l) -> l
      case LIflt(l) -> l
      case LIfge(l) -> l
      case LIfgt(l) -> l
      case LIfle(l) -> l
      case LIfnull(l) -> l
      case LIfnonnull(l) -> l
      case LIfIcmpeq(l) -> l
      case LIfIcmpne(l) -> l
      case LIfIcmplt(l) -> l
      case LIfIcmpge(l) -> l
      case LIfIcmpgt(l) -> l
      case LIfIcmple(l) -> l
      case LIfAcmpeq(l) -> l
      case LIfAcmpne(l) -> l
      case LTryCatch(_, _, h, _) -> h
      case _ -> ""
    }
    if target == name {
      return true
    }
  }
  false
}

/// Removes the labels at the end of the code that nothing jumps to and that follow a jump: the code after an `if`
/// whose branches all return is unreachable, and a frame there (or a label at the very end of the method) would be
/// rejected.
func trimDeadTail(c: in LCtx): Unit {
  while c.insns.count >= 2 {
    val last = c.insns[c.insns.count - 1]
    val name = match last { case LLabel(n) -> n; case _ -> return }
    if labelIsTargeted(c, name) {
      return
    }
    c.insns.removeAt(c.insns.count - 1)
  }
}

/// A jump to `label`, unless the code before it already ended in one.
func jumpTo(c: in LCtx, label: in String): Unit {
  if not endsInJump(c) {
    emit(c, LGoto(label = label))
  }
}

/// The label an instruction jumps to.
func jumpTargetOf(i: in LInsn): Option[String] {
  match i {
    case LGoto(l) -> Some(value = l)
    case LIfeq(l) -> Some(value = l)
    case LIfne(l) -> Some(value = l)
    case LIflt(l) -> Some(value = l)
    case LIfge(l) -> Some(value = l)
    case LIfgt(l) -> Some(value = l)
    case LIfle(l) -> Some(value = l)
    case LIfnull(l) -> Some(value = l)
    case LIfnonnull(l) -> Some(value = l)
    case LIfIcmpeq(l) -> Some(value = l)
    case LIfIcmpne(l) -> Some(value = l)
    case LIfIcmplt(l) -> Some(value = l)
    case LIfIcmpge(l) -> Some(value = l)
    case LIfIcmpgt(l) -> Some(value = l)
    case LIfIcmple(l) -> Some(value = l)
    case LIfAcmpeq(l) -> Some(value = l)
    case LIfAcmpne(l) -> Some(value = l)
    case _ -> None
  }
}

/// A label that is reached without a jump before it: an exception handler's entry, or the end of a protected range.
func markLive(c: in LCtx, label: in String): Unit {
  if not c.targets.containsKey(label) {
    c.targets.add(label, true)
  }
}

/// Appends `i`.  After a return, a throw or a jump control cannot reach what follows until a label some earlier jump
/// targets, and a frame the verifier would check that code against has an empty stack (the code a contract pass
/// leaves after a `return` binds a value that never comes): so nothing but such a label, or an exception-table entry,
/// is kept there.
func emit(c: in LCtx, i: in LInsn): Unit {
  if endsInJump(c) {
    match i {
      case LLabel(name) -> if c.targets.containsKey(name) { c.insns.add(i) }
      case LTryCatch(_, _, _, _) -> c.insns.add(i)
      case _ -> ()
    }
    return
  }
  match jumpTargetOf(i) {
    case Some(l) -> markLive(c, l)
    case None -> ()
  }
  c.insns.add(i)
}

func isWide(t: in JvmType): Bool {
  match t {
    case JLong -> true
    case JDouble -> true
    case _ -> false
  }
}

func allocSlot(c: in LCtx, id: in LocalId, t: in JvmType): Int {
  if c.cellIds.containsKey(id.id) {
    fail(c, "a local passed or captured by reference and bound by a pattern or a loop")
  }
  // The alternatives of an or-pattern bind the same locals (D930 TPat): they share the slot.
  match mapGet(c.slots, id.id) {
    case Some(existing) -> return existing
    case None -> ()
  }
  val s = c.nextSlot[0]
  c.nextSlot[0] = s + (if isWide(t) { 2 } else { 1 })
  c.slots.add(id.id, s)
  c.slotTys.add(id.id, t)
  s
}

/// The slot of a local that lives in a heap cell: it holds the one-element array, and `slotTys` the local's own type.
func allocCellSlot(c: in LCtx, id: in LocalId, elem: in JvmType): Int {
  match mapGet(c.slots, id.id) {
    case Some(existing) -> return existing
    case None -> ()
  }
  val s = c.nextSlot[0]
  c.nextSlot[0] = s + 1
  c.slots.add(id.id, s)
  c.slotTys.add(id.id, elem)
  s
}

func arrayLoadInsn(t: in JvmType): LInsn {
  match t {
    case JBoolean -> LBaload
    case JByte -> LBaload
    case JChar -> LCaload
    case JShort -> LSaload
    case JInt -> LIaload
    case JLong -> LLaload
    case JFloat -> LFaload
    case JDouble -> LDaload
    case _ -> LAaload
  }
}

func arrayStoreInsn(t: in JvmType): LInsn {
  match t {
    case JBoolean -> LBastore
    case JByte -> LBastore
    case JChar -> LCastore
    case JShort -> LSastore
    case JInt -> LIastore
    case JLong -> LLastore
    case JFloat -> LFastore
    case JDouble -> LDastore
    case _ -> LAastore
  }
}

/// `new T[1]` for a cell of element type `t`.
func emitNewCell(c: in LCtx, t: in JvmType): Unit {
  emit(c, LIconst(v = 1))
  match t {
    case JBoolean -> emit(c, LNewarray(typeCode = 4))
    case JChar -> emit(c, LNewarray(typeCode = 5))
    case JFloat -> emit(c, LNewarray(typeCode = 6))
    case JDouble -> emit(c, LNewarray(typeCode = 7))
    case JByte -> emit(c, LNewarray(typeCode = 8))
    case JShort -> emit(c, LNewarray(typeCode = 9))
    case JInt -> emit(c, LNewarray(typeCode = 10))
    case JLong -> emit(c, LNewarray(typeCode = 11))
    case JRef(cls) -> emit(c, LAnewarray(className = cls))
    case JArray(_) -> emit(c, LAnewarray(className = typeDescriptor(t)))
    case _ -> fail(c, "a cell of a type with no array form")
  }
}

/// A `Byte` read back from a `byte` field, array element or static is the sign-extended value: the canonical form is the unsigned
/// 0..255 (D1024), so it is masked.
func maskIfByte(c: in LCtx, t: in JvmType): Unit {
  match t {
    case JByte -> {
      emit(c, LIconst(v = 255))
      emit(c, LIand)
    }
    case _ -> ()
  }
}

func emitGetfieldMasked(c: in LCtx, owner: in String, name: in String, t: in JvmType): Unit {
  emit(c, LGetfield(owner = owner, name = name, t = t))
  maskIfByte(c, t)
}

/// Pushes the value of the local whose cell is in `slot`.
func emitCellGet(c: in LCtx, slot: in Int, elem: in JvmType): Unit {
  emit(c, LAload(slot = slot))
  emit(c, LIconst(v = 0))
  emit(c, arrayLoadInsn(elem))
  maskIfByte(c, elem)
}

/// Gives the local `id` a fresh cell holding the value on the stack: a declaration (or a parameter's entry) of a local
/// passed by reference.
func declareInCell(c: in LCtx, id: in LocalId, elem: in JvmType): Unit {
  val tmp = allocTemp(c, elem)
  emitStore(c, tmp, elem)
  val cell = allocCellSlot(c, id, elem)
  emitNewCell(c, elem)
  emitStore(c, cell, JArray(elem = elem))
  emit(c, LAload(slot = cell))
  emit(c, LIconst(v = 0))
  emitLoad(c, tmp, elem)
  emit(c, arrayStoreInsn(elem))
}

/// Stores the value on the stack into the local `id`'s declared slot: its cell when it is passed by reference.
func declareLocal(c: in LCtx, id: in LocalId, jt: in JvmType): Unit {
  if c.cellIds.containsKey(id.id) {
    if not c.cells.containsKey(id.id) {
      c.cells.add(id.id, jt)
    }
    declareInCell(c, id, jt)
  } else {
    val slot = allocSlot(c, id, jt)
    emitStore(c, slot, jt)
  }
}

func allocTemp(c: in LCtx, t: in JvmType): Int {
  val s = c.nextSlot[0]
  c.nextSlot[0] = s + (if isWide(t) { 2 } else { 1 })
  s
}

func emitLoad(c: in LCtx, slot: in Int, t: in JvmType): Unit {
  match t {
    case JLong -> emit(c, LLload(slot = slot))
    case JDouble -> emit(c, LDload(slot = slot))
    case JFloat -> emit(c, LFload(slot = slot))
    case JRef(_) -> emit(c, LAload(slot = slot))
    case JArray(_) -> emit(c, LAload(slot = slot))
    case _ -> emit(c, LIload(slot = slot))
  }
}

func emitStore(c: in LCtx, slot: in Int, t: in JvmType): Unit {
  match t {
    case JLong -> emit(c, LLstore(slot = slot))
    case JDouble -> emit(c, LDstore(slot = slot))
    case JFloat -> emit(c, LFstore(slot = slot))
    case JRef(cls) -> emit(c, LAstoreAs(slot = slot, className = cls))
    case JArray(el) -> emit(c, LAstoreAs(slot = slot, className = "[" + typeDescriptor(el)))
    case _ -> emit(c, LIstore(slot = slot))
  }
}

/// Returns from the function or lambda being lowered with the value on the stack (when `has`, of Lyric type `ty`): a
/// lambda returns an `Object`, so a primitive is boxed and a `Unit` is `null`.
func emitResult(c: in LCtx, has: in Bool, ty: in Ty): Unit {
  match c.lambdaRet {
    case Some(_) -> {
      if has {
        match jvmTyOf(c.env, ty) {
          case Some(jt) -> match boxOf(jt) { case Some(b) -> emit(c, b); case None -> () }
          case None -> fail(c, "a lambda result of type " + showTy(c.env, ty))
        }
      } else {
        emit(c, LAconstNull)
      }
      emit(c, LAreturn)
    }
    case None -> if has { emitMemberReturn(c, c.retTy) } else { emit(c, LReturn) }
  }
}

/// The return of a member's value: converted to the host's array type first when the member returns one the Lyric value is not.
func emitMemberReturn(c: in LCtx, t: in JvmType): Unit {
  match c.retNarrow {
    case Some(host) -> narrowArrayResult(c, host)
    case None -> ()
  }
  emitReturn(c, t)
}

/// The `Object[]` of a Lyric slice on the stack as the host's array `host`: a `byte[]` unboxed element by element, a `T[]` copied into an
/// array of `T` (`Arrays.copyOf` with the class of an empty one).
func narrowArrayResult(c: in LCtx, host: in JvmType): Unit {
  // A slice of a scalar is the primitive array already (D1521, D1524): the host gets a copy, not the slice's own array.
  if isSamePrimArray(host, c.retTy) {
    match host {
      case JArray(hel) -> emitCopyPrimArray(c, hel)
      case _ -> ()
    }
    return
  }
  val owner = dottedToPath(c.env.pkg)
  val objArr = JArray(elem = objectJvm())
  match host {
    case JArray(el) -> match el {
      case JRef(cls) -> {
        markHelper(c, "__lyricRefArray")
        emit(c, LIconst(v = 0))
        emit(c, LAnewarray(className = cls))
        emit(c, LInvokestatic(owner = owner, name = "__lyricRefArray", params = [objArr, objArr], ret = objArr))
        emit(c, LCheckcast(className = typeDescriptor(host)))
      }
      case _ -> if isBoxableHostElem(el) {
        val name = unboxArrayHelperName(el)
        markHelper(c, name)
        emit(c, LInvokestatic(owner = owner, name = name, params = [objArr], ret = host))
      } else {
        fail(c, "a host array result of " + typeDescriptor(host))
      }
    }
    case _ -> fail(c, "a host array result of " + typeDescriptor(host))
  }
}

/// The package helper that reads an erased `Object` as the primitive array of element `el` (D1521, D1524): the array itself, an `Object[]` of
/// boxed elements that erased code made, or the `List` an AST bracket literal is.
func asPrimHelperName(el: in JvmType): String {
  "__lyricAsPrim_" + typeDescriptor(el)
}

/// The package helper that unboxes the `Object[]` of a Lyric slice into the host's primitive array of element `el` (`__lyricToByteArray` for
/// `byte[]`, D1422).
func unboxArrayHelperName(el: in JvmType): String {
  match el {
    case JByte -> "__lyricToByteArray"
    case _ -> "__lyricUnboxArr_" + typeDescriptor(el)
  }
}

/// The host's array result type of a member when the Lyric value is converted to it on the way out.
func narrowedRetOf(astRet: in Option[JvmType], retTy: in JvmType, hostIface: in Bool): Option[JvmType] {
  match astRet {
    case Some(a) -> if isNarrowableRet(a, retTy, hostIface) { Some(value = a) } else { None }
    case None -> None
  }
}

/// Whether `a` and `b` are the same primitive array type (`byte[]`, `int[]`, ...): the host's array and the Lyric slice of a scalar are one
/// representation (D1524), so a crossing is a copy and no conversion.
func isSamePrimArray(a: in JvmType, b: in JvmType): Bool {
  match (a, b) {
    case (JArray(x), JArray(y)) -> isBoxableHostElem(x) and typeDescriptor(x) == typeDescriptor(y)
    case _ -> false
  }
}

/// Whether the host's result type `ast` is an array the Lyric value of the typed IR's `tir` (an `Object[]`) can be converted to.
func isNarrowableRet(ast: in JvmType, tir: in JvmType, hostIface: in Bool): Bool {
  if isNarrowerRefArray(ast, tir) {
    return true
  }
  if hostIface and isSamePrimArray(ast, tir) {
    return true
  }
  match ast {
    case JArray(ae) -> match tir { case JArray(te) -> isObjectJvm(te) and isBoxableHostElem(ae); case _ -> false }
    case _ -> false
  }
}

func emitReturn(c: in LCtx, t: in JvmType): Unit {
  match t {
    case JVoid -> emit(c, LReturn)
    case JLong -> emit(c, LLreturn)
    case JDouble -> emit(c, LDreturn)
    case JFloat -> emit(c, LFreturn)
    case JRef(_) -> emit(c, LAreturn)
    case JArray(_) -> emit(c, LAreturn)
    case _ -> emit(c, LIreturn)
  }
}

/// `t` as its underlying integer type when it is an `Int`, `Long`, `UInt` or `ULong` range type; `t` otherwise.
func unrefinedInt(t: in Ty): Ty {
  match t {
    case TRefined(u, _, _, _, _, _) -> match u {
      case TPrim(TPInt) -> u
      case TPrim(TPLong) -> u
      case TPrim(TPUInt) -> u
      case TPrim(TPULong) -> u
      case _ -> t
    }
    case _ -> t
  }
}

/// The primitive kind of a type the slice computes with, or `None` (and a failure).
func primOf(c: in LCtx, t: in Ty, what: in String): Option[TPrimKind] {
  match t {
    case TPrim(k) -> match k {
      case TPInt -> Some(value = k)
      case TPLong -> Some(value = k)
      case TPUInt -> Some(value = k)
      case TPULong -> Some(value = k)
      case TPDouble -> Some(value = k)
      case TPFloat -> Some(value = k)
      case TPBool -> Some(value = k)
      case TPChar -> Some(value = k)
      case _ -> {
        fail(c, what + " on " + primKindName(k))
        None
      }
    }
    case _ -> {
      fail(c, what + " on " + showTy(c.env, t))
      None
    }
  }
}

func isIntLike(k: in TPrimKind): Bool {
  match k {
    case TPInt -> true
    case TPBool -> true
    case TPChar -> true
    case _ -> false
  }
}

func lowerLit(c: in LCtx, e: in TExpr, lit: in TLit): Unit {
  match lit {
    case TLInt(v) -> match e.ty {
      case TPrim(TPInt) -> emit(c, LIconst(v = v.toInt()))
      case TPrim(TPUInt) -> emit(c, LIconst(v = v.toInt()))
      // A `Byte` is held as the unsigned 0..255 in an int (D1024).
      case TPrim(TPByte) -> emit(c, LIconst(v = v.toInt().and(255)))
      case TPrim(TPLong) -> emit(c, LLconst(v = v))
      case TPrim(TPULong) -> emit(c, LLconst(v = v))
      case TPrim(TPNat) -> emit(c, LLconst(v = v))
      // A `Byte` is the unsigned value in an `int`.
      case TPrim(TPByte) -> emit(c, LIconst(v = v.and(255i64).toInt()))
      case TPrim(TPDouble) -> emit(c, LDconst(v = v.toDouble()))
      case TPrim(TPFloat) -> emit(c, LFconst(v = v.toDouble()))
      case _ -> fail(c, "an integer literal of type " + showTy(c.env, e.ty))
    }
    case TLFloat(v) -> match e.ty {
      case TPrim(TPDouble) -> emit(c, LDconst(v = v))
      case TPrim(TPFloat) -> emit(c, LFconst(v = v))
      case _ -> fail(c, "a float literal of type " + showTy(c.env, e.ty))
    }
    case TLChar(cp) -> emit(c, LIconst(v = cp))
    case TLBool(b) -> emit(c, LIconst(v = if b { 1 } else { 0 }))
    case TLUnit -> ()
    case TLString(text) -> emit(c, LPushString(s = text))
  }
}

/// A comparison of two operands of kind `k` already on the stack, leaving 0 or 1: `op` picks the branch.
/// The unsigned orderings: `Integer`/`Long.compareUnsigned` against zero, as the AST lowering does; `==` and `!=` are the
/// signed instructions.
func lowerUnsignedOrdering(c: in LCtx, k: in TPrimKind, op: in IntrinsicOp): Unit {
  val long = match k { case TPULong -> true; case _ -> false }
  val cls = if long { "java/lang/Long" } else { "java/lang/Integer" }
  val t = if long { JLong } else { JInt }
  val ps: List[JvmType] = newList()
  ps.add(t)
  ps.add(t)
  emit(c, LInvokestatic(owner = cls, name = "compareUnsigned", params = ps, ret = JInt))
  emit(c, LIconst(v = 0))
  lowerCompare(c, TPInt, op)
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

func lowerCompare(c: in LCtx, k: in TPrimKind, op: in IntrinsicOp): Unit {
  match k {
    case TPUInt -> if isOrdering(op) { lowerUnsignedOrdering(c, k, op); return }
    case TPULong -> if isOrdering(op) { lowerUnsignedOrdering(c, k, op); return }
    case _ -> ()
  }
  val yes = freshLabel(c)
  val done = freshLabel(c)
  var float = false
  match k {
    case TPLong -> emit(c, LLcmp)
    case TPULong -> emit(c, LLcmp)
    case TPDouble -> {
      float = true
      match op {
        case IoLt -> emit(c, LDcmpg)
        case IoLte -> emit(c, LDcmpg)
        case _ -> emit(c, LDcmpl)
      }
    }
    case TPFloat -> {
      float = true
      match op {
        case IoLt -> emit(c, LFcmpg)
        case IoLte -> emit(c, LFcmpg)
        case _ -> emit(c, LFcmpl)
      }
    }
    case _ -> ()
  }
  val viaCmp = float or (match k { case TPLong -> true; case TPULong -> true; case _ -> false })
  match op {
    case IoEq -> if viaCmp { emit(c, LIfeq(label = yes)) } else { emit(c, LIfIcmpeq(label = yes)) }
    case IoNeq -> if viaCmp { emit(c, LIfne(label = yes)) } else { emit(c, LIfIcmpne(label = yes)) }
    case IoLt -> if viaCmp { emit(c, LIflt(label = yes)) } else { emit(c, LIfIcmplt(label = yes)) }
    case IoLte -> if viaCmp { emit(c, LIfle(label = yes)) } else { emit(c, LIfIcmple(label = yes)) }
    case IoGt -> if viaCmp { emit(c, LIfgt(label = yes)) } else { emit(c, LIfIcmpgt(label = yes)) }
    case IoGte -> if viaCmp { emit(c, LIfge(label = yes)) } else { emit(c, LIfIcmpge(label = yes)) }
    case _ -> fail(c, "a comparison operator")
  }
  emit(c, LIconst(v = 0))
  emit(c, LGoto(label = done))
  emit(c, LLabel(name = yes))
  emit(c, LIconst(v = 1))
  emit(c, LLabel(name = done))
}

/// `/` and `%` on the unsigned kinds are `divideUnsigned` and `remainderUnsigned`; the other operators are the signed
/// instructions (the same bits).
func unsignedDivMod(c: in LCtx, k: in TPrimKind, op: in IntrinsicOp): Bool {
  val name = match op { case IoDiv -> "divideUnsigned"; case IoMod -> "remainderUnsigned"; case _ -> return false }
  val long = match k { case TPULong -> true; case TPUInt -> false; case _ -> return false }
  val t = if long { JLong } else { JInt }
  val ps: List[JvmType] = newList()
  ps.add(t)
  ps.add(t)
  emit(
    c,
    LInvokestatic(owner = if long { "java/lang/Long" } else { "java/lang/Integer" }, name = name, params = ps, ret = t)
  )
  true
}

func overflowTypeName(k: in TPrimKind): String {
  match k {
    case TPInt -> "Int"
    case TPLong -> "Long"
    case TPUInt -> "UInt"
    case TPULong -> "ULong"
    case _ -> "Int"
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

func emitPanicMessage(c: in LCtx, msg: in String): Unit {
  val ps: List[JvmType] = newList()
  ps.add(stringJvm())
  emit(c, LNew(className = "java/lang/RuntimeException"))
  emit(c, LDup)
  emit(c, LPushString(s = msg))
  emit(c, LInvokespecial(owner = "java/lang/RuntimeException", name = "<init>", params = ps, ret = JVoid))
  emit(c, LAthrow)
}

func compareUnsignedCall(c: in LCtx, long: in Bool): Unit {
  val t = if long { JLong } else { JInt }
  val ps: List[JvmType] = newList()
  ps.add(t)
  ps.add(t)
  emit(
    c,
    LInvokestatic(
      owner = if long { "java/lang/Long" } else { "java/lang/Integer" },
      name = "compareUnsigned",
      params = ps,
      ret = JInt
    )
  )
}

/// `a + b`, `a - b`, `a * b` with the overflow test of D163: the two operands on the stack are spilled, the wrapping
/// result is computed and tested exactly as the AST path's rewrite tests it (the sign trick for the signed kinds, the
/// carry, the borrow and the high word for the unsigned ones), and a failure panics with the same message on every
/// target (`arithmetic overflow: Int addition`).
func lowerCheckedArith(c: in LCtx, k: in TPrimKind, op: in IntrinsicOp): Unit {
  val long = match k { case TPLong -> true; case TPULong -> true; case _ -> false }
  val unsigned = match k { case TPUInt -> true; case TPULong -> true; case _ -> false }
  val t = if long { JLong } else { JInt }
  val ta = allocTemp(c, t)
  val tb = allocTemp(c, t)
  val tr = allocTemp(c, t)
  emitStore(c, tb, t)
  emitStore(c, ta, t)
  emitLoad(c, ta, t)
  emitLoad(c, tb, t)
  lowerArith(c, k, op)
  emitStore(c, tr, t)
  val okL = freshLabel(c)
  val word = match op { case IoAdd -> "addition"; case IoSub -> "subtraction"; case _ -> "multiplication" }
  match op {
    case IoAdd -> if unsigned {
      // A carry: the wrapped sum is below an operand.
      emitLoad(c, tr, t)
      emitLoad(c, ta, t)
      compareUnsignedCall(c, long)
      emit(c, LIfge(label = okL))
    } else {
      // Both operands have the sign the sum lacks: (a ^ r) & (b ^ r) < 0.
      emitLoad(c, ta, t)
      emitLoad(c, tr, t)
      emit(c, if long { LLxor } else { LIxor })
      emitLoad(c, tb, t)
      emitLoad(c, tr, t)
      emit(c, if long { LLxor } else { LIxor })
      emit(c, if long { LLand } else { LIand })
      if long {
        emit(c, LLconst(v = 0i64))
        emit(c, LLcmp)
      }
      emit(c, LIfge(label = okL))
    }
    case IoSub -> if unsigned {
      // A borrow: a < b.
      emitLoad(c, ta, t)
      emitLoad(c, tb, t)
      compareUnsignedCall(c, long)
      emit(c, LIfge(label = okL))
    } else {
      // The operands differ in sign and the difference has the sign of b: (a ^ b) & (a ^ r) < 0.
      emitLoad(c, ta, t)
      emitLoad(c, tb, t)
      emit(c, if long { LLxor } else { LIxor })
      emitLoad(c, ta, t)
      emitLoad(c, tr, t)
      emit(c, if long { LLxor } else { LIxor })
      emit(c, if long { LLand } else { LIand })
      if long {
        emit(c, LLconst(v = 0i64))
        emit(c, LLcmp)
      }
      emit(c, LIfge(label = okL))
    }
    case _ -> if long {
      val ps: List[JvmType] = newList()
      ps.add(JLong)
      ps.add(JLong)
      if unsigned {
        // The high word of the unsigned product must be zero.
        emitLoad(c, ta, t)
        emitLoad(c, tb, t)
        emit(c, LInvokestatic(owner = "java/lang/Math", name = "unsignedMultiplyHigh", params = ps, ret = JLong))
        emit(c, LLconst(v = 0i64))
        emit(c, LLcmp)
        emit(c, LIfeq(label = okL))
      } else {
        // The high word of the signed product must be the sign extension of the low word.
        emitLoad(c, ta, t)
        emitLoad(c, tb, t)
        emit(c, LInvokestatic(owner = "java/lang/Math", name = "multiplyHigh", params = ps, ret = JLong))
        emitLoad(c, tr, t)
        emit(c, LIconst(v = 63))
        emit(c, LLshr)
        emit(c, LLcmp)
        emit(c, LIfeq(label = okL))
      }
    } else if unsigned {
      // (a & 0xFFFFFFFF) * (b & 0xFFFFFFFF) must not exceed 0xFFFFFFFF.
      emitLoad(c, ta, t)
      emit(c, LI2l)
      emit(c, LLconst(v = 4294967295i64))
      emit(c, LLand)
      emitLoad(c, tb, t)
      emit(c, LI2l)
      emit(c, LLconst(v = 4294967295i64))
      emit(c, LLand)
      emit(c, LLmul)
      emit(c, LLconst(v = 4294967295i64))
      compareUnsignedCall(c, true)
      emit(c, LIfle(label = okL))
    } else {
      // The 64-bit product must equal the sign extension of the 32-bit one.
      emitLoad(c, ta, t)
      emit(c, LI2l)
      emitLoad(c, tb, t)
      emit(c, LI2l)
      emit(c, LLmul)
      emitLoad(c, tr, t)
      emit(c, LI2l)
      emit(c, LLcmp)
      emit(c, LIfeq(label = okL))
    }
  }
  emitPanicMessage(c, "arithmetic overflow: " + overflowTypeName(k) + " " + word)
  emit(c, LLabel(name = okL))
  emitLoad(c, tr, t)
}

/// Unary minus: `Int.MIN` and `Long.MIN` have no negation.
func lowerCheckedNeg(c: in LCtx, k: in TPrimKind): Unit {
  val long = match k { case TPLong -> true; case _ -> false }
  val t = if long { JLong } else { JInt }
  val ta = allocTemp(c, t)
  emitStore(c, ta, t)
  val okL = freshLabel(c)
  emitLoad(c, ta, t)
  if long {
    emit(c, LLconst(v = -9223372036854775807i64 - 1i64))
    emit(c, LLcmp)
    emit(c, LIfne(label = okL))
  } else {
    emit(c, LIconst(v = -2147483647 - 1))
    emit(c, LIfIcmpne(label = okL))
  }
  emitPanicMessage(c, "arithmetic overflow: " + overflowTypeName(k) + " negation")
  emit(c, LLabel(name = okL))
  emitLoad(c, ta, t)
  emit(c, if long { LLneg } else { LIneg })
}

/// `a op b` of two `Byte`s on the stack (the unsigned values, 0..255, as `int`s): `+`, `-` and `*` are computed in an `int`; the
/// result outside 0..255 panics in a checked build (`arithmetic overflow: Byte addition`, as the AST path's rewrite has it) and is
/// reduced modulo 256 otherwise; `/` and `%` of unsigned values stay in range.
func lowerByteArith(c: in LCtx, op: in IntrinsicOp): Unit {
  lowerArith(c, TPInt, op)
  if not isCheckedOp(op) {
    return
  }
  if c.env.checkedArith {
    val tr = allocTemp(c, JInt)
    emitStore(c, tr, JInt)
    val okL = freshLabel(c)
    emitLoad(c, tr, JInt)
    emit(c, LIconst(v = 8))
    emit(c, LIushr)
    emit(c, LIfeq(label = okL))
    val word = match op { case IoAdd -> "addition"; case IoSub -> "subtraction"; case _ -> "multiplication" }
    emitPanicMessage(c, "arithmetic overflow: Byte " + word)
    emit(c, LLabel(name = okL))
    emitLoad(c, tr, JInt)
  } else {
    maskUnsignedByte(c)
  }
}

/// An arithmetic operator: the overflow-checked form of D163 when the unit asks for it, the wrapping instruction
/// otherwise.
func lowerArithOp(c: in LCtx, k: in TPrimKind, op: in IntrinsicOp): Unit {
  if c.env.checkedArith and isCheckedKind(k) and isCheckedOp(op) {
    lowerCheckedArith(c, k, op)
  } else {
    lowerArith(c, k, op)
  }
}

func lowerArith(c: in LCtx, k: in TPrimKind, op: in IntrinsicOp): Unit {
  if unsignedDivMod(c, k, op) {
    return
  }
  match k {
    case TPULong -> lowerArith(c, TPLong, op)
    case TPUInt -> lowerArith(c, TPInt, op)
    case TPLong -> match op {
      case IoAdd -> emit(c, LLadd)
      case IoSub -> emit(c, LLsub)
      case IoMul -> emit(c, LLmul)
      case IoDiv -> emit(c, LLdiv)
      case IoMod -> emit(c, LLrem)
      case IoBitAnd -> emit(c, LLand)
      case IoBitOr -> emit(c, LLor)
      case IoBitXor -> emit(c, LLxor)
      case _ -> fail(c, "a Long operator")
    }
    case TPDouble -> match op {
      case IoAdd -> emit(c, LDadd)
      case IoSub -> emit(c, LDsub)
      case IoMul -> emit(c, LDmul)
      case IoDiv -> emit(c, LDdiv)
      case IoMod -> emit(c, LDrem)
      case _ -> fail(c, "a Double operator")
    }
    case TPFloat -> match op {
      case IoAdd -> emit(c, LFadd)
      case IoSub -> emit(c, LFsub)
      case IoMul -> emit(c, LFmul)
      case IoDiv -> emit(c, LFdiv)
      case IoMod -> emit(c, LFrem)
      case _ -> fail(c, "a Float operator")
    }
    case _ -> match op {
      case IoAdd -> emit(c, LIadd)
      case IoSub -> emit(c, LIsub)
      case IoMul -> emit(c, LImul)
      case IoDiv -> emit(c, LIdiv)
      case IoMod -> emit(c, LIrem)
      case IoBitAnd -> emit(c, LIand)
      case IoBitOr -> emit(c, LIor)
      case IoBitXor -> emit(c, LIxor)
      case _ -> fail(c, "an Int operator")
    }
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
    // `T.tryFrom(x)` on a distinct or range type `T`: the wrapper class's static `tryFrom`, which answers `Ok(T)` or `Err(message)`.
    case IoTryFrom -> {
      val target = match e.ty {
        case TNamed(_, rargs) -> if rargs.count == 2 {
          rargs[0]
        } else {
          fail(c, "a malformed tryFrom")
          return
        }
        case _ -> {
          fail(c, "a malformed tryFrom")
          return
        }
      }
      val rep = match target {
        case TNamed(dsym, _) -> match distinctRepOf(c.env, dsym) {
          case Some(d) -> d
          case None -> {
            fail(c, "tryFrom of " + showTy(c.env, target))
            return
          }
        }
        case _ -> {
          fail(c, "tryFrom of " + showTy(c.env, target))
          return
        }
      }
      if vals.count != 1 {
        fail(c, "a malformed tryFrom")
        return
      }
      lowerExpr(c, vals[0])
      emit(
        c,
        LInvokestatic(owner = rep.cls, name = "tryFrom", params = [rep.under], ret = JRef(className = "Std/Core/Result"))
      )
    }
    case IoNot -> {
      if vals.count != 1 {
        fail(c, "a malformed not")
        return
      }
      lowerExpr(c, vals[0])
      emit(c, LIconst(v = 1))
      emit(c, LIxor)
    }
    case IoNeg -> {
      if vals.count != 1 {
        fail(c, "a malformed negation")
        return
      }
      val k = match primOf(c, vals[0].ty, "negation") { case Some(k) -> k; case None -> return }
      match k {
        case TPUInt -> {
          fail(c, "negation of UInt")
          return
        }
        case TPULong -> {
          fail(c, "negation of ULong")
          return
        }
        case _ -> ()
      }
      // `-2147483648` is the literal negated, which the AST lowering folds: `Int.MIN` has no checked negation to run.
      val folded = match vals[0].kind {
        case XLit(TLInt(v)) -> match k {
          case TPInt -> {
            emit(c, LIconst(v = (0 - v).toInt()))
            true
          }
          case TPLong -> {
            emit(c, LLconst(v = 0 - v))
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
        case TPLong -> if c.env.checkedArith { lowerCheckedNeg(c, k) } else { emit(c, LLneg) }
        case TPDouble -> emit(c, LDneg)
        case TPFloat -> emit(c, LFneg)
        case TPInt -> if c.env.checkedArith { lowerCheckedNeg(c, k) } else { emit(c, LIneg) }
        case _ -> emit(c, LIneg)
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
    case IoBuiltin(name) -> lowerBuiltin(c, name, vals, e.ty)
    case _ -> fail(c, "an intrinsic operator")
  }
}

func stringCall(c: in LCtx, name: in String, params: in List[JvmType], ret: in JvmType): Unit {
  emit(c, LInvokevirtual(owner = "java/lang/String", name = name, params = params, ret = ret))
}

func concatStrings(c: in LCtx): Unit {
  val ps: List[JvmType] = newList()
  ps.add(stringJvm())
  stringCall(c, "concat", ps, stringJvm())
}

/// `await e`: an `async func` is a synchronous method on the JVM (docs/44: no suspend point), so its call already
/// leaves the result and awaiting it is that value; a `Task[T]` handle is joined by the package's `__lyric_await`
/// helper, which the spawn slice brings.
func lowerAwait(c: in LCtx, e: in TExpr, inner: in TExpr): Unit {
  if isTaskTy(inner.ty) {
    lowerExpr(c, inner)
    emit(
      c,
      LInvokestatic(owner = dottedToPath(c.env.pkg), name = "__lyric_await", params = [objectJvm()], ret = objectJvm())
    )
    match jvmTyOf(c.env, e.ty) {
      case Some(JVoid) -> emit(c, LPop)
      case Some(jt) -> emitUnerase(c, jt)
      case None -> fail(c, "an await of a task of " + showTy(c.env, e.ty))
    }
    return
  }
  match inner.ty {
    case TNamed(sym, _) -> if isBuiltinSymbol(sym) { fail(c, "an await of a task handle"); return }
    case _ -> ()
  }
  lowerExpr(c, inner)
}

/// The catch class of a finalizer's handler: a catch-all (`""`) in an async generator's body, because a typed handler does not intercept
/// the interrupt that unwinds an abandoned or closed generator (`lowerAsyncGenerator`, #7729, D142), so a typed one would skip the
/// `finally` of a producer suspended at a `yield`.
func finCatchClass(c: in LCtx): String {
  match c.genElem {
    case Some(_) -> ""
    case None -> "java/lang/Throwable"
  }
}

/// `yield v` in an async generator's body (D1038): the operand is coerced to the element type of the generator class, and `LYield`
/// (a meta instruction `lowerAsyncGenerator` replaces with the rendezvous call) takes it off the stack.
func lowerYield(c: in LCtx, inner: in TExpr): Unit {
  val elem = match c.genElem {
    case Some(t) -> t
    case None -> {
      fail(c, "a yield outside an async generator")
      return
    }
  }
  lowerExpr(c, inner)
  match exprJvmTy(c, inner) {
    case Some(vt) -> adaptTo(c, vt, elem, "a yielded value")
    case None -> fail(c, "a yielded value of type " + showTy(c.env, inner.ty))
  }
  emit(c, LYield)
}

func lowerInterp(c: in LCtx, parts: in List[TExpr]): Unit {
  if parts.count == 0 {
    emit(c, LPushString(s = ""))
    return
  }
  var i = 0
  for p in parts {
    if not isStringTy(p.ty) {
      fail(c, "an interpolation part of type " + showTy(c.env, p.ty))
      return
    }
    lowerExpr(c, p)
    if i > 0 {
      concatStrings(c)
    }
    i = i + 1
  }
}

/// `a == b`, `a < b` and the rest on two `String`s on the stack: ordinal, as `equals` and `compareTo` are.
func lowerStringCompare(c: in LCtx, op: in IntrinsicOp): Unit {
  match op {
    case IoEq -> {
      val ps: List[JvmType] = newList()
      ps.add(JRef(className = "java/lang/Object"))
      stringCall(c, "equals", ps, JBoolean)
    }
    case IoNeq -> {
      val ps: List[JvmType] = newList()
      ps.add(JRef(className = "java/lang/Object"))
      stringCall(c, "equals", ps, JBoolean)
      emit(c, LIconst(v = 1))
      emit(c, LIxor)
    }
    case _ -> {
      val ps: List[JvmType] = newList()
      ps.add(stringJvm())
      stringCall(c, "compareTo", ps, JInt)
      emit(c, LIconst(v = 0))
      lowerCompare(c, TPInt, op)
    }
  }
}

func scalarToStringParam(t: in Ty): Option[JvmType] {
  match t {
    case TPrim(TPInt) -> Some(value = JInt)
    case TPrim(TPLong) -> Some(value = JLong)
    case TPrim(TPBool) -> Some(value = JBoolean)
    case TPrim(TPChar) -> Some(value = JChar)
    case _ -> None
  }
}

/// The scalar an inline range type is represented as; any other type as it is.
func scalarRepresentation(t: in Ty): Ty {
  match t {
    case TRefined(u, _, _, _, _, _) -> scalarRepresentation(u)
    case _ -> t
  }
}

/// `toString(v)` of a scalar or a `String`: the unsigned, `Byte` and floating forms the language prints, else
/// `String.valueOf`.
func lowerToStringValue(c: in LCtx, v0: in TExpr): Unit {
  // A distinct value renders as its underlying value (docs/01 section 2.3): unwrapped, then as that scalar or string.
  val v = match v0.ty {
    case TNamed(sym, _) -> match distinctRepOf(c.env, sym) {
      case Some(d) -> TExpr(
        id = v0.id,
        ty = d.underTy,
        span = v0.span,
        kind = XConvert(kind = CvUnwrapDistinct(sym = sym), inner = v0)
      )
      case None -> v0
    }
    case _ -> v0
  }
  val ut = scalarRepresentation(v.ty)
  if isStringTy(ut) {
    lowerExpr(c, v)
    return
  }
  match ut {
    case TPrim(TPUInt) -> {
      lowerExpr(c, v)
      val ps: List[JvmType] = newList()
      ps.add(JInt)
      emit(c, LInvokestatic(owner = "java/lang/Integer", name = "toUnsignedString", params = ps, ret = stringJvm()))
      return
    }
    case TPrim(TPULong) -> {
      lowerExpr(c, v)
      val ps: List[JvmType] = newList()
      ps.add(JLong)
      emit(c, LInvokestatic(owner = "java/lang/Long", name = "toUnsignedString", params = ps, ret = stringJvm()))
      return
    }
    // A `Byte` prints as its unsigned value: the low eight bits of the `int` a read may leave signed.
    case TPrim(TPByte) -> {
      lowerExpr(c, v)
      maskUnsignedByte(c)
      emit(c, LInvokestatic(owner = "java/lang/String", name = "valueOf", params = [JInt], ret = stringJvm()))
      return
    }
    case _ -> ()
  }
  match ut {
    case TPrim(TPDouble) -> {
      lowerExpr(c, v)
      markHelper(c, "__lyricDStr")
      emit(c, LInvokestatic(owner = dottedToPath(c.env.pkg), name = "__lyricDStr", params = [JDouble], ret = stringJvm()))
      return
    }
    case TPrim(TPFloat) -> {
      lowerExpr(c, v)
      markHelper(c, "__lyricFStr")
      emit(c, LInvokestatic(owner = dottedToPath(c.env.pkg), name = "__lyricFStr", params = [JFloat], ret = stringJvm()))
      return
    }
    case _ -> ()
  }
  match scalarToStringParam(ut) {
    case Some(pt) -> {
      lowerExpr(c, v)
      val ps: List[JvmType] = newList()
      ps.add(pt)
      emit(c, LInvokestatic(owner = "java/lang/String", name = "valueOf", params = ps, ret = stringJvm()))
    }
    case None -> match v.ty {
      // A `Unit` renders as `()`; its expression runs for its effects and leaves no value.
      case TPrim(TPUnit) -> {
        lowerExpr(c, v)
        emit(c, LPushString(s = "()"))
      }
      // A host object renders through its own `toString()` (`String.valueOf(Object)`, which prints a null the host returned as `null`).
      case TExtern(_) -> match exprJvmTy(c, v) {
        case Some(JRef(_)) -> {
          lowerExpr(c, v)
          emit(c, LInvokestatic(owner = "java/lang/String", name = "valueOf", params = [objectJvm()], ret = stringJvm()))
        }
        case _ -> fail(c, "toString of " + showTy(c.env, v.ty))
      }
      // A `Never` value does not return: its code runs for the effect of ending the path, and the string is never produced.
      case TNever -> {
        lowerExpr(c, v)
        emit(c, LPushString(s = ""))
      }
      // A value of a type parameter in the erased body of a layout-sensitive type's member: under the layout policy an argument whose layout
      // the erased form does not tell (`UInt`, `ULong`, `Char`, `Byte`) makes the type an instance of its own with its own copy of the member
      // (D1525, D1540), so this body runs for the arguments the host object renders correctly.
      case TParam(_, _) -> if c.env.layoutPolicy {
        lowerExpr(c, v)
        emit(c, LInvokestatic(owner = "java/lang/String", name = "valueOf", params = [objectJvm()], ret = stringJvm()))
      } else {
        fail(c, "toString of " + showTy(c.env, v.ty))
      }
      case _ -> fail(c, "toString of " + showTy(c.env, v.ty))
    }
  }
  return
}

func lowerPrint(c: in LCtx, name: in String, vals: in List[TExpr]): Unit {
  val ps: List[JvmType] = newList()
  if vals.count == 1 {
    // The value is rendered as `toString` renders it, so a scalar prints as the language prints it.
    lowerToStringValue(c, vals[0])
    val tmp = allocTemp(c, stringJvm())
    emitStore(c, tmp, stringJvm())
    emit(c, LGetstatic(owner = "java/lang/System", name = "out", t = JRef(className = "java/io/PrintStream")))
    emitLoad(c, tmp, stringJvm())
    ps.add(stringJvm())
  } else if vals.count == 0 {
    emit(c, LGetstatic(owner = "java/lang/System", name = "out", t = JRef(className = "java/io/PrintStream")))
  } else {
    fail(c, "a malformed " + name)
    return
  }
  emit(c, LInvokevirtual(owner = "java/io/PrintStream", name = name, params = ps, ret = JVoid))
}

/// The instructions of a numeric conversion method (`x.toLong()`), as the AST lowering emits them: `Float` and
/// `Double` truncate toward zero and saturate (`f2i`, `d2l`), `Long.toInt` keeps the low 32 bits.
func convBuiltin(name: in String): Option[List[LInsn]] {
  val xs: List[LInsn] = newList()
  if name == "Int.toLong" {
    xs.add(LI2l)
  } else if name == "Int.toDouble" {
    xs.add(LI2d)
  } else if name == "Int.toFloat" {
    xs.add(LI2f)
  } else if name == "Long.toInt" {
    xs.add(LL2i)
  } else if name == "Long.toDouble" {
    xs.add(LL2d)
  } else if name == "Long.toFloat" {
    xs.add(LL2f)
  } else if name == "Double.toInt" {
    xs.add(LD2i)
  } else if name == "Double.toLong" {
    xs.add(LD2l)
  } else if name == "Double.toFloat" {
    xs.add(LD2f)
  } else if name == "Float.toInt" {
    xs.add(LF2i)
  } else if name == "Float.toLong" {
    xs.add(LF2l)
  } else if name == "Float.toDouble" {
    xs.add(LF2d)
  } else if name == "UInt.toULong" {
    // Zero-extends: the unsigned value as a `long`.
    xs.add(LInvokestatic(owner = "java/lang/Integer", name = "toUnsignedLong", params = [JInt], ret = JLong))
  } else if name == "Byte.toULong" {
    xs.add(LIconst(v = 255))
    xs.add(LIand)
    xs.add(LI2l)
  } else if name == "Byte.toUInt" {
    xs.add(LIconst(v = 255))
    xs.add(LIand)
  } else if name == "UInt.toUInt" or name == "ULong.toULong" {
    // The marker the middle end writes on an unsigned operand: the value as it is.
    ()
  } else {
    return None
  }
  Some(value = xs)
}

/// `nativeLoadByte(p, offset)` and `nativeStoreByte(p, offset, v)`: the byte at `p + offset` through a one-byte `MemorySegment`.  The
/// pointer, the offset and the value wait in locals so a branch in one never leaves the others on the stack.
func lowerNativeByte(c: in LCtx, store: in Bool, vals: in List[TExpr]): Unit {
  val segTy = JRef(className = "java/lang/foreign/MemorySegment")
  val layoutTy = JRef(className = "java/lang/foreign/ValueLayout$OfByte")
  val p = allocTemp(c, JLong)
  val off = allocTemp(c, JLong)
  lowerExpr(c, vals[0])
  emitStore(c, p, JLong)
  lowerExpr(c, vals[1])
  match exprJvmTy(c, vals[1]) {
    case Some(JLong) -> ()
    case _ -> emit(c, LI2l)
  }
  emitStore(c, off, JLong)
  var v = 0 - 1
  if store {
    lowerExpr(c, vals[2])
    v = allocTemp(c, JInt)
    emitStore(c, v, JInt)
  }
  emitLoad(c, p, JLong)
  emitLoad(c, off, JLong)
  emit(c, LLadd)
  emit(
    c,
    LInvokestaticIface(owner = "java/lang/foreign/MemorySegment", name = "ofAddress", params = [JLong], ret = segTy)
  )
  emit(c, LLconst(v = 1i64))
  emit(
    c,
    LInvokeinterface(
      owner = "java/lang/foreign/MemorySegment",
      name = "reinterpret",
      params = [JLong],
      ret = segTy,
      argCount = 3
    )
  )
  emit(c, LGetstatic(owner = "java/lang/foreign/ValueLayout", name = "JAVA_BYTE", t = layoutTy))
  emit(c, LLconst(v = 0i64))
  if store {
    emitLoad(c, v, JInt)
    emit(
      c,
      LInvokeinterface(
        owner = "java/lang/foreign/MemorySegment",
        name = "set",
        params = [layoutTy, JLong, JByte],
        ret = JVoid,
        argCount = 5
      )
    )
  } else {
    emit(
      c,
      LInvokeinterface(
        owner = "java/lang/foreign/MemorySegment",
        name = "get",
        params = [layoutTy, JLong],
        ret = JByte,
        argCount = 4
      )
    )
    maskUnsignedByte(c)
  }
}

/// The JVM type a numeric receiver of a conversion method (`Byte.toLong`) has on the stack: an `int` for `Int`, `UInt` and `Char`, a
/// `long` for `Long`.  A `ULong` is not here: its conversions to `Double` and `Float` need the unsigned reading, which stays on the AST
/// path.
func numericRecvJvm(name: in String): Option[JvmType] {
  if name == "Byte" {
    Some(value = JByte)
  } else if name == "Char" {
    Some(value = JChar)
  } else if name == "Int" or name == "UInt" {
    Some(value = JInt)
  } else if name == "Long" or name == "ULong" {
    Some(value = JLong)
  } else if name == "Float" {
    Some(value = JFloat)
  } else if name == "Double" {
    Some(value = JDouble)
  } else {
    None
  }
}

/// `x.toInt()`, `toLong()`, `toDouble()`, `toFloat()` and `toByte()` on a numeric receiver, as the AST lowering's `emitTo*Jvm` have
/// them: a `Byte` is masked to its unsigned value first, and `toByte` keeps the low eight bits (a Lyric `Byte` is unsigned).  True when
/// `name` is one.
func lowerNumericConversion(c: in LCtx, name: in String, v: in TExpr): Bool {
  val dot = match Str.indexOf(name, ".") { case Some(i) -> i; case None -> return false }
  val recv = match numericRecvJvm(Str.substring(name, 0, dot)) { case Some(t) -> t; case None -> return false }
  val m = Str.substring(name, dot + 1)
  // `toChar` is checked for the wider types (`__lyricToChar`, handled apart); a `Byte` or a `Char` always is one.
  val charFromNarrow = m == "toChar" and (name == "Byte.toChar" or name == "Char.toChar")
  if not (m == "toInt" or m == "toLong" or m == "toDouble" or m == "toFloat" or m == "toByte" or charFromNarrow) {
    return false
  }
  // A `ULong` receiver reaches here only as the reinterpretation `Lyric.Tir.Unsigned` leaves of `toLong()` on a range or distinct type
  // over `ULong` (D1279): the 64 bits as they are.  `toDouble` and `toFloat` of a `ULong` are lowered to a corrected block before this.
  if Str.startsWith(name, "ULong.") and m != "toLong" {
    return false
  }
  lowerExpr(c, v)
  if charFromNarrow {
    match recv {
      case JByte -> maskUnsignedByte(c)
      case _ -> ()
    }
    emit(c, LI2c)
    return true
  }
  // A `UInt` is an `int` holding the unsigned value: `toLong`, `toDouble` and `toFloat` read it zero-extended.
  val unsignedInt = Str.startsWith(name, "UInt.") and (m == "toLong" or m == "toDouble" or m == "toFloat")
  if unsignedInt {
    emit(c, LInvokestatic(owner = "java/lang/Integer", name = "toUnsignedLong", params = [JInt], ret = JLong))
    if m == "toDouble" {
      emit(c, LL2d)
    } else if m == "toFloat" {
      emit(c, LL2f)
    }
  } else if m == "toLong" {
    match recv {
      case JLong -> ()
      case JFloat -> emit(c, LF2l)
      case JDouble -> emit(c, LD2l)
      case JByte -> {
        maskUnsignedByte(c)
        emit(c, LI2l)
      }
      case _ -> emit(c, LI2l)
    }
  } else if m == "toDouble" {
    match recv {
      case JDouble -> ()
      case JLong -> emit(c, LL2d)
      case JFloat -> emit(c, LF2d)
      case JByte -> {
        maskUnsignedByte(c)
        emit(c, LI2d)
      }
      case _ -> emit(c, LI2d)
    }
  } else if m == "toFloat" {
    match recv {
      case JFloat -> ()
      case JDouble -> emit(c, LD2f)
      case JLong -> emit(c, LL2f)
      case JByte -> {
        maskUnsignedByte(c)
        emit(c, LI2f)
      }
      case _ -> emit(c, LI2f)
    }
  } else {
    match recv {
      case JLong -> emit(c, LL2i)
      case JFloat -> emit(c, LF2i)
      case JDouble -> emit(c, LD2i)
      case JByte -> maskUnsignedByte(c)
      case _ -> ()
    }
    if m == "toByte" {
      emit(c, LIconst(v = 255))
      emit(c, LIand)
    }
  }
  true
}

/// `e.message` and `e.typeName` of a caught exception (`Ty::TException`), as the AST lowering has them: a null
/// `getMessage()` (many JDK exceptions) falls back to `toString()`, since a Lyric `String` is never null.
func lowerExceptionMember(c: in LCtx, member: in String, e: in TExpr): Unit {
  val throwableTy = JRef(className = "java/lang/Throwable")
  lowerExpr(c, e)
  val noPs: List[JvmType] = newList()
  if member == "message" {
    val slot = allocTemp(c, throwableTy)
    emitStore(c, slot, throwableTy)
    emitLoad(c, slot, throwableTy)
    emit(c, LInvokevirtual(owner = "java/lang/Throwable", name = "getMessage", params = noPs, ret = stringJvm()))
    emitLoad(c, slot, throwableTy)
    emit(c, LInvokevirtual(owner = "java/lang/Object", name = "toString", params = noPs, ret = stringJvm()))
    val ps: List[JvmType] = newList()
    ps.add(objectJvm())
    ps.add(objectJvm())
    emit(c, LInvokestatic(owner = "java/util/Objects", name = "requireNonNullElse", params = ps, ret = objectJvm()))
    emit(c, LCheckcast(className = "java/lang/String"))
  } else {
    emit(
      c,
      LInvokevirtual(
        owner = "java/lang/Object",
        name = "getClass",
        params = noPs,
        ret = JRef(className = "java/lang/Class")
      )
    )
    emit(c, LInvokevirtual(owner = "java/lang/Class", name = "getSimpleName", params = noPs, ret = stringJvm()))
  }
}

/// Whether `sym` is the top-level function `name` of the package `pkg`.
func isStdFn(c: in LCtx, sym: in SymbolId, pkg: in String, name: in String): Bool {
  match keyOfSym(c.env, sym) {
    case Some(k) -> match tirTopLevelFn(k) {
      case Some(n) -> n.pkg == pkg and
        (
          n.name == name or
            (
              n.isInstance and
                (Str.startsWith(n.name, name + "__") or Str.startsWith(n.name, name + "["))
            )
        )
      case None -> false
    }
    case None -> false
  }
}

/// The element type of a `List[T]`, which the JVM represents as a `java.util.ArrayList`.
func listElemOf(t: in Ty): Option[Ty] {
  match t {
    case TExtern(h) -> if hostClassOf(h.name) == "java/util/ArrayList" and h.args.count == 1 {
      Some(value = h.args[0])
    } else {
      None
    }
    // D167: an `array[N, T]` of a non-primitive element is an `ArrayList`, as `List[T]` is.
    case TArray(_, el) -> match primArrayElemOf(t) { case Some(_) -> None; case None -> Some(value = el) }
    case _ -> None
  }
}

/// Whether `t` is a `Map[K, V]`, which the JVM represents as a `java.util.HashMap`.
func isMapTy(t: in Ty): Bool {
  match t {
    case TExtern(h) -> hostClassOf(h.name) == "java/util/HashMap" and h.args.count == 2
    case _ -> false
  }
}

func mapCall(c: in LCtx, name: in String, params: in List[JvmType], ret: in JvmType): Unit {
  emit(c, LInvokevirtual(owner = "java/util/HashMap", name = name, params = params, ret = ret))
}

/// The `Map` members the builder records by name, as the `HashMap` calls the AST lowering makes: `add` and `set` are `put`,
/// and `remove` is `keySet().remove(key)`, which says whether the key was present (`HashMap.remove` returns the old value,
/// which cannot tell an absent key from one mapped to null).  True when `name` is one.
func lowerMapBuiltin(c: in LCtx, name: in String, vals: in List[TExpr]): Bool {
  if not Str.startsWith(name, "Map.") or vals.count == 0 or not isMapTy(vals[0].ty) {
    return false
  }
  val m = Str.substring(name, 4)
  if m == "count" and vals.count == 1 {
    lowerExpr(c, vals[0])
    mapCall(c, "size", newList(), JInt)
    return true
  }
  if (m == "add" or m == "set") and vals.count == 3 {
    lowerExpr(c, vals[0])
    lowerBoxed(c, vals[1])
    lowerBoxed(c, vals[2])
    mapCall(c, "put", objectParams(2), objectJvm())
    emit(c, LPop)
    return true
  }
  if m == "clear" and vals.count == 1 {
    lowerExpr(c, vals[0])
    mapCall(c, "clear", newList(), JVoid)
    return true
  }
  if m == "containsKey" and vals.count == 2 {
    lowerExpr(c, vals[0])
    lowerBoxed(c, vals[1])
    mapCall(c, "containsKey", objectParams(1), JBoolean)
    return true
  }
  if m == "containsValue" and vals.count == 2 {
    lowerExpr(c, vals[0])
    lowerBoxed(c, vals[1])
    mapCall(c, "containsValue", objectParams(1), JBoolean)
    return true
  }
  if m == "remove" and vals.count == 2 {
    lowerExpr(c, vals[0])
    mapCall(c, "keySet", newList(), JRef(className = "java/util/Set"))
    lowerBoxed(c, vals[1])
    emit(
      c,
      LInvokeinterface(owner = "java/util/Set", name = "remove", params = objectParams(1), ret = JBoolean, argCount = 2)
    )
    return true
  }
  false
}

func listJvm(): JvmType {
  JRef(className = "java/util/ArrayList")
}

func objectParams(n: in Int): List[JvmType] {
  val res: List[JvmType] = newList()
  var i = 0
  while i < n {
    res.add(objectJvm())
    i = i + 1
  }
  res
}

/// `v` lowered for an `Object` slot of a collection: a primitive is boxed (a value the erasure pass has marked is already).
func lowerBoxed(c: in LCtx, v: in TExpr): Unit {
  lowerExpr(c, v)
  match exprJvmTy(c, v) {
    // The one `Unit` value is a `null` in an erased slot (D271): Lyric has no null, so nothing else can be.
    case Some(JVoid) -> emit(c, LAconstNull)
    case Some(jt) -> match boxOf(jt) { case Some(b) -> emit(c, b); case None -> () }
    case None -> fail(c, "a collection element of type " + showTy(c.env, v.ty))
  }
}

func listCall(c: in LCtx, name: in String, params: in List[JvmType], ret: in JvmType): Unit {
  emit(c, LInvokevirtual(owner = "java/util/ArrayList", name = name, params = params, ret = ret))
}

/// Whether `t` is a `Set[T]`: the host `java.util.HashSet`.
func isSetTy(t: in Ty): Bool {
  match t {
    case TExtern(h) -> hostClassOf(h.name) == "java/util/HashSet" and h.args.count == 1
    case _ -> false
  }
}

/// The `Set` members the builder records by name (`Set.add`, `Set.contains`, `Set.remove`, `Set.count`) as the `HashSet` calls the
/// AST lowering makes; an element crosses an `Object` slot boxed.  `add` and `remove` answer a `Bool` that a statement discards.  True
/// when `name` is one.
func lowerSetBuiltin(c: in LCtx, name: in String, vals: in List[TExpr], resTy: in Ty): Bool {
  if not Str.startsWith(name, "Set.") or vals.count == 0 or not isSetTy(vals[0].ty) {
    return false
  }
  val m = Str.substring(name, 4)
  if m == "count" and vals.count == 1 {
    lowerExpr(c, vals[0])
    emit(c, LInvokevirtual(owner = "java/util/HashSet", name = "size", params = newList(), ret = JInt))
    return true
  }
  if m == "clear" and vals.count == 1 {
    lowerExpr(c, vals[0])
    emit(c, LInvokevirtual(owner = "java/util/HashSet", name = "clear", params = newList(), ret = JVoid))
    return true
  }
  if (m == "add" or m == "remove" or m == "contains") and vals.count == 2 {
    lowerExpr(c, vals[0])
    lowerBoxed(c, vals[1])
    emit(c, LInvokevirtual(owner = "java/util/HashSet", name = m, params = objectParams(1), ret = JBoolean))
    if m != "contains" and not hasValue(resTy) {
      emit(c, LPop)
    }
    return true
  }
  false
}

/// The `List` members the builder records by name (`List.add`, `List.count`, ...) as the `ArrayList` calls the AST lowering
/// makes; an element crosses an `Object` slot boxed and comes back through the node's own type.  True when `name` is one.
func lowerListBuiltin(c: in LCtx, name: in String, vals: in List[TExpr], resTy: in Ty): Bool {
  if not Str.startsWith(name, "List.") or vals.count == 0 {
    return false
  }
  match listElemOf(vals[0].ty) {
    case None -> return false
    case Some(_) -> ()
  }
  val m = Str.substring(name, 5)
  if m == "count" and vals.count == 1 {
    lowerExpr(c, vals[0])
    listCall(c, "size", newList(), JInt)
    return true
  }
  if m == "add" and vals.count == 2 {
    lowerExpr(c, vals[0])
    lowerBoxed(c, vals[1])
    listCall(c, "add", objectParams(1), JBoolean)
    emit(c, LPop)
    return true
  }
  if m == "add" and vals.count == 3 {
    lowerExpr(c, vals[0])
    lowerExpr(c, vals[1])
    lowerBoxed(c, vals[2])
    val ps: List[JvmType] = newList()
    ps.add(JInt)
    ps.add(objectJvm())
    listCall(c, "add", ps, JVoid)
    return true
  }
  if m == "set" and vals.count == 3 {
    lowerExpr(c, vals[0])
    lowerExpr(c, vals[1])
    lowerBoxed(c, vals[2])
    val ps: List[JvmType] = newList()
    ps.add(JInt)
    ps.add(objectJvm())
    listCall(c, "set", ps, objectJvm())
    emit(c, LPop)
    return true
  }
  if m == "contains" and vals.count == 2 {
    lowerExpr(c, vals[0])
    lowerBoxed(c, vals[1])
    listCall(c, "contains", objectParams(1), JBoolean)
    return true
  }
  if (m == "indexOf" or m == "lastIndexOf") and vals.count == 2 {
    lowerExpr(c, vals[0])
    lowerBoxed(c, vals[1])
    listCall(c, m, objectParams(1), JInt)
    return true
  }
  if m == "toArray" and vals.count == 1 {
    // A fresh `Object[]` of the boxed elements, the representation of a slice (D991); a `slice[Byte]` is a `byte[]` (D1521).
    lowerExpr(c, vals[0])
    listCall(c, "toArray", newList(), objectArrayJvm())
    emitBoxedSliceAs(c, resTy)
    return true
  }
  if m == "clear" and vals.count == 1 {
    lowerExpr(c, vals[0])
    listCall(c, "clear", newList(), JVoid)
    return true
  }
  // `xs.toList()` is a fresh copy: `new ArrayList(xs)`.
  if m == "toList" and vals.count == 1 {
    emit(c, LNew(className = "java/util/ArrayList"))
    emit(c, LDup)
    lowerExpr(c, vals[0])
    emit(
      c,
      LInvokespecial(
        owner = "java/util/ArrayList",
        name = "<init>",
        params = [JRef(className = "java/util/Collection")],
        ret = JVoid
      )
    )
    return true
  }
  // `xs.remove(v)` removes the first element equal to `v` and says whether there was one: `ArrayList.remove(Object)` on the boxed value.
  if m == "remove" and vals.count == 2 {
    lowerExpr(c, vals[0])
    lowerBoxed(c, vals[1])
    listCall(c, "remove", objectParams(1), JBoolean)
    return true
  }
  if m == "removeAt" and vals.count == 2 {
    lowerExpr(c, vals[0])
    lowerExpr(c, vals[1])
    val ps: List[JvmType] = newList()
    ps.add(JInt)
    listCall(c, "remove", ps, objectJvm())
    emit(c, LPop)
    return true
  }
  false
}

/// An `Object[]` of boxed elements on the stack as the representation of the slice type `t`: a slice of a scalar is its primitive array
/// (D1521, D1524), any other is the `Object[]` itself.
func emitBoxedSliceAs(c: in LCtx, t: in Ty): Unit {
  match slicePrimElem(t) {
    case Some(el) -> {
      val name = unboxArrayHelperName(el)
      markHelper(c, name)
      emit(
        c,
        LInvokestatic(owner = dottedToPath(c.env.pkg), name = name, params = [objectArrayJvm()], ret = JArray(elem = el))
      )
    }
    case None -> ()
  }
}

/// The slice `e` as the array the slice operations read: its primitive array for a slice of a scalar, an `Object[]` for any other; an erased
/// `slice[T]` (an `Object` that is either, D1521) is normalised to an `Object[]` by `__lyricAsObjs`.
func lowerSliceOperand(c: in LCtx, e: in TExpr): Unit {
  lowerExpr(c, e)
  if isErasedSliceTy(e.ty) {
    markHelper(c, "__lyricAsObjs")
    emit(
      c,
      LInvokestatic(
        owner = dottedToPath(c.env.pkg),
        name = "__lyricAsObjs",
        params = [objectJvm()],
        ret = objectArrayJvm()
      )
    )
  }
}

/// The slice `e` as an `Object[]` of boxed elements, whichever representation it has: a primitive array is boxed by `__lyricAsObjs`.
func lowerSliceAsObjs(c: in LCtx, e: in TExpr): Unit {
  lowerExpr(c, e)
  if isErasedSliceTy(e.ty) or isPrimSliceTy(e.ty) {
    markHelper(c, "__lyricAsObjs")
    emit(
      c,
      LInvokestatic(
        owner = dottedToPath(c.env.pkg),
        name = "__lyricAsObjs",
        params = [objectJvm()],
        ret = objectArrayJvm()
      )
    )
  }
}

/// The `slice` members the builder records by name: `length` is `arraylength`, and `append`, `concat` and `slice` make a
/// fresh `Object[]` with `java.util.Arrays` so a slice value is never aliased by an operation (D991).  True when `name` is one.
func lowerSliceBuiltin(c: in LCtx, name: in String, vals: in List[TExpr]): Bool {
  if not Str.startsWith(name, "slice.") or vals.count == 0 {
    return false
  }
  if isNone(jvmTyOf(c.env, vals[0].ty)) {
    return false
  }
  match vals[0].ty {
    case TSlice(_) -> ()
    case _ -> return false
  }
  // A slice of a scalar is its primitive array (D1521, D1524); an erased `slice[T]` is read as an `Object[]` (`lowerSliceOperand`), so the
  // code below that names `arr` is the `Object[]` one except for those.
  val pel = slicePrimElem(vals[0].ty)
  val arr = match pel { case Some(p) -> JArray(elem = p); case None -> objectArrayJvm() }
  val m = Str.substring(name, 6)
  if m == "length" and vals.count == 1 {
    lowerSliceOperand(c, vals[0])
    emit(c, LArraylength)
    return true
  }
  if m == "toList" and vals.count == 1 {
    emit(c, LNew(className = "java/util/ArrayList"))
    emit(c, LDup)
    lowerSliceAsObjs(c, vals[0])
    emit(
      c,
      LInvokestatic(
        owner = "java/util/Arrays",
        name = "asList",
        params = [objectArrayJvm()],
        ret = JRef(className = "java/util/List")
      )
    )
    emit(
      c,
      LInvokespecial(
        owner = "java/util/ArrayList",
        name = "<init>",
        params = [JRef(className = "java/util/Collection")],
        ret = JVoid
      )
    )
    return true
  }
  if m == "append" and vals.count == 2 {
    val a = allocTemp(c, arr)
    val r = allocTemp(c, arr)
    lowerSliceOperand(c, vals[0])
    emitStore(c, a, arr)
    emitLoad(c, a, arr)
    emitLoad(c, a, arr)
    emit(c, LArraylength)
    emit(c, LIconst(v = 1))
    emit(c, LIadd)
    emit(c, LInvokestatic(owner = "java/util/Arrays", name = "copyOf", params = [arr, JInt], ret = arr))
    emitStore(c, r, arr)
    emitLoad(c, r, arr)
    emitLoad(c, a, arr)
    emit(c, LArraylength)
    match pel {
      case Some(p) -> {
        lowerArrayElem(c, vals[1])
        emit(c, arrayStoreInsn(p))
      }
      case None -> {
        lowerBoxed(c, vals[1])
        emit(c, LAastore)
      }
    }
    emitLoad(c, r, arr)
    return true
  }
  if m == "concat" and vals.count == 2 {
    val a = allocTemp(c, arr)
    val b = allocTemp(c, arr)
    val r = allocTemp(c, arr)
    lowerSliceOperand(c, vals[0])
    emitStore(c, a, arr)
    lowerSliceOperand(c, vals[1])
    emitStore(c, b, arr)
    emitLoad(c, a, arr)
    emitLoad(c, a, arr)
    emit(c, LArraylength)
    emitLoad(c, b, arr)
    emit(c, LArraylength)
    emit(c, LIadd)
    emit(c, LInvokestatic(owner = "java/util/Arrays", name = "copyOf", params = [arr, JInt], ret = arr))
    emitStore(c, r, arr)
    emitLoad(c, b, arr)
    emit(c, LIconst(v = 0))
    emitLoad(c, r, arr)
    emitLoad(c, a, arr)
    emit(c, LArraylength)
    emitLoad(c, b, arr)
    emit(c, LArraylength)
    emit(
      c,
      LInvokestatic(
        owner = "java/lang/System",
        name = "arraycopy",
        params = [objectJvm(), JInt, objectJvm(), JInt, JInt],
        ret = JVoid
      )
    )
    emitLoad(c, r, arr)
    return true
  }
  if m == "slice" and vals.count == 3 {
    // `slice(start, end)` checks `0 <= start <= end <= length` and panics with the language's message; the operands
    // go to temps first, so the checks and the copy read them on an empty stack as the AST lowering does.
    val r = allocTemp(c, arr)
    val st = allocTemp(c, JInt)
    val en = allocTemp(c, JInt)
    lowerSliceOperand(c, vals[0])
    emitStore(c, r, arr)
    lowerExpr(c, vals[1])
    emitStore(c, st, JInt)
    lowerExpr(c, vals[2])
    emitStore(c, en, JInt)
    val bad = freshLabel(c)
    val ok = freshLabel(c)
    emitLoad(c, st, JInt)
    emit(c, LIflt(label = bad))
    emitLoad(c, en, JInt)
    emitLoad(c, st, JInt)
    emit(c, LIfIcmplt(label = bad))
    emitLoad(c, en, JInt)
    emitLoad(c, r, arr)
    emit(c, LArraylength)
    emit(c, LIfIcmpgt(label = bad))
    emit(c, LGoto(label = ok))
    emit(c, LLabel(name = bad))
    emitPanicMessage(c, "slice(start, end) requires 0 <= start <= end <= length")
    emit(c, LLabel(name = ok))
    emitLoad(c, r, arr)
    emitLoad(c, st, JInt)
    emitLoad(c, en, JInt)
    emit(c, LInvokestatic(owner = "java/util/Arrays", name = "copyOfRange", params = [arr, JInt, JInt], ret = arr))
    return true
  }
  false
}

/// Whether `t` is a type an `array[N, T]` may be indexed by: `Int`, or `Long`, `Byte`, `UInt`, `ULong` (docs/01 section 2.8).
func isArrayIndexTy(t: in Ty): Bool {
  match t {
    case TPrim(k) -> match k {
      case TPInt -> true
      case TPLong -> true
      case TPByte -> true
      case TPUInt -> true
      case TPULong -> true
      case _ -> false
    }
    case _ -> false
  }
}

/// The array type with its length parameter read as the value of the per-value class being lowered (`array[N, Int]` in `Ring__V3` is
/// `array[3, Int]`), and its rows' too; any other type as it is.
func withBoundLength(c: in LCtx, t: in Ty): Ty {
  match t {
    case TArray(len, el) -> {
      val bound = match len {
        case ALParam(_, _) -> if c.env.valueBinding.count >= 1 {
          ALKnown(n = c.env.valueBinding[0])
        } else {
          len
        }
        case _ -> len
      }
      TArray(len = bound, element = withBoundLength(c, el))
    }
    case _ -> t
  }
}

/// The index of an access to an `array[n, T]` that is not an `Int`: it is range checked as a `Long` against `0 ..< n` and then narrowed
/// to the `int` the JVM indexes by (a `Long` that wrapped when narrowed first would read another element).  The panic has the message
/// of the `Int` check, with the index as the host prints it (a `ULong` unsigned).
func lowerWideArrayIndex(c: in LCtx, arrTy0: in Ty, idx: in TExpr): Unit {
  val arrTy = withBoundLength(c, arrTy0)
  val n = match arrTy {
    case TArray(len, _) -> match len {
      case ALKnown(k) -> k
      case _ -> {
        fail(c, "an index of an array whose length is not known")
        return
      }
    }
    case _ -> {
      fail(c, "an index of " + showTy(c.env, arrTy))
      return
    }
  }
  val kind = match idx.ty {
    case TPrim(k) -> k
    case _ -> {
      fail(c, "an array index of type " + showTy(c.env, idx.ty))
      return
    }
  }
  lowerExpr(c, idx)
  match kind {
    case TPLong -> ()
    case TPULong -> ()
    case TPUInt -> emit(
      c,
      LInvokestatic(owner = "java/lang/Integer", name = "toUnsignedLong", params = [JInt], ret = JLong)
    )
    case TPByte -> {
      maskUnsignedByte(c)
      emit(c, LI2l)
    }
    case _ -> {
      fail(c, "an array index of type " + showTy(c.env, idx.ty))
      return
    }
  }
  val t = allocTemp(c, JLong)
  emitStore(c, t, JLong)
  val bad = freshLabel(c)
  val ok = freshLabel(c)
  emitLoad(c, t, JLong)
  emit(c, LLconst(v = 0i64))
  emit(c, LLcmp)
  emit(c, LIflt(label = bad))
  emitLoad(c, t, JLong)
  emit(c, LLconst(v = n.toLong()))
  emit(c, LLcmp)
  emit(c, LIflt(label = ok))
  emit(c, LLabel(name = bad))
  emit(c, LPushString(s = "index "))
  emitLoad(c, t, JLong)
  match kind {
    case TPULong -> emit(
      c,
      LInvokestatic(
        owner = "java/lang/Long",
        name = "toUnsignedString",
        params = [JLong],
        ret = stringJvm()
      )
    )
    case _ -> emit(c, LInvokestatic(owner = "java/lang/String", name = "valueOf", params = [JLong], ret = stringJvm()))
  }
  concatStrings(c)
  emit(c, LPushString(s = " out of range for array[" + toString(n) + "]"))
  concatStrings(c)
  val msg = allocTemp(c, stringJvm())
  emitStore(c, msg, stringJvm())
  emit(c, LNew(className = "java/lang/RuntimeException"))
  emit(c, LDup)
  emitLoad(c, msg, stringJvm())
  emit(c, LInvokespecial(owner = "java/lang/RuntimeException", name = "<init>", params = [stringJvm()], ret = JVoid))
  emit(c, LAthrow)
  emit(c, LLabel(name = ok))
  emitLoad(c, t, JLong)
  emit(c, LL2i)
}

/// The `Int` index of an access to an `array[n, T]`, checked against `0 ..< n`: a panic with the message the AST lowering's
/// elaborated check has (`index 3 out of range for array[3]`).  A literal inside the range needs no check; the array operand is
/// already on the stack, which the branches leave as it is.
func lowerArrayIndex(c: in LCtx, arrTy0: in Ty, idx: in TExpr): Unit {
  if not isIntTy(idx.ty) {
    lowerWideArrayIndex(c, arrTy0, idx)
    return
  }
  val arrTy = withBoundLength(c, arrTy0)
  val n = match arrTy {
    case TArray(len, _) -> match len {
      case ALKnown(k) -> k
      case _ -> {
        fail(c, "an index of an array whose length is not known")
        return
      }
    }
    case _ -> {
      fail(c, "an index of " + showTy(c.env, arrTy))
      return
    }
  }
  match idx.kind {
    case XLit(TLInt(v)) -> if v >= 0i64 and v < n.toLong() { lowerExpr(c, idx); return }
    case _ -> ()
  }
  lowerExpr(c, idx)
  val t = allocTemp(c, JInt)
  emitStore(c, t, JInt)
  val bad = freshLabel(c)
  val ok = freshLabel(c)
  emitLoad(c, t, JInt)
  emit(c, LIflt(label = bad))
  emitLoad(c, t, JInt)
  emit(c, LIconst(v = n))
  emit(c, LIfIcmplt(label = ok))
  emit(c, LLabel(name = bad))
  emit(c, LPushString(s = "index "))
  emitLoad(c, t, JInt)
  emit(c, LInvokestatic(owner = "java/lang/String", name = "valueOf", params = [JInt], ret = stringJvm()))
  concatStrings(c)
  emit(c, LPushString(s = " out of range for array[" + toString(n) + "]"))
  concatStrings(c)
  val msg = allocTemp(c, stringJvm())
  emitStore(c, msg, stringJvm())
  emit(c, LNew(className = "java/lang/RuntimeException"))
  emit(c, LDup)
  emitLoad(c, msg, stringJvm())
  emit(c, LInvokespecial(owner = "java/lang/RuntimeException", name = "<init>", params = [stringJvm()], ret = JVoid))
  emit(c, LAthrow)
  emit(c, LLabel(name = ok))
  emitLoad(c, t, JInt)
}

/// A host array `el[]` on the stack as the slice of type `sliceTy` the TIR lowering represents it as (D991): a slice of a scalar is the
/// same primitive array (D1521, D1524), copied (a slice is never aliased by a host that keeps its array); any other slice is an `Object[]`.
/// A primitive array is copied into an `Object[]` of boxed elements; a reference array already is an `Object[]` (JVM arrays are
/// covariant), so it stays as it is, as the AST lowering has it.
func emitBoxHostArray(c: in LCtx, el: in JvmType, sliceTy: in Ty): Unit {
  match slicePrimElem(sliceTy) {
    case Some(p) -> if typeDescriptor(p) == typeDescriptor(el) {
      emitCopyPrimArray(c, el)
      return
    } else if isObjectJvm(el) {
      // The `Object[]` a host method with a generic result returns (`Arrays.copyOf(T[], int)`) holds boxed elements: unboxed into the array.
      emitBoxedSliceAs(c, sliceTy)
      return
    } else {
      fail(c, "a host array of " + typeDescriptor(el) + " converted to " + showTy(c.env, sliceTy))
      return
    }
    case None -> ()
  }
  emitBoxHostArrayObjs(c, el)
}

/// A copy of the primitive array `el[]` on the stack: a bulk `Arrays.copyOf`, not an element loop.
func emitCopyPrimArray(c: in LCtx, el: in JvmType): Unit {
  val bt = JArray(elem = el)
  val t = allocTemp(c, bt)
  emitStore(c, t, bt)
  emitLoad(c, t, bt)
  emitLoad(c, t, bt)
  emit(c, LArraylength)
  emit(c, LInvokestatic(owner = "java/util/Arrays", name = "copyOf", params = [bt, JInt], ret = bt))
}

/// A host array `el[]` on the stack as an `Object[]` of boxed elements, element by element (the loop `emitBoxHostArray` is for every
/// element type but `Byte`).
func emitBoxHostArrayObjs(c: in LCtx, el: in JvmType): Unit {
  val bx = match boxOf(el) { case Some(b) -> b; case None -> return }
  val srcTy = JArray(elem = el)
  val arr = objectArrayJvm()
  val src = allocTemp(c, srcTy)
  val dst = allocTemp(c, arr)
  val idx = allocTemp(c, JInt)
  val head = freshLabel(c)
  val done = freshLabel(c)
  emitStore(c, src, srcTy)
  emitLoad(c, src, srcTy)
  emit(c, LArraylength)
  emit(c, LAnewarray(className = "java/lang/Object"))
  emitStore(c, dst, arr)
  emit(c, LIconst(v = 0))
  emitStore(c, idx, JInt)
  emit(c, LLabel(name = head))
  emitLoad(c, idx, JInt)
  emitLoad(c, src, srcTy)
  emit(c, LArraylength)
  emit(c, LIfIcmpge(label = done))
  emitLoad(c, dst, arr)
  emitLoad(c, idx, JInt)
  emitLoad(c, src, srcTy)
  emitLoad(c, idx, JInt)
  emit(c, arrayLoadInsn(el))
  emit(c, bx)
  emit(c, LAastore)
  emitLoad(c, idx, JInt)
  emit(c, LIconst(v = 1))
  emit(c, LIadd)
  emitStore(c, idx, JInt)
  emit(c, LGoto(label = head))
  emit(c, LLabel(name = done))
  emitLoad(c, dst, arr)
}

/// A slice (an `Object[]`) on the stack as the host array `el[]` a host method takes: a copy, so a host that writes into the
/// array does not change the slice (the AST lowering's marshalling copies too).  An `Object[]` parameter takes the slice as it is.
/// A reference element that is a class other than `Object` (the element of a host `Callback[]`).
func isClassElem(el: in JvmType): Bool {
  match el {
    case JRef(cls) -> cls != "java/lang/Object"
    case _ -> false
  }
}

func emitUnboxHostArray(c: in LCtx, el: in JvmType): Unit {
  val ub = unboxOf(el)
  var refCls = ""
  match el {
    case JRef(cls) -> {
      if cls == "java/lang/Object" {
        return
      }
      refCls = cls
    }
    case _ -> if not isSome(ub) { fail(c, "a host array of " + typeDescriptor(el)); return }
  }
  val dstTy = JArray(elem = el)
  val arr = objectArrayJvm()
  val src = allocTemp(c, arr)
  val dst = allocTemp(c, dstTy)
  val idx = allocTemp(c, JInt)
  val head = freshLabel(c)
  val done = freshLabel(c)
  emitStore(c, src, arr)
  emitLoad(c, src, arr)
  emit(c, LArraylength)
  if refCls == "" {
    emitNewPrimArray(c, el)
  } else {
    emit(c, LAnewarray(className = refCls))
  }
  emitStore(c, dst, dstTy)
  emit(c, LIconst(v = 0))
  emitStore(c, idx, JInt)
  emit(c, LLabel(name = head))
  emitLoad(c, idx, JInt)
  emitLoad(c, src, arr)
  emit(c, LArraylength)
  emit(c, LIfIcmpge(label = done))
  emitLoad(c, dst, dstTy)
  emitLoad(c, idx, JInt)
  emitLoad(c, src, arr)
  emitLoad(c, idx, JInt)
  emit(c, LAaload)
  match ub {
    case Some((cls, ubi)) -> {
      emit(c, LCheckcast(className = cls))
      emit(c, ubi)
    }
    case None -> emit(c, LCheckcast(className = refCls))
  }
  emit(c, arrayStoreInsn(el))
  emitLoad(c, idx, JInt)
  emit(c, LIconst(v = 1))
  emit(c, LIadd)
  emitStore(c, idx, JInt)
  emit(c, LGoto(label = head))
  emit(c, LLabel(name = done))
  emitLoad(c, dst, dstTy)
}

/// The JVM element type of the host's array `T[]` (the array name applied to `T`, D472): a scalar as the primitive array, a
/// `String` or a host class as the reference array.  `None` for an array of arrays or of a type with no host form.
func hostArrayElemJvm(t: in Ty): Option[JvmType] {
  match t {
    case TExtern(h) -> if h.name == hostArrayName() and h.args.count == 1 {
      match h.args[0] {
        case TPrim(k) -> match k {
          case TPUnit -> None
          case TPUInt -> None
          case TPULong -> None
          case TPNat -> None
          case _ -> jvmTypeOfTy(h.args[0])
        }
        case TExtern(el) -> if el.name == hostArrayName() {
          None
        } else if el.name == "java.lang.Float" {
          // The signature names the JVM's `float[]` by the host class `java.lang.Float` (`Tir.Build.hostArrayAccepts`).
          Some(value = JFloat)
        } else if isHostStringClass(el.name) {
          Some(value = stringJvm())
        } else {
          Some(value = JRef(className = hostClassOf(el.name)))
        }
        case _ -> None
      }
    } else {
      None
    }
    case _ -> None
  }
}

func isHostStringClass(name: in String): Bool {
  name == "java.lang.String" or name == "System.String"
}

/// `recv[idx]`: a `String`'s character, or a `List`'s element as an `Object` (the erasure pass wraps the read).
func lowerIndex(c: in LCtx, e: in TExpr, recv: in TExpr, idx: in TExpr, how: in IndexKind): Unit {
  match how {
    case IkString -> {
      lowerExpr(c, recv)
      lowerExpr(c, idx)
      // The static helper rejects a surrogate unit: a surrogate half is not a `Char` (D-progress-1006).
      markHelper(c, "__lyricCharAt")
      emit(
        c,
        LInvokestatic(owner = dottedToPath(c.env.pkg), name = "__lyricCharAt", params = [stringJvm(), JInt], ret = JChar)
      )
    }
    case IkBuffer -> lowerBufferIndex(c, e, recv, idx)
    case IkList -> match listElemOf(recv.ty) {
      case None -> fail(c, "an index of " + showTy(c.env, recv.ty))
      case Some(_) -> {
        lowerExpr(c, recv)
        lowerExpr(c, idx)
        val ps: List[JvmType] = newList()
        ps.add(JInt)
        // The element is left as the `Object` it is: the erasure pass wraps the read in `CvUnerase`, which casts it.
        listCall(c, "get", ps, objectJvm())
      }
    }
    case IkArray -> match primArrayElemOf(recv.ty) {
      case Some(el) -> {
        if not isArrayIndexTy(idx.ty) {
          fail(c, "an array index of type " + showTy(c.env, idx.ty))
          return
        }
        lowerExpr(c, recv)
        lowerArrayIndex(c, recv.ty, idx)
        emit(c, arrayLoadInsn(el))
        match el {
          case JByte -> maskUnsignedByte(c)
          case _ -> ()
        }
      }
      case None -> match listElemOf(recv.ty) {
        case None -> fail(c, "an index of " + showTy(c.env, recv.ty))
        case Some(_) -> {
          if not isArrayIndexTy(idx.ty) {
            fail(c, "an array index of type " + showTy(c.env, idx.ty))
            return
          }
          lowerExpr(c, recv)
          lowerArrayIndex(c, recv.ty, idx)
          listCall(c, "get", [JInt], objectJvm())
          // Unlike a `List` read, the builder does not wrap an array read in `CvUnerase`: the element is cast here.
          match jvmTyOf(c.env, e.ty) {
            case Some(jt) -> emitUnerase(c, jt)
            case None -> fail(c, "an element of type " + showTy(c.env, e.ty))
          }
        }
      }
    }
    case IkSlice -> match recv.ty {
      case TSlice(el) -> {
        lowerSliceOperand(c, recv)
        lowerExpr(c, idx)
        match slicePrimElemOf(el) {
          case Some(p) -> {
            // A primitive array's element is already the primitive (D1521, D1524): the canonical form of a `Byte` is the unsigned value in an `int`.
            emit(c, arrayLoadInsn(p))
            match p {
              case JByte -> maskUnsignedByte(c)
              case _ -> ()
            }
          }
          // The element is left as the `Object` it is: the erasure pass wraps the read in `CvUnerase`, which casts it.
          case None -> emit(c, LAaload)
        }
      }
      case _ -> fail(c, "an index of " + showTy(c.env, recv.ty))
    }
    case IkMap -> if isMapTy(recv.ty) {
      lowerExpr(c, recv)
      lowerBoxed(c, idx)
      mapCall(c, "get", objectParams(1), objectJvm())
    } else {
      fail(c, "an index of " + showTy(c.env, recv.ty))
    }
    case _ -> fail(c, "an index of this kind")
  }
}

/// The slot a `for` loop's element is stored in: the loop variable's own for a plain binding, a temporary for a wildcard or a pattern
/// that destructures the element (`for (a, b) in pairs`), which `loopBindPattern` then binds.
func loopDeclSlot(c: in LCtx, pat: in TPat, jt: in JvmType): Int {
  match pat.kind {
    case TpBind(decl, inner) -> match inner { case None -> allocSlot(c, decl.id, jt); case Some(_) -> allocTemp(c, jt) }
    case _ -> allocTemp(c, jt)
  }
}

/// Binds the names of a destructuring loop pattern from the element in `slot`: the pattern is irrefutable (the checker accepts only
/// those), so its mismatch label leads to a trap, as a destructuring `val`'s does.
func loopBindPattern(c: in LCtx, pat: in TPat, slot: in Int, jt: in JvmType): Unit {
  match pat.kind {
    case TpWild -> ()
    case TpBind(_, inner) -> match inner { case None -> (); case Some(_) -> bindLoopPattern(c, pat, slot, jt) }
    case _ -> bindLoopPattern(c, pat, slot, jt)
  }
}

func bindLoopPattern(c: in LCtx, pat: in TPat, slot: in Int, jt: in JvmType): Unit {
  val failL = freshLabel(c)
  val okL = freshLabel(c)
  lowerPatTest(c, pat, slot, jt, failL)
  emit(c, LGoto(label = okL))
  emit(c, LLabel(name = failL))
  emitUnreachable(c)
  emit(c, LLabel(name = okL))
}

/// `for x in list { body }` over a `List`: by index, reading the size at each step, each element unerased to the loop
/// variable's type.
func lowerForList(c: in LCtx, label: in Option[String], pat: in TPat, iter: in TExpr, elem: in Ty, body: in TExpr): Unit {
  val jt = match jvmTyOf(c.env, elem) {
    case Some(t) -> t
    case None -> {
      fail(c, "a for loop over elements of type " + showTy(c.env, elem))
      return
    }
  }
  val declSlot = loopDeclSlot(c, pat, jt)
  val listSlot = allocTemp(c, listJvm())
  val idx = allocTemp(c, JInt)
  lowerExpr(c, iter)
  emitStore(c, listSlot, listJvm())
  emit(c, LIconst(v = 0))
  emitStore(c, idx, JInt)
  val head = freshLabel(c)
  val step = freshLabel(c)
  val done = freshLabel(c)
  c.loops.add(LoopLabels(label = label, breakLabel = done, continueLabel = step, finDepth = c.fins.count))
  emit(c, LLabel(name = head))
  emitLoad(c, idx, JInt)
  emitLoad(c, listSlot, listJvm())
  listCall(c, "size", newList(), JInt)
  emit(c, LIfIcmpge(label = done))
  emitLoad(c, listSlot, listJvm())
  emitLoad(c, idx, JInt)
  val ps: List[JvmType] = newList()
  ps.add(JInt)
  listCall(c, "get", ps, objectJvm())
  emitUnerase(c, jt)
  emitStore(c, declSlot, jt)
  loopBindPattern(c, pat, declSlot, jt)
  lowerExpr(c, body)
  popValue(c, body.ty)
  emit(c, LLabel(name = step))
  emitLoad(c, idx, JInt)
  emit(c, LIconst(v = 1))
  emit(c, LIadd)
  emitStore(c, idx, JInt)
  jumpTo(c, head)
  emit(c, LLabel(name = done))
  c.loops.removeAt(c.loops.count - 1)
}

/// The element type of a host collection a `for` loop iterates with its `Iterator`: a `Set[T]` (`HashSet`), the key view of a
/// `Map[K, V]` (`java.util.Set`, K, or a `ConcurrentHashMap`'s `KeySetView`), its value view (`java.util.Collection`, V) and a host
/// `java.util.List`.
func iterableElemOf(t: in Ty): Option[Ty] {
  match t {
    case TExtern(h) -> {
      val cls = hostClassOf(h.name)
      if cls == "java/util/HashSet" and h.args.count == 1 {
        Some(value = h.args[0])
      } else if cls == "java/util/Set" and h.args.count == 2 {
        Some(value = h.args[0])
      } else if cls == "java/util/List" and h.args.count == 1 {
        Some(value = h.args[0])
      } else if cls == "java/util/concurrent/ConcurrentHashMap$KeySetView" and h.args.count == 2 {
        Some(value = h.args[0])
      } else if cls == "java/util/Collection" and h.args.count == 2 {
        Some(value = h.args[1])
      } else if cls == "java/lang/Iterable" and h.args.count == 1 {
        Some(value = h.args[0])
      } else {
        None
      }
    }
    case _ -> None
  }
}

/// `iterableElemOf`, and for a host class the checker accepted as the iterable of a `for` (a raw `ArrayList`, a `Path`, a `List` or a
/// `Collection` whose element type the loop's pattern binds, D1303) the type the loop's pattern binds: the checker walked the class's
/// `Iterable` signature to give the pattern its type, so the loop is the `Iterator` protocol with that element.
func iterableElemOfLoop(t: in Ty, pat: in TPat): Option[Ty] {
  match iterableElemOf(t) {
    case Some(e) -> Some(value = e)
    case None -> match t { case TExtern(_) -> Some(value = pat.ty); case _ -> None }
  }
}

/// Whether `t` is a host `java.lang.Iterable`: a user type may implement it, and its iterator may be `AutoCloseable` (D143).
func isHostIterable(t: in Ty): Bool {
  match t {
    case TExtern(h) -> hostClassOf(h.name) == "java/lang/Iterable"
    case _ -> false
  }
}

/// `for x in set { body }` over a host collection: its `Iterator`, each element unerased to the loop variable's type.
/// Whether `iter` is the direct call of an async generator of the unit: what a `for` over a generator iterates (D1038).
func isGeneratorCall(c: in LCtx, iter: in TExpr): Bool {
  match iter.kind {
    case XCall(Direct(sym, typeArgs), _) -> typeArgs.count == 0 and c.env.generators.containsKey(sym.id)
    case _ -> false
  }
}

/// `for x in gen(args) { body }` over the call of an async generator (D1038): the call is the generator's static factory, which
/// answers an `Iterable`; the loop is the `Iterator` protocol of `lowerForIterable`, and every way out of it (exhaustion,
/// `break`, `return`, a jump to an outer loop, an exception) closes the iterator, which unwinds a producer suspended at a `yield`.
func lowerForGenerator(c: in LCtx, label: in Option[String], pat: in TPat, iter: in TExpr, body: in TExpr): Unit {
  val jt = match jvmTyOf(c.env, iter.ty) {
    case Some(t) -> t
    case None -> {
      fail(c, "a for loop over a generator of " + showTy(c.env, iter.ty))
      return
    }
  }
  val declSlot = loopDeclSlot(c, pat, jt)
  val (sym, args) = match iter.kind {
    case XCall(Direct(s, _), a) -> (s, a)
    case _ -> {
      fail(c, "a malformed generator loop")
      return
    }
  }
  val cl = match calleeFor(c, sym, args.count) {
    case Some(cl) -> cl
    case None -> match generatorInstanceCallee(c, sym) {
      case Some(cl) -> cl
      case None -> {
        fail(c, "a generator the code generator does not know")
        return
      }
    }
  }
  if cl.isInstance or cl.params.count != args.count {
    fail(c, "a generator call with defaulted or omitted arguments")
    return
  }
  var ai = 0
  for a in args {
    match a {
      case TArgIn(v) -> {
        lowerExpr(c, v)
        match exprJvmTy(c, v) {
          case Some(vt) -> adaptTo(c, vt, cl.params[ai], "an argument")
          case None -> fail(c, "an argument of type " + showTy(c.env, v.ty))
        }
      }
      case _ -> fail(c, "an out or inout argument of a generator")
    }
    ai = ai + 1
  }
  emit(c, LInvokestatic(owner = cl.owner, name = cl.name, params = cl.params, ret = cl.ret))
  val itTy = JRef(className = "java/util/Iterator")
  val itSlot = allocTemp(c, itTy)
  emit(
    c,
    LInvokeinterface(owner = "java/lang/Iterable", name = "iterator", params = newList(), ret = itTy, argCount = 1)
  )
  emitStore(c, itSlot, itTy)
  // The region closes the iterator when it ends; `break` and `continue` of this loop do not leave it, so they are recorded after.
  beginIterFin(c, itSlot)
  val head = freshLabel(c)
  val done = freshLabel(c)
  c.loops.add(LoopLabels(label = label, breakLabel = done, continueLabel = head, finDepth = c.fins.count))
  emit(c, LLabel(name = head))
  emitLoad(c, itSlot, itTy)
  emit(
    c,
    LInvokeinterface(owner = "java/util/Iterator", name = "hasNext", params = newList(), ret = JBoolean, argCount = 1)
  )
  emit(c, LIfeq(label = done))
  emitLoad(c, itSlot, itTy)
  emit(
    c,
    LInvokeinterface(owner = "java/util/Iterator", name = "next", params = newList(), ret = objectJvm(), argCount = 1)
  )
  emitUnerase(c, jt)
  emitStore(c, declSlot, jt)
  loopBindPattern(c, pat, declSlot, jt)
  lowerExpr(c, body)
  popValue(c, body.ty)
  jumpTo(c, head)
  emit(c, LLabel(name = done))
  c.loops.removeAt(c.loops.count - 1)
  endFin(c, None)
}

func lowerForIterable(
  c: in LCtx, label: in Option[String], pat: in TPat, iter: in TExpr, elem: in Ty, body: in TExpr
): Unit {
  val jt = match jvmTyOf(c.env, elem) {
    case Some(t) -> t
    case None -> {
      fail(c, "a for loop over elements of type " + showTy(c.env, elem))
      return
    }
  }
  val declSlot = loopDeclSlot(c, pat, jt)
  val itTy = JRef(className = "java/util/Iterator")
  val itSlot = allocTemp(c, itTy)
  lowerExpr(c, iter)
  emit(
    c,
    LInvokeinterface(owner = "java/lang/Iterable", name = "iterator", params = newList(), ret = itTy, argCount = 1)
  )
  emitStore(c, itSlot, itTy)
  // The iterator of a host `Iterable` a user type implements may be `AutoCloseable`: the loop closes it on every way out (D143).
  val closes = isHostIterable(iter.ty)
  if closes {
    beginIterFin(c, itSlot)
  }
  val head = freshLabel(c)
  val done = freshLabel(c)
  c.loops.add(LoopLabels(label = label, breakLabel = done, continueLabel = head, finDepth = c.fins.count))
  emit(c, LLabel(name = head))
  emitLoad(c, itSlot, itTy)
  emit(
    c,
    LInvokeinterface(owner = "java/util/Iterator", name = "hasNext", params = newList(), ret = JBoolean, argCount = 1)
  )
  emit(c, LIfeq(label = done))
  emitLoad(c, itSlot, itTy)
  emit(
    c,
    LInvokeinterface(owner = "java/util/Iterator", name = "next", params = newList(), ret = objectJvm(), argCount = 1)
  )
  emitUnerase(c, jt)
  emitStore(c, declSlot, jt)
  loopBindPattern(c, pat, declSlot, jt)
  lowerExpr(c, body)
  popValue(c, body.ty)
  jumpTo(c, head)
  emit(c, LLabel(name = done))
  c.loops.removeAt(c.loops.count - 1)
  if closes {
    endFin(c, None)
  }
}

/// `new T[n]` for a primitive element type `el` (the length on the stack).
func emitNewPrimArray(c: in LCtx, el: in JvmType): Unit {
  match el {
    case JBoolean -> emit(c, LNewarray(typeCode = 4))
    case JChar -> emit(c, LNewarray(typeCode = 5))
    case JFloat -> emit(c, LNewarray(typeCode = 6))
    case JDouble -> emit(c, LNewarray(typeCode = 7))
    case JByte -> emit(c, LNewarray(typeCode = 8))
    case JShort -> emit(c, LNewarray(typeCode = 9))
    case JInt -> emit(c, LNewarray(typeCode = 10))
    case JLong -> emit(c, LNewarray(typeCode = 11))
    case _ -> fail(c, "an array of a type with no primitive array form")
  }
}

/// The value of `x` where an array element of JVM type `el` is wanted: a value the erasure pass marked `CvErase` (an element
/// written into an erased slot) is lowered as it is, the typed array holds it unboxed.
func lowerArrayElem(c: in LCtx, x: in TExpr): Unit {
  match x.kind {
    case XConvert(CvErase, inner) -> lowerExpr(c, inner)
    case _ -> lowerExpr(c, x)
  }
}

/// An array literal of a primitive element: `new T[n]`, each element stored at its index.
func lowerArrayLit(c: in LCtx, el: in JvmType, elems: in List[TExpr]): Unit {
  emit(c, LIconst(v = elems.count))
  emitNewPrimArray(c, el)
  var i = 0
  for x in elems {
    emit(c, LDup)
    emit(c, LIconst(v = i))
    lowerArrayElem(c, x)
    emit(c, arrayStoreInsn(el))
    i = i + 1
  }
}

/// `XArrayCopy`: a fresh array with the elements of `inner` (a primitive has no identity, so one `Arrays.copyOf` is the whole
/// value copy, as the AST lowering has it).
func lowerArrayCopy(c: in LCtx, inner: in TExpr): Unit {
  lowerExpr(c, inner)
  emitArrayCopyOnStack(c, inner.ty)
}

/// The list on the stack replaced by a fresh list of copies of its elements, each of type `elemTy`: an array is copied as
/// `emitArrayCopyOnStack` copies it (D179: a row is a value), a buffer handle is shared as `emitBufferShare` does, so the storage of
/// each is copied when either holder writes (D226).
func emitListCopyEach(c: in LCtx, elemTy: in Ty): Unit {
  val elemJvm = match jvmTyOf(c.env, elemTy) {
    case Some(j) -> j
    case None -> {
      fail(c, "a copy of an array of " + showTy(c.env, elemTy))
      return
    }
  }
  val listTy = JRef(className = "java/util/ArrayList")
  val src = allocTemp(c, listTy)
  val dst = allocTemp(c, listTy)
  val idx = allocTemp(c, JInt)
  emitStore(c, src, listTy)
  emit(c, LNew(className = "java/util/ArrayList"))
  emit(c, LDup)
  emitLoad(c, src, listTy)
  listCall(c, "size", newList(), JInt)
  emit(c, LInvokespecial(owner = "java/util/ArrayList", name = "<init>", params = [JInt], ret = JVoid))
  emitStore(c, dst, listTy)
  emit(c, LIconst(v = 0))
  emitStore(c, idx, JInt)
  val top = freshLabel(c)
  val done = freshLabel(c)
  emit(c, LLabel(name = top))
  emitLoad(c, idx, JInt)
  emitLoad(c, src, listTy)
  listCall(c, "size", newList(), JInt)
  emit(c, LIfIcmpge(label = done))
  emitLoad(c, dst, listTy)
  emitLoad(c, src, listTy)
  emitLoad(c, idx, JInt)
  listCall(c, "get", [JInt], objectJvm())
  emitUnerase(c, elemJvm)
  if isBufferTy(elemTy) {
    emitBufferShare(c, elemTy)
  } else {
    emitArrayCopyOnStack(c, elemTy)
  }
  listCall(c, "add", [objectJvm()], JBoolean)
  emit(c, LPop)
  emitLoad(c, idx, JInt)
  emit(c, LIconst(v = 1))
  emit(c, LIadd)
  emitStore(c, idx, JInt)
  emit(c, LGoto(label = top))
  emit(c, LLabel(name = done))
  emitLoad(c, dst, listTy)
}

/// The array of type `t` on the stack replaced by a fresh copy of it: a primitive array has no identity, so one `Arrays.copyOf` is the
/// whole value copy; an array held as a list is copied shallowly, as native does (`lyric_list_copy`), and a nested array would need its
/// elements copied in turn, which stays on the AST path.
func emitArrayCopyOnStack(c: in LCtx, t: in Ty): Unit {
  if isBufferTy(t) {
    emitBufferShare(c, t)
    return
  }
  // An array of buffers must share each buffer in turn (D226), which stays on the AST path.
  match t {
    case TArray(_, el) -> if isBufferTy(el) { emitListCopyEach(c, el); return }
    case _ -> ()
  }
  match primArrayElemOf(t) {
    case None -> match t {
      // An array of arrays is copied row by row (D179: a row is a value), each row as an array of its own type is.
      case TArray(_, TArray(rowLen, rowEl)) -> emitListCopyEach(c, TArray(len = rowLen, element = rowEl))
      case TArray(_, _) -> {
        val listTy = JRef(className = "java/util/ArrayList")
        val src = allocTemp(c, listTy)
        emitStore(c, src, listTy)
        emit(c, LNew(className = "java/util/ArrayList"))
        emit(c, LDup)
        emitLoad(c, src, listTy)
        emit(
          c,
          LInvokespecial(
            owner = "java/util/ArrayList",
            name = "<init>",
            params = [JRef(className = "java/util/Collection")],
            ret = JVoid
          )
        )
      }
      case _ -> fail(c, "a copy of " + showTy(c.env, t))
    }
    case Some(el) -> {
      val arr = JArray(elem = el)
      emit(c, LDup)
      emit(c, LArraylength)
      emit(c, LInvokestatic(owner = "java/util/Arrays", name = "copyOf", params = [arr, JInt], ret = arr))
    }
  }
}

/// A buffer is held as a handle (docs/67 section 4.4, D185): an `ArrayList` whose first slot is the storage (an `ArrayList` of the
/// boxed elements) and whose second slot, present when the storage may be shared with another handle, is a copy of the first.  A copy
/// of a buffer is a fresh handle over the same storage with both handles marked (O(1)); a write meets a marked handle by replacing its
/// storage with a private copy and clearing the mark.  The mark is never cleared on the handle a copy was taken from, so the last holder
/// of shared storage copies once more than it needs to.  This is `Lyric.ContractElaborator`'s handle (`shareHandle`,
/// `ensureUniqueStmt`), which the AST lowering runs as rewritten source.
func bufferElemJvm(c: in LCtx, t: in Ty): Option[JvmType] {
  match bufferElemOf(t) {
    case Some(el) -> {
      match el {
        // A buffer of arrays copies its nested arrays when its storage is made private (`emitBufferUnique`, D226).
        case TArray(_, _) -> jvmTyOf(c.env, el)
        case TNamed(_, _) -> jvmTyOf(c.env, el)
        case _ -> jvmTyOf(c.env, el)
      }
    }
    case None -> None
  }
}

/// The primitive array a buffer of type `t` keeps its elements in, as an `array[N, T]` of the same element does (D1523): `int[]` for `Int` and
/// `UInt`, `long[]` for `Long` and `ULong`, `double[]`, `float[]`, `boolean[]`, `char[]` and `byte[]`.  `None` for any other element, which an
/// `ArrayList` of boxed elements holds.
func bufferPrimElem(t: in Ty): Option[JvmType] {
  match bufferElemOf(t) {
    case Some(el) -> match el {
      case TPrim(k) -> match k {
        case TPUnit -> None
        case TPString -> None
        case _ -> jvmTypeOfTy(el)
      }
      case _ -> None
    }
    case None -> None
  }
}

/// Whether a buffer of type `t` has a bare type parameter as its element: its storage is an `Object` that is a primitive array or an
/// `ArrayList` at run time, read by the `__lyricBuf*` helpers (D1523).
func bufferErased(t: in Ty): Bool {
  match bufferElemOf(t) {
    case Some(el) -> isParamTy(el)
    case None -> false
  }
}

/// The JVM type of the storage of a buffer of type `t`.
func bufferStoreTy(t: in Ty): JvmType {
  match bufferPrimElem(t) {
    case Some(el) -> JArray(elem = el)
    case None -> if bufferErased(t) { objectJvm() } else { listJvm() }
  }
}

/// The first slot of the handle on the stack, as the `Object` it is stored as.
func emitBufferStorageRaw(c: in LCtx): Unit {
  emit(c, LIconst(v = 0))
  listCall(c, "get", [JInt], objectJvm())
}

/// The storage of the handle on the stack, a buffer of type `t`: the primitive array, the `ArrayList`, or (erased) the `Object`.
func emitBufferStorage(c: in LCtx, t: in Ty): Unit {
  match bufferPrimElem(t) {
    // The handle may hold an `ArrayList` when an erased member built it (it cannot know the element type): the helper converts it once.
    case Some(el) -> {
      val name = "__lyricBufPrim_" + typeDescriptor(el)
      markHelper(c, name)
      markHelper(c, "__lyricListToArr_" + typeDescriptor(el))
      emit(
        c,
        LInvokestatic(
          owner = dottedToPath(c.env.pkg),
          name = name,
          params = [JRef(className = "java/util/ArrayList")],
          ret = JArray(elem = el)
        )
      )
    }
    case None -> {
      emitBufferStorageRaw(c)
      if not bufferErased(t) {
        emit(c, LCheckcast(className = "java/util/ArrayList"))
      }
    }
  }
}

/// The package helper `name` of the dynamic buffer storage (`__lyricBufLen`, `__lyricBufGet`, `__lyricBufSet`, `__lyricBufCopy`,
/// `__lyricBufToObjs`), called with the arguments already on the stack.
func emitBufHelper(c: in LCtx, name: in String, params: in List[JvmType], ret: in JvmType): Unit {
  markHelper(c, name)
  emit(c, LInvokestatic(owner = dottedToPath(c.env.pkg), name = name, params = params, ret = ret))
}

/// The length of the storage held in `store`, for a buffer of type `t`.
func emitBufferLen(c: in LCtx, store: in Int, t: in Ty): Unit {
  emitLoad(c, store, bufferStoreTy(t))
  emitBufferLenOnStack(c, t)
}

/// The length of the storage on the stack, for a buffer of type `t`.
func emitBufferLenOnStack(c: in LCtx, t: in Ty): Unit {
  match bufferPrimElem(t) {
    case Some(_) -> emit(c, LArraylength)
    case None -> if bufferErased(t) {
      emitBufHelper(c, "__lyricBufLen", [objectJvm()], JInt)
    } else {
      listCall(c, "size", newList(), JInt)
    }
  }
}

/// `copy[buffer[T]](h)` of the handle on the stack: a fresh handle over the same storage, both handles marked.
func emitBufferShare(c: in LCtx, t: in Ty): Unit {
  match bufferElemJvm(c, t) {
    case None -> {
      return
    }
    case Some(_) -> ()
  }
  val src = allocTemp(c, listJvm())
  emitStore(c, src, listJvm())
  val marked = freshLabel(c)
  emitLoad(c, src, listJvm())
  listCall(c, "size", newList(), JInt)
  emit(c, LIconst(v = 1))
  emit(c, LIfIcmpne(label = marked))
  emitLoad(c, src, listJvm())
  emitLoad(c, src, listJvm())
  emitBufferStorageRaw(c)
  listCall(c, "add", [objectJvm()], JBoolean)
  emit(c, LPop)
  emit(c, LLabel(name = marked))
  val dst = allocTemp(c, listJvm())
  emit(c, LNew(className = "java/util/ArrayList"))
  emit(c, LDup)
  emit(c, LIconst(v = 2))
  emit(c, LInvokespecial(owner = "java/util/ArrayList", name = "<init>", params = [JInt], ret = JVoid))
  emitStore(c, dst, listJvm())
  var k = 0
  while k < 2 {
    emitLoad(c, dst, listJvm())
    emitLoad(c, src, listJvm())
    emitBufferStorageRaw(c)
    listCall(c, "add", [objectJvm()], JBoolean)
    emit(c, LPop)
    k = k + 1
  }
  emitLoad(c, dst, listJvm())
}

/// Before a write: a handle marked as shared (a second slot) takes a private copy of its storage and drops the mark.  The handle is in
/// `handle`, a buffer of type `t`; when its elements are arrays each is copied too, since a write reaches the row it holds (D226).
func emitBufferUnique(c: in LCtx, handle: in Int, t: in Ty): Unit {
  val done = freshLabel(c)
  emitLoad(c, handle, listJvm())
  listCall(c, "size", newList(), JInt)
  emit(c, LIconst(v = 1))
  emit(c, LIfIcmple(label = done))
  val rowTy = match bufferElemOf(t) {
    case Some(TArray(len, el)) -> Some(value = TArray(len = len, element = el))
    case _ -> None
  }
  match (rowTy, bufferPrimElem(t)) {
    // A primitive storage is copied by one `Arrays.copyOf` (D1523).
    case (_, Some(pel)) -> {
      val parr = JArray(elem = pel)
      emitLoad(c, handle, listJvm())
      emit(c, LIconst(v = 0))
      emitLoad(c, handle, listJvm())
      emitBufferStorage(c, t)
      emit(c, LDup)
      emit(c, LArraylength)
      emit(c, LInvokestatic(owner = "java/util/Arrays", name = "copyOf", params = [parr, JInt], ret = parr))
    }
    case (Some(row), None) -> {
      val fresh = allocTemp(c, listJvm())
      emitLoad(c, handle, listJvm())
      emitBufferStorage(c, t)
      emitListCopyEach(c, row)
      emitStore(c, fresh, listJvm())
      emitLoad(c, handle, listJvm())
      emit(c, LIconst(v = 0))
      emitLoad(c, fresh, listJvm())
    }
    case (None, None) -> {
      emitLoad(c, handle, listJvm())
      emit(c, LIconst(v = 0))
      if bufferErased(t) {
        emitLoad(c, handle, listJvm())
        emitBufferStorage(c, t)
        emitBufHelper(c, "__lyricBufCopy", [objectJvm()], objectJvm())
      } else {
        emit(c, LNew(className = "java/util/ArrayList"))
        emit(c, LDup)
        emitLoad(c, handle, listJvm())
        emitBufferStorage(c, t)
        emit(
          c,
          LInvokespecial(
            owner = "java/util/ArrayList",
            name = "<init>",
            params = [JRef(className = "java/util/Collection")],
            ret = JVoid
          )
        )
      }
    }
  }
  listCall(c, "set", [JInt, objectJvm()], objectJvm())
  emit(c, LPop)
  emitLoad(c, handle, listJvm())
  emit(c, LIconst(v = 1))
  listCall(c, "remove", [JInt], objectJvm())
  emit(c, LPop)
  emit(c, LLabel(name = done))
}

/// A check of the `Int` in `idx` against the length of the storage in `store` that panics as the AST lowering's checked index does:
/// `index <i> out of range for buffer of length <n>`.
func emitBufferIndexCheck(c: in LCtx, store: in Int, idx: in Int, t: in Ty): Unit {
  val bad = freshLabel(c)
  val ok = freshLabel(c)
  emitLoad(c, idx, JInt)
  emit(c, LIflt(label = bad))
  emitLoad(c, idx, JInt)
  emitBufferLen(c, store, t)
  emit(c, LIfIcmplt(label = ok))
  emit(c, LLabel(name = bad))
  emit(c, LPushString(s = "index "))
  emitLoad(c, idx, JInt)
  emit(c, LInvokestatic(owner = "java/lang/String", name = "valueOf", params = [JInt], ret = stringJvm()))
  concatStrings(c)
  emit(c, LPushString(s = " out of range for buffer of length "))
  concatStrings(c)
  emitBufferLen(c, store, t)
  emit(c, LInvokestatic(owner = "java/lang/String", name = "valueOf", params = [JInt], ret = stringJvm()))
  concatStrings(c)
  val msg = allocTemp(c, stringJvm())
  emitStore(c, msg, stringJvm())
  emit(c, LNew(className = "java/lang/RuntimeException"))
  emit(c, LDup)
  emitLoad(c, msg, stringJvm())
  emit(c, LInvokespecial(owner = "java/lang/RuntimeException", name = "<init>", params = [stringJvm()], ret = JVoid))
  emit(c, LAthrow)
  emit(c, LLabel(name = ok))
}

/// `b[i]` of a buffer: the element of the storage at the checked index, unerased to the element type.
func lowerBufferIndex(c: in LCtx, e: in TExpr, recv: in TExpr, idx: in TExpr): Unit {
  val el = match bufferElemJvm(c, recv.ty) {
    case Some(t) -> t
    case None -> {
      fail(c, "an index of " + showTy(c.env, recv.ty))
      return
    }
  }
  if not isIntTy(idx.ty) {
    fail(c, "a buffer index of type " + showTy(c.env, idx.ty))
    return
  }
  val storeTy = bufferStoreTy(recv.ty)
  val store = allocTemp(c, storeTy)
  val i = allocTemp(c, JInt)
  lowerExpr(c, recv)
  emitBufferStorage(c, recv.ty)
  emitStore(c, store, storeTy)
  lowerExpr(c, idx)
  emitStore(c, i, JInt)
  emitBufferIndexCheck(c, store, i, recv.ty)
  emitLoad(c, store, storeTy)
  emitLoad(c, i, JInt)
  match bufferPrimElem(recv.ty) {
    // A primitive storage is read as an `array[N, T]` is (D1523).
    case Some(pel) -> {
      emit(c, arrayLoadInsn(pel))
      match pel {
        case JByte -> maskUnsignedByte(c)
        case _ -> ()
      }
    }
    case None -> if bufferErased(recv.ty) {
      emitBufHelper(c, "__lyricErasedIndexGet", [objectJvm(), JInt], objectJvm())
    } else {
      listCall(c, "get", [JInt], objectJvm())
      emitUnerase(c, el)
    }
  }
}

/// `b[i] = v` and `b[i] op= v`: the handle, the index and the operand are evaluated first, then the handle takes a private storage if
/// it is shared, then the index is checked and the element written.
func lowerBufferWrite(
  c: in LCtx, place: in TPlace, recv: in TExpr, idx: in TExpr, op: in AssignKind, value: in TExpr
): Unit {
  val el = match bufferElemJvm(c, recv.ty) {
    case Some(t) -> t
    case None -> {
      fail(c, "an assignment to an index of " + showTy(c.env, recv.ty))
      return
    }
  }
  match el {
    case JVoid -> {
      fail(c, "a buffer of Unit")
      return
    }
    case _ -> ()
  }
  if not isIntTy(idx.ty) {
    fail(c, "a buffer index of type " + showTy(c.env, idx.ty))
    return
  }
  requireSameTy(c, value.ty, place.ty, "a buffer element assignment")
  val storeTy = bufferStoreTy(recv.ty)
  val handle = allocTemp(c, listJvm())
  val store = allocTemp(c, storeTy)
  val i = allocTemp(c, JInt)
  lowerExpr(c, recv)
  emitStore(c, handle, listJvm())
  lowerExpr(c, idx)
  emitStore(c, i, JInt)
  // The builder writes the operand as a value for the erased slot (`CvErase`); the arithmetic wants it as it is.
  val operand = spillValue(c, match value.kind { case XConvert(CvErase, inner) -> inner; case _ -> value })
  emitBufferUnique(c, handle, recv.ty)
  emitLoad(c, handle, listJvm())
  emitBufferStorage(c, recv.ty)
  emitStore(c, store, storeTy)
  emitBufferIndexCheck(c, store, i, recv.ty)
  emitLoad(c, store, storeTy)
  emitLoad(c, i, JInt)
  match bufferPrimElem(recv.ty) {
    // A primitive storage is written as an `array[N, T]` is: no boxing (D1523).
    case Some(pel) -> {
      match op {
        case AkSet -> lowerExpr(c, operand)
        case _ -> {
          emitLoad(c, store, storeTy)
          emitLoad(c, i, JInt)
          emit(c, arrayLoadInsn(pel))
          match pel {
            case JByte -> maskUnsignedByte(c)
            case _ -> ()
          }
          lowerCompoundOp(c, place.ty, op, operand)
        }
      }
      emit(c, arrayStoreInsn(pel))
    }
    case None -> {
      if bufferErased(recv.ty) {
        match op {
          case AkSet -> lowerBoxed(c, operand)
          case _ -> {
            fail(c, "a compound assignment to an element of a buffer over a type parameter")
            return
          }
        }
        emitBufHelper(c, "__lyricErasedIndexSet", [objectJvm(), JInt, objectJvm()], JVoid)
      } else {
        match op {
          case AkSet -> lowerBoxed(c, operand)
          case _ -> {
            emitLoad(c, store, storeTy)
            emitLoad(c, i, JInt)
            listCall(c, "get", [JInt], objectJvm())
            emitUnerase(c, el)
            lowerCompoundOp(c, place.ty, op, operand)
            match boxOf(el) {
              case Some(b) -> emit(c, b)
              case None -> ()
            }
          }
        }
        listCall(c, "set", [JInt, objectJvm()], objectJvm())
        emit(c, LPop)
      }
    }
  }
}

func isRefJvm(t: in JvmType): Bool {
  match t {
    case JRef(_) -> true
    case _ -> false
  }
}

/// Whether the place `e` is, or goes through, an element of a buffer: a write to it must make that buffer's storage private first.
func throughBuffer(e: in TExpr): Bool {
  match e.kind {
    case XIndex(recv, _, how) -> match how { case IkBuffer -> true; case _ -> throughBuffer(recv) }
    case XField(recv, _) -> throughBuffer(recv)
    case _ -> false
  }
}

/// `for x in b { body }` over a buffer: the storage as it is when the loop starts, read by index.  The handle is marked as shared first,
/// so a write to the buffer inside the body takes a private storage and does not reach the loop.
func lowerForBuffer(
  c: in LCtx, label: in Option[String], pat: in TPat, iter: in TExpr, elem: in Ty, body: in TExpr
): Unit {
  val jt = match bufferElemJvm(c, iter.ty) {
    case Some(t) -> t
    case None -> {
      fail(c, "a for loop over " + showTy(c.env, iter.ty))
      return
    }
  }
  val declSlot = loopDeclSlot(c, pat, jt)
  val handle = allocTemp(c, listJvm())
  val storeTy = bufferStoreTy(iter.ty)
  val store = allocTemp(c, storeTy)
  val idx = allocTemp(c, JInt)
  lowerExpr(c, iter)
  emitStore(c, handle, listJvm())
  val marked = freshLabel(c)
  emitLoad(c, handle, listJvm())
  listCall(c, "size", newList(), JInt)
  emit(c, LIconst(v = 1))
  emit(c, LIfIcmpne(label = marked))
  emitLoad(c, handle, listJvm())
  emitLoad(c, handle, listJvm())
  emitBufferStorageRaw(c)
  listCall(c, "add", [objectJvm()], JBoolean)
  emit(c, LPop)
  emit(c, LLabel(name = marked))
  emitLoad(c, handle, listJvm())
  emitBufferStorage(c, iter.ty)
  emitStore(c, store, storeTy)
  emit(c, LIconst(v = 0))
  emitStore(c, idx, JInt)
  val head = freshLabel(c)
  val step = freshLabel(c)
  val done = freshLabel(c)
  c.loops.add(LoopLabels(label = label, breakLabel = done, continueLabel = step, finDepth = c.fins.count))
  emit(c, LLabel(name = head))
  emitLoad(c, idx, JInt)
  emitBufferLen(c, store, iter.ty)
  emit(c, LIfIcmpge(label = done))
  emitLoad(c, store, storeTy)
  emitLoad(c, idx, JInt)
  match bufferPrimElem(iter.ty) {
    case Some(pel) -> {
      emit(c, arrayLoadInsn(pel))
      match pel {
        case JByte -> maskUnsignedByte(c)
        case _ -> ()
      }
    }
    case None -> if bufferErased(iter.ty) {
      emitBufHelper(c, "__lyricErasedIndexGet", [objectJvm(), JInt], objectJvm())
    } else {
      listCall(c, "get", [JInt], objectJvm())
      emitUnerase(c, jt)
    }
  }
  emitStore(c, declSlot, jt)
  loopBindPattern(c, pat, declSlot, jt)
  lowerExpr(c, body)
  popValue(c, body.ty)
  emit(c, LLabel(name = step))
  emitLoad(c, idx, JInt)
  emit(c, LIconst(v = 1))
  emit(c, LIadd)
  emitStore(c, idx, JInt)
  jumpTo(c, head)
  emit(c, LLabel(name = done))
  c.loops.removeAt(c.loops.count - 1)
}

/// `XZeroValue`: the all-zero array of a known length.
func lowerArrayZero(c: in LCtx, t0: in Ty): Unit {
  val t = withBoundLength(c, t0)
  match t {
    case TArray(len, _) -> match (len, primArrayElemOf(t)) {
      case (ALKnown(n), Some(el)) -> {
        emit(c, LIconst(v = n))
        emitNewPrimArray(c, el)
      }
      // An array of arrays is a list of zero rows, each the zero of the row type.
      case (ALKnown(n), None) -> match t {
        case TArray(_, TArray(rowLen, rowEl)) -> {
          val listTy = JRef(className = "java/util/ArrayList")
          val dst = allocTemp(c, listTy)
          val idx = allocTemp(c, JInt)
          emit(c, LNew(className = "java/util/ArrayList"))
          emit(c, LDup)
          emit(c, LIconst(v = n))
          emit(c, LInvokespecial(owner = "java/util/ArrayList", name = "<init>", params = [JInt], ret = JVoid))
          emitStore(c, dst, listTy)
          emit(c, LIconst(v = 0))
          emitStore(c, idx, JInt)
          val top = freshLabel(c)
          val done = freshLabel(c)
          emit(c, LLabel(name = top))
          emitLoad(c, idx, JInt)
          emit(c, LIconst(v = n))
          emit(c, LIfIcmpge(label = done))
          emitLoad(c, dst, listTy)
          lowerArrayZero(c, TArray(len = rowLen, element = rowEl))
          listCall(c, "add", [objectJvm()], JBoolean)
          emit(c, LPop)
          emitLoad(c, idx, JInt)
          emit(c, LIconst(v = 1))
          emit(c, LIadd)
          emitStore(c, idx, JInt)
          emit(c, LGoto(label = top))
          emit(c, LLabel(name = done))
          emitLoad(c, dst, listTy)
        }
        case _ -> fail(c, "a zero value of " + showTy(c.env, t))
      }
      case _ -> fail(c, "a zero value of " + showTy(c.env, t))
    }
    case _ -> fail(c, "a zero value of " + showTy(c.env, t))
  }
}

/// `arrayFill(N, zero)` (`Tir.Mono`, D1370): the list of `N` elements an array of records or of rows is on the JVM, each the value of `zero` evaluated
/// anew, so the elements are distinct.  The element goes to a local before it is added: a branch inside `zero` meets an empty stack.
func lowerArrayFill(c: in LCtx, vals: in List[TExpr]): Unit {
  val n = match vals[0].kind {
    case XLit(TLInt(v)) -> v.toInt()
    case _ -> {
      fail(c, "an array fill with a length that is not a literal")
      return
    }
  }
  val elTy = match exprJvmTy(c, vals[1]) {
    case Some(t) -> t
    case None -> {
      fail(c, "an array fill of elements of type " + showTy(c.env, vals[1].ty))
      return
    }
  }
  val listTy = JRef(className = "java/util/ArrayList")
  val dst = allocTemp(c, listTy)
  val idx = allocTemp(c, JInt)
  val elem = allocTemp(c, elTy)
  emit(c, LNew(className = "java/util/ArrayList"))
  emit(c, LDup)
  emit(c, LIconst(v = n))
  emit(c, LInvokespecial(owner = "java/util/ArrayList", name = "<init>", params = [JInt], ret = JVoid))
  emitStore(c, dst, listTy)
  emit(c, LIconst(v = 0))
  emitStore(c, idx, JInt)
  val top = freshLabel(c)
  val done = freshLabel(c)
  emit(c, LLabel(name = top))
  emitLoad(c, idx, JInt)
  emit(c, LIconst(v = n))
  emit(c, LIfIcmpge(label = done))
  lowerExpr(c, vals[1])
  emitStore(c, elem, elTy)
  emitLoad(c, dst, listTy)
  emitLoad(c, elem, elTy)
  listCall(c, "add", [objectJvm()], JBoolean)
  emit(c, LPop)
  emitLoad(c, idx, JInt)
  emit(c, LIconst(v = 1))
  emit(c, LIadd)
  emitStore(c, idx, JInt)
  emit(c, LGoto(label = top))
  emit(c, LLabel(name = done))
  emitLoad(c, dst, listTy)
}

/// `for x in array { body }` over an `array[N, T]` of a primitive: by index up to the array's length.
func lowerForPrimArray(
  c: in LCtx, label: in Option[String], pat: in TPat, iter: in TExpr, elem: in Ty, body: in TExpr
): Unit {
  val el = match primArrayElemOf(iter.ty) {
    case Some(t) -> t
    case None -> {
      fail(c, "a for loop over " + showTy(c.env, iter.ty))
      return
    }
  }
  val declSlot = loopDeclSlot(c, pat, el)
  val arr = JArray(elem = el)
  val arrSlot = allocTemp(c, arr)
  val idx = allocTemp(c, JInt)
  lowerExpr(c, iter)
  emitStore(c, arrSlot, arr)
  emit(c, LIconst(v = 0))
  emitStore(c, idx, JInt)
  val head = freshLabel(c)
  val step = freshLabel(c)
  val done = freshLabel(c)
  c.loops.add(LoopLabels(label = label, breakLabel = done, continueLabel = step))
  emit(c, LLabel(name = head))
  emitLoad(c, idx, JInt)
  emitLoad(c, arrSlot, arr)
  emit(c, LArraylength)
  emit(c, LIfIcmpge(label = done))
  emitLoad(c, arrSlot, arr)
  emitLoad(c, idx, JInt)
  emit(c, arrayLoadInsn(el))
  match el {
    case JByte -> maskUnsignedByte(c)
    case _ -> ()
  }
  emitStore(c, declSlot, el)
  loopBindPattern(c, pat, declSlot, el)
  lowerExpr(c, body)
  popValue(c, body.ty)
  emit(c, LLabel(name = step))
  emitLoad(c, idx, JInt)
  emit(c, LIconst(v = 1))
  emit(c, LIadd)
  emitStore(c, idx, JInt)
  jumpTo(c, head)
  emit(c, LLabel(name = done))
  c.loops.removeAt(c.loops.count - 1)
}

/// `for x in slice { body }` over a `slice[T]` (an `Object[]`, D991): by index up to the array's length, each element unerased
/// to the loop variable's type.
func lowerForSlice(
  c: in LCtx, label: in Option[String], pat: in TPat, iter: in TExpr, elem: in Ty, body: in TExpr
): Unit {
  val jt = match jvmTyOf(c.env, elem) {
    case Some(t) -> t
    case None -> {
      fail(c, "a for loop over elements of type " + showTy(c.env, elem))
      return
    }
  }
  if isNone(jvmTyOf(c.env, iter.ty)) {
    fail(c, "a for loop over " + showTy(c.env, iter.ty))
    return
  }
  val declSlot = loopDeclSlot(c, pat, jt)
  val pel = slicePrimElemOf(elem)
  val arr = match pel { case Some(p) -> JArray(elem = p); case None -> objectArrayJvm() }
  val arrSlot = allocTemp(c, arr)
  val idx = allocTemp(c, JInt)
  lowerSliceOperand(c, iter)
  emitStore(c, arrSlot, arr)
  emit(c, LIconst(v = 0))
  emitStore(c, idx, JInt)
  val head = freshLabel(c)
  val step = freshLabel(c)
  val done = freshLabel(c)
  c.loops.add(LoopLabels(label = label, breakLabel = done, continueLabel = step, finDepth = c.fins.count))
  emit(c, LLabel(name = head))
  emitLoad(c, idx, JInt)
  emitLoad(c, arrSlot, arr)
  emit(c, LArraylength)
  emit(c, LIfIcmpge(label = done))
  emitLoad(c, arrSlot, arr)
  emitLoad(c, idx, JInt)
  match pel {
    case Some(p) -> {
      emit(c, arrayLoadInsn(p))
      match p {
        case JByte -> maskUnsignedByte(c)
        case _ -> ()
      }
    }
    case None -> {
      emit(c, LAaload)
      emitUnerase(c, jt)
    }
  }
  emitStore(c, declSlot, jt)
  loopBindPattern(c, pat, declSlot, jt)
  lowerExpr(c, body)
  popValue(c, body.ty)
  emit(c, LLabel(name = step))
  emitLoad(c, idx, JInt)
  emit(c, LIconst(v = 1))
  emit(c, LIadd)
  emitStore(c, idx, JInt)
  jumpTo(c, head)
  emit(c, LLabel(name = done))
  c.loops.removeAt(c.loops.count - 1)
}

/// The descriptor letter of the `Lyric$Ref$<K>` interface a place of JVM type `t` is passed as; `None` for the types this
/// lowering does not pass by reference (a `Unit` has no place).  A `Byte` place is `Lyric$Ref$B`: `get()` returns the signed byte and every
/// read masks it to the canonical unsigned `Int`.
func refKindOf(t: in JvmType): Option[String] {
  match t {
    case JBoolean -> Some(value = "Z")
    case JByte -> Some(value = "B")
    case JChar -> Some(value = "C")
    case JShort -> Some(value = "S")
    case JInt -> Some(value = "I")
    case JLong -> Some(value = "J")
    case JFloat -> Some(value = "F")
    case JDouble -> Some(value = "D")
    case JRef(_) -> Some(value = "L")
    case JArray(_) -> Some(value = "L")
    case _ -> None
  }
}

func refIfaceOf(t: in JvmType): String {
  "Lyric/Lyric$Ref$" + (match refKindOf(t) { case Some(k) -> k; case None -> "L" })
}

/// The type `get()` returns and `set(v)` takes for a place of type `t`: its own for a primitive, `Object` for a reference.
func refValueTy(t: in JvmType): JvmType {
  match t {
    case JRef(_) -> objectJvm()
    case JArray(_) -> objectJvm()
    case _ -> t
  }
}

/// Reads the place of the `out`/`inout` parameter in `slot`: the reference, then `get()`, narrowed to the place's class.
func emitRefParamGet(c: in LCtx, slot: in Int, elem: in JvmType): Unit {
  emitLoad(c, slot, JRef(className = refIfaceOf(elem)))
  emit(
    c,
    LInvokeinterface(owner = refIfaceOf(elem), name = "get", params = newList(), ret = refValueTy(elem), argCount = 1)
  )
  match elem {
    case JRef(cls) -> if cls != "java/lang/Object" { emit(c, LCheckcast(className = cls)) }
    case JArray(_) -> emit(c, LCheckcast(className = typeDescriptor(elem)))
    case JByte -> maskUnsignedByte(c)
    case _ -> ()
  }
}

/// `String` methods, with the AST lowering's Java spellings: `trim` is `strip`, the case conversions take `Locale.ROOT` (as
/// .NET's invariant ones do), `substring(start, count)` takes a length where Java takes an end index.  True when `name` is one.
func lowerStringBuiltin(c: in LCtx, name: in String, vals: in List[TExpr], resTy: in Ty): Bool {
  if not Str.startsWith(name, "String.") or vals.count == 0 or not isStringTy(vals[0].ty) {
    return false
  }
  val m = Str.substring(name, 7)
  val strTy = stringJvm()
  val seqTy = JRef(className = "java/lang/CharSequence")
  if vals.count == 2 and (m == "contains" or m == "startsWith" or m == "endsWith") and isStringTy(vals[1].ty) {
    lowerExpr(c, vals[0])
    lowerExpr(c, vals[1])
    stringCall(c, m, [if m == "contains" { seqTy } else { strTy }], JBoolean)
    return true
  }
  if vals.count == 1 and (m == "trim" or m == "trimStart" or m == "trimEnd") {
    lowerExpr(c, vals[0])
    val jn = if m == "trim" { "strip" } else if m == "trimStart" { "stripLeading" } else { "stripTrailing" }
    stringCall(c, jn, newList(), strTy)
    return true
  }
  if vals.count == 1 and (m == "toUpper" or m == "toLower") {
    lowerExpr(c, vals[0])
    val localeTy = JRef(className = "java/util/Locale")
    emit(c, LGetstatic(owner = "java/util/Locale", name = "ROOT", t = localeTy))
    stringCall(c, if m == "toUpper" { "toUpperCase" } else { "toLowerCase" }, [localeTy], strTy)
    return true
  }
  if vals.count == 3 and m == "replace" and isStringTy(vals[1].ty) and isStringTy(vals[2].ty) {
    lowerExpr(c, vals[0])
    lowerExpr(c, vals[1])
    lowerExpr(c, vals[2])
    stringCall(c, "replace", [seqTy, seqTy], strTy)
    return true
  }
  if vals.count == 2 and m == "codeUnitAt" {
    // The raw UTF-16 unit as an `Int`: `charAt` without the surrogate check of `s[i]`.
    lowerExpr(c, vals[0])
    lowerExpr(c, vals[1])
    stringCall(c, "charAt", [JInt], JChar)
    return true
  }
  if vals.count == 1 and (m == "normalize" or m == "isNormalized") {
    // NFC, as the MSIL backend's `Normalize()` and `IsNormalized()` default to.
    lowerExpr(c, vals[0])
    val formTy = JRef(className = "java/text/Normalizer$Form")
    emit(c, LGetstatic(owner = "java/text/Normalizer$Form", name = "NFC", t = formTy))
    emit(
      c,
      LInvokestatic(
        owner = "java/text/Normalizer",
        name = m,
        params = [seqTy, formTy],
        ret = if m == "normalize" { strTy } else { JBoolean }
      )
    )
    return true
  }
  // The raw host search, `-1` when absent, which is what the node's type is without `import Std.String`; with it the
  // method spelling is the `Option[Int]` function of `Std.String`, a call of its own.
  if vals.count == 2 and (m == "indexOf" or m == "lastIndexOf") and isStringTy(vals[1].ty) and isIntTy(resTy) {
    lowerExpr(c, vals[0])
    lowerExpr(c, vals[1])
    stringCall(c, m, [strTy], JInt)
    return true
  }
  // With `import Std.String` in scope the same spelling is the `Option[Int]` search: `None` for the host's `-1`.
  if vals.count == 2 and (m == "indexOf" or m == "lastIndexOf") and isStringTy(vals[1].ty) and showTy(c.env, resTy) == "Std.Core::Option[Int]" {
    val found = allocTemp(c, JInt)
    val opt = JRef(className = "Std/Core/Option")
    val r = allocTemp(c, opt)
    val none = freshLabel(c)
    val done = freshLabel(c)
    lowerExpr(c, vals[0])
    lowerExpr(c, vals[1])
    stringCall(c, m, [strTy], JInt)
    emitStore(c, found, JInt)
    emitLoad(c, found, JInt)
    emit(c, LIflt(label = none))
    emit(c, LNew(className = "Std/Core/Option$Some"))
    emit(c, LDup)
    emitLoad(c, found, JInt)
    emit(c, LBoxInt)
    emit(c, LInvokespecial(owner = "Std/Core/Option$Some", name = "<init>", params = objectParams(1), ret = JVoid))
    emitStore(c, r, opt)
    emit(c, LGoto(label = done))
    emit(c, LLabel(name = none))
    emit(c, LNew(className = "Std/Core/Option$None"))
    emit(c, LDup)
    emit(c, LInvokespecial(owner = "Std/Core/Option$None", name = "<init>", params = newList(), ret = JVoid))
    emitStore(c, r, opt)
    emit(c, LLabel(name = done))
    emitLoad(c, r, opt)
    return true
  }
  if vals.count == 2 and m == "substring" {
    lowerExpr(c, vals[0])
    lowerExpr(c, vals[1])
    stringCall(c, "substring", [JInt], strTy)
    return true
  }
  if vals.count == 3 and m == "substring" {
    lowerExpr(c, vals[0])
    lowerExpr(c, vals[1])
    val start = allocTemp(c, JInt)
    emitStore(c, start, JInt)
    emitLoad(c, start, JInt)
    lowerExpr(c, vals[2])
    emitLoad(c, start, JInt)
    emit(c, LIadd)
    stringCall(c, "substring", [JInt, JInt], strTy)
    return true
  }
  false
}

/// `and`, `or`, `xor`, `shl` and `shr` on the integers, and `toByte` of an `Int`: `shr` of an unsigned value is a logical
/// shift, a `Long`'s shift count is an `Int`, and `toByte` keeps the low eight bits (a Lyric `Byte` is unsigned).  True when
/// `name` is one.
func lowerBitBuiltin(c: in LCtx, name: in String, vals: in List[TExpr]): Bool {
  if name == "Byte.toInt" and vals.count == 1 {
    // A `Byte` is the low eight bits in an `int`, unsigned: it already is the `Int`.
    lowerExpr(c, vals[0])
    return true
  }
  val dot = match Str.indexOf(name, ".") { case Some(i) -> i; case None -> return false }
  val recvName = Str.substring(name, 0, dot)
  val m = Str.substring(name, dot + 1)
  val isLong = recvName == "Long" or recvName == "ULong"
  val isInt = recvName == "Int" or recvName == "UInt"
  if not (isLong or isInt) {
    return false
  }
  val unsigned = recvName == "UInt" or recvName == "ULong"
  if vals.count == 2 and (m == "and" or m == "or" or m == "xor" or m == "shl" or m == "shr") {
    lowerExpr(c, vals[0])
    lowerExpr(c, vals[1])
    if m == "and" {
      emit(c, if isLong { LLand } else { LIand })
    } else if m == "or" {
      emit(c, if isLong { LLor } else { LIor })
    } else if m == "xor" {
      emit(c, if isLong { LLxor } else { LIxor })
    } else if m == "shl" {
      emit(c, if isLong { LLshl } else { LIshl })
    } else if unsigned {
      emit(c, if isLong { LLushr } else { LIushr })
    } else {
      emit(c, if isLong { LLshr } else { LIshr })
    }
    return true
  }
  if vals.count == 1 and m == "toByte" and isInt {
    lowerExpr(c, vals[0])
    emit(c, LIconst(v = 255))
    emit(c, LIand)
    return true
  }
  false
}

func lowerBuiltin(c: in LCtx, name: in String, vals: in List[TExpr], resTy: in Ty): Unit {
  // `hashCode(x)`, which `@derive(Hash)` writes for every field: the value boxed, then `Object.hashCode()` dispatched virtually so a
  // record's own override is the one that runs.
  if name == "hashCode" and vals.count == 1 {
    // `Double.hashCode` tells `-0.0` from `0.0`, which `==` and `equals` hold equal (D172): adding `0.0` first makes
    // them one value, as the .NET and native hashes do.
    match exprJvmTy(c, vals[0]) {
      case Some(JDouble) -> {
        lowerExpr(c, vals[0])
        emit(c, LDconst(v = 0.0))
        emit(c, LDadd)
        val ps: List[JvmType] = newList()
        ps.add(JDouble)
        emit(c, LInvokestatic(owner = "java/lang/Double", name = "hashCode", params = ps, ret = JInt))
        return
      }
      case Some(JFloat) -> {
        lowerExpr(c, vals[0])
        emit(c, LFconst(v = 0.0))
        emit(c, LFadd)
        val ps: List[JvmType] = newList()
        ps.add(JFloat)
        emit(c, LInvokestatic(owner = "java/lang/Float", name = "hashCode", params = ps, ret = JInt))
        return
      }
      case _ -> ()
    }
    lowerBoxed(c, vals[0])
    emit(c, LInvokevirtual(owner = "java/lang/Object", name = "hashCode", params = newList(), ret = JInt))
    return
  }
  // `Byte.wrappingAdd`, `wrappingSub` and `wrappingMul` wrap modulo 256 whatever the build profile (D163): the plain `int`
  // operator on the unsigned operands, masked to the low eight bits.
  if (name == "Byte.wrappingAdd" or name == "Byte.wrappingSub" or name == "Byte.wrappingMul") and vals.count == 2 {
    lowerExpr(c, vals[0])
    maskUnsignedByte(c)
    lowerExpr(c, vals[1])
    maskUnsignedByte(c)
    lowerArith(
      c,
      TPInt,
      if name == "Byte.wrappingAdd" { IoAdd } else if name == "Byte.wrappingSub" { IoSub } else { IoMul }
    )
    maskUnsignedByte(c)
    return
  }
  if name == "arrayFill" and vals.count == 2 {
    lowerArrayFill(c, vals)
    return
  }
  // C memory (D158, D161): a `NativePtr[T]` is a `long` address, null is 0, and a byte is read and written through a one-byte
  // `MemorySegment` at the address plus an offset.
  if name == "nativeNullPtr" and vals.count == 0 {
    emit(c, LLconst(v = 0i64))
    return
  }
  // C callbacks (D229): the runtime class `Lyric$Callbacks` keeps a closure alive under a `long` handle and releases it.
  if name == "nativeKeepCallback" and vals.count == 1 {
    markHelper(c, "Lyric/Lyric$Callbacks")
    lowerExpr(c, vals[0])
    emit(c, LInvokestatic(owner = "Lyric/Lyric$Callbacks", name = "keep", params = [objectJvm()], ret = JLong))
    return
  }
  if name == "nativeReleaseCallback" and vals.count == 1 {
    markHelper(c, "Lyric/Lyric$Callbacks")
    lowerExpr(c, vals[0])
    emit(c, LInvokestatic(owner = "Lyric/Lyric$Callbacks", name = "release", params = [JLong], ret = JVoid))
    return
  }
  if (name == "nativeLoadByte" and vals.count == 2) or (name == "nativeStoreByte" and vals.count == 3) {
    lowerNativeByte(c, name == "nativeStoreByte", vals)
    return
  }
  // A slice's `.toArray()` is the identity (docs/01 section 2.7).
  if name == "slice.toArray" and vals.count == 1 {
    lowerExpr(c, vals[0])
    return
  }
  // `.toSlice()` copies the elements of an `array[N, T]` into a slice: a typed primitive array is boxed into an `Object[]`, any
  // other (an `ArrayList`) is copied by `toArray`.
  if name == "array.toSlice" and vals.count == 1 {
    lowerExpr(c, vals[0])
    match vals[0].ty {
      // A slice is already an array: `toSlice` is a fresh copy of it, so the result is never aliased (D991).  A slice of a scalar is its
      // primitive array (D1521, D1524); an erased `slice[T]` is normalised to an `Object[]` first.
      case TSlice(sel) -> {
        val pel = slicePrimElemOf(sel)
        if isErasedSliceTy(vals[0].ty) {
          markHelper(c, "__lyricAsObjs")
          emit(
            c,
            LInvokestatic(
              owner = dottedToPath(c.env.pkg),
              name = "__lyricAsObjs",
              params = [objectJvm()],
              ret = objectArrayJvm()
            )
          )
        }
        val arr = match pel { case Some(p) -> JArray(elem = p); case None -> objectArrayJvm() }
        val t = allocTemp(c, arr)
        emitStore(c, t, arr)
        emitLoad(c, t, arr)
        emitLoad(c, t, arr)
        emit(c, LArraylength)
        emit(c, LInvokestatic(owner = "java/util/Arrays", name = "copyOf", params = [arr, JInt], ret = arr))
        return
      }
      case _ -> ()
    }
    match primArrayElemOf(vals[0].ty) {
      // The typed array of an `array[N, T]` of a scalar and the slice of that scalar are the same primitive array: one bulk copy.
      case Some(el) -> emitCopyPrimArray(c, el)
      case None -> match listElemOf(vals[0].ty) {
        case Some(elem) -> {
          // The slice owns its elements: a row that is an array is copied, then the list's elements are moved into the slice.
          match elem {
            case TArray(_, _) -> emitArrayCopyOnStack(c, vals[0].ty)
            case _ -> ()
          }
          listCall(c, "toArray", newList(), objectArrayJvm())
          emitBoxedSliceAs(c, resTy)
        }
        case None -> fail(c, "a toSlice of " + showTy(c.env, vals[0].ty))
      }
    }
    return
  }
  // `.value` and `.error` of the builtin `Result` and `.value` of `Option` (`result.isOk implies result.value >= 0`): the field of the case
  // class the receiver is, read as an erased slot and unerased to the node's type, as the AST lowering's accessor does (D1306).
  if vals.count == 1 and (name == "Result.value" or name == "Result.error" or name == "Option.value") {
    val caseCls = if name == "Result.value" {
      "Std/Core/Result$Ok"
    } else if name == "Result.error" {
      "Std/Core/Result$Err"
    } else {
      "Std/Core/Option$Some"
    }
    lowerExpr(c, vals[0])
    emit(c, LCheckcast(className = caseCls))
    emit(c, LGetfield(owner = caseCls, name = if name == "Result.error" { "error" } else { "value" }, t = objectJvm()))
    match jvmTyOf(c.env, resTy) {
      case Some(jt) -> emitUnerase(c, jt)
      case None -> fail(c, "the payload of " + name + " of type " + showTy(c.env, resTy))
    }
    return
  }
  if (name == "Exception.message" or name == "Exception.typeName") and vals.count == 1 {
    lowerExceptionMember(c, if name == "Exception.message" { "message" } else { "typeName" }, vals[0])
    return
  }
  if name == "assert" and vals.count == 1 {
    // `assert(cond)` panics with the default message, as the AST lowering has it.
    val okL = freshLabel(c)
    lowerExpr(c, vals[0])
    emit(c, LIfne(label = okL))
    emitPanicMessage(c, "assertion failed")
    emit(c, LLabel(name = okL))
    return
  }
  if name == "assert" {
    if vals.count != 2 or not isStringTy(vals[1].ty) {
      fail(c, "an assert that is not given a condition and a message")
      return
    }
    // `if not cond { panic(msg) }`, as the AST lowering of `assert` has it.
    val okL = freshLabel(c)
    lowerExpr(c, vals[0])
    emit(c, LIfne(label = okL))
    lowerBuiltin(c, "panic", [vals[1]], resTy)
    emit(c, LLabel(name = okL))
    return
  }
  if name == "panic" {
    if vals.count != 1 or not isStringTy(vals[0].ty) {
      fail(c, "a panic that is not given one String")
      return
    }
    lowerExpr(c, vals[0])
    val msg = allocTemp(c, stringJvm())
    emitStore(c, msg, stringJvm())
    val ps: List[JvmType] = newList()
    ps.add(stringJvm())
    emit(c, LNew(className = "java/lang/RuntimeException"))
    emit(c, LDup)
    emitLoad(c, msg, stringJvm())
    emit(c, LInvokespecial(owner = "java/lang/RuntimeException", name = "<init>", params = ps, ret = JVoid))
    emit(c, LAthrow)
    return
  }
  if name == "println" or name == "print" {
    lowerPrint(c, name, vals)
    return
  }
  // `buffer[T]` (D1246): the handle's storage is the list `Std.Buffer` moves to and from.
  if name == "buffer.length" and vals.count == 1 {
    lowerExpr(c, vals[0])
    emitBufferStorage(c, vals[0].ty)
    emitBufferLenOnStack(c, vals[0].ty)
    return
  }
  if name == "buffer.toSlice" and vals.count == 1 {
    lowerExpr(c, vals[0])
    emitBufferStorage(c, vals[0].ty)
    match bufferPrimElem(vals[0].ty) {
      // One bulk copy: a buffer of a scalar and the slice of that scalar are the same primitive array (D1521, D1524).
      case Some(pel) -> emitCopyPrimArray(c, pel)
      case None -> if bufferErased(vals[0].ty) {
        emitBufHelper(c, "__lyricBufToObjs", [objectJvm()], objectArrayJvm())
      } else {
        listCall(c, "toArray", newList(), objectArrayJvm())
        emitBoxedSliceAs(c, resTy)
      }
    }
    return
  }
  if Str.endsWith(name, "__lyric_buffer_as_list") and vals.count == 1 and isBufferTy(vals[0].ty) {
    lowerExpr(c, vals[0])
    emitBufferStorage(c, vals[0].ty)
    match bufferPrimElem(vals[0].ty) {
      case Some(pel) -> emitPrimArrayToList(c, pel)
      case None -> ()
    }
    return
  }
  if Str.endsWith(name, "__lyric_buffer_from_list") and vals.count == 1 {
    val primEl = bufferPrimElem(resTy)
    val storeTy = match primEl { case Some(pel) -> JArray(elem = pel); case None -> listJvm() }
    val items = allocTemp(c, storeTy)
    val handle = allocTemp(c, listJvm())
    lowerExpr(c, vals[0])
    match primEl {
      case Some(pel) -> emitListToPrimArray(c, pel)
      case None -> ()
    }
    emitStore(c, items, storeTy)
    emit(c, LNew(className = "java/util/ArrayList"))
    emit(c, LDup)
    emit(c, LIconst(v = 1))
    emit(c, LInvokespecial(owner = "java/util/ArrayList", name = "<init>", params = [JInt], ret = JVoid))
    emitStore(c, handle, listJvm())
    emitLoad(c, handle, listJvm())
    emitLoad(c, items, storeTy)
    listCall(c, "add", [objectJvm()], JBoolean)
    emit(c, LPop)
    emitLoad(c, handle, listJvm())
    return
  }
  if name == "array.length" and vals.count == 1 {
    match primArrayElemOf(vals[0].ty) {
      case Some(_) -> {
        lowerExpr(c, vals[0])
        emit(c, LArraylength)
      }
      case None -> match listElemOf(vals[0].ty) {
        case Some(_) -> {
          lowerExpr(c, vals[0])
          listCall(c, "size", newList(), JInt)
        }
        case None -> fail(c, "the length of " + showTy(c.env, vals[0].ty))
      }
    }
    return
  }
  if name == "String.length" and vals.count == 1 {
    lowerExpr(c, vals[0])
    stringCall(c, "length", newList(), JInt)
    return
  }
  if (name == "toString" or Str.endsWith(name, ".toString")) and vals.count == 1 {
    lowerToStringValue(c, vals[0])
    return
  }
  if name == "stringToUtf8Bytes" and vals.count == 1 and isStringTy(vals[0].ty) {
    lowerExpr(c, vals[0])
    emit(
      c,
      LGetstatic(
        owner = "java/nio/charset/StandardCharsets",
        name = "UTF_8",
        t = JRef(className = "java/nio/charset/Charset")
      )
    )
    emit(
      c,
      LInvokevirtual(
        owner = "java/lang/String",
        name = "getBytes",
        params = [JRef(className = "java/nio/charset/Charset")],
        ret = JArray(elem = JByte)
      )
    )
    // The `byte[]` a host method returned fresh (`String.getBytes`) is the slice itself (D1521).
    return
  }
  if lowerStringBuiltin(c, name, vals, resTy) {
    return
  }
  if lowerListBuiltin(c, name, vals, resTy) {
    return
  }
  if lowerSliceBuiltin(c, name, vals) {
    return
  }
  if lowerSetBuiltin(c, name, vals, resTy) {
    return
  }
  if lowerMapBuiltin(c, name, vals) {
    return
  }
  if lowerBitBuiltin(c, name, vals) {
    return
  }
  // `T.default` of a specialised generic: the zero of the type (`null` for a reference, as the AST lowering's erased form is).
  if name == "default" and vals.count == 0 {
    match jvmTyOf(c.env, resTy) {
      case Some(JVoid) -> ()
      case Some(t) -> zeroOf(c, t)
      case None -> fail(c, "a default of type " + showTy(c.env, resTy))
    }
    return
  }
  // The checked narrowings to `Char` (D-progress-1006): the value must be a scalar value of the BMP.
  if (name == "Int.toChar" or name == "Long.toChar" or name == "Double.toChar" or name == "Float.toChar") and vals.count == 1 {
    lowerExpr(c, vals[0])
    val isD = name == "Double.toChar" or name == "Float.toChar"
    if name == "Int.toChar" {
      emit(c, LI2l)
    }
    // A `Float` is range checked as the `Double` it widens to exactly.
    if name == "Float.toChar" {
      emit(c, LF2d)
    }
    val helper = if isD { "__lyricToCharD" } else { "__lyricToChar" }
    markHelper(c, helper)
    emit(
      c,
      LInvokestatic(
        owner = dottedToPath(c.env.pkg),
        name = helper,
        params = [if isD { JDouble } else { JLong }],
        ret = JChar
      )
    )
    return
  }
  // The checked conversions to `Nat` (#7661): a negative value (or a NaN) panics in the package class's helper; a `Byte` or a `Char` is
  // non-negative by construction.  A `Nat` is a `long`, so `Nat.toInt` truncates as `Long.toInt` does and `Nat.toLong` is the value itself.
  if vals.count == 1 and Str.endsWith(name, ".toNat") {
    val recvName = Str.substring(name, 0, name.length - 6)
    var helper = ""
    var param = JLong
    lowerExpr(c, vals[0])
    if recvName == "Int" {
      emit(c, LI2l)
      helper = "__lyricToNat"
    } else if recvName == "Long" {
      helper = "__lyricToNat"
    } else if recvName == "Double" {
      param = JDouble
      helper = "__lyricToNatD"
    } else if recvName == "Float" {
      emit(c, LF2d)
      param = JDouble
      helper = "__lyricToNatD"
    } else if recvName == "Byte" {
      maskUnsignedByte(c)
      emit(c, LI2l)
    } else if recvName == "Char" {
      emit(c, LI2l)
    } else {
      fail(c, "builtin " + name)
      return
    }
    if helper != "" {
      markHelper(c, helper)
      emit(c, LInvokestatic(owner = dottedToPath(c.env.pkg), name = helper, params = [param], ret = JLong))
    }
    return
  }
  if vals.count == 1 and name == "Nat.toInt" {
    lowerExpr(c, vals[0])
    emit(c, LL2i)
    return
  }
  if vals.count == 1 and name == "Nat.toLong" {
    lowerExpr(c, vals[0])
    return
  }
  // `externAsObject(x)` (D212): every JVM extern type is a reference, so the upcast is the operand itself; a primitive operand (a host
  // call returning one the language has no type for) is boxed so the value reported as an object is one (D359).
  if name == "externAsObject" and vals.count == 1 {
    lowerExpr(c, vals[0])
    match jvmTyOf(c.env, vals[0].ty) {
      case Some(t) -> match boxOf(t) { case Some(i) -> emit(c, i); case None -> () }
      case None -> ()
    }
    return
  }
  if vals.count == 1 and Str.endsWith(name, ".wrappingNeg") {
    // `-x` that wraps: `ineg` / `lneg`.
    if Str.startsWith(name, "Int.") or Str.startsWith(name, "UInt.") {
      lowerExpr(c, vals[0])
      emit(c, LIneg)
      return
    }
    if Str.startsWith(name, "Long.") or Str.startsWith(name, "ULong.") {
      lowerExpr(c, vals[0])
      emit(c, LLneg)
      return
    }
  }
  if vals.count == 2 {
    // `x.wrappingAdd(y)`, `wrappingSub`, `wrappingMul` on a 32- or 64-bit integer: the plain JVM instruction, which wraps (the checked
    // operators of D163 are `lowerCheckedArith`).
    val wrapOp = if Str.endsWith(name, ".wrappingAdd") {
      Some(value = IoAdd)
    } else if Str.endsWith(name, ".wrappingSub") {
      Some(value = IoSub)
    } else if Str.endsWith(name, ".wrappingMul") {
      Some(value = IoMul)
    } else {
      None
    }
    val wrapKind = if Str.startsWith(name, "Int.") or Str.startsWith(name, "UInt.") {
      Some(value = TPInt)
    } else if Str.startsWith(name, "Long.") or Str.startsWith(name, "ULong.") {
      Some(value = TPLong)
    } else {
      None
    }
    match (wrapOp, wrapKind) {
      case (Some(op), Some(k)) -> if tyEq(vals[0].ty, vals[1].ty) {
        lowerExpr(c, vals[0])
        lowerExpr(c, vals[1])
        lowerArith(c, k, op)
        return
      }
      case _ -> ()
    }
  }
  match convBuiltin(name) {
    case None -> {
      // The method's result has the type its name says; a node typed otherwise (`id.toLong()` over a `Long`-backed distinct type, which the
      // builder types from its context) would leave a value of another JVM type than the node claims.
      val wanted: Option[JvmType] = if Str.endsWith(name, ".toLong") {
        Some(value = JLong)
      } else if Str.endsWith(name, ".toDouble") {
        Some(value = JDouble)
      } else if Str.endsWith(name, ".toFloat") {
        Some(value = JFloat)
      } else if Str.endsWith(name, ".toInt") {
        Some(value = JInt)
      } else {
        None
      }
      match (wanted, jvmTyOf(c.env, resTy)) {
        case (Some(w), Some(have)) -> if typeDescriptor(w) != typeDescriptor(have) {
          fail(c, "builtin " + name + " typed " + showTy(c.env, resTy))
          return
        }
        case _ -> ()
      }
      if vals.count == 1 and lowerNumericConversion(c, name, vals[0]) {
        return
      }
      var shown = ""
      for v in vals {
        shown = shown + (if shown.length > 0 { ", " } else { "" }) + showTy(c.env, v.ty)
      }
      fail(c, "builtin " + name + "(" + shown + "): " + showTy(c.env, resTy))
    }
    case Some(insns) -> {
      if vals.count != 1 {
        fail(c, "a malformed " + name)
        return
      }
      lowerExpr(c, vals[0])
      for i in insns {
        emit(c, i)
      }
    }
  }
}

func isEnumTy(c: in LCtx, t: in Ty): Bool {
  match t {
    case TNamed(sym, _) -> match enumClassOf(c.env, sym) { case Some(_) -> true; case None -> false }
    case _ -> false
  }
}

/// Two references on the stack, compared by identity (an enum's cases are single instances).
func lowerRefEquality(c: in LCtx, equal: in Bool): Unit {
  val yes = freshLabel(c)
  val done = freshLabel(c)
  if equal {
    emit(c, LIfAcmpeq(label = yes))
  } else {
    emit(c, LIfAcmpne(label = yes))
  }
  emit(c, LIconst(v = 0))
  emit(c, LGoto(label = done))
  emit(c, LLabel(name = yes))
  emit(c, LIconst(v = 1))
  emit(c, LLabel(name = done))
}

/// The package's `__lyricKeyEq(a, b)` (D172's relation, null-safe: a `List` of `0.0` equals one of `-0.0`, a `NaN` equals itself, as
/// the AST lowering has it; `Objects.equals` would compare the `Double`s with `Double.equals`), negated for `!=`.
func lowerHostEquality(c: in LCtx, vals: in List[TExpr], negate: in Bool): Unit {
  lowerExpr(c, vals[0])
  lowerExpr(c, vals[1])
  // A `NativePtr[T]` is a `long` address (D158): equal when the addresses are.
  match exprJvmTy(c, vals[0]) {
    case Some(JLong) -> {
      val no = freshLabel(c)
      val done = freshLabel(c)
      emit(c, LLcmp)
      emit(c, if negate { LIfeq(label = no) } else { LIfne(label = no) })
      emit(c, LIconst(v = 1))
      emit(c, LGoto(label = done))
      emit(c, LLabel(name = no))
      emit(c, LIconst(v = 0))
      emit(c, LLabel(name = done))
      return
    }
    case _ -> ()
  }
  markHelper(c, keyEqHelperName())
  emit(
    c,
    LInvokestatic(
      owner = dottedToPath(c.env.pkg),
      name = keyEqHelperName(),
      params = [objectJvm(), objectJvm()],
      ret = JBoolean
    )
  )
  if negate {
    emit(c, LIconst(v = 1))
    emit(c, LIxor)
  }
}

/// A distinct or range type over a scalar `lowerToStringValue` renders (it renders as its underlying value).
func isDistinctScalarOperand(c: in LCtx, t: in Ty): Bool {
  match t {
    case TNamed(sym, _) -> match distinctRepOf(c.env, sym) {
      case Some(d) -> isScalarStringOperand(d.underTy)
      case None -> false
    }
    case _ -> false
  }
}

/// A scalar `lowerToStringValue` renders: the operand of `String + n`.
func isScalarStringOperand(t: in Ty): Bool {
  match scalarRepresentation(t) {
    case TPrim(TPInt) -> true
    case TPrim(TPLong) -> true
    case TPrim(TPBool) -> true
    case TPrim(TPUInt) -> true
    case TPrim(TPULong) -> true
    case TPrim(TPByte) -> true
    case TPrim(TPDouble) -> true
    case TPrim(TPFloat) -> true
    case _ -> false
  }
}

/// A named type whose values are class instances compared by their `equals` (a record, union or option), not a distinct or range
/// wrapper and not an enum (compared by identity above).
func isValueEqualityTy(c: in LCtx, t: in Ty): Bool {
  match t {
    case TNamed(sym, _) -> match distinctRepOf(c.env, sym) {
      case Some(_) -> false
      case None -> match jvmTyOf(c.env, t) {
        case Some(JRef(_)) -> not isEnumTy(c, t)
        case _ -> false
      }
    }
    // An array (typed or a list) and a tuple are compared element by element by the helper, as the AST lowering has it.
    case TArray(_, _) -> true
    case TTuple(_) -> true
    // A value of a type parameter is an `Object` the helper compares by its own `equals` (D1022).
    case TParam(_, index) -> index >= 0
    case _ -> false
  }
}

/// Whether `t` is `String?`: a host call's string result, or a value declared nullable.
func isNullableStringTy(t: in Ty): Bool {
  match t {
    case TNullable(inner) -> isStringTy(inner)
    case _ -> false
  }
}

/// `==` and `!=` where an operand is `String?` (the checker admits the other only as `String?` too): `java.util.Objects.equals`, which treats `null` as
/// equal to itself and to nothing else.  False when the operands are not of that shape or the operator is an ordering, which stay on the AST path.
func lowerNullableStringEquality(c: in LCtx, vals: in List[TExpr], op: in IntrinsicOp): Bool {
  if vals.count != 2 {
    return false
  }
  val l = vals[0].ty
  val r = vals[1].ty
  val oneNullable = isNullableStringTy(l) or isNullableStringTy(r)
  val bothStrings = (isStringTy(l) or isNullableStringTy(l)) and (isStringTy(r) or isNullableStringTy(r))
  if not (oneNullable and bothStrings) {
    return false
  }
  val negate = match op { case IoEq -> false; case IoNeq -> true; case _ -> return false }
  lowerExpr(c, vals[0])
  lowerExpr(c, vals[1])
  emit(
    c,
    LInvokestatic(owner = "java/util/Objects", name = "equals", params = [objectJvm(), objectJvm()], ret = JBoolean)
  )
  if negate {
    emit(c, LIconst(v = 1))
    emit(c, LIxor)
  }
  true
}

func lowerBinary(c: in LCtx, vals: in List[TExpr], op: in IntrinsicOp, compare: in Bool): Unit {
  if vals.count != 2 {
    fail(c, "a malformed binary operator")
    return
  }
  if compare and lowerNullableStringEquality(c, vals, op) {
    return
  }
  // `+` with a `String?` operand appends the text `null` for an absent one, as `StringBuilder.append(String)` does on the AST path.
  match op {
    case IoAdd -> if (isNullableStringTy(vals[0].ty) or isNullableStringTy(vals[1].ty)) and (isStringTy(vals[0].ty) or isNullableStringTy(vals[0].ty)) and (isStringTy(vals[1].ty) or isNullableStringTy(vals[1].ty)) {
      var oi = 0
      while oi < 2 {
        lowerExpr(c, vals[oi])
        if isNullableStringTy(vals[oi].ty) {
          emit(c, LInvokestatic(owner = "java/lang/String", name = "valueOf", params = [objectJvm()], ret = stringJvm()))
        }
        oi = oi + 1
      }
      concatStrings(c)
      return
    }
    case _ -> ()
  }
  if isStringTy(vals[0].ty) {
    if not isStringTy(vals[1].ty) {
      // `s + c` appends the character: `String.valueOf(char)`, then the concatenation.
      match (vals[1].ty, op) {
        case (TPrim(TPChar), IoAdd) -> {
          lowerExpr(c, vals[0])
          lowerExpr(c, vals[1])
          emit(c, LInvokestatic(owner = "java/lang/String", name = "valueOf", params = [JChar], ret = stringJvm()))
          concatStrings(c)
          return
        }
        // `s + n` appends the operand as `toString` renders it (an `Int`, `Long`, `Bool`, unsigned value, `Byte` or floating value).
        case (_, IoAdd) -> if isScalarStringOperand(vals[1].ty) or isDistinctScalarOperand(c, vals[1].ty) {
          lowerExpr(c, vals[0])
          lowerToStringValue(c, vals[1])
          concatStrings(c)
          return
        }
        case _ -> ()
      }
      fail(c, "a String operator with an operand of type " + showTy(c.env, vals[1].ty))
      return
    }
    lowerExpr(c, vals[0])
    lowerExpr(c, vals[1])
    match op {
      case IoAdd -> concatStrings(c)
      case _ -> if compare { lowerStringCompare(c, op) } else { fail(c, "a String operator") }
    }
    return
  }
  if isEnumTy(c, vals[0].ty) {
    lowerExpr(c, vals[0])
    lowerExpr(c, vals[1])
    match op {
      case IoEq -> lowerRefEquality(c, true)
      case IoNeq -> lowerRefEquality(c, false)
      case _ -> fail(c, "an ordering of enum values")
    }
    return
  }
  // `==` and `!=` of two slices compare the slices themselves (the same array), as the AST lowering does (#8218).
  match (vals[0].ty, vals[1].ty, op) {
    case (TSlice(_), TSlice(_), IoEq) -> {
      lowerExpr(c, vals[0])
      lowerExpr(c, vals[1])
      lowerRefEquality(c, true)
      return
    }
    case (TSlice(_), TSlice(_), IoNeq) -> {
      lowerExpr(c, vals[0])
      lowerExpr(c, vals[1])
      lowerRefEquality(c, false)
      return
    }
    case _ -> ()
  }
  // `==` and `!=` of two host values is the null-safe `__lyricKeyEq`, as the AST lowering has it (Lyric `==` is value equality).
  match (vals[0].ty, vals[1].ty, op) {
    case (TExtern(_), TExtern(_), IoEq) -> {
      lowerHostEquality(c, vals, false)
      return
    }
    case (TExtern(_), TExtern(_), IoNeq) -> {
      lowerHostEquality(c, vals, true)
      return
    }
    // A record, union or option is compared by value through the same helper (Lyric `==` is value equality on every reference
    // type, as the AST lowering has it); a distinct or range type is a wrapper this does not compare.
    case (_, _, IoEq) -> if isValueEqualityTy(c, vals[0].ty) and isValueEqualityTy(c, vals[1].ty) {
      lowerHostEquality(c, vals, false)
      return
    }
    case (_, _, IoNeq) -> if isValueEqualityTy(c, vals[0].ty) and isValueEqualityTy(c, vals[1].ty) {
      lowerHostEquality(c, vals, true)
      return
    }
    case _ -> ()
  }
  match vals[0].ty {
    case TPrim(TPByte) -> {
      // The operands are the unsigned values (a `Byte` read is masked), so an `int` comparison orders them.
      lowerExpr(c, vals[0])
      maskUnsignedByte(c)
      lowerExpr(c, vals[1])
      maskUnsignedByte(c)
      if compare {
        lowerCompare(c, TPInt, op)
      } else {
        lowerByteArith(c, op)
      }
      return
    }
    case _ -> ()
  }
  // An operator on two values of one distinct type works on the values they wrap, whatever their type; a derived arithmetic result is
  // wrapped again through the type's `from`, which checks the range (language reference section 2.3, D1252, D1691).
  match distinctOperand(c, vals[0].ty) {
    case Some((sym, d)) -> if tyEq(vals[0].ty, vals[1].ty) {
      val inner: List[TExpr] = newList()
      for v in vals {
        inner.add(
          TExpr(
            id = v.id,
            ty = scalarRepresentation(d.underTy),
            span = v.span,
            kind = XConvert(kind = CvUnwrapDistinct(sym), inner = v)
          )
        )
      }
      lowerBinary(c, inner, op, compare)
      if not compare {
        emit(c, LInvokestatic(owner = d.cls, name = "from", params = [d.under], ret = JRef(className = d.cls)))
      }
      return
    }
    case None -> ()
  }
  if not compare {
    match derivedRecordOperand(c, vals[0].ty) {
      case Some(info) -> if tyEq(vals[0].ty, vals[1].ty) { lowerRecordArith(c, vals, info, op); return }
      case None -> ()
    }
  }
  // A comparison of operands of an integer range type compares the underlying integers: its result is a `Bool`, so no range is left to
  // check.  The builder already gives arithmetic on such an operand the underlying type (D1281), so it needs no peeling here (D1305).
  val operandTy = if compare { unrefinedInt(vals[0].ty) } else { vals[0].ty }
  val k = match primOf(c, operandTy, "an operator") { case Some(k) -> k; case None -> return }
  // The builder types a conversion method of a distinct value (`id.toLong()`) from its context, so a node's type can differ from the
  // value the lowering leaves on the stack; such an operand keeps the function on the AST path.
  for v in vals {
    if not stackMatchesNode(c, v) {
      fail(c, "an operand whose type " + showTy(c.env, v.ty) + " is not the value it yields")
      return
    }
  }
  lowerExpr(c, vals[0])
  lowerExpr(c, vals[1])
  if compare {
    lowerCompare(c, k, op)
  } else {
    lowerArithOp(c, k, op)
  }
}

/// The layout of the record type `t` an arithmetic operator may be derived for (`@derive(Add, Sub)`: a homogeneous numeric record, which is
/// not applied to type arguments).
func derivedRecordOperand(c: in LCtx, t: in Ty): Option[RecInfo] {
  match t {
    case TNamed(sym, args) -> if args.count > 0 {
      None
    } else {
      match recordClassOf(c.env, sym) {
        case None -> None
        case Some(cls) -> match c.env.lookups.layout(cls) {
          case Some(fields) -> Some(value = RecInfo(cls = cls, fields = fields, applied = false))
          case None -> None
        }
      }
    }
    case _ -> None
  }
}

/// `a op b` of a record with a derived operator: a new record whose every field is the operator applied to the fields of the operands, in
/// the layout's order (language reference: component-wise).
func lowerRecordArith(c: in LCtx, vals: in List[TExpr], info: in RecInfo, op: in IntrinsicOp): Unit {
  val recTy = JRef(className = info.cls)
  val a = allocTemp(c, recTy)
  val b = allocTemp(c, recTy)
  lowerExpr(c, vals[0])
  emitStore(c, a, recTy)
  lowerExpr(c, vals[1])
  emitStore(c, b, recTy)
  emitRecordArith(c, vals[0].ty, info, a, b, op)
}

/// The record in local `a` combined component-wise with the one in `b`, left on the stack.
func emitRecordArith(c: in LCtx, t: in Ty, info: in RecInfo, a: in Int, b: in Int, op: in IntrinsicOp): Unit {
  val recTy = JRef(className = info.cls)
  val kinds: List[TPrimKind] = newList()
  var i = 0
  while i < info.fields.count {
    match declaredFieldTy(c, t, i) {
      case Some(TPrim(k)) -> match k {
        case TPInt -> kinds.add(k)
        case TPLong -> kinds.add(k)
        case TPDouble -> kinds.add(k)
        case TPFloat -> kinds.add(k)
        case _ -> {
          fail(c, "a derived operator on a record with a field of type " + primKindName(k))
          return
        }
      }
      case _ -> {
        fail(c, "a derived operator on " + showTy(c.env, t))
        return
      }
    }
    i = i + 1
  }
  // Each field is computed into a local first: a checked operator branches, and a branch cannot meet an uninitialised `new` on the stack.
  val results: List[Int] = newList()
  val ctor: List[JvmType] = newList()
  i = 0
  while i < info.fields.count {
    val fld = info.fields[i]
    emitLoad(c, a, recTy)
    emit(c, LGetfield(owner = info.cls, name = fld.name, t = fld.ty))
    emitLoad(c, b, recTy)
    emit(c, LGetfield(owner = info.cls, name = fld.name, t = fld.ty))
    lowerArithOp(c, kinds[i], op)
    val slot = allocTemp(c, fld.ty)
    emitStore(c, slot, fld.ty)
    results.add(slot)
    ctor.add(fld.ty)
    i = i + 1
  }
  emit(c, LNew(className = info.cls))
  emit(c, LDup)
  i = 0
  while i < info.fields.count {
    emitLoad(c, results[i], info.fields[i].ty)
    i = i + 1
  }
  emit(c, LInvokespecial(owner = info.cls, name = "<init>", params = ctor, ret = JVoid))
}

/// The operator a compound assignment applies.  A plain assignment (`AkSet`) is not one: it reaches no caller of this.
func compoundOperator(op: in AssignKind): IntrinsicOp {
  match op {
    case AkAdd -> IoAdd
    case AkSub -> IoSub
    case AkMul -> IoMul
    case AkDiv -> IoDiv
    case AkMod -> IoMod
    case AkSet -> panic("Jvm.TirLower: a plain assignment is not a compound operator")
  }
}

/// The symbol and the wrapper of `t` when it is a distinct or range type.
func distinctOperand(c: in LCtx, t: in Ty): Option[(SymbolId, DistinctRep)] {
  match t {
    case TNamed(sym, args) -> if args.count == 0 {
      match distinctRepOf(c.env, sym) {
        case Some(d) -> Some(value = (sym, d))
        case None -> None
      }
    } else {
      None
    }
    case _ -> None
  }
}

/// Whether the value `e` leaves on the stack has the JVM type its node says: an unwrap of a distinct type yields the wrapper's `$value()`,
/// the type of its underlying value, and an unrefine moves no bits.
func stackMatchesNode(c: in LCtx, e: in TExpr): Bool {
  match e.kind {
    case XConvert(CvUnwrapDistinct(sym), _) -> match distinctRepOf(c.env, sym) {
      case Some(d) -> match jvmTyOf(c.env, e.ty) {
        case Some(want) -> typeDescriptor(want) ==
          typeDescriptor(d.under)
        case None -> true
      }
      case None -> true
    }
    case XConvert(CvUnrefine, inner) -> match (jvmTyOf(c.env, e.ty), jvmTyOf(c.env, inner.ty)) {
      case (Some(want), Some(have)) -> typeDescriptor(want) == typeDescriptor(have) and
        stackMatchesNode(c, inner)
      case _ -> true
    }
    case _ -> true
  }
}

/// The function registered as `plain` (or, overloaded, `plain@<argCount>`) taking `argCount` parameters.
func calleeByNameAt(c: in LCtx, plain: in String, argCount: in Int): Option[TirCallee] {
  val byArity = match c.env.lookups.callee(plain + "@" + toString(argCount)) {
    case Some(cl) -> if cl.params.count == argCount { Some(value = cl) } else { None }
    case None -> None
  }
  match byArity {
    case Some(cl) -> Some(value = cl)
    case None -> match c.env.lookups.callee(plain) {
      case Some(cl) -> if cl.params.count == argCount { Some(value = cl) } else { None }
      case None -> None
    }
  }
}

/// A function of the unit's own package under `n.name` or, for an instance at a type of another package, `n.altName`.
func calleeByName(c: in LCtx, prefix: in String, n: in TirFnName, argCount: in Int): Option[TirCallee] {
  if n.isInstance {
    return instanceCalleeAmong(c.env.lookups, prefix, n, argCount, c.env.sharedInstanceNames.containsKey(n.name))
  }
  val first = match c.env.lookups.callee(prefix + n.name) {
    case Some(cl) -> if cl.params.count == argCount { Some(value = cl) } else { None }
    case None -> None
  }
  match first {
    case Some(cl) -> Some(value = cl)
    case None -> if n.altName != n.name {
      match c.env.lookups.callee(prefix + n.altName) {
        case Some(cl) -> if cl.params.count == argCount { Some(value = cl) } else { None }
        case None -> None
      }
    } else {
      None
    }
  }
}

/// The prefix of the structural-equality function of a record (`Lyric.Tir.Build.buildRecordEqFn`, D888).
func eqFnPrefix(): String {
  "__lyric_eq_"
}

/// Whether `name` is the structural-equality function of a record or of an instance of a generic record.
func isEqFnName(name: in String): Bool {
  Str.startsWith(name, eqFnPrefix())
}

/// The class of the record the equality function `name` of package `pkg` compares, when it is a plain record class of the package with
/// a layout.  `Tir.Mono` also makes equality functions of the instances of a generic record (`__lyric_eq_Box__Int_412`): the AST
/// lowering has no class of that name (one `Box` class serves every instance), so those answer `None` and keep the fallback.
func eqFnRecordClass(lookups: in TirLookups, pkg: in String, name: in String): Option[String] {
  if not isEqFnName(name) {
    return None
  }
  val prefixLen = eqFnPrefix().length
  val cls = dottedToPath(pkg) + "/" + Str.substring(name, prefixLen, name.length - prefixLen)
  match lookups.layout(cls) {
    case Some(_) -> Some(value = cls)
    case None -> None
  }
}

/// The call of the equality function `Pkg::__lyric_eq_Name(Name,Name)` of a record of the unit's own package: a static method of the
/// package's class over the record's class (`Pkg/Name`), answering a `boolean`.
func eqFnCallee(lookups: in TirLookups, n: in TirFnName): Option[TirCallee] {
  match eqFnRecordClass(lookups, n.pkg, n.name) {
    case None -> None
    case Some(cls) -> Some(
      value = TirCallee(
        owner = dottedToPath(n.pkg),
        name = n.name,
        params = [JRef(className = cls), JRef(className = cls)],
        ret = JBoolean
      )
    )
  }
}

/// An instance of a generic async generator the typed IR made (`each[Pt]`): the generator class's name and parts, which the code generator
/// emits as it does a declared generator's (D1125, docs/70 phase 4b part 21).
pub record TirGeneratorInstance {
  method: String
  genClass: String
  params: List[LGenParam]
  elem: JvmType
  insns: List[LInsn]
}

/// The demanded instance `f` (named `n`, JVM method name `jn`) of a generic async generator lowered from the typed IR: its generator class's
/// parts, or the reason it has none.  The instance has no AST copy when the AST monomorphiser is skipped.
func lowerGeneratorInstance(
  env: in TirLowerEnv, f: in TFnDecl, n: in TirFnName, jn: in String
): Result[TirGeneratorInstance, String] {
  val ps: List[LGenParam] = newList()
  val tys: List[JvmType] = newList()
  for p in f.params {
    match jvmTyOf(env, p.local.ty) {
      case Some(t) -> {
        ps.add(LGenParam(paramName = p.local.name, paramType = t))
        tys.add(t)
      }
      case None -> return Err(error = "a generator parameter of type " + showTy(env, p.local.ty))
    }
  }
  val el = match jvmTyOf(env, f.ret) {
    case Some(t) -> t
    case None -> return Err(error = "a generator of " + showTy(env, f.ret))
  }
  val genClass = dottedToPath(env.pkg) + "$" + jn + "$Gen"
  match lowerTirGeneratorBody(env, f, genClass, tys, el) {
    case Err(fb) -> Err(error = fb.reason)
    case Ok(insns) -> Ok(
      value = TirGeneratorInstance(
        method = jn,
        genClass = genClass,
        params = ps,
        elem = el,
        insns = insns
      )
    )
  }
}

/// The factory of the generator instance `sym`: the static method `tirOnlyFunctions` emits into the class of the unit that calls it, beside the
/// generator class, answering the `Iterable` a `for` loop iterates.
func generatorInstanceCallee(c: in LCtx, sym: in SymbolId): Option[TirCallee] {
  if not c.env.bodiedInstances.containsKey(sym.id) {
    return None
  }
  val sig = match mapGet(c.env.entries, sym.id) {
    case Some(en) -> match en.sig { case Some(sg) -> sg; case None -> return None }
    case None -> return None
  }
  match keyOfSym(c.env, sym) {
    case Some(key) -> match tirTopLevelFn(key) {
      case Some(n) -> if n.isInstance and not isErasedInstance(n) {
        val ps: List[JvmType] = newList()
        for p in sig.params {
          match jvmTyOf(c.env, p.ty) {
            case Some(t) -> ps.add(t)
            case None -> return None
          }
        }
        c.env.demanded.add(sym.id, true)
        Some(value = TirCallee(owner = dottedToPath(c.env.pkg), name = erasedInstanceName(n), params = ps, ret = objectJvm()))
      } else {
        None
      }
      case None -> None
    }
    case None -> None
  }
}

/// The demanded closed instance `f` of a generic: lowered into `res` as a function, or as a generator class into `env.generatorInstances`;
/// the reason it could not be is in the census.
func lowerDemandedInstance(
  unit: in TirUnitInput,
  env: in TirLowerEnv,
  f: in TFnDecl,
  n: in TirFnName,
  jn: in String,
  res: in List[LFunc],
  emittedNames: in Map[String, Bool],
): Unit {
  if f.isGenerator {
    match lowerGeneratorInstance(env, f, n, jn) {
      case Err(why) -> unit.census.fallbacks.add(n.head + ": " + why)
      case Ok(gi) -> {
        unit.census.lowered.add(n.head)
        env.generatorInstances.add(gi)
      }
    }
    return
  }
  match lowerTirFunction(env, f, jn) {
    case Err(fb) -> unit.census.fallbacks.add(n.head + ": " + fb.reason)
    case Ok(lf) -> {
      unit.census.lowered.add(n.head)
      addOnce(res, emittedNames, lf)
    }
  }
}

/// Adds the instance's method unless one of the same name and descriptor is already emitted: two symbols of one instance (the declaring
/// package's checker and the consumer's, D1371) are one method, while overloads that differ in arity or result type are several.
func addOnce(res: in List[LFunc], emittedNames: in Map[String, Bool], lf: in LFunc): Unit {
  val key = lf.name + buildDescriptor(lf.params, lf.ret)
  if not emittedNames.containsKey(key) {
    emittedNames.add(key, true)
    res.add(lf)
  }
}

/// The functions of the unit that only the TIR has (the equality functions of records, `__lyric_eq_<Record>`), lowered from the unit's
/// TIR under their own names: the code generator's function list is the AST's, which never had them.  The function of a generic record
/// and those of its instances are not emitted (`eqFnRecordClass`); one that does not lower is counted with its reason.
pub func tirOnlyFunctions(unit: in TirUnitInput, env: in TirLowerEnv): List[LFunc] {
  val res: List[LFunc] = newList()
  val claimed: Map[String, String] = newMap()
  val emittedNames: Map[String, Bool] = newMap()
  for f in unit.pkg.funcs {
    match mapGet(unit.names, f.sym.id) {
      case Some(key) -> match tirTopLevelFn(key) {
        // The instance branch is first: an equality function is never an instance, so the two do not overlap.
        case Some(n) -> if n.pkg == env.pkg and n.isInstance and not f.isGenerator and f.typeParams.count == 0 and isSome(f.body) and isErasedInstance(n) and not instanceMentionsForeignPackage(n) {
          match claimInstanceName(claimed, n) {
            case None -> unit.census.fallbacks.add(n.head + ": " + instanceNameClash(n))
            case Some(jn) -> match lowerTirFunction(env, f, jn) {
              case Err(fb) -> unit.census.fallbacks.add(n.head + ": " + fb.reason)
              case Ok(lf) -> {
                unit.census.lowered.add(n.head)
                addOnce(res, emittedNames, lf)
              }
            }
          }
        } else if n.pkg == env.pkg and not n.isInstance and f.typeParams.count == 0 and f.params.count == 2 and isSome(eqFnRecordClass(env.lookups, env.pkg, n.name)) {
          match lowerTirFunction(env, f, n.name) {
            case Err(fb) -> unit.census.fallbacks.add(n.name + ": " + fb.reason)
            case Ok(lf) -> {
              unit.census.lowered.add(n.name)
              res.add(lf)
            }
          }
        }
        case None -> ()
      }
      case None -> ()
    }
  }
  // The closed instances a call needed and no AST copy stood for, in this unit's class: lowering one may need another, so repeat until none is new.
  val done: Map[Int, Bool] = newMap()
  var progress = true
  while progress {
    progress = false
    for f in unit.pkg.funcs {
      if env.demanded.containsKey(f.sym.id) and not done.containsKey(f.sym.id) {
        done.add(f.sym.id, true)
        match mapGet(unit.names, f.sym.id) {
          case Some(key) -> match tirTopLevelFn(key) {
            case Some(n) -> {
              progress = true
              match claimInstanceName(claimed, n) {
                case None -> unit.census.fallbacks.add(n.head + ": " + instanceNameClash(n))
                case Some(jn) -> lowerDemandedInstance(unit, env, f, n, jn, res, emittedNames)
              }
            }
            case None -> ()
          }
          case None -> ()
        }
      }
    }
  }
  res
}

/// Every name the AST path may give the instance written `head`: the base, then each type argument in any of its spellings
/// (`astTypeSpellings`), `__`-separated; `astInstanceName` of the head when an argument has none.
func astNameVariants(head: in String): List[String] {
  val res: List[String] = newList()
  match Str.indexOf(head, "[") {
    case None -> res.add(head)
    case Some(open) -> {
      if not Str.endsWith(head, "]") {
        res.add(head)
        return res
      }
      var combos: List[String] = newList()
      combos.add(Str.substring(head, 0, open))
      for part in splitTopLevel(Str.substring(head, open + 1, head.length - open - 2)) {
        val vs = astTypeSpellings(part)
        if vs.count == 0 {
          res.add(astInstanceName(head))
          return res
        }
        val next: List[String] = newList()
        for c in combos {
          for v in vs {
            if next.count < 512 {
              next.add(c + "__" + v)
            }
          }
        }
        combos = next
      }
      for c in combos {
        res.add(c)
      }
    }
  }
  res
}

/// The AST copy a call of the instance `n` links to: the registered function under one of the instance's names that takes `argCount`
/// parameters, and when the AST has several (one short name for one type and a package-qualified one for another of that name) the
/// most qualified, since the short copy may be another type's.  `shortShared`: the short name is also another instance's of the unit,
/// so it is not used.
func instanceCalleeAmong(
  lookups: in TirLookups,
  prefix: in String,
  n: in TirFnName,
  argCount: in Int,
  shortShared: in Bool,
): Option[TirCallee] {
  // The AST names a copy by the whole package path of each type argument (`Lyric.Tir.Mono`, #9879): that name is the instance's own.
  match lookups.callee(prefix + n.fullName + "@" + toString(argCount)) {
    case Some(cl) -> if cl.params.count == argCount { return Some(value = cl) }
    case None -> ()
  }
  match lookups.callee(prefix + n.fullName) {
    case Some(cl) -> if cl.params.count == argCount { return Some(value = cl) }
    case None -> ()
  }
  match lookups.callee(prefix + withInAlias(n, n.fullName)) {
    case Some(cl) -> if cl.params.count == argCount { return Some(value = cl) }
    case None -> ()
  }
  // A call whose type arguments the checker did not record keeps the spelling `Lyric.Tir.Mono` inferred, which may be shorter: the
  // most qualified registered name among the spellings the AST gives the instance.
  var best: Option[TirCallee] = None
  var bestLen = 0 - 1
  val spellings: List[String] = newList()
  for nm0 in astNameVariants(n.head) {
    spellings.add(nm0)
    spellings.add(withInAlias(n, nm0))
  }
  for nm in spellings {
    if not (shortShared and nm == n.name) {
      // An overloaded name is registered once per arity (`name@2`) besides the plain key the first overload won.
      val found = match lookups.callee(prefix + nm + "@" + toString(argCount)) {
        case Some(cl) -> Some(value = cl)
        case None -> lookups.callee(prefix + nm)
      }
      match found {
        case Some(cl) -> {
          if cl.params.count == argCount and nm.length > bestLen {
            best = Some(value = cl)
            bestLen = nm.length
          }
        }
        case None -> ()
      }
    }
  }
  best
}

/// An instance `Tir.Mono` made of a free generic at the type parameters of a generic type's member (`ident[param(Pkg::Box,0)]`, D1360):
/// the erased copy that member's body calls.  The AST path never had one, so the unit emits it from the TIR under `erasedInstanceName`.
func isErasedInstance(n: in TirFnName): Bool {
  n.isInstance and Str.contains(n.head, "param(")
}

/// The JVM method name of an erased instance: its whole key's head with every character outside `[A-Za-z0-9]` written `_`, so two
/// owners' parameters (`param(Pkg::Box,0)`, `param(Pkg::Other,0)`) give two names.
func erasedInstanceName(n: in TirFnName): String {
  var res = "__erased_"
  var i = 0
  while i < n.head.length {
    res = res + (if isAlnumChar(n.head[i]) { Str.substring(n.head, i, 1) } else { "_" })
    i = i + 1
  }
  res
}

/// The JVM method name of the instance `n`, claimed in `claimed` (name to the head that holds it): None when another head already holds
/// the name, since `erasedInstanceName` writes every character outside `[A-Za-z0-9]` as `_` and two heads can reach one name, which would
/// otherwise emit two methods of one name and descriptor.
pub func claimInstanceName(claimed: in Map[String, String], n: in TirFnName): Option[String] {
  val jn = erasedInstanceName(n)
  match mapGet(claimed, jn) {
    case Some(head) -> if head == n.head { Some(value = jn) } else { None }
    case None -> {
      claimed.add(jn, n.head)
      Some(value = jn)
    }
  }
}

func instanceNameClash(n: in TirFnName): String {
  "the JVM method name of this instance, " + erasedInstanceName(n) + ", is also that of another instance"
}

/// How the erased instance `sym` is called: a static method of the class of the package that declares the generic (that package's unit emits it,
/// `tirOnlyFunctions`), typed from its signature, which every unit holds (the instances' symbols are merged into each).  A signature with a by-reference parameter or a type with no JVM form has no callee (the call keeps its fallback).
func erasedInstanceCallee(c: in LCtx, sym: in SymbolId, n: in TirFnName, owner: in String): Option[TirCallee] {
  sigCallee(c, sym, owner, erasedInstanceName(n))
}

/// A static method `owner.name` typed from the signature of `sym`.
func sigCallee(c: in LCtx, sym: in SymbolId, owner: in String, name: in String): Option[TirCallee] {
  val sig = match mapGet(c.env.entries, sym.id) {
    case Some(en) -> match en.sig { case Some(sg) -> sg; case None -> return None }
    case None -> return None
  }
  val ps: List[JvmType] = newList()
  for p in sig.params {
    match jvmTyOf(c.env, p.ty) {
      case Some(t) -> match p.mode {
        // A `Unit` parameter is an `Object` holding `null` in the descriptor (D271), as the instance's own lowering declares it.
        case TMIn -> ps.add(match t { case JVoid -> objectJvm(); case _ -> t })
        // An `out` or `inout` parameter of a closed instance is the `Lyric$Ref$<K>` of its place's type, as the instance's own lowering
        // declares it (`refParams`).
        case _ -> if isSome(refKindOf(t)) { ps.add(JRef(className = refIfaceOf(t))) } else { return None }
      }
      case None -> return None
    }
  }
  match jvmTyOf(c.env, sig.ret) {
    case Some(r) -> Some(value = TirCallee(owner = owner, name = name, params = ps, ret = r))
    case None -> None
  }
}

func isGenericFn(c: in LCtx, sym: in SymbolId): Bool {
  match mapGet(c.env.entries, sym.id) {
    case Some(en) -> en.typeParamCount > 0
    case None -> false
  }
}

/// The callee of `sym` the AST path registered, or the erased instance `Tir.Mono` made at a member's type parameters (D1360).
func calleeFor(c: in LCtx, sym: in SymbolId, argCount: in Int): Option[TirCallee] {
  calleeForAst(c, sym, argCount)
}

/// The wrapper of the generic `@externTarget` function an instance stands for: the generic is declared once and emitted as one erased method
/// of its package's class, so a call of any of its instances is a call of that method (D1304 stage 3, D1396).
func hostInstanceCallee(c: in LCtx, sym: in SymbolId, argCount: in Int): Option[TirCallee] {
  if not c.env.hostInstances.containsKey(sym.id) {
    return None
  }
  match keyOfSym(c.env, sym) {
    case Some(key) -> match tirTopLevelFn(key) {
      case Some(n) -> calleeByNameAt(c, dottedToPath(n.pkg) + "/" + n.base, argCount)
      case None -> None
    }
    case None -> None
  }
}

/// Whether `n`'s key mentions a type of a package other than its own (`Storage::StorageBucket` in `unwrapResult[Storage::StorageBucket,...]`):
/// the declaring unit cannot lower such an instance, whose AST copy lives in the package of the call.  A `param(...)` is not a type of a package.
func instanceMentionsForeignPackage(n: in TirFnName): Bool {
  var text = ""
  var depth = 0
  var i = 0
  while i < n.head.length {
    if depth == 0 and Str.startsWith(Str.substring(n.head, i), "param(") {
      depth = 1
      i = i + 6
    } else if depth > 0 {
      if n.head[i] == '(' {
        depth = depth + 1
      } else if n.head[i] == ')' {
        depth = depth - 1
      }
      i = i + 1
    } else {
      text = text + Str.substring(n.head, i, 1)
      i = i + 1
    }
  }
  for tok in splitOnDelimiters(text) {
    match Str.indexOf(tok, "::") {
      case Some(ix) -> if Str.substring(tok, 0, ix) != n.pkg { return true }
      case None -> ()
    }
  }
  false
}

/// `s` split at every character that cannot be part of a qualified type name.
func splitOnDelimiters(s: in String): List[String] {
  val parts: List[String] = newList()
  var cur = ""
  var i = 0
  while i < s.length {
    val ch = s[i]
    if isAlnumChar(ch) or ch == ':' or ch == '.' or ch == '_' {
      cur = cur + Str.substring(s, i, 1)
    } else {
      if cur.length > 0 {
        parts.add(cur)
      }
      cur = ""
    }
    i = i + 1
  }
  if cur.length > 0 {
    parts.add(cur)
  }
  parts
}

/// The closed instance of a generic that no AST copy stands for, called when every other lookup failed (a call in the operand of a `?`, an
/// instance at another package's types): the unit emits it from the typed IR into its own class when the call needs it (`tirOnlyFunctions`).  An
/// instance with no body to emit (a host function) is not one, and an overloaded set is the AST path's (D1368).
func closedInstanceFallback(c: in LCtx, sym: in SymbolId, argCount: in Int): Option[TirCallee] {
  if not c.env.bodiedInstances.containsKey(sym.id) {
    return None
  }
  match keyOfSym(c.env, sym) {
    case Some(key) -> match tirTopLevelFn(key) {
      case Some(n) -> if (isShowHelper(n) and n.pkg == c.env.pkg) or (n.isInstance and not isErasedInstance(n) and not c.env.overloadedFns.containsKey(n.base)) {
        match erasedInstanceCallee(c, sym, n, dottedToPath(c.env.pkg)) {
          case Some(cl) -> {
            c.env.demanded.add(sym.id, true)
            Some(value = cl)
          }
          case None -> None
        }
      } else {
        None
      }
      case None -> None
    }
    case None -> None
  }
}

func calleeForAst(c: in LCtx, sym: in SymbolId, argCount: in Int): Option[TirCallee] {
  if c.env.instMembers.containsKey(sym.id) {
    return typeInstMemberCallee(c, sym)
  }
  match mapGet(c.env.callees, sym.id) {
    case Some(cl) -> Some(value = cl)
    case None -> match keyOfSym(c.env, sym) {
      case None -> None
      case Some(key) -> match tirTopLevelFn(key) {
        case None -> match tirMethodKey(key) {
          case None -> None
          case Some(m) -> {
            val mk = m.pkg + "::" + m.owner + "::" + m.name
            // Overloads of one name differing in parameter count are registered once per count (`Owner#name/<count>`); two of the
            // same count cannot be told apart by the key.
            val overloaded = c.env.dupMethods.containsKey(mk)
            if overloaded and c.env.dupMethods.containsKey(mk + "/" + toString(m.arity)) {
              None
            } else {
              val at = dottedToPath(m.pkg) + "/" + m.owner + "#" + m.name
              val first = c.env.lookups.method(if overloaded { at + "/" + toString(m.arity - 1) } else { at })
              match first {
                case Some(cl) -> if cl.params.count + 1 == argCount { return Some(value = cl) }
                case None -> ()
              }
              // A method of another package overloaded by parameter count: the unit that calls it does not know the package's names (`dupMethods`
              // is its own), but the registry holds each overload under `Owner#name/<count>` (D1261), so the one with the call's count is found.
              if not overloaded {
                match c.env.lookups.method(at + "/" + toString(m.arity - 1)) {
                  case Some(cl) -> if cl.params.count + 1 == argCount { return Some(value = cl) }
                  case None -> ()
                }
              }
              // The member of an `impl` of a host interface is written without a `self` parameter (the interface is not Lyric's),
              // so its key counts the declared parameters only and the registry's `/<count>` is the key's own count (D1301).
              if overloaded and m.isImpl {
                match c.env.lookups.method(at + "/" + toString(m.arity)) {
                  case Some(cl) -> if cl.params.count + 1 == argCount { return Some(value = cl) }
                  case None -> ()
                }
              }
              None
            }
          }
        }
        case Some(n) -> if isErasedInstance(n) and not instanceMentionsForeignPackage(n) {
          erasedInstanceCallee(c, sym, n, dottedToPath(n.pkg))
        } else if n.pkg == c.env.pkg and n.arity == 2 and not n.isInstance and isEqFnName(n.name) {
          // The structural `==` of a record is a function only the TIR has (the AST path compares in place): the unit emits it from the
          // TIR (`tirOnlyFunctions`) as a static method of its package's class.  One of another package's records keeps the fallback,
          // as nothing here knows that its owner emitted it; one of a generic record's instances has no class (`eqFnRecordClass`).
          eqFnCallee(c.env.lookups, n)
        } else if n.pkg == c.env.pkg {
          // A function of the unit that the TIR does not declare (a C function bound with `extern func`) is linked by its name.
          if c.env.declared.containsKey(n.name) {
            if c.env.overloadedFns.containsKey(n.name) and not c.env.overloadedFns.containsKey(n.name + "/" + toString(n.arity)) {
              calleeByNameAt(c, dottedToPath(n.pkg) + "/" + n.name, argCount)
            } else {
              None
            }
          } else {
            match calleeByName(c, dottedToPath(n.pkg) + "/", n, argCount) {
              case Some(cl) -> Some(value = cl)
              case None -> None
            }
          }
        } else {
          // An overloaded function is registered once per arity (`Std/String/substring@3`) besides the plain key the
          // first overload won.
          val prefix = dottedToPath(n.pkg) + "/"
          // The AST lowering emits the specialisation of another package's generic in the package of the call, where
          // `Tir.Mono` placed the instance in the package that declares the generic (D1001): the AST copy is the one linked.
          val ownCopy = if n.isInstance { calleeByName(c, dottedToPath(c.env.pkg) + "/", n, argCount) } else { None }
          if isSome(ownCopy) {
            return ownCopy
          }
          if n.isInstance {
            return instanceCalleeAmong(c.env.lookups, prefix, n, argCount, c.env.sharedInstanceNames.containsKey(n.name))
          }
          val byName = calleeByNameAt(c, prefix + n.name, argCount)
          val found = match byName {
            case Some(cl) -> Some(value = cl)
            case None -> if n.altName != n.name { calleeByNameAt(c, prefix + n.altName, argCount) } else { None }
          }
          // A function of a restored package is bound by the linkage table of its interface (D1550).  A free generic has no
          // entry there (its package emits no method for it): the call site reports it by its key (D1548).
          match found {
            case Some(cl) -> if isGenericFn(c, sym) { found } else { restoredFuncCallee(c, n, cl, argCount) }
            case None -> None
          }
        }
      }
    }
  }
}

/// The instance of a generic function that is not the first of a same-package overload set: the AST path names it
/// `<base>__o<i>__<type arguments>` after its position `i` in the set, which the TIR key (`two[String](T,T)`) does not carry.  The
/// candidates are the registered functions of that name taking the call's argument count, in either the declaring package or the
/// package of the call: the only one, or among several the one whose parameter types are exactly the argument types.
func overloadInstanceCallee(c: in LCtx, sym: in SymbolId, args: in List[TArg]): Option[TirCallee] {
  match keyOfSym(c.env, sym) {
    case None -> None
    case Some(key) -> match tirTopLevelFn(key) {
      case None -> None
      case Some(n) -> {
        if not n.isInstance {
          return None
        }
        val prefixes = [dottedToPath(n.pkg) + "/", dottedToPath(c.env.pkg) + "/"]
        val names = [n.name, n.altName]
        val found: List[TirCallee] = newList()
        for prefix in prefixes {
          for nm in names {
            val tail = Str.substring(nm, n.base.length)
            match calleeByNameAt(c, prefix + nm, args.count) {
              case Some(cl) -> addDistinctCallee(found, cl)
              case None -> ()
            }
            var i = 1
            while i < 16 {
              match calleeByNameAt(c, prefix + n.base + "__o" + toString(i) + tail, args.count) {
                case Some(cl) -> addDistinctCallee(found, cl)
                case None -> ()
              }
              i = i + 1
            }
          }
        }
        if found.count == 1 {
          return Some(value = found[0])
        }
        // Overloads of one arity are told apart by their parameter types.
        val exact: List[TirCallee] = newList()
        for cl in found {
          if argsMatchParams(c, args, cl.params) {
            exact.add(cl)
          }
        }
        if exact.count > 0 {
          Some(value = exact[0])
        } else {
          None
        }
      }
    }
  }
}

/// Whether `declName` is the AST path's name for the instance `n` of a later overload (`two__o1__String` for `two[String]`).
func isOverloadOrdinalName(n: in TirFnName, declName: in String): Bool {
  if not n.isInstance or not Str.startsWith(declName, n.base + "__o") {
    return false
  }
  var i = n.base.length + 3
  val start = i
  while i < declName.length and declName[i] >= '0' and declName[i] <= '9' {
    i = i + 1
  }
  if i == start {
    return false
  }
  val rest = Str.substring(declName, i)
  rest == Str.substring(n.name, n.base.length) or rest == Str.substring(n.altName, n.base.length)
}

func addDistinctCallee(found: in List[TirCallee], cl: in TirCallee): Unit {
  for f in found {
    if f.owner == cl.owner and f.name == cl.name and f.params.count == cl.params.count {
      var same = true
      var i = 0
      while i < f.params.count {
        if typeDescriptor(f.params[i]) != typeDescriptor(cl.params[i]) {
          same = false
        }
        i = i + 1
      }
      if same {
        return
      }
    }
  }
  found.add(cl)
}

/// Whether every by-value argument has exactly the JVM type of the parameter at its position.
func argsMatchParams(c: in LCtx, args: in List[TArg], params: in List[JvmType]): Bool {
  var i = 0
  while i < args.count {
    match args[i] {
      case TArgIn(v) -> match exprJvmTy(c, v) {
        case Some(jt) -> if typeDescriptor(jt) != typeDescriptor(params[i]) { return false }
        case None -> return false
      }
      case _ -> return false
    }
    i = i + 1
  }
  true
}

/// Whether `body` writes the local `id`: assigns to it or passes it as an `out` or `inout` argument.
func bodyWritesLocal(body: in TExpr, id: in Int): Bool {
  val found: List[Bool] = newList()
  val w = newWalker(
    { e: TExpr ->
      match e.kind {
        case XAssign(place, _, _) -> {
          match place.kind {
            case PlLocal(l) -> if l.id == id { found.add(true) }
            case _ -> ()
          }
          None
        }
        case XCall(_, args) -> {
          for a in args {
            val pl = match a { case TArgOut(p) -> Some(value = p); case TArgInout(p) -> Some(value = p); case TArgIn(_) -> None }
            match pl {
              case Some(p) -> match p.kind { case PlLocal(l) -> if l.id == id { found.add(true) }; case _ -> () }
              case None -> ()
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
  found.count > 0
}

/// The locals the body passes as `out` or `inout` arguments, by local id, with the Lyric type of each place.
func byRefLocalsOf(body: in TExpr): Map[Int, Bool] {
  val found: Map[Int, Bool] = newMap()
  val w = newWalker(
    { e: TExpr ->
      match e.kind {
        case XCall(_, args) -> {
          for a in args {
            val pl = match a { case TArgOut(p) -> Some(value = p); case TArgInout(p) -> Some(value = p); case TArgIn(_) -> None }
            match pl {
              case Some(p) -> match p.kind {
                case PlLocal(l) -> if not found.containsKey(l.id) { found.add(l.id, true) }
                case _ -> ()
              }
              case None -> ()
            }
          }
          None
        }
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

func returnInsnFor(t: in JvmType): LInsn {
  match t {
    case JLong -> LLreturn
    case JDouble -> LDreturn
    case JFloat -> LFreturn
    case JRef(_) -> LAreturn
    case _ -> LIreturn
  }
}

func loadInsnFor(slot: in Int, t: in JvmType): LInsn {
  match t {
    case JLong -> LLload(slot = slot)
    case JDouble -> LDload(slot = slot)
    case JFloat -> LFload(slot = slot)
    case JRef(_) -> LAload(slot = slot)
    case _ -> LIload(slot = slot)
  }
}

/// The shared class that views a primitive array as a read-only `java.util.List` (D1680): one per bundle, like
/// `Lyric$Lambda`.  `java.lang.reflect.Array` reads and boxes an element of any primitive array type.
pub func primListViewClassJvm(): String = "Lyric/Lyric$PrimListView"

/// A slice passed as a host `java.util.List`, `Collection` or `Iterable` (D1680): a read-only view over its array,
/// no copy.  A primitive array is viewed through `Lyric$PrimListView`, which boxes on each read; a reference array
/// through `Collections.unmodifiableList(Arrays.asList(..))`.  An erased `slice[T]` is read as an `Object[]` first.
/// False when `inner` is not a slice.
func lowerSliceAsHostCollection(c: in LCtx, inner: in TExpr, host: in HostTypeRef): Bool {
  val el = match inner.ty { case TSlice(e) -> e; case _ -> return false }
  if not isHostSliceCollection(host) {
    return false
  }
  val objArr = JArray(elem = objectJvm())
  match slicePrimElemOf(el) {
    case Some(p) -> {
      lowerExpr(c, inner)
      val view = primListViewClassJvm()
      markHelper(c, view)
      val arr = allocTemp(c, objectJvm())
      emit(c, LAstore(slot = arr))
      emit(c, LNew(className = view))
      emit(c, LDup)
      emit(c, LAload(slot = arr))
      val ctorPs: List[JvmType] = newList()
      ctorPs.add(objectJvm())
      emit(c, LInvokespecial(owner = view, name = "<init>", params = ctorPs, ret = JVoid))
    }
    case None -> {
      lowerExpr(c, inner)
      if isParamTy(el) {
        markHelper(c, "__lyricAsObjs")
        val ps: List[JvmType] = newList()
        ps.add(objectJvm())
        emit(c, LInvokestatic(owner = dottedToPath(c.env.pkg), name = "__lyricAsObjs", params = ps, ret = objArr))
      }
      val asListPs: List[JvmType] = newList()
      asListPs.add(objArr)
      val listTy = JRef(className = "java/util/List")
      emit(c, LInvokestatic(owner = "java/util/Arrays", name = "asList", params = asListPs, ret = listTy))
      val wrapPs: List[JvmType] = newList()
      wrapPs.add(listTy)
      emit(c, LInvokestatic(owner = "java/util/Collections", name = "unmodifiableList", params = wrapPs, ret = listTy))
    }
  }
  true
}

func markHelper(c: in LCtx, name: in String): Unit {
  if not c.env.emitted.helpers.contains(name) {
    c.env.emitted.helpers.add(name)
  }
}

/// The class of the place reference of one shape, synthesised on first use: it implements `Lyric$Ref$<K>` over one field
/// `$o` (`accessKind` 0: the record whose field `fieldName` of `owner` is the place; 1: the local's heap cell, an array),
/// `get()` reads the place and `set(v)` writes it.  The value the TIR holds already has the parameter's type, so no
/// conversion sits between the place and the callee's view of it (the AST lowering's `placeRefClass` converts).
func placeRefClass(
  c: in LCtx,
  accessKind: in Int,
  oType: in JvmType,
  owner: in String,
  fieldName: in String,
  placeTy: in JvmType,
  asObject: in Bool = false,
  viaAccessor: in Bool = false,
  erasedField: in Bool = false,
): String {
  // `viaAccessor`: the field is of an opaque type of this package, private behind `$name()` and `$name(v)`, so the reference reads and
  // writes it through them.
  // `asObject`: the callee's parameter is the erased `Lyric$Ref$L` of a generic (`inout x: T`) while the place holds a primitive, so
  // the reference boxes what it reads and unboxes what it is given, as the AST lowering's adapter class does.
  val iface = if asObject { "Lyric/Lyric$Ref$L" } else { refIfaceOf(placeTy) }
  markHelper(c, iface)
  val shape = toString(accessKind) + "|" + typeDescriptor(oType) + "|" + owner + "|" + fieldName + "|" +
    typeDescriptor(placeTy) +
    (if asObject { "|erased" } else { "" }) +
    (if viaAccessor { "|opaque" } else { "" }) +
    (if erasedField { "|efield" } else { "" })
  match mapGet(c.env.emitted.shapes, shape) {
    case Some(existing) -> return existing
    case None -> ()
  }
  val cls = dottedToPath(c.env.pkg) + "$TirRef$" + toString(c.env.emitted.shapes.count)
  c.env.emitted.shapes.add(shape, cls)
  val valTy = if asObject { objectJvm() } else { refValueTy(placeTy) }
  val g: List[LInsn] = newList()
  g.add(LAload(slot = 0))
  g.add(LGetfield(owner = cls, name = "$o", t = oType))
  if accessKind == 0 {
    if viaAccessor {
      val noGetPs: List[JvmType] = newList()
      g.add(LInvokevirtual(owner = owner, name = "$" + fieldName, params = noGetPs, ret = placeTy))
    } else if erasedField {
      // A field of a generic record holds the erased `Object`; a reference to it at a concrete type unboxes what it reads.
      g.add(LGetfield(owner = owner, name = fieldName, t = objectJvm()))
      if not asObject {
        match unboxOf(placeTy) {
          case Some((boxCls, ub)) -> {
            g.add(LCheckcast(className = boxCls))
            g.add(ub)
          }
          case None -> match placeTy {
            case JRef(pc) -> if pc != "java/lang/Object" { g.add(LCheckcast(className = pc)) }
            case JArray(_) -> g.add(LCheckcast(className = typeDescriptor(placeTy)))
            case _ -> ()
          }
        }
      }
    } else {
      g.add(LGetfield(owner = owner, name = fieldName, t = placeTy))
    }
  } else {
    g.add(LIconst(v = 0))
    g.add(arrayLoadInsn(placeTy))
  }
  if asObject and not erasedField {
    match boxOf(placeTy) {
      case Some(bx) -> g.add(bx)
      case None -> ()
    }
  }
  g.add(returnInsnFor(valTy))
  val st: List[LInsn] = newList()
  st.add(LAload(slot = 0))
  st.add(LGetfield(owner = cls, name = "$o", t = oType))
  if accessKind == 1 {
    st.add(LIconst(v = 0))
  }
  st.add(loadInsnFor(1, valTy))
  if erasedField {
    // The field is an `Object`: a value at a concrete type is boxed (a reference at the erased type is stored as it is).
    if not asObject {
      match boxOf(placeTy) {
        case Some(bx) -> st.add(bx)
        case None -> ()
      }
    }
  } else {
    match (asObject, unboxOf(placeTy)) {
      case (true, Some((boxCls, ub))) -> {
        st.add(LCheckcast(className = boxCls))
        st.add(ub)
      }
      case _ -> ()
    }
    match placeTy {
      case JRef(pc) -> if pc != "java/lang/Object" { st.add(LCheckcast(className = pc)) }
      case JArray(_) -> st.add(LCheckcast(className = typeDescriptor(placeTy)))
      case _ -> ()
    }
  }
  if accessKind == 0 {
    if viaAccessor {
      val setFieldPs: List[JvmType] = newList()
      setFieldPs.add(placeTy)
      st.add(LInvokevirtual(owner = owner, name = "$" + fieldName, params = setFieldPs, ret = JVoid))
    } else {
      st.add(LPutfield(owner = owner, name = fieldName, t = if erasedField { objectJvm() } else { placeTy }))
    }
  } else {
    st.add(arrayStoreInsn(placeTy))
  }
  st.add(LReturn)
  val setPs: List[JvmType] = newList()
  setPs.add(valTy)
  val extra: List[LFunc] = newList()
  extra.add(LFunc(flags = 0x0001, name = "set", params = setPs, ret = JVoid, insns = st, maxStack = 16, maxLocals = 4))
  val caps: List[LClosureCapture] = newList()
  caps.add(LClosureCapture(captureName = "$o", captureType = oType))
  val noPs: List[JvmType] = newList()
  c.env.emitted.closures.add(
    LClosure(
      closureClass = cls,
      ifaceClass = iface,
      ifaceMethod = "get",
      captures = caps,
      methodParams = noPs,
      methodRet = valTy,
      bodyInsns = g,
      bodyMaxLocals = 1,
      extraMethods = extra
    )
  )
  cls
}

/// An array element passed by reference is copied into a temporary cell the call writes and stored back into the element when
/// the call returns (docs/01 section 2.7): the array, the index and the cell are kept in locals until the store-back.
pub record ElemStoreBack {
  arrSlot: Int
  arrTy: JvmType
  idxSlot: Int
  cellSlot: Int
  placeTy: JvmType
  listForm: Bool
}

/// Stores the temporary cell of each element passed by reference back into its element.
func emitElemStoreBacks(c: in LCtx, backs: in List[ElemStoreBack]): Unit {
  for b in backs {
    emitLoad(c, b.arrSlot, b.arrTy)
    emitLoad(c, b.idxSlot, JInt)
    emitCellGet(c, b.cellSlot, b.placeTy)
    if b.listForm {
      listCall(c, "set", [JInt, objectJvm()], objectJvm())
      emit(c, LPop)
    } else {
      emit(c, arrayStoreInsn(b.placeTy))
    }
  }
}

/// Pushes the reference to the place of an `out` or `inout` argument, an object implementing `paramTy`: the callee reads
/// and writes the place itself.  A local passed by reference lives in a cell (`byRefLocalsOf`), a field is reached through
/// its record, and a parameter that is itself by reference is passed on as it is.
func lowerPlaceRef(c: in LCtx, pl: in TPlace, paramTy: in JvmType, backs: in List[ElemStoreBack]): Unit {
  val placeTy = match jvmTyOf(c.env, pl.ty) {
    case Some(t) -> t
    case None -> {
      fail(c, "an out or inout argument of type " + showTy(c.env, pl.ty))
      return
    }
  }
  match refKindOf(placeTy) {
    case None -> {
      fail(c, "an out or inout argument of type " + showTy(c.env, pl.ty))
      return
    }
    case Some(_) -> ()
  }
  // A generic's `inout x: T` is the erased `Lyric$Ref$L`: a primitive place is passed through a reference that boxes.
  val asObject = typeDescriptor(paramTy) == typeDescriptor(JRef(className = "Lyric/Lyric$Ref$L")) and
    isSome(boxOf(placeTy))
  if not asObject and typeDescriptor(paramTy) != typeDescriptor(JRef(className = refIfaceOf(placeTy))) {
    fail(c, "an out or inout argument whose place is not the parameter's type")
    return
  }
  match pl.kind {
    case PlLocal(l) -> match mapGet(c.slots, l.id) {
      case None -> fail(c, "an out or inout argument naming a local with no slot")
      case Some(slot) -> match mapGet(c.refParams, l.id) {
        case Some(elem) -> if typeDescriptor(elem) == typeDescriptor(placeTy) and not asObject {
          emitLoad(c, slot, JRef(className = refIfaceOf(elem)))
        } else {
          fail(c, "an out or inout parameter passed on at another type")
        }
        case None -> if c.cells.containsKey(l.id) {
          val cellTy = JArray(elem = placeTy)
          val cls = placeRefClass(c, 1, cellTy, "", "", placeTy, asObject)
          emit(c, LNew(className = cls))
          emit(c, LDup)
          emit(c, LAload(slot = slot))
          emit(c, LInvokespecial(owner = cls, name = "<init>", params = [cellTy], ret = JVoid))
        } else {
          fail(c, "a local passed by reference that has no cell")
        }
      }
    }
    case PlField(recv, f) -> {
      val opq = opaqueOf(c, recv.ty)
      val info = match opq {
        case Some(i) -> i
        case None -> match recordOf(c, recv.ty, "an out or inout field place") {
          case Some(i) -> i
          case None -> return
        }
      }
      if f.index < 0 or f.index >= info.fields.count {
        fail(c, "an out or inout argument that is a field of a generic or unknown record")
        return
      }
      // A field of a generic record's application is the erased `Object` whatever the type argument is.
      val erasedField = info.applied and isSome(opq) == false and
        typeDescriptor(info.fields[f.index].ty) == typeDescriptor(objectJvm()) and
        typeDescriptor(placeTy) != typeDescriptor(objectJvm())
      if info.applied and not erasedField and typeDescriptor(info.fields[f.index].ty) != typeDescriptor(placeTy) {
        fail(c, "an out or inout argument that is a field of a generic or unknown record")
        return
      }
      if not info.applied and typeDescriptor(info.fields[f.index].ty) != typeDescriptor(placeTy) {
        fail(c, "an out or inout field whose layout type is not its type")
        return
      }
      val recvTy = JRef(className = info.cls)
      val cls = placeRefClass(c, 0, recvTy, info.cls, f.name, placeTy, asObject, isSome(opq), erasedField)
      // The record is evaluated first: its expression may branch (a checked index), and a branch cannot meet an uninitialised `new`.
      val recvSlot = allocTemp(c, recvTy)
      lowerExpr(c, recv)
      if info.applied {
        emit(c, LCheckcast(className = info.cls))
      }
      emitStore(c, recvSlot, recvTy)
      emit(c, LNew(className = cls))
      emit(c, LDup)
      emitLoad(c, recvSlot, recvTy)
      emit(c, LInvokespecial(owner = cls, name = "<init>", params = [recvTy], ret = JVoid))
    }
    case PlGlobal(_) -> fail(c, "a global passed by reference")
    case PlIndex(recv, idx, how) -> {
      // `lowerArrayIndex` narrows a `Long` or unsigned index with the bounds check, as for a read.
      if not isArrayIndexTy(idx.ty) {
        fail(c, "an array index of type " + showTy(c.env, idx.ty))
        return
      }
      if isListLayoutArrayField(c, recv) {
        fail(c, "an element of a generic record's array field passed by reference")
        return
      }
      val form: Option[(JvmType, Bool)] = match (how, primArrayElemOf(recv.ty)) {
        case (IkArray, Some(el)) -> if typeDescriptor(el) == typeDescriptor(placeTy) {
          Some(value = (JArray(elem = el), false))
        } else {
          None
        }
        case (IkArray, None) -> match (listElemOf(recv.ty), placeTy) {
          case (Some(_), JRef(_)) -> Some(
            value = (
              JRef(
                className = "java/util/ArrayList"
              ),
              true
            )
          )
          // A row of an array of arrays: the callee's temporary holds a copy of it (D179).
          case (Some(TArray(_, _)), JArray(_)) -> Some(
            value = (
              JRef(
                className = "java/util/ArrayList"
              ),
              true
            )
          )
          case _ -> None
        }
        case _ -> None
      }
      match form {
        case None -> fail(c, "an element of " + showTy(c.env, recv.ty) + " passed by reference")
        case Some((arrTy, listForm)) -> {
          val arrSlot = allocTemp(c, arrTy)
          lowerExpr(c, recv)
          emitStore(c, arrSlot, arrTy)
          val idxSlot = allocTemp(c, JInt)
          lowerArrayIndex(c, recv.ty, idx)
          emitStore(c, idxSlot, JInt)
          val cellTy = JArray(elem = placeTy)
          val cellSlot = allocTemp(c, cellTy)
          emitNewCell(c, placeTy)
          emitStore(c, cellSlot, cellTy)
          emit(c, LAload(slot = cellSlot))
          emit(c, LIconst(v = 0))
          emitLoad(c, arrSlot, arrTy)
          emitLoad(c, idxSlot, JInt)
          if listForm {
            listCall(c, "get", [JInt], objectJvm())
            match placeTy {
              case JRef(pc) -> {
                if pc != "java/lang/Object" {
                  emit(c, LCheckcast(className = pc))
                }
                // A row that is a list of heap values is copied too (D179).
                match pl.ty {
                  case TArray(_, _) -> emitArrayCopyOnStack(c, pl.ty)
                  case _ -> ()
                }
              }
              case JArray(_) -> {
                emit(c, LCheckcast(className = typeDescriptor(placeTy)))
                emitArrayCopyOnStack(c, pl.ty)
              }
              case _ -> ()
            }
          } else {
            emit(c, arrayLoadInsn(placeTy))
          }
          emit(c, arrayStoreInsn(placeTy))
          backs.add(
            ElemStoreBack(
              arrSlot = arrSlot,
              arrTy = arrTy,
              idxSlot = idxSlot,
              cellSlot = cellSlot,
              placeTy = placeTy,
              listForm = listForm
            )
          )
          val cls = placeRefClass(c, 1, cellTy, "", "", placeTy, asObject)
          emit(c, LNew(className = cls))
          emit(c, LDup)
          emit(c, LAload(slot = cellSlot))
          emit(c, LInvokespecial(owner = cls, name = "<init>", params = [cellTy], ret = JVoid))
        }
      }
    }
  }
}

/// The package's shared functional interface every function value implements (`invoke(Object[])Object`).
func lambdaIface(): String {
  "Lyric/Lyric$Lambda"
}

func objectArrayJvm(): JvmType {
  JArray(elem = objectJvm())
}

/// `f(args)` for a function value `f`: the arguments are boxed into an `Object[]`, `invoke` is called on the interface and
/// the result is unboxed (a `Unit` result is dropped).
func lowerIndirectCall(c: in LCtx, e: in TExpr, fv: in TExpr, args: in List[TArg]): Unit {
  match fv.ty {
    case TFunc(_, _, _) -> ()
    case _ -> {
      fail(c, "a call through a value of type " + showTy(c.env, fv.ty))
      return
    }
  }
  lowerExpr(c, fv)
  emit(c, LCheckcast(className = lambdaIface()))
  markHelper(c, lambdaIface())
  emit(c, LIconst(v = args.count))
  emit(c, LAnewarray(className = "java/lang/Object"))
  var i = 0
  for a in args {
    match a {
      case TArgIn(v) -> {
        emit(c, LDup)
        emit(c, LIconst(v = i))
        lowerBoxed(c, v)
        emit(c, LAastore)
      }
      case _ -> fail(c, "an out or inout argument of a function value")
    }
    i = i + 1
  }
  emit(
    c,
    LInvokeinterface(
      owner = lambdaIface(),
      name = "invoke",
      params = [objectArrayJvm()],
      ret = objectJvm(),
      argCount = 2
    )
  )
  if hasValue(e.ty) {
    match jvmTyOf(c.env, e.ty) {
      case Some(jt) -> emitUnerase(c, jt)
      case None -> fail(c, "a call result of type " + showTy(c.env, e.ty))
    }
  } else {
    emit(c, LPop)
  }
}

/// Pushes the value of the local `l` of the enclosing function: a by-reference parameter is read through its reference, a
/// local in a cell from its cell.
func emitLocalValue(c: in LCtx, l: in LocalId): Unit {
  match mapGet(c.slots, l.id) {
    case None -> fail(c, "a read of a local with no slot")
    case Some(s) -> {
      val t = match mapGet(c.slotTys, l.id) { case Some(t) -> t; case None -> JInt }
      match mapGet(c.refParams, l.id) {
        case Some(elem) -> emitRefParamGet(c, s, elem)
        case None -> if c.cells.containsKey(l.id) { emitCellGet(c, s, t) } else { emitLoad(c, s, t) }
      }
    }
  }
}

/// The class a lambda class is named after: the package's, or, inside the initialisers of a wire, the wire's own (D1444).
func lambdaClassBase(env: in TirLowerEnv): String {
  if env.lambdaOwner.count > 0 {
    env.lambdaOwner[0]
  } else {
    dottedToPath(env.pkg)
  }
}

/// A lambda: a class implementing `Lyric$Lambda` whose `invoke(Object[])` unpacks the parameters from the array, reads
/// the captures from its fields and runs the body, boxing the result.  A capture by value is a copy of the local's value;
/// a capture by reference is the local's cell, shared with the enclosing function.
func lowerLambda(c: in LCtx, e: in TExpr, params: in List[LocalDecl], captures: in List[Capture], body: in TExpr): Unit {
  val fnRet = match e.ty {
    case TFunc(_, r, isAsync) -> if isAsync { fail(c, "an async lambda"); return } else { r }
    case _ -> {
      fail(c, "a lambda of type " + showTy(c.env, e.ty))
      return
    }
  }
  val cls = lambdaClassBase(c.env) + "$TirLam$" + toString(c.env.emitted.shapes.count)
  c.env.emitted.shapes.add("lambda#" + cls, cls)
  markHelper(c, lambdaIface())
  val bodyCtx = LCtx(
    env = c.env,
    fnSym = c.fnSym,
    localNames = c.localNames,
    retTy = objectJvm(),
    retTirTy = fnRet,
    insns = newList(),
    slots = newMap(),
    slotTys = newMap(),
    nextSlot = [2],
    nextLabel = [0],
    failures = newList(),
    loops = newList(),
    targets = newMap(),
    lambdaRet = Some(value = fnRet)
  )
  for id in mapKeys(byRefLocalsOf(body)) {
    bodyCtx.cellIds.add(id, true)
  }
  val fields: List[LClosureCapture] = newList()
  // Where the closure is built: the captures are pushed after `new` and `dup`.
  emit(c, LNew(className = cls))
  emit(c, LDup)
  val ctorPs: List[JvmType] = newList()
  // The body prologue unpacks the parameters, then reads the capture fields.
  var pi = 0
  for p in params {
    val jt = match jvmTyOf(c.env, p.ty) {
      case Some(t) -> t
      case None -> {
        fail(c, "a lambda parameter of type " + showTy(c.env, p.ty))
        return
      }
    }
    match jt {
      // A `Unit` parameter holds `null` in its argument slot and has no local: the body reads it as a value-less one.
      case JVoid -> bodyCtx.unitLocals.add(p.id.id, true)
      case _ -> {
        emit(bodyCtx, LAload(slot = 1))
        emit(bodyCtx, LIconst(v = pi))
        emit(bodyCtx, LAaload)
        emitUnerase(bodyCtx, jt)
        declareLocal(bodyCtx, p.id, jt)
      }
    }
    pi = pi + 1
  }
  for cap in captures {
    val id = cap.local
    // A `Unit` local (no slot) or parameter (a slot holding null) has no value to carry: the body reads it as a value-less local of its own,
    // and the closure keeps no field for it.
    if c.unitLocals.containsKey(id.id) {
      bodyCtx.unitLocals.add(id.id, true)
      continue
    }
    val slotTy = match mapGet(c.slotTys, id.id) {
      case Some(t) -> t
      case None -> {
        fail(c, "a captured local with no slot")
        return
      }
    }
    val fname = "c" + toString(id.id)
    // An `out` or `inout` parameter captured by value is the value the place holds when the closure is created (`emitLocalValue` reads it
    // through the reference); the closure holds a copy of it, as for any local.  Capturing the place itself stays on the AST path.
    match mapGet(c.refParams, id.id) {
      case Some(elem) -> {
        // The builder marks the capture by reference when the enclosing function writes the parameter later; what the lambda holds is the value
        // the place had when it was created, as long as the lambda itself never writes it.
        if bodyWritesLocal(body, id.id) {
          fail(c, "a captured out or inout parameter")
          return
        }
        fields.add(LClosureCapture(captureName = fname, captureType = elem))
        ctorPs.add(elem)
        emitLocalValue(c, id)
        emit(bodyCtx, LAload(slot = 0))
        emit(bodyCtx, LGetfield(owner = cls, name = fname, t = elem))
        declareLocal(bodyCtx, id, elem)
        continue
      }
      case None -> ()
    }
    match cap.mode {
      case CmByRef -> {
        if not c.cells.containsKey(id.id) {
          fail(c, "a local captured by reference that has no cell")
          return
        }
        val cellTy = JArray(elem = slotTy)
        fields.add(LClosureCapture(captureName = fname, captureType = cellTy))
        ctorPs.add(cellTy)
        emit(c, LAload(slot = match mapGet(c.slots, id.id) { case Some(s) -> s; case None -> 0 }))
        emit(bodyCtx, LAload(slot = 0))
        emit(bodyCtx, LGetfield(owner = cls, name = fname, t = cellTy))
        val cslot = allocCellSlot(bodyCtx, id, slotTy)
        bodyCtx.cells.add(id.id, slotTy)
        if not bodyCtx.cellIds.containsKey(id.id) {
          bodyCtx.cellIds.add(id.id, true)
        }
        emitStore(bodyCtx, cslot, cellTy)
      }
      case CmByValue -> {
        fields.add(LClosureCapture(captureName = fname, captureType = slotTy))
        ctorPs.add(slotTy)
        emitLocalValue(c, id)
        emit(bodyCtx, LAload(slot = 0))
        emit(bodyCtx, LGetfield(owner = cls, name = fname, t = slotTy))
        declareLocal(bodyCtx, id, slotTy)
      }
    }
  }
  emit(c, LInvokespecial(owner = cls, name = "<init>", params = ctorPs, ret = JVoid))
  lowerExpr(bodyCtx, body)
  if bodyCtx.failures.count == 0 {
    trimDeadTail(bodyCtx)
    if not endsInJump(bodyCtx) {
      emitResult(bodyCtx, hasValue(body.ty), body.ty)
    }
  }
  if bodyCtx.failures.count > 0 {
    fail(c, bodyCtx.failures[0])
    return
  }
  c.env.emitted.closures.add(
    LClosure(
      closureClass = cls,
      ifaceClass = lambdaIface(),
      ifaceMethod = "invoke",
      captures = fields,
      methodParams = [objectArrayJvm()],
      methodRet = objectJvm(),
      bodyInsns = bodyCtx.insns,
      bodyMaxLocals = bodyCtx.nextSlot[0],
      extraMethods = newList()
    )
  )
}

/// `[a, b, c]` as a `List`: a fresh `ArrayList`, each element boxed.  A slice or array literal falls back.
func lowerSliceLit(c: in LCtx, elemTy: in Ty, elems: in List[TExpr]): Unit {
  match slicePrimElemOf(elemTy) {
    // A slice literal of a scalar is its primitive array (D1521, D1524).
    case Some(p) -> {
      for x in elems {
        requireSameTy(c, x.ty, elemTy, "a slice literal element")
      }
      lowerArrayLit(c, p, elems)
      return
    }
    case None -> ()
  }
  emit(c, LIconst(v = elems.count))
  emit(c, LAnewarray(className = "java/lang/Object"))
  var i = 0
  for x in elems {
    requireSameTy(c, x.ty, elemTy, "a slice literal element")
    emit(c, LDup)
    emit(c, LIconst(v = i))
    lowerBoxed(c, x)
    emit(c, LAastore)
    i = i + 1
  }
}

func lowerListLit(c: in LCtx, e: in TExpr, elems: in List[TExpr]): Unit {
  match primArrayElemOf(e.ty) {
    case Some(el) -> {
      lowerArrayLit(c, el, elems)
      return
    }
    case None -> ()
  }
  match e.ty {
    case TSlice(elemTy) -> {
      if isNone(jvmTyOf(c.env, e.ty)) {
        fail(c, "a literal of type " + showTy(c.env, e.ty))
      } else {
        lowerSliceLit(c, elemTy, elems)
      }
      return
    }
    case _ -> ()
  }
  match listElemOf(e.ty) {
    case None -> fail(c, "a literal of type " + showTy(c.env, e.ty))
    case Some(elemTy) -> {
      emit(c, LNew(className = "java/util/ArrayList"))
      emit(c, LDup)
      emit(c, LInvokespecial(owner = "java/util/ArrayList", name = "<init>", params = newList(), ret = JVoid))
      for x in elems {
        // An element of another type than the list's (an `Int` literal in a `List[Long]`) would be boxed as its own type.
        requireSameTy(c, x.ty, elemTy, "a list literal element")
        emit(c, LDup)
        lowerBoxed(c, x)
        emit(c, LInvokevirtual(owner = "java/util/ArrayList", name = "add", params = [objectJvm()], ret = JBoolean))
        emit(c, LPop)
      }
    }
  }
}

/// Whether a JVM type is one a value passed to a host call can have: any but `Unit`, which the AST lowering keeps as a value
/// (D271).  A `Byte` result is masked and a `Char` checked at the boundary, and an array is converted to and from a slice by the
/// `CvFromHost` and `CvBoxToHost` nodes the builder wrote.
func isPlainHostTy(t: in JvmType): Bool {
  match t {
    case JVoid -> false
    case _ -> true
  }
}

/// A call of a method or constructor of a host class: the overload is the one the class's metadata gives for the JVM types of
/// the arguments (the code generator's auto-FFI), and the arguments take the parameters' types.
/// Whether the node is a function value, or a conversion of one (the builder converts an argument to the host's parameter type).
func isFunctionValue(v: in TExpr): Bool {
  match v.ty {
    case TFunc(_, _, _) -> return true
    case _ -> ()
  }
  match v.kind {
    case XLambda(_, _, _) -> true
    case XConvert(_, inner) -> isFunctionValue(inner)
    case _ -> false
  }
}

func lowerHostCall(c: in LCtx, e: in TExpr, m: in HostMemberRef, args: in List[TArg]): Unit {
  val kind = match m.kind {
    case HMMethod -> if m.isStatic { 0 } else { 1 }
    case HMConstructor -> 2
    case HMFieldGet -> {
      lowerHostFieldGet(c, m, args)
      return
    }
    case HMPropertyGet -> {
      lowerHostFieldGet(c, m, args)
      return
    }
    case HMFieldSet -> {
      lowerHostFieldSet(c, m, args)
      return
    }
    case _ -> {
      fail(c, "a host member that is a property, field or indexer")
      return
    }
  }
  if m.omitted > 0 {
    fail(c, "a host call with omitted arguments")
    return
  }
  if m.typeArgs.count > 0 {
    fail(c, "a call of a generic host method")
    return
  }
  val bare = match Str.indexOf(m.owner.name, "`") {
    case Some(i) -> Str.substring(m.owner.name, 0, i)
    case None -> m.owner.name
  }
  val skip = if kind == 1 { 1 } else { 0 }
  if args.count < skip {
    fail(c, "a host call with no receiver")
    return
  }
  val argTys: List[JvmType] = newList()
  var ai = 0
  for a in args {
    match a {
      case TArgIn(v) -> if ai >= skip {
        match exprJvmTy(c, v) {
          case Some(t) -> if isPlainHostTy(t) {
            argTys.add(t)
          } else {
            fail(c, "a host call argument of type " + showTy(c.env, v.ty))
            return
          }
          case None -> {
            fail(c, "a host call argument of type " + showTy(c.env, v.ty))
            return
          }
        }
      }
      case _ -> {
        fail(c, "an out or inout argument of a host call")
        return
      }
    }
    ai = ai + 1
  }
  val hm = match c.env.lookups.hostMember(bare, m.name, kind, argTys) {
    case Some(x) -> x
    case None -> {
      var shown = ""
      for t in argTys {
        shown = shown + (if shown.length > 0 { "," } else { "" }) + typeDescriptor(t)
      }
      fail(c, "a host member the metadata does not resolve: " + bare + "." + m.name + "(" + shown + ")")
      return
    }
  }
  if hm.params.count != argTys.count {
    fail(c, "a host member whose arity is not the call's")
    return
  }
  // A `slice[Byte]` argument is copied into a `byte[]` by a loop, whose branch targets cannot have the receiver, an earlier
  // operand or an uninitialised `new` on the stack: such a call waits with every operand in a local until they are all made.
  var needSpill = false
  for p in hm.params {
    match p {
      case JArray(_) -> {
        needSpill = true
      }
      case _ -> ()
    }
  }
  // A constructor's operands are made before the `new` too: an operand may itself contain such a loop (`DataInputStream.new(
  // ByteArrayInputStream.new(bytes))`), and a loop's branch target cannot follow an uninitialised `new`.
  if kind == 2 and args.count > 0 {
    needSpill = true
  }
  val spills: List[Int] = newList()
  val spillTys: List[JvmType] = newList()
  if kind == 2 and not needSpill {
    emit(c, LNew(className = hm.owner))
    emit(c, LDup)
  }
  var i = 0
  for a in args {
    match a {
      case TArgIn(v) -> {
        lowerExpr(c, v)
        val passTy = if i >= skip {
          adaptHostArg(c, argTys[i - skip], hm.params[i - skip])
          hm.params[i - skip]
        } else {
          adaptTo(
            c,
            match exprJvmTy(c, v) { case Some(t) -> t; case None -> objectJvm() },
            JRef(className = hm.owner),
            "a host receiver"
          )
          JRef(className = hm.owner)
        }
        if needSpill {
          val sl = allocTemp(c, passTy)
          emitStore(c, sl, passTy)
          spills.add(sl)
          spillTys.add(passTy)
        }
      }
      case _ -> ()
    }
    i = i + 1
  }
  if needSpill {
    if kind == 2 {
      emit(c, LNew(className = hm.owner))
      emit(c, LDup)
    }
    var si = 0
    while si < spills.count {
      emitLoad(c, spills[si], spillTys[si])
      si = si + 1
    }
  }
  if kind == 2 {
    emit(c, LInvokespecial(owner = hm.owner, name = "<init>", params = hm.params, ret = JVoid))
  } else if hm.isStatic {
    if hm.isInterface {
      emit(c, LInvokestaticIface(owner = hm.owner, name = hm.name, params = hm.params, ret = hm.ret))
    } else {
      emit(c, LInvokestatic(owner = hm.owner, name = hm.name, params = hm.params, ret = hm.ret))
    }
  } else if hm.isInterface {
    var slots = 1
    for p in hm.params {
      slots = slots + (if isWide(p) { 2 } else { 1 })
    }
    emit(c, LInvokeinterface(owner = hm.owner, name = hm.name, params = hm.params, ret = hm.ret, argCount = slots))
  } else {
    emit(c, LInvokevirtual(owner = hm.owner, name = hm.name, params = hm.params, ret = hm.ret))
  }
  if kind != 2 {
    guardHostResult(c, hm.ret)
    // The value the call leaves must be the one the TIR node's type is (the builder wrote any conversion as a node).
    match jvmTyOf(c.env, m.ret) {
      case Some(want) -> if typeDescriptor(want) != typeDescriptor(hm.ret) {
        match (want, hm.ret) {
          case (JRef(_), JRef(_)) -> ()
          // An extern type bound to a box class (`java.lang.Float`) is the type of a host method that answers the primitive: the result is
          // boxed, as the AST path's upcast does (D359).
          case (JRef(_), _) -> match boxOf(hm.ret) {
            case Some(b) -> emit(c, b)
            case None -> fail(c, "a host call whose result is not the Lyric type's representation")
          }
          case _ -> fail(c, "a host call whose result is not the Lyric type's representation")
        }
      }
      case None -> fail(c, "a host call result of type " + showTy(c.env, m.ret))
    }
  }
}

/// A `Byte` is the unsigned value in an `int`: the low eight bits.
func maskUnsignedByte(c: in LCtx): Unit {
  emit(c, LIconst(v = 255))
  emit(c, LIand)
}

/// What a value a host member yields needs at the boundary: a `char` is checked not to be a surrogate half (a Lyric `Char`
/// is a Unicode scalar value, docs/01 section 2.1, #8225) and a `byte` becomes the unsigned value.
func guardHostResult(c: in LCtx, t: in JvmType): Unit {
  match t {
    case JChar -> {
      markHelper(c, "__lyricFfiChar")
      emit(c, LInvokestatic(owner = dottedToPath(c.env.pkg), name = "__lyricFfiChar", params = [JChar], ret = JChar))
    }
    case JByte -> maskUnsignedByte(c)
    case _ -> ()
  }
}

/// A read of a public field of a host class (a JDK constant such as `Duration.ZERO`, or an instance field): `getstatic`, or
/// `getfield` on the receiver.
func lowerHostFieldGet(c: in LCtx, m: in HostMemberRef, args: in List[TArg]): Unit {
  val bare = match Str.indexOf(m.owner.name, "`") {
    case Some(i) -> Str.substring(m.owner.name, 0, i)
    case None -> m.owner.name
  }
  val hf = match c.env.lookups.hostField(bare, m.name) {
    case Some(x) -> x
    case None -> {
      fail(c, "a host field the metadata does not resolve: " + bare + "." + m.name)
      return
    }
  }
  if hf.isStatic {
    if args.count != 0 {
      fail(c, "a static host field read with a receiver")
      return
    }
    emit(c, LGetstatic(owner = hf.owner, name = m.name, t = hf.ty))
  } else {
    if args.count != 1 {
      fail(c, "an instance host field read without a receiver")
      return
    }
    match args[0] {
      case TArgIn(v) -> {
        lowerExpr(c, v)
        adaptTo(
          c,
          match exprJvmTy(c, v) { case Some(t) -> t; case None -> objectJvm() },
          JRef(className = hf.owner),
          "a host receiver"
        )
      }
      case _ -> {
        fail(c, "an out or inout receiver of a host field")
        return
      }
    }
    emit(c, LGetfield(owner = hf.owner, name = m.name, t = hf.ty))
  }
  guardHostResult(c, hf.ty)
  match jvmTyOf(c.env, m.ret) {
    case Some(want) -> if typeDescriptor(want) != typeDescriptor(hf.ty) {
      match (want, hf.ty) {
        case (JRef(_), JRef(_)) -> ()
        case _ -> fail(c, "a host field whose type is not the Lyric type's representation")
      }
    }
    case None -> fail(c, "a host field of type " + showTy(c.env, m.ret))
  }
}

/// A write to a public instance field of a host class (`recv.name = value`): `putfield`.  The receiver and the value wait in
/// temporaries so the value is made with an empty operand stack.
func lowerHostFieldSet(c: in LCtx, m: in HostMemberRef, args: in List[TArg]): Unit {
  val bare = match Str.indexOf(m.owner.name, "`") {
    case Some(i) -> Str.substring(m.owner.name, 0, i)
    case None -> m.owner.name
  }
  val hf = match c.env.lookups.hostField(bare, m.name) {
    case Some(x) -> x
    case None -> {
      fail(c, "a host field the metadata does not resolve: " + bare + "." + m.name)
      return
    }
  }
  if hf.isStatic {
    fail(c, "a write of a static host field")
    return
  }
  if hf.isFinal {
    fail(c, "a write of a read-only (final) host field: " + bare + "." + m.name)
    return
  }
  if args.count != 2 {
    fail(c, "a host field write without a receiver and a value")
    return
  }
  val recvTy = JRef(className = hf.owner)
  val recvSlot = allocTemp(c, recvTy)
  match args[0] {
    case TArgIn(v) -> {
      lowerExpr(c, v)
      adaptTo(c, match exprJvmTy(c, v) { case Some(t) -> t; case None -> objectJvm() }, recvTy, "a host receiver")
      emitStore(c, recvSlot, recvTy)
    }
    case _ -> {
      fail(c, "an out or inout receiver of a host field")
      return
    }
  }
  val valueSlot = allocTemp(c, hf.ty)
  match args[1] {
    case TArgIn(v) -> match exprJvmTy(c, v) {
      case Some(vt) -> {
        lowerExpr(c, v)
        adaptHostArg(c, vt, hf.ty)
        emitStore(c, valueSlot, hf.ty)
      }
      case None -> {
        fail(c, "a host field value of type " + showTy(c.env, v.ty))
        return
      }
    }
    case _ -> {
      fail(c, "an out or inout value of a host field")
      return
    }
  }
  emitLoad(c, recvSlot, recvTy)
  emitLoad(c, valueSlot, hf.ty)
  emit(c, LPutfield(owner = hf.owner, name = m.name, t = hf.ty))
}

/// An argument of JVM type `from` passed for a host parameter of type `to`: a reference is cast when it is not already the
/// parameter's class, a primitive widens by the JVM's own rules or must be the same.
func adaptHostArg(c: in LCtx, from: in JvmType, to: in JvmType): Unit {
  if typeDescriptor(from) == typeDescriptor(to) {
    return
  }
  match (from, to) {
    case (JRef(_), JRef(_)) -> adaptTo(c, from, to, "a host argument")
    // A reference array is passed where an array of a supertype is wanted (JVM arrays are covariant).
    case (JArray(JRef(_)), JArray(JRef(_))) -> ()
    case (JInt, JLong) -> emit(c, LI2l)
    case (JInt, JDouble) -> emit(c, LI2d)
    case (JLong, JDouble) -> emit(c, LL2d)
    case (JFloat, JDouble) -> emit(c, LF2d)
    case (JInt, JFloat) -> emit(c, LI2f)
    case (JChar, JInt) -> ()
    case (JChar, JLong) -> emit(c, LI2l)
    case (JChar, JDouble) -> emit(c, LI2d)
    case (JByte, JInt) -> maskUnsignedByte(c)
    case (JBoolean, JInt) -> fail(c, "a boolean passed as an int")
    case (JRef(_), _) -> fail(c, "a reference passed for a primitive host parameter")
    case _ -> fail(c, "a host argument whose representation is not the parameter's")
  }
}

/// A `T?` as an `Option[T]` (D1711): `None` when it is null, else `Some` of the reference (a boxed scalar).  The value waits in a
/// local so the stack is empty at the branch targets.
func lowerNullableToOption(c: in LCtx, inner: in TExpr): Unit {
  val vSlot = allocTemp(c, objectJvm())
  lowerExpr(c, inner)
  emitStore(c, vSlot, objectJvm())
  val opt = JRef(className = "Std/Core/Option")
  val rSlot = allocTemp(c, opt)
  val noneL = freshLabel(c)
  val doneL = freshLabel(c)
  emitLoad(c, vSlot, objectJvm())
  emit(c, LIfnull(label = noneL))
  emit(c, LNew(className = "Std/Core/Option$Some"))
  emit(c, LDup)
  emitLoad(c, vSlot, objectJvm())
  emit(c, LInvokespecial(owner = "Std/Core/Option$Some", name = "<init>", params = objectParams(1), ret = JVoid))
  emitStore(c, rSlot, opt)
  emit(c, LGoto(label = doneL))
  emit(c, LLabel(name = noneL))
  emit(c, LNew(className = "Std/Core/Option$None"))
  emit(c, LDup)
  emit(c, LInvokespecial(owner = "Std/Core/Option$None", name = "<init>", params = newList(), ret = JVoid))
  emitStore(c, rSlot, opt)
  emit(c, LLabel(name = doneL))
  emitLoad(c, rSlot, opt)
}

/// `mapGet(map, key)`: `Some(value)` when the key is present, `None` otherwise, as the AST lowering has it (the generic function's
/// own body reads the map through a host call with an `out` argument).  The map and the boxed key wait in locals so the stack is
/// empty at the branch targets.
func lowerMapGet(c: in LCtx, args: in List[TArg]): Unit {
  val mapV = match args[0] { case TArgIn(v) -> v; case _ -> { fail(c, "an out or inout map"); return } }
  val keyV = match args[1] { case TArgIn(v) -> v; case _ -> { fail(c, "an out or inout key"); return } }
  if not isMapTy(mapV.ty) {
    fail(c, "a mapGet of " + showTy(c.env, mapV.ty))
    return
  }
  val hm = JRef(className = "java/util/HashMap")
  val mSlot = allocTemp(c, hm)
  lowerExpr(c, mapV)
  emitStore(c, mSlot, hm)
  val kSlot = allocTemp(c, objectJvm())
  lowerBoxed(c, keyV)
  emitStore(c, kSlot, objectJvm())
  val opt = JRef(className = "Std/Core/Option")
  val rSlot = allocTemp(c, opt)
  val noneL = freshLabel(c)
  val doneL = freshLabel(c)
  emitLoad(c, mSlot, hm)
  emitLoad(c, kSlot, objectJvm())
  mapCall(c, "containsKey", objectParams(1), JBoolean)
  emit(c, LIfeq(label = noneL))
  emit(c, LNew(className = "Std/Core/Option$Some"))
  emit(c, LDup)
  emitLoad(c, mSlot, hm)
  emitLoad(c, kSlot, objectJvm())
  mapCall(c, "get", objectParams(1), objectJvm())
  emit(c, LInvokespecial(owner = "Std/Core/Option$Some", name = "<init>", params = objectParams(1), ret = JVoid))
  emitStore(c, rSlot, opt)
  emit(c, LGoto(label = doneL))
  emit(c, LLabel(name = noneL))
  emit(c, LNew(className = "Std/Core/Option$None"))
  emit(c, LDup)
  emit(c, LInvokespecial(owner = "Std/Core/Option$None", name = "<init>", params = newList(), ret = JVoid))
  emitStore(c, rSlot, opt)
  emit(c, LLabel(name = doneL))
  emitLoad(c, rSlot, opt)
}

/// An argument of type `Never` (`f(Err(..)?)`) returns or throws before the call: the arguments up to it are evaluated for their effects
/// and the call is dead code, which the AST lowering does not emit either (so it makes no instance of a generic `f` for it).  Whether
/// `args` holds one, in which case it has been lowered.
func lowerDivergingArgs(c: in LCtx, args: in List[TArg]): Bool {
  var at = -1
  var i = 0
  while i < args.count and at < 0 {
    match args[i] {
      case TArgIn(v) -> match v.ty { case TNever -> { at = i }; case _ -> () }
      case _ -> ()
    }
    i = i + 1
  }
  if at < 0 {
    return false
  }
  i = 0
  while i <= at {
    match args[i] {
      case TArgIn(v) -> {
        lowerExpr(c, v)
        if i < at {
          popValue(c, v.ty)
        }
      }
      case _ -> {
        fail(c, "an out or inout argument before an argument that does not return")
        return true
      }
    }
    i = i + 1
  }
  if c.failures.count == 0 and not endsInJump(c) {
    emitUnreachable(c)
  }
  true
}

/// Whether `owner` is the holder class of an `impl` for another package's type (#10456) called on a receiver of class `recv`:
/// the class is named after the target type but lives in the `impl`'s package.
func isForeignImplHolder(owner: in String, recv: in JvmType): Bool {
  match recv {
    // The holder is named after the target, by its simple name or, for a target written qualified, its whole path.
    case JRef(cls) -> {
      val held = simpleClassName(owner)
      cls != owner and (simpleClassName(cls) == held or implClassNameJvm(dottedOfJvmPath(cls), "") == held)
    }
    case _ -> false
  }
}

func simpleClassName(path: in String): String {
  var start = 0
  var i = 0
  while i < path.length {
    if path[i] == '/' {
      start = i + 1
    }
    i = i + 1
  }
  Str.substring(path, start)
}

/// The class of a value of type `t` as a method receiver, or None for a type with no class of its own.
func receiverClassOf(c: in LCtx, t: in Ty): Option[String] {
  match unionRecvClass(c, t) {
    case Some(base) -> Some(value = base)
    case None -> match opaqueRecvClass(c, t) {
      case Some(ocls) -> Some(value = ocls)
      case None -> match distinctRecvClass(c, t) {
        case Some(dcls) -> Some(value = dcls)
        case None -> match t {
          case TNamed(sym, args) -> match recordClassOf(c.env, sym) {
            case Some(rcls) -> match valueClassOf(c.env, sym, args) {
              case Some(v) -> Some(
                value = v
              )
              case None -> Some(
                value = rcls
              )
            }
            case None -> None
          }
          case _ -> None
        }
      }
    }
  }
}

func lowerCall(c: in LCtx, e: in TExpr, callee: in Callee, args: in List[TArg]): Unit {
  match callee {
    case Intrinsic(op) -> match op {
      case IoWire(owner, member) -> lowerWireCall(c, e, owner, member, args)
      case _ -> lowerIntrinsic(c, e, op, args)
    }
    case Direct(sym, typeArgs) -> {
      if c.env.generators.containsKey(sym.id) {
        fail(c, "a call of an async generator")
        return
      }
      if lowerDivergingArgs(c, args) {
        return
      }
      if args.count == 0 and isStdFn(c, sym, "Std.CollectionsHost", "newList") {
        emit(c, LNew(className = "java/util/ArrayList"))
        emit(c, LDup)
        emit(c, LInvokespecial(owner = "java/util/ArrayList", name = "<init>", params = newList(), ret = JVoid))
        return
      }
      if args.count == 0 and isStdFn(c, sym, "Std.CollectionsHost", "newSet") {
        emit(c, LNew(className = "java/util/HashSet"))
        emit(c, LDup)
        emit(c, LInvokespecial(owner = "java/util/HashSet", name = "<init>", params = newList(), ret = JVoid))
        return
      }
      if args.count == 0 and isStdFn(c, sym, "Std.CollectionsHost", "newMap") {
        emit(c, LNew(className = "java/util/HashMap"))
        emit(c, LDup)
        emit(c, LInvokespecial(owner = "java/util/HashMap", name = "<init>", params = newList(), ret = JVoid))
        return
      }
      if args.count == 1 {
        // Std.Core's generic `Option`/`Result` predicates are `instanceof` of the runtime case class, as in the AST lowering: the
        // generic function is never emitted as a JVM method.
        val caseClass = if isStdFn(c, sym, "Std.Core", "isOk") {
          "Std/Core/Result$Ok"
        } else if isStdFn(c, sym, "Std.Core", "isErr") {
          "Std/Core/Result$Err"
        } else if isStdFn(c, sym, "Std.Core", "isSome") {
          "Std/Core/Option$Some"
        } else if isStdFn(c, sym, "Std.Core", "isNone") {
          "Std/Core/Option$None"
        } else {
          ""
        }
        if caseClass != "" {
          match args[0] {
            case TArgIn(v) -> {
              lowerExpr(c, v)
              emit(c, LInstanceof(className = caseClass))
            }
            case _ -> fail(c, "an out or inout argument of an Option or Result predicate")
          }
          return
        }
      }
      if args.count == 2 and isStdFn(c, sym, "Std.Core", "unwrapOr") {
        // The package class's `__lyricUnwrapOr(Object, Object)Object` helper (the AST lowering's), the generic body being no method.
        for a in args {
          match a {
            case TArgIn(v) -> {
              lowerExpr(c, v)
              match exprJvmTy(c, v) {
                case Some(jt) -> match boxOf(jt) {
                  case Some(bx) -> emit(c, bx)
                  case None -> adaptTo(c, jt, objectJvm(), "an unwrapOr argument")
                }
                case None -> fail(c, "an unwrapOr argument of type " + showTy(c.env, v.ty))
              }
            }
            case _ -> fail(c, "an out or inout argument of unwrapOr")
          }
        }
        emit(
          c,
          LInvokestatic(
            owner = dottedToPath(c.env.pkg),
            name = "__lyricUnwrapOr",
            params = [objectJvm(), objectJvm()],
            ret = objectJvm()
          )
        )
        match exprJvmTy(c, e) {
          case Some(jt) -> emitUnerase(c, jt)
          case None -> fail(c, "an unwrapOr result of type " + showTy(c.env, e.ty))
        }
        return
      }
      if args.count == 2 and isStdFn(c, sym, "Std.Collections", "mapGet") {
        lowerMapGet(c, args)
        return
      }
      if args.count == 1 and isStdFn(c, sym, "Std.CollectionsHost", "newListWithCapacity") {
        match args[0] {
          case TArgIn(cap) -> {
            // The capacity goes to a temp before `new; dup`: a branch inside it would meet a frame holding an
            // uninitialized object, which the stack map does not describe (the AST lowering's discipline).
            lowerExpr(c, cap)
            val capSlot = allocTemp(c, JInt)
            emitStore(c, capSlot, JInt)
            emit(c, LNew(className = "java/util/ArrayList"))
            emit(c, LDup)
            emitLoad(c, capSlot, JInt)
            emit(c, LInvokespecial(owner = "java/util/ArrayList", name = "<init>", params = [JInt], ret = JVoid))
          }
          case _ -> fail(c, "an out or inout capacity")
        }
        return
      }
      if args.count == 0 and isStdFn(c, sym, "Std.EnvironmentHost", "hostGetCommandLineArgs") {
        // The argv holder the entry-point wrapper fills (#5377), read with the ordering guard of #6587, as the AST
        // lowering's call-site interception does: the kernel's own body only panics.
        val argvTy = JArray(elem = stringJvm())
        emit(c, LGetstatic(owner = "__LyricJvmRuntime", name = "commandLineArgs", t = argvTy))
        val argvSlot = allocTemp(c, argvTy)
        emitStore(c, argvSlot, argvTy)
        emitLoad(c, argvSlot, argvTy)
        val argvOk = freshLabel(c)
        emit(c, LIfnonnull(label = argvOk))
        emitPanicMessage(
          c,
          "Std.Environment.args() was called before the JVM entry-point wrapper populated its argv holder (__LyricJvmRuntime.commandLineArgs is still null). This happens when a module-level `val` initializer calls Std.Environment.args() during class-loading of some OTHER class, which the JVM can run ahead of main() ever executing. Move the call into a function invoked explicitly from main() (or later), rather than a module-level initializer."
        )
        emit(c, LLabel(name = argvOk))
        emitLoad(c, argvSlot, argvTy)
        adaptCallResult(c, e, argvTy)
        return
      }
      val known = match calleeFor(c, sym, args.count) {
        case Some(cl) -> Some(value = cl)
        case None -> match overloadInstanceCallee(c, sym, args) {
          case Some(cl) -> Some(value = cl)
          case None -> match hostInstanceCallee(c, sym, args.count) {
            case Some(cl) -> Some(value = cl)
            case None -> match closedInstanceFallback(c, sym, args.count) {
              case Some(cl) -> Some(value = cl)
              case None -> hiddenExportCallee(c, sym)
            }
          }
        }
      }
      match known {
        case None -> fail(
          c,
          "a call of a function the code generator does not know: " +
            (match keyOfSym(c.env, sym) { case Some(k) -> k; case None -> "#" + toString(sym.id) })
        )
        case Some(cl) -> {
          // A free generic function the AST path specialises at its call sites has no erased method to call; only a member of
          // a generic type, one method of the type's class, is called through its erased signature (D1022).
          if typeArgs.count > 0 and not cl.isInstance {
            fail(
              c,
              genericCallRefusal() + (match keyOfSym(c.env, sym) { case Some(k) -> k; case None -> "#" + toString(sym.id) })
            )
            return
          }
          val skip = if cl.isInstance { 1 } else { 0 }
          if cl.params.count + skip != args.count {
            fail(c, "a call with defaulted or omitted arguments")
            return
          }
          var ai = 0
          // A protected type over a value is a class per value (`Ring__V3`), its methods those of the generic's name.
          var callOwner = cl.owner
          // The receiver of a method of an `impl` for another package's type (#10456) is the static method's first argument.
          var foreignRecv: Option[JvmType] = None
          if cl.isInstance and not cl.isInterface and args.count > 0 {
            match args[0] {
              case TArgIn(v) -> match receiverClassOf(c, v.ty) {
                // The holder's method declares the receiver as `jvmTyOf` of its type: its class, or `Object` for an
                // applied generic.
                case Some(name) -> if isForeignImplHolder(cl.owner, JRef(className = name)) {
                  foreignRecv = jvmTyOf(c.env, v.ty)
                }
                case None -> ()
              }
              case _ -> ()
            }
          }
          val backs: List[ElemStoreBack] = newList()
          val pins: List[Int] = newList()
          for a in args {
            match a {
              case TArgIn(v) -> {
                if ai >= skip and lowerCallbackArg(c, sym, cl, ai - skip, v, pins) {
                  ai = ai + 1
                  continue
                }
                lowerExpr(c, v)
                if ai >= skip {
                  match exprJvmTy(c, v) {
                    case Some(jt) -> adaptTo(c, jt, cl.params[ai - skip], "an argument")
                    case None -> fail(c, "an argument of type " + showTy(c.env, v.ty))
                  }
                } else if isSome(foreignRecv) {
                  match foreignRecv {
                    case Some(JRef(name)) -> if name != "java/lang/Object" { emit(c, LCheckcast(className = name)) }
                    case _ -> ()
                  }
                } else {
                  // A method call's receiver has the class of the method's owner: the checker types it so, and a value used as
                  // an interface goes through `Callee.Interface`, so no receiver is coerced here.  A receiver of another class
                  // (a generic record's, which is `Object`) is a fallback until the erasure pass covers it.
                  match unionRecvClass(c, v.ty) {
                    case Some(base) -> if base != cl.owner {
                      fail(c, "a receiver of class " + base + " for a method of " + cl.owner)
                    } else if not onlyLenArgsOf(v.ty) {
                      emit(c, LCheckcast(className = cl.owner))
                    }
                    case None -> match opaqueRecvClass(c, v.ty) {
                      // The receiver of a method an `impl` gives an opaque type (#9038) is a value of the type's own class.
                      case Some(ocls) -> if ocls != cl.owner {
                        fail(c, "a receiver of class " + ocls + " for a method of " + cl.owner)
                      }
                      // A distinct type's `impl` methods are methods of its wrapper class (#10509).
                      case None -> match distinctRecvClass(c, v.ty) {
                        case Some(dcls) -> if dcls != cl.owner {
                          fail(c, "a receiver of class " + dcls + " for a method of " + cl.owner)
                        }
                        case None -> match recordOf(c, v.ty, "a receiver") {
                          case Some(info) -> if info.cls != cl.owner and Str.startsWith(info.cls, cl.owner + "__V") {
                            callOwner = info.cls
                          } else if info.cls != cl.owner {
                            fail(c, "a receiver of class " + info.cls + " for a method of " + cl.owner)
                          } else if info.applied {
                            // A generic application is an `Object` on the stack.  A type with a value argument is a class per value on
                            // the AST path, not the one class `cl.owner` names.
                            if hasLenArg(v.ty) {
                              fail(c, "a receiver of a type with a value argument: " + showTy(c.env, v.ty))
                            } else {
                              emit(c, LCheckcast(className = cl.owner))
                            }
                          }
                          case None -> ()
                        }
                      }
                    }
                  }
                }
              }
              case TArgOut(pl) -> if ai >= skip {
                lowerPlaceRef(c, pl, cl.params[ai - skip], backs)
              } else {
                fail(c, "an out or inout receiver")
              }
              case TArgInout(pl) -> if ai >= skip {
                lowerPlaceRef(c, pl, cl.params[ai - skip], backs)
              } else {
                fail(c, "an out or inout receiver")
              }
            }
            ai = ai + 1
          }
          if cl.isInstance and cl.isInterface {
            var slots = 1
            for p in cl.params {
              slots = slots + (if isWide(p) { 2 } else { 1 })
            }
            emit(c, LInvokeinterface(owner = cl.owner, name = cl.name, params = cl.params, ret = cl.ret, argCount = slots))
          } else if cl.isInstance {
            match foreignRecv {
              case Some(rt) -> {
                val withRecv: List[JvmType] = newList()
                withRecv.add(rt)
                for t in cl.params {
                  withRecv.add(t)
                }
                emit(c, LInvokestatic(owner = cl.owner, name = cl.name, params = withRecv, ret = cl.ret))
              }
              case None -> emit(c, LInvokevirtual(owner = callOwner, name = cl.name, params = cl.params, ret = cl.ret))
            }
          } else {
            emit(c, LInvokestatic(owner = cl.owner, name = cl.name, params = cl.params, ret = cl.ret))
          }
          // A closure passed as a userdata pointer was pinned for the call: it is released once the C function has returned.
          for h in pins {
            emitLoad(c, h, JLong)
            emit(c, LInvokestatic(owner = "Lyric/Lyric$Callbacks", name = "releaseIfKept", params = [JLong], ret = JVoid))
          }
          adaptCallResult(c, e, cl.ret)
          if backs.count > 0 {
            match exprJvmTy(c, e) {
              case Some(rt) -> match rt {
                case JVoid -> emitElemStoreBacks(c, backs)
                case _ -> {
                  val keep = allocTemp(c, rt)
                  emitStore(c, keep, rt)
                  emitElemStoreBacks(c, backs)
                  emitLoad(c, keep, rt)
                }
              }
              case None -> fail(c, "a result of type " + showTy(c.env, e.ty) + " of a call with element places")
            }
          }
        }
      }
    }
    case Interface(iface, ifaceArgs, method, typeArgs) -> lowerInterfaceCall(
      c,
      e,
      iface,
      ifaceArgs,
      method,
      typeArgs,
      args
    )
    case Indirect(fv) -> lowerIndirectCall(c, e, fv, args)
    case Extern(m) -> lowerHostCall(c, e, m, args)
  }
}

/// An argument of a call of a C binding that adapts a Lyric closure to C (D229, D1249), or `false` when `v` is none.  A closure converted to
/// the callback type (`CvCallback`) is evaluated for its effects and replaced by the address of the upcall stub of the trampoline the
/// binding has for that parameter, `__lyric_cbt_<binding>_<index>`, which is what the AST lowering's `__lyric_cb_fnptr` does: the trampoline is
/// keyed by the callee and the argument index.  A closure passed as the userdata pointer (`CvClosureAsPointer`) is pinned in the handle table
/// for the call (`keepIfClosure`) and its handle left in a temporary in `pins`, which the call releases.
func lowerCallbackArg(
  c: in LCtx, sym: in SymbolId, cl: in TirCallee, index: in Int, v: in TExpr, pins: in List[Int]
): Bool {
  match v.kind {
    case XConvert(kind, inner) -> match kind {
      case CvCallback -> {
        if index >= cl.params.count or not isLongJvm(cl.params[index]) {
          fail(
            c,
            "a callback argument where the binding takes " +
              (if index < cl.params.count { typeDescriptor(cl.params[index]) } else { "nothing" })
          )
          return true
        }
        val name = match keyOfSym(c.env, sym) {
          case Some(k) -> match tirTopLevelFn(k) {
            case Some(n) -> n.name
            case None -> {
              fail(c, "a callback argument of a binding whose name is not a top-level function's")
              return true
            }
          }
          case None -> {
            fail(c, "a callback argument of a binding with no name")
            return true
          }
        }
        lowerExpr(c, inner)
        popValue(c, inner.ty)
        markHelper(c, "Lyric/Lyric$Callbacks")
        emit(
          c,
          LInvokestatic(
            owner = cl.owner,
            name = "__cbstub$__lyric_cbt_" + name + "_" + toString(index) + "$addr",
            params = newList(),
            ret = JLong
          )
        )
        true
      }
      case CvClosureAsPointer -> {
        if index >= cl.params.count or not isLongJvm(cl.params[index]) {
          fail(
            c,
            "a closure passed as a pointer where the binding takes " +
              (if index < cl.params.count { typeDescriptor(cl.params[index]) } else { "nothing" })
          )
          return true
        }
        markHelper(c, "Lyric/Lyric$Callbacks")
        val o = allocTemp(c, objectJvm())
        val h = allocTemp(c, JLong)
        lowerExpr(c, inner)
        emitStore(c, o, objectJvm())
        emitLoad(c, o, objectJvm())
        emit(c, LInvokestatic(owner = "Lyric/Lyric$Callbacks", name = "keepIfClosure", params = [objectJvm()], ret = JLong))
        emitStore(c, h, JLong)
        emitLoad(c, o, objectJvm())
        emitLoad(c, h, JLong)
        emit(c, LInvokestatic(owner = "Lyric/Lyric$Callbacks", name = "userdata", params = [objectJvm(), JLong], ret = JLong))
        pins.add(h)
        true
      }
      case _ -> false
    }
    case _ -> false
  }
}

func isLongJvm(t: in JvmType): Bool {
  match t {
    case JLong -> true
    case _ -> false
  }
}

/// A call of a wire's generated factory (`App.bootstrap(provided...)`, or the accessor of an exposed binding): a static method of the
/// wire's class, from the code generator's registry by `<Wire>.<member>`.  `owner` is the wire's `Pkg::Name` key.
func lowerWireCall(c: in LCtx, e: in TExpr, owner: in String, member: in String, args: in List[TArg]): Unit {
  val wireName = match Str.lastIndexOf(owner, "::") { case Some(i) -> Str.substring(owner, i + 2); case None -> owner }
  val cl = match c.env.lookups.wireMember(wireName + "." + member, args.count) {
    case Some(x) -> x
    case None -> {
      fail(c, "a call of the wire " + wireName + "." + member + " the code generator does not know")
      return
    }
  }
  if cl.params.count != args.count {
    fail(c, "a wire call with omitted arguments")
    return
  }
  var ai = 0
  for a in args {
    match a {
      case TArgIn(v) -> {
        lowerExpr(c, v)
        match exprJvmTy(c, v) {
          case Some(jt) -> adaptTo(c, jt, cl.params[ai], "a wire argument")
          case None -> fail(c, "a wire argument of type " + showTy(c.env, v.ty))
        }
      }
      case _ -> fail(c, "an out or inout argument of a wire call")
    }
    ai = ai + 1
  }
  emit(c, LInvokestatic(owner = cl.owner, name = cl.name, params = cl.params, ret = cl.ret))
  adaptCallResult(c, e, cl.ret)
}

/// The result of a call as the class the node's type names: the function the AST lowering emitted may return `Object` or
/// another class for a `Self` or an erased result, so a reference result is cast to the class the TIR expects.
func adaptCallResult(c: in LCtx, e: in TExpr, ret: in JvmType): Unit {
  // `ireturn` from a method returning `byte` narrows the value to the signed byte; the canonical form is the unsigned one (D1024).
  maskIfByte(c, ret)
  match ret {
    // An erased result (`Object`) read at a primitive type stays an `Object`: the erasure pass wraps the call in `CvUnerase`.
    case JRef(_) -> match exprJvmTy(c, e) {
      case Some(JRef(cls)) -> adaptTo(c, ret, JRef(className = cls), "a call result")
      // An erased slot's `Object` read as an array (a `slice[T]` result at `Byte`, D1521): the array the slice is, as the erased slot holds it.
      case Some(JArray(el)) -> if isObjectJvm(ret) {
        emitUnerase(c, JArray(elem = el))
      } else {
        adaptTo(c, ret, JArray(elem = el), "a call result")
      }
      case Some(_) -> ()
      case None -> ()
    }
    case JArray(_) -> match exprJvmTy(c, e) {
      case Some(want) -> adaptTo(c, ret, want, "a call result")
      case None -> ()
    }
    case _ -> ()
  }
}

/// `recv.m(args)` through the interface `iface`: `invokeinterface` against the interface's method, from the code
/// generator's `<interface class>#<method>` registry.
func lowerInterfaceCall(
  c: in LCtx,
  e: in TExpr,
  iface: in SymbolId,
  ifaceArgs: in List[Ty],
  method: in SymbolId,
  typeArgs: in List[Ty],
  args: in List[TArg],
): Unit {
  val cls = match ifaceClassOf(c.env, iface) {
    case Some(k) -> k
    case None -> {
      fail(c, "a call through an interface the code generator does not emit")
      return
    }
  }
  val m = match keyOfSym(c.env, method) {
    case Some(k) -> match tirMethodKey(k) {
      case Some(m) -> m
      case None -> {
        fail(c, "an interface method with the key " + k)
        return
      }
    }
    case None -> {
      fail(c, "an interface method with no key")
      return
    }
  }
  val dupKey = m.pkg + "::" + m.owner + "::" + m.name
  val overloaded = c.env.dupMethods.containsKey(dupKey)
  if overloaded and c.env.dupMethods.containsKey(dupKey + "/" + toString(m.arity)) {
    fail(c, "an overloaded interface method")
    return
  }
  val cl = match c.env.lookups.method(cls + "#" + m.name + (if overloaded { "/" + toString(m.arity - 1) } else { "" })) {
    case Some(cl) -> cl
    case None -> {
      fail(c, "an interface method the code generator does not know: " + cls + "#" + m.name)
      return
    }
  }
  if not cl.isInterface or cl.params.count + 1 != args.count {
    fail(c, "an interface call with defaulted or omitted arguments")
    return
  }
  var ai = 0
  var slots = 1
  val backs: List[ElemStoreBack] = newList()
  for a in args {
    match a {
      case TArgIn(v) -> {
        lowerExpr(c, v)
        if ai > 0 {
          match exprJvmTy(c, v) {
            case Some(jt) -> adaptTo(c, jt, cl.params[ai - 1], "an argument")
            case None -> fail(c, "an argument of type " + showTy(c.env, v.ty))
          }
          slots = slots + (if isWide(cl.params[ai - 1]) { 2 } else { 1 })
        } else if ifaceArgs.count > 0 {
          // A value of a generic interface is an `Object` on the stack (D1023).
          emit(c, LCheckcast(className = cls))
        }
      }
      // A place passed by reference is one object, whatever its type.
      case TArgOut(pl) -> if ai > 0 {
        lowerPlaceRef(c, pl, cl.params[ai - 1], backs)
        slots = slots + 1
      } else {
        fail(c, "an out or inout receiver")
      }
      case TArgInout(pl) -> if ai > 0 {
        lowerPlaceRef(c, pl, cl.params[ai - 1], backs)
        slots = slots + 1
      } else {
        fail(c, "an out or inout receiver")
      }
    }
    ai = ai + 1
  }
  emit(c, LInvokeinterface(owner = cl.owner, name = cl.name, params = cl.params, ret = cl.ret, argCount = slots))
  adaptCallResult(c, e, cl.ret)
  if backs.count > 0 {
    match exprJvmTy(c, e) {
      case Some(rt) -> match rt {
        case JVoid -> emitElemStoreBacks(c, backs)
        case _ -> {
          val keep = allocTemp(c, rt)
          emitStore(c, keep, rt)
          emitElemStoreBacks(c, backs)
          emitLoad(c, keep, rt)
        }
      }
      case None -> fail(c, "a result of type " + showTy(c.env, e.ty) + " of a call with element places")
    }
  }
}

/// The class and fields of the record a value of type `t` is an instance of, when it is a record of the unit the code
/// generator has laid out.
func recordOf(c: in LCtx, t: in Ty, what: in String): Option[RecInfo] {
  match t {
    case TNamed(sym, args) -> match recordClassOf(c.env, sym) {
      case None -> {
        fail(c, what + " of " + showTy(c.env, t))
        None
      }
      case Some(rcls) -> {
        // A protected type over a value is its own class per value (`Ring__V3`).
        val vcls = valueClassOf(c.env, sym, args)
        val cls = match vcls { case Some(v) -> v; case None -> rcls }
        match c.env.lookups.layout(cls) {
          case None -> {
            fail(c, what + " of " + cls + ", which has no layout")
            None
          }
          case Some(fields) -> Some(
            value = RecInfo(
              cls = cls,
              fields = fields,
              applied = args.count > 0 and not isSome(vcls) and
                not (onlyLenArgs(args) and isDeclaredRecord(c.env, sym))
            )
          )
        }
      }
    }
    case _ -> {
      fail(c, what + " of " + showTy(c.env, t))
      None
    }
  }
}

/// The class of a non-generic opaque type a receiver of type `t` is a value of.
func opaqueRecvClass(c: in LCtx, t: in Ty): Option[String] {
  match t {
    case TNamed(sym, args) -> if args.count == 0 { opaqueClassOf(c.env, sym) } else { None }
    case _ -> None
  }
}

/// The wrapper class of a distinct or range type a receiver of type `t` is a value of.
func distinctRecvClass(c: in LCtx, t: in Ty): Option[String] {
  match t {
    case TNamed(sym, _) -> match distinctRepOf(c.env, sym) { case Some(d) -> Some(value = d.cls); case None -> None }
    case _ -> None
  }
}

/// The base class of the union a receiver of type `t` is a value of (`Pkg/Union`, an interface of the code generator's), the class a method
/// of the union's `impl` is owned by.
func unionRecvClass(c: in LCtx, t: in Ty): Option[String] {
  match t {
    case TNamed(sym, _) -> unionBaseOf(c.env, sym)
    case _ -> None
  }
}

/// Whether every type argument of `t` is a value (an array length): a union over type arguments is an `Object` on the stack.
func onlyLenArgsOf(t: in Ty): Bool {
  match t {
    case TNamed(_, args) -> onlyLenArgs(args)
    case _ -> true
  }
}

record RecInfo {
  cls: String
  fields: List[TirField]
  applied: Bool
}

/// The layout of an opaque type: its fields are private behind public `$name()` accessors and its constructor, public too, takes
/// them in order, so a construction and a field read lower like a record's, through the accessor.  The type may be another
/// package's: an instance of one of its generics, specialised in the consumer, reads and writes the fields as the declaring
/// package would (D173); the checker has already enforced who may name them.
func opaqueOf(c: in LCtx, t: in Ty): Option[RecInfo] {
  match t {
    case TNamed(sym, args) -> match opaqueClassOf(c.env, sym) {
      case None -> None
      case Some(cls) -> {
        match c.env.lookups.layout(cls) {
          case None -> None
          case Some(fields) -> Some(value = RecInfo(cls = cls, fields = fields, applied = not onlyLenArgs(args)))
        }
      }
    }
    case _ -> None
  }
}

func fieldDescriptors(fields: in List[TirField]): List[JvmType] {
  val res: List[JvmType] = newList()
  for f in fields {
    res.add(unitStorageType(f.ty))
  }
  res
}

/// Lowers the receiver of a field access to the record class: a generic application is an `Object` on the stack.
func lowerRecordRecv(c: in LCtx, recv: in TExpr, info: in RecInfo): Unit {
  lowerExpr(c, recv)
  if info.applied {
    emit(c, LCheckcast(className = info.cls))
  }
}

/// `new C(values)`: the field values are evaluated and spilled first, so no branch target falls between `new` and its
/// constructor call.
func emitNewRecord(c: in LCtx, info: in RecInfo, slots: in List[Int]): Unit {
  emit(c, LNew(className = info.cls))
  emit(c, LDup)
  var i = 0
  for f in info.fields {
    emitLoad(c, slots[i], f.ty)
    i = i + 1
  }
  emit(c, LInvokespecial(owner = info.cls, name = "<init>", params = fieldDescriptors(info.fields), ret = JVoid))
}

/// Lowers `value` for the slot of a field of JVM type `slotTy` and spills it to a fresh slot.
func spillFieldValue(c: in LCtx, value: in TExpr, slotTy: in JvmType, slots: in List[Int]): Unit {
  match exprJvmTy(c, value) {
    case None -> fail(c, "a field value of type " + showTy(c.env, value.ty))
    case Some(vt) -> {
      lowerExpr(c, value)
      // A field of an opaque generic's type parameter holds an `Object`: a primitive is boxed into it, and the one `Unit` value is a `null`
      // there (`adaptTo`, D271).
      match (boxOf(vt), isObjectJvm(slotTy)) {
        case (Some(bx), true) -> emit(c, bx)
        case _ -> adaptTo(c, vt, slotTy, "a field value")
      }
      val slot = allocTemp(c, slotTy)
      emitStore(c, slot, slotTy)
      slots.add(slot)
    }
  }
}

/// The class and fields of the union case `sym`, when the code generator has laid it out.
func caseOf(c: in LCtx, sym: in SymbolId, what: in String): Option[RecInfo] {
  match caseClassOf(c.env, sym) {
    case None -> {
      fail(c, what + " of a case outside the unit")
      None
    }
    case Some(cls) -> match c.env.lookups.layout(cls) {
      case None -> {
        fail(c, what + " of " + cls + ", which has no layout")
        None
      }
      case Some(fields) -> Some(value = RecInfo(cls = cls, fields = fields, applied = false))
    }
  }
}

func isCaseSym(c: in LCtx, sym: in SymbolId): Bool {
  match mapGet(c.env.entries, sym.id) {
    case Some(en) -> match en.kind { case TSkCase -> true; case _ -> false }
    case None -> false
  }
}

/// The name and JVM type of a module-level `val` of the unit's own package, found through the code generator.
func globalOf(c: in LCtx, sym: in SymbolId, what: in String): Option[(String, JvmType)] {
  match keyOfSym(c.env, sym) {
    case None -> {
      fail(c, what + " of a global with no key")
      None
    }
    case Some(key) -> match Str.indexOf(key, "::") {
      case None -> {
        fail(c, what + " of " + key)
        None
      }
      case Some(sep) -> {
        val name = Str.substring(key, sep + 2)
        val isVal = match mapGet(c.env.entries, sym.id) {
          case Some(en) -> match en.kind { case TSkVal -> true; case _ -> false }
          case None -> false
        }
        if Str.substring(key, 0, sep) != c.env.pkg or Str.contains(name, "::") or not isVal {
          fail(c, what + " of " + key + ", which is not a val of the unit")
          return None
        }
        match c.env.lookups.global(name) {
          case Some(t) -> Some(value = (name, t))
          case None -> {
            fail(c, what + " of " + key + ", which the code generator has no static for")
            None
          }
        }
      }
    }
  }
}

/// A module-level `val` of another package: the declaring package's class and the field's JVM type, from the code
/// generator's registry.
func importedGlobalOf(c: in LCtx, sym: in SymbolId): Option[(String, String, JvmType)] {
  // A specialisation of another package's generic carries no entry for a `val` its body reads; the registry below holds only
  // `val`s, so it decides.
  val isVal = match mapGet(c.env.entries, sym.id) {
    case Some(en) -> match en.kind { case TSkVal -> true; case _ -> false }
    case None -> true
  }
  if not isVal {
    return None
  }
  match keyOfSym(c.env, sym) {
    case None -> None
    case Some(key) -> match Str.indexOf(key, "::") {
      case None -> None
      case Some(sep) -> {
        val pkg = Str.substring(key, 0, sep)
        val name = Str.substring(key, sep + 2)
        if pkg == c.env.pkg or Str.contains(name, "::") {
          return None
        }
        match c.env.lookups.importedVal(dottedToPath(pkg) + "/val:" + name) {
          case Some(v) -> Some(value = (v.owner, name, v.ty))
          case None -> None
        }
      }
    }
  }
}

/// A top-level function used as a value: a closure class with no captures whose `invoke` unpacks the argument array,
/// calls the function and boxes the result, as a lambda `{ a, b -> f(a, b) }` would.
func lowerFnRef(c: in LCtx, e: in TExpr, sym: in SymbolId): Unit {
  val ptys: List[Ty] = newList()
  var rty: Ty = tyUnit()
  match e.ty {
    case TFunc(ps, r, _) -> {
      for p in ps {
        match p.mode {
          case TMIn -> ptys.add(p.ty)
          case _ -> {
            fail(c, "a function reference with an out or inout parameter")
            return
          }
        }
      }
      rty = r
    }
    case _ -> {
      fail(c, "a function reference of type " + showTy(c.env, e.ty))
      return
    }
  }
  val cl = match calleeFor(c, sym, ptys.count) {
    case Some(x) -> x
    case None -> {
      fail(
        c,
        "a reference to a function the code generator does not know: " +
          (match keyOfSym(c.env, sym) { case Some(k) -> k; case None -> "#" + toString(sym.id) })
      )
      return
    }
  }
  if cl.isInstance or cl.params.count != ptys.count {
    fail(c, "a reference to a function with another arity than its type")
    return
  }
  val cls = lambdaClassBase(c.env) + "$TirLam$" + toString(c.env.emitted.shapes.count)
  c.env.emitted.shapes.add("lambda#" + cls, cls)
  markHelper(c, lambdaIface())
  val bodyCtx = LCtx(
    env = c.env,
    fnSym = c.fnSym,
    localNames = c.localNames,
    retTy = objectJvm(),
    retTirTy = rty,
    insns = newList(),
    slots = newMap(),
    slotTys = newMap(),
    nextSlot = [2],
    nextLabel = [0],
    failures = newList(),
    loops = newList(),
    targets = newMap(),
    lambdaRet = Some(value = rty)
  )
  var pi = 0
  for p in ptys {
    val jt = match jvmTyOf(c.env, p) {
      case Some(t) -> t
      case None -> {
        fail(c, "a function reference with a parameter of type " + showTy(c.env, p))
        return
      }
    }
    match jt {
      case JVoid -> {
        fail(c, "a function reference with a Unit parameter")
        return
      }
      case _ -> ()
    }
    emit(bodyCtx, LAload(slot = 1))
    emit(bodyCtx, LIconst(v = pi))
    emit(bodyCtx, LAaload)
    emitUnerase(bodyCtx, jt)
    adaptTo(bodyCtx, jt, cl.params[pi], "an argument")
    pi = pi + 1
  }
  emit(bodyCtx, LInvokestatic(owner = cl.owner, name = cl.name, params = cl.params, ret = cl.ret))
  if hasValue(rty) {
    match jvmTyOf(c.env, rty) {
      case Some(rt) -> adaptTo(bodyCtx, cl.ret, rt, "a result")
      case None -> fail(c, "a function reference with a result of type " + showTy(c.env, rty))
    }
  }
  emitResult(bodyCtx, hasValue(rty), rty)
  if bodyCtx.failures.count > 0 {
    fail(c, bodyCtx.failures[0])
    return
  }
  emit(c, LNew(className = cls))
  emit(c, LDup)
  emit(c, LInvokespecial(owner = cls, name = "<init>", params = newList(), ret = JVoid))
  c.env.emitted.closures.add(
    LClosure(
      closureClass = cls,
      ifaceClass = lambdaIface(),
      ifaceMethod = "invoke",
      captures = newList(),
      methodParams = [objectArrayJvm()],
      methodRet = objectJvm(),
      bodyInsns = bodyCtx.insns,
      bodyMaxLocals = bodyCtx.nextSlot[0],
      extraMethods = newList()
    )
  )
}

func lowerGlobalRead(c: in LCtx, e: in TExpr, sym: in SymbolId, typeArgs: in List[Ty]): Unit {
  if typeArgs.count > 0 {
    fail(c, "a read of a generic global")
    return
  }
  match mapGet(c.env.entries, sym.id) {
    case Some(en) -> match en.kind { case TSkFunc -> { lowerFnRef(c, e, sym); return }; case _ -> () }
    case None -> ()
  }
  // A function of another package of the bundle, used as a value (`ListLogic.update`), has no function entry in this unit; its key has a
  // parameter list and a val's has not, and a call of it is linked the same way (D1257).
  match keyOfSym(c.env, sym) {
    case Some(key) -> match tirTopLevelFn(key) { case Some(_) -> { lowerFnRef(c, e, sym); return }; case None -> () }
    case None -> ()
  }
  pushGlobalVal(c, sym)
}

/// Pushes the value of the global `val` (or `config` field) `sym`: an imported one from its class, else one of the unit's package.
func pushGlobalVal(c: in LCtx, sym: in SymbolId): Unit {
  match importedGlobalOf(c, sym) {
    case Some((owner, name, t)) -> {
      emit(c, LGetstatic(owner = owner, name = name, t = t))
      maskIfByte(c, t)
      return
    }
    case None -> ()
  }
  match configFieldOf(c, sym) {
    case Some((cls, name, t)) -> {
      emit(c, LGetstatic(owner = cls, name = name, t = t))
      maskIfByte(c, t)
      return
    }
    case None -> ()
  }
  match wireMemberOf(c, sym) {
    case Some((cls, name, t)) -> {
      emit(c, LGetstatic(owner = cls, name = name, t = t))
      maskIfByte(c, t)
      return
    }
    case None -> ()
  }
  match globalOf(c, sym, "a global read") {
    case Some((name, t)) -> {
      emit(c, LGetstatic(owner = dottedToPath(c.env.pkg), name = name, t = t))
      maskIfByte(c, t)
    }
    case None -> ()
  }
}

/// A field of a `config { }` block of the unit's package as the class of the block, the field's name and its JVM type, from the key
/// `Pkg::Block::field`: the code generator emits one class per block with a static field per config field (#3228).
func configFieldOf(c: in LCtx, sym: in SymbolId): Option[(String, String, JvmType)] {
  match keyOfSym(c.env, sym) {
    case None -> None
    case Some(key) -> match Str.indexOf(key, "::") {
      case None -> None
      case Some(sep) -> {
        val rest = Str.substring(key, sep + 2)
        match Str.indexOf(rest, "::") {
          case None -> None
          case Some(sep2) -> {
            val block = Str.substring(rest, 0, sep2)
            val field = Str.substring(rest, sep2 + 2)
            if Str.substring(key, 0, sep) != c.env.pkg or Str.contains(field, "::") {
              None
            } else {
              match c.env.lookups.configField(block + "/" + field) {
                case Some(t) -> Some(value = (dottedToPath(c.env.pkg) + "/" + block, field, t))
                case None -> None
              }
            }
          }
        }
      }
    }
  }
}

/// A member of a `wire` block of the unit's package as the wire's class, the member's name and its JVM type, from the key
/// `Pkg::Wire::member`: a read inside a binding initialiser is a `getstatic` of the wire class's field, which `bootstrap` has stored by then
/// (D1444).  None for a symbol that is not a member of a wire the typed IR carries.
func wireMemberOf(c: in LCtx, sym: in SymbolId): Option[(String, String, JvmType)] {
  val key = match keyOfSym(c.env, sym) { case Some(k) -> k; case None -> return None }
  val sep = match Str.indexOf(key, "::") { case Some(i) -> i; case None -> return None }
  if Str.substring(key, 0, sep) != c.env.pkg {
    return None
  }
  val rest = Str.substring(key, sep + 2)
  val sep2 = match Str.indexOf(rest, "::") { case Some(i) -> i; case None -> return None }
  val wire = Str.substring(rest, 0, sep2)
  val member = Str.substring(rest, sep2 + 2)
  if Str.contains(member, "::") {
    return None
  }
  val declared = c.env.wireMembers.containsKey(key)
  if not declared {
    return None
  }
  val ty = match mapGet(c.env.entries, sym.id) {
    case Some(en) -> match en.ty { case Some(t) -> t; case None -> return None }
    case None -> return None
  }
  match jvmTyOf(c.env, ty) {
    case Some(jt) -> Some(value = (dottedToPath(c.env.pkg) + "/" + wire, member, jt))
    case None -> None
  }
}

/// The enum case `sym` as its class and case name, `Pkg/Color` and `Red` from the key `Pkg::Color::Red`.
func enumCaseOf(c: in LCtx, sym: in SymbolId): Option[(String, String)] {
  match keyOfSym(c.env, sym) {
    case None -> None
    case Some(key) -> match Str.indexOf(key, "::") {
      case None -> None
      case Some(sep) -> {
        val rest = Str.substring(key, sep + 2)
        match Str.indexOf(rest, "::") {
          case None -> None
          case Some(sep2) -> {
            val cls = dottedToPath(Str.substring(key, 0, sep)) + "/" + Str.substring(rest, 0, sep2)
            val caseName = Str.substring(rest, sep2 + 2)
            val declared = match c.env.lookups.enumCaseOwner("enumpkg:" + Str.substring(key, 0, sep) + "." + caseName) {
              case Some(o) -> o == cls
              case None -> false
            }
            if c.env.lookups.isEnum(cls) or declared {
              Some(value = (cls, caseName))
            } else {
              None
            }
          }
        }
      }
    }
  }
}

func lowerConstruct(c: in LCtx, e: in TExpr, sym: in SymbolId, fields: in List[TExpr]): Unit {
  match enumCaseOf(c, sym) {
    case Some((cls, name)) -> {
      emit(c, LGetstatic(owner = cls, name = name, t = JRef(className = cls)))
      return
    }
    case None -> ()
  }
  val infoOpt = if isCaseSym(c, sym) {
    caseOf(c, sym, "a construction")
  } else {
    match opaqueOf(c, e.ty) {
      case Some(i) -> Some(value = i)
      case None -> recordOf(c, e.ty, "a construction")
    }
  }
  val info = match infoOpt { case Some(i) -> i; case None -> return }
  if info.fields.count != fields.count {
    fail(c, "a construction with " + toString(fields.count) + " of " + toString(info.fields.count) + " fields")
    return
  }
  val slots: List[Int] = newList()
  var i = 0
  for f in fields {
    spillFieldValue(c, f, info.fields[i].ty, slots)
    i = i + 1
  }
  if c.failures.count == 0 {
    emitNewRecord(c, info, slots)
    // A case is built as its own class; the value has its union's type, so the stack says so (two branches of an `if`
    // that build different cases join as the union, not as `Object`).
    if isCaseSym(c, sym) {
      match jvmTyOf(c.env, e.ty) {
        case Some(JRef(base)) -> if base != "java/lang/Object" { emit(c, LCheckcast(className = base)) }
        case _ -> ()
      }
    }
  }
}

func lowerField(c: in LCtx, e: in TExpr, recv: in TExpr, f: in FieldRef): Unit {
  lowerFieldWith(c, e, recv, f, false)
}

/// A field read whose type is a typed primitive array but whose class layout is the `ArrayList` of a generic record's `array[N, T]`
/// (D1199): reading it yields a fresh array, so an element written through the read is not seen by the record.
func isListLayoutArrayField(c: in LCtx, e: in TExpr): Bool {
  match e.kind {
    case XField(recv, f) -> match primArrayElemOf(e.ty) {
      case None -> false
      case Some(_) -> match recv.ty {
        case TNamed(sym, _) -> match recordClassOf(c.env, sym) {
          case None -> false
          case Some(cls) -> match c.env.lookups.layout(cls) {
            case None -> false
            case Some(fields) -> f.index >=
              0 and
              f.index <
                fields.count and
              isArrayListJvmTy(
                fields[f.index].ty
              )
          }
        }
        case _ -> false
      }
    }
    case _ -> false
  }
}

/// `lowerField`; with `rawList` an `ArrayList` layout field is left as the list it is, for an element write to go through.
func lowerFieldWith(c: in LCtx, e: in TExpr, recv: in TExpr, f: in FieldRef, rawList: in Bool): Unit {
  val opq = opaqueOf(c, recv.ty)
  val isOpq = match opq { case Some(_) -> true; case None -> false }
  val info = match opq {
    case Some(i) -> i
    case None -> match recordOf(c, recv.ty, "a field read") { case Some(i) -> i; case None -> return }
  }
  if f.index < 0 or f.index >= info.fields.count {
    fail(c, "a field read outside the layout")
    return
  }
  val layoutTy = info.fields[f.index].ty
  match exprJvmTy(c, e) {
    case Some(nodeTy) -> if typeDescriptor(nodeTy) != typeDescriptor(layoutTy) {
      match nodeTy {
        // A slice is an `Object[]` read from the erased slot (`emitUneraseSlice` normalises an `ArrayList`); only a typed
        // primitive array differs from what the slot holds.
        case JArray(el) -> match el {
          case JRef(_) -> ()
          // A typed primitive array read from the `Object` slot of a generic record's field: the slot holds the array itself.
          case _ -> if not isObjectJvm(layoutTy) and not (isArrayListJvmTy(layoutTy) and isPrimArrayElem(el)) {
            fail(c, "an array field of a generic record read at another layout")
            return
          }
        }
        case _ -> ()
      }
    }
    case None -> ()
  }
  lowerRecordRecv(c, recv, info)
  if isOpq {
    val noParams: List[JvmType] = newList()
    emit(c, LInvokevirtual(owner = info.cls, name = "$" + f.name, params = noParams, ret = layoutTy))
    maskIfByte(c, layoutTy)
    // A field of the type parameter holds an `Object`; read at a primitive instance it is unboxed.
    match exprJvmTy(c, e) {
      case Some(nodeTy) -> if isObjectJvm(layoutTy) and not isObjectJvm(nodeTy) { emitUnerase(c, nodeTy) }
      case None -> ()
    }
  } else {
    emitGetfieldMasked(c, info.cls, f.name, layoutTy)
    val _ = narrowInstanceSlot(c, layoutTy, e.ty)
    match exprJvmTy(c, e) {
      case Some(JArray(el)) -> match el {
        case JRef(_) -> ()
        case _ -> if isObjectJvm(layoutTy) {
          emit(c, LCheckcast(className = typeDescriptor(JArray(elem = el))))
        } else if isArrayListJvmTy(layoutTy) and isPrimArrayElem(el) and not rawList {
          // A generic record's `array[N, T]` field is an `ArrayList`; read at a primitive element it is a fresh typed array, as the
          // AST lowering's `emitListToPrimArrayJvm` has it (#8041).
          emitListToPrimArray(c, el)
        }
      }
      case _ -> ()
    }
  }
}

/// The declared type of field `i` of the record type `t`, from its entry: what the JVM layout cannot say (an `array[N, T]` of a
/// reference element and a `List` are both an `ArrayList`).
func declaredFieldTy(c: in LCtx, t: in Ty, i: in Int): Option[Ty] {
  match t {
    case TNamed(sym, _) -> match mapGet(c.env.entries, sym.id) {
      case Some(en) -> if i >= 0 and i < en.fields.count {
        Some(value = en.fields[i].ty)
      } else {
        None
      }
      case None -> None
    }
    case _ -> None
  }
}

func lowerCopy(c: in LCtx, e: in TExpr, base: in TExpr, updates: in List[TFieldUpdate]): Unit {
  val info = match recordOf(c, e.ty, "a copy") { case Some(i) -> i; case None -> return }
  lowerRecordRecv(c, base, info)
  val baseTy = JRef(className = info.cls)
  val baseSlot = allocTemp(c, baseTy)
  emitStore(c, baseSlot, baseTy)
  // The updates run in source order, after the base.
  val updated: Map[Int, Int] = newMap()
  for u in updates {
    if u.field.index < 0 or u.field.index >= info.fields.count {
      fail(c, "a copy of a field outside the layout")
      return
    }
    val one: List[Int] = newList()
    spillFieldValue(c, u.value, info.fields[u.field.index].ty, one)
    if one.count == 1 {
      updated.add(u.field.index, one[0])
    }
  }
  val slots: List[Int] = newList()
  var i = 0
  for fld in info.fields {
    match mapGet(updated, i) {
      case Some(sl) -> slots.add(sl)
      case None -> {
        // An `array[N, T]` of a non-primitive element is an `ArrayList`, which the layout cannot tell from a `List` (shared by a
        // copy): the declared field type says which, and the array is copied shallowly as `XArrayCopy` does.  A typed primitive
        // array is copied below.
        emitLoad(c, baseSlot, baseTy)
        emit(c, LGetfield(owner = info.cls, name = fld.name, t = fld.ty))
        match fld.ty {
          case JRef(cls) -> if cls == "java/util/ArrayList" {
            match declaredFieldTy(c, e.ty, i) {
              case Some(TArray(len, el)) -> emitArrayCopyOnStack(c, TArray(len = len, element = el))
              case Some(bt) -> if isBufferTy(bt) { emitArrayCopyOnStack(c, bt) }
              case None -> fail(c, "a copy of a record with an array field")
            }
          }
          case _ -> ()
        }
        // A fixed array has value semantics: the copy holds its own array, not the original's.
        match fld.ty {
          case JArray(el) -> match el {
            case JRef(_) -> ()
            case _ -> {
              emit(c, LDup)
              emit(c, LArraylength)
              emit(c, LInvokestatic(owner = "java/util/Arrays", name = "copyOf", params = [fld.ty, JInt], ret = fld.ty))
            }
          }
          case _ -> ()
        }
        val sl = allocTemp(c, fld.ty)
        emitStore(c, sl, fld.ty)
        slots.add(sl)
      }
    }
    i = i + 1
  }
  if c.failures.count == 0 {
    emitNewRecord(c, info, slots)
  }
}

/// `x op= y` where `x` has the distinct type `placeTy` and its value is on the stack: both are unwrapped down to the value the
/// operator works on (a distinct type may wrap another), and the result is wrapped again, innermost first, through each `from`.
func lowerDistinctCompoundOp(c: in LCtx, placeTy: in Ty, op: in AssignKind, value: in TExpr): Unit {
  requireSameTy(c, value.ty, placeTy, "a compound assignment")
  val chain: List[DistinctRep] = newList()
  var t = placeTy
  var wrapped = true
  while wrapped {
    match distinctOperand(c, t) {
      case Some((_, d)) -> {
        chain.add(d)
        t = scalarRepresentation(d.underTy)
      }
      case None -> wrapped = false
    }
  }
  emitUnwrapChain(c, chain)
  val isByte = match t { case TPrim(TPByte) -> true; case _ -> false }
  if isByte {
    maskUnsignedByte(c)
  }
  lowerExpr(c, value)
  emitUnwrapChain(c, chain)
  val bop = compoundOperator(op)
  if isStringTy(t) {
    match op {
      case AkAdd -> concatStrings(c)
      case _ -> fail(c, "a compound assignment on " + showTy(c.env, placeTy))
    }
  } else if isByte {
    maskUnsignedByte(c)
    lowerByteArith(c, bop)
  } else {
    val k = match primOf(c, t, "a compound assignment") { case Some(k) -> k; case None -> return }
    lowerArithOp(c, k, bop)
  }
  var i = chain.count - 1
  while i >= 0 {
    emit(
      c,
      LInvokestatic(owner = chain[i].cls, name = "from", params = [chain[i].under], ret = JRef(className = chain[i].cls))
    )
    i = i - 1
  }
}

/// The wrapper on top of the stack replaced by the value it holds, through every level of `chain`.
func emitUnwrapChain(c: in LCtx, chain: in List[DistinctRep]): Unit {
  for d in chain {
    emit(c, LInvokevirtual(owner = d.cls, name = "$value", params = newList(), ret = d.under))
  }
}

/// `recv.field = value`: the receiver is on the stack before the value, as `putfield` wants.
/// The current value of a place is on the stack: applies `op` with `value` (`s += "x"` is the concatenation, a number's is its
/// arithmetic with the overflow check).
func lowerCompoundOp(c: in LCtx, placeTy: in Ty, op: in AssignKind, value: in TExpr): Unit {
  if isStringTy(placeTy) {
    match op {
      case AkAdd -> if isStringTy(value.ty) {
        lowerExpr(c, value)
        concatStrings(c)
      } else {
        fail(c, "a String compound assignment with an operand of type " + showTy(c.env, value.ty))
      }
      case _ -> fail(c, "a compound assignment on String")
    }
    return
  }
  match placeTy {
    case TPrim(TPByte) -> {
      requireSameTy(c, value.ty, placeTy, "a compound assignment")
      maskUnsignedByte(c)
      lowerExpr(c, value)
      maskUnsignedByte(c)
      val bop = compoundOperator(op)
      lowerByteArith(c, bop)
      return
    }
    case _ -> ()
  }
  match distinctOperand(c, placeTy) {
    case Some(_) -> {
      lowerDistinctCompoundOp(c, placeTy, op, value)
      return
    }
    case None -> ()
  }
  match derivedRecordOperand(c, placeTy) {
    case Some(info) -> {
      requireSameTy(c, value.ty, placeTy, "a compound assignment")
      val recTy = JRef(className = info.cls)
      val a = allocTemp(c, recTy)
      val b = allocTemp(c, recTy)
      lowerExpr(c, value)
      emitStore(c, b, recTy)
      emitStore(c, a, recTy)
      emitRecordArith(c, placeTy, info, a, b, compoundOperator(op))
      return
    }
    case None -> ()
  }
  // The operator works on the integers a range type is held as; the result is checked against the range below.
  val k = match primOf(c, unrefined(placeTy), "a compound assignment") { case Some(k) -> k; case None -> return }
  requireSameTy(c, unrefined(value.ty), unrefined(placeTy), "a compound assignment")
  lowerExpr(c, value)
  val aop = compoundOperator(op)
  lowerArithOp(c, k, aop)
  checkRangeOfStore(c, placeTy)
}

/// The names a violation message of an assignment to a range-typed `var` or parameter of `fn` gives: `<function> <variable>`.
func registerLocalNames(c: in LCtx, body: in TExpr, fn: in TFnDecl): Unit {
  val names = declaredLocalNames(body)
  for id in mapKeys(names) {
    match mapGet(names, id) {
      case Some(n) -> c.localNames.add(id, n)
      case None -> ()
    }
  }
  for p in fn.params {
    c.localNames.add(p.local.id.id, p.local.name)
  }
}

/// `<function> <variable>`, the subject of a range violation at an assignment to the local `id`, or None when it has no recorded name.
func localRangeSubject(c: in LCtx, id: in Int): Option[String] {
  match mapGet(c.localNames, id) {
    case Some(n) -> Some(value = ownerOfFn(c.env, c.fnSym) + " " + n)
    case None -> None
  }
}

/// The subject of a range check of a compound assignment to the local `id` is `<function> <variable>` while `lower` runs.
func withLocalRangeSubject(c: in LCtx, id: in Int, lower: in () -> Unit): Unit {
  match localRangeSubject(c, id) {
    case Some(s) -> {
      val drop = c.assignSubject.remove(0)
      c.assignSubject.add(0, s)
    }
    case None -> ()
  }
  lower()
  val dropAfter = c.assignSubject.remove(0)
}

/// `t` without an inline range: the type of the integers it is held as.
func unrefined(t: in Ty): Ty {
  match t {
    case TRefined(u, _, _, _, _, _) -> u
    case _ -> t
  }
}

/// The result of a compound assignment on a place of an inline range type, on the stack, is checked against the range before it is
/// stored (the elaborated `var` assignment of the AST path); the panic names the subject the checker recorded for the assignment.
func checkRangeOfStore(c: in LCtx, placeTy: in Ty): Unit {
  match placeTy {
    case TRefined(u, lo, hi, inclusive, loF, hiF) -> {
      val jt = match u {
        case TPrim(TPInt) -> JInt
        case TPrim(TPUInt) -> JInt
        case TPrim(TPLong) -> JLong
        case TPrim(TPULong) -> JLong
        case TPrim(TPDouble) -> JDouble
        case TPrim(TPFloat) -> JFloat
        case _ -> {
          fail(c, "a range check on " + showTy(c.env, u))
          return
        }
      }
      val slot = allocTemp(c, jt)
      emitStore(c, slot, jt)
      val subject = match mapGet(c.assignSubject, 0) {
        case Some(s) -> s
        case None -> match mapGet(c.assignSpan, 0) {
          case Some(sp) -> rangeSubjectOf(c, sp)
          case None -> "value"
        }
      }
      val message = "RangeViolated: " + subject + " must be in " + rangeTextOf(c, placeTy)
      if isFloatingPrim(u) {
        emitFloatRangeGuard(c, slot, jt, loF, hiF, inclusive, message)
      } else {
        emitRangeGuard(c, slot, jt, lo, hi, inclusive, message, isUnsignedPrim(u))
      }
      emitLoad(c, slot, jt)
    }
    case _ -> ()
  }
}

/// `r.f = v` on a `var` field of an opaque type: the setter `$f(v)`, the value boxed when the field holds an `Object`.
func lowerOpaqueFieldAssign(
  c: in LCtx,
  recv: in TExpr,
  f: in FieldRef,
  op: in AssignKind,
  value: in TExpr,
  info: in RecInfo,
): Unit {
  match op {
    case AkSet -> ()
    case _ -> {
      fail(c, "a compound assignment to a field of an opaque type")
      return
    }
  }
  if f.index < 0 or f.index >= info.fields.count {
    fail(c, "a field assignment outside the layout")
    return
  }
  val slotTy = info.fields[f.index].ty
  lowerRecordRecv(c, recv, info)
  match exprJvmTy(c, value) {
    case None -> fail(c, "a field value of type " + showTy(c.env, value.ty))
    case Some(vt) -> {
      lowerExpr(c, value)
      match (boxOf(vt), isObjectJvm(slotTy)) {
        case (Some(bx), true) -> emit(c, bx)
        case _ -> adaptTo(c, vt, slotTy, "a field value")
      }
      emit(c, LInvokevirtual(owner = info.cls, name = "$" + f.name, params = [slotTy], ret = JVoid))
    }
  }
}

func lowerFieldAssign(
  c: in LCtx, recv: in TExpr, f: in FieldRef, placeTy: in Ty, op: in AssignKind, value: in TExpr
): Unit {
  // The `var` field of an opaque type of this package is written through its setter `$name(v)`, as it is read through `$name()`.
  match opaqueOf(c, recv.ty) {
    case Some(oi) -> {
      lowerOpaqueFieldAssign(c, recv, f, op, value, oi)
      return
    }
    case None -> ()
  }
  val info = match recordOf(c, recv.ty, "a field assignment") { case Some(i) -> i; case None -> return }
  if f.index < 0 or f.index >= info.fields.count {
    fail(c, "a field assignment outside the layout")
    return
  }
  val slotTy = info.fields[f.index].ty
  lowerRecordRecv(c, recv, info)
  match op {
    case AkSet -> ()
    case _ -> {
      match jvmTyOf(c.env, placeTy) {
        case Some(pt) -> if typeDescriptor(pt) != typeDescriptor(slotTy) {
          if not isObjectJvm(slotTy) {
            fail(c, "a compound assignment to a field whose layout type is not its type")
            return
          }
          // A field of a generic record holds an `Object` where its type is a scalar (`Box[Long].value += 1`): it is unerased to the
          // field's type, combined with the value and boxed back.
          emit(c, LDup)
          emit(c, LGetfield(owner = info.cls, name = f.name, t = slotTy))
          emitUnerase(c, pt)
          val operand = match value.kind { case XConvert(CvErase, inner) -> inner; case _ -> value }
          lowerCompoundOp(c, placeTy, op, operand)
          match boxOf(pt) {
            case Some(b) -> emit(c, b)
            case None -> ()
          }
          emit(c, LPutfield(owner = info.cls, name = f.name, t = slotTy))
          return
        }
        case None -> {
          fail(c, "a compound assignment to a field of type " + showTy(c.env, placeTy))
          return
        }
      }
      emit(c, LDup)
      emit(c, LGetfield(owner = info.cls, name = f.name, t = slotTy))
      lowerCompoundOp(c, placeTy, op, value)
      emit(c, LPutfield(owner = info.cls, name = f.name, t = slotTy))
      return
    }
  }
  match exprJvmTy(c, value) {
    case None -> fail(c, "a field value of type " + showTy(c.env, value.ty))
    case Some(vt) -> {
      lowerExpr(c, value)
      adaptTo(c, vt, slotTy, "a field value")
      emit(c, LPutfield(owner = info.cls, name = f.name, t = slotTy))
    }
  }
}

func boxOf(t: in JvmType): Option[LInsn] {
  match t {
    case JInt -> Some(value = LBoxInt)
    case JLong -> Some(value = LBoxLong)
    case JFloat -> Some(value = LBoxFloat)
    case JDouble -> Some(value = LBoxDouble)
    case JBoolean -> Some(value = LBoxBool)
    case JByte -> Some(value = LBoxByte)
    case JChar -> Some(value = LBoxChar)
    case JShort -> Some(value = LBoxShort)
    case _ -> None
  }
}

/// The boxed class and the unboxing instruction of a primitive.
func unboxOf(t: in JvmType): Option[(String, LInsn)] {
  match t {
    case JInt -> Some(value = ("java/lang/Integer", LUnboxInt))
    case JLong -> Some(value = ("java/lang/Long", LUnboxLong))
    case JFloat -> Some(value = ("java/lang/Float", LUnboxFloat))
    case JDouble -> Some(value = ("java/lang/Double", LUnboxDouble))
    case JBoolean -> Some(value = ("java/lang/Boolean", LUnboxBool))
    case JByte -> Some(value = ("java/lang/Byte", LUnboxByte))
    case JChar -> Some(value = ("java/lang/Character", LUnboxChar))
    case JShort -> Some(value = ("java/lang/Short", LUnboxShort))
    case _ -> None
  }
}

/// The `Object` on the stack, taken as a slice (D991).  A slice a function lowered from TIR builds is an `Object[]`, but one
/// the AST path builds from a bracket literal and keeps in an erased slot (a generic record's field, a type argument) is the
/// `ArrayList` the literal is: a `List` is copied to an array, anything else is cast.
func emitUneraseSlice(c: in LCtx): Unit {
  val notList = freshLabel(c)
  val done = freshLabel(c)
  emit(c, LDup)
  emit(c, LInstanceof(className = "java/util/List"))
  emit(c, LIfeq(label = notList))
  emit(c, LCheckcast(className = "java/util/List"))
  emit(
    c,
    LInvokeinterface(
      owner = "java/util/List",
      name = "toArray",
      params = newList(),
      ret = objectArrayJvm(),
      argCount = 1
    )
  )
  emit(c, LGoto(label = done))
  emit(c, LLabel(name = notList))
  emit(c, LCheckcast(className = "[Ljava/lang/Object;"))
  emit(c, LLabel(name = done))
}

/// The `Object` on the stack, taken as a value of JVM type `jt`: a primitive is checked and unboxed, a reference is cast.
func emitUnerase(c: in LCtx, jt: in JvmType): Unit {
  match unboxOf(jt) {
    case Some((cls, ub)) -> {
      emit(c, LCheckcast(className = cls))
      emit(c, ub)
      // A boxed `Byte` is the signed `java.lang.Byte` `LBoxByte` narrowed it to; the canonical form of a `Byte` value is the
      // unsigned 0..255 in an int, so the unboxed value is masked (D1024, docs/59 section 4.3).
      match jt {
        case JByte -> {
          emit(c, LIconst(v = 255))
          emit(c, LIand)
        }
        case _ -> ()
      }
    }
    case None -> match jt {
      case JRef(cls) -> if cls != "java/lang/Object" { emit(c, LCheckcast(className = cls)) }
      // A typed primitive array (`int[]`, D1081) is cast to its own class; an `Object[]` is a slice (D991).  A `byte[]` is a `slice[Byte]`
      // or an `array[N, Byte]`: erased code may have made it as an `Object[]` of boxed `Byte`s, so it is read through `__lyricAsPrim_<X>` (D1521, D1524).
      case JArray(el) -> match el {
        case JRef(_) -> emitUneraseSlice(c)
        case _ -> if isBoxableHostElem(el) {
          val name = asPrimHelperName(el)
          markHelper(c, name)
          emit(c, LInvokestatic(owner = dottedToPath(c.env.pkg), name = name, params = [objectJvm()], ret = JArray(elem = el)))
        } else {
          emit(c, LCheckcast(className = "[" + typeDescriptor(el)))
        }
      }
      case _ -> ()
    }
  }
}

/// `CvErase` and `CvUnerase` (D931): the value of the node's type crosses an erased `Object` slot.  A primitive is
/// boxed on the way in and checked and unboxed on the way out, a reference is cast to the class of its type on the way out.
func lowerErasure(c: in LCtx, e: in TExpr, erase: in Bool, inner: in TExpr): Unit {
  // The read of an element of a typed primitive array is already the unboxed value: nothing to unerase.
  if not erase {
    match inner.kind {
      case XIndex(recv, _, IkArray) -> if isSome(primArrayElemOf(recv.ty)) { lowerExpr(c, inner); return }
      case XIndex(recv, _, IkSlice) -> if isPrimSliceTy(recv.ty) { lowerExpr(c, inner); return }
      case _ -> ()
    }
  }
  lowerExpr(c, inner)
  match jvmTyOf(c.env, e.ty) {
    case None -> fail(c, "an erased value of type " + showTy(c.env, e.ty))
    case Some(jt) -> match jt {
      // A `Unit` value in an erased slot (`Ok(())`) is `null`, as the AST lowering writes it; reading one leaves nothing.
      case JVoid -> if erase { emit(c, LAconstNull) } else { emit(c, LPop) }
      case _ -> if erase {
        match boxOf(jt) {
          case Some(bx) -> emit(c, bx)
          case None -> ()
        }
      } else {
        emitUnerase(c, jt)
      }
    }
  }
}

/// The `Lyric$Lambda` on the stack as an instance of the host functional interface `ifaceBin`: the closure class of this lowering
/// implements only `Lyric$Lambda`, so the host gets an adapter class (one per interface and package, made by the code generator)
/// that implements the interface and calls the lambda.  The lambda waits in a local while the adapter is constructed.
func wrapAsHostLambda(c: in LCtx, ifaceBin: in String): Unit {
  val shape = "sam#" + ifaceBin
  val adapterCls = match mapGet(c.env.emitted.shapes, shape) {
    case Some(cls) -> cls
    case None -> match c.env.lookups.hostSamAdapter(ifaceBin) {
      case None -> {
        fail(c, "a function value passed to a host member that is not a functional interface: " + ifaceBin)
        return
      }
      case Some(cl) -> {
        c.env.emitted.shapes.add(shape, cl.closureClass)
        c.env.emitted.closures.add(cl)
        cl.closureClass
      }
    }
  }
  markHelper(c, lambdaIface())
  val lamTy = JRef(className = lambdaIface())
  emit(c, LCheckcast(className = lambdaIface()))
  val tmp = allocTemp(c, lamTy)
  emitStore(c, tmp, lamTy)
  emit(c, LNew(className = adapterCls))
  emit(c, LDup)
  emitLoad(c, tmp, lamTy)
  emit(c, LInvokespecial(owner = adapterCls, name = "<init>", params = [lamTy], ret = JVoid))
}

/// The subject the checker recorded for the value at `sp`: the exact span, else the only recorded one inside it.
func rangeSubjectOf(c: in LCtx, sp: in Span): String {
  match mapGet(c.env.rangeSubjects, spanKey(sp)) {
    case Some(s) -> return s
    case None -> ()
  }
  var found = "value"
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
    found
  } else {
    "value"
  }
}

/// The range type as the source spells it: `Int range 1 ..= 65535`, `Int range 0 .. 10`, `Int range 0 ..`, `Double range 0.0 ..= 1.0`.
func rangeTypeText(c: in LCtx, u: in Ty, lo: in Option[Long], hi: in Option[Long], inclusive: in Bool): String {
  val loText = match lo { case Some(l) -> toString(l) + " "; case None -> "" }
  val op = if inclusive { "..=" } else { ".." }
  val hiText = match hi { case Some(h) -> " " + toString(h); case None -> "" }
  showTy(c.env, u) + " range " + loText + op + hiText
}

/// The range type of a floating range as the source spells it: `Double range 0.0 ..= 1.0`.
func rangeTypeTextF(c: in LCtx, u: in Ty, lo: in Option[Double], hi: in Option[Double], inclusive: in Bool): String {
  val loText = match lo { case Some(l) -> renderFloatBound(l) + " "; case None -> "" }
  val op = if inclusive { "..=" } else { ".." }
  val hiText = match hi { case Some(h) -> " " + renderFloatBound(h); case None -> "" }
  showTy(c.env, u) + " range " + loText + op + hiText
}

/// Whether `t` is `Double` or `Float`, whose range bounds are floating (`TRefined.loF`/`hiF`).
func isFloatingPrim(t: in Ty): Bool {
  match t {
    case TPrim(TPDouble) -> true
    case TPrim(TPFloat) -> true
    case _ -> false
  }
}

/// The text of the range of the `TRefined` type `t` whatever its bounds' family; empty for any other type.
func rangeTextOf(c: in LCtx, t: in Ty): String {
  match t {
    case TRefined(u, lo, hi, inclusive, loF, hiF) -> if isFloatingPrim(u) {
      rangeTypeTextF(c, u, loF, hiF, inclusive)
    } else {
      rangeTypeText(c, u, lo, hi, inclusive)
    }
    case _ -> ""
  }
}

/// The guard of a floating range check: the value in `slot` (a `double` or `float`) lies in `loF ..= hiF` (or `..< hiF`), else the program
/// panics with `message`.  A NaN fails the check (as the AST path's `v >= lo and v <= hi` does): `dcmpl`/`fcmpl` answer -1 for it on the lower
/// bound, `dcmpg`/`fcmpg` answer 1 on the upper one.
func emitFloatRangeGuard(
  c: in LCtx,
  slot: in Int,
  jt: in JvmType,
  loF: in Option[Double],
  hiF: in Option[Double],
  inclusive: in Bool,
  message: in String,
): Unit {
  val bad = freshLabel(c)
  val ok = freshLabel(c)
  val single = match jt { case JFloat -> true; case _ -> false }
  match loF {
    case Some(l) -> {
      emitLoad(c, slot, jt)
      emit(c, if single { LFconst(v = l) } else { LDconst(v = l) })
      emit(c, if single { LFcmpl } else { LDcmpl })
      emit(c, LIflt(label = bad))
    }
    case None -> ()
  }
  match hiF {
    case Some(h) -> {
      emitLoad(c, slot, jt)
      emit(c, if single { LFconst(v = h) } else { LDconst(v = h) })
      emit(c, if single { LFcmpg } else { LDcmpg })
      if inclusive {
        emit(c, LIfgt(label = bad))
      } else {
        emit(c, LIfge(label = bad))
      }
    }
    case None -> ()
  }
  emit(c, LGoto(label = ok))
  emit(c, LLabel(name = bad))
  emitPanicMessage(c, message)
  emit(c, LLabel(name = ok))
}

/// An `in` parameter of an inline range type, checked on entry.
record RangeParam {
  name: String
  slot: Int
  jt: JvmType
  ty: Ty
}

/// The function's name as a violation message names it (`Pkg.f`, `Pkg.Type.method`): its DefPath key without the parameter list,
/// `::` as `.`.
func ownerOfFn(env: in TirLowerEnv, sym: in SymbolId): String {
  val key = match keyOfSym(env, sym) { case Some(k) -> k; case None -> "" }
  val head = match Str.indexOf(key, "(") { case Some(i) -> Str.substring(key, 0, i); case None -> key }
  Str.replace(head, "::", ".")
}

/// Whether `t` is `UInt` or `ULong`, whose `int` or `long` holds the unsigned bit pattern.
func isUnsignedPrim(t: in Ty): Bool {
  match t {
    case TPrim(TPUInt) -> true
    case TPrim(TPULong) -> true
    case _ -> false
  }
}

/// The guard of a range check: the value in `slot` (of type `jt`) lies in the bounds, else the program panics with `message`.  With
/// `unsigned` (a `UInt` or `ULong` range) the value and the bounds are the unsigned bit patterns of the `int` or `long`, compared with
/// `Integer.compareUnsigned` or `Long.compareUnsigned`.
func emitRangeGuard(
  c: in LCtx,
  slot: in Int,
  jt: in JvmType,
  lo: in Option[Long],
  hi: in Option[Long],
  inclusive: in Bool,
  message: in String,
  unsigned: in Bool = false,
): Unit {
  val bad = freshLabel(c)
  val ok = freshLabel(c)
  match lo {
    case Some(l) -> {
      emitLoad(c, slot, jt)
      match jt {
        case JLong -> {
          emit(c, LLconst(v = l))
          emitLongCompare(c, unsigned)
          emit(c, LIflt(label = bad))
        }
        case _ -> if unsigned {
          emit(c, LIconst(v = unsignedIntBits(l)))
          emitIntCompareUnsigned(c)
          emit(c, LIflt(label = bad))
        } else {
          emit(c, LIconst(v = l.toInt()))
          emit(c, LIfIcmplt(label = bad))
        }
      }
    }
    case None -> ()
  }
  match hi {
    case Some(h) -> {
      emitLoad(c, slot, jt)
      match jt {
        case JLong -> {
          emit(c, LLconst(v = h))
          emitLongCompare(c, unsigned)
          if inclusive {
            emit(c, LIfgt(label = bad))
          } else {
            emit(c, LIfge(label = bad))
          }
        }
        case _ -> if unsigned {
          emit(c, LIconst(v = unsignedIntBits(h)))
          emitIntCompareUnsigned(c)
          if inclusive {
            emit(c, LIfgt(label = bad))
          } else {
            emit(c, LIfge(label = bad))
          }
        } else {
          emit(c, LIconst(v = h.toInt()))
          if inclusive {
            emit(c, LIfIcmpgt(label = bad))
          } else {
            emit(c, LIfIcmpge(label = bad))
          }
        }
      }
    }
    case None -> ()
  }
  emit(c, LGoto(label = ok))
  emit(c, LLabel(name = bad))
  emitPanicMessage(c, message)
  emit(c, LLabel(name = ok))
}

/// The `int` holding the unsigned 32-bit value `v` (0 to 2^32 - 1): the two's-complement pattern, which a checked `toInt` would refuse above 2^31 - 1.
func unsignedIntBits(v: in Long): Int {
  if v > 2147483647i64 {
    (v - 4294967296i64).toInt()
  } else {
    v.toInt()
  }
}

/// The three-way comparison of the two `long`s on the stack, unsigned for a `ULong`.
func emitLongCompare(c: in LCtx, unsigned: in Bool): Unit {
  if unsigned {
    emit(c, LInvokestatic(owner = "java/lang/Long", name = "compareUnsigned", params = [JLong, JLong], ret = JInt))
  } else {
    emit(c, LLcmp)
  }
}

/// The three-way unsigned comparison of the two `int`s on the stack.
func emitIntCompareUnsigned(c: in LCtx): Unit {
  emit(c, LInvokestatic(owner = "java/lang/Integer", name = "compareUnsigned", params = [JInt, JInt], ret = JInt))
}

/// `inner` checked against the inline range type of `e`: the value stays as it is when it lies in the range, else the
/// panic names the subject the checker recorded and the range.
func lowerRangeCheck(c: in LCtx, e: in TExpr, inner: in TExpr): Unit {
  match e.ty {
    case TRefined(u, lo, hi, inclusive, loF, hiF) -> {
      val jt = match u {
        case TPrim(TPInt) -> JInt
        case TPrim(TPUInt) -> JInt
        case TPrim(TPLong) -> JLong
        case TPrim(TPULong) -> JLong
        case TPrim(TPDouble) -> JDouble
        case TPrim(TPFloat) -> JFloat
        case _ -> {
          fail(c, "a range check on " + showTy(c.env, u))
          return
        }
      }
      lowerExpr(c, inner)
      val slot = allocTemp(c, jt)
      emitStore(c, slot, jt)
      val subjectSpan = if c.env.rangeSubjects.containsKey(spanKey(e.span)) { e.span } else { inner.span }
      val message = "RangeViolated: " + rangeSubjectOf(c, subjectSpan) + " must be in " + rangeTextOf(c, e.ty)
      if isFloatingPrim(u) {
        emitFloatRangeGuard(c, slot, jt, loF, hiF, inclusive, message)
      } else {
        emitRangeGuard(c, slot, jt, lo, hi, inclusive, message, isUnsignedPrim(u))
      }
      emitLoad(c, slot, jt)
    }
    case _ -> fail(c, "a range check to " + showTy(c.env, e.ty))
  }
}

/// Whether a host result of JVM type `from` is read as the primitive `to` by unboxing: an `Object` (a generic member's erased result) or
/// the box class of `to` itself (`java.lang.Float` for a `Float`).  Any other class is not a box of that primitive and stays a mismatch.
func isShortBoxToInt(from: in JvmType, to: in JvmType): Bool {
  match (from, to) {
    case (JRef(className), JInt) -> className == "java/lang/Short"
    case _ -> false
  }
}

func isBoxOrObjectFor(from: in JvmType, to: in JvmType): Bool {
  match unboxOf(to) {
    case None -> false
    case Some((boxClass, _)) -> match from {
      case JRef(className) -> className == "java/lang/Object" or className == boxClass
      case _ -> false
    }
  }
}

func lowerConvert(c: in LCtx, e: in TExpr, kind: in ConvKind, inner: in TExpr): Unit {
  match kind {
    case CvWiden(to) -> {
      lowerExpr(c, inner)
      val from = match inner.ty {
        case TPrim(k) -> k
        case _ -> {
          fail(c, "a widening of " + showTy(c.env, inner.ty))
          return
        }
      }
      match (from, to) {
        case (TPInt, TPLong) -> emit(c, LI2l)
        case (TPInt, TPDouble) -> emit(c, LI2d)
        case (TPInt, TPFloat) -> emit(c, LI2f)
        case (TPLong, TPDouble) -> emit(c, LL2d)
        case (TPLong, TPFloat) -> emit(c, LL2f)
        case (TPFloat, TPDouble) -> emit(c, LF2d)
        // A `Byte` read may still be the signed JVM `byte` (docs/59): the unsigned value is the low eight bits, a no-op when it is
        // already masked.
        case (TPByte, TPInt) -> maskUnsignedByte(c)
        case (TPByte, TPUInt) -> maskUnsignedByte(c)
        case (TPByte, TPLong) -> {
          maskUnsignedByte(c)
          emit(c, LI2l)
        }
        case (TPByte, TPULong) -> {
          maskUnsignedByte(c)
          emit(c, LI2l)
        }
        // A `UInt` is an `int` holding the unsigned value: a `ULong` takes it zero-extended.
        case (TPUInt, TPULong) -> {
          emit(c, LI2l)
          emit(c, LLconst(v = 4294967295i64))
          emit(c, LLand)
        }
        // A `Char` is a JVM `char`, an unsigned 16-bit value that is an `int` on the stack.
        case (TPChar, TPInt) -> ()
        case (TPChar, TPUInt) -> ()
        case (TPChar, TPLong) -> emit(c, LI2l)
        case (TPChar, TPULong) -> emit(c, LI2l)
        case _ -> fail(c, "a widening from " + primKindName(from) + " to " + primKindName(to))
      }
    }
    case CvLiftNullable -> {
      lowerExpr(c, inner)
      match exprJvmTy(c, inner) {
        case Some(JRef(_)) -> ()
        case _ -> fail(c, "a nullable of " + showTy(c.env, inner.ty))
      }
    }
    case CvNullableToOption -> lowerNullableToOption(c, inner)
    case CvFromHost -> {
      lowerExpr(c, inner)
      match hostArrayElemJvm(inner.ty) {
        case Some(el) -> {
          match e.ty {
            case TSlice(_) -> emitBoxHostArray(c, el, e.ty)
            // A typed Java array of the same element type is the same array (D1081).
            case _ -> match jvmTyOf(c.env, e.ty) {
              case Some(want) -> if typeDescriptor(want) != typeDescriptor(JArray(elem = el)) {
                fail(c, "a host array converted to " + showTy(c.env, e.ty))
              }
              case None -> fail(c, "a host array converted to " + showTy(c.env, e.ty))
            }
          }
          return
        }
        case None -> ()
      }
      match (exprJvmTy(c, inner), jvmTyOf(c.env, e.ty)) {
        case (Some(from), Some(to)) -> match (from, to) {
          case (JRef(_), JRef(_)) -> adaptTo(c, from, to, "a host result")
          // A generic host member's erased `Object` result that the checker instantiated at a scalar (`Map<String, Long>.get`): the
          // host boxed it, so it is checked and unboxed as the AST lowering's `coerceArgTo` does.
          // A host result that is a box object (`java.lang.Float`, which D1324 boxed from the primitive the method answers) read as the
          // Lyric scalar is unboxed the same way.
          case _ -> if isShortBoxToInt(from, to) {
            // A host method that answers a `short` has its result boxed to `java.lang.Short` (D1324); the Lyric `Int` is the widened value.
            val noParams: List[JvmType] = newList()
            emit(c, LInvokevirtual(owner = "java/lang/Short", name = "shortValue", params = noParams, ret = JShort))
          } else if isBoxOrObjectFor(from, to) {
            emitUnerase(c, to)
          } else if typeDescriptor(from) != typeDescriptor(to) {
            fail(c, "a host result converted from " + showTy(c.env, inner.ty) + " to " + showTy(c.env, e.ty))
          }
        }
        case _ -> fail(c, "a host result converted to " + showTy(c.env, e.ty))
      }
    }
    case CvBoxToHost(host) -> {
      // A host array that came from a host call and goes straight to another (`in.read(buf.array(), 0, n)`) is passed as
      // it is: the two conversions would hand the callee a copy, and the callee fills the host's own array (the AST
      // lowering's behaviour, which the kernels rely on).
      if host.name == hostArrayName() {
        match inner.kind {
          case XConvert(CvFromHost, hostVal) -> match (hostArrayElemJvm(hostVal.ty), hostArrayElemJvm(e.ty)) {
            case (Some(have), Some(want)) -> if typeDescriptor(have) == typeDescriptor(want) {
              lowerExpr(c, hostVal)
              return
            }
            case _ -> ()
          }
          case _ -> ()
        }
      }
      if lowerSliceAsHostCollection(c, inner, host) {
        return
      }
      lowerExpr(c, inner)
      // A function value passed where the host wants a functional interface becomes an adapter instance; where it wants an `Object` the
      // function value is only boxed like any other value (an `Object` is no interface the lambda could implement).
      if isFunctionValue(inner) and host.name != "java.lang.Object" and host.name != "System.Object" {
        wrapAsHostLambda(c, hostClassOf(host.name))
        return
      }
      if host.name == hostArrayName() {
        match hostArrayElemJvm(e.ty) {
          case Some(el) -> match inner.ty {
            case TSlice(sel) -> if isSome(slicePrimElemOf(sel)) {
              // A primitive-array slice goes to the host as a copy, so a host that writes into the array does not change the slice (D1521,
              // D1524).
              if typeDescriptor(unwrapOr(slicePrimElemOf(sel), JByte)) == typeDescriptor(el) {
                emitCopyPrimArray(c, el)
              } else if isObjectJvm(el) {
                // A host method that takes an `Object[]` (`Arrays.copyOf(T[], int)` where no overload names the scalar's array) gets the boxed
                // elements the slice used to be.
                markHelper(c, "__lyricAsObjs")
                emit(
                  c,
                  LInvokestatic(
                    owner = dottedToPath(c.env.pkg),
                    name = "__lyricAsObjs",
                    params = [objectJvm()],
                    ret = objectArrayJvm()
                  )
                )
              } else {
                fail(c, "a " + showTy(c.env, inner.ty) + " passed as a host array of " + typeDescriptor(el))
              }
            } else {
              if isErasedSliceTy(inner.ty) {
                markHelper(c, "__lyricAsObjs")
                emit(
                  c,
                  LInvokestatic(
                    owner = dottedToPath(c.env.pkg),
                    name = "__lyricAsObjs",
                    params = [objectJvm()],
                    ret = objectArrayJvm()
                  )
                )
              }
              emitUnboxHostArray(c, el)
            }
            // A typed Java array of the same element type is passed as it is (D1081).
            case _ -> match jvmTyOf(c.env, inner.ty) {
              case Some(have) -> if typeDescriptor(have) != typeDescriptor(JArray(elem = el)) {
                fail(c, "a " + showTy(c.env, inner.ty) + " passed as a host array")
              }
              case None -> fail(c, "a " + showTy(c.env, inner.ty) + " passed as a host array")
            }
          }
          case None -> fail(c, "a " + showTy(c.env, inner.ty) + " passed as a host array")
        }
        return
      }
      match exprJvmTy(c, inner) {
        case Some(t) -> match boxOf(t) { case Some(b) -> emit(c, b); case None -> () }
        case None -> fail(c, "a value of type " + showTy(c.env, inner.ty) + " passed as a host object")
      }
    }
    case CvFromNever -> lowerExpr(c, inner)
    // An inline range type is its underlying scalar: the unrefine moves no bits.  A named distinct type is a wrapper class
    // on the JVM (`LDistinctType`), so its wrap and unwrap stay on the AST path.
    case CvRangeCheck -> lowerRangeCheck(c, e, inner)
    // An unrefine moves no bits: the node and its operand must be the same JVM type, else the builder typed the node at a type the
    // operand's value does not have (`id.toLong() == 7` over a `Long`-backed distinct type), and the AST path keeps the function.
    case CvUnrefine -> {
      match (exprJvmTy(c, inner), jvmTyOf(c.env, e.ty)) {
        case (Some(have), Some(want)) -> if typeDescriptor(have) != typeDescriptor(want) {
          fail(c, "an unrefine from " + showTy(c.env, inner.ty) + " to " + showTy(c.env, e.ty))
          return
        }
        case _ -> ()
      }
      lowerExpr(c, inner)
    }
    case CvReinterpret -> lowerExpr(c, inner)
    case CvWrapDistinct(sym) -> match distinctRepOf(c.env, sym) {
      case Some(d) -> {
        lowerExpr(c, inner)
        emit(c, LInvokestatic(owner = d.cls, name = "from", params = [d.under], ret = JRef(className = d.cls)))
      }
      case None -> fail(c, "a conversion to the distinct type " + showTy(c.env, e.ty))
    }
    case CvUnwrapDistinct(sym) -> match distinctRepOf(c.env, sym) {
      case Some(d) -> {
        match jvmTyOf(c.env, e.ty) {
          case Some(want) -> if typeDescriptor(want) != typeDescriptor(d.under) {
            fail(c, "an unwrap of " + showTy(c.env, inner.ty) + " at " + showTy(c.env, e.ty))
            return
          }
          case None -> ()
        }
        lowerExpr(c, inner)
        emit(c, LInvokevirtual(owner = d.cls, name = "$value", params = newList(), ret = d.under))
      }
      case None -> fail(
        c,
        "a conversion from the distinct type " + showTy(c.env, inner.ty)
      )
    }
    case CvUpcast(_) -> lowerExpr(c, inner)
    case CvErase -> lowerErasure(c, e, true, inner)
    case CvUnerase -> lowerErasure(c, e, false, inner)
    // The JVM erases type arguments, so a value used at the same generic type with other type arguments is the same value (docs/01
    // 2.11); a function value that never returns is one at any result type.
    case CvCovariant -> lowerExpr(c, inner)
    case CvNeverFn -> lowerExpr(c, inner)
    // `NativeUserdata` and `NativePtr[Byte]` are the same pointer, a `long` (D1249).
    case CvUserdataSlot -> lowerExpr(c, inner)
    case _ -> fail(c, "a conversion of kind " + convKindName(kind))
  }
}

func convKindName(k: in ConvKind): String {
  match k {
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
    case CvCallback -> "CvCallback"
    case CvClosureAsPointer -> "CvClosureAsPointer"
    case CvLongToNat -> "CvLongToNat"
    case CvNeverFn -> "CvNeverFn"
    case CvUserdataSlot -> "CvUserdataSlot"
    case CvReinterpret -> "CvReinterpret"
    case CvErase -> "CvErase"
    case CvUnerase -> "CvUnerase"
  }
}

func lowerCondJump(c: in LCtx, cond: in TExpr, whenFalse: in String): Unit {
  lowerExpr(c, cond)
  emit(c, LIfeq(label = whenFalse))
}

func lowerIf(c: in LCtx, e: in TExpr, cond: in TExpr, thenB: in TExpr, elseB: in Option[TExpr]): Unit {
  val elseL = freshLabel(c)
  val endL = freshLabel(c)
  lowerCondJump(c, cond, elseL)
  lowerExpr(c, thenB)
  jumpTo(c, endL)
  emit(c, LLabel(name = elseL))
  match elseB {
    case Some(b) -> lowerExpr(c, b)
    case None -> ()
  }
  emit(c, LLabel(name = endL))
}

func lowerShort(c: in LCtx, e: in TExpr, op: in ShortOp, lhs: in TExpr, rhs: in TExpr): Unit {
  match op {
    case ShAnd -> {
      val no = freshLabel(c)
      val done = freshLabel(c)
      lowerExpr(c, lhs)
      emit(c, LIfeq(label = no))
      lowerExpr(c, rhs)
      emit(c, LGoto(label = done))
      emit(c, LLabel(name = no))
      emit(c, LIconst(v = 0))
      emit(c, LLabel(name = done))
    }
    case ShOr -> {
      val yes = freshLabel(c)
      val done = freshLabel(c)
      lowerExpr(c, lhs)
      emit(c, LIfne(label = yes))
      lowerExpr(c, rhs)
      emit(c, LGoto(label = done))
      emit(c, LLabel(name = yes))
      emit(c, LIconst(v = 1))
      emit(c, LLabel(name = done))
    }
    case ShImplies -> {
      // `a implies b` is `not a or b`.
      val yes = freshLabel(c)
      val done = freshLabel(c)
      lowerExpr(c, lhs)
      emit(c, LIfeq(label = yes))
      lowerExpr(c, rhs)
      emit(c, LGoto(label = done))
      emit(c, LLabel(name = yes))
      emit(c, LIconst(v = 1))
      emit(c, LLabel(name = done))
    }
    case ShCoalesce -> {
      // `a ?? b`: the value of `a` when it is not null (cast to the result's type), `b` otherwise.
      val rt = match jvmTyOf(c.env, e.ty) {
        case Some(t) -> t
        case None -> {
          fail(c, "a coalesce of type " + showTy(c.env, e.ty))
          return
        }
      }
      val keep = freshLabel(c)
      val done = freshLabel(c)
      lowerExpr(c, lhs)
      emit(c, LDup)
      emit(c, LIfnonnull(label = keep))
      emit(c, LPop)
      lowerExpr(c, rhs)
      emit(c, LGoto(label = done))
      emit(c, LLabel(name = keep))
      emitUnerase(c, rt)
      emit(c, LLabel(name = done))
    }
  }
}

/// Whether `t` leaves a value on the JVM stack.
func hasValue(t: in Ty): Bool {
  match t {
    case TPrim(TPUnit) -> false
    case TNever -> false
    case _ -> true
  }
}

func popValue(c: in LCtx, t: in Ty): Unit {
  if hasValue(t) {
    match jvmTyOf(c.env, t) {
      case Some(jt) -> if isWide(jt) { emit(c, LPop2) } else { emit(c, LPop) }
      case None -> fail(c, "a value of type " + showTy(c.env, t))
    }
  }
}

/// `v` evaluated now into a local that the returned expression reads: an element read that follows must see what `v`
/// wrote (`xs[i] += f()` reads `xs[i]` after `f` ran), and the container and index were evaluated before `v`.
func spillValue(c: in LCtx, v: in TExpr): TExpr {
  match jvmTyOf(c.env, v.ty) {
    case None -> {
      fail(c, "a compound assignment operand of type " + showTy(c.env, v.ty))
      v
    }
    case Some(jt) -> {
      lowerExpr(c, v)
      val lid = LocalId(id = 1900000000 + c.nextSlot[0])
      declareLocal(c, lid, jt)
      TExpr(id = v.id, ty = v.ty, span = v.span, kind = XLocal(local = lid))
    }
  }
}

/// `a[i] op= v` of a typed primitive array: the array and the checked index are evaluated once, into locals.
func lowerArrayCompound(
  c: in LCtx, place: in TPlace, recv: in TExpr, idx: in TExpr, op: in AssignKind, value: in TExpr
): Unit {
  if isListLayoutArrayField(c, recv) {
    fail(c, "a compound assignment to an element of a generic record's array field")
    return
  }
  if not isArrayIndexTy(idx.ty) {
    fail(c, "an array index of type " + showTy(c.env, idx.ty))
    return
  }
  val el = match primArrayElemOf(recv.ty) {
    case Some(el) -> el
    case None -> {
      // An `array[N, T]` of a non-primitive element is an `ArrayList`: the element is updated as a list's is.
      if isIntTy(idx.ty) and isSome(listElemOf(recv.ty)) {
        lowerListCompound(c, place, recv, idx, op, value, true)
      } else {
        fail(c, "a compound assignment to an element of " + showTy(c.env, recv.ty))
      }
      return
    }
  }
  val arrTy = JArray(elem = el)
  val arrSlot = allocTemp(c, arrTy)
  lowerExpr(c, recv)
  emitStore(c, arrSlot, arrTy)
  val idxSlot = allocTemp(c, JInt)
  lowerArrayIndex(c, recv.ty, idx)
  emitStore(c, idxSlot, JInt)
  val operand = spillValue(c, value)
  emitLoad(c, arrSlot, arrTy)
  emitLoad(c, idxSlot, JInt)
  emitLoad(c, arrSlot, arrTy)
  emitLoad(c, idxSlot, JInt)
  emit(c, arrayLoadInsn(el))
  lowerCompoundOp(c, place.ty, op, operand)
  emit(c, arrayStoreInsn(el))
}

/// `m[k] op= v` on a `Map`: the map and the boxed key wait in locals, the value is read, unboxed, combined with the right-hand side
/// (evaluated before the read) and boxed back with `put`.
func lowerMapCompound(
  c: in LCtx, place: in TPlace, recv: in TExpr, idx: in TExpr, op: in AssignKind, value: in TExpr
): Unit {
  if not isMapTy(recv.ty) {
    fail(c, "a compound assignment to an index of " + showTy(c.env, recv.ty))
    return
  }
  val el = match jvmTyOf(c.env, place.ty) {
    case Some(t) -> t
    case None -> {
      fail(c, "a compound assignment to a map value of type " + showTy(c.env, place.ty))
      return
    }
  }
  match el {
    case JVoid -> {
      fail(c, "a compound assignment to a Unit value")
      return
    }
    case _ -> ()
  }
  val mapTy = JRef(className = "java/util/HashMap")
  val mapSlot = allocTemp(c, mapTy)
  lowerExpr(c, recv)
  emitStore(c, mapSlot, mapTy)
  val keySlot = allocTemp(c, objectJvm())
  lowerBoxed(c, idx)
  emitStore(c, keySlot, objectJvm())
  val operand = spillValue(c, match value.kind { case XConvert(CvErase, inner) -> inner; case _ -> value })
  emitLoad(c, mapSlot, mapTy)
  emitLoad(c, keySlot, objectJvm())
  emitLoad(c, mapSlot, mapTy)
  emitLoad(c, keySlot, objectJvm())
  mapCall(c, "get", objectParams(1), objectJvm())
  emitUnerase(c, el)
  lowerCompoundOp(c, place.ty, op, operand)
  match boxOf(el) {
    case Some(b) -> emit(c, b)
    case None -> ()
  }
  mapCall(c, "put", objectParams(2), objectJvm())
  emit(c, LPop)
}

/// `xs[i] op= v` on a `List`: the list and the index wait in locals, the element is read, unboxed, combined with the value and
/// boxed back with `set`.
func lowerListCompound(
  c: in LCtx,
  place: in TPlace,
  recv: in TExpr,
  idx: in TExpr,
  op: in AssignKind,
  value: in TExpr,
  arrayHeld: in Bool,
): Unit {
  if not isIntTy(idx.ty) {
    fail(c, "a list index of type " + showTy(c.env, idx.ty))
    return
  }
  val el = match jvmTyOf(c.env, place.ty) {
    case Some(t) -> t
    case None -> {
      fail(c, "a compound assignment to an element of type " + showTy(c.env, place.ty))
      return
    }
  }
  match el {
    case JVoid -> {
      fail(c, "a compound assignment to a Unit element")
      return
    }
    case _ -> ()
  }
  val listTy = JRef(className = "java/util/ArrayList")
  val listSlot = allocTemp(c, listTy)
  lowerExpr(c, recv)
  emitStore(c, listSlot, listTy)
  val idxSlot = allocTemp(c, JInt)
  if arrayHeld {
    // An `array[N, T]` held as a list: the index is checked against `0 ..< N` as an array's is.
    lowerArrayIndex(c, recv.ty, idx)
  } else {
    lowerExpr(c, idx)
  }
  emitStore(c, idxSlot, JInt)
  // The builder writes the operand as a value for the erased slot (`CvErase`); the arithmetic wants it as it is.
  val operand = spillValue(c, match value.kind { case XConvert(CvErase, inner) -> inner; case _ -> value })
  emitLoad(c, listSlot, listTy)
  emitLoad(c, idxSlot, JInt)
  emitLoad(c, listSlot, listTy)
  emitLoad(c, idxSlot, JInt)
  listCall(c, "get", [JInt], objectJvm())
  emitUnerase(c, el)
  lowerCompoundOp(c, place.ty, op, operand)
  match boxOf(el) {
    case Some(b) -> emit(c, b)
    case None -> ()
  }
  listCall(c, "set", [JInt, objectJvm()], objectJvm())
  emit(c, LPop)
}

/// Whether an index is a literal or a local, which evaluates the same twice.
func isSimpleIndexExpr(idx: in TExpr): Bool {
  match idx.kind {
    case XLit(_) -> true
    case XLocal(_) -> true
    case _ -> false
  }
}

/// Whether `e` reads a place with no side effect, so evaluating it twice is the same as once: a local, a global, or a field or an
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

/// A write to an element of an array that is itself an element of a buffer (`rows[0][1] = v`): the buffer's storage is made private
/// first, copying its arrays with it (D226), so the write reaches only this handle's row.  The row is then read from the private
/// storage as the write's receiver is lowered.  False, with nothing emitted, for a shape this does not cover (a field of the element,
/// a buffer expression with a side effect).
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
        val handle = allocTemp(c, listJvm())
        lowerExpr(c, buf)
        emitStore(c, handle, listJvm())
        emitBufferUnique(c, handle, buf.ty)
        true
      }
      case _ -> false
    }
    case _ -> false
  }
}

func lowerAssign(c: in LCtx, place: in TPlace, op: in AssignKind, value: in TExpr): Unit {
  // A write through an element of a buffer would have to make the buffer's storage private first (D226).
  match place.kind {
    case PlIndex(recv, _, _) -> if throughBuffer(recv) and not makeBufferElementPrivate(c, recv) {
      fail(c, "a write through an element of a buffer")
      return
    }
    case PlField(recv, _) -> if throughBuffer(recv) { fail(c, "a write through an element of a buffer"); return }
    case _ -> ()
  }
  match place.kind {
    case PlLocal(l) -> {
      if c.unitLocals.containsKey(l.id) {
        match op {
          case AkSet -> {
            requireSameTy(c, value.ty, place.ty, "an assignment")
            lowerExpr(c, value)
          }
          case _ -> fail(c, "a compound assignment to a Unit local")
        }
        return
      }
      val slot = match mapGet(c.slots, l.id) {
        case Some(s) -> s
        case None -> {
          fail(c, "an assignment to a local with no slot")
          return
        }
      }
      match mapGet(c.refParams, l.id) {
        case Some(elem) -> {
          // A compound operand has the place's underlying type (the result is checked into the range where it is combined).
          match op {
            case AkSet -> requireSameTy(c, value.ty, place.ty, "an assignment")
            case _ -> ()
          }
          // The operand is evaluated before the place is read (the operand may write the place): it goes to a temp first.
          val operand = match op { case AkSet -> value; case _ -> spillValue(c, value) }
          emitLoad(c, slot, JRef(className = refIfaceOf(elem)))
          match op {
            case AkSet -> lowerExpr(c, value)
            case _ -> {
              emitRefParamGet(c, slot, elem)
              withLocalRangeSubject(c, l.id, { -> lowerCompoundOp(c, place.ty, op, operand) })
            }
          }
          val width = if isWide(elem) { 2 } else { 1 }
          emit(
            c,
            LInvokeinterface(
              owner = refIfaceOf(elem),
              name = "set",
              params = [refValueTy(elem)],
              ret = JVoid,
              argCount = 1 + width
            )
          )
          return
        }
        case None -> ()
      }
      val t = match mapGet(c.slotTys, l.id) { case Some(t) -> t; case None -> JInt }
      val inCell = c.cells.containsKey(l.id)
      if inCell {
        emit(c, LAload(slot = slot))
        emit(c, LIconst(v = 0))
      }
      match op {
        case AkSet -> {
          requireSameTy(c, value.ty, place.ty, "an assignment")
          lowerExpr(c, value)
        }
        case _ -> {
          if inCell {
            emitCellGet(c, slot, t)
          } else {
            emitLoad(c, slot, t)
          }
          withLocalRangeSubject(c, l.id, { -> lowerCompoundOp(c, place.ty, op, value) })
        }
      }
      if inCell {
        emit(c, arrayStoreInsn(t))
      } else {
        emitStore(c, slot, t)
      }
    }
    case PlField(recv, f) -> lowerFieldAssign(c, recv, f, place.ty, op, value)
    case PlIndex(recv, idx, how) -> match (how, op) {
      case (IkBuffer, _) -> lowerBufferWrite(c, place, recv, idx, op, value)
      case (IkList, AkSet) -> match listElemOf(recv.ty) {
        case Some(_) -> {
          lowerExpr(c, recv)
          lowerExpr(c, idx)
          lowerBoxed(c, value)
          val ps: List[JvmType] = newList()
          ps.add(JInt)
          ps.add(objectJvm())
          listCall(c, "set", ps, objectJvm())
          emit(c, LPop)
        }
        case None -> fail(
          c,
          "an assignment to an index of " +
            showTy(c.env, recv.ty)
        )
      }
      case (IkArray, AkAdd) -> lowerArrayCompound(c, place, recv, idx, op, value)
      case (IkList, AkAdd) -> lowerListCompound(c, place, recv, idx, op, value, false)
      case (IkArray, AkSub) -> lowerArrayCompound(c, place, recv, idx, op, value)
      case (IkList, AkSub) -> lowerListCompound(c, place, recv, idx, op, value, false)
      case (IkArray, AkMul) -> lowerArrayCompound(c, place, recv, idx, op, value)
      case (IkList, AkMul) -> lowerListCompound(c, place, recv, idx, op, value, false)
      case (IkArray, AkDiv) -> lowerArrayCompound(c, place, recv, idx, op, value)
      case (IkList, AkDiv) -> lowerListCompound(c, place, recv, idx, op, value, false)
      case (IkArray, AkMod) -> lowerArrayCompound(c, place, recv, idx, op, value)
      case (IkList, AkMod) -> lowerListCompound(c, place, recv, idx, op, value, false)
      case (IkArray, AkSet) -> match primArrayElemOf(recv.ty) {
        case Some(el) -> {
          requireSameTy(c, value.ty, place.ty, "an array element assignment")
          if not isArrayIndexTy(idx.ty) {
            fail(c, "an array index of type " + showTy(c.env, idx.ty))
            return
          }
          if isListLayoutArrayField(c, recv) {
            // The record's field is an `ArrayList` of boxed elements: the element is set in the list, which the record holds.
            match recv.kind {
              case XField(fr, ff) -> lowerFieldWith(c, recv, fr, ff, true)
              case _ -> fail(c, "an element write through an array field")
            }
            lowerArrayIndex(c, recv.ty, idx)
            lowerBoxed(c, value)
            listCall(c, "set", [JInt, objectJvm()], objectJvm())
            emit(c, LPop)
            return
          }
          lowerExpr(c, recv)
          lowerArrayIndex(c, recv.ty, idx)
          lowerArrayElem(c, value)
          emit(c, arrayStoreInsn(el))
        }
        case None -> match listElemOf(recv.ty) {
          case None -> fail(
            c,
            "an assignment to an index of " +
              showTy(c.env, recv.ty)
          )
          case Some(_) -> {
            requireSameTy(c, value.ty, place.ty, "an array element assignment")
            if not isArrayIndexTy(idx.ty) {
              fail(c, "an array index of type " + showTy(c.env, idx.ty))
              return
            }
            lowerExpr(c, recv)
            lowerArrayIndex(c, recv.ty, idx)
            lowerBoxed(c, value)
            listCall(c, "set", [JInt, objectJvm()], objectJvm())
            emit(c, LPop)
          }
        }
      }
      case (IkMap, AkAdd) -> lowerMapCompound(c, place, recv, idx, op, value)
      case (IkMap, AkSub) -> lowerMapCompound(c, place, recv, idx, op, value)
      case (IkMap, AkMul) -> lowerMapCompound(c, place, recv, idx, op, value)
      case (IkMap, AkDiv) -> lowerMapCompound(c, place, recv, idx, op, value)
      case (IkMap, AkMod) -> lowerMapCompound(c, place, recv, idx, op, value)
      case (IkMap, AkSet) -> if isMapTy(recv.ty) {
        lowerExpr(c, recv)
        lowerBoxed(c, idx)
        lowerBoxed(c, value)
        mapCall(c, "put", objectParams(2), objectJvm())
        emit(c, LPop)
      } else {
        fail(c, "an assignment to an index of " + showTy(c.env, recv.ty))
      }
      case _ -> fail(c, "an assignment to an index")
    }
    case PlGlobal(sym) -> match op {
      case AkSet -> match globalOf(c, sym, "a global assignment") {
        case Some((name, t)) -> {
          lowerExpr(c, value)
          match exprJvmTy(c, value) {
            case Some(vt) -> adaptTo(c, vt, t, "a global value")
            case None -> fail(c, "a global value of type " + showTy(c.env, value.ty))
          }
          emit(c, LPutstatic(owner = dottedToPath(c.env.pkg), name = name, t = t))
        }
        case None -> ()
      }
      case _ -> fail(c, "a compound assignment to a global")
    }
    case _ -> fail(c, "an assignment to an element or global")
  }
}

/// A tuple value: an instance of the package's `__LyricTuple` (an `ArrayList` whose `equals` and `hashCode` are structural, so a
/// tuple works as a `Map` key), holding each element boxed.  Typed `Object` in descriptors; a pattern reads an element back by
/// index and unerases it to its own type.
func lowerTuple(c: in LCtx, elems: in List[TExpr]): Unit {
  val cls = tupleClassName(dottedToPath(c.env.pkg))
  markHelper(c, keyEqHelperName())
  markHelper(c, tupleClassHelperName())
  emit(c, LNew(className = cls))
  emit(c, LDup)
  emit(c, LInvokespecial(owner = cls, name = "<init>", params = newList(), ret = JVoid))
  for x in elems {
    emit(c, LDup)
    lowerBoxed(c, x)
    listCall(c, "add", objectParams(1), JBoolean)
    emit(c, LPop)
  }
}

/// A tuple pattern: each non-wildcard element is read from the `ArrayList` by index, unerased to its own type and matched.
func lowerTuplePattern(c: in LCtx, elems: in List[TPat], slot: in Int, t: in JvmType, onFail: in String): Unit {
  var i = 0
  for ep in elems {
    match ep.kind {
      case TpWild -> ()
      // An element that binds a `Unit` or `Never` value has nothing to read.
      case _ -> if not isUnitBinding(c, ep) {
        match jvmTyOf(c.env, ep.ty) {
          case None -> {
            fail(c, "a pattern over a tuple element of type " + showTy(c.env, ep.ty))
            return
          }
          case Some(et) -> {
            emitLoad(c, slot, t)
            emit(c, LCheckcast(className = "java/util/ArrayList"))
            emit(c, LIconst(v = i))
            listCall(c, "get", [JInt], objectJvm())
            emitUnerase(c, et)
            val sub = allocTemp(c, et)
            emitStore(c, sub, et)
            lowerPatTest(c, ep, sub, et, onFail)
          }
        }
      }
    }
    i = i + 1
  }
}

func lowerPatBind(c: in LCtx, pat: in TPat, init: in TExpr): Unit {
  match pat.kind {
    case TpBind(decl, inner) -> {
      match inner {
        // `val whole @ (a, b) = e`: the value is matched like a `match` arm, which binds `whole` and the names of the sub-pattern.
        case Some(_) -> {
          lowerDestructuringLet(c, pat, init)
          return
        }
        case None -> ()
      }
      val jt = match jvmTyOf(c.env, decl.ty) {
        case Some(t) -> t
        case None -> {
          fail(c, "a local of type " + showTy(c.env, decl.ty))
          return
        }
      }
      requireSameTy(c, init.ty, decl.ty, "a binding")
      lowerExpr(c, init)
      // A `Unit` local is a value on the AST path (D271); here it has no slot (`LCtx.unitLocals`).
      if not hasValue(init.ty) {
        match init.ty {
          case TPrim(TPUnit) -> {
            c.unitLocals.add(decl.id.id, true)
            return
          }
          case _ -> ()
        }
      }
      declareLocal(c, decl.id, jt)
    }
    case TpWild -> {
      lowerExpr(c, init)
      popValue(c, init.ty)
    }
    case _ -> lowerDestructuringLet(c, pat, init)
  }
}

/// A destructuring `val P { x, y } = p`: the value is matched like a `match` arm; the pattern is irrefutable, so its mismatch label
/// leads to a trap.
func lowerDestructuringLet(c: in LCtx, pat: in TPat, init: in TExpr): Unit {
  match jvmTyOf(c.env, init.ty) {
    case None -> fail(c, "a destructuring let of type " + showTy(c.env, init.ty))
    case Some(jt) -> {
      lowerExpr(c, init)
      val slot = allocTemp(c, jt)
      emitStore(c, slot, jt)
      val failL = freshLabel(c)
      val okL = freshLabel(c)
      lowerPatTest(c, pat, slot, jt, failL)
      emit(c, LGoto(label = okL))
      emit(c, LLabel(name = failL))
      emitUnreachable(c)
      emit(c, LLabel(name = okL))
    }
  }
}

/// Pushes the constant of a literal pattern at the scrutinee's JVM type.
func pushPatLit(c: in LCtx, lit: in TLit, t: in JvmType): Unit {
  match lit {
    case TLInt(v) -> match t {
      case JLong -> emit(c, LLconst(v = v))
      case JFloat -> emit(c, LFconst(v = v.toDouble()))
      case JDouble -> emit(c, LDconst(v = v.toDouble()))
      case _ -> emit(c, LIconst(v = v.toInt()))
    }
    case TLFloat(v) -> match t {
      case JFloat -> emit(c, LFconst(v = v))
      case JDouble -> emit(c, LDconst(v = v))
      case _ -> fail(c, "a float literal pattern on a scrutinee that is not a Float or Double")
    }
    case TLChar(cp) -> emit(c, LIconst(v = cp))
    case TLBool(b) -> emit(c, LIconst(v = if b { 1 } else { 0 }))
    case TLString(text) -> emit(c, LPushString(s = text))
    case _ -> fail(c, "a literal pattern of this kind")
  }
}

/// Jumps to `onFail` when `lit` is not the value in `slot`.
func testPatLit(c: in LCtx, lit: in TLit, slot: in Int, t: in JvmType, onFail: in String): Unit {
  emitLoad(c, slot, t)
  pushPatLit(c, lit, t)
  emitPatEquals(c, t, onFail)
}

/// `@NAME`: the scrutinee equals the compile-time constant `NAME` (a `val` of the unit or an imported one), compared as a literal is.
func testPatConst(c: in LCtx, sym: in SymbolId, slot: in Int, t: in JvmType, onFail: in String): Unit {
  emitLoad(c, slot, t)
  pushGlobalVal(c, sym)
  emitPatEquals(c, t, onFail)
}

/// The two values of type `t` on the stack are equal, else jump to `onFail`.
func emitPatEquals(c: in LCtx, t: in JvmType, onFail: in String): Unit {
  match t {
    case JRef(_) -> {
      val ps: List[JvmType] = newList()
      ps.add(JRef(className = "java/lang/Object"))
      stringCall(c, "equals", ps, JBoolean)
      emit(c, LIfeq(label = onFail))
    }
    case JLong -> {
      emit(c, LLcmp)
      emit(c, LIfne(label = onFail))
    }
    case JFloat -> {
      emit(c, LFcmpl)
      emit(c, LIfne(label = onFail))
    }
    case JDouble -> {
      emit(c, LDcmpl)
      emit(c, LIfne(label = onFail))
    }
    case _ -> emit(c, LIfIcmpne(label = onFail))
  }
}

func testPatRange(
  c: in LCtx,
  lo: in TLit,
  hi: in TLit,
  inclusive: in Bool,
  slot: in Int,
  t: in JvmType,
  onFail: in String,
): Unit {
  // A `Float` range compares in binary32 against bounds rounded to the nearest `Float` (D155), a `Double` one in
  // binary64: `fcmpl`/`dcmpl` order a NaN below everything, so a NaN scrutinee fails the lower bound.
  emitLoad(c, slot, t)
  pushPatLit(c, lo, t)
  match t {
    case JLong -> {
      emit(c, LLcmp)
      emit(c, LIflt(label = onFail))
    }
    case JFloat -> {
      emit(c, LFcmpl)
      emit(c, LIflt(label = onFail))
    }
    case JDouble -> {
      emit(c, LDcmpl)
      emit(c, LIflt(label = onFail))
    }
    case _ -> emit(c, LIfIcmplt(label = onFail))
  }
  emitLoad(c, slot, t)
  pushPatLit(c, hi, t)
  match t {
    case JLong -> {
      emit(c, LLcmp)
      if inclusive {
        emit(c, LIfgt(label = onFail))
      } else {
        emit(c, LIfge(label = onFail))
      }
    }
    case JFloat -> {
      emit(c, LFcmpl)
      if inclusive {
        emit(c, LIfgt(label = onFail))
      } else {
        emit(c, LIfge(label = onFail))
      }
    }
    case JDouble -> {
      emit(c, LDcmpl)
      if inclusive {
        emit(c, LIfgt(label = onFail))
      } else {
        emit(c, LIfge(label = onFail))
      }
    }
    case _ -> if inclusive { emit(c, LIfIcmpgt(label = onFail)) } else { emit(c, LIfIcmpge(label = onFail)) }
  }
}

/// A range pattern on a `UInt` or `ULong` (`isLong`): the bounds are ordered unsigned, as `case 3000000000 ..= 4000000000` is.
func testPatRangeUnsigned(
  c: in LCtx,
  lo: in TLit,
  hi: in TLit,
  inclusive: in Bool,
  slot: in Int,
  t: in JvmType,
  onFail: in String,
  isLong: in Bool,
): Unit {
  val owner = if isLong { "java/lang/Long" } else { "java/lang/Integer" }
  val operand = if isLong { JLong } else { JInt }
  emitLoad(c, slot, t)
  pushPatLit(c, lo, t)
  emit(c, LInvokestatic(owner = owner, name = "compareUnsigned", params = [operand, operand], ret = JInt))
  emit(c, LIflt(label = onFail))
  emitLoad(c, slot, t)
  pushPatLit(c, hi, t)
  emit(c, LInvokestatic(owner = owner, name = "compareUnsigned", params = [operand, operand], ret = JInt))
  if inclusive {
    emit(c, LIfgt(label = onFail))
  } else {
    emit(c, LIfge(label = onFail))
  }
}

/// Tests the pattern against the scrutinee in `slot`: jumps to `onFail` on a mismatch, binds on a match.
func lowerPatTest(c: in LCtx, pat: in TPat, slot: in Int, t: in JvmType, onFail: in String): Unit {
  match pat.kind {
    case TpWild -> ()
    case TpBind(decl, inner) -> {
      match inner {
        case Some(i) -> lowerPatTest(c, i, slot, t, onFail)
        case None -> ()
      }
      match jvmTyOf(c.env, decl.ty) {
        case None -> fail(c, "a binding of type " + showTy(c.env, decl.ty))
        case Some(bt) -> {
          val bslot = allocSlot(c, decl.id, bt)
          emitLoad(c, slot, t)
          adaptTo(c, t, bt, "a pattern binding")
          emitStore(c, bslot, bt)
        }
      }
    }
    case TpLit(lit) -> testPatLit(c, lit, slot, t, onFail)
    case TpConst(sym) -> testPatConst(c, sym, slot, t, onFail)
    case TpCtor(sym, args) -> lowerCtorPattern(c, pat, sym, args, slot, t, onFail)
    case TpRecord(sym, fields) -> lowerRecordPattern(c, pat, sym, fields, slot, t, onFail)
    case TpRange(lo, hi, inclusive) -> match pat.ty {
      // A `UInt` or `ULong` scrutinee at or above 2^31 or 2^63 is negative as a signed `int` or `long`: the bounds are
      // compared with `Integer.compareUnsigned` and `Long.compareUnsigned`.
      case TPrim(TPUInt) -> testPatRangeUnsigned(
        c,
        lo,
        hi,
        inclusive,
        slot,
        t,
        onFail,
        false
      )
      case TPrim(TPULong) -> testPatRangeUnsigned(
        c,
        lo,
        hi,
        inclusive,
        slot,
        t,
        onFail,
        true
      )
      case _ -> testPatRange(c, lo, hi, inclusive, slot, t, onFail)
    }
    case TpTuple(elems) -> lowerTuplePattern(c, elems, slot, t, onFail)
    case TpOr(alts) -> {
      val ok = freshLabel(c)
      for a in alts {
        val nextAlt = freshLabel(c)
        lowerPatTest(c, a, slot, t, nextAlt)
        emit(c, LGoto(label = ok))
        emit(c, LLabel(name = nextAlt))
      }
      emit(c, LGoto(label = onFail))
      emit(c, LLabel(name = ok))
    }
    // `p is T`: the scrutinee is tested against the class of `T` (nothing to test when it already is that class), cast to it and
    // matched by the inner pattern at the narrowed type.
    case TpTypeTest(inner, ty) -> match jvmTyOf(c.env, ty) {
      case Some(JRef(cls)) -> {
        val already = typeDescriptor(t) == typeDescriptor(JRef(className = cls))
        if not already {
          emitLoad(c, slot, t)
          emit(c, LInstanceof(className = cls))
          emit(c, LIfeq(label = onFail))
        }
        val narrowed = allocTemp(c, JRef(className = cls))
        emitLoad(c, slot, t)
        if not already {
          emit(c, LCheckcast(className = cls))
        }
        emitStore(c, narrowed, JRef(className = cls))
        lowerPatTest(c, inner, narrowed, JRef(className = cls), onFail)
      }
      case _ -> fail(c, "a type test of " + showTy(c.env, ty))
    }
    case _ -> fail(c, "a pattern of this kind")
  }
}

/// A pattern that binds a `Unit` or `Never` value: `Ok(u)` over a `Result[Unit, E]`.  A `Unit` has no slot (`LCtx.unitLocals`), so the
/// binding is recorded and the field is not read.
func isUnitBinding(c: in LCtx, p: in TPat): Bool {
  match p.kind {
    case TpBind(decl, inner) -> match inner {
      case None -> match decl.ty {
        case TPrim(TPUnit) -> {
          c.unitLocals.add(decl.id.id, true)
          true
        }
        // A `Never` payload (`Err(..)?` as a statement binds the `Ok` field of a `Result[Never, E]`) has no value either: its arm
        // never runs, and a read of it is as empty as a `Unit`'s.
        case TNever -> {
          c.unitLocals.add(decl.id.id, true)
          true
        }
        case _ -> false
      }
      case Some(_) -> false
    }
    case _ -> false
  }
}

/// A union case pattern: `instanceof` the case class, then each sub-pattern against the field it names.  A field whose
/// declared type is a bare type parameter holds an `Object` and is unerased to the sub-pattern's own type, from the
/// declaration, never from the scrutinee's type arguments.
func lowerCtorPattern(
  c: in LCtx,
  pat: in TPat,
  sym: in SymbolId,
  args: in List[TPat],
  slot: in Int,
  t: in JvmType,
  onFail: in String,
): Unit {
  match enumCaseOf(c, sym) {
    case Some((cls, name)) -> {
      emitLoad(c, slot, t)
      emit(c, LGetstatic(owner = cls, name = name, t = JRef(className = cls)))
      emit(c, LIfAcmpne(label = onFail))
      return
    }
    case None -> ()
  }
  val info = match caseOf(c, sym, "a case pattern") { case Some(i) -> i; case None -> return }
  val entryFields: List[TFieldSig] = match mapGet(c.env.entries, sym.id) {
    case Some(en) -> en.fields
    case None -> newList()
  }
  if args.count != info.fields.count or entryFields.count != info.fields.count {
    fail(c, "a case pattern with " + toString(args.count) + " of " + toString(info.fields.count) + " fields")
    return
  }
  emitLoad(c, slot, t)
  emit(c, LInstanceof(className = info.cls))
  emit(c, LIfeq(label = onFail))
  val caseTy = JRef(className = info.cls)
  var needsCase = false
  for a in args {
    match a.kind {
      case TpWild -> ()
      case _ -> if not isUnitBinding(c, a) { needsCase = true }
    }
  }
  if not needsCase {
    return
  }
  val caseSlot = allocTemp(c, caseTy)
  emitLoad(c, slot, t)
  emit(c, LCheckcast(className = info.cls))
  emitStore(c, caseSlot, caseTy)
  var i = 0
  for a in args {
    match a.kind {
      case TpWild -> ()
      case _ -> if not isUnitBinding(c, a) {
        val fld = info.fields[i]
        emitLoad(c, caseSlot, caseTy)
        emitGetfieldMasked(c, info.cls, fld.name, fld.ty)
        var valueTy = narrowInstanceSlot(c, fld.ty, a.ty)
        if erasesToObject(entryFields[i].ty) {
          match jvmTyOf(c.env, a.ty) {
            case None -> {
              fail(c, "a pattern over a field of type " + showTy(c.env, a.ty))
              return
            }
            case Some(pt) -> {
              emitUnerase(c, pt)
              valueTy = pt
            }
          }
        }
        val sub = allocTemp(c, valueTy)
        emitStore(c, sub, valueTy)
        lowerPatTest(c, a, sub, valueTy, onFail)
      }
    }
    i = i + 1
  }
}

/// A record pattern `Point(x = 0, y)`, or a case written with field names: the class is the type's (a case is tested
/// with `instanceof` first), each named field is read and matched like a case pattern's payload.
func lowerRecordPattern(
  c: in LCtx,
  pat: in TPat,
  sym: in SymbolId,
  fields: in List[TFieldPat],
  slot: in Int,
  t: in JvmType,
  onFail: in String,
): Unit {
  val isCase = isCaseSym(c, sym)
  val infoOpt = if isCase { caseOf(c, sym, "a record pattern") } else { recordOf(c, pat.ty, "a record pattern") }
  val info = match infoOpt { case Some(i) -> i; case None -> return }
  val entryFields: List[TFieldSig] = match mapGet(c.env.entries, sym.id) {
    case Some(en) -> en.fields
    case None -> newList()
  }
  if entryFields.count != info.fields.count {
    fail(
      c,
      "a record pattern whose declaration has " + toString(entryFields.count) + " of " + toString(info.fields.count) +
        " fields"
    )
    return
  }
  if isCase {
    emitLoad(c, slot, t)
    emit(c, LInstanceof(className = info.cls))
    emit(c, LIfeq(label = onFail))
  }
  val clsTy = JRef(className = info.cls)
  val clsSlot = allocTemp(c, clsTy)
  emitLoad(c, slot, t)
  emit(c, LCheckcast(className = info.cls))
  emitStore(c, clsSlot, clsTy)
  for fp in fields {
    match fp.pat.kind {
      case TpWild -> ()
      case _ -> if not isUnitBinding(c, fp.pat) {
        val i = fp.field.index
        if i < 0 or i >= info.fields.count {
          fail(c, "a record pattern field outside the layout")
          return
        }
        val fld = info.fields[i]
        emitLoad(c, clsSlot, clsTy)
        emitGetfieldMasked(c, info.cls, fld.name, fld.ty)
        var valueTy = narrowInstanceSlot(c, fld.ty, fp.pat.ty)
        if erasesToObject(entryFields[i].ty) {
          match jvmTyOf(c.env, fp.pat.ty) {
            case None -> {
              fail(c, "a pattern over a field of type " + showTy(c.env, fp.pat.ty))
              return
            }
            case Some(pt) -> {
              emitUnerase(c, pt)
              valueTy = pt
            }
          }
        }
        val sub = allocTemp(c, valueTy)
        emitStore(c, sub, valueTy)
        lowerPatTest(c, fp.pat, sub, valueTy, onFail)
      }
    }
  }
}

func emitUnreachable(c: in LCtx): Unit {
  val ps: List[JvmType] = newList()
  ps.add(JRef(className = "java/lang/String"))
  emit(c, LNew(className = "java/lang/IllegalStateException"))
  emit(c, LDup)
  emit(c, LPushString(s = "unreachable: no match arm applies"))
  emit(c, LInvokespecial(owner = "java/lang/IllegalStateException", name = "<init>", params = ps, ret = JVoid))
  emit(c, LAthrow)
}

func lowerMatch(c: in LCtx, e: in TExpr, scrut: in TExpr, arms: in List[TArm]): Unit {
  match scrut.ty {
    // A `Byte` is the canonical unsigned `Int` 0..255 on the stack, so its literal and range patterns compare as ints.
    case TPrim(TPByte) -> ()
    case TPrim(_) -> if not isStringTy(scrut.ty) {
      val k = match primOf(c, scrut.ty, "a match") { case Some(k) -> k; case None -> return }
    }
    case _ -> ()
  }
  val jt = match jvmTyOf(c.env, scrut.ty) {
    case Some(t) -> t
    case None -> {
      fail(c, "a match over a value of type " + showTy(c.env, scrut.ty))
      return
    }
  }
  lowerExpr(c, scrut)
  val slot = allocTemp(c, jt)
  emitStore(c, slot, jt)
  val endL = freshLabel(c)
  for a in arms {
    val next = freshLabel(c)
    lowerPatTest(c, a.pat, slot, jt, next)
    match a.guard {
      case Some(g) -> {
        lowerExpr(c, g)
        emit(c, LIfeq(label = next))
      }
      case None -> ()
    }
    lowerExpr(c, a.body)
    jumpTo(c, endL)
    emit(c, LLabel(name = next))
  }
  emitUnreachable(c)
  emit(c, LLabel(name = endL))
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
  val k = match primOf(c, lo.ty, "a for loop") { case Some(k) -> k; case None -> return }
  val jt = match k {
    case TPInt -> JInt
    case TPLong -> JLong
    case _ -> {
      fail(c, "a for loop over " + primKindName(k))
      return
    }
  }
  val declSlot = match pat.kind {
    case TpBind(decl, inner) -> match inner {
      case None -> allocSlot(c, decl.id, jt)
      case Some(_) -> {
        fail(c, "a for loop pattern")
        return
      }
    }
    case TpWild -> allocTemp(c, jt)
    case _ -> {
      fail(c, "a for loop pattern")
      return
    }
  }
  val limit = allocTemp(c, jt)
  lowerExpr(c, lo)
  emitStore(c, declSlot, jt)
  lowerExpr(c, hi)
  emitStore(c, limit, jt)
  val head = freshLabel(c)
  val step = freshLabel(c)
  val done = freshLabel(c)
  c.loops.add(LoopLabels(label = label, breakLabel = done, continueLabel = step, finDepth = c.fins.count))
  emit(c, LLabel(name = head))
  emitLoad(c, declSlot, jt)
  emitLoad(c, limit, jt)
  match jt {
    case JLong -> {
      emit(c, LLcmp)
      if inclusive {
        emit(c, LIfgt(label = done))
      } else {
        emit(c, LIfge(label = done))
      }
    }
    case _ -> if inclusive { emit(c, LIfIcmpgt(label = done)) } else { emit(c, LIfIcmpge(label = done)) }
  }
  lowerExpr(c, body)
  popValue(c, body.ty)
  emit(c, LLabel(name = step))
  if inclusive {
    // `MAX ..= MAX` must stop before stepping past the bound.
    emitLoad(c, declSlot, jt)
    emitLoad(c, limit, jt)
    match jt {
      case JLong -> {
        emit(c, LLcmp)
        emit(c, LIfeq(label = done))
      }
      case _ -> emit(c, LIfIcmpeq(label = done))
    }
  }
  emitLoad(c, declSlot, jt)
  match jt {
    case JLong -> {
      emit(c, LLconst(v = 1i64))
      emit(c, LLadd)
    }
    case _ -> {
      emit(c, LIconst(v = 1))
      emit(c, LIadd)
    }
  }
  emitStore(c, declSlot, jt)
  jumpTo(c, head)
  emit(c, LLabel(name = done))
  c.loops.removeAt(c.loops.count - 1)
}

/// The source line of a statement written in the source, for the line number table (docs/63 band B2); a statement a
/// middle-end pass made has no row, so it inherits the line before it.
func lineMark(c: in LCtx, s: in TStmt): Unit {
  if not isNoSourceSpan(s.span) and not isGeneratedSpan(s.span) {
    emit(c, LLineMarker(label = "__line_" + freshLabel(c), line = s.span.startPos.line))
  }
}

func zeroOf(c: in LCtx, t: in JvmType): Unit {
  match t {
    case JLong -> emit(c, LLconst(v = 0i64))
    case JDouble -> emit(c, LDconst(v = 0.0))
    case JFloat -> emit(c, LFconst(v = 0.0))
    case JRef(_) -> emit(c, LAconstNull)
    case JArray(_) -> emit(c, LAconstNull)
    case JVoid -> fail(c, "a Unit local")
    case _ -> emit(c, LIconst(v = 0))
  }
}

/// The JVM class a `catch` clause handles: `Bug` and `Exception` catch every panic, as the AST lowering has them.
func catchClassOfName(c: in LCtx, name: in String): Option[String] {
  if name == "Bug" or name == "Exception" {
    Some(value = "java/lang/Throwable")
  } else {
    fail(c, "a catch of " + name)
    None
  }
}

/// `spawn e`: inside a `scope`, a `Callable` that evaluates `e` is submitted to the scope's executor and the `Future` is
/// the handle; outside one `e` runs at once and its value (boxed) is the handle, as on the AST path (D995).
func lowerSpawn(c: in LCtx, inner: in TExpr): Unit {
  if c.execs.count == 0 {
    lowerExpr(c, inner)
    match jvmTyOf(c.env, inner.ty) {
      case Some(JVoid) -> emit(c, LAconstNull)
      case Some(jt) -> match boxOf(jt) { case Some(b) -> emit(c, b); case None -> () }
      case None -> fail(c, "a spawn of a value of type " + showTy(c.env, inner.ty))
    }
    return
  }
  val resTy = inner.ty
  val cls = dottedToPath(c.env.pkg) + "$TirTask$" + toString(c.env.emitted.shapes.count)
  c.env.emitted.shapes.add("task#" + cls, cls)
  val bodyCtx = LCtx(
    env = c.env,
    fnSym = c.fnSym,
    localNames = c.localNames,
    retTy = objectJvm(),
    retTirTy = resTy,
    insns = newList(),
    slots = newMap(),
    slotTys = newMap(),
    nextSlot = [1],
    nextLabel = [0],
    failures = newList(),
    loops = newList(),
    targets = newMap(),
    lambdaRet = Some(value = resTy)
  )
  // A `var` declared in the operand and written by a closure inside it lives in a cell, as in a lambda's body.
  for id in mapKeys(byRefLocalsOf(inner)) {
    bodyCtx.cellIds.add(id, true)
  }
  val fields: List[LClosureCapture] = newList()
  val ctorPs: List[JvmType] = newList()
  val seen: Map[Int, Bool] = newMap()
  val ids: List[LocalId] = newList()
  val arrayLocals: Map[Int, Ty] = newMap()
  val w = newWalker(
    { x: TExpr ->
      match x.kind {
        case XLocal(l) -> {
          match x.ty {
            case TArray(_, _) -> if not arrayLocals.containsKey(l.id) { arrayLocals.add(l.id, x.ty) }
            case _ -> if isBufferTy(x.ty) and not arrayLocals.containsKey(l.id) { arrayLocals.add(l.id, x.ty) }
          }
          if isSome(mapGet(c.slots, l.id)) and not seen.containsKey(l.id) {
            seen.add(l.id, true)
            ids.add(l)
          }
          None
        }
        case _ -> None
      }
    },
    { x: TExpr -> x }
  )
  walkExpr(w, inner)
  // A buffer handed to a task is shared before the task object is made: the share branches, which a half-built object on the stack
  // cannot cross.
  val sharedBuffers: Map[Int, Int] = newMap()
  for id in ids {
    match mapGet(arrayLocals, id.id) {
      case Some(bt) -> if isBufferTy(bt) {
        if not (c.refParams.containsKey(id.id) or c.cells.containsKey(id.id)) {
          match mapGet(c.slotTys, id.id) {
            case Some(st) -> {
              emitLocalValue(c, id)
              emitArrayCopyOnStack(c, bt)
              val tmp = allocTemp(c, st)
              emitStore(c, tmp, st)
              sharedBuffers.add(id.id, tmp)
            }
            case None -> ()
          }
        }
      }
      case None -> ()
    }
  }
  emitLoad(c, c.execs[c.execs.count - 1], executorJvm())
  emit(c, LNew(className = cls))
  emit(c, LDup)
  for id in ids {
    val slotTy = match mapGet(c.slotTys, id.id) {
      case Some(t) -> t
      case None -> {
        fail(c, "a spawned local with no slot")
        return
      }
    }
    if c.refParams.containsKey(id.id) or c.cells.containsKey(id.id) {
      fail(c, "a spawn that captures an out, inout or by-reference local")
      return
    }
    val fname = "c" + toString(id.id)
    fields.add(LClosureCapture(captureName = fname, captureType = slotTy))
    ctorPs.add(slotTy)
    match mapGet(sharedBuffers, id.id) {
      case Some(tmp) -> emitLoad(c, tmp, slotTy)
      case None -> {
        emitLocalValue(c, id)
        // An `array[N, T]` handed to a task is a copy (docs/01 section 2.8): the task owns its array, whatever the spawner writes after.
        match mapGet(arrayLocals, id.id) {
          case Some(arrTy) -> emitArrayCopyOnStack(c, arrTy)
          case None -> ()
        }
      }
    }
    emit(bodyCtx, LAload(slot = 0))
    emit(bodyCtx, LGetfield(owner = cls, name = fname, t = slotTy))
    declareLocal(bodyCtx, id, slotTy)
  }
  emit(c, LInvokespecial(owner = cls, name = "<init>", params = ctorPs, ret = JVoid))
  emit(
    c,
    LInvokeinterface(
      owner = "java/util/concurrent/ExecutorService",
      name = "submit",
      params = [JRef(className = "java/util/concurrent/Callable")],
      ret = JRef(className = "java/util/concurrent/Future"),
      argCount = 2
    )
  )
  lowerExpr(bodyCtx, inner)
  if bodyCtx.failures.count == 0 {
    trimDeadTail(bodyCtx)
    if not endsInJump(bodyCtx) {
      emitResult(bodyCtx, hasValue(inner.ty), inner.ty)
    }
  }
  if bodyCtx.failures.count > 0 {
    fail(c, bodyCtx.failures[0])
    return
  }
  c.env.emitted.closures.add(
    LClosure(
      closureClass = cls,
      ifaceClass = "java/util/concurrent/Callable",
      ifaceMethod = "call",
      captures = fields,
      methodParams = newList(),
      methodRet = objectJvm(),
      bodyInsns = bodyCtx.insns,
      bodyMaxLocals = bodyCtx.nextSlot[0],
      extraMethods = newList()
    )
  )
}

/// `scope { body }`: a virtual-thread executor lives in a temporary for the body and is closed on every way out of it
/// (`close` waits for the spawned tasks); D995.
func lowerScope(c: in LCtx, body: in TExpr): Unit {
  val slot = allocTemp(c, executorJvm())
  emit(
    c,
    LInvokestatic(
      owner = "java/util/concurrent/Executors",
      name = "newVirtualThreadPerTaskExecutor",
      params = newList(),
      ret = executorJvm()
    )
  )
  emitStore(c, slot, executorJvm())
  c.execs.add(slot)
  beginExecFin(c, slot)
  lowerExpr(c, body)
  popValue(c, body.ty)
  endFin(c, None)
  c.execs.removeAt(c.execs.count - 1)
}

/// Opens a region protected by the finalizer `body` (a `finally` or a `defer`): D994.
func beginFin(c: in LCtx, body: in TExpr): Unit {
  openFin(c, Some(value = body), -1, -1)
}

/// A region that wakes the waiters of the receiver's barriers when it ends, on every way out: the body of a member of a protected type
/// that has a `when:` barrier (the AST lowering's `defer { __lyric_protected_notify() }`).
func beginNotifyFin(c: in LCtx): Unit {
  openFin(c, None, -1, -1)
  val i = c.fins.count - 1
  val f = c.fins[i]
  c.fins.removeAt(i)
  c.fins.add(
    Fin(
      body = None,
      execSlot = -1,
      iterSlot = -1,
      notifyThis = true,
      cur = f.cur,
      segStarts = f.segStarts,
      segEnds = f.segEnds
    )
  )
}

/// A region that closes the generator iterator in `iterSlot` when it ends: the `for` over a generator's exits all run it.
func beginIterFin(c: in LCtx, iterSlot: in Int): Unit {
  openFin(c, None, -1, iterSlot)
}

/// A region that closes the executor in `execSlot` when it ends (a `scope` block, D995): `close` waits for the tasks.
func beginExecFin(c: in LCtx, execSlot: in Int): Unit {
  openFin(c, None, execSlot, -1)
}

func openFin(c: in LCtx, body: in Option[TExpr], execSlot: in Int, iterSlot: in Int): Unit {
  val s = freshLabel(c)
  markLive(c, s)
  emit(c, LLabel(name = s))
  emit(c, LNop)
  c.fins.add(
    Fin(body = body, execSlot = execSlot, iterSlot = iterSlot, cur = [s], segStarts = newList(), segEnds = newList())
  )
}

func executorJvm(): JvmType {
  JRef(className = "java/util/concurrent/ExecutorService")
}

/// The finalizer's code: its body, or the close of a scope's executor.  On the exception path (`exceptional`) a scope does
/// not wait for its unfinished tasks: `shutdownNow` interrupts them and the exception goes on at once (#5569), where
/// `close` would join a task that never ends.
func emitFinBody(c: in LCtx, f: in Fin, exceptional: in Bool): Unit {
  match f.body {
    case Some(b) -> {
      lowerExpr(c, b)
      popValue(c, b.ty)
    }
    case None -> if f.notifyThis {
      emit(c, LAload(slot = 0))
      emit(c, LInvokevirtual(owner = "java/lang/Object", name = "notifyAll", params = newList(), ret = JVoid))
    } else if f.iterSlot >= 0 {
      // `close()` the iterator when it is `AutoCloseable`: a Lyric generator's `<G>$Iter` unwinds a producer suspended at a `yield`,
      // running its pending `finally` and `defer` blocks (D142, D143).
      val noClose = freshLabel(c)
      emitLoad(c, f.iterSlot, objectJvm())
      emit(c, LInstanceof(className = "java/lang/AutoCloseable"))
      emit(c, LIfeq(label = noClose))
      emitLoad(c, f.iterSlot, objectJvm())
      emit(c, LCheckcast(className = "java/lang/AutoCloseable"))
      emit(
        c,
        LInvokeinterface(owner = "java/lang/AutoCloseable", name = "close", params = newList(), ret = JVoid, argCount = 1)
      )
      emit(c, LLabel(name = noClose))
    } else {
      emitLoad(c, f.execSlot, executorJvm())
      if exceptional {
        emit(
          c,
          LInvokeinterface(
            owner = "java/util/concurrent/ExecutorService",
            name = "shutdownNow",
            params = newList(),
            ret = JRef(className = "java/util/List"),
            argCount = 1
          )
        )
        emit(c, LPop)
      } else {
        emit(
          c,
          LInvokeinterface(
            owner = "java/util/concurrent/ExecutorService",
            name = "close",
            params = newList(),
            ret = JVoid,
            argCount = 1
          )
        )
      }
    }
  }
}

/// Runs the finalizer `i` inline.  The exception range is closed first, so an exception the finalizer throws is not caught
/// by its own handler, and reopened after when `reopen` (the code that follows is still in the region).  The finalizers
/// opened after `i` are out of scope while it runs: a `return` inside it replays only the outer ones.
func runFin(c: in LCtx, i: in Int, reopen: in Bool): Unit {
  val f = c.fins[i]
  val endL = freshLabel(c)
  markLive(c, endL)
  emit(c, LLabel(name = endL))
  f.segStarts.add(f.cur[0])
  f.segEnds.add(endL)
  val stash: List[Fin] = newList()
  while c.fins.count > i {
    stash.add(c.fins[i])
    c.fins.removeAt(i)
  }
  emitFinBody(c, f, false)
  for x in stash {
    c.fins.add(x)
  }
  if reopen {
    val s = freshLabel(c)
    markLive(c, s)
    emit(c, LLabel(name = s))
    emit(c, LNop)
    f.cur[0] = s
  }
}

/// Runs the finalizers from the innermost down to the one at index `downTo`, as a `return`, `break` or `continue` leaving
/// their regions does.
func replayFins(c: in LCtx, downTo: in Int): Unit {
  var i = c.fins.count - 1
  while i >= downTo {
    runFin(c, i, true)
    i = i - 1
  }
}

/// `return x` with `x` on the stack: the value waits in a temporary while the open finalizers run.
func returnThroughFins(c: in LCtx, ty: in Ty): Unit {
  if c.fins.count == 0 {
    return
  }
  if hasValue(ty) {
    match jvmTyOf(c.env, ty) {
      case Some(jt) -> {
        val tmp = allocTemp(c, jt)
        emitStore(c, tmp, jt)
        replayFins(c, 0)
        emitLoad(c, tmp, jt)
      }
      case None -> fail(c, "a return value of type " + showTy(c.env, ty))
    }
  } else {
    replayFins(c, 0)
  }
}

/// Ends the innermost region: the finalizer runs on the fall-off (`value`, when the region yields one, is on the stack and
/// waits in a temporary), and a catch-all handler runs it again and rethrows.
func endFin(c: in LCtx, value: in Option[JvmType]): Unit {
  val i = c.fins.count - 1
  val f = c.fins[i]
  val afterL = freshLabel(c)
  if endsInJump(c) {
    // The region's code ends in a return, a throw or a jump: there is no fall-off to run the finalizer on, and nothing
    // (no value, no store) to carry, so only the exception range is closed.
    val endL = freshLabel(c)
    markLive(c, endL)
    emit(c, LLabel(name = endL))
    f.segStarts.add(f.cur[0])
    f.segEnds.add(endL)
    c.fins.removeAt(i)
  } else {
    var tmp = -1
    match value {
      case Some(jt) -> {
        tmp = allocTemp(c, jt)
        emitStore(c, tmp, jt)
      }
      case None -> ()
    }
    runFin(c, i, false)
    c.fins.removeAt(i)
    match value {
      case Some(jt) -> emitLoad(c, tmp, jt)
      case None -> ()
    }
    jumpTo(c, afterL)
  }
  if f.segStarts.count > 0 {
    val handlerL = freshLabel(c)
    val throwable = JRef(className = "java/lang/Throwable")
    // The entries are meta-instructions: listed before the handler's code so that code, which ends in a throw, is the last
    // instruction (a later return the caller emits is then recognised as unreachable).
    var k = 0
    while k < f.segStarts.count {
      emit(
        c,
        LTryCatch(
          startLabel = f.segStarts[k],
          endLabel = f.segEnds[k],
          handlerLabel = handlerL,
          catchClass = finCatchClass(c)
        )
      )
      k = k + 1
    }
    markLive(c, handlerL)
    emit(c, LLabel(name = handlerL))
    val ex = allocTemp(c, throwable)
    emitStore(c, ex, throwable)
    if f.iterSlot >= 0 {
      // The exception already propagating wins over one the close raises, which is attached to it with `addSuppressed` as
      // `try`-with-resources does (D143); the close is its own protected range, so it is not caught by this handler.
      val closeStart = freshLabel(c)
      val closeEnd = freshLabel(c)
      val suppressL = freshLabel(c)
      val rethrowL = freshLabel(c)
      emit(
        c,
        LTryCatch(
          startLabel = closeStart,
          endLabel = closeEnd,
          handlerLabel = suppressL,
          catchClass = "java/lang/Throwable"
        )
      )
      markLive(c, closeStart)
      emit(c, LLabel(name = closeStart))
      emitFinBody(c, f, true)
      markLive(c, closeEnd)
      emit(c, LLabel(name = closeEnd))
      emit(c, LGoto(label = rethrowL))
      markLive(c, suppressL)
      emit(c, LLabel(name = suppressL))
      val sup = allocTemp(c, throwable)
      emitStore(c, sup, throwable)
      // `addSuppressed` rejects the exception itself.
      emitLoad(c, ex, throwable)
      emitLoad(c, sup, throwable)
      emit(c, LIfAcmpeq(label = rethrowL))
      emitLoad(c, ex, throwable)
      emitLoad(c, sup, throwable)
      emit(c, LInvokevirtual(owner = "java/lang/Throwable", name = "addSuppressed", params = [throwable], ret = JVoid))
      markLive(c, rethrowL)
      emit(c, LLabel(name = rethrowL))
      emitLoad(c, ex, throwable)
      emit(c, LAthrow)
    } else {
      emitFinBody(c, f, true)
      emitLoad(c, ex, throwable)
      emit(c, LAthrow)
    }
  }
  emit(c, LLabel(name = afterL))
}

/// The statements of a block from `from` on, then its tail: a `defer` opens a region over what follows it in the block.
func lowerBlockFrom(c: in LCtx, ty: in Ty, stmts: in List[TStmt], from: in Int, tail: in Option[TExpr]): Unit {
  var i = from
  while i < stmts.count {
    match stmts[i].kind {
      case TsDefer(db) -> {
        if endsInJump(c) {
          return
        }
        beginFin(c, db)
        lowerBlockFrom(c, ty, stmts, i + 1, tail)
        val value = if hasValue(ty) { jvmTyOf(c.env, ty) } else { None }
        endFin(c, value)
        return
      }
      case _ -> lowerStmt(c, stmts[i])
    }
    i = i + 1
  }
  match tail {
    case Some(t) -> lowerExpr(c, t)
    case None -> ()
  }
}

/// `try { body } catch E { handler }`, as a statement: the body's range is protected by one exception-table entry per
/// clause, each handler is entered with the exception on the stack and ends by jumping past the others.  A `finally` is a
/// region protected by a finalizer (`beginFin`, `endFin`): it runs on the fall-off, before a `return`, `break` or `continue`
/// that leaves the region, and in a catch-all handler that rethrows (D994).
func lowerTry(c: in LCtx, body: in TExpr, catches: in List[TCatch], finallyBody: in Option[TExpr]): Unit {
  match finallyBody {
    case Some(fb) -> {
      beginFin(c, fb)
      if catches.count > 0 {
        lowerTryCatches(c, body, catches)
      } else {
        lowerExpr(c, body)
        popValue(c, body.ty)
      }
      endFin(c, None)
    }
    case None -> {
      if catches.count == 0 {
        fail(c, "a try with no catch")
        return
      }
      lowerTryCatches(c, body, catches)
    }
  }
}

func lowerTryCatches(c: in LCtx, body: in TExpr, catches: in List[TCatch]): Unit {
  val startL = freshLabel(c)
  val endL = freshLabel(c)
  val afterL = freshLabel(c)
  emit(c, LLabel(name = startL))
  emit(c, LNop)
  lowerExpr(c, body)
  popValue(c, body.ty)
  markLive(c, endL)
  emit(c, LLabel(name = endL))
  jumpTo(c, afterL)
  val entries: List[LInsn] = newList()
  for cc in catches {
    val cls = match catchClassOfName(c, cc.exceptionType) { case Some(k) -> k; case None -> return }
    val handlerL = freshLabel(c)
    markLive(c, handlerL)
    emit(c, LLabel(name = handlerL))
    val exTy = JRef(className = cls)
    match cc.binding {
      case Some(decl) -> {
        val slot = allocSlot(c, decl.id, exTy)
        emitStore(c, slot, exTy)
      }
      case None -> emit(c, LPop)
    }
    lowerExpr(c, cc.body)
    popValue(c, cc.body.ty)
    jumpTo(c, afterL)
    entries.add(LTryCatch(startLabel = startL, endLabel = endL, handlerLabel = handlerL, catchClass = cls))
  }
  for en in entries {
    emit(c, en)
  }
  emit(c, LLabel(name = afterL))
}

func lowerStmt(c: in LCtx, s: in TStmt): Unit {
  // A statement after a return, a throw or a jump cannot run, and its labels (a loop's, a try's) would have no jumps.
  if endsInJump(c) {
    return
  }
  lineMark(c, s)
  match s.kind {
    case TsLet(pat, init) -> lowerPatBind(c, pat, init)
    case TsVar(decl, init) -> {
      val jt = match jvmTyOf(c.env, decl.ty) {
        case Some(t) -> t
        case None -> {
          fail(c, "a local of type " + showTy(c.env, decl.ty))
          return
        }
      }
      match jt {
        case JVoid -> {
          match init {
            case Some(i) -> {
              requireSameTy(c, i.ty, decl.ty, "a var initializer")
              lowerExpr(c, i)
            }
            case None -> ()
          }
          c.unitLocals.add(decl.id.id, true)
          return
        }
        case _ -> ()
      }
      match init {
        case Some(i) -> {
          requireSameTy(c, i.ty, decl.ty, "a var initializer")
          lowerExpr(c, i)
        }
        case None -> {
          // An array has no uninitialised state: the checker records its zero value as the initializer (D167), and a generic body over
          // a length parameter has none (the zero is known only in each instance), so the local would hold `null`.
          match decl.ty {
            case TArray(_, _) -> {
              fail(c, "an array local with no zero value")
              return
            }
            case _ -> ()
          }
          zeroOf(c, jt)
        }
      }
      declareLocal(c, decl.id, jt)
    }
    case TsExpr(x) -> {
      lowerExpr(c, x)
      popValue(c, x.ty)
    }
    case TsReturn(v) -> {
      match v {
        case Some(x) -> {
          // A value that never completes (a `match` whose every arm returns) leaves nothing to return.
          val diverges = match x.ty { case TNever -> true; case _ -> false }
          if not diverges {
            requireSameTy(c, x.ty, c.retTirTy, "a return value")
          }
          lowerExpr(c, x)
          if diverges {
            if c.failures.count == 0 and not endsInJump(c) {
              emitUnreachable(c)
            }
          } else {
            returnThroughFins(c, x.ty)
            emitResult(c, hasValue(x.ty), x.ty)
          }
        }
        case None -> {
          replayFins(c, 0)
          emitResult(c, false, c.retTirTy)
        }
      }
    }
    case TsBreak(label) -> match findLoop(c, label) {
      case Some(l) -> {
        replayFins(c, l.finDepth)
        emit(c, LGoto(label = l.breakLabel))
      }
      case None -> fail(c, "a break outside a loop")
    }
    case TsContinue(label) -> match findLoop(c, label) {
      case Some(l) -> {
        replayFins(c, l.finDepth)
        emit(c, LGoto(label = l.continueLabel))
      }
      case None -> fail(c, "a continue outside a loop")
    }
    case TsWhile(label, cond, body) -> {
      val head = freshLabel(c)
      val done = freshLabel(c)
      c.loops.add(LoopLabels(label = label, breakLabel = done, continueLabel = head, finDepth = c.fins.count))
      emit(c, LLabel(name = head))
      // `while true` has no exit but its `break`s: a `done` label no jump reaches ends the loop without a fall-through.
      val alwaysTrue = match cond.kind { case XLit(TLBool(b)) -> b; case _ -> false }
      if not alwaysTrue {
        lowerExpr(c, cond)
        emit(c, LIfeq(label = done))
      }
      lowerExpr(c, body)
      popValue(c, body.ty)
      jumpTo(c, head)
      emit(c, LLabel(name = done))
      c.loops.removeAt(c.loops.count - 1)
    }
    case TsLoop(label, body) -> {
      val head = freshLabel(c)
      val done = freshLabel(c)
      c.loops.add(LoopLabels(label = label, breakLabel = done, continueLabel = head, finDepth = c.fins.count))
      emit(c, LLabel(name = head))
      lowerExpr(c, body)
      popValue(c, body.ty)
      jumpTo(c, head)
      emit(c, LLabel(name = done))
      c.loops.removeAt(c.loops.count - 1)
    }
    case TsFor(label, pat, iter, body) -> if isGeneratorCall(c, iter) {
      lowerForGenerator(c, label, pat, iter, body)
    } else {
      match iter.kind {
        case XRange(lo, hi, inclusive) -> lowerForRange(c, label, pat, lo, hi, inclusive, body)
        case _ -> match iter.ty {
          case TArray(_, elem) -> if isSome(primArrayElemOf(iter.ty)) {
            lowerForPrimArray(c, label, pat, iter, elem, body)
          } else {
            lowerForList(c, label, pat, iter, elem, body)
          }
          case TSlice(elem) -> lowerForSlice(c, label, pat, iter, elem, body)
          case _ -> if isBufferTy(iter.ty) {
            lowerForBuffer(c, label, pat, iter, pat.ty, body)
          } else {
            match listElemOf(iter.ty) {
              case Some(elem) -> lowerForList(c, label, pat, iter, elem, body)
              case None -> match iterableElemOfLoop(iter.ty, pat) {
                case Some(elem) -> lowerForIterable(c, label, pat, iter, elem, body)
                case None -> fail(c, "a for loop over " + showTy(c.env, iter.ty))
              }
            }
          }
        }
      }
    }
    case TsThrow(x) -> match x.ty {
      case TException -> {
        lowerExpr(c, x)
        emit(c, LAthrow)
      }
      case _ -> fail(c, "a throw of " + showTy(c.env, x.ty))
    }
    case TsTry(body, catches, finallyBody) -> lowerTry(c, body, catches, finallyBody)
    case TsDefer(_) -> fail(c, "a defer")
    case TsScope(_, body) -> lowerScope(c, body)
    case TsInvariant(_, _) -> fail(c, "a loop invariant")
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

/// An `if`, `match` or block of type `Never` has no value for a join after it: control cannot reach the next instruction (every
/// path returned, threw or called a function that never returns, possibly through a `try`'s dead jumps), so say so, or the
/// join is a frame with an empty stack where the code that follows expects a value.
func endIfNever(c: in LCtx, e: in TExpr): Unit {
  match e.ty {
    case TNever -> if c.failures.count == 0 and not endsInJump(c) { emitUnreachable(c) }
    case _ -> ()
  }
}

/// A read of a value parameter inside a member lowered for a per-value class: the class's value as a literal of the parameter's type.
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

/// Lowers `e`, leaving its value on the stack (nothing for `Unit` and `Never`).
func lowerExpr(c: in LCtx, e: in TExpr): Unit {
  if c.failures.count > 0 {
    return
  }
  match e.kind {
    case XLit(lit) -> lowerLit(c, e, lit)
    case XValueParam(_, _) -> lowerValueParam(c, e)
    case XLocal(l) -> {
      if c.unitLocals.containsKey(l.id) {
        return
      }
      match mapGet(c.slots, l.id) {
        case Some(s) -> match mapGet(c.refParams, l.id) {
          case Some(elem) -> emitRefParamGet(c, s, elem)
          case None -> if c.cells.containsKey(l.id) {
            emitCellGet(c, s, match mapGet(c.slotTys, l.id) { case Some(t) -> t; case None -> JInt })
          } else {
            val t = match mapGet(c.slotTys, l.id) { case Some(t) -> t; case None -> JInt }
            emitLoad(c, s, t)
          }
        }
        case None -> fail(c, "a read of a local with no slot")
      }
    }
    case XCall(callee, args) -> {
      lowerCall(c, e, callee, args)
      // A call that never returns (`: Never`) leaves nothing on the stack and control never reaches the next
      // instruction: say so, or a following return finds an empty stack.
      match e.ty {
        case TNever -> if c.failures.count == 0 and not endsInJump(c) { emitUnreachable(c) }
        case _ -> ()
      }
    }
    case XConvert(kind, inner) -> lowerConvert(c, e, kind, inner)
    case XLambda(ps, caps, lbody) -> lowerLambda(c, e, ps, caps, lbody)
    case XListLit(elems) -> lowerListLit(c, e, elems)
    case XArrayCopy(inner) -> lowerArrayCopy(c, inner)
    case XZeroValue(zt) -> lowerArrayZero(c, zt)
    case XTuple(elems) -> lowerTuple(c, elems)
    case XShort(op, lhs, rhs) -> lowerShort(c, e, op, lhs, rhs)
    case XIf(cond, t, f) -> {
      lowerIf(c, e, cond, t, f)
      endIfNever(c, e)
    }
    case XBlock(stmts, tail) -> {
      lowerBlockFrom(c, e.ty, stmts, 0, tail)
      endIfNever(c, e)
    }
    case XAssign(place, op, value) -> {
      // A nested assignment in the value must not take over the subject the outer one's range check names.
      val outer = mapGet(c.assignSpan, 0)
      val outerSubject = mapGet(c.assignSubject, 0)
      val dropAssign = c.assignSpan.remove(0)
      val dropSubject = c.assignSubject.remove(0)
      c.assignSpan.add(0, e.span)
      lowerAssign(c, place, op, value)
      val dropInner = c.assignSpan.remove(0)
      val dropInnerSubject = c.assignSubject.remove(0)
      match outer {
        case Some(sp) -> c.assignSpan.add(0, sp)
        case None -> ()
      }
      match outerSubject {
        case Some(s) -> c.assignSubject.add(0, s)
        case None -> ()
      }
    }
    case XMatch(scrut, arms, _) -> {
      lowerMatch(c, e, scrut, arms)
      endIfNever(c, e)
    }
    case XInterp(parts) -> lowerInterp(c, parts)
    case XAwait(inner) -> lowerAwait(c, e, inner)
    case XSpawn(inner) -> lowerSpawn(c, inner)
    case XYield(inner) -> lowerYield(c, inner)
    case XGlobal(sym, typeArgs) -> lowerGlobalRead(c, e, sym, typeArgs)
    case XConstruct(sym, fields) -> lowerConstruct(c, e, sym, fields)
    case XField(recv, f) -> lowerField(c, e, recv, f)
    case XCopy(base, updates) -> lowerCopy(c, e, base, updates)
    case XIndex(recv, idx, how) -> lowerIndex(c, e, recv, idx, how)
    case _ -> fail(c, "expression " + exprKindName(e))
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
    case XArrayCopy(_) -> "XArrayCopy"
    case XZeroValue(_) -> "XZeroValue"
  }
}

/// `t` as a fallback reason spells it: a named type by its DefPath key rather than its symbol id.
func showTy(env: in TirLowerEnv, t: in Ty): String {
  match t {
    case TNamed(sym, args) -> {
      val head = match keyOfSym(env, sym) { case Some(k) -> k; case None -> "#" + toString(sym.id) }
      if args.count == 0 {
        head
      } else {
        var parts = ""
        for a in args {
          parts = parts + (if parts.length > 0 { ", " } else { "" }) + showTy(env, a)
        }
        head + "[" + parts + "]"
      }
    }
    case _ -> renderTy(t)
  }
}

func hasBarrier(fn: in TFnDecl): Bool {
  match fn.barrier {
    case Some(_) -> true
    case None -> false
  }
}

/// The body of a function; of a member of a protected type (`prot`), the entry checks, then the member's own `when:` barrier waited on
/// (docs/08 section 8.2: `requires:` first, then the barrier), then the rest, in a region that wakes the waiters on every way out when
/// the type has a barrier.  The method is `synchronized`, so the wait releases the instance's monitor.
func lowerMemberBody(c: in LCtx, fn: in TFnDecl, body: in TExpr, prot: in Option[Bool]): Unit {
  match prot {
    case None -> lowerExpr(c, body)
    case Some(notify) -> {
      if notify {
        beginNotifyFin(c)
      }
      match body.kind {
        case XBlock(stmts, tail) -> {
          var i = 0
          while i < fn.entryChecks and i < stmts.count and c.failures.count == 0 {
            lowerStmt(c, stmts[i])
            i = i + 1
          }
          emitBarrierWait(c, fn)
          lowerBlockFrom(c, body.ty, stmts, i, tail)
        }
        case _ -> {
          emitBarrierWait(c, fn)
          lowerExpr(c, body)
        }
      }
      if notify {
        val value = if hasValue(body.ty) { jvmTyOf(c.env, body.ty) } else { None }
        endFin(c, value)
      }
    }
  }
}

/// `while not (barrier) { this.wait() }`: waiting releases the monitor and blocks until a member's exit wakes the waiters.
func emitBarrierWait(c: in LCtx, fn: in TFnDecl): Unit {
  match fn.barrier {
    case None -> ()
    case Some(b) -> {
      val head = freshLabel(c)
      val done = freshLabel(c)
      emit(c, LLabel(name = head))
      lowerExpr(c, b)
      emit(c, LIfne(label = done))
      emit(c, LAload(slot = 0))
      emit(c, LInvokevirtual(owner = "java/lang/Object", name = "wait", params = newList(), ret = JVoid))
      jumpTo(c, head)
      emit(c, LLabel(name = done))
    }
  }
}

/// Lowers one function.  The `LFunc` has the AST lowering's shape: public static, the declared parameter and result
/// types, `maxStack` 16 and `maxLocals` the slots used.
pub func lowerTirFunction(env: in TirLowerEnv, fn: in TFnDecl, name: in String): Result[LFunc, TirFallback] {
  lowerTirFunctionAs(env, fn, name, false)
}

/// Lowers a function, or with `isMethod` an instance method of a class: the first parameter is `this` (slot 0, not in the
/// descriptor) and the `LFunc` is public and not static.
pub func lowerTirFunctionAs(
  env: in TirLowerEnv, fn: in TFnDecl, name: in String, isMethod: in Bool
): Result[LFunc, TirFallback] {
  lowerTirFunctionWith(env, fn, name, isMethod, newList(), None, None)
}

/// Whether `t` is a layout instance class (D1540).
func isInstanceTy(env: in TirLowerEnv, t: in Ty): Bool {
  match t {
    case TNamed(sym, _) -> env.typeInstHome.containsKey(sym.id)
    case _ -> false
  }
}

/// Whether a parameter or the result of `fn` is a layout instance class.
func signatureNamesInstance(env: in TirLowerEnv, fn: in TFnDecl): Bool {
  if isInstanceTy(env, fn.ret) {
    return true
  }
  for p in fn.params {
    if isInstanceTy(env, p.local.ty) {
      return true
    }
  }
  false
}

/// The value on the stack read from a slot of JVM type `slotTy` at the type `t`: the AST lowering types a field of a generic type at a
/// layout-divergent argument as `Object` (#10291), so an instance class is cast from it.  The result is the stack value's type.
func narrowInstanceSlot(c: in LCtx, slotTy: in JvmType, t: in Ty): JvmType {
  if isObjectJvm(slotTy) and isInstanceTy(c.env, t) {
    match jvmTyOf(c.env, t) {
      case Some(jt) -> {
        emitUnerase(c, jt)
        return jt
      }
      case None -> fail(c, "a field of type " + showTy(c.env, t))
    }
  }
  slotTy
}

/// `prot` is `Some(notify)` for a member of a protected type, whose `when:` barrier is waited on after the entry checks and whose exits wake
/// the waiters of the type's barriers when `notify`; the caller makes the method `synchronized`.
/// `lowerTirFunctionAs` for a function the AST lowering also knows the descriptor of (`astParams`: the non-receiver parameters,
/// `astRet`): a parameter the AST erased to `Object` where the TIR has a class (the `Self` of an interface method, D1221) is declared
/// `Object` and narrowed with a `checkcast` on entry, and a class result the AST erased to `Object` is declared `Object`, so the method
/// overrides the interface's erased signature as the AST lowering's does.
pub func lowerTirFunctionWith(
  env: in TirLowerEnv,
  fn: in TFnDecl,
  name: in String,
  isMethod: in Bool,
  astParams: in List[JvmType],
  astRet: in Option[JvmType],
  prot: in Option[Bool],
  hostIface: in Bool = false,
): Result[LFunc, TirFallback] {
  val body = match fn.body {
    case Some(b) -> b
    case None -> return Err(error = TirFallback(sym = fn.sym, reason = "no body"))
  }
  if fn.isGenerator {
    return Err(error = TirFallback(sym = fn.sym, reason = "an async generator"))
  }
  val hasClauses = fn.preconds.count > 0 or fn.postconds.count > 0 or fn.invariants.count > 0
  if (hasBarrier(fn) and not isSome(prot)) or (hasClauses and not env.contractsElaborated) {
    return Err(error = TirFallback(sym = fn.sym, reason = "a function with contracts"))
  }
  val retTy = match jvmTyOf(env, fn.ret) {
    case Some(t) -> t
    case None -> return Err(error = TirFallback(sym = fn.sym, reason = "a result of type " + showTy(env, fn.ret)))
  }
  val narrowTo = narrowedRetOf(astRet, retTy, hostIface)
  val c = LCtx(
    env = env,
    fnSym = fn.sym,
    retTy = retTy,
    retTirTy = fn.ret,
    insns = newList(),
    slots = newMap(),
    slotTys = newMap(),
    nextSlot = [0],
    nextLabel = [0],
    failures = newList(),
    loops = newList(),
    targets = newMap(),
    retNarrow = narrowTo
  )
  registerLocalNames(c, body, fn)
  val byRef = byRefLocalsOf(body)
  for p in fn.params {
    match p.mode {
      case TMIn -> ()
      case _ -> {
        val dropped = byRef.remove(p.local.id.id)
      }
    }
  }
  for id in mapKeys(byRef) {
    c.cellIds.add(id, true)
  }
  val ptys: List[JvmType] = newList()
  val rangeParams: List[RangeParam] = newList()
  val narrowParams: List[TParamDecl] = newList()
  val narrowSlots: List[Int] = newList()
  val boxParams: List[TParamDecl] = newList()
  val boxSlots: List[Int] = newList()
  val boxElems: List[JvmType] = newList()
  val copyPrimSlots: List[Int] = newList()
  val copyPrimTys: List[JvmType] = newList()
  var selfSeen = false
  for p in fn.params {
    val isRef = match p.mode { case TMIn -> false; case _ -> true }
    // An `out` or `inout` parameter of an inline range type holds the caller's place, which is in its range already; a write to it in the body
    // is a check of its own, with the parameter's name as the subject, and nothing else checks it (the entry guard below is for `in` ones).
    val jt = match jvmTyOf(env, p.local.ty) {
      case Some(t) -> t
      case None -> return Err(error = TirFallback(sym = fn.sym, reason = "a parameter of type " + showTy(env, p.local.ty)))
    }
    // A `Unit` parameter is an `Object` holding `null` in the descriptor (D271) and has no slot to read (`LCtx.unitLocals`).
    val isUnitParam = match jt { case JVoid -> true; case _ -> false }
    if isUnitParam and isRef {
      return Err(error = TirFallback(sym = fn.sym, reason = "an out or inout Unit parameter"))
    }
    if isRef {
      if isMethod and not selfSeen {
        return Err(error = TirFallback(sym = fn.sym, reason = "an out or inout receiver"))
      }
      match refKindOf(jt) {
        case None -> return Err(error = TirFallback(sym = fn.sym, reason = "an out or inout parameter of type " + showTy(env, p.local.ty)))
        case Some(_) -> ()
      }
      val refTy = JRef(className = refIfaceOf(jt))
      ptys.add(refTy)
      selfSeen = true
      val refSlot = allocSlot(c, p.local.id, refTy)
      c.refParams.add(p.local.id.id, jt)
      // The function's own descriptor names the place-reference interface, so the package emits it even when nothing in the package calls
      // a function that passes a place (#10138).
      markHelper(c, refIfaceOf(jt))
    } else {
      val isReceiver = isMethod and ptys.count == 0 and not selfSeen
      val astIdx = ptys.count
      val erasedSelf = not isReceiver and not isUnitParam and astIdx < astParams.count and isObjectJvm(astParams[astIdx]) and
        isClassJvm(jt)
      val arrayNarrowed = not isReceiver and astIdx < astParams.count and isNarrowerRefArray(astParams[astIdx], jt)
      val hostArrayElem = if isReceiver or astIdx >= astParams.count {
        None
      } else {
        hostPrimArrayElem(astParams[astIdx], jt)
      }
      val byteArrayParam = hostArrayElem.isSome()
      // The primitive array a host passes where the Lyric parameter is a slice of that scalar is the slice itself (D1521, D1524): copied on
      // entry, so a host that keeps or writes into its array does not change the slice.
      val bytesCopied = hostIface and not isReceiver and astIdx < astParams.count and isSamePrimArray(astParams[astIdx], jt) and
        isPrimSliceTy(p.local.ty)
      val slotTy = if isUnitParam or erasedSelf {
        objectJvm()
      } else if arrayNarrowed or byteArrayParam {
        astParams[astIdx]
      } else {
        jt
      }
      if not isReceiver {
        ptys.add(slotTy)
      }
      val slot = allocSlot(c, p.local.id, slotTy)
      if bytesCopied {
        copyPrimSlots.add(slot)
        copyPrimTys.add(jt)
      }
      if erasedSelf {
        narrowParams.add(p)
        narrowSlots.add(slot)
      }
      if byteArrayParam {
        boxParams.add(p)
        boxSlots.add(slot)
        boxElems.add(unwrapOr(hostArrayElem, JByte))
      }
      if isUnitParam {
        c.unitLocals.add(p.local.id.id, true)
      }
      selfSeen = true
      // The AST lowering checks an inline range parameter on entry, so a caller that stays on the AST path relies on the
      // callee's check; the TIR also checks the argument at the call (`CvRangeCheck`), which that caller does not run.
      match p.local.ty {
        // `UInt` and `ULong` share the `int` and `long` of the signed types but compare unsigned, which `emitRangeGuard` does for them.
        case TRefined(u, _, _, _, _, _) -> match u {
          case TPrim(TPUInt) -> rangeParams.add(
            RangeParam(
              name = p.local.name,
              slot = slot,
              jt = jt,
              ty = p.local.ty
            )
          )
          case TPrim(TPULong) -> rangeParams.add(
            RangeParam(
              name = p.local.name,
              slot = slot,
              jt = jt,
              ty = p.local.ty
            )
          )
          case TPrim(TPInt) -> rangeParams.add(
            RangeParam(
              name = p.local.name,
              slot = slot,
              jt = jt,
              ty = p.local.ty
            )
          )
          case TPrim(TPLong) -> rangeParams.add(
            RangeParam(
              name = p.local.name,
              slot = slot,
              jt = jt,
              ty = p.local.ty
            )
          )
          case TPrim(TPDouble) -> rangeParams.add(
            RangeParam(
              name = p.local.name,
              slot = slot,
              jt = jt,
              ty = p.local.ty
            )
          )
          case TPrim(TPFloat) -> rangeParams.add(
            RangeParam(
              name = p.local.name,
              slot = slot,
              jt = jt,
              ty = p.local.ty
            )
          )
          case _ -> return Err(
            error = TirFallback(sym = fn.sym, reason = "a parameter of the inline range type " + showTy(env, p.local.ty))
          )
        }
        case _ -> ()
      }
    }
  }
  // The primitive array of each host-passed slice parameter is copied once on entry (after every parameter has its slot, so the copy's
  // temporary is not one of them).
  var cpi = 0
  while cpi < copyPrimSlots.count {
    val cpTy = copyPrimTys[cpi]
    emitLoad(c, copyPrimSlots[cpi], cpTy)
    match cpTy {
      case JArray(cel) -> emitCopyPrimArray(c, cel)
      case _ -> ()
    }
    emitStore(c, copyPrimSlots[cpi], cpTy)
    cpi = cpi + 1
  }
  // A parameter declared `Object` where the TIR has a class is read through a slot of that class, narrowed once on entry.
  var ni = 0
  while ni < narrowParams.count {
    val np = narrowParams[ni]
    val narrowTy = match jvmTyOf(env, np.local.ty) { case Some(t) -> t; case None -> objectJvm() }
    val dropSlot = c.slots.remove(np.local.id.id)
    val dropTy = c.slotTys.remove(np.local.id.id)
    emitLoad(c, narrowSlots[ni], objectJvm())
    emit(c, LCheckcast(className = typeDescriptorClass(narrowTy)))
    val narrowSlot = allocSlot(c, np.local.id, narrowTy)
    emitStore(c, narrowSlot, narrowTy)
    ni = ni + 1
  }
  // A primitive array the host passes is read as the boxed slice a Lyric `slice[T]` is: converted once on entry.
  var bi = 0
  while bi < boxParams.count {
    val bp = boxParams[bi]
    val boxEl = boxElems[bi]
    val boxName = boxArrayHelperName(boxEl)
    val dropBox = c.slots.remove(bp.local.id.id)
    val dropBoxTy = c.slotTys.remove(bp.local.id.id)
    markHelper(c, boxName)
    emitLoad(c, boxSlots[bi], JArray(elem = boxEl))
    emit(
      c,
      LInvokestatic(
        owner = dottedToPath(c.env.pkg),
        name = boxName,
        params = [JArray(elem = boxEl)],
        ret = JArray(elem = objectJvm())
      )
    )
    val boxedSlot = allocSlot(c, bp.local.id, JArray(elem = objectJvm()))
    emitStore(c, boxedSlot, JArray(elem = objectJvm()))
    bi = bi + 1
  }
  for rp in rangeParams {
    match rp.ty {
      case TRefined(u, lo, hi, inclusive, loF, hiF) -> {
        val message = "RangeViolated: " + ownerOfFn(env, fn.sym) + " parameter " + rp.name + " must be in " +
          rangeTextOf(c, rp.ty)
        if isFloatingPrim(u) {
          emitFloatRangeGuard(c, rp.slot, rp.jt, loF, hiF, inclusive, message)
        } else {
          emitRangeGuard(c, rp.slot, rp.jt, lo, hi, inclusive, message, isUnsignedPrim(u))
        }
      }
      case _ -> ()
    }
  }
  lowerMemberBody(c, fn, body, prot)
  if hasValue(body.ty) {
    requireSameTy(c, body.ty, fn.ret, "a result")
  }
  if c.failures.count > 0 {
    return Err(error = TirFallback(sym = fn.sym, reason = c.failures[0]))
  }
  // The body's value is the function's result.
  trimDeadTail(c)
  if not endsInJump(c) {
    if hasValue(body.ty) {
      emitMemberReturn(c, retTy)
    } else {
      emit(c, LReturn)
    }
  }
  val declaredRet = match astRet {
    case Some(a) -> if (isObjectJvm(a) and isClassJvm(retTy)) or isNarrowableRet(a, retTy, hostIface) {
      a
    } else {
      retTy
    }
    case None -> retTy
  }
  Ok(
    value = LFunc(
      flags = if isMethod { 0x0001 } else { 0x0009 },
      name = name,
      params = ptys,
      ret = declaredRet,
      insns = c.insns,
      maxStack = 16,
      maxLocals = c.nextSlot[0]
    )
  )
}

/// The body of an async generator as the instructions of its producer's `run()` (D1038, `lowerAsyncGenerator`): slot 0 is `this`,
/// each parameter is read from its field of `genClass` into a slot of its own, and every `yield` is an `LYield` after the operand
/// is coerced to the element type.  The parameters' types and the element type must be the AST lowering's, since the generator class
/// and its factory are built from those (`astParams`, `astElem`).
pub func lowerTirGeneratorBody(
  env: in TirLowerEnv,
  fn: in TFnDecl,
  genClass: in String,
  astParams: in List[JvmType],
  astElem: in JvmType,
): Result[List[LInsn], TirFallback] {
  val body = match fn.body {
    case Some(b) -> b
    case None -> return Err(error = TirFallback(sym = fn.sym, reason = "no body"))
  }
  if fn.preconds.count > 0 or fn.postconds.count > 0 or fn.invariants.count > 0 or hasBarrier(fn) {
    return Err(error = TirFallback(sym = fn.sym, reason = "an async generator with contracts"))
  }
  val elem = match jvmTyOf(env, fn.ret) {
    case Some(t) -> t
    case None -> return Err(error = TirFallback(sym = fn.sym, reason = "a generator of " + showTy(env, fn.ret)))
  }
  if typeDescriptor(elem) != typeDescriptor(astElem) {
    return Err(
      error = TirFallback(
        sym = fn.sym,
        reason = "a generator element " + typeDescriptor(elem) + " where the AST lowering has " +
          typeDescriptor(astElem)
      )
    )
  }
  if fn.params.count != astParams.count {
    return Err(error = TirFallback(sym = fn.sym, reason = "a generator whose parameters differ from the AST lowering's"))
  }
  val c = LCtx(
    env = env,
    fnSym = fn.sym,
    retTy = JVoid,
    retTirTy = fn.ret,
    insns = newList(),
    slots = newMap(),
    slotTys = newMap(),
    nextSlot = [1],
    nextLabel = [0],
    failures = newList(),
    loops = newList(),
    targets = newMap(),
    genElem = Some(value = elem)
  )
  registerLocalNames(c, body, fn)
  val byRef = byRefLocalsOf(body)
  for id in mapKeys(byRef) {
    c.cellIds.add(id, true)
  }
  var pi = 0
  for p in fn.params {
    match p.mode {
      case TMIn -> ()
      case _ -> return Err(error = TirFallback(sym = fn.sym, reason = "an out or inout parameter of an async generator"))
    }
    val jt = match jvmTyOf(env, p.local.ty) {
      case Some(t) -> t
      case None -> return Err(error = TirFallback(sym = fn.sym, reason = "a parameter of type " + showTy(env, p.local.ty)))
    }
    match jt {
      case JVoid -> return Err(error = TirFallback(sym = fn.sym, reason = "a Unit parameter of an async generator"))
      case _ -> ()
    }
    match p.local.ty {
      case TRefined(_, _, _, _, _, _) -> return Err(
        error = TirFallback(sym = fn.sym, reason = "a parameter of the inline range type " + showTy(env, p.local.ty))
      )
      case _ -> ()
    }
    if typeDescriptor(jt) != typeDescriptor(astParams[pi]) {
      return Err(
        error = TirFallback(
          sym = fn.sym,
          reason = "a generator parameter " + typeDescriptor(jt) + " where the AST lowering has " +
            typeDescriptor(astParams[pi])
        )
      )
    }
    val slot = allocSlot(c, p.local.id, jt)
    emit(c, LAload(slot = 0))
    emit(c, LGetfield(owner = genClass, name = p.local.name, t = jt))
    emitStore(c, slot, jt)
    pi = pi + 1
  }
  lowerExpr(c, body)
  if hasValue(body.ty) {
    popValue(c, body.ty)
  }
  if c.failures.count > 0 {
    return Err(error = TirFallback(sym = fn.sym, reason = c.failures[0]))
  }
  trimDeadTail(c)
  Ok(value = c.insns)
}

/// The element of the host's primitive array parameter `ast` where the typed IR has the boxed `Object[]` of a `slice[T]` (D1433 for `byte[]`,
/// D1435 for the other primitive arrays): the parameter is declared as the host's and boxed once on entry.  `short[]` has no Lyric element.
func hostPrimArrayElem(ast: in JvmType, tir: in JvmType): Option[JvmType] {
  match ast {
    case JArray(ae) -> match tir {
      case JArray(te) -> if isObjectJvm(te) and isBoxableHostElem(ae) {
        Some(value = ae)
      } else {
        None
      }
      case _ -> None
    }
    case _ -> None
  }
}

func isBoxableHostElem(el: in JvmType): Bool {
  match el {
    case JByte -> true
    case JInt -> true
    case JLong -> true
    case JFloat -> true
    case JDouble -> true
    case JBoolean -> true
    case JChar -> true
    case _ -> false
  }
}

/// The package helper that boxes the host's primitive array of element `el` as the `Object[]` of a Lyric slice (`__lyricBoxBytes` for `byte[]`).
func boxArrayHelperName(el: in JvmType): String {
  match el {
    case JByte -> "__lyricBoxBytes"
    case _ -> "__lyricBoxArr_" + typeDescriptor(el)
  }
}

/// Whether the AST lowering's array parameter `ast` is an array of a class where the typed IR has an array of `Object` (a host method of an
/// `impl` of an extern interface, whose descriptor comes from the class metadata: `Callback[]` for a `slice[Object]`): the parameter is
/// declared as the AST's, and the body reads it as the `Object[]` it is (arrays are covariant).
func isNarrowerRefArray(ast: in JvmType, tir: in JvmType): Bool {
  match ast {
    case JArray(ae) -> match tir { case JArray(te) -> isClassJvm(ae) and isObjectJvm(te); case _ -> false }
    case _ -> false
  }
}

/// A JVM reference type that is a class other than `Object` (not an array, a `String` is one).
func isClassJvm(t: in JvmType): Bool {
  match t {
    case JRef(cls) -> cls != "java/lang/Object"
    case _ -> false
  }
}

/// The internal name of a class type, for `checkcast`.
func typeDescriptorClass(t: in JvmType): String {
  match t {
    case JRef(cls) -> cls
    case _ -> "java/lang/Object"
  }
}

/// A function the checker synthesises into the AST after the TIR is built (D1006).
pub func isAstOnlyHelper(name: in String): Bool {
  isPipelineHelperName(name) or Str.startsWith(name, "__lyric_cov_")
}

/// A function (`owner` "") or a member of the type `owner` called `name` that the typed IR did not lower and the lowering recorded no
/// reason for (it returned before it looked: no unit, a target of another package) is counted as a fallback, so strict mode ends the
/// build in `J0010` for it (D1438): there is no AST lowering left to take it.  The census names a member `owner.name` and a function
/// `name`, so only that exact entry hides the miss: a lowered member of another type with the same name does not.
pub func tirNoteMissing(unit: in TirUnitInput, owner: in String, name: in String): Unit {
  val label = if owner.length == 0 { name } else { owner + "." + name }
  for f in unit.census.fallbacks {
    if Str.startsWith(f, label + ": ") {
      return
    }
  }
  for f in unit.census.valFallbacks {
    if Str.startsWith(f, label + ": ") {
      return
    }
  }
  unit.census.fallbacks.add(label + ": no typed-IR lowering")
}

/// Counts a function whose wrapper is emitted from its `@externTarget` declaration, which the TIR seam does not lower.
pub func tirNoteExtern(unit: in TirUnitInput, name: in String): Unit {
  unit.census.externs.add(name)
}

func fallbackOf(unit: in TirUnitInput, name: in String, reason: in String): Option[LFunc] {
  unit.census.fallbacks.add(name + ": " + reason)
  None
}

/// The one of `candidates` whose whole-path spelling is `declName` (the AST copy of a type argument it had to qualify), or
/// `candidates` when none or several are.
func wholePathSpelled(unit: in TirUnitInput, candidates: in List[TFnDecl], declName: in String): List[TFnDecl] {
  val exact: List[TFnDecl] = newList()
  for f in candidates {
    match mapGet(unit.names, f.sym.id) {
      case Some(key) -> match tirTopLevelFn(key) {
        case Some(n) -> if n.isInstance and n.fullName == declName { exact.add(f) }
        case None -> ()
      }
      case None -> ()
    }
  }
  if exact.count == 1 {
    exact
  } else {
    candidates
  }
}

/// The functions of `candidates`, all answering to one AST copy's name, whose lowered descriptor is `astParams` and `astRet`: the
/// function the copy stands for when exactly one agrees and every other candidate lowered to a different descriptor, `candidates`
/// itself otherwise (so the caller reports the ambiguity as before).  A candidate the lowering refuses may be the copy's own
/// instance, so it keeps a lone agreeing one from being taken: its erased descriptor would agree with any instance.
func sameDescriptor(
  env: in TirLowerEnv,
  candidates: in List[TFnDecl],
  astName: in String,
  astParams: in List[JvmType],
  astRet: in JvmType,
): List[TFnDecl] {
  val agreeing: List[TFnDecl] = newList()
  var unknown = 0
  for f in candidates {
    match lowerTirFunction(env, f, astName) {
      case Ok(lf) -> {
        if buildDescriptor(lf.params, lf.ret) == buildDescriptor(astParams, astRet) {
          agreeing.add(f)
        }
      }
      case Err(_) -> {
        unknown = unknown + 1
      }
    }
  }
  if agreeing.count == 1 and unknown == 0 {
    agreeing
  } else {
    candidates
  }
}

/// With `LYRIC_JVM_VIA_TIR_TRACE=1`, the instances of the generic an AST copy `declName` stands for that the unit holds, with the names
/// they answer to: why none matched.
func traceNoBodyCandidates(unit: in TirUnitInput, declName: in String, arity: in Int): Unit {
  val cut = match Str.indexOf(declName, "__") { case Some(i) -> i; case None -> return }
  val base = Str.substring(declName, 0, cut)
  for f in unit.pkg.funcs {
    match mapGet(unit.names, f.sym.id) {
      case Some(key) -> match tirTopLevelFn(key) {
        case Some(n) -> if n.isInstance and f.params.count == arity and Str.startsWith(n.name, base + "__") {
          Console.error("    no-body trace: " + declName + " ~ " + key + " (" + n.name + " | " + n.altName + ")")
        }
        case None -> ()
      }
      case None -> ()
    }
  }
}

/// Of several instances that share one head and arity (the same generic at the same type arguments, written under two keys), the first
/// in key order; `fns` unchanged when they do not all share one, or when one is not an instance (D1371).
func oneOfSameHead(unit: in TirUnitInput, fns: in List[TFnDecl]): List[TFnDecl] {
  if fns.count < 2 {
    return fns
  }
  var head = ""
  var first: Option[TFnDecl] = None
  var firstKey = ""
  for f in fns {
    val key = match mapGet(unit.names, f.sym.id) { case Some(k) -> k; case None -> return fns }
    match tirTopLevelFn(key) {
      case Some(n) -> {
        if not n.isInstance or n.head == "" {
          return fns
        }
        if head == "" {
          head = n.head + "/" + toString(n.arity)
        } else if head != n.head + "/" + toString(n.arity) {
          return fns
        }
        if not isSome(first) or key < firstKey {
          first = Some(value = f)
          firstKey = key
        }
      }
      case None -> return fns
    }
  }
  match first {
    case Some(f) -> {
      val one: List[TFnDecl] = newList()
      one.add(f)
      one
    }
    case None -> fns
  }
}

/// `LYRIC_JVM_VIA_TIR_SKIP=a,b` keeps the named functions on the AST path, to bisect a difference between the two paths:
/// an entry is a function's name (`concat`), `<package>.<name>` or `<package>.` (the whole package).
func skippedByEnv(pkg: in String, name: in String): Bool {
  val skip = Environment.getVarOrDefault("LYRIC_JVM_VIA_TIR_SKIP", "")
  if skip == "" {
    return false
  }
  for entry in Str.split(skip, ",") {
    if entry == name or entry == pkg + "." + name or entry == pkg + "." {
      return true
    }
  }
  false
}

/// `declName` without the `__in__<Pkg_Path>` alias the AST monomorphiser gives a generic of another package whose bare name another function
/// of the unit takes (`start__in__Ui_Grid__Customer` for `Ui.Grid::start[Customer]`, `Lyric.Tir.Mono`'s `bareIsThis`): `start__Customer`, the
/// name the instance's own spellings are matched against.  `declName` as it is when it carries no alias for `n`'s package.
pub func withoutInAlias(n: in TirFnName, declName: in String): String {
  val mark = n.base + "__in__" + Str.replace(n.pkg, ".", "_") + "__"
  if Str.startsWith(declName, mark) {
    n.base + "__" + Str.substring(declName, mark.length)
  } else {
    declName
  }
}

/// `name`, an AST copy name of the instance `n` (`start__Customer`), with the `__in__<Pkg_Path>` alias of its package.
pub func withInAlias(n: in TirFnName, name: in String): String {
  if Str.startsWith(name, n.base + "__") {
    n.base + "__in__" + Str.replace(n.pkg, ".", "_") + Str.substring(name, n.base.length)
  } else {
    name
  }
}

/// The initialiser of the module value `name` lowered from the typed IR (docs/70 phase 4b part 20, D1395): a static method
/// `__val_init_<name>()` of the unit's class that returns the value, which the class initialiser calls and stores.  None when the unit
/// declares no such value or the lowering does not cover its initialiser, and the AST lowering initialises it.  Not counted in the
/// census: it is neither a function of the program nor, when it falls back, a strict violation.
pub func tirModuleValInit(unit: in TirUnitInput, env: in TirLowerEnv, name: in String): Option[LFunc] {
  for v in unit.pkg.vals {
    if v.name == name {
      match lowerTirFunction(env, moduleValAsFn(v), "__val_init_" + name) {
        case Ok(lf) -> return Some(value = lf)
        case Err(fb) -> {
          unit.census.valFallbacks.add(name + ": " + fb.reason)
          return None
        }
      }
    }
  }
  None
}

/// The binding initialisers of the wire `name` lowered from the typed IR (docs/70 phase 4b part 26, D1444): one private static method
/// `bootstrap$init$<member>()` per binding, in the order `bootstrap` builds them, with the JVM type of each binding and of each `@provided`
/// member (the type of its field).  None, counted as a wire fallback with the reason (a strict violation), when the unit has no such wire,
/// the members read each other in a cycle, or an initialiser or a member type is not covered, and the AST lowering emits the whole wire.
pub record TirWireBinding {
  name: String
  valTy: JvmType
  fn: LFunc
}

pub record TirWireInits {
  /// `@provided` members in declaration order, with their field types.
  provided: List[TirWireParam]
  bindings: List[TirWireBinding]
}

pub record TirWireParam {
  name: String
  valTy: JvmType
}

pub func tirWireInits(
  unit: in TirUnitInput, env: in TirLowerEnv, name: in String, astTys: in Map[String, JvmType]
): Option[TirWireInits] {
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
  // The field types before anything is lowered: a wire the AST's registered signatures disagree with stays on the AST path, and no lambda
  // class of its initialisers has been made by then.
  for m in w.members {
    match jvmTyOf(env, m.ty) {
      case Some(jt) -> match mapGet(astTys, m.name) {
        case Some(at) -> if typeDescriptor(at) != typeDescriptor(jt) {
          unit.census.wireFallbacks.add(
            name + ": the member " + m.name + " is " + typeDescriptor(jt) + " in the typed IR and " + typeDescriptor(at) +
              " in the AST"
          )
          return None
        }
        case None -> ()
      }
      case None -> ()
    }
  }
  val provided: List[TirWireParam] = newList()
  for m in w.members {
    match m.kind {
      case TwProvided -> match jvmTyOf(env, m.ty) {
        case Some(jt) -> provided.add(TirWireParam(name = m.name, valTy = jt))
        case None -> {
          unit.census.wireFallbacks.add(name + ": a @provided member " + m.name + " of type " + showTy(env, m.ty))
          return None
        }
      }
      case _ -> ()
    }
  }
  val bindings: List[TirWireBinding] = newList()
  for idx in order {
    val m = w.members[idx]
    match m.kind {
      case TwProvided -> ()
      case TwScoped(_) -> {
        unit.census.wireFallbacks.add(name + ": the scoped binding " + m.name + " (#2972: no backend lowers scoped bindings)")
        return None
      }
      case _ -> {
        val jt = match jvmTyOf(env, m.ty) {
          case Some(t) -> t
          case None -> {
            unit.census.wireFallbacks.add(name + ": the binding " + m.name + " of type " + showTy(env, m.ty))
            return None
          }
        }
        env.lambdaOwner.clear()
        env.lambdaOwner.add(dottedToPath(env.pkg) + "/" + name)
        val lowered = lowerTirFunction(env, wireMemberAsFn(m), "bootstrap$init$" + m.name)
        env.lambdaOwner.clear()
        match lowered {
          case Ok(lf) -> bindings.add(TirWireBinding(name = m.name, valTy = jt, fn = lf))
          case Err(fb) -> {
            unit.census.wireFallbacks.add(name + ": the binding " + m.name + ": " + fb.reason)
            return None
          }
        }
      }
    }
  }
  Some(value = TirWireInits(provided = provided, bindings = bindings))
}

/// The seam of the code generator: `declName` with `arity` parameters, lowered from the unit's TIR as `astName`, or
/// `None` (counted with its reason) when the TIR has no body for it, the lowering does not cover it, or its
/// descriptor is not the AST lowering's `astParams` and `astRet`.
pub func tirTryFunction(
  unit: in TirUnitInput,
  env: in TirLowerEnv,
  declName: in String,
  arity: in Int,
  astName: in String,
  astParams: in List[JvmType],
  astRet: in JvmType,
): Option[LFunc] {
  // An AST copy is named by the whole package path of each type argument (`Lyric.Tir.Mono`, #9879), so the instance a copy stands for is
  // the one whose `fullName` is the copy's name.  A call the checker recorded no closed type arguments for keeps the name
  // `Lyric.Tir.Mono` inferred, which may write a type by a shorter path; only when no instance is named exactly does the copy's name
  // admit the shorter spellings (`astNameAdmits`), and then instances of one short name are told apart by their descriptors.
  val exact: List[TFnDecl] = newList()
  val candidates: List[TFnDecl] = newList()
  val own: List[TFnDecl] = newList()
  for f in unit.pkg.funcs {
    match mapGet(unit.names, f.sym.id) {
      case Some(key) -> match tirTopLevelFn(key) {
        case Some(n) -> if f.params.count == arity {
          val dn = if n.isInstance { withoutInAlias(n, declName) } else { declName }
          if n.isInstance and n.fullName == dn {
            exact.add(f)
          }
          if (n.pkg == env.pkg or n.isInstance) and (n.name == dn or n.altName == dn or isOverloadOrdinalName(n, dn) or (n.isInstance and astNameAdmits(n.head, dn))) {
            candidates.add(f)
            if n.pkg == env.pkg {
              own.add(f)
            }
          }
        }
        case None -> ()
      }
      case None -> ()
    }
  }
  // Two packages that declare a generic of one name (`makeTypedArray1`) each have an instance at the same type in a
  // bundle, and each class lowers its own: a function of the unit's package outranks an instance of another package's.
  val found0 = if exact.count == 1 { exact } else if candidates.count > 1 and own.count == 1 { own } else { candidates }
  // Several instances answer to the copy's name: two instances at types of one short name (`diff__SessionMsg_Msg` for
  // `Edit.Logic::Msg` and `List.Logic::Msg`).  The copy is the one whose lowered descriptor is the copy's own (D1257); several
  // that agree stay an overloaded function.
  val found1 = if found0.count > 1 {
    sameDescriptor(env, wholePathSpelled(unit, found0, declName), astName, astParams, astRet)
  } else {
    found0
  }
  val found = oneOfSameHead(unit, found1)
  if skippedByEnv(env.pkg, declName) {
    return fallbackOf(unit, declName, "skipped by LYRIC_JVM_VIA_TIR_SKIP")
  }
  if found.count == 0 {
    // The checker's structural-`toString` renderers, covariant conversions and range checkers are appended to the AST
    // after the TIR is built, so the TIR has no body for them by design: it carries the `toString` of the structured
    // type, `CvCovariant` and `CvRangeCheck` as nodes.  They are not counted, and go with the AST lowering.
    if isAstOnlyHelper(declName) {
      return None
    }
    if Environment.getVarOrDefault("LYRIC_JVM_VIA_TIR_TRACE", "") == "1" and Str.contains(declName, "__") {
      traceNoBodyCandidates(unit, declName, arity)
    }
    return fallbackOf(unit, declName, "no TIR body")
  }
  if found.count > 1 {
    if Environment.getVarOrDefault("LYRIC_JVM_VIA_TIR_TRACE", "") == "1" {
      for f in found {
        Console.error(
          "    overload trace: " + declName + " ~ " +
            (match mapGet(unit.names, f.sym.id) { case Some(k) -> k; case None -> "#" + toString(f.sym.id) })
        )
      }
    }
    return fallbackOf(unit, declName, "an overloaded function")
  }
  // The AST lowering types a generic type at a layout-divergent argument as `Object` (#10291), so a signature that names an instance
  // class is declared `Object` too and narrowed on entry, as a generic member's erased slot is.
  val lowered = if signatureNamesInstance(env, found[0]) {
    lowerTirFunctionWith(env, found[0], astName, false, astParams, Some(value = astRet), None)
  } else {
    lowerTirFunction(env, found[0], astName)
  }
  match lowered {
    case Err(fb) -> fallbackOf(unit, declName, fb.reason)
    case Ok(lf) -> {
      if buildDescriptor(lf.params, lf.ret) != buildDescriptor(astParams, astRet) {
        return fallbackOf(unit, declName, descriptorDiffers(lf.params, lf.ret, astParams, astRet))
      }
      unit.census.lowered.add(declName)
      Some(value = lf)
    }
  }
}

/// The producer of the async generator `declName`, lowered from the unit's TIR as the instructions of its generator class `genClass`'s
/// `run()`, or `None` (counted with its reason) when the lowering does not cover it or its parameters and element are not the AST
/// lowering's `astParams` and `astElem`.
pub func tirTryGenerator(
  unit: in TirUnitInput,
  env: in TirLowerEnv,
  declName: in String,
  arity: in Int,
  genClass: in String,
  astParams: in List[JvmType],
  astElem: in JvmType,
): Option[List[LInsn]] {
  val found: List[TFnDecl] = newList()
  for f in unit.pkg.funcs {
    match mapGet(unit.names, f.sym.id) {
      case Some(key) -> match tirTopLevelFn(key) {
        case Some(n) -> if n.pkg == env.pkg and n.name == declName and f.params.count == arity and f.isGenerator {
          found.add(f)
        }
        case None -> ()
      }
      case None -> ()
    }
  }
  if skippedByEnv(env.pkg, declName) {
    unit.census.fallbacks.add(declName + ": skipped by LYRIC_JVM_VIA_TIR_SKIP")
    return None
  }
  if found.count == 0 {
    unit.census.fallbacks.add(declName + ": no TIR body")
    return None
  }
  if found.count > 1 {
    unit.census.fallbacks.add(declName + ": an overloaded function")
    return None
  }
  match lowerTirGeneratorBody(env, found[0], genClass, astParams, astElem) {
    case Err(fb) -> {
      unit.census.fallbacks.add(declName + ": " + fb.reason)
      None
    }
    case Ok(insns) -> {
      unit.census.lowered.add(declName)
      Some(value = insns)
    }
  }
}

/// The fallback reason of a function whose TIR descriptor is not the AST lowering's: both descriptors, so the census can say why.
func descriptorDiffers(
  tirParams: in List[JvmType], tirRet: in JvmType, astParams: in List[JvmType], astRet: in JvmType
): String {
  "its descriptor differs from the AST lowering's (TIR " + buildDescriptor(tirParams, tirRet) + ", AST " +
    buildDescriptor(astParams, astRet) +
    ")"
}

/// The seam for a record's instance methods: `declName` of the record `owner`, lowered from the unit's TIR as `astName`
/// with the AST lowering's descriptor (`astParams` without the receiver), or `None` (counted with its reason).
pub func tirTryMethod(
  unit: in TirUnitInput,
  env: in TirLowerEnv,
  owner: in String,
  declName: in String,
  astName: in String,
  astParams: in List[JvmType],
  astRet: in JvmType,
  isImpl: in Bool,
): Option[LFunc] {
  tryMethodWith(unit, env, owner, declName, astName, astParams, astRet, isImpl, None)
}

/// The seam for a member of an `impl` of an interface for a type another package declares (#10456): the class of that type
/// cannot take the method, so it is a static method whose first parameter is the receiver.  `owner` names the holder class
/// after the target, and `astParams` excludes the receiver.
pub func tirTryForeignImplMethod(
  unit: in TirUnitInput,
  env: in TirLowerEnv,
  owner: in String,
  declName: in String,
  astParams: in List[JvmType],
  astRet: in JvmType,
): Option[LFunc] {
  tryMethodWith(unit, env, owner, declName, declName, astParams, astRet, true, None, false, true)
}

/// The seam for an `impl` member of an extern interface of the target class `owner`: as `tirTryMethod`, for the member whose descriptor comes from the
/// host's class metadata.  `None` (counted with its reason) when the typed IR cannot lower it with that descriptor.
pub func tirTryExternImplMethod(
  unit: in TirUnitInput,
  env: in TirLowerEnv,
  owner: in String,
  declName: in String,
  astParams: in List[JvmType],
  astRet: in JvmType,
): Option[LFunc] {
  tryMethodWith(unit, env, owner, declName, declName, astParams, astRet, true, None, true)
}

/// The seam for a member (`entry` or `func`) of the protected type `owner`: as `tirTryMethod`, with the member's `when:` barrier waited on and
/// the waiters woken on its exits when the type has a barrier.  The caller makes the method `synchronized`.
pub func tirTryProtectedMember(
  unit: in TirUnitInput,
  env: in TirLowerEnv,
  owner: in String,
  declName: in String,
  astParams: in List[JvmType],
  astRet: in JvmType,
): Option[LFunc] {
  var notify = false
  for f in unit.pkg.funcs {
    if hasBarrier(f) {
      match mapGet(unit.names, f.sym.id) {
        case Some(key) -> match tirMethodKey(key) {
          case Some(n) -> if n.pkg == env.pkg and n.owner == owner and not n.isImpl { notify = true }
          case None -> ()
        }
        case None -> ()
      }
    }
  }
  // A method the contract elaborator moved into the type from an `impl Iface for P` block is an `impl` member of the typed IR, built
  // with the type's invariants (D1408): it is lowered as the entry it became.
  tryMethodWith(
    unit,
    env,
    owner,
    declName,
    declName,
    astParams,
    astRet,
    not hasOwnMember(unit, env, owner, declName),
    Some(value = notify)
  )
}

/// Whether the typed IR has a member `declName` declared in the body of the type `owner` (not an `impl` member).
func hasOwnMember(unit: in TirUnitInput, env: in TirLowerEnv, owner: in String, declName: in String): Bool {
  for f in unit.pkg.funcs {
    match mapGet(unit.names, f.sym.id) {
      case Some(key) -> match tirMethodKey(key) {
        case Some(n) -> if n.pkg == env.pkg and n.owner == owner and n.name == declName and not n.isImpl {
          return true
        }
        case None -> ()
      }
      case None -> ()
    }
  }
  false
}

/// As `tirTryProtectedMember`, for the member of the per-value class of the protected type `owner` over the value `value` (`Ring__V3`): the
/// one generic member is lowered with the value parameter read as `value` (D1420).
pub func tirTryProtectedMemberAt(
  unit: in TirUnitInput,
  env: in TirLowerEnv,
  owner: in String,
  declName: in String,
  astParams: in List[JvmType],
  astRet: in JvmType,
  value: in Int,
): Option[LFunc] {
  val bound: List[Int] = newList()
  bound.add(value)
  bound.add(valueParamPosition(unit, env, owner))
  tirTryProtectedMember(unit, env.copy(valueBinding = bound), owner, declName, astParams, astRet)
}

/// The position of the value parameter among the parameters of the generic protected type `owner` (the first value parameter of its members).
func valueParamPosition(unit: in TirUnitInput, env: in TirLowerEnv, owner: in String): Int {
  for f in unit.pkg.funcs {
    match mapGet(unit.names, f.sym.id) {
      case Some(key) -> match tirMethodKey(key) {
        case Some(n) -> if n.pkg == env.pkg and n.owner == owner and not n.isImpl {
          var i = 0
          while i < f.typeParams.count and i < f.ownerParamCount {
            if isSome(f.typeParams[i].valueTy) {
              return i
            }
            i = i + 1
          }
        }
        case None -> ()
      }
      case None -> ()
    }
  }
  0
}

func tryMethodWith(
  unit: in TirUnitInput,
  env: in TirLowerEnv,
  owner: in String,
  declName: in String,
  astName: in String,
  astParams: in List[JvmType],
  astRet: in JvmType,
  isImpl: in Bool,
  prot: in Option[Bool],
  externImpl: in Bool = false,
  foreignTarget: in Bool = false,
): Option[LFunc] {
  val label = owner + "." + declName
  if skippedByEnv(env.pkg, label) {
    return fallbackOf(unit, label, "skipped by LYRIC_JVM_VIA_TIR_SKIP")
  }
  val found: List[TFnDecl] = newList()
  for f in unit.pkg.funcs {
    match mapGet(unit.names, f.sym.id) {
      case Some(key) -> match tirMethodKey(key) {
        case Some(n) -> if n.pkg == env.pkg and n.owner == owner and n.name == declName and n.isImpl == isImpl and f.params.count == astParams.count + 1 {
          found.add(f)
        }
        case None -> ()
      }
      case None -> ()
    }
  }
  if found.count == 0 {
    return fallbackOf(unit, label, "no TIR body")
  }
  // A generic method of a type or an `impl` stays one generic member (`Tir.Mono` under the functions-only policy, D1283) beside the
  // instances a call through an interface asked for; the AST lowering emits the one erased method, whose body is the generic member's.
  val typeParamFns: List[TFnDecl] = newList()
  for f in found {
    if f.typeParams.count > 0 {
      typeParamFns.add(f)
    }
  }
  val chosen = if found.count > 1 and typeParamFns.count == 1 { typeParamFns } else { found }
  if chosen.count > 1 {
    return fallbackOf(unit, label, "an overloaded method")
  }
  // The builder carries the clauses an `impl` inherits (D1032 from an interface of the file, D1170 from the package
  // interface of another package) and marks a member whose clauses it could not read.
  if isImpl and not chosen[0].inheritsKnown {
    return fallbackOf(unit, label, "an impl method of an interface whose contracts are not known")
  }
  var wantParams = astParams
  if foreignTarget {
    val recv = match jvmTyOf(env, chosen[0].params[0].local.ty) {
      case Some(t) -> t
      case None -> return fallbackOf(unit, label, "a receiver of type " + showTy(env, chosen[0].params[0].local.ty))
    }
    val withRecv: List[JvmType] = newList()
    withRecv.add(recv)
    for t in astParams {
      withRecv.add(t)
    }
    wantParams = withRecv
  }
  match lowerTirFunctionWith(env, chosen[0], astName, not foreignTarget, wantParams, Some(value = astRet), prot, externImpl) {
    case Err(fb) -> fallbackOf(unit, label, fb.reason)
    case Ok(lf) -> {
      if buildDescriptor(lf.params, lf.ret) != buildDescriptor(wantParams, astRet) {
        return fallbackOf(unit, label, descriptorDiffers(lf.params, lf.ret, wantParams, astRet))
      }
      unit.census.lowered.add(label)
      Some(value = lf)
    }
  }
}

// ── Record type instances (D1525, D1540) ─────────────────────────────────────────────────────────────────────────────────────────
//
// A generic record at a layout-divergent argument (`Box[UInt]`) is a class of its own on the JVM, so an interface call, a direct call and a
// string interpolation of one value agree.  The class and the static methods of its `impl` members belong to the package that declares the
// generic (the instance's home); every unit calls them by names that depend on the instance's key alone.
/// The UTF-8 bytes of the Unicode scalar value `cp`.
func utf8BytesOf(cp: in Int): List[Int] {
  val res: List[Int] = newList()
  if cp < 128 {
    res.add(cp)
  } else if cp < 2048 {
    res.add(192 + cp / 64)
    res.add(128 + cp % 64)
  } else if cp < 65536 {
    res.add(224 + cp / 4096)
    res.add(128 + (cp / 64) % 64)
    res.add(128 + cp % 64)
  } else {
    res.add(240 + cp / 262144)
    res.add(128 + (cp / 4096) % 64)
    res.add(128 + (cp / 64) % 64)
    res.add(128 + cp % 64)
  }
  res
}

/// FNV-1a, 32 bits (offset basis 2166136261, prime 16777619), over the UTF-8 bytes of `s`, as eight lower-case hexadecimal digits.  The one
/// hash of the names of record type instances and their members, so a build names them the same on every machine and run (D1540).
pub func fnv1a32Hex(s: in String): String {
  var h: Long = 2166136261i64
  val cps = Str.codePoints(s)
  var i = 0
  while i < cps.length {
    for b in utf8BytesOf(cps[i]) {
      h = ((h.xor(b.toLong())) * 16777619i64) % 4294967296i64
    }
    i = i + 1
  }
  var res = ""
  var k = 0
  while k < 8 {
    val d = (h % 16i64).toInt()
    res = Str.substring("0123456789abcdef", d, 1) + res
    h = h / 16i64
    k = k + 1
  }
  res
}

/// `s` with every character outside `[A-Za-z0-9]` written `_`: a spelling that is legal in a JVM class or method name.
func mangleJvmName(s: in String): String {
  var res = ""
  var i = 0
  while i < s.length {
    res = res + (if isAlnumChar(s[i]) { Str.substring(s, i, 1) } else { "_" })
    i = i + 1
  }
  res
}

/// The JVM class of the record type instance `key` (`App::Box[uint]`) held by the package `home` (class path `homePath`):
/// `<home path>/<type with its arguments, mangled>$$<FNV-1a of the whole key>`.  The package that declares the generic is kept in the name
/// when it is not `home`.  The mangling alone is not injective (`Box[a.b]` and `Box[a_b]`), so the hash of the key is part of the name.
pub func typeInstClassName(homePath: in String, key: in String, home: in String): String {
  val hash = fnv1a32Hex(key)
  match Str.indexOf(key, "::") {
    case None -> homePath + "/" + mangleJvmName(key) + "$$" + hash
    case Some(sep) -> {
      val origin = Str.substring(key, 0, sep)
      val rest = Str.substring(key, sep + 2)
      if origin == home {
        homePath + "/" + mangleJvmName(rest) + "$$" + hash
      } else {
        homePath + "/" + mangleJvmName(origin) + "_" + mangleJvmName(rest) + "$$" + hash
      }
    }
  }
}

/// The name of the static method of the member `key` of an `impl` block of a record type instance: `__tirm_<key, mangled and cut>$<FNV-1a of
/// the whole key>`.
pub func typeInstMemberName(key: in String): String {
  val tail = match Str.indexOf(key, "::") { case Some(sep) -> Str.substring(key, sep + 2); case None -> key }
  var m = mangleJvmName(tail)
  if m.length > 60 {
    m = Str.substring(m, 0, 60)
  }
  "__tirm_" + m + "$" + fnv1a32Hex(key)
}

/// How a member of an `impl` block of a record type instance is called: a static method of the class of the package that holds the instance.
func typeInstMemberCallee(c: in LCtx, sym: in SymbolId): Option[TirCallee] {
  val tid = match mapGet(c.env.instMembers, sym.id) { case Some(t) -> t; case None -> return None }
  val home = match mapGet(c.env.typeInstHome, tid) { case Some(h) -> h; case None -> return None }
  match keyOfSym(c.env, sym) {
    case Some(k) -> sigCallee(c, sym, dottedToPath(home), typeInstMemberName(k))
    case None -> None
  }
}

/// What a unit emits for the record type instances it holds: the static methods of their members and their classes.  `keyEq`: a class compares
/// by its fields, so the runtime helpers of structural equality are needed.
pub record TirTypeInstOut {
  funcs: List[LFunc]
  classes: List[LRecord]
  keyEq: Bool
  /// The union type instances, each as the sealed interface with its case classes (D1547).
  unions: List[LSealedUnion] = newList()
}

func loadInsnOfJvm(t: in JvmType, slot: in Int): LInsn {
  match t {
    case JLong -> LLload(slot = slot)
    case JDouble -> LDload(slot = slot)
    case JFloat -> LFload(slot = slot)
    case JRef(_) -> LAload(slot = slot)
    case JArray(_) -> LAload(slot = slot)
    case _ -> LIload(slot = slot)
  }
}

func returnInsnOfJvm(t: in JvmType): LInsn {
  match t {
    case JVoid -> LReturn
    case JLong -> LLreturn
    case JDouble -> LDreturn
    case JFloat -> LFreturn
    case JRef(_) -> LAreturn
    case JArray(_) -> LAreturn
    case _ -> LIreturn
  }
}

/// Narrows the value of the slot's type `from` on the stack to the member's type `to`: nothing when they are one, else from `Object` an
/// unboxing or a `checkcast`.  False when the bridge cannot do it.
func narrowFromSlot(insns: in List[LInsn], from: in JvmType, to: in JvmType): Bool {
  if typeDescriptor(from) == typeDescriptor(to) {
    return true
  }
  if not isObjectJvm(from) {
    return false
  }
  match unboxOf(to) {
    case Some(u) -> {
      val (boxCls, unbox) = u
      insns.add(LCheckcast(className = boxCls))
      insns.add(unbox)
      true
    }
    case None -> match to { case JRef(cls) -> { insns.add(LCheckcast(className = cls)); true }; case _ -> false }
  }
}

/// Widens the member's result of type `from` to the slot's type `to`: nothing when they are one, else a boxed primitive (a `Unit` is the
/// `null` of an `Object` slot, D271) or the reference itself.  False when the bridge cannot do it.
func widenToSlot(insns: in List[LInsn], from: in JvmType, to: in JvmType): Bool {
  if typeDescriptor(from) == typeDescriptor(to) {
    return true
  }
  if not isObjectJvm(to) {
    return false
  }
  match from {
    case JVoid -> {
      insns.add(LAconstNull)
      true
    }
    case JRef(_) -> true
    case JArray(_) -> true
    case _ -> match boxOf(from) { case Some(b) -> { insns.add(b); true }; case None -> false }
  }
}

func slotWidthJvm(t: in JvmType): Int {
  match t {
    case JLong -> 2
    case JDouble -> 2
    case _ -> 1
  }
}

/// The classes of the record type instances homed in `unit` and the static methods of the members of their `impl` blocks, lowered from the
/// typed IR: each class has the instance's fields, the structural `equals` and `hashCode` of a record of immutable fields, and a method of
/// the interface slot's name for each member of an `impl` of a non-generic interface, which calls the member's static method.  What cannot be
/// emitted is counted in the unit's census, so a build that needs it is refused.
pub func tirTypeInstances(
  unit: in TirUnitInput, env: in TirLowerEnv, unsafeFieldLockNames: in Map[String, Bool]
): TirTypeInstOut {
  val funcs: List[LFunc] = newList()
  val classes: List[LRecord] = newList()
  val unions: List[LSealedUnion] = newList()
  var keyEq = false
  val byId: Map[Int, TFnDecl] = newMap()
  for f in unit.pkg.funcs {
    byId.add(f.sym.id, f)
  }
  val claimed: Map[String, String] = newMap()
  val ownerPath = dottedToPath(env.pkg)
  for ti in unit.typeInsts {
    if ti.home != unit.pkg.name {
      continue
    }
    val isUnion = ti.cases.count > 0
    val cls = match mapGet(if isUnion { env.typeInstUnion } else { env.typeInstClass }, ti.tsym.sym.id) {
      case Some(k) -> k
      case None -> continue
    }
    val noFields: List[TirField] = newList()
    val layout = if isUnion {
      noFields
    } else {
      match env.lookups.layout(cls) {
        case Some(l) -> l
        case None -> continue
      }
    }
    val fields: List[LField] = newList()
    var anyMutable = false
    var fi = 0
    while fi < layout.count {
      val mutable = ti.tsym.fields[fi].mutable
      if mutable {
        anyMutable = true
      }
      val skipLock = mutable or unsafeFieldLockNames.containsKey(layout[fi].name)
      fields.add(LField(flags = if skipLock { 0x0001 } else { 0x0011 }, name = layout[fi].name, fieldType = layout[fi].ty))
      fi = fi + 1
    }
    val ifaces: List[String] = newList()
    val bridges: List[LFunc] = newList()
    for im in unit.pkg.impls {
      val targets = match im.target {
        case TNamed(ts, targs) -> ts.id == ti.tsym.sym.id and targs.count == 0
        case _ -> false
      }
      if not targets {
        continue
      }
      var bridgeable = true
      val ifaceCls = match ifaceClassOf(env, im.iface) {
        case Some(k) -> k
        case None -> {
          bridgeable = false
          unit.census.fallbacks.add(
            "an impl of the type instance " + ti.key + ": the interface has no class the code generator knows"
          )
          ""
        }
      }
      val planned: List[LFunc] = newList()
      for mid in im.members {
        val f = match mapGet(byId, mid.id) {
          case Some(x) -> x
          case None -> {
            bridgeable = false
            unit.census.fallbacks.add(
              "a member of an impl of the type instance " + ti.key + " that the typed IR does not declare"
            )
            continue
          }
        }
        val key = match keyOfSym(env, mid) { case Some(k) -> k; case None -> { bridgeable = false; continue } }
        val jn = typeInstMemberName(key)
        match mapGet(claimed, jn) {
          case Some(other) -> if other != key {
            bridgeable = false
            unit.census.fallbacks.add(key + ": the method name " + jn + " is also that of " + other)
            continue
          }
          case None -> claimed.add(jn, key)
        }
        match lowerTirFunction(env, f, jn) {
          case Err(fb) -> {
            bridgeable = false
            unit.census.fallbacks.add(key + ": " + fb.reason)
          }
          case Ok(lf) -> {
            unit.census.lowered.add(key)
            funcs.add(lf)
            match tirMethodKey(key) {
              case None -> {
                bridgeable = false
              }
              case Some(mn) -> {
                val rest: List[JvmType] = newList()
                var pi = 1
                while pi < lf.params.count {
                  rest.add(lf.params[pi])
                  pi = pi + 1
                }
                // A generic interface (D1557) is one erased JVM interface: the bridge takes the slot's own parameter types, narrows each
                // to the member's, and boxes the result.  A non-generic interface's slot must have the member's signature.
                var slotParams = rest
                var slotRet = lf.ret
                var slotOk = true
                match env.lookups.method(ifaceCls + "#" + mn.name) {
                  case Some(cl) -> if im.ifaceArgs.count > 0 {
                    slotParams = cl.params
                    slotRet = cl.ret
                  } else if buildDescriptor(cl.params, cl.ret) != buildDescriptor(rest, lf.ret) {
                    slotOk = false
                    unit.census.fallbacks.add(key + ": the member's signature is not that of the interface slot " + mn.name)
                  }
                  case None -> if im.ifaceArgs.count > 0 {
                    slotOk = false
                    unit.census.fallbacks.add(key + ": the generic interface has no slot " + mn.name + " the code generator knows")
                  }
                }
                if slotOk and slotParams.count != rest.count {
                  slotOk = false
                  unit.census.fallbacks.add(key + ": the member's parameters are not those of the interface slot " + mn.name)
                }
                if slotOk {
                  val insns: List[LInsn] = newList()
                  insns.add(LAload(slot = 0))
                  var slot = 1
                  var width = 1
                  var pj = 0
                  while pj < rest.count {
                    insns.add(loadInsnOfJvm(slotParams[pj], slot))
                    slot = slot + slotWidthJvm(slotParams[pj])
                    width = width + slotWidthJvm(rest[pj])
                    if not narrowFromSlot(insns, slotParams[pj], rest[pj]) {
                      slotOk = false
                      unit.census.fallbacks.add(key + ": a parameter the bridge cannot narrow from the slot of " + mn.name)
                    }
                    pj = pj + 1
                  }
                  insns.add(LInvokestatic(owner = ownerPath, name = jn, params = lf.params, ret = lf.ret))
                  if not widenToSlot(insns, lf.ret, slotRet) {
                    slotOk = false
                    unit.census.fallbacks.add(key + ": a result the bridge cannot widen to the slot of " + mn.name)
                  }
                  insns.add(returnInsnOfJvm(slotRet))
                  if slotOk {
                    planned.add(
                      LFunc(
                        flags = 0x0001,
                        name = mn.name,
                        params = slotParams,
                        ret = slotRet,
                        insns = insns,
                        maxStack = width + 2,
                        maxLocals = slot
                      )
                    )
                  } else {
                    bridgeable = false
                  }
                } else {
                  bridgeable = false
                }
              }
            }
          }
        }
      }
      if bridgeable {
        ifaces.add(ifaceCls)
        for b in planned {
          bridges.add(b)
        }
      }
    }
    if isUnion {
      // The sealed interface holds the impl bridges as default methods every case inherits; each case is a final class with its fields,
      // the structural `equals` and `hashCode` and `$tag` (`lowerSealedUnion`).
      val ucases: List[LSealedCase] = newList()
      for cs in ti.cases {
        val ccls = match mapGet(env.typeInstCase, cs.id) { case Some(k) -> k; case None -> continue }
        val cl = match env.lookups.layout(ccls) { case Some(l) -> l; case None -> continue }
        val cn = match instCaseNameOf(env.keyOf(cs.id)) { case Some(n) -> n; case None -> continue }
        val cfields: List[LField] = newList()
        for f in cl {
          cfields.add(LField(flags = 0x0001, name = f.name, fieldType = f.ty))
        }
        ucases.add(LSealedCase(caseName = cn, fields = cfields))
      }
      if ucases.count != ti.cases.count {
        unit.census.fallbacks.add("the union type instance " + ti.key + " has a case the code generator could not lay out")
      }
      unions.add(LSealedUnion(baseName = cls, cases = ucases, implementsIfaces = ifaces, implMethods = bridges))
      keyEq = true
    } else {
      if not anyMutable and not ti.tsym.identityEq {
        bridges.add(buildDeriveEqualsFunc(cls, fields))
        bridges.add(buildDeriveHashCodeFunc(cls, fields))
        keyEq = true
      }
      classes.add(LRecord(className = cls, fields = fields, methods = bridges, implementsIfaces = ifaces))
    }
  }
  TirTypeInstOut(funcs = funcs, classes = classes, keyEq = keyEq, unions = unions)
}
