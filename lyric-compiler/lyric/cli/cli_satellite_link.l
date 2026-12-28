//! cli_satellite_link.l - what a `--target native` build links for its registry dependencies (docs/76 §8.2, §8.3):
//! the variant of each restored satellite, its interfaces and archives, and the C libraries its main package declares.
package Lyric.Cli

import Std.Core
import Std.Collections
import Std.File as File
import Std.String as Str
import Std.Path as Path
import Std.Errors
import Lyric.Manifest as Mf
import Lyric.Lockfile as LF
import Lyric.Satellites as Sat

// A registry package a project reaches, directly or through another registry package.
record RegistryPackage {
  name: String
  version: String
}

// The registry dependencies of `manifest` and, through the `.nuspec` of each restored one, theirs.  A version the
// manifest declares wins; two different ones reached only transitively are refused (B0076).
func registryClosure(manifest: in Mf.Manifest): Result[List[RegistryPackage], String] {
  val found: List[RegistryPackage] = newList()
  val versions: Map[String, String] = newMap()
  val declared: Map[String, Bool] = newMap()
  for dep in manifest.deps {
    match dep.source {
      case Registry(v) -> {
        found.add(RegistryPackage(name = dep.name, version = v))
        versions[dep.name.toLower()] = v
        declared[dep.name.toLower()] = true
      }
      case _ -> ()
    }
  }
  var next = 0
  while next < found.count {
    val at = found[next]
    next += 1
    val nuspec = match registryNuspec(at.name, at.version, false) { case Some(t) -> t; case None -> continue }
    for d in Mf.nuspecDependencies(nuspec) {
      val key = d.id.toLower()
      if versions.containsKey(key) {
        val v = versions[key]
        if v != d.version and not declared.containsKey(key) {
          return Err(
            error = "error[B0076]: '" + d.id + "' is depended on at both " + v + " and " + d.version +
              "; declare it in [dependencies] to choose one"
          )
        }
      } else {
        versions[key] = d.version
        found.add(RegistryPackage(name = d.id, version = d.version))
      }
    }
  }
  Ok(value = found)
}

/// What the satellites of a native build add to it.
record SatelliteLink {
  /// The variant directories holding the interfaces and archives.
  dirs: List[String]
  /// The Lyric packages taken prebuilt from them.
  packages: List[String]
  libDecls: List[NativeLibDecl]
}

// The variant of each published library a build for `triple` with the variant `variant` links.  Each satellite must
// be the one `lyric.lock` records (B0075) and present (B0074).
func linkSatellites(
  closure: in List[RegistryPackage], lf: in LF.LockFile, triple: in String, variant: in String
): Result[SatelliteLink, String] {
  val dirs: List[String] = newList()
  val packages: List[String] = newList()
  val libDecls: List[NativeLibDecl] = newList()
  for pkg in closure {
    val entries = match restoredSatelliteIndex(pkg.name, pkg.version) {
      case Ok(Some(e)) -> e
      case Ok(None) -> continue
      case Err(why) -> return Err(error = why)
    }
    val restoreHint = "; run `lyric restore --target native --triple " + triple + "`"
    var chosen: Option[Sat.SatelliteEntry] = None
    var published = ""
    for s in entries {
      published = published + (if published.length > 0 { ", " } else { "" }) + s.triple
      if s.triple == triple {
        chosen = Some(value = s)
      }
    }
    val entry = match chosen {
      case Some(e) -> e
      case None -> return Err(
        error = "error[B0074]: '" + pkg.name + "' " + pkg.version + " publishes no satellite for " + triple +
          "; it publishes " +
          published
      )
    }
    var locked: Option[String] = None
    match LF.findPackage(lf, pkg.name) {
      case Some(p) -> {
        for s in p.satellites {
          if s.triple == triple {
            locked = Some(value = s.contentSha512)
          }
        }
      }
      case None -> ()
    }
    match locked {
      case None -> return Err(
        error = "error[B0074]: lyric.lock has no satellite record of '" + pkg.name + "' for " + triple + restoreHint
      )
      case Some(sha) -> if sha != entry.contentSha512 {
        return Err(error = "error[B0075]: the satellite index of '" + pkg.name + "' does not match lyric.lock for " + triple)
      }
    }
    var offered = false
    var names = ""
    for v in entry.variants {
      names = names + (if names.length > 0 { ", " } else { "" }) + v.name
      if v.name == variant {
        offered = true
      }
    }
    if not offered {
      return Err(
        error = "error[B0077]: '" + pkg.name + "' " + pkg.version + " has no '" + variant +
          "' variant; it publishes " +
          names
      )
    }
    val id = Sat.satellitePackageId(pkg.name, triple)
    val satDir = match nugetPackageDir(id, pkg.version) {
      case Some(d) -> d
      case None -> return Err(error = "error[B0074]: the NuGet package folder is unknown for " + id)
    }
    if not File.dirExists(satDir) {
      return Err(error = "error[B0074]: the satellite " + id + " " + pkg.version + " is not restored" + restoreHint)
    }
    match verifySatellite(SatelliteRequest(library = pkg.name, version = pkg.version, id = id, contentSha512 = entry.contentSha512)) {
      case Ok(_) -> ()
      case Err(why) -> return Err(error = why)
    }
    val variantDir = Path.join(Path.join(satDir, Sat.satelliteTreeName()), variant)
    val files = match File.listFiles(variantDir) {
      case Ok(f) -> f
      case Err(e) -> return Err(error = "cannot read " + variantDir + ": " + IOError.message(e))
    }
    for f in files {
      val base = Path.basename(f)
      if Str.endsWith(base, ".lyri") {
        packages.add(Str.substring(base, 0, base.length - 5))
      }
    }
    dirs.add(variantDir)
    match nugetPackageDir(pkg.name, pkg.version) {
      case Some(main) -> match manifestAt(main) {
        case Some(mf) -> {
          for d in nativeLibDeclsOf(mf, main) {
            libDecls.add(d)
          }
        }
        case None -> ()
      }
      case None -> ()
    }
  }
  Ok(value = SatelliteLink(dirs = dirs, packages = packages, libDecls = libDecls))
}

// What the satellites of a build for `triple` with the variant `variant` add to it, after checking that the build's
// settings are ones a published variant was built with.
func prepareSatellites(
  manifest: in Mf.Manifest,
  lf: in LF.LockFile,
  triple: in String,
  variant: in String,
  cliFeatures: in List[String],
  noDefaultFeatures: in Bool,
  allFeatures: in Bool,
): Result[SatelliteLink, String] {
  val closure = match registryClosure(manifest) { case Ok(c) -> c; case Err(why) -> return Err(error = why) }
  match satelliteSettingsProblem(manifest, closure, lf, cliFeatures, noDefaultFeatures, allFeatures) {
    case Some(why) -> return Err(error = why)
    case None -> ()
  }
  linkSatellites(closure, lf, triple, variant)
}

// The value of `LYRIC_NATIVE_PREBUILT_DIR`, one directory per line, with `dirs` after those already in `previous`.
func withPrebuiltDirs(previous: in String, dirs: in List[String]): String {
  var joined = previous
  for d in dirs {
    joined = if joined.length > 0 { joined + "\n" + d } else { d }
  }
  joined
}

// Whether a registry dependency of the project is a published native library, as its lock records.
func hasSatelliteDeps(manifest: in Mf.Manifest, lf: in LF.LockFile): Bool {
  var any = false
  for dep in manifest.deps {
    match dep.source {
      case Registry(_) -> if restoredSatellites(lf, dep.name) { any = true }
      case _ -> ()
    }
  }
  any
}

// Why the settings of this build differ from those the implicit variants were published with (docs/76 §8.3).
func satelliteSettingsProblem(
  manifest: in Mf.Manifest,
  closure: in List[RegistryPackage],
  lf: in LF.LockFile,
  cliFeatures: in List[String],
  noDefaultFeatures: in Bool,
  allFeatures: in Bool,
): Option[String] {
  if match manifest.contracts { case Some(cs) -> not cs.enabled; case None -> false } {
    return Some(value = "error[B0077]: published variants are built with contracts; [contracts] disables them")
  }
  for pkg in closure {
    val dir = match nugetPackageDir(pkg.name, pkg.version) { case Some(d) -> d; case None -> continue }
    val dep = match manifestAt(dir) { case Some(m) -> m; case None -> continue }
    if restoredSatellites(lf, pkg.name) {
      match dep.features {
        case Some(fs) -> {
          if noDefaultFeatures and fs.defaults.count > 0 {
            return Some(
              value = "error[B0077]: '" + pkg.name + "' is published with its default features; " +
                "--no-default-features has no variant"
            )
          }
          if allFeatures and fs.declared.count > fs.defaults.count {
            return Some(value = "error[B0077]: '" + pkg.name + "' publishes no variant with all its features")
          }
          for f in cliFeatures {
            if stringListContains(fs.declared, f) and not stringListContains(fs.defaults, f) {
              return Some(value = "error[B0077]: '" + pkg.name + "' publishes no variant with the feature '" + f + "'")
            }
          }
        }
        case None -> ()
      }
    }
  }
  None
}

func restoredSatellites(lf: in LF.LockFile, name: in String): Bool {
  match LF.findPackage(lf, name) {
    case Some(p) -> p.satellites.count > 0
    case None -> false
  }
}
