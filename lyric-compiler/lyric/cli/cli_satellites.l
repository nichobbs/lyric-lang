//! cli_satellites.l - the satellite packages of a native library that `lyric publish` builds (docs/76 §8.1): one
//! package per published triple, holding that triple's archive sets in every variant, and the index in the main
//! package.
package Lyric.Cli

import Std.Core
import Std.Collections
import Std.Console as Console
import Std.File as File
import Std.String as Str
import Std.Path as Path
import Std.Environment as Environment
import Std.Errors
import Lyric.Manifest as Mf
import Lyric.Pack as Pack
import Lyric.Emitter as Emitter
import Lyric.LlvmBridge as LlvmBridge
import Lyric.LlvmPrebuilt as Prebuilt
import Lyric.Satellites as Sat

/// The internal switch that makes `lyric publish` build and push the satellites of a library that supports native.
/// It is off until `lyric restore` can fetch them (docs/76 N-P3).
val satellitesSwitch: String = "LYRIC_NATIVE_SATELLITES"

func satellitesRequested(pkg: in Mf.PackageSection): Bool {
  Environment.getVarOrDefault(satellitesSwitch, "") == "1" and Mf.packageSupportsTarget(pkg, "native")
}

/// The packed satellites of a publish, and the `<file>` element that puts the index in the main package.
record SatelliteSet {
  indexFileElement: String
  packages: List[PackedSatellite]
}

record PackedSatellite {
  triple: String
  id: String
  nupkgPath: String
  /// The content hash the index records, which the feed's copy must have (B0075).
  contentSha512: String
}

// The variants a library is published in (docs/76 §8.3): the implicit `debug` and `release` ones, then the declared.
func publishedVariants(manifest: in Mf.Manifest): Result[List[Mf.NativeVariant], String] {
  val variants: List[Mf.NativeVariant] = newList()
  for name in ["debug", "release"] {
    val noStrings: List[String] = newList()
    val noDefines: List[String] = newList()
    variants.add(
      Mf.NativeVariant(
        name = name,
        features = noStrings,
        defaultFeatures = true,
        defines = noDefines,
        profile = name,
        releaseContracts = "",
        contracts = None
      )
    )
  }
  val declared = match manifest.native {
    case Some(nc) -> nc.variants
    case None -> {
      val none: List[Mf.NativeVariant] = newList()
      none
    }
  }
  val known = match manifest.features {
    case Some(f) -> f.declared
    case None -> {
      val none: List[String] = newList()
      none
    }
  }
  for v in declared {
    for feature in v.features {
      if not stringListContains(known, feature) {
        return Err(error = "[native.variants." + v.name + "]: '" + feature + "' is not a feature in [features]")
      }
    }
    variants.add(v)
  }
  Ok(value = variants)
}

// Whether the package's contracts are checked in the variant `v`.
func variantContracts(manifest: in Mf.Manifest, v: in Mf.NativeVariant): Bool {
  match v.contracts {
    case Some(c) -> c
    case None -> match manifest.contracts { case Some(cs) -> cs.enabled; case None -> true }
  }
}

// Builds the project's own packages into `dir` (docs/76 §2) with the settings of the variant `variant`.
func buildVariant(
  manifest: in Mf.Manifest,
  mfPath: in String,
  mfText: in String,
  version: in String,
  triple: in String,
  variant: in Mf.NativeVariant,
  dir: in String,
): Bool {
  val profile = if variant.profile == "release" { ProfRelease } else { ProfDebug }
  val own: List[String] = newList()
  for d in variant.defines {
    own.add(d)
  }
  if variant.releaseContracts.length > 0 {
    own.add("release_contracts=" + variant.releaseContracts)
  }
  val defines = withProfileDefine(own, profile)
  val settings = manifest.copy(
    contracts = Some(value = Mf.ContractsSection(enabled = variantContracts(manifest, variant)))
  )
  val none: Option[ResolvedManifestDeps] = None
  val noOut: Option[String] = None
  val previous = Environment.getVarOrDefault("LYRIC_NATIVE_LIBRARY_DIR", "")
  Environment.setVar("LYRIC_NATIVE_LIBRARY_DIR", dir)
  val rc = buildProjectFromManifest(
    mfPath,
    mfText,
    settings,
    noOut,
    Emitter.Native,
    variant.features,
    not variant.defaultFeatures,
    false,
    false,
    Some(value = version),
    none,
    defines,
    triple,
    "",
    ""
  )
  Environment.setVar("LYRIC_NATIVE_LIBRARY_DIR", previous)
  rc == 0
}

/// What building a library for `triple` needs.  Only objects are compiled, so no SDK or system library of the target
/// is needed.
pub func tripleBuildRequirement(triple: in String): String {
  val backEnd = if Str.startsWith(triple, "aarch64-") {
    "AArch64"
  } else if Str.startsWith(triple, "wasm32-") {
    "WebAssembly"
  } else {
    "X86"
  }
  val archiver = if Str.contains(triple, "apple") { "llvm-ar (on macOS, Xcode's libtool)" } else { "llvm-ar" }
  "a clang with the " + backEnd + " back end (`clang --print-targets` lists them) and " + archiver
}

/// The `B0084` report of the triples in `failed`: what each needs, and the `publish_triples` line that keeps the ones
/// in `built`.
pub func unbuildableTriplesMessage(failed: in List[String], built: in List[String]): String {
  var lines = "error[B0084]: nothing was pushed: a satellite could not be built for"
  for t in failed {
    lines = lines + "\n  " + t + ": needs " + tripleBuildRequirement(t)
  }
  var quoted = ""
  val keep: List[String] = if built.count > 0 {
    built
  } else {
    val one: List[String] = newList()
    one.add("<a triple this machine can build>")
    one
  }
  for t in keep {
    quoted = quoted + (if quoted.length > 0 { ", " } else { "" }) + "\"" + t + "\""
  }
  lines +
    "\nThe build errors are above. To publish only what this machine can build, set in [native]:\n  publish_triples = [" +
    quoted +
    "]"
}

// `[native] publish_triples`, or every triple a satellite can be built for (docs/76 §8.1).
func publishedTriples(manifest: in Mf.Manifest): List[String] {
  match manifest.native {
    case Some(nc) -> if nc.publishTriples.count > 0 { nc.publishTriples } else { Mf.satelliteTriples() }
    case None -> Mf.satelliteTriples()
  }
}

// Creates `dir` with no files in it: a file left there by an earlier publish of the same version would be packed.
func emptyVariantDir(dir: in String): Result[Unit, String] {
  match File.createDir(dir) {
    case Ok(_) -> ()
    case Err(e) -> return Err(error = "cannot create " + dir + ": " + IOError.message(e))
  }
  val stale = match File.listFiles(dir) {
    case Ok(f) -> f
    case Err(e) -> return Err(error = "cannot read " + dir + ": " + IOError.message(e))
  }
  for f in stale {
    match File.deleteFile(f) {
      case Ok(_) -> ()
      case Err(e) -> return Err(error = "cannot delete " + f + ": " + IOError.message(e))
    }
  }
  Ok(value = ())
}

// The files of the variant directory `dir`, as they sit in a satellite, and the record of one of them.
func variantContents(
  dir: in String, name: in String, files: in List[Sat.SatelliteFile]
): Result[Prebuilt.NativeBuildRecord, String] {
  val listed = match File.listFiles(dir) {
    case Ok(f) -> f
    case Err(e) -> return Err(error = "cannot read " + dir + ": " + IOError.message(e))
  }
  var record: Option[Prebuilt.NativeBuildRecord] = None
  for f in listed {
    val base = Path.basename(f)
    val bytes = match File.readBytes(f) {
      case Ok(b) -> b
      case Err(e) -> return Err(error = "cannot read " + f + ": " + IOError.message(e))
    }
    files.add(Sat.SatelliteFile(path = Sat.satelliteTreeName() + "/" + name + "/" + base, sha512 = Sat.fileDigest(bytes)))
    if Str.endsWith(base, ".native.toml") {
      val text = match File.readText(f) {
        case Ok(t) -> t
        case Err(e) -> return Err(error = "cannot read " + f + ": " + IOError.message(e))
      }
      record = match Prebuilt.parseNativeRecord(text) {
        case Ok(r) -> Some(value = r)
        case Err(why) -> return Err(error = f + ": " + why)
      }
    }
  }
  match record {
    case Some(r) -> Ok(value = r)
    case None -> Err(error = "no package was built into " + dir)
  }
}

// Builds every variant of every published triple, packs one satellite per triple into `outDir` and writes the index
// of the set.  Nothing is pushed, so a triple or variant that cannot be built fails the publish before anything leaves.
func packSatellites(
  manifest: in Mf.Manifest,
  mfPath: in String,
  mfText: in String,
  version: in String,
  outDir: in String,
): Result[SatelliteSet, String] {
  val pkg = manifest.packageSection
  val mfDir = Path.dirname(mfPath)
  val work = Path.join(Path.join(Path.join(mfDir, "obj"), "lyric-native"), version)
  val declared = match publishedVariants(manifest) { case Ok(v) -> v; case Err(why) -> return Err(error = why) }
  val satellites: List[Sat.SatelliteEntry] = newList()
  val packages: List[PackedSatellite] = newList()
  // Every triple is tried, so one publish reports all that cannot be built.
  val built: List[String] = newList()
  val failed: List[String] = newList()
  for triple in publishedTriples(manifest) {
    val id = Sat.satellitePackageId(pkg.name, triple)
    val tree = Path.join(Path.join(work, triple), Sat.satelliteTreeName())
    val files: List[Sat.SatelliteFile] = newList()
    val variants: List[Sat.SatelliteVariant] = newList()
    var buildFailed = false
    for v in declared {
      if buildFailed {
        continue
      }
      val name = v.name
      val dir = Path.join(tree, name)
      match emptyVariantDir(dir) {
        case Ok(_) -> ()
        case Err(why) -> return Err(error = why)
      }
      Console.println("publish: building the " + name + " variant for " + triple)
      if not buildVariant(manifest, mfPath, mfText, version, triple, v, dir) {
        buildFailed = true
        continue
      }
      val record = match variantContents(dir, name, files) { case Ok(r) -> r; case Err(why) -> return Err(error = why) }
      variants.add(
        Sat.SatelliteVariant(
          name = name,
          profile = v.profile,
          nativeAbi = record.nativeAbi,
          rtAbi = record.rtAbi,
          llvmMajor = record.llvmMajor,
          features = v.features,
          defaultFeatures = v.defaultFeatures,
          defines = v.defines,
          releaseContracts = v.releaseContracts,
          contracts = variantContracts(manifest, v)
        )
      )
    }
    if buildFailed {
      failed.add(triple)
      continue
    }
    built.add(triple)
    val contentSha512 = Sat.contentSha512(files)
    satellites.add(Sat.SatelliteEntry(triple = triple, contentSha512 = contentSha512, variants = variants))
    val absTree = if Path.isAbsolute(tree) { tree } else { Path.join(Environment.currentDirectory(), tree) }
    val nuspec = buildSatelliteNuspec(id, version, pkg.authors, pkg.name, pkg.license, pkg.repository, absTree)
    val nupkg = match packPackage(id, mfDir, version, nuspec, outDir) {
      case Ok(p) -> p
      case Err(why) -> return Err(error = why)
    }
    val size = match File.readBytes(nupkg) {
      case Ok(b) -> b.length.toLong()
      case Err(e) -> return Err(error = "cannot read " + nupkg + ": " + IOError.message(e))
    }
    if size > Sat.maxSatelliteBytes() {
      return Err(
        error = "error[B0072]: the satellite " + id + " is " + size.toString() + " bytes, more than the " +
          Sat.maxSatelliteBytes().toString() +
          " byte package limit"
      )
    }
    packages.add(PackedSatellite(triple = triple, id = id, nupkgPath = nupkg, contentSha512 = contentSha512))
  }
  if failed.count > 0 {
    return Err(error = unbuildableTriplesMessage(failed, built))
  }
  val indexPath = Path.join(work, Sat.satelliteIndexName())
  match File.writeText(indexPath, Sat.renderSatelliteIndex(satellites)) {
    case Ok(_) -> ()
    case Err(e) -> return Err(error = "cannot write " + indexPath + ": " + IOError.message(e))
  }
  val absIndex = if Path.isAbsolute(indexPath) {
    indexPath
  } else {
    Path.join(Environment.currentDirectory(), indexPath)
  }
  // A consumer reads the library's features and `[native.libs]` from its manifest, shipped beside the index.
  val manifestPath = Path.join(work, "lyric.toml")
  match File.writeText(manifestPath, mfText) {
    case Ok(_) -> ()
    case Err(e) -> return Err(error = "cannot write " + manifestPath + ": " + IOError.message(e))
  }
  val absManifest = if Path.isAbsolute(manifestPath) {
    manifestPath
  } else {
    Path.join(Environment.currentDirectory(), manifestPath)
  }
  Ok(
    value = SatelliteSet(
      indexFileElement = "    <file src=\"" + Pack.xmlEscape(absIndex) + "\" target=\"" +
        Sat.satelliteTreeName() +
        "/" +
        Sat.satelliteIndexName() +
        "\" />\n" +
        "    <file src=\"" +
        Pack.xmlEscape(absManifest) +
        "\" target=\"" +
        Sat.satelliteTreeName() +
        "/lyric.toml\" />\n",
      packages = packages
    )
  )
}

/// The `.nuspec` of a satellite: the `lyric-native/` tree only, with no `lib/` folder and no dependencies.
pub func buildSatelliteNuspec(
  id: in String,
  version: in String,
  authors: in List[String],
  libraryName: in String,
  license: in String,
  repository: in Option[String],
  absTreeDir: in String,
): String {
  var nuspec = "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n"
  nuspec = nuspec + "<package>\n"
  nuspec = nuspec +
    nuspecMetadata(
      id,
      version,
      authors,
      "Native archives of " + libraryName + " for lyric restore",
      license,
      repository,
      Sat.satelliteTag(),
      ""
    )
  nuspec = nuspec + "  <files>\n"
  nuspec = nuspec + "    <file src=\"" + Pack.xmlEscape(Path.join(absTreeDir, "**")) + "\" target=\"" +
    Sat.satelliteTreeName() +
    "\" />\n"
  nuspec = nuspec + "  </files>\n"
  nuspec = nuspec + "</package>\n"
  nuspec
}

// Pushes the satellites first and the main package last: nothing refers to a satellite until the main package's
// index does (docs/76 §8.2).
func pushSatelliteSet(
  manifest: in Mf.Manifest,
  mfDir: in String,
  version: in String,
  nuspec: in String,
  outDir: in String,
  set: in SatelliteSet,
  registryUrl: in Option[String],
  apiKey: in Option[String],
  skipDuplicate: in Bool,
): Int {
  val main = match packPackage(manifest.packageSection.name, mfDir, version, nuspec, outDir) {
    case Ok(p) -> p
    case Err(why) -> {
      printErr("publish: " + why)
      return 1
    }
  }
  for s in set.packages {
    val rc = pushPackage(manifest, s.id, version, s.nupkgPath, registryUrl, apiKey, skipDuplicate)
    if rc != 0 {
      return rc
    }
  }
  // The index is the commit point, so it is pushed only once the feed serves what it lists (docs/76 §8.2).
  val entries: List[Sat.SatelliteEntry] = newList()
  for s in set.packages {
    val noVariants: List[Sat.SatelliteVariant] = newList()
    entries.add(Sat.SatelliteEntry(triple = s.triple, contentSha512 = s.contentSha512, variants = noVariants))
  }
  val work = Path.join(Path.join(mfDir, "obj"), "lyric-verify")
  removeWork(work)
  match verifyPublishedSatellites(pushRegistryOf(manifest, registryUrl), manifest.packageSection.name, version, entries, work) {
    case Ok(_) -> removeWork(work)
    case Err(why) -> {
      printErr("publish: " + why)
      printErr("publish: the main package was not pushed; rerun to check again, or publish a new version")
      return 1
    }
  }
  pushPackage(manifest, manifest.packageSection.name, version, main, registryUrl, apiKey, skipDuplicate)
}
