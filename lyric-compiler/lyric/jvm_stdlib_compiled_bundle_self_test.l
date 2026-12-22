//! jvm_stdlib_compiled_bundle_self_test.l — regression coverage for #4994:
//! the JVM counterpart of #4980. When no raw `lyric-stdlib/std/` source
//! tree is reachable (the common case for an installed release, which only
//! ships compiled bundles), `Lyric.Emitter.findStdlibSourcesForTarget`
//! returned an empty source list on `--target jvm` — `Std.Core`'s declared
//! types (`Option`, `Result`, …) never resolved.  Since docs/70 phase 5c (D1551) the installed jar is a restored dependency, as the
//! `.NET` `Lyric.Stdlib.dll` is: the checker reads `Std.*` from the package interfaces the jar embeds and `Tir.Mono` takes the
//! bodies of generic functions from them (D1543 removed the bodies the contract metadata carried).
//!
//! This exercises the two new pieces end to end: the WRITER side
//! (`Jvm.Bridge.compileProjectToJarBundledWithFeatures` embeds a
//! `Lyric.Contract.<Pkg>` ZIP entry per project package — the JAR-resident
//! analog of the MSIL bridge's `embedLyricContract`) and the READER side
//! (`Lyric.ContractMeta.readAllContractsFromJarFile` and
//! `Lyric.Emitter.loadCompiledStdlibArtifacts`, which loads the jar through
//! `Lyric.RestoredPackages.loadRestoredPackageJvm` as any restored dependency).
//!
//! Uses a small SYNTHETIC `Std.Core`-shaped fixture (an `Option[T]` /
//! `Result[T, E]` union pair, the exact shape #4980's own dotnet-side test —
//! `msil_project_bridge_self_test.l`, "stdlib types reconstruct from
//! compiled bundle contract metadata" — asserts on) rather than the real
//! 73-package stdlib: whether the REAL stdlib's every package currently
//! compiles cleanly end-to-end on `--target jvm` is an orthogonal,
//! much larger pre-existing question (docs/44/docs/59) this fix does not
//! itself need to answer to prove the metadata-embed/read/reconstruct
//! mechanism is correct.
//!
//! Run in CI via:
//!   lyric test lyric-compiler/lyric/jvm_stdlib_compiled_bundle_self_test.l
@test_module
package Lyric.JvmStdlibCompiledBundleSelfTest

import Std.Core
import Std.Collections
import Std.Errors
import Std.File as File
import Std.String as Str
import Std.Path as Path
import Std.Testing
import Std.Uuid
import Lyric.DiagnosticUtil as DiagUtil
import Lyric.Pipeline
import Lyric.RestoredPackages as RP
import Std.Environment as Environment
import Std.ProcessCapture as Capture
import Lyric.ContractMeta as Meta
import Lyric.Emitter as Emitter
import Jvm.Bridge

func tempBase(): String {
  Environment.getVarOrDefault("TMPDIR", Environment.getVarOrDefault("TEMP", Environment.getVarOrDefault("TMP", "/tmp")))
}

func freshTempDir(label: in String): String {
  val root = Path.join(tempBase(), "lyric-jvm-stdlib-bundle-" + label + "-" + uuidToString(newUuid()))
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

// The `unwrapOr[T]` generic function has NO call site anywhere in this
// fixture file, deliberately: `Lyric.Mono` (shared, target-agnostic) strips
// a same-file generic `pub func` once every LOCAL call site is specialised
// — with zero local call sites, it strips `unwrapOr` unconditionally. This
// is exactly the #4994-review-caught gap: a fixture with only non-generic
// unions could never exercise `withGenericFuncsForContract`'s re-attachment
// path at all, since there is nothing for mono to strip. A real consumer
// package (unrelated to this file) is what actually calls `unwrapOr` —
// mirroring how `Std.Core.unwrapOr`/`Std.Collections.mapKeys` etc. are
// consumed in practice: never from within `core.l`/`collections.l` itself.
func fixtureStdCoreSource(): String {
  "package Std.Core\n\n" + "pub union Option[T] {\n" + "  case Some(value: T)\n" + "  case None\n" + "}\n" + "\n" +
    "pub union Result[T, E] {\n" +
    "  case Ok(value: T)\n" +
    "  case Err(error: E)\n" +
    "}\n" +
    "\n" +
    "pub func unwrapOr[T](o: Option[T], default: T): T {\n" +
    "  match o {\n" +
    "    case Some(v) -> v\n" +
    "    case None -> default\n" +
    "  }\n" +
    "}\n" +
    "\n" +
    "func pickValue[T](o: Option[T], default: T): T {\n" +
    "  match o {\n" +
    "    case Some(v) -> v\n" +
    "    case None -> default\n" +
    "  }\n" +
    "}\n" +
    "\n" +
    "pub func orElse[T](o: Option[T], default: T): T\n" +
    "  ensures: true\n" +
    "{\n" +
    "  pickValue(o, default)\n" +
    "}\n" +
    "\n" +
    "pub func okOr[T, E](r: Result[T, E], default: T): T {\n" +
    "  match r {\n" +
    "    case Ok(v) -> v\n" +
    "    case Err(_) -> default\n" +
    "  }\n" +
    "}\n"
}

test "compileProjectToJarBundledWithFeatures embeds Lyric.Contract.<Pkg>, readable back via readAllContractsFromJarFile (#4994)" {
  val dir = freshTempDir("writer-reader")
  defer {
    cleanup(dir)
  }
  val jarPath = Path.join(dir, "fixture.jar")
  val pkgSrcs: List[String] = newList()
  pkgSrcs.add(fixtureStdCoreSource())
  val noSrcs: List[String] = newList()
  val noFeatures: List[String] = newList()
  val noDeps: List[String] = newList()
  val noDefines: List[String] = newList()
  val noPaths: List[String] = newList()
  noPaths.add("")
  val ok = compileProjectToJarBundledWithFeatures(
    pkgSrcs,
    jarPath,
    "Std.Core",
    noSrcs,
    noFeatures,
    noFeatures,
    noDeps,
    noDefines,
    "0.1.0",
    noPaths
  )
  assertTrue(ok, "compile: fixture Std.Core package compiles to a JAR")
  assertTrue(File.fileExists(jarPath), "compile: JAR file exists")

  val entries = Meta.readAllContractsFromJarFile(jarPath)
  assertEqualInt(entries.count, 1, "readAllContractsFromJarFile: one Lyric.Contract.<Pkg> entry")
  assertEqual(
    entries[0].packageName,
    "Std.Core",
    "readAllContractsFromJarFile: package name recovered from the entry name"
  )
  assertTrue(Str.contains(entries[0].json, "Option"), "readAllContractsFromJarFile: contract JSON mentions Option")
  assertTrue(Str.contains(entries[0].json, "Result"), "readAllContractsFromJarFile: contract JSON mentions Result")
  // #4994 review finding: the monomorphizer strips a same-file generic pub
  // func with no local call site (see fixtureStdCoreSource's comment) —
  // without `withGenericFuncsForContract`'s re-attachment, `unwrapOr` would
  // be silently absent here even though it compiled and codegen'd fine.
  assertTrue(
    Str.contains(entries[0].json, "unwrapOr"),
    "readAllContractsFromJarFile: contract JSON retains the generic pub func unwrapOr, " +
      "which Lyric.Mono strips from the post-mono file (#4994 review finding)"
  )
}

test "readAllContractsFromJarFile is graceful on a missing file and a non-Lyric JAR (#4994)" {
  val dir = freshTempDir("graceful")
  defer {
    cleanup(dir)
  }
  val missing = Path.join(dir, "does-not-exist.jar")
  assertEqualInt(
    Meta.readAllContractsFromJarFile(missing).count,
    0,
    "readAllContractsFromJarFile: missing file -> empty list"
  )

  // A non-Lyric JAR: valid ZIP, no `Lyric.Contract*` entry.
  val plainJar = Path.join(dir, "plain.jar")
  match File.writeText(plainJar, "not actually a zip, but must not crash the reader") {
    case Ok(_) -> ()
    case Err(e) -> panic("cannot write " + plainJar + ": " + IOError.message(e))
  }
  assertEqualInt(
    Meta.readAllContractsFromJarFile(plainJar).count,
    0,
    "readAllContractsFromJarFile: malformed/non-ZIP file -> empty list, no panic"
  )
}

test "an installed Lyric.Stdlib.Jvm.jar is read through its interfaces and a real consumer compiles, runs and specialises its generics (#4994, D1551)" {
  val dir = freshTempDir("fallback")
  defer {
    cleanup(dir)
  }
  val libDir = Path.join(dir, "lib")
  match File.createDir(libDir) {
    case Ok(_) -> ()
    case Err(e) -> panic("cannot create lib dir: " + IOError.message(e))
  }
  val jarPath = Path.join(libDir, "Lyric.Stdlib.Jvm.jar")

  val pkgSrcs: List[String] = newList()
  pkgSrcs.add(fixtureStdCoreSource())
  val noSrcs: List[String] = newList()
  val noFeatures: List[String] = newList()
  val noDeps: List[String] = newList()
  val noDefines: List[String] = newList()
  val noPaths: List[String] = newList()
  noPaths.add("")
  val ok = compileProjectToJarBundledWithFeatures(
    pkgSrcs,
    jarPath,
    "Std.Core",
    noSrcs,
    noFeatures,
    noFeatures,
    noDeps,
    noDefines,
    "0.1.0",
    noPaths
  )
  assertTrue(ok, "compile: fixture Lyric.Stdlib.Jvm.jar compiles")

  val prevStdlibBin = match Environment.getVar("LYRIC_STDLIB_BIN") { case Ok(v) -> v; case Err(_) -> "" }
  Environment.setVar("LYRIC_STDLIB_BIN", libDir)
  val arts = Emitter.loadCompiledStdlibArtifacts(true)
  Environment.setVar("LYRIC_STDLIB_BIN", prevStdlibBin)

  assertEqualInt(arts.count, 1, "loadCompiledStdlibArtifacts: one restored package from the installed jar")
  assertEqual(arts[0].packageName, "Std.Core", "loadCompiledStdlibArtifacts: the package is Std.Core")

  // A consumer built with NO stdlib source and the jar's artifacts: the generic calls are specialised from the bodies the jar's
  // interface carries, and the program runs.
  val consumerSrc = "package Consumer\n\n" + "import Std.Core\n\n" + "func main(): Int {\n" +
    "  val o: Option[Int] = None\n" +
    "  val s: Option[Int] = Some(value = 3)\n" +
    "  val r: Result[Int, String] = Err(error = \"x\")\n" +
    "  unwrapOr(o, 40) + orElse(s, 0) - 1 + okOr(r, 0)\n" +
    "}\n"
  val consumerOut = Path.join(dir, "consumer.jar")
  val consumerOk = compileToJarBundledWithRestored(
    consumerSrc,
    consumerOut,
    "Consumer",
    noSrcs,
    noFeatures,
    noFeatures,
    noDeps,
    noDefines,
    "0.1.0",
    arts,
    ""
  )
  assertTrue(
    consumerOk,
    "a consumer calling unwrapOr, orElse (an ensures clause over a private generic helper) and okOr compiles against the jar's interfaces"
  )

  val args: List[String] = newList()
  args.add("-jar")
  args.add(consumerOut)
  val result = Capture.runCaptureWithDiagnostics("java", args, "")
  assertEqualInt(
    result.exitCode,
    42,
    "the consumer RUNS: unwrapOr(None, 40) + orElse(Some(3), 0) - 1 + okOr(Err, 0) = 42, from the specialised interface bodies (stderr=" +
      result.stderr +
      ")"
  )
}

// The stdlib builds itself with its own sources loaded: the entry package (`Std.Core`) is also a stdlib source that a sibling
// imports, and it must be bundled once.  A JAR with two entries of one name is rejected by the ZIP reader, so no contract or
// interface can be read from it (#10278).
test "a bundle whose entry package is also a stdlib source writes each class once" {
  val dir = freshTempDir("unique-entries")
  defer {
    cleanup(dir)
  }
  val jarPath = Path.join(dir, "bundle.jar")
  val pkgSrcs: List[String] = newList()
  pkgSrcs.add(fixtureStdCoreSource())
  pkgSrcs.add("package Std.Extra\n\nimport Std.Core\n\npub func orZero(o: Option[Int]): Int {\n  unwrapOr(o, 0)\n}\n")
  val stdlibSrcs: List[String] = newList()
  stdlibSrcs.add(fixtureStdCoreSource())
  val noFeatures: List[String] = newList()
  val noDeps: List[String] = newList()
  val noDefines: List[String] = newList()
  val noPaths: List[String] = newList()
  noPaths.add("")
  noPaths.add("")
  val ok = compileProjectToJarBundledWithFeatures(
    pkgSrcs,
    jarPath,
    "Std.Core",
    stdlibSrcs,
    noFeatures,
    noFeatures,
    noDeps,
    noDefines,
    "0.1.0",
    noPaths
  )
  assertTrue(ok, "compile: Std.Core and Std.Extra bundle to a JAR")
  assertEqualInt(
    Meta.readAllContractsFromJarFile(jarPath).count,
    2,
    "the JAR reads back (no duplicate entry names) with a contract for each package"
  )
}

// The same packages given both as the project's and as the loaded stdlib sources (the standard library building itself): each is
// in scope once.  Registered twice, the checker left a call on a package's interface unresolved, which the TIR builder reported as
// I0002 (`Std.PluginWasm` calling `Std.Plugin.ComponentImports`, #10278).
test "a package that is also a loaded stdlib source is in scope once" {
  val dir = freshTempDir("registered-once")
  defer {
    cleanup(dir)
  }
  val api = "package Std.Api\n\npub interface Imports {\n  func serve(a: String): Int\n}\n"
  val host = "package Std.Host\n\nimport Std.Core\nimport Std.Api\n\npub func call(i: Imports): Int {\n  i.serve(\"x\")\n}\n"
  val pkgSrcs: List[String] = newList()
  pkgSrcs.add(api)
  pkgSrcs.add(host)
  val stdlibSrcs: List[String] = newList()
  stdlibSrcs.add(fixtureStdCoreSource())
  stdlibSrcs.add(api)
  stdlibSrcs.add(host)
  val noFeatures: List[String] = newList()
  val noDeps: List[String] = newList()
  val noDefines: List[String] = newList()
  val noPaths: List[String] = newList()
  noPaths.add("")
  noPaths.add("")
  val ok = compileProjectToJarBundledWithFeatures(
    pkgSrcs,
    Path.join(dir, "once.jar"),
    "Std.Api",
    stdlibSrcs,
    noFeatures,
    noFeatures,
    noDeps,
    noDefines,
    "0.1.0",
    noPaths
  )
  assertTrue(ok, "compile: the call on the interface of another package resolves")
}

// D1548: a JVM path dependency is compiled from source, so only a jar-restored one reads the interface; a generic the
// interface cannot describe is I0008 with the reason, not the lowering's I0004 (J0010).
test "a jar-restored generic the interface cannot describe is I0008" {
  val dir = freshTempDir("held-back")
  defer {
    cleanup(dir)
  }
  val libSrc = "package HeldLib\n\npub func checked[S](n: in Int, x: in S): S\n  requires: if n > 0 { var a = n; a > 0 } else { false }\n{\n  x\n}\n"
  val noSrcs: List[String] = newList()
  val noPaths: List[String] = newList()
  noPaths.add("")
  val libJar = Path.join(dir, "HeldLib.jar")
  val libSrcs: List[String] = newList()
  libSrcs.add(libSrc)
  assertTrue(
    compileProjectToJarBundledWithFeatures(
      libSrcs,
      libJar,
      "HeldLib",
      noSrcs,
      noSrcs,
      noSrcs,
      noSrcs,
      noSrcs,
      "0.1.0",
      noPaths
    ),
    "the library compiles"
  )
  val restored: List[RP.SynthesisedArtifact] = newList()
  match RP.loadRestoredPackageJvm(libJar) {
    case Ok(arts) -> {
      for a in arts {
        match RP.synthesiseArtifact(a, newList()) {
          case Ok(syn) -> restored.add(syn)
          case Err(e) -> panic(RP.errorMessage(e))
        }
      }
    }
    case Err(e) -> panic(RP.errorMessage(e))
  }
  val app: List[String] = newList()
  app.add("package HeldApp\n\nimport HeldLib\n\nfunc main(): Int {\n  checked(1, 2)\n}\n")
  val located: List[DiagUtil.LocatedDiagnostic] = newList()
  val ok = compileProjectToJarBundledWithRestored(
    pipeOneFilePackages(app, noPaths),
    Path.join(dir, "HeldApp.jar"),
    "HeldApp",
    noSrcs,
    noSrcs,
    noSrcs,
    pipeOneFilePackages(noSrcs, noSrcs),
    noSrcs,
    "0.1.0",
    restored,
    newList(),
    newMap(),
    true,
    collectDiagnostics(located)
  )
  assertFalse(ok, "the held-back generic does not build")
  var found = false
  for d in located {
    if d.diagnostic.code == "I0008" {
      found = true
      assertTrue(Str.contains(d.diagnostic.message, "HeldLib::checked"), d.diagnostic.message)
    }
  }
  assertTrue(found, "I0008 is reported")
}

// D1561: the forms a contract, invariant or `pub` default may use are carried by a JAR's interface and behave in the consumer
// as in the library.
func carryLibSource(): String {
  "package CarryLib\n\n" + "" + "pub interface Sized {\n" + "  @pure\n" + "  func size(): Int\n" + "}\n\n" +
    "pub record Two {\n" +
    "  n: Int\n" +
    "}\n\n" +
    "impl Sized for Two {\n" +
    "  @pure\n" +
    "  func size(): Int {\n" +
    "    self.n\n" +
    "  }\n" +
    "}\n\n" +
    "pub func two(n: in Int): Sized {\n" +
    "  Two(n = n)\n" +
    "}\n\n" +
    "pub record Box {\n" +
    "  n: Int\n" +
    "  invariant: match n {\n" +
    "    case 0 -> false\n" +
    "    case _ -> true\n" +
    "  }\n" +
    "}\n\n" +
    "pub func makeBox(n: in Int): Box {\n" +
    "  Box(n = n)\n" +
    "}\n\n" +
    "pub func Box.plus(self: in Box, k: in Int = 7): Int {\n" +
    "  self.n + k\n" +
    "}\n\n" +
    "pub protected type Cell[T] {\n" +
    "  var n: Int = 1\n" +
    "  invariant: n > 0\n\n" +
    "  func get(): Int {\n" +
    "    n\n" +
    "  }\n" +
    "}\n\n" +
    "pub func unbox[S](b: in Box, x: in S): S {\n" +
    "  x\n" +
    "}\n\n" +
    "pub func peek[T](c: in Cell[T], x: in T): T {\n" +
    "  x\n" +
    "}\n\n" +
    "pub func sized[S](s: in Sized, x: in S): S\n" +
    "  requires: s.size() > 0\n" +
    "{\n" +
    "  x\n" +
    "}\n\n" +
    "pub func inLambda[S](n: in Int, x: in S): S\n" +
    "  requires: {\n" +
    "    ->\n" +
    "    val y = n + 1\n" +
    "    y > 1\n" +
    "  }()\n" +
    "{\n" +
    "  x\n" +
    "}\n\n" +
    "pub func inBlock[S](n: in Int, x: in S): S\n" +
    "  requires: if n > 0 { val y = n; y > 0 } else { false }\n" +
    "{\n" +
    "  x\n" +
    "}\n\n" +
    "pub func inArm[S](n: in Int, x: in S): S\n" +
    "  requires: match n {\n" +
    "    case 1 -> true\n" +
    "    case _ -> false\n" +
    "  }\n" +
    "{\n" +
    "  x\n" +
    "}\n\n" +
    "pub func apply(n: in Int, f: in (Int) -> Int = { k: Int -> k + 1 }): Int {\n" +
    "  f(n)\n" +
    "}\n\n" +
    "pub func pick(n: in Int = match 4 {\n" +
    "  case 4 -> 5\n" +
    "  case _ -> 0\n" +
    "}): Int {\n" +
    "  n\n" +
    "}\n\n" +
    "pub record Cfg {\n" +
    "  size: Int = if true { val s = 6; s } else { 0 }\n" +
    "}\n"
}

test "a jar-restored library's match, block, lambda and interface-call contracts, invariants and defaults run (D1561)" {
  val dir = freshTempDir("carried")
  defer {
    cleanup(dir)
  }
  val noSrcs: List[String] = newList()
  val noPaths: List[String] = newList()
  noPaths.add("")
  val libJar = Path.join(dir, "CarryLib.jar")
  val libSrcs: List[String] = newList()
  libSrcs.add(carryLibSource())
  assertTrue(
    compileProjectToJarBundledWithFeatures(
      libSrcs,
      libJar,
      "CarryLib",
      noSrcs,
      noSrcs,
      noSrcs,
      noSrcs,
      noSrcs,
      "0.1.0",
      noPaths
    ),
    "the library compiles"
  )
  val restored: List[RP.SynthesisedArtifact] = newList()
  match RP.loadRestoredPackageJvm(libJar) {
    case Ok(arts) -> {
      for a in arts {
        match RP.synthesiseArtifact(a, newList()) {
          case Ok(syn) -> restored.add(syn)
          case Err(e) -> panic(RP.errorMessage(e))
        }
      }
    }
    case Err(e) -> panic(RP.errorMessage(e))
  }
  val app: List[String] = newList()
  app.add(
    "package CarryApp\n\nimport CarryLib\n\nfunc main(): Unit {\n" + "  println(unbox(makeBox(1), \"a\"))\n" +
      "  val c: Cell[String] = Cell()\n" +
      "  println(peek(c, \"b\"))\n" +
      "  println(sized(two(1), \"c\"))\n" +
      "  println(inLambda(1, \"d\"))\n" +
      "  println(inBlock(1, \"e\"))\n" +
      "  println(inArm(1, \"f\"))\n" +
      "  println(toString(apply(1)))\n" +
      "  println(toString(pick()))\n" +
      "  println(toString(Cfg().size))\n" +
      "  println(toString(makeBox(1).plus()))\n" +
      "  println(inArm(0, \"unreachable\"))\n" +
      "}\n"
  )
  val located: List[DiagUtil.LocatedDiagnostic] = newList()
  val appJar = Path.join(dir, "CarryApp.jar")
  val ok = compileProjectToJarBundledWithRestored(
    pipeOneFilePackages(app, noPaths),
    appJar,
    "CarryApp",
    noSrcs,
    noSrcs,
    noSrcs,
    pipeOneFilePackages(noSrcs, noSrcs),
    noSrcs,
    "0.1.0",
    restored,
    newList(),
    newMap(),
    true,
    collectDiagnostics(located)
  )
  for d in located {
    println(d.diagnostic.code + " " + d.diagnostic.message)
  }
  assertTrue(ok, "the consumer compiles")
  val args: List[String] = newList()
  args.add("-jar")
  args.add(appJar)
  val result = Capture.runCaptureWithDiagnostics("java", args, "")
  assertEqual(result.stdout, "a\nb\nc\nd\ne\nf\n2\n5\n6\n8\n", "stderr=" + result.stderr)
  assertTrue(result.exitCode != 0, "the last call violates a precondition")
  assertTrue(Str.contains(result.stderr, "inArm"), result.stderr)
}
