//! iface_items.l - Lyric.IfaceItems: a package interface as declaration items (docs/70 §9, phase 5b).
//!
//! The checker reads a dependency as `ImportedPackage.items`, the declarations of a package as
//! the parser writes them.  This package builds those items for a restored dependency from
//! its package interface (`Lyric.Iface`), signature only: no
//! bodies, no spans, no doc comments.  `itemShapes` renders a package's items in a normal form so
//! the two can be compared declaration by declaration (`iface_items_self_test`).
package Lyric.IfaceItems

import Std.Core
import Std.Collections
import Std.String as Str
import Std.Sort.{sortStrings}
import Std.Sort
import Lyric.Lexer
import Lyric.Parser
import Lyric.Parser as Px
import Lyric.Symbols
import Lyric.Resolve.{paramsKey}
import Lyric.Tir
import Lyric.Tir as TirT
import Lyric.Iface

/// The items of one interface, and what the converter could not express as an item.
pub record IfaceItemsResult {
  items: List[Item]
  notes: List[String]
  /// The format of the interface the items were built from.
  formatVersion: Int
}

ref record ItemsCtx {
  /// The package the interface describes: a type of another package is written by its qualified path (D1541).
  pkg: String
  it: DefPathInterner
  /// The names of the generic parameters each declaration owns, by the `SymbolId.id` of its DefPath.
  names: Map[Int, List[String]]
  /// The declared name of each extern type by host name, from this interface.
  externNames: Map[String, String]
  /// The names this package declares its extern types by, by host name: preferred to
  /// `externNames`, since one host type may be declared under a different name by each package.
  ownExterns: Map[String, String]
  notes: List[String]
}

/// A span that tells declarations of one package apart (the checker keys overloads of a member by the span of
/// its declaration, so two overloads with the same span are one): the declaration's position in the package
/// source order.  It names no real source position.
func declSpan(d: in IfDecl): Span {
  val p = Position(offset = d.attrs.position, line = d.attrs.position, column = 0)
  Span(startPos = p, endPos = p)
}

func sp(): Span {
  noSourceSpan()
}

func pathOf(name: in String): ModulePath {
  val segs: List[String] = newList()
  segs.add(name)
  ModulePath(segments = segs, span = sp())
}

func refTy(name: in String): TypeExpr {
  TypeExpr(kind = TRef(path = pathOf(name)), span = sp())
}

func note(c: in ItemsCtx, msg: in String) {
  c.notes.add(msg)
}

func lastSegment(key: in String): String {
  var res = key
  var searching = true
  var from = 0
  while searching {
    match Str.indexOfFrom(key, "::", from) {
      case Some(i) -> {
        res = key.substring(i + 2, key.length - i - 2)
        from = i + 2
      }
      case None -> {
        searching = false
      }
    }
  }
  res
}

/// The part of a method or function segment before its `(` parameter key.
func nameOfSegment(seg: in String): String {
  segmentName(seg)
}

/// An extern type's name as the host names it: `System.Collections.Generic.List`1` is `List`.
func derivedExternName(host: in String): String {
  var n = host
  match n.indexOf("`") {
    case Some(i) -> {
      n = n.substring(0, i)
    }
    case None -> ()
  }
  var dot = 0 - 1
  var i = 0
  while i < n.length {
    if n.substring(i, 1) == "." {
      dot = i
    }
    i = i + 1
  }
  if dot >= 0 {
    n.substring(dot + 1, n.length - dot - 1)
  } else {
    n
  }
}

func primTypeName(k: in TPrimKind): String {
  primKindName(k)
}

func intExpr(v: in Long): Expr {
  Expr(kind = ELiteral(lit = LInt(value = v, suffix = NoIntSuffix, raw = "")), span = sp())
}

func floatExpr(v: in Double): Expr {
  Expr(kind = ELiteral(lit = LFloat(value = v, suffix = NoFloatSuffix, raw = toString(v))), span = sp())
}

func rangeOfFloat(lo: in Option[Double], hi: in Option[Double], hiInclusive: in Bool): RangeBound {
  match lo {
    case Some(l) -> match hi {
      case Some(h) -> if hiInclusive {
        RBClosed(lo = floatExpr(l), hi = floatExpr(h))
      } else {
        RBHalfOpen(lo = floatExpr(l), hi = floatExpr(h), bareDotDot = false)
      }
      case None -> RBUpperOpen(lo = floatExpr(l))
    }
    case None -> match hi {
      case Some(h) -> RBLowerOpen(hi = floatExpr(h))
      // Neither end: not a type a well-formed interface records (an open `Double range` has no source form); `0.0 ..` is the least range that parses.
      case None -> RBUpperOpen(lo = floatExpr(0.0))
    }
  }
}

/// The range of a `TRefined`'s bounds: floating bounds when it has any, integer ones otherwise.
func rangeOfBounds(
  lo: in Option[Long],
  hi: in Option[Long],
  hiInclusive: in Bool,
  loF: in Option[Double],
  hiF: in Option[Double],
): RangeBound {
  match loF {
    case Some(_) -> rangeOfFloat(loF, hiF, hiInclusive)
    case None -> match hiF {
      case Some(_) -> rangeOfFloat(loF, hiF, hiInclusive)
      case None -> rangeOf(lo, hi, hiInclusive)
    }
  }
}

func rangeOf(lo: in Option[Long], hi: in Option[Long], hiInclusive: in Bool): RangeBound {
  match lo {
    case Some(l) -> match hi {
      case Some(h) -> if hiInclusive {
        RBClosed(lo = intExpr(l), hi = intExpr(h))
      } else {
        RBHalfOpen(lo = intExpr(l), hi = intExpr(h), bareDotDot = false)
      }
      case None -> RBUpperOpen(lo = intExpr(l))
    }
    case None -> match hi { case Some(h) -> RBLowerOpen(hi = intExpr(h)); case None -> RBUpperOpen(lo = intExpr(0)) }
  }
}

func typeArgOf(c: in ItemsCtx, t: in Ty): TypeArg {
  match t {
    case TLen(n) -> TAValue(expr = intExpr(n.toLong()))
    case _ -> TAType(ty = tyExpr(c, t))
  }
}

/// `name` as a path, one segment per dot: `Std.RegexHost.Regex` is the qualified path, `Regex` the bare name.
func dottedPathOf(name: in String): ModulePath {
  val segs: List[String] = newList()
  var start = 0
  var j = 0
  while j < name.length {
    if name.substring(j, 1) == "." {
      segs.add(name.substring(start, j - start))
      start = j + 1
    }
    j = j + 1
  }
  segs.add(name.substring(start, name.length - start))
  ModulePath(segments = segs, span = sp())
}

func namedExpr(name: in String, args: in List[Ty], c: in ItemsCtx): TypeExpr {
  namedPathExpr(pathOf(name), args, c)
}

func namedPathExpr(path: in ModulePath, args: in List[Ty], c: in ItemsCtx): TypeExpr {
  if args.count == 0 {
    return TypeExpr(kind = TRef(path = path), span = sp())
  }
  val targs: List[TypeArg] = newList()
  for a in args {
    targs.add(typeArgOf(c, a))
  }
  TypeExpr(kind = TGenericApp(head = path, args = targs), span = sp())
}

/// How a type declared at the DefPath `key` is named in this package's signatures: its own name when the
/// package declares it, else the qualified path of its declaring package, which a dependency's signatures
/// resolve whatever the dependency's import of that package looked like (an alias, a selector: D333); the
/// types of `Std.Core` and `Std.Collections` (`Option`, `Result`, `List`) are named bare, as the contract
/// metadata names them.
func declPath(c: in ItemsCtx, key: in String): ModulePath {
  val name = lastSegment(key)
  val declaring = match key.indexOf("::") { case Some(i) -> key.substring(0, i); case None -> "" }
  if declaring.length == 0 or declaring == c.pkg or name == key or declaring == "Std.Core" or declaring == "Std.Collections" {
    return pathOf(name)
  }
  val segs: List[String] = newList()
  var start = 0
  var j = 0
  while j < declaring.length {
    if declaring.substring(j, 1) == "." {
      segs.add(declaring.substring(start, j - start))
      start = j + 1
    }
    j = j + 1
  }
  segs.add(declaring.substring(start))
  segs.add(name)
  ModulePath(segments = segs, span = sp())
}

/// A `Ty` as the type expression a signature would have written.
func tyExpr(c: in ItemsCtx, t: in Ty): TypeExpr {
  match t {
    case TPrim(kind) -> match kind {
      case TPUnit -> TypeExpr(kind = TUnit, span = sp())
      case _ -> refTy(primTypeName(kind))
    }
    case TirT.TTuple(elems) -> {
      val es: List[TypeExpr] = newList()
      for e in elems {
        es.add(tyExpr(c, e))
      }
      TypeExpr(kind = Px.TTuple(types = es), span = sp())
    }
    case TirT.TNullable(inner) -> TypeExpr(kind = Px.TNullable(inner = tyExpr(c, inner)), span = sp())
    case TFunc(params, ret, _) -> {
      val ps: List[TypeExpr] = newList()
      for p in params {
        ps.add(tyExpr(c, p.ty))
      }
      TypeExpr(kind = TFunction(parameters = ps, retTy = tyExpr(c, ret)), span = sp())
    }
    case TirT.TArray(len, element) -> {
      val size = match len {
        case ALKnown(n) -> TAValue(expr = intExpr(n.toLong()))
        case ALParam(owner, index) -> TAType(ty = refTy(paramName(c, owner, index)))
        case ALUnsized -> TAValue(expr = intExpr(0))
      }
      TypeExpr(kind = Px.TArray(size = size, element = tyExpr(c, element)), span = sp())
    }
    case TirT.TSlice(element) -> TypeExpr(kind = Px.TSlice(element = tyExpr(c, element)), span = sp())
    case TNamed(sym, args) -> if isBuiltinSymbol(sym) {
      namedExpr(if sym.id == 0 - 1 { "Task" } else { "buffer" }, args, c)
    } else {
      match defPathKeyOf(c.it, sym) {
        case Some(key) -> namedPathExpr(declPath(c, key), args, c)
        case None -> {
          note(c, "a type names the symbol " + toString(sym.id) + ", which has no DefPath")
          refTy("?")
        }
      }
    }
    case TParam(owner, index) -> if index < 0 {
      TypeExpr(kind = TSelf, span = sp())
    } else {
      refTy(paramName(c, owner, index))
    }
    case TirT.TRefined(underlying, lo, hi, hiInclusive, loF, hiF) -> {
      val base = match tyExpr(c, underlying).kind { case TRef(p) -> p; case _ -> pathOf("?") }
      TypeExpr(kind = Px.TRefined(underlying = base, range = rangeOfBounds(lo, hi, hiInclusive, loF, hiF)), span = sp())
    }
    case TLen(n) -> refTy(toString(n))
    case TirT.TNever -> TypeExpr(kind = Px.TNever, span = sp())
    case TException -> refTy("Exception")
    case TExtern(host) -> {
      val name = match mapGet(c.ownExterns, host.name) {
        case Some(n) -> n
        case None -> match mapGet(c.externNames, host.name) {
          case Some(n) -> n
          case None -> derivedExternName(host.name)
        }
      }
      // A name the consumer qualified with its declaring package (`Std.RegexHost.Regex`, `externQualifiedNamesOf`) is a path.
      namedPathExpr(dottedPathOf(name), host.args, c)
    }
  }
}

func paramName(c: in ItemsCtx, owner: in SymbolId, index: in Int): String {
  if index < 0 {
    return "Self"
  }
  match mapGet(c.names, owner.id) {
    case Some(ns) -> if index < ns.count { ns[index] } else { "?" }
    case None -> "?"
  }
}

// ── Declaration pieces ───────────────────────────────────────────────────────
func visOf(v: in IfVis): Option[Visibility] {
  match v {
    case IfPublic -> Some(value = VisPub(span = sp()))
    case IfInternal -> Some(value = VisInternal(span = sp()))
    case IfPrivate -> None
    case IfHidden -> None
  }
}

func annotation(name: in String): Annotation {
  Annotation(name = pathOf(name), args = newList(), span = sp())
}

func genericsOf(tps: in List[TTypeParam], c: in ItemsCtx): Option[GenericParams] {
  if tps.count == 0 {
    return None
  }
  val ps: List[GenericParam] = newList()
  for tp in tps {
    match tp.valueTy {
      case Some(vt) -> ps.add(GPValue(name = tp.name, constraint = tyExpr(c, vt), span = sp()))
      case None -> ps.add(GPType(name = tp.name, span = sp()))
    }
  }
  Some(value = GenericParams(params = ps, span = sp(), legacyPrefixForm = false))
}

func constraintOf(c: in ItemsCtx, b: in Ty): ConstraintRef {
  match b {
    case TNamed(sym, args) -> {
      val head = match markerNameOf(c.it, b) {
        case Some(m) -> pathOf(m)
        case None -> match defPathKeyOf(c.it, sym) {
          // A marker the derive list does not name (`Plain`, `Send`) is the reserved path `marker::<name>`, which has no declaration:
          // it is written as the bound's bare name, as the source spells it.
          case Some(key) -> if Str.startsWith(key, "marker::") {
            pathOf(key.substring(8, key.length - 8))
          } else {
            declPath(c, key)
          }
          case None -> pathOf("?")
        }
      }
      val targs: List[TypeArg] = newList()
      for a in args {
        targs.add(typeArgOf(c, a))
      }
      ConstraintRef(head = head, args = targs, span = sp())
    }
    case _ -> ConstraintRef(head = pathOf("?"), args = newList(), span = sp())
  }
}

func whereOf(tps: in List[TTypeParam], c: in ItemsCtx): Option[WhereClause] {
  val bs: List[WhereBound] = newList()
  for tp in tps {
    if tp.bounds.count > 0 {
      val cs: List[ConstraintRef] = newList()
      for b in tp.bounds {
        cs.add(constraintOf(c, b))
      }
      bs.add(WhereBound(name = tp.name, constraints = cs, span = sp()))
    }
  }
  if bs.count == 0 {
    None
  } else {
    Some(value = WhereClause(bounds = bs, span = sp()))
  }
}

// A default's value is read from the interface where a call needs it (`Lyric.Tir.Build.readCarriedDefault`); the declaration
// itself holds a marker that no code may treat as a value (`isUncarriedDefaultMark`).
func placeholderDefault(): Option[Expr] {
  val args: List[CallArg] = newList()
  args.add(CAPositional(expr = Expr(kind = ELiteral(lit = LString(text = uncarriedDefaultText())), span = sp())))
  Some(
    value = Expr(kind = ECall(fn = Expr(kind = EPath(path = pathOf("panic")), span = sp()), args = args), span = sp())
  )
}

func paramOf(c: in ItemsCtx, p: in IfParam): Param {
  val mode = match p.mode { case TMIn -> PMIn; case TMOut -> PMOut; case TMInout -> PMInout }
  Param(
    mode = mode,
    modeExplicit = false,
    name = p.name,
    ty = tyExpr(c, p.ty),
    dflt = if p.hasDefault { placeholderDefault() } else { None },
    annotations = newList(),
    span = sp()
  )
}

func retOf(c: in ItemsCtx, ret: in Ty): Option[TypeExpr] {
  match ret {
    case TPrim(k) -> match k { case TPUnit -> None; case _ -> Some(value = tyExpr(c, ret)) }
    case _ -> Some(value = tyExpr(c, ret))
  }
}

/// The parameter types of the function declared at `key`, as the key spells them, split at the commas outside
/// brackets: `Box::set(ByrefLib.Box[T],T)` gives `["ByrefLib.Box[T]", "T"]`.  Empty when the key has no list.
func keyParamSpellings(key: in String): List[String] {
  val res: List[String] = newList()
  val last = lastSegment(key)
  val open = paramListStart(last)
  if open == last.length or not Str.endsWith(last, ")") {
    return res
  }
  val inner = last.substring(open + 1, last.length - open - 2)
  var depth = 0
  var start = 0
  var i = 0
  while i < inner.length {
    val ch = inner.substring(i, 1)
    if ch == "[" or ch == "(" {
      depth = depth + 1
    } else if ch == "]" or ch == ")" {
      depth = depth - 1
    } else if ch == "," and depth == 0 {
      res.add(inner.substring(start, i - start))
      start = i + 1
    }
    i = i + 1
  }
  if inner.length > 0 {
    res.add(inner.substring(start))
  }
  res
}

/// `ps` with each parameter's type spelled as the declaration's DefPath key spells it.  A key records the
/// spelling the producer's checker gave the parameter types (a lifted method names its receiver by its
/// qualified path, `ByrefLib.Box[T]`), and the checker of a consumer derives the key of a dependency's function
/// from the spelling of the items it is given, so the items must spell as the key does for the two to be the
/// same declaration.  The spelled list is parsed back as parameters; one that does not parse, or does not
/// render to the same key, leaves the parameters as the types gave them.
func respelledParams(ps: in List[Param], key: in String): List[Param] {
  val spelled = keyParamSpellings(key)
  if spelled.count != ps.count or paramsKey(ps) == "(" + joinWith(spelled, ",") + ")" {
    return ps
  }
  val decls: List[String] = newList()
  var i = 0
  while i < spelled.count {
    decls.add("p" + toString(i) + ": " + spelled[i])
    i = i + 1
  }
  val pr = parse("package K\n\nfunc k(" + joinWith(decls, ", ") + ") {\n}\n")
  if pr.diagnostics.count > 0 or pr.file.items.count != 1 {
    return ps
  }
  match pr.file.items[0].kind {
    case IFunc(fn) -> {
      if fn.params.count != ps.count or paramsKey(fn.params) != "(" + joinWith(spelled, ",") + ")" {
        return ps
      }
      val res: List[Param] = newList()
      var j = 0
      while j < ps.count {
        res.add(ps[j].copy(ty = fn.params[j].ty))
        j = j + 1
      }
      res
    }
    case _ -> ps
  }
}

// The return type a member writes when it mentions `Self` (format 15, `IfAttrs.retSpelling`), so the member keeps the
// signature its producer emitted; `resolved` otherwise.
func writtenRet(spelled: in String, resolved: in Option[TypeExpr]): Option[TypeExpr] {
  if spelled.length == 0 {
    return resolved
  }
  val pr = parse("package K\n\nfunc k(): " + spelled + " {\n}\n")
  if pr.diagnostics.count > 0 or pr.file.items.count != 1 {
    return resolved
  }
  match pr.file.items[0].kind {
    case IFunc(fn) -> fn.ret
    case _ -> resolved
  }
}

func funcOf(c: in ItemsCtx, name: in String, vis: in IfVis, d: in IfDecl): Option[FunctionDecl] {
  match d.detail {
    case IfDFunc(typeParams, params, ret, isAsync, _, isPure, _) -> {
      val ps0: List[Param] = newList()
      for p in params {
        ps0.add(paramOf(c, p))
      }
      val ps = respelledParams(ps0, defPathKey(d.path))
      val anns: List[Annotation] = newList()
      if isPure {
        anns.add(annotation("pure"))
      }
      if d.attrs.isIo {
        anns.add(annotation("io"))
      }
      Some(
        value = FunctionDecl(
          docComments = newList(),
          annotations = anns,
          visibility = visOf(vis),
          isAsync = isAsync,
          name = name,
          generics = genericsOf(typeParams, c),
          params = ps,
          ret = writtenRet(d.attrs.retSpelling, retOf(c, ret)),
          whereClause = whereOf(typeParams, c),
          contracts = newList(),
          body = None,
          span = declSpan(d)
        )
      )
    }
    case _ -> None
  }
}

func sigOf(c: in ItemsCtx, name: in String, d: in IfDecl): Option[FunctionSig] {
  match funcOf(c, name, IfPrivate, d) {
    case Some(fn) -> Some(
      value = FunctionSig(
        docComments = newList(),
        isAsync = fn.isAsync,
        name = fn.name,
        generics = fn.generics,
        params = fn.params,
        ret = fn.ret,
        whereClause = fn.whereClause,
        contracts = newList(),
        span = fn.span,
        annotations = fn.annotations
      )
    )
    case None -> None
  }
}

func fieldDeclOf(c: in ItemsCtx, f: in IfField): FieldDecl {
  FieldDecl(
    docComments = newList(),
    annotations = newList(),
    visibility = None,
    isMutable = f.mutable,
    name = f.name,
    ty = tyExpr(c, f.ty),
    dflt = if f.hasDefault { placeholderDefault() } else { None },
    span = sp(),
    trailingAnnotationCount = 0
  )
}

func unionCaseOf(c: in ItemsCtx, name: in String, d: in IfDecl): UnionCase {
  val fs: List[UnionField] = newList()
  match d.detail {
    case IfDCase(fields) -> {
      for f in fields {
        fs.add(UFNamed(name = f.name, ty = tyExpr(c, f.ty), span = sp()))
      }
    }
    case _ -> ()
  }
  UnionCase(docComments = newList(), annotations = newList(), name = name, fields = fs, span = sp())
}

func entryOf(fn: in FunctionDecl): EntryDecl {
  EntryDecl(
    docComments = newList(),
    annotations = newList(),
    visibility = None,
    name = fn.name,
    params = fn.params,
    ret = fn.ret,
    contracts = newList(),
    body = FBExpr(expr = intExpr(0)),
    span = sp(),
    hasBody = false
  )
}

func segCount(d: in IfDecl): Int {
  d.path.segments.count
}

/// The declarations whose DefPath is directly under `owner`, of kind `kind`.
func membersOf(decls: in List[IfDecl], owner: in DefPath, kind: in IfKind): List[IfDecl] {
  val res: List[IfDecl] = newList()
  for d in decls {
    if d.path.pkg == owner.pkg and d.path.segments.count == owner.segments.count + 1 and ifKindCode(d.kind) == ifKindCode(kind) {
      var under = true
      var i = 0
      while i < owner.segments.count {
        if d.path.segments[i] != owner.segments[i] {
          under = false
        }
        i = i + 1
      }
      if under {
        res.add(d)
      }
    }
  }
  res
}

/// `ds` in the order the package declared them, when the artifact carries it.
func inSourceOrder(ds: in List[IfDecl]): List[IfDecl] {
  val res: List[IfDecl] = newList()
  for d in Sort.sort(ds.toArray(), { a, b -> a.attrs.position - b.attrs.position }) {
    res.add(d)
  }
  res
}

func lastOf(p: in DefPath): String {
  p.segments[p.segments.count - 1]
}

/// A method of a type that is declared in the type's body.  An artifact that does not carry the
/// attribute (format 8 or 9) has every method in the body.
func methodInBody(m: in IfDecl): Bool {
  not m.attrs.carried or m.attrs.inBody
}

func recordMembers(c: in ItemsCtx, decls: in List[IfDecl], d: in IfDecl): List[RecordMember] {
  val ms: List[RecordMember] = newList()
  match d.detail {
    case IfDRecord(_, fields) -> {
      for f in fields {
        ms.add(RMField(field = fieldDeclOf(c, f)))
      }
    }
    case _ -> ()
  }
  for m in membersOf(decls, d.path, IfKMethod) {
    if methodInBody(m) {
      match funcOf(c, nameOfSegment(lastOf(m.path)), IfPrivate, m) {
        case Some(fn) -> ms.add(RMFunc(fn = fn))
        case None -> ()
      }
    }
  }
  ms
}

func mkItem(vis: in IfVis, kind: in ItemKind): Item {
  Item(docComments = newList(), annotations = newList(), visibility = visOf(vis), kind = kind, span = sp())
}

/// The item of the record `d`, with the `@derive(...)` the interface records for it: the checker reads the markers
/// (component-wise `+`, field `==`, generic bounds) from the declaration, as it does from source.
func withDerives(d: in IfDecl, vis: in IfVis, kind: in ItemKind): Item {
  val item = mkItem(vis, kind)
  if d.attrs.derives.count == 0 {
    return item
  }
  val args: List[AnnotationArg] = newList()
  for marker in d.attrs.derives {
    args.add(ABare(name = marker, span = sp()))
  }
  val name: List[String] = newList()
  name.add("derive")
  val annotations: List[Annotation] = newList()
  annotations.add(Annotation(name = ModulePath(segments = name, span = sp()), args = args, span = sp()))
  item.copy(annotations = annotations)
}

func typeParamsOfDecl(d: in IfDecl): List[TTypeParam] {
  match d.detail {
    case IfDRecord(tps, _) -> tps
    case IfDType(tps) -> tps
    case IfDAlias(tps, _) -> tps
    case IfDExtern(tps, _) -> tps
    case IfDImpl(tps, _, _) -> tps
    case IfDFunc(tps, _, _, _, _, _, _) -> tps
    case _ -> newList()
  }
}

/// A method declared outside its type, as `func Type.method`.
func outsideMethodItem(c: in ItemsCtx, decls: in List[IfDecl], d: in IfDecl): Option[Item] {
  if d.attrs.carried and not d.attrs.inBody and segCount(d) == 2 and ifKindCode(d.kind) == ifKindCode(IfKMethod) {
    var ownerIsInterface = false
    for o in decls {
      if o.path.pkg == d.path.pkg and o.path.segments.count == 1 and o.path.segments[0] == d.path.segments[0] {
        ownerIsInterface = ifKindCode(o.kind) == ifKindCode(IfKInterface)
      }
    }
    if not ownerIsInterface {
      match funcOf(c, d.path.segments[0] + "." + nameOfSegment(lastOf(d.path)), d.vis, d) {
        case Some(fn) -> return Some(value = mkItem(d.vis, IFunc(decl = fn)))
        case None -> ()
      }
    }
  }
  None
}

/// The methods of the non-generic impl `d` that declare a defaulted parameter, as a consumer reads them (a head-only
/// impl for the rest): a call on the concrete type takes the impl method's default, not the interface's, so the method is a member
/// of the item the checker reads.  A generic impl exports no defaults (D168 item 4).
func implMembersOf(c: in ItemsCtx, decls: in List[IfDecl], d: in IfDecl, tps: in List[TTypeParam]): List[ImplMember] {
  val ms: List[ImplMember] = newList()
  if tps.count > 0 {
    return ms
  }
  for m in membersOf(decls, d.path, IfKMethod) {
    var hasDefault = false
    match m.detail {
      case IfDFunc(_, params, _, _, _, _, _) -> {
        for p in params {
          if p.hasDefault {
            hasDefault = true
          }
        }
      }
      case _ -> ()
    }
    if hasDefault {
      match funcOf(c, nameOfSegment(lastOf(m.path)), IfPrivate, m) {
        case Some(fn) -> ms.add(IMplFunc(fn = fn))
        case None -> ()
      }
    }
  }
  ms
}

func implItem(c: in ItemsCtx, decls: in List[IfDecl], d: in IfDecl): Option[Item] {
  match d.detail {
    case IfDImpl(tps, iface, target) -> Some(
      value = mkItem(
        IfPrivate,
        IImpl(
          decl = ImplDecl(
            generics = genericsOf(tps, c),
            iface = constraintOf(c, iface),
            target = tyExpr(c, target),
            whereClause = whereOf(tps, c),
            members = implMembersOf(c, decls, d, tps),
            span = sp()
          )
        )
      )
    )
    case _ -> None
  }
}

/// A hidden generic function as a consumer reads it: a function under a
/// package-unique name (`__priv_<Pkg>_<name>`), which a consumer's specialisation of a carried body calls.
/// A hidden function that is not generic is called in place and has no item.  A hidden `val` is a private one a carried
/// default, body or clause reads (#10319): it is declared without visibility, under its own name.
func hiddenItem(c: in ItemsCtx, d: in IfDecl): Option[Item] {
  match d.detail {
    case IfDRecord(tps, _) -> if ifKindCode(d.kind) == ifKindCode(IfKProtected) and segCount(d) == 1 {
      // A private protected type a public signature names: it is declared as an opaque
      // anchor, so the name resolves.
      Some(
        value = mkItem(
          IfPublic,
          IOpaque(
            decl = OpaqueTypeDecl(
              name = nameOfSegment(lastOf(d.path)),
              generics = genericsOf(tps, c),
              whereClause = whereOf(tps, c),
              annotations = newList(),
              members = newList(),
              hasBody = false,
              span = sp()
            )
          )
        )
      )
    } else {
      None
    }
    case IfDValue(ty, _, value) -> if ifKindCode(d.kind) == ifKindCode(IfKVal) and segCount(d) == 1 {
      val pat = Pattern(kind = PBinding(name = nameOfSegment(lastOf(d.path)), inner = None), span = sp())
      Some(
        value = mkItem(
          IfHidden,
          IVal(
            decl = ValDecl(pattern = pat, ty = Some(value = tyExpr(c, ty)), init = valInit(ty, value), span = sp())
          )
        )
      )
    } else {
      None
    }
    case IfDFunc(tps, _, _, _, _, _, _) -> if tps.count > 0 and segCount(d) == 1 {
      val name = "__priv_" + Str.replace(d.path.pkg, ".", "_") + "_" + nameOfSegment(lastOf(d.path))
      match funcOf(c, name, IfPublic, d) {
        case Some(fn) -> Some(value = mkItem(IfPublic, IFunc(decl = fn)))
        case None -> None
      }
    } else {
      None
    }
    case _ -> None
  }
}

func isValueTypeKind(d: in IfDecl): Bool {
  match d.kind {
    case IfKRecord -> segCount(d) == 1
    case IfKExposedRecord -> segCount(d) == 1
    case IfKUnion -> segCount(d) == 1
    case IfKEnum -> segCount(d) == 1
    case IfKOpaque -> segCount(d) == 1
    case IfKDistinct -> segCount(d) == 1
    case _ -> false
  }
}

func itemOf(c: in ItemsCtx, decls: in List[IfDecl], d: in IfDecl): Option[Item] {
  // A hidden type (one a carried body, default or clause names) is declared like an exported one, without
  // visibility and marked `@lyric_hidden_export`, so a code generator emits a reference to it.
  if ifVisCode(d.vis) == ifVisCode(IfHidden) {
    if not isValueTypeKind(d) {
      return hiddenItem(c, d)
    }
    return match exportedItemOf(c, decls, d) { case Some(it) -> Some(value = markedHidden(it)); case None -> None }
  }
  exportedItemOf(c, decls, d)
}

/// The annotation on a type a restored package declares only as a hidden export.
pub val hiddenExportAnnotation: String = "lyric_hidden_export"

/// Whether `it` is a type the library exports only for carried bodies (`itemOf`).
pub func isHiddenExportType(it: in Item): Bool {
  for a in it.annotations {
    if a.name.segments.count == 1 and a.name.segments[0] == hiddenExportAnnotation {
      return true
    }
  }
  false
}

func markedHidden(it: in Item): Item {
  val anns: List[Annotation] = newList()
  for a in it.annotations {
    anns.add(a)
  }
  val segs: List[String] = newList()
  segs.add(hiddenExportAnnotation)
  anns.add(Annotation(name = ModulePath(segments = segs, span = sp()), args = newList(), span = sp()))
  it.copy(annotations = anns)
}

func exportedItemOf(c: in ItemsCtx, decls: in List[IfDecl], d: in IfDecl): Option[Item] {
  if ifKindCode(d.kind) == ifKindCode(IfKImpl) {
    return implItem(c, decls, d)
  }
  if segCount(d) == 2 {
    return outsideMethodItem(c, decls, d)
  }
  if segCount(d) != 1 {
    return None
  }
  val name = nameOfSegment(lastOf(d.path))
  val tps = typeParamsOfDecl(d)
  val gen = genericsOf(tps, c)
  val wh = whereOf(tps, c)
  match d.kind {
    case IfKFunc -> match funcOf(c, name, d.vis, d) {
      case Some(fn) -> Some(value = mkItem(d.vis, IFunc(decl = fn)))
      case None -> None
    }
    case IfKRecord -> Some(
      value = withDerives(
        d,
        d.vis,
        IRecord(
          decl = RecordDecl(
            name = name,
            generics = gen,
            whereClause = wh,
            members = recordMembers(c, decls, d),
            span = sp(),
            isForeign = d.attrs.isForeign,
            isRef = d.attrs.isRef
          )
        )
      )
    )
    case IfKExposedRecord -> Some(
      value = mkItem(
        d.vis,
        IExposedRec(
          decl = RecordDecl(
            name = name,
            generics = gen,
            whereClause = wh,
            members = recordMembers(c, decls, d),
            span = sp(),
            isForeign = false,
            isRef = false
          )
        )
      )
    )
    case IfKUnion -> {
      val cases: List[UnionCase] = newList()
      for cd in inSourceOrder(membersOf(decls, d.path, IfKUnionCase)) {
        cases.add(unionCaseOf(c, lastOf(cd.path), cd))
      }
      Some(
        value = mkItem(
          d.vis,
          IUnion(decl = UnionDecl(name = name, generics = gen, whereClause = wh, cases = cases, span = sp()))
        )
      )
    }
    case IfKEnum -> {
      val cases: List[EnumCase] = newList()
      for cd in inSourceOrder(membersOf(decls, d.path, IfKEnumCase)) {
        cases.add(EnumCase(docComments = newList(), annotations = newList(), name = lastOf(cd.path), span = sp()))
      }
      Some(value = mkItem(d.vis, IEnum(decl = EnumDecl(name = name, cases = cases, span = sp()))))
    }
    case IfKOpaque -> {
      // Format 15 records the layout; a consumer refuses older formats (I0014).
      val ms: List[OpaqueMember] = newList()
      var hasBody = false
      match d.detail {
        case IfDRecord(_, fields) -> {
          hasBody = true
          for f in fields {
            ms.add(OMField(field = fieldDeclOf(c, f)))
          }
        }
        case _ -> ()
      }
      Some(
        value = mkItem(
          d.vis,
          IOpaque(
            decl = OpaqueTypeDecl(
              name = name,
              generics = gen,
              whereClause = wh,
              annotations = newList(),
              members = ms,
              hasBody = hasBody,
              span = sp()
            )
          )
        )
      )
    }
    case IfKProtected -> {
      val ms: List[ProtectedMember] = newList()
      match d.detail {
        case IfDRecord(_, fields) -> {
          for f in fields {
            ms.add(PMField(field = PFImmutable(field = fieldDeclOf(c, f))))
          }
        }
        case _ -> ()
      }
      for m in membersOf(decls, d.path, IfKMethod) {
        match funcOf(c, nameOfSegment(lastOf(m.path)), IfPrivate, m) {
          case Some(fn) -> if m.attrs.isEntry { ms.add(PMEntry(entryDecl = entryOf(fn))) } else { ms.add(PMFunc(fn = fn)) }
          case None -> ()
        }
      }
      Some(
        value = mkItem(
          d.vis,
          IProtected(
            decl = ProtectedTypeDecl(name = name, generics = gen, whereClause = wh, members = ms, span = sp())
          )
        )
      )
    }
    case IfKDistinct -> match d.detail {
      case IfDAlias(_, underlying) -> {
        val base = match underlying { case TirT.TRefined(u, _, _, _, _, _) -> u; case _ -> underlying }
        val range = match underlying {
          case TirT.TRefined(_, lo, hi, hiInclusive, loF, hiF) -> Some(
            value = rangeOfBounds(
              lo,
              hi,
              hiInclusive,
              loF,
              hiF
            )
          )
          case _ -> None
        }
        Some(
          value = mkItem(
            d.vis,
            IDistinctType(
              decl = DistinctTypeDecl(
                name = name,
                generics = gen,
                underlying = tyExpr(c, base),
                rangeClause = range,
                derives = newList(),
                span = sp()
              )
            )
          )
        )
      }
      case _ -> None
    }
    case IfKAlias -> match d.detail {
      case IfDAlias(_, underlying) -> Some(
        value = mkItem(
          d.vis,
          ITypeAlias(
            decl = TypeAliasDecl(
              name = name,
              generics = gen,
              rhs = tyExpr(c, underlying),
              span = sp()
            )
          )
        )
      )
      case _ -> None
    }
    case IfKInterface -> {
      val ms: List[InterfaceMember] = newList()
      // Declaration order: a native vtable's slots are numbered by it.
      for m in inSourceOrder(membersOf(decls, d.path, IfKMethod)) {
        // A member declared with a body is a default method an `impl` need not provide.
        if m.attrs.inBody {
          match funcOf(c, nameOfSegment(lastOf(m.path)), IfPrivate, m) {
            case Some(fn) -> ms.add(IMFunc(fn = fn.copy(body = Some(value = FBExpr(expr = intExpr(0))))))
            case None -> ()
          }
        } else {
          match sigOf(c, nameOfSegment(lastOf(m.path)), m) {
            case Some(sig) -> ms.add(IMSig(sig = sig))
            case None -> ()
          }
        }
      }
      Some(
        value = mkItem(
          d.vis,
          IInterface(decl = InterfaceDecl(name = name, generics = gen, whereClause = wh, members = ms, span = sp()))
        )
      )
    }
    case IfKExternType -> match d.detail {
      case IfDExtern(_, host) -> Some(
        value = mkItem(
          IfPublic,
          IExternType(
            decl = ExternTypeDecl(
              name = if d.attrs.declName.length > 0 {
                d.attrs.declName
              } else {
                declaredExternName(c, host)
              },
              generics = gen,
              clrName = host,
              clrNameQuoted = true,
              arityAppended = false,
              span = sp()
            )
          )
        )
      )
      case _ -> None
    }
    case IfKConst -> match d.detail {
      case IfDValue(ty, _, value) -> Some(
        value = mkItem(
          d.vis,
          IConst(
            decl = ConstDecl(
              name = name,
              ty = tyExpr(c, ty),
              init = constExpr(value),
              span = sp()
            )
          )
        )
      )
      case _ -> None
    }
    case IfKVal -> match d.detail {
      case IfDValue(ty, _, value) -> {
        val pat = Pattern(kind = PBinding(name = name, inner = None), span = sp())
        Some(
          value = mkItem(
            d.vis,
            IVal(
              decl = ValDecl(pattern = pat, ty = Some(value = tyExpr(c, ty)), init = valInit(ty, value), span = sp())
            )
          )
        )
      }
      case _ -> None
    }
    case _ -> None
  }
}

func declaredExternName(c: in ItemsCtx, host: in String): String {
  match mapGet(c.ownExterns, host) {
    case Some(n) -> n
    case None -> derivedExternName(host)
  }
}

/// The initialiser of a dependency's `pub val`: a value the producer inlines, and so keeps in no field (an `Int`-range integer, a
/// `UInt`, a `Bool` or a `Char`), is the value, which a consumer inlines too; anything else is `panic("restored")`, the mark of a
/// value the producer computes at run time and a consumer reads from the host class (D1534).
func valInit(ty: in Ty, v: in Option[TLit]): Expr {
  val prim = match ty { case TPrim(k) -> primKindName(k); case _ -> "" }
  match v {
    case Some(TLBool(b)) -> return Expr(kind = ELiteral(lit = LBool(value = b)), span = sp())
    case Some(TLChar(cp)) -> return Expr(kind = ELiteral(lit = LChar(codepoint = cp)), span = sp())
    case Some(TLInt(n)) -> {
      // A `u32` or `u8` literal keeps its suffix, which is what gives the consumer's copy the producer's bits and type.
      if prim == "UInt" and n >= 0i64 and n <= 4294967295i64 {
        return suffixedIntExpr(n, U32)
      }
      if prim == "Byte" and n >= 0i64 and n <= 255i64 {
        return suffixedIntExpr(n, U8)
      }
      val wideUnsigned = n < 0i64 and prim == "ULong"
      if n >= -2147483648i64 and n <= 2147483647i64 and not wideUnsigned {
        return intExpr(n)
      }
    }
    case _ -> ()
  }
  restoredValueMark()
}

func suffixedIntExpr(v: in Long, suffix: in IntSuffix): Expr {
  Expr(kind = ELiteral(lit = LInt(value = v, suffix = suffix, raw = "")), span = sp())
}

func restoredValueMark(): Expr {
  val args: List[CallArg] = newList()
  args.add(CAPositional(expr = Expr(kind = ELiteral(lit = LString(text = "restored")), span = sp())))
  Expr(kind = ECall(fn = Expr(kind = EPath(path = pathOf("panic")), span = sp()), args = args), span = sp())
}

func constExpr(v: in Option[TLit]): Expr {
  match v {
    case Some(l) -> match l {
      case TLInt(n) -> intExpr(n)
      case TLBool(b) -> Expr(kind = ELiteral(lit = LBool(value = b)), span = sp())
      case TLString(s) -> Expr(kind = ELiteral(lit = LString(text = s)), span = sp())
      case _ -> intExpr(0)
    }
    case None -> intExpr(0)
  }
}

/// The declared names of the extern types `i` declares, by host name, added to `into`.  A package
/// refers to an extern type of another package by its host name only, so the names of every
/// package a consumer loads are gathered first (format 10, `IfAttrs.declName`).
pub func externNamesOf(i: in Iface, into: in Map[String, String]) {
  for d in i.decls {
    match d.detail {
      case IfDExtern(_, host) -> if d.attrs.declName.length > 0 and not into.containsKey(host) {
        into.add(host, d.attrs.declName)
      }
      case _ -> ()
    }
  }
}

/// The key under which `externPackageNamesOf` records the name package `pkg` declares the host extern type `host` by.
pub func externPackageKey(pkg: in String, host: in String): String {
  externPackageKeyPrefix(pkg) + host
}

/// The prefix of every `externPackageKey` of `pkg`; no host type name starts with it.
pub func externPackageKeyPrefix(pkg: in String): String {
  externPackageKeyMarker() + pkg + externPackageKeyMarker()
}

/// What starts every `externPackageKey`.
pub func externPackageKeyMarker(): String {
  "\u{0001}"
}

/// The names `i` declares its extern types by, each qualified by the package that declares it (`Std.RegexHost.Regex`), which a
/// dependency's signatures resolve whatever its import of that package looked like (D333), under `externPackageKey`: a consumer
/// picks the names of the packages a package can see (docs/70 phase 5c, D1551).
pub func externPackageNamesOf(i: in Iface, into: in Map[String, String]) {
  for d in i.decls {
    match d.detail {
      case IfDExtern(_, host) -> if d.attrs.declName.length > 0 {
        into[externPackageKey(i.header.pkg, host)] = i.header.pkg + "." + d.attrs.declName
      }
      case _ -> ()
    }
  }
}

/// The signature-only items of `i`, numbered with `it`, the interner `i` was decoded with.
/// `externNames` are the declared names of the extern types the package may name (`externNamesOf`).
pub func itemsOfIface(i: in Iface, it: in DefPathInterner, externNames: in Map[String, String]): IfaceItemsResult {
  val c = ItemsCtx(
    pkg = i.header.pkg,
    it = it,
    names = newMap(),
    externNames = externNames,
    ownExterns = newMap(),
    notes = newList()
  )
  externNamesOf(i, c.ownExterns)
  externNamesOf(i, c.externNames)
  for d in i.decls {
    val tps = typeParamsOfDecl(d)
    if tps.count > 0 {
      val ns: List[String] = newList()
      for tp in tps {
        ns.add(tp.name)
      }
      val id = internDefPath(it, d.path).id
      if not c.names.containsKey(id) {
        c.names.add(id, ns)
      }
    }
  }
  val items: List[Item] = newList()
  for d in i.decls {
    match itemOf(c, i.decls, d) {
      case Some(item) -> items.add(item)
      case None -> ()
    }
  }
  IfaceItemsResult(items = items, notes = c.notes, formatVersion = i.header.formatVersion)
}

/// The non-generic hidden functions `i` exports, as public function declarations under their own names (docs/70 §9.4, D1176,
/// D1205): a backend that emits every private function callable from another assembly knows a restored package's private
/// function from this, so a carried generic body that calls one can bind it.  A hidden generic function is not here: a
/// consumer specialises it from its carried body.
pub func hiddenFunctionDecls(
  i: in Iface, it: in DefPathInterner, externNames: in Map[String, String]
): List[FunctionDecl] {
  val c = ItemsCtx(
    pkg = i.header.pkg,
    it = it,
    names = newMap(),
    externNames = externNames,
    ownExterns = newMap(),
    notes = newList()
  )
  externNamesOf(i, c.ownExterns)
  externNamesOf(i, c.externNames)
  val found: List[FunctionDecl] = newList()
  for d in i.decls {
    if ifVisCode(d.vis) == ifVisCode(IfHidden) and ifKindCode(d.kind) == ifKindCode(IfKFunc) and segCount(d) == 1 {
      match d.detail {
        case IfDFunc(tps, _, _, _, _, _, _) -> if tps.count == 0 {
          match funcOf(c, nameOfSegment(lastOf(d.path)), IfPublic, d) {
            case Some(fn) -> found.add(fn)
            case None -> ()
          }
        }
        case _ -> ()
      }
    }
  }
  found
}

/// The declaration items a consumer reads a dependency from, built from the interface encoded in `bytes` (docs/70 §9,
/// D1541, D1565).  None when the bytes do not decode.
pub func checkerItemsOfBytes(bytes: in slice[Byte], externNames: in Map[String, String]): Option[IfaceItemsResult] {
  val it = newDefPathInterner()
  match decodeIface(bytes, it) {
    case Ok(i) -> Some(value = itemsOfIface(i, it, externNames))
    case Err(_) -> None
  }
}

/// The declared extern type names (`externNamesOf`) of the interface encoded in `bytes`, added to `into` together with
/// its `externPackageNamesOf`; nothing when the bytes do not decode.
pub func externNamesOfBytes(bytes: in slice[Byte], into: in Map[String, String]) {
  match decodeIface(bytes, newDefPathInterner()) {
    case Ok(i) -> {
      externNamesOf(i, into)
      externPackageNamesOf(i, into)
    }
    case Err(_) -> ()
  }
}

/// `hiddenFunctionDecls` of the interface encoded in `bytes`; empty when the bytes do not decode.
pub func hiddenFunctionDeclsOfBytes(bytes: in slice[Byte]): List[FunctionDecl] {
  val it = newDefPathInterner()
  match decodeIface(bytes, it) {
    case Ok(i) -> hiddenFunctionDecls(i, it, newMap())
    case Err(_) -> newList()
  }
}

// ── Shapes ───────────────────────────────────────────────────────────────────
func joinWith(xs: in List[String], sep: in String): String {
  var s = ""
  var k = 0
  while k < xs.count {
    if k > 0 {
      s = s + sep
    }
    s = s + xs[k]
    k = k + 1
  }
  s
}

func lastName(p: in ModulePath): String {
  p.segments[p.segments.count - 1]
}

func shapeArg(a: in TypeArg): String {
  match a {
    case TAType(t) -> shapeTy(t)
    case TAValue(e) -> match e.kind {
      case ELiteral(lit) -> match lit { case LInt(v, _, _) -> toString(v); case _ -> "?" }
      case _ -> "?"
    }
  }
}

/// A type expression as text, package qualifiers dropped.
pub func shapeTy(t: in TypeExpr): String {
  match t.kind {
    case TUnit -> "Unit"
    case Px.TNever -> "Never"
    case TSelf -> "Self"
    case TRef(p) -> lastName(p)
    case TGenericApp(h, args) -> {
      val parts: List[String] = newList()
      for a in args {
        parts.add(shapeArg(a))
      }
      lastName(h) + "[" + joinWith(parts, ", ") + "]"
    }
    case Px.TSlice(e) -> "slice[" + shapeTy(e) + "]"
    case Px.TNullable(inner) -> shapeTy(inner) + "?"
    case TParen(inner) -> shapeTy(inner)
    case Px.TArray(size, e) -> "array[" + shapeArg(size) + ", " + shapeTy(e) + "]"
    case Px.TTuple(ts) -> {
      val parts: List[String] = newList()
      for x in ts {
        parts.add(shapeTy(x))
      }
      "(" + joinWith(parts, ", ") + ")"
    }
    case TFunction(ps, r) -> {
      val parts: List[String] = newList()
      for x in ps {
        parts.add(shapeTy(x))
      }
      "(" + joinWith(parts, ", ") + ") -> " + shapeTy(r)
    }
    case Px.TRefined(u, range) -> lastName(u) + " range " + shapeRange(range)
    case TError -> "<error>"
  }
}

func shapeBound(e: in Expr): String {
  match e.kind {
    case ELiteral(lit) -> match lit { case LInt(v, _, _) -> toString(v); case _ -> "?" }
    case EPrefix(_, operand) -> "-" + shapeBound(operand)
    case _ -> "?"
  }
}

func shapeRange(r: in RangeBound): String {
  match r {
    case RBClosed(lo, hi) -> shapeBound(lo) + "..=" + shapeBound(hi)
    case RBHalfOpen(lo, hi, _) -> shapeBound(lo) + ".." + shapeBound(hi)
    case RBLowerOpen(hi) -> ".." + shapeBound(hi)
    case RBUpperOpen(lo) -> shapeBound(lo) + ".."
  }
}

func shapeGenerics(g: in Option[GenericParams], wh: in Option[WhereClause]): String {
  var s = ""
  match g {
    case Some(gp) -> {
      val parts: List[String] = newList()
      for p in gp.params {
        match p {
          case GPType(n, _) -> parts.add(n)
          case GPValue(n, ct, _) -> parts.add(n + ": " + shapeTy(ct))
        }
      }
      if parts.count > 0 {
        s = "[" + joinWith(parts, ", ") + "]"
      }
    }
    case None -> ()
  }
  match wh {
    case Some(w) -> {
      val parts: List[String] = newList()
      for b in w.bounds {
        val cs: List[String] = newList()
        for cr in b.constraints {
          var cs1 = lastName(cr.head)
          if cr.args.count > 0 {
            val targs: List[String] = newList()
            for a in cr.args {
              targs.add(shapeArg(a))
            }
            cs1 = cs1 + "[" + joinWith(targs, ", ") + "]"
          }
          cs.add(cs1)
        }
        parts.add(b.name + ": " + joinWith(cs, " + "))
      }
      if parts.count > 0 {
        s = s + " where " + joinWith(parts, ", ")
      }
    }
    case None -> ()
  }
  s
}

func hasAnn(anns: in List[Annotation], name: in String): Bool {
  for a in anns {
    if a.name.segments.count == 1 and a.name.segments[0] == name {
      return true
    }
  }
  false
}

func shapeParam(p: in Param): String {
  val mode = match p.mode { case PMIn -> "in"; case PMOut -> "out"; case PMInout -> "inout" }
  val dflt = match p.dflt { case Some(_) -> " = _"; case None -> "" }
  p.name + ": " + mode + " " + shapeTy(p.ty) + dflt
}

/// A return type; an omitted one and an explicit `Unit` are the same signature.
func shapeRet(r: in Option[TypeExpr]): String {
  match r {
    case Some(t) -> match shapeTy(t) { case "Unit" -> ""; case other -> ": " + other }
    case None -> ""
  }
}

func shapeFunc(fn: in FunctionDecl): String {
  shapeFuncWith(fn, newList())
}

/// `outer` are the annotations on the item around the function: the parser puts `@pure` and `@io`
/// there when the declaration is a `pub func`.
func shapeFuncWith(fn: in FunctionDecl, outer: in List[Annotation]): String {
  val ps: List[String] = newList()
  for p in fn.params {
    ps.add(shapeParam(p))
  }
  val ret = shapeRet(fn.ret)
  val flags = (if fn.isAsync { "async " } else { "" }) +
    (if hasAnn(fn.annotations, "pure") or hasAnn(outer, "pure") { "@pure " } else { "" }) +
    (if hasAnn(fn.annotations, "io") or hasAnn(outer, "io") { "@io " } else { "" })
  flags + "func " + fn.name + shapeGenerics(fn.generics, fn.whereClause) + "(" + joinWith(ps, ", ") + ")" + ret
}

func shapeInit(init: in Option[Expr]): String {
  match init {
    case Some(_) -> " = _"
    case None -> ""
  }
}

func shapeParams(params: in List[Param]): String {
  val ps: List[String] = newList()
  for p in params {
    ps.add(shapeParam(p))
  }
  joinWith(ps, ", ")
}

func shapeSig(sig: in FunctionSig): String {
  val ps: List[String] = newList()
  for p in sig.params {
    ps.add(shapeParam(p))
  }
  val ret = shapeRet(sig.ret)
  val flags = (if sig.isAsync { "async " } else { "" }) + (if hasAnn(sig.annotations, "pure") { "@pure " } else { "" })
  flags + "func " + sig.name + shapeGenerics(sig.generics, sig.whereClause) + "(" + joinWith(ps, ", ") + ")" + ret
}

func shapeField(f: in FieldDecl): String {
  (if f.isMutable { "var " } else { "" }) + f.name + ": " + shapeTy(f.ty) +
    (match f.dflt { case Some(_) -> " = _"; case None -> "" })
}

func shapeVis(v: in Option[Visibility]): String {
  match v {
    case Some(vis) -> match vis { case VisPub(_) -> "pub "; case VisInternal(_) -> "internal " }
    case None -> ""
  }
}

func sorted(xs: in List[String]): List[String] {
  val res: List[String] = newList()
  for s in sortStrings(xs.toArray()) {
    res.add(s)
  }
  res
}

/// The name a type expression is headed by: `Box` for `Box[T]`.
func shapeHead(t: in TypeExpr): String {
  match t.kind {
    case TRef(p) -> lastName(p)
    case TGenericApp(h, _) -> lastName(h)
    case _ -> shapeTy(t)
  }
}

/// One declaration of `it` as a line of normal-form text: `<kind> <name>` then the signature.
/// `None` for an item kind the comparison does not cover.
pub func itemShape(it: in Item): Option[String] {
  val vis = shapeVis(it.visibility)
  match it.kind {
    case IFunc(fn) -> Some(value = vis + shapeFuncWith(fn, it.annotations))
    case IRecord(r) -> {
      val parts: List[String] = newList()
      val methods: List[String] = newList()
      for m in r.members {
        match m {
          case RMField(f) -> parts.add(shapeField(f))
          case RMFunc(fn) -> methods.add(shapeFunc(fn))
          case _ -> ()
        }
      }
      Some(
        value = vis + (if r.isRef { "ref " } else { "" }) + (if r.isForeign { "foreign " } else { "" }) + "record " + r.name +
          shapeGenerics(r.generics, r.whereClause) +
          " { " +
          joinWith(parts, ", ") +
          " }" +
          (if methods.count > 0 { " methods { " + joinWith(sorted(methods), "; ") + " }" } else { "" })
      )
    }
    case IExposedRec(r) -> {
      val parts: List[String] = newList()
      for m in r.members {
        match m {
          case RMField(f) -> parts.add(shapeField(f))
          case _ -> ()
        }
      }
      Some(
        value = vis + "exposed record " + r.name + shapeGenerics(r.generics, r.whereClause) + " { " + joinWith(parts, ", ") +
          " }"
      )
    }
    case IUnion(u) -> {
      val cs: List[String] = newList()
      for cs1 in u.cases {
        val fs: List[String] = newList()
        for f in cs1.fields {
          match f {
            case UFNamed(n, t, _) -> fs.add(n + ": " + shapeTy(t))
            case UFPos(t, _) -> fs.add(shapeTy(t))
          }
        }
        cs.add(cs1.name + "(" + joinWith(fs, ", ") + ")")
      }
      Some(value = vis + "union " + u.name + shapeGenerics(u.generics, u.whereClause) + " { " + joinWith(cs, ", ") + " }")
    }
    case IEnum(e) -> {
      val cs: List[String] = newList()
      for c in e.cases {
        cs.add(c.name)
      }
      Some(value = vis + "enum " + e.name + " { " + joinWith(cs, ", ") + " }")
    }
    case IOpaque(o) -> Some(value = vis + "opaque " + o.name + shapeGenerics(o.generics, o.whereClause))
    case IProtected(p) -> {
      val parts: List[String] = newList()
      val methods: List[String] = newList()
      for m in p.members {
        match m {
          case PMField(pf) -> match pf {
            case PFImmutable(f) -> parts.add(shapeField(f))
            case PFVar(n, t, init, _, _, _) -> parts.add("var " + n + ": " + shapeTy(t) + shapeInit(init))
            case PFLet(n, t, init, _, _, _) -> parts.add(n + ": " + shapeTy(t) + shapeInit(init))
          }
          case PMFunc(fn) -> methods.add(shapeFunc(fn))
          case PMEntry(e) -> methods.add("entry " + e.name + "(" + shapeParams(e.params) + ")" + shapeRet(e.ret))
          case _ -> ()
        }
      }
      Some(
        value = vis + "protected " + p.name + shapeGenerics(p.generics, p.whereClause) + " { " + joinWith(parts, ", ") +
          " }" +
          (if methods.count > 0 { " methods { " + joinWith(sorted(methods), "; ") + " }" } else { "" })
      )
    }
    case IDistinctType(d) -> Some(
      value = vis + "distinct " + d.name + shapeGenerics(d.generics, None) + " = " +
        shapeTy(d.underlying) +
        (
          match d.rangeClause {
            case Some(r) -> " range " + shapeRange(r)
            case None -> ""
          }
        )
    )
    case ITypeAlias(a) -> Some(
      value = vis + "alias " + a.name + shapeGenerics(a.generics, None) + " = " + shapeTy(a.rhs)
    )
    case IInterface(i) -> {
      val ms: List[String] = newList()
      for m in i.members {
        match m {
          case IMSig(sig) -> ms.add(shapeSig(sig))
          case IMFunc(fn) -> ms.add(shapeFunc(fn) + " = _")
          case _ -> ()
        }
      }
      Some(
        value = vis + "interface " + i.name + shapeGenerics(i.generics, i.whereClause) + " { " + joinWith(sorted(ms), "; ") +
          " }"
      )
    }
    case IImpl(im) -> Some(value = "impl " + lastName(im.iface.head) + " for " + shapeHead(im.target))
    case IExternType(e) -> Some(value = "extern type " + e.name + shapeGenerics(e.generics, None) + " = " + e.clrName)
    case IConst(c) -> Some(value = vis + "const " + c.name + ": " + shapeTy(c.ty))
    case IVal(v) -> match v.pattern.kind {
      case PBinding(n, _) -> Some(
        value = vis + "val " + n +
          (
            match v.ty {
              case Some(t) -> ": " + shapeTy(t)
              case None -> ""
            }
          )
      )
      case _ -> None
    }
    case _ -> None
  }
}

/// The shapes of the items that cross a package boundary (`pub` or `internal`, and extern types),
/// as `kind name` keys with their shape text, sorted by key.
pub func itemShapes(items: in List[Item]): List[String] {
  val res: List[String] = newList()
  for it in items {
    val visible = match it.visibility { case Some(_) -> true; case None -> false }
    val isExt = match it.kind { case IExternType(_) -> true; case IImpl(_) -> true; case _ -> false }
    val isFn = match it.kind {
      case IFunc(fd) -> match fd.visibility { case Some(_) -> true; case None -> false }
      case _ -> false
    }
    if visible or isExt or isFn {
      match itemShape(it) {
        case Some(s) -> res.add(s)
        case None -> ()
      }
    }
  }
  sorted(res)
}
