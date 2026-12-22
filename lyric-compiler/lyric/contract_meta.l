//! lyric/contract_meta.l — Lyric.ContractMeta bootstrap package.
//!
//! Public surface:
//!   readFromFile(path)             — extract the `Lyric.Contract`
//!                                    JSON resource from a DLL.
//!   readAllContractsFromFile(path) — every `Lyric.Contract.<Pkg>`
//!                                    resource in a bundled DLL.
//!   parseFromJson(json)            — structured Contract / ContractDecl.
//!   diffContracts(oldJson, newJson)— rendered diff entries.
//!   hasBreakingChanges(entries)    — pure check on the diff entries.
//!
//! IN-PROCESS RESOURCE READS (#1229 Phase A.3, #3201): `readFromFile`
//! and `readAllContractsFromFile` walk embedded resources via the
//! metadata-direct reader (`Msil.MetadataReader`) — pure byte reading of
//! the PE/CLI metadata (ManifestResource table + Resources data region),
//! with `Std.Encoding.tryDecodeUtf8` converting the bytes to JSON strings
//! in-process.  No subprocess and no runtime `Assembly.Load`, so it works
//! under Native AOT (which has no IL loader).  Replaces the
//! `lyric --internal-contract-meta read` subprocess shellout that the
//! earliest versions used.  Mirrors
//! `bootstrap/src/Lyric.Emitter/ContractMeta.fs::readFromAssembly` and
//! `readAllContractsFromAssembly`.
//!
//! IN-PROCESS PARSER (#1229 Phase A.1): `parseFromJson(json)` parses
//! the JSON blob into structured records using `Std.Json` directly.
//!
//! `diffContracts` is in-process too: it parses both blobs with
//! `parseFromJson` and compares the structured declarations (#8927).
@runtime_checked
package Lyric.ContractMeta

import Std.Core
import Std.Collections
import Std.Errors
import Std.File
import Std.String as Str
import Std.Json
import Std.Encoding as Encoding
import Lyric.Lexer
import Lyric.Parser
import Msil.MetadataReader as Mdr
import Std.Zip as Zip
import Lyric.Fmt as Fmt
import Lyric.ContractElaborator

// ─────────────────────────────────────────────────────────────────────────────
// §2. readFromFile / readAllContractsFromFile (in-process)
// ─────────────────────────────────────────────────────────────────────────────
/// One entry from a bundled DLL's per-package contract resources.
/// Single-package assemblies surface as one entry with
/// `packageName = ""` (legacy `Lyric.Contract` resource form).
/// Project-as-DLL bundles surface one entry per package
/// (`Lyric.Contract.<PackageName>` resources).
@stable(since = "0.1")
pub record ContractEntry {
  packageName: String
  json: String
  // Decode a UTF-8 byte slice to a string, or None when the bytes aren't
  // valid UTF-8.  The slice is a Lyric.Contract resource payload — JSON
  // in practice — but this helper does no JSON-aware parsing; the name
  // reflects the byte-level operation (#1251).
}

func decodeUtf8Resource(bytes: in slice[Byte]): Option[String] {
  Encoding.tryDecodeUtf8(bytes)
}

/// Read the embedded `Lyric.Contract` JSON resource from `dllPath`.
/// Returns `Some(json)` if the resource is present, `None` otherwise.
///
/// Walks the assembly's manifest resources via the metadata-direct
/// reader (`Msil.MetadataReader`) — pure byte reading of the PE/CLI
/// metadata, no subprocess and no runtime `Assembly.Load`, so it works
/// under Native AOT.  When the assembly is a project-as-DLL bundle (no
/// top-level `Lyric.Contract`, only `Lyric.Contract.<Pkg>` resources),
/// callers should use `readAllContractsFromFile` instead.
///
/// Returns `None` (rather than throwing) when `path` is missing,
/// unreadable, or not a well-formed managed PE image — the same outcome
/// as a present DLL that carries no `Lyric.Contract` resource.
@stable(since = "0.1")
pub func readFromFile(path: in String): Option[String] {
  val ri = match Mdr.openResourceImage(path) { case Some(v) -> v; case None -> return None }
  match Mdr.tryReadResourceIn(ri, "Lyric.Contract") {
    case None -> None
    case Some(bytes) -> decodeUtf8Resource(bytes)
  }
}

/// Walk every `Lyric.Contract` / `Lyric.Contract.<Pkg>` resource in
/// `dllPath` and return each as a `ContractEntry`.  Single-package
/// assemblies surface as `[ContractEntry(packageName = "", json)]`;
/// project-as-DLL bundles surface one entry per package.  Returns
/// an empty list when no contract resources are present (e.g. a
/// non-Lyric assembly).
///
/// In-process via the metadata-direct reader (`Msil.MetadataReader`).
/// Mirrors F# `Lyric.Emitter.ContractMeta.readAllContractsFromAssembly`.
@stable(since = "0.1")
pub func readAllContractsFromFile(path: in String): List[ContractEntry] {
  val result: List[ContractEntry] = newList()
  match Mdr.openResourceImage(path) {
    case None -> result
    case Some(ri) -> {
      val names = Mdr.resourceNamesIn(ri)

      // 1. Legacy single-package form: a bare `Lyric.Contract`.
      match Mdr.tryReadResourceIn(ri, "Lyric.Contract") {
        case Some(bytes) -> {
          match decodeUtf8Resource(bytes) {
            case Some(json) -> result.add(ContractEntry(packageName = "", json = json))
            case None -> ()
          }
        }
        case None -> ()
      }

      // 2. Per-package form: `Lyric.Contract.<Pkg>`.  Strip the prefix to
      //    recover the package name.  Both forms can co-exist in
      //    pathological assemblies; we surface both.
      val prefix = "Lyric.Contract."
      var i = 0
      while i < names.count {
        val name = names[i]
        if Str.startsWith(name, prefix) {
          // `String.substring(start, count)`: the second arg is a length, NOT
          // an end-index — passing `name.length` directly triggered an
          // `ArgumentOutOfRangeException` (`requires: start + count <= s.length`).
          val pkgName = name.substring(prefix.length, name.length - prefix.length)
          match Mdr.tryReadResourceIn(ri, name) {
            case Some(bytes) -> {
              match decodeUtf8Resource(bytes) {
                case Some(json) -> result.add(ContractEntry(packageName = pkgName, json = json))
                case None -> ()
              }
            }
            case None -> ()
          }
        }
        i = i + 1
      }

      result
    }
  }
}

// The contents of a zip entry, or `None` when it fails `Std.Zip`'s size and
// CRC-32 checks.
func zipEntryBytes(bytes: in slice[Byte], e: in Zip.ZipEntryInfo): Option[slice[Byte]] {
  match Zip.readZipEntry(bytes, e) {
    case Ok(b) -> Some(value = b)
    case Err(_) -> None
  }
}

/// JAR-resident counterpart of `readAllContractsFromFile` (#4994). Walks
/// every `Lyric.Contract` / `Lyric.Contract.<Pkg>` entry stored directly in
/// `jarPath`'s ZIP central directory and returns each as a `ContractEntry` —
/// same return shape, same two-form (legacy bare / project-as-bundle
/// per-package) handling as the DLL reader above.
///
/// A JAR carries no CLI/PE metadata tables, so this can't reuse
/// `Msil.MetadataReader`: `Jvm.Bridge` embeds the identical contract JSON
/// (built the same target-agnostic way, via `buildContractFromFile` /
/// `contractToJson`) as a plain named ZIP entry instead of a
/// ManifestResource row — see `Jvm.Bridge`'s `compileProjectToJarBundledWithFeatures`.
/// Reading it back uses `Std.Zip`, which checks each entry's size and CRC-32.
/// Returns an empty list when `jarPath` is missing, unreadable, not a valid
/// ZIP, or carries no `Lyric.Contract*` entry (e.g. a non-Lyric JAR) — the
/// same graceful-degradation contract `readAllContractsFromFile` has.
@stable(since = "0.1")
pub func readAllContractsFromJarFile(jarPath: in String): List[ContractEntry] {
  val result: List[ContractEntry] = newList()
  if not File.fileExists(jarPath) {
    return result
  }
  val bytes = match File.readBytes(jarPath) { case Ok(b) -> b; case Err(_) -> return result }
  val limits = Zip.ZipLimits(
    maxEntries = 65535,
    maxEntrySize = 536870912i64,
    maxTotalSize = 4294967296i64,
    maxRatio = 1000i64
  )
  val entries = match Zip.readZipDirectory(bytes, limits) { case Ok(es) -> es; case Err(_) -> return result }
  val prefix = "Lyric.Contract."
  for e in entries {
    if e.name == "Lyric.Contract" or Str.startsWith(e.name, prefix) {
      val pkgName = if e.name == "Lyric.Contract" {
        ""
      } else {
        e.name.substring(prefix.length, e.name.length - prefix.length)
      }
      match zipEntryBytes(bytes, e) {
        case Some(raw) -> match decodeUtf8Resource(raw) {
          case Some(json) -> result.add(ContractEntry(packageName = pkgName, json = json))
          case None -> ()
        }
        case None -> ()
      }
    }
  }
  result
}

/// One embedded package interface: its package name ("" for a single-package resource without a suffix) and its bytes.
pub record InterfaceEntry {
  packageName: String
  bytes: slice[Byte]
}

/// Every `Lyric.Interface` / `Lyric.Interface.<Pkg>` resource of the assembly at `path`; empty when it cannot be read.
pub func readAllInterfacesFromFile(path: in String): List[InterfaceEntry] {
  val result: List[InterfaceEntry] = newList()
  match Mdr.openResourceImage(path) {
    case None -> result
    case Some(ri) -> {
      val prefix = "Lyric.Interface."
      for name in Mdr.resourceNamesIn(ri) {
        if name == "Lyric.Interface" or Str.startsWith(name, prefix) {
          val pkgName = if name == "Lyric.Interface" { "" } else { name.substring(prefix.length, name.length - prefix.length) }
          match Mdr.tryReadResourceIn(ri, name) {
            case Some(bytes) -> result.add(InterfaceEntry(packageName = pkgName, bytes = bytes))
            case None -> ()
          }
        }
      }
      result
    }
  }
}

/// JAR-resident counterpart of `readAllInterfacesFromFile`: the `META-INF/lyric/<Pkg>.lyri` entries of `jarPath`.
pub func readAllInterfacesFromJarFile(jarPath: in String): List[InterfaceEntry] {
  val result: List[InterfaceEntry] = newList()
  if not File.fileExists(jarPath) {
    return result
  }
  val bytes = match File.readBytes(jarPath) { case Ok(b) -> b; case Err(_) -> return result }
  val limits = Zip.ZipLimits(
    maxEntries = 65535,
    maxEntrySize = 536870912i64,
    maxTotalSize = 4294967296i64,
    maxRatio = 1000i64
  )
  val entries = match Zip.readZipDirectory(bytes, limits) { case Ok(es) -> es; case Err(_) -> return result }
  val prefix = "META-INF/lyric/"
  for e in entries {
    if Str.startsWith(e.name, prefix) and Str.endsWith(e.name, ".lyri") {
      match zipEntryBytes(bytes, e) {
        case Some(raw) -> result.add(
          InterfaceEntry(
            packageName = e.name.substring(prefix.length, e.name.length - prefix.length - 5),
            bytes = raw
          )
        )
        case None -> ()
      }
    }
  }
  result
}

// ─────────────────────────────────────────────────────────────────────────────
// §3. diffContracts
// ─────────────────────────────────────────────────────────────────────────────
/// Diff two `Lyric.Contract` JSON blobs of one package.
/// Returns one rendered, single-line entry per difference, in declaration
/// order of the old contract and then the added declarations:
///   - `  - <kind> <name>`                  a declaration was removed
///   - `  ~ <kind> <name>: <old> -> <new>`  its signature changed
///   - `  ~ <kind> <name>: <detail> [breaking]`  a contract clause changed in
///     a breaking way (a `requires:` clause added, an `ensures:` clause
///     dropped), or the declaration lost `@pure`
///   - `  = <kind> <name>: <detail>`        a compatible contract change
///     (a `requires:` clause dropped, an `ensures:` clause added, gained
///     `@pure`, or `@experimental` promoted to `@stable`)
///   - `  + <kind> <name>`                  a declaration was added
/// An entry about a declaration that was `@experimental` in the old contract
/// carries `[experimental]` and is not breaking (D040). A blob that does not
/// parse is reported as a breaking `  ~ contract` entry.
@stable(since = "0.1")
pub func diffContracts(oldJson: in String, newJson: in String): List[String] {
  val result: List[String] = newList()
  val oldC = match parseFromJson(oldJson) {
    case Some(c) -> c
    case None -> {
      result.add("  ~ contract: the old contract metadata could not be parsed")
      return result
    }
  }
  val newC = match parseFromJson(newJson) {
    case Some(c) -> c
    case None -> {
      result.add("  ~ contract: the new contract metadata could not be parsed")
      return result
    }
  }
  val matched: List[Bool] = newList()
  var k = 0
  while k < newC.decls.count {
    matched.add(false)
    k += 1
  }
  var i = 0
  while i < oldC.decls.count {
    val od = oldC.decls[i]
    val label = od.kind + " " + od.name
    val tag = if od.stability == "experimental" { " [experimental]" } else { "" }
    var j = 0
    var hit = -1
    while j < newC.decls.count and hit < 0 {
      val nd = newC.decls[j]
      if not matched[j] and nd.kind == od.kind and nd.name == od.name {
        hit = j
      }
      j += 1
    }
    if hit < 0 {
      result.add("  - " + label + tag)
    } else {
      matched[hit] = true
      diffDecl(od, newC.decls[hit], label, tag, result)
    }
    i += 1
  }
  var n = 0
  while n < newC.decls.count {
    if not matched[n] {
      result.add("  + " + newC.decls[n].kind + " " + newC.decls[n].name)
    }
    n += 1
  }
  result
}

func containsClause(clauses: in List[String], c: in String): Bool {
  var i = 0
  while i < clauses.count {
    if clauses[i] == c {
      return true
    }
    i += 1
  }
  false
}

func diffDecl(od: in ContractDecl, nd: in ContractDecl, label: in String, tag: in String, result: in List[String]): Unit {
  if od.repr != nd.repr {
    result.add("  ~ " + label + ": " + od.repr + " -> " + nd.repr + tag)
  }
  // Contract clauses are compared as source text: a requires: clause that
  // is new strengthens the precondition, an ensures: clause that is gone
  // weakens the postcondition (both break callers); the reverse directions
  // are compatible.
  val breaking = if tag == "" { " [breaking]" } else { tag }
  var i = 0
  while i < nd.requiresClauses.count {
    val c = nd.requiresClauses[i]
    if not containsClause(od.requiresClauses, c) {
      result.add("  ~ " + label + ": requires strengthened: " + c + breaking)
    }
    i += 1
  }
  i = 0
  while i < od.requiresClauses.count {
    val c = od.requiresClauses[i]
    if not containsClause(nd.requiresClauses, c) {
      result.add("  = " + label + ": requires weakened: " + c)
    }
    i += 1
  }
  i = 0
  while i < od.ensuresClauses.count {
    val c = od.ensuresClauses[i]
    if not containsClause(nd.ensuresClauses, c) {
      result.add("  ~ " + label + ": ensures weakened: " + c + breaking)
    }
    i += 1
  }
  i = 0
  while i < nd.ensuresClauses.count {
    val c = nd.ensuresClauses[i]
    if not containsClause(od.ensuresClauses, c) {
      result.add("  = " + label + ": ensures strengthened: " + c)
    }
    i += 1
  }
  if od.isPure and not nd.isPure {
    result.add("  ~ " + label + ": no longer @pure" + breaking)
  }
  if not od.isPure and nd.isPure {
    result.add("  = " + label + ": now @pure")
  }
  if od.stability != "experimental" and nd.stability == "experimental" {
    result.add("  ~ " + label + ": stable -> experimental")
  }
  if od.stability == "experimental" and nd.stability != "experimental" {
    result.add("  = " + label + ": experimental -> " + nd.stability)
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §4. hasBreakingChanges
// ─────────────────────────────────────────────────────────────────────────────
/// Return true if any rendered entry represents a breaking change.
///
/// Breaking entries are those that:
///   - start with "  - " (removed item) and are not @experimental
///   - start with "  ~ " (changed signature) and are not @experimental
///   - contain "[breaking]" (contract-clause breaking change)
@stable(since = "0.1")
pub func hasBreakingChanges(entries: in List[String]): Bool {
  var breaking = false
  for e in entries.toArray() {
    val isStructuralBreak = (Str.startsWith(e, "  - ") or Str.startsWith(e, "  ~ ")) and
      not Str.contains(e, "[experimental]")
    val isContractBreak = Str.contains(e, "[breaking]")
    if isStructuralBreak or isContractBreak {
      breaking = true
    }
  }
  breaking
}

// ─────────────────────────────────────────────────────────────────────────────
// §5. In-process JSON parser (#1229 Phase A)
// ─────────────────────────────────────────────────────────────────────────────
//
// Structured contract types mirroring the F# `Lyric.Emitter.ContractMeta`
// record shape (see `bootstrap/src/Lyric.Emitter/ContractMeta.fs`).
// `parseFromJson` produces these directly from a JSON string via
// `Std.Json`, with no subprocess hop, so the self-hosted MSIL bridge can
// consume restored-dependency contract surfaces in-process.
/// One serialised public declaration.  Mirrors F#
/// `Lyric.Emitter.ContractMeta.ContractDecl`.
@stable(since = "0.1")
pub record ContractParam {
  name: String
  /// Signature type-string (e.g. "Int", "in slice[Byte]").
  ty: String
}

@stable(since = "0.1")
pub record ContractDecl {
  /// "func" | "record" | "union" | "enum" | "extern_type" | …
  kind: String
  name: String
  /// Canonical signature / shape, free-form.
  repr: String
  /// Visibility level: "pub" | "internal" | "" (package-private).
  /// Format v3+; absent in v1-v2 (defaults to "pub" for backward compat).
  visibility: String
  /// @pure annotation present on this declaration.
  isPure: Bool
  /// Stability level (D040 / Q011):
  ///   ""               — unannotated (treated as stable for enforcement).
  ///   "stable:X.Y"     — `@stable(since="X.Y")`.
  ///   "experimental"   — `@experimental`.
  stability: String
  /// Source-level strings of the function's `requires:` clauses.
  /// Field name is `requiresClauses` (not `requires`) because
  /// `requires` is a Lyric reserved word.
  requiresClauses: List[String]
  /// Source-level strings of the function's `ensures:` clauses.
  /// Field name is `ensuresClauses` (not `ensures`) for the same reason.
  ensuresClauses: List[String]
  /// Source-level string of the function's body (only populated when
  /// `isPure = true` and the body is an expression form suitable for
  /// one-level unfolding).
  body: Option[String]
  /// Structured parameters: (name, type-string).
  params: List[ContractParam]
  /// `kind = "aspect"` only: `true` when this is a B'-mode library
  /// template (`pub aspect` without `@inline_template`) — the consumer
  /// routes it through `Lyric.Weaver`'s shape-specialisation path
  /// instead of the C-mode `args.<field>` inline-rewrite path
  /// (docs/55). `false` for every other decl kind and for C-mode
  /// aspects. Additive field (format v3, no version bump); absent in
  /// JSON defaults to `false` so pre-existing contracts (which only
  /// ever embedded C-mode aspect bodies) parse as C-mode.
  bmode: Bool
}

/// One direct dependency in a contract's dependency manifest (format v3+).
@stable(since = "0.1")
pub record ContractDependency {
  packageName: String
  version: String
  /// SHA256 hash of the dependency's contract JSON.
  contractHash: String
}

/// Serialised contract for one emitted assembly.  Mirrors F#
/// `Lyric.Emitter.ContractMeta.Contract`.
@stable(since = "0.1")
pub record Contract {
  packageName: String
  version: String
  /// Verification level: `runtime_checked` / `proof_required` /
  /// `proof_required(unsafe_blocks_allowed)` /
  /// `proof_required(checked_arithmetic)` / `axiom`.
  level: String
  /// Package class for `[layers]` (docs/65 §5, D149): "pure" or "io" from
  /// the source's package-level `@pure` / `@io`, "" when unclassified.
  /// Written to the JSON only when set, so an unclassified package's
  /// contract is unchanged.
  purity: String
  formatVersion: Int
  decls: List[ContractDecl]
  /// Direct dependencies' contract metadata (format v3+; absent in v1-v2).
  dependencies: List[ContractDependency]
  /// The package's own imports (dotted package paths, `import extern`
  /// excluded), in declaration order.  A consumer that specialises one of
  /// this package's generic function bodies resolves the body's unqualified
  /// callees through them, since the body was written against this package's
  /// scope, not the consumer's (D-progress-946).  Optional in the JSON form
  /// (absent means empty), so older contracts still parse.
  imports: List[String]
  /// The subset of `imports` the package imports whole (`import P`), whose
  /// names a consumer that imports this package whole also sees bare
  /// (docs/01 §9.2, D141).  A contract written before the key existed reads
  /// it as `imports`, the rule's behaviour before it told the forms apart.
  wholeImports: List[String]
  /// The packages the package re-exports whole (`pub use P`, docs/01 §9.3),
  /// a subset of `wholeImports`.  A contract written before the key existed
  /// (D309) was built under D141, where every whole import reached its
  /// consumers, so it reads the key as its whole imports (D311).
  reexports: List[String] = newList()
  /// The names the package imports selectively, one `<package>::<name>`
  /// entry per listed name (`import P.{f, T}` gives `P::f` and `P::T`).
  selectedImports: List[String]
  /// SHA256 hash of this contract's JSON (format v3+; absent in v1-v2).
  contractHash: String
  // JsonValueKind ordinals (matches `System.Text.Json.JsonValueKind`):
  //   0=Undefined  1=Object  2=Array  3=String  4=Number  5=True  6=False  7=Null
}

val JK_OBJECT = 1

val JK_ARRAY = 2

val JK_STRING = 3

val JK_NUMBER = 4

val JK_TRUE = 5

func getStr(elem: in JsonElement, name: in String, fallback: in String): String {
  match tryGetProperty(elem, name) {
    case None -> fallback
    case Some(e) -> {
      if valueKind(e) == JK_STRING {
        getString(e)
      } else {
        fallback
      }
    }
  }
}

func getOptStr(elem: in JsonElement, name: in String): Option[String] {
  match tryGetProperty(elem, name) {
    case None -> None
    case Some(e) -> {
      if valueKind(e) == JK_STRING {
        Some(value = getString(e))
      } else {
        None
      }
    }
  }
}

func getBool(elem: in JsonElement, name: in String): Bool {
  match tryGetProperty(elem, name) {
    case None -> false
    case Some(e) -> valueKind(e) == JK_TRUE
  }
}

func getInt(elem: in JsonElement, name: in String, fallback: in Int): Int {
  match tryGetProperty(elem, name) {
    case None -> fallback
    case Some(e) -> {
      if valueKind(e) == JK_NUMBER {
        match tryGetInt(e) {
          case Some(v) -> v
          case None -> fallback
        }
      } else {
        fallback
      }
    }
  }
}

// Non-string elements coerce to "" — matches the F# `safeStr
// (inner.GetString()) ""` so format-1/2 round-trips stay byte-stable
// across the F# and self-hosted implementations.
// A contract with no `reexports` key predates D309; under D141 its whole
// imports reached its consumers, so they stand in for its re-exports.
func legacyReexports(root: in JsonElement): List[String] {
  match tryGetProperty(root, "wholeImports") {
    case Some(_) -> getStrArray(root, "wholeImports")
    case None -> getStrArray(root, "imports")
  }
}

func getStrArray(elem: in JsonElement, name: in String): List[String] {
  val result: List[String] = newList()
  match tryGetProperty(elem, name) {
    case None -> result
    case Some(a) -> {
      if valueKind(a) == JK_ARRAY {
        var en = enumerateArray(a)
        while arrayMoveNext(en) {
          val v = arrayCurrent(en)
          if valueKind(v) == JK_STRING {
            result.add(getString(v))
          } else {
            result.add("")
          }
        }
      }
      result
    }
  }
}

func getParams(elem: in JsonElement): List[ContractParam] {
  val result: List[ContractParam] = newList()
  match tryGetProperty(elem, "params") {
    case None -> result
    case Some(a) -> {
      if valueKind(a) == JK_ARRAY {
        var en = enumerateArray(a)
        while arrayMoveNext(en) {
          val v = arrayCurrent(en)
          if valueKind(v) == JK_OBJECT {
            result.add(ContractParam(name = getStr(v, "name", ""), ty = getStr(v, "type", "")))
          }
        }
      }
      result
    }
  }
}

func parseDecl(el: in JsonElement): ContractDecl {
  ContractDecl(
    kind = getStr(el, "kind", ""),
    name = getStr(el, "name", ""),
    repr = getStr(el, "repr", ""),
    visibility = getStr(el, "visibility", "pub"),
    isPure = getBool(el, "pure"),
    stability = getStr(el, "stability", ""),
    requiresClauses = getStrArray(el, "requires"),
    ensuresClauses = getStrArray(el, "ensures"),
    body = getOptStr(el, "body"),
    params = getParams(el),
    bmode = getBool(el, "bmode")
  )
}

func parseDependency(el: in JsonElement): ContractDependency {
  ContractDependency(
    packageName = getStr(el, "packageName", ""),
    version = getStr(el, "version", ""),
    contractHash = getStr(el, "contractHash", "")
  )
}

func getDependencies(elem: in JsonElement): List[ContractDependency] {
  val result: List[ContractDependency] = newList()
  match tryGetProperty(elem, "dependencies") {
    case None -> result
    case Some(a) -> {
      if valueKind(a) == JK_ARRAY {
        var en = enumerateArray(a)
        while arrayMoveNext(en) {
          val v = arrayCurrent(en)
          if valueKind(v) == JK_OBJECT {
            result.add(parseDependency(v))
          }
        }
      }
      result
    }
  }
}

// Walk the parsed root.  Returns None when the root isn't a JSON object
// (mirrors F# `_ -> None` for non-Object kinds).  Factored out so the
// `defer { disposeJson(doc) }` lives at function-body top level — the
// bootstrap emitter does not currently hoist defers from inside try
// blocks.
func parseFromRoot(root: in JsonElement): Option[Contract] {
  if valueKind(root) != JK_OBJECT {
    return None
  }

  val decls: List[ContractDecl] = newList()
  match tryGetProperty(root, "decls") {
    case None -> ()
    case Some(a) -> {
      if valueKind(a) == JK_ARRAY {
        var en = enumerateArray(a)
        while arrayMoveNext(en) {
          val el = arrayCurrent(en)
          if valueKind(el) == JK_OBJECT {
            decls.add(parseDecl(el))
          }
        }
      }
    }
  }

  Some(
    value = Contract(
      packageName = getStr(root, "packageName", ""),
      version = getStr(root, "version", "0.0.0"),
      level = getStr(root, "level", "runtime_checked"),
      purity = getStr(root, "purity", ""),
      formatVersion = getInt(root, "formatVersion", 1),
      decls = decls,
      dependencies = getDependencies(root),
      imports = getStrArray(root, "imports"),
      wholeImports = match tryGetProperty(root, "wholeImports") {
        case Some(_) -> getStrArray(root, "wholeImports")
        case None -> getStrArray(root, "imports")
      },
      selectedImports = getStrArray(root, "selectedImports"),
      reexports = match tryGetProperty(root, "reexports") {
        case Some(_) -> getStrArray(root, "reexports")
        case None -> legacyReexports(root)
      },
      contractHash = getStr(root, "contractHash", "")
    )
  )
}

// Parse + walk + dispose, with no try/catch.  Caller wraps in try.
// Split off from `parseFromJson` to dodge a bootstrap-emitter limitation
// where `defer { ... }` inside `try { ... }` re-uses the same control-
// flow slot for the disposed value, producing a `null` deref at runtime.
// Tracked in #1241.
func parseAndWalk(json: in String): Option[Contract] {
  val doc = parseJson(json)
  defer {
    disposeJson(doc)
  }
  parseFromRoot(rootElement(doc))
}

/// Parse a `Lyric.Contract` JSON blob into a structured `Contract`.
/// Returns `None` if the JSON is malformed (syntactically invalid, root
/// not an object, empty/whitespace).  Mirrors F#
/// `Lyric.Emitter.ContractMeta.parseFromJson`; field defaults match
/// exactly so format-1 and format-2 payloads round-trip identically.
///
/// Used by the self-hosted MSIL bridge's restored-dependency loader.
@stable(since = "0.1")
pub func parseFromJson(json: in String): Option[Contract] {
  if Str.isEmpty(Str.trim(json)) {
    return None
  }
  // `parseJson` is backed by `System.Text.Json.JsonDocument.Parse`,
  // which throws on syntactically invalid input — surface those as
  // `None` so callers don't need their own try/catch (matches the F#
  // `with _ -> None` clause).
  return try {
    parseAndWalk(json)
  } catch Bug {
    None
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §6. JSON serialisation
// ─────────────────────────────────────────────────────────────────────────────
//
// Render a parsed `Contract` back to the canonical JSON shape that
// `parseFromJson` accepts.  Mirrors F#
// `bootstrap/src/Lyric.Emitter/ContractMeta.fs::toJson`.  Used by the
// bridge to build the `Lyric.Contract` resource that gets embedded in
// every emitted assembly.
// Escape one character for inclusion in a JSON string literal.  Returns
// the escaped sequence (length ≥ 1).  Handles `"`, `\`, `\n`, `\r`, `\t`;
// every other character passes through verbatim.  Control characters
// below 0x20 are NOT escaped today — the contract JSON in practice
// only carries identifier-shaped strings (package / type / field
// names), so a full `\u00XX` escaper is unnecessary.  Matches the F#
// `ContractMeta.toJson` minimal-set policy (#1338).
func escapeJsonChar(c: in String): String {
  if c.length == 0 {
    return ""
  }
  if c == "\"" {
    return "\\\""
  }
  if c == "\\" {
    return "\\\\"
  }
  if c == "\n" {
    return "\\n"
  }
  if c == "\r" {
    return "\\r"
  }
  if c == "\t" {
    return "\\t"
  }
  c
}

// Escape a string for inclusion in a JSON string literal.  Walks
// the characters via `Std.String.substring(i, 1)`.
@stable(since = "0.1")
pub func escapeJson(s: in String): String {
  var result = ""
  var i = 0
  while i < s.length {
    val c = s.substring(i, 1)
    result = result + escapeJsonChar(c)
    i = i + 1
  }
  result
}

// Render `xs` as a JSON array of strings.
func renderStringArray(xs: in List[String]): String {
  var sb = "["
  var i = 0
  while i < xs.count {
    if i > 0 {
      sb = sb + ","
    }
    sb = sb + "\"" + escapeJson(xs[i]) + "\""
    i = i + 1
  }
  sb + "]"
}

// Render a `params` array as JSON.
func renderParams(ps: in List[ContractParam]): String {
  var sb = "["
  var i = 0
  while i < ps.count {
    if i > 0 {
      sb = sb + ","
    }
    sb = sb + "{\"name\":\"" + escapeJson(ps[i].name) + "\""
    sb = sb + ",\"type\":\"" + escapeJson(ps[i].ty) + "\"}"
    i = i + 1
  }
  sb + "]"
}

// Render one `ContractDecl` as a JSON object.  Mirrors F#
// `renderDecl`: only emits the optional fields when they carry
// non-empty content, so the JSON stays byte-stable against the
// F# producer. Visibility is emitted in v3+.
func renderDecl(d: in ContractDecl, formatVersion: in Int): String {
  var sb = "{\"kind\":\"" + escapeJson(d.kind) + "\""
  sb = sb + ",\"name\":\"" + escapeJson(d.name) + "\""
  sb = sb + ",\"repr\":\"" + escapeJson(d.repr) + "\""
  if formatVersion >= 3 and Str.isNotEmpty(d.visibility) {
    sb = sb + ",\"visibility\":\"" + escapeJson(d.visibility) + "\""
  }
  if Str.isNotEmpty(d.stability) {
    sb = sb + ",\"stability\":\"" + escapeJson(d.stability) + "\""
  }
  if d.isPure {
    sb = sb + ",\"pure\":true"
  }
  if d.requiresClauses.count > 0 {
    sb = sb + ",\"requires\":" + renderStringArray(d.requiresClauses)
  }
  if d.ensuresClauses.count > 0 {
    sb = sb + ",\"ensures\":" + renderStringArray(d.ensuresClauses)
  }
  match d.body {
    case Some(body) -> {
      sb = sb + ",\"body\":\"" + escapeJson(body) + "\""
    }
    case None -> ()
  }
  if d.params.count > 0 {
    sb = sb + ",\"params\":" + renderParams(d.params)
  }
  if d.bmode {
    sb = sb + ",\"bmode\":true"
  }
  sb + "}"
}

// Render one `ContractDependency` as a JSON object.
func renderDependency(dep: in ContractDependency): String {
  var sb = "{\"packageName\":\"" + escapeJson(dep.packageName) + "\""
  sb = sb + ",\"version\":\"" + escapeJson(dep.version) + "\""
  sb = sb + ",\"contractHash\":\"" + escapeJson(dep.contractHash) + "\"}"
  sb
}

// Render dependencies array as JSON.
func renderDependencies(deps: in List[ContractDependency]): String {
  var sb = "["
  var i = 0
  while i < deps.count {
    if i > 0 {
      sb = sb + ","
    }
    sb = sb + renderDependency(deps[i])
    i = i + 1
  }
  sb + "]"
}

/// Render a `Contract` as JSON.  For v3+ contracts, includes
/// dependencies and contractHash. Preserves `c.formatVersion`
/// so v1-v2 round-trips byte-stably.
@stable(since = "0.1")
pub func contractToJson(c: in Contract): String {
  var sb = "{\n"
  sb = sb + "  \"formatVersion\": " + toString(c.formatVersion) + ",\n"
  sb = sb + "  \"packageName\": \"" + escapeJson(c.packageName) + "\",\n"
  sb = sb + "  \"version\": \"" + escapeJson(c.version) + "\",\n"
  sb = sb + "  \"level\": \"" + escapeJson(c.level) + "\",\n"
  if c.purity != "" {
    sb = sb + "  \"purity\": \"" + escapeJson(c.purity) + "\",\n"
  }

  // v3: always emit contractHash and dependencies (even empty list) to match
  // the F# renderer's unconditional output — parsers expecting the key present
  // in v3 must not receive a missing field (#2719).
  if c.formatVersion >= 3 {
    sb = sb + "  \"contractHash\": \"" + escapeJson(c.contractHash) + "\",\n"
    sb = sb + "  \"dependencies\": " + renderDependencies(c.dependencies) + ",\n"
  }

  if c.imports.count > 0 {
    sb = sb + "  \"imports\": " + renderStringArray(c.imports) + ",\n"
    sb = sb + "  \"wholeImports\": " + renderStringArray(c.wholeImports) + ",\n"
    sb = sb + "  \"reexports\": " + renderStringArray(c.reexports) + ",\n"
    if c.selectedImports.count > 0 {
      sb = sb + "  \"selectedImports\": " + renderStringArray(c.selectedImports) + ",\n"
    }
  }

  sb = sb + "  \"decls\": [\n"
  var i = 0
  while i < c.decls.count {
    if i > 0 {
      sb = sb + ",\n"
    }
    sb = sb + "    " + renderDecl(c.decls[i], c.formatVersion)
    i = i + 1
  }
  sb + "\n  ]\n}\n"
}

// ─────────────────────────────────────────────────────────────────────────────
// §7. Build a Contract from a parsed SourceFile
// ─────────────────────────────────────────────────────────────────────────────
//
// Walks a `Lyric.Parser.SourceFile` and produces a `Contract` describing
// its public surface.  The contract is what gets serialised via
// `contractToJson` and embedded as the `Lyric.Contract` resource in
// every Lyric-emitted assembly.
//
// Mirrors `bootstrap/src/Lyric.Emitter/ContractMeta.fs::buildContract`,
// but only handles the decl kinds the bootstrap parser currently emits
// at the source level: records, functions, unions, enums, interfaces,
// opaques, distinct types, type aliases.  `pub`-only filter matches the
// F# convention; non-pub items don't surface in the contract.
//
// `repr` is the source-level shape that `synthesiseSource` re-emits
// during restored-dep loading: a parseable Lyric declaration that the
// type-checker can re-consume.  For the bootstrap, we hand-render each
// kind (proper formatter integration is a follow-up).
// True iff `vis` is `Some(VisPub(_))`.
func isPubVis(vis: in Option[Visibility]): Bool {
  var isPub = false
  match vis {
    case Some(v) -> {
      match v {
        case VisPub(_) -> {
          isPub = true
        }
        case VisInternal(_) -> ()
      }
    }
    case None -> ()
  }
  isPub
}

// Render a TypeExpr as a source-level string.  Coverage matches what
// the bootstrap parser accepts at the top level of a contract repr:
// every kind round-trips through `parse(synthesiseSource(...))`
// cleanly.
func renderTypeExpr(te: in TypeExpr): String {
  match te.kind {
    case TUnit -> "Unit"
    case TNever -> "Never"
    case TSelf -> "Self"
    case TRef(path) -> joinDots(path.segments)
    case TGenericApp(h, args) -> joinDots(h.segments) + "[" + renderTypeArgList(args) + "]"
    case TSlice(elem) -> "slice[" + renderTypeExpr(elem) + "]"
    case TNullable(inner) -> renderTypeExpr(inner) + "?"
    case TParen(inner) -> renderTypeExpr(inner)
    case TArray(size, elem) -> "array[" + renderTypeArg(size) + ", " + renderTypeExpr(elem) + "]"
    case TTuple(ts) -> "(" + renderTypeExprList(ts) + ")"
    case TFunction(ps, r) -> "(" + renderTypeExprList(ps) + ") -> " + renderTypeExpr(r)
    case TRefined(p, _) -> joinDots(p.segments)
    case TError -> "Unit"
  }
}

// Render a comma-separated TypeExpr list.
func renderTypeExprList(ts: in List[TypeExpr]): String {
  var s = ""
  var i = 0
  while i < ts.count {
    if i > 0 {
      s = s + ", "
    }
    s = s + renderTypeExpr(ts[i])
    i = i + 1
  }
  s
}

// Render one `TypeArg` (either a type or a value-level expression).
// Integer literals (`array[4, Byte]` form) render faithfully so the
// repr round-trips through the parser; non-literal value expressions
// (rare in public APIs since they require const-foldable inputs)
// fall back to a `0` placeholder that at least parses.
func renderTypeArg(a: in TypeArg): String {
  match a {
    case TAType(te) -> renderTypeExpr(te)
    case TAValue(e) -> renderConstExpr(e)
  }
}

// Render a value-level expression used as a generic argument.  Only
// integer literals are supported today (`array[N, T]` size); other
// forms fall back to `0`.
func renderConstExpr(e: in Expr): String {
  match e.kind {
    case ELiteral(lit) -> {
      match lit {
        case LInt(v, _, _) -> toString(v)
        case _ -> "0"
      }
    }
    case EPrefix(op, operand) -> match op { case PreNeg -> "-" + renderConstExpr(operand); case _ -> "0" }
    case _ -> "0"
  }
}

// Render a comma-separated TypeArg list.
func renderTypeArgList(args: in List[TypeArg]): String {
  var s = ""
  var i = 0
  while i < args.count {
    if i > 0 {
      s = s + ", "
    }
    s = s + renderTypeArg(args[i])
    i = i + 1
  }
  s
}

// Join dotted segments with ".".
func joinDots(segs: in List[String]): String {
  var s = ""
  var i = 0
  while i < segs.count {
    if i > 0 {
      s = s + "."
    }
    s = s + segs[i]
    i = i + 1
  }
  s
}

// Render one parameter as `<mode> <name>: <type>` (or just
// `<name>: <type>` when mode is the default `in` for safety: the
// bootstrap parser is happy with either form, and the contract
// surface is read-only anyway).
func renderParam(p: in Param): String {
  val modeStr = match p.mode { case PMIn -> "in "; case PMOut -> "out "; case PMInout -> "inout " }
  p.name + ": " + modeStr + renderTypeExpr(p.ty)
}

// The default thunks a package compiled (`Lyric.ContractElaborator.
// synthesizeDefaultThunks`, #7827): its dotted name and the thunks' names.
record DefaultThunks {
  pkg: String
  names: Map[String, Bool]
}

func defaultThunksOf(file: in SourceFile): DefaultThunks {
  val names: Map[String, Bool] = newMap()
  for it in file.items {
    match it.kind {
      case IFunc(fn) -> if fn.name.startsWith(defaultThunkPrefix()) and not names.containsKey(fn.name) {
        names.add(fn.name, true)
      }
      case _ -> ()
    }
  }
  DefaultThunks(pkg = joinDots(file.packageDecl.path.segments), names = names)
}

// The kind and owner a callable's default thunks are named under
// (`Lyric.Parser.defaultThunkName`).
record ThunkOwner {
  kind: DefaultThunkKind
  names: List[String]
}

func thunkOwner(kind: in DefaultThunkKind, name: in String): ThunkOwner {
  val names: List[String] = newList()
  names.add(name)
  ThunkOwner(kind = kind, names = names)
}

func functionThunkOwner(): ThunkOwner {
  val names: List[String] = newList()
  ThunkOwner(kind = DTFunction, names = names)
}

// The thunk a parameter's default was compiled into, if any.  Only a
// parameter that declares a default has one; a thunk named for a parameter
// that declares none would mean `defaultThunkName` maps two parameters to
// one name, an internal error rather than a default to render (#8097).
func paramThunk(
  params: in List[Param], i: in Int, dt: in DefaultThunks, owner: in ThunkOwner, callable: in String
): Option[String] {
  val thunk = defaultThunkName(owner.kind, owner.names, callable, params, params[i].name)
  if not dt.names.containsKey(thunk) {
    return None
  }
  match params[i].dflt {
    case Some(_) -> Some(value = thunk)
    case None -> panic(
      "internal compiler error: parameter '" + params[i].name + "' of '" + callable +
        "' declares no default, but the default thunk '" +
        thunk +
        "' is named for it (Lyric.Parser.defaultThunkName must be injective, #8097)"
    )
  }
}

// A callable's parameter list, each parameter with a default rendered as
// `name: mode Type = <Pkg>.<thunk>()`: the call to the thunk the package
// compiled the default into.  The default expression itself is written in
// the declaring package's scope and never leaves it; a consumer that leaves
// the argument out calls the thunk (#7827).  A parameter with no thunk (no
// default, or one whose type names a type parameter) renders without one.
func renderParamsWithDefaults(
  params: in List[Param], dt: in DefaultThunks, owner: in ThunkOwner, callable: in String
): String {
  var acc = ""
  var i = 0
  while i < params.count {
    if i > 0 {
      acc = acc + ", "
    }
    acc = acc + renderParam(params[i])
    match paramThunk(params, i, dt, owner, callable) {
      case Some(thunk) -> {
        acc = acc + " = " + dt.pkg + "." + thunk + "()"
      }
      case None -> match params[i].dflt {
        // A default with no thunk (its type names a type parameter or
        // `Self`) is still written, so a consumer that leaves the argument
        // out is told it cannot be used across the package boundary (#8076)
        // rather than that the parameter has no default.
        case Some(_) -> {
          acc = acc + " = " + dt.pkg + "." + unexportedDefaultThunkName() + "()"
        }
        case None -> ()
      }
    }
    i = i + 1
  }
  acc
}

// True when one of `params` has a default compiled into a thunk.
func anyParamHasThunk(params: in List[Param], dt: in DefaultThunks, owner: in ThunkOwner, callable: in String): Bool {
  var i = 0
  while i < params.count {
    match paramThunk(params, i, dt, owner, callable) {
      case Some(_) -> return true
      case None -> ()
    }
    i = i + 1
  }
  false
}

// Render one `GenericParam` as a source-level fragment:
// `GPType` → bare name; `GPValue` → `name: constraint`.
func renderGenericParam(gp: in GenericParam): String {
  match gp {
    case GPType(name, _) -> name
    case GPValue(name, constraint, _) -> name + ": " + renderTypeExpr(constraint)
  }
}

// Render `Option[GenericParams]` as `""` (absent) or `"[T, U: Int]"`
// (one or more params).  Empty `params` list also collapses to `""`
// so the head form stays `pub record Name { … }` rather than
// `pub record Name[] { … }`.
func renderGenerics(g: in Option[GenericParams]): String {
  match g {
    case None -> ""
    case Some(gp) -> {
      if gp.params.count == 0 {
        return ""
      }
      var s = "["
      var i = 0
      while i < gp.params.count {
        if i > 0 {
          s = s + ", "
        }
        s = s + renderGenericParam(gp.params[i])
        i = i + 1
      }
      s + "]"
    }
  }
}

// Render one record-body method (`func peek(self: in Counter): Int { … }`)
// as a bodyless head — mirrors `reprForFunc`'s "bodies are omitted from the
// repr itself" convention.  Record-body methods never take a `pub`
// modifier (the record's own `pub` covers the whole surface).  A restored
// consumer only needs the signature to build a MemberRef against the
// producer DLL's real compiled method (`Msil.Codegen.registerRestoredRecordMethod`);
// record-body methods ARE re-typechecked since #6487 (`checkRecordMemberBodies`
// walks `RMFunc` members), but `checkFunctionBody` skips a member whose body
// is `None` — the same rule that exempts interface/extern signatures — so a
// bodyless render round-trips cleanly with no T0114 risk.
func reprForRecordMethod(fn: in FunctionDecl, dt: in DefaultThunks, owner: in ThunkOwner): String {
  val params = renderParamsWithDefaults(fn.params, dt, owner, fn.name)
  val retStr = match fn.ret { case Some(t) -> ": " + renderTypeExpr(t); case None -> "" }
  val asyncPrefix = if fn.isAsync { "async " } else { "" }
  // `@pure` rides into the repr so a restored consumer's contract clauses
  // may call the method (T0133, #7383).
  val purePrefix = if hasPureAnnotation(fn.annotations) { "@pure " } else { "" }
  purePrefix + asyncPrefix + "func " + fn.name + renderGenerics(fn.generics) + "(" + params + ")" + retStr
}

// Build the `pub record Name[T] { field1: T1, field2: T2 }` repr for
// a record decl.  Records with no fields emit `pub record Name {}`.
//
// A field's default-value expression (`= expr`) is part of the repr —
// omitting it silently drops the field's optionality for every consumer
// that restores this record from a compiled DLL: the resynthesised
// `RecordDecl` re-parsed from the repr would carry `dflt = None` on every
// field, so a cross-package construction site that omits the field never
// finds a default to splice in (`fillCtorDefaultArgs` / its JVM analogue
// bail out), producing a `newobj`/constructor call with fewer arguments
// than the declared field count — an invalid MSIL program
// (`InvalidProgramException`, #5920) or a JVM constructor call that leaves
// the field at its JVM-default value (#5908).  Mirrors
// `reprForConfigField`'s identical `Fmt.exprInline` use for `config { }`
// field defaults.
//
// Record-body methods (`RMFunc`) are appended after the fields, one per
// line, as bodyless heads (`reprForRecordMethod`).  Before this, a plain
// method declared directly in a record's body (as opposed to a separate
// `impl I for R {}` binding) was DROPPED from the repr entirely — the
// restored-package round-trip carried no trace of it, so a consumer's call
// to it failed at runtime with "unsupported method" regardless of return
// type (#6440).  Omitted when there are no methods so the no-method repr
// stays byte-identical to the pre-fix form.
//
// `isExposed` bakes the `exposed` keyword into the repr's own head
// (`docs/grammar.ebnf` §3.4 accepts `pub exposed record Name { ... }` as a
// real, re-parseable item declaration) so a restored `exposed record`
// round-trips through the exact same `kind = "record"` contract-decl shape
// an ordinary record uses — no new JSON kind discriminator or boolean flag
// needed, since the repr text itself already carries the distinction
// (#6533; before this, `IExposedRec` items were never even reached by
// `buildContractFromFile`'s item match, so a downstream consumer's
// reference to the type failed T0020 "unknown name" before codegen ever
// ran).
func reprForRecord(decl: in RecordDecl, isExposed: in Bool, dt: in DefaultThunks): String {
  var fields = ""
  var i = 0
  var emittedAny = false
  while i < decl.members.count {
    match decl.members[i] {
      case RMField(f) -> {
        if emittedAny {
          fields = fields + ", "
        }
        val defStr = match f.dflt { case Some(e) -> " = " + Fmt.exprInline(0, e); case None -> "" }
        // A `var` field stays one: it can be written through, and it gives
        // the record identity (D157).
        val varStr = if f.isMutable { "var " } else { "" }
        fields = fields + varStr + f.name + ": " + renderTypeExpr(f.ty) + defStr
        emittedAny = true
      }
      case _ -> ()
    }
    i = i + 1
  }
  var methods = ""
  var mi = 0
  while mi < decl.members.count {
    match decl.members[mi] {
      case RMFunc(fn) -> {
        methods = methods + "\n  " + reprForRecordMethod(fn, dt, thunkOwner(DTRecordMethod, decl.name))
      }
      case _ -> ()
    }
    mi = mi + 1
  }
  var hasVarField = false
  for m in decl.members {
    match m {
      case RMField(fd) -> if fd.isMutable { hasVarField = true }
      case _ -> ()
    }
  }
  val exposedPrefix = if isExposed { "exposed " } else if decl.isRef or hasVarField { "ref " } else { "" }
  val head = "pub " + exposedPrefix + "record " + decl.name + renderGenerics(decl.generics) + " { " + fields
  if methods == "" {
    head + " }"
  } else {
    head + methods + "\n}"
  }
}

// Build the `pub func name(p1: T1, p2: T2): Ret` repr for a function.
// Bodies are omitted from the repr itself — the parser accepts a bodyless
// head (treated as abstract / extern-style by the typechecker), which is
// sufficient for the synth+typecheck round-trip the bridge does.  A
// GENERIC function's real body travels separately via `ContractDecl.body`
// (see `funcBodyText`/`funcDecl`) because a bodyless generic decl can be
// type-checked but never CALLED from a restored consumer: the self-hosted
// MSIL/JVM backends never emit a real generic-method (MVAR) body for a
// Lyric-level `[T]` function, so there is no cross-assembly MemberRef a
// consumer's call site could bind to (docs/59 FFI capability matrix).
//
// `async` must be carried into the repr (#6372): an `async func` compiles
// to a Task-returning kickoff method, never the bare declared return type.
// Every consumer that reconstructs this decl from `repr` — the restored-package
// synthesis path, which the release-install standard library uses for the
// declarations an interface does not carry — relies on the re-parsed `isAsync` flag
// to decide whether to Task-wrap the cross-assembly MemberRef signature
// (`Msil.Codegen.registerStdlibFunc`'s `isSm` computation in particular).
// Dropping the keyword here silently degrades every restored async
// function to a synchronous signature, producing a `MissingMethodException`
// at runtime against the real (Task-wrapped) compiled method.
func reprForFunc(fn: in FunctionDecl, dt: in DefaultThunks): String {
  val params = renderParamsWithDefaults(fn.params, dt, functionThunkOwner(), fn.name)
  val retStr = match fn.ret { case Some(t) -> ": " + renderTypeExpr(t); case None -> "" }
  val asyncPrefix = if fn.isAsync { "async " } else { "" }
  // `@io` rides in the repr so a restored consumer's signature carries it
  // and the layer rules see the call (D149).
  val ioPrefix = if hasAnnotationNamed(fn.annotations, "io") { "@io " } else { "" }
  ioPrefix + "pub " + asyncPrefix + "func " + fn.name + renderGenerics(fn.generics) + "(" + params + ")" + retStr +
    renderMarkerWhere(fn.whereClause)
}

// The `where` bounds of a generic function that name a built-in marker
// (`Add`, `Compare`, `Plain`, ...), as ` where T: Add + Sub`.  A consumer
// specialising the restored generic needs them: an operator on a bounded
// type parameter is lowered per specialisation (D224).  A bound naming an
// interface is left out, because the consumer's scope need not resolve the
// interface's bare name.
func renderMarkerWhere(wc: in Option[WhereClause]): String {
  match wc {
    case None -> ""
    case Some(w) -> {
      val kept: List[WhereBound] = newList()
      for b in w.bounds {
        val cs: List[ConstraintRef] = newList()
        for c in b.constraints {
          if c.head.segments.count == 1 and c.args.count == 0 and isBuiltinMarkerName(c.head.segments[0]) {
            cs.add(c)
          }
        }
        if cs.count > 0 {
          kept.add(WhereBound(name = b.name, constraints = cs, span = b.span))
        }
      }
      if kept.count == 0 {
        ""
      } else {
        " " + Fmt.whereClauseStr(Some(value = WhereClause(bounds = kept, span = w.span)))
      }
    }
  }
}

// Keep in sync with `isOperatorMarker` (mono.l), plus the non-operator markers.
pub func isBuiltinMarkerName(name: in String): Bool {
  name == "Add" or name == "Sub" or name == "Mul" or name == "Div" or name == "Mod" or name == "Compare" or
    name == "Equals" or
    name == "Hash" or
    name == "Default" or
    name == "Plain" or
    name == "Send"
}

func hasAnnotationNamed(anns: in List[Annotation], name: in String): Bool {
  for a in anns {
    if a.name.segments.count == 1 and a.name.segments[0] == name {
      return true
    }
  }
  false
}

// Render a generic function's body as re-parseable source text — one
// statement at a time via `Lyric.Fmt.stmtInline` for a block body, or the
// single expression via `Lyric.Fmt.exprInline` for an expression body.
// Mirrors `aspectBodyText`'s approach for `@inline_template` aspect
// advice.  Returns `None` when the function has no body at all (an
// `@axiom` signature — nothing to specialise from either way).
// The body is the post-`Lyric.Mono` AST, so it may hold block expressions
// (`EBlock`) from Mono's desugars; `Lyric.Fmt` prints those as an arrow-less
// `{ … }`, which `Lyric.RestoredPackages`' synthesised source decodes back
// into a block under its `@contract_source` annotation (#7755).
func funcBodyText(fn: in FunctionDecl): Option[String] {
  match fn.body {
    case None -> None
    case Some(fb) -> match fb {
      case FBExpr(e) -> Some(value = "= " + Fmt.exprInline(0, e))
      case FBBlock(b) -> {
        var body = ""
        var i = 0
        while i < b.statements.count {
          if i > 0 {
            // Match `Lyric.Fmt.blockInline`'s "; " join so the rendered
            // body re-parses as a valid multi-statement block.
            body = body + "; "
          }
          body = body + Fmt.stmtInline(b.statements[i])
          i = i + 1
        }
        Some(value = "{ " + body + " }")
      }
    }
  }
}

// True iff `anns` carries `@externTarget`: the function's body is a
// required-but-fake placeholder (`= ()`) — the BCL/JDK member named by the
// annotation is its real implementation, resolved by the FFI/auto-FFI
// codegen path (or, for a handful of kernel collection primitives, a
// compiler-recognised intrinsic keyed on the function's bare name —
// `newList`/`newMap`/`newSet`/`dictGetKeys`/`dictGetValues`).  Feeding that
// placeholder body into `Lyric.Mono` as if it were real Lyric source would
// have the monomorphizer synthesise a specialised copy whose body actually
// computes and returns `()`, silently discarding the FFI dispatch and
// producing a genuine return-type mismatch (a `Unit` value where the
// declared return type is a real BCL/JDK type) baked into working IL.
func hasExternTargetAnnotation(anns: in List[Annotation]): Bool {
  var i = 0
  while i < anns.count {
    val segs = anns[i].name.segments
    if segs.count > 0 and segs[segs.count - 1] == "externTarget" {
      return true
    }
    i = i + 1
  }
  false
}

func hasPureAnnotation(anns: in List[Annotation]): Bool {
  var i = 0
  while i < anns.count {
    val segs = anns[i].name.segments
    if segs.count == 1 and segs[0] == "pure" {
      return true
    }
    i = i + 1
  }
  false
}

// A `pub` generic with its calls to private generic helpers redirected to the carried copies
// (`Lyric.ContractElaborator.carryPrivateGenerics`); any other function as it is.
func carriedPubFunc(carried: in CarriedGenerics, f: in FunctionDecl): FunctionDecl {
  for c in carried.pubFuncs {
    if c.name == f.name {
      return c
    }
  }
  f
}

// Build the `ContractDecl` for a `func` item.  A GENERIC function also
// carries its real body (`funcBodyText`) so a restored consumer's
// `Lyric.Mono.monoFileWithImports` can specialise a call site into a
// concrete copy — the only way to call a Lyric-level generic function
// across a compiled-package boundary (see `reprForFunc`'s comment).
// Non-generic functions, and `@externTarget` FFI wrappers of any arity
// (`hasExternTargetAnnotation`), keep `body = None`: a non-generic function
// compiles to a genuine cross-assembly MemberRef, and an `@externTarget`
// wrapper's `= ()` body is a placeholder with no real Lyric semantics to
// specialise from — both cases call (or intrinsically inline) the real
// implementation directly, and neither needs its implementation
// reconstructed from source.
func funcDecl(
  fn: in FunctionDecl, vis: in Option[Visibility], dt: in DefaultThunks, carriedCopy: in Bool = false
): ContractDecl {
  val isGeneric = match fn.generics { case Some(_) -> true; case None -> false }
  val isExternWrapper = hasExternTargetAnnotation(fn.annotations)
  val bodyText = if (isGeneric or carriedCopy) and not isExternWrapper { funcBodyText(fn) } else { None }
  ContractDecl(
    kind = "func",
    name = fn.name,
    repr = reprForFunc(fn, dt),
    visibility = visibilityStr(vis),
    isPure = hasPureAnnotation(fn.annotations),
    stability = "",
    requiresClauses = newList(),
    ensuresClauses = newList(),
    body = bodyText,
    params = newList(),
    bmode = false
  )
}

// Build the `pub union Name { case A, case B(x: T) }` repr for a union.
func reprForUnion(decl: in UnionDecl): String {
  var cases = ""
  var i = 0
  while i < decl.cases.count {
    if i > 0 {
      cases = cases + ", "
    }
    val c = decl.cases[i]
    if c.fields.count == 0 {
      cases = cases + "case " + c.name
    } else {
      var fs = ""
      var j = 0
      while j < c.fields.count {
        if j > 0 {
          fs = fs + ", "
        }
        match c.fields[j] {
          case UFNamed(n, ty, _) -> {
            fs = fs + n + ": " + renderTypeExpr(ty)
          }
          case UFPos(ty, _) -> {
            fs = fs + renderTypeExpr(ty)
          }
        }
        j = j + 1
      }
      cases = cases + "case " + c.name + "(" + fs + ")"
    }
    i = i + 1
  }
  "pub union " + decl.name + renderGenerics(decl.generics) + " { " + cases + " }"
}

// Build the `pub enum Name { case A; case B; case C }` repr.  EnumDecls
// carry just case names in the bootstrap parser.  Each case must be
// prefixed with `case` so the synthesised source re-parses (the parser
// emits P0140 "expected 'case' to start an enum case" otherwise).
// Mirrors the F# writer `ContractMeta.fs::declOfItem` (IEnum branch).
func reprForEnum(decl: in EnumDecl): String {
  var cases = ""
  var i = 0
  while i < decl.cases.count {
    if i > 0 {
      cases = cases + "; "
    }
    cases = cases + "case " + decl.cases[i].name
    i = i + 1
  }
  "pub enum " + decl.name + " { " + cases + " }"
}

// A package-private protected type is an opaque anchor: its name can appear
// in a signature, but a consumer cannot construct it.
func reprForProtectedAnchor(decl: in ProtectedTypeDecl): String {
  "pub opaque type " + decl.name + renderGenerics(decl.generics)
}

// A `pub` protected type is exported with its constructor shape (the fields,
// with their types and defaults, in declaration order) and the signature of
// every `entry` and `func`, as bodyless heads.  Barriers, the invariant and
// the member bodies stay in the declaring package: the lock and the barrier
// wait run inside the compiled member, which a consumer only calls (#8261).
// A member's parameter default is carried as a call of the thunk the package
// compiled it into, as a record method's is (#7827).
func reprForProtected(decl: in ProtectedTypeDecl, dt: in DefaultThunks): String {
  val owner = thunkOwner(DTProtectedMember, decl.name)
  var body = ""
  for m in decl.members {
    match m {
      case PMField(pf) -> {
        val line = match pf {
          case PFVar(name, ty, init, _, _, _) -> "var " + name + ": " + renderTypeExpr(ty) + renderFieldInit(init)
          case PFLet(name, ty, init, _, _, _) -> "let " + name + ": " + renderTypeExpr(ty) + renderFieldInit(init)
          case PFImmutable(f) -> (if f.isMutable { "var " } else { "" }) + f.name + ": " + renderTypeExpr(f.ty) +
            renderFieldInit(f.dflt)
        }
        body = body + "\n  " + line
      }
      case PMEntry(ed) -> {
        val params = renderParamsWithDefaults(ed.params, dt, owner, ed.name)
        val retStr = match ed.ret { case Some(t) -> ": " + renderTypeExpr(t); case None -> "" }
        body = body + "\n  entry " + ed.name + "(" + params + ")" + retStr
      }
      case PMFunc(fn) -> {
        body = body + "\n  " + reprForRecordMethod(fn, dt, owner)
      }
      case PMInvariant(_) -> ()
    }
  }
  "pub protected type " + decl.name + renderGenerics(decl.generics) + " {" + body + "\n}"
}

func renderFieldInit(init: in Option[Expr]): String {
  match init {
    case Some(e) -> " = " + Fmt.exprInline(0, e)
    case None -> ""
  }
}

// Build the head-only `impl <Iface> for <Target> {}` repr for a restored
// impl block.  The empty body re-parses + re-typechecks in isolation; the
// consumer recovers the impl's method signatures from the package's already-
// emitted `interface` decl.  Returns `None` when the impl target's kind is
// neither `TRef` nor `TGenericApp` (e.g. a tuple or slice type — corner
// cases with no interface-binding relevance) so a malformed repr is never
// emitted.
//
// An impl method with a parameter default compiled into a thunk (#7827) is
// carried as a bodyless head (`func area(self: in Sq, scale: in Int =
// Pkg.<thunk>()): Int`), so a consumer's call on the concrete type takes the
// impl method's default, as it would within the package; with no such
// method the repr stays `impl I for T {}`, and the consumer reads the
// methods' signatures from the interface.  A generic impl exports no
// defaults (D168 item 4): the head renders without its type parameters, so
// its methods are never carried (#8099).
func reprForImplHead(decl: in ImplDecl, dt: in DefaultThunks): Option[String] {
  val targetName = implTargetSimpleName(decl)
  if Str.isEmpty(targetName) {
    return None
  }
  val ifaceName = joinDots(decl.iface.head.segments)
  if Str.isEmpty(ifaceName) {
    return None
  }
  val ownerNames: List[String] = newList()
  ownerNames.add(targetName)
  ownerNames.add(lastSegOf(decl.iface.head.segments))
  val owner = ThunkOwner(kind = DTImplMethod, names = ownerNames)
  var methods = ""
  val implMembers: List[ImplMember] = if implIsGeneric(decl) { newList() } else { decl.members }
  for m in implMembers {
    match m {
      case IMplFunc(fn) -> if anyParamHasThunk(fn.params, dt, owner, fn.name) {
        methods = methods + "\n  " + reprForRecordMethod(fn, dt, owner)
      }
      case IMplAssoc(_) -> ()
    }
  }
  if methods == "" {
    Some(value = "impl " + ifaceName + " for " + targetName + " {}")
  } else {
    Some(value = "impl " + ifaceName + " for " + targetName + " {" + methods + "\n}")
  }
}

// The contract-decl `name` for an impl: the simple target type name (the type
// whose method table the consumer needs to populate).
func implReprName(decl: in ImplDecl): String {
  val t = implTargetSimpleName(decl)
  if Str.isEmpty(t) {
    "__impl"
  } else {
    t
  }
}

// Extract the simple (last-segment) name of an impl's target type, or "" when
// the target is not a plain `TRef` / `TGenericApp` head.
func implTargetSimpleName(decl: in ImplDecl): String {
  match decl.target.kind {
    case TRef(path) -> lastSegOf(path.segments)
    case TGenericApp(h, _) -> lastSegOf(h.segments)
    case _ -> ""
  }
}

func lastSegOf(segs: in List[String]): String {
  if segs.count == 0 {
    ""
  } else {
    segs[segs.count - 1]
  }
}

func strListContains(list: in List[String], s: in String): Bool {
  var j = 0
  while j < list.count {
    if list[j] == s {
      return true
    }
    j = j + 1
  }
  false
}

// Build the `pub interface Name { ... }` repr with each abstract
// method signature.  Default-method bodies and associated types are
// elided (their full form requires walking ImplMember).
// A default method (`IMFunc`) is carried with its body, in the same inline
// form generic function bodies use, so it re-parses as a default rather
// than an abstract member: a consumer's `impl` may still omit it, and a
// call through the interface resolves (T0113 no longer exempts imported
// interfaces, #7575).
func reprForInterface(decl: in InterfaceDecl, dt: in DefaultThunks): String {
  var members = ""
  var i = 0
  while i < decl.members.count {
    match decl.members[i] {
      case IMSig(sig) -> {
        if Str.isNotEmpty(members) {
          members = members + "; "
        }
        members = members + reprForFunctionSig(sig, dt, thunkOwner(DTInterfaceMember, decl.name))
      }
      case IMFunc(fn) -> match funcBodyText(fn) {
        case Some(body) -> {
          if Str.isNotEmpty(members) {
            members = members + "; "
          }
          members = members + reprForRecordMethod(fn, dt, thunkOwner(DTInterfaceMember, decl.name)) + " " + body
        }
        case None -> ()
      }
      case _ -> ()
    }
    i = i + 1
  }
  "pub interface " + decl.name + renderGenerics(decl.generics) + " { " + members + " }"
}

// Render a FunctionSig (interface-method head form, no body).
// Carries `async` forward for the same reason `reprForFunc` does (#6372).
func reprForFunctionSig(sig: in FunctionSig, dt: in DefaultThunks, owner: in ThunkOwner): String {
  val params = renderParamsWithDefaults(sig.params, dt, owner, sig.name)
  val retStr = match sig.ret { case Some(t) -> ": " + renderTypeExpr(t); case None -> "" }
  val asyncPrefix = if sig.isAsync { "async " } else { "" }
  // `@pure` rides in the repr so a restored consumer's contract clause may
  // call the method through the interface (#7410).
  val pureAnn = if hasAnnotationNamed(sig.annotations, "pure") { "@pure " } else { "" }
  pureAnn + asyncPrefix + "func " + sig.name + renderGenerics(sig.generics) + "(" + params + ")" + retStr
}

// `pub type Name = <underlying>` for distinct types.  Renders the
// declared underlying type rather than guessing `Int`.
func reprForDistinct(decl: in DistinctTypeDecl): String {
  "pub type " + decl.name + renderGenerics(decl.generics) + " = " + renderTypeExpr(decl.underlying)
}

// `pub opaque type Name { f1: T1, ... }` — emits the structural
// payload so cross-package consumers see the same field set the
// emitter encoded.  Opaque types without a body emit
// `pub opaque type Name {}`.  Field defaults are rendered for the same
// reason as `reprForRecord`'s (#5908/#5920): dropping `= expr` here would
// silently make a restored opaque type's defaulted field required at
// every cross-package construction site (with no default expr to splice
// in at codegen time).
func reprForOpaque(decl: in OpaqueTypeDecl): String {
  var fields = ""
  var emittedAny = false
  var i = 0
  while i < decl.members.count {
    match decl.members[i] {
      case OMField(f) -> {
        if emittedAny {
          fields = fields + ", "
        }
        val defStr = match f.dflt { case Some(e) -> " = " + Fmt.exprInline(0, e); case None -> "" }
        // A `var` field stays one: it can be written through, and it gives
        // the record identity (D157).
        val varStr = if f.isMutable { "var " } else { "" }
        fields = fields + varStr + f.name + ": " + renderTypeExpr(f.ty) + defStr
        emittedAny = true
      }
      case _ -> ()
    }
    i = i + 1
  }
  "pub opaque type " + decl.name + renderGenerics(decl.generics) + " { " + fields + " }"
}

// `pub alias Name = <rhs>` — renders the actual aliased TypeExpr.
func reprForTypeAlias(decl: in TypeAliasDecl): String {
  "pub alias " + decl.name + renderGenerics(decl.generics) + " = " + renderTypeExpr(decl.rhs)
}

// `extern type Name[T] = "Clr.Fully.Qualified.Name"` — renders the CLR
// binding declaration so a cross-package consumer can resolve function
// signatures that reference this extern type.  Mirrors the F# writer's
// `IExternType _ -> true` visibility rule: all extern types are included
// regardless of `pub`, since they act as type anchors for any public
// function whose signature references them.
func reprForExternType(decl: in ExternTypeDecl): String {
  "extern type " + decl.name + renderGenerics(decl.generics) + " = \"" + decl.clrName + "\""
}

// True iff `anns` carries `@inline_template` (D047/D050): only C-mode
// aspect templates need their `around` body redistributed in the
// contract so a consumer's `aspect X from Pkg.Template { ... }` can
// resolve the template source from a restored dependency (#3543
// defect 4). Standard (non-template) aspects are woven in the
// declaring package only and never need to cross a DLL boundary.
func hasInlineTemplateAnnotation(anns: in List[Annotation]): Bool {
  var i = 0
  while i < anns.count {
    val segs = anns[i].name.segments
    if segs.count > 0 and segs[segs.count - 1] == "inline_template" {
      return true
    }
    i = i + 1
  }
  false
}

// Render one `config { }` field as `name: Type` / `name: Type = default`.
func reprForConfigField(f: in ConfigField): String {
  val defStr = match f.default { case Some(e) -> " = " + Fmt.exprInline(0, e); case None -> "" }
  f.name + ": " + renderTypeExpr(f.ty) + defStr
}

// Render an aspect's `config { }` fields as a comma-separated list.
func reprForConfigFields(fs: in List[ConfigField]): String {
  var s = ""
  var i = 0
  while i < fs.count {
    if i > 0 {
      s = s + ", "
    }
    s = s + reprForConfigField(fs[i])
    i = i + 1
  }
  s
}

// Build the `pub aspect Name { config { ... } around(args) -> ret {} }` repr
// for an `@inline_template` aspect — the signature-level shape (name,
// config surface, around binder names). The actual advice logic lives
// in the `body` field of the emitted `ContractDecl` (see `aspectBodyText`);
// `around(...)` still needs its own (empty) `{}` block here because
// `restored_packages.l::renderDecl` re-parses `repr` verbatim as a
// standalone item declaration, and `around(args) -> ret` with no block at
// all is not a valid aspect item on its own.
//
// Known gap: this repr does not encode `matches:` / `exceptNames` /
// `wraps` / `inside` — only the template's own name/config/around
// signature. A `from`-instance always supplies its own `matches:`, so
// this doesn't affect weaving, but it does mean `lyric public-api-diff`
// can't currently flag a library changing an *instantiation-form*
// aspect's predicates between versions (tracked in the follow-up work
// noted in docs/27 §6.2).
func reprForAspect(decl: in AspectDecl): String {
  val cfgStr = if decl.config.count > 0 { " config { " + reprForConfigFields(decl.config) + " }" } else { "" }
  val argsStr = match decl.around { case Some(a) -> a.argsName; case None -> "call" }
  val retStr = match decl.around {
    case Some(a) -> match a.retName { case Some(r) -> " -> " + r; case None -> "" }
    case None -> ""
  }
  "pub aspect " + decl.name + " {" + cfgStr + " around(" + argsStr + ")" + retStr + " {} }"
}

// Render an `@inline_template` aspect's `around` body as re-parseable
// source text, one statement at a time via `Lyric.Fmt.stmtInline` (the
// same inline statement printer `lyric fmt` uses).  This is the "raw
// template body" that a consuming package needs to weave a `from`-instance
// of the template (D047/D050/#3543).  The returned text is plain source —
// callers must route it through `escapeJson` (as `renderDecl` already does
// for every `ContractDecl.body`) before splicing it into JSON; embedding it
// unescaped would break on any quote, backslash, or newline the body
// contains (e.g. the string literals in `Auth.Aspects.ValidateKey`).
func aspectBodyText(decl: in AspectDecl): Option[String] {
  match decl.around {
    case None -> None
    case Some(a) -> {
      val stmts = a.body.statements
      var body = ""
      var i = 0
      while i < stmts.count {
        if i > 0 {
          // A block requires statement separators (`;` or a real
          // statement-end token); a bare space doesn't parse. Match
          // `Lyric.Fmt.blockInline`'s "; " join so the rendered body
          // re-parses as a valid multi-statement block.
          body = body + "; "
        }
        body = body + Fmt.stmtInline(stmts[i])
        i = i + 1
      }
      val retStr = match a.retName { case Some(r) -> " -> " + r; case None -> "" }
      Some(value = "around(" + a.argsName + ")" + retStr + " { " + body + " }")
    }
  }
}

// Construct a `ContractDecl` carrying a `body` (used for `@inline_template`
// aspects; every other decl kind passes `body = None` via `basicDecl`).
// `bmode` is `true` for a B'-mode template (`pub aspect` without
// `@inline_template`); `false` for a C-mode (`@inline_template`) aspect
// (docs/55).
func aspectDecl(
  name: in String, repr: in String, vis: in Option[Visibility], body: in Option[String], bmode: in Bool
): ContractDecl {
  ContractDecl(
    kind = "aspect",
    name = name,
    repr = repr,
    visibility = visibilityStr(vis),
    isPure = false,
    stability = "",
    requiresClauses = newList(),
    ensuresClauses = newList(),
    body = body,
    params = newList(),
    bmode = bmode
  )
}

// Convert an AST Visibility option to the JSON-visible string used by ContractDecl.
// "pub" for VisPub, "internal" for VisInternal, "" for None (package-private).
func visibilityStr(vis: in Option[Visibility]): String {
  match vis {
    case Some(v) -> match v { case VisPub(_) -> "pub"; case VisInternal(_) -> "internal" }
    case None -> ""
  }
}

// Construct a default ContractDecl with the given fields and everything else zeroed.
// Mirrors F# `ContractDecl.basic`.  `vis` is the raw AST visibility of the item so
// v3 emission carries the correct value (fixes #2728 — never hardcode "pub").
func basicDecl(kind: in String, name: in String, repr: in String, vis: in Option[Visibility]): ContractDecl {
  ContractDecl(
    kind = kind,
    name = name,
    repr = repr,
    visibility = visibilityStr(vis),
    isPure = false,
    stability = "",
    requiresClauses = newList(),
    ensuresClauses = newList(),
    body = None,
    params = newList(),
    bmode = false
  )
}

// True when `e` is a bare integer literal — the only initializer form the
// MSIL backend folds to a single `ldc.i4` and inlines at the use site
// (codegen `addPackageTokens` IConst/IVal).  Cross-package inlining of a
// module-level constant only carries this form; non-literal initializers
// are not compile-time foldable and fall outside the inlinable surface.
// A negated literal counts: the pipeline folds `-N` into one literal after
// mono (#7346), so the producer inlines it either way and the contract must
// carry it.
func isIntLiteralExpr(e: in Expr): Bool {
  match intLiteralValue(e) {
    case Some(v) -> fitsInt32(v) and not isWideULongLiteral(e)
    case None -> false
  }
}

// A `u64` literal from 2^63 to 2^64-1 is carried as its negative 64-bit
// pattern (#7839); `18446744073709551615u64` holds -1, which `fitsInt32`
// would otherwise admit and a consumer would inline as the `Int` -1.
func isWideULongLiteral(e: in Expr): Bool {
  match e.kind {
    case ELiteral(lit) -> match lit {
      case LInt(v, sfx, _) -> match sfx { case U64 -> v < 0i64; case _ -> false }
      case _ -> false
    }
    case EParen(inner) -> isWideULongLiteral(inner)
    case EPrefix(op, operand) -> match op { case PreNeg -> isWideULongLiteral(operand); case _ -> false }
    case _ -> false
  }
}

// The value of an integer literal, optionally negated, or None.
func intLiteralValue(e: in Expr): Option[Long] {
  match e.kind {
    case ELiteral(lit) -> match lit { case LInt(v, _, _) -> Some(value = v); case _ -> None }
    case EPrefix(op, operand) -> match op {
      case PreNeg -> match operand.kind {
        case ELiteral(lit) -> match lit {
          case LInt(v, _, _) -> Some(value = 0i64 - v)
          case _ -> None
        }
        case _ -> None
      }
      case _ -> None
    }
    case _ -> None
  }
}

// A consumer inlines a restored constant as an `Int` (`ldc.i4`), so only a
// value in `Int` range may cross the boundary that way. A wider literal
// (`pub val big: Long = -5000000000`) stays out of the contract: a consumer
// naming it fails to resolve instead of reading a truncated value (#7403).
func fitsInt32(v: in Long): Bool {
  v >= -2147483648i64 and v <= 2147483647i64
}

// Repr for a module-level `pub const`: `pub const NAME: TYPE = N`.  The
// value is part of the public ABI because consumers inline it at compile
// time, so it round-trips into the contract and the synthesised source.
func reprForConst(decl: in ConstDecl): String {
  "pub const " + decl.name + ": " + renderTypeExpr(decl.ty) + " = " + renderConstExpr(decl.init)
}

// Simple binding name of a `val` whose pattern is a plain binding, or "".
func bindingName(p: in Pattern): String {
  match p.kind {
    case PBinding(name, _) -> name
    case _ -> ""
  }
}

// The contract form of a `pub val` that is not an inlinable literal: `pub val NAME: T = panic("restored")`.  The consumer checks
// the name and type; the initialiser is a placeholder (`panic` is `Never`, so it fits every type) and the value is read from the
// producer's static field.  A `val` with no declared type or with annotations (`@asyncLocal`) is not exported.
func reprForRuntimeVal(decl: in ValDecl, annotations: in List[Annotation]): Option[String] {
  if annotations.count > 0 {
    return None
  }
  match decl.pattern.kind {
    case PBinding(name, _) -> match decl.ty {
      case Some(te) -> Some(
        value = "pub val " + name + ": " + renderTypeExpr(te) +
          " = panic(\"restored\")"
      )
      case None -> None
    }
    case _ -> None
  }
}

// Repr for an inlinable module-level `pub val` — a plain binding with an
// explicit type and an integer-literal initializer (`pub val NAME: TYPE =
// N`).  Returns None for destructuring patterns, missing type
// annotations, or non-literal inits: those are not compile-time inlinable
// (cross-package field access for runtime `val`s is separate work), so
// they stay out of the inlinable-constant contract surface.
func reprForInlinableVal(decl: in ValDecl): Option[String] {
  if not isIntLiteralExpr(decl.init) {
    return None
  }
  match decl.pattern.kind {
    case PBinding(name, _) -> match decl.ty {
      case Some(te) -> Some(
        value = "pub val " + name + ": " + renderTypeExpr(te) + " = " +
          renderConstExpr(decl.init)
      )
      case None -> None
    }
    case _ -> None
  }
}

// Find a single-segment file-level annotation by name.  Returns the
// first matching annotation (file-level `@axiom`, `@proof_required`,
// `@runtime_checked` are mutually exclusive in practice but we
// surface the first hit per the F# convention).
func findFileAnnotation(file: in SourceFile, name: in String): Option[Annotation] {
  val anns = file.fileAnnotations
  var i = 0
  while i < anns.count {
    val a = anns[i]
    if a.name.segments.count == 1 and a.name.segments[0] == name {
      return Some(value = a)
    }
    i = i + 1
  }
  None
}

// Inspect a `@proof_required(...)` annotation for one of the two
// recognised bare-identifier modifiers (`unsafe_blocks_allowed`,
// `checked_arithmetic`).  Returns "" when no recognised modifier
// is present.  Mirrors F# `levelOfFile`'s nested match.
func proofRequiredModifier(ann: in Annotation): String {
  var modifier = ""
  var i = 0
  while i < ann.args.count {
    if Str.isEmpty(modifier) {
      match ann.args[i] {
        case ABare(name, _) -> {
          modifier = name
        }
        case _ -> ()
      }
    }
    i = i + 1
  }
  modifier
}

/// The package class a file declares for `[layers]` (docs/65 §5, D149):
/// "pure" for a package-level `@pure`, "io" for `@io`, else "".  A file
/// carrying both is reported by `Lyric.Layers` (Y0009); here `@io` wins,
/// the conservative reading.
@stable(since = "0.7")
pub func purityOfFile(file: in SourceFile): String {
  match findFileAnnotation(file, "io") {
    case Some(_) -> "io"
    case None -> match findFileAnnotation(file, "pure") { case Some(_) -> "pure"; case None -> "" }
  }
}

/// Determine the verification level for a SourceFile from its file-
/// level annotations.  Mirrors `bootstrap/src/Lyric.Emitter/ContractMeta.fs::levelOfFile`:
/// `@axiom` wins → "axiom"; otherwise `@proof_required(modifier?)`
/// → "proof_required" or "proof_required(<modifier>)"; otherwise
/// "runtime_checked" (the default for both `@runtime_checked` and
/// unannotated files).
@stable(since = "0.1")
pub func levelOfFile(file: in SourceFile): String {
  match findFileAnnotation(file, "axiom") {
    case Some(_) -> "axiom"
    case None -> {
      match findFileAnnotation(file, "proof_required") {
        case Some(ann) -> {
          val m = proofRequiredModifier(ann)
          if m == "unsafe_blocks_allowed" {
            "proof_required(unsafe_blocks_allowed)"
          } else if m == "checked_arithmetic" {
            "proof_required(checked_arithmetic)"
          } else {
            "proof_required"
          }
        }
        case None -> "runtime_checked"
      }
    }
  }
}

/// Build a `Contract` from a parsed `SourceFile`.  Walks each
/// top-level item and emits a `ContractDecl` for every `pub` item
/// of a supported kind (record, func, union, enum, interface,
/// opaque, distinct, alias).  Non-pub items are filtered out.
///
/// `version` is the manifest-declared semver string for this
/// package — the bridge sources it from `Lyric.Manifest` when one
/// is available, and passes `"0.0.0"` for ad-hoc compiles where no
/// manifest is in scope.  `level` is computed from the source's
/// file-level annotations via `levelOfFile` so every emitted DLL
/// records its declared verification level accurately.
///
/// Used by the self-hosted MSIL bridge to build the `Lyric.Contract`
/// resource payload before assembly emission.
@stable(since = "0.1")
pub func buildContractFromFile(file: in SourceFile, version: in String): Contract {
  val decls: List[ContractDecl] = newList()
  val thunks = defaultThunksOf(file)

  // Pre-pass: collect names of all pub type-like items so impl-block
  // filtering can check whether the impl target is a public type.
  // Impl blocks whose target is a non-pub type (e.g. `impl MailSender for
  // NativeSender` where NativeSender is private) must be excluded: the
  // synthesised preamble won't declare the private type, causing T0010
  // "unknown type" during round-trip type-checking.
  val pubTypeNames: List[String] = newList()
  var pi = 0
  while pi < file.items.count {
    val pit = file.items[pi]
    if isPubVis(pit.visibility) {
      match pit.kind {
        case IRecord(r) -> pubTypeNames.add(r.name)
        case IExposedRec(r) -> pubTypeNames.add(r.name)
        case IUnion(u) -> pubTypeNames.add(u.name)
        case IEnum(e) -> pubTypeNames.add(e.name)
        case IInterface(ix) -> pubTypeNames.add(ix.name)
        case IDistinctType(d) -> pubTypeNames.add(d.name)
        case IOpaque(o) -> pubTypeNames.add(o.name)
        case IProtected(p) -> pubTypeNames.add(p.name)
        case IExternType(et) -> pubTypeNames.add(et.name)
        case _ -> ()
      }
    }
    pi = pi + 1
  }

  val carried = carryPrivateGenerics(file.items, joinDots(file.packageDecl.path.segments))
  var i = 0
  while i < file.items.count {
    val it = file.items[i]
    if isPubVis(it.visibility) {
      match it.kind {
        case IRecord(r) -> decls.add(
          basicDecl("record", r.name, reprForRecord(r, isExposed = false, dt = thunks), it.visibility)
        )
        case IExposedRec(r) -> decls.add(
          basicDecl("record", r.name, reprForRecord(r, isExposed = true, dt = thunks), it.visibility)
        )
        case IFunc(f) -> decls.add(funcDecl(carriedPubFunc(carried, f), it.visibility, thunks))
        case IUnion(u) -> decls.add(basicDecl("union", u.name, reprForUnion(u), it.visibility))
        case IEnum(e) -> decls.add(basicDecl("enum", e.name, reprForEnum(e), it.visibility))
        case IInterface(ix) -> decls.add(basicDecl("interface", ix.name, reprForInterface(ix, thunks), it.visibility))
        case IDistinctType(d) -> decls.add(basicDecl("distinct", d.name, reprForDistinct(d), it.visibility))
        case IOpaque(o) -> decls.add(basicDecl("opaque", o.name, reprForOpaque(o), it.visibility))
        case ITypeAlias(a) -> decls.add(basicDecl("alias", a.name, reprForTypeAlias(a), it.visibility))
        // Module-level compile-time constants whose value crosses package
        // boundaries by inlining (see codegen `addPackageTokens`).  A
        // consumer compiled separately (per-package emit) needs the value
        // from the producer's contract; carry it here.
        case IConst(c) -> {
          val inlinable = match intLiteralValue(c.init) {
            case Some(v) -> fitsInt32(v) and not isWideULongLiteral(c.init)
            case None -> true
          }
          if inlinable {
            decls.add(basicDecl("const", c.name, reprForConst(c), it.visibility))
          }
        }
        case IVal(v) -> match reprForInlinableVal(v) {
          case Some(repr) -> decls.add(basicDecl("val", bindingName(v.pattern), repr, it.visibility))
          // Any other typed `pub val` is read by a consumer as a static field of the package's class (D1534): the declaration carries
          // its name and type, and a placeholder initialiser that is never run.
          case None -> match reprForRuntimeVal(v, it.annotations) {
            case Some(repr) -> decls.add(
              basicDecl("val", bindingName(v.pattern), repr, it.visibility)
            )
            case None -> ()
          }
        }
        // Every `pub aspect` that carries an `around` body (i.e. a
        // library template, not a bare `matches:`-only consumer instance)
        // carries its advice into the contract, tagged C-mode
        // (`@inline_template`, see `hasInlineTemplateAnnotation`) or
        // B'-mode (docs/55) otherwise — a consuming package's
        // `from`-instance needs the body either way to resolve the
        // template from a restored dependency.  A non-`pub`/instance-only
        // aspect (`decl.around = None`) is woven where it's declared and
        // never needs redistribution.
        case IAspect(ad) -> {
          match ad.around {
            case Some(_) -> {
              val isCMode = hasInlineTemplateAnnotation(it.annotations)
              decls.add(aspectDecl(ad.name, reprForAspect(ad), it.visibility, aspectBodyText(ad), not isCMode))
            }
            case None -> ()
          }
        }
        case _ -> ()
      }
    }
    // `impl` blocks carry no visibility token (they are not pub/private), so
    // they sit outside the `isPubVis` guard above.  Only include impl blocks
    // whose target type is pub-declared: a private-target impl (e.g.
    // `impl MailSender for NativeSender`) would reference a type absent from
    // the synthesised preamble and cause T0010 during round-trip type-checking.
    // Extern types are always included regardless of visibility: they act as
    // type anchors for public function signatures, matching the F# writer's
    // `IExternType _ | IProtected _ -> true` visibility rule.
    match it.kind {
      case IImpl(idecl) -> {
        val targetName = implTargetSimpleName(idecl)
        if strListContains(pubTypeNames, targetName) {
          match reprForImplHead(idecl, thunks) {
            // impl blocks have no visibility keyword; use None (package-private string "")
            // which `renderDecl` omits for v1/v2.  For v3 the F# writer also uses "" here.
            case Some(repr) -> decls.add(basicDecl("impl", implReprName(idecl), repr, None))
            case None -> ()
          }
        }
      }
      // Protected types are emitted regardless of visibility: their name
      // can appear in a public signature (e.g. `pub func mk(): CbState`)
      // even when the type itself is package-private, so the synthesised
      // contract source must always declare the anchor.  Matches the F#
      // writer's `IExternType _ | IProtected _ -> true` visibility rule.
      case IProtected(p) -> if isPubVis(it.visibility) {
        decls.add(basicDecl("protected", p.name, reprForProtected(p, thunks), it.visibility))
      } else {
        decls.add(basicDecl("opaque", p.name, reprForProtectedAnchor(p), it.visibility))
      }
      case IExternType(et) -> {
        decls.add(basicDecl("extern_type", et.name, reprForExternType(et), it.visibility))
      }
      case _ -> ()
    }
    i = i + 1
  }
  // The private generics a `pub` generic reaches, under package-unique names, so a consumer's
  // monomorphiser can specialise the carried body (#8427).
  for pc in carried.privateCopies {
    decls.add(funcDecl(pc, Some(value = VisInternal(span = pc.span)), thunks, true))
  }
  Contract(
    packageName = joinDots(file.packageDecl.path.segments),
    version = version,
    level = levelOfFile(file),
    purity = purityOfFile(file),
    formatVersion = 2,
    decls = decls,
    dependencies = newList(),
    imports = contractImportsOf(file),
    wholeImports = contractWholeImportsOf(file),
    reexports = contractReexportsOf(file),
    selectedImports = contractSelectedImportsOf(file),
    contractHash = ""
  )
}

// The dotted paths of the packages `file` re-exports whole (`pub use P`).
func contractReexportsOf(file: in SourceFile): List[String] {
  val acc: List[String] = newList()
  for imp in file.imports {
    val whole = match imp.selector {
      case Some(_) -> false
      case None -> match imp.asAlias { case Some(_) -> false; case None -> true }
    }
    if imp.isPubUse and not imp.isExtern and whole {
      acc.add(joinDots(imp.path.segments))
    }
  }
  acc
}

// The dotted paths of the packages `file` imports whole.
func contractWholeImportsOf(file: in SourceFile): List[String] {
  val acc: List[String] = newList()
  var i = 0
  while i < file.imports.count {
    val imp = file.imports[i]
    val whole = match imp.selector {
      case Some(_) -> false
      case None -> match imp.asAlias { case Some(_) -> false; case None -> true }
    }
    if not imp.isExtern and whole {
      acc.add(joinDots(imp.path.segments))
    }
    i = i + 1
  }
  acc
}

// `<package>::<name>` for each name `file` imports selectively.
func contractSelectedImportsOf(file: in SourceFile): List[String] {
  val acc: List[String] = newList()
  var i = 0
  while i < file.imports.count {
    val imp = file.imports[i]
    if not imp.isExtern {
      match imp.selector {
        case Some(sel) -> {
          val items: List[ImportItem] = match sel {
            case ISGroup(group) -> group
            case ISSingle(one) -> {
              val single: List[ImportItem] = newList()
              single.add(one)
              single
            }
          }
          for item in items {
            // A renamed item (`P.{f as g}`) exposes no name of `P` bare; the
            // rewritten bodies the contract carries already spell it `P.f`,
            // as they do for an aliased import, so it is not recorded
            // (#7564).
            match item.asAlias {
              case Some(_) -> ()
              case None -> acc.add(joinDots(imp.path.segments) + "::" + item.name)
            }
          }
        }
        case None -> ()
      }
    }
    i = i + 1
  }
  acc
}

// The dotted paths of `file`'s package imports (`import extern` excluded).
func contractImportsOf(file: in SourceFile): List[String] {
  val acc: List[String] = newList()
  var i = 0
  while i < file.imports.count {
    val imp = file.imports[i]
    if not imp.isExtern {
      acc.add(joinDots(imp.path.segments))
    }
    i = i + 1
  }
  acc
}
