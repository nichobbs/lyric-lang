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
import Lyric.Parser
import Lyric.AliasRewriter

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
// §3. Source synthesis (#1229 Phase A.3.3.a)
// ─────────────────────────────────────────────────────────────────────────────
func emptyDecls(): List[Meta.ContractDecl] {
  newList()
}

func mkContract(name: in String, decls: in List[Meta.ContractDecl]): Meta.Contract {
  Meta.Contract(
    packageName = name,
    version = "1.0.0",
    level = "runtime_checked",
    purity = "",
    formatVersion = 2,
    decls = decls,
    dependencies = newList(),
    imports = newList(),
    wholeImports = newList(),
    selectedImports = newList(),
    contractHash = ""
  )
}

func mkDecl(kind: in String, name: in String, repr: in String): Meta.ContractDecl {
  Meta.ContractDecl(
    kind = kind,
    name = name,
    repr = repr,
    visibility = "pub",
    isPure = false,
    stability = "",
    requiresClauses = newList(),
    ensuresClauses = newList(),
    body = None,
    params = newList(),
    bmode = false
  )
}

func mkDeclWithBody(kind: in String, name: in String, repr: in String, body: in String): Meta.ContractDecl {
  Meta.ContractDecl(
    kind = kind,
    name = name,
    repr = repr,
    visibility = "pub",
    isPure = false,
    stability = "",
    requiresClauses = newList(),
    ensuresClauses = newList(),
    body = Some(value = body),
    params = newList(),
    bmode = false
  )
}

// Empty contract produces a one-line `package X` header.
func testSynthesiseEmptyContract(): Unit {
  val c = mkContract("MyApp.Empty", emptyDecls())
  val src = synthesiseSource(c, emptyDecls())
  assertTrue(Str.contains(src, "package MyApp.Empty"), "synth_empty: emits package decl")
}

// #7617: the SDK stdlib rebuilt from `Lyric.Stdlib.dll` must keep each
// package's own imports, or D141's transitive bare-name rule loses
// `Std.Collections`' re-export of `Std.CollectionsHost`.
func mkContractWithImports(name: in String, whole: in List[String], selected: in List[String]): Meta.Contract {
  val c = mkContract(name, emptyDecls())
  Meta.Contract(
    packageName = c.packageName,
    version = c.version,
    level = c.level,
    purity = c.purity,
    formatVersion = c.formatVersion,
    decls = c.decls,
    dependencies = c.dependencies,
    imports = whole,
    wholeImports = whole,
    selectedImports = selected,
    contractHash = c.contractHash
  )
}

func testSynthesiseWithImportsRendersImports(): Unit {
  val whole: List[String] = newList()
  whole.add("Std.Core")
  whole.add("App.Host")
  val selected: List[String] = newList()
  selected.add("App.Util::f")
  selected.add("App.Util::T")
  selected.add("App.Host::x")
  val c = mkContractWithImports("App.Public", whole, selected)
  val src = synthesiseSourceWithImports(c, emptyDecls())
  assertTrue(Str.contains(src, "import Std.Core\n"), "synth_imports: whole import Std.Core rendered")
  assertTrue(Str.contains(src, "import App.Host\n"), "synth_imports: whole import App.Host rendered")
  assertTrue(Str.contains(src, "import App.Util.{f, T}\n"), "synth_imports: selective imports grouped per package")
  assertFalse(Str.contains(src, "App.Host.{"), "synth_imports: no selective line for a package already imported whole")
  val pr = parse(src)
  assertEqualInt(pr.file.imports.count, 3, "synth_imports: reconstructed source parses with its three imports")
}

func testSynthesiseSourceStaysImportFree(): Unit {
  val whole: List[String] = newList()
  whole.add("App.Host")
  val noSel: List[String] = newList()
  val c = mkContractWithImports("App.Public", whole, noSel)
  assertFalse(
    Str.contains(synthesiseSource(c, emptyDecls()), "import "),
    "synth_imports: plain synthesiseSource (standalone surface re-check) renders no imports"
  )
}

// Function decls round-trip from `Repr` verbatim, plus a trailing newline.
func testSynthesiseFunc(): Unit {
  val decls: List[Meta.ContractDecl] = newList()
  decls.add(mkDecl("func", "double", "pub func double(x: Int): Int"))
  val c = mkContract("MyApp.Math", decls)
  val src = synthesiseSource(c, emptyDecls())
  assertTrue(Str.contains(src, "pub func double(x: Int): Int"), "synth_func: repr appears in source")
  assertTrue(Str.contains(src, "package MyApp.Math"), "synth_func: package header present")
}

// A HEAD-ONLY interface repr (the form the legacy F# contract writer
// `ContractMeta.fs` emits — `pub interface I` with no body) gets an empty
// `{}` body appended so the re-parse sees a complete item.
func testSynthesiseInterfaceAppendsBraces(): Unit {
  val decls: List[Meta.ContractDecl] = newList()
  decls.add(mkDecl("interface", "Drawable", "pub interface Drawable"))
  val c = mkContract("MyApp.Gfx", decls)
  val src = synthesiseSource(c, emptyDecls())
  assertTrue(
    Str.contains(src, "pub interface Drawable {}"),
    "synth_interface: empty `{}` body appended to head-only repr"
  )
}

// A FULL-BODY interface repr (the form the self-hosted contract writer
// `contract_meta.l::reprForInterface` emits) is passed through verbatim —
// appending `{}` would produce `... } {}`, a bare trailing block that fails
// to re-parse as an item declaration (#1596, the bug that broke every
// locally-built dep carrying an interface, e.g. `Cache.CacheStore`).
func testSynthesiseInterfaceFullBodyNoDoubleBrace(): Unit {
  val decls: List[Meta.ContractDecl] = newList()
  decls.add(
    mkDecl(
      "interface",
      "CacheStore",
      "pub interface CacheStore { func get(key: in String): Option[String]; func clear(): Unit }"
    )
  )
  val c = mkContract("MyApp.Cache", decls)
  val src = synthesiseSource(c, emptyDecls())
  assertTrue(
    Str.contains(src, "pub interface CacheStore { func get(key: in String): Option[String]; func clear(): Unit }"),
    "synth_interface_body: full-body repr emitted verbatim"
  )
  assertTrue(
    not Str.contains(src, "} {}"),
    "synth_interface_body: no double-brace `} {}` appended to a body-bearing repr"
  )
}

// A GENERIC function's contract decl carries its real body
// (`Lyric.ContractMeta.funcDecl`/`funcBodyText`) so `renderDecl` splices
// it back onto the bodyless `repr` head — without this, `Lyric.Mono`'s
// cross-package specialiser has nothing to copy into a restored
// consumer's call site, and the call degrades to unbalanced IL at
// runtime (#6363, #6364, #6365).
func testSynthesiseFuncWithBodySplicesIn(): Unit {
  val decls: List[Meta.ContractDecl] = newList()
  decls.add(
    mkDeclWithBody(
      "func",
      "unwrapOrBox",
      "pub func unwrapOrBox[T](b: in Box[T], default: in T): T",
      "{ match b { case Full(v) -> v; case Empty -> default } }"
    )
  )
  val c = mkContract("MyApp.Box", decls)
  val src = synthesiseSource(c, emptyDecls())
  assertTrue(
    Str.contains(
      src,
      "pub func unwrapOrBox[T](b: in Box[T], default: in T): T { match b { case Full(v) -> v; case Empty -> default } }"
    ),
    "synth_func_body: body spliced onto the bodyless repr head"
  )
}

// A carried generic body is post-`Lyric.Mono`, so it may contain a block
// EXPRESSION — #7716's desugar of a call through a function value is
// `{ val __lyric_fv_0: (String) -> String = f; __lyric_fv_0(x) }`.  The
// synthesised source is marked `@contract_source`, so the parser reads that
// arrow-less brace block back as a block (`EBlock`), not as the
// zero-parameter lambda it would be in hand-written source.  Decoded as a
// lambda, the consumer's specialised copy passed a `Func<object>` thunk where
// the call's result was expected (#7755: `examples/ui-customers`).
func testSynthesisedBlockExpressionParsesAsBlock(): Unit {
  val decls: List[Meta.ContractDecl] = newList()
  decls.add(
    mkDeclWithBody(
      "func",
      "applyTo",
      "pub func applyTo[T](f: in (String) -> String, x: in String, tag: in T): String",
      "{ { val __lyric_fv_0: (String) -> String = f; __lyric_fv_0(x) } }"
    )
  )
  val src = synthesiseSource(mkContract("MyApp.Apply", decls), emptyDecls())
  assertTrue(Str.contains(src, "@contract_source\n"), "synth_block_expr: synthesised source is marked")
  val pr = parse(src)
  assertEqualInt(pr.diagnostics.count, 0, "synth_block_expr: parses cleanly")
  assertEqual(firstFuncBodyExprKind(pr.file), "block", "synth_block_expr: the arrow-less brace expression is a block")
}

// Hand-written source keeps its meaning: without `@contract_source`, an
// arrow-less brace expression is still a zero-parameter lambda.
func testUnmarkedBraceExpressionStaysLambda(): Unit {
  val pr = parse("package P\n\nfunc f(): () -> Int {\n  { 1 }\n}\n")
  assertEqual(firstFuncBodyExprKind(pr.file), "lambda", "unmarked_brace_expr: `{ 1 }` is a zero-parameter lambda")
}

// `"block"` / `"lambda"` / `"other"` for the single expression statement of
// the first function body in `file`; `"none"` when there is none.
func firstFuncBodyExprKind(file: in SourceFile): String {
  for item in file.items {
    match item.kind {
      case IFunc(fd) -> match fd.body {
        case Some(FBBlock(b)) -> if b.statements.count == 1 {
          match b.statements[0].kind {
            case SExpr(e) -> return match e.kind { case EBlock(_) -> "block"; case ELambda(_, _) -> "lambda"; case _ -> "other" }
            case _ -> ()
          }
        }
        case _ -> ()
      }
      case _ -> ()
    }
  }
  "none"
}

// A generic function with NO body in its contract decl (an `@axiom`
// signature, or a not-yet-rebuilt v2-era library) still renders as a
// bodyless head — `renderDecl` must not require a body to be present.
func testSynthesiseFuncWithoutBodyStaysBodyless(): Unit {
  val decls: List[Meta.ContractDecl] = newList()
  decls.add(mkDecl("func", "axiomLike", "pub func axiomLike[T](x: in T): T"))
  val c = mkContract("MyApp.Axiom", decls)
  val src = synthesiseSource(c, emptyDecls())
  assertTrue(Str.contains(src, "pub func axiomLike[T](x: in T): T\n"), "synth_func_no_body: bodyless head unchanged")
}

// Records / unions / enums / distincts / aliases / opaques pass through
// unchanged — `renderDecl` only special-cases interfaces (#1259).
func testSynthesiseNonInterfaceKindsPassThrough(): Unit {
  val decls: List[Meta.ContractDecl] = newList()
  decls.add(mkDecl("record", "Point", "pub record Point { x: Int, y: Int }"))
  decls.add(mkDecl("union", "Maybe", "pub union Maybe { case Some(v: Int), case None }"))
  decls.add(mkDecl("enum", "Color", "pub enum Color { Red, Green, Blue }"))
  decls.add(mkDecl("distinct_type", "UserId", "pub type UserId = Int"))
  decls.add(mkDecl("type_alias", "Bytes", "pub alias Bytes = slice[Byte]"))
  decls.add(mkDecl("opaque", "OpaqueBox", "pub opaque type OpaqueBox { v: Int }"))
  val c = mkContract("MyApp.Types", decls)
  val src = synthesiseSource(c, emptyDecls())
  assertTrue(Str.contains(src, "pub record Point { x: Int, y: Int }"), "synth_pass_through: record verbatim")
  assertTrue(
    Str.contains(src, "pub union Maybe { case Some(v: Int), case None }"),
    "synth_pass_through: union verbatim"
  )
  assertTrue(Str.contains(src, "pub enum Color { Red, Green, Blue }"), "synth_pass_through: enum verbatim")
  assertTrue(Str.contains(src, "pub type UserId = Int"), "synth_pass_through: distinct type verbatim")
  assertTrue(Str.contains(src, "pub alias Bytes = slice[Byte]"), "synth_pass_through: type alias verbatim")
  assertTrue(Str.contains(src, "pub opaque type OpaqueBox { v: Int }"), "synth_pass_through: opaque type verbatim")
}

// Preamble decls appear BEFORE the contract's own decls.
func testSynthesisePreambleOrdering(): Unit {
  val preamble: List[Meta.ContractDecl] = newList()
  preamble.add(mkDecl("extern_type", "Map", "extern type Map[K, V] = \"System.Collections.Generic.Dictionary`2\""))
  val ownDecls: List[Meta.ContractDecl] = newList()
  ownDecls.add(mkDecl("func", "size", "pub func size(m: Map[String, Int]): Int"))
  val c = mkContract("MyApp.Coll", ownDecls)
  val src = synthesiseSource(c, preamble)
  val externIdx = Str.indexOfRaw(src, "extern type Map")
  val funcIdx = Str.indexOfRaw(src, "pub func size")
  assertTrue(externIdx >= 0, "synth_preamble: extern present")
  assertTrue(funcIdx >= 0, "synth_preamble: own func present")
  assertTrue(externIdx < funcIdx, "synth_preamble: extern appears BEFORE the contract's own func")
}

// A preamble enum is rendered WITHOUT its cases (`pub enum Name {}`) so a
// bare case name never lands as a package-level symbol that collides with
// an unrelated sibling type of the same name once flattened into one
// synthesised source (#2514).  The owning contract's own enum keeps its
// cases.
func testSynthesisePreambleEnumStripsCases(): Unit {
  val preamble: List[Meta.ContractDecl] = newList()
  preamble.add(
    mkDecl(
      "enum",
      "ParameterLocation",
      "pub enum ParameterLocation { case Path; case Query; case Header; case Cookie }"
    )
  )
  val ownDecls: List[Meta.ContractDecl] = newList()
  ownDecls.add(mkDecl("record", "Header", "pub record Header { name: String, value: String }"))
  val c = mkContract("MyApp.Web", ownDecls)
  val src = synthesiseSource(c, preamble)
  assertTrue(Str.contains(src, "pub enum ParameterLocation {}"), "synth_preamble_enum: enum anchor is caseless")
  assertTrue(
    not Str.contains(src, "case Header"),
    "synth_preamble_enum: no 'case Header' to collide with record Header"
  )
  assertTrue(Str.contains(src, "pub record Header"), "synth_preamble_enum: own record Header preserved")
}

// A preamble UNION is likewise rendered caseless, with its generic head
// preserved (`pub union Result[T, E] {}`).  This stops a stdlib case such
// as `Std.Core.Result.Ok` (a union case) from colliding with a restored
// package's enum case of the same name (`Grpc.Types.GrpcStatusCode.Ok`)
// when both are flattened into the validation source (#2514).
func testSynthesisePreambleUnionStripsCases(): Unit {
  val preamble: List[Meta.ContractDecl] = newList()
  preamble.add(mkDecl("union", "Result", "pub union Result[T, E] { case Ok(value: T), case Err(err: E) }"))
  val ownDecls: List[Meta.ContractDecl] = newList()
  ownDecls.add(mkDecl("enum", "GrpcStatusCode", "pub enum GrpcStatusCode { case Ok; case Cancelled }"))
  val c = mkContract("Grpc.Types", ownDecls)
  val src = synthesiseSource(c, preamble)
  assertTrue(
    Str.contains(src, "pub union Result[T, E] {}"),
    "synth_preamble_union: union anchor is caseless, generics kept"
  )
  assertTrue(not Str.contains(src, "case Ok(value"), "synth_preamble_union: no union 'case Ok' to collide")
  assertTrue(Str.contains(src, "case Ok; case Cancelled"), "synth_preamble_union: own enum keeps its cases")
}

// Output ends in a newline — keeps the parser-friendly shape (trailing
// items always terminated by a newline).
func testSynthesiseTrailingNewline(): Unit {
  val decls: List[Meta.ContractDecl] = newList()
  decls.add(mkDecl("func", "noop", "pub func noop(): Unit"))
  val src = synthesiseSource(mkContract("X", decls), emptyDecls())
  val last = src.substring(src.length - 1, 1)
  assertEqual(last, "\n", "synth_trailing_newline: ends with \\n")
}

// ─────────────────────────────────────────────────────────────────────────────
// §4. synthesiseArtifact: synthesise + re-parse + re-typecheck (#1229 Phase A.3.3.b)
// ─────────────────────────────────────────────────────────────────────────────
func mkArtifact(pkgName: in String, decls: in List[Meta.ContractDecl]): RestoredArtifact {
  RestoredArtifact(
    packageName = pkgName,
    version = "1.0.0",
    dllPath = "/tmp/" + pkgName + ".dll",
    contract = mkContract(pkgName, decls)
  )
}

// A contract with a single axiom-style `pub func` round-trips
// through `synthesiseArtifact` cleanly.  The returned `source` carries
// the synthesized SourceFile; `checkResult.diagnostics` should contain
// no real errors.
func testSynthesiseArtifactHappyPath(): Unit {
  val decls: List[Meta.ContractDecl] = newList()
  decls.add(mkDecl("func", "double", "pub func double(x: Int): Int"))
  val art = mkArtifact("MyApp.Math", decls)
  match synthesiseArtifact(art, emptyDecls()) {
    case Err(e) -> panic("synth_artifact_happy: unexpected error: " + errorMessage(e))
    case Ok(sa) -> {
      assertEqual(sa.packageName, "MyApp.Math", "synth_artifact_happy: packageName round-trips")
      assertEqual(sa.dllPath, "/tmp/MyApp.Math.dll", "synth_artifact_happy: dllPath round-trips")
      assertEqualInt(sa.source.items.count, 1, "synth_artifact_happy: one item parsed")
    }
  }
}

// A contract whose `repr` is genuinely malformed Lyric source bubbles
// up as `SynthesisDiagnostics`.
func testSynthesiseArtifactMalformedRepr(): Unit {
  val decls: List[Meta.ContractDecl] = newList()
  decls.add(mkDecl("func", "broken", "pub func @@@ malformed garbage tokens"))
  val art = mkArtifact("MyApp.Broken", decls)
  match synthesiseArtifact(art, emptyDecls()) {
    case Ok(_) -> panic("synth_artifact_malformed: expected SynthesisDiagnostics")
    case Err(e) -> {
      match e {
        case SynthesisDiagnostics(p, ds) -> {
          assertEqual(p, "/tmp/MyApp.Broken.dll", "synth_artifact_malformed: path round-trips")
          assertTrue(ds.count > 0, "synth_artifact_malformed: at least one diagnostic")
        }
        case _ -> panic("synth_artifact_malformed: wrong error variant")
      }
    }
  }
}

// T0010 about a whitelisted stdlib anchor (`Option`, `Result`, `List`,
// …) is filtered out — the synthesised standalone contract source
// can legitimately reference them without import.  A contract whose
// only "errors" are T0010s on whitelisted anchors should round-trip
// cleanly.
func testSynthesiseArtifactWhitelistedT0010Filtered(): Unit {
  val decls: List[Meta.ContractDecl] = newList()
  decls.add(mkDecl("func", "find", "pub func find(x: Int): Option[Int]"))
  val art = mkArtifact("MyApp.Search", decls)
  match synthesiseArtifact(art, emptyDecls()) {
    case Err(e) -> panic(
      "synth_artifact_whitelisted: unexpected error (T0010 on Option should be filtered): " +
        errorMessage(e)
    )
    case Ok(sa) -> {
      assertEqual(sa.packageName, "MyApp.Search", "synth_artifact_whitelisted: round-tripped")
    }
  }
}

// A plugin API package's generated items (D207 Decision 2) name the
// `Std.Plugin` / `Std.JsonRpc` types bare in public signatures, through
// imports `Lyric.PluginExpand` injects; a consumer of the built package
// must still restore it (the Lyric.GeneratorSdk case).
func testSynthesiseArtifactPluginStdlibTypesFiltered(): Unit {
  val decls: List[Meta.ContractDecl] = newList()
  decls.add(
    mkDecl(
      "func",
      "sourceGeneratorRemotes",
      "pub func sourceGeneratorRemotes(host: PluginHost): List[PluginConnection]"
    )
  )
  decls.add(mkDecl("func", "projectReadCapabilityInfo", "pub func projectReadCapabilityInfo(): CapabilityInfo"))
  decls.add(mkDecl("func", "callFailed", "pub func callFailed(e: RpcError): CallError[String]"))
  val art = mkArtifact("MyApp.PluginApi", decls)
  match synthesiseArtifact(art, emptyDecls()) {
    case Err(e) -> panic("synth_artifact_plugin_types: unexpected error: " + errorMessage(e))
    case Ok(sa) -> assertEqual(sa.packageName, "MyApp.PluginApi", "synth_artifact_plugin_types: round-tripped")
  }
}

// A signature that references a stdlib type by its FULL `Std.Module.Type`
// path — the shape any non-`Std.Core` stdlib type (e.g. lyric-web's
// `serveTls(tls: Std.Tls.TlsServerConfig)`) carries in its repr — produces a
// T0014 "unknown qualified type 'Std.X.Y'" in the standalone contract
// recheck (which loads no stdlib), NOT a bare-name T0010.  That T0014 must be
// filtered for `Std.*`-qualified names exactly as the T0010 bare-name anchors
// are, or the whole restored-DLL synthesis fails and every consumer of that
// library breaks (the regression this guards: `examples/rbac` restoring
// `Web.dll`).  Two references in one signature (param + return) exercise the
// multi-diagnostic path.
func testSynthesiseArtifactWhitelistedStdQualifiedFiltered(): Unit {
  val decls: List[Meta.ContractDecl] = newList()
  decls.add(mkDecl("func", "serveTls", "pub func serveTls(tls: Std.Tls.TlsServerConfig): Std.Tls.TlsVersion"))
  val art = mkArtifact("MyApp.WebTls", decls)
  match synthesiseArtifact(art, emptyDecls()) {
    case Err(e) -> panic(
      "synth_artifact_std_qualified: unexpected error (T0014 on Std.Tls.* should be filtered): " +
        errorMessage(e)
    )
    case Ok(sa) -> {
      assertEqual(sa.packageName, "MyApp.WebTls", "synth_artifact_std_qualified: round-tripped")
    }
  }
}

// #5844: a `pub` function whose signature reaches a cross-package type
// through an ALIASED import (`import Std.File as File`, body references
// `File.FileStat`) must round-trip through contract synthesis exactly like
// the bare-qualified case above.  Unlike
// `testSynthesiseArtifactWhitelistedStdQualifiedFiltered` (which hand-crafts
// the `Std.Tls.TlsServerConfig` repr string directly, never touching alias
// expansion), this test drives the REAL pipeline a compiler build uses:
// parse -> `Lyric.AliasRewriter.rewriteFile` (which expands the aliased
// `File.FileStat` reference to the fully-qualified `Std.File.FileStat`
// *before* contract synthesis ever sees it, per
// `Lyric.Pipeline.pipeExpandAndRewrite`'s pass order) ->
// `Lyric.ContractMeta.buildContractFromFile` -> `synthesiseArtifact`.  This
// is exactly the shape `Lyric.Cli.cli_shared.l`'s `anyLyricSourceNewerThan`
// hit when made `pub` (#5844's repro).  The `isWhitelistedStdQualified`
// guard added for the bare-qualified case is name-shape-based (any T0014
// whose joined qualified name starts with "Std."), so it already covers
// this alias-expanded shape too — this test pins that coverage against the
// real emission path instead of a hand-written repr.
func testSynthesiseArtifactAliasedStdQualifiedFiltered(): Unit {
  val src = "package MyApp.FileTools\n\nimport Std.File as File\n\npub func isNewer(dir: in String, ref: in File.FileStat): Bool {\n  false\n}\n"
  val pr = parse(src)
  val rewritten = rewriteFile(pr.file)
  val contract = Meta.buildContractFromFile(rewritten, "1.0.0")
  assertEqualInt(contract.decls.count, 1, "alias_std_qualified: exactly one pub decl in the contract")
  val d = contract.decls[0]
  // Pin the alias-expansion behaviour itself: the repr must carry the
  // fully-qualified `Std.File.FileStat`, not the source-level alias
  // `File.FileStat` — confirms this test exercises the same shape #5844
  // reported, not a degenerate no-op rewrite.
  assertTrue(
    Str.contains(d.repr, "Std.File.FileStat"),
    "alias_std_qualified: repr carries the alias-expanded qualified type (got " + d.repr + ")"
  )
  val art = mkArtifact("MyApp.FileTools", contract.decls)
  match synthesiseArtifact(art, emptyDecls()) {
    case Err(e) -> panic(
      "alias_std_qualified: unexpected error (aliased Std.File.FileStat should be filtered): " +
        errorMessage(e)
    )
    case Ok(sa) -> {
      assertEqual(sa.packageName, "MyApp.FileTools", "alias_std_qualified: round-tripped")
    }
  }
}

// A qualified reference to a NON-stdlib package that is genuinely absent
// (no preamble, not `Std.*`) is still a real error — the `Std.` guard must
// not swallow every T0014.
func testSynthesiseArtifactNonStdQualifiedStillErrors(): Unit {
  val decls: List[Meta.ContractDecl] = newList()
  decls.add(mkDecl("func", "use", "pub func use(x: Other.Pkg.Widget): Int"))
  val art = mkArtifact("MyApp.NeedsOther", decls)
  match synthesiseArtifact(art, emptyDecls()) {
    case Ok(_) -> panic(
      "synth_artifact_non_std_qualified: expected a real error for a missing non-stdlib qualified type"
    )
    case Err(e) -> match e {
      case SynthesisDiagnostics(_, ds) -> assertTrue(
        ds.count > 0,
        "synth_artifact_non_std_qualified: at least one diagnostic"
      )
      case _ -> panic("synth_artifact_non_std_qualified: wrong error variant")
    }
  }
}

// #7668: `Search` exposes `pub` helpers taking `Std.Json.JsonElement`, which
// the restored contract names bare through the package's own `import Std.Json`.
// The contract records that import, so a bare name must be accepted when the
// contract imports a `Std.*` package whole, or selectively names it.
func mkContractWithDecls(
  name: in String,
  decls: in List[Meta.ContractDecl],
  whole: in List[String],
  selected: in List[String],
): Meta.Contract {
  val c = mkContract(name, decls)
  Meta.Contract(
    packageName = c.packageName,
    version = c.version,
    level = c.level,
    purity = c.purity,
    formatVersion = c.formatVersion,
    decls = c.decls,
    dependencies = c.dependencies,
    imports = whole,
    wholeImports = whole,
    selectedImports = selected,
    contractHash = c.contractHash
  )
}

func artifactWithImports(whole: in List[String], selected: in List[String]): RestoredArtifact {
  val decls: List[Meta.ContractDecl] = newList()
  decls.add(mkDecl("func", "esParseIndexResult", "pub func esParseIndexResult(elem: in JsonElement): Int"))
  RestoredArtifact(
    packageName = "MyApp.Search",
    version = "1.0.0",
    dllPath = "/tmp/MyApp.Search.dll",
    contract = mkContractWithDecls("MyApp.Search", decls, whole, selected)
  )
}

func testSynthesiseArtifactBareNameViaWholeStdImport(): Unit {
  val whole: List[String] = newList()
  whole.add("Std.Json")
  val none: List[String] = newList()
  match synthesiseArtifact(artifactWithImports(whole, none), emptyDecls()) {
    case Err(e) -> panic("bare_std_whole: unexpected error: " + errorMessage(e))
    case Ok(sa) -> assertEqual(sa.packageName, "MyApp.Search", "bare_std_whole: round-tripped")
  }
}

func testSynthesiseArtifactBareNameViaSelectedStdImport(): Unit {
  val none: List[String] = newList()
  val sel: List[String] = newList()
  sel.add("Std.Json::JsonElement")
  match synthesiseArtifact(artifactWithImports(none, sel), emptyDecls()) {
    case Err(e) -> panic("bare_std_selected: unexpected error: " + errorMessage(e))
    case Ok(sa) -> assertEqual(sa.packageName, "MyApp.Search", "bare_std_selected: round-tripped")
  }
}

func expectSynthesisError(art: in RestoredArtifact, label: in String): Unit {
  match synthesiseArtifact(art, emptyDecls()) {
    case Ok(_) -> panic(label + ": expected a real unknown-type error")
    case Err(_) -> ()
  }
}

func testSynthesiseArtifactBareNameWithoutStdImportErrors(): Unit {
  val none: List[String] = newList()
  expectSynthesisError(artifactWithImports(none, none), "bare_std_no_import")
  val nonStd: List[String] = newList()
  nonStd.add("Other.Pkg")
  expectSynthesisError(artifactWithImports(nonStd, none), "bare_non_std_import")
  val otherSel: List[String] = newList()
  otherSel.add("Std.Json::JsonKind")
  expectSynthesisError(artifactWithImports(none, otherSel), "bare_std_selected_other_name")
}

// ─────────────────────────────────────────────────────────────────────────────
// §4b. Async-ness round-trips through contract metadata (#6372)
// ─────────────────────────────────────────────────────────────────────────────
// Before the fix, `reprForFunc` never emitted the `async` keyword, so a
// restored `async func`'s reconstructed signature silently downgraded to a
// synchronous one. `synthesiseArtifact` drives the REAL pipeline
// (`Meta.buildContractFromFile` -> `synthesiseSource` -> re-parse), pinning
// the fix at both ends: the repr text itself, and the re-parsed AST flag
// every downstream consumer (`Msil.Codegen.registerStdlibFunc` in
// particular — see `restored_stdlib_async_self_test.l`) relies on.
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

func testSynthesiseArtifactAsyncFuncRoundTripsIsAsyncFlag(): Unit {
  val src = "package MyApp.AsyncLib2\n\npub async func fetchAsync(x: in Int): Int {\n  x\n}\n"
  val pr = parse(src)
  val contract = Meta.buildContractFromFile(pr.file, "1.0.0")
  val art = RestoredArtifact(
    packageName = "MyApp.AsyncLib2",
    version = "1.0.0",
    dllPath = "/tmp/MyApp.AsyncLib2.dll",
    contract = contract
  )
  match synthesiseArtifact(art, emptyDecls()) {
    case Err(e) -> panic("synth_artifact_async_roundtrip: unexpected error: " + errorMessage(e))
    case Ok(sa) -> {
      assertEqualInt(sa.source.items.count, 1, "synth_artifact_async_roundtrip: one item parsed")
      match sa.source.items[0].kind {
        case IFunc(decl) -> assertTrue(
          decl.isAsync,
          "synth_artifact_async_roundtrip: isAsync survives synthesise + re-parse"
        )
        case _ -> panic("synth_artifact_async_roundtrip: expected an IFunc item")
      }
    }
  }
}

// #6488 review: a record WITH in-body methods must round-trip through the
// real restored-package pipeline (`buildContractFromFile` -> repr with
// bodyless method heads per `reprForRecordMethod` -> `synthesiseArtifact`'s
// re-parse + re-typecheck).  Since #6487 the re-typecheck walks `RMFunc`
// member bodies, so this pins that a bodyless synthesised method head is
// exempt from body diagnostics (T0114/T0086) the way interface signatures
// are — the exact claim `reprForRecordMethod`'s doc comment makes.
func testSynthesiseArtifactRecordWithMethodsRoundTrips(): Unit {
  val src = "package MyApp.RecLib\n\npub record Counter {\n  n: Int\n  func peek(): Int {\n    self.n\n  }\n  func bump(delta: in Int): Int {\n    self.n + delta\n  }\n}\n"
  val pr = parse(src)
  val contract = Meta.buildContractFromFile(pr.file, "1.0.0")
  assertEqualInt(contract.decls.count, 1, "record_methods_roundtrip: exactly one pub decl in the contract")
  assertTrue(
    Str.contains(contract.decls[0].repr, "func peek(self: in Self): Int"),
    "record_methods_roundtrip: repr carries the bodyless method head with the explicit self receiver (got " +
      contract.decls[0].repr +
      ")"
  )
  val art = mkArtifact("MyApp.RecLib", contract.decls)
  match synthesiseArtifact(art, emptyDecls()) {
    case Err(e) -> panic(
      "record_methods_roundtrip: unexpected error (bodyless method heads must re-typecheck cleanly): " +
        errorMessage(e)
    )
    case Ok(sa) -> {
      assertEqual(sa.packageName, "MyApp.RecLib", "record_methods_roundtrip: round-tripped")
      var foundRecord = false
      var i = 0
      while i < sa.source.items.count {
        match sa.source.items[i].kind {
          case IRecord(rd) -> {
            foundRecord = true
            var methodCount = 0
            var m = 0
            while m < rd.members.count {
              match rd.members[m] {
                case RMFunc(_) -> {
                  methodCount = methodCount + 1
                }
                case _ -> {
                }
              }
              m = m + 1
            }
            assertEqualInt(methodCount, 2, "record_methods_roundtrip: both method heads survive the re-parse")
          }
          case _ -> {
          }
        }
        i = i + 1
      }
      assertTrue(foundRecord, "record_methods_roundtrip: the record item survives the re-parse")
    }
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §5. Test items
// ─────────────────────────────────────────────────────────────────────────────
// Note: a warnings-only scenario (synthesiseArtifact succeeds when typecheck
// produces only DiagWarning, no DiagError) is covered implicitly: a valid func
// repr produces no errors and no warnings, so the predicate logic is exercised
// without constructing a dedicated warning-emitting source (no compiler path
// currently produces a DiagWarning in isolation from a DiagError for
// synthesised contract sources).
test "load running PE" {
  testLoadRunningPe()
}

test "missing file error" {
  testMissingFileError()
}

test "error message variants" {
  testErrorMessageVariants()
}

test "synthesise empty contract" {
  testSynthesiseEmptyContract()
}

test "synthesise func" {
  testSynthesiseFunc()
}

test "synthesise with imports renders whole and grouped selective imports (#7617)" {
  testSynthesiseWithImportsRendersImports()
}

test "synthesise without imports stays import-free (#7617)" {
  testSynthesiseSourceStaysImportFree()
}

test "synthesise func with body splices in" {
  testSynthesiseFuncWithBodySplicesIn()
}

test "a synthesised block expression parses back as a block (#7755)" {
  testSynthesisedBlockExpressionParsesAsBlock()
}

test "an unmarked brace expression stays a zero-parameter lambda (#7755)" {
  testUnmarkedBraceExpressionStaysLambda()
}

test "synthesise func without body stays bodyless" {
  testSynthesiseFuncWithoutBodyStaysBodyless()
}

test "synthesise interface appends braces" {
  testSynthesiseInterfaceAppendsBraces()
}

test "synthesise interface full body no double brace" {
  testSynthesiseInterfaceFullBodyNoDoubleBrace()
}

test "synthesise non-interface kinds pass through" {
  testSynthesiseNonInterfaceKindsPassThrough()
}

test "synthesise preamble ordering" {
  testSynthesisePreambleOrdering()
}

test "synthesise preamble enum strips cases" {
  testSynthesisePreambleEnumStripsCases()
}

test "synthesise preamble union strips cases" {
  testSynthesisePreambleUnionStripsCases()
}

test "synthesise trailing newline" {
  testSynthesiseTrailingNewline()
}

test "synthesise artifact happy path" {
  testSynthesiseArtifactHappyPath()
  testSynthesiseArtifactPluginStdlibTypesFiltered()
}

test "synthesise artifact malformed repr" {
  testSynthesiseArtifactMalformedRepr()
}

test "synthesise artifact whitelisted T0010 filtered" {
  testSynthesiseArtifactWhitelistedT0010Filtered()
}

test "synthesise artifact whitelisted Std-qualified T0014 filtered" {
  testSynthesiseArtifactWhitelistedStdQualifiedFiltered()
}

test "synthesise artifact whitelisted aliased Std-qualified T0014 filtered (#5844)" {
  testSynthesiseArtifactAliasedStdQualifiedFiltered()
}

test "synthesise artifact non-Std qualified still errors" {
  testSynthesiseArtifactNonStdQualifiedStillErrors()
}

test "synthesise artifact accepts a bare name through a whole Std import (#7668)" {
  testSynthesiseArtifactBareNameViaWholeStdImport()
}

test "synthesise artifact accepts a bare name through a selected Std import (#7668)" {
  testSynthesiseArtifactBareNameViaSelectedStdImport()
}

test "synthesise artifact still rejects a bare name no Std import covers (#7668)" {
  testSynthesiseArtifactBareNameWithoutStdImportErrors()
}

test "build contract from file: async func repr carries 'async' keyword (#6372)" {
  testBuildContractFromFileAsyncFuncCarriesAsyncKeyword()
}

test "synthesise artifact: async func isAsync flag round-trips through repr (#6372)" {
  testSynthesiseArtifactAsyncFuncRoundTripsIsAsyncFlag()
}

test "synthesise artifact: record with bodyless method heads round-trips (#6488)" {
  testSynthesiseArtifactRecordWithMethodsRoundTrips()
}

// A generic function's body is carried for consumer-side specialisation
// (#6363) and naturally uses names its own package imports (`None`,
// `newList`, a sibling package's case `Element`).  The standalone surface
// check has none of those imports in scope, so it validates the signature
// alone; the stored source still carries the body (D-progress-953).
func testSynthesiseArtifactGenericBodyUsesImportedNames(): Unit {
  val decls: List[Meta.ContractDecl] = newList()
  decls.add(
    mkDeclWithBody(
      "func",
      "firstOrNone",
      "pub func firstOrNone[T](xs: in List[T]): Option[T]",
      "{ val acc: List[T] = newList(); if xs.count == 0 { return None }; return Some(value = xs[0]) }"
    )
  )
  val art = mkArtifact("MyApp.Generic", decls)
  match synthesiseArtifact(art, emptyDecls()) {
    case Err(e) -> panic("synth_artifact_generic_body: unexpected error: " + errorMessage(e))
    case Ok(sa) -> {
      assertEqualInt(sa.source.items.count, 1, "synth_artifact_generic_body: function parsed")
      val stored = synthesiseSource(art.contract, emptyDecls())
      assertTrue(stored.contains("newList()"), "synth_artifact_generic_body: stored source keeps the body")
    }
  }
}

test "synthesise artifact: generic body using imported names validates its surface only (D-progress-953)" {
  testSynthesiseArtifactGenericBodyUsesImportedNames()
}

// A package rebuilt from metadata keeps its `[layers]` class (docs/65 §5,
// D149): the synthesised source carries `@pure` / `@io` on its package line.
test "synthesised source carries the package class" {
  val c = mkContract("App.Model", emptyDecls())
  val pure = Meta.Contract(
    packageName = c.packageName,
    version = c.version,
    level = c.level,
    purity = "pure",
    formatVersion = c.formatVersion,
    decls = c.decls,
    dependencies = c.dependencies,
    imports = c.imports,
    wholeImports = c.wholeImports,
    selectedImports = c.selectedImports,
    contractHash = c.contractHash
  )
  val pr = parse(synthesiseSourceWithImports(pure, emptyDecls()))
  assertEqualInt(pr.diagnostics.count, 0, "synthesised source parses")
  var found = false
  for a in pr.file.fileAnnotations {
    if a.name.segments.count == 1 and a.name.segments[0] == "pure" {
      found = true
    }
  }
  assertTrue(found, "@pure on the package line")
  assertFalse(
    Str.contains(synthesiseSourceWithImports(c, emptyDecls()), "@pure"),
    "no class annotation when unclassified"
  )
}

// #8648: a contract that names a sibling package's type by its qualified path
// (here a `pub alias` over it, as `CloudAgents.Pg` re-exports
// `CloudAgents.Scope.TenantScope`) re-checks when that package is restored
// alongside it; the flattened preamble cannot resolve the qualified path, and
// the consumer's full type check sees the sibling's items.
func qualifiedSiblingAliasArtifact(target: in String): RestoredArtifact {
  val decls: List[Meta.ContractDecl] = newList()
  decls.add(mkDecl("alias", "Thing", "pub alias Thing = " + target))
  decls.add(mkDecl("func", "thingX", "pub func thingX(t: in Thing): Int"))
  mkArtifact("MyApp.Shapes", decls)
}

test "synthesise artifact: qualified type of a restored sibling package re-checks (#8648)" {
  val siblings: List[String] = newList()
  siblings.add("MyApp.Lib")
  match synthesiseArtifactAmong(qualifiedSiblingAliasArtifact("MyApp.Lib.Thing"), emptyDecls(), siblings) {
    case Err(e) -> panic("qualified sibling type: unexpected error: " + errorMessage(e))
    case Ok(sa) -> assertEqualInt(sa.source.items.count, 2, "alias and function parsed")
  }
}

test "synthesise artifact: qualified type of a package outside the restored set still fails (#8648)" {
  val siblings: List[String] = newList()
  siblings.add("MyApp.Lib")
  match synthesiseArtifactAmong(qualifiedSiblingAliasArtifact("MyApp.Other.Thing"), emptyDecls(), siblings) {
    case Ok(_) -> panic("a package that is not restored must not be whitelisted")
    case Err(_) -> ()
  }
  match synthesiseArtifact(qualifiedSiblingAliasArtifact("MyApp.Lib.Thing"), emptyDecls()) {
    case Ok(_) -> panic("without siblings the qualified path stays an error")
    case Err(_) -> ()
  }
}

// docs/70 phase 5c (D1551): an artifact shipped with the compiler (the installed standard library) is read without the standalone
// re-check (`synthesiseArtifactTrusted`), a restored dependency from any other source takes it (`synthesiseArtifact`).  A
// signature naming a type nothing declares shows which ran.
test "an SDK artifact is not re-checked, a restored dependency is" {
  val decls: List[Meta.ContractDecl] = newList()
  decls.add(mkDecl("func", "f", "pub func f(x: NoSuchTypeAnywhere): Int"))
  val art = mkArtifact("MyApp.Unresolved", decls)
  match synthesiseArtifact(art, emptyDecls()) {
    case Ok(_) -> assertTrue(false, "a restored dependency with an unresolvable signature is rejected by the re-check")
    case Err(_) -> ()
  }
  match synthesiseArtifactTrusted(art) {
    case Ok(sa) -> {
      assertEqual(sa.packageName, "MyApp.Unresolved", "the SDK artifact is read without the re-check")
      // A JVM build copies only shipped JARs beside its output (D1559).
      assertTrue(sa.shipped, "the SDK artifact is marked as shipped with the compiler")
    }
    case Err(e) -> assertTrue(false, "the trusted load does not re-check: " + errorMessage(e))
  }
  val noSiblings: List[String] = newList()
  match synthesiseRestoredDependency(mkArtifact("Std.Imposter", decls), emptyDecls(), noSiblings) {
    case Ok(_) -> assertTrue(false, "the loaders' entry point re-checks a Std-named restored dependency")
    case Err(_) -> ()
  }
  val good: List[Meta.ContractDecl] = newList()
  good.add(mkDecl("func", "g", "pub func g(x: Int): Int"))
  match synthesiseRestoredDependency(mkArtifact("Std.Lookalike", good), emptyDecls(), noSiblings) {
    case Ok(sa) -> assertFalse(sa.shipped, "a restored dependency is not marked shipped, whatever its name")
    case Err(e) -> assertTrue(false, "a well-formed restored dependency loads: " + errorMessage(e))
  }
  // The decision is the loader's, not the package's name: a `Std.`-named artifact restored from anywhere but the SDK directory is
  // re-checked like any other.
  match synthesiseArtifact(mkArtifact("Std.Imposter", decls), emptyDecls()) {
    case Ok(_) -> assertTrue(
      false,
      "a Std-named restored dependency is re-checked, its unresolvable signature rejected"
    )
    case Err(_) -> ()
  }
  val bad: List[Meta.ContractDecl] = newList()
  bad.add(mkDecl("func", "broken", "pub func @@@ malformed garbage tokens"))
  match synthesiseArtifactTrusted(mkArtifact("MyApp.Broken", bad)) {
    case Ok(_) -> assertTrue(false, "a source that does not parse is still an error")
    case Err(_) -> ()
  }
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
