//! lyric/restored_packages.l — Lyric.RestoredPackages bootstrap package.
//!
//! Walks a restored-dependency DLL on disk and returns its embedded
//! `Lyric.Contract` surface(s) as structured artifacts the
//! self-hosted MSIL bridge will consume to resolve cross-package
//! references against compiled deps without re-parsing source.
//!
//! Mirrors `bootstrap/src/Lyric.Emitter/RestoredPackages.fs::loadRestoredPackage`:
//!
//!   * Single-package DLL (one `Lyric.Contract` resource) → one
//!     `RestoredArtifact` with `packageName` taken from the contract
//!     JSON's own `packageName` field (since the legacy resource is
//!     unnamed).
//!   * Project-as-DLL bundle (N `Lyric.Contract.<Pkg>` resources) →
//!     one artifact per resource, keyed by the suffix.
//!
//! Used by the bridge (Phase A.3.2+) to thread restored types and
//! functions into `CodegenCtx`'s symbol tables so a consumer package
//! importing a restored dep can resolve its `pub` surface without
//! the dep's source.
@runtime_checked
package Lyric.RestoredPackages

import Std.Core
import Std.Collections
import Std.File as File
import Std.String as Str
import Lyric.Lexer
import Lyric.Parser
import Lyric.TypeChecker
import Lyric.ContractMeta as Meta
import Lyric.Iface.{ifaceSelfHashProblem}

// ─────────────────────────────────────────────────────────────────────────────
// §1. Public types
// ─────────────────────────────────────────────────────────────────────────────
/// One restored package's externally-visible contract surface,
/// resolved from a compiled `.dll` on disk.
///
/// `dllPath` is the absolute path the DLL was loaded from — the
/// bridge uses it as the `AssemblyRef` target when emitting
/// cross-assembly `TypeRef` / `MemberRef` rows.  `contract` is the
/// fully-parsed `Lyric.ContractMeta.Contract` (records / functions /
/// unions etc. with their public signatures).
@stable(since = "0.1")
pub record RestoredArtifact {
  packageName: String
  version: String
  dllPath: String
  contract: Meta.Contract
}

/// Errors that surface from `loadRestoredPackage`.  Each carries
/// enough info to render a useful diagnostic at the caller's site.
@stable(since = "0.1")
pub union RestoredLoadError {
  /// The path provided doesn't exist on disk.
  case DllMissing(path: String)
  /// The DLL exists but doesn't carry any `Lyric.Contract` /
  /// `Lyric.Contract.<Pkg>` resource — likely a non-Lyric assembly
  /// or an older Lyric build that pre-dates the contract carrier.
  case NoContractResource(path: String)
  /// A `Lyric.Contract` resource is present but its JSON fails to
  /// parse (`Lyric.ContractMeta.parseFromJson` returned `None`).
  /// `pkgKey` is the resource's package-suffix ("" for the legacy
  /// single-package form).
  case MalformedContract(path: String, pkgKey: String)
  /// The synthesised contract source failed to parse or type-check.
  /// `diags` carries the diagnostics so the caller can render them.
  case SynthesisDiagnostics(path: String, diags: List[Diagnostic])
  /// An embedded package interface does not match its self-hash: the file is corrupted or was edited (I0013, D1558).
  case CorruptInterface(path: String, pkgKey: String, why: String)
}

/// Render a `RestoredLoadError` as a short single-line string for
/// CLI diagnostics / error propagation.
@stable(since = "0.1")
pub func errorMessage(e: in RestoredLoadError): String {
  match e {
    case DllMissing(p) -> "restored DLL not found: " + p
    case NoContractResource(p) -> "restored DLL has no Lyric.Contract resource (not a Lyric assembly?): " + p
    case MalformedContract(p, k) -> "restored DLL " + p + ": Lyric.Contract" +
      (if Str.isEmpty(k) { "" } else { "." + k }) +
      " resource is not valid JSON"
    case SynthesisDiagnostics(p, ds) -> "restored DLL " + p + ": synthesised contract source did not type-check (" +
      Str.fromInt(ds.count) +
      " diagnostic" +
      (if ds.count == 1 { "" } else { "s" }) +
      ")" +
      (if ds.count > 0 { "; first: " + ds[0].message } else { "" })
    case CorruptInterface(p, k, why) -> "I0013: restored DLL " + p + ": the interface of package '" + k +
      "' is corrupted or was edited (" +
      why +
      "); rebuild the package"
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §2. Loader
// ─────────────────────────────────────────────────────────────────────────────
/// Load every `Lyric.Contract` / `Lyric.Contract.<Pkg>` resource
/// from `dllPath`, parse each into a `RestoredArtifact`, and return
/// the list.  Returns `Err(DllMissing)` when the file doesn't exist,
/// `Err(NoContractResource)` when the DLL has none of the expected
/// resources, and `Err(MalformedContract)` if any one resource
/// parses to None.
///
/// Single-package DLLs surface as a one-element list; project-as-DLL
/// bundles surface one artifact per package.
@stable(since = "0.1")
pub func loadRestoredPackage(dllPath: in String): Result[List[RestoredArtifact], RestoredLoadError] {
  // The pre-flight `fileExists` check carries a narrow TOCTOU window —
  // the file could be deleted between the check and the read — but
  // `readAllContractsFromFile` throws on a vanished file, which would
  // surface here as an unhandled exception.  Living with the race for
  // now because Lyric's `catch Exception` shape changes the try
  // expression's value in a way that requires inlining the rest of
  // the function into the success arm; tracked in #1255.
  if not File.fileExists(dllPath) {
    return Err(error = DllMissing(path = dllPath))
  }

  val entries = Meta.readAllContractsFromFile(dllPath)
  match corruptInterface(dllPath, Meta.readAllInterfacesFromFile(dllPath)) {
    case Some(e) -> Err(error = e)
    case None -> loadRestoredPackageFromEntries(dllPath, entries)
  }
}

/// The first of `interfaces` (the embedded interfaces of the artifact at `path`) whose self-hash does not verify.
func corruptInterface(path: in String, interfaces: in List[Meta.InterfaceEntry]): Option[RestoredLoadError] {
  for i in interfaces {
    match ifaceSelfHashProblem(i.bytes) {
      case Some(why) -> return Some(value = CorruptInterface(path = path, pkgKey = i.packageName, why = why))
      case None -> ()
    }
  }
  None
}

/// Target-agnostic core of `loadRestoredPackage`: parse an already-obtained
/// list of `Lyric.ContractMeta.ContractEntry`s (the embedded per-package
/// contract JSON) into `RestoredArtifact`s.  `loadRestoredPackage` supplies
/// `entries` via the PE/CLI metadata reader (`Meta.readAllContractsFromFile`,
/// MSIL-only); a JVM restored dep reads its entries from a JAR's ZIP central
/// directory instead (`Meta.readAllContractsFromJarFile`, itself backed by
/// `Std.Zip`) and calls this function directly (see
/// `loadRestoredPackageJvm` below), so both backends share one parse-and-
/// validate path instead of duplicating it (#3094).
///
/// `path` is carried into every `RestoredArtifact`/error purely as a label —
/// a DLL path for the MSIL caller, a JAR path for the JVM caller.
@stable(since = "0.1")
pub func loadRestoredPackageFromEntries(
  path: in String, entries: in List[Meta.ContractEntry]
): Result[List[RestoredArtifact], RestoredLoadError] {
  if entries.count == 0 {
    return Err(error = NoContractResource(path = path))
  }

  val artifacts: List[RestoredArtifact] = newList()
  var i = 0
  while i < entries.count {
    val e = entries[i]
    match Meta.parseFromJson(e.json) {
      case None -> return Err(error = MalformedContract(path = path, pkgKey = e.packageName))
      case Some(c) -> {
        // For the legacy single-package form the resource name's
        // package suffix is "" — recover the canonical package name
        // from the contract JSON's own `packageName` field.  For
        // the project-as-DLL form, the resource-suffix name and
        // the contract's `packageName` should match; prefer the
        // contract's (it's the source of truth).
        val pkgName = if Str.isNotEmpty(c.packageName) { c.packageName } else { e.packageName }
        artifacts.add(RestoredArtifact(packageName = pkgName, version = c.version, dllPath = path, contract = c))
      }
    }
    i = i + 1
  }

  Ok(value = artifacts)
}

/// JAR-resident counterpart of `loadRestoredPackage` (#4994): identical
/// contract, identical artifact/error shapes — only the resource source
/// differs (`Lyric.ContractMeta.readAllContractsFromJarFile`'s ZIP
/// central-directory walk instead of the PE/CLI metadata reader).
@stable(since = "0.1")
pub func loadRestoredPackageJvm(jarPath: in String): Result[List[RestoredArtifact], RestoredLoadError] {
  if not File.fileExists(jarPath) {
    return Err(error = DllMissing(path = jarPath))
  }

  val entries = Meta.readAllContractsFromJarFile(jarPath)
  match corruptInterface(jarPath, Meta.readAllInterfacesFromJarFile(jarPath)) {
    case Some(e) -> Err(error = e)
    case None -> loadRestoredPackageFromEntries(jarPath, entries)
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §3. Source synthesis
// ─────────────────────────────────────────────────────────────────────────────
//
// Walk a parsed `Contract` and re-emit the source-level shape of its
// public surface as a single Lyric source string.  Each declaration's
// `Repr` field already IS the source-level form, so synthesis is
// mostly concatenation.
//
// `preamble` carries extern-type / opaque-type / interface decls from
// sibling packages whose types appear in this package's signatures —
// without them, the standalone re-typecheck of the synthesised source
// would fail with `T0010 unknown type name 'X'`.
//
// Mirrors `bootstrap/src/Lyric.Emitter/RestoredPackages.fs::synthesiseSource`.
// Render one decl's source-level form.  Interface reprs arrive in two
// shapes depending on which contract writer produced the DLL: the
// self-hosted writer (`contract_meta.l::reprForInterface`) emits the
// full `pub interface I { ...method sigs... }` body, while the legacy
// F# writer (`ContractMeta.fs`) emits only the head `pub interface I`.
// Append an empty block ONLY for the head-only form — doing so for a
// repr that already carries its body produces `... } {}`, a bare
// trailing block that fails to re-parse as an item declaration (#1596).
// Every non-interface decl kind already includes its full shape.
//
// Detection assumption: an interface head never contains `{` (no inline
// type-parameter bounds or `where` clauses are emitted into the head by
// either writer today).  An explicit `hasBody: Bool` field on `ContractDecl`
// would be more robust if a future repr extension puts braces in the
// head — tracked alongside other contract-metadata refactors.
func renderDecl(d: in Meta.ContractDecl, withBodies: in Bool): String {
  // `@pure` rides on the contract (not the repr) so a consumer's contract
  // clauses may call a restored function that declares it (#7228).
  if d.kind == "func" and d.isPure {
    return "@pure\n" + renderDeclBody(d, withBodies)
  }
  renderDeclBody(d, withBodies)
}

func renderDeclBody(d: in Meta.ContractDecl, withBodies: in Bool): String {
  if d.kind == "interface" and Str.indexOfRaw(d.repr, "{") < 0 {
    d.repr + " {}\n"
  } else if d.kind == "func" and withBodies {
    // A GENERIC function's `repr` is a bodyless head (see
    // `Lyric.ContractMeta.reprForFunc`); splice its real body back in
    // when the contract carries one (`Lyric.ContractMeta.funcDecl`) so
    // `Lyric.Mono.monoFileWithImports` can specialise a consumer's call
    // site into a concrete copy — the only way to call a Lyric-level
    // generic function across a compiled-package boundary.  Without
    // this, a restored generic stdlib call (e.g. `Std.Core.unwrapOr`,
    // `Std.Core.isSome`, `Std.Collections.mapValues`) has no callable
    // cross-assembly MemberRef to bind to and degrades into unbalanced
    // IL at the caller (#6363, #6364, #6365).
    match d.body {
      case Some(b) -> d.repr + " " + b + "\n"
      case None -> d.repr + "\n"
    }
  } else {
    d.repr + "\n"
  }
}

// Render a preamble decl — a sibling package's type used only so this
// package's signatures resolve its name.  Enums and unions are emitted
// WITHOUT their cases (`pub enum Name {}` / `pub union Name[T, E] {}`): a
// signature references only the type's NAME, never its variants, and a
// bare case name (`case Header`, `case Ok`) would otherwise be registered
// as a package-level symbol that collides — once every package is
// flattened into one synthesised source (#2514) — with an unrelated
// sibling type of the same name (`Web.Header` record vs
// `Web.OpenApi.ParameterLocation.Header` case) or with another package's
// case of the same name (`Std.Core.Result.Ok` vs
// `Grpc.Types.GrpcStatusCode.Ok`).  The head (including any generic
// parameter list) is preserved by cutting the repr at its first `{`; the
// owning package keeps its full cases via `renderDecl` on `contract.decls`.
func renderPreambleDecl(d: in Meta.ContractDecl): String {
  if d.kind == "enum" or d.kind == "union" {
    val braceIdx = Str.indexOfRaw(d.repr, "{")
    if braceIdx >= 0 {
      return Str.substring(d.repr, 0, braceIdx) + "{}\n"
    }
    return d.repr + " {}\n"
  }
  renderDecl(d, false)
}

/// Synthesise a Lyric source file from a `Contract` + optional
/// preamble.  The result is parseable by the standard
/// `Lyric.Parser.parse` and type-checkable in isolation.  Function
/// bodies in the contract are stubs (`= ()` axiom-style); every
/// public type and signature is preserved verbatim from the contract's
/// `Repr` strings.
@stable(since = "0.1")
pub func synthesiseSource(contract: in Meta.Contract, preamble: in List[Meta.ContractDecl]): String {
  synthesiseSourceWith(contract, preamble, true)
}

// As `synthesiseSource`; `withBodies = false` renders every function as its
// bodyless signature.  The standalone re-typecheck in `synthesiseArtifact`
// validates the package's SURFACE with no imports in scope, so a generic
// body carried for consumer-side specialisation (#6363) would fail there on
// every stdlib or imported name it uses (`None`, `newList`, a sibling
// package's case), although its own package type-checked it with its real
// imports (D-progress-953).  The stored source keeps the bodies.
func synthesiseSourceWith(contract: in Meta.Contract, preamble: in List[Meta.ContractDecl], withBodies: in Bool): String {
  synthesiseSourceFull(contract, preamble, withBodies, false)
}

/// As `synthesiseSource`, but also renders the package's own imports from
/// the contract (`wholeImports` as `import P`, `selectedImports` as
/// `import P.{a, b}`).  For reconstructing a set of packages that are
/// type-checked together — the SDK stdlib rebuilt from `Lyric.Stdlib.dll`
/// when no stdlib source tree is present — where a package's imports decide
/// which names its importers see bare (docs/01 §9.2, D141): without them
/// `Std.Collections` stops re-exporting `Std.CollectionsHost`'s `List`/
/// `newList` and every release-installed build of a program using them
/// fails T0010/T0020 (#7617).  Aliased imports are not recorded in the
/// contract and expose no bare names, so they are not rendered.
@stable(since = "0.7")
pub func synthesiseSourceWithImports(contract: in Meta.Contract, preamble: in List[Meta.ContractDecl]): String {
  synthesiseSourceFull(contract, preamble, true, true)
}

// `import` lines for `contract`'s recorded whole and selective imports; a
// re-exported package is rendered `pub use`, so the reconstructed source
// passes on what the original did (D311).
// Selective entries are `<package>::<name>`, grouped per package in first-
// seen order; a package also imported whole needs no selective line.
func renderContractImports(contract: in Meta.Contract): String {
  var sb = ""
  var wi = 0
  while wi < contract.wholeImports.count {
    val pkg = contract.wholeImports[wi]
    val head = if contract.reexports.contains(pkg) { "pub use " } else { "import " }
    sb = sb + head + pkg + "\n"
    wi = wi + 1
  }
  val selPkgs: List[String] = newList()
  val selNames: List[String] = newList()
  var si = 0
  while si < contract.selectedImports.count {
    val entry = contract.selectedImports[si]
    val sep = Str.indexOfRaw(entry, "::")
    if sep > 0 {
      val pkg = Str.substring(entry, 0, sep)
      val name = Str.substring(entry, sep + 2, entry.length - sep - 2)
      if not contract.wholeImports.contains(pkg) and name.length > 0 {
        var k = 0
        var found = false
        while k < selPkgs.count and not found {
          if selPkgs[k] == pkg {
            selNames[k] = selNames[k] + ", " + name
            found = true
          }
          k = k + 1
        }
        if not found {
          selPkgs.add(pkg)
          selNames.add(name)
        }
      }
    }
    si = si + 1
  }
  var pi = 0
  while pi < selPkgs.count {
    sb = sb + "import " + selPkgs[pi] + ".{" + selNames[pi] + "}\n"
    pi = pi + 1
  }
  if sb.length > 0 {
    sb = sb + "\n"
  }
  sb
}

func synthesiseSourceFull(
  contract: in Meta.Contract,
  preamble: in List[Meta.ContractDecl],
  withBodies: in Bool,
  withImports: in Bool,
): String {
  // `@contract_source` marks the file as synthesised: carried generic bodies
  // are post-`Lyric.Mono` and may contain block expressions, which the parser
  // reads back as `EBlock` only in such a file (`ParseState.blockBraces`,
  // #7755).
  // The package class rides along as its source annotation, so a package
  // rebuilt from metadata classifies for `[layers]` like its source would.
  val classLine = if contract.purity == "" { "" } else { "@" + contract.purity + "\n" }
  var sb = "@" + contractSourceAnnotationName() + "\n" + classLine + "package " + contract.packageName + "\n\n"
  if withImports {
    sb = sb + renderContractImports(contract)
  }
  // Preamble decls first — typically extern types / opaques from
  // sibling packages whose names appear in this package's signatures.
  var pi = 0
  while pi < preamble.count {
    sb = sb + renderPreambleDecl(preamble[pi])
    pi = pi + 1
  }
  // Blank line between preamble and own-decls when both are non-empty,
  // so the re-parsed source visually separates the two sections (#1260).
  if preamble.count > 0 and contract.decls.count > 0 {
    sb = sb + "\n"
  }
  // Then the contract's own decls.
  var di = 0
  while di < contract.decls.count {
    sb = sb + renderDecl(contract.decls[di], withBodies)
    di = di + 1
  }
  sb
}

// ─────────────────────────────────────────────────────────────────────────────
// §4. Synthesise + re-parse + re-typecheck (#1229 Phase A.3.3.b)
// ─────────────────────────────────────────────────────────────────────────────
//
// Compose `synthesiseSource` with `Lyric.Parser.parse` and
// `Lyric.TypeChecker.check` so a `RestoredArtifact` (the contract +
// path pair produced by `loadRestoredPackage`) becomes a fully-
// typed `SynthesisedArtifact` carrying the parsed `SourceFile` and
// `CheckResult` the bridge will plumb into `CodegenCtx` in Phase
// A.3.3.c.
//
// Mirrors `bootstrap/src/Lyric.Emitter/RestoredPackages.fs::artifactOfContract`.
/// One restored package augmented with its parsed Lyric source and
/// type-checker output.  `source` is the synthesised `SourceFile`
/// (`Lyric.Parser` AST shape); `checkResult` carries the
/// `SymbolTable` + signatures consumers need to resolve cross-
/// package references against this package.
@stable(since = "0.1")
pub record SynthesisedArtifact {
  packageName: String
  version: String
  dllPath: String
  contract: Meta.Contract
  source: SourceFile
  checkResult: CheckResult
  /// Shipped with this compiler (read by `synthesiseArtifactTrusted`): a JVM build copies its JAR beside the output.
  shipped: Bool
  // Known stdlib type anchors that legitimately appear unresolved in a
  // standalone contract type-check.  T0010 "unknown type name 'X'" for
  // one of these is expected — the imports inside the contract aren't
  // preserved by the synthesised source (the contract Repr loses
  // cross-package qualifications), so we whitelist the names that
  // every Lyric stdlib consumer would have in scope.  Matches
  // `bootstrap/src/Lyric.Emitter/RestoredPackages.fs::knownStdlibTypeNames`.
}

func isWhitelistedStdlibType(name: in String): Bool {
  name == "Option" or name == "Result" or name == "List" or name == "Map" or name == "Set" or name == "Iter" or
    name == "Slice" or
    name == "String" or
    name == "Int" or
    name == "Bool" or
    name == "Double" or
    name == "Long" or
    name == "Byte" or
    name == "Char" or
    name == "Unit" or
    name == "Never" or
    name == "Float" or
    name == "IOError" or
    name == "ParseError" or
    name == "ParseResult" or
    name == "Instant" or
    name == "Duration" or
    name == "Clock" or
    name == "Uuid" or
    name == "JsonValue" or
    name == "Diagnostic" or
    isPluginBoundaryStdlibType(name)
}

// The public types of `Std.Plugin`, `Std.JsonRpc` and `Std.JsonValue`.  A
// plugin API package's generated items (D207 Decision 2: `<C>Client`,
// `<P>Remote`, `pluginDispatch<P>`, the codecs) name them in public
// signatures through imports `Lyric.PluginExpand` injects, so a consumer
// of the built API package meets them in its contract.
func isPluginBoundaryStdlibType(name: in String): Bool {
  name == "BoundaryError" or name == "CallError" or name == "PluginPointInfo" or name == "CapabilityInfo" or
    name == "CapabilityProvider" or
    name == "GrantedCapability" or
    name == "GrantDecision" or
    name == "GrantPolicy" or
    name == "GrantAllRequested" or
    name == "PluginPointDecl" or
    name == "CapabilityRequest" or
    name == "PluginPayload" or
    name == "PluginManifest" or
    name == "PluginIssueKind" or
    name == "PluginLoadIssue" or
    name == "PluginPlatform" or
    name == "PluginHostConfig" or
    name == "PluginRevocations" or
    name == "PluginProcessState" or
    name == "PluginConnection" or
    name == "PluginContributionJson" or
    name == "PluginHost" or
    name == "PluginPointMethods" or
    name == "PluginServer" or
    name == "RpcId" or
    name == "RpcRequest" or
    name == "RpcError" or
    name == "RpcResponse" or
    name == "RpcHandler" or
    name == "ReceiveOutcome" or
    name == "RpcTransport" or
    name == "RpcPeer" or
    name == "JsonField" or
    name == "JsonParseError"
}

// Extract the name from a T0010 message of shape `unknown type name 'X'`.
// Returns "" when the message doesn't carry quoted text in the
// expected positions.  Couples to the diagnostic-message format from
// `Lyric.TypeChecker.Resolver`.
func extractT0010Name(msg: in String): String {
  val openQ = Str.indexOfRaw(msg, "'")
  if openQ < 0 {
    return ""
  }
  // Scan for the next quote AFTER openQ.
  var i = openQ + 1
  while i < msg.length {
    if msg.substring(i, 1) == "'" {
      return msg.substring(openQ + 1, i - openQ - 1)
    }
    i = i + 1
  }
  ""
}

// True iff `d` is a T0010 about a whitelisted stdlib anchor.
func isWhitelistedT0010(d: in Diagnostic): Bool {
  if d.code != "T0010" {
    return false
  }
  val name = extractT0010Name(d.message)
  if Str.isEmpty(name) {
    return false
  }
  isWhitelistedStdlibType(name)
}

// True iff `d` is a T0014 "unknown qualified type 'Std.X.Y' (...)" about a
// `Std.*`-qualified stdlib type.  The synthesised contract source drops the
// package's imports, so a signature that references a stdlib type by its
// full `Std.Module.Type` path (e.g. `Std.Tls.TlsServerConfig`) legitimately
// cannot resolve in the standalone contract recheck (which loads no stdlib)
// — exactly the situation `isWhitelistedT0010` handles for BARE `Std.Core`
// names, extended to the qualified form that non-Core stdlib types (and any
// type not implicitly in scope) carry in their repr.  Whitelisting is sound:
// the contract came from a DLL that compiled cleanly, so every `Std.*` type
// in it really exists, and each consumer re-resolves it against the real
// stdlib in its own full type-check.  `extractT0010Name` returns the FIRST
// quoted run of the message, which for the T0014 shape is the full qualified
// name (`joined`), not the trailing `last`.
func isWhitelistedStdQualified(d: in Diagnostic): Bool {
  if d.code != "T0014" {
    return false
  }
  val name = extractT0010Name(d.message)
  if Str.isEmpty(name) {
    return false
  }
  name.startsWith("Std.")
}

// True iff `d` is one of the diagnostic codes that cannot meaningfully apply
// to a synthesised contract source — these are whitelisted so they do not turn
// a successful synthesis into a failure.  The synthesised source reconstructs a
// restored package's public API from metadata: `impl` blocks are bare type
// anchors and function bodies are stubs, so checks that depend on real bodies /
// call sites legitimately "fail" here even though the package compiled cleanly
// originally.
//
//   T0085 — `out`/`inout` argument must be a mutable l-value (call sites)
//   T0086 — `out` parameter never assigned (stub bodies assign nothing)
//   T0087 — reassigning an immutable binding
//   T0098 — `impl` missing an interface method (anchor impls omit them)
//   T0099 — `impl` method arity mismatch
//   T0100 — opaque construction outside its package
//   T0101 — constructor names an unknown field
//   T0102 — opaque representation pattern-match outside its package
//   T0113 — unknown member/method (record reprs drop method members, so the
//           synthesised member surface is incomplete by construction)
//   T0114 — non-Unit function without a value-producing body (synthesised
//           function bodies are stubs / omitted by `reprForFunc`)
func isSynthesizedBodyDiag(d: in Diagnostic): Bool {
  d.code == "T0085" or d.code == "T0086" or d.code == "T0087" or d.code == "T0098" or d.code == "T0099" or
    d.code == "T0100" or
    d.code == "T0101" or
    d.code == "T0102" or
    d.code == "T0113" or
    d.code == "T0114"
}

// True iff `d` is a bare-name T0010 that the contract's own recorded `Std.*`
// imports resolve (#7668).  The synthesised source drops those imports, so a
// signature naming `JsonElement` through the package's `import Std.Json`
// cannot resolve in the standalone recheck.  A whole `Std.*` import covers any
// bare name (the recheck loads no stdlib to tell which); a selective import
// covers only the names it lists.  Sound for the same reason as
// `isWhitelistedStdQualified`: the DLL compiled cleanly and each consumer
// re-resolves the type against the real stdlib.  A contract with no `Std.*`
// import still errors.
func isResolvedByStdImport(d: in Diagnostic, contract: in Meta.Contract): Bool {
  if d.code != "T0010" {
    return false
  }
  val name = extractT0010Name(d.message)
  if Str.isEmpty(name) {
    return false
  }
  var i = 0
  while i < contract.wholeImports.count {
    if contract.wholeImports[i].startsWith("Std.") {
      return true
    }
    i = i + 1
  }
  var j = 0
  while j < contract.selectedImports.count {
    val entry = contract.selectedImports[j]
    if entry.startsWith("Std.") and entry.endsWith("::" + name) {
      return true
    }
    j = j + 1
  }
  false
}

// True iff `d` is a DiagError (vs DiagWarning).
func isErrorDiag(d: in Diagnostic): Bool {
  var isErr = false
  match d.severity {
    case DiagError -> {
      isErr = true
    }
    case DiagWarning -> ()
  }
  isErr
}

// True iff `d` is a T0014 "unknown qualified type 'P.Q.T' (...)" whose
// package `P.Q` is another package of the same restored set (`siblings`).
// The standalone recheck sees a sibling's types only through the flattened,
// unqualified preamble (and leaves out a sibling type this package declares a
// name for), so a signature or alias that names one by its qualified path,
// e.g. `pub alias TenantScope = CloudAgents.Scope.TenantScope`, cannot
// resolve here (#8648).  Sound for the reason `isWhitelistedStdQualified` is:
// the DLL compiled cleanly, so the type exists, and each consumer re-resolves
// it against the sibling artifact's items in its own full type check.
func isQualifiedSiblingType(d: in Diagnostic, siblings: in List[String]): Bool {
  if d.code != "T0014" {
    return false
  }
  val name = extractT0010Name(d.message)
  val dot = Str.lastIndexOfRaw(name, ".")
  if dot <= 0 {
    return false
  }
  siblings.contains(name.substring(0, dot))
}

// Keep error diagnostics that are NOT whitelisted T0010 stdlib
// anchors.  Warnings are dropped — the bridge only cares whether a
// real (non-whitelisted) error fired; warning-only sets count as
// "synthesise succeeded" (#1264).
func filterRealErrors(
  diags: in List[Diagnostic], contract: in Meta.Contract, siblings: in List[String]
): List[Diagnostic] {
  val kept: List[Diagnostic] = newList()
  var i = 0
  while i < diags.count {
    val d = diags[i]
    if isErrorDiag(d) and not isWhitelistedT0010(d) and not isResolvedByStdImport(d, contract) and not isWhitelistedStdQualified(d) and not isQualifiedSiblingType(d, siblings) and not isSynthesizedBodyDiag(d) {
      kept.add(d)
    }
    i = i + 1
  }
  kept
}

/// Synthesise a `RestoredArtifact` into a fully-parsed + type-checked
/// `SynthesisedArtifact`.  Returns `Err(SynthesisDiagnostics)` if
/// either parsing or type-checking surfaces real errors (whitelisted
/// stdlib-anchor `T0010`s are filtered out — see
/// `isWhitelistedStdlibType` for the rationale).
///
/// `preamble` carries extern-type / opaque decls from sibling
/// packages whose names appear in this package's signatures.  Pass
/// an empty list for single-package DLLs (no siblings); the bundled-
/// DLL caller (#1229 Phase A.3.3.c) will pass the union of every
/// sibling's type-declaring decls.
@stable(since = "0.1")
pub func synthesiseArtifact(
  art: in RestoredArtifact, preamble: in List[Meta.ContractDecl]
): Result[SynthesisedArtifact, RestoredLoadError] {
  val noSiblings: List[String] = newList()
  synthesiseArtifactAmong(art, preamble, noSiblings)
}

/// As `synthesiseArtifact`, for an artifact restored together with the
/// packages named in `siblings` (every other package of the restored set):
/// a type this package's contract names by its qualified path in one of
/// them is left to the consumer's full type check, which sees the sibling's
/// items (`isQualifiedSiblingType`, #8648).
pub func synthesiseArtifactAmong(
  art: in RestoredArtifact,
  preamble: in List[Meta.ContractDecl],
  siblings: in List[String],
): Result[SynthesisedArtifact, RestoredLoadError] {
  // Validation source includes the sibling-type `preamble` so the
  // standalone re-typecheck resolves cross-package references in this
  // package's signatures (e.g. `originX(p: Point)` where `Point` is
  // declared by a sibling restored DLL).
  val src = synthesiseSourceWith(art.contract, preamble, false)
  val pr = parse(src)

  // Parse errors are always real — contract Repr should be valid
  // Lyric source by construction.
  val parseErrors = filterRealErrors(pr.diagnostics, art.contract, siblings)
  if parseErrors.count > 0 {
    return Err(error = SynthesisDiagnostics(path = art.dllPath, diags = parseErrors))
  }

  // Contract-surface check: skips declaration-position type validation
  // (#1228) because the sibling-type preamble is deliberately partial —
  // see `Lyric.TypeChecker.checkContractSurface`.
  val cr = checkContractSurface(pr.file)
  val checkErrors = filterRealErrors(cr.diagnostics, art.contract, siblings)
  if checkErrors.count > 0 {
    return Err(error = SynthesisDiagnostics(path = art.dllPath, diags = checkErrors))
  }

  // The STORED `source` carries only this package's OWN declarations —
  // the preamble was a validation aid, not part of this package's
  // surface.  Including it would double-register the sibling types in
  // the consuming bridge's item pool (one copy here, one in the
  // sibling's own artifact), corrupting type resolution.  When
  // `preamble` is empty (every caller before cross-DLL preamble
  // support) this is byte-identical to `pr.file`, so the change is
  // backward-compatible.  Cross-package references in the own decls
  // resolve at bundle time against the sibling artifacts' items.
  val ownSrc = synthesiseSource(art.contract, emptyPreamble())
  val ownPr = parse(ownSrc)

  // The own-source parse should always succeed (it is the same content that
  // type-checked cleanly above, minus the preamble header).  Defensively
  // check for parse errors before storing the AST, so a future edge case
  // does not silently register a malformed file in the bundle's item pool.
  if ownPr.diagnostics.count > 0 {
    return Err(error = SynthesisDiagnostics(path = art.dllPath, diags = ownPr.diagnostics))
  }

  Ok(
    value = SynthesisedArtifact(
      packageName = art.packageName,
      version = art.version,
      dllPath = art.dllPath,
      contract = art.contract,
      source = ownPr.file,
      checkResult = cr,
      shipped = false
    )
  )
}

/// `art` as a `SynthesisedArtifact` without the standalone re-check `synthesiseArtifactAmong` runs: the contract's own source, with
/// its imports, parsed and nothing more.  For an artifact shipped with this compiler (the SDK's own library directory, today the
/// installed standard library), which the same build already checked when it wrote it, and whose declarations a consumer reads
/// from the package interface; a dependency restored from a registry, git or a path takes `synthesiseArtifactAmong` (docs/70
/// phase 5c, D1551).  Re-checking ~100 packages against every sibling's declarations on every build cost several seconds.
/// `checkResult` is the check of an empty package, shared (no consumer reads it).
pub func synthesiseArtifactTrusted(art: in RestoredArtifact): Result[SynthesisedArtifact, RestoredLoadError] {
  val ownPr = parse(synthesiseSourceWithImports(art.contract, emptyPreamble()))
  if ownPr.diagnostics.count > 0 {
    return Err(error = SynthesisDiagnostics(path = art.dllPath, diags = ownPr.diagnostics))
  }
  Ok(
    value = SynthesisedArtifact(
      packageName = art.packageName,
      version = art.version,
      dllPath = art.dllPath,
      contract = art.contract,
      source = ownPr.file,
      checkResult = checkContractSurface(parse("package Std.Trusted\n").file),
      shipped = true
    )
  )
}

/// `art`, a dependency of a build (from a registry, git or a path), checked by where it came from: the one decision point the
/// .NET and JVM loaders share.  Every such artifact takes the full re-check against its siblings today.
pub func synthesiseRestoredDependency(
  art: in RestoredArtifact,
  preamble: in List[Meta.ContractDecl],
  siblings: in List[String],
): Result[SynthesisedArtifact, RestoredLoadError] {
  synthesiseArtifactAmong(art, preamble, siblings)
}

// Empty preamble — a fresh list each call so no caller can alias it.
func emptyPreamble(): List[Meta.ContractDecl] {
  val e: List[Meta.ContractDecl] = newList()
  e
}
