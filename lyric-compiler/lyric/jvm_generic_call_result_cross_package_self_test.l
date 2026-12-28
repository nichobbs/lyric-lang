//! jvm_generic_call_result_cross_package_self_test.l — regression test for
//! #6929: a field read on a local bound to a CROSS-PACKAGE generic
//! function's call result erased to `Object` when the callee's return-type
//! record was declared in yet a THIRD package.
//!
//! Repro shape (three packages, so the callee's OWN package doesn't share a
//! file with either the record's declaring package or the caller):
//!   - `EntryPkg` declares `record Entry[K, V] { key: K, value: V }`.
//!   - `MakerPkg` declares a generic `func makeEntry[K, V](...): EntryPkg.Entry[K, V]`.
//!   - `App` (a THIRD package) calls `MakerPkg.makeEntry(...)` with literal
//!     arguments and reads a field on the result.
//!
//! Each test bundles multiple Lyric packages into one runnable JAR via the
//! in-process self-hosted `Jvm.Bridge` pipeline (mirroring
//! `jvm_cross_package_collision_self_test.l`'s `compileAndRunJvm`), runs it
//! via `java -jar`, and asserts on stdout.
//!
//! Run in CI via:
//!   lyric test lyric-compiler/lyric/jvm_generic_call_result_cross_package_self_test.l
@test_module
package Lyric.JvmGenericCallResultCrossPackageSelfTest

import Std.Core
import Std.Collections
import Std.File as File
import Std.Path as Path
import Std.String as Str
import Std.ProcessCapture as Capture
import Std.Testing
import Std.Uuid
import Std.Environment as Environment
import Jvm.Bridge
import Std.Errors.{IOError}

func tempBase(): String {
  Environment.getVarOrDefault("TMPDIR", Environment.getVarOrDefault("TEMP", Environment.getVarOrDefault("TMP", "/tmp")))
}

func freshTempDir(label: in String): String {
  val root = Path.join(tempBase(), "lyric-jvm-genret-xpkg-" + label + "-" + uuidToString(newUuid()))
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

func compileAndRunJvm(label: in String, pkgSrcs: in List[String], entryPkgName: in String): Capture.CaptureResult {
  val dir = freshTempDir(label)
  val jarPath = Path.join(dir, label + ".jar")
  val stdlibSources: List[String] = newList()
  val noFeatures: List[String] = newList()
  val noDepTemplateSrcs: List[String] = newList()
  val noDefines: List[String] = newList()
  val noPaths: List[String] = newList()
  var pi = 0
  while pi < pkgSrcs.count {
    noPaths.add("")
    pi += 1
  }
  val ok = compileProjectToJarBundledWithFeatures(
    pkgSrcs,
    jarPath,
    entryPkgName,
    stdlibSources,
    noFeatures,
    noFeatures,
    noDepTemplateSrcs,
    noDefines,
    "0.1.0",
    noPaths
  )
  if not ok {
    cleanup(dir)
    panic(label + ": compileProjectToJarBundledWithFeatures returned false")
  }
  val args: List[String] = newList()
  args.add("-jar")
  args.add(jarPath)
  val result = Capture.runCaptureWithDiagnostics("java", args, "")
  cleanup(dir)
  result
}

test "field read on a local bound to a cross-package generic function's call result resolves against the real record class (#6929)" {
  val pkgSrcs: List[String] = newList()
  pkgSrcs.add("package EntryPkg\n" + "\n" + "pub record Entry[K, V] {\n" + "  key: K\n" + "  value: V\n" + "}\n")
  pkgSrcs.add(
    "package MakerPkg\n" + "\n" + "import EntryPkg\n" + "\n" +
      "pub func makeEntry[K, V](k: K, v: V): EntryPkg.Entry[K, V] {\n" +
      "  EntryPkg.Entry(key = k, value = v)\n" +
      "}\n"
  )
  pkgSrcs.add(
    "package App\n" + "\n" + "import MakerPkg\n" + "import EntryPkg\n" + "\n" + "func main(): Int {\n" +
      "  val e = MakerPkg.makeEntry(1, 42)\n" +
      "  println(e.value)\n" +
      "  0\n" +
      "}\n"
  )
  val result = compileAndRunJvm("genret-basic", pkgSrcs, "App")
  assertEqualInt(result.exitCode, 0, "run must succeed (stderr=" + result.stderr + ")")
  assertEqual(Str.trim(result.stdout), "42", "e.value reads the real Int field, not an erased-Object miscompile")
}

test "chained field read on a cross-package generic function's call result resolves through two levels (#6929)" {
  val pkgSrcs: List[String] = newList()
  pkgSrcs.add("package EntryPkg2\n" + "\n" + "pub record Entry[K, V] {\n" + "  key: K\n" + "  value: V\n" + "}\n")
  pkgSrcs.add(
    "package MakerPkg2\n" + "\n" + "import EntryPkg2\n" + "\n" +
      "pub func makeEntry[K, V](k: K, v: V): EntryPkg2.Entry[K, V] {\n" +
      "  EntryPkg2.Entry(key = k, value = v)\n" +
      "}\n"
  )
  pkgSrcs.add(
    "package App2\n" + "\n" + "import MakerPkg2\n" + "import EntryPkg2\n" + "\n" + "func main(): Int {\n" +
      "  val e = MakerPkg2.makeEntry(\"id-1\", 7)\n" +
      "  val k = e.key\n" +
      "  val v = e.value\n" +
      "  println(k)\n" +
      "  println(v)\n" +
      "  0\n" +
      "}\n"
  )
  val result = compileAndRunJvm("genret-chained", pkgSrcs, "App2")
  assertEqualInt(result.exitCode, 0, "run must succeed (stderr=" + result.stderr + ")")
  val lines = Str.split(Str.trim(result.stdout), "\n")
  assertEqualInt(lines.length, 2, "expected 2 output lines (stdout=" + result.stdout + ")")
  assertEqual(lines[0], "id-1", "e.key reads the real String field")
  assertEqual(lines[1], "7", "e.value reads the real Int field")
}

// #7195 (review follow-up): `recordRetClassOfBundle`'s bare-name fallback
// must never fire for a function whose return type is a same-file
// `extern type`, even when an UNRELATED package declares its own record
// sharing that exact bare name. Before this fix, the bundle-wide `ctorReg`
// bare-key lookup found the unrelated record and wrongly narrowed the
// extern-typed function's return class to it, producing a bogus
// `checkcast` and a real ClassCastException at every call site — this is
// the shape (not #6929's own three-package generic-record shape) that
// actually caused a mid-PR CI regression in `emitter_project_self_test.l`.
test "extern-typed function return does not collide with an unrelated package's same-named record (#7195)" {
  val pkgSrcs: List[String] = newList()
  pkgSrcs.add(
    "package XDictHelper\n" + "\n" + "extern type JDict[K, V] = \"java.util.concurrent.ConcurrentHashMap\"\n" + "\n" +
      "@externTarget(\"java.util.concurrent.ConcurrentHashMap.<init>\")\n" +
      "func newJDict(): JDict[String, String] = ()\n" +
      "\n" +
      "pub func makeDict(): JDict[String, String] {\n" +
      "  val d = newJDict()\n" +
      "  d.put(\"a\", \"1\")\n" +
      "  d\n" +
      "}\n"
  )
  // Unrelated package, own record, SAME bare name as the extern type above.
  pkgSrcs.add("package XDictOwner\n" + "\n" + "pub record JDict {\n" + "  tag: String\n" + "}\n")
  pkgSrcs.add(
    "package App3\n" + "\n" + "import XDictHelper\n" + "import XDictOwner\n" + "\n" + "func main(): Int {\n" +
      "  val d = XDictHelper.makeDict()\n" +
      "  val local = XDictOwner.JDict(tag = \"local-value\")\n" +
      "  println(d.size())\n" +
      "  println(local.tag)\n" +
      "  0\n" +
      "}\n"
  )
  val result = compileAndRunJvm("genret-extern-collision", pkgSrcs, "App3")
  assertEqualInt(result.exitCode, 0, "run must succeed, not throw ClassCastException (stderr=" + result.stderr + ")")
  val lines = Str.split(Str.trim(result.stdout), "\n")
  assertEqualInt(lines.length, 2, "expected 2 output lines (stdout=" + result.stdout + ")")
  assertEqual(lines[0], "1", "real ConcurrentHashMap size, not a bogus checkcast to the unrelated record")
  assertEqual(lines[1], "local-value", "the unrelated package's own record still constructs and reads correctly")
}
