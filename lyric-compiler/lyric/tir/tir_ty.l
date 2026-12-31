//! tir_ty.l - Lyric.Tir: identities and the type language (docs/70 §6.2, D319).
//!
//! `Ty` is the type of every TIR node.  It has no error case and no inference
//! case: TIR is built only from a package that type-checked without errors, so
//! a value of this type is always a real type.  It also holds nothing the
//! checker owns (no scope, no environment, no `TypeExpr`): a declaration is
//! named by the `SymbolId` of `Lyric.Symbols`, so package interfaces (docs/70
//! §9) use the same type for the signatures they record.
//!
//! `Self` inside an interface declaration is the parameter
//! `TParam(owner = <interface>, index = selfParamIndex())`; everywhere else it
//! has already been replaced by the type it stands for.
package Lyric.Tir

import Std.Core
import Std.Collections
import Lyric.Symbols
import Std.Math as Math

/// A node of a TIR package, unique within the package (docs/70 §6.1).
pub record NodeId {
  id: Int
}

/// A local variable, parameter or pattern binding, unique within the package.
pub record LocalId {
  id: Int
}

pub func nodeIdEq(a: in NodeId, b: in NodeId): Bool {
  a.id == b.id
}

pub func localIdEq(a: in LocalId, b: in LocalId): Bool {
  a.id == b.id
}

/// The scalar types.  `Never` is `Ty.TNever`, not a member of this union.
pub union TPrimKind {
  case TPBool
  case TPByte
  case TPInt
  case TPLong
  case TPUInt
  case TPULong
  case TPNat
  case TPFloat
  case TPDouble
  case TPChar
  case TPString
  case TPUnit
}

/// How a parameter or argument passes its value.
pub union TMode {
  case TMIn
  case TMOut
  case TMInout
}

/// A parameter of a function type: its mode and its type.
pub record TParamTy {
  mode: TMode
  ty: Ty
}

/// The length of an array type.
pub union ArrayLen {
  /// `array[3, T]`.
  case ALKnown(n: Int)
  /// `array[N, T]` in a value-generic declaration: the value parameter
  /// `index` of `owner`.
  case ALParam(owner: SymbolId, index: Int)
  /// `array[_, T]`: the length is not part of the type.
  case ALUnsized
}

/// A host (extern) type: the CLR or JVM type an `extern type` names, with its
/// type arguments.  `name` is the host's own spelling (`System.Math`,
/// `java.util.ArrayList`); two extern declarations naming one host type are one
/// `HostTypeRef` (docs/70 §4.2).
pub record HostTypeRef {
  name: String
  args: List[Ty]
}

pub union Ty {
  case TPrim(kind: TPrimKind)
  case TTuple(elems: List[Ty])
  case TNullable(inner: Ty)
  case TFunc(params: List[TParamTy], ret: Ty, isAsync: Bool)
  case TArray(len: ArrayLen, element: Ty)
  case TSlice(element: Ty)
  /// A declared or built-in type applied to its arguments.  Value generic
  /// arguments are `TLen`.
  case TNamed(sym: SymbolId, args: List[Ty])
  /// A rigid generic parameter: equal only to itself.  `index` counts the
  /// declaration's own parameters, value parameters included.
  case TParam(owner: SymbolId, index: Int)
  /// A refinement of a numeric type; `lo`/`hi` are absent for an open end.  An integer range sets `lo`/`hi`; a floating one
  /// (`Double range 0.0 ..= 1.0`) sets `loF`/`hiF` instead, so a type carries one family of bounds (docs/70 section 6.2, D1327).
  case TRefined(underlying: Ty, lo: Option[Long], hi: Option[Long], hiInclusive: Bool, loF: Option[Double], hiF: Option[Double])
  /// A known length used as a value generic argument.
  case TLen(n: Int)
  case TNever
  /// The type a `catch` clause binds.
  case TException
  case TExtern(host: HostTypeRef)
}

/// The index of the `Self` parameter of an interface: `TParam(iface, -1)`.
pub func selfParamIndex(): Int {
  -1
}

pub func tyUnit(): Ty {
  TPrim(TPUnit)
}

pub func tyBool(): Ty {
  TPrim(TPBool)
}

pub func tyInt(): Ty {
  TPrim(TPInt)
}

pub func tyString(): Ty {
  TPrim(TPString)
}

pub func tySelfOf(iface: in SymbolId): Ty {
  TParam(owner = iface, index = selfParamIndex())
}

/// The ids the checker gives its built-in types (`Task[T]`, `buffer[T]`) are
/// negative: no declaration names them.
pub func isBuiltinSymbol(s: in SymbolId): Bool {
  s.id < 0
}

pub func primKindEq(a: in TPrimKind, b: in TPrimKind): Bool {
  primKindName(a) == primKindName(b)
}

pub func primKindName(k: in TPrimKind): String {
  match k {
    case TPBool -> "Bool"
    case TPByte -> "Byte"
    case TPInt -> "Int"
    case TPLong -> "Long"
    case TPUInt -> "UInt"
    case TPULong -> "ULong"
    case TPNat -> "Nat"
    case TPFloat -> "Float"
    case TPDouble -> "Double"
    case TPChar -> "Char"
    case TPString -> "String"
    case TPUnit -> "Unit"
  }
}

pub func modeEq(a: in TMode, b: in TMode): Bool {
  match a {
    case TMIn -> match b { case TMIn -> true; case _ -> false }
    case TMOut -> match b { case TMOut -> true; case _ -> false }
    case TMInout -> match b { case TMInout -> true; case _ -> false }
  }
}

pub func modeName(m: in TMode): String {
  match m {
    case TMIn -> "in"
    case TMOut -> "out"
    case TMInout -> "inout"
  }
}

func optLongEq(a: in Option[Long], b: in Option[Long]): Bool {
  match a {
    case None -> match b { case None -> true; case Some(_) -> false }
    case Some(x) -> match b { case None -> false; case Some(y) -> x == y }
  }
}

/// Equality of two optional floating bounds: the bounds are finite literals, so `==` is exact.
func optDoubleEq(a: in Option[Double], b: in Option[Double]): Bool {
  match a {
    case None -> match b { case None -> true; case Some(_) -> false }
    case Some(x) -> match b { case None -> false; case Some(y) -> x == y }
  }
}

pub func arrayLenEq(a: in ArrayLen, b: in ArrayLen): Bool {
  match a {
    case ALKnown(n) -> match b { case ALKnown(m) -> n == m; case _ -> false }
    case ALParam(o1, i1) -> match b { case ALParam(o2, i2) -> symbolIdEq(o1, o2) and i1 == i2; case _ -> false }
    case ALUnsized -> match b { case ALUnsized -> true; case _ -> false }
  }
}

pub func tyListEq(xs: in List[Ty], ys: in List[Ty]): Bool {
  if xs.count != ys.count {
    return false
  }
  var i = 0
  var ok = true
  while ok and i < xs.count {
    if not tyEq(xs[i], ys[i]) {
      ok = false
    }
    i = i + 1
  }
  ok
}

func paramTysEq(xs: in List[TParamTy], ys: in List[TParamTy]): Bool {
  if xs.count != ys.count {
    return false
  }
  var i = 0
  var ok = true
  while ok and i < xs.count {
    if not modeEq(xs[i].mode, ys[i].mode) or not tyEq(xs[i].ty, ys[i].ty) {
      ok = false
    }
    i = i + 1
  }
  ok
}

/// Whether `t` is the type of a C callback's userdata slot: `NativeUserdata`, or the older
/// `NativePtr[Byte]` spelling (D189).
pub func isUserdataSlotTy(t: in Ty): Bool {
  match t {
    case TExtern(h) -> h.name == "lyric.native.NativeUserdata" or
      (
        h.name.startsWith("lyric.native.NativePtr") and h.args.count == 1 and
          match h.args[0] { case TPrim(TPByte) -> true; case _ -> false }
      )
    case _ -> false
  }
}

/// Whether a value of type `closure` is passed as the userdata pointer `ptr`.
pub func isClosureAsPointer(closure: in Ty, ptr: in Ty): Bool {
  match closure {
    case TFunc(_, _, _) -> isUserdataSlotTy(ptr)
    case _ -> false
  }
}

/// Whether `to` is `from` with another result where `from` has a `Never` one: the same
/// parameters and asyncness.  A function that never returns is used where one returning any type is expected.
pub func isNeverFnOf(from: in Ty, to: in Ty): Bool {
  match from {
    case TFunc(fp, fr, fa) -> match to {
      case TFunc(tp, tr, ta) -> fa == ta and tyEq(fr, TNever) and not tyEq(tr, TNever) and
        paramTysEq(fp, tp)
      case _ -> false
    }
    case _ -> false
  }
}

/// Whether `callback` is the C callback type of closure type `closure`: the same result and
/// the same parameters with one userdata slot added, anywhere in the list (SDL3 puts it first).
pub func isCallbackOf(closure: in Ty, callback: in Ty): Bool {
  match closure {
    case TFunc(cp, cr, ca) -> match callback {
      case TFunc(kp, kr, ka) -> {
        if ca != ka or not tyEq(cr, kr) or kp.count != cp.count + 1 {
          return false
        }
        var slot = 0
        while slot < kp.count {
          if isUserdataSlotTy(kp[slot].ty) {
            val rest: List[TParamTy] = newList()
            var i = 0
            while i < kp.count {
              if i != slot {
                rest.add(kp[i])
              }
              i = i + 1
            }
            if paramTysEq(rest, cp) {
              return true
            }
          }
          slot = slot + 1
        }
        false
      }
      case _ -> false
    }
    case _ -> false
  }
}

/// Structural equality.  Nothing is a wildcard: a parameter equals only the
/// same parameter, and a refinement equals only a refinement with the same
/// bounds (a conversion between a refined type and its underlying type is an
/// explicit node, so TIR never relies on refinement being transparent).
pub func tyEq(a: in Ty, b: in Ty): Bool {
  match a {
    case TPrim(ka) -> match b { case TPrim(kb) -> primKindEq(ka, kb); case _ -> false }
    case TTuple(xs) -> match b { case TTuple(ys) -> tyListEq(xs, ys); case _ -> false }
    case TNullable(ia) -> match b { case TNullable(ib) -> tyEq(ia, ib); case _ -> false }
    case TFunc(p1, r1, a1) -> match b {
      case TFunc(p2, r2, a2) -> a1 == a2 and paramTysEq(p1, p2) and tyEq(r1, r2)
      case _ -> false
    }
    case TArray(l1, e1) -> match b { case TArray(l2, e2) -> arrayLenEq(l1, l2) and tyEq(e1, e2); case _ -> false }
    case TSlice(e1) -> match b { case TSlice(e2) -> tyEq(e1, e2); case _ -> false }
    case TNamed(s1, a1) -> match b { case TNamed(s2, a2) -> symbolIdEq(s1, s2) and tyListEq(a1, a2); case _ -> false }
    case TParam(o1, i1) -> match b { case TParam(o2, i2) -> symbolIdEq(o1, o2) and i1 == i2; case _ -> false }
    case TRefined(u1, lo1, hi1, inc1, lf1, hf1) -> match b {
      case TRefined(u2, lo2, hi2, inc2, lf2, hf2) -> tyEq(u1, u2) and
        optLongEq(
          lo1,
          lo2
        ) and
        optLongEq(
          hi1,
          hi2
        ) and
        inc1 == inc2 and
        optDoubleEq(
          lf1,
          lf2
        ) and
        optDoubleEq(
          hf1,
          hf2
        )
      case _ -> false
    }
    case TLen(n) -> match b { case TLen(m) -> n == m; case _ -> false }
    case TNever -> match b { case TNever -> true; case _ -> false }
    case TException -> match b { case TException -> true; case _ -> false }
    case TExtern(h1) -> match b {
      case TExtern(h2) -> h1.name == h2.name and tyListEq(h1.args, h2.args)
      case _ -> false
    }
  }
}

func renderTyList(xs: in List[Ty]): String {
  var s = ""
  var i = 0
  while i < xs.count {
    if i > 0 {
      s = s + ", "
    }
    s = s + renderTy(xs[i])
    i = i + 1
  }
  s
}

/// A floating bound as the source spells it: `toString` prints `0` for `0.0`, a range type's text keeps the `.0` (`Double range 0.0 ..= 1.0`).
pub func renderFloatBound(v: in Double): String {
  val s = toString(v)
  var plain = true
  var i = 0
  while i < s.length {
    val ch = s[i]
    if ch == '.' or ch == 'E' or ch == 'e' or ch == 'N' or ch == 'I' {
      plain = false
    }
    i = i + 1
  }
  if plain {
    s + ".0"
  } else {
    s
  }
}

func renderOptDouble(o: in Option[Double], dflt: in String): String {
  match o {
    case None -> dflt
    case Some(v) -> renderFloatBound(v)
  }
}

func renderOptLong(o: in Option[Long], dflt: in String): String {
  match o {
    case None -> dflt
    case Some(v) -> toString(v)
  }
}

/// A stable, human-readable spelling for diagnostics.  A declaration shows as
/// `#<id>`: this package does not know names, only identities.
pub func renderTy(t: in Ty): String {
  match t {
    case TPrim(k) -> primKindName(k)
    case TTuple(xs) -> "(" + renderTyList(xs) + ")"
    case TNullable(i) -> renderTy(i) + "?"
    case TFunc(ps, r, asy) -> {
      var s = if asy { "async func(" } else { "func(" }
      var i = 0
      while i < ps.count {
        if i > 0 {
          s = s + ", "
        }
        s = s + modeName(ps[i].mode) + " " + renderTy(ps[i].ty)
        i = i + 1
      }
      s + "): " + renderTy(r)
    }
    case TArray(len, e) -> match len {
      case ALKnown(n) -> "array[" + toString(n) + ", " + renderTy(e) + "]"
      case ALParam(o, i) -> "array[#" + toString(o.id) + "." + toString(i) + ", " + renderTy(e) +
        "]"
      case ALUnsized -> "array[_, " + renderTy(e) + "]"
    }
    case TSlice(e) -> "slice[" + renderTy(e) + "]"
    case TNamed(s, args) -> if args.count == 0 {
      "#" + toString(s.id)
    } else {
      "#" + toString(s.id) + "[" + renderTyList(args) + "]"
    }
    case TParam(o, i) -> "param(#" + toString(o.id) + ", " + toString(i) + ")"
    case TRefined(u, lo, hi, inc, lf, hf) -> renderTy(u) + " range " +
      (
        match lf {
          case Some(_) -> renderOptDouble(lf, "MIN")
          case None -> renderOptLong(lo, "MIN")
        }
      ) +
      (if inc { " ..= " } else { " .. " }) +
      (
        match hf {
          case Some(_) -> renderOptDouble(hf, "MAX")
          case None -> renderOptLong(hi, "MAX")
        }
      )
    case TLen(n) -> toString(n)
    case TNever -> "Never"
    case TException -> "Exception"
    case TExtern(h) -> if h.args.count == 0 {
      "extern " + h.name
    } else {
      "extern " + h.name + "[" + renderTyList(h.args) + "]"
    }
  }
}

/// `t` with the type parameters of `owner` replaced by `args` (by index): a case's field types
/// read at the arguments of the union a construction is converted to.
pub func substOwnerArgs(t: in Ty, owner: in SymbolId, args: in List[Ty]): Ty {
  substOwner(t, owner, args, None)
}

/// `t` with every `Self` of `owner`, at any depth, replaced by `selfTy`: a record's or protected type's own method
/// names the type itself by it (D521).
pub func substSelfTy(t: in Ty, owner: in SymbolId, selfTy: in Ty): Ty {
  substOwner(t, owner, newList(), Some(value = selfTy))
}

func substOwner(t: in Ty, owner: in SymbolId, args: in List[Ty], selfTy: in Option[Ty]): Ty {
  match t {
    case TPrim(_) -> t
    case TTuple(xs) -> TTuple(elems = substOwnerList(xs, owner, args, selfTy))
    case TNullable(i) -> TNullable(inner = substOwner(i, owner, args, selfTy))
    case TFunc(ps, r, asy) -> {
      val res: List[TParamTy] = newList()
      for p in ps {
        res.add(TParamTy(mode = p.mode, ty = substOwner(p.ty, owner, args, selfTy)))
      }
      TFunc(params = res, ret = substOwner(r, owner, args, selfTy), isAsync = asy)
    }
    case TArray(len, e) -> TArray(len = len, element = substOwner(e, owner, args, selfTy))
    case TSlice(e) -> TSlice(element = substOwner(e, owner, args, selfTy))
    case TNamed(s, xs) -> TNamed(sym = s, args = substOwnerList(xs, owner, args, selfTy))
    case TParam(o, i) -> if not symbolIdEq(o, owner) {
      t
    } else if i == selfParamIndex() {
      match selfTy {
        case Some(s) -> s
        case None -> t
      }
    } else if i >= 0 and i < args.count {
      args[i]
    } else {
      t
    }
    case TRefined(u, lo, hi, inc, lf, hf) -> TRefined(
      underlying = substOwner(u, owner, args, selfTy),
      lo = lo,
      hi = hi,
      hiInclusive = inc,
      loF = lf,
      hiF = hf
    )
    case TLen(_) -> t
    case TNever -> t
    case TException -> t
    case TExtern(h) -> TExtern(host = HostTypeRef(name = h.name, args = substOwnerList(h.args, owner, args, selfTy)))
  }
}

pub func substOwnerArgsList(xs: in List[Ty], owner: in SymbolId, args: in List[Ty]): List[Ty] {
  substOwnerList(xs, owner, args, None)
}

func substOwnerList(xs: in List[Ty], owner: in SymbolId, args: in List[Ty], selfTy: in Option[Ty]): List[Ty] {
  val res: List[Ty] = newList()
  for x in xs {
    res.add(substOwner(x, owner, args, selfTy))
  }
  res
}

/// The DefPath key prefix of a marker bound: `Lyric.Marker.Add`.  `Lyric.` is reserved for the compiler tree, so no user type
/// can have a key under it.
pub func markerKeyPrefix(): String {
  "Lyric.Marker."
}

/// The well-known derive markers a `where` clause may bound a type parameter by (the former AST monomorphiser's `isKnownMarker`, the checker's derive markers).
pub func markerNames(): List[String] {
  val names: List[String] = newList()
  for n in ["Add", "Sub", "Mul", "Div", "Mod", "Compare", "Hash", "Equals", "Default"] {
    names.add(n)
  }
  names
}

pub func isMarkerName(name: in String): Bool {
  markerNames().contains(name)
}

/// The symbol of the marker `name`, interned from its reserved DefPath.  It has no declaration: it may appear only in
/// `TTypeParam.bounds` (the verifier rejects it elsewhere, `symbol-defined`).
pub func markerSymbolOf(it: in DefPathInterner, name: in String): SymbolId {
  internDefPathKey(it, markerKeyPrefix() + name)
}

/// The marker a bound names, or `None` for any other type (a user type named `Add` is `App::Add`, another symbol).  Decided by the
/// interned symbol, never by the spelling of a key's last segment.
pub func markerNameOf(it: in DefPathInterner, t: in Ty): Option[String] {
  match t {
    case TNamed(sym, args) -> {
      if args.count > 0 {
        return None
      }
      for n in markerNames() {
        if markerSymbolOf(it, n).id == sym.id {
          return Some(value = n)
        }
      }
      None
    }
    case _ -> None
  }
}

/// The canonical, name-based spelling of a closed type: the same in every package and every
/// compilation, so an instance key is stable (docs/70 §4.2).
pub func canonicalTyKey(it: in DefPathInterner, t: in Ty): String {
  match t {
    case TPrim(k) -> primKindName(k)
    case TTuple(xs) -> "(" + canonicalTyKeys(it, xs) + ")"
    case TNullable(i) -> canonicalTyKey(it, i) + "?"
    case TFunc(ps, r, asy) -> {
      val parts: List[String] = newList()
      for p in ps {
        parts.add(modeName(p.mode) + " " + canonicalTyKey(it, p.ty))
      };
      (if asy { "async " } else { "" }) + "func(" + joinKeys(parts) + "):" + canonicalTyKey(it, r)
    }
    case TArray(len, e) -> match len {
      case ALKnown(n) -> "array[" + toString(n) + "," + canonicalTyKey(it, e) + "]"
      case ALParam(o, i) -> "array[param" + toString(i) + "," + canonicalTyKey(it, e) + "]"
      case ALUnsized -> "array[_," + canonicalTyKey(it, e) + "]"
    }
    case TSlice(e) -> "slice[" + canonicalTyKey(it, e) + "]"
    case TNamed(s, args) -> if args.count == 0 {
      canonicalSymKey(it, s)
    } else {
      canonicalSymKey(it, s) + "[" + canonicalTyKeys(it, args) + "]"
    }
    case TParam(o, i) -> "param(" + canonicalSymKey(it, o) + "," + toString(i) + ")"
    case TRefined(u, lo, hi, inc, lf, hf) -> canonicalTyKey(it, u) + " range " +
      (
        match lf {
          case Some(v) -> "bits:" + toString(Math.doubleToBits(v))
          case None -> match lo {
            case Some(v) -> toString(v)
            case None -> "MIN"
          }
        }
      ) +
      (if inc { "..=" } else { ".." }) +
      (
        match hf {
          case Some(v) -> "bits:" + toString(Math.doubleToBits(v))
          case None -> match hi {
            case Some(v) -> toString(v)
            case None -> "MAX"
          }
        }
      )
    case TLen(n) -> toString(n)
    case TNever -> "Never"
    case TException -> "Exception"
    case TExtern(h) -> if h.args.count == 0 {
      "extern " + h.name
    } else {
      "extern " + h.name + "[" + canonicalTyKeys(it, h.args) + "]"
    }
  }
}

/// The DefPath key of `sym`, or `#id` for one the interner has none for.
func canonicalSymKey(it: in DefPathInterner, sym: in SymbolId): String {
  match defPathKeyOf(it, sym) {
    case Some(k) -> k
    case None -> "#" + toString(sym.id)
  }
}

func joinKeys(xs: in List[String]): String {
  var s = ""
  var i = 0
  while i < xs.count {
    if i > 0 {
      s = s + ","
    }
    s = s + xs[i]
    i = i + 1
  }
  s
}

pub func canonicalTyKeys(it: in DefPathInterner, xs: in List[Ty]): String {
  val parts: List[String] = newList()
  for x in xs {
    parts.add(canonicalTyKey(it, x))
  }
  joinKeys(parts)
}
