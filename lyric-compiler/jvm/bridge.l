//! jvm/bridge.l — Self-hosted JVM compilation pipeline (Phase R4).
//!
//! Public entry point that chains the self-hosted Lyric pipeline to produce a
//! JAR file from Lyric source text.  Calls parse → typecheck → modecheck →
//! elaborate → mono → codegen → lower → write.
package Jvm.Bridge

import Std.Core
import Std.Collections
import Std.String as Str
import Std.Console as Console
import Std.Environment as TirEnv
import Std.Encoding as Encoding
import Std.Path as Path
import Std.File as File
import Std.Zip as Zip
import Lyric.Tir.Build as TirBuild
import Lyric.Tir.{TSymEntry, TFnDecl, TImplDecl, TPackage}
import Lyric.Tir.Mono as TirMono
import Lyric.Tir.Mono.{instancesPackageName}
import Lyric.Symbols
import Lyric.BuildDefines as BD
import Lyric.ContractMeta as Meta
import Lyric.AnnotationMetaEmit as AnnotationMeta
import Lyric.IfaceBuild as IfaceBuild
import Jvm.Linkage.{withJvmFunctionLinkage, packageClassOwner, setRestoredJvmLinks}
import Jvm.LinkageInst.{InstanceLinkIn, InstanceMember, setInstanceLinkage, withJvmInstanceLinkage}
import Lyric.Iface.{restoredInstanceGaps, restoredInstanceRows, resetRestoredInterfaces, snapshotRestoredInterface, restoredInterfaceSnapshot, restoredSensitiveKeys, LinkageProblem}
import Lyric.VerifierIface.{PackageProofs}
import Lyric.Lexer
import Lyric.Parser
import Lyric.TypeChecker
import Lyric.ModeChecker
import Lyric.ContractElaborator
import Lyric.Propagate
import Lyric.AliasRewriter as Aliases
import Lyric.BareFuncRef as BFR
import Lyric.TypeAliasResolve as TAR
import Lyric.Resolve.{perFileImports}
import Lyric.Weaver as Weaver
import Lyric.WireExpand as WireExpand
import Lyric.PluginExpand as PluginExpand
import Lyric.DiagnosticUtil as DiagUtil
import Lyric.Mono
import Lyric.Derives
import Lyric.Pipeline
import Lyric.ContractMeta as Meta
import Lyric.RestoredPackages
import Jvm.Kernel
import Jvm.Classfile
import Jvm.Lowering
import Jvm.AutoFfi
import Jvm.ClassReader as CR
import Jvm.Codegen
import Jvm.TirLower as TirLower
import Jvm.Driver

// Every TRUE reserved-keyword diagnostic in `diags` — "'<keyword>' is a
// reserved keyword and cannot be used as a <X> name/binding name/identifier
// or value here" (#5550).  Unlike other parser diagnostics that can be a
// self-hosted-parser-gap false positive against stdlib source (the reason
// stdlib parse diagnostics are otherwise advisory, see the call site in
// `compileProjectToJarBundledWithRestored`), a genuine reserved-keyword
// diagnostic is never a false positive: it fires only when
// `readIdent`/pattern/expression parsing could not bind a real identifier at
// all, so the offending AST node carries a synthetic "<error>" name that is
// guaranteed to reach codegen malformed (e.g. as an unsupported
// assignment-target shape) and panic with a message that does not name the
// real cause.
//
// Correction (review finding #6953): code alone is NOT a safe filter.
// `parser_exprs.l` reuses the P0051 code for three unrelated "expected ')' to
// close a parenthesised/tuple/type expression" diagnostics that have nothing
// to do with reserved keywords and CAN be a self-hosted-parser-gap false
// positive against stdlib source — matching on code alone would hard-abort
// the JVM bundle build for those too. All three genuine reserved-keyword call
// sites (`parser_core.l`, `parser_exprs.l` pattern and expression position)
// share the substring "reserved keyword" in their message; the three
// unrelated sites do not. Filter on both.
func reservedKeywordDiags(diags: in List[Diagnostic]): List[Diagnostic] {
  val matched: List[Diagnostic] = newList()
  var i = 0
  while i < diags.count {
    if diags[i].code == "P0051" and Str.contains(diags[i].message, "reserved keyword") {
      matched.add(diags[i])
    }
    i = i + 1
  }
  matched
}

// Returns Some(typeName) if func main() has a 2-slot return type (Long or Double);
// None otherwise.  These types require POP2 to discard, but the JVM main wrapper
// only emits a single-slot POP — so they must be rejected before codegen rather
// than panicking inside codegenPackage.
func mainReturns2SlotType(file: in SourceFile): Option[String] {
  var i = 0
  while i < file.items.count {
    val item = file.items[i]
    match item.kind {
      case IFunc(decl) -> {
        if decl.name == "main" {
          match decl.ret {
            case Some(te) -> {
              match te.kind {
                case TRef(path) -> {
                  if path.segments.count > 0 {
                    val last = path.segments[path.segments.count - 1]
                    if last == "Long" or last == "Double" {
                      return Some(last)
                    }
                  }
                }
                case _ -> ()
              }
            }
            case None -> ()
          }
        }
      }
      case _ -> ()
    }
    i = i + 1
  }
  return None
}

// `Std.Encoding.encodeUtf8` returns `slice[Byte]`; `Jvm.Zip.ZipEntry.data`
// wants `List[Byte]` (it accumulates entries alongside compiled class-file
// byte lists). Plain copy, no re-encoding.
func utf8SliceToByteList(bs: in slice[Byte]): List[Byte] {
  val result: List[Byte] = newList()
  var i = 0
  while i < bs.length {
    result.add(bs[i])
    i = i + 1
  }
  result
}

// Re-attach same-file pub generic `func`s the monomorphizer stripped, so the
// embedded contract's declaration list still carries them (#4994 review
// finding). `Lyric.Mono` (shared `pipeCheckAndMono`, target-agnostic) drops
// a generic `pub func` from a file's item list once every call site in that
// SAME compilation unit has been specialised into a concrete copy — correct
// for codegen (nothing calls the generic original directly any more) but
// wrong for a contract meant to describe the package's public API to
// EXTERNAL consumers, who need the generic declaration itself (its own
// call sites live in a DIFFERENT file, so `Lyric.Mono` never sees them and
// they will fail to resolve without it). `Msil.Bridge` hit this exact
// failure mode building `Lyric.Contract.<Pkg>` resources for its own
// project-as-DLL bundles and fixed it with `withGenericFuncsForContract`;
// this mirrors that verbatim (same merge rule: keep every `postMono` item,
// then walk `preMono` adding back any `pub`+generic `IFunc` whose name
// isn't already present post-mono).
func withGenericFuncsForContract(preMono: in SourceFile, postMono0: in SourceFile): SourceFile {
  val items: List[Item] = newList()
  val postFuncNames: Map[String, Bool] = newMap()
  // A value-generic record is emitted with its value parameters erased
  // (D173); its contract keeps them, so another package can name `Ints[3]`.
  val postMono = withValueRecordsAsWritten(preMono, postMono0)
  var pi = 0
  while pi < postMono.items.count {
    val it = postMono.items[pi]
    match it.kind {
      case IFunc(decl) -> {
        if not postFuncNames.containsKey(decl.name) {
          postFuncNames.add(decl.name, true)
        }
      }
      case _ -> ()
    }
    items.add(it)
    pi = pi + 1
  }
  var gi = 0
  while gi < preMono.items.count {
    val it = preMono.items[gi]
    match it.kind {
      case IFunc(decl) -> {
        val isGeneric = match decl.generics { case Some(_) -> true; case None -> false }
        if isGeneric and not postFuncNames.containsKey(decl.name) {
          items.add(it)
        }
      }
      case _ -> ()
    }
    gi = gi + 1
  }
  SourceFile(
    moduleDoc = postMono.moduleDoc,
    files = postMono.files,
    fileAnnotations = postMono.fileAnnotations,
    packageDecl = postMono.packageDecl,
    imports = postMono.imports,
    items = items,
    span = postMono.span
  )
}

// Build this package's `Lyric.Contract.<Pkg>` JAR resource entry (#4994) as
// a (name, bytes) pair: mirrors `Msil.Bridge`'s `embedLyricContract` for a
// project-as-DLL bundle, except the payload lands as a plain named ZIP entry
// (no CLI/PE manifest-resource table on the JVM side) rather than a
// `ManifestResource` row. `Lyric.ContractMeta.buildContractFromFile` /
// `contractToJson` are already target-agnostic (pure structural walk over
// the parsed `SourceFile` plus a JSON string writer) — the only
// JVM-specific piece is where the bytes end up. Read back by
// `Lyric.ContractMeta.readAllContractsFromJarFile`.
//
// `preMono` is the file as it stood just before `runMiddleEnd` (which calls
// `pipeCheckAndMono` internally); `postMono` is the file `runMiddleEnd`
// returned. Both are needed only for `withGenericFuncsForContract`'s
// re-attachment merge, above.
//
// Returns a plain `(String, List[Byte])` pair rather than a
// `Jvm.Zip.ZipEntry` — see `Jvm.Driver.writeJarFromClassesWithResources`'s
// doc comment for why threading that record through this file didn't work.
//
// Always suffixed (`Lyric.Contract.<Pkg>`), never the bare legacy
// `Lyric.Contract` name the MSIL bridge uses for a genuinely single-package
// assembly: every JVM build — including a one-file program — routes through
// THIS multi-package bridge (`compileToJarBundledWithFeatures` forwards a
// single source into a one-element `pkgSrcs` list), so there is no separate
// single-package JVM emission path to give the bare name meaning, and the
// reader scans for either form regardless.
func contractZipEntry(
  preMono: in SourceFile, postMono: in SourceFile, pkgName: in String, version: in String
): (String, List[Byte]) {
  val withGenerics = withGenericFuncsForContract(preMono, postMono)
  val contract = Meta.buildContractFromFile(withGenerics, version)
  val json = Meta.contractToJson(contract);
  ("Lyric.Contract." + pkgName, utf8SliceToByteList(Encoding.encodeUtf8(json)))
}

// Build this package's `Lyric.AnnotationMeta.<Pkg>` JAR resource entry
// (#6866, D-progress-941): mirrors `contractZipEntry` above, except the
// payload is `config { }` field annotations rather than the public-API
// contract. `preMono` (not `postMono`) is used — like `Msil.Bridge`'s
// `embedLyricAnnotationMeta` — because `config` blocks and their field
// annotations are untouched by `Lyric.Mono`, so either file would do, but
// `preMono` keeps this consistent with `contractZipEntry`'s own
// pre-mono-for-completeness reasoning above.
func annotationMetaZipEntry(preMono: in SourceFile, pkgName: in String): (String, List[Byte]) {
  val fields = AnnotationMeta.collectAnnotatedFields(preMono)
  val json = AnnotationMeta.emitAnnotationMetaJson(fields);
  ("Lyric.AnnotationMeta." + pkgName, utf8SliceToByteList(Encoding.encodeUtf8(json)))
}

/// Compile `source` to a JAR at `outputPath`.
///
/// Returns true on success; false if the source contains parse errors or the
/// JAR write fails.  `packageName` is the Lyric package identifier the F# CLI
/// derives from the source filename — it is used as the `Lyric-Package`
/// manifest attribute.  The JVM `Main-Class` attribute is derived from the
/// source's actual `package` declaration so a Lyric program saved as
/// `hello_jvm.l` but declaring `package Hello` still produces a runnable
/// `java -jar` artefact.
/// Band 6: accept pre-read stdlib source texts and use them as imported items
/// for cross-package type resolution.  Callers (F# shims) read the stdlib .l
/// files from disk and pass them here; this function parses them and feeds the
/// resulting items to checkWithImports so that stdlib names like `List`, `Option`,
/// `Result`, and `Map` resolve correctly rather than raising T0010 / T0014.
pub func compileToJar(
  source: in String,
  outputPath: in String,
  packageName: in String,
  stdlibSources: in List[String],
  packageVersion: in String,
): Bool {
  // The typed IR is the only body lowering (D1125, D1438): the AST-only path this entry used to run has no lowering left, so it is the
  // bundled build, which builds the typed IR of every package.
  compileToJarBundled(source, outputPath, packageName, stdlibSources, packageVersion)
}

// ─────────────────────────────────────────────────────────────────────────────
// Multi-package JAR compilation (#1611).
//
// `compileToJar` above bundles only the user's own package, so a program that
// imports `Std.Testing` (or any stdlib package whose *functions* it calls)
// links but then faults at runtime — the callee's bytecode is absent.
// `compileToJarBundled` closes that gap: it compiles the user package plus the
// transitive closure of its stdlib imports into a single runnable JAR, and
// builds one cross-package call registry (JvmFuncSig) so every call site
// resolves its callee's host class + descriptor regardless of declaring package.
//
// Each package is lowered with its *own* constant pool.  Every package that
// reaches the bundling loop is in the user program's transitive import closure
// — i.e. it is *referenced* by the build — so a codegen failure for it is a
// real bug in a package the program depends on and is **fatal at compile time**
// (J1 B-6, #2664).  Mirrors the MSIL bridge, where the per-package codegen loop
// (`compileProjectToMsil`) likewise lets a codegen failure propagate rather than
// swallowing it.  Packages that are *not* in the closure are never added to the
// bundle list (the closure walk's `case None ->` arm), so they cannot mask a
// failure: their bytecode is simply absent, and a genuinely-unreached reference
// resolves lazily at a call that never happens.
// ─────────────────────────────────────────────────────────────────────────────
// Join a ModulePath's segments with "." (the Lyric package-name spelling).
func dottedPath(path: in ModulePath): String {
  pipeDottedPath(path)
}

// ── Host iteration protocol of extern types (D302) ───────────────────────────
//
// A `for` over an `extern type` of no type parameters or of two or more binds
// the element type the JVM class's `Iterable<T>` declares.  The checker is
// target-agnostic and cannot read class files, so this reads them before the
// check (JDK modules, `LYRIC_FFI_JARS`) and hands the answers over in
// `MiddleEndOptions.externIterResolver`.
func jvmIterElemOfSig(sig: in CR.GenSig): ExternIterElem {
  match sig {
    case CR.GSVar(n) -> {
      if n.length > 1 and n.substring(0, 1) == "#" {
        EIEArg(index = parseIntOr(n.substring(1, n.length - 1), 0))
      } else {
        EIEHost(hostName = "java.lang.Object", args = newList())
      }
    }
    case CR.GSWild -> EIEHost(hostName = "java.lang.Object", args = newList())
    case CR.GSArray(_) -> EIEHost(hostName = "an array type", args = newList())
    case CR.GSClass(name, args) -> {
      if name == "java/lang/Integer" {
        EIEPrim(name = "Int")
      } else if name == "java/lang/Long" {
        EIEPrim(name = "Long")
      } else if name == "java/lang/Boolean" {
        EIEPrim(name = "Bool")
      } else if name == "java/lang/Double" {
        EIEPrim(name = "Double")
      } else if name == "java/lang/String" {
        EIEPrim(name = "String")
      } else if name == "java/lang/Byte" {
        EIEPrim(name = "Byte")
      } else {
        val conv: List[ExternIterElem] = newList()
        for a in args {
          conv.add(jvmIterElemOfSig(a))
        }
        EIEHost(hostName = externHostBase(name), args = conv)
      }
    }
  }
}

func parseIntOr(s: in String, dflt: in Int): Int {
  var n = 0
  var i = 0
  if s.length == 0 {
    return dflt
  }
  while i < s.length {
    val c = s.substring(i, 1)
    if c < "0" or c > "9" {
      return dflt
    }
    n = n * 10 +
      (
        if c == "0" {
          0
        } else if c == "1" {
          1
        } else if c == "2" {
          2
        } else if c == "3" {
          3
        } else if c == "4" {
          4
        } else if c == "5" {
          5
        } else if c == "6" {
          6
        } else if c == "7" {
          7
        } else if c == "8" {
          8
        } else {
          9
        }
      )
    i = i + 1
  }
  n
}

/// The per-compilation class loader and answer cache the resolver
/// reads and fills.
pub record JvmHostIterIndex {
  ctx: AutoFfiCtx
  answered: Map[String, Bool]
  known: Map[String, ExternIterInfo]
  bases: Map[String, List[String]]
  basesAnswered: Map[String, Bool]
  members: Map[String, ExternMemberType]
  membersAnswered: Map[String, Bool]
  memberSigs: Map[String, List[ExternMemberSig]]
  memberSigsAnswered: Map[String, Bool]
}

pub func newJvmHostIterIndex(ctx: in AutoFfiCtx): JvmHostIterIndex {
  JvmHostIterIndex(
    ctx = ctx,
    answered = newMap(),
    known = newMap(),
    bases = newMap(),
    basesAnswered = newMap(),
    members = newMap(),
    membersAnswered = newMap(),
    memberSigs = newMap(),
    memberSigsAnswered = newMap()
  )
}

// A JVM member descriptor as what the checker types the member: the Lyric
// primitives the host ones map to and the classes, as host names.  A host
// reference may be null, which a Lyric `String` or class value cannot be, so a
// `java.lang.String` result is the host class, not Lyric's `String` (a kernel
// that wants an `Option` declares it and the backend wraps the null).  A short,
// float or array is None (the checker leaves it unchecked).
// A JVM parameter descriptor as an element: what `jvmMemberTypeOfDesc` makes of a
// result, and for an array or an unmapped primitive (`short`, `float`) the host
// name that matches no Lyric type.
func jvmElemOfDesc(desc: in String): ExternIterElem {
  // An array of `E` is the array name applied to `E` (D472); the name is `hostArrayName` in
  // `Lyric.Tir.Build`, which this package does not import.
  if desc.length > 1 and desc.substring(0, 1) == "[" {
    val elem: List[ExternIterElem] = newList()
    elem.add(jvmElemOfDesc(desc.substring(1, desc.length - 1)))
    return EIEHost(hostName = "an array, pointer or by-reference type", args = elem)
  }
  match jvmMemberTypeOfDesc(desc) {
    case Some(EMTType(elem)) -> elem
    case _ -> if desc == "F" {
      EIEHost(hostName = "java.lang.Float", args = newList())
    } else if desc == "S" {
      EIEHost(hostName = "java.lang.Short", args = newList())
    } else {
      EIEHost(hostName = "an array, pointer or by-reference type", args = newList())
    }
  }
}

func jvmMemberTypeOfDesc(desc: in String): Option[ExternMemberType] {
  if desc == "V" {
    Some(value = EMTVoid)
  } else if desc == "I" {
    Some(value = EMTType(elem = EIEPrim(name = "Int")))
  } else if desc == "J" {
    Some(value = EMTType(elem = EIEPrim(name = "Long")))
  } else if desc == "Z" {
    Some(value = EMTType(elem = EIEPrim(name = "Bool")))
  } else if desc == "C" {
    Some(value = EMTType(elem = EIEPrim(name = "Char")))
  } else if desc == "B" {
    Some(value = EMTType(elem = EIEPrim(name = "Byte")))
  } else if desc == "D" {
    Some(value = EMTType(elem = EIEPrim(name = "Double")))
  } else if desc == "Ljava/lang/String;" {
    Some(value = EMTType(elem = EIEHost(hostName = "java.lang.String", args = newList())))
  } else if desc.length > 2 and desc.substring(0, 1) == "L" {
    val cls = desc.substring(1, desc.length - 2).replace("/", ".")
    Some(value = EMTType(elem = EIEHost(hostName = externHostBase(cls), args = newList())))
  } else {
    None
  }
}

impl ExternIterResolver for JvmHostIterIndex {
  func resolveIter(clrName: in String, arity: in Int): Option[ExternIterInfo] {
    if not self.answered.containsKey(clrName) {
      self.answered.add(clrName, true)
      val r = iterProtocolOfExternJvm(self.ctx, externHostBase(clrName), arity)
      if r.typed {
        self.known.add(clrName, EIIElem(elem = jvmIterElemOfSig(r.elem)))
      } else if r.found {
        self.known.add(clrName, EIIObject)
      } else if not r.unresolved {
        self.known.add(clrName, EIINone)
      }
    }
    mapGet(self.known, clrName)
  }

  func resolveBases(clrName: in String): Option[List[String]] {
    if not self.basesAnswered.containsKey(clrName) {
      self.basesAnswered.add(clrName, true)
      match hostSupertypesOfExternJvm(self.ctx, externHostBase(clrName)) {
        case Some(names) -> self.bases.add(clrName, names)
        case None -> ()
      }
    }
    mapGet(self.bases, clrName)
  }

  func resolveMember(clrName: in String, member: in String, argc: in Int, isProperty: in Bool): Option[ExternMemberType] {
    val key = externMemberCacheKey(clrName, member, argc, isProperty)
    if not self.membersAnswered.containsKey(key) {
      self.membersAnswered.add(key, true)
      match hostMemberDescsOfExternJvm(self.ctx, externHostBase(clrName), member, argc, isProperty) {
        case Some(descs) -> {
          val results: List[ExternMemberType] = newList()
          for d in descs {
            match jvmMemberTypeOfDesc(d) {
              case Some(m) -> results.add(m)
              case None -> return None
            }
          }
          match externMemberAgreed(results) {
            case Some(m) -> self.members.add(key, m)
            case None -> ()
          }
        }
        case None -> ()
      }
    }
    mapGet(self.members, key)
  }

  func resolveMemberSigs(
    clrName: in String, member: in String, argc: in Int, isProperty: in Bool
  ): Option[List[ExternMemberSig]] {
    val key = externMemberCacheKey(clrName, member, argc, isProperty)
    if not self.memberSigsAnswered.containsKey(key) {
      self.memberSigsAnswered.add(key, true)
      match hostMemberSigDescsOfExternJvm(self.ctx, externHostBase(clrName), member, argc, isProperty) {
        case Some(descs) -> {
          val sigs: List[ExternMemberSig] = newList()
          for d in descs {
            val ps: List[ExternIterElem] = newList()
            for pd in d.params {
              ps.add(jvmElemOfDesc(pd))
            }
            val ret = match jvmMemberTypeOfDesc(d.ret) { case Some(m) -> m; case None -> EMTType(elem = jvmElemOfDesc(d.ret)) }
            sigs.add(ExternMemberSig(isStatic = d.isStatic, params = ps, ret = ret))
          }
          self.memberSigs.add(key, sigs)
        }
        case None -> ()
      }
    }
    mapGet(self.memberSigs, key)
  }

  func resolveIsAbstract(clrName: in String): Option[Bool] {
    match loadClass(self.ctx, externHostBase(clrName)) {
      case Some(ci) -> Some(value = ci.isAbstract)
      case None -> None
    }
  }
}

/// The resolver a check reads class files through, as the one-element list
/// `MiddleEndOptions.externIterResolver` takes.
pub func jvmIterResolver(ix: in JvmHostIterIndex): List[ExternIterResolver] {
  val rs: List[ExternIterResolver] = newList()
  rs.add(ix)
  rs
}

// Run the middle-end (type check → mode check → contract elaborate →
// `?`-propagation lower → derive → monomorphise → weave) on one parsed file.
// Returns the post-weave file, or None if a fatal type-check (user-owned
// packages only, see `tcFatalUserPkg` below) / mode-check / propagate /
// mono / weave diagnostic was raised.
//
// Mirrors the MSIL bridge's per-package pass order (`?`-propagation after the
// elaborator, `monoFileWithImports` fed the stdlib's generic `pub func`s, then
// `Weaver.weaveFileWithDiagsAndTemplates` before codegen) so the JVM target
// weaves aspects (including cross-package from-instance aspects, #3414) and
// specialises cross-package generics with the same semantics (J2 / docs/44 §5,
// #2665).
//
// `templates` is the aspect-template map built from all packages in the
// bundle before the weave loop; `weaveFileWithDiagsAndTemplates` resolves
// from-instance aspects against it.  Pass an empty map for single-file builds.
//
// `stdlibGenFuncs` supplies the stdlib's pure-Lyric `pub func`s to the
// monomorphizer so cross-package generic calls specialise into this bundle —
// both the generic funcs themselves and, since #7084, the non-generic ones
// too (inference evidence only; see `collectStdlibNonGenericFuncsJvm`'s doc
// comment), each call site's `allMonoFuncs` merges both lists before calling
// into here.
//
// `tcFatalUserPkg` selects the type-check gating policy.  The user's own
// packages (the main file and sibling project packages) pass `true`:
// error-severity type diagnostics fail the build, exactly as on the MSIL
// target (#5609 item 1 — the JVM build previously printed error[T00xx]
// and still reported "built").  Bundled stdlib packages pass `false`:
// their type check stays advisory AND suppressed — the self-hosted
// checker lacks full builtin coverage on stdlib source, and echoing that
// noise would leak onto every *successful* build's output.  Real errors
// still gate on the mode-check / propagate / mono / weave passes for
// every package.  Thin wrapper over `Lyric.Pipeline.pipeMiddleEnd`,
// which owns the pass order; this bridge's per-target choices are the
// derive-with-imports project semantics and the stdlib-advisory type
// check.
// `typeIndex` (#7497): the project build's own precomputed
// `Weaver.TypeOwnerIndex` — see `pipeMiddleEnd`'s doc comment. `None` builds
// it fresh from `importedPkgs` for this call alone (unused by either current
// caller, kept for parity with `pipeMiddleEnd`'s own on-demand fallback).
func runMiddleEnd(
  file0: in SourceFile,
  importedPkgs: in List[ImportedPackage],
  stdlibGenFuncs: in List[FunctionDecl],
  templates: in Map[String, Weaver.CollectedTemplate],
  tcFatalUserPkg: in Bool,
  pkgLabel: in String,
  files: in List[String],
  checkedOut: in List[SourceFile],
  recvClassesOut: in Map[String, String],
  aritiesOut: in Map[String, Int],
  typeIndex: in Option[Weaver.TypeOwnerIndex],
  ioForbiddenReason: in String,
  contractsEnabled: in Bool = true,
  quietWarnings: in Bool = false,
  sink: in DiagSink = printDiagnostics(),
  externIter: in List[ExternIterResolver] = newList(),
  ifaceOut: in List[IfaceBuild.IfaceOutcome] = newList(),
  buildInterface: in Bool = false,
  calleesOut: in Map[String, String] = newMap(),
  depDefaults: in TirBuild.DepDefaults = pipeNewDepDefaults(),
  genericItemsOut: in List[Item] = newList(),
  tirOut: in List[TirBuild.PackageBuild] = newList(),
  tirInterner: in List[DefPathInterner] = newList(),
  rangeSubjectsOut: in Map[String, String] = newMap(),
  proofs: in Option[PackageProofs] = None,
  templateFile: in Option[SourceFile] = None,
): Option[SourceFile] {
  val importedItems = flattenImportedItems(importedPkgs)
  val opts = jvmMiddleEndOptions(
    tcFatalUserPkg,
    pkgLabel,
    files,
    checkedOut,
    recvClassesOut,
    aritiesOut,
    ioForbiddenReason,
    contractsEnabled,
    quietWarnings,
    sink,
    externIter,
    ifaceOut,
    buildInterface,
    calleesOut,
    depDefaults,
    genericItemsOut,
    true,
    tirOut,
    tirInterner,
    rangeSubjectsOut,
    proofs,
    templateFile
  )
  // `@library` extern funcs become foreign-function downcall methods (D158).
  match pipeMiddleEnd(file0, importedPkgs, importedItems, stdlibGenFuncs, pipeInterfaceDecls(importedItems), pipeRecordDecls(importedItems), templates, opts, typeIndex) {
    case Some(f) -> Some(value = pipeCBindingsToFuncs(f))
    case None -> None
  }
}

/// Make the package interfaces the restored JARs embed (`META-INF/lyric/<Pkg>.lyri`, docs/70 §9.6)
/// readable to the packages checked against them: a call that leaves out an argument a restored
/// package declares takes the default its interface carries (D482).  A JAR that cannot be read, or
/// carries none, contributes nothing: the call is then counted.
func registerRestoredInterfacesJvm(store: in TirBuild.DepDefaults, restoredArtifacts: in List[LoadedArtifact]) {
  resetRestoredInterfaces()
  val prefix = "META-INF/lyric/"
  val limits = Zip.ZipLimits(
    maxEntries = 65535,
    maxEntrySize = 536870912i64,
    maxTotalSize = 4294967296i64,
    maxRatio = 1000i64
  )
  // A bundle holds one artifact per package, all of one JAR: its entries are read once.
  val read: Map[String, Bool] = newMap()
  for ra in restoredArtifacts {
    if read.containsKey(ra.dllPath) {
      continue
    }
    read.add(ra.dllPath, true)
    if Str.endsWith(ra.dllPath, ".jar") {
      match File.readBytes(ra.dllPath) {
        case Ok(jar) -> match Zip.readZipDirectory(jar, limits) {
          case Ok(entries) -> {
            for e in entries {
              if Str.startsWith(e.name, prefix) and Str.endsWith(e.name, ".lyri") {
                match Zip.readZipEntry(jar, e) {
                  case Ok(bytes) -> {
                    val pkgName = e.name.substring(prefix.length, e.name.length - prefix.length - 5)
                    snapshotRestoredInterface(pkgName, bytes)
                    TirBuild.registerInterface(store, pkgName, bytes)
                  }
                  case Err(_) -> ()
                }
              }
            }
          }
          case Err(_) -> ()
        }
        case Err(_) -> ()
      }
    }
  }
}

/// Whether the package skips the AST monomorphiser (docs/70 phase 4b part 21, D1406): the JVM lowers every function from the typed IR, where
/// `Lyric.Tir.Mono` makes the instances, so nothing reads an AST specialisation (the MSIL twin is D1383).  Every package skips it (D1438).
func skipAstMonoJvm(label: in String): Bool {
  pipeSkipsAstMono(label, true)
}

// The middle-end options a JVM project build checks and lowers a package
// with: `runMiddleEnd`'s, and `checkProjectTypesJvm`'s for the passes up to
// the mode check.
func jvmMiddleEndOptions(
  tcFatal: in Bool,
  pkgLabel: in String,
  files: in List[String],
  checkedOut: in List[SourceFile],
  recvClassesOut: in Map[String, String],
  aritiesOut: in Map[String, Int],
  ioForbiddenReason: in String,
  contractsEnabled: in Bool,
  quietWarnings: in Bool,
  sink: in DiagSink = printDiagnostics(),
  externIter: in List[ExternIterResolver] = newList(),
  ifaceOut: in List[IfaceBuild.IfaceOutcome] = newList(),
  buildInterface: in Bool = false,
  calleesOut: in Map[String, String] = newMap(),
  depDefaults: in TirBuild.DepDefaults = pipeNewDepDefaults(),
  genericItemsOut: in List[Item] = newList(),
  wantTir: in Bool = false,
  tirOut: in List[TirBuild.PackageBuild] = newList(),
  sharedInterner: in List[DefPathInterner] = newList(),
  rangeSubjectsOut: in Map[String, String] = newMap(),
  proofs: in Option[PackageProofs] = None,
  templateFile: in Option[SourceFile] = None,
): MiddleEndOptions {
  // #7198: JVM's `async func` lowering is a synchronous stub with no suspend point, so F0045's
  // CLR-verifier-suspend-in-protected-region hazard (`awaitInTryIsHazard`) never fires on this target.
  MiddleEndOptions(
    externIterResolver = externIter,
    genericInterfaces = true,
    tcFatal = tcFatal,
    tcReport = false,
    pkgLabel = pkgLabel,
    filePaths = files,
    awaitInTryIsHazard = false,
    bindListLiteralTypes = false,
    awaitAsyncCalls = false,
    contractsEnabled = contractsEnabled,
    checkedSourceOut = checkedOut,
    memberRecvClassesOut = recvClassesOut,
    methodCallAritiesOut = aritiesOut,
    calleeSitesOut = calleesOut,
    rangeSubjectsOut = rangeSubjectsOut,
    typeArgCalleesOut = newMap(),
    genericItemsOut = genericItemsOut,
    foreignValueRecordsOut = newList(),
    arraysAsLists = true,
    primitiveArrays = true,
    foreignRecvClasses = true,
    ioForbiddenReason = ioForbiddenReason,
    quietWarnings = quietWarnings,
    stringSurface = jvmStringSurface(),
    sink = sink,
    buildInterface = buildInterface,
    templateFile = templateFile,
    interfaceTargets = jvmInterfaceTarget(),
    interfaceOut = ifaceOut,
    depDefaults = depDefaults,
    carriedFunctionsOnly = true,
    skipAstMono = skipAstMonoJvm(pkgLabel),
    keepGenericExternWrappers = true,
    proofs = proofs,
    wantTir = wantTir,
    tirOut = tirOut,
    sharedInterner = sharedInterner
  )
}

func jvmInterfaceTarget(): List[String] {
  val ts: List[String] = newList()
  ts.add("jvm")
  ts
}

// The package interface (docs/70 §9.6) as a `META-INF/lyric/<Pkg>.lyri` JAR
// entry, or nothing when the build produced none (an executable).
func interfaceZipBytes(
  outcomes: in List[IfaceBuild.IfaceOutcome],
  version: in String,
  pkgName: in String,
  problems: in List[Diagnostic],
): Option[List[Byte]] {
  match IfaceBuild.builtBytesOf(outcomes) {
    case Some(bytes) -> match IfaceBuild.withPackageVersionBytes(bytes, version) {
      case Ok(versioned) -> Some(value = utf8SliceToByteList(versioned))
      case Err(why) -> {
        problems.add(
          errorDiagnostic(
            "I0005",
            "the interface of " + pkgName + " could not record its version: " + why,
            pointSpan(initialPosition())
          )
        )
        None
      }
    }
    case None -> None
  }
}

func interfaceZipName(pkgName: in String): String {
  "META-INF/lyric/" + pkgName + ".lyri"
}

// The `String` method surface of `--target jvm` (#7204): the lowering's own
// intrinsics plus every method auto-FFI can resolve against `java.lang.String`.
// The JDK's method names are read once per process.
val jvmStringSurfaceCell: List[StringMethodSurface] = newList()

func jvmStringSurface(): StringMethodSurface {
  if jvmStringSurfaceCell.count == 0 {
    jvmStringSurfaceCell.add(SMSOpen(hostMethods = instanceMethodNames(buildAutoFfiCtx(), "java.lang.String")))
  }
  jvmStringSurfaceCell[0]
}

// #6404: resolve `alias X = ...` references in `file` to their underlying
// `TypeExpr`, structurally, once. Must run BEFORE ANY signature/case/ctor
// registration reads the file — `compileProjectToJarBundledWithFeatures`
// pre-registers the user package's own signatures/cases/ctors (bundle-wide,
// first-wins registries) from the raw parsed file, well before its own
// `runMiddleEnd` call, so resolving any later (post-middle-end, or only
// inside `codegenPackageInto`) is too late: those registries would already
// have cached the unresolved alias name and every consumer — including the
// package's OWN later, correctly-resolved codegen — loses to the stale
// first-wins entry. Resolving here, right after parse + wire-expand +
// import-alias-rewrite and before type-check, is also harmless to
// type-check diagnostics: `alias` is fully transparent (language reference),
// so the type checker already treats an alias and its target as the same
// type — this can only change diagnostic WORDING (`Meters` vs `Long`), never
// pass/fail. See `Lyric.TypeAliasResolve`'s module doc for the full design
// rationale. STALE CLAIM CORRECTED (#6413): this pass was originally JVM-only
// on the belief MSIL's `cctx.aliasTargets` (#3673) covered MSIL universally —
// the #6410/#6411 review round found a shape it didn't (`alias L = List`
// used as a generic-application head) and wired this SAME pass into
// `Msil.Bridge` too (D-progress-748). Both bridges now run it.
func resolveTypeAliases(file: in SourceFile): SourceFile {
  TAR.resolveAliasesInFile(BFR.collectFuncAliasTargets(file), file)
}

// `array[N, T]` is a `List[T]` on this target (D167), except that one of a
// primitive element is the matching typed Java array (#8041): the middle end
// lowers every array operation and type (`MiddleEndOptions.arraysAsLists`,
// `primitiveArrays`), but the
// signature, field, case and constructor registries are built from the parsed
// file before it runs, so they are built from this copy with the array types
// already spelled as lists.  The middle end itself is given the original,
// which the type checker needs.
func arrayTypesAsLists(file: in SourceFile): SourceFile {
  val marker: Map[String, TypeExpr] = newMap()
  marker.add(arraysAsListsKey(), TypeExpr(kind = TUnit, span = file.span))
  marker.add(primitiveArraysKey(), TypeExpr(kind = TUnit, span = file.span))
  TAR.resolveAliasesInFile(marker, file)
}

// The array-typed original of `f` (a package's file, registered by package
// name) when `f` is its list-typed copy, else `f`.
func arrayTypedOrSelf(originals: in Map[String, SourceFile], f: in SourceFile): SourceFile {
  match mapGet(originals, dottedPath(f.packageDecl.path)) {
    case Some(orig) -> orig
    case None -> f
  }
}

// Collect every pure-Lyric generic `pub func` from the parsed stdlib source
// files so the monomorphizer can specialise cross-package generic call sites —
// e.g. `mapGet(m, "k")` -> a concrete `mapGet__String__String` copy emitted
// into the bundle — instead of leaving the generic return erased.  Same
// filter as `Msil.Bridge.collectStdlibGenericFuncs` (shared in
// `Lyric.Pipeline.pipeAddGenericFuncs`), operating directly on the
// already-parsed `SourceFile`s this bridge holds.  No `requirePub` — all
// stdlib items are implicitly public; `excludeIntrinsics` keeps `mapGet`
// with its codegen intrinsic.
//
// Also feeds every stdlib union's inference-only case-constructor synths
// (`Lyric.Mono.unionCtorInferenceDecls` — `Some`/`None`/`Ok`/`Err`/…) into
// the SAME list, mirroring `Msil.Bridge.collectStdlibUnionCtorDecls`
// (#5970 CI follow-up): without these, `Lyric.Mono.bindPatternEnvMono`'s
// `PConstructor` arm finds `state.ctorCandidates` empty for every stdlib
// union case on the JVM target, so it can never trust exactly-one-candidate
// and evicts the match-bound pattern variable's type from `env` instead of
// tracking it — e.g. `case Some(mm) -> mapKeys(mm)` never learns `mm : Map[K,
// V]`. Pre-#5970 this stayed invisible: mono's Object-defaulted fallback
// applied unconditionally, and the JVM backend's own full generic erasure
// happens to make an `Object`-defaulted specialisation just as runtime-safe
// as a properly-typed one there. #5970's opacity-vs-erasure-unsafe-shape
// check now refuses that fallback and raises `M0004` for the very call sites
// this JVM-only inference gap starves of evidence — the compile-time
// counterpart of the crash the check exists to prevent, and a real
// same-source parity break with `Msil.Bridge`'s call sites, which have fed
// `collectStdlibUnionCtorDecls` since #5604. Fixing the collection gap makes
// `env` carry the match-bound type correctly on both targets, exactly as
// `Msil.Bridge` already does, so inference succeeds before the M0004 guard
// is ever consulted — `match_bound_pattern_type_self_test.l`'s `--target
// jvm` run is the regression coverage.
func collectStdlibGenericFuncsJvm(files: in List[SourceFile]): List[FunctionDecl] {
  val genFuncs: List[FunctionDecl] = newList()
  var fi = 0
  while fi < files.count {
    val f = files[fi]
    val pkgName = dottedPath(f.packageDecl.path)
    pipeAddGenericFuncs(f.items, pkgName, pipeOriginImportsOf(f.imports), false, true, genFuncs)
    fi = fi + 1
  }
  genFuncs
}

func collectRestoredGenericFuncsJvm(artifacts: in List[LoadedArtifact]): List[FunctionDecl] {
  val genFuncs: List[FunctionDecl] = newList()
  var ai = 0
  while ai < artifacts.count {
    pipeAddGenericFuncs(
      pipeRestoredItemsWithImports(artifacts[ai].source, artifacts[ai].imports),
      dottedPath(artifacts[ai].source.packageDecl.path),
      pipeOriginImportsFrom(artifacts[ai].wholeImports, artifacts[ai].selectedImports),
      true,
      false,
      genFuncs
    )
    ai = ai + 1
  }
  genFuncs
}

// Inference-only union-case ctor decls (`Lyric.Mono.unionCtorInferenceDecls`) for
// every union declared in `files` — mirrors `Msil.Bridge.collectStdlibUnionCtorDecls`
// (#5970 CI follow-up; see `collectStdlibGenericFuncsJvm`'s doc comment above for the
// full rationale). Split out from `collectStdlibGenericFuncsJvm` (#7123) so both call
// sites can append it in the SAME relative position `Msil.Bridge` uses — AFTER the real
// non-generic stdlib funcs, not folded into the generic-funcs list ahead of them: the
// two bridges previously built this shared, first-wins-on-name-collision list in
// different orders at this nested level (real-generic, union-ctor-synth, mapGet-stub,
// real-non-generic on JVM vs. real-generic, real-non-generic, union-ctor-synth,
// mapGet-stub on MSIL), a latent cross-target divergence for any future stdlib
// non-generic function sharing a bare name with a union case constructor.
func collectStdlibUnionCtorDeclsJvm(files: in List[SourceFile]): List[FunctionDecl] {
  val ctorDecls: List[FunctionDecl] = newList()
  var uci = 0
  while uci < files.count {
    val uf = files[uci]
    val synths = unionCtorInferenceDecls(uf.items)
    var si = 0
    while si < synths.count {
      ctorDecls.add(synths[si])
      si = si + 1
    }
    uci = uci + 1
  }
  ctorDecls
}

// `mapGet`'s inference-only stub (`Lyric.Pipeline.pipeAddInferenceOnlyIntrinsicFuncs`) for
// every file in `files`. Split out from `collectStdlibGenericFuncsJvm` (#7123) so callers
// can append it LAST, after `collectStdlibUnionCtorDeclsJvm`, matching
// `Msil.Bridge.collectStdlibGenericFuncs`'s ordering exactly. This JVM path has no separate
// in-bundle collector of `Std.Collections`'s real `mapGet` to lose the first-wins merge to
// (unlike the MSIL bridge's stdlib self-build, #6377), so ordering here is purely for
// cross-target consistency.
func collectStdlibInferenceOnlyGenericFuncsJvm(files: in List[SourceFile]): List[FunctionDecl] {
  val stubFuncs: List[FunctionDecl] = newList()
  var sfi = 0
  while sfi < files.count {
    val sf = files[sfi]
    pipeAddInferenceOnlyIntrinsicFuncs(sf.items, dottedPath(sf.packageDecl.path), stubFuncs)
    sfi = sfi + 1
  }
  stubFuncs
}

// Counterpart of `collectStdlibGenericFuncsJvm` for non-generic stdlib
// `pub func`s (parity with `Msil.Bridge.collectStdlibNonGenericFuncs`,
// #5196/#5970 follow-up). These feed the monomorphizer's inference tables
// only (never the specialisation worklist — `Lyric.Pipeline.
// pipeAddNonGenericFuncs`'s filter excludes generics), so a generic call
// whose type argument only flows through a stdlib function's return (e.g.
// `unwrapOr(parseOptInt(s), -1)`, `isSome(parseOptInt(s))`) can resolve
// `parseOptInt`'s declared `Option[Int]` return and specialise, instead of
// leaving the argument opaque. This JVM bridge fed the MSIL-only half of
// this pair (`collectStdlibGenericFuncsJvm`) but never called
// `pipeAddNonGenericFuncs` at all, so every such call previously fell
// through to `state.funcDecls` finding nothing for `parseOptInt` — silently
// safe before #6902 (mono's own Object-defaulted fallback, harmless because
// JVM backend generics are fully erased anyway), but a hard `M0004` compile
// error after #6902 correctly refused to guess against a `Result`/`Option`
// (non-covariant) parameter shape with zero evidence. Same failure mode as
// #5970's stdlib union-ctor-synth gap just above, exposed by the same
// `Lyric.Mono` safety check; `Std.Parse`/`Std.Uuid`'s JVM test suites are
// the regression coverage (`lyric build --target jvm` on
// `lyric-stdlib/tests/{parse,uuid}_tests.l`).
// `file`'s dotted package name ("" without a package declaration).
func pkgPathName(file: in SourceFile): String {
  val segs = file.packageDecl.path.segments
  var acc = ""
  var k = 0
  while k < segs.count {
    if k > 0 {
      acc = acc + "."
    }
    acc = acc + segs[k]
    k = k + 1
  }
  acc
}

func collectStdlibNonGenericFuncsJvm(files: in List[SourceFile]): List[FunctionDecl] {
  val nonGenFuncs: List[FunctionDecl] = newList()
  var fi = 0
  while fi < files.count {
    val f = files[fi]
    pipeAddNonGenericFuncs(f.items, pkgPathName(f), nonGenFuncs)
    fi = fi + 1
  }
  nonGenFuncs
}

// Extern-type maps of every parsed package, keyed by dotted package name
// (parallel lists — a record-valued map trips the stage-0 bootstrap
// emitter).  `externSeedForFile` unions the maps of the packages `file`
// imports so signatures written against imported extern types (e.g.
// `Std.Time.now(): Instant` with `Instant` declared in `Std.TimeHost`)
// resolve to the real JVM class instead of `<pkg>/<Alias>`.
// `seed` plus the type checker's field-access receiver classes for the file
// being generated, as `~recv~<span key>` -> JVM class (`Ui/Host/SessionEntry`).
// `Jvm.Codegen.narrowErasedReceiverJvm` reads them; the `~` prefix keeps them
// out of every type-name lookup (#7378).  Also the parameter count of the
// method each call leaving out a defaulted argument resolved to, as
// `~arity~<methodCallSiteKey>` -> count (`Jvm.Codegen.methodCallArityJvm`,
// #7828), and the function each call resolved to as `~callee~<site key>` ->
// rendered DefPath (`Jvm.Codegen.siteFuncSigJvm`, D336).
func withRecvClasses(
  seed: in Map[String, String],
  recvClasses: in Map[String, String],
  arities: in Map[String, Int],
  callees: in Map[String, String] = newMap(),
): Map[String, String] {
  if recvClasses.count == 0 and arities.count == 0 and callees.count == 0 {
    return seed
  }
  val merged: Map[String, String] = newMap()
  for k in mapKeys(seed) {
    match mapGet(seed, k) {
      case Some(v) -> merged.add(k, v)
      case None -> ()
    }
  }
  for rk in mapKeys(recvClasses) {
    match mapGet(recvClasses, rk) {
      case Some(dotted) -> merged.add("~recv~" + rk, dotted.replace(".", "/"))
      case None -> ()
    }
  }
  for ak in mapKeys(arities) {
    match mapGet(arities, ak) {
      case Some(n) -> merged.add("~arity~" + ak, toString(n))
      case None -> ()
    }
  }
  for ck in mapKeys(callees) {
    match mapGet(callees, ck) {
      case Some(dp) -> merged.add("~callee~" + ck, dp)
      case None -> ()
    }
  }
  merged
}

// The TRANSITIVE closure of package names `file` can reach through imports —
// its own imports, then each of THOSE packages' own imports, and so on —
// not just its direct ones (#7357). A file that writes `import Std.Time`
// but never `import Std.TimeHost` (the package that actually declares
// `extern type Instant`) still sees `Instant` through `Std.Time`'s own
// re-export; `Std.TimeHost` must count as "wanted" too, or the bare-key
// lookup below never finds it. Each newly-discovered package is visited
// exactly once (via `wanted` itself doubling as the visited-set), so an
// import cycle between packages can never loop this.
func transitiveWantedPkgs(file: in SourceFile, pkgImportNames: in Map[String, List[String]]): Map[String, Bool] {
  val wanted: Map[String, Bool] = newMap()
  val queue: List[String] = newList()
  var ii = 0
  while ii < file.imports.count {
    val dn = dottedPath(file.imports[ii].path)
    if not wanted.containsKey(dn) {
      wanted.add(dn, true)
      queue.add(dn)
    }
    ii = ii + 1
  }
  // A restored dependency's source keeps no imports; its contract's
  // are recorded under its own name.  Without them its signatures resolved a
  // bare imported type (`JsonValue` from `Std.JsonValue`, in a codec the
  // plugin expander generated) to the package itself, a class the producer's
  // JAR does not have (`NoSuchMethodError`, #8667).  For a project file the
  // list is its own imports again.
  match mapGet(pkgImportNames, dottedPath(file.packageDecl.path)) {
    case Some(own) -> {
      for dn in own {
        if not wanted.containsKey(dn) {
          wanted.add(dn, true)
          queue.add(dn)
        }
      }
    }
    case None -> ()
  }
  var qi = 0
  while qi < queue.count {
    match mapGet(pkgImportNames, queue[qi]) {
      case Some(theirImports) -> {
        var k = 0
        while k < theirImports.count {
          if not wanted.containsKey(theirImports[k]) {
            wanted.add(theirImports[k], true)
            queue.add(theirImports[k])
          }
          k = k + 1
        }
      }
      case None -> ()
    }
    qi = qi + 1
  }
  wanted
}

// `file` with an import declaration for each dotted package name in `names`
// that it does not already import.
func withRestoredImports(file: in SourceFile, names: in List[String]): SourceFile {
  val imports: List[ImportDecl] = newList()
  val seen: Map[String, Bool] = newMap()
  for imp in file.imports {
    imports.add(imp)
    seen.add(dottedPath(imp.path), true)
  }
  for n in names {
    if seen.containsKey(n) {
      continue
    }
    seen.add(n, true)
    val segs: List[String] = newList()
    for seg in Str.split(n, ".") {
      segs.add(seg)
    }
    imports.add(
      ImportDecl(
        path = ModulePath(segments = segs, span = file.span),
        selector = None,
        asAlias = None,
        isPubUse = false,
        isExtern = false,
        span = file.span
      )
    )
  }
  SourceFile(
    moduleDoc = file.moduleDoc,
    files = file.files,
    fileAnnotations = file.fileAnnotations,
    packageDecl = file.packageDecl,
    imports = imports,
    items = file.items,
    span = file.span
  )
}

// The origin-scope markers `collectOriginScopeMarkers` records from a source
// file's imports, from a restored package's recorded import lists instead:
// `~import~<Pkg>` for each import, `~wimport~<Pkg>` for each whole one, and
// `~selimport~<name>` -> `<Pkg>::<name>` for each selectively imported name.
func addRestoredImportMarkersJvm(
  into: in Map[String, String],
  imports: in List[String],
  whole: in List[String],
  selected: in List[String],
): Unit {
  for dn in imports {
    if not into.containsKey("~import~" + dn) {
      into.add("~import~" + dn, dn)
    }
  }
  for dn in whole {
    if not into.containsKey("~wimport~" + dn) {
      into.add("~wimport~" + dn, dn)
    }
  }
  for entry in selected {
    val sep = Str.indexOfRaw(entry, "::")
    if sep > 0 {
      val local = entry.substring(sep + 2)
      if not into.containsKey("~selimport~" + local) {
        into.add("~selimport~" + local, entry)
      }
    }
  }
}

func externSeedForFile(
  file: in SourceFile,
  extPkgNames: in List[String],
  extPkgMaps: in List[Map[String, String]],
  pkgImportNames: in Map[String, List[String]],
): Map[String, String] {
  val seed: Map[String, String] = newMap()
  // Build the file's TRANSITIVE import closure once, then make a single
  // pass over the package list — O(imports + packages) instead of the
  // previous O(imports × packages) nested scan (#4667).
  val wanted = transitiveWantedPkgs(file, pkgImportNames)
  var pi = 0
  while pi < extPkgNames.count {
    val isWanted = wanted.containsKey(extPkgNames[pi])
    for k in mapKeys(extPkgMaps[pi]) {
      match mapGet(extPkgMaps[pi], k) {
        case Some(v) -> {
          // Bare short-name key: only from packages `file` DIRECTLY imports
          // (own-package/import shadowing stays scoped to what `file` can
          // plausibly mean by an unqualified name — `ownAwareExternTypes`
          // (06_items.l) layers the caller's own colliding local type over
          // this, #5976).
          if isWanted {
            if not seed.containsKey(k) {
              seed.add(k, v)
            }
          }
          // Package-qualified key (`<owningPkgDotted>.<shortName>`) is seeded
          // BUNDLE-WIDE, regardless of `isWanted`: a multi-segment `TRef`/
          // `EPath` — the flattened form `Lyric.AliasRewriter` produces for
          // `import X as Y` + `Y.Type`, or the shape `eagerlyResolveGenericArg`
          // leaves untouched for a `retGenericArgs` entry whose head already
          // spells out its owning package — names its owning package
          // explicitly and can never legitimately mean a local type, so
          // scoping it to `file`'s own direct imports serves no shadowing
          // purpose and only creates blind spots. Without this, an extern
          // type reachable ONLY via an intermediate package's re-exported
          // function signature (`Std.RegexSafe.tryCompile(): Result[
          // Std.RegexHost.Regex, RegexError]`, consumed by a file that
          // imports `Std.RegexSafe` but never `Std.RegexHost` directly)
          // resolves through neither the bare key (not wanted) nor the
          // qualified key (also gated on wanted) at the match-bind site
          // (`resolveConcreteTypeExpr`/`typeExprToJvmExtern`), falling back
          // to "user type in my own package" — `NoClassDefFoundError` at
          // class-load (regex_safe_tests.l JVM, #5976 follow-up). Mirrors
          // `ctx.ctors`'s existing bundle-wide qualified-key registry for
          // plain declared types; extern types had no equivalent fallback.
          val qualKey = extPkgNames[pi] + "." + k
          if not seed.containsKey(qualKey) {
            seed.add(qualKey, v)
          }
        }
        case None -> ()
      }
    }
    pi = pi + 1
  }
  seed
}

// A cache key for `externSeedForFileCached`: `externSeedForFile`'s result
// depends only on `file.imports` (given a fixed `extPkgNames`/`extPkgMaps`/
// `pkgImportNames` triple — `transitiveWantedPkgs` walks nothing else), so
// the file's own import-dotted-path list, in declaration order, is a sound
// cache key: two files with the identical import list always produce the
// identical seed, and a file whose import list changed (e.g. the weave's
// `addStdTimeImport`, #1298) gets its own key and a fresh computation.
func importsCacheKey(imports: in List[ImportDecl]): String {
  var key = ""
  var i = 0
  while i < imports.count {
    key = key + dottedPath(imports[i].path) + "|"
    i = i + 1
  }
  key
}

// #7503: memoised wrapper over `externSeedForFile`. Its per-file BFS
// (`transitiveWantedPkgs`) was being repeated up to six times per file by
// `compileProjectToJarBundledWithRestored`'s per-package collectors
// (`collectDeriveFreeSigs`, `collectAspectWovenSigs`, `collectBModeWovenSigs`,
// `collectMonoSpecializedSigs`, `collectFileCasesExtern`, `withRecvClasses`'s
// own seed argument) plus the #7644 derive pre-pass loop — all for the
// SAME file. Callers pass one `cache` map that lives for the whole bundled
// build; see `importsCacheKey`'s doc comment for why keying on import
// content (not package name or file identity) is safe across the
// pre-middle-end and post-middle-end calls both make.
func externSeedForFileCached(
  file: in SourceFile,
  extPkgNames: in List[String],
  extPkgMaps: in List[Map[String, String]],
  pkgImportNames: in Map[String, List[String]],
  cache: in Map[String, Map[String, String]],
): Map[String, String] {
  // The seed also depends on the imports recorded for the file's package
  // (`transitiveWantedPkgs`): every restored dependency's source
  // has none of its own, so keying on `file.imports` alone gave them all the
  // seed of whichever was computed first (#8667).
  var key = importsCacheKey(file.imports) + "#"
  match mapGet(pkgImportNames, dottedPath(file.packageDecl.path)) {
    case Some(own) -> {
      for dn in own {
        key = key + dn + "|"
      }
    }
    case None -> ()
  }
  match mapGet(cache, key) {
    case Some(seed) -> seed
    case None -> {
      val seed = externSeedForFile(file, extPkgNames, extPkgMaps, pkgImportNames)
      cache.add(key, seed)
      seed
    }
  }
}

// Import-aware view of the cross-package registry for one file: bare-name
// keys are re-pointed at the packages the file actually imports (its own
// package winning last), instead of the global first-registration winner.
// Two bundled packages exporting the same short name (`Std.Process` and
// `Std.ProcessCapture` both export `runCapture`) otherwise mis-resolve every
// unqualified call in every file to whichever package registered first —
// the #2535 collision class.  Qualified (`owner/name`) and instance
// (`class#method`) keys are copied unchanged.
pub func importAwareRegistry(
  file: in SourceFile,
  registry: in Map[String, JvmFuncSig],
  externSeed: in Map[String, String],
): Map[String, JvmFuncSig] {
  // The bare names the file may use, in the checker's order (docs/01 §9.2,
  // D141), lowest priority first so a later pass wins: the packages its
  // whole imports reach transitively, then its whole imports and the names
  // its selective imports list, then its own package.  An aliased import
  // re-points nothing; its names are written qualified.
  val wholeDotted: List[String] = newList()
  val wholeOwners: List[String] = newList()
  val selectedOwners: List[String] = newList()
  val selectedNames: Map[String, Bool] = newMap()
  var ii = 0
  while ii < file.imports.count {
    val imp = file.imports[ii]
    if not imp.isExtern {
      val owner = pkgJvmOwner(imp.path)
      match imp.selector {
        case Some(sel) -> {
          val items: List[ImportItem] = match sel {
            case ISSingle(item) -> {
              val one: List[ImportItem] = newList()
              one.add(item)
              one
            }
            case ISGroup(group) -> group
          }
          for item in items {
            if not selectedOwners.contains(owner) {
              selectedOwners.add(owner)
            }
            val key = owner + "|" + item.name
            if not selectedNames.containsKey(key) {
              selectedNames.add(key, true)
            }
          }
        }
        case None -> match imp.asAlias {
          case Some(_) -> ()
          case None -> {
            wholeDotted.add(dottedPath(imp.path))
            wholeOwners.add(owner)
          }
        }
      }
    }
    ii = ii + 1
  }
  val overlay: Map[String, JvmFuncSig] = newMap()
  for k in mapKeys(registry) {
    match mapGet(registry, k) {
      case Some(sig) -> overlay.add(k, sig)
      case None -> ()
    }
  }
  val transitive = transitiveImportPathsJvm(externSeed, wholeDotted)
  if transitive.length > 0 {
    for tp in Str.split(transitive, ",") {
      if not wholeOwners.contains(tp) {
        overlayOwnerNamesJvm(overlay, registry, tp, selectedNames, false, false)
      }
    }
  }
  for sel in selectedOwners {
    if not wholeOwners.contains(sel) {
      overlayOwnerNamesJvm(overlay, registry, sel, selectedNames, true, false)
    }
  }
  for w in wholeOwners {
    overlayOwnerNamesJvm(overlay, registry, w, selectedNames, false, false)
  }
  // Own package last, so in-file definitions win over any import.
  overlayOwnerNamesJvm(overlay, registry, pkgJvmOwner(file.packageDecl.path), selectedNames, false, true)
  overlay
}

// Whether `owner`'s bare key `bare` names a package-private declaration,
// which no other package may call bare: `name@<arity>` when that overload is
// private, `name` or `enumcase:<Case>` when no declaration of the name is
// exported (markers written by `collectFileSigsSeeded`).
func isPackagePrivateKeyJvm(registry: in Map[String, JvmFuncSig], owner: in String, bare: in String): Bool {
  if Str.indexOfRaw(bare, "@") > 0 {
    return registry.containsKey(owner + "/~private~" + bare)
  }
  registry.containsKey(owner + "/~privname~" + bare) and not registry.containsKey(owner + "/~public~" + bare)
}

// Whether the bare registry key `bare` of `owner` names something a
// selective import of `owner` lists: a function (`name`, `name@<arity>`), a
// `val:`-style prefixed name, or a case (`enumcase:<Case>`) listed itself or
// through its enum (the declaring class `sig.owner` names it).
func selectedBareKeyJvm(
  owner: in String, bare: in String, sig: in JvmFuncSig, selectedNames: in Map[String, Bool]
): Bool {
  val colon = Str.indexOfRaw(bare, ":")
  val unprefixed = if colon >= 0 { bare.substring(colon + 1, bare.length - colon - 1) } else { bare }
  val at = Str.indexOfRaw(unprefixed, "@")
  val name = if at > 0 { unprefixed.substring(0, at) } else { unprefixed }
  if selectedNames.containsKey(owner + "|" + name) {
    return true
  }
  if Str.startsWith(bare, "enumty:") {
    val dot = Str.indexOfRaw(unprefixed, ".")
    return dot > 0 and selectedNames.containsKey(owner + "|" + unprefixed.substring(0, dot))
  }
  if Str.startsWith(bare, "enumcase:") {
    val slash = Str.lastIndexOfRaw(sig.owner, "/")
    val enumName = if slash >= 0 { sig.owner.substring(slash + 1, sig.owner.length - slash - 1) } else { sig.owner }
    return selectedNames.containsKey(owner + "|" + enumName)
  }
  false
}

// Re-point the bare keys of `owner`'s functions (`name`, `name@<arity>`) in
// `overlay` at `owner`'s declarations; with `onlySelected`, only the names
// `selectedNames` lists for it (`<owner>|<name>`).
func overlayOwnerNamesJvm(
  overlay: in Map[String, JvmFuncSig],
  registry: in Map[String, JvmFuncSig],
  owner: in String,
  selectedNames: in Map[String, Bool],
  onlySelected: in Bool,
  isOwnPackage: in Bool,
): Unit {
  val pfx = owner + "/"
  for k2 in mapKeys(registry) {
    if Str.startsWith(k2, pfx) {
      val bare = k2.substring(pfx.length, k2.length - pfx.length)
      if bare.length > 0 and not Str.startsWith(bare, "~") and not Str.contains(bare, "/") and not Str.contains(bare, "#") and (not Str.contains(bare, ".") or Str.startsWith(bare, "enumty:")) and (isOwnPackage or not isPackagePrivateKeyJvm(registry, owner, bare)) {
        match mapGet(registry, k2) {
          case Some(sig2) -> {
            if not onlySelected or selectedBareKeyJvm(owner, bare, sig2, selectedNames) {
              overlay.remove(bare)
              overlay.add(bare, sig2)
            }
          }
          case None -> ()
        }
      }
    }
  }
}

// True when `acc` already carries a `BuiltClass` named `name` — used to
// deduplicate the shared cross-package `Lyric$Lambda` interface (see below).
func builtClassNameExists(acc: in List[BuiltClass], name: in String): Bool {
  var i = 0
  while i < acc.count {
    if acc[i].binaryName == name {
      return true
    }
    i = i + 1
  }
  false
}

// Snapshot the keys currently in `m`, as a `Map[String, Bool]` set — pairs
// with `rollbackNewKeys` below to undo whatever a package's signature
// registration contributes to a bundle-wide registry (`registry` / `caseReg`
// / `ctorReg`) when its subsequent codegen panics and is J003-skipped
// (#6766).
func snapshotKeySet[V](m: in Map[String, V]): Map[String, Bool] {
  val keys: Map[String, Bool] = newMap()
  for k in mapKeys(m) {
    keys.add(k, true)
  }
  keys
}

// Remove every key from `m` that is absent from `before` (a `snapshotKeySet`
// taken earlier) — i.e. undo every addition made to `m` since the snapshot.
// Used to roll back the bundle-wide registry/caseReg/ctorReg entries a
// package's signature registration contributed when its codegen
// subsequently panics and the package is skipped as unreached (J003):
// without this, the entries survive and a LATER bundled package's
// `importAwareRegistry` lookup can still resolve a bare call into a class
// that was never written to the JAR, producing a runtime
// `NoClassDefFoundError`/`NoSuchMethodError` on an otherwise-successful
// build (#6766).  Every one of `collectAspectWovenSigs` /
// `collectBModeWovenSigs` / `collectMonoSpecializedSigs` /
// `collectFileCasesExtern` / `collectFileCtors` is first-wins (guarded by
// `into.containsKey`), so a key present in `before` was never overwritten by
// this package's registration and is safe to leave untouched.
func rollbackNewKeys[V](m: in Map[String, V], before: in Map[String, Bool]): Unit {
  for k in mapKeys(m) {
    if not before.containsKey(k) {
      m.remove(k)
    }
  }
}

// A package's function signatures and record fields enter the bundle-wide
// registries from its raw parsed file, before its middle end runs (see
// `resolveTypeAliases`).  The middle end rewrites declared defaults: a
// widening a parameter or field default needs becomes an explicit conversion
// there (`Lyric.Mono.desugarCheckedFile`, #7811).  A call or construction that
// omits the argument lowers the REGISTERED default, so point the package's own
// entries at the middle-ended defaults before its code is generated.  The
// registered lists are shared by every key a declaration is registered under,
// so updating them in place updates each key.  Methods' `<class>#<method>`
// signatures are refreshed the same way (`refreshMethodDefaultsJvm`, #7820).
func refreshOwnDefaultsJvm(
  file: in SourceFile,
  registry: in Map[String, JvmFuncSig],
  caseReg: in Map[String, List[JvmCaseField]],
): Unit {
  val owner = pkgJvmOwner(file.packageDecl.path)
  for it in file.items {
    match it.kind {
      case IFunc(decl) -> match mapGet(registry, owner + "::" + decl.name + "@" + toString(decl.params.count)) {
        case Some(sig) -> if sig.owner == owner and sameParamNamesJvm(sig.paramNames, decl.params) and sig.paramDefaults.count == decl.params.count {
          var pi = 0
          while pi < decl.params.count {
            sig.paramDefaults[pi] = decl.params[pi].dflt
            pi = pi + 1
          }
        }
        case None -> ()
      }
      case IRecord(decl) -> refreshRecordFieldDefaultsJvm(caseReg, owner + "/" + decl.name, decl.members)
      case IExposedRec(decl) -> refreshRecordFieldDefaultsJvm(caseReg, owner + "/" + decl.name, decl.members)
      case IOpaque(decl) -> {
        val names: List[String] = newList()
        val defaults: List[Option[Expr]] = newList()
        for m in decl.members {
          match m {
            case OMField(fd) -> {
              names.add(fd.name)
              defaults.add(fd.dflt)
            }
            case OMInvariant(_) -> ()
          }
        }
        refreshCaseFieldDefaultsJvm(caseReg, owner + "/" + decl.name, names, defaults)
      }
      case IProtected(decl) -> {
        val names: List[String] = newList()
        val defaults: List[Option[Expr]] = newList()
        for m in decl.members {
          match m {
            case PMField(pf) -> match pf {
              case PFVar(nm, _, init, _, _, _) -> {
                names.add(nm)
                defaults.add(init)
              }
              case PFLet(nm, _, init, _, _, _) -> {
                names.add(nm)
                defaults.add(init)
              }
              case PFImmutable(fd) -> {
                names.add(fd.name)
                defaults.add(fd.dflt)
              }
            }
            case _ -> ()
          }
        }
        refreshCaseFieldDefaultsJvm(caseReg, owner + "/" + decl.name, names, defaults)
      }
      case _ -> ()
    }
  }
  refreshMethodDefaultsJvm(file, registry)
}

func sameParamNamesJvm(names: in List[String], params: in List[Param]): Bool {
  if names.count != params.count {
    return false
  }
  var i = 0
  while i < params.count {
    if names[i] != params[i].name {
      return false
    }
    i = i + 1
  }
  true
}

func refreshRecordFieldDefaultsJvm(
  caseReg: in Map[String, List[JvmCaseField]],
  cls: in String,
  members: in List[RecordMember],
): Unit {
  val names: List[String] = newList()
  val defaults: List[Option[Expr]] = newList()
  for m in members {
    match m {
      case RMField(fd) -> {
        names.add(fd.name)
        defaults.add(fd.dflt)
      }
      case _ -> ()
    }
  }
  refreshCaseFieldDefaultsJvm(caseReg, cls, names, defaults)
}

func refreshCaseFieldDefaultsJvm(
  caseReg: in Map[String, List[JvmCaseField]],
  cls: in String,
  names: in List[String],
  defaults: in List[Option[Expr]],
): Unit {
  match mapGet(caseReg, cls) {
    case Some(flds) -> {
      var i = 0
      while i < flds.count {
        val f = flds[i]
        var j = 0
        while j < names.count {
          if names[j] == f.name {
            flds[i] = JvmCaseField(
              name = f.name,
              ty = f.ty,
              paramIdx = f.paramIdx,
              argParamIdx = f.argParamIdx,
              declTy = f.declTy,
              dflt = defaults[j],
              genericArgs = f.genericArgs
            )
          }
          j = j + 1
        }
        i = i + 1
      }
    }
    case None -> ()
  }
}

/// The first package of `built` with the functions, symbols and names of the instances package (the last, when `Tir.Mono`
/// ran) added to it.
func mergeInstances(built: in List[TirBuild.PackageBuild]): TirBuild.PackageBuild {
  val first = built[0]
  if built.count < 2 or built[built.count - 1].pkg.name != instancesPackageName() {
    return first
  }
  val inst = built[built.count - 1]
  val syms: List[TSymEntry] = newList()
  for en in first.pkg.symbols {
    syms.add(en)
  }
  for en in inst.pkg.symbols {
    syms.add(en)
  }
  val fns: List[TFnDecl] = newList()
  for f in first.pkg.funcs {
    fns.add(f)
  }
  for f in inst.pkg.funcs {
    fns.add(f)
  }
  val impls: List[TImplDecl] = newList()
  for im in first.pkg.impls {
    impls.add(im)
  }
  for im in inst.pkg.impls {
    impls.add(im)
  }
  val names: Map[Int, String] = newMap()
  for k in mapKeys(first.names) {
    match mapGet(first.names, k) {
      case Some(v) -> names.add(k, v)
      case None -> ()
    }
  }
  for k in mapKeys(inst.names) {
    match mapGet(inst.names, k) {
      case Some(v) -> if not names.containsKey(k) { names.add(k, v) }
      case None -> ()
    }
  }
  val cases: Map[Int, List[SymbolId]] = newMap()
  for k in mapKeys(first.cases) {
    match mapGet(first.cases, k) {
      case Some(v) -> cases.add(k, v)
      case None -> ()
    }
  }
  for k in mapKeys(inst.cases) {
    match mapGet(inst.cases, k) {
      case Some(v) -> if not cases.containsKey(k) { cases.add(k, v) }
      case None -> ()
    }
  }
  first.copy(
    pkg = TPackage(
      name = first.pkg.name,
      symbols = syms,
      funcs = fns,
      impls = impls,
      vals = first.pkg.vals,
      wires = first.pkg.wires
    ),
    names = names,
    cases = cases
  )
}

// Codegen one (already middle-ended) file against `registry` and append its
// class files to `out`.  Uses an isolated constant pool per package.
//
// `fileName`, when non-empty, is the on-disk path of the source this package
// was compiled from; every resulting `ClassFile` gets a real JVMS §4.7.10
// `SourceFile` attribute naming it (docs/63 §9.7 slice 2). Empty means
// "unknown" (synthetic source, or a genuinely multi-file package pre-#6282) —
// no attribute is emitted rather than guessing, since JVMS permits at most
// one `SourceFile` per class and a wrong name is worse than none.
//
// #6608: JVMS §4.7.10 specifies the SourceFile string must name a bare file
// (e.g. "hello.l"), never a directory or path — `fileName` here is the
// resolved (often absolute) on-disk path, so the attribute is built from
// `Path.basename(fileName)`, not `fileName` verbatim.  Emitting the full
// path leaked the build machine's filesystem layout into shipped JARs,
// broke reproducible builds, and broke IDE stack-trace navigation (which
// resolves SourceFile against configured source roots, never an absolute
// path).
/// What a bundled package's middle end leaves for its code generation (D990).
record BundledMid {
  index: Int
  file: SourceFile
  recvClasses: Map[String, String]
  callArities: Map[String, Int]
  callees: Map[String, String]
  census: TirLower.TirCensus
  tirName: String
  reachable: Bool
}

/// The TIR every package of the bundle is lowered from (docs/70 phase 4b, D930, D990), by package name: the built TIR of
/// all packages passed once through the passes of docs/70 section 7.2 that do not depend on the target, in the order native
/// runs them (`?` becomes a match, the `ULong` conversions become blocks over a reinterpret, loop invariants become
/// asserts, contract clauses become asserts), one monomorphisation under the JVM's policy (generic functions instantiated,
/// generic types kept as declared, D947) and the JVM's erasure pass (section 7.3, D931).  The instances package the
/// monomorphisation adds is merged into every package's unit, so an instance is lowered in the package that calls it.
/// `checkedArith` has an entry for exactly the project's packages (the bundled standard library wraps).
func jvmBundleTirUnits(
  interner: in DefPathInterner,
  builds: in List[TirBuild.PackageBuild],
  censuses: in Map[String, TirLower.TirCensus],
  checkedArith: in Map[String, Bool],
  ownContracts: in Bool,
  rangeSubjects: in Map[String, Map[String, String]] = newMap(),
  externAliases: in Map[String, String] = newMap(),
  releaseElided: in Map[String, Bool] = newMap(),
  depDefaults: in TirBuild.DepDefaults = pipeNewDepDefaults(),
  monoDiagsOut: in List[Diagnostic] = newList(),
  // The generics of restored packages that were not specialised (D1548), for `I0008` if the lowering then refuses a call.
  heldBackOut: in List[HeldBack] = newList(),
): Map[String, TirLower.TirUnitInput] {
  val res: Map[String, TirLower.TirUnitInput] = newMap()
  if builds.count == 0 {
    return res
  }
  val shown = pipeShowHelpersTir(interner, builds)
  val propagated = pipePropagateTir(interner, shown.builds).pkgs
  val looped = pipeLoopsTir(pipeUnsignedTir(propagated))
  val ownPkgs: List[TirBuild.PackageBuild] = newList()
  val stdPkgs: List[TirBuild.PackageBuild] = newList()
  for pb in looped {
    if checkedArith.containsKey(pb.pkg.name) {
      ownPkgs.add(pb)
    } else {
      stdPkgs.add(pb)
    }
  }
  // The bundled standard library's `requires:` and `ensures:` always run (#7748); the project's follow the manifest.
  val ownDone = pipeContractsTir(interner, ownPkgs, ownContracts, stdPkgs, releaseElided)
  val stdDone = pipeContractsTir(interner, stdPkgs, true, ownPkgs)
  if ownDone.count != ownPkgs.count or stdDone.count != stdPkgs.count {
    panic("Jvm.Bridge: the contract pass changed the number of packages of the bundle")
  }
  val elaborated: List[TirBuild.PackageBuild] = newList()
  var oi = 0
  var si = 0
  for pb in looped {
    if checkedArith.containsKey(pb.pkg.name) {
      elaborated.add(ownDone[oi])
      oi = oi + 1
    } else {
      elaborated.add(stdDone[si])
      si = si + 1
    }
  }
  // A `try` empties the evaluation stack at its handler, so the hoisting pass (docs/70 section 7.2) binds a `try`
  // expression that has operands ahead of it to a local first (D1122); the JVM awaits in place, so an `await` stays.
  // A generic of a restored package no package of the bundle declares is specialised from the body its interface carries (docs/70
  // section 9.4, D1232); every private function is `public static` in its package's class (D1222).
  // No restored interface was registered for this build: an earlier in-process build's snapshot is not this build's.
  if depDefaults.ifaces.count == 0 {
    resetRestoredInterfaces()
  }
  val mono = if depDefaults.ifaces.count == 0 {
    pipeMonoTirLayout(interner, elaborated, shown.fns, None, restoredSensitiveKeys(restoredInterfaceSnapshot()))
  } else {
    pipeMonoTirLayout(
      interner,
      elaborated,
      shown.fns,
      Some(value = pipeCarriedProvider(depDefaults, interner, heldBackOut, ownContracts, false, releaseElided)),
      restoredSensitiveKeys(restoredInterfaceSnapshot())
    )
  }
  for d in pipeMonoDiagnostics(mono) {
    monoDiagsOut.add(d)
  }
  if monoDiagsOut.count > 0 {
    return res
  }
  val erased = pipeHoistTriesTir(pipeEraseTir(mono.pkgs))
  if erased.count == 0 {
    return res
  }
  val hasInstances = erased[erased.count - 1].pkg.name == instancesPackageName()
  val own = if hasInstances { erased.count - 1 } else { erased.count }
  val typeInsts = if hasInstances { typeInstancesOf(interner, mono, erased, own) } else { newList() }
  recordInstanceLinkage(interner, mono, erased, hasInstances, typeInsts)
  val instanceKeys: List[String] = newList()
  for ti in typeInsts {
    instanceKeys.add(ti.key)
  }
  val noSpan = pointSpan(initialPosition())
  for gap in restoredInstanceGaps("jvm", instanceKeys, restoredInterfaceSnapshot()) {
    val gapSpan = match mapGet(mono.typeSpans, gap) { case Some(sp) -> sp; case None -> noSpan }
    monoDiagsOut.add(
      errorDiagnostic(
        "T0243",
        "the layout-sensitive generic type instance " + gap +
          " is not one its package recorded: a restored type whose layout its arguments change must be instantiated by the package that declares it, so build that package with a use of this instance",
        gapSpan
      )
    )
  }
  if monoDiagsOut.count > 0 {
    return res
  }
  var i = 0
  while i < own {
    val pair: List[TirBuild.PackageBuild] = newList()
    pair.add(erased[i])
    if hasInstances {
      pair.add(erased[erased.count - 1])
    }
    val unit = mergeInstances(pair)
    val unitNames: Map[Int, String] = newMap()
    for id in mapKeys(unit.names) {
      match mapGet(unit.names, id) {
        case Some(k) -> unitNames.add(id, TirLower.aliasExternArgs(k, externAliases))
        case None -> ()
      }
    }
    val census = match mapGet(censuses, erased[i].pkg.name) { case Some(c) -> c; case None -> TirLower.newTirCensus() }
    res.add(
      erased[i].pkg.name,
      TirLower.TirUnitInput(
        pkg = unit.pkg,
        names = unitNames,
        census = census,
        cases = unit.cases,
        contractsElaborated = true,
        checkedArith = match mapGet(checkedArith, erased[i].pkg.name) { case Some(b) -> b; case None -> false },
        keyOf = { id: Int -> defPathKeyOf(interner, SymbolId(id = id)) },
        rangeSubjects = match mapGet(rangeSubjects, erased[i].pkg.name) { case Some(m) -> m; case None -> newMap() },
        typeInsts = typeInsts,
        layoutPolicy = true
      )
    )
    i = i + 1
  }
  res
}

/// The package part of an instance key (`Lib::Box[UInt]`).
func packageOfInstanceKey(key: in String): String {
  match Str.indexOf(key, "::") {
    case Some(sep) -> Str.substring(key, 0, sep)
    case None -> ""
  }
}

/// Whether the build can use the recorded class of the instance `key` of the type `sym`: no `impl` block of this build targets it for an
/// interface of another package, whose method the recorded class would not have (the .NET backend's `bindsRecordedInstanceMsil`).
func bindsRecordedInstanceJvm(
  interner: in DefPathInterner,
  erased: in List[TirBuild.PackageBuild],
  sym: in SymbolId,
  key: in String,
): Bool {
  val origin = packageOfInstanceKey(key)
  for b in erased {
    for im in b.pkg.impls {
      val targets = match im.target { case TNamed(ts, _) -> ts.id == sym.id; case _ -> false }
      if targets {
        val ik = match defPathKeyOf(interner, im.iface) { case Some(k) -> k; case None -> "" }
        if not Str.startsWith(ik, origin + "::") {
          return false
        }
      }
    }
  }
  true
}

/// The record types `Tir.Mono` made at a layout-divergent argument (D1525, D1540), each with the unit that holds its class: the package that
/// declares the generic, or, for a generic no unit of the build declares (a restored dependency's), the build's last package.  A union
/// instance carries its case symbols (D1547).
func typeInstancesOf(
  interner: in DefPathInterner,
  mono: in TirMono.MonoResult,
  erased: in List[TirBuild.PackageBuild],
  own: in Int,
): List[TirLower.TirTypeInstIn] {
  val res: List[TirLower.TirTypeInstIn] = newList()
  if own == 0 {
    return res
  }
  val isInstance: Map[Int, Bool] = newMap()
  for info in mono.instances {
    isInstance.add(info.inst.id, true)
  }
  val unitNames: Map[String, Bool] = newMap()
  // The package each unit's DefPath keys name: the build's label of a package built from a file is not its name.
  val realNames: Map[String, String] = newMap()
  var ui = 0
  while ui < own {
    unitNames.add(erased[ui].pkg.name, true)
    for k in mapKeys(erased[ui].names) {
      if not realNames.containsKey(erased[ui].pkg.name) {
        match mapGet(erased[ui].names, k) {
          case Some(key) -> match Str.indexOf(key, "::") {
            case Some(sep) -> realNames.add(erased[ui].pkg.name, Str.substring(key, 0, sep))
            case None -> ()
          }
          case None -> ()
        }
      }
    }
    ui = ui + 1
  }
  val last = erased[erased.count - 1]
  val placed = TirMono.instancesByPackage(mono.copy(pkgs = erased))
  val homeOf: Map[Int, String] = newMap()
  for home in mapKeys(placed) {
    match mapGet(placed, home) {
      case Some(pl) -> {
        for en in pl.symbols {
          homeOf.add(en.sym.id, if unitNames.containsKey(home) { home } else { erased[own - 1].pkg.name })
        }
      }
      case None -> ()
    }
  }
  val recorded = restoredInstanceRows("jvm", restoredInterfaceSnapshot())
  for en in last.pkg.symbols {
    val caseSyms: List[SymbolId] = match mapGet(last.cases, en.sym.id) { case Some(cs) -> cs; case None -> newList() }
    if isInstance.containsKey(en.sym.id) and (en.isRecord or caseSyms.count > 0) {
      match en.kind {
        case TSkType -> match defPathKeyOf(interner, en.sym) {
          case Some(k) -> if recorded.containsKey(k) and bindsRecordedInstanceJvm(interner, erased, en.sym, k) {
            // The restored package's compiled JAR holds this instance's class and its members (D1544 item 5): the build names them and
            // emits neither.  An empty home is no unit of this build.
            res.add(TirLower.TirTypeInstIn(tsym = en, key = k, home = "", homePkg = packageOfInstanceKey(k), cases = caseSyms))
          } else {
            match mapGet(homeOf, en.sym.id) {
              case Some(h) -> match mapGet(realNames, h) {
                case Some(real) -> res.add(
                  TirLower.TirTypeInstIn(
                    tsym = en,
                    key = k,
                    home = h,
                    homePkg = real,
                    cases = caseSyms
                  )
                )
                case None -> ()
              }
              case None -> ()
            }
          }
          case None -> ()
        }
        case _ -> ()
      }
    }
  }
  res
}

/// Hands the layout instances of the build and its layout-sensitive types to the linkage writer (D1553): each instance with its class, its
/// case classes (a union) and the static method each `impl` member of it is emitted as, and the keys of the generic types found sensitive.
func recordInstanceLinkage(
  interner: in DefPathInterner,
  mono: in TirMono.MonoResult,
  erased: in List[TirBuild.PackageBuild],
  hasInstances: in Bool,
  typeInsts: in List[TirLower.TirTypeInstIn],
): Unit {
  val instances: List[InstanceLinkIn] = newList()
  val byType: Map[Int, List[InstanceMember]] = newMap()
  if hasInstances {
    for im in erased[erased.count - 1].pkg.impls {
      match im.target {
        case TNamed(ts, targs) -> if targs.count == 0 {
          for m in im.members {
            match defPathKeyOf(interner, m) {
              case Some(mk) -> {
                val ms = match mapGet(byType, ts.id) {
                  case Some(l) -> l
                  case None -> {
                    val l: List[InstanceMember] = newList()
                    byType.add(ts.id, l)
                    l
                  }
                }
                ms.add(InstanceMember(key = mk, method = TirLower.typeInstMemberName(mk)))
              }
              case None -> ()
            }
          }
        }
        case _ -> ()
      }
    }
  }
  for ti in typeInsts {
    val cls = TirLower.typeInstClassName(packageClassOwner(ti.homePkg), ti.key, ti.homePkg)
    val caseClasses: List[String] = newList()
    for cs in ti.cases {
      match TirLower.instCaseNameOf(defPathKeyOf(interner, cs)) {
        case Some(cn) -> caseClasses.add(cls + "$" + cn)
        case None -> ()
      }
    }
    instances.add(
      InstanceLinkIn(
        key = ti.key,
        homePkg = ti.homePkg,
        cls = cls,
        isUnion = ti.cases.count > 0,
        caseClasses = caseClasses,
        members = match mapGet(byType, ti.tsym.sym.id) { case Some(l) -> l; case None -> newList() }
      )
    )
  }
  val sensitive: List[String] = newList()
  for s in mono.layoutTypes {
    match defPathKeyOf(interner, s) {
      case Some(k) -> sensitive.add(k)
      case None -> ()
    }
  }
  setInstanceLinkage(instances, sensitive)
}

/// The unit of the package `name` as the one-element list `codegenPackageInto` takes, empty when the package has none.
func tirUnitOf(units: in Map[String, TirLower.TirUnitInput], name: in String): List[TirLower.TirUnitInput] {
  val res: List[TirLower.TirUnitInput] = newList()
  match mapGet(units, name) {
    case Some(u) -> res.add(u)
    case None -> ()
  }
  res
}

func codegenPackageInto(
  file: in SourceFile,
  registry: in Map[String, JvmFuncSig],
  caseReg: in Map[String, List[JvmCaseField]],
  ctorReg: in Map[String, String],
  autoFfi: in AutoFfiCtx,
  acc: in List[BuiltClass],
  externSeed: in Map[String, String],
  fileName: in String,
  // #6596: see `Jvm.Codegen.lowerRecord`'s matching parameter doc comment.
  unsafeFieldLockNames: in Map[String, Bool],
  tir: in List[TirLower.TirUnitInput] = newList(),
): Unit {
  // `file` here already has its `alias X = ...` references resolved — see
  // `runMiddleEnd`'s #6404 comment; every caller of `codegenPackageInto`
  // passes `runMiddleEnd`'s result straight through.
  refreshOwnDefaultsJvm(file, registry, caseReg)
  val pkg = codegenPackageWithSigsSeeded(
    file,
    importAwareRegistry(file, registry, externSeed),
    caseReg,
    ctorReg,
    autoFfi,
    externSeed,
    unsafeFieldLockNames,
    tir
  )
  val pool = poolNew()
  val classFiles = lowerPackage(pkg, pool)
  // The shared `Lyric/Lyric$Lambda` functional interface (#5388/#5251,
  // `Jvm.Codegen.lambdaIfaceName`) is the SAME binary name for every package
  // in the bundle by design — cross-package closure invocation needs one
  // common interface to `checkcast`/`invokeinterface` against. Each
  // package's own codegen still decides independently whether it needs the
  // interface (`fileNeedsLambdaIface`/`closureAcc`), so several packages in
  // one bundle legitimately try to emit the identical class; keep only the
  // first copy so the JAR never carries duplicate entries for it.  The
  // `out`/`inout` place-reference interfaces `Lyric/Lyric$Ref$<K>`
  // (`Jvm.Codegen.refIfaceName`, D183) and the C callback handle table
  // `Lyric/Lyric$Callbacks` (D229) are shared the same way.
  val sharedLambdaIface = lambdaIfaceName()
  var j = 0
  while j < classFiles.count {
    val cf = classFiles[j]
    val shared = cf.thisClass == sharedLambdaIface or isRefIfaceName(cf.thisClass) or cf.thisClass == callbacksClassJvm()
    if shared and builtClassNameExists(acc, cf.thisClass) {
      ()
    } else {
      if fileName.length > 0 {
        cf.attrs.add(makeSourceFileAttr(pool, Path.basename(fileName)))
      }
      acc.add(BuiltClass(binaryName = cf.thisClass, bytes = serializeClassWithPool(cf, pool)))
    }
    j = j + 1
  }
}

// ── Call-reachability (J1 B-6) ────────────────────────────────────────────
//
// The bundle list (`toBundle`) follows the *import* graph, which over-
// approximates the bytecode actually reached: a package can be imported only
// for its types (or be a dead import, like `Std.Testing`'s `import Std.File`)
// while none of its functions are ever invoked.  A codegen failure in such an
// import-only package must not fail the build — its bytecode is never reached.
//
// Reachability is computed at *function* granularity (matching the JVM's lazy
// per-method linking): a function is reachable when it is called transitively
// from one of the user package's own functions (the program entry points).  We
// resolve each call site to the callee's canonical registry key (`owner/name`)
// using the same two-stage lookup the codegen uses.  A call whose target is not
// in the registry (an extern / auto-FFI call such as a kernel shim's
// `lyric.stdlib.jvm.FileHost.fileExists`) resolves to nothing, so it cannot
// drag a package in via a colliding short name.  A bundled package is then
// "referenced" iff it declares at least one reachable function; only those are
// fatal-on-codegen-failure.  A package whose functions are all unreachable —
// dead imports, type-only imports, or sibling functions never invoked — is
// skipped (advisory) if its codegen fails, because the JAR never links them.
// Canonical registry key (`owner/name`) a call target resolves to, or "" when
// the callee is not a registered Lyric function (extern / auto-FFI / unresolved).
// Mirrors `lowerCall`'s two-stage lookup.  Kept flat (no nested option match)
// to dodge the stage-0 bootstrap emitter's `Map[_, record]` value-threading gap.
func registryKeyOf(registry: in Map[String, JvmFuncSig], key: in String): String {
  match mapGet(registry, key) {
    case Some(sig) -> sig.owner + "/" + lastSegOfKey(key)
    case None -> ""
  }
}

// The substring of a registry key after the last "/", i.e. the function name.
func lastSegOfKey(key: in String): String {
  var lastSlash = -1
  var i = 0
  while i < key.length {
    if key[i] == '/' {
      lastSlash = i
    }
    i = i + 1
  }
  if lastSlash < 0 {
    key
  } else {
    key.substring(lastSlash + 1, key.length - lastSlash - 1)
  }
}

// A package's JVM-internal owner name (segments joined with "/"), matching
// `Jvm.Codegen.segmentsToJvmPath` so it agrees with `JvmFuncSig.owner`.
func pkgJvmOwner(path: in ModulePath): String {
  ownerOfSegments(path.segments, path.segments.count)
}

// Join the first `upTo` segments with "/".
func ownerOfSegments(segments: in List[String], upTo: in Int): String {
  var acc = ""
  var si = 0
  while si < upTo {
    if si > 0 {
      acc = acc + "/"
    }
    acc = acc + segments[si]
    si = si + 1
  }
  acc
}

// Resolve a call target expression `fn` to the callee's canonical registry key
// (`owner/name`), or "" when it is not a registered Lyric function.
func resolveCallKey(fn: in Expr, registry: in Map[String, JvmFuncSig]): String {
  // Peel ETypeApp so explicit generic calls (foo[T](…)) resolve via their inner
  // path rather than falling through to `case _ -> ""` (#2780).
  val inner = match fn.kind { case ETypeApp(f, _) -> f; case _ -> fn }
  match inner.kind {
    case EPath(path) -> {
      if path.segments.count == 0 {
        ""
      } else if path.segments.count > 1 {
        // Qualified call: only the explicit-owner key counts.  A qkey absent
        // from the registry is an extern / non-Lyric FQN, so we do *not* fall
        // back to the bare name (which could mis-resolve a colliding short name
        // such as a kernel shim's `fileExists`).
        val funcName = path.segments[path.segments.count - 1]
        val owner = ownerOfSegments(path.segments, path.segments.count - 1)
        registryKeyOf(registry, owner + "/" + funcName)
      } else {
        registryKeyOf(registry, path.segments[0])
      }
    }
    case EMember(recv, memberName) -> {
      match recv.kind {
        case EPath(rpath) -> registryKeyOf(
          registry,
          ownerOfSegments(rpath.segments, rpath.segments.count) + "/" + memberName
        )
        case _ -> ""
      }
    }
    case _ -> ""
  }
}

// Walk `e`, resolving every call site's owner package into `acc` and recursing.
func collectExprNames(e: in Expr, acc: in List[String], registry: in Map[String, JvmFuncSig]): Unit {
  match e.kind {
    case EInterpolated(segs) -> {
      var i = 0
      while i < segs.count {
        match segs[i] {
          case ISExpr(ex) -> collectExprNames(ex, acc, registry)
          case ISText(_, _) -> ()
        }
        i = i + 1
      }
    }
    case EParen(inner) -> collectExprNames(inner, acc, registry)
    case ETuple(exprs) -> collectExprListNames(exprs, acc, registry)
    case EList(exprs) -> collectExprListNames(exprs, acc, registry)
    case EIf(cond, thenB, elseB, _) -> {
      collectExprNames(cond, acc, registry)
      collectExprOrBlockNames(thenB, acc, registry)
      match elseB {
        case Some(eb) -> collectExprOrBlockNames(eb, acc, registry)
        case None -> ()
      }
    }
    case EMatch(scrut, arms) -> {
      collectExprNames(scrut, acc, registry)
      var i = 0
      while i < arms.count {
        match arms[i].guard {
          case Some(g) -> collectExprNames(g, acc, registry)
          case None -> ()
        }
        collectExprOrBlockNames(arms[i].body, acc, registry)
        i = i + 1
      }
    }
    case EAwait(inner) -> collectExprNames(inner, acc, registry)
    case EYield(inner) -> collectExprNames(inner, acc, registry)
    case ESpawn(inner) -> collectExprNames(inner, acc, registry)
    case ETry(inner) -> collectExprNames(inner, acc, registry)
    case EOld(inner) -> collectExprNames(inner, acc, registry)
    case ELambda(_, body) -> collectBlockNames(body, acc, registry)
    case ECall(fn, args) -> {
      val callKey = resolveCallKey(fn, registry)
      if callKey.length > 0 {
        acc.add(callKey)
      }
      collectExprNames(fn, acc, registry)
      var i = 0
      while i < args.count {
        match args[i] {
          case CANamed(_, value, _) -> collectExprNames(value, acc, registry)
          case CAPositional(ex) -> collectExprNames(ex, acc, registry)
        }
        i = i + 1
      }
    }
    case ETypeApp(fn, _) -> collectExprNames(fn, acc, registry)
    case EIndex(receiver, indices) -> {
      collectExprNames(receiver, acc, registry)
      collectExprListNames(indices, acc, registry)
    }
    case EMember(recv, _) -> collectExprNames(recv, acc, registry)
    case EPropagate(inner) -> collectExprNames(inner, acc, registry)
    case EPrefix(_, operand) -> collectExprNames(operand, acc, registry)
    case EBinop(_, lhs, rhs) -> {
      collectExprNames(lhs, acc, registry)
      collectExprNames(rhs, acc, registry)
    }
    case EAssign(target, _, value) -> {
      collectExprNames(target, acc, registry)
      collectExprNames(value, acc, registry)
    }
    case EBlock(block) -> collectBlockNames(block, acc, registry)
    case EUnsafe(block) -> collectBlockNames(block, acc, registry)
    case _ -> ()
  }
}

func collectExprListNames(exprs: in List[Expr], acc: in List[String], registry: in Map[String, JvmFuncSig]): Unit {
  var i = 0
  while i < exprs.count {
    collectExprNames(exprs[i], acc, registry)
    i = i + 1
  }
}

func collectExprOrBlockNames(eob: in ExprOrBlock, acc: in List[String], registry: in Map[String, JvmFuncSig]): Unit {
  match eob {
    case EOBExpr(ex) -> collectExprNames(ex, acc, registry)
    case EOBBlock(b) -> collectBlockNames(b, acc, registry)
  }
}

func collectStmtNames(s: in Statement, acc: in List[String], registry: in Map[String, JvmFuncSig]): Unit {
  match s.kind {
    case SLocal(binding) -> {
      match binding {
        case LBVal(_, _, init) -> collectExprNames(init, acc, registry)
        case LBLet(_, _, init) -> collectExprNames(init, acc, registry)
        case LBVar(_, _, init) -> {
          match init {
            case Some(ie) -> collectExprNames(ie, acc, registry)
            case None -> ()
          }
        }
      }
    }
    case SAssign(target, _, value) -> {
      collectExprNames(target, acc, registry)
      collectExprNames(value, acc, registry)
    }
    case SReturn(value) -> match value { case Some(v) -> collectExprNames(v, acc, registry); case None -> () }
    case SThrow(ex) -> collectExprNames(ex, acc, registry)
    case STry(body, catches, finally_) -> {
      collectBlockNames(body, acc, registry)
      var i = 0
      while i < catches.count {
        collectBlockNames(catches[i].body, acc, registry)
        i = i + 1
      }
      match finally_ {
        case Some(fb) -> collectBlockNames(fb, acc, registry)
        case None -> ()
      }
    }
    case SDefer(body) -> collectBlockNames(body, acc, registry)
    case SScope(_, body) -> collectBlockNames(body, acc, registry)
    case SFor(_, _, iter, body) -> {
      collectExprNames(iter, acc, registry)
      collectBlockNames(body, acc, registry)
    }
    case SWhile(_, cond, body) -> {
      collectExprNames(cond, acc, registry)
      collectBlockNames(body, acc, registry)
    }
    case SLoop(_, body) -> collectBlockNames(body, acc, registry)
    case SInvariant(ex) -> collectExprNames(ex, acc, registry)
    case SExpr(ex) -> collectExprNames(ex, acc, registry)
    case SRule(lhs, rhs) -> {
      collectExprNames(lhs, acc, registry)
      collectExprNames(rhs, acc, registry)
    }
    case SItem(it) -> match it.kind {
      // A nested function's body calls count toward the enclosing function for
      // reachability (the JVM lowers them into the same class either way).
      case IFunc(decl) -> match decl.body {
        case Some(fb) -> match fb {
          case FBExpr(ex) -> collectExprNames(ex, acc, registry)
          case FBBlock(b) -> collectBlockNames(b, acc, registry)
        }
        case None -> ()
      }
      case _ -> ()
    }
    case _ -> ()
  }
}

func collectBlockNames(b: in Block, acc: in List[String], registry: in Map[String, JvmFuncSig]): Unit {
  var i = 0
  while i < b.statements.count {
    collectStmtNames(b.statements[i], acc, registry)
    i = i + 1
  }
}

// Canonical registry keys (`owner/name`) of every Lyric function `decl`'s
// body calls.
func collectFuncCallKeys(decl: in FunctionDecl, registry: in Map[String, JvmFuncSig]): List[String] {
  val acc: List[String] = newList()
  match decl.body {
    case Some(fb) -> match fb {
      case FBExpr(ex) -> collectExprNames(ex, acc, registry)
      case FBBlock(b) -> collectBlockNames(b, acc, registry)
    }
    case None -> ()
  }
  acc
}

// Detect a derive-synthesised free-function name: `deriveFile` emits names of
// the form `TypeName.method` (e.g. `Point.equals`, `Color.show`), which always
// contain a dot.  Bare names (e.g. `classify`, `main`) are not derive-free.
// A range checker `Lyric.ContractElaborator.insertRangeSiteChecks`
// synthesizes after type checking (`__lyric_range_<n>`, #8031): registered
// with the derive-synthesized functions, since the pre-check file lacks it.
func isRangeCheckerName(name: in String): Bool = Str.startsWith(name, "__lyric_range_")

// A rendering function `Lyric.TypeChecker` synthesizes for a structural
// `toString` (`__lyric_str_<n>`, D282): registered the same way.
func isShowHelperName(name: in String): Bool = Str.startsWith(name, "__lyric_str_")

func isDeriveFreeName(name: in String): Bool {
  Str.contains(name, ".")
}

// Register IFunc items whose name contains a "." — the `TypeName.method` form
// (and the `__lyric_range_<n>` range checkers, #8031)
// that `deriveFile` synthesises for `@derive(Equals/Show/Hash/Ord)` free
// functions (e.g. `Point.equals`, `Color.show`).  Called after `runMiddleEnd`
// to patch the registry built from the pre-derive `userFile` (#3139).
// Only processes new keys (first-wins guard, same as `collectFileSigs`).
func collectDeriveFreeSigs(
  file: in SourceFile, into: in Map[String, JvmFuncSig], externSeed: in Map[String, String]
): Unit {
  val owner = pkgJvmOwner(file.packageDecl.path)
  val externTypes = ownAwareExternTypes(file, externSeed)
  var i = 0
  while i < file.items.count {
    match file.items[i].kind {
      case IFunc(decl) -> {
        if isDeriveFreeName(decl.name) or isRangeCheckerName(decl.name) or isShowHelperName(decl.name) {
          // An `out`/`inout` parameter is a place reference with its mode
          // recorded, as for any function (#1763, D183): a dot-named function
          // `Lyric.Mono` specialised (`Box.put__Int`, #8179) is first
          // registered here, and its call site passes the place by the mode.
          val noTypeParams: List[String] = newList()
          val params = holderAwareParamTypes(decl.params, owner, false, noTypeParams, externTypes)
          val paramNames: List[String] = newList()
          val paramDefaults: List[Option[Expr]] = newList()
          val paramModes: List[ParamMode] = newList()
          var pi = 0
          while pi < decl.params.count {
            paramNames.add(decl.params[pi].name)
            paramDefaults.add(decl.params[pi].dflt)
            paramModes.add(decl.params[pi].mode)
            pi = pi + 1
          }
          val ret = match decl.ret { case Some(te) -> typeExprToJvmExtern(te, owner, externTypes); case None -> JVoid }
          val sig = JvmFuncSig(
            owner = owner,
            params = params,
            ret = ret,
            paramNames = paramNames,
            paramDefaults = paramDefaults,
            paramModes = paramModes,
            refElems = holderAwareRefElems(decl.params, owner, false, noTypeParams, externTypes),
            isIface = false,
            // Eagerly resolved against the DECLARING file's own package/extern
            // scope (`Jvm.Codegen.eagerlyResolveGenericArg`), exactly like the
            // plain free-function registration in `collectFileSigsSeeded`
            // (06_items.l) — otherwise a bare `TRef` naming e.g. the record
            // itself (`Result[TypeName, String]`'s `TypeName`) is left
            // unresolved, and a CONSUMER package's call site (`Person.
            // fromJson(body)` where `Person` lives in another package, #7502)
            // has no declaring-file context left to re-resolve it against, so
            // the Ok payload stays erased `Object` unless the caller adds an
            // explicit type annotation.
            retGenericArgs = eagerlyResolveGenericArgs(returnTypeGenericArgs(decl.ret), owner, externTypes),
            // Derive-synthesized free functions (`Point.equals`, `Color.show`)
            // never return a closure by construction — nothing to recover.
            closureRetTy = None,
            recordRetClass = None,
            // Derive-synthesized free functions never return `Self`.
            retIsSelf = false,
            // #6754 (finding 1.2a): computed from the real declared return.
            retIsUnsigned = match decl.ret { case Some(te) -> isUnsignedTypeExpr(te); case None -> false },
            recordRetHead = newList(),
            ownTypeParams = newList(),
            declParamTypeExprs = newList(),
            declRetTypeExprRaw = None,
            declRetExternTypes = newMap(),
            // A dot-named derive function is mangled into `TypeName$member`
            // (a range checker has no dot and keeps its name) so it doesn't
            // collide with another
            // type's same-named derived member on this package's shared
            // host class (#7501).
            jvmMethodName = jvmDotMethodNameFromDeclName(decl.name)
          )
          val qkey = owner + "/" + decl.name
          if not into.containsKey(qkey) {
            into.add(qkey, sig)
          }
          // The keys `collectFileSigs` gives a hand-written dot-named
          // function, so `Point.fromJson(s)` resolves through the static
          // `Type.member(...)` path to this descriptor wherever it is called
          // — in a value-producing `if`/`match` arm too (#7347; the
          // qualified key alone left such a call typed as void, and the
          // join's stack depths disagreed).
          val akey = qkey + "@" + toString(decl.params.count)
          if not into.containsKey(akey) {
            into.add(akey, sig)
          }
          val scopedKey = owner + "::" + decl.name
          if not into.containsKey(scopedKey) {
            into.add(scopedKey, sig)
          }
          val scopedAkey = scopedKey + "@" + toString(decl.params.count)
          if not into.containsKey(scopedAkey) {
            into.add(scopedAkey, sig)
          }
          // Bare key only for a helper callable from another package, as
          // `collectFileSigs` does (#6853).
          val bundleCallable = match decl.visibility { case Some(_) -> true; case None -> false }
          val privateArityKey = owner + "/~private~" + decl.name + "@" + toString(decl.params.count)
          val privateNameKey = owner + "/~privname~" + decl.name
          val publicNameKey = owner + "/~public~" + decl.name
          if not bundleCallable and not into.containsKey(privateArityKey) {
            into.add(privateArityKey, sig)
          }
          if not bundleCallable and not into.containsKey(privateNameKey) {
            into.add(privateNameKey, sig)
          }
          if bundleCallable and not into.containsKey(publicNameKey) {
            into.add(publicNameKey, sig)
          }
          if bundleCallable and not decl.name.contains(".") and not into.containsKey(decl.name) {
            into.add(decl.name, sig)
          }
        }
      }
      case _ -> ()
    }
    i = i + 1
  }
}

// Detect an aspect-weave-synthesised function name.  `Lyric.Weaver` renames a
// matched target to `<name>__aspect_target` and emits intermediate wrappers
// `<name>__aspect_<AspectName>` (the outermost wrapper keeps the original
// name).  All carry the `__aspect_` infix; the original name does not.
func isAspectWovenName(name: in String): Bool {
  Str.contains(name, "__aspect_")
}

// Shared body for `collectAspectWovenSigs` / `collectBModeWovenSigs`: both
// walk a POST-middle-end file, pick out `IFunc` items whose name matches a
// synthesis-specific predicate, and register their sigs under both the bare
// and the qualified `owner/name` key (the callee is invoked unqualified —
// `proceed(args)` for aspects, the shared specialised function for B'-mode —
// so both keys must resolve to the same descriptor).  First-wins guard,
// matching `collectFileSigs`.
func collectWovenSigsMatching(
  file: in SourceFile,
  into: in Map[String, JvmFuncSig],
  matchName: in (String) -> Bool,
  externTypes: in Map[String, String],
): Unit {
  val owner = pkgJvmOwner(file.packageDecl.path)
  var i = 0
  while i < file.items.count {
    match file.items[i].kind {
      case IFunc(decl) -> {
        if matchName(decl.name) {
          // An `out`/`inout` parameter is a place reference with its mode
          // recorded, as for any function (D183): a woven target keeps its
          // original's modes, and the wrapper's call to it passes the place
          // (#8368).  #7357: a QUALIFIED param type (`Lambda.LambdaContext`,
          // the row-constrained B'-mode args-record field's declared type,
          // `docs/56`) resolves through the extern-type maps first, falling
          // back to the same-package guess.
          val params: List[JvmType] = holderAwareParamTypes(decl.params, owner, false, newList(), externTypes)
          val paramNames: List[String] = newList()
          val paramModes: List[ParamMode] = newList()
          val paramDefaults: List[Option[Expr]] = newList()
          var pi = 0
          while pi < decl.params.count {
            paramNames.add(decl.params[pi].name)
            paramModes.add(decl.params[pi].mode)
            paramDefaults.add(decl.params[pi].dflt)
            pi = pi + 1
          }
          val ret = match decl.ret { case Some(te) -> typeExprToJvmExtern(te, owner, externTypes); case None -> JVoid }
          val sig = JvmFuncSig(
            owner = owner,
            params = params,
            ret = ret,
            paramNames = paramNames,
            paramDefaults = paramDefaults,
            paramModes = paramModes,
            refElems = holderAwareRefElems(decl.params, owner, false, newList(), externTypes),
            isIface = false,
            retGenericArgs = returnTypeGenericArgs(decl.ret),
            // A closure-returning woven function keeps the pre-fix
            // Object-erased invoke result (no special-casing added here).
            closureRetTy = None,
            recordRetClass = None,
            // Aspect/B'-mode-woven free functions: no Self-return
            // substitution support in this synthesized-sig path (#6431 scopes
            // the checkcast narrowing to `registerInstanceSigErased`'s
            // impl/record/protected methods only) — conservative `false`
            // leaves any such call erased, same as before this fix.
            retIsSelf = false,
            // #6754 (finding 1.2a): a bare key IS registered below
            // (`proceed()`/B'-mode call sites are unqualified `ECall(EPath,
            // …)`), so this one matters — computed from the woven/specialised
            // function's own declared return, which keeps the original
            // function's type (the weaver/mono renaming never changes it).
            retIsUnsigned = match decl.ret { case Some(te) -> isUnsignedTypeExpr(te); case None -> false },
            recordRetHead = newList(),
            ownTypeParams = newList(),
            declParamTypeExprs = newList(),
            declRetTypeExprRaw = None,
            declRetExternTypes = newMap(),
            // `matchName` only ever matches `__aspect_*`/B'-mode-synthesised
            // names, never a dotted `TypeName.member` — always bare, matching
            // the unqualified `ECall(EPath, …)` this sig is invoked through.
            jvmMethodName = decl.name
          )
          val qkey = owner + "/" + decl.name
          if not into.containsKey(qkey) {
            into.add(qkey, sig)
          }
          // The package-scoped keys `resolveGeneralFuncSigExact` reads: the
          // call is in this package, so no bare name is needed to find it.
          val scopedKey = owner + "::" + decl.name
          if not into.containsKey(scopedKey) {
            into.add(scopedKey, sig)
          }
          val scopedAkey = scopedKey + "@" + toString(decl.params.count)
          if not into.containsKey(scopedAkey) {
            into.add(scopedAkey, sig)
          }
          if not into.containsKey(decl.name) {
            into.add(decl.name, sig)
          }
        }
      }
      case _ -> ()
    }
    i = i + 1
  }
}

// Register the sigs of aspect-weave-synthesised functions (`__aspect_target`
// renamed targets + intermediate `__aspect_<Aspect>` wrappers) from the
// POST-weave file, patching the registry built from the pre-weave `userFile`.
// `proceed(args)` lowers to an UNQUALIFIED call to the inner target, so both
// the bare name and the qualified `owner/name` key are registered (unlike
// `collectDeriveFreeSigs`, whose derive functions are only called qualified).
// Without this, the proceed call falls through to the `(…)Object` guess and
// the JVM rejects the descriptor mismatch (NoSuchMethodError / VerifyError) —
// the JVM analogue of the MSIL #3402 weave breakage.  The synthesised target /
// wrappers keep the original function's params, defaults and return type.
// Every sig records its parameters' defaults, one per name, because
// `Lyric.Parser.argsWithDefaults` pairs each call against them (#7846).
func collectAspectWovenSigs(
  file: in SourceFile, into: in Map[String, JvmFuncSig], externTypes: in Map[String, String]
): Unit {
  collectWovenSigsMatching(file, into, { name -> isAspectWovenName(name) }, externTypes)
}

// Detect a B'-mode shape-keyed specialised function name (docs/55 §3.2):
// `Lyric.Weaver.buildBModeSpecializedFunction` names the shared function
// `__lyric_bmode_<templateKey>__<shapeKey>`.  Distinct from
// `isAspectWovenName`'s `__aspect_` infix and `isMonoSpecializedName`'s
// bare-`__` mono copies (both explicitly exclude the `__lyric_` prefix).
func isBModeSpecializedName(name: in String): Bool {
  Str.startsWith(name, "__lyric_bmode_")
}

// Register the sigs of B'-mode shape-keyed specialised functions
// (`__lyric_bmode_<template>__<shape>`) from the POST-weave file, patching
// the registry built from the pre-weave `userFile` (#4600).  Without this,
// the per-match wrapper's call to the shared specialised function
// (`Lyric.Weaver.buildBModeCallSite`'s `return <spec>(...)`) falls through
// to the `(…)Object` guess — the B'-mode analogue of the `__aspect_*` fix
// `collectAspectWovenSigs` applies for #3402.  The specialised function is
// called by BARE name (unqualified, same-package), so both the bare and the
// qualified `owner/name` key are registered, mirroring `collectAspectWovenSigs`.
func collectBModeWovenSigs(
  file: in SourceFile, into: in Map[String, JvmFuncSig], externTypes: in Map[String, String]
): Unit {
  collectWovenSigsMatching(file, into, { name -> isBModeSpecializedName(name) }, externTypes)
}

// Detect a monomorphizer-specialised function name.  `Lyric.Mono` mangles a
// specialised copy as `<base>__<T1>__<T2>` (`specFuncName`), so the name
// carries a `__` infix.  Aspect-weave names (`__aspect_` infix), B'-mode
// names and other compiler-synthesized `__lyric_` functions also contain
// `__` but are handled by their own collectors / the pre-middle-end
// registry pass; exclude them so this stays the mono-only patch.  A
// synthesized generic function (an invariant checker
// `__lyric_checked_Box`, #7222) is itself specialised by mono, so a
// `__lyric_` name with a further `__` infix after the prefix is a mono copy.
func isMonoSpecializedName(name: in String): Bool {
  if Str.contains(name, "__aspect_") or isBModeSpecializedName(name) {
    return false
  }
  if Str.startsWith(name, "__lyric_") {
    return Str.contains(Str.substring(name, 8), "__")
  }
  Str.contains(name, "__")
}

// Whether `te` names one of `names`, at the head of a type or in its arguments.
func typeExprMentionsAny(te: in TypeExpr, names: in List[String]): Bool {
  match te.kind {
    case TRef(path) -> path.segments.count > 0 and names.contains(path.segments[path.segments.count - 1])
    case TGenericApp(head, targs) -> {
      if head.segments.count > 0 and names.contains(head.segments[head.segments.count - 1]) {
        return true
      }
      for ta in targs {
        match ta {
          case TAType(t) -> if typeExprMentionsAny(t, names) { return true }
          case _ -> ()
        }
      }
      false
    }
    case TParen(inner) -> typeExprMentionsAny(inner, names)
    case TNullable(inner) -> typeExprMentionsAny(inner, names)
    case TSlice(elem) -> typeExprMentionsAny(elem, names)
    case TArray(_, elem) -> typeExprMentionsAny(elem, names)
    case TTuple(tys) -> {
      for t in tys {
        if typeExprMentionsAny(t, names) {
          return true
        }
      }
      false
    }
    case TFunction(ps, r) -> {
      for t in ps {
        if typeExprMentionsAny(t, names) {
          return true
        }
      }
      typeExprMentionsAny(r, names)
    }
    case _ -> false
  }
}

// A function whose signature names a protected type the middle end specialised
// per length (`Ring[3]` became `Ring__V3`, #8149) is registered from the
// pre-middle-end file with a type no class carries, so its call sites guess a
// descriptor that does not exist.  Registers it again from the post-mono file,
// replacing the stale entries.
func collectProtectedSpecFuncSigs(
  file: in SourceFile,
  into: in Map[String, JvmFuncSig],
  externSeed: in Map[String, String],
  ctorReg: in Map[String, String],
): Unit {
  val specNames: List[String] = newList()
  for it in file.items {
    match it.kind {
      case IProtected(d) -> if Str.contains(d.name, "__V") { specNames.add(d.name) }
      case _ -> ()
    }
  }
  if specNames.count == 0 {
    return
  }
  val items: List[Item] = newList()
  for it in file.items {
    match it.kind {
      case IProtected(_) -> items.add(it)
      case IFunc(fd) -> {
        var mentions = false
        for p in fd.params {
          if typeExprMentionsAny(p.ty, specNames) {
            mentions = true
          }
        }
        match fd.ret {
          case Some(r) -> if typeExprMentionsAny(r, specNames) { mentions = true }
          case None -> ()
        }
        if mentions {
          items.add(it)
        }
      }
      case _ -> ()
    }
  }
  val fresh: Map[String, JvmFuncSig] = newMap()
  collectFileSigsSeeded(file.copy(items = items), fresh, externSeed, ctorReg)
  for k in mapKeys(fresh) {
    match mapGet(fresh, k) {
      case Some(sig) -> {
        if into.containsKey(k) {
          into.remove(k)
        }
        into.add(k, sig)
      }
      case None -> ()
    }
  }
}

// `file` with only its protected types: what `collectFileSigsSeeded` is run
// over again after the middle end, to register the per-length specialisations
// of a value-generic protected type (#8149).
func protectedTypesOnly(file: in SourceFile): SourceFile {
  val items: List[Item] = newList()
  for it in file.items {
    match it.kind {
      case IProtected(_) -> items.add(it)
      case _ -> ()
    }
  }
  file.copy(items = items)
}

// Register the sigs of monomorphizer-specialised functions (`mapKeys__String__Int`,
// `unwrapOr__Int`, …) from the POST-mono file, patching the registry built from
// the pre-middle-end sources (#3229).  Mono runs inside `runMiddleEnd`, after
// the bundle-wide `collectFileSigsSeeded` pass, so without this the specialised
// copies are emitted but their call sites resolve through the `(…)Object`
// guess — a descriptor mismatch that fails at class load (the #3676
// map-iteration symptom).  Specialised copies are called by bare name (the
// mono call-site rewrite is unqualified), so both the bare and the qualified
// `owner/name` key are registered — same rationale as `collectAspectWovenSigs`.
// Param/return types resolve through the file's extern types unioned with the
// imported `externSeed` (a specialised stdlib sig references `Map[..]` /
// `List[..]`, whose extern aliases live in `Std.CollectionsHost`).  A
// specialised copy keeps the generic's parameter defaults, so a call that
// names its arguments or leaves a defaulted one out pairs as it would
// against the generic itself (#7846).
func collectMonoSpecializedSigs(
  file: in SourceFile,
  into: in Map[String, JvmFuncSig],
  externSeed: in Map[String, String],
  // #6929: bundle-wide ctor registry (see `collectFileSigsSeeded`'s matching
  // parameter) — a mono-specialised copy of a cross-package generic
  // function keeps its ORIGINAL declared return type (type args substituted
  // away, sometimes down to a bare `TRef` — `Lyric.Mono` gives the
  // specialisation no generic params of its own to re-apply them to), so
  // resolving it needs the same bundle-wide lookup the original
  // (unspecialised) registration uses.
  ctorReg: in Map[String, String],
): Unit {
  val owner = pkgJvmOwner(file.packageDecl.path)
  val externTypes = ownAwareExternTypes(file, externSeed)
  registerMonoMemberSigsJvm(file, owner, into, externTypes)
  var i = 0
  while i < file.items.count {
    match file.items[i].kind {
      case IFunc(decl) -> {
        if isMonoSpecializedName(decl.name) {
          // A specialisation of another package's generic names its types as
          // that package does (D-progress-967).
          val fnExternTypes = originScopedExternTypes(decl, dottedPath(file.packageDecl.path), externTypes)
          // Mono specialisations are fully concrete post-monomorphization
          // (no type params of their own remain to erase), but an `out`/
          // `inout` parameter still needs the place-reference descriptor
          // (`Counter` -> `Lyric$Ref$L`) `holderAwareParamTypes` already gives
          // every OTHER registration path (`collectFileSigsSeeded` /
          // `registerFileSigs`, 06_items.l) — this hand-rolled loop skipped
          // it and always recorded plain types plus an EMPTY `paramModes`,
          // so a call site to a specialised function with an `out`/`inout`
          // param (`cdTryGetValue[K, V]` and any other generic helper
          // wrapping an `out` parameter) passed the argument by value,
          // producing a MemberRef with the wrong descriptor —
          // `NoSuchMethodError` at runtime against the real, correctly
          // typed specialised method (#3432).
          val params: List[JvmType] = holderAwareParamTypes(decl.params, owner, false, newList(), fnExternTypes)
          val paramNames: List[String] = newList()
          val paramModes: List[ParamMode] = newList()
          val paramDefaults: List[Option[Expr]] = newList()
          var pi = 0
          while pi < decl.params.count {
            paramNames.add(decl.params[pi].name)
            paramModes.add(decl.params[pi].mode)
            paramDefaults.add(decl.params[pi].dflt)
            pi = pi + 1
          }
          // A specialised async generator's factory returns the synthesised
          // generator object, not its declared element type, exactly as
          // `collectFileSigsSeeded` registers an unspecialised one: the call
          // site's descriptor must name `Object`, or it links against a
          // method that does not exist (`NoSuchMethodError`, #7750).  Its
          // result's generic arguments are the element type (see
          // `generatorIterableGenericArgs`), and nothing element-derived
          // (closure, record, unsigned or head recovery) applies to it.
          val isGenerator = decl.isAsync and funcBodyContainsYield(decl)
          val ret = if isGenerator {
            JRef(className = "java/lang/Object")
          } else {
            match decl.ret {
              case Some(te) -> typeExprToJvmExtern(te, owner, fnExternTypes)
              case None -> JVoid
            }
          }
          val noRetHead: List[String] = newList()
          val sig = JvmFuncSig(
            owner = owner,
            params = params,
            ret = ret,
            paramNames = paramNames,
            paramDefaults = paramDefaults,
            paramModes = paramModes,
            refElems = holderAwareRefElems(decl.params, owner, false, newList(), fnExternTypes),
            isIface = false,
            retGenericArgs = if isGenerator {
              generatorIterableGenericArgs(decl.ret, newList())
            } else {
              returnTypeGenericArgs(decl.ret)
            },
            closureRetTy = if isGenerator {
              None
            } else {
              closureRetTypeOf(decl.ret, owner, newList(), fnExternTypes)
            },
            // #6929: no same-FILE record scan is available here (unlike
            // `collectFileSigsSeeded`'s `localRecordNames` pre-scan), but the
            // bundle-wide `ctorReg` fallback resolves a cross-package record
            // return the same way the specialisation's UN-specialised
            // original does — a mono-specialised function's own return type
            // is exactly as concrete as its declared type expr says (no
            // generic params left to erase), so the same
            // `recordRetClassOfBundle` lookup applies unchanged.
            recordRetClass = if isGenerator {
              None
            } else {
              recordRetClassOfBundle(decl.ret, owner, ctorReg, fnExternTypes)
            },
            // Mono-specialised functions are free functions (monomorphized
            // from a generic `func`), never impl/record methods — no `Self`
            // return possible.
            retIsSelf = false,
            // #6754 (finding 1.2a): a bare key IS registered below
            // (specialised copies are called by bare name) — computed from
            // the specialised function's own declared return.
            retIsUnsigned = if isGenerator {
              false
            } else {
              match decl.ret {
                case Some(te) -> isUnsignedTypeExpr(te)
                case None -> false
              }
            },
            // The specialised copy of an imported generic returns the declaring
            // package's generic record; the call site resolves its class through
            // the complete constructor registry (`narrowStaticCallResult`).
            recordRetHead = if isGenerator { noRetHead } else { recordRetHeadOf(decl.ret) },
            ownTypeParams = newList(),
            declParamTypeExprs = newList(),
            declRetTypeExprRaw = None,
            declRetExternTypes = newMap(),
            // `Lyric.Mono.specFuncName` appends `__<Args>` to `base` (the
            // original `decl.name`) unconditionally — a specialisation of a
            // GENERIC dot-named function (`func Type.method[T](...)`) keeps
            // its `"TypeName."` prefix, becoming e.g. `"Type.method__Int"`
            // (both a `.` AND a `__` infix), which `lowerFuncScoped` mangles
            // the exact same way as any other dot-named `decl.name` (#7501).
            // A specialisation of a plain generic free function has no dot
            // to begin with, so this is a no-op for the common case.
            jvmMethodName = jvmDotMethodNameFromDeclName(decl.name)
          )
          val qkey = owner + "/" + decl.name
          if not into.containsKey(qkey) {
            into.add(qkey, sig)
          }
          // The package-scoped keys `resolveGeneralFuncSigExact` reads: the
          // call is in this package, so no bare name is needed to find it.
          val scopedKey = owner + "::" + decl.name
          if not into.containsKey(scopedKey) {
            into.add(scopedKey, sig)
          }
          val scopedAkey = scopedKey + "@" + toString(decl.params.count)
          if not into.containsKey(scopedAkey) {
            into.add(scopedAkey, sig)
          }
          if not into.containsKey(decl.name) {
            into.add(decl.name, sig)
          }
        }
      }
      case _ -> ()
    }
    i = i + 1
  }
}

// Back-compat forwarder: no feature flags, so no `@cfg` erasure runs.  Callers
// that thread a manifest's `[features]` table (the in-process CLI path) use
// `compileToJarBundledWithFeatures`.
/// The coded abort for a builder rejection (`CODE: text at line:col`).  `J007` and `J009` carry the owning package ahead of
/// `line:col`, the form the AST lowering raised them in (#6422, #6427); the other codes keep `error[CODE]: text`.
func rejectionDiagnostic(pkg: in String, msg: in String): String {
  val colon = Str.indexOfRaw(msg, ":")
  if colon <= 0 {
    return "error: " + msg
  }
  val code = msg.substring(0, colon)
  val rest = msg.substring(colon + 1, msg.length - colon - 1)
  if code == "J007" or code == "J009" {
    val at = Str.lastIndexOfRaw(rest, " at ")
    if at >= 0 {
      val pos = rest.substring(at + 4, rest.length - at - 4)
      return "error[" + code + "]: " + pkg.replace("/", ".") + ":" + pos + ":" + rest.substring(0, at)
    }
  }
  "error[" + code + "]:" + rest
}

pub func compileToJarBundled(
  source: in String,
  outputPath: in String,
  packageName: in String,
  stdlibSources: in List[String],
  packageVersion: in String,
): Bool {
  val noFeatures: List[String] = newList()
  val noDepTemplateSrcs: List[String] = newList()
  val noDefines: List[String] = newList()
  compileToJarBundledWithFeatures(
    source,
    outputPath,
    packageName,
    stdlibSources,
    noFeatures,
    noFeatures,
    noDepTemplateSrcs,
    noDefines,
    packageVersion,
    "",
    true
  )
}

/// Like `compileToJarBundled` but threads `activeFeatures` / `declaredFeatures`
/// through `Lyric.Cfg.applyCfgErasure` before type-check (M-4; parity with the
/// MSIL bridge's `compileProjectToMsilWithFeatures`).  Items in the user package
/// annotated `@cfg(feature = "X")` where `X` is absent from `activeFeatures`
/// are erased; an annotation naming a feature absent from `declaredFeatures`
/// (when the declared set is non-empty) raises an `F0013` typo warning.
/// `depTemplateSrcs` is a list of source strings from path-dependency packages;
/// each is parsed and its `pub aspect` templates are collected into the weave
/// map so that `from`-instance aspects can resolve cross-package templates
/// (parity with the MSIL bridge's `depTemplatePkgs`).
pub func compileToJarBundledWithFeatures(
  source: in String,
  outputPath: in String,
  packageName: in String,
  stdlibSources: in List[String],
  activeFeatures: in List[String],
  declaredFeatures: in List[String],
  depTemplateSrcs: in List[String],
  defines: in List[String],
  packageVersion: in String,
  path: in String,
  contractsEnabled: in Bool = true,
): Bool {
  val noRestored: List[LoadedArtifact] = newList()
  val noFiles: List[String] = newList()
  compileToJarBundledWithRestored(
    source,
    outputPath,
    packageName,
    stdlibSources,
    activeFeatures,
    declaredFeatures,
    depTemplateSrcs,
    defines,
    packageVersion,
    noRestored,
    path,
    contractsEnabled
  )
}

/// Like `compileToJarBundledWithFeatures` but accepts a list of restored-
/// dependency `LoadedArtifact`s (#3094) — the JVM analog of the MSIL
/// bridge's `compileProjectToMsilWithRestored`.  Each restored artifact is loaded by the
/// caller (`Lyric.Emitter.emitProjectJvmInProcess`, via
/// `Lyric.RestoredPackages.loadRestoredPackageJvm`), takes its declarations from the
/// package interface its JAR embeds, and is registered into the
/// SAME cross-package signature/case/ctor registries a stdlib or sibling
/// project file feeds — see `compileProjectToJarBundledWithRestored` for
/// the registration design and why no codegen runs over it.
pub func compileToJarBundledWithRestored(
  source: in String,
  outputPath: in String,
  packageName: in String,
  stdlibSources: in List[String],
  activeFeatures: in List[String],
  declaredFeatures: in List[String],
  depTemplateSrcs: in List[String],
  defines: in List[String],
  packageVersion: in String,
  restoredArtifacts: in List[LoadedArtifact],
  path: in String,
  contractsEnabled: in Bool = true,
): Bool {
  val one: List[String] = newList()
  one.add(source)
  val onePaths: List[String] = newList()
  onePaths.add(path)
  val noDepPaths: List[String] = newList()
  compileProjectToJarBundledWithRestored(
    pipeOneFilePackages(one, onePaths),
    outputPath,
    packageName,
    stdlibSources,
    activeFeatures,
    declaredFeatures,
    pipeOneFilePackages(depTemplateSrcs, noDepPaths),
    defines,
    packageVersion,
    restoredArtifacts,
    noPackageFeatureSets(),
    newMap(),
    contractsEnabled
  )
}

// True when `file` declares at least one `config { }` block (bare, or a
// `config X from Template { }` materialisation — `Lyric.WireExpand` fully
// expands the latter into a plain `IConfig` item on the CONSUMING file
// before this bridge ever sees it, docs/58).  Used to force
// `Std.EnvironmentHost` into the bundle (#7594).
func fileImportsPackage(file: in SourceFile, pkg: in String): Bool {
  var i = 0
  while i < file.imports.count {
    if dottedPath(file.imports[i].path) == pkg {
      return true
    }
    i = i + 1
  }
  false
}

func fileHasConfigBlock(file: in SourceFile): Bool {
  var i = 0
  while i < file.items.count {
    match file.items[i].kind {
      case IConfig(_) -> return true
      case _ -> ()
    }
    i = i + 1
  }
  false
}

// A dependency template package's files assembled for collecting its
// templates (`Lyric.Pipeline.pipeParseDependencyPackage`): its file-level
// `@cfg` is decided by the features of the project package of the same name
// (a JVM dependency is one of the project's packages too), else the build's.
func parseJvmDepTemplate(
  dep: in PackageFiles,
  pkgs: in List[PackageFiles],
  pkgFeatures: in List[PackageFeatureSet],
  buildActive: in List[String],
): SourceFile {
  var active = buildActive
  var i = 0
  while i < pkgs.count and i < pkgFeatures.count {
    if dep.name.length > 0 and pkgs[i].name == dep.name {
      active = pkgFeatures[i].active
    }
    i = i + 1
  }
  pipeParseDependencyPackage(dep.name, dep.sources, dep.paths, "jvm", active)
}

// No per-package feature overrides: every package uses the build's features.
func noPackageFeatureSets(): List[PackageFeatureSet] {
  val none: List[PackageFeatureSet] = newList()
  none
}

// True when the file declares a top-level `func main` — the project entry
// package marker for multi-package JVM builds.
func fileHasTopLevelMain(file: in SourceFile): Bool {
  var i = 0
  while i < file.items.count {
    match file.items[i].kind {
      case IFunc(decl) -> {
        if decl.name == "main" {
          return true
        }
      }
      case _ -> ()
    }
    i = i + 1
  }
  false
}

/// Multi-package JVM project build (the manifest path, #2669 J6): compiles
/// every project package plus the transitive stdlib-import closure into one
/// runnable JAR, in process.  `pkgSrcs` carries one source per project
/// package (each a package of one file; a package of several files goes
/// through `compileProjectToJarBundledWithRestored`); the entry package is
/// the one declaring a top-level `func main` (first package when none does
/// — `lyric test` synthesises its
/// runner main into the test package).  Sibling packages ride the same
/// bundling machinery as stdlib packages — same registries, call-graph
/// reachability, middle end, and codegen — with two deliberate differences:
/// their parse / cfg / middle-end diagnostics are FATAL (they are the
/// user's own code, not advisory stdlib noise), and a codegen failure in
/// one is always a build error (never a J003 silent skip).
///
/// This retires the `--internal-project-build` subprocess hop for the JVM
/// target: the previous `emitProjectJvmViaSubprocess` path re-entered
/// `emitProject` in the child with the same multi-package request, which
/// re-spawned the subprocess — an unbounded process loop, masked only
/// because no multi-package JVM manifest build had been exercised
/// end-to-end before.
pub func compileProjectToJarBundledWithFeatures(
  pkgSrcs: in List[String],
  outputPath: in String,
  packageName: in String,
  stdlibSources: in List[String],
  activeFeatures: in List[String],
  declaredFeatures: in List[String],
  depTemplateSrcs: in List[String],
  defines: in List[String],
  packageVersion: in String,
  // On-disk source path for each entry of `pkgSrcs`, parallel by index
  // (docs/63 §9.7). "" means unknown (a synthetic/ad-hoc source). Used to
  // label diagnostics with the real file and to emit a JVM `SourceFile`
  // attribute for single-file packages.
  pkgPaths: in List[String],
): Bool {
  val noRestored: List[LoadedArtifact] = newList()
  val noDepPaths: List[String] = newList()
  compileProjectToJarBundledWithRestored(
    pipeOneFilePackages(pkgSrcs, pkgPaths),
    outputPath,
    packageName,
    stdlibSources,
    activeFeatures,
    declaredFeatures,
    pipeOneFilePackages(depTemplateSrcs, noDepPaths),
    defines,
    packageVersion,
    noRestored,
    noPackageFeatureSets(),
    newMap(),
    true
  )
}

/// A JVM project's packages through the passes before the type check, and
/// the packages they are checked against: the front of
/// `compileProjectToJarBundledWithRestored`, which `checkProjectTypesJvm`
/// runs too, so what the build rejects before codegen the check rejects
/// (#8311).
record JvmProjectFrontEnd {
  /// The package interfaces the restored dependencies embed, shared with the checks and builds of the project's packages.
  restoredIfaces: TirBuild.DepDefaults
  /// The restored dependencies with their `source` declarations built from their interfaces (`pipeInterfaceItems`).
  restoredArtifacts: List[LoadedArtifact]
  /// Every project package parsed, `@cfg`-erased, expanded, rewritten and
  /// alias-resolved, with `array[N, T]` spelled as a list
  /// (`arrayTypesAsLists`) for the registries.
  userFiles: List[SourceFile]
  /// The entry package: the first to declare `main` or a `@plugin` record.
  userFile: SourceFile
  userEntryPkgName: String
  /// Package name -> its on-disk path, for a package of one known file.
  pkgPathByName: Map[String, String]
  /// Package name -> its file paths by file id, for a package with a known
  /// path.
  pkgFilesByName: Map[String, List[String]]
  /// The packages of path dependencies compiled from source.
  depPkgNames: Map[String, Bool]
  /// Package name -> the package with `array[N, T]` kept an array, which the
  /// type checker reads.
  arrayTypedByPkg: Map[String, SourceFile]
  /// The type checker's scope: the entry package, the standard library,
  /// every sibling package and every restored dependency.
  importedPkgs: List[ImportedPackage]
  /// The standard-library files, then every sibling project package.
  stdlibFiles: List[SourceFile]
  /// Package name -> its file, for the import-closure walk.
  stdlibByPkg: Map[String, SourceFile]
  /// The JVM owners of the sibling project packages.
  projectOwners: Map[String, Bool]
  /// Every sibling project package that is not a path dependency's.
  siblingPackageNames: List[String]
  /// Package name -> its file as written and alias-resolved, before wire expansion: where the package's interface takes its
  /// aspect, wire and config templates from (format 15).
  templateFiles: Map[String, SourceFile]
}

// The project front end, its diagnostics sent to `sink`.  None after an error.
func jvmProjectFrontEnd(
  pkgs: in List[PackageFiles],
  stdlibSources: in List[String],
  activeFeatures: in List[String],
  declaredFeatures: in List[String],
  depTemplates: in List[PackageFiles],
  defines: in List[String],
  restoredArtifacts: in List[LoadedArtifact],
  pkgFeatures: in List[PackageFeatureSet],
  sink: in DiagSink,
): Option[JvmProjectFrontEnd] {
  if pkgs.count == 0 {
    jvmFrontEndError(sink, "", None, "JVM project build received no packages", "")
    return None
  }
  // Parse every project package (fatal diagnostics), then run the user
  // pre-passes on each: `@cfg` erasure, alias rewrite, `@stubbable`
  // synthesis, weave-import injection.  `injectWeaveImports` must run
  // before the transitive import-closure walk below so that an aspect
  // referencing `call.elapsed` (#1298) gets `Std.Time` bundled into the
  // JAR for the `monotonicNanos` calls the weave synthesises later in
  // `runMiddleEnd`.
  val userFiles: List[SourceFile] = newList()
  var mainIdx = 0
  var sawMain = false
  // Resolved `--define`s (docs/60), decoded once — hoisted out of the
  // per-package loop since it never varies (#5906). Populated for both
  // single-file and project JVM builds: `emitProjectJvmInProcess` threads
  // `req.defines` (merged beneath the well-known `version`) into this project
  // path, matching the single-file path (#5852).
  val jvmProjDefines = BD.decodeDefines(defines)
  // Package name -> on-disk path, keyed once every project package has
  // parsed far enough to know its own `package` declaration. Empty for a
  // package whose path is unknown (synthetic source) or that spans more
  // than one file — see `pkgFilesByName` for that case's attribution.
  val pkgPathByName: Map[String, String] = newMap()
  // Package name -> its file paths by file id, keyed the same way.
  val pkgFilesByName: Map[String, List[String]] = newMap()
  var psi = 0
  while psi < pkgs.count {
    val psiPkg = pkgs[psi]
    val psiPath = if psiPkg.sources.count == 1 and psiPkg.paths.count > 0 { psiPkg.paths[0] } else { "" }
    var psiKnown = false
    for pth in psiPkg.paths {
      if pth.length > 0 {
        psiKnown = true
      }
    }
    val psiActive = if psi < pkgFeatures.count { pkgFeatures[psi].active } else { activeFeatures }
    val psiDeclared = if psi < pkgFeatures.count { pkgFeatures[psi].declared } else { declaredFeatures }
    val uf = match pipeParsePackageTo(sink, pipeHeldPackageName(psiPkg.name, psiPkg.sources.count, psiPkg.nameFromManifest), psiPkg.sources, psiPkg.paths, "jvm", psiActive, psiDeclared, jvmProjDefines, pipePackageLabel(psiPkg.name, psiPkg.sources, psiPkg.paths)) {
      case Some(f) -> f
      case None -> return None
    }
    // A `@plugin` record's package gets its `main` from Lyric.PluginExpand,
    // which runs after this scan.
    if not sawMain and (fileHasTopLevelMain(uf) or PluginExpand.declaresPluginRecord(uf)) {
      mainIdx = psi
      sawMain = true
    }
    if psiKnown {
      val psiPkgName = dottedPath(uf.packageDecl.path)
      if psiPkgName.length > 0 {
        if psiPath.length > 0 and not pkgPathByName.containsKey(psiPkgName) {
          pkgPathByName.add(psiPkgName, psiPath)
        }
        if not pkgFilesByName.containsKey(psiPkgName) {
          pkgFilesByName.add(psiPkgName, psiPkg.paths)
        }
      }
    }
    userFiles.add(uf)
    psi = psi + 1
  }
  // Dot-named functions declared through an imported alias carry the
  // aliased type's name before anything indexes the packages (#8217).
  val canonicalUser = canonicalAliasDotNamedAll(userFiles)
  var cui = 0
  while cui < canonicalUser.count {
    userFiles[cui] = canonicalUser[cui]
    cui = cui + 1
  }
  // B0020 (D1460): packages of the project that import each other are an error, before any package is checked.
  if not pipeCheckPackageCycles(sink, userFiles) {
    return None
  }

  // docs/58 (D121): collect wire/config templates across every project
  // package and path-dependency source package, then expand each project
  // file before anything downstream indexes it — parity with the MSIL
  // bridge's project path.  Expansion runs BEFORE the alias/stubbable
  // rewrites so an include alias's qualified access (`Core.router`) is
  // consumed by the expander rather than collapsed by the import-alias
  // rewriter when the alias name matches an imported package's last
  // segment; the standard rewrite chain is applied to the expanded file.
  // #6505: collect from ALIAS-REWRITTEN copies (collection-only; the
  // rewritten file is discarded — see the MSIL bridge's note) so template bodies'
  // references through the SOURCE file's import aliases splice into
  // consumers fully qualified — see the MSIL bridge's matching comment
  // (rewriteWireDecl's #6316 include-alias exclusion makes this safe
  // against the expansion-first ordering concern).  The files EXPANDED
  // below stay the un-rewritten originals.
  val weWires: Map[String, WireExpand.CollectedWireTemplate] = newMap()
  val weConfigs: Map[String, WireExpand.CollectedConfigTemplate] = newMap()
  // D207: every source package, for cross-package plugin references.
  val plugins: Map[String, PluginExpand.PluginPackage] = newMap()
  val templateFiles: Map[String, SourceFile] = newMap()
  var wti = 0
  while wti < userFiles.count {
    PluginExpand.collectPluginPackage(userFiles[wti], plugins)
    val rewrittenForTemplates = Aliases.rewriteFile(userFiles[wti])
    if not templateFiles.containsKey(dottedPath(userFiles[wti].packageDecl.path)) {
      templateFiles.add(dottedPath(userFiles[wti].packageDecl.path), rewrittenForTemplates)
    }
    WireExpand.collectWireTemplates(
      rewrittenForTemplates.items,
      dottedPath(userFiles[wti].packageDecl.path),
      weWires,
      weConfigs
    )
    wti = wti + 1
  }
  // The packages of path dependencies compiled from source here: their
  // warnings were reported when each was built on its own.
  val depPkgNames: Map[String, Bool] = newMap()
  var wtd = 0
  while wtd < depTemplates.count {
    val wdtFile = parseJvmDepTemplate(depTemplates[wtd], pkgs, pkgFeatures, activeFeatures)
    PluginExpand.collectPluginPackage(wdtFile, plugins)
    val depName = dottedPath(wdtFile.packageDecl.path)
    if not depPkgNames.containsKey(depName) {
      depPkgNames.add(depName, true)
    }
    WireExpand.collectWireTemplates(
      Aliases.rewriteFile(wdtFile).items,
      dottedPath(wdtFile.packageDecl.path),
      weWires,
      weConfigs
    )
    wtd = wtd + 1
  }
  // The restored dependencies' interfaces, shared with the checks and builds below.
  val restoredIfaces = pipeNewDepDefaults()
  registerRestoredInterfacesJvm(restoredIfaces, restoredArtifacts)
  // Templates of restored libraries, from their interfaces (format 15).
  for t in pipeRestoredTemplates(restoredIfaces) {
    val one: List[Item] = newList()
    one.add(t.item)
    WireExpand.collectWireTemplates(one, t.pkg, weWires, weConfigs)
  }
  val arrayTypedByPkg: Map[String, SourceFile] = newMap()
  // The project's packages as parsed, for the `pub` aliases each imports
  // (#8217): an imported alias is resolved like the package's own.
  val projectFilesForAliases: List[SourceFile] = newList()
  for pf in userFiles {
    projectFilesForAliases.add(pf)
  }
  var wei = 0
  while wei < userFiles.count {
    // #6824 item 3: label/attribute this package's wire/config-template and
    // impl-default-inheritance diagnostics exactly like its parse-phase
    // diagnostics already are (`pkgPathByName`/`pkgFilesByName`, resolved
    // per-package during the parse loop above) instead of the unconditional
    // `""`/empty this call used to hardcode.
    val weiPkgName = dottedPath(userFiles[wei].packageDecl.path)
    val weiPkgLabel = match mapGet(pkgPathByName, weiPkgName) { case Some(p) -> p; case None -> weiPkgName }
    val weiPkgFiles: List[String] = match mapGet(pkgFilesByName, weiPkgName) { case Some(o) -> o; case None -> newList() }
    val rewritten = match pipeExpandAndRewriteForTo(sink, "jvm", userFiles[wei], weWires, weConfigs, plugins, weiPkgLabel, weiPkgFiles) {
      case Some(f) -> f
      case None -> return None
    }
    // #6404: resolve every project package's `alias X = ...` references
    // before ANYTHING (type-check, signature/case/ctor registration below,
    // codegen) reads the file — see `resolveTypeAliases`'s comment.
    val resolvedUf = TAR.resolveAliasesInFile(TAR.projectAliasTargets(rewritten, projectFilesForAliases), rewritten)
    arrayTypedByPkg.add(dottedPath(resolvedUf.packageDecl.path), resolvedUf)
    userFiles[wei] = arrayTypesAsLists(resolvedUf)
    wei = wei + 1
  }
  val userFile = userFiles[mainIdx]
  match mainReturns2SlotType(userFile) {
    case Some(ty) -> {
      jvmFrontEndError(
        sink,
        match mapGet(pkgPathByName, dottedPath(userFile.packageDecl.path)) {
          case Some(p) -> p
          case None -> dottedPath(userFile.packageDecl.path)
        },
        mainDeclSpan(userFile),
        "`func main(): " + ty + "` is not supported on the JVM target",
        "use `func main(): Int` (exit code) or `func main(): Unit`"
      )
      return None
    }
    case None -> ()
  }

  // Parse every stdlib source once: collect its type items (for cross-package
  // type resolution) and index the whole file by dotted package name (for the
  // import-closure walk below).
  // Type items grouped by declaring package (see `compileToJar` for the
  // RegexError collision this scope-aware grouping fixes).
  val importedPkgs: List[ImportedPackage] = newList()
  // #6024: the entry package (`userFile`, `pkgs[0]`) must ALSO contribute
  // its own cross-package items here, exactly like every stdlib file (below)
  // and every non-entry sibling package (further below) already does.
  // Before this, a sibling package importing the entry package's types
  // — e.g. a manifest declaring `"Web" = "src/web.l"` first and
  // `"Web.Kernel.Runtime" = [...]` second, where the kernel imports `Web`
  // for `Request`/`Response`/`Router` (a legitimate same-manifest import
  // cycle: `Web` imports the kernel back for `serve`) — saw the entry
  // package's public types as entirely unknown (`error[T0014] unknown
  // qualified type 'Web.Request'`), even though every OTHER project package
  // resolves fine and the single-file bundled JVM build (which folds the
  // whole transitive import closure into one flat registry, entry package
  // included) handles the identical cycle correctly. `--target dotnet` was
  // unaffected: `Msil.Bridge`'s `perPackageImportedPackages` walks each
  // package's own transitive in-bundle closure from a full `inBundleItems`
  // map that always includes the entry package. This mirrors that by
  // seeding the entry package into the SAME flat `importedPkgs` list this
  // bridge already unions across every other package — sufficient here
  // because every package's `runMiddleEnd` call below consults the full
  // flat list, not a per-package reachability walk.
  val userEntryPkgName = dottedPath(userFile.packageDecl.path)
  val userEntryItems: List[Item] = newList()
  // The type checker of every other package reads these items, so they keep
  // `array[N, T]` spelled as an array (`arrayTypesAsLists`).
  val userEntryArrayTyped = arrayTypedOrSelf(arrayTypedByPkg, userFile)
  var uei = 0
  while uei < userEntryArrayTyped.items.count {
    // #6580: the entry package is the user's own project, so an `internal`
    // item must be visible to sibling project packages too — see
    // `pipeIsCrossPackageItemProject`'s doc comment for why this differs
    // from the stdlib/restored-dependency loops below (still pub-only).
    if pipeIsCrossPackageItemProject(userEntryArrayTyped.items[uei]) {
      userEntryItems.add(userEntryArrayTyped.items[uei])
    }
    uei = uei + 1
  }
  // The project packages' entries in `importedPkgs` and their files: an importer sees what a package's
  // derives generate, so these entries' items are rebuilt from the derive-expanded files below.
  val projectEntryIdx: List[Int] = newList()
  val projectEntryFiles: List[SourceFile] = newList()
  projectEntryIdx.add(importedPkgs.count)
  projectEntryFiles.add(userEntryArrayTyped)
  importedPkgs.add(
    ImportedPackage(
      name = userEntryPkgName,
      items = userEntryItems,
      imports = collectImportNames(userFile.imports),
      wholeImports = collectWholeImportNames(userFile.imports),
      importDecls = userFile.imports,
      reexports = collectReexportNames(userFile.imports)
    )
  )
  val stdlibFiles: List[SourceFile] = newList()
  val stdlibByPkg: Map[String, SourceFile] = newMap()
  var si = 0
  while si < stdlibSources.count {
    val pr = parse(stdlibSources[si])
    // Invariant construction checkers (#7222): the compiled stdlib carries
    // them, so code built against these sources must see them as well.
    val prInv = synthesizeInvariantCheckers(pr.file)
    // Stdlib parse diagnostics are advisory and never gate the bundle (only the
    // user file's parse and the per-package codegen are fatal).  Echoing them
    // here leaked self-hosted-parser-gap noise (e.g. `spawn`/`var` keyword
    // P0051s from std/process.l) onto every successful JVM build's output;
    // suppress it so a clean build stays clean.
    //
    // EXCEPTION (#5550): a P0051 ("reserved keyword used as a name") is never
    // a self-hosted-parser-gap false positive — see `reservedKeywordDiags`.
    // Left advisory, it silently hands codegen a malformed AST (a synthetic
    // "<error>" identifier) that later panics with an unrelated-looking
    // internal message (e.g. "unsupported assignment-target expression
    // shape") instead of naming the real cause.  Promote it to a fatal build
    // error here so a reserved-keyword-as-identifier bug in a bundled stdlib
    // source produces the exact same diagnostic a user file would get,
    // regardless of which package declares the file.
    val reservedDiags = reservedKeywordDiags(pr.diagnostics)
    if reservedDiags.count > 0 {
      val stdPkgLabel = dottedPath(prInv.packageDecl.path)
      val noStdFiles: List[String] = newList()
      val _ = pipeGateTo(sink, stdPkgLabel, noStdFiles, reservedDiags)
      return None
    }
    //
    // The alias rewrite must run here — before registry collection, the
    // call-graph walk, and codegen all consume the file — so that a
    // stdlib package calling its kernel through an aliased import
    // (`import Std.CharHost as Host` → `Host.hostIsLetter(c)`) resolves
    // like an unaliased call.  Without it every such call fell through
    // to the instance-FFI guess and the whole package was silently
    // J003-skipped (Std.Char and Std.Parse — and with them every JVM
    // consumer of char classification and string→number parsing).
    val prFile = Aliases.rewriteFile(prInv)
    val pkgItems: List[Item] = newList()
    var ii = 0
    while ii < prFile.items.count {
      if pipeIsCrossPackageItemProject(prFile.items[ii]) {
        pkgItems.add(prFile.items[ii])
      }
      ii = ii + 1
    }
    val pn = dottedPath(prFile.packageDecl.path)
    // The standard library building itself: the entry package is in scope already, from its own file.  A second package of
    // that name hides its declarations from the checker, which leaves a call on one of its interfaces unresolved (I0002, #10278).
    if pn == userEntryPkgName {
      si = si + 1
      continue
    }
    importedPkgs.add(
      ImportedPackage(
        name = pn,
        stdlib = true,
        items = pkgItems,
        imports = collectImportNames(prFile.imports),
        wholeImports = collectWholeImportNames(prFile.imports),
        importDecls = prFile.imports,
        reexports = collectReexportNames(prFile.imports)
      )
    )
    stdlibFiles.add(prFile)
    if pn.length > 0 {
      // #5932: a package can be assembled from MORE THAN ONE bundled source
      // file — e.g. a top-level `lyric-stdlib/std/<pkg>.l` (always loaded)
      // plus an additive `lyric-stdlib/std/_kernel_jvm/<other>.l` declaring
      // the SAME `package` (loaded only for `--target jvm`, additively,
      // since its basename doesn't collide with anything under `_kernel/`).
      // `stdlibByPkg` feeds BOTH the transitive-import worklist walk and the
      // per-package codegen loop below (`toBundle`) — whichever file used to
      // "win" this map entry was the ONLY one actually codegen'd into the
      // bundle; the other file's functions type-checked fine (their
      // declarations still reached `importedPkgs` above) but were silently
      // absent from the emitted class, so any caller — including a
      // pre-existing call inside the WINNING file itself — hit
      // `NoSuchMethodError` at runtime for whichever file lost the race.
      // Merge every same-package file's items/imports into ONE `SourceFile`
      // so the reachability walk and codegen both see the package's full,
      // combined surface.
      match mapGet(stdlibByPkg, pn) {
        case Some(existing) -> {
          val mergedItems: List[Item] = newList()
          var mii = 0
          while mii < existing.items.count {
            mergedItems.add(existing.items[mii])
            mii = mii + 1
          }
          var mij = 0
          while mij < prFile.items.count {
            mergedItems.add(prFile.items[mij])
            mij = mij + 1
          }
          val mergedImports: List[ImportDecl] = newList()
          var mik = 0
          while mik < existing.imports.count {
            mergedImports.add(existing.imports[mik])
            mik = mik + 1
          }
          var mil = 0
          while mil < prFile.imports.count {
            mergedImports.add(prFile.imports[mil])
            mil = mil + 1
          }
          val merged = SourceFile(
            moduleDoc = existing.moduleDoc,
            files = existing.files,
            fileAnnotations = existing.fileAnnotations,
            packageDecl = existing.packageDecl,
            imports = mergedImports,
            items = mergedItems,
            span = existing.span
          )
          stdlibByPkg.remove(pn)
          stdlibByPkg.add(pn, merged)
        }
        case None -> stdlibByPkg.add(pn, prFile)
      }
    }
    si = si + 1
  }

  // Sibling project packages join the same bundle structures as stdlib
  // files: the import-closure walk resolves `import <Sibling>` through
  // `stdlibByPkg`, and every downstream loop (extern seeds, registries,
  // generic-func collection, aspect templates, per-package codegen)
  // iterates `stdlibFiles`.  `projectOwners` marks their JVM owners so the
  // bundle loop treats them as the user's own code: middle-end diagnostics
  // and codegen failures are always fatal (never the stdlib J003 skip),
  // and their type-check advisories are echoed.
  val projectOwners: Map[String, Bool] = newMap()
  // Every sibling project package, dotted: all of them are built, not only
  // those the entry package's imports reach (#8357).
  val siblingPackageNames: List[String] = newList()
  // The loaded stdlib sources alone: the loop below adds the siblings to `stdlibByPkg`.
  val loadedStdlibNames: Map[String, Bool] = newMap()
  for f in stdlibFiles {
    val name = dottedPath(f.packageDecl.path)
    if not loadedStdlibNames.containsKey(name) {
      loadedStdlibNames.add(name, true)
    }
  }
  var svi = 0
  while svi < userFiles.count {
    if svi != mainIdx {
      val sf = userFiles[svi]
      val sfArrayTyped = arrayTypedOrSelf(arrayTypedByPkg, sf)
      val spn = dottedPath(sf.packageDecl.path)
      // As for the entry package: a sibling whose stdlib source is loaded is in scope from that source, which is the one the
      // target uses (a `_kernel_jvm/` twin wins over the manifest's `_kernel/` file).  It is still part of the build and the
      // project's own.
      if loadedStdlibNames.containsKey(spn) {
        projectOwners.add(pkgJvmOwner(sf.packageDecl.path), true)
        // As below: a path dependency is not this project's to build whole.
        if not depPkgNames.containsKey(spn) {
          siblingPackageNames.add(spn)
        }
        svi = svi + 1
        continue
      }
      val sItems: List[Item] = newList()
      var sii = 0
      while sii < sfArrayTyped.items.count {
        // #6580: a sibling PROJECT package (not stdlib/restored), so
        // `internal` items must be visible too.
        if pipeIsCrossPackageItemProject(sfArrayTyped.items[sii]) {
          sItems.add(sfArrayTyped.items[sii])
        }
        sii = sii + 1
      }
      projectEntryIdx.add(importedPkgs.count)
      projectEntryFiles.add(sfArrayTyped)
      importedPkgs.add(
        ImportedPackage(
          name = spn,
          items = sItems,
          imports = collectImportNames(sf.imports),
          wholeImports = collectWholeImportNames(sf.imports),
          importDecls = sf.imports,
          reexports = collectReexportNames(sf.imports)
        )
      )
      stdlibFiles.add(sf)
      if spn.length > 0 {
        stdlibByPkg.add(spn, sf)
      }
      projectOwners.add(pkgJvmOwner(sf.packageDecl.path), true)
      // A path dependency compiled from source rides in as a sibling too; it
      // stays reachability-driven, as before (its dotnet-only or Maven-backed
      // packages are not this project's to build).
      if not depPkgNames.containsKey(spn) {
        siblingPackageNames.add(spn)
      }
    }
    svi = svi + 1
  }

  // Restored dependencies (#3094) join the scope too, after every source
  // package, so the type checker resolves `import <RestoredPkg>`.
  // A restored dependency's declarations are read from the package interface its JAR embeds (docs/70 phase 5c, D1565).
  // The extern types a restored package names are declared by the standard library's source (the packages loaded so
  // far) or by an interface registered above, which records its own extern types' declared names.
  val restoredExternNames = pipeInterfaceExternNames(restoredIfaces, importedPkgs)
  // The code generator registers a restored package's declarations from its interface, as the checker reads them.
  val artifacts: List[LoadedArtifact] = newList()
  for a in restoredArtifacts {
    val names = pipeRestoredExternNames(
      restoredExternNames,
      a.packageName,
      a.source,
      a.imports,
      a.wholeImports,
      a.reexports
    )
    val declared = a.source.copy(items = pipeInterfaceItems(restoredIfaces, names, a.packageName))
    // The interface spells types as written; the registries take `array[N, T]` and `buffer[T]` as the lists they are (D167, D185).
    artifacts.add(a.copy(source = arrayTypesAsLists(declared)))
  }
  for synArt in artifacts {
    val rf = synArt.source
    importedPkgs.add(
      ImportedPackage(
        name = synArt.packageName,
        items = pipeCrossPackageItemsOf(rf.items),
        imports = pipeRestoredImportNames(rf, synArt.imports),
        wholeImports = pipeRestoredWholeImportNames(rf, synArt.wholeImports),
        selectedImports = pipeRestoredSelectedImportNames(rf, synArt.selectedImports),
        reexports = pipeRestoredReexportNames(rf, synArt.reexports)
      )
    )
  }
  // The derive inputs of a package's own compile: every registered package's items.
  val deriveImportsAll = flattenImportedItems(importedPkgs)
  var pdi = 0
  while pdi < projectEntryIdx.count {
    val ix = projectEntryIdx[pdi]
    importedPkgs[ix] = importedPkgs[ix].copy(items = pipeDerivedItemView(projectEntryFiles[pdi], deriveImportsAll))
    pdi = pdi + 1
  }
  Some(
    value = JvmProjectFrontEnd(
      restoredIfaces = restoredIfaces,
      restoredArtifacts = artifacts,
      templateFiles = templateFiles,
      userFiles = userFiles,
      userFile = userFile,
      userEntryPkgName = userEntryPkgName,
      pkgPathByName = pkgPathByName,
      pkgFilesByName = pkgFilesByName,
      depPkgNames = depPkgNames,
      arrayTypedByPkg = arrayTypedByPkg,
      importedPkgs = importedPkgs,
      stdlibFiles = stdlibFiles,
      stdlibByPkg = stdlibByPkg,
      projectOwners = projectOwners,
      siblingPackageNames = siblingPackageNames
    )
  )
}

// A JVM build's own report (`headline`, then `detail` lines, already
// formatted as `error[J00N]: ...` or `note[J003]: ...`): printed as before,
// or with `sink` collecting, one diagnostic of `severity` whose code is the
// headline's own.
func jvmBuildReport(sink: in DiagSink, severity: in DiagnosticSeverity, headline: in String, detail: in String): Unit {
  if sink.collect {
    val code = match Str.indexOf(headline, "]") {
      case Some(ci) -> match Str.indexOf(headline, "[") {
        case Some(oi) -> if ci > oi + 1 {
          headline.substring(oi + 1, ci - oi - 1)
        } else {
          "J002"
        }
        case None -> "J002"
      }
      case None -> "J002"
    }
    val d = Diagnostic(severity = severity, code = code, message = headline + detail, span = pointSpan(initialPosition()))
    sink.located.add(DiagUtil.LocatedDiagnostic(path = "", diagnostic = d))
  } else {
    Console.error(headline)
    if detail.length > 0 {
      Console.error(if detail.startsWith("\n") { detail.substring(1, detail.length - 1) } else { detail })
    }
  }
}

// A JVM front-end error with no diagnostic of its own: printed as the build
// has always printed it, or collected into `sink` at `span` (the start of the
// file when None) under `label`.
func jvmFrontEndError(
  sink: in DiagSink, label: in String, span: in Option[Span], message: in String, hint: in String
): Unit {
  if sink.collect {
    val text = if hint.length > 0 { message + " (" + hint + ")" } else { message }
    val at = match span { case Some(sp) -> sp; case None -> pointSpan(initialPosition()) }
    sink.located.add(DiagUtil.LocatedDiagnostic(path = label, diagnostic = errorDiagnostic("J001", text, at)))
  } else {
    Console.error("error[J001]: " + message)
    if hint.length > 0 {
      Console.error("  hint: " + hint)
    }
  }
}

// The span of `file`'s `func main`, if it declares one.
func mainDeclSpan(file: in SourceFile): Option[Span] {
  for it in file.items {
    match it.kind {
      case IFunc(decl) -> {
        if decl.name == "main" {
          return Some(value = it.span)
        }
      }
      case _ -> ()
    }
  }
  None
}

/// What a JVM build of a project rejects it for, up to and including the mode
/// check, without compiling anything (`lyric prove --target jvm`, #8311):
/// every diagnostic of the build's own front end (`jvmProjectFrontEnd`) and of
/// the passes up to the mode check (`pipeCheckFront`) on each package the
/// build type-checks as the program's (the entry package, then every project
/// package it bundles, `jvmBundleClosure`), with the options the build checks
/// it with, attributed to its file and never printed.  The arguments are
/// `compileProjectToJarBundledWithRestored`'s.  The bundled standard-library
/// packages are the compiler's, so they are not checked here.
pub func checkProjectTypesJvm(
  pkgs: in List[PackageFiles],
  stdlibSources: in List[String],
  activeFeatures: in List[String],
  declaredFeatures: in List[String],
  depTemplates: in List[PackageFiles],
  defines: in List[String],
  restoredArtifacts: in List[LoadedArtifact],
  pkgFeatures: in List[PackageFeatureSet],
  ioForbiddenByPkg: in Map[String, String],
  contractsEnabled: in Bool,
): List[DiagUtil.LocatedDiagnostic] {
  val located: List[DiagUtil.LocatedDiagnostic] = newList()
  val sink = collectDiagnostics(located)
  val fe = match jvmProjectFrontEnd(pkgs, stdlibSources, activeFeatures, declaredFeatures, depTemplates, defines, restoredArtifacts, pkgFeatures, sink) {
    case Some(f) -> f
    case None -> return located
  }
  val checked: List[SourceFile] = newList()
  checked.add(fe.userFile)
  for f in jvmBundleClosure(fe, fe.restoredArtifacts) {
    if fe.projectOwners.containsKey(pkgJvmOwner(f.packageDecl.path)) {
      checked.add(f)
    }
  }
  val checkIterIx = newJvmHostIterIndex(buildAutoFfiCtx())
  val checkDepDefaults = fe.restoredIfaces
  val checkedNames: Map[String, Bool] = newMap()
  for f in checked {
    checkedNames.add(dottedPath(f.packageDecl.path), true)
  }
  val checkedInOrder: List[SourceFile] = newList()
  for f in jvmProjectDependencyOrder(fe) {
    if checkedNames.containsKey(dottedPath(f.packageDecl.path)) {
      checkedInOrder.add(f)
    }
  }
  var entryPlaced = false
  for f in checkedInOrder {
    if dottedPath(f.packageDecl.path) == dottedPath(fe.userFile.packageDecl.path) {
      entryPlaced = true
    }
  }
  if not entryPlaced {
    checkedInOrder.add(fe.userFile)
  }
  for f in checkedInOrder {
    val name = dottedPath(f.packageDecl.path)
    val label = match mapGet(fe.pkgPathByName, name) { case Some(p) -> p; case None -> name }
    val files: List[String] = match mapGet(fe.pkgFilesByName, name) { case Some(o) -> o; case None -> newList() }
    val opts = jvmMiddleEndOptions(
      true,
      label,
      files,
      newList(),
      newMap(),
      newMap(),
      unwrapOr(mapGet(ioForbiddenByPkg, name), ""),
      contractsEnabled,
      fe.depPkgNames.containsKey(name),
      externIter = jvmIterResolver(checkIterIx),
      depDefaults = checkDepDefaults
    )
    val _ = pipeCheckFront(arrayTypedOrSelf(fe.arrayTypedByPkg, f), fe.importedPkgs, opts, sink)
  }
  located
}

// The packages bundled with the project, in the order they are built: the
// transitive import closure of the project's packages and restored
// dependencies over the standard library and the sibling packages.
func jvmBundleClosure(fe: in JvmProjectFrontEnd, restoredArtifacts: in List[LoadedArtifact]): List[SourceFile] {
  val toBundle: List[SourceFile] = newList()
  val seen: Map[String, Bool] = newMap()
  // The entry package is emitted on its own.  When it also has a stdlib source (the standard library building itself) and a
  // sibling imports it, bundling that source would write each of its classes a second time, and a JAR with two entries of one
  // name is rejected by the ZIP reader, so nothing could be read back from it (#10278).
  seen.add(dottedPath(fe.userFile.packageDecl.path), true)
  val worklist: List[String] = newList()
  var ui = 0
  while ui < fe.userFile.imports.count {
    worklist.add(dottedPath(fe.userFile.imports[ui].path))
    ui = ui + 1
  }
  // `Std.Core` (`Option`/`Result`) is an implicit prelude: code refers to it
  // without importing it (#6703), and compiler-synthesised code does too (a
  // range type's `tryFrom` builds a `Result`). A restored dependency's
  // classes ride in the JAR as well, so the packages it imports are bundled
  // even when the user never imports them. Without both, a consumer of such
  // a library failed at run time with NoClassDefFoundError: Std/Core/Result
  // (D-progress-968).
  if dottedPath(fe.userFile.packageDecl.path) != "Std.Core" {
    worklist.add("Std.Core")
  }
  // A manifest's packages are all part of the build, as on dotnet: one the
  // entry package does not import is still type-checked and emitted, so its
  // diagnostics are not lost (#8357).  A package that does not apply to this
  // target is excluded by its own file-level `@cfg(target = ...)`, which
  // leaves it empty here, never by an accident of reachability.
  for sibling in fe.siblingPackageNames {
    worklist.add(sibling)
  }
  // `Std.EnvironmentHost` (#7594): every `config { }` block's generated JVM
  // `<clinit>` reads `Std.EnvironmentHost.envOverlay` directly (mirroring
  // `Std.Environment.setVar`'s overlay lookup), whether or not the
  // declaring file itself imports `Std.Environment` — force it into the
  // bundle whenever ANY project package or restored dependency declares a
  // config block, or that `getstatic` dangles at runtime
  // (`NoClassDefFoundError`).
  var cbi = 0
  var anyConfigBlock = false
  while cbi < fe.userFiles.count {
    if fileHasConfigBlock(fe.userFiles[cbi]) {
      anyConfigBlock = true
    }
    cbi = cbi + 1
  }
  var cbri = 0
  while cbri < restoredArtifacts.count {
    if fileHasConfigBlock(restoredArtifacts[cbri].source) {
      anyConfigBlock = true
    }
    cbri = cbri + 1
  }
  if anyConfigBlock {
    worklist.add("Std.EnvironmentHost")
  }
  // `format1`-`format4` lower to `Std.String.formatArgs` (#7840), so a
  // build calling one bundles `Std.String` whether or not anything imports
  // it.  A bundled stdlib package that calls one is covered by the same
  // check in the closure walk below.
  var fmti = 0
  var anyFormatCall = false
  while fmti < fe.userFiles.count and not anyFormatCall {
    anyFormatCall = pipeUsesFormatBuiltin(fe.userFiles[fmti])
    fmti = fmti + 1
  }
  var fmtri = 0
  while fmtri < restoredArtifacts.count and not anyFormatCall {
    anyFormatCall = pipeUsesFormatBuiltin(restoredArtifacts[fmtri].source)
    fmtri = fmtri + 1
  }
  if anyFormatCall {
    worklist.add("Std.String")
  }
  var rwi = 0
  while rwi < restoredArtifacts.count {
    val raImports = restoredArtifacts[rwi].source.imports
    var rwj = 0
    while rwj < raImports.count {
      worklist.add(dottedPath(raImports[rwj].path))
      rwj = rwj + 1
    }
    rwi = rwi + 1
  }
  var wi = 0
  while wi < worklist.count {
    val pkg = worklist[wi]
    wi = wi + 1
    if not seen.containsKey(pkg) {
      seen.add(pkg, true)
      match mapGet(fe.stdlibByPkg, pkg) {
        case Some(f) -> {
          toBundle.add(f)
          var fi = 0
          while fi < f.imports.count {
            worklist.add(dottedPath(f.imports[fi].path))
            fi = fi + 1
          }
          if not seen.containsKey("Std.String") and not fileImportsPackage(f, "Std.String") and pipeUsesFormatBuiltin(f) {
            worklist.add("Std.String")
          }
        }
        case None -> ()
        // Genuinely unreached / unavailable: a builtin head (`Std.*`
        // resolved by the emitter, `Lyric.*` compiler packages) or a
        // package with no in-bundle source.  Nothing to bundle, so no
        // codegen runs for it and a failure can never be masked here.
        // This `None` arm is the only "skip" path; every package that
        // *does* have source is bundled and its codegen failure is fatal.
      }
    }
  }
  toBundle
}

/// The project packages' files, each after the project packages it imports (D443): the order in which
/// a package's interface is known to the packages that need it.
func jvmProjectDependencyOrder(fe: in JvmProjectFrontEnd): List[SourceFile] {
  val byName: Map[String, SourceFile] = newMap()
  for f in fe.userFiles {
    byName.add(dottedPath(f.packageDecl.path), f)
  }
  val ordered: List[SourceFile] = newList()
  val seen: Map[String, Bool] = newMap()
  for f in fe.userFiles {
    visitProjectDependencies(byName, seen, ordered, dottedPath(f.packageDecl.path))
  }
  ordered
}

func visitProjectDependencies(
  byName: in Map[String, SourceFile],
  seen: in Map[String, Bool],
  ordered: in List[SourceFile],
  name: in String,
): Unit {
  if seen.containsKey(name) {
    return
  }
  seen.add(name, true)
  match mapGet(byName, name) {
    case Some(f) -> {
      for imp in f.imports {
        visitProjectDependencies(byName, seen, ordered, dottedPath(imp.path))
      }
      ordered.add(f)
    }
    case None -> ()
  }
}

/// Like `compileProjectToJarBundledWithFeatures` but accepts a list of
/// restored-dependency `LoadedArtifact`s (#3094): the consumer's `import
/// <RestoredPkg>` resolves generic (and non-generic) records, unions, and
/// functions declared by a pre-compiled Lyric-JVM producer JAR — the JVM
/// counterpart of #1496 / D097's MSIL restored-generics fix.
///
/// Design (JVM's type-erasure model makes this substantially simpler than
/// the MSIL side, which needs arity-suffixed TypeRefs and VAR-form generic
/// metadata maps): each restored artifact's `SourceFile`, whose record/union/function
/// declarations are built from the producer's package interface, is fed through the SAME `collectFileSigsSeeded` /
/// `collectFileCasesExtern` / `collectFileCtors`
/// registration calls a stdlib or sibling project file gets — a generic
/// record/union's fields already erase to `Object` uniformly (JVM has no
/// reified generics to preserve), so no separate arity-suffixed class-name
/// bookkeeping is needed the way MSIL's `genericTypeArity` /
/// `genericCtorParams` / `fieldSigBytes` / `fieldVarIndices` maps require.
///
/// Critically, a restored artifact's file is registered into `registry` /
/// `caseReg` / `ctorReg` but is deliberately NEVER added to
/// `stdlibFiles` / `stdlibByPkg` / `toBundle`: its bytecode already exists in
/// the producer JAR, so codegen must never re-emit (and thus duplicate) it —
/// only its call-site SIGNATURES need to be known here.  The producer JAR's
/// own path is threaded onto the consumer's manifest `Class-Path:` (the same
/// mechanism `autoFfi.jarPaths` already uses for Maven/non-JDK JARs) so the
/// JVM classloader can actually find those classes at runtime.
pub func compileProjectToJarBundledWithRestored(
  // The project's packages, each as its files (docs/19 §4): every
  // diagnostic names the file it is in, through the package's `paths`
  // (docs/63 §9.7), and a package of one known file gets a JVM
  // `SourceFile` attribute.
  pkgs: in List[PackageFiles],
  outputPath: in String,
  packageName: in String,
  stdlibSources: in List[String],
  activeFeatures: in List[String],
  declaredFeatures: in List[String],
  // The path dependencies' packages whose templates the build reads.
  depTemplates: in List[PackageFiles],
  defines: in List[String],
  packageVersion: in String,
  restoredArtifacts: in List[LoadedArtifact],
  // The `@cfg` features each package is erased with, parallel to `pkgs`
  // by index; a package past the end uses `activeFeatures` /
  // `declaredFeatures` (see `PackageFeatureSet`).
  pkgFeatures: in List[PackageFeatureSet],
  // Package name -> why it may not do I/O under the manifest's `[layers]`
  // (D149); packages absent from the map may.  See
  // `MiddleEndOptions.ioForbiddenReason`.
  ioForbiddenByPkg: in Map[String, String],
  contractsEnabled: in Bool = true,
  // Where the build's diagnostics go: printed, or collected for a caller
  // that decides what to show (`Lyric.Emitter.emitProjectCollecting`, #8667).
  sink: in DiagSink = printDiagnostics(),
  // Package name -> the proofs `lyric build --prove` holds for it (docs/70 §10.3, D1187), recorded in its
  // interface; packages absent from the map record none.
  proofsByPkg: in Map[String, PackageProofs] = newMap(),
): Bool {
  val fe = match jvmProjectFrontEnd(pkgs, stdlibSources, activeFeatures, declaredFeatures, depTemplates, defines, restoredArtifacts, pkgFeatures, sink) {
    case Some(f) -> f
    case None -> return false
  }
  val projArtifacts = fe.restoredArtifacts
  val userFiles = fe.userFiles
  val userFile = fe.userFile
  val userEntryPkgName = fe.userEntryPkgName
  val pkgPathByName = fe.pkgPathByName
  val pkgFilesByName = fe.pkgFilesByName
  val depPkgNames = fe.depPkgNames
  val arrayTypedByPkg = fe.arrayTypedByPkg
  val importedPkgs = fe.importedPkgs
  val stdlibFiles = fe.stdlibFiles
  val projectOwners = fe.projectOwners
  // One store for the whole build: the interfaces of the restored JARs now, and of each package as
  // it is built (D482), so a call that leaves out another package's defaulted argument can take it.
  val projDepDefaults = fe.restoredIfaces
  setRestoredJvmLinks(projDepDefaults.ifaces)

  // Extern-type map per parsed package (parallel lists), so signatures and
  // descriptors written against an imported extern type resolve through
  // `externSeedForFile` (e.g. `Std.Time`'s `Instant` from `Std.TimeHost`).
  //
  // `pkgImportNames` records each package's OWN import list alongside it
  // (#7357): `externSeedForFile`'s bare-key visibility check needs the
  // TRANSITIVE closure of a consumer's imports, not just its own direct
  // ones — a file that writes `import Std.Time` (never `import
  // Std.TimeHost`, the package that actually declares `extern type Instant
  // = "java.time.Instant"`) or `import Std.Json` (never `import
  // Std.JsonHost`, which declares the plain record `JsonElement` re-exported
  // through it) has no DIRECT import naming the declaring package, so the
  // bare name resolved to neither `externTypes` nor `ctx.ctors`'s
  // owner-scoped tier — falling through to the "declared in my own package"
  // guess (`<consumer pkg>/Instant` / `<consumer pkg>/JsonElement`), a
  // nonexistent class (`NoClassDefFoundError` at class-load, hit by a plain
  // function parameter, a lambda parameter, or a `Lyric.Mono`-specialised
  // generic function's substituted parameter type — see
  // `transitiveWantedPkgs`).
  val extPkgNames: List[String] = newList()
  val extPkgMaps: List[Map[String, String]] = newList()
  val pkgImportNames: Map[String, List[String]] = newMap()
  extPkgNames.add(dottedPath(userFile.packageDecl.path))
  val userExtMap = collectExternTypesFromFile(userFile)
  // Also expose each package's non-generic declared Lyric types (dotted
  // FQNs, same value format) so importing files' descriptors name the real
  // class — extern declarations win on name collision (registered first).
  collectFileDeclaredTypeFqns(userFile, userExtMap)
  extPkgMaps.add(userExtMap)
  pkgImportNames.add(dottedPath(userFile.packageDecl.path), collectImportNames(userFile.imports))
  var xi = 0
  while xi < stdlibFiles.count {
    val xpn = dottedPath(stdlibFiles[xi].packageDecl.path)
    extPkgNames.add(xpn)
    val xExtMap = collectExternTypesFromFile(stdlibFiles[xi])
    collectFileDeclaredTypeFqns(stdlibFiles[xi], xExtMap)
    extPkgMaps.add(xExtMap)
    if not pkgImportNames.containsKey(xpn) {
      pkgImportNames.add(xpn, collectImportNames(stdlibFiles[xi].imports))
    }
    xi = xi + 1
  }
  // #6668: a restored dependency (#3094) is a real OWNING package too — its
  // non-generic declared types (and any extern-type aliases its own kernel
  // declares) must join the SAME extPkgNames/extPkgMaps pair userFile and
  // every stdlib file feed above, BEFORE any `externSeedForFile` call runs
  // below.  Without this, a consumer function signature naming a restored
  // type (`func consume(x: RestoredPkg.SomeRecord)`) has no way to resolve
  // `SomeRecord`'s owning package: `externSeedForFile` finds no entry for
  // it in either the bare or `<pkg>.<name>`-qualified form, so the
  // descriptor falls back to the "declared in my own package" guess — a
  // wrong-owner descriptor that mismatches the producer JAR's real class at
  // the call boundary (`NoSuchMethodError` at runtime, never a build-time
  // failure).
  var rpi0 = 0
  while rpi0 < projArtifacts.count {
    val raFile = projArtifacts[rpi0].source
    val rapn = projArtifacts[rpi0].packageName
    extPkgNames.add(rapn)
    val raExtMap = collectExternTypesFromFile(raFile)
    collectFileDeclaredTypeFqns(raFile, raExtMap)
    // A dependency's source keeps no imports; the contract records them,
    // with their forms, for the origin-scope markers a specialised copy of
    // this package's generics resolves through (docs/01 §9.2, D141).
    val raArt = projArtifacts[rpi0]
    addRestoredImportMarkersJvm(
      raExtMap,
      pipeRestoredImportNames(raFile, raArt.imports),
      pipeRestoredWholeImportNames(raFile, raArt.wholeImports),
      raArt.selectedImports
    )
    extPkgMaps.add(raExtMap)
    if not pkgImportNames.containsKey(rapn) {
      pkgImportNames.add(rapn, pipeRestoredImportNames(raFile, raArt.imports))
    }
    rpi0 = rpi0 + 1
  }

  // A package that re-exports an imported extern type through an alias
  // (`Std.Random`'s `pub alias Random = Std.RandomHost.Random`) must expose
  // the alias name with the extern's Java class, or a third package naming
  // `Random` gets a descriptor for a nonexistent `<its own pkg>/Random`
  // class (NoClassDefFoundError at run time).  Aliases of aliases resolve
  // because every pass can see the previous pass's additions.
  var aliasPass = 0
  var aliasChanged = true
  while aliasChanged and aliasPass < 4 {
    aliasChanged = false
    var api = 0
    while api < extPkgNames.count {
      val apFile = if api == 0 {
        userFile
      } else if api - 1 < stdlibFiles.count {
        stdlibFiles[api - 1]
      } else {
        projArtifacts[api - 1 - stdlibFiles.count].source
      }
      if addReexportedExternAliases(apFile, extPkgMaps[api], extPkgNames, extPkgMaps) {
        aliasChanged = true
      }
      api = api + 1
    }
    aliasPass = aliasPass + 1
  }

  // #7503: `extPkgNames`/`extPkgMaps`/`pkgImportNames` are all final as of
  // here (the alias-reexport pass above only mutates VALUES inside the
  // existing `extPkgMaps` entries, never the parallel lists' lengths), so
  // `externSeedForFile`'s result for a given file's import list is stable
  // for the rest of this function — cache it (`externSeedForFileCached`)
  // instead of recomputing the same BFS per file up to six times.
  val externSeedCache: Map[String, Map[String, String]] = newMap()

  // #6929: collect every file's CONSTRUCTOR registrations first, across the
  // whole bundle (user + stdlib + restored), before any `collectFileSigsSeeded`
  // call — so `recordRetClassOfBundle`'s fallback (a function's return type
  // is a generic record declared in a DIFFERENT file) always sees a fully
  // populated `ctorReg`, never a partial one from files visited earlier in a
  // single interleaved pass. `collectFileCtors` has no dependency on the
  // signature registry, so hoisting it here is a pure reordering, not a
  // behavior change for anything but the new fallback.
  val ctorReg: Map[String, String] = newMap()
  collectFileCtors(userFile, ctorReg)
  var ctorRi = 0
  while ctorRi < stdlibFiles.count {
    collectFileCtors(stdlibFiles[ctorRi], ctorReg)
    ctorRi = ctorRi + 1
  }
  var ctorRai = 0
  while ctorRai < projArtifacts.count {
    collectFileCtors(projArtifacts[ctorRai].source, ctorReg)
    ctorRai = ctorRai + 1
  }

  // Build the cross-package call registry across the user file and *every*
  // stdlib file (resolution is cheap and harmless for packages we don't bundle).
  val registry: Map[String, JvmFuncSig] = newMap()
  collectFileSigsSeeded(
    userFile,
    registry,
    externSeedForFileCached(userFile, extPkgNames, extPkgMaps, pkgImportNames, externSeedCache),
    ctorReg
  )
  val caseReg: Map[String, List[JvmCaseField]] = newMap()
  // Field types resolve through own + imported extern types so a field like
  // `FileStat.modifiedAt: FileTime` registers the real JVM class.
  collectFileCasesExtern(
    userFile,
    caseReg,
    ownAwareExternTypes(
      userFile,
      externSeedForFileCached(userFile, extPkgNames, extPkgMaps, pkgImportNames, externSeedCache)
    )
  )
  var ri = 0
  while ri < stdlibFiles.count {
    collectFileSigsSeeded(
      stdlibFiles[ri],
      registry,
      externSeedForFileCached(stdlibFiles[ri], extPkgNames, extPkgMaps, pkgImportNames, externSeedCache),
      ctorReg
    )
    collectFileCasesExtern(
      stdlibFiles[ri],
      caseReg,
      ownAwareExternTypes(
        stdlibFiles[ri],
        externSeedForFileCached(stdlibFiles[ri], extPkgNames, extPkgMaps, pkgImportNames, externSeedCache)
      )
    )
    ri = ri + 1
  }

  // ── Restored-dependency registration (#3094) ──────────────────────────
  // See `compileProjectToJarBundledWithRestored`'s doc comment for the full
  // design.  Each restored artifact's source registers into the
  // same registries the stdlib loop above just populated, AND joins
  // `importedPkgs` so the TYPE CHECKER (not just codegen) resolves
  // `import <RestoredPkg>` — a plain codegen-only registration still left
  // every restored type/function an "unknown name"/"unknown type name" at
  // type-check, since `Lyric.TypeChecker.checkFile` resolves imports purely
  // from `importedPkgs`.  The producer JAR's own path (deduplicated) rides
  // the manifest `Class-Path:` below alongside `autoFfi.jarPaths`, since the
  // restored classes are never re-emitted into THIS jar's bytecode.
  val restoredJarPathsSeen: Map[String, Bool] = newMap()
  val restoredJarPaths: List[String] = newList()
  // The JARs shipped with this compiler among them, copied beside the output and named relative to it.
  val shippedJarPaths: List[String] = newList()
  var rai = 0
  while rai < projArtifacts.count {
    val synArt = projArtifacts[rai]
    // A dependency's source keeps no imports, so a bare type name in a
    // signature (`Uuid`, imported by the producer from `Std.Uuid`) would find
    // no extern seed and descriptors would name the producer package as its
    // owner (#8639).  The contract's import list stands in for them.
    val rf = withRestoredImports(synArt.source, pipeRestoredImportNames(synArt.source, synArt.imports))
    // #6668: seed through the SAME `extPkgNames`/`extPkgMaps` pair (now
    // including every restored artifact, registered above) that userFile
    // and every stdlib file use — an empty seed here left the restored
    // file's OWN signatures unable to resolve types from sibling restored
    // packages, extern kernels, or stdlib.
    collectFileSigsSeeded(
      rf,
      registry,
      externSeedForFileCached(rf, extPkgNames, extPkgMaps, pkgImportNames, externSeedCache),
      ctorReg
    )
    collectFileCasesExtern(
      rf,
      caseReg,
      ownAwareExternTypes(rf, externSeedForFileCached(rf, extPkgNames, extPkgMaps, pkgImportNames, externSeedCache))
    )
    if not restoredJarPathsSeen.containsKey(synArt.dllPath) {
      restoredJarPathsSeen.add(synArt.dllPath, true)
      if synArt.shipped {
        shippedJarPaths.add(synArt.dllPath)
      } else {
        restoredJarPaths.add(synArt.dllPath)
      }
    }
    rai = rai + 1
  }
  // After every restored package is registered: a head-only restored impl
  // of an interface another restored package declares copies that
  // interface's methods, whichever registered first (#8667).
  for synArt in projArtifacts {
    registerHeadOnlyImplsJvm(
      synArt.source,
      registry,
      externSeedForFileCached(synArt.source, extPkgNames, extPkgMaps, pkgImportNames, externSeedCache)
    )
  }

  // An impl of an interface another package declares has that interface's default
  // methods on its type, for the user's package and every source package of the
  // bundle (#9428); every file is registered by now.
  registerHeadOnlyImplsJvm(
    userFile,
    registry,
    externSeedForFileCached(userFile, extPkgNames, extPkgMaps, pkgImportNames, externSeedCache)
  )
  var hoi = 0
  while hoi < stdlibFiles.count {
    registerHeadOnlyImplsJvm(
      stdlibFiles[hoi],
      registry,
      externSeedForFileCached(stdlibFiles[hoi], extPkgNames, extPkgMaps, pkgImportNames, externSeedCache)
    )
    hoi = hoi + 1
  }

  // Transitive import closure: the stdlib packages whose bytecode must be
  // bundled because the user (directly or indirectly) imports them.
  val toBundle = jvmBundleClosure(fe, projArtifacts)

  // #7502: pre-register every bundled/sibling package's own derive-
  // synthesised dot-named signatures (`Point.fromJson`, `Point.equals`, …)
  // BEFORE the user's own package is codegen'd below — `codegenPackageInto`
  // for `userFile` (a few hundred lines down) runs strictly BEFORE the
  // `toBundle` compile loop that otherwise registers these (the loop this
  // very fix's sibling-package `collectDeriveFreeSigs` call lives in, at
  // the bottom of this function), so a CALL FROM the user's own entry
  // package into a sibling's `@generate`/`@derive` function — the exact
  // shape of a multi-package project calling a library's `T.fromJson(...)`
  // — still fell through to the erased auto-FFI guess without this. Plain
  // `Derives.deriveFile` (not the full `runMiddleEnd` pipeline) is enough
  // here: a synthesised dot-named function's declared signature comes
  // straight from its OWN record's field types, needing no cross-package
  // type-check context — only the LATER real compile (the `toBundle` loop)
  // needs the full pipeline, for the function BODY's bytecode. First-wins
  // registration (`collectDeriveFreeSigs`'s own `into.containsKey` guards)
  // makes running it again there, on the post-middle-end file, a no-op.
  var dpi = 0
  while dpi < toBundle.count {
    collectDeriveFreeSigs(
      Derives.deriveFile(toBundle[dpi]),
      registry,
      externSeedForFileCached(toBundle[dpi], extPkgNames, extPkgMaps, pkgImportNames, externSeedCache)
    )
    dpi = dpi + 1
  }

  // #7777: an unannotated module `val` with a non-literal initialiser has a
  // static-field type only the checker knows.  Check each bundled package that
  // declares one and register its values at the inferred (annotated) type, so
  // another package can read them without an annotation.  The declaring
  // package emits the field at the same type from its own middle-ended file.
  for vbf in toBundle {
    if fileHasInferredModuleVal(vbf) {
      registerCheckedModuleVals(
        pipeCheckedDefaults(vbf, importedPkgs),
        registry,
        externSeedForFileCached(vbf, extPkgNames, extPkgMaps, pkgImportNames, externSeedCache)
      )
    }
  }

  // ── Call-reachability fixpoint (J1 B-6, #2664) ──────────────────────────
  // Build a function-level call graph over the user package plus every bundled
  // package: each function's canonical key (`owner/name`) maps to the keys of
  // the functions it calls.  Mark every function in the *user* package as a
  // root (entry points — `main`, the synthesised `lyric test` runners) and
  // close the reachable set transitively.  A bundled package is "referenced"
  // iff at least one of its declared functions is reachable; only those are
  // fatal-on-codegen-failure.  This matches the JVM's lazy per-method linking:
  // a never-invoked sibling function (e.g. `Std.Hash.sha512OfFile` pulling in
  // `Std.FileHost` when only `sha512OfBytes` is called) does not make its
  // callee package "referenced".
  val callGraph: Map[String, List[String]] = newMap()
  val reachableFns: Map[String, Bool] = newMap()
  val fnWorklist: List[String] = newList()

  // User package: every top-level function is a root.  Aspect `around`
  // bodies are roots too: the call graph is built on the PRE-weave file,
  // but the weave inlines each advice body into user-package wrappers,
  // so its callees (e.g. the `Std.Time.monotonicNanos` calls the
  // `call.elapsed` instrumentation synthesises, #1298) execute from the
  // user package.  Without this, a stdlib package used only by woven
  // advice is bundled but never marked reachable, downgrading its
  // codegen failure to a silent skip and the build error to a runtime
  // NoClassDefFoundError.
  val userOwner = pkgJvmOwner(userFile.packageDecl.path)
  // Resolve bare call names through the SAME import-aware view of the
  // registry `codegenPackageInto` uses (`importAwareRegistry` above).
  // Otherwise a bare name two bundled packages both export (e.g.
  // `Std.Process` / `Std.ProcessCapture` both exporting `runCapture`,
  // #2535) can resolve to a different owner here than codegen resolves it
  // to, marking the wrong package "reachable" and shipping a JAR missing
  // the class actually invoked at runtime (#6767).
  val userRegistry = importAwareRegistry(
    userFile,
    registry,
    externSeedForFileCached(userFile, extPkgNames, extPkgMaps, pkgImportNames, externSeedCache)
  )
  var gi = 0
  while gi < userFile.items.count {
    match userFile.items[gi].kind {
      case IFunc(decl) -> {
        val selfKey = userOwner + "/" + decl.name
        if not callGraph.containsKey(selfKey) {
          callGraph.add(selfKey, collectFuncCallKeys(decl, userRegistry))
        }
        if not reachableFns.containsKey(selfKey) {
          reachableFns.add(selfKey, true)
          fnWorklist.add(selfKey)
        }
      }
      case IAspect(aspDecl) -> {
        match aspDecl.around {
          case Some(ar) -> {
            val adviceCallees: List[String] = newList()
            collectBlockNames(ar.body, adviceCallees, userRegistry)
            var aci = 0
            while aci < adviceCallees.count {
              val callee = adviceCallees[aci]
              if not reachableFns.containsKey(callee) {
                reachableFns.add(callee, true)
                fnWorklist.add(callee)
              }
              aci = aci + 1
            }
          }
          case None -> ()
        }
      }
      case _ -> ()
    }
    gi = gi + 1
  }
  // `call.elapsed` instrumentation calls `Std.Time.monotonicNanos` from
  // the woven wrappers; the synthesised calls don't exist in the
  // pre-weave advice bodies, so seed the root explicitly when any
  // aspect references the field (#1298).
  if Weaver.weaveNeedsStdTime(userFile) {
    val monoKey = "Std/Time/monotonicNanos"
    if registry.containsKey(monoKey) and not reachableFns.containsKey(monoKey) {
      reachableFns.add(monoKey, true)
      fnWorklist.add(monoKey)
    }
  }

  // Bundled packages: index their functions' outgoing calls (not roots).
  // Each package gets its OWN import-aware registry view (its own bare-name
  // resolution can differ from every other package's, and from the user
  // package's — same rationale as `userRegistry` above, #6767).
  var bgi = 0
  while bgi < toBundle.count {
    val bf = toBundle[bgi]
    val bOwner = pkgJvmOwner(bf.packageDecl.path)
    val bfRegistry = importAwareRegistry(
      bf,
      registry,
      externSeedForFileCached(bf, extPkgNames, extPkgMaps, pkgImportNames, externSeedCache)
    )
    var bii = 0
    while bii < bf.items.count {
      match bf.items[bii].kind {
        case IFunc(decl) -> {
          val selfKey = bOwner + "/" + decl.name
          if not callGraph.containsKey(selfKey) {
            callGraph.add(selfKey, collectFuncCallKeys(decl, bfRegistry))
          }
        }
        case _ -> ()
      }
      bii = bii + 1
    }
    bgi = bgi + 1
  }

  // Transitive closure over the call graph.
  var wfi = 0
  while wfi < fnWorklist.count {
    val cur = fnWorklist[wfi]
    wfi = wfi + 1
    match mapGet(callGraph, cur) {
      case Some(callees) -> {
        var ci = 0
        while ci < callees.count {
          val callee = callees[ci]
          if not reachableFns.containsKey(callee) {
            reachableFns.add(callee, true)
            fnWorklist.add(callee)
          }
          ci = ci + 1
        }
      }
      case None -> ()
    }
  }

  // A bundled package is referenced iff one of its functions is reachable.
  val referencedPkgs: Map[String, Bool] = newMap()
  var rpi = 0
  while rpi < toBundle.count {
    val rf = toBundle[rpi]
    val rOwner = pkgJvmOwner(rf.packageDecl.path)
    if not referencedPkgs.containsKey(rOwner) {
      var rii = 0
      var anyReachable = false
      while rii < rf.items.count {
        match rf.items[rii].kind {
          case IFunc(decl) -> {
            if reachableFns.containsKey(rOwner + "/" + decl.name) {
              anyReachable = true
            }
          }
          case _ -> ()
        }
        rii = rii + 1
      }
      if anyReachable {
        referencedPkgs.add(rOwner, true)
      }
    }
    rpi = rpi + 1
  }

  val autoFfi = buildAutoFfiCtx()
  val hostIterIx = newJvmHostIterIndex(autoFfi)
  val allClasses: List[BuiltClass] = newList()
  // Every PROJECT package's `Lyric.Contract.<Pkg>` JAR resource (#4994) —
  // stdlib/dependency packages merely bundled for their bytecode are NOT
  // included, matching `Msil.Bridge`'s `embedLyricContract` scope (only
  // `perPkgFiles`, the project's own packages, ever get a contract
  // resource). For a stdlib-as-project build (`lyric build --manifest
  // lyric-stdlib/lyric.toml --target jvm`) every stdlib package IS a
  // project package, so this is exactly what produces `Lyric.Stdlib.Jvm.jar`'s
  // embedded metadata.
  val contractEntryNames: List[String] = newList()
  val contractEntryDatas: List[List[Byte]] = newList()
  // Hoisted above the codegen loops (rather than computed once right before
  // `writeJarFromClasses` at the very end, as `compileToJar` does) because
  // the contract-building calls below need it too. Empty `packageVersion`
  // falls back to the legacy "0.1.0" default (matches `compileToJar`, #5834).
  val jarVersion = if packageVersion.length == 0 { "0.1.0" } else { packageVersion }

  // #6596: whole-build field-write lock-safety audit, across every in-bundle
  // package's PRE-weave source (`userFile` + `toBundle`) — matches the MSIL
  // bridge's `perPkgFiles` audit scope and V0015's own pre-weave mode-check
  // pass.  Must be computed before either `codegenPackageInto` call site
  // below so the unsafe-name set every package's `lowerRecord` consults is
  // fully populated first.  See `Lyric.ModeChecker.
  // computeFieldLockSafetyForBuild`'s doc comment for the full rationale,
  // including why a separately restored/precompiled dependency (not
  // source-visible here) is out of this pass's reach.
  val filesForAudit: List[SourceFile] = newList()
  filesForAudit.add(userFile)
  var afi = 0
  while afi < toBundle.count {
    filesForAudit.add(toBundle[afi])
    afi = afi + 1
  }
  val unsafeFieldLockNames: Map[String, Bool] = newMap()
  computeFieldLockSafetyForBuild(filesForAudit, unsafeFieldLockNames)

  // Stdlib pure-Lyric generic `pub func`s, fed to each package's monomorphizer
  // so cross-package generic calls (`mapGet`, `unwrapOr`, …) specialise into
  // this bundle instead of erasing their generic return (M-5; parity with the
  // MSIL bridge's `collectStdlibGenericFuncs`), plus the non-generic stdlib
  // `pub func`s for inference only (parity with the MSIL bridge's
  // `stdlibNonGenFuncs`, #5196/#5970 follow-up — see
  // `collectStdlibNonGenericFuncsJvm`'s doc comment). This is the shared
  // core every JVM build (single-file `emitJvmInProcess` and true
  // multi-package project builds) funnels through, so this is the one place
  // that must feed both lists.
  // A project package's generics come from its array-typed original: the list-typed copy has no `buffer[T]` left
  // in a signature, so a consumer's check of the specialisation could neither find the buffer operations of the
  // contract assertions the elaborator copied into the body nor lower them (#9571).
  val genericSourceFiles: List[SourceFile] = newList()
  for gf in stdlibFiles {
    genericSourceFiles.add(arrayTypedOrSelf(arrayTypedByPkg, gf))
  }
  val stdlibGenFuncs = collectStdlibGenericFuncsJvm(genericSourceFiles)
  val stdlibNonGenFuncs = collectStdlibNonGenericFuncsJvm(stdlibFiles)
  val allMonoFuncs: List[FunctionDecl] = newList()
  var sgfj = 0
  while sgfj < stdlibGenFuncs.count {
    allMonoFuncs.add(stdlibGenFuncs[sgfj])
    sgfj = sgfj + 1
  }
  // A restored dependency's generic `pub func` is never emitted into its
  // JAR (the library's own monomorphisation drops it), so a call from this
  // bundle specialises a copy of the contract's body here (#8089; parity
  // with `Msil.Bridge.collectRestoredGenericFuncs`, #1498).
  val restoredGenFuncs = collectRestoredGenericFuncsJvm(projArtifacts)
  var rgfj = 0
  while rgfj < restoredGenFuncs.count {
    allMonoFuncs.add(restoredGenFuncs[rgfj])
    rgfj = rgfj + 1
  }
  var sgfi = 0
  while sgfi < stdlibNonGenFuncs.count {
    allMonoFuncs.add(stdlibNonGenFuncs[sgfi])
    sgfi = sgfi + 1
  }
  // Inference-only union-case ctor decls and the `mapGet` intrinsic stub,
  // appended AFTER real functions so a real function always wins the
  // monomorphizer's first-wins name merge — matching
  // `Msil.Bridge.collectStdlibGenericFuncs`'s exact ordering (#7123).
  val stdlibUnionCtors = collectStdlibUnionCtorDeclsJvm(stdlibFiles)
  var sguc = 0
  while sguc < stdlibUnionCtors.count {
    allMonoFuncs.add(stdlibUnionCtors[sguc])
    sguc = sguc + 1
  }
  val stdlibInferenceOnlyFuncs = collectStdlibInferenceOnlyGenericFuncsJvm(stdlibFiles)
  var sgif = 0
  while sgif < stdlibInferenceOnlyFuncs.count {
    allMonoFuncs.add(stdlibInferenceOnlyFuncs[sgif])
    sgif = sgif + 1
  }

  // Collect cross-package aspect templates from every file in the bundle before
  // the weave loop so that from-instance aspects in any package can resolve
  // their template body (#3414; parity with the MSIL bridge).
  val allTemplates: Map[String, Weaver.CollectedTemplate] = newMap()
  Weaver.collectAspectTemplates(
    userFile.items,
    dottedPath(userFile.packageDecl.path),
    userFile.imports,
    allTemplates,
    perFileImports(userFile)
  )
  // #7497: which package declares each type name, for the A0047 row-type
  // check (docs/56) — built ONCE here (over the now-final `importedPkgs`,
  // which already carries the entry package, every stdlib file, every
  // sibling project package, and every restored artifact — a superset of
  // the MSIL project path's `baseImportedPkgs` (stdlib + restored only),
  // which is why that path must separately `typeOwnerIndexAddFile` its own
  // bundle packages and this one does not need to) and reused for every
  // per-package `runMiddleEnd` call below, instead of `pipeMiddleEnd`
  // rebuilding an identical index from `importedPkgs` on each call — see
  // `pipeMiddleEnd`'s doc comment (mirrors `Msil.Bridge`'s `weaveTypeIndex`).
  // The one thing `importedPkgs` does NOT carry that `Msil.Bridge` also
  // indexes: path-dependency template sources (`depTemplates`, below) —
  // added the same way MSIL adds its `depTemplatePkgs`.
  val weaveTypeIndex = pipeTypeOwnerIndex(importedPkgs)
  var ati = 0
  while ati < toBundle.count {
    val tf = toBundle[ati]
    Weaver.collectAspectTemplates(tf.items, dottedPath(tf.packageDecl.path), tf.imports, allTemplates, perFileImports(tf))
    ati = ati + 1
  }
  // Collect templates from path-dependency source files passed by the caller
  // (parity with the MSIL bridge's depTemplatePkgs loop).  For single-file
  // JVM builds (emitJvmInProcess) this list is empty; JVM project builds that
  // route through the self-hosted bridge will populate it when that path lands.
  var dti = 0
  while dti < depTemplates.count {
    val dtFile = parseJvmDepTemplate(depTemplates[dti], pkgs, pkgFeatures, activeFeatures)
    // #6351/#6504: collapse import aliases (explicit `as` and implicit
    // tail-segment) to full package FQNs before collecting, so template
    // bodies spliced into consumer packages resolve without the
    // dependency's own imports — parity with the MSIL bridge's
    // depTemplatePkgs loop and with every in-bundle file (rewritten via
    // `pipeExpandAndRewrite` before collection).
    val dtRewritten = Aliases.rewriteFile(dtFile)
    Weaver.collectAspectTemplates(
      dtRewritten.items,
      dottedPath(dtRewritten.packageDecl.path),
      dtRewritten.imports,
      allTemplates,
      perFileImports(dtRewritten)
    )
    // #7497: a path-dependency template's row-typed `args` (docs/56) can
    // reference a type declared only in the dependency's own package —
    // `importedPkgs` never carries a path dependency's source (it is not a
    // bundled stdlib/sibling/restored package), so without this the A0047
    // check sees that type as "unknown owner" instead of resolving it to
    // the dependency's package — parity with `Msil.Bridge`'s matching
    // `typeOwnerIndexAddFile(weaveTypeIndex, dtRewritten)` call.
    Weaver.typeOwnerIndexAddFile(weaveTypeIndex, dtRewritten)
    dti = dti + 1
  }
  // And the aspect templates restored libraries' interfaces carry (format 15).
  for t in pipeRestoredTemplates(projDepDefaults) {
    val one: List[Item] = newList()
    one.add(t.item)
    Weaver.collectAspectTemplates(one, t.pkg, t.imports, allTemplates, packageTypes = Some(value = t.localTypes))
  }

  // The entry package is built against the interfaces of the project packages it imports (the TIR gate, D347,
  // reads the defaults they declare), but it is checked before them (below), so their interfaces are not in
  // the shared store yet (D443).  Check each of them first, dependencies first, for the interface alone: its
  // diagnostics are reported by the real pass, not here.
  val preDiags: List[DiagUtil.LocatedDiagnostic] = newList()
  val preSink = collectDiagnostics(preDiags)
  for pf in jvmProjectDependencyOrder(fe) {
    val pname = dottedPath(pf.packageDecl.path)
    if pname != userEntryPkgName {
      val plabel = match mapGet(pkgPathByName, pname) { case Some(pp) -> pp; case None -> pname }
      val pfiles: List[String] = match mapGet(pkgFilesByName, pname) { case Some(o) -> o; case None -> newList() }
      val popts = jvmMiddleEndOptions(
        true,
        plabel,
        pfiles,
        newList(),
        newMap(),
        newMap(),
        unwrapOr(mapGet(ioForbiddenByPkg, pname), ""),
        contractsEnabled,
        true,
        preSink,
        externIter = jvmIterResolver(hostIterIx),
        depDefaults = projDepDefaults
      )
      val _ = pipeCheckFront(arrayTypedOrSelf(arrayTypedByPkg, pf), importedPkgs, popts, preSink)
    }
  }

  // The entry package's code is generated before any bundled package's middle
  // end runs, so the defaults it splices from a bundled package's functions
  // and records would still be the raw ones, without the conversions the
  // middle end adds (#7811).  Check and desugar each bundled package that
  // declares defaults now, and register the result.
  for bf in toBundle {
    if pipeFileDeclaresDefaults(bf) {
      refreshOwnDefaultsJvm(pipeCheckedDefaults(bf, importedPkgs), registry, caseReg)
    }
  }

  // User package first (its codegen failing is always fatal).  Its type-check
  // errors gate fatally (they are about the program the user actually wrote).
  // #6678: label the gate with the real on-disk path when known (the SAME
  // `pkgPathByName` lookup `userFileName` below already performs for the
  // `SourceFile` attribute), falling back to the package name otherwise —
  // parity with `Msil.Bridge`'s `pp.label` (#6643). Before this fix the
  // label was hardcoded `""` unconditionally, so a type-check-phase error
  // on the user package (e.g. T0020) printed with no file attribution at
  // all, even though `--target dotnet` on the identical file already named
  // the real path.
  val userPkgLabel = match mapGet(pkgPathByName, userEntryPkgName) { case Some(p) -> p; case None -> userEntryPkgName }
  val userPkgFiles: List[String] = match mapGet(pkgFilesByName, userEntryPkgName) {
    case Some(o) -> o
    case None -> newList()
  }
  // The type-checked, `.copy`-desugared user file: contract metadata takes
  // generic bodies from it (see `MiddleEndOptions.checkedSourceOut`).
  val userChecked: List[SourceFile] = newList()
  val userRecvClasses: Map[String, String] = newMap()
  val userCallArities: Map[String, Int] = newMap()
  val userCallees: Map[String, String] = newMap()
  val userRangeSubjects: Map[String, String] = newMap()
  val userIface: List[IfaceBuild.IfaceOutcome] = newList()
  val userGenerics: List[Item] = newList()
  val userTirOut: List[TirBuild.PackageBuild] = newList()
  val userTirCensus = TirLower.newTirCensus()
  val userTirInterner: List[DefPathInterner] = newList()
  userTirInterner.add(newDefPathInterner())
  val userMid = runMiddleEnd(
    arrayTypedOrSelf(arrayTypedByPkg, userFile),
    importedPkgs,
    allMonoFuncs,
    allTemplates,
    true,
    userPkgLabel,
    userPkgFiles,
    userChecked,
    userRecvClasses,
    userCallArities,
    Some(value = weaveTypeIndex),
    unwrapOr(mapGet(ioForbiddenByPkg, userEntryPkgName), ""),
    contractsEnabled,
    false,
    sink,
    jvmIterResolver(hostIterIx),
    userIface,
    true,
    calleesOut = userCallees,
    rangeSubjectsOut = userRangeSubjects,
    depDefaults = projDepDefaults,
    tirOut = userTirOut,
    tirInterner = userTirInterner,
    genericItemsOut = userGenerics,
    proofs = mapGet(proofsByPkg, userEntryPkgName),
    templateFile = mapGet(fe.templateFiles, dottedPath(userFile.packageDecl.path))
  )
  var userOk = false
  var uf = userFile
  match userMid {
    case Some(x) -> {
      uf = x
      userOk = true
    }
    case None -> ()
  }
  if not userOk {
    return false
  }
  val userTirName = if userTirOut.count > 0 { userTirOut[0].pkg.name } else { "" }
  // The package's generics carry its elaborated checks for the packages and the contract that specialise them
  // (D928, #9466).
  val userCheckedFile = if userChecked.count > 0 { userChecked[0] } else { userFile }
  val userElaborated: List[FunctionDecl] = newList()
  pipeAddElaboratedGenericFuncs(
    userCheckedFile,
    userGenerics,
    dottedPath(userFile.packageDecl.path),
    pipeOriginImportsOf(userFile.imports),
    userElaborated
  )
  pipeReplacePackageGenerics(allMonoFuncs, dottedPath(userFile.packageDecl.path), userElaborated)
  val (fContractName, fContractData) = contractZipEntry(
    pipeWithElaboratedGenerics(userCheckedFile, userGenerics),
    uf,
    dottedPath(uf.packageDecl.path),
    jarVersion
  )
  contractEntryNames.add(fContractName)
  contractEntryDatas.add(fContractData)
  // #6866, D-progress-941: this package's config-block annotation
  // metadata, alongside its contract.
  val (fAnnoName, fAnnoData) = annotationMetaZipEntry(userFile, dottedPath(uf.packageDecl.path))
  contractEntryNames.add(fAnnoName)
  contractEntryDatas.add(fAnnoData)
  val userIfaceProblems: List[Diagnostic] = newList()
  val userIfaceBytes = interfaceZipBytes(userIface, jarVersion, dottedPath(uf.packageDecl.path), userIfaceProblems)
  val userNoFiles: List[String] = newList()
  if pipeGateTo(sink, dottedPath(uf.packageDecl.path), userNoFiles, userIfaceProblems) {
    return false
  }
  match userIfaceBytes {
    case Some(ifData) -> {
      contractEntryNames.add(interfaceZipName(dottedPath(uf.packageDecl.path)))
      contractEntryDatas.add(ifData)
    }
    case None -> ()
  }

  // The project's packages' TIR, over one interner, in the order the middle ends ran; every package's unit is built once
  // all of them have (D990).
  val tirBuilds: List[TirBuild.PackageBuild] = newList()
  val tirCensuses: Map[String, TirLower.TirCensus] = newMap()
  val tirRangeSubjects: Map[String, Map[String, String]] = newMap()
  val tirArith: Map[String, Bool] = newMap()
  val tirReleaseElided: Map[String, Bool] = newMap()
  for pb in userTirOut {
    tirBuilds.add(pb)
    tirCensuses.add(pb.pkg.name, userTirCensus)
    tirRangeSubjects.add(pb.pkg.name, userRangeSubjects)
    tirArith.add(pb.pkg.name, not hasWrappingArith(userFile))
    tirReleaseElided.add(pb.pkg.name, releaseElides(userFile.fileAnnotations))
  }

  // For every bundled package, a codegen failure is **fatal** when the package
  // is call-reachable — i.e. the program actually invokes one of its functions
  // — because the resulting JAR would otherwise throw NoSuchMethodError at
  // runtime instead of failing the build.  The catch surfaces the panic's
  // message, which names the failing symbol / declaration / construct (e.g.
  // "Jvm.Codegen: EForall not supported in JVM codegen"), so the build points at
  // the exact lowering gap.  A package that is imported only for its types (or
  // dead-imported) and never called is *not* call-reachable: its bytecode is
  // never invoked, so a codegen failure for it is skipped silently.  Bundled
  // packages pass `reportTcAdvisories = false`: their advisory type-check noise
  // (the self-hosted checker lacks full builtin coverage) is suppressed so a
  // successful build does not print self-hosted-coverage-gap noise from
  // unrelated stdlib code.  Real errors still surface — referenced-package
  // codegen panics are echoed via the fatal J002 path below.
  // The middle end of every bundled package runs before any code is generated, so the TIR of the whole bundle can be built
  // over one interner (D990).  Signature registration and code generation, which depend on the signature registry, follow
  // in a second loop.
  val mids: List[BundledMid] = newList()
  var skippedCount = 0
  val skippedNames: List[String] = newList()
  var bi = 0
  while bi < toBundle.count {
    val f = toBundle[bi]
    val pkgName = dottedPath(f.packageDecl.path)
    // A sibling project package is the user's own code: its failures are
    // always fatal (reachable or not) and its type-check errors gate
    // fatally, unlike bundled stdlib files.
    val isProjectPkg = projectOwners.containsKey(pkgJvmOwner(f.packageDecl.path))
    val reachable = referencedPkgs.containsKey(pkgJvmOwner(f.packageDecl.path)) or isProjectPkg
    // #6678: prefer the real on-disk path over the bare package name for
    // this sibling project package's diagnostics gate too, and the same
    // "path when known, else name" fallback `Msil.Bridge` uses (#6610/#6643).
    val siblingPkgLabel = match mapGet(pkgPathByName, pkgName) { case Some(p) -> p; case None -> pkgName }
    val siblingPkgFiles: List[String] = match mapGet(pkgFilesByName, pkgName) {
      case Some(o) -> o
      case None -> newList()
    }
    val midOk = try {
      val siblingChecked: List[SourceFile] = newList()
      val siblingRecvClasses: Map[String, String] = newMap()
      val siblingCallArities: Map[String, Int] = newMap()
      val siblingCallees: Map[String, String] = newMap()
      val siblingRangeSubjects: Map[String, String] = newMap()
      val siblingIface: List[IfaceBuild.IfaceOutcome] = newList()
      val siblingGenerics: List[Item] = newList()
      val siblingTirOut: List[TirBuild.PackageBuild] = newList()
      val siblingTirCensus = TirLower.newTirCensus()
      // Stdlib contracts are always enabled (#7748);
      // stdlib authors' contracts run in all cases. Project packages respect
      // the manifest [contracts] enabled setting.
      val pkgContractsEnabled = if isProjectPkg { contractsEnabled } else { true }
      match runMiddleEnd(arrayTypedOrSelf(arrayTypedByPkg, f), importedPkgs, allMonoFuncs, allTemplates, true, siblingPkgLabel, siblingPkgFiles, siblingChecked, siblingRecvClasses, siblingCallArities, Some(value = weaveTypeIndex), if isProjectPkg { unwrapOr(mapGet(ioForbiddenByPkg, pkgName), "") } else { "" }, pkgContractsEnabled, depPkgNames.containsKey(pkgName) or not isProjectPkg, sink, jvmIterResolver(hostIterIx), siblingIface, isProjectPkg, calleesOut = siblingCallees, depDefaults = projDepDefaults, genericItemsOut = siblingGenerics, tirOut = siblingTirOut, tirInterner = userTirInterner, rangeSubjectsOut = siblingRangeSubjects, proofs = if isProjectPkg { mapGet(proofsByPkg, pkgName) } else { None }, templateFile = mapGet(fe.templateFiles, pkgName)) {
        case Some(ff) -> {
          // #4994: only the project's OWN packages get a contract resource —
          // a merely-referenced stdlib package (isProjectPkg == false) never
          // does, matching `Msil.Bridge`'s `embedLyricContract` scope.
          if isProjectPkg {
            val siblingCheckedFile = if siblingChecked.count > 0 { siblingChecked[0] } else { f }
            val siblingElaborated: List[FunctionDecl] = newList()
            pipeAddElaboratedGenericFuncs(
              siblingCheckedFile,
              siblingGenerics,
              pkgName,
              pipeOriginImportsOf(f.imports),
              siblingElaborated
            )
            pipeReplacePackageGenerics(allMonoFuncs, pkgName, siblingElaborated)
            val (ffContractName, ffContractData) = contractZipEntry(
              pipeWithElaboratedGenerics(siblingCheckedFile, siblingGenerics),
              ff,
              pkgName,
              jarVersion
            )
            contractEntryNames.add(ffContractName)
            contractEntryDatas.add(ffContractData)
            // #6866, D-progress-941: matches the per-package
            // `Lyric.Contract.<Pkg>` embedding above.
            val (ffAnnoName, ffAnnoData) = annotationMetaZipEntry(f, pkgName)
            contractEntryNames.add(ffAnnoName)
            contractEntryDatas.add(ffAnnoData)
            val siblingIfaceProblems: List[Diagnostic] = newList()
            val siblingIfaceBytes = interfaceZipBytes(siblingIface, jarVersion, pkgName, siblingIfaceProblems)
            val siblingNoFiles: List[String] = newList()
            if pipeGateTo(sink, pkgName, siblingNoFiles, siblingIfaceProblems) {
              return false
            }
            match siblingIfaceBytes {
              case Some(ifData) -> {
                contractEntryNames.add(interfaceZipName(pkgName))
                contractEntryDatas.add(ifData)
              }
              case None -> ()
            }
          }
          val tirName = if siblingTirOut.count > 0 { siblingTirOut[0].pkg.name } else { "" }
          for pb in siblingTirOut {
            tirBuilds.add(pb)
            tirCensuses.add(pb.pkg.name, siblingTirCensus)
            tirRangeSubjects.add(pb.pkg.name, siblingRangeSubjects)
            if isProjectPkg {
              tirArith.add(pb.pkg.name, not hasWrappingArith(f))
              tirReleaseElided.add(pb.pkg.name, releaseElides(f.fileAnnotations))
            }
          }
          mids.add(
            BundledMid(
              index = bi,
              file = ff,
              recvClasses = siblingRecvClasses,
              callArities = siblingCallArities,
              callees = siblingCallees,
              census = siblingTirCensus,
              tirName = tirName,
              reachable = reachable
            )
          )
          true
        }
        // A fatal middle-end diagnostic (already reported) aborts the build.
        // That includes a type error in a bundled stdlib package (#7976): the
        // bytecode is built from this source, so an ill-typed kernel must stop
        // the build as it does on `--target native` (#7933), reachable or not.
        case None -> false
      }
    } catch Bug as b {
      // Diagnostic code registry (J001-J003 are emitted directly in this file;
      // J004 lives in `codegen/05_stmts.l` (`lowerTryCatchExpr`) and J005 in
      // `codegen/04_calls.l` (`lowerAutoFfiConstructorCall`) — check both before
      // reusing the next number (#3322).
      if reachable {
        // A codegen panic already carrying its own `error[J00N]:` code (e.g.
        // J004/J005) is passed through untouched — re-prefixing it with J002
        // produced nested "error[J002]: error[J004]: ..." output (#3311).
        val failure = if b.message.startsWith("error[J0") {
          b.message
        } else {
          "error[J002]: JVM codegen failed for referenced package '" + pkgName + "': " + b.message
        }
        jvmBuildReport(
          sink,
          DiagError,
          failure,
          "  this package's functions are called by the program, so it must compile; " +
            "the failure above names the symbol or construct the JVM backend could not lower"
        )
        false
      } else {
        // Unreached package whose codegen failed: not a build error because its
        // bytecode is never invoked, but counted (with the package name and the
        // panic's own message) so the J003 note below names exactly what was
        // dropped and why instead of an anonymous count.
        //
        // Roll back whatever this package's signature registration
        // contributed to the bundle-wide registry/caseReg/ctorReg before it
        // panicked — otherwise a LATER bundled package could still resolve a
        // bare call into a class that was never written to the JAR, since
        // those registrations happened unconditionally above regardless of
        // whether codegen itself then succeeded (#6766).
        skippedCount = skippedCount + 1
        skippedNames.add(pkgName + " (" + b.message + ")")
        true
      }
    }
    if not midOk {
      return false
    }
    bi = bi + 1
  }

  val monoDiags: List[Diagnostic] = newList()
  val heldBack: List[HeldBack] = newList()
  val tirUnits: Map[String, TirLower.TirUnitInput] = if tirBuilds.count > 0 and userTirInterner.count > 0 {
    // The host types the program names by an alias: an instance of a generic at one is named by the alias (`keepFirst__JObj`).
    val externAliases: Map[String, String] = newMap()
    val aliasFiles: List[SourceFile] = newList()
    aliasFiles.add(userFile)
    for m in mids {
      aliasFiles.add(m.file)
    }
    for af in aliasFiles {
      for it in af.items {
        match it.kind {
          case IExternType(decl) -> {
            if isNone(decl.generics) and not externAliases.containsKey(decl.clrName) {
              externAliases.add(decl.clrName, decl.name)
            }
          }
          case _ -> ()
        }
      }
    }
    jvmBundleTirUnits(
      userTirInterner[0],
      tirBuilds,
      tirCensuses,
      tirArith,
      contractsEnabled,
      tirRangeSubjects,
      externAliases,
      tirReleaseElided,
      projDepDefaults,
      monoDiags,
      heldBack
    )
  } else {
    newMap()
  }
  if monoDiags.count > 0 {
    val monoFiles: List[String] = newList()
    val _ = pipeGateTo(sink, "", monoFiles, monoDiags)
    return false
  }

  // The user package first (its codegen failing is always fatal), registering the signatures its middle end synthesised.
  // Register sigs synthesised by `deriveFile` (inside `runMiddleEnd`) so
  // that call-site resolution in `codegenPackageInto` can find them.  The
  // `collectFileSigs(userFile, registry)` above ran on the pre-derive file
  // and therefore missed free functions like `Point.equals` / `Color.show`,
  // causing the call sites to fall through to the `invokevirtual Object`
  // guess — a NoSuchMethodError at runtime (#3139).
  // Use the narrow `collectDeriveFreeSigs` (only `.`-named items) rather
  // than the full `collectFileSigs` to avoid the stage-0 bootstrap
  // List[Option[Expr]] miscompile on paramDefaults.add().
  collectDeriveFreeSigs(
    uf,
    registry,
    externSeedForFileCached(uf, extPkgNames, extPkgMaps, pkgImportNames, externSeedCache)
  )
  // Register aspect-weave-synthesised targets / wrappers (`__aspect_*`)
  // from the post-weave file so the `proceed(args)` call resolves to the
  // real descriptor instead of the `(…)Object` guess (#3402, JVM analogue).
  collectAspectWovenSigs(
    uf,
    registry,
    externSeedForFileCached(uf, extPkgNames, extPkgMaps, pkgImportNames, externSeedCache)
  )
  // Register B'-mode shape-keyed specialised functions (`__lyric_bmode_*`,
  // docs/55) from the post-weave file so a per-match wrapper's call to the
  // shared specialised function resolves to the real descriptor (#4600).
  collectBModeWovenSigs(
    uf,
    registry,
    externSeedForFileCached(uf, extPkgNames, extPkgMaps, pkgImportNames, externSeedCache)
  )
  // Register monomorphizer-specialised copies (`mapKeys__String__Int`, …)
  // from the post-mono file so their call sites resolve to the real
  // descriptor (#3229; the #3676 map-iteration symptom).
  collectMonoSpecializedSigs(
    uf,
    registry,
    externSeedForFileCached(uf, extPkgNames, extPkgMaps, pkgImportNames, externSeedCache),
    ctorReg
  )
  // A protected type the middle end specialised per length (`Ring__V3`,
  // #8149) is absent from the pre-middle-end registry: register the
  // post-mono file's protected types so calls on them resolve.
  collectFileSigsSeeded(
    protectedTypesOnly(uf),
    registry,
    externSeedForFileCached(uf, extPkgNames, extPkgMaps, pkgImportNames, externSeedCache),
    ctorReg
  )
  collectProtectedSpecFuncSigs(
    uf,
    registry,
    externSeedForFileCached(uf, extPkgNames, extPkgMaps, pkgImportNames, externSeedCache),
    ctorReg
  )
  // Register weaver-synthesised record fields (`__LyricBModeCallContext`,
  // `__LyricBModeCfg_*`, `__LyricBModeArgs_*`, docs/55/56) from the
  // post-weave file: `caseReg` above was built from the pre-weave
  // `userFile`, so these types are absent and a `config.<field>` /
  // row-typed `args.<field>` read inside the shared specialised function
  // panics with "has no known field or member" (#4600).
  // `collectFileCasesExtern` first-wins-guards on `into.containsKey`, so
  // re-running it over the whole post-weave file is a safe additive scan.
  collectFileCasesExtern(
    uf,
    caseReg,
    externSeedForFileCached(uf, extPkgNames, extPkgMaps, pkgImportNames, externSeedCache)
  )
  // Register the SAME weaver-synthesised records as constructable types
  // (`new + invokespecial <init>` instead of the plain-function-call
  // guess) — `ctorReg` above was ALSO built from the pre-weave `userFile`
  // and misses `__LyricBModeCallContext(...)` construction at the B'-mode
  // call site, producing a NoSuchMethodError for a phantom static method
  // (#4600).  `collectFileCtors` first-wins-guards the same way.
  collectFileCtors(uf, ctorReg)
  val userFileName = match mapGet(pkgPathByName, dottedPath(uf.packageDecl.path)) { case Some(p) -> p; case None -> "" }
  codegenPackageInto(
    uf,
    registry,
    caseReg,
    ctorReg,
    autoFfi,
    allClasses,
    withRecvClasses(
      externSeedForFileCached(uf, extPkgNames, extPkgMaps, pkgImportNames, externSeedCache),
      userRecvClasses,
      userCallArities,
      userCallees
    ),
    userFileName,
    unsafeFieldLockNames,
    tirUnitOf(tirUnits, userTirName)
  )
  if TirLower.tirCensusRequested() {
    TirLower.reportCensus(userFileName, TirLower.tirCensusLines(userTirCensus))
  }

  // Every bundled package: its synthesised signatures, then its code.
  var mi = 0
  while mi < mids.count {
    val m = mids[mi]
    mi = mi + 1
    val f = toBundle[m.index]
    val ff = m.file
    val pkgName = dottedPath(f.packageDecl.path)
    val reachable = m.reachable
    // A codegen panic for a REACHABLE package is always fatal (see the catch
    // below) and aborts the whole build, so no rollback is ever needed for
    // it - only take the snapshot for an unreached package, where a panic
    // gets silently J003-skipped and must not leave this package's
    // signatures/cases/ctors behind for a later package to resolve into
    // (#6766).
    var registryBefore: Map[String, Bool] = newMap()
    var caseRegBefore: Map[String, Bool] = newMap()
    var ctorRegBefore: Map[String, Bool] = newMap()
    if not reachable {
      registryBefore = snapshotKeySet(registry)
      caseRegBefore = snapshotKeySet(caseReg)
      ctorRegBefore = snapshotKeySet(ctorReg)
    }
    val ok = try {
      // #7502: register THIS bundled/sibling package's own
      // derive-synthesised free functions (`Point.fromJson`, `Point.
      // equals`, …) too — `collectFileSigsSeeded` ran earlier on the
      // PRE-derive `toBundle[bi]` source and therefore missed them
      // (same #3139 rationale `collectDeriveFreeSigs`'s call for the
      // user's own file, above, documents), so a call from a DIFFERENT
      // package to one of this package's `@derive`/`@generate`
      // functions fell through to the erased `(…)Object` auto-FFI
      // guess (`auto-FFI: class '<pkg>.<Type>' not found`) instead of
      // resolving through the registered static call.
      collectDeriveFreeSigs(
        ff,
        registry,
        externSeedForFileCached(ff, extPkgNames, extPkgMaps, pkgImportNames, externSeedCache)
      )
      collectAspectWovenSigs(
        ff,
        registry,
        externSeedForFileCached(ff, extPkgNames, extPkgMaps, pkgImportNames, externSeedCache)
      )
      collectBModeWovenSigs(
        ff,
        registry,
        externSeedForFileCached(ff, extPkgNames, extPkgMaps, pkgImportNames, externSeedCache)
      )
      collectMonoSpecializedSigs(
        ff,
        registry,
        externSeedForFileCached(ff, extPkgNames, extPkgMaps, pkgImportNames, externSeedCache),
        ctorReg
      )
      collectFileSigsSeeded(
        protectedTypesOnly(ff),
        registry,
        externSeedForFileCached(ff, extPkgNames, extPkgMaps, pkgImportNames, externSeedCache),
        ctorReg
      )
      collectProtectedSpecFuncSigs(
        ff,
        registry,
        externSeedForFileCached(ff, extPkgNames, extPkgMaps, pkgImportNames, externSeedCache),
        ctorReg
      )
      collectFileCasesExtern(
        ff,
        caseReg,
        externSeedForFileCached(ff, extPkgNames, extPkgMaps, pkgImportNames, externSeedCache)
      )
      collectFileCtors(ff, ctorReg)
      val bundledFileName = match mapGet(pkgPathByName, pkgName) { case Some(p) -> p; case None -> "" }
      codegenPackageInto(
        ff,
        registry,
        caseReg,
        ctorReg,
        autoFfi,
        allClasses,
        withRecvClasses(
          externSeedForFileCached(ff, extPkgNames, extPkgMaps, pkgImportNames, externSeedCache),
          m.recvClasses,
          m.callArities,
          m.callees
        ),
        bundledFileName,
        unsafeFieldLockNames,
        tirUnitOf(tirUnits, m.tirName)
      )
      if TirLower.tirCensusRequested() and m.tirName != "" {
        TirLower.reportCensus(userFileName, TirLower.tirBundledCensusLines(pkgName, m.census))
      }
      true
    } catch Bug as b {
      // Diagnostic code registry (J001-J003 are emitted directly in this file;
      // J004 lives in `codegen/05_stmts.l` (`lowerTryCatchExpr`) and J005 in
      // `codegen/04_calls.l` (`lowerAutoFfiConstructorCall`) — check both before
      // reusing the next number (#3322).
      if reachable {
        // A codegen panic already carrying its own `error[J00N]:` code (e.g.
        // J004/J005) is passed through untouched — re-prefixing it with J002
        // produced nested "error[J002]: error[J004]: ..." output (#3311).
        val failure = if b.message.startsWith("error[J0") {
          b.message
        } else {
          "error[J002]: JVM codegen failed for referenced package '" + pkgName + "': " + b.message
        }
        jvmBuildReport(
          sink,
          DiagError,
          failure,
          "  this package's functions are called by the program, so it must compile; " +
            "the failure above names the symbol or construct the JVM backend could not lower"
        )
        false
      } else {
        // Unreached package whose codegen failed: not a build error because its
        // bytecode is never invoked, but counted (with the package name and the
        // panic's own message) so the J003 note below names exactly what was
        // dropped and why instead of an anonymous count.
        //
        // Roll back whatever this package's signature registration
        // contributed to the bundle-wide registry/caseReg/ctorReg before it
        // panicked — otherwise a LATER bundled package could still resolve a
        // bare call into a class that was never written to the JAR, since
        // those registrations happened unconditionally above regardless of
        // whether codegen itself then succeeded (#6766).
        rollbackNewKeys(registry, registryBefore)
        rollbackNewKeys(caseReg, caseRegBefore)
        rollbackNewKeys(ctorReg, ctorRegBefore)
        skippedCount = skippedCount + 1
        skippedNames.add(pkgName + " (" + b.message + ")")
        true
      }
    }
    if not ok {
      return false
    }
  }
  if skippedCount > 0 {
    var skippedLines = ""
    var sni = 0
    while sni < skippedNames.count {
      skippedLines = skippedLines + "\nnote[J003]:   skipped: " + skippedNames[sni]
      sni = sni + 1
    }
    jvmBuildReport(
      sink,
      DiagWarning,
      "note[J003]: " + skippedCount.toString() + " stdlib package(s) could not be bundled (JVM backend gap); " +
        "runtime calls into them will fail with NoClassDefFoundError — " +
        "if that happens, please file an issue",
      skippedLines
    )
  }

  // A program the host's metadata or the backend's own rules show can never build or link (D616) is refused by the builder under the backend's
  // code (`J005`, `J008`) and has no typed-IR body; the TIR gate leaves it to the backend, which reports it as the coded abort the AST lowering
  // used to raise (D1438).
  for pb in tirBuilds {
    for f in pb.failed {
      if f.rejected and f.messages.count > 0 {
        panic(rejectionDiagnostic(pb.pkg.name, f.messages[0]))
      }
    }
  }
  // The typed IR is the only lowering (D1125, D1438): a function or module value it did not lower, and a reachable package it did not build,
  // is a build error.
  val strictBad = TirLower.tirStrictViolations(userFileName, userTirCensus)
  var smi = 0
  while smi < mids.count {
    if mids[smi].reachable {
      val pkgLabel = dottedPath(toBundle[mids[smi].index].packageDecl.path)
      if mids[smi].tirName == "" {
        strictBad.add(pkgLabel + ": the package has no typed IR")
      } else {
        for v in TirLower.tirStrictViolations(pkgLabel, mids[smi].census) {
          strictBad.add(v)
        }
      }
    }
    smi = smi + 1
  }
  val heldBackDiags: List[Diagnostic] = newList()
  val unexplained: List[String] = newList()
  for v in strictBad {
    match pipeHeldBackRefusal(v, heldBack) {
      case Some(msg) -> heldBackDiags.add(errorDiagnostic("I0008", msg, pointSpan(initialPosition())))
      case None -> unexplained.add(v)
    }
  }
  if strictBad.count > 0 {
    val noFiles: List[String] = newList()
    val _ = pipeGateTo(sink, "", noFiles, heldBackDiags)
    for v in unexplained {
      jvmBuildReport(
        sink,
        DiagError,
        "error[J0010]: no typed-IR lowering: " + v,
        "  the JVM backend lowers every function from the typed IR (docs/70 phase 4b); file the construct named above"
      )
    }
    return false
  }

  // Main-Class from the user package declaration.
  val segs = userFile.packageDecl.path.segments
  var mainClassName: String = packageName
  if segs.count > 0 {
    mainClassName = dottedPath(userFile.packageDecl.path)
  }

  // `autoFfi.jarPaths` (LYRIC_FFI_JARS, itself injected from a restored
  // project's `target/restore/jvm-classpath.txt` by `cli_build.l`) is
  // embedded as a manifest `Class-Path:` so `java -jar` — used by both
  // `lyric run --target jvm` and `lyric test --target jvm`, neither of
  // which passes `-cp` — can actually load Maven dependency classes at
  // runtime instead of throwing NoClassDefFoundError the moment a `[maven]`
  // dependency (e.g. Quartz) is actually used.  Restored Lyric-package JARs
  // (#3094) ride the same `Class-Path:` mechanism, appended after the Maven
  // entries, for the identical reason: their classes are registered above
  // but never re-emitted into THIS jar.
  // (`jarVersion` was hoisted above the codegen loops — see its declaration.)
  val mergedClasspathJars: List[String] = newList()
  var mcpi = 0
  while mcpi < autoFfi.jarPaths.count {
    mergedClasspathJars.add(autoFfi.jarPaths[mcpi])
    mcpi = mcpi + 1
  }
  var mrji = 0
  while mrji < restoredJarPaths.count {
    mergedClasspathJars.add(restoredJarPaths[mrji])
    mrji = mrji + 1
  }

  // The compiled standard library is a SDK file the output must not depend on where it is installed: it is copied beside the
  // JAR and the manifest names it relative to the JAR (D1559).
  for shippedJar in shippedJarPaths {
    if not copyJarBeside(shippedJar, outputPath) {
      return false
    }
    mergedClasspathJars.add(Path.basename(shippedJar))
  }

  // This build's own package(s) are already embedded as `Lyric.Contract.<Pkg>`
  // ZIP entries by the `contractZipEntry` calls above (#4994), so a
  // DOWNSTREAM consumer can later restore THIS jar as a dependency
  // (`Lyric.ContractMeta.readAllContractsFromJarFile` /
  // `Lyric.RestoredPackages.loadRestoredPackageJvm`, #3094) — no separate
  // contract-collection pass is needed here; that
  // hoisted `contractEntryNames`/`contractEntryDatas` pair (built from the
  // POST-middle-end `userFile`/`toBundle` pairs, reconciled via
  // `withGenericFuncsForContract` for generic-function-body fidelity) is
  // passed straight through to `writeJarFromClassesWithResources` below.
  val req = BuildRequest(
    packageName = packageName,
    mainClass = mainClassName,
    version = jarVersion,
    outPath = outputPath,
    classpathJars = mergedClasspathJars
  )
  if not recordJvmLinkage(sink, allClasses, contractEntryNames, contractEntryDatas) {
    return false
  }
  writeJarFromClassesWithResources(req, allClasses, contractEntryNames, contractEntryDatas)
}

// `jarPath` copied into the directory of `outputPath`, unless that already holds the same bytes (as when the two are one
// file).  It is written under a temporary name and renamed, so a concurrent reader never sees a partial file.
func copyJarBeside(jarPath: in String, outputPath: in String): Bool {
  val dest = Path.join(Path.dirname(outputPath), Path.basename(jarPath))
  match File.readBytes(jarPath) {
    case Err(_) -> Console.error("error: cannot read the compiled standard library '" + jarPath + "'")
    case Ok(bytes) -> {
      if holdsBytes(dest, bytes) {
        return true
      }
      val tmp = dest + ".tmp-" + Path.basename(outputPath)
      match File.writeBytes(tmp, bytes) {
        case Err(_) -> Console.error("error: cannot write '" + tmp + "'")
        case Ok(_) -> {
          val _ = File.deleteFile(dest)
          match File.rename(tmp, dest) {
            case Ok(_) -> return true
            case Err(_) -> {
              val _ = File.deleteFile(tmp)
              // Another build put the same library there first.
              if holdsBytes(dest, bytes) {
                return true
              }
              Console.error("error: cannot copy the compiled standard library to '" + dest + "'")
            }
          }
        }
      }
    }
  }
  false
}

func holdsBytes(path: in String, bytes: in slice[Byte]): Bool {
  if not File.fileExists(path) {
    return false
  }
  match File.readBytes(path) {
    case Err(_) -> false
    case Ok(existing) -> {
      if existing.length != bytes.length {
        return false
      }
      var i = 0
      while i < bytes.length {
        if existing[i] != bytes[i] {
          return false
        }
        i = i + 1
      }
      true
    }
  }
}

// Every package interface in the jar records the class, member name and descriptor its functions were emitted under (docs/70
// section 9.5, D1552): the interface entries were added before code generation, so their bytes are completed here, from the
// emitted class of each package.
func recordJvmLinkage(
  sink: in DiagSink,
  classes: in List[BuiltClass],
  entryNames: in List[String],
  entryDatas: in List[List[Byte]],
): Bool {
  val prefix = "META-INF/lyric/"
  val suffix = ".lyri"
  var ok = true
  val classBytes: Map[String, slice[Byte]] = newMap()
  for cls in classes {
    classBytes.add(cls.binaryName, cls.bytes.toArray())
  }
  var ei = 0
  while ei < entryNames.count {
    val name = entryNames[ei]
    if Str.startsWith(name, prefix) and Str.endsWith(name, suffix) {
      val pkg = Str.substring(name, prefix.length, name.length - prefix.length - suffix.length)
      val owner = packageClassOwner(pkg)
      for cls in classes {
        if cls.binaryName == owner {
          val linked = withJvmFunctionLinkage(entryDatas[ei].toArray(), cls.bytes.toArray(), pkg)
          val withInstances = withJvmInstanceLinkage(linked.bytes, pkg, classBytes)
          entryDatas[ei] = utf8SliceToByteList(withInstances.bytes)
          val problems: List[LinkageProblem] = newList()
          for p in linked.problems {
            problems.add(p)
          }
          for p in withInstances.problems {
            problems.add(p)
          }
          for p in problems {
            jvmBuildReport(sink, DiagError, "error[" + p.code + "]: " + p.message, "")
            ok = false
          }
        }
      }
    }
    ei = ei + 1
  }
  ok
}

// Add to `ownMap` each non-generic `alias Name = Pkg.Type` in `file` whose
// target is an extern (or declared) type registered in `Pkg`'s map, mapped
// to the same Java class.  Returns true when something was added.
func addReexportedExternAliases(
  file: in SourceFile,
  ownMap: in Map[String, String],
  pkgNames: in List[String],
  pkgMaps: in List[Map[String, String]],
): Bool {
  var added = false
  var ii = 0
  while ii < file.items.count {
    match file.items[ii].kind {
      case ITypeAlias(decl) -> {
        val isGeneric = match decl.generics { case Some(_) -> true; case None -> false }
        if not isGeneric and not ownMap.containsKey(decl.name) {
          match decl.rhs.kind {
            case TRef(path) -> {
              if path.segments.count >= 2 {
                val targetName = path.segments[path.segments.count - 1]
                val pkgSegs: List[String] = newList()
                var si = 0
                while si < path.segments.count - 1 {
                  pkgSegs.add(path.segments[si])
                  si = si + 1
                }
                val targetPkg = dottedPath(ModulePath(segments = pkgSegs, span = path.span))
                var pi = 0
                while pi < pkgNames.count {
                  if pkgNames[pi] == targetPkg {
                    match mapGet(pkgMaps[pi], targetName) {
                      case Some(javaFqn) -> {
                        ownMap.add(decl.name, javaFqn)
                        added = true
                      }
                      case None -> ()
                    }
                    pi = pkgNames.count
                  } else {
                    pi = pi + 1
                  }
                }
              }
            }
            case _ -> ()
          }
        }
      }
      case _ -> ()
    }
    ii = ii + 1
  }
  added
}
