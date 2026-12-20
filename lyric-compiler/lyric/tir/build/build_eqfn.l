//! build_eqfn.l - the structural `==` of a record as a function (docs/70 §7, D888).
//!
//! `a == b` written at a type parameter reaches TIR as one `IoEq` on `T`; once `Lyric.Tir.Mono`
//! binds `T` to a record, that `IoEq` must mean what `==` means at the record: field by field for
//! a record that derives `Equals` or has no `var` field, identity otherwise (D157, D164).  The
//! builder holds the checker's table, so it writes the structural comparison once per record, from
//! the same `RecordEqSite` the AST pass lowers, as `__eq(a, b)`; the mono pass calls it where it
//! substitutes such an `IoEq`.
package Lyric.Tir.Build

import Std.Core
import Std.Collections
import Lyric.Lexer
import Lyric.Symbols
import Lyric.Parser
import Lyric.TypeChecker
import Lyric.Tir

/// The DefPath key of the equality function of the record keyed `recordKey` (`Pkg::Name`): a top-level
/// `Pkg::__lyric_eq_Name(Name,Name)` (a function's key carries its parameters), so a backend finds it like the construction checkers (`__lyric_checked_T`, D505).
/// None for a record whose key is not that shape.
pub func recordEqFnKey(recordKey: in String): Option[String] {
  match recordKey.indexOf("::") {
    case Some(at) -> {
      val name = recordKey.substring(at + 2, recordKey.length - at - 2)
      if name.length == 0 or name.contains("::") {
        None
      } else {
        Some(value = recordKey.substring(0, at) + "::__lyric_eq_" + name + "(" + name + "," + name + ")")
      }
    }
    case None -> None
  }
}

/// The signature entry of a function the builder synthesised, for a pass that adds it to a package.
pub func synthFnEntry(f: in TFnDecl): TSymEntry {
  ownFnEntry(f)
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
func substOwnerTy(t: in Ty, owner: in SymbolId, args: in List[Ty]): Ty {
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

/// The fields of the generic record `sym` read at the arguments `targs` of a value's type (D889): the declared field
/// types converted with the record's own parameters bound to `sym`, then replaced by `targs`.  None when a field type
/// cannot be converted.
func recordFieldsAt(env: in BuildEnv, sym: in SymbolId, targs: in List[Ty]): Option[List[TFieldSig]] {
  val tbl = env.ctx.tbl
  val names = recordGenericNamesOf(tbl, sym)
  if names.count != targs.count {
    return None
  }
  val key = match symbolOfDefId(tbl, sym) { case Some(s) -> s.name; case None -> return None }
  val own = newTyConvCtx(tbl)
  tyConvBind(own, key, sym, names)
  val res: List[TFieldSig] = newList()
  for f in fieldsOfRecord(tbl, sym) {
    val t0 = match tyOfType(own, f.ty) { case Ok(t) -> t; case Err(_) -> return None }
    res.add(TFieldSig(name = f.name, ty = substOwnerTy(t0, sym, targs), mutable = f.isMutable))
  }
  Some(value = res)
}

/// `__lyric_eq_R(a: R, b: R): Bool` for the record `decl` declared in `pkg`, when `==` on `R` is structural and the
/// builder can read every leaf path.  A generic record gets a generic function over the record's own parameters, which
/// `Lyric.Tir.Mono` instantiates for arguments whose `==` is the plain one (D889).  The declarations the body reaches
/// are added to `syms`; the function's own entry is `synthFnEntry`.  None for a record with identity or a function field.
func buildRecordEqFn(
  ctx: in TyConvCtx,
  counter: in List[Int],
  syms: in Map[Int, TSymEntry],
  pkg: in String,
  decl: in RecordDecl,
  span: in Span,
): Option[TFnDecl] {
  if decl.isForeign or valueGenericNames(decl.generics).count > 0 {
    return None
  }
  val tbl = ctx.tbl
  val names = extractGenericNames(decl.generics)
  val rsym = symTableTypeSymbolId(tbl, pkg, decl.name)
  val cargs: List[Type] = newList()
  for n in names {
    cargs.add(TyParam(name = n, owner = decl.name))
  }
  val rty = TyUser(id = rsym, name = decl.name, args = cargs)
  if not isStructuralEqRecord(tbl, rty) {
    return None
  }
  val site = match buildRecordEqSite(tbl, span, rty, false) { case Ok(s) -> s; case Err(_) -> return None }
  val key = match defPathKeyOf(tbl.interner, rsym) { case Some(k) -> k; case None -> return None }
  val fkey = match recordEqFnKey(key) { case Some(k) -> k; case None -> return None }
  val fsym = internDefPathKey(tbl.interner, fkey)
  // A generic record's parameters are bound to the function; the context is the function's own, so the binder
  // is not left registered for the package's other bodies.
  val ectx = if names.count > 0 { newTyConvCtx(tbl) } else { ctx }
  if names.count > 0 {
    tyConvBind(ectx, decl.name, fsym, names)
  }
  val env = newBuildEnvSharing(ectx, counter)
  pushScope(env)
  val ty = match tyOfType(ectx, rty) { case Ok(t) -> t; case Err(_) -> return None }
  val ad = declareLocal(env, "a", ty, false)
  val bd = declareLocal(env, "b", ty, false)
  val at = Expr(kind = ETuple(exprs = newList()), span = span)
  val body = match recordEqCore(env, at, site, localOf(env, at, ad), localOf(env, at, bd)) {
    case Some(b) -> b
    case None -> return None
  }
  if env.errors.count > 0 {
    return None
  }
  val params: List[TParamDecl] = newList()
  params.add(TParamDecl(local = ad, mode = TMIn, dflt = None))
  params.add(TParamDecl(local = bd, mode = TMIn, dflt = None))
  val tps: List[TTypeParam] = newList()
  for n in names {
    tps.add(TTypeParam(name = n, bounds = newList(), valueTy = None))
  }
  val fd = TFnDecl(
    sym = fsym,
    typeParams = tps,
    params = params,
    ret = tyBool(),
    isAsync = false,
    preconds = newList(),
    postconds = newList(),
    body = Some(value = body),
    span = span
  )
  for sk in mapKeys(env.syms) {
    match mapGet(env.syms, sk) {
      case Some(en) -> if not syms.containsKey(sk) { syms.add(sk, en) }
      case None -> ()
    }
  }
  Some(value = fd)
}
