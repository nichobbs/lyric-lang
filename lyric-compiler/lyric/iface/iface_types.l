//! iface_types.l - the declarations a backend builds headers from, read from a package interface (docs/70 §8,
//! #8894): the counterpart, for a restored or prebuilt package, of what `Lyric.Tir.Build` puts in
//! `TPackage.types` and `TPackage.externFuncs` for a package of the build.
//!
//! An interface lists its declarations by path and records where each stood in the source
//! (`IfAttrs.position`); the lists made here are back in source order.  Only what the package exports is in them.
package Lyric.Iface

import Std.Core
import Std.Collections
import Std.Sort as Sort
import Lyric.Symbols
import Lyric.Tir

/// The type and `extern func` declarations of an interface.  A `config` block has no declaration in one: another
/// package never reads its fields.  Nor does an interface record what only the declaring package's own build needs,
/// so an opaque type is never `isProjectable` and has no `nativeDtor` here, and an `extern func` has no `libraries`
/// and no `wasmImport`: a native prebuilt archive's record lists its destructors and libraries (docs/76).
pub record IfTypeDecls {
  types: List[TTypeDecl]
  externFuncs: List[TExternFuncDecl]
  /// The package's own functions, hidden ones included, with their parameters as written (a receiver too).  The
  /// methods of a type are its `TTypeDecl.members`.
  funcs: List[TMemberDecl] = newList()
  /// The package's module values and their types.
  values: List[IfValueType] = newList()
  /// The `impl` blocks of the package's exported types.  An `impl`'s members are the interface's, so a consumer
  /// takes their signatures from the interface's declaration at these arguments and this target.
  impls: List[IfImplType] = newList()
}

pub record IfValueType {
  name: String
  ty: Ty
}

pub record IfImplType {
  target: Ty
  iface: SymbolId
  ifaceArgs: List[Ty]
}

/// The declarations of `i`, whose symbols are those of `it`, the interner it was decoded with.  `Err` when the
/// interface does not say enough to lay the types out as their package did.
pub func typeDeclsOfIface(i: in Iface, it: in DefPathInterner): Result[IfTypeDecls, String] {
  val errs: List[String] = newList()
  val res = IfTypeDecls(types = newList(), externFuncs = newList())
  val inOrder = Sort.sort(i.decls.toArray(), { a, b -> a.attrs.position - b.attrs.position })
  val children: Map[String, List[IfDecl]] = newMap()
  for d in inOrder {
    if d.path.segments.count == 2 {
      val owner = d.path.pkg + "::" + d.path.segments[0]
      match mapGet(children, owner) {
        case Some(ds) -> ds.add(d)
        case None -> {
          val ds: List[IfDecl] = newList()
          ds.add(d)
          children.add(owner, ds)
        }
      }
    }
  }
  for d in inOrder {
    match d.detail {
      case IfDImpl(_, iface, target) -> match iface {
        case TNamed(sym, args) -> res.impls.add(
          IfImplType(
            target = target,
            iface = sym,
            ifaceArgs = args
          )
        )
        case _ -> ()
      }
      case IfDFunc(_, _, _, _, _, _, _) -> if d.path.segments.count == 2 and isDottedSegment(d.path.segments[1]) {
        addFunc(d, d.path.segments[0] + "." + segmentName(d.path.segments[1]), it, res)
      }
      case _ -> ()
    }
  }
  for d in inOrder {
    if d.path.segments.count == 1 {
      val nested = match mapGet(children, defPathKey(d.path)) { case Some(ds) -> ds; case None -> newList() }
      match typeDeclOf(d, nested, it, errs) {
        case Some(td) -> {
          if not d.attrs.carried {
            errs.add(defPathKey(d.path) + ": the interface records no attributes")
          }
          res.types.add(td)
        }
        case None -> match externFuncOf(d, it) {
          case Some(x) -> res.externFuncs.add(x)
          case None -> addValueOrFunc(d, it, res)
        }
      }
    }
  }
  if errs.count > 0 {
    return Err(error = errs[0])
  }
  Ok(value = res)
}

func typeDeclOf(d: in IfDecl, nested: in List[IfDecl], it: in DefPathInterner, errs: in List[String]): Option[TTypeDecl] {
  match d.detail {
    case IfDRecord(tps, fs) -> {
      val fields = fieldDeclsOf(fs)
      val kind: TTypeKind = match d.kind {
        case IfKRecord -> TdRecord(
          isExposed = false,
          isRef = d.attrs.isRef,
          isForeign = d.attrs.isForeign
        )
        case IfKExposedRecord -> TdRecord(
          isExposed = true,
          isRef = anyMutable(fields),
          isForeign = false
        )
        case IfKProtected -> TdProtected
        case IfKOpaque -> TdOpaque(hasBody = true, isProjectable = false, nativeDtor = None)
        case _ -> return None
      }
      Some(value = typeDeclWith(d, kind, tps, fields, nested, it, errs))
    }
    case IfDType(tps) -> {
      val kind: TTypeKind = match d.kind {
        case IfKUnion -> TdUnion
        case IfKEnum -> TdEnum
        case IfKInterface -> TdInterface
        case IfKOpaque -> TdOpaque(hasBody = false, isProjectable = false, nativeDtor = None)
        case _ -> return None
      }
      Some(value = typeDeclWith(d, kind, tps, newList(), nested, it, errs))
    }
    case IfDAlias(tps, underlying) -> match d.kind {
      case IfKDistinct -> Some(
        value = typeDeclWith(
          d,
          TdDistinct(underlying = underlying),
          tps,
          newList(),
          nested,
          it,
          errs
        )
      )
      case _ -> None
    }
    case IfDExtern(tps, host) -> Some(value = typeDeclWith(d, TdExtern(host = host), tps, newList(), nested, it, errs))
    case _ -> None
  }
}

func typeDeclWith(
  d: in IfDecl,
  kind: in TTypeKind,
  tps: in List[TTypeParam],
  fields: in List[TFieldDecl],
  nested: in List[IfDecl],
  it: in DefPathInterner,
  errs: in List[String],
): TTypeDecl {
  val sym = internDefPath(it, d.path)
  val name = match kind { case TdExtern(_) -> d.attrs.declName; case _ -> d.path.segments[0] }
  val cases: List[TCaseDecl] = newList()
  val members: List[TMemberDecl] = newList()
  for n in nested {
    match n.detail {
      case IfDCase(fs) -> cases.add(
        TCaseDecl(
          sym = internDefPath(it, n.path),
          name = n.path.segments[1],
          fields = fieldDeclsOf(fs)
        )
      )
      case IfDFunc(_, _, _, _, _, _, _) -> if declaredInBody(kind, n) {
        match memberDeclOf(n, sym, name, it, errs) {
          case Some(m) -> members.add(m)
          case None -> ()
        }
      }
      case _ -> ()
    }
  }
  TTypeDecl(
    sym = sym,
    name = name,
    kind = kind,
    typeParams = tps,
    fields = fields,
    cases = cases,
    members = members,
    derives = d.attrs.derives,
    isExported = match d.vis { case IfPublic -> true; case IfInternal -> true; case _ -> false }
  )
}

/// Whether the function `n` nested under a type is written in the type's body.  A `func Type.name` nests there too, and is
/// a function of the package, not a member of the type's class.
func declaredInBody(kind: in TTypeKind, n: in IfDecl): Bool {
  val segment = n.path.segments[1]
  val head = segment.substring(0, paramListStart(segment))
  if head.endsWith(dottedSegmentMark()) {
    return false
  }
  match kind {
    case TdInterface -> true
    case TdRecord(_, _, _) -> n.attrs.inBody
    case TdProtected -> n.attrs.inBody
    case _ -> false
  }
}

func fieldDeclsOf(fs: in List[IfField]): List[TFieldDecl] {
  val res: List[TFieldDecl] = newList()
  for f in fs {
    res.add(TFieldDecl(name = f.name, ty = f.ty, mutable = f.mutable, hasDefault = f.hasDefault))
  }
  res
}

func anyMutable(fields: in List[TFieldDecl]): Bool {
  for f in fields {
    if f.mutable {
      return true
    }
  }
  false
}

/// The method `n` of the type `owner`, named `ownerName`.  An interface's signature has `Self` in its types already; a
/// record's or protected type's has the type `Self` stands for, and the written spelling says where it was `Self`.
func memberDeclOf(
  n: in IfDecl, owner: in SymbolId, ownerName: in String, it: in DefPathInterner, errs: in List[String]
): Option[TMemberDecl] {
  match n.detail {
    case IfDFunc(tps, ps, ret, isAsync, _, _, _) -> {
      val spelled = paramSpellings(n.path.segments[1])
      if spelled.count != ps.count {
        errs.add(
          defPathKey(n.path) + ": the path spells " + toString(spelled.count) + " parameter(s), not " + toString(ps.count)
        )
        return None
      }
      val params: List[TMemberParam] = newList()
      var i = 0
      while i < ps.count {
        if not (i == 0 and ps[i].name == "self") {
          params.add(
            TMemberParam(
              name = ps[i].name,
              mode = ps[i].mode,
              ty = asWritten(ps[i].ty, spelled[i], owner, ownerName, defPathKey(n.path), errs)
            )
          )
        }
        i = i + 1
      }
      Some(
        value = TMemberDecl(
          sym = internDefPath(it, n.path),
          name = segmentName(n.path.segments[1]),
          typeParams = tps,
          params = params,
          ret = asWritten(ret, n.attrs.retSpelling, owner, ownerName, defPathKey(n.path), errs),
          isAsync = isAsync,
          hasBody = n.attrs.inBody,
          isEntry = n.attrs.isEntry
        )
      )
    }
    case _ -> None
  }
}

/// A function or module value of `d`, which declares no type.
func addValueOrFunc(d: in IfDecl, it: in DefPathInterner, res: in IfTypeDecls): Unit {
  match d.detail {
    case IfDFunc(_, _, _, _, _, _, _) -> addFunc(d, segmentName(d.path.segments[0]), it, res)
    case IfDValue(ty, _, _) -> res.values.add(IfValueType(name = segmentName(d.path.segments[0]), ty = ty))
    case _ -> ()
  }
}

/// A function `name` of the package: a top-level one, or a `func Type.name`.
func addFunc(d: in IfDecl, name: in String, it: in DefPathInterner, res: in IfTypeDecls): Unit {
  match d.detail {
    case IfDFunc(tps, ps, ret, isAsync, _, _, _) -> {
      val params: List[TMemberParam] = newList()
      for p in ps {
        params.add(TMemberParam(name = p.name, mode = p.mode, ty = p.ty))
      }
      res.funcs.add(
        TMemberDecl(
          sym = internDefPath(it, d.path),
          name = name,
          typeParams = tps,
          params = params,
          ret = ret,
          isAsync = isAsync,
          hasBody = true,
          isEntry = false
        )
      )
    }
    case _ -> ()
  }
}

/// Whether the path segment names a `func Type.name` (`Symbols.dottedSegmentMark`).
func isDottedSegment(segment: in String): Bool {
  segment.substring(0, paramListStart(segment)).endsWith(dottedSegmentMark())
}

func externFuncOf(d: in IfDecl, it: in DefPathInterner): Option[TExternFuncDecl] {
  if d.attrs.symbol == "" {
    return None
  }
  match d.detail {
    case IfDFunc(_, ps, ret, _, _, _, _) -> {
      val params: List[TMemberParam] = newList()
      for p in ps {
        params.add(TMemberParam(name = p.name, mode = p.mode, ty = p.ty))
      }
      Some(
        value = TExternFuncDecl(
          sym = internDefPath(it, d.path),
          name = segmentName(d.path.segments[0]),
          symbol = d.attrs.symbol,
          params = params,
          ret = ret,
          libraries = newList(),
          wasmImport = None
        )
      )
    }
    case _ -> None
  }
}

// ── Where a signature wrote `Self` ───────────────────────────────────────────
/// The parameter types a DefPath segment `name(T1,T2)` spells.
func paramSpellings(segment: in String): List[String] {
  val res: List[String] = newList()
  val open = paramListStart(segment)
  if open + 2 >= segment.length {
    return res
  }
  val inner = segment.substring(open + 1, segment.length - open - 2)
  var depth = 0
  var start = 0
  var i = 0
  while i < inner.length {
    val ch = inner.substring(i, 1)
    if ch == "(" or ch == "[" {
      depth = depth + 1
    } else if ch == ")" or ch == "]" {
      depth = depth - 1
    } else if ch == "," and depth == 0 {
      res.add(inner.substring(start, i - start))
      start = i + 1
    }
    i = i + 1
  }
  res.add(inner.substring(start, inner.length - start))
  res
}

/// Each place `spelling` names the type `ownerName`, left to right: true where it writes `Self`.
func selfMarks(spelling: in String, ownerName: in String): List[Bool] {
  val res: List[Bool] = newList()
  var i = 0
  while i < spelling.length {
    var j = i
    while j < spelling.length and isKeyIdentChar(spelling.substring(j, 1)) {
      j = j + 1
    }
    if j == i {
      i = i + 1
    } else {
      val word = spelling.substring(i, j - i)
      // A word before a dot is a package of a qualified name.
      val isPackage = j < spelling.length and spelling.substring(j, 1) == "."
      if word == "Self" {
        res.add(true)
      } else if word == ownerName and not isPackage {
        res.add(false)
      }
      i = j
    }
  }
  res
}

/// `t` with `tySelfOf(owner)` where `spelling` writes `Self`.
func asWritten(
  t: in Ty,
  spelling: in String,
  owner: in SymbolId,
  ownerName: in String,
  what: in String,
  errs: in List[String],
): Ty {
  val marks = selfMarks(spelling, ownerName)
  var writesSelf = false
  for m in marks {
    if m {
      writesSelf = true
    }
  }
  if not writesSelf {
    return t
  }
  val met: List[Bool] = newList()
  val res = markSelf(t, owner, marks, met)
  // An interface's `Self` is in the type itself and is met nowhere here.  A type met as often as the spelling names it is
  // placed by order; anything else (the type reached through an alias too) leaves which one was `Self` unknown.
  if met.count > 0 and met.count != marks.count {
    errs.add(what + ": the signature '" + spelling + "' does not say which of its types is Self")
  }
  res
}

/// `t` with each occurrence of `owner` replaced by its `Self` where `marks` says so; `met` has an element per occurrence so
/// far, in the order they are written.
func markSelf(t: in Ty, owner: in SymbolId, marks: in List[Bool], met: in List[Bool]): Ty {
  match t {
    case TNamed(s, args) -> {
      if symbolIdEq(s, owner) {
        val at = met.count
        met.add(true)
        if at < marks.count and marks[at] {
          return tySelfOf(owner)
        }
      }
      TNamed(sym = s, args = markSelfList(args, owner, marks, met))
    }
    case TTuple(xs) -> TTuple(elems = markSelfList(xs, owner, marks, met))
    case TNullable(x) -> TNullable(inner = markSelf(x, owner, marks, met))
    case TArray(len, x) -> TArray(len = len, element = markSelf(x, owner, marks, met))
    case TSlice(x) -> TSlice(element = markSelf(x, owner, marks, met))
    case TFunc(ps, r, isAsync) -> {
      val params: List[TParamTy] = newList()
      for p in ps {
        params.add(TParamTy(mode = p.mode, ty = markSelf(p.ty, owner, marks, met)))
      }
      TFunc(params = params, ret = markSelf(r, owner, marks, met), isAsync = isAsync)
    }
    case TExtern(h) -> TExtern(host = HostTypeRef(name = h.name, args = markSelfList(h.args, owner, marks, met)))
    case _ -> t
  }
}

func markSelfList(xs: in List[Ty], owner: in SymbolId, marks: in List[Bool], met: in List[Bool]): List[Ty] {
  val res: List[Ty] = newList()
  for x in xs {
    res.add(markSelf(x, owner, marks, met))
  }
  res
}
