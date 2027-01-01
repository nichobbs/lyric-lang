package Lyric.Cli

import Std.Core
import Std.Collections
import Std.Console as Console
import Std.File as File
import Std.String as Str
import Std.Path as Path
import Std.Process as Process
import Std.Environment as Environment
import Std.Errors
import Std.Parse
import Std.Hash as Hash
import Lyric.Manifest as Mf
import Lyric.BuildDefines as BD
import Lyric.Lexer
import Lyric.Workspace as Ws
import Lyric.LlvmBridge as LlvmBridge
import Lyric.Discovery as Disc
import Lyric.TestSynth as TestSynth
import Lyric.Release as Release
import Lyric.PackageMerge as PM
import Lyric.Generator as Generator
import Lyric.Emitter as Emitter
import Lyric.AppHost as AppHost
import Std.Sort as Sort
import Std.Time as Time
import Std.Format as Format
import Std.Char as Ch

// Helper to extract build kind from manifest if available, defaulting to "lib".
func readBuildKindFromManifest(manifestOpt: in Option[String]): String {
  match manifestOpt {
    case None -> "lib"
    case Some(mfPath) -> {
      match File.readText(mfPath) {
        case Err(_) -> "lib"
        case Ok(mfText) -> {
          match Mf.parseManifest(mfText, mfPath) {
            case Err(_) -> "lib"
            case Ok(mf) -> getBuildKind(mf)
          }
        }
      }
    }
  }
}

// The `[build] shape` / `[build] profile` axes from a manifest (docs/63 §4.2),
// defaulting to `portable` / `debug`.  Both swallow read and parse failures and
// fall back to the default: a genuinely malformed manifest is reported by the
// build path that parses it for real, and reporting it twice from here would
// double up the diagnostic (the `readBuildKindFromManifest` precedent).
// The `[build]` section of a manifest, or None when the path is absent, the
// file is unreadable, the TOML is malformed, or no `[build]` table is present.
func readBuildSection(manifestOpt: in Option[String]): Option[Mf.BuildSection] {
  val absent: Option[Mf.BuildSection] = None
  val mfPath = match manifestOpt { case None -> return absent; case Some(p) -> p }
  val mfText = match File.readText(mfPath) { case Err(_) -> return absent; case Ok(t) -> t }
  match Mf.parseManifest(mfText, mfPath) {
    case Err(_) -> absent
    case Ok(mf) -> mf.build
  }
}

func readBuildShapeFromManifest(manifestOpt: in Option[String]): BuildShape {
  readBuildShapeFromSection(readBuildSection(manifestOpt))
}

func readBuildProfileFromManifest(manifestOpt: in Option[String]): BuildProfile {
  readBuildProfileFromSection(readBuildSection(manifestOpt))
}

func readContractsEnabledFromManifest(manifestOpt: in Option[String], sourcePath: in String): Bool {
  val absent = true
  val mfPath = match manifestOpt {
    case Some(p) -> p
    case None -> match discoverManifestForSourceFile(sourcePath) {
      case None -> return absent
      case Some(discovered) -> discovered
    }
  }
  val mfText = match File.readText(mfPath) { case Err(_) -> return absent; case Ok(t) -> t }
  match Mf.parseManifest(mfText, mfPath) {
    case Err(_) -> absent
    case Ok(mf) -> match mf.contracts { case Some(cs) -> cs.enabled; case None -> true }
  }
}

// Manifest-value variants of the two helpers above: same default-on-absence
// behavior, but read the `[build]` section straight out of an already-parsed
// manifest instead of re-reading/re-parsing the file. Lets a caller who
// already parsed `lyric.toml` once (`cmdBuild`'s project-mode branch, #6193)
// avoid a redundant re-parse per axis.
func readBuildShapeFromSection(section: in Option[Mf.BuildSection]): BuildShape {
  match section {
    case None -> SPortable
    case Some(s) -> match parseShapeName(s.shape) { case Some(sh) -> sh; case None -> SPortable }
  }
}

func readBuildProfileFromSection(section: in Option[Mf.BuildSection]): BuildProfile {
  match section {
    case None -> ProfDebug
    case Some(s) -> match parseProfileName(s.profile) { case Some(p) -> p; case None -> ProfDebug }
  }
}

// Extract contractsEnabled from a parsed manifest's [contracts] section, or fall back
// to the provided default value (docs/63 Q-BP-009, #7649).
func getContractsEnabled(contractsSection: in Option[Mf.ContractsSection], defaultValue: in Bool): Bool {
  match contractsSection {
    case Some(cs) -> cs.enabled
    case None -> defaultValue
  }
}

// The resolved build axes for one `lyric build` invocation (docs/63 §3).
pub record ResolvedAxes {
  shape: BuildShape
  profile: BuildProfile
}

// Resolve the shape axis with CLI-over-manifest-DECLARED-over-target-default
// precedence (#6268): a manifest's `[build] shape` is only defaulted OVER —
// rather than treated as an explicit user choice worth validating — when it
// was never declared at all. `BuildSection.shape` alone can't tell "the
// manifest said portable" from "the manifest said nothing" (`resolveBuildShape`
// in manifest.l parses both to the same `"portable"` string), which is exactly
// why `BuildSection.shapeDeclared` exists. The target's bare default
// (`aot` for native, since a native build is AOT by construction — docs/63
// §5.1 — `portable` otherwise) applies ONLY when neither the CLI nor the
// manifest declared a shape; a declared non-`aot` shape on `--target native`
// (from either surface) survives to `resolveAxesChecked`'s `shapeTargetError`
// check below, which raises `F0043` instead of silently upgrading it.
func resolveShapeAxis(
  cliShape: in Option[BuildShape],
  section: in Option[Mf.BuildSection],
  target: in Emitter.CompileTarget,
): BuildShape {
  match cliShape {
    case Some(s) -> return s
    case None -> ()
  }
  match section {
    case Some(sec) -> {
      if sec.shapeDeclared {
        return match parseShapeName(sec.shape) { case Some(sh) -> sh; case None -> SPortable }
      }
    }
    case None -> ()
  }
  match target {
    case Emitter.Native -> SAot
    case _ -> SPortable
  }
}

// Resolve the shape and profile axes with CLI-over-manifest-over-default
// precedence (docs/63 §4.2 — the same precedence rule docs/60 uses for defines,
// so the toolchain has one rule and not two), then run the compatibility checks
// that depend on the resolved value: `F0043` (shape invalid for the target).
//
// `cliShape`/`cliProfile` are `None` when the user named neither on the command
// line, which is what lets a manifest value win over the default without the
// default silently overriding the manifest. Callers pass the RAW `cliShape`
// here (never pre-defaulted via a target check) — `resolveShapeAxis` above is
// the only place the target-aware default is applied, and it applies after
// consulting the manifest's `shapeDeclared` bit, not before (#6268).
pub func resolveBuildAxes(
  cliShape: in Option[BuildShape],
  cliProfile: in Option[BuildProfile],
  manifestOpt: in Option[String],
  target: in Emitter.CompileTarget,
): Result[ResolvedAxes, String] {
  val section = readBuildSection(manifestOpt)
  val shape = resolveShapeAxis(cliShape, section, target)
  val profile = match cliProfile { case Some(p) -> p; case None -> readBuildProfileFromSection(section) }
  resolveAxesChecked(shape, profile, target)
}

// Manifest-value variant of `resolveBuildAxes`: same precedence and
// compatibility checks, but reads the `[build]` section straight out of an
// already-parsed manifest instead of re-reading/re-parsing `mfPath` — lets
// `cmdBuild`'s project-mode branch parse `lyric.toml` once and thread that
// single parse through the shape/profile axis resolution too (#6193).
pub func resolveBuildAxesFromManifest(
  cliShape: in Option[BuildShape],
  cliProfile: in Option[BuildProfile],
  manifest: in Option[Mf.Manifest],
  target: in Emitter.CompileTarget,
): Result[ResolvedAxes, String] {
  // Explicitly typed `absent` (rather than a bare `None` arm) sidesteps a
  // match fall-through type-inference quirk (W0004/#1663): an untyped
  // `None` arm can infer its `Option[T]` from the scrutinee (`Option[Manifest]`)
  // instead of the sibling arm's actual type (`Option[BuildSection]`).
  val absent: Option[Mf.BuildSection] = None
  val section = match manifest { case None -> absent; case Some(m) -> m.build }
  val shape = resolveShapeAxis(cliShape, section, target)
  val profile = match cliProfile { case Some(p) -> p; case None -> readBuildProfileFromSection(section) }
  resolveAxesChecked(shape, profile, target)
}

// Shared compatibility-check tail of `resolveBuildAxes`/`resolveBuildAxesFromManifest`.
func resolveAxesChecked(
  shape: in BuildShape, profile: in BuildProfile, target: in Emitter.CompileTarget
): Result[ResolvedAxes, String] {
  match shapeTargetError(shape, target) {
    case Some(msg) -> return Err(error = msg)
    case None -> ()
  }
  Ok(value = ResolvedAxes(shape = shape, profile = profile))
}

// The `--rid` "has no effect" warning, worded for the actual target.
//
// On `--target native` the remedy the managed message suggests is unsatisfiable:
// native's shape is always `aot` (portable/standalone are `F0043` there) and
// `--rid` still does nothing, because native cross-compiles via `--triple`.
// Pointing at `--shape aot` would send the user in a circle.
pub func ridNoEffectWarning(target: in Emitter.CompileTarget): String {
  match target {
    case Emitter.Native -> "build: warning: --rid has no effect on --target native; use --triple to select the target platform"
    case _ -> "build: warning: --rid has no effect without --shape aot or --shape standalone"
  }
}

// The one-version migration note for `--release` without an explicit shape
// (docs/63 §6 mitigation 2). Before band B0 a bare `--release` also produced a
// self-contained Native AOT binary; now it selects the optimization profile
// only. It is a heads-up that the artifact shape changed, not a deprecation
// warning on a legacy path. Printed before the build runs, so it also appears
// ahead of a compile failure — the shape decision is already made by then, and
// deferring it until after a successful build would mean losing it exactly when
// the user is iterating on errors.
pub func releaseProfileOnlyNote(): String {
  "build: note: --release now selects the optimization profile only; it no longer implies a " +
    "self-contained native binary. Pass --aot (or --shape aot) for that. See docs/63 §6."
}

// True iff a bare `--release` on this invocation changed artifact shape relative
// to the pre-B0 behaviour — the user asked for `--release`, named no shape on
// the CLI, and the resolved shape is not `aot`. Pure so the note's trigger
// condition is unit-testable (docs/63 §6).
pub func shouldPrintReleaseNote(sawReleaseFlag: in Bool, cliShapeNamed: in Bool, resolved: in BuildShape): Bool {
  if (not sawReleaseFlag) or cliShapeNamed {
    return false
  }
  match resolved {
    case SAot -> false
    case _ -> true
  }
}

// Resolve the `[native]` config for a `--target native` build (N6.4):
// honour an explicit `--manifest`, else discover the nearest lyric.toml.
// An **explicitly supplied** `--manifest` that cannot be read or parsed
// (e.g. a malformed `[native]` table, or an out-of-range `opt_level`) is
// surfaced as `Err(message)` so the build fails loudly — the user pointed
// at that file on purpose (#4863).  A **discovered** manifest degrades to
// `Ok(None)` on any read/parse failure so a native single-file build is
// never blocked by an unrelated malformed lyric.toml found up the tree.
// `Ok(None)` also covers "no manifest found" and "no `[native]` table".
/// The `[native.libs]` the manifest at `manifestPath` (or the discovered one)
/// declares, each relative to that manifest's directory.
func nativeLibDeclsForManifestPath(manifestPath: in Option[String]): List[NativeLibDecl] {
  val none: List[NativeLibDecl] = newList()
  var path = ""
  match manifestPath {
    case Some(p) -> {
      path = p
    }
    case None -> match discoverManifest(None) { case Some(p) -> { path = p }; case None -> () }
  }
  if path.length == 0 {
    return none
  }
  match File.readText(path) {
    case Err(_) -> none
    case Ok(text) -> match Mf.parseManifest(text, path) {
      case Err(_) -> none
      case Ok(m) -> nativeLibDeclsOf(m, Path.dirname(path))
    }
  }
}

func resolveNativeConfig(manifestPath: in Option[String]): Result[Option[Mf.NativeConfig], String] {
  // Explicitly typed so the emitter cannot mistype a bare `None` arm as
  // `Option<String>` (the self-hosted lowerMatchExprMsil fall-through bug,
  // #1663 / #3943, which an earlier draft of this function tripped through
  // ilverify): every "no config" leaf returns this pinned value.
  val noneCfg: Option[Mf.NativeConfig] = None
  match manifestPath {
    case Some(p) -> match File.readText(p) {
      case Err(e) -> Err(error = "build: cannot read manifest " + p + ": " + IOError.message(e))
      case Ok(mfText) -> match Mf.parseManifest(mfText, p) {
        case Err(me) -> Err(error = "build: " + Mf.ManifestError.message(me))
        case Ok(m) -> Ok(value = m.native)
      }
    }
    case None -> match discoverManifest(None) {
      case None -> Ok(value = noneCfg)
      case Some(mf) -> match File.readText(mf) {
        case Err(_) -> Ok(value = noneCfg)
        case Ok(mfText) -> match Mf.parseManifest(mfText, mf) {
          case Err(_) -> Ok(value = noneCfg)
          case Ok(m) -> Ok(value = m.native)
        }
      }
    }
  }
}

// Default the `--target native` clang `-O` level from the resolved BUILD
// PROFILE (docs/63 §5.2 Q-BP-003, #6263) when neither `--opt` nor the
// manifest's `[native] opt_level` supply one: `release` gets `-O2` (matching
// the pre-existing hardcoded default in `Lyric.LlvmBridge.linkAndEmitNative`),
// `debug` gets `-O0`, matching `docs/01-language-reference.md`'s
// `--opt`/`[native] opt_level` precedence note. Resolved HERE — one level up
// from `buildOneNativeWithFeatures` — rather than by widening that function's
// signature, so its existing ~35 direct self-test call sites (which pass an
// explicit `""` opt and rely on the OLD unconditional `-O2` default deep in
// `linkAndEmitNative`) are completely unaffected; only a real
// `cmdBuild`/`cmdRun` CLI invocation, which alone has a resolved
// `BuildProfile` in scope, goes through this. A non-Native target, or a
// non-empty `cliOpt`, is returned unchanged — this function's only job is
// filling in the "nobody said anything" case for native. `pub` so
// `cli_build_self_test.l` can pin the precedence/defaulting behavior
// directly (#6263).
pub func resolveNativeOptDefault(
  cliOpt: in String,
  manifestPath: in Option[String],
  target: in Emitter.CompileTarget,
  profile: in BuildProfile,
): String {
  if cliOpt != "" {
    return cliOpt
  }
  match target {
    case Emitter.Native -> ()
    case _ -> return cliOpt
  }
  match resolveNativeConfig(manifestPath) {
    case Ok(ncOpt) -> match ncOpt { case Some(nc) -> { if nc.optLevel != "" { return nc.optLevel } }; case None -> () }
    case Err(_) -> ()  // a malformed manifest is reported for real by the actual build call below
  }
  match profile {
    case ProfRelease -> "2"
    case ProfDebug -> "0"
  }
}

// Rejects the two unambiguous foot-guns from `--package-version` (#4426): an
// empty value (which would embed a blank <Version> and fail cryptically
// inside a package interface / `dotnet pack`) and a leading 'v'/'V' prefix (a
// common git-tag artifact — NuGet SemVer2 does not accept a "v" prefix).
// Full SemVer2 grammar validation is intentionally left to `dotnet pack`
// itself: NuGet accepts a wider version syntax (up to 4 numeric components)
// than strict SemVer, so re-implementing that grammar here risks rejecting
// versions NuGet would happily accept.
pub func validatePackageVersionArg(v: in String): Option[String] {
  if Str.isEmpty(Str.trim(v)) {
    return Some(value = "--package-version requires a non-empty value")
  }
  if v.length > 1 and (Str.startsWith(v, "v") or Str.startsWith(v, "V")) and Ch.isAsciiDigit(Str.charAtOrReplacement(v, 1)) {
    return Some(
      value = "--package-version '" + v + "' has a leading '" + Str.substring(v, 0, 1) +
        "' prefix, which NuGet SemVer2 does not accept — use '" +
        Str.substring(v, 1, v.length - 1) +
        "' instead"
    )
  }
  None
}

// Message for the `--release-from-dll` positional-argument warning: source
// files passed alongside `--release-from-dll` are ignored (the DLL is
// already built).  Pulled out of `cmdBuild` so the exact wording is
// unit-testable without invoking the native AOT release path (#4282).
pub func releaseFromDllIgnoredArgsWarning(positional: in List[String]): String {
  "build: warning: source-file arguments are ignored alongside --release-from-dll: " + Str.joinList(", ", positional)
}

// Pure accept/reject predicate for `lyric build --define` (#5852 / #6139).
// Returns `Some(message)` when `--define` is not supported, or `None` when it is
// allowed. All three backends consume defines (dotnet/jvm #5852, native #5977),
// so `targetConsumable` is `true` for every current target (the parameter stays
// for a future non-consumable target).  The packaging shapes (`aot`,
// `standalone`) compile their staging artifact through the ordinary build path
// and thread defines into it, so the shape no longer matters here (#6262).
//
// Still rejected up front, because they would drop the defines silently:
//   - a non-consumable target (none today), and
//   - `--watch` (the rebuild action carries no defines).
pub func defineBuildGateError(hasDefines: in Bool, targetConsumable: in Bool, watch: in Bool): Option[String] {
  if not hasDefines {
    return None
  }
  if (not targetConsumable) or watch {
    return Some(
      value = "build: --define is supported on single-file and project (--manifest / lyric.toml) --target dotnet/jvm/native builds; it is not supported with --watch"
    )
  }
  None
}

// Filter a `--extra-refs-dir` directory listing down to the extra references
// for `--release-from-dll`: only files with extension `ext` (`.dll` on the
// .NET target, `.jar` on the JVM target), excluding the primary artifact
// itself (`artifactBase`, the release target's own basename) and
// `Lyric.Stdlib.dll` (colocated independently by the .NET release pipeline
// via `locateStdlib`, so including it here would duplicate it; on the JVM
// target the stdlib closure is compiled into the bundled JAR and no such file
// exists, making the exclusion inert rather than wrong).  Sorted for
// deterministic ordering.  Pulled out of `cmdBuild` so the filtering logic
// is unit-testable without invoking the (heavy, toolchain-dependent) native
// release path (#4282).
pub func filterExtraRefs(files: in List[String], artifactBase: in String, ext: in String): List[String] {
  val result: List[String] = newList()
  val sorted = Sort.sortStrings(files.toArray())
  for f in sorted {
    val fBase = Path.basename(f)
    if Str.endsWith(f, ext) and fBase != artifactBase and fBase != "Lyric.Stdlib.dll" {
      result.add(f)
    }
  }
  result
}

// The parsed manifest driving a single-file build's dependency resolution,
// alongside the raw path/text `resolveManifestFeatures` also needs (feature
// resolution scans the raw TOML text directly rather than the parsed
// `Manifest` — see `Mf.readFeatureDefaultsFromToml`).
record LoadedManifest {
  manifest: Mf.Manifest
  mfPath: String
  mfText: String
}

// The result of `emitSingleFileOrProject`: the emit outcome plus whatever
// restored-dependency / third-party-NuGet DLL paths it resolved (empty when
// no manifest contributed anything).  `buildOneNative` needs these back so
// its existing stdlib-colocation step can ALSO colocate the newly-resolved
// dependency DLLs beside a runnable program's output — otherwise a program
// that now compiles against a workspace/path dependency would fail at
// `dotnet exec` time with a missing-assembly error (D123).
record NonNativeEmitOutcome {
  emitResult: Emitter.EmitResult
  restoredDlls: List[String]
  nugetThirdPartyPaths: List[String]
  nativeAssetPaths: List[String]
}

// Discover the nearest lyric.toml for a SINGLE-FILE build by walking up from
// the source file's OWN directory — deliberately NOT
// `Environment.currentDirectory()` (the convention `discoverManifest` / the
// project-mode commands use).  `lyric build sub/dir/foo.l` must find a
// lyric.toml relative to `foo.l`'s own location, matching what a project
// rooted at `sub/dir/` would see, regardless of where the invoking shell's
// cwd happens to be.  `sourcePath` is absolutized first: a bare relative
// filename like "foo.l" has `Path.dirname` == "." and walking up from "."
// alone can never leave the cwd, so resolving against
// `Environment.currentDirectory()` first is required for the walk to reach
// any parent directory at all (D123), and its `.` and `..` segments are
// resolved, so `../x/foo.l` walks up from `x/`, not from the cwd
// (`Disc.singleFileManifestDetailed`, the one walk every single-file
// command shares, D182).
func discoverManifestForSourceFile(sourcePath: in String): Option[String] {
  Disc.singleFileManifest(sourcePath)
}

// Load + parse the manifest that should drive a single-file build's
// dependency resolution.  Mirrors `resolveNativeConfig`'s explicit-vs-
// discovered asymmetry (#4863): an EXPLICIT `--manifest` that fails to read
// or parse is a loud `Err` (the user pointed at this file on purpose); a
// manifest found by walking up from the source file's own directory
// degrades silently to `Ok(None)` on any read/parse failure (or when none is
// found at all), so an unrelated malformed lyric.toml elsewhere in the tree
// never blocks an otherwise-independent single-file build.
func loadManifestForSingleFileBuild(
  sourcePath: in String, explicitManifest: in Option[String]
): Result[Option[LoadedManifest], String] {
  val noneLm: Option[LoadedManifest] = None
  match explicitManifest {
    case Some(p) -> match File.readText(p) {
      case Err(e) -> Err(error = "build: cannot read manifest " + p + ": " + IOError.message(e))
      case Ok(mfText) -> match Mf.parseManifest(mfText, p) {
        case Err(me) -> Err(error = "build: " + Mf.ManifestError.message(me))
        case Ok(m) -> Ok(
          value = Some(
            value = LoadedManifest(
              manifest = m,
              mfPath = p,
              mfText = mfText
            )
          )
        )
      }
    }
    case None -> match discoverManifestForSourceFile(sourcePath) {
      case None -> Ok(value = noneLm)
      case Some(mf) -> match File.readText(mf) {
        case Err(_) -> Ok(value = noneLm)
        case Ok(mfText) -> match Mf.parseManifest(mfText, mf) {
          case Err(_) -> Ok(value = noneLm)
          case Ok(m) -> Ok(
            value = Some(
              value = LoadedManifest(
                manifest = m,
                mfPath = mf,
                mfText = mfText
              )
            )
          )
        }
      }
    }
  }
}

// The dotted package names `source` imports, in first-appearance order, from
// its header's import declarations (`Lyric.PackageMerge.scanHeader`: comments
// and annotations skipped), dropping any selector group and `as Alias`, and
// skipping `import extern` and `pub use` (not package references to build).
func importedPackageNames(source: in String): List[String] {
  val names: List[String] = newList()
  for decl in PM.scanHeader(source).imports {
    if Str.startsWith(decl, "import ") {
      var rest = Str.trim(Str.substring(decl, 7, Str.length(decl) - 7))
      match Str.indexOf(rest, " ") {
        case Some(si) -> {
          rest = Str.substring(rest, 0, si)
        }
        case None -> ()
      }
      match Str.indexOf(rest, ".{") {
        case Some(gi) -> {
          rest = Str.substring(rest, 0, gi)
        }
        case None -> ()
      }
      if rest.length > 0 and rest != "extern" and not stringListContains(names, rest) {
        names.add(rest)
      }
    }
  }
  names
}

// The manifest's own [project.packages] entries reachable from `source`'s
// transitive import closure, read + generator-preprocessed via
// `readProjectPackageSources`.  A single-file build near a manifest could
// previously never compile a file that imports one of the manifest's own
// packages (`lyric build tests/x.l` inside a library tree): the synthetic
// one-package request carried only dependencies, so `import Web` either
// failed to resolve or fell through to an unrelated same-named function
// (#5571).  Including exactly the imported packages (not the whole
// [project.packages] table) keeps the D123 "only when earning its keep"
// gate intact for loose scripts that merely sit near a manifest.
// Returns None after printing errors when a package's sources cannot be
// read.
// `Std.*` / `Lyric.*` manifest entries must never be swept in as own
// packages: those heads resolve through the stdlib / compiler restored
// bundles, and compiling them into the user assembly double-books their
// types against the bundle registration (a file built near
// lyric-stdlib/lyric.toml lost `Std.Core.Option_Some` resolution this way).
func isReservedHeadPackage(name: in String): Bool {
  name == "Std" or name == "Lyric" or Str.startsWith(name, "Std.") or Str.startsWith(name, "Lyric.")
}

func collectImportedOwnPackages(
  proj: in Mf.ProjectSection,
  mfDir: in String,
  mfPath: in String,
  source: in String,
  ownPkgName: in String,
  extraSources: in List[String],
  forJvm: in Bool,
): Option[List[Emitter.ProjectPackage]] {
  val needed = importedPackageNames(source)
  // The other files of the package the source is merged into (`mergeOwnPackage`
  // of `emitSingleFileOrProject`) import packages of their own.
  for extra in extraSources {
    for n in importedPackageNames(extra) {
      if not stringListContains(needed, n) {
        needed.add(n)
      }
    }
  }
  // Never include a manifest entry carrying the source's own package name:
  // building one of the project's own package files directly (`lyric build
  // src/web.l`) can pull the file's own package back into `needed` through
  // a sibling's import cycle, and bundling two declarations of the same
  // package is a compile error.
  val included: List[String] = newList()
  included.add(ownPkgName)
  val result: List[Emitter.ProjectPackage] = newList()
  var hadFatal = false
  // The sibling packages' own @generate directives run like a project
  // build's.
  val (genMf, gens) = generatorContext(Some(value = mfPath))
  var changed = true
  while changed and not hadFatal {
    changed = false
    var pi = 0
    while pi < proj.packages.count {
      val pkgEntry = proj.packages[pi]
      if stringListContains(needed, pkgEntry.name) and not stringListContains(included, pkgEntry.name) and not isReservedHeadPackage(pkgEntry.name) {
        match readProjectPackageSources(pkgEntry, proj, mfDir, mfPath, genMf, gens, forJvm) {
          case Some(pkgRead) -> {
            val pkgSources = pkgRead.sources
            included.add(pkgEntry.name)
            changed = true
            if pkgSources.count > 0 {
              result.add(
                Emitter.ProjectPackage(name = pkgEntry.name, sources = pkgSources, paths = pkgRead.paths, nameFromManifest = true)
              )
              var si = 0
              while si < pkgSources.count {
                val innerNames = importedPackageNames(pkgSources[si])
                var ni = 0
                while ni < innerNames.count {
                  if not stringListContains(needed, innerNames[ni]) {
                    needed.add(innerNames[ni])
                  }
                  ni += 1
                }
                si += 1
              }
            }
          }
          case None -> {
            hadFatal = true
          }
        }
      }
      pi += 1
    }
  }
  if hadFatal {
    val noPkgs: Option[List[Emitter.ProjectPackage]] = None
    return noPkgs
  }
  Some(value = result)
}

func noContributionOutcome(req: in Emitter.EmitRequest): NonNativeEmitOutcome {
  NonNativeEmitOutcome(
    emitResult = Emitter.emit(req),
    restoredDlls = newList(),
    nugetThirdPartyPaths = newList(),
    nativeAssetPaths = newList()
  )
}

func failedEmitOutcome(msg: in String): NonNativeEmitOutcome {
  printErr(msg)
  val noDiags: List[Diagnostic] = newList()
  NonNativeEmitOutcome(
    emitResult = Emitter.EmitResult(outputPath = None, diagnostics = noDiags),
    restoredDlls = newList(),
    nugetThirdPartyPaths = newList(),
    nativeAssetPaths = newList()
  )
}

// Non-native (Dotnet/Jvm) emit path for `buildOneNative`.  When the source
// file sits near a lyric.toml — an explicit `--manifest`, or one discovered
// by walking up from the source file's own directory
// (`discoverManifestForSourceFile`) — that actually declares dependencies,
// NuGet/Maven assets, features, or [project.packages] the source imports,
// synthesizes a project-shaped `EmitProjectRequest` and routes it through
// `Emitter.emitProject`: the same dependency-resolution and bundling
// pipeline `buildProject` uses for a manifest's `[project.packages]`,
// instead of the standalone `Emitter.emit` path, which structurally cannot
// see anything outside `Std.*` (D123).  The manifest's own packages that
// the source (transitively) imports are compiled into the request
// alongside the source's package (`collectImportedOwnPackages`, #5571),
// and the caller's `--features` / `--no-default-features` /
// `--all-features` selection is honored exactly as in a project build.
//
// Falls back to the historical `Emitter.emit(req)` path UNCHANGED whenever
// there is nothing for the new pipeline to contribute: no manifest found at
// all, or a manifest found but declaring nothing dependency/feature-relevant
// — so the overwhelmingly common case (a standalone script, a stdlib
// self-test, anything with no nearby lyric.toml) compiles byte-for-byte
// identically to before.  This gate is deliberate, not incidental: routing
// EVERY single-file compile through `emitProject` unconditionally was
// measured (empirically, by diffing output bytes) to change the output even
// with zero dependencies — the project bridge names its resources per
// package (the multi-package convention) rather than as a single-file
// compile does — so the new path is only taken when it is actually earning
// its keep.
//
// A dependency the manifest declares but that has not been built/restored
// yet fails the build loudly (`hadUnbuiltLocalDep`) instead of silently
// compiling without it: single-file mode never triggers an implicit
// restore (a deliberate, conservative default — see the decision log).
func emitSingleFileOrProject(
  req: in Emitter.EmitRequest,
  sourcePath: in String,
  manifestPath: in Option[String],
  cliFeatures: in List[String],
  noDefaultFeatures: in Bool,
  allFeatures: in Bool,
  mergeOwnPackage: in Bool,
): NonNativeEmitOutcome {
  val loaded = match loadManifestForSingleFileBuild(sourcePath, manifestPath) {
    case Err(msg) -> return failedEmitOutcome(msg)
    case Ok(opt) -> opt
  }
  val lm = match loaded {
    case None -> {
      // #6503: no usable manifest above the source — the workspace ROOT is a
      // virtual [workspace]-only manifest `findNearestManifest` deliberately
      // walks past (no [package] section) — but the file can still import
      // WORKSPACE MEMBERS.  Resolve its imports against already-built member
      // DLLs; when nothing matches, fall back to the historical
      // no-contribution path byte-for-byte unchanged.
      return emitSingleFileWithWorkspaceMembers(req, sourcePath)
    }
    case Some(l) -> l
  }
  match targetSupportError(lm.mfPath, lm.manifest, Emitter.compileTargetName(req.target)) {
    case Some(msg) -> return failedEmitOutcome(msg)
    case None -> ()
  }

  // The file's features, chosen as `lyric prove` chooses them for the same
  // file (D182): this manifest's, whether or not its entries list the file.
  val sfBuild = Disc.singleFileSourceBuild(
    sourcePath,
    Some(value = lm.mfPath),
    targetFeatureName(req.target),
    cliFeatures,
    noDefaultFeatures,
    allFeatures
  )
  val activeFeatures = sfBuild.activeFeatures
  val declaredFeatures = sfBuild.declaredFeatures
  val resolvedDeps = resolveManifestDependencies(lm.manifest, lm.mfPath, req.target, cliFeatures, noDefaultFeatures)
  if resolvedDeps.hadWorkspaceError {
    return failedEmitOutcome(
      sourcePath + ": build failed (workspace dependency declared in " + lm.mfPath + " failed to build; see above)"
    )
  }
  if resolvedDeps.hadUnbuiltLocalDep {
    return failedEmitOutcome(
      sourcePath + ": build failed (unresolved dependency declared in " + lm.mfPath + "; see above)"
    )
  }

  val pkgNameRaw = Release.packageNameOf(req.source)
  val pkgName = if pkgNameRaw.length > 0 { pkgNameRaw } else { req.assemblyName }

  val noOwnPkgs: List[Emitter.ProjectPackage] = newList()
  // `lyric test` (`mergeOwnPackage`): a test module that declares the package
  // of a `[project.packages]` entry is merged into it, so its tests reach the
  // package's non-`pub` items (#678, D245).  The entry's other files join the
  // source as one package; the source's own file is not added twice.
  val mergeSrcs: List[String] = newList()
  val mergePaths: List[String] = newList()
  var mergesIntoOwn = false
  match lm.manifest.project {
    case Some(proj) -> if mergeOwnPackage {
      val (mergeGenMf, mergeGens) = generatorContext(Some(value = lm.mfPath))
      val absSource = Disc.normalizePath(sourcePath)
      for entry in proj.packages {
        if entry.name == pkgName and not mergesIntoOwn {
          match readProjectPackageSources(entry, proj, Path.dirname(lm.mfPath), lm.mfPath, mergeGenMf, mergeGens, isJvmTarget(req.target)) {
            case Some(read) -> {
              mergesIntoOwn = true
              var ri = 0
              while ri < read.sources.count {
                val rp = if ri < read.paths.count { read.paths[ri] } else { "" }
                if rp.length == 0 or Disc.normalizePath(rp) != absSource {
                  mergeSrcs.add(read.sources[ri])
                  mergePaths.add(rp)
                }
                ri += 1
              }
            }
            case None -> return failedEmitOutcome(
              sourcePath + ": build failed (cannot read a [project.packages] source declared in " + lm.mfPath +
                "; see above)"
            )
          }
        }
      }
    }
    case None -> ()
  }
  val ownPkgs = match lm.manifest.project {
    case Some(proj) -> match collectImportedOwnPackages(proj, Path.dirname(lm.mfPath), lm.mfPath, req.source, pkgName, mergeSrcs, isJvmTarget(req.target)) {
      case Some(ps) -> ps
      case None -> return failedEmitOutcome(
        sourcePath + ": build failed (cannot read a [project.packages] source declared in " + lm.mfPath +
          "; see above)"
      )
    }
    case None -> noOwnPkgs
  }

  val hasMavenEntries = match lm.manifest.maven { case Some(m) -> m.entries.count > 0; case None -> false }
  val jvmNeedsMaven = match req.target { case Emitter.Jvm -> hasMavenEntries; case _ -> false }

  val hasContribution = resolvedDeps.restoredDlls.count > 0 or resolvedDeps.nugetThirdPartyPaths.count > 0 or
    resolvedDeps.nativeAssetPaths.count > 0 or
    activeFeatures.count > 0 or
    declaredFeatures.count > 0 or
    resolvedDeps.depTemplateSrcs.count > 0 or
    ownPkgs.count > 0 or
    mergesIntoOwn or
    jvmNeedsMaven

  if not hasContribution {
    // #7650: if the manifest has a [contracts] table, use that value even though
    // we're taking the no-contribution path.
    val contractsEnabled = getContractsEnabled(lm.manifest.contracts, req.contractsEnabled)
    val reqWithContracts = Emitter.EmitRequest(
      source = req.source,
      assemblyName = req.assemblyName,
      outputPath = req.outputPath,
      target = req.target,
      packageVersion = req.packageVersion,
      defines = req.defines,
      path = req.path,
      contractsEnabled = contractsEnabled
    )
    return noContributionOutcome(reqWithContracts)
  }

  // docs/60 (#5852 phase C): this single-file build routed to the project path
  // (a nearby lyric.toml contributes dependencies/features). `req.defines` (the
  // user's `--define`s) is threaded into the project request below, merged
  // beneath the manifest's well-known `version` in the bridges.

  val srcs: List[String] = newList()
  val ownPaths: List[String] = newList()
  if mergesIntoOwn {
    for ms in mergeSrcs {
      srcs.add(ms)
    }
    for mp in mergePaths {
      ownPaths.add(mp)
    }
    srcs.add(TestSynth.withoutTestModuleAnnotation(req.source))
  } else {
    srcs.add(req.source)
  }
  ownPaths.add(sourcePath)
  val pkgs: List[Emitter.ProjectPackage] = newList()
  // The source's own package goes FIRST: the JVM bundled compile takes
  // `packages[0].name` as the bundle's entry package, and the MSIL entry
  // scan is first-wins (#2885) — same ordering convention as `cmdTest`'s
  // test-package-first layout.
  pkgs.add(Emitter.ProjectPackage(name = pkgName, sources = srcs, paths = ownPaths))
  var opi = 0
  while opi < ownPkgs.count {
    pkgs.add(ownPkgs[opi])
    opi += 1
  }

  // Jvm parity with `buildProjectFromManifest`: a workspace/path dependency's
  // own packages must ride the same bundled compile as `pkgs` — Jvm gets
  // nothing from `resolvedDeps.restoredDllPaths`, which
  // `resolveManifestDependencies` never populates for Jvm (#6136, #6697) —
  // see that function's comment for the full rationale.
  match req.target {
    case Emitter.Jvm -> {
      var jdpi = 0
      while jdpi < resolvedDeps.depTemplateSrcs.count {
        pkgs.add(resolvedDeps.depTemplateSrcs[jdpi])
        jdpi += 1
      }
    }
    case _ -> ()
  }

  val contractsEnabled = getContractsEnabled(lm.manifest.contracts, req.contractsEnabled)
  val projReq = Emitter.EmitProjectRequest(
    packages = pkgs,
    assemblyName = req.assemblyName,
    outputPath = req.outputPath,
    target = req.target,
    restoredDllPaths = resolvedDeps.restoredDlls,
    activeFeatures = activeFeatures,
    declaredFeatures = declaredFeatures,
    packageVersion = req.packageVersion,
    depTemplateSrcs = resolvedDeps.depTemplateSrcs,
    nugetAssemblyPaths = resolvedDeps.nugetThirdPartyPaths,
    defines = req.defines,
    packageFeatures = Emitter.noPackageFeatures(),
    contractsEnabled = contractsEnabled
  )

  var mavenSaved: Option[String] = None
  match req.target {
    case Emitter.Jvm -> {
      val injection = injectMavenClasspathForJvm(Path.dirname(lm.mfPath), lm.manifest)
      mavenSaved = injection.savedFfiJars
    }
    case _ -> ()
  }

  val emitResult = Emitter.emitProject(projReq)
  restoreMavenClasspath(mavenSaved)

  NonNativeEmitOutcome(
    emitResult = emitResult,
    restoredDlls = resolvedDeps.restoredDlls,
    nugetThirdPartyPaths = resolvedDeps.nugetThirdPartyPaths,
    nativeAssetPaths = resolvedDeps.nativeAssetPaths
  )
}

// #6503: the manifestless single-file leg of `emitSingleFileOrProject` —
// resolve the source's imports against the enclosing workspace's members
// (already-built DLLs only, see `resolveWorkspaceImportDeps`) and, when any
// match, synthesize the same project-shaped request the manifest leg builds:
// restored member DLLs on MSIL, bundled member sources on JVM (#6136
// parity).  No manifest means no features / own-packages / NuGet / Maven
// contribution — those axes stay empty.
func emitSingleFileWithWorkspaceMembers(req: in Emitter.EmitRequest, sourcePath: in String): NonNativeEmitOutcome {
  // The same normalized walk as the file's manifest lookup (D182).
  val absSource = Disc.normalizePath(sourcePath)
  val noSeen: List[String] = newList()
  val wsDeps = resolveWorkspaceImportDeps(req.source, Path.dirname(absSource), noSeen, req.target)
  if wsDeps.hadUnbuiltMember {
    return failedEmitOutcome(sourcePath + ": build failed (an import names an unbuilt workspace member; see above)")
  }
  // On Jvm a matched member never contributes to `restoredDlls` (#6771) —
  // its SOURCE in `depTemplateSrcs` is what the JVM bundle needs, so check
  // both rather than just `restoredDlls`, or a JVM single-file build with a
  // workspace-member import would fall through to `noContributionOutcome`
  // and compile the import as an unresolved-call fallback (#6503).
  if wsDeps.restoredDlls.count == 0 and wsDeps.depTemplateSrcs.count == 0 {
    return noContributionOutcome(req)
  }
  val pkgNameRaw = Release.packageNameOf(req.source)
  val pkgName = if pkgNameRaw.length > 0 { pkgNameRaw } else { req.assemblyName }
  val srcs: List[String] = newList()
  srcs.add(req.source)
  val ownPaths: List[String] = newList()
  ownPaths.add(sourcePath)
  val pkgs: List[Emitter.ProjectPackage] = newList()
  pkgs.add(Emitter.ProjectPackage(name = pkgName, sources = srcs, paths = ownPaths))
  // JVM parity with the manifest leg: member packages ride the bundled
  // compile — the JVM leg below deliberately never forwards `wsDeps.restoredDlls`
  // into `EmitProjectRequest.restoredDllPaths` (#6136, #6697).
  match req.target {
    case Emitter.Jvm -> {
      var wj = 0
      while wj < wsDeps.depTemplateSrcs.count {
        pkgs.add(wsDeps.depTemplateSrcs[wj])
        wj += 1
      }
    }
    case _ -> ()
  }
  val noFeatures: List[String] = newList()
  val noNuget: List[String] = newList()
  val noRestoredDlls: List[String] = newList()
  // #6697: a matched member's `bin/<name>.dll` is always an MSIL PE (never
  // a JVM-compatible JAR); on `--target jvm` the member's SOURCE already
  // rides the bundle via `pkgs` above, so feeding its `.dll` path into
  // `restoredDllPaths` here would hit the same JAR-parse hard-fail in
  // `emitProjectJvmInProcess` that the manifest leg's fix
  // (`resolveManifestDependencies`) addresses.
  val projReq = Emitter.EmitProjectRequest(
    packages = pkgs,
    assemblyName = req.assemblyName,
    outputPath = req.outputPath,
    target = req.target,
    restoredDllPaths = match req.target {
      case Emitter.Jvm -> noRestoredDlls
      case _ -> wsDeps.restoredDlls
    },
    activeFeatures = noFeatures,
    declaredFeatures = noFeatures,
    packageVersion = req.packageVersion,
    depTemplateSrcs = wsDeps.depTemplateSrcs,
    nugetAssemblyPaths = noNuget,
    defines = req.defines,
    packageFeatures = wsDeps.depPackageFeatures,
    contractsEnabled = req.contractsEnabled
  )
  val emitResult = Emitter.emitProject(projReq)
  NonNativeEmitOutcome(
    emitResult = emitResult,
    restoredDlls = wsDeps.restoredDlls,
    nugetThirdPartyPaths = newList(),
    nativeAssetPaths = newList()
  )
}

// Compile `sourcePath` to a DLL at `outPath`.
// Returns the exit code: 0 on success, 1 on error.
// `manifestPath` is forwarded to the generator pre-processor so custom
// @generate(Pkg.Name) annotations can resolve their generator DLLs.
// `pub` so `cli_build_self_test.l` can drive the stdlib/restored-dep
// colocation behavior directly against a temp source file (#4127).
pub func buildOne(
  sourcePath: in String,
  outPath: in String,
  target: in Emitter.CompileTarget,
  manifestPath: in Option[String],
): Int {
  buildOneNative(sourcePath, outPath, target, manifestPath, "", "")
}

// `nativeTriple` / `nativeOpt` only apply to `--target native` (the
// `--triple` / `--opt` flags); empty strings mean host triple / -O2.
// Callers with no CLI feature selection of their own (the self-tests) use
// this default-feature entry point; `cmdBuild` and `lyric run` thread the
// user's `--features` / `--no-default-features` / `--all-features` through
// `buildOneNativeWithFeatures` below (#5571, D182).
pub func buildOneNative(
  sourcePath: in String,
  outPath: in String,
  target: in Emitter.CompileTarget,
  manifestPath: in Option[String],
  nativeTriple: in String,
  nativeOpt: in String,
): Int {
  val noCliFeatures: List[String] = newList()
  val noCliDefines: List[String] = newList()
  buildOneNativeWithFeatures(
    sourcePath,
    outPath,
    target,
    manifestPath,
    nativeTriple,
    nativeOpt,
    noCliFeatures,
    false,
    false,
    noCliDefines
  )
}

/// The manifest at `manifestPath`, if any, and the source generators it
/// declares, built and ready to run (`resolveGenerators`, D150).
pub func generatorContext(manifestPath: in Option[String]): (Option[Mf.Manifest], Generator.GeneratorSet) {
  match manifestPath {
    case None -> (None, Generator.emptyGeneratorSet())
    case Some(p) -> match File.readText(p) {
      case Err(_) -> (None, Generator.emptyGeneratorSet())
      case Ok(text) -> match Mf.parseManifest(text, p) {
        case Err(_) -> (None, Generator.emptyGeneratorSet())
        case Ok(m) -> (Some(value = m), resolveGenerators(m, p))
      }
    }
  }
}

/// Runs the custom generators `source` names (docs/40 §4.2) and returns the
/// augmented text, printing each generator warning; None, with every error
/// printed, when one failed.
pub func runSourceGenerators(
  source: in String,
  sourcePath: in String,
  manifest: in Option[Mf.Manifest],
  gens: in Generator.GeneratorSet,
): Option[String] {
  match Generator.preprocess(source, manifest, sourcePath, gens) {
    case Ok(res) -> {
      for w in res.warnings {
        printErr(w)
      }
      Some(value = res.source)
    }
    case Err(errors) -> {
      printErr(errors)
      None
    }
  }
}

pub func buildOneNativeWithFeatures(
  sourcePath: in String,
  outPath: in String,
  target: in Emitter.CompileTarget,
  manifestPath: in Option[String],
  nativeTriple: in String,
  nativeOpt: in String,
  cliFeatures: in List[String],
  noDefaultFeatures: in Bool,
  allFeatures: in Bool,
  cliDefines: in List[String],
): Int {
  match manifestPath {
    case None -> ()
    case Some(mp) -> match File.readText(mp) {
      case Err(_) -> ()
      case Ok(mfText) -> match Mf.parseManifest(mfText, mp) {
        case Err(_) -> ()
        case Ok(m) -> match targetSupportError(mp, m, Emitter.compileTargetName(target)) {
          case Some(msg) -> {
            printErr(msg)
            return 1
          }
          case None -> ()
        }
      }
    }
  }
  buildOneNativeShaped(
    sourcePath,
    outPath,
    target,
    manifestPath,
    nativeTriple,
    nativeOpt,
    cliFeatures,
    noDefaultFeatures,
    allFeatures,
    cliDefines,
    ""
  )
}

/// The component's WIT package version: the manifest's `[wasm] version` when
/// it names one, else the project's `[package]` version ("" for a single file,
/// which the bridge turns into `0.1.0`).
pub func effectiveWasmVersion(packageVersion: in String, manifestVersion: in String): String {
  if manifestVersion.length > 0 {
    manifestVersion
  } else {
    packageVersion
  }
}

/// The shape argument the native bridge parses: the shape name plus the
/// `[wasm]` manifest options (`component;version=1.2.0;world=w;stack=131072`),
/// or "" for an ordinary native build.
pub func shapeSpec(shape: in String, version: in String, world: in String, stack: in Int): String {
  if shape.length == 0 {
    return ""
  }
  var spec = shape
  if version.length > 0 {
    spec = spec + ";version=" + version
  }
  if world.length > 0 {
    spec = spec + ";world=" + world
  }
  if stack > 0 {
    spec = spec + ";stack=" + stack.toString()
  }
  spec
}

// `buildOneNativeWithFeatures` with the native output shape ("" for an
// ordinary binary, "module" for the wasm32 browser/JS-host module).
pub func buildOneNativeShaped(
  sourcePath: in String,
  outPath: in String,
  target: in Emitter.CompileTarget,
  manifestPath: in Option[String],
  nativeTriple: in String,
  nativeOpt: in String,
  cliFeatures: in List[String],
  noDefaultFeatures: in Bool,
  allFeatures: in Bool,
  cliDefines: in List[String],
  wasmShape: in String,
): Int {
  val buildStart = Time.now()
  match singleFileManifestError("build", sourcePath, manifestPath, cliFeatures) {
    case Some(msg) -> {
      printErr(msg)
      return 1
    }
    case None -> ()
  }
  var source = match File.readText(sourcePath) {
    case Ok(text) -> text
    case Err(e) -> {
      printErr("build: " + IOError.message(e))
      return 1
    }
  }

  // Custom @generate(X.Y) generators run before the source is parsed; the
  // built-in ones (@generate(Json)) are `Lyric.Derives`'s.
  val (genMf, gens) = generatorContext(manifestPath)
  source = match runSourceGenerators(source, sourcePath, genMf, gens) {
    case Some(augmented) -> augmented
    case None -> return 1
  }

  val outDir = Path.dirname(outPath)
  match File.createDir(outDir) {
    case Ok(_) -> ()
    case Err(e) -> printErr("build: cannot create output dir: " + IOError.message(e))
  }

  val outBase = Path.basename(outPath)
  val asmName = stemOf(outBase, 4)  // strip ".dll"
  val contractsEnabled = readContractsEnabledFromManifest(manifestPath, sourcePath)
  val req = Emitter.EmitRequest(
    source = source,
    assemblyName = asmName,
    outputPath = outPath,
    target = target,
    packageVersion = "",
    defines = cliDefines,
    path = sourcePath,
    contractsEnabled = contractsEnabled
  )

  // var-mutation shape (stage-0 value-position-match lowering gap,
  // #4631; see cli_run.l's runTarget note).
  var isNativeTarget = false
  match target {
    case Emitter.Native -> {
      isNativeTarget = true
    }
    case _ -> ()
  }
  // Merge [native] manifest defaults with the CLI knobs (N6.4): the
  // --triple/--opt flags (non-empty) override the manifest triple/opt_level;
  // extra_libs is manifest-only and applied unconditionally.
  var effTriple = nativeTriple
  var effOpt = nativeOpt
  val effLibs: List[String] = newList()
  var nativeLibPlan = emptyNativeLinkPlan()
  var nativeApp: Option[Mf.NativeApp] = None
  var manifestLto = false
  var wasmVersion = ""
  var wasmWorld = ""
  var wasmStack = 0
  if isNativeTarget {
    val ncResult = resolveNativeConfig(manifestPath)
    match ncResult {
      case Err(msg) -> {
        printErr(msg)
        return 1
      }
      case Ok(ncOpt) -> match ncOpt {
        case Some(nc) -> {
          if effTriple == "" {
            effTriple = nc.triple
          }
          if effOpt == "" {
            effOpt = nc.optLevel
          }
          for lib in nc.extraLibs {
            effLibs.add(lib)
          }
          wasmVersion = effectiveWasmVersion("", nc.wasmVersion)
          wasmWorld = nc.wasmWorld
          wasmStack = nc.wasmStack
          nativeApp = macAppFor(Some(value = nc), effTriple)
          manifestLto = nc.lto
        }
        case None -> ()
      }
    }
    val libPlan = resolveNativeLibs(nativeLibDeclsForManifestPath(manifestPath), effTriple)
    if libPlan.errors.count > 0 {
      for e in libPlan.errors {
        printErr("build: " + e)
      }
      return 1
    }
    for a in libPlan.args {
      effLibs.add(a)
    }
    nativeLibPlan = libPlan
  }
  var resolvedRestoredDlls: List[String] = newList()
  var resolvedNugetPaths: List[String] = newList()
  var resolvedNativePaths: List[String] = newList()
  val previousLto = Environment.getVarOrDefault("LYRIC_NATIVE_LTO", "")
  if manifestLto {
    Environment.setVar("LYRIC_NATIVE_LTO", "1")
  }
  val result = if isNativeTarget {
    // A native build compiles the file alone (D123), with the features the
    // other targets select for it (D182).
    val nativeBuild = Disc.singleFileSourceBuild(
      sourcePath,
      manifestPath,
      "native",
      cliFeatures,
      noDefaultFeatures,
      allFeatures
    )
    Emitter.emitNativeWithFeatures(
      req,
      effTriple,
      effOpt,
      effLibs,
      shapeSpec(wasmShape, wasmVersion, wasmWorld, wasmStack),
      nativeBuild.activeFeatures,
      nativeBuild.declaredFeatures
    )
  } else {
    val outcome = emitSingleFileOrProject(
      req,
      sourcePath,
      manifestPath,
      cliFeatures,
      noDefaultFeatures,
      allFeatures,
      false
    )
    resolvedRestoredDlls = outcome.restoredDlls
    resolvedNugetPaths = outcome.nugetThirdPartyPaths
    resolvedNativePaths = outcome.nativeAssetPaths
    outcome.emitResult
  }
  Environment.setVar("LYRIC_NATIVE_LTO", previousLto)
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
    printErr(sourcePath + ": build failed")
    return 1
  }

  // Also check the output path: if the emitter reported no diagnostics but
  // still failed (e.g. the --internal-build subprocess exited non-zero with
  // errors already printed to stderr), outputPath will be None.
  // The file actually written: a Windows native build adds `.exe` (D205).
  var builtPath = outPath
  match result.outputPath {
    case None -> {
      printErr(sourcePath + ": build failed")
      return 1
    }
    case Some(p) -> if isNativeTarget { builtPath = p }
  }

  // A `.runtimeconfig.json` is a .NET-only artifact consumed by `dotnet exec`;
  // a JVM build produces a self-contained runnable JAR, so emitting one there
  // would leave stray .NET tooling cruft next to the JAR.
  match target {
    case Emitter.Dotnet -> {
      writeRuntimeConfig(outPath)
      // A runnable program (declares a zero-arg `main`) needs its managed
      // dependencies beside the output to run standalone — `dotnet exec` (and a
      // native apphost) resolve from the assembly's own directory and there is
      // no probing path back to the toolchain lib dir.  Co-locate the stdlib
      // bundle so `lyric build prog.l` yields a working artifact, mirroring
      // `lyric run`.  Libraries (no `main`) are left untouched: colocation there
      // is unnecessary and must never run for a stdlib self-build (which has no
      // `main` and would otherwise be clobbered by the seed bundle).
      // `emitSingleFileOrProject` (D123) resolves manifest dependencies to
      // DLL paths when a nearby lyric.toml contributes any — colocate those
      // beside the output exactly like `buildProject` does, so a runnable
      // single-file program that now compiles against a workspace/path/NuGet
      // dependency can also actually load it at `dotnet exec` time.  Empty
      // lists (the common no-manifest case) make these calls no-ops.
      if Release.declaresEntryMain(source) {
        copyRuntimeDepsBeside(outPath, findCompiledLibDir())
        copyRestoredDepDlls(outPath, resolvedRestoredDlls)
        copyNugetAssembliesBeside(outPath, resolvedNugetPaths)
        copyNugetNativeAssetsBeside(outPath, resolvedNativePaths)
      }
    }
    case Emitter.Jvm -> ()
    case Emitter.Native -> {
      val bundleErrors = bundleNativeLibs(nativeLibPlan, outPath)
      if bundleErrors.count > 0 {
        for e in bundleErrors {
          printErr("build: " + e)
        }
        return 1
      }
      match nativeApp {
        case Some(app) -> match assembleMacApp(app, nativeLibPlan, builtPath) {
          case Ok(bundlePath) -> Console.println("built " + bundlePath)
          case Err(msg) -> {
            printErr("build: " + msg)
            return 1
          }
        }
        case None -> ()
      }
    }
  }
  val elapsedMs = Time.totalMillis(Time.since(Time.now(), buildStart))
  Console.println("built " + builtPath + " in " + Format.formatFixed(elapsedMs, 0) + "ms")
  0
}

// ─────────────────────────────────────────────────────────────────────────────
// §3. Build command
// ─────────────────────────────────────────────────────────────────────────────
func cmdBuild(argv: in slice[String]): Int {
  var force = false
  var explicitOut: Option[String] = None
  var manifestArg: Option[String] = None
  var target: Emitter.CompileTarget = Emitter.Dotnet
  // `--target native` knobs (D-N-001): LLVM triple + clang -O level.
  var tripleArg = ""
  var optArg = ""

  // D045 build features.  Captured here for spec parity with the F#
  // bootstrap CLI; the self-hosted compiler will consume them once the
  // emitter ships (Phase 5+ stage 7).
  val cliFeatures: List[String] = newList()
  var noDefaultFeatures: Bool = false
  var allFeatures: Bool = false
  // docs/60 build defines: `--define K=V` (repeatable). Precedence-merged
  // with well-known defines inside `buildOneNativeWithFeatures`.
  val cliDefines: List[String] = newList()
  // docs/63 §4.1: the profile axis (`--debug`/`--release`) and the shape axis
  // (`--shape`, plus the `--aot`/`--standalone` sugar). Both are captured as
  // "did the user say it" here and resolved against the manifest below, so
  // CLI-over-manifest precedence is explicit rather than implied by a default.
  var sawDebugFlag: Bool = false
  var sawReleaseFlag: Bool = false
  var shapeArg: String = ""
  var sawAotFlag: Bool = false
  var sawViaTir: Bool = false
  var sawNoViaTir: Bool = false
  var sawLto: Bool = false
  var sawProve: Bool = false
  var sawStandaloneFlag: Bool = false
  var ridArg: Option[String] = None
  var noRestore: Bool = false
  var witOutArg: String = ""
  var jsBindingsFlag: Bool = false
  var watch: Bool = false
  var releaseFromDll: Option[String] = None
  var packageVersionArg: Option[String] = None
  var extraRefsDir: Option[String] = None
  val positional: List[String] = newList()

  var i = 1
  while i < argv.length {
    val arg = argv[i]
    if arg == "--force" {
      force = true
      i += 1
    } else if arg == "-o" {
      if i + 1 < argv.length {
        explicitOut = Some(value = argv[i + 1])
        i += 2
      } else {
        printErr("build: -o requires an argument")
        return 1
      }
    } else if arg == "--manifest" {
      if i + 1 < argv.length {
        manifestArg = Some(value = argv[i + 1])
        i += 2
      } else {
        printErr("build: --manifest requires an argument")
        return 1
      }
    } else if arg == "--features" {
      if i + 1 < argv.length {
        val raw = argv[i + 1]
        // Comma-separated, whitespace-trimmed; empty entries dropped.
        val pieces = Str.split(raw, ",")
        for piece in pieces {
          val trimmed = Str.trim(piece)
          if Str.length(trimmed) > 0 {
            cliFeatures.add(trimmed)
          }
        }
        i += 2
      } else {
        printErr("build: --features requires a comma-separated list")
        return 1
      }
    } else if arg == "--no-default-features" {
      noDefaultFeatures = true
      i += 1
    } else if arg == "--all-features" {
      allFeatures = true
      i += 1
    } else if arg == "--release" {
      sawReleaseFlag = true
      i += 1
    } else if arg == "--debug" {
      sawDebugFlag = true
      i += 1
    } else if arg == "--lto" {
      sawLto = true
      i += 1
    } else if arg == "--release-contracts" {
      // Keep every contract check in a release build (book chapter 17,
      // section 17.4); the pipeline reads it as the `release_contracts` define.
      cliDefines.add("release_contracts=full")
      i += 1
    } else if arg == "--shape" {
      if i + 1 < argv.length {
        shapeArg = argv[i + 1]
        i += 2
      } else {
        printErr("build: --shape requires an argument (portable, standalone, or aot)")
        return 1
      }
    } else if arg == "--aot" {
      sawAotFlag = true
      i += 1
    } else if arg == "--standalone" {
      sawStandaloneFlag = true
      i += 1
    } else if arg == "--prove" {
      // Docs/70 §10.3 (D1187): prove each library package as `lyric prove` does and record `Proven` per function in
      // its package interface.  Read by `buildProjectFromManifest` (`proveRequested`), beside `[build] prove`.
      sawProve = true
      Environment.setVar("LYRIC_BUILD_PROVE", "1")
      i += 1
    } else if arg == "--via-tir" {
      // docs/70 phase 4a (D520): the native backend prints the census of the functions it lowered from
      // TIR after the build; it reads the same switch from LYRIC_NATIVE_VIA_TIR.  The JVM backend lowers every
      // function from TIR and reports its census on LYRIC_JVM_TIR_REPORT; the .NET backend reports it on LYRIC_MSIL_VIA_TIR.
      sawViaTir = true
      Environment.setVar("LYRIC_NATIVE_VIA_TIR", "1")
      Environment.setVar("LYRIC_JVM_TIR_REPORT", "1")
      Environment.setVar("LYRIC_MSIL_VIA_TIR", "1")
      i += 1
    } else if arg == "--no-via-tir" {
      // Every backend has only the typed-IR lowering: the flag does not change a native build and is refused for a JVM
      // one (D1438) and for a .NET one (D1510).
      sawViaTir = true
      sawNoViaTir = true
      i += 1
    } else if arg == "--verify-ir" {
      // docs/70 §6.4: number the nodes and report the TIR census (I0002, I0003) after
      // the check; the pipeline reads the same switch from LYRIC_VERIFY_IR.
      Environment.setVar("LYRIC_VERIFY_IR", "1")
      i += 1
    } else if arg == "--define" {
      if i + 1 < argv.length {
        val kv = argv[i + 1]
        match Str.indexOf(kv, "=") {
          case Some(eq) -> {
            val k = Str.substring(kv, 0, eq)
            if k.length == 0 {
              printErr("build: --define requires KEY=VALUE (empty key): " + kv)
              return 1
            }
            // Carry the raw "KEY=VALUE" string; decoded to a Define at the
            // MSIL bridge (keeps EmitRequest free of a cross-package field).
            cliDefines.add(kv)
          }
          case None -> {
            printErr("build: --define requires KEY=VALUE, got: " + kv)
            return 1
          }
        }
        i += 2
      } else {
        printErr("build: --define requires a KEY=VALUE argument")
        return 1
      }
    } else if arg == "--rid" {
      if i + 1 < argv.length {
        ridArg = Some(value = argv[i + 1])
        i += 2
      } else {
        printErr("build: --rid requires an argument")
        return 1
      }
    } else if arg == "--no-restore" {
      noRestore = true
      i += 1
    } else if arg == "--wit-out" {
      if i + 1 < argv.length {
        witOutArg = argv[i + 1]
        i += 2
      } else {
        printErr("build: --wit-out requires a path")
        return 1
      }
    } else if arg == "--js-bindings" {
      jsBindingsFlag = true
      i += 1
    } else if arg == "--watch" {
      watch = true
      i += 1
    } else if arg == "--release-from-dll" {
      if i + 1 < argv.length {
        releaseFromDll = Some(value = argv[i + 1])
        i += 2
      } else {
        printErr("build: --release-from-dll requires an argument")
        return 1
      }
    } else if arg == "--extra-refs-dir" {
      if i + 1 < argv.length {
        extraRefsDir = Some(value = argv[i + 1])
        i += 2
      } else {
        printErr("build: --extra-refs-dir requires an argument")
        return 1
      }
    } else if arg == "--package-version" {
      if i + 1 < argv.length {
        packageVersionArg = Some(value = argv[i + 1])
        i += 2
      } else {
        printErr("build: --package-version requires an argument")
        return 1
      }
    } else if arg == "--target" {
      if i + 1 < argv.length {
        val t = argv[i + 1]
        if t == "jvm" {
          target = Emitter.Jvm
        } else if t == "native" {
          target = Emitter.Native
        } else {
          target = Emitter.Dotnet
        }
        i += 2
      } else {
        printErr("build: --target requires an argument")
        return 1
      }
    } else if arg == "--triple" {
      if i + 1 < argv.length {
        tripleArg = argv[i + 1]
        i += 2
      } else {
        printErr("build: --triple requires an argument (an LLVM target triple, e.g. x86_64-unknown-linux-gnu)")
        return 1
      }
    } else if arg == "--opt" {
      if i + 1 < argv.length {
        optArg = argv[i + 1]
        i += 2
      } else {
        printErr("build: --opt requires an argument (0, 1, 2, 3, or s)")
        return 1
      }
    } else if rejectUnknownOption("build", arg) {
      return 1
    } else {
      positional.add(arg)
      i += 1
    }
  }
  match packageVersionArg {
    case Some(v) -> match validatePackageVersionArg(v) {
      case Some(msg) -> {
        printErr("build: " + msg)
        return 1
      }
      case None -> ()
    }
    case None -> ()
  }
  // docs/63 §4: validate the profile/shape spellings before anything reads a
  // manifest, so a conflicting invocation fails the same way in project mode
  // and single-file mode.
  match profileFlagConflictError(sawDebugFlag, sawReleaseFlag) {
    case Some(msg) -> {
      printErr(msg)
      return 1
    }
    case None -> ()
  }
  // Validate the `--shape` VALUE before adjudicating conflicts: otherwise
  // `--aot --shape bogus` reports an F0041 conflict (because "bogus" != "aot")
  // instead of saying the value is not a shape at all.
  var shapeFromArg: Option[BuildShape] = None
  if shapeArg.length > 0 {
    val parsedShape = parseShapeName(shapeArg)
    match parsedShape {
      case Some(_) -> ()
      case None -> {
        printErr("build: --shape must be portable, standalone, aot, module or component, got \"" + shapeArg + "\"")
        return 1
      }
    }
    shapeFromArg = parsedShape
  }
  if sawViaTir {
    match target {
      case Emitter.Native -> ()
      case Emitter.Jvm -> ()
      case Emitter.Dotnet -> ()
      case _ -> {
        printErr("build: --via-tir and --no-via-tir apply to --target native, --target jvm and --target dotnet")
        return 1
      }
    }
  }
  if sawLto {
    match target {
      case Emitter.Native -> Environment.setVar("LYRIC_NATIVE_LTO", "1")
      case _ -> {
        printErr("build: --lto applies to --target native")
        return 1
      }
    }
  }
  if sawNoViaTir {
    match target {
      case Emitter.Jvm -> {
        printErr("build: --no-via-tir does not apply to --target jvm: the JVM backend has only the typed-IR lowering")
        return 1
      }
      case Emitter.Dotnet -> {
        printErr(
          "build: --no-via-tir does not apply to --target dotnet: the .NET backend has only the typed-IR lowering (D1510)"
        )
        return 1
      }
      case _ -> ()
    }
  }
  match shapeFlagConflictError(shapeArg, sawAotFlag, sawStandaloneFlag) {
    case Some(msg) -> {
      printErr(msg)
      return 1
    }
    case None -> ()
  }
  // `--shape <v>` wins its own spelling; `--aot`/`--standalone` are sugar that
  // lowers to it (the conflict check above guarantees they agree).
  var cliShape: Option[BuildShape] = None
  if shapeArg.length > 0 {
    cliShape = shapeFromArg
  } else if sawAotFlag {
    cliShape = Some(value = SAot)
  } else if sawStandaloneFlag {
    cliShape = Some(value = SStandalone)
  }
  val cliShapeNamed = match cliShape { case Some(_) -> true; case None -> false }
  val cliProfile: Option[BuildProfile] = if sawReleaseFlag {
    Some(value = ProfRelease)
  } else if sawDebugFlag {
    Some(value = ProfDebug)
  } else {
    None
  }
  // `--target native`'s "AOT by construction" default (docs/63 §5.1) is no
  // longer pre-applied here (#6268): `resolveBuildAxes`/
  // `resolveBuildAxesFromManifest` below apply it themselves, AFTER
  // consulting the manifest's `shapeDeclared` bit, so a manifest-declared
  // non-`aot` shape on native reaches `F0043` instead of being silently
  // overridden by a bare CLI default computed before the manifest was ever
  // read. `cliShape` (raw, un-defaulted) is passed straight through.
  // `--release-from-dll` links a pre-built managed artifact; no source is
  // compiled, so the profile axis has nothing to apply to, and the shape is
  // `aot` by definition. Naming either is a request we cannot honour — reject
  // it rather than silently ignore it (the same no-silent-drop contract the
  // define gates enforce). `--shape aot` is accepted as a consistent no-op.
  match releaseFromDll {
    case Some(_) -> {
      val badShape = match cliShape { case Some(SAot) -> false; case Some(_) -> true; case None -> false }
      if badShape {
        // Name the RESOLVED shape, not the raw `--shape` string: the
        // `--aot`/`--standalone` sugar never populates `shapeArg`, so using it
        // here printed a blank name (#6281).
        val namedShape = match cliShape { case Some(sh) -> shapeName(sh); case None -> "" }
        printErr(
          "build: --release-from-dll always produces a native binary; --shape " + namedShape +
            " cannot be honoured (drop the flag, or pass --shape aot)"
        )
        return 1
      }
      if sawReleaseFlag or sawDebugFlag {
        printErr("build: --release-from-dll compiles no source, so --debug/--release has nothing to apply to; drop it")
        return 1
      }
    }
    case None -> ()
  }
  match releaseFromDll {
    case Some(dll) -> {
      if positional.count > 0 {
        printErr(releaseFromDllIgnoredArgsWarning(positional))
      }
      if not File.fileExists(dll) {
        printErr("build: --release-from-dll: file not found: " + dll)
        return 1
      }
      match target {
        case Emitter.Native -> {
          printErr("build: --release-from-dll does not apply to --target native")
          return 1
        }
        case _ -> ()
      }
      val releaseTarget = match target { case Emitter.Jvm -> Release.JvmNativeImage; case _ -> Release.DotnetAot }
      // On `--target jvm` the prebuilt input is a bundled JAR and the extra
      // references are classpath JARs, not managed DLLs.
      val refsExt = outputExt(target, "lib")
      val extraRefs: List[String] = match extraRefsDir {
        case Some(refsDir) -> {
          match File.listFiles(refsDir) {
            case Ok(files) -> filterExtraRefs(files, Path.basename(dll), refsExt)
            case Err(e) -> {
              printErr("build: --extra-refs-dir: " + IOError.message(e))
              return 1
            }
          }
        }
        case None -> newList()
      }
      val absDll = if Path.isAbsolute(dll) { dll } else { Path.join(Environment.currentDirectory(), dll) }
      val outNative = match explicitOut {
        case Some(o) -> o
        case None -> {
          val base = Path.basename(absDll)
          Path.join(Path.dirname(absDll), stemOf(base, 4))  // strip ".dll"
        }
      }
      return Release.buildRelease(releaseTarget, absDll, extraRefs, ridArg, outNative)
    }
    case None -> {
      match extraRefsDir {
        case Some(_) -> {
          printErr("build: --extra-refs-dir requires --release-from-dll")
          return 1
        }
        case None -> ()
      }
    }
  }
  // `--no-restore` only affects project-mode auto-restore; warn rather than
  // silently ignore it on a single-file build (#2048).
  if noRestore and positional.count > 0 {
    printErr("build: warning: --no-restore has no effect without a project manifest")
  }
  // docs/60 build defines: all three backends can now consume a `--define` —
  // MSIL/JVM on single-file and project builds (#5852), and native on both
  // single-file builds (#5977 — list-literal lowering + module-level `val`
  // inlining make `@build_const`/`Std.BuildInfo` work) and project builds
  // (#6818 — `buildProjectFromManifest`'s native branch threads
  // `projReq.defines` through `Emitter.emitNativeProject`).
  //
  // The `--define` gate itself now runs *after* the shape axis is resolved
  // (docs/63 §5.3), inside each branch below — it keys off the packaging shape,
  // which can come from the manifest, not off the `--release` flag.
  val consumableTarget = match target {
    case Emitter.Dotnet -> true
    case Emitter.Jvm -> true
    case Emitter.Native -> true
  }
  // Project-mode: `lyric build --manifest lyric.toml`, or no positional source
  // at all (discover the nearest lyric.toml by walking up from the cwd).
  if positional.count == 0 {
    val mfPath = match discoverManifest(manifestArg) {
      case Some(p) -> p
      case None -> {
        printErr("build: no source file given and no lyric.toml found in this directory or any parent")
        printUsage()
        return 1
      }
    }
    match undeclaredFeaturesError("build", mfPath, cliFeatures) {
      case Some(msg) -> {
        printErr(msg)
        return 1
      }
      case None -> ()
    }
    // Parse `lyric.toml` once here and thread the value through the axis
    // resolution / defines-gate / plain-build calls below, instead of each of
    // those helpers re-reading and re-parsing the same file (#6193 — this
    // branch used to parse the manifest 4-5x per build). A read/parse
    // failure degrades to `None`, matching the old per-helper default-on-
    // failure contract (`readBuildSection`'s doc comment); the real
    // diagnostic still surfaces below, from whichever build call ends up
    // re-parsing it for real.
    val mfText = match File.readText(mfPath) { case Ok(t) -> t; case Err(_) -> "" }
    val manifestValOpt: Option[Mf.Manifest] = match Mf.parseManifest(mfText, mfPath) {
      case Ok(m) -> Some(value = m)
      case Err(_) -> None
    }
    // docs/63: resolve both axes against this manifest. A `[build] shape = "aot"`
    // routes into the AOT-packaging pipeline exactly as an explicit `--aot` does
    // — the manifest is a default for the same axis, not a separate mechanism
    // (which is what `kind = "aot"` used to be).
    val axes = match resolveBuildAxesFromManifest(cliShape, cliProfile, manifestValOpt, target) {
      case Ok(a) -> a
      case Err(msg) -> {
        printErr(msg)
        return 1
      }
    }
    // Same profile-aware native `-O` default the single-file branch applies
    // below (`resolveNativeOptDefault`, #6263) — a project-mode `--target
    // native` build under the default `--debug` profile used to fall through
    // to `linkAndEmitNative`'s old hardcoded `-O2`, inconsistent with the
    // single-file path this same PR fixes (review finding on #6899). A no-op
    // on Dotnet/Jvm or when `--opt`/`[native] opt_level` already supply one.
    val effOptArgProj = resolveNativeOptDefault(optArg, Some(value = mfPath), target, axes.profile)
    match defineBuildGateError(cliDefines.count > 0, consumableTarget, watch) {
      case Some(msg) -> {
        printErr(msg)
        return 1
      }
      case None -> ()
    }
    match wasmOutputFlagError(witOutArg, jsBindingsFlag, axes.shape) {
      case Some(msg) -> {
        printErr(msg)
        return 1
      }
      case None -> ()
    }
    match watchShapeError(watch, axes.shape) {
      case Some(msg) -> {
        printErr(msg)
        return 1
      }
      case None -> ()
    }
    // `--watch` is an inner-loop tool; the packaging shapes are far too slow to
    // rebuild on every keystroke (#4203, re-scoped from `--release` per
    // docs/63 §5.3).
    if watch and usesPackagingPipeline(axes.shape, target) {
      printErr(
        "build: --watch is not supported with --shape " + shapeName(axes.shape) +
          " (the packaging build is far too slow to rerun on every edit)"
      )
      return 1
    }
    if usesPackagingPipeline(axes.shape, target) {
      return buildReleaseProject(
        mfPath,
        explicitOut,
        target,
        ridArg,
        cliFeatures,
        noDefaultFeatures,
        allFeatures,
        noRestore,
        packageVersionArg,
        axes.profile,
        axes.shape,
        cliDefines
      )
    }
    if shouldPrintReleaseNote(sawReleaseFlag, cliShapeNamed, axes.shape) {
      printErr(releaseProfileOnlyNote())
    }
    if watch {
      return watchLoop(
        projectWatchFiles(mfPath),
        BuildProj(
          mfPath = mfPath,
          outArg = explicitOut,
          target = target,
          feats = cliFeatures,
          noDef = noDefaultFeatures,
          allF = allFeatures,
          noRestore = noRestore,
          pkgVer = packageVersionArg,
          profile = axes.profile,
          nativeTriple = tripleArg,
          nativeOpt = effOptArgProj
        )
      )
    }
    // `--rid` only applies to the packaging shapes (Native AOT / self-contained).
    // Reached only when the shape is NOT one — the branch above returns for
    // those — so `--rid` is genuinely unused here (#2022, re-scoped from
    // `--release` per docs/63 §5.3).
    match ridArg {
      case Some(_) -> printErr(ridNoEffectWarning(target))
      case None -> ()
    }
    // `--triple`/`--opt` CLI flags thread into a `--target native` project
    // build via `buildProjectFromManifest`'s `nativeTriple`/`nativeOpt`
    // params, overriding the manifest's own `[native]` table exactly like
    // the single-file path (#6815 item 2). They're harmless no-ops on
    // Dotnet/Jvm — `buildProjectFromManifest` only reads them when
    // `target == Native`.
    // Reuse the manifest already parsed above when it parsed cleanly (the
    // common case); fall back to `buildProject`'s own re-parse otherwise so a
    // genuinely malformed manifest still gets a real diagnostic instead of a
    // silently-defaulted build (#6193).
    match manifestValOpt {
      case Some(manifestVal) -> {
        return buildProjectFromManifest(
          mfPath,
          mfText,
          manifestVal,
          explicitOut,
          target,
          cliFeatures,
          noDefaultFeatures,
          allFeatures,
          noRestore,
          packageVersionArg,
          None,
          withProfileDefine(cliDefines, axes.profile),
          tripleArg,
          effOptArgProj,
          nativeShapeArg(axes.shape, witOutArg, jsBindingsFlag)
        )
      }
      case None -> {
        return buildProjectWithNativeFlagsShaped(
          mfPath,
          explicitOut,
          target,
          cliFeatures,
          noDefaultFeatures,
          allFeatures,
          noRestore,
          packageVersionArg,
          None,
          withProfileDefine(cliDefines, axes.profile),
          tripleArg,
          effOptArgProj,
          nativeShapeArg(axes.shape, witOutArg, jsBindingsFlag)
        )
      }
    }
  }

  if rejectExtraPositional("build", positional) {
    return 1
  }
  if sawProve {
    printErr(
      "error[F0057]: --prove applies to a project build: build the project's lyric.toml (a single-file build records no proofs)"
    )
    return 1
  }
  val sourcePath = positional[0]
  if not File.fileExists(sourcePath) {
    printErr("build: source file not found: " + sourcePath)
    return 1
  }

  // D182: an unusable `--manifest`, or `--features` on a file no manifest
  // applies to, is rejected once, up front — `--watch` would otherwise
  // report it on every rebuild and keep polling.
  match singleFileManifestError("build", sourcePath, manifestArg, cliFeatures) {
    case Some(msg) -> {
      printErr(msg)
      return 1
    }
    case None -> ()
  }

  // docs/63: resolve both axes. A single-file build honours `[build] shape` /
  // `[build] profile` from an explicitly-passed `--manifest` only; there is no
  // manifest discovery on this path, matching `readBuildKindFromManifest`.
  val axes = match resolveBuildAxes(cliShape, cliProfile, manifestArg, target) {
    case Ok(a) -> a
    case Err(msg) -> {
      printErr(msg)
      return 1
    }
  }

  match defineBuildGateError(cliDefines.count > 0, consumableTarget, watch) {
    case Some(msg) -> {
      printErr(msg)
      return 1
    }
    case None -> ()
  }

  if watch and usesPackagingPipeline(axes.shape, target) {
    printErr(
      "build: --watch is not supported with --shape " + shapeName(axes.shape) +
        " (the packaging build is far too slow to rerun on every edit)"
    )
    return 1
  }

  if shouldPrintReleaseNote(sawReleaseFlag, cliShapeNamed, axes.shape) {
    printErr(releaseProfileOnlyNote())
  }

  // Routing uses the same predicate as the gates (#6271): `--target native`
  // resolves to `SAot` but produces its binary through the LLVM pipeline, not
  // through `Lyric.Release`, so only a genuine packaging pipeline takes the hop.
  if usesPackagingPipeline(axes.shape, target) {
    return buildReleaseSingle(
      sourcePath,
      explicitOut,
      target,
      ridArg,
      manifestArg,
      axes.profile,
      cliFeatures,
      noDefaultFeatures,
      allFeatures,
      axes.shape,
      cliDefines
    )
  }

  // `--rid` only applies to the packaging shapes; warn here so the flag isn't
  // silently dropped, mirroring the project-mode warning above (#4206).
  //
  // Reached only when the shape is NOT a packaging pipeline — the branch above
  // returns for those — so `--rid` is genuinely unused here.
  match ridArg {
    case Some(_) -> printErr(ridNoEffectWarning(target))
    case None -> ()
  }

  val outPath = match explicitOut {
    case Some(o) -> o
    case None -> {
      val dir = Path.dirname(sourcePath)
      val stem = stemOf(Path.basename(sourcePath), 2)  // strip ".l"
      val buildKind = readBuildKindFromManifest(manifestArg)
      val ext = match axes.shape {
        case SModule -> ".wasm"
        case SComponent -> ".wasm"
        case SPlugin -> nativePluginLibraryExt(tripleArg)
        case _ -> match target {
          case Emitter.Native -> nativeOutputExt(tripleArg)
          case _ -> outputExt(target, buildKind)
        }
      }
      Path.join(dir, stem + ext)
    }
  }

  // #6263: default the native `-O` level from the resolved profile axis when
  // neither `--opt` nor the manifest supply one — see `resolveNativeOptDefault`'s
  // doc comment. A no-op on Dotnet/Jvm (returns `optArg` unchanged).
  val effOptArg = resolveNativeOptDefault(optArg, manifestArg, target, axes.profile)

  match wasmOutputFlagError(witOutArg, jsBindingsFlag, axes.shape) {
    case Some(msg) -> {
      printErr(msg)
      return 1
    }
    case None -> ()
  }
  match watchShapeError(watch, axes.shape) {
    case Some(msg) -> {
      printErr(msg)
      return 1
    }
    case None -> ()
  }
  if watch {
    val files: List[String] = newList()
    files.add(sourcePath)
    return watchLoop(
      files,
      BuildFile(
        sourcePath = sourcePath,
        outArg = outPath,
        target = target,
        manifest = manifestArg,
        nativeTriple = tripleArg,
        nativeOpt = effOptArg,
        feats = cliFeatures,
        noDef = noDefaultFeatures,
        allF = allFeatures,
        profile = axes.profile
      )
    )
  }

  buildOneNativeShaped(
    sourcePath,
    outPath,
    target,
    manifestArg,
    tripleArg,
    effOptArg,
    cliFeatures,
    noDefaultFeatures,
    allFeatures,
    withProfileDefine(cliDefines, axes.profile),
    nativeShapeArg(axes.shape, witOutArg, jsBindingsFlag)
  )
}

// `--watch` rebuilds through a path that carries no output shape, so a build that
// needs one (the wasm32 `module` shape, which also writes glue next to the
// output) would silently rebuild as an ordinary native binary. Reject it up
// front on every build path (single-file and project) instead.
pub func watchShapeError(watch: in Bool, shape: in BuildShape): Option[String] {
  if watch and nativeShapeName(shape).length > 0 {
    Some(value = "build: --watch is not supported with --shape " + shapeName(shape) + " yet")
  } else {
    None
  }
}

// The native bridge's output-shape name for the resolved shape: "module" for
// the wasm32 browser/JS-host module, "" for every ordinary native binary.
pub func nativeShapeName(shape: in BuildShape): String {
  match shape {
    case SModule -> "module"
    case SComponent -> "component"
    case SPlugin -> "plugin"
    case _ -> ""
  }
}

/// The file suffix of a `--shape plugin` library for `triple` (the host's
/// when empty): `.dylib` on macOS, `.so` elsewhere.
pub func nativePluginLibraryExt(triple: in String): String {
  if Emitter.nativeTargetOsOf(triple) == "macos" {
    ".dylib"
  } else {
    ".so"
  }
}

/// The shape argument the native bridge parses, with the component build's
/// output flags: `component;wit=<path>;js` for `--wit-out <path> --js-bindings`.
pub func nativeShapeArg(shape: in BuildShape, witOut: in String, jsBindings: in Bool): String {
  val name = nativeShapeName(shape)
  if name != "component" {
    return name
  }
  var arg = name
  if witOut.length > 0 {
    arg = arg + ";wit=" + witOut
  }
  if jsBindings {
    arg = arg + ";js"
  }
  arg
}

/// The shape name inside a shape argument (`component` of `component;js`).
pub func shapeArgBase(arg: in String): String {
  val parts = Str.split(arg, ";")
  if parts.length > 0 {
    parts[0]
  } else {
    ""
  }
}

/// `B0086`: a `--shape component` or `plugin` build depends on the published libraries `names`, which link into
/// executables and `--shape module` builds only.
func shapedSatelliteError(shape: in String, names: in List[String]): String {
  var list = ""
  for n in names {
    list = if list.length == 0 { "'" + n + "'" } else { list + ", '" + n + "'" }
  }
  "error[B0086]: a --shape " + shape + " build cannot consume the published native " +
    (if names.count == 1 { "library " } else { "libraries " }) +
    list +
    ", which link into executables and --shape module builds only (#10640). Build one of those, or depend on the library's sources by path."
}

/// `--wit-out` and `--js-bindings` only mean something for `--shape component`
/// (`N0021`), and the output path must not contain the `;` the shape argument
/// separates its options with.
pub func wasmOutputFlagError(witOut: in String, jsBindings: in Bool, shape: in BuildShape): Option[String] {
  if witOut.length == 0 and not jsBindings {
    return None
  }
  match shape {
    case SComponent -> ()
    case _ -> return Some(
      value = "error[N0021]: --wit-out and --js-bindings apply to --shape component only (this build's shape is " +
        shapeName(shape) +
        ")"
    )
  }
  if Str.contains(witOut, ";") {
    return Some(value = "error[N0021]: --wit-out path must not contain ';': " + witOut)
  }
  None
}

// Append the well-known `build_profile` define (docs/60 §3.3) for the resolved
// profile, so `@build_const("build_profile")` and `Std.BuildInfo.profile` report
// the profile axis rather than "did this build go through Lyric.Release".
//
// Before docs/63 band B0 the `release` value was injected only by the
// AOT-packaging paths, so `--release --shape portable` — which was not
// expressible — could not report it. Only `release` is appended: `debug` is
// already the fallback `pipeParseAndErase` injects, and appending it here would
// override an explicit `--define build_profile=…` that the user passed on
// purpose (`withWellKnownProfile` skips its fallback when the key is present).
pub func withProfileDefine(defines: in List[String], profile: in BuildProfile): List[String] {
  match profile {
    case ProfDebug -> defines
    case ProfRelease -> {
      val merged: List[String] = newList()
      // The profile define goes first so an explicit `--define build_profile=X`
      // still wins under the last-wins merge.
      merged.add("build_profile=release")
      var i = 0
      while i < defines.count {
        merged.add(defines[i])
        i += 1
      }
      merged
    }
  }
}

/// The `Lyric.Release` pipeline a managed target takes for `shape`:
/// `standalone` bundles a runtime, anything else here is ahead-of-time.
pub func releaseTargetFor(shape: in BuildShape, target: in Emitter.CompileTarget): Release.ReleaseTarget {
  match shape {
    case SStandalone -> match target { case Emitter.Jvm -> Release.JvmStandalone; case _ -> Release.DotnetStandalone }
    case _ -> match target { case Emitter.Jvm -> Release.JvmNativeImage; case _ -> Release.DotnetAot }
  }
}

/// Why `releaseTarget` cannot be built on this host with `ridArg`, if it cannot.
pub func releasePreflightError(
  releaseTarget: in Release.ReleaseTarget, ridArg: in Option[String], hostRid: in String
): Option[String] {
  match releaseTarget {
    case JvmNativeImage -> Release.jvmReleasePreflightError(ridArg, hostRid)
    case DotnetStandalone -> Release.dotnetStandalonePreflightError(ridArg, hostRid)
    case JvmStandalone -> Release.jvmStandalonePreflightError(ridArg, hostRid)
    case DotnetAot -> None
  }
}

// Single-file `lyric build --release <source.l>`: compile to a staging DLL,
// then produce a self-contained native binary via Lyric.Release.  The default
// output is the source stem with no extension (an executable), next to the
// source unless `-o` overrides it.
func buildReleaseSingle(
  sourcePath: in String,
  explicitOut: in Option[String],
  target: in Emitter.CompileTarget,
  ridArg: in Option[String],
  manifestArg: in Option[String],
  profile: in BuildProfile,
  cliFeatures: in List[String],
  noDefaultFeatures: in Bool,
  allFeatures: in Bool,
  shape: in BuildShape,
  cliDefines: in List[String],
): Int {
  match singleFileManifestError("build", sourcePath, manifestArg, cliFeatures) {
    case Some(msg) -> {
      printErr(msg)
      return 1
    }
    case None -> ()
  }
  // Native is unreachable here because `usesPackagingPipeline` is false for
  // every native shape, so cmdBuild never routes a native build into this
  // function. It is NOT because the CLI rejects `--release --target native`:
  // that combination is valid and simply sets the profile (native is AOT by
  // construction). Do not re-add a rejection on that basis.
  val releaseTarget = releaseTargetFor(shape, target)

  // Reject an unbuildable request (bad/cross-target `--rid`, unsupported host)
  // BEFORE the managed build, so a bad flag costs nothing rather than a full
  // compile.
  match releasePreflightError(releaseTarget, ridArg, Environment.runtimeIdentifier()) {
    case Some(msg) -> {
      printErr("release: " + msg)
      return 1
    }
    case None -> ()
  }

  val srcText = match File.readText(sourcePath) {
    case Ok(t) -> t
    case Err(e) -> {
      printErr("build: " + IOError.message(e))
      return 1
    }
  }
  val pkgName = Release.packageNameOf(srcText)
  // Validate the entry package up front — before the (slow) managed build —
  // so a source with no `package` declaration fails fast (#2021).
  if pkgName == "" {
    printErr("build: --release: no `package` declaration found in " + sourcePath)
    return 1
  }

  val srcDir = Path.dirname(sourcePath)
  val stem = stemOf(Path.basename(sourcePath), 2)  // strip ".l"
  // Name the staging assembly after the PACKAGE, not the source filename, for
  // consistency with the emitter's assembly-naming convention and with
  // buildReleaseProject's staging DLL (named from proj.outputAssembly /
  // proj.name).  `ilc` roots the native build from the PE's `EntryPointToken`
  // (set by the MSIL emitter), not from the assembly's file name — there is
  // no C# trampoline in this pipeline (see `Lyric.Release`).  The native
  // output keeps the file-stem name (what the user expects from `foo.l`).
  //
  // The JVM arm stages a bundled `.jar` instead: `native-image` takes the
  // entry point from the JAR manifest's `Main-Class`, which the JVM backend
  // writes from the same package.
  val stagingArtifact = Path.join(Path.join(srcDir, ".lyric-release"), pkgName + outputExt(target, "lib"))
  // Inject `build_profile=release` into the staging compile (docs/60 §3.3) —
  // `buildOne`/`buildOneNative` pass no defines, so use the feature-aware entry
  // point directly with the release profile define.
  val buildExit = buildOneNativeWithFeatures(
    sourcePath,
    stagingArtifact,
    target,
    manifestArg,
    "",
    "",
    cliFeatures,
    noDefaultFeatures,
    allFeatures,
    withProfileDefine(cliDefines, profile)
  )
  if buildExit != 0 {
    return buildExit
  }

  val outNative = match explicitOut { case Some(o) -> o; case None -> Path.join(srcDir, stem) }
  // No explicit extra references here on either target.  On JVM that is not a
  // Maven gap: `emitSingleFileOrProject` runs `injectMavenClasspathForJvm`
  // before emitting, so the staging JAR's manifest already carries a
  // `Class-Path:` naming every restored Maven jar — and `native-image -jar`
  // honours manifest `Class-Path` (verified against a two-JAR fixture:
  // classes from the referenced jar resolve into the image with no `-cp` at
  // all).  `buildReleaseProject` passes `-cp` as well only because it has
  // `module-path.txt` to hand, not because the manifest route is insufficient.
  Release.buildRelease(releaseTarget, stagingArtifact, newList(), ridArg, outNative)
}

// Project-mode `lyric build --release` (no explicit source file): compile every
// package in [project.packages] into a staging bundle DLL, then produce a
// self-contained native binary via Lyric.Release.  The entry package — the one
// whose source declares `func main()` — is validated before the managed build so
// a project with no entry fails fast without a slow DLL build.
func buildReleaseProject(
  mfPath: in String,
  explicitOut: in Option[String],
  target: in Emitter.CompileTarget,
  ridArg: in Option[String],
  cliFeatures: in List[String],
  noDefaultFeatures: in Bool,
  allFeatures: in Bool,
  noRestore: in Bool,
  packageVersionOverride: in Option[String],
  profile: in BuildProfile,
  shape: in BuildShape,
  cliDefines: in List[String],
): Int {
  // Native is unreachable here because `usesPackagingPipeline` is false for
  // every native shape, so cmdBuild never routes a native build into this
  // function. It is NOT because the CLI rejects `--release --target native`:
  // that combination is valid and simply sets the profile (native is AOT by
  // construction). Do not re-add a rejection on that basis.
  val releaseTarget = releaseTargetFor(shape, target)

  // Reject an unbuildable request (bad/cross-target `--rid`, unsupported host)
  // BEFORE the managed build, so a bad flag costs nothing rather than a full
  // compile.
  match releasePreflightError(releaseTarget, ridArg, Environment.runtimeIdentifier()) {
    case Some(msg) -> {
      printErr("release: " + msg)
      return 1
    }
    case None -> ()
  }

  val mfText = match File.readText(mfPath) {
    case Ok(text) -> text
    case Err(e) -> {
      printErr("build: " + IOError.message(e))
      return 1
    }
  }
  val manifest = match Mf.parseManifest(mfText, mfPath) {
    case Ok(m) -> m
    case Err(e) -> {
      printErr("build: " + Mf.ManifestError.message(e))
      return 1
    }
  }
  val proj = match manifest.project {
    case Some(p) -> p
    case None -> {
      printErr("build: " + mfPath + " has no [project] section")
      return 1
    }
  }
  if proj.packages.count == 0 {
    printErr("build: " + mfPath + " [project.packages] is empty")
    return 1
  }

  val mfDir = Path.dirname(mfPath)

  // Scan each package's sources to find the entry package — the one declaring
  // `func main()`.  Every entry candidate is collected before reporting so a
  // conflict lists all offending packages at once instead of one pair per
  // rebuild (#3219). A `test_only = true` entry (#6579) is skipped here too:
  // it never reaches the actual release bundle (`buildProjectFromManifest`'s
  // own `pkgEntry.testOnly` skip below it in `buildProject`), so it cannot be
  // the real entry package regardless of what it declares.
  val entryPkgNames: List[String] = newList()
  var pi = 0
  while pi < proj.packages.count {
    val pkgEntry = proj.packages[pi]
    if pkgEntry.testOnly {
      pi += 1
      continue
    }
    var combined = ""
    if pkgEntry.paths.count > 0 {
      // Explicit file list (TOML array form): read each file in order.
      var fi = 0
      while fi < pkgEntry.paths.count {
        val absFile = if Path.isAbsolute(pkgEntry.paths[fi]) {
          pkgEntry.paths[fi]
        } else {
          Path.join(mfDir, pkgEntry.paths[fi])
        }
        match File.readText(absFile) {
          case Ok(raw) -> {
            combined = combined + "\n" + raw
          }
          case Err(e) -> {
            printErr("build: package '" + pkgEntry.name + "': " + IOError.message(e))
            return 1
          }
        }
        fi += 1
      }
    } else {
      val abs = if Path.isAbsolute(pkgEntry.path) { pkgEntry.path } else { Path.join(mfDir, pkgEntry.path) }
      if File.fileExists(abs) {
        match File.readText(abs) {
          case Ok(raw) -> {
            combined = raw
          }
          case Err(e) -> {
            printErr("build: package '" + pkgEntry.name + "': " + IOError.message(e))
            return 1
          }
        }
      } else if File.dirExists(abs) {
        val entryFiles = Disc.projectEntryFiles(pkgEntry, mfDir, proj)
        for problem in entryFiles.problems.toArray() {
          printErr("build: package '" + pkgEntry.name + "': " + problem)
          return 1
        }
        for f in entryFiles.paths.toArray() {
          if Str.endsWith(f, ".l") {
            match File.readText(f) {
              case Ok(raw) -> {
                combined = combined + "\n" + raw
              }
              case Err(e) -> {
                printErr("build: package '" + pkgEntry.name + "': " + IOError.message(e))
                return 1
              }
            }
          }
        }
      } else {
        printErr("build: package '" + pkgEntry.name + "': path not found: " + abs)
        return 1
      }
    }
    if Release.declaresEntryMain(combined) {
      entryPkgNames.add(pkgEntry.name)
    }
    pi += 1
  }

  if entryPkgNames.count > 1 {
    var names = "'" + entryPkgNames[0] + "'"
    var ni = 1
    while ni < entryPkgNames.count {
      names = names + ", '" + entryPkgNames[ni] + "'"
      ni += 1
    }
    printErr(
      "build: --release: multiple packages declare `func main()`: " + names + " — exactly one entry package is required"
    )
    return 1
  }
  if entryPkgNames.count == 0 {
    printErr(
      "build: --release: no package in this project declares `func main()` (checked " + toString(proj.packages.count) +
        " package(s))"
    )
    return 1
  }
  // Build to a staging directory so the production `bin/` output is untouched
  // by the intermediate managed artifact (a `.dll` for .NET AOT, a bundled
  // `.jar` for GraalVM native-image).
  val ext = outputExt(target, "lib")
  val artifactBase = match proj.outputAssembly { case Some(s) -> s; case None -> proj.name + ext }
  val stagingDir = Path.join(mfDir, ".lyric-release")
  val stagingArtifact = Path.join(stagingDir, artifactBase)

  // Resolve every dependency (workspace, path, and NuGet-as-Lyric-package)
  // ONCE, up front: `buildProject` needs it to build the staging DLL below,
  // and the AOT linker's extra-references list (collected after) needs the
  // exact same resolution again — `resolveManifestDependencies` transitively
  // rebuilds every workspace dep, so running it twice per `--release` build
  // doubled that work (checkDllIsStale + resolveAllNugetAssets per dep,
  // warnIfNugetUnresolved printing up to twice) for no behavioral difference
  // (#5786).  Passed into `buildProject` via `preResolvedDeps` instead of
  // letting it re-resolve internally.
  val resolved = resolveManifestDependencies(manifest, mfPath, target, cliFeatures, noDefaultFeatures)
  if resolved.hadWorkspaceError or resolved.hadUnsupportedDep or resolved.hadUnbuiltLocalDep {
    return 1
  }

  // The staging DLL is a --release build: inject the well-known
  // `build_profile=release` define (docs/60 §3.3) so the release binary's
  // `@build_const("build_profile")` and `Std.BuildInfo.profile` report "release"
  // instead of the "debug" fallback `pipeParseAndErase` injects for normal
  // builds. `[build.define]`/user `--define` stay gated on --release (cmdBuild
  // rejects them before this point), so this compiler-injected define is the
  // only one the release staging compile carries.
  val buildExit = buildProject(
    mfPath,
    Some(value = stagingArtifact),
    target,
    cliFeatures,
    noDefaultFeatures,
    allFeatures,
    noRestore,
    packageVersionOverride,
    Some(value = resolved),
    withProfileDefine(cliDefines, profile)
  )
  if buildExit != 0 {
    return buildExit
  }

  // Collect every managed reference the AOT linker needs but the staging DLL
  // above doesn't embed: workspace deps, local `path = "..."` deps (and
  // their transitive deps), and `[nuget]`-resolved assets — both restored
  // Lyric packages (e.g. `Lyric.Web`, `Lyric.Docker`) and genuine
  // third-party .NET assemblies (e.g. `Microsoft.Data.Sqlite`).  Reuses the
  // `resolved` resolution computed above (and threaded through
  // `buildProject` via `preResolvedDeps`) instead of a bespoke
  // `[dependencies]`-only walk that silently dropped every `[nuget]` entry,
  // which crashed ILC at runtime with `FileNotFoundException` for any
  // NuGet-restored assembly the program actually calls into (#5782).
  //
  // On the JVM target none of the above applies — do not read this as "the
  // JVM arm handles everything the .NET arm does":
  //
  //   - Same-manifest `[project.packages]` siblings, `[dependencies]`
  //     path/workspace deps (#6264), and the transitive `Std.*` closure all
  //     genuinely ARE compiled into the bundled JAR: `emitProjectJvmInProcess`
  //     merges the project's own packages, and `buildProjectFromManifest`
  //     (called above via `buildProject` for the staging build) additionally
  //     appends every collected `depTemplateSrcs` package to that same bundle
  //     for `target = Jvm` — see its comment for the full rationale. So the
  //     staging JAR built above already embeds a path/workspace dep's code;
  //     it needs no external reference for that.
  //
  // The only external classpath entries are the restored `[maven]` jars, which
  // `buildProject` has just written beside the staging JAR as
  // `module-path.txt`.
  val extraRefs: List[String] = match target {
    case Emitter.Jvm -> stagedMavenClasspath(stagingDir)
    case _ -> {
      val refs: List[String] = newList()
      var rdi = 0
      while rdi < resolved.restoredDlls.count {
        val entry = resolved.restoredDlls[rdi]
        val tabPos = Str.indexOfRaw(entry, "\t")
        val dllPath = if tabPos >= 0 { entry.substring(tabPos + 1, entry.length - tabPos - 1) } else { entry }
        refs.add(dllPath)
        rdi += 1
      }
      var npi = 0
      while npi < resolved.nugetThirdPartyPaths.count {
        refs.add(resolved.nugetThirdPartyPaths[npi])
        npi += 1
      }
      refs
    }
  }

  val stem = stemOf(artifactBase, 4)
  val outNative = match explicitOut { case Some(o) -> o; case None -> Path.join(mfDir, stem) }
  val releaseExit = Release.buildRelease(releaseTarget, stagingArtifact, extraRefs, ridArg, outNative)
  // Stage restored NuGet native runtime assets (e.g. SQLite's libe_sqlite3)
  // beside the native binary, same as the plain (non-release) path does at
  // the `Dotnet` build-project call site — the release path never called
  // this, so a native-AOT release binary silently missed its P/Invoke
  // runtime assets at startup (#5783). No-op on JVM: native assets are
  // resolved from `[nuget]`, a .NET-only concept.
  match target {
    case Emitter.Jvm -> ()
    case _ -> {
      if releaseExit == 0 {
        // A standalone build writes a directory with the executable inside it.
        val besidePath = match shape {
          case SStandalone -> Path.join(outNative, Path.basename(outNative))
          case _ -> outNative
        }
        copyNugetNativeAssetsBeside(besidePath, resolved.nativeAssetPaths)
      }
    }
  }
  releaseExit
}

// Read the restored Maven classpath a JVM `buildProject` wrote beside its
// output JAR (`module-path.txt`, colon-separated, always written — empty when
// the manifest declares no `[maven]` deps).  Returns an empty list when the
// file is absent or blank so a Maven-free project simply passes no `-cp`.
//
// `pub` so `cli_build_self_test.l` can drive the parse/trim/filter directly
// against a temp directory, like the other release helpers this path uses.
pub func stagedMavenClasspath(stagingDir: in String): List[String] {
  val entries: List[String] = newList()
  val mpPath = Path.join(stagingDir, "module-path.txt")
  val text = match File.readText(mpPath) { case Ok(t) -> Str.trim(t); case Err(_) -> "" }
  if text == "" {
    return entries
  }
  val parts = Str.split(text, ":")
  var i = 0
  while i < parts.length {
    val p = Str.trim(parts[i])
    if p != "" {
      entries.add(p)
    }
    i += 1
  }
  entries
}

// Deterministic ascending sort of a file-path list.
//
// Uses a monomorphic selection sort over `List[String]` rather than
// `Std.Sort.sortStrings`: `cli.l` is compiled by the F# stage-1 bootstrap
// during stage-1, which bundles `Std.Sort` inline and produces broken code for
// its typed-lambda generics — the bundled `sortStrings` crashes at runtime.
// This workaround can be retired once stage-2 self-hosting lands (cli.l
// compiled exclusively by the self-hosted compiler).  Tracking: #2592 slice 4.
func sortFileList(xs: in List[String]): List[String] {
  Disc.sortPaths(xs)
}

/// Sources plus their on-disk paths, parallel by index, as read by
/// `readProjectPackageSources` (docs/63 §9.7).
pub record PkgSourceRead {
  sources: List[String]
  paths: List[String]
}

func isJvmTarget(t: in Emitter.CompileTarget): Bool {
  match t {
    case Emitter.Jvm -> true
    case _ -> false
  }
}

// Read one [project.packages] entry's source texts (single .l file, explicit
// TOML-array file list, or a directory of .l files collected recursively in
// sorted order), running the custom-generator pre-processor on each file.
// Returns None after printing package-labelled errors when anything fails to
// read or preprocess.  Shared by `buildProject` and
// `emitSingleFileOrProject`'s own-package inclusion (#5571).  The returned
// `paths` are parallel to `sources` by index — the real on-disk file each
// entry was read from, so a single-file package (`sources.count == 1`, the
// common case per docs/63 §9.7) keeps a real path for diagnostics / JVM
// `SourceFile` attribution all the way to the backends.
func readProjectPackageSources(
  pkgEntry: in Mf.PackageEntry,
  proj: in Mf.ProjectSection,
  mfDir: in String,
  mfPath: in String,
  genMf: in Option[Mf.Manifest],
  gens: in Generator.GeneratorSet,
  forJvm: in Bool,
): Option[PkgSourceRead] {
  readProjectPackageSourcesAs("build", pkgEntry, proj, mfDir, mfPath, genMf, gens, forJvm)
}

// `readProjectPackageSources` for the command `cmd`, which prefixes the
// messages it prints.
func readProjectPackageSourcesAs(
  cmd: in String,
  pkgEntry: in Mf.PackageEntry,
  proj: in Mf.ProjectSection,
  mfDir: in String,
  mfPath: in String,
  genMf: in Option[Mf.Manifest],
  gens: in Generator.GeneratorSet,
  forJvm: in Bool,
): Option[PkgSourceRead] {
  val pkgSources: List[String] = newList()
  val pkgPaths: List[String] = newList()
  var hadFatal = false
  // The entry's file set is `Lyric.Discovery`'s, which `lyric prove` shares.
  val entryFiles = Disc.projectEntryFiles(pkgEntry, mfDir, proj)
  for problem in entryFiles.problems.toArray() {
    printErr(cmd + ": package '" + pkgEntry.name + "': " + problem)
    hadFatal = true
  }
  if entryFiles.emptyDir.length > 0 {
    printErr(cmd + ": package '" + pkgEntry.name + "': no .l files found in " + entryFiles.emptyDir)
    hadFatal = true
  }
  for listed in entryFiles.paths.toArray() {
    val f = if forJvm { Disc.jvmKernelTwin(listed) } else { listed }
    match File.readText(f) {
      case Ok(raw) -> {
        match runSourceGenerators(raw, f, genMf, gens) {
          case Some(t) -> {
            pkgSources.add(t)
            pkgPaths.add(f)
          }
          case None -> {
            hadFatal = true
          }
        }
      }
      case Err(e) -> {
        printErr(cmd + ": package '" + pkgEntry.name + "': " + IOError.message(e))
        hadFatal = true
      }
    }
  }
  if hadFatal {
    val noSources: Option[PkgSourceRead] = None
    return noSources
  }
  Some(value = PkgSourceRead(sources = pkgSources, paths = pkgPaths))
}

// Project-mode build: reads [project.packages] from lyric.toml and
// bundles every package's .l files into a single DLL.
// `preResolvedDeps`: when the caller already ran `resolveManifestDependencies`
// against this exact manifest/target/feature-set (e.g. `buildReleaseProject`,
// which needs the same resolution again afterward for the AOT linker's
// extra-references list, #5786), pass it here instead of letting
// `buildProject` resolve (and, transitively, rebuild every workspace dep)
// a second time. `None` re-resolves as before — every other caller.
// `pub` so `cli_build_self_test.l` can drive the `preResolvedDeps` seam
// directly, proving it is actually honored rather than silently re-resolved
// (#5819's regression guard for the #5786 double-resolution fix).
pub func buildProject(
  mfPath: in String,
  explicitOut: in Option[String],
  target: in Emitter.CompileTarget,
  cliFeatures: in List[String],
  noDefaultFeatures: in Bool,
  allFeatures: in Bool,
  noRestore: in Bool,
  packageVersionOverride: in Option[String],
  preResolvedDeps: in Option[ResolvedManifestDeps],
  cliDefines: in List[String],
  // The requirements of the build this project is a source dependency of (D1655); None for a build of its own.
  depRequirements: in Option[Map[String, Mf.DepRequirement]] = None,
): Int {
  buildProjectWithNativeFlags(
    mfPath,
    explicitOut,
    target,
    cliFeatures,
    noDefaultFeatures,
    allFeatures,
    noRestore,
    packageVersionOverride,
    preResolvedDeps,
    cliDefines,
    "",
    "",
    depRequirements
  )
}

// Same as `buildProject`, but threads `--triple`/`--opt` CLI overrides into a
// `--target native` project build (#6815 item 2). `buildProject` itself stays
// the zero-native-flags entry point so its ~20 existing (non-native-flag)
// call sites are unaffected.
pub func buildProjectWithNativeFlags(
  mfPath: in String,
  explicitOut: in Option[String],
  target: in Emitter.CompileTarget,
  cliFeatures: in List[String],
  noDefaultFeatures: in Bool,
  allFeatures: in Bool,
  noRestore: in Bool,
  packageVersionOverride: in Option[String],
  preResolvedDeps: in Option[ResolvedManifestDeps],
  cliDefines: in List[String],
  nativeTriple: in String,
  nativeOpt: in String,
  depRequirements: in Option[Map[String, Mf.DepRequirement]] = None,
): Int {
  buildProjectWithNativeFlagsShaped(
    mfPath,
    explicitOut,
    target,
    cliFeatures,
    noDefaultFeatures,
    allFeatures,
    noRestore,
    packageVersionOverride,
    preResolvedDeps,
    cliDefines,
    nativeTriple,
    nativeOpt,
    "",
    depRequirements
  )
}

// `buildProjectWithNativeFlags` with the native output shape ("" for an
// ordinary binary, "module" for the wasm32 browser/JS-host module).
pub func buildProjectWithNativeFlagsShaped(
  mfPath: in String,
  explicitOut: in Option[String],
  target: in Emitter.CompileTarget,
  cliFeatures: in List[String],
  noDefaultFeatures: in Bool,
  allFeatures: in Bool,
  noRestore: in Bool,
  packageVersionOverride: in Option[String],
  preResolvedDeps: in Option[ResolvedManifestDeps],
  cliDefines: in List[String],
  nativeTriple: in String,
  nativeOpt: in String,
  wasmShape: in String,
  depRequirements: in Option[Map[String, Mf.DepRequirement]] = None,
): Int {
  val mfText = match File.readText(mfPath) {
    case Ok(text) -> text
    case Err(e) -> {
      printErr("build: " + IOError.message(e))
      return 1
    }
  }
  val manifest: Mf.Manifest = match Mf.parseManifest(mfText, mfPath) {
    case Ok(m) -> m
    case Err(e) -> {
      printErr("build: " + Mf.ManifestError.message(e))
      return 1
    }
  }
  buildProjectFromManifest(
    mfPath,
    mfText,
    manifest,
    explicitOut,
    target,
    cliFeatures,
    noDefaultFeatures,
    allFeatures,
    noRestore,
    packageVersionOverride,
    preResolvedDeps,
    cliDefines,
    nativeTriple,
    nativeOpt,
    wasmShape,
    depRequirements
  )
}

// Same as `buildProject`, but takes an already-read/parsed manifest instead
// of re-reading and re-parsing `mfPath` from disk. `cmdBuild`'s project-mode
// branch parses `lyric.toml` once up front (for the shape/profile axes and
// the build-defines gate) and threads that single parse all the way through
// via this entry point, instead of `buildProject`'s own redundant re-parse
// — the manifest was being parsed 4-5x per project build before (#6193).
// Whether this build proves its packages: `lyric build --prove` or the manifest's `[build] prove = true`.
func proveRequested(manifest: in Mf.Manifest): Bool {
  val fromManifest = match manifest.build { case Some(b) -> b.prove; case None -> false }
  fromManifest or Environment.getVarOrDefault("LYRIC_BUILD_PROVE", "") == "1"
}

pub func buildProjectFromManifest(
  mfPath: in String,
  mfText: in String,
  manifest: in Mf.Manifest,
  explicitOut: in Option[String],
  target: in Emitter.CompileTarget,
  cliFeatures: in List[String],
  noDefaultFeatures: in Bool,
  allFeatures: in Bool,
  noRestore: in Bool,
  packageVersionOverride: in Option[String],
  preResolvedDeps: in Option[ResolvedManifestDeps],
  cliDefines: in List[String],
  nativeTriple: in String,
  nativeOpt: in String,
  wasmShape: in String,
  depRequirements: in Option[Map[String, Mf.DepRequirement]] = None,
): Int {
  val buildStart = Time.now()
  val proj: Mf.ProjectSection = match manifest.project {
    case Some(p) -> p
    case None -> {
      printErr("build: " + mfPath + " has no [project] section")
      return 1
    }
  }
  match targetSupportError(mfPath, manifest, Emitter.compileTargetName(target)) {
    case Some(msg) -> {
      printErr(msg)
      return 1
    }
    case None -> ()
  }

  // Auto-restore: when the manifest declares dependencies and lyric.lock is
  // missing or out of sync with the [dependencies] table, resolve them before
  // building so a clean checkout (or a just-edited dependency set) builds
  // without a manual `lyric restore`.  A .NET build also restores when the
  // NuGet assets it indexes are gone or out of date (#10352), which covers a
  // dependency built through `buildWorkspaceDep`.  `--no-restore` opts out.
  val assetsStale = match target {
    case Emitter.Dotnet -> nugetAssetsNeedRestore(Path.dirname(mfPath), manifest)
    case _ -> false
  }
  if not noRestore and (assetsStale or lockNeedsRestore(mfPath, manifest)) {
    Console.println("build: resolving dependencies (lyric.lock or NuGet assets missing or stale) ...")
    val restoreTarget = match target {
      case Emitter.Native -> "native"
      case Emitter.Jvm -> "jvm"
      case Emitter.Dotnet -> "dotnet"
    }
    val rc = runRestoreFor(mfPath, false, restoreTarget)
    if rc != 0 {
      printErr("build: dependency restore failed")
      return rc
    }
  }

  // D045: resolve active feature set from manifest defaults + CLI flags.
  // `resolveManifestFeatures` (cli/workspace_builder.l, D123) bypasses the
  // Manifest.features field (which has a bootstrap-emitter match quirk when
  // the field type is Option[FeaturesSection]) and scans the raw TOML text
  // directly.  mfText was already read at the top of this function.  Shared
  // with `buildOneNative`'s single-file synthetic project request.
  // A source dependency is also built with the features its dependents ask of it (D1655); the root's `--features`
  // still reach its own dependencies unchanged.
  val ownFeatures = match depRequirements {
    case Some(r) -> withRequestedFeatures(cliFeatures, r, dirRequirementKey(Path.dirname(mfPath)))
    case None -> cliFeatures
  }
  val (activeFeatures, mfDeclared) = resolveManifestFeatures(
    mfText,
    mfPath,
    ownFeatures,
    noDefaultFeatures,
    allFeatures,
    target
  )

  val mfDir = Path.dirname(mfPath)
  val buildKind = getBuildKind(manifest)
  // `bundle` (self-contained) is accepted by the manifest parser but not yet
  // implemented; fail loudly rather than silently producing a plain library.
  // `aot` is handled before `buildProject` is called (in `cmdBuild` and
  // `buildReleaseProject`); here it is treated as a normal managed build
  // (the staging DLL step).  Only meaningful for the Dotnet target
  // (Jvm treats `kind` as a no-op).
  match target {
    case Emitter.Dotnet -> {
      if buildKind == "bundle" {
        printErr(
          mfPath +
            ": [build] kind = \"bundle\" (self-contained) is not yet implemented; use \"exe\" for a framework-dependent launcher or \"lib\" for a managed DLL"
        )
        return 1
      }
    }
    case Emitter.Jvm -> ()
    case Emitter.Native -> ()
  }
  val outPath = match explicitOut {
    case Some(o) -> o
    case None -> {
      val ext = if shapeArgBase(wasmShape) == "module" or shapeArgBase(wasmShape) == "component" {
        ".wasm"
      } else if shapeArgBase(wasmShape) == "plugin" {
        nativePluginLibraryExt(nativeTriple)
      } else {
        match target {
          case Emitter.Native -> nativeOutputExt(nativeTriple)
          case _ -> outputExt(target, buildKind)
        }
      }
      val stem = match proj.outputAssembly { case Some(s) -> s; case None -> proj.name + ext }
      Path.join(Path.join(mfDir, "bin"), stem)
    }
  }

  val outDir = Path.dirname(outPath)
  match File.createDir(outDir) {
    case Ok(_) -> ()
    case Err(e) -> printErr("build: cannot create output dir: " + IOError.message(e))
  }

  if proj.packages.count == 0 {
    printErr(
      "build: " + mfPath +
        " [project.packages] is empty — single-DLL projects require explicit per-package source dirs (auto-discovery not yet wired)"
    )
    return 1
  }

  // Collect each package entry's per-file sources.  Each entry may be a
  // single .l file or a directory of .l files; `Emitter.emitProject` merges
  // a multi-file package into one compilation unit (single `package` line,
  // union of import preambles, header-stripped bodies — #2575).
  //
  // A `test_only = true` entry (#6579) is skipped here — it never ships in
  // this production whole-project bundle — but is still resolvable by
  // `collectImportedOwnPackages`/`cli_test.l`'s `libPkgs`, both of which scan
  // `proj.packages` directly rather than this filtered `pkgs` list, so a
  // shared test-only fixture stays importable from `[project.tests]`/a
  // manifest-local single-file build without ever reaching this bundle.
  val pkgs: List[Emitter.ProjectPackage] = newList()
  var hadFatal = false
  // Build the manifest's source generators before any source is read: each
  // file's @generate directives run as it is read (docs/40 §4.2, D150).
  val gens = resolveGenerators(manifest, mfPath)
  var pi = 0
  while pi < proj.packages.count {
    val pkgEntry = proj.packages[pi]
    if not pkgEntry.testOnly {
      match readProjectPackageSources(pkgEntry, proj, mfDir, mfPath, Some(value = manifest), gens, isJvmTarget(target)) {
        case Some(pkgRead) -> {
          if pkgRead.sources.count > 0 {
            pkgs.add(
              Emitter.ProjectPackage(
                name = pkgEntry.name,
                sources = pkgRead.sources,
                paths = pkgRead.paths,
                nameFromManifest = true
              )
            )
          }
        }
        case None -> {
          hadFatal = true
        }
      }
    }
    pi += 1
  }

  if hadFatal {
    return 1
  }

  // Resolve all dependencies (workspace, path, and NuGet-as-Lyric-package) to
  // DLL paths and collect their source packages for cross-package aspect
  // template resolution (#3498).  `resolveManifestDependencies`
  // (cli/workspace_builder.l, D123) is shared with `buildOneNative`'s
  // single-file synthetic project request.  Every failure it reports is
  // fatal here: an unbuilt or unreadable local `path` dep has already printed
  // its actionable message, and compiling on only buried it under a
  // downstream unresolved-call error (#8574).
  // `preResolvedDeps` (#5786) skips this resolution — and the workspace
  // rebuild it triggers — when the caller already ran it.
  val resolved = match preResolvedDeps {
    case Some(r) -> r
    case None -> resolveManifestDependencies(
      manifest,
      mfPath,
      target,
      cliFeatures,
      noDefaultFeatures,
      depRequirements
    )
  }
  if resolved.hadWorkspaceError or resolved.hadUnsupportedDep or resolved.hadUnbuiltLocalDep {
    return 1
  }
  val restoredDlls = resolved.restoredDlls
  val depTemplatePkgsList = resolved.depTemplateSrcs
  val nugetThirdPartyPaths = resolved.nugetThirdPartyPaths
  val nativeAssetPaths = resolved.nativeAssetPaths

  // `[layers]` (docs/65 §5, D149), checked on the project's own packages
  // before the JVM path below folds dependency sources into `pkgs`.
  val layered = match checkProjectLayers(manifest, mfPath, pkgs, depTemplatePkgsList, restoredDlls, target, activeFeatures, mfDeclared) {
    case Some(l) -> l
    case None -> return 1
  }
  while pkgs.count > 0 {
    pkgs.removeAt(pkgs.count - 1)
  }
  for lp in layered {
    pkgs.add(lp)
  }

  // `--prove` / `[build] prove = true` (docs/70 §10.3, D1187): prove the project's own packages before they are
  // built, so each package interface records which of its functions are Proven.
  if proveRequested(manifest) {
    match proveProjectForBuild(mfPath, pkgs, ProveBuild(target = target, cliFeatures = cliFeatures, noDefaultFeatures = noDefaultFeatures, allFeatures = allFeatures, defines = cliDefines)) {
      case Some(proved) -> {
        while pkgs.count > 0 {
          pkgs.removeAt(pkgs.count - 1)
        }
        for pp in proved {
          pkgs.add(pp)
        }
      }
      case None -> return 1
    }
  }

  // On Jvm, a workspace/path dependency's own packages must ride the same
  // bundled compile as `pkgs`: `resolveManifestDependencies` never populates
  // `restoredDllPaths` for a workspace/path/NuGet-Lyric dependency on Jvm
  // (#6697 — the dep's own `bin/*.dll` is always an MSIL PE, never a JVM
  // JAR, so it would crash `emitProjectJvmInProcess`'s restored-dep JAR
  // loader; that loader is real infrastructure for a genuinely pre-compiled
  // JVM producer JAR, #3094, just never fed one by this CLI path), so only
  // `depTemplateSrcs` (aspect/wire templates, not full declarations) carries
  // anything here — without this, a `--target jvm` build of a workspace-dep consumer saw
  // every cross-package symbol from the dep as unknown even though the
  // identical `--target dotnet` build passed via the restored-DLL path
  // (#6136). Harmless duplication on Dotnet is avoided by gating on target:
  // there, the dep is already resolved through `restoredDlls`, and compiling
  // its source a second time into the SAME bundle would double-declare it.
  // Native folds them the same way: it has no restored-binary concept, and a
  // Lyric dependency's source is always local (#7833).
  if compilesDepsFromSource(target) {
    var jdpi = 0
    while jdpi < depTemplatePkgsList.count {
      pkgs.add(depTemplatePkgsList[jdpi])
      jdpi += 1
    }
  }

  // The assembly's identity is the manifest's, whatever `-o` names the file: a consumer resolves a dependency
  // by `output_assembly` (or the project name), so `-o other.dll` moves the file and leaves its name (D1531, #9342).
  // A directory in `output_assembly` places the file and is no part of the name: `bin/X.dll` is the assembly `X`.
  val asmName = match proj.outputAssembly { case Some(s) -> stemOf(Path.basename(s), 4); case None -> proj.name }
  val contractsEnabled = match manifest.contracts { case Some(cs) -> cs.enabled; case None -> true }
  val projReq = Emitter.EmitProjectRequest(
    packages = pkgs,
    assemblyName = asmName,
    outputPath = outPath,
    target = target,
    restoredDllPaths = restoredDlls,
    activeFeatures = activeFeatures,
    declaredFeatures = mfDeclared,
    packageVersion = match packageVersionOverride {
      case Some(v) -> v
      case None -> manifest.packageSection.version
    },
    depTemplateSrcs = depTemplatePkgsList,
    nugetAssemblyPaths = nugetThirdPartyPaths,
    // Layer manifest `[build.define]` beneath CLI `--define`s (docs/60 §3.1):
    // CLI wins over a manifest define of the same key, both over the well-known
    // `version` fallback the bridges prepend (decodeDefines is last-wins).
    defines = BD.withManifestDefines(Mf.getManifestBuildDefines(manifest), cliDefines),
    packageFeatures = resolved.depPackageFeatures,
    contractsEnabled = contractsEnabled
  )

  // For JVM builds, inject Maven classpath into LYRIC_FFI_JARS so the JVM
  // auto-FFI resolver can locate downloaded Maven JARs at compile time, via
  // the shared `injectMavenClasspathForJvm` (cli/workspace_builder.l,
  // D123) — also used by `buildOneNative`'s single-file synthetic project
  // request.  The `:` separator is the POSIX path-list separator; Windows
  // drive-letter ambiguity is a known gap tracked in #2214 (both sides
  // fixed together).
  //
  // The original LYRIC_FFI_JARS value is restored immediately after emitProject
  // returns so that multi-package builds do not accumulate stale entries (#3554).
  // `mavenJarColonSep` is reused below to write `module-path.txt` without
  // re-reading the file (#3555).
  var mavenJarColonSep = ""
  var savedFfiJars: Option[String] = None
  match target {
    case Emitter.Native -> ()
    case Emitter.Jvm -> {
      val injection = injectMavenClasspathForJvm(mfDir, manifest)
      mavenJarColonSep = injection.classpathColonSep
      savedFfiJars = injection.savedFfiJars
    }
    case Emitter.Dotnet -> ()
  }

  // `--target native` project builds (#6809): resolve the project's own
  // `[project.packages]` — already collected into `pkgs` above, in manifest
  // declaration order — through the native bridge directly, bypassing
  // `EmitProjectRequest`/`Emitter.emitProject` (which native does not
  // implement — see its own doc comment) since native carries no
  // restored-DLL axis that record was designed for (defines and
  // `[features]`/`@cfg` gating ARE threaded through, via `projReq.defines`/
  // `activeFeatures`/`mfDeclared` below — #6818). `nativeTriple`/`nativeOpt`
  // (non-empty) override the manifest's own `[native]` table triple/opt_level,
  // matching `buildOneNativeWithFeatures`'s single-file precedence rule
  // (#6815 item 2) — `extra_libs` stays manifest-only, same as the
  // single-file path.
  var isNativeTarget = false
  match target {
    case Emitter.Native -> {
      isNativeTarget = true
    }
    case _ -> ()
  }
  var effTriple = nativeTriple
  var effOpt = nativeOpt
  val effLibs: List[String] = newList()
  var nativeLibPlan = emptyNativeLinkPlan()
  var nativeApp: Option[Mf.NativeApp] = None
  var manifestLto = false
  var wasmVersion = projReq.packageVersion
  var wasmWorld = ""
  var wasmStack = 0
  var satelliteDirs: List[String] = newList()
  // The manifest whose `[npm]` rows install, the published libraries' included.
  var npmManifest = manifest
  if isNativeTarget {
    match manifest.native {
      case Some(nc) -> {
        if effTriple == "" {
          effTriple = nc.triple
        }
        if effOpt == "" {
          effOpt = nc.optLevel
        }
        for lib in nc.extraLibs {
          effLibs.add(lib)
        }
        wasmVersion = effectiveWasmVersion(projReq.packageVersion, nc.wasmVersion)
        wasmWorld = nc.wasmWorld
        wasmStack = nc.wasmStack
        nativeApp = macAppFor(Some(value = nc), effTriple)
        manifestLto = nc.lto
      }
      case None -> ()
    }
    // The satellites of published libraries (docs/76 §8.2).
    val wsCtxOpt = Ws.findWorkspaceRoot(mfDir)
    val lockFile = lockFileOf(mfDir, wsCtxOpt)
    var satelliteLibs: List[NativeLibDecl] = newList()
    // A source dependency's published libraries link like the manifest's own.
    val linked = match withSourceRegistryDeps(manifest, mfDir) {
      case Ok(m) -> m
      case Err(why) -> {
        printErr(mfPath + ": " + why)
        return 1
      }
    }
    if hasSatelliteDeps(linked, lockFile) {
      if shapeArgBase(wasmShape).length > 0 and shapeArgBase(wasmShape) != "module" {
        printErr(mfPath + ": " + shapedSatelliteError(shapeArgBase(wasmShape), satelliteDepNames(linked, lockFile)))
        return 1
      }
      val triple = if effTriple.length > 0 {
        LlvmBridge.satelliteTripleFor(effTriple)
      } else {
        LlvmBridge.hostSatelliteTriple()
      }
      val release = stringListContains(cliDefines, "build_profile=release")
      val satelliteBuild = SatelliteBuild(
        triple = triple,
        profile = if release { "release" } else { "debug" },
        releaseContracts = if release and stringListContains(cliDefines, "release_contracts=full") {
          "full"
        } else {
          ""
        },
        contracts = match manifest.contracts { case Some(cs) -> cs.enabled; case None -> true },
        cliFeatures = cliFeatures,
        noDefaultFeatures = noDefaultFeatures,
        requirements = resolved.requirements
      )
      val link = match prepareSatellites(linked, lockFile, satelliteBuild) {
        case Ok(l) -> l
        case Err(why) -> {
          printErr(mfPath + ": " + why)
          return 1
        }
      }
      for name in link.packages {
        pkgs.add(prebuiltProjectPackage(name))
      }
      satelliteDirs = link.dirs
      satelliteLibs = link.libDecls
      npmManifest = match withLibraryNpm(manifest, linked) {
        case Ok(m) -> m
        case Err(why) -> {
          printErr(mfPath + ": " + why)
          return 1
        }
      }
    }
    // The project's own `[native.libs]` first, then its dependencies': a library
    // named twice resolves from the first declaration (D191).
    val libDecls = nativeLibDeclsOf(manifest, mfDir)
    for d in resolved.nativeLibs {
      libDecls.add(d)
    }
    for d in satelliteLibs {
      libDecls.add(d)
    }
    val libPlan = resolveNativeLibs(libDecls, effTriple)
    if libPlan.errors.count > 0 {
      for e in libPlan.errors {
        printErr(mfPath + ": " + e)
      }
      return 1
    }
    for a in libPlan.args {
      effLibs.add(a)
    }
    nativeLibPlan = libPlan
  }

  if isNativeTarget and Str.startsWith(effTriple, "wasm32") {
    if not noRestore and npmRestoreNeeded(npmManifest, mfDir) {
      Console.println("build: installing NPM packages ([npm] changed or not installed) ...")
      val npmRc = restoreNpmPackages(npmManifest, mfDir)
      if npmRc != 0 {
        printErr("build: NPM restore failed")
        return npmRc
      }
    }
    val npmSources: List[String] = newList()
    for pkg in pkgs {
      for src in pkg.sources {
        npmSources.add(src)
      }
    }
    val npmProblems = npmUndeclaredImports(manifest.npm, npmSources)
    for p in checkNpmShims(manifest, mfDir) {
      npmProblems.add(p)
    }
    if npmProblems.count > 0 {
      for p in npmProblems {
        printErr(p)
      }
      printErr(mfPath + ": project build failed")
      return 1
    }
  }

  // The bridge links the packages with no sources from these directories (docs/76 N-P1).
  val previousPrebuilt = Environment.getVarOrDefault("LYRIC_NATIVE_PREBUILT_DIR", "")
  if satelliteDirs.count > 0 {
    Environment.setVar("LYRIC_NATIVE_PREBUILT_DIR", withPrebuiltDirs(previousPrebuilt, satelliteDirs))
  }
  val previousLto = Environment.getVarOrDefault("LYRIC_NATIVE_LTO", "")
  if manifestLto {
    Environment.setVar("LYRIC_NATIVE_LTO", "1")
  }

  val result = if isNativeTarget {
    Emitter.emitNativeProjectWithShape(
      pkgs,
      outPath,
      effTriple,
      effOpt,
      effLibs,
      projReq.defines,
      activeFeatures,
      mfDeclared,
      projReq.packageVersion,
      projReq.contractsEnabled,
      resolved.depPackageFeatures,
      shapeSpec(wasmShape, wasmVersion, wasmWorld, wasmStack)
    )
  } else {
    Emitter.emitProject(projReq)
  }

  Environment.setVar("LYRIC_NATIVE_LTO", previousLto)
  // Restore LYRIC_FFI_JARS immediately — before any early return — so
  // subsequent buildProject calls in the same process start clean (#3554).
  restoreMavenClasspath(savedFfiJars)
  if satelliteDirs.count > 0 {
    Environment.setVar("LYRIC_NATIVE_PREBUILT_DIR", previousPrebuilt)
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
    printErr(mfPath + ": project build failed")
    return 1
  }
  // The file actually written: a Windows native build adds `.exe` (D205).
  val builtPath = match result.outputPath {
    case Some(p) -> if isNativeTarget { p } else { outPath }
    case None -> outPath
  }

  match target {
    case Emitter.Dotnet -> {
      writeRuntimeConfig(outPath)
      // Co-locate the stdlib bundle, restored (workspace/path/Lyric-package
      // NuGet) dependencies, and genuine third-party NuGet assemblies beside
      // the output DLL so `dotnet exec` resolves them.  Unconditional on
      // `buildKind` — a `kind = "lib"` project build is still what `lyric run`
      // executes directly via `dotnet exec` (there is no requirement to opt
      // into `kind = "exe"` first), so it needs the exact same runtime
      // dependencies present as an apphost-launched build (#5066).
      copyRuntimeDepsBeside(outPath, findCompiledLibDir())
      copyRestoredDepDlls(outPath, restoredDlls)
      copyNugetAssembliesBeside(outPath, nugetThirdPartyPaths)
      copyNugetNativeAssetsBeside(outPath, nativeAssetPaths)
      // `kind = "exe"`: emit a native apphost launcher beside the managed DLL
      // so the program runs directly (`./<name>`) without a `dotnet` prefix.
      if buildKind == "exe" {
        match AppHost.emitAppHost(outPath) {
          case Ok(launcherPath) -> Console.println("  launcher: " + launcherPath)
          case Err(m) -> {
            printErr("build: apphost emission failed: " + m)
            return 1
          }
        }
      }
    }
    case Emitter.Jvm -> {
      // Always written (even empty) so `$(cat bin/module-path.txt)` (book
      // ch14) never hits a missing-file shell error — only its *contents*
      // depend on whether Maven deps were declared and restored (#3559).
      val mpPath = Path.join(outDir, "module-path.txt")
      match File.writeText(mpPath, mavenJarColonSep) {
        case Err(e) -> printErr("build: warning: cannot write " + mpPath + ": " + IOError.message(e))
        case Ok(_) -> ()
      }
    }
    // A native build produces a self-contained executable directly (no
    // runtimeconfig.json / module-path.txt companion artifact needed); the
    // shared libraries it links ship beside it.
    case Emitter.Native -> {
      val bundleErrors = bundleNativeLibs(nativeLibPlan, outPath)
      if bundleErrors.count > 0 {
        for e in bundleErrors {
          printErr("build: " + e)
        }
        return 1
      }
      match nativeApp {
        case Some(app) -> match assembleMacApp(app, nativeLibPlan, builtPath) {
          case Ok(bundlePath) -> Console.println("built " + bundlePath)
          case Err(msg) -> {
            printErr("build: " + msg)
            return 1
          }
        }
        case None -> ()
      }
    }
  }
  val elapsedMs = Time.totalMillis(Time.since(Time.now(), buildStart))
  Console.println(
    "built " + builtPath + " (" + toString(pkgs.count) + " package(s), " + Format.formatFixed(elapsedMs, 0) + "ms)"
  )
  0
}

// Compute the default output artifact path for a project build (no explicit -o).
// Mirrors the extension logic in buildProject so runProjectOnce finds the file.
// `buildKind` comes from the manifest's [build] section, default "lib".
func projectBinOutputPath(
  mfDir: in String,
  proj: in Mf.ProjectSection,
  target: in Emitter.CompileTarget,
  buildKind: in String,
): String {
  val ext = outputExt(target, buildKind)
  val stem = match proj.outputAssembly { case Some(s) -> s; case None -> proj.name + ext }
  val path = Path.join(Path.join(mfDir, "bin"), stem)
  match target {
    // The native build names its executable this way, so an `output_assembly`
    // without `.exe` still gets one on Windows.
    case Emitter.Native -> Emitter.nativeExecutableOutputPath(path, "")
    case _ -> path
  }
}

// Collect all .l source file paths from [project.packages] in a lyric.toml.
// Returns (paths, hadFatal). A file entry yields itself; a directory entry yields
// all .l files under it, sorted deterministically.
func collectProjectSourcePaths(mfPath: in String): (List[String], Bool) {
  val paths: List[String] = newList()
  val mfText = match File.readText(mfPath) {
    case Ok(text) -> text
    case Err(e) -> {
      printErr("cannot read manifest: " + IOError.message(e))
      return (paths, true)
    }
  }
  val manifest = match Mf.parseManifest(mfText, mfPath) {
    case Ok(m) -> m
    case Err(e) -> {
      printErr("cannot parse manifest: " + Mf.ManifestError.message(e))
      return (paths, true)
    }
  }
  val proj = match manifest.project {
    case Some(p) -> p
    case None -> {
      printErr(mfPath + " has no [project] section")
      return (paths, true)
    }
  }
  val mfDir = Path.dirname(mfPath)
  var hadFatal = false
  var pi = 0
  while pi < proj.packages.count {
    val pkgEntry = proj.packages[pi]
    val entryFiles = Disc.projectEntryFiles(pkgEntry, mfDir, proj)
    for problem in entryFiles.problems.toArray() {
      printErr("package '" + pkgEntry.name + "': " + problem)
      hadFatal = true
    }
    // An explicit file is checked for existence, for parity with the
    // directory form (silently watching a non-existent file wastes an
    // LSP/watch handle and gives no diagnostic — #4526).
    for f in entryFiles.paths.toArray() {
      if pkgEntry.paths.count == 0 or File.fileExists(f) {
        paths.add(f)
      } else {
        printErr("package '" + pkgEntry.name + "': path not found: " + f)
        hadFatal = true
      }
    }
    pi += 1
  };
  (paths, hadFatal)
}
