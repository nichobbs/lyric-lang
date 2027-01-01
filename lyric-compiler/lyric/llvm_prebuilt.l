//! llvm_prebuilt.l - the build record of a prebuilt native library (docs/76 §2, §4).
//!
//! Each prebuilt package ships `<Pkg>.native.toml` beside its archive and interface.  The consumer reads it before
//! anything else: it names the runtime and code generator ABIs the objects were compiled for, the standard-library
//! packages and C libraries they need, and a hash of every declaration of a dependency the library references, so a
//! dependency that changed afterwards is a build error rather than silent memory corruption.
package Lyric.LlvmPrebuilt

import Std.Core
import Std.Collections
import Std.String as Str
import Std.Parse as Parse
import Std.File as File
import Std.Path as Path
import Lyric.Lexer
import Lyric.Parser
import Lyric.IfaceItems as IfaceItems
import Lyric.Symbols
import Lyric.Tir as Tir
import Lyric.Iface

/// The `format` of the records this compiler writes and reads.
pub val nativeRecordFormat: Int = 1

/// An opaque type of the library whose destructor calls the C function `symbol` (`@nativeDtor`).
pub record NativeDtorEntry {
  typeName: String
  symbol: String
}

/// A declaration of a dependency the library was compiled against: the key of the top-level declaration and the hash of
/// what a binary built against it relies on.
pub record NativeDeclRef {
  key: String
  hash: String
}

/// A host import the library declares with `@wasmImport` (docs/35 §4): the name it is imported under, the kind of
/// each parameter and of the result as `Lyric.WasmGlue` names them (a `promise` import's result is `Task:<kind>`), and
/// its module.  Only a wasm32 library has any.
pub record NativeWasmImport {
  name: String
  ret: String
  paramNames: List[String]
  params: List[String]
  module: String
}

pub record NativeDependency {
  pkg: String
  /// The dependency's version when the library was compiled; "" when it declares none.
  version: String = ""
  decls: List[NativeDeclRef]
}

pub record NativeBuildRecord {
  pkg: String
  /// The library's version; "" for a package that declares none, the standard library included.
  version: String = ""
  rtAbi: Int
  nativeAbi: Int
  /// The SHA-256 of the `.lyri` and of the archive written with this record: a file taken from another build of the
  /// library is refused, since its layouts and vtable slots need not match the code.
  interfaceHash: String
  archiveHash: String
  /// The SHA-256 of the ThinLTO bitcode twin of the archive; only the standard library's records have one.
  ltoArchiveHash: String = ""
  /// The LLVM major that wrote the library's ThinLTO bitcode (0 when the archive holds objects only).
  llvmMajor: Int
  compiler: String
  /// The packages the library's own source imports: the names its interface's declarations are written in scope of.
  imports: List[String]
  /// Every standard-library package compiled into the library's build: the program defines them all.
  stdPackages: List[String]
  /// The standard-library symbols the archive refers to and does not define: the program roots them.
  stdSymbols: List[String]
  /// The C libraries the archive's externs name (`@library`, D158).
  linkLibs: List[String]
  /// The symbols the archive defines only as panicking stubs, each `symbol|reason`: a function of the standard
  /// library native cannot lower, or one that reaches such a function (docs/76 §7).
  unavailable: List[String] = newList()
  /// The host imports the package declares, for the glue a `--shape module` consumer generates.
  wasmImports: List[NativeWasmImport] = newList()
  /// A standard-library package whose interface cannot describe one of its generics (a `forall` contract, say): a
  /// program that imports it compiles the standard library from source.
  sourceOnly: Bool = false
  dtors: List[NativeDtorEntry]
  depends: List[NativeDependency]
}

// ── Writing and reading the record ───────────────────────────────────────────
func quoted(s: in String): String {
  "\"" + Str.replace(Str.replace(s, "\\", "\\\\"), "\"", "\\\"") + "\""
}

func quotedList(xs: in List[String]): String {
  var text = "["
  var i = 0
  while i < xs.count {
    if i > 0 {
      text = text + ", "
    }
    text = text + quoted(xs[i])
    i = i + 1
  }
  text + "]"
}

pub func renderNativeRecord(r: in NativeBuildRecord): String {
  var text = "format = " + toString(nativeRecordFormat) + "\n" + "package = " + quoted(r.pkg) + "\n" +
    (if r.version.length > 0 { "version = " + quoted(r.version) + "\n" } else { "" }) +
    "rt_abi = " +
    toString(r.rtAbi) +
    "\n" +
    "native_abi = " +
    toString(r.nativeAbi) +
    "\n" +
    "interface_sha256 = " +
    quoted(r.interfaceHash) +
    "\n" +
    "archive_sha256 = " +
    quoted(r.archiveHash) +
    "\n" +
    (if r.sourceOnly { "source_only = true\n" } else { "" }) +
    (if r.ltoArchiveHash.length > 0 { "lto_archive_sha256 = " + quoted(r.ltoArchiveHash) + "\n" } else { "" }) +
    "llvm_major = " +
    toString(r.llvmMajor) +
    "\n" +
    "compiler = " +
    quoted(r.compiler) +
    "\n" +
    "imports = " +
    quotedList(r.imports) +
    "\n" +
    "std_packages = " +
    quotedList(r.stdPackages) +
    "\n" +
    "std_symbols = " +
    quotedList(r.stdSymbols) +
    "\n" +
    "link_libs = " +
    quotedList(r.linkLibs) +
    "\n"
  if r.unavailable.count > 0 {
    text = text + "unavailable = " + quotedList(r.unavailable) + "\n"
  }
  if r.wasmImports.count > 0 {
    val entries: List[String] = newList()
    for w in r.wasmImports {
      entries.add(wasmImportEntry(w))
    }
    text = text + "wasm_imports = " + quotedList(entries) + "\n"
  }
  for d in r.dtors {
    text = text + "\n[[native_dtor]]\ntype = " + quoted(d.typeName) + "\nsymbol = " + quoted(d.symbol) + "\n"
  }
  for dep in r.depends {
    val entries: List[String] = newList()
    for d in dep.decls {
      entries.add(d.key + "=" + d.hash)
    }
    text = text + "\n[[depends]]\npackage = " + quoted(dep.pkg) + "\n" +
      (if dep.version.length > 0 { "version = " + quoted(dep.version) + "\n" } else { "" }) +
      "declarations = " +
      quotedList(entries) +
      "\n"
  }
  text
}

// `name|result|param:kind,...|module`.  Names are Lyric identifiers and kinds `Lyric.WasmGlue` kind names (`Task:` before
// a promise result), so none holds `|`, `,` or a further `:` between parameters; the module comes last since it may hold
// any character but a quote or backslash.
func wasmImportEntry(w: in NativeWasmImport): String {
  var params = ""
  var i = 0
  while i < w.params.count {
    params = params + (if i > 0 { "," } else { "" }) + w.paramNames[i] + ":" + w.params[i]
    i = i + 1
  }
  w.name + "|" + w.ret + "|" + params + "|" + w.module
}

func parseWasmImportEntry(entry: in String): Option[NativeWasmImport] {
  val parts = Str.split(entry, "|")
  if parts.length < 4 {
    return None
  }
  var module = parts[3]
  var k = 4
  while k < parts.length {
    module = module + "|" + parts[k]
    k = k + 1
  }
  val paramNames: List[String] = newList()
  val params: List[String] = newList()
  if parts[2].length > 0 {
    for p in Str.split(parts[2], ",") {
      val pair = Str.split(p, ":")
      if pair.length != 2 {
        return None
      }
      paramNames.add(pair[0])
      params.add(pair[1])
    }
  }
  if parts[0].length == 0 or parts[1].length == 0 or module.length == 0 {
    return None
  }
  Some(
    value = NativeWasmImport(name = parts[0], ret = parts[1], paramNames = paramNames, params = params, module = module)
  )
}

/// The quoted strings of `text` from `start`, which must be `[` ... `]`.
func parseList(text: in String): Option[List[String]] {
  val t = Str.trim(text)
  if not Str.startsWith(t, "[") or not Str.endsWith(t, "]") {
    return None
  }
  val inner = Str.substring(t, 1, t.length - 2)
  val items: List[String] = newList()
  var i = 0
  while i < inner.length {
    val ch = Str.substring(inner, i, 1)
    if ch == " " or ch == "," {
      i = i + 1
    } else if ch == "\"" {
      var j = i + 1
      var acc = ""
      var closed = false
      while j < inner.length and not closed {
        val c = Str.substring(inner, j, 1)
        if c == "\\" and j + 1 < inner.length {
          acc = acc + Str.substring(inner, j + 1, 1)
          j = j + 2
        } else if c == "\"" {
          closed = true
          j = j + 1
        } else {
          acc = acc + c
          j = j + 1
        }
      }
      if not closed {
        return None
      }
      items.add(acc)
      i = j
    } else {
      return None
    }
  }
  Some(value = items)
}

func parseString(text: in String): Option[String] {
  match parseList("[" + text + "]") {
    case Some(items) -> if items.count == 1 { Some(value = items[0]) } else { None }
    case None -> None
  }
}

func parseKeyValueLine(line: in String): Option[(String, String)] {
  match Str.indexOf(line, "=") {
    case Some(eq) -> Some(value = (Str.trim(Str.substring(line, 0, eq)), Str.trim(Str.substring(line, eq + 1))))
    case None -> None
  }
}

/// The record `text` holds, or why it is not one this compiler reads.
pub func parseNativeRecord(text: in String): Result[NativeBuildRecord, String] {
  var pkg = ""
  var rtAbi = -1
  var nativeAbi = -1
  var llvmMajor = 0
  var interfaceHash = ""
  var archiveHash = ""
  var ltoArchiveHash = ""
  var sourceOnly = false
  var format = -1
  var compiler = ""
  var stdPackages: List[String] = newList()
  var linkLibs: List[String] = newList()
  var stdSymbols: List[String] = newList()
  var unavailable: List[String] = newList()
  val wasmImports: List[NativeWasmImport] = newList()
  var imports: List[String] = newList()
  val dtors: List[NativeDtorEntry] = newList()
  val depends: List[NativeDependency] = newList()
  var table = ""
  var depPkg = ""
  var depVersion = ""
  var version = ""
  var dtorType = ""
  val lines = Str.split(text, "\n")
  var n = 0
  while n < lines.length {
    val line = Str.trim(lines[n])
    n = n + 1
    if line.length == 0 or Str.startsWith(line, "#") {
      continue
    }
    if Str.startsWith(line, "[[") {
      table = line
      depVersion = ""
      if table != "[[native_dtor]]" and table != "[[depends]]" {
        return Err(error = "unknown table " + line)
      }
      continue
    }
    val (key, value) = match parseKeyValueLine(line) {
      case Some(kv) -> kv
      case None -> return Err(error = "malformed line " + toString(n))
    }
    val bad = "malformed value of '" + key + "' on line " + toString(n)
    if table == "[[depends]]" {
      if key == "package" {
        depPkg = match parseString(value) { case Some(s) -> s; case None -> return Err(error = bad) }
      } else if key == "version" {
        depVersion = match parseString(value) { case Some(s) -> s; case None -> return Err(error = bad) }
      } else if key == "declarations" {
        val entries = match parseList(value) { case Some(l) -> l; case None -> return Err(error = bad) }
        val decls: List[NativeDeclRef] = newList()
        for e in entries {
          match Str.lastIndexOf(e, "=") {
            case Some(at) -> decls.add(NativeDeclRef(key = Str.substring(e, 0, at), hash = Str.substring(e, at + 1)))
            case None -> return Err(error = bad)
          }
        }
        depends.add(NativeDependency(pkg = depPkg, version = depVersion, decls = decls))
      } else {
        return Err(error = "unknown key '" + key + "' in [[depends]]")
      }
    } else if table == "[[native_dtor]]" {
      if key == "type" {
        dtorType = match parseString(value) { case Some(s) -> s; case None -> return Err(error = bad) }
      } else if key == "symbol" {
        val sym = match parseString(value) { case Some(s) -> s; case None -> return Err(error = bad) }
        dtors.add(NativeDtorEntry(typeName = dtorType, symbol = sym))
      } else {
        return Err(error = "unknown key '" + key + "' in [[native_dtor]]")
      }
    } else if key == "format" {
      format = match Parse.parseOptInt(value) { case Some(v) -> v; case None -> return Err(error = bad) }
    } else if key == "package" {
      pkg = match parseString(value) { case Some(s) -> s; case None -> return Err(error = bad) }
    } else if key == "version" {
      version = match parseString(value) { case Some(s) -> s; case None -> return Err(error = bad) }
    } else if key == "rt_abi" {
      rtAbi = match Parse.parseOptInt(value) { case Some(v) -> v; case None -> return Err(error = bad) }
    } else if key == "native_abi" {
      nativeAbi = match Parse.parseOptInt(value) { case Some(v) -> v; case None -> return Err(error = bad) }
    } else if key == "interface_sha256" {
      interfaceHash = match parseString(value) { case Some(s) -> s; case None -> return Err(error = bad) }
    } else if key == "archive_sha256" {
      archiveHash = match parseString(value) { case Some(s) -> s; case None -> return Err(error = bad) }
    } else if key == "source_only" {
      sourceOnly = value == "true"
    } else if key == "lto_archive_sha256" {
      ltoArchiveHash = match parseString(value) { case Some(s) -> s; case None -> return Err(error = bad) }
    } else if key == "llvm_major" {
      llvmMajor = match Parse.parseOptInt(value) { case Some(v) -> v; case None -> return Err(error = bad) }
    } else if key == "compiler" {
      compiler = match parseString(value) { case Some(s) -> s; case None -> return Err(error = bad) }
    } else if key == "std_packages" {
      stdPackages = match parseList(value) { case Some(l) -> l; case None -> return Err(error = bad) }
    } else if key == "imports" {
      imports = match parseList(value) { case Some(l) -> l; case None -> return Err(error = bad) }
    } else if key == "std_symbols" {
      stdSymbols = match parseList(value) { case Some(l) -> l; case None -> return Err(error = bad) }
    } else if key == "unavailable" {
      unavailable = match parseList(value) { case Some(l) -> l; case None -> return Err(error = bad) }
    } else if key == "wasm_imports" {
      val entries = match parseList(value) { case Some(l) -> l; case None -> return Err(error = bad) }
      for e in entries {
        match parseWasmImportEntry(e) {
          case Some(w) -> wasmImports.add(w)
          case None -> return Err(error = bad)
        }
      }
    } else if key == "link_libs" {
      linkLibs = match parseList(value) { case Some(l) -> l; case None -> return Err(error = bad) }
    } else {
      return Err(error = "unknown key '" + key + "'")
    }
  }
  if format != nativeRecordFormat {
    return Err(error = "build record format " + toString(format) + " is not " + toString(nativeRecordFormat))
  }
  if pkg.length == 0 or rtAbi < 0 or nativeAbi < 0 {
    return Err(error = "the build record lacks package, rt_abi or native_abi")
  }
  Ok(
    value = NativeBuildRecord(
      pkg = pkg,
      version = version,
      rtAbi = rtAbi,
      nativeAbi = nativeAbi,
      llvmMajor = llvmMajor,
      interfaceHash = interfaceHash,
      archiveHash = archiveHash,
      ltoArchiveHash = ltoArchiveHash,
      sourceOnly = sourceOnly,
      compiler = compiler,
      imports = imports,
      stdPackages = stdPackages,
      stdSymbols = stdSymbols,
      linkLibs = linkLibs,
      unavailable = unavailable,
      wasmImports = wasmImports,
      dtors = dtors,
      depends = depends
    )
  )
}

// ── Declaration hashes (docs/76 §4.3) ────────────────────────────────────────
/// The group a declaration or a reference belongs to: `Pkg::name` of its top-level declaration, the name being the
/// declaration's first DefPath segment (a function's segment carries its parameter types).
pub func declGroupKey(key: in String): String {
  match Str.indexOf(key, "::") {
    case Some(at) -> {
      val rest = Str.substring(key, at + 2)
      match Str.indexOf(rest, "::") {
        case Some(next) -> Str.substring(key, 0, at + 2 + next)
        case None -> key
      }
    }
    case None -> key
  }
}

/// The package of a DefPath key, or "" when it has none.
pub func declPackage(key: in String): String {
  match Str.indexOf(key, "::") {
    case Some(at) -> Str.substring(key, 0, at)
    case None -> ""
  }
}

/// What a binary compiled against `d` relies on: its signature or layout.  Bodies, proofs, contracts, default values
/// and source positions are left text; `rank` is the declaration's place among its group, which orders fields, cases
/// and vtable slots.
func abiView(d: in IfDecl, rank: in Int): IfDecl {
  val detail = match d.detail {
    case IfDFunc(tps, params, ret, isAsync, isAxiom, isPure, isGenerator) -> {
      val ps: List[IfParam] = newList()
      for p in params {
        ps.add(p.copy(dflt = None, dfltEntries = newList(), hasDefault = false))
      }
      IfDFunc(tps, ps, ret, isAsync, isAxiom, isPure, isGenerator)
    }
    case IfDRecord(tps, fields) -> {
      val fs: List[IfField] = newList()
      for f in fields {
        fs.add(f.copy(dflt = None, dfltEntries = newList(), hasDefault = false))
      }
      IfDRecord(tps, fs)
    }
    case IfDCase(fields) -> {
      val fs: List[IfField] = newList()
      for f in fields {
        fs.add(f.copy(dflt = None, dfltEntries = newList(), hasDefault = false))
      }
      IfDCase(fs)
    }
    case other -> other
  }
  d.copy(
    detail = detail,
    proof = IfPNone,
    contracts = None,
    body = None,
    invariants = None,
    attrs = d.attrs.copy(position = rank)
  )
}

/// The hash of each top-level declaration group of `i` (decoded with `it`), by group key.
pub func declHashes(i: in Iface, it: in DefPathInterner): Map[String, String] {
  val groups: Map[String, List[IfDecl]] = newMap()
  val order: List[String] = newList()
  for d in i.decls {
    val key = declGroupKey(defPathKey(d.path))
    match mapGet(groups, key) {
      case Some(l) -> l.add(d)
      case None -> {
        val l: List[IfDecl] = newList()
        l.add(d)
        groups.add(key, l)
        order.add(key)
      }
    }
  }
  val result: Map[String, String] = newMap()
  for key in order {
    match mapGet(groups, key) {
      case Some(decls) -> {
        val view: List[IfDecl] = newList()
        for d in decls {
          var rank = 0
          for other in decls {
            if other.attrs.position < d.attrs.position {
              rank = rank + 1
            }
          }
          view.add(abiView(d, rank))
        }
        val header = IfHeader(
          formatVersion = ifaceSurfaceVersion,
          pkg = i.header.pkg,
          builtAgainst = newList(),
          verification = IfRuntimeChecked,
          consumerAnnotations = newList(),
          targets = newList()
        )
        match encodeIface(Iface(header = header, decls = view, reexports = newList(), linkage = newList()), it) {
          case Ok(bytes) -> result.add(key, ifaceHash(bytes))
          case Err(why) -> result.add(key, "unhashable: " + why)
        }
      }
      case None -> ()
    }
  }
  result
}

/// The DefPath keys of the named types `ty` mentions, added to `into`.
func namedKeys(ty: in Tir.Ty, it: in DefPathInterner, into: in List[String]): Unit {
  match ty {
    case Tir.TPrim(_) -> ()
    case Tir.TTuple(elems) -> {
      for e in elems {
        namedKeys(e, it, into)
      }
    }
    case Tir.TNullable(inner) -> namedKeys(inner, it, into)
    case Tir.TFunc(params, ret, _) -> {
      for p in params {
        namedKeys(p.ty, it, into)
      }
      namedKeys(ret, it, into)
    }
    case Tir.TArray(_, element) -> namedKeys(element, it, into)
    case Tir.TSlice(element) -> namedKeys(element, it, into)
    case Tir.TNamed(sym, args) -> {
      match defPathKeyOf(it, sym) {
        case Some(k) -> into.add(k)
        case None -> ()
      }
      for a in args {
        namedKeys(a, it, into)
      }
    }
    case Tir.TParam(_, _) -> ()
    case Tir.TRefined(underlying, _, _, _, _, _) -> namedKeys(underlying, it, into)
    case Tir.TLen(_) -> ()
    case Tir.TNever -> ()
    case Tir.TException -> ()
    case Tir.TExtern(host) -> {
      for a in host.args {
        namedKeys(a, it, into)
      }
    }
  }
}

/// The DefPath keys of the types the declarations of `group` in `i` name in their signatures and layouts.
func mentionedKeys(i: in Iface, it: in DefPathInterner, group: in String): List[String] {
  val found: List[String] = newList()
  for d in i.decls {
    if declGroupKey(defPathKey(d.path)) != group {
      continue
    }
    match d.detail {
      case IfDFunc(_, params, ret, _, _, _, _) -> {
        for p in params {
          namedKeys(p.ty, it, found)
        }
        namedKeys(ret, it, found)
      }
      case IfDRecord(_, fields) -> {
        for f in fields {
          namedKeys(f.ty, it, found)
        }
      }
      case IfDCase(fields) -> {
        for f in fields {
          namedKeys(f.ty, it, found)
        }
      }
      case IfDAlias(_, underlying) -> namedKeys(underlying, it, found)
      case IfDValue(ty, _, _) -> namedKeys(ty, it, found)
      case IfDImpl(_, iface, target) -> {
        namedKeys(iface, it, found)
        namedKeys(target, it, found)
      }
      case IfDNone -> ()
      case IfDType(_) -> ()
      case IfDExtern(_, _) -> ()
      case IfDTemplate(_, _, _, _, _) -> ()
    }
  }
  found
}

/// A dependency's decoded interface and the interner it was decoded with.
pub record NativeDepIface {
  iface: Iface
  interner: DefPathInterner
  hashes: Map[String, String]
  /// The dependency's version, "" when unknown.
  version: String = ""
}

pub func nativeDepIface(bytes: in slice[Byte]): Result[NativeDepIface, String] {
  val it = newDefPathInterner()
  match decodeIface(bytes, it) {
    case Ok(i) -> Ok(value = NativeDepIface(iface = i, interner = it, hashes = declHashes(i, it)))
    case Err(why) -> Err(error = why)
  }
}

/// The dependencies of a library that references the declarations `referenced` (DefPath keys) of the packages `deps`,
/// closed over the types those declarations name.  A reference to a declaration no dependency records is ignored.
pub func referencedDependencies(
  referenced: in List[String], deps: in Map[String, NativeDepIface]
): List[NativeDependency] {
  val seen: Map[String, Bool] = newMap()
  val work: List[String] = newList()
  for r in referenced {
    work.add(r)
  }
  val byPkg: Map[String, List[NativeDeclRef]] = newMap()
  val pkgs: List[String] = newList()
  var i = 0
  while i < work.count {
    val group = declGroupKey(work[i])
    i = i + 1
    if seen.containsKey(group) {
      continue
    }
    seen.add(group, true)
    val pkg = declPackage(group)
    match mapGet(deps, pkg) {
      case Some(dep) -> match mapGet(dep.hashes, group) {
        case Some(hash) -> {
          match mapGet(byPkg, pkg) {
            case Some(l) -> l.add(NativeDeclRef(key = group, hash = hash))
            case None -> {
              val l: List[NativeDeclRef] = newList()
              l.add(NativeDeclRef(key = group, hash = hash))
              byPkg.add(pkg, l)
              pkgs.add(pkg)
            }
          }
          for k in mentionedKeys(dep.iface, dep.interner, group) {
            work.add(k)
          }
        }
        case None -> ()
      }
      case None -> ()
    }
  }
  val result: List[NativeDependency] = newList()
  for pkg in pkgs {
    match mapGet(byPkg, pkg) {
      case Some(l) -> {
        val version = match mapGet(deps, pkg) { case Some(dep) -> dep.version; case None -> "" }
        result.add(NativeDependency(pkg = pkg, version = version, decls = l))
      }
      case None -> ()
    }
  }
  result
}

// ── The checks a consumer makes (docs/76 §4.2, §4.3) ─────────────────────────
/// The upstream LLVM major of the clang that printed `output` for `--version`, 0 when it does not say (D1586).
/// Apple numbers its clang itself, so its versions are mapped to the LLVM they are built on.
pub func llvmMajorOfClangVersion(output: in String): Int {
  val marker = "clang version "
  val rest = match Str.indexOf(output, marker) {
    case Some(at) -> Str.substring(output, at + marker.length, output.length - at - marker.length)
    case None -> return 0
  }
  val version = Str.split(Str.split(Str.trim(rest), "\n")[0], " ")[0]
  val parts = Str.split(version, ".")
  val major = versionPart(parts, 0)
  if not Str.contains(output, "Apple clang version ") {
    return major
  }
  val minor = versionPart(parts, 1)
  val patch = versionPart(parts, 2)
  match major {
    case 12 -> if minor == 0 and patch == 0 { 10 } else { 11 }
    case 13 -> if minor == 0 { 12 } else { 13 }
    case 14 -> if minor == 0 and patch < 3 { 14 } else { 15 }
    case 15 -> 16
    case 16 -> 17
    case 17 -> 19
    // From 21 on (Xcode 26.4) Apple's major is LLVM's.
    case _ -> major
  }
}

/// `parts[i]` as a number, 0 when there is none.
func versionPart(parts: in slice[String], i: in Int): Int {
  if i >= parts.length {
    return 0
  }
  match Parse.parseOptInt(parts[i]) {
    case Some(n) -> n
    case None -> 0
  }
}

/// Why `--lto` cannot read the bitcode of `library`, written by LLVM `written`, with LLVM `local` (B0078): LLVM reads
/// bitcode of older releases only (docs/76 §2.2).  `None` also when either version is unknown.
pub func ltoVersionProblem(library: in String, written: in Int, local: in Int): Option[String] {
  if written > 0 and local > 0 and written > local {
    return Some(
      value = "error[B0078]: the bitcode of '" + library + "' was written by LLVM " + toString(written) +
        ", newer than this clang (LLVM " +
        toString(local) +
        "); build without --lto or update LLVM"
    )
  }
  None
}

/// `B0067` for each ABI integer of `r` that differs from this compiler's.
pub func abiMismatchErrors(r: in NativeBuildRecord, rtAbi: in Int, nativeAbi: in Int): List[String] {
  val errors: List[String] = newList()
  if r.rtAbi != rtAbi {
    errors.add(
      "error[B0067]: the prebuilt library '" + r.pkg + "' was compiled for runtime ABI " + toString(r.rtAbi) +
        " and this compiler's lyric-rt has ABI " +
        toString(rtAbi) +
        "; rebuild it with this compiler, or use a compiler with ABI " +
        toString(r.rtAbi)
    )
  }
  if r.nativeAbi != nativeAbi {
    errors.add(
      "error[B0067]: the prebuilt library '" + r.pkg + "' was compiled for code generator ABI " + toString(r.nativeAbi) +
        " and this compiler generates ABI " +
        toString(nativeAbi) +
        "; rebuild it with this compiler, or use a compiler with ABI " +
        toString(r.nativeAbi)
    )
  }
  errors
}

/// `B0068` for each declaration `r`'s library was compiled against that its dependency (in `deps`) now lacks or has
/// changed, and for each dependency `deps` does not hold.  A dependency in `fromSource` is not held: it is checked by
/// `sourceDriftErrors` once its interface has been built.
pub func dependencyDriftErrors(
  r: in NativeBuildRecord,
  deps: in Map[String, NativeDepIface],
  fromSource: in Map[String, Bool] = newMap(),
): List[String] {
  val errors: List[String] = newList()
  for d in r.depends {
    if fromSource.containsKey(d.pkg) {
      continue
    }
    match mapGet(deps, d.pkg) {
      case Some(dep) -> {
        for e in declarationDriftErrors(r.pkg, d, dep) {
          errors.add(e)
        }
      }
      case None -> errors.add(
        "error[B0068]: the prebuilt library '" + r.pkg + "' depends on " + atVersion(d.pkg, d.version) +
          ", which this build does not have"
      )
    }
  }
  errors
}

/// `B0068` for each declaration of `pkg` that `r`'s library was compiled against and that `dep`, the interface of the
/// copy built from source, now lacks or has changed.
pub func sourceDriftErrors(r: in NativeBuildRecord, pkg: in String, dep: in NativeDepIface): List[String] {
  val errors: List[String] = newList()
  for d in r.depends {
    if d.pkg == pkg {
      for e in declarationDriftErrors(r.pkg, d, dep) {
        errors.add(e)
      }
    }
  }
  errors
}

func declarationDriftErrors(library: in String, d: in NativeDependency, dep: in NativeDepIface): List[String] {
  val errors: List[String] = newList()
  for declared in d.decls {
    match mapGet(dep.hashes, declared.key) {
      case Some(h) -> if h != declared.hash { errors.add(driftError(library, d, dep, declared.key, "has changed")) }
      case None -> errors.add(driftError(library, d, dep, declared.key, "is no longer declared"))
    }
  }
  errors
}

func atVersion(pkg: in String, version: in String): String {
  if version.length > 0 {
    "'" + pkg + "' " + version
  } else {
    "'" + pkg + "'"
  }
}

func driftError(
  library: in String, d: in NativeDependency, dep: in NativeDepIface, key: in String, what: in String
): String {
  val here = if dep.version.length > 0 { " (this build has " + atVersion(d.pkg, dep.version) + ")" } else { "" }
  "error[B0068]: the prebuilt library '" + library + "' was compiled against '" + key + "' of " +
    atVersion(d.pkg, d.version) +
    ", which " +
    what +
    here +
    "; rebuild '" +
    library +
    "' against the restored '" +
    d.pkg +
    "', or restore the version it was built against"
}

// ── Loading a prebuilt library ───────────────────────────────────────────────
/// A dependency package consumed prebuilt: `<dir>/<Pkg>.native.toml`, `<Pkg>.lyri` and `lib<Pkg>.a`.
pub record PrebuiltPackage {
  name: String
  archive: String
  bytes: slice[Byte]
  buildRecord: NativeBuildRecord
  dep: NativeDepIface
}

func loadError(name: in String, why: in String): String {
  "error[B0069]: the prebuilt library '" + name + "' cannot be used: " + why
}

/// The prebuilt package `name` of the directory `dir`, or the `B0069` explaining why it is incomplete.
pub func loadPrebuiltPackage(dir: in String, name: in String): Result[PrebuiltPackage, String] {
  val tomlPath = Path.join(dir, name + ".native.toml")
  val archive = Path.join(dir, "lib" + name + ".a")
  val ifacePath = Path.join(dir, name + ".lyri")
  val text = match File.readText(tomlPath) {
    case Ok(t) -> t
    case Err(_) -> return Err(error = loadError(name, "there is no build record " + tomlPath))
  }
  val buildRecord = match parseNativeRecord(text) {
    case Ok(r) -> r
    case Err(why) -> return Err(error = loadError(name, tomlPath + ": " + why))
  }
  if buildRecord.pkg != name {
    return Err(error = loadError(name, tomlPath + " is the record of '" + buildRecord.pkg + "'"))
  }
  if not File.fileExists(archive) {
    return Err(error = loadError(name, "there is no archive " + archive))
  }
  val bytes = match File.readBytes(ifacePath) {
    case Ok(b) -> b
    case Err(_) -> return Err(error = loadError(name, "there is no interface " + ifacePath))
  }
  if ifaceHash(bytes) != buildRecord.interfaceHash {
    return Err(error = loadError(name, ifacePath + " is not the interface the build record was written with"))
  }
  val archiveBytes = match File.readBytes(archive) {
    case Ok(b) -> b
    case Err(_) -> return Err(error = loadError(name, "cannot read " + archive))
  }
  if ifaceHash(archiveBytes) != buildRecord.archiveHash {
    return Err(error = loadError(name, archive + " is not the archive the build record was written with"))
  }
  match nativeDepIface(bytes) {
    case Ok(dep) -> Ok(
      value = PrebuiltPackage(
        name = name,
        archive = archive,
        bytes = bytes,
        buildRecord = buildRecord,
        dep = dep.copy(version = buildRecord.version)
      )
    )
    case Err(why) -> Err(error = loadError(name, ifacePath + ": " + why))
  }
}

/// The prebuilt standard library in the directory `dir` (docs/76 §7): every package with a build record there, each
/// linking the archive `archive`.  The records and interfaces were written by this compiler (`compiler`), so no
/// declaration hashes are computed: `B0070` for a set that was not.
pub func loadPrebuiltStdlib(
  dir: in String, archive: in String, lto: in Bool, compiler: in String
): Result[List[PrebuiltPackage], String] {
  val files = match File.listFiles(dir) {
    case Ok(f) -> f
    case Err(_) -> return Err(error = stdlibError(dir, "the directory cannot be read"))
  }
  if not File.fileExists(archive) {
    return Err(error = stdlibError(dir, "there is no archive " + archive))
  }
  val archiveBytes = match File.readBytes(archive) {
    case Ok(b) -> b
    case Err(_) -> return Err(error = stdlibError(dir, "cannot read " + archive))
  }
  val archiveDigest = ifaceHash(archiveBytes)
  val suffix = ".native.toml"
  val names: List[String] = newList()
  for f in files {
    val base = Path.basename(f)
    if Str.endsWith(base, suffix) {
      names.add(Str.substring(base, 0, base.length - suffix.length))
    }
  }
  if names.count == 0 {
    return Err(error = stdlibError(dir, "there is no build record in it"))
  }
  val result: List[PrebuiltPackage] = newList()
  for name in names {
    val tomlPath = Path.join(dir, name + suffix)
    val text = match File.readText(tomlPath) {
      case Ok(t) -> t
      case Err(_) -> return Err(error = stdlibError(dir, "cannot read " + tomlPath))
    }
    val buildRecord = match parseNativeRecord(text) {
      case Ok(r) -> r
      case Err(why) -> return Err(error = stdlibError(dir, tomlPath + ": " + why))
    }
    if buildRecord.pkg != name or buildRecord.compiler != compiler {
      return Err(error = stdlibError(dir, tomlPath + " was not written by this compiler (" + compiler + ")"))
    }
    if archiveDigest != (if lto { buildRecord.ltoArchiveHash } else { buildRecord.archiveHash }) {
      return Err(error = stdlibError(dir, archive + " is not the archive " + tomlPath + " was written with"))
    }
    val ifacePath = Path.join(dir, name + ".lyri")
    val bytes = match File.readBytes(ifacePath) {
      case Ok(b) -> b
      case Err(_) -> return Err(error = stdlibError(dir, "there is no interface " + ifacePath))
    }
    if ifaceHash(bytes) != buildRecord.interfaceHash {
      return Err(error = stdlibError(dir, ifacePath + " is not the interface the build record was written with"))
    }
    val interner = newDefPathInterner()
    val iface = match decodeIface(bytes, interner) {
      case Ok(i) -> i
      case Err(why) -> return Err(error = stdlibError(dir, ifacePath + ": " + why))
    }
    val noHashes: Map[String, String] = newMap()
    result.add(
      PrebuiltPackage(
        name = name,
        archive = archive,
        bytes = bytes,
        buildRecord = buildRecord,
        dep = NativeDepIface(iface = iface, interner = interner, hashes = noHashes)
      )
    )
  }
  Ok(value = result)
}

/// The `B0070` for the prebuilt standard library in `dir`.
pub func stdlibError(dir: in String, why: in String): String {
  "error[B0070]: the prebuilt standard library in " + dir + " cannot be used: " + why + "; reinstall the compiler"
}

/// `packages` with every package after the ones its library was compiled against (docs/76 §4.3); the order of the
/// input among packages that do not depend on each other.  A cycle keeps the input order.
pub func dependencyOrderOfPrebuilt(packages: in List[PrebuiltPackage]): List[PrebuiltPackage] {
  val result: List[PrebuiltPackage] = newList()
  val placed: Map[String, Bool] = newMap()
  val inSet: Map[String, Bool] = newMap()
  for p in packages {
    inSet.add(p.name, true)
  }
  var progressed = true
  while progressed and result.count < packages.count {
    progressed = false
    for p in packages {
      if placed.containsKey(p.name) {
        continue
      }
      var ready = true
      for d in p.buildRecord.depends {
        if inSet.containsKey(d.pkg) and not placed.containsKey(d.pkg) {
          ready = false
        }
      }
      if ready {
        result.add(p)
        placed.add(p.name, true)
        progressed = true
      }
    }
  }
  for p in packages {
    if not placed.containsKey(p.name) {
      result.add(p)
    }
  }
  result
}

/// The interfaces' symbols of the native linkage table of `p`.
pub func linkedSymbols(p: in PrebuiltPackage): Map[String, Bool] {
  val symbols: Map[String, Bool] = newMap()
  for t in p.dep.iface.linkage {
    if t.target == "native" {
      for e in t.entries {
        symbols[e.name] = true
      }
    }
  }
  symbols
}

/// The literal of a value the items do not spell out (`IfaceItems` inlines integers, booleans and characters).
func nonInlinedLiteral(v: in Tir.TLit): Option[Literal] {
  match v {
    case Tir.TLString(text) -> Some(value = LString(text = text))
    case Tir.TLFloat(value) -> Some(value = LFloat(value = value, suffix = NoFloatSuffix, raw = ""))
    case Tir.TLInt(n) -> if n < -2147483648i64 or n > 2147483647i64 {
      Some(value = LInt(value = n, suffix = I64, raw = ""))
    } else {
      None
    }
    case Tir.TLBool(_) -> None
    case Tir.TLChar(_) -> None
    case Tir.TLUnit -> None
  }
}

/// The declarations of `p` as a source file, which the code generator registers as it does a package read from
/// source: types, interfaces, impls, signatures of the functions its archive defines, and the functions that stand
/// for its non-literal module values.  Nothing has a body.  `externNames` are the declared names of the extern
/// types the package may name; `imports` are the packages it was compiled against.
pub func prebuiltSourceFile(p: in PrebuiltPackage, externNames: in Map[String, String]): Result[SourceFile, String] {
  val built = IfaceItems.itemsOfIface(p.dep.iface, p.dep.interner, externNames)
  var header = "package " + p.name + "\n\n"
  for name in p.buildRecord.imports {
    header = header + "import " + name + "\n"
  }
  val parsed = parse(header)
  if parsed.diagnostics.count > 0 {
    return Err(error = loadError(p.name, "its dependency list does not name packages"))
  }
  val externSymbols: Map[String, String] = newMap()
  for d in p.dep.iface.decls {
    if d.attrs.symbol.length > 0 and d.path.segments.count == 1 {
      val seg = d.path.segments[0]
      match Str.indexOf(seg, "(") {
        case Some(open) -> {
          externSymbols[Str.substring(seg, 0, open)] = d.attrs.symbol
        }
        case None -> {
          externSymbols[seg] = d.attrs.symbol
        }
      }
    }
  }
  val literalValues: Map[String, Literal] = newMap()
  for d in p.dep.iface.decls {
    match d.detail {
      case IfDValue(_, _, value) -> match value {
        case Some(v) -> match nonInlinedLiteral(v) {
          case Some(lit) -> {
            literalValues[d.path.segments[d.path.segments.count - 1]] = lit
          }
          case None -> ()
        }
        case None -> ()
      }
      case _ -> ()
    }
  }
  val items: List[Item] = newList()
  for it in built.items {
    match it.kind {
      case IFunc(fd) -> {
        // A hidden generic is specialised from its carried body.
        if Str.startsWith(fd.name, "__priv_") {
          continue
        }
        match mapGet(externSymbols, fd.name) {
          case Some(symbol) -> items.add(
            Item(
              docComments = it.docComments,
              annotations = it.annotations,
              visibility = it.visibility,
              kind = IExternFunc(
                decl = ExternFuncDecl(
                  name = fd.name,
                  params = fd.params,
                  ret = fd.ret,
                  symbol = symbol,
                  span = fd.span
                )
              ),
              span = it.span
            )
          )
          case None -> items.add(it)
        }
      }
      // A literal value the library inlines: a consumer inlines it too, since the archive holds no accessor for it.
      case IVal(decl) -> {
        val name = match decl.pattern.kind { case PBinding(n, _) -> n; case _ -> "" }
        match mapGet(literalValues, name) {
          case Some(lit) -> items.add(
            it.copy(kind = IVal(decl = decl.copy(init = Expr(kind = ELiteral(lit = lit), span = it.span))))
          )
          case None -> items.add(it)
        }
      }
      case _ -> items.add(it)
    }
  }
  // The private functions that are not generic: the archive defines them, and a specialised carried body calls them.
  // A private extern is declared as one, so the call reaches its C symbol.
  for fd in IfaceItems.hiddenFunctionDecls(p.dep.iface, p.dep.interner, externNames) {
    val kind = match mapGet(externSymbols, fd.name) {
      case Some(symbol) -> IExternFunc(
        decl = ExternFuncDecl(
          name = fd.name,
          params = fd.params,
          ret = fd.ret,
          symbol = symbol,
          span = fd.span
        )
      )
      case None -> IFunc(decl = fd)
    }
    items.add(
      Item(
        docComments = newList(),
        annotations = newList(),
        visibility = Some(value = VisPub(span = fd.span)),
        kind = kind,
        span = fd.span
      )
    )
  }
  Ok(value = parsed.file.copy(items = items))
}

// ── Implementations (docs/76 N-P1) ───────────────────────────────────────────
/// An interface declares an `impl`'s methods only where one has a parameter default, so a consumer restores the
/// rest from the interface the `impl` names: a native program builds the vtable of a library type itself, over the
/// symbols the library's archive defines.  `declarations` holds every file that may declare an interface.
pub func completePrebuiltImpls(
  p: in PrebuiltPackage, file: in SourceFile, declarations: in List[SourceFile]
): SourceFile {
  val ifaces: Map[String, InterfaceDecl] = newMap()
  val own = modulePathJoin(file.packageDecl.path.segments)
  for f in declarations {
    val pkg = modulePathJoin(f.packageDecl.path.segments)
    for it in f.items {
      match it.kind {
        case IInterface(decl) -> {
          ifaces[pkg + "." + decl.name] = decl
          if pkg == own or not ifaces.containsKey(decl.name) {
            ifaces[decl.name] = decl
          }
        }
        case _ -> ()
      }
    }
  }
  val symbols = linkedSymbols(p)
  val items: List[Item] = newList()
  for it in file.items {
    match it.kind {
      case IImpl(decl) -> items.add(it.copy(kind = IImpl(decl = completeImpl(own, decl, ifaces, symbols))))
      case _ -> items.add(it)
    }
  }
  file.copy(items = items)
}

func simpleName(segments: in List[String]): String {
  if segments.count > 0 {
    segments[segments.count - 1]
  } else {
    ""
  }
}

func completeImpl(
  pkg: in String,
  decl: in ImplDecl,
  ifaces: in Map[String, InterfaceDecl],
  symbols: in Map[String, Bool],
): ImplDecl {
  if isSome(decl.generics) {
    return decl
  }
  val target = match decl.target.kind {
    case TRef(path) -> simpleName(path.segments)
    case TGenericApp(head, _) -> simpleName(head.segments)
    case _ -> ""
  }
  val ifaceName = simpleName(decl.iface.head.segments)
  val iface = match mapGet(ifaces, modulePathJoin(decl.iface.head.segments)) {
    case Some(i) -> i
    case None -> match mapGet(ifaces, ifaceName) { case Some(i) -> i; case None -> return decl }
  }
  val present: Map[String, Bool] = newMap()
  val members: List[ImplMember] = newList()
  for m in decl.members {
    match m {
      case IMplFunc(fn) -> {
        present[fn.name] = true
      }
      case IMplAssoc(_) -> ()
    }
    members.add(m)
  }
  for m in iface.members {
    val fn: Option[FunctionDecl] = match m {
      case IMSig(sig) -> Some(
        value = FunctionDecl(
          docComments = newList(),
          annotations = sig.annotations,
          visibility = None,
          isAsync = sig.isAsync,
          name = sig.name,
          generics = sig.generics,
          params = sig.params,
          ret = sig.ret,
          whereClause = sig.whereClause,
          contracts = newList(),
          body = None,
          span = sig.span
        )
      )
      case IMFunc(f) -> Some(value = f.copy(body = None))
      case IMAssoc(_) -> None
    }
    match fn {
      case Some(f) -> {
        val symbol = pkg + "." + target + "." + ifaceName + "." + f.name + "." + toString(f.params.count + 1)
        if not present.containsKey(f.name) and symbols.containsKey(symbol) {
          members.add(IMplFunc(fn = f))
        }
      }
      case None -> ()
    }
  }
  decl.copy(members = members)
}
