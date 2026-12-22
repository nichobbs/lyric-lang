//! mono_types.l - Lyric.Tir.Mono: the context of the TIR monomorphiser and its type
//! rules (docs/70 §7.2, §7.3, D500).
//!
//! The pass maps a bundle of TIR packages to a bundle with nothing generic left: every
//! generic function, method, record, protected type and union reached from a non-generic
//! body is replaced by an instance, an ordinary declaration under its own `SymbolId`
//! whose DefPath key is the generic's key with the type arguments in brackets
//! (`Std.Core::Option[Int]`, `Std.Core::Option[Int]::Some`, `App::map[Int,String](P1,P2)`).
//! Instances of every package live in one synthetic package, `Lyric.Mono.Instances`.
//! There is no inference: the arguments are on the call and construction nodes.
package Lyric.Tir.Mono

import Std.Core
import Std.Collections
import Std.String as Str
import Std.Math as Math
import Lyric.Lexer
import Lyric.Symbols
import Lyric.Tir
import Lyric.Tir.Build

/// The name of the synthetic package that holds every instance.
pub func instancesPackageName(): String {
  "Lyric.Mono.Instances"
}

/// A problem the pass met.  `code` is stable: `M0010` polymorphic recursion (an instance
/// would need an unbounded chain of ever larger type arguments), `I0003` is not used here
/// (the verifier reports it), `I0007` an instantiation the bundle cannot make.
pub record MonoDiag {
  code: String
  message: String
  sym: Option[SymbolId]
  /// The expression being rewritten when the pass met the problem: the call that asked for an instance.
  span: Option[Span] = None
}

/// One instantiation: the generic's symbol, the concrete arguments, the instance's symbol.
pub record InstanceInfo {
  origin: SymbolId
  args: List[Ty]
  inst: SymbolId
  /// The generic type whose parameters the instance's arguments name (docs/70 phase 4c part 24, D1425): the instance is a member of
  /// that type's class, a call of a free generic made inside a member of `Box[T]` at `T` (`ident[param(Box,0)]`).  `None` for
  /// every other instance.
  ownerOf: Option[SymbolId] = None
  /// The number of type parameters of `ownerOf`'s type.
  ownerArity: Int = 0
}

/// One row of the table of impl methods that have type parameters of their own (D901): the call `x.m[T1..Tn](..)`
/// through the interface instance `iface` names the method `method` at the closed arguments `typeArgs`, and `fn` is
/// the member of the impl for `target` that implements it, instantiated at the impl's arguments and then `typeArgs`.
/// There is one row for every impl of `iface`, for every `(method, typeArgs)` the program calls through any value of
/// the interface, so a vtable of a constructed target can fill each slot; `key` is the canonical text of `typeArgs`.
pub record ImplMethodInst {
  iface: SymbolId
  method: SymbolId
  typeArgs: List[Ty]
  key: String
  target: Ty
  fn: SymbolId
}

/// A call through an interface method at closed type arguments, as the pass met it.
record IfaceCallInfo {
  iface: SymbolId
  method: SymbolId
  typeArgs: List[Ty]
  key: String
}

/// An impl block as the pass produced it: the block, the arguments it was instantiated at (none for a block with no
/// parameters), the interface instance it implements and its target.
record ImplInstInfo {
  decl: TImplDecl
  args: List[Ty]
  iface: SymbolId
  target: Ty
}

/// The output bundle.  `pkgs` holds the input packages without their generic declarations and with
/// every generic use replaced by its instance, then the instances package last.  `instances` is the
/// table `(generic, arguments) -> instance`; `unresolved` counts, per kind, the generic uses left
/// as they were because their declaration is not in the bundle (a function whose body did not
/// build, a generic interface, a generic distinct type).
pub record MonoResult {
  pkgs: List[PackageBuild]
  instances: List[InstanceInfo]
  diags: List[MonoDiag]
  unresolved: Map[String, Int]
  /// The impl methods with type parameters of their own, instantiated for each call through the interface (D901).
  implMethodInsts: List[ImplMethodInst] = newList()
  /// The functions of `pkgs` (by symbol id) that call a generic function whose declaration is not in
  /// the bundle: its signature stays generic, so the verifier cannot accept the rewritten call.
  tainted: Map[Int, Bool]
  /// The builtin `toString` calls an instance body holds at a structured type its generic body names by a parameter
  /// (D1093): the type and its key, in the order met.  The pipeline writes each one's renderer and runs the pass again
  /// with `showFns`.
  showRequests: List[ShowRequest] = newList()
  /// The package whose function first called each generic that came from a carried body, by the generic's symbol id: the
  /// package its instances live in (docs/70 §9.4), the consumer's, as no package of the bundle declares the generic.
  carriedHome: Map[Int, String] = newMap()
  /// The layout-sensitive generic types of the bundle (D1525, `ensureLayoutTypes`), in the order the fixpoint found them; empty when the layout policy is
  /// off.  A package's interface marks each of its own with `layoutSensitive` (D1544).
  layoutTypes: List[SymbolId] = newList()
  /// Where each type instance was first asked for, by instance key (`Lib::Box[uint]`); an instance reached outside an expression has none.
  typeSpans: Map[String, Span] = newMap()
}

/// A builtin `toString` of a value whose type, in an instance, is `ty`: its `tyKey` is the name a renderer is found by.
pub record ShowRequest {
  key: String
  ty: Ty
}

record Pending {
  origin: TFnDecl
  args: List[Ty]
  inst: SymbolId
}

record MCtx {
  interner: DefPathInterner
  decls: Map[Int, TFnDecl]
  entries: Map[Int, TSymEntry]
  cases: Map[Int, List[SymbolId]]
  caseParent: Map[Int, SymbolId]
  insts: Map[String, SymbolId]
  instList: List[InstanceInfo]
  outSyms: List[TSymEntry]
  outFns: List[TFnDecl]
  outNames: Map[Int, String]
  outCases: Map[Int, List[SymbolId]]
  work: List[Pending]
  diags: List[MonoDiag]
  /// The span of the expression `mExpr` is rewriting (empty or one entry), the position of a diagnostic.
  curSpan: List[Span] = newList()
  /// The expression that first asked for each type instance, by instance key: where a diagnostic about the instance points (T0243).
  typeSpans: Map[String, Span] = newMap()
  unresolved: Map[String, Int]
  nextNode: List[Int]
  /// The symbol of the function being rewritten, in slot 0.
  cur: List[Int]
  /// Output functions that call a generic function the bundle has no declaration of.
  tainted: Map[Int, Bool]
  /// Every `impl` block of the input (D860), generic or not.
  implDecls: List[TImplDecl] = newList()
  /// The impl blocks the pass produced: each instance of a generic impl, in the instances package.
  outImpls: List[TImplDecl] = newList()
  /// The generic impls already instantiated at an argument list, by `implKey`.
  implDone: Map[String, Bool] = newMap()
  /// How many entries of `instList` each generic impl (by symbol id) has been matched against: instances are only
  /// appended and a match depends on an instance's arguments alone, so a later pass resumes from here.
  implCursor: Map[Int, Int] = newMap()
  /// The methods of each interface by its symbol id.
  ifaceMethods: Map[Int, List[SymbolId]] = newMap()
  /// The structural `__eq` of each non-generic record of the input, by the record's symbol id (D888).
  eqFns: Map[Int, TFnDecl] = newMap()
  /// The built defaults of each non-generic record's fields (D902), by the record's symbol id.
  fieldDefaults: Map[Int, Map[String, TExpr]] = newMap()
  /// The `__eq` functions already added to the output, by their own symbol id.
  eqUsed: Map[Int, Bool] = newMap()
  /// Whether the body being rewritten is an instance of a record's `__lyric_eq_` function: an `IoEq` it holds at a type
  /// parameter is a leaf of the record's `==`, which states the `NaN` rule of D172 once the parameter is a `Float`/`Double`.
  inEqFn: List[Bool] = newList()
  /// The next local id for a local the pass writes, in slot 0 (above every id another pass hands out).
  nextLocal: List[Int] = newList()
  /// The number of each application of a generic record's equality template met under the functions-only policies, by its key.
  eqApplied: Map[String, Int] = newMap()
  /// The calls through an interface method at closed type arguments, in the order met (D901).
  ifaceCalls: List[IfaceCallInfo] = newList()
  ifaceCallKeys: Map[String, Bool] = newMap()
  /// Every impl block of the output, in the order made, with the arguments it stands at.
  implInsts: List[ImplInstInfo] = newList()
  /// The `(call, impl)` pairs already instantiated.
  implMethodDone: Map[String, Bool] = newMap()
  outImplMethods: List[ImplMethodInst] = newList()
  /// How many entries of `work` have been produced, in slot 0.
  workDone: List[Int] = newList()
  /// The span of the call that first demanded each instance, by the instance's symbol id (M0007 names it).
  demandSpans: Map[Int, Span] = newMap()
  /// `MonoFunctionsOnly` (D947): generic functions are instantiated, generic types, their members and the impls and
  /// interfaces over them stay as declared with their applications intact.
  functionsOnly: Bool = false
  /// Under `functionsOnly`, a call of a member with type parameters of its own, at closed owner and own arguments, gets a
  /// monomorphised instance (D1320): a closed generic such as `Box[U]` is its own class on MSIL, so the member's erased body
  /// cannot serve it.  The member itself stays for the interface dispatch that needs an erased one.
  var ownParamInstances: Bool = false
  /// Under the JVM's policy (`functionsOnly` without `ownParamInstances`), the zero value of a small `array[N, T]` of records or
  /// distinct types is written as a list of `N` ordinary zero expressions (D1338): the JVM holds such an array as a list
  /// and has no element zero of its own.  MSIL and native lower the zero value as it is.
  var expandArrayZeros: Bool = false
  /// Under the JVM's policy, a call of a free generic function from a member of a generic type (one erased member whose `T` is the
  /// owner's parameter) has an instance at those parameters, `ident[param(Box,0)]`: the JVM erases a `TParam` to `Object`, so the instance
  /// is the erased copy the member's body calls (D1360).  Off for MSIL and native, which have no erased member bodies to call from.
  var erasedArgInstances: Bool = false
  /// Under the functions-only policies, a generic record or union that is layout-sensitive (`layoutSensitiveType`, D1525) is a type of
  /// its own at an application whose argument has a layout its runtime carrier does not tell (`UInt`, `ULong`, `Char`, `Byte`):
  /// `Box[UInt]` is an instance, with its own members and impls, so a member reached through an interface finds the one for its
  /// own arguments.  Every other generic application keeps the one erased or reified type.
  var layoutInstances: Bool = false
  /// Whether a layout-sensitive generic union is a type of its own too; a backend that emits no instance union leaves it false and the
  /// union stays one erased type.
  var layoutUnions: Bool = false
  /// The layout-sensitive generic types by symbol id, and whether the set is computed (slot 0).
  layoutTypes: Map[Int, Bool] = newMap()
  /// The DefPath keys of generic types a restored package's interface marks layout-sensitive (D1544): their members' bodies are not in the
  /// bundle for the fixpoint to read, so the producer's verdict stands (D1553).
  restoredSensitive: Map[String, Bool] = newMap()
  layoutTypesDone: List[Bool] = [false]
  /// The generic type each member declaration belongs to, by the member's symbol id (`memberOwnerType`), and whether it is computed.
  memberOwners: Map[Int, SymbolId] = newMap()
  memberOwnersDone: List[Bool] = [false]
  /// The `impl` block each of its members belongs to, by the member's symbol id.
  memberImpls: Map[Int, TImplDecl] = newMap()
  /// The scan of each function's body (`scanBody`) and whether its erased body needs a parameter's layout (`needsLayout`), by symbol id.
  bodyScans: Map[Int, BodyScan] = newMap()
  layoutNeeds: Map[Int, Bool] = newMap()
  layoutBusy: Map[Int, Bool] = newMap()
  /// The owner instances (D1425): the owner's symbol and arity of each instance of a free generic made at the parameters of the
  /// generic type its caller belongs to, by the instance's symbol id.  Under MSIL's policy (`ownParamInstances`) such a call has an
  /// instance that is a static method of the owner's class, where `TParam(Box, 0)` is the class's `!0`.
  ownerInstOf: Map[Int, SymbolId] = newMap()
  ownerInstArity: Map[Int, Int] = newMap()
  /// The elements the zero values being expanded may still write (D1359): one budget for a whole zero value, however many arrays and
  /// records it passes through.
  zeroBudget: List[Int] = [0]
  /// The renderer of each structured type a builtin `toString` is asked for in an instance, by `tyKey` (D1093): the
  /// pipeline's input to the pass.
  showFns: Map[String, SymbolId] = newMap()
  showSeen: Map[String, Bool] = newMap()
  showRequests: List[ShowRequest] = newList()
  /// The provider of a generic function's carried body (docs/70 §9.4): asked for a generic callee the bundle has no
  /// declaration of, it answers with the body its package's interface carries.  At most one.
  carried: List[(SymbolId, String) -> Option[CarriedBody]] = newList()
  /// The generics the provider has no body for, by symbol id: it is asked once.
  carriedMissing: Map[Int, Bool] = newMap()
  /// The package of each function of the bundle, by symbol id.
  fnPkg: Map[Int, String] = newMap()
  /// The package of the first caller of each generic taken from a carried body, by the generic's symbol id.
  carriedHome: Map[Int, String] = newMap()
  /// The declarations the carried bodies name that no package of the bundle declares, in the order met (D1237): the output holds
  /// the non-generic ones, so the verifier and a backend find the callee a carried body calls.
  carriedEntries: List[TSymEntry] = newList()
  /// The functions a carried body asks the consumer to add (the construction checkers its boundary calls, D1238), in the order met,
  /// and which are already in the list; each is emitted once, in the package of the first generic that needed it.
  carriedFns: List[TFnDecl] = newList()
  /// The declaration whose type parameters a generic function is written over, by the function's symbol id, where that is not
  /// the function itself (a carried generic type's construction checker, D1239).
  paramOwner: Map[Int, SymbolId] = newMap()
  carriedFnSeen: Map[Int, Bool] = newMap()
}

/// What a body is read under: the declaration whose parameters are replaced (`owner`) by `args`.
/// `fresh` renumbers every node, as an instance body needs (node ids are unique within a package).
record Subst {
  owner: SymbolId
  args: List[Ty]
  fresh: Bool
}

/// The declaration whose `TParam`s an instance of `d` replaces.
func substOwnerOf(c: in MCtx, d: in TFnDecl): SymbolId {
  match mapGet(c.paramOwner, d.sym.id) {
    case Some(o) -> o
    case None -> d.sym
  }
}

/// The first node id of an instance body: above every id `renumberNodeIds` and the builder hand out.
func firstInstanceNodeId(): Int {
  500000000
}

/// The first id of a local the pass writes (the builder's and the other passes' ranges lie below or apart from it).
func firstMonoLocalId(): Int {
  1800000000
}

func noSubst(): Subst {
  Subst(owner = SymbolId(id = 0), args = newList(), fresh = false)
}

/// The start of the key of the instance that ran away, which shows the shape the type arguments grew into.
func runawayShape(key: in String): String {
  if key.length > 100 {
    key.substring(0, 100) + "..."
  } else {
    key
  }
}

func addDiag(c: in MCtx, code: in String, message: in String, sym: in Option[SymbolId]): Unit {
  val at: Option[Span] = if c.curSpan.count > 0 { Some(value = c.curSpan[0]) } else { None }
  c.diags.add(MonoDiag(code = code, message = message, sym = sym, span = at))
}

func addDiagAt(c: in MCtx, code: in String, message: in String, sym: in Option[SymbolId], span: in Span): Unit {
  c.diags.add(MonoDiag(code = code, message = message, sym = sym, span = Some(value = span)))
}

func noteUnresolved(c: in MCtx, kind: in String): Unit {
  val had = match mapGet(c.unresolved, kind) { case Some(n) -> n; case None -> 0 }
  if c.unresolved.containsKey(kind) {
    c.unresolved.remove(kind)
  }
  c.unresolved.add(kind, had + 1)
}

func freshNode(c: in MCtx): NodeId {
  val n = c.nextNode[0]
  c.nextNode[0] = n + 1
  NodeId(id = n)
}

func nid(c: in MCtx, s: in Subst, id: in NodeId): NodeId {
  if s.fresh {
    freshNode(c)
  } else {
    id
  }
}

func symKey(c: in MCtx, sym: in SymbolId): String {
  match defPathKeyOf(c.interner, sym) {
    case Some(k) -> k
    case None -> "#" + toString(sym.id)
  }
}

/// Whether `d` is a member of a type or an `impl` (`Pkg::Type::name(..)`, `Pkg::Type::$impl(Iface)::name(..)`) and not a function of
/// its package (`Pkg::name(..)`): the DefPath key has a `::` between the package's and the head's end, where a type argument's
/// `::` sits inside `[...]` and a parameter's inside `(...)`.
func isMemberFn(c: in MCtx, d: in TFnDecl): Bool {
  val key = symKey(c, d.sym)
  match Str.indexOf(key, "::") {
    case None -> false
    case Some(sep) -> {
      val rest = Str.substring(key, sep + 2)
      var headEnd = rest.length
      match Str.indexOf(rest, "[") {
        case Some(b) -> if b < headEnd { headEnd = b }
        case None -> ()
      }
      match Str.indexOf(rest, "(") {
        case Some(p) -> if p < headEnd { headEnd = p }
        case None -> ()
      }
      Str.contains(Str.substring(rest, 0, headEnd), "::")
    }
  }
}

/// The last `::` segment of a DefPath key: a case's own name.
func lastSegment(key: in String): String {
  var start = 0
  var i = 0
  while i + 1 < key.length {
    if key.substring(i, 2) == "::" {
      start = i + 2
    }
    i = i + 1
  }
  key.substring(start, key.length - start)
}

func joinStrings(xs: in List[String], sep: in String): String {
  var s = ""
  var i = 0
  while i < xs.count {
    if i > 0 {
      s = s + sep
    }
    s = s + xs[i]
    i = i + 1
  }
  s
}

/// The canonical, name-based spelling of a closed type: the same in every package and every
/// compilation, so an instance key is stable (docs/70 §4.2).
func tyKey(c: in MCtx, t: in Ty): String {
  match t {
    case TPrim(k) -> primKindName(k)
    case TTuple(xs) -> "(" + tyKeys(c, xs) + ")"
    case TNullable(i) -> tyKey(c, i) + "?"
    case TFunc(ps, r, asy) -> {
      val parts: List[String] = newList()
      for p in ps {
        parts.add(modeName(p.mode) + " " + tyKey(c, p.ty))
      };
      (if asy { "async " } else { "" }) + "func(" + joinStrings(parts, ",") + "):" + tyKey(c, r)
    }
    case TArray(len, e) -> match len {
      case ALKnown(n) -> "array[" + toString(n) + "," + tyKey(c, e) + "]"
      case ALParam(o, i) -> "array[param" + toString(i) + "," + tyKey(c, e) + "]"
      case ALUnsized -> "array[_," + tyKey(c, e) + "]"
    }
    case TSlice(e) -> "slice[" + tyKey(c, e) + "]"
    case TNamed(s, args) -> if args.count == 0 { symKey(c, s) } else { symKey(c, s) + "[" + tyKeys(c, args) + "]" }
    case TParam(o, i) -> "param(" + symKey(c, o) + "," + toString(i) + ")"
    case TRefined(u, lo, hi, inc, lf, hf) -> tyKey(c, u) + " range " +
      (
        match lf {
          case Some(v) -> "bits:" + toString(Math.doubleToBits(v))
          case None -> match lo {
            case Some(v) -> toString(v)
            case None -> "MIN"
          }
        }
      ) +
      (if inc { "..=" } else { ".." }) +
      (
        match hf {
          case Some(v) -> "bits:" + toString(Math.doubleToBits(v))
          case None -> match hi {
            case Some(v) -> toString(v)
            case None -> "MAX"
          }
        }
      )
    case TLen(n) -> toString(n)
    case TNever -> "Never"
    case TException -> "Exception"
    case TExtern(h) -> if h.args.count == 0 {
      "extern " + h.name
    } else {
      "extern " + h.name + "[" + tyKeys(c, h.args) + "]"
    }
  }
}

func tyKeys(c: in MCtx, xs: in List[Ty]): String {
  val parts: List[String] = newList()
  for x in xs {
    parts.add(tyKey(c, x))
  }
  joinStrings(parts, ",")
}

/// Whether `t` mentions a generic parameter: an instance is never made from such arguments.
func hasParam(t: in Ty): Bool {
  match t {
    case TPrim(_) -> false
    case TTuple(xs) -> anyParam(xs)
    case TNullable(i) -> hasParam(i)
    case TFunc(ps, r, _) -> {
      var found = hasParam(r)
      for p in ps {
        if hasParam(p.ty) {
          found = true
        }
      }
      found
    }
    case TArray(len, e) -> (match len { case ALParam(_, _) -> true; case _ -> false }) or hasParam(e)
    case TSlice(e) -> hasParam(e)
    case TNamed(_, args) -> anyParam(args)
    case TParam(_, _) -> true
    case TRefined(u, _, _, _, _, _) -> hasParam(u)
    case TLen(_) -> false
    case TNever -> false
    case TException -> false
    case TExtern(h) -> anyParam(h.args)
  }
}

func anyParam(xs: in List[Ty]): Bool {
  for x in xs {
    if hasParam(x) {
      return true
    }
  }
  false
}

func sLen(s: in Subst, len: in ArrayLen): ArrayLen {
  match len {
    case ALParam(o, i) -> if symbolIdEq(o, s.owner) and i >= 0 and i < s.args.count {
      match s.args[i] {
        case TLen(n) -> ALKnown(n = n)
        case _ -> len
      }
    } else {
      len
    }
    case _ -> len
  }
}

func sParams(s: in Subst, ps: in List[TParamTy]): List[TParamTy] {
  val res: List[TParamTy] = newList()
  for p in ps {
    res.add(TParamTy(mode = p.mode, ty = sTy(s, p.ty)))
  }
  res
}

func sTys(s: in Subst, xs: in List[Ty]): List[Ty] {
  val res: List[Ty] = newList()
  for x in xs {
    res.add(sTy(s, x))
  }
  res
}

/// `t` with the parameters of `s.owner` replaced by `s.args` and a value-generic array length by its
/// known length.  A generic application keeps its arguments: `iTy` turns it into an instance.
func sTy(s: in Subst, t: in Ty): Ty {
  match t {
    case TPrim(_) -> t
    case TTuple(xs) -> TTuple(elems = sTys(s, xs))
    case TNullable(i) -> TNullable(inner = sTy(s, i))
    case TFunc(ps, r, asy) -> TFunc(params = sParams(s, ps), ret = sTy(s, r), isAsync = asy)
    case TArray(len, e) -> TArray(len = sLen(s, len), element = sTy(s, e))
    case TSlice(e) -> TSlice(element = sTy(s, e))
    case TNamed(sym, args) -> TNamed(sym = sym, args = sTys(s, args))
    case TParam(o, i) -> if symbolIdEq(o, s.owner) and i >= 0 and i < s.args.count { s.args[i] } else { t }
    case TRefined(u, lo, hi, inc, lf, hf) -> TRefined(
      underlying = sTy(s, u),
      lo = lo,
      hi = hi,
      hiInclusive = inc,
      loF = lf,
      hiF = hf
    )
    case TLen(_) -> t
    case TNever -> t
    case TException -> t
    case TExtern(h) -> TExtern(host = HostTypeRef(name = h.name, args = sTys(s, h.args)))
  }
}

func iTys(c: in MCtx, xs: in List[Ty]): List[Ty] {
  val res: List[Ty] = newList()
  for x in xs {
    res.add(iTy(c, x))
  }
  res
}

func iParams(c: in MCtx, ps: in List[TParamTy]): List[TParamTy] {
  val res: List[TParamTy] = newList()
  for p in ps {
    res.add(TParamTy(mode = p.mode, ty = iTy(c, p.ty)))
  }
  res
}

/// `t` with every generic application replaced by its instance.
func iTy(c: in MCtx, t: in Ty): Ty {
  match t {
    case TPrim(_) -> t
    case TTuple(xs) -> TTuple(elems = iTys(c, xs))
    case TNullable(i) -> TNullable(inner = iTy(c, i))
    case TFunc(ps, r, asy) -> TFunc(params = iParams(c, ps), ret = iTy(c, r), isAsync = asy)
    case TArray(len, e) -> TArray(len = len, element = iTy(c, e))
    case TSlice(e) -> TSlice(element = iTy(c, e))
    case TNamed(sym, args) -> if args.count == 0 {
      t
    } else {
      val a = iTys(c, args)
      match instType(c, sym, a) {
        case Some(inst) -> TNamed(sym = inst, args = newList())
        case None -> TNamed(sym = sym, args = a)
      }
    }
    case TParam(_, _) -> t
    case TRefined(u, lo, hi, inc, lf, hf) -> TRefined(
      underlying = iTy(c, u),
      lo = lo,
      hi = hi,
      hiInclusive = inc,
      loF = lf,
      hiF = hf
    )
    case TLen(_) -> t
    case TNever -> t
    case TException -> t
    case TExtern(h) -> TExtern(host = HostTypeRef(name = h.name, args = iTys(c, h.args)))
  }
}

/// `t` with every instance written as the generic application it stands for: the inverse of `iTy`.  A type argument of an
/// instance is already instantiated, so the types an instance stringifies are read back through this before a renderer
/// is written for them (D1093).
func uTy(c: in MCtx, t: in Ty): Ty {
  match t {
    case TPrim(_) -> t
    case TTuple(xs) -> TTuple(elems = uTys(c, xs))
    case TNullable(i) -> TNullable(inner = uTy(c, i))
    case TFunc(ps, r, asy) -> {
      val res: List[TParamTy] = newList()
      for p in ps {
        res.add(TParamTy(mode = p.mode, ty = uTy(c, p.ty)))
      }
      TFunc(params = res, ret = uTy(c, r), isAsync = asy)
    }
    case TArray(len, e) -> TArray(len = len, element = uTy(c, e))
    case TSlice(e) -> TSlice(element = uTy(c, e))
    case TNamed(sym, args) -> {
      if args.count == 0 {
        for info in c.instList {
          if symbolIdEq(info.inst, sym) {
            return TNamed(sym = info.origin, args = uTys(c, info.args))
          }
        }
        return t
      }
      TNamed(sym = sym, args = uTys(c, args))
    }
    case TParam(_, _) -> t
    case TRefined(u, lo, hi, inc, lf, hf) -> TRefined(
      underlying = uTy(c, u),
      lo = lo,
      hi = hi,
      hiInclusive = inc,
      loF = lf,
      hiF = hf
    )
    case TLen(_) -> t
    case TNever -> t
    case TException -> t
    case TExtern(h) -> TExtern(host = HostTypeRef(name = h.name, args = uTys(c, h.args)))
  }
}

func uTys(c: in MCtx, xs: in List[Ty]): List[Ty] {
  val res: List[Ty] = newList()
  for x in xs {
    res.add(uTy(c, x))
  }
  res
}

/// `t` as the pass leaves it: parameters substituted, generic applications instantiated.
func mTy(c: in MCtx, s: in Subst, t: in Ty): Ty {
  iTy(c, sTy(s, t))
}

func mTys(c: in MCtx, s: in Subst, xs: in List[Ty]): List[Ty] {
  val res: List[Ty] = newList()
  for x in xs {
    res.add(mTy(c, s, x))
  }
  res
}

/// The longest type key the pass will mint a symbol for: a longer one is polymorphic recursion,
/// whose instances would never end.
func maxKeyLength(): Int {
  1500
}

/// The instance of the generic type `sym` at the closed arguments `args`, made on first use, or
/// `None` when `sym` is not a generic declaration of the bundle (a built-in, an interface, a
/// distinct type, a type whose declaration the bundle lacks) or `args` is not closed.
func instType(c: in MCtx, sym: in SymbolId, args: in List[Ty]): Option[SymbolId] {
  if sym.id <= 0 or args.count == 0 or anyParam(args) {
    return None
  }
  if c.functionsOnly and not layoutInstanceAt(c, sym, args) {
    return None
  }
  val en = match mapGet(c.entries, sym.id) { case Some(e) -> e; case None -> return None }
  val isType = match en.kind { case TSkType -> true; case _ -> false }
  if not isType or en.typeParamCount != args.count {
    return None
  }
  val key = symKey(c, sym) + "[" + tyKeys(c, args) + "]"
  match mapGet(c.insts, key) {
    case Some(i) -> return Some(value = i)
    case None -> ()
  }
  if key.length > maxKeyLength() {
    addDiag(
      c,
      "M0010",
      "polymorphic recursion: the instances of " + symKey(c, sym) + " need ever larger type arguments (reached " +
        runawayShape(key) +
        ")",
      Some(value = sym)
    )
    return None
  }
  val inst = internDefPathKey(c.interner, key)
  c.insts.add(key, inst)
  c.outNames.add(inst.id, key)
  c.instList.add(InstanceInfo(origin = sym, args = args, inst = inst))
  if c.curSpan.count > 0 {
    c.typeSpans.add(key, c.curSpan[0])
  }
  val sub = Subst(owner = sym, args = args, fresh = false)
  match mapGet(c.cases, sym.id) {
    case Some(cs) -> {
      val instCases: List[SymbolId] = newList()
      for cs1 in cs {
        val caseKey = key + "::" + lastSegment(symKey(c, cs1))
        val ci = internDefPathKey(c.interner, caseKey)
        instCases.add(ci)
        c.outNames.add(ci.id, caseKey)
        c.caseParent.add(ci.id, inst)
        match mapGet(c.entries, cs1.id) {
          case Some(ce) -> c.outSyms.add(instCaseEntry(c, sub, ce, ci, inst))
          case None -> addDiag(
            c,
            "I0007",
            "the union " + symKey(c, sym) + " has a case with no entry: " + symKey(c, cs1),
            Some(value = cs1)
          )
        }
      }
      c.outCases.add(inst.id, instCases)
      c.outSyms.add(
        TSymEntry(
          sym = inst,
          kind = TSkType,
          typeParamCount = 0,
          sig = None,
          fields = newList(),
          ty = None,
          mutable = false
        )
      )
    }
    case None -> {
      val fs: List[TFieldSig] = newList()
      for f in en.fields {
        fs.add(TFieldSig(name = f.name, ty = mTy(c, sub, f.ty), mutable = f.mutable, dflt = f.dflt))
      }
      c.outSyms.add(
        TSymEntry(
          sym = inst,
          kind = TSkType,
          typeParamCount = 0,
          sig = None,
          fields = fs,
          ty = None,
          mutable = false,
          isRecord = en.isRecord,
          identityEq = en.identityEq
        )
      )
    }
  }
  Some(value = inst)
}

func instCaseEntry(c: in MCtx, sub: in Subst, ce: in TSymEntry, ci: in SymbolId, union: in SymbolId): TSymEntry {
  val fs: List[TFieldSig] = newList()
  for f in ce.fields {
    fs.add(TFieldSig(name = f.name, ty = mTy(c, sub, f.ty), mutable = f.mutable))
  }
  val sg: Option[TSig] = match ce.sig {
    case Some(sg0) -> Some(
      value = TSig(
        typeParamCount = 0,
        params = mParamTys(c, sub, sg0.params),
        ret = TNamed(sym = union, args = newList()),
        isAsync = sg0.isAsync
      )
    )
    case None -> None
  }
  TSymEntry(sym = ci, kind = ce.kind, typeParamCount = 0, sig = sg, fields = fs, ty = None, mutable = false)
}

func mParamTys(c: in MCtx, s: in Subst, ps: in List[TParamTy]): List[TParamTy] {
  val res: List[TParamTy] = newList()
  for p in ps {
    res.add(TParamTy(mode = p.mode, ty = mTy(c, s, p.ty)))
  }
  res
}

/// The instance of the case `caseSym` of the generic union `parent` at `args`, or `caseSym` itself
/// when the union is not instantiated.
func instCase(c: in MCtx, parent: in SymbolId, caseSym: in SymbolId, args: in List[Ty]): SymbolId {
  match instType(c, parent, args) {
    case Some(u) -> match mapGet(c.outCases, u.id) {
      case Some(cs) -> {
        match mapGet(c.cases, parent.id) {
          case Some(orig) -> {
            var i = 0
            while i < orig.count {
              if symbolIdEq(orig[i], caseSym) and i < cs.count {
                return cs[i]
              }
              i = i + 1
            }
          }
          case None -> ()
        }
        caseSym
      }
      case None -> caseSym
    }
    case None -> caseSym
  }
}

/// The key of the instance of the function whose generic key is `key`, at `args`: the arguments in
/// brackets before the parameter list, `App::map(P1,P2)` -> `App::map[Int,String](P1,P2)`.
func fnInstKey(key: in String, argKeys: in String): String {
  var i = 0
  while i < key.length {
    if key.substring(i, 1) == "(" {
      return key.substring(0, i) + "[" + argKeys + "]" + key.substring(i, key.length - i)
    }
    i = i + 1
  }
  key + "[" + argKeys + "]"
}

/// `M0001`: an instance binds a type parameter that a `where T: Marker` clause bounds by a derive marker to a primitive
/// type the marker does not hold for.  Only a primitive is judged (a user type may derive the marker, which the type checker's
/// T0108 owns), as `Lyric.Mono.validateWhereBounds` does; the message is the same.
func checkMarkerBounds(c: in MCtx, d: in TFnDecl, args: in List[Ty]): Unit {
  var i = 0
  while i < d.typeParams.count and i < args.count {
    val tp = d.typeParams[i]
    for b in tp.bounds {
      val m = match markerNameOf(c.interner, b) { case Some(n) -> n; case None -> "" }
      if m.length > 0 {
        match args[i] {
          case TPrim(k) -> {
            val nm = primKindName(k)
            if not primitiveHoldsMarker(nm, m) {
              addDiag(
                c,
                "M0001",
                "generic call '" + bareName(symKey(c, d.sym)) + "': type argument '" + tp.name + " = " + nm +
                  "' does not satisfy 'where " +
                  tp.name +
                  ": " +
                  m +
                  "'",
                Some(value = d.sym)
              )
            }
          }
          case _ -> ()
        }
      }
    }
    i = i + 1
  }
}

/// The name a function is declared with: the last segment of its key without the signature (`sub2` of `App::sub2(T,T)`).
func bareName(key: in String): String {
  val last = lastSegment(key)
  var i = 0
  while i < last.length {
    if last.substring(i, 1) == "(" {
      return last.substring(0, i)
    }
    i = i + 1
  }
  last
}

/// Equality, hashing, ordering and defaults hold for every primitive; the arithmetic markers for numerics, `Add` also for
/// `String` (concatenation).
func primitiveHoldsMarker(name: in String, marker: in String): Bool {
  if marker == "Equals" or marker == "Hash" or marker == "Compare" or marker == "Default" {
    return true
  }
  val numeric = name == "Int" or name == "Long" or name == "Byte" or name == "UInt" or name == "ULong" or
    name == "Float" or
    name == "Double"
  if marker == "Add" {
    return numeric or name == "String"
  }
  numeric
}

/// The instance of the generic function or member `d` at the closed `args`, made on first use; its
/// body is produced when the work list is drained.
func instFn(c: in MCtx, d: in TFnDecl, args: in List[Ty]): Option[SymbolId] {
  val key = fnInstKey(symKey(c, d.sym), tyKeys(c, args))
  match mapGet(c.insts, key) {
    case Some(i) -> return Some(value = i)
    case None -> ()
  }
  if key.length > maxKeyLength() {
    addDiag(
      c,
      "M0010",
      "polymorphic recursion: the instances of " + symKey(c, d.sym) + " need ever larger type arguments (reached " +
        runawayShape(key) +
        ")",
      Some(value = d.sym)
    )
    return None
  }
  checkMarkerBounds(c, d, args)
  val inst = internDefPathKey(c.interner, key)
  c.insts.add(key, inst)
  c.outNames.add(inst.id, key)
  c.instList.add(InstanceInfo(origin = d.sym, args = args, inst = inst))
  if c.curSpan.count > 0 {
    c.demandSpans.add(inst.id, c.curSpan[0])
  }
  // A generic the body of this instance reaches from a restored package is asked for on behalf of the package the instance lives in:
  // the consumer that first asked for a carried generic, else the package that declares the generic (D1349).
  val homeOfOrigin = match mapGet(c.carriedHome, d.sym.id) {
    case Some(h) -> h
    case None -> match mapGet(c.fnPkg, d.sym.id) { case Some(p) -> p; case None -> "" }
  }
  if homeOfOrigin != "" {
    c.fnPkg.add(inst.id, homeOfOrigin)
  }
  val pend = Pending(origin = d, args = args, inst = inst)
  c.work.add(pend)
  val sub = Subst(owner = substOwnerOf(c, d), args = args, fresh = false)
  val ps: List[TParamTy] = newList()
  for p in d.params {
    ps.add(TParamTy(mode = p.mode, ty = mTy(c, sub, p.local.ty)))
  }
  val kind: TSymKind = match mapGet(c.entries, d.sym.id) { case Some(e) -> e.kind; case None -> TSkFunc }
  c.outSyms.add(
    TSymEntry(
      sym = inst,
      kind = kind,
      typeParamCount = 0,
      sig = Some(
        value = TSig(
          typeParamCount = 0,
          params = ps,
          ret = mTy(c, sub, d.ret),
          isAsync = d.isAsync,
          isGenerator = d.isGenerator
        )
      ),
      fields = newList(),
      ty = None,
      mutable = false
    )
  )
  Some(value = inst)
}

/// The declaration of the generic function `sym`: the bundle's, else the body its package's interface carries (docs/70
/// §9.4), registered with the declarations that body names so the instance is made like one of a function of the bundle.
func declOfGeneric(c: in MCtx, sym: in SymbolId): Option[TFnDecl] {
  match mapGet(c.decls, sym.id) {
    case Some(d) -> return Some(value = d)
    case None -> ()
  }
  if c.carried.count == 0 {
    return None
  }
  if c.carriedMissing.containsKey(sym.id) {
    return None
  }
  val provide = c.carried[0]
  val consumer = match mapGet(c.fnPkg, c.cur[0]) { case Some(p) -> p; case None -> "" }
  match provide(sym, consumer) {
    case Some(b) -> {
      c.decls.add(sym.id, b.fn)
      match mapGet(c.fnPkg, c.cur[0]) {
        case Some(home) -> c.carriedHome.add(sym.id, home)
        case None -> ()
      }
      for en in b.entries {
        if not c.entries.containsKey(en.sym.id) {
          c.entries.add(en.sym.id, en)
          c.carriedEntries.add(en)
        }
      }
      for en in b.extraEntries {
        if not c.entries.containsKey(en.sym.id) {
          c.entries.add(en.sym.id, en)
          c.carriedEntries.add(en)
        }
      }
      for po in b.extraOwners {
        c.paramOwner.add(po.fn.id, po.owner)
      }
      for f in b.extraFns {
        if not c.carriedFnSeen.containsKey(f.sym.id) {
          c.carriedFnSeen.add(f.sym.id, true)
          // A generic one is specialised per call like the generic that asked for it; a non-generic one is emitted as it is.
          if f.typeParams.count > 0 {
            c.decls.add(f.sym.id, f)
          } else {
            c.carriedFns.add(f)
          }
          match mapGet(c.carriedHome, sym.id) {
            case Some(home) -> c.carriedHome.add(f.sym.id, home)
            case None -> ()
          }
        }
      }
      Some(value = b.fn)
    }
    case None -> {
      c.carriedMissing.add(sym.id, true)
      None
    }
  }
}

/// The generic type the function being rewritten belongs to: its owner symbol and parameter count.  A member of a generic type is
/// asked of its declaration; an owner instance is the one the pass recorded.
record OwnerContext {
  owner: SymbolId
  arity: Int
}

func ownerContextOf(c: in MCtx): Option[OwnerContext] {
  val cur = c.cur[0]
  match mapGet(c.ownerInstOf, cur) {
    case Some(o) -> {
      val ar = match mapGet(c.ownerInstArity, cur) { case Some(a) -> a; case None -> 0 }
      return Some(value = OwnerContext(owner = o, arity = ar))
    }
    case None -> ()
  }
  match mapGet(c.decls, cur) {
    case Some(d) -> if d.ownerParamCount > 0 {
      Some(value = OwnerContext(owner = substOwnerOf(c, d), arity = d.ownerParamCount))
    } else {
      None
    }
    case None -> None
  }
}

/// Whether every parameter `t` mentions is a parameter of the type `owner`.
func onlyOwnerParams1(t: in Ty, owner: in SymbolId): Bool {
  match t {
    case TPrim(_) -> true
    case TTuple(xs) -> onlyOwnerParams(xs, owner)
    case TNullable(i) -> onlyOwnerParams1(i, owner)
    case TFunc(ps, r, _) -> {
      var ok = onlyOwnerParams1(r, owner)
      for p in ps {
        if not onlyOwnerParams1(p.ty, owner) {
          ok = false
        }
      }
      ok
    }
    case TArray(len, e) -> (match len { case ALParam(o, _) -> symbolIdEq(o, owner); case _ -> true }) and
      onlyOwnerParams1(e, owner)
    case TSlice(e) -> onlyOwnerParams1(e, owner)
    case TNamed(_, args) -> onlyOwnerParams(args, owner)
    case TParam(o, _) -> symbolIdEq(o, owner)
    case TRefined(u, _, _, _, _, _) -> onlyOwnerParams1(u, owner)
    case TLen(_) -> true
    case TNever -> true
    case TException -> true
    case TExtern(h) -> onlyOwnerParams(h.args, owner)
  }
}

func onlyOwnerParams(xs: in List[Ty], owner: in SymbolId): Bool {
  for x in xs {
    if not onlyOwnerParams1(x, owner) {
      return false
    }
  }
  true
}

/// Whether the call of the member `d` at `args` is instantiated although the policy keeps members erased (D1320): the mode is
/// on, `d` has type parameters of its own beside its owner's, and every argument is closed.
func instancesOwnParams(c: in MCtx, d: in TFnDecl, args: in List[Ty]): Bool {
  c.ownParamInstances and d.typeParams.count > d.ownerParamCount and d.typeParams.count == args.count and
    (d.ownerParamCount > 0 or isMemberFn(c, d)) and
    not anyParam(args)
}

/// The instance a call of `sym` at `args` names, or `None` when the call stays as written: no type
/// arguments, a function the bundle has no declaration of (its body did not build), or arguments
/// that are not closed.
func instCallee(c: in MCtx, sym: in SymbolId, args: in List[Ty]): Option[SymbolId] {
  if args.count == 0 {
    return None
  }
  match declOfGeneric(c, sym) {
    case Some(d) -> {
      // A call of a free generic made inside a member of a generic type (or inside such an instance) at that type's own parameters
      // has an owner instance (D1425).
      if c.ownParamInstances and d.ownerParamCount == 0 and not isMemberFn(c, d) and d.typeParams.count == args.count and anyParam(args) {
        match ownerContextOf(c) {
          case Some(oc) -> if onlyOwnerParams(args, oc.owner) {
            match instFn(c, d, args) {
              case Some(inst) -> {
                if not c.ownerInstOf.containsKey(inst.id) {
                  c.ownerInstOf.add(inst.id, oc.owner)
                  c.ownerInstArity.add(inst.id, oc.arity)
                }
                return Some(value = inst)
              }
              case None -> return None
            }
          }
          case None -> ()
        }
      }
      // `MonoFunctionsOnly`: a member of a generic type stays one erased member of its class, and a call whose arguments
      // mention the caller's own parameters stays generic (the caller is one erased body too).
      val erasedOk = c.erasedArgInstances and d.ownerParamCount == 0 and not isMemberFn(c, d)
      val layoutInst = memberOfLayoutInstance(c, d, args)
      if c.functionsOnly and not instancesOwnParams(c, d, args) and not layoutInst and (d.ownerParamCount > 0 or isMemberFn(c, d) or (anyParam(args) and not erasedOk)) {
        if not c.tainted.containsKey(c.cur[0]) {
          c.tainted.add(c.cur[0], true)
        }
        return None
      }
      if d.typeParams.count != args.count {
        addDiag(
          c,
          "I0007",
          "a call of " + symKey(c, sym) + " has " + toString(args.count) + " type arguments for " +
            toString(d.typeParams.count) +
            " parameters",
          Some(value = sym)
        )
        return None
      }
      if anyParam(args) and not erasedOk {
        addDiag(c, "I0007", "a call of " + symKey(c, sym) + " has type arguments that are not closed", Some(value = sym))
        return None
      }
      instFn(c, d, args)
    }
    case None -> {
      noteUnresolved(c, "generic callee without a declaration")
      if not c.tainted.containsKey(c.cur[0]) {
        c.tainted.add(c.cur[0], true)
      }
      None
    }
  }
}

/// The part of a member's DefPath key from its name on: `get(Self)` of `App::Holder::get(Self)`.
func memberSuffix(key: in String): String {
  var open = -1
  var i = 0
  while i < key.length and open < 0 {
    if key.substring(i, 1) == "(" {
      open = i
    }
    i = i + 1
  }
  if open < 0 {
    return lastSegment(key)
  }
  lastSegment(key.substring(0, open)) + key.substring(open, key.length - open)
}

/// The methods the interface `iface` declares: the interface-method entries whose key is the interface's key
/// and one name.  In symbol order, which is declaration order.
func ifaceMethodsOf(c: in MCtx, iface: in SymbolId): List[SymbolId] {
  match mapGet(c.ifaceMethods, iface.id) {
    case Some(l) -> return l
    case None -> ()
  }
  val prefix = symKey(c, iface) + "::"
  val ids: List[Int] = newList()
  for id in mapKeys(c.entries) {
    match mapGet(c.entries, id) {
      case Some(en) -> match en.kind {
        case TSkInterfaceMethod -> {
          val k = symKey(c, en.sym)
          if k.startsWith(prefix) {
            val rest = k.substring(prefix.length, k.length - prefix.length)
            var open = rest.length
            var i = 0
            while i < rest.length and open == rest.length {
              if rest.substring(i, 1) == "(" {
                open = i
              }
              i = i + 1
            }
            if open > 0 and not rest.substring(0, open).contains("::") {
              ids.add(id)
            }
          }
        }
        case _ -> ()
      }
      case None -> ()
    }
  }
  var a = 1
  while a < ids.count {
    val x = ids[a]
    var b = a - 1
    while b >= 0 and ids[b] > x {
      ids[b + 1] = ids[b]
      b = b - 1
    }
    ids[b + 1] = x
    a = a + 1
  }
  val res: List[SymbolId] = newList()
  for id in ids {
    res.add(SymbolId(id = id))
  }
  c.ifaceMethods.add(iface.id, res)
  res
}

/// The method `method` of the generic interface `iface` at the closed `args`: an interface-method entry under the
/// instance of the interface, its signature over the arguments.  `None` when the interface cannot be instantiated.
func instIfaceMethod(c: in MCtx, iface: in SymbolId, args: in List[Ty], method: in SymbolId): Option[SymbolId] {
  val ifaceInst = match instType(c, iface, args) { case Some(i) -> i; case None -> return None }
  val en = match mapGet(c.entries, method.id) { case Some(e) -> e; case None -> return None }
  val sg = match en.sig { case Some(g) -> g; case None -> return None }
  val key = symKey(c, ifaceInst) + "::" + memberSuffix(symKey(c, method))
  match mapGet(c.insts, key) {
    case Some(i) -> return Some(value = i)
    case None -> ()
  }
  val inst = internDefPathKey(c.interner, key)
  c.insts.add(key, inst)
  c.outNames.add(inst.id, key)
  val sub = Subst(owner = iface, args = args, fresh = false)
  c.outSyms.add(
    TSymEntry(
      sym = inst,
      kind = TSkInterfaceMethod,
      typeParamCount = en.typeParamCount,
      sig = Some(
        value = TSig(
          typeParamCount = sg.typeParamCount,
          params = mParamTys(c, sub, sg.params),
          ret = mTy(c, sub, sg.ret),
          isAsync = sg.isAsync,
          isGenerator = sg.isGenerator
        )
      ),
      fields = newList(),
      ty = None,
      mutable = false
    )
  )
  Some(value = inst)
}
