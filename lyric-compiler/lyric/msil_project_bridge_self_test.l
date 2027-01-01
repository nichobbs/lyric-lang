//! msil_project_bridge_self_test.l — end-to-end tests for the self-hosted
//! multi-package MSIL bridge (`Msil.Bridge.compileProjectToMsil` /
//! `compileProjectToMsilWithFeatures`).
//!
//! Each test bundles multiple Lyric packages into one PE via the in-process
//! self-hosted pipeline, runs the produced DLL via `dotnet exec`, and
//! asserts on stdout.  Covers Phases 1–3 of the multi-package bridge:
//! independent bundles (Phase 1), cross-package function calls (Phase 2),
//! cross-package record and union round-trips (Phase 3), cross-package
//! module-level `pub val` reads (Public backing field), and
//! cfg-erasure diagnostics (F0012/F0013).
//!
//! Placed in `lyric-compiler/lyric/` (not `lyric-stdlib/tests/`) so it
//! can import `Msil.Bridge` without overflowing the F# bootstrap emitter's
//! transitive-closure limit.  `lyric test` resolves the compiler-package
//! imports from pre-compiled stage-1 bundle DLLs via
//! `Emitter.compilerClosureDllPaths`, so no `LYRIC_LOAD_COMPILER=1`
//! recompile is needed.
//!
//! Run in CI via:
//!   lyric test lyric-compiler/lyric/msil_project_bridge_self_test.l
@test_module
package Lyric.MsilProjectBridgeSelfTest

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
import Lyric.Parser
import Lyric.TypeChecker
import Msil.Bridge
import Msil.MetadataReader as Mdr
import Lyric.Emitter as Emitter
import Lyric.DotnetTarget as DT

// ─── Helpers ────────────────────────────────────────────────────────────────
func tempBase(): String {
  Environment.getVarOrDefault("TMPDIR", Environment.getVarOrDefault("TEMP", Environment.getVarOrDefault("TMP", "/tmp")))
}

func freshTempDir(label: in String): String {
  val root = Path.join(tempBase(), "lyric-msil-proj-" + label + "-" + uuidToString(newUuid()))
  match File.createDir(root) {
    case Ok(_) -> ()
    case Err(e) -> panic("cannot create temp dir " + root + ": " + IOError.message(e))
  }
  root
}

func runtimeConfigJson(): String {
  DT.runtimeConfigJson("")
}

func writeRuntimeConfig(dllPath: in String): Unit {
  val dir = Path.dirname(dllPath)
  val base = Path.basename(dllPath)
  val stem = if base.endsWith(".dll") { base.substring(0, base.length - 4) } else { base }
  val cfgPath = Path.join(dir, stem + ".runtimeconfig.json")
  match File.writeText(cfgPath, runtimeConfigJson()) {
    case Ok(_) -> ()
    case Err(_) -> ()
  }
}

func cleanup(dir: in String): Unit {
  match File.deleteDirRecursive(dir) {
    case Ok(_) -> ()
    case Err(_) -> ()
  }
}

func mkPkg(name: in String, source: in String): ProjectPackagePayload {
  ProjectPackagePayload(name = name, sources = [source])
}

func compileAndRun(
  label: in String, packages: in List[ProjectPackagePayload], assemblyName: in String
): Capture.CaptureResult {
  val dir = freshTempDir(label)
  val dllPath = Path.join(dir, assemblyName + ".dll")
  val stdlibSources: List[String] = newList()
  val ok = compileProjectToMsil(packages, assemblyName, dllPath, stdlibSources)
  if not ok {
    cleanup(dir)
    panic(label + ": compileProjectToMsil returned false")
  }
  writeRuntimeConfig(dllPath)
  val args: List[String] = newList()
  args.add("exec")
  args.add(dllPath)
  val result = Capture.runCaptureWithDiagnostics("dotnet", args, "")
  cleanup(dir)
  result
}

func compileAndGetSucceeded(
  label: in String,
  packages: in List[ProjectPackagePayload],
  assemblyName: in String,
  active: in List[String],
  declared: in List[String],
): Bool {
  val dir = freshTempDir(label)
  val dllPath = Path.join(dir, assemblyName + ".dll")
  val stdlibSources: List[String] = newList()
  val ok = compileProjectToMsilWithFeatures(packages, assemblyName, dllPath, stdlibSources, active, declared)
  cleanup(dir)
  ok
}

// Like `compileAndRun` but populates stdlib sources so user packages may
// reference stdlib types (List, Map, Option, etc.) in their signatures.
// Copies compiled stdlib DLLs beside the output so `dotnet exec` can resolve
// the cross-assembly references that `registerStdlibArtifactTokens` emits.
// Used by regression tests that exercise stdlib-typed generic functions.
func compileAndRunWithStdlib(
  label: in String, packages: in List[ProjectPackagePayload], assemblyName: in String
): Capture.CaptureResult {
  val dir = freshTempDir(label)
  val dllPath = Path.join(dir, assemblyName + ".dll")
  val stdlibSources = Emitter.findStdlibSources()
  val ok = compileProjectToMsil(packages, assemblyName, dllPath, stdlibSources)
  if not ok {
    cleanup(dir)
    panic(label + ": compileProjectToMsil returned false")
  }
  val libDir = Emitter.findCompiledStdlibDir()
  Emitter.copyStdlibDllsBeside(dllPath, libDir)
  writeRuntimeConfig(dllPath)
  val args: List[String] = newList()
  args.add("exec")
  args.add(dllPath)
  val result = Capture.runCaptureWithDiagnostics("dotnet", args, "")
  cleanup(dir)
  result
}

// ─── Phase 1: independent-package bundles ────────────────────────────────────
// Two independent packages bundle into one PE.  Pins the row-numbering
// refactor: package B's `addPackageTokens` resumes from where package A
// left off.
test "two independent packages bundle" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(mkPkg("TwoIndep.Lib", "package TwoIndep.Lib\n" + "\n" + "pub func doubled(x: in Int): Int { x + x }\n"))
  packages.add(
    mkPkg("TwoIndep.App", "package TwoIndep.App\n" + "\n" + "func main(): Unit {\n" + "  println(7)\n" + "}\n")
  )
  val result = compileAndRun("two-indep", packages, "TwoIndep")
  assertEqualInt(result.exitCode, 0, "two_independent_packages_bundle: exit 0 expected (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "7", "two_independent_packages_bundle: stdout matches expected")
}

// `println(char)` must print the glyph via Console.WriteLine(char) — JVM
// parity (docs/59 §3 F5).  It used to route through the WriteLine(int32)
// token, printing the char's integer code (65 for 'A') while interpolation
// (`"${c}"` boxes the Char and ToStrings it) printed the glyph — internally
// inconsistent; the third line pins that both surfaces now agree.
test "println of a Char prints the glyph, not the integer code" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "CharPrint.App",
      "package CharPrint.App\n" + "\n" + "func main(): Unit {\n" + "  println('A')\n" + "  val c: Char = 'z'\n" +
        "  println(c)\n" +
        "  println(\"<\${c}>\")\n" +
        "}\n"
    )
  )
  val result = compileAndRun("charprint", packages, "CharPrint")
  assertEqualInt(result.exitCode, 0, "char_println_glyph: exit 0 (stderr=" + result.stderr + ")")
  val lines = Str.split(Str.trim(result.stdout), "\n")
  assertEqualInt(lines.length, 3, "char_println_glyph: three output lines")
  assertEqual(lines[0], "A", "char_println_glyph: println('A') prints A")
  assertEqual(lines[1], "z", "char_println_glyph: println(c) prints z")
  assertEqual(lines[2], "<z>", "char_println_glyph: interpolation agrees with println(char)")
}

// First package contributes a record + func, the second is a plain
// `main`-bearing program.  Pins that pkg B's func tokens land at the
// correct MethodDef row after pkg A's record ctor row.
test "first package with record does not disturb second" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "RowOffset.A",
      "package RowOffset.A\n" + "\n" + "pub record Point { x: Int }\n" + "\n" + "pub func makeOne(): Int { 1 }\n"
    )
  )
  packages.add(
    mkPkg("RowOffset.B", "package RowOffset.B\n" + "\n" + "func main(): Unit {\n" + "  println(42)\n" + "}\n")
  )
  val result = compileAndRun("rowoffset", packages, "RowOffset")
  assertEqualInt(
    result.exitCode,
    0,
    "first_package_with_record_does_not_disturb_second: exit 0 (stderr=" + result.stderr + ")"
  )
  assertEqual(
    Str.trim(result.stdout),
    "42",
    "first_package_with_record_does_not_disturb_second: stdout matches expected"
  )
}

// ─── Phase 2: cross-package function calls ────────────────────────────────────
// Cross-package FUNCTION call.  Consumer imports the library and calls
// its pub func by simple name.
test "cross-package qualified call" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(mkPkg("XPkgCall.Lib", "package XPkgCall.Lib\n" + "\n" + "pub func doubled(x: in Int): Int { x + x }\n"))
  packages.add(
    mkPkg(
      "XPkgCall.App",
      "package XPkgCall.App\n" + "\n" + "import XPkgCall.Lib\n" + "\n" + "func main(): Unit {\n" +
        "  println(doubled(21))\n" +
        "}\n"
    )
  )
  val result = compileAndRun("xpkgcall", packages, "XPkgCall")
  assertEqualInt(result.exitCode, 0, "cross_package_qualified_call: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "42", "cross_package_qualified_call: stdout matches expected")
}

// Issue #6849: a bare (unqualified) call to a `pub func` reachable only
// TRANSITIVELY through a facade package — the App package imports ONLY the
// Facade package, which re-exports (`pub use`, D311) and uses the Sub
// package, but never re-declares `helper`. Codegen's bare-call resolver
// previously consulted only the current package's own FQN + its DIRECT
// imports (`App` never directly imports `Sub`), so this hit an unresolved-
// callee T0123 panic even though the typechecker's unscoped bundle-wide
// resolution had already accepted the call (#6849 fix: bundle-wide fallback
// mirroring `unionCaseCtorByName`'s existing constructor resolution).
test "bare call to a facade-transitive function resolves bundle-wide" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(mkPkg("XFacade.Sub", "package XFacade.Sub\n" + "\n" + "pub func helper(x: in Int): Int { x }\n"))
  packages.add(
    mkPkg(
      "XFacade.Facade",
      "package XFacade.Facade\n" + "\n" + "pub use XFacade.Sub\n" + "\n" +
        "pub func facadeFn(): Int { XFacade.Sub.helper(0) }\n"
    )
  )
  packages.add(
    mkPkg(
      "XFacade.App",
      "package XFacade.App\n" + "\n" + "import XFacade.Facade\n" + "\n" + "func main(): Unit {\n" +
        "  println(helper(42))\n" +
        "}\n"
    )
  )
  val result = compileAndRun("xfacade", packages, "XFacade")
  assertEqualInt(
    result.exitCode,
    0,
    "bare_call_facade_transitive_resolves_bundle_wide: exit 0 (stderr=" + result.stderr + ")"
  )
  assertEqual(
    Str.trim(result.stdout),
    "42",
    "bare_call_facade_transitive_resolves_bundle_wide: stdout matches expected"
  )
}

// Two packages the app reaches only transitively (through `XMulti.Facade`'s
// re-exports) both declare a `pub helper`: a bare `helper(...)` is
// ambiguous, T0123, like two direct imports (docs/01 §9.2, D311, #7556).
// Before that rule the call compiled and codegen picked a declarer by
// registration order.
test "bare call with two transitively reached declarers is T0123" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(mkPkg("XMulti.SubA", "package XMulti.SubA\n" + "\n" + "pub func helper(x: in Int): Int { x }\n"))
  packages.add(mkPkg("XMulti.SubB", "package XMulti.SubB\n" + "\n" + "pub func helper(x: in Int): Int { x }\n"))
  packages.add(
    mkPkg(
      "XMulti.Facade",
      "package XMulti.Facade\n" + "\n" + "pub use XMulti.SubA\n" + "pub use XMulti.SubB\n" + "\n" +
        "pub func facadeFn(): Int { XMulti.SubA.helper(0) + XMulti.SubB.helper(0) }\n"
    )
  )
  packages.add(
    mkPkg(
      "XMulti.App",
      "package XMulti.App\n" + "\n" + "import XMulti.Facade\n" + "\n" + "func main(): Unit {\n" +
        "  println(helper(42))\n" +
        "}\n"
    )
  )
  val noFeatures: List[String] = newList()
  assertTrue(
    not compileAndGetSucceeded("xmulti", packages, "XMulti", noFeatures, noFeatures),
    "two transitive declarers: the build fails with T0123"
  )
}

// Issue #6851: the bundle-wide fallback must NEVER select a package-private
// function in an unrelated, unimported package. `XPriv.Priv` (registered
// FIRST) declares a package-private `func helper` returning -999; `XPriv.Sub`
// declares the legitimate `pub func helper` returning its argument; the app
// imports only the facade that re-exports `Sub`, and calls `helper` bare. The
// package-private declarer is not `pub`/`internal`, so it must be excluded
// from the old bundle-wide name map at seeding — leaving `Sub.helper` the only
// candidate, so the call resolves to it (stdout 42), never to the private
// -999. Without the visibility filter, the private declarer (seeded first)
// would win codegen's `candidates[0]` tie-break and the program would print
// -999 — a silent cross-package privacy bypass the type checker's own T0097
// gate would have rejected. Stronger than the #4424 first-vs-last-registered
// imprecision (which is between equally-legal `pub` candidates): here the
// excluded candidate was never a legal target at all.
test "bundle-wide fallback never selects a package-private function (#6851)" {
  val packages: List[ProjectPackagePayload] = newList()
  // Registered FIRST so it would win a visibility-blind candidates[0] tie-break.
  packages.add(mkPkg("XPriv.Priv", "package XPriv.Priv\n" + "\n" + "func helper(x: in Int): Int { 0 - 999 }\n"))
  packages.add(mkPkg("XPriv.Sub", "package XPriv.Sub\n" + "\n" + "pub func helper(x: in Int): Int { x }\n"))
  packages.add(
    mkPkg(
      "XPriv.Facade",
      "package XPriv.Facade\n" + "\n" + "pub use XPriv.Sub\n" + "\n" +
        "pub func facadeFn(): Int { XPriv.Sub.helper(0) }\n"
    )
  )
  packages.add(
    mkPkg(
      "XPriv.App",
      "package XPriv.App\n" + "\n" + "import XPriv.Facade\n" + "\n" + "func main(): Unit {\n" +
        "  println(helper(42))\n" +
        "}\n"
    )
  )
  val result = compileAndRun("xpriv", packages, "XPriv")
  assertEqualInt(result.exitCode, 0, "bare_call_skips_package_private: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "42", "bare_call_skips_package_private: resolves pub target, not private -999")
}

// D336: a bare call binds to the function the checker resolved it to, not to
// whichever candidate the bundle-wide name search ranks first.  `XSite.Priv`
// is imported first and declares a package-private `pick` (it is not visible
// to `XSite.App`) beside a `pub` caller of it; `XSite.Pub` declares the `pub`
// `pick` the call means.  Both imports are whole, so the name search sees two
// candidates and cannot tell which of them the file may use.
test "a bare call binds to the checker's callee, not a same-named private function (D336)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "XSite.Priv",
      "package XSite.Priv\n" + "\n" + "func pick(x: in Int): Int { x + 100 }\n" + "\n" +
        "pub func other(x: in Int): Int { pick(x) }\n"
    )
  )
  packages.add(mkPkg("XSite.Pub", "package XSite.Pub\n" + "\n" + "pub func pick(x: in Int): Int { x + 1 }\n"))
  packages.add(
    mkPkg(
      "XSite.App",
      "package XSite.App\n" + "\n" + "import XSite.Priv\n" + "import XSite.Pub\n" + "\n" + "func main(): Unit {\n" +
        "  println(pick(1))\n" +
        "  println(other(1))\n" +
        "}\n"
    )
  )
  val result = compileAndRun("xsite", packages, "XSite")
  assertEqualInt(result.exitCode, 0, "site_callee: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "2\n101", "site_callee: pick is the pub one, other reaches its own private pick")
}

// D336: a call through an import alias (`P.pick`) binds to the function the
// checker resolved it to, the declaring package's `pub` one, though another
// whole import declares a package-private function of the same name.
test "an aliased package-qualified call binds to the checker's callee (D336)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "XQual.Priv",
      "package XQual.Priv\n" + "\n" + "func pick(x: in Int): Int { x + 100 }\n" + "\n" +
        "pub func other(x: in Int): Int { pick(x) }\n"
    )
  )
  packages.add(mkPkg("XQual.Pub", "package XQual.Pub\n" + "\n" + "pub func pick(x: in Int): Int { x + 1 }\n"))
  packages.add(
    mkPkg(
      "XQual.App",
      "package XQual.App\n" + "\n" + "import XQual.Priv\n" + "import XQual.Pub as P\n" + "\n" + "func main(): Unit {\n" +
        "  println(P.pick(1))\n" +
        "  println(other(1))\n" +
        "}\n"
    )
  )
  val result = compileAndRun("xqual", packages, "XQual")
  assertEqualInt(result.exitCode, 0, "aliased_site_callee: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(
    Str.trim(result.stdout),
    "2\n101",
    "aliased_site_callee: P.pick is the pub one, other reaches its own private pick"
  )
}

// D336: a call Mono renamed to a specialisation (`tag` to `tag__Int`) keeps
// the checker's callee.  `XSpec.Priv` is imported first and declares a
// package-private generic `tag` (not visible to `XSpec.App`) beside a `pub`
// caller of it; `XSpec.Pub` declares the `pub` generic `tag` the call means.
test "a specialised generic call binds to the checker's callee, not a same-named private generic (D336)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "XSpec.Priv",
      "package XSpec.Priv\n" + "\n" + "func tag[T](x: in T): String { \"priv\" }\n" + "\n" +
        "pub func other(): String { tag(1) }\n"
    )
  )
  packages.add(mkPkg("XSpec.Pub", "package XSpec.Pub\n" + "\n" + "pub func tag[T](x: in T): String { \"pub\" }\n"))
  packages.add(
    mkPkg(
      "XSpec.App",
      "package XSpec.App\n" + "\n" + "import XSpec.Priv\n" + "import XSpec.Pub\n" + "\n" + "func main(): Unit {\n" +
        "  println(tag(1))\n" +
        "  println(other())\n" +
        "}\n"
    )
  )
  val result = compileAndRun("xspec", packages, "XSpec")
  assertEqualInt(result.exitCode, 0, "spec_site_callee: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(
    Str.trim(result.stdout),
    "pub\npriv",
    "spec_site_callee: tag is the pub one, other reaches its own private tag"
  )
}

// D336: `Type.f(x)` binds to the dot-named function the checker resolved it
// to.  `XType.Priv` is imported first and declares its own package-private
// `Box` with a `Box.describe`; `XType.Pub` declares the `pub` `Box` the call
// means.  The import-order search for `Box.describe` finds `XType.Priv`'s
// first; the checker's callee is `XType.Pub`'s.
test "a type-qualified call binds to the checker's dot-named callee (D336)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "XType.Priv",
      "package XType.Priv\n" + "\n" + "record Box { n: Int }\n" + "\n" +
        "func Box.describe(b: in Box): String { \"priv\" }\n" +
        "\n" +
        "pub func other(): String { Box.describe(Box(n = 1)) }\n"
    )
  )
  packages.add(
    mkPkg(
      "XType.Pub",
      "package XType.Pub\n" + "\n" + "pub record Box { n: Int }\n" + "\n" +
        "pub func Box.describe(b: in Box): String { \"pub\" }\n" +
        "\n" +
        "pub func make(): Box { Box(n = 7) }\n"
    )
  )
  packages.add(
    mkPkg(
      "XType.App",
      "package XType.App\n" + "\n" + "import XType.Priv\n" + "import XType.Pub\n" + "\n" + "func main(): Unit {\n" +
        "  println(Box.describe(make()))\n" +
        "  println(other())\n" +
        "}\n"
    )
  )
  val result = compileAndRun("xtype", packages, "XType")
  assertEqualInt(result.exitCode, 0, "type_site_callee: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(
    Str.trim(result.stdout),
    "pub\npriv",
    "type_site_callee: Box.describe is the pub one, other reaches its own private one"
  )
}

// D336: a default expression spliced into another package means the names of
// the package that declares it.  `XDef.Lib.plus` defaults `extra` to a call of
// its own package-private `base`, which the calling package cannot see.
test "a default calling the declaring package's private function is spliced into another package (D336)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "XDef.Lib",
      "package XDef.Lib\n" + "\n" + "func base(): Int { 40 }\n" + "\n" +
        "pub func plus(x: in Int, extra: in Int = base()): Int { x + extra }\n"
    )
  )
  packages.add(
    mkPkg(
      "XDef.App",
      "package XDef.App\n" + "\n" + "import XDef.Lib\n" + "\n" + "func main(): Unit {\n" + "  println(plus(2))\n" +
        "}\n"
    )
  )
  val result = compileAndRun("xdef", packages, "XDef")
  assertEqualInt(result.exitCode, 0, "spliced_default: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "42", "spliced_default: the default calls the declaring package's base()")
}

// Issue #6850 review follow-up: the old bundle-wide search's same-package /
// direct-import tie-break tiers must key on EXACT package identity, not a
// string prefix. `XNest.App.Inner` is a nested SUB-package of the caller
// (`XNest.App`) — a DIFFERENT package whose name merely starts with
// `XNest.App.`. It declares a `pub helper` returning -999; `XNest.Deep`
// declares the intended `pub helper` returning its argument and is registered
// FIRST (so it is `candidates[0]`). `App` imports only `Facade`, which
// re-exports `Deep` and imports `Inner` through an alias, so `helper` is
// `Deep`'s for the type checker (docs/01 §9.2, D311); neither declarer is App's own package or a
// direct import, so the call reached the old bundle-wide search with both
// candidates. A prefix-based
// tier-1 test (`startsWith(cand, "XNest.App.")`) would wrongly classify
// `XNest.App.Inner.helper` as "same package" and emit the -999 call; the exact
// test (`cand == "XNest.App.helper"`) correctly skips it, falling through to
// `candidates[0]` = `XNest.Deep.helper` → 42. Same silent-mis-resolution class
// as #6851/#6852.
test "bundle-wide tie-break keys on exact package identity, not a name prefix (#6850)" {
  val packages: List[ProjectPackagePayload] = newList()
  // Registered FIRST → candidates[0], so the exact-match fix resolves here.
  packages.add(mkPkg("XNest.Deep", "package XNest.Deep\n" + "\n" + "pub func helper(x: in Int): Int { x }\n"))
  packages.add(
    mkPkg("XNest.App.Inner", "package XNest.App.Inner\n" + "\n" + "pub func helper(x: in Int): Int { 0 - 999 }\n")
  )
  packages.add(
    mkPkg(
      "XNest.Facade",
      "package XNest.Facade\n" + "pub use XNest.Deep\n" + "import XNest.App.Inner as Inner\n" + "\n" +
        "pub func facadeFn(): Int { XNest.Deep.helper(0) + Inner.helper(0) }\n"
    )
  )
  packages.add(
    mkPkg(
      "XNest.App",
      "package XNest.App\n" + "import XNest.Facade\n" + "\n" + "func main(): Unit {\n" + "  println(helper(42))\n" +
        "}\n"
    )
  )
  val result = compileAndRun("xnest", packages, "XNest")
  assertEqualInt(result.exitCode, 0, "bundle_tie_break_exact_pkg: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(
    Str.trim(result.stdout),
    "42",
    "bundle_tie_break_exact_pkg: nested sub-package not treated as same package"
  )
}

// Chained cross-package Int calls.
test "cross-package chained Int calls" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "XPkgChain.Lib",
      "package XPkgChain.Lib\n" + "\n" + "pub func triple(x: in Int): Int { x + x + x }\n" + "\n" +
        "pub func addOne(x: in Int): Int { x + 1 }\n"
    )
  )
  packages.add(
    mkPkg(
      "XPkgChain.App",
      "package XPkgChain.App\n" + "\n" + "import XPkgChain.Lib\n" + "\n" + "func main(): Unit {\n" +
        "  println(addOne(triple(13)))\n" +
        "}\n"
    )
  )
  val result = compileAndRun("xpkgchain", packages, "XPkgChain")
  assertEqualInt(result.exitCode, 0, "cross_package_chained_int_calls: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "40", "cross_package_chained_int_calls: stdout matches expected")
}

// #5177: a capturing lambda's synthesized `__Closure_<i>` class is emitted
// via `cctx.lambdaClosureRecordList`, a list shared across every package
// lowered against the same `CodegenCtx` — not from a source-level `Item`
// `addPackageTokens`'s pre-scan can see.  Draining it per-package (the pre-fix
// behaviour) re-emitted every earlier package's closures into each later
// package's own MPackage too (duplicate TypeDefs), and even once
// de-duplicated, positioned each package's closures "in between" packages —
// a position the FieldDef/MethodDef row prediction has no way to account
// for.  Both defects silently shifted every later predicted token (the
// bundle's entry point among them) to whatever real row happened to sit
// there instead — a caller's `call`/`ldsfld` landing on an unrelated method
// or field with a valid-looking signature.  Pins: a function declared AFTER
// the closure-bearing one in the SAME package, and the ENTRY POINT of a
// SECOND package that merely imports the first, both still resolve to the
// right MethodDef row.
test "cross-package closure does not corrupt later tokens or the entry point" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "XPkgClosure.Lib",
      "package XPkgClosure.Lib\n" + "\n" + "pub func addTwice(base: in Int): Int {\n" + "  var acc = base\n" +
        "  val add: Int -> Int = { x: Int -> acc + x }\n" +
        "  add(1) + add(2) + acc\n" +
        "}\n" +
        "\n" +
        "pub func afterClosure(x: in Int): Int { x + 100 }\n"
    )
  )
  packages.add(
    mkPkg(
      "XPkgClosure.App",
      "package XPkgClosure.App\n" + "\n" + "import XPkgClosure.Lib\n" + "\n" + "func main(): Unit {\n" +
        "  println(toString(addTwice(10)) + \",\" + toString(afterClosure(1)))\n" +
        "}\n"
    )
  )
  val result = compileAndRun("xpkgclosure", packages, "XPkgClosure")
  assertEqualInt(result.exitCode, 0, "cross_package_closure_entry_point: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "33,101", "cross_package_closure_entry_point: stdout matches expected")
}

// #5363: `cctx.lambdaTicker` resets to 0 at the start of every package, so
// two DIFFERENT packages' first capturing lambda both produce
// `lname = "__lambda_0"`. Five per-lambda maps in `Msil.Codegen`
// (`lambdaCaptureNames`/`Types`/`Cells`, `lambdaClosureClasses`,
// `lambdaParamTypes`) were keyed by this bare name, so a later package's own
// (possibly non-capturing) `__lambda_0` picked up an EARLIER package's stale
// capture metadata, corrupting its MethodDef signature with a bogus leading
// closure-class parameter. Pins: package A's capturing closure and package
// B's own non-capturing closure — both landing on lambda index 0 in their
// respective packages — each resolve their own (correct) capture shape.
test "two packages each defining their own lambda index 0 do not corrupt each other's capture metadata" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "XPkgLambda0.A",
      "package XPkgLambda0.A\n" + "import Std.Core\n" + "pub alias Handler = (Int) -> Int\n" + "\n" +
        "pub func adder(n: in Int): Handler {\n" +
        "  return { x: Int -> x + n }\n" +
        "}\n"
    )
  )
  packages.add(
    mkPkg(
      "XPkgLambda0.B",
      "package XPkgLambda0.B\n" + "import Std.Core\n" + "import XPkgLambda0.A\n" + "\n" +
        "func triple(x: in Int): Int { x * 3 }\n" +
        "\n" +
        "func main(): Unit {\n" +
        "  val f = XPkgLambda0.A.adder(5)\n" +
        "  val g: XPkgLambda0.A.Handler = { y: Int -> triple(y) }\n" +
        "  println(toString(f(10)) + \",\" + toString(g(10)))\n" +
        "}\n"
    )
  )
  val result = compileAndRun("xpkglambda0", packages, "XPkgLambda0")
  assertEqualInt(result.exitCode, 0, "cross_package_lambda_index_0: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(
    Str.trim(result.stdout),
    "15,30",
    "cross_package_lambda_index_0: both packages' index-0 closures resolve their own capture shape"
  )
}

// #5177 (second root cause, found after the closure fix above still didn't
// resolve the reporter's real project): an `async func` that `await`s an
// (unqualified, imported) call to a function declared in a LATER package —
// per `[project.packages]` declaration order, not call-graph order — has its
// awaiter-field count silently undercounted. `countSmFieldsMsil`'s
// `collectAwaitTypesPhaseBMsil` resolves the awaited call's return type via
// `cctx.funcRetTypes`/`funcTokens`, both populated by `addPackageTokens`
// strictly in package order; when the awaited function's OWN package hasn't
// been visited yet, the type resolves to `MObject`, `isTaskTypeMsil` rejects
// it, and the predicted SM class comes up one field short of what the real
// codegen (which runs only after every package has been through
// addPackageTokens) actually emits. Every FieldDef/MethodDef token predicted
// for every package between the awaiting one and the awaited one then lands
// on the wrong row. Pins: a completely unrelated function in a THIRD package,
// declared between the awaiting and the awaited package, still resolves its
// own field access correctly.
test "async func awaiting a call into a LATER package does not corrupt an unrelated package's field access" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "XPkgFwdAwait.Manager",
      "package XPkgFwdAwait.Manager\n" + "import Std.Core\n" + "import XPkgFwdAwait.Primitives\n" + "\n" +
        "pub async func createRunner(id: in String): String {\n" +
        "  await createContainer(id)\n" +
        "}\n"
    )
  )
  packages.add(
    mkPkg(
      "XPkgFwdAwait.Consumer",
      "package XPkgFwdAwait.Consumer\n" + "import Std.Core\n" + "\n" + "pub union DbError {\n" +
        "  case OpenFailed(message: String)\n" +
        "}\n" +
        "\n" +
        "pub func makeError(): DbError { return OpenFailed(message = \"boom\") }\n" +
        "\n" +
        "pub func dbErrorMessage(e: in DbError): String {\n" +
        "  return match e {\n" +
        "    case OpenFailed(m) -> \"failed: \" + m\n" +
        "  }\n" +
        "}\n"
    )
  )
  packages.add(
    mkPkg(
      "XPkgFwdAwait.Primitives",
      "package XPkgFwdAwait.Primitives\n" + "import Std.Core\n" + "\n" +
        "pub async func createContainer(id: in String): String { id }\n"
    )
  )
  packages.add(
    mkPkg(
      "XPkgFwdAwait.App",
      "package XPkgFwdAwait.App\n" + "import Std.Core\n" + "import XPkgFwdAwait.Consumer\n" + "\n" +
        "func main(): Unit {\n" +
        "  var e = XPkgFwdAwait.Consumer.makeError()\n" +
        "  println(XPkgFwdAwait.Consumer.dbErrorMessage(e))\n" +
        "}\n"
    )
  )
  val result = compileAndRun("xpkgfwdawait", packages, "XPkgFwdAwait")
  assertEqualInt(
    result.exitCode,
    0,
    "async_forward_await_does_not_corrupt_later_package: exit 0 (stderr=" + result.stderr + ")"
  )
  assertEqual(
    Str.trim(result.stdout),
    "failed: boom",
    "async_forward_await_does_not_corrupt_later_package: stdout matches expected"
  )
}

// Issue #6852 (sibling to #6849/#6850): the SM awaiter-field-count PRE-SCAN
// (`resolveQualifiedFreeCallRetTypePB`, consumed by `countSmFieldsMsil` via
// `collectAwaitTypesExprPB`/`inferCallReturnTypePB`) was never given the
// bundle-wide facade-transitive fallback the real emission resolver got in
// #6850. `App` imports ONLY `Facade`, which re-exports (`pub use`, D311) and uses `Sub`; `App`
// never imports `Sub` directly, yet its async `caller` awaits `Sub`'s
// `computeMiddle` BARE. Before the fix, the pre-scan sees an unresolved
// (`MObject`) return for that await, `isTaskTypeMsil` rejects it, and
// `caller`'s predicted SM field count comes up one short of what real codegen
// (which DOES resolve the call, from the checker's recorded callee) emits — shifting
// the FieldDef token allocated to the THIRD await's resume value within the
// same SM class. Sandwiching the facade-transitive bare await between two
// ordinary same-package awaits and checking the value threaded through the
// LAST await is still correct proves no field/token shift occurred.
test "async facade-transitive bare await does not corrupt a later await in the same SM (#6852)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "XAsyncFacade.Sub",
      "package XAsyncFacade.Sub\n" + "import Std.Core\n" + "\n" +
        "pub async func computeMiddle(x: in Int): Int { x + 100 }\n"
    )
  )
  packages.add(
    mkPkg(
      "XAsyncFacade.Facade",
      "package XAsyncFacade.Facade\n" + "import Std.Core\n" + "pub use XAsyncFacade.Sub\n" + "\n" +
        "pub async func facadeFn(): Int {\n" +
        "  await XAsyncFacade.Sub.computeMiddle(0)\n" +
        "}\n"
    )
  )
  packages.add(
    mkPkg(
      "XAsyncFacade.App",
      "package XAsyncFacade.App\n" + "import Std.Core\n" + "import XAsyncFacade.Facade\n" + "\n" +
        "async func first(x: in Int): Int { x + 1 }\n" +
        "\n" +
        "async func third(x: in Int): Int { x * 10 }\n" +
        "\n" +
        "async func caller(n: in Int): Int {\n" +
        "  val a = await first(n)\n" +
        "  val b = await computeMiddle(a)\n" +
        "  val c = await third(b)\n" +
        "  c\n" +
        "}\n" +
        "\n" +
        "func main(): Unit {\n" +
        "  val result = await caller(1)\n" +
        "  println(toString(result))\n" +
        "}\n"
    )
  )
  val result = compileAndRun("xasyncfacade", packages, "XAsyncFacade")
  assertEqualInt(result.exitCode, 0, "async_facade_transitive_bare_await: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "1020", "async_facade_transitive_bare_await: later await value not corrupted")
}

// A generic function's own type-parameter name (`V`) must not be confused,
// via bare last-path-segment name matching, with an unrelated concrete type
// sharing that same bare name when referenced via a fully-qualified
// cross-package path (`NC5771.Lib.V`). The async Phase-B pre-scan
// (`collectAwaitTypesPhaseBMsil`, populating `cctx.pbGenerics`) used to erase
// ANY `TRef` whose last path segment textually matched an active generic-
// parameter name, regardless of how many segments qualified it, silently
// mistyping a local binding of the wrong (but same-bare-named) concrete type
// spilled across an `await` suspension point (#5771).
test "generic type parameter name does not collide with a same-named qualified type across an await (#5771)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(mkPkg("NC5771.Lib", "package NC5771.Lib\n" + "import Std.Core\n" + "\n" + "pub record V { n: Int }\n"))
  packages.add(
    mkPkg(
      "NC5771.App",
      "package NC5771.App\n" + "import Std.Core\n" + "import NC5771.Lib\n" + "\n" + "async func noop(): Int { 0 }\n" +
        "\n" +
        "async func identity[V](x: in V): V {\n" +
        "  val marker: NC5771.Lib.V = NC5771.Lib.V(n = 42)\n" +
        "  await noop()\n" +
        "  if marker.n != 42 {\n" +
        "    panic(\"marker corrupted by generic name collision\")\n" +
        "  }\n" +
        "  x\n" +
        "}\n" +
        "\n" +
        "func main(): Unit {\n" +
        "  val r = await identity(7)\n" +
        "  println(toString(r))\n" +
        "}\n"
    )
  )
  val result = compileAndRun("nc5771", packages, "NC5771")
  assertEqualInt(result.exitCode, 0, "name_collision_5771: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "7", "name_collision_5771: identity round-trips and marker not corrupted")
}

// ─── Phase 3: cross-package record and union round-trips ─────────────────────
// Cross-package RECORD value round-trip.  Pkg A defines a `pub record
// Point` plus pub funcs that produce and consume one; pkg B imports A,
// binds a Point local from `makePoint`, and passes it back to `pointX`
// for field-access on pkg A's side.
test "cross-package record value round-trip" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "XPkgRec.Lib",
      "package XPkgRec.Lib\n" + "\n" + "pub record Point { x: Int }\n" + "\n" +
        "pub func makePoint(v: in Int): Point { Point(x = v) }\n" +
        "\n" +
        "pub func pointX(p: in Point): Int { p.x }\n"
    )
  )
  packages.add(
    mkPkg(
      "XPkgRec.App",
      "package XPkgRec.App\n" + "\n" + "import XPkgRec.Lib\n" + "\n" + "func main(): Unit {\n" +
        "  val p = makePoint(7)\n" +
        "  println(pointX(p))\n" +
        "}\n"
    )
  )
  val result = compileAndRun("xpkgrec", packages, "XPkgRec")
  assertEqualInt(result.exitCode, 0, "cross_package_record_value_round_trip: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "7", "cross_package_record_value_round_trip: stdout matches expected")
}

// Cross-package union construction + match.  Pkg A defines a simple
// union; pkg B imports A, constructs both cases, and pattern-matches each.
test "cross-package union construct and match" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "XPkgUnion.Lib",
      "package XPkgUnion.Lib\n" + "\n" + "pub union Status {\n" + "  case Active\n" + "  case Inactive\n" + "}\n"
    )
  )
  packages.add(
    mkPkg(
      "XPkgUnion.App",
      "package XPkgUnion.App\n" + "import XPkgUnion.Lib\n" + "\n" + "func describe(s: in Status): String {\n" +
        "  match s {\n" +
        "    case Active()   -> \"active\"\n" +
        "    case Inactive() -> \"inactive\"\n" +
        "  }\n" +
        "}\n" +
        "\n" +
        "func main(): Unit {\n" +
        "  val a = Active()\n" +
        "  val i = Inactive()\n" +
        "  println(describe(a))\n" +
        "  println(describe(i))\n" +
        "}\n"
    )
  )
  val result = compileAndRun("xpkg-union", packages, "XPkgUnion")
  assertEqualInt(result.exitCode, 0, "cross_package_union_construct_and_match: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(
    Str.trim(result.stdout),
    "active\ninactive",
    "cross_package_union_construct_and_match: both arms hit the correct case"
  )
}

// A generic function specialised into its caller is compiled into the
// caller's package, but a bare case name in its body (here inside a lambda)
// belongs to the declaring package's scope.  `ScopedCase.Clash` declares a
// same-named `App` case and is registered first, so resolving against the
// caller's scope picked it and the specialised copy built the wrong type
// (InvalidCastException; first seen with Std.Plugin's CallError.App).
test "a specialised generic resolves a bare case name in its declaring package" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(mkPkg("ScopedCase.Clash", "package ScopedCase.Clash\n\npub union Clash {\n  case App(code: Int)\n}\n"))
  packages.add(
    mkPkg(
      "ScopedCase.Lib",
      "package ScopedCase.Lib\n\npub union Wrap[M] {\n  case App(msg: M)\n  case Other\n}\n\n" +
        "pub func viaLambda[M](x: in M): Wrap[M] {\n  val f: (M) -> Wrap[M] = { m -> App(msg = m) }\n  f(x)\n}\n\n" +
        "pub func direct[M](x: in M): Wrap[M] {\n  App(msg = x)\n}\n\n" +
        "pub func describe[M](w: in Wrap[M]): String {\n  match w {\n    case App(_) -> \"app\"\n    case Other -> \"other\"\n  }\n}\n"
    )
  )
  packages.add(
    mkPkg(
      "ScopedCase.App",
      "package ScopedCase.App\nimport ScopedCase.Lib\n\nfunc main(): Unit {\n" +
        "  println(describe(viaLambda(1)))\n  println(describe(direct(2)))\n}\n"
    )
  )
  val result = compileAndRun("scoped-case", packages, "ScopedCase")
  assertEqualInt(result.exitCode, 0, "scoped_case: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "app\napp", "scoped_case: both specialised copies build Wrap.App")
}

// Parenless nullary case syntax (`case Active` without `()`) must resolve
// to the known nullary union case and produce a correct match (#1223), and
// bare nullary *construction* (`val a = On`, no `()`) must resolve to the
// constructor rather than a fresh PBinding/variable (#1227).
test "cross-package union parenless nullary case" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "XPkgUnionBare.Lib",
      "package XPkgUnionBare.Lib\n" + "\n" + "pub union Light {\n" + "  case On\n" + "  case Off\n" + "}\n"
    )
  )
  packages.add(
    mkPkg(
      "XPkgUnionBare.App",
      "package XPkgUnionBare.App\n" + "import XPkgUnionBare.Lib\n" + "\n" + "func describe(s: in Light): String {\n" +
        "  match s {\n" +
        "    case On  -> \"on\"\n" +
        "    case Off -> \"off\"\n" +
        "  }\n" +
        "}\n" +
        "\n" +
        "func main(): Unit {\n" +
        "  val a = On\n" +
        "  val b = Off\n" +
        "  println(describe(a))\n" +
        "  println(describe(b))\n" +
        "}\n"
    )
  )
  val result = compileAndRun("xpkg-union-bare", packages, "XPkgUnionBare")
  assertEqualInt(result.exitCode, 0, "cross_package_union_parenless_case: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(
    Str.trim(result.stdout),
    "on\noff",
    "cross_package_union_parenless_case: bare-name case arms match correctly"
  )
}

// #4004: cross-package nullary-case resolution for an in-bundle GENERIC union
// (docs/43, #2362). `inbundle_generics_self_test.l` covers a same-assembly
// generic union's nullary case (`Maybe[Int]` `Nothing`, no singleton — every
// construction is a fresh `newobj` against the arity-suffixed case TypeSpec,
// Q-GEN-001); this pins the cross-package half — pkg A defines the generic
// union, pkg B constructs and matches its nullary case against a TypeRef (not
// a same-assembly TypeDef) `MemberRef`, exercising the arity-suffixed-name
// resolution this issue's fix targets across an assembly boundary.
test "cross-package generic union nullary case constructs and matches" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "XPkgGenNullary.Lib",
      "package XPkgGenNullary.Lib\n" + "\n" + "pub union Maybe[T] {\n" + "  case Just(value: T)\n" + "  case Nothing\n" +
        "}\n"
    )
  )
  packages.add(
    mkPkg(
      "XPkgGenNullary.App",
      "package XPkgGenNullary.App\n" + "import XPkgGenNullary.Lib\n" + "\n" +
        "func unwrapOr(m: in Maybe[Int], dflt: in Int): Int {\n" +
        "  match m {\n" +
        "    case Just(v) -> v\n" +
        "    case Nothing -> dflt\n" +
        "  }\n" +
        "}\n" +
        "\n" +
        "func main(): Unit {\n" +
        "  val n: Maybe[Int] = Nothing\n" +
        "  val j: Maybe[Int] = Just(value = 7)\n" +
        "  println(unwrapOr(n, 99))\n" +
        "  println(unwrapOr(j, 99))\n" +
        "}\n"
    )
  )
  val result = compileAndRun("xpkg-gen-nullary", packages, "XPkgGenNullary")
  assertEqualInt(result.exitCode, 0, "cross_package_generic_union_nullary_case: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(
    Str.trim(result.stdout),
    "99\n7",
    "cross_package_generic_union_nullary_case: Nothing falls back to default, Just(7) unwraps to 7"
  )
}

// Pkg A exports a non-constant `pub val` (computed in its `.cctor`, so it is
// emitted as a real static field rather than const-inlined into the consumer).
// Pkg B reads the val from `main`, forcing a cross-type `ldsfld` against pkg A's
// `Program.__val_*` field.  The backing field must be `Public`; were it Private
// the read would fail at JIT/verify time (pkg A's type, read from pkg B's code).
test "cross-package pub val read (Public backing field)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "XPkgVal.Lib",
      "package XPkgVal.Lib\n" + "\n" + "func computeAnswer(): Int {\n" + "  var acc = 0\n" + "  var i = 0\n" +
        "  while i < 6 {\n" +
        "    acc = acc + 7\n" +
        "    i = i + 1\n" +
        "  }\n" +
        "  acc\n" +
        "}\n" +
        "\n" +
        "pub val ANSWER: Int = computeAnswer()\n"
    )
  )
  packages.add(
    mkPkg(
      "XPkgVal.App",
      "package XPkgVal.App\n" + "import XPkgVal.Lib\n" + "\n" + "func main(): Unit {\n" + "  println(ANSWER)\n" + "}\n"
    )
  )
  val result = compileAndRun("xpkg-val", packages, "XPkgVal")
  assertEqualInt(result.exitCode, 0, "cross_package_pub_val_read: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(
    Str.trim(result.stdout),
    "42",
    "cross_package_pub_val_read: consumer reads pkg A's non-const pub val via cross-type ldsfld"
  )
}

// #6966 (review REQUIRED on #6786's own PR): `inferUntypedStaticValMsilType`'s
// `ECall` arm only resolved a record constructor through the LOCAL package
// key (and an explicit qualifier), missing the cross-package tier real
// `ECall` codegen also has (`resolveTypeFqn`'s import-aware resolution). An
// UNQUALIFIED reference to an imported record — `import XPkgCtorFqn.Lib; val
// gCache = Cache(box = ...)`, no `XPkgCtorFqn.Lib.` qualifier — matched
// neither tier and predicted `MObject`. A field read off that val
// (`gCache.box`) resolves through the app package's OWN
// `fieldTokensByName["<app-pkg>/box"]` fallback (keyed by the READING
// package, not the constructed value's real declaring package) — if the
// consuming package ALSO declares a same-named field on one of its own
// records (`Holder.box` below), that fallback resolves to `Holder`'s field
// token/declaring class regardless of `gCache`'s real type, and the
// `castclass Holder` against an actual `Lib.Cache` instance throws
// `InvalidCastException` — reproducing #6786's exact defect class one
// package hop removed.
test "unqualified cross-package record-ctor module val types correctly, not via the wrong package's field token (#6966)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg("XPkgCtorFqn.Lib", "package XPkgCtorFqn.Lib\n" + "\n" + "pub record Cache {\n" + "  box: Int\n" + "}\n")
  )
  packages.add(
    mkPkg(
      "XPkgCtorFqn.App",
      "package XPkgCtorFqn.App\n" + "import XPkgCtorFqn.Lib\n" + "\n" + "record Holder {\n" + "  box: Int\n" + "}\n" +
        "\n" +
        "val gCache = Cache(box = 42)\n" +
        "\n" +
        "func main(): Unit {\n" +
        "  println(gCache.box)\n" +
        "}\n"
    )
  )
  val result = compileAndRun("xpkg-ctor-fqn", packages, "XPkgCtorFqn")
  assertEqualInt(
    result.exitCode,
    0,
    "unqualified_cross_package_record_ctor_val: exit 0, not InvalidCastException against the wrong package's field token (stderr=" +
      result.stderr +
      ")"
  )
  assertEqual(
    Str.trim(result.stdout),
    "42",
    "unqualified_cross_package_record_ctor_val: gCache.box reads the real Lib.Cache field, not App.Holder's"
  )
}

// `registerRestoredRecordCtor` populates `recordCtorTokens` for a record
// from a restored (cross-assembly) package (#1284).
test "restored record ctor token populated" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "RestoredCtor.Lib",
      "package RestoredCtor.Lib\n" + "\n" + "pub record Coord { x: Int y: Int }\n" + "\n" +
        "pub func makeCoord(a: in Int, b: in Int): Coord { Coord(x = a, y = b) }\n" +
        "\n" +
        "pub func sumCoord(c: in Coord): Int { c.x + c.y }\n"
    )
  )
  packages.add(
    mkPkg(
      "RestoredCtor.App",
      "package RestoredCtor.App\n" + "\n" + "import RestoredCtor.Lib\n" + "\n" + "func main(): Unit {\n" +
        "  val c = makeCoord(10, 32)\n" +
        "  println(sumCoord(c))\n" +
        "}\n"
    )
  )
  val result = compileAndRun("restored-ctor", packages, "RestoredCtor")
  assertEqualInt(result.exitCode, 0, "restored_record_ctor_token: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "42", "restored_record_ctor_token: sumCoord(Coord(10,32)) = 42")
}

// Regression for #1435: a shared package appearing as BOTH a bundle
// entry AND a stdlibSources entry must not cause double type-variable
// registration that corrupts `TyParam("")` resolution in subsequent
// packages.
test "stdlib self-build no duplicate type-var corruption" {
  val sharedSrc = "package Ix1435.Core\n" + "\n" + "pub generic[T] union Wrap {\n" + "  case Wrapped(value: T)\n" +
    "  case Empty\n" +
    "}\n" +
    "\n" +
    "pub func wrapInt(x: in Int): Wrap[Int] { Wrapped(value = x) }\n"
  val consumerSrc = "package Ix1435.App\n" + "\n" + "import Ix1435.Core\n" + "\n" +
    "func countPositions(len: in Int, needle: in Int): Int {\n" +
    "  var i = 0\n" +
    "  while i <= len - needle {\n" +
    "    i = i + 1\n" +
    "  }\n" +
    "  i\n" +
    "}\n" +
    "\n" +
    "func main(): Unit {\n" +
    "  println(countPositions(10, 3))\n" +
    "}\n"
  val dir = freshTempDir("ix1435")
  val dllPath = Path.join(dir, "Ix1435.dll")
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(mkPkg("Ix1435.Core", sharedSrc))
  packages.add(mkPkg("Ix1435.App", consumerSrc))
  val stdlibSources: List[String] = newList()
  stdlibSources.add(sharedSrc)
  val ok = compileProjectToMsil(packages, "Ix1435", dllPath, stdlibSources)
  if not ok {
    cleanup(dir)
    panic("ix1435_no_duplicate_type_var_corruption: compile failed (T0033 regression?)")
  }
  writeRuntimeConfig(dllPath)
  val args: List[String] = newList()
  args.add("exec")
  args.add(dllPath)
  val result = Capture.runCaptureWithDiagnostics("dotnet", args, "")
  cleanup(dir)
  assertEqualInt(result.exitCode, 0, "ix1435_no_duplicate_type_var_corruption: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "8", "ix1435_no_duplicate_type_var_corruption: stdout=8")
}

// Same-named module-level constants across two packages in one closure
// (#2527 / #2628): registration must not crash on the duplicate bare name,
// and the package-qualified `pkg/name` const key must make each package
// inline its OWN value — the bare-name first-wins fallback must never leak
// pkg A's value into pkg B's reads.
test "same-named consts across packages resolve per package" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "ConstDup.A",
      "package ConstDup.A\n" + "\n" + "pub val LIMIT: Int = 10\n" + "\n" + "pub func limitA(): Int { LIMIT }\n"
    )
  )
  packages.add(
    mkPkg(
      "ConstDup.B",
      "package ConstDup.B\n" + "\n" + "pub val LIMIT: Int = 20\n" + "\n" + "pub func limitB(): Int { LIMIT }\n"
    )
  )
  packages.add(
    mkPkg(
      "ConstDup.App",
      "package ConstDup.App\n" + "import ConstDup.A\n" + "import ConstDup.B\n" + "\n" + "func main(): Unit {\n" +
        "  println(limitA())\n" +
        "  println(limitB())\n" +
        "}\n"
    )
  )
  val result = compileAndRun("const-dup", packages, "ConstDup")
  assertEqualInt(
    result.exitCode,
    0,
    "same_named_consts: exit 0 (stderr=" + result.stderr + " stdout=" + result.stdout + ")"
  )
  assertEqual(Str.trim(result.stdout), "10\n20", "same_named_consts: each package inlines its own LIMIT")
}

// Same-named PRIVATE module-level `val`s with a NON-literal initializer
// across two packages in one project (#7097): `LIMIT: Int = 10` above is a
// literal Int, so its registration goes through the already-guarded
// `constValues` map. A `String` (or any non-literal-foldable) module-level
// `val` instead registers into `staticValTokens`, which used an unguarded
// `.add` on the bare (package-unqualified) name — `Map.add` throws on a
// duplicate key rather than overwriting, so compiling a project where two
// packages each declare a same-named private `val label: String = ...`
// crashed the whole build with a contained `error[T0120]` codegen panic
// instead of producing a working DLL. Neither `val` here is `pub`, so this
// also regresses the "private" half of the report (the qualified-key path
// already handled `pub` collisions per #5258; this is the bare-name
// first-wins fallback, which both `pub` and private module vals share).
test "same-named private non-literal module vals across packages do not crash MSIL codegen" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "ValDup.A",
      "package ValDup.A\n" + "\n" + "val label: String = \"from-A\"\n" + "\n" + "pub func labelA(): String { label }\n"
    )
  )
  packages.add(
    mkPkg(
      "ValDup.B",
      "package ValDup.B\n" + "\n" + "val label: String = \"from-B\"\n" + "\n" + "pub func labelB(): String { label }\n"
    )
  )
  packages.add(
    mkPkg(
      "ValDup.App",
      "package ValDup.App\n" + "import ValDup.A\n" + "import ValDup.B\n" + "\n" + "func main(): Unit {\n" +
        "  println(labelA())\n" +
        "  println(labelB())\n" +
        "}\n"
    )
  )
  val result = compileAndRun("val-dup", packages, "ValDup")
  assertEqualInt(
    result.exitCode,
    0,
    "same_named_private_vals: exit 0, not a T0120 codegen crash (stderr=" + result.stderr + " stdout=" + result.stdout +
      ")"
  )
  assertEqual(
    Str.trim(result.stdout),
    "from-A\nfrom-B",
    "same_named_private_vals: each package reads its own field, not a shared/collided one"
  )
}

// `@cfg(any(...))`, `all(...)` and `not(...)` compose predicates (docs/24 §4.1):
// a function gated on an inactive composition is erased, one gated on a true
// composition is kept.
test "cfg any/all/not composition erases and keeps items in a project build" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "CfgCompose.App",
      "package CfgCompose.App\n" + "\n" + "@cfg(any(feature = \"never_a\", feature = \"never_b\"))\n" +
        "func pick(): String { \"any-inactive\" }\n" +
        "\n" +
        "@cfg(all(feature = \"never_a\", not(feature = \"never_b\")))\n" +
        "func pick(): String { \"all-inactive\" }\n" +
        "\n" +
        "@cfg(not(any(feature = \"never_a\", feature = \"never_b\")))\n" +
        "func pick(): String { \"composition-active\" }\n" +
        "\n" +
        "func main(): Unit {\n" +
        "  println(pick())\n" +
        "}\n"
    )
  )
  val result = compileAndRun("cfg-compose", packages, "CfgCompose")
  assertEqualInt(result.exitCode, 0, "cfg_compose: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(
    Str.trim(result.stdout),
    "composition-active",
    "cfg_compose: only the active composition's function survives"
  )
}

// ─── Cfg-erasure diagnostics via the bridge ───────────────────────────────────
// F0012 fires for a malformed @cfg (literal argument instead of
// `feature = "X"`).  The bridge returns false.
test "cfg erasure F0012 malformed" {
  val pkgs: List[ProjectPackagePayload] = newList()
  pkgs.add(
    mkPkg(
      "CfgMalformed.App",
      "package CfgMalformed.App\n" + "\n" + "@cfg(\"experimental\")\n" + "pub func gated(): String { \"x\" }\n" + "\n" +
        "func main(): Unit { println(\"unreachable\") }\n"
    )
  )
  val empty: List[String] = newList()
  val ok = compileAndGetSucceeded("cfg-f0012", pkgs, "CfgF0012", empty, empty)
  assertTrue(not ok, "cfg_erasure_f0012_malformed: bridge should reject malformed @cfg")
}

// F0013 fires when a feature reference is absent from the manifest's
// declared set (typo guard).  F0013 is a WARNING — the build still
// succeeds.
test "cfg erasure F0013 typo warning does not fail build" {
  val pkgs: List[ProjectPackagePayload] = newList()
  pkgs.add(
    mkPkg(
      "CfgTypo.App",
      "package CfgTypo.App\n" + "\n" + "@cfg(feature = \"experimntal\")\n" + "pub func gated(): String { \"x\" }\n" +
        "\n" +
        "pub func fallback(): String { \"fallback\" }\n" +
        "\n" +
        "func main(): Unit { println(fallback()) }\n"
    )
  )
  val empty: List[String] = newList()
  val declared: List[String] = newList()
  declared.add("experimental")
  val ok = compileAndGetSucceeded("cfg-f0013", pkgs, "CfgF0013", empty, declared)
  assertTrue(ok, "cfg_erasure_f0013_typo: warning should not fail the build")
}

// ─── Regression: multi-segment qualified calls (#3349) ───────────────────────
// A consumer references a library function with the fully-qualified
// two-segment path `Lib.func(arg)`.  This exercises the `flattenPathExprSegs`
// path in `lowerMethodCallMsil` that was fixed in PR #3343.
test "multi-segment qualified call resolves correctly" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg("MultiSeg.Lib", "package MultiSeg.Lib\n" + "\n" + "pub func triple(x: in Int): Int { x + x + x }\n")
  )
  packages.add(
    mkPkg(
      "MultiSeg.App",
      "package MultiSeg.App\n" + "\n" + "import MultiSeg.Lib\n" + "\n" + "func main(): Unit {\n" +
        "  println(MultiSeg.Lib.triple(7))\n" +
        "}\n"
    )
  )
  val result = compileAndRun("multiseg", packages, "MultiSeg")
  assertEqualInt(result.exitCode, 0, "multi_segment_qualified_call: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "21", "multi_segment_qualified_call: stdout=21")
}

// ─── Regression: fully qualified cross-package record construction (T0123) ──
// A consumer constructs an imported library record via its FULL dotted path
// (`Lib.Sub.Record(field = ...)`) instead of the bare imported name — a
// common disambiguation idiom when two packages declare a same-named type.
// Codegen's cross-package record ctor resolver never tried the exact
// qualifier written at the call site — it went straight to
// `resolveTypeFqn`'s import-aware heuristic, which resolves by the bare
// simple name only: it walks every registered candidate named `Err` in
// REVERSE registration order and returns the first one whose owning
// package is (merely) SOMEWHERE in the caller's import list — not
// necessarily the one actually named at the call site. Here a second
// package (`QualCtor.IfaceDecoy`, registered AFTER `QualCtor.Sub` so it is
// tried FIRST by that reverse scan) declares an INTERFACE also named
// `Err` and is imported too; the old heuristic picks the interface's FQN
// (which the type checker did NOT resolve this call to), and an interface
// has no `recordCtorTokens` entry, so codegen falls all the way through to
// the "unresolved call" fallback — the spurious "error[T0123] unresolved
// call" this fix closes, even though `QualCtor.Sub.Err(...)` legitimately
// type-checked as a construction of `QualCtor.Sub`'s record. Mirrors the
// full-qualified-path-first check the function-call path
// (`qualifiedFqn`/`cctx.funcTokens`, above) and the JVM backend's
// `lowerGeneralStaticCall` already have for constructors.
test "fully qualified record construction resolves to the exact qualifier" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(mkPkg("QualCtor.Sub", "package QualCtor.Sub\n" + "\n" + "pub record Err { message: String }\n"))
  packages.add(
    mkPkg(
      "QualCtor.IfaceDecoy",
      "package QualCtor.IfaceDecoy\n" + "\n" + "pub interface Err {\n" + "  func describe(self: in Self): String\n" +
        "}\n"
    )
  )
  packages.add(
    mkPkg(
      "QualCtor.App",
      "package QualCtor.App\n" + "\n" + "import QualCtor.Sub\n" + "import QualCtor.IfaceDecoy\n" + "\n" +
        "func main(): Unit {\n" +
        "  val e = QualCtor.Sub.Err(message = \"boom\")\n" +
        "  println(e.message)\n" +
        "}\n"
    )
  )
  val result = compileAndRun("qualctor", packages, "QualCtor")
  assertEqualInt(
    result.exitCode,
    0,
    "fully_qualified_record_construction_exact_qualifier: exit 0 (stderr=" + result.stderr + ")"
  )
  assertEqual(
    Str.trim(result.stdout),
    "boom",
    "fully_qualified_record_construction_exact_qualifier: stdout matches expected"
  )
}

// ─── Regression: qualified record construction survives a local that shadows
// only the package's FIRST dotted segment (#6838) ───────────────────────────
// The checker normally collapses a fully qualified call callee
// (`Pkg.Sub.Type(...)`, parsed as nested `EMember`s) into a flat `EPath`
// ahead of codegen, so it reaches `lowerBuiltinOrStaticCallMsil`'s
// exact-qualifier-first ctor resolution directly (the previous test). But
// its shadowing guard (`filterAliasesExcludingLocals`) drops that whole
// multi-segment package alias whenever ANY local/param in scope merely
// matches the alias key's FIRST dotted segment — even though the call
// site's receiver spells out the WHOLE qualified path, so the local can't
// actually BE what's being referenced. When the collapse is defeated this
// way, the call reaches `lowerMethodCallMsil` as a genuine `EMember` chain
// with (before this fix) no record-specific fallback — unlike the
// qualified union-case-construction form, which already had one — so it
// fell through to generic value/member dispatch and either mis-lowered or
// panicked, even though the callee legitimately type-checked. Here an
// unrelated local named `QualRecShadow` (the package's own first segment)
// sits in scope while the function still constructs
// `QualRecShadow.Sub.Rec(...)` by its full qualified path.
test "qualified record construction survives a local shadowing only the package's first segment" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg("QualRecShadow.Sub", "package QualRecShadow.Sub\n" + "\n" + "pub record Rec { message: String }\n")
  )
  packages.add(
    mkPkg(
      "QualRecShadow.App",
      "package QualRecShadow.App\n" + "\n" + "import QualRecShadow.Sub\n" + "\n" + "func main(): Unit {\n" +
        "  val QualRecShadow = 0\n" +
        "  val e = QualRecShadow.Sub.Rec(message = \"boom\")\n" +
        "  println(e.message)\n" +
        "  println(QualRecShadow)\n" +
        "}\n"
    )
  )
  val result = compileAndRun("qualrecshadow", packages, "QualRecShadow")
  assertEqualInt(
    result.exitCode,
    0,
    "qualified_record_construction_survives_shadowed_first_segment: exit 0 (stderr=" + result.stderr + ")"
  )
  assertEqual(
    Str.trim(result.stdout),
    "boom\n0",
    "qualified_record_construction_survives_shadowed_first_segment: stdout matches expected"
  )
}

// ─── Regression: the fuller #6838 shape — a `?`-propagated cross-package call
// followed by a qualified construction of that SAME error type, with a
// shadowing local in scope — end to end ─────────────────────────────────────
// Mirrors #6838's own reported snippet more closely than the minimal test
// above: `findSession` propagates a cross-package call's (always-successful)
// result via `?` (so the enclosing function's declared error type and the
// later qualified construction's type are the SAME record, exactly like
// #6838's `Result[Unit, CloudAgents.Sqlite.DbError]` around a `?`-chained
// `CloudAgents.Sqlite.query(...)`), THEN constructs that record fully
// qualified inside `Err(error = ...)` when a business-logic condition on the
// propagated value fails — all while a local shadows the package's first
// segment for the whole function. Exercises the shadow-defeat fix through a
// real `?`-propagation site immediately preceding the qualified
// construction, not just a bare qualified construction on its own.
test "qualified record construction survives shadowing through a ?-propagated call to the same error type (#6838)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "QualErrProp.Sub",
      "package QualErrProp.Sub\n" + "\n" + "import Std.Core\n" + "\n" + "pub record DbError { pub message: String }\n" +
        "\n" +
        "pub func query(n: in Int): Result[Int, DbError] {\n" +
        "  Ok(value = n)\n" +
        "}\n"
    )
  )
  packages.add(
    mkPkg(
      "QualErrProp.App",
      "package QualErrProp.App\n" + "\n" + "import Std.Core\n" + "import QualErrProp.Sub\n" + "\n" +
        "func findSession(n: in Int): Result[Unit, QualErrProp.Sub.DbError] {\n" +
        "  val QualErrProp = 0\n" +
        "  val row = QualErrProp.Sub.query(n)?\n" +
        "  if row == 0 {\n" +
        "    return Err(error = QualErrProp.Sub.DbError(message = \"not found\"))\n" +
        "  }\n" +
        "  Ok(value = ())\n" +
        "}\n" +
        "\n" +
        "func main(): Unit {\n" +
        "  match findSession(0) {\n" +
        "    case Ok(_) -> println(\"ok\")\n" +
        "    case Err(e) -> println(\"err: \" + e.message)\n" +
        "  }\n" +
        "  match findSession(5) {\n" +
        "    case Ok(_) -> println(\"ok\")\n" +
        "    case Err(e) -> println(\"err: \" + e.message)\n" +
        "  }\n" +
        "}\n"
    )
  )
  val result = compileAndRunWithStdlib("qualerrprop", packages, "QualErrProp")
  assertEqualInt(
    result.exitCode,
    0,
    "qualified_record_construction_survives_shadowed_first_segment_via_propagation: exit 0 (stderr=" + result.stderr +
      ")"
  )
  assertEqual(
    Str.trim(result.stdout),
    "err: not found\nok",
    "qualified_record_construction_survives_shadowed_first_segment_via_propagation: stdout matches expected"
  )
}

// ─── Regression: multi-segment qualified static val access (#5258) ──────────
// A consumer references a library's non-literal `pub val` with the
// fully-qualified two-segment path `Lib.Pkg.NAME` (not the bare unqualified
// form the existing "cross-package pub val read" test above covers).
// `Lib.Pkg.NAME` parses as nested `EMember`s, exactly like the qualified-call
// case above, but `lowerExprMsil`'s "Module-level val" fallback had no
// flattening + qualified-lookup equivalent to `lowerMethodCallMsil`'s — it
// silently loaded a null literal instead of the real static field.
test "multi-segment qualified static val resolves correctly" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "MultiSegVal.Lib",
      "package MultiSegVal.Lib\n" + "\n" + "pub val GREETING: String = \"hi\"\n" + "\n" +
        "pub func shout(): String { \"HI\" }\n"
    )
  )
  packages.add(
    mkPkg(
      "MultiSegVal.App",
      "package MultiSegVal.App\n" + "\n" + "import MultiSegVal.Lib\n" + "\n" + "func main(): Unit {\n" +
        "  println(MultiSegVal.Lib.GREETING)\n" +
        "  println(MultiSegVal.Lib.GREETING.length.toString())\n" +
        "  println(MultiSegVal.Lib.shout())\n" +
        "}\n"
    )
  )
  val result = compileAndRun("multisegval", packages, "MultiSegVal")
  assertEqualInt(result.exitCode, 0, "multi_segment_qualified_static_val: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "hi\n2\nHI", "multi_segment_qualified_static_val: stdout matches expected")
}

// ─── Regression: self-qualified read of a package's OWN literal pub val
// (#6296) ──────────────────────────────────────────────────────────────────
// Code inside package `Pkg` reading its own module-level `pub val` through
// its own package name (`Pkg.name`, as opposed to the bare `name`) used to
// silently read 0/null: `tryQualifiedConstValueMsil` looks up the DOT-joined
// qualified name (`Pkg.name`) in `cctx.constValues`, but the in-bundle
// literal-`val`/`const` registration only ever added a SLASH-joined key
// (`Pkg/name`, used by the unrelated bare-name cross-package-shadowing
// disambiguation at the `EPath` site) plus the bare unqualified key — never
// the dot-joined key `tryQualifiedConstValueMsil` actually probes. The exact
// repro from the issue: `Mcp.someConstant` read from inside package `Mcp`
// must equal the unqualified `someConstant` read, not silently diverge.
test "self-qualified literal pub val read resolves correctly" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "SelfQual.Mcp",
      "package SelfQual.Mcp\n" + "\n" + "pub val someConstant: Int = 42\n" + "\n" + "func main(): Unit {\n" +
        "  println(SelfQual.Mcp.someConstant)\n" +
        "  println(someConstant)\n" +
        "}\n"
    )
  )
  val result = compileAndRun("selfqual", packages, "SelfQual")
  assertEqualInt(result.exitCode, 0, "self_qualified_literal_val: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(
    Str.trim(result.stdout),
    "42\n42",
    "self_qualified_literal_val: qualified and unqualified reads agree (#6296)"
  )
}

// ─── Regression: a literal pub val read from a package codegen'd
// BEFORE the declaring one ─────────────────────────────────────────────────
// A literal `val` is inlined rather than stored in a field, and its
// value used to reach `cctx.constValues` only when the declaring package was
// codegen'd. A package lowered earlier (bundle order is list order: a test
// package ahead of the library it imports) found neither a constant nor a
// field and failed with T0115. The pre-pass now registers the constant, like
// a non-literal val's field token. Negative literals are covered because
// the pipeline folds `-N` into one literal (#7346), which is what turned
// lyric-jsonrpc's `pub val methodNotFound: Int = -32601` into a literal.
test "a literal pub val read by a package codegen'd before its own resolves" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "EarlyRead.App",
      "package EarlyRead.App\n" + "\n" + "import EarlyRead.Lib\n" + "\n" + "func main(): Unit {\n" + "  println(neg)\n" +
        "  println(pos)\n" +
        "  println(k)\n" +
        "  println(EarlyRead.Lib.neg)\n" +
        "}\n"
    )
  )
  packages.add(
    mkPkg(
      "EarlyRead.Lib",
      "package EarlyRead.Lib\n" + "\n" + "pub val neg: Int = -32601\n" + "pub val pos: Int = 5\n" +
        "pub val k: Int = -7\n"
    )
  )
  val result = compileAndRun("earlyread", packages, "EarlyRead")
  assertEqualInt(result.exitCode, 0, "early_read_literal_val: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "-32601\n5\n-7\n-32601", "early_read_literal_val: values")
}

// A module value whose initialiser reads another constant takes the one the
// checker resolved the read to (#9161): the selectively imported
// `ValAlias.B.LIMIT`, not the same-named constant of `ValAlias.A`, which the
// bundle lists first. The untyped value is folded at code generation; the
// annotated ones are computed by their initialiser methods.
test "a module value aliasing an imported constant takes the imported package's value" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg("ValAlias.A", "package ValAlias.A\n" + "\n" + "pub val LIMIT: Int = 1\n" + "pub val OTHER: Int = 10\n")
  )
  packages.add(mkPkg("ValAlias.B", "package ValAlias.B\n" + "\n" + "pub val LIMIT: Int = 2\n"))
  packages.add(
    mkPkg(
      "ValAlias.App",
      "package ValAlias.App\n" + "\n" + "import ValAlias.A.{OTHER}\n" + "import ValAlias.B.{LIMIT}\n" + "\n" +
        "val x = LIMIT\n" +
        "val w: Long = LIMIT\n" +
        "val y: Int = OTHER\n" +
        "\n" +
        "func main(): Unit {\n" +
        "  println(x)\n" +
        "  println(w)\n" +
        "  println(y)\n" +
        "}\n"
    )
  )
  val result = compileAndRun("valalias", packages, "ValAlias")
  assertEqualInt(result.exitCode, 0, "val_alias: exit 0 (stderr=" + result.stderr + " stdout=" + result.stdout + ")")
  assertEqual(Str.trim(result.stdout), "2\n2\n10", "val_alias: values")
}

// ─── Regression: local shadowing a package name is not mistaken for a
// qualified static val (#5265) ────────────────────────────────────────────
// `tryQualifiedStaticValNameMsil`'s first-segment-local guard (mirroring
// `tryQualifiedEnumOrdinalMsil`'s) must leave an ordinary field-access chain
// alone when its root names a LOCAL, even if the chain's flattened dotted
// name happens to collide with a real cross-package qualified static val
// key. A local named `ShadowVal` (matching the imported `ShadowVal.Lib`
// package's own first segment) with a nested `Lib.secret` field must read
// its own field (`local-not-static`), not `ShadowVal.Lib`'s unrelated
// `pub val secret`.
test "local shadowing a package name reads its own field, not the qualified static val" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(mkPkg("ShadowVal.Lib", "package ShadowVal.Lib\n" + "\n" + "pub val secret: String = \"from-package\"\n"))
  packages.add(
    mkPkg(
      "ShadowVal.App",
      "package ShadowVal.App\n" + "\n" + "import ShadowVal.Lib\n" + "\n" + "record Inner { secret: String }\n" +
        "record Outer { Lib: Inner }\n" +
        "\n" +
        "func main(): Unit {\n" +
        "  val ShadowVal = Outer(Lib = Inner(secret = \"local-not-static\"))\n" +
        "  println(ShadowVal.Lib.secret)\n" +
        "}\n"
    )
  )
  val result = compileAndRun("shadowval", packages, "ShadowVal")
  assertEqualInt(result.exitCode, 0, "local_shadows_package_name: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(
    Str.trim(result.stdout),
    "local-not-static",
    "local_shadows_package_name: local field wins over qualified static val"
  )
}

// ─── Regression: an ESCAPING closure over a local shadowing a SINGLE-SEGMENT
// package name reads the local, not the package's qualified val (#5527) ────
// Follow-up to #5265/#5274 above: those fixes covered a local shadowing the
// FIRST SEGMENT of a two-segment package name (`ShadowVal.Lib`).  #5527's
// distinct repro uses a genuinely single-segment package (`Utils`) AND
// requires the shadowing local to be captured by a lambda that ESCAPES its
// enclosing function (returned, not called inline) — the non-escaping
// variants (a captured param, a captured val, read bare rather than through
// a nested field) already resolved correctly.  The returned closure is
// stored in a local before invoking (`val reader = makeReader(); reader()`)
// rather than called inline (`makeReader()()`) — chaining a call directly
// onto another call's result is a separate, pre-existing MSIL codegen gap
// (`lowerCallMsil`'s non-EPath-callee fallback drops the callee entirely,
// #6392) unrelated to #5527's shadowing defect; using the same
// store-then-call shape the rest of this file's closure tests already use
// keeps this test isolated to the shadowing resolution under test.
test "escaping closure over a local shadowing a single-segment package name reads the local (#5527)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(mkPkg("Utils", "package Utils\n" + "\n" + "pub val secret: String = \"from-package\"\n"))
  packages.add(
    mkPkg(
      "ShadowUtils.App",
      "package ShadowUtils.App\n" + "\n" + "import Utils\n" + "\n" + "record Inner { secret: String }\n" + "\n" +
        "func makeReader(): () -> String {\n" +
        "  val Utils = Inner(secret = \"local-not-static\")\n" +
        "  return { -> Utils.secret }\n" +
        "}\n" +
        "\n" +
        "func main(): Unit {\n" +
        "  val reader = makeReader()\n" +
        "  println(reader())\n" +
        "}\n"
    )
  )
  val result = compileAndRun("shadowutils", packages, "ShadowUtils")
  assertEqualInt(result.exitCode, 0, "escaping_closure_shadows_pkg_name: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(
    Str.trim(result.stdout),
    "local-not-static",
    "escaping_closure_shadows_pkg_name: closure reads the local, not Utils.secret (#5527)"
  )
}

// Companion baseline for the test above: with NO shadowing local in scope,
// the same escaping closure over the single-segment package's qualified
// `pub val` must still read the real package value — proving the package
// linking and qualified-val plumbing above genuinely exercises
// `Utils.secret` (rather than the previous test passing only because the
// import silently failed to link).
test "escaping closure over an unshadowed single-segment package qualifier reads the package val (baseline)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(mkPkg("Utils", "package Utils\n" + "\n" + "pub val secret: String = \"from-package\"\n"))
  packages.add(
    mkPkg(
      "UnshadowedUtils.App",
      "package UnshadowedUtils.App\n" + "\n" + "import Utils\n" + "\n" + "func makeReader(): () -> String {\n" +
        "  return { -> Utils.secret }\n" +
        "}\n" +
        "\n" +
        "func main(): Unit {\n" +
        "  val reader = makeReader()\n" +
        "  println(reader())\n" +
        "}\n"
    )
  )
  val result = compileAndRun("unshadowedutils", packages, "UnshadowedUtils")
  assertEqualInt(result.exitCode, 0, "unshadowed_pkg_qualifier: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(
    Str.trim(result.stdout),
    "from-package",
    "unshadowed_pkg_qualifier: closure reads the real package val when nothing shadows it (baseline)"
  )
}

// ─── Regression: UFCS chained member read through `self` (#3353) ────────────
// `func Outer.rd(self: in Outer)` with body `self.inner.value` used to
// produce invalid IL because ESelf returned MClass(pkgName) instead of
// MClass("pkg.Outer"), making the inner ldfld look up the wrong key and pop
// the receiver, leaving the stack empty for the outer castclass/ldfld.
test "UFCS chained member read through self" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "Ufcs.App",
      "package Ufcs.App\n" + "\n" + "record Inner { v: Int }\n" + "record Outer { i: Inner }\n" +
        "func Outer.rd(self: in Outer): Int { self.i.v }\n" +
        "func main(): Unit { println(Outer(i = Inner(v = 42)).rd()) }\n"
    )
  )
  val result = compileAndRun("ufcs_chain", packages, "Ufcs")
  assertEqualInt(result.exitCode, 0, "ufcs_chain: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "42", "ufcs_chain: stdout=42")
}

// ─── Regression: same-package qualified UFCS call (#4651) ───────────────────
// `Wrapper2.unwrap(w)` (the qualified call form) used to crash with
// InvalidProgramException: `lowerMethodCallMsil` resolved an imported type's
// UFCS method (D037) and a cross-package free function, but had no case for
// a UFCS method declared in the SAME package as the call site. The bare type
// name `Wrapper2` fell through to value-receiver dispatch, resolved to a
// bogus null, and produced a stack shape the CLR verifier rejects. Postfix
// `w.unwrap()` was unaffected (different codegen path — a real local
// receiver, not a type-name receiver).
test "same-package qualified UFCS call resolves correctly" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "SamePkgUfcs.App",
      "package SamePkgUfcs.App\n" + "\n" + "record Wrapper2 { n: Int }\n" +
        "func Wrapper2.unwrap(w: in Wrapper2): Int { w.n }\n" +
        "func main(): Unit { println(Wrapper2.unwrap(Wrapper2(n = 99))) }\n"
    )
  )
  val result = compileAndRun("same_pkg_ufcs", packages, "SamePkgUfcs")
  assertEqualInt(result.exitCode, 0, "same_pkg_ufcs: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "99", "same_pkg_ufcs: stdout=99")
}

// ─── Regression: trailing `defer` in a value-producing block (#4886) ────────
// A `defer` that is the last statement of a value-producing block (the block
// then yields `Unit`) used to build an empty `try {} finally { D }` protected
// region — no statements follow it that could throw — which produced an
// invalid method body (InvalidProgramException at load). The fix runs the
// deferred block inline with no handler when nothing follows it.
test "trailing defer in value-producing block runs and yields Unit" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "TrailingDefer.App",
      "package TrailingDefer.App\n" + "import Std.Collections\n" + "func work(log: in List[Int]): Unit {\n" +
        "  val u = if true { log.add(1); defer { log.add(2) } } else { () }\n" +
        "  u\n" +
        "}\n" +
        "func main(): Unit {\n" +
        "  val log: List[Int] = newList()\n" +
        "  work(log)\n" +
        "  println(log.count.toString())\n" +
        "}\n"
    )
  )
  val result = compileAndRunWithStdlib("trailing_defer", packages, "TrailingDefer")
  assertEqualInt(result.exitCode, 0, "trailing_defer: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "2", "trailing_defer: stdout=2")
}

// ─── Regression: void-typed binding shadowing a non-void binding of the
// same name leaves a stale `fctx.slots` entry (#4943) ──────────────────────
// `lowerLocalPatBindMsil`'s MVoid arm registered the name's logical type as
// MVoid in `fctx.types` but left any earlier `fctx.slots` entry for that name
// in place. The EPath read-site guard checks `fctx.slots` FIRST, so a stale
// slot bypassed the MVoid no-op and loaded through the (now-void-typed) old
// slot — a type/slot mismatch that corrupts the emitted IL.
test "void-typed binding shadowing a non-void binding of the same name does not corrupt codegen state" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "VoidShadow.App",
      "package VoidShadow.App\n" + "func work(): Int {\n" + "  val x = 5\n" + "  val x = println(\"shadowed\")\n" +
        "  x\n" +
        "  6\n" +
        "}\n" +
        "func main(): Unit {\n" +
        "  println(work().toString())\n" +
        "}\n"
    )
  )
  val result = compileAndRun("void_shadow", packages, "VoidShadow")
  assertEqualInt(result.exitCode, 0, "void_shadow: exit 0 (stderr=" + result.stderr + ")")
  val lines = Str.split(Str.trim(result.stdout), "\n")
  assertEqualInt(lines.length, 2, "void_shadow: two output lines")
  assertEqual(lines[0], "shadowed", "void_shadow: println inside the void binding ran")
  assertEqual(lines[1], "6", "void_shadow: work() returns the correct trailing value, uncorrupted by the shadow")
}

// ─── Regression: an aliased qualified call resolved against the wrong
// package scope (#1127) ───────────────────────────────────────────────────
// `import Kernel as K` then `K.verifyJwt(...)` from a `Wrapper` package that
// ALSO declares its own `verifyJwt` wrapping the call. If alias expansion
// (or downstream codegen) resolves the qualified call against the CURRENT
// package's scope rather than `Kernel`'s, `Wrapper.verifyJwt` calls itself
// and infinitely recurses (stack overflow) instead of calling the kernel.
test "alias-qualified call to same-named function in another package resolves to that package" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg("AliasScope.Kernel", "package AliasScope.Kernel\n" + "pub func verifyJwt(x: in Int): Int { x + 1 }\n")
  )
  packages.add(
    mkPkg(
      "AliasScope.Wrapper",
      "package AliasScope.Wrapper\n" + "import AliasScope.Kernel as K\n" +
        "pub func verifyJwt(x: in Int): Int { K.verifyJwt(x) * 10 }\n" +
        "func main(): Unit { println(verifyJwt(4).toString()) }\n"
    )
  )
  val result = compileAndRun("alias_scope", packages, "AliasScope")
  assertEqualInt(result.exitCode, 0, "alias_scope: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "50", "alias_scope: stdout=50 (kernel x+1=5, wrapper *10=50)")
}

// ─── Regression: non-generic alias over Result/Option is a distinct
// instantiation (#3267) ─────────────────────────────────────────────────────
// A function whose declared return type is a non-generic type alias over
// `Result[T, E]` used to construct a differently-instantiated value than
// `Std.Core.Result`, so a downstream `match` fell through both arms and hit
// the "match not exhaustive" runtime trap.
test "function returning non-generic alias over Result matches correctly downstream" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "AliasResult.App",
      "package AliasResult.App\n" + "import Std.Core\n" + "alias IntResult = Result[Int, String]\n" +
        "func mk(a: in Int): IntResult {\n" +
        "  if a > 0 { Ok(a) } else { Err(\"neg\") }\n" +
        "}\n" +
        "func show(r: in Result[Int, String]): String {\n" +
        "  match r {\n" +
        "    case Ok(v) -> \"ok:\" + v.toString()\n" +
        "    case Err(e) -> \"err:\" + e\n" +
        "  }\n" +
        "}\n" +
        "func main(): Unit {\n" +
        "  println(show(mk(3)))\n" +
        "  println(show(mk(-1)))\n" +
        "}\n"
    )
  )
  val result = compileAndRunWithStdlib("alias_result", packages, "AliasResult")
  assertEqualInt(result.exitCode, 0, "alias_result: exit 0 (stderr=" + result.stderr + ")")
  val lines = Str.split(Str.trim(result.stdout), "\n")
  assertEqualInt(lines.length, 2, "alias_result: two output lines")
  assertEqual(lines[0], "ok:3", "alias_result: Ok branch matches correctly")
  assertEqual(lines[1], "err:neg", "alias_result: Err branch matches correctly")
}

// ─── Regression: cross-package `pub alias` still resolves after #6404/#6413
// retired an older alias pre-pass's
// narrower per-site cousin (D-progress-748/D-progress-752) ────────────────
// A package referencing another package's `pub alias` (bare, via `import A`, or
// fully qualified `A.Alias`) takes the checker's resolved type, since the typed
// IR carries no alias name (#6413).  This pins both the bare-name and the
// return-type-flow shapes for a non-function alias (`pub alias Meters = Long`,
// package Kernel) referenced from a sibling package (App): a local annotation, a
// function return type, and arithmetic on a value past Int32's range, which
// proves `Meters` is the 64-bit `Long` and not a bogus in-package
// `MClass("...Meters")`, which would fail to build.
test "cross-package non-function `pub alias` resolves to its target (#6413)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "XPkgAlias.Kernel",
      "package XPkgAlias.Kernel\n" + "\n" + "pub alias Meters = Long\n" + "\n" +
        "pub func addOneMeter(m: in Meters): Meters { m + 1 }\n"
    )
  )
  packages.add(
    mkPkg(
      "XPkgAlias.App",
      "package XPkgAlias.App\n" + "import XPkgAlias.Kernel\n" + "\n" + "func scaleLocal(): Meters {\n" +
        "  val base: Meters = 1000000000000\n" +
        "  addOneMeter(base)\n" +
        "}\n" +
        "\n" +
        "func main(): Unit {\n" +
        "  println(scaleLocal().toString())\n" +
        "}\n"
    )
  )
  val result = compileAndRun("xpkgalias", packages, "XPkgAlias")
  assertEqualInt(result.exitCode, 0, "xpkgalias: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(
    Str.trim(result.stdout),
    "1000000000001",
    "xpkgalias: cross-package bare `Meters` alias erases to Long (64-bit arithmetic, not truncated/garbage)"
  )
}

// ─── Headers typed from the typed IR (docs/70 phase 4, #8894) ──────────────
// Record, union and distinct-type headers are built from the resolved declarations: a generic type's parameters,
// an alias imported from another package, a value type from a package the consumer never imports.
test "type headers: generic type, imported alias and a type the consumer does not import (#8894)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "Hdr.Base",
      "package Hdr.Base\n" + "\n" + "pub type Score = Int range 0 ..= 100\n" + "pub record Point { x: Int; y: Int }\n"
    )
  )
  packages.add(
    mkPkg(
      "Hdr.Lib",
      "package Hdr.Lib\n" + "import Std.Core\n" + "import Std.Collections\n" + "import Hdr.Base\n" + "\n" +
        "pub alias Scores = List[Score]\n" +
        "pub record Box[T] { item: T; all: List[T]; arr: slice[T] }\n" +
        "pub record Holder { at: Point; scores: Scores; box: Box[Score]; table: Map[String, Point] }\n" +
        "pub union Shape[A] {\n  case One(value: A)\n  case Many(values: List[A], at: Point)\n}\n" +
        "pub func mkHolder(): Holder {\n" +
        "  val s: Score = Score.from(42)\n" +
        "  val xs: List[Score] = newList()\n  xs.add(s)\n" +
        "  val m: Map[String, Point] = newMap()\n  m.add(\"a\", Point(x = 1, y = 2))\n" +
        "  Holder(at = Point(x = 3, y = 4), scores = xs, box = Box(item = s, all = xs, arr = [s]), table = m)\n}\n"
    )
  )
  packages.add(
    mkPkg(
      "Hdr.App",
      "package Hdr.App\n" + "import Std.Core\n" + "import Std.Collections\n" + "import Hdr.Lib\n" + "\n" +
        "func main(): Unit {\n" +
        "  val h = mkHolder()\n" +
        "  val sh: Shape[Int] = Many(values = newList(), at = h.at)\n" +
        "  val n = match sh {\n    case Many(_, p) -> p.x + p.y\n    case One(v) -> v\n  }\n" +
        "  println((h.scores.count + h.box.arr.length + h.table.count + n).toString())\n" +
        "  println(h.box.item.toInt().toString())\n" +
        "}\n"
    )
  )
  val result = compileAndRunWithStdlib("hdrtir", packages, "Hdr")
  assertEqualInt(result.exitCode, 0, "hdrtir: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "10\n42", "hdrtir: stdout")
}

// The kernel is listed after the package that uses it, as `lyric-db` lists `Db` before `Db.Kernel.Net`: the headers are
// tokenised before the kernel registers its externs and enums, so they must be typed from the resolved declarations.
test "type and signature headers over a later package's extern type and enum (#8894)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "Ord.Lib",
      "package Ord.Lib\n" + "import Std.Core\n" + "import Ord.Kernel as K\n" + "\n" +
        "pub record Writer { sb: K.Sb; mode: K.Mode }\n" +
        "pub union Step {\n  case Set(mode: K.Mode)\n  case Out(sb: K.Sb)\n}\n" +
        "pub val start: K.Mode = K.Loud\n" +
        "pub func open(mode: in K.Mode): Writer = Writer(sb = K.newSb(), mode = mode)\n" +
        "pub func Writer.put(self: in Writer, s: in String): K.Sb = K.append(self.sb, s)\n" +
        "pub func pick(step: in Step, other: in K.Sb): K.Sb = match step {\n  case Set(_) -> other\n  case Out(sb) -> sb\n}\n"
    )
  )
  packages.add(
    mkPkg(
      "Ord.Kernel",
      "package Ord.Kernel\n" + "\n" + "pub enum Mode { case Quiet; case Loud }\n" +
        "pub extern type Sb = \"System.Text.StringBuilder\"\n" +
        "@externTarget(\"System.Text.StringBuilder..ctor\")\n" +
        "pub func newSb(): Sb = ()\n" +
        "@externInstance\n" +
        "@externTarget(\"System.Text.StringBuilder.Append\")\n" +
        "pub func append(sb: in Sb, s: in String): Sb = ()\n" +
        "@externInstance\n" +
        "@externTarget(\"System.Text.StringBuilder.ToString\")\n" +
        "pub func text(sb: in Sb): String = ()\n"
    )
  )
  packages.add(
    mkPkg(
      "Ord.App",
      "package Ord.App\n" + "import Std.Core\n" + "import Ord.Kernel\n" + "import Ord.Lib\n" + "\n" +
        "func main(): Unit {\n" +
        "  val w = open(start)\n" +
        "  val sb = w.put(\"a\")\n" +
        "  val res = pick(Out(sb = sb), newSb())\n" +
        "  println(text(res))\n" +
        "  println(if w.mode == Loud { \"loud\" } else { \"quiet\" })\n" +
        "}\n"
    )
  )
  val result = compileAndRunWithStdlib("ordtir", packages, "Ord")
  assertEqualInt(result.exitCode, 0, "ordtir: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "a\nloud", "ordtir: stdout")
}

// Headers the typed package alone does not describe: an `@axiom` function has no body, a value-generic protected type
// is a class per length, and an interface's `Self` is an erased slot.  A map entry's fields are those of the standard
// library's generic record.
test "headers: body-less functions, per-length protected types, Self members and library generics (#8894)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "Kinds.Lib",
      "package Kinds.Lib\n" + "import Std.Core\n" + "\n" + "@axiom\n" + "pub func trusted(a: Int): Int\n" +
        "  ensures: result == a\n\n" +
        "protected type Slots[N: Nat] {\n  var used: Int = 0\n\n  entry fill(): Int {\n    used = used + 1\n    used\n  }\n}\n" +
        "pub interface Copies {\n  func copyOf(self: in Self): Self\n}\n" +
        "pub record Cell { v: Int }\n" +
        "impl Copies for Cell {\n  func copyOf(self: in Cell): Cell = Cell(v = self.v + 1)\n}\n" +
        "pub func firstSlot(): Int {\n  val s: Slots[2] = Slots()\n  s.fill()\n}\n"
    )
  )
  packages.add(
    mkPkg(
      "Kinds.App",
      "package Kinds.App\n" + "import Std.Core\n" + "import Std.Collections\n" + "import Kinds.Lib\n" + "\n" +
        "func main(): Unit {\n" +
        "  println(firstSlot().toString())\n" +
        "  println(Cell(v = 6).copyOf().v.toString())\n" +
        "  val m: Map[String, Int] = newMap()\n  m.add(\"k\", 9)\n" +
        "  for e in mapEntries(m) {\n    println(e.key + e.value.toString())\n  }\n" +
        "}\n"
    )
  )
  val result = compileAndRunWithStdlib("hdrkinds", packages, "Kinds")
  assertEqualInt(result.exitCode, 0, "hdrkinds: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "1\n7\nk9", "hdrkinds: stdout")
}

// ─── Regression: cross-package recursive union field resolution (#4726) ────
// A consumer package pattern-matching a recursive union case (whose field
// type references the union itself, e.g. `YSequence(items: List[YamlValue])`)
// defined in a DIFFERENT package used to crash with `Field not found` at
// runtime despite type-checking cleanly. NOTE: this bundles both packages
// into a single compile unit (same assembly); it does not exercise the
// genuinely cross-ASSEMBLY restored-dependency path (a separately compiled
// library DLL linked via metadata restoration) that the original report's
// `Lyric.Cli` / `Lyric.Stdlib.dll` scenario used — that boundary is still
// unverified and tracked in #4726.
test "cross-package recursive union case field binds correctly (same-assembly)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "RecUnion.Lib",
      "package RecUnion.Lib\n" + "import Std.Collections\n" + "pub union Tree {\n" + "  case Leaf(value: Int)\n" +
        "  case Branch(items: List[Tree])\n" +
        "}\n" +
        "pub func mkBranch(): Tree { Branch(items = [Leaf(value = 1), Leaf(value = 2)]) }\n"
    )
  )
  packages.add(
    mkPkg(
      "RecUnion.App",
      "package RecUnion.App\n" + "import RecUnion.Lib as Lib\n" + "func main(): Unit {\n" + "  match Lib.mkBranch() {\n" +
        "    case Lib.Branch(items) -> println(items.count.toString())\n" +
        "    case _ -> println(\"other\")\n" +
        "  }\n" +
        "}\n"
    )
  )
  val result = compileAndRunWithStdlib("rec_union", packages, "RecUnion")
  assertEqualInt(result.exitCode, 0, "rec_union: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "2", "rec_union: stdout=2")
}

// ─── Regression: qualified enum-case pattern with shared case names (#3349) ──
// Two packages each declare an enum with a case named `Same`.  A consumer
// matches on `PackA.Color.Same` and verifies the correct ordinal fires,
// not the ordinal from `PackB.Shape.Same`.  Exercises the PConstructor arm
// in `lowerPatternTestMsil` fixed in PR #3343.
test "qualified enum-case pattern with shared case name" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "QualEnum.Lib",
      "package QualEnum.Lib\n" + "\n" + "pub union Color {\n" + "  case Same\n" + "  case Different\n" + "}\n" + "\n" +
        "pub union Shape {\n" +
        "  case Same\n" +
        "  case Different\n" +
        "}\n"
    )
  )
  packages.add(
    mkPkg(
      "QualEnum.App",
      "package QualEnum.App\n" + "\n" + "import QualEnum.Lib\n" + "\n" + "func main(): Unit {\n" +
        "  val c: Color = Color.Same\n" +
        "  val result = match c {\n" +
        "    case Color.Same -> \"color-same\"\n" +
        "    case Color.Different -> \"color-different\"\n" +
        "  }\n" +
        "  println(result)\n" +
        "  val s: Shape = Shape.Different\n" +
        "  val r2 = match s {\n" +
        "    case Shape.Same -> \"shape-same\"\n" +
        "    case Shape.Different -> \"shape-different\"\n" +
        "  }\n" +
        "  println(r2)\n" +
        "}\n"
    )
  )
  val result = compileAndRun("qualenum", packages, "QualEnum")
  assertEqualInt(result.exitCode, 0, "qualified_enum_case_pattern: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "color-same\nshape-different", "qualified_enum_case_pattern: correct arms fired")
}

// ─── Regression: generic-arg FQN mis-qualified in cross-package generic-union match (#3332) ─
// A generic function returning a user-defined `Outcome[T, VErr]` (modelling
// the same pattern as `Result[T, slice[VErr]]`) where `VErr` is a concrete
// cross-package record type.  Without the fix, the MSIL emitter stored
// `MClass("Lib.T")` (phantom) in funcRetTypes, which the consumer's match
// emitted as an isinst TypeSpec referencing a non-existent CLR type — causing
// both arms to fail the isinst and fall to the "match not exhaustive" panic.
// With the fix, typeExprToMsilGenBody erases generic type vars to MObject in
// TGenericApp type args, so the stored type uses object for T and the real
// Lib.VErr for the concrete arg, and the isinst correctly matches (#3332).
test "generic cross-package union return type round-trips through match" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "GenRes.Lib",
      "package GenRes.Lib\n" + "pub record VErr { message: String }\n" + "pub generic[T, E] union Outcome {\n" +
        "  case Good(value: T)\n" +
        "  case Bad(err: E)\n" +
        "}\n" +
        "pub func wrap[T](value: in T, err: in VErr): Outcome[T, VErr] {\n" +
        "  if err.message.length == 0 { return Good(value = value) }\n" +
        "  return Bad(err = err)\n" +
        "}\n"
    )
  )
  packages.add(
    mkPkg(
      "GenRes.App",
      "package GenRes.App\n" + "import GenRes.Lib\n" + "func main(): Unit {\n" + "  val noErr = VErr(message = \"\")\n" +
        "  val r = wrap(42, noErr)\n" +
        "  match r {\n" +
        "    case Good(v) -> println(v)\n" +
        "    case Bad(_) -> println(\"bad\")\n" +
        "  }\n" +
        "}\n"
    )
  )
  val result = compileAndRun("genres", packages, "GenRes")
  assertEqualInt(result.exitCode, 0, "generic_cross_pkg_union_match: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "42", "generic_cross_pkg_union_match: Good arm fired, v=42")
}

// ─── Regression: generic @externTarget functions with List[Byte] / List[T] signatures compile (#3472/#3473) ─
// Validates that a generic @externTarget function whose parameter and return
// types include `List[Byte]` (bug #3472: sliceElemMsilGenBody Byte→MByte
// preservation) and `List[T]` (bug #3473: missing TGenericApp case in
// typeExprToMsilGenSig) compile without errors and produce a loadable PE.
//
// A @externTarget with a backtick in the target name is kept by the
// monomorphizer as-is (annsKeepGenericExternMono returns true), so both
// addPackageTokens (which calls typeExprToMsilGenBody when declGenerics > 0)
// and lowerFuncMsil (which calls typeExprToMsilGenSig when fnGenerics > 0)
// process the full generic signature.
//
// Without fix #3472: typeExprToMsilGenBody returned MConcreteList(MInt) for
// List[Byte] because the element type fell through typeExprToMsilGenBody(Byte)
// → MInt instead of sliceElemMsilGenBody(Byte) → MByte.
//
// Without fix #3473: typeExprToMsilGenSig had no TGenericApp case so List[T]
// fell through to typeExprToMsilCtx(List[T]) → MConcreteList(MClass("Pkg.T")),
// a phantom TypeSpec referencing a non-existent CLR type, causing an
// InvalidProgramException at load time.
//
// The App's main() does not call the extern functions so no runtime dep on
// the BCL's List constructor is needed; `compileAndRunWithStdlib` is used
// so the type-checker can resolve `List` from stdlib sources.
test "generic @externTarget with List[Byte] and List[T] signatures compile and PE loads" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "GenByteRet.Lib",
      "package GenByteRet.Lib\n" + "import Std.Collections\n" +
        "@externTarget(\"System.Collections.Generic.List`1..ctor\")\n" +
        "pub func mkByteLst[T](tag: in T): List[Byte] = ()\n" +
        "@externTarget(\"System.Collections.Generic.List`1..ctor\")\n" +
        "pub func mkGenLst[T](tag: in T): List[T] = ()\n"
    )
  )
  packages.add(mkPkg("GenByteRet.App", "package GenByteRet.App\n" + "func main(): Unit {\n" + "  println(0)\n" + "}\n"))
  val result = compileAndRunWithStdlib("genbyteret", packages, "GenByteRet")
  assertEqualInt(result.exitCode, 0, "generic_list_byte_return: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "0", "generic_list_byte_return: PE loads and main runs")
}

// Regression for #3841: a property-getter @externTarget used to emit the literal member name instead of the CLR-required `get_` accessor, producing MissingMethodException.
test "externTarget property getter resolves with get_ prefix" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "PropGetter.App",
      "package PropGetter.App\n" + "@externTarget(\"System.Environment.MachineName\")\n" +
        "func machineName(): String = ()\n" +
        "func main(): Unit {\n" +
        "  val n = machineName()\n" +
        "  println((n.length > 0).toString())\n" +
        "}\n"
    )
  )
  val result = compileAndRun("prop_getter", packages, "PropGetter")
  assertEqualInt(result.exitCode, 0, "prop_getter: exit 0 (stderr=" + result.stderr + ")")
  // #5552: Bool.toString() on .NET now pins lowercase "true"/"false" (was
  // the BCL Boolean.ToString() default, "True"), matching the JVM backend.
  assertEqual(Str.trim(result.stdout), "true", "prop_getter: MachineName resolved and non-empty")
}

// Regression for #4980: the compiled-bundle build, hit directly, since this process's CWD sits inside the checkout and would always find the real source tree.  The declarations come from the interfaces `Lyric.Stdlib.dll` embeds (docs/70 phase 5c, D1551).
test "stdlib types are read from the compiled bundle's package interfaces" {
  val arts = Emitter.loadCompiledStdlibArtifacts(false)
  assertTrue(arts.count > 0, "stdlib_from_compiled_bundle: non-empty (compiled Lyric.Stdlib.dll not found?)")
  val noSources: List[String] = newList()
  val pkgs = stdlibImportedPackagesFromSourcesAndArtifacts(noSources, arts)
  var foundOption = false
  var foundResult = false
  for pkg in pkgs {
    if pkg.name == "Std.Core" {
      for it in pkg.items {
        match it.kind {
          case IUnion(decl) -> {
            if decl.name == "Option" {
              foundOption = true
            }
            if decl.name == "Result" {
              foundResult = true
            }
          }
          case _ -> ()
        }
      }
    }
  }
  assertTrue(foundOption, "stdlib_from_compiled_bundle: Std.Core.Option read from the interface")
  assertTrue(foundResult, "stdlib_from_compiled_bundle: Std.Core.Result read from the interface")
}

// #5809/#5825 (D-progress-686), lifted by D1465: an INSTANCE-method call on a value-type generic-declaring extern receiver (e.g.
// `ValueTask`1.get_IsCompletedSuccessfully()`) used to be declined with a build-time `panic`, because the receiver-loading code emitted a
// `castclass` against a VALUETYPE-tagged TypeSpec.  A receiver declared through the closed alias of the struct (`ValueTaskOfObj`) is now passed by
// address (`ldarga`) and the member is reached with `call`, so the build succeeds; the runtime result is pinned in
// `host_generic_value_self_test.l`.  A receiver erased to `object` is still declined, pinned by `generic_extern_valuetype_instance_self_test.l`.
test "instance call on a closed value-type generic extern receiver compiles (D1465)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "ValueTypeInstanceCall.Good",
      "package ValueTypeInstanceCall.Good\n" +
        "extern type ValueTaskOfObj = \"System.Threading.Tasks.ValueTask`1[System.Object]\"\n" +
        "@externInstance\n" +
        "@externTarget(\"System.Threading.Tasks.ValueTask`1.get_IsCompletedSuccessfully\")\n" +
        "func checkCompleted(vt: in ValueTaskOfObj): Bool = ()\n" +
        "func main(): Unit {\n" +
        "  println(0)\n" +
        "}\n"
    )
  )
  val dir = freshTempDir("valuetype_instance_call")
  val dllPath = Path.join(dir, "ValueTypeInstanceCall.dll")
  val stdlibSources: List[String] = newList()
  var panicked = false
  var panicMsg = ""
  try {
    compileProjectToMsil(packages, "ValueTypeInstanceCall", dllPath, stdlibSources)
  } catch Bug as b {
    panicked = true
    panicMsg = b.message
  }
  val built = File.fileExists(dllPath)
  cleanup(dir)
  assertFalse(panicked, "value-type instance-call extern: compileProjectToMsil builds (got: " + panicMsg + ")")
  assertTrue(built, "value-type instance-call extern: the assembly is written")
}

// #6462: end-to-end identity pin for T0119 — the extern static-member
// resolution refusal (`List.empty`-style typo, #6449) escapes the bridge
// carrying its `error[T0119] line:col:` code and the unresolved member's
// FQN in the panic message, which `Lyric.Emitter`'s boundary later turns
// into the structured T0119 diagnostic verbatim.
test "unresolvable extern static member access panics with the spanned T0119 code (#6449)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "ExternMemberTypo.Bad",
      "package ExternMemberTypo.Bad\n" + "extern type MathX = \"System.Math\"\n" + "func main(): Unit {\n" +
        "  println(MathX.PIE)\n" +
        "}\n"
    )
  )
  val dir = freshTempDir("extern_member_typo")
  val dllPath = Path.join(dir, "ExternMemberTypo.dll")
  val stdlibSources: List[String] = newList()
  var panicked = false
  var panicMsg = ""
  try {
    compileProjectToMsil(packages, "ExternMemberTypo", dllPath, stdlibSources)
  } catch Bug as b {
    panicked = true
    panicMsg = b.message
  }
  cleanup(dir)
  assertTrue(panicked, "extern-member typo: compileProjectToMsil panics with the coded refusal")
  assertTrue(
    Str.contains(panicMsg, "error[T0119]"),
    "extern-member typo: the panic carries the T0119 code (got: " + panicMsg + ")"
  )
  assertTrue(
    Str.contains(panicMsg, "System.Math.PIE"),
    "extern-member typo: the panic names the unresolved member (got: " + panicMsg + ")"
  )
}

// #7099, #7204: an unknown method on a `String` receiver is rejected by the
// type checker (T0113, the dotnet surface is closed) before codegen, so the
// build reports the diagnostic and returns false instead of panicking in
// `lowerMethodCallMsil` or emitting a stub that throws when run.  The
// diagnostic text itself is pinned by `typechecker_self_test.l` and the
// reject corpus.
test "unknown method call on a String receiver is rejected at check time, not silently (#7099, #7204)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "UnknownStringMethod.Bad",
      "package UnknownStringMethod.Bad\n" + "func main(): Unit {\n" + "  val s = \"Hello\"\n" +
        "  println(s.toLowerInvariant())\n" +
        "}\n"
    )
  )
  val dir = freshTempDir("unknown_string_method")
  val dllPath = Path.join(dir, "UnknownStringMethod.dll")
  val stdlibSources: List[String] = newList()
  var panicked = false
  var built = true
  try {
    built = compileProjectToMsil(packages, "UnknownStringMethod", dllPath, stdlibSources)
  } catch Bug as b {
    panicked = true
  }
  val wroteDll = File.fileExists(dllPath)
  cleanup(dir)
  assertFalse(panicked, "unknown String method: the checker rejects it, codegen never panics")
  assertFalse(built, "unknown String method: the build fails")
  assertFalse(wroteDll, "unknown String method: no assembly is written")
}

// A real String method (handled by one of `lowerMethodCallMsil`'s
// hardcoded branches) must still compile and run correctly — the #7099 fix
// must not turn every String method call into a build failure.
test "known String methods still compile and run correctly (#7099 regression guard)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "KnownStringMethods.App",
      "package KnownStringMethods.App\n" + "func main(): Unit {\n" + "  val s = \"  Hello World  \"\n" +
        "  println(s.trim())\n" +
        "  println(s.toLower())\n" +
        "  println(s.contains(\"World\"))\n" +
        "}\n"
    )
  )
  val result = compileAndRun("known-string-methods", packages, "KnownStringMethods")
  assertEqualInt(
    result.exitCode,
    0,
    "known_string_methods: exit 0, no false-positive build failure (stderr=" + result.stderr + ")"
  )
  assertEqual(
    Str.trim(result.stdout),
    "Hello World\n  hello world  \ntrue",
    "known_string_methods: trim/toLower/contains all still work"
  )
}

// #7422, #7683: an unknown method on a List/Map/Set receiver used to compile to
// a runtime-throw stub.  The type checker now rejects it (T0113, the collection
// surface is closed) before codegen, so the build reports the diagnostic and
// returns false instead of panicking or writing an assembly.  The diagnostic
// text is pinned by `typechecker_self_test.l` and the reject corpus.
test "unknown method call on a List, Map or Set receiver is rejected at check time (#7422, #7683)" {
  val cases: List[String] = newList()
  cases.add("  val acc: List[Int] = newList()\n  val more: slice[Int] = [1, 2]\n  acc.addRange(more)\n")
  cases.add("  val m: Map[String, Int] = newMap()\n  m.mergeAll(m)\n")
  cases.add("  val s: Set[Int] = newSet()\n  s.unionWith(s)\n")
  var ci = 0
  while ci < cases.count {
    val packages: List[ProjectPackagePayload] = newList()
    packages.add(
      mkPkg(
        "UnknownCollMethod.Bad",
        "package UnknownCollMethod.Bad\n" + "import Std.Collections\n" + "import Std.CollectionsHost\n" +
          "func main(): Unit {\n" +
          cases[ci] +
          "}\n"
      )
    )
    val dir = freshTempDir("unknown_coll_method")
    val dllPath = Path.join(dir, "UnknownCollMethod.dll")
    val stdlibSources = Emitter.findStdlibSources()
    var panicked = false
    var built = true
    try {
      built = compileProjectToMsil(packages, "UnknownCollMethod", dllPath, stdlibSources)
    } catch Bug as b {
      panicked = true
    }
    val wroteDll = File.fileExists(dllPath)
    cleanup(dir)
    assertFalse(panicked, "unknown collection method: the checker rejects it, codegen never panics")
    assertFalse(built, "unknown collection method: the build fails")
    assertFalse(wroteDll, "unknown collection method: no assembly is written")
    ci = ci + 1
  }
}

// #7422: an `@externInstance` binding to a member of `List`1`/`Dictionary`2`
// whose receiver is a concrete Lyric `List[E]`/`Map[K, V]` must cast the
// receiver to its real closed instantiation (`List<byte>`), not the
// `<object,...>` erasure, which threw InvalidCastException on entry.
test "extern instance members of List`1 and Dictionary`2 bind on concrete receivers (#7422)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "GenericExternRecv.App",
      "package GenericExternRecv.App\n" + "import Std.Collections\n" + "@externInstance\n" +
        "@externTarget(\"System.Collections.Generic.List`1.AddRange\")\n" +
        "func listAddRangeBytes(l: in List[Byte], items: in slice[Byte]): Unit = ()\n" +
        "@externInstance\n" +
        "@externTarget(\"System.Collections.Generic.Dictionary`2.TryAdd\")\n" +
        "func dictTryAdd(m: in Map[String, Int], k: in String, v: in Int): Bool = ()\n" +
        "func main(): Unit {\n" +
        "  val acc: List[Byte] = newList()\n" +
        "  acc.add(1u8)\n" +
        "  val more: slice[Byte] = [2u8, 3u8, 250u8]\n" +
        "  listAddRangeBytes(acc, more)\n" +
        "  listAddRangeBytes(acc, more)\n" +
        "  println(toString(acc.count))\n" +
        "  println(toString(acc[3].toInt()))\n" +
        "  val m: Map[String, Int] = newMap()\n" +
        "  println(toString(dictTryAdd(m, \"a\", 7)))\n" +
        "  println(toString(dictTryAdd(m, \"a\", 8)))\n" +
        "  println(toString(m.count))\n" +
        "}\n"
    )
  )
  val result = compileAndRunWithStdlib("generic-extern-recv", packages, "GenericExternRecv")
  assertEqualInt(result.exitCode, 0, "generic extern receiver: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(
    Str.trim(result.stdout),
    "7\n250\ntrue\nfalse\n1",
    "generic extern receiver: AddRange appends in order, TryAdd reports the duplicate"
  )
}

// #6390 regression: a MemberRefParent coded-index column (used by
// MemberRef.class, ECMA-335 §II.24.2.6 tag table 3) switches from a 2-byte
// to a 4-byte wire width the moment the largest table in its tag family
// (TypeDef/TypeRef/ModuleRef/MethodDef/TypeSpec) reaches 2^13 = 8192 rows.
// `Msil.MetadataReader` derives that width dynamically per the row counts it
// reads back out of the `#~` header (spec-correct); before this fix
// `Msil.Tables.serializeTablesStream` always wrote every simple/coded table
// index at a fixed 2 bytes, so once MethodDef crossed 8192 the two sides
// disagreed on the MemberRef row size, corrupting the computed byte offset
// of every table that follows it (StandAloneSig, TypeSpec, Assembly,
// AssemblyRef, and ManifestResource) — the embedded metadata
// resource became unreadable even though it was written correctly.  This
// synthesizes 8200 trivial functions (MethodDef row count 8200 > 8192) in
// one package, plus one call into `Std.Console` (at least one MemberRef
// row so the corrupted column is actually read), and asserts the embedded
// resource still round-trips.
func buildManyTrivialFunctionsSource(count: Int): String {
  val lines: List[String] = newList()
  lines.add("package ResourceWidthRepro6390")
  lines.add("import Std.Console")
  lines.add("")
  lines.add("func useStd(): Unit { Console.print(\"x\") }")
  lines.add("")
  var i = 0
  while i < count {
    lines.add("pub func __repro6390_fn_" + i.toString() + "(): Int { " + i.toString() + " }")
    i = i + 1
  }
  Str.joinList("\n", lines) + "\n"
}

test "large single-package MSIL bundle (MethodDef row count > 8192) still reads its embedded resources (#6390)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(mkPkg("ResourceWidthRepro6390", buildManyTrivialFunctionsSource(8200)))
  val dir = freshTempDir("resource-width-6390")
  val dllPath = Path.join(dir, "ResourceWidthRepro6390.dll")
  // The package imports `Std.Console`, so the stdlib it names is given to the build.
  val stdlibSources = Emitter.findStdlibSources()
  val ok = compileProjectToMsil(packages, "ResourceWidthRepro6390", dllPath, stdlibSources)
  if not ok {
    cleanup(dir)
    panic("large-bundle #6390 repro: compileProjectToMsil returned false")
  }
  match Mdr.openResourceImage(dllPath) {
    case None -> {
      cleanup(dir)
      assertTrue(false, "large-bundle #6390 repro: openResourceImage failed to parse the compiled DLL")
    }
    case Some(ri) -> {
      val names = Mdr.resourceNamesIn(ri)
      cleanup(dir)
      assertTrue(
        names.count >= 1,
        "large-bundle #6390 repro: expected >=1 embedded resource once MethodDef crosses the " +
          "memberRefParentIdx 8192-row coded-index-width threshold, got " +
          names.count.toString()
      )
    }
  }
}

// ─── #6505: wire templates collected from ALIAS-REWRITTEN sources ────────────
// A `pub wire` template whose member inits reference the DECLARING file's
// import alias (`StrAlias.toUpper` under `import Std.String as StrAlias`)
// and a tail-segment package qualifier (`Parse.parseOptInt` under
// `import Std.Parse`) must splice into a consumer package that has NEITHER
// import fully qualified.  Before the fix, collection took the raw parsed
// AST and the spliced qualifiers were rewritten against the CONSUMER's
// import table (which cannot resolve them) — the docs/58 analog of the
// D-progress-781 aspect-template fix.
test "wire template body's import-alias and tail-segment refs splice fully qualified (#6505)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "WireAliasLib",
      "package WireAliasLib\n" + "\n" + "import Std.Core\n" + "import Std.String as StrAlias\n" + "import Std.Parse\n" +
        "\n" +
        "pub wire Base {\n" +
        "  singleton up: String = StrAlias.toUpper(\"wire\")\n" +
        "  singleton num: Int = match Parse.parseOptInt(\"41\") { case Some(n) -> n + 1; case None -> 0 }\n" +
        "  expose up\n" +
        "  expose num\n" +
        "}\n"
    )
  )
  packages.add(
    mkPkg(
      "WireAliasApp",
      "package WireAliasApp\n" + "\n" + "import WireAliasLib\n" + "\n" + "wire Main {\n" +
        "  include WireAliasLib.Base\n" +
        "  expose up\n" +
        "  expose num\n" +
        "}\n" +
        "\n" +
        "func main(): Unit {\n" +
        "  Main.bootstrap()\n" +
        "  println(Main.up() + \"-\" + toString(Main.num()))\n" +
        "}\n"
    )
  )
  val result = compileAndRunWithStdlib("wire-alias-6505", packages, "WireAlias6505")
  assertEqualInt(result.exitCode, 0, "wire-alias splice: exit 0 expected (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "WIRE-42", "template refs resolved through the library's own imports")
}

// ─── #6511 item 3: one InterfaceImpl row per (class, interface) pair ─────────
// `codegenMPackage` used to queue an MPImpl for EVERY entry in the
// bundle-global `cctx.implEntries` on every per-package call, so each later
// package re-emitted every earlier package's impls — duplicate InterfaceImpl
// metadata rows (loader-tolerated, ilverify [MD] errors; 4-package lyric-mq
// carried each impl 4x).  Asserted directly against the emitted metadata via
// Msil.MetadataReader: table 0x09 must hold exactly ONE row for the single
// impl in this two-package bundle.
test "multi-package bundle emits exactly one InterfaceImpl row per impl (#6511)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "ImplDedupLib",
      "package ImplDedupLib\n" + "\n" + "pub interface Greeter {\n" + "  func greet(): String\n" + "}\n" + "\n" +
        "pub record Eng {\n" +
        "  tag: String\n" +
        "}\n" +
        "\n" +
        "impl Greeter for Eng {\n" +
        "  func greet(): String {\n" +
        "    \"hi-\" + self.tag\n" +
        "  }\n" +
        "}\n" +
        "\n" +
        "pub func makeEng(tag: in String): Eng {\n" +
        "  Eng(tag = tag)\n" +
        "}\n"
    )
  )
  packages.add(
    mkPkg(
      "ImplDedupApp",
      "package ImplDedupApp\n" + "\n" + "import ImplDedupLib\n" + "\n" + "func main(): Unit {\n" +
        "  val g = ImplDedupLib.makeEng(\"a\")\n" +
        "  println(g.greet())\n" +
        "}\n"
    )
  )
  val dir = freshTempDir("impl-dedup-6511")
  val dllPath = Path.join(dir, "ImplDedup6511.dll")
  val stdlibSources: List[String] = newList()
  val ok = compileProjectToMsil(packages, "ImplDedup6511", dllPath, stdlibSources)
  if not ok {
    cleanup(dir)
    panic("impl-dedup #6511: compileProjectToMsil returned false")
  }
  val bytes = File.readBytesOrPanic(dllPath)
  cleanup(dir)
  match Mdr.readPe(bytes) {
    case Err(e) -> assertTrue(false, "impl-dedup #6511: readPe failed: " + e)
    case Ok(img) -> {
      match Mdr.readMetadataRoot(img) {
        case Err(e2) -> assertTrue(false, "impl-dedup #6511: readMetadataRoot failed: " + e2)
        case Ok(root) -> {
          match Mdr.readTablesHeader(img, root) {
            case Err(e3) -> assertTrue(false, "impl-dedup #6511: readTablesHeader failed: " + e3)
            case Ok(th) -> {
              val implRows = Mdr.rowCountOf(th, 0x09)
              assertEqualInt(implRows, 1, "exactly one InterfaceImpl row for the bundle's single impl")
            }
          }
        }
      }
    }
  }
}

// ─── #6511 items 1–2: slice-field append via self + Unit `= ()` body ─────────
// Runtime pins for the two other emitter invalid-IL fixes from the #6511
// nest.  Like `slice_array_abi_self_test.l`, the runtime values here were
// (mostly) tolerated by the lenient tier-0 JIT even when the IL was invalid
// — `ilverify` over the emitted DLL (the battery's ilverify sweep, or a
// direct run) is what actually catches a regression:
//   - a record's `slice[T]` field appended through `self` used to route the
//     new backing `List`1<object>` through an `object`-declared local
//     (StackUnexpected at every `Add`);
//   - `pub func ping(): Unit = ()` used to leave the `()` value (`ldnull`)
//     on the stack at a void `ret` (ReturnVoid).
test "slice-field append through self and Unit expression body run correctly (#6511)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "SliceFieldLib",
      "package SliceFieldLib\n" + "\n" + "pub record Entry {\n" + "  name: String\n" + "}\n" + "\n" +
        "pub interface Store {\n" +
        "  func add(e: in Entry): Unit\n" +
        "  func size(): Int\n" +
        "}\n" +
        "\n" +
        "pub record InStore {\n" +
        "  var entries: slice[Entry]\n" +
        "  maxEntries: Int\n" +
        "}\n" +
        "\n" +
        "impl Store for InStore {\n" +
        "  func add(e: in Entry): Unit {\n" +
        "    if self.entries.length < self.maxEntries {\n" +
        "      self.entries = self.entries.append(e)\n" +
        "    } else {\n" +
        "      var trimmed: slice[Entry] = []\n" +
        "      var i: Int = 1\n" +
        "      while i < self.entries.length {\n" +
        "        trimmed = trimmed.append(self.entries[i])\n" +
        "        i = i + 1\n" +
        "      }\n" +
        "      self.entries = trimmed.append(e)\n" +
        "    }\n" +
        "  }\n" +
        "\n" +
        "  func size(): Int {\n" +
        "    return self.entries.length\n" +
        "  }\n" +
        "}\n" +
        "\n" +
        "pub func ping(): Unit = ()\n"
    )
  )
  packages.add(
    mkPkg(
      "SliceFieldApp",
      "package SliceFieldApp\n" + "\n" + "import SliceFieldLib\n" + "\n" + "func main(): Unit {\n" +
        "  SliceFieldLib.ping()\n" +
        "  val s = SliceFieldLib.InStore(entries = [], maxEntries = 2)\n" +
        "  s.add(SliceFieldLib.Entry(name = \"a\"))\n" +
        "  s.add(SliceFieldLib.Entry(name = \"b\"))\n" +
        "  s.add(SliceFieldLib.Entry(name = \"c\"))\n" +
        "  println(s.size())\n" +
        "}\n"
    )
  )
  val result = compileAndRun("slice-field-6511", packages, "SliceField6511")
  assertEqualInt(result.exitCode, 0, "slice-field/unit-body: exit 0 expected (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "2", "capped append through self keeps the last two entries")
}

// #6041: an `extern type` alias declared in one package must never hijack a
// same-named Lyric record's field access in an UNRELATED package that
// doesn't even import the aliasing package.  Before the fix, `externTypeNames`
// was bundle-global — populated from every `extern type` item across the
// whole multi-package build — so PkgA's `extern type FieldInfo = "System.
// Reflection.FieldInfo"` hijacked PkgB's completely unrelated `record
// FieldInfo { name: String }`, and `f.name` on a `PkgB.FieldInfo` value
// mis-resolved as an auto-FFI member read on `System.Reflection.FieldInfo`,
// crashing with "does not match any instance property getter (get_name)".
// Exact repro from the issue.
test "extern type alias in one package does not hijack a same-named Lyric record in another (#6041)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "PkgA6041",
      "package PkgA6041\n" + "\n" + "extern type FieldInfo = \"System.Reflection.FieldInfo\"\n" + "\n" +
        "pub func fieldName(f: in FieldInfo): String {\n" +
        "  f.Name\n" +
        "}\n"
    )
  )
  packages.add(
    mkPkg(
      "PkgB6041",
      "package PkgB6041\n" + "\n" + "pub record FieldInfo {\n" + "  name: String\n" + "}\n" + "\n" +
        "pub func internField(name: in String): FieldInfo {\n" +
        "  FieldInfo(name = name)\n" +
        "}\n" +
        "\n" +
        "pub func fieldNameB(f: in FieldInfo): String {\n" +
        "  f.name\n" +
        "}\n"
    )
  )
  packages.add(
    mkPkg(
      "Main6041",
      "package Main6041\n" + "\n" + "import PkgB6041\n" + "\n" + "func main(): Unit {\n" +
        "  val fi = PkgB6041.internField(\"hello\")\n" +
        "  println(PkgB6041.fieldNameB(fi))\n" +
        "}\n"
    )
  )
  val result = compileAndRun("extern-alias-scope-6041", packages, "ExternAliasScope6041")
  assertEqualInt(result.exitCode, 0, "extern_alias_scope: exit 0 expected (stderr=" + result.stderr + ")")
  assertEqual(
    Str.trim(result.stdout),
    "hello",
    "unrelated package's extern alias did not hijack the Lyric record field"
  )
}

// #6041 (found during investigation): the same bundle-global scoping bug
// hijacked cross-package UNION CASE reference resolution too, in the
// opposite direction from the field-read case above — an extern-type
// qualifier exclusion (added to fix the `RegexOptions.None` collision)
// incorrectly suppressed a genuine Lyric union whose bare name happens to
// match an unrelated package's extern alias.
test "extern type alias in one package does not hijack a same-named Lyric union's case reference in another (#6041)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "PkgC6041",
      "package PkgC6041\n" + "\n" + "extern type Status = \"System.Net.HttpStatusCode\"\n" + "\n" +
        "pub func codeOf(s: in Status): Int {\n" +
        "  s.GetHashCode()\n" +
        "}\n"
    )
  )
  packages.add(
    mkPkg(
      "PkgD6041",
      "package PkgD6041\n" + "\n" + "pub union Status {\n" + "  case Ok\n" + "  case Failed\n" + "}\n" + "\n" +
        "pub func describe(s: in Status): String {\n" +
        "  match s {\n" +
        "    case Ok -> \"ok\"\n" +
        "    case Failed -> \"failed\"\n" +
        "  }\n" +
        "}\n"
    )
  )
  packages.add(
    mkPkg(
      "Main6041B",
      "package Main6041B\n" + "\n" + "import PkgD6041\n" + "\n" + "func main(): Unit {\n" + "  val s = PkgD6041.Ok\n" +
        "  println(PkgD6041.describe(s))\n" +
        "}\n"
    )
  )
  val result = compileAndRun("extern-alias-scope-union-6041", packages, "ExternAliasScopeUnion6041")
  assertEqualInt(result.exitCode, 0, "extern_alias_scope_union: exit 0 expected (stderr=" + result.stderr + ")")
  assertEqual(
    Str.trim(result.stdout),
    "ok",
    "unrelated package's extern alias did not hijack the Lyric union's case reference"
  )
}

// #6689: a QUALIFIED generic type argument (`List[PkgA.Item]`) resolved
// through `typeExprToMsilCtx`'s bare-name-only `resolveTypeFqn` scope-
// priority walk, discarding the qualifier entirely — so a package that
// imports TWO packages each declaring a same-named type (`Item`) resolved
// `List[PkgA.Item]` to whichever candidate happened to win the REFERENCING
// package's own scope-priority tie-break, not necessarily `PkgA`. Silently
// built a `List<PkgB.Item>`-shaped generic instantiation and miscompiled
// every read/write into an `ArrayTypeMismatchException`/
// `InvalidProgramException` at runtime, with no compile-time signal.
test "qualified generic type argument resolves to the exact package named, not scope-priority (#6689)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "Pkg6689A",
      "package Pkg6689A\n" + "pub record Item {\n" + "  x: Int\n" + "}\n" + "pub func mkA(x: in Int): Item {\n" +
        "  Item(x = x)\n" +
        "}\n"
    )
  )
  packages.add(mkPkg("Pkg6689B", "package Pkg6689B\n" + "pub record Item {\n" + "  name: String\n" + "}\n"))
  packages.add(
    mkPkg(
      "Main6689",
      "package Main6689\nimport Std.Collections\n" + "import Pkg6689B\n" + "import Pkg6689A\n" + "\n" +
        "func main(): Unit {\n" +
        "  val xs: List[Pkg6689A.Item] = newList()\n" +
        "  xs.add(Pkg6689A.mkA(1))\n" +
        "  println(xs[0].x)\n" +
        "}\n"
    )
  )
  val result = compileAndRunWithStdlib("qualified-generic-type-arg-6689", packages, "QualifiedGenericTypeArg6689")
  assertEqualInt(
    result.exitCode,
    0,
    "qualified generic type arg (#6689): exit 0 expected (stderr=" + result.stderr + ")"
  )
  assertEqual(Str.trim(result.stdout), "1", "List[Pkg6689A.Item] resolved to Pkg6689A's Item, not Pkg6689B's")
}

// Same shape as above, but the qualified type reference is a RECORD FIELD
// type (the original #6689 repro's actual shape — `Jvm.Driver.BuildRequest`
// carrying `List[Jvm.Zip.ZipEntry]`) rather than a local `val` annotation,
// exercising `collectCtorFields`'s DECLARING-package scope fix
// (`typechecker_exprs.l`) together with the codegen-side fix above.
test "qualified generic type argument in a record field resolves to the exact package named (#6689)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "Pkg6689C",
      "package Pkg6689C\n" + "pub record Item {\n" + "  x: Int\n" + "}\n" + "pub func mkA(x: in Int): Item {\n" +
        "  Item(x = x)\n" +
        "}\n"
    )
  )
  packages.add(mkPkg("Pkg6689D", "package Pkg6689D\n" + "pub record Item {\n" + "  name: String\n" + "}\n"))
  packages.add(
    mkPkg(
      "Pkg6689Wrapper",
      "package Pkg6689Wrapper\nimport Std.Collections\n" + "import Pkg6689C\n" + "\n" + "pub record Wrapper {\n" +
        "  items: List[Item]\n" +
        "}\n"
    )
  )
  packages.add(
    mkPkg(
      "Main6689B",
      "package Main6689B\n" + "import Std.Collections\n" + "import Pkg6689D\n" + "import Pkg6689Wrapper\n" +
        "import Pkg6689C\n" +
        "\n" +
        "func mkList(): List[Pkg6689C.Item] {\n" +
        "  val xs: List[Pkg6689C.Item] = newList()\n" +
        "  xs.add(Pkg6689C.mkA(1))\n" +
        "  xs\n" +
        "}\n" +
        "\n" +
        "func main(): Unit {\n" +
        "  val w = Pkg6689Wrapper.Wrapper(items = mkList())\n" +
        "  println(w.items[0].x)\n" +
        "}\n"
    )
  )
  val result = compileAndRunWithStdlib("qualified-generic-ctor-field-6689", packages, "QualifiedGenericCtorField6689")
  assertEqualInt(
    result.exitCode,
    0,
    "qualified generic ctor field (#6689): exit 0 expected (stderr=" + result.stderr + ")"
  )
  assertEqual(Str.trim(result.stdout), "1", "record field List[Item] resolved to Pkg6689C's Item, not Pkg6689D's")
}

// #6972 (found in review of #6689): a union case's field types are resolved
// lazily on every use, exactly like a record's — `collectCtorFields` was
// fixed to resolve field types under the field-owning symbol's DECLARING
// package scope (#6689), but `unionCaseFieldTypes` (both its construction
// AND pattern-bind call sites) still resolved under whatever scope was
// active at the call site. Confirmed empirically (debug instrumentation)
// that under the project bridge's own registration order this collides:
// `tag`'s bound type resolves `Item` against `Pkg6972Collide` (registered
// after `Pkg6972Owner` in the project's package list) instead of
// `Pkg6972Owner` (the field's OWN declaring package). Neither MSIL nor JVM
// codegen observably differ on a plain field READ here (both re-derive a
// pattern-bound local's runtime layout independently of this particular
// type-checker result) — the defect is only visible where something
// nominally compares the bound type, so this passes `tag` to a function
// requiring exactly `Pkg6972Owner.Item`: a wrong resolution is a hard
// T0043 type-checker error that fails the whole compile.
test "union case field type resolves to the exact package named, not the caller's scope (#6972)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "Pkg6972Owner",
      "package Pkg6972Owner\n" + "pub record Item {\n" + "  x: Int\n" + "}\n" + "pub union Box {\n" +
        "  case Full(tag: Item)\n" +
        "}\n" +
        "pub func mk(x: in Int): Box {\n" +
        "  Full(tag = Item(x = x))\n" +
        "}\n" +
        "pub func needsItem(i: in Item): Int {\n" +
        "  i.x\n" +
        "}\n"
    )
  )
  packages.add(mkPkg("Pkg6972Collide", "package Pkg6972Collide\n" + "pub record Item {\n" + "  name: String\n" + "}\n"))
  packages.add(
    mkPkg(
      "Main6972",
      "package Main6972\n" + "import Pkg6972Owner\n" + "import Pkg6972Collide\n" + "func main(): Int {\n" +
        "  val b = Pkg6972Owner.mk(x = 7)\n" +
        "  match b {\n" +
        "    case Pkg6972Owner.Full(tag) -> println(Pkg6972Owner.needsItem(tag))\n" +
        "  }\n" +
        "  0\n" +
        "}\n"
    )
  )
  val result = compileAndRun("union-case-field-6972", packages, "UnionCaseField6972")
  assertEqualInt(result.exitCode, 0, "union case field (#6972): exit 0 expected (stderr=" + result.stderr + ")")
  assertEqual(
    Str.trim(result.stdout),
    "7",
    "union case field (#6972): tag binds to Pkg6972Owner's Item, not Pkg6972Collide's (needsItem(tag) == 7)"
  )
}

// #6992 (found in review of #6689): a QUALIFIED generic type's own HEAD
// (not just its type arguments) must resolve to the exact package named.
// `resolveTypeFqnQualified` was wired into `typeExprToMsilCtx`'s bare
// `TRef` case, but the `TGenericApp` fallback branch (reached when the
// generic head itself, e.g. `Box` in `PkgA.Box[Int]`, isn't one of the
// special-cased names `List`/`Map`/`Set`/`MapKeyCollection`/
// `MapValueCollection`) still called the unqualified `resolveTypeFqn`,
// leaving the identical hazard open one level up. `Pkg6992A` and
// `Pkg6992B` each declare their OWN unrelated `Box[T]` union (different
// case sets, so a wrong resolution can't coincidentally construct the
// right shape); the qualified generic-head reference (`Pkg6992A.Box[Int]`)
// must appear in the CALLER (`Main6992`, which imports both colliding
// packages) for the bug to be reachable — a bare `Box[Int]` written
// inside `Pkg6992A`'s own file never collides, since tier-1 (a package's
// own declaration) always wins regardless of the bug. Uses a FUNCTION
// PARAMETER type (not a `val` annotation, which codegen derives from the
// initializer expression's own already-correct inferred type rather than
// re-resolving the annotation text) so the qualified head genuinely feeds
// the MSIL method signature — mirroring how #6972's fix was pinned via a
// parameter type rather than a pattern-bound local.
test "qualified generic type HEAD resolves to the exact package named, not scope-priority (#6992)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "Pkg6992A",
      "package Pkg6992A\n" + "pub union Box[T] {\n" + "  case Full(value: T)\n" + "}\n" +
        "pub func mk(x: in Int): Box[Int] {\n" +
        "  Full(value = x)\n" +
        "}\n"
    )
  )
  packages.add(mkPkg("Pkg6992B", "package Pkg6992B\n" + "pub union Box[T] {\n" + "  case Nothing\n" + "}\n"))
  packages.add(
    mkPkg(
      "Main6992",
      "package Main6992\n" + "import Pkg6992A\n" + "import Pkg6992B\n" + "func unwrap(b: in Pkg6992A.Box[Int]): Int {\n" +
        "  match b {\n" +
        "    case Pkg6992A.Full(v) -> v\n" +
        "  }\n" +
        "}\n" +
        "func main(): Int {\n" +
        "  println(unwrap(Pkg6992A.mk(x = 42)))\n" +
        "  0\n" +
        "}\n"
    )
  )
  val result = compileAndRun("qualified-generic-head-6992", packages, "QualifiedGenericHead6992")
  assertEqualInt(result.exitCode, 0, "qualified generic head (#6992): exit 0 expected (stderr=" + result.stderr + ")")
  assertEqual(
    Str.trim(result.stdout),
    "42",
    "qualified generic head (#6992): Pkg6992A.Box[Int] resolves to Pkg6992A's Box, not Pkg6992B's"
  )
}

// #6580: `pipeIsCrossPackageItem` (the shared cross-package item-visibility
// filter `Lyric.Pipeline` — and, before this fix, `Msil.Bridge`/`Jvm.Bridge`/
// `Lyric.LlvmBridge` — used for a project's OWN sibling packages) only ever
// admitted `pub` functions. `internal` is documented (docs/01 §3.1) as
// visible across every package WITHIN THE SAME PROJECT, but a qualified
// cross-package call to an `internal` function used to fail T0020 "unknown
// name" on all three backends because the callee's OWN package never
// contributed its `internal` items to a sibling's checked view at all.
test "qualified call to an internal cross-package function resolves (#6580)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "Pkg6580A",
      "package Pkg6580A\n" + "pub record Handle {\n" + "  id: Int\n" + "}\n" +
        "internal func wrapHandle(id: in Int): Handle {\n" +
        "  Handle(id = id)\n" +
        "}\n"
    )
  )
  packages.add(
    mkPkg(
      "Pkg6580B",
      "package Pkg6580B\n" + "import Pkg6580A\n" + "func main(): Unit {\n" + "  val h = Pkg6580A.wrapHandle(id = 7)\n" +
        "  println(h.id)\n" +
        "}\n"
    )
  )
  val result = compileAndRun("internal-qualified-call-6580", packages, "InternalQualifiedCall6580")
  assertEqualInt(result.exitCode, 0, "internal_qualified_call_6580: exit 0 expected (stderr=" + result.stderr + ")")
  assertEqual(
    Str.trim(result.stdout),
    "7",
    "qualified call to an internal cross-package function returns the right value"
  )
}

// #6886: the lyric-lambda `newLambdaRouter` shape — package A is a single
// segment ("Lambda"), package B is a dotted package whose FIRST segment
// equals A's whole name ("Lambda.Kernel.WebBridge"), B imports A and calls
// A's `internal` zero-arg free function BARE (no qualifier at all). This
// used to fail with `error[T0020] unknown name` (docs/01 §3.1 documents
// `internal` as visible to sibling packages within the same project) —
// already fixed by #6580's `pipeIsCrossPackageItemProject` generalisation
// (D-progress-923); this pins the exact bare-zero-arg-call shape #6886
// reported as a permanent regression guard.
test "internal bare zero-arg call from a dotted sub-package sharing A's prefix resolves (#6886)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "Lambda6886",
      "package Lambda6886\n" + "pub opaque type Thing {\n" + "  x: Int\n" + "}\n" +
        "internal func makeThing(): Thing {\n" +
        "  Thing(x = 1)\n" +
        "}\n" +
        "pub func unwrap(t: in Thing): Int {\n" +
        "  t.x\n" +
        "}\n"
    )
  )
  packages.add(
    mkPkg(
      "Lambda6886.Kernel.WebBridge",
      "package Lambda6886.Kernel.WebBridge\n" + "import Lambda6886\n" + "pub func makeAndUnwrap(): Int {\n" +
        "  val t = makeThing()\n" +
        "  unwrap(t)\n" +
        "}\n"
    )
  )
  packages.add(
    mkPkg(
      "Lambda6886App",
      "package Lambda6886App\n" + "import Lambda6886.Kernel.WebBridge\n" + "func main(): Unit {\n" +
        "  println(Lambda6886.Kernel.WebBridge.makeAndUnwrap())\n" +
        "}\n"
    )
  )
  val result = compileAndRun("internal-bare-dotted-prefix-6886", packages, "InternalBareDottedPrefix6886")
  assertEqualInt(result.exitCode, 0, "internal_bare_dotted_prefix_6886: exit 0 expected (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "1", "internal bare call from dotted sub-package returns the right value")
}

// #6537 residual site 1: `resolveFfiClassTypeRef` (used by `bufFfiType` to
// encode an `@externTarget` FFI method-signature blob) did its own unscoped
// bare-name lookup into the bundle-global `cctx.externTypeNames`, the same
// bug class #6536 fixed at 6 other call sites but out of scope for that PR.
// `System.Console.WriteLine(object)`'s real parameter is `object`; a Lyric
// wrapper declaring `Foo` (an unrelated package's plain record, sharing a
// bare name with a THIRD package's `extern type Foo = "System.Text.
// StringBuilder"` alias) for that position must still encode `object` —
// before the fix, the bare-name collision made `resolveFfiClassTypeRef`
// misresolve the position as `StringBuilder`, and the resulting MemberRef
// matched no real `Console.WriteLine` overload (`MissingMethodException`
// at runtime).
test "extern type alias does not hijack an @externTarget parameter's Lyric record type (#6537 site 1)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "PkgA6537",
      "package PkgA6537\n" + "\n" + "extern type Foo = \"System.Text.StringBuilder\"\n" + "\n" +
        "@externTarget(\"System.Text.StringBuilder..ctor\")\n" +
        "func newFoo(): Foo = ()\n"
    )
  )
  packages.add(
    mkPkg(
      "PkgB6537",
      "package PkgB6537\n" + "\n" + "pub record Foo {\n" + "  n: Int\n" + "}\n" + "\n" + "@externStatic\n" +
        "@externTarget(\"System.Console.WriteLine\")\n" +
        "func printFoo(f: in Foo): Unit = ()\n" +
        "\n" +
        "pub func makeFoo(n: in Int): Foo {\n" +
        "  Foo(n = n)\n" +
        "}\n" +
        "\n" +
        "pub func callPrintFoo(f: in Foo): Unit {\n" +
        "  printFoo(f)\n" +
        "}\n"
    )
  )
  packages.add(
    mkPkg(
      "Main6537A",
      "package Main6537A\n" + "\n" + "import PkgB6537\n" + "\n" + "func main(): Unit {\n" +
        "  PkgB6537.callPrintFoo(PkgB6537.makeFoo(7))\n" +
        "  println(\"done\")\n" +
        "}\n"
    )
  )
  val result = compileAndRun("extern-alias-scope-ffi-sig-6537", packages, "ExternAliasScopeFfiSig6537")
  assertEqualInt(result.exitCode, 0, "extern_alias_scope_ffi_sig: exit 0 expected (stderr=" + result.stderr + ")")
  // `Console.WriteLine(object)` prints the record's default `ToString()`
  // (its FQN) first — proving the real BCL overload was actually reached
  // (a wrongly-StringBuilder-typed signature would match no overload and
  // throw `MissingMethodException` instead) — then the program's own
  // "done" on the next line.
  assertEqual(
    Str.trim(result.stdout),
    "PkgB6537.Foo\ndone",
    "unrelated package's extern alias did not hijack the @externTarget wrapper's own record parameter type"
  )
}

// #6537 residual site 2: `lookupDeclaredClrFqnForTypeExpr` /
// `valueTaskTypeOfFqnMsil` (the `ValueTask<T>`-shaped extern
// return-type special case) had the same unscoped bare-name lookup. A
// plain (non-extern) Lyric function's OWN return type — a genuine record
// whose bare name happens to collide with an unrelated package's `extern
// type X = "System.Threading.Tasks.ValueTask`1[...]"` alias (used
// elsewhere for real async-unwrap purposes) — must never have the
// ValueTask-unwrap special case applied to it: before the fix, the
// collision misrouted this function's ordinary record return through the
// ValueTask-shaped codegen path.
test "extern type alias does not hijack a same-named Lyric record used as an ordinary function's return type (#6537 site 2)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "PkgA6537B",
      "package PkgA6537B\n" + "\n" + "extern type Handle = \"System.Threading.Tasks.ValueTask`1[System.Int32]\"\n" +
        "\n" +
        "@externTarget(\"System.Threading.Tasks.ValueTask`1..ctor\")\n" +
        "func newHandle(n: in Int): Handle = ()\n"
    )
  )
  packages.add(
    mkPkg(
      "PkgB6537B",
      "package PkgB6537B\n" + "\n" + "pub record Handle {\n" + "  n: Int\n" + "}\n" + "\n" +
        "pub func makeHandle(n: in Int): Handle {\n" +
        "  Handle(n = n)\n" +
        "}\n" +
        "\n" +
        "pub func handleValue(h: in Handle): Int {\n" +
        "  h.n\n" +
        "}\n"
    )
  )
  packages.add(
    mkPkg(
      "Main6537B",
      "package Main6537B\n" + "\n" + "import PkgB6537B\n" + "\n" + "func main(): Unit {\n" +
        "  val h = PkgB6537B.makeHandle(9)\n" +
        "  println(PkgB6537B.handleValue(h))\n" +
        "}\n"
    )
  )
  val result = compileAndRun("extern-alias-scope-valuetask-6537", packages, "ExternAliasScopeValueTask6537")
  assertEqualInt(result.exitCode, 0, "extern_alias_scope_valuetask: exit 0 expected (stderr=" + result.stderr + ")")
  assertEqual(
    Str.trim(result.stdout),
    "9",
    "unrelated package's ValueTask-shaped extern alias did not hijack the Lyric record's own return-type handling"
  )
}

// #7811: a default declared in one package and used by a call or
// construction in another widens like the declaring package's own uses (the
// JVM twin lives in `jvm_cross_package_collision_self_test.l`).
test "another package's parameter and field defaults zero-extend a UInt (#7811)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "PkgDefault7811",
      "package PkgDefault7811\n" + "\n" + "pub val gu: UInt = 4000000000u32\n" + "\n" + "pub record Cfg {\n" +
        "  n: Int\n" +
        "  u: ULong = gu\n" +
        "}\n" +
        "\n" +
        "pub func widened(x: in ULong = gu): ULong {\n" +
        "  x\n" +
        "}\n"
    )
  )
  packages.add(
    mkPkg(
      "Main7811",
      "package Main7811\n" + "\n" + "import PkgDefault7811\n" + "\n" + "func main(): Unit {\n" +
        "  println(toString(widened()))\n" +
        "  val c = Cfg(n = 1)\n" +
        "  println(toString(c.u))\n" +
        "}\n"
    )
  )
  val result = compileAndRun("cross-package-default-widening-7811", packages, "CrossPackageDefault7811")
  assertEqualInt(result.exitCode, 0, "cross_package_default_widening: exit 0 expected (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "4000000000\n4000000000", "both defaults zero-extend")
}

// #7777: an importer reads another package's unannotated `pub val` at the
// type the declaring package checked, without re-checking its initialiser
// from the importer's side (where the private helper it calls is invisible,
// which was T0097 at every use).
test "an unannotated pub val over a private helper is readable from another package (#7777)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "PkgVal7777",
      "package PkgVal7777\n" + "\n" + "func helper(): Int {\n" + "  41\n" + "}\n" + "\n" +
        "pub val answer = helper() + 1\n"
    )
  )
  packages.add(
    mkPkg(
      "Main7777",
      "package Main7777\n" + "\n" + "import PkgVal7777\n" + "\n" + "func main(): Unit {\n" + "  println(answer)\n" +
        "  println(answer + 1)\n" +
        "}\n"
    )
  )
  val result = compileAndRun("unannotated-pub-val-private-helper-7777", packages, "UnannotatedPubVal7777")
  assertEqualInt(result.exitCode, 0, "unannotated_pub_val: exit 0 expected (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "42\n43", "read at the declaring package's checked type")
}

// #7820: a call from another package that omits a method's defaulted
// argument splices the default the method declares, with its conversion,
// for a record method and an interface member reached through the interface
// or the concrete type (the JVM twin lives in
// `jvm_cross_package_collision_self_test.l`).
test "another package's method defaults are spliced into a call (#7820)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "PkgMethodDefault7820",
      "package PkgMethodDefault7820\n" + "\n" + "pub val gu: UInt = 4000000000u32\n" + "\n" + "pub record Acc {\n" +
        "  n: Int\n" +
        "  func add(self: in Acc, x: in Int = 5): Int {\n" +
        "    self.n + x\n" +
        "  }\n" +
        "  func wide(self: in Acc, x: in ULong = gu): ULong {\n" +
        "    x\n" +
        "  }\n" +
        "}\n" +
        "\n" +
        "pub interface Shape {\n" +
        "  func area(self: in Self, scale: in Int = 2): Int\n" +
        "}\n" +
        "\n" +
        "pub record Sq {\n" +
        "  s: Int\n" +
        "}\n" +
        "\n" +
        "impl Shape for Sq {\n" +
        "  func area(self: in Sq, scale: in Int = 3): Int {\n" +
        "    self.s * scale\n" +
        "  }\n" +
        "}\n"
    )
  )
  packages.add(
    mkPkg(
      "Main7820",
      "package Main7820\n" + "\n" + "import PkgMethodDefault7820\n" + "\n" + "func areaOf(sh: in Shape): Int {\n" +
        "  sh.area()\n" +
        "}\n" +
        "\n" +
        "func main(): Unit {\n" +
        "  val a = Acc(n = 1)\n" +
        "  println(toString(a.add()))\n" +
        "  println(toString(a.wide()))\n" +
        "  println(toString(Sq(s = 4).area()))\n" +
        "  println(toString(areaOf(Sq(s = 4))))\n" +
        "}\n"
    )
  )
  val result = compileAndRun("cross-package-method-default-7820", packages, "CrossPackageMethodDefault7820")
  assertEqualInt(result.exitCode, 0, "cross_package_method_default: exit 0 expected (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "6\n4000000000\n12\n8", "each call takes the default it resolves through")
}

// ─── Regression: a bare constant read resolves through the reader's imports
// (D204) ─────────────────────────────────────────────────────────────────────
// Two packages declare `limit`; the reader imports only the second.  The bare
// read used to take whichever package registered `limit` first.  A package's
// own non-literal `val` shadows an imported constant of the same name.
test "a bare constant read resolves through the reading package's imports" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(mkPkg("ConstImp.A", "package ConstImp.A\n" + "\n" + "pub val limit: Int = 5\n"))
  packages.add(mkPkg("ConstImp.B", "package ConstImp.B\n" + "\n" + "pub val limit: Int = 7\n"))
  packages.add(
    mkPkg(
      "ConstImp.Own",
      "package ConstImp.Own\n" + "\n" + "import ConstImp.A\n" + "\n" + "func pick(): Int = 40 + 2\n" +
        "val limit: Int = pick()\n" +
        "pub func ownLimit(): Int = limit\n"
    )
  )
  packages.add(
    mkPkg(
      "ConstImp.App",
      "package ConstImp.App\n" + "\n" + "import ConstImp.B\n" + "import ConstImp.Own\n" + "\n" + "func main(): Unit {\n" +
        "  println(limit)\n" +
        "  println(ownLimit())\n" +
        "}\n"
    )
  )
  val result = compileAndRun("constimp", packages, "ConstImp")
  assertEqualInt(result.exitCode, 0, "const_import_resolution: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "7\n42", "const_import_resolution: values")
}

// ─── Regression: a stdlib package's constants and impls reach a consumer
// (D204) ─────────────────────────────────────────────────────────────────────
test "a stdlib constant and a stdlib impl are usable from a consumer package" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "StdImpl.App",
      "package StdImpl.App\n" + "\n" + "import Std.Core\n" + "import Std.JsonRpc\n" + "import Std.JsonRpc.Stdio\n" +
        "\n" +
        "func describe(t: in RpcTransport): String = \"transport\"\n" +
        "\n" +
        "func main(): Unit {\n" +
        "  println(methodNotFound)\n" +
        "  println(Std.JsonRpc.internalError)\n" +
        "  println(describe(newNdjsonTransport()))\n" +
        "}\n"
    )
  )
  val result = compileAndRunWithStdlib("stdimpl", packages, "StdImpl")
  assertEqualInt(result.exitCode, 0, "stdlib_const_impl: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "-32601\n-32603\ntransport", "stdlib_const_impl: values")
}

// ─── #8427: private generic helpers of a pub generic travel with it ──────────
// A `pub` generic is specialised into the package that calls it, so the private generics its
// body reaches (directly, through another helper, or from a lambda) are carried under package-unique
// names.  Two libraries each have a private `step`, which must not collide.
test "a pub generic reaches the private generics of its own package from another package" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "PrivGen.LibA",
      "package PrivGen.LibA\n" + "\n" + "func step[S](x: S, f: (S) -> Int): Int { f(x) + 1 }\n" +
        "func twice[S](x: S, f: (S) -> Int): Int { step(x, f) + step(x, f) }\n" +
        "pub func runA[S](x: S, f: (S) -> Int): Int { twice(x, f) }\n" +
        "pub func viaLambdaA[S](x: S, f: (S) -> Int): Int {\n" +
        "  val body: (Int) -> Int = { n: Int -> twice(x, f) + n }\n" +
        "  body(1)\n" +
        "}\n"
    )
  )
  packages.add(
    mkPkg(
      "PrivGen.LibB",
      "package PrivGen.LibB\n" + "\n" + "func step[S](x: S, f: (S) -> Int): Int { f(x) * 100 }\n" +
        "pub func runB[S](x: S, f: (S) -> Int): Int { step(x, f) }\n"
    )
  )
  packages.add(
    mkPkg(
      "PrivGen.App",
      "package PrivGen.App\n" + "\n" + "import PrivGen.LibA\n" + "import PrivGen.LibB\n" + "\n" +
        "func main(): Unit {\n" +
        "  println(runA(5, { v: Int -> v * 2 }))\n" +
        "  println(viaLambdaA(7, { v: Int -> v + 1 }))\n" +
        "  println(runB(3, { v: Int -> v + 1 }))\n" +
        "}\n"
    )
  )
  val result = compileAndRun("privgen", packages, "PrivGen")
  assertEqualInt(result.exitCode, 0, "private generics: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "22\n19\n400", "each pub generic ran its own package's helpers")
}

// A parameter named like a private generic is not a call to it: the carried body keeps the parameter.
test "a parameter that shadows a private generic helper is left alone" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "PrivShadow.Lib",
      "package PrivShadow.Lib\n" + "\n" + "func helper[S](x: S): S { x }\n" +
        "pub func applyIt[S](helper: (S) -> S, x: S): S { helper(x) }\n" +
        "pub func plain[S](x: S): S { helper(x) }\n"
    )
  )
  packages.add(
    mkPkg(
      "PrivShadow.App",
      "package PrivShadow.App\n" + "\n" + "import PrivShadow.Lib\n" + "\n" + "func main(): Unit {\n" +
        "  println(applyIt({ n: Int -> n + 1 }, 4))\n" +
        "  println(plain(9))\n" +
        "}\n"
    )
  )
  val result = compileAndRun("privshadow", packages, "PrivShadow")
  assertEqualInt(result.exitCode, 0, "shadowing: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "5\n9", "the parameter was called, the helper was carried for the other")
}

// ─── #8427: private non-generic helpers of a pub generic are copied with it ──
// A helper that is self-contained (no module-level value, private type or contract clause) is
// copied into each package that specialises the generic, under a package-unique name, so two
// libraries' private `scale` neither collide nor need to be `pub`.  The helper is reached directly,
// through another helper, and from a lambda.
test "a pub generic reaches the private non-generic helpers of its own package from another package" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "PrivPlain.LibA",
      "package PrivPlain.LibA\n" + "\n" + "func scale(n: Int): Int { n * 10 }\n" +
        "func bump(n: Int): Int { scale(n) + 1 }\n" +
        "pub func runA[S](x: S, f: (S) -> Int): Int { bump(f(x)) }\n" +
        "pub func viaLambdaA[S](x: S, f: (S) -> Int): Int {\n" +
        "  val body: (Int) -> Int = { n: Int -> bump(n) }\n" +
        "  body(f(x))\n" +
        "}\n"
    )
  )
  packages.add(
    mkPkg(
      "PrivPlain.LibB",
      "package PrivPlain.LibB\n" + "\n" + "func scale(n: Int): Int { n * 1000 }\n" +
        "pub func runB[S](x: S, f: (S) -> Int): Int { scale(f(x)) }\n"
    )
  )
  packages.add(
    mkPkg(
      "PrivPlain.App",
      "package PrivPlain.App\n" + "\n" + "import PrivPlain.LibA\n" + "import PrivPlain.LibB\n" + "\n" +
        "func main(): Unit {\n" +
        "  println(runA(5, { v: Int -> v * 2 }))\n" +
        "  println(viaLambdaA(7, { v: Int -> v + 1 }))\n" +
        "  println(runB(3, { v: Int -> v + 1 }))\n" +
        "}\n"
    )
  )
  val result = compileAndRun("privplain", packages, "PrivPlain")
  assertEqualInt(result.exitCode, 0, "private plain helpers: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "101\n81\n4000", "each pub generic ran its own package's helpers")
}

// A parameter named like a private helper is not a call to it: the carried body keeps the parameter.
test "a parameter that shadows a private non-generic helper is left alone" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "PlainShadow.Lib",
      "package PlainShadow.Lib\n" + "\n" + "func helper(n: Int): Int { n + 100 }\n" +
        "pub func applyIt[S](helper: (S) -> S, x: S): S { helper(x) }\n" +
        "pub func plain[S](x: S, f: (S) -> Int): Int { helper(f(x)) }\n"
    )
  )
  packages.add(
    mkPkg(
      "PlainShadow.App",
      "package PlainShadow.App\n" + "\n" + "import PlainShadow.Lib\n" + "\n" + "func main(): Unit {\n" +
        "  println(applyIt({ n: Int -> n + 1 }, 4))\n" +
        "  println(plain(9, { v: Int -> v }))\n" +
        "}\n"
    )
  )
  val result = compileAndRun("plainshadow", packages, "PlainShadow")
  assertEqualInt(result.exitCode, 0, "plain shadowing: exit 0 (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "5\n109", "the parameter was called, the helper was carried for the other")
}

// #7970: a project build resolves a bare name exactly as a single-file check
// does. A package imported only under an alias makes no name visible bare, so
// the bare call is rejected (T0020) and the qualified spelling builds.
test "a bare name from an aliased-only import is rejected in a project build (#7970)" {
  val noActive: List[String] = newList()
  val noDeclared: List[String] = newList()
  val lib = mkPkg("Pkg7970Lib", "package Pkg7970Lib\n\npub func helper(): Int {\n  7\n}\n")
  val bare: List[ProjectPackagePayload] = newList()
  bare.add(lib)
  bare.add(
    mkPkg(
      "Pkg7970Bare",
      "package Pkg7970Bare\n\nimport Pkg7970Lib as L\n\nfunc main(): Unit {\n  println(helper())\n}\n"
    )
  )
  assertFalse(
    compileAndGetSucceeded("aliased-bare-7970", bare, "AliasedBare7970", noActive, noDeclared),
    "helper() through an alias-only import must not build"
  )
  val qualified: List[ProjectPackagePayload] = newList()
  qualified.add(lib)
  qualified.add(
    mkPkg(
      "Pkg7970Qual",
      "package Pkg7970Qual\n\nimport Pkg7970Lib as L\n\nfunc main(): Unit {\n  println(L.helper())\n}\n"
    )
  )
  assertTrue(
    compileAndGetSucceeded("aliased-qualified-7970", qualified, "AliasedQualified7970", noActive, noDeclared),
    "L.helper() builds"
  )
}

// ─────────────────────────────────────────────────────────────────────────────
// Constructor and function names shared across packages by declarations of
// different kinds (#9130).
//
// `Col.A` and `Col.Z` do not import each other and reuse each other's names
// for another kind of declaration (case/record, case/function, record/record
// with another layout, case/case of another union, generic case/record,
// generic record/case, function/case, enum case/enum case at another ordinal,
// distinct type/case).  A call is bound by the package it is written in: its
// own declaration of any kind, then an imported package's, and only then the
// bundle-wide name.  A bare name that was looked up bundle-wide first built
// another package's union case where the caller meant its own function
// (`Token(10)`), or called the function where a case was meant, an
// `InvalidProgramException` or a wrong value at run time.  Every package order
// is built: which declaration holds the bundle-wide name depends on it.
// ─────────────────────────────────────────────────────────────────────────────
// Package Col.A: a case, record, generic case, generic record, function, enum and
// distinct type whose names Col.Z declares as something else.
func collisionSrcA(): String {
  "package Col.A\n" + "\n" + "import Std.Core\n" + "\n" + "pub union Outcome {\n" + "  case Taken\n" +
    "  case Held(freed: Int)\n" +
    "  case Marker(tag: Int)\n" +
    "}\n" +
    "\n" +
    "pub record Widget {\n" +
    "  id: Int\n" +
    "}\n" +
    "\n" +
    "pub union Shape {\n" +
    "  case Circle(r: Int)\n" +
    "  case Square(side: Int)\n" +
    "}\n" +
    "\n" +
    "pub union Wrap[T] {\n" +
    "  case Full(v: T)\n" +
    "  case Empty\n" +
    "}\n" +
    "\n" +
    "pub record Pair[T] {\n" +
    "  left: T\n" +
    "  right: T\n" +
    "}\n" +
    "\n" +
    "pub func Token(n: in Int): Int {\n" +
    "  n * 2\n" +
    "}\n" +
    "\n" +
    "pub enum Color {\n" +
    "  case Red\n" +
    "  case Green\n" +
    "}\n" +
    "\n" +
    "type Meters = Int\n" +
    "\n" +
    "pub func runA(): Int {\n" +
    "  val o = Held(freed = 3)\n" +
    "  val held = match o {\n" +
    "    case Held(f) -> f\n" +
    "    case Taken -> 0\n" +
    "    case Marker(t) -> t\n" +
    "  }\n" +
    "  val m = match Marker(tag = 4) {\n" +
    "    case Marker(t) -> t\n" +
    "    case _ -> 0\n" +
    "  }\n" +
    "  val w = Widget(id = 5)\n" +
    "  val c = match Circle(r = 6) {\n" +
    "    case Circle(r) -> r\n" +
    "    case Square(s) -> s\n" +
    "  }\n" +
    "  val f = match Full(v = 7) {\n" +
    "    case Full(v) -> v\n" +
    "    case Empty -> 0\n" +
    "  }\n" +
    "  val p = Pair(left = 8, right = 9)\n" +
    "  val t = Token(10)\n" +
    "  val col = match Green {\n" +
    "    case Red -> 100\n" +
    "    case Green -> 11\n" +
    "  }\n" +
    "  val d = Meters.from(12)\n" +
    "  held + m + w.id + c + f + p.left + p.right + t + col + d.value\n" +
    "}\n"
}

// Package Col.Z: the mirror image of Col.A.
func collisionSrcZ(): String {
  "package Col.Z\n" + "\n" + "import Std.Core\n" + "\n" + "pub ref record Held {\n" + "  var since: Long\n" + "}\n" +
    "\n" +
    "pub func Marker(n: in Int): Int {\n" +
    "  n + 100\n" +
    "}\n" +
    "\n" +
    "pub record Widget {\n" +
    "  id: Int\n" +
    "  weight: Int\n" +
    "}\n" +
    "\n" +
    "pub union Solid {\n" +
    "  case Circle(radius: Long, depth: Long)\n" +
    "  case Cube(edge: Long)\n" +
    "}\n" +
    "\n" +
    "pub record Full {\n" +
    "  amount: Int\n" +
    "}\n" +
    "\n" +
    "pub union Kind {\n" +
    "  case Pair(a: Int)\n" +
    "  case Single\n" +
    "}\n" +
    "\n" +
    "pub union Lex {\n" +
    "  case Token(text: String)\n" +
    "  case End\n" +
    "}\n" +
    "\n" +
    "pub enum Signal {\n" +
    "  case Green\n" +
    "  case Amber\n" +
    "  case Red\n" +
    "}\n" +
    "\n" +
    "pub union Unit2 {\n" +
    "  case Meters(n: Int)\n" +
    "}\n" +
    "\n" +
    "pub func runZ(): Int {\n" +
    "  val h = Held(since = 0i64)\n" +
    "  h.since = 1i64\n" +
    "  val m = Marker(2)\n" +
    "  val w = Widget(id = 3, weight = 4)\n" +
    "  val c = match Circle(radius = 5i64, depth = 6i64) {\n" +
    "    case Circle(r, d) -> (r + d).toInt()\n" +
    "    case Cube(e) -> e.toInt()\n" +
    "  }\n" +
    "  val f = Full(amount = 7)\n" +
    "  val p = match Pair(a = 8) {\n" +
    "    case Pair(a) -> a\n" +
    "    case Single -> 0\n" +
    "  }\n" +
    "  val t = match Token(text = \"nine\") {\n" +
    "    case Token(s) -> s.length\n" +
    "    case End -> 0\n" +
    "  }\n" +
    "  val col = match Green {\n" +
    "    case Green -> 10\n" +
    "    case Amber -> 200\n" +
    "    case Red -> 300\n" +
    "  }\n" +
    "  val u = match Meters(n = 11) {\n" +
    "    case Meters(n) -> n\n" +
    "  }\n" +
    "  h.since.toInt() + m + w.id + w.weight + c + f.amount + p + t + col + u\n" +
    "}\n"
}

// Calls both packages by qualified name only.
func collisionSrcMainQualified(): String {
  "package Col.Main\n" + "\n" + "import Std.Core\n" + "import Col.A\n" + "import Col.Z\n" + "\n" +
    "func main(): Int {\n" +
    "  println(Col.A.runA().toString())\n" +
    "  println(Col.Z.runZ().toString())\n" +
    "  0\n" +
    "}\n"
}

// Imports Col.A alone and uses its names bare, beside a union of its own whose
// case Widget is a record in both other packages.
func collisionSrcMainBare(): String {
  "package Col.Main\n" + "\n" + "import Std.Core\n" + "import Col.A\n" + "\n" + "union Local {\n" +
    "  case Widget(n: Int)\n" +
    "  case Nothing\n" +
    "}\n" +
    "\n" +
    "func main(): Int {\n" +
    "  println(Col.A.runA().toString())\n" +
    "  val o = Held(freed = 21)\n" +
    "  val held = match o {\n" +
    "    case Held(f) -> f\n" +
    "    case Taken -> 0\n" +
    "    case Marker(t) -> t\n" +
    "  }\n" +
    "  val mk = match Marker(tag = 22) {\n" +
    "    case Marker(t) -> t\n" +
    "    case _ -> 0\n" +
    "  }\n" +
    "  val w = match Widget(n = 23) {\n" +
    "    case Widget(n) -> n\n" +
    "    case Nothing -> 0\n" +
    "  }\n" +
    "  val full = match Full(v = 25) {\n" +
    "    case Full(v) -> v\n" +
    "    case Empty -> 0\n" +
    "  }\n" +
    "  val p = Pair(left = 26, right = 27)\n" +
    "  val t = Token(28)\n" +
    "  val taken = match Taken {\n" +
    "    case Taken -> 29\n" +
    "    case _ -> 0\n" +
    "  }\n" +
    "  println((held + mk + w + full + p.left + p.right + t + taken).toString())\n" +
    "  0\n" +
    "}\n"
}

func collisionPackages(order: in String, main: in String): List[ProjectPackagePayload] {
  val pkgs: List[ProjectPackagePayload] = newList()
  for part in Str.split(order, " ") {
    if part == "A" {
      pkgs.add(mkPkg("Col.A", collisionSrcA()))
    } else if part == "Z" {
      pkgs.add(mkPkg("Col.Z", collisionSrcZ()))
    } else {
      pkgs.add(mkPkg("Col.Main", main))
    }
  }
  pkgs
}

test "a union case is not built as an unrelated package's same-named record (#9130)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(
    mkPkg(
      "Cc.Lib",
      "package Cc.Lib\n" + "pub union TakeOutcome {\n  case Taken\n  case Held(freed: Int)\n}\n" +
        "pub func take(n: in Int): TakeOutcome {\n  if n == 0 {\n    Taken\n  } else {\n    Held(freed = n)\n  }\n}\n"
    )
  )
  packages.add(
    mkPkg(
      "Cc.Main",
      "package Cc.Main\n" + "ref record Held {\n  var since: Long\n}\n" + "func main(): Int {\n" +
        "  val h = Held(since = 0i64)\n" +
        "  h.since = 5i64\n" +
        "  println(h.since.toInt().toString())\n" +
        "  0\n" +
        "}\n"
    )
  )
  val result = compileAndRun("collision-9130-reported", packages, "Cc")
  assertEqualInt(result.exitCode, 0, "exit code (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "5", "Cc.Main.Held is the record; Cc.Lib's case Held(freed) is not in its scope")
}

test "same-named constructors and functions of different kinds resolve in their own package, in every package order (#9130)" {
  for order in ["A M Z", "Z M A", "M A Z", "M Z A", "A Z M", "Z A M"] {
    val result = compileAndRun("collision-9130-qualified", collisionPackages(order, collisionSrcMainQualified()), "ColQ")
    assertEqualInt(result.exitCode, 0, "exit code, package order " + order + " (stderr=" + result.stderr + ")")
    assertEqual(Str.trim(result.stdout), "85\n161", "Col.A.runA() and Col.Z.runZ(), package order " + order)
  }
}

test "bare names of an imported package beat an unimported package's same-named declarations (#9130)" {
  for order in ["A M Z", "Z M A", "M Z A"] {
    val result = compileAndRun("collision-9130-bare", collisionPackages(order, collisionSrcMainBare()), "ColB")
    assertEqualInt(result.exitCode, 0, "exit code, package order " + order + " (stderr=" + result.stderr + ")")
    assertEqual(Str.trim(result.stdout), "85\n229", "Col.A's names used bare from Col.Main, package order " + order)
  }
}

// The typed IR builder resolves a local's annotation a second time; a type written through a bare
// import's last segment (`Bidi.Run` after `import Lib.Bidi`) must expand there too (#8894).
test "a local annotation through a bare import's last segment builds and runs (#8894)" {
  val packages: List[ProjectPackagePayload] = newList()
  packages.add(mkPkg("Tail.Bidi", "package Tail.Bidi\n" + "pub record Run { n: Int }\n"))
  packages.add(
    mkPkg(
      "Tail.App",
      "package Tail.App\n" + "import Tail.Bidi\n" + "func main(): Unit {\n" + "  val r: Bidi.Run = Bidi.Run(n = 2)\n" +
        "  println(toString(r.n))\n" +
        "}\n"
    )
  )
  val result = compileAndRun("tail-annot", packages, "Tail")
  assertEqualInt(result.exitCode, 0, "exit code (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "2", "the record built through the annotation")
}
