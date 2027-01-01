//! mono_value.l - Lyric.Tir.Mono: the members of the per-length classes of a value-generic
//! protected type (docs/70 §7.3, #10574, D1690).
//!
//! On dotnet and the JVM the AST middle end makes a class per length (`Ring[3]` is `Ring__V3`,
//! D178), and the typed IR holds one generic member per protected member.  This pass writes each
//! member once per class: the value parameters read as the class's values (in types and as values),
//! the type parameters kept.  Done here, and not while a backend lowers, a generic called inside a
//! member is demanded at a known length and instantiated like any other.
package Lyric.Tir.Mono

import Std.Core
import Std.Collections
import Std.Parse as Parse
import Std.String as Str
import Lyric.Symbols
import Lyric.Tir

/// A per-length class the middle end made from a value-generic protected type: `Pkg.Ring__V3`, or
/// `Pkg.Grid__V2__V3` for two value parameters.  `values` are in the declaration's order.
pub record ValueClass {
  pkg: String
  base: String
  suffix: String
  values: List[Int]
}

/// The per-length class the declaration named `name` in package `pkg` is, or `None` when `name`
/// has no `__V<n>` suffix.
pub func valueClassOfName(pkg: in String, name: in String): Option[ValueClass] {
  var rest = name
  // Collected from the last suffix back.
  val reversed: List[Int] = newList()
  var done = false
  while not done {
    val at = Str.lastIndexOfRaw(rest, "__V")
    if at <= 0 {
      done = true
    } else {
      match Parse.parseOptInt(Str.substring(rest, at + 3)) {
        case Some(n) -> {
          reversed.add(n)
          rest = Str.substring(rest, 0, at)
        }
        case None -> {
          done = true
        }
      }
    }
  }
  if reversed.count == 0 {
    return None
  }
  val values: List[Int] = newList()
  var i = reversed.count - 1
  while i >= 0 {
    values.add(reversed[i])
    i = i - 1
  }
  Some(
    value = ValueClass(
      pkg = pkg,
      base = rest,
      suffix = Str.substring(name, rest.length, name.length - rest.length),
      values = values
    )
  )
}

/// Whether the member `d` has value parameters of its owner: a member of a value-generic type.
func hasOwnerValueParams(d: in TFnDecl): Bool {
  var i = 0
  while i < d.ownerParamCount and i < d.typeParams.count {
    if isSome(d.typeParams[i].valueTy) {
      return true
    }
    i = i + 1
  }
  false
}

/// The classes of `classes` whose protected type the member key `key` belongs to.
func valueClassesOfMember(classes: in List[ValueClass], key: in String): List[ValueClass] {
  val res: List[ValueClass] = newList()
  for c in classes {
    val prefix = c.pkg + "::" + c.base
    if key.startsWith(prefix) and key.length > prefix.length {
      val next = key.substring(prefix.length, 1)
      if next == ":" or next == "[" {
        res.add(c)
      }
    }
  }
  res
}

/// The copy of the member `d` for the class `cls`: a member of `cls` named
/// `Pkg::Ring__V3::push(..)`, its entry added to the symbol list and its name to `names`.
func valueMemberCopy(
  c: in MCtx, cls: in ValueClass, d: in TFnDecl, syms: in List[TSymEntry], names: in Map[Int, String]
): Option[TFnDecl] {
  val key = symKey(c, d.sym)
  val prefix = cls.pkg + "::" + cls.base
  val copyKey = prefix + cls.suffix + key.substring(prefix.length, key.length - prefix.length)
  val copy = internDefPathKey(c.interner, copyKey)
  val args: List[Ty] = newList()
  var typeIndex = 0
  var valueIndex = 0
  var owned = 0
  var i = 0
  while i < d.typeParams.count {
    if i < d.ownerParamCount and isSome(d.typeParams[i].valueTy) {
      if valueIndex >= cls.values.count {
        addDiag(c, "I0007", "the class " + cls.base + cls.suffix + " has too few values for " + key, Some(value = d.sym))
        return None
      }
      args.add(TLen(n = cls.values[valueIndex]))
      valueIndex = valueIndex + 1
    } else {
      args.add(TParam(owner = copy, index = typeIndex))
      typeIndex = typeIndex + 1
      if i < d.ownerParamCount {
        owned = owned + 1
      }
    }
    i = i + 1
  }
  val sub = Subst(owner = substOwnerOf(c, d), args = args, fresh = true)
  val kept: List[TTypeParam] = newList()
  i = 0
  while i < d.typeParams.count {
    val tp = d.typeParams[i]
    if not (i < d.ownerParamCount and isSome(tp.valueTy)) {
      kept.add(TTypeParam(name = tp.name, bounds = sTys(sub, tp.bounds), valueTy = tp.valueTy))
    }
    i = i + 1
  }
  val header = d.copy(sym = copy, typeParams = kept, ownerParamCount = owned)
  c.decls.add(copy.id, header)
  match mapGet(c.fnPkg, d.sym.id) {
    case Some(p) -> c.fnPkg.add(copy.id, p)
    case None -> ()
  }
  val built = mFnDecl(c, sub, copy, d).copy(
    typeParams = kept,
    ownerParamCount = owned,
    precondTexts = d.precondTexts,
    postcondTexts = d.postcondTexts
  )
  names.add(copy.id, copyKey)
  c.outNames.add(copy.id, copyKey)
  match mapGet(c.entries, d.sym.id) {
    case Some(en) -> {
      val params: List[TParamTy] = newList()
      for p in built.params {
        params.add(TParamTy(mode = p.mode, ty = p.local.ty))
      }
      val sig = match en.sig {
        case Some(s) -> Some(value = s.copy(typeParamCount = kept.count, params = params, ret = built.ret))
        case None -> None
      }
      val entry = en.copy(sym = copy, typeParamCount = kept.count, sig = sig)
      c.entries.add(copy.id, entry)
      syms.add(entry)
    }
    case None -> addDiag(c, "I0007", "the member " + key + " has no symbol entry", Some(value = d.sym))
  }
  Some(value = built)
}
