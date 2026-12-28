//! iface_contract.l - the codec of a function's contract clauses (docs/70 §9.2, §10.1, D1180).
//!
//! A clause is a typed `TExpr` over the function's parameters, `result`, `old(..)` and quantifier
//! variables, written with `putExpr`.  A local is written as a slot, not as the builder's `LocalId`, so
//! the bytes do not depend on how many locals other functions of the package declared: a parameter's
//! slot is its position, and a quantifier variable's the next free number in the order the clause is
//! written and read.  `contractCarriable` says whether a clause is made only of kinds the codec records.
package Lyric.Iface

import Std.Core
import Std.Collections
import Lyric.Symbols
import Lyric.Tir

func clausesCarriable(xs: in List[TExpr]): Bool {
  for x in xs {
    if not contractCarriable(x) {
      return false
    }
  }
  true
}

func contractArgsCarriable(args: in List[TArg]): Bool {
  for a in args {
    match a {
      case TArgIn(v) -> if not contractCarriable(v) { return false }
      case _ -> return false
    }
  }
  true
}

/// Whether `e` is made only of the kinds `putExpr` records: the default kinds and the ones a contract
/// adds (parameters and quantifier variables, `result`, `old`, field and index reads, `if`, the
/// short-circuit operators and quantifiers).
pub func contractCarriable(e: in TExpr): Bool {
  match e.kind {
    case XLit(_) -> true
    case XLocal(_) -> true
    case XGlobal(_, _) -> true
    case XResult -> true
    case XOld(inner) -> contractCarriable(inner)
    case XCall(callee, args) -> {
      val calleeOk = match callee {
        case Direct(_, _) -> true
        case Extern(_) -> true
        case Intrinsic(_) -> true
        case Interface(_, _, _, _) -> true
        case Indirect(fv) -> contractCarriable(fv)
      }
      calleeOk and contractArgsCarriable(args)
    }
    case XConstruct(_, fields) -> clausesCarriable(fields)
    case XField(recv, _) -> contractCarriable(recv)
    case XConvert(_, inner) -> contractCarriable(inner)
    case XListLit(elems) -> clausesCarriable(elems)
    case XTuple(elems) -> clausesCarriable(elems)
    case XIf(c, t, el) -> {
      val elseOk = match el { case Some(x) -> contractCarriable(x); case None -> true }
      contractCarriable(c) and contractCarriable(t) and elseOk
    }
    case XShort(_, lhs, rhs) -> contractCarriable(lhs) and contractCarriable(rhs)
    case XIndex(recv, idx, how) -> {
      val howOk = match how {
        case IkArray -> true
        case IkSlice -> true
        case IkString -> true
        case IkList -> true
        case IkMap -> true
        case IkBuffer -> true
        case _ -> false
      }
      howOk and contractCarriable(recv) and contractCarriable(idx)
    }
    case XForall(_, wh, body) -> {
      val whOk = match wh { case Some(x) -> contractCarriable(x); case None -> true }
      whOk and contractCarriable(body)
    }
    case XExists(_, wh, body) -> {
      val whOk = match wh { case Some(x) -> contractCarriable(x); case None -> true }
      whOk and contractCarriable(body)
    }
    // The body codec records patterns, statements and lambdas, so these need only their expressions checked.
    case XMatch(scrut, arms, _) -> contractCarriable(scrut) and armsCarriable(arms)
    case XBlock(stmts, tail) -> stmtsCarriable(stmts) and
      (match tail { case Some(x) -> contractCarriable(x); case None -> true })
    case XLambda(_, _, body) -> contractCarriable(body)
    case XInterp(parts) -> clausesCarriable(parts)
    case XRange(lo, hi, _) -> contractCarriable(lo) and contractCarriable(hi)
    case _ -> false
  }
}

func armsCarriable(arms: in List[TArm]): Bool {
  for a in arms {
    val guardOk = match a.guard { case Some(g) -> contractCarriable(g); case None -> true }
    if not (guardOk and contractCarriable(a.body)) {
      return false
    }
  }
  true
}

/// The statements a value block of a clause can hold: bindings and expressions.  Control flow out of the clause
/// (`return`, `break`, loops) is not recorded.
func stmtsCarriable(stmts: in List[TStmt]): Bool {
  for st in stmts {
    val ok = match st.kind {
      case TsLet(_, init) -> contractCarriable(init)
      case TsExpr(e) -> contractCarriable(e)
      case _ -> false
    }
    if not ok {
      return false
    }
  }
  true
}

/// Starts a clause: the parameters take their positions as slots and quantifier variables count on from
/// the parameter count.
func beginClauseWrite(w: in IfaceWriter, paramLocals: in List[Int]) {
  for k0 in mapKeys(w.locals) {
    w.locals.remove(k0)
  }
  var k = 0
  while k < paramLocals.count {
    w.locals.add(paramLocals[k], k)
    k = k + 1
  }
  w.nextSlot = paramLocals.count
}

func putClauses(w: in IfaceWriter, it: in DefPathInterner, paramLocals: in List[Int], cs: in List[IfClause]) {
  putU(w, cs.count)
  for c in cs {
    beginClauseWrite(w, paramLocals)
    putExpr(w, it, c.expr)
    putStr(w, c.text)
  }
}

func readClauses(r: in IfaceReader, it: in DefPathInterner, paramCount: in Int): List[IfClause] {
  val n = readCount(r)
  val res: List[IfClause] = newList()
  var k = 0
  while k < n and not r.failed {
    r.nextSlot = paramCount
    val e = readExpr(r, it)
    res.add(IfClause(expr = e, text = readStr(r)))
    k = k + 1
  }
  res
}

/// Writes a function's contract after its detail (format version 9).
pub func putContracts(w: in IfaceWriter, it: in DefPathInterner, c: in IfContracts) {
  putU(w, c.paramLocals.count)
  putBool(w, c.complete)
  putBool(w, c.postComplete)
  putEntries(w, it, c.entries)
  putClauses(w, it, c.paramLocals, c.pre)
  putClauses(w, it, c.paramLocals, c.post)
}

/// Reads what `putContracts` wrote.
pub func readContracts(r: in IfaceReader, it: in DefPathInterner): IfContracts {
  // A parameter count is not a count of the bytes that follow, so `readCount`'s bound does not apply to it.
  val paramCount = readU(r)
  if paramCount > 65536 {
    readFail(r, "parameter count " + toString(paramCount) + " is out of range")
  }
  val complete = readBool(r)
  // `postComplete` is part of format 9 itself: no format-9 artifact was written before it existed, and a
  // format-8 file is read by `readIfacePrelude` before this point.
  val postComplete = readBool(r)
  val entries = readEntries(r, it)
  val pre = readClauses(r, it, paramCount)
  val post = readClauses(r, it, paramCount)
  val slots: List[Int] = newList()
  var k = 0
  while k < paramCount and not r.failed {
    slots.add(k)
    k = k + 1
  }
  IfContracts(
    paramLocals = slots,
    pre = pre,
    post = post,
    complete = complete,
    postComplete = postComplete,
    entries = entries
  )
}

/// The contract recorded for the function declared at the DefPath key `fnKey` in `i`.
pub func contractsOf(i: in Iface, fnKey: in String): Option[IfContracts] {
  for d in i.decls {
    if defPathKey(d.path) == fnKey {
      return d.contracts
    }
  }
  None
}

/// Writes a function's carried body (format version 10).
pub func putBody(w: in IfaceWriter, it: in DefPathInterner, b: in IfBody) {
  putU(w, b.paramLocals.count)
  putEntries(w, it, b.entries)
  beginClauseWrite(w, b.paramLocals)
  putExpr(w, it, b.body)
}

/// Reads what `putBody` wrote.
pub func readBody(r: in IfaceReader, it: in DefPathInterner): IfBody {
  val paramCount = readU(r)
  if paramCount > 65536 {
    readFail(r, "parameter count " + toString(paramCount) + " is out of range")
  }
  val entries = readEntries(r, it)
  r.nextSlot = paramCount
  val body = readExpr(r, it)
  val slots: List[Int] = newList()
  var k = 0
  while k < paramCount and not r.failed {
    slots.add(k)
    k = k + 1
  }
  IfBody(paramLocals = slots, body = body, entries = entries)
}

/// Writes a type's invariants (format version 11).
pub func putInvariants(w: in IfaceWriter, it: in DefPathInterner, v: in IfInvariants) {
  putBool(w, v.complete)
  putEntries(w, it, v.entries)
  val locals: List[Int] = newList()
  locals.add(v.selfLocal)
  putClauses(w, it, locals, v.clauses)
}

/// Reads what `putInvariants` wrote: the value of the type is slot 0, binders follow.
pub func readInvariants(r: in IfaceReader, it: in DefPathInterner): IfInvariants {
  val complete = readBool(r)
  val entries = readEntries(r, it)
  val clauses = readClauses(r, it, 1)
  IfInvariants(selfLocal = 0, clauses = clauses, complete = complete, entries = entries)
}
