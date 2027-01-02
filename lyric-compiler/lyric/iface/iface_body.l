//! iface_body.l - the codec of function bodies (docs/70 §9.2, §9.4, phase 5b).
//!
//! A carried body is the typed `TExpr` of a function, recorded so a consumer specialises a generic
//! of another package from the interface instead of from carried source text.  This file holds the
//! expression kinds, patterns, places and statements that `iface_expr.l` does not (a default or a
//! contract clause never contains them).  `iface_expr.l`'s `putExpr` hands every other kind here.
//!
//! Locals are written as slots: a function's parameters take `0 ..`, and every other local the body
//! declares (`val`/`var`, a pattern binding, a lambda parameter, a quantifier or catch binder) the next
//! free number in the order the writer meets it, so the bytes do not depend on the builder's numbering
//! and a reader numbers the same declarations the same way.  A declaration is written before any use of
//! the local it introduces; a `val`'s initializer is written before its pattern, a `for`'s iterable
//! before its pattern.  Node ids and spans are not recorded (a decoded node has id 0).
package Lyric.Iface

import Std.Core
import Std.Collections
import Lyric.Lexer
import Lyric.Symbols
import Lyric.Tir

// ── Locals ───────────────────────────────────────────────────────────────────
/// Writes a local's declaration and gives it the next slot.
func putLocalDecl(w: in IfaceWriter, it: in DefPathInterner, d: in LocalDecl) {
  val slot = w.nextSlot
  w.nextSlot = slot + 1
  w.locals.add(d.id.id, slot)
  putStr(w, d.name)
  putTy(w, it, d.ty)
  putBool(w, d.mutable)
}

func readLocalDecl(r: in IfaceReader, it: in DefPathInterner): LocalDecl {
  val slot = r.nextSlot
  r.nextSlot = slot + 1
  val name = readStr(r)
  val ty = readTy(r, it)
  LocalDecl(id = LocalId(id = slot), name = name, ty = ty, mutable = readBool(r))
}

func putLocalRef(w: in IfaceWriter, l: in LocalId) {
  match mapGet(w.locals, l.id) {
    case Some(slot) -> putU(w, slot)
    case None -> {
      writeFail(w, "a body reads a local that no declaration of the body introduces")
      putU(w, 0)
    }
  }
}

func putOptLocalDecl(w: in IfaceWriter, it: in DefPathInterner, d: in Option[LocalDecl]) {
  match d {
    case Some(x) -> {
      putBool(w, true)
      putLocalDecl(w, it, x)
    }
    case None -> putBool(w, false)
  }
}

func readOptLocalDecl(r: in IfaceReader, it: in DefPathInterner): Option[LocalDecl] {
  if readBool(r) {
    Some(value = readLocalDecl(r, it))
  } else {
    None
  }
}

func putOptStr(w: in IfaceWriter, s: in Option[String]) {
  match s {
    case Some(x) -> {
      putBool(w, true)
      putStr(w, x)
    }
    case None -> putBool(w, false)
  }
}

func readOptStr(r: in IfaceReader): Option[String] {
  if readBool(r) {
    Some(value = readStr(r))
  } else {
    None
  }
}

func putOptExpr(w: in IfaceWriter, it: in DefPathInterner, e: in Option[TExpr]) {
  match e {
    case Some(x) -> {
      putBool(w, true)
      putExpr(w, it, x)
    }
    case None -> putBool(w, false)
  }
}

func readOptExpr(r: in IfaceReader, it: in DefPathInterner): Option[TExpr] {
  if readBool(r) {
    Some(value = readExpr(r, it))
  } else {
    None
  }
}

func putFieldRef(w: in IfaceWriter, it: in DefPathInterner, f: in FieldRef) {
  putSym(w, it, f.owner)
  putStr(w, f.name)
  putU(w, f.index)
}

func readFieldRef(r: in IfaceReader, it: in DefPathInterner): FieldRef {
  val owner = readSym(r, it)
  val name = readStr(r)
  FieldRef(owner = owner, name = name, index = readU(r))
}

// ── Index kinds with their payload ───────────────────────────────────────────
func putIndexKindFull(w: in IfaceWriter, it: in DefPathInterner, k: in IndexKind) {
  match k {
    case IkArray -> putU(w, 0)
    case IkSlice -> putU(w, 1)
    case IkString -> putU(w, 2)
    case IkList -> putU(w, 3)
    case IkMap -> putU(w, 4)
    case IkBuffer -> putU(w, 5)
    case IkMethod(s) -> {
      putU(w, 6)
      putSym(w, it, s)
    }
    case IkHost(m) -> {
      putU(w, 7)
      putMember(w, it, m)
    }
  }
}

func readIndexKindFull(r: in IfaceReader, it: in DefPathInterner): IndexKind {
  val c = readU(r)
  match c {
    case 0 -> IkArray
    case 1 -> IkSlice
    case 2 -> IkString
    case 3 -> IkList
    case 4 -> IkMap
    case 5 -> IkBuffer
    case 6 -> IkMethod(sym = readSym(r, it))
    case 7 -> IkHost(member = readMember(r, it))
    case _ -> {
      readFail(r, "unknown index kind " + toString(c))
      IkArray
    }
  }
}

// ── Places ───────────────────────────────────────────────────────────────────
func putPlace(w: in IfaceWriter, it: in DefPathInterner, p: in TPlace) {
  putTy(w, it, p.ty)
  match p.kind {
    case PlLocal(l) -> {
      putU(w, 0)
      putLocalRef(w, l)
    }
    case PlGlobal(s) -> {
      putU(w, 1)
      putSym(w, it, s)
    }
    case PlField(recv, f) -> {
      putU(w, 2)
      putExpr(w, it, recv)
      putFieldRef(w, it, f)
    }
    case PlIndex(recv, idx, how) -> {
      putU(w, 3)
      putExpr(w, it, recv)
      putExpr(w, it, idx)
      putIndexKindFull(w, it, how)
    }
  }
  if w.version >= rangeSubjectVersion {
    putOptStr(w, p.rangeSubject)
  }
}

func readPlace(r: in IfaceReader, it: in DefPathInterner): TPlace {
  val ty = readTy(r, it)
  val tag = readU(r)
  val kind: TPlaceKind = match tag {
    case 0 -> PlLocal(local = LocalId(id = readU(r)))
    case 1 -> PlGlobal(sym = readSym(r, it))
    case 2 -> {
      val recv = readExpr(r, it)
      PlField(recv = recv, field = readFieldRef(r, it))
    }
    case 3 -> {
      val recv = readExpr(r, it)
      val idx = readExpr(r, it)
      PlIndex(recv = recv, idx = idx, how = readIndexKindFull(r, it))
    }
    case _ -> {
      readFail(r, "unknown place tag " + toString(tag))
      PlLocal(local = LocalId(id = 0))
    }
  }
  val rangeSubject: Option[String] = if r.version >= rangeSubjectVersion { readOptStr(r) } else { None }
  TPlace(ty = ty, kind = kind, span = noSourceSpan(), rangeSubject = rangeSubject)
}

// ── Patterns ─────────────────────────────────────────────────────────────────
func putPats(w: in IfaceWriter, it: in DefPathInterner, ps: in List[TPat]) {
  putU(w, ps.count)
  for p in ps {
    putPat(w, it, p)
  }
}

func readPats(r: in IfaceReader, it: in DefPathInterner): List[TPat] {
  val n = readCount(r)
  val res: List[TPat] = newList()
  var k = 0
  while k < n and not r.failed {
    res.add(readPat(r, it))
    k = k + 1
  }
  res
}

func putPat(w: in IfaceWriter, it: in DefPathInterner, p: in TPat) {
  putTy(w, it, p.ty)
  match p.kind {
    case TpWild -> putU(w, 0)
    case TpBind(d, inner) -> {
      putU(w, 1)
      putLocalDecl(w, it, d)
      match inner {
        case Some(x) -> {
          putBool(w, true)
          putPat(w, it, x)
        }
        case None -> putBool(w, false)
      }
    }
    case TpLit(l) -> {
      putU(w, 2)
      putLit(w, l)
    }
    case TpRange(lo, hi, inclusive) -> {
      putU(w, 3)
      putLit(w, lo)
      putLit(w, hi)
      putBool(w, inclusive)
    }
    case TpCtor(s, args) -> {
      putU(w, 4)
      putSym(w, it, s)
      putPats(w, it, args)
    }
    case TpRecord(s, fields) -> {
      putU(w, 5)
      putSym(w, it, s)
      putU(w, fields.count)
      for f in fields {
        putFieldRef(w, it, f.field)
        putPat(w, it, f.pat)
      }
    }
    case TpTuple(elems) -> {
      putU(w, 6)
      putPats(w, it, elems)
    }
    case TpTypeTest(inner, ty) -> {
      putU(w, 7)
      putPat(w, it, inner)
      putTy(w, it, ty)
    }
    case TpOr(alts) -> {
      putU(w, 8)
      putPats(w, it, alts)
    }
    case TpConst(s) -> {
      putU(w, 9)
      putSym(w, it, s)
    }
  }
}

func mkPat(ty: in Ty, kind: in TPatKind): TPat {
  TPat(id = NodeId(id = 0), ty = ty, span = noSourceSpan(), kind = kind)
}

func readPat(r: in IfaceReader, it: in DefPathInterner): TPat {
  if not readEnter(r) {
    return mkPat(TNever, TpWild)
  }
  val p = readPatBody(r, it)
  readLeave(r)
  p
}

func readPatBody(r: in IfaceReader, it: in DefPathInterner): TPat {
  val ty = readTy(r, it)
  val tag = readU(r)
  if r.failed {
    return mkPat(ty, TpWild)
  }
  match tag {
    case 0 -> mkPat(ty, TpWild)
    case 1 -> {
      val d = readLocalDecl(r, it)
      val inner = if readBool(r) then Some(value = readPat(r, it)) else None
      mkPat(ty, TpBind(decl = d, inner = inner))
    }
    case 2 -> mkPat(ty, TpLit(lit = readLit(r)))
    case 3 -> {
      val lo = readLit(r)
      val hi = readLit(r)
      mkPat(ty, TpRange(lo = lo, hi = hi, inclusive = readBool(r)))
    }
    case 4 -> {
      val s = readSym(r, it)
      mkPat(ty, TpCtor(sym = s, args = readPats(r, it)))
    }
    case 5 -> {
      val s = readSym(r, it)
      val n = readCount(r)
      val fields: List[TFieldPat] = newList()
      var k = 0
      while k < n and not r.failed {
        val f = readFieldRef(r, it)
        fields.add(TFieldPat(field = f, pat = readPat(r, it)))
        k = k + 1
      }
      mkPat(ty, TpRecord(sym = s, fields = fields))
    }
    case 6 -> mkPat(ty, TpTuple(elems = readPats(r, it)))
    case 7 -> {
      val inner = readPat(r, it)
      mkPat(ty, TpTypeTest(inner = inner, ty = readTy(r, it)))
    }
    case 8 -> mkPat(ty, TpOr(alts = readPats(r, it)))
    case 9 -> mkPat(ty, TpConst(sym = readSym(r, it)))
    case _ -> {
      readFail(r, "unknown pattern tag " + toString(tag))
      mkPat(ty, TpWild)
    }
  }
}

// ── Statements ───────────────────────────────────────────────────────────────
func putStmt(w: in IfaceWriter, it: in DefPathInterner, s: in TStmt) {
  match s.kind {
    case TsLet(pat, init) -> {
      putU(w, 0)
      putExpr(w, it, init)
      putPat(w, it, pat)
    }
    case TsVar(d, init) -> {
      putU(w, 1)
      putOptExpr(w, it, init)
      putLocalDecl(w, it, d)
    }
    case TsExpr(e) -> {
      putU(w, 2)
      putExpr(w, it, e)
    }
    case TsReturn(v) -> {
      putU(w, 3)
      putOptExpr(w, it, v)
    }
    case TsBreak(label) -> {
      putU(w, 4)
      putOptStr(w, label)
    }
    case TsContinue(label) -> {
      putU(w, 5)
      putOptStr(w, label)
    }
    case TsThrow(e) -> {
      putU(w, 6)
      putExpr(w, it, e)
    }
    case TsTry(body, catches, fin) -> {
      putU(w, 7)
      putExpr(w, it, body)
      putU(w, catches.count)
      for c in catches {
        putOptLocalDecl(w, it, c.binding)
        putStr(w, c.exceptionType)
        putExpr(w, it, c.body)
      }
      putOptExpr(w, it, fin)
    }
    case TsDefer(body) -> {
      putU(w, 8)
      putExpr(w, it, body)
    }
    case TsScope(binding, body) -> {
      putU(w, 9)
      putOptLocalDecl(w, it, binding)
      putExpr(w, it, body)
    }
    case TsFor(label, pat, iter, body) -> {
      putU(w, 10)
      putOptStr(w, label)
      putExpr(w, it, iter)
      putPat(w, it, pat)
      putExpr(w, it, body)
    }
    case TsWhile(label, cond, body) -> {
      putU(w, 11)
      putOptStr(w, label)
      putExpr(w, it, cond)
      putExpr(w, it, body)
    }
    case TsLoop(label, body) -> {
      putU(w, 12)
      putOptStr(w, label)
      putExpr(w, it, body)
    }
    case TsInvariant(e, text) -> {
      putU(w, 13)
      putExpr(w, it, e)
      putStr(w, text)
    }
  }
}

func mkStmt(kind: in TStmtKind): TStmt {
  TStmt(id = NodeId(id = 0), span = noSourceSpan(), kind = kind)
}

func readStmt(r: in IfaceReader, it: in DefPathInterner): TStmt {
  val tag = readU(r)
  if r.failed {
    return mkStmt(TsBreak(label = None))
  }
  match tag {
    case 0 -> {
      val init = readExpr(r, it)
      mkStmt(TsLet(pat = readPat(r, it), init = init))
    }
    case 1 -> {
      val init = readOptExpr(r, it)
      mkStmt(TsVar(decl = readLocalDecl(r, it), init = init))
    }
    case 2 -> mkStmt(TsExpr(expr = readExpr(r, it)))
    case 3 -> mkStmt(TsReturn(value = readOptExpr(r, it)))
    case 4 -> mkStmt(TsBreak(label = readOptStr(r)))
    case 5 -> mkStmt(TsContinue(label = readOptStr(r)))
    case 6 -> mkStmt(TsThrow(expr = readExpr(r, it)))
    case 7 -> {
      val body = readExpr(r, it)
      val n = readCount(r)
      val catches: List[TCatch] = newList()
      var k = 0
      while k < n and not r.failed {
        val binding = readOptLocalDecl(r, it)
        val exType = readStr(r)
        catches.add(TCatch(binding = binding, exceptionType = exType, body = readExpr(r, it)))
        k = k + 1
      }
      mkStmt(TsTry(body = body, catches = catches, finallyBody = readOptExpr(r, it)))
    }
    case 8 -> mkStmt(TsDefer(body = readExpr(r, it)))
    case 9 -> {
      val binding = readOptLocalDecl(r, it)
      mkStmt(TsScope(binding = binding, body = readExpr(r, it)))
    }
    case 10 -> {
      val label = readOptStr(r)
      val iter = readExpr(r, it)
      val pat = readPat(r, it)
      mkStmt(TsFor(label = label, pat = pat, iter = iter, body = readExpr(r, it)))
    }
    case 11 -> {
      val label = readOptStr(r)
      val cond = readExpr(r, it)
      mkStmt(TsWhile(label = label, cond = cond, body = readExpr(r, it)))
    }
    case 12 -> {
      val label = readOptStr(r)
      mkStmt(TsLoop(label = label, body = readExpr(r, it)))
    }
    case 13 -> {
      val e = readExpr(r, it)
      mkStmt(TsInvariant(expr = e, text = readStr(r)))
    }
    case _ -> {
      readFail(r, "unknown statement tag " + toString(tag))
      mkStmt(TsBreak(label = None))
    }
  }
}

// ── Calls with every callee and argument form ────────────────────────────────
func putCalleeFull(w: in IfaceWriter, it: in DefPathInterner, c: in Callee) {
  match c {
    case Direct(s, targs) -> {
      putU(w, 0)
      putSym(w, it, s)
      putTyList(w, it, targs)
    }
    case Extern(m) -> {
      putU(w, 1)
      putMember(w, it, m)
    }
    case Intrinsic(op) -> {
      putU(w, 2)
      putU(w, intrinsicCode(op))
      match op {
        case IoBuiltin(name) -> putStr(w, name)
        case IoWire(owner, member) -> {
          putStr(w, owner)
          putStr(w, member)
        }
        case _ -> ()
      }
    }
    case Interface(iface, ifaceArgs, method, targs) -> {
      putU(w, 3)
      putSym(w, it, iface)
      putTyList(w, it, ifaceArgs)
      putSym(w, it, method)
      putTyList(w, it, targs)
    }
    case Indirect(fnValue) -> {
      putU(w, 4)
      putExpr(w, it, fnValue)
    }
  }
}

func readCalleeFull(r: in IfaceReader, it: in DefPathInterner): Callee {
  val ct = readU(r)
  if ct == 0 {
    val s = readSym(r, it)
    return Direct(sym = s, typeArgs = readTyList(r, it))
  }
  if ct == 1 {
    return Extern(member = readMember(r, it))
  }
  if ct == 2 {
    val oc = readU(r)
    if oc == 16 {
      return Intrinsic(op = IoBuiltin(name = readStr(r)))
    }
    if oc == 18 {
      val ownerKey = readStr(r)
      return Intrinsic(op = IoWire(owner = ownerKey, member = readStr(r)))
    }
    match intrinsicOfCode(oc) {
      case Some(op) -> return Intrinsic(op = op)
      case None -> {
        readFail(r, "unknown intrinsic " + toString(oc))
        return Intrinsic(op = IoAdd)
      }
    }
  }
  if ct == 3 {
    val iface = readSym(r, it)
    val ifaceArgs = readTyList(r, it)
    val method = readSym(r, it)
    return Interface(iface = iface, ifaceArgs = ifaceArgs, method = method, typeArgs = readTyList(r, it))
  }
  if ct == 4 {
    return Indirect(fnValue = readExpr(r, it))
  }
  readFail(r, "unknown callee tag " + toString(ct))
  Intrinsic(op = IoAdd)
}

func putArgsFull(w: in IfaceWriter, it: in DefPathInterner, args: in List[TArg]) {
  putU(w, args.count)
  for a in args {
    match a {
      case TArgIn(v) -> {
        putU(w, 0)
        putExpr(w, it, v)
      }
      case TArgOut(p) -> {
        putU(w, 1)
        putPlace(w, it, p)
      }
      case TArgInout(p) -> {
        putU(w, 2)
        putPlace(w, it, p)
      }
    }
  }
}

func readArgsFull(r: in IfaceReader, it: in DefPathInterner): List[TArg] {
  val n = readCount(r)
  val res: List[TArg] = newList()
  var k = 0
  while k < n and not r.failed {
    val m = readU(r)
    if m == 0 {
      res.add(TArgIn(value = readExpr(r, it)))
    } else if m == 1 {
      res.add(TArgOut(place = readPlace(r, it)))
    } else if m == 2 {
      res.add(TArgInout(place = readPlace(r, it)))
    } else {
      readFail(r, "unknown argument mode " + toString(m))
    }
    k = k + 1
  }
  res
}

/// Whether a call is of the form tag 2 of `iface_expr.l` records: a direct, host or intrinsic callee
/// and by-value arguments only.
pub func callIsSimple(callee: in Callee, args: in List[TArg]): Bool {
  val calleeOk = match callee {
    case Direct(_, _) -> true
    case Extern(_) -> true
    case Intrinsic(_) -> true
    case _ -> false
  }
  if not calleeOk {
    return false
  }
  for a in args {
    match a {
      case TArgIn(_) -> ()
      case _ -> return false
    }
  }
  true
}

// ── Expressions of the remaining kinds ───────────────────────────────────────
func assignCode(k: in AssignKind): Int {
  match k {
    case AkSet -> 0
    case AkAdd -> 1
    case AkSub -> 2
    case AkMul -> 3
    case AkDiv -> 4
    case AkMod -> 5
  }
}

func assignOfCode(c: in Int): Option[AssignKind] {
  match c {
    case 0 -> Some(value = AkSet)
    case 1 -> Some(value = AkAdd)
    case 2 -> Some(value = AkSub)
    case 3 -> Some(value = AkMul)
    case 4 -> Some(value = AkDiv)
    case 5 -> Some(value = AkMod)
    case _ -> None
  }
}

/// Writes an expression of a kind `iface_expr.l` has no tag for (tags 16 and up), and the complete call
/// and index forms.  Called with the node's type already written.
pub func putExprMore(w: in IfaceWriter, it: in DefPathInterner, e: in TExpr) {
  match e.kind {
    case XValueParam(owner, index) -> {
      putU(w, 16)
      putSym(w, it, owner)
      putU(w, index)
    }
    case XCall(callee, args) -> {
      putU(w, 17)
      putCalleeFull(w, it, callee)
      putArgsFull(w, it, args)
    }
    case XCopy(base, updates) -> {
      putU(w, 18)
      putExpr(w, it, base)
      putU(w, updates.count)
      for u in updates {
        putFieldRef(w, it, u.field)
        putExpr(w, it, u.value)
      }
    }
    case XArrayCopy(inner) -> {
      putU(w, 19)
      putExpr(w, it, inner)
    }
    case XZeroValue(ty) -> {
      putU(w, 20)
      putTy(w, it, ty)
    }
    case XInterp(parts) -> {
      putU(w, 21)
      putExprs(w, it, parts)
    }
    case XRange(lo, hi, inclusive) -> {
      putU(w, 22)
      putExpr(w, it, lo)
      putExpr(w, it, hi)
      putBool(w, inclusive)
    }
    case XMatch(scrut, arms, exhaustive) -> {
      putU(w, 23)
      putExpr(w, it, scrut)
      putBool(w, exhaustive)
      putU(w, arms.count)
      for a in arms {
        putPat(w, it, a.pat)
        putOptExpr(w, it, a.guard)
        putExpr(w, it, a.body)
      }
    }
    case XBlock(stmts, tail) -> {
      putU(w, 24)
      putU(w, stmts.count)
      for s in stmts {
        putStmt(w, it, s)
      }
      putOptExpr(w, it, tail)
    }
    case XUnsafe(body) -> {
      putU(w, 25)
      putExpr(w, it, body)
    }
    case XLambda(params, captures, body) -> {
      putU(w, 26)
      putU(w, captures.count)
      for c in captures {
        putLocalRef(w, c.local)
        putU(w, match c.mode { case CmByValue -> 0; case CmByRef -> 1 })
      }
      putU(w, params.count)
      for p in params {
        putLocalDecl(w, it, p)
      }
      putExpr(w, it, body)
    }
    case XAwait(inner) -> {
      putU(w, 27)
      putExpr(w, it, inner)
    }
    case XSpawn(inner) -> {
      putU(w, 28)
      putExpr(w, it, inner)
    }
    case XYield(inner) -> {
      putU(w, 29)
      putExpr(w, it, inner)
    }
    case XPropagate(inner) -> {
      putU(w, 30)
      putExpr(w, it, inner)
    }
    case XAssign(place, op, value) -> {
      putU(w, 31)
      putPlace(w, it, place)
      putU(w, assignCode(op))
      putExpr(w, it, value)
    }
    case XIndex(recv, idx, how) -> {
      putU(w, 32)
      putExpr(w, it, recv)
      putExpr(w, it, idx)
      putIndexKindFull(w, it, how)
    }
    case _ -> {
      writeFail(w, "an expression of a kind the interface cannot record")
      putU(w, 16)
      putSym(w, it, internDefPath(it, topDefPath("", "")))
      putU(w, 0)
    }
  }
}

/// Reads an expression of tag 16 or more (`putExprMore`).  `ty` is the node's type, read already.
pub func readExprMore(r: in IfaceReader, it: in DefPathInterner, ty: in Ty, tag: in Int): TExpr {
  match tag {
    case 16 -> {
      val owner = readSym(r, it)
      mkNode(ty, XValueParam(owner = owner, index = readU(r)))
    }
    case 17 -> {
      val callee = readCalleeFull(r, it)
      mkNode(ty, XCall(callee = callee, args = readArgsFull(r, it)))
    }
    case 18 -> {
      val base = readExpr(r, it)
      val n = readCount(r)
      val updates: List[TFieldUpdate] = newList()
      var k = 0
      while k < n and not r.failed {
        val f = readFieldRef(r, it)
        updates.add(TFieldUpdate(field = f, value = readExpr(r, it)))
        k = k + 1
      }
      mkNode(ty, XCopy(base = base, updates = updates))
    }
    case 19 -> mkNode(ty, XArrayCopy(inner = readExpr(r, it)))
    case 20 -> mkNode(ty, XZeroValue(ty = readTy(r, it)))
    case 21 -> mkNode(ty, XInterp(parts = readExprs(r, it)))
    case 22 -> {
      val lo = readExpr(r, it)
      val hi = readExpr(r, it)
      mkNode(ty, XRange(lo = lo, hi = hi, inclusive = readBool(r)))
    }
    case 23 -> {
      val scrut = readExpr(r, it)
      val exhaustive = readBool(r)
      val n = readCount(r)
      val arms: List[TArm] = newList()
      var k = 0
      while k < n and not r.failed {
        val pat = readPat(r, it)
        val guard = readOptExpr(r, it)
        arms.add(TArm(pat = pat, guard = guard, body = readExpr(r, it)))
        k = k + 1
      }
      mkNode(ty, XMatch(scrutinee = scrut, arms = arms, exhaustive = exhaustive))
    }
    case 24 -> {
      val n = readCount(r)
      val stmts: List[TStmt] = newList()
      var k = 0
      while k < n and not r.failed {
        stmts.add(readStmt(r, it))
        k = k + 1
      }
      mkNode(ty, XBlock(stmts = stmts, tail = readOptExpr(r, it)))
    }
    case 25 -> mkNode(ty, XUnsafe(body = readExpr(r, it)))
    case 26 -> {
      val nc = readCount(r)
      val captures: List[Capture] = newList()
      var k = 0
      while k < nc and not r.failed {
        val slot = readU(r)
        val mc = readU(r)
        captures.add(Capture(local = LocalId(id = slot), mode = if mc == 1 { CmByRef } else { CmByValue }))
        k = k + 1
      }
      val np = readCount(r)
      val params: List[LocalDecl] = newList()
      var j = 0
      while j < np and not r.failed {
        params.add(readLocalDecl(r, it))
        j = j + 1
      }
      mkNode(ty, XLambda(params = params, captures = captures, body = readExpr(r, it)))
    }
    case 27 -> mkNode(ty, XAwait(inner = readExpr(r, it)))
    case 28 -> mkNode(ty, XSpawn(inner = readExpr(r, it)))
    case 29 -> mkNode(ty, XYield(inner = readExpr(r, it)))
    case 30 -> mkNode(ty, XPropagate(inner = readExpr(r, it)))
    case 31 -> {
      val place = readPlace(r, it)
      val oc = readU(r)
      match assignOfCode(oc) {
        case Some(op) -> mkNode(ty, XAssign(place = place, op = op, value = readExpr(r, it)))
        case None -> {
          readFail(r, "unknown assignment operator " + toString(oc))
          unitExpr()
        }
      }
    }
    case 32 -> {
      val recv = readExpr(r, it)
      val idx = readExpr(r, it)
      mkNode(ty, XIndex(recv = recv, idx = idx, how = readIndexKindFull(r, it)))
    }
    case _ -> {
      readFail(r, "unknown expression tag " + toString(tag))
      unitExpr()
    }
  }
}
