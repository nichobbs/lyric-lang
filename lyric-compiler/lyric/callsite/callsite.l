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
import Lyric.ContractElaborator.{anyInBlock, anyInExpr, mapExpr}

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

// The receiver parameter of an interface method's precondition entry: `self` is typed as `Self` in a top-level
// function, so the entry takes the interface value under this name.
val ifaceSelf: String = "__lyric_self"

func mentionsSelfType(te: in TypeExpr): Bool {
  match te.kind {
    case TSelf -> true
    case TRef(path) -> path.segments.count == 1 and path.segments[0] == "Self"
    case TSlice(elt) -> mentionsSelfType(elt)
    case TArray(_, elt) -> mentionsSelfType(elt)
    case TNullable(inner) -> mentionsSelfType(inner)
    case TParen(inner) -> mentionsSelfType(inner)
    case TTuple(types) -> {
      for t in types {
        if mentionsSelfType(t) {
          return true
        }
      }
      false
    }
    case TGenericApp(_, args) -> {
      for a in args {
        match a {
          case TAType(t) -> if mentionsSelfType(t) { return true }
          case TAValue(_) -> ()
        }
      }
      false
    }
    case TFunction(ps, ret) -> {
      for t in ps {
        if mentionsSelfType(t) {
          return true
        }
      }
      mentionsSelfType(ret)
    }
    case _ -> false
  }
}

func memberName(m: in InterfaceMember): String {
  match m {
    case IMSig(sig) -> sig.name
    case IMFunc(fn) -> fn.name
    case IMAssoc(a) -> a.name
  }
}

// Whether `clause` calls a method of the interface the entry cannot: bare (the call means one on `self`, which the entry
// cannot write), or through `self` and not `@pure`, which a function's clause may not (T0133).
func callsUnusableMember(clause: in Expr, members: in List[String], pureMembers: in List[String]): Bool {
  anyInExpr(
    clause,
    { e: Expr ->
      match e.kind {
        case ECall(callee, _) -> match callee.kind {
          case EPath(path) -> path.segments.count == 1 and members.contains(path.segments[0])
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

// The precondition entry of the signature `sig` of the interface `iface`, or `None` when it cannot be written as a
// function over the interface value (a `Self` type, type parameters, a bare call of a sibling method).
func ifacePreDecl(
  iface: in String, sig: in FunctionSig, members: in List[String], pureMembers: in List[String]
): Option[FunctionDecl] {
  if isSome(sig.generics) or sig.params.count == 0 or sig.params[0].name != "self" {
    return None
  }
  val params: List[Param] = newList()
  var i = 0
  while i < sig.params.count {
    val p = sig.params[i]
    if i == 0 {
      val segs: List[String] = newList()
      segs.add(iface)
      val ty = TypeExpr(kind = TRef(path = ModulePath(segments = segs, span = p.ty.span)), span = p.ty.span)
      params.add(p.copy(name = ifaceSelf, ty = ty, mode = PMIn, modeExplicit = false))
    } else {
      if mentionsSelfType(p.ty) {
        return None
      }
      params.add(p)
    }
    i = i + 1
  }
  val clauses: List[ContractClause] = newList()
  for c in sig.contracts {
    match c {
      case CCRequires(clause, sp) -> {
        if mentionsOutParam(sig.params, clause) or callsUnusableMember(clause, members, pureMembers) {
          return None
        }
        clauses.add(CCRequires(expr = mapExpr(clause, { x: Expr -> selfAsParam(x) }), span = sp))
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
    generics = None,
    params = params,
    ret = None,
    whereClause = None,
    contracts = clauses,
    body = None,
    span = sig.span
  )
  Some(value = preDecl(decl).copy(name = ifacePreName(iface, sig.name)))
}

// The precondition entries of the methods of the interface `decl`.
func ifacePreDecls(decl: in InterfaceDecl): List[FunctionDecl] {
  val res: List[FunctionDecl] = newList()
  if isSome(decl.generics) {
    return res
  }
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
      case Some(s) -> match ifacePreDecl(decl.name, s, names, pure) { case Some(d) -> res.add(d); case None -> () }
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
  file: in SourceFile, fn: in FunctionDecl, base: in Int, at: in Span, origins: in Map[String, Span]
): List[FunctionDecl] {
  val batch: List[Item] = newList()
  for d in [preDecl(fn), bodyDecl(fn)] {
    batch.add(
      Item(docComments = newList(), annotations = newList(), visibility = None, kind = IFunc(decl = d), span = at)
    )
  }
  val res: List[FunctionDecl] = newList()
  // Keeping source lines: a violated clause reports where it is declared.
  for g in respanGenerated(file, batch, base, at, origins, true) {
    match g.kind {
      case IFunc(d) -> res.add(d)
      case _ -> ()
    }
  }
  res
}

func withEntryMethods(
  file: in SourceFile, decl: in RecordDecl, base: in Int, origins: in Map[String, Span]
): Option[RecordDecl] {
  val members: List[RecordMember] = newList()
  var added = false
  for m in decl.members {
    members.add(m)
  }
  for m in decl.members {
    match m {
      case RMFunc(fn) -> if splittableMethod(fn) {
        for d in entryDecls(file, fn, base, fn.span, origins) {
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

/// `file` with the two entry points of every expandable `pub` function and `pub` record method appended. Each generated node takes a span of its
/// own that maps back to the function that caused it (D370), recorded in `origins`.
pub func expandEntries(file: in SourceFile, origins: in Map[String, Span]): SourceFile {
  val items: List[Item] = newList()
  var added = false
  val base = generatedSpanBase(file)
  for it in file.items {
    val public = match it.visibility { case Some(VisPub(_)) -> true; case _ -> false }
    val record = match it.kind {
      case IRecord(d) -> Some(value = d)
      case IExposedRec(d) -> Some(value = d)
      case _ -> None
    }
    val withMethods = match record {
      case Some(d) -> if public { withEntryMethods(file, d, base, origins) } else { None }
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
            for g in respanGenerated(file, batch, base, it.span, origins, true) {
              items.add(g)
            }
            added = true
          }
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
          for g in respanGenerated(file, batch, base, it.span, origins, true) {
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
