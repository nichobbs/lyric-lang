//! llvm_stdlib_self_test.l — end-to-end self-test for N5's stdlib
//! native kernels: real programs importing `Std.File`, `Std.Environment`,
//! `Std.Process`, `Std.Time`, and `Std.Uuid` compile through the full bridge
//! pipeline (`Lyric.LlvmBridge.compileToNativeWithFlags` with the
//! `_kernel_native/` twins loaded, exactly like `lyric build --target
//! native`) and run with their runtime behaviour asserted via exit
//! codes.  Every binary builds with `-fsanitize=address`, so a kernel
//! seam that under- or over-releases an out-param string fails the run.
//!
//! Also pins the two codegen fixes that unblocked the seams:
//! `Result[Unit, E]` (Unit-typed union payload fields) and diverging
//! (`panic`) branches in value-position `if`.
//!
//! Requires `clang` on PATH and a built runtime (`make -C lyric-rt`).
//! Run via native `lyric test` with LYRIC_LOAD_COMPILER=1:
//!   make -C lyric-rt && LYRIC_LOAD_COMPILER=1 lyric test lyric-compiler/lyric/llvm_stdlib_self_test.l
@test_module
package Lyric.LlvmStdlibSelfTest

import Std.Core
import Std.Collections
import Std.Testing
import Std.File as File
import Std.Path as Path
import Std.Process as Process
import Std.Environment as Environment
import Std.Uuid as Uuid
import Std.String as Str
import Lyric.Emitter
import Lyric.LlvmBridge

// ─────────────────────────────────────────────────────────────────────────────
// Harness.
// ─────────────────────────────────────────────────────────────────────────────
func tempBase(): String {
  Environment.getVarOrDefault("TMPDIR", Environment.getVarOrDefault("TEMP", Environment.getVarOrDefault("TMP", "/tmp")))
}

record RunOutcome {
  exitCode: Int
  stdout: String
  stderr: String
}

func compileAndRunNative(source: in String): RunOutcome {
  compileAndRunNativeWithExeName(source, false)
}

// With `passExeName`, the program is run with its own file name as its one argument
// (`args()` holds the program's arguments only, D1500).
func compileAndRunNativeWithExeName(source: in String, passExeName: in Bool): RunOutcome {
  val stdlib = findStdlibSourcesNative()
  if stdlib.count == 0 {
    panic("native stdlib sources not found (run from the repo root or set LYRIC_STD_PATH)")
  }
  val dir = Path.join(tempBase(), "lyric-llvm-stdlib-selftest")
  val _ = File.createDir(dir)
  val stem = Path.join(dir, "t_" + Uuid.uuidToString(Uuid.newUuid()))
  val flags: List[String] = newList()
  flags.add("-fsanitize=address")
  if not compileToNativeWithFlags(source, stem, stdlib, "", "0", flags, newList(), "", true) {
    panic("native compilation failed for a stdlib self-test program")
  }
  val runArgs: List[String] = newList()
  if passExeName {
    runArgs.add(Path.basename(stem))
  }
  match Process.runCapture(stem, runArgs, 60000) {
    case Ok(res) -> RunOutcome(exitCode = nativeExitStatus(res.exitCode), stdout = res.stdout, stderr = res.stderr)
    case Err(e) -> panic("binary could not be started: " + e)
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Tests.
// ─────────────────────────────────────────────────────────────────────────────
test "Std.File seams: round-trip, classification, idempotent delete (ASan)" {
  val src = "package T\n" + "import Std.Core\n" + "import Std.Errors\n" + "import Std.File\n" + "func main(): Int {\n" +
    "  val base = \"" +
    tempBase() +
    "/lyric-n59-file\"\n" +
    "  val nested = base + \"/a/b\"\n" +
    "  match createDir(nested) {\n" +
    "    case Ok(_) -> {\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "      return 1\n" +
    "    }\n" +
    "  }\n" +
    "  if not dirExists(nested) {\n" +
    "    return 2\n" +
    "  }\n" +
    "  val path = nested + \"/probe.txt\"\n" +
    "  match writeText(path, \"native-io\") {\n" +
    "    case Ok(_) -> {\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "      return 3\n" +
    "    }\n" +
    "  }\n" +
    "  if not fileExists(path) {\n" +
    "    return 4\n" +
    "  }\n" +
    "  var text = \"\"\n" +
    "  match readText(path) {\n" +
    "    case Ok(t) -> {\n" +
    "      text = t\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "      return 5\n" +
    "    }\n" +
    "  }\n" +
    "  if text != \"native-io\" {\n" +
    "    return 6\n" +
    "  }\n" +
    "  match deleteFile(path) {\n" +
    "    case Ok(_) -> {\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "      return 7\n" +
    "    }\n" +
    "  }\n" +
    "  if fileExists(path) {\n" +
    "    return 8\n" +
    "  }\n" +
    "  var missingKind = 0\n" +
    "  match readText(path) {\n" +
    "    case Ok(_) -> {\n" +
    "      missingKind = 1\n" +
    "    }\n" +
    "    case Err(e) -> {\n" +
    "      match e {\n" +
    "        case FileNotFound(_) -> {\n" +
    "          missingKind = 2\n" +
    "        }\n" +
    "        case _ -> {\n" +
    "          missingKind = 3\n" +
    "        }\n" +
    "      }\n" +
    "    }\n" +
    "  }\n" +
    "  if missingKind != 2 {\n" +
    "    return 9\n" +
    "  }\n" +
    "  match deleteFile(path) {\n" +
    "    case Ok(_) -> {\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "      return 10\n" +
    "    }\n" +
    "  }\n" +
    "  match deleteFile(nested) {\n" +
    "    case Ok(_) -> {\n" +
    "      return 11\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "    }\n" +
    "  }\n" +
    "  42\n" +
    "}\n"
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 42, "file seams")
}

// #4752 residual-seam audit (D-progress-910): readBytesOrPanic has no
// try/catch on any target, so hostReadAllBytes was implementable on
// native by panicking directly on failure. readTextOrPanic below
// (issue #6961) follows the identical pattern.
test "Std.File readBytesOrPanic: round-trip, panics on a missing path (ASan)" {
  val src = "package T\n" + "import Std.Core\n" + "import Std.File\n" + "func main(): Int {\n" + "  val path = \"" +
    tempBase() +
    "/lyric-n59-readbytesorpanic.txt\"\n" +
    "  match writeText(path, \"panic-seam\") {\n" +
    "    case Ok(_) -> {\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "      return 1\n" +
    "    }\n" +
    "  }\n" +
    "  val bytes = readBytesOrPanic(path)\n" +
    "  if bytes.length != 10 {\n" +
    "    return 2\n" +
    "  }\n" +
    "  val _ = deleteFile(path)\n" +
    "  42\n" +
    "}\n"
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 42, "readBytesOrPanic round-trip")

  // A missing path panics -- the harness's non-zero-exit-on-crash
  // convention means "did not exit 42" is the pass signal here, same as
  // the calendar-arithmetic panic regression tests below.
  val panicSrc = "package T\n" + "import Std.Core\n" + "import Std.File\n" + "func main(): Int {\n" +
    "  val _ = readBytesOrPanic(\"/nonexistent-lyric-n59-readbytesorpanic\")\n" +
    "  42\n" +
    "}\n"
  val panicResult = compileAndRunNative(panicSrc)
  assertTrue(panicResult.exitCode != 42 and panicResult.exitCode != 0, "a non-panicking readBytesOrPanic would exit 42")
}

test "Std.File readBytes/writeBytes: zero-copy round-trip, missing path (ASan) (#7284)" {
  val src = "package T\n" + "import Std.Core\n" + "import Std.Collections\n" + "import Std.File\n" +
    "func main(): Int {\n" +
    "  val path = \"" +
    tempBase() +
    "/lyric-bytes-roundtrip.bin\"\n" +
    "  val src: List[Byte] = newList()\n" +
    "  src.add(0u8)\n" +
    "  src.add(1u8)\n" +
    "  src.add(255u8)\n" +
    "  match writeBytes(path, src.toArray()) {\n" +
    "    case Ok(_) -> {\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "      return 1\n" +
    "    }\n" +
    "  }\n" +
    "  match readBytes(path) {\n" +
    "    case Ok(b) -> {\n" +
    "      if b.length != 3 or b[2] != 255 {\n" +
    "        return 2\n" +
    "      }\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "      return 3\n" +
    "    }\n" +
    "  }\n" +
    "  match readBytes(path + \".missing\") {\n" +
    "    case Ok(_) -> {\n" +
    "      return 4\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "    }\n" +
    "  }\n" +
    "  val _ = deleteFile(path)\n" +
    "  42\n" +
    "}\n"
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 42, "readBytes/writeBytes round-trip")
}

// Issue #6961 (D-N-003 follow-up): readTextOrPanic's own try/catch
// wrapper was rejected by --target native's codegen; removed in favor
// of hostReadAllText panicking directly in the native kernel, the same
// fix readBytesOrPanic already has above.
test "Std.File readTextOrPanic: round-trip, panics on a missing path (ASan) (#6961)" {
  val src = "package T\n" + "import Std.Core\n" + "import Std.File\n" + "func main(): Int {\n" + "  val path = \"" +
    tempBase() +
    "/lyric-n59-readtextorpanic.txt\"\n" +
    "  match writeText(path, \"panic-seam-text\") {\n" +
    "    case Ok(_) -> {\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "      return 1\n" +
    "    }\n" +
    "  }\n" +
    "  val text = readTextOrPanic(path)\n" +
    "  if text != \"panic-seam-text\" {\n" +
    "    return 2\n" +
    "  }\n" +
    "  val _ = deleteFile(path)\n" +
    "  42\n" +
    "}\n"
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 42, "readTextOrPanic round-trip")

  // A missing path panics -- the harness's non-zero-exit-on-crash
  // convention means "did not exit 42" is the pass signal here, same as
  // readBytesOrPanic's own panic case above.
  val panicSrc = "package T\n" + "import Std.Core\n" + "import Std.File\n" + "func main(): Int {\n" +
    "  val _ = readTextOrPanic(\"/nonexistent-lyric-n59-readtextorpanic\")\n" +
    "  42\n" +
    "}\n"
  val panicResult = compileAndRunNative(panicSrc)
  assertTrue(panicResult.exitCode != 42 and panicResult.exitCode != 0, "a non-panicking readTextOrPanic would exit 42")
}

// Issue #6961 (the rest of it, D-progress-957): stat/fileStatIsNewer
// needed an opaque timestamp twin before a native kernel seam was even
// meaningful. FileTime is now a native-only `{ epochNanos: Long }`
// record (the same representation Std.Time's native Instant uses,
// D-N-027), backed by a new lyric_file_mtime_epoch_nanos_ok lyric-rt
// seam. stat()'s pure-layer body has NO try/catch on any target now
// (D-N-003), calling straight into hostGetLastWriteTimeUtcResult.
test "Std.File stat/fileStatIsNewer: round-trip, real write ordering, missing path (ASan) (#6961)" {
  val src = "package T\n" + "import Std.Core\n" + "import Std.File\n" + "import Std.Time\n" + "func main(): Int {\n" +
    "  val older = \"" +
    tempBase() +
    "/lyric-n59-stat-older.txt\"\n" +
    "  val newer = \"" +
    tempBase() +
    "/lyric-n59-stat-newer.txt\"\n" +
    "  match writeText(older, \"first\") {\n" +
    "    case Ok(_) -> {\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "      return 1\n" +
    "    }\n" +
    "  }\n" +
    "  sleepMillis(10)\n" +
    "  match writeText(newer, \"second\") {\n" +
    "    case Ok(_) -> {\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "      return 2\n" +
    "    }\n" +
    "  }\n" +
    "  var olderStat = stat(older)\n" +
    "  var newerStat = stat(newer)\n" +
    "  match olderStat {\n" +
    "    case Err(_) -> {\n" +
    "      return 3\n" +
    "    }\n" +
    "    case Ok(_) -> {\n" +
    "    }\n" +
    "  }\n" +
    "  match newerStat {\n" +
    "    case Err(_) -> {\n" +
    "      return 4\n" +
    "    }\n" +
    "    case Ok(_) -> {\n" +
    "    }\n" +
    "  }\n" +
    "  var isNewer = false\n" +
    "  var isOlder = false\n" +
    "  var selfNewer = false\n" +
    "  match olderStat {\n" +
    "    case Ok(o) -> {\n" +
    "      match newerStat {\n" +
    "        case Ok(n) -> {\n" +
    "          isNewer = fileStatIsNewer(n, o)\n" +
    "          isOlder = fileStatIsNewer(o, n)\n" +
    "          selfNewer = fileStatIsNewer(o, o)\n" +
    "        }\n" +
    "        case Err(_) -> {\n" +
    "        }\n" +
    "      }\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "    }\n" +
    "  }\n" +
    "  if not isNewer {\n" +
    "    return 5\n" +
    "  }\n" +
    "  if isOlder {\n" +
    "    return 6\n" +
    "  }\n" +
    "  if selfNewer {\n" +
    "    return 7\n" +
    "  }\n" +
    "  match stat(\"" +
    tempBase() +
    "/nonexistent-lyric-n59-stat\") {\n" +
    "    case Ok(_) -> {\n" +
    "      return 8\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "    }\n" +
    "  }\n" +
    "  val _ = deleteFile(older)\n" +
    "  val _ = deleteFile(newer)\n" +
    "  42\n" +
    "}\n"
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 42, "stat/fileStatIsNewer round-trip, ordering, and missing-path classification")
}

// #4752 residual-seam audit (D-progress-910): both return "" on native,
// a value each function's own doc comment already documents as valid
// (runtimeDirectory: "may return an empty string in native-AOT
// scenarios"; runtimeIdentifier: the JVM twin's identical "no .NET RID
// equivalent" contract).
test "Std.Environment runtimeDirectory/runtimeIdentifier: empty on native, per their own documented contract (ASan)" {
  val src = "package T\n" + "import Std.Core\n" + "import Std.Environment\n" + "func main(): Int {\n" +
    "  if runtimeDirectory() != \"\" {\n" +
    "    return 1\n" +
    "  }\n" +
    "  if runtimeIdentifier() != \"\" {\n" +
    "    return 2\n" +
    "  }\n" +
    "  42\n" +
    "}\n"
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 42, "runtimeDirectory/runtimeIdentifier empty-on-native contract")
}

test "Std.Environment seams: set/get, missing key, cwd (ASan)" {
  val src = "package T\n" + "import Std.Core\n" + "import Std.Errors\n" + "import Std.Environment\n" +
    "func main(): Int {\n" +
    "  setVar(\"LYRIC_N59_ENV\", \"forty-two\")\n" +
    "  var got = \"\"\n" +
    "  match getVar(\"LYRIC_N59_ENV\") {\n" +
    "    case Ok(v) -> {\n" +
    "      got = v\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "      return 1\n" +
    "    }\n" +
    "  }\n" +
    "  if got != \"forty-two\" {\n" +
    "    return 2\n" +
    "  }\n" +
    "  var missingKind = 0\n" +
    "  match getVar(\"LYRIC_N59_MISSING_UNIQUE\") {\n" +
    "    case Ok(_) -> {\n" +
    "      missingKind = 1\n" +
    "    }\n" +
    "    case Err(e) -> {\n" +
    "      match e {\n" +
    "        case KeyNotFound(_) -> {\n" +
    "          missingKind = 2\n" +
    "        }\n" +
    "        case _ -> {\n" +
    "          missingKind = 3\n" +
    "        }\n" +
    "      }\n" +
    "    }\n" +
    "  }\n" +
    "  if missingKind != 2 {\n" +
    "    return 3\n" +
    "  }\n" +
    "  val cwd = currentDirectory()\n" +
    "  if cwd.length == 0 {\n" +
    "    return 4\n" +
    "  }\n" +
    "  if getVarOrDefault(\"LYRIC_N59_MISSING_UNIQUE\", \"fallback\") != \"fallback\" {\n" +
    "    return 5\n" +
    "  }\n" +
    "  42\n" +
    "}\n"
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 42, "environment seams")
}

test "Std.Environment appBaseDirectory: the returned directory actually contains the running binary (ASan) (#6937)" {
  // Extracted manually via the raw .lastIndexOf/.substring intrinsic
  // methods (Int -1-sentinel form, not Std.String's Option-returning
  // wrapper) rather than Std.Path.basename -- Std.Path has no
  // _kernel_native twin at all (a separate, pre-existing gap, not this
  // issue's scope).
  val src = "package T\n" + "import Std.Core\n" + "import Std.File\n" + "import Std.Environment\n" +
    "func main(): Int {\n" +
    "  val base = appBaseDirectory()\n" +
    "  if base.length == 0 {\n" +
    "    return 1\n" +
    "  }\n" +
    "  val argv = args()\n" +
    "  if argv.length == 0 {\n" +
    "    return 2\n" +
    "  }\n" +
    "  val argv0 = argv[0]\n" +
    "  val slashIdx = argv0.lastIndexOf(\"/\")\n" +
    "  var exe = argv0\n" +
    "  if slashIdx >= 0 {\n" +
    "    exe = argv0.substring(slashIdx + 1, argv0.length - slashIdx - 1)\n" +
    "  }\n" +
    "  if not fileExists(base + exe) {\n" +
    "    return 3\n" +
    "  }\n" +
    "  42\n" +
    "}\n"
  val r = compileAndRunNativeWithExeName(src, true)
  assertEqualInt(r.exitCode, 42, "appBaseDirectory directory actually contains the running binary")
}

test "Std.Process capture: argv passthrough, exec failure, stdin round-trip (ASan)" {
  val src = "package T\n" + "import Std.Core\n" + "import Std.Collections\n" + "import Std.Process\n" +
    "func main(): Int {\n" +
    "  val args: List[String] = newList()\n" +
    "  args.add(\"hello\")\n" +
    "  args.add(\"world\")\n" +
    "  match runCapture(\"/bin/echo\", args, 5000) {\n" +
    "    case Ok(res) -> {\n" +
    "      if res.exitCode != 0 {\n" +
    "        return 1\n" +
    "      }\n" +
    "      if res.stdout != \"hello world\\n\" {\n" +
    "        return 2\n" +
    "      }\n" +
    "      if res.timedOut {\n" +
    "        return 3\n" +
    "      }\n" +
    "      if res.stderr != \"\" {\n" +
    "        return 4\n" +
    "      }\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "      return 5\n" +
    "    }\n" +
    "  }\n" +
    "  val noArgs: List[String] = newList()\n" +
    "  match runCapture(\"/definitely-missing-lyric-n59\", noArgs, 5000) {\n" +
    "    case Ok(_) -> {\n" +
    "      return 6\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "    }\n" +
    "  }\n" +
    "  match runCaptureWithInput(\"/bin/cat\", noArgs, \"some input\", 5000) {\n" +
    "    case Ok(res3) -> {\n" +
    "      if res3.stdout != \"some input\" or res3.exitCode != 0 or res3.timedOut {\n" +
    "        return 8\n" +
    "      }\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "      return 9\n" +
    "    }\n" +
    "  }\n" +
    "  42\n" +
    "}\n"
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 42, "process capture seams")
}

// Std.Process.run wrapped its host calls in try/catch, which --target native
// rejects (D-N-003), so run never compiled for native; it now delegates to
// the Std.ProcessHost.hostRunInheritedResult seam, which the native twin
// implements over lyric_process_run_inherited.  A missing executable is an
// Err on every target, not exit code 127.
test "Std.Process.run: exit code on inherited stdio, Err for a missing executable (ASan)" {
  val src = "package T\n" + "import Std.Core\n" + "import Std.Collections\n" + "import Std.Process\n" +
    "func main(): Int {\n" +
    "  val args: List[String] = newList()\n" +
    "  args.add(\"-c\")\n" +
    "  args.add(\"exit 7\")\n" +
    "  match run(\"/bin/sh\", args) {\n" +
    "    case Ok(code) -> {\n" +
    "      if code != 7 {\n" +
    "        return 1\n" +
    "      }\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "      return 2\n" +
    "    }\n" +
    "  }\n" +
    "  val noArgs: List[String] = newList()\n" +
    "  match run(\"/definitely-missing-lyric-process-run\", noArgs) {\n" +
    "    case Ok(_) -> {\n" +
    "      return 3\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "    }\n" +
    "  }\n" +
    "  val okArgs: List[String] = newList()\n" +
    "  okArgs.add(\"-c\")\n" +
    "  okArgs.add(\"exit 0\")\n" +
    "  if runChecked(\"/bin/sh\", okArgs) != 0 {\n" +
    "    return 4\n" +
    "  }\n" +
    "  42\n" +
    "}\n"
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 42, "Std.Process.run on native")
}

// Exercises `Std.ProcessPipedHost` directly (issue #6142): the kernel's
// spawn/read/write/kill/waitExit/exitCode/closeStdin/close against a real
// `cat` child, and `hostSpawnPipedResult`'s Err (with the OS reason) for a
// missing executable. The `Std.Process` facade over it is covered by the
// next test.
test "Std.ProcessPipedHost native kernel: spawn/read/write/kill/waitExit/closeStdin over a real cat child (ASan)" {
  val src = "package T\n" + "import Std.Core\n" + "import Std.Collections\n" + "import Std.Errors\n" +
    "import Std.ProcessPipedHost\n" +
    "func main(): Int {\n" +
    "  val p = hostSpawnPiped(\"/bin/cat\", \"\")\n" +
    "  if not hostPipedIsAlive(p) {\n" +
    "    return 1\n" +
    "  }\n" +
    "  hostPipedWriteLine(p, \"hello from lyric\")\n" +
    "  match hostPipedReadLineOpt(p) {\n" +
    "    case Some(line) -> {\n" +
    "      if line != \"hello from lyric\" {\n" +
    "        return 2\n" +
    "      }\n" +
    "    }\n" +
    "    case None -> {\n" +
    "      return 3\n" +
    "    }\n" +
    "  }\n" +
    "  hostPipedWriteLine(p, \"one\")\n" +
    "  hostPipedWriteLine(p, \"two\")\n" +
    "  hostPipedWriteLine(p, \"three\")\n" +
    "  var ordered = true\n" +
    "  match hostPipedReadLineOpt(p) { case Some(l) -> { ordered = ordered and l == \"one\" }; case None -> { ordered = false } }\n" +
    "  match hostPipedReadLineOpt(p) { case Some(l) -> { ordered = ordered and l == \"two\" }; case None -> { ordered = false } }\n" +
    "  match hostPipedReadLineOpt(p) { case Some(l) -> { ordered = ordered and l == \"three\" }; case None -> { ordered = false } }\n" +
    "  if not ordered {\n" +
    "    return 4\n" +
    "  }\n" +
    "  hostPipedWriteLine(p, \"last line\")\n" +
    "  hostPipedCloseStdin(p)\n" +
    "  if not hostPipedWaitExit(p, 5000) {\n" +
    "    return 5\n" +
    "  }\n" +
    "  if hostPipedExitCode(p) != 0 {\n" +
    "    return 6\n" +
    "  }\n" +
    "  match hostPipedReadLineOpt(p) {\n" +
    "    case Some(line) -> {\n" +
    "      if line != \"last line\" {\n" +
    "        return 7\n" +
    "      }\n" +
    "    }\n" +
    "    case None -> {\n" +
    "      return 8\n" +
    "    }\n" +
    "  }\n" +
    "  match hostPipedReadLineOpt(p) {\n" +
    "    case None -> {\n" +
    "    }\n" +
    "    case Some(_) -> {\n" +
    "      return 9\n" +
    "    }\n" +
    "  }\n" +
    "  hostPipedClose(p)\n" +
    "  val p2 = hostSpawnPiped(\"/bin/sh\", \"\\\"-c\\\" \\\"sleep 30\\\"\")\n" +
    "  if not hostPipedIsAlive(p2) {\n" +
    "    return 10\n" +
    "  }\n" +
    "  if hostPipedWaitExit(p2, 50) {\n" +
    "    return 11\n" +
    "  }\n" +
    "  hostPipedKill(p2)\n" +
    "  if hostPipedIsAlive(p2) {\n" +
    "    return 12\n" +
    "  }\n" +
    "  hostPipedClose(p2)\n" +
    "  val noArgs: List[String] = newList()\n" +
    "  match hostSpawnPipedResult(\"/nonexistent-lyric-piped-n62\", noArgs) {\n" +
    "    case Ok(p3) -> {\n" +
    "      hostPipedClose(p3)\n" +
    "      return 13\n" +
    "    }\n" +
    "    case Err(e) -> {\n" +
    "      if not IOError.message(e).contains(\"No such file\") {\n" +
    "        return 14\n" +
    "      }\n" +
    "    }\n" +
    "  }\n" +
    "  val p4 = hostSpawnPiped(\"/bin/echo\", \"\\\"hello world\\\"\")\n" +
    "  match hostPipedReadLineOpt(p4) {\n" +
    "    case Some(line) -> {\n" +
    "      if line != \"hello world\" {\n" +
    "        return 15\n" +
    "      }\n" +
    "    }\n" +
    "    case None -> {\n" +
    "      return 16\n" +
    "    }\n" +
    "  }\n" +
    "  hostPipedWaitExit(p4, 5000)\n" +
    "  hostPipedClose(p4)\n" +
    "  42\n" +
    "}\n"
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 42, "piped process kernel seams")
}

// Std.Process.spawnPiped/pipedReadLine/pipedWriteLine wrapped their host
// calls in try/catch, which --target native rejects (D-N-003, #6887); they
// now go through Std.ProcessPipedHost's Result seams. Also checks that a
// missing executable's Err carries the OS reason on native, for both
// spawnPiped and run.
test "Std.Process piped API and spawn-failure messages on native (ASan) (#6887)" {
  val src = "package T\n" + "import Std.Core\n" + "import Std.Collections\n" + "import Std.Errors\n" +
    "import Std.Process\n" +
    "func main(): Int {\n" +
    "  val noArgs: List[String] = newList()\n" +
    "  match spawnPiped(\"/bin/cat\", noArgs) {\n" +
    "    case Err(_) -> {\n" +
    "      return 1\n" +
    "    }\n" +
    "    case Ok(p) -> {\n" +
    "      match pipedWriteLine(p, \"round trip\") {\n" +
    "        case Err(_) -> {\n" +
    "          return 2\n" +
    "        }\n" +
    "        case Ok(_) -> {\n" +
    "        }\n" +
    "      }\n" +
    "      match pipedReadLine(p) {\n" +
    "        case Ok(Some(line)) -> {\n" +
    "          if line != \"round trip\" {\n" +
    "            return 3\n" +
    "          }\n" +
    "        }\n" +
    "        case _ -> {\n" +
    "          return 4\n" +
    "        }\n" +
    "      }\n" +
    "      pipedCloseStdin(p)\n" +
    "      if not pipedWaitExit(p, 5000) {\n" +
    "        return 5\n" +
    "      }\n" +
    "      match pipedReadLine(p) {\n" +
    "        case Ok(None) -> {\n" +
    "        }\n" +
    "        case _ -> {\n" +
    "          return 6\n" +
    "        }\n" +
    "      }\n" +
    "      match pipedWriteLine(p, \"after close\") {\n" +
    "        case Ok(_) -> {\n" +
    "          return 7\n" +
    "        }\n" +
    "        case Err(msg) -> {\n" +
    "          if not msg.contains(\"already closed\") {\n" +
    "            return 12\n" +
    "          }\n" +
    "        }\n" +
    "      }\n" +
    "      pipedClose(p)\n" +
    "    }\n" +
    "  }\n" +
    "  match spawnPiped(\"/definitely-missing-lyric-piped\", noArgs) {\n" +
    "    case Ok(_) -> {\n" +
    "      return 8\n" +
    "    }\n" +
    "    case Err(e) -> {\n" +
    "      if not IOError.message(e).contains(\"No such file\") {\n" +
    "        return 9\n" +
    "      }\n" +
    "    }\n" +
    "  }\n" +
    "  match run(\"/definitely-missing-lyric-run\", noArgs) {\n" +
    "    case Ok(_) -> {\n" +
    "      return 10\n" +
    "    }\n" +
    "    case Err(e) -> {\n" +
    "      if not IOError.message(e).contains(\"No such file\") {\n" +
    "        return 11\n" +
    "      }\n" +
    "    }\n" +
    "  }\n" +
    "  42\n" +
    "}\n"
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 42, "Std.Process piped API on native")
}

// #7451: pipedReadLineWithin on native (lyric-rt's poll(2)-bounded
// lyric_process_piped_read_line_within): a silent child times out, a line
// written afterwards is returned by the next read, and end of stream is
// reported once the child exits.
test "Std.Process pipedReadLineWithin on native (ASan) (#7451)" {
  val src = "package T\n" + "import Std.Core\n" + "import Std.Collections\n" + "import Std.Process\n" +
    "func main(): Int {\n" +
    "  val noArgs: List[String] = newList()\n" +
    "  match spawnPiped(\"/bin/cat\", noArgs) {\n" +
    "    case Err(_) -> {\n" +
    "      return 1\n" +
    "    }\n" +
    "    case Ok(p) -> {\n" +
    "      match pipedReadLineWithin(p, 100) {\n" +
    "        case Ok(PipedTimedOut) -> {\n" +
    "        }\n" +
    "        case _ -> {\n" +
    "          return 2\n" +
    "        }\n" +
    "      }\n" +
    "      match pipedWriteLine(p, \"late\") {\n" +
    "        case Err(_) -> {\n" +
    "          return 3\n" +
    "        }\n" +
    "        case Ok(_) -> {\n" +
    "        }\n" +
    "      }\n" +
    "      match pipedReadLineWithin(p, 5000) {\n" +
    "        case Ok(PipedLine(line)) -> {\n" +
    "          if line != \"late\" {\n" +
    "            return 4\n" +
    "          }\n" +
    "        }\n" +
    "        case _ -> {\n" +
    "          return 5\n" +
    "        }\n" +
    "      }\n" +
    "      pipedCloseStdin(p)\n" +
    "      match pipedReadLineWithin(p, 5000) {\n" +
    "        case Ok(PipedEndOfStream) -> {\n" +
    "        }\n" +
    "        case _ -> {\n" +
    "          return 6\n" +
    "        }\n" +
    "      }\n" +
    "      pipedWaitExit(p, 5000)\n" +
    "      pipedClose(p)\n" +
    "    }\n" +
    "  }\n" +
    "  42\n" +
    "}\n"
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 42, "pipedReadLineWithin on native")
}

// Byte-level piped I/O on native (lyric_process_piped_read_bytes_within /
// lyric_process_piped_write_bytes): bytes written without a newline come
// back exactly, a silent child times out, a line read leaves the bytes after
// its line for the next byte read, and end of stream is reported. ASan
// checks the byte lists handed across the seam.
test "Std.Process byte-level piped I/O on native (ASan)" {
  val src = "package T\n" + "import Std.Core\n" + "import Std.Collections\n" + "import Std.Encoding\n" +
    "import Std.Process\n" +
    "func main(): Int {\n" +
    "  val noArgs: List[String] = newList()\n" +
    "  match spawnPiped(\"/bin/cat\", noArgs) {\n" +
    "    case Err(_) -> {\n" +
    "      return 1\n" +
    "    }\n" +
    "    case Ok(p) -> {\n" +
    "      match pipedReadBytesWithin(p, 100) {\n" +
    "        case Ok(PipedBytesTimedOut) -> {\n" +
    "        }\n" +
    "        case _ -> {\n" +
    "          return 2\n" +
    "        }\n" +
    "      }\n" +
    "      match pipedWriteBytes(p, encodeUtf8(\"h\\u{E9}!\")) {\n" +
    "        case Err(_) -> {\n" +
    "          return 3\n" +
    "        }\n" +
    "        case Ok(_) -> {\n" +
    "        }\n" +
    "      }\n" +
    "      var got: List[Byte] = newList()\n" +
    "      var tries = 0\n" +
    "      while got.count < 4 and tries < 10 {\n" +
    "        match pipedReadBytesWithin(p, 5000) {\n" +
    "          case Ok(PipedBytes(bytes)) -> {\n" +
    "            var i = 0\n" +
    "            while i < bytes.length {\n" +
    "              got.add(bytes[i])\n" +
    "              i = i + 1\n" +
    "            }\n" +
    "          }\n" +
    "          case _ -> {\n" +
    "            return 4\n" +
    "          }\n" +
    "        }\n" +
    "        tries = tries + 1\n" +
    "      }\n" +
    "      match tryDecodeUtf8(got.toArray()) {\n" +
    "        case Some(text) -> {\n" +
    "          if text != \"h\\u{E9}!\" {\n" +
    "            return 5\n" +
    "          }\n" +
    "        }\n" +
    "        case None -> {\n" +
    "          return 6\n" +
    "        }\n" +
    "      }\n" +
    "      pipedWriteLine(p, \"one\\ntwo\")\n" +
    "      match pipedReadLine(p) {\n" +
    "        case Ok(Some(line)) -> {\n" +
    "          if line != \"one\" {\n" +
    "            return 7\n" +
    "          }\n" +
    "        }\n" +
    "        case _ -> {\n" +
    "          return 8\n" +
    "        }\n" +
    "      }\n" +
    "      match pipedReadBytes(p) {\n" +
    "        case Ok(Some(bytes)) -> {\n" +
    "          if bytes.length < 1 or bytes[0] != 116 {\n" +
    "            return 9\n" +
    "          }\n" +
    "        }\n" +
    "        case _ -> {\n" +
    "          return 10\n" +
    "        }\n" +
    "      }\n" +
    "      pipedCloseStdin(p)\n" +
    "      var ended = false\n" +
    "      var reads = 0\n" +
    "      while not ended and reads < 10 {\n" +
    "        match pipedReadBytesWithin(p, 5000) {\n" +
    "          case Ok(PipedBytesEnd) -> {\n" +
    "            ended = true\n" +
    "          }\n" +
    "          case Ok(PipedBytes(_)) -> {\n" +
    "          }\n" +
    "          case _ -> {\n" +
    "            return 11\n" +
    "          }\n" +
    "        }\n" +
    "        reads = reads + 1\n" +
    "      }\n" +
    "      if not ended {\n" +
    "        return 12\n" +
    "      }\n" +
    "      pipedWaitExit(p, 5000)\n" +
    "      pipedClose(p)\n" +
    "    }\n" +
    "  }\n" +
    "  42\n" +
    "}\n"
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 42, "byte-level piped I/O on native")
}

// String.replace lowers to lyric-rt's lyric_string_replace (#6888): ordinal,
// left to right, non-overlapping; an empty search string leaves the input
// unchanged on native (see the runtime's own comment for why).
test "String.replace on native (ASan) (#6888)" {
  val src = "package T\n" + "import Std.Core\n" + "import Std.String as Str\n" + "func main(): Int {\n" +
    "  if \"a,b,,c\".replace(\",\", \";\") != \"a;b;;c\" {\n" +
    "    return 1\n" +
    "  }\n" +
    "  if \"aaaa\".replace(\"aa\", \"b\") != \"bb\" {\n" +
    "    return 2\n" +
    "  }\n" +
    "  if \"aaa\".replace(\"aa\", \"b\") != \"ba\" {\n" +
    "    return 3\n" +
    "  }\n" +
    "  if Str.replace(\"hello\", \"l\", \"\") != \"heo\" {\n" +
    "    return 4\n" +
    "  }\n" +
    "  if \"abc\".replace(\"zz\", \"y\") != \"abc\" {\n" +
    "    return 5\n" +
    "  }\n" +
    "  if \"abc\".replace(\"\", \"y\") != \"abc\" {\n" +
    "    return 6\n" +
    "  }\n" +
    "  42\n" +
    "}\n"
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 42, "String.replace on native")
}

// `format1`-`format4` lower to `Std.String.formatArgs` in the shared middle
// end (#7840), so native formats exactly as dotnet and the JVM do
// (`format_builtin_self_test.l` covers those two).  The program imports
// neither Std.String nor anything that does: the bridge must bundle it.
// A `UInt` or `ULong` argument renders as its unsigned value, as on the other
// targets (#8637).
test "format1-format4 on native (ASan) (#7840)" {
  val src = "package T\n" + "func main(): Int {\n" + "  println(format1(\"a={0}\", 42))\n" +
    "  println(format2(\"{1}{0}{1}\", \"a\", \"b\"))\n" +
    "  println(format3(\"{0}-{1}-{2}\", 1, true, \"x\"))\n" +
    "  println(format4(\"{3}{2}{1}{0}\", 1, 2, 3, 4))\n" +
    "  println(format1(\"{{{0}}} {{0}} }}{{\", 7))\n" +
    "  println(format2(\"{1}\", \"unused\", \"used\"))\n" +
    "  println(format1(\"caf\\u{E9} {0}\", \"ok\"))\n" +
    "  val u: UInt = 4000000000u32\n" +
    "  val w: ULong = 18446744073709551615u64\n" +
    "  println(format2(\"{0}/{1}\", u, w))\n" +
    "  0\n" +
    "}\n"
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 0, "exit code")
  assertEqual(
    r.stdout,
    "a=42\nbab\n1-true-x\n4321\n{7} {0} }{\nused\ncafé ok\n4000000000/18446744073709551615\n",
    "formatted output"
  )
}

test "a generic stdlib function called through an import alias lowers on native (ASan) (#8894)" {
  val src = "package T\n" + "import Std.Core\n" + "import Std.Task as Task\n" + "func work(): Int = 7\n" +
    "func main(): Int {\n" +
    "  match Task.runWithin(5000, work) {\n" +
    "    case Some(v) -> println(toString(v))\n" +
    "    case None -> println(\"none\")\n" +
    "  }\n" +
    "  0\n" +
    "}\n"
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 0, "exit code")
  assertEqual(r.stdout, "7\n", "the result of the aliased call")
}

test "Std.Math IEEE 754 bit casts on native, NaN payloads kept (ASan)" {
  val src = "package T\n" + "import Std.Math\n" + "func main(): Int {\n" + "  var bad = 0\n" +
    "  if floatToBits(1.0f32) != 1065353216 { bad = bad + 1 }\n" +
    "  if floatToBits(-2.5f32) != -1071644672 { bad = bad + 2 }\n" +
    "  if doubleToBits(1.0) != 4607182418800017408i64 { bad = bad + 4 }\n" +
    "  if floatToBits(floatFromBits(2143289635)) != 2143289635 { bad = bad + 8 }\n" +
    "  if doubleToBits(doubleFromBits(9221120237041090851i64)) != 9221120237041090851i64 { bad = bad + 16 }\n" +
    "  if not (doubleFromBits(4614256656552045848i64) == 3.141592653589793) { bad = bad + 32 }\n" +
    "  if not (floatFromBits(1078530011) == 3.1415927f32) { bad = bad + 64 }\n" +
    "  bad\n" +
    "}\n"
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 0, "every bit-cast check holds (the exit code names the failing ones)")
}

test "print takes a String or a scalar and println() writes an empty line on native (#7893, #7912)" {
  val src = "package T\n" + "func main(): Int {\n" + "  print(\"a\")\n" + "  print(42)\n" + "  print(true)\n" +
    "  print(1.5)\n" +
    "  println()\n" +
    "  println(7)\n" +
    "  0\n" +
    "}\n"
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 0, "exit code")
  assertEqual(r.stdout, "a42true1.5\n7\n", "print writes no newline, println() writes one")
}

test "format1 with a placeholder that has no argument panics on native (#7840)" {
  val src = "package T\n" + "func main(): Int {\n" + "  val t = \"{1}\"\n" + "  println(format1(t, 5))\n" + "  42\n" +
    "}\n"
  val r = compileAndRunNative(src)
  assertTrue(r.exitCode != 42 and r.exitCode != 0, "a missing argument must panic, not format")
}

test "Std.Time seams: epoch, monotonic, sleep (ASan)" {
  val src = "package T\n" + "import Std.Time\n" + "func main(): Int {\n" + "  val t0 = nowEpochMillis()\n" +
    "  if t0 < 1500000000000i64 {\n" +
    "    return 1\n" +
    "  }\n" +
    "  val m0 = monotonicNanos()\n" +
    "  sleepMillis(15)\n" +
    "  val m1 = monotonicNanos()\n" +
    "  if m1 - m0 < 10000000i64 {\n" +
    "    return 2\n" +
    "  }\n" +
    "  val t1 = nowEpochMillis()\n" +
    "  if t1 < t0 {\n" +
    "    return 3\n" +
    "  }\n" +
    "  42\n" +
    "}\n"
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 42, "clock seams")
}

test "Std.Uuid seams: v4 generation, formatting, four parse forms (ASan)" {
  val src = "package T\n" + "import Std.Core\n" + "import Std.Uuid\n" + "func main(): Int {\n" +
    "  val a = Uuid.uuidToString(Uuid.newUuid())\n" +
    "  val b = Uuid.uuidToString(Uuid.newUuid())\n" +
    "  if a.length != 36 or b.length != 36 {\n    return 1\n  }\n" +
    "  if a == b {\n    return 2\n  }\n" +
    "  if a.substring(8, 1) != \"-\" or a.substring(13, 1) != \"-\" or a.substring(18, 1) != \"-\" or a.substring(23, 1) != \"-\" {\n    return 3\n  }\n" +
    "  if a.substring(14, 1) != \"4\" {\n    return 4\n  }\n" +
    "  val variant = a.substring(19, 1)\n" +
    "  if variant != \"8\" and variant != \"9\" and variant != \"a\" and variant != \"b\" {\n    return 5\n  }\n" +
    "  if Uuid.uuidToString(nilUuid()) != \"00000000-0000-0000-0000-000000000000\" {\n    return 6\n  }\n" +
    "  match parseUuidOpt(a) {\n" +
    "    case Some(u) -> {\n      if Uuid.uuidToString(u) != a {\n        return 7\n      }\n    }\n" +
    "    case None -> {\n      return 8\n    }\n" +
    "  }\n" +
    "  val d = \"550e8400-e29b-41d4-a716-446655440000\"\n" +
    "  match parseUuidOpt(\"{550E8400-E29B-41D4-A716-446655440000}\") {\n" +
    "    case Some(u2) -> {\n      if Uuid.uuidToString(u2) != d {\n        return 9\n      }\n    }\n" +
    "    case None -> {\n      return 10\n    }\n" +
    "  }\n" +
    "  match parseUuidOpt(\"550e8400e29b41d4a716446655440000\") {\n" +
    "    case Some(u3) -> {\n      if Uuid.uuidToString(u3) != d {\n        return 11\n      }\n    }\n" +
    "    case None -> {\n      return 12\n    }\n" +
    "  }\n" +
    "  match parseUuidOpt(\"(\" + d + \")\") {\n" +
    "    case Some(_) -> {\n    }\n" +
    "    case None -> {\n      return 13\n    }\n" +
    "  }\n" +
    "  match parseUuidOpt(\"not-a-uuid\") {\n" +
    "    case Some(_) -> {\n      return 14\n    }\n" +
    "    case None -> {\n    }\n" +
    "  }\n" +
    "  match parseUuidOpt(\"550e8400-e29b-41d4-a716\") {\n" +
    "    case Some(_) -> {\n      return 15\n    }\n" +
    "    case None -> {\n    }\n" +
    "  }\n" +
    "  match parseUuidOpt(\"{550e8400e29b41d4a716446655440000}\") {\n" +
    "    case Some(_) -> {\n      return 16\n    }\n" +
    "    case None -> {\n    }\n" +
    "  }\n" +
    "  42\n" +
    "}\n"
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 42, "uuid seams")
}

test "Std.Time calendar: civil math, clamping, ISO round-trip (ASan)" {
  val src = "package T\n" + "import Std.Core\n" + "import Std.Time\n" + "func main(): Int {\n" +
    "  if toIsoString(fromEpochMillis(0i64)) != \"1970-01-01T00:00:00Z\" {\n    return 1\n  }\n" +
    "  if toIsoString(fromEpochMillis(1000000000000i64)) != \"2001-09-09T01:46:40Z\" {\n    return 2\n  }\n" +
    "  if toIsoString(fromEpochMillis(0i64 - 86400000i64)) != \"1969-12-31T00:00:00Z\" {\n    return 3\n  }\n" +
    "  if toIsoString(fromEpochMillis(1500i64)) != \"1970-01-01T00:00:01.500Z\" {\n    return 4\n  }\n" +
    "  val jan31Leap = fromEpochSeconds(65664000i64)\n" +
    "  if toIsoString(jan31Leap) != \"1972-01-31T00:00:00Z\" {\n    return 5\n  }\n" +
    "  if toIsoString(addMonths(jan31Leap, 1)) != \"1972-02-29T00:00:00Z\" {\n    return 6\n  }\n" +
    "  if toIsoString(addMonths(fromEpochSeconds(34128000i64), 1)) != \"1971-02-28T00:00:00Z\" {\n    return 7\n  }\n" +
    "  if toIsoString(addMonths(fromEpochSeconds(70848000i64), 0 - 1)) != \"1972-02-29T00:00:00Z\" {\n    return 8\n  }\n" +
    "  if toIsoString(addYears(fromEpochMillis(0i64), 2)) != \"1972-01-01T00:00:00Z\" {\n    return 9\n  }\n" +
    "  if toIsoString(addDays(fromEpochMillis(0i64), 1.5)) != \"1970-01-02T12:00:00Z\" {\n    return 10\n  }\n" +
    "  match parseOptInstant(\"2021-01-01T00:00:00Z\") {\n" +
    "    case Some(p) -> {\n      if toIsoString(p) != \"2021-01-01T00:00:00Z\" {\n        return 11\n      }\n    }\n" +
    "    case None -> {\n      return 12\n    }\n" +
    "  }\n" +
    "  match parseOptInstant(\"2021-06-15T12:34:56.123456789Z\") {\n" +
    "    case Some(p2) -> {\n      if toIsoString(p2) != \"2021-06-15T12:34:56.123456789Z\" {\n        return 13\n      }\n    }\n" +
    "    case None -> {\n      return 14\n    }\n" +
    "  }\n" +
    "  match parseOptInstant(\"2021-02-29T00:00:00Z\") {\n" +
    "    case Some(_) -> {\n      return 15\n    }\n" +
    "    case None -> {\n    }\n" +
    "  }\n" +
    "  match parseOptInstant(\"not-a-date\") {\n" +
    "    case Some(_) -> {\n      return 16\n    }\n" +
    "    case None -> {\n    }\n" +
    "  }\n" +
    "  match parseOptInstant(\"1500-01-01T00:00:00Z\") {\n" +
    "    case Some(_) -> {\n      return 17\n    }\n" +
    "    case None -> {\n    }\n" +
    "  }\n" +
    "  val hi = fromEpochMillis(9223372036854i64)\n" +
    "  match parseOptInstant(toIsoString(hi)) {\n" +
    "    case Some(ph) -> {\n      if not instantEquals(ph, hi) {\n        return 22\n      }\n    }\n" +
    "    case None -> {\n      return 23\n    }\n" +
    "  }\n" +
    "  val lo = fromEpochMillis(0i64 - 9223372036854i64)\n" +
    "  match parseOptInstant(toIsoString(lo)) {\n" +
    "    case Some(pl) -> {\n      if not instantEquals(pl, lo) {\n        return 24\n      }\n    }\n" +
    "    case None -> {\n      return 25\n    }\n" +
    "  }\n" +
    "  if not instantEquals(addMonths(hi, 0), hi) {\n    return 26\n  }\n" +
    "  match parseOptInstant(\"2262-04-12T00:00:00Z\") {\n" +
    "    case Some(_) -> {\n      return 27\n    }\n" +
    "    case None -> {\n    }\n" +
    "  }\n" +
    "  match parseOptInstant(\"1677-09-20T00:00:00Z\") {\n" +
    "    case Some(_) -> {\n      return 28\n    }\n" +
    "    case None -> {\n    }\n" +
    "  }\n" +
    "  if totalMillis(hours(1.5)) != 5400000.0 {\n    return 18\n  }\n" +
    "  if totalSeconds(since(plus(fromEpochMillis(0i64), seconds(90.0)), fromEpochMillis(0i64))) != 90.0 {\n    return 19\n  }\n" +
    "  if not instantBefore(fromEpochMillis(0i64), fromEpochMillis(1i64)) {\n    return 20\n  }\n" +
    "  if not instantAfter(now(), fromEpochMillis(1500000000000i64)) {\n    return 21\n  }\n" +
    "  42\n" +
    "}\n"
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 42, "time calendar seams")
}

// Instant arithmetic that would leave the i64-nanos window panics on
// native (#5213, #5216, #5217) — the analog of the managed twins'
// out-of-range exceptions.  A panic aborts the process, so each
// scenario is its own program: a successful (silently wrapped) run
// would exit 42 and fail the assertion; the expected abort exits
// non-zero.
test "Std.Time out-of-range calendar arithmetic panics on native (#5213)" {
  val src = "package T\n" + "import Std.Core\n" + "import Std.Time\n" + "func main(): Int {\n" +
    "  val t = addYears(fromEpochMillis(0i64), 100000)\n" +
    "  if instantAfter(t, fromEpochMillis(0i64)) {\n    42\n  } else {\n    42\n  }\n" +
    "}\n"
  val r = compileAndRunNative(src)
  assertTrue(r.exitCode != 42 and r.exitCode != 0, "a wrapped-instead-of-panicked result would exit 42")
}

test "Std.Time epoch conversion past the nanos window panics on native (#5216)" {
  // A year-296726 millisecond timestamp: n * 1e6 wraps i64 without the
  // bounds check.
  val src = "package T\n" + "import Std.Core\n" + "import Std.Time\n" + "func main(): Int {\n" +
    "  val t = fromEpochMillis(9300000000000000i64)\n" +
    "  if instantAfter(t, fromEpochMillis(0i64)) {\n    42\n  } else {\n    42\n  }\n" +
    "}\n"
  val r = compileAndRunNative(src)
  assertTrue(r.exitCode != 42 and r.exitCode != 0, "a wrapped epoch conversion would exit 42")
}

test "Std.Time since() across the full window panics instead of wrapping (#5216)" {
  // Both instants are individually representable, but their difference
  // (~584 years of nanos, doubled) overflows the Duration.
  val src = "package T\n" + "import Std.Core\n" + "import Std.Time\n" + "func main(): Int {\n" +
    "  val a = fromEpochMillis(9223372036854i64)\n" +
    "  val b = fromEpochMillis(0i64 - 9223372036854i64)\n" +
    "  val d = since(a, b)\n" +
    "  if totalMillis(d) > 0.0 {\n    42\n  } else {\n    42\n  }\n" +
    "}\n"
  val r = compileAndRunNative(src)
  assertTrue(r.exitCode != 42 and r.exitCode != 0, "a wrapped since() would exit 42")
}

test "Std.Time addMonths with an extreme month delta panics, not Int-wraps (#5217)" {
  val src = "package T\n" + "import Std.Core\n" + "import Std.Time\n" + "func main(): Int {\n" +
    "  val t = addMonths(fromEpochMillis(0i64), 2147483647)\n" +
    "  if instantAfter(t, fromEpochMillis(0i64)) {\n    42\n  } else {\n    42\n  }\n" +
    "}\n"
  val r = compileAndRunNative(src)
  assertTrue(r.exitCode != 42 and r.exitCode != 0, "an Int-wrapped month index would exit 42")
}

// The adversarial #5218 case: 357913941 years pre-multiplied by 12 in
// Int32 wraps to exactly -4 months, i.e. a VALID-looking Instant four
// months before the epoch — the one shape the recomposed-year window
// check alone cannot catch.  With the Long widening it panics instead.
test "Std.Time addMonths reconstruction check catches edge-year overflow (#5235)" {
  // addMonths from the upper-boundary instant (2262-04-11) by one
  // month recomposes to 2262-05-11 — INSIDE the coarse 1677..2262
  // year filter, so only addMonthsLong's exact reconstruction check
  // (the wrapped total lands on a different day) can reject it.
  val src = "package T\n" + "import Std.Core\n" + "import Std.Time\n" + "func main(): Int {\n" +
    "  val hi = fromEpochMillis(9223372036854i64)\n" +
    "  val t = addMonths(hi, 1)\n" +
    "  if instantAfter(t, hi) {\n    42\n  } else {\n    42\n  }\n" +
    "}\n"
  val r = compileAndRunNative(src)
  assertTrue(r.exitCode != 42 and r.exitCode != 0, "a wrapped edge-year recomposition would exit 42")
}

test "Std.Time negative addDays past the window panics via the checked add (#5231)" {
  // Exercises checkedAddNanos' NEGATIVE overflow branch end-to-end:
  // the lower-boundary instant minus ~100000 days wraps positive
  // without the check.
  val src = "package T\n" + "import Std.Core\n" + "import Std.Time\n" + "func main(): Int {\n" +
    "  val lo = fromEpochMillis(0i64 - 9223372036854i64)\n" +
    "  val t = addDays(lo, 0.0 - 100000.0)\n" +
    "  if instantBefore(t, lo) {\n    42\n  } else {\n    42\n  }\n" +
    "}\n"
  val r = compileAndRunNative(src)
  assertTrue(r.exitCode != 42 and r.exitCode != 0, "a wrapped negative addDays would exit 42")
}

test "Std.Time duration constructor past the nanos window panics, not UB (#5221)" {
  // llround(3) of an out-of-range double is C-standard undefined
  // behavior; the bounds check must turn it into a controlled panic.
  val src = "package T\n" + "import Std.Core\n" + "import Std.Time\n" + "func main(): Int {\n" +
    "  val d = hours(100000000000000000000.0)\n" +
    "  if totalMillis(d) > 0.0 {\n    42\n  } else {\n    42\n  }\n" +
    "}\n"
  val r = compileAndRunNative(src)
  assertTrue(r.exitCode != 42 and r.exitCode != 0, "an unchecked llround would exit 42 (or worse)")
}

test "Std.Time addYears cannot Int-wrap its year-to-month conversion (#5218)" {
  val src = "package T\n" + "import Std.Core\n" + "import Std.Time\n" + "func main(): Int {\n" +
    "  val t = addYears(fromEpochMillis(0i64), 357913941)\n" +
    "  if instantAfter(t, fromEpochMillis(0i64)) {\n    42\n  } else {\n    42\n  }\n" +
    "}\n"
  val r = compileAndRunNative(src)
  assertTrue(r.exitCode != 42 and r.exitCode != 0, "a wrapped year-to-month conversion would exit 42")
}

test "Result[Unit, E] payloads and diverging value-if branches (ASan)" {
  val src = "package T\n" + "import Std.Core\n" + "func mk(flag: Int): Result[Unit, String] {\n" + "  if flag == 0 {\n" +
    "    Ok(value = ())\n" +
    "  } else {\n" +
    "    Err(error = \"boom\")\n" +
    "  }\n" +
    "}\n" +
    "func pick(flag: Int): String {\n" +
    "  if flag == 1 {\n" +
    "    \"chosen\"\n" +
    "  } else {\n" +
    "    panic(\"diverging branch must not run\")\n" +
    "  }\n" +
    "}\n" +
    "func main(): Int {\n" +
    "  var score = 0\n" +
    "  match mk(0) {\n" +
    "    case Ok(_) -> {\n" +
    "      score = score + 1\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "      score = score + 100\n" +
    "    }\n" +
    "  }\n" +
    "  match mk(1) {\n" +
    "    case Ok(_) -> {\n" +
    "      score = score + 100\n" +
    "    }\n" +
    "    case Err(msg) -> {\n" +
    "      if msg == \"boom\" {\n" +
    "        score = score + 2\n" +
    "      }\n" +
    "    }\n" +
    "  }\n" +
    "  if pick(1) == \"chosen\" {\n" +
    "    score = score + 39\n" +
    "  }\n" +
    "  score\n" +
    "}\n"
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 42, "Unit payloads + diverging branches: 1+2+39")
}

test "slice[T] via the list repr: bytes round-trip, listFiles, args (ASan)" {
  val src = "package T\n" + "\n" + "import Std.Core\n" + "import Std.Errors\n" + "import Std.Collections\n" +
    "import Std.File\n" +
    "import Std.Environment\n" +
    "\n" +
    "func main(): Int {\n" +
    "  val base = \"" +
    tempBase() +
    "/lyric-n5s\"\n" +
    "  match createDir(base) {\n" +
    "    case Ok(_) -> {\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "      return 1\n" +
    "    }\n" +
    "  }\n" +
    "  val path = base + \"/bytes.bin\"\n" +
    "  val payload: List[Byte] = newList()\n" +
    "  payload.add(104u8)\n" +
    "  payload.add(0u8)\n" +
    "  payload.add(105u8)\n" +
    "  match writeBytes(path, payload.toArray()) {\n" +
    "    case Ok(_) -> {\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "      return 2\n" +
    "    }\n" +
    "  }\n" +
    "  var total = 0\n" +
    "  match readBytes(path) {\n" +
    "    case Ok(got) -> {\n" +
    "      if got.length != 3 {\n" +
    "        return 3\n" +
    "      }\n" +
    "      for b in got {\n" +
    "        total = total + b.toInt()\n" +
    "      }\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "      return 4\n" +
    "    }\n" +
    "  }\n" +
    "  if total != 209 {\n" +
    "    return 5\n" +
    "  }\n" +
    "  var seen = 0\n" +
    "  match listFiles(base) {\n" +
    "    case Ok(files) -> {\n" +
    "      for f in files {\n" +
    "        if f == path {\n" +
    "          seen = seen + 1\n" +
    "        }\n" +
    "        val n = f.length\n" +
    "        if n < 1 {\n" +
    "          return 6\n" +
    "        }\n" +
    "      }\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "      return 7\n" +
    "    }\n" +
    "  }\n" +
    "  if seen != 1 {\n" +
    "    return 8\n" +
    "  }\n" +
    "  val argv = args()\n" +
    "  if argv.length < 1 {\n" +
    "    return 9\n" +
    "  }\n" +
    "  val a0 = argv[0]\n" +
    "  if a0.length < 1 {\n" +
    "    return 10\n" +
    "  }\n" +
    "  match deleteFile(path) {\n" +
    "    case Ok(_) -> {\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "      return 11\n" +
    "    }\n" +
    "  }\n" +
    "  match deleteDirRecursive(base) {\n" +
    "    case Ok(_) -> {\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "      return 12\n" +
    "    }\n" +
    "  }\n" +
    "  if dirExists(base) {\n" +
    "    return 13\n" +
    "  }\n" +
    "  42\n" +
    "}\n"
  val r = compileAndRunNativeWithExeName(src, true)
  assertEqualInt(r.exitCode, 42, "slice seams: bytes + enumeration + args")
}

test "toArray snapshot + listFilesRecursive on native (ASan)" {
  val src = "package T\n" + "\n" + "import Std.Core\n" + "import Std.Errors\n" + "import Std.Collections\n" +
    "import Std.File\n" +
    "\n" +
    "func main(): Int {\n" +
    "  val base = \"" +
    tempBase() +
    "/lyric-n5s2\"\n" +
    "  val nested = base + \"/inner\"\n" +
    "  match createDir(nested) {\n" +
    "    case Ok(_) -> {\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "      return 1\n" +
    "    }\n" +
    "  }\n" +
    "  match writeText(base + \"/a.txt\", \"A\") {\n" +
    "    case Ok(_) -> {\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "      return 2\n" +
    "    }\n" +
    "  }\n" +
    "  match writeText(nested + \"/b.txt\", \"B\") {\n" +
    "    case Ok(_) -> {\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "      return 3\n" +
    "    }\n" +
    "  }\n" +
    "  var found = 0\n" +
    "  match listFilesRecursive(base) {\n" +
    "    case Ok(all) -> {\n" +
    "      for f in all {\n" +
    "        found = found + 1\n" +
    "        val n = f.length\n" +
    "        if n < 1 {\n" +
    "          return 4\n" +
    "        }\n" +
    "      }\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "      return 5\n" +
    "    }\n" +
    "  }\n" +
    "  if found != 2 {\n" +
    "    return 6\n" +
    "  }\n" +
    "  var dcount = 0\n" +
    "  var sawInner = false\n" +
    "  match listDirs(base) {\n" +
    "    case Ok(dirs) -> {\n" +
    "      for d in dirs {\n" +
    "        dcount = dcount + 1\n" +
    "        if d == nested {\n" +
    "          sawInner = true\n" +
    "        }\n" +
    "      }\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "      return 11\n" +
    "    }\n" +
    "  }\n" +
    "  if dcount != 1 or not sawInner {\n" +
    "    return 12\n" +
    "  }\n" +
    "  val xs: List[Int] = newList()\n" +
    "  xs.add(20)\n" +
    "  xs.add(22)\n" +
    "  val snap = xs.toArray()\n" +
    "  xs.set(0, 999)\n" +
    "  var sum = 0\n" +
    "  for v in snap {\n" +
    "    sum = sum + v\n" +
    "  }\n" +
    "  if sum != 42 {\n" +
    "    return 7\n" +
    "  }\n" +
    "  match deleteDirRecursive(base) {\n" +
    "    case Ok(_) -> {\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "      return 8\n" +
    "    }\n" +
    "  }\n" +
    "  if dirExists(base) or fileExists(base + \"/a.txt\") {\n" +
    "    return 9\n" +
    "  }\n" +
    "  match deleteDirRecursive(base) {\n" +
    "    case Ok(_) -> {\n" +
    "      return 10\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "    }\n" +
    "  }\n" +
    "  42\n" +
    "}\n"
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 42, "toArray snapshot + recursive traversal + cleanup")
}

test "recursive delete does not traverse a directory symlink (#4833, ASan)" {
  val src = "package T\n" + "\n" + "import Std.Core\n" + "import Std.Collections\n" + "import Std.Errors\n" +
    "import Std.File\n" +
    "import Std.Process\n" +
    "\n" +
    "func main(): Int {\n" +
    "  val outside = \"" +
    tempBase() +
    "/lyric-n5s-outside\"\n" +
    "  val tree = \"" +
    tempBase() +
    "/lyric-n5s-tree\"\n" +
    "  val _c1 = deleteDirRecursive(outside)\n" +
    "  val _c2 = deleteDirRecursive(tree)\n" +
    "  match createDir(outside) {\n" +
    "    case Ok(_) -> {\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "      return 1\n" +
    "    }\n" +
    "  }\n" +
    "  match writeText(outside + \"/keep.txt\", \"KEEP\") {\n" +
    "    case Ok(_) -> {\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "      return 2\n" +
    "    }\n" +
    "  }\n" +
    "  match createDir(tree) {\n" +
    "    case Ok(_) -> {\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "      return 3\n" +
    "    }\n" +
    "  }\n" +
    "  match writeText(tree + \"/inner.txt\", \"I\") {\n" +
    "    case Ok(_) -> {\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "      return 4\n" +
    "    }\n" +
    "  }\n" +
    "  val argv: List[String] = newList()\n" +
    "  argv.add(\"-s\")\n" +
    "  argv.add(outside)\n" +
    "  argv.add(tree + \"/link\")\n" +
    "  match runCapture(\"ln\", argv, 5000) {\n" +
    "    case Ok(res) -> {\n" +
    "      if res.exitCode != 0 {\n" +
    "        return 5\n" +
    "      }\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "      return 6\n" +
    "    }\n" +
    "  }\n" +
    "  match deleteDirRecursive(tree) {\n" +
    "    case Ok(_) -> {\n" +
    "    }\n" +
    "    case Err(_) -> {\n" +
    "      return 7\n" +
    "    }\n" +
    "  }\n" +
    "  if dirExists(tree) {\n" +
    "    return 8\n" +
    "  }\n" +
    "  if not dirExists(outside) {\n" +
    "    return 9\n" +
    "  }\n" +
    "  if not fileExists(outside + \"/keep.txt\") {\n" +
    "    return 10\n" +
    "  }\n" +
    "  val _c3 = deleteDirRecursive(outside)\n" +
    "  42\n" +
    "}\n"
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 42, "directory symlink is unlinked, not traversed")
}

test "Std.Char native kernel: code-point bridge, ASCII classification, case conversion, and Hpack Huffman round-trip (ASan) (#6811)" {
  val src = "package T\n" + "import Std.Core\n" + "import Std.Collections\n" + "import Std.Char\n" +
    "import Std.HttpEngine.Hpack\n" +
    "func main(): Int {\n" +
    "  if toInt('A') != 65 {\n    return 1\n  }\n" +
    "  if fromInt(97) != 'a' {\n    return 2\n  }\n" +
    "  if not isLetter('Q') {\n    return 3\n  }\n" +
    "  if isLetter('5') {\n    return 4\n  }\n" +
    "  if not isDigit('7') {\n    return 5\n  }\n" +
    "  if isDigit('x') {\n    return 6\n  }\n" +
    "  if not isLetterOrDigit('9') {\n    return 7\n  }\n" +
    "  if isLetterOrDigit('!') {\n    return 8\n  }\n" +
    "  if not isUpper('Z') {\n    return 9\n  }\n" +
    "  if isUpper('z') {\n    return 10\n  }\n" +
    "  if not isLower('m') {\n    return 11\n  }\n" +
    "  if isLower('M') {\n    return 12\n  }\n" +
    "  if not isPunctuation('!') {\n    return 13\n  }\n" +
    "  if not isPunctuation('_') {\n    return 14\n  }\n" +
    "  if isPunctuation('|') {\n    return 15\n  }\n" +
    "  if isPunctuation('+') {\n    return 16\n  }\n" +
    "  if isPunctuation('$') {\n    return 17\n  }\n" +
    "  if not isControl(fromInt(9)) {\n    return 18\n  }\n" +
    "  if isControl('a') {\n    return 19\n  }\n" +
    "  if toUpper('q') != 'Q' {\n    return 20\n  }\n" +
    "  if toLower('Q') != 'q' {\n    return 21\n  }\n" +
    "  if toUpper('9') != '9' {\n    return 22\n  }\n" +
    "  if toLower('9') != '9' {\n    return 23\n  }\n" +
    "  val bytes: List[Byte] = newList()\n" +
    "  bytes.add(104.toByte())\n" +
    "  bytes.add(101.toByte())\n" +
    "  bytes.add(108.toByte())\n" +
    "  bytes.add(108.toByte())\n" +
    "  bytes.add(111.toByte())\n" +
    "  val octets = bytes.toArray()\n" +
    "  val encoded = huffmanEncode(octets)\n" +
    "  if encoded.length != 4 {\n    return 24\n  }\n" +
    "  match huffmanDecode(encoded) {\n" +
    "    case Ok(decoded) -> {\n" +
    "      if octetsToString(decoded) != \"hello\" {\n        return 25\n      }\n" +
    "    }\n" +
    "    case Err(_) -> {\n      return 26\n    }\n" +
    "  }\n" +
    "  42\n" +
    "}\n"
  val r = compileAndRunNative(src)
  assertEqualInt(
    r.exitCode,
    42,
    "Std.Char native kernel (code-point bridge + ASCII classification/case conversion) and Hpack's Huffman codec (its consumer) both work on --target native"
  )
}

test "Native List/Map/array indexed assignment: AssEq and all compound forms (#6811/#6951)" {
  val src = "package T\n" + "import Std.Core\n" + "import Std.Collections\n" + "func main(): Int {\n" +
    "  var xs: array[3, Int] = [10, 20, 30]\n" +
    "  xs[1] = 99\n" +
    "  if xs[1] != 99 {\n    return 1\n  }\n" +
    "  val ys: List[Int] = newList()\n" +
    "  ys.add(5)\n" +
    "  ys.add(20)\n" +
    "  ys.add(100)\n" +
    "  ys.add(7)\n" +
    "  ys.add(9)\n" +
    "  ys[0] += 3\n" +
    "  if ys[0] != 8 {\n    return 2\n  }\n" +
    "  ys[1] -= 4\n" +
    "  if ys[1] != 16 {\n    return 3\n  }\n" +
    "  ys[2] *= 2\n" +
    "  if ys[2] != 200 {\n    return 4\n  }\n" +
    "  ys[3] /= 2\n" +
    "  if ys[3] != 3 {\n    return 5\n  }\n" +
    "  ys[4] %= 4\n" +
    "  if ys[4] != 1 {\n    return 6\n  }\n" +
    "  val ss: List[String] = newList()\n" +
    "  ss.add(\"foo\")\n" +
    "  ss[0] += \"bar\"\n" +
    "  if ss[0] != \"foobar\" {\n    return 7\n  }\n" +
    "  val m: Map[String, Int] = newMap()\n" +
    "  m.add(\"a\", 1)\n" +
    "  m[\"a\"] = 42\n" +
    "  if m[\"a\"] != 42 {\n    return 8\n  }\n" +
    "  m[\"a\"] += 8\n" +
    "  if m[\"a\"] != 50 {\n    return 9\n  }\n" +
    "  m[\"a\"] -= 20\n" +
    "  if m[\"a\"] != 30 {\n    return 10\n  }\n" +
    "  m[\"a\"] *= 2\n" +
    "  if m[\"a\"] != 60 {\n    return 11\n  }\n" +
    "  m[\"a\"] /= 3\n" +
    "  if m[\"a\"] != 20 {\n    return 12\n  }\n" +
    "  m[\"a\"] %= 7\n" +
    "  if m[\"a\"] != 6 {\n    return 13\n  }\n" +
    "  val sm: Map[String, String] = newMap()\n" +
    "  sm.add(\"k\", \"hello\")\n" +
    "  sm[\"k\"] += \" world\"\n" +
    "  if sm[\"k\"] != \"hello world\" {\n    return 14\n  }\n" +
    "  42\n" +
    "}\n"
  val r = compileAndRunNative(src)
  assertEqualInt(
    r.exitCode,
    42,
    "array[3, Int]/List[Int]/List[String]/Map[String, Int]/Map[String, String] all support AssEq and every compound AssignOp form on --target native"
  )
}

test "Native Map indexed compound assignment against a missing key panics, not a silent insert (#6951)" {
  val src = "package T\n" + "import Std.Core\n" + "import Std.Collections\n" + "func main(): Int {\n" +
    "  val m: Map[String, Int] = newMap()\n" +
    "  m[\"missing\"] += 1\n" +
    "  42\n" +
    "}\n"
  val r = compileAndRunNative(src)
  assertTrue(
    r.exitCode != 42 and r.exitCode != 0,
    "a compound assign against an absent map key must panic, not silently succeed"
  )
}

// A record method and a dot-named function of the same name and different
// arity: each call runs the one the type checker resolved (#8098).  (A bare
// call to a sibling method inside a record method does not lower on this
// target at all yet, whatever the callee.)
test "Native record method beside a dot-named function of another arity (#8098)" {
  val src = "package T\n" + "import Std.Core\n" + "record Od {\n  n: Int\n" +
    "  func m(self: in Od, x: in Int): Int {\n    60 + x\n  }\n}\n" +
    "func Od.m(o: in Od, x: in Int, y: in Int): Int {\n  70 + x + y\n}\n" +
    "record Oe {\n  n: Int\n" +
    "  func m(self: in Oe, x: in Int, y: in Int): Int {\n    80 + x + y\n  }\n}\n" +
    "func Oe.m(o: in Oe, x: in Int): Int {\n  90 + x\n}\n" +
    "func main(): Int {\n" +
    "  val d = Od(n = 0)\n" +
    "  if d.m(1) != 61 {\n    return 1\n  }\n" +
    "  if d.m(1, 2) != 73 {\n    return 2\n  }\n" +
    "  val e = Oe(n = 0)\n" +
    "  if e.m(1) != 91 {\n    return 4\n  }\n" +
    "  if e.m(1, 2) != 83 {\n    return 5\n  }\n" +
    "  42\n" +
    "}\n"
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 42, "each call runs the method the checker resolved")
}

// An interface a bundled stdlib package declares (`Std.Log.Logger`) is a type
// the user's program can implement and call through; before the bridge
// collected bundled interfaces this was "type 'Logger' is not yet supported".
test "Native: a user impl of a bundled stdlib interface dispatches through its vtable (ASan)" {
  val src = r#"package T
import Std.Core
import Std.Log

record CountingLogger {
  seen: Int
}

impl Logger for CountingLogger {
  func log(level: in LogLevel, msg: in String, fields: in slice[LogField]): Unit {
    println(msg)
  }
}

func emit(l: in Logger): Unit {
  val none: slice[LogField] = []
  l.log(Info, "via-vtable", none)
}

func main(): Int {
  emit(CountingLogger(seen = 0))
  42
}
"#
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 42, "the program ran to completion")
  assertTrue(Str.contains(r.stdout, "via-vtable"), "the impl's method ran: " + r.stdout)
}

// A bundled package's own impl (`Std.Http`'s `HttpClientImpl`) is lowered once
// reachable code constructs its record, and is absent otherwise.  An invalid
// URL fails before any I/O, so the call needs no network.
test "Native: Std.Http's client interface dispatches to the bundled impl without network (ASan)" {
  val src = r#"package T
import Std.Core
import Std.Http
import Std.Errors

async func probe(): Int {
  val c = defaultClient()
  match await c.get("") {
    case Ok(_) -> 1
    case Err(InvalidUrl(_)) -> 42
    case Err(_) -> 2
  }
}

func main(): Int {
  probe()
}
"#
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 42, "defaultClient().get on an invalid URL is InvalidUrl through the interface")
}

// #8376: the bundled impl is reached when the constructing function is called
// through an import alias or a fully qualified path, not only a bare name.
test "Native: Std.Http's client impl is reached through an import alias (ASan)" {
  val src = r#"package T
import Std.Core
import Std.Http as H

async func viaAlias(): Int {
  val c = H.defaultClient()
  match await c.get("") {
    case Ok(_) -> 100
    case Err(_) -> 20
  }
}

async func viaAliasBuilder(): Int {
  val c = H.HttpClientBuilder.new().withNoRedirects().build()
  match await c.get("") {
    case Ok(_) -> 100
    case Err(_) -> 22
  }
}

func main(): Int {
  viaAlias() + viaAliasBuilder()
}
"#
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 42, "both aliased constructions dispatch get through the bundled impl")
}

test "Native: Std.Http's client impl is reached through a fully qualified constructor call (ASan)" {
  val src = r#"package T
import Std.Core
import Std.Http

async func probe(): Int {
  val c = Std.Http.clientNoRedirects()
  match await c.get("") {
    case Ok(_) -> 1
    case Err(_) -> 42
  }
}

func main(): Int {
  probe()
}
"#
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 42, "a qualified construction dispatches get through the bundled impl")
}

test "Native: importing Std.Http without constructing a client does not lower the client impl (ASan)" {
  val src = r#"package T
import Std.Core
import Std.Http

func main(): Int {
  if isHttpUrlShape("http://example.com") {
    42
  } else {
    1
  }
}
"#
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 42, "a program that never builds a client still compiles and runs")
}

// `Std.Stream`'s interfaces take a `Nat` bound; `Nat` lowers as the `Long` it is
// a subtype of, so a user impl of a bundled stream interface compiles and
// dispatches, and `.toNat()` builds the argument (#8366).
test "Native: a user impl of Std.Stream.TextReader (a Nat parameter) dispatches (ASan)" {
  val src = r#"package T
import Std.Core
import Std.Errors
import Std.Stream

record Src {
  n: Int
}

impl TextReader for Src {
  func readLine(): Result[Option[String], IOError] {
    Ok(value = Some(value = "line"))
  }
  func readToEnd(maxChars: in Nat): Result[String, IOError] {
    if maxChars == 10.toNat() {
      Ok(value = "abcdef")
    } else {
      Ok(value = "x")
    }
  }
}

func pull(r: in TextReader): Int {
  val line = match r.readLine() {
    case Ok(Some(s)) -> s.length
    case Ok(None) -> 1
    case Err(_) -> 2
  }
  val rest = match r.readToEnd(10.toNat()) {
    case Ok(s) -> s.length
    case Err(_) -> 100
  }
  line + rest
}

func main(): Int {
  pull(Src(n = 0)) + 32
}
"#
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 42, "readLine and readToEnd(10.toNat()) through the vtable returned 4 + 6 characters")
}

// `.toNat()` (#8366) from every receiver the checker accepts: a `Double` is
// truncated toward zero first, so -0.5 is the Nat 0.
test "Native: toNat converts Byte, Int, Long, Char, Double and Float receivers (ASan)" {
  val src = r#"package T
import Std.Core

func main(): Int {
  val b: Byte = 200.toByte()
  val c: Char = 'A'
  val f: Float = 2.75.toFloat()
  val ok = b.toNat() == 200.toNat() and
    7.toNat() == 7i64.toNat() and
    5000000000i64.toNat().toString() == "5000000000" and
    c.toNat() == 65.toNat() and
    (0.0 - 0.5).toNat() == 0.toNat() and
    3.9.toNat() == 3.toNat() and
    f.toNat() == 2.toNat() and
    0.toNat() == 0i64.toNat()
  if ok { 42 } else { 1 }
}
"#
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 42, "each conversion produced the expected Nat")
}

// #9345: a `UInt` above the signed range is a valid `Nat`; the conversion zero-extends rather than reading it as negative.
test "Native: toNat zero-extends a UInt above the signed range and a ULong within it (ASan)" {
  val src = r#"package T
import Std.Core

func main(): Int {
  val u: UInt = 3000000000u32
  val big: UInt = 4294967295u32
  val l: ULong = 9000000000000000000u64
  val ok = u.toNat().toString() == "3000000000" and
    big.toNat().toString() == "4294967295" and
    l.toNat().toString() == "9000000000000000000"
  if ok { 42 } else { 1 }
}
"#
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 42, "each unsigned value converted to its own Nat")
}

// #9186: the methods of a generic record are instantiated per argument type, and `Char`, `Int` and `UInt` share one layout, so
// the instance of `Box[Char].label` must not serve `Box[Int].label`.
test "Native: a generic record's method at Char, Int and UInt arguments renders each as its own type (ASan)" {
  val src = r#"package T
import Std.Core

record Box[T] {
  value: T
  func label(self: in Box[T]): String { "<" + toString(self.value) + ">" }
}

func main(): Int {
  val ok = Box(value = 'x').label() == "<x>" and
    Box(value = 70).label() == "<70>" and
    Box(value = 3000000000u32).label() == "<3000000000>" and
    Box(value = -1).label() == "<-1>"
  if ok { 42 } else { 1 }
}
"#
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 42, "each instance rendered its own argument type")
}

func assertToNatPanics(expr: in String, what: in String): Unit {
  val src = "package T\nimport Std.Core\n\nfunc main(): Int {\n  val n: Nat = " + expr + "\n  42\n}\n"
  val r = compileAndRunNative(src)
  assertTrue(r.exitCode != 42 and r.exitCode != 0, what + ": a negative toNat must not return")
  assertTrue(Str.contains(r.stderr, "toNat: value must be non-negative"), what + ": the panic names the toNat range")
}

test "Native: toNat panics on a negative Int, Long or Double and on NaN (ASan)" {
  assertToNatPanics("(0 - 5).toNat()", "Int")
  assertToNatPanics("(0i64 - 1i64).toNat()", "Long")
  assertToNatPanics("(0.0 - 1.0).toNat()", "Double")
  assertToNatPanics("(0.0 / 0.0).toNat()", "NaN")
  assertToNatPanics("(18446744073709551615u64).toNat()", "ULong above the Nat range")
}

// #8363: an unannotated binding whose branches mix a constructed case and a
// bare generic case (`None`) takes the bare case's type from its sibling, in
// either order, through `else if` chains and `match` arms, guarded or not.
test "Native: a bare None beside Some in an unannotated if or match binding (ASan)" {
  val src = r#"package T
import Std.Core

func pick(c: in Bool, k: in Int): Int {
  val a = if c { Some(value = "x") } else { None }
  val b = if c { None } else { Some(value = 5) }
  val d = if k == 0 { None } else if k == 1 { Some(value = 1) } else { None }
  val e = match k {
    case 0 -> None
    case 1 -> Some(value = "one")
    case _ -> None
  }
  val h = match k {
    case n if n > 5 -> None
    case n if n == 1 -> Some(value = n * 10000)
    case _ -> None
  }
  val g = if c {
    None
  } else {
    val t = k + 1
    Some(value = t)
  }
  val sa = match a { case Some(s) -> s.length; case None -> 0 }
  val sb = match b { case Some(n) -> n; case None -> 0 }
  val sd = match d { case Some(n) -> n * 10; case None -> 0 }
  val se = match e { case Some(s) -> s.length * 100; case None -> 0 }
  val sg = match g { case Some(n) -> n * 1000; case None -> 0 }
  val sh = match h { case Some(n) -> n; case None -> 0 }
  sa + sb + sd + se + sg + sh
}

func main(): Int {
  // c = true,  k = 1: a = 1, b = 0, d = 10, e = 300, g = 0,    h = 10000 -> 10311
  // c = false, k = 1: a = 0, b = 5, d = 10, e = 300, g = 2000, h = 10000 -> 12315
  // c = false, k = 0: a = 0, b = 5, d = 0,  e = 0,   g = 1000, h = 0     -> 1005
  // c = false, k = 9: a = 0, b = 5, d = 0,  e = 0,   g = 10000, h = 0    -> 10005
  if pick(true, 1) == 10311 and pick(false, 1) == 12315 and pick(false, 0) == 1005 and pick(false, 9) == 10005 {
    42
  } else {
    1
  }
}
"#
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 42, "every binding took its sibling branch's Option type")
}

// #8375: an out-of-range `Double` or `Float` conversion saturates and NaN
// gives 0, as on .NET and the JVM; a plain `fptosi` was poison there.
test "Native: Double and Float conversions saturate out of range, NaN gives 0 (ASan)" {
  val src = r#"package T
import Std.Core

func main(): Int {
  val big = 1e300
  val small = 0.0 - 1e300
  val inf = 1.0 / 0.0
  val nan = 0.0 / 0.0
  val f: Float = 1e30.toFloat()
  val ok = big.toLong() == 9223372036854775807i64 and
    small.toLong() == 0i64 - 9223372036854775807i64 - 1i64 and
    inf.toLong() == 9223372036854775807i64 and
    nan.toLong() == 0i64 and
    3e9.toInt() == 2147483647 and
    (0.0 - 3e9).toInt() == 0 - 2147483647 - 1 and
    nan.toInt() == 0 and
    big.toByte().toInt() == 255 and
    nan.toByte().toInt() == 0 and
    f.toInt() == 2147483647 and
    f.toLong() == 9223372036854775807i64 and
    big.toNat().toString() == "9223372036854775807"
  if ok { 42 } else { 1 }
}
"#
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 42, "every out-of-range conversion saturated")
}

// #8256: `Option` and `Result` are an implicit prelude; a single-file program
// that never imports `Std.Core` still builds on native, as on the managed
// targets.  #8014: `o == None` and `None == o` take the other operand's type.
test "Native: Option and Result without import Std.Core, and o == None (ASan)" {
  val src = r#"package T

func half(n: Int): Result[Int, String] {
  if n % 2 == 0 { Ok(value = n / 2) } else { Err(error = "odd") }
}

func main(): Int {
  val o: Option[Int] = Some(value = 1)
  val none: Option[String] = None
  var code = 0
  if o == None { code = code + 100 }
  if None == none { code = code + 1 }
  if o != None { code = code + 2 }
  match half(8) {
    case Ok(v) -> { code = code + v }
    case Err(_) -> { code = code + 50 }
  }
  code
}
"#
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 7, "1 + 2 + 4: None == none, o != None, half(8) = 4")
}

// #7984: a bundled `Std.*` package that calls `format2` reaches native
// codegen as `Std.String.formatArgs`, and links `Std.String` in even when no
// other package imports it.  The probe package is added to the stdlib file
// list, so it is bundled the way a real `Std.*` package is.
test "Native: formatN inside a bundled Std package is lowered (ASan)" {
  val stdlib = findStdlibSourcesNative()
  stdlib.add(
    NativeStdlibFile(
      path = "std/fmtprobe.l",
      source = "package Std.FmtProbe\n" + "pub func greet(n: in Int): String {\n" +
        "  format2(\"{0} and {1}\", n, \"x\")\n" +
        "}\n"
    )
  )
  val dir = Path.join(tempBase(), "lyric-llvm-stdlib-selftest")
  val _ = File.createDir(dir)
  val stem = Path.join(dir, "t_" + Uuid.uuidToString(Uuid.newUuid()))
  val flags: List[String] = newList()
  flags.add("-fsanitize=address")
  val src = "package T\n" + "import Std.FmtProbe\n" + "func main(): Int {\n" + "  val s = greet(7)\n" +
    "  if s == \"7 and x\" {\n    42\n  } else {\n    1\n  }\n" +
    "}\n"
  if not compileToNativeWithFlags(src, stem, stdlib, "", "0", flags, newList(), "", true) {
    panic("native compilation failed for the formatN stdlib probe")
  }
  val noArgs: List[String] = newList()
  match Process.runCapture(stem, noArgs, 60000) {
    case Ok(res) -> assertEqualInt(res.exitCode, 42, "format2 in a Std package formats its arguments")
    case Err(e) -> panic("binary could not be started: " + e)
  }
}

// #8330: through the full pipeline, an unannotated lambda that calls a method
// on a captured `List` — the dotted callee `log.add` — captures `log`.
test "Native: a lambda calling a method on a captured List (#8330, ASan)" {
  val src = r#"package T
import Std.Core
import Std.Collections

func main(): Int {
  val log: List[String] = []
  val f = { -> log.add("x") }
  f()
  f()
  log.count + 40
}
"#
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 42, "two adds through the closure")
}

// #8256: the implicit `Std.Core` prelude does not capture a name the program
// declares itself. The program's own `Option` (cases `Just`/`Nothing`) wins
// over the bundled `Std.Core.Option`, and `Result` still comes from the prelude.
test "Native: a user-defined Option shadows the implicit Std.Core prelude (ASan)" {
  val src = r#"package T

union Option[T] {
  case Just(value: T)
  case Nothing
}

func pick(flag: Bool): Option[Int] {
  if flag { Just(value = 5) } else { Nothing }
}

func half(n: Int): Result[Int, String] {
  if n % 2 == 0 { Ok(value = n / 2) } else { Err(error = "odd") }
}

func main(): Int {
  var code = 0
  match pick(true) {
    case Just(v) -> { code = code + v }
    case Nothing -> { code = code + 100 }
  }
  match half(8) {
    case Ok(v) -> { code = code + v }
    case Err(_) -> { code = code + 50 }
  }
  code
}
"#
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 9, "5 from the user's Option plus 4 from the prelude's Result")
}

// #8637: `ULong` and `UInt` lower to `i64` / `i32` like `Long` / `Int`; the
// operations whose result depends on signedness take it from the identity
// `.toULong()` / `.toUInt()` the type checker spells on each unsigned operand.
// Each program prints a bitmask of the failed checks (an exit code keeps only
// eight bits).
test "Native: ULong comparison, division, remainder and shifts are unsigned (ASan)" {
  val src = r"package T
import Std.Core

func main(): Int {
  val max: ULong = 18446744073709551615u64
  val half: ULong = 9223372036854775808u64
  val one: ULong = 1u64
  var bad = 0
  if not (max > half) { bad = bad + 1 }
  if not (half >= half) { bad = bad + 2 }
  if max < half { bad = bad + 4 }
  if not (one < half) { bad = bad + 8 }
  if not (half <= max) { bad = bad + 16 }
  if max / 2u64 != 9223372036854775807u64 { bad = bad + 32 }
  if max % 10u64 != 5u64 { bad = bad + 64 }
  if half / 3u64 != 3074457345618258602u64 { bad = bad + 128 }
  if half % 3u64 != 2u64 { bad = bad + 256 }
  if max.shr(63) != 1u64 { bad = bad + 512 }
  if half.shr(1) != 4611686018427387904u64 { bad = bad + 1024 }
  var q = max
  q /= 10u64
  if q != 1844674407370955161u64 { bad = bad + 2048 }
  var r = max
  r %= 1000u64
  if r != 615u64 { bad = bad + 4096 }
  if (max - one) + one != max { bad = bad + 8192 }
  if (max - one) / 2u64 != 9223372036854775807u64 { bad = bad + 16384 }
  println(bad)
  0
}
"
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 0, "exit code")
  assertEqual(r.stdout, "0\n", "no ULong check failed")
}

test "Native: UInt comparison, division, remainder and shifts are unsigned (ASan)" {
  val src = r"package T
import Std.Core

func main(): Int {
  val u: UInt = 4000000000u32
  val v: UInt = 2500000000u32
  var bad = 0
  if not (u > v) { bad = bad + 1 }
  if not (v < u) { bad = bad + 2 }
  if not (u >= u) { bad = bad + 4 }
  if u <= v { bad = bad + 8 }
  if u / 3u32 != 1333333333u32 { bad = bad + 16 }
  if u % 7u32 != 3u32 { bad = bad + 32 }
  if u.shr(4) != 250000000u32 { bad = bad + 64 }
  var q = u
  q /= 1000u32
  if q != 4000000u32 { bad = bad + 128 }
  var r = u
  r %= 1000000u32
  if r != 0u32 { bad = bad + 256 }
  if (u - v) / 5u32 != 300000000u32 { bad = bad + 512 }
  println(bad)
  0
}
"
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 0, "exit code")
  assertEqual(r.stdout, "0\n", "no UInt check failed")
}

test "Native: UInt and ULong stringify as unsigned values (ASan)" {
  val src = r#"package T
import Std.Core

record Pair {
  a: UInt
  b: ULong
}

func main(): Int {
  val max: ULong = 18446744073709551615u64
  val half: ULong = 9223372036854775808u64
  val u: UInt = 4294967295u32
  println(max)
  println(u)
  println(half.toString())
  println(toString(u))
  println("m=" + max.toString())
  println("u=" + u)
  println("i=${max} ${u} ${half}")
  val p = Pair(a = 3000000000u32, b = half)
  println(p.a)
  println(p.b)
  println(0u64)
  println(0u32)
  0
}
"#
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 0, "exit code")
  assertEqual(
    r.stdout,
    "18446744073709551615\n4294967295\n9223372036854775808\n4294967295\nm=18446744073709551615\nu=4294967295\n" +
      "i=18446744073709551615 4294967295 9223372036854775808\n3000000000\n" +
      "9223372036854775808\n0\n0\n",
    "unsigned values print without a sign"
  )
}

// D278 on native: `toLong` is checked, `toDouble` / `toFloat` convert the
// unsigned value, and a `UInt` converts by value.
test "Native: ULong toLong, toDouble and toFloat, UInt toLong and toDouble (ASan)" {
  val src = r"package T
import Std.Core

func main(): Int {
  val maxLong: ULong = 9223372036854775807u64
  val half: ULong = 9223372036854775808u64
  val max: ULong = 18446744073709551615u64
  val u: UInt = 4000000000u32
  val zero: ULong = 0u64
  val ok = maxLong.toLong() == 9223372036854775807i64 and
    zero.toLong() == 0i64 and
    half.toDouble() == 9223372036854775808.0 and
    max.toDouble() == 18446744073709551616.0 and
    maxLong.toDouble() == 9223372036854775808.0 and
    half.toFloat() == 9223372036854775808.0.toFloat() and
    max.toFloat() == 18446744073709551616.0.toFloat() and
    u.toLong() == 4000000000i64 and
    u.toDouble() == 4000000000.0 and
    u.toFloat() == 4000000000.0.toFloat() and
    u.toULong() == 4000000000u64 and
    u.toULong() + max.shr(1) == 9223372040854775807u64
  if ok { 42 } else { 1 }
}
"
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 42, "every conversion produced the unsigned value")
}

test "Native: ULong.toLong panics above Long.MaxValue (ASan)" {
  val src = r"package T
import Std.Core

func main(): Int {
  val w: ULong = 9223372036854775808u64
  val n = w.toLong()
  println(n)
  42
}
"
  val r = compileAndRunNative(src)
  assertTrue(r.exitCode != 42 and r.exitCode != 0, "a ULong above Long.MaxValue must not convert")
  assertTrue(
    Str.contains(r.stderr, "ULong value is above Long.MaxValue and does not fit in a Long"),
    "the panic names the conversion"
  )
}

test "Native: ULong and UInt through functions, records, lists and range patterns (ASan)" {
  val src = r"package T
import Std.Core
import Std.Collections

record Counter {
  var n: ULong
  limit: UInt
}

func widest(a: ULong, b: ULong): ULong {
  if a > b { a } else { b }
}

func bucket(u: UInt): Int {
  match u {
    case 0 ..= 999 -> 1
    case 1000 ..= 2999999999 -> 2
    case 3000000000 ..= 4294967295 -> 3
    case _ -> 4
  }
}

func main(): Int {
  val xs: List[ULong] = [1u64, 18446744073709551615u64, 9223372036854775808u64]
  var best: ULong = 0u64
  for x in xs {
    best = widest(best, x)
  }
  var bad = 0
  if best != 18446744073709551615u64 { bad = bad + 1 }
  if not (xs[1] > xs[2]) { bad = bad + 2 }
  var c = Counter(n = 9223372036854775807u64, limit = 4000000000u32)
  c.n += 1u64
  if not (c.n > 9223372036854775807u64) { bad = bad + 4 }
  c.n /= 2u64
  if c.n != 4611686018427387904u64 { bad = bad + 8 }
  if c.limit / 4u32 != 1000000000u32 { bad = bad + 16 }
  if bucket(5u32) != 1 { bad = bad + 32 }
  if bucket(2500000000u32) != 2 { bad = bad + 64 }
  if bucket(3000000000u32) != 3 { bad = bad + 128 }
  if bucket(4294967295u32) != 3 { bad = bad + 256 }
  val m: Map[UInt, ULong] = newMap()
  m.add(4000000000u32, 18446744073709551615u64)
  match mapGet(m, 4000000000u32) {
    case Some(v) -> if v / 5u64 != 3689348814741910323u64 { bad = bad + 512 }
    case None -> { bad = bad + 1024 }
  }
  println(bad)
  0
}
"
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 0, "exit code")
  assertEqual(r.stdout, "0\n", "no unsigned check failed")
}

test "Native: ULong addition overflow panics in a debug build (ASan)" {
  val src = r"package T
import Std.Core

func main(): Int {
  val max: ULong = 18446744073709551615u64
  val one: ULong = 1u64
  val s = max + one
  println(s)
  42
}
"
  val r = compileAndRunNative(src)
  assertTrue(r.exitCode != 42 and r.exitCode != 0, "an overflowing ULong sum must not return")
  assertTrue(Str.contains(r.stderr, "overflow"), "the panic names the overflow")
}

test "Native: assertPanics traps a panic after allocating, and the parent stays leak-free (ASan, D608)" {
  val src = r#"package T
import Std.Core
import Std.Collections
import Std.Testing

func churn(n: in Int): Unit {
  val items: List[String] = newList()
  var i = 0
  while i < n {
    items.add("item-" + toString(i))
    i = i + 1
  }
  panic("after " + toString(items.count))
}

func main(): Int {
  val kept: List[String] = newList()
  kept.add("parent-owned")
  var round = 0
  while round < 3 {
    assertPanicsWith("churn", "after 200", { -> churn(200) })
    round = round + 1
  }
  assertPanics("an inner failure is itself a panic", { -> assertPanics("returns", { -> () }) })
  println(kept[0])
  println(round)
  0
}
"#
  val r = compileAndRunNative(src)
  assertEqualInt(r.exitCode, 0, "exit code (a leak or a use-after-free would fail the ASan run)")
  assertEqual(r.stdout, "parent-owned\n3\n", "the parent kept its data and ran every round")
}

test "Native: assertPanics fails the program when the body returns (ASan, D608)" {
  val src = r#"package T
import Std.Core
import Std.Testing

func main(): Int {
  assertPanics("returns normally", { -> () })
  println("unreachable")
  0
}
"#
  val r = compileAndRunNative(src)
  assertTrue(r.exitCode != 0, "a body that returns must fail the assertion")
  assertTrue(
    Str.contains(r.stderr, "assertPanics 'returns normally' failed: function returned normally"),
    "the message"
  )
  assertEqual(r.stdout, "", "nothing ran after the failed assertion")
}
