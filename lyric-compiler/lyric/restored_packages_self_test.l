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
import Lyric.RestoredPackages
import Lyric.RestoredAgainst as Against
import Lyric.Iface.{Iface, IfHeader, IfRuntimeChecked, builtAgainstFor, encodeIface}
import Lyric.Symbols.{newDefPathInterner}
import Lyric.Parser
import Lyric.TypeChecker
import Lyric.Tir.Build as TirBuild
import Msil.Codegen.{newCodegenCtx, registerRestoredArtifactTokens}

func selfDllPath(): String {
  Path.join(Environment.appBaseDirectory(), "restored_packages_self_test.dll")
}

// Happy path: the running test PE embeds a package interface (every Lyric-emitted assembly does), so the loader
// returns one artifact with a populated package name and the interface's version.
func testLoadRunningPe(): Unit {
  match loadRestoredPackage(selfDllPath()) {
    case Err(e) -> panic("load_running_pe: " + errorMessage(e))
    case Ok(artifacts) -> {
      assertTrue(artifacts.count >= 1, "load_running_pe: at least one artifact")
      val a = artifacts[0]
      assertTrue(Str.isNotEmpty(a.packageName), "load_running_pe: packageName non-empty")
      assertEqual(a.dllPath, selfDllPath(), "load_running_pe: dllPath round-trips")
      assertTrue(Str.isNotEmpty(a.version), "load_running_pe: version recorded")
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
  val m2 = errorMessage(NoInterfaceResource(path = "/y.dll"))
  assertTrue(Str.contains(m2, "/y.dll"), "error_message: NoInterfaceResource mentions path")
  val m3 = errorMessage(MalformedImports(path = "/z.dll", pkgKey = "Foo", why = "bad"))
  assertTrue(Str.contains(m3, "/z.dll"), "error_message: MalformedImports mentions path")
  assertTrue(Str.contains(m3, "Foo"), "error_message: MalformedImports mentions pkgKey")
}

// ─────────────────────────────────────────────────────────────────────────────
// §3. Loading an artifact (D1565)
// ─────────────────────────────────────────────────────────────────────────────
func mkArtifact(purity: in String, whole: in List[String], selected: in List[String]): RestoredArtifact {
  RestoredArtifact(
    packageName = "App.Model",
    version = "1.0.0",
    dllPath = "/tmp/App.Model.dll",
    purity = purity,
    imports = whole,
    wholeImports = whole,
    selectedImports = selected,
    reexports = newList()
  )
}

func artifactWithImports(purity: in String): RestoredArtifact {
  val whole: List[String] = newList()
  whole.add("Std.Json")
  val selected: List[String] = newList()
  selected.add("Std.Core::Option")
  selected.add("Std.Core::Result")
  mkArtifact(purity, whole, selected)
}

func fileAnnotationNames(f: in SourceFile): List[String] {
  val names: List[String] = newList()
  for a in f.fileAnnotations {
    names.add(a.name.segments[a.name.segments.count - 1])
  }
  names
}

test "a shipped artifact's source carries the package class and the recorded imports (#7617, D149)" {
  match loadShippedArtifact(artifactWithImports("pure")) {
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
  match loadArtifact(artifactWithImports("")) {
    case Err(e) -> assertTrue(false, errorMessage(e))
    case Ok(a) -> {
      assertFalse(a.shipped, "a restored dependency is not marked shipped")
      assertEqualInt(a.source.imports.count, 0, "its imports are read from its interface")
      assertEqualInt(a.source.fileAnnotations.count, 0, "no class annotation when unclassified")
    }
  }
}

// I0014 (D1565): a library an older compiler built cannot be consumed.  Only the name of a legacy `Lyric.Contract*`
// resource is read, to know the file is a Lyric library.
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
  assertTrue(Str.contains(msg, "interface format 7, need 16"), msg)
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

func jarOfFormat(version: in Int, label: in String): String {
  val dir = Path.join(Environment.getVarOrDefault("TMPDIR", "/tmp"), "lyric-d1572-self-test")
  if not File.dirExists(dir) {
    val _ = File.createDir(dir)
  }
  val jar = Path.join(dir, label + ".jar")
  jarWithContractAndInterface(jar, Some(value = interfaceImage(version)))
  jar
}

test "the imports of a library are read from its interface (D1572)" {
  match loadRestoredPackageJvm(jarOfFormat(16, "f16")) {
    case Err(e) -> assertTrue(false, errorMessage(e))
    case Ok(arts) -> {
      assertEqualInt(arts[0].wholeImports.count, 1, "from the interface")
      assertEqual(arts[0].wholeImports[0], "Std.String", "the imported package")
    }
  }
}

test "a format-15 library records no imports, so it is refused (I0014)" {
  match loadRestoredPackageJvm(jarOfFormat(15, "f15")) {
    case Ok(_) -> assertTrue(false, "a format-15 library is refused")
    case Err(e) -> assertTrue(Str.contains(errorMessage(e), "interface format 15, need 16"), errorMessage(e))
  }
}

// D1696: a .NET library needs format 22; a JVM library and a shipped assembly need only format 16.
func checkedAt(version: in Int, need: in Int): String {
  val entries: List[InterfaceEntry] = newList()
  entries.add(InterfaceEntry(packageName = "P", bytes = interfaceImage(version)))
  val declared: List[String] = newList()
  match checkedArtifacts("lib.dll", declared, entries, need) {
    case Ok(_) -> ""
    case Err(e) -> errorMessage(e)
  }
}

test "a .NET library built before format 22 is refused (I0014, D1696)" {
  val msg = checkedAt(21, requiredDotnetInterfaceFormat)
  assertTrue(Str.contains(msg, "I0014"), msg)
  assertTrue(Str.contains(msg, "interface format 21, need 22"), msg)
  assertEqual(checkedAt(22, requiredDotnetInterfaceFormat), "", "the current format is read")
  assertEqual(checkedAt(21, requiredInterfaceFormat), "", "a shipped assembly or JAR keeps the older minimum")
}

// D1573: a consumer takes a package's version from its interface; the legacy contract entry is never read.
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

test "load running PE" {
  testLoadRunningPe()
}

test "missing file error" {
  testMissingFileError()
}

test "error message variants" {
  testErrorMessageVariants()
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

// A bare legacy `Lyric.Contract` names no package: it belongs to the only package of the assembly, whose interface
// answers for it.
test "a bare legacy contract resource is answered by the single package's interface" {
  val dir = Path.join(Environment.getVarOrDefault("TMPDIR", "/tmp"), "lyric-d1574-bare-self-test")
  if not File.dirExists(dir) {
    val _ = File.createDir(dir)
  }
  val jar = Path.join(dir, "bare.jar")
  val files: List[Zip.ZipFile] = newList()
  files.add(Zip.ZipFile(name = "Lyric.Contract", data = Encoding.encodeUtf8("{}")))
  files.add(Zip.ZipFile(name = "META-INF/lyric/P.lyri", data = interfaceImage(16)))
  match File.writeBytes(jar, Zip.writeZip(files)) {
    case Ok(_) -> ()
    case Err(_) -> panic("could not write " + jar)
  }
  match loadRestoredPackageJvm(jar) {
    case Ok(arts) -> assertEqual(arts[0].packageName, "P", "the interface's package")
    case Err(e) -> assertTrue(false, errorMessage(e))
  }
}

test "a bare legacy contract resource with no interface is refused (I0014)" {
  val dir = Path.join(Environment.getVarOrDefault("TMPDIR", "/tmp"), "lyric-d1574-bare-old-self-test")
  if not File.dirExists(dir) {
    val _ = File.createDir(dir)
  }
  val jar = Path.join(dir, "bare-old.jar")
  val files: List[Zip.ZipFile] = newList()
  files.add(Zip.ZipFile(name = "Lyric.Contract", data = Encoding.encodeUtf8("{}")))
  match File.writeBytes(jar, Zip.writeZip(files)) {
    case Ok(_) -> ()
    case Err(_) -> panic("could not write " + jar)
  }
  match loadRestoredPackageJvm(jar) {
    case Ok(_) -> assertTrue(false, "a library with no interface is refused")
    case Err(e) -> assertTrue(Str.contains(errorMessage(e), "interface format none"), errorMessage(e))
  }
}

test "the interface readers return nothing for a missing or unreadable file" {
  assertEqualInt(readAllInterfacesFromFile("/definitely/does/not/exist.dll").count, 0, "missing assembly")
  assertEqualInt(readAllInterfacesFromJarFile("/definitely/does/not/exist.jar").count, 0, "missing JAR")
  val dir = Path.join(Environment.getVarOrDefault("TMPDIR", "/tmp"), "lyric-d1574-junk-self-test")
  if not File.dirExists(dir) {
    val _ = File.createDir(dir)
  }
  val junk = Path.join(dir, "junk.bin")
  match File.writeText(junk, "neither a PE image nor a ZIP") {
    case Ok(_) -> ()
    case Err(_) -> panic("could not write " + junk)
  }
  assertEqualInt(readAllInterfacesFromFile(junk).count, 0, "not a PE image")
  assertEqualInt(readAllInterfacesFromJarFile(junk).count, 0, "not a ZIP")
  val plain = Path.join(dir, "plain.jar")
  val files: List[Zip.ZipFile] = newList()
  files.add(Zip.ZipFile(name = "META-INF/MANIFEST.MF", data = Encoding.encodeUtf8("Manifest-Version: 1.0\n")))
  match File.writeBytes(plain, Zip.writeZip(files)) {
    case Ok(_) -> ()
    case Err(_) -> panic("could not write " + plain)
  }
  assertEqualInt(readAllInterfacesFromJarFile(plain).count, 0, "a JAR with no Lyric entry")
  match loadRestoredPackageJvm(plain) {
    case Ok(_) -> assertTrue(false, "there is nothing to load")
    case Err(e) -> assertFalse(Str.contains(errorMessage(e), "I0014"), errorMessage(e))
  }
  assertFalse(isLyricLibrary(junk), "neither kind of Lyric resource")
}

// ─────────────────────────────────────────────────────────────────────────────
// §4. Types a restored package registers with the MSIL code generator
// ─────────────────────────────────────────────────────────────────────────────
// Each public type declaration of a restored package gets a TypeRef under its package, whatever its kind; a
// declaration that is not public, and a function, get none.
test "every public type kind of a restored package gets a TypeRef" {
  val src = "package K\n\n" + "pub record R {\n  v: Int\n}\n\n" + "pub exposed record E {\n  v: Int\n}\n\n" +
    "pub union U {\n  case A\n  case B(x: Int)\n}\n\n" +
    "pub enum N {\n  case X\n}\n\n" +
    "pub interface I {\n  func f(self: in Self): Int\n}\n\n" +
    "pub opaque type O {\n  v: Int\n}\n\n" +
    "pub protected type P {\n  var n: Int = 0\n\n  entry get(): Int {\n    n\n  }\n}\n\n" +
    "pub type D = Int\n\n" +
    "record Hidden {\n  v: Int\n}\n\n" +
    "pub func f(): Int {\n  1\n}\n"
  val pr = parse(src)
  assertEqualInt(pr.diagnostics.count, 0, "the source parses")
  val none: List[String] = newList()
  val artifacts: List[LoadedArtifact] = newList()
  artifacts.add(
    LoadedArtifact(
      packageName = "K",
      version = "1.0.0",
      dllPath = "/tmp/K.dll",
      purity = "",
      imports = none,
      wholeImports = none,
      selectedImports = none,
      reexports = none,
      source = pr.file,
      shipped = false
    )
  )
  val cctx = newCodegenCtx("App", artifacts, newList(), 1, 0)
  // Headers are typed from the typed declarations of the package, which a build records before registering it.
  val interner = newDefPathInterner()
  val noImports: List[ImportedPackage] = newList()
  val noIterElems: Map[String, ExternIterInfo] = newMap()
  val checked = checkWithImportedPackagesForTargetIterShared(
    pr.file,
    noImports,
    false,
    SMSClosed,
    noIterElems,
    newList(),
    interner
  )
  cctx.headerInterner.add(interner)
  val decls = TirBuild.buildDependencyDecls(checked.symbols, "K", none, pr.file.items)
  for d in decls.types {
    cctx.headerDecls.add("K." + d.name, d)
  }
  for f in decls.funcs {
    cctx.headerDepFns.add("K." + f.name + "/" + toString(f.params.count), f)
  }
  registerRestoredArtifactTokens(cctx)
  for name in ["R", "E", "U", "N", "I", "O", "P", "D"] {
    assertTrue(cctx.ffiTypeRefs.containsKey("K/K." + name), "TypeRef for " + name)
  }
  assertFalse(cctx.ffiTypeRefs.containsKey("K/K.Hidden"), "a private type has no TypeRef")
  assertFalse(cctx.ffiTypeRefs.containsKey("K/K.f"), "a function is not a type")
}
