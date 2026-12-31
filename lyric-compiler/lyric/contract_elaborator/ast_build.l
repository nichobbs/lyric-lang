//! AST node builders shared by the elaborator's lowerings (`array[N, T]`,
//! record equality and invariant checkers).
package Lyric.ContractElaborator

import Std.Core
import Std.Collections
import Lyric.Lexer
import Lyric.Parser

// The argument of `__lyric_unchecked(<arg>)`, or `None` for any other index.
func uncheckedArg(e: in Expr): Option[Expr] {
  match e.kind {
    case ECall(fn, args) -> match fn.kind {
      case EPath(p) -> if p.segments.count == 1 and p.segments[0] == arrayUncheckedIntrinsic() and args.count == 1 {
        match args[0] {
          case CAPositional(x) -> Some(value = x)
          case CANamed(_, x, _) -> Some(value = x)
        }
      } else {
        None
      }
      case _ -> None
    }
    case _ -> None
  }
}

func bin(op: in BinOp, l: in Expr, r: in Expr, sp: in Span): Expr {
  mkExpr(EBinop(op = op, lhs = l, rhs = r), sp)
}

func method1(recv: in Expr, name: in String, arg: in Expr, sp: in Span): Expr {
  val args: List[CallArg] = newList()
  args.add(CAPositional(expr = arg))
  mkExpr(ECall(fn = mkExpr(EMember(receiver = recv, memberName = name), sp), args = args), sp)
}

func method0(recv: in Expr, name: in String, sp: in Span): Expr {
  val args: List[CallArg] = newList()
  mkExpr(ECall(fn = mkExpr(EMember(receiver = recv, memberName = name), sp), args = args), sp)
}

func blockOf(stmts: in List[Statement], sp: in Span): Expr {
  mkExpr(EBlock(block = Block(statements = stmts, span = sp)), sp)
}

func typedLocal(name: in String, ty: in Option[TypeExpr], init: in Expr, sp: in Span): Statement {
  val pat = Pattern(kind = PBinding(name = name, inner = None), span = sp)
  mkStmt(SLocal(binding = LBVal(pat = pat, ty = ty, init = init)), sp)
}

func localRef(name: in String, sp: in Span): Expr {
  val segs: List[String] = newList()
  segs.add(name)
  mkExpr(EPath(path = ModulePath(segments = segs, span = sp)), sp)
}

func primTypeExpr(tn: in String, sp: in Span): TypeExpr {
  val segs: List[String] = newList()
  segs.add(tn)
  TypeExpr(kind = TRef(path = ModulePath(segments = segs, span = sp)), span = sp)
}

// An integer literal of type `tn`, spelled with that type's suffix.
func typedIntLit(tn: in String, v: in Long, sp: in Span): Expr {
  val suffix = if tn == "Long" {
    I64
  } else if tn == "UInt" {
    U32
  } else if tn == "ULong" {
    U64
  } else if tn == "Byte" {
    U8
  } else {
    I32
  }
  mkExpr(ELiteral(lit = LInt(value = v, suffix = suffix, raw = "")), sp)
}
