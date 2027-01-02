//! callsite_caller.l - the caller's position for `call.caller` (docs/26 §4.3, D1720).
//!
//! `Lyric.Weaver` gives a function whose aspects read `call.caller` the entry `__lyric_at_<f>(file, line, column,
//! args..)`, and `<f>` forwards to it with no position.  A direct call of `<f>` is redirected to the entry with the
//! position of the call; a call through a function value or an interface reaches `<f>` and has none.
package Lyric.Tir.Callsite

import Std.Core
import Std.Collections
import Std.Path as Path
import Lyric.Symbols
import Lyric.Tir
import Lyric.Tir.Build
import Lyric.CallsiteExpand

// Whether the simple name `name` is an entry that takes the caller's position.
func isCallerName(name: in String): Bool {
  val leaf = leafName(name)
  // A dot-named function is `T.m`, or `T::m!fn` as a method of `T`.
  val member = match leaf.indexOf(".") {
    case Some(at) -> leaf.substring(at + 1, leaf.length - at - 1)
    case None -> leaf
  }
  member.startsWith(callerName(""))
}

// The name of the position-taking entry of the function named `name`.
func entryNameOf(name: in String): String {
  val mark = dottedSegmentMark()
  match name.indexOf("::") {
    case Some(at) -> if name.endsWith(mark) {
      name.substring(0, at + 2) + callerName(name.substring(at + 2, name.length - at - 2 - mark.length)) + mark
    } else {
      callerName(name)
    }
    case None -> callerName(name)
  }
}

// The entry, if any, that a direct call of the symbol of each key takes the position to: a function with an entry,
// and the unchecked body `__lyric_body_<f>` a precondition rewrite calls instead of it.
func collectCallerEntries(it: in DefPathInterner, pkgs: in List[PackageBuild]): Map[Int, TSymEntry] {
  val res: Map[Int, TSymEntry] = newMap()
  for pb in pkgs {
    val entries: List[TFnDecl] = newList()
    val others: List[TFnDecl] = newList()
    for f in pb.pkg.funcs {
      match simpleName(it, f.sym) {
        case Some(n) -> if isCallerName(n) { entries.add(f) } else { others.add(f) }
        case None -> ()
      }
    }
    if entries.count == 0 {
      continue
    }
    for f in others {
      val name = match simpleName(it, f.sym) { case Some(n) -> n; case None -> continue }
      val leaf = leafName(name)
      val plain = if leaf.startsWith(bodyName("")) {
        ownerPart(name) + leaf.substring(bodyName("").length, leaf.length - bodyName("").length)
      } else {
        name
      }
      match helperOf(it, entries, entryNameOf(plain), f, f.params, 3) {
        case Some(found) -> match symEntryOf(pb, found.sym) {
          case Some(entry) -> res.add(f.sym.id, entry)
          case None -> ()
        }
        case None -> ()
      }
    }
  }
  res
}

// The entry of a compiled library's function, from its interface: the function's own signature, with the position
// ahead of it.  A generic function's entry is generic too, and the redirect keeps the call's type arguments.
func restoredCallerEntry(
  c: in Ctx,
  it: in DefPathInterner,
  restored: in Restored,
  symbols: in Map[Int, TSymEntry],
  sym: in SymbolId,
): Option[TSymEntry] {
  val pkg = packageOf(it, sym)
  if pkg == c.pkg[0] {
    return None
  }
  val name = match simpleName(it, sym) { case Some(n) -> n; case None -> return None }
  // A dot-named function `T.m` is `T::m!fn` here, and its entry `T::__lyric_at_m!fn`; a record's own method has
  // no position-taking entry.
  val dot = match name.indexOf("::") {
    case Some(at) -> if name.endsWith(dottedSegmentMark()) { Some(value = at) } else { return None }
    case None -> None
  }
  val leaf = leafName(name)
  val plain = if leaf.startsWith(bodyName("")) {
    ownerPart(name) + leaf.substring(bodyName("").length, leaf.length - bodyName("").length)
  } else {
    name
  }
  val sig = match mapGet(symbols, sym.id) {
    case Some(e) -> match e.sig { case Some(s) -> s; case None -> return None }
    case None -> return None
  }
  val params: List[TParamTy] = newList()
  params.add(TParamTy(mode = TMIn, ty = tyString()))
  params.add(TParamTy(mode = TMIn, ty = tyInt()))
  params.add(TParamTy(mode = TMIn, ty = tyInt()))
  for p in sig.params {
    params.add(p)
  }
  val entryName = entryNameOf(plain)
  // The interface declares a dot-named function `T.m` as the method `m` of `T`.
  val listed = match dot {
    case Some(_) -> None
    case None -> match entryName.indexOf(".") {
      case Some(at) -> Some(
        value = entryName.substring(0, at) + "::" +
          entryName.substring(at + 1, entryName.length - at - 1) +
          dottedSegmentMark()
      )
      case None -> None
    }
  }
  restoredEntry(it, restored, pkg, entryName, sig.typeParamCount, params, sig.ret, sig.isAsync, listed)
}

// The arguments that carry the position of `e`: the file's name (no directory, so a build does not depend on where it
// ran), line and column.
func callerArgs(c: in Ctx, e: in TExpr): List[TArg] {
  val at = e.span.startPos
  val file = if at.fileId >= 0 and at.fileId < c.files.count { Path.basename(c.files[at.fileId]) } else { "?" }
  val res: List[TArg] = newList()
  res.add(TArgIn(value = TExpr(id = node(c), ty = tyString(), span = e.span, kind = XLit(lit = TLString(text = file)))))
  res.add(
    TArgIn(value = TExpr(id = node(c), ty = tyInt(), span = e.span, kind = XLit(lit = TLInt(value = at.line.toLong()))))
  )
  res.add(
    TArgIn(
      value = TExpr(id = node(c), ty = tyInt(), span = e.span, kind = XLit(lit = TLInt(value = at.column.toLong())))
    )
  )
  res
}

// A direct call of a function with an entry, made to the entry with the position of the call.
func redirectCaller(
  c: in Ctx,
  it: in DefPathInterner,
  entries: in Map[Int, TSymEntry],
  restored: in Restored,
  symbols: in Map[Int, TSymEntry],
  e: in TExpr,
): TExpr {
  match e.kind {
    case XCall(callee, args) -> match callee {
      case Direct(sym, typeArgs) -> {
        val entry = match mapGet(entries, sym.id) {
          case Some(x) -> x
          case None -> match restoredCallerEntry(c, it, restored, symbols, sym) {
            case Some(x) -> x
            case None -> return e
          }
        }
        val all = callerArgs(c, e)
        for a in args {
          all.add(a)
        }
        addUsed(c, entry)
        e.copy(kind = XCall(callee = Direct(sym = entry.sym, typeArgs = typeArgs), args = all))
      }
      case _ -> e
    }
    case _ -> e
  }
}
