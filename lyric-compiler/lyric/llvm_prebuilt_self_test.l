//! llvm_prebuilt_self_test.l - Lyric.LlvmPrebuilt: the build record of a prebuilt native library round-trips,
//! and the ABI (B0067) and dependency drift (B0068) checks refuse exactly what they should.
@test_module
package Lyric.LlvmPrebuiltSelfTest

import Std.Core
import Std.Collections
import Std.String as Str
import Std.Testing
import Lyric.LlvmPrebuilt

func one(x: in String): List[String] {
  val l: List[String] = newList()
  l.add(x)
  l
}

func sample(): NativeBuildRecord {
  val dtors: List[NativeDtorEntry] = newList()
  dtors.add(NativeDtorEntry(typeName = "Handle", symbol = "close_handle"))
  val refs: List[NativeDeclRef] = newList()
  refs.add(NativeDeclRef(key = "Dep::f(Int,Int)", hash = "abc"))
  val deps: List[NativeDependency] = newList()
  deps.add(NativeDependency(pkg = "Dep", decls = refs))
  NativeBuildRecord(
    pkg = "Lib",
    rtAbi = 1,
    nativeAbi = 1,
    llvmMajor = 18,
    compiler = "0.1.0 \"quoted\" \\ back",
    imports = one("Std.Core"),
    stdPackages = one("Std.Core"),
    stdSymbols = one("Std.Core.f.1"),
    linkLibs = one("m"),
    dtors = dtors,
    depends = deps
  )
}

test "a build record reads back as written" {
  val text = renderNativeRecord(sample())
  match parseNativeRecord(text) {
    case Ok(r) -> {
      assertEqual(renderNativeRecord(r), text)
      assertEqual(r.compiler, "0.1.0 \"quoted\" \\ back")
      assertEqual(r.depends[0].decls[0].key, "Dep::f(Int,Int)")
      assertEqual(r.dtors[0].symbol, "close_handle")
    }
    case Err(why) -> fail(why)
  }
}

test "a record of another format, or with an unknown key, is refused" {
  val bad = Str.replace(renderNativeRecord(sample()), "format = 1", "format = 2")
  assertTrue(isErr(parseNativeRecord(bad)))
  assertTrue(isErr(parseNativeRecord("format = 1\nsurprise = 1\n")))
}

test "each ABI integer that differs is B0067" {
  assertEqual(abiMismatchErrors(sample(), 1, 1).count, 0)
  assertTrue(Str.contains(abiMismatchErrors(sample(), 2, 1)[0], "B0067"))
  assertEqual(abiMismatchErrors(sample(), 2, 2).count, 2)
}

test "a dependency the build does not have is B0068" {
  val none: Map[String, NativeDepIface] = newMap()
  val errors = dependencyDriftErrors(sample(), none)
  assertEqual(errors.count, 1)
  assertTrue(Str.contains(errors[0], "B0068"))
}

test "a key belongs to the group of its top-level declaration" {
  assertEqual(declGroupKey("P::Box::get()"), "P::Box")
  assertEqual(declGroupKey("P::f(Int)"), "P::f(Int)")
  assertEqual(declPackage("A.B::x"), "A.B")
}
