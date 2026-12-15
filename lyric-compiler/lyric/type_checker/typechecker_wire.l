//! typechecker_wire.l - a wire's dependency cycle (T0235, D1443).
package Lyric.TypeChecker

import Std.Core
import Std.Collections
import Lyric.Lexer
import Lyric.Parser

// The members a wire initialiser reads by bare name.  A call head that names a `List`-typed member (a synthesised `contributes`
// collection, which shares its element type's name) is the element type's constructor, not a read of the collection.
func wireReads(e: in Expr, known: in Map[String, Bool], acc: in List[String]): Unit {
  match e.kind {
    case EPath(path) -> {
      if path.segments.count == 1 and known.containsKey(path.segments[0]) {
        acc.add(path.segments[0])
      }
    }
    case ECall(fn, args) -> {
      val skipFn = match fn.kind {
        case EPath(p) -> if p.segments.count == 1 {
          match mapGet(known, p.segments[0]) {
            case Some(callable) -> not callable
            case None -> false
          }
        } else {
          false
        }
        case _ -> false
      }
      if not skipFn {
        wireReads(fn, known, acc)
      }
      for a in args {
        match a {
          case CAPositional(x) -> wireReads(x, known, acc)
          case CANamed(_, v, _) -> wireReads(v, known, acc)
        }
      }
    }
    case EMember(r, _) -> wireReads(r, known, acc)
    case EList(xs) -> {
      for x in xs {
        wireReads(x, known, acc)
      }
    }
    case ETuple(xs) -> {
      for x in xs {
        wireReads(x, known, acc)
      }
    }
    case EBlock(b) -> wireBlockReads(b, known, acc)
    case EIf(c, t, el, _) -> {
      wireReads(c, known, acc)
      wireBranchReads(t, known, acc)
      match el {
        case Some(x) -> wireBranchReads(x, known, acc)
        case None -> ()
      }
    }
    case EParen(x) -> wireReads(x, known, acc)
    case EBinop(_, l, r) -> {
      wireReads(l, known, acc)
      wireReads(r, known, acc)
    }
    case EPrefix(_, x) -> wireReads(x, known, acc)
    case _ -> ()
  }
}

func wireBranchReads(b: in ExprOrBlock, known: in Map[String, Bool], acc: in List[String]): Unit {
  match b {
    case EOBExpr(x) -> wireReads(x, known, acc)
    case EOBBlock(blk) -> wireBlockReads(blk, known, acc)
  }
}

func wireBlockReads(b: in Block, known: in Map[String, Bool], acc: in List[String]): Unit {
  for s in b.statements {
    match s.kind {
      case SExpr(x) -> wireReads(x, known, acc)
      case SLocal(binding) -> match binding {
        case LBVal(_, _, init) -> wireReads(init, known, acc)
        case LBLet(_, _, init) -> wireReads(init, known, acc)
        case LBVar(_, _, io) -> match io {
          case Some(init) -> wireReads(init, known, acc)
          case None -> ()
        }
      }
      case SAssign(target, _, value) -> {
        wireReads(target, known, acc)
        wireReads(value, known, acc)
      }
      case SReturn(v) -> match v { case Some(x) -> wireReads(x, known, acc); case None -> () }
      case _ -> ()
    }
  }
}

/// One member of a wire as the cycle check sees it: its name, the span of its declaration, whether a read of its name can be a
/// call head, and its initialiser (none for `@provided`).
record WireNode {
  name: String
  span: Span
  callable: Bool
  init: Option[Expr]
}

func wireNodeOf(m: in WireMember): Option[WireNode] {
  match m {
    case WMSingleton(n, ty, ix, sp) -> Some(
      value = WireNode(
        name = n,
        span = sp,
        callable = not isListTypeExpr(ty),
        init = Some(value = ix)
      )
    )
    case WMLocal(n, ty, ix, sp) -> Some(
      value = WireNode(
        name = n,
        span = sp,
        callable = match ty {
          case Some(t) -> not isListTypeExpr(t)
          case None -> true
        },
        init = Some(value = ix)
      )
    )
    case WMScoped(_, n, ty, ix, sp) -> Some(
      value = WireNode(
        name = n,
        span = sp,
        callable = not isListTypeExpr(ty),
        init = Some(value = ix)
      )
    )
    case WMBind(iface, provider, sp) -> Some(
      value = WireNode(
        name = wireBindName(iface),
        span = sp,
        callable = true,
        init = Some(value = provider)
      )
    )
    case WMProvided(n, _, sp) -> Some(value = WireNode(name = n, span = sp, callable = true, init = None))
    case _ -> None
  }
}

func isListTypeExpr(t: in TypeExpr): Bool {
  match t.kind {
    case TGenericApp(head, _) -> head.segments[head.segments.count - 1] == "List"
    case _ -> false
  }
}

/// A cycle among the members' reads of each other, as the names along it with the first repeated at the end (`a`, `b`, `a`), or
/// none.  A member's read of its own name is not an edge (it is the name of a value being built, as before this check).
func wireCycle(nodes: in List[WireNode]): Option[List[String]] {
  val known: Map[String, Bool] = newMap()
  for n in nodes {
    if not known.containsKey(n.name) {
      known.add(n.name, n.callable)
    }
  }
  val deps: Map[String, List[String]] = newMap()
  for n in nodes {
    val ds: List[String] = newList()
    match n.init {
      case Some(ix) -> {
        val raw: List[String] = newList()
        wireReads(ix, known, raw)
        for r in raw {
          if r != n.name {
            ds.add(r)
          }
        }
      }
      case None -> ()
    }
    if not deps.containsKey(n.name) {
      deps.add(n.name, ds)
    }
  }
  // 0 or absent: unvisited; 1: on the path; 2: done.
  val state: Map[String, Int] = newMap()
  val path: List[String] = newList()
  for n in nodes {
    match wireVisit(n.name, deps, state, path) {
      case Some(c) -> return Some(value = c)
      case None -> ()
    }
  }
  None
}

func wireVisit(
  name: in String, deps: in Map[String, List[String]], state: in Map[String, Int], path: in List[String]
): Option[List[String]] {
  val st = match mapGet(state, name) { case Some(s) -> s; case None -> 0 }
  if st == 2 {
    return None
  }
  if st == 1 {
    val cyc: List[String] = newList()
    var from = 0
    var i = 0
    while i < path.count {
      if path[i] == name {
        from = i
      }
      i = i + 1
    }
    i = from
    while i < path.count {
      cyc.add(path[i])
      i = i + 1
    }
    cyc.add(name)
    return Some(value = cyc)
  }
  state.add(name, 1)
  path.add(name)
  match mapGet(deps, name) {
    case Some(ds) -> {
      for d in ds {
        match wireVisit(d, deps, state, path) {
          case Some(c) -> return Some(value = c)
          case None -> ()
        }
      }
    }
    case None -> ()
  }
  path.removeAt(path.count - 1)
  state.remove(name)
  state.add(name, 2)
  None
}

/// T0235: the members of `decl` read each other in a cycle, so there is no order in which `bootstrap` can build them.  Reported at
/// the first member of the cycle.
pub func checkWireCycle(diag: in List[Diagnostic], decl: in WireDecl): Unit {
  val nodes: List[WireNode] = newList()
  for m in decl.members {
    match wireNodeOf(m) {
      case Some(n) -> nodes.add(n)
      case None -> ()
    }
  }
  match wireCycle(nodes) {
    case Some(c) -> {
      var sp = decl.span
      for n in nodes {
        if n.name == c[0] {
          sp = n.span
        }
      }
      var shown = c[0]
      var i = 1
      while i < c.count {
        shown = shown + " -> " + c[i]
        i = i + 1
      }
      diag.add(
        errorDiagnostic(
          "T0235",
          "wire '" + decl.name + "' has a dependency cycle: " + shown +
            "; a binding's initialiser reads another binding that, in turn, reads it, so `bootstrap` has no order to build them in",
          sp
        )
      )
    }
    case None -> ()
  }
}
