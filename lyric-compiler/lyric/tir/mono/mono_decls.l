//! mono_decls.l - Lyric.Tir.Mono: instantiated type declarations, for a backend that lays out or
//! names an instance of a generic type (docs/70 §7, #10408, D1705).
//!
//! The declarations the monomorphiser's output is made from stay generic (`TPackage.types`): a
//! declared field or signature can name an instance that no body uses, so the instances are not
//! known in advance.  A backend asks for the one it meets, here, and substitutes nothing itself.
package Lyric.Tir.Mono

import Std.Core
import Std.Collections
import Std.Parse as Parse
import Std.String as Str
import Lyric.Tir

/// `d` with its own type parameters replaced by `args`.  A member's own type parameters stay.  The
/// instance has no type parameters of its own.  `Err` when `args` does not have one argument for
/// each of `d`'s parameters.
pub func instantiateTypeDecl(d: in TTypeDecl, args: in List[Ty]): Result[TTypeDecl, String] {
  if args.count != d.typeParams.count {
    return Err(
      error = "type '" + d.name + "' takes " + toString(d.typeParams.count) + " type argument(s), given " +
        toString(args.count)
    )
  }
  val cases: List[TCaseDecl] = newList()
  for c in d.cases {
    cases.add(TCaseDecl(sym = c.sym, name = c.name, fields = instantiateFields(c.fields, d, args)))
  }
  val members: List[TMemberDecl] = newList()
  for m in d.members {
    val params: List[TMemberParam] = newList()
    for p in m.params {
      params.add(TMemberParam(name = p.name, mode = p.mode, ty = substOwnerTy(p.ty, d.sym, args)))
    }
    members.add(
      TMemberDecl(
        sym = m.sym,
        name = m.name,
        typeParams = m.typeParams,
        params = params,
        ret = substOwnerTy(m.ret, d.sym, args),
        isAsync = m.isAsync,
        hasBody = m.hasBody,
        isEntry = m.isEntry
      )
    )
  }
  val kind = match d.kind {
    case TdDistinct(underlying) -> TdDistinct(underlying = substOwnerTy(underlying, d.sym, args))
    case other -> other
  }
  Ok(
    value = TTypeDecl(
      sym = d.sym,
      name = d.name,
      kind = kind,
      typeParams = newList(),
      fields = instantiateFields(d.fields, d, args),
      cases = cases,
      members = members,
      derives = d.derives,
      isExported = d.isExported
    )
  )
}

func instantiateFields(fs: in List[TFieldDecl], d: in TTypeDecl, args: in List[Ty]): List[TFieldDecl] {
  val res: List[TFieldDecl] = newList()
  for f in fs {
    res.add(
      TFieldDecl(name = f.name, ty = substOwnerTy(f.ty, d.sym, args), mutable = f.mutable, hasDefault = f.hasDefault)
    )
  }
  res
}

/// The declaration a per-length class of a value-generic type is made from (`Ring__V3`, D169, D178),
/// with the class's lengths in place of the value parameters.
pub record PerLengthDecl {
  decl: TTypeDecl
  /// The declaration as written.
  base: TTypeDecl
  /// For each of `base`'s parameters, its length, or -1 for a type parameter.
  values: List[Int]
}

/// The per-length class `name`, over the declarations `lookup` finds by name; `None` when `name` is
/// no per-length class of one.  `__V<n>` suffixes are taken from the end, one per value parameter,
/// until what is left is a declared type that takes exactly that many values, so a declared name may
/// hold `__V` itself.  The class's type parameters stay: with `renumber`, `decl` declares them and
/// names them 0.. in order; without, `decl` declares none and they keep `base`'s positions.
pub func perLengthDecl(
  lookup: in (String) -> Option[TTypeDecl], name: in String, renumber: in Bool
): Option[PerLengthDecl] {
  val peeled: List[Int] = newList()
  var rest = name
  while true {
    val at = Str.lastIndexOfRaw(rest, "__V")
    if at <= 0 {
      return None
    }
    val n = match Parse.parseOptInt(Str.substring(rest, at + 3)) { case Some(v) -> v; case None -> return None }
    peeled.add(n)
    rest = Str.substring(rest, 0, at)
    match lookup(rest) {
      case Some(base) -> if valueParamTotal(base) == peeled.count {
        return Some(value = substituteLengths(base, peeled, renumber))
      }
      case None -> ()
    }
  }
  None
}

func valueParamTotal(d: in TTypeDecl): Int {
  var n = 0
  for tp in d.typeParams {
    if isSome(tp.valueTy) {
      n = n + 1
    }
  }
  n
}

/// `base` with the lengths `peeled` (last first) in place of its value parameters.
func substituteLengths(base: in TTypeDecl, peeled: in List[Int], renumber: in Bool): PerLengthDecl {
  val args: List[Ty] = newList()
  val values: List[Int] = newList()
  val kept: List[TTypeParam] = newList()
  var next = peeled.count - 1
  var i = 0
  for tp in base.typeParams {
    if isSome(tp.valueTy) {
      args.add(TLen(n = peeled[next]))
      values.add(peeled[next])
      next = next - 1
    } else {
      args.add(TParam(owner = base.sym, index = if renumber { kept.count } else { i }))
      values.add(-1)
      kept.add(tp)
    }
    i = i + 1
  }
  // `args` has one argument per parameter of `base`, so a failure is a builder that counted them wrongly.
  val inst = match instantiateTypeDecl(base, args) {
    case Ok(d) -> d
    case Err(why) -> panic(
      "error[I0049]: internal: a value-generic declaration was not copied per length: " +
        why
    )
  }
  PerLengthDecl(decl = if renumber { inst.copy(typeParams = kept) } else { inst }, base = base, values = values)
}
