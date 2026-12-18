//! mono_layout.l - Lyric.Tir.Mono: the members of a generic type that are instantiated per owner argument under the JVM policy (D1512).
//!
//! Under the functions-only policy a member of a generic type stays one erased member of its class, whose body sees the type's
//! parameters as `Object`.  A body that renders a parameter-typed value (`toString(self.value)`) cannot be lowered from that form: the
//! boxed value does not say whether it was an `Int` or a `UInt`, a `Char` or a `Byte`, so any runtime rendering would print an
//! unsigned or `Char` value wrongly.  Such a member (and a member that calls one at its own parameters, or a free generic that
//! renders) is a layout member: a call of it at closed owner arguments has an instance, a static function whose receiver is typed at
//! those arguments, and the erased member is kept only when erased code still calls it (`layoutDropSet`).
package Lyric.Tir.Mono

import Std.Core
import Std.Collections
import Std.String as Str
import Lyric.Lexer
import Lyric.Symbols
import Lyric.Tir
import Lyric.Tir.Build
import Lyric.Tir.Walk

/// A call in a body whose type arguments mention a generic parameter.
record ParamCall {
  sym: SymbolId
}

/// What a body does that matters here: whether it renders a parameter-typed value with the builtin `toString`, and which
/// functions it calls at type arguments that mention a parameter.
record BodyScan {
  renders: Bool
  calls: List[ParamCall]
}

/// Whether a call of `callee` is the builtin `toString` of a value whose type mentions a generic parameter.
func isParamRender(callee: in Callee, args: in List[TArg]): Bool {
  if args.count != 1 {
    return false
  }
  val name = match callee {
    case Intrinsic(op) -> match op { case IoBuiltin(n) -> n; case _ -> return false }
    case _ -> return false
  }
  if name != "toString" and not name.endsWith(".toString") {
    return false
  }
  match args[0] {
    case TArgIn(v) -> hasParam(v.ty)
    case _ -> false
  }
}

func scanBody(c: in MCtx, d: in TFnDecl): BodyScan {
  match mapGet(c.bodyScans, d.sym.id) {
    case Some(s) -> return s
    case None -> ()
  }
  val renders: List[Bool] = newList()
  val calls: List[ParamCall] = newList()
  match d.body {
    case Some(b) -> {
      val w = newWalker(
        { x: TExpr ->
          match x.kind {
            case XCall(callee, args) -> {
              if isParamRender(callee, args) {
                renders.add(true)
              }
              match callee {
                case Direct(sym, typeArgs) -> if anyParam(typeArgs) { calls.add(ParamCall(sym = sym)) }
                case _ -> ()
              }
              None
            }
            case _ -> None
          }
        },
        { x: TExpr -> x }
      )
      walkExpr(w, b)
    }
    case None -> ()
  }
  val res = BodyScan(renders = renders.count > 0, calls = calls)
  c.bodyScans.add(d.sym.id, res)
  res
}

/// Whether the erased body of `d` would need the layout of a type parameter's value: it renders one, or calls a function that
/// does at arguments that mention a parameter.
func needsLayout(c: in MCtx, d: in TFnDecl): Bool {
  match mapGet(c.layoutNeeds, d.sym.id) {
    case Some(v) -> return v
    case None -> ()
  }
  if c.layoutBusy.containsKey(d.sym.id) {
    return false
  }
  c.layoutBusy.add(d.sym.id, true)
  val scan = scanBody(c, d)
  var res = scan.renders
  for pc in scan.calls {
    if not res {
      match mapGet(c.decls, pc.sym.id) {
        case Some(g) -> if needsLayout(c, g) { res = true }
        case None -> ()
      }
    }
  }
  c.layoutNeeds.add(d.sym.id, res)
  res
}

/// Whether `d` is a layout member: a member of a generic type (not of an `impl`, which is reached through its interface and so
/// keeps its one erased form) whose erased body needs a parameter's layout.
func isLayoutMember(c: in MCtx, d: in TFnDecl): Bool {
  if not c.memberInstances or d.ownerParamCount == 0 or d.typeParams.count < d.ownerParamCount {
    return false
  }
  if Str.contains(symKey(c, d.sym), "::$impl") {
    return false
  }
  needsLayout(c, d)
}

/// Whether a call of `d` at `args` is instantiated under the JVM policy: `d` is a layout member and every argument is closed.
func instancesLayoutMember(c: in MCtx, d: in TFnDecl, args: in List[Ty]): Bool {
  if d.typeParams.count != args.count or anyParam(args) {
    return false
  }
  isLayoutMember(c, d)
}

/// The erased functions `d` reaches through calls at its own parameters, among the layout members `cands`: its direct calls, and those
/// of the free generics it calls (each is an erased instance at `d`'s parameters, D1360), looked through.
func reachedCandidates(
  c: in MCtx, d: in TFnDecl, cands: in Map[Int, Bool], seen: in Map[Int, Bool], found: in List[Int]
): Unit {
  if seen.containsKey(d.sym.id) {
    return
  }
  seen.add(d.sym.id, true)
  for pc in scanBody(c, d).calls {
    if cands.containsKey(pc.sym.id) {
      found.add(pc.sym.id)
    } else {
      match mapGet(c.decls, pc.sym.id) {
        case Some(g) -> if g.ownerParamCount == 0 and not isMemberFn(c, g) { reachedCandidates(c, g, cands, seen, found) }
        case None -> ()
      }
    }
  }
}

/// The layout members whose erased form nothing needs: those no erased function reaches (an erased function that is not itself a layout
/// member, or a layout member that one reaches, calls them at its own parameters).  Their erased bodies are not mapped, so no erased
/// instance is made for them, and the output holds the declaration without a body.  Empty when the policy is off or there is no
/// layout member.
func layoutDropSet(c: in MCtx, bundle: in List[PackageBuild]): Map[Int, Bool] {
  val cands: Map[Int, Bool] = newMap()
  if not c.memberInstances {
    return cands
  }
  for pb in bundle {
    for f in pb.pkg.funcs {
      if f.typeParams.count > 0 and isSome(f.body) and isLayoutMember(c, f) {
        cands.add(f.sym.id, true)
      }
    }
  }
  if mapKeys(cands).count == 0 {
    return cands
  }
  val kept: Map[Int, Bool] = newMap()
  val pending: List[Int] = newList()
  for pb in bundle {
    for f in pb.pkg.funcs {
      if f.typeParams.count > 0 and (f.ownerParamCount > 0 or isMemberFn(c, f)) and not cands.containsKey(f.sym.id) {
        val reached: List[Int] = newList()
        reachedCandidates(c, f, cands, newMap(), reached)
        for id in reached {
          if not kept.containsKey(id) {
            kept.add(id, true)
            pending.add(id)
          }
        }
      }
    }
  }
  var next = 0
  while next < pending.count {
    match mapGet(c.decls, pending[next]) {
      case Some(d) -> {
        val reached: List[Int] = newList()
        reachedCandidates(c, d, cands, newMap(), reached)
        for id in reached {
          if not kept.containsKey(id) {
            kept.add(id, true)
            pending.add(id)
          }
        }
      }
      case None -> ()
    }
    next = next + 1
  }
  val drop: Map[Int, Bool] = newMap()
  for id in mapKeys(cands) {
    if not kept.containsKey(id) {
      drop.add(id, true)
    }
  }
  drop
}

/// `d` as the output holds a layout member nothing needs erased: the signature, with no body and no clauses.
func droppedErasedMember(d: in TFnDecl): TFnDecl {
  d.copy(
    body = None,
    preconds = newList(),
    postconds = newList(),
    precondTexts = newList(),
    postcondTexts = newList(),
    invariants = newList(),
    invariantTexts = newList(),
    barrier = None,
    entryChecks = 0
  )
}
