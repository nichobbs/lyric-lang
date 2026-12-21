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

/// Whether a scalar's layout meaning differs from its runtime carrier's: a `UInt` is a CLR `int` and a JVM `int`, a `ULong` a `long`,
/// a `Char` an `int` or `char` and a `Byte` a signed byte there, so a generic type over it cannot be told apart from the one over the
/// carrier by its runtime class (D1525).
func isDivergentPrim(k: in TPrimKind): Bool {
  match k {
    case TPUInt -> true
    case TPULong -> true
    case TPChar -> true
    case TPByte -> true
    case _ -> false
  }
}

/// Whether `t` holds a scalar of `isDivergentPrim` anywhere a runtime class does not tell it from its carrier: itself, a tuple, array,
/// slice, nullable, host or generic application holding one.  An instance of a generic type is a class of its own.
func divergentTy(t: in Ty): Bool {
  match t {
    case TPrim(k) -> isDivergentPrim(k)
    case TTuple(xs) -> divergentTys(xs)
    case TNullable(i) -> divergentTy(i)
    case TArray(_, e) -> divergentTy(e)
    case TSlice(e) -> divergentTy(e)
    case TNamed(_, args) -> divergentTys(args)
    case TRefined(u, _, _, _, _, _) -> divergentTy(u)
    case TExtern(h) -> divergentTys(h.args)
    case _ -> false
  }
}

func divergentTys(xs: in List[Ty]): Bool {
  for x in xs {
    if divergentTy(x) {
      return true
    }
  }
  false
}

/// The key of the type a member declaration `key` belongs to: the head of the key (up to its parameter list) without the member's own name.
func memberOwnerKey(key: in String): Option[String] {
  val headEnd = match Str.indexOf(key, "(") { case Some(p) -> p; case None -> key.length }
  val h = Str.substring(key, 0, headEnd)
  var last = -1
  var i = 0
  while i + 1 < h.length {
    if h.substring(i, 2) == "::" {
      last = i
    }
    i = i + 1
  }
  if last <= 0 {
    return None
  }
  Some(value = Str.substring(h, 0, last))
}

/// The generic type each member of the bundle belongs to: a member of an `impl` block to the block's target, any other member to the type
/// its key names.  Filled once.
func ensureMemberOwners(c: in MCtx): Unit {
  if c.memberOwnersDone[0] {
    return
  }
  c.memberOwnersDone[0] = true
  for im in c.implDecls {
    match im.target {
      case TNamed(tsym, _) -> {
        for m in im.members {
          c.memberOwners.add(m.id, tsym)
          c.memberImpls.add(m.id, im)
        }
      }
      case _ -> ()
    }
  }
  for id in mapKeys(c.decls) {
    if not c.memberOwners.containsKey(id) {
      match mapGet(c.decls, id) {
        case Some(d) -> if d.ownerParamCount > 0 {
          match memberOwnerKey(symKey(c, d.sym)) {
            case Some(ownerKey) -> {
              val sym = internDefPathKey(c.interner, ownerKey)
              if c.entries.containsKey(sym.id) {
                c.memberOwners.add(id, sym)
              }
            }
            case None -> ()
          }
        }
        case None -> ()
      }
    }
  }
}

/// Whether `t` mentions an application of a layout-sensitive type at arguments that mention a parameter: a type whose erased form holds
/// one cannot say which class it holds.
func mentionsSensitiveOpen(c: in MCtx, t: in Ty): Bool {
  match t {
    case TPrim(_) -> false
    case TTuple(xs) -> anyMentionsSensitive(c, xs)
    case TNullable(i) -> mentionsSensitiveOpen(c, i)
    case TFunc(ps, r, _) -> {
      for p in ps {
        if mentionsSensitiveOpen(c, p.ty) {
          return true
        }
      }
      mentionsSensitiveOpen(c, r)
    }
    case TArray(_, e) -> mentionsSensitiveOpen(c, e)
    case TSlice(e) -> mentionsSensitiveOpen(c, e)
    case TNamed(sym, args) -> (args.count > 0 and anyParam(args) and c.layoutTypes.containsKey(sym.id)) or
      anyMentionsSensitive(c, args)
    case TRefined(u, _, _, _, _, _) -> mentionsSensitiveOpen(c, u)
    case TExtern(h) -> anyMentionsSensitive(c, h.args)
    case _ -> false
  }
}

func anyMentionsSensitive(c: in MCtx, xs: in List[Ty]): Bool {
  for x in xs {
    if mentionsSensitiveOpen(c, x) {
      return true
    }
  }
  false
}

/// Whether the member `d` (or its signature) mentions a sensitive type at open arguments.
func memberMentionsSensitive(c: in MCtx, d: in TFnDecl): Bool {
  for p in d.params {
    if mentionsSensitiveOpen(c, p.local.ty) {
      return true
    }
  }
  if mentionsSensitiveOpen(c, d.ret) {
    return true
  }
  val found: List[Bool] = newList()
  match d.body {
    case Some(b) -> {
      val w = newWalker({ x: TExpr -> if mentionsSensitiveOpen(c, x.ty) { found.add(true) }; None }, { x: TExpr -> x })
      walkExpr(w, b)
    }
    case None -> ()
  }
  found.count > 0
}

/// Whether the generic type `sym`'s declaration holds a field of a sensitive type at open arguments.
func fieldsMentionSensitive(c: in MCtx, sym: in SymbolId): Bool {
  match mapGet(c.entries, sym.id) {
    case Some(en) -> {
      for f in en.fields {
        if mentionsSensitiveOpen(c, f.ty) {
          return true
        }
      }
    }
    case None -> ()
  }
  match mapGet(c.cases, sym.id) {
    case Some(cs) -> {
      for cs1 in cs {
        match mapGet(c.entries, cs1.id) {
          case Some(ce) -> {
            for f in ce.fields {
              if mentionsSensitiveOpen(c, f.ty) {
                return true
              }
            }
          }
          case None -> ()
        }
      }
    }
    case None -> ()
  }
  false
}

/// The layout-sensitive generic types of the bundle (D1525): a generic record or union is sensitive when one of its members, an `impl`
/// member included, renders a parameter-typed value or calls one that does (`needsLayout`), or when a field, a member's signature or a
/// member's body holds an application of a sensitive type at arguments that mention its parameter (the erased form could not say
/// which class).  Computed once, to a fixpoint.
func ensureLayoutTypes(c: in MCtx): Unit {
  if c.layoutTypesDone[0] {
    return
  }
  c.layoutTypesDone[0] = true
  ensureMemberOwners(c)
  val members: Map[Int, List[TFnDecl]] = newMap()
  for id in mapKeys(c.decls) {
    match mapGet(c.decls, id) {
      case Some(d) -> match mapGet(c.memberOwners, id) {
        case Some(owner) -> {
          val cur = match mapGet(members, owner.id) { case Some(l) -> l; case None -> newList() }
          if not members.containsKey(owner.id) {
            members.add(owner.id, cur)
          }
          cur.add(d)
        }
        case None -> ()
      }
      case None -> ()
    }
  }
  val genericTypes: List[SymbolId] = newList()
  for id in mapKeys(c.entries) {
    match mapGet(c.entries, id) {
      case Some(en) -> if isGenericTypeEntry(en) { genericTypes.add(en.sym) }
      case None -> ()
    }
  }
  for g in genericTypes {
    match mapGet(members, g.id) {
      case Some(ms) -> {
        for d in ms {
          if needsLayout(c, d) and not c.layoutTypes.containsKey(g.id) {
            c.layoutTypes.add(g.id, true)
          }
        }
      }
      case None -> ()
    }
  }
  for g in genericTypes {
    if c.restoredSensitive.containsKey(symKey(c, g)) and not c.layoutTypes.containsKey(g.id) {
      c.layoutTypes.add(g.id, true)
    }
  }
  var changed = true
  while changed {
    changed = false
    for g in genericTypes {
      if not c.layoutTypes.containsKey(g.id) {
        var hit = fieldsMentionSensitive(c, g)
        if not hit {
          match mapGet(members, g.id) {
            case Some(ms) -> {
              for d in ms {
                if not hit and memberMentionsSensitive(c, d) {
                  hit = true
                }
              }
            }
            case None -> ()
          }
        }
        if hit {
          c.layoutTypes.add(g.id, true)
          changed = true
        }
      }
    }
  }
}

/// Whether the application of the generic type `sym` at the closed arguments `args` is a type of its own (D1525): the policy is on, the type
/// is layout-sensitive, and an argument has a layout its runtime carrier does not tell.
func layoutInstanceAt(c: in MCtx, sym: in SymbolId, args: in List[Ty]): Bool {
  if not c.layoutInstances or args.count == 0 or anyParam(args) or not divergentTys(args) {
    return false
  }
  if not c.layoutUnions and c.cases.containsKey(sym.id) {
    return false
  }
  ensureLayoutTypes(c)
  c.layoutTypes.containsKey(sym.id)
}

/// The first `n` of `xs`.
func firstTys(xs: in List[Ty], n: in Int): List[Ty] {
  val res: List[Ty] = newList()
  var i = 0
  while i < n and i < xs.count {
    res.add(xs[i])
    i = i + 1
  }
  res
}

/// The arguments of the application a member's owner arguments `ownerArgs` stand for: the type's own arguments for a member of the type, the
/// target's arguments with the impl block's parameters replaced for a member of an `impl`.
func memberAppArgs(c: in MCtx, d: in TFnDecl, ownerArgs: in List[Ty]): List[Ty] {
  match mapGet(c.memberImpls, d.sym.id) {
    case Some(im) -> match im.target {
      case TNamed(_, targs) -> sTys(Subst(owner = im.sym, args = ownerArgs, fresh = false), targs)
      case _ -> ownerArgs
    }
    case None -> ownerArgs
  }
}

/// Whether a call of the member `d` at `args` (owner arguments first) is a member of an application that is a type of its own, which has the member as
/// an ordinary closed instance.
func memberOfLayoutInstance(c: in MCtx, d: in TFnDecl, args: in List[Ty]): Bool {
  if not c.layoutInstances or d.ownerParamCount == 0 or args.count < d.ownerParamCount or anyParam(args) {
    return false
  }
  ensureMemberOwners(c)
  match mapGet(c.memberOwners, d.sym.id) {
    case Some(owner) -> layoutInstanceAt(c, owner, memberAppArgs(c, d, firstTys(args, d.ownerParamCount)))
    case None -> false
  }
}

/// `t` with each scalar replaced by the one that shares its runtime class: a `UInt` is a CLR and a JVM `int`, a `ULong` a `long`.
func carrierTy(t: in Ty): Ty {
  match t {
    case TPrim(k) -> match k { case TPUInt -> TPrim(kind = TPInt); case TPULong -> TPrim(kind = TPLong); case _ -> t }
    case TTuple(xs) -> TTuple(elems = carrierTys(xs))
    case TNullable(i) -> TNullable(inner = carrierTy(i))
    case TArray(len, e) -> TArray(len = len, element = carrierTy(e))
    case TSlice(e) -> TSlice(element = carrierTy(e))
    case TNamed(sym, args) -> TNamed(sym = sym, args = carrierTys(args))
    case TRefined(u, lo, hi, inc, lf, hf) -> TRefined(
      underlying = carrierTy(u),
      lo = lo,
      hi = hi,
      hiInclusive = inc,
      loF = lf,
      hiF = hf
    )
    case TExtern(h) -> TExtern(host = HostTypeRef(name = h.name, args = carrierTys(h.args)))
    case _ -> t
  }
}

func carrierTys(xs: in List[Ty]): List[Ty] {
  val res: List[Ty] = newList()
  for x in xs {
    res.add(carrierTy(x))
  }
  res
}

/// The key of an `impl` block's target and interface arguments with each scalar replaced by its carrier's.
func implCarrierKey(c: in MCtx, im: in TImplDecl): String {
  tyKey(c, carrierTy(im.target)) + "|" + tyKeys(c, carrierTys(im.ifaceArgs))
}

/// T0244: two `impl` blocks of one generic interface for the same target whose interface arguments differ only in scalars that share a
/// runtime class (`Conv[Int]` and `Conv[UInt]`) are one interface on the CLR and the JVM, so the target would implement it twice.  Raised
/// where the pass makes types of their own at those arguments (D1525): a generic interface is not one of them yet.
func checkLayoutImplCollisions(c: in MCtx): Unit {
  if not c.layoutInstances {
    return
  }
  val seen: Map[String, TImplDecl] = newMap()
  for im in c.implDecls {
    if im.ifaceArgs.count > 0 and im.typeParams.count == 0 {
      val key = symKey(c, im.iface) + "|" + implCarrierKey(c, im)
      match mapGet(seen, key) {
        case Some(first) -> {
          val same = tyKeys(c, first.ifaceArgs) == tyKeys(c, im.ifaceArgs) and tyKey(c, first.target) == tyKey(c, im.target)
          if not same {
            addDiag(
              c,
              "T0244",
              "the impls of " + symKey(c, im.iface) + " for " + tyKey(c, im.target) + " at " + tyKeys(c, im.ifaceArgs) +
                " and at " +
                tyKeys(c, first.ifaceArgs) +
                " are one interface at run time (a UInt is an int, a ULong a long): the type would implement it twice",
              Some(value = im.sym)
            )
          }
        }
        case None -> seen.add(key, im)
      }
    }
  }
}
