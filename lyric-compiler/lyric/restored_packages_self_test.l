//! restored_packages_self_test.l — exercises the `Lyric.RestoredPackages`
//! loader (#1229 Phase A.3.2).
//!
//! Run via `lyric test lyric-compiler/lyric/restored_packages_self_test.l`.
//! Replaces the F# SelfHostedRestoredPackagesTests.fs wrapper (#2580).
@test_module
package Lyric.RestoredPackages.SelfTest

import Std.Core
import Std.Collections
import Std.Testing
import Std.String as Str
import Std.Path as Path
import Std.Environment as Environment
import Std.File as File
import Std.Zip as Zip
import Std.Encoding as Encoding
import Lyric.ContractMeta as Meta
import Lyric.RestoredPackages
import Lyric.RestoredAgainst as Against
import Lyric.Iface.{Iface, IfHeader, IfRuntimeChecked, builtAgainstFor, encodeIface}
import Lyric.Symbols.{newDefPathInterner}
import Lyric.Parser

func selfDllPath(): String {
  Path.join(Environment.appBaseDirectory(), "restored_packages_self_test.dll")
}

// Happy path: the running test PE has an embedded `Lyric.Contract`
// (every Lyric-emitted assembly does), so the loader returns one
// artifact with a populated package name.
func testLoadRunningPe(): Unit {
  match loadRestoredPackage(selfDllPath()) {
    case Err(e) -> panic("load_running_pe: " + errorMessage(e))
    case Ok(artifacts) -> {
      assertTrue(artifacts.count >= 1, "load_running_pe: at least one artifact")
      val a = artifacts[0]
      assertTrue(Str.isNotEmpty(a.packageName), "load_running_pe: packageName non-empty")
      assertEqual(a.dllPath, selfDllPath(), "load_running_pe: dllPath round-trips")
      // contract.packageName is the source of truth for legacy-form
      // resources — confirm it lines up with the artifact's name.
      assertEqual(
        a.contract.packageName,
        a.packageName,
        "load_running_pe: artifact.packageName matches contract.packageName"
      )
    }
  }
}

// Missing path → DllMissing error.
func testMissingFileError(): Unit {
  match loadRestoredPackage("/definitely/does/not/exist.dll") {
    case Ok(_) -> panic("missing_file: expected Err")
    case Err(e) -> {
      match e {
        case DllMissing(p) -> assertEqual(p, "/definitely/does/not/exist.dll", "missing_file: path round-trips")
        case _ -> panic("missing_file: expected DllMissing, got: " + errorMessage(e))
      }
    }
  }
}

// errorMessage produces a non-empty string for each variant — pinning
// the diagnostic surface.
func testErrorMessageVariants(): Unit {
  val m1 = errorMessage(DllMissing(path = "/x.dll"))
  assertTrue(Str.contains(m1, "/x.dll"), "error_message: DllMissing mentions path")
  val m2 = errorMessage(NoContractResource(path = "/y.dll"))
  assertTrue(Str.contains(m2, "/y.dll"), "error_message: NoContractResource mentions path")
  val m3 = errorMessage(MalformedContract(path = "/z.dll", pkgKey = "Foo"))
  assertTrue(Str.contains(m3, "/z.dll"), "error_message: MalformedContract mentions path")
  assertTrue(Str.contains(m3, "Foo"), "error_message: MalformedContract mentions pkgKey")
}

// ─────────────────────────────────────────────────────────────────────────────
// §3. Loading an artifact (D1565)
// ─────────────────────────────────────────────────────────────────────────────
func mkContract(name: in String): Meta.Contract {
  Meta.Contract(
    packageName = name,
    version = "1.0.0",
    level = "runtime_checked",
    purity = "",
    formatVersion = 2,
    decls = newList(),
    dependencies = newList(),
    imports = newList(),
    wholeImports = newList(),
    selectedImports = newList(),
    contractHash = ""
  )
}

func mkArtifact(contract: in Meta.Contract): RestoredArtifact {
  RestoredArtifact(
    packageName = contract.packageName,
    version = "1.0.0",
    dllPath = "/tmp/" + contract.packageName + ".dll",
    contract = contract
  )
}

func contractWithImports(purity: in String): Meta.Contract {
  val c = mkContract("App.Model")
  val whole: List[String] = newList()
  whole.add("Std.Json")
  val selected: List[String] = newList()
  selected.add("Std.Core::Option")
  selected.add("Std.Core::Result")
  Meta.Contract(
    packageName = c.packageName,
    version = c.version,
    level = c.level,
    purity = purity,
    formatVersion = c.formatVersion,
    decls = c.decls,
    dependencies = c.dependencies,
    imports = whole,
    wholeImports = whole,
    selectedImports = selected,
    contractHash = c.contractHash
  )
}

func fileAnnotationNames(f: in SourceFile): List[String] {
  val names: List[String] = newList()
  for a in f.fileAnnotations {
    names.add(a.name.segments[a.name.segments.count - 1])
  }
  names
}

test "a shipped artifact's source carries the package class and the recorded imports (#7617, D149)" {
  match loadShippedArtifact(mkArtifact(contractWithImports("pure"))) {
    case Err(e) -> assertTrue(false, errorMessage(e))
    case Ok(a) -> {
      assertTrue(a.shipped, "shipped with the compiler (D1559)")
      assertEqualInt(a.source.items.count, 0, "items come from the interface")
      assertEqualInt(a.source.imports.count, 2, "a whole import and the grouped selective one")
      assertTrue(fileAnnotationNames(a.source).contains("pure"), "@pure on the package line")
    }
  }
}

test "a dependency's source carries the package class and no imports" {
  match loadArtifact(mkArtifact(contractWithImports(""))) {
    case Err(e) -> assertTrue(false, errorMessage(e))
    case Ok(a) -> {
      assertFalse(a.shipped, "a restored dependency is not marked shipped")
      assertEqualInt(a.source.imports.count, 0, "its imports are read from the contract")
      assertEqualInt(a.source.fileAnnotations.count, 0, "no class annotation when unclassified")
    }
  }
}

// I0014 (D1565): a library an older compiler built cannot be consumed.
func jarWithContractAndInterface(path: in String, image: in Option[slice[Byte]]): Unit {
  val files: List[Zip.ZipFile] = newList()
  files.add(
    Zip.ZipFile(
      name = "Lyric.Contract.P",
      data = Encoding.encodeUtf8("{\"packageName\":\"P\",\"version\":\"1.0\",\"decls\":[]}")
    )
  )
  match image {
    case Some(bytes) -> files.add(Zip.ZipFile(name = "META-INF/lyric/P.lyri", data = bytes))
    case None -> ()
  }
  match File.writeBytes(path, Zip.writeZip(files)) {
    case Ok(_) -> ()
    case Err(_) -> panic("could not write " + path)
  }
}

func i0014Message(image: in Option[slice[Byte]], label: in String): String {
  val dir = Path.join(Environment.getVarOrDefault("TMPDIR", "/tmp"), "lyric-d1565-self-test")
  if not File.dirExists(dir) {
    val _ = File.createDir(dir)
  }
  val jar = Path.join(dir, label + ".jar")
  jarWithContractAndInterface(jar, image)
  match loadRestoredPackageJvm(jar) {
    case Ok(_) -> panic(label + ": an artifact without a current interface is refused")
    case Err(e) -> errorMessage(e)
  }
}

test "a library with an older interface format is refused (I0014)" {
  val image: List[Byte] = newList()
  for b in [76u8, 89u8, 82u8, 73u8, 7u8, 0u8] {
    image.add(b)
  }
  val msg = i0014Message(Some(value = image.toArray()), "old")
  assertTrue(Str.contains(msg, "I0014"), msg)
  assertTrue(Str.contains(msg, "interface format 7, need 15"), msg)
  assertTrue(Str.contains(msg, "rebuild and republish"), msg)
}

test "a library with no interface is refused (I0014)" {
  val msg = i0014Message(None, "none")
  assertTrue(Str.contains(msg, "I0014"), msg)
  assertTrue(Str.contains(msg, "interface format none"), msg)
}

// D1572: an interface of format 16 records the package's imports, and the loader takes them from it.
func interfaceImage(version: in Int): slice[Byte] {
  val imports: List[String] = newList()
  imports.add("Std.String")
  val none: List[String] = newList()
  val iface = Iface(
    header = IfHeader(
      formatVersion = version,
      pkg = "P",
      builtAgainst = newList(),
      verification = IfRuntimeChecked,
      consumerAnnotations = none,
      targets = none,
      packageVersion = "2.3.4"
    ),
    decls = newList(),
    reexports = none,
    imports = imports,
    wholeImports = imports
  )
  match encodeIface(iface, newDefPathInterner()) {
    case Ok(b) -> b
    case Err(e) -> panic(e)
  }
}

func wholeImportsOf(version: in Int, label: in String): List[String] {
  val dir = Path.join(Environment.getVarOrDefault("TMPDIR", "/tmp"), "lyric-d1572-self-test")
  if not File.dirExists(dir) {
    val _ = File.createDir(dir)
  }
  val jar = Path.join(dir, label + ".jar")
  jarWithContractAndInterface(jar, Some(value = interfaceImage(version)))
  match loadRestoredPackageJvm(jar) {
    case Ok(arts) -> arts[0].contract.wholeImports
    case Err(e) -> panic(errorMessage(e))
  }
}

test "the imports of a format-16 library are read from its interface (D1572)" {
  val whole = wholeImportsOf(16, "f16")
  assertEqualInt(whole.count, 1, "from the interface")
  assertEqual(whole[0], "Std.String", "the imported package")
}

test "a format-15 library keeps the imports of its contract metadata (D1572)" {
  assertEqualInt(wholeImportsOf(15, "f15").count, 0, "the contract records none")
}

// D1573: a consumer takes a package's version from its interface, not from the contract metadata (which says 1.0 here).
test "the version of a format-16 library is read from its interface (D1573)" {
  val dir = Path.join(Environment.getVarOrDefault("TMPDIR", "/tmp"), "lyric-d1573-self-test")
  if not File.dirExists(dir) {
    val _ = File.createDir(dir)
  }
  val jar = Path.join(dir, "v.jar")
  jarWithContractAndInterface(jar, Some(value = interfaceImage(16)))
  val art = match loadRestoredPackageJvm(jar) { case Ok(arts) -> arts[0]; case Err(e) -> panic(errorMessage(e)) }
  assertEqual(art.version, "2.3.4", "from the interface")
  val loaded = match loadArtifact(art) { case Ok(a) -> a; case Err(e) -> panic(errorMessage(e)) }
  val deps: List[LoadedArtifact] = newList()
  deps.add(loaded)
  Against.reportStaleDependencies(deps, "")
  val against = builtAgainstFor(parse("package Q\n\nimport P\n").file.imports)
  assertEqualInt(against.count, 1, "one restored dependency")
  assertEqual(against[0].version, "2.3.4", "builtAgainst records the interface's version")
}

// ─────────────────────────────────────────────────────────────────────────────
// §4. Contract emission
// ─────────────────────────────────────────────────────────────────────────────
// The contract repr carries `async` (#6372).
func testBuildContractFromFileAsyncFuncCarriesAsyncKeyword(): Unit {
  val src = "package MyApp.AsyncLib\n\npub async func fetchAsync(x: in Int): Int {\n  x\n}\n"
  val pr = parse(src)
  val contract = Meta.buildContractFromFile(pr.file, "1.0.0")
  assertEqualInt(contract.decls.count, 1, "build_contract_async: exactly one decl")
  val d = contract.decls[0]
  assertTrue(
    Str.contains(d.repr, "pub async func fetchAsync"),
    "build_contract_async: repr carries the 'async' keyword (got: " + d.repr + ")"
  )
}

test "load running PE" {
  testLoadRunningPe()
}

test "missing file error" {
  testMissingFileError()
}

test "error message variants" {
  testErrorMessageVariants()
}

test "build contract from file: async func repr carries 'async' keyword (#6372)" {
  testBuildContractFromFileAsyncFuncCarriesAsyncKeyword()
}

// D1558: an artifact whose embedded interface fails its self-hash is refused before anything reads it, I0013.
func jarWithInterface(path: in String, image: in slice[Byte]): Unit {
  val files: List[Zip.ZipFile] = newList()
  files.add(
    Zip.ZipFile(
      name = "Lyric.Contract.P",
      data = Encoding.encodeUtf8("{\"packageName\":\"P\",\"version\":\"1.0\",\"decls\":[]}")
    )
  )
  files.add(Zip.ZipFile(name = "META-INF/lyric/P.lyri", data = image))
  match File.writeBytes(path, Zip.writeZip(files)) {
    case Ok(_) -> ()
    case Err(_) -> panic("could not write " + path)
  }
}

test "a restored artifact whose interface does not match its self-hash is refused (I0013)" {
  val dir = Path.join(Environment.getVarOrDefault("TMPDIR", "/tmp"), "lyric-d1558-self-test")
  if not File.dirExists(dir) {
    val _ = File.createDir(dir)
  }
  val jar = Path.join(dir, "p.jar")
  // "LYRI", format 14, a body and a self-hash of zeros.
  val image: List[Byte] = newList()
  for b in [76u8, 89u8, 82u8, 73u8, 14u8, 1u8, 2u8, 3u8] {
    image.add(b)
  }
  var i = 0
  while i < 64 {
    image.add(48u8)
    i = i + 1
  }
  jarWithInterface(jar, image.toArray())
  match loadRestoredPackageJvm(jar) {
    case Ok(_) -> assertTrue(false, "a tampered interface is refused")
    case Err(e) -> {
      assertTrue(Str.contains(errorMessage(e), "I0013"), errorMessage(e))
      assertTrue(Str.contains(errorMessage(e), "'P'"), errorMessage(e))
    }
  }
}
