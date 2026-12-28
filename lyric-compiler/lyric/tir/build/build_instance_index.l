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
  /// The classes restored packages record, by instance key (`Lib::Box[UInt]`): their declarations name them before this build has
  /// monomorphised anything.
  recorded: Map[String, String] = newMap()
  tables: Map[String, TyConvCtx] = newMap()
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

/// Register the class `className` a restored package records for the instance `key` of the generic `headName`.
pub func indexRecordedInstance(
  ix: in InstanceTypeIndex, headName: in String, key: in String, className: in String
): Unit {
  if not ix.heads.containsKey(headName) {
    ix.heads.add(headName, true)
  }
  if not ix.recorded.containsKey(key) {
    ix.recorded.add(key, className)
  }
}

/// Register the table that resolves the types written in the package `pkg`.
pub func indexPackageTable(ix: in InstanceTypeIndex, pkg: in String, tbl: in SymbolTable): Unit {
  if not ix.tables.containsKey(pkg) {
    ix.tables.add(pkg, newTyConvCtx(tbl))
  }
}

/// The type `te` names, read in `ctx`, or `None` when it does not resolve there.
func resolvedTy(ctx: in TyConvCtx, te: in TypeExpr): Option[Ty] {
  val diags: List[Diagnostic] = newList()
  match tyOfType(ctx, resolveType(ctx.tbl, newGenericContext(), diags, te)) {
    case Ok(t) -> if diags.count == 0 { Some(value = t) } else { None }
    case Err(_) -> None
  }
}

/// The class of the instance `t` (read with `ctx`) names, when the index has one.
func classOfTy(ix: in InstanceTypeIndex, ctx: in TyConvCtx, t: in Ty): Option[String] {
  instanceClassOfNamed(ix, ctx.tbl.interner, t)
}

/// The class of the instance the resolved type `t` names, when the index has one.
pub func instanceClassOfNamed(ix: in InstanceTypeIndex, interner: in DefPathInterner, t: in Ty): Option[String] {
  match t {
    case TNamed(sym, args) -> {
      for inst in ix.instances {
        if inst.origin.id == sym.id and tyListEq(inst.args, args) {
          return Some(value = inst.className)
        }
      }
      if ix.recorded.count == 0 {
        None
      } else {
        mapGet(ix.recorded, canonicalTyKey(interner, t))
      }
    }
    case _ -> None
  }
}

/// The class of the instance the written type `te` of package `pkg` names, or `None` when it names no instance.
/// A type that mentions a type parameter resolves to an error here and is not one.
pub func instanceClassOfType(ix: in InstanceTypeIndex, pkg: in String, te: in TypeExpr): Option[String] {
  if ix.heads.count == 0 {
    return None
  }
  val head = match te.kind {
    case TGenericApp(h, _) -> if h.segments.count > 0 { h.segments[h.segments.count - 1] } else { "" }
    case _ -> return None
  }
  if not ix.heads.containsKey(head) {
    return None
  }
  match mapGet(ix.tables, pkg) {
    case Some(ctx) -> match resolvedTy(ctx, te) { case Some(t) -> return classOfTy(ix, ctx, t); case None -> () }
    case None -> ()
  }
  // A declaration of a package with no table of its own (a restored one): the first build package that resolves it.
  for name in mapKeys(ix.tables) {
    match mapGet(ix.tables, name) {
      case Some(ctx) -> match resolvedTy(ctx, te) { case Some(t) -> return classOfTy(ix, ctx, t); case None -> () }
      case None -> ()
    }
  }
  None
}
