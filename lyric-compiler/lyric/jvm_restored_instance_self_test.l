//! jvm_restored_instance_self_test.l - a `--target jvm` consumer of a restored JAR (#10282).
//!
//! `--target jvm` compiles a path dependency from its source, so only a restored (registry) JAR gives a consumer a restored
//! interface, and no `lyric build` of a local fixture produces one.  This builds a library JAR with `Lyric.Emitter` and then
//! consumes it through `EmitProjectRequest.restoredDllPaths`, the path a restored registry dependency takes: the consumer
//! runs against the instances the library recorded, and one that needs an instance the library did not record is refused
//! with T0243 (docs/70 section 9.5, D1544, D1553).
//!
//! Run with: lyric test lyric-compiler/lyric/jvm_restored_instance_self_test.l
@test_module
package Lyric.JvmRestoredInstanceSelfTest

import Std.Core
import Std.Collections
import Std.Errors
import Std.File as File
import Std.Path as Path
import Std.Testing
import Std.Uuid
import Std.Environment as Environment
import Std.ProcessCapture as Capture
import Lyric.Emitter as Emitter
import Lyric.Lexer
import Lyric.DiagnosticUtil as DiagUtil
import Lyric.RestoredPackages as RP
import Lyric.Iface.{RestoredDependency, noteRestoredDependencies, decodeIface}
import Lyric.Symbols.{newDefPathInterner}

func tempBase(): String {
  Environment.getVarOrDefault("TMPDIR", Environment.getVarOrDefault("TEMP", Environment.getVarOrDefault("TMP", "/tmp")))
}

func librarySource(): String {
  "package LayLib\n\n" + "import Std.Core\n\n" + "pub interface Shown {\n" + "  func label(self: in Self): String\n" +
    "}\n\n" +
    "pub record Box[T] {\n" +
    "  value: T\n" +
    "}\n\n" +
    "impl[T] Shown for Box[T] {\n" +
    "  func label(self: in Box[T]): String = \"<\" + toString(self.value) + \">\"\n" +
    "}\n\n" +
    "pub union Wrap[T] {\n" +
    "  case One(value: T)\n" +
    "  case Empty\n" +
    "}\n\n" +
    "impl[T] Shown for Wrap[T] {\n" +
    "  func label(self: in Wrap[T]): String = match self { case One(v) -> \"(\" + toString(v) + \")\"; case Empty -> \"-\" }\n" +
    "}\n\n" +
    "pub func describe(x: in UInt): String = Box(value = x).label()\n\n" +
    "pub func wrapped(x: in UInt): Shown = One(value = x)\n"
}

func goodConsumer(): String {
  "package LayApp\n\n" + "import Std.Core\n" + "import LayLib.{Box, Wrap, describe, wrapped}\n\n" +
    "func main(): Unit {\n" +
    "  println(describe(3000000000u32))\n" +
    "  val b = Box(value = 3000000000u32)\n" +
    "  println(b.label())\n" +
    "  println(wrapped(4000000000u32).label())\n" +
    "  val w: Wrap[UInt] = One(value = 4000000000u32)\n" +
    "  println(w.label())\n" +
    "  match w {\n" +
    "    case One(v) -> println(toString(v))\n" +
    "    case Empty -> println(\"-\")\n" +
    "  }\n" +
    "}\n"
}

func badConsumer(): String {
  "package LayBad\n\n" + "import Std.Core\n" + "import LayLib.{Box, Shown}\n\n" + "func main(): Unit {\n" +
    "  val b = Box(value = 'x')\n" +
    "  println(b.label())\n" +
    "}\n"
}

/// One package `name` of one source, built for the JVM to `jar` with the restored JARs `restored`; the diagnostics go to `located`.
func buildJar(
  name: in String,
  source: in String,
  jar: in String,
  restored: in List[String],
  located: in List[DiagUtil.LocatedDiagnostic],
): Bool {
  val sources: List[String] = newList()
  sources.add(source)
  val paths: List[String] = newList()
  paths.add("")
  val pkgs: List[Emitter.ProjectPackage] = newList()
  pkgs.add(Emitter.ProjectPackage(name = name, sources = sources, paths = paths))
  val noFeatures: List[String] = newList()
  val noDeps: List[Emitter.ProjectPackage] = newList()
  val noNuget: List[String] = newList()
  val noDefines: List[String] = newList()
  val res = Emitter.emitProjectCollecting(
    Emitter.EmitProjectRequest(
      packages = pkgs,
      assemblyName = name,
      outputPath = jar,
      target = Emitter.Jvm,
      restoredDllPaths = restored,
      activeFeatures = noFeatures,
      declaredFeatures = noFeatures,
      packageVersion = "0.1.0",
      depTemplateSrcs = noDeps,
      nugetAssemblyPaths = noNuget,
      defines = noDefines,
      packageFeatures = Emitter.noPackageFeatures(),
      contractsEnabled = true
    ),
    located
  )
  match res.outputPath {
    case Some(_) -> true
    case None -> false
  }
}

test "a restored JAR's recorded instances serve a consumer, and an unrecorded one is T0243 (#10282)" {
  val dir = Path.join(tempBase(), "lyric-jvm-restored-instance-" + uuidToString(newUuid()))
  match File.createDir(dir) {
    case Ok(_) -> ()
    case Err(e) -> panic("cannot create temp dir " + dir + ": " + IOError.message(e))
  }
  defer {
    match File.deleteDirRecursive(dir) {
      case Ok(_) -> ()
      case Err(_) -> ()
    }
  }
  val libJar = Path.join(dir, "LayLib.jar")
  val none: List[String] = newList()
  val libDiags: List[DiagUtil.LocatedDiagnostic] = newList()
  assertTrue(buildJar("LayLib", librarySource(), libJar, none, libDiags), "the library JAR builds")

  val restored: List[String] = newList()
  restored.add("LayLib\t" + libJar)
  val appJar = Path.join(dir, "LayApp.jar")
  val appDiags: List[DiagUtil.LocatedDiagnostic] = newList()
  assertTrue(
    buildJar("LayApp", goodConsumer(), appJar, restored, appDiags),
    "a consumer of the recorded instances builds"
  )
  val args: List[String] = newList()
  args.add("-Xverify:all")
  args.add("-jar")
  args.add(appJar)
  val run = Capture.runCaptureWithDiagnostics("java", args, "")
  assertEqualInt(run.exitCode, 0, "the consumer runs (stderr=" + run.stderr + ")")
  assertEqual(
    run.stdout,
    "<3000000000>\n<3000000000>\n(4000000000)\n(4000000000)\n4000000000\n",
    "the consumer prints the specified text"
  )

  val badDiags: List[DiagUtil.LocatedDiagnostic] = newList()
  val badBuilt = buildJar("LayBad", badConsumer(), Path.join(dir, "LayBad.jar"), restored, badDiags)
  assertTrue(not badBuilt, "a consumer that needs Box[Char], which the library did not record, does not build")
  var t0243 = 0
  for d in badDiags {
    if d.diagnostic.code == "T0243" {
      t0243 = t0243 + 1
    }
  }
  assertEqualInt(t0243, 1, "the refusal is T0243")
}

/// The interface bytes `jar` embeds for package `pkg`.
func interfaceOf(jar: in String, pkg: in String): slice[Byte] {
  for e in RP.readAllInterfacesFromJarFile(jar) {
    if e.packageName == pkg {
      return e.bytes
    }
  }
  panic("no interface of " + pkg + " in " + jar)
}

test "a JAR records the restored packages it was built against, and another surface of one is reported (#10307)" {
  val dir = Path.join(tempBase(), "lyric-jvm-built-against-" + uuidToString(newUuid()))
  match File.createDir(dir) {
    case Ok(_) -> ()
    case Err(e) -> panic("cannot create temp dir " + dir + ": " + IOError.message(e))
  }
  defer {
    match File.deleteDirRecursive(dir) {
      case Ok(_) -> ()
      case Err(_) -> ()
    }
  }
  val none: List[String] = newList()
  val diags: List[DiagUtil.LocatedDiagnostic] = newList()
  val bJar = Path.join(dir, "BaLib.jar")
  assertTrue(
    buildJar("BaLib", "package BaLib\n\npub func twice(x: in Int): Int = x * 2\n", bJar, none, diags),
    "B builds"
  )
  val restored: List[String] = newList()
  restored.add("BaLib\t" + bJar)
  val aJar = Path.join(dir, "BaMid.jar")
  assertTrue(
    buildJar(
      "BaMid",
      "package BaMid\n\nimport BaLib\n\npub func quad(x: in Int): Int = BaLib.twice(BaLib.twice(x))\n",
      aJar,
      restored,
      diags
    ),
    "A builds against B"
  )
  val aBytes = interfaceOf(aJar, "BaMid")
  val against = match decodeIface(aBytes, newDefPathInterner()) {
    case Ok(i) -> i.header.builtAgainst
    case Err(e) -> panic(e)
  }
  assertEqualInt(against.count, 1, "A records one dependency")
  assertEqual(against[0].pkg, "BaLib", "it records B")

  val b2Jar = Path.join(dir, "BaLib2.jar")
  assertTrue(
    buildJar(
      "BaLib",
      "package BaLib\n\npub func twice(x: in Int): Int = x + x\npub func thrice(x: in Int): Int = x * 3\n",
      b2Jar,
      none,
      diags
    ),
    "the changed B builds"
  )
  val deps: List[RestoredDependency] = newList()
  deps.add(RestoredDependency(pkg = "BaMid", version = "0.1.0", bytes = aBytes, fromSdk = false))
  deps.add(RestoredDependency(pkg = "BaLib", version = "0.1.0", bytes = interfaceOf(bJar, "BaLib"), fromSdk = false))
  assertEqualInt(noteRestoredDependencies(deps).count, 0, "the B it was built against is quiet")
  val changed: List[RestoredDependency] = newList()
  changed.add(deps[0])
  changed.add(
    RestoredDependency(pkg = "BaLib", version = "0.1.0", bytes = interfaceOf(b2Jar, "BaLib"), fromSdk = false)
  )
  assertEqualInt(noteRestoredDependencies(changed).count, 1, "a changed surface is reported")
}
