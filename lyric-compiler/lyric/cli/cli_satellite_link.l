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
import Lyric.Workspace as Ws
import Lyric.Satellites as Sat

// A registry package a project reaches, directly or through another registry package.
record RegistryPackage {
  name: String
  version: String
}

// `manifest` with the registry dependencies of the workspace, path and git dependencies it reaches added to its own:
// a native build compiles those from source and links their published libraries from satellites like its own.  The
// manifest's own declaration of a package wins; two versions reached only through source dependencies are B0076.
// A project that cannot target native is returned as it is.
func withSourceRegistryDeps(manifest: in Mf.Manifest, mfDir: in String): Result[Mf.Manifest, String] {
  if not Mf.packageSupportsTarget(manifest.packageSection, "native") {
    return Ok(value = manifest)
  }
  val deps: List[Mf.DependencyEntry] = newList()
  val declared: Map[String, Bool] = newMap()
  val versions: Map[String, String] = newMap()
  for dep in manifest.deps {
    deps.add(dep)
    declared[dep.name.toLower()] = true
  }
  val wsCtx: Option[Ws.WorkspaceContext] = Ws.findWorkspaceRoot(mfDir)
  val lf = lockFileOf(mfDir, wsCtx)
  val visited: List[String] = newList()
  visited.add(canonicalDir(mfDir))
  val queue: List[String] = newList()
  enqueueLocalDeps(manifest, mfDir, wsCtx, lf, visited, queue)
  var qi = 0
  while qi < queue.count {
    val depDir = queue[qi]
    qi += 1
    // A generator is built and run, not compiled into this build (D150).
    if isGeneratorDep(depDir) {
      continue
    }
    val depMf = match manifestAt(depDir) { case Some(m) -> m; case None -> continue }
    for dep in depMf.deps {
      match dep.source {
        case Registry(v) -> {
          val key = dep.name.toLower()
          if declared.containsKey(key) {
            continue
          }
          if not versions.containsKey(key) {
            versions[key] = v
            deps.add(dep)
          } else if versions[key] != v {
            return Err(
              error = "error[B0076]: '" + dep.name + "' is depended on at both " + versions[key] + " and " + v +
                "; declare it in [dependencies] to choose one"
            )
          }
        }
        case _ -> ()
      }
    }
    enqueueLocalDeps(depMf, depDir, wsCtx, lf, visited, queue)
  }
  Ok(value = manifest.copy(deps = deps))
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

/// The triple and settings of a native build that links satellites.
record SatelliteBuild {
  triple: String
  profile: String
  releaseContracts: String
  contracts: Bool
  cliFeatures: List[String]
  noDefaultFeatures: Bool
  /// What the build's manifests ask of each dependency (`collectDepRequirements`, D1655).
  requirements: Map[String, Mf.DepRequirement] = newMap()
}

/// What the satellites of a native build add to it.
record SatelliteLink {
  /// The variant directories holding the interfaces and archives.
  dirs: List[String]
  /// The Lyric packages taken prebuilt from them.
  packages: List[String]
  libDecls: List[NativeLibDecl]
}

// The settings this build gives the dependency `name` whose manifest is `dep`: the ones a source build would compile it
// with (docs/24 §2.3), plus the features and defines the build's manifests ask of it (D1655).  The root's explicit `--features` reach a dependency that declares a feature of that name;
// `--all-features` is scoped to the root manifest and reaches none.
func dependencySettings(name: in String, dep: in Option[Mf.Manifest], build: in SatelliteBuild): Sat.VariantSettings {
  val features: List[String] = newList()
  val defines: List[String] = newList()
  match dep {
    case Some(m) -> match m.features {
      case Some(fs) -> {
        if not build.noDefaultFeatures {
          for f in fs.defaults {
            features.add(f)
          }
        }
        for f in build.cliFeatures {
          if stringListContains(fs.declared, f) and not stringListContains(features, f) {
            features.add(f)
          }
        }
      }
      case None -> ()
    }
    case None -> ()
  }
  val key = registryRequirementKey(name)
  if build.requirements.containsKey(key) {
    val wanted = build.requirements[key]
    for f in wanted.features {
      if not stringListContains(features, f) {
        features.add(f)
      }
    }
    for d in wanted.defines {
      defines.add(d)
    }
  }
  Sat.VariantSettings(
    features = features,
    profile = build.profile,
    releaseContracts = build.releaseContracts,
    contracts = build.contracts,
    defines = defines
  )
}

func describeSettings(s: in Sat.VariantSettings): String {
  var features = ""
  for f in s.features {
    features = features + (if features.length > 0 { ", " } else { "" }) + f
  }
  var defines = ""
  for d in s.defines {
    defines = defines + (if defines.length > 0 { ", " } else { "" }) + d
  }
  "features [" + features + "], " + (if defines.length > 0 { "define [" + defines + "], " } else { "" }) + "profile " +
    s.profile +
    (if s.releaseContracts.length > 0 { ", release_contracts " + s.releaseContracts } else { "" }) +
    ", contracts " +
    (if s.contracts { "on" } else { "off" })
}

// The variant of each published library that `build` links.  Each satellite must be the one `lyric.lock` records
// (B0075) and present (B0074).
func linkSatellites(
  closure: in List[RegistryPackage], lf: in LF.LockFile, build: in SatelliteBuild
): Result[SatelliteLink, String] {
  val triple = build.triple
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
    val main = nugetPackageDir(pkg.name, pkg.version)
    // The index came from the main package, so its folder is known.
    val dep = match main { case Some(d) -> manifestAt(Path.join(d, Sat.satelliteTreeName())); case None -> None }
    if isNone(dep) {
      return Err(
        error = "error[B0073]: '" + pkg.name + "' " + pkg.version + " carries no readable " + Sat.satelliteTreeName() +
          "/lyric.toml"
      )
    }
    val wanted = dependencySettings(pkg.name, dep, build)
    val defaults: List[String] = newList()
    match dep {
      case Some(m) -> match m.features { case Some(fs) -> { for f in fs.defaults { defaults.add(f) } }; case None -> () }
      case None -> ()
    }
    val variant = match Sat.selectVariant(entry.variants, defaults, wanted) {
      case Some(v) -> v.name
      case None -> {
        var names = ""
        for v in entry.variants {
          names = names + (if names.length > 0 { ", " } else { "" }) + v.name
        }
        return Err(
          error = "error[B0077]: '" + pkg.name + "' " + pkg.version + " publishes no variant with " +
            describeSettings(wanted) +
            "; it publishes " +
            names
        )
      }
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
    match main {
      case Some(mainDir) -> match dep {
        case Some(mf) -> {
          for d in nativeLibDeclsOf(mf, mainDir) {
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

// `manifest` with the `[npm]` rows of the published libraries among `closureOf`'s registry dependencies added, as
// their `[native.libs]` travel (docs/76 §8.3): the project's own row of a package wins; two libraries asking for
// different ranges of one it does not declare is B0087.
pub func withLibraryNpm(manifest: in Mf.Manifest, closureOf: in Mf.Manifest): Result[Mf.Manifest, String] {
  val closure = match registryClosure(closureOf) { case Ok(c) -> c; case Err(why) -> return Err(error = why) }
  val merged: List[Mf.NpmEntry] = newList()
  val askedBy: Map[String, String] = newMap()
  val ranges: Map[String, String] = newMap()
  match manifest.npm {
    case Some(n) -> {
      for e in n.entries {
        merged.add(e)
        ranges[e.name] = e.version
      }
    }
    case None -> ()
  }
  var added = false
  for pkg in closure {
    val dir = match nugetPackageDir(pkg.name, pkg.version) { case Some(d) -> d; case None -> continue }
    val npm = match manifestAt(Path.join(dir, Sat.satelliteTreeName())) {
      case Some(m) -> match m.npm { case Some(n) -> n; case None -> continue }
      case None -> continue
    }
    for e in npm.entries {
      if not ranges.containsKey(e.name) {
        merged.add(e)
        ranges[e.name] = e.version
        askedBy[e.name] = pkg.name
        added = true
      } else if askedBy.containsKey(e.name) and ranges[e.name] != e.version {
        return Err(
          error = "error[B0087]: the published libraries '" + askedBy[e.name] + "' and '" + pkg.name +
            "' ask for different ranges of the NPM package '" +
            e.name +
            "' (" +
            ranges[e.name] +
            " and " +
            e.version +
            "); declare it in [npm] to choose one"
        )
      }
    }
  }
  if not added {
    return Ok(value = manifest)
  }
  val section = match manifest.npm {
    case Some(n) -> n.copy(entries = merged)
    case None -> Mf.NpmSection(entries = merged, registry = "")
  }
  Ok(value = manifest.copy(npm = Some(value = section)))
}

// What the satellites of `build` add to it.
func prepareSatellites(
  manifest: in Mf.Manifest, lf: in LF.LockFile, build: in SatelliteBuild
): Result[SatelliteLink, String] {
  val closure = match registryClosure(manifest) { case Ok(c) -> c; case Err(why) -> return Err(error = why) }
  linkSatellites(closure, lf, build)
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
  satelliteDepNames(manifest, lf).count > 0
}

// The registry dependencies of the project that are published native libraries.
func satelliteDepNames(manifest: in Mf.Manifest, lf: in LF.LockFile): List[String] {
  val names: List[String] = newList()
  for dep in manifest.deps {
    match dep.source {
      case Registry(_) -> if restoredSatellites(lf, dep.name) { names.add(dep.name) }
      case _ -> ()
    }
  }
  names
}

func restoredSatellites(lf: in LF.LockFile, name: in String): Bool {
  match LF.findPackage(lf, name) {
    case Some(p) -> p.satellites.count > 0
    case None -> false
  }
}
