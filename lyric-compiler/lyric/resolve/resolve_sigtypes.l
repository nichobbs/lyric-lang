//! The canonical spelling of signature types (D1637).
//!
//! A function's `DefPath` carries its parameter types as spelled, an `impl`'s its interface and target, and a
//! consumer of a package interface reads those spellings back.  A spelling through an import alias or a
//! renamed import means nothing outside the file that wrote it, so the types that identify a declaration are
//! spelled by the package path they name.  Paths written any other way stay as written.
package Lyric.Resolve

import Std.Core
import Std.Collections
import Lyric.Lexer
import Lyric.Parser

// The heads of one file's imports: an alias or a bare import's last segment, and the local name of a rename,
// each with the segments it stands for.
record SigHeads {
  aliases: Map[String, String]
  renames: Map[String, String]
}

func sigHeadsOf(imports: in List[ImportDecl]): SigHeads {
  val res = SigHeads(aliases = newMap(), renames = newMap())
  for h in importHeads(imports) {
    if not res.aliases.containsKey(h.head) {
      res.aliases.add(h.head, h.target)
    }
  }
  for r in importRenames(imports) {
    if not res.renames.containsKey(r.local) {
      res.renames.add(r.local, r.pkg + "." + r.name)
    }
  }
  res
}

// The heads every file that binds them agrees on: what a synthesised declaration, which lies in no file, reads.
func agreedHeads(perFile: in List[SigHeads]): SigHeads {
  val res = SigHeads(aliases = newMap(), renames = newMap())
  val clashes: Map[String, Bool] = newMap()
  for h in perFile {
    for k in mapKeys(h.aliases) {
      addAgreed(res.aliases, clashes, k, unwrapOr(mapGet(h.aliases, k), ""))
    }
    for k in mapKeys(h.renames) {
      addAgreed(res.renames, clashes, k, unwrapOr(mapGet(h.renames, k), ""))
    }
  }
  res
}

func addAgreed(into: in Map[String, String], clashes: in Map[String, Bool], key: in String, target: in String): Unit {
  if clashes.containsKey(key) {
    return
  }
  match mapGet(into, key) {
    case Some(prev) -> if prev != target { into.remove(key); clashes.add(key, true) }
    case None -> into.add(key, target)
  }
}

func sigPath(h: in SigHeads, p: in ModulePath): ModulePath {
  if p.segments.count == 0 {
    return p
  }
  val found = if p.segments.count >= 2 and h.aliases.containsKey(p.segments[0]) {
    mapGet(h.aliases, p.segments[0])
  } else {
    mapGet(h.renames, p.segments[0])
  }
  match found {
    case None -> p
    case Some(target) -> {
      val segs = splitPackage(target)
      var i = 1
      while i < p.segments.count {
        segs.add(p.segments[i])
        i = i + 1
      }
      ModulePath(segments = segs, span = p.span)
    }
  }
}

func sigTypeArgs(h: in SigHeads, args: in List[TypeArg]): List[TypeArg] {
  val res: List[TypeArg] = newList()
  for a in args {
    match a {
      case TAType(t) -> res.add(TAType(ty = sigType(h, t)))
      case TAValue(e) -> res.add(TAValue(expr = e))
    }
  }
  res
}

func sigTypes(h: in SigHeads, ts: in List[TypeExpr]): List[TypeExpr] {
  val res: List[TypeExpr] = newList()
  for t in ts {
    res.add(sigType(h, t))
  }
  res
}

func sigType(h: in SigHeads, te: in TypeExpr): TypeExpr {
  val kind = match te.kind {
    case TRef(path) -> TRef(path = sigPath(h, path))
    case TGenericApp(head, args) -> TGenericApp(head = sigPath(h, head), args = sigTypeArgs(h, args))
    case TArray(size, element) -> {
      val sz = match size { case TAType(t) -> TAType(ty = sigType(h, t)); case TAValue(e) -> TAValue(expr = e) }
      TArray(size = sz, element = sigType(h, element))
    }
    case TSlice(element) -> TSlice(element = sigType(h, element))
    case TRefined(underlying, range) -> TRefined(underlying = sigPath(h, underlying), range = range)
    case TTuple(types) -> TTuple(types = sigTypes(h, types))
    case TNullable(inner) -> TNullable(inner = sigType(h, inner))
    case TFunction(ps, ret) -> TFunction(parameters = sigTypes(h, ps), retTy = sigType(h, ret))
    case TParen(inner) -> TParen(inner = sigType(h, inner))
    case TUnit -> TUnit
    case TSelf -> TSelf
    case TNever -> TNever
    case TError -> TError
  }
  TypeExpr(kind = kind, span = te.span)
}

// A `where` bound names its interface by the same path, which later passes read off the declaration.
func sigWhere(h: in SigHeads, wc: in Option[WhereClause]): Option[WhereClause] {
  match wc {
    case None -> None
    case Some(w) -> {
      val bounds: List[WhereBound] = newList()
      for b in w.bounds {
        val cs: List[ConstraintRef] = newList()
        for c in b.constraints {
          cs.add(c.copy(head = sigPath(h, c.head), args = sigTypeArgs(h, c.args)))
        }
        bounds.add(b.copy(constraints = cs))
      }
      Some(value = w.copy(bounds = bounds))
    }
  }
}

func sigParams(h: in SigHeads, ps: in List[Param]): List[Param] {
  val res: List[Param] = newList()
  for p in ps {
    res.add(p.copy(ty = sigType(h, p.ty)))
  }
  res
}

func sigFunc(h: in SigHeads, fn: in FunctionDecl): FunctionDecl =
  fn.copy(params = sigParams(h, fn.params), whereClause = sigWhere(h, fn.whereClause))

func sigFuncSig(h: in SigHeads, sig: in FunctionSig): FunctionSig =
  sig.copy(params = sigParams(h, sig.params), whereClause = sigWhere(h, sig.whereClause))

func sigRecord(h: in SigHeads, d: in RecordDecl): RecordDecl {
  val ms: List[RecordMember] = newList()
  for m in d.members {
    match m {
      case RMFunc(fn) -> ms.add(RMFunc(fn = sigFunc(h, fn)))
      case other -> ms.add(other)
    }
  }
  d.copy(members = ms, whereClause = sigWhere(h, d.whereClause))
}

func sigItemKind(h: in SigHeads, kind: in ItemKind): ItemKind {
  match kind {
    case IFunc(fn) -> IFunc(decl = sigFunc(h, fn))
    case IExternFunc(d) -> IExternFunc(decl = d.copy(params = sigParams(h, d.params)))
    case IRecord(d) -> IRecord(decl = sigRecord(h, d))
    case IExposedRec(d) -> IExposedRec(decl = sigRecord(h, d))
    case IProtected(d) -> {
      val ms: List[ProtectedMember] = newList()
      for m in d.members {
        match m {
          case PMEntry(e) -> ms.add(PMEntry(entryDecl = e.copy(params = sigParams(h, e.params))))
          case PMFunc(fn) -> ms.add(PMFunc(fn = sigFunc(h, fn)))
          case other -> ms.add(other)
        }
      }
      IProtected(decl = d.copy(members = ms, whereClause = sigWhere(h, d.whereClause)))
    }
    case IInterface(d) -> {
      val ms: List[InterfaceMember] = newList()
      for m in d.members {
        match m {
          case IMSig(sig) -> ms.add(IMSig(sig = sigFuncSig(h, sig)))
          case IMFunc(fn) -> ms.add(IMFunc(fn = sigFunc(h, fn)))
          case other -> ms.add(other)
        }
      }
      IInterface(decl = d.copy(members = ms, whereClause = sigWhere(h, d.whereClause)))
    }
    case IImpl(d) -> {
      val ms: List[ImplMember] = newList()
      for m in d.members {
        match m {
          case IMplFunc(fn) -> ms.add(IMplFunc(fn = sigFunc(h, fn)))
          case other -> ms.add(other)
        }
      }
      val iface = d.iface.copy(head = sigPath(h, d.iface.head), args = sigTypeArgs(h, d.iface.args))
      IImpl(
        decl = d.copy(iface = iface, target = sigType(h, d.target), members = ms, whereClause = sigWhere(h, d.whereClause))
      )
    }
    case IExtern(d) -> {
      val ms: List[ExternMemberDecl] = newList()
      for m in d.members {
        match m.kind {
          case EMSig(sig) -> ms.add(m.copy(kind = EMSig(sig = sigFuncSig(h, sig))))
          case _ -> ms.add(m)
        }
      }
      IExtern(decl = d.copy(members = ms))
    }
    case IUnion(d) -> IUnion(decl = d.copy(whereClause = sigWhere(h, d.whereClause)))
    case IOpaque(d) -> IOpaque(decl = d.copy(whereClause = sigWhere(h, d.whereClause)))
    case other -> other
  }
}

/// `file` with the types that identify its declarations (parameter types, the interface and target of an
/// `impl`, and `where` bounds) spelled by the package path each import head names, by the imports of the declaring file (D1637).
/// Run before anything reads a `DefPath` off the file.
pub func canonicalSignatureTypes(file: in SourceFile): SourceFile {
  val perFile: List[SigHeads] = newList()
  if file.files.count < 2 {
    perFile.add(sigHeadsOf(file.imports))
  } else {
    for h in file.files {
      perFile.add(sigHeadsOf(h.imports))
    }
  }
  val agreed = if file.files.count < 2 { perFile[0] } else { agreedHeads(perFile) }
  var bound = agreed.aliases.count + agreed.renames.count
  for h in perFile {
    bound = bound + h.aliases.count + h.renames.count
  }
  if bound == 0 {
    return file
  }
  val items: List[Item] = newList()
  for it in file.items {
    val sp = it.span
    val fid = sp.startPos.fileId
    val heads = if file.files.count < 2 {
      agreed
    } else if sp.startPos.line == 0 or sp.startPos.offset == sp.endPos.offset or fid < 0 or fid >= perFile.count {
      agreed
    } else {
      perFile[fid]
    }
    items.add(it.copy(kind = sigItemKind(heads, it.kind)))
  }
  file.copy(items = items)
}
