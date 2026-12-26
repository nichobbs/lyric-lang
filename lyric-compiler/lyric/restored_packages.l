//! lyric/restored_packages.l — Lyric.RestoredPackages.
//!
//! Walks a restored-dependency assembly or JAR on disk and returns the package(s) it carries, read from their embedded
//! package interfaces (`Lyric.Interface.<Pkg>` resources, docs/70 §9.6, D1565): the bridges build the declarations from the
//! same interfaces.
//!
//!   * A single-package DLL carries one interface resource.
//!   * A project-as-DLL bundle carries one per package.
//!
//! A library built before the required interface format is refused (I0014); a corrupted or edited interface is refused
//! (I0013).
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
/// One package of a restored dependency, as its interface records it.
///
/// `dllPath` is the absolute path it was loaded from — the bridge uses it as the `AssemblyRef` target when emitting
/// cross-assembly `TypeRef` / `MemberRef` rows.  `purity` is the `[layers]` class the package declares (`pure`, `io` or
/// empty).  `imports`, `wholeImports`, `selectedImports` and `reexports` have the meaning `Lyric.Iface.Iface` gives them.
@stable(since = "0.1")
pub record RestoredArtifact {
  packageName: String
  version: String
  dllPath: String
  purity: String
  imports: List[String]
  wholeImports: List[String]
  selectedImports: List[String]
  reexports: List[String]
}

/// Errors that surface from `loadRestoredPackage`.  Each carries
/// enough info to render a useful diagnostic at the caller's site.
@stable(since = "0.1")
pub union RestoredLoadError {
  /// The path provided doesn't exist on disk.
  case DllMissing(path: String)
  /// The file carries no `Lyric.Interface` resource — likely not a Lyric library.
  case NoInterfaceResource(path: String)
  /// The import list recorded for package `pkgKey` does not parse.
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
    case NoInterfaceResource(p) -> "restored DLL has no Lyric.Interface resource (not a Lyric assembly?): " + p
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

/// The oldest package-interface format a consumer reads a library from (D1565): the first to record the package's
/// imports (D1572), so nothing a consumer needs is left in the contract metadata.
pub val requiredInterfaceFormat: Int = 16

// ─────────────────────────────────────────────────────────────────────────────
// §2. Loader
// ─────────────────────────────────────────────────────────────────────────────
/// Load every package of the assembly at `dllPath`, one `RestoredArtifact` for each embedded `Lyric.Interface` /
/// `Lyric.Interface.<Pkg>` resource.  Returns `Err(DllMissing)` when the file doesn't exist,
/// `Err(NoInterfaceResource)` when it has no interface and declares no package, `Err(OlderInterface)` when a package it
/// declares has no interface of `requiredInterfaceFormat` or later, and `Err(CorruptInterface)` when one fails its
/// self-hash.
@stable(since = "0.1")
pub func loadRestoredPackage(dllPath: in String): Result[List[RestoredArtifact], RestoredLoadError] {
  // The pre-flight `fileExists` check carries a narrow TOCTOU window —
  // the file could be deleted between the check and the read — but the
  // readers return empty lists on a vanished file, which surfaces as
  // `NoInterfaceResource`.
  if not File.fileExists(dllPath) {
    return Err(error = DllMissing(path = dllPath))
  }

  checkedArtifacts(
    dllPath,
    declaredPackages(Meta.readAllContractsFromFile(dllPath)),
    Meta.readAllInterfacesFromFile(dllPath)
  )
}

/// JAR-resident counterpart of `loadRestoredPackage` (#4994): same artifact and error shapes, read from the JAR's
/// `META-INF/lyric/` entries.
@stable(since = "0.1")
pub func loadRestoredPackageJvm(jarPath: in String): Result[List[RestoredArtifact], RestoredLoadError] {
  if not File.fileExists(jarPath) {
    return Err(error = DllMissing(path = jarPath))
  }

  checkedArtifacts(
    jarPath,
    declaredPackages(Meta.readAllContractsFromJarFile(jarPath)),
    Meta.readAllInterfacesFromJarFile(jarPath)
  )
}

/// The package names the contract metadata of a library names, so a package built without an interface is reported
/// (I0014) rather than left out.  A bare single-package resource names none ("").
func declaredPackages(entries: in List[Meta.ContractEntry]): List[String] {
  val names: List[String] = newList()
  for e in entries {
    names.add(e.packageName)
  }
  names
}

/// The artifacts `interfaces` describe, refused when an embedded interface is corrupt (I0013) or a package of `declared`
/// or of `interfaces` has no interface of `requiredInterfaceFormat` or later (I0014).
func checkedArtifacts(
  path: in String, declared: in List[String], interfaces: in List[Meta.InterfaceEntry]
): Result[List[RestoredArtifact], RestoredLoadError] {
  match corruptInterface(path, interfaces) {
    case Some(e) -> return Err(error = e)
    case None -> ()
  }
  if interfaces.count == 0 and declared.count == 0 {
    return Err(error = NoInterfaceResource(path = path))
  }
  for name in declared {
    if interfaceOf(name, interfaces).isNone {
      return Err(error = OlderInterface(path = path, pkgKey = name, found = 0))
    }
  }
  val artifacts: List[RestoredArtifact] = newList()
  for e in interfaces {
    val found = interfaceVersion(e.bytes)
    if found < requiredInterfaceFormat {
      return Err(error = OlderInterface(path = path, pkgKey = e.packageName, found = found))
    }
    match decodeIface(e.bytes, newDefPathInterner()) {
      case Err(why) -> return Err(error = CorruptInterface(path = path, pkgKey = e.packageName, why = why))
      case Ok(i) -> artifacts.add(artifactOfIface(path, i))
    }
  }
  Ok(value = artifacts)
}

func artifactOfIface(path: in String, i: in Iface): RestoredArtifact {
  val anns = i.header.consumerAnnotations
  // `@io` wins over `@pure` (`Lyric.Layers` reports the pair as Y0009).
  val purity = if anns.contains("io") { "io" } else if anns.contains("pure") { "pure" } else { "" }
  RestoredArtifact(
    packageName = i.header.pkg,
    version = i.header.packageVersion,
    dllPath = path,
    purity = purity,
    imports = i.imports,
    wholeImports = i.wholeImports,
    selectedImports = i.selectedImports,
    reexports = i.reexports
  )
}

/// The interface of package `pkg` among `interfaces`; a bare declared package or an unnamed interface resource belongs
/// to the only package.
func interfaceOf(pkg: in String, interfaces: in List[Meta.InterfaceEntry]): Option[slice[Byte]] {
  for i in interfaces {
    if i.packageName == pkg or i.packageName == "" or pkg == "" {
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
  purity: String
  imports: List[String]
  wholeImports: List[String]
  selectedImports: List[String]
  reexports: List[String]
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
  loadedArtifact(art, renderImports(art), true)
}

func loadedArtifact(
  art: in RestoredArtifact, imports: in String, shipped: in Bool
): Result[LoadedArtifact, RestoredLoadError] {
  // The package class rides along as its source annotation, so a restored package classifies for `[layers]` like
  // its source would.
  val classLine = if art.purity == "" { "" } else { "@" + art.purity + "\n" }
  val pr = parse(classLine + "package " + art.packageName + "\n\n" + imports)
  if pr.diagnostics.count > 0 {
    return Err(error = MalformedImports(path = art.dllPath, pkgKey = art.packageName, why = pr.diagnostics[0].message))
  }
  Ok(
    value = LoadedArtifact(
      packageName = art.packageName,
      version = art.version,
      dllPath = art.dllPath,
      purity = art.purity,
      imports = art.imports,
      wholeImports = art.wholeImports,
      selectedImports = art.selectedImports,
      reexports = art.reexports,
      source = pr.file,
      shipped = shipped
    )
  )
}

// `import` lines for `art`'s recorded whole and selective imports; a
// re-exported package is rendered `pub use`, so the reconstructed source
// passes on what the original did (D311).
// Selective entries are `<package>::<name>`, grouped per package in first-
// seen order; a package also imported whole needs no selective line.
func renderImports(art: in RestoredArtifact): String {
  var sb = ""
  var wi = 0
  while wi < art.wholeImports.count {
    val pkg = art.wholeImports[wi]
    val head = if art.reexports.contains(pkg) { "pub use " } else { "import " }
    sb = sb + head + pkg + "\n"
    wi = wi + 1
  }
  val selPkgs: List[String] = newList()
  val selNames: List[String] = newList()
  var si = 0
  while si < art.selectedImports.count {
    val entry = art.selectedImports[si]
    val sep = Str.indexOfRaw(entry, "::")
    if sep > 0 {
      val pkg = Str.substring(entry, 0, sep)
      val name = Str.substring(entry, sep + 2, entry.length - sep - 2)
      if not art.wholeImports.contains(pkg) and name.length > 0 {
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
