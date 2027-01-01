package Lyric.Cli

import Std.Core
import Std.Collections
import Std.Console as Console
import Std.File as File
import Std.String as Str
import Std.Path as Path
import Std.Directory as Dir
import Std.Process as Process
import Std.Environment as Environment
import Lyric.LlvmBridge as LlvmBridge
import Std.Errors
import Std.Parse
import Std.ProcessCapture as ProcessCapture
import Lyric.Manifest as Mf
import Lyric.Lexer
import Lyric.Emitter as Emitter
import Lyric.Pipeline as Pipe
import Lyric.TestSynth as TestSynth
import Lyric.Repl as Repl
import Lyric.Discovery as Disc
import Lyric.Parser as Parser
import Lyric.Release as Release
import Lyric.Cfg as Cfg
import Lyric.Workspace as Ws
import Lyric.Coverage as Cov
import Lyric.DiagnosticUtil as DiagUtil

// ─────────────────────────────────────────────────────────────────────────────
// §11b. Repl command
// ─────────────────────────────────────────────────────────────────────────────
func cmdRepl(argv: in slice[String]): Int {
  var i = 1
  while i < argv.length {
    val arg = argv[i]
    if arg != "--verbose" and arg != "-v" {
      if rejectUnknownOption("repl", arg) {
        return 1
      }
      printErr("repl: unexpected argument '" + arg + "'")
      return 1
    }
    i += 1
  }
  Repl.runRepl(argv)
}

// ─────────────────────────────────────────────────────────────────────────────
// §11c. Test command
// ─────────────────────────────────────────────────────────────────────────────
// The package `src` declares (`Lyric.Release.packageNameOf`: its header,
// comments and annotations skipped), or "" if none.  Used to wrap a single
// `@test_module` file as a `ProjectPackage` when linking compiler DLLs
// (#2364 Stage 5).
func firstPackageNameOf(src: in String): String {
  Release.packageNameOf(src)
}

// Emit a single-file `@test_module` (no compiler-DLL linking), routed
// through the same manifest-aware single-file pipeline `lyric build`/`lyric
// run` use (D123, #5341): when `sourcePath` sits near a `lyric.toml` that
// actually contributes dependencies/features/own-packages, `sourcePath`'s
// enclosing project dependencies become visible to the (already test-
// synthesised) `rewritten` source via a synthetic one-package
// `EmitProjectRequest`, exactly like `emitSingleFileOrProject`. Falls back to
// the historical plain `Emitter.emit` byte-for-byte identical output when
// there is no contribution (the common case: a loose test file with no
// nearby manifest, or a manifest that declares nothing dependency-relevant).
// No explicit `--manifest` override: `cmdTest` routes an explicit
// `--manifest` to `cmdTestManifest` (the whole-project test-suite runner)
// before reaching this single-file path at all, so manifest discovery here
// is always the auto-discovered form (walking up from `sourcePath`).
// `sourcePath` is also threaded into the `EmitRequest` itself (docs/63 §9.7)
// so diagnostics/JVM `SourceFile` attribution name the real on-disk path.
func emitTestPlainOrProject(
  rewritten: in String,
  sourcePath: in String,
  stem: in String,
  outPath: in String,
  targetJvm: in Bool,
  cliFeatures: in List[String],
  noDefaultFeatures: in Bool,
  allFeatures: in Bool,
): NonNativeEmitOutcome {
  val tgt = if targetJvm { Emitter.Jvm } else { Emitter.Dotnet }
  val req = Emitter.EmitRequest(
    source = rewritten,
    assemblyName = stem,
    outputPath = outPath,
    target = tgt,
    packageVersion = "",
    defines = newList(),
    path = sourcePath,
    contractsEnabled = true
  )
  val noManifestOverride: Option[String] = None
  emitSingleFileOrProject(req, sourcePath, noManifestOverride, cliFeatures, noDefaultFeatures, allFeatures, true)
}

// Emit a single-file `@test_module` as a self-contained native (LLVM)
// binary (N7.2), mirroring `buildOneNative`'s use of `Emitter.emitNative`.
// No `[native]` config is merged (the manifest-based test suite is rejected
// earlier for `--target native`): triple/opt/extra_libs use the emitter's own
// defaults (host triple, `-O2`, none).  `activeFeatures`/`declaredFeatures`
// are the file's features (`Disc.singleFileSourceBuild`, D182), as
// `lyric build <file.l> --target native` erases its `@cfg` items.
func emitTestNative(
  rewritten: in String,
  stem: in String,
  outPath: in String,
  sourcePath: in String,
  activeFeatures: in List[String],
  declaredFeatures: in List[String],
): Emitter.EmitResult {
  val noLibs: List[String] = newList()
  Emitter.emitNativeWithFeatures(
    Emitter.EmitRequest(
      source = rewritten,
      assemblyName = stem,
      outputPath = outPath,
      target = Emitter.Native,
      packageVersion = "",
      defines = newList(),
      path = sourcePath,
      contractsEnabled = true
    ),
    "",
    "",
    noLibs,
    "",
    activeFeatures,
    declaredFeatures
  )
}

// Emit a single-file `@test_module` that imports `Lyric.*` compiler packages,
// linking the already-compiled compiler DLLs as restored deps (#2364 Stage 5).
func emitTestLinked(
  rewritten: in String,
  stem: in String,
  outPath: in String,
  compilerDlls: in List[String],
  sourcePath: in String,
): Emitter.EmitResult {
  val testSrcs: List[String] = newList()
  testSrcs.add(rewritten)
  val testPaths: List[String] = newList()
  testPaths.add(sourcePath)
  // Guard against a missing `package` declaration: an empty package name would
  // produce a malformed `ProjectPackage`.  A `@test_module` always carries a
  // `package` line, so this falls back to the assembly stem only defensively
  // (#2564).
  val rawPkgName = firstPackageNameOf(rewritten)
  val testPkgName = if rawPkgName.length > 0 { rawPkgName } else { stem }
  val testPkgs: List[Emitter.ProjectPackage] = newList()
  testPkgs.add(Emitter.ProjectPackage(name = testPkgName, sources = testSrcs, paths = testPaths))
  val activeF: List[String] = newList()
  val declaredF: List[String] = newList()
  val noDepTemplateSrcs: List[Emitter.ProjectPackage] = newList()
  val emptyNugetPaths: List[String] = newList()
  Emitter.emitProject(
    Emitter.EmitProjectRequest(
      packages = testPkgs,
      assemblyName = stem,
      outputPath = outPath,
      target = Emitter.Dotnet,
      restoredDllPaths = compilerDlls,
      activeFeatures = activeF,
      declaredFeatures = declaredF,
      packageVersion = "",
      depTemplateSrcs = noDepTemplateSrcs,
      nugetAssemblyPaths = emptyNugetPaths,
      defines = newList(),
      packageFeatures = Emitter.noPackageFeatures(),
      contractsEnabled = true
    )
  )
}

// #5860: the result of `cmdTest`'s auto-discovery "no usable manifest"
// arms (`FoundBrokenManifest`/`NoManifestFound`), returned as data so a
// test can assert on the exact warning/message text without a
// stdout/stderr capture facility (`Lyric.Cli` has none). `warningPrinted`
// and `missingFileMessage` mirror — not replace — the real `printErr`
// calls `reportTestAutoDiscoveryFailure` makes below.
pub record TestAutoDiscoveryResult {
  exitCode: Int
  warningPrinted: Option[String]
  missingFileMessage: String
}

// Shared print-and-exit behavior for `FoundBrokenManifest`/`NoManifestFound`:
// a single implementation means both arms print the fixed "missing source
// file" message identically, and the broken-manifest arm additionally
// prints its warning FIRST — a future edit cannot silently drop either half
// from just one arm (#5860).
func reportTestAutoDiscoveryFailure(warning: in Option[String]): TestAutoDiscoveryResult {
  match warning {
    case Some(w) -> printErr(w)
    case None -> ()
  }
  val msg = "test: missing source file and no lyric.toml found"
  printErr(msg)
  TestAutoDiscoveryResult(exitCode = 1, warningPrinted = warning, missingFileMessage = msg)
}

pub union TestBareDispatchOutcome {
  case TestShouldRunManifest(manifestPath: String)
  case TestReported(outcome: TestAutoDiscoveryResult)
}

// `cmdTest`'s auto-discovery decision, with `startDir` injectable (rather
// than hardcoded to `Environment.currentDirectory()`) so a self-test can
// drive it against a fixture directory in-process (#5860; `pub` for the
// same reason `buildOneNative` is — see its doc comment, #4127).
pub func resolveTestAutoDiscovery(startDir: in String): TestBareDispatchOutcome {
  match Disc.findNearestManifestDetailed(startDir) {
    case FoundManifest(p) -> TestShouldRunManifest(manifestPath = p)
    case FoundBrokenManifest(p, error) -> {
      val warningText = Disc.brokenManifestWarning(p, error)
      val dispatchResult = reportTestAutoDiscoveryFailure(Some(value = warningText))
      TestReported(outcome = dispatchResult)
    }
    case NoManifestFound -> {
      val dispatchResult = reportTestAutoDiscoveryFailure(None)
      TestReported(outcome = dispatchResult)
    }
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §11c-cov. `lyric test --coverage` — statement-line coverage (#5294, D246).
// ─────────────────────────────────────────────────────────────────────────────
// The code under test is rewritten by `Lyric.Coverage` so that each statement
// counts itself in `Std.Coverage`; the test binary writes the counts to the
// file named by `LYRIC_COVERAGE_OUT` as its `main` ends, and the runs'
// counts are turned into `coverage.info` (lcov) and `coverage.xml`
// (Cobertura) beside the test outputs.  The same rewrite feeds the .NET and
// the JVM backend.
// Points the next test run at `dumpPath` and clears a stale file there.
func beginCoverageRun(dumpPath: in String): Unit {
  if File.fileExists(dumpPath) {
    val _ = File.deleteFile(dumpPath)
  }
  Environment.setVar("LYRIC_COVERAGE_OUT", dumpPath)
}

// The report of a finished coverage run, written to `reportDir`: sums the
// counts the runs wrote (`dumpPaths`), writes `coverage.info` and
// `coverage.xml`, prints the per-file summary, and fails when the total is
// under `minPercent` (0 = no minimum).  Coverage was asked for, so a run that
// measured nothing is an error, not a silent pass.  Returns the exit code of
// the whole `lyric test` run: `rc` unless the report made it fail.
func finishCoverageRun(
  session: in Cov.CoverSession,
  dumpPaths: in List[String],
  reportDir: in String,
  minPercent: in Int,
  rc: in Int,
): Int {
  if session.files.count == 0 {
    printErr(
      "test: --coverage: no code under test was instrumented (test items, packages of the standard library and @pure / @proof_required packages are not counted)"
    )
    return 1
  }
  val hits = Cov.emptyHits(session)
  for dp in dumpPaths {
    match File.readText(dp) {
      case Ok(text) -> Cov.addHits(hits, text)
      case Err(_) -> printErr("test: --coverage: warning: the test run wrote no coverage data to " + dp)
    }
  }
  match File.createDir(reportDir) {
    case Ok(_) -> ()
    case Err(e) -> {
      printErr("test: --coverage: cannot create " + reportDir + ": " + IOError.message(e))
      return 1
    }
  }
  val lcovPath = Path.join(reportDir, "coverage.info")
  val xmlPath = Path.join(reportDir, "coverage.xml")
  match File.writeText(lcovPath, Cov.lcovReport(session, hits)) {
    case Ok(_) -> ()
    case Err(e) -> {
      printErr("test: --coverage: cannot write " + lcovPath + ": " + IOError.message(e))
      return 1
    }
  }
  match File.writeText(xmlPath, Cov.coberturaReport(session, hits)) {
    case Ok(_) -> ()
    case Err(e) -> {
      printErr("test: --coverage: cannot write " + xmlPath + ": " + IOError.message(e))
      return 1
    }
  }
  Console.print(Cov.summaryText(session, hits))
  Console.println("test: coverage reports written to " + lcovPath + " and " + xmlPath)
  val totals = Cov.sessionTotals(session, hits)
  if minPercent > 0 and not Cov.meetsMinimum(totals, minPercent) {
    printErr(
      "test: --min-coverage: " + Cov.percentText(totals.covered, totals.total) +
        "% of lines are covered, under the required " +
        toString(minPercent) +
        "%"
    )
    return if rc != 0 { rc } else { 1 }
  }
  rc
}

func cmdTest(argv: in slice[String]): Int {
  var filterArg: Option[String] = None
  var manifestArg: Option[String] = None
  var listMode = false
  var targetJvm = false
  var targetNative = false
  var failFast = false
  var runProperties = false
  var propTrialsArg: Option[Int] = None
  var propSeedArg: Option[Int] = None
  var coverage = false
  var doctests = false
  var minCoverage = 0
  var updateSnapshots = false
  var noDefaultFeatures = false
  var allFeatures = false
  val cliFeatures: List[String] = newList()
  val suiteArgs: List[String] = newList()
  val positional: List[String] = newList()

  var i = 1
  while i < argv.length {
    val arg = argv[i]
    if arg == "--suite" {
      if i + 1 < argv.length {
        suiteArgs.add(argv[i + 1])
        i += 2
      } else {
        printErr("test: --suite requires a [project.tests] entry name")
        return 1
      }
    } else if arg == "--filter" {
      if i + 1 < argv.length {
        filterArg = Some(value = argv[i + 1])
        i += 2
      } else {
        printErr("test: --filter requires a value")
        return 1
      }
    } else if arg == "--features" {
      if i + 1 < argv.length {
        val raw = argv[i + 1]
        // Comma-separated, whitespace-trimmed; empty entries dropped
        // (same grammar as `lyric build --features`).
        val pieces = Str.split(raw, ",")
        for piece in pieces {
          val trimmed = Str.trim(piece)
          if Str.length(trimmed) > 0 {
            cliFeatures.add(trimmed)
          }
        }
        i += 2
      } else {
        printErr("test: --features requires a comma-separated list")
        return 1
      }
    } else if arg == "--no-default-features" {
      noDefaultFeatures = true
      i += 1
    } else if arg == "--all-features" {
      allFeatures = true
      i += 1
    } else if arg == "--target" {
      if i + 1 < argv.length {
        val t = argv[i + 1]
        if t == "jvm" {
          targetJvm = true
          targetNative = false
        } else if t == "dotnet" {
          targetJvm = false
          targetNative = false
        } else if t == "native" {
          targetJvm = false
          targetNative = true
        } else {
          printErr("test: --target must be 'dotnet', 'jvm', or 'native'")
          return 1
        }
        i += 2
      } else {
        printErr("test: --target requires an argument (dotnet|jvm|native)")
        return 1
      }
    } else if arg == "--manifest" {
      if i + 1 < argv.length {
        manifestArg = Some(value = argv[i + 1])
        i += 2
      } else {
        printErr("test: --manifest requires a path")
        return 1
      }
    } else if arg == "--list" {
      listMode = true
      i += 1
    } else if arg == "--fail-fast" {
      failFast = true
      i += 1
    } else if arg == "--properties" {
      runProperties = true
      i += 1
    } else if arg == "--property-trials" {
      if i + 1 < argv.length {
        match parseOptInt(argv[i + 1]) {
          case Some(n) -> {
            if n < 1 {
              printErr("test: --property-trials must be >= 1")
              return 1
            }
            propTrialsArg = Some(value = n)
            i += 2
          }
          case None -> {
            printErr("test: --property-trials requires an integer")
            return 1
          }
        }
      } else {
        printErr("test: --property-trials requires a value")
        return 1
      }
    } else if arg == "--seed" {
      if i + 1 < argv.length {
        match parseOptInt(argv[i + 1]) {
          case Some(n) -> {
            propSeedArg = Some(value = n)
            i += 2
          }
          case None -> {
            printErr("test: --seed requires an integer")
            return 1
          }
        }
      } else {
        printErr("test: --seed requires a value")
        return 1
      }
    } else if arg == "--coverage" {
      coverage = true
      i += 1
    } else if arg == "--doctests" {
      doctests = true
      i += 1
    } else if arg == "--min-coverage" {
      if i + 1 < argv.length {
        match parseOptInt(argv[i + 1]) {
          case Some(n) -> {
            if n < 1 or n > 100 {
              printErr("test: --min-coverage must be between 1 and 100")
              return 1
            }
            minCoverage = n
            i += 2
          }
          case None -> {
            printErr("test: --min-coverage requires an integer percentage")
            return 1
          }
        }
      } else {
        printErr("test: --min-coverage requires a percentage")
        return 1
      }
    } else if arg == "--update-snapshots" {
      updateSnapshots = true
      i += 1
    } else if rejectUnknownOption("test", arg) {
      return 1
    } else {
      positional.add(arg)
      i += 1
    }
  }

  // `--property-trials`/`--seed` (v2 slice 1, #6907) tune the property harness
  // `--properties` synthesises — requiring `--properties` is a loud error, not
  // a silent no-op, so a typo'd invocation (e.g. forgetting `--properties`)
  // never quietly runs with the flags ignored.
  if (isSome(propTrialsArg) or isSome(propSeedArg)) and not runProperties {
    printErr("test: --property-trials/--seed require --properties")
    return 1
  }
  val propCfg = TestSynth.propertyRunConfigFromOverrides(propTrialsArg, propSeedArg)

  // `--coverage` (#5294, D246) counts statement lines on the .NET and JVM
  // targets.  Native is a loud error, not a silent no-op (the F#-era
  // `coverage` CI job kept reporting green while collecting nothing): its
  // coverage maps through the debug-information bands of docs/63 (B2 and
  // later), tracked in #8553.
  if coverage and targetNative {
    printErr(
      "test: --coverage is not supported with --target native yet (it needs the debug-information bands of docs/63; tracked in #8553)"
    )
    return 1
  }
  if coverage and failFast {
    printErr("test: --coverage cannot be combined with --fail-fast (a run that stops early has no meaningful report)")
    return 1
  }
  if minCoverage > 0 and not coverage {
    printErr("test: --min-coverage requires --coverage")
    return 1
  }

  // `--update-snapshots` (#678): `Std.Testing.Snapshot.snapshotIn` checks
  // this OS-level env var itself, so setting it here (before the compiled
  // test binary is spawned as a child process, on whichever target) is all
  // the plumbing needed — an env var set via `Environment.setVar` in this
  // process is inherited by any child process regardless of language
  // (dotnet exec / java -jar / a native binary all read it the same way).
  if updateSnapshots {
    Environment.setVar("LYRIC_UPDATE_SNAPSHOTS", "1")
  }

  // Dev-loop guard: warn once if the compiled stdlib bundle is older than the
  // stdlib source (a no-op outside a source tree / for a fresh bundle, and only
  // for the .NET target — JVM/native don't link the .NET bundle).  Skipped for
  // `--list`, which only prints test titles and never links the runtime bundle.
  if not targetJvm and not targetNative and not listMode {
    warnIfStdlibBundleStale(findCompiledLibDir())
  }

  // `lyric test --manifest <toml>` reads `[project.tests]` and runs
  // each test file bundled with the manifest's `[project.packages]`
  // (#465).  Each test contributes one synthesised executable; the
  // command's exit code is non-zero if any test fails.
  // Explicit --manifest takes precedence.
  if targetNative {
    // #677: native has no exception unwinding (D-N-003), so a failing
    // sample cannot be isolated without aborting the whole binary — the
    // per-sample try/catch the sampling-and-shrinking harness relies on
    // is structurally unavailable.  Reject loudly rather than silently
    // falling back to "parses but skips" under a flag whose whole point
    // is to make properties run.
    if runProperties {
      printErr(
        "test: --properties is not supported with --target native (no exception unwinding to isolate a failing sample)"
      )
      return 1
    }
  }

  match manifestArg {
    case Some(p) -> return cmdTestManifest(
      p,
      filterArg,
      suiteArgs,
      targetJvm,
      targetNative,
      failFast,
      runProperties,
      propCfg,
      cliFeatures,
      noDefaultFeatures,
      allFeatures,
      doctests,
      coverage,
      minCoverage
    )
    case None -> ()
  }

  if positional.count == 0 {
    // No explicit source file and no --manifest: auto-discover project.
    match resolveTestAutoDiscovery(Environment.currentDirectory()) {
      case TestShouldRunManifest(p) -> return cmdTestManifest(
        p,
        filterArg,
        suiteArgs,
        targetJvm,
        targetNative,
        failFast,
        runProperties,
        propCfg,
        cliFeatures,
        noDefaultFeatures,
        allFeatures,
        doctests,
        coverage,
        minCoverage
      )
      case TestReported(outcome) -> return outcome.exitCode
    }
  }

  if rejectExtraPositional("test", positional) {
    return 1
  }
  if suiteArgs.count > 0 {
    printErr(
      "test: --suite selects [project.tests] entries, so it needs a project (run it without a test file, or with --manifest)"
    )
    return 1
  }
  val sourcePath = positional[0]
  // D182: `--features` on a test file no manifest applies to selects nothing
  // (an explicit `--manifest` went to `cmdTestManifest` above).
  val noManifestArg: Option[String] = None
  match singleFileManifestError("test", sourcePath, noManifestArg, cliFeatures) {
    case Some(msg) -> {
      printErr(msg)
      return 1
    }
    case None -> ()
  }
  val fileText = match File.readText(sourcePath) {
    case Ok(text) -> text
    case Err(e) -> {
      printErr("test: " + IOError.message(e))
      return 1
    }
  }
  // `--coverage`: the file's own functions count (a test module's `test`
  // items are not functions yet, so only its helpers do).
  val covSession = Cov.newSession()
  val coveredText = if coverage { Cov.instrumentTestModule(covSession, fileText, sourcePath, true) } else { fileText }

  val stem = stemOf(Path.basename(sourcePath), 2)
  // Native binaries have no extension, or `.exe` on a Windows host
  // (language reference §"lyric build --target native").
  val outExt = if targetJvm { ".jar" } else if targetNative { outputExt(Emitter.Native, "") } else { ".dll" }
  val outPath = Path.join(Path.join(Path.dirname(sourcePath), ".lyric-test"), stem + outExt)

  // #6868: resolve the same active/declared feature set the eventual
  // compile will use, so the file-level `@cfg` gating check inside
  // `synthesizeFor` agrees with what `Cfg.applyCfgErasure` sees downstream:
  // the file's own build (`Disc.singleFileSourceBuild`, D182), which
  // `emitSingleFileOrProject` and `emitTestNative` compile it with.
  // `--manifest` was already routed to `cmdTestManifest` above, so any
  // manifest here is auto-discovered (`None` override).
  val cfgEmptyActive: List[String] = newList()
  val cfgEmptyDeclared: List[String] = newList()
  val cfgNoManifestOverride: Option[String] = None
  val cfgTestTarget: Emitter.CompileTarget = if targetJvm {
    Emitter.Jvm
  } else if targetNative {
    Emitter.Native
  } else {
    Emitter.Dotnet
  }
  val cfgBuild = Disc.singleFileSourceBuild(
    sourcePath,
    cfgNoManifestOverride,
    targetFeatureName(cfgTestTarget),
    cliFeatures,
    noDefaultFeatures,
    allFeatures
  )
  val cfgActive = cfgBuild.activeFeatures
  val cfgDeclared = cfgBuild.declaredFeatures
  // #7189: every real backend bridge calls `pipeParseAndErase(source,
  // targetName, activeFeatures, ...)`, which always injects the
  // `"target." + targetName` pseudo-feature via `Cfg.withTargetFeature`
  // before evaluating `@cfg(target = "X")` predicates — so the pre-check
  // must inject it too, or a file-level `@cfg(target = "X")` module is
  // unconditionally reported as gated regardless of the actual `--target`
  // (this was reachable: `lyric-mcp/tests/mcp_stdio_process_tests.l` uses
  // exactly this pattern and is run in CI via `lyric test --manifest`).
  val cfgActiveWithTarget = Cfg.withTargetFeature(cfgActive, targetFeatureName(cfgTestTarget))
  // `--doctests` (#678, D245): the file's ` ```lyric ` doc-comment blocks run
  // as tests of the file's own package, compiled with the file as one test
  // module (`TestSynth.withDoctests`): the file's own lines keep their
  // numbers, and the doctests see the file's imports.
  var source = coveredText
  if doctests {
    val dm = TestSynth.buildDoctestModule(fileText, sourcePath)
    if dm.count == 0 {
      if not TestSynth.isTestModule(fileText) {
        Console.println("0 doctest(s) in " + sourcePath)
        return 0
      }
    } else {
      source = TestSynth.withDoctests(TestSynth.withTestModuleAnnotation(coveredText), dm)
    }
  }
  // #2364 Stage 5: a @test_module that imports `Lyric.*` compiler packages
  // links the already-compiled compiler DLLs as restored deps (via
  // `emitProject`) rather than recompiling them from source (the retired
  // `LYRIC_LOAD_COMPILER` path).  The closure → DLL mapping is computed by
  // `Emitter.compilerClosureDllPaths`; an empty result (no compiler imports,
  // or JVM/native target) keeps the plain single-file `emit`.  It is
  // resolved from the ORIGINAL source, ahead of synthesis: the closure only
  // depends on the file's `Lyric.*` imports, which synthesis never adds
  // (it injects `Std.*` imports only), and knowing the emit path up front
  // lets synthesis gate `@cfg` items against the feature set that path
  // really erases with — `emitTestLinked` always compiles with empty
  // active/declared regardless of any manifest (#7481; previously a
  // documented gap from the PR #7182 review, since the closure was computed
  // from the rewritten source after synthesis).
  val testLibDir = if targetJvm or targetNative { "" } else { findCompiledLibDir() }
  val closureResult = if targetJvm or targetNative {
    Emitter.CompilerClosureResult(dlls = newList(), missingPackages = newList())
  } else {
    Emitter.compilerClosureDllPaths(source, testLibDir)
  }
  val compilerDlls: List[String] = closureResult.dlls
  val (synthActive, synthDeclared) = if compilerDlls.count > 0 {
    (Cfg.withTargetFeature(cfgEmptyActive, targetFeatureName(cfgTestTarget)), cfgEmptyDeclared)
  } else {
    (cfgActiveWithTarget, cfgDeclared)
  }
  if listMode {
    match TestSynth.listEntriesFor(source, synthActive, synthDeclared) {
      case Err(diags) -> {
        for d in diags.toArray() {
          printDiag(d)
        }
        return 1
      }
      case Ok(entries) -> {
        for e in entries.toArray() {
          match e {
            case TestEntry(title) -> Console.println("test: " + title)
            case PropertyEntry(title, reason) -> Console.println("prop: " + title + " (" + reason + ")")
            case FixtureEntry(name) -> Console.println("fixture: " + name)
          }
        }
        return 0
      }
    }
  }

  // `propCfg` (computed above from `--property-trials`/`--seed`, always via
  // the same-package `propertyRunConfigFromOverrides` per #7203) is unused
  // by `synthesizeFor` whenever `runProperties` is false, but is still a
  // valid value to pass in every branch below.
  val synthResult = if targetNative {
    TestSynth.synthesizeFor(source, filterArg, true, false, propCfg, synthActive, synthDeclared)
  } else if runProperties {
    TestSynth.synthesizeFor(source, filterArg, false, true, propCfg, synthActive, synthDeclared)
  } else {
    TestSynth.synthesizeFor(source, filterArg, false, false, propCfg, synthActive, synthDeclared)
  }
  match synthResult {
    case NoTestModule(span) -> {
      printErr(sourcePath + ":" + toString(span.startPos.line) + ": not a @test_module — add @test_module annotation")
      return 1
    }
    case UserMainExists(span) -> {
      printErr(sourcePath + ":" + toString(span.startPos.line) + ": @test_module cannot define func main()")
      return 1
    }
    case ParseFailures(diags) -> {
      for d in diags.toArray() {
        printDiag(d)
      }
      return 1
    }
    case Gated(_) -> {
      Console.println("0 test(s), module gated by inactive @cfg")
      return 0
    }
    case Synthesised(synthesised, testCnt, skipCnt, selectedCnt) -> {
      if selectedCnt == 0 and testCnt > 0 {
        Console.println(toString(testCnt) + " test(s), none match --filter; not compiled")
        return 0
      }
      Console.println(toString(testCnt) + " test(s), " + toString(skipCnt) + " skipped")
      val rewritten = if coverage { TestSynth.withCoverageDump(synthesised) } else { synthesised }

      match File.createDir(Path.dirname(outPath)) {
        case Ok(_) -> ()
        case Err(_) -> ()
      }

      // The compiler-DLL closure (`closureResult`/`compilerDlls`) was
      // resolved before synthesis, above.  The emit itself is delegated to
      // small helpers so this function body stays simple.
      // #6628: fail loudly, naming the gap, instead of silently linking (or
      // silently recompiling against) an incomplete closure — a stale/
      // partially-staged compiler-DLL set previously produced wrong runtime
      // results rather than a build failure.
      if closureResult.missingPackages.count > 0 {
        printErr(
          sourcePath + ": test: " + toString(closureResult.missingPackages.count) +
            " compiler package(s) this test imports are not present in the staged " +
            "compiler-DLL set (" +
            Str.joinList(", ", closureResult.missingPackages) +
            "). Run `make selfhosted-compiler` (or `make lyric`) to re-stage the " +
            "compiler bundle before running this test."
        )
        return 1
      }
      var manifestRestoredDlls: List[String] = newList()
      var manifestNugetPaths: List[String] = newList()
      var manifestNativePaths: List[String] = newList()
      val result = if targetNative {
        emitTestNative(rewritten, stem, outPath, sourcePath, cfgActive, cfgDeclared)
      } else if compilerDlls.count > 0 {
        emitTestLinked(rewritten, stem, outPath, compilerDlls, sourcePath)
      } else {
        val outcome = emitTestPlainOrProject(
          rewritten,
          sourcePath,
          stem,
          outPath,
          targetJvm,
          cliFeatures,
          noDefaultFeatures,
          allFeatures
        )
        manifestRestoredDlls = outcome.restoredDlls
        manifestNugetPaths = outcome.nugetThirdPartyPaths
        manifestNativePaths = outcome.nativeAssetPaths
        outcome.emitResult
      }
      var hadError = false
      for d in result.diagnostics.toArray() {
        match d.severity {
          case DiagError -> {
            hadError = true
          }
          case DiagWarning -> ()
        }
        printDiag(d)
      }
      if hadError {
        return 1
      }
      match result.outputPath {
        case None -> {
          printErr("test: build failed")
          return 1
        }
        case Some(_) -> ()
      }
      // JVM: the bundled JAR is self-contained (the self-hosted JVM bridge
      // bundles the user package plus its transitive stdlib import closure),
      // so it runs directly via `java -jar` with no DLL staging or runtimeconfig.
      if targetJvm {
        val dumpPath = outPath + ".cov"
        if coverage {
          beginCoverageRun(dumpPath)
        }
        val jvmArgs: List[String] = newList()
        jvmArgs.add("-jar")
        jvmArgs.add(outPath)
        val jvmRes = ProcessCapture.runCaptureWithDiagnosticsTimeout("java", jvmArgs, "", 600000)
        Console.print(jvmRes.stdout)
        if jvmRes.stderr.length > 0 {
          Console.error(jvmRes.stderr)
        }
        if jvmRes.exitCode == -1 {
          printErr("test: failed to start java")
          return 1
        }
        if jvmRes.timedOut {
          printErr("test: test binary timed out (600 s limit reached)")
          return 1
        }
        if jvmRes.stdout.length == 0 and jvmRes.exitCode == 0 {
          printErr("test: compiled test binary produced no TAP output — possible silent compile or runtime failure")
          return 1
        }
        if coverage {
          val dumps: List[String] = newList()
          dumps.add(dumpPath)
          return finishCoverageRun(covSession, dumps, Path.dirname(outPath), minCoverage, jvmRes.exitCode)
        }
        return jvmRes.exitCode
      }
      // Native: `Emitter.emitNative` already produced a self-contained POSIX
      // executable (clang-linked against lyric_rt.a, libm, libpthread) —
      // run it directly, with no DLL staging or runtimeconfig (N7.2).
      if targetNative {
        return runNativeTestBinary(outPath, source, synthActive, synthDeclared)
      }
      // Co-locate the fully-compiled stdlib runtime assemblies beside the
      // test DLL so `dotnet exec` resolves the real stdlib `pub func`s
      // (Std.Testing.assertEqualInt, …).  Discovery is non-hardcoded
      // (findCompiledLibDir): the already-compiled stdlib beside the binary /
      // in the SDK `lib/` / in the dev `.bootstrap/stage1` tree is the source
      // of truth — not the per-PID `/tmp/lyric-stdlib-*` recompile byproduct.
      val testOutDir2 = Path.dirname(outPath)
      val libDir = findCompiledLibDir()
      if libDir.length > 0 {
        copyRuntimeDepsBeside(outPath, libDir)
      } else {
        // Fallback for environments without a discoverable compiled stdlib
        // (e.g. an isolated temp checkout): recover the DLLs the in-process
        // bridge just wrote to its per-PID `/tmp/lyric-stdlib-*` cache.
        val tmpRoot = Environment.getVarOrDefault(
          "TMPDIR",
          Environment.getVarOrDefault("TEMP", Environment.getVarOrDefault("TMP", "/tmp"))
        )
        match File.listDirs(tmpRoot) {
          case Err(_) -> ()
          case Ok(tmpDirs) -> {
            for d in tmpDirs.toArray() {
              val base = Path.basename(d)
              if Str.startsWith(base, "lyric-stdlib-") {
                match File.listFiles(d) {
                  case Err(_) -> ()
                  case Ok(fs) -> {
                    for f in fs.toArray() {
                      if Str.endsWith(f, ".dll") {
                        val dest = Path.join(testOutDir2, Path.basename(f))
                        if not File.fileExists(dest) {
                          match File.readBytes(f) {
                            case Ok(bs) -> {
                              val _ = File.writeBytes(dest, bs)
                            }
                            case Err(_) -> ()
                          }
                        }
                      }
                    }
                  }
                }
              }
            }
          }
        }
      }
      // #2364 Stage 5: co-locate the linked compiler DLLs beside the test so
      // `dotnet exec` resolves them (a flat probing path can't load a non-NuGet
      // bin layout).
      if compilerDlls.count > 0 {
        copyRestoredDepDlls(outPath, compilerDlls)
      }
      // #5341: co-locate whatever `emitTestPlainOrProject` resolved from a
      // nearby manifest (workspace/path-dependency DLLs, third-party NuGet
      // assemblies, NuGet native runtime assets) — a flat probing path can't
      // resolve any of these non-NuGet-structured layouts, matching
      // `buildOneNativeWithFeatures`'s Dotnet colocation for `lyric build`.
      // No-ops (empty lists) when the single-file test had no manifest
      // contribution, which is the common case.
      copyRestoredDepDlls(outPath, manifestRestoredDlls)
      copyNugetAssembliesBeside(outPath, manifestNugetPaths)
      copyNugetNativeAssetsBeside(outPath, manifestNativePaths)
      writeRuntimeConfig(outPath)

      val execArgs: List[String] = newList()
      execArgs.add("exec")
      execArgs.add(outPath)
      val dotnetDump = outPath + ".cov"
      if coverage {
        beginCoverageRun(dotnetDump)
      }
      val dotnetRes = ProcessCapture.runCaptureWithDiagnosticsTimeout("dotnet", execArgs, "", 600000)
      Console.print(dotnetRes.stdout)
      if dotnetRes.stderr.length > 0 {
        Console.error(dotnetRes.stderr)
      }
      val dotnetRc = if dotnetRes.exitCode == -1 {
        printErr("test: failed to start dotnet")
        1
      } else if dotnetRes.timedOut {
        printErr("test: test binary timed out (600 s limit reached)")
        1
      } else if dotnetRes.stdout.length == 0 and dotnetRes.exitCode == 0 {
        printErr("test: compiled test binary produced no TAP output — possible silent compile or runtime failure")
        1
      } else {
        dotnetRes.exitCode
      }
      if coverage {
        val dumps: List[String] = newList()
        dumps.add(dotnetDump)
        finishCoverageRun(covSession, dumps, Path.dirname(outPath), minCoverage, dotnetRc)
      } else {
        dotnetRc
      }
    }
  }
}

// Resolve the output DLL path and package name for a local-path dependency
// from its lyric.toml path and target file extension.  Both the pre-build
// topo loop and the post-build resolve loop share this derivation.
record DepDllInfo {
  dllPath: String
  pkgName: String
}

func resolveDepDllPath(tomlPath: in String, ext: in String): Result[DepDllInfo, String] {
  val mfText = match File.readText(tomlPath) {
    case Ok(t) -> t
    case Err(e) -> return Err(error = "cannot read manifest at '" + tomlPath + "': " + IOError.message(e))
  }
  val mf = match Mf.parseManifest(mfText, tomlPath) {
    case Ok(m) -> m
    case Err(e) -> return Err(error = "malformed lyric.toml at '" + tomlPath + "': " + Mf.ManifestError.message(e))
  }
  val pkgName = mf.packageSection.name
  val dllName = match mf.project {
    case Some(p) -> match p.outputAssembly { case Some(asm) -> asm; case None -> p.name + ext }
    case None -> pkgName + ext
  }
  val binDir = Path.join(Path.dirname(tomlPath), "bin")
  Ok(value = DepDllInfo(dllPath = Path.join(binDir, dllName), pkgName = pkgName))
}

// A file of a library package: its path and contents.
record LibFile {
  path: String
  contents: String
}

// Whether `source`'s file-level `@cfg` turns it off for `activeWithTarget`
// (the build's features plus its `target.<name>` pseudo-feature), decided on
// its parse, so a `@cfg` inside a comment is no annotation.
func fileCfgGatedOut(source: in String, activeWithTarget: in List[String]): Bool {
  val noDeclared: List[String] = newList()
  Cfg.isFileCfgGatedOut(activeWithTarget, noDeclared, Parser.parse(source).file.fileAnnotations)
}

// Add a library package's files to `sources` / `paths`.  Files of a package
// of several files all go to the build: its package merge parses each one,
// holds it to the package, and drops a file whose file-level `@cfg` is off
// for the build's features and target (`Lyric.PackageMerge`, #8234).  A
// package of one file is compiled as written, so a file gated off by its
// `@cfg` is replaced by an empty package that sibling imports still resolve
// to.
func addPackageFiles(
  files: in List[LibFile],
  pkgName: in String,
  activeWithTarget: in List[String],
  sources: in List[String],
  paths: in List[String],
): Unit {
  if files.count == 1 and fileCfgGatedOut(files[0].contents, activeWithTarget) {
    sources.add("package " + pkgName + "\n")
    paths.add(files[0].path)
    return
  }
  for f in files {
    sources.add(f.contents)
    paths.add(f.path)
  }
}

// Whether `[project.packages]` declares a package named `name`.
func projectDeclaresPackage(proj: in Mf.ProjectSection, name: in String): Bool {
  for e in proj.packages {
    if e.name == name {
      return true
    }
  }
  false
}

// Index of the package named `name` in `pkgs`, or -1 (also for an empty name).
func indexOfPackageNamed(pkgs: in List[Emitter.ProjectPackage], name: in String): Int {
  if name.length == 0 {
    return -1
  }
  var i = 0
  while i < pkgs.count {
    if pkgs[i].name == name {
      return i
    }
    i += 1
  }
  -1
}

// The summary's count of test entries `--filter` left with nothing to run.
func notRunSummary(notRun: in Int): String {
  if notRun == 0 {
    ""
  } else {
    ", " + toString(notRun) + " not run (no test matches --filter)"
  }
}

// Whether `diags` holds an error.
func hasErrorDiagnostic(diags: in List[Diagnostic]): Bool {
  for d in diags {
    match d.severity {
      case DiagError -> return true
      case DiagWarning -> ()
    }
  }
  false
}

// What every build in one project-mode `lyric test` run shares: the library
// build, each entry's linked attempt and its compile with the library differ
// only in their packages, output, restored DLLs and template sources
// (`testBuildRequest`).
record TestBuildSettings {
  target: Emitter.CompileTarget
  activeFeatures: List[String]
  declaredFeatures: List[String]
  packageVersion: String
  nugetAssemblyPaths: List[String]
  packageFeatures: List[Pipe.PackageFeatureSet]
  contractsEnabled: Bool
}

func testBuildRequest(
  settings: in TestBuildSettings,
  packages: in List[Emitter.ProjectPackage],
  assemblyName: in String,
  outputPath: in String,
  restoredDllPaths: in List[String],
  templateSrcs: in List[Emitter.ProjectPackage],
): Emitter.EmitProjectRequest {
  Emitter.EmitProjectRequest(
    packages = packages,
    assemblyName = assemblyName,
    outputPath = outputPath,
    target = settings.target,
    restoredDllPaths = restoredDllPaths,
    activeFeatures = settings.activeFeatures,
    declaredFeatures = settings.declaredFeatures,
    packageVersion = settings.packageVersion,
    depTemplateSrcs = templateSrcs,
    nugetAssemblyPaths = settings.nugetAssemblyPaths,
    defines = newList(),
    packageFeatures = settings.packageFeatures,
    contractsEnabled = settings.contractsEnabled
  )
}

// Why an entry's linked build (`result`, whose diagnostics were collected into
// `located`) is not used, or "" when it is: the first error it reported.
func linkedBuildFallbackReason(result: in Emitter.EmitResult, located: in List[DiagUtil.LocatedDiagnostic]): String {
  for ld in located {
    match ld.diagnostic.severity {
      case DiagError -> return fallbackReasonOf(ld.diagnostic)
      case DiagWarning -> ()
    }
  }
  for d in result.diagnostics {
    match d.severity {
      case DiagError -> return fallbackReasonOf(d)
      case DiagWarning -> ()
    }
  }
  match result.outputPath {
    case None -> return "the linked build failed"
    case Some(_) -> ()
  }
  ""
}

// `CODE: message` for a fallback note: a codegen message repeats its own
// `error[CODE]: ` prefix, dropped here, and only its first clause (up to an em
// dash or the end of the first sentence) is kept, since the note names the
// reason rather than explaining it.
func fallbackReasonOf(d: in Diagnostic): String {
  var msg = d.message
  val prefix = "error[" + d.code + "]: "
  if msg.startsWith(prefix) {
    msg = msg.substring(prefix.length, msg.length - prefix.length)
  }
  match Str.indexOf(msg, " — ") {
    case Some(i) -> {
      msg = msg.substring(0, i)
    }
    case None -> ()
  }
  match Str.indexOf(msg, ". ") {
    case Some(i) -> {
      msg = msg.substring(0, i)
    }
    case None -> ()
  }
  d.code + ": " + msg
}

// `restored` plus the shared library build, as a restored dependency entry.
func withSharedLibrary(restored: in List[String], stem: in String, path: in String): List[String] {
  val combined: List[String] = newList()
  for r in restored {
    combined.add(r)
  }
  combined.add(stem + "\t" + path)
  combined
}

// `templates` plus the library packages, whose sources still supply their
// aspect, wire and plugin templates to a linked entry, as a path
// dependency's do.
func withLibraryTemplates(
  templates: in List[Emitter.ProjectPackage], libPkgs: in List[Emitter.ProjectPackage]
): List[Emitter.ProjectPackage] {
  val combined: List[Emitter.ProjectPackage] = newList()
  val names: Map[String, Bool] = newMap()
  for t in templates {
    combined.add(t)
    if not names.containsKey(t.name) {
      names.add(t.name, true)
    }
  }
  // On the JVM the library packages include the path dependencies' packages,
  // which are template sources already.
  for lp in libPkgs {
    if not names.containsKey(lp.name) {
      combined.add(lp)
    }
  }
  combined
}

// The assembly stem of the shared library build `cmdTestManifest` links the
// test entries against (#8648): one that no entry's own assembly uses.
func sharedTestLibraryStem(jobPaths: in List[String]): String {
  var stem = "LyricTestLibrary"
  var clash = true
  while clash {
    clash = false
    for p in jobPaths {
      if stemOf(Path.basename(p), 2) == stem {
        clash = true
      }
    }
    if clash {
      stem = stem + "_"
    }
  }
  stem
}

// Whether `[project.tests]` declares an entry named `name`.
func projectDeclaresTest(proj: in Mf.ProjectSection, name: in String): Bool {
  for e in proj.tests {
    if e.name == name {
      return true
    }
  }
  false
}

// Whether `--suite` selects the `[project.tests]` entry `name`; with no
// `--suite`, every entry runs.
func suiteSelected(suites: in List[String], name: in String): Bool {
  if suites.count == 0 {
    return true
  }
  for s in suites {
    if s == name {
      return true
    }
  }
  false
}

// The package `lib` with the synthesised test module `testRewritten` (read
// from `testPath`) added as a last file, so the tests are compiled as part of
// the package and reach its non-`pub` items (#678, D245).  The module's
// `@test_module` is dropped from the merged file (the package under test is
// not a test module, B0014), and a file of `lib` that is `testPath` itself
// (a test that lives in its package's directory) is not added twice.
func mergeTestModuleIntoPackage(
  lib: in Emitter.ProjectPackage, testRewritten: in String, testPath: in String
): Emitter.ProjectPackage {
  val srcs: List[String] = newList()
  val paths: List[String] = newList()
  var i = 0
  while i < lib.sources.count {
    val p = if i < lib.paths.count { lib.paths[i] } else { "" }
    if p.length == 0 or p != testPath {
      srcs.add(lib.sources[i])
      paths.add(p)
    }
    i += 1
  }
  srcs.add(TestSynth.withoutTestModuleAnnotation(testRewritten))
  paths.add(testPath)
  Emitter.ProjectPackage(name = lib.name, sources = srcs, paths = paths, nameFromManifest = true)
}

// The titles of the tests `source` (a `@test_module`, before synthesis)
// runs, in the order the synthesised `main` numbers them: `test` items first,
// by declaration.  Empty when the module does not parse.
func testTitlesOf(source: in String, active: in List[String], declared: in List[String]): List[String] {
  val titles: List[String] = newList()
  match TestSynth.listEntriesFor(source, active, declared) {
    case Ok(entries) -> {
      for e in entries.toArray() {
        match e {
          case TestEntry(title) -> titles.add(title)
          case _ -> ()
        }
      }
    }
    case Err(_) -> ()
  }
  titles
}

/// What the TAP text a native test binary wrote says about a run that did not
/// reach its summary: the number of the test it stopped in and how many the
/// module declares (`declared` is 0 when the plan line is missing).
pub record NativeTapProgress {
  declared: Int
  stoppedIn: Int
  finished: Bool
}

/// Reads `1..N`, the `ok <n> -`/`not ok <n> -`/`# skip <n> -` lines and the `# tests` summary line of a
/// native test binary's output.  A failed test is caught and reported, but a crash,
/// an `exit` or a panic the recovery cannot catch (a scheduler task, D1584) ends the
/// process in the middle of a test: every test before it printed its line,
/// and the next number is the test that stopped it.
pub func nativeTapProgress(stdout: in String): NativeTapProgress {
  var declared = 0
  var done = 0
  var finished = false
  for raw in Str.split(stdout, "\n") {
    val line = Str.trim(raw)
    if Str.startsWith(line, "1..") and declared == 0 {
      match parseOptInt(line.substring(3, line.length - 3)) {
        case Some(n) -> {
          declared = n
        }
        case None -> ()
      }
    } else if Str.startsWith(line, "ok " + toString(done + 1) + " - ") or Str.startsWith(line, "not ok " + toString(done + 1) + " - ") or Str.startsWith(line, "# skip " + toString(done + 1) + " - ") {
      // The synthesised `main` numbers its lines in order, which tells them
      // from a line a test printed itself.
      done += 1
    } else if Str.startsWith(line, "# tests ") {
      finished = true
    }
  }
  NativeTapProgress(declared = declared, stoppedIn = done + 1, finished = finished)
}

// Runs the native test binary at `exePath`, built from the `@test_module`
// `source`, echoes its output and returns the exit code of the run (1 when it
// could not start, timed out or wrote nothing).  A binary that stops before
// its summary gets a `not ok` line for the test it stopped in, and a note of
// the tests that therefore never ran.
func runNativeTestBinary(exePath: in String, source: in String, active: in List[String], declared: in List[String]): Int {
  val noArgs: List[String] = newList()
  val res = ProcessCapture.runCaptureWithDiagnosticsTimeout(exePath, noArgs, "", 600000)
  Console.print(res.stdout)
  if res.stderr.length > 0 {
    Console.error(res.stderr)
  }
  if res.exitCode == -1 {
    printErr("test: failed to start native test binary")
    return 1
  }
  if res.timedOut {
    printErr("test: test binary timed out (600 s limit reached)")
    return 1
  }
  if res.stdout.length == 0 and res.exitCode == 0 {
    printErr("test: compiled test binary produced no TAP output — possible silent compile or runtime failure")
    return 1
  }
  val progress = nativeTapProgress(res.stdout)
  if res.exitCode != 0 and not progress.finished and progress.declared > 0 and progress.stoppedIn <= progress.declared {
    val titles = testTitlesOf(source, active, declared)
    val title = if progress.stoppedIn <= titles.count { " - " + titles[progress.stoppedIn - 1] } else { "" }
    Console.println("not ok " + toString(progress.stoppedIn) + title)
    val notRun = progress.declared - progress.stoppedIn
    Console.println(
      "  the test binary stopped here (exit code " + toString(res.exitCode) +
        "): the process ended inside this test (a crash, an exit, or a panic in a scheduler task, which native cannot catch)" +
        (if notRun > 0 { "; " + toString(notRun) + " later test(s) of it did not run" } else { "" })
    )
  }
  res.exitCode
}

// The source files `[project.packages]` names, directories expanded.
func packageSourcePaths(proj: in Mf.ProjectSection, mfDir: in String): List[String] {
  val paths: List[String] = newList()
  for pkgEntry in proj.packages {
    if pkgEntry.paths.count > 0 {
      for file in pkgEntry.paths {
        paths.add(if Path.isAbsolute(file) { file } else { Path.join(mfDir, file) })
      }
    } else {
      val abs = if Path.isAbsolute(pkgEntry.path) { pkgEntry.path } else { Path.join(mfDir, pkgEntry.path) }
      if File.fileExists(abs) {
        paths.add(abs)
      } else if File.dirExists(abs) {
        for f in Disc.projectEntryFiles(pkgEntry, mfDir, proj).paths.toArray() {
          paths.add(f)
        }
      }
    }
  }
  paths
}

func declaresTestModule(src: in String): Bool {
  for line in Str.split(src, "\n") {
    if Str.startsWith(Str.trim(line), "@test_module") {
      return true
    }
  }
  false
}

/// The `@test_module` files under `<mfDir>/tests` that neither `[project.tests]` nor `[project.packages]` names,
/// sorted. A directory with a `lyric.toml` of its own is another project and is not searched.
pub func unlistedTestModules(proj: in Mf.ProjectSection, mfDir: in String): List[String] {
  val named: List[String] = newList()
  for te in proj.tests {
    named.add(Disc.pathKey(if Path.isAbsolute(te.path) { te.path } else { Path.join(mfDir, te.path) }))
  }
  for p in packageSourcePaths(proj, mfDir) {
    named.add(Disc.pathKey(p))
  }
  val found: List[String] = newList()
  val pending: List[String] = newList()
  pending.add(Path.join(mfDir, "tests"))
  var i = 0
  while i < pending.count {
    val dir = pending[i]
    i += 1
    if not File.dirExists(dir) or File.fileExists(Path.join(dir, "lyric.toml")) {
      continue
    }
    match Dir.enumerateDirectories(dir) {
      case Ok(subs) -> {
        for sub in subs {
          pending.add(Path.join(dir, Path.basename(sub)))
        }
      }
      case Err(_) -> ()
    }
    match Dir.enumerateFiles(dir) {
      case Ok(files) -> {
        for file in files {
          val path = Path.join(dir, Path.basename(file))
          if path.endsWith(".l") and not named.contains(Disc.pathKey(path)) {
            match File.readText(path) {
              case Ok(src) -> if declaresTestModule(src) { found.add(path) }
              case Err(_) -> ()
            }
          }
        }
      }
      case Err(_) -> ()
    }
  }
  sortFileList(found)
}

// W0045: the message naming an unlisted test module and the `[project.tests]` line that lists it.
func unlistedTestModuleWarning(mfPath: in String, mfDir: in String, path: in String): String {
  val prefix = Path.join(mfDir, "tests")
  val relative = "tests" + path.substring(prefix.length, path.length - prefix.length)
  var name = ""
  match File.readText(path) {
    case Ok(src) -> name = firstPackageNameOf(src)
    case Err(_) -> ()
  }
  if name.length == 0 {
    name = "<Name>"
  }
  "warning[W0045]: " + relative + " is a @test_module that " + mfPath +
    " does not list, so `lyric test` does not run it; " +
    "add `\"" +
    name +
    "\" = \"" +
    relative +
    "\"` under [project.tests], or remove the file"
}

func cmdTestManifest(
  mfPath: in String,
  filterArg: in Option[String],
  suites: in List[String],
  targetJvm: in Bool,
  targetNative: in Bool,
  failFast: in Bool,
  runProperties: in Bool,
  propCfg: in TestSynth.PropertyRunConfig,
  cliFeatures: in List[String],
  noDefaultFeatures: in Bool,
  allFeatures: in Bool,
  doctests: in Bool,
  coverage: in Bool,
  minCoverage: in Int,
): Int {
  val mfText = match File.readText(mfPath) {
    case Ok(text) -> text
    case Err(e) -> {
      printErr("test: " + IOError.message(e))
      return 1
    }
  }
  match undeclaredFeaturesError("test", mfPath, cliFeatures) {
    case Some(msg) -> {
      printErr(msg)
      return 1
    }
    case None -> ()
  }
  val manifest: Mf.Manifest = match Mf.parseManifest(mfText, mfPath) {
    case Ok(m) -> m
    case Err(e) -> {
      printErr("test: " + Mf.ManifestError.message(e))
      return 1
    }
  }
  val proj: Mf.ProjectSection = match manifest.project {
    case Some(p) -> p
    case None -> {
      printErr("test: " + mfPath + " has no [project] section")
      return 1
    }
  }
  val testTarget: Emitter.CompileTarget = if targetJvm {
    Emitter.Jvm
  } else if targetNative {
    Emitter.Native
  } else {
    Emitter.Dotnet
  }
  // Jvm and native compile a path or workspace dependency from its source
  // into each test's build; Dotnet links the dependency's built DLL.
  val depsFromSource = compilesDepsFromSource(testTarget)
  match targetSupportError(mfPath, manifest, targetFeatureName(testTarget)) {
    case Some(msg) -> {
      printErr(msg)
      return 1
    }
    case None -> ()
  }

  val mfDir = Path.dirname(mfPath)

  // Set when the `@test_module` fallback below ran files and some failed, in a
  // `--doctests` run that goes on to the packages' doctests.
  var fallbackFailed = false
  if suites.count > 0 {
    if proj.tests.count == 0 {
      printErr("test: --suite selects [project.tests] entries, and " + mfPath + " has none")
      return 1
    }
    val unknown: List[String] = newList()
    for name in suites {
      if not projectDeclaresTest(proj, name) {
        unknown.add(name)
      }
    }
    if unknown.count > 0 {
      val known: List[String] = newList()
      for e in proj.tests {
        known.add(e.name)
      }
      printErr(
        "test: --suite " + Str.joinList(", ", unknown) + " is not a [project.tests] entry of " + mfPath + " (entries: " +
          Str.joinList(", ", known) +
          ")"
      )
      return 1
    }
  }
  if proj.tests.count > 0 {
    for path in unlistedTestModules(proj, mfDir) {
      printErr(unlistedTestModuleWarning(mfPath, mfDir, path))
    }
  }
  if proj.tests.count == 0 and coverage {
    printErr(
      "test: --coverage in project mode needs [project.tests] entries in " + mfPath +
        " (the @test_module fallback runs each file on its own, with a report of its own)"
    )
    return 1
  }
  if proj.tests.count == 0 {
    // Fallback: scan [project.packages] source paths for @test_module files and
    // run each as a single-file test.  Avoids requiring an explicit [project.tests]
    // entry when the test modules live beside their library packages.
    val scanPaths = packageSourcePaths(proj, mfDir)
    val testFiles: List[String] = newList()
    var si = 0
    while si < scanPaths.count {
      val sp = scanPaths[si]
      si += 1
      val src = match File.readText(sp) { case Ok(t) -> t; case Err(_) -> "" }
      if src.length > 0 {
        if declaresTestModule(src) {
          testFiles.add(sp)
        }
      }
    }
    if testFiles.count == 0 and not doctests {
      printErr("test: " + mfPath + " has no [project.tests] entries and no @test_module files found in [project.packages]")
      return 1
    }
    var anyFailed = false
    var ti = 0
    while ti < testFiles.count {
      val tPath = testFiles[ti]
      ti += 1
      Console.println("== test: " + tPath)
      val testArgv: List[String] = newList()
      testArgv.add("test")
      testArgv.add(tPath)
      match filterArg {
        case Some(f) -> {
          testArgv.add("--filter")
          testArgv.add(f)
        }
        case None -> ()
      }
      if targetJvm {
        testArgv.add("--target")
        testArgv.add("jvm")
      }
      if targetNative {
        testArgv.add("--target")
        testArgv.add("native")
      }
      if runProperties {
        testArgv.add("--properties")
        testArgv.add("--property-trials")
        testArgv.add(toString(propCfg.trials))
        testArgv.add("--seed")
        testArgv.add(toString(propCfg.seed))
      }
      val rc = cmdTest(testArgv.toArray())
      if rc != 0 {
        anyFailed = true
      }
      if failFast and anyFailed {
        Console.println("== test: stopped early (--fail-fast)")
        return 1
      }
    }
    // Without --doctests the fallback is the whole run, so it ends here.  With
    // it, the packages' doctests still have to run below, so the fallback's
    // verdict is carried in `fallbackFailed` and folded into the final exit.
    if not doctests {
      if anyFailed {
        return 1
      }
      return 0
    }
    fallbackFailed = anyFailed
  }

  val testExt = outputExt(testTarget, "")

  // Resolve active feature set from manifest defaults + CLI flags via the
  // same shared resolver `lyric build` uses (D045, #5571): `--all-features`
  // activates every declared feature; otherwise defaults apply unless
  // `--no-default-features`, `--features a,b` adds on top, and the set is
  // target-normalized (a non-explicit feature named after another target
  // is swapped for the active target's declared feature — see
  // `resolveManifestFeatures`).  Needed so target-gated kernels
  // (`@cfg(feature = "dotnet")` / `@cfg(feature = "jvm")`, e.g.
  // lyric-storage's Storage.Kernel.Net/Jvm split, #1444) are selected when
  // running a manifest suite on the non-default target.
  val (activeFeatures, mfDeclared) = resolveManifestFeatures(
    mfText,
    mfPath,
    cliFeatures,
    noDefaultFeatures,
    allFeatures,
    testTarget
  )
  // #7189: `activeFeatures` alone (no target pseudo-feature) is correct for
  // `EmitProjectRequest.activeFeatures` below — `pipeParseAndErase` adds
  // `"target." + targetName` internally via `Cfg.withTargetFeature` before
  // erasure. But the pre-emission `synthesizeFor` gating check below runs
  // OUTSIDE that pipeline, so it needs its own copy with the same pseudo-
  // feature already added, or a file-level `@cfg(target = "X")` module is
  // unconditionally reported as gated regardless of the actual `--target`.
  val cfgActiveWithTarget = Cfg.withTargetFeature(activeFeatures, targetFeatureName(testTarget))

  // The manifest's source generators, built before any source is read; each
  // file's @generate directives run as it is read, as in `lyric build`.
  val gens = resolveGenerators(manifest, mfPath)
  val genMf: Option[Mf.Manifest] = Some(value = manifest)

  // Build ProjectPackage entries from [project.packages], matching buildProject.
  val libPkgs: List[Emitter.ProjectPackage] = newList()
  var hadFatal = false
  var pi = 0
  while pi < proj.packages.count {
    val pkgEntry = proj.packages[pi]
    val pkgSources: List[String] = newList()
    // Each source's real path, parallel to `pkgSources` (#6694, #8234).
    val pkgPaths: List[String] = newList()
    if pkgEntry.paths.count > 0 {
      // Explicit file list (TOML array form): every named file goes to the
      // build, whose package merge parses each one and drops a file whose
      // file-level @cfg is off (`Lyric.PackageMerge`), as for a dir package.
      val fileEntries: List[LibFile] = newList()
      var readFailed = false
      var fi = 0
      while fi < pkgEntry.paths.count {
        val absFile = if Path.isAbsolute(pkgEntry.paths[fi]) {
          pkgEntry.paths[fi]
        } else {
          Path.join(mfDir, pkgEntry.paths[fi])
        }
        match File.readText(absFile) {
          case Ok(raw) -> match runSourceGenerators(raw, absFile, genMf, gens) {
            case Some(t) -> fileEntries.add(LibFile(path = absFile, contents = t))
            case None -> {
              hadFatal = true
              readFailed = true
            }
          }
          case Err(e) -> {
            printErr("test: package '" + pkgEntry.name + "': " + IOError.message(e))
            hadFatal = true
            readFailed = true
          }
        }
        fi += 1
      }
      if not readFailed {
        addPackageFiles(fileEntries, pkgEntry.name, cfgActiveWithTarget, pkgSources, pkgPaths)
      }
    } else {
      val abs = if Path.isAbsolute(pkgEntry.path) { pkgEntry.path } else { Path.join(mfDir, pkgEntry.path) }
      if File.fileExists(abs) {
        match File.readText(abs) {
          case Ok(raw) -> {
            val t = match runSourceGenerators(raw, abs, genMf, gens) { case Some(g) -> g; case None -> { hadFatal = true; raw } }
            if fileCfgGatedOut(t, cfgActiveWithTarget) {
              // Package is gated by an inactive feature: substitute an empty stub
              // so that imports of this package from sibling packages resolve, while
              // the @cfg-gated items in those packages are properly elided.
              pkgSources.add("package " + pkgEntry.name + "\n")
            } else {
              pkgSources.add(t)
            }
            pkgPaths.add(abs)
          }
          case Err(e) -> {
            printErr("test: package '" + pkgEntry.name + "': " + IOError.message(e))
            hadFatal = true
          }
        }
      } else if File.dirExists(abs) {
        // The entry's file set is `Lyric.Discovery`'s, as `lyric build`'s:
        // a subdirectory that is another entry's path is that entry's.
        val entryFiles = Disc.projectEntryFiles(pkgEntry, mfDir, proj)
        for problem in entryFiles.problems.toArray() {
          printErr("test: package '" + pkgEntry.name + "': " + problem)
          hadFatal = true
        }
        val lFiles = entryFiles.paths
        if lFiles.count == 0 {
          printErr("test: package '" + pkgEntry.name + "': no .l files found in " + abs)
          hadFatal = true
        } else {
          // Read every file first, then hand them all to the build together.
          val fileEntries: List[LibFile] = newList()
          val sorted = sortFileList(lFiles)
          var readFailed = false
          for f in sorted {
            match File.readText(f) {
              case Ok(raw) -> match runSourceGenerators(raw, f, genMf, gens) {
                case Some(t) -> fileEntries.add(LibFile(path = f, contents = t))
                case None -> {
                  hadFatal = true
                  readFailed = true
                }
              }
              case Err(e) -> {
                printErr("test: package '" + pkgEntry.name + "': " + IOError.message(e))
                hadFatal = true
                readFailed = true
              }
            }
          }
          // All-or-nothing assembly: a partial source list would confuse `@cfg`
          // detection (one missing file can flip the gated-out decision) and
          // produce a misleading downstream "unresolved import" cascade instead
          // of a clear "read failed" error.  `hadFatal` is already set; downstream
          // packages skip importing this one.
          if not readFailed {
            addPackageFiles(fileEntries, pkgEntry.name, cfgActiveWithTarget, pkgSources, pkgPaths)
          }
        }
      } else {
        printErr("test: package '" + pkgEntry.name + "': path not found: " + abs)
        hadFatal = true
      }
    }  // end else (single-file/directory path)
    if pkgSources.count > 0 {
      libPkgs.add(
        Emitter.ProjectPackage(name = pkgEntry.name, sources = pkgSources, paths = pkgPaths, nameFromManifest = true)
      )
    }
    pi += 1
  }

  if hadFatal {
    return 1
  }

  // `--coverage` (D246): the project's own packages are the code under test.
  // Every test run is a process of its own, so the runs' counts are summed
  // from the files they write (`covDumps`).
  val covSession = Cov.newSession()
  val covDumps: List[String] = newList()
  if coverage {
    for lp in libPkgs {
      var ci = 0
      while ci < lp.sources.count {
        val covPath = if ci < lp.paths.count { lp.paths[ci] } else { lp.name }
        lp.sources[ci] = Cov.instrumentInto(covSession, lp.sources[ci], covPath)
        ci += 1
      }
    }
  }

  // Build workspace dependencies first, so their DLLs are available when building
  // path deps and test packages. This mirrors the integration in cli_build.l.
  val requirements = match collectDepRequirements(manifest, mfDir, testTarget) {
    case Ok(r) -> r
    case Err(why) -> {
      printErr(mfPath + ": " + why)
      return 1
    }
  }
  val (wsDepDlls, wsHadError, wsCtxOpt) = buildWorkspaceDeps(
    manifest,
    mfPath,
    testTarget,
    cliFeatures,
    noDefaultFeatures,
    requirements
  )
  if wsHadError {
    return 1
  }

  // Build local-path dependencies in topological order (#2887).
  // Uses an iterative DFS post-order over the full transitive local-path-dep
  // closure so a dep's own local-path dependencies are always built before the
  // dep itself — even when the manifest order is not dependency-first and even
  // when transitive deps are not listed directly in this manifest.
  //
  // Stack entries are pairs stored as alternating elements with tomlPath on top:
  //   add("open"), add(tomlPath)   → tomlPath at count-1, "open" at count-2
  //   pop tomlPath, pop state
  val dfsSeen: List[String] = newList()
  val topoOrder: List[String] = newList()
  val dfsStack: List[String] = newList()

  // Seed the DFS with direct local-path deps (push in reverse for correct pop order).
  var seedIdx = manifest.deps.count - 1
  while seedIdx >= 0 {
    val seedDep = manifest.deps[seedIdx]
    match seedDep.source {
      case Path(seedDir) -> {
        val seedDepDir = if Path.isAbsolute(seedDir) { seedDir } else { Path.join(mfDir, seedDir) }
        dfsStack.add("open")
        dfsStack.add(Path.join(seedDepDir, "lyric.toml"))
      }
      case _ -> ()
    }
    seedIdx -= 1
  }

  while dfsStack.count > 0 {
    val dfsToml = dfsStack[dfsStack.count - 1]
    dfsStack.removeAt(dfsStack.count - 1)
    val dfsState = dfsStack[dfsStack.count - 1]
    dfsStack.removeAt(dfsStack.count - 1)

    if dfsState == "close" {
      topoOrder.add(dfsToml)
      continue
    }

    // "open": skip if already visited (handles diamond deps and back edges).
    // Deduplication uses raw string equality.  Paths are constructed by
    // Path.join against an absolute base directory (mfDir / dfsMfDir), so
    // any `../` segments are inherited from the manifest's `path =` value.
    // Two manifests that refer to the same dep at different relative paths
    // may produce syntactically-distinct strings for the same filesystem
    // entry and would be visited twice.  Path.normalize (which resolves
    // `../` without a syscall) does not yet exist in Std.Path; when it
    // lands, normalize dfsToml here before the seen-set check (#2916).
    var dfsAlreadySeen = false
    var dfsSeenIdx = 0
    while dfsSeenIdx < dfsSeen.count {
      if dfsSeen[dfsSeenIdx] == dfsToml {
        dfsAlreadySeen = true
      }
      dfsSeenIdx += 1
    }
    if dfsAlreadySeen {
      continue
    }
    dfsSeen.add(dfsToml)

    // Push close marker for this node (will fire after all children are processed).
    dfsStack.add("close")
    dfsStack.add(dfsToml)

    // Parse this dep's manifest to discover its own local-path deps,
    // pushing them as children (in reverse for correct DFS pop order).
    match File.readText(dfsToml) {
      case Ok(dfsText) -> {
        match Mf.parseManifest(dfsText, dfsToml) {
          case Ok(dfsMf) -> {
            val dfsMfDir = Path.dirname(dfsToml)
            var childIdx = dfsMf.deps.count - 1
            while childIdx >= 0 {
              val childDep = dfsMf.deps[childIdx]
              match childDep.source {
                case Path(childDir) -> {
                  val childDepDir = if Path.isAbsolute(childDir) { childDir } else { Path.join(dfsMfDir, childDir) }
                  dfsStack.add("open")
                  dfsStack.add(Path.join(childDepDir, "lyric.toml"))
                }
                case _ -> ()
              }
              childIdx -= 1
            }
          }
          case Err(e) -> {
            Console.println(
              "test: warning: cannot parse manifest at '" + dfsToml + "': " + Mf.ManifestError.message(e) +
                "; transitive deps may be missing from build order"
            )
          }
        }
      }
      case Err(e) -> {
        Console.println(
          "test: warning: cannot read manifest at '" + dfsToml + "': " + IOError.message(e) +
            "; transitive deps may be missing from build order"
        )
      }
    }
  }

  // Build each dep in topo order; skip those already built.  Skipped
  // entirely on Jvm — mirrors `buildWorkspaceDeps`'s Jvm early-return
  // (#5571): a JVM test run never reads a dependency's `bin/<name>.dll`
  // (the `dllMatters` gate below, #6750/#6697); it compiles the
  // dependency's SOURCE straight into the bundle via `depTemplatePkgsList`.
  // Native is skipped for the same reason (#7833): it has no restored form
  // of a dependency at all.
  // Building it anyway would run codegen for `testTarget = Jvm` while
  // writing to whatever filename `[project].output_assembly` names — for
  // every real path-dep manifest in this repo (lyric-web et al.) that is a
  // plain `.dll`, since `resolveDepDllPath` honors `output_assembly`
  // verbatim regardless of the `ext` passed in. A JVM run building first
  // would silently overwrite that dependency's `bin/<name>.dll` with real
  // JVM bytecode, breaking the next `--target dotnet` build/test that
  // expects an MSIL PE there (#6770). It would also make a dependency that
  // cannot build for Jvm fatal here, contradicting #6264's "an absent
  // path-dep .dll must not be fatal on Jvm" decision.
  if not depsFromSource {
    var topoIdx = 0
    while topoIdx < topoOrder.count {
      val buildToml = topoOrder[topoIdx]
      match resolveDepDllPath(buildToml, testExt) {
        case Ok(info) -> {
          val depDir = Path.dirname(buildToml)
          if requirements.containsKey(dirRequirementKey(depDir)) {
            // Built with the features the build asks of it, and again when they change (D1655).
            match buildWorkspaceDep(info.pkgName, depDir, testTarget, cliFeatures, noDefaultFeatures, None, newList(), requirements) {
              case Ok(_) -> ()
              case Err(msg) -> {
                printErr("test: failed to build dep '" + info.pkgName + "': " + msg)
                return 1
              }
            }
          } else if not File.fileExists(info.dllPath) {
            Console.println("test: building dep '" + info.pkgName + "' ...")
            val buildRc = buildProject(
              buildToml,
              None,
              testTarget,
              newList(),
              false,
              false,
              false,
              None,
              None,
              newList(),
              Some(value = requirements)
            )
            if buildRc != 0 {
              printErr("test: failed to build dep '" + info.pkgName + "'")
              return 1
            }
          }
        }
        case Err(e) -> {
          printErr("test: " + e)
          return 1
        }
      }
      topoIdx += 1
    }
  }

  // Resolve local-path dependencies to DLL paths, matching buildProject.
  // Also track unique dep bin directories so the test runtimeconfig can
  // include additionalProbingPaths — this lets dotnet exec locate stdlib
  // DLLs (e.g. Lyric.Stdlib.Testing) that live in the dep's bin dir but
  // are not merged into the main dep bundle (e.g. Lyric.Stdlib.dll).
  val restoredDlls: List[String] = newList()
  val seenDeps: List[String] = newList()
  // Add workspace dependency DLLs (direct + transitive) first.
  var wi = 0
  while wi < wsDepDlls.count {
    val wsEntry = wsDepDlls[wi]
    restoredDlls.add(wsEntry)
    val wsTab = Str.indexOfRaw(wsEntry, "\t")
    val wsName = if wsTab >= 0 { wsEntry.substring(0, wsTab) } else { wsEntry }
    seenDeps.add(wsName)
    wi += 1
  }
  val depBinDirs: List[String] = newList()
  val depTemplatePkgsList: List[Emitter.ProjectPackage] = newList()
  // The `@cfg` features each bundled dependency package is erased with
  // (`collectDepPackageFeatures`, #7378).
  val depPackageFeatures: List[Pipe.PackageFeatureSet] = newList()
  var di = 0
  while di < manifest.deps.count {
    val dep = manifest.deps[di]
    match dep.source {
      case Path(dir) -> {
        val depDir = if Path.isAbsolute(dir) { dir } else { Path.join(mfDir, dir) }
        val depToml = Path.join(depDir, "lyric.toml")
        if isGeneratorDep(depDir) {
          // A source generator is built and run by `resolveGenerators`, never
          // linked or compiled into the consumer (D150).
          ()
        } else if File.fileExists(depToml) {
          match resolveDepDllPath(depToml, testExt) {
            case Ok(info) -> {
              val depBinDir = Path.dirname(info.dllPath)
              // #6750: mirrors `resolveManifestDependencies`'s `dllMatters`
              // gate (#6697) — a path dependency's own `bin/<name>.dll` is
              // always an MSIL PE (the manifest's `output_assembly` names a
              // plain `.dll` regardless of what target built it), never a
              // JVM-compatible JAR. On Jvm the dep's SOURCE is what matters
              // (compiled directly into the bundle below via
              // `depTemplatePkgsList`, folded into `libPkgs`) — a stray
              // leftover `.dll` from an earlier `--target dotnet` build of
              // the same dependency directory must never reach
              // `EmitProjectRequest.restoredDllPaths`, or the JVM
              // restored-dep loader (`Lyric.RestoredPackages.loadRestoredPackageJvm`,
              // #3094) hard-fails trying to read it as a JAR.
              val dllMatters = not depsFromSource
              if File.fileExists(info.dllPath) {
                if dllMatters and not stringListContains(seenDeps, dep.name) {
                  restoredDlls.add(dep.name + "\t" + info.dllPath)
                  seenDeps.add(dep.name)
                  collectTransitiveDepDlls(depDir, wsCtxOpt, lockFileOf(mfDir, wsCtxOpt), seenDeps, restoredDlls)
                }
                // Collect unique dep bin directories for runtime probing.
                var alreadyHave = false
                var ddi = 0
                while ddi < depBinDirs.count {
                  if depBinDirs[ddi] == depBinDir {
                    alreadyHave = true
                  }
                  ddi += 1
                }
                if not alreadyHave {
                  depBinDirs.add(depBinDir)
                }
              } else if dllMatters {
                printErr("test: local dep '" + dep.name + "' could not be built")
                return 1
              }
            }
            case Err(e) -> {
              printErr("test: local dep '" + dep.name + "': " + e)
            }
          }
          collectDepPackageFeatures(depDir, cliFeatures, noDefaultFeatures, testTarget, depPackageFeatures, requirements)
          // Collect source files from this path dep for cross-package aspect template
          // resolution (parity with cli_build.l; fixes lyric build vs lyric test --manifest
          // inconsistency where A0045 fired for aspects that built cleanly — #3649).
          match File.readText(depToml) {
            case Ok(depMfText) -> {
              match Mf.parseManifest(depMfText, depToml) {
                case Ok(depMf) -> {
                  match depMf.project {
                    case Some(depProj) -> {
                      var pki = 0
                      while pki < depProj.packages.count {
                        val pkgEntry = depProj.packages[pki]
                        val srcList: List[String] = newList()
                        val srcPathList: List[String] = newList()
                        for problem in readDepEntrySources(pkgEntry, depDir, depProj, srcList, srcPathList).toArray() {
                          printErr("test: dep '" + dep.name + "': " + problem)
                        }
                        if srcList.count > 0 {
                          depTemplatePkgsList.add(
                            Emitter.ProjectPackage(name = pkgEntry.name, sources = srcList, paths = srcPathList, nameFromManifest = true)
                          )
                        }
                        pki += 1
                      }
                    }
                    case None -> ()
                  }
                }
                case Err(_) -> ()
              }
            }
            case Err(_) -> ()
          }
        } else {
          printErr("test: local dep '" + dep.name + "' — no lyric.toml found at '" + depToml + "'")
        }
      }
      case Workspace(_) -> {
        // A `{ workspace = true }` dep's DLL is already covered by `wsDepDlls`
        // above (built for Dotnet, deliberately skipped for Jvm — see
        // `buildWorkspaceDeps`'s header comment). Collect its source into
        // `depTemplatePkgsList` regardless of target — on Dotnet this feeds
        // cross-package aspect/wire-template resolution (parity with a
        // `path = "..."` dep, #3498); on Jvm it is additionally compiled as a
        // real bundle package below (folded into `libPkgs`) — a `{ workspace
        // = true }` dep's own `.dll` is never a JVM-compatible restored-dep
        // JAR (#6750, mirroring the Path branch above), so its SOURCE is the
        // only way Jvm sees the workspace dependency's symbols (#6136).
        match linkedDepDir(dep, mfDir, wsCtxOpt, lockFileOf(mfDir, wsCtxOpt)) {
          case None -> ()
          case Some(depDir) -> if not isGeneratorDep(depDir) {
            collectDepTemplateSources(depDir, dep.name, depTemplatePkgsList)
            collectDepPackageFeatures(depDir, cliFeatures, noDefaultFeatures, testTarget, depPackageFeatures, requirements)
          }
        }
      }
      // A restored git dependency is a source checkout, handled like a
      // workspace dependency (#9037).
      case Git(_, _, _, _) -> {
        match linkedDepDir(dep, mfDir, wsCtxOpt, lockFileOf(mfDir, wsCtxOpt)) {
          case None -> ()
          case Some(depDir) -> if not isGeneratorDep(depDir) {
            collectDepTemplateSources(depDir, dep.name, depTemplatePkgsList)
            collectDepPackageFeatures(depDir, cliFeatures, noDefaultFeatures, testTarget, depPackageFeatures, requirements)
          }
        }
      }
      case _ -> ()
    }
    di += 1
  }

  // On Jvm, a workspace/path dependency's own packages must be compiled
  // as real bundle packages (not just scanned for templates): the JVM
  // backend has no restored-DLL symbol resolution path at all (#6136), so
  // `depTemplatePkgsList` — collected above for both dep source forms — is
  // the only source of the dependency's types/functions available to the
  // consumer's test/library packages.  Harmless to also keep populating it
  // for the template-scan use below: `Weaver.collectAspectTemplates` /
  // `WireExpand.collectWireTemplates` simply re-scan the same source a
  // second time.
  // `[layers]` (docs/65 §5, D149), checked on the project's own packages
  // before the JVM path below folds dependency sources into `libPkgs`.
  val layered = match checkProjectLayers(manifest, mfPath, libPkgs, depTemplatePkgsList, restoredDlls, testTarget, activeFeatures, mfDeclared) {
    case Some(l) -> l
    case None -> return 1
  }
  while libPkgs.count > 0 {
    libPkgs.removeAt(libPkgs.count - 1)
  }
  for lp in layered {
    libPkgs.add(lp)
  }

  // Native folds them the same way (#7833), and has nothing else to offer a
  // registry or git dependency, which it reports and stops on.
  if depsFromSource {
    val transitiveUnsupported = collectTransitiveDepSources(
      manifest,
      mfDir,
      cliFeatures,
      noDefaultFeatures,
      testTarget,
      depTemplatePkgsList,
      depPackageFeatures,
      true,
      requirements
    )
    if targetNative and (nativeUnsupportedDeps(manifest, lockFileOf(mfDir, wsCtxOpt), true) or transitiveUnsupported) {
      return 1
    }
    var jdpi = 0
    while jdpi < depTemplatePkgsList.count {
      libPkgs.add(depTemplatePkgsList[jdpi])
      jdpi += 1
    }
  }

  // Include the bootstrap CLI DLL directory in the runtime probing paths so
  // that host-shim DLLs compiled alongside it (e.g. Lyric.Session.Host.dll)
  // are locatable when the compiled test DLL runs via `dotnet exec`.
  // LYRIC_CLI_DLL is set by Program.fs when the CLI is a dotnet exec DLL
  // (the typical CI case); it is unset for native AOT binaries.
  val cliDll = Environment.getVarOrDefault("LYRIC_CLI_DLL", "")
  if cliDll.length > 0 {
    val cliDir = Path.dirname(cliDll)
    var haveCliDir = false
    var hdi = 0
    while hdi < depBinDirs.count {
      if depBinDirs[hdi] == cliDir {
        haveCliDir = true
      }
      hdi += 1
    }
    if not haveCliDir {
      depBinDirs.add(cliDir)
    }
  }

  val testOutDir = Path.join(mfDir, ".lyric-test")
  match File.createDir(testOutDir) {
    case Ok(_) -> ()
    case Err(e) -> {
      printErr("test: cannot create '" + testOutDir + "': " + IOError.message(e))
      return 1
    }
  }

  var totalPassed = 0
  var totalFailed = 0
  // Test entries not compiled because `--filter` selects none of their tests.
  var totalNotRun = 0

  // Resolved once (matching buildProject): a `[nuget]` dependency may itself
  // be a Lyric package (e.g. `Lyric.Web`), so its contract is routed through
  // the same restored-dep path a workspace/path dependency uses instead of
  // leaving it to the auto-FFI metadata guess (#5004).
  val allNugetAssets = resolveAllNugetAssets(mfDir)
  val nugetPaths = allNugetAssets.dllPaths
  if targetNative {
    warnNativeIgnoresHostTables(manifest)
  } else {
    warnIfNugetUnresolved(mfDir, manifest.nuget, nugetPaths)
  }
  val (nugetLyricEntries, nugetThirdPartyPaths) = partitionNugetLyricDeps(nugetPaths)
  // #6750: NuGet is the dotnet-only package channel (docs/39
  // §"NuGet.org as the .NET channel"; Maven is the JVM channel), so a
  // NuGet-restored Lyric package's MSIL `.dll` can't satisfy the JVM
  // restored-dep JAR loader either (#6697 applied the same routing to
  // `resolveManifestDependencies`) — route it through
  // `nugetThirdPartyPaths` instead so it surfaces via the existing
  // "NuGet assembly resolution is not yet supported on the JVM target"
  // W0006 warning rather than crashing the build.
  if targetJvm {
    for entry in nugetLyricEntries {
      val tabPos = Str.indexOfRaw(entry, "\t")
      val entryPath = if tabPos >= 0 { entry.substring(tabPos + 1, entry.length - tabPos - 1) } else { entry }
      nugetThirdPartyPaths.add(entryPath)
    }
  } else {
    for entry in nugetLyricEntries {
      restoredDlls.add(entry)
    }
  }
  val nativeAssetPaths = allNugetAssets.nativePaths

  // For a JVM manifest suite, inject the resolved Maven classpath into
  // LYRIC_FFI_JARS (mirroring `buildProject`'s `injectMavenClasspathForJvm`
  // call) so `[maven]`-declared types resolve at compile time, and keep the
  // classpath string around to run the compiled JAR with `java -cp` below —
  // a bundled JVM test JAR does not embed its Maven dependencies, so `java
  // -jar` alone cannot find them at runtime.  `defer` runs at this
  // function's scope exit (fall-off or the `failFast` early return below),
  // so `savedFfiJarsOpt` is declared in this outer scope rather than inside
  // the `if` — a `defer` nested in the `if` would instead fire when that
  // narrower block exits, immediately undoing the injection.
  var mavenJarColonSep = ""
  var savedFfiJarsOpt: Option[String] = None
  if targetJvm {
    val injection = injectMavenClasspathForJvm(mfDir, manifest)
    mavenJarColonSep = injection.classpathColonSep
    savedFfiJarsOpt = injection.savedFfiJars
  }
  defer {
    restoreMavenClasspath(savedFfiJarsOpt)
  }

  // The satellites of published libraries (docs/76 §8.2): each job links the `debug` variant of this machine's.
  // A test build is always a debug one, so it takes the `debug` profile and no release contracts.
  var satelliteDirs: List[String] = newList()
  var satelliteLibs: List[NativeLibDecl] = newList()
  if targetNative {
    val lockFile = lockFileOf(mfDir, wsCtxOpt)
    val linked = match withSourceRegistryDeps(manifest, mfDir) {
      case Ok(m) -> m
      case Err(why) -> {
        printErr(mfPath + ": " + why)
        return 1
      }
    }
    if hasSatelliteDeps(linked, lockFile) {
      val satelliteBuild = SatelliteBuild(
        triple = LlvmBridge.hostSatelliteTriple(),
        profile = "debug",
        releaseContracts = "",
        contracts = match manifest.contracts { case Some(cs) -> cs.enabled; case None -> true },
        cliFeatures = cliFeatures,
        noDefaultFeatures = noDefaultFeatures,
        requirements = requirements
      )
      val link = match prepareSatellites(linked, lockFile, satelliteBuild) {
        case Ok(l) -> l
        case Err(why) -> {
          printErr(mfPath + ": " + why)
          return 1
        }
      }
      for name in link.packages {
        libPkgs.add(prebuiltProjectPackage(name))
      }
      satelliteDirs = link.dirs
      satelliteLibs = link.libDecls
    }
  }
  // The bridge links the packages with no sources from these directories (docs/76 N-P1).
  val previousPrebuilt = Environment.getVarOrDefault("LYRIC_NATIVE_PREBUILT_DIR", "")
  if satelliteDirs.count > 0 {
    Environment.setVar("LYRIC_NATIVE_PREBUILT_DIR", withPrebuiltDirs(previousPrebuilt, satelliteDirs))
  }
  defer {
    if satelliteDirs.count > 0 {
      Environment.setVar("LYRIC_NATIVE_PREBUILT_DIR", previousPrebuilt)
    }
  }

  // A native test binary links what a native build of the project links:
  // `[native].extra_libs` and the `[native.libs]` of the manifest and of its
  // dependencies, at the manifest's `opt_level`.  It is always built for this
  // machine, which runs it, so `[native].triple` does not apply.
  var nativeOpt = ""
  val nativeLinkArgs: List[String] = newList()
  var nativeLibPlan = emptyNativeLinkPlan()
  if targetNative {
    match manifest.native {
      case Some(nc) -> {
        nativeOpt = nc.optLevel
        for lib in nc.extraLibs {
          nativeLinkArgs.add(lib)
        }
      }
      case None -> ()
    }
    val libDecls = nativeLibDeclsOf(manifest, mfDir)
    for d in depNativeLibDecls(manifest, mfDir) {
      libDecls.add(d)
    }
    for d in satelliteLibs {
      libDecls.add(d)
    }
    nativeLibPlan = resolveNativeLibs(libDecls, "")
    if nativeLibPlan.errors.count > 0 {
      for e in nativeLibPlan.errors {
        printErr(mfPath + ": " + e)
      }
      return 1
    }
    for a in nativeLibPlan.args {
      nativeLinkArgs.add(a)
    }
  }

  // The runs of the suite: each `[project.tests]` entry, then (`--doctests`)
  // one per source file of a `[project.packages]` entry that has doctests.
  // A doctest run carries its synthesised module in `jobSources`
  // ("" for a test file that is read from `jobAbs`).
  val jobNames: List[String] = newList()
  val jobPaths: List[String] = newList()
  val jobAbs: List[String] = newList()
  val jobSources: List[String] = newList()
  var ji = 0
  while ji < proj.tests.count {
    val te = proj.tests[ji]
    if suiteSelected(suites, te.name) {
      jobNames.add(te.name)
      jobPaths.add(te.path)
      jobAbs.add(if Path.isAbsolute(te.path) { te.path } else { Path.join(mfDir, te.path) })
      jobSources.add("")
    }
    ji += 1
  }
  if doctests {
    for lp in libPkgs {
      if projectDeclaresPackage(proj, lp.name) {
        var di2 = 0
        while di2 < lp.sources.count {
          val dpath = if di2 < lp.paths.count { lp.paths[di2] } else { "" }
          val dm = TestSynth.buildDoctestModule(lp.sources[di2], dpath)
          if dm.count > 0 {
            jobNames.add("doctests " + lp.name + " " + Path.basename(dpath))
            jobPaths.add(dpath)
            jobAbs.add(dpath + "#doctests")
            jobSources.add(dm.source)
          }
          di2 += 1
        }
      }
    }
  }

  val buildSettings = TestBuildSettings(
    target = testTarget,
    activeFeatures = activeFeatures,
    declaredFeatures = mfDeclared,
    packageVersion = manifest.packageSection.version,
    nugetAssemblyPaths = nugetThirdPartyPaths,
    packageFeatures = depPackageFeatures,
    contractsEnabled = match manifest.contracts { case Some(cs) -> cs.enabled; case None -> true }
  )
  // The shared library build is made at most once per run, into this run's
  // `.lyric-test/`, and `sharedLibOk` describes that build only: no run links
  // a build an earlier run left behind.  Reusing one across runs would need a
  // key over the library's sources, features and dependencies.
  val sharedLibStem = sharedTestLibraryStem(jobPaths)
  val sharedLibPath = Path.join(testOutDir, sharedLibStem + testExt)
  var sharedLibAttempted = false
  var sharedLibOk = false
  var sharedLibUnbuildable = false

  var ti = 0
  while ti < jobNames.count {
    val jobName = jobNames[ti]
    val jobPath = jobPaths[ti]
    val abs = jobAbs[ti]
    Console.println("== " + jobName + " (" + jobPath + ")")

    val testSource = if jobSources[ti].length > 0 {
      jobSources[ti]
    } else {
      match File.readText(abs) {
        case Ok(raw) -> match runSourceGenerators(raw, abs, genMf, gens) {
          case Some(t) -> t
          case None -> {
            totalFailed += 1
            ti += 1
            continue
          }
        }
        case Err(e) -> {
          printErr("test: " + IOError.message(e))
          totalFailed += 1
          ti += 1
          continue
        }
      }
    }

    val testSourceRun = if coverage { Cov.instrumentTestModule(covSession, testSource, abs, false) } else { testSource }
    var synthFailed = false
    var rewritten = ""
    // #6868: pass the already-resolved manifest `activeFeatures`/`mfDeclared`
    // (line ~1023) through to the gating check inside `synthesizeFor`, so a
    // file-level `@cfg` on this test package is judged against the SAME
    // feature set `EmitProjectRequest` below will actually compile with —
    // not an empty set that could disagree with a manifest that activates
    // the gating feature.
    // Native reports through `Std.Console` (`synthesizeFor`'s native mode);
    // `--properties` was refused for it in `cmdTest`.
    val testSynthResult = if runProperties {
      TestSynth.synthesizeFor(testSourceRun, filterArg, false, true, propCfg, cfgActiveWithTarget, mfDeclared)
    } else {
      TestSynth.synthesizeFor(testSourceRun, filterArg, targetNative, false, propCfg, cfgActiveWithTarget, mfDeclared)
    }
    match testSynthResult {
      case Synthesised(rw, testCnt, _, selectedCnt) -> {
        if selectedCnt == 0 and testCnt > 0 {
          // Nothing in this module would run, so skip its whole-project compile.
          Console.println(toString(testCnt) + " test(s), none match --filter; not compiled")
          totalNotRun += 1
          synthFailed = true
        } else {
          rewritten = if coverage { TestSynth.withCoverageDump(rw) } else { rw }
        }
      }
      case NoTestModule(span) -> {
        printErr(abs + ":" + toString(span.startPos.line) + ": not a @test_module — add @test_module annotation")
        totalFailed += 1
        synthFailed = true
      }
      case UserMainExists(span) -> {
        printErr(abs + ":" + toString(span.startPos.line) + ": @test_module cannot define func main()")
        totalFailed += 1
        synthFailed = true
      }
      case ParseFailures(diags) -> {
        for d in diags.toArray() {
          printDiag(d)
        }
        totalFailed += 1
        synthFailed = true
      }
      case Gated(span) -> {
        Console.println(abs + ":" + toString(span.startPos.line) + ": 0 test(s), module gated by inactive @cfg")
        synthFailed = true
      }
    }
    if synthFailed {
      ti += 1
      continue
    }

    // Compile the library packages together with the synthesised test package
    // via emitProject so each package declaration is a separate compilation
    // unit — concatenating sources into a single-file emit is invalid when
    // the project contains more than one `package` declaration.
    // The test package is first in `allPkgs` so its synthesized main() is recorded as the entry point by the
    // first-wins semantics in addPackageTokens (#2885); the fallback build below orders the library packages
    // before it unless one of them declares a `main`.
    val allPkgs: List[Emitter.ProjectPackage] = newList()
    // A `@test_module` that declares the package of a `[project.packages]`
    // entry is merged into that package (#678, D245): its tests reach the
    // package's non-`pub` items.
    val mergeIdx = indexOfPackageNamed(libPkgs, Release.packageNameOf(rewritten))
    var mainClass = jobName
    if mergeIdx >= 0 {
      val merged = mergeTestModuleIntoPackage(libPkgs[mergeIdx], rewritten, abs)
      mainClass = merged.name
      allPkgs.add(merged)
    } else {
      val testSrcs: List[String] = newList()
      testSrcs.add(rewritten)
      val testPaths: List[String] = newList()
      // #6609: use the already-resolved absolute path (`abs`, computed above)
      // for diagnostic attribution, not the raw `jobPath` — which is
      // manifest-relative whenever the manifest names the test with a
      // relative path.
      testPaths.add(abs)
      allPkgs.add(Emitter.ProjectPackage(name = jobName, sources = testSrcs, paths = testPaths, nameFromManifest = true))
    }
    val asmStem = stemOf(Path.basename(jobPath), 2)
    val outPath = Path.join(testOutDir, asmStem + testExt)
    // #8648: an entry that does not merge into a library package links one
    // build of the `[project.packages]` library, made the first time an entry
    // needs it, instead of compiling the whole library again for every entry
    // (#8667: on the JVM too, as a restored JAR, #3094).  A merging entry
    // reaches its package's non-`pub` items, so it still compiles the library
    // with the entry.  On the JVM the library build also carries the path
    // dependencies' packages, which a JVM build compiles from source (#6750).
    // A native binary is one whole-program compile with nothing to link a
    // library build into, so on native every entry compiles the library too.
    val wantSharedLibrary = mergeIdx < 0 and libPkgs.count > 0 and not targetNative
    if wantSharedLibrary and not sharedLibAttempted {
      sharedLibAttempted = true
      Console.println("== building the [project.packages] library once for the test entries")
      val libRequest = testBuildRequest(
        buildSettings,
        libPkgs,
        sharedLibStem,
        sharedLibPath,
        restoredDlls,
        depTemplatePkgsList
      )
      if targetJvm {
        // On the JVM a library may build only with a consumer: generics are
        // erased, so a library generic that calls another package's generic
        // needs a concrete instantiation one of the entries supplies (M0004).
        // A library that does not build on its own is therefore compiled with
        // each entry, as before (#8667); its diagnostics are collected and
        // only the first error is named.
        val located: List[DiagUtil.LocatedDiagnostic] = newList()
        val libResult = Emitter.emitProjectCollecting(libRequest, located)
        val reason = linkedBuildFallbackReason(libResult, located)
        if reason.length == 0 {
          for ld in located {
            printErr(DiagUtil.diagFormatLocated(ld))
          }
          for d in libResult.diagnostics.toArray() {
            printDiag(d)
          }
          sharedLibOk = true
        } else {
          Console.println(
            "note: the [project.packages] library does not build on its own on the JVM (" + reason +
              "); compiling each entry with it"
          )
          sharedLibUnbuildable = true
        }
      } else {
        val libResult = Emitter.emitProject(libRequest)
        var libFailed = false
        for d in libResult.diagnostics.toArray() {
          match d.severity {
            case DiagError -> {
              libFailed = true
            }
            case DiagWarning -> ()
          }
          printDiag(d)
        }
        sharedLibOk = not libFailed
      }
    }
    val linkSharedLibrary = wantSharedLibrary and not sharedLibUnbuildable
    if linkSharedLibrary and not sharedLibOk {
      printErr(abs + ": test build failed: the [project.packages] library does not compile (errors above)")
      totalFailed += 1
      ti += 1
      continue
    }
    // Linking is only a shortcut.  The linked attempt collects its
    // diagnostics instead of printing them; an entry it does not build, or
    // builds with a call left unresolved (a restored-package gap, such as a
    // qualified read of a non-literal `pub val`, T0115, #6133), is compiled
    // with the library as before, so a test never sees a difference beyond
    // the time it takes and the output shows only the build that counts.
    var linkFallbackReason = ""
    var linkedResult: Option[Emitter.EmitResult] = None
    if linkSharedLibrary {
      val located: List[DiagUtil.LocatedDiagnostic] = newList()
      val attempt = Emitter.emitProjectCollecting(
        testBuildRequest(
          buildSettings,
          allPkgs,
          asmStem,
          outPath,
          withSharedLibrary(restoredDlls, sharedLibStem, sharedLibPath),
          withLibraryTemplates(depTemplatePkgsList, libPkgs)
        ),
        located
      )
      linkFallbackReason = linkedBuildFallbackReason(attempt, located)
      if linkFallbackReason.length == 0 {
        for ld in located {
          printErr(DiagUtil.diagFormatLocated(ld))
        }
        linkedResult = Some(value = attempt)
      }
    }
    val result = match linkedResult {
      case Some(r) -> r
      case None -> {
        // The entry's package first, then the library packages (or the one it merges into is the entry itself): entry-point
        // selection is positional (the first package declaring `main` wins, #2885), so a library's own `main` stays ignored.  Each
        // front end checks a package after the packages it imports whatever the order they are listed in, so a call that leaves
        // out an argument a dependency declares reads the default that package's interface carries (D482, D1400, #10025).
        val ordered: List[Emitter.ProjectPackage] = newList()
        ordered.add(allPkgs[0])
        var oi = 0
        while oi < libPkgs.count {
          if oi != mergeIdx {
            ordered.add(libPkgs[oi])
          }
          oi += 1
        }
        if targetNative {
          Emitter.emitNativeProject(
            ordered,
            outPath,
            "",
            nativeOpt,
            nativeLinkArgs,
            newList(),
            activeFeatures,
            mfDeclared,
            buildSettings.packageVersion,
            buildSettings.contractsEnabled,
            depPackageFeatures
          )
        } else {
          Emitter.emitProject(testBuildRequest(buildSettings, ordered, asmStem, outPath, restoredDlls, depTemplatePkgsList))
        }
      }
    }
    val jobRestoredDlls = match linkedResult {
      case Some(_) -> withSharedLibrary(restoredDlls, sharedLibStem, sharedLibPath)
      case None -> restoredDlls
    }
    var hadBuildError = false
    for d in result.diagnostics.toArray() {
      match d.severity {
        case DiagError -> {
          hadBuildError = true
        }
        case DiagWarning -> ()
      }
      printDiag(d)
    }
    if hadBuildError {
      printErr(abs + ": test build failed")
      totalFailed += 1
      ti += 1
      continue
    }
    if linkFallbackReason.length > 0 {
      Console.println("note: compiled with the library instead of linking its shared build (" + linkFallbackReason + ")")
    }
    if coverage {
      val covDump = outPath + ".cov"
      beginCoverageRun(covDump)
      covDumps.add(covDump)
    }
    // The self-hosted codegen references the stdlib under its split
    // per-package assembly names (`Lyric.Stdlib.Core`, `Lyric.Stdlib.Testing`,
    // …), but a manifest dependency build ships only the bundled
    // `Lyric.Stdlib.dll` in the dep's bin dir.  The split DLLs (and their host
    // shims + `FSharp.Core`) ship beside the running `lyric` binary
    // (`appBaseDirectory()` — the publish/SDK lib dir).  `additionalProbingPaths`
    // only resolves NuGet-structured layouts, not a flat lib dir, so co-locate
    // the referenced assemblies next to the test instead — mirroring the
    // single-file `cmdTest` path.  Without this `dotnet exec` fails with
    // `Could not load file or assembly 'Lyric.Stdlib.Core'` (#1468 / #1841).
    val testExitCode = if targetNative {
      // The build wrote a self-contained executable (`.exe` on Windows); the
      // shared libraries `[native.libs]` names ship beside it.
      val exePath = match result.outputPath { case Some(p) -> p; case None -> outPath }
      val bundleErrors = bundleNativeLibs(nativeLibPlan, exePath)
      for e in bundleErrors {
        printErr("test: " + e)
      }
      if bundleErrors.count > 0 {
        1
      } else {
        runNativeTestBinary(exePath, testSource, cfgActiveWithTarget, mfDeclared)
      }
    } else if targetJvm {
      // JVM: the bundled JAR is self-contained for pure-Lyric/JDK code, but
      // `[maven]` third-party classes are resolved from `mavenJarColonSep`
      // only at compile time (LYRIC_FFI_JARS) — they are not copied into the
      // JAR — so a manifest with Maven deps must run with an explicit `-cp`
      // (which requires the Main-Class name, since `-cp` and `-jar` are
      // mutually exclusive on the `java` command line; `mainClass` is
      // exactly that name — see `Jvm.Bridge`'s Main-Class derivation from the
      // dotted package declaration, which for a synthesised test module is
      // the manifest's `[project.tests]` key).
      // A linked entry's JAR holds only its own packages: the library's
      // classes come from the shared library JAR, after the entry's own so
      // the classes both bundle (the standard library's) resolve to the
      // entry's.
      val linkedLibJar = match linkedResult { case Some(_) -> sharedLibPath; case None -> "" }
      val jvmArgs: List[String] = newList()
      if mavenJarColonSep.length > 0 or linkedLibJar.length > 0 {
        var classpath = outPath
        if linkedLibJar.length > 0 {
          classpath = classpath + ":" + linkedLibJar
        }
        if mavenJarColonSep.length > 0 {
          classpath = mavenJarColonSep + ":" + classpath
        }
        // `-cp` bypasses the JAR manifest's Enable-Native-Access (D158).
        jvmArgs.add("--enable-native-access=ALL-UNNAMED")
        jvmArgs.add("-cp")
        jvmArgs.add(classpath)
        jvmArgs.add(mainClass)
      } else {
        jvmArgs.add("-jar")
        jvmArgs.add(outPath)
      }
      val jvmRes = ProcessCapture.runCaptureWithDiagnosticsTimeout("java", jvmArgs, "", 600000)
      Console.print(jvmRes.stdout)
      if jvmRes.stderr.length > 0 {
        Console.error(jvmRes.stderr)
      }
      if jvmRes.exitCode == -1 {
        printErr("test: failed to start java")
        1
      } else if jvmRes.timedOut {
        printErr("test: test binary timed out (600 s limit reached)")
        1
      } else if jvmRes.stdout.length == 0 and jvmRes.exitCode == 0 {
        printErr("test: compiled test binary produced no TAP output — possible silent compile or runtime failure")
        1
      } else {
        jvmRes.exitCode
      }
    } else {
      // Discovery is non-hardcoded (findCompiledLibDir): the compiled stdlib
      // may live beside the running binary, under the SDK `lib/` dir, or
      // under a dev `.bootstrap/stage1` tree — not always directly at
      // `appBaseDirectory()`, which silently copies nothing when the bundle
      // lives one level down (#5066).
      copyRuntimeDepsBeside(outPath, findCompiledLibDir())
      // Co-locate each local-path dependency's output DLL (e.g. a sibling
      // package's `Cache.dll`) beside the test assembly — a flat probing path
      // can't resolve the dep's non-NuGet bin layout.  This subsumes the manual
      // dep-DLL copy the CI ecosystem step used to do by hand.
      copyRestoredDepDlls(outPath, jobRestoredDlls)
      copyNugetAssembliesBeside(outPath, nugetThirdPartyPaths)
      copyNugetNativeAssetsBeside(outPath, nativeAssetPaths)
      writeRuntimeConfigWithProbing(outPath, depBinDirs)

      val execArgs: List[String] = newList()
      execArgs.add("exec")
      execArgs.add(outPath)
      val mfDotnetRes = ProcessCapture.runCaptureWithDiagnosticsTimeout("dotnet", execArgs, "", 600000)
      Console.print(mfDotnetRes.stdout)
      if mfDotnetRes.stderr.length > 0 {
        Console.error(mfDotnetRes.stderr)
      }
      if mfDotnetRes.exitCode == -1 {
        printErr("test: failed to start dotnet")
        1
      } else if mfDotnetRes.timedOut {
        printErr("test: test binary timed out (600 s limit reached)")
        1
      } else if mfDotnetRes.stdout.length == 0 and mfDotnetRes.exitCode == 0 {
        printErr("test: compiled test binary produced no TAP output — possible silent compile or runtime failure")
        1
      } else {
        mfDotnetRes.exitCode
      }
    }
    if testExitCode == 0 {
      totalPassed += 1
    } else {
      totalFailed += 1
    }
    if failFast and totalFailed > 0 {
      Console.println("")
      Console.println(
        "== summary: " + toString(totalPassed) + " passed, " + toString(totalFailed) + " failed" +
          notRunSummary(totalNotRun) +
          " (stopped early)"
      )
      return 1
    }
    ti += 1
  }

  Console.println("")
  Console.println(
    "== summary: " + toString(totalPassed) + " passed, " + toString(totalFailed) + " failed" +
      notRunSummary(totalNotRun)
  )
  val suiteRc = if totalFailed > 0 or fallbackFailed { 1 } else { 0 }
  if coverage {
    return finishCoverageRun(covSession, covDumps, Path.join(mfDir, ".lyric-test"), minCoverage, suiteRc)
  }
  suiteRc
}
