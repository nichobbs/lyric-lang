//! build_instance_index.l - Lyric.Tir.Build: the class of a layout instance a written type names (#10291, D1539).
//!
//! `Tir.Mono` makes `Handle[UInt]` a type of its own, but a backend's signature and field typing reads the source
//! `TypeExpr`.  This index answers, for a written application of a generic type at closed arguments, the class the
//! build emits (or binds) for it, so a function signature, a field or a type argument that names it agrees with the
//! typed IR's bodies.
package Lyric.Tir.Build

import Std.Core
import Std.Collections
import Lyric.Lexer
import Lyric.Symbols
import Lyric.Parser
import Lyric.TypeChecker
import Lyric.Tir

/// An instance type: the generic declaration it was made from, its arguments and the class the backend emits for it.
pub record IndexedInstance {
  origin: SymbolId
  args: List[Ty]
  className: String
}

/// The instances of a build and, per package (by the name the backend types its source under), the table that
/// resolves the names a written type uses.
pub record InstanceTypeIndex {
  /// The bare names of the generic types that have an instance: a written type with another head is not looked up.
  heads: Map[String, Bool] = newMap()
  instances: List[IndexedInstance] = newList()
  tables: Map[String, TyConvCtx] = newMap()
  /// The table used for a package that has none of its own (a restored package's declarations, typed from their source).
  fallback: List[TyConvCtx] = newList()
}

/// Register the instance of the generic `headName` (`origin`) at `args`, emitted as `className`.
pub func indexInstance(
  ix: in InstanceTypeIndex,
  headName: in String,
  origin: in SymbolId,
  args: in List[Ty],
  className: in String,
): Unit {
  if not ix.heads.containsKey(headName) {
    ix.heads.add(headName, true)
  }
  ix.instances.add(IndexedInstance(origin = origin, args = args, className = className))
}

/// Register the table that resolves the types written in the package `pkg`.
pub func indexPackageTable(ix: in InstanceTypeIndex, pkg: in String, tbl: in SymbolTable): Unit {
  val ctx = newTyConvCtx(tbl)
  if not ix.tables.containsKey(pkg) {
    ix.tables.add(pkg, ctx)
  }
  if ix.fallback.count == 0 {
    ix.fallback.add(ctx)
  }
}

/// The class of the instance the written type `te` of package `pkg` names, or `None` when it names no instance.
/// A type that mentions a type parameter resolves to an error here and is not one.
pub func instanceClassOfType(ix: in InstanceTypeIndex, pkg: in String, te: in TypeExpr): Option[String] {
  if ix.instances.count == 0 {
    return None
  }
  val head = match te.kind {
    case TGenericApp(h, _) -> if h.segments.count > 0 { h.segments[h.segments.count - 1] } else { "" }
    case _ -> return None
  }
  if not ix.heads.containsKey(head) {
    return None
  }
  val ctx = match mapGet(ix.tables, pkg) {
    case Some(c) -> c
    case None -> if ix.fallback.count > 0 { ix.fallback[0] } else { return None }
  }
  val diags: List[Diagnostic] = newList()
  val t = match tyOfType(ctx, resolveType(ctx.tbl, newGenericContext(), diags, te)) {
    case Ok(t) -> t
    case Err(_) -> return None
  }
  match t {
    case TNamed(sym, args) -> {
      for inst in ix.instances {
        if inst.origin.id == sym.id and tyListEq(inst.args, args) {
          return Some(value = inst.className)
        }
      }
      None
    }
    case _ -> None
  }
}
