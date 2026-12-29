//! typechecker_hoist.l - which expressions make the typed IR bind earlier
//! operands to locals (#7823): one that awaits or propagates (`?`), or holds a
//! `try` statement in a block, outside a lambda or `spawn` body.  The checker
//! records the types of the operands bound ahead of them.
package Lyric.TypeChecker

import Std.Core
import Std.Collections
import Lyric.Lexer
import Lyric.Parser

pub func exprHasHoistHazard(e: in Expr): Bool {
  match e.kind {
    case EPropagate(_) -> true
    case EAwait(_) -> true
    case ELambda(_, _) -> false
    case ESpawn(_) -> false
    case ETry(_) -> false
    case EParen(inner) -> exprHasHoistHazard(inner)
    case ETuple(exprs) -> anyHasHoistHazard(exprs)
    case EList(exprs) -> anyHasHoistHazard(exprs)
    case EIf(cond, thenB, elseO, _) -> exprHasHoistHazard(cond) or branchHasHoistHazard(thenB) or
      (match elseO { case Some(eb) -> branchHasHoistHazard(eb); case None -> false })
    case EMatch(scrutinee, arms) -> {
      var found = exprHasHoistHazard(scrutinee)
      for arm in arms {
        found = found or (match arm.guard { case Some(g) -> exprHasHoistHazard(g); case None -> false }) or
          branchHasHoistHazard(arm.body)
      }
      found
    }
    case EYield(inner) -> exprHasHoistHazard(inner)
    case ECall(fn, args) -> {
      var found = exprHasHoistHazard(fn)
      for a in args {
        found = found or exprHasHoistHazard(callArgExpr(a))
      }
      found
    }
    case ETypeApp(fn, _) -> exprHasHoistHazard(fn)
    case EIndex(receiver, indices) -> exprHasHoistHazard(receiver) or anyHasHoistHazard(indices)
    case EMember(receiver, _) -> exprHasHoistHazard(receiver)
    case EPrefix(_, operand) -> exprHasHoistHazard(operand)
    case EBinop(_, lhs, rhs) -> exprHasHoistHazard(lhs) or exprHasHoistHazard(rhs)
    case ERange(bound) -> match bound {
      case RBClosed(lo, hi) -> exprHasHoistHazard(lo) or exprHasHoistHazard(hi)
      case RBHalfOpen(lo, hi, _) -> exprHasHoistHazard(lo) or exprHasHoistHazard(hi)
      case RBLowerOpen(hi) -> exprHasHoistHazard(hi)
      case RBUpperOpen(lo) -> exprHasHoistHazard(lo)
    }
    case EAssign(target, _, value) -> exprHasHoistHazard(target) or exprHasHoistHazard(value)
    case EBlock(blk) -> blockHasHoistHazard(blk)
    case EUnsafe(blk) -> blockHasHoistHazard(blk)
    case EInterpolated(segments) -> {
      var found = false
      for s in segments {
        found = found or (match s { case ISExpr(x) -> exprHasHoistHazard(x); case ISText(_, _) -> false })
      }
      found
    }
    case EOld(inner) -> exprHasHoistHazard(inner)
    case EForall(_, whereOpt, body, _) -> exprHasHoistHazard(body) or
      (
        match whereOpt {
          case Some(w) -> exprHasHoistHazard(w)
          case None -> false
        }
      )
    case EExists(_, whereOpt, body, _) -> exprHasHoistHazard(body) or
      (
        match whereOpt {
          case Some(w) -> exprHasHoistHazard(w)
          case None -> false
        }
      )
    case _ -> false
  }
}

func anyHasHoistHazard(es: in List[Expr]): Bool {
  var found = false
  for e in es {
    found = found or exprHasHoistHazard(e)
  }
  found
}

func branchHasHoistHazard(b: in ExprOrBlock): Bool {
  match b {
    case EOBExpr(e) -> exprHasHoistHazard(e)
    case EOBBlock(blk) -> blockHasHoistHazard(blk)
  }
}

func blockHasHoistHazard(blk: in Block): Bool {
  var found = false
  for s in blk.statements {
    found = found or statementHasHoistHazard(s)
  }
  found
}

func statementHasHoistHazard(s: in Statement): Bool {
  match s.kind {
    case SLocal(binding) -> match binding {
      case LBVal(_, _, init) -> exprHasHoistHazard(init)
      case LBLet(_, _, init) -> exprHasHoistHazard(init)
      case LBVar(_, _, initOpt) -> match initOpt {
        case Some(init) -> exprHasHoistHazard(init)
        case None -> false
      }
    }
    case SAssign(target, _, value) -> exprHasHoistHazard(target) or exprHasHoistHazard(value)
    case SReturn(valOpt) -> match valOpt { case Some(e) -> exprHasHoistHazard(e); case None -> false }
    case SThrow(e) -> exprHasHoistHazard(e)
    case SExpr(e) -> exprHasHoistHazard(e)
    case SWhile(_, cond, body) -> exprHasHoistHazard(cond) or blockHasHoistHazard(body)
    case SFor(_, _, iter, body) -> exprHasHoistHazard(iter) or blockHasHoistHazard(body)
    case SLoop(_, body) -> blockHasHoistHazard(body)
    case SScope(_, body) -> blockHasHoistHazard(body)
    case SDefer(body) -> blockHasHoistHazard(body)
    // A `try` statement is bound ahead of like a `?`: entering its protected region with operands pending is unsafe.
    case STry(_, _, _) -> true
    case SInvariant(e) -> exprHasHoistHazard(e)
    case SRule(lhs, rhs) -> exprHasHoistHazard(lhs) or exprHasHoistHazard(rhs)
    case _ -> false
  }
}
