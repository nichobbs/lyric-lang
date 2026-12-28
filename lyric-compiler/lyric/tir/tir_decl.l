//! tir_decl.l - Lyric.Tir: the type declarations of a package (docs/70 §6.2, §8, #8894).
//!
//! What a backend builds a class, field, token or layout header from: the kind of each declared type, its
//! parameters, and its fields, cases and members in declaration order, every written type resolved to a `Ty`.
//! `Lyric.Tir.Build` makes them for a package of the build and `Lyric.Iface.typeDeclsOfIface` for a restored
//! one, so a backend has one consumer for both.  A type alias has no declaration here: every `Ty` that names
//! one is already its target.
//!
//! A type's own parameters are `TParam(owner = the type, i)` everywhere in its declaration, its members
//! included, and a member's own parameters are `TParam(owner = the member, i)`.  (A member's `TFnDecl` puts the
//! type's parameters in front of its own instead, D579.)  `Self` written in a member's signature is
//! `tySelfOf(the type)`, for a record or protected type as for an interface: a backend emits it as an erased
//! slot, which the type it stands for no longer says.
package Lyric.Tir

import Std.Core
import Std.Collections
import Lyric.Symbols

/// What a type declaration is, with what only that kind has.
pub union TTypeKind {
  /// `isRef`: values have identity, because the record is a `ref record` or has a `var` field (D157, D222); one
  /// that derives `Equals` still compares by its fields.  `isForeign`: a C-layout struct (D188).
  case TdRecord(isExposed: Bool, isRef: Bool, isForeign: Bool)
  case TdUnion
  case TdEnum
  /// `hasBody` is false for `opaque type X` with no representation, which no backend emits.  `nativeDtor` is the
  /// C symbol of `@nativeDtor("symbol")`, empty when the annotation names none (N0104), `None` without one.
  case TdOpaque(hasBody: Bool, isProjectable: Bool, nativeDtor: Option[String])
  case TdProtected
  case TdInterface
  /// `type X = Under`; a range subtype's underlying type is a `TRefined`.
  case TdDistinct(underlying: Ty)
  /// An `extern type`: the host type as the declaration spells it, with the generic arity suffix.
  case TdExtern(host: String)
}

/// A field of a record, opaque or protected type, or of a union case, where a positional field `i` is `_<i>`.
/// `mutable` is whether it is declared `var`; every field of a foreign record is writable whatever it says.  The
/// default itself is in `PackageBuild.fieldDefaults` (a restored type's in its interface): a construction in
/// TIR already has every field filled in, so a header needs only to know that there is one.
pub record TFieldDecl {
  name: String
  ty: Ty
  mutable: Bool
  hasDefault: Bool
}

/// A union or enum case.  A case's tag is its position in `TTypeDecl.cases`.
pub record TCaseDecl {
  sym: SymbolId
  name: String
  fields: List[TFieldDecl]
}

pub record TMemberParam {
  name: String
  mode: TMode
  ty: Ty
}

/// A method declared in the body of a record, protected type or interface.  `params` leaves the receiver out,
/// whether or not the source spells `self`.  `hasBody` is false for an abstract interface method and true for a
/// default one; `isEntry` marks a protected type's `entry`.
pub record TMemberDecl {
  sym: SymbolId
  name: String
  typeParams: List[TTypeParam]
  params: List[TMemberParam]
  ret: Ty
  isAsync: Bool
  hasBody: Bool
  isEntry: Bool
}

/// A type a package declares.  `fields` is empty but for a record, opaque or protected type, `cases` but for a
/// union or enum, and `members` but for a record, protected type or interface; each is in declaration order.
/// `derives` lists the markers of `@derive(...)`, or of a distinct type's `derives` clause.
pub record TTypeDecl {
  sym: SymbolId
  name: String
  kind: TTypeKind
  typeParams: List[TTypeParam]
  fields: List[TFieldDecl]
  cases: List[TCaseDecl]
  members: List[TMemberDecl]
  derives: List[String]
  /// Declared `pub` or `internal`: another package can name it.
  isExported: Bool
}

/// `@wasmImport("module", flag, ...)` as written: `module` is `None` when the first argument is not a string.  The
/// backend judges it (N0014).
pub record TWasmImport {
  module: Option[String]
  flags: List[String]
}

/// An `extern func f(...) = "symbol"` (D-N-007).  `libraries` are the names its `@library` annotations give, in order.
pub record TExternFuncDecl {
  sym: SymbolId
  name: String
  symbol: String
  params: List[TMemberParam]
  ret: Ty
  libraries: List[String]
  wasmImport: Option[TWasmImport]
}

/// A field of a `config` block.  `sym` is what a read of it names (`XGlobal`, the DefPath `Pkg::Block::field`); `dflt`
/// is `None` for a required field.
pub record TConfigField {
  sym: SymbolId
  name: String
  ty: Ty
  dflt: Option[TLit]
}

/// A module-level `config` block (docs/25), its templates already expanded.
pub record TConfigDecl {
  name: String
  fields: List[TConfigField]
}

/// An array length that is a value parameter of `owner` replaced by the known length its argument gives.
func substOwnerLen(len: in ArrayLen, owner: in SymbolId, args: in List[Ty]): ArrayLen {
  match len {
    case ALParam(o, i) -> if symbolIdEq(o, owner) and i >= 0 and i < args.count {
      match args[i] {
        case TLen(n) -> ALKnown(n = n)
        case _ -> len
      }
    } else {
      len
    }
    case _ -> len
  }
}

/// `t` with the parameters of `owner` replaced by `args`.
pub func substOwnerTy(t: in Ty, owner: in SymbolId, args: in List[Ty]): Ty {
  match t {
    case TPrim(_) -> t
    case TTuple(xs) -> TTuple(elems = substOwnerTys(xs, owner, args))
    case TNullable(i) -> TNullable(inner = substOwnerTy(i, owner, args))
    case TFunc(ps, r, asy) -> {
      val nps: List[TParamTy] = newList()
      for p in ps {
        nps.add(TParamTy(mode = p.mode, ty = substOwnerTy(p.ty, owner, args)))
      }
      TFunc(params = nps, ret = substOwnerTy(r, owner, args), isAsync = asy)
    }
    case TArray(len, e) -> TArray(len = substOwnerLen(len, owner, args), element = substOwnerTy(e, owner, args))
    case TSlice(e) -> TSlice(element = substOwnerTy(e, owner, args))
    case TNamed(sym, xs) -> TNamed(sym = sym, args = substOwnerTys(xs, owner, args))
    case TParam(o, i) -> if symbolIdEq(o, owner) and i >= 0 and i < args.count { args[i] } else { t }
    case TRefined(u, lo, hi, inc, lf, hf) -> TRefined(
      underlying = substOwnerTy(u, owner, args),
      lo = lo,
      hi = hi,
      hiInclusive = inc,
      loF = lf,
      hiF = hf
    )
    case TLen(_) -> t
    case TNever -> t
    case TException -> t
    case TExtern(h) -> TExtern(host = HostTypeRef(name = h.name, args = substOwnerTys(h.args, owner, args)))
  }
}

func substOwnerTys(xs: in List[Ty], owner: in SymbolId, args: in List[Ty]): List[Ty] {
  val res: List[Ty] = newList()
  for x in xs {
    res.add(substOwnerTy(x, owner, args))
  }
  res
}

func substOwnerFields(fs: in List[TFieldDecl], owner: in SymbolId, args: in List[Ty]): List[TFieldDecl] {
  val res: List[TFieldDecl] = newList()
  for f in fs {
    res.add(
      TFieldDecl(name = f.name, ty = substOwnerTy(f.ty, owner, args), mutable = f.mutable, hasDefault = f.hasDefault)
    )
  }
  res
}

/// `d` with its own type parameters replaced by `args`, for a backend that
/// lays out or names an instance of a generic type.  A member's own type
/// parameters stay.  The instance has no type parameters of its own.  `Err`
/// when `args` does not have one argument for each of `d`'s parameters.
/// Backends call this rather than substituting themselves: it moves into the
/// monomorphiser when that emits instantiated declarations.
pub func instantiateTypeDecl(d: in TTypeDecl, args: in List[Ty]): Result[TTypeDecl, String] {
  if args.count != d.typeParams.count {
    return Err(
      error = "type '" + d.name + "' takes " + toString(d.typeParams.count) + " type argument(s), given " +
        toString(args.count)
    )
  }
  val cases: List[TCaseDecl] = newList()
  for c in d.cases {
    cases.add(TCaseDecl(sym = c.sym, name = c.name, fields = substOwnerFields(c.fields, d.sym, args)))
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
  val inst = TTypeDecl(
    sym = d.sym,
    name = d.name,
    kind = kind,
    typeParams = newList(),
    fields = substOwnerFields(d.fields, d.sym, args),
    cases = cases,
    members = members,
    derives = d.derives,
    isExported = d.isExported
  )
  Ok(value = inst)
}
