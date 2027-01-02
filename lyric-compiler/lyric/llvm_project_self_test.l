//! llvm_project_self_test.l — end-to-end self-test for multi-package native
//! PROJECT builds (#6809): `Lyric.LlvmBridge.compileProjectToNativeWithFlags`
//! compiles several own `NativeSourcePackage` entries plus the bundled
//! stdlib closure into one binary — the same mechanism
//! `Lyric.Emitter.emitNativeProject` / `Lyric.Cli.buildProjectFromManifest`
//! use for `lyric build --manifest ... --target native`'s own
//! `[project.packages]` resolution — and runs the produced binary,
//! asserting its exit code / stdout.
//!
//! Covers: a two-package program where the entry imports a sibling
//! function; the SAME shape with the entry package declared SECOND in the
//! list (the manifest-declaration-order bug this feature's first real build
//! attempt hit — native codegen only scanned `units[0]` for `main`, so a
//! `[project.packages]` table listing the entry package after a sibling
//! silently produced a `main`-less binary; `compileProjectToNativeWithFlags`
//! now reorders so the `func main`-declaring package is always unit 0);
//! cross-package record-type references (`Proj3.Geo` importing a record
//! `Proj3.Model` declares); `[features]`/`@cfg(feature = ...)` gating on a
//! sibling package's item (#6818 — `compileProjectToNativeWithFlags` used
//! to erase every `@cfg(feature = ...)`-gated item unconditionally,
//! ignoring the caller's real `activeFeatures`); a genuinely multi-file
//! `[project.packages]` entry through `Emitter.emitNativeProject`'s own
//! `Lyric.PackageMerge` call (every other case here calls
//! `compileProjectToNativeWithFlags` directly with one file per package,
//! bypassing the merge step); the manifest's `[package].version` being
//! injected as the well-known `version` define (#6821 —
//! `compileProjectToNativeWithFlags` never applied
//! `BD.withWellKnownDefines`, unlike the MSIL/JVM project bridges); and
//! the empty-package-list failure path.
//!
//! Requires `clang` on PATH and a built runtime (`make -C lyric-rt`).
//! Run via native `lyric test` with LYRIC_LOAD_COMPILER=1:
//!   make -C lyric-rt && LYRIC_LOAD_COMPILER=1 lyric test lyric-compiler/lyric/llvm_project_self_test.l
@test_module
package Lyric.LlvmProjectSelfTest

import Std.Core
import Std.Collections
import Std.Testing
import Std.File as File
import Std.Path as Path
import Std.Process as Process
import Std.Environment as Environment
import Std.String as Str
import Std.Uuid as Uuid
import Lyric.Emitter
import Lyric.LlvmBridge
import Lyric.Pipeline as Pipe

// ─────────────────────────────────────────────────────────────────────────────
// Harness.
// ─────────────────────────────────────────────────────────────────────────────
func tempBase(): String {
  Environment.getVarOrDefault("TMPDIR", Environment.getVarOrDefault("TEMP", Environment.getVarOrDefault("TMP", "/tmp")))
}

record RunOutcome {
  exitCode: Int
  stdout: String
  stderr: String = ""
  timedOut: Bool = false
}

func compileAndRunProject(packages: in List[NativeSourcePackage]): RunOutcome {
  val stdlib = findStdlibSourcesNative()
  if stdlib.count == 0 {
    panic("native stdlib sources not found (run from the repo root or set LYRIC_STD_PATH)")
  }
  val dir = Path.join(tempBase(), "lyric-llvm-project-selftest")
  val _ = File.createDir(dir)
  val stem = Path.join(dir, "t_" + Uuid.uuidToString(Uuid.newUuid()))
  val flags: List[String] = newList()
  flags.add("-fsanitize=address")
  val noFeatures: List[String] = newList()
  if not compileProjectToNativeWithFlags(packages, stem, stdlib, "", "0", flags, newList(), noFeatures, noFeatures, "", true) {
    panic("native project compilation failed")
  }
  val noArgs: List[String] = newList()
  match Process.runCapture(stem, noArgs, 60000) {
    case Ok(res) -> RunOutcome(
      exitCode = nativeExitStatus(res.exitCode),
      stdout = res.stdout,
      stderr = res.stderr,
      timedOut = res.timedOut
    )
    case Err(e) -> panic("binary could not be started: " + e)
  }
}

// Like `compileAndRunProject` but threads a real `activeFeatures` set
// through to `compileProjectToNativeWithFlags` (#6818) instead of always
// compiling with none active — returns `None` on a compile failure (the
// caller decides whether that's expected) rather than panicking, since the
// #6818 regression test below needs to assert BOTH outcomes.
func compileAndRunProjectWithFeatures(
  packages: in List[NativeSourcePackage], activeFeatures: in List[String]
): Option[RunOutcome] {
  val stdlib = findStdlibSourcesNative()
  if stdlib.count == 0 {
    panic("native stdlib sources not found (run from the repo root or set LYRIC_STD_PATH)")
  }
  val dir = Path.join(tempBase(), "lyric-llvm-project-selftest")
  val _ = File.createDir(dir)
  val stem = Path.join(dir, "t_" + Uuid.uuidToString(Uuid.newUuid()))
  val flags: List[String] = newList()
  flags.add("-fsanitize=address")
  val noDeclared: List[String] = newList()
  if not compileProjectToNativeWithFlags(packages, stem, stdlib, "", "0", flags, newList(), activeFeatures, noDeclared, "", true) {
    return None
  }
  val noArgs: List[String] = newList()
  match Process.runCapture(stem, noArgs, 60000) {
    case Ok(res) -> Some(
      value = RunOutcome(
        exitCode = nativeExitStatus(res.exitCode),
        stdout = res.stdout,
        stderr = res.stderr,
        timedOut = res.timedOut
      )
    )
    case Err(e) -> panic("binary could not be started: " + e)
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Tests.
// ─────────────────────────────────────────────────────────────────────────────
test "two-package project: entry package first, imports a sibling function (ASan)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "Proj.App",
      sources = [
        "package Proj.App\n" + "import Proj.Greeter\n" + "import Std.Console as Console\n" +
          "func main(): Int {\n" +
          "  Console.println(greet(\"native\"))\n" +
          "  0\n" +
          "}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Proj.Greeter",
      sources = [
        "package Proj.Greeter\n" + "pub func greet(name: in String): String {\n" + "  \"hi \" + name\n" +
          "}\n"
      ]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(outcome.exitCode, 0, "two-package project exit code")
  assertTrue(Str.contains(outcome.stdout, "hi native"), "sibling package function output made it to stdout")
}

// A name two packages declare, one of them package-private: the type checker binds the
// exported one (the private one is not visible from another package), and the call has to
// call that package's function (docs/70 phase 2d).
test "a package-private function of an imported package does not capture a bare call (ASan)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "Sel.App",
      sources = [
        "package Sel.App\n" + "import Sel.A\n" + "import Sel.B\n" + "import Std.Console as Console\n" +
          "func main(): Int {\n" +
          "  Console.println(pick())\n" +
          "  0\n" +
          "}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Sel.A",
      sources = [
        "package Sel.A\n" + "pub func other(): Int {\n" + "  0\n" + "}\n" + "func pick(): String {\n" +
          "  \"from A\"\n" +
          "}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Sel.B",
      sources = ["package Sel.B\n" + "pub func pick(): String {\n" + "  \"from B\"\n" + "}\n"]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(outcome.exitCode, 0, "private-versus-exported project exit code")
  assertTrue(Str.contains(outcome.stdout, "from B"), "the exported function ran (stdout=" + outcome.stdout + ")")
}

// The same shape with different return types: the call binds the exported `Char`
// function, so the concatenation prints a character, not the private `Int`'s number.
test "a bare call's Char-ness comes from the function the checker resolved it to (ASan)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "Sel2.App",
      sources = [
        "package Sel2.App\n" + "import Sel2.A\n" + "import Sel2.B\n" + "import Std.Console as Console\n" +
          "func main(): Int {\n" +
          "  Console.println(\"x\" + pick())\n" +
          "  0\n" +
          "}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Sel2.A",
      sources = [
        "package Sel2.A\n" + "pub func other(): Int {\n" + "  0\n" + "}\n" + "func pick(): Int {\n" + "  66\n" +
          "}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Sel2.B",
      sources = ["package Sel2.B\n" + "pub func pick(): Char {\n" + "  'B'\n" + "}\n"]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(outcome.exitCode, 0, "private-versus-exported Char project exit code")
  assertTrue(
    Str.contains(outcome.stdout, "xB"),
    "the exported Char function's character printed (stdout=" + outcome.stdout + ")"
  )
}

// The exported function reaches the entry through a facade's `pub use`, not a direct
// import, so the call has to bind it although the entry imports only the facade.
test "a bare call through a facade's pub use binds the re-exported function (ASan)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "Sel3.App",
      sources = [
        "package Sel3.App\n" + "import Sel3.A\n" + "import Sel3.F\n" + "import Std.Console as Console\n" +
          "func main(): Int {\n" +
          "  Console.println(pick())\n" +
          "  0\n" +
          "}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Sel3.A",
      sources = [
        "package Sel3.A\n" + "pub func other(): Int {\n" + "  0\n" + "}\n" + "func pick(): String {\n" +
          "  \"from A\"\n" +
          "}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Sel3.B",
      sources = ["package Sel3.B\n" + "pub func pick(): String {\n" + "  \"from B\"\n" + "}\n"]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Sel3.F",
      sources = [
        "package Sel3.F\n" + "import Sel3.B\n" + "pub use Sel3.B\n" + "pub func marker(): Int {\n" + "  0\n" +
          "}\n"
      ]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(outcome.exitCode, 0, "facade project exit code")
  assertTrue(Str.contains(outcome.stdout, "from B"), "the re-exported function ran (stdout=" + outcome.stdout + ")")
}

// #8417: instantiating a `pub` generic of another package compiles its body in the caller's
// package, and that body may call a PRIVATE generic of its own package (here `twice`, reached
// from `pub func run` both directly and through a lambda).  Before the fix the private generic
// was not carried with the package, so codegen could not resolve `twice/2` (N0007).
test "pub generic calls a private generic of its own package from another package (ASan)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "Priv.App",
      sources = [
        "package Priv.App\n" + "import Priv.Lib\n" + "import Std.Console as Console\n" +
          "func main(): Int {\n" +
          "  Console.println(\"run=\" + run(5, { v: Int -> v * 2 }).toString())\n" +
          "  Console.println(\"viaLambda=\" + runViaLambda(7, { v: Int -> v + 1 }).toString())\n" +
          "  0\n" +
          "}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Priv.Lib",
      sources = [
        "package Priv.Lib\n" + "func twice[S](x: S, f: (S) -> Int): Int {\n" + "  f(x) + f(x)\n" + "}\n" +
          "pub func run[S](x: S, f: (S) -> Int): Int {\n" +
          "  twice(x, f)\n" +
          "}\n" +
          "pub func runViaLambda[S](x: S, f: (S) -> Int): Int {\n" +
          "  val body: (Int) -> Int = { n: Int -> twice(x, f) + n }\n" +
          "  body(1)\n" +
          "}\n"
      ]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(outcome.exitCode, 0, "private-generic project exit code")
  assertTrue(Str.contains(outcome.stdout, "run=20"), "pub generic reached its private generic helper")
  assertTrue(Str.contains(outcome.stdout, "viaLambda=17"), "a lambda inside the pub generic reached it too")
}

// #8421: two enums in two packages share the case names `Text` and `Select` at different
// ordinals.  The match scrutinee is a field of a record from the other package, so the arms
// resolve against the field's own enum, not the first enum with a case of that name.
test "bare case names of two enums in different packages resolve per scrutinee (ASan)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "Enum.App",
      sources = [
        "package Enum.App\n" + "import Enum.Widgets\n" + "import Enum.Forms\n" +
          "import Std.Console as Console\n" +
          "func main(): Int {\n" +
          "  Console.println(\"widget=\" + widgetName(Widget(kind = WidgetKind.Select)))\n" +
          "  Console.println(\"field=\" + fieldName(Field(kind = InputKind.Text)))\n" +
          "  0\n" +
          "}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Enum.Forms",
      sources = [
        "package Enum.Forms\n" + "pub enum InputKind {\n" + "  case Text\n" + "  case Select\n" + "}\n" +
          "pub record Field {\n" +
          "  kind: InputKind\n" +
          "}\n" +
          "pub func fieldName(f: in Field): String {\n" +
          "  match f.kind {\n" +
          "    case Text -> \"text\"\n" +
          "    case Select -> \"select\"\n" +
          "  }\n" +
          "}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Enum.Widgets",
      sources = [
        "package Enum.Widgets\n" + "pub enum WidgetKind {\n" + "  case Select\n" + "  case Text\n" + "}\n" +
          "pub record Widget {\n" +
          "  kind: WidgetKind\n" +
          "}\n" +
          "pub func widgetName(w: in Widget): String {\n" +
          "  match w.kind {\n" +
          "    case Select -> \"select\"\n" +
          "    case Text -> \"text\"\n" +
          "  }\n" +
          "}\n"
      ]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(outcome.exitCode, 0, "two-enum project exit code")
  assertTrue(Str.contains(outcome.stdout, "widget=select"), "WidgetKind.Select matched its own Select arm")
  assertTrue(Str.contains(outcome.stdout, "field=text"), "InputKind.Text matched its own Text arm")
}

// #6580 (native parity): a qualified call to an `internal` (not `pub`)
// function declared in a sibling own-project package must resolve. Before
// the fix, `pipeIsCrossPackageItemProject`'s pub-only predecessor
// (`pipeIsCrossPackageItem`) excluded `internal` items from every own-project
// sibling package's `ImportedPackage` surface — the identical bug fixed on
// MSIL/JVM in this same PR, mirrored here as a SUGGESTION from `claude-review`
// asking for native-target coverage to match.
// Module-level `val`s with non-literal initializers are static globals filled
// in before `main`: a record with `var` state shared by every function (identity
// preserved), a generic-initialised map, a sibling package's global read across
// the package boundary, and a global whose initializer reads another (init order).
test "module-level val with a non-literal initializer is a shared static global (ASan)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "Glob.App",
      sources = [
        "package Glob.App\n" + "import Glob.Store\n" + "import Glob.Store as Store\n" + "import Std.Core\n" +
          "import Std.Collections\n" +
          "import Std.Console as Console\n" +
          "record Counter {\n" +
          "  var n: Int = 0\n" +
          "  label: String = \"c\" + \"tr\"\n" +
          "}\n" +
          "val counter: Counter = Counter()\n" +
          "val registry: Map[String, Counter] = newMap()\n" +
          "val derived: Int = base() + 1\n" +
          "func base(): Int {\n" +
          "  counter.n + 41\n" +
          "}\n" +
          "func bump(): Unit {\n" +
          "  counter.n = counter.n + 1\n" +
          "}\n" +
          "func main(): Int {\n" +
          "  bump()\n" +
          "  bump()\n" +
          "  registry.add(\"a\", counter)\n" +
          "  bump()\n" +
          "  match mapGet(registry, \"a\") {\n" +
          "    case Some(c) -> Console.println(c.label + \"=\" + c.n.toString())\n" +
          "    case None -> Console.println(\"missing\")\n" +
          "  }\n" +
          "  Console.println(\"derived=\" + derived.toString())\n" +
          "  Console.println(\"store=\" + storeCount().toString())\n" +
          "  Console.println(Store.banner)\n" +
          "  Console.println(pick(\"picked\"))\n" +
          "  0\n" +
          "}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Glob.Store",
      sources = [
        "package Glob.Store\n" + "record Box {\n" + "  var count: Int = 7\n" + "}\n" +
          "val box: Box = Box()\n" +
          "pub val banner: String = \"store-banner\"\n" +
          "pub func pick[T](x: in T): T {\n" +
          "  x\n" +
          "}\n" +
          "pub func storeCount(): Int {\n" +
          "  box.count = box.count + 1\n" +
          "  box.count\n" +
          "}\n"
      ]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(outcome.exitCode, 0, "module global project exit code")
  assertTrue(Str.contains(outcome.stdout, "ctr=3"), "a record global keeps identity and mutations across functions")
  assertTrue(
    Str.contains(outcome.stdout, "derived=42"),
    "a global's initializer ran before main and read another global"
  )
  assertTrue(Str.contains(outcome.stdout, "store=8"), "a sibling package's global is shared across calls")
  assertTrue(Str.contains(outcome.stdout, "store-banner"), "a package-qualified module value resolves")
  assertTrue(Str.contains(outcome.stdout, "picked"), "a generic function of a sibling package is callable")
}

test "two-package project: qualified call to an internal sibling-package function resolves (#6580)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "Proj5.App",
      sources = [
        "package Proj5.App\n" + "import Proj5.Lib\n" + "func main(): Int {\n" + "  Proj5.Lib.helper(40)\n" +
          "}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Proj5.Lib",
      sources = ["package Proj5.Lib\n" + "internal func helper(n: in Int): Int {\n" + "  n + 2\n" + "}\n"]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(outcome.exitCode, 42, "qualified call to a sibling package's internal function resolves and runs")
}

test "two-package project: entry package declared SECOND still becomes the binary's main (ASan, #6809)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "Proj2.Helper",
      sources = ["package Proj2.Helper\n" + "pub func doubled(n: in Int): Int {\n" + "  n * 2\n" + "}\n"]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Proj2.App",
      sources = ["package Proj2.App\n" + "import Proj2.Helper\n" + "func main(): Int {\n" + "  doubled(21)\n" + "}\n"]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(outcome.exitCode, 42, "entry package declared second still supplies main (doubled(21) == 42)")
}

test "three-package project: a sibling package references another sibling's record type across the bundle (ASan)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "Proj3.Model",
      sources = ["package Proj3.Model\n" + "pub record Point {\n" + "  x: Int\n" + "  y: Int\n" + "}\n"]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Proj3.Geo",
      sources = [
        "package Proj3.Geo\n" + "import Proj3.Model\n" + "pub func sumCoords(p: in Point): Int {\n" +
          "  p.x + p.y\n" +
          "}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Proj3.App",
      sources = [
        "package Proj3.App\n" + "import Proj3.Model\n" + "import Proj3.Geo\n" + "func main(): Int {\n" +
          "  val p = Point(x = 10, y = 32)\n" +
          "  sumCoords(p)\n" +
          "}\n"
      ]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(outcome.exitCode, 42, "cross-package record type reference (Point.x + Point.y == 42)")
}

// A generic type's instance is laid out from its typed declaration (#8894): field types come from the declaring
// package even where the user of the instance imports neither them nor an alias they were written with.
test "generic records, unions and interfaces take their field types from their declarations across packages (ASan)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "G.Base",
      sources = [
        "package G.Base\n" + "pub record Vec2 {\n" + "  x: Int\n" + "  y: Int\n" + "}\n" +
          "pub alias Point = Vec2\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "G.Lib",
      sources = [
        "package G.Lib\n" + "import G.Base\n" + "pub record Tagged[T] {\n" + "  at: Point\n" + "  item: T\n" +
          "}\n" +
          "pub union Shape[T] {\n" +
          "  case Empty\n" +
          "  case At(p: Point, v: T)\n" +
          "}\n" +
          "pub record Sized[T] {\n" +
          "  count: Nat\n" +
          "  v: T\n" +
          "}\n" +
          "pub interface Holder[T] {\n" +
          "  func get(): T\n" +
          "}\n" +
          "pub record Box[T] {\n" +
          "  v: T\n" +
          "}\n" +
          "impl[T] Holder[T] for Box[T] {\n" +
          "  func get(): T = self.v\n" +
          "}\n" +
          "pub func tagged(n: in Int): Tagged[Int] {\n" +
          "  Tagged(at = Vec2(x = n, y = n + 1), item = n + 2)\n" +
          "}\n" +
          "pub func shape(n: in Int): Shape[Int] {\n" +
          "  At(Vec2(x = n, y = n), n)\n" +
          "}\n" +
          "pub func held(h: in Holder[Option[Int]]): Int {\n" +
          "  match h.get() {\n" +
          "    case Some(v) -> v\n" +
          "    case None -> 0\n" +
          "  }\n" +
          "}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "G.App",
      sources = [
        "package G.App\n" + "import G.Lib\n" + "import Std.Core\n" + "func main(): Int {\n" +
          "  val t = tagged(1)\n" +
          "  val a = t.at.x + t.at.y + t.item\n" +
          "  val b = match shape(2) {\n" +
          "    case Empty -> 0\n" +
          "    case At(p, v) -> p.x + p.y + v\n" +
          "  }\n" +
          "  val s = Sized(count = 3.toNat(), v = 4)\n" +
          "  val c = if s.count.toInt() == 3 { s.v } else { 0 }\n" +
          "  val d = held(Box(v = Some(value = 22)))\n" +
          "  a + b + c + d\n" +
          "}\n"
      ]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(outcome.exitCode, 38, "6 + 6 + 4 + 22")
}

// An `impl` of an imported type alias implements the aliased type (#10454): its methods are found both through
// the interface and on the concrete value.
test "an impl of an imported alias, chained alias or package-qualified type dispatches (ASan)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "A.Base",
      sources = [
        "package A.Base\n" + "pub record Cell {\n" + "  v: Int\n" + "}\n" + "pub union Pick {\n" +
          "  case One\n" +
          "  case Two\n" +
          "}\n" +
          "pub alias Slot = Cell\n" +
          "pub alias Choice = Pick\n" +
          "pub record Mark {\n" +
          "  v: Int\n" +
          "}\n" +
          "pub alias First = Mark\n" +
          "pub alias Second = First\n" +
          "pub record Plain {\n" +
          "  v: Int\n" +
          "}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "A.App",
      sources = [
        "package A.App\n" + "import A.Base\n" + "import Std.Core\n" + "interface Weighed {\n" +
          "  func weight(): Int\n" +
          "}\n" +
          "impl Weighed for Slot {\n" +
          "  func weight(): Int = self.v\n" +
          "}\n" +
          "impl Weighed for Choice {\n" +
          "  func weight(): Int {\n" +
          "    match self {\n" +
          "      case One -> 1\n" +
          "      case Two -> 2\n" +
          "    }\n" +
          "  }\n" +
          "}\n" +
          "impl Weighed for Second {\n" +
          "  func weight(): Int = self.v\n" +
          "}\n" +
          "impl Weighed for A.Base.Plain {\n" +
          "  func weight(): Int = self.v\n" +
          "}\n" +
          "func weigh(w: in Weighed): Int = w.weight()\n" +
          "func main(): Int {\n" +
          "  val c = Cell(v = 10)\n" +
          "  val m = Mark(v = 4)\n" +
          "  val p = Plain(v = 8)\n" +
          "  weigh(c) + c.weight() + weigh(Two) * 100 + weigh(m) + p.weight()\n" +
          "}\n"
      ]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(outcome.exitCode, 232, "10 + 10 + 2 * 100 + 4 + 8")
}

test "an alias of a renamed-import type and a cross-package lambda-typed alias (ASan, #8894)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "AlN.App",
      sources = [
        "package AlN.App\n" + "import Std.Core\n" + "import Std.Console as Console\n" + "import AlN.One\n" +
          "import AlN.Two as T\n" +
          "import AlN.Ops\n" +
          "alias Pick = T.Seed\n" +
          "func main(): Int {\n" +
          "  val n = 5\n" +
          "  val g: Op = { x: Int -> x + n }\n" +
          "  Console.println(toString(Pick.base()))\n" +
          "  Console.println(toString(apply(g, 20)))\n" +
          "  0\n" +
          "}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "AlN.One",
      sources = [
        "package AlN.One\n" + "pub record Seed {\n" + "  n: Int\n" + "}\n" +
          "pub func Seed.base(): Int { 1 }\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "AlN.Two",
      sources = [
        "package AlN.Two\n" + "pub record Seed {\n" + "  n: Int\n" + "}\n" +
          "pub func Seed.base(): Int { 2 }\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "AlN.Ops",
      sources = [
        "package AlN.Ops\n" + "pub alias Op = (Int) -> Int\n" +
          "pub func apply(f: in Op, v: in Int): Int { f(v) }\n"
      ]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(outcome.exitCode, 0, "exit code; stdout: " + outcome.stdout)
  assertTrue(Str.contains(outcome.stdout, "2\n25"), "Two's Seed and the lambda through the alias: " + outcome.stdout)
}

// A qualified `P.Alias` in an impl header means `P`'s alias even when another imported package declares an alias of
// the same name, and a `pub` signature may name an alias its own package keeps private (#8894).
test "qualified aliases resolve in their package and a private alias in a pub signature works (ASan)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "Q.Left",
      sources = [
        "package Q.Left\n" + "pub record Cell {\n" + "  v: Int\n" + "}\n" + "pub alias Slot = Cell\n" +
          "alias Hidden = Int\n" +
          "pub func twice(n: in Hidden): Hidden = n * 2\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Q.Right",
      sources = ["package Q.Right\n" + "pub record Other {\n" + "  v: Int\n" + "}\n" + "pub alias Slot = Other\n"]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Q.App",
      sources = [
        "package Q.App\n" + "import Q.Left\n" + "import Q.Right\n" + "import Std.Core\n" +
          "interface Weighed {\n" +
          "  func weight(): Int\n" +
          "}\n" +
          "impl Weighed for Q.Left.Slot {\n" +
          "  func weight(): Int = self.v\n" +
          "}\n" +
          "impl Weighed for Q.Right.Slot {\n" +
          "  func weight(): Int = self.v * 100\n" +
          "}\n" +
          "func weigh(w: in Weighed): Int = w.weight()\n" +
          "func main(): Int {\n" +
          "  weigh(Cell(v = 3)) + weigh(Other(v = 1)) + twice(20)\n" +
          "}\n"
      ]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(outcome.exitCode, 143, "3 + 100 + 40")
}

test "project build honors [features]/@cfg(feature = ...) gating on a sibling package's item (#6818)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "Proj4.Extra",
      sources = [
        "package Proj4.Extra\n" + "\n" + "@cfg(feature = \"extra\")\n" + "pub func value(): Int {\n" +
          "  42\n" +
          "}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Proj4.App",
      sources = ["package Proj4.App\n" + "import Proj4.Extra\n" + "func main(): Int {\n" + "  value()\n" + "}\n"]
    )
  )
  // With "extra" inactive, `value` is erased, so the call to it is an
  // unknown name (T0020) and the build fails at the type check, before
  // codegen (#7910).
  val noFeatures: List[String] = newList()
  match compileAndRunProjectWithFeatures(pkgs, noFeatures) {
    case Some(_) -> panic("an @cfg(feature = \"extra\")-gated call must fail to compile when \"extra\" is inactive")
    case None -> ()
  }
  val extraOnly: List[String] = newList()
  extraOnly.add("extra")
  val withFeature = compileAndRunProjectWithFeatures(pkgs, extraOnly)
  match withFeature {
    case Some(res) -> assertEqualInt(res.exitCode, 42, "activating \"extra\" includes the gated function (== 42)")
    case None -> panic("compilation must succeed once \"extra\" is active")
  }
}

test "two-package project: same-bare-name interfaces from different packages panic with a clear ambiguity error (#4900)" {
  // Every own project package is fully lowered (`lowerAll = true`, #6809),
  // so two DIFFERENT packages each declaring an interface named `Shape`
  // both register with `registerIfaceInfo` — this was previously
  // unreachable (native multi-package builds didn't exist, and even a
  // single-package native build never had two same-bare-name interfaces in
  // scope at once) but is now a real possibility. `typeToN`'s `TRef` case
  // joins a single-segment type path to itself, so an unqualified `Shape`
  // reference is resolved ENTIRELY by the bare-name key — silently
  // overwriting it with whichever interface registers last would route
  // calls through the wrong vtable with no diagnostic. Assert this fails
  // loudly at registration instead.
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "Proj6.Shapes1",
      sources = [
        "package Proj6.Shapes1\n" + "pub interface Shape {\n" + "  func area(self: in Self): Int\n" + "}\n" +
          "pub record Square {\n" +
          "  side: Int\n" +
          "}\n" +
          "impl Shape for Square {\n" +
          "  func area(self: in Self): Int {\n" +
          "    self.side * self.side\n" +
          "  }\n" +
          "}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Proj6.Shapes2",
      sources = [
        "package Proj6.Shapes2\n" + "pub interface Shape {\n" + "  func area(self: in Self): Int\n" + "}\n" +
          "pub record Circle {\n" +
          "  radius: Int\n" +
          "}\n" +
          "impl Shape for Circle {\n" +
          "  func area(self: in Self): Int {\n" +
          "    self.radius\n" +
          "  }\n" +
          "}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Proj6.App",
      sources = [
        "package Proj6.App\n" + "import Proj6.Shapes1\n" + "import Proj6.Shapes2\n" + "func main(): Int {\n" +
          "  0\n" +
          "}\n"
      ]
    )
  )
  assertPanicsWith(
    "two same-bare-name interfaces from different own-project packages must fail to compile, not silently pick one",
    "ambiguous interface name",
    { -> val _ = compileAndRunProject(pkgs) }
  )
}

test "a function value whose name has a local and an imported overload at different arities is rejected with T0123 (#7527, #7923)" {
  // `pick` is `Proj7.App.pick(a)` locally and `Proj7.Lib.pick(a, b)` by
  // import. A local function shadows an import only at its own arity, so
  // passing `pick` as a value is ambiguous and must not silently pick the
  // local one.  The type checker reports it (T0123, as for a qualified
  // reference to several functions) before codegen; no codegen panic is
  // involved.
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "Proj7.Lib",
      sources = ["package Proj7.Lib\n" + "pub func pick(a: in Int, b: in Int): Int {\n" + "  a + b\n" + "}\n"]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Proj7.App",
      sources = [
        "package Proj7.App\n" + "import Proj7.Lib\n" + "func pick(a: in Int): Int {\n" + "  a\n" + "}\n" +
          "func apply(f: in (Int) -> Int, x: in Int): Int {\n" +
          "  f(x)\n" +
          "}\n" +
          "func main(): Int {\n" +
          "  apply(pick, 3)\n" +
          "}\n"
      ]
    )
  )
  val stdlib = findStdlibSourcesNative()
  if stdlib.count == 0 {
    panic("native stdlib sources not found (run from the repo root or set LYRIC_STD_PATH)")
  }
  val noFeatures: List[String] = newList()
  val diags = checkProjectTypesNative(pkgs, stdlib, "", newList(), noFeatures, noFeatures, "")
  var found = false
  for d in diags {
    if d.diagnostic.code == "T0123" and Str.contains(d.diagnostic.message, "'pick' names several functions") {
      found = true
    }
  }
  assertTrue(found, "a function value overloaded by arity across a local and an imported function must report T0123")
  match compileAndRunProjectWithFeatures(pkgs, noFeatures) {
    case Some(_) -> panic("the ambiguous function value must fail to compile")
    case None -> ()
  }
}

test "a genuinely multi-file [project.packages] entry merges through Emitter.emitNativeProject" {
  // Exercises the `Emitter.emitNativeProject` -> `Lyric.PackageMerge` path
  // directly (every other case in this file calls
  // `LlvmBridge.compileProjectToNativeWithFlags` with one file per
  // `NativeSourcePackage`, bypassing the merge step entirely) — the same
  // multi-file-package shape `lyric-web/lyric.toml`'s `Web.Kernel.Runtime`
  // entry uses (`["src/_kernel/net/web_kernel.l", "src/_kernel/jvm/web_kernel.l"]`).
  // Not ASan-compiled: `emitNativeProject`'s `extraLibs` maps to `-l<name>`
  // link flags only (matching the CLI's own real usage), with no raw-flag
  // hook for `-fsanitize=address` — unlike `compileProjectToNativeWithFlags`'s
  // `extraClangFlags`, which every other case in this file uses directly.
  val helperPkg: List[String] = newList()
  helperPkg.add("package Proj5.Helper\n" + "pub func partOne(): Int {\n" + "  10\n" + "}\n")
  helperPkg.add("package Proj5.Helper\n" + "pub func partTwo(): Int {\n" + "  32\n" + "}\n")
  val helperPaths: List[String] = newList()
  helperPaths.add("")
  helperPaths.add("")
  val pkgs: List[ProjectPackage] = newList()
  pkgs.add(ProjectPackage(name = "Proj5.Helper", sources = helperPkg, paths = helperPaths))
  val appSrc: List[String] = newList()
  appSrc.add(
    "package Proj5.App\n" + "import Proj5.Helper\n" + "func main(): Int {\n" + "  partOne() + partTwo()\n" + "}\n"
  )
  val appPaths: List[String] = newList()
  appPaths.add("")
  pkgs.add(ProjectPackage(name = "Proj5.App", sources = appSrc, paths = appPaths))
  val stdlib = findStdlibSourcesNative()
  if stdlib.count == 0 {
    panic("native stdlib sources not found (run from the repo root or set LYRIC_STD_PATH)")
  }
  val dir = Path.join(tempBase(), "lyric-llvm-project-selftest")
  val _ = File.createDir(dir)
  val stem = Path.join(dir, "t_" + Uuid.uuidToString(Uuid.newUuid()))
  val noLibs: List[String] = newList()
  val noDefines: List[String] = newList()
  val noFeatures: List[String] = newList()
  val result = Emitter.emitNativeProject(
    pkgs,
    stem,
    "",
    "0",
    noLibs,
    noDefines,
    noFeatures,
    noFeatures,
    "",
    true,
    newList()
  )
  match result.outputPath {
    case None -> panic("multi-file package project compilation failed")
    case Some(_) -> ()
  }
  val noArgs: List[String] = newList()
  match Process.runCapture(stem, noArgs, 60000) {
    case Ok(res) -> assertEqualInt(res.exitCode, 42, "merged two-file package's two functions summed (10 + 32 == 42)")
    case Err(e) -> panic("binary could not be started: " + e)
  }
}

test "project build injects the manifest's [package].version as the well-known version define (#6821)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "Proj6.App",
      sources = [
        "package Proj6.App\n" + "import Std.Console as Console\n" + "@build_const(\"version\")\n" +
          "val VERSION: String = \"unset\"\n" +
          "func main(): Int {\n" +
          "  Console.println(VERSION)\n" +
          "  0\n" +
          "}\n"
      ]
    )
  )
  val stdlib = findStdlibSourcesNative()
  if stdlib.count == 0 {
    panic("native stdlib sources not found (run from the repo root or set LYRIC_STD_PATH)")
  }
  val dir = Path.join(tempBase(), "lyric-llvm-project-selftest")
  val _ = File.createDir(dir)
  val stem = Path.join(dir, "t_" + Uuid.uuidToString(Uuid.newUuid()))
  val flags: List[String] = newList()
  flags.add("-fsanitize=address")
  val noFeatures: List[String] = newList()
  val ok = compileProjectToNativeWithFlags(
    pkgs,
    stem,
    stdlib,
    "",
    "0",
    flags,
    newList(),
    noFeatures,
    noFeatures,
    "1.2.3",
    true
  )
  if not ok {
    panic("native project compilation failed")
  }
  val noArgs: List[String] = newList()
  match Process.runCapture(stem, noArgs, 60000) {
    case Ok(res) -> assertTrue(
      Str.contains(res.stdout, "1.2.3"),
      "manifest version \"1.2.3\" substituted into @build_const(\"version\"), got: " + res.stdout
    )
    case Err(e) -> panic("binary could not be started: " + e)
  }
}

test "qualified record construction survives a local shadowing the head segment (--target native, #6841)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "Proj7.Sub",
      sources = ["package Proj7.Sub\n" + "pub record Rec {\n" + "  pub message: String\n" + "}\n"]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Proj7.App",
      sources = [
        "package Proj7.App\n" + "import Proj7.Sub\n" + "func main(): Int {\n" + "  val Proj7 = 0\n" +
          "  val e = Proj7.Sub.Rec(message = \"boom\")\n" +
          "  if e.message == \"boom\" and Proj7 == 0 {\n" +
          "    return 42\n" +
          "  }\n" +
          "  1\n" +
          "}\n"
      ]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(
    outcome.exitCode,
    42,
    "qualified record construction resolves to the package despite the shadowing local (#6841)"
  )
}

test "qualified free function call survives a local shadowing the head segment (--target native, #6841)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "Proj8.Sub",
      sources = ["package Proj8.Sub\n" + "pub func qux(): Int {\n" + "  99\n" + "}\n"]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Proj8.App",
      sources = [
        "package Proj8.App\n" + "import Proj8.Sub\n" + "func main(): Int {\n" + "  val Proj8 = 0\n" +
          "  val v = Proj8.Sub.qux()\n" +
          "  if v == 99 and Proj8 == 0 {\n" +
          "    return 7\n" +
          "  }\n" +
          "  1\n" +
          "}\n"
      ]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(
    outcome.exitCode,
    7,
    "qualified free function call resolves to the package despite the shadowing local (#6841)"
  )
}

test "a genuine local-value UFCS chain with no matching package member still resolves locally (--target native, #6841 regression guard)" {
  // A real sibling package `Proj9.Sub` is in scope (so the fallback added
  // for #6841 has something to probe), but it declares no `qux` — the new
  // tier must return `None` and fall through to the pre-existing
  // local-receiver/UFCS lowering unchanged, not misresolve or drop the
  // local `Proj9` record's own field access.
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "Proj9.Sub",
      sources = ["package Proj9.Sub\n" + "pub func other(): Int {\n" + "  1\n" + "}\n"]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Proj9.App",
      sources = [
        "package Proj9.App\n" + "import Proj9.Sub\n" + "pub record FbBox {\n" + "  pub tag: Int\n" + "}\n" +
          "pub func FbBox.qux(self: in FbBox): Int {\n" +
          "  55\n" +
          "}\n" +
          "pub record Proj9 {\n" +
          "  pub Sub: FbBox\n" +
          "}\n" +
          "func main(): Int {\n" +
          "  val Proj9 = Proj9(Sub = FbBox(tag = 1))\n" +
          "  val v = Proj9.Sub.qux()\n" +
          "  if v == 55 {\n" +
          "    return 3\n" +
          "  }\n" +
          "  1\n" +
          "}\n"
      ]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(outcome.exitCode, 3, "local UFCS method chain still resolves when no package match exists")
}

test "project build with no packages fails loudly rather than compiling an empty binary" {
  val pkgs: List[NativeSourcePackage] = newList()
  val stdlib = findStdlibSourcesNative()
  val dir = Path.join(tempBase(), "lyric-llvm-project-selftest")
  val _ = File.createDir(dir)
  val stem = Path.join(dir, "t_" + Uuid.uuidToString(Uuid.newUuid()))
  val noFlags: List[String] = newList()
  val noFeatures: List[String] = newList()
  val ok = compileProjectToNativeWithFlags(
    pkgs,
    stem,
    stdlib,
    "",
    "0",
    noFlags,
    newList(),
    noFeatures,
    noFeatures,
    "",
    true
  )
  assertFalse(ok, "an empty package list must fail rather than silently produce an empty binary")
}

test "native project build: `?` used inside a bundled STDLIB-CLOSURE package (not the entry file's own package) desugars correctly across a package boundary (#6954)" {
  // Before the fix, `compileProjectToNativeWithFlags`'s (and
  // `compileToNativeWithFlags`'s) transitive stdlib-closure bundling loop
  // only ran `elaborateFile` on each bundled package pulled in via
  // `stdlibByPkg` — never ran the AST `?` lowering of the time — so a `?`
  // inside a package the entry file merely IMPORTS (as opposed to the
  // entry file's own package, which DOES go through `pipeMiddleEnd`'s full
  // propagate step) reached `Lyric.LlvmCodegen` as an un-rewritten
  // `EPropagate` node and panicked ("this expression form (EPropagate) is
  // not yet supported for --target native"). `Fake.Native6954` stands in
  // for a real `Std.*` kernel package (the actual repro shape, #6954's
  // D-progress-823/878 occurrences) — appended to the REAL stdlib source
  // set so it bundles through the exact same `stdlibByPkg` path production
  // `Std.*` packages do, without touching real stdlib files.
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "Proj6954.App",
      sources = [
        "package Proj6954.App\n" + "import Std.Core\n" + "import Fake.Native6954\n" + "func main(): Int {\n" +
          "  match Fake.Native6954.outer(true) {\n" +
          "    case Ok(v) -> v\n" +
          "    case Err(_) -> -1\n" +
          "  }\n" +
          "}\n"
      ]
    )
  )
  val stdlib = findStdlibSourcesNative()
  if stdlib.count == 0 {
    panic("native stdlib sources not found (run from the repo root or set LYRIC_STD_PATH)")
  }
  stdlib.add(
    NativeStdlibFile(
      path = "fake/native6954.l",
      source = "package Fake.Native6954\n" + "import Std.Core\n" + "func inner(ok: Bool): Result[Int, String] {\n" +
        "  if ok {\n" +
        "    Ok(value = 7)\n" +
        "  } else {\n" +
        "    Err(error = \"nope\")\n" +
        "  }\n" +
        "}\n" +
        "pub func outer(ok: Bool): Result[Int, String] {\n" +
        "  val v = inner(ok)?\n" +
        "  Ok(value = v + 1)\n" +
        "}\n"
    )
  )
  val dir = Path.join(tempBase(), "lyric-llvm-project-selftest")
  val _ = File.createDir(dir)
  val stem = Path.join(dir, "t_" + Uuid.uuidToString(Uuid.newUuid()))
  val flags: List[String] = newList()
  flags.add("-fsanitize=address")
  val noFeatures: List[String] = newList()
  if not compileProjectToNativeWithFlags(pkgs, stem, stdlib, "", "0", flags, newList(), noFeatures, noFeatures, "", true) {
    panic("native project compilation failed")
  }
  val noArgs: List[String] = newList()
  match Process.runCapture(stem, noArgs, 60000) {
    case Ok(res) -> assertEqualInt(
      res.exitCode,
      8,
      "`?` inside the bundled Fake.Native6954 stdlib-closure package unwraps inner(true)'s Ok(7) to 7, then outer adds 1"
    )
    case Err(e) -> panic("binary could not be started: " + e)
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Two packages each declare a SAME-BARE-NAME record with DIFFERENT field
// layouts, no `impl` involved at all (#7627 general case). Root cause: an
// unqualified type reference (`self: Widget`, `Widget(n = 10)`) resolved
// through a single GLOBAL bare-name slot in `ctx.recordDefs` /
// `lookupHeapType` (`addRecKey`'s documented "first-wins shadowing across
// packages" fallback) instead of the CALLER's own package first — so a
// bare reference in the package that registered its `Widget` SECOND
// silently built the FIRST package's struct layout. If aliased, this
// reads or writes the wrong fields (or the wrong count of them) through
// the wrong layout, not just an impl dispatch that reaches the wrong
// method. `Rec` in `Proj7B.A` has ONE field; `Rec` in `Proj7B.B` has TWO —
// chosen so a layout alias would misread `b.y` as garbage/other-field data
// rather than merely returning a plausible-looking wrong constant.
// ─────────────────────────────────────────────────────────────────────────────
test "two packages with a same-named record and different field layouts resolve independently, no impl (#7627)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "Proj7B.A",
      sources = [
        "package Proj7B.A\n" + "pub record Rec {\n" + "  x: Int\n" + "}\n" + "pub func run(): Int {\n" +
          "  val r = Rec(x = 5)\n" +
          "  r.x\n" +
          "}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Proj7B.B",
      sources = [
        "package Proj7B.B\n" + "pub record Rec {\n" + "  x: Int\n" + "  y: Int\n" + "}\n" +
          "pub func run(): Int {\n" +
          "  val r = Rec(x = 100, y = 7)\n" +
          "  r.x + r.y\n" +
          "}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Proj7B.App",
      sources = [
        "package Proj7B.App\n" + "import Proj7B.A\n" + "import Proj7B.B\n" + "func main(): Int {\n" +
          "  Proj7B.A.run() + Proj7B.B.run()\n" +
          "}\n"
      ]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(
    outcome.exitCode,
    112,
    "5 (Proj7B.A.Rec, 1 field) + 107 (Proj7B.B.Rec, 2 fields: 100+7) = 112 -- no cross-package layout aliasing"
  )
}

// ─────────────────────────────────────────────────────────────────────────────
// Same bare type name across packages (#8155, `examples/ui-customers`).
//
// Three resolution paths used to pick the first-registered same-named type
// bundle-wide instead of the one the code means:
//   1. a bare type name the package imports (`Route`, a union in `Reg.Routes`)
//      while another package (`Reg.Web`) declares a record of that name;
//   2. a function's own declared parameter/return types (`Model` in
//      `Reg.A.Logic`) resolved in the CALLER's package, which imports a
//      different `Model` (`Reg.B.Logic`);
//   3. a cross-package function value passed to a generic record's
//      constructor, where no other field binds the record's type parameter
//      so the closure type must come from the callee's own signature.
// `Reg.A.Logic.Model` has one field and `Reg.B.Logic.Model` two, so a layout
// alias reads wrong data rather than returning a plausible constant.
// ─────────────────────────────────────────────────────────────────────────────
test "same-named types across packages: imported union beats a bundle-first record, callee signature types resolve in their own package (#8155)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "Reg.App",
      sources = [
        "package Reg.App\n" + "import Reg.Routes.{Route, Home, Item}\n" + "import Reg.Gen.{Prog, apply}\n" +
          "import Reg.A.Logic as AL\n" +
          "import Reg.B.Logic as BL\n" +
          "func code(r: in Route): Int {\n" +
          "  match r {\n" +
          "    case Home -> 1\n" +
          "    case Item(id) -> id\n" +
          "  }\n" +
          "}\n" +
          "func main(): Int {\n" +
          "  val pa = Prog(step = AL.update)\n" +
          "  val ma = apply(pa, AL.init(), 5)\n" +
          "  val pb = Prog(step = BL.update)\n" +
          "  val mb = apply(pb, BL.init(), 5)\n" +
          "  code(Item(id = 3)) + AL.read(ma) + BL.read(mb)\n" +
          "}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Reg.Web",
      sources = ["package Reg.Web\n" + "pub record Route {\n" + "  path: String\n" + "}\n"]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Reg.Routes",
      sources = ["package Reg.Routes\n" + "pub union Route {\n" + "  case Home\n" + "  case Item(id: Int)\n" + "}\n"]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Reg.Gen",
      sources = [
        "package Reg.Gen\n" + "pub record Prog[M] {\n" + "  step: (M, Int) -> M\n" + "}\n" +
          "pub func apply[M](p: in Prog[M], m: in M, d: in Int): M {\n" +
          "  val f = p.step\n" +
          "  f(m, d)\n" +
          "}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Reg.A.Logic",
      sources = [
        "package Reg.A.Logic\n" + "pub record Model {\n" + "  a: Int\n" + "}\n" + "pub func init(): Model {\n" +
          "  Model(a = 1)\n" +
          "}\n" +
          "pub func update(m: in Model, d: in Int): Model {\n" +
          "  Model(a = m.a + d)\n" +
          "}\n" +
          "pub func read(m: in Model): Int {\n" +
          "  m.a\n" +
          "}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Reg.B.Logic",
      sources = [
        "package Reg.B.Logic\n" + "pub record Model {\n" + "  a: Int\n" + "  b: Int\n" + "}\n" +
          "pub func init(): Model {\n" +
          "  Model(a = 10, b = 20)\n" +
          "}\n" +
          "pub func update(m: in Model, d: in Int): Model {\n" +
          "  Model(a = m.a + d, b = m.b)\n" +
          "}\n" +
          "pub func read(m: in Model): Int {\n" +
          "  m.a + m.b\n" +
          "}\n"
      ]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(outcome.exitCode, 44, "3 (Reg.Routes.Item) + 6 (Reg.A.Logic: 1+5) + 35 (Reg.B.Logic: 15+20) = 44")
}

// A bare enum case two packages declare (`Error` in `Bare.A.Mood` and
// `Bare.B.Sev`, ordinals 1 and 0): the case resolves to the enum of the
// package the reference sits in or imports, not the one registered first
// (T0222, reported by the type checker, covers the case where none is visible: `typechecker_self_test.l`).
// `Bare.B.ord` maps `Sev.Error` to 10 and `Sev.Warning` to 20, so the first
// registered enum's ordinal (1) would read as `Warning` and answer 20.
test "a bare enum case resolves to the imported package's enum, not the first registered one" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "Bare.App",
      sources = ["package Bare.App\n" + "import Bare.B\n" + "func main(): Int {\n" + "  ord(Error)\n" + "}\n"]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Bare.A",
      sources = ["package Bare.A\n" + "pub enum Mood {\n" + "  case Calm\n" + "  case Error\n" + "}\n"]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Bare.B",
      sources = [
        "package Bare.B\n" + "pub enum Sev {\n" + "  case Error\n" + "  case Warning\n" + "}\n" +
          "pub func ord(s: in Sev): Int {\n" +
          "  match s {\n" +
          "    case Error -> 10\n" +
          "    case Warning -> 20\n" +
          "  }\n" +
          "}\n"
      ]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(outcome.exitCode, 10, "Sev.Error through the import (ordinal 0), not Mood.Error (ordinal 1)")
}

// A type parameter only a lambda argument's result determines (`wrap[M]`'s
// `M`, bound by `f: (Int) -> M`) is inferred: the checker's inferred type
// arguments are written onto the call before native codegen, so neither the
// qualified nor the bare spelling of a cross-package call is uninferable
// (#8155, `Ui.Forms.formFields`'s `Msg`).
test "cross-package generic call whose type parameter only a lambda's result binds, bare name (#8155)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "Lam.App",
      sources = [
        "package Lam.App\n" + "import Lam.Lib.{wrap}\n" + "func mk(n: in Int): Int {\n  n + 1\n}\n" +
          "func name(n: in Int): String {\n  \"n\" + n.toString()\n}\n" +
          "func main(): Int {\n" +
          "  val a = wrap(20, { n: Int -> mk(n) })\n" +
          "  val b = wrap(20, { n: Int -> name(n) })\n" +
          "  a + b.length\n" +
          "}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Lam.Lib",
      sources = ["package Lam.Lib\n" + "pub func wrap[M](x: in Int, f: in (Int) -> M): M {\n  f(x)\n}\n"]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(outcome.exitCode, 24, "21 (Int result) + 3 (\"n20\".length) = 24")
}

test "cross-package generic call whose type parameter only a lambda's result binds, package-qualified (#8155)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "Lam2.App",
      sources = [
        "package Lam2.App\n" + "import Lam2.Lib\n" + "func mk(n: in Int): Int {\n  n + 1\n}\n" +
          "func name(n: in Int): String {\n  \"n\" + n.toString()\n}\n" +
          "func main(): Int {\n" +
          "  val a = Lam2.Lib.wrap(20, { n: Int -> mk(n) })\n" +
          "  val b = Lam2.Lib.wrap(20, { n: Int -> name(n) })\n" +
          "  a + b.length\n" +
          "}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Lam2.Lib",
      sources = ["package Lam2.Lib\n" + "pub func wrap[M](x: in Int, f: in (Int) -> M): M {\n  f(x)\n}\n"]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(outcome.exitCode, 24, "21 (Int result) + 3 (\"n20\".length) = 24")
}

// An unannotated lambda local inside a generic function whose result is the
// function's own type parameter (`Ui.Forms.fieldViewAt`'s `{ s: String ->
// onEdit(name, s) }`): the checker records the local's type with the type
// variable spelled by name so native can type the lambda in each
// instantiation (#8155).
test "generic function with an unannotated lambda local returning its type parameter (#8155)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "Lam3.App",
      sources = [
        "package Lam3.App\n" + "import Lam3.Lib.{viaLocal}\n" + "func main(): Int {\n" +
          "  val n = viaLocal({ s: String -> s.length }, \"abcd\")\n" +
          "  val t = viaLocal({ s: String -> s + \"!\" }, \"ab\")\n" +
          "  n + t.length\n" +
          "}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Lam3.Lib",
      sources = [
        "package Lam3.Lib\n" + "pub func viaLocal[M](f: in (String) -> M, s: in String): M {\n" +
          "  val g = { t: String -> f(t) }\n" +
          "  g(s)\n" +
          "}\n"
      ]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(outcome.exitCode, 7, "4 (\"abcd\".length) + 3 (\"ab!\".length) = 7")
}

// A bare call resolves to what the package imports, not to an unrelated
// same-named, same-arity function of a package it does not import that
// happened to register first (`Ui.Widgets.field[Msg]` vs `Ui.Html`'s private
// `field`, #8155).
test "a bare call to an imported generic is not captured by another package's same-named function (#8155)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "Z.Html",
      sources = [
        "package Z.Html\n" + "func field(a: in Bool, b: in Bool, c: in Bool): Int {\n  1\n}\n" +
          "pub func useField(): Int {\n  field(true, false, true)\n}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Z.Widgets",
      sources = ["package Z.Widgets\n" + "pub func field[T](label: in String, n: in Int, v: in T): T {\n  v\n}\n"]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Z.App",
      sources = [
        "package Z.App\n" + "import Z.Widgets.{field}\n" +
          "func main(): Int {\n  field(\"a\", 1, 41) + 1\n}\n"
      ]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(outcome.exitCode, 42, "Z.Widgets.field[Int](\"a\", 1, 41) + 1 = 42")
}

// `Type.Case` for a nullary union case resolves to the own package's union
// when another package declares a same-named union (`Status.Loading` in the
// edit and the list screens of `examples/ui-customers`, #8155).  `Y.B.Status`
// puts `Loading` at a different discriminant than `Y.A.Status`, so a
// cross-package alias builds the wrong case or fails to type-check.
test "a nullary Type.Case resolves to the own package's same-named union (#8155)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "Y.A",
      sources = [
        "package Y.A\n" + "pub union Status {\n  case Loading\n  case Ready(n: Int)\n}\n" +
          "pub func code(): Int {\n" +
          "  val s = Status.Loading\n" +
          "  match s {\n    case Loading -> 3\n    case Ready(n) -> n\n  }\n" +
          "}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Y.B",
      sources = [
        "package Y.B\n" + "pub union Status {\n  case Idle\n  case Loading\n  case Ready(n: Int, m: Int)\n}\n" +
          "pub func code(): Int {\n" +
          "  val s = Status.Loading\n" +
          "  match s {\n    case Idle -> 100\n    case Loading -> 7\n    case Ready(n, m) -> n + m\n  }\n" +
          "}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Y.App",
      sources = [
        "package Y.App\n" + "import Y.A\n" + "import Y.B\n" +
          "func main(): Int {\n  Y.A.code() + Y.B.code()\n}\n"
      ]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(outcome.exitCode, 10, "3 (Y.A.Status.Loading) + 7 (Y.B.Status.Loading) = 10")
}

// A record field whose type is a bare name resolves in the DECLARING package:
// two packages' `Model.status: Status` name two different unions
// (`Customers.Edit.Logic` and `Customers.List.Logic`, #8155).
test "record fields typed by a same-named union resolve in the declaring package (#8155)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "W.A",
      sources = [
        "package W.A\n" + "pub union Status {\n  case Loading\n  case Ready\n}\n" +
          "pub record Model {\n  status: Status\n}\n" +
          "pub func start(): Model {\n  Model(status = Status.Loading)\n}\n" +
          "pub func code(m: in Model): Int {\n  match m.status {\n    case Loading -> 3\n    case Ready -> 4\n  }\n}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "W.B",
      sources = [
        "package W.B\n" + "pub union Status {\n  case Idle\n  case Loading\n  case Ready(n: Int)\n}\n" +
          "pub record Model {\n  status: Status\n}\n" +
          "pub func start(): Model {\n  Model(status = Status.Loading)\n}\n" +
          "pub func code(m: in Model): Int {\n  match m.status {\n    case Idle -> 100\n    case Loading -> 7\n    case Ready(n) -> n\n  }\n}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "W.App",
      sources = [
        "package W.App\n" + "import W.A\n" + "import W.B\n" +
          "func main(): Int {\n  W.A.code(W.A.start()) + W.B.code(W.B.start())\n}\n"
      ]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(outcome.exitCode, 10, "3 (W.A) + 7 (W.B) = 10")
}

// A bare union case name (`RetryClicked`) resolves to the case of the union a
// package IMPORTS, not to a same-named case of another package's union that
// registered first (the edit and list screens' `Msg`, #8155).
test "a bare union case name resolves to the imported package's union (#8155)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(name = "Q.B", sources = ["package Q.B\n" + "pub union Msg {\n  case Other\n  case Retry\n}\n"])
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Q.A",
      sources = [
        "package Q.A\n" + "pub union Msg {\n  case Retry\n  case Go(n: Int)\n}\n" +
          "pub func pick[T](x: in T): T {\n  x\n}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Q.App",
      sources = [
        "package Q.App\n" + "import Q.A.{Msg, Retry, Go, pick}\n" + "func main(): Int {\n" +
          "  val m = pick(Retry)\n" +
          "  match m {\n    case Retry -> 5\n    case Go(n) -> n\n  }\n" +
          "}\n"
      ]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(outcome.exitCode, 5, "the imported Q.A.Msg.Retry, not Q.B.Msg.Retry")
}

// A bare `None` passed to a generic function's `Option[M]` parameter takes
// `M` from an earlier argument (`Widgets.gridRow(cells, None)`, #8155).
test "a bare None argument takes its type from an earlier argument of the generic call (#8155)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "N.Lib",
      sources = [
        "package N.Lib\n" + "import Std.Core\n" + "import Std.Collections\n" +
          "pub union View[M] {\n  case Leaf(label: String)\n  case Node(n: Int)\n}\n" +
          "pub func row[M](cells: in List[View[M]], onClick: in Option[M]): View[M] {\n  Leaf(label = \"r\")\n}\n" +
          "pub func keyed[M](k: in String, v: in View[M]): View[M] {\n  v\n}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "N.App",
      sources = [
        "package N.App\n" + "import Std.Core\n" + "import Std.Collections\n" + "import N.Lib\n" +
          "import N.Lib.{row}\n" +
          "union Msg {\n  case Go\n}\n" +
          "func build(): View[Msg] {\n" +
          "  val cells: List[View[Msg]] = newList()\n" +
          "  val first = row(cells, None)\n" +
          "  N.Lib.keyed(\"b\", N.Lib.row(cells, None))\n" +
          "}\n" +
          "func main(): Int {\n  match build() {\n    case Leaf(l) -> 3\n    case Node(n) -> n\n  }\n}\n"
      ]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(outcome.exitCode, 3, "the Leaf built by N.Lib.row")
}

// Protected-type `when:` barriers on native (#8154): the contract elaborator
// rewrites a barrier into `while not (barrier) { wait }` plus a `notify` on
// every member's exit, and the instance's lock buffer is a monitor those two
// calls act on.  Real threads come from `Std.Task`.
test "when: barriers hand values between two threads, one slot at a time (ASan, #8154)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "Bar.App",
      sources = [
        "package Bar.App\n" + "import Std.Core\n" + "import Std.Task\n" + "protected type Slot {\n" +
          "  var full: Bool = false\n" +
          "  var item: Int = 0\n" +
          "  var sum: Int = 0\n" +
          "  entry put(x: in Int): Unit\n    when: not full\n  {\n    item = x\n    full = true\n  }\n" +
          "  entry take(): Int\n    when: full\n  {\n    full = false\n    item\n  }\n" +
          "  entry add(x: in Int): Unit {\n    sum = sum + x\n  }\n" +
          "  func total(): Int = sum\n" +
          "}\n" +
          "func main(): Int {\n" +
          "  val s = Slot()\n" +
          "  val sc = makeScope()\n" +
          "  scopeSpawn(\n    sc,\n    { ->\n      var i = 1\n      while i <= 200 {\n        s.put(i)\n        i = i + 1\n      }\n    }\n  )\n" +
          "  scopeSpawn(\n    sc,\n    { ->\n      var j = 0\n      while j < 200 {\n        s.add(s.take())\n        j = j + 1\n      }\n    }\n  )\n" +
          "  val r = await awaitAll(sc)\n" +
          "  s.total() - 20100 + 7\n" +
          "}\n"
      ]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(outcome.exitCode, 7, "every one of 200 items delivered exactly once: total 20100")
}

test "a func that opens a barrier wakes an entry and a func waiting on it (ASan, #8154)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "Gate.App",
      sources = [
        "package Gate.App\n" + "import Std.Core\n" + "import Std.Collections\n" + "import Std.Task\n" +
          "import Std.Time\n" +
          "protected type Gate {\n" +
          "  var isOpen: Bool = false\n" +
          "  var passed: Int = 0\n" +
          "  entry pass(): Unit\n    when: isOpen\n  {\n    passed = passed + 1\n  }\n" +
          "  func peekOpen(): Int\n    when: isOpen\n  {\n    7\n  }\n" +
          "  func open(): Unit {\n    isOpen = true\n  }\n" +
          "  func passedCount(): Int = passed\n" +
          "  entry passTwice(): Unit {\n    pass()\n    pass()\n  }\n" +
          "}\n" +
          "func main(): Int {\n" +
          "  val g = Gate()\n" +
          "  val sc = makeScope()\n" +
          "  val seen: List[Int] = newList()\n" +
          "  scopeSpawn(sc, { -> g.passTwice() })\n" +
          "  scopeSpawn(\n    sc,\n    { ->\n      val v = g.peekOpen()\n      seen.add(v)\n    }\n  )\n" +
          "  sleepMillis(100)\n" +
          "  g.open()\n" +
          "  val r = await awaitAll(sc)\n" +
          "  g.passedCount() * 10 + seen[0]\n" +
          "}\n"
      ]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(outcome.exitCode, 27, "the entry that calls a barrier entry (nested lock) ran twice, the func saw 7")
}

// docs/08 section 8.2 orders an entry's checks: `requires:`, then the `when:` barrier, then the body (#10009).  A
// violated precondition must fail at once; waiting first hangs on a barrier nothing can open.  `compileAndRunProject`
// bounds the run, so a regression is a failed assertion (timedOut), not a hung suite.
test "a protected entry checks requires: before it waits on its when: barrier (ASan, #10009)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "Req.App",
      sources = [
        "package Req.App\n" + "import Std.Core\n" + "protected type Box {\n" + "  var n: Int = 0\n" +
          "  entry take(): Int\n    requires: n > 0\n    when: n > 0\n  {\n    n = n - 1\n    n\n  }\n" +
          "}\n" +
          "func main(): Int {\n" +
          "  val b = Box()\n" +
          "  b.take()\n" +
          "}\n"
      ]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertTrue(not outcome.timedOut, "the entry did not wait on its barrier before checking requires:")
  assertTrue(
    Str.contains(outcome.stderr, "PreconditionViolated"),
    "the violated requires: is reported: " + outcome.stderr
  )
}

test "a protected entry whose requires: holds still waits for its barrier, and old() sees the state after the wait (ASan, #10009)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "ReqWait.App",
      sources = [
        "package ReqWait.App\n" + "import Std.Core\n" + "import Std.Collections\n" + "import Std.Task\n" +
          "import Std.Time\n" +
          "protected type Gate {\n" +
          "  var isOpen: Bool = false\n" +
          "  var passed: Int = 0\n" +
          "  entry pass(x: in Int): Int\n    requires: x > 0\n    when: isOpen\n    ensures: passed == old(passed) + 1\n  {\n    passed = passed + 1\n    passed\n  }\n" +
          "  entry bump(): Unit {\n    passed = passed + 10\n  }\n" +
          "  entry open(): Unit {\n    isOpen = true\n  }\n" +
          "  func passedCount(): Int = passed\n" +
          "}\n" +
          "func main(): Int {\n" +
          "  val g = Gate()\n" +
          "  val sc = makeScope()\n" +
          "  val seen: List[Int] = newList()\n" +
          "  scopeSpawn(\n    sc,\n    { ->\n      val v = g.pass(5)\n      seen.add(v)\n    }\n  )\n" +
          "  sleepMillis(100)\n" +
          "  g.bump()\n" +
          "  sleepMillis(100)\n" +
          "  g.open()\n" +
          "  val r = await awaitAll(sc)\n" +
          "  g.passedCount() * 100 + seen[0]\n" +
          "}\n"
      ]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertTrue(not outcome.timedOut, "the entry woke once another entry opened its barrier")
  assertEqualInt(
    outcome.exitCode,
    (11 * 100 + 11) % 256,
    "pass ran after open(): bump's 10 plus the pass, ensures held against the post-wait old()"
  )
}

// A function value naming the package's own function is not made ambiguous by
// a same-named function of another arity in a package imported only under an
// alias (`run` in the desktop probe, `Ui.Host.Desktop.run/2`, #8155).
test "a function value is not an overload of a same-named function in an alias-imported package (#8155)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "Fv.App",
      sources = [
        "package Fv.App\n" + "import Fv.Lib as L\n" + "func run(n: in Int): Int {\n  n + 40\n}\n" +
          "func apply(f: in (Int) -> Int, x: in Int): Int {\n  f(x)\n}\n" +
          "func main(): Int {\n  apply(run, 2) + L.run(0, 0)\n}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Fv.Lib",
      sources = ["package Fv.Lib\n" + "pub func run(a: in Int, b: in Int): Int {\n  a + b\n}\n"]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(outcome.exitCode, 42, "the package's own run/1 as a value: 42 + L.run(0, 0) = 42")
}

// #8015 / #7643: two packages declare a union `Level` with a case `Lo` of a
// different payload, and a same-named enum `Mode` with a different case
// order.  Each package's own `Level.Lo` / `Mode.Fast`, and a third package's
// package-qualified spelling of either, must resolve to the owning
// declaration (the bare case-name key used to be first-wins bundle-wide).
test "same-named unions and enums across packages resolve per owning package, qualified and bare (#8015, #7643)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "Q.A",
      sources = [
        "package Q.A\n" + "pub union Level {\n  case Lo(a: Int)\n  case Hi\n}\n" +
          "pub enum Mode {\n  case Slow\n  case Fast\n}\n" +
          "pub func makeLo(): Level {\n  Level.Lo(a = 5)\n}\n" +
          "pub func lvl(l: in Level): Int {\n  match l {\n    case Lo(a) -> a\n    case Hi -> 1000\n  }\n}\n" +
          "pub func modeCode(): Int {\n  val m = Mode.Fast\n  match m {\n    case Slow -> 100\n    case Fast -> 7\n  }\n}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Q.B",
      sources = [
        "package Q.B\n" + "pub union Level {\n  case Hi\n  case Lo(a: Int, b: Int)\n}\n" +
          "pub enum Mode {\n  case Fast\n  case Slow\n  case Off\n}\n" +
          "pub func makeLo(): Level {\n  Level.Lo(a = 20, b = 30)\n}\n" +
          "pub func lvl(l: in Level): Int {\n  match l {\n    case Lo(a, b) -> a + b\n    case Hi -> 2000\n  }\n}\n" +
          "pub func modeCode(): Int {\n  val m = Mode.Fast\n  match m {\n    case Fast -> 3\n    case Slow -> 200\n    case Off -> 300\n  }\n}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Q.App",
      sources = [
        "package Q.App\n" + "import Q.A\n" + "import Q.B\n" + "func main(): Int {\n" +
          "  val la = Q.A.Level.Lo(a = 1)\n" +
          "  val lb = Q.B.Level.Lo(a = 2, b = 4)\n" +
          "  Q.A.lvl(la) + Q.B.lvl(lb) + Q.A.lvl(Q.A.makeLo()) + Q.B.lvl(Q.B.makeLo()) + Q.A.modeCode() + Q.B.modeCode()\n" +
          "}\n"
      ]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(outcome.exitCode, 1 + 6 + 5 + 50 + 7 + 3, "each package's Level.Lo / Mode.Fast is its own")
}

// #7922: `NativeWeak.upgrade()` returns `Std.Core.Option`, whatever other
// package in the bundle declares a union named `Option` (the bare name is
// first-registered, and own packages register before the stdlib).
test "NativeWeak.upgrade resolves Std.Core.Option, not another package's Option (#7922)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "W7.App",
      sources = [
        "package W7.App\n" + "import Std.Core\n" + "import W7.Decoy as D\n" +
          "record Node {\n  name: String\n}\n" +
          "func main(): Int {\n" +
          "  val strong = Node(name = \"alive\")\n" +
          "  val w = NativeWeak(strong)\n" +
          "  match w.upgrade() {\n    case Some(n) -> n.name.length\n    case None -> 0\n  }\n" +
          "}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "W7.Decoy",
      sources = ["package W7.Decoy\n" + "pub union Option[T] {\n  case Lone(v: T)\n  case Empty\n}\n"]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(outcome.exitCode, 5, "the weak target upgrades to Some, the name has 5 characters")
}

// docs/67 G9: the Windows target's triple spellings and output name.
test "Windows triples normalise to x86_64-pc-windows-msvc and name a .exe" {
  assertEqual(
    normalizeNativeTriple("x86_64-pc-windows-msvc19.40.33811"),
    "x86_64-pc-windows-msvc",
    "clang's host spelling"
  )
  assertEqual(normalizeNativeTriple("x86_64-unknown-windows-msvc"), "x86_64-pc-windows-msvc", "another vendor")
  assertEqual(normalizeNativeTriple("x86_64-w64-windows-gnu"), "x86_64-w64-windows-gnu", "MinGW is left for N0025")
  assertEqual(normalizeNativeTriple("x86_64-unknown-linux-gnu"), "x86_64-unknown-linux-gnu", "Linux is unchanged")
  assertTrue(isWindowsTriple("aarch64-pc-windows-msvc"), "Windows on AArch64 is a Windows triple")
  assertTrue(not isWindowsTriple("x86_64-unknown-linux-gnu"), "Linux is not")
  assertEqual(nativeExecutablePath("out/app", "x86_64-pc-windows-msvc"), "out/app.exe", ".exe appended")
  assertEqual(nativeExecutablePath("out/app.EXE", "x86_64-pc-windows-msvc"), "out/app.EXE", "an existing .exe kept")
  assertEqual(nativeExecutablePath("out/app", "x86_64-unknown-linux-gnu"), "out/app", "no extension on Linux")
  assertEqual(nativeExecutablePath("out/app", "wasm32-wasi"), "out/app", "wasm32 output names are the shape's")
}

test "the prebuilt standard library's directory does not depend on how a host spells its triple" {
  assertEqual(nativeStdlibTriple("x86_64-pc-linux-gnu"), "x86_64-unknown-linux-gnu", "Ubuntu")
  assertEqual(nativeStdlibTriple("x86_64-redhat-linux-gnu"), "x86_64-unknown-linux-gnu", "Fedora")
  assertEqual(nativeStdlibTriple("aarch64-linux-gnu"), "aarch64-unknown-linux-gnu", "no vendor")
  assertEqual(nativeStdlibTriple("x86_64-unknown-linux-musl"), "x86_64-unknown-linux-musl", "musl is another set")
  assertEqual(nativeStdlibTriple("arm64-apple-macosx15.0.0"), "arm64-apple-darwin", "the macOS version")
  assertEqual(nativeStdlibTriple("x86_64-apple-darwin23.1.0"), "x86_64-apple-darwin", "darwin")
  assertEqual(nativeStdlibTriple("x86_64-pc-windows-msvc19.40.33811"), "x86_64-pc-windows-msvc", "Windows")
  assertEqual(nativeStdlibTriple("wasm32-wasi"), "wasm32-wasip1", "the wasi spelling")
  assertEqual(nativeStdlibTriple("wasm32-unknown-wasip1"), "wasm32-wasip1", "the vendor spelling")
}

test "a Windows triple other than x86_64-pc-windows-msvc stops the build (N0025)" {
  val stdlib = findStdlibSourcesNative()
  val stem = Path.join(
    Path.join(tempBase(), "lyric-llvm-project-selftest"),
    "n0025_" + Uuid.uuidToString(Uuid.newUuid())
  )
  val _ = File.createDir(Path.dirname(stem))
  val src = "package T\nfunc main(): Int {\n  0\n}\n"
  for t in ["x86_64-w64-windows-gnu", "aarch64-pc-windows-msvc"] {
    val built = compileToNativeWithFlags(src, stem, stdlib, t, "0", newList(), newList(), "", true)
    assertTrue(not built, t + " is refused")
    assertTrue(not File.fileExists(stem + ".exe") and not File.fileExists(stem), "no binary is written for " + t)
  }
}

test "dot-named overloads that both fit by argument count are chosen by type (ASan, #8880)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "DotOv.App",
      sources = [
        "package DotOv.App\n" + "import Std.Console as Console\n" + "record Seed {\n" + "  n: Int\n" + "}\n" +
          "func Seed.base(x: in String, y: in Int = 0): Int { 100 + y }\n" +
          "func Seed.base(x: in Int, y: in Int = 0, z: in Int = 0): Int { x + y + z }\n" +
          "func main(): Int {\n" +
          "  Console.println(toString(Seed.base(1)))\n" +
          "  Console.println(toString(Seed.base(\"a\", 5)))\n" +
          "  0\n" +
          "}\n"
      ]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(outcome.exitCode, 0, "dot-named overload exit code")
  assertTrue(Str.contains(outcome.stdout, "1\n105"), "each call lowers the overload it names: " + outcome.stdout)
}

test "a default expression of an imported package calls a function only that package imports (ASan, #8850)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "Dflt.App",
      sources = [
        "package Dflt.App\n" + "import Dflt.Lib\n" + "import Std.Console as Console\n" +
          "func factor(): Int { 1000 }\n" +
          "func main(): Int {\n" +
          "  Console.println(toString(scaled(2)))\n" +
          "  0\n" +
          "}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Dflt.Lib",
      sources = [
        "package Dflt.Lib\n" + "import Dflt.Util\n" +
          "pub func scaled(x: in Int, k: in Int = factor()): Int {\n" +
          "  x * k\n" +
          "}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(name = "Dflt.Util", sources = ["package Dflt.Util\n" + "pub func factor(): Int { 10 }\n"])
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(outcome.exitCode, 0, "default-expression exit code")
  assertEqual(Str.trim(outcome.stdout), "20", "the default means Dflt.Lib's import of factor, not the caller's (2000)")
}

// ─────────────────────────────────────────────────────────────────────────────
// Constructor names shared across packages by declarations of different
// kinds (#9088).
//
// A constructor call names a record, a union case, a generic union case, a
// generic record or a distinct type, each kept in its own bundle-wide
// registry with a first-registered-wins bare key. Looked up one registry at a
// time, a bare name fell through to another package's declaration of another
// kind before the calling package's own was tried: `Held(freed = n)`, a union
// case of the package being lowered, was built as an unrelated package's
// record `Held` ("missing field 'since' constructing record"). The name is
// now resolved one scope at a time (own package, imported packages, bundle),
// as the type checker resolves it, and a function of a package further away
// no longer captures a nearer constructor of the same name.
//
// `Col.A` and `Col.Z` do not import each other and reuse each other's names
// for another kind of declaration (case/record, case/function, record/record
// with another layout, case/case of another union, generic case/record,
// generic record/case, function/case, enum case/enum case at another ordinal,
// distinct type/case), so a mis-resolved name reads a wrong layout or fails
// to compile instead of returning a plausible constant. Every package order
// is built: which declaration holds the bare key depends on it.
// ─────────────────────────────────────────────────────────────────────────────
func collisionPkgA(): NativeSourcePackage {
  NativeSourcePackage(
    name = "Col.A",
    sources = [
      "package Col.A\n" + "\n" + "import Std.Core\n" + "\n" +
        "// Names that Col.Z declares as something else.\n" +
        "pub union Outcome {\n" +
        "  case Taken\n" +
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
    ]
  )
}

func collisionPkgZ(): NativeSourcePackage {
  NativeSourcePackage(
    name = "Col.Z",
    sources = [
      "package Col.Z\n" + "\n" + "import Std.Core\n" + "\n" +
        "// The mirror image of Col.A: each name is another kind of declaration here.\n" +
        "pub ref record Held {\n" +
        "  var since: Long\n" +
        "}\n" +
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
    ]
  )
}

// Calls both packages by qualified name only.
func collisionMainQualified(): NativeSourcePackage {
  NativeSourcePackage(
    name = "Col.Main",
    sources = [
      "package Col.Main\n" + "\n" + "import Std.Core\n" + "import Col.A\n" + "import Col.Z\n" + "\n" +
        "func main(): Int {\n" +
        "  println(Col.A.runA().toString())\n" +
        "  println(Col.Z.runZ().toString())\n" +
        "  0\n" +
        "}\n"
    ]
  )
}

// Imports `Col.A` alone and uses its names bare, beside a union of its own
// whose case `Widget` is a record in both other packages.
func collisionMainBare(): NativeSourcePackage {
  NativeSourcePackage(
    name = "Col.Main",
    sources = [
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
    ]
  )
}

func collisionProject(order: in String, main: in NativeSourcePackage): List[NativeSourcePackage] {
  val pkgs: List[NativeSourcePackage] = newList()
  for part in Str.split(order, " ") {
    if part == "A" {
      pkgs.add(collisionPkgA())
    } else if part == "Z" {
      pkgs.add(collisionPkgZ())
    } else {
      pkgs.add(main)
    }
  }
  pkgs
}

test "a union case is not built as an unrelated package's same-named record (ASan, #9088)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "Cc.Lib",
      sources = [
        "package Cc.Lib\n" + "pub union TakeOutcome {\n  case Taken\n  case Held(freed: Int)\n}\n" +
          "pub func take(n: in Int): TakeOutcome {\n  if n == 0 {\n    Taken\n  } else {\n    Held(freed = n)\n  }\n}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Cc.Main",
      sources = [
        "package Cc.Main\n" + "ref record Held {\n  var since: Long\n}\n" + "func main(): Int {\n" +
          "  val h = Held(since = 0i64)\n" +
          "  h.since = 5i64\n" +
          "  h.since.toInt()\n" +
          "}\n"
      ]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(outcome.exitCode, 5, "Cc.Main.Held is the record; Cc.Lib's case Held(freed) is not in its scope")
}

test "same-named constructors of different kinds resolve in their own package, in every package order (ASan, #9088)" {
  for order in ["A M Z", "Z M A", "M A Z", "M Z A", "A Z M", "Z A M"] {
    val outcome = compileAndRunProject(collisionProject(order, collisionMainQualified()))
    assertEqualInt(outcome.exitCode, 0, "exit code, package order " + order)
    assertEqual(outcome.stdout, "85\n161\n", "Col.A.runA() and Col.Z.runZ(), package order " + order)
  }
}

test "bare names of an imported package beat an unimported package's same-named declarations (ASan, #9088)" {
  for order in ["A M Z", "Z M A", "M Z A"] {
    val outcome = compileAndRunProject(collisionProject(order, collisionMainBare()))
    assertEqualInt(outcome.exitCode, 0, "exit code, package order " + order)
    assertEqual(outcome.stdout, "85\n229\n", "Col.A's names used bare from Col.Main, package order " + order)
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Calls the type checker resolved through another package (#9136).
//
// Three shapes that type-checked and ran on dotnet but did not build for
// native, each for the same reason as #9088: the native backend resolved a
// name from the calling package's point of view only.
//
//   * A method call whose receiver is a field chain (`client.retry.decide(n)`)
//     flattens to a dotted path, like a package-qualified call, so the
//     reachability walk traced it as one and left the method of a dependency's
//     type out of the build.
//   * A path written through a facade (`Lib.configFromEnv` where `Lib` has
//     `pub use Lib.Client`) was looked up under the facade's name, which no
//     registry holds.
//   * A field default (`retry: RetryPolicy = standardRetry()`) was traced by
//     nothing and lowered in the scope of whichever package built the record,
//     so it failed to resolve, or bound a same-named function of the caller.
//
// The packages a real build takes from another manifest are given here as
// dependency packages (`asDependency`): only those are lowered by
// reachability, which is where the first and third shape went wrong. Every
// project is built in several package orders, because which declaration holds
// a bare registry key depends on it.
// ─────────────────────────────────────────────────────────────────────────────
func sourcePackage(name: in String, source: in String, asDependency: in Bool): NativeSourcePackage {
  if asDependency {
    val none: List[String] = newList()
    return NativeSourcePackage(
      name = name,
      sources = [source],
      features = Some(value = Pipe.PackageFeatureSet(packageName = name, active = none, declared = none))
    )
  }
  NativeSourcePackage(name = name, sources = [source])
}

func recvDepPkg(asDependency: in Bool): NativeSourcePackage {
  sourcePackage(
    "Rc.Dep",
    "package Rc.Dep\n" + "pub union Decision {\n" + "  case GiveUp\n" + "  case RetryAfter(delayMs: Int)\n" + "}\n" +
      "pub record RetryPolicy {\n" +
      "  maxAttempts: Int = 3\n" +
      "}\n" +
      "pub record Limits {\n" +
      "  ceiling: Int\n" +
      "  func doubled(self: in Limits): Int {\n" +
      "    self.ceiling * 2\n" +
      "  }\n" +
      "}\n" +
      "pub func standardRetry(): RetryPolicy {\n" +
      "  RetryPolicy()\n" +
      "}\n" +
      "pub func RetryPolicy.decide(policy: in RetryPolicy, attempt: in Int, idempotent: in Bool): Decision {\n" +
      "  if attempt >= policy.maxAttempts or not idempotent {\n" +
      "    return GiveUp\n" +
      "  }\n" +
      "  RetryAfter(delayMs = 10)\n" +
      "}\n" +
      "pub func RetryPolicy.budget(policy: in RetryPolicy): Int {\n" +
      "  policy.maxAttempts * 10\n" +
      "}\n" +
      "pub func RetryPolicy.label(policy: in RetryPolicy): Int {\n" +
      "  policy.maxAttempts + 100\n" +
      "}\n" +
      "pub func RetryPolicy.viaMid(policy: in RetryPolicy): Int {\n" +
      "  policy.maxAttempts + 1000\n" +
      "}\n" +
      "pub func Limits.widened(l: in Limits, by: in Int): Int {\n" +
      "  l.ceiling + by\n" +
      "}\n",
    asDependency
  )
}

func recvMidPkg(asDependency: in Bool): NativeSourcePackage {
  sourcePackage(
    "Rc.Mid",
    "package Rc.Mid\n" + "import Rc.Dep\n" + "pub record Wrapper {\n" + "  retry: RetryPolicy\n" + "}\n" +
      "pub func wrap(): Wrapper {\n" +
      "  Wrapper(retry = standardRetry())\n" +
      "}\n" +
      "pub func throughMid(w: in Wrapper): Int {\n" +
      "  w.retry.viaMid()\n" +
      "}\n",
    asDependency
  )
}

func recvAppPkg(asDependency: in Bool): NativeSourcePackage {
  sourcePackage(
    "Rc.App",
    "package Rc.App\n" + "import Std.Console as Console\n" + "import Rc.Dep\n" + "import Rc.Mid\n" + "record Client {\n" +
      "  retry: RetryPolicy\n" +
      "  limits: Limits\n" +
      "}\n" +
      "record Holder {\n" +
      "  client: Client\n" +
      "}\n" +
      "val Shared: Client = makeClient()\n" +
      "func makeClient(): Client {\n" +
      "  Client(retry = standardRetry(), limits = Limits(ceiling = 7))\n" +
      "}\n" +
      "func attempts(client: in Client): Int {\n" +
      "  var number = 1\n" +
      "  while true {\n" +
      "    match client.retry.decide(number, true) {\n" +
      "      case GiveUp -> return number\n" +
      "      case RetryAfter(_) -> ()\n" +
      "    }\n" +
      "    number = number + 1\n" +
      "  }\n" +
      "  0\n" +
      "}\n" +
      "func main(): Int {\n" +
      "  val holder = Holder(client = makeClient())\n" +
      "  Console.println(toString(attempts(holder.client)))\n" +
      "  Console.println(toString(holder.client.retry.budget()))\n" +
      "  Console.println(toString(holder.client.limits.doubled()))\n" +
      "  Console.println(toString(holder.client.limits.widened(1)))\n" +
      "  Console.println(toString(Shared.retry.label()))\n" +
      "  Console.println(toString(throughMid(wrap())))\n" +
      "  0\n" +
      "}\n",
    asDependency
  )
}

func facadePkg(asDependency: in Bool): NativeSourcePackage {
  sourcePackage(
    "Pu",
    "package Pu\n" + "import Pu.Client\n" + "pub use Pu.Client\n" + "pub func facadeOwn(): Int {\n" + "  1\n" + "}\n",
    asDependency
  )
}

func facadeClientPkg(asDependency: in Bool): NativeSourcePackage {
  sourcePackage(
    "Pu.Client",
    "package Pu.Client\n" + "import Pu.Inner\n" + "pub use Pu.Inner\n" +
      "pub func configFromEnv(name: in String): String {\n" +
      "  name + \"!\"\n" +
      "}\n" +
      "pub record Config {\n" +
      "  name: String\n" +
      "  retries: Int = 3\n" +
      "}\n" +
      "pub func Config.describe(c: in Config): String {\n" +
      "  c.name + \":\" + toString(c.retries)\n" +
      "}\n" +
      "pub enum Mode {\n" +
      "  case Slow\n" +
      "  case Fast\n" +
      "}\n" +
      "pub union Shape {\n" +
      "  case Dot\n" +
      "  case Circle(r: Int)\n" +
      "}\n" +
      "pub func areaOf(s: in Shape): Int {\n" +
      "  match s {\n" +
      "    case Dot -> 0\n" +
      "    case Circle(r) -> r * r\n" +
      "  }\n" +
      "}\n" +
      "pub generic[T] func ident(x: in T): T {\n" +
      "  x\n" +
      "}\n",
    asDependency
  )
}

func facadeInnerPkg(asDependency: in Bool): NativeSourcePackage {
  sourcePackage(
    "Pu.Inner",
    "package Pu.Inner\n" + "pub func deep(n: in Int): Int {\n" + "  n * 2\n" + "}\n" + "pub record Leaf {\n" +
      "  v: Int\n" +
      "}\n" +
      "pub type Meters = Int\n",
    asDependency
  )
}

func facadeOtherPkg(asDependency: in Bool): NativeSourcePackage {
  sourcePackage(
    "Pu.Other",
    "package Pu.Other\n" + "pub func configFromEnv(name: in String): String {\n" + "  \"other \" + name\n" + "}\n" +
      "pub record Config {\n" +
      "  wrong: Bool\n" +
      "}\n" +
      "pub record Leaf {\n" +
      "  a: Long\n" +
      "  b: Long\n" +
      "}\n" +
      "pub func deep(n: in Int): Int {\n" +
      "  0 - n\n" +
      "}\n" +
      "pub func touch(): Int {\n" +
      "  val c = Config(wrong = true)\n" +
      "  val l = Leaf(a = 1i64, b = 2i64)\n" +
      "  if c.wrong { deep(l.a.toInt()) } else { 0 }\n" +
      "}\n",
    asDependency
  )
}

func facadeMainPkg(asDependency: in Bool): NativeSourcePackage {
  sourcePackage(
    "Pu.Main",
    "package Pu.Main\n" + "import Std.Console as Console\n" + "import Pu as L\n" + "import Pu.Other as O\n" +
      "func modeNum(m: in L.Mode): Int {\n" +
      "  if m == L.Mode.Fast { 2 } else { 1 }\n" +
      "}\n" +
      "func leafOf(n: in Int): L.Leaf {\n" +
      "  L.Leaf(v = n)\n" +
      "}\n" +
      "func main(): Int {\n" +
      "  Console.println(L.configFromEnv(\"a\"))\n" +
      "  val c: L.Config = L.Config(name = \"n\")\n" +
      "  Console.println(L.Config.describe(c))\n" +
      "  Console.println(c.describe())\n" +
      "  Console.println(toString(modeNum(L.Mode.Fast)))\n" +
      "  Console.println(toString(L.areaOf(L.Circle(r = 3))))\n" +
      "  Console.println(toString(L.ident(4)))\n" +
      "  Console.println(toString(L.deep(4)))\n" +
      "  Console.println(toString(leafOf(5).v))\n" +
      "  val m: L.Meters = L.Meters.from(3)\n" +
      "  Console.println(toString(m.value))\n" +
      "  Console.println(toString(L.facadeOwn()))\n" +
      "  Console.println(toString(O.touch()))\n" +
      "  0\n" +
      "}\n",
    asDependency
  )
}

func defaultsAPkg(asDependency: in Bool): NativeSourcePackage {
  sourcePackage(
    "Df.A",
    "package Df.A\n" + "pub record RetryPolicy {\n" + "  maxAttempts: Int = 3\n" + "}\n" + "pub enum Mode {\n" +
      "  case Slow\n" +
      "  case Fast\n" +
      "}\n" +
      "pub union Backoff {\n" +
      "  case Fixed(ms: Int)\n" +
      "  case Never\n" +
      "}\n" +
      "pub func standardRetry(): RetryPolicy {\n" +
      "  RetryPolicy()\n" +
      "}\n" +
      "pub func lenientRetry(): RetryPolicy {\n" +
      "  RetryPolicy(maxAttempts = 9)\n" +
      "}\n" +
      "pub func tag(s: in String): String {\n" +
      "  \"a:\" + s\n" +
      "}\n" +
      "pub func seed(): Int {\n" +
      "  40\n" +
      "}\n" +
      "pub func backoffMs(b: in Backoff): Int {\n" +
      "  match b {\n" +
      "    case Fixed(ms) -> ms\n" +
      "    case Never -> 0\n" +
      "  }\n" +
      "}\n" +
      "pub func modeNum(m: in Mode): Int {\n" +
      "  if m == Fast { 2 } else { 1 }\n" +
      "}\n" +
      "pub func attemptsOf(p: in RetryPolicy): Int {\n" +
      "  p.maxAttempts\n" +
      "}\n" +
      "pub func stampOf(): Int {\n" +
      "  77\n" +
      "}\n",
    asDependency
  )
}

func defaultsBPkg(asDependency: in Bool): NativeSourcePackage {
  sourcePackage(
    "Df.B",
    "package Df.B\n" + "import Df.A\n" + "pub record Client {\n" + "  retry: RetryPolicy = standardRetry()\n" +
      "  label: String = tag(\"x\")\n" +
      "  mode: Mode = Fast\n" +
      "  backoff: Backoff = Fixed(ms = seed() + 2)\n" +
      "}\n" +
      "pub generic[T] record Box {\n" +
      "  item: T\n" +
      "  policy: RetryPolicy = lenientRetry()\n" +
      "}\n" +
      "pub protected type Counter {\n" +
      "  var n: Int = seed()\n" +
      "  entry bump(): Int {\n" +
      "    n = n + 1\n" +
      "    n\n" +
      "  }\n" +
      "}\n" +
      "pub interface Greeter {\n" +
      "  func greet(self: in Self, who: in String = tag(\"iface\")): String\n" +
      "}\n" +
      "pub record Plain {\n" +
      "  prefix: String\n" +
      "}\n" +
      "impl Greeter for Plain {\n" +
      "  func greet(self: in Self, who: in String = tag(\"iface\")): String {\n" +
      "    self.prefix + who\n" +
      "  }\n" +
      "}\n" +
      "pub func asGreeter(): Greeter {\n" +
      "  Plain(prefix = \">\")\n" +
      "}\n" +
      "pub opaque type Token {\n" +
      "  stamp: Int = stampOf()\n" +
      "}\n" +
      "pub func newToken(): Token {\n" +
      "  Token()\n" +
      "}\n" +
      "pub func tokenStamp(t: in Token): Int {\n" +
      "  t.stamp\n" +
      "}\n" +
      "pub func run(n: in Int, p: in RetryPolicy = lenientRetry()): Int {\n" +
      "  n + attemptsOf(p)\n" +
      "}\n" +
      "pub generic[T] func pick(x: in T, bonus: in Int = seed()): Int {\n" +
      "  bonus + 1\n" +
      "}\n" +
      "pub func clientAttempts(c: in Client): Int {\n" +
      "  attemptsOf(c.retry)\n" +
      "}\n" +
      "pub func clientMode(c: in Client): Int {\n" +
      "  modeNum(c.mode)\n" +
      "}\n" +
      "pub func clientBackoff(c: in Client): Int {\n" +
      "  backoffMs(c.backoff)\n" +
      "}\n" +
      "pub func boxAttempts(b: in Box[Int]): Int {\n" +
      "  attemptsOf(b.policy)\n" +
      "}\n",
    asDependency
  )
}

func defaultsMainPkg(asDependency: in Bool): NativeSourcePackage {
  sourcePackage(
    "Df.C",
    "package Df.C\n" + "import Std.Console as Console\n" + "import Df.B\n" + "func tag(s: in String): String {\n" +
      "  \"c:\" + s\n" +
      "}\n" +
      "func seed(): Int {\n" +
      "  7000\n" +
      "}\n" +
      "func main(): Int {\n" +
      "  val c = Client()\n" +
      "  Console.println(toString(clientAttempts(c)))\n" +
      "  Console.println(c.label)\n" +
      "  Console.println(toString(clientMode(c)))\n" +
      "  Console.println(toString(clientBackoff(c)))\n" +
      "  Console.println(toString(boxAttempts(Box(item = 1))))\n" +
      "  val k = Counter()\n" +
      "  Console.println(toString(k.bump()))\n" +
      "  Console.println(asGreeter().greet())\n" +
      "  Console.println(toString(run(1)))\n" +
      "  Console.println(toString(pick(\"s\")))\n" +
      "  Console.println(toString(tokenStamp(newToken())))\n" +
      "  0\n" +
      "}\n",
    asDependency
  )
}

func recvProject(order: in String): List[NativeSourcePackage] {
  val pkgs: List[NativeSourcePackage] = newList()
  for part in Str.split(order, " ") {
    if part == "D" {
      pkgs.add(recvDepPkg(true))
    } else if part == "M" {
      pkgs.add(recvMidPkg(true))
    } else {
      pkgs.add(recvAppPkg(false))
    }
  }
  pkgs
}

test "a method call on a field chain reaches the method of a dependency's type (ASan, #9136)" {
  // `client.retry.decide(n, true)`, a chain of three, a body method, a
  // receiver whose head is a module-level `val`, and the same call written in
  // a dependency package: each names a function nothing else calls.
  for order in ["D M A", "A M D", "M A D"] {
    val outcome = compileAndRunProject(recvProject(order))
    assertEqualInt(outcome.exitCode, 0, "exit code, package order " + order)
    assertEqual(outcome.stdout, "3\n30\n14\n8\n103\n1003\n", "methods called on field chains, package order " + order)
  }
}

func facadeProject(order: in String, asDependency: in Bool): List[NativeSourcePackage] {
  val pkgs: List[NativeSourcePackage] = newList()
  for part in Str.split(order, " ") {
    if part == "P" {
      pkgs.add(facadePkg(asDependency))
    } else if part == "C" {
      pkgs.add(facadeClientPkg(asDependency))
    } else if part == "I" {
      pkgs.add(facadeInnerPkg(asDependency))
    } else if part == "O" {
      pkgs.add(facadeOtherPkg(asDependency))
    } else {
      pkgs.add(facadeMainPkg(false))
    }
  }
  pkgs
}

test "a function re-exported with pub use is callable through the facade's alias (ASan, #9136)" {
  for order in ["L C T", "T C L", "C T L"] {
    val pkgs: List[NativeSourcePackage] = newList()
    for part in Str.split(order, " ") {
      if part == "L" {
        pkgs.add(
          sourcePackage(
            "Pb",
            "package Pb\n" + "import Pb.Client\n" + "pub use Pb.Client\n" + "pub func connect(name: in String): String {\n" +
              "  configFromEnv(name)\n" +
              "}\n",
            false
          )
        )
      } else if part == "C" {
        pkgs.add(
          sourcePackage(
            "Pb.Client",
            "package Pb.Client\n" + "pub func configFromEnv(name: in String): String {\n" + "  name + \"!\"\n" + "}\n",
            false
          )
        )
      } else {
        pkgs.add(
          sourcePackage(
            "Pb.Main",
            "package Pb.Main\n" + "import Std.Console as Console\n" + "import Pb as L\n" + "func main(): Int {\n" +
              "  Console.println(L.configFromEnv(\"a\"))\n" +
              "  Console.println(L.connect(\"b\"))\n" +
              "  0\n" +
              "}\n",
            false
          )
        )
      }
    }
    val outcome = compileAndRunProject(pkgs)
    assertEqualInt(outcome.exitCode, 0, "exit code, package order " + order)
    assertEqual(outcome.stdout, "a!\nb!\n", "L.configFromEnv is Pb.Client's, package order " + order)
  }
}

test "paths through a facade follow chains of pub use for every kind of declaration (ASan, #9136)" {
  // `Pu` re-exports `Pu.Client`, which re-exports `Pu.Inner`; `Pu.Other`
  // declares the same names with other layouts and results. Through the alias
  // of `Pu`: a function, a record and its type, a dot-named function, a
  // method, an enum case, a union case, a generic function, and a function, a
  // record and a distinct type two re-exports away.
  for asDependency in [true, false] {
    for order in ["P C I O M", "O I C P M", "M O P I C"] {
      val outcome = compileAndRunProject(facadeProject(order, asDependency))
      val what = "package order " + order + (if asDependency { ", library as a dependency" } else { "" })
      assertEqualInt(outcome.exitCode, 0, "exit code, " + what)
      assertEqual(outcome.stdout, "a!\nn:3\nn:3\n2\n9\n4\n8\n5\n3\n1\n-1\n", "names through the facade, " + what)
    }
  }
}

func defaultsProject(order: in String, libraryAsDependency: in Bool): List[NativeSourcePackage] {
  val pkgs: List[NativeSourcePackage] = newList()
  for part in Str.split(order, " ") {
    if part == "A" {
      pkgs.add(defaultsAPkg(true))
    } else if part == "B" {
      pkgs.add(defaultsBPkg(libraryAsDependency))
    } else {
      pkgs.add(defaultsMainPkg(false))
    }
  }
  pkgs
}

test "a field default that alone calls a dependency's function builds (ASan, #9136)" {
  for order in ["R C T", "T C R", "C T R"] {
    val pkgs: List[NativeSourcePackage] = newList()
    for part in Str.split(order, " ") {
      if part == "R" {
        pkgs.add(
          sourcePackage(
            "Dr.Retry",
            "package Dr.Retry\n" + "pub record RetryPolicy {\n" + "  maxAttempts: Int = 3\n" + "}\n" +
              "pub func standardRetry(): RetryPolicy {\n" +
              "  RetryPolicy()\n" +
              "}\n" +
              "pub func attemptsOf(p: in RetryPolicy): Int {\n" +
              "  p.maxAttempts\n" +
              "}\n",
            true
          )
        )
      } else if part == "C" {
        pkgs.add(
          sourcePackage(
            "Dr.Client",
            "package Dr.Client\n" + "import Dr.Retry\n" + "pub record Client {\n" + "  retry: RetryPolicy = standardRetry()\n" +
              "}\n" +
              "pub func attempts(c: in Client): Int {\n" +
              "  attemptsOf(c.retry)\n" +
              "}\n",
            false
          )
        )
      } else {
        pkgs.add(
          sourcePackage(
            "Dr.Main",
            "package Dr.Main\n" + "import Dr.Client\n" + "func main(): Int {\n" + "  attempts(Client())\n" + "}\n",
            false
          )
        )
      }
    }
    val outcome = compileAndRunProject(pkgs)
    assertEqualInt(outcome.exitCode, 3, "Client() takes Dr.Retry.standardRetry(), package order " + order)
  }
}

test "a field default that alone calls a standard library function builds (ASan, #9136)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    sourcePackage(
      "Ds.Main",
      "package Ds.Main\n" + "import Std.Console as Console\n" + "import Std.String as Str\n" + "record Shout {\n" +
        "  text: String = Str.toUpper(\"abc\")\n" +
        "}\n" +
        "func main(): Int {\n" +
        "  Console.println(Shout().text)\n" +
        "  0\n" +
        "}\n",
      false
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(outcome.exitCode, 0, "exit code")
  assertEqual(outcome.stdout, "ABC\n", "the default ran Std.String.toUpper")
}

test "a default expression means the names of the package that declares it (ASan, #9136)" {
  // `Df.B`'s defaults call `Df.A`'s `tag` and `seed`; `Df.C`, which builds the
  // records and makes the calls, does not import `Df.A` and declares its own
  // `tag` and `seed`. Field defaults of a record, a generic record, a
  // protected type and an opaque type (whose default alone calls `stampOf`),
  // and parameter defaults of an interface method, a function and a generic
  // function.
  for libraryAsDependency in [true, false] {
    for order in ["A B C", "C B A", "B C A"] {
      val outcome = compileAndRunProject(defaultsProject(order, libraryAsDependency))
      val what = "package order " + order + (if libraryAsDependency { ", library as a dependency" } else { "" })
      assertEqualInt(outcome.exitCode, 0, "exit code, " + what)
      assertEqual(outcome.stdout, "3\na:x\n2\n42\n9\n41\n>a:iface\n10\n41\n77\n", "defaults of Df.B, " + what)
    }
  }
}

test "throw is refused with its line, function and package (#9606)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    sourcePackage(
      "Th.Lib",
      "package Th.Lib\n" + "pub func fail(code: in Int): Int {\n" + "  throw \"x\"\n" + "}\n",
      true
    )
  )
  pkgs.add(
    sourcePackage(
      "Th.Main",
      "package Th.Main\n" + "import Th.Lib\n" + "func main(): Int {\n" + "  fail(1)\n" + "}\n",
      false
    )
  )
  assertPanicsWith(
    "a throw in a dependency's function is located in that function",
    "error[N0007] 3:3: 'throw' is not supported for --target native (D-N-003: panics abort), in function 'fail' of package 'Th.Lib'",
    { -> val _ = compileAndRunProject(pkgs) }
  )
}

test "an unsupported catch type is refused with its line, function and package (#9136, D1584)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    sourcePackage(
      "Tr.Guard",
      "package Tr.Guard\n" + "pub func guarded(body: in () -> Unit): Bool {\n" + "  try {\n" + "    body()\n" +
        "    false\n" +
        "  } catch ArgumentException as _ {\n" +
        "    true\n" +
        "  }\n" +
        "}\n",
      true
    )
  )
  pkgs.add(
    sourcePackage(
      "Tr.Main",
      "package Tr.Main\n" + "import Tr.Guard\n" + "func main(): Int {\n" +
        "  if guarded({ -> panic(\"x\") }) { 1 } else { 0 }\n" +
        "}\n",
      false
    )
  )
  assertPanicsWith(
    "a try in a dependency's function is located in that function",
    "error[N0041] 3:3: 'catch ArgumentException' is not supported for --target native: only 'catch Bug' and 'catch Exception' (every panic), in function 'guarded' of package 'Tr.Guard'",
    { -> val _ = compileAndRunProject(pkgs) }
  )
}

// `import P.{Apply}` brings the alias only: its target names a record of a
// third package the entry package does not import (#8894).
test "an imported function alias whose target type is not imported compiles (ASan)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(name = "AliasImp.Base", sources = ["package AliasImp.Base\npub record Gadget {\n  n: Int\n}\n"])
  )
  pkgs.add(
    NativeSourcePackage(
      name = "AliasImp.Lib",
      sources = [
        "package AliasImp.Lib\nimport AliasImp.Base\npub alias Apply = (Gadget) -> Int\n" +
          "pub func run(f: in Apply): Int { f(Gadget(n = 20)) }\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "AliasImp.App",
      sources = [
        "package AliasImp.App\nimport AliasImp.Lib.{Apply, run}\nimport Std.Console as Console\n" +
          "func twice(f: in Apply): Int { run(f) * 2 }\n" +
          "func main(): Int {\n  Console.println(toString(twice({ b -> b.n + 1 })))\n  0\n}\n"
      ]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(outcome.exitCode, 0, "imported alias exit code")
  assertTrue(Str.contains(outcome.stdout, "42"), "imported alias output")
}

// The layouts of records and unions come from the TIR declarations (docs/70 §8, #8894): generic records over
// another package's types, a distinct type and a nested alias written in a field, and a type of a package the
// entry package does not import, reached through a dependency's record.
test "record, union and protected layouts of types from unimported packages and aliases (ASan)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "Hdr.Base",
      sources = [
        "package Hdr.Base\n" + "pub type Meters = Long derives Equals\n" + "pub alias Tag = String\n" +
          "pub record Pair[A, B] {\n  left: A\n  right: B\n}\n" +
          "pub union Shape {\n  case Dot\n  case Line(len: Meters, label: Tag)\n}\n" +
          "pub record Leg {\n  var name: Tag\n  shape: Shape\n  sizes: Pair[Int, Meters]\n}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Hdr.Mid",
      sources = [
        "package Hdr.Mid\n" + "import Hdr.Base\n" + "import Std.Collections\n" +
          "pub alias Legs = List[Leg]\n" +
          "pub record Route {\n  var legs: Legs\n  count: Option[Int]\n}\n" +
          "pub func oneLeg(): Route {\n" +
          "  val legs: Legs = newList()\n" +
          "  legs.add(Leg(name = \"a\", shape = Line(len = Meters(3i64), label = \"l\"), " +
          "sizes = Pair(left = 1, right = Meters(2i64))))\n" +
          "  Route(legs = legs, count = Some(value = 1))\n}\n" +
          "pub func describe(r: in Route): Long {\n" +
          "  var total = 0i64\n" +
          "  for leg in r.legs {\n" +
          "    total = total + leg.sizes.right.value + match leg.shape {\n" +
          "      case Line(n, _) -> n.value\n      case Dot -> 0i64\n    }\n  }\n  total\n}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Hdr.App",
      sources = [
        "package Hdr.App\n" + "import Hdr.Mid\n" + "import Std.Console as Console\n" +
          "protected type Tally {\n  var last: Route = oneLeg()\n  func total(): Long {\n    describe(last)\n  }\n}\n" +
          "func main(): Int {\n" +
          "  val t = Tally()\n" +
          "  Console.println(toString(t.total()))\n" +
          "  0\n}\n"
      ]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(outcome.exitCode, 0, "unimported header types exit code")
  assertTrue(Str.contains(outcome.stdout, "5"), "unimported header types output")
}

// Signatures, interface slots, protected wrappers and module values are typed from the TIR (docs/70 §8, #8894):
// imported aliases in every position, `Self` in an interface, a member a protected type gets from an `impl`, and a
// module value of a generic instance.
test "signatures, interface slots and protected members of imported aliases and generic instances (ASan)" {
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(
    NativeSourcePackage(
      name = "Sig.Base",
      sources = [
        "package Sig.Base\n" + "pub alias Tag = String\n" + "pub alias Count = Int\n" +
          "pub record Pair[A, B] {\n  left: A\n  right: B\n}\n" +
          "pub interface Labelled {\n  func label(t: in Tag): Tag\n  func same(o: in Self): Bool\n" +
          "  func bump(n: inout Count): Count\n}\n"
      ]
    )
  )
  pkgs.add(
    NativeSourcePackage(
      name = "Sig.App",
      sources = [
        "package Sig.App\n" + "import Sig.Base\n" + "import Std.Console as Console\n" +
          "protected type Counter {\n  var n: Count = 0\n  entry add(by: in Count): Count {\n    n = n + by\n    n\n  }\n}\n" +
          "impl Labelled for Counter {\n" +
          "  func label(t: in Tag): Tag {\n    t + \"!\"\n  }\n" +
          "  func same(o: in Counter): Bool {\n    true\n  }\n" +
          "  func bump(n: inout Count): Count {\n    n = n + 1\n    n\n  }\n}\n" +
          "val origin: Pair[Count, Tag] = Pair(left = 7, right = \"at\")\n" +
          "func describe(l: in Labelled): Tag {\n" +
          "  var k: Count = 1\n" +
          "  val _ = l.bump(k)\n" +
          "  l.label(toString(k))\n}\n" +
          "func main(): Count {\n" +
          "  val c = Counter()\n" +
          "  val _ = c.add(3)\n" +
          "  Console.println(describe(c) + origin.right + toString(origin.left) + toString(c.add(0)))\n" +
          "  0\n}\n"
      ]
    )
  )
  val outcome = compileAndRunProject(pkgs)
  assertEqualInt(outcome.exitCode, 0, "imported alias signature exit code")
  assertTrue(Str.contains(outcome.stdout, "2!at73"), "imported alias signature output")
}

test "a standard-library function only an inherited interface clause calls is linked (ASan)" {
  // `Str.equalsCaseInsensitive` is reached only through the `requires:` that
  // `Named`'s `impl` method inherits, which no AST body of the impl spells.
  val iface = "package Proj.Iface\n" + "import Std.Core\n" + "import Std.String as Str\n" + "pub interface Named {\n" +
    "  func greet(self: in Self, who: in String): Int\n" +
    "    requires: Str.equalsCaseInsensitive(who, \"ada\")\n" +
    "}\n"
  val app = "package Proj.App\n" + "import Std.Core\n" + "import Std.Console as Console\n" + "import Proj.Iface\n" +
    "record Greeter { n: Int }\n" +
    "impl Named for Greeter {\n" +
    "  func greet(self: in Greeter, who: in String): Int {\n    self.n\n  }\n" +
    "}\n" +
    "func main(): Int {\n" +
    "  val g = Greeter(n = 7)\n" +
    "  Console.println(\"ok=\" + g.greet(\"ADA\").toString())\n" +
    "  Console.println(\"unreachable \" + g.greet(\"bob\").toString())\n" +
    "  0\n" +
    "}\n"
  val pkgs: List[NativeSourcePackage] = newList()
  pkgs.add(NativeSourcePackage(name = "Proj.App", sources = [app]))
  pkgs.add(NativeSourcePackage(name = "Proj.Iface", sources = [iface]))
  val ran = compileAndRunProject(pkgs)
  assertTrue(Str.contains(ran.stdout, "ok=7"), "the inherited clause holds: " + ran.stdout + ran.stderr)
  assertTrue(ran.exitCode != 0, "the inherited clause rejects a wrong argument")
  assertTrue(Str.contains(ran.stderr, "PreconditionViolated"), "message: " + ran.stderr)
  assertFalse(Str.contains(ran.stdout, "unreachable"), "the body did not run")
}
