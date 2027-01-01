//! llvm_prebuilt_self_test.l - Lyric.LlvmPrebuilt: the build record of a prebuilt native library round-trips,
//! and the ABI (B0067) and dependency drift (B0068) checks refuse exactly what they should.
@test_module
package Lyric.LlvmPrebuiltSelfTest

import Std.Core
import Std.Collections
import Std.String as Str
import Std.Testing
import Lyric.LlvmPrebuilt
import Lyric.WasmGlue.{wasmModuleImports}
import Lyric.Symbols
import Lyric.Iface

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
  deps.add(NativeDependency(pkg = "Dep", version = "1.2.0", decls = refs))
  NativeBuildRecord(
    pkg = "Lib",
    version = "2.1.0",
    rtAbi = 1,
    nativeAbi = 1,
    interfaceHash = "1f",
    archiveHash = "2e",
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
      assertEqual(renderNativeRecord(r), text, "the text is unchanged")
      assertEqual(r.compiler, "0.1.0 \"quoted\" \\ back", "quotes and backslashes")
      assertEqual(r.depends[0].decls[0].key, "Dep::f(Int,Int)", "the declaration key")
      assertEqual(r.dtors[0].symbol, "close_handle", "the destructor symbol")
      assertEqual(r.version, "2.1.0", "the library version")
      assertEqual(r.depends[0].version, "1.2.0", "the dependency version")
    }
    case Err(why) -> assertTrue(false, why)
  }
}

test "host imports read back as written, and a malformed entry is refused" {
  val imports: List[NativeWasmImport] = newList()
  val names: List[String] = newList()
  names.add("text")
  names.add("n")
  val kinds: List[String] = newList()
  kinds.add("String")
  kinds.add("Int")
  imports.add(
    NativeWasmImport(name = "shout", ret = "Task:String", paramNames = names, params = kinds, module = "npm:@scope/pkg")
  )
  imports.add(NativeWasmImport(name = "now", ret = "Long", paramNames = newList(), params = newList(), module = "env"))
  val text = renderNativeRecord(sample().copy(wasmImports = imports))
  match parseNativeRecord(text) {
    case Ok(r) -> {
      assertEqual(renderNativeRecord(r), text, "the text is unchanged")
      assertEqual(r.wasmImports[0].module, "npm:@scope/pkg", "the module")
      assertEqual(r.wasmImports[0].params[1], "Int", "the parameter kinds")
      assertEqualInt(r.wasmImports[1].params.count, 0, "no parameters")
    }
    case Err(why) -> assertTrue(false, why)
  }
  assertTrue(isErr(parseNativeRecord(Str.replace(text, "shout|Task:String|", "shout|"))), "a malformed entry")
}

test "a record of another format, or with an unknown key, is refused" {
  val bad = Str.replace(renderNativeRecord(sample()), "format = 1", "format = 2")
  assertTrue(isErr(parseNativeRecord(bad)), "another format")
  assertTrue(isErr(parseNativeRecord("format = 1\nsurprise = 1\n")), "an unknown key")
}

test "each ABI integer that differs is B0067" {
  assertEqualInt(abiMismatchErrors(sample(), 1, 1).count, 0, "matching ABIs")
  assertTrue(Str.contains(abiMismatchErrors(sample(), 2, 1)[0], "B0067"), "the runtime ABI")
  assertEqualInt(abiMismatchErrors(sample(), 2, 2).count, 2, "both ABIs")
}

test "a dependency the build does not have is B0068" {
  val none: Map[String, NativeDepIface] = newMap()
  val errors = dependencyDriftErrors(sample(), none)
  assertEqualInt(errors.count, 1, "one error")
  assertTrue(Str.contains(errors[0], "B0068"), "the code")
}

func emptyIface(): Iface {
  val header = IfHeader(
    formatVersion = ifaceFormatVersion,
    pkg = "Dep",
    builtAgainst = newList(),
    verification = IfRuntimeChecked,
    consumerAnnotations = newList(),
    targets = newList()
  )
  Iface(header = header, decls = newList(), reexports = newList(), linkage = newList())
}

func depAt(version: in String, hash: in String): Map[String, NativeDepIface] {
  val hashes: Map[String, String] = newMap()
  hashes["Dep::f(Int,Int)"] = hash
  val deps: Map[String, NativeDepIface] = newMap()
  deps["Dep"] = NativeDepIface(
    iface = emptyIface(),
    interner = newDefPathInterner(),
    hashes = hashes,
    version = version
  )
  deps
}

test "B0068 names the version the library was compiled against and the one this build has" {
  val none: Map[String, NativeDepIface] = newMap()
  assertTrue(Str.contains(dependencyDriftErrors(sample(), none)[0], "'Dep' 1.2.0"), "a missing dependency")
  val changed = dependencyDriftErrors(sample(), depAt("1.3.0", "def"))
  assertEqualInt(changed.count, 1, "one changed declaration")
  assertTrue(Str.contains(changed[0], "'Dep' 1.2.0"), changed[0])
  assertTrue(Str.contains(changed[0], "this build has 'Dep' 1.3.0"), changed[0])
  val unknown = dependencyDriftErrors(sample(), depAt("", "def"))
  assertTrue(not Str.contains(unknown[0], "this build has"), unknown[0])
}

test "a dependency record carries the version of the dependency referenced" {
  val referenced = one("Dep::f(Int,Int)")
  val recorded = referencedDependencies(referenced, depAt("1.3.0", "def"))
  assertEqualInt(recorded.count, 1, "one dependency")
  assertEqual(recorded[0].version, "1.3.0", "its version")
}

test "a dependency built from source is left to the check of its interface" {
  val none: Map[String, NativeDepIface] = newMap()
  val fromSource: Map[String, Bool] = newMap()
  fromSource["Dep"] = true
  assertEqualInt(dependencyDriftErrors(sample(), none, fromSource).count, 0, "not missing")
}

test "a key belongs to the group of its top-level declaration" {
  assertEqual(declGroupKey("P::Box::get()"), "P::Box", "a member")
  assertEqual(declGroupKey("P::f(Int)"), "P::f(Int)", "a function")
  assertEqual(declPackage("A.B::x"), "A.B", "the package")
}

func method(name: in String, position: in Int): IfDecl {
  val segs: List[String] = newList()
  segs.add("Named")
  segs.add(name)
  IfDecl(
    path = DefPath(pkg = "Dep", segments = segs),
    kind = IfKMethod,
    vis = IfPublic,
    detail = IfDNone,
    attrs = noAttrs(position)
  )
}

func namedHash(first: in Int, second: in Int): String {
  val decls: List[IfDecl] = newList()
  decls.add(method("greet", first))
  decls.add(method("name", second))
  val header = IfHeader(
    formatVersion = ifaceFormatVersion,
    pkg = "Dep",
    builtAgainst = newList(),
    verification = IfRuntimeChecked,
    consumerAnnotations = newList(),
    targets = newList()
  )
  val i = Iface(header = header, decls = decls, reexports = newList(), linkage = newList())
  match mapGet(declHashes(i, newDefPathInterner()), "Dep::Named") {
    case Some(h) -> h
    case None -> ""
  }
}

test "methods declared in another order hash differently, so a reordered vtable is B0068" {
  assertTrue(namedHash(0, 1) != namedHash(1, 0), "swapped methods")
  assertEqual(namedHash(0, 1), namedHash(4, 9), "only the order of the methods counts")
}

test "--lto refuses bitcode from a newer LLVM only (B0078)" {
  assertTrue(isSome(ltoVersionProblem("Np.A", 20, 18)), "newer")
  assertTrue(isNone(ltoVersionProblem("Np.A", 18, 20)), "older is readable")
  assertTrue(isNone(ltoVersionProblem("Np.A", 18, 18)), "the same")
  assertTrue(isNone(ltoVersionProblem("Np.A", 18, 0)), "an unknown local version")
}

test "clang --version gives the upstream LLVM major, Apple's numbering mapped (D1586)" {
  assertEqualInt(
    llvmMajorOfClangVersion("Ubuntu clang version 18.1.3 (1ubuntu1)\nTarget: x86_64-pc-linux-gnu\n"),
    18,
    "Ubuntu"
  )
  assertEqualInt(
    llvmMajorOfClangVersion("clang version 22.1.0-wasi-sdk (https://github.com/llvm/llvm-project)\n"),
    22,
    "wasi-sdk"
  )
  assertEqualInt(llvmMajorOfClangVersion("Homebrew clang version 19.1.7\n"), 19, "Homebrew")
  assertEqualInt(llvmMajorOfClangVersion("Apple clang version 13.0.0 (clang-1300.0.29.30)\n"), 12, "Xcode 13.0")
  assertEqualInt(llvmMajorOfClangVersion("Apple clang version 13.1.6 (clang-1316.0.21.2)\n"), 13, "Xcode 13.3")
  assertEqualInt(llvmMajorOfClangVersion("Apple clang version 14.0.0 (clang-1400.0.29.202)\n"), 14, "Xcode 14.0")
  assertEqualInt(llvmMajorOfClangVersion("Apple clang version 14.0.3 (clang-1403.0.22.14.1)\n"), 15, "Xcode 14.3")
  assertEqualInt(llvmMajorOfClangVersion("Apple clang version 15.0.0 (clang-1500.0.40.1)\n"), 16, "Xcode 15")
  assertEqualInt(llvmMajorOfClangVersion("Apple clang version 16.0.0 (clang-1600.0.26.3)\n"), 17, "Xcode 16.0")
  assertEqualInt(llvmMajorOfClangVersion("Apple clang version 17.0.0 (clang-1700.0.13.3)\n"), 19, "Xcode 16.3")
  assertEqualInt(llvmMajorOfClangVersion("Apple clang version 21.0.0 (clang-2100.1.1.101)\n"), 21, "Xcode 26.4")
  assertEqualInt(llvmMajorOfClangVersion("not a compiler"), 0, "no version")
}

func bytesOf(xs: in List[Int]): slice[Byte] {
  val b: List[Byte] = newList()
  for x in xs {
    b.add(x.toByte())
  }
  b.toArray()
}

func ints(xs: in slice[Int]): List[Int] {
  val l: List[Int] = newList()
  for x in xs {
    l.add(x)
  }
  l
}

test "wasm imports are read from a module's import section, past memory and table entries" {
  // magic, version; import section (id 2) with a memory `a.m` (min 1), a table `a.t` and a function `host.f`.
  val module = ints(
    [
      0,
      97,
      115,
      109,
      1,
      0,
      0,
      0,
      2,
      25,
      3,
      1,
      97,
      1,
      109,
      2,
      0,
      1,
      1,
      97,
      1,
      116,
      1,
      112,
      0,
      0,
      4,
      104,
      111,
      115,
      116,
      1,
      102,
      0,
      0
    ]
  )
  match wasmModuleImports(bytesOf(module)) {
    case Some(m) -> {
      assertTrue(m.containsKey("host\u{0000}f"), "the function")
      assertTrue(m.containsKey("a\u{0000}m"), "the memory")
      assertEqualInt(m.count, 3, "three imports")
    }
    case None -> assertTrue(false, "the module was not read")
  }
}

test "bytes that are not a wasm module, or end inside the import section, give nothing" {
  assertTrue(isNone(wasmModuleImports(bytesOf(ints([1, 2, 3, 4, 5, 6, 7, 8])))), "no magic")
  assertTrue(isNone(wasmModuleImports(bytesOf(ints([0, 97, 115, 109, 1, 0, 0, 0, 2, 9, 1, 4, 104])))), "truncated")
}
