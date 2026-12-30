//! build_show.l - a TIR type as the checker's type, for the structural renderers of an instance (docs/70 §7.2, D1093).
//!
//! `Lyric.Tir.Mono` meets a builtin `toString` of a structured type in an instance, where the checker had a type
//! parameter and wrote no renderer.  The renderers are the checker's (`typechecker_show.l`); they are written over the
//! checker's `Type`, so the pipeline maps the instance's `Ty` back through the table of the package that will hold them.
package Lyric.Tir.Build

import Std.Core
import Std.Collections
import Lyric.Lexer
import Lyric.Symbols
import Lyric.Parser
import Lyric.TypeChecker
import Lyric.Tir as TirT

func checkerPrimOf(k: in TirT.TPrimKind): PrimType {
  match k {
    case TirT.TPBool -> PtBool
    case TirT.TPByte -> PtByte
    case TirT.TPInt -> PtInt
    case TirT.TPLong -> PtLong
    case TirT.TPUInt -> PtUInt
    case TirT.TPULong -> PtULong
    case TirT.TPNat -> PtNat
    case TirT.TPFloat -> PtFloat
    case TirT.TPDouble -> PtDouble
    case TirT.TPChar -> PtChar
    case TirT.TPString -> PtString
    case TirT.TPUnit -> PtUnit
  }
}

/// The `Std.Collections` name (`List`, `Map`, `Set`) of the host type a collection is on a target: its extern type in
/// `Std.CollectionsHost`, whose TIR type is the host's.  None for any other host type.
pub func collectionNameOfHost(host: in String): Option[String] {
  if host == "System.Collections.Generic.List`1" or host == "java.util.ArrayList" or host == "java.util.ArrayList`1" {
    return Some(value = "List")
  }
  if host == "System.Collections.Generic.Dictionary`2" or host == "java.util.HashMap" or host == "java.util.HashMap`2" {
    return Some(value = "Map")
  }
  if host == "System.Collections.Generic.HashSet`1" or host == "java.util.HashSet" or host == "java.util.HashSet`1" {
    return Some(value = "Set")
  }
  None
}

func checkerTypesOf(tbl: in SymbolTable, ts: in List[TirT.Ty]): Option[List[Type]] {
  val res: List[Type] = newList()
  for t in ts {
    match checkerTypeOf(tbl, t) {
      case Some(x) -> res.add(x)
      case None -> return None
    }
  }
  Some(value = res)
}

record DeclaredType {
  id: SymbolId
  name: String
}

/// The type `sym` names in `tbl`: by its id, and failing that by the DefPath key of its declaration (`Pkg::Name`),
/// since the TIR's id for a type read through an inferred type argument need not be the id the table registered it under.
func declaredTypeOf(tbl: in SymbolTable, sym: in SymbolId): Option[DeclaredType] {
  match symTableTypeSymbolOf(tbl, sym) {
    case Some(decl) -> return Some(value = DeclaredType(id = sym, name = decl.name))
    case None -> ()
  }
  val key = match defPathKeyOf(tbl.interner, sym) { case Some(k) -> k; case None -> return None }
  var i = tbl.symbols.count - 1
  while i >= 0 {
    val cand = tbl.symbols[i]
    match symbolTypeIdOpt(cand) {
      case Some(tid) -> if cand.originPackage + "::" + cand.name == key {
        return Some(value = DeclaredType(id = tid, name = cand.name))
      }
      case None -> ()
    }
    i = i - 1
  }
  None
}

/// The checker's type of the closed TIR type `t` over `tbl`: the types a structural renderer is written for (scalars,
/// tuples, slices, declared types applied to arguments, lengths).  None for a type the table does not declare, a built-in
/// handle or a type no renderer is written for (a function, an array, an extern type).
pub func checkerTypeOf(tbl: in SymbolTable, t: in TirT.Ty): Option[Type] {
  match t {
    case TirT.TPrim(k) -> Some(value = TyPrim(pt = checkerPrimOf(k)))
    case TirT.TTuple(xs) -> match checkerTypesOf(tbl, xs) {
      case Some(ts) -> Some(value = TyTuple(elems = ts))
      case None -> None
    }
    case TirT.TSlice(e) -> match checkerTypeOf(tbl, e) {
      case Some(x) -> Some(value = TySlice(element = x))
      case None -> None
    }
    case TirT.TNamed(sym, args) -> {
      if TirT.isBuiltinSymbol(sym) {
        return None
      }
      match declaredTypeOf(tbl, sym) {
        case Some(decl) -> match checkerTypesOf(tbl, args) {
          case Some(ts) -> Some(value = TyUser(id = decl.id, name = decl.name, args = ts))
          case None -> None
        }
        case None -> None
      }
    }
    case TirT.TArray(len, e) -> match len {
      case TirT.ALKnown(n) -> match checkerTypeOf(tbl, e) {
        case Some(x) -> Some(
          value = TyArray(
            size = Some(value = n),
            element = x,
            sizeVar = None
          )
        )
        case None -> None
      }
      case _ -> None
    }
    case TirT.TLen(n) -> Some(value = TyLen(n = n))
    case TirT.TExtern(h) -> match collectionNameOfHost(h.name) {
      case Some(nm) -> match symTableStdCollectionsHostTypeId(tbl, nm) {
        case Some(tid) -> match checkerTypesOf(tbl, h.args) {
          case Some(ts) -> Some(
            value = TyUser(
              id = tid,
              name = nm,
              args = ts
            )
          )
          case None -> None
        }
        case None -> None
      }
      case None -> None
    }
    case _ -> None
  }
}
