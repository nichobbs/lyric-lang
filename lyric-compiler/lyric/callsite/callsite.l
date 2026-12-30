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
//! `@externTarget`), functions whose `requires:` mentions an `out` parameter, and members of types.
package Lyric.CallsiteExpand

import Std.Core
import Std.Collections
import Lyric.Lexer
import Lyric.Parser
import Lyric.Expand
import Lyric.ContractElaborator.{anyInBlock, anyInExpr}

/// The name of the precondition entry of `name`.
pub func preName(name: in String): String {
  "__lyric_pre_" + name
}

/// The name of the unchecked body entry of `name`.
pub func bodyName(name: in String): String {
  "__lyric_body_" + name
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

// A record's methods take the type's visibility; a method is split when it has a `self` receiver and its record is not
// generic.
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
  if isSome(decl.generics) {
    return None
  }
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
