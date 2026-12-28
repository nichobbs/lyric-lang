//! msil_stdlib_interfaces_self_test.l - the standard library read through its package interfaces on `--target dotnet`
//! (docs/70 phase 5c, D1551).
//!
//! A release install has no `lyric-stdlib/std/` source tree.  The compiler then loads the installed `Lyric.Stdlib.dll` as a
//! restored dependency: the checker reads `Std.*` declarations from its package interfaces and `Tir.Mono` takes the bodies of
//! the generic functions from the interface provider, as it does for any restored library (D1543 removes the generic bodies the
//! contract metadata used to carry, so the interface is the only place they live).  The checkout every test runs in always has
//! a stdlib source directory, so each program here is built with an EMPTY stdlib source list and the artifacts
//! `Emitter.loadCompiledStdlibArtifacts(false)` returns, which is the call a release install makes.
//!
//! Each program calls generic functions of the standard library and the test asserts what the built assembly prints:
//! `unwrapOr` (a union-typed generic), `mapKeys`/`mapGet` (generics over the kernel `Map`), `sort` (a generic with an `ensures:`
//! clause whose body reaches private generic helpers, the hidden functions of the interface) and a generic that returns another
//! `Std.Core` generic type.  The same programs run in `jvm_stdlib_compiled_bundle_self_test.l` against a compiled JVM bundle.
//!
//! Run via `lyric test lyric-compiler/lyric/msil_stdlib_interfaces_self_test.l`.
@test_module
package Lyric.MsilStdlibInterfacesSelfTest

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
import Lyric.RestoredPackages as RP
import Msil.Bridge
import Msil.Codegen.{isSdkStdlibArtifactMsil}
import Lyric.Emitter as Emitter
import Lyric.DotnetTarget as DT

func freshTempDir(label: in String): String {
  val base = Environment.getVarOrDefault(
    "TMPDIR",
    Environment.getVarOrDefault("TEMP", Environment.getVarOrDefault("TMP", "/tmp"))
  )
  val root = Path.join(base, "lyric-msil-stdlib-iface-" + label + "-" + uuidToString(newUuid()))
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

func runDll(dllPath: in String): Capture.CaptureResult {
  val base = Path.basename(dllPath)
  val stem = if base.endsWith(".dll") { base.substring(0, base.length - 4) } else { base }
  match File.writeText(Path.join(Path.dirname(dllPath), stem + ".runtimeconfig.json"), DT.runtimeConfigJson("")) {
    case Ok(_) -> ()
    case Err(_) -> ()
  }
  val args: List[String] = newList()
  args.add("exec")
  args.add(dllPath)
  Capture.runCaptureWithDiagnostics("dotnet", args, "")
}

/// `source` built as one package against the installed compiled standard library alone, then run.
func buildAndRun(label: in String, source: in String): Capture.CaptureResult {
  val dir = freshTempDir(label)
  defer {
    cleanup(dir)
  }
  val arts = Emitter.loadCompiledStdlibArtifacts(false)
  assertTrue(arts.count > 0, label + ": the compiled standard library loads (run `make lyric` first)")
  val noSources: List[String] = newList()
  val noDefines: List[String] = newList()
  val dllPath = Path.join(dir, "App.dll")
  val ok = compileToMsilWithVersion(source, dllPath, noSources, "", noDefines, "app.l", true, arts)
  assertTrue(ok, label + ": builds against the compiled standard library with no stdlib source")
  Emitter.copyStdlibDllsBeside(dllPath, Emitter.findCompiledStdlibDir())
  runDll(dllPath)
}

test "unwrapOr specialises from the interface the compiled stdlib carries" {
  val src = "package App\n\nimport Std.Core\n\nfunc main(): Int {\n" + "  val none: Option[Int] = None\n" +
    "  val some: Option[Int] = Some(value = 7)\n" +
    "  println(unwrapOr(none, 42))\n" +
    "  println(unwrapOr(some, 0))\n" +
    "  val s: Option[String] = None\n" +
    "  println(unwrapOr(s, \"fallback\"))\n" +
    "  0\n}\n"
  val r = buildAndRun("unwrap", src)
  assertEqualInt(r.exitCode, 0, "unwrapOr: exit 0 (stderr=" + r.stderr + ")")
  assertEqual(Str.trim(r.stdout), "42\n7\nfallback", "unwrapOr: prints the default, the value and a String default")
}

test "mapKeys and mapGet specialise over the kernel Map" {
  val src = "package App\n\nimport Std.Core\nimport Std.Collections\n\nfunc main(): Int {\n" +
    "  val m: Map[String, Int] = newMap()\n" +
    "  m.add(\"a\", 1)\n" +
    "  m.add(\"b\", 2)\n" +
    "  val ks = mapKeys(m)\n" +
    "  println(ks.count)\n" +
    "  println(unwrapOr(mapGet(m, \"b\"), -1))\n" +
    "  println(unwrapOr(mapGet(m, \"z\"), -1))\n" +
    "  0\n}\n"
  val r = buildAndRun("maps", src)
  assertEqualInt(r.exitCode, 0, "maps: exit 0 (stderr=" + r.stderr + ")")
  assertEqual(Str.trim(r.stdout), "2\n2\n-1", "maps: key count, a present and an absent key")
}

test "sort, a generic with an ensures clause that reaches private helpers, runs from the interface body" {
  val src = "package App\n\nimport Std.Core\nimport Std.Sort\n\n" +
    "func cmp(a: Int, b: Int): Int {\n  if a < b { -1 } else if a > b { 1 } else { 0 }\n}\n\n" +
    "func main(): Int {\n" +
    "  val sorted = sort([5, 3, 9, 1, 4], cmp)\n" +
    "  println(sorted.length)\n" +
    "  println(sorted[0])\n" +
    "  println(sorted[4])\n" +
    "  0\n}\n"
  val r = buildAndRun("sort", src)
  assertEqualInt(r.exitCode, 0, "sort: exit 0 (stderr=" + r.stderr + ")")
  assertEqual(Str.trim(r.stdout), "5\n1\n9", "sort: length, smallest and largest element")
}

test "Std.Buffer generics with quantified ensures: clauses specialise from the interface (#10368)" {
  val src = "package App\n\nimport Std.Core\nimport Std.Buffer\n\nfunc main(): Int {\n" +
    "  val b: buffer[Int] = filled(3, 7)\n  val s = view(grow(b, 4, 1), 2, 4)\n" +
    "  println(s[0] * 100 + s[1] * 10 + b.length)\n  0\n}\n"
  val r = buildAndRun("buffer", src)
  assertEqualInt(r.exitCode, 0, "buffer: exit 0 (stderr=" + r.stderr + ")")
  assertEqual(Str.trim(r.stdout), "713", "buffer: the specialised generics run")
}

test "a derived operator of a stdlib record survives its interface" {
  val src = "package App\n\nimport Std.Core\nimport Std.Linalg\n\n" + "func main(): Int {\n" +
    "  val a = Vec3(x = 1.0, y = 2.0, z = 3.0)\n" +
    "  println(toString((a + a).x))\n" +
    "  0\n}\n"
  val r = buildAndRun("derive", src)
  assertEqualInt(r.exitCode, 0, "derive: exit 0 (stderr=" + r.stderr + ")")
  assertEqual(Str.trim(r.stdout), "2", "derive: component-wise addition")
}

test "a package of a project builds against the compiled stdlib as a restored dependency" {
  val dir = freshTempDir("project")
  defer {
    cleanup(dir)
  }
  val arts = Emitter.loadCompiledStdlibArtifacts(false)
  assertTrue(arts.count > 0, "project: the compiled standard library loads")
  val packages: List[ProjectPackagePayload] = newList()
  val srcs: List[String] = newList()
  srcs.add(
    "package Proj.App\n\nimport Std.Core\n\nfunc main(): Int {\n  val o: Option[Int] = None\n  println(unwrapOr(o, 42))\n  0\n}\n"
  )
  packages.add(ProjectPackagePayload(name = "Proj.App", sources = srcs))
  val noSources: List[String] = newList()
  val noFeatures: List[String] = newList()
  val noNuget: List[String] = newList()
  val noTemplates: List[ProjectPackagePayload] = newList()
  val noDefines: List[String] = newList()
  val dllPath = Path.join(dir, "Proj.dll")
  val ok = compileProjectToMsilWithRestoredAndVersion(
    packages,
    "Proj",
    dllPath,
    noSources,
    noFeatures,
    noFeatures,
    arts,
    noNuget,
    "",
    noTemplates,
    noDefines,
    true
  )
  assertTrue(ok, "project: builds against the compiled standard library with no stdlib source")
  Emitter.copyStdlibDllsBeside(dllPath, Emitter.findCompiledStdlibDir())
  val r = runDll(dllPath)
  assertEqualInt(r.exitCode, 0, "project: exit 0 (stderr=" + r.stderr + ")")
  assertEqual(Str.trim(r.stdout), "42", "project: unwrapOr specialised from the interface")
}

func packageNamed(pkgs: in List[ImportedPackage], name: in String): ImportedPackage {
  for p in pkgs {
    if p.name == name {
      return p
    }
  }
  panic("packageNamed: '" + name + "' not among " + toString(pkgs.count) + " standard-library packages")
}

test "the checker reads async and imports of Std packages from their interfaces" {
  val arts = Emitter.loadCompiledStdlibArtifacts(false)
  val noSources: List[String] = newList()
  val pkgs = stdlibImportedPackagesFromSourcesAndArtifacts(noSources, arts)
  val http = packageNamed(pkgs, "Std.Http")
  var sawAsync = false
  for it in http.items {
    match it.kind {
      case IFunc(decl) -> if decl.name == "sendAsync" and decl.isAsync { sawAsync = true }
      case _ -> ()
    }
  }
  assertTrue(sawAsync, "Std.Http.sendAsync keeps its async marker (#6372), which registerStdlibFunc trusts")
  val coll = packageNamed(pkgs, "Std.Collections")
  var wholeHost = false
  for w in coll.wholeImports {
    if w == "Std.CollectionsHost" {
      wholeHost = true
    }
  }
  assertTrue(wholeHost, "Std.Collections imports Std.CollectionsHost whole, so List and newList resolve (#7617)")
}

// The standard library is the assembly the SDK ships, whatever a package is called: `lyric-logging` is the package `Std.Logging`
// in its own assembly, an ordinary restored library whose tokens `registerRestoredArtifactTokens` must register.
test "an artifact is the standard library by its assembly, not by a Std. name" {
  val arts = Emitter.loadCompiledStdlibArtifacts(false)
  assertTrue(arts.count > 0, "the compiled standard library loads")
  assertTrue(isSdkStdlibArtifactMsil(arts[0]), "an artifact of Lyric.Stdlib.dll is the standard library")
  val logging = arts[0].copy(packageName = "Std.Logging", dllPath = "/libs/Std.Logging.dll")
  assertTrue(not isSdkStdlibArtifactMsil(logging), "a Std.-named package of another assembly is a restored library")
}

func hasPackage(arts: in List[RP.LoadedArtifact], name: in String): Bool {
  for a in arts {
    if a.packageName == name {
      return true
    }
  }
  false
}

// A build reads only the packages it can reach (#10276): the `Std.*` names it writes, `Std.Core`, `Std.Collections` and what those
// import, transitively.  A feature whose expansion adds imports of its own reads every package.
test "a build reads the import closure of its sources, every package when a feature adds imports" {
  val everything = Emitter.loadCompiledStdlibArtifacts(false)
  val plain: List[String] = newList()
  plain.add("package P\n\nimport Std.Core\nimport Std.Sort\n\nfunc main(): Int { 0 }\n")
  val some = Emitter.loadCompiledStdlibArtifactsFor(false, plain)
  assertTrue(some.count > 0 and some.count < everything.count, "fewer packages than the whole library")
  assertTrue(hasPackage(some, "Std.Core"), "Std.Core")
  assertTrue(hasPackage(some, "Std.Sort"), "a package the source imports")
  assertTrue(hasPackage(some, "Std.CollectionsHost"), "a package a seed package imports whole")
  assertTrue(not hasPackage(some, "Std.Http"), "a package nothing reaches")
  val featured: List[String] = newList()
  featured.add("package P\n\n@plugin\nrecord R {\n}\n")
  assertEqualInt(
    Emitter.loadCompiledStdlibArtifactsFor(false, featured).count,
    everything.count,
    "a plugin reads every package"
  )
}
