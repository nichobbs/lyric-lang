//! component_glue.l — Lyric.ComponentGlue: the WIT and canonical-ABI layer of
//! the wasm32 `component` shape (docs/35 §7, phase W4).
//!
//! The component shape lifts and lowers every export in Lyric, not in C.  For
//! each `pub func` of a package it can carry, `componentRewriteFile` appends
//! generated Lyric shims to that package's AST before type checking:
//!
//!   * `__cabi_lift_<n>` / `__cabi_load_<n>` read a value of a WIT type from
//!     the flat core-argument stream or from linear memory;
//!   * `__cabi_store_<n>` / `__cabi_free_<n>` write one to memory and release
//!     what a stored value allocated (`cabi_post_*`);
//!   * `__cabi_ex_<i>` runs one export: lift the arguments, call the function,
//!     lower the result.
//!
//! The shims reach linear memory and the argument/result slots only through a
//! handful of C helpers (`lyric_cabi_*`) that `renderCabi` writes into the
//! generated `<stem>.cabi.c`, next to the per-export core wrappers (a wrapper
//! pushes its flat core parameters into the slot array, calls the shim and
//! returns the result slot or the return-area pointer).  Because the type
//! knowledge lives in Lyric, no heap value, by-value record or inline union
//! ever crosses the C boundary, so the wrappers need no knowledge of the native
//! layouts.  `renderWit` writes the matching WIT package.
package Lyric.ComponentGlue

import Std.Core
import Std.Collections
import Std.String as Str
import Std.Char as Ch
import Lyric.Parser
import Lyric.Resolve.{perFileImports}
import Lyric.WasmGlue.{WasmImport}

/// WIT's reserved words, which a Lyric name must escape with `%`.
func isWitKeyword(w: in String): Bool {
  w == "use" or w == "type" or w == "func" or w == "u8" or w == "u16" or w == "u32" or w == "u64" or w == "s8" or
    w == "s16" or
    w == "s32" or
    w == "s64" or
    w == "f32" or
    w == "f64" or
    w == "char" or
    w == "record" or
    w == "flags" or
    w == "variant" or
    w == "enum" or
    w == "bool" or
    w == "string" or
    w == "option" or
    w == "result" or
    w == "list" or
    w == "tuple" or
    w == "as" or
    w == "from" or
    w == "static" or
    w == "interface" or
    w == "world" or
    w == "import" or
    w == "export" or
    w == "package" or
    w == "constructor" or
    w == "include" or
    w == "with" or
    w == "resource" or
    w == "own" or
    w == "borrow" or
    w == "future" or
    w == "stream"
}

func isUpperCh(c: in Char): Bool {
  c >= 'A' and c <= 'Z'
}

func isLowerCh(c: in Char): Bool {
  c >= 'a' and c <= 'z'
}

func isAlnumCh(c: in Char): Bool {
  isLowerCh(c) or isUpperCh(c) or isDigitCh(c)
}

func isDigitCh(c: in Char): Bool {
  c >= '0' and c <= '9'
}

func lowerCh(c: in Char): String {
  if isUpperCh(c) {
    Ch.asciiToLower(c).toString()
  } else {
    c.toString()
  }
}

/// A Lyric identifier as a WIT kebab-case name: `customerId`, `customer_id` and
/// `CustomerId` become `customer-id`; an acronym stays one word (`IOError` is
/// `io-error`).  A name that is a WIT keyword is escaped with `%`.
pub func witName(s: in String): String {
  var acc = ""
  var i = 0
  while i < s.length {
    val c = Str.charAtOrReplacement(s, i)
    val prev = if i > 0 { Str.charAtOrReplacement(s, i - 1) } else { ' ' }
    val next = if i + 1 < s.length { Str.charAtOrReplacement(s, i + 1) } else { ' ' }
    if c == '_' or c == '.' or c == '-' {
      if acc.length > 0 and not Str.endsWith(acc, "-") {
        acc = acc + "-"
      }
    } else if isUpperCh(c) {
      val boundary = isLowerCh(prev) or isDigitCh(prev) or (isUpperCh(prev) and isLowerCh(next))
      if boundary and acc.length > 0 and not Str.endsWith(acc, "-") {
        acc = acc + "-"
      }
      acc = acc + lowerCh(c)
    } else {
      acc = acc + c.toString()
    }
    i = i + 1
  }
  if isWitKeyword(acc) {
    "%" + acc
  } else {
    acc
  }
}

// ─── The WIT type model ──────────────────────────────────────────────────────
pub union WitTy {
  case WBool
  case WByte
  case WInt
  case WLong
  case WFloat
  case WDouble
  case WString
  case WUnit
  case WOption(inner: WitTy)
  case WResult(ok: WitTy, err: WitTy)
  case WList(elem: WitTy)
  /// `Map[K, V]`: the WIT `list<tuple<k, v>>`, laid out as that list.
  case WMap(key: WitTy, value: WitTy)
  /// A plugin handle (`@plugin_handle pub type H = Long`, docs/69 §4.5): the WIT
  /// `u64`, carrying the handle's `Long` bits.
  case WHandle(name: String)
  case WTuple(elems: List[WitTy])
  case WRecord(name: String, fields: List[WitField])
  case WVariant(name: String, cases: List[WitCase])
  case WEnum(name: String, cases: List[String])
}

pub record WitField {
  name: String
  ty: WitTy
}

/// One variant case: its Lyric name, its payload (`WUnit` when none) and how a
/// value is built or matched (`fieldName` is "" for a positional payload).
pub record WitCase {
  name: String
  payload: WitTy
  fieldName: String
}

func isUnit(t: in WitTy): Bool {
  match t {
    case WUnit -> true
    case _ -> false
  }
}

/// The Lyric source spelling of a type.
func lyricTy(t: in WitTy): String {
  match t {
    case WBool -> "Bool"
    case WByte -> "Byte"
    case WInt -> "Int"
    case WLong -> "Long"
    case WFloat -> "Float"
    case WDouble -> "Double"
    case WString -> "String"
    case WUnit -> "Unit"
    case WOption(inner) -> "Option[" + lyricTy(inner) + "]"
    case WResult(ok, err) -> "Result[" + lyricTy(ok) + ", " + lyricTy(err) + "]"
    case WList(elem) -> "List[" + lyricTy(elem) + "]"
    case WMap(key, value) -> "Map[" + lyricTy(key) + ", " + lyricTy(value) + "]"
    case WHandle(name) -> name
    case WTuple(elems) -> {
      val parts: List[String] = newList()
      for e in elems {
        parts.add(lyricTy(e))
      }
      "(" + Str.joinList(", ", parts) + ")"
    }
    case WRecord(name, _) -> name
    case WVariant(name, _) -> name
    case WEnum(name, _) -> name
  }
}

/// A structural key: equal keys are the same WIT type.
func tyKey(t: in WitTy): String {
  match t {
    case WRecord(name, _) -> "R:" + name
    case WVariant(name, _) -> "V:" + name
    case WEnum(name, _) -> "E:" + name
    case WHandle(name) -> "H:" + name
    case WTuple(_) -> "T:" + lyricTy(t)
    case _ -> lyricTy(t)
  }
}

/// A type that is a single canonical-ABI scalar with no generated shim.
func isPrim(t: in WitTy): Bool {
  match t {
    case WBool -> true
    case WByte -> true
    case WInt -> true
    case WLong -> true
    case WFloat -> true
    case WDouble -> true
    case _ -> false
  }
}

// ─── Resolving Lyric types ───────────────────────────────────────────────────
/// Another package of the project, as far as the type resolver needs it.
record PeerPkg {
  pkg: String
  records: List[RecordDecl]
  unions: List[UnionDecl]
  enums: List[EnumDecl]
  /// Its plugin handles: distinct types over `Long` that `Lyric.PluginExpand`
  /// marked `@__componentHandle` (the WIT `u64`).
  handles: List[String]
  /// The names of its `pub` (or `internal`) types: the ones another package may name.
  pubs: List[String]
  imports: List[ImportDecl]
  /// Each file's own imports by `Position.fileId` (docs/70 §4.1); empty for a
  /// package of one unnumbered file, then `imports` serves.
  fileImports: List[List[ImportDecl]] = newList()
}

/// The types a package declares, plus what it can reach: `qual` is "" for the
/// package being shimmed and "<package>." for a peer resolved on its behalf, so
/// a foreign type's name carries its declaring package.
record TypeTable {
  pkg: String
  qual: String
  records: List[RecordDecl]
  unions: List[UnionDecl]
  enums: List[EnumDecl]
  handles: List[String]
  pubs: List[String]
  imports: List[ImportDecl]
  /// Each file's own imports by `Position.fileId` (docs/70 §4.1); empty for a
  /// package of one unnumbered file, then `imports` serves.
  fileImports: List[List[ImportDecl]] = newList()
  peers: List[PeerPkg]
}

func isVisibleOutside(v: in Option[Visibility]): Bool {
  match v {
    case Some(_) -> true
    case None -> false
  }
}

/// The marker `Lyric.PluginExpand` puts on a `@plugin_handle` distinct type in a
/// component build, so the handle crosses as the WIT `u64` (docs/69 §9.3).
val componentHandleMarker: String = "__componentHandle"

func isComponentHandle(it: in Item, d: in DistinctTypeDecl): Bool {
  val overLong = match d.underlying.kind {
    case TRef(path) -> path.segments.count == 1 and path.segments[0] == "Long"
    case _ -> false
  }
  overLong and not hasGenerics(d.generics) and isSome(findAnnotation(it.annotations, componentHandleMarker))
}

func peerOf(file: in SourceFile): PeerPkg {
  val records: List[RecordDecl] = newList()
  val unions: List[UnionDecl] = newList()
  val enums: List[EnumDecl] = newList()
  val handles: List[String] = newList()
  val pubs: List[String] = newList()
  for it in file.items {
    match it.kind {
      case IRecord(d) -> {
        records.add(d)
        if isVisibleOutside(it.visibility) {
          pubs.add(d.name)
        }
      }
      case IExposedRec(d) -> {
        records.add(d)
        if isVisibleOutside(it.visibility) {
          pubs.add(d.name)
        }
      }
      case IDistinctType(d) -> {
        if isComponentHandle(it, d) {
          handles.add(d.name)
          if isVisibleOutside(it.visibility) {
            pubs.add(d.name)
          }
        }
      }
      case IUnion(d) -> {
        unions.add(d)
        if isVisibleOutside(it.visibility) {
          pubs.add(d.name)
        }
      }
      case IEnum(d) -> {
        enums.add(d)
        if isVisibleOutside(it.visibility) {
          pubs.add(d.name)
        }
      }
      case _ -> ()
    }
  }
  PeerPkg(
    pkg = pkgNameOf(file),
    records = records,
    unions = unions,
    enums = enums,
    handles = handles,
    pubs = pubs,
    imports = file.imports,
    fileImports = perFileImports(file)
  )
}

/// The table of `file`, which can also name the `pub` types of `peers` (the
/// other packages of the project) through its imports.
func tableOf(file: in SourceFile, peers: in List[SourceFile]): TypeTable {
  val own = peerOf(file)
  val others: List[PeerPkg] = newList()
  for f in peers {
    if pkgNameOf(f) != own.pkg {
      others.add(peerOf(f))
    }
  }
  TypeTable(
    pkg = own.pkg,
    qual = "",
    records = own.records,
    unions = own.unions,
    enums = own.enums,
    handles = own.handles,
    pubs = own.pubs,
    imports = own.imports,
    fileImports = own.fileImports,
    peers = others
  )
}

/// The table a peer's own types resolve in: its declarations, its imports, and the
/// other peers it may reach.
func tableOfPeer(peer: in PeerPkg, tbl: in TypeTable): TypeTable {
  val others: List[PeerPkg] = newList()
  for q in tbl.peers {
    if q.pkg != peer.pkg {
      others.add(q)
    }
  }
  TypeTable(
    pkg = peer.pkg,
    qual = peer.pkg + ".",
    records = peer.records,
    unions = peer.unions,
    enums = peer.enums,
    handles = peer.handles,
    pubs = peer.pubs,
    imports = peer.imports,
    fileImports = peer.fileImports,
    peers = others
  )
}

/// `tbl` as the file `fileId` sees names: that file's own imports.  A synthesised
/// node (no file) and a package of one unnumbered file keep the package's.
func tableAtFile(tbl: in TypeTable, fileId: in Int): TypeTable {
  if fileId < 0 or fileId >= tbl.fileImports.count {
    return tbl
  }
  tbl.copy(imports = tbl.fileImports[fileId])
}

func hasGenerics(g: in Option[GenericParams]): Bool {
  match g {
    case Some(_) -> true
    case None -> false
  }
}

func okTy(t: in WitTy): Result[WitTy, String] {
  Ok(value = t)
}

func failTy(msg: in String): Result[WitTy, String] {
  Err(error = msg)
}

/// `Unit` is a valid result and a valid `result<_, E>` side, but not a parameter,
/// field or element.
func resolveValueTy(te: in TypeExpr, tbl: in TypeTable, depth: in Int): Result[WitTy, String] {
  match resolveTy(te, tbl, depth) {
    case Ok(t) -> {
      if isUnit(t) {
        failTy("a Unit value cannot be a parameter, field or element")
      } else {
        okTy(t)
      }
    }
    case Err(e) -> failTy(e)
  }
}

func resolveTy(te: in TypeExpr, tbl0: in TypeTable, depth: in Int): Result[WitTy, String] {
  val tbl = tableAtFile(tbl0, te.span.startPos.fileId)
  if depth > 8 {
    return failTy("the type is recursive or nested too deeply")
  }
  match te.kind {
    case TUnit -> okTy(WUnit)
    case TParen(inner) -> resolveTy(inner, tbl, depth)
    case TNullable(inner) -> match resolveValueTy(inner, tbl, depth + 1) {
      case Ok(t) -> okTy(WOption(inner = t))
      case Err(e) -> failTy(e)
    }
    case TTuple(types) -> {
      if types.count < 2 {
        return failTy("a tuple needs at least two elements")
      }
      val elems: List[WitTy] = newList()
      for te2 in types {
        match resolveValueTy(te2, tbl, depth + 1) {
          case Ok(t) -> elems.add(t)
          case Err(e) -> return failTy("tuple element: " + e)
        }
      }
      okTy(WTuple(elems = elems))
    }
    case TRef(path) -> {
      if path.segments.count == 1 {
        return resolveName(path.segments[0], tbl, depth)
      }
      resolveQualified(path.segments, tbl, depth)
    }
    case TGenericApp(head, args) -> {
      if head.segments.count != 1 {
        return failTy("a qualified generic type is not resolvable here")
      }
      resolveGeneric(head.segments[0], args, tbl, depth)
    }
    case _ -> failTy("this type has no WIT equivalent")
  }
}

func typeArgAt(args: in List[TypeArg], i: in Int): Option[TypeExpr] {
  if i >= args.count {
    return None
  }
  match args[i] {
    case TAType(t) -> Some(value = t)
    case TAValue(_) -> None
  }
}

func resolveGeneric(head: in String, args: in List[TypeArg], tbl: in TypeTable, depth: in Int): Result[WitTy, String] {
  if head == "Option" or head == "List" {
    match typeArgAt(args, 0) {
      case None -> return failTy(head + " needs a type argument")
      case Some(te) -> match resolveValueTy(te, tbl, depth + 1) {
        case Err(e) -> return failTy(e)
        case Ok(t) -> return okTy(if head == "Option" { WOption(inner = t) } else { WList(elem = t) })
      }
    }
  }
  if head == "Map" {
    match typeArgAt(args, 0) {
      case None -> return failTy("Map needs two type arguments")
      case Some(keyTe) -> match typeArgAt(args, 1) {
        case None -> return failTy("Map needs two type arguments")
        case Some(valueTe) -> match resolveValueTy(keyTe, tbl, depth + 1) {
          case Err(e) -> return failTy(e)
          case Ok(keyT) -> match resolveValueTy(valueTe, tbl, depth + 1) {
            case Err(e) -> return failTy(e)
            case Ok(valueT) -> return okTy(WMap(key = keyT, value = valueT))
          }
        }
      }
    }
  }
  if head == "Result" {
    match typeArgAt(args, 0) {
      case None -> return failTy("Result needs two type arguments")
      case Some(okTe) -> match typeArgAt(args, 1) {
        case None -> return failTy("Result needs two type arguments")
        case Some(errTe) -> match resolveTy(okTe, tbl, depth + 1) {
          case Err(e) -> return failTy(e)
          case Ok(okT) -> match resolveTy(errTe, tbl, depth + 1) {
            case Err(e) -> return failTy(e)
            case Ok(errT) -> return okTy(WResult(ok = okT, err = errT))
          }
        }
      }
    }
  }
  failTy("the generic type " + head + " has no WIT equivalent")
}

func resolveName(name: in String, tbl: in TypeTable, depth: in Int): Result[WitTy, String] {
  match name {
    case "Int" -> return okTy(WInt)
    case "Long" -> return okTy(WLong)
    case "Bool" -> return okTy(WBool)
    case "Byte" -> return okTy(WByte)
    case "Float" -> return okTy(WFloat)
    case "Double" -> return okTy(WDouble)
    case "String" -> return okTy(WString)
    case "Unit" -> return okTy(WUnit)
    case _ -> ()
  }
  if declaresType(name, tbl) {
    return resolveDeclared(name, tbl, depth)
  }
  resolveImportedBare(name, tbl, depth)
}

func declaresType(name: in String, tbl: in TypeTable): Bool {
  for d in tbl.records {
    if d.name == name {
      return true
    }
  }
  for d in tbl.unions {
    if d.name == name {
      return true
    }
  }
  for d in tbl.enums {
    if d.name == name {
      return true
    }
  }
  for h in tbl.handles {
    if h == name {
      return true
    }
  }
  false
}

/// A type `tbl` declares itself (its name carries `tbl.qual`).
func resolveDeclared(name: in String, tbl: in TypeTable, depth: in Int): Result[WitTy, String] {
  for d in tbl.records {
    if d.name == name {
      return resolveRecord(d, tbl, depth)
    }
  }
  for d in tbl.unions {
    if d.name == name {
      return resolveUnion(d, tbl, depth)
    }
  }
  for d in tbl.enums {
    if d.name == name {
      val names: List[String] = newList()
      for c in d.cases {
        names.add(c.name)
      }
      if names.count > 256 {
        return failTy("enum " + name + " has more than 256 cases")
      }
      return okTy(WEnum(name = tbl.qual + name, cases = names))
    }
  }
  for h in tbl.handles {
    if h == name {
      return okTy(WHandle(name = tbl.qual + name))
    }
  }
  failTy("the type " + name + " is not a record, union or enum of this package")
}

func importedPkgName(im: in ImportDecl): String {
  Str.joinList(".", im.path.segments)
}

func peerNamed(pkg: in String, tbl: in TypeTable): Option[PeerPkg] {
  for q in tbl.peers {
    if q.pkg == pkg {
      return Some(value = q)
    }
  }
  None
}

/// A type of another project package, reached through the `pub` check and the
/// peer's own scope.
func resolveInPeer(peer: in PeerPkg, name: in String, tbl: in TypeTable, depth: in Int): Result[WitTy, String] {
  var isPub = false
  for n in peer.pubs {
    if n == name {
      isPub = true
    }
  }
  if not isPub {
    return failTy("the type " + name + " of package " + peer.pkg + " is not pub")
  }
  resolveDeclared(name, tableOfPeer(peer, tbl), depth)
}

/// A bare type name brought in by an `import` of another project package: the whole
/// package, or a selected (possibly renamed) name.
func resolveImportedBare(name: in String, tbl: in TypeTable, depth: in Int): Result[WitTy, String] {
  var found: Option[PeerPkg] = None
  var foundName = ""
  var count = 0
  for im in tbl.imports {
    if not im.isExtern {
      match peerNamed(importedPkgName(im), tbl) {
        case None -> ()
        case Some(peer) -> match im.selector {
          case None -> {
            if isNone(im.asAlias) {
              for n in peer.pubs {
                if n == name {
                  found = Some(value = peer)
                  foundName = name
                  count = count + 1
                }
              }
            }
          }
          case Some(sel) -> {
            val items: List[ImportItem] = newList()
            match sel {
              case ISSingle(item) -> items.add(item)
              case ISGroup(group) -> {
                for item in group {
                  items.add(item)
                }
              }
            }
            for item in items {
              val bare = match item.asAlias { case Some(a) -> a; case None -> item.name }
              if bare == name {
                found = Some(value = peer)
                foundName = item.name
                count = count + 1
              }
            }
          }
        }
      }
    }
  }
  if count > 1 {
    return failTy("the type name " + name + " is imported from more than one package")
  }
  match found {
    case Some(peer) -> resolveInPeer(peer, foundName, tbl, depth)
    case None -> failTy(
      "the type " + name +
        " is not a record, union or enum of this package or of a project package it imports"
    )
  }
}

/// `Pkg.Type`, `Alias.Type` or `Last.Type`: the qualifier names this package or an
/// imported project package.
func resolveQualified(segments: in List[String], tbl: in TypeTable, depth: in Int): Result[WitTy, String] {
  val last = segments[segments.count - 1]
  val head: List[String] = newList()
  var si = 0
  while si < segments.count - 1 {
    head.add(segments[si])
    si = si + 1
  }
  val qualifier = Str.joinList(".", head)
  if qualifier == tbl.pkg and tbl.qual.length == 0 {
    if declaresType(last, tbl) {
      return resolveDeclared(last, tbl, depth)
    }
    return failTy("the type " + last + " is not declared by package " + tbl.pkg)
  }
  var hit: Option[PeerPkg] = None
  var count = 0
  for im in tbl.imports {
    if not im.isExtern {
      match peerNamed(importedPkgName(im), tbl) {
        case None -> ()
        case Some(peer) -> {
          val viaAlias = match im.asAlias { case Some(a) -> a == qualifier; case None -> false }
          val viaPath = isNone(im.asAlias) and
            (peer.pkg == qualifier or im.path.segments[im.path.segments.count - 1] == qualifier)
          if viaAlias or viaPath {
            hit = Some(value = peer)
            count = count + 1
          }
        }
      }
    }
  }
  if count > 1 {
    return failTy("the qualifier " + qualifier + " names more than one imported package")
  }
  match hit {
    case Some(peer) -> resolveInPeer(peer, last, tbl, depth)
    case None -> failTy(
      "a qualified type name is resolvable only through an import of a project package: " + qualifier + "." +
        last
    )
  }
}

func resolveRecord(d: in RecordDecl, tbl: in TypeTable, depth: in Int): Result[WitTy, String] {
  if hasGenerics(d.generics) {
    return failTy("the generic record " + d.name + " has no WIT equivalent")
  }
  val fields: List[WitField] = newList()
  for m in d.members {
    match m {
      case RMField(f) -> match resolveValueTy(f.ty, tbl, depth + 1) {
        case Ok(t) -> fields.add(WitField(name = f.name, ty = t))
        case Err(e) -> return failTy("field " + d.name + "." + f.name + ": " + e)
      }
      case _ -> ()
    }
  }
  if fields.count == 0 {
    return failTy("the record " + d.name + " has no fields")
  }
  okTy(WRecord(name = tbl.qual + d.name, fields = fields))
}

func resolveUnion(d: in UnionDecl, tbl: in TypeTable, depth: in Int): Result[WitTy, String] {
  if hasGenerics(d.generics) {
    return failTy("the generic union " + d.name + " has no WIT equivalent")
  }
  val cases: List[WitCase] = newList()
  for c in d.cases {
    if c.fields.count == 0 {
      cases.add(WitCase(name = c.name, payload = WUnit, fieldName = ""))
    } else if c.fields.count == 1 {
      val (te, fname) = match c.fields[0] { case UFNamed(n, ty, _) -> (ty, n); case UFPos(ty, _) -> (ty, "") }
      match resolveValueTy(te, tbl, depth + 1) {
        case Ok(t) -> cases.add(WitCase(name = c.name, payload = t, fieldName = fname))
        case Err(e) -> return failTy("case " + d.name + "." + c.name + ": " + e)
      }
    } else {
      return failTy("case " + d.name + "." + c.name + " has several fields; a WIT variant case carries one payload")
    }
  }
  if cases.count == 0 or cases.count > 256 {
    return failTy("the union " + d.name + " must have between 1 and 256 cases")
  }
  okTy(WVariant(name = tbl.qual + d.name, cases = cases))
}

// ─── Canonical ABI layout ────────────────────────────────────────────────────
/// The payload types of a sum type, indexed by discriminant (`WUnit` = none).
func caseTys(t: in WitTy): List[WitTy] {
  val r: List[WitTy] = newList()
  match t {
    case WOption(inner) -> {
      r.add(WUnit)
      r.add(inner)
    }
    case WResult(ok, err) -> {
      r.add(ok)
      r.add(err)
    }
    case WVariant(_, cases) -> {
      for c in cases {
        r.add(c.payload)
      }
    }
    case _ -> ()
  }
  r
}

func isSum(t: in WitTy): Bool {
  match t {
    case WOption(_) -> true
    case WResult(_, _) -> true
    case WVariant(_, _) -> true
    case _ -> false
  }
}

func alignUp(n: in Int, a: in Int): Int {
  ((n + a - 1) / a) * a
}

func largerOf(a: in Int, b: in Int): Int {
  if a > b {
    a
  } else {
    b
  }
}

/// A tuple's elements as the positional fields its record-shaped layout uses.
func tupleFields(elems: in List[WitTy]): List[WitField] {
  val fields: List[WitField] = newList()
  var i = 0
  while i < elems.count {
    fields.add(WitField(name = "f" + i.toString(), ty = elems[i]))
    i = i + 1
  }
  fields
}

/// The list of pairs a `Map[K, V]` is carried as.
func mapAsList(key: in WitTy, value: in WitTy): WitTy {
  val pair: List[WitTy] = newList()
  pair.add(key)
  pair.add(value)
  WList(elem = WTuple(elems = pair))
}

func alignOf(t: in WitTy): Int {
  match t {
    case WMap(k, v) -> alignOf(mapAsList(k, v))
    case WHandle(_) -> 8
    case WBool -> 1
    case WByte -> 1
    case WInt -> 4
    case WLong -> 8
    case WFloat -> 4
    case WDouble -> 8
    case WString -> 4
    case WList(_) -> 4
    case WUnit -> 1
    case WEnum(_, _) -> 1
    case WTuple(elems) -> alignOf(WRecord(name = "tuple", fields = tupleFields(elems)))
    case WRecord(_, fields) -> {
      var a = 1
      for f in fields {
        a = largerOf(a, alignOf(f.ty))
      }
      a
    }
    case _ -> {
      var a = 1
      for c in caseTys(t) {
        a = largerOf(a, alignOf(c))
      }
      a
    }
  }
}

func sizeOf(t: in WitTy): Int {
  match t {
    case WMap(k, v) -> sizeOf(mapAsList(k, v))
    case WHandle(_) -> 8
    case WBool -> 1
    case WByte -> 1
    case WInt -> 4
    case WLong -> 8
    case WFloat -> 4
    case WDouble -> 8
    case WString -> 8
    case WList(_) -> 8
    case WUnit -> 0
    case WEnum(_, _) -> 1
    case WTuple(elems) -> sizeOf(WRecord(name = "tuple", fields = tupleFields(elems)))
    case WRecord(_, fields) -> {
      var off = 0
      for f in fields {
        off = alignUp(off, alignOf(f.ty)) + sizeOf(f.ty)
      }
      alignUp(off, alignOf(t))
    }
    case _ -> {
      var payload = 0
      for c in caseTys(t) {
        payload = largerOf(payload, sizeOf(c))
      }
      alignUp(payloadOffset(t) + payload, alignOf(t))
    }
  }
}

/// Where a sum type's payload starts: after the 1-byte discriminant.
func payloadOffset(t: in WitTy): Int {
  alignUp(1, alignOf(t))
}

/// The byte offset of field `i` of a record.
func fieldOffset(fields: in List[WitField], i: in Int): Int {
  var off = 0
  var k = 0
  while k < fields.count {
    off = alignUp(off, alignOf(fields[k].ty))
    if k == i {
      return off
    }
    off = off + sizeOf(fields[k].ty)
    k = k + 1
  }
  off
}

/// The core value a flat slot of two cases shares (the canonical `join`).
func joinKind(a: in String, b: in String): String {
  if a == b {
    return a
  }
  if (a == "i32" or a == "f32") and (b == "i32" or b == "f32") {
    return "i32"
  }
  "i64"
}

func flatOf(t: in WitTy): List[String] {
  val r: List[String] = newList()
  match t {
    case WBool -> r.add("i32")
    case WByte -> r.add("i32")
    case WInt -> r.add("i32")
    case WEnum(_, _) -> r.add("i32")
    case WLong -> r.add("i64")
    case WHandle(_) -> r.add("i64")
    case WMap(k, v) -> {
      for kind in flatOf(mapAsList(k, v)) {
        r.add(kind)
      }
    }
    case WFloat -> r.add("f32")
    case WDouble -> r.add("f64")
    case WUnit -> ()
    case WString -> {
      r.add("i32")
      r.add("i32")
    }
    case WList(_) -> {
      r.add("i32")
      r.add("i32")
    }
    case WTuple(elems) -> {
      for e in elems {
        for k in flatOf(e) {
          r.add(k)
        }
      }
    }
    case WRecord(_, fields) -> {
      for f in fields {
        for k in flatOf(f.ty) {
          r.add(k)
        }
      }
    }
    case _ -> {
      r.add("i32")
      for k in joinedPayloadFlat(t) {
        r.add(k)
      }
    }
  }
  r
}

/// The joined flat slots of a sum type's payloads.
func joinedPayloadFlat(t: in WitTy): List[String] {
  val joined: List[String] = newList()
  for c in caseTys(t) {
    val fl = flatOf(c)
    var i = 0
    while i < fl.count {
      if i < joined.count {
        joined[i] = joinKind(joined[i], fl[i])
      } else {
        joined.add(fl[i])
      }
      i = i + 1
    }
  }
  joined
}

/// True when dropping a value of `t` out of memory must free something.
func needsFree(t: in WitTy): Bool {
  match t {
    case WString -> true
    case WList(_) -> true
    case WMap(_, _) -> true
    case WTuple(elems) -> needsFree(WRecord(name = "tuple", fields = tupleFields(elems)))
    case WRecord(_, fields) -> {
      for f in fields {
        if needsFree(f.ty) {
          return true
        }
      }
      false
    }
    case WOption(_) -> casesNeedFree(t)
    case WResult(_, _) -> casesNeedFree(t)
    case WVariant(_, _) -> casesNeedFree(t)
    case _ -> false
  }
}

func casesNeedFree(t: in WitTy): Bool {
  for c in caseTys(t) {
    if needsFree(c) {
      return true
    }
  }
  false
}

// ─── Shim generation ─────────────────────────────────────────────────────────
record Gen {
  keys: List[String]
  tys: List[WitTy]
  chunks: List[String]
}

func newGen(): Gen {
  val keys: List[String] = newList()
  val tys: List[WitTy] = newList()
  val chunks: List[String] = newList()
  Gen(keys = keys, tys = tys, chunks = chunks)
}

func idStr(i: in Int): String {
  i.toString()
}

/// The shim id of a compound type, generating its shims on first use.
func idOf(g: in Gen, t: in WitTy): Int {
  val key = tyKey(t)
  var i = 0
  while i < g.keys.count {
    if g.keys[i] == key {
      return i
    }
    i = i + 1
  }
  val id = g.keys.count
  g.keys.add(key)
  g.tys.add(t)
  emitType(g, t, id)
  id
}

func liftExpr(g: in Gen, t: in WitTy): String {
  match t {
    case WBool -> "(cabiNextI32() != 0)"
    case WByte -> "cabiNextI32().toByte()"
    case WInt -> "cabiNextI32()"
    case WLong -> "cabiNextI64()"
    case WHandle(name) -> name + ".from(cabiNextI64())"
    case WFloat -> "cabiNextF32()"
    case WDouble -> "cabiNextF64()"
    case WUnit -> "()"
    case _ -> "__cabi_lift_" + idStr(idOf(g, t)) + "()"
  }
}

func loadExpr(g: in Gen, t: in WitTy, ptr: in String): String {
  match t {
    case WBool -> "(cabiLoadU8(" + ptr + ") != 0)"
    case WByte -> "cabiLoadU8(" + ptr + ").toByte()"
    case WInt -> "cabiLoadI32(" + ptr + ")"
    case WLong -> "cabiLoadI64(" + ptr + ")"
    case WHandle(name) -> name + ".from(cabiLoadI64(" + ptr + "))"
    case WFloat -> "cabiLoadF32(" + ptr + ")"
    case WDouble -> "cabiLoadF64(" + ptr + ")"
    case WUnit -> "()"
    case _ -> "__cabi_load_" + idStr(idOf(g, t)) + "(" + ptr + ")"
  }
}

func storeStmt(g: in Gen, t: in WitTy, ptr: in String, v: in String): String {
  match t {
    case WBool -> "cabiStoreU8(" + ptr + ", if " + v + " { 1 } else { 0 })"
    case WByte -> "cabiStoreU8(" + ptr + ", " + v + ".toInt())"
    case WInt -> "cabiStoreI32(" + ptr + ", " + v + ")"
    case WLong -> "cabiStoreI64(" + ptr + ", " + v + ")"
    case WHandle(_) -> "cabiStoreI64(" + ptr + ", " + v + ".value)"
    case WFloat -> "cabiStoreF32(" + ptr + ", " + v + ")"
    case WDouble -> "cabiStoreF64(" + ptr + ", " + v + ")"
    case WUnit -> "()"
    case _ -> "__cabi_store_" + idStr(idOf(g, t)) + "(" + ptr + ", " + v + ")"
  }
}

/// A statement releasing what the value of `t` stored at `ptr` allocated.
func freeStmt(g: in Gen, t: in WitTy, ptr: in String): String {
  if not needsFree(t) {
    return "()"
  }
  "__cabi_free_" + idStr(idOf(g, t)) + "(" + ptr + ")"
}

/// A statement setting the single flat result slot from the value `v` of `t`.
func lowerFlatStmt(g: in Gen, t: in WitTy, v: in String): String {
  match t {
    case WBool -> "cabiSetRetI32(if " + v + " { 1 } else { 0 })"
    case WByte -> "cabiSetRetI32(" + v + ".toInt())"
    case WInt -> "cabiSetRetI32(" + v + ")"
    case WLong -> "cabiSetRetI64(" + v + ")"
    case WHandle(_) -> "cabiSetRetI64(" + v + ".value)"
    case WFloat -> "cabiSetRetF32(" + v + ")"
    case WDouble -> "cabiSetRetF64(" + v + ")"
    case WUnit -> "()"
    case _ -> "__cabi_lowerflat_" + idStr(idOf(g, t)) + "(" + v + ")"
  }
}

/// What precedes a union case's name: the union's name, package-qualified for
/// one of another package (a bare case name is not visible through a package
/// import, and two unions of one package may share a case name).
func caseQualifier(unionName: in String): String {
  unionName + "."
}

/// The pattern that matches case `i` of the sum type `t`, binding its payload to `x`.
func armPattern(t: in WitTy, i: in Int): String {
  match t {
    case WOption(_) -> if i == 0 { "None" } else { "Some(x)" }
    case WResult(ok, err) -> {
      val unit = if i == 0 { isUnit(ok) } else { isUnit(err) }
      val head = if i == 0 { "Ok" } else { "Err" }
      if unit {
        head + "(_)"
      } else {
        head + "(x)"
      }
    }
    case WVariant(vname, cases) -> {
      val c = cases[i]
      val head = caseQualifier(vname) + c.name
      if isUnit(c.payload) {
        head
      } else {
        head + "(x)"
      }
    }
    case _ -> "_"
  }
}

/// The expression building case `i` of `t` around the payload expression `x`.
func armBuild(t: in WitTy, i: in Int, x: in String): String {
  match t {
    case WOption(_) -> if i == 0 { "None" } else { "Some(value = " + x + ")" }
    case WResult(ok, err) -> {
      val unit = if i == 0 { isUnit(ok) } else { isUnit(err) }
      val arg = if unit { "()" } else { x }
      if i == 0 {
        "Ok(value = " + arg + ")"
      } else {
        "Err(error = " + arg + ")"
      }
    }
    case WVariant(vname, cases) -> {
      val c = cases[i]
      val head = caseQualifier(vname) + c.name
      if isUnit(c.payload) {
        head
      } else if c.fieldName.length > 0 {
        head + "(" + c.fieldName + " = " + x + ")"
      } else {
        head + "(" + x + ")"
      }
    }
    case _ -> ""
  }
}

/// `if d == 0 { .. } else if d == 1 { .. } else { panic }` over `blocks`.
func discChain(blocks: in List[String]): String {
  var s = ""
  var i = 0
  while i < blocks.count {
    s = s + (if i == 0 { "if" } else { " else if" }) + " d == " + idStr(i) + " {\n" + blocks[i] + "\n}"
    i = i + 1
  }
  s + " else {\n  panic(\"invalid canonical ABI discriminant\")\n}"
}

func emitType(g: in Gen, t: in WitTy, id: in Int) {
  val n = idStr(id)
  val lt = lyricTy(t)
  val lines: List[String] = newList()
  match t {
    case WString -> {
      lines.add("func __cabi_lift_" + n + "(): String {")
      lines.add("  val a = cabiNextI32()")
      lines.add("  val b = cabiNextI32()")
      lines.add("  cabiStringLift(a, b)")
      lines.add("}")
      lines.add("func __cabi_load_" + n + "(ptr: Int): String {")
      lines.add("  cabiStringLift(cabiLoadI32(ptr), cabiLoadI32(ptr + 4))")
      lines.add("}")
      lines.add("func __cabi_store_" + n + "(ptr: Int, v: String): Unit {")
      lines.add("  cabiStoreI32(ptr, cabiStringLower(v))")
      lines.add("  cabiStoreI32(ptr + 4, cabiStringByteLen(v))")
      lines.add("}")
      lines.add("func __cabi_free_" + n + "(ptr: Int): Unit {")
      lines.add("  cabiFree(cabiLoadI32(ptr), cabiLoadI32(ptr + 4), 1)")
      lines.add("}")
    }
    case WEnum(name, cases) -> {
      lines.add("func __cabi_tag_" + n + "(v: " + name + "): Int {")
      lines.add("  match v {")
      var i = 0
      while i < cases.count {
        lines.add("    case " + name + "." + cases[i] + " -> " + idStr(i))
        i = i + 1
      }
      lines.add("  }")
      lines.add("}")
      lines.add("func __cabi_from_tag_" + n + "(d: Int): " + name + " {")
      val blocks: List[String] = newList()
      i = 0
      while i < cases.count {
        blocks.add("  " + name + "." + cases[i])
        i = i + 1
      }
      lines.add(discChain(blocks))
      lines.add("}")
      lines.add("func __cabi_lift_" + n + "(): " + name + " {")
      lines.add("  __cabi_from_tag_" + n + "(cabiNextI32())")
      lines.add("}")
      lines.add("func __cabi_load_" + n + "(ptr: Int): " + name + " {")
      lines.add("  __cabi_from_tag_" + n + "(cabiLoadU8(ptr))")
      lines.add("}")
      lines.add("func __cabi_store_" + n + "(ptr: Int, v: " + name + "): Unit {")
      lines.add("  cabiStoreU8(ptr, __cabi_tag_" + n + "(v))")
      lines.add("}")
      lines.add("func __cabi_lowerflat_" + n + "(v: " + name + "): Unit {")
      lines.add("  cabiSetRetI32(__cabi_tag_" + n + "(v))")
      lines.add("}")
    }
    case WTuple(elems) -> {
      val fields = tupleFields(elems)
      lines.add("func __cabi_lift_" + n + "(): " + lt + " {")
      var i = 0
      while i < elems.count {
        lines.add("  val f" + idStr(i) + " = " + liftExpr(g, elems[i]))
        i = i + 1
      }
      val names: List[String] = newList()
      i = 0
      while i < elems.count {
        names.add("f" + idStr(i))
        i = i + 1
      }
      lines.add("  (" + Str.joinList(", ", names) + ")")
      lines.add("}")
      lines.add("func __cabi_load_" + n + "(ptr: Int): " + lt + " {")
      i = 0
      while i < elems.count {
        lines.add("  val f" + idStr(i) + " = " + loadExpr(g, elems[i], "ptr + " + idStr(fieldOffset(fields, i))))
        i = i + 1
      }
      lines.add("  (" + Str.joinList(", ", names) + ")")
      lines.add("}")
      lines.add("func __cabi_store_" + n + "(ptr: Int, v: " + lt + "): Unit {")
      lines.add("  val (" + Str.joinList(", ", names) + ") = v")
      i = 0
      while i < elems.count {
        lines.add("  " + storeStmt(g, elems[i], "ptr + " + idStr(fieldOffset(fields, i)), names[i]))
        i = i + 1
      }
      lines.add("}")
      if needsFree(t) {
        lines.add("func __cabi_free_" + n + "(ptr: Int): Unit {")
        i = 0
        while i < elems.count {
          lines.add("  " + freeStmt(g, elems[i], "ptr + " + idStr(fieldOffset(fields, i))))
          i = i + 1
        }
        lines.add("}")
      }
    }
    case WRecord(name, fields) -> {
      lines.add("func __cabi_lift_" + n + "(): " + name + " {")
      var i = 0
      while i < fields.count {
        lines.add("  val f" + idStr(i) + " = " + liftExpr(g, fields[i].ty))
        i = i + 1
      }
      val args: List[String] = newList()
      i = 0
      while i < fields.count {
        args.add(fields[i].name + " = f" + idStr(i))
        i = i + 1
      }
      lines.add("  " + name + "(" + Str.joinList(", ", args) + ")")
      lines.add("}")
      lines.add("func __cabi_load_" + n + "(ptr: Int): " + name + " {")
      i = 0
      while i < fields.count {
        lines.add("  val f" + idStr(i) + " = " + loadExpr(g, fields[i].ty, "ptr + " + idStr(fieldOffset(fields, i))))
        i = i + 1
      }
      lines.add("  " + name + "(" + Str.joinList(", ", args) + ")")
      lines.add("}")
      lines.add("func __cabi_store_" + n + "(ptr: Int, v: " + name + "): Unit {")
      i = 0
      while i < fields.count {
        lines.add("  " + storeStmt(g, fields[i].ty, "ptr + " + idStr(fieldOffset(fields, i)), "v." + fields[i].name))
        i = i + 1
      }
      lines.add("}")
      if needsFree(t) {
        lines.add("func __cabi_free_" + n + "(ptr: Int): Unit {")
        i = 0
        while i < fields.count {
          lines.add("  " + freeStmt(g, fields[i].ty, "ptr + " + idStr(fieldOffset(fields, i))))
          i = i + 1
        }
        lines.add("}")
      }
      if flatOf(t).count == 1 {
        lines.add("func __cabi_lowerflat_" + n + "(v: " + name + "): Unit {")
        i = 0
        while i < fields.count {
          if flatOf(fields[i].ty).count == 1 {
            lines.add("  " + lowerFlatStmt(g, fields[i].ty, "v." + fields[i].name))
          }
          i = i + 1
        }
        lines.add("}")
      }
    }
    case WMap(key, value) -> {
      val asList = mapAsList(key, value)
      val listTy = lyricTy(asList)
      val pair: List[WitTy] = newList()
      pair.add(key)
      pair.add(value)
      val pairTy = lyricTy(WTuple(elems = pair))
      lines.add("func __cabi_tomap_" + n + "(l: " + listTy + "): " + lt + " {")
      lines.add("  val m: " + lt + " = newMap()")
      lines.add("  for e in l {")
      lines.add("    val (k, v) = e")
      lines.add("    m[k] = v")
      lines.add("  }")
      lines.add("  m")
      lines.add("}")
      lines.add("func __cabi_tolist_" + n + "(m: " + lt + "): " + listTy + " {")
      lines.add("  val l: " + listTy + " = newList()")
      lines.add("  for k in mapKeys(m) {")
      lines.add("    val e: " + pairTy + " = (k, m[k])")
      lines.add("    l.add(e)")
      lines.add("  }")
      lines.add("  l")
      lines.add("}")
      lines.add("func __cabi_lift_" + n + "(): " + lt + " {")
      lines.add("  __cabi_tomap_" + n + "(" + liftExpr(g, asList) + ")")
      lines.add("}")
      lines.add("func __cabi_load_" + n + "(ptr: Int): " + lt + " {")
      lines.add("  __cabi_tomap_" + n + "(" + loadExpr(g, asList, "ptr") + ")")
      lines.add("}")
      lines.add("func __cabi_store_" + n + "(ptr: Int, v: " + lt + "): Unit {")
      lines.add("  " + storeStmt(g, asList, "ptr", "__cabi_tolist_" + n + "(v)"))
      lines.add("}")
      lines.add("func __cabi_free_" + n + "(ptr: Int): Unit {")
      lines.add("  " + freeStmt(g, asList, "ptr"))
      lines.add("}")
    }
    case WList(elem) -> {
      val size = sizeOf(elem)
      val align = alignOf(elem)
      lines.add("func __cabi_loadlist_" + n + "(ptr: Int, n: Int): " + lt + " {")
      lines.add("  val l: " + lt + " = newList()")
      lines.add("  var i = 0")
      lines.add("  while i < n {")
      lines.add("    l.add(" + loadExpr(g, elem, "ptr + i * " + idStr(size)) + ")")
      lines.add("    i = i + 1")
      lines.add("  }")
      lines.add("  if n > 0 {")
      lines.add("    cabiFree(ptr, n * " + idStr(size) + ", " + idStr(align) + ")")
      lines.add("  }")
      lines.add("  l")
      lines.add("}")
      lines.add("func __cabi_lift_" + n + "(): " + lt + " {")
      lines.add("  val a = cabiNextI32()")
      lines.add("  val b = cabiNextI32()")
      lines.add("  __cabi_loadlist_" + n + "(a, b)")
      lines.add("}")
      lines.add("func __cabi_load_" + n + "(ptr: Int): " + lt + " {")
      lines.add("  __cabi_loadlist_" + n + "(cabiLoadI32(ptr), cabiLoadI32(ptr + 4))")
      lines.add("}")
      lines.add("func __cabi_store_" + n + "(ptr: Int, v: " + lt + "): Unit {")
      lines.add("  val n = v.count")
      lines.add("  if n == 0 {")
      lines.add("    cabiStoreI32(ptr, " + idStr(align) + ")")
      lines.add("  } else {")
      lines.add("    val buf = cabiAlloc(n * " + idStr(size) + ", " + idStr(align) + ")")
      lines.add("    var i = 0")
      lines.add("    while i < n {")
      lines.add("      " + storeStmt(g, elem, "buf + i * " + idStr(size), "v[i]"))
      lines.add("      i = i + 1")
      lines.add("    }")
      lines.add("    cabiStoreI32(ptr, buf)")
      lines.add("  }")
      lines.add("  cabiStoreI32(ptr + 4, n)")
      lines.add("}")
      if needsFree(t) {
        lines.add("func __cabi_free_" + n + "(ptr: Int): Unit {")
        lines.add("  val a = cabiLoadI32(ptr)")
        lines.add("  val n = cabiLoadI32(ptr + 4)")
        if needsFree(elem) {
          lines.add("  var i = 0")
          lines.add("  while i < n {")
          lines.add("    " + freeStmt(g, elem, "a + i * " + idStr(size)))
          lines.add("    i = i + 1")
          lines.add("  }")
        }
        lines.add("  if n > 0 {")
        lines.add("    cabiFree(a, n * " + idStr(size) + ", " + idStr(align) + ")")
        lines.add("  }")
        lines.add("}")
      }
    }
    case _ -> emitSum(g, t, id, lines)
  }
  g.chunks.add(Str.joinList("\n", lines))
}

func emitSum(g: in Gen, t: in WitTy, id: in Int, lines: in List[String]): Unit {
  val n = idStr(id)
  val lt = lyricTy(t)
  val tys = caseTys(t)
  val joinedCount = joinedPayloadFlat(t).count
  val off = payloadOffset(t)
  val liftBlocks: List[String] = newList()
  val loadBlocks: List[String] = newList()
  val freeBlocks: List[String] = newList()
  var i = 0
  while i < tys.count {
    val pt = tys[i]
    if isUnit(pt) {
      val build = armBuild(t, i, "()")
      val skip = if joinedCount > 0 { "  cabiSkip(" + idStr(joinedCount) + ")\n" } else { "" }
      liftBlocks.add(skip + "  " + build)
      loadBlocks.add("  " + build)
    } else {
      val skipN = joinedCount - flatOf(pt).count
      val skip = if skipN > 0 { "  cabiSkip(" + idStr(skipN) + ")\n" } else { "" }
      liftBlocks.add("  val x = " + liftExpr(g, pt) + "\n" + skip + "  " + armBuild(t, i, "x"))
      loadBlocks.add("  val x = " + loadExpr(g, pt, "ptr + " + idStr(off)) + "\n  " + armBuild(t, i, "x"))
    }
    freeBlocks.add("  " + freeStmt(g, pt, "ptr + " + idStr(off)))
    i = i + 1
  }
  lines.add("func __cabi_lift_" + n + "(): " + lt + " {")
  lines.add("  val d = cabiNextI32()")
  lines.add(discChain(liftBlocks))
  lines.add("}")
  lines.add("func __cabi_load_" + n + "(ptr: Int): " + lt + " {")
  lines.add("  val d = cabiLoadU8(ptr)")
  lines.add(discChain(loadBlocks))
  lines.add("}")
  lines.add("func __cabi_store_" + n + "(ptr: Int, v: " + lt + "): Unit {")
  lines.add("  match v {")
  i = 0
  while i < tys.count {
    lines.add("    case " + armPattern(t, i) + " -> {")
    lines.add("      cabiStoreU8(ptr, " + idStr(i) + ")")
    if not isUnit(tys[i]) {
      lines.add("      " + storeStmt(g, tys[i], "ptr + " + idStr(off), "x"))
    }
    lines.add("    }")
    i = i + 1
  }
  lines.add("  }")
  lines.add("}")
  if needsFree(t) {
    lines.add("func __cabi_free_" + n + "(ptr: Int): Unit {")
    lines.add("  val d = cabiLoadU8(ptr)")
    lines.add(discChain(freeBlocks))
    lines.add("}")
  }
  if flatOf(t).count == 1 {
    lines.add("func __cabi_lowerflat_" + n + "(v: " + lt + "): Unit {")
    lines.add("  match v {")
    i = 0
    while i < tys.count {
      lines.add("    case " + armPattern(t, i) + " -> cabiSetRetI32(" + idStr(i) + ")")
      i = i + 1
    }
    lines.add("  }")
    lines.add("}")
  }
}

// ─── Exports ─────────────────────────────────────────────────────────────────
/// One lifted export: the Lyric function, its generated shim and its core signature.
pub record CExport {
  pkg: String
  jsName: String
  wasmName: String
  postName: String
  params: List[WitField]
  ret: WitTy
  flat: List[String]
  retKind: String
  /// An `async func`: a WIT `async func` lifted with a callback (D184).  The shim
  /// is an async function; the C wrappers run scheduler turns until its task
  /// completes and pass the result to `task.return`.
  isAsync: Bool
}

/// An `extern func` marked `@wasmImport("module")`, lowered to a WIT import: the
/// Lyric extern is rewritten to the generated C function `cSym`, which calls the
/// real core import with the canonical flat arguments.
pub record HostImport {
  module: String
  /// The `@wasmImport` module string as written (`npm:node-fetch`, `ui`);
  /// `module` is the WIT interface name it becomes.
  source: String
  name: String
  cSym: String
  params: List[WitField]
  ret: WitTy
  /// True when the signature needs more than the scalar-and-string fast path:
  /// the extern is replaced by a generated Lyric function that stores the
  /// arguments into a memory image, calls `cSym(image, returnArea)`, and
  /// loads the result from the return area (see `emitImageImport`).
  viaImage: Bool
  /// `@wasmImport("m", promise)`: a WIT `async func` import, async-lowered
  /// (D184 item 5).  Always an image import: `cSym` returns a pending host task
  /// the generated `async func` awaits before it loads the result.
  isPromise: Bool
  /// Non-empty for an import a published library declares: the symbol its archive calls, which the C wrapper defines
  /// directly, since no Lyric shim stands between the library's code and the import (docs/76 §12.4).
  linkSymbol: String = ""
}

pub record ComponentPkg {
  pkg: String
  exports: List[CExport]
  defs: List[WitTy]
  notes: List[String]
  imports: List[HostImport]
}

pub record ComponentRewrite {
  file: SourceFile
  info: ComponentPkg
  error: String
}

func pkgNameOf(file: in SourceFile): String {
  Str.joinList(".", file.packageDecl.path.segments)
}

func isPubDecl(d: in FunctionDecl): Bool {
  match d.visibility {
    case Some(VisPub(_)) -> true
    case _ -> false
  }
}

/// The C-extern preamble every shimmed package declares.
func externPreamble(): String {
  val l: List[String] = newList()
  l.add("extern func cabiNextI32(): Int = \"lyric_cabi_next_i32\"")
  l.add("extern func cabiNextI64(): Long = \"lyric_cabi_next_i64\"")
  l.add("extern func cabiNextF32(): Float = \"lyric_cabi_next_f32\"")
  l.add("extern func cabiNextF64(): Double = \"lyric_cabi_next_f64\"")
  l.add("extern func cabiSkip(n: Int): Unit = \"lyric_cabi_skip\"")
  l.add("extern func cabiLoadU8(p: Int): Int = \"lyric_cabi_load_u8\"")
  l.add("extern func cabiLoadI32(p: Int): Int = \"lyric_cabi_load_i32\"")
  l.add("extern func cabiLoadI64(p: Int): Long = \"lyric_cabi_load_i64\"")
  l.add("extern func cabiLoadF32(p: Int): Float = \"lyric_cabi_load_f32\"")
  l.add("extern func cabiLoadF64(p: Int): Double = \"lyric_cabi_load_f64\"")
  l.add("extern func cabiStoreU8(p: Int, v: Int): Unit = \"lyric_cabi_store_u8\"")
  l.add("extern func cabiStoreI32(p: Int, v: Int): Unit = \"lyric_cabi_store_i32\"")
  l.add("extern func cabiStoreI64(p: Int, v: Long): Unit = \"lyric_cabi_store_i64\"")
  l.add("extern func cabiStoreF32(p: Int, v: Float): Unit = \"lyric_cabi_store_f32\"")
  l.add("extern func cabiStoreF64(p: Int, v: Double): Unit = \"lyric_cabi_store_f64\"")
  l.add("extern func cabiStringLift(p: Int, n: Int): String = \"lyric_cabi_string_lift\"")
  l.add("extern func cabiStringLower(s: String): Int = \"lyric_cabi_string_lower\"")
  l.add("extern func cabiStringByteLen(s: String): Int = \"lyric_cabi_string_byte_len\"")
  l.add("extern func cabiAlloc(size: Int, align: Int): Int = \"lyric_cabi_alloc\"")
  l.add("extern func cabiFree(p: Int, size: Int, align: Int): Unit = \"lyric_cabi_free\"")
  l.add("extern func cabiRetArea(size: Int, align: Int): Int = \"lyric_cabi_ret_area\"")
  l.add("extern func cabiSetRetPtr(p: Int): Unit = \"lyric_cabi_set_ret_ptr\"")
  l.add("extern func cabiSetRetI32(v: Int): Unit = \"lyric_cabi_set_ret_i32\"")
  l.add("extern func cabiSetRetI64(v: Long): Unit = \"lyric_cabi_set_ret_i64\"")
  l.add("extern func cabiSetRetF32(v: Float): Unit = \"lyric_cabi_set_ret_f32\"")
  l.add("extern func cabiSetRetF64(v: Double): Unit = \"lyric_cabi_set_ret_f64\"")
  Str.joinList("\n", l)
}

func retKindOf(ret: in WitTy): String {
  val fl = flatOf(ret)
  if fl.count == 0 {
    "none"
  } else if fl.count == 1 {
    fl[0]
  } else {
    "mem"
  }
}

func emitExport(g: in Gen, k: in Int, d: in FunctionDecl, params: in List[WitField], ret: in WitTy): String {
  val lines: List[String] = newList()
  val kn = idStr(k)
  var flatCount = 0
  for p in params {
    flatCount = flatCount + flatOf(p.ty).count
  }
  val spilled = flatCount > 16
  // An async shim is told its call's slot so it can hand its lowered result to
  // that call when its task completes: the scheduler turn that completes it may
  // belong to another call (D184 item 6).
  lines.add(
    "pub " + (if d.isAsync { "async func __cabi_ex_" + kn + "(call: Int)" } else { "func __cabi_ex_" + kn + "()" }) +
      ": Unit {"
  )
  if spilled {
    lines.add("  val base = cabiNextI32()")
    var i = 0
    while i < params.count {
      lines.add("  val a" + idStr(i) + " = " + loadExpr(g, params[i].ty, "base + " + idStr(fieldOffset(params, i))))
      i = i + 1
    }
    var size = 0
    var align = 1
    for p in params {
      size = alignUp(size, alignOf(p.ty)) + sizeOf(p.ty)
      align = largerOf(align, alignOf(p.ty))
    }
    lines.add("  cabiFree(base, " + idStr(alignUp(size, align)) + ", " + idStr(align) + ")")
  } else {
    var i = 0
    while i < params.count {
      lines.add("  val a" + idStr(i) + " = " + liftExpr(g, params[i].ty))
      i = i + 1
    }
  }
  val args: List[String] = newList()
  var ai = 0
  while ai < params.count {
    args.add("a" + idStr(ai))
    ai = ai + 1
  }
  val call = (if d.isAsync { "await " } else { "" }) + d.name + "(" + Str.joinList(", ", args) + ")"
  val kind = retKindOf(ret)
  if kind == "none" {
    lines.add("  " + call)
  } else if kind == "mem" {
    lines.add("  val r = " + call)
    lines.add("  val area = cabiRetArea(" + idStr(sizeOf(ret)) + ", " + idStr(alignOf(ret)) + ")")
    lines.add("  " + storeStmt(g, ret, "area", "r"))
    lines.add("  cabiSetRetPtr(area)")
  } else {
    lines.add("  val r = " + call)
    lines.add("  " + lowerFlatStmt(g, ret, "r"))
  }
  if d.isAsync {
    lines.add("  cabiAsyncDone(call)")
  }
  lines.add("}")
  if kind == "mem" {
    lines.add("pub func __cabi_post_" + kn + "(): Unit {")
    lines.add("  val ptr = cabiNextI32()")
    lines.add("  " + freeStmt(g, ret, "ptr"))
    lines.add("}")
  }
  Str.joinList("\n", lines)
}

/// Named WIT types reachable from `t`, dependencies first, each once.
func collectDefs(t: in WitTy, defs: in List[WitTy]): Unit {
  match t {
    case WOption(inner) -> collectDefs(inner, defs)
    case WList(elem) -> collectDefs(elem, defs)
    case WMap(k, v) -> {
      collectDefs(k, defs)
      collectDefs(v, defs)
    }
    case WTuple(elems) -> {
      for e in elems {
        collectDefs(e, defs)
      }
    }
    case WResult(ok, err) -> {
      collectDefs(ok, defs)
      collectDefs(err, defs)
    }
    case WRecord(_, fields) -> {
      for f in fields {
        collectDefs(f.ty, defs)
      }
      addDef(t, defs)
    }
    case WVariant(_, cases) -> {
      for c in cases {
        collectDefs(c.payload, defs)
      }
      addDef(t, defs)
    }
    case WEnum(_, _) -> addDef(t, defs)
    case _ -> ()
  }
}

func addDef(t: in WitTy, defs: in List[WitTy]): Unit {
  val key = tyKey(t)
  for d in defs {
    if tyKey(d) == key {
      return
    }
  }
  defs.add(t)
}

/// A name that becomes a WIT identifier: a letter first, then letters, digits and
/// the separators `witName` folds (`.`, `-`, `_`).
func isWitSafeName(s: in String): Bool {
  if s.length == 0 {
    return false
  }
  var i = 0
  while i < s.length {
    val c = Str.charAtOrReplacement(s, i)
    val ok = isUpperCh(c) or isLowerCh(c) or (i > 0 and (isDigitCh(c) or c == '.' or c == '-' or c == '_'))
    if not ok {
      return false
    }
    i = i + 1
  }
  true
}

func sanitizeIdent(s: in String): String {
  var acc = ""
  var i = 0
  while i < s.length {
    val c = Str.charAtOrReplacement(s, i)
    if isUpperCh(c) or isLowerCh(c) or isDigitCh(c) {
      acc = acc + c.toString()
    } else {
      acc = acc + "_"
    }
    i = i + 1
  }
  acc
}

/// The `@wasmImport` module string of `anns`: None when absent, Some("") when
/// the annotation is malformed.
/// `@wasmImport("module", promise)`: the host function returns a Promise the
/// importing code waits for.
func wasmImportHasPromise(anns: in List[Annotation]): Bool {
  match findAnnotation(anns, "wasmImport") {
    case None -> false
    case Some(a) -> {
      for flag in annotationTrailingFlags(a) {
        if flag == "promise" {
          return true
        }
      }
      false
    }
  }
}

func wasmImportModuleOf(anns: in List[Annotation]): Option[String] {
  match findAnnotation(anns, "wasmImport") {
    case None -> None
    case Some(a) -> match annotationLeadingString(a) { case Some(m) -> Some(value = m); case None -> Some(value = "") }
  }
}

func withoutWasmImport(anns: in List[Annotation]): List[Annotation] {
  val r: List[Annotation] = newList()
  for a in anns {
    if not (a.name.segments.count == 1 and a.name.segments[0] == "wasmImport") {
      r.add(a)
    }
  }
  r
}

/// A scalar or `String` host-import type.
func importTy(te: in TypeExpr, tbl: in TypeTable): Result[WitTy, String] {
  resolveValueTy(te, tbl, 0)
}

/// True for the types the scalar-and-string fast path of a host import carries.
func isFastScalar(t: in WitTy): Bool {
  match t {
    case WInt -> true
    case WLong -> true
    case WFloat -> true
    case WDouble -> true
    case WBool -> true
    case WByte -> true
    case _ -> false
  }
}

func isFastParam(t: in WitTy): Bool {
  match t {
    case WString -> true
    case _ -> isFastScalar(t)
  }
}

/// Whether a host import has to go through the memory image: a compound
/// parameter or result, or more than 16 flat core parameters.
func importNeedsImage(params: in List[WitField], ret: in WitTy): Bool {
  var width = 0
  for p in params {
    if not isFastParam(p.ty) {
      return true
    }
    width = width + flatOf(p.ty).count
  }
  val retFast = match ret { case WUnit -> true; case WString -> true; case _ -> isFastScalar(ret) }
  if not retFast {
    return true
  }
  val retSlot = match ret { case WString -> 1; case _ -> 0 }
  width + retSlot > 16
}

/// The WIT interface name a `@wasmImport` module string becomes.  An
/// `npm:<package>` module (docs/35 section 9) is written `npm-<package>`:
/// `@` dropped, every other character that is not a letter or digit (`/`, `.`,
/// `_`, `~`, `-`) a single `-`, so `npm:@aws-sdk/client-s3` is the interface
/// `npm-aws-sdk-client-s3`.  Any other module string is used as written.
func hostModuleName(module: in String): String {
  if not Str.startsWith(module, "npm:") {
    return module
  }
  val pkg = Str.substring(module, 4)
  var acc = "npm"
  var i = 0
  while i < pkg.length {
    val c = Str.charAtOrReplacement(pkg, i)
    if isLowerCh(c) or isUpperCh(c) or isDigitCh(c) {
      acc = acc + "-" + c.toString()
      var j = i + 1
      while j < pkg.length and isAlnumCh(Str.charAtOrReplacement(pkg, j)) {
        acc = acc + Str.charAtOrReplacement(pkg, j).toString()
        j = j + 1
      }
      i = j
    } else {
      i = i + 1
    }
  }
  acc
}

/// The host import an annotated extern declares, or an error.
func hostImportOf(
  d: in ExternFuncDecl, rawModule: in String, isPromise: in Bool, tbl: in TypeTable
): Result[HostImport, String] {
  val module = hostModuleName(rawModule)
  if Str.startsWith(rawModule, "npm:") and module == "npm" {
    return Err(error = "@wasmImport on " + d.name + ": '" + rawModule + "' names no NPM package")
  }
  if not isWitSafeName(module) {
    return Err(
      error = "@wasmImport on " + d.name + ": the module name '" + module +
        "' must start with a letter and use only letters, digits, '.', '-' and '_' (it becomes a WIT interface name)"
    )
  }
  if not isWitSafeName(d.symbol) {
    return Err(
      error = "@wasmImport extern func " + d.name + ": the import name '" + d.symbol +
        "' must start with a letter and use only letters, digits, '.', '-' and '_' (it becomes a WIT function name)"
    )
  }
  val params: List[WitField] = newList()
  for p in d.params {
    match importTy(p.ty, tbl) {
      case Err(e) -> return Err(error = "@wasmImport extern func " + d.name + ", parameter " + p.name + ": " + e)
      case Ok(t) -> params.add(WitField(name = p.name, ty = t))
    }
  }
  val ret = match d.ret {
    case None -> WUnit
    case Some(te) -> match resolveTy(te, tbl, 0) {
      case Err(e) -> return Err(error = "@wasmImport extern func " + d.name + ", result: " + e)
      case Ok(t) -> match t {
        case WUnit -> WUnit
        case _ -> match importTy(te, tbl) {
          case Ok(rt) -> rt
          case Err(e) -> return Err(error = "@wasmImport extern func " + d.name + ", result: " + e)
        }
      }
    }
  }
  Ok(
    value = HostImport(
      module = module,
      source = rawModule,
      name = d.symbol,
      cSym = "lyric_host_" + module.length.toString() + "_" + sanitizeIdent(module) + "_" +
        d.symbol.length.toString() +
        "_" +
        sanitizeIdent(d.symbol),
      params = params,
      ret = ret,
      viaImage = isPromise or importNeedsImage(params, ret),
      isPromise = isPromise
    )
  )
}

// The type of a kind name a library's build record holds (`Lyric.WasmGlue`).
func witTyOfKind(kind: in String): Option[WitTy] {
  match kind {
    case "Int" -> Some(value = WInt)
    case "Long" -> Some(value = WLong)
    case "Bool" -> Some(value = WBool)
    case "Byte" -> Some(value = WByte)
    case "Float" -> Some(value = WFloat)
    case "Double" -> Some(value = WDouble)
    case "String" -> Some(value = WString)
    case "Unit" -> Some(value = WUnit)
    case _ -> None
  }
}

/// The host imports of the published library `library`, as its build record lists them, carried by a package with no
/// exports so the WIT, the interface checks and the C wrappers treat them like the program's own.
pub func libraryImportPkg(library: in String, calls: in List[WasmImport]): Result[ComponentPkg, String] {
  val imports: List[HostImport] = newList()
  for c in calls {
    val isPromise = Str.startsWith(c.ret, "Task:")
    val params: List[WitField] = newList()
    var i = 0
    while i < c.params.count {
      match witTyOfKind(c.params[i]) {
        case Some(t) -> params.add(WitField(name = c.paramNames[i], ty = t))
        case None -> return Err(error = "the prebuilt library '" + library + "' records an unknown type " + c.params[i])
      }
      i = i + 1
    }
    val retKind = if isPromise { Str.substring(c.ret, 5) } else { c.ret }
    val ret = match witTyOfKind(retKind) {
      case Some(t) -> t
      case None -> return Err(error = "the prebuilt library '" + library + "' records an unknown type " + retKind)
    }
    val module = hostModuleName(c.module)
    if not isWitSafeName(module) or not isWitSafeName(c.name) or (Str.startsWith(c.module, "npm:") and module == "npm") {
      return Err(
        error = "the prebuilt library '" + library + "' imports " + c.module + "." + c.name +
          ", which is not a WIT interface and function name"
      )
    }
    imports.add(
      HostImport(
        module = module,
        source = c.module,
        name = c.name,
        cSym = "",
        params = params,
        ret = ret,
        viaImage = false,
        isPromise = isPromise,
        linkSymbol = "wasmimport." + c.module + "." + c.name
      )
    )
  }
  val noExports: List[CExport] = newList()
  val noDefs: List[WitTy] = newList()
  val noNotes: List[String] = newList()
  Ok(value = ComponentPkg(pkg = library, exports = noExports, defs = noDefs, notes = noNotes, imports = imports))
}

/// The Lyric visibility modifier (with a trailing space) of an extern item.
func visPrefix(v: in Option[Visibility]): String {
  match v {
    case Some(VisPub(_)) -> "pub "
    case Some(VisInternal(_)) -> "internal "
    case None -> ""
  }
}

/// How the raw core call of an image import returns: "unit" (nothing), "scalar"
/// (one of the fast-path scalars, returned by the C wrapper) or "area" (a string
/// or compound value the host writes through a return pointer).
func imageRetMode(ret: in WitTy): String {
  match ret {
    case WUnit -> "unit"
    case _ -> if isFastScalar(ret) { "scalar" } else { "area" }
  }
}

/// How an async-lowered import returns: "unit", or "area" for any result, which
/// the host writes through the out-pointer when the subtask returns.
func promiseRetMode(ret: in WitTy): String {
  match ret {
    case WUnit -> "unit"
    case _ -> "area"
  }
}

func imageRawName(h: in HostImport): String {
  "cabiRaw_" + h.cSym
}

/// The Lyric side of an image import: the raw extern bound to the generated C
/// wrapper `cSym(image, area)`, and a function with the extern's own name and
/// signature that stores the arguments into a memory image (the canonical layout
/// of a tuple of the parameters), calls the wrapper, releases what it allocated,
/// and loads the result from the return area.
func emitImageImport(g: in Gen, h: in HostImport, vis: in Option[Visibility], name: in String): String {
  val lines: List[String] = newList()
  val mode = if h.isPromise { promiseRetMode(h.ret) } else { imageRetMode(h.ret) }
  val rawRet = if mode == "scalar" { lyricTy(h.ret) } else { "Unit" }
  // A promise import's raw extern hands back a pending host task (the bridge marks
  // `cSym` so), which the call below awaits in place.
  lines.add("extern func " + imageRawName(h) + "(img: Int, area: Int): " + rawRet + " = \"" + h.cSym + "\"")
  val sig: List[String] = newList()
  for f in h.params {
    sig.add(f.name + ": " + lyricTy(f.ty))
  }
  lines.add(
    visPrefix(vis) + (if h.isPromise { "async " } else { "" }) + "func " + name + "(" + Str.joinList(", ", sig) + "): " +
      lyricTy(h.ret) +
      " {"
  )
  var size = 0
  var align = 1
  for p in h.params {
    size = alignUp(size, alignOf(p.ty)) + sizeOf(p.ty)
    align = largerOf(align, alignOf(p.ty))
  }
  size = alignUp(size, align)
  if h.params.count > 0 {
    lines.add("  val cabiImg = cabiAlloc(" + idStr(largerOf(size, 1)) + ", " + idStr(align) + ")")
    var i = 0
    while i < h.params.count {
      lines.add("  " + storeStmt(g, h.params[i].ty, "cabiImg + " + idStr(fieldOffset(h.params, i)), h.params[i].name))
      i = i + 1
    }
  } else {
    lines.add("  val cabiImg = 0")
  }
  val areaSize = largerOf(sizeOf(h.ret), 8)
  val areaAlign = alignOf(h.ret)
  if mode == "area" {
    lines.add("  val cabiArea = cabiRetArea(" + idStr(areaSize) + ", " + idStr(areaAlign) + ")")
  } else {
    lines.add("  val cabiArea = 0")
  }
  val call = imageRawName(h) + "(cabiImg, cabiArea)"
  if mode == "scalar" {
    lines.add("  val cabiR = " + call)
  } else {
    lines.add("  " + call)
  }
  if h.params.count > 0 {
    var i = 0
    while i < h.params.count {
      if needsFree(h.params[i].ty) {
        lines.add("  " + freeStmt(g, h.params[i].ty, "cabiImg + " + idStr(fieldOffset(h.params, i))))
      }
      i = i + 1
    }
    lines.add("  cabiFree(cabiImg, " + idStr(largerOf(size, 1)) + ", " + idStr(align) + ")")
  }
  if mode == "area" {
    lines.add("  val cabiX = " + loadExpr(g, h.ret, "cabiArea"))
    lines.add("  cabiFree(cabiArea, " + idStr(areaSize) + ", " + idStr(areaAlign) + ")")
    lines.add("  cabiX")
  } else if mode == "scalar" {
    lines.add("  cabiR")
  }
  lines.add("}")
  Str.joinList("\n", lines)
}

func hasAsyncExport(exports: in List[CExport]): Bool {
  for e in exports {
    if e.isAsync {
      return true
    }
  }
  false
}

/// Add the generated shims to `file` and describe its exports.  An export the
/// component ABI cannot carry gets a `W0040` note and is left out.
pub func componentRewriteFile(file: in SourceFile, peers: in List[SourceFile]): ComponentRewrite {
  val pkg = pkgNameOf(file)
  val tbl = tableOf(file, peers)
  val g = newGen()
  val exports: List[CExport] = newList()
  val defs: List[WitTy] = newList()
  val notes: List[String] = newList()
  val bodies: List[String] = newList()
  val imports: List[HostImport] = newList()
  val baseItems: List[Item] = newList()
  for it in file.items {
    match it.kind {
      case IExternFunc(d) -> {
        match wasmImportModuleOf(it.annotations) {
          case None -> baseItems.add(it)
          case Some(m) -> {
            match hostImportOf(d, m, wasmImportHasPromise(it.annotations), tbl) {
              case Err(e) -> {
                val info0 = ComponentPkg(pkg = pkg, exports = exports, defs = defs, notes = notes, imports = imports)
                return ComponentRewrite(file = file, info = info0, error = e)
              }
              case Ok(h) -> {
                imports.add(h)
                if h.viaImage {
                  bodies.add(emitImageImport(g, h, it.visibility, d.name))
                } else {
                  baseItems.add(
                    Item(
                      docComments = it.docComments,
                      annotations = withoutWasmImport(it.annotations),
                      visibility = it.visibility,
                      kind = IExternFunc(
                        decl = ExternFuncDecl(name = d.name, params = d.params, ret = d.ret, symbol = h.cSym, span = d.span)
                      ),
                      span = it.span
                    )
                  )
                }
              }
            }
          }
        }
      }
      case _ -> baseItems.add(it)
    }
    match it.kind {
      case IFunc(d) -> {
        if isPubDecl(d) and d.name != "main" {
          var why = exportBlocker(d, tbl, defs)
          if why.length == 0 {
            for ex in exports {
              if witName(ex.jsName) == witName(d.name) {
                why = "its WIT name " + witName(d.name) + " is already taken by " + ex.jsName
              }
            }
          }
          if why.length > 0 {
            notes.add("warning[W0040]: pub func " + pkg + "." + d.name + " is not exported to the component: " + why)
          } else {
            val params: List[WitField] = newList()
            for p in d.params {
              match resolveValueTy(p.ty, tbl, 0) {
                case Ok(t) -> params.add(WitField(name = p.name, ty = t))
                case Err(_) -> ()
              }
            }
            val ret = match d.ret {
              case None -> WUnit
              case Some(te) -> match resolveTy(te, tbl, 0) { case Ok(t) -> t; case Err(_) -> WUnit }
            }
            val k = exports.count
            if d.isAsync and not hasAsyncExport(exports) {
              bodies.add("extern func cabiAsyncDone(call: Int): Unit = \"lyric_cabi_async_done\"")
            }
            bodies.add(emitExport(g, k, d, params, ret))
            val flat: List[String] = newList()
            var total = 0
            for p in params {
              for kind in flatOf(p.ty) {
                flat.add(kind)
                total = total + 1
              }
            }
            val flatParams: List[String] = newList()
            if total > 16 {
              flatParams.add("i32")
            } else {
              for kind in flat {
                flatParams.add(kind)
              }
            }
            for p in params {
              collectDefs(p.ty, defs)
            }
            collectDefs(ret, defs)
            val rk = retKindOf(ret)
            exports.add(
              CExport(
                pkg = pkg,
                jsName = d.name,
                wasmName = pkg + ".__cabi_ex_" + idStr(k),
                postName = if rk == "mem" { pkg + ".__cabi_post_" + idStr(k) } else { "" },
                params = params,
                ret = ret,
                flat = flatParams,
                retKind = rk,
                isAsync = d.isAsync
              )
            )
          }
        }
      }
      case _ -> ()
    }
  }
  val info = ComponentPkg(pkg = pkg, exports = exports, defs = defs, notes = notes, imports = imports)
  if exports.count == 0 and imports.count == 0 {
    return ComponentRewrite(file = file, info = info, error = "")
  }
  var hasImage = false
  for h in imports {
    if h.viaImage {
      hasImage = true
    }
  }
  if exports.count == 0 and not hasImage {
    val importOnly = file.copy(items = baseItems)
    return ComponentRewrite(file = importOnly, info = info, error = "")
  }
  val text = "package " + pkg + "\nimport Std.Collections\n" + externPreamble() + "\n" + Str.joinList("\n", g.chunks) +
    "\n" +
    Str.joinList("\n", bodies) +
    "\n"
  val pr = parse(text)
  var errs = ""
  for dg in pr.diagnostics {
    if errs.length == 0 {
      errs = dg.message
    }
  }
  if errs.length > 0 {
    return ComponentRewrite(file = file, info = info, error = "the generated shims did not parse: " + errs)
  }
  val items: List[Item] = newList()
  for it in baseItems {
    items.add(it)
  }
  for it in pr.file.items {
    items.add(it)
  }
  val imports: List[ImportDecl] = newList()
  for im in file.imports {
    imports.add(im)
  }
  for im in pr.file.imports {
    var dup = false
    for have in file.imports {
      if Str.joinList(".", have.path.segments) == Str.joinList(".", im.path.segments) and have.asAlias == im.asAlias {
        dup = true
      }
    }
    if not dup {
      imports.add(im)
    }
  }
  val merged = file.copy(imports = imports, items = items)
  ComponentRewrite(file = merged, info = info, error = "")
}

/// Why `d` cannot be a component export, or "".
func exportBlocker(d: in FunctionDecl, tbl: in TypeTable, have: in List[WitTy]): String {
  if hasGenerics(d.generics) {
    return "it is generic"
  }
  val wn = witName(d.name)
  for r in tbl.records {
    if witName(r.name) == wn {
      return "its WIT name collides with the record " + r.name + " (functions and types share one WIT namespace)"
    }
  }
  for u in tbl.unions {
    if witName(u.name) == wn {
      return "its WIT name collides with the union " + u.name + " (functions and types share one WIT namespace)"
    }
  }
  for en in tbl.enums {
    if witName(en.name) == wn {
      return "its WIT name collides with the enum " + en.name + " (functions and types share one WIT namespace)"
    }
  }
  for p in d.params {
    match p.mode {
      case PMIn -> ()
      case _ -> return "parameter '" + p.name + "' is out/inout"
    }
    match resolveValueTy(p.ty, tbl, 0) {
      case Ok(_) -> ()
      case Err(e) -> return "parameter '" + p.name + "': " + e
    }
  }
  val mine: List[WitTy] = newList()
  for p in d.params {
    match resolveValueTy(p.ty, tbl, 0) {
      case Ok(t) -> collectDefs(t, mine)
      case Err(_) -> ()
    }
  }
  match d.ret {
    case None -> ()
    case Some(te) -> match resolveTy(te, tbl, 0) {
      case Ok(t) -> collectDefs(t, mine)
      case Err(e) -> return "its result: " + e
    }
  }
  for t in mine {
    if witName(tyName(t)) == wn {
      return "its WIT name collides with the type " + tyName(t) + " it uses (functions and types share one WIT namespace)"
    }
    for q in have {
      if tyKey(q) != tyKey(t) and witName(tyName(q)) == witName(tyName(t)) {
        return "the types " + qualifiedTyName(q) + " and " + qualifiedTyName(t) + " both become the WIT type " +
          witName(tyName(t)) +
          " (the interface can declare one)"
      }
    }
  }
  ""
}

// ─── WIT ─────────────────────────────────────────────────────────────────────
/// The declared name of a named WIT type, "" for any other.
func tyName(t: in WitTy): String {
  simpleTyName(qualifiedTyName(t))
}

/// The declared name with its package path when it comes from another package.
func qualifiedTyName(t: in WitTy): String {
  match t {
    case WRecord(name, _) -> name
    case WVariant(name, _) -> name
    case WEnum(name, _) -> name
    case _ -> ""
  }
}

/// A type's name without the package path of the project package declaring it.
func simpleTyName(name: in String): String {
  match Str.lastIndexOf(name, ".") {
    case Some(i) -> Str.substring(name, i + 1)
    case None -> name
  }
}

/// Identity of a host function: the literal (module, name) pair, length-prefixed
/// so no two distinct pairs share a key.
func importKey(h: in HostImport): String {
  h.module.length.toString() + ":" + h.module + h.name
}

/// The host imports of `pkgs` with a repeated (module, name) kept once: two
/// externs binding the same host function share one WIT function and one C
/// wrapper.
func uniqueImports(pkgs: in List[ComponentPkg]): List[HostImport] {
  val r: List[HostImport] = newList()
  for p in pkgs {
    for h in p.imports {
      var seen = false
      for q in r {
        if importKey(q) == importKey(h) {
          seen = true
        }
      }
      if not seen {
        r.add(h)
      }
    }
  }
  r
}

// `pkgs` without the packages that only carry a library's imports, which have their own wrappers.
func programImportPkgs(pkgs: in List[ComponentPkg]): List[ComponentPkg] {
  val own: List[ComponentPkg] = newList()
  for p in pkgs {
    var library = false
    for h in p.imports {
      if h.linkSymbol.length > 0 {
        library = true
      }
    }
    if not library {
      own.add(p)
    }
  }
  own
}

func importSignature(h: in HostImport): String {
  val ps: List[String] = newList()
  for f in h.params {
    ps.add(lyricTy(f.ty))
  }
  val kind = if h.isPromise { "promise " } else { "" }
  kind + "(" + Str.joinList(", ", ps) + "): " + lyricTy(h.ret)
}

/// A message when two externs bind the same host function (module and name)
/// with different signatures, or "" when the imports are consistent.
pub func importConflict(pkgs: in List[ComponentPkg]): String {
  val seen: List[HostImport] = newList()
  for p in pkgs {
    for h in p.imports {
      for q in seen {
        if importKey(q) == importKey(h) and importSignature(q) != importSignature(h) {
          return "the host import " + h.module + "." + h.name + " is declared with two signatures: " + importSignature(q) +
            " and " +
            importSignature(h)
        }
      }
      seen.add(h)
    }
  }
  val uniq = uniqueImports(pkgs)
  for m in importModules(pkgs) {
    val seenDefs: List[WitTy] = newList()
    for p in pkgs {
      for h in p.imports {
        if h.module == m {
          val mine: List[WitTy] = newList()
          for f in h.params {
            collectDefs(f.ty, mine)
          }
          collectDefs(h.ret, mine)
          for d in mine {
            for q in seenDefs {
              if tyKey(q) == tyKey(d) and witDef(q) != witDef(d) {
                return "the host imports of " + m + " use two different types named " + tyName(d) + " (the interface can declare one)"
              }
            }
          }
          for d in mine {
            seenDefs.add(d)
          }
        }
      }
    }
  }
  var i = 0
  while i < uniq.count {
    var j = i + 1
    while j < uniq.count {
      val a = uniq[i]
      val b = uniq[j]
      if a.module != b.module and witName(a.module) == witName(b.module) {
        return "the host import modules '" + a.module + "' and '" + b.module + "' both become the WIT interface " +
          witName(a.module) +
          "; rename one"
      }
      if a.module == b.module and a.name != b.name and witName(a.name) == witName(b.name) {
        return "the host imports " + a.module + "." + a.name + " and " + b.module + "." + b.name +
          " both become the WIT function " +
          witName(a.name) +
          "; rename one"
      }
      j = j + 1
    }
    for d in importDefs(pkgs, uniq[i].module) {
      if witName(tyName(d)) == witName(uniq[i].name) {
        return "the host import " + uniq[i].module + "." + uniq[i].name + " has the same WIT name as the type " + tyName(d) +
          " its interface declares (functions and types share one WIT namespace)"
      }
    }
    for p in exportingPkgs(pkgs) {
      if witName(p.pkg) == witName(uniq[i].module) {
        return "the host import module '" + uniq[i].module + "' has the same WIT name as the exported package " + p.pkg +
          "; rename one"
      }
    }
    i = i + 1
  }
  ""
}

/// The distinct `@wasmImport` modules of `pkgs`, in first-seen order.
func importModules(pkgs: in List[ComponentPkg]): List[String] {
  val r: List[String] = newList()
  for p in pkgs {
    for h in p.imports {
      var seen = false
      for q in r {
        if q == h.module {
          seen = true
        }
      }
      if not seen {
        r.add(h.module)
      }
    }
  }
  r
}

/// The named WIT types the imports of `module` use, dependencies first, each once.
func importDefs(pkgs: in List[ComponentPkg], module: in String): List[WitTy] {
  val defs: List[WitTy] = newList()
  for h in uniqueImports(pkgs) {
    if h.module == module {
      for f in h.params {
        collectDefs(f.ty, defs)
      }
      collectDefs(h.ret, defs)
    }
  }
  defs
}

func witRef(t: in WitTy): String {
  match t {
    case WBool -> "bool"
    case WByte -> "u8"
    case WInt -> "s32"
    case WLong -> "s64"
    case WHandle(_) -> "u64"
    case WFloat -> "f32"
    case WDouble -> "f64"
    case WString -> "string"
    case WUnit -> "_"
    case WOption(inner) -> "option<" + witRef(inner) + ">"
    case WList(elem) -> "list<" + witRef(elem) + ">"
    case WMap(k, v) -> witRef(mapAsList(k, v))
    case WTuple(elems) -> {
      val parts: List[String] = newList()
      for e in elems {
        parts.add(witRef(e))
      }
      "tuple<" + Str.joinList(", ", parts) + ">"
    }
    case WResult(ok, err) -> {
      if isUnit(ok) and isUnit(err) {
        "result"
      } else if isUnit(err) {
        "result<" + witRef(ok) + ">"
      } else {
        "result<" + witRef(ok) + ", " + witRef(err) + ">"
      }
    }
    case WRecord(name, _) -> witName(simpleTyName(name))
    case WVariant(name, _) -> witName(simpleTyName(name))
    case WEnum(name, _) -> witName(simpleTyName(name))
  }
}

func witDef(t: in WitTy): String {
  match t {
    case WRecord(name, fields) -> {
      val fs: List[String] = newList()
      for f in fields {
        fs.add("    " + witName(f.name) + ": " + witRef(f.ty))
      }
      "  record " + witName(simpleTyName(name)) + " {\n" + Str.joinList(",\n", fs) + "\n  }"
    }
    case WVariant(name, cases) -> {
      val cs: List[String] = newList()
      for c in cases {
        if isUnit(c.payload) {
          cs.add("    " + witName(c.name))
        } else {
          cs.add("    " + witName(c.name) + "(" + witRef(c.payload) + ")")
        }
      }
      "  variant " + witName(simpleTyName(name)) + " {\n" + Str.joinList(",\n", cs) + "\n  }"
    }
    case WEnum(name, cases) -> {
      val cs: List[String] = newList()
      for c in cases {
        cs.add("    " + witName(c))
      }
      "  enum " + witName(simpleTyName(name)) + " {\n" + Str.joinList(",\n", cs) + "\n  }"
    }
    case _ -> ""
  }
}

func exportingPkgs(pkgs: in List[ComponentPkg]): List[ComponentPkg] {
  val r: List[ComponentPkg] = newList()
  for p in pkgs {
    if p.exports.count > 0 {
      r.add(p)
    }
  }
  r
}

func firstPkgName(pkgs: in List[ComponentPkg]): String {
  val ex = exportingPkgs(pkgs)
  if ex.count > 0 {
    ex[0].pkg
  } else {
    "program"
  }
}

/// `lyric:<package>@<version>`, named for the first exporting Lyric package.
pub func witPackageName(pkgs: in List[ComponentPkg], version: in String): String {
  "lyric:" + witName(firstPkgName(pkgs)) + "@" + version
}

/// The world name: the `[wasm] world` override, else `<package>-world`.
pub func witWorldName(pkgs: in List[ComponentPkg], world: in String): String {
  if world.length > 0 {
    return world
  }
  witName(firstPkgName(pkgs)) + "-world"
}

/// The WIT document for the exporting packages (docs/35 §7.2).
pub func renderWit(pkgs: in List[ComponentPkg], version: in String, world: in String): String {
  val ex = exportingPkgs(pkgs)
  val parts: List[String] = newList()
  parts.add("package " + witPackageName(pkgs, version) + ";\n")
  for m in importModules(pkgs) {
    val ilines: List[String] = newList()
    for d in importDefs(pkgs, m) {
      ilines.add(witDef(d))
    }
    for h in uniqueImports(pkgs) {
      if h.module == m {
        val ps: List[String] = newList()
        for f in h.params {
          ps.add(witName(f.name) + ": " + witRef(f.ty))
        }
        val tail = if isUnit(h.ret) { "" } else { " -> " + witRef(h.ret) }
        val kw = if h.isPromise { ": async func(" } else { ": func(" }
        ilines.add("  " + witName(h.name) + kw + Str.joinList(", ", ps) + ")" + tail + ";")
      }
    }
    parts.add("interface " + witName(m) + " {\n" + Str.joinList("\n", ilines) + "\n}\n")
  }
  for p in ex {
    val lines: List[String] = newList()
    for d in p.defs {
      lines.add(witDef(d))
    }
    for e in p.exports {
      val ps: List[String] = newList()
      for f in e.params {
        ps.add(witName(f.name) + ": " + witRef(f.ty))
      }
      val tail = if isUnit(e.ret) { "" } else { " -> " + witRef(e.ret) }
      val kw = if e.isAsync { ": async func(" } else { ": func(" }
      lines.add("  " + witName(e.jsName) + kw + Str.joinList(", ", ps) + ")" + tail + ";")
    }
    parts.add("interface " + witName(p.pkg) + " {\n" + Str.joinList("\n", lines) + "\n}\n")
  }
  val hasAsync = componentHasAsync(pkgs)
  val exportLines: List[String] = newList()
  if hasAsync {
    exportLines.add("  import " + wasiClocksP3 + "/monotonic-clock@" + wasiClocksP3Version + ";")
  }
  for m in importModules(pkgs) {
    exportLines.add("  import " + witName(m) + ";")
  }
  for p in ex {
    exportLines.add("  export " + witName(p.pkg) + ";")
  }
  parts.add("world " + witWorldName(pkgs, world) + " {\n" + Str.joinList("\n", exportLines) + "\n}\n")
  if hasAsync {
    parts.add(wasiClocksP3Package())
  }
  Str.joinList("\n", parts)
}

/// The WASI 0.3 clock an async component waits on for its timers (D184 item 4).
val wasiClocksP3: String = "wasi:clocks"

val wasiClocksP3Version: String = "0.3.0"

/// The slice of `wasi:clocks@0.3.0` the async wrappers import, nested in the
/// generated WIT file so `wasm-tools component embed` needs no `deps/` folder.
func wasiClocksP3Package(): String {
  "package " + wasiClocksP3 + "@" + wasiClocksP3Version + " {\n" + "  interface types {\n" +
    "    type duration = u64;\n" +
    "  }\n" +
    "  interface monotonic-clock {\n" +
    "    use types.{duration};\n" +
    "    wait-for: async func(how-long: duration);\n" +
    "  }\n" +
    "}\n"
}

// ─── C wrappers ──────────────────────────────────────────────────────────────
func cType(kind: in String): String {
  match kind {
    case "i64" -> "int64_t"
    case "f32" -> "float"
    case "f64" -> "double"
    case _ -> "int32_t"
  }
}

/// The C statement pushing core parameter `a` of `kind` into the slot array.
func pushStmt(kind: in String, a: in String): String {
  match kind {
    case "i64" -> "cabi_push((uint64_t)" + a + ");"
    case "f32" -> "{ uint32_t b; memcpy(&b, &" + a + ", 4); cabi_push(b); }"
    case "f64" -> "{ uint64_t b; memcpy(&b, &" + a + ", 8); cabi_push(b); }"
    case _ -> "cabi_push((uint32_t)" + a + ");"
  }
}

/// The core export name: `lyric:<package>/<interface>@<version>#<func>`.
func coreExportName(pkgs: in List[ComponentPkg], e: in CExport, version: in String): String {
  "lyric:" + witName(firstPkgName(pkgs)) + "/" + witName(e.pkg) + "@" + version + "#" + witName(e.jsName)
}

func cabiRuntime(hasAsync: in Bool): String {
  val l: List[String] = newList()
  l.add("/* Generated by `lyric build --shape component` (docs/35 W4). Do not edit. */")
  l.add("#include <stdint.h>")
  l.add("#include <stdlib.h>")
  l.add("#include <string.h>")
  l.add("")
  l.add("extern void* lyric_wasm_string_new(const uint8_t*, int32_t);")
  l.add("extern int32_t lyric_wasm_string_len(void*);")
  l.add("extern void lyric_wasm_retain(void*);")
  l.add("extern void lyric_wasm_host_finish_i32(void*, int32_t);")
  l.add("extern void lyric_wasm_host_finish_i64(void*, int64_t);")
  l.add("extern void lyric_wasm_host_finish_f32(void*, float);")
  l.add("extern void lyric_wasm_host_finish_f64(void*, double);")
  l.add("extern void lyric_wasm_host_finish_string(void*, void*);")
  l.add("extern const uint8_t* lyric_wasm_string_data(void*);")
  l.add("")
  if hasAsync {
    l.add("extern int64_t lyric_sched_poll(void);")
    l.add("extern int64_t lyric_monotonic_nanos(void);")
    l.add("extern void lyric_wasm_release(void*);")
    l.add("extern void lyric_panic_msg(const char*, const char*, int32_t);")
    l.add("extern void* lyric_host_task_new(void);")
    l.add("extern void lyric_host_task_finish(void*, int64_t, int32_t);")
    l.add("extern void lyric_host_task_fail(void*, void*);")
    l.add("")
  }
  l.add("static uint64_t cabi_slots[64];")
  l.add("static int32_t cabi_n, cabi_cursor;")
  l.add("static uint64_t cabi_ret_bits;")
  l.add("static int32_t cabi_ret_ptr;")
  l.add("static void cabi_reset(void) { cabi_n = 0; cabi_cursor = 0; }")
  l.add("static void cabi_push(uint64_t v) { cabi_slots[cabi_n++] = v; }")
  l.add("#define CABI_ADDR(p) ((void*)(uintptr_t)(uint32_t)(p))")
  l.add("int32_t lyric_cabi_next_i32(void) { return (int32_t)(uint32_t)cabi_slots[cabi_cursor++]; }")
  l.add("int64_t lyric_cabi_next_i64(void) { return (int64_t)cabi_slots[cabi_cursor++]; }")
  l.add(
    "float lyric_cabi_next_f32(void) { uint32_t b = (uint32_t)cabi_slots[cabi_cursor++]; float f; memcpy(&f, &b, 4); return f; }"
  )
  l.add(
    "double lyric_cabi_next_f64(void) { uint64_t b = cabi_slots[cabi_cursor++]; double d; memcpy(&d, &b, 8); return d; }"
  )
  l.add("void lyric_cabi_skip(int32_t n) { cabi_cursor += n; }")
  l.add("static inline uint32_t cabi_bits_f32(float f) { uint32_t b; memcpy(&b, &f, 4); return b; }")
  l.add("static inline uint64_t cabi_bits_f64(double d) { uint64_t b; memcpy(&b, &d, 8); return b; }")
  l.add("int32_t lyric_cabi_load_u8(int32_t p) { return *(uint8_t*)CABI_ADDR(p); }")
  l.add("int32_t lyric_cabi_load_i32(int32_t p) { int32_t v; memcpy(&v, CABI_ADDR(p), 4); return v; }")
  l.add("int64_t lyric_cabi_load_i64(int32_t p) { int64_t v; memcpy(&v, CABI_ADDR(p), 8); return v; }")
  l.add("float lyric_cabi_load_f32(int32_t p) { float v; memcpy(&v, CABI_ADDR(p), 4); return v; }")
  l.add("double lyric_cabi_load_f64(int32_t p) { double v; memcpy(&v, CABI_ADDR(p), 8); return v; }")
  l.add("void lyric_cabi_store_u8(int32_t p, int32_t v) { *(uint8_t*)CABI_ADDR(p) = (uint8_t)v; }")
  l.add("void lyric_cabi_store_i32(int32_t p, int32_t v) { memcpy(CABI_ADDR(p), &v, 4); }")
  l.add("void lyric_cabi_store_i64(int32_t p, int64_t v) { memcpy(CABI_ADDR(p), &v, 8); }")
  l.add("void lyric_cabi_store_f32(int32_t p, float v) { memcpy(CABI_ADDR(p), &v, 4); }")
  l.add("void lyric_cabi_store_f64(int32_t p, double v) { memcpy(CABI_ADDR(p), &v, 8); }")
  l.add("void* lyric_cabi_string_lift(int32_t p, int32_t n) {")
  l.add("  void* s = lyric_wasm_string_new((const uint8_t*)CABI_ADDR(p), n);")
  l.add("  if (n > 0) free(CABI_ADDR(p));")
  l.add("  return s;")
  l.add("}")
  l.add("int32_t lyric_cabi_string_lower(void* s) {")
  l.add("  int32_t n = lyric_wasm_string_len(s);")
  l.add("  if (n == 0) return 1;")
  l.add("  uint8_t* b = (uint8_t*)malloc((size_t)n);")
  l.add("  memcpy(b, lyric_wasm_string_data(s), (size_t)n);")
  l.add("  return (int32_t)(uintptr_t)b;")
  l.add("}")
  l.add("int32_t lyric_cabi_string_byte_len(void* s) { return lyric_wasm_string_len(s); }")
  l.add(
    "int32_t lyric_cabi_alloc(int32_t size, int32_t align) { (void)align; return (int32_t)(uintptr_t)malloc((size_t)size); }"
  )
  l.add(
    "void lyric_cabi_free(int32_t p, int32_t size, int32_t align) { (void)align; if (size > 0 && p != 0) free(CABI_ADDR(p)); }"
  )
  l.add(
    "int32_t lyric_cabi_ret_area(int32_t size, int32_t align) { (void)align; return (int32_t)(uintptr_t)calloc(1, size > 0 ? (size_t)size : 1); }"
  )
  l.add("void lyric_cabi_set_ret_ptr(int32_t p) { cabi_ret_ptr = p; }")
  l.add("void lyric_cabi_set_ret_i32(int32_t v) { cabi_ret_bits = (uint32_t)v; }")
  l.add("void lyric_cabi_set_ret_i64(int64_t v) { cabi_ret_bits = (uint64_t)v; }")
  l.add("void lyric_cabi_set_ret_f32(float v) { uint32_t b; memcpy(&b, &v, 4); cabi_ret_bits = b; }")
  l.add("void lyric_cabi_set_ret_f64(double v) { uint64_t b; memcpy(&b, &v, 8); cabi_ret_bits = b; }")
  if hasAsync {
    l.add(asyncRuntime)
  }
  l.add("")
  l.add("__attribute__((export_name(\"cabi_realloc\")))")
  l.add("void* cabi_realloc(void* old, size_t old_size, size_t align, size_t new_size) {")
  l.add("  if (new_size == 0) return (void*)align;")
  l.add("  if (old && old_size > 0) return realloc(old, new_size);")
  l.add("  return malloc(new_size);")
  l.add("}")
  l.add("")
  Str.joinList("\n", l)
}

func cTypeOfTy(t: in WitTy): String {
  match t {
    case WInt -> "int32_t"
    case WLong -> "int64_t"
    case WFloat -> "float"
    case WDouble -> "double"
    case WString -> "void*"
    case WBool -> "_Bool"
    case WByte -> "uint8_t"
    case _ -> "void"
  }
}

/// The C type the core import itself declares: Bool and Byte travel as `i32`.
func cRawTypeOfTy(t: in WitTy): String {
  match t {
    case WBool -> "int32_t"
    case WByte -> "int32_t"
    case _ -> cTypeOfTy(t)
  }
}

/// The WIT interface id a host import module is imported under:
/// `lyric:<first package>/<module>@<version>`.
func importInterfaceId(pkgs: in List[ComponentPkg], module: in String, version: in String): String {
  "lyric:" + witName(firstPkgName(pkgs)) + "/" + witName(module) + "@" + version
}

/// The `jco transpile --map` arguments that satisfy every host import of `pkgs`
/// with a JavaScript module: an `npm:<package>` import with the package itself,
/// any other with `../<module>.js`, a file the caller writes beside the
/// component (the bindings directory is a sibling of it).  A plain module name
/// was already checked to be a WIT-safe identifier, so it holds no path
/// separator.
pub func jcoMapArgs(pkgs: in List[ComponentPkg], version: in String): List[String] {
  val args: List[String] = newList()
  val seen: Map[String, Bool] = newMap()
  for h in uniqueImports(pkgs) {
    val id = importInterfaceId(pkgs, h.module, version)
    if not seen.containsKey(id) {
      seen.add(id, true)
      val target = if Str.startsWith(h.source, "npm:") { Str.substring(h.source, 4) } else { "../" + h.source + ".js" }
      args.add("--map")
      args.add(id + "=" + target)
    }
  }
  args
}

/// The C type of a core flat slot kind.
func cTypeOfKind(kind: in String): String {
  match kind {
    case "i32" -> "int32_t"
    case "i64" -> "int64_t"
    case "f32" -> "float"
    case _ -> "double"
  }
}

/// `expr`, a flat slot of kind `from`, widened or reinterpreted to the joined
/// slot kind `to` the way the canonical ABI coerces a variant payload.
func coerceSlot(expr: in String, from: in String, to: in String): String {
  if from == to {
    return expr
  }
  if to == "i32" {
    return "(int32_t)cabi_bits_f32(" + expr + ")"
  }
  match from {
    case "i32" -> "(int64_t)(uint32_t)(" + expr + ")"
    case "f32" -> "(int64_t)cabi_bits_f32(" + expr + ")"
    case _ -> "(int64_t)cabi_bits_f64(" + expr + ")"
  }
}

func zeroOfKind(kind: in String): String {
  match kind {
    case "i32" -> "((int32_t)0)"
    case "i64" -> "((int64_t)0)"
    case "f32" -> "0.0f"
    case _ -> "0.0"
  }
}

/// C expressions, one per flat slot of `t`, reading the value of `t` stored in
/// memory at the C expression `p` (an `int32_t` address).  Each expression has
/// the C type of its slot kind.
func slotExprs(t: in WitTy, p: in String): List[String] {
  val r: List[String] = newList()
  match t {
    case WBool -> r.add("(int32_t)lyric_cabi_load_u8(" + p + ")")
    case WByte -> r.add("(int32_t)lyric_cabi_load_u8(" + p + ")")
    case WEnum(_, _) -> r.add("(int32_t)lyric_cabi_load_u8(" + p + ")")
    case WInt -> r.add("lyric_cabi_load_i32(" + p + ")")
    case WLong -> r.add("lyric_cabi_load_i64(" + p + ")")
    case WHandle(_) -> r.add("lyric_cabi_load_i64(" + p + ")")
    case WMap(k, v) -> {
      for e in slotExprs(mapAsList(k, v), p) {
        r.add(e)
      }
    }
    case WFloat -> r.add("lyric_cabi_load_f32(" + p + ")")
    case WDouble -> r.add("lyric_cabi_load_f64(" + p + ")")
    case WUnit -> ()
    case WString -> {
      r.add("lyric_cabi_load_i32(" + p + ")")
      r.add("lyric_cabi_load_i32((" + p + ") + 4)")
    }
    case WList(_) -> {
      r.add("lyric_cabi_load_i32(" + p + ")")
      r.add("lyric_cabi_load_i32((" + p + ") + 4)")
    }
    case WTuple(elems) -> {
      val fields = tupleFields(elems)
      var i = 0
      while i < fields.count {
        for e in slotExprs(fields[i].ty, "(" + p + ") + " + idStr(fieldOffset(fields, i))) {
          r.add(e)
        }
        i = i + 1
      }
    }
    case WRecord(_, fields) -> {
      var i = 0
      while i < fields.count {
        for e in slotExprs(fields[i].ty, "(" + p + ") + " + idStr(fieldOffset(fields, i))) {
          r.add(e)
        }
        i = i + 1
      }
    }
    case _ -> {
      val disc = "lyric_cabi_load_u8(" + p + ")"
      r.add("(int32_t)" + disc)
      val joined = joinedPayloadFlat(t)
      val tys = caseTys(t)
      val payloadAt = "(" + p + ") + " + idStr(payloadOffset(t))
      val perCase: List[List[String]] = newList()
      for ct in tys {
        perCase.add(slotExprs(ct, payloadAt))
      }
      var j = 0
      while j < joined.count {
        var chain = zeroOfKind(joined[j])
        var ci = tys.count - 1
        while ci >= 0 {
          val kinds = flatOf(tys[ci])
          if j < kinds.count {
            chain = "(" + disc + " == " + idStr(ci) + " ? " + coerceSlot(perCase[ci][j], kinds[j], joined[j]) + " : " + chain +
              ")"
          }
          ci = ci - 1
        }
        r.add(chain)
        j = j + 1
      }
    }
  }
  r
}

/// The C wrapper of an image import: `cSym(image, area)` reads the flat core
/// arguments out of the image (or passes the image itself when the parameters
/// spill), calls the core import, and either returns a scalar result or leaves
/// the result in `area`.
func renderImageImportWrapper(pkgs: in List[ComponentPkg], h: in HostImport, i: in Int, version: in String): String {
  if h.isPromise {
    return renderPromiseImportWrapper(pkgs, h, i, version)
  }
  val l: List[String] = newList()
  val id = importInterfaceId(pkgs, h.module, version)
  val rawName = "lyric_rawimport" + idStr(i)
  val rawParams: List[String] = newList()
  val callArgs: List[String] = newList()
  var total = 0
  for p in h.params {
    total = total + flatOf(p.ty).count
  }
  if total > 16 {
    rawParams.add("int32_t")
    callArgs.add("img")
  } else {
    var pi = 0
    while pi < h.params.count {
      val kinds = flatOf(h.params[pi].ty)
      val exprs = slotExprs(h.params[pi].ty, "img + " + idStr(fieldOffset(h.params, pi)))
      var k = 0
      while k < kinds.count {
        rawParams.add(cTypeOfKind(kinds[k]))
        callArgs.add(exprs[k])
        k = k + 1
      }
      pi = pi + 1
    }
  }
  val mode = imageRetMode(h.ret)
  val retKinds = flatOf(h.ret)
  val retInArea = mode == "area" and retKinds.count > 1
  if retInArea {
    rawParams.add("int32_t")
    callArgs.add("area")
  }
  val rawRet = if mode == "unit" or retInArea {
    "void"
  } else if mode == "scalar" {
    cRawTypeOfTy(h.ret)
  } else {
    cTypeOfKind(retKinds[0])
  }
  l.add("__attribute__((import_module(\"" + id + "\"), import_name(\"" + witName(h.name) + "\")))")
  l.add(
    "extern " + rawRet + " " + rawName + "(" +
      (if rawParams.count == 0 { "void" } else { Str.joinList(", ", rawParams) }) +
      ");"
  )
  val call = rawName + "(" + Str.joinList(", ", callArgs) + ")"
  val retC = if mode == "scalar" { cTypeOfTy(h.ret) } else { "void" }
  l.add(retC + " " + h.cSym + "(int32_t img, int32_t area) {")
  if mode == "scalar" {
    l.add(
      "  return " +
        (match h.ret { case WBool -> "(_Bool)(" + call + " != 0)"; case WByte -> "(uint8_t)" + call; case _ -> call }) +
        ";"
    )
  } else if mode == "area" and not retInArea {
    // The one flat slot lands at the start of the area and the Lyric side reads it
    // back at the value's own memory width (a byte for an enum); the two agree on
    // little-endian wasm32, and the area is at least 8 bytes.
    val store = match retKinds[0] {
      case "i32" -> "lyric_cabi_store_i32"
      case "i64" -> "lyric_cabi_store_i64"
      case "f32" -> "lyric_cabi_store_f32"
      case _ -> "lyric_cabi_store_f64"
    }
    l.add("  " + store + "(area, " + call + ");")
  } else {
    l.add("  " + call + ";")
  }
  l.add("}")
  l.add("")
  Str.joinList("\n", l)
}

/// The C wrapper of a promise import (D184 item 5): `cSym(image, area)` makes the
/// async-lowered core call, passing the flat arguments read out of the image (or
/// the image itself past 4 flat values) and `area` as the result's out-pointer,
/// and returns the host task `lyric_cabi_host_call` makes for the subtask.  The
/// image and area stay allocated until the generated Lyric function has awaited
/// that task, so the host may read the arguments and write the result late.
func renderPromiseImportWrapper(pkgs: in List[ComponentPkg], h: in HostImport, i: in Int, version: in String): String {
  val l: List[String] = newList()
  val id = importInterfaceId(pkgs, h.module, version)
  val rawName = "lyric_rawimport" + idStr(i)
  val rawParams: List[String] = newList()
  val callArgs: List[String] = newList()
  var total = 0
  for p in h.params {
    total = total + flatOf(p.ty).count
  }
  if total > 4 {
    rawParams.add("int32_t")
    callArgs.add("img")
  } else {
    var pi = 0
    while pi < h.params.count {
      val kinds = flatOf(h.params[pi].ty)
      val exprs = slotExprs(h.params[pi].ty, "img + " + idStr(fieldOffset(h.params, pi)))
      var k = 0
      while k < kinds.count {
        rawParams.add(cTypeOfKind(kinds[k]))
        callArgs.add(exprs[k])
        k = k + 1
      }
      pi = pi + 1
    }
  }
  if not isUnit(h.ret) {
    rawParams.add("int32_t")
    callArgs.add("area")
  }
  l.add("__attribute__((import_module(\"" + id + "\"), import_name(\"[async-lower]" + witName(h.name) + "\")))")
  l.add(
    "extern uint32_t " + rawName + "(" + (if rawParams.count == 0 { "void" } else { Str.joinList(", ", rawParams) }) +
      ");"
  )
  l.add("void* " + h.cSym + "(int32_t img, int32_t area) {")
  l.add("  (void)img;")
  l.add("  (void)area;")
  l.add("  return lyric_cabi_host_call(" + rawName + "(" + Str.joinList(", ", callArgs) + "));")
  l.add("}")
  l.add("")
  Str.joinList("\n", l)
}

/// The C function a Lyric `@wasmImport` extern calls: it lowers the arguments to
/// the canonical flat form (a string is borrowed as pointer and length), calls the
/// real core import, and lifts the result (a string comes back through a return
/// area the host fills using `cabi_realloc`).
func renderImportWrapper(pkgs: in List[ComponentPkg], h: in HostImport, i: in Int, version: in String): String {
  if h.viaImage {
    return renderImageImportWrapper(pkgs, h, i, version)
  }
  val l: List[String] = newList()
  val id = importInterfaceId(pkgs, h.module, version)
  val rawName = "lyric_rawimport" + idStr(i)
  val rawParams: List[String] = newList()
  val ownParams: List[String] = newList()
  val callArgs: List[String] = newList()
  var pi = 0
  for f in h.params {
    val a = "a" + idStr(pi)
    ownParams.add(cTypeOfTy(f.ty) + " " + a)
    match f.ty {
      case WString -> {
        rawParams.add("int32_t")
        rawParams.add("int32_t")
        callArgs.add("(int32_t)(uintptr_t)lyric_wasm_string_data(" + a + ")")
        callArgs.add("lyric_wasm_string_len(" + a + ")")
      }
      case t -> {
        rawParams.add(cRawTypeOfTy(t))
        callArgs.add(a)
      }
    }
    pi = pi + 1
  }
  val isStr = match h.ret { case WString -> true; case _ -> false }
  if isStr {
    rawParams.add("int32_t")
  }
  val rawRet = if isStr { "void" } else { cRawTypeOfTy(h.ret) }
  l.add("__attribute__((import_module(\"" + id + "\"), import_name(\"" + witName(h.name) + "\")))")
  l.add(
    "extern " + rawRet + " " + rawName + "(" +
      (if rawParams.count == 0 { "void" } else { Str.joinList(", ", rawParams) }) +
      ");"
  )
  val retC = cTypeOfTy(h.ret)
  l.add(retC + " " + h.cSym + "(" + (if ownParams.count == 0 { "void" } else { Str.joinList(", ", ownParams) }) + ") {")
  if isStr {
    callArgs.add("(int32_t)(uintptr_t)ret")
    l.add("  int32_t ret[2] = {0, 0};")
    l.add("  " + rawName + "(" + Str.joinList(", ", callArgs) + ");")
    l.add("  return lyric_cabi_string_lift(ret[0], ret[1]);")
  } else if isUnit(h.ret) {
    l.add("  " + rawName + "(" + Str.joinList(", ", callArgs) + ");")
  } else {
    val call = rawName + "(" + Str.joinList(", ", callArgs) + ")"
    l.add(
      "  return " +
        (match h.ret { case WBool -> "(_Bool)(" + call + " != 0)"; case WByte -> "(uint8_t)" + call; case _ -> call }) +
        ";"
    )
  }
  l.add("}")
  l.add("")
  Str.joinList("\n", l)
}

// The C struct members holding `params` in memory, which lays them out as the canonical ABI does on wasm32, and the
// statements filling them from the wrapper's arguments.
func libraryImageStore(params: in List[WitField], members: in List[String], stores: in List[String]) {
  var i = 0
  while i < params.count {
    val a = "a" + idStr(i)
    val m = "m" + idStr(i)
    match params[i].ty {
      case WString -> {
        members.add("int32_t " + m + "p; int32_t " + m + "n;")
        stores.add("  img->" + m + "p = (int32_t)(uintptr_t)lyric_wasm_string_data(" + a + ");")
        stores.add("  img->" + m + "n = lyric_wasm_string_len(" + a + ");")
      }
      case WBool -> {
        members.add("uint8_t " + m + ";")
        stores.add("  img->" + m + " = " + a + " ? 1 : 0;")
      }
      case t -> {
        members.add(cTypeOfTy(t) + " " + m + ";")
        stores.add("  img->" + m + " = " + a + ";")
      }
    }
    i = i + 1
  }
}

// The flat core parameter types and argument expressions of `params`, from the wrapper's own arguments.
func libraryFlatArgs(params: in List[WitField], rawParams: in List[String], callArgs: in List[String]) {
  var i = 0
  while i < params.count {
    val a = "a" + idStr(i)
    match params[i].ty {
      case WString -> {
        rawParams.add("int32_t")
        rawParams.add("int32_t")
        callArgs.add("(int32_t)(uintptr_t)lyric_wasm_string_data(" + a + ")")
        callArgs.add("lyric_wasm_string_len(" + a + ")")
      }
      case t -> {
        rawParams.add(cRawTypeOfTy(t))
        callArgs.add(a)
      }
    }
    i = i + 1
  }
}

// The wrapper of a library's host import: it defines `h.linkSymbol`, the symbol the library's archive calls, with the
// Lyric ABI of the extern, and lowers to the core import itself.  A promise import hands back a host task, finished with
// the result the subtask writes; the task's strings and area stay alive until then.
func renderLibraryImport(pkgs: in List[ComponentPkg], h: in HostImport, i: in Int, version: in String): String {
  val l: List[String] = newList()
  val id = importInterfaceId(pkgs, h.module, version)
  val rawName = "lyric_rawlib" + idStr(i)
  val name = "lyric_libimport" + idStr(i)
  val ownParams: List[String] = newList()
  var pi = 0
  for f in h.params {
    ownParams.add(cTypeOfTy(f.ty) + " a" + idStr(pi))
    pi = pi + 1
  }
  val ownList = if ownParams.count == 0 { "void" } else { Str.joinList(", ", ownParams) }
  var width = 0
  for p in h.params {
    width = width + flatOf(p.ty).count
  }
  val viaMemory = width > (if h.isPromise { 4 } else { 16 })
  val rawParams: List[String] = newList()
  val callArgs: List[String] = newList()
  val members: List[String] = newList()
  val stores: List[String] = newList()
  if viaMemory {
    libraryImageStore(h.params, members, stores)
    rawParams.add("int32_t")
    callArgs.add("(int32_t)(uintptr_t)img")
    l.add("struct " + name + "_image { " + Str.joinList(" ", members) + " };")
  } else {
    libraryFlatArgs(h.params, rawParams, callArgs)
  }
  val isStr = match h.ret { case WString -> true; case _ -> false }
  if h.isPromise {
    if not isUnit(h.ret) {
      rawParams.add("int32_t")
      callArgs.add("(int32_t)(uintptr_t)ctx->area")
    }
    // The arguments' strings are kept until the host is done with them, and the result is written into `area`.
    val held: List[String] = newList()
    var k = 0
    while k < h.params.count {
      if (match h.params[k].ty { case WString -> true; case _ -> false }) {
        held.add("a" + idStr(k))
      }
      k = k + 1
    }
    l.add("struct " + name + "_ctx {")
    l.add("  int64_t area[2];")
    if viaMemory {
      l.add("  struct " + name + "_image img;")
    }
    var s = 0
    for _ in held {
      l.add("  void* s" + idStr(s) + ";")
      s = s + 1
    }
    l.add("};")
    l.add("static void " + name + "_done(void* task, void* c, int ok) {")
    l.add("  struct " + name + "_ctx* ctx = (struct " + name + "_ctx*)c;")
    l.add("  if (ok) {")
    l.add(
      "    " +
        (
          match h.ret {
            case WUnit -> "lyric_host_task_finish(task, 0, 0);"
            case WString -> "const int32_t* r = (const int32_t*)ctx->area; lyric_wasm_host_finish_string(task, lyric_cabi_string_lift(r[0], r[1]));"
            case WLong -> "lyric_wasm_host_finish_i64(task, *(const int64_t*)ctx->area);"
            case WFloat -> "lyric_wasm_host_finish_f32(task, *(const float*)ctx->area);"
            case WDouble -> "lyric_wasm_host_finish_f64(task, *(const double*)ctx->area);"
            case WInt -> "lyric_wasm_host_finish_i32(task, *(const int32_t*)ctx->area);"
            case _ -> "lyric_wasm_host_finish_i32(task, *(const uint8_t*)ctx->area);"
          }
        )
    )
    l.add("  }")
    var r = 0
    for _ in held {
      l.add("  lyric_wasm_release(ctx->s" + idStr(r) + ");")
      r = r + 1
    }
    l.add("  free(ctx);")
    l.add("}")
    l.add("__attribute__((import_module(\"" + id + "\"), import_name(\"[async-lower]" + witName(h.name) + "\")))")
    l.add(
      "extern uint32_t " + rawName + "(" + (if rawParams.count == 0 { "void" } else { Str.joinList(", ", rawParams) }) +
        ");"
    )
    l.add("void* " + name + "(" + ownList + ") __asm__(\"" + h.linkSymbol + "\");")
    l.add("void* " + name + "(" + ownList + ") {")
    l.add("  struct " + name + "_ctx* ctx = (struct " + name + "_ctx*)calloc(1, sizeof *ctx);")
    l.add("  if (!ctx) lyric_panic_msg(\"out of memory in a host import\", \"component\", 0);")
    var h2 = 0
    for a in held {
      l.add("  lyric_wasm_retain(" + a + "); ctx->s" + idStr(h2) + " = " + a + ";")
      h2 = h2 + 1
    }
    if viaMemory {
      l.add("  struct " + name + "_image* img = &ctx->img;")
      for st in stores {
        l.add(st)
      }
    }
    l.add(
      "  return lyric_cabi_host_call_then(" + rawName + "(" + Str.joinList(", ", callArgs) + "), " + name + "_done, ctx);"
    )
    l.add("}")
    l.add("")
    return Str.joinList("\n", l)
  }
  if isStr {
    rawParams.add("int32_t")
    callArgs.add("(int32_t)(uintptr_t)ret")
  }
  val rawRet = if isStr { "void" } else { cRawTypeOfTy(h.ret) }
  l.add("__attribute__((import_module(\"" + id + "\"), import_name(\"" + witName(h.name) + "\")))")
  l.add(
    "extern " + rawRet + " " + rawName + "(" +
      (if rawParams.count == 0 { "void" } else { Str.joinList(", ", rawParams) }) +
      ");"
  )
  val retC = cTypeOfTy(h.ret)
  l.add(retC + " " + name + "(" + ownList + ") __asm__(\"" + h.linkSymbol + "\");")
  l.add(retC + " " + name + "(" + ownList + ") {")
  if viaMemory {
    l.add("  struct " + name + "_image image;")
    l.add("  struct " + name + "_image* img = &image;")
    for st in stores {
      l.add(st)
    }
  }
  val call = rawName + "(" + Str.joinList(", ", callArgs) + ")"
  if isStr {
    l.add("  int32_t ret[2] = {0, 0};")
    l.add("  " + call + ";")
    l.add("  return lyric_cabi_string_lift(ret[0], ret[1]);")
  } else if isUnit(h.ret) {
    l.add("  " + call + ";")
  } else {
    l.add(
      "  return " +
        (match h.ret { case WBool -> "(_Bool)(" + call + " != 0)"; case WByte -> "(uint8_t)" + call; case _ -> call }) +
        ";"
    )
  }
  l.add("}")
  l.add("")
  Str.joinList("\n", l)
}

/// The C half of the async ABI (D184), written once into `<stem>.cabi.c` when a
/// component has an `async func` export or a `promise` host import.
///
/// * A call of an async export is a heap record in `cabi_calls`, found from its
///   callbacks through `context.get` slot 0 (its index plus one).  Each
///   callback turn runs the scheduler and returns `EXIT` once the call's task
///   is done (after `task.return`), else `WAIT` on the call's waitable set.
/// * Outstanding subtasks (the one WASI 0.3 `wait-for` timer and the
///   async-lowered host imports) live in the set of one live call, the home
///   call; when it exits they move to another live call's set, or out of any
///   set until the next call starts.
/// * Every call parks a pending read on a private unit future in its own set.
///   When a call's task completes outside that call's own turn (in another
///   call's turn, or inside a synchronous export), `lyric_cabi_async_done`
///   writes the future, so the call wakes and returns its result.
val asyncRuntime: String = r#"#define CABI_EXIT 0
#define CABI_WAIT 2
#define CABI_EVENT_SUBTASK 1
#define CABI_EVENT_FUTURE_READ 4
#define CABI_SUBTASK_RETURNED 2
#define CABI_STATE_MASK 0xf
#define CABI_BLOCKED 0xffffffffu

__attribute__((import_module("$root"), import_name("[waitable-set-new]")))
extern uint32_t cabi_ws_new(void);
__attribute__((import_module("$root"), import_name("[waitable-join]")))
extern void cabi_ws_join(uint32_t waitable, uint32_t set);
__attribute__((import_module("$root"), import_name("[waitable-set-drop]")))
extern void cabi_ws_drop(uint32_t set);
__attribute__((import_module("$root"), import_name("[subtask-cancel]")))
extern uint32_t cabi_subtask_cancel(uint32_t subtask);
__attribute__((import_module("$root"), import_name("[subtask-drop]")))
extern void cabi_subtask_drop(uint32_t subtask);
__attribute__((import_module("$root"), import_name("[context-get-0]")))
extern uint32_t cabi_context_get(void);
__attribute__((import_module("$root"), import_name("[context-set-0]")))
extern void cabi_context_set(uint32_t value);
__attribute__((import_module("$root"), import_name("[future-new-unit]")))
extern uint64_t cabi_future_new(void);
__attribute__((import_module("$root"), import_name("[async-lower][future-read-unit]")))
extern uint32_t cabi_future_read(uint32_t readable, uint32_t ptr);
__attribute__((import_module("$root"), import_name("[async-lower][future-write-unit]")))
extern uint32_t cabi_future_write(uint32_t writable, uint32_t ptr);
__attribute__((import_module("$root"), import_name("[future-cancel-read-unit]")))
extern uint32_t cabi_future_cancel_read(uint32_t readable);
__attribute__((import_module("$root"), import_name("[future-drop-readable-unit]")))
extern void cabi_future_drop_readable(uint32_t readable);
__attribute__((import_module("$root"), import_name("[future-drop-writable-unit]")))
extern void cabi_future_drop_writable(uint32_t writable);
__attribute__((import_module("wasi:clocks/monotonic-clock@0.3.0"), import_name("[async-lower]wait-for")))
extern uint32_t cabi_wait_for(uint64_t nanos);

static inline float cabi_f32_of_bits(uint32_t b) { float f; memcpy(&f, &b, 4); return f; }
static inline double cabi_f64_of_bits(uint64_t b) { double d; memcpy(&d, &b, 8); return d; }

typedef struct cabi_call {
  int32_t index;
  void* task;
  uint64_t ret_bits;
  int32_t ret_ptr;
  int32_t done;
  int32_t woken;     /* its wake-up future has been written */
  int32_t wake_seen; /* the wake-up read's event has been delivered */
  uint32_t set;
  uint32_t wake_r;   /* readable end, with a pending read, in `set` */
  uint32_t wake_w;
} cabi_call;

static cabi_call** cabi_calls;
static int32_t cabi_calls_cap;
static int32_t cabi_home = -1;       /* the call whose set holds the outstanding subtasks */
static uint32_t cabi_timer;          /* the outstanding wait-for subtask, 0 when none */
static int64_t cabi_timer_deadline;  /* when it fires, on lyric_monotonic_nanos' clock */

/* Outstanding async-lowered host imports: each subtask and the host task the
   importing Lyric code awaits (D184 item 5). */
typedef struct cabi_pending {
  uint32_t subtask;
  void* task;
  /* A library import's completion: finishes the task from the result area, or fails it (ok == 0), and frees ctx. */
  void (*done)(void* task, void* ctx, int ok);
  void* ctx;
} cabi_pending;
static cabi_pending* cabi_pend;
static int32_t cabi_pend_n, cabi_pend_cap;

static void cabi_oom(void) { lyric_panic_msg("out of memory in the component's async glue", "component", 0); }

/* Move every outstanding subtask into `set` (0 takes them out of any set). */
static void cabi_join_outstanding(uint32_t set) {
  if (cabi_timer != 0) cabi_ws_join(cabi_timer, set);
  for (int32_t i = 0; i < cabi_pend_n; i++) cabi_ws_join(cabi_pend[i].subtask, set);
}

static uint32_t cabi_home_set(void) { return cabi_home >= 0 ? cabi_calls[cabi_home]->set : 0; }

/* Start a call: a record, a waitable set holding a pending read of a private
   wake-up future, and the context slot; the first live call becomes home. */
static cabi_call* cabi_call_begin(void) {
  int32_t i = 0;
  while (i < cabi_calls_cap && cabi_calls[i] != 0) i++;
  if (i == cabi_calls_cap) {
    int32_t cap = cabi_calls_cap == 0 ? 4 : cabi_calls_cap * 2;
    cabi_call** grown = (cabi_call**)realloc(cabi_calls, (size_t)cap * sizeof *grown);
    if (!grown) cabi_oom();
    for (int32_t k = cabi_calls_cap; k < cap; k++) grown[k] = 0;
    cabi_calls = grown;
    cabi_calls_cap = cap;
  }
  cabi_call* c = (cabi_call*)calloc(1, sizeof *c);
  if (!c) cabi_oom();
  c->index = i;
  cabi_calls[i] = c;
  c->set = cabi_ws_new();
  uint64_t ends = cabi_future_new();
  c->wake_r = (uint32_t)ends;
  c->wake_w = (uint32_t)(ends >> 32);
  if (cabi_future_read(c->wake_r, 0) != CABI_BLOCKED) {
    lyric_panic_msg("a fresh wake-up future was already written (component glue bug)", "component", 0);
  }
  cabi_ws_join(c->wake_r, c->set);
  if (cabi_home < 0) {
    cabi_home = i;
    cabi_join_outstanding(c->set);
  }
  cabi_context_set((uint32_t)i + 1);
  return c;
}

static int32_t cabi_call_index(cabi_call* c) { return c->index; }

static cabi_call* cabi_call_current(void) {
  uint32_t i = cabi_context_get();
  if (i == 0 || (int32_t)i > cabi_calls_cap || cabi_calls[i - 1] == 0) {
    lyric_panic_msg("async export callback without a call (component glue bug)", "component", 0);
  }
  return cabi_calls[i - 1];
}

/* Finish a call: retire its wake-up future, hand the outstanding subtasks to
   another live call when it was home, release its set, task and record. */
static void cabi_call_end(cabi_call* c) {
  /* A writable future end may only be dropped once written, and a read end
     stays mid-copy until its event is delivered: write the future if nothing
     did, then take the completed read through cancel-read, which returns the
     pending completion. */
  cabi_ws_join(c->wake_r, 0);
  if (!c->woken) {
    cabi_future_write(c->wake_w, 0);
    c->woken = 1;
  }
  if (!c->wake_seen) cabi_future_cancel_read(c->wake_r);
  cabi_future_drop_readable(c->wake_r);
  cabi_future_drop_writable(c->wake_w);
  if (cabi_home == c->index) {
    cabi_home = -1;
    for (int32_t j = 0; j < cabi_calls_cap; j++) {
      if (j != c->index && cabi_calls[j] != 0) {
        cabi_home = j;
        break;
      }
    }
    /* With no live call left the subtasks join no set.  No event is lost: a
       waitable keeps its pending event until it is delivered, and the next
       call's cabi_call_begin joins them to its own set. */
    cabi_join_outstanding(cabi_home_set());
  }
  cabi_ws_drop(c->set);
  lyric_wasm_release(c->task);
  cabi_calls[c->index] = 0;
  free(c);
  cabi_context_set(0);
}

/* An async shim's task completed: keep the lowered result for its own call,
   and wake that call when this is not its own turn. */
void lyric_cabi_async_done(int32_t call) {
  if (call < 0 || call >= cabi_calls_cap || cabi_calls[call] == 0) {
    lyric_panic_msg("an async export's task finished after its call ended (component glue bug)", "component", 0);
  }
  cabi_call* c = cabi_calls[call];
  c->ret_bits = cabi_ret_bits;
  c->ret_ptr = cabi_ret_ptr;
  c->done = 1;
  if (cabi_context_get() != (uint32_t)call + 1 && !c->woken) {
    cabi_future_write(c->wake_w, 0);
    c->woken = 1;
  }
}

/* Replace the outstanding timer with one that fires `ns` from now. */
static void cabi_timer_start(int64_t ns, int64_t deadline) {
  if (cabi_timer != 0) {
    cabi_ws_join(cabi_timer, 0);
    cabi_subtask_cancel(cabi_timer);
    cabi_subtask_drop(cabi_timer);
    cabi_timer = 0;
  }
  uint32_t st = cabi_wait_for((uint64_t)ns);
  if ((st & CABI_STATE_MASK) == CABI_SUBTASK_RETURNED) return;
  cabi_timer = st >> 4;
  cabi_timer_deadline = deadline;
  cabi_ws_join(cabi_timer, cabi_home_set());
}

/* The core call of a promise import returned `status`: a host task the
   importing code awaits, already finished when the import returned at once,
   else finished from the subtask's RETURNED event.  The result is in the
   out-pointer area the generated Lyric function reads after the await. */
void* lyric_cabi_host_call_then(uint32_t status, void (*done)(void*, void*, int), void* ctx) {
  void* t = lyric_host_task_new();
  if ((status & CABI_STATE_MASK) == CABI_SUBTASK_RETURNED) {
    if (done) done(t, ctx, 1);
    else lyric_host_task_finish(t, 0, 0);
    return t;
  }
  if (cabi_pend_n == cabi_pend_cap) {
    int32_t cap = cabi_pend_cap == 0 ? 8 : cabi_pend_cap * 2;
    cabi_pending* grown = (cabi_pending*)realloc(cabi_pend, (size_t)cap * sizeof *grown);
    if (!grown) cabi_oom();
    cabi_pend = grown;
    cabi_pend_cap = cap;
  }
  cabi_pend[cabi_pend_n].subtask = status >> 4;
  cabi_pend[cabi_pend_n].task = t;
  cabi_pend[cabi_pend_n].done = done;
  cabi_pend[cabi_pend_n].ctx = ctx;
  cabi_pend_n++;
  uint32_t home = cabi_home_set();
  if (home != 0) cabi_ws_join(status >> 4, home);
  return t;
}

void* lyric_cabi_host_call(uint32_t status) { return lyric_cabi_host_call_then(status, 0, 0); }

static void cabi_on_event(cabi_call* c, uint32_t event, uint32_t handle, uint32_t code) {
  if (event == CABI_EVENT_FUTURE_READ && handle == c->wake_r) {
    c->wake_seen = 1;
    return;
  }
  /* NONE and TASK_CANCELLED (D184 item 9) just run a turn. */
  if (event != CABI_EVENT_SUBTASK) return;
  if (handle == cabi_timer) {
    if (code == CABI_SUBTASK_RETURNED) {
      cabi_subtask_drop(handle);
      cabi_timer = 0;
    }
    return;
  }
  for (int32_t i = 0; i < cabi_pend_n; i++) {
    if (cabi_pend[i].subtask != handle) continue;
    if (code == CABI_SUBTASK_RETURNED) {
      if (cabi_pend[i].done) cabi_pend[i].done(cabi_pend[i].task, cabi_pend[i].ctx, 1);
      else lyric_host_task_finish(cabi_pend[i].task, 0, 0);
    } else if (code > CABI_SUBTASK_RETURNED) {
      /* The cancelled states follow only a subtask.cancel, which the glue
         never issues for an import; fail the task rather than strand it. */
      static const char msg[] = "host import was cancelled before it returned";
      if (cabi_pend[i].done) cabi_pend[i].done(cabi_pend[i].task, cabi_pend[i].ctx, 0);
      lyric_host_task_fail(cabi_pend[i].task, lyric_wasm_string_new((const uint8_t*)msg, (int32_t)(sizeof msg - 1)));
    } else {
      return; /* STARTED: the arguments were read; the result is still to come */
    }
    cabi_subtask_drop(handle);
    cabi_pend[i] = cabi_pend[cabi_pend_n - 1];
    cabi_pend_n--;
    return;
  }
}

/* One callback turn: run every ready task and arm the timer for the earliest
   sleeper, then either report the call done (EXIT) or park it on its waitable
   set (WAIT).  A call that is done still leaves the scheduler armed: the other
   calls' sleepers may have no timer but the one that just fired. */
static int32_t cabi_turn(cabi_call* c) {
  for (;;) {
    int64_t ns = lyric_sched_poll();
    if (ns == 0) continue;
    if (ns == -1) {
      if (c->done) return CABI_EXIT;
      lyric_panic_msg("an async export's task can never complete: no task is ready, asleep or waiting on the host", "component", 0);
    }
    if (ns > 0) {
      int64_t deadline = lyric_monotonic_nanos() + ns;
      if (cabi_timer == 0 || deadline < cabi_timer_deadline) {
        cabi_timer_start(ns, deadline);
        if (cabi_timer == 0) continue;
      }
    }
    if (c->done) return CABI_EXIT;
    return CABI_WAIT | (int32_t)(c->set << 4);
  }
}
"#

/// Whether the component uses the async ABI: an `async func` export or a
/// `promise` host import.  Either brings in the async runtime of `<stem>.cabi.c`
/// and the WASI 0.3 clock import its scheduler turns wait on.
pub func componentHasAsync(pkgs: in List[ComponentPkg]): Bool {
  for p in pkgs {
    for e in p.exports {
      if e.isAsync {
        return true
      }
    }
    for h in p.imports {
      if h.isPromise {
        return true
      }
    }
  }
  false
}

/// The core wrappers of one `async func` export (D184): `[async-lift]` starts the
/// call and runs its first scheduler turn, `[callback][async-lift]` runs one turn
/// per event, and the turn that sees the task done passes the snapshotted result
/// to `[task-return]` as flat values (a pointer past 16), then frees what the
/// result allocated.
func renderAsyncExport(pkgs: in List[ComponentPkg], e: in CExport, n: in Int, version: in String): String {
  val buf: List[String] = newList()
  val ns = idStr(n)
  val sh = "lyric_shim" + ns
  val full = coreExportName(pkgs, e, version)
  val ifaceId = "lyric:" + witName(firstPkgName(pkgs)) + "/" + witName(e.pkg) + "@" + version
  buf.add("extern void* " + sh + "(int32_t) __asm__(\"" + e.wasmName + "\");")
  val kinds = flatOf(e.ret)
  val retParams: List[String] = newList()
  val retArgs: List[String] = newList()
  if e.retKind == "mem" {
    if kinds.count > 16 {
      retParams.add("int32_t")
      retArgs.add("area")
    } else {
      for k in kinds {
        retParams.add(cType(k))
      }
      for x in slotExprs(e.ret, "area") {
        retArgs.add(x)
      }
    }
  } else if e.retKind != "none" {
    retParams.add(cType(e.retKind))
    retArgs.add(
      match e.retKind {
        case "i64" -> "(int64_t)c->ret_bits"
        case "f32" -> "cabi_f32_of_bits((uint32_t)c->ret_bits)"
        case "f64" -> "cabi_f64_of_bits(c->ret_bits)"
        case _ -> "(int32_t)(uint32_t)c->ret_bits"
      }
    )
  }
  buf.add(
    "__attribute__((import_module(\"[export]" + ifaceId + "\"), import_name(\"[task-return]" + witName(e.jsName) +
      "\")))"
  )
  buf.add(
    "extern void lyric_taskret" + ns + "(" + (if retParams.count == 0 { "void" } else { Str.joinList(", ", retParams) }) +
      ");"
  )
  if e.postName.length > 0 {
    buf.add("extern void lyric_postshim" + ns + "(void) __asm__(\"" + e.postName + "\");")
  }
  buf.add("static int32_t lyric_step" + ns + "(cabi_call* c) {")
  buf.add("  int32_t code = cabi_turn(c);")
  buf.add("  if (code != CABI_EXIT) return code;")
  if e.retKind == "mem" {
    buf.add("  int32_t area = c->ret_ptr;")
    buf.add("  lyric_taskret" + ns + "(" + Str.joinList(", ", retArgs) + ");")
    buf.add("  cabi_reset();")
    buf.add("  cabi_push((uint32_t)area);")
    buf.add("  lyric_postshim" + ns + "();")
    buf.add("  free(CABI_ADDR(area));")
  } else {
    buf.add("  lyric_taskret" + ns + "(" + Str.joinList(", ", retArgs) + ");")
  }
  buf.add("  cabi_call_end(c);")
  buf.add("  return CABI_EXIT;")
  buf.add("}")
  val ps: List[String] = newList()
  var i = 0
  while i < e.flat.count {
    ps.add(cType(e.flat[i]) + " a" + idStr(i))
    i = i + 1
  }
  buf.add("__attribute__((export_name(\"[async-lift]" + full + "\")))")
  buf.add("int32_t lyric_wrap" + ns + "(" + (if ps.count == 0 { "void" } else { Str.joinList(", ", ps) }) + ") {")
  buf.add("  cabi_call* c = cabi_call_begin();")
  buf.add("  cabi_reset();")
  i = 0
  while i < e.flat.count {
    buf.add("  " + pushStmt(e.flat[i], "a" + idStr(i)))
    i = i + 1
  }
  buf.add("  c->task = " + sh + "(cabi_call_index(c));")
  buf.add("  return lyric_step" + ns + "(c);")
  buf.add("}")
  buf.add("__attribute__((export_name(\"[callback][async-lift]" + full + "\")))")
  buf.add("int32_t lyric_callback" + ns + "(int32_t event, int32_t handle, int32_t code) {")
  buf.add("  cabi_call* c = cabi_call_current();")
  buf.add("  cabi_on_event(c, (uint32_t)event, (uint32_t)handle, (uint32_t)code);")
  buf.add("  return lyric_step" + ns + "(c);")
  buf.add("}")
  buf.add("")
  Str.joinList("\n", buf)
}

/// The C file for the exporting packages (see the module header).
pub func renderCabi(pkgs: in List[ComponentPkg], version: in String): String {
  val buf: List[String] = newList()
  buf.add(cabiRuntime(componentHasAsync(pkgs)))
  var hi = 0
  for h in uniqueImports(programImportPkgs(pkgs)) {
    buf.add(renderImportWrapper(pkgs, h, hi, version))
    hi = hi + 1
  }
  val defined: Map[String, Bool] = newMap()
  var li = 0
  for p in pkgs {
    for h in p.imports {
      if h.linkSymbol.length > 0 and not defined.containsKey(h.linkSymbol) {
        defined[h.linkSymbol] = true
        buf.add(renderLibraryImport(pkgs, h, li, version))
        li = li + 1
      }
    }
  }
  var n = 0
  for p in exportingPkgs(pkgs) {
    for e in p.exports {
      if e.isAsync {
        buf.add(renderAsyncExport(pkgs, e, n, version))
        n = n + 1
        continue
      }
      val sh = "lyric_shim" + idStr(n)
      buf.add("extern void " + sh + "(void) __asm__(\"" + e.wasmName + "\");")
      val exportName = coreExportName(pkgs, e, version)
      val ps: List[String] = newList()
      var i = 0
      while i < e.flat.count {
        ps.add(cType(e.flat[i]) + " a" + idStr(i))
        i = i + 1
      }
      val retC = match e.retKind { case "none" -> "void"; case "mem" -> "int32_t"; case k -> cType(k) }
      buf.add("__attribute__((export_name(\"" + exportName + "\")))")
      buf.add(retC + " lyric_wrap" + idStr(n) + "(" + (if ps.count == 0 { "void" } else { Str.joinList(", ", ps) }) + ") {")
      buf.add("  cabi_reset();")
      i = 0
      while i < e.flat.count {
        buf.add("  " + pushStmt(e.flat[i], "a" + idStr(i)))
        i = i + 1
      }
      buf.add("  " + sh + "();")
      match e.retKind {
        case "none" -> ()
        case "mem" -> buf.add("  return cabi_ret_ptr;")
        case "i64" -> buf.add("  return (int64_t)cabi_ret_bits;")
        case "f32" -> buf.add("  { uint32_t b = (uint32_t)cabi_ret_bits; float f; memcpy(&f, &b, 4); return f; }")
        case "f64" -> buf.add("  { double d; memcpy(&d, &cabi_ret_bits, 8); return d; }")
        case _ -> buf.add("  return (int32_t)(uint32_t)cabi_ret_bits;")
      }
      buf.add("}")
      if e.postName.length > 0 {
        buf.add("extern void lyric_postshim" + idStr(n) + "(void) __asm__(\"" + e.postName + "\");")
        buf.add("__attribute__((export_name(\"cabi_post_" + exportName + "\")))")
        buf.add("void lyric_post" + idStr(n) + "(int32_t p) {")
        buf.add("  cabi_reset();")
        buf.add("  cabi_push((uint32_t)p);")
        buf.add("  lyric_postshim" + idStr(n) + "();")
        buf.add("  free(CABI_ADDR(p));")
        buf.add("}")
      }
      buf.add("")
      n = n + 1
    }
  }
  Str.joinList("\n", buf) + "\n"
}
