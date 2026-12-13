//! default_arg_cross_package_self_test.l - cross-package default arguments on dotnet (restored DLL) and the JVM.
//! A call that leaves out a defaulted record field or parameter of another package takes the default the
//! declaring package carries, a bare `[]` or `None` included (#10013): the builder places the carried
//! expression at the call, so the consumer needs neither the declaring source nor an AST fallback.
@test_module
package Lyric.DefaultArgCrossPackageSelfTest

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

func tempDir(label: in String): String {
  val base = Environment.getVarOrDefault(
    "TMPDIR",
    Environment.getVarOrDefault("TEMP", Environment.getVarOrDefault("TMP", "/tmp"))
  )
  val root = Path.join(base, "lyric-da-xpkg-" + label + "-" + uuidToString(newUuid()))
  match File.createDir(root) {
    case Ok(_) -> ()
    case Err(e) -> panic("cannot create temp dir " + root + ": " + IOError.message(e))
  }
  root
}

func write(path: in String, text: in String): Unit {
  match File.createDir(Path.dirname(path)) {
    case Ok(_) -> ()
    case Err(_) -> ()
  }
  match File.writeText(path, text) {
    case Ok(_) -> ()
    case Err(e) -> panic("cannot write " + path + ": " + IOError.message(e))
  }
}

func libToml(): String {
  "[package]\nname = \"hlib\"\nversion = \"0.1.0\"\n[project]\nname = \"HLib\"\n[project.packages]\n\"HLib\" = \"src\"\n"
}

func appToml(): String {
  "[package]\nname = \"happ\"\nversion = \"0.1.0\"\n[project]\nname = \"HApp\"\n[project.packages]\n\"App\" = \"src\"\n[dependencies]\nhlib = { path = \"../lib\" }\n"
}

// The `lyric` this test spawns: the repo's `bin/lyric` where `make lyric` made it, else the AOT binary the CI lane builds
// (`bootstrap/src/Lyric.Cli.Aot/bin/<config>/lyric`).
func lyricBinary(): String {
  val root = Environment.currentDirectory()
  val candidates: List[String] = newList()
  candidates.add("bin/lyric")
  candidates.add("bootstrap/src/Lyric.Cli.Aot/bin/Debug/lyric")
  candidates.add("bootstrap/src/Lyric.Cli.Aot/bin/Release/lyric")
  for rel in candidates {
    val p = Path.join(root, rel)
    if File.fileExists(p) {
      return p
    }
  }
  Path.join(root, "bin/lyric")
}

func runFor(target: in String, lib: in String, app: in String): Capture.CaptureResult {
  val dir = tempDir(target)
  defer {
    match File.deleteDirRecursive(dir) {
      case Ok(_) -> ()
      case Err(_) -> ()
    }
  }
  write(Path.join(dir, "lib/lyric.toml"), libToml())
  write(Path.join(dir, "lib/src/h.l"), lib)
  write(Path.join(dir, "app/lyric.toml"), appToml())
  write(Path.join(dir, "app/src/main.l"), app)
  val build: List[String] = newList()
  build.add("build")
  build.add("--target")
  build.add(target)
  build.add("--manifest")
  build.add(Path.join(dir, "lib/lyric.toml"))
  val lyric = lyricBinary()
  val built = Capture.runCaptureWithDiagnosticsTimeout(lyric, build, "", 300000)
  assertEqualInt(built.exitCode, 0, "the library builds:\n" + built.stderr)
  val args: List[String] = newList()
  args.add("run")
  args.add("--target")
  args.add(target)
  args.add("--manifest")
  args.add(Path.join(dir, "app/lyric.toml"))
  val r = Capture.runCaptureWithDiagnosticsTimeout(lyric, args, "", 300000)
  assertFalse(r.timedOut, "lyric run timed out")
  r
}

func libSource(): String {
  "package HLib\npub record Config {\n  name: String\n  tags: slice[String] = []\n  limit: Option[Int] = None\n}\npub func countAll(xs: in slice[String] = [], bonus: in Int = 3): Int { xs.length + bonus }\n"
}

func appSource(): String {
  "package App\nimport HLib\nimport Std.Core\nfunc show(c: in Config): String {\n  val l = match c.limit {\n    case Some(n) -> toString(n)\n    case None -> \"none\"\n  }\n  toString(c.tags.length) + \":\" + l\n}\nfunc main(): Int {\n  println(show(Config(name = \"a\")))\n  println(show(Config(name = \"b\", tags = [\"x\", \"y\"], limit = Some(4))))\n  println(toString(countAll()))\n  println(toString(countAll(xs = [\"q\"])))\n  0\n}\n"
}

func expectOutput(target: in String): Unit {
  val r = runFor(target, libSource(), appSource())
  assertEqualInt(r.exitCode, 0, "the consumer runs on " + target + ":\n" + r.stderr)
  assertTrue(
    Str.contains(r.stdout, "0:none\n2:4\n3\n4\n"),
    "the consumer takes the record field and parameter defaults of another package on " + target + ", got:\n" + r.stdout
  )
}

test "a default of another package's record field and function runs on dotnet" {
  expectOutput("dotnet")
}

test "a default of another package's record field and function runs on the JVM" {
  expectOutput("jvm")
}
