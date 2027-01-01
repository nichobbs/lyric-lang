//! verify.l - Lyric.Tir.Verify: the TIR verifier (docs/70 §6.4, D323).
//!
//! `verifyPackage` checks a TIR package and reports I0003 for every node that
//! breaks a rule: types closed, call arguments equal to the callee's
//! parameters under the instantiation, symbols and locals defined, branch and
//! arm types equal to the node's, assignments to mutable places, NodeIds
//! unique.  A pass runs it on its output, so a wrong type is reported at the
//! pass that produced it, not as a backend failure at run time.
package Lyric.Tir.Verify

import Std.Core
import Std.Collections
import Lyric.Symbols
import Lyric.Tir
import Lyric.Tir.Walk

/// One broken rule at one node.  `rule` is a short stable name (`closed-type`,
/// `call-arg-type`, ...) so tests and tooling can match on it.
pub record VerifyDiag {
  node: NodeId
  /// The function being verified (its `SymbolId`), so a diagnostic about a
  /// parameter or the return type, which has no node of its own, still says
  /// where it is.
  fnSym: SymbolId
  rule: String
  message: String
}

/// `I0003: pass <pass> produced an ill-formed node #<id>: <rule>: <message>`.
pub func renderVerifyDiag(pass: in String, d: in VerifyDiag): String {
  "I0003: pass " + pass + " produced an ill-formed node #" + toString(d.node.id) + " (in function #" +
    toString(d.fnSym.id) +
    "): " +
    d.rule +
    ": " +
    d.message
}

record Subst {
  owner: SymbolId
  args: List[Ty]
}

record LambdaFrame {
  outer: Map[Int, Bool]
  captured: Map[Int, Bool]
}

record Ctx {
  diags: List[VerifyDiag]
  seenNodes: Map[Int, Bool]
  allLocals: Map[Int, Bool]
  syms: Map[Int, TSymEntry]
  fnSym: SymbolId
  tpCount: Int
  /// The `valueTy` of each generic parameter of the function being verified, in order.
  valueTys: List[Option[Ty]]
  locals: Map[Int, LocalDecl]
  /// Locals whose scope is open: a binding leaves it when its block, arm,
  /// loop, closure or quantifier ends, while `locals` keeps the declaration.
  live: Map[Int, Bool]
  scopeIds: List[Int]
  frames: List[LambdaFrame]
  /// The nodes of the calls of generators that are the iterable of a `for` (D1038): the one place a generator's call may stand.
  genIters: Map[Int, Bool]
  /// The type whose member declaration is being checked (`TTypeDecl.members`), and how many parameters it has: they are
  /// in scope beside the member's own.  No type (id 0) anywhere else.
  ownerSym: SymbolId
  ownerTpCount: Int
}

func report(c: in Ctx, id: in NodeId, rule: in String, msg: in String): Unit {
  c.diags.add(VerifyDiag(node = id, fnSym = c.fnSym, rule = rule, message = msg))
}

func lookupSym(c: in Ctx, s: in SymbolId): Option[TSymEntry] {
  mapGet(c.syms, s.id)
}

func isTrue(m: in Map[Int, Bool], k: in Int): Bool {
  match mapGet(m, k) {
    case Some(v) -> v
    case None -> false
  }
}

func requireSym(c: in Ctx, id: in NodeId, s: in SymbolId, what: in String): Unit {
  if isBuiltinSymbol(s) {
    return
  }
  match lookupSym(c, s) {
    case Some(_) -> {
    }
    case None -> report(
      c,
      id,
      "symbol-defined",
      what + " names symbol #" + toString(s.id) + " that no loaded package defines"
    )
  }
}

func substTy(t: in Ty, subs: in List[Subst], selfTy: in Option[Ty]): Ty {
  match t {
    case TPrim(_) -> t
    case TTuple(xs) -> TTuple(elems = substList(xs, subs, selfTy))
    case TNullable(i) -> TNullable(inner = substTy(i, subs, selfTy))
    case TFunc(ps, r, asy) -> {
      val res: List[TParamTy] = newList()
      for p in ps {
        res.add(TParamTy(mode = p.mode, ty = substTy(p.ty, subs, selfTy)))
      }
      TFunc(params = res, ret = substTy(r, subs, selfTy), isAsync = asy)
    }
    case TArray(len, e) -> TArray(len = substLen(len, subs), element = substTy(e, subs, selfTy))
    case TSlice(e) -> TSlice(element = substTy(e, subs, selfTy))
    case TNamed(s, args) -> TNamed(sym = s, args = substList(args, subs, selfTy))
    case TParam(o, i) -> {
      if i == selfParamIndex() {
        match selfTy {
          case Some(st) -> return st
          case None -> return t
        }
      }
      for s in subs {
        if symbolIdEq(s.owner, o) and i >= 0 and i < s.args.count {
          return s.args[i]
        }
      }
      t
    }
    case TRefined(u, lo, hi, inc, lf, hf) -> TRefined(
      underlying = substTy(u, subs, selfTy),
      lo = lo,
      hi = hi,
      hiInclusive = inc,
      loF = lf,
      hiF = hf
    )
    case TLen(_) -> t
    case TNever -> t
    case TException -> t
    case TExtern(h) -> TExtern(host = HostTypeRef(name = h.name, args = substList(h.args, subs, selfTy)))
  }
}

func substLen(len: in ArrayLen, subs: in List[Subst]): ArrayLen {
  match len {
    case ALParam(o, i) -> {
      for s in subs {
        if symbolIdEq(s.owner, o) and i >= 0 and i < s.args.count {
          match s.args[i] {
            case TLen(n) -> return ALKnown(n = n)
            // A length that is itself a value parameter of the enclosing declaration.
            case TParam(o2, i2) -> return ALParam(owner = o2, index = i2)
            case _ -> {
            }
          }
        }
      }
      len
    }
    case _ -> len
  }
}

func substList(xs: in List[Ty], subs: in List[Subst], selfTy: in Option[Ty]): List[Ty] {
  val res: List[Ty] = newList()
  for x in xs {
    res.add(substTy(x, subs, selfTy))
  }
  res
}

func paramInScope(c: in Ctx, owner: in SymbolId, index: in Int): Bool {
  if symbolIdEq(owner, c.fnSym) {
    return index >= 0 and index < c.tpCount
  }
  if index >= 0 and symbolIdEq(owner, c.ownerSym) {
    return index < c.ownerTpCount
  }
  if index == selfParamIndex() {
    match lookupSym(c, owner) {
      case Some(e) -> match e.kind { case TSkType -> return true; case _ -> return false }
      case None -> return false
    }
  }
  false
}

/// A type is closed when every parameter in it belongs to the declaration
/// being verified (or is the `Self` of a type) and every symbol exists.
func checkTy(c: in Ctx, id: in NodeId, t: in Ty, what: in String): Unit {
  match t {
    case TPrim(_) -> {
    }
    case TTuple(xs) -> {
      for x in xs {
        checkTy(c, id, x, what)
      }
    }
    case TNullable(i) -> checkTy(c, id, i, what)
    case TFunc(ps, r, _) -> {
      for p in ps {
        checkTy(c, id, p.ty, what)
      }
      checkTy(c, id, r, what)
    }
    case TArray(len, e) -> {
      match len {
        case ALParam(o, i) -> if not paramInScope(c, o, i) {
          report(
            c,
            id,
            "closed-type",
            what + ": array length parameter " + toString(i) + " of #" + toString(o.id) + " is not in scope"
          )
        }
        case _ -> {
        }
      }
      checkTy(c, id, e, what)
    }
    case TSlice(e) -> checkTy(c, id, e, what)
    case TNamed(s, args) -> {
      requireSym(c, id, s, what)
      for a in args {
        checkTy(c, id, a, what)
      }
    }
    case TParam(o, i) -> if not paramInScope(c, o, i) {
      report(c, id, "closed-type", what + ": parameter " + toString(i) + " of #" + toString(o.id) + " is not in scope")
    }
    case TRefined(u, _, _, _, _, _) -> checkTy(c, id, u, what)
    case TLen(_) -> {
    }
    case TNever -> {
    }
    case TException -> {
    }
    case TExtern(h) -> {
      // The host name is not checked here: whether the host type exists is
      // the host-metadata reader's call at check time (docs/70 5.3), and TIR
      // is built only after that check.
      for a in h.args {
        checkTy(c, id, a, what)
      }
    }
  }
}

func expectTy(c: in Ctx, id: in NodeId, actual: in Ty, expected: in Ty, rule: in String, what: in String): Unit {
  if not tyEq(actual, expected) {
    report(c, id, rule, what + ": expected " + renderTy(expected) + " but found " + renderTy(actual))
  }
}

func isNever(t: in Ty): Bool {
  match t {
    case TNever -> true
    case _ -> false
  }
}

func defineLocal(c: in Ctx, id: in NodeId, d: in LocalDecl): Unit {
  if isTrue(c.allLocals, d.id.id) {
    report(c, id, "local-defined-once", "local #" + toString(d.id.id) + " (" + d.name + ") is bound more than once")
  }
  c.allLocals.add(d.id.id, true)
  c.locals.add(d.id.id, d)
  c.live.add(d.id.id, true)
  c.scopeIds.add(d.id.id)
  checkTy(c, id, d.ty, "local " + d.name)
}

/// Whether `entry` is a type whose fields the loaded packages do not tell: an opaque type of another package (the consumer reads it as a
/// type with no fields, its representation being private to the declaring package, #8187) has an entry with none, so a read of one of its
/// fields, which a carried generic body makes, is for the backend to place (T0167 on dotnet), not for the verifier to judge (D1492).
func fieldsNotLoaded(entry: in TSymEntry): Bool {
  match entry.kind {
    case TSkCase -> false
    case _ -> entry.fields.count == 0
  }
}

/// A field reference names a field its owner declares, at that position.
func checkFieldRef(c: in Ctx, id: in NodeId, f: in FieldRef): Unit {
  match lookupSym(c, f.owner) {
    case Some(entry) -> if fieldsNotLoaded(entry) {
      ()
    } else if f.index < 0 or f.index >= entry.fields.count {
      report(
        c,
        id,
        "field-exists",
        "field " + f.name + " is not field " + toString(f.index) + " of #" + toString(f.owner.id)
      )
    } else if entry.fields[f.index].name != f.name {
      report(
        c,
        id,
        "field-exists",
        "field " + f.name + " is named " + entry.fields[f.index].name + " at position " + toString(f.index) + " of #" +
          toString(f.owner.id)
      )
    }
    case None -> if not isBuiltinSymbol(f.owner) {
      report(c, id, "symbol-defined", "field owner #" + toString(f.owner.id) + " is not defined by any loaded package")
    }
  }
}

func enterScope(c: in Ctx): Int {
  c.scopeIds.count
}

/// Closes the scope opened at `mark`: every local bound since is no longer
/// usable.  `locals` keeps the declaration (an id is bound once per package).
func exitScope(c: in Ctx, mark: in Int): Unit {
  while c.scopeIds.count > mark {
    val last = c.scopeIds.count - 1
    c.live.add(c.scopeIds[last], false)
    c.scopeIds.removeAt(last)
  }
}

func noteNode(c: in Ctx, id: in NodeId): Unit {
  if isTrue(c.seenNodes, id.id) {
    report(c, id, "node-unique", "NodeId #" + toString(id.id) + " is used by more than one node")
  }
  c.seenNodes.add(id.id, true)
}

func useLocal(c: in Ctx, id: in NodeId, l: in LocalId): Option[LocalDecl] {
  for f in c.frames {
    if isTrue(f.outer, l.id) and not isTrue(f.captured, l.id) {
      report(c, id, "local-captured", "local #" + toString(l.id) + " is used inside a closure that does not capture it")
    }
  }
  match mapGet(c.locals, l.id) {
    case Some(d) -> if isTrue(c.live, l.id) {
      Some(d)
    } else {
      report(c, id, "local-in-scope", "local " + d.name + " is used outside the scope that binds it")
      None
    }
    case None -> {
      report(c, id, "local-defined", "local #" + toString(l.id) + " is used before it is defined")
      None
    }
  }
}

func argTy(a: in TArg): Ty {
  match a {
    case TArgIn(v) -> v.ty
    case TArgOut(p) -> p.ty
    case TArgInout(p) -> p.ty
  }
}

/// The type `Self` is in a call through an interface: the receiver's own type, which a bound call (`x.pk(y)` on a `T` bounded by the
/// interface) upcasts to the interface to dispatch on it.
func selfArgTy(a: in TArg): Ty {
  match a {
    case TArgIn(v) -> match v.kind {
      case XConvert(k, inner) -> match k { case CvUpcast(_) -> inner.ty; case _ -> v.ty }
      case _ -> v.ty
    }
    case _ -> argTy(a)
  }
}

func argMode(a: in TArg): TMode {
  match a {
    case TArgIn(_) -> TMIn
    case TArgOut(_) -> TMOut
    case TArgInout(_) -> TMInout
  }
}

/// The parameters of a host member a call supplies arguments for: all of them, less the
/// trailing ones the call omits for the host to fill with its declared defaults.
func keptParams(c: in Ctx, id: in NodeId, member: in HostMemberRef): List[TParamTy] {
  if member.omitted == 0 {
    return member.params
  }
  if member.omitted < 0 or member.omitted > member.params.count {
    report(
      c,
      id,
      "host-omitted",
      "a host call omits " + toString(member.omitted) + " of " + toString(member.params.count) + " parameters"
    )
    return member.params
  }
  val kept: List[TParamTy] = newList()
  var i = 0
  while i < member.params.count - member.omitted {
    kept.add(member.params[i])
    i = i + 1
  }
  kept
}

func checkArgs(
  c: in Ctx,
  id: in NodeId,
  params: in List[TParamTy],
  args: in List[TArg],
  subs: in List[Subst],
  selfTy: in Option[Ty],
  callTy: in Ty,
  ret: in Ty,
): Unit {
  if params.count != args.count {
    report(
      c,
      id,
      "call-arity",
      "callee takes " + toString(params.count) + " argument(s) but the call passes " + toString(args.count)
    )
    return
  }
  var i = 0
  while i < params.count {
    val p = params[i]
    if not modeEq(p.mode, argMode(args[i])) {
      report(
        c,
        id,
        "call-arg-mode",
        "argument " + toString(i) + " is passed " + modeName(argMode(args[i])) + " but the parameter is " + modeName(p.mode)
      )
    }
    expectTy(c, id, argTy(args[i]), substTy(p.ty, subs, selfTy), "call-arg-type", "argument " + toString(i))
    i = i + 1
  }
  expectTy(c, id, callTy, substTy(ret, subs, selfTy), "call-result-type", "result")
}

/// Whether `e` is a direct call of an `async func` that yields (`TSig.isGenerator`).
func isGeneratorCall(c: in Ctx, e: in TExpr): Bool {
  match e.kind {
    case XCall(callee, _) -> match callee {
      case Direct(sym, _) -> match lookupSym(c, sym) {
        case Some(entry) -> match entry.sig {
          case Some(sg) -> sg.isGenerator
          case None -> false
        }
        case None -> false
      }
      case _ -> false
    }
    case _ -> false
  }
}

/// The iterable of a `for` (D1038).  A generator's call has the type of the values it yields, so it cannot be told from a
/// value by type: it is the iterable of a `for` and stands nowhere else (`checkCallee`), and an iterable whose type is a
/// number, `Bool`, `Char` or `Unit` can only be one.
func noteForIterable(c: in Ctx, id: in NodeId, iter: in TExpr): Unit {
  if isGeneratorCall(c, iter) {
    c.genIters.add(iter.id.id, true)
    return
  }
  match iter.kind {
    case XRange(_, _, _) -> {
      return
    }
    case _ -> ()
  }
  val needsGenerator = match iter.ty { case TPrim(k) -> not primKindEq(k, TPString); case _ -> false }
  if needsGenerator {
    report(c, id, "for-iterable", "a for loop over " + renderTy(iter.ty) + " whose iterable is not a call of a generator")
  }
}

func checkCallee(c: in Ctx, e: in TExpr, callee: in Callee, args: in List[TArg]): Unit {
  match callee {
    case Direct(sym, targs) -> {
      if isGeneratorCall(c, e) and not isTrue(c.genIters, e.id.id) {
        report(c, e.id, "generator-call", "a call of a generator that is not the iterable of a for loop")
      }
      for t in targs {
        checkTy(c, e.id, t, "type argument")
      }
      match lookupSym(c, sym) {
        case Some(entry) -> match entry.sig {
          case Some(sg) -> {
            if targs.count != sg.typeParamCount {
              report(
                c,
                e.id,
                "call-type-args",
                "callee has " + toString(sg.typeParamCount) + " type parameter(s) but the call gives " + toString(targs.count)
              )
              return
            }
            val subs: List[Subst] = newList()
            subs.add(Subst(owner = sym, args = targs))
            checkArgs(c, e.id, sg.params, args, subs, None, e.ty, sg.ret)
          }
          case None -> report(
            c,
            e.id,
            "callee-callable",
            "symbol #" + toString(sym.id) + " has no signature to call"
          )
        }
        case None -> if not isBuiltinSymbol(sym) {
          report(c, e.id, "symbol-defined", "callee symbol #" + toString(sym.id) + " is not defined by any loaded package")
        }
      }
    }
    case Interface(iface, iargs, method, targs) -> {
      for t in targs {
        checkTy(c, e.id, t, "type argument")
      }
      for t in iargs {
        checkTy(c, e.id, t, "interface argument")
      }
      requireSym(c, e.id, iface, "interface callee")
      match lookupSym(c, method) {
        case Some(entry) -> match entry.sig {
          case Some(sg) -> {
            // A method described by its declaration (a default method with a body of a generic interface) counts the interface's
            // parameters before its own, as a member of a generic type does; one described by its signature counts its own only.
            val ownerFirst = sg.typeParamCount != targs.count and iargs.count + targs.count == sg.typeParamCount
            val callTargs: List[Ty] = newList()
            if ownerFirst {
              for t in iargs {
                callTargs.add(t)
              }
            }
            for t in targs {
              callTargs.add(t)
            }
            if callTargs.count != sg.typeParamCount {
              report(
                c,
                e.id,
                "call-type-args",
                "method has " + toString(sg.typeParamCount) + " type parameter(s) but the call gives " + toString(targs.count)
              )
              return
            }
            val subs: List[Subst] = newList()
            subs.add(Subst(owner = method, args = callTargs))
            subs.add(Subst(owner = iface, args = iargs))
            val selfTy: Option[Ty] = if args.count > 0 { Some(selfArgTy(args[0])) } else { None }
            checkArgs(c, e.id, sg.params, args, subs, selfTy, e.ty, sg.ret)
          }
          case None -> report(
            c,
            e.id,
            "callee-callable",
            "method #" + toString(method.id) + " has no signature to call"
          )
        }
        case None -> report(
          c,
          e.id,
          "symbol-defined",
          "interface method #" + toString(method.id) + " is not defined by any loaded package"
        )
      }
    }
    case Indirect(fnValue) -> match fnValue.ty {
      case TFunc(ps, r, _) -> checkArgs(c, e.id, ps, args, newList(), None, e.ty, r)
      case _ -> report(
        c,
        e.id,
        "callee-callable",
        "an indirect call through a value of type " + renderTy(fnValue.ty) +
          ", which is not a function type"
      )
    }
    case Extern(member) -> checkArgs(c, e.id, keptParams(c, e.id, member), args, newList(), None, e.ty, member.ret)
    case Intrinsic(_) -> {
    }
  }
}

func placeMutable(c: in Ctx, id: in NodeId, p: in TPlace): Unit {
  match p.kind {
    case PlLocal(l) -> match useLocal(c, id, l) {
      case Some(d) -> {
        if not d.mutable {
          report(c, id, "assign-mutable", "assignment to the immutable local " + d.name)
        }
        expectTy(c, id, p.ty, d.ty, "place-type", "local place")
      }
      case None -> {
      }
    }
    case PlGlobal(s) -> match lookupSym(c, s) {
      case Some(entry) -> if not entry.mutable {
        report(c, id, "assign-mutable", "assignment to the immutable global #" + toString(s.id))
      }
      case None -> report(
        c,
        id,
        "symbol-defined",
        "global place names symbol #" + toString(s.id) +
          " that no loaded package defines"
      )
    }
    case PlField(recv, f) -> {
      visitExpr(c, recv)
      match lookupSym(c, f.owner) {
        case Some(entry) -> if f.index < 0 or f.index >= entry.fields.count {
          report(
            c,
            id,
            "field-exists",
            "field " + f.name + " is not field " + toString(f.index) + " of #" + toString(f.owner.id)
          )
        } else if not entry.fields[f.index].mutable {
          report(c, id, "assign-mutable", "assignment to the immutable field " + f.name)
        }
        case None -> report(
          c,
          id,
          "symbol-defined",
          "field owner #" + toString(f.owner.id) + " is not defined by any loaded package"
        )
      }
    }
    case PlIndex(recv, idx, _) -> {
      visitExpr(c, recv)
      visitExpr(c, idx)
    }
  }
  checkTy(c, id, p.ty, "place")
}

func visitPlaceValue(c: in Ctx, id: in NodeId, p: in TPlace): Unit {
  match p.kind {
    case PlLocal(l) -> {
      match useLocal(c, id, l) {
        case Some(d) -> expectTy(c, id, p.ty, d.ty, "place-type", "local place")
        case None -> {
        }
      }
    }
    case PlGlobal(s) -> requireSym(c, id, s, "global place")
    case PlField(recv, _) -> visitExpr(c, recv)
    case PlIndex(recv, idx, _) -> {
      visitExpr(c, recv)
      visitExpr(c, idx)
    }
  }
  checkTy(c, id, p.ty, "place")
}

func visitPat(c: in Ctx, p: in TPat, defs: in Bool): Unit {
  noteNode(c, p.id)
  checkTy(c, p.id, p.ty, "pattern")
  match p.kind {
    case TpWild -> {
    }
    case TpBind(d, inner) -> {
      if defs {
        defineLocal(c, p.id, d)
      }
      expectTy(c, p.id, d.ty, p.ty, "pattern-binding-type", "binding " + d.name)
      match inner {
        case Some(ip) -> visitPat(c, ip, defs)
        case None -> {
        }
      }
    }
    case TpLit(_) -> {
    }
    case TpRange(_, _, _) -> {
    }
    case TpCtor(sym, args) -> {
      requireSym(c, p.id, sym, "constructor pattern")
      match lookupSym(c, sym) {
        case Some(entry) -> match entry.sig {
          case Some(sg) -> if sg.params.count != args.count {
            report(
              c,
              p.id,
              "pattern-arity",
              "case #" + toString(sym.id) + " has " + toString(sg.params.count) + " field(s) but the pattern has " +
                toString(args.count)
            )
          }
          case None -> report(
            c,
            p.id,
            "pattern-callable",
            "case #" + toString(sym.id) + " has no signature to match against"
          )
        }
        case None -> {
        }
      }
      for a in args {
        visitPat(c, a, defs)
      }
    }
    case TpRecord(sym, fields) -> {
      requireSym(c, p.id, sym, "record pattern")
      for f in fields {
        checkFieldRef(c, p.id, f.field)
        visitPat(c, f.pat, defs)
      }
    }
    case TpTuple(elems) -> {
      for x in elems {
        visitPat(c, x, defs)
      }
    }
    case TpTypeTest(inner, ty) -> {
      checkTy(c, p.id, ty, "type test")
      visitPat(c, inner, defs)
    }
    case TpOr(alts) -> {
      var first = true
      for a in alts {
        visitPat(c, a, defs and first)
        first = false
      }
    }
    case TpConst(sym) -> requireSym(c, p.id, sym, "constant pattern")
  }
}

func visitStmt(c: in Ctx, s: in TStmt): Unit {
  noteNode(c, s.id)
  match s.kind {
    case TsLet(pat, init) -> {
      visitExpr(c, init)
      visitPat(c, pat, true)
      expectTy(c, s.id, pat.ty, init.ty, "let-type", "binding pattern")
    }
    case TsVar(d, init) -> {
      match init {
        case Some(e) -> {
          visitExpr(c, e)
          expectTy(c, s.id, e.ty, d.ty, "let-type", "initialiser of " + d.name)
        }
        case None -> {
        }
      }
      defineLocal(c, s.id, d)
    }
    case TsExpr(e) -> visitExpr(c, e)
    case TsReturn(v) -> match v { case Some(e) -> visitExpr(c, e); case None -> {  } }
    case TsBreak(_) -> {
    }
    case TsContinue(_) -> {
    }
    case TsThrow(e) -> visitExpr(c, e)
    case TsTry(body, catches, fin) -> {
      visitExpr(c, body)
      for k in catches {
        val mark = enterScope(c)
        match k.binding {
          case Some(d) -> defineLocal(c, s.id, d)
          case None -> {
          }
        }
        visitExpr(c, k.body)
        exitScope(c, mark)
      }
      match fin {
        case Some(f) -> visitExpr(c, f)
        case None -> {
        }
      }
    }
    case TsDefer(b) -> visitExpr(c, b)
    case TsScope(binding, body) -> {
      val mark = enterScope(c)
      match binding {
        case Some(d) -> defineLocal(c, s.id, d)
        case None -> {
        }
      }
      visitExpr(c, body)
      exitScope(c, mark)
    }
    case TsFor(_, pat, iter, body) -> {
      noteForIterable(c, s.id, iter)
      visitExpr(c, iter)
      val mark = enterScope(c)
      visitPat(c, pat, true)
      visitExpr(c, body)
      exitScope(c, mark)
    }
    case TsWhile(_, cond, body) -> {
      visitExpr(c, cond)
      expectTy(c, s.id, cond.ty, tyBool(), "condition-type", "while condition")
      visitExpr(c, body)
    }
    case TsLoop(_, body) -> visitExpr(c, body)
    case TsInvariant(e, _) -> {
      visitExpr(c, e)
      expectTy(c, s.id, e.ty, tyBool(), "condition-type", "invariant")
    }
  }
}

func branchTy(c: in Ctx, id: in NodeId, branch: in TExpr, nodeTy: in Ty, what: in String): Unit {
  if not isNever(branch.ty) {
    expectTy(c, id, branch.ty, nodeTy, "branch-type", what)
  }
}

/// Whether `a` and `b` are one generic type (the same declaration or host type, the same
/// non-zero number of type arguments).
func sameGenericHead(a: in Ty, b: in Ty): Bool {
  match a {
    case TNamed(x, xs) -> match b {
      case TNamed(y, ys) -> x.id == y.id and xs.count == ys.count and xs.count > 0
      case _ -> false
    }
    case TExtern(h) -> match b {
      case TExtern(g) -> h.name == g.name and h.args.count == g.args.count and h.args.count > 0
      case _ -> false
    }
    case _ -> false
  }
}

func visitExpr(c: in Ctx, e: in TExpr): Unit {
  noteNode(c, e.id)
  checkTy(c, e.id, e.ty, "expression")
  match e.kind {
    case XLit(_) -> {
    }
    case XLocal(l) -> match useLocal(c, e.id, l) {
      case Some(d) -> expectTy(c, e.id, e.ty, d.ty, "local-type", "local " + d.name)
      case None -> {
      }
    }
    case XValueParam(owner, index) -> {
      if not symbolIdEq(owner, c.fnSym) or index < 0 or index >= c.valueTys.count {
        report(
          c,
          e.id,
          "value-param",
          "value parameter " + toString(index) + " is not a parameter of the function being verified"
        )
      } else {
        match c.valueTys[index] {
          case Some(t) -> expectTy(c, e.id, e.ty, t, "value-param", "value parameter " + toString(index))
          case None -> report(
            c,
            e.id,
            "value-param",
            "generic parameter " + toString(index) + " is a type parameter, not a value parameter"
          )
        }
      }
    }
    case XGlobal(sym, targs) -> {
      requireSym(c, e.id, sym, "global")
      for t in targs {
        checkTy(c, e.id, t, "type argument")
      }
    }
    case XCall(callee, args) -> {
      match callee {
        case Indirect(fv) -> visitExpr(c, fv)
        case _ -> {
        }
      }
      for a in args {
        match a {
          case TArgIn(v) -> visitExpr(c, v)
          case TArgOut(p) -> visitPlaceValue(c, e.id, p)
          case TArgInout(p) -> visitPlaceValue(c, e.id, p)
        }
      }
      checkCallee(c, e, callee, args)
    }
    case XConstruct(sym, fields) -> {
      requireSym(c, e.id, sym, "construction")
      for f in fields {
        visitExpr(c, f)
      }
      checkConstruct(c, e, sym, fields)
    }
    case XField(recv, f) -> {
      visitExpr(c, recv)
      match lookupSym(c, f.owner) {
        case Some(entry) -> if fieldsNotLoaded(entry) {
          ()
        } else if f.index < 0 or f.index >= entry.fields.count {
          report(
            c,
            e.id,
            "field-exists",
            "field " + f.name + " is not field " + toString(f.index) + " of #" + toString(f.owner.id)
          )
        }
        case None -> if not isBuiltinSymbol(f.owner) {
          report(c, e.id, "symbol-defined", "field owner #" + toString(f.owner.id) + " is not defined by any loaded package")
        }
      }
    }
    case XCopy(base, updates) -> {
      visitExpr(c, base)
      expectTy(c, e.id, e.ty, base.ty, "copy-type", "record copy")
      for u in updates {
        visitExpr(c, u.value)
      }
      checkCopy(c, e, base, updates)
    }
    case XArrayCopy(inner) -> {
      visitExpr(c, inner)
      expectTy(c, e.id, e.ty, inner.ty, "array-copy", "array copy")
      match e.ty {
        case TArray(_, _) -> ()
        case TNamed(sym, args) -> if not (sym.id == -2 and args.count == 1) {
          report(c, e.id, "array-copy", "an array copy of " + renderTy(e.ty) + ", which is not an array or buffer type")
        }
        case _ -> report(
          c,
          e.id,
          "array-copy",
          "an array copy of " + renderTy(e.ty) + ", which is not an array or buffer type"
        )
      }
    }
    case XZeroValue(zt) -> {
      expectTy(c, e.id, e.ty, zt, "zero-value", "zero value")
      match zt {
        case TArray(_, _) -> ()
        // A host value type's default value (`TimeSpan.new()`).
        case TExtern(_) -> ()
        case _ -> report(
          c,
          e.id,
          "zero-value",
          "a zero value of " + renderTy(zt) + ", which is neither an array nor a host type"
        )
      }
    }
    case XIndex(recv, idx, how) -> {
      visitExpr(c, recv)
      visitExpr(c, idx)
      val positional = match how {
        case IkArray -> true
        case IkSlice -> true
        case IkString -> true
        case IkList -> true
        case IkBuffer -> true
        case _ -> false
      }
      if positional {
        val isInteger = match idx.ty {
          case TPrim(TPByte) -> true
          case TPrim(TPInt) -> true
          case TPrim(TPUInt) -> true
          case TPrim(TPLong) -> true
          case TPrim(TPULong) -> true
          case _ -> false
        }
        if not isInteger {
          report(
            c,
            e.id,
            "index-type",
            "a positional index of type " + renderTy(idx.ty) + ", which is not an integer primitive"
          )
        }
      }
    }
    case XConvert(kind, inner) -> {
      visitExpr(c, inner)
      match kind {
        case CvWiden(to) -> expectTy(c, e.id, e.ty, TPrim(to), "convert-type", "widening result")
        case CvLiftNullable -> expectTy(c, e.id, e.ty, TNullable(inner = inner.ty), "convert-type", "nullable lift")
        case CvNullableToOption -> match (inner.ty, e.ty) {
          case (TNullable(x), TNamed(_, args)) -> if args.count != 1 or not tyEq(args[0], x) {
            report(c, e.id, "convert-type", "CvNullableToOption from " + renderTy(inner.ty) + " to " + renderTy(e.ty))
          }
          case _ -> report(
            c,
            e.id,
            "convert-type",
            "CvNullableToOption applied to a value of type " + renderTy(inner.ty)
          )
        }
        case CvFromHost -> match inner.ty {
          case TExtern(_) -> ()
          case TSlice(TExtern(_)) -> ()
          // A host string typed `String?` read as the `String` the checker wants (D435).
          case TNullable(TPrim(TPString)) -> ()
          // A nullable host reference passed to a host parameter.
          case TNullable(TExtern(_)) -> ()
          case _ -> report(
            c,
            e.id,
            "convert-type",
            "CvFromHost applied to a value of type " + renderTy(inner.ty) +
              ", which is not a host type"
          )
        }
        case CvBoxToHost(host) -> {
          expectTy(c, e.id, e.ty, TExtern(host = host), "convert-type", "box to host")
          if tyEq(inner.ty, e.ty) {
            report(c, e.id, "convert-type", "CvBoxToHost applied to a value already of the host type")
          }
        }
        case CvUpcast(iface) -> match e.ty {
          case TNamed(sym, _) -> if not symbolIdEq(sym, iface) {
            report(
              c,
              e.id,
              "convert-type",
              "CvUpcast names interface #" + toString(iface.id) + " but the expression has type " + renderTy(e.ty)
            )
          }
          case _ -> ()
        }
        case CvCovariant -> if not sameGenericHead(inner.ty, e.ty) {
          report(
            c,
            e.id,
            "convert-type",
            "CvCovariant takes " + renderTy(inner.ty) + " to " + renderTy(e.ty) +
              ", which are not one generic type at other arguments"
          )
        }
        case CvCallback -> if not isCallbackOf(inner.ty, e.ty) {
          report(
            c,
            e.id,
            "convert-type",
            "CvCallback takes " + renderTy(inner.ty) + " to " + renderTy(e.ty) +
              ", which is not a closure and the C callback type that adds a userdata slot to it"
          )
        }
        case CvClosureAsPointer -> if not isClosureAsPointer(inner.ty, e.ty) {
          report(
            c,
            e.id,
            "convert-type",
            "CvClosureAsPointer takes " + renderTy(inner.ty) + " to " + renderTy(e.ty) +
              ", which is not a closure and a userdata pointer"
          )
        }
        case CvUserdataSlot -> if not (isUserdataSlotTy(inner.ty) and isUserdataSlotTy(e.ty)) {
          report(
            c,
            e.id,
            "convert-type",
            "CvUserdataSlot takes " + renderTy(inner.ty) + " to " + renderTy(e.ty) +
              ", which are not both spellings of a C callback's userdata slot"
          )
        }
        case CvErase -> if not tyEq(inner.ty, e.ty) {
          report(
            c,
            e.id,
            "convert-type",
            "CvErase takes " + renderTy(inner.ty) + " to " + renderTy(e.ty) + ", but keeps the operand's type"
          )
        }
        case CvUnerase -> if not tyEq(inner.ty, e.ty) {
          report(
            c,
            e.id,
            "convert-type",
            "CvUnerase takes " + renderTy(inner.ty) + " to " + renderTy(e.ty) + ", but keeps the operand's type"
          )
        }
        case CvReinterpret -> if not isReinterpretPair(inner.ty, e.ty) {
          report(
            c,
            e.id,
            "convert-type",
            "CvReinterpret takes " + renderTy(inner.ty) + " to " + renderTy(e.ty) +
              ", which are not Int and UInt, or Long and ULong, one each"
          )
        }
        case CvNeverFn -> if not isNeverFnOf(inner.ty, e.ty) {
          report(
            c,
            e.id,
            "convert-type",
            "CvNeverFn takes " + renderTy(inner.ty) + " to " + renderTy(e.ty) +
              ", which is not a function returning Never and the same function with another result"
          )
        }
        case CvLongToNat -> if not (tyEq(inner.ty, TPrim(kind = TPLong)) and tyEq(e.ty, TPrim(kind = TPNat))) {
          report(
            c,
            e.id,
            "convert-type",
            "CvLongToNat takes " + renderTy(inner.ty) + " to " + renderTy(e.ty) + ", which is not Long to Nat"
          )
        }
        case CvFromNever -> if not isNever(inner.ty) {
          report(c, e.id, "convert-type", "CvFromNever applied to a value of type " + renderTy(inner.ty))
        }
        case _ -> {
        }
      }
    }
    case XTuple(elems) -> {
      for x in elems {
        visitExpr(c, x)
      }
    }
    case XListLit(elems) -> {
      for x in elems {
        visitExpr(c, x)
      }
    }
    case XInterp(parts) -> {
      for x in parts {
        visitExpr(c, x)
        expectTy(c, e.id, x.ty, tyString(), "interp-part-type", "interpolation part")
      }
    }
    case XRange(lo, hi, _) -> {
      visitExpr(c, lo)
      visitExpr(c, hi)
      expectTy(c, e.id, hi.ty, lo.ty, "range-type", "range bounds")
    }
    case XShort(op, l, r) -> {
      visitExpr(c, l)
      visitExpr(c, r)
      match op {
        case ShCoalesce -> {
        }
        case _ -> {
          expectTy(c, e.id, l.ty, tyBool(), "condition-type", "left operand")
          expectTy(c, e.id, r.ty, tyBool(), "condition-type", "right operand")
          expectTy(c, e.id, e.ty, tyBool(), "short-circuit-type", "result")
        }
      }
    }
    case XIf(cond, t, el) -> {
      visitExpr(c, cond)
      expectTy(c, e.id, cond.ty, tyBool(), "condition-type", "if condition")
      visitExpr(c, t)
      match el {
        case Some(x) -> {
          visitExpr(c, x)
          branchTy(c, e.id, t, e.ty, "then branch")
          branchTy(c, e.id, x, e.ty, "else branch")
        }
        case None -> expectTy(c, e.id, e.ty, tyUnit(), "branch-type", "if without else")
      }
    }
    case XMatch(scrut, arms, _) -> {
      visitExpr(c, scrut)
      for a in arms {
        val mark = enterScope(c)
        visitPat(c, a.pat, true)
        expectTy(c, e.id, a.pat.ty, scrut.ty, "pattern-type", "arm pattern")
        match a.guard {
          case Some(g) -> {
            visitExpr(c, g)
            expectTy(c, e.id, g.ty, tyBool(), "condition-type", "arm guard")
          }
          case None -> {
          }
        }
        visitExpr(c, a.body)
        branchTy(c, e.id, a.body, e.ty, "match arm")
        exitScope(c, mark)
      }
    }
    case XBlock(stmts, tail) -> {
      val mark = enterScope(c)
      for s in stmts {
        visitStmt(c, s)
      }
      match tail {
        case Some(t) -> {
          visitExpr(c, t)
          branchTy(c, e.id, t, e.ty, "block tail")
        }
        case None -> {
        }
      }
      exitScope(c, mark)
    }
    case XUnsafe(b) -> {
      visitExpr(c, b)
      branchTy(c, e.id, b, e.ty, "unsafe body")
    }
    case XLambda(params, caps, body) -> visitLambda(c, e, params, caps, body)
    case XAwait(i) -> visitExpr(c, i)
    case XSpawn(i) -> visitExpr(c, i)
    case XYield(i) -> visitExpr(c, i)
    case XPropagate(i) -> visitExpr(c, i)
    case XOld(i) -> {
      visitExpr(c, i)
      expectTy(c, e.id, e.ty, i.ty, "old-type", "old")
    }
    case XResult -> {
    }
    case XForall(bs, w, body) -> visitQuant(c, e, bs, w, body)
    case XExists(bs, w, body) -> visitQuant(c, e, bs, w, body)
    case XAssign(place, op, value) -> {
      visitExpr(c, value)
      placeMutable(c, e.id, place)
      // A compound assignment applies the operator to the place's underlying type and checks the result
      // against a range (D1015), so its operand is the unrefined type.
      val want = match op {
        case AkSet -> place.ty
        case _ -> match place.ty { case TRefined(u, _, _, _, _, _) -> u; case t -> t }
      }
      expectTy(c, e.id, value.ty, want, "assign-type", "assigned value")
      expectTy(c, e.id, e.ty, tyUnit(), "assign-type", "assignment result")
    }
  }
}

func visitQuant(c: in Ctx, e: in TExpr, bs: in List[LocalDecl], w: in Option[TExpr], body: in TExpr): Unit {
  val mark = enterScope(c)
  for b in bs {
    defineLocal(c, e.id, b)
  }
  match w {
    case Some(x) -> {
      visitExpr(c, x)
      expectTy(c, e.id, x.ty, tyBool(), "condition-type", "where clause")
    }
    case None -> {
    }
  }
  visitExpr(c, body)
  expectTy(c, e.id, body.ty, tyBool(), "condition-type", "quantifier body")
  expectTy(c, e.id, e.ty, tyBool(), "condition-type", "quantifier")
  exitScope(c, mark)
}

func visitLambda(c: in Ctx, e: in TExpr, params: in List[LocalDecl], caps: in List[Capture], body: in TExpr): Unit {
  val outer: Map[Int, Bool] = newMap()
  val captured: Map[Int, Bool] = newMap()
  for k in mapKeys(c.live) {
    if isTrue(c.live, k) {
      outer.add(k, true)
    }
  }
  for cp in caps {
    captured.add(cp.local.id, true)
    if not isTrue(outer, cp.local.id) {
      report(
        c,
        e.id,
        "local-defined",
        "closure captures local #" + toString(cp.local.id) + ", which is not defined where the closure is created"
      )
    }
  }
  val mark = enterScope(c)
  for p in params {
    defineLocal(c, e.id, p)
  }
  c.frames.add(LambdaFrame(outer = outer, captured = captured))
  visitExpr(c, body)
  c.frames.removeAt(c.frames.count - 1)
  exitScope(c, mark)
  match e.ty {
    case TFunc(ps, r, _) -> {
      if ps.count != params.count {
        report(
          c,
          e.id,
          "lambda-type",
          "closure type has " + toString(ps.count) + " parameter(s) but the closure declares " + toString(params.count)
        )
      }
      branchTy(c, e.id, body, r, "closure body")
    }
    case _ -> report(c, e.id, "lambda-type", "closure has type " + renderTy(e.ty) + ", which is not a function type")
  }
}

func checkCopy(c: in Ctx, e: in TExpr, base: in TExpr, updates: in List[TFieldUpdate]): Unit {
  val owner = match base.ty {
    case TNamed(o, _) -> o
    case _ -> {
      report(
        c,
        e.id,
        "copy-type",
        "a record copy of a value of type " + renderTy(base.ty) + ", which is not a declared type"
      )
      return
    }
  }
  val entry = match lookupSym(c, owner) { case Some(en) -> en; case None -> return }
  val subs: List[Subst] = newList()
  match base.ty {
    case TNamed(o, args) -> subs.add(Subst(owner = o, args = args))
    case _ -> ()
  }
  for u in updates {
    if u.field.index < 0 or u.field.index >= entry.fields.count or entry.fields[u.field.index].name != u.field.name {
      report(
        c,
        e.id,
        "field-exists",
        "copy updates field " + u.field.name + ", which is not field " + toString(u.field.index) + " of #" +
          toString(owner.id)
      )
    } else {
      expectTy(
        c,
        e.id,
        u.value.ty,
        substTy(entry.fields[u.field.index].ty, subs, None),
        "copy-field-type",
        "field " + u.field.name
      )
    }
  }
}

func fieldNamesOf(entry: in TSymEntry): String {
  var names = ""
  for f in entry.fields {
    names = names + (if names.length > 0 { ", " } else { "" }) + f.name
  }
  names
}

func checkConstruct(c: in Ctx, e: in TExpr, sym: in SymbolId, fields: in List[TExpr]): Unit {
  match lookupSym(c, sym) {
    case Some(entry) -> {
      if fields.count != entry.fields.count {
        report(
          c,
          e.id,
          "construct-arity",
          "#" + toString(sym.id) + " has " + toString(entry.fields.count) + " field(s) (" + fieldNamesOf(entry) +
            ") but the construction gives " +
            toString(fields.count)
        )
        return
      }
      val subs: List[Subst] = newList()
      match e.ty {
        case TNamed(owner, args) -> {
          subs.add(Subst(owner = owner, args = args))
          subs.add(Subst(owner = sym, args = args))
        }
        case _ -> report(
          c,
          e.id,
          "construct-type",
          "construction has type " + renderTy(e.ty) + ", which is not a declared type"
        )
      }
      var i = 0
      while i < fields.count {
        expectTy(
          c,
          e.id,
          fields[i].ty,
          substTy(entry.fields[i].ty, subs, None),
          "construct-field-type",
          "field " + entry.fields[i].name
        )
        i = i + 1
      }
    }
    case None -> {
    }
  }
}

func valueTysOf(tps: in List[TTypeParam]): List[Option[Ty]] {
  val res: List[Option[Ty]] = newList()
  for p in tps {
    res.add(p.valueTy)
  }
  res
}

func verifyFn(shared: in Ctx, f: in TFnDecl): Unit {
  val c = Ctx(
    diags = shared.diags,
    seenNodes = shared.seenNodes,
    allLocals = newMap(),
    syms = shared.syms,
    fnSym = f.sym,
    tpCount = f.typeParams.count,
    valueTys = valueTysOf(f.typeParams),
    locals = newMap(),
    live = newMap(),
    scopeIds = newList(),
    frames = newList(),
    genIters = shared.genIters,
    ownerSym = SymbolId(id = 0),
    ownerTpCount = 0
  )
  val none = NodeId(id = 0)
  for p in f.params {
    defineLocal(c, none, p.local)
    match p.dflt {
      case Some(d) -> visitExpr(c, d)
      case None -> {
      }
    }
  }
  checkTy(c, none, f.ret, "return type")
  for r in f.preconds {
    visitExpr(c, r)
    expectTy(c, r.id, r.ty, tyBool(), "condition-type", "precondition")
  }
  for r in f.postconds {
    visitExpr(c, r)
    expectTy(c, r.id, r.ty, tyBool(), "condition-type", "postcondition")
  }
  for r in f.invariants {
    visitExpr(c, r)
    expectTy(c, r.id, r.ty, tyBool(), "condition-type", "type invariant")
  }
  match f.barrier {
    case Some(g) -> {
      visitExpr(c, g)
      expectTy(c, g.id, g.ty, tyBool(), "condition-type", "entry barrier")
    }
    case None -> {
    }
  }
  match f.body {
    case Some(b) -> {
      visitExpr(c, b)
      if not f.isGenerator {
        branchTy(c, b.id, b, f.ret, "function body")
      }
    }
    case None -> {
    }
  }
}

/// Every broken rule in `pkg`, with the declarations of `deps` (loaded
/// interfaces) visible to it.  Empty means the package is well formed.
pub func verifyPackage(pkg: in TPackage, deps: in List[TSymEntry]): List[VerifyDiag] {
  val syms: Map[Int, TSymEntry] = newMap()
  for d in deps {
    syms.add(d.sym.id, d)
  }
  for s in pkg.symbols {
    syms.add(s.sym.id, s)
  }
  val shared = Ctx(
    diags = newList(),
    seenNodes = newMap(),
    allLocals = newMap(),
    syms = syms,
    fnSym = SymbolId(id = 0),
    tpCount = 0,
    valueTys = newList(),
    locals = newMap(),
    live = newMap(),
    scopeIds = newList(),
    frames = newList(),
    genIters = newMap(),
    ownerSym = SymbolId(id = 0),
    ownerTpCount = 0
  )
  for f in pkg.funcs {
    requireSym(shared, NodeId(id = 0), f.sym, "function " + toString(f.sym.id))
    verifyFn(shared, f)
  }
  // A module value's initialiser is checked as the body of a function with no parameters that returns the value's
  // type, so it is as well formed as any body and has the declared type (D1035).
  for v in pkg.vals {
    requireSym(shared, NodeId(id = 0), v.sym, "module value " + v.name)
    verifyFn(shared, moduleValAsFn(v))
  }
  for w in pkg.wires {
    verifyWire(shared, w)
  }
  verifyMemberReads(shared, pkg)
  val declared: Map[Int, Bool] = newMap()
  for f in pkg.funcs {
    declared.add(f.sym.id, true)
  }
  for im in pkg.impls {
    verifyImpl(shared, im, declared)
  }
  verifyDeclTables(shared, pkg)
  shared.diags
}

/// A `wire` block: each member has a symbol of the package and an initialiser of its declared type (checked as the body of a
/// function with no parameters, as a module value's is), a `@provided` member has none, a member's name is its own, and every
/// exposed name is a member of the wire, a `@provided` one included (D1443, relaxed in D1445: `Lyric.WireExpand` accepts it).
func verifyWire(c: in Ctx, w: in TWireDecl): Unit {
  val at = NodeId(id = 0)
  val seen: Map[String, Bool] = newMap()
  for m in w.members {
    requireSym(c, at, m.sym, "wire member " + w.name + "." + m.name)
    if seen.containsKey(m.name) {
      report(c, at, "wire-member-unique", "wire " + w.name + " declares the member " + m.name + " twice")
    } else {
      seen.add(m.name, true)
    }
    match m.kind {
      case TwProvided -> match m.init {
        case Some(_) -> report(
          c,
          at,
          "wire-provided",
          "wire member " + w.name + "." + m.name +
            " is @provided and has an initialiser"
        )
        case None -> ()
      }
      case _ -> match m.init {
        case Some(_) -> verifyFn(c, wireMemberAsFn(m))
        case None -> report(c, at, "wire-init", "wire member " + w.name + "." + m.name + " has no initialiser")
      }
    }
  }
  for x in w.exposes {
    var found = false
    for m in w.members {
      if m.name == x {
        found = true
      }
    }
    if not found {
      report(c, at, "wire-expose", "wire " + w.name + " exposes " + x + ", which is not a member of the wire")
    }
  }
}

/// A wire member's symbol is read only by the initialisers of its own wire: a function, a module value or another wire that
/// named it would read a field no package-level pass or interface knows (D1443).
func verifyMemberReads(c: in Ctx, pkg: in TPackage): Unit {
  if pkg.wires.count == 0 {
    return
  }
  val owner: Map[Int, Int] = newMap()
  var wi = 0
  while wi < pkg.wires.count {
    for m in pkg.wires[wi].members {
      owner.add(m.sym.id, wi)
    }
    wi = wi + 1
  }
  for f in pkg.funcs {
    memberReadsIn(c, owner, -1, f.sym, f.body)
  }
  for v in pkg.vals {
    memberReadsIn(c, owner, -1, v.sym, Some(value = v.init))
  }
  wi = 0
  while wi < pkg.wires.count {
    for m in pkg.wires[wi].members {
      memberReadsIn(c, owner, wi, m.sym, m.init)
    }
    wi = wi + 1
  }
}

func memberReadsIn(c: in Ctx, owner: in Map[Int, Int], wire: in Int, at: in SymbolId, body: in Option[TExpr]): Unit {
  val b = match body { case Some(x) -> x; case None -> return }
  val w = newWalker(
    pre = { e: TExpr -> None },
    post = { e: TExpr ->
      match e.kind {
        case XGlobal(sym, _) -> match mapGet(owner, sym.id) {
          case Some(o) -> if o != wire {
            c.diags.add(
              VerifyDiag(
                node = e.id,
                fnSym = at,
                rule = "wire-member-read",
                message = "a read of the wire member #" + toString(sym.id) + " outside the initialisers of its own wire"
              )
            )
          }
          case None -> ()
        }
        case _ -> ()
      }
      e
    }
  )
  val _ = walkExpr(w, b)
}

/// An `impl` block names an interface the loaded packages define, its target and arguments are well formed, and each
/// member it lists is a function the package declares or a callable it describes (#7791).
func verifyImpl(c: in Ctx, im: in TImplDecl, declared: in Map[Int, Bool]): Unit {
  val at = NodeId(id = 0)
  // The block's own parameters are in scope for its target and arguments.
  val ic = c.copy(fnSym = im.sym, tpCount = im.typeParams.count)
  requireSym(ic, at, im.iface, "interface of an impl")
  checkTy(ic, at, im.target, "impl target")
  for a in im.ifaceArgs {
    checkTy(ic, at, a, "impl interface argument")
  }
  for m in im.members {
    if not declared.containsKey(m.id) {
      match lookupSym(ic, m) {
        case Some(entry) -> match entry.sig {
          case Some(_) -> ()
          case None -> report(
            ic,
            at,
            "impl-member",
            "impl member #" + toString(m.id) + " is not a callable"
          )
        }
        case None -> report(ic, at, "impl-member", "impl member #" + toString(m.id) + " is not declared by the package")
      }
    }
  }
}

/// `a` and `b` are the signed and unsigned integer of one width (`Int`/`UInt`, `Long`/`ULong`), in either order.
func isReinterpretPair(a: in Ty, b: in Ty): Bool {
  match a {
    case TPrim(TPInt) -> match b { case TPrim(TPUInt) -> true; case _ -> false }
    case TPrim(TPUInt) -> match b { case TPrim(TPInt) -> true; case _ -> false }
    case TPrim(TPLong) -> match b { case TPrim(TPULong) -> true; case _ -> false }
    case TPrim(TPULong) -> match b { case TPrim(TPLong) -> true; case _ -> false }
    case _ -> false
  }
}
