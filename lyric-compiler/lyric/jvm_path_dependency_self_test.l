//! jvm_path_dependency_self_test.l — regression coverage for #6264: on
//! `--target jvm`, a project declaring a local `[dependencies]` entry
//! (`Dep = { path = "../dep" }`) used to compile as if the dependency's code
//! didn't exist — only its `pub aspect` / `pub wire` templates were
//! consumed, so any reference to the dependency's ordinary functions/types
//! type-checked as unknown or crashed at runtime with `NoClassDefFoundError`.
//!
//! The core compile mechanism (a path dependency's SOURCE, not its DLL, is
//! compiled directly into the JVM bundle) was already fixed as a side effect
//! of #6136 (D-progress-720): `resolveManifestDependencies` collects a
//! `path` dependency's package sources into `depTemplateSrcs`
//! unconditionally, and `buildProjectFromManifest` / `emitSingleFileOrProject`
//! append those collected packages to the bundle for `target = Jvm`. What
//! #6264 fixes ON TOP of that: `resolveManifestDependencies`'s Path branch
//! still treated an unbuilt `.dll` as FATAL (`hadUnbuiltLocalDep`)
//! regardless of target — a Dotnet-only concern (the JVM bundler never
//! reads `restoredDllPaths`) — which blocked
//! `emitSingleFileOrProject`'s single-file build path (every caller now
//! gates on `hadUnbuiltLocalDep`, #8574) for a `--target jvm` build of a
//! FRESH checkout whose path dependency had never been built for
//! `--target dotnet` first. Both fixtures below never build the
//! dependency's own DLL, confirming the fresh-checkout scenario the issue's
//! acceptance criteria describes.
//!
//! Run in CI via:
//!   lyric test lyric-compiler/lyric/jvm_path_dependency_self_test.l
@test_module
package Lyric.JvmPathDependencySelfTest

import Std.Core
import Std.Collections
import Std.Errors
import Std.File as File
import Std.String as Str
import Std.Path as Path
import Std.ProcessCapture as Capture
import Std.Testing
import Std.Uuid
import Std.Environment as Environment
import Lyric.Cli as Cli
import Lyric.Emitter as Emitter
import Lyric.Manifest as Mf

func tempBase(): String {
  Environment.getVarOrDefault("TMPDIR", Environment.getVarOrDefault("TEMP", Environment.getVarOrDefault("TMP", "/tmp")))
}

func freshTempDir(label: in String): String {
  val root = Path.join(tempBase(), "lyric-jvm-pathdep-" + label + "-" + uuidToString(newUuid()))
  match File.createDir(root) {
    case Ok(_) -> ()
    case Err(e) -> panic("cannot create temp dir " + root + ": " + IOError.message(e))
  }
  root
}

func cleanup(dir: in String): Unit {
  match File.deleteDirRecursive(dir) {
    case Ok(_) -> ()
    case Err(_) -> ()
  }
}

func writeFileOrPanic(path: in String, content: in String): Unit {
  match File.writeText(path, content) {
    case Ok(_) -> ()
    case Err(e) -> panic("cannot write " + path + ": " + IOError.message(e))
  }
}

func mkPackageDir(root: in String, name: in String, tomlBody: in String): String {
  val dir = Path.join(root, name)
  match File.createDir(dir) {
    case Ok(_) -> ()
    case Err(e) -> panic("cannot create package dir " + dir + ": " + IOError.message(e))
  }
  writeFileOrPanic(Path.join(dir, "lyric.toml"), tomlBody)
  dir
}

func runJarAndAssertGreeting(jarPath: in String, label: in String): Unit {
  val args: List[String] = newList()
  args.add("-jar")
  args.add(jarPath)
  val result = Capture.runCaptureWithDiagnostics("java", args, "")
  assertEqualInt(result.exitCode, 0, label + ": exit 0 (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "hello-from-path-dep", label + ": calls the function defined in the dependency")
}

// ─── Manifest (multi-package project) path: `App` declares `[project.packages]`
// AND a `path = "../Dep"` dependency, mirroring `lyric build --manifest
// app/lyric.toml --target jvm` on a real multi-file project.
test "buildProject: --target jvm compiles a path dependency's code into the bundle and it runs (#6264)" {
  val root = freshTempDir("manifest")
  defer {
    cleanup(root)
  }
  val depDir = mkPackageDir(
    root,
    "Dep",
    "[package]\n" + "name = \"Fixture.PathDep\"\n" + "version = \"0.1.0\"\n" + "\n" + "[project]\n" +
      "name = \"Fixture.PathDep\"\n" +
      "output_assembly = \"PathDep.dll\"\n" +
      "\n" +
      "[project.packages]\n" +
      "\"Fixture.PathDep\" = \"src/dep.l\"\n"
  )
  match File.createDir(Path.join(depDir, "src")) {
    case Ok(_) -> ()
    case Err(e) -> panic("cannot create dep src dir: " + IOError.message(e))
  }
  writeFileOrPanic(
    Path.join(depDir, "src/dep.l"),
    "package Fixture.PathDep\n\npub func pathDepGreeting(): String {\n  \"hello-from-path-dep\"\n}\n"
  )

  val appDir = mkPackageDir(
    root,
    "App",
    "[package]\n" + "name = \"Fixture.PathApp\"\n" + "version = \"0.1.0\"\n" + "\n" + "[project]\n" +
      "name = \"Fixture.PathApp\"\n" +
      "output_assembly = \"PathApp.dll\"\n" +
      "\n" +
      "[project.packages]\n" +
      "\"Fixture.PathApp\" = \"src/app.l\"\n" +
      "\n" +
      "[dependencies]\n" +
      "\"Fixture.PathDep\" = { path = \"../Dep\" }\n"
  )
  match File.createDir(Path.join(appDir, "src")) {
    case Ok(_) -> ()
    case Err(e) -> panic("cannot create app src dir: " + IOError.message(e))
  }
  writeFileOrPanic(
    Path.join(appDir, "src/app.l"),
    "package Fixture.PathApp\n\nimport Std.Console as Console\nimport Fixture.PathDep\n\nfunc main(): Int {\n  Console.println(pathDepGreeting())\n  0\n}\n"
  )

  // Never build Dep's own DLL: the fresh-checkout scenario the acceptance
  // criteria describes. A pre-#6264 `--target dotnet` build would have
  // needed it; `--target jvm` never should.
  assertFalse(
    File.fileExists(Path.join(Path.join(depDir, "bin"), "PathDep.dll")),
    "sanity: the path dependency's own DLL is never built for this fixture"
  )

  val noFeatures: List[String] = newList()
  val noDefines: List[String] = newList()
  val noPre: Option[Cli.ResolvedManifestDeps] = None
  val rc = Cli.buildProject(
    Path.join(appDir, "lyric.toml"),
    None,
    Emitter.Jvm,
    noFeatures,
    false,
    false,
    true,
    None,
    noPre,
    noDefines
  )
  assertEqualInt(
    rc,
    0,
    "buildProject: a --target jvm manifest build with a path dependency succeeds without building the dep's DLL"
  )
  val jarPath = Path.join(Path.join(appDir, "bin"), "PathApp.dll")
  assertTrue(File.fileExists(jarPath), "buildProject: the Jvm build produced an output artifact")
  runJarAndAssertGreeting(jarPath, "buildProject output")
}

// ─── Regression for #6697 (review CRITICAL on #3094's JVM restored-dep
// pipeline): a path dependency's `.dll` is always an MSIL PE — never a
// JVM-compatible JAR. Before the fix, `resolveManifestDependencies` fed that
// `.dll` into `restoredDllPaths` whenever it happened to already exist on
// disk (regardless of target), and `emitProjectJvmInProcess`'s restored-dep
// loop (added by #3094 in this same PR) tried to read it as a JAR's ZIP
// central directory via `Lyric.RestoredPackages.loadRestoredPackageJvm`,
// hard-failing the WHOLE `--target jvm` build with "restored JVM dep '...'
// failed to load: ...". This is a real, common sequence — not a contrived
// edge case: build the dependency for `--target dotnet` once (its `bin/*.dll`
// now exists), then build a *different* consumer of the SAME dependency for
// `--target jvm`. Exercised at the exact CLI entry point (`Cli.buildProject`)
// a real `lyric build --manifest ... --target jvm` invocation drives, not
// just the in-process `Emitter.emitProject` API surface — a fixture with a
// fabricated `.jar`-shaped `restoredDllPaths` entry (as
// `emitter_project_self_test.l`'s "restored dep wiring no crash" test uses)
// would not have caught this, because the CLI never even reaches the point
// of fabricating one.
test "buildProject: --target jvm build succeeds when the path dependency's --target dotnet DLL already exists on disk (#6697)" {
  val root = freshTempDir("manifest-stray-dll")
  defer {
    cleanup(root)
  }
  val depDir = mkPackageDir(
    root,
    "Dep3",
    "[package]\n" + "name = \"Fixture.PathDep3\"\n" + "version = \"0.1.0\"\n" + "\n" + "[project]\n" +
      "name = \"Fixture.PathDep3\"\n" +
      "output_assembly = \"PathDep3.dll\"\n" +
      "\n" +
      "[project.packages]\n" +
      "\"Fixture.PathDep3\" = \"src/dep3.l\"\n"
  )
  match File.createDir(Path.join(depDir, "src")) {
    case Ok(_) -> ()
    case Err(e) -> panic("cannot create dep3 src dir: " + IOError.message(e))
  }
  writeFileOrPanic(
    Path.join(depDir, "src/dep3.l"),
    "package Fixture.PathDep3\n\npub func pathDepGreeting(): String {\n  \"hello-from-path-dep\"\n}\n"
  )

  // Build the dependency for --target dotnet FIRST, so its `bin/PathDep3.dll`
  // (a real MSIL PE) exists on disk before the JVM consumer build runs — the
  // real-world sequence #6697 describes.
  val noFeatures: List[String] = newList()
  val noDefines: List[String] = newList()
  val noPreDep: Option[Cli.ResolvedManifestDeps] = None
  val depRc = Cli.buildProject(
    Path.join(depDir, "lyric.toml"),
    None,
    Emitter.Dotnet,
    noFeatures,
    false,
    false,
    true,
    None,
    noPreDep,
    noDefines
  )
  assertEqualInt(depRc, 0, "buildProject: the path dependency itself builds on --target dotnet")
  val depDllPath = Path.join(Path.join(depDir, "bin"), "PathDep3.dll")
  assertTrue(File.fileExists(depDllPath), "sanity: the path dependency's --target dotnet DLL now exists on disk")

  val appDir = mkPackageDir(
    root,
    "App3",
    "[package]\n" + "name = \"Fixture.PathApp3\"\n" + "version = \"0.1.0\"\n" + "\n" + "[project]\n" +
      "name = \"Fixture.PathApp3\"\n" +
      "output_assembly = \"PathApp3.dll\"\n" +
      "\n" +
      "[project.packages]\n" +
      "\"Fixture.PathApp3\" = \"src/app.l\"\n" +
      "\n" +
      "[dependencies]\n" +
      "\"Fixture.PathDep3\" = { path = \"../Dep3\" }\n"
  )
  match File.createDir(Path.join(appDir, "src")) {
    case Ok(_) -> ()
    case Err(e) -> panic("cannot create app3 src dir: " + IOError.message(e))
  }
  writeFileOrPanic(
    Path.join(appDir, "src/app.l"),
    "package Fixture.PathApp3\n\nimport Std.Console as Console\nimport Fixture.PathDep3\n\nfunc main(): Int {\n  Console.println(pathDepGreeting())\n  0\n}\n"
  )

  val noPreApp: Option[Cli.ResolvedManifestDeps] = None
  val appRc = Cli.buildProject(
    Path.join(appDir, "lyric.toml"),
    None,
    Emitter.Jvm,
    noFeatures,
    false,
    false,
    true,
    None,
    noPreApp,
    noDefines
  )
  assertEqualInt(
    appRc,
    0,
    "buildProject: a --target jvm manifest build must not crash just because the SAME path dependency has a " +
      "stray --target dotnet DLL on disk from an earlier build (#6697)"
  )
  val jarPath = Path.join(Path.join(appDir, "bin"), "PathApp3.dll")
  assertTrue(
    File.fileExists(jarPath),
    "buildProject: the Jvm build produced an output artifact despite the stray dep DLL"
  )
  runJarAndAssertGreeting(jarPath, "buildProject output (#6697 stray-DLL fixture)")
}

// ─── Single-file path: a bare `.l` file sitting next to a manifest that
// declares ONLY `[dependencies]` (no `[project.packages]` of its own) — the
// `emitSingleFileOrProject` leg `Cli.buildOne` routes through. This is the
// path `resolveManifestDependencies`'s pre-#6264 `hadUnbuiltLocalDep`
// fatality actually gated: `emitSingleFileOrProject` is the only caller
// that checks it.
test "buildOne: --target jvm single-file build near a manifest resolves a path dependency without its DLL (#6264)" {
  val root = freshTempDir("singlefile")
  defer {
    cleanup(root)
  }
  val depDir = mkPackageDir(
    root,
    "Dep2",
    "[package]\n" + "name = \"Fixture.PathDep2\"\n" + "version = \"0.1.0\"\n" + "\n" + "[project]\n" +
      "name = \"Fixture.PathDep2\"\n" +
      "output_assembly = \"PathDep2.dll\"\n" +
      "\n" +
      "[project.packages]\n" +
      "\"Fixture.PathDep2\" = \"src/dep2.l\"\n"
  )
  match File.createDir(Path.join(depDir, "src")) {
    case Ok(_) -> ()
    case Err(e) -> panic("cannot create dep2 src dir: " + IOError.message(e))
  }
  writeFileOrPanic(
    Path.join(depDir, "src/dep2.l"),
    "package Fixture.PathDep2\n\npub func pathDepGreeting(): String {\n  \"hello-from-path-dep\"\n}\n"
  )

  val appDir = Path.join(root, "App2")
  match File.createDir(appDir) {
    case Ok(_) -> ()
    case Err(e) -> panic("cannot create app2 dir: " + IOError.message(e))
  }
  val appMfPath = Path.join(appDir, "lyric.toml")
  writeFileOrPanic(
    appMfPath,
    "[package]\n" + "name = \"Fixture.PathApp2\"\n" + "version = \"0.1.0\"\n" + "\n" + "[dependencies]\n" +
      "\"Fixture.PathDep2\" = { path = \"../Dep2\" }\n"
  )
  val appSrcPath = Path.join(appDir, "app2.l")
  writeFileOrPanic(
    appSrcPath,
    "package Fixture.PathApp2\n\nimport Std.Console as Console\nimport Fixture.PathDep2\n\nfunc main(): Int {\n  Console.println(pathDepGreeting())\n  0\n}\n"
  )

  assertFalse(
    File.fileExists(Path.join(Path.join(depDir, "bin"), "PathDep2.dll")),
    "sanity: the path dependency's own DLL is never built for this fixture"
  )

  val jarPath = Path.join(appDir, "app2.jar")
  val rc = Cli.buildOne(appSrcPath, jarPath, Emitter.Jvm, Some(value = appMfPath))
  assertEqualInt(
    rc,
    0,
    "buildOne: a --target jvm single-file build with an unbuilt path dependency succeeds — previously " +
      "'build failed (unresolved dependency ...)' even though Jvm never needed the dep's DLL (#6264)"
  )
  assertTrue(File.fileExists(jarPath), "buildOne: the Jvm build produced an output artifact")
  runJarAndAssertGreeting(jarPath, "buildOne output")
}

// ─── Regression guard: the manifest fixture still builds on --target dotnet
// via the restored-DLL path once the dependency IS built first.
test "buildProject: the same path-dependency fixture still builds on --target dotnet once the dep is built (regression guard)" {
  val root = freshTempDir("manifest-dotnet")
  defer {
    cleanup(root)
  }
  val depDir = mkPackageDir(
    root,
    "Dep",
    "[package]\n" + "name = \"Fixture.PathDep\"\n" + "version = \"0.1.0\"\n" + "\n" + "[project]\n" +
      "name = \"Fixture.PathDep\"\n" +
      "output_assembly = \"PathDep.dll\"\n" +
      "\n" +
      "[project.packages]\n" +
      "\"Fixture.PathDep\" = \"src/dep.l\"\n"
  )
  match File.createDir(Path.join(depDir, "src")) {
    case Ok(_) -> ()
    case Err(e) -> panic("cannot create dep src dir: " + IOError.message(e))
  }
  writeFileOrPanic(
    Path.join(depDir, "src/dep.l"),
    "package Fixture.PathDep\n\npub func pathDepGreeting(): String {\n  \"hello-from-path-dep\"\n}\n"
  )

  val appDir = mkPackageDir(
    root,
    "App",
    "[package]\n" + "name = \"Fixture.PathApp\"\n" + "version = \"0.1.0\"\n" + "\n" + "[project]\n" +
      "name = \"Fixture.PathApp\"\n" +
      "output_assembly = \"PathApp.dll\"\n" +
      "\n" +
      "[project.packages]\n" +
      "\"Fixture.PathApp\" = \"src/app.l\"\n" +
      "\n" +
      "[dependencies]\n" +
      "\"Fixture.PathDep\" = { path = \"../Dep\" }\n"
  )
  match File.createDir(Path.join(appDir, "src")) {
    case Ok(_) -> ()
    case Err(e) -> panic("cannot create app src dir: " + IOError.message(e))
  }
  writeFileOrPanic(
    Path.join(appDir, "src/app.l"),
    "package Fixture.PathApp\n\nimport Std.Console as Console\nimport Fixture.PathDep\n\nfunc main(): Int {\n  Console.println(pathDepGreeting())\n  0\n}\n"
  )

  val noFeatures: List[String] = newList()
  val noDefines: List[String] = newList()
  val noPreDep: Option[Cli.ResolvedManifestDeps] = None
  val depRc = Cli.buildProject(
    Path.join(depDir, "lyric.toml"),
    None,
    Emitter.Dotnet,
    noFeatures,
    false,
    false,
    true,
    None,
    noPreDep,
    noDefines
  )
  assertEqualInt(depRc, 0, "buildProject: the path dependency itself builds on --target dotnet")

  val noPreApp: Option[Cli.ResolvedManifestDeps] = None
  val appRc = Cli.buildProject(
    Path.join(appDir, "lyric.toml"),
    None,
    Emitter.Dotnet,
    noFeatures,
    false,
    false,
    true,
    None,
    noPreApp,
    noDefines
  )
  assertEqualInt(appRc, 0, "buildProject: --target dotnet still builds the path-dependency fixture")
}

// ─── The OTHER half of #6264's diagnostic-policy change: a path
// dependency's SOURCE (as opposed to its DLL) failing to read must still be
// fatal on Jvm — unlike a merely-unbuilt DLL, Jvm has no fallback for a
// dependency it can't even read. Exercises `resolveManifestDependencies`
// directly (the precise unit under test — `hadUnbuiltLocalDep`'s two
// `if not dllMatters { hadUnbuiltLocalDep = true }` branches in the
// `pkgEntry.paths` / bare-`pkgEntry.path` source-read-failure arms),
// mirroring `cli_workspace_builder_self_test.l`'s #6136
// `resolveManifestDependencies` fixture-level test.
test "resolveManifestDependencies: a path dependency's unreadable source is fatal on --target jvm (#6264)" {
  val root = freshTempDir("srcfail")
  defer {
    cleanup(root)
  }
  // A [project.packages] entry naming a source file that is never written —
  // the manifest is well-formed, but the dependency's own source is not
  // actually readable, unlike the DLL-missing case the other tests above
  // cover.
  val depDir = mkPackageDir(
    root,
    "DepBroken",
    "[package]\n" + "name = \"Fixture.PathDepBroken\"\n" + "version = \"0.1.0\"\n" + "\n" + "[project]\n" +
      "name = \"Fixture.PathDepBroken\"\n" +
      "output_assembly = \"PathDepBroken.dll\"\n" +
      "\n" +
      "[project.packages]\n" +
      "\"Fixture.PathDepBroken\" = \"src/missing.l\"\n"
  )
  assertFalse(
    File.fileExists(Path.join(depDir, "src/missing.l")),
    "sanity: the dependency's declared source file is never written"
  )

  val appDir = Path.join(root, "AppBroken")
  match File.createDir(appDir) {
    case Ok(_) -> ()
    case Err(e) -> panic("cannot create appBroken dir: " + IOError.message(e))
  }
  val appMfPath = Path.join(appDir, "lyric.toml")
  writeFileOrPanic(
    appMfPath,
    "[package]\n" + "name = \"Fixture.PathAppBroken\"\n" + "version = \"0.1.0\"\n" + "\n" + "[dependencies]\n" +
      "\"Fixture.PathDepBroken\" = { path = \"../DepBroken\" }\n"
  )
  val appMfText = match File.readText(appMfPath) {
    case Ok(t) -> t
    case Err(e) -> panic("cannot read appBroken manifest: " + IOError.message(e))
  }
  val appManifest = match Mf.parseManifest(appMfText, appMfPath) {
    case Ok(m) -> m
    case Err(e) -> panic("cannot parse appBroken manifest: " + Mf.ManifestError.message(e))
  }

  val noFeatures: List[String] = newList()
  val resolvedJvm = Cli.resolveManifestDependencies(appManifest, appMfPath, Emitter.Jvm, noFeatures, false)
  assertTrue(
    resolvedJvm.hadUnbuiltLocalDep,
    "resolveManifestDependencies: an unreadable path-dependency source is fatal on --target jvm, even though a " +
      "merely-unbuilt DLL is not (#6264)"
  )

  val resolvedDotnet = Cli.resolveManifestDependencies(appManifest, appMfPath, Emitter.Dotnet, noFeatures, false)
  assertTrue(
    resolvedDotnet.hadUnbuiltLocalDep,
    "resolveManifestDependencies: an unreadable path-dependency source is (still) fatal on --target dotnet too " +
      "(regression guard — dotnet already fails here via the missing-DLL check, unaffected by #6264)"
  )
}

// End-to-end companion to the resolver-level test above: `buildProject`
// (`buildProjectFromManifest`) stops on `hadUnbuiltLocalDep` before
// compiling (#8574). The consumer deliberately never references the broken
// dependency, so the only thing that can fail this build is that early stop;
// before #8574 the build compiled on and succeeded here, and a consumer that
// did import the dependency buried the resolver's message under a downstream
// unresolved-call error.
test "buildProject: a path dependency's unreadable source stops the --target jvm manifest build before compiling (#6264, #8574)" {
  val root = freshTempDir("srcfail-e2e")
  defer {
    cleanup(root)
  }
  val depDir = mkPackageDir(
    root,
    "DepBroken2",
    "[package]\n" + "name = \"Fixture.PathDepBroken2\"\n" + "version = \"0.1.0\"\n" + "\n" + "[project]\n" +
      "name = \"Fixture.PathDepBroken2\"\n" +
      "output_assembly = \"PathDepBroken2.dll\"\n" +
      "\n" +
      "[project.packages]\n" +
      "\"Fixture.PathDepBroken2\" = \"src/missing.l\"\n"
  )

  val appDir = mkPackageDir(
    root,
    "AppBroken2",
    "[package]\n" + "name = \"Fixture.PathAppBroken2\"\n" + "version = \"0.1.0\"\n" + "\n" + "[project]\n" +
      "name = \"Fixture.PathAppBroken2\"\n" +
      "output_assembly = \"PathAppBroken2.dll\"\n" +
      "\n" +
      "[project.packages]\n" +
      "\"Fixture.PathAppBroken2\" = \"src/app.l\"\n" +
      "\n" +
      "[dependencies]\n" +
      "\"Fixture.PathDepBroken2\" = { path = \"../DepBroken2\" }\n"
  )
  match File.createDir(Path.join(appDir, "src")) {
    case Ok(_) -> ()
    case Err(e) -> panic("cannot create appBroken2 src dir: " + IOError.message(e))
  }
  writeFileOrPanic(
    Path.join(appDir, "src/app.l"),
    "package Fixture.PathAppBroken2\n\nimport Std.Console as Console\n\nfunc main(): Int {\n  Console.println(\"no dependency use\")\n  0\n}\n"
  )

  val noFeatures: List[String] = newList()
  val noDefines: List[String] = newList()
  val noPre: Option[Cli.ResolvedManifestDeps] = None
  val rc = Cli.buildProject(
    Path.join(appDir, "lyric.toml"),
    None,
    Emitter.Jvm,
    noFeatures,
    false,
    false,
    true,
    None,
    noPre,
    noDefines
  )
  assertTrue(
    rc != 0,
    "buildProject: an unreadable path-dependency source fails the --manifest --target jvm build even when no " +
      "consumer code references the dependency, because buildProjectFromManifest stops on hadUnbuiltLocalDep"
  )
}

// #8574, dotnet: a path dependency whose `bin/<name>.dll` was never built
// stops the `--manifest` build after `localDepNotBuiltMessage`, instead of
// compiling on into an unrelated unresolved-call error. As above, the
// consumer never references the dependency, so only the early stop fails it.
test "buildProject: an unbuilt path dependency stops the --target dotnet manifest build before compiling (#8574)" {
  val root = freshTempDir("unbuilt-dotnet")
  defer {
    cleanup(root)
  }
  val depDir = mkPackageDir(
    root,
    "DepUnbuilt",
    "[package]\n" + "name = \"Fixture.PathDepUnbuilt\"\n" + "version = \"0.1.0\"\n" + "\n" + "[project]\n" +
      "name = \"Fixture.PathDepUnbuilt\"\n" +
      "output_assembly = \"PathDepUnbuilt.dll\"\n" +
      "\n" +
      "[project.packages]\n" +
      "\"Fixture.PathDepUnbuilt\" = \"src/dep.l\"\n"
  )
  match File.createDir(Path.join(depDir, "src")) {
    case Ok(_) -> ()
    case Err(e) -> panic("cannot create depUnbuilt src dir: " + IOError.message(e))
  }
  writeFileOrPanic(
    Path.join(depDir, "src/dep.l"),
    "package Fixture.PathDepUnbuilt\n\npub func unbuiltGreeting(): String {\n  \"hi\"\n}\n"
  )

  val appDir = mkPackageDir(
    root,
    "AppUnbuilt",
    "[package]\n" + "name = \"Fixture.PathAppUnbuilt\"\n" + "version = \"0.1.0\"\n" + "\n" + "[project]\n" +
      "name = \"Fixture.PathAppUnbuilt\"\n" +
      "output_assembly = \"PathAppUnbuilt.dll\"\n" +
      "\n" +
      "[project.packages]\n" +
      "\"Fixture.PathAppUnbuilt\" = \"src/app.l\"\n" +
      "\n" +
      "[dependencies]\n" +
      "\"Fixture.PathDepUnbuilt\" = { path = \"../DepUnbuilt\" }\n"
  )
  match File.createDir(Path.join(appDir, "src")) {
    case Ok(_) -> ()
    case Err(e) -> panic("cannot create appUnbuilt src dir: " + IOError.message(e))
  }
  writeFileOrPanic(
    Path.join(appDir, "src/app.l"),
    "package Fixture.PathAppUnbuilt\n\nimport Std.Console as Console\n\nfunc main(): Int {\n  Console.println(\"no dependency use\")\n  0\n}\n"
  )

  val noFeatures: List[String] = newList()
  val noDefines: List[String] = newList()
  val noPre: Option[Cli.ResolvedManifestDeps] = None
  val rc = Cli.buildProject(
    Path.join(appDir, "lyric.toml"),
    None,
    Emitter.Dotnet,
    noFeatures,
    false,
    false,
    true,
    None,
    noPre,
    noDefines
  )
  assertTrue(rc != 0, "buildProject: an unbuilt path dependency fails the --manifest --target dotnet build")
  assertTrue(
    not File.fileExists(Path.join(appDir, "bin/PathAppUnbuilt.dll")),
    "buildProject: the build stops before emitting the consumer's DLL"
  )
}

func argv(args: in List[String]): slice[String] {
  args.toArray()
}

// ─── #6750: `lyric test --target jvm --manifest` had its OWN
// dependency-resolution copy in `cli/cli_test.l` (`cmdTestManifest`'s Path
// branch), never updated with the `dllMatters`-style gating #6697 applied to
// `resolveManifestDependencies` (`cli/workspace_builder.l`) and
// `emitSingleFileWithWorkspaceMembers` (`cli/cli_build.l`). A path
// dependency built once for `--target dotnet` (leaving a real MSIL PE at
// `bin/<name>.dll`) then consumed by `lyric test --target jvm --manifest`
// fed that `.dll` straight into `EmitProjectRequest.restoredDllPaths`,
// which `Jvm.Bridge`'s restored-dep loader (#3094,
// `Lyric.RestoredPackages.loadRestoredPackageJvm`) reads as a JAR — a hard
// build failure ("restored JVM dep '...' failed to load: restored DLL has
// no Lyric.Interface resource") instead of the source-recompilation path
// Jvm actually uses. Driven via `Cli.main([...])` (the real `lyric test`
// entry point) rather than a private helper, so this exercises the exact
// user-visible command.
test "lyric test --target jvm --manifest: a path dependency pre-built for --target dotnet does not feed its stray MSIL .dll into the JVM restored-dep loader (#6750)" {
  val root = freshTempDir("manifest-test-jvm")
  defer {
    cleanup(root)
  }
  val depDir = mkPackageDir(
    root,
    "Dep",
    "[package]\n" + "name = \"Fixture.PathDep3\"\n" + "version = \"0.1.0\"\n" + "\n" + "[project]\n" +
      "name = \"Fixture.PathDep3\"\n" +
      "output_assembly = \"PathDep3.dll\"\n" +
      "\n" +
      "[project.packages]\n" +
      "\"Fixture.PathDep3\" = \"src/dep.l\"\n"
  )
  match File.createDir(Path.join(depDir, "src")) {
    case Ok(_) -> ()
    case Err(e) -> panic("cannot create dep src dir: " + IOError.message(e))
  }
  writeFileOrPanic(
    Path.join(depDir, "src/dep.l"),
    "package Fixture.PathDep3\n\npub func pathDepGreeting(): String {\n  \"hello-from-path-dep\"\n}\n"
  )

  val appDir = mkPackageDir(
    root,
    "App",
    "[package]\n" + "name = \"Fixture.PathApp3\"\n" + "version = \"0.1.0\"\n" + "\n" + "[project]\n" +
      "name = \"Fixture.PathApp3\"\n" +
      "output_assembly = \"PathApp3.dll\"\n" +
      "\n" +
      "[project.packages]\n" +
      "\"Fixture.PathApp3\" = \"src/app.l\"\n" +
      "\n" +
      "[project.tests]\n" +
      "\"Fixture.PathApp3.Test\" = \"src/app_test.l\"\n" +
      "\n" +
      "[dependencies]\n" +
      "\"Fixture.PathDep3\" = { path = \"../Dep\" }\n"
  )
  match File.createDir(Path.join(appDir, "src")) {
    case Ok(_) -> ()
    case Err(e) -> panic("cannot create app src dir: " + IOError.message(e))
  }
  writeFileOrPanic(
    Path.join(appDir, "src/app.l"),
    "package Fixture.PathApp3\n\nimport Fixture.PathDep3\n\npub func greetSomeone(): String {\n  pathDepGreeting()\n}\n"
  )
  writeFileOrPanic(
    Path.join(appDir, "src/app_test.l"),
    "@test_module\npackage Fixture.PathApp3.Test\n\nimport Std.Testing\nimport Fixture.PathApp3\n\ntest \"greetSomeone returns the dep greeting\" {\n  assertEqual(greetSomeone(), \"hello-from-path-dep\", \"greeting matches\")\n}\n"
  )

  // Pre-build the dependency for `--target dotnet` — this is the exact
  // real-world sequence (build the dep for dotnet once, then run a
  // consumer's JVM test suite) that fed a real MSIL PE into the JVM
  // restored-dep loader before this fix.
  val noFeatures: List[String] = newList()
  val noDefines: List[String] = newList()
  val noPreDep: Option[Cli.ResolvedManifestDeps] = None
  val depRc = Cli.buildProject(
    Path.join(depDir, "lyric.toml"),
    None,
    Emitter.Dotnet,
    noFeatures,
    false,
    false,
    true,
    None,
    noPreDep,
    noDefines
  )
  assertEqualInt(depRc, 0, "sanity: the path dependency builds cleanly on --target dotnet")
  assertTrue(
    File.fileExists(Path.join(Path.join(depDir, "bin"), "PathDep3.dll")),
    "sanity: the path dependency's --target dotnet build leaves a real MSIL PE at bin/PathDep3.dll"
  )

  val testArgs: List[String] = newList()
  testArgs.add("test")
  testArgs.add("--target")
  testArgs.add("jvm")
  testArgs.add("--manifest")
  testArgs.add(Path.join(appDir, "lyric.toml"))
  val rc = Cli.main(argv(testArgs))
  assertEqualInt(
    rc,
    0,
    "lyric test --target jvm --manifest: succeeds and runs the test rather than crashing on 'restored JVM dep " +
      "... failed to load' when the path dependency was previously built for --target dotnet (#6750)"
  )
}

// ─── Regression for #6770: the topo dependency-BUILD loop in cli_test.l
// (distinct from #6750's read-path `dllMatters` gate above) built an
// unbuilt path dependency for whatever `testTarget` the current run used,
// unconditionally. Because `resolveDepDllPath` honors the manifest's
// `[project].output_assembly` verbatim regardless of target, a `--target
// jvm` run of a FRESH, never-built dependency wrote real JVM bytecode to
// `bin/<name>.dll` — the exact filename a later `--target dotnet` run
// expects an MSIL PE at. This proves the fix by running jvm THEN dotnet
// back-to-back against the same never-built dependency and asserting both
// succeed, with the dependency's bin/ directory never touched by the jvm
// run.
test "lyric test --target jvm --manifest: building a never-built path dependency for --target jvm does not poison bin/<name>.dll for a later --target dotnet run (#6770)" {
  val root = freshTempDir("manifest-test-jvm-poison")
  defer {
    cleanup(root)
  }
  val depDir = mkPackageDir(
    root,
    "Dep",
    "[package]\n" + "name = \"Fixture.PathDep4\"\n" + "version = \"0.1.0\"\n" + "\n" + "[project]\n" +
      "name = \"Fixture.PathDep4\"\n" +
      "output_assembly = \"PathDep4.dll\"\n" +
      "\n" +
      "[project.packages]\n" +
      "\"Fixture.PathDep4\" = \"src/dep.l\"\n"
  )
  match File.createDir(Path.join(depDir, "src")) {
    case Ok(_) -> ()
    case Err(e) -> panic("cannot create dep src dir: " + IOError.message(e))
  }
  writeFileOrPanic(
    Path.join(depDir, "src/dep.l"),
    "package Fixture.PathDep4\n\npub func pathDepGreeting(): String {\n  \"hello-from-path-dep-4\"\n}\n"
  )

  val appDir = mkPackageDir(
    root,
    "App",
    "[package]\n" + "name = \"Fixture.PathApp4\"\n" + "version = \"0.1.0\"\n" + "\n" + "[project]\n" +
      "name = \"Fixture.PathApp4\"\n" +
      "output_assembly = \"PathApp4.dll\"\n" +
      "\n" +
      "[project.packages]\n" +
      "\"Fixture.PathApp4\" = \"src/app.l\"\n" +
      "\n" +
      "[project.tests]\n" +
      "\"Fixture.PathApp4.Test\" = \"src/app_test.l\"\n" +
      "\n" +
      "[dependencies]\n" +
      "\"Fixture.PathDep4\" = { path = \"../Dep\" }\n"
  )
  match File.createDir(Path.join(appDir, "src")) {
    case Ok(_) -> ()
    case Err(e) -> panic("cannot create app src dir: " + IOError.message(e))
  }
  writeFileOrPanic(
    Path.join(appDir, "src/app.l"),
    "package Fixture.PathApp4\n\nimport Fixture.PathDep4\n\npub func greetSomeone(): String {\n  pathDepGreeting()\n}\n"
  )
  writeFileOrPanic(
    Path.join(appDir, "src/app_test.l"),
    "@test_module\npackage Fixture.PathApp4.Test\n\nimport Std.Testing\nimport Fixture.PathApp4\n\ntest \"greetSomeone returns the dep greeting\" {\n  assertEqual(greetSomeone(), \"hello-from-path-dep-4\", \"greeting matches\")\n}\n"
  )

  // Deliberately never build the dependency for ANY target first — a fresh
  // checkout's first CI run of `lyric test --target jvm`.
  val depBinDllPath = Path.join(Path.join(depDir, "bin"), "PathDep4.dll")
  assertFalse(File.fileExists(depBinDllPath), "sanity: the path dependency has never been built for any target")

  val jvmTestArgs: List[String] = newList()
  jvmTestArgs.add("test")
  jvmTestArgs.add("--target")
  jvmTestArgs.add("jvm")
  jvmTestArgs.add("--manifest")
  jvmTestArgs.add(Path.join(appDir, "lyric.toml"))
  val jvmRc = Cli.main(argv(jvmTestArgs))
  assertEqualInt(
    jvmRc,
    0,
    "lyric test --target jvm --manifest: succeeds on a never-built path dependency, compiling its source " +
      "directly instead of building it (#6770)"
  )
  assertFalse(
    File.fileExists(depBinDllPath),
    "the --target jvm test run must not have written a JAR to bin/PathDep4.dll — the topo build loop is " +
      "skipped entirely on Jvm (#6770)"
  )

  // Now run --target dotnet against the SAME dependency: it must build a
  // real MSIL PE at bin/PathDep4.dll and succeed — proving the earlier jvm
  // run left that path untouched.
  val dotnetTestArgs: List[String] = newList()
  dotnetTestArgs.add("test")
  dotnetTestArgs.add("--manifest")
  dotnetTestArgs.add(Path.join(appDir, "lyric.toml"))
  val dotnetRc = Cli.main(argv(dotnetTestArgs))
  assertEqualInt(
    dotnetRc,
    0,
    "lyric test --manifest (--target dotnet): succeeds after a prior --target jvm run of the same never-built " +
      "path dependency, proving bin/PathDep4.dll was not poisoned with JVM bytecode (#6770)"
  )
  assertTrue(
    File.fileExists(depBinDllPath),
    "the --target dotnet run built the dependency and left a real MSIL PE at bin/PathDep4.dll"
  )
}
