//! cli/workspace_builder.l — Build transitive workspace dependencies.
//!
//! When a project in a workspace declares a { workspace = true } dependency,
//! this module:
//! 1. Discovers the workspace root if it exists
//! 2. Resolves the dependency name to its directory
//! 3. Builds the dependency if its DLL is missing or stale
//! 4. Returns the built DLL path, plus the paths of all transitive deps
//!
//! collectTransitiveDepDlls walks a package's dependency tree and adds all
//! reachable dep DLL paths to a result list.  This ensures that synthesis
//! preambles include type declarations from transitive dependencies, fixing
//! T0010 errors on cross-DLL types in restored-package synthesis (issue #4517).
package Lyric.Cli

import Std.Core
import Std.Collections
import Std.Console as Console
import Std.File as File
import Std.Path as Path
import Std.String as Str
import Std.Environment as Environment
import Std.ProcessCapture as ProcessCapture
import Std.Errors
import Lyric.Manifest as Mf
import Lyric.Discovery as Disc
import Lyric.Workspace as Ws
import Lyric.Release as Release
import Lyric.Emitter as Emitter
import Lyric.Cfg as Cfg
import Lyric.Pipeline as Pipe
import Lyric.Parser as Parser
import Lyric.Generator as Generator
import Lyric.Lockfile as LF
import Lyric.RestoredPackages as RP

// ─────────────────────────────────────────────────────────────────────────────
// §1. Public API
// ─────────────────────────────────────────────────────────────────────────────
/// Resolve all { workspace = true } dependencies in a manifest, building them
/// as needed.  Returns (dllPaths, buildErrors, wsCtxOpt).
/// dllPaths is a list of "name\tdllPath" strings for all direct AND transitive
/// deps; buildErrors is True if any direct dep build failed; wsCtxOpt is the
/// discovered workspace context (None when not in a workspace).
///
/// `cliFeatures` / `noDefaultFeatures` are the ROOT build's explicit CLI
/// feature selection (`--features` / `--no-default-features`), forwarded
/// verbatim into every workspace dependency's own build (#5571).  Each
/// dependency then resolves its feature set exactly the way the root
/// package does: its own `[features].default` (unless the root passed
/// `--no-default-features`) plus the root's explicit `--features`, followed
/// by `resolveManifestFeatures`'s target normalization against the
/// dependency's own declared table — so a `--target jvm` build selects a
/// `default = ["dotnet"]` dependency's `@cfg(feature = "jvm")` kernel
/// instead of compiling the .NET kernel into JVM bytecode.  Before this,
/// the CONSUMER's fully-resolved active set was forced onto dependencies
/// (and the single-file build path dropped CLI feature flags entirely), so
/// the root manifest's `default = ["dotnet"]` leaked into every dependency
/// of a `--target jvm` build regardless of `--features`.
///
/// `--all-features` is deliberately NOT forwarded: its meaning — "every
/// feature THIS manifest declares" — is root-manifest-scoped and would
/// activate mutually-exclusive platform kernels in dependencies whose
/// feature tables the root knows nothing about.
pub func buildWorkspaceDeps(
  manifest: in Mf.Manifest,
  mfPath: in String,
  target: in Emitter.CompileTarget,
  cliFeatures: in List[String],
  noDefaultFeatures: in Bool,
  requirements: in Map[String, Mf.DepRequirement] = newMap(),
): (List[String], Bool, Option[Ws.WorkspaceContext]) {
  val result: List[String] = newList()
  var hadError = false

  // The workspace root, if any: a workspace dependency needs one, a git
  // dependency does not.
  val wsCtxOpt = Ws.findWorkspaceRoot(Path.dirname(mfPath))

  // The JVM bundled compile consumes cross-package code from SOURCE
  // (`depTemplateSrcs` + the stdlib-closure bundling model); nothing this
  // function returns for a workspace dep ever reaches
  // `EmitProjectRequest.restoredDllPaths` on Jvm (#6697 closed the one
  // caller — `resolveManifestDependencies`'s Path/NuGet branches — that
  // used to leak an existing `.dll` in there anyway). Building workspace
  // dep DLLs for a `--target jvm` consumer is therefore pure waste — and
  // actively harmful: the dep's `[project].output_assembly` names a `.dll`,
  // so the JVM dep build wrote a JAR to `bin/<name>.dll`, which the next
  // `--target dotnet` build of any consumer then failed to load as a
  // restored dep ("no Lyric.Interface resource") until the file was deleted
  // by hand (#5571).
  //
  // `--target native` has no restored-binary concept at all (#6809/#6818's
  // decision-log entry) — `Emitter.emitNativeProject` never consumes
  // `restoredDlls`/`depTemplateSrcs` either, so a workspace dep built here
  // for a native consumer is the same pure-waste JVM case, PLUS a real
  // crash risk: `buildWorkspaceDep` drives a genuine native compile of the
  // dependency's own source, and any not-yet-lowered construct in it
  // surfaces as an unhandled CLI panic rather than a clean diagnostic
  // (#6820) — worse than JVM's mere DLL/JAR-naming collision. Skip
  // unconditionally, matching Jvm: like Jvm, native compiles the
  // dependency's source into the consumer's own build instead (#7833).
  match target {
    case Emitter.Jvm -> {
      return (result, false, wsCtxOpt)
    }
    case Emitter.Native -> {
      return (result, false, wsCtxOpt)
    }
    case _ -> ()
  }

  val buildStack: List[String] = newList()
  val seen: List[String] = newList()
  val mfDir = Path.dirname(mfPath)
  val lf = lockFileOf(mfDir, wsCtxOpt)
  var di = 0
  while di < manifest.deps.count {
    val dep = manifest.deps[di]
    // A workspace dependency is a member of the workspace; a git dependency is
    // the checkout `lyric restore` recorded.  Both are built here like any
    // other local package, so a consumer links their DLLs (#9037).
    val isBuilt = match dep.source {
      case Mf.DepSource.Workspace(_) -> true
      case Mf.DepSource.Git(_, _, _, _) -> true
      case _ -> false
    }
    if isBuilt {
      val versionOpt: Option[String] = match dep.source { case Mf.DepSource.Workspace(v) -> v; case _ -> None }
      match linkedDepDir(dep, mfDir, wsCtxOpt, lf) {
        // A source generator is built and run by `resolveGenerators`, not
        // linked (D150).
        case Some(depDir) -> if not isGeneratorDep(depDir) {
          val buildResult = buildWorkspaceDep(
            dep.name,
            depDir,
            target,
            cliFeatures,
            noDefaultFeatures,
            versionOpt,
            buildStack,
            requirements
          )
          match buildResult {
            case Ok(dllPath) -> {
              if not stringListContains(seen, dep.name) {
                result.add(dep.name + "\t" + dllPath)
                seen.add(dep.name)
                collectTransitiveDepDlls(depDir, wsCtxOpt, lf, seen, result)
              }
            }
            case Err(msg) -> {
              printErr("build: dep '" + dep.name + "': " + msg)
              hadError = true
            }
          }
        }
        case None -> match dep.source {
          case Mf.DepSource.Git(_, _, _, _) -> {
            printErr("build: git dep '" + dep.name + "' is not restored; run `lyric restore`")
            hadError = true
          }
          // Outside a workspace there is nothing to resolve a workspace
          // dependency against; the build reports it where it is used.
          case _ -> match wsCtxOpt {
            case Some(_) -> {
              printErr("build: workspace dep '" + dep.name + "' not found; check workspace root and member list")
              hadError = true
            }
            case None -> ()
          }
        }
      }
    }
    di += 1
  };

  (result, hadError, wsCtxOpt)
}

// ─────────────────────────────────────────────────────────────────────────────
// §2. Private helpers
// ─────────────────────────────────────────────────────────────────────────────
func stringListContains(list: in List[String], s: in String): Bool {
  var i = 0
  while i < list.count {
    if list[i] == s {
      return true
    }
    i += 1
  }
  false
}

/// Read `tDepDir`'s manifest, infer its DLL's expected output path, and — if
/// that DLL already exists on disk — record `depName -> tDllPath` in
/// `result`/`seen` and recurse into `tDepDir`'s own transitive deps.  Shared
/// by both match arms of `collectTransitiveDepDlls` below: a `Workspace` dep
/// and a `Path` dep differ only in how `tDepDir` is derived, everything after
/// that (read manifest, infer DLL name, check existence, record, recurse) was
/// duplicated between the two arms before this was extracted (#4521).
func addTransitiveDepFromDir(
  tDepDir: in String,
  depName: in String,
  wsCtxOpt: in Option[Ws.WorkspaceContext],
  lf: in LF.LockFile,
  seen: in List[String],
  result: in List[String],
): Unit {
  if isGeneratorDep(tDepDir) {
    return
  }
  val tToml = Path.join(tDepDir, "lyric.toml")
  if File.fileExists(tToml) {
    match File.readText(tToml) {
      case Err(_) -> ()
      case Ok(tMfText) -> {
        match Mf.parseManifest(tMfText, tToml) {
          case Err(_) -> ()
          case Ok(tMf) -> {
            val dllName = match tMf.project {
              case Some(p) -> match p.outputAssembly { case Some(asm) -> asm; case None -> p.name + ".dll" }
              case None -> tMf.packageSection.name + ".dll"
            }
            val tDllPath = Path.join(Path.join(tDepDir, "bin"), dllName)
            if File.fileExists(tDllPath) {
              result.add(depName + "\t" + tDllPath)
              seen.add(depName)
              collectTransitiveDepDlls(tDepDir, wsCtxOpt, lf, seen, result)
            }
          }
        }
      }
    }
  }
}

/// Walk the dependency tree of the package at depDir, adding all transitive
/// dep DLL paths to result.  seen tracks dep names already added to prevent
/// duplicates and cycles.  wsCtxOpt resolves workspace-form deps.
/// Does not build anything — only traverses already-built packages.
pub func collectTransitiveDepDlls(
  depDir: in String,
  wsCtxOpt: in Option[Ws.WorkspaceContext],
  lf: in LF.LockFile,
  seen: in List[String],
  result: in List[String],
): Unit {
  val tomlPath = Path.join(depDir, "lyric.toml")
  if not File.fileExists(tomlPath) {
    return
  }
  match File.readText(tomlPath) {
    case Err(_) -> ()
    case Ok(mfText) -> {
      match Mf.parseManifest(mfText, tomlPath) {
        case Err(_) -> ()
        case Ok(mf) -> {
          var ti = 0
          while ti < mf.deps.count {
            val tdep = mf.deps[ti]
            if not stringListContains(seen, tdep.name) {
              match linkedDepDir(tdep, depDir, wsCtxOpt, lf) {
                case Some(tDepDir) -> addTransitiveDepFromDir(tDepDir, tdep.name, wsCtxOpt, lf, seen, result)
                case None -> ()
              }
            }
            ti += 1
          }
        }
      }
    }
  }
}

/// Adds the `[native.libs]` of the dependency in `depDir`, and of its own path and
/// workspace dependencies, to `decls` (D191).  A directory is read once.
func collectDepNativeLibs(
  depDir: in String,
  wsCtxOpt: in Option[Ws.WorkspaceContext],
  lf: in LF.LockFile,
  seenDirs: in List[String],
  decls: in List[NativeLibDecl],
): Unit {
  if stringListContains(seenDirs, depDir) {
    return
  }
  seenDirs.add(depDir)
  val tomlPath = Path.join(depDir, "lyric.toml")
  if not File.fileExists(tomlPath) {
    return
  }
  match File.readText(tomlPath) {
    case Err(_) -> ()
    case Ok(mfText) -> match Mf.parseManifest(mfText, tomlPath) {
      case Err(_) -> ()
      case Ok(mf) -> {
        for d in nativeLibDeclsOf(mf, depDir) {
          decls.add(d)
        }
        for tdep in mf.deps {
          match linkedDepDir(tdep, depDir, wsCtxOpt, lf) {
            case Some(subDir) -> collectDepNativeLibs(subDir, wsCtxOpt, lf, seenDirs, decls)
            case None -> ()
          }
        }
      }
    }
  }
}

/// Read the source files of a dependency's `[project.packages]` entry (a
/// single file, a `paths` list, or a directory of `.l` files, via
/// `Lyric.Discovery.projectEntryFiles`) into `srcList`/`pathList`.  Returns one
/// message per entry listing problem or unreadable file (#8248).
func readDepEntrySources(
  pkgEntry: in Mf.PackageEntry,
  depDir: in String,
  proj: in Mf.ProjectSection,
  srcList: in List[String],
  pathList: in List[String],
): List[String] {
  val errors: List[String] = newList()
  val entryFiles = Disc.projectEntryFiles(pkgEntry, depDir, proj)
  for problem in entryFiles.problems.toArray() {
    errors.add("package '" + pkgEntry.name + "': " + problem)
  }
  if entryFiles.emptyDir.length > 0 {
    errors.add("package '" + pkgEntry.name + "': no .l files found in " + entryFiles.emptyDir)
  }
  for srcPath in entryFiles.paths.toArray() {
    match File.readText(srcPath) {
      case Ok(srcText) -> {
        srcList.add(srcText)
        pathList.add(srcPath)
      }
      case Err(e) -> errors.add("cannot read source '" + srcPath + "': " + IOError.message(e))
    }
  }
  errors
}

/// Read every `[project.packages]` source file under `depDir`'s manifest and
/// append it to `depTemplatePkgsList` as a `ProjectPackage`, tagged with
/// `depName`.  Shared by `resolveManifestDependencies`'s workspace-dep branch
/// (a `path = "..."` dep has always inlined this same read-and-collect logic
/// directly; this extraction only exists so the workspace-dep branch doesn't
/// duplicate it a third time — see `cmdTestManifest`'s own copy in cli_test.l).
/// Read failures print a warning and are otherwise non-fatal: a workspace
/// dep's DLL-based restored-dependency resolution (dotnet) or the caller's own
/// unbuilt-dep diagnostics already cover the fatal cases; this is purely an
/// additive source of symbols/templates for cross-package resolution.
func collectDepTemplateSources(
  depDir: in String,
  depName: in String,
  depTemplatePkgsList: in List[Emitter.ProjectPackage],
  prebuiltDir: in String = "",
): Unit {
  val depToml = Path.join(depDir, "lyric.toml")
  match File.readText(depToml) {
    case Err(_) -> ()
    case Ok(depMfText) -> {
      match Mf.parseManifest(depMfText, depToml) {
        case Err(_) -> ()
        case Ok(depMf) -> {
          match depMf.project {
            case None -> ()
            case Some(proj) -> {
              var pki = 0
              while pki < proj.packages.count {
                val pkgEntry = proj.packages[pki]
                if isPrebuiltPackage(prebuiltDir, pkgEntry.name) {
                  depTemplatePkgsList.add(prebuiltProjectPackage(pkgEntry.name))
                  pki += 1
                  continue
                }
                val srcList: List[String] = newList()
                val pathList: List[String] = newList()
                for problem in readDepEntrySources(pkgEntry, depDir, proj, srcList, pathList).toArray() {
                  printErr("build: workspace dep '" + depName + "': " + problem)
                }
                if srcList.count > 0 {
                  depTemplatePkgsList.add(
                    Emitter.ProjectPackage(name = pkgEntry.name, sources = srcList, paths = pathList, nameFromManifest = true)
                  )
                }
                pki += 1
              }
            }
          }
        }
      }
    }
  }
}

/// Record the `@cfg` feature set every package of the dependency at `depDir`
/// is compiled with when its source is bundled into the consumer's build
/// (the JVM target, which has no restored form of a workspace or path
/// dependency): the dependency's own `[features]` resolution, composed the
/// way `buildWorkspaceDep` composes it for a separately built dependency
/// (#5571) — its defaults unless `noDefaultFeatures`, plus the root's
/// explicit `cliFeatures`, normalized to `target`.  Without it the
/// dependency was erased with the consumer's features, so a dependency whose
/// target kernels sit behind `@cfg(feature = "jvm")` lost them (#7378).
func collectDepPackageFeatures(
  depDir: in String,
  cliFeatures: in List[String],
  noDefaultFeatures: in Bool,
  target: in Emitter.CompileTarget,
  into: in List[Pipe.PackageFeatureSet],
  requirements: in Map[String, Mf.DepRequirement] = newMap(),
): Unit {
  val depToml = Path.join(depDir, "lyric.toml")
  match File.readText(depToml) {
    case Err(_) -> ()
    case Ok(depMfText) -> {
      match Mf.parseManifest(depMfText, depToml) {
        case Err(_) -> ()
        case Ok(depMf) -> {
          match depMf.project {
            case None -> ()
            case Some(proj) -> {
              val asked = withRequestedFeatures(cliFeatures, requirements, dirRequirementKey(depDir))
              val (active, declared) = resolveManifestFeatures(depMfText, depToml, asked, noDefaultFeatures, false, target)
              for pkgEntry in proj.packages {
                var known = false
                for existing in into {
                  if existing.packageName == pkgEntry.name {
                    known = true
                  }
                }
                if not known {
                  into.add(
                    Pipe.PackageFeatureSet(
                      packageName = pkgEntry.name,
                      version = depMf.packageSection.version,
                      active = active,
                      declared = declared
                    )
                  )
                }
              }
            }
          }
        }
      }
    }
  }
}

/// Collect the source packages, and their feature sets, of every workspace
/// and path dependency `manifest` reaches transitively whose packages are not
/// in `pkgs` yet.  The JVM and native targets have no restored form of a
/// workspace or path dependency, so a build compiles each one from source —
/// its dependencies' dependencies included, or a call from `lyric-web` into
/// `lyric-resilience` has nothing to resolve against in a `lyric-ui` build
/// (#7378, #7833).  Registry and git dependencies have no local manifest and
/// are not walked; on native, where nothing else can supply them, each one a
/// walked dependency declares is reported, and the result is true.
func collectTransitiveDepSources(
  manifest: in Mf.Manifest,
  mfDir: in String,
  cliFeatures: in List[String],
  noDefaultFeatures: in Bool,
  target: in Emitter.CompileTarget,
  pkgs: in List[Emitter.ProjectPackage],
  features: in List[Pipe.PackageFeatureSet],
  linksSatellites: in Bool,
  requirements: in Map[String, Mf.DepRequirement] = newMap(),
): Bool {
  var unsupported = false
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
    if isGeneratorDep(depDir) {
      // A generator's own dependencies are the generator's business: it is
      // built and run, not compiled into this build (D150).
      continue
    }
    val depToml = Path.join(depDir, "lyric.toml")
    match File.readText(depToml) {
      case Err(_) -> ()
      case Ok(depText) -> match Mf.parseManifest(depText, depToml) {
        case Err(_) -> ()
        case Ok(depMf) -> {
          val collected = match depMf.project {
            case Some(proj) -> {
              var any = false
              for pe in proj.packages {
                for have in pkgs {
                  if have.name == pe.name {
                    any = true
                  }
                }
              }
              any
            }
            case None -> true
          }
          if not collected {
            collectDepTemplateSources(depDir, depMf.packageSection.name, pkgs, nativePrebuiltDirFor(target))
            collectDepPackageFeatures(depDir, cliFeatures, noDefaultFeatures, target, features, requirements)
          }
          if targetIsNative(target) and nativeUnsupportedDeps(depMf, lf, linksSatellites) {
            unsupported = true
          }
          enqueueLocalDeps(depMf, depDir, wsCtx, lf, visited, queue)
        }
      }
    }
  }
  unsupported
}

// `[nuget]` and `[maven]` name .NET and JVM libraries, which a native build
// has no way to link; a manifest that targets several platforms may still
// declare them, so this is a warning.
func warnNativeIgnoresHostTables(mf: in Mf.Manifest): Unit {
  match mf.nuget {
    case Some(n) -> if n.entries.count > 0 {
      printErr(
        "build: warning: the [nuget] packages in this manifest are .NET libraries; a --target native build does not link them"
      )
    }
    case None -> ()
  }
  match mf.maven {
    case Some(m) -> if m.entries.count > 0 {
      printErr(
        "build: warning: the [maven] artifacts in this manifest are JVM libraries; a --target native build does not link them"
      )
    }
    case None -> ()
  }
}

// Reports each registry dependency, and each git dependency not restored,
// that `mf` declares, which `--target native` cannot compile; true if there
// was one.
func nativeUnsupportedDeps(mf: in Mf.Manifest, lf: in LF.LockFile, linksSatellites: in Bool): Bool {
  var any = false
  for dep in mf.deps {
    // `Std` is the standard library, which a native build always compiles
    // from its own sources; a manifest may still declare it.
    if dep.name == "Std" or Str.startsWith(dep.name, "Std.") {
      continue
    }
    match dep.source {
      // A published native library is linked from its satellite, which only a build links.
      case Mf.DepSource.Registry(_) -> if not (linksSatellites and restoredSatellites(lf, dep.name)) {
        printErr(nativeUnsupportedDepMessage(dep.name, "registry"))
        any = true
      }
      // A restored git dependency is a source checkout, compiled like a path
      // dependency; an unrestored one has nothing to compile.
      case Mf.DepSource.Git(_, _, _, _) -> match restoredDepDir(dep, lf) {
        case Some(_) -> ()
        case None -> {
          printErr(nativeUnsupportedDepMessage(dep.name, "git"))
          any = true
        }
      }
      case _ -> ()
    }
  }
  any
}

/// Build a single workspace dependency and return its DLL path.
/// Returns Err(error) on any failure.
/// buildStack tracks the dependency chain to detect circular dependencies.
/// versionConstraint (if Some) is checked against the actual package version.
func buildWorkspaceDep(
  depName: in String,
  depDir: in String,
  target: in Emitter.CompileTarget,
  cliFeatures: in List[String],
  noDefaultFeatures: in Bool,
  versionConstraint: in Option[String],
  buildStack: in List[String],
  requirements: in Map[String, Mf.DepRequirement] = newMap(),
): Result[String, String] {
  // Check for circular dependencies: is depName already being built?
  var isCycle = false
  var ci = 0
  while ci < buildStack.count {
    if buildStack[ci] == depName {
      isCycle = true
    }
    ci += 1
  }
  if isCycle {
    return Err(error = "circular dependency detected: " + depName + " is already being built")
  }

  val depToml = Path.join(depDir, "lyric.toml")

  // Check that the manifest exists.
  if not File.fileExists(depToml) {
    return Err(error = "no lyric.toml found at " + depToml)
  }

  val depMfText = match File.readText(depToml) {
    case Err(e) -> return Err(error = "cannot read " + depToml + ": " + IOError.message(e))
    case Ok(text) -> text
  }

  val depMf = match Mf.parseManifest(depMfText, depToml) {
    case Err(e) -> return Err(error = "malformed lyric.toml: " + Mf.ManifestError.message(e))
    case Ok(m) -> m
  }

  // Validate version constraint if specified.
  match versionConstraint {
    case Some(expectedVersion) -> {
      val actualVersion = depMf.packageSection.version
      if actualVersion != expectedVersion {
        return Err(error = "version mismatch: expected " + expectedVersion + ", found " + actualVersion)
      }
    }
    case None -> ()
  }

  // Determine the DLL filename and path.
  val dllName: String = match depMf.project {
    case Some(p) -> match p.outputAssembly { case Some(asm) -> asm; case None -> p.name + ".dll" }
    case None -> depMf.packageSection.name + ".dll"
  }
  val depBinDir = Path.join(depDir, "bin")
  val dllPath = Path.join(depBinDir, dllName)
  val ownFeatures = withRequestedFeatures(cliFeatures, requirements, dirRequirementKey(depDir))

  // Check if DLL exists and is up-to-date (not stale).
  val dllExists = File.fileExists(dllPath)
  if dllExists {
    val dllIsStale = checkDllIsStale(dllPath, depToml, depDir, ownFeatures, noDefaultFeatures, target, requirements)
    if not dllIsStale {
      return Ok(value = dllPath)
    }
  }

  // The DLL is missing or stale. Recursively build this dependency and any of
  // its transitive dependencies. Add depName to the build stack to detect cycles.
  buildStack.add(depName)
  Console.println("build: building workspace dep '" + depName + "' (" + depDir + ") ...")

  // The dependency resolves features the same way the root does: its own
  // `[features].default` (unless the root's `--no-default-features`), plus
  // the root's explicit `--features`, then `resolveManifestFeatures`'s
  // target normalization against the dependency's OWN declared table
  // (#5571).  The root's resolved active set is deliberately not forced
  // through: it carries the root manifest's defaults (e.g. lyric-web's
  // `default = ["dotnet"]`), which are that manifest's choice, not a user
  // selection, and forcing them made every `--target jvm` build compile
  // dependencies' .NET kernels into JVM bytecode.
  val buildExit = buildProject(
    depToml,
    None,
    // use the manifest's default output location
    target,
    cliFeatures,
    noDefaultFeatures,
    // no --all-features
    false,
    // allow restore
    false,
    // packageVersionOverride: always None here, intentionally — a workspace
    // dep built transitively is a standalone artifact resolved from its own
    // lyric.toml (its version comes from [package].version, not from
    // whatever --package-version the top-level build was invoked with).
    // Every current caller of buildWorkspaceDeps (the publish pipeline)
    // pre-builds each tier's DLL before the next tier runs, so this dep is
    // already on disk with its own manifest version by the time it would be
    // consulted here. Passing the top-level override through would only
    // matter for the out-of-workflow case of a clean-tree `lyric build
    // --package-version X` that also needs to rebuild a stale workspace dep
    // (#4428) — not a regression, since that was always the emitted-version
    // behaviour before --package-version existed.
    None,
    // preResolvedDeps: this dep's own manifest hasn't been resolved yet by
    // this call site, so let buildProject resolve it internally as before.
    None,
    // no user --define for a transitively-built workspace dep
    newList(),
    Some(value = requirements)
  )

  buildStack.removeAt(buildStack.count - 1)

  if buildExit != 0 {
    return Err(error = "build failed (exit code " + toString(buildExit) + ")")
  }

  // After a successful build, the DLL should exist. Write its feature stamp
  // (#5611 part 1) so the NEXT `checkDllIsStale` call can detect a
  // `--features`/`--target` change even though nothing on disk under
  // `depDir` was touched.
  if File.fileExists(dllPath) {
    writeFeatureStamp(dllPath, ownFeatures, noDefaultFeatures, target, requirements)
    Ok(value = dllPath)
  } else {
    Err(error = "build succeeded but DLL not found at " + dllPath)
  }
}

/// Check if a DLL is stale by comparing its modification time to source files,
/// AND (#5611 part 1) whether it was built under a different `--features`
/// selection or `--target`. mtime alone cannot see a feature-set change: a
/// dependency DLL rebuilt with `--features a` then queried again with
/// `--features b` looks fresh (nothing on disk touched a source file), but
/// was compiled with the WRONG `@cfg`-gated code erased/kept. Returns true if
/// the DLL is older than the manifest or any source files, or if its
/// sidecar feature-stamp (`featureStampPath`) doesn't match the CURRENT
/// invocation's resolved `(cliFeatures, noDefaultFeatures, target)` tuple —
/// including when the stamp is simply absent (a DLL built before this stamp
/// existed, or built by hand), which is treated as stale rather than trusted.
pub func checkDllIsStale(
  dllPath: in String,
  manifestPath: in String,
  sourceDir: in String,
  cliFeatures: in List[String],
  noDefaultFeatures: in Bool,
  target: in Emitter.CompileTarget,
  requirements: in Map[String, Mf.DepRequirement] = newMap(),
): Bool {
  // Check if DLL exists.
  if not File.fileExists(dllPath) {
    return true
  }

  if featureStampIsStale(dllPath, cliFeatures, noDefaultFeatures, target, requirements) {
    return true
  }

  // Try to get DLL and manifest modification times.
  val dllStatRes = File.stat(dllPath)
  val manifestStatRes = File.stat(manifestPath)
  val filesRes = File.listFilesRecursive(sourceDir)

  // Check DLL stat for errors.
  match dllStatRes {
    case Err(e) -> return true
    case Ok(dllStat) -> {
      // Check manifest stat for errors.
      match manifestStatRes {
        case Err(e) -> return true
        case Ok(manifestStat) -> {
          // If manifest is newer than DLL, it's stale.
          if File.fileStatIsNewer(manifestStat, dllStat) {
            return true
          }

          // Check if any .l source files are newer than the DLL.
          match filesRes {
            case Err(e) -> return true
            case Ok(files) -> {
              for f in files.toArray() {
                if Str.endsWith(f, ".l") {
                  val fstatRes = File.stat(f)
                  match fstatRes {
                    case Err(e) -> return true
                    case Ok(fstat) -> {
                      if File.fileStatIsNewer(fstat, dllStat) {
                        return true
                      }
                    }
                  }
                }
              }
              false
            }
          }
        }
      }
    }
  }
}

// ─── #5611 part 1: feature/target staleness stamp ────────────────────────────
// A small sidecar text file beside a workspace dependency's compiled DLL,
// recording the `(cliFeatures, noDefaultFeatures, target)` tuple that
// resolved its ACTIVE feature set (`resolveManifestFeatures`, called deep
// inside the `buildProject` this stamp brackets) — not the resolved active
// set itself, since that is a pure, deterministic function of
// (manifest content, this tuple), and manifest content staleness is already
// covered by `checkDllIsStale`'s separate mtime check above.
func featureStampPath(dllPath: in String): String {
  dllPath + ".featurestamp"
}

// Deterministic serialization: target name on its own line, then
// `noDefaultFeatures` as "0"/"1", then each `--features` name on its own
// line SORTED — so `--features a,b` and `--features b,a` produce an
// identical stamp and never spuriously invalidate each other's cache.
func featureStampContents(
  cliFeatures: in List[String],
  noDefaultFeatures: in Bool,
  target: in Emitter.CompileTarget,
  requirements: in Map[String, Mf.DepRequirement],
): String {
  val sorted = sortFileList(cliFeatures)
  val noDefFlag = if noDefaultFeatures { "1" } else { "0" }
  var body = targetFeatureName(target) + "\n" + noDefFlag + "\n"
  var i = 0
  while i < sorted.count {
    body = body + sorted[i] + "\n"
    i += 1
  }
  // What the build asks of the dependency's own dependencies changes what it is compiled against (D1655).
  val asked: List[String] = newList()
  for key in mapKeys(requirements) {
    val req = requirements[key]
    val features = Str.join(",", sortFileList(req.features).toArray())
    val defines = Str.join(",", sortFileList(req.defines).toArray())
    asked.add(key + " " + features + " " + defines)
  }
  for line in sortFileList(asked) {
    body = body + "asks " + line + "\n"
  }
  body
}

/// Writes `dllPath`'s feature stamp. Called once, right after a workspace
/// dependency's `buildProject` call succeeds — see `buildWorkspaceDep`.
pub func writeFeatureStamp(
  dllPath: in String,
  cliFeatures: in List[String],
  noDefaultFeatures: in Bool,
  target: in Emitter.CompileTarget,
  requirements: in Map[String, Mf.DepRequirement] = newMap(),
): Unit {
  match File.writeText(featureStampPath(dllPath), featureStampContents(cliFeatures, noDefaultFeatures, target, requirements)) {
    case Ok(_) -> ()
    // A stamp-write failure degrades to "always stale next time" (the stamp
    // file stays absent/stale), never a build failure — writing a cache
    // sidecar is not worth failing an otherwise-successful compile over.
    case Err(_) -> ()
  }
}

/// True when `dllPath` has no feature stamp, an unreadable one, or one that
/// doesn't match the CURRENT `(cliFeatures, noDefaultFeatures, target)`
/// tuple — any of which means the cached DLL cannot be trusted to carry the
/// feature set this invocation actually wants.
func featureStampIsStale(
  dllPath: in String,
  cliFeatures: in List[String],
  noDefaultFeatures: in Bool,
  target: in Emitter.CompileTarget,
  requirements: in Map[String, Mf.DepRequirement],
): Bool {
  val stampPath = featureStampPath(dllPath)
  if not File.fileExists(stampPath) {
    return true
  }
  match File.readText(stampPath) {
    case Err(_) -> true
    case Ok(existing) -> existing != featureStampContents(cliFeatures, noDefaultFeatures, target, requirements)
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §3. Shared manifest dependency/feature resolution (D123)
// ─────────────────────────────────────────────────────────────────────────────
// The following three groups back BOTH `buildProject`'s `[project.packages]`
// compiles and `buildOneNative`'s single-file synthetic one-package request
// (`cli_build.l::emitSingleFileOrProject`), so a bare `.l` file sitting near a
// lyric.toml resolves dependencies/features/Maven classpath identically to a
// project build of the same manifest, instead of maintaining two copies of
// this logic.
/// The plain feature name conventionally paired with a compile target by
/// the ecosystem's `[features]` tables (`default = ["dotnet"]`, `dotnet =
/// []`, `jvm = []`): every platform-split library gates its kernels on
/// `@cfg(feature = "dotnet")` / `@cfg(feature = "jvm")`.  Distinct from
/// the D-N-013 `target.<name>` pseudo-feature (which backs `@cfg(target =
/// "X")` and is injected by each backend bridge, never declared in a
/// manifest).
pub func targetFeatureName(target: in Emitter.CompileTarget): String {
  // var-mutation shape (stage-0 value-position-match lowering gap, #4631;
  // see cli_run.l's runTarget note).
  var name = "dotnet"
  match target {
    case Emitter.Jvm -> {
      name = "jvm"
    }
    case Emitter.Native -> {
      name = "native"
    }
    case Emitter.Dotnet -> ()
  }
  name
}

/// The `@cfg` feature set `lyric test` erases against when it decides, before
/// the build, which files and `test` blocks exist: `active` plus
/// `target.<name>`, and natively `target_os.<os>` of the host, which builds and
/// runs the tests.  It must match what the backend erases (#10596).
pub func testCfgFeatures(active: in List[String], target: in Emitter.CompileTarget): List[String] {
  val withTarget = Cfg.withTargetFeature(active, targetFeatureName(target))
  match target {
    case Emitter.Native -> Cfg.withTargetOsFeature(withTarget, Emitter.nativeTargetOsOf(""))
    case Emitter.Dotnet -> withTarget
    case Emitter.Jvm -> withTarget
  }
}

/// Resolve a manifest's active/declared feature sets for `@cfg` erasure for
/// a build for `target`: `Lyric.Manifest.resolveFeatureSelection`, the one
/// selection every command shares (#8342).
pub func resolveManifestFeatures(
  mfText: in String,
  mfPath: in String,
  cliFeatures: in List[String],
  noDefaultFeatures: in Bool,
  allFeatures: in Bool,
  target: in Emitter.CompileTarget,
): (List[String], List[String]) {
  Mf.resolveFeatureSelection(mfText, mfPath, cliFeatures, noDefaultFeatures, allFeatures, targetFeatureName(target))
}

/// Aggregated result of `resolveManifestDependencies`.
pub record ResolvedManifestDeps {
  /// "depName\tdllPath" entries, appendable directly to
  /// `EmitProjectRequest.restoredDllPaths`.
  restoredDlls: List[String]
  /// Source packages from path dependencies, for cross-package aspect
  /// template resolution (#3498) — appendable directly to
  /// `EmitProjectRequest.depTemplateSrcs`.
  depTemplateSrcs: List[Emitter.ProjectPackage]
  /// Genuine third-party NuGet assembly paths (not Lyric packages) —
  /// appendable directly to `EmitProjectRequest.nugetAssemblyPaths`.
  nugetThirdPartyPaths: List[String]
  /// NuGet-restored native runtime assets for the current host RID (e.g.
  /// `runtimes/linux-x64/native/libe_sqlite3.so`) — co-located beside the
  /// build output by `copyNugetNativeAssetsBeside` so a package like
  /// `SQLitePCLRaw.provider.e_sqlite3` actually loads at runtime (#5573).
  nativeAssetPaths: List[String]
  /// True when a `{ workspace = true }` dependency failed to build.
  /// `buildProject` has always treated this as an immediate `return 1`
  /// (mirrors `buildWorkspaceDeps`'s own fatal signal); callers that want
  /// the same behavior should check this first.
  hadWorkspaceError: Bool
  /// True when a local `path = "..."` dependency could not be resolved to a
  /// usable DLL for any reason: its DLL was not found on disk (not yet
  /// built), the dependency directory has no `lyric.toml` at all, its
  /// `lyric.toml` could not be read, or its `lyric.toml` failed to parse.
  /// Fatal for every caller (`buildProject`, `buildOneNative`'s single-file
  /// synthetic project request, `lyric prove`) per D123's "fail loud instead
  /// of silently degrading" default: the resolver has already printed the
  /// actionable message, so the caller stops without compiling (#8574).
  hadUnbuiltLocalDep: Bool
  /// True when the target cannot use a declared dependency at all: a
  /// registry or git dependency on `--target native` (#7833).  Fatal.
  hadUnsupportedDep: Bool = false
  /// The `[native.libs]` the dependencies declare (transitively), for a native
  /// build to link beside the project's own (D191).
  nativeLibs: List[NativeLibDecl] = newList()
  /// The `@cfg` features each `depTemplateSrcs` package is compiled with
  /// when bundled from source (`collectDepPackageFeatures`); pass as
  /// `EmitProjectRequest.packageFeatures`.
  depPackageFeatures: List[Pipe.PackageFeatureSet]
  /// What the build's manifests ask of each dependency (D1655).
  requirements: Map[String, Mf.DepRequirement] = newMap()
}

// ─────────────────────────────────────────────────────────────────────────────
// Source-generator dependencies (docs/40 §5.1, D150)
// ─────────────────────────────────────────────────────────────────────────────
/// The `[package].kind` declared by the manifest in `depDir`, "" when it
/// declares none or cannot be read.
pub func depManifestKind(depDir: in String): String {
  val depToml = Path.join(depDir, "lyric.toml")
  match File.readText(depToml) {
    case Err(_) -> ""
    case Ok(text) -> match Mf.parseManifest(text, depToml) {
      case Err(_) -> ""
      case Ok(m) -> match m.packageSection.kind { case Some(k) -> k; case None -> "" }
    }
  }
}

/// True when the dependency in `depDir` is a source generator: it is built
/// and run while compiling its consumer, never linked into it.
pub func isGeneratorDep(depDir: in String): Bool {
  depManifestKind(depDir) == "source-generator"
}

// The directory of `dep`, for a path or workspace dependency of the
// manifest in `mfDir`.
func localDepDir(dep: in Mf.DependencyEntry, mfDir: in String, wsCtx: in Option[Ws.WorkspaceContext]): Option[String] {
  match dep.source {
    case Mf.DepSource.Path(dir) -> Some(value = if Path.isAbsolute(dir) { dir } else { Path.join(mfDir, dir) })
    case Mf.DepSource.Workspace(_) -> match wsCtx { case Some(ctx) -> Ws.resolveDep(dep.name, ctx); case None -> None }
    case _ -> None
  }
}

// The source directory of `dep`, declared by the manifest in `declDir`, for
// every dependency form that has one on disk: a path dependency relative to
// `declDir`; a workspace dependency against the consumer's workspace (its
// members and `[workspace.overrides]`) and, when that has no such member,
// against the workspace `declDir` itself belongs to, so a package of another
// workspace keeps its own `{ workspace = true }` dependencies; a git
// dependency at the checkout `lyric.lock` records.  A registry dependency has
// none.
func linkedDepDir(
  dep: in Mf.DependencyEntry,
  declDir: in String,
  consumerWs: in Option[Ws.WorkspaceContext],
  lf: in LF.LockFile,
): Option[String] {
  match dep.source {
    case Mf.DepSource.Git(_, _, _, _) -> restoredDepDir(dep, lf)
    case Mf.DepSource.Workspace(_) -> {
      val viaConsumer = localDepDir(dep, declDir, consumerWs)
      match viaConsumer {
        case Some(_) -> viaConsumer
        case None -> localDepDir(dep, declDir, Ws.findWorkspaceRoot(declDir))
      }
    }
    case _ -> localDepDir(dep, declDir, consumerWs)
  }
}

// Whether the generator in `depDir` declares a `@plugin` record and an
// `impl SourceGenerator` (docs/40 §3.2, D207): the plugin form the compiler
// runs.  The record's own `implements(...)` is checked by Lyric.PluginExpand
// when the generator is built.
func declaresGeneratorPlugin(depDir: in String, depName: in String): Bool {
  val pkgs: List[Emitter.ProjectPackage] = newList()
  collectDepTemplateSources(depDir, depName, pkgs)
  var hasPlugin = false
  var hasImpl = false
  for pkg in pkgs {
    for src in pkg.sources {
      val pr = Parser.parse(src)
      for item in pr.file.items {
        match item.kind {
          case IRecord(_) -> {
            for ann in item.annotations {
              if ann.name.segments.count == 1 and ann.name.segments[0] == "plugin" {
                hasPlugin = true
              }
            }
          }
          case IImpl(d) -> {
            val segs = d.iface.head.segments
            if segs.count > 0 and segs[segs.count - 1] == "SourceGenerator" {
              hasImpl = true
            }
          }
          case _ -> ()
        }
      }
    }
  }
  hasPlugin and hasImpl
}

// The lock file of the manifest in `mfDir` (at the workspace root when
// there is one), or an empty one when it is missing or unreadable.
func lockFileOf(mfDir: in String, wsCtx: in Option[Ws.WorkspaceContext]): LF.LockFile {
  val lockPath = match wsCtx {
    case Some(ctx) -> Path.join(ctx.rootDir, "lyric.lock")
    case None -> Path.join(mfDir, "lyric.lock")
  }
  match File.readText(lockPath) {
    case Ok(text) -> match LF.parseLockFile(text) { case Ok(lf) -> lf; case Err(_) -> LF.emptyLockFile() }
    case Err(_) -> LF.emptyLockFile()
  }
}

// A registry or git dependency: a source generator when its restored package
// carries a plugin artifact (D266).  It runs only under the key lyric.lock
// pins; `Std.Plugin.discoverPlugins` verifies its signature and files under
// that key when the generator is first run.
func resolveRestoredGenerator(gens: in Generator.GeneratorSet, dep: in Mf.DependencyEntry, lf: in LF.LockFile): Unit {
  val pkgDir = match restoredDepDir(dep, lf) { case Some(d) -> d; case None -> return }
  if not isGeneratorPackage(pkgDir) {
    gens.restoredLibraries[dep.name] = pkgDir
    return
  }
  val gen = match locateGeneratorPackage(pkgDir, dep.key) {
    case Ok(g) -> g
    case Err(msg) -> {
      gens.failures[dep.name] = Generator.GeneratorFailure(
        code = "X0009",
        message = "source generator '" + dep.name + "' cannot be run: " + msg
      )
      return
    }
  }
  val lockedKey = match LF.findPackage(lf, dep.name) { case Some(p) -> p.key; case None -> None }
  match lockedKey {
    case None -> {
      gens.failures[dep.name] = Generator.GeneratorFailure(
        code = "X0009",
        message = "source generator '" + dep.name +
          "' cannot be run: lyric.lock pins no signing key for it; run `lyric restore`"
      )
    }
    case Some(k) -> if k != gen.keyId {
      gens.failures[dep.name] = Generator.GeneratorFailure(
        code = "X0009",
        message = generatorKeyChangedMessage(dep.name, k, gen.keyId)
      )
    } else {
      gens.restored[dep.name] = Generator.RestoredGenerator(
        pluginDir = gen.pluginDir,
        artifactDir = gen.artifactDir,
        trusted = gen.trusted
      )
    }
  }
}

/// The source generators the manifest at `mfPath` declares: each path or
/// workspace dependency whose manifest says `kind = "source-generator"` is
/// built for dotnet, whatever the consumer's target, since a generator runs
/// on the host as `dotnet exec` (docs/40 §4.2); each registry or git
/// dependency whose restored package carries a signed plugin artifact is run
/// from that artifact (D266).  Other dependencies are listed as libraries,
/// so `@generate` naming one reports X0002.
pub func resolveGenerators(manifest: in Mf.Manifest, mfPath: in String): Generator.GeneratorSet {
  val gens = Generator.emptyGeneratorSet()
  val mfDir = Path.dirname(mfPath)
  val wsCtx = Ws.findWorkspaceRoot(mfDir)
  val lf = lockFileOf(mfDir, wsCtx)
  for dep in manifest.deps {
    match localDepDir(dep, mfDir, wsCtx) {
      case None -> resolveRestoredGenerator(gens, dep, lf)
      case Some(depDir) -> {
        val kind = depManifestKind(depDir)
        if kind != "source-generator" {
          gens.libraries[dep.name] = kind
        } else {
          if not declaresGeneratorPlugin(depDir, dep.name) {
            gens.failures[dep.name] = Generator.GeneratorFailure(
              code = "X0003",
              message = "source generator '" + dep.name + "' (" + depDir +
                ") declares no @plugin record " +
                "implementing Lyric.GeneratorSdk.SourceGenerator"
            )
          } else if not Generator.processGeneratorsAllowed() {
            gens.dlls[dep.name] = ""
          } else {
            val stack: List[String] = newList()
            match buildGeneratorTree(dep.name, depDir, stack) {
              case Ok(dll) -> {
                gens.dlls[dep.name] = dll
              }
              case Err(e) -> {
                gens.failures[dep.name] = Generator.GeneratorFailure(
                  code = "X0009",
                  message = "source generator '" + dep.name + "' could not be built: " + e
                )
              }
            }
          }
        }
      }
    }
  }
  gens
}

// Builds the generator (or generator dependency) `depName` in `depDir` for
// dotnet, after building its own path and workspace dependencies: a project
// build only links a local dependency that is already built, and nothing
// else builds a generator's dependencies.  A dependency DLL newer than this
// one makes it stale, so a changed SDK rebuilds the generator.
func buildGeneratorTree(depName: in String, depDir: in String, stack: in List[String]): Result[String, String] {
  if stack.contains(depName) {
    return Err(error = "circular dependency detected: " + depName + " is already being built")
  }
  val depToml = Path.join(depDir, "lyric.toml")
  val depMf = match File.readText(depToml) {
    case Err(e) -> return Err(error = "cannot read " + depToml + ": " + IOError.message(e))
    case Ok(text) -> match Mf.parseManifest(text, depToml) {
      case Err(e) -> return Err(error = "malformed lyric.toml: " + Mf.ManifestError.message(e))
      case Ok(m) -> m
    }
  }
  stack.add(depName)
  val wsCtx = Ws.findWorkspaceRoot(depDir)
  val depDlls: List[String] = newList()
  for d in depMf.deps {
    match localDepDir(d, depDir, wsCtx) {
      case Some(dir) -> match buildGeneratorTree(d.name, dir, stack) {
        case Ok(dll) -> depDlls.add(dll)
        case Err(e) -> {
          stack.removeAt(stack.count - 1)
          return Err(error = "its dependency '" + d.name + "' could not be built: " + e)
        }
      }
      case None -> ()
    }
  }
  stack.removeAt(stack.count - 1)
  discardIfOlderThan(depDllPath(depMf, depDir), depDlls)
  val noFeatures: List[String] = newList()
  val buildStack: List[String] = newList()
  buildWorkspaceDep(depName, depDir, Emitter.Dotnet, noFeatures, false, None, buildStack)
}

// Where `buildWorkspaceDep` puts the DLL of the dependency in `depDir`.
func depDllPath(depMf: in Mf.Manifest, depDir: in String): String {
  val dllName: String = match depMf.project {
    case Some(p) -> match p.outputAssembly { case Some(asm) -> asm; case None -> p.name + ".dll" }
    case None -> depMf.packageSection.name + ".dll"
  }
  Path.join(Path.join(depDir, "bin"), dllName)
}

// Deletes the built `dll` when any of `inputs` is newer, so the next build
// of it is not skipped as up to date.
func discardIfOlderThan(dll: in String, inputs: in List[String]): Unit {
  val built = match File.stat(dll) { case Ok(st) -> st; case Err(_) -> return }
  for input in inputs {
    match File.stat(input) {
      case Ok(st) -> {
        if File.fileStatIsNewer(st, built) {
          match File.deleteFile(dll) {
            case Ok(_) -> ()
            case Err(_) -> ()
          }
          return
        }
      }
      case Err(_) -> ()
    }
  }
}

/// True for the targets that compile a `path` or `workspace = true`
/// dependency from its source into the same build, rather than linking its
/// built DLL: Jvm (#6136) and Native (#7833).
pub func compilesDepsFromSource(target: in Emitter.CompileTarget): Bool {
  match target {
    case Emitter.Jvm -> true
    case Emitter.Native -> true
    case _ -> false
  }
}

/// The directory `LYRIC_NATIVE_PREBUILT_DIR` names for a native build (docs/76 N-P1), else "".
func nativePrebuiltDirFor(target: in Emitter.CompileTarget): String {
  if targetIsNative(target) {
    Environment.getVarOrDefault("LYRIC_NATIVE_PREBUILT_DIR", "")
  } else {
    ""
  }
}

/// Whether the dependency package `name` is taken prebuilt from `dir`: its sources are not read.
func isPrebuiltPackage(dir: in String, name: in String): Bool {
  dir.length > 0 and File.fileExists(Path.join(dir, name + ".lyri"))
}

/// A dependency package consumed prebuilt: the native bridge reads its interface and links its archive.
func prebuiltProjectPackage(name: in String): Emitter.ProjectPackage {
  val none: List[String] = newList()
  Emitter.ProjectPackage(name = name, sources = none, paths = none, nameFromManifest = true)
}

func targetIsNative(target: in Emitter.CompileTarget): Bool {
  match target {
    case Emitter.Native -> true
    case _ -> false
  }
}

/// The error for a dependency `--target native` cannot compile: native
/// builds Lyric dependencies from source, so only a local one qualifies.
pub func nativeUnsupportedDepMessage(depName: in String, kind: in String): String {
  "build: dependency '" + depName + "' is a " + kind +
    " dependency; --target native compiles Lyric dependencies from source" +
    (
      if kind == "registry" {
        " and links a published library only from a satellite `lyric restore --target native` recorded"
      } else {
        ", and `lyric restore` has not checked this one out"
      }
    )
}

/// The `[native.libs]` of every path and workspace dependency the manifest in
/// `mfDir` reaches, transitively (D191), for a native build to link beside
/// the manifest's own.
func depNativeLibDecls(manifest: in Mf.Manifest, mfDir: in String): List[NativeLibDecl] {
  val decls: List[NativeLibDecl] = newList()
  val wsCtxOpt = Ws.findWorkspaceRoot(mfDir)
  val lf = lockFileOf(mfDir, wsCtxOpt)
  val seenDirs: List[String] = newList()
  for dep in manifest.deps {
    match linkedDepDir(dep, mfDir, wsCtxOpt, lf) {
      case Some(depDir) -> collectDepNativeLibs(depDir, wsCtxOpt, lf, seenDirs, decls)
      case None -> ()
    }
  }
  decls
}

/// The error for a package name two dependencies provide, one line per name (B0065): a package is found by its name, so a consumer
/// that sees two cannot tell which one a name means.  `manifest` is the project's own, `restoredDlls` the `name\tpath` entries of the
/// Lyric packages restored from a registry.  A local dependency reached twice (a diamond) is one directory and is not counted twice.
pub func duplicatePackageProblems(
  manifest: in Mf.Manifest, mfDir: in String, restoredDlls: in List[String]
): List[String] {
  val problems: List[String] = newList()
  val owners: Map[String, String] = newMap()
  val wsCtx: Option[Ws.WorkspaceContext] = Ws.findWorkspaceRoot(mfDir)
  val lf = lockFileOf(mfDir, wsCtx)
  val note = { name: String, origin: String ->
    match mapGet(owners, name) {
      case Some(first) -> if first != origin {
        problems.add(
          "error[B0065]: package '" + name + "' is provided twice: by " + first + " and by " + origin +
            "; a package name can come from one dependency only, so drop one of them or rename its package"
        )
      }
      case None -> owners.add(name, origin)
    }
  }
  val noteManifest = { mf: Mf.Manifest, origin: String ->
    match mf.project {
      case Some(proj) -> {
        for pe in proj.packages {
          note(pe.name, origin)
        }
      }
      case None -> note(mf.packageSection.name, origin)
    }
  }
  noteManifest(manifest, "this project (" + canonicalDir(mfDir) + ")")
  val visited: List[String] = newList()
  visited.add(canonicalDir(mfDir))
  val queue: List[String] = newList()
  enqueueLocalDeps(manifest, mfDir, wsCtx, lf, visited, queue)
  var qi = 0
  while qi < queue.count {
    val depDir = queue[qi]
    qi += 1
    if isGeneratorDep(depDir) {
      continue
    }
    val depToml = Path.join(depDir, "lyric.toml")
    match File.readText(depToml) {
      case Err(_) -> ()
      case Ok(text) -> match Mf.parseManifest(text, depToml) {
        case Err(_) -> ()
        case Ok(depMf) -> {
          noteManifest(depMf, "the dependency in " + depDir)
          enqueueLocalDeps(depMf, depDir, wsCtx, lf, visited, queue)
        }
      }
    }
  }
  for entry in restoredDlls {
    val tabPos = Str.indexOfRaw(entry, "\t")
    val dll = if tabPos >= 0 { entry.substring(tabPos + 1, entry.length - tabPos - 1) } else { entry }
    match RP.loadRestoredPackage(dll) {
      case Err(_) -> ()
      // The standard library ships with the SDK and is also a registry package, so it may be named both ways.
      case Ok(arts) -> {
        for a in arts {
          if not Str.startsWith(a.packageName, "Std.") {
            note(a.packageName, "the restored package " + canonicalDir(dll))
          }
        }
      }
    }
  }
  problems
}

/// Resolve every dependency a manifest declares — workspace deps (built
/// recursively via `buildWorkspaceDeps`), local `path = "..."` deps, and
/// `[nuget]` assets that are themselves Lyric packages — into the
/// `restoredDllPaths` / `nugetAssemblyPaths` / `depTemplateSrcs` shape
/// `Emitter.EmitProjectRequest` expects.  `cliFeatures` /
/// `noDefaultFeatures` (the root build's explicit CLI feature selection)
/// are forwarded into every workspace dependency's build — see
/// `buildWorkspaceDeps`'s doc comment for the composition rule (#5571).
/// Does NOT itself resolve feature sets (see `resolveManifestFeatures`) or
/// `[maven]` classpath injection (see `injectMavenClasspathForJvm`) —
/// those are independent concerns with their own callers.  Never triggers
/// a restore: a dependency that isn't already built is reported via
/// `hadUnbuiltLocalDep` / the printed message, not fetched.
pub func resolveManifestDependencies(
  manifest: in Mf.Manifest,
  mfPath: in String,
  target: in Emitter.CompileTarget,
  cliFeatures: in List[String],
  noDefaultFeatures: in Bool,
  knownRequirements: in Option[Map[String, Mf.DepRequirement]] = None,
): ResolvedManifestDeps {
  resolveManifestDependenciesAs("build", manifest, mfPath, target, cliFeatures, noDefaultFeatures, knownRequirements)
}

/// `resolveManifestDependencies` for the command `cmd` (`"build"`,
/// `"prove"`), which prefixes the messages it prints.
pub func resolveManifestDependenciesAs(
  cmd: in String,
  manifest: in Mf.Manifest,
  mfPath: in String,
  target: in Emitter.CompileTarget,
  cliFeatures: in List[String],
  noDefaultFeatures: in Bool,
  // The requirements of the build this manifest is a source dependency of; None collects them from this manifest.
  knownRequirements: in Option[Map[String, Mf.DepRequirement]] = None,
): ResolvedManifestDeps {
  val mfDir = Path.dirname(mfPath)
  val restoredDlls: List[String] = newList()
  val depTemplatePkgsList: List[Emitter.ProjectPackage] = newList()
  val depPackageFeatures: List[Pipe.PackageFeatureSet] = newList()
  val seenDeps: List[String] = newList()
  var hadUnbuiltLocalDep = false
  var hadUnsupportedDep = false

  var requirements: Map[String, Mf.DepRequirement] = newMap()
  var requirementError = ""
  match knownRequirements {
    case Some(known) -> {
      requirements = known
    }
    case None -> match collectDepRequirements(manifest, mfDir, target) {
      case Ok(found) -> {
        requirements = found
      }
      case Err(why) -> {
        requirementError = why
      }
    }
  }
  if requirementError.length > 0 {
    printErr(cmd + ": " + requirementError)
  }

  val (wsDepDlls, wsHadError, wsCtxOpt) = buildWorkspaceDeps(
    manifest,
    mfPath,
    target,
    cliFeatures,
    noDefaultFeatures,
    requirements
  )
  if wsHadError or requirementError.length > 0 {
    return ResolvedManifestDeps(
      restoredDlls = restoredDlls,
      depTemplateSrcs = depTemplatePkgsList,
      nugetThirdPartyPaths = newList(),
      nativeAssetPaths = newList(),
      hadWorkspaceError = true,
      hadUnbuiltLocalDep = false,
      depPackageFeatures = depPackageFeatures
    )
  }
  var wdi = 0
  while wdi < wsDepDlls.count {
    val wsEntry = wsDepDlls[wdi]
    restoredDlls.add(wsEntry)
    val wsTab = Str.indexOfRaw(wsEntry, "\t")
    val wsName = if wsTab >= 0 { wsEntry.substring(0, wsTab) } else { wsEntry }
    seenDeps.add(wsName)
    wdi += 1
  }

  var di = 0
  while di < manifest.deps.count {
    val dep = manifest.deps[di]
    match dep.source {
      case Mf.DepSource.Path(dir) -> {
        val depDir = if Path.isAbsolute(dir) { dir } else { Path.join(mfDir, dir) }
        val depToml = Path.join(depDir, "lyric.toml")
        val depBinDir = Path.join(depDir, "bin")
        // A source generator is built and run by `resolveGenerators`, never
        // linked or compiled into the consumer (D150).
        if isGeneratorDep(depDir) {
          ()
        } else if File.fileExists(depToml) {
          match File.readText(depToml) {
            case Ok(depMfText) -> {
              match Mf.parseManifest(depMfText, depToml) {
                case Ok(depMf) -> {
                  val dllName = match depMf.project {
                    case Some(p) -> match p.outputAssembly { case Some(asm) -> asm; case None -> p.name + ".dll" }
                    case None -> depMf.packageSection.name + ".dll"
                  }
                  val dllPath = Path.join(depBinDir, dllName)
                  // A missing DLL only blocks Dotnet: that's the target whose
                  // restored-dependency resolution actually reads `dllPath`
                  // (`restoredDlls`). On Jvm the dep's SOURCE (collected right
                  // below into `depTemplatePkgsList`, then compiled as an
                  // ordinary bundle package by `buildProjectFromManifest` /
                  // `emitSingleFileOrProject`) is what matters — treating an
                  // absent `.dll` as fatal here made a `--target jvm` build of
                  // a fresh checkout's path dependency fail before it ever
                  // reached codegen, even though nothing on that path needs
                  // the DLL to exist (#6264).
                  // Native, like Jvm, compiles the dependency from the source
                  // collected below (#7833), so its DLL does not matter.
                  val dllMatters = not compilesDepsFromSource(target)
                  // A path dependency's DLL is the user's to build, unless the build asks features of it (D1655):
                  // then it is built here with them.
                  if dllMatters and requirements.containsKey(dirRequirementKey(depDir)) {
                    match buildWorkspaceDep(dep.name, depDir, target, cliFeatures, noDefaultFeatures, None, newList(), requirements) {
                      case Ok(_) -> ()
                      case Err(msg) -> {
                        printErr(cmd + ": dep '" + dep.name + "': " + msg)
                        hadUnbuiltLocalDep = true
                      }
                    }
                  }
                  // #6697: `dllMatters` also gates whether an EXISTING `.dll`
                  // is added to `restoredDlls` at all — not just whether a
                  // MISSING one is fatal. `bin/<name>.dll` here is always an
                  // MSIL PE (path deps are never built for a specific target
                  // by this resolver; `[project].output_assembly` names a
                  // plain `.dll` regardless of what built it) — never a
                  // JVM-compatible JAR. Before this fix, a stray leftover from
                  // an earlier `--target dotnet` build of the SAME dependency
                  // directory (a common real-world sequence: build the dep for
                  // dotnet once, then build a consumer for `--target jvm`)
                  // flowed straight into `EmitProjectRequest.restoredDllPaths`,
                  // where the JVM restored-dep loader
                  // (`Lyric.RestoredPackages.loadRestoredPackageJvm`, #3094)
                  // tried to read it as a JAR's ZIP central directory and
                  // hard-failed the whole build ("restored JVM dep '...'
                  // failed to load: ..."). Jvm never needs this path — the
                  // dep's source is already compiled directly into the bundle
                  // below — so skip the add entirely on Jvm, mirroring
                  // `buildWorkspaceDeps`'s early return for the same target.
                  if File.fileExists(dllPath) {
                    if dllMatters and not stringListContains(seenDeps, dep.name) {
                      restoredDlls.add(dep.name + "\t" + dllPath)
                      seenDeps.add(dep.name)
                      collectTransitiveDepDlls(depDir, wsCtxOpt, lockFileOf(mfDir, wsCtxOpt), seenDeps, restoredDlls)
                    }
                  } else if dllMatters {
                    printErr(cmd + ": " + Release.localDepNotBuiltMessage(dep.name, dllPath, depToml))
                    hadUnbuiltLocalDep = true
                  }
                  // Collect source files from this path dependency so the weaver can
                  // resolve cross-package `from`-instance aspect templates (#3498) and
                  // — on Jvm — so the dependency's actual code (not just its templates)
                  // compiles into the bundle (#6264). A source-read failure has always
                  // been a non-fatal warning here because the pre-#6264 Jvm path never
                  // consumed these sources for anything but template extraction; now
                  // that Jvm compiles them as real packages, a dep whose source can't
                  // be read means its symbols are simply absent from the Jvm bundle —
                  // matching the project's own "sibling packages are FATAL" policy
                  // (the issue's suggested diagnostic severity), this now sets
                  // `hadUnbuiltLocalDep = true` on Jvm too (`if not dllMatters`, below).
                  // Every caller stops on the flag before compiling (#8574); both the
                  // single-file and `--manifest` paths are exercised by
                  // `jvm_path_dependency_self_test.l`'s "unreadable source" tests.
                  collectDepPackageFeatures(depDir, cliFeatures, noDefaultFeatures, target, depPackageFeatures, requirements)
                  match depMf.project {
                    case Some(proj) -> {
                      var pki = 0
                      while pki < proj.packages.count {
                        val pkgEntry = proj.packages[pki]
                        if isPrebuiltPackage(nativePrebuiltDirFor(target), pkgEntry.name) {
                          depTemplatePkgsList.add(prebuiltProjectPackage(pkgEntry.name))
                          pki += 1
                          continue
                        }
                        val srcList: List[String] = newList()
                        val pathList: List[String] = newList()
                        for problem in readDepEntrySources(pkgEntry, depDir, proj, srcList, pathList).toArray() {
                          printErr(cmd + ": dep '" + dep.name + "': " + problem)
                          if not dllMatters {
                            hadUnbuiltLocalDep = true
                          }
                        }
                        if srcList.count > 0 {
                          depTemplatePkgsList.add(
                            Emitter.ProjectPackage(name = pkgEntry.name, sources = srcList, paths = pathList, nameFromManifest = true)
                          )
                        }
                        pki += 1
                      }
                    }
                    case None -> ()
                  }
                }
                case Err(e) -> {
                  printErr(cmd + ": local dep '" + dep.name + "': malformed lyric.toml: " + Mf.ManifestError.message(e))
                  hadUnbuiltLocalDep = true
                }
              }
            }
            case Err(e) -> {
              printErr(cmd + ": local dep '" + dep.name + "': cannot read " + depToml + ": " + IOError.message(e))
              hadUnbuiltLocalDep = true
            }
          }
        } else {
          printErr(
            cmd + ": local dep '" + dep.name + "' — no lyric.toml found at '" + depToml +
              "'; check the path = \"...\" entry in your lyric.toml"
          )
          hadUnbuiltLocalDep = true
        }
      }
      case Mf.DepSource.Workspace(_) -> {
        // Unlike a `path = "..."` dep (handled above), a `{ workspace = true }`
        // dep's DLL is only built here for the Dotnet target — `buildWorkspaceDeps`
        // deliberately skips building it for Jvm (the JVM bundled compile consumes
        // cross-package code from source via `depTemplateSrcs`, never
        // `restoredDllPaths`; see `buildWorkspaceDeps`'s header comment). Without
        // this branch, a workspace dep's source never reached `depTemplateSrcs` on
        // ANY target, so a `--target jvm` build/test of a workspace-dep consumer
        // saw every cross-package symbol as unknown even though the identical
        // `--target dotnet` build passed via the restored-DLL path (#6136).
        match linkedDepDir(dep, mfDir, wsCtxOpt, lockFileOf(mfDir, wsCtxOpt)) {
          case None -> ()
          case Some(depDir) -> if not isGeneratorDep(depDir) {
            collectDepTemplateSources(depDir, dep.name, depTemplatePkgsList, nativePrebuiltDirFor(target))
            collectDepPackageFeatures(depDir, cliFeatures, noDefaultFeatures, target, depPackageFeatures, requirements)
          }
        }
      }
      // A restored git dependency is a source checkout, handled like a
      // workspace dependency (#9037).
      case Mf.DepSource.Git(_, _, _, _) -> {
        match linkedDepDir(dep, mfDir, wsCtxOpt, lockFileOf(mfDir, wsCtxOpt)) {
          case None -> ()
          case Some(depDir) -> if not isGeneratorDep(depDir) {
            collectDepTemplateSources(depDir, dep.name, depTemplatePkgsList, nativePrebuiltDirFor(target))
            collectDepPackageFeatures(depDir, cliFeatures, noDefaultFeatures, target, depPackageFeatures, requirements)
          }
        }
      }
      case _ -> ()
    }
    di += 1
  }
  if targetIsNative(target) and nativeUnsupportedDeps(manifest, lockFileOf(mfDir, wsCtxOpt), cmd == "build") {
    hadUnsupportedDep = true
  }

  val allNugetAssets = resolveAllNugetAssets(mfDir)
  val nugetPaths = allNugetAssets.dllPaths
  if targetIsNative(target) {
    warnNativeIgnoresHostTables(manifest)
  } else {
    warnIfNugetUnresolved(mfDir, manifest.nuget, nugetPaths)
  }
  val (nugetLyricEntries, nugetThirdPartyPaths) = partitionNugetLyricDeps(nugetPaths)
  for problem in duplicatePackageProblems(manifest, mfDir, nugetLyricEntries) {
    printErr(problem)
    hadUnsupportedDep = true
  }
  // #6697: NuGet is the dotnet-only package channel
  // (docs/39-package-registry.md §"NuGet.org as the .NET channel"; Maven is
  // the JVM channel). A NuGet-restored Lyric package ships an MSIL .dll with
  // no JVM artifact, so on `--target jvm` it cannot satisfy the JVM
  // restored-dep JAR loader (`Lyric.RestoredPackages.loadRestoredPackageJvm`,
  // #3094) any more than a path dependency's stray dotnet-built `.dll` can
  // (see the Path branch above) — feeding it in used to hard-fail the whole
  // build ("restored JVM dep '...' failed to load: ..."). Route it through
  // `nugetThirdPartyPaths` instead so it surfaces via the existing "NuGet
  // assembly resolution is not yet supported on the JVM target" W0006
  // warning (`Lyric.Emitter`) rather than silently vanishing or crashing.
  match target {
    case Emitter.Jvm -> {
      for entry in nugetLyricEntries {
        val tabPos = Str.indexOfRaw(entry, "\t")
        val entryPath = if tabPos >= 0 { entry.substring(tabPos + 1, entry.length - tabPos - 1) } else { entry }
        nugetThirdPartyPaths.add(entryPath)
      }
    }
    case _ -> {
      for entry in nugetLyricEntries {
        restoredDlls.add(entry)
      }
    }
  }
  val nativeAssetPaths = allNugetAssets.nativePaths
  if compilesDepsFromSource(target) {
    val transitiveUnsupported = collectTransitiveDepSources(
      manifest,
      mfDir,
      cliFeatures,
      noDefaultFeatures,
      target,
      depTemplatePkgsList,
      depPackageFeatures,
      cmd == "build",
      requirements
    )
    if transitiveUnsupported {
      hadUnsupportedDep = true
    }
  }

  val depNativeLibs: List[NativeLibDecl] = if targetIsNative(target) {
    depNativeLibDecls(manifest, mfDir)
  } else {
    newList()
  }
  ResolvedManifestDeps(
    restoredDlls = restoredDlls,
    depTemplateSrcs = depTemplatePkgsList,
    nugetThirdPartyPaths = nugetThirdPartyPaths,
    nativeAssetPaths = nativeAssetPaths,
    hadWorkspaceError = false,
    hadUnbuiltLocalDep = hadUnbuiltLocalDep,
    hadUnsupportedDep = hadUnsupportedDep,
    nativeLibs = depNativeLibs,
    depPackageFeatures = depPackageFeatures,
    requirements = requirements
  )
}

/// Result of `injectMavenClasspathForJvm`: the previous `LYRIC_FFI_JARS`
/// value (restore via `restoreMavenClasspath` once the compile finishes;
/// `None` when nothing was injected) alongside the colon-joined classpath
/// string (`buildProject` reuses this to write `bin/module-path.txt`).
pub record MavenClasspathInjection {
  savedFfiJars: Option[String]
  classpathColonSep: String
}

/// For a JVM build, read the manifest's resolved Maven classpath
/// (`target/restore/jvm-classpath.txt`, written by `lyric restore`) and
/// inject it into `LYRIC_FFI_JARS` so the JVM auto-FFI resolver can locate
/// downloaded Maven JARs at compile time.  A missing classpath file is a
/// non-fatal warning when the manifest actually declares `[maven]` entries
/// (mirroring the historical `buildProject` behavior — an unrestored Maven
/// dependency surfaces as a normal downstream typecheck/link error, not a
/// hard stop here) and silent when it doesn't.
pub func injectMavenClasspathForJvm(mfDir: in String, manifest: in Mf.Manifest): MavenClasspathInjection {
  var mavenJarColonSep = ""
  val classpathFile = Path.join(Path.join(Path.join(mfDir, "target"), "restore"), "jvm-classpath.txt")
  match File.readText(classpathFile) {
    case Ok(text) -> {
      val trimmed = Str.trim(text)
      if trimmed.length > 0 {
        val lines = Str.split(trimmed, "\n")
        var li = 0
        while li < lines.length {
          val line = Str.trim(lines[li])
          if line.length > 0 {
            if mavenJarColonSep.length > 0 {
              mavenJarColonSep = mavenJarColonSep + ":"
            }
            mavenJarColonSep = mavenJarColonSep + line
          }
          li += 1
        }
      }
    }
    case Err(_) -> {
      val hasMaven = match manifest.maven { case Some(m) -> m.entries.count > 0; case None -> false }
      if hasMaven {
        printErr(
          "build: note: target/restore/jvm-classpath.txt not found; Maven JARs will not be available to the JVM emitter"
        )
        printErr("  run `lyric restore` first to download Maven dependencies")
      }
    }
  }
  var savedFfiJars: Option[String] = None
  if mavenJarColonSep.length > 0 {
    val prevFfi = match Environment.getVar("LYRIC_FFI_JARS") { case Ok(v) -> v; case Err(_) -> "" }
    savedFfiJars = Some(value = prevFfi)
    val injected = if prevFfi.length > 0 { prevFfi + ":" + mavenJarColonSep } else { mavenJarColonSep }
    Environment.setVar("LYRIC_FFI_JARS", injected)
  }
  MavenClasspathInjection(savedFfiJars = savedFfiJars, classpathColonSep = mavenJarColonSep)
}

/// Restore `LYRIC_FFI_JARS` to the value `injectMavenClasspathForJvm`
/// captured, undoing its injection once a compile finishes.  A no-op when
/// nothing was injected (`None`).
///
/// #6301: every call site gates `injectMavenClasspathForJvm` behind
/// `case Jvm -> ...` (`cli_build.l`'s `buildOneNative` and
/// `buildProjectFromManifest`), so a `--target dotnet` build always passes
/// `None` here and this function is a pure no-op — it touches no file, no
/// environment variable, nothing that can throw.  A `BadImageFormatException`
/// / `MissingFieldException` observed on a `--target dotnet` build cannot
/// originate here; look at the concurrent DLL read/write paths instead
/// (`Msil.Bridge`'s `writeBytesAtomic` and `cli_shared.l`'s
/// `writeBytesAtomicBeside`, both fixed for exactly this symptom).
pub func restoreMavenClasspath(saved: in Option[String]): Unit {
  match saved {
    case Some(prev) -> Environment.setVar("LYRIC_FFI_JARS", prev)
    case None -> ()
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §5. Workspace-member import resolution for single-file builds (#6503).
// ─────────────────────────────────────────────────────────────────────────────
/// Result of `resolveWorkspaceImportDeps` — the workspace members a
/// single-file build's imports name, resolved to already-built DLLs.
pub record WorkspaceImportDeps {
  /// "memberName\tdllPath" entries (same shape as
  /// `ResolvedManifestDeps.restoredDlls`).
  restoredDlls: List[String]
  /// The matched members' source packages, for cross-package aspect/wire
  /// template collection (same shape as `ResolvedManifestDeps.depTemplateSrcs`).
  depTemplateSrcs: List[Emitter.ProjectPackage]
  /// True when an import matched a workspace member whose DLL is not built —
  /// the build must fail loudly (with the member named in stderr) rather than
  /// compile the import leniently into runtime-invalid code.
  hadUnbuiltMember: Bool
  /// The `@cfg` features each `depTemplateSrcs` package is compiled with
  /// when bundled from source (`collectDepPackageFeatures`).
  depPackageFeatures: List[Pipe.PackageFeatureSet]
}

func emptyWorkspaceImportDeps(): WorkspaceImportDeps {
  val noFeatures: List[Pipe.PackageFeatureSet] = newList()
  WorkspaceImportDeps(
    restoredDlls = newList(),
    depTemplateSrcs = newList(),
    hadUnbuiltMember = false,
    depPackageFeatures = noFeatures
  )
}

/// True for package heads that resolve through the compiler / stdlib
/// bundles, never through workspace members — skipped by the
/// package-key fallback below.  (An EXACT member-name match still wins for
/// `Lyric.*` ecosystem members like `Lyric.Docker` / `Lyric.Web`.)
func isBundleResolvedHead(name: in String): Bool {
  name == "Std" or Str.startsWith(name, "Std.") or name == "Lyric" or Str.startsWith(name, "Lyric.") or name == "Msil" or
    Str.startsWith(name, "Msil.") or
    name == "Jvm" or
    Str.startsWith(name, "Jvm.")
}

/// Build the package-name → member index for the fallback matching: each
/// member manifest's `[project.packages]` keys, read ONCE per resolution
/// call (a per-import scan would re-read every member manifest per
/// unresolvable import).  Entries are "packageName\tmemberIndex".
func buildMemberPackageIndex(ctx: in Ws.WorkspaceContext): Map[String, Int] {
  val index: Map[String, Int] = newMap()
  var mi = 0
  while mi < ctx.members.count {
    val member = ctx.members[mi]
    val mToml = Path.join(member.dir, "lyric.toml")
    match File.readText(mToml) {
      case Err(_) -> ()
      case Ok(mText) -> {
        match Mf.parseManifest(mText, mToml) {
          case Err(_) -> ()
          case Ok(mMf) -> {
            match mMf.project {
              case None -> ()
              case Some(proj) -> {
                var pi = 0
                while pi < proj.packages.count {
                  if not index.containsKey(proj.packages[pi].name) {
                    index.add(proj.packages[pi].name, mi)
                  }
                  pi += 1
                }
              }
            }
          }
        }
      }
    }
    mi += 1
  }
  index
}

/// #6503: resolve a single-file build's imports against the enclosing
/// workspace's MEMBERS, using already-built member DLLs only.
///
/// Before this, a single file inside the workspace importing a member
/// library (`examples/docker_client.l` → `import Lyric.Docker`) compiled
/// with NO dependency contribution at all: the checker typed every
/// `Docker.*` reference leniently, codegen emitted unresolved-call
/// fallbacks, and the "successful" build crashed with
/// `InvalidProgramException` at runtime — the silent-miscompile class
/// #6503 documents.  Matching imports to members makes such builds
/// compile against the real restored types (annotations included).
///
/// Deliberately does NOT build members implicitly: D123's single-file
/// contract ("single-file mode never triggers an implicit restore") is
/// preserved by requiring the member DLL to already exist — an unbuilt
/// matched member fails the build loudly with the exact command to run,
/// which is strictly better than the silent runtime-invalid output it
/// replaces.  `alreadySeen` carries dep names the nearby manifest already
/// resolved so a declared dependency is never double-restored.
///
/// `target` gates the DLL bookkeeping the same way `resolveManifestDependencies`'s
/// `dllMatters` does (#6697/#6750/#6771): a matched member's `bin/<name>.dll`
/// is always an MSIL PE, never a JVM-compatible JAR, so on Jvm it is never
/// added to `restoredDlls` and its absence (or dotnet-only staleness) is not
/// fatal — the member's SOURCE (collected into `depTemplateSrcs` unconditionally)
/// is compiled straight into the bundle instead, matching the manifest leg.
pub func resolveWorkspaceImportDeps(
  sourceText: in String,
  sourceDir: in String,
  alreadySeen: in List[String],
  target: in Emitter.CompileTarget,
): WorkspaceImportDeps {
  val ctx = match Ws.findWorkspaceRoot(sourceDir) { case None -> return emptyWorkspaceImportDeps(); case Some(c) -> c }
  val restored: List[String] = newList()
  val templates: List[Emitter.ProjectPackage] = newList()
  val memberFeatures: List[Pipe.PackageFeatureSet] = newList()
  // A single-file build takes no `--features` for its workspace members.
  val noCliFeatures: List[String] = newList()
  var hadUnbuilt = false
  val seen: List[String] = newList()
  var ai = 0
  while ai < alreadySeen.count {
    seen.add(alreadySeen[ai])
    ai += 1
  }
  val dllMatters = match target { case Emitter.Jvm -> false; case _ -> true }
  val importNames = importedPackageNames(sourceText)
  // Lazily built on the first fallback-eligible import: exact member-name
  // matches never need it, and most single-file builds import nothing that
  // reaches the fallback.
  var pkgIndexBuilt = false
  var pkgIndex: Map[String, Int] = newMap()
  var ii = 0
  while ii < importNames.count {
    val name = importNames[ii]
    if not (name == "Std" or Str.startsWith(name, "Std.")) {
      var memberOpt: Option[Ws.WorkspaceMember] = Ws.findMember(ctx.members, name)
      match memberOpt {
        case Some(_) -> ()
        case None -> {
          if not isBundleResolvedHead(name) {
            if not pkgIndexBuilt {
              pkgIndex = buildMemberPackageIndex(ctx)
              pkgIndexBuilt = true
            }
            match mapGet(pkgIndex, name) {
              case Some(midx) -> {
                memberOpt = Some(value = ctx.members[midx])
              }
              case None -> ()
            }
          }
        }
      }
      match memberOpt {
        case None -> ()
        case Some(member) -> {
          if not stringListContains(seen, member.name) {
            if dllMatters {
              val mToml = Path.join(member.dir, "lyric.toml")
              val dllName = match File.readText(mToml) {
                case Err(_) -> member.name + ".dll"
                case Ok(mText) -> match Mf.parseManifest(mText, mToml) {
                  case Err(_) -> member.name + ".dll"
                  case Ok(mMf) -> match mMf.project {
                    case Some(p) -> match p.outputAssembly {
                      case Some(asm) -> asm
                      case None -> p.name + ".dll"
                    }
                    case None -> mMf.packageSection.name + ".dll"
                  }
                }
              }
              val dllPath = Path.join(Path.join(member.dir, "bin"), dllName)
              if File.fileExists(dllPath) {
                restored.add(member.name + "\t" + dllPath)
                seen.add(member.name)
                collectTransitiveDepDlls(member.dir, Some(value = ctx), lockFileOf(member.dir, Some(value = ctx)), seen, restored)
                collectDepTemplateSources(member.dir, member.name, templates)
              } else {
                printErr(
                  "build: import '" + name + "' names workspace member '" + member.name + "' but its DLL is not built (" + dllPath +
                    "). Run `lyric build --manifest " +
                    mToml +
                    "` first — single-file builds never build members implicitly (D123)."
                )
                hadUnbuilt = true
              }
            } else {
              // Jvm: the member's `bin/<name>.dll` (if any) is an MSIL PE,
              // never a JVM-compatible artifact, so it is neither restored
              // nor required to exist — only the member's SOURCE matters,
              // compiled straight into the bundle by the caller (#6771).
              seen.add(member.name)
              collectDepTemplateSources(member.dir, member.name, templates)
              collectDepPackageFeatures(member.dir, noCliFeatures, false, target, memberFeatures)
            }
          }
        }
      }
    }
    ii += 1
  }
  WorkspaceImportDeps(
    restoredDlls = restored,
    depTemplateSrcs = templates,
    hadUnbuiltMember = hadUnbuilt,
    depPackageFeatures = memberFeatures
  )
}

// ── Target support (`[package] targets`, issue #9030) ─────────────────────────
/// The F0054 refusal: the package being built does not support `--target`.
func unsupportedTargetMessage(pkg: in Mf.PackageSection, mfPath: in String, targetName: in String): String {
  "error[F0054]: package '" + pkg.name + "' (" + mfPath + ") supports targets [" + Mf.packageTargetsText(pkg) +
    "] and cannot be built for --target " +
    targetName
}

/// The F0055 refusal: a (transitive) dependency does not support `--target`.
/// `chain` is the path from the package being built down to the dependency.
func unsupportedDependencyTargetMessage(dep: in Mf.PackageSection, chain: in String, targetName: in String): String {
  "error[F0055]: dependency '" + dep.name + "' supports targets [" + Mf.packageTargetsText(dep) +
    "] and cannot be linked into a --target " +
    targetName +
    " build (" +
    chain +
    ")"
}

/// F0055 for a package whose `.nuspec` tags exclude `targetName`; `chain` ends
/// with the package.  A package with no target tags predates the field and
/// supports every target.
pub func nuspecTargetError(nuspec: in String, name: in String, chain: in String, targetName: in String): Option[String] {
  val tags = Mf.nuspecTags(nuspec)
  if Mf.tagsSupportTarget(tags, targetName) {
    return None
  }
  val declared = match Mf.targetsFromTags(tags) { case Some(ts) -> Mf.joinNames(ts); case None -> "all" }
  Some(
    value = "error[F0055]: dependency '" + name + "' supports targets [" + declared +
      "] and cannot be linked into a --target " +
      targetName +
      " build (" +
      chain +
      ")"
  )
}

func nugetIdIsPlain(s: in String): Bool {
  if s.length == 0 {
    return false
  }
  var i = 0
  while i < s.length {
    val c = Str.charAtOrReplacement(s, i)
    if not ((c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9') or c == '.' or c == '-' or c == '_') {
      return false
    }
    i += 1
  }
  true
}

/// The `.nuspec` of a package from nuget.org's flat container, read before the
/// package is downloaded.  `None` when the package is not on nuget.org (a
/// private feed), the host is unreachable or the name is not a plain package id.
func fetchRegistryNuspec(name: in String, version: in String): Option[String] {
  if not (nugetIdIsPlain(name) and nugetIdIsPlain(version)) {
    return None
  }
  val id = name.toLower()
  val args: List[String] = newList()
  args.add("-fsSL")
  args.add("--max-time")
  args.add("20")
  args.add("https://api.nuget.org/v3-flatcontainer/" + id + "/" + version.toLower() + "/" + id + ".nuspec")
  val raw = ProcessCapture.runCapture("curl", args, "")
  if Str.contains(raw, "<package") {
    Some(value = raw)
  } else {
    None
  }
}

func registryNuspec(name: in String, version: in String, remote: in Bool): Option[String] {
  if remote {
    return fetchRegistryNuspec(name, version)
  }
  match nugetPackageDir(name, version) {
    case Some(dir) -> if File.dirExists(dir) { restoredNuspecText(dir) } else { None }
    case None -> None
  }
}

/// A registry package, then the packages its `.nuspec` depends on, each read
/// from the restored package folder or, with `remote`, from nuget.org.
func registryTargetError(
  name: in String,
  version: in String,
  chain: in String,
  targetName: in String,
  seen: in List[String],
  remote: in Bool,
): Option[String] {
  val nuspec = match registryNuspec(name, version, remote) { case Some(t) -> t; case None -> return None }
  match nuspecTargetError(nuspec, name, chain, targetName) {
    case Some(msg) -> return Some(value = msg)
    case None -> ()
  }
  val deps = Mf.nuspecDependencies(nuspec)
  var i = 0
  while i < deps.count {
    val d = deps[i]
    i += 1
    if stringListContains(seen, d.id) {
      continue
    }
    seen.add(d.id)
    match registryTargetError(d.id, d.version, chain + " -> " + d.id, targetName, seen, remote) {
      case Some(msg) -> return Some(value = msg)
      case None -> ()
    }
  }
  None
}

func manifestAt(dir: in String): Option[Mf.Manifest] {
  val tomlPath = Path.join(dir, "lyric.toml")
  match File.readText(tomlPath) {
    case Err(_) -> None
    case Ok(text) -> match Mf.parseManifest(text, tomlPath) { case Ok(m) -> Some(value = m); case Err(_) -> None }
  }
}

/// F0055 for the dependencies of `mf`, transitively: path and workspace
/// dependencies from their manifests, restored git checkouts from theirs,
/// registry packages from their `.nuspec` tags and `.nuspec` dependencies.
/// With `remote`, registry packages are read from nuget.org instead of the
/// restored folders and git dependencies are skipped (nothing is checked out
/// yet), so the answer can come before anything is downloaded.
func depsTargetError(
  mf: in Mf.Manifest,
  mfDir: in String,
  wsCtxOpt: in Option[Ws.WorkspaceContext],
  lf: in LF.LockFile,
  targetName: in String,
  chain: in String,
  seen: in List[String],
  remote: in Bool,
): Option[String] {
  var i = 0
  while i < mf.deps.count {
    val dep = mf.deps[i]
    i += 1
    if stringListContains(seen, dep.name) {
      continue
    }
    seen.add(dep.name)
    val depChain = chain + " -> " + dep.name
    val depDir: Option[String] = match dep.source {
      case Mf.DepSource.Registry(version) -> {
        match registryTargetError(dep.name, version, depChain, targetName, seen, remote) {
          case Some(msg) -> return Some(value = msg)
          case None -> ()
        }
        None
      }
      case Mf.DepSource.Git(_, _, _, _) -> if remote {
        None
      } else {
        restoredDepDir(dep, lf)
      }
      case _ -> linkedDepDir(dep, mfDir, wsCtxOpt, lf)
    }
    match depDir {
      case None -> ()
      case Some(dir) -> match manifestAt(dir) {
        case None -> ()
        case Some(depMf) -> {
          if not Mf.packageSupportsTarget(depMf.packageSection, targetName) {
            return Some(value = unsupportedDependencyTargetMessage(depMf.packageSection, depChain, targetName))
          }
          match depsTargetError(depMf, dir, wsCtxOpt, lf, targetName, depChain, seen, remote) {
            case Some(msg) -> return Some(value = msg)
            case None -> ()
          }
        }
      }
    }
  }
  None
}

/// Checks `[package] targets` for a build, test or run of the manifest at
/// `mfPath` for backend `targetName` ("dotnet", "jvm" or "native"): the package
/// itself (F0054), then every dependency, transitively (F0055): path and
/// workspace dependencies, and the registry and git dependencies that are
/// already restored (`restoredTargetSupportError`).
pub func targetSupportError(mfPath: in String, manifest: in Mf.Manifest, targetName: in String): Option[String] {
  if not Mf.packageSupportsTarget(manifest.packageSection, targetName) {
    return Some(value = unsupportedTargetMessage(manifest.packageSection, mfPath, targetName))
  }
  restoredTargetSupportError(mfPath, manifest, targetName)
}

func targetErrorOfManifest(
  mfPath: in String, manifest: in Mf.Manifest, targetName: in String, remote: in Bool
): Option[String] {
  val mfDir = Path.dirname(mfPath)
  val wsCtxOpt = Ws.findWorkspaceRoot(mfDir)
  val seen: List[String] = newList()
  depsTargetError(
    manifest,
    mfDir,
    wsCtxOpt,
    lockFileOf(mfDir, wsCtxOpt),
    targetName,
    manifest.packageSection.name,
    seen,
    remote
  )
}

// ── Target support of restored dependencies (issue #9031) ─────────────────────
func restoredNuspecText(pkgDir: in String): Option[String] {
  val files = match File.listFiles(pkgDir) { case Ok(fs) -> fs; case Err(_) -> return None }
  var i = 0
  while i < files.count {
    if Str.endsWith(files[i], ".nuspec") {
      match File.readText(files[i]) {
        case Ok(text) -> return Some(value = text)
        case Err(_) -> return None
      }
    }
    i += 1
  }
  None
}

/// F0055 for the dependencies of `manifest`, once restored, transitively: a
/// registry package is read from the `lyric-target-<t>` tags `lyric publish`
/// wrote into its `.nuspec` (and so are the packages that `.nuspec` depends
/// on), a git checkout from its `lyric.toml`.  A package with no target tags
/// predates the field and supports every target, as does a dependency that is
/// not restored yet.  Call after `lyric restore`.
pub func restoredTargetSupportError(mfPath: in String, manifest: in Mf.Manifest, targetName: in String): Option[String] {
  targetErrorOfManifest(mfPath, manifest, targetName, false)
}

/// F0055 for the registry dependencies of `manifest`, transitively, from the
/// `.nuspec` files nuget.org serves, so `lyric restore --target` can stop
/// before it downloads a package the target cannot link.  Best effort: a
/// package nuget.org does not serve is left to `restoredTargetSupportError`.
pub func preRestoreTargetError(mfPath: in String, manifest: in Mf.Manifest, targetName: in String): Option[String] {
  targetErrorOfManifest(mfPath, manifest, targetName, true)
}
