//! lyric/restored_packages.l — Lyric.RestoredPackages bootstrap package.
//!
//! Walks a restored-dependency DLL on disk and returns its embedded
//! `Lyric.Contract` surface(s) as structured artifacts the
//! self-hosted MSIL bridge will consume to resolve cross-package
//! references against compiled deps without re-parsing source.
//!
//! Mirrors `bootstrap/src/Lyric.Emitter/RestoredPackages.fs::loadRestoredPackage`:
//!
//!   * Single-package DLL (one `Lyric.Contract` resource) → one
//!     `RestoredArtifact` with `packageName` taken from the contract
//!     JSON's own `packageName` field (since the legacy resource is
//!     unnamed).
//!   * Project-as-DLL bundle (N `Lyric.Contract.<Pkg>` resources) →
//!     one artifact per resource, keyed by the suffix.
//!
//! Used by the bridge (Phase A.3.2+) to thread restored types and
//! functions into `CodegenCtx`'s symbol tables so a consumer package
//! importing a restored dep can resolve its `pub` surface without
//! the dep's source.
@runtime_checked
package Lyric.RestoredPackages

import Std.Core
import Std.Collections
import Std.File as File
import Std.String as Str
import Lyric.Lexer
import Lyric.Parser
import Lyric.ContractMeta as Meta
import Lyric.Iface.{Iface, decodeIface, declaredIfaceVersion, ifaceSelfHashProblem}
import Lyric.Symbols.{newDefPathInterner}

// ─────────────────────────────────────────────────────────────────────────────
// §1. Public types
// ─────────────────────────────────────────────────────────────────────────────
/// One restored package's externally-visible contract surface,
/// resolved from a compiled `.dll` on disk.
///
/// `dllPath` is the absolute path the DLL was loaded from — the
/// bridge uses it as the `AssemblyRef` target when emitting
/// cross-assembly `TypeRef` / `MemberRef` rows.  `contract` is the
/// fully-parsed `Lyric.ContractMeta.Contract` (records / functions /
/// unions etc. with their public signatures).
@stable(since = "0.1")
pub record RestoredArtifact {
  packageName: String
  version: String
  dllPath: String
  contract: Meta.Contract
}

/// Errors that surface from `loadRestoredPackage`.  Each carries
/// enough info to render a useful diagnostic at the caller's site.
@stable(since = "0.1")
pub union RestoredLoadError {
  /// The path provided doesn't exist on disk.
  case DllMissing(path: String)
  /// The DLL exists but doesn't carry any `Lyric.Contract` /
  /// `Lyric.Contract.<Pkg>` resource — likely a non-Lyric assembly
  /// or an older Lyric build that pre-dates the contract carrier.
  case NoContractResource(path: String)
  /// A `Lyric.Contract` resource is present but its JSON fails to
  /// parse (`Lyric.ContractMeta.parseFromJson` returned `None`).
  /// `pkgKey` is the resource's package-suffix ("" for the legacy
  /// single-package form).
  case MalformedContract(path: String, pkgKey: String)
  /// The import list recorded in the contract of package `pkgKey` does not parse.
  case MalformedImports(path: String, pkgKey: String, why: String)
  /// Package `pkgKey` has no package interface, or one older than `requiredInterfaceFormat` (I0014, D1565):
  /// `found` is the format it was written with, 0 when it has none.
  case OlderInterface(path: String, pkgKey: String, found: Int)
  /// An embedded package interface does not match its self-hash: the file is corrupted or was edited (I0013, D1558).
  case CorruptInterface(path: String, pkgKey: String, why: String)
}

/// Render a `RestoredLoadError` as a short single-line string for
/// CLI diagnostics / error propagation.
@stable(since = "0.1")
pub func errorMessage(e: in RestoredLoadError): String {
  match e {
    case DllMissing(p) -> "restored DLL not found: " + p
    case NoContractResource(p) -> "restored DLL has no Lyric.Contract resource (not a Lyric assembly?): " + p
    case MalformedContract(p, k) -> "restored DLL " + p + ": Lyric.Contract" +
      (if Str.isEmpty(k) { "" } else { "." + k }) +
      " resource is not valid JSON"
    case MalformedImports(p, k, why) -> "restored DLL " + p + ": the recorded imports of package '" + k +
      "' do not parse: " +
      why
    case OlderInterface(p, k, found) -> "I0014: " + p + ": built by an older lyric (interface format " +
      (if found == 0 { "none" } else { Str.fromInt(found) }) +
      ", need " +
      Str.fromInt(requiredInterfaceFormat) +
      "; package '" +
      k +
      "'); rebuild and republish it, then restore"
    case CorruptInterface(p, k, why) -> "I0013: restored DLL " + p + ": the interface of package '" + k +
      "' is corrupted or was edited (" +
      why +
      "); rebuild the package"
  }
}

/// The oldest package-interface format a consumer reads a library from (D1565): the first to record opaque field
/// layouts, the written `Self` of a member and the library templates.
pub val requiredInterfaceFormat: Int = 15

/// The first format that records a package's imports (D1572).
val importsInterfaceFormat: Int = 16

// ─────────────────────────────────────────────────────────────────────────────
// §2. Loader
// ─────────────────────────────────────────────────────────────────────────────
/// Load every `Lyric.Contract` / `Lyric.Contract.<Pkg>` resource
/// from `dllPath`, parse each into a `RestoredArtifact`, and return
/// the list.  Returns `Err(DllMissing)` when the file doesn't exist,
/// `Err(NoContractResource)` when the DLL has none of the expected
/// resources, and `Err(MalformedContract)` if any one resource
/// parses to None.
///
/// Single-package DLLs surface as a one-element list; project-as-DLL
/// bundles surface one artifact per package.
@stable(since = "0.1")
pub func loadRestoredPackage(dllPath: in String): Result[List[RestoredArtifact], RestoredLoadError] {
  // The pre-flight `fileExists` check carries a narrow TOCTOU window —
  // the file could be deleted between the check and the read — but
  // `readAllContractsFromFile` throws on a vanished file, which would
  // surface here as an unhandled exception.  Living with the race for
  // now because Lyric's `catch Exception` shape changes the try
  // expression's value in a way that requires inlining the rest of
  // the function into the success arm; tracked in #1255.
  if not File.fileExists(dllPath) {
    return Err(error = DllMissing(path = dllPath))
  }

  val entries = Meta.readAllContractsFromFile(dllPath)
  checkedArtifacts(dllPath, entries, Meta.readAllInterfacesFromFile(dllPath))
}

/// The artifacts `entries` describe, refused when an embedded interface is corrupt (I0013) or a package has no
/// interface of `requiredInterfaceFormat` or later (I0014).
func checkedArtifacts(
  path: in String, entries: in List[Meta.ContractEntry], interfaces: in List[Meta.InterfaceEntry]
): Result[List[RestoredArtifact], RestoredLoadError] {
  match corruptInterface(path, interfaces) {
    case Some(e) -> Err(error = e)
    case None -> match loadRestoredPackageFromEntries(path, entries) {
      case Err(e) -> Err(error = e)
      case Ok(artifacts) -> match olderInterface(path, artifacts, interfaces) {
        case Some(e) -> Err(error = e)
        case None -> withInterfaceImports(path, artifacts, interfaces)
      }
    }
  }
}

/// `artifacts` with the imports of each package read from its interface when that records them (format 16, D1572);
/// an older interface does not, and the contract metadata's stay.  Such an interface also records the package's version
/// (D1573), which replaces the contract's.
func withInterfaceImports(
  path: in String,
  artifacts: in List[RestoredArtifact],
  interfaces: in List[Meta.InterfaceEntry],
): Result[List[RestoredArtifact], RestoredLoadError] {
  val res: List[RestoredArtifact] = newList()
  for a in artifacts {
    match interfaceOf(a.packageName, interfaces) {
      case Some(bytes) -> {
        if interfaceVersion(bytes) < importsInterfaceFormat {
          res.add(a)
        } else {
          match decodeIface(bytes, newDefPathInterner()) {
            case Ok(i) -> res.add(withImports(a, i))
            case Err(why) -> return Err(error = CorruptInterface(path = path, pkgKey = a.packageName, why = why))
          }
        }
      }
      case None -> res.add(a)
    }
  }
  Ok(value = res)
}

func withImports(a: in RestoredArtifact, i: in Iface): RestoredArtifact {
  val contract = a.contract.copy(
    imports = i.imports,
    wholeImports = i.wholeImports,
    selectedImports = i.selectedImports
  )
  // The interface's version (D1573) is what a consumer records in its assembly references and `builtAgainst` entries.
  a.copy(contract = contract, version = i.header.packageVersion)
}

/// The interface of package `pkg` among `interfaces`; the legacy unnamed `Lyric.Interface` resource belongs to the
/// only package.
func interfaceOf(pkg: in String, interfaces: in List[Meta.InterfaceEntry]): Option[slice[Byte]] {
  for i in interfaces {
    if i.packageName == pkg or i.packageName == "" {
      return Some(value = i.bytes)
    }
  }
  None
}

func interfaceVersion(bytes: in slice[Byte]): Int {
  match declaredIfaceVersion(bytes) {
    case Some(v) -> v
    case None -> 0
  }
}

/// The first of `artifacts` whose package has no interface of the required format among `interfaces`.
func olderInterface(
  path: in String, artifacts: in List[RestoredArtifact], interfaces: in List[Meta.InterfaceEntry]
): Option[RestoredLoadError] {
  for a in artifacts {
    val found = match interfaceOf(a.packageName, interfaces) {
      case Some(bytes) -> interfaceVersion(bytes)
      case None -> 0
    }
    if found < requiredInterfaceFormat {
      return Some(value = OlderInterface(path = path, pkgKey = a.packageName, found = found))
    }
  }
  None
}

/// The first of `interfaces` (the embedded interfaces of the artifact at `path`) whose self-hash does not verify.
func corruptInterface(path: in String, interfaces: in List[Meta.InterfaceEntry]): Option[RestoredLoadError] {
  for i in interfaces {
    match ifaceSelfHashProblem(i.bytes) {
      case Some(why) -> return Some(value = CorruptInterface(path = path, pkgKey = i.packageName, why = why))
      case None -> ()
    }
  }
  None
}

/// Target-agnostic core of `loadRestoredPackage`: parse an already-obtained
/// list of `Lyric.ContractMeta.ContractEntry`s (the embedded per-package
/// contract JSON) into `RestoredArtifact`s.  `loadRestoredPackage` supplies
/// `entries` via the PE/CLI metadata reader (`Meta.readAllContractsFromFile`,
/// MSIL-only); a JVM restored dep reads its entries from a JAR's ZIP central
/// directory instead (`Meta.readAllContractsFromJarFile`, itself backed by
/// `Std.Zip`) and calls this function directly (see
/// `loadRestoredPackageJvm` below), so both backends share one parse-and-
/// validate path instead of duplicating it (#3094).
///
/// `path` is carried into every `RestoredArtifact`/error purely as a label —
/// a DLL path for the MSIL caller, a JAR path for the JVM caller.
@stable(since = "0.1")
pub func loadRestoredPackageFromEntries(
  path: in String, entries: in List[Meta.ContractEntry]
): Result[List[RestoredArtifact], RestoredLoadError] {
  if entries.count == 0 {
    return Err(error = NoContractResource(path = path))
  }

  val artifacts: List[RestoredArtifact] = newList()
  var i = 0
  while i < entries.count {
    val e = entries[i]
    match Meta.parseFromJson(e.json) {
      case None -> return Err(error = MalformedContract(path = path, pkgKey = e.packageName))
      case Some(c) -> {
        // For the legacy single-package form the resource name's
        // package suffix is "" — recover the canonical package name
        // from the contract JSON's own `packageName` field.  For
        // the project-as-DLL form, the resource-suffix name and
        // the contract's `packageName` should match; prefer the
        // contract's (it's the source of truth).
        val pkgName = if Str.isNotEmpty(c.packageName) { c.packageName } else { e.packageName }
        artifacts.add(RestoredArtifact(packageName = pkgName, version = c.version, dllPath = path, contract = c))
      }
    }
    i = i + 1
  }

  Ok(value = artifacts)
}

/// JAR-resident counterpart of `loadRestoredPackage` (#4994): identical
/// contract, identical artifact/error shapes — only the resource source
/// differs (`Lyric.ContractMeta.readAllContractsFromJarFile`'s ZIP
/// central-directory walk instead of the PE/CLI metadata reader).
@stable(since = "0.1")
pub func loadRestoredPackageJvm(jarPath: in String): Result[List[RestoredArtifact], RestoredLoadError] {
  if not File.fileExists(jarPath) {
    return Err(error = DllMissing(path = jarPath))
  }

  val entries = Meta.readAllContractsFromJarFile(jarPath)
  checkedArtifacts(jarPath, entries, Meta.readAllInterfacesFromJarFile(jarPath))
}

// ─────────────────────────────────────────────────────────────────────────────
// §3. Loaded artifacts
// ─────────────────────────────────────────────────────────────────────────────
/// One restored package as a build reads it.  `source` carries only the package declaration (with its `[layers]`
/// class) and, for a package shipped with this compiler, its recorded imports; the bridges fill in its items from
/// the package interface (D1565).
@stable(since = "0.7")
pub record LoadedArtifact {
  packageName: String
  version: String
  dllPath: String
  contract: Meta.Contract
  source: SourceFile
  /// Shipped with this compiler (read by `loadShippedArtifact`): a JVM build copies its JAR beside the output.
  shipped: Bool
}

/// `art`, a dependency of a build (from a registry, git or a path), ready to take its items from its interface.
@stable(since = "0.7")
pub func loadArtifact(art: in RestoredArtifact): Result[LoadedArtifact, RestoredLoadError] {
  loadedArtifact(art, "", false)
}

/// As `loadArtifact`, for an artifact shipped with this compiler (today the installed standard library), whose
/// recorded imports the consumer reads from `source` as well.
@stable(since = "0.7")
pub func loadShippedArtifact(art: in RestoredArtifact): Result[LoadedArtifact, RestoredLoadError] {
  loadedArtifact(art, renderContractImports(art.contract), true)
}

func loadedArtifact(
  art: in RestoredArtifact, imports: in String, shipped: in Bool
): Result[LoadedArtifact, RestoredLoadError] {
  // The package class rides along as its source annotation, so a restored package classifies for `[layers]` like
  // its source would.
  val classLine = if art.contract.purity == "" { "" } else { "@" + art.contract.purity + "\n" }
  val pr = parse(classLine + "package " + art.contract.packageName + "\n\n" + imports)
  if pr.diagnostics.count > 0 {
    return Err(error = MalformedImports(path = art.dllPath, pkgKey = art.packageName, why = pr.diagnostics[0].message))
  }
  Ok(
    value = LoadedArtifact(
      packageName = art.packageName,
      version = art.version,
      dllPath = art.dllPath,
      contract = art.contract,
      source = pr.file,
      shipped = shipped
    )
  )
}

// `import` lines for `contract`'s recorded whole and selective imports; a
// re-exported package is rendered `pub use`, so the reconstructed source
// passes on what the original did (D311).
// Selective entries are `<package>::<name>`, grouped per package in first-
// seen order; a package also imported whole needs no selective line.
func renderContractImports(contract: in Meta.Contract): String {
  var sb = ""
  var wi = 0
  while wi < contract.wholeImports.count {
    val pkg = contract.wholeImports[wi]
    val head = if contract.reexports.contains(pkg) { "pub use " } else { "import " }
    sb = sb + head + pkg + "\n"
    wi = wi + 1
  }
  val selPkgs: List[String] = newList()
  val selNames: List[String] = newList()
  var si = 0
  while si < contract.selectedImports.count {
    val entry = contract.selectedImports[si]
    val sep = Str.indexOfRaw(entry, "::")
    if sep > 0 {
      val pkg = Str.substring(entry, 0, sep)
      val name = Str.substring(entry, sep + 2, entry.length - sep - 2)
      if not contract.wholeImports.contains(pkg) and name.length > 0 {
        var k = 0
        var found = false
        while k < selPkgs.count and not found {
          if selPkgs[k] == pkg {
            selNames[k] = selNames[k] + ", " + name
            found = true
          }
          k = k + 1
        }
        if not found {
          selPkgs.add(pkg)
          selNames.add(name)
        }
      }
    }
    si = si + 1
  }
  var pi = 0
  while pi < selPkgs.count {
    sb = sb + "import " + selPkgs[pi] + ".{" + selNames[pi] + "}\n"
    pi = pi + 1
  }
  if sb.length > 0 {
    sb = sb + "\n"
  }
  sb
}
