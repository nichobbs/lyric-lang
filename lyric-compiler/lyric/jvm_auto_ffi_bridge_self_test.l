//! jvm_auto_ffi_bridge_self_test.l — regression tests for two JVM auto-FFI
//! robustness gaps from `docs/44-jvm-production-readiness-plan.md` (m-7,
//! M-15) that require driving the in-process `Jvm.Bridge` / `Jvm.AutoFfi`
//! pipeline directly rather than compiling ordinary user code (the pattern
//! `auto_ffi_jvm_self_test.l` uses):
//!
//!   * m-7 (#2214): `Jvm.AutoFfi.splitPathListOn` must split `LYRIC_FFI_JARS`
//!     on the platform-correct separator ONLY (`;` on Windows, `:`
//!     elsewhere), never both — splitting on both misparses a Windows
//!     absolute path's drive-letter colon (`C:\foo.jar`).  `splitPathListOn`
//!     takes the "is this host Windows" flag as an explicit parameter (the
//!     same testability pattern `AppHost.launcherName` /
//!     `AppHost.preferHostRid` use for their RID parameter) so the Windows
//!     behaviour is asserted deterministically regardless of the actual CI
//!     host running this suite.
//!   * M-15 part 1 (#2215): `T.new()` on an `extern type` naming an abstract
//!     JDK class must abort compilation with an `error[J005]` diagnostic
//!     instead of producing bytecode that throws `InstantiationError` at
//!     runtime.  Compiling is itself the observable behaviour under test, so
//!     this drives `Jvm.Bridge.compileToJarBundled` in-process and asserts on
//!     the `Bug` raised, rather than asserting on a compiled program's
//!     runtime output.
//!
//! Placed in `lyric-compiler/lyric/` (not `lyric-compiler/jvm/`) so it can
//! import `Jvm.AutoFfi` / `Jvm.Bridge` without overflowing the F# bootstrap
//! emitter's transitive-closure limit, mirroring
//! `msil_project_bridge_self_test.l`.  `lyric test` resolves these
//! compiler-package imports from pre-compiled stage-1 bundle DLLs, so no
//! `LYRIC_LOAD_COMPILER=1` recompile is needed.  Run on the default
//! (`dotnet`) target — the pipeline under test runs in-process regardless of
//! which target the OUTER test binary itself is compiled for; M-15 part 2
//! (`findBestInstanceMethod` walking to `java/lang/Object`) is covered
//! end-to-end on the real JVM target by `auto_ffi_jvm_self_test.l` instead,
//! since it needs an actual JVM run to prove the resolved call executes
//! correctly.
//!
//! Run in CI by the "JVM auto-FFI bridge self-test" step of
//! `compiler-self-tests-jvm-b`.  Most tests in this file are hermetic and need
//! nothing beyond `java`, but the #6565 acceptance-criterion test
//! (`Cli.buildProject` against the real `lyric-grpc/interop/lyric.toml`) needs a
//! restored Maven classpath for grpc-java (`lyric restore --manifest
//! lyric-grpc/interop/lyric.toml`, `LYRIC_MAVEN_RESOLVER` set, network access to Maven
//! Central); the CI step restores it first, and a local run has to do the same.
//!
//! Run via:
//!   lyric test lyric-compiler/lyric/jvm_auto_ffi_bridge_self_test.l
@test_module
package Lyric.JvmAutoFfiBridgeSelfTest

import Std.Core
import Std.Collections
import Std.String as Str
import Std.File as File
import Std.Path as Path
import Std.ProcessCapture as Capture
import Std.Testing
import Std.Uuid
import Std.Environment as Environment
import Jvm.AutoFfi
import Jvm.ClassReader
import Jvm.Bridge
import Lyric.Cli as Cli
import Lyric.Emitter as Emitter
import Std.Errors.{IOError}

// ─── m-7 / #2214: splitPathListOn separator handling ─────────────────────────
test "splitPathListOn splits on ':' only when the host is not Windows" {
  val parts = splitPathListOn("/opt/libs/a.jar:/opt/libs/b.jar", false)
  assertEqualInt(parts.count, 2, "two paths split on ':'")
  assertEqual(parts[0], "/opt/libs/a.jar", "first path")
  assertEqual(parts[1], "/opt/libs/b.jar", "second path")
}

test "splitPathListOn preserves Windows drive-letter colons and splits on ';' (#2214)" {
  val parts = splitPathListOn("C:\\libs\\a.jar;C:\\libs\\b.jar", true)
  assertEqualInt(parts.count, 2, "two paths split on ';', drive-letter colons untouched")
  assertEqual(parts[0], "C:\\libs\\a.jar", "first path keeps its drive-letter colon intact")
  assertEqual(parts[1], "C:\\libs\\b.jar", "second path keeps its drive-letter colon intact")
}

test "splitPathListOn on Windows does not split a single drive-letter path into bogus fragments (#2214)" {
  val parts = splitPathListOn("C:\\libs\\a.jar", true)
  assertEqualInt(parts.count, 1, "single path survives unsplit — the pre-fix bug split this into 2")
  assertEqual(parts[0], "C:\\libs\\a.jar", "unsplit, drive-letter colon intact")
}

test "splitPathListOn treats ';' as ordinary text when the host is not Windows" {
  // Guards the "single separator only" property in the other direction: a
  // stray ';' in a non-Windows path list must not be treated as a delimiter.
  val parts = splitPathListOn("/opt/libs/a;b.jar:/opt/libs/c.jar", false)
  assertEqualInt(parts.count, 2, "only ':' delimits on a non-Windows host")
  assertEqual(parts[0], "/opt/libs/a;b.jar", "';' inside the first path is not a separator")
  assertEqual(parts[1], "/opt/libs/c.jar", "second path")
}

// ─── M-15 part 1 / #2215: T.new() on an abstract JDK class ──────────────────
func tempBase(): String {
  Environment.getVarOrDefault("TMPDIR", Environment.getVarOrDefault("TEMP", Environment.getVarOrDefault("TMP", "/tmp")))
}

func freshTempDir(label: in String): String {
  val root = Path.join(tempBase(), "lyric-jvm-autoffi-bridge-" + label + "-" + uuidToString(newUuid()))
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

test "T.new() on an abstract JDK class aborts compilation under error[J005], not a runtime InstantiationError (#2215)" {
  val dir = freshTempDir("abstract-ctor")
  val outPath = Path.join(dir, "AbstractCtor.jar")
  val source = "package AbstractCtor.App\n" + "\n" + "extern type JReader = \"java.io.Reader\"\n" + "\n" +
    "func main(): Unit {\n" +
    "  val r = JReader.new()\n" +
    "  println(0)\n" +
    "}\n"
  val noStdlib: List[String] = newList()
  var panicked = false
  var caughtMessage = ""
  try {
    compileToJarBundled(source, outPath, "AbstractCtor", noStdlib, "")
  } catch Bug as b {
    panicked = true
    caughtMessage = b.message
  }
  cleanup(dir)
  assertTrue(
    panicked,
    "constructing java.io.Reader (abstract) must abort compilation rather than compiling successfully"
  )
  assertTrue(
    Str.contains(caughtMessage, "error[J005]"),
    "diagnostic carries the J005 code (got: " + caughtMessage + ")"
  )
  assertTrue(
    Str.contains(caughtMessage, "abstract"),
    "diagnostic names the abstract-class problem (got: " + caughtMessage + ")"
  )
}

test "T.new() on a concrete JDK class still compiles fine (no false-positive J005)" {
  val dir = freshTempDir("concrete-ctor")
  val outPath = Path.join(dir, "ConcreteCtor.jar")
  val source = "package ConcreteCtor.App\n" + "\n" + "extern type JStringBuilder = \"java.lang.StringBuilder\"\n" + "\n" +
    "func main(): Unit {\n" +
    "  val sb = JStringBuilder.new()\n" +
    "  println(0)\n" +
    "}\n"
  val noStdlib: List[String] = newList()
  var panicked = false
  var caughtMessage = ""
  val ok = try {
    compileToJarBundled(source, outPath, "ConcreteCtor", noStdlib, "")
  } catch Bug as b {
    panicked = true
    caughtMessage = b.message
    false
  }
  cleanup(dir)
  assertTrue(not panicked, "StringBuilder (concrete) must not raise J005 (message: " + caughtMessage + ")")
  assertTrue(ok, "StringBuilder (concrete) construction compiles successfully")
}

// ─── #6565: java.lang.Object-inherited method fallback when the receiver's
// class metadata cannot be loaded (Maven-sourced extern type, no JAR on the
// auto-FFI classpath, the shape a Maven-sourced extern type such as grpc-java's
// `io.grpc.Metadata` has when no `lyric-resolver.jar`-resolved JAR is
// available at compile time) ────
//
// When `Jvm.Codegen.lowerMethodCall` cannot load ANY metadata for the
// receiver's class (a made-up FQN below plays the role of an
// unresolved-Maven-JAR class — the auto-FFI resolver behaves identically
// either way: `loadClass` returns `None`), it used to fall back to
// `()Object` for EVERY method, including `toString()`/`hashCode()`/
// `equals(Object)` — the three methods every reference type inherits from
// `java.lang.Object` with a signature the JVM spec fixes regardless of the
// receiver's real (unresolvable) class.  A chained Lyric stdlib `String`
// extension call (`.toLower()`) off that untyped `.toString()` result then
// failed auto-FFI resolution against `java.lang.Object` instead of
// `String`.  The receiver value here is only ever a function PARAMETER
// (never constructed) — `T.new()` on an unresolvable-metadata class hits
// the UNRELATED "class not found" hard-panic path this same file's
// abstract-ctor tests exercise above, so exercising the instance-call
// fallback needs a value whose static type is the extern type without a
// construction call ever executing.
test "toString()/hashCode()/equals() on an extern type with no resolvable class metadata still compile with their real signature, not ()Object (#6565)" {
  val dir = freshTempDir("no-metadata-object-methods")
  val outPath = Path.join(dir, "NoMetadataObjectMethods.jar")
  val source = "package NoMetadataObjectMethods.App\n" + "\n" +
    "extern type JUnresolvable = \"com.example.nonexistent.NotARealJdkOrMavenClass\"\n" +
    "\n" +
    "func describe(x: in JUnresolvable): String {\n" +
    "  x.toString().toLower()\n" +
    "}\n" +
    "\n" +
    "func codeOf(x: in JUnresolvable): Int {\n" +
    "  x.hashCode()\n" +
    "}\n" +
    "\n" +
    "func sameAs(x: in JUnresolvable, y: in JUnresolvable): Bool {\n" +
    "  x.equals(y)\n" +
    "}\n" +
    "\n" +
    "func main(): Unit {\n" +
    "  println(0)\n" +
    "}\n"
  val noStdlib: List[String] = newList()
  var panicked = false
  var caughtMessage = ""
  val ok = try {
    compileToJarBundled(source, outPath, "NoMetadataObjectMethods", noStdlib, "")
  } catch Bug as b {
    panicked = true
    caughtMessage = b.message
    false
  }
  cleanup(dir)
  assertTrue(
    not panicked,
    "toString()/hashCode()/equals() on a metadata-unresolvable extern type must not panic (message: " + caughtMessage +
      ")"
  )
  assertTrue(ok, "toString().toLower() / hashCode() / equals() all compile against a metadata-unresolvable receiver")
}

test "a genuinely unknown method on a metadata-unresolvable extern type still degrades to Object, not a pinned type (control for #6565)" {
  // Guards against the #6565 fix silently widening into "every method on an
  // unresolvable receiver gets a precise type" — only the three real
  // `java.lang.Object` methods (`toString`/`hashCode`/`equals`) are pinned.
  // Any OTHER first-hop method name still falls back to the untyped `Object`
  // guess exactly as before the fix; chaining a call that Object itself does
  // not declare onto that untyped result must still surface the existing
  // "no matching instance or inherited method" diagnostic — proving the
  // fallback for a non-pinned method name was NOT widened.
  val dir = freshTempDir("no-metadata-unknown-method")
  val outPath = Path.join(dir, "NoMetadataUnknownMethod.jar")
  val source = "package NoMetadataUnknownMethod.App\n" + "\n" +
    "extern type JUnresolvable = \"com.example.nonexistent.NotARealJdkOrMavenClass\"\n" +
    "\n" +
    "func totallyMadeUp(x: in JUnresolvable): String {\n" +
    "  x.thisMethodDoesNotExistAnywhere().toLower()\n" +
    "}\n" +
    "\n" +
    "func main(): Unit {\n" +
    "  println(0)\n" +
    "}\n"
  val noStdlib: List[String] = newList()
  var panicked = false
  var caughtMessage = ""
  try {
    compileToJarBundled(source, outPath, "NoMetadataUnknownMethod", noStdlib, "")
  } catch Bug as b {
    panicked = true
    caughtMessage = b.message
  }
  cleanup(dir)
  assertTrue(
    panicked,
    "a non-pinned method's Object-typed fallback result must still fail a chained .toLower() call, not silently type as String"
  )
  assertTrue(
    Str.contains(caughtMessage, "no matching instance or inherited method"),
    "diagnostic still names the unresolved-method problem (got: " + caughtMessage + ")"
  )
}

// ─── #6718 (review finding on PR #6717): equals(Object) fallback with a
// PRIMITIVE argument must box it before the pinned invokevirtual ───────────
//
// The #6565 fix above pins `equals(Object): boolean`'s descriptor whenever
// `memberName == "equals" and args.count == 1`, regardless of the argument's
// own lowered type. `lowerCallArg` (called before this fallback runs) leaves
// a raw JVM primitive on the stack for a primitive-typed argument — an Int
// literal like `5` lowers straight to `LIconst` + `JInt`, never auto-boxed —
// so pinning the descriptor to `(Ljava/lang/Object;)Z` without boxing that
// primitive produces a stack-type/descriptor mismatch: the constant pool
// says the parameter is a reference, but the value on the stack is a raw
// `int`. The JVM bytecode verifier rejects this at CLASS-LOAD time
// (`VerifyError`), not compile time — a `lyric build` for such code would
// have appeared to succeed and only failed later when something actually
// ran the emitted class.
//
// This must be caught by actually LOADING the compiled class under a real
// JVM, not merely by asserting `compileToJarBundled` returns true (a
// VerifyError is a class-loading-time failure, invisible to the compiler
// itself, which is exactly why the #6565 tests above — compile-only —
// missed this regression, per the review finding). That rules out the
// tests-above's `com.example.nonexistent.*` FQN for THIS test specifically:
// a class that genuinely does not exist anywhere can never be loaded by a
// real JVM at all (confirmed empirically — `java` fails with
// `NoClassDefFoundError` merely resolving the receiver's own type while
// preparing the class, before bytecode verification is even reached), so a
// class whose receiver type is unresolvable everywhere can never prove
// anything about verifier-level correctness. This test instead needs a
// receiver class that is unresolvable to the COMPILER (so the fix's
// fallback path is actually exercised) but genuinely loadable by the JVM at
// RUN time (so class-load can proceed far enough to hit real bytecode
// verification). `javac` (the same JDK providing `java`, already required
// by every other JVM self-test in this suite) compiles a trivial stub class
// into a side directory that is deliberately NOT passed to the Lyric
// compiler (so `Jvm.AutoFfi.loadClass` still returns `None` for it and the
// #6718 fallback fires) but IS added to `java`'s own `-cp` at run time —
// fully self-contained, no network access or ambient sibling-test restore
// state required. `checkEqualsInt`/`checkEqualsBool` are never CALLED from
// `main` (there is still no way to construct an instance of the stub class
// from Lyric — the compiler never learned its shape), but that is not
// needed: loading `EqualsPrimitiveArg.App` to run `main` requires the JVM
// to resolve and verify the WHOLE class file in one pass (empirically
// confirmed above — the receiver type in an unresolvable method's
// descriptor already breaks loading of the whole class, not just that one
// method), so if `checkEqualsInt`'s bytecode were verifier-invalid, `java`
// would fail with `VerifyError` loading `EqualsPrimitiveArg.App` before
// `main`'s own `println` ever ran, regardless of whether `checkEqualsInt`
// itself is invoked.
test "equals(Object) fallback boxes a primitive argument before the pinned invokevirtual — no VerifyError at class-load (#6718)" {
  val dir = freshTempDir("equals-primitive-arg")

  // Stub class: compiled by `javac`, deliberately never shown to the Lyric
  // compiler (so its metadata stays unresolvable to `Jvm.AutoFfi`), but real
  // enough for `java` to load at run time.
  val stubSrcDir = Path.join(dir, "stubsrc/com/example/nonexistent")
  match File.createDir(stubSrcDir) {
    case Ok(_) -> ()
    case Err(e) -> panic("cannot create stub source dir: " + IOError.message(e))
  }
  val stubSrcPath = Path.join(stubSrcDir, "NotARealJdkOrMavenClass.java")
  val stubSrc = "package com.example.nonexistent;\n" + "public class NotARealJdkOrMavenClass {}\n"
  match File.writeText(stubSrcPath, stubSrc) {
    case Ok(_) -> ()
    case Err(e) -> panic("cannot write stub source: " + IOError.message(e))
  }
  val stubClassesDir = Path.join(dir, "stubclasses")
  match File.createDir(stubClassesDir) {
    case Ok(_) -> ()
    case Err(e) -> panic("cannot create stub classes dir: " + IOError.message(e))
  }
  val javacArgs: List[String] = newList()
  javacArgs.add("-d")
  javacArgs.add(stubClassesDir)
  javacArgs.add(stubSrcPath)
  val javacResult = Capture.runCaptureWithDiagnostics("javac", javacArgs, "")
  assertEqualInt(
    javacResult.exitCode,
    0,
    "javac must compile the stub receiver class (stderr=" + javacResult.stderr + ")"
  )

  val outPath = Path.join(dir, "EqualsPrimitiveArg.jar")
  val source = "package EqualsPrimitiveArg.App\n" + "\n" +
    "extern type JUnresolvable = \"com.example.nonexistent.NotARealJdkOrMavenClass\"\n" +
    "\n" +
    "func checkEqualsInt(x: in JUnresolvable): Bool {\n" +
    "  x.equals(5)\n" +
    "}\n" +
    "\n" +
    "func checkEqualsBool(x: in JUnresolvable): Bool {\n" +
    "  x.equals(true)\n" +
    "}\n" +
    "\n" +
    "func main(): Unit {\n" +
    "  println(\"loaded-ok\")\n" +
    "}\n"
  val noStdlib: List[String] = newList()
  var panicked = false
  var caughtMessage = ""
  val ok = try {
    compileToJarBundled(source, outPath, "EqualsPrimitiveArg", noStdlib, "")
  } catch Bug as b {
    panicked = true
    caughtMessage = b.message
    false
  }
  assertTrue(
    not panicked,
    "equals(Object) with a primitive argument must not panic at compile time (message: " + caughtMessage + ")"
  )
  assertTrue(ok, "equals(Object) with a primitive argument compiles")

  val classpathSep = if Str.startsWith(Environment.runtimeIdentifier(), "win") { ";" } else { ":" }
  val runArgs: List[String] = newList()
  runArgs.add("-cp")
  runArgs.add(outPath + classpathSep + stubClassesDir)
  runArgs.add("EqualsPrimitiveArg.App")
  val result = Capture.runCaptureWithDiagnostics("java", runArgs, "")
  cleanup(dir)
  assertEqualInt(
    result.exitCode,
    0,
    "the compiled class must LOAD (verify) and RUN cleanly under a real JVM, not throw VerifyError " + "(stderr=" +
      result.stderr +
      ")"
  )
  assertTrue(
    Str.contains(result.stdout, "loaded-ok"),
    "main actually ran to completion (stdout=" + result.stdout + ", stderr=" + result.stderr + ")"
  )
  assertTrue(
    not Str.contains(result.stderr, "VerifyError"),
    "no VerifyError anywhere in stderr (stderr=" + result.stderr + ")"
  )
}

// ─── #6768: parseDescriptorParams must consume every leading '[' ────────────
//
// JVMS §4.3.2's FieldType grammar allows unbounded array-dimension nesting
// (`[[I` is `int[][]`, `[[[Ljava/lang/String;` is `String[][][]`). Before the
// fix, the array branch of `parseDescriptorParams` consumed only ONE leading
// `[` before dispatching on the element-type character, so `([[I)V` split
// into TWO bogus params (`["[[", "I"]`) instead of one (`["[[I"]`),
// corrupting the arity of every parameter that follows a multi-dimensional
// array in the descriptor. Tested directly (no JVM run needed) since
// `parseDescriptorParams` is a pure function of the descriptor string.
test "parseDescriptorParams consumes every leading '[' of a multi-dimensional array descriptor (#6768)" {
  val oneDim = parseDescriptorParams("([I)V")
  assertEqualInt(oneDim.count, 1, "single-dim int[] param: arity 1")
  assertEqual(oneDim[0], "[I", "single-dim int[] descriptor preserved")

  val twoDim = parseDescriptorParams("([[I)V")
  assertEqualInt(twoDim.count, 1, "two-dim int[][] param: arity 1, not 2")
  assertEqual(twoDim[0], "[[I", "two-dim int[][] descriptor captured whole, not split at the second '['")

  val threeDimRef = parseDescriptorParams("([[[Ljava/lang/String;)V")
  assertEqualInt(threeDimRef.count, 1, "three-dim String[][][] param: arity 1")
  assertEqual(threeDimRef[0], "[[[Ljava/lang/String;", "three-dim reference-array descriptor captured whole")

  // A multi-dim array followed by another parameter: the bug corrupted
  // parsing of every parameter AFTER the array too, not just the array itself.
  val withTrailingParam = parseDescriptorParams("([[II)V")
  assertEqualInt(withTrailingParam.count, 2, "int[][] followed by int: arity 2, not 3")
  assertEqual(withTrailingParam[0], "[[I", "first param: two-dim int[][]")
  assertEqual(withTrailingParam[1], "I", "second param: plain int, not corrupted by the array's split")

  val mixed = parseDescriptorParams("(I[[[DLjava/lang/Object;)V")
  assertEqualInt(mixed.count, 3, "int, double[][][], Object: arity 3")
  assertEqual(mixed[0], "I", "first param: int")
  assertEqual(mixed[1], "[[[D", "second param: three-dim double[][][]")
  assertEqual(mixed[2], "Ljava/lang/Object;", "third param: Object reference, unaffected by the preceding array")
}

// ─── #6765: findBestInstanceMethod must never select a STATIC method ────────
//
// A JDK class may legally declare an instance method and a static method of
// the same name with DIFFERENT (but scoring-compatible) parameter types —
// `scoreMethod` never filtered static methods out of an instance lookup
// (`wantStatic = false`), so a same-named static overload that happens to
// score higher than the genuine instance overload could win. The caller then
// unconditionally emits `invokevirtual` against the (static) method's
// descriptor — invalid bytecode that fails class-load verification
// (`IncompatibleClassChangeError`) at first execution rather than at compile
// time.
//
// Fixture: `StaticInstanceCollision.compute` is declared TWICE —
// `static int compute(int)` and instance `long compute(long)` — this is
// legal Java (different parameter types, so no duplicate-signature error).
// `recv.compute(5)` (an `Int` argument) scores the static overload at 10
// (exact `int` match) against the instance overload's 7 (`int -> long`
// widening); before the fix the static candidate won regardless of the
// instance-call context. After the fix the static candidate is rejected
// outright at the instance-call site, so the genuine instance overload
// is selected, compiled, and actually runs.
func buildStaticInstanceCollisionFixtureJar(dir: in String): String {
  val srcDir = Path.join(dir, "fixturesrc/com/example/autoffi6765")
  match File.createDir(srcDir) {
    case Ok(_) -> ()
    case Err(e) -> panic("cannot create fixture source dir: " + IOError.message(e))
  }
  val srcPath = Path.join(srcDir, "StaticInstanceCollision.java")
  val src = "package com.example.autoffi6765;\n" + "\n" + "public class StaticInstanceCollision {\n" +
    "  public static int compute(int x) { return x + 1000; }\n" +
    "  public long compute(long x) { return x + 1L; }\n" +
    "}\n"
  match File.writeText(srcPath, src) {
    case Ok(_) -> ()
    case Err(e) -> panic("cannot write fixture source: " + IOError.message(e))
  }
  val classesDir = Path.join(dir, "fixtureclasses")
  match File.createDir(classesDir) {
    case Ok(_) -> ()
    case Err(e) -> panic("cannot create fixture classes dir: " + IOError.message(e))
  }
  val javacArgs: List[String] = newList()
  javacArgs.add("-d")
  javacArgs.add(classesDir)
  javacArgs.add(srcPath)
  val javacResult = Capture.runCaptureWithDiagnostics("javac", javacArgs, "")
  assertEqualInt(
    javacResult.exitCode,
    0,
    "javac must compile the static/instance collision fixture (stderr=" + javacResult.stderr + ")"
  )
  val jarPath = Path.join(dir, "static-instance-collision.jar")
  val jarArgs: List[String] = newList()
  jarArgs.add("cf")
  jarArgs.add(jarPath)
  jarArgs.add("-C")
  jarArgs.add(classesDir)
  jarArgs.add(".")
  val jarResult = Capture.runCaptureWithDiagnostics("jar", jarArgs, "")
  assertEqualInt(jarResult.exitCode, 0, "jar must package the fixture classes (stderr=" + jarResult.stderr + ")")
  jarPath
}

test "findBestInstanceMethod never selects a same-named STATIC method over a genuine instance overload (#6765)" {
  val dir = freshTempDir("static-instance-collision")
  val fixtureJar = buildStaticInstanceCollisionFixtureJar(dir)

  val prevFfiJars = Environment.getVarOrDefault("LYRIC_FFI_JARS", "")
  Environment.setVar("LYRIC_FFI_JARS", fixtureJar)

  val outPath = Path.join(dir, "StaticInstanceCollision.jar")
  val source = "package StaticInstanceCollision.App\n" + "\n" +
    "extern type JCollision = \"com.example.autoffi6765.StaticInstanceCollision\"\n" +
    "\n" +
    "func callCompute(recv: in JCollision, x: in Int): Long {\n" +
    "  recv.compute(x)\n" +
    "}\n" +
    "\n" +
    "func main(): Unit {\n" +
    "  val obj = JCollision.new()\n" +
    "  println(callCompute(obj, 5))\n" +
    "}\n"
  val noStdlib: List[String] = newList()
  var panicked = false
  var caughtMessage = ""
  val ok = try {
    compileToJarBundled(source, outPath, "StaticInstanceCollision", noStdlib, "")
  } catch Bug as b {
    panicked = true
    caughtMessage = b.message
    false
  }
  Environment.setVar("LYRIC_FFI_JARS", prevFfiJars)
  assertTrue(
    not panicked,
    "recv.compute(5) must resolve to the genuine instance overload, not panic (message: " + caughtMessage + ")"
  )
  assertTrue(ok, "instance-call resolution against a same-named static overload compiles successfully")

  val classpathSep = if Str.startsWith(Environment.runtimeIdentifier(), "win") { ";" } else { ":" }
  val runArgs: List[String] = newList()
  runArgs.add("-cp")
  runArgs.add(outPath + classpathSep + fixtureJar)
  runArgs.add("StaticInstanceCollision.App")
  val result = Capture.runCaptureWithDiagnostics("java", runArgs, "")
  cleanup(dir)
  assertEqualInt(
    result.exitCode,
    0,
    "the instance method must run without IncompatibleClassChangeError (stderr=" + result.stderr + ")"
  )
  assertEqual(
    Str.trim(result.stdout),
    "6",
    "recv.compute(5) must run the INSTANCE overload (5 + 1 = 6), not the static one (5 + 1000 = 1005) " + "(stdout=" +
      result.stdout +
      ")"
  )
  assertTrue(
    not Str.contains(result.stderr, "IncompatibleClassChangeError"),
    "no IncompatibleClassChangeError anywhere in stderr (stderr=" + result.stderr + ")"
  )
}

// ─── #6565 end-to-end: the reported acceptance criterion ────────────────────
//
// `lyric build --manifest <library with Maven-sourced extern types> --target
// jvm` failed to build: a chained `name.toString().toLower()` on a value whose
// static type is an extern type resolved from a Maven jar failed with "no
// matching instance or inherited method for 'java.lang.Object.toLower()'",
// because the receiver's static type had erased to `Object` (the type-checker
// half of the fix) and `.toString()`'s return type also fell back to the
// untyped `()Object` guess (the codegen half).  The case was first reported
// against lyric-web's former Maven-backed HTTP kernel, which docs/73 S6 deleted, so this test
// drives the lyric-grpc interop project (docs/72 slice 10), whose
// `Grpc.Interop.Jvm` kernel is the one package left built on Maven-sourced
// extern types (grpc-java); lyric-grpc itself has no Maven dependency.
//
// Drives the exact CLI entry point (`Lyric.Cli.buildProject`, what
// `lyric build --manifest ... --target jvm` itself calls) against the real
// on-disk `lyric-grpc/interop/lyric.toml`, run from the repo root (`lyric test`'s own
// working directory) (the project declares no features).
//
// IMPORTANT: this is an environment-dependent SMOKE test, not a hermetic
// regression guard for #6565's exact failure mode.  It requires a restored
// Maven classpath for grpc-java (`lyric restore --manifest
// lyric-grpc/interop/lyric.toml` with `LYRIC_MAVEN_RESOLVER` set, network access to
// Maven Central) to get past the static-constructor auto-FFI resolution
// elsewhere in the same package; without it the test fails on an unrelated,
// already-correct diagnostic ("class 'io.grpc.ManagedChannelBuilder' not found
// in JDK jmods or LYRIC_FFI_JARS", M-15 part 1, docs/44).  Once a real
// classpath is available, #6565's exact symptom is latent regardless of either
// fix, because `Object.toString()` always resolves from core JDK metadata and
// already returns `String`.  The two tests directly above (real, deliberately
// metadata-unresolvable extern methods) and `auto_ffi_jvm_self_test.l`'s
// "for-loop over an extern generic collection" test are the hermetic
// regression guards for #6565's two root causes.
test "Cli.buildProject: lyric-grpc/interop --manifest --target jvm succeeds end-to-end (acceptance criterion for #6565, requires a restored Maven classpath, see comment above)" {
  val noFeatures: List[String] = newList()
  val noDefines: List[String] = newList()
  val noPre: Option[Cli.ResolvedManifestDeps] = None
  val rc = Cli.buildProject(
    "lyric-grpc/interop/lyric.toml",
    None,
    Emitter.Jvm,
    noFeatures,
    false,
    false,
    false,
    None,
    noPre,
    noDefines
  )
  assertEqualInt(
    rc,
    0,
    "lyric build --manifest lyric-grpc/interop/lyric.toml --target jvm must succeed " +
      "(#6565: a chained .toString().toLower() on a Maven-sourced extern type used to fail with " +
      "'JVM auto-FFI: no matching instance or inherited method for java.lang.Object.toLower()')"
  )
}

// ─── #7446: subtype-argument scoring follows the whole supertype graph ───────
func scoringFixture(): ClassInfo {
  val methods: List[ClassMethod] = newList()
  methods.add(ClassMethod(name = "pick", descriptor = "(Ljava/lang/Object;)V", isStatic = true, isAbstract = false))
  methods.add(ClassMethod(name = "pick", descriptor = "(Ljava/util/Collection;)V", isStatic = true, isAbstract = false))
  methods.add(ClassMethod(name = "pick", descriptor = "(Ljava/lang/Iterable;)V", isStatic = true, isAbstract = false))
  val none: List[String] = newList()
  ClassInfo(
    binaryName = "fixture/Scoring",
    superName = "java/lang/Object",
    interfaces = none,
    methods = methods,
    constructors = newList(),
    fields = newList(),
    isAbstract = false,
    isInterface = false
  )
}

func bestPickDescriptor(argDesc: in String): String {
  val ctx = buildAutoFfiCtx()
  val args: List[String] = newList()
  args.add(argDesc)
  val flags: List[Bool] = newList()
  match findBestMethod(ctx, scoringFixture(), "pick", args, true, flags) {
    case Some(m) -> m.descriptor
    case None -> "<none>"
  }
}

test "an interface reached through a super-interface outranks the Object overload (#7446)" {
  // List -> SequencedCollection -> Collection -> Iterable: Collection is two
  // hops from List, so a directly-declared-interfaces-only check scored it as
  // unverifiable (1) and the Object overload (3) won.
  assertEqual(
    bestPickDescriptor("Ljava/util/List;"),
    "(Ljava/util/Collection;)V",
    "List argument picks the nearest verified supertype parameter"
  )
}

test "a concrete class reaches interfaces inherited through its superclass and super-interfaces (#7446)" {
  assertEqual(
    bestPickDescriptor("Ljava/util/ArrayList;"),
    "(Ljava/util/Collection;)V",
    "ArrayList argument verifies against Collection"
  )
}

test "an argument with no verified supertype relation still falls back to the Object overload (#7446)" {
  assertEqual(
    bestPickDescriptor("Ljava/lang/String;"),
    "(Ljava/lang/Object;)V",
    "String is neither a Collection nor an Iterable"
  )
}

// ─── #7809 / D302: the iteration protocol of a JVM class ─────────────────────
//
// `parseClassSignature` reads a class `Signature` attribute; the walk in
// `iterProtocolOfExternJvm` substitutes a class's type arguments through
// `Collection<E>` / `Set<E>` / its superclasses to `Iterable<T>`.
func genSigText(s: in GenSig): String {
  match s {
    case GSClass(n, args) -> {
      var inner = ""
      for a in args {
        inner = (if inner.length == 0 { "" } else { inner + "," }) + genSigText(a)
      }
      if args.count == 0 {
        n
      } else {
        n + "<" + inner + ">"
      }
    }
    case GSVar(n) -> "T:" + n
    case GSWild -> "*"
    case GSArray(e) -> genSigText(e) + "[]"
  }
}

test "a class signature names its type parameters and generic supertypes" {
  val cs = parseClassSignature("<E:Ljava/lang/Object;>Ljava/util/AbstractList<TE;>;Ljava/util/List<TE;>;")
  assertEqualInt(cs.typeParams.count, 1, "one type parameter")
  assertEqual(cs.typeParams[0], "E", "named E")
  assertEqualInt(cs.supers.count, 2, "superclass and one interface")
  assertEqual(genSigText(cs.supers[0]), "java/util/AbstractList<T:E>", "the superclass over E")
  assertEqual(genSigText(cs.supers[1]), "java/util/List<T:E>", "the interface over E")
}

test "a class signature reads two parameters, an interface bound, wildcards and a nested class" {
  val cs = parseClassSignature(
    "<K:Ljava/lang/Object;V::Ljava/lang/Comparable<-TV;>;>Ljava/util/concurrent/ConcurrentHashMap$CollectionView<TK;TV;TK;>;Ljava/util/Set<+TK;>;Ljava/util/Map<*TV;>.Entry<TK;>;"
  )
  assertEqualInt(cs.typeParams.count, 2, "two type parameters despite the interface bound")
  assertEqual(cs.typeParams[1], "V", "the second is V")
  assertEqual(
    genSigText(cs.supers[0]),
    "java/util/concurrent/ConcurrentHashMap$CollectionView<T:K,T:V,T:K>",
    "a nested class keeps its binary name"
  )
  assertEqual(genSigText(cs.supers[1]), "java/util/Set<T:K>", "an upper-bounded wildcard is its bound")
  assertEqual(genSigText(cs.supers[2]), "java/util/Map$Entry<T:K>", "an inner class of a parameterised class")
}

test "a JDK class is read for the type argument it iterates" {
  val ctx = buildAutoFfiCtx()
  if ctx.jmodsDir.length == 0 {
    return
  }
  val list = iterProtocolOfExternJvm(ctx, "java.util.ArrayList", 1)
  assertTrue(list.typed, "ArrayList<E> is Iterable<E>")
  assertEqual(genSigText(list.elem), "T:#0", "over its own first parameter")
  val raw = iterProtocolOfExternJvm(ctx, "java.util.ArrayList", 0)
  assertTrue(raw.found, "a raw ArrayList is Iterable")
  assertFalse(raw.typed, "but of Object")
  val keys = iterProtocolOfExternJvm(ctx, "java.util.concurrent.ConcurrentHashMap$KeySetView", 2)
  assertTrue(keys.typed, "KeySetView<K, V> is a Set<K>")
  assertEqual(genSigText(keys.elem), "T:#0", "its elements are K")
  val path = iterProtocolOfExternJvm(ctx, "java.nio.file.Path", 0)
  assertTrue(path.typed, "Path is Iterable<Path>")
  assertEqual(genSigText(path.elem), "java/nio/file/Path", "with no type parameters")
  val sb = iterProtocolOfExternJvm(ctx, "java.lang.StringBuilder", 0)
  assertFalse(sb.found, "StringBuilder is not Iterable")
  assertFalse(sb.unresolved, "and every class on the way was found")
}

// #10581: a .NET `@externTarget` compiled for the JVM names a class the JVM cannot find.  It used to reach code
// generation and fail with a stack map error.
test "an @externTarget on a class the JVM cannot find is T0245, not a code generation crash (#10581)" {
  val dir = freshTempDir("missing-target-class")
  val outPath = Path.join(dir, "MissingTarget.jar")
  val source = "package MissingTarget.App\n" + "\n" +
    "extern type Seq[T] = \"System.Collections.Generic.IEnumerable`1\"\n" +
    "\n" +
    "@externTarget(\"System.Linq.Enumerable.Empty\")\n" +
    "func emptySeq[T](): Seq[T] = ()\n" +
    "\n" +
    "func main(): Unit {\n" +
    "  val s = emptySeq[String]()\n" +
    "  println(0)\n" +
    "}\n"
  val noStdlib: List[String] = newList()
  var caughtMessage = ""
  try {
    compileToJarBundled(source, outPath, "MissingTarget", noStdlib, "")
  } catch Bug as b {
    caughtMessage = b.message
  }
  cleanup(dir)
  assertTrue(
    Str.contains(caughtMessage, "error[T0245]") and Str.contains(caughtMessage, "'System.Linq.Enumerable'"),
    "names the missing class (got: " + caughtMessage + ")"
  )
}
