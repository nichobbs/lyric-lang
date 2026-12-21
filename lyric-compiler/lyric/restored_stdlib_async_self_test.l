//! restored_stdlib_async_self_test.l - the compiled-stdlib build keeps `async` and imports of `Std.*` (#6372, #7617).
//!
//! A release-installed toolchain has no `lyric-stdlib/std/` source tree to compile `Std.*` from.  It reads the installed
//! `Lyric.Stdlib.dll` as a restored dependency (`Lyric.Emitter.compiledStdlibArtifacts`, docs/70 phase 5c, D1551): the checker
//! takes each package's declarations from the package interface the assembly embeds.  `Msil.Codegen.registerStdlibFunc` trusts a
//! declaration's `isAsync` flag to decide whether to Task-wrap the cross-assembly `MemberRef` return type (#6372: a lost flag
//! mis-encoded every `Std.*` async call as synchronous), and D141's bare-name rule reaches `List`/`newList` through
//! `Std.Collections`' whole import of `Std.CollectionsHost` (#7617: an import-free package hid them).
//!
//! This test builds against the REAL `Lyric.Stdlib.dll` this checkout's own bootstrap produced (found by the same
//! `findCompiledStdlibDir` search a release install uses) and asserts both survive in the packages the checker reads.
//!
//! Run via `lyric test lyric-compiler/lyric/restored_stdlib_async_self_test.l` (imports `Lyric.Emitter` and `Msil.Bridge`,
//! compiler packages; in the CI batch `scripts/ci/compiler-self-tests-batch.sh`).
@test_module
package Lyric.RestoredStdlibAsyncSelfTest

import Std.Core
import Std.Collections
import Std.Testing
import Std.String as Str
import Std.Errors
import Std.File as File
import Std.Path as Path
import Std.Environment as Environment
import Std.Uuid
import Lyric.Emitter as Emitter
import Lyric.Parser
import Lyric.TypeChecker
import Msil.Bridge

func stdlibPackages(): List[ImportedPackage] {
  val arts = Emitter.loadCompiledStdlibArtifacts(false)
  assertTrue(
    arts.count > 0,
    "restored_stdlib: the compiled standard library loads (Lyric.Stdlib.dll must be findable via findCompiledStdlibDir - run `make lyric` first)"
  )
  val noSources: List[String] = newList()
  stdlibImportedPackagesFromSourcesAndArtifacts(noSources, arts)
}

func findPackage(pkgs: in List[ImportedPackage], name: in String): ImportedPackage {
  for p in pkgs {
    if p.name == name {
      return p
    }
  }
  panic("findPackage: '" + name + "' not among " + toString(pkgs.count) + " standard-library packages")
}

func findFunc(pkg: in ImportedPackage, name: in String): FunctionDecl {
  for it in pkg.items {
    match it.kind {
      case IFunc(decl) -> if decl.name == name { return decl }
      case _ -> ()
    }
  }
  panic("findFunc: '" + name + "' not found in " + pkg.name)
}

test "the compiled-stdlib build keeps async on Std.Http.sendAsync (#6372)" {
  val http = findPackage(stdlibPackages(), "Std.Http")
  assertTrue(
    findFunc(http, "sendAsync").isAsync,
    "restored_stdlib_async: Std.Http.sendAsync must carry isAsync = true, or registerStdlibFunc encodes a synchronous cross-assembly MemberRef against the real async method"
  )
}

test "the compiled-stdlib build keeps async on Std.Http.HttpResponse.bodyText (#6372)" {
  val http = findPackage(stdlibPackages(), "Std.Http")
  assertTrue(
    findFunc(http, "HttpResponse.bodyText").isAsync,
    "restored_stdlib_async: Std.Http.HttpResponse.bodyText must carry isAsync = true"
  )
}

test "the compiled-stdlib build keeps Std.Collections' whole import of Std.CollectionsHost (#7617)" {
  val coll = findPackage(stdlibPackages(), "Std.Collections")
  var whole = false
  for w in coll.wholeImports {
    if w == "Std.CollectionsHost" {
      whole = true
    }
  }
  assertTrue(whole, "restored_stdlib: Std.Collections must import Std.CollectionsHost whole")
}

test "a program using List compiles against the compiled-bundle stdlib (#7617)" {
  val arts = Emitter.loadCompiledStdlibArtifacts(false)
  val noSources: List[String] = newList()
  val noDefines: List[String] = newList()
  val tmp = Environment.getVarOrDefault(
    "TMPDIR",
    Environment.getVarOrDefault("TEMP", Environment.getVarOrDefault("TMP", "/tmp"))
  )
  val dir = Path.join(tmp, "lyric-restored-stdlib-" + uuidToString(newUuid()))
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
  val program = "package RestoredStdlibListRepro\n\nimport Std.Core\nimport Std.Collections\n\n" +
    "func main(): Int {\n  val xs: List[String] = newList()\n  xs.add(\"a\")\n  xs.count\n}\n"
  assertTrue(
    compileToMsilWithVersion(
      program,
      Path.join(dir, "RestoredStdlibListRepro.dll"),
      noSources,
      "",
      noDefines,
      "",
      true,
      arts
    ),
    "restored_stdlib: `import Std.Collections` + List/newList must type-check against the compiled-bundle stdlib"
  )
}
