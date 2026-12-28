//! cli_satellites.l - the satellite packages of a native library that `lyric publish` builds (docs/76 §8.1): the
//! host triple's archive sets in the two implicit variants, one package per triple, and the index in the main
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
  id: String
  nupkgPath: String
}

// The variants every library is published in (docs/76 §8.3).
func implicitVariants(): List[String] {
  val names: List[String] = newList()
  names.add("debug")
  names.add("release")
  names
}

// Builds the project's own packages into `dir` (docs/76 §2) with the settings of the variant `name`.
func buildVariant(
  manifest: in Mf.Manifest,
  mfPath: in String,
  mfText: in String,
  version: in String,
  name: in String,
  dir: in String,
): Bool {
  val noStrings: List[String] = newList()
  val profile = if name == "release" { ProfRelease } else { ProfDebug }
  val defines = withProfileDefine(noStrings, profile)
  val none: Option[ResolvedManifestDeps] = None
  val noOut: Option[String] = None
  val previous = Environment.getVarOrDefault("LYRIC_NATIVE_LIBRARY_DIR", "")
  Environment.setVar("LYRIC_NATIVE_LIBRARY_DIR", dir)
  val rc = buildProjectFromManifest(
    mfPath,
    mfText,
    manifest,
    noOut,
    Emitter.Native,
    noStrings,
    false,
    false,
    false,
    Some(value = version),
    none,
    defines,
    "",
    "",
    ""
  )
  Environment.setVar("LYRIC_NATIVE_LIBRARY_DIR", previous)
  rc == 0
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

// Builds every implicit variant for the host triple, packs the satellite and writes the index of the set into
// `outDir`.  Nothing is pushed.
func packSatellites(
  manifest: in Mf.Manifest,
  mfPath: in String,
  mfText: in String,
  version: in String,
  outDir: in String,
): Result[SatelliteSet, String] {
  val pkg = manifest.packageSection
  val mfDir = Path.dirname(mfPath)
  val triple = LlvmBridge.hostSatelliteTriple()
  val id = Sat.satellitePackageId(pkg.name, triple)
  val work = Path.join(Path.join(Path.join(mfDir, "obj"), "lyric-native"), version)
  val tree = Path.join(work, Sat.satelliteTreeName())
  val files: List[Sat.SatelliteFile] = newList()
  val variants: List[Sat.SatelliteVariant] = newList()
  for name in implicitVariants() {
    val dir = Path.join(tree, name)
    match emptyVariantDir(dir) {
      case Ok(_) -> ()
      case Err(why) -> return Err(error = why)
    }
    Console.println("publish: building the " + name + " variant for " + triple)
    if not buildVariant(manifest, mfPath, mfText, version, name, dir) {
      return Err(error = "building the " + name + " variant for " + triple + " failed")
    }
    val record = match variantContents(dir, name, files) { case Ok(r) -> r; case Err(why) -> return Err(error = why) }
    variants.add(
      Sat.SatelliteVariant(
        name = name,
        profile = name,
        nativeAbi = record.nativeAbi,
        rtAbi = record.rtAbi,
        llvmMajor = record.llvmMajor
      )
    )
  }
  val satellites: List[Sat.SatelliteEntry] = newList()
  satellites.add(Sat.SatelliteEntry(triple = triple, contentSha512 = Sat.contentSha512(files), variants = variants))
  val indexPath = Path.join(work, Sat.satelliteIndexName())
  match File.writeText(indexPath, Sat.renderSatelliteIndex(satellites)) {
    case Ok(_) -> ()
    case Err(e) -> return Err(error = "cannot write " + indexPath + ": " + IOError.message(e))
  }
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
  val absIndex = if Path.isAbsolute(indexPath) {
    indexPath
  } else {
    Path.join(Environment.currentDirectory(), indexPath)
  }
  val packages: List[PackedSatellite] = newList()
  packages.add(PackedSatellite(id = id, nupkgPath = nupkg))
  Ok(
    value = SatelliteSet(
      indexFileElement = "    <file src=\"" + Pack.xmlEscape(absIndex) + "\" target=\"" +
        Sat.satelliteTreeName() +
        "/" +
        Sat.satelliteIndexName() +
        "\" />\n",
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
  pushPackage(manifest, manifest.packageSection.name, version, main, registryUrl, apiKey, skipDuplicate)
}
