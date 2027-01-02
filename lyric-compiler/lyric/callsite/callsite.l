//! callsite.l - Lyric.CallsiteExpand: the entry points of a public function with preconditions (docs/70 §10.2).
//!
//! For each `pub` function with `requires:` clauses this declaration expansion appends, to its package:
//!
//! - `__lyric_pre_<f>(args.., __lyric_site: String)`: the function's `requires:` clauses over its parameters, so
//!   private helpers they call are reachable. A caller in another package passes its own call site.
//! - `__lyric_body_<f>(args..)`: the function without its `requires:` clauses (its `ensures:` stay), which the caller
//!   runs after the check so no precondition is evaluated twice.
//!
//! The function itself is untouched, so a call inside its own package, through an interface or from host code keeps the
//! in-callee check. Both helpers are private: the interface lists them only as hidden exports.
//!
//! The precondition entry takes an `inout` parameter by value, since a `requires:` only reads it, and leaves an
//! `out` parameter out, since it has no value before the body runs.
//!
//! Not expanded (they keep the in-callee check only): async generators, functions without a body (`@axiom`,
//! `@externTarget`), functions whose `requires:` mentions an `out` parameter, `impl` methods and protected-type members.
package Lyric.CallsiteExpand

import Std.Core
import Std.Collections
import Std.String as Str
import Lyric.Lexer
import Lyric.Parser
import Lyric.Expand
import Lyric.ContractElaborator.{anyInBlock, anyInExpr, collectPatternNames, mapExpr}

/// The name of the precondition entry of `name`.
pub func preName(name: in String): String {
  "__lyric_pre_" + name
}

/// The name of the unchecked body entry of `name`.
pub func bodyName(name: in String): String {
  "__lyric_body_" + name
}

/// The function a lowered call of `irName` stands for: a caller-side check calls `Pkg.__lyric_body_f`, which is
/// `Pkg.f` without its precondition, so a lowering that treats `Pkg.f` specially by name applies to it too.
pub func sourceName(irName: in String): String {
  Str.replace(irName, "." + bodyName(""), ".")
}

/// The name of the entry of a woven function `name` that takes the caller's position (`call.caller`, docs/26 §4.3).
pub func callerName(name: in String): String {
  val dot = Str.lastIndexOf(name, ".")
  match dot {
    case Some(i) -> name.substring(0, i + 1) + "__lyric_at_" + name.substring(i + 1, name.length - i - 1)
    case None -> "__lyric_at_" + name
  }
}

/// The parameters that entry takes ahead of the function's own: the caller's file name, line and column.
pub val callerFileParam: String = "__lyric_caller_file"

pub val callerLineParam: String = "__lyric_caller_line"

pub val callerColumnParam: String = "__lyric_caller_column"

/// The extra parameter of a precondition entry: the caller's call site.
pub val siteParam: String = "__lyric_site"

// An `async func` that yields is a generator: a call of it is the iterable of a `for`, so it cannot be split.
func yields(decl: in FunctionDecl): Bool {
  val isYield = { e: Expr -> match e.kind { case EYield(_) -> true; case _ -> false } }
  match decl.body {
    case Some(FBBlock(blk)) -> anyInBlock(blk, isYield)
    case Some(FBExpr(e)) -> anyInExpr(e, isYield)
    case None -> false
  }
}

/// What the name of an interface method's precondition entry starts with.
pub val ifacePrePrefix: String = "__lyric_ipre_"

/// The name of the precondition entry of the method `method` of the interface `iface` (docs/70 §10.2). The interface
/// name's length is written before it, so names holding `_` stay apart (`ifacePreParts` reads them back).
pub func ifacePreName(iface: in String, method: in String): String {
  ifacePrePrefix + toString(iface.length) + "_" + iface + "_" + method
}

/// The interface and method of an `ifacePreName`, or `None` for any other name.
pub func ifacePreParts(name: in String): Option[(String, String)] {
  if not name.startsWith(ifacePrePrefix) {
    return None
  }
  var i = ifacePrePrefix.length
  var len = 0
  while i < name.length and isDigit(name.substring(i, 1)) {
    len = len * 10 + digitValue(name.substring(i, 1))
    i = i + 1
  }
  // `_`, the interface, `_`, then at least one character of the method.
  if len == 0 or i + len + 2 >= name.length or name.substring(i, 1) != "_" or name.substring(i + 1 + len, 1) != "_" {
    return None
  }
  Some(value = (name.substring(i + 1, len), name.substring(i + len + 2, name.length - i - len - 2)))
}

func digitValue(c: in String): Int {
  var d = 0
  while d < 9 and toString(d) != c {
    d = d + 1
  }
  d
}

func isDigit(c: in String): Bool {
  c >= "0" and c <= "9"
}

/// What the name of an `impl` method's precondition entry starts with.
pub val implPrePrefix: String = "__lyric_mpre_"

/// The name of the entry holding the clauses the method `method` of `impl iface for target` adds itself (D1699). The
/// interface and type names' lengths are written before them, as in `ifacePreName`.
pub func implPreName(iface: in String, target: in String, method: in String): String {
  implPrePrefix + toString(iface.length) + "_" + iface + "_" + toString(target.length) + "_" + target + "_" + method
}

/// The interface, type and method of an `implPreName`, or `None` for any other name.
pub func implPreParts(name: in String): Option[(String, String, String)] {
  if not name.startsWith(implPrePrefix) {
    return None
  }
  match counted(name, implPrePrefix.length) {
    case Some((iface, rest)) -> match counted(name, rest) {
      case Some((target, at)) -> if at >= name.length {
        None
      } else {
        Some(value = (iface, target, name.substring(at, name.length - at)))
      }
      case None -> None
    }
    case None -> None
  }
}

// The `<length>_<text>_` starting at `start`: the text and the position after its closing `_`.
func counted(name: in String, start: in Int): Option[(String, Int)] {
  var i = start
  var len = 0
  while i < name.length and isDigit(name.substring(i, 1)) {
    len = len * 10 + digitValue(name.substring(i, 1))
    i = i + 1
  }
  if len == 0 or i + len + 1 >= name.length or name.substring(i, 1) != "_" or name.substring(i + 1 + len, 1) != "_" {
    return None
  }
  Some(value = (name.substring(i + 1, len), i + len + 2))
}

/// Whether `name` is a precondition entry: of a function, an interface method or an `impl` method.
pub func isPreEntryName(name: in String): Bool {
  name.startsWith(preName("")) or name.startsWith(ifacePrePrefix) or name.startsWith(implPrePrefix)
}

/// Whether `name` is an entry a consumer calls: a precondition entry, a body entry, or the entry of a woven function
/// that takes the caller's position.
pub func isCallerEntryName(name: in String): Bool {
  isPreEntryName(name) or name.startsWith(bodyName("")) or name.startsWith(callerName(""))
}

// The receiver parameter of an interface method's precondition entry: `self` is typed as `Self` in a top-level
// function, so the entry takes the interface value under this name.
val ifaceSelf: String = "__lyric_self"

func memberName(m: in InterfaceMember): String {
  match m {
    case IMSig(sig) -> sig.name
    case IMFunc(fn) -> fn.name
    case IMAssoc(a) -> a.name
  }
}

// Whether `clause` calls a method through `self` that is not `@pure`, which a function's clause may not (T0133).
func callsImpureSelfMember(clause: in Expr, members: in List[String], pureMembers: in List[String]): Bool {
  anyInExpr(
    clause,
    { e: Expr ->
      match e.kind {
        case ECall(callee, _) -> match callee.kind {
          case EPath(path) -> path.segments.count == 1 and members.contains(path.segments[0]) and
            not pureMembers.contains(path.segments[0])
          case EMember(receiver, name) -> match receiver.kind {
            case ESelf -> not pureMembers.contains(name)
            case EPath(path) -> path.segments.count == 1 and
              path.segments[0] == "self" and
              not pureMembers.contains(name)
            case _ -> false
          }
          case _ -> false
        }
        case _ -> false
      }
    }
  )
}

// A bare call `m(..)` of a method of the interface, which in its clauses means `self.m(..)` (language reference §6.1.1)
// unless a parameter is named `m`.
func isSiblingCall(e: in Expr, members: in List[String], params: in List[Param]): Bool {
  match e.kind {
    case ECall(callee, _) -> match callee.kind {
      case EPath(path) -> path.segments.count == 1 and members.contains(path.segments[0]) and
        not namesParam(params, path.segments[0])
      case _ -> false
    }
    case _ -> false
  }
}

func namesParam(params: in List[Param], name: in String): Bool {
  for p in params {
    if p.name == name {
      return true
    }
  }
  false
}

// Whether `e` binds one of `members`' names: in a lambda, a quantifier, a `match` arm's pattern or a statement of a
// block. The rewrite of a bare member name does not follow scopes, so such a clause stays callee-checked.
func mayShadowMember(e: in Expr, members: in List[String]): Bool {
  match e.kind {
    case ELambda(ps, body) -> {
      for p in ps {
        if members.contains(p.name) {
          return true
        }
      }
      blockBindsMember(body, members)
    }
    case EForall(binders, _, _, _) -> bindsMember(binders, members)
    case EExists(binders, _, _, _) -> bindsMember(binders, members)
    case EMatch(_, arms) -> {
      for arm in arms {
        if patternBindsMember(arm.pattern, members) or branchBindsMember(arm.body, members) {
          return true
        }
      }
      false
    }
    case EBlock(blk) -> blockBindsMember(blk, members)
    case EUnsafe(blk) -> blockBindsMember(blk, members)
    case EIf(_, thenBranch, elseBranch, _) -> branchBindsMember(thenBranch, members) or
      (
        match elseBranch {
          case Some(b) -> branchBindsMember(b, members)
          case None -> false
        }
      )
    case _ -> false
  }
}

func patternBindsMember(pat: in Pattern, members: in List[String]): Bool {
  val names: List[String] = newList()
  collectPatternNames(pat, names)
  for n in names {
    if members.contains(n) {
      return true
    }
  }
  false
}

func branchBindsMember(b: in ExprOrBlock, members: in List[String]): Bool {
  match b {
    case EOBBlock(blk) -> blockBindsMember(blk, members)
    case EOBExpr(_) -> false
  }
}

// Expressions nested in the statements are visited by the caller; this looks at what the statements themselves bind.
func blockBindsMember(blk: in Block, members: in List[String]): Bool {
  for st in blk.statements {
    if statementBindsMember(st, members) {
      return true
    }
  }
  false
}

func statementBindsMember(st: in Statement, members: in List[String]): Bool {
  match st.kind {
    case SLocal(binding) -> match binding {
      case LBVal(pat, _, _) -> patternBindsMember(pat, members)
      case LBVar(name, _, _) -> members.contains(name)
      case LBLet(name, _, _) -> members.contains(name)
    }
    case STry(body, catches, finallyBlock) -> {
      for c in catches {
        match c.bindName {
          case Some(name) -> if members.contains(name) { return true }
          case None -> ()
        }
        if blockBindsMember(c.body, members) {
          return true
        }
      }
      blockBindsMember(body, members) or
        (match finallyBlock { case Some(f) -> blockBindsMember(f, members); case None -> false })
    }
    case SDefer(body) -> blockBindsMember(body, members)
    case SScope(binding, body) -> (match binding { case Some(name) -> members.contains(name); case None -> false }) or
      blockBindsMember(body, members)
    case SFor(_, pat, _, body) -> patternBindsMember(pat, members) or blockBindsMember(body, members)
    case SWhile(_, _, body) -> blockBindsMember(body, members)
    case SLoop(_, body) -> blockBindsMember(body, members)
    case SItem(_) -> true
    case SAssign(_, _, _) -> false
    case SReturn(_) -> false
    case SBreak(_) -> false
    case SContinue(_) -> false
    case SThrow(_) -> false
    case SInvariant(_) -> false
    case SExpr(_) -> false
    case SRule(_, _) -> false
  }
}

func bindsMember(binders: in List[PropertyBinder], members: in List[String]): Bool {
  for b in binders {
    if members.contains(b.name) {
      return true
    }
  }
  false
}

func isBlockBranch(b: in ExprOrBlock): Bool {
  match b {
    case EOBBlock(_) -> true
    case EOBExpr(_) -> false
  }
}

// `te` with every `Self` replaced by the interface `ifaceTy`.
func selfTyped(te: in TypeExpr, ifaceTy: in TypeExpr): TypeExpr {
  match te.kind {
    case TSelf -> ifaceTy
    case TRef(path) -> if path.segments.count == 1 and path.segments[0] == "Self" { ifaceTy } else { te }
    case TSlice(elt) -> te.copy(kind = TSlice(element = selfTyped(elt, ifaceTy)))
    case TArray(size, elt) -> te.copy(kind = TArray(size = size, element = selfTyped(elt, ifaceTy)))
    case TNullable(inner) -> te.copy(kind = TNullable(inner = selfTyped(inner, ifaceTy)))
    case TParen(inner) -> te.copy(kind = TParen(inner = selfTyped(inner, ifaceTy)))
    case TTuple(types) -> {
      val res: List[TypeExpr] = newList()
      for t in types {
        res.add(selfTyped(t, ifaceTy))
      }
      te.copy(kind = TTuple(types = res))
    }
    case TGenericApp(head, args) -> {
      val res: List[TypeArg] = newList()
      for a in args {
        match a {
          case TAType(t) -> res.add(TAType(ty = selfTyped(t, ifaceTy)))
          case TAValue(_) -> res.add(a)
        }
      }
      te.copy(kind = TGenericApp(head = head, args = res))
    }
    case TFunction(ps, ret) -> {
      val res: List[TypeExpr] = newList()
      for t in ps {
        res.add(selfTyped(t, ifaceTy))
      }
      te.copy(kind = TFunction(parameters = res, retTy = selfTyped(ret, ifaceTy)))
    }
    case _ -> te
  }
}

func isPureAnnotated(annotations: in List[Annotation]): Bool {
  for a in annotations {
    if a.name.segments.count == 1 and a.name.segments[0] == "pure" {
      return true
    }
  }
  false
}

func selfAsParam(e: in Expr): Expr {
  val isSelf = match e.kind {
    case ESelf -> true
    case EPath(path) -> path.segments.count == 1 and path.segments[0] == "self"
    case _ -> false
  }
  if isSelf {
    val segs: List[String] = newList()
    segs.add(ifaceSelf)
    Expr(kind = EPath(path = ModulePath(segments = segs, span = e.span)), span = e.span)
  } else {
    e
  }
}

/// A clause of an interface method's precondition entry as the source wrote it, for a violation message.
pub func sourceClause(x: in Expr): Expr {
  val asWritten = mapExpr(
    x,
    { e: Expr ->
      match e.kind {
        case EMember(receiver, name) -> match receiver.kind {
          case EParen(inner) -> if isIfaceSelf(inner) { pathExpr(name, e.span) } else { e }
          case _ -> e
        }
        case _ -> e
      }
    }
  )
  mapExpr(asWritten, { e: Expr -> if isIfaceSelf(e) { pathExpr("self", e.span) } else { e } })
}

func isIfaceSelf(e: in Expr): Bool {
  match e.kind {
    case EPath(path) -> path.segments.count == 1 and path.segments[0] == ifaceSelf
    case _ -> false
  }
}

func pathExpr(name: in String, span: in Span): Expr {
  val segs: List[String] = newList()
  segs.add(name)
  Expr(kind = EPath(path = ModulePath(segments = segs, span = span)), span = span)
}

// `e`, when it is a sibling call, as a call on the entry's receiver parameter.
func selfCall(e: in Expr, members: in List[String], params: in List[Param]): Expr {
  if not isSiblingCall(e, members, params) {
    return e
  }
  match e.kind {
    case ECall(callee, args) -> match callee.kind {
      case EPath(path) -> {
        val segs: List[String] = newList()
        segs.add(ifaceSelf)
        // The parentheses mark a receiver the source did not write, so a message prints the call as written.
        val ownSelf = Expr(kind = EPath(path = ModulePath(segments = segs, span = callee.span)), span = callee.span)
        val receiver = Expr(kind = EParen(inner = ownSelf), span = callee.span)
        val member = Expr(kind = EMember(receiver = receiver, memberName = path.segments[0]), span = callee.span)
        e.copy(kind = ECall(fn = member, args = args))
      }
      case _ -> e
    }
    case _ -> e
  }
}

// The type parameters of a generic entry: the interface's, then the method's. `None` when there is a value parameter.
func entryGenerics(
  iface: in Option[GenericParams], method: in Option[GenericParams], span: in Span
): Option[List[GenericParam]] {
  val res: List[GenericParam] = newList()
  for g in [iface, method] {
    match g {
      case Some(gs) -> {
        for p in gs.params {
          match p {
            case GPType(_, _) -> res.add(p)
            case GPValue(_, _, _) -> return None
          }
        }
      }
      case None -> ()
    }
  }
  Some(value = res)
}

// The `where` clause of a generic entry: the interface's bounds and the method's.
func entryWhere(iface: in Option[WhereClause], method: in Option[WhereClause]): Option[WhereClause] {
  match iface {
    case Some(i) -> match method {
      case Some(m) -> {
        val bounds: List[WhereBound] = newList()
        for b in i.bounds {
          bounds.add(b)
        }
        for b in m.bounds {
          bounds.add(b)
        }
        Some(value = i.copy(bounds = bounds))
      }
      case None -> iface
    }
    case None -> method
  }
}

// The type of the interface `decl` over its own type parameters.
func ifaceSelfType(decl: in InterfaceDecl, span: in Span): TypeExpr {
  val segs: List[String] = newList()
  segs.add(decl.name)
  val head = ModulePath(segments = segs, span = span)
  val args: List[TypeArg] = newList()
  match decl.generics {
    case Some(gs) -> {
      for p in gs.params {
        match p {
          case GPType(name, sp) -> {
            val argSegs: List[String] = newList()
            argSegs.add(name)
            args.add(TAType(ty = TypeExpr(kind = TRef(path = ModulePath(segments = argSegs, span = sp)), span = sp)))
          }
          case GPValue(_, _, _) -> ()
        }
      }
    }
    case None -> ()
  }
  if args.count == 0 {
    TypeExpr(kind = TRef(path = head), span = span)
  } else {
    TypeExpr(kind = TGenericApp(head = head, args = args), span = span)
  }
}

// The precondition entry of the signature `sig` of the interface `iface`, or `None` when it cannot be written as a
// function over the interface value (value parameters, or a sibling call a local binding might shadow). A generic
// interface or method gets a generic entry over both their type parameters (D1699).
func ifacePreDecl(
  iface: in InterfaceDecl, sig: in FunctionSig, members: in List[String], pureMembers: in List[String]
): Option[FunctionDecl] {
  if sig.params.count == 0 or sig.params[0].name != "self" {
    return None
  }
  val generics = match entryGenerics(iface.generics, sig.generics, sig.span) {
    case Some(g) -> g
    case None -> return None
  }
  val params: List[Param] = newList()
  var i = 0
  while i < sig.params.count {
    val p = sig.params[i]
    val ifaceTy = ifaceSelfType(iface, p.ty.span)
    if i == 0 {
      params.add(p.copy(name = ifaceSelf, ty = ifaceTy, mode = PMIn, modeExplicit = false))
    } else {
      // `Self` is the interface: a value of the implementing type converts to it at the call.
      params.add(p.copy(ty = selfTyped(p.ty, ifaceTy)))
    }
    i = i + 1
  }
  val clauses: List[ContractClause] = newList()
  for c in sig.contracts {
    match c {
      case CCRequires(clause, sp) -> {
        if mentionsOutParam(sig.params, clause) or callsImpureSelfMember(clause, members, pureMembers) {
          return None
        }
        if anyInExpr(clause, { x: Expr -> isSiblingCall(x, members, sig.params) }) and anyInExpr(clause, { x: Expr -> mayShadowMember(x, members) }) {
          return None
        }
        clauses.add(
          CCRequires(expr = mapExpr(clause, { x: Expr -> selfCall(selfAsParam(x), members, sig.params) }), span = sp)
        )
      }
      case _ -> ()
    }
  }
  if clauses.count == 0 {
    return None
  }
  val decl = FunctionDecl(
    docComments = newList(),
    annotations = newList(),
    visibility = None,
    isAsync = false,
    name = sig.name,
    generics = if generics.count == 0 {
      None
    } else {
      Some(value = GenericParams(params = generics, span = sig.span, legacyPrefixForm = false))
    },
    params = params,
    ret = None,
    whereClause = entryWhere(iface.whereClause, sig.whereClause),
    contracts = clauses,
    body = None,
    span = sig.span
  )
  Some(value = preDecl(decl).copy(name = ifacePreName(iface.name, sig.name)))
}

// The precondition entries of the methods of the interface `decl`.
func ifacePreDecls(decl: in InterfaceDecl): List[FunctionDecl] {
  val res: List[FunctionDecl] = newList()
  val names: List[String] = newList()
  val pure: List[String] = newList()
  for m in decl.members {
    names.add(memberName(m))
    match m {
      case IMSig(s) -> if isPureAnnotated(s.annotations) { pure.add(s.name) }
      case IMFunc(f) -> if isPureAnnotated(f.annotations) { pure.add(f.name) }
      case IMAssoc(_) -> ()
    }
  }
  for m in decl.members {
    val sig: Option[FunctionSig] = match m {
      case IMSig(s) -> Some(value = s)
      case IMFunc(f) -> Some(
        value = FunctionSig(
          docComments = f.docComments,
          isAsync = f.isAsync,
          name = f.name,
          generics = f.generics,
          params = f.params,
          ret = f.ret,
          whereClause = f.whereClause,
          contracts = f.contracts,
          span = f.span,
          annotations = f.annotations
        )
      )
      case IMAssoc(_) -> None
    }
    match sig {
      case Some(s) -> match ifacePreDecl(decl, s, names, pure) { case Some(d) -> res.add(d); case None -> () }
      case None -> ()
    }
  }
  res
}

/// Whether `decl`, declared `pub`, gets the two entry points.
pub func expandable(decl: in FunctionDecl): Bool {
  if (decl.isAsync and yields(decl)) or not isSome(decl.body) or decl.name.startsWith("__") or decl.name.contains(".") {
    return false
  }
  for a in decl.annotations {
    val n = a.name.segments
    if n.count == 1 and (n[0] == "axiom" or n[0] == "externTarget") {
      return false
    }
  }
  var hasRequires = false
  for c in decl.contracts {
    match c {
      case CCRequires(clause, _) -> {
        if mentionsOutParam(decl.params, clause) {
          return false
        }
        hasRequires = true
      }
      case _ -> ()
    }
  }
  hasRequires
}

func isOut(p: in Param): Bool {
  match p.mode {
    case PMOut -> true
    case _ -> false
  }
}

// A name that shadows an `out` parameter inside the clause also counts, which only keeps the in-callee check.
func mentionsOutParam(params: in List[Param], clause: in Expr): Bool {
  anyInExpr(
    clause,
    { e: Expr ->
      match e.kind {
        case EPath(path) -> {
          var found = false
          for p in params {
            if isOut(p) and path.segments.count == 1 and path.segments[0] == p.name {
              found = true
            }
          }
          found
        }
        case _ -> false
      }
    }
  )
}

func stringType(sp: in Span): TypeExpr {
  val segs: List[String] = newList()
  segs.add("String")
  TypeExpr(kind = TRef(path = ModulePath(segments = segs, span = sp)), span = sp)
}

func withoutDefaults(params: in List[Param]): List[Param] {
  val res: List[Param] = newList()
  for p in params {
    res.add(p.copy(dflt = None))
  }
  res
}

func preDecl(decl: in FunctionDecl): FunctionDecl {
  val params: List[Param] = newList()
  for p in withoutDefaults(decl.params) {
    if not isOut(p) {
      params.add(p.copy(mode = PMIn, modeExplicit = false))
    }
  }
  params.add(
    Param(
      mode = PMIn,
      modeExplicit = false,
      name = siteParam,
      ty = stringType(decl.span),
      dflt = None,
      annotations = newList(),
      span = decl.span
    )
  )
  val clauses: List[ContractClause] = newList()
  for c in decl.contracts {
    match c {
      case CCRequires(_, _) -> clauses.add(c)
      case _ -> ()
    }
  }
  decl.copy(
    docComments = newList(),
    annotations = newList(),
    visibility = None,
    isAsync = false,
    name = preName(decl.name),
    params = params,
    ret = None,
    contracts = clauses,
    body = Some(value = FBBlock(block = Block(statements = newList(), span = decl.span)))
  )
}

func bodyDecl(decl: in FunctionDecl): FunctionDecl {
  val clauses: List[ContractClause] = newList()
  for c in decl.contracts {
    match c {
      case CCRequires(_, _) -> ()
      case _ -> clauses.add(c)
    }
  }
  decl.copy(
    docComments = newList(),
    visibility = None,
    name = bodyName(decl.name),
    params = withoutDefaults(decl.params),
    contracts = clauses
  )
}

// A record's methods take the type's visibility; a method is split when it has a `self` receiver.
func splittableMethod(fn: in FunctionDecl): Bool {
  fn.params.count >= 1 and fn.params[0].name == "self" and expandable(fn)
}

// `fn`'s two entry points, each with a span of its own.
func entryDecls(
  file: in SourceFile, fn: in FunctionDecl, at: in Span, origins: in Map[String, Span]
): List[FunctionDecl] {
  val batch: List[Item] = newList()
  for d in [preDecl(fn), bodyDecl(fn)] {
    batch.add(
      Item(docComments = newList(), annotations = newList(), visibility = None, kind = IFunc(decl = d), span = at)
    )
  }
  val res: List[FunctionDecl] = newList()
  // Keeping source lines: a violated clause reports where it is declared.
  for g in respanGenerated(file, batch, at, origins, true) {
    match g.kind {
      case IFunc(d) -> res.add(d)
      case _ -> ()
    }
  }
  res
}

func withEntryMethods(file: in SourceFile, decl: in RecordDecl, origins: in Map[String, Span]): Option[RecordDecl] {
  val members: List[RecordMember] = newList()
  var added = false
  for m in decl.members {
    members.add(m)
  }
  for m in decl.members {
    match m {
      case RMFunc(fn) -> if splittableMethod(fn) {
        for d in entryDecls(file, fn, fn.span, origins) {
          members.add(RMFunc(fn = d))
        }
        added = true
      }
      case _ -> ()
    }
  }
  if added {
    Some(value = decl.copy(members = members))
  } else {
    None
  }
}

// The names a clause of an `impl` for the type `target` may use bare: the type's fields, and the methods a bare call
// dispatches to (the `impl`'s and the record's). `None` when `file` does not declare the type as a `pub` record.
func memberNames(file: in SourceFile, block: in ImplDecl, target: in String): Option[(List[String], List[String])] {
  for it in file.items {
    val record = match it.kind {
      case IRecord(d) -> Some(value = d)
      case IExposedRec(d) -> Some(value = d)
      case _ -> None
    }
    val public = match it.visibility { case Some(VisPub(_)) -> true; case _ -> false }
    match record {
      case Some(d) -> if public and d.name == target {
        val fields: List[String] = newList()
        val methods: List[String] = newList()
        for m in d.members {
          match m {
            case RMField(f) -> fields.add(f.name)
            case RMFunc(f) -> methods.add(f.name)
            case _ -> ()
          }
        }
        for m in block.members {
          match m {
            case IMplFunc(f) -> methods.add(f.name)
            case _ -> ()
          }
        }
        return Some(value = (fields, methods))
      }
      case None -> ()
    }
  }
  None
}

// Whether `e` calls a field by its bare name, which the entry cannot write as a call on the receiver.
func callsBareField(e: in Expr, fields: in List[String], params: in List[Param]): Bool {
  isSiblingCall(e, fields, params)
}

// `e`, a bare read of one of `fields`, as a read through the entry's receiver, marked as not written.
func selfRead(e: in Expr, fields: in List[String], params: in List[Param]): Expr {
  match e.kind {
    case EPath(path) -> if path.segments.count == 1 and fields.contains(path.segments[0]) and not namesParam(params, path.segments[0]) {
      val segs: List[String] = newList()
      segs.add(ifaceSelf)
      val ownSelf = Expr(kind = EPath(path = ModulePath(segments = segs, span = e.span)), span = e.span)
      val receiver = Expr(kind = EParen(inner = ownSelf), span = e.span)
      Expr(kind = EMember(receiver = receiver, memberName = path.segments[0]), span = e.span)
    } else {
      e
    }
    case _ -> e
  }
}

// The entry for the clauses `fn`, a method of `impl iface for target`, adds itself, or `None` when they cannot be
// written as a function over the receiver.
func implPreDecl(
  iface: in String,
  targetName: in String,
  targetTy: in TypeExpr,
  fn: in FunctionDecl,
  fields: in List[String],
  methods: in List[String],
): Option[FunctionDecl] {
  if isSome(fn.generics) or fn.params.count == 0 or fn.params[0].name != "self" {
    return None
  }
  val names: List[String] = newList()
  for f in fields {
    names.add(f)
  }
  for m in methods {
    names.add(m)
  }
  val params: List[Param] = newList()
  var i = 0
  while i < fn.params.count {
    val p = fn.params[i]
    if i == 0 {
      params.add(p.copy(name = ifaceSelf, ty = targetTy, mode = PMIn, modeExplicit = false))
    } else {
      params.add(p.copy(ty = selfTyped(p.ty, targetTy)))
    }
    i = i + 1
  }
  val clauses: List[ContractClause] = newList()
  for c in fn.contracts {
    match c {
      case CCRequires(clause, sp) -> {
        if mentionsOutParam(fn.params, clause) or anyInExpr(clause, { x: Expr -> callsBareField(x, fields, fn.params) }) or (anyInExpr(clause, { x: Expr -> mentionsMember(x, names, fn.params) }) and anyInExpr(clause, { x: Expr -> mayShadowMember(x, names) })) {
          return None
        }
        val rewritten = mapExpr(
          clause,
          { x: Expr -> selfRead(selfCall(selfAsParam(x), methods, fn.params), fields, fn.params) }
        )
        clauses.add(CCRequires(expr = rewritten, span = sp))
      }
      case _ -> ()
    }
  }
  if clauses.count == 0 {
    return None
  }
  val decl = fn.copy(params = params, contracts = clauses, body = None)
  Some(value = preDecl(decl).copy(name = implPreName(iface, targetName, fn.name)))
}

func mentionsMember(e: in Expr, names: in List[String], params: in List[Param]): Bool {
  match e.kind {
    case EPath(path) -> path.segments.count == 1 and names.contains(path.segments[0]) and
      not namesParam(params, path.segments[0])
    case _ -> false
  }
}

// The entries of the clauses the methods of `impl` add, for a non-generic `impl` of a non-generic interface for a `pub`
// record of `file`.
func implPreDecls(file: in SourceFile, block: in ImplDecl): List[FunctionDecl] {
  val res: List[FunctionDecl] = newList()
  if isSome(block.generics) or block.iface.args.count > 0 {
    return res
  }
  val target = match block.target.kind {
    case TRef(path) -> if path.segments.count == 1 { path.segments[0] } else { return res }
    case _ -> return res
  }
  val segs = block.iface.head.segments
  if segs.count == 0 {
    return res
  }
  val (fields, methods) = match memberNames(file, block, target) { case Some(n) -> n; case None -> return res }
  for m in block.members {
    match m {
      case IMplFunc(fn) -> match implPreDecl(segs[segs.count - 1], target, block.target, fn, fields, methods) {
        case Some(d) -> res.add(d)
        case None -> ()
      }
      case _ -> ()
    }
  }
  res
}

/// `file` with the two entry points of every expandable `pub` function and `pub` record method appended. Each generated node takes a span of its
/// own that maps back to the function that caused it (D370), recorded in `origins`.
pub func expandEntries(file: in SourceFile, origins: in Map[String, Span]): SourceFile {
  val items: List[Item] = newList()
  var added = false
  for it in file.items {
    val public = match it.visibility { case Some(VisPub(_)) -> true; case _ -> false }
    val record = match it.kind {
      case IRecord(d) -> Some(value = d)
      case IExposedRec(d) -> Some(value = d)
      case _ -> None
    }
    val withMethods = match record {
      case Some(d) -> if public { withEntryMethods(file, d, origins) } else { None }
      case None -> None
    }
    match withMethods {
      case Some(d) -> {
        val kind = match it.kind { case IExposedRec(_) -> IExposedRec(decl = d); case _ -> IRecord(decl = d) }
        items.add(it.copy(kind = kind))
        added = true
      }
      case None -> items.add(it)
    }
  }
  for it in file.items {
    match it.kind {
      case IInterface(decl) -> {
        val isPublic = match it.visibility { case Some(VisPub(_)) -> true; case _ -> false }
        if isPublic {
          val batch: List[Item] = newList()
          for d in ifacePreDecls(decl) {
            batch.add(
              Item(docComments = newList(), annotations = newList(), visibility = None, kind = IFunc(decl = d), span = it.span)
            )
          }
          if batch.count > 0 {
            // Keeping source lines: a violated clause reports where it is declared.
            for g in respanGenerated(file, batch, it.span, origins, true) {
              items.add(g)
            }
            added = true
          }
        }
      }
      case IImpl(decl) -> {
        val batch: List[Item] = newList()
        for d in implPreDecls(file, decl) {
          batch.add(
            Item(docComments = newList(), annotations = newList(), visibility = None, kind = IFunc(decl = d), span = it.span)
          )
        }
        if batch.count > 0 {
          // Keeping source lines: a violated clause reports where it is declared.
          for g in respanGenerated(file, batch, it.span, origins, true) {
            items.add(g)
          }
          added = true
        }
      }
      case IFunc(decl) -> {
        val isPublic = match it.visibility { case Some(VisPub(_)) -> true; case _ -> false }
        if isPublic and expandable(decl) {
          val batch: List[Item] = newList()
          batch.add(
            Item(
              docComments = newList(),
              annotations = newList(),
              visibility = None,
              kind = IFunc(decl = preDecl(decl)),
              span = it.span
            )
          )
          batch.add(
            Item(
              docComments = newList(),
              annotations = newList(),
              visibility = None,
              kind = IFunc(decl = bodyDecl(decl)),
              span = it.span
            )
          )
          // Keeping source lines: a violated clause reports where it is declared.
          for g in respanGenerated(file, batch, it.span, origins, true) {
            items.add(g)
          }
          added = true
        }
      }
      case _ -> ()
    }
  }
  if added {
    file.copy(items = items)
  } else {
    file
  }
}
