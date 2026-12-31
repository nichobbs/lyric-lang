//! A call that leaves out a defaulted argument of a callee in a restored
//! (precompiled) dependency takes the callee's default, on both targets
//! (#7827).
//!
//! The defaults are read from the declaring package's interface as typed
//! TIR (D482, D1565), so no default is compiled into the producer and none
//! crosses as source: a default reading a private value of the library
//! works, and a widening default converts in the library.  A call takes the
//! defaults of the declaration it resolves through, as within a package: the
//! interface member's on an interface-typed value, the `impl` method's on
//! the concrete type.  Two overloads of one method each keep their own
//! default (#8085), and so do a record method and a dot-named function of
//! the same type and name (#8097).  A generic `impl`'s defaults are exported too
//! (#8099, #8076).  A restored record method and dot-named function of the same
//! name and different arity each answer the calls the checker resolved to
//! them (#8098), and a public generic function whose body leaves out an
//! overloaded method's default binds the checker's overload when another
//! package specialises it, in the same build or restored.
//!
//! Each case builds a producer DLL / JAR through `Lyric.Emitter.emitProject`,
//! then a consumer that restores it (`restoredDllPaths`), runs it and
//! compares its output.
//!
//! Run in CI via native `lyric test` with LYRIC_LOAD_COMPILER=1 (it imports
//! `Lyric.Emitter`, a compiler package).
@test_module
package Lyric.RestoredDefaultArgsSelfTest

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
import Lyric.Emitter as Emitter
import Lyric.DotnetTarget as DT
import Std.Zip as Zip
import Lyric.Iface.{Iface, IfDecl, IfDFunc, IfParam, decodeIface, encodeIface}
import Lyric.Symbols.{newDefPathInterner}
import Lyric.DiagnosticUtil as DiagUtil

// ─── Harness ─────────────────────────────────────────────────────────────────
func tempBase(): String {
  Environment.getVarOrDefault("TMPDIR", Environment.getVarOrDefault("TEMP", Environment.getVarOrDefault("TMP", "/tmp")))
}

func freshTempDir(label: in String): String {
  val root = Path.join(tempBase(), "lyric-restored-defaults-" + label + "-" + uuidToString(newUuid()))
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

func runtimeConfigJson(): String {
  DT.runtimeConfigJson("")
}

func writeRuntimeConfig(dllPath: in String): Unit {
  val stem = Path.basename(dllPath).substring(0, Path.basename(dllPath).length - 4)
  match File.writeText(Path.join(Path.dirname(dllPath), stem + ".runtimeconfig.json"), runtimeConfigJson()) {
    case Ok(_) -> ()
    case Err(e) -> panic("cannot write runtimeconfig for " + dllPath + ": " + IOError.message(e))
  }
}

func mkPkg(name: in String, source: in String): Emitter.ProjectPackage {
  val srcs: List[String] = newList()
  srcs.add(source)
  val paths: List[String] = newList()
  paths.add("")
  Emitter.ProjectPackage(name = name, sources = srcs, paths = paths)
}

// Compile one package to `outPath` for `target`, restoring `restored`
// (`<package>\t<path>` entries).  True on success.
func emitOne(
  pkgName: in String,
  source: in String,
  outPath: in String,
  target: in Emitter.CompileTarget,
  restored: in List[String],
): Bool {
  match emitOneResult(pkgName, source, outPath, target, restored).outputPath {
    case Some(_) -> true
    case None -> false
  }
}

func projectRequest(
  pkgName: in String,
  source: in String,
  outPath: in String,
  target: in Emitter.CompileTarget,
  restored: in List[String],
): Emitter.EmitProjectRequest {
  val pkgs: List[Emitter.ProjectPackage] = newList()
  pkgs.add(mkPkg(pkgName, source))
  Emitter.EmitProjectRequest(
    packages = pkgs,
    assemblyName = pkgName,
    outputPath = outPath,
    target = target,
    restoredDllPaths = restored,
    activeFeatures = newList(),
    declaredFeatures = newList(),
    packageVersion = "",
    depTemplateSrcs = newList(),
    nugetAssemblyPaths = newList(),
    defines = newList(),
    packageFeatures = Emitter.noPackageFeatures(),
    contractsEnabled = true
  )
}

func emitOneResult(
  pkgName: in String,
  source: in String,
  outPath: in String,
  target: in Emitter.CompileTarget,
  restored: in List[String],
): Emitter.EmitResult {
  Emitter.emitProject(projectRequest(pkgName, source, outPath, target, restored))
}

// Build the producer, then a consumer restoring it, run the consumer and
// return its trimmed stdout.  Fails the test with the stage that failed.
func runRestored(label: in String, jvm: in Bool, libSrc: in String, appSrc: in String): String {
  val dir = freshTempDir(label + (if jvm { "-jvm" } else { "-dotnet" }))
  val ext = if jvm { ".jar" } else { ".dll" }
  val target = if jvm { Emitter.Jvm } else { Emitter.Dotnet }
  val libPath = Path.join(dir, "Rd.Lib" + ext)
  val noRestored: List[String] = newList()
  if not emitOne("Rd.Lib", libSrc, libPath, target, noRestored) {
    cleanup(dir)
    panic(label + ": the library failed to compile")
  }
  val appPath = Path.join(dir, "Rd.App" + ext)
  val restored: List[String] = newList()
  restored.add("Rd.Lib\t" + libPath)
  if not emitOne("Rd.App", appSrc, appPath, target, restored) {
    cleanup(dir)
    panic(label + ": the consumer failed to compile against the restored library")
  }
  val args: List[String] = newList()
  val captured = if jvm {
    args.add("-jar")
    args.add(appPath)
    Capture.runCaptureWithDiagnostics("java", args, "")
  } else {
    Emitter.copyStdlibDllsBeside(appPath, Emitter.findCompiledStdlibDir())
    writeRuntimeConfig(appPath)
    args.add("exec")
    args.add(appPath)
    Capture.runCaptureWithDiagnostics("dotnet", args, "")
  }
  cleanup(dir)
  assertEqualInt(captured.exitCode, 0, label + ": the consumer exits 0 (stderr=" + captured.stderr + ")")
  Str.trim(captured.stdout)
}

func assertLines(label: in String, actual: in String, expected: in List[String]): Unit {
  val lines = Str.split(actual, "\n")
  assertEqualInt(lines.length, expected.count, label + ": line count of\n" + actual)
  var i = 0
  while i < lines.length and i < expected.count {
    assertEqual(Str.trim(lines[i]), expected[i], label + ": line " + toString(i + 1))
    i = i + 1
  }
}

// ─── Sources ─────────────────────────────────────────────────────────────────
func libSource(): String {
  "package Rd.Lib\n\n" + "val base: Int = 100\n" + "pub val bigU: UInt = 4000000000u32\n\n" +
    "pub func f(x: in Int = 5): Int {\n  x * 10\n}\n\n" +
    "pub func fromBase(x: in Int = base + 1): Int {\n  x\n}\n\n" +
    "pub func widened(x: in ULong = bigU): ULong {\n  x\n}\n\n" +
    "pub func mixed(a: in Int, b: in Int = 10, c: in Int = 100): Int {\n  a + b * 2 + c * 3\n}\n\n" +
    "pub record Acc {\n  n: Int\n\n  func add(self: in Acc, x: in Int = 5): Int {\n    self.n + x\n  }\n\n" +
    "  func at(self: in Acc, i: in Int, f: in Int = 3): Int {\n    i * f\n  }\n\n" +
    "  func at(self: in Acc, i: in Int, j: in Int, k: in Int, f: in Int = 4): Int {\n    i + j + k + f * 100\n  }\n}\n\n" +
    "pub func Acc.scaled(self: in Acc, k: in Int = 3): Int {\n  self.n * k\n}\n\n" +
    "pub interface Shape {\n  func area(self: in Self, scale: in Int = 2): Int\n\n" +
    "  func describe(self: in Self, prefix: in String = \"shape:\"): String {\n" +
    "    prefix + toString(self.area())\n  }\n}\n\n" +
    "pub record Sq {\n  s: Int\n}\n\n" +
    "impl Shape for Sq {\n  func area(self: in Sq, scale: in Int = 3): Int {\n    self.s * scale\n  }\n}\n\n" +
    "pub func areaOf(sh: in Shape): Int {\n  sh.area()\n}\n"
}

func appSource(): String {
  "package Rd.App\n\n" + "import Rd.Lib\n\n" + "record Tri {\n  b: Int\n}\n\n" +
    "impl Shape for Tri {\n  func area(self: in Tri, scale: in Int = 2): Int {\n    self.b * scale + 1\n  }\n}\n\n" +
    "func viaShape(sh: in Shape): Int {\n  sh.area()\n}\n\n" +
    "func main(): Unit {\n" +
    "  println(toString(f()))\n" +
    "  println(toString(f(2)))\n" +
    "  println(toString(f(x = 3)))\n" +
    "  println(toString(fromBase()))\n" +
    "  println(toString(widened()))\n" +
    "  println(toString(mixed(1, c = 3)))\n" +
    "  println(toString(Acc(n = 1).add()))\n" +
    "  println(toString(Acc(n = 4).scaled()))\n" +
    "  println(toString(Acc(n = 0).at(5)))\n" +
    "  println(toString(Acc(n = 0).at(1, 2, 3)))\n" +
    "  println(toString(Sq(s = 4).area()))\n" +
    "  println(toString(viaShape(Sq(s = 4))))\n" +
    "  println(toString(areaOf(Sq(s = 4))))\n" +
    "  println(Sq(s = 4).describe())\n" +
    "  println(toString(viaShape(Tri(b = 4))))\n" +
    "  println(toString(Tri(b = 4).area()))\n" +
    "}\n"
}

func expectedLines(): List[String] {
  val e: List[String] = newList()
  e.add("50")
  e.add("20")
  e.add("30")
  e.add("101")
  e.add("4000000000")
  e.add("30")
  e.add("6")
  e.add("12")
  e.add("15")
  e.add("406")
  e.add("12")
  e.add("8")
  e.add("8")
  e.add("shape:12")
  e.add("9")
  e.add("9")
  e
}

// ─── Tests ───────────────────────────────────────────────────────────────────
// Format 15 carries every opaque type's fields for layout, and a `Self` return as written.  Neither gives a consumer
// access: the fields stay private to the declaring package.
func layoutLib(): String {
  "package Rd.Lib\n\n" + "pub opaque type Secret {\n  v: Int\n}\n\n" + "pub func mk(): Secret {\n  Secret(v = 1)\n}\n\n" +
    "pub func peek(s: in Secret): Int {\n  s.v\n}\n\n" +
    "pub record Node {\n  n: Int\n\n  func dup(self: in Node): Self {\n    self\n  }\n}\n"
}

func layoutApp(): String {
  "package Rd.App\n\n" + "import Rd.Lib\n\n" + "func main(): Unit {\n" + "  println(toString(peek(mk())))\n" +
    "  println(toString(Node(n = 5).dup().dup().n))\n" +
    "}\n"
}

func layoutLines(): List[String] {
  val e: List[String] = newList()
  e.add("1")
  e.add("5")
  e
}

// The codes the type check of a consumer of the built library reports (the emitter's build result only says it failed).
func consumerTypeCodes(label: in String, jvm: in Bool, libSrc: in String, appSrc: in String): String {
  val dir = freshTempDir(label + (if jvm { "-jvm" } else { "-dotnet" }))
  val ext = if jvm { ".jar" } else { ".dll" }
  val target = if jvm { Emitter.Jvm } else { Emitter.Dotnet }
  val libPath = Path.join(dir, "Rd.Lib" + ext)
  val noRestored: List[String] = newList()
  if not emitOne("Rd.Lib", libSrc, libPath, target, noRestored) {
    cleanup(dir)
    panic(label + ": the library failed to compile")
  }
  val restored: List[String] = newList()
  restored.add("Rd.Lib\t" + libPath)
  val located = Emitter.typeCheckProject(
    projectRequest("Rd.App", appSrc, Path.join(dir, "Rd.App" + ext), target, restored)
  )
  cleanup(dir)
  var codes = ""
  for d in located {
    codes = codes + d.diagnostic.code + " "
  }
  codes
}

// Each access to a restored opaque type's representation, with the diagnostic it gets.
func opaqueApp(body: in String): String {
  "package Rd.App\n\n" + "import Std.Core\n" + "import Rd.Lib\n\n" + "func main(): Unit {\n" + "  " + body + "\n" +
    "}\n"
}

func assertRefused(jvm: in Bool, label: in String, body: in String, code: in String): Unit {
  val got = consumerTypeCodes("opaque-" + label, jvm, layoutLib(), opaqueApp(body))
  assertTrue(Str.contains(got, code), label + ": expected " + code + ", got " + got)
}

func assertOpaqueRefused(jvm: in Bool): Unit {
  assertRefused(jvm, "construct", "println(toString(peek(Secret(v = 2))))", "T0100")
  assertRefused(jvm, "read", "println(toString(mk().v))", "T0102")
  assertRefused(jvm, "copy", "println(toString(peek(mk().copy(v = 3))))", "T0100")
  assertRefused(jvm, "match", "match mk() {\n    case Secret { v } -> println(toString(v))\n  }", "T0102")
}

test "a restored opaque type and a written Self return work on dotnet (format 15)" {
  assertLines("dotnet layout", runRestored("layout", false, layoutLib(), layoutApp()), layoutLines())
}

test "a restored opaque type and a written Self return work on the JVM (format 15)" {
  assertLines("jvm layout", runRestored("layout", true, layoutLib(), layoutApp()), layoutLines())
}

test "a consumer cannot construct, read, copy or match a restored opaque type on dotnet (format 15)" {
  assertOpaqueRefused(false)
}

test "a consumer cannot construct, read, copy or match a restored opaque type on the JVM (format 15)" {
  assertOpaqueRefused(true)
}

// A module value the library inlines, and so keeps in no field, is inlined by the consumer too (D1534).
func literalValLib(): String {
  "package Rd.Lib\n\n" + "pub val yes: Bool = true\n" + "pub val letter: Char = 'q'\n" +
    "pub val bigU: UInt = 4000000000u32\n" +
    "pub val smallB: Byte = 200u8\n" +
    "pub val wide: ULong = 9000000000u64\n" +
    "pub val neg: Int = -3\n" +
    "pub val five: Long = 5\n"
}

func literalValApp(): String {
  "package Rd.App\n\n" + "import Rd.Lib\n\n" + "func main(): Unit {\n" + "  println(toString(yes))\n" +
    "  println(toString(letter))\n" +
    "  println(toString(bigU))\n" +
    "  println(toString(smallB))\n" +
    "  println(toString(wide))\n" +
    "  println(toString(neg))\n" +
    "  println(toString(five + 3000000000i64))\n" +
    "}\n"
}

func literalValLines(): List[String] {
  val e: List[String] = newList()
  e.add("true")
  e.add("q")
  e.add("4000000000")
  e.add("200")
  e.add("9000000000")
  e.add("-3")
  e.add("3000000005")
  e
}

test "a restored literal pub val reads its value on dotnet" {
  assertLines(
    "dotnet literal vals",
    runRestored("literalvals", false, literalValLib(), literalValApp()),
    literalValLines()
  )
}

test "a restored literal pub val reads its value on the JVM" {
  assertLines("jvm literal vals", runRestored("literalvals", true, literalValLib(), literalValApp()), literalValLines())
}

test "a restored callee's omitted defaults are filled on dotnet (#7827)" {
  assertLines("dotnet", runRestored("defaults", false, libSource(), appSource()), expectedLines())
}

test "a restored callee's omitted defaults are filled on the JVM (#7827)" {
  assertLines("jvm", runRestored("defaults", true, libSource(), appSource()), expectedLines())
}

// A public generic function's defaults whose type names no type parameter
// are exported too (#8085).
test "a restored generic function's non-generic default is filled on dotnet (#8085)" {
  val lib = "package Rd.Lib\n\nimport Std.Collections\n\n" +
    "pub func idOr[T](v: in List[T], n: in Int = 7): Int {\n  n + v.count\n}\n"
  val app = "package Rd.App\n\nimport Std.Collections\nimport Rd.Lib\n\nfunc main(): Unit {\n" +
    "  val xs: List[String] = newList()\n  println(toString(idOr(xs)))\n  println(toString(idOr(xs, 2)))\n}\n"
  val e: List[String] = newList()
  e.add("7")
  e.add("2")
  assertLines("dotnet generic", runRestored("generic", false, lib, app), e)
}

test "a restored generic function's non-generic default is filled on the JVM (#8085, #8089)" {
  val lib = "package Rd.Lib\n\nimport Std.Collections\n\n" +
    "pub func idOr[T](v: in List[T], n: in Int = 7): Int {\n  n + v.count\n}\n"
  val app = "package Rd.App\n\nimport Std.Collections\nimport Rd.Lib\n\nfunc main(): Unit {\n" +
    "  val xs: List[String] = newList()\n  println(toString(idOr(xs)))\n  println(toString(idOr(xs, 2)))\n}\n"
  val e: List[String] = newList()
  e.add("7")
  e.add("2")
  assertLines("jvm generic", runRestored("generic", true, lib, app), e)
}

// #8089: a restored generic free function is callable with a bare `T`, a
// `List[T]` and an `Option[T]` parameter: the consumer builds the call
// descriptor the way the library erased it.
func genericLib(): String {
  "package Rd.Lib\n\nimport Std.Core\nimport Std.Collections\n\n" + "pub func ident[T](x: in T): T {\n  x\n}\n\n" +
    "pub func firstOr[T](xs: in List[T], d: in T): T {\n  if xs.count == 0 {\n    d\n  } else {\n    xs[0]\n  }\n}\n\n" +
    "pub func optOr[T](o: in Option[T], d: in T): T {\n  match o {\n    case Some(v) -> v\n    case None -> d\n  }\n}\n"
}

func genericApp(): String {
  "package Rd.App\n\nimport Std.Core\nimport Std.Collections\nimport Rd.Lib\n\nfunc main(): Unit {\n" +
    "  println(toString(ident(41) + 1))\n" +
    "  println(ident(\"s\"))\n" +
    "  val xs: List[Int] = newList()\n  xs.add(9)\n" +
    "  println(toString(firstOr(xs, 1)))\n" +
    "  val none: List[String] = newList()\n  println(firstOr(none, \"dflt\"))\n" +
    "  println(toString(optOr(Some(5), 0)))\n" +
    "  val n: Option[Int] = None\n  println(toString(optOr(n, 3)))\n}\n"
}

func genericLines(): List[String] {
  val e: List[String] = newList()
  e.add("42")
  e.add("s")
  e.add("9")
  e.add("dflt")
  e.add("5")
  e.add("3")
  e
}

test "a restored generic function is callable on dotnet (#8089)" {
  assertLines("dotnet", runRestored("genfn", false, genericLib(), genericApp()), genericLines())
}

test "a restored generic function is callable on the JVM (#8089)" {
  assertLines("jvm", runRestored("genfn", true, genericLib(), genericApp()), genericLines())
}

// #8097: a record method and a dot-named function of the same type, name
// and parameters each keep their own default across the restored boundary,
// and a parameter that declares no default stays required even when the
// same-named method's parameter has one.
func methodAndDotNamedLib(): String {
  "package Rd.Lib\n\n" + "pub record Acc {\n  n: Int\n\n" +
    "  func scaled(self: in Acc, k: in Int = 7): Int {\n    self.n - k\n  }\n\n" +
    "  func trim(self: in Acc, k: in Int = 2): Int {\n    self.n - k\n  }\n}\n\n" +
    "pub func Acc.scaled(self: in Acc, k: in Int = 3): Int {\n  self.n * k\n}\n\n" +
    "pub func Acc.trim(self: in Acc, k: in Int): Int {\n  self.n + k\n}\n"
}

func methodAndDotNamedApp(): String {
  "package Rd.App\n\n" + "import Rd.Lib\n\n" + "func main(): Unit {\n" + "  println(toString(Acc(n = 4).scaled()))\n" +
    "  println(toString(Acc.scaled(Acc(n = 4))))\n" +
    "  println(toString(Acc(n = 9).trim()))\n" +
    "  println(toString(Acc.trim(Acc(n = 9), 1)))\n" +
    "}\n"
}

func methodAndDotNamedLines(): List[String] {
  val e: List[String] = newList()
  e.add("-3")
  e.add("12")
  e.add("7")
  e.add("10")
  e
}

// A generic protected type's constructor takes every field, so a restored consumer that leaves one out passes its declared
// default: without it recorded the consumer passed 0 and broke the invariant (D1563).
func protectedLib(): String {
  "package Rd.Lib\n\npub protected type Cell[T] {\n  var n: Int = 1\n  invariant: n > 0\n\n  func get(): Int {\n    n\n  }\n}\n"
}

func protectedApp(): String {
  "package Rd.App\n\nimport Rd.Lib\n\nfunc main(): Unit {\n  val c: Cell[String] = Cell()\n  println(toString(c.get()))\n}\n"
}

test "a restored generic protected type's omitted field takes its declared default on dotnet (D1563)" {
  val e: List[String] = newList()
  e.add("1")
  assertLines("dotnet protected", runRestored("protected", false, protectedLib(), protectedApp()), e)
}

test "a restored generic protected type's omitted field takes its declared default on the JVM (D1563)" {
  val e: List[String] = newList()
  e.add("1")
  assertLines("jvm protected", runRestored("protected", true, protectedLib(), protectedApp()), e)
}

// True when a consumer of `libSrc` compiles; the library must.
func consumerCompiles(label: in String, jvm: in Bool, libSrc: in String, appSrc: in String): Bool {
  val dir = freshTempDir(label + (if jvm { "-jvm" } else { "-dotnet" }))
  val ext = if jvm { ".jar" } else { ".dll" }
  val target = if jvm { Emitter.Jvm } else { Emitter.Dotnet }
  val libPath = Path.join(dir, "Rd.Lib" + ext)
  val noRestored: List[String] = newList()
  if not emitOne("Rd.Lib", libSrc, libPath, target, noRestored) {
    cleanup(dir)
    panic(label + ": the library failed to compile")
  }
  val restored: List[String] = newList()
  restored.add("Rd.Lib\t" + libPath)
  val ok = emitOne("Rd.App", appSrc, Path.join(dir, "Rd.App" + ext), target, restored)
  cleanup(dir)
  ok
}

// The codes of the diagnostics a consumer of `libSrc` fails with ("" when
// it compiles): B0001 for a program the checker rejects (its own
// diagnostics go to stderr), a backend's code (T0120, J008) when codegen
// fails.  The library must compile.
func consumerDiagCodes(label: in String, jvm: in Bool, libSrc: in String, appSrc: in String): String {
  val dir = freshTempDir(label + (if jvm { "-jvm" } else { "-dotnet" }))
  val ext = if jvm { ".jar" } else { ".dll" }
  val target = if jvm { Emitter.Jvm } else { Emitter.Dotnet }
  val libPath = Path.join(dir, "Rd.Lib" + ext)
  val noRestored: List[String] = newList()
  if not emitOne("Rd.Lib", libSrc, libPath, target, noRestored) {
    cleanup(dir)
    panic(label + ": the library failed to compile")
  }
  val restored: List[String] = newList()
  restored.add("Rd.Lib\t" + libPath)
  val res = emitOneResult("Rd.App", appSrc, Path.join(dir, "Rd.App" + ext), target, restored)
  cleanup(dir)
  var codes = ""
  for d in res.diagnostics {
    codes = codes + d.code + " "
  }
  codes
}

// The same call through the declaring package: still that package's
// function, so T0042, never the body method's default.
func omitsRequiredArgQualifiedApp(): String {
  "package Rd.App\n\n" + "import Rd.Lib\n\n" + "func main(): Unit {\n" +
    "  println(toString(Rd.Lib.Acc.trim(Acc(n = 9))))\n" +
    "}\n"
}

func omitsRequiredArgApp(): String {
  "package Rd.App\n\n" + "import Rd.Lib\n\n" + "func main(): Unit {\n" + "  println(toString(Acc.trim(Acc(n = 9))))\n" +
    "}\n"
}

test "a record method and a same-named dot-named function keep their own defaults on dotnet (#8097)" {
  assertLines(
    "dotnet",
    runRestored("dotnamed", false, methodAndDotNamedLib(), methodAndDotNamedApp()),
    methodAndDotNamedLines()
  )
  assertTrue(
    not consumerCompiles("dotnamed-required", false, methodAndDotNamedLib(), omitsRequiredArgApp()),
    "the dot-named function's k has no default, so leaving it out does not compile"
  )
  val qualifiedCodes = consumerDiagCodes(
    "dotnamed-required-qualified",
    false,
    methodAndDotNamedLib(),
    omitsRequiredArgQualifiedApp()
  )
  assertTrue(
    Str.contains(qualifiedCodes, "B0001") and not Str.contains(qualifiedCodes, "T0120") and
      not Str.contains(qualifiedCodes, "J008"),
    "through the declaring package too, rejected by the checker rather than codegen (got: " + qualifiedCodes + ")"
  )
}

test "a record method and a same-named dot-named function keep their own defaults on the JVM (#8097)" {
  assertLines(
    "jvm",
    runRestored("dotnamed", true, methodAndDotNamedLib(), methodAndDotNamedApp()),
    methodAndDotNamedLines()
  )
  assertTrue(
    not consumerCompiles("dotnamed-required", true, methodAndDotNamedLib(), omitsRequiredArgApp()),
    "the dot-named function's k has no default, so leaving it out does not compile"
  )
  val qualifiedCodes = consumerDiagCodes(
    "dotnamed-required-qualified",
    true,
    methodAndDotNamedLib(),
    omitsRequiredArgQualifiedApp()
  )
  assertTrue(
    Str.contains(qualifiedCodes, "B0001") and not Str.contains(qualifiedCodes, "T0120") and
      not Str.contains(qualifiedCodes, "J008"),
    "through the declaring package too, rejected by the checker rather than codegen (got: " + qualifiedCodes + ")"
  )
}

// #8099, #8076: a generic impl's method defaults are exported, so a consumer may leave the argument out and takes
// the impl's default.
func genericImplLib(): String {
  "package Rd.Lib\n\n" + "pub interface Sized {\n  func size(self: in Self, scale: in Int = 2): Int\n}\n\n" +
    "pub record Box[T] {\n  v: T\n}\n\n" +
    "impl[T] Sized for Box[T] {\n  func size(self: in Box[T], scale: in Int = 3): Int {\n    scale * 2\n  }\n}\n"
}

func genericImplApp(): String {
  "package Rd.App\n\n" + "import Rd.Lib\n\n" + "func main(): Unit {\n" + "  println(toString(Box(v = 1).size()))\n" +
    "  println(toString(Box(v = 1).size(4)))\n" +
    "}\n"
}

test "a generic impl's default is exported, not the interface's (#8099, #8076)" {
  val e: List[String] = newList()
  e.add("6")
  e.add("8")
  assertLines("dotnet generic impl", runRestored("genimpl", false, genericImplLib(), genericImplApp()), e)
  assertLines("jvm generic impl", runRestored("genimpl", true, genericImplLib(), genericImplApp()), e)
}

// #8098: a restored record method and dot-named function of the same name
// and different arity: each call runs the one the checker resolved.
func arityLib(): String {
  "package Rd.Lib\n\n" + "pub record Od {\n  n: Int\n\n" +
    "  func m(self: in Od, x: in Int): Int {\n    6000 + x\n  }\n}\n\n" +
    "pub func Od.m(o: in Od, x: in Int, y: in Int, z: in Int = 3): Int {\n  7000 + x * 100 + y * 10 + z\n}\n\n" +
    "pub record Oe {\n  n: Int\n\n" +
    "  func m(self: in Oe, x: in Int, y: in Int = 2): Int {\n    8000 + x * 10 + y\n  }\n}\n\n" +
    "pub func Oe.m(o: in Oe, x: in Int): Int {\n  9000 + x\n}\n"
}

func arityApp(): String {
  "package Rd.App\n\n" + "import Rd.Lib\n\n" + "func main(): Unit {\n" + "  val d = Od(n = 0)\n" +
    "  println(toString(d.m(1)))\n" +
    "  println(toString(d.m(1, 2, 5)))\n" +
    "  println(toString(d.m(1, 2)))\n" +
    "  val e = Oe(n = 0)\n" +
    "  println(toString(e.m(1)))\n" +
    "  println(toString(e.m(1, 5)))\n" +
    "}\n"
}

func arityLines(): List[String] {
  val e: List[String] = newList()
  e.add("6001")
  e.add("7125")
  e.add("7123")
  e.add("9001")
  e.add("8015")
  e
}

test "a restored record method and dot-named function of another arity (#8098)" {
  assertLines("dotnet", runRestored("arity", false, arityLib(), arityApp()), arityLines())
  assertLines("jvm", runRestored("arity", true, arityLib(), arityApp()), arityLines())
}

// A public generic function whose body leaves out a defaulted argument of an
// overloaded method, specialised in another package of the same build: the
// specialised body still binds the overload the checker resolved in the
// declaring package.
func overloadInGenericLib(): String {
  "package Rd.Lib\n\n" + "pub record Ov {\n  n: Int\n\n" +
    "  func m(self: in Ov, x: in String): Int {\n    3000\n  }\n\n" +
    "  func m(self: in Ov, x: in Int, y: in Int = 2): Int {\n    4000 + x * 10 + y\n  }\n}\n\n" +
    "pub func viaGeneric[T](o: in Ov, t: in T): Int {\n  o.m(1)\n}\n"
}

func overloadInGenericApp(): String {
  "package Rd.App\n\n" + "import Rd.Lib\n\n" + "func main(): Unit {\n" +
    "  println(toString(viaGeneric(Ov(n = 0), \"s\")))\n" +
    "  println(toString(viaGeneric(Ov(n = 0), 5)))\n" +
    "}\n"
}

func overloadInGenericLines(): List[String] {
  val e: List[String] = newList()
  e.add("4012")
  e.add("4012")
  e
}

// Build `Rd.Lib` and `Rd.App` as one project (one output), run it and return
// its trimmed stdout.
func runBundle(label: in String, jvm: in Bool, libSrc: in String, appSrc: in String): String {
  val dir = freshTempDir(label + (if jvm { "-jvm" } else { "-dotnet" }))
  val ext = if jvm { ".jar" } else { ".dll" }
  val outPath = Path.join(dir, "Rd.App" + ext)
  val pkgs: List[Emitter.ProjectPackage] = newList()
  pkgs.add(mkPkg("Rd.Lib", libSrc))
  pkgs.add(mkPkg("Rd.App", appSrc))
  val req = Emitter.EmitProjectRequest(
    packages = pkgs,
    assemblyName = "Rd.App",
    outputPath = outPath,
    target = if jvm { Emitter.Jvm } else { Emitter.Dotnet },
    restoredDllPaths = newList(),
    activeFeatures = newList(),
    declaredFeatures = newList(),
    packageVersion = "",
    depTemplateSrcs = newList(),
    nugetAssemblyPaths = newList(),
    defines = newList(),
    packageFeatures = Emitter.noPackageFeatures(),
    contractsEnabled = true
  )
  match Emitter.emitProject(req).outputPath {
    case Some(_) -> ()
    case None -> {
      cleanup(dir)
      panic(label + ": the project failed to compile")
    }
  }
  val args: List[String] = newList()
  val captured = if jvm {
    args.add("-jar")
    args.add(outPath)
    Capture.runCaptureWithDiagnostics("java", args, "")
  } else {
    Emitter.copyStdlibDllsBeside(outPath, Emitter.findCompiledStdlibDir())
    writeRuntimeConfig(outPath)
    args.add("exec")
    args.add(outPath)
    Capture.runCaptureWithDiagnostics("dotnet", args, "")
  }
  cleanup(dir)
  assertEqualInt(captured.exitCode, 0, label + ": the program exits 0 (stderr=" + captured.stderr + ")")
  Str.trim(captured.stdout)
}

test "a generic body's omitted default binds the checker's overload when specialised in another package on dotnet" {
  assertLines(
    "dotnet bundle",
    runBundle("generic-overload", false, overloadInGenericLib(), overloadInGenericApp()),
    overloadInGenericLines()
  )
}

test "a generic body's omitted default binds the checker's overload when specialised in another package on the JVM" {
  assertLines(
    "jvm bundle",
    runBundle("generic-overload", true, overloadInGenericLib(), overloadInGenericApp()),
    overloadInGenericLines()
  )
}

// #7658: the JVM memoises a file's extern-type seed by its import list.  The
// weave of `call.elapsed` injects `import Std.Time` into the package that
// declares the aspect, so that package is looked up with two import lists, before
// and after the weave; the extern calls it makes must resolve both times, and a
// sibling package with the original import list must keep resolving its own.
func weaveInjectedImportLib(): String {
  "package Rd.Lib\n\nextern type JMath = \"java.lang.Math\"\n\n" +
    "aspect Timing {\n  matches: name like \"timedAbs\"\n" +
    "  around(args) -> ret {\n    val r = proceed(args)\n    val e = call.elapsed\n    r\n  }\n}\n\n" +
    "pub func timedAbs(x: in Int): Int {\n  JMath.abs(x)\n}\n\n" +
    "pub func plainMax(a: in Int, b: in Int): Int {\n  JMath.max(a, b)\n}\n"
}

func weaveInjectedImportApp(): String {
  "package Rd.App\n\nimport Rd.Lib\n\nextern type JMath2 = \"java.lang.Math\"\n\nfunc main(): Unit {\n" +
    "  println(toString(timedAbs(-7)))\n" +
    "  println(toString(plainMax(3, 9)))\n" +
    "  println(toString(JMath2.min(4, 2)))\n}\n"
}

test "extern calls resolve before and after the weave injects an import on the JVM (#7658)" {
  val e: List[String] = newList()
  e.add("7")
  e.add("9")
  e.add("2")
  assertLines(
    "jvm weave import",
    runBundle("weave-import", true, weaveInjectedImportLib(), weaveInjectedImportApp()),
    e
  )
}

// #7175: a restored `exposed record`, plain and generic, constructs and reads
// its fields on both targets (the metadata half is shared; the JVM resolves
// restored classes by name rather than through MSIL's token registry).
func exposedLib(): String {
  "package Rd.Lib\n\npub exposed record Point {\n  x: Int\n  y: Int\n}\n\npub exposed record Box[T] {\n  value: T\n}\n"
}

func exposedApp(): String {
  "package Rd.App\n\nimport Rd.Lib\n\nfunc main(): Unit {\n" + "  val p = Point(x = 3, y = 4)\n" +
    "  println(toString(p.x))\n  println(toString(p.y))\n" +
    "  val b = Box(value = 7)\n  println(toString(b.value))\n" +
    "  val s = Box(value = \"s\")\n  println(s.value)\n}\n"
}

func exposedLines(): List[String] {
  val e: List[String] = newList()
  e.add("3")
  e.add("4")
  e.add("7")
  e.add("s")
  e
}

test "a restored exposed record, plain and generic, constructs and reads fields on dotnet (#6533)" {
  assertLines("dotnet exposed", runRestored("exposed", false, exposedLib(), exposedApp()), exposedLines())
}

test "a restored exposed record, plain and generic, constructs and reads fields on the JVM (#7175)" {
  assertLines("jvm exposed", runRestored("exposed", true, exposedLib(), exposedApp()), exposedLines())
}

// #7868: a member read on an `Option[M]`-typed parameter or local of another
// package's generic, specialised here, resolves on the JVM (which erases the
// receiver) through the receiver classes recorded where the generic was written.
func monadReceiverLib(): String {
  "package Rd.Lib\n\nimport Std.Core\n\n" +
    "pub func tryRun[E, M](run: in (E) -> Option[M], e: in E): Bool {\n  var reply: Option[M] = None\n  reply = run(e)\n  reply.isSome\n}\n\n" +
    "pub func present[M](o: in Option[M]): Bool {\n  o.isSome\n}\n\n" +
    "pub func failed[V, E](r: in Result[V, E]): Bool {\n  r.isErr\n}\n"
}

func monadReceiverApp(): String {
  "package Rd.App\n\nimport Std.Core\nimport Rd.Lib\n\nfunc main(): Unit {\n" +
    "  println(toString(tryRun({ n: Int -> Some(value = n + 1) }, 1)))\n" +
    "  println(toString(present(Some(value = 1))))\n" +
    "  val none: Option[String] = None\n  println(toString(present(none)))\n" +
    "  val bad: Result[Int, String] = Err(error = \"x\")\n  println(toString(failed(bad)))\n}\n"
}

func monadReceiverLines(): List[String] {
  val e: List[String] = newList()
  e.add("true")
  e.add("true")
  e.add("false")
  e.add("true")
  e
}

test "a member read on an Option or Result receiver in another package's generic resolves on dotnet (#7868)" {
  assertLines(
    "dotnet bundle",
    runBundle("monad-recv", false, monadReceiverLib(), monadReceiverApp()),
    monadReceiverLines()
  )
}

test "a member read on an Option or Result receiver in another package's generic resolves on the JVM (#7868)" {
  assertLines("jvm bundle", runBundle("monad-recv", true, monadReceiverLib(), monadReceiverApp()), monadReceiverLines())
}

test "a restored generic body's omitted default binds the checker's overload on dotnet" {
  assertLines(
    "dotnet restored",
    runRestored("generic-overload", false, overloadInGenericLib(), overloadInGenericApp()),
    overloadInGenericLines()
  )
}

// A call into a restored package evaluates its arguments left to right as
// written, then the omitted parameters' defaults, whatever the parameter
// order (#8158, D171): the consumer's type checker reads the parameters from
// the interface and orders the call before
// any backend lowers it.  The same holds for a restored record's constructor
// and method.
func evalOrderLib(): String {
  "package Rd.Lib\n\n" + "pub func say(s: in String, v: in Int): Int {\n  println(s)\n  v\n}\n\n" +
    "pub func tr(a: in Int, d: in Int = say(\"d\", 4), b: in Int): Int {\n  a * 100 + d * 10 + b\n}\n\n" +
    "pub record Pt {\n  x: Int\n  y: Int\n\n" +
    "  func mix(self: in Pt, a: in Int, b: in Int = say(\"mb\", 5)): Int {\n    self.x + a * 10 + b\n  }\n}\n"
}

func evalOrderApp(): String {
  "package Rd.App\n\n" + "import Rd.Lib\n\n" + "func main(): Unit {\n" +
    "  println(toString(tr(b = say(\"b\", 2), a = say(\"a\", 1))))\n" +
    "  val p = Pt(y = say(\"y\", 2), x = say(\"x\", 1))\n" +
    "  println(toString(p.x * 10 + p.y))\n" +
    "  println(toString(p.mix(a = say(\"ma\", 3))))\n" +
    "}\n"
}

func evalOrderLines(): List[String] {
  val e: List[String] = newList()
  e.add("b")
  e.add("a")
  e.add("d")
  e.add("142")
  e.add("y")
  e.add("x")
  e.add("12")
  e.add("ma")
  e.add("mb")
  e.add("36")
  e
}

test "a restored callee's arguments run in source order, its defaults after them, on dotnet (#8158)" {
  assertLines("dotnet", runRestored("eval-order", false, evalOrderLib(), evalOrderApp()), evalOrderLines())
}

test "a restored callee's arguments run in source order, its defaults after them, on the JVM (#8158)" {
  assertLines("jvm", runRestored("eval-order", true, evalOrderLib(), evalOrderApp()), evalOrderLines())
}

// An interface that marks a parameter defaulted but carries no default for it (one an earlier compiler wrote, or a
// damaged one): a call that omits the argument is I0017 at compile time, never a program that panics when it runs.
// The producer's own interface is rewritten to drop the default.
func withoutDefaults(bytes: in slice[Byte]): slice[Byte] {
  val interner = newDefPathInterner()
  val iface = match decodeIface(bytes, interner) { case Ok(i) -> i; case Err(e) -> panic("decode: " + e) }
  val decls: List[IfDecl] = newList()
  for d in iface.decls {
    match d.detail {
      case IfDFunc(typeParams, params, ret, isAsync, isAxiom, isPure, isGenerator) -> {
        val bare: List[IfParam] = newList()
        for p in params {
          bare.add(p.copy(dflt = None, dfltEntries = newList()))
        }
        decls.add(d.copy(detail = IfDFunc(typeParams, bare, ret, isAsync, isAxiom, isPure, isGenerator)))
      }
      case _ -> decls.add(d)
    }
  }
  match encodeIface(iface.copy(decls = decls), interner) {
    case Ok(b) -> b
    case Err(e) -> panic("encode: " + e)
  }
}

func stripJarDefaults(jar: in String): Unit {
  val bytes = match File.readBytes(jar) { case Ok(b) -> b; case Err(_) -> panic("cannot read " + jar) }
  val limits = Zip.ZipLimits(
    maxEntries = 65535,
    maxEntrySize = 536870912i64,
    maxTotalSize = 4294967296i64,
    maxRatio = 1000i64
  )
  val entries = match Zip.readZipDirectory(bytes, limits) { case Ok(es) -> es; case Err(_) -> panic("not a ZIP") }
  val files: List[Zip.ZipFile] = newList()
  var rewritten = 0
  for e in entries {
    val data = match Zip.readZipEntry(bytes, e) { case Ok(b) -> b; case Err(_) -> panic("cannot read " + e.name) }
    if Str.endsWith(e.name, ".lyri") {
      files.add(Zip.ZipFile(name = e.name, data = withoutDefaults(data)))
      rewritten = rewritten + 1
    } else {
      files.add(Zip.ZipFile(name = e.name, data = data))
    }
  }
  assertEqualInt(rewritten, 1, "one interface rewritten")
  match File.writeBytes(jar, Zip.writeZip(files)) {
    case Ok(_) -> ()
    case Err(_) -> panic("cannot write " + jar)
  }
}

test "an omitted default the restored interface does not carry is I0017 at compile time" {
  val dir = freshTempDir("uncarried-jvm")
  defer {
    cleanup(dir)
  }
  val lib = "package Rd.Lib\n\npub func f(x: in Int = 5): Int {\n  x\n}\n"
  val libPath = Path.join(dir, "Rd.Lib.jar")
  val noRestored: List[String] = newList()
  assertTrue(emitOne("Rd.Lib", lib, libPath, Emitter.Jvm, noRestored), "the library compiles")
  stripJarDefaults(libPath)
  val restored: List[String] = newList()
  restored.add("Rd.Lib\t" + libPath)
  val head = "package Rd.App\n\nimport Rd.Lib\n\n"
  val located: List[DiagUtil.LocatedDiagnostic] = newList()
  val app = head + "func main(): Unit {\n  println(toString(f()))\n}\n"
  val omitted = Emitter.emitProjectCollecting(
    projectRequest("Rd.App", app, Path.join(dir, "omit.jar"), Emitter.Jvm, restored),
    located
  )
  var codes = ""
  for d in located {
    codes = codes + d.diagnostic.code + " "
  }
  assertTrue(omitted.outputPath.isNone, "the omitting consumer does not build: " + codes)
  assertTrue(Str.contains(codes, "I0017"), "I0017: " + codes)
  val passed = head + "func main(): Unit {\n  println(toString(f(7)))\n}\n"
  assertTrue(emitOne("Rd.App", passed, Path.join(dir, "pass.jar"), Emitter.Jvm, restored), "passing it builds")
}

// #8076: defaults whose type names a type parameter, and the defaults of a generic `impl`'s methods.
func typedDefaultLib(): String {
  "package Rd.Lib\n\nimport Std.Core\nimport Std.Collections\n\n" +
    "pub func count[T](a: in T, b: in List[T] = []): Int {\n  b.count\n}\n\n" +
    "pub func pick[T](a: in T, b: in Option[T] = None): T {\n  match b {\n    case Some(v) -> v\n    case None -> a\n  }\n}\n\n" +
    "pub interface Scaled {\n  func scaled(self: in Self, k: in Int = 2): Int\n}\n\n" +
    "pub record Box[T] {\n  item: T\n  size: Int\n}\n\n" +
    "impl[T] Scaled for Box[T] {\n  func scaled(self: in Box[T], k: in Int = 3): Int {\n    self.size * k\n  }\n}\n"
}

func typedDefaultApp(): String {
  "package Rd.App\n\nimport Std.Core\nimport Rd.Lib\n\nfunc main(): Unit {\n" + "  println(toString(count(4)))\n" +
    "  println(toString(pick(4)))\n  println(toString(pick(4, Some(5))))\n" +
    "  val b = Box(item = \"x\", size = 7)\n  println(toString(b.scaled()))\n}\n"
}

func typedDefaultLines(): List[String] {
  val e: List[String] = newList()
  e.add("0")
  e.add("4")
  e.add("5")
  e.add("21")
  e
}

test "a restored type-parameter and generic-impl default is filled on dotnet (#8076)" {
  assertLines("dotnet typed", runRestored("typed", false, typedDefaultLib(), typedDefaultApp()), typedDefaultLines())
}

test "a restored type-parameter and generic-impl default is filled on the JVM (#8076)" {
  assertLines("jvm typed", runRestored("typed", true, typedDefaultLib(), typedDefaultApp()), typedDefaultLines())
}

// A method default that mentions its generic record's own parameter.
func genericRecordDefaultLib(): String {
  "package Rd.Lib\n\nimport Std.Core\n\n" +
    "pub record Box[T] {\n  item: T\n\n  func orElse(self: in Box[T], o: in Option[T] = None): T {\n" +
    "    match o {\n      case Some(x) -> x\n      case None -> self.item\n    }\n  }\n}\n"
}

func genericRecordDefaultApp(): String {
  "package Rd.App\n\nimport Std.Core\nimport Rd.Lib\n\nfunc main(): Unit {\n" +
    "  println(toString(Box(item = 3).orElse()))\n  println(toString(Box(item = 3).orElse(Some(8))))\n}\n"
}

test "a restored default over a generic record's parameter is filled on both targets (#8076)" {
  val e: List[String] = newList()
  e.add("3")
  e.add("8")
  assertLines(
    "dotnet record default",
    runRestored("genrec", false, genericRecordDefaultLib(), genericRecordDefaultApp()),
    e
  )
  assertLines(
    "jvm record default",
    runRestored("genrec", true, genericRecordDefaultLib(), genericRecordDefaultApp()),
    e
  )
}

// A `Self`-typed default of a record method (#8076).
func selfDefaultLib(): String {
  "package Rd.Lib\n\nimport Std.Core\n\n" +
    "pub record Num {\n  n: Int\n\n  func plus(self: in Num, o: in Option[Self] = None): Int {\n" +
    "    match o {\n      case Some(x) -> self.n + x.n\n      case None -> self.n + 100\n    }\n  }\n}\n"
}

func selfDefaultApp(): String {
  "package Rd.App\n\nimport Std.Core\nimport Rd.Lib\n\nfunc main(): Unit {\n" +
    "  val a = Num(n = 2)\n  println(toString(a.plus()))\n  println(toString(a.plus(Some(Num(n = 5)))))\n}\n"
}

test "a restored Self-typed default of a record method is filled on both targets (#8076)" {
  val e: List[String] = newList()
  e.add("102")
  e.add("7")
  assertLines("dotnet self default", runRestored("selfdflt", false, selfDefaultLib(), selfDefaultApp()), e)
  assertLines("jvm self default", runRestored("selfdflt", true, selfDefaultLib(), selfDefaultApp()), e)
}
