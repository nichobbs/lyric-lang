//! cli_dep_requirements.l - the `features` and `define` keys of `[dependencies]` entries (D1655): what every manifest of
//! a build asks of each dependency, unioned, and the checks a build makes on them.  A source dependency is built with
//! the requested features; a published one must already have been built with what is asked.
package Lyric.Cli

import Std.Core
import Std.Collections
import Std.File as File
import Std.Path as Path
import Std.String as Str
import Std.Environment as Environment
import Lyric.Manifest as Mf
import Lyric.Workspace as Ws
import Lyric.Lockfile as LF
import Lyric.Emitter as Emitter
import Lyric.Satellites as Sat
import Lyric.Pack as Pack
import Lyric.Symbols
import Lyric.Iface
import Lyric.RestoredPackages as RP

/// The key of a source dependency's requirements: its directory, whatever name a manifest gives it.
func dirRequirementKey(depDir: in String): String {
  "dir:" + canonicalDir(depDir)
}

func registryRequirementKey(name: in String): String {
  "registry:" + name.toLower()
}

/// The features `requirements` asks of the dependency at `key`, after `cliFeatures`: what a source build of it enables.
func withRequestedFeatures(
  cliFeatures: in List[String], requirements: in Map[String, Mf.DepRequirement], key: in String
): List[String] {
  val features: List[String] = newList()
  for f in cliFeatures {
    features.add(f)
  }
  if requirements.containsKey(key) {
    for f in requirements[key].features {
      if not stringListContains(features, f) {
        features.add(f)
      }
    }
  }
  features
}

/// The `.nuspec` `<file>` line that ships `manifest` in its main package, so a consumer reads what it asks of its
/// dependencies (D1655); "" when it asks nothing.
pub func publishedManifestElement(manifest: in Mf.Manifest, mfPath: in String): String {
  var asks = false
  for dep in manifest.deps {
    if dep.features.count > 0 or dep.defines.count > 0 {
      asks = true
    }
  }
  if not asks {
    return ""
  }
  val absPath = if Path.isAbsolute(mfPath) { mfPath } else { Path.join(Environment.currentDirectory(), mfPath) }
  "    <file src=\"" + Pack.xmlEscape(absPath) + "\" target=\"" + Sat.publishedManifestDirName() + "/lyric.toml\" />\n"
}

// The manifest the main package of a published library ships, if any.
func publishedManifestOf(name: in String, version: in String): Option[Mf.Manifest] {
  match nugetPackageDir(name, version) {
    case Some(dir) -> match manifestAt(Path.join(dir, Sat.satelliteTreeName())) {
      case Some(m) -> Some(value = m)
      case None -> manifestAt(Path.join(dir, Sat.publishedManifestDirName()))
    }
    case None -> None
  }
}

// The key a dependency of the manifest in `dir` takes, or None when it names nothing that can be found.
func requirementKeyOf(
  dep: in Mf.DependencyEntry,
  dir: in String,
  wsCtx: in Option[Ws.WorkspaceContext],
  lf: in LF.LockFile,
): Option[String] {
  match dep.source {
    case Mf.DepSource.Registry(_) -> Some(value = registryRequirementKey(dep.name))
    case _ -> match linkedDepDir(dep, dir, wsCtx, lf) {
      case Some(depDir) -> Some(value = dirRequirementKey(depDir))
      case None -> None
    }
  }
}

// B0082 for a `define` on a source dependency, B0080 for a requested feature the dependency does not declare.
func checkSourceRequirements(
  manifest: in Mf.Manifest,
  requester: in String,
  dir: in String,
  wsCtx: in Option[Ws.WorkspaceContext],
  lf: in LF.LockFile,
): Result[Unit, String] {
  for dep in manifest.deps {
    val isRegistry = match dep.source { case Mf.DepSource.Registry(_) -> true; case _ -> false }
    if isRegistry or (dep.features.count == 0 and dep.defines.count == 0) {
      continue
    }
    if dep.defines.count > 0 {
      return Err(
        error = "error[B0082]: '" + requester + "' sets define on '" + dep.name +
          "', which is built from source: a source dependency takes its defines from its own [build.define]"
      )
    }
    match linkedDepDir(dep, dir, wsCtx, lf) {
      case Some(depDir) -> match manifestAt(depDir) {
        case Some(depMf) -> match unknownFeature(dep.features, depMf) {
          case Some(f) -> return Err(error = unknownFeatureMessage(requester, dep.name, f))
          case None -> ()
        }
        case None -> ()
      }
      case None -> ()
    }
  }
  Ok(value = ())
}

func unknownFeature(features: in List[String], depMf: in Mf.Manifest): Option[String] {
  for f in features {
    val declared = match depMf.features { case Some(fs) -> stringListContains(fs.declared, f); case None -> false }
    if not declared {
      return Some(value = f)
    }
  }
  None
}

func unknownFeatureMessage(requester: in String, dep: in String, feature: in String): String {
  "error[B0080]: '" + requester + "' asks for feature '" + feature + "' of '" + dep + "', which does not declare it"
}

/// What the manifests of a build ask of their dependencies, keyed by `dirRequirementKey` or `registryRequirementKey`:
/// the root manifest, every source dependency it reaches, and the manifests published libraries ship.
pub func collectDepRequirements(
  manifest: in Mf.Manifest, mfDir: in String, target: in Emitter.CompileTarget
): Result[Map[String, Mf.DepRequirement], String] {
  val requirements: Map[String, Mf.DepRequirement] = newMap()
  val wsCtx: Option[Ws.WorkspaceContext] = Ws.findWorkspaceRoot(mfDir)
  val lf = lockFileOf(mfDir, wsCtx)
  val registry: List[RegistryPackage] = newList()
  val seenRegistry: Map[String, Bool] = newMap()
  val visited: List[String] = newList()
  visited.add(canonicalDir(mfDir))
  val queueDirs: List[String] = newList()
  val queueManifests: List[Mf.Manifest] = newList()
  queueDirs.add(mfDir)
  queueManifests.add(manifest)
  var next = 0
  while next < queueDirs.count {
    val dir = queueDirs[next]
    val current = queueManifests[next]
    next += 1
    val requester = current.packageSection.name
    match checkSourceRequirements(current, requester, dir, wsCtx, lf) {
      case Err(why) -> return Err(error = why)
      case Ok(_) -> ()
    }
    match Mf.addDepRequirements(requirements, current.deps, requester, { d -> requirementKeyOf(d, dir, wsCtx, lf) }) {
      case Err(why) -> return Err(error = why)
      case Ok(_) -> ()
    }
    val closure = match registryClosure(current) { case Ok(c) -> c; case Err(why) -> return Err(error = why) }
    for pkg in closure {
      val id = pkg.name.toLower() + "@" + pkg.version
      if not seenRegistry.containsKey(id) {
        seenRegistry[id] = true
        registry.add(pkg)
      }
    }
    for dep in current.deps {
      match dep.source {
        case Mf.DepSource.Registry(_) -> ()
        case _ -> match linkedDepDir(dep, dir, wsCtx, lf) {
          case Some(depDir) -> {
            val canonical = canonicalDir(depDir)
            if not stringListContains(visited, canonical) {
              visited.add(canonical)
              match manifestAt(depDir) {
                case Some(m) -> if not isGeneratorDep(depDir) { queueDirs.add(depDir); queueManifests.add(m) }
                case None -> ()
              }
            }
          }
          case None -> ()
        }
      }
    }
  }
  for pkg in registry {
    match publishedManifestOf(pkg.name, pkg.version) {
      case Some(m) -> match Mf.addDepRequirements(requirements, m.deps, pkg.name + " " + pkg.version, registryKeyOfDep) {
        case Err(why) -> return Err(error = why)
        case Ok(_) -> ()
      }
      case None -> ()
    }
  }
  match checkPublishedRequirements(registry, requirements, target) {
    case Err(why) -> Err(error = why)
    case Ok(_) -> Ok(value = requirements)
  }
}

// Every dependency of a published library is a published package of that name, whatever form its manifest used.
func registryKeyOfDep(dep: in Mf.DependencyEntry): Option[String] {
  Some(value = registryRequirementKey(dep.name))
}

// Each published package asked for something: its declared features (B0080), and on dotnet and the JVM what it was
// built with (B0081).  A native build chooses the variant built with it instead (`linkSatellites`).
func checkPublishedRequirements(
  registry: in List[RegistryPackage],
  requirements: in Map[String, Mf.DepRequirement],
  target: in Emitter.CompileTarget,
): Result[Unit, String] {
  for pkg in registry {
    val key = registryRequirementKey(pkg.name)
    if not requirements.containsKey(key) {
      continue
    }
    val wanted = requirements[key]
    match publishedManifestOf(pkg.name, pkg.version) {
      case Some(m) -> match unknownFeature(wanted.features, m) {
        case Some(f) -> return Err(error = unknownFeatureMessage("the build", pkg.name, f))
        case None -> ()
      }
      case None -> ()
    }
    match target {
      case Emitter.Native -> ()
      case Emitter.Jvm -> return Err(
        error = "error[B0081]: '" + pkg.name + "' " + pkg.version + " cannot be checked for " +
          describeRequirement(wanted) +
          ": registry dependencies are built for .NET only, so there is no JVM build to have them"
      )
      case Emitter.Dotnet -> match checkPublishedBuild(pkg, wanted) {
        case Err(why) -> return Err(error = why)
        case Ok(_) -> ()
      }
    }
  }
  Ok(value = ())
}

func describeRequirement(wanted: in Mf.DepRequirement): String {
  var parts = ""
  for f in wanted.features {
    parts = parts + (if parts.length > 0 { ", " } else { "" }) + "feature " + f
  }
  for d in wanted.defines {
    parts = parts + (if parts.length > 0 { ", " } else { "" }) + "define " + d
  }
  parts
}

// B0081 unless the restored .NET build of `pkg` records every feature and define of `wanted`.
func checkPublishedBuild(pkg: in RegistryPackage, wanted: in Mf.DepRequirement): Result[Unit, String] {
  val prefix = "error[B0081]: '" + pkg.name + "' " + pkg.version
  val dir = match nugetPackageDir(pkg.name, pkg.version) {
    case Some(d) -> d
    case None -> return Err(error = prefix + " cannot be checked: the NuGet package folder is unknown")
  }
  val lib = Path.join(dir, "lib")
  val files = match File.listFilesRecursive(lib) {
    case Ok(f) -> f
    case Err(_) -> return Err(error = prefix + " is not restored; run `lyric restore`")
  }
  val features: List[String] = newList()
  val defines: List[String] = newList()
  var interfaces = 0
  for path in files.toArray() {
    if not Str.endsWith(path, ".dll") {
      continue
    }
    for entry in RP.readAllInterfacesFromFile(path) {
      match decodeIface(entry.bytes, newDefPathInterner()) {
        case Ok(i) -> {
          if i.header.formatVersion < 17 {
            return Err(
              error = prefix + " does not record the settings it was built with (interface format " +
                toString(i.header.formatVersion) +
                "), so " +
                describeRequirement(wanted) +
                " cannot be checked; use a release built by a newer compiler"
            )
          }
          interfaces += 1
          for f in i.header.features {
            features.add(f)
          }
          for d in i.header.defines {
            defines.add(d)
          }
        }
        case Err(why) -> return Err(error = prefix + " has an unreadable package interface: " + why)
      }
    }
  }
  if interfaces == 0 {
    return Err(error = prefix + " is not a Lyric library, so " + describeRequirement(wanted) + " cannot be checked")
  }
  var missing = ""
  for f in wanted.features {
    if not stringListContains(features, f) {
      missing = missing + (if missing.length > 0 { ", " } else { "" }) + "feature " + f
    }
  }
  for d in wanted.defines {
    if not stringListContains(defines, d) {
      missing = missing + (if missing.length > 0 { ", " } else { "" }) + "define " + d
    }
  }
  if missing.length > 0 {
    return Err(error = prefix + " was not built with " + missing)
  }
  Ok(value = ())
}
