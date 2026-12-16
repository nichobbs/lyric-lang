//! jvm_manifest_package_cycle_self_test.l — a project whose `[project.packages]` import each other is `B0020`
//! (docs/20, D1460) before any package is checked, on every target.
//!
//! History: #6024 reported that `lyric build --manifest ... --target jvm` on such a project failed type-checking the entry
//! package's own qualified types (`error[T0014] unknown qualified type 'Web.Request'`), because a sibling that imported the entry
//! package back saw none of its types. The cycle was `Web` and `Web.Kernel.Runtime` of lyric-web; D1460 makes a cycle an error (lyric-web's
//! shared interfaces moved to the leaf package `Web.Jobs`), so the fixture that guarded "a cycle builds" now guards that a cycle is
//! refused cleanly: the build fails, writes no output and does not crash.
//!
//! The fixture mirrors the old shape at minimal size: `Cycle` (entry, declares `func main`) imports `Cycle.Kernel` for `handle`;
//! `Cycle.Kernel` imports `Cycle` back for the `Request` and `Response` record types its signature names.
//!
//! Run in CI via:
//!   lyric test lyric-compiler/lyric/jvm_manifest_package_cycle_self_test.l
@test_module
package Lyric.JvmManifestPackageCycleSelfTest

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
import Lyric.Cli as Cli
import Lyric.Emitter as Emitter
import Jvm.Bridge

func tempBase(): String {
  Environment.getVarOrDefault("TMPDIR", Environment.getVarOrDefault("TEMP", Environment.getVarOrDefault("TMP", "/tmp")))
}

func freshTempDir(label: in String): String {
  val root = Path.join(tempBase(), "lyric-jvm-pkgcycle-" + label + "-" + uuidToString(newUuid()))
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

func writeFileOrPanic(path: in String, content: in String): Unit {
  match File.writeText(path, content) {
    case Ok(_) -> ()
    case Err(e) -> panic("cannot write " + path + ": " + IOError.message(e))
  }
}

// `Cycle` (entry) and `Cycle.Kernel` reference each other's declarations:
// `Cycle` imports `Cycle.Kernel` for `handle`; `Cycle.Kernel` imports
// `Cycle` back for the `Request` / `Response` record types `handle`'s
// signature names — a same-manifest import cycle, minimal repro of the
// real `Web` / `Web.Kernel.Runtime` shape.
func cycleEntrySource(): String {
  "package Cycle\n" + "\n" + "import Std.Console as Console\n" + "import Cycle.Kernel\n" + "\n" +
    "pub record Request {\n" +
    "  path: String\n" +
    "}\n" +
    "\n" +
    "pub record Response {\n" +
    "  body: String\n" +
    "}\n" +
    "\n" +
    "pub func serve(): String {\n" +
    "  val resp = handle(Request(path = \"/hello\"))\n" +
    "  resp.body\n" +
    "}\n" +
    "\n" +
    "func main(): Int {\n" +
    "  Console.println(serve())\n" +
    "  0\n" +
    "}\n"
}

func cycleKernelSource(): String {
  "package Cycle.Kernel\n" + "\n" + "import Cycle\n" + "\n" + "pub func handle(req: Cycle.Request): Cycle.Response {\n" +
    "  Cycle.Response(body = \"handled:\" + req.path)\n" +
    "}\n"
}

// ─── Bridge-level test: isolates the fix inside `Jvm.Bridge` directly,
// mirroring `jvm_cross_package_collision_self_test.l`'s `compileAndRunJvm`
// pattern (no manifest / filesystem dependency walk involved).
test "compileProjectToJarBundledWithFeatures: packages that import each other are refused and write no jar (B0020, #6024)" {
  val dir = freshTempDir("bridge")
  defer {
    cleanup(dir)
  }
  val jarPath = Path.join(dir, "cycle.jar")
  val pkgSrcs: List[String] = newList()
  pkgSrcs.add(cycleEntrySource())
  pkgSrcs.add(cycleKernelSource())
  // The entry package imports `Std.Console`, so the build is given the stdlib it names.
  val stdlibSources = Emitter.findStdlibSourcesJvm()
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
    "Cycle",
    stdlibSources,
    noFeatures,
    noFeatures,
    noDepTemplateSrcs,
    noDefines,
    "0.1.0",
    noPaths
  )
  assertTrue(not ok, "compileProjectToJarBundledWithFeatures: a same-manifest package cycle is refused (B0020)")
  assertTrue(not File.fileExists(jarPath), "compileProjectToJarBundledWithFeatures: a refused cycle writes no jar")
}

// ─── Manifest-level test: the exact `--manifest ... --target jvm` path the
// issue reports broken, via `Cli.buildProject` (`buildProjectFromManifest`).
test "buildProject: --manifest --target jvm refuses a same-manifest package cycle and writes no output (B0020, #6024)" {
  val root = freshTempDir("manifest")
  defer {
    cleanup(root)
  }
  writeFileOrPanic(
    Path.join(root, "lyric.toml"),
    "[package]\n" + "name = \"Fixture.Cycle\"\n" + "version = \"0.1.0\"\n" + "\n" + "[project]\n" +
      "name = \"Fixture.Cycle\"\n" +
      "output_assembly = \"Cycle.dll\"\n" +
      "\n" +
      "[project.packages]\n" +
      "\"Cycle\" = \"src/cycle.l\"\n" +
      "\"Cycle.Kernel\" = \"src/cycle_kernel.l\"\n"
  )
  match File.createDir(Path.join(root, "src")) {
    case Ok(_) -> ()
    case Err(e) -> panic("cannot create src dir: " + IOError.message(e))
  }
  writeFileOrPanic(Path.join(root, "src/cycle.l"), cycleEntrySource())
  writeFileOrPanic(Path.join(root, "src/cycle_kernel.l"), cycleKernelSource())

  val noFeatures: List[String] = newList()
  val noDefines: List[String] = newList()
  val noPre: Option[Cli.ResolvedManifestDeps] = None
  val rc = Cli.buildProject(
    Path.join(root, "lyric.toml"),
    None,
    Emitter.Jvm,
    noFeatures,
    false,
    false,
    true,
    None,
    noPre,
    noDefines
  )
  assertTrue(rc != 0, "buildProject: a --manifest --target jvm build of a cyclic-package project fails (B0020)")
  val jarPath = Path.join(Path.join(root, "bin"), "Cycle.dll")
  assertTrue(not File.fileExists(jarPath), "buildProject: the refused Jvm manifest build wrote no output artifact")
}

// ─── The same refusal on --target dotnet (the fixture built there even before #6024).
test "buildProject: the same cyclic-package fixture is refused on --target dotnet (B0020)" {
  val root = freshTempDir("manifest-dotnet")
  defer {
    cleanup(root)
  }
  writeFileOrPanic(
    Path.join(root, "lyric.toml"),
    "[package]\n" + "name = \"Fixture.Cycle\"\n" + "version = \"0.1.0\"\n" + "\n" + "[project]\n" +
      "name = \"Fixture.Cycle\"\n" +
      "output_assembly = \"Cycle.dll\"\n" +
      "\n" +
      "[project.packages]\n" +
      "\"Cycle\" = \"src/cycle.l\"\n" +
      "\"Cycle.Kernel\" = \"src/cycle_kernel.l\"\n"
  )
  match File.createDir(Path.join(root, "src")) {
    case Ok(_) -> ()
    case Err(e) -> panic("cannot create src dir: " + IOError.message(e))
  }
  writeFileOrPanic(Path.join(root, "src/cycle.l"), cycleEntrySource())
  writeFileOrPanic(Path.join(root, "src/cycle_kernel.l"), cycleKernelSource())

  val noFeatures: List[String] = newList()
  val noDefines: List[String] = newList()
  val noPre: Option[Cli.ResolvedManifestDeps] = None
  val rc = Cli.buildProject(
    Path.join(root, "lyric.toml"),
    None,
    Emitter.Dotnet,
    noFeatures,
    false,
    false,
    true,
    None,
    noPre,
    noDefines
  )
  assertTrue(rc != 0, "buildProject: --target dotnet refuses the cyclic-package fixture (B0020)")
  assertTrue(
    not File.fileExists(Path.join(Path.join(root, "bin"), "Cycle.dll")),
    "buildProject: the refused dotnet build wrote no output artifact"
  )
}
