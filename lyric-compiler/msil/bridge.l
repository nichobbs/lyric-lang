//! msil/bridge.l — Self-hosted MSIL compilation pipeline (Phase R6).
//!
//! Public entry point that chains the self-hosted Lyric pipeline to produce a
//! .NET PE DLL from Lyric source text.  Calls (docs/41 §9 Band 1 + Band 5):
//!   parse → typecheck → modecheck → elaborate → mono
//!        → newCodegenCtx → addPackageTokens
//!        → codegenMPackage → lowerMPackageWithCtx → writeBytes
package Msil.Bridge

import Std.Core
import Std.Collections
import Std.File
import Std.Time as TirTime
import Lyric.Lexer
import Lyric.DiagnosticUtil as DiagUtil
import Lyric.Parser
import Lyric.BuildDefines as BD
import Lyric.TypeChecker
import Lyric.ModeChecker
import Lyric.ContractElaborator
import Lyric.Propagate
import Lyric.Mono
import Lyric.BareFuncRef as BFR2
import Lyric.TypeAliasResolve as TAR2
import Lyric.Resolve.{perFileImports}
import Lyric.Derives
import Lyric.RestoredPackages
import Lyric.ContractMeta as Meta
import Lyric.AnnotationMetaEmit as AnnotationMeta
import Std.Encoding as Encoding
import Lyric.Weaver as Weaver
import Lyric.WireExpand as WireExpand
import Lyric.PluginExpand as PluginExpand
import Lyric.AliasRewriter as Aliases
import Lyric.Pipeline
import Lyric.IfaceBuild as IfaceBuild
import Lyric.VerifierIface.{PackageProofs}
import Lyric.Tir.Build as TirBuild
import Lyric.Tir.Mono as TirMono
import Lyric.Tir.{TFnDecl, TPackage, moduleValAsFn}
import Lyric.Symbols
import Msil.TirLower as TirLower
import Std.Console as TirConsole
import Std.Environment as TirEnv
import Msil.Lowering
import Msil.MetadataReader as Mdr
import Msil.Codegen
import Msil.Tables
import Msil.Heaps
import Std.Uuid

// Final-write helper shared by `compileToMsilWithVersion` and
// `compileProjectToMsilWithRestoredAndVersion` below.  Plain `writeBytes`
// (BCL `File.WriteAllBytes`) truncates `path` to zero length before
// streaming the new bytes, so a process concurrently reading the exact
// same path — another `lyric` invocation rebuilding a shared toolchain
// bundle (e.g. `Lyric.Stdlib.dll`), or the CLR loader resolving this DLL
// as a runtime dependency — can observe a truncated/invalid PE image
// mid-write, surfacing downstream as BadImageFormatException or
// MissingFieldException (#6301).  Writing the full PE to a same-directory
// temp file first and renaming over the destination means a concurrent
// reader only ever sees the complete previous file or the complete new
// one — `File.Move(.., overwrite: true)` resolves to an atomic same-
// filesystem rename on the platforms this compiler ships for.
extern type NetFileMove = "System.IO.File"

func writeBytesAtomic(path: in String, bytes: in List[Byte]): Bool {
  val tmpPath = path + ".tmp-" + uuidToString(newUuid())
  match writeBytes(tmpPath, bytes.toArray()) {
    case Err(_) -> false
    case Ok(_) -> {
      try {
        NetFileMove.Move(tmpPath, path, true)
        true
      } catch Bug as _ {
        val _ = deleteFile(tmpPath)
        false
      }
    }
  }
}

// Resolve `alias X = ...` references to their underlying types before any
// registry or checker sees the file — the same whole-file pre-pass the JVM
// bridge runs (#6404/#6410), giving both targets ONE alias-resolution
// mechanism. MSIL's own `cctx.aliasTargets` machinery (#3673) remains as a
// harmless no-op layer on the already-resolved AST; the pass additionally
// covers shapes that machinery never did (an alias as a bare
// generic-application head, `alias L = List` then `L[Int]`, previously a
// SILENT miscompile on this target).
func resolveTypeAliasesMsil(file: in SourceFile): SourceFile {
  TAR2.resolveAliasesInFile(BFR2.collectFuncAliasTargets(file), file)
}

/// Compile `source` to a .NET PE DLL at `outputPath` using the self-hosted
/// MSIL pipeline.
///
/// Returns true on success; false if the source contains parse / type /
/// mode errors, or if the file write fails.  All error- and warning-severity
/// Band 6: accept pre-read stdlib source texts for cross-package type resolution.
/// diagnostics from each pass are printed to stdout before the bridge
/// returns.  The package name and assembly name are taken from the parsed
/// `package` declaration in the source.
pub func compileToMsil(source: in String, outputPath: in String, stdlibSources: in List[String]): Bool {
  val noDefines: List[String] = newList()
  compileToMsilWithVersion(source, outputPath, stdlibSources, "", noDefines, "", true)
}

// Seed lctx.stdCoreResultOk2Row / stdCoreResultErr2Row / stdCoreResultRow from
// the ffiTypeRefs map that registerStdlibArtifactTokens just populated.  Called
// from both compile entry points so the range-subtype tryFrom factory (#1501) can wrap Err values (#3115).
/// The TIR of a bundle as the units the MSIL TIR lowering reads (docs/70 phase 4c, D961, D975): `?` becomes a match and
/// an early return (section 7.2, D972), then one `Tir.Mono` run over the whole bundle under the function-only policy
/// (D947) makes the instances of generic functions.  `units` is by package name; `instUnit` is the instances package as a
/// unit and `byHome` has its instance functions by the package that declares their generic (D1001, D975).
record MsilTirBundle {
  units: Map[String, TirLower.TirUnitInput]
  censuses: Map[String, TirLower.TirCensus]
  instUnit: Option[TirLower.TirUnitInput]
  byHome: Map[String, List[TFnDecl]]
  /// The errors of the monomorphisation (`pipeMonoDiagnostics`): a bundle that has any has no units.
  monoDiags: List[Diagnostic] = newList()
  /// The instances of free generics made at the parameters of a generic type (D1425), by the package that declares the generic.
  ownerInsts: List[TirOwnerInst] = newList()
}

/// `builds` (one built package each, with the checked-arithmetic policy of its source file in `wrapping` and whether a release
/// build's contract policy applies to it in `releaseElided`) as the bundle's units.
func msilBundleTir(
  interner: in DefPathInterner,
  builds: in List[TirBuild.PackageBuild],
  wrapping: in Map[String, Bool],
  releaseElided: in Map[String, Bool],
  declared: in Map[String, String],
  contracts: in Bool,
  deps: in List[TirBuild.PackageBuild],
  depDefaults: in TirBuild.DepDefaults,
  rangeSubjects: in Map[String, Map[String, String]],
): MsilTirBundle {
  val res = MsilTirBundle(units = newMap(), censuses = newMap(), instUnit = None, byHome = newMap())
  if builds.count == 0 {
    return res
  }
  // `deps` are packages the bundle only reads (the standard library, already compiled into its own assembly): their
  // generic functions are declarations `Tir.Mono` instantiates in the caller, and they get no unit and no instances of their own.
  val depNames: Map[String, Bool] = newMap()
  for d in deps {
    depNames.add(d.pkg.name, true)
  }
  val allBuilds: List[TirBuild.PackageBuild] = newList()
  for b in builds {
    allBuilds.add(b)
  }
  for d in deps {
    allBuilds.add(d)
  }
  // A generic `toString` at a structured type needs the renderer the checker wrote for it (D1093): before the passes.
  val shown = pipeShowHelpersTir(interner, allBuilds)
  val prop = pipePropagateTir(interner, shown.builds).pkgs
  val propagated1 = if prop.count == shown.builds.count { prop } else { shown.builds }
  // `ULong` conversions (D278) are blocks over a `CvReinterpret`; the unsigned types are signed slots here (D1201).
  // A loop's `invariant:` clauses become asserts at the head of the body and after a loop that ends normally (D510); the
  // checks are not gated by the contracts policy (#7645), as the AST elaborator's are not.
  val propagated0 = pipeLoopsTir(pipeUnsignedTir(propagated1))
  // `requires:` and `ensures:` become asserts in the body (docs/70 section 7.2, D977), as the AST lowering's elaborator makes
  // them; `contracts` is the build's policy (a release profile turns the clauses off).
  // Each package follows its own release policy (book chapter 17, section 17.4); the generics of a dependency compiled elsewhere
  // are specialised into the build's first package (below), so they follow that package's policy, as the AST copies do.
  val policy: Map[String, Bool] = newMap()
  val adoptivePolicy = match mapGet(releaseElided, builds[0].pkg.name) { case Some(r) -> r; case None -> false }
  for pb in propagated0 {
    if depNames.containsKey(pb.pkg.name) {
      policy.add(pb.pkg.name, adoptivePolicy)
    } else {
      match mapGet(releaseElided, pb.pkg.name) {
        case Some(r) -> policy.add(pb.pkg.name, r)
        case None -> ()
      }
    }
  }
  val elaborated = pipeContractsTir(interner, propagated0, contracts, newList(), policy)
  val propagated = if elaborated.count == propagated0.count { elaborated } else { propagated0 }
  // A generic of a restored package is specialised from the body its interface carries (docs/70 section 9.4, D1232): every private
  // function is emitted public under its normal name (D1205), so a body that reaches one is not held back.
  val carriedHeldBack: List[String] = newList()
  val carriedProvider: Option[(SymbolId, String) -> Option[TirBuild.CarriedBody]] = if depDefaults.ifaces.count > 0 {
    Some(value = pipeCarriedProvider(depDefaults, interner, true, carriedHeldBack, contracts, false, releaseElided))
  } else {
    None
  }
  val mono = pipeMonoTirOwnParams(interner, propagated, shown.fns, carriedProvider)
  for d in pipeMonoDiagnostics(mono) {
    res.monoDiags.add(d)
  }
  if res.monoDiags.count > 0 {
    return res
  }
  // Every `await` evaluates on an empty stack (D504): the state machine suspends with nothing pending (D1087).
  val pkgs = pipeHoistAwaitsReturnsTir(mono.pkgs)
  val hasInstances = pkgs.count > 0 and pkgs[pkgs.count - 1].pkg.name == TirMono.instancesPackageName()
  val own = if hasInstances { pkgs.count - 1 } else { pkgs.count }
  val instArgs: Map[String, Int] = newMap()
  for info in mono.instances {
    match defPathKeyOf(interner, info.origin) {
      case Some(k) -> match TirLower.tirTopLevelFn(k) {
        case Some(n) -> {
          val had = match mapGet(instArgs, n.name) { case Some(x) -> x; case None -> 0 }
          if info.args.count > had or not instArgs.containsKey(n.name) {
            if instArgs.containsKey(n.name) {
              instArgs.remove(n.name)
            }
            instArgs.add(n.name, info.args.count)
          }
        }
        case None -> ()
      }
      case None -> ()
    }
  }
  val fnList = pipeFunctionList(interner, mono)
  var i = 0
  while i < own {
    val built = pkgs[i]
    if depNames.containsKey(built.pkg.name) {
      i = i + 1
      continue
    }
    val census = TirLower.newTirCensus().copy(instArgs = instArgs)
    val hiddenFns = hiddenFunctionsOf(interner, fnList, built.pkg.name)
    val declaredName = match mapGet(declared, built.pkg.name) { case Some(d) -> d; case None -> built.pkg.name }
    res.censuses.add(declaredName, census)
    // The initialiser of each module-level value is also the body of its `__val_init_<name>()` method (`moduleValInitFuncsMsil`).
    val unitNames: Map[Int, String] = newMap()
    val withInits = valInitFuncsOf(interner, built.pkg, declaredName, built.names, unitNames)
    res.units.add(
      declaredName,
      TirLower.TirUnitInput(
        pkg = withInits,
        names = unitNames,
        census = census,
        keyOf = { id: Int -> defPathKeyOf(interner, SymbolId(id = id)) },
        contractsElaborated = true,
        checkedArith = not (match mapGet(wrapping, built.pkg.name) { case Some(w) -> w; case None -> false }),
        cases = built.cases,
        rangeSubjects = match mapGet(rangeSubjects, built.pkg.name) { case Some(r) -> r; case None -> newMap() },
        hiddenFns = hiddenFns
      )
    )
    i = i + 1
  }
  if hasInstances {
    val last = pkgs[pkgs.count - 1]
    val isInstance: Map[Int, Bool] = newMap()
    val ownerInfo: Map[Int, TirMono.InstanceInfo] = newMap()
    for info in mono.instances {
      isInstance.add(info.inst.id, true)
      match info.ownerOf {
        case Some(_) -> ownerInfo.add(info.inst.id, info)
        case None -> ()
      }
    }
    // The hoisted package, not the monomorphiser's: an instance homed in a user package is placed from this list, and its awaits and
    // returns must evaluate on an empty stack as every other function's do.
    val placed = TirMono.instancesByPackage(mono.copy(pkgs = pkgs))
    // The instances of a generic a dependency declares (`mapKeys` of `Std.Collections`) cannot live in that package's class, which
    // is compiled elsewhere: they are the build's own, in the class of its first package, as the AST monomorphiser's copies are.
    val adoptive = match mapGet(declared, builds[0].pkg.name) { case Some(d) -> d; case None -> builds[0].pkg.name }
    for home in sortedHomeNames(mapKeys(placed)) {
      if home != TirMono.instancesPackageName() {
        val homeName = if depNames.containsKey(home) {
          adoptive
        } else {
          match mapGet(declared, home) {
            case Some(d) -> d
            case None -> home
          }
        }
        match mapGet(placed, home) {
          case Some(pl) -> {
            val fns: List[TFnDecl] = match mapGet(res.byHome, homeName) { case Some(prev) -> prev; case None -> newList() }
            val had = fns.count
            for f in pl.funcs {
              match mapGet(ownerInfo, f.sym.id) {
                case Some(oinfo) -> res.ownerInsts.add(
                  TirOwnerInst(
                    fn = f,
                    home = homeName,
                    owner = match oinfo.ownerOf { case Some(o) -> o; case None -> f.sym },
                    arity = oinfo.ownerArity
                  )
                )
                case None -> if isInstance.containsKey(f.sym.id) { fns.add(f) }
              }
            }
            if fns.count > 0 and had == 0 {
              res.byHome.add(homeName, fns)
            }
          }
          case None -> ()
        }
      }
    }
    // The functions the passes added without an instance row (the structural `==` of a record, `__lyric_eq_P`, D888) are placed in the instances
    // package; each is emitted from the typed IR in the `__TirInstances` class of the package its key names, as an instance is (D1448).
    match mapGet(placed, TirMono.instancesPackageName()) {
      case Some(pl) -> {
        for f in pl.funcs {
          if not isInstance.containsKey(f.sym.id) and not ownerInfo.containsKey(f.sym.id) {
            match defPathKeyOf(interner, f.sym) {
              case Some(k) -> match TirLower.tirTopLevelFn(k) {
                case Some(n) -> {
                  val homeName = match mapGet(declared, n.pkg) { case Some(d) -> d; case None -> n.pkg }
                  if not depNames.containsKey(n.pkg) {
                    val fns: List[TFnDecl] = match mapGet(res.byHome, homeName) { case Some(prev) -> prev; case None -> newList() }
                    fns.add(f)
                    if fns.count == 1 {
                      res.byHome.add(homeName, fns)
                    }
                  }
                }
                case None -> ()
              }
              case None -> ()
            }
          }
        }
      }
      case None -> ()
    }
    return MsilTirBundle(
      units = res.units,
      censuses = res.censuses,
      instUnit = Some(
        value = TirLower.TirUnitInput(
          pkg = last.pkg,
          names = last.names,
          census = TirLower.newTirCensus(),
          keyOf = { id: Int -> defPathKeyOf(interner, SymbolId(id = id)) },
          contractsElaborated = true,
          checkedArith = true,
          cases = last.cases
        )
      ),
      byHome = res.byHome,
      ownerInsts = res.ownerInsts
    )
  }
  res
}

/// The name of the static method that holds the initialiser of the module-level value `name` (docs/70 phase 4c part 19, D1346).
func valInitName(name: in String): String {
  "__val_init_" + name
}

/// A module-level `val` with a declared type whose initialiser is not a literal the code generator folds into one `ldc` (a call, a string or
/// float literal, an operator, a list or record literal, ...) becomes a call of a static method `__val_init_<name>()`
/// that holds the initialiser, placed just before the value.  The method is an ordinary function to everything after this point: it
/// has a predicted row, a header and a body the typed IR lowers (`msilBundleTir` adds its `TFnDecl` from the `TModuleVal`), and the
/// AST lowering is its fallback, so the `.cctor` only calls it, in the value's own position (source order is unchanged).  An
/// `@asyncLocal` value, a pattern binding, a value whose checked declaration carries no type (the checker types an unannotated value, so
/// that is rare) and a value whose method name a function of the file already has keep their initialiser in the `.cctor`.
func moduleValInitFuncsMsil(file: in SourceFile): SourceFile {
  val taken: Map[String, Bool] = newMap()
  for it0 in file.items {
    match it0.kind {
      case IFunc(d0) -> taken.add(d0.name, true)
      case _ -> ()
    }
  }
  val items: List[Item] = newList()
  for it in file.items {
    match it.kind {
      case IConst(_) -> items.add(it)
      case IVal(decl) -> {
        val named = match decl.pattern.kind { case PBinding(n, _) -> n; case _ -> "" }
        // Only a literal of its own is folded into one `ldc`: a value initialised from another module value (`val b: Int = a`, `val w: Long = a`)
        // is hoisted like any computed one, so the typed IR lowers it and the `.cctor` holds a call (D1484).
        val foldsToLdc = if hasAnnotationMsil(it.annotations, "asyncLocal") {
          false
        } else {
          isLiteralI4ExprMsilWithEnv(decl.init, newMap())
        }
        val callInit = not foldsToLdc
        if callInit and named.length > 0 and isSome(decl.ty) and not hasAnnotationMsil(it.annotations, "asyncLocal") and not taken.containsKey(valInitName(named)) {
          val fname = valInitName(named)
          val noAnns: List[Annotation] = newList()
          val noDocs: List[DocComment] = newList()
          items.add(
            Item(
              docComments = noDocs,
              annotations = noAnns,
              visibility = None,
              kind = IFunc(
                decl = FunctionDecl(
                  docComments = noDocs,
                  annotations = noAnns,
                  visibility = None,
                  isAsync = false,
                  name = fname,
                  generics = None,
                  params = newList(),
                  ret = decl.ty,
                  whereClause = None,
                  contracts = newList(),
                  body = Some(value = FBExpr(expr = decl.init)),
                  span = decl.span
                )
              ),
              span = it.span
            )
          )
          val segs: List[String] = newList()
          segs.add(fname)
          val callee = Expr(kind = EPath(path = ModulePath(segments = segs, span = decl.init.span)), span = decl.init.span)
          items.add(
            Item(
              docComments = it.docComments,
              annotations = it.annotations,
              visibility = it.visibility,
              kind = IVal(
                decl = ValDecl(
                  pattern = decl.pattern,
                  ty = decl.ty,
                  init = Expr(kind = ECall(fn = callee, args = newList()), span = decl.init.span),
                  span = decl.span
                )
              ),
              span = it.span
            )
          )
        } else {
          items.add(it)
        }
      }
      case _ -> items.add(it)
    }
  }
  SourceFile(
    moduleDoc = file.moduleDoc,
    files = file.files,
    fileAnnotations = file.fileAnnotations,
    packageDecl = file.packageDecl,
    imports = file.imports,
    items = items,
    span = file.span
  )
}

/// `pkg` with, for each module-level value, a function `__val_init_<name>()` returning the value's initialiser.
func valInitFuncsOf(
  interner: in DefPathInterner,
  pkg: in TPackage,
  home: in String,
  names: in Map[Int, String],
  namesOut: in Map[Int, String],
): TPackage {
  for k in mapKeys(names) {
    match mapGet(names, k) {
      case Some(n) -> namesOut.add(k, n)
      case None -> ()
    }
  }
  val fns: List[TFnDecl] = newList()
  for f in pkg.funcs {
    fns.add(f)
  }
  for v in pkg.vals {
    val key = home + "::" + valInitName(v.name) + "()"
    val sym = internDefPathKey(interner, key)
    namesOut.add(sym.id, key)
    fns.add(moduleValAsFn(v).copy(sym = sym))
  }
  pkg.copy(funcs = fns)
}

/// Whether the package skips the AST monomorphiser (docs/70 phase 4c part 19, D1382): every package, as every function is lowered from
/// the typed IR (D1510), whose members the typed IR lowers all.
func skipAstMonoMsil(label: in String): Bool {
  pipeSkipsAstMono(label, true)
}

/// The top-level functions of package `pkg` that the function list marks as hidden exports, by `name/arity` (the key the code generator
/// finds a declaration by); instances are not listed.  Two functions of one name and arity cannot share a package (T0001 reports
/// the second as a duplicate; overloads differ in arity), so a key names one function.
func hiddenFunctionsOf(interner: in DefPathInterner, lists: in List[PackageFnList], pkg: in String): Map[String, Bool] {
  val res: Map[String, Bool] = newMap()
  for pl in lists {
    if pl.pkg == pkg {
      for e in pl.fns {
        if not e.isInstance and not e.tirOnly {
          match e.ownerKind {
            case FokTopLevel -> match TirLower.tirTopLevelFn(e.key) {
              case Some(n) -> res.add(n.name + "/" + toString(e.decl.params.count), e.hidden)
              case None -> ()
            }
            case _ -> ()
          }
        }
      }
    }
  }
  res
}

/// `xs` in ordinal order, so what depends on the order of a map's keys is the same in every build.
func sortedHomeNames(xs: in List[String]): List[String] {
  val res: List[String] = newList()
  for x in xs {
    res.add(x)
    var i = res.count - 1
    while i > 0 and res[i] < res[i - 1] {
      val t = res[i]
      res[i] = res[i - 1]
      res[i - 1] = t
      i = i - 1
    }
  }
  res
}

/// The standard library packages' TIR for the bundle's `Tir.Mono` run (docs/70 phase 3c, D1094): the packages the user
/// packages import and what those import, the ones that declare a generic function with a body, each built the way the target
/// builds its own packages (`Pipeline.pipeBundledPackageTir`).  A user package calling `mapKeys` then finds its declaration
/// and gets an instance in its own class, as the AST monomorphiser's copy; the packages are not lowered (`Lyric.Stdlib.dll`
/// has them).  A package that does not check or build is left out and its generics stay on the AST path.
func msilStdlibTirBuilds(
  stdlibPkgs: in List[StdlibPkg],
  seeds: in List[String],
  interner: in DefPathInterner,
  depDefaults: in TirBuild.DepDefaults,
  iterResolver: in List[ExternIterResolver],
): List[TirBuild.PackageBuild] {
  val byName: Map[String, StdlibPkg] = newMap()
  for sp in stdlibPkgs {
    byName.add(sp.name, sp)
  }
  val closure = stdlibClosureOf(byName, seeds)
  val all = stdlibImportedPackages(stdlibPkgs)
  val opts = BundledTirOptions(
    nativeIntrinsics = false,
    stringSurface = SMSClosed,
    bindListLiteralTypes = true,
    externIterResolver = iterResolver,
    depDefaults = depDefaults,
    trace = TirEnv.getVarOrDefault("LYRIC_MSIL_VIA_TIR_VERBOSE", "") == "1",
    traceLabel = "msil via-TIR"
  )
  val built: List[TirBuild.PackageBuild] = newList()
  for name in closure {
    val sp = match mapGet(byName, name) { case Some(p) -> p; case None -> continue }
    if not declaresGenericFunction(sp.file) {
      continue
    }
    val own = stdlibClosureOf(byName, sp.imports)
    val visible: List[ImportedPackage] = newList()
    for ip in all {
      if ip.name == name or containsName(own, ip.name) {
        visible.add(ip)
      }
    }
    match pipeBundledPackageTir(name, sp.file, visible, interner, opts) {
      case Some(pb) -> {
        // Only the generic functions with a body are declarations a caller instantiates.  The package's other functions are
        // compiled into its own assembly, and as roots of the `Tir.Mono` run they would only make instances nobody here calls; a
        // generic function with no body is the host's (`@externTarget`), which the lowering calls through its erased member,
        // as it does when the bundle has no declaration of it.
        val kept: List[TFnDecl] = newList()
        for f in pb.pkg.funcs {
          if f.typeParams.count > 0 and isSome(f.body) {
            kept.add(f)
          }
        }
        built.add(pb.copy(pkg = pb.pkg.copy(funcs = kept)))
      }
      case None -> ()
    }
  }
  built
}

/// `seeds` and every stdlib package they import, transitively, in discovery order.
func stdlibClosureOf(byName: in Map[String, StdlibPkg], seeds: in List[String]): List[String] {
  val seen: Map[String, Bool] = newMap()
  val order: List[String] = newList()
  val work: List[String] = newList()
  for s in seeds {
    work.add(s)
  }
  var i = 0
  while i < work.count {
    val n = work[i]
    i = i + 1
    if seen.containsKey(n) {
      continue
    }
    match mapGet(byName, n) {
      case Some(sp) -> {
        seen.add(n, true)
        order.add(n)
        for m in sp.imports {
          work.add(m)
        }
      }
      case None -> ()
    }
  }
  order
}

func containsName(xs: in List[String], n: in String): Bool {
  for x in xs {
    if x == n {
      return true
    }
  }
  false
}

func declaresGenericFunction(f: in SourceFile): Bool {
  for it in f.items {
    match it.kind {
      case IFunc(decl) -> match decl.generics {
        case Some(_) -> {
          if isSome(decl.body) {
            return true
          }
        }
        case None -> ()
      }
      case _ -> ()
    }
  }
  false
}

/// Each function the TIR lowering refused is the error `I0004` naming the function and the construct, and fails the build (D1207, D1510).
func addTirStrictDiagnosticsMsil(cctx: in CodegenCtx, label: in String, census: in TirLower.TirCensus): Unit {
  val p = Position(offset = 0, line = 0, column = 0)
  for f in TirLower.strictFailures(census) {
    val marker = TirLower.opaqueFieldReason()
    val coded = f.indexOf(marker)
    if coded >= 0 {
      cctx.diagnostics.add(
        errorDiagnostic(
          "T0167",
          f.substring(coded + marker.length, f.length - coded - marker.length),
          Span(startPos = p, endPos = p)
        )
      )
      continue
    }
    val unreadable = TirLower.unreadableModuleValueReason()
    val unreadableAt = f.indexOf(unreadable)
    if unreadableAt >= 0 {
      cctx.diagnostics.add(
        errorDiagnostic(
          "T0115",
          f.substring(unreadableAt + unreadable.length, f.length - unreadableAt - unreadable.length),
          Span(startPos = p, endPos = p)
        )
      )
      continue
    }
    cctx.diagnostics.add(
      errorDiagnostic(
        "I0004",
        "the TIR lowering refused " + f + " (the typed IR is the only body lowering; see docs/70 phase 4c)",
        Span(startPos = p, endPos = p)
      )
    )
  }
}

/// Prints a package's census to stderr, or, when `LYRIC_MSIL_TIR_CENSUS_FILE` names a path, writes it to
/// `<path>.<millis>-<nanos>.<tag>` as `<label><TAB><line>` lines instead (D1165): builds run concurrently in a CI job, so each
/// writes a file of its own, and stderr stays as it was for a test that compares a build's stderr.
/// `scripts/ci/msil-fallback-census.sh` aggregates the files; the per-function lines are on in this mode.
func printTirCensusMsil(label: in String, census: in TirLower.TirCensus): Unit {
  val lines = TirLower.tirCensusLines(census)
  val base = TirEnv.getVarOrDefault("LYRIC_MSIL_TIR_CENSUS_FILE", "")
  if base == "" {
    for line in lines {
      TirConsole.error(line)
    }
  } else if lines.count > 0 {
    var tag = ""
    var ti = 0
    while ti < label.length and ti < 60 {
      val ch = label[ti]
      tag = tag +
        (
          if (ch >= 'a' and ch <= 'z') or (ch >= 'A' and ch <= 'Z') or (ch >= '0' and ch <= '9') {
            toString(ch)
          } else {
            "_"
          }
        )
      ti = ti + 1
    }
    var text = ""
    for line in lines {
      text = text + label + "\t" + line + "\n"
    }
    val file = base + "." + toString(TirTime.nowEpochMillis()) + "-" + toString(TirTime.monotonicNanos()) + "." + tag
    match writeText(file, text) {
      case Ok(_) -> ()
      case Err(_) -> TirConsole.error("warning: the MSIL TIR census could not be written to " + file)
    }
  }
}

func seedResultTypeRefs(cctx: in CodegenCtx): Unit {
  if cctx.lctx.stdCoreResultOk2Row.count == 0 {
    match mapGet(cctx.ffiTypeRefs, "Std.Core/Std.Core.Result_Ok") {
      case Some(row) -> cctx.lctx.stdCoreResultOk2Row.add(row)
      case None -> ()
    }
  }
  if cctx.lctx.stdCoreResultErr2Row.count == 0 {
    match mapGet(cctx.ffiTypeRefs, "Std.Core/Std.Core.Result_Err") {
      case Some(row) -> cctx.lctx.stdCoreResultErr2Row.add(row)
      case None -> ()
    }
  }
  if cctx.lctx.stdCoreResultRow.count == 0 {
    match mapGet(cctx.ffiTypeRefs, "Std.Core/Std.Core.Result") {
      case Some(row) -> cctx.lctx.stdCoreResultRow.add(row)
      case None -> ()
    }
  }
}

// Make `classes` (one package's `MiddleEndOptions.memberRecvClassesOut`) the
// receiver classes the next `codegenMPackage` call narrows erased receivers
// with; keyed by source spans like the arities below (#8358).
func useMemberRecvClassesMsil(cctx: in CodegenCtx, classes: in Map[String, String]): Unit {
  for k in mapKeys(cctx.memberRecvClasses) {
    cctx.memberRecvClasses.remove(k)
  }
  for k in mapKeys(classes) {
    match mapGet(classes, k) {
      case Some(c) -> cctx.memberRecvClasses.add(k, c)
      case None -> ()
    }
  }
}

// Make `sites` (one package's `MiddleEndOptions.calleeSitesOut`) the resolved
// callees the next `codegenMPackage` call binds calls by.  Source spans only
// mean something within the package they were recorded for (D336).
func useCalleeSitesMsil(cctx: in CodegenCtx, sites: in Map[String, String]): Unit {
  for k in mapKeys(cctx.calleeSites) {
    cctx.calleeSites.remove(k)
  }
  for k in mapKeys(sites) {
    match mapGet(sites, k) {
      case Some(dp) -> cctx.calleeSites.add(k, dp)
      case None -> ()
    }
  }
}

// Make `arities` (one package's `MiddleEndOptions.methodCallAritiesOut`) the
// method-call arities the next `codegenMPackage` call dispatches by.  They
// are keyed by source spans, which only mean something within the package
// they were recorded for, so each package's codegen sees its own (#7828).
func useMethodCallAritiesMsil(cctx: in CodegenCtx, arities: in Map[String, Int]): Unit {
  for k in mapKeys(cctx.methodCallArities) {
    cctx.methodCallArities.remove(k)
  }
  for k in mapKeys(arities) {
    match mapGet(arities, k) {
      case Some(n) -> cctx.methodCallArities.add(k, n)
      case None -> ()
    }
  }
}

// #4898: prints any `cctx.diagnostics` accumulated by `codegenMPackage`
// (F0021–F0027, F0034 — external interface conformance, try-catch-as-expression
// Unit/value mismatch, typed-delegate non-literal arguments, and hint-less
// unverifiable @externTarget calling convention) and reports whether the
// build must abort.  Named
// distinctly from `Lyric.DiagnosticUtil.diagReportAndAbort` per that
// package's own guidance: a bridge that defined a same-named local
// `reportAndAbort` would shadow the fully-qualified call and recurse.
//
// Single-file builds have exactly one package, so the bare (unlabelled)
// form is unambiguous here.
func abortOnCodegenDiagnosticsMsil(cctx: in CodegenCtx): Bool {
  DiagUtil.diagReportAndAbort(cctx.diagnostics)
}

// #6598/#6599, widened by #6824 item 2: project-path variant of
// `abortOnCodegenDiagnosticsMsil` that attributes each F0021–F0027/F0034
// codegen diagnostic to the file it is in through `files` — the same file
// table the parse/typecheck/modecheck/elaborate/weave gates on this exact
// package already use (`ParsedUserPkg.files`); several F002x messages carry
// no type/package name in the message body at all (e.g. F0025), so the bare
// form is ambiguous once a bundle compiles more than one file.  A
// diagnostic whose file is unknown is labelled `pkgName`.  They are reported
// into `sink`, printed or collected as the build's other diagnostics are.
func abortOnCodegenDiagnosticsMsilInFiles(
  cctx: in CodegenCtx,
  pkgName: in String,
  files: in List[String],
  sink: in DiagSink,
): Bool {
  pipeGateTo(sink, pkgName, files, cctx.diagnostics)
}

/// Copies the hints of a previous pass into the context and says whether this pass may leave a state machine that needs more fields than
/// predicted for the next one (D1490).
func applySmHintsMsil(cctx: in CodegenCtx, hints: in Map[String, Int], rerunOk: in Bool): Unit {
  for k in mapKeys(hints) {
    match mapGet(hints, k) {
      case Some(h) -> cctx.smHints.add(k, h)
      case None -> ()
    }
  }
  if rerunOk {
    cctx.smRerunOk.add(true)
  }
}

/// The sum of the hints: it grows when a pass found a state machine to need more fields than the prediction it ran with.
func smHintsSumMsil(hints: in Map[String, Int]): Int {
  var t = 0
  for k in mapKeys(hints) {
    t = t + (match mapGet(hints, k) { case Some(h) -> h; case None -> 0 })
  }
  t
}

/// The most passes of one build: the typed IR's state-machine field count does not depend on the prediction, so the second pass already
/// has every function's exact count; the third is the one that reports a count that still exceeds it.
func smMaxPassesMsil(): Int = 3

/// Variant of `compileToMsil` that accepts a `[package].version` string.
/// Empty string means "no version threaded" — falls back to `0.0.0` for
/// the Assembly row and the embedded `Lyric.Contract` resource, matching
/// the legacy `compileToMsil` behaviour.  Non-empty values are parsed via
/// `parseSemverMajorMinor` (patch / pre-release segments ignored; the
/// full string is preserved verbatim in the contract resource).  See
/// #1364 for the threading plan.
pub func compileToMsilWithVersion(
  source: in String,
  outputPath: in String,
  stdlibSources: in List[String],
  packageVersion: in String,
  defines: in List[String],
  path: in String,
  contractsEnabled: in Bool = true,
): Bool {
  val hints: Map[String, Int] = newMap()
  var pass = 1
  while true {
    val before = smHintsSumMsil(hints)
    val ok = compileToMsilWithVersionPass(
      source,
      outputPath,
      stdlibSources,
      packageVersion,
      defines,
      path,
      contractsEnabled,
      hints,
      pass < smMaxPassesMsil()
    )
    if not ok or smHintsSumMsil(hints) == before or pass >= smMaxPassesMsil() {
      return ok
    }
    pass = pass + 1
  }
  false
}

func compileToMsilWithVersionPass(
  source: in String,
  outputPath: in String,
  stdlibSources: in List[String],
  packageVersion: in String,
  defines: in List[String],
  path: in String,
  contractsEnabled: in Bool,
  smHints: in Map[String, Int],
  rerunOk: in Bool,
): Bool {
  // Parse + `@cfg` erasure with an empty active set (plus the
  // `target.dotnet` pseudo-feature, D-N-013) — the same semantics a
  // manifest build with no `--features` applies via
  // `compileProjectToMsilWithFeatures` (docs/59 §5.4; the declared set
  // stays empty so the F0013 typo guard is off, matching a manifest with
  // no `[features]` table).
  val noCfgFeatures: List[String] = newList()
  val decodedDefines = BD.decodeDefines(defines)
  val noFiles: List[String] = newList()
  val cfgFile = match pipeParseAndErase(source, "dotnet", noCfgFeatures, noCfgFeatures, decodedDefines, path, noFiles) {
    case Some(f) -> f
    case None -> return false
  }

  // ── Middle-end (Band 1 + Band 6 of docs/41 §9) ─────────────────────────
  // Run the self-hosted type checker with stdlib imports, mode checker, and
  // contract elaborator before codegen so that source-level diagnostics surface
  // here instead of producing broken IL further down.
  //
  // Band 6: parse each stdlib source and register its type-shaped items as
  // imported items so user code can reference `Std.X.Bar` (and the kernel-
  // declared `List[T]`, `Map[K,V]`, `Random`, `Scope`, …) at typecheck.
  // See `Lyric.Pipeline.pipeIsCrossPackageItem` for the filter set.
  //
  // `collectStdlibPackages` produces the per-package grouping that the
  // codegen `registerStdlibArtifactTokens` consumes below to wire
  // cross-assembly `MemberRef` rows for `pub func` items.
  val stdlibPkgs = collectStdlibPackages(stdlibSources)
  // Group stdlib items by package so each resolves against its own decls,
  // fixing the same-name cross-package type collision (#1488 category D).
  val importedPkgs = stdlibImportedPackages(stdlibPkgs)

  // Pre-typecheck rewrite chain (`Lyric.Pipeline` owns the order): docs/58
  // wire-template expansion FIRST (so an include alias's qualified access
  // is consumed by the expander, not collapsed by the import-alias
  // rewriter), then the alias rewrite and `@stubbable` synthesis.  No
  // `injectWeave` on the MSIL paths — `registerStdlibArtifactTokens`
  // below seeds MemberRef rows for every stdlib `pub func`
  // import-independently (docs/59 §5.4 asymmetry, documented intentional
  // in D-progress-642).  Single-file compile: templates resolve within
  // this file's package.
  val weWires: Map[String, WireExpand.CollectedWireTemplate] = newMap()
  val weConfigs: Map[String, WireExpand.CollectedConfigTemplate] = newMap()
  WireExpand.collectWireTemplates(
    cfgFile.items,
    segmentsToString(cfgFile.packageDecl.path.segments),
    weWires,
    weConfigs
  )
  val plugins: Map[String, PluginExpand.PluginPackage] = newMap()
  PluginExpand.collectPluginPackage(cfgFile, plugins)
  val file0pre = match pipeExpandAndRewriteFor("dotnet", cfgFile, weWires, weConfigs, plugins, path, noFiles) {
    case Some(f) -> f
    case None -> return false
  }
  // Alias resolution runs AFTER template expansion (matching the JVM
  // bridge's placement) so alias references introduced by a docs/58
  // wire/config-template splice resolve too, and before any registry or
  // the checker sees the file.
  val file0 = resolveTypeAliasesMsil(file0pre)

  // Middle end through mono (`Lyric.Pipeline` owns the order).  Type
  // errors in a single-file build are fatal, matching the project path.
  // Mono is fed the stdlib's pure-Lyric generic `pub func`s so calls like
  // `mapGet(m, "k")` specialise into this bundle instead of erasing their
  // generic return to `object` (#1727), the non-generic stdlib pub funcs
  // for inference only (#5196), and the stdlib interface / record decls
  // for method-call and field-projection return inference (#3813).
  val stdlibGenFuncs = collectStdlibGenericFuncs(stdlibPkgs)
  val stdlibNonGenFuncs = collectStdlibNonGenericFuncs(stdlibPkgs)
  val allMonoFuncs: List[FunctionDecl] = newList()
  var smgi = 0
  while smgi < stdlibGenFuncs.count {
    allMonoFuncs.add(stdlibGenFuncs[smgi])
    smgi = smgi + 1
  }
  var smni = 0
  while smni < stdlibNonGenFuncs.count {
    allMonoFuncs.add(stdlibNonGenFuncs[smni])
    smni = smni + 1
  }
  // Inference-only union-case ctor decls, appended LAST so real functions win
  // the monomorphizer's first-wins name merge (#5604).
  val stdlibUnionCtors = collectStdlibUnionCtorDecls(stdlibPkgs)
  var smui = 0
  while smui < stdlibUnionCtors.count {
    allMonoFuncs.add(stdlibUnionCtors[smui])
    smui = smui + 1
  }
  // Inference-only `mapGet` intrinsic stub, appended LAST for the same
  // first-wins reason (#6377 fix; see `pipeAddInferenceOnlyIntrinsicFuncs`).
  val stdlibInferenceOnlyFuncs = collectStdlibInferenceOnlyGenericFuncs(stdlibPkgs)
  var smif = 0
  while smif < stdlibInferenceOnlyFuncs.count {
    allMonoFuncs.add(stdlibInferenceOnlyFuncs[smif])
    smif = smif + 1
  }
  val stdlibIfaces = collectStdlibInterfaceDecls(stdlibPkgs)
  val stdlibRecs = collectStdlibRecordDecls(stdlibPkgs)
  val noDeriveImports: List[Item] = newList()
  val noSingleFileFiles: List[String] = newList()
  // #7198: MSIL's async lowering genuinely suspends (Phase B state
  // machine), so F0045's protected-region hazard applies on this target.
  val singleFileOptsCheckedOut: List[SourceFile] = newList()
  val singleFileOptsRecvOut: Map[String, String] = newMap()
  val singleFileCallArities: Map[String, Int] = newMap()
  val singleFileCalleeSites: Map[String, String] = newMap()
  val singleFileRangeSubjects: Map[String, String] = newMap()
  val singleFileTypeArgCallees: Map[String, Bool] = newMap()
  val singleFileGenericItems: List[Item] = newList()
  val singleFileIfaceOut: List[IfaceBuild.IfaceOutcome] = newList()
  // Collect this file's OWN `pub aspect` templates before the weave (#4600),
  // which now runs ahead of the type check (D392): a same-package
  // `from`-instance (`aspect X from Template { ... }`, declared in the same
  // single file being compiled) resolves against `pkgName + "." + fqn`
  // (`Weaver.lookupFromTemplate`'s unqualified-name retry, #3543), so the
  // template must be in the map even though no cross-package dependency is
  // involved. `compileProjectToJarBundledWithFeatures` does the same for the
  // JVM single-file path, so B'-mode from-instances (docs/55) resolve
  // identically on both targets.
  val singleFileTemplates: Map[String, Weaver.CollectedTemplate] = newMap()
  Weaver.collectAspectTemplates(
    file0.items,
    segmentsToString(file0.packageDecl.path.segments),
    file0.imports,
    singleFileTemplates,
    perFileImports(file0)
  )
  // #7496: the A0047 row-type check resolves type names against the same
  // stdlib packages the type checker saw.
  val weaveTypeIndex = pipeTypeOwnerIndex(importedPkgs)
  val singleFileTirOut: List[TirBuild.PackageBuild] = newList()
  val singleFileTirInterner: List[DefPathInterner] = newList()
  singleFileTirInterner.add(newDefPathInterner())
  val singleFileOpts = MiddleEndOptions(
    skipAstMono = skipAstMonoMsil(path),
    genericInterfaces = true,
    carriedHiddenEmitted = true,
    carriedFunctionsOnly = true,
    externIterResolver = msilIterResolver(newMsilHostIterIndex(newList())),
    tcFatal = true,
    tcReport = false,
    pkgLabel = path,
    filePaths = noSingleFileFiles,
    awaitInTryIsHazard = true,
    bindListLiteralTypes = true,
    awaitAsyncCalls = true,
    contractsEnabled = contractsEnabled,
    checkedSourceOut = singleFileOptsCheckedOut,
    memberRecvClassesOut = singleFileOptsRecvOut,
    foreignRecvClasses = true,
    methodCallAritiesOut = singleFileCallArities,
    calleeSitesOut = singleFileCalleeSites,
    rangeSubjectsOut = singleFileRangeSubjects,
    typeArgCalleesOut = singleFileTypeArgCallees,
    genericItemsOut = singleFileGenericItems,
    foreignValueRecordsOut = newList(),
    arraysAsLists = true,
    stringSurface = SMSClosed,
    buildInterface = true,
    interfaceTargets = dotnetTarget(),
    interfaceOut = singleFileIfaceOut,
    weaveTemplates = singleFileTemplates,
    weaveTypeIndex = Some(value = weaveTypeIndex),
    wantTir = true,
    tirOut = singleFileTirOut,
    sharedInterner = singleFileTirInterner
  )
  val file = match pipeCheckAndMono(file0, importedPkgs, noDeriveImports, allMonoFuncs, stdlibIfaces, stdlibRecs, singleFileOpts) {
    case Some(f) -> f
    case None -> return false
  }

  // Reconstruct the package name as a dotted string (e.g. "Hello" or
  // "My.Package") from the parsed path segments.
  val pkgName = segmentsToString(file.packageDecl.path.segments)

  // Build the codegen context — seeds a fresh LoweringCtx with all standard
  // library AssemblyRef / TypeRef / MemberRef rows.  Single-package
  // compile path: no restored artifacts.  `packageVersion` is parsed for
  // the Assembly row; empty string → `0.0.0.0` (legacy default).
  val emptyArtifacts: List[SynthesisedArtifact] = newList()
  val emptyNugetPaths: List[String] = newList()
  val verParts = parseSemverMajorMinor(packageVersion)
  val cctx = newCodegenCtx(pkgName, emptyArtifacts, emptyNugetPaths, verParts[0], verParts[1])
  applySmHintsMsil(cctx, smHints, rerunOk)
  var singleFileCensus = TirLower.newTirCensus()
  var singleFileInstUnit: Option[TirLower.TirUnitInput] = None
  var singleFileInstByHome: Map[String, List[TFnDecl]] = newMap()
  var singleFileOwnerInsts: List[TirOwnerInst] = newList()
  if singleFileTirOut.count > 0 and singleFileTirInterner.count > 0 {
    val one: List[TirBuild.PackageBuild] = newList()
    one.add(singleFileTirOut[0])
    val singleSeeds: List[String] = newList()
    singleSeeds.add("Std.Core")
    singleSeeds.add("Std.Collections")
    for im in file.imports {
      singleSeeds.add(segmentsToString(im.path.segments))
    }
    val singleDeps = msilStdlibTirBuilds(
      stdlibPkgs,
      singleSeeds,
      singleFileTirInterner[0],
      pipeNewDepDefaults(),
      msilIterResolver(newMsilHostIterIndex(newList()))
    )
    val wrap: Map[String, Bool] = newMap()
    wrap.add(singleFileTirOut[0].pkg.name, hasWrappingArith(file))
    val rel: Map[String, Bool] = newMap()
    rel.add(singleFileTirOut[0].pkg.name, releaseElides(file.fileAnnotations))
    val declaredNames: Map[String, String] = newMap()
    declaredNames.add(singleFileTirOut[0].pkg.name, pkgName)
    val singleRange: Map[String, Map[String, String]] = newMap()
    singleRange.add(singleFileTirOut[0].pkg.name, singleFileRangeSubjects)
    val tb = msilBundleTir(
      singleFileTirInterner[0],
      one,
      wrap,
      rel,
      declaredNames,
      contractsEnabled,
      singleDeps,
      pipeNewDepDefaults(),
      singleRange
    )
    for un in mapKeys(tb.units) {
      match mapGet(tb.units, un) {
        case Some(u) -> cctx.tirUnits.add(un, u)
        case None -> ()
      }
    }
    match mapGet(tb.censuses, pkgName) {
      case Some(cs) -> {
        singleFileCensus = cs
      }
      case None -> ()
    }
    singleFileInstUnit = tb.instUnit
    singleFileInstByHome = tb.byHome
    singleFileOwnerInsts = tb.ownerInsts
    for d in tb.monoDiags {
      cctx.diagnostics.add(d)
    }
    if tb.monoDiags.count > 0 and abortOnCodegenDiagnosticsMsil(cctx) {
      return false
    }
  }
  // #6596: whole-build (here: whole-file) field-write lock-safety audit —
  // must run BEFORE `lowerRecordMsil` for any record in `file` so the
  // computed unsafe-name set is populated when field flags are decided.
  val singleFileForAudit: List[SourceFile] = newList()
  singleFileForAudit.add(file)
  computeFieldLockSafetyForBuild(singleFileForAudit, cctx.unsafeFieldLockNames)
  // Allocate cross-assembly MemberRef rows for every stdlib `pub func`
  // so that user code calling `Std.X.foo(...)` emits a real
  // `call <memberref>` instead of falling through to the `MObject`
  // arm in `lowerBuiltinOrStaticCallMsil`.  See the matching wire-up
  // in `compileProjectToMsilWithRestoredAndVersion` for the full
  // rationale (mirrors the F# emitter's `resolveStdlibImports` +
  // `emitAssembly` import-table population).
  // Stdlib is always the self-hosted single `Lyric.Stdlib` bundle (D111), so the
  // arity-suffix convention is fixed — no probe of the installed DLL is needed.
  registerStdlibArtifactTokens(cctx, stdlibPkgs)
  seedResultTypeRefs(cctx)

  // Run the aspect weaver before the token pre-scan so that the pre-scan
  // sees the post-weave function list (renamed originals + synthesised
  // wrappers).  `pipeWeave` (over `weaveFileWithDiagsAndTemplates`, not
  // `weaveAspectsMsil`) applies the todo/06 features — `config { }`
  // wiring (#683), `call` ambient prelude (#682), `@inline_template`
  // `args.<field>` rewriting (#681) — during `lyric build`, not just
  // `lyric prove` (#1327), and aborts on any weave-time error
  // (A0042 / A0043 / A0044) so the user sees the weaver-targeted message
  // rather than a downstream codegen error.
  //
  // Unlike the JVM bridges, no pre-typecheck `Weaver.injectWeaveImports`
  // call is needed on the MSIL paths (docs/59 §5.4 flagged the asymmetry):
  // the JVM bundler walks `file.imports` to decide which stdlib packages'
  // bytecode lands in the JAR, so `call.elapsed`'s synthesised
  // `Std.Time.monotonicNanos` calls need the import present before that
  // closure walk — whereas `registerStdlibArtifactTokens` above seeds
  // MemberRef rows for EVERY stdlib `pub func` import-independently, and
  // the weave itself ensures the import on its output for any later
  // consumer.  Verified at runtime on both targets with a `call.elapsed`
  // aspect in a file with no `import Std.Time`.
  //
  val noWeaveFiles: List[String] = newList()
  val weavedFile = match pipeFinishWeave(file, path, noWeaveFiles, stdlibRecs, singleFileTypeArgCallees) {
    case Some(f) -> f
    case None -> return false
  }

  // #5362: synthesize a forwarding thunk for every bare top-level-function
  // value reference before lambda-lifting, so it flows through the same
  // token-counting/lowering machinery as a real lambda literal.
  val fnRefFile = synthesizeBareFuncRefThunksMsil(moduleValInitFuncsMsil(weavedFile))

  // Lambda-lifting: extract ELambda nodes into synthetic __lambda_<i> IFunc items
  // so that addPackageTokens assigns them stable MethodDef tokens before codegen.
  // `@library` extern funcs become P/Invoke methods (D158).
  // A strict program takes its lambda defaults from the typed IR, which builds the lambda at each call that splices one, so the thunk the
  // AST lowering needs (`__lyric_lamdef_<n>`, #8302) would only be a function with no typed body (D1489).
  val strictNoAstMono = skipAstMonoMsil(path)
  val liftedWithErased = pipeCBindingsToFuncs(
    liftLambdasMsil(
      if strictNoAstMono { fnRefFile } else { hoistLambdaDefaults(fnRefFile) },
      tirOwnedItemMsil(cctx, pkgName),
      tirOwnedMemberMsil(cctx, pkgName)
    )
  )
  // A strict program builds no erased member for an in-body method with type parameters of its own (D1485); its contract keeps the member.
  // The members the file drops are dropped before the lambdas are lifted, so the `__lambda_<n>` numbers the lowering counts are the lift's.
  val liftedFile = if strictNoAstMono {
    pipeDropRangeHelpers(
      pipeCBindingsToFuncs(
        liftLambdasMsil(
          pipeDropErasedOwnMembers(fnRefFile),
          tirOwnedItemMsil(cctx, pkgName),
          tirOwnedMemberMsil(cctx, pkgName)
        )
      )
    )
  } else {
    liftedWithErased
  }

  // Pre-scan the AST to assign deterministic MethodDef / FieldDef tokens for
  // same-package types and functions.  The async pre-scan inside it types the
  // awaited calls by the checker's resolved callees, so they are set first.
  useCalleeSitesMsil(cctx, singleFileCalleeSites)
  addPackageTokens(cctx, liftedFile, pkgName)

  // Walk the AST and produce the MSIL package IR.  #6449/#6459: a codegen
  // panic on an unresolvable construct (extern-member typos, unsupported FFI
  // shapes, …) deliberately ESCAPES this bridge — that throw is the
  // bridge's library contract, which `msil_project_bridge_self_test.l`
  // asserts exact messages on directly (the `Jvm.Bridge` convention).
  // Containment into a printed T0119/T0120 diagnostic + structured
  // `EmitResult.diagnostics` entry happens one layer up, in
  // `Lyric.Emitter`'s `msilBridgePanicDiagnostic` boundary.
  //
  // #4898: F0021–F0027, F0034 (external interface conformance + try-catch-as-
  // expression Unit/value mismatch) are a different case — genuine,
  // compile-time-detectable user errors that `codegenMPackage` records on
  // `cctx.diagnostics` instead of panicking.  Report and abort here, the
  // same way the type-checker / mode-checker error lists just above in this
  // pipeline gate the build, instead of proceeding to lower invalid IR.
  useMethodCallAritiesMsil(cctx, singleFileCallArities)
  useMemberRecvClassesMsil(cctx, singleFileOptsRecvOut)
  // The instances of generic functions `Tir.Mono` made, lowered from TIR alone (D975), before any caller is lowered.
  val singleFileInstItems = match singleFileInstUnit {
    case Some(iu) -> tirInstancesMsil(cctx, iu, singleFileInstByHome, singleFileOwnerInsts)
    case None -> {
      val none: List[MPackageItem] = newList()
      none
    }
  }
  // The package skips the AST monomorphiser (strict mode): the AST body of a function the typed IR takes is discarded, and its calls of generics have
  // no AST copy (`deadBodyOrPanicMsil`).
  cctx.deadAstBodies.clear()
  if skipAstMonoMsil(path) {
    cctx.deadAstBodies.add(true)
  }
  val pkg = codegenMPackage(liftedFile, cctx)
  cctx.deadAstBodies.clear()
  for ok in mapKeys(cctx.tirTakenOwners) {
    cctx.tirTakenOwners.remove(ok)
  }
  for ii in singleFileInstItems {
    pkg.items.add(ii)
  }
  if TirLower.censusRequested() and singleFileTirOut.count > 0 {
    printTirCensusMsil(segmentsToString(liftedFile.packageDecl.path.segments), singleFileCensus)
  }
  addTirStrictDiagnosticsMsil(cctx, segmentsToString(liftedFile.packageDecl.path.segments), singleFileCensus)
  if abortOnCodegenDiagnosticsMsil(cctx) {
    return false
  }
  if smHandOffMsil(cctx, smHints) and rerunOk {
    return true
  }

  // Append any closure-class records synthesized while lowering this
  // package's lambdas (#5177) — a single-file compile has exactly one
  // package, so draining once here (after its own tokens are already
  // predicted/emitted) is always correct.
  val closureItems = drainLambdaClosureRecordsMsil(cctx)
  var clzi = 0
  while clzi < closureItems.count {
    pkg.items.add(closureItems[clzi])
    clzi = clzi + 1
  }

  // Determine the entry-point MethodDef token (0 = no entry point / library).
  val entryToken = resolveEntryToken(cctx)

  // Embed the package's Lyric.Contract resource (parsed-by-the-loader
  // JSON describing this assembly's public surface) so downstream
  // restored-dep consumers see the contract via the in-process loader.
  // Empty `packageVersion` falls back to "0.0.0" so ad-hoc compiles
  // without a manifest behave like the legacy path; callers threading
  // a manifest version (#1364) pass the declared semver verbatim and
  // it ends up in the embedded contract.  `file0` is the PRE-mono file
  // (straight out of `pipeExpandAndRewrite`) — `withGenericFuncsForContract`
  // re-attaches its pub generic `IFunc` items (mono strips them from
  // `liftedFile` unconditionally) so the contract carries them, body
  // included (#6363, #6364, #6365).
  val resourceVersion = if packageVersion.length == 0 { "0.0.0" } else { packageVersion }
  val contractSource = if singleFileOptsCheckedOut.count > 0 { singleFileOptsCheckedOut[0] } else { file0 }
  embedLyricContract(
    cctx.lctx,
    withGenericFuncsForContract(contractSource, liftedWithErased),
    "Lyric.Contract",
    resourceVersion
  )
  // #6866, D-progress-941: embed this package's `config { }` field
  // annotations alongside its contract, so a runtime reader (PR 2) can
  // recover them without linking the self-hosted lexer/parser.
  embedLyricAnnotationMeta(cctx.lctx, file0, "Lyric.AnnotationMeta")
  embedLyricInterface(cctx.lctx, singleFileIfaceOut, segmentsToString(file0.packageDecl.path.segments))

  // Lower the package IR to raw PE bytes using the pre-seeded context.
  val bytes = lowerMPackageWithCtx(pkg, cctx.lctx, entryToken)

  // Write the PE to disk.
  writeBytesAtomic(outputPath, bytes)
}

/// One package for `compileProjectToMsil`: `name` is the dotted package name
/// (e.g. "Bug1140.Producer") and `sources` its files' text, in the package's
/// order, each parsed as its own file of the package
/// (`Lyric.Pipeline.pipeParsePackageTo`, docs/19 §4).  `paths[i]` is file
/// `i`'s on-disk path ("" or missing: unknown), which its diagnostics name.
pub record ProjectPackagePayload {
  name: String
  sources: List[String]
  paths: List[String] = newList()
  /// `name` is a manifest entry's, so even a package of one file is held to
  /// it (B0013); otherwise a package of one file takes the name it declares.
  nameFromManifest: Bool = false
  /// The `@cfg` features a package compiled from a dependency's source is
  /// erased with (its own manifest's, #7378); None for the build's.
  features: Option[PackageFeatureSet] = None
  /// `Lyric.Pipeline.MiddleEndOptions.ioForbiddenReason` for the package
  /// (`[layers]`, D149); "" when it may do I/O.
  ioForbiddenReason: String = ""
  /// The proofs a `lyric build --prove` holds for the package (docs/70 §10.3, D1187), recorded in its interface.
  proofs: Option[PackageProofs] = None
}

/// Intermediate carrier used by `compileProjectToMsilWithRestoredAndVersion`'s
/// pre-parse pass.  Holds the post-parse + cfg-erase + alias-rewrite
/// `SourceFile` alongside the dotted package name so the second-pass
/// typecheck loop can index the bundle and build per-package imported-item
/// lists without re-parsing.  `label` carries the SAME resolved diagnostic
/// label the parse phase already computed (#6643): the real on-disk source
/// path when the caller supplied one, else `name` — so the type-check phase
/// (and any later phase) attributes its diagnostics identically to the parse
/// phase instead of re-deriving the label from a separate `paths`/`packages`
/// index lookup (which risks index drift once packages are filtered,
/// reordered, or expanded).
record ParsedUserPkg {
  name: String
  file: SourceFile
  label: String
  // The package's file paths by file id, carried alongside `label` the same
  // way and for the same reason — see the doc comment above.
  files: List[String]
  ioForbiddenReason: String
  proofs: Option[PackageProofs] = None
}

/// Compile a list of packages into ONE bundled .NET PE DLL using the
/// self-hosted MSIL pipeline (#1183, Phase 1 — independent-package bundle).
///
/// Runs the per-package middle-end pipeline (parse → typecheck → modecheck →
/// elaborate → derive → mono → weave → lambda-lift) for every package in
/// `packages` order, accumulates each package's pre-scan tokens into the
/// shared `CodegenCtx`, then lowers every `MPackage` against a single shared
/// `LoweringCtx` and writes one PE.  The bundled assembly is named after
/// `assemblyName` (matching the F# `Emitter.emitProject` convention).
///
/// Returns true on success; false on any parse / mode error, codegen error,
/// or file write failure.  All diagnostics from each pass are printed via
/// `Lyric.DiagnosticUtil` before the bridge returns.
///
/// Phase 1 scope: independent packages only.  Cross-package imports (one
/// package importing another in the same bundle) are deferred to Phase 2 —
/// the call-site resolver in `codegen.l` still treats unknown names as
/// fallback `MObject` calls when the imported package's tokens aren't in
/// `cctx.funcTokens`.  This entry point already gives `Lyric.Emitter.emitProject`
/// a path to bundle multiple independent packages without subprocess-hopping
/// through the F# emitter.
pub func compileProjectToMsil(
  packages: in List[ProjectPackagePayload],
  assemblyName: in String,
  outputPath: in String,
  stdlibSources: in List[String],
): Bool {
  // Backward-compat shim: no feature flags, no restored artifacts.
  val noFeatures: List[String] = newList()
  val noArtifacts: List[SynthesisedArtifact] = newList()
  compileProjectToMsilWithRestored(
    packages,
    assemblyName,
    outputPath,
    stdlibSources,
    noFeatures,
    noFeatures,
    noArtifacts
  )
}

/// Like `compileProjectToMsil` but threads `activeFeatures` /
/// `declaredFeatures` through `Lyric.Cfg.applyCfgErasure` before
/// typecheck.  Items annotated `@cfg(feature = "X")` where `X` is
/// absent from `activeFeatures` are erased; items whose annotation
/// references a feature absent from `declaredFeatures` (when the
/// declared set is non-empty) raise an `F0013` typo warning.
///
/// Mirrors the Phase 4 cfg-erasure path the F# `--internal-project-build`
/// subprocess already implements via `Lyric.Emitter.Cfg.applyCfgErasure`.
/// Tracked in #1183 as the prerequisite that lets `Lyric.Emitter.emitProject`
/// route feature-bearing requests through the in-process bridge instead of
/// the subprocess fallback.
pub func compileProjectToMsilWithFeatures(
  packages: in List[ProjectPackagePayload],
  assemblyName: in String,
  outputPath: in String,
  stdlibSources: in List[String],
  activeFeatures: in List[String],
  declaredFeatures: in List[String],
): Bool {
  // Forwarder: no restored artifacts.  Callers that need them use
  // `compileProjectToMsilWithRestored` directly.
  val noArtifacts: List[SynthesisedArtifact] = newList()
  compileProjectToMsilWithRestored(
    packages,
    assemblyName,
    outputPath,
    stdlibSources,
    activeFeatures,
    declaredFeatures,
    noArtifacts
  )
}

/// Like `compileProjectToMsilWithFeatures`, but also appends any F0021–F0027, F0034
/// codegen-conformance diagnostics (#4898) into `outDiagnostics` on failure —
/// see `compileProjectToMsilWithRestoredAndVersionDiag` for the full
/// rationale and the cross-assembly caveat.  No restored artifacts, no
/// version threading (matches `compileProjectToMsilWithFeatures`'s own
/// scope); callers that need those use
/// `compileProjectToMsilWithRestoredAndVersionDiag` directly.
pub func compileProjectToMsilWithFeaturesDiag(
  packages: in List[ProjectPackagePayload],
  assemblyName: in String,
  outputPath: in String,
  stdlibSources: in List[String],
  activeFeatures: in List[String],
  declaredFeatures: in List[String],
  outDiagnostics: in List[Diagnostic],
): Bool {
  val noArtifacts: List[SynthesisedArtifact] = newList()
  val emptyNugetPaths: List[String] = newList()
  val noDepTemplatePkgs: List[ProjectPackagePayload] = newList()
  val noDefines: List[String] = newList()
  compileProjectToMsilWithRestoredAndVersionDiag(
    packages,
    assemblyName,
    outputPath,
    stdlibSources,
    activeFeatures,
    declaredFeatures,
    noArtifacts,
    emptyNugetPaths,
    "",
    noDepTemplatePkgs,
    noDefines,
    true,
    outDiagnostics
  )
}

/// Like `compileProjectToMsilWithFeatures` but accepts a list of
/// `Lyric.RestoredPackages.SynthesisedArtifact`s for the consumer's
/// restored dependencies and seeds them into `CodegenCtx.restoredArtifacts`.
pub func compileProjectToMsilWithRestored(
  packages: in List[ProjectPackagePayload],
  assemblyName: in String,
  outputPath: in String,
  stdlibSources: in List[String],
  activeFeatures: in List[String],
  declaredFeatures: in List[String],
  restoredArtifacts: in List[SynthesisedArtifact],
): Bool {
  // Forwarder to the version-threading variant with an empty version
  // (legacy `0.0.0.0` Assembly row).
  val noDepTemplatePkgs: List[ProjectPackagePayload] = newList()
  val emptyNugetPaths: List[String] = newList()
  compileProjectToMsilWithRestoredAndVersion(
    packages,
    assemblyName,
    outputPath,
    stdlibSources,
    activeFeatures,
    declaredFeatures,
    restoredArtifacts,
    emptyNugetPaths,
    "",
    noDepTemplatePkgs,
    newList(),
    true
  )
}

/// Like `compileProjectToMsilWithRestored` but accepts a `[package].version`
/// string used for the bundled Assembly row and the embedded
/// `Lyric.Contract.<pkg>` resources.  Empty string → legacy `"0.0.0"`
/// default (see #1364 for the threading plan).
///
/// Each package's `paths` name its files: every diagnostic names the file it
/// is in, at that file's own line (#6610, #6282, docs/63 §9.7), and falls
/// back to the package's name when the path is unknown.
pub func compileProjectToMsilWithRestoredAndVersion(
  packages: in List[ProjectPackagePayload],
  assemblyName: in String,
  outputPath: in String,
  stdlibSources: in List[String],
  activeFeatures: in List[String],
  declaredFeatures: in List[String],
  restoredArtifacts: in List[SynthesisedArtifact],
  nugetAssemblyPaths: in List[String],
  packageVersion: in String,
  depTemplatePkgs: in List[ProjectPackagePayload],
  defines: in List[String],
  contractsEnabled: in Bool = true,
): Bool {
  val noDiagOut: List[Diagnostic] = newList()
  compileProjectToMsilWithRestoredAndVersionDiag(
    packages,
    assemblyName,
    outputPath,
    stdlibSources,
    activeFeatures,
    declaredFeatures,
    restoredArtifacts,
    nugetAssemblyPaths,
    packageVersion,
    depTemplatePkgs,
    defines,
    contractsEnabled,
    noDiagOut
  )
}

/// Like `compileProjectToMsilWithRestoredAndVersion`, but also appends the
/// F0021–F0027, F0034 external-interface-conformance / try-catch-as-expression
/// diagnostics accumulated on the shared `CodegenCtx` (#4898) into
/// `outDiagnostics` on a codegen-level failure, instead of discarding them
/// behind the bare `Bool` return.  `abortOnCodegenDiagnosticsMsil` already
/// prints every one of them to stderr before this returns; `outDiagnostics`
/// lets an in-process caller (a test harness) also assert on the exact code
/// and position without needing to capture stderr from a spawned subprocess
/// — cross-package (cross-assembly) codegen-context field reads are not
/// execution-clean for the self-hosted emitter today (docs/41 §R7,
/// `scripts/stage-selfhosted-compiler.sh`'s header), so a caller that reads
/// `cctx.diagnostics` from a DIFFERENT compiled assembly than the one that
/// populated it (e.g. the CLI's own per-package DLL bundle, as opposed to
/// the single merged `Lyric.Compiler.dll` `lyric test` links) cannot rely on
/// this being correct.  Returns false unchanged; `outDiagnostics` stays
/// empty on every non-codegen failure (parse / typecheck / mode-check /
/// weave), matching the bare function's existing scope.
pub func compileProjectToMsilWithRestoredAndVersionDiag(
  packages: in List[ProjectPackagePayload],
  assemblyName: in String,
  outputPath: in String,
  stdlibSources: in List[String],
  activeFeatures: in List[String],
  declaredFeatures: in List[String],
  restoredArtifacts: in List[SynthesisedArtifact],
  nugetAssemblyPaths: in List[String],
  packageVersion: in String,
  depTemplatePkgs: in List[ProjectPackagePayload],
  defines: in List[String],
  contractsEnabled: in Bool = true,
  outDiagnostics: in List[Diagnostic],
  sink: in DiagSink = printDiagnostics(),
): Bool {
  val hints: Map[String, Int] = newMap()
  var pass = 1
  while true {
    val before = smHintsSumMsil(hints)
    val ok = compileProjectToMsilPass(
      packages,
      assemblyName,
      outputPath,
      stdlibSources,
      activeFeatures,
      declaredFeatures,
      restoredArtifacts,
      nugetAssemblyPaths,
      packageVersion,
      depTemplatePkgs,
      defines,
      contractsEnabled,
      outDiagnostics,
      sink,
      hints,
      pass < smMaxPassesMsil()
    )
    if not ok or smHintsSumMsil(hints) == before or pass >= smMaxPassesMsil() {
      return ok
    }
    pass = pass + 1
  }
  false
}

func compileProjectToMsilPass(
  packages: in List[ProjectPackagePayload],
  assemblyName: in String,
  outputPath: in String,
  stdlibSources: in List[String],
  activeFeatures: in List[String],
  declaredFeatures: in List[String],
  restoredArtifacts: in List[SynthesisedArtifact],
  nugetAssemblyPaths: in List[String],
  packageVersion: in String,
  depTemplatePkgs: in List[ProjectPackagePayload],
  defines: in List[String],
  contractsEnabled: in Bool,
  outDiagnostics: in List[Diagnostic],
  sink: in DiagSink,
  smHints: in Map[String, Int],
  rerunOk: in Bool,
): Bool {
  if packages.count == 0 {
    return false
  }

  // Phase 0: build the BASE imported-items list — items that every
  // user package can reference unconditionally.  Stdlib and restored-
  // dependency artifacts go here.  Per-package import filtering
  // (#1378's architectural recommendation) only applies to in-bundle
  // user packages: stdlib types like `List` / `Map` and restored
  // record / function references are always in scope because the
  // codegen-side AssemblyRef / TypeRef / MemberRef rows for them are
  // unconditionally seeded into the codegen context.
  //
  // `collectStdlibPackages` parses every `stdlibSources` entry and
  // returns the included items grouped by their declaring package
  // (`Std.Core`, `Std.Encoding`, …).  The
  // codegen-side `registerStdlibArtifactTokens` consumes that group
  // map to allocate cross-assembly MemberRef rows for every
  // user-callable stdlib `pub func`, so `tryDecodeBase64(...)` etc.
  // emit a real `call <memberref>` instruction instead of the
  // `MObject` fall-through that produced `InvalidProgramException`
  // at runtime.
  val fe = match projectFrontEnd(packages, stdlibSources, activeFeatures, declaredFeatures, restoredArtifacts, packageVersion, depTemplatePkgs, defines, "dotnet", sink.collect, sink.located) {
    case Some(f) -> f
    case None -> return false
  }
  val stdlibPkgs = fe.stdlibPkgs
  val baseImportedPkgs = fe.baseImportedPkgs
  val parsedPkgs = fe.parsedPkgs
  val inBundleItems = fe.inBundleItems
  val inBundleImports = fe.inBundleImports
  val baseNames = fe.baseNames

  // Phase 2: typecheck + mode-check + elaborate + derive + mono per
  // package, using a per-package grouped imports view filtered by the
  // package's declared imports.
  // Stdlib pure-Lyric generic `pub func`s, fed to each package's monomorphizer
  // so cross-assembly generic calls (`mapGet`, `unwrapOr`, …) specialise into
  // the consumer bundle instead of erasing their return to `object` (#1727).
  val stdlibGenFuncs = collectStdlibGenericFuncs(stdlibPkgs)
  // In-bundle user package generic pub funcs: same treatment so a test package
  // calling `Validation.toResult(42, [])` specialises `toResult__Int` into its
  // own class rather than hitting the unresolved-call fallback (#2932).
  val inBundleGenFuncs = collectInBundleGenericFuncs(parsedPkgs)
  // Non-generic in-bundle pub funcs: fed to the monomorphizer for type
  // inference only (never added to the specialisation worklist), so a
  // cross-package call like `isErr(connectLocal(...))` can resolve
  // `connectLocal`'s declared return type and specialise the generic
  // `isErr` for the concrete `Result[StorageBucket, StorageError]` instead of
  // calling the type-erased generic (whose `isinst Result_Err<object,object>`
  // never matches the concrete value, so the match falls off and the
  // scrutinee leaks back as the `Bool` result — #3705).
  val inBundleNonGenFuncs = collectInBundleNonGenericFuncs(parsedPkgs)
  // Non-generic stdlib pub funcs: inference-only, same rationale as the
  // in-bundle set below — lets a generic call whose type argument flows
  // through a stdlib return (`unwrapOr(parseUuidOpt(s), nilUuid())`)
  // specialise instead of hitting the unresolved-call fallback (#5196).
  val stdlibNonGenFuncs = collectStdlibNonGenericFuncs(stdlibPkgs)
  // Restored-dependency generic pub funcs: cross-DLL generic calls specialise
  // into the consumer bundle rather than erasing return type to `object` (#1498).
  val restoredGenFuncs = collectRestoredGenericFuncs(restoredArtifacts)
  val allImportedGenFuncs: List[FunctionDecl] = newList()
  var agfi = 0
  while agfi < stdlibGenFuncs.count {
    allImportedGenFuncs.add(stdlibGenFuncs[agfi])
    agfi = agfi + 1
  }
  var agfj = 0
  while agfj < inBundleGenFuncs.count {
    allImportedGenFuncs.add(inBundleGenFuncs[agfj])
    agfj = agfj + 1
  }
  var agfk = 0
  while agfk < restoredGenFuncs.count {
    allImportedGenFuncs.add(restoredGenFuncs[agfk])
    agfk = agfk + 1
  }
  var agfm = 0
  while agfm < inBundleNonGenFuncs.count {
    allImportedGenFuncs.add(inBundleNonGenFuncs[agfm])
    agfm = agfm + 1
  }
  var agfn = 0
  while agfn < stdlibNonGenFuncs.count {
    allImportedGenFuncs.add(stdlibNonGenFuncs[agfn])
    agfn = agfn + 1
  }
  // Inference-only union-case ctor decls (stdlib + in-bundle siblings +
  // restored deps), appended LAST so real functions win the monomorphizer's
  // first-wins name merge (#5604).
  val stdlibUnionCtors = collectStdlibUnionCtorDecls(stdlibPkgs)
  var agfu = 0
  while agfu < stdlibUnionCtors.count {
    allImportedGenFuncs.add(stdlibUnionCtors[agfu])
    agfu = agfu + 1
  }
  val inBundleUnionCtors = collectInBundleUnionCtorDecls(parsedPkgs)
  var agfv = 0
  while agfv < inBundleUnionCtors.count {
    allImportedGenFuncs.add(inBundleUnionCtors[agfv])
    agfv = agfv + 1
  }
  val restoredUnionCtors = collectRestoredUnionCtorDecls(restoredArtifacts)
  var agfw = 0
  while agfw < restoredUnionCtors.count {
    allImportedGenFuncs.add(restoredUnionCtors[agfw])
    agfw = agfw + 1
  }
  // Inference-only `mapGet` intrinsic stub, appended LAST for the same
  // first-wins reason as the union-ctor stubs above.  A stdlib self-build
  // (`stdlibPkgs` and `parsedPkgs` covering the same files, #1435's
  // `baseNames` guard) also collects `Std.Collections.mapGet`'s REAL body
  // via `inBundleGenFuncs` above; that real copy must win the monomorphizer's
  // first-wins merge over this stub, or `mapGet` never gets a specialised
  // copy in the stdlib's own in-bundle call sites and codegen falls back to
  // its inline intrinsic, which crashed at runtime (#6377 investigation —
  // `Std.HttpServer.appendExtraHeaders`'s `InvalidProgramException`).
  val stdlibInferenceOnlyFuncs = collectStdlibInferenceOnlyGenericFuncs(stdlibPkgs)
  var agfx = 0
  while agfx < stdlibInferenceOnlyFuncs.count {
    allImportedGenFuncs.add(stdlibInferenceOnlyFuncs[agfx])
    agfx = agfx + 1
  }
  // Interface decls (in-bundle + stdlib + restored), fed to the monomorphizer
  // for method-call return inference on interface-typed receivers (#3813).
  val allImportedIfaceDecls: List[InterfaceDecl] = newList()
  val inBundleIfaces = collectInBundleInterfaceDecls(parsedPkgs)
  val stdlibIfaces = collectStdlibInterfaceDecls(stdlibPkgs)
  val restoredIfaces = collectRestoredInterfaceDecls(restoredArtifacts)
  var aifi = 0
  while aifi < inBundleIfaces.count {
    allImportedIfaceDecls.add(inBundleIfaces[aifi])
    aifi = aifi + 1
  }
  var aifj = 0
  while aifj < stdlibIfaces.count {
    allImportedIfaceDecls.add(stdlibIfaces[aifj])
    aifj = aifj + 1
  }
  var aifk = 0
  while aifk < restoredIfaces.count {
    allImportedIfaceDecls.add(restoredIfaces[aifk])
    aifk = aifk + 1
  }
  // Record decls (in-bundle + stdlib + restored), fed to the monomorphizer for
  // cross-package field-projection inference (#3813 follow-up).
  val allImportedRecordDecls: List[RecordDecl] = newList()
  val inBundleRecs = collectInBundleRecordDecls(parsedPkgs)
  val stdlibRecs = collectStdlibRecordDecls(stdlibPkgs)
  val restoredRecs = collectRestoredRecordDecls(restoredArtifacts)
  var areci = 0
  while areci < inBundleRecs.count {
    allImportedRecordDecls.add(inBundleRecs[areci])
    areci = areci + 1
  }
  var arecj = 0
  while arecj < stdlibRecs.count {
    allImportedRecordDecls.add(stdlibRecs[arecj])
    arecj = arecj + 1
  }
  var areck = 0
  while areck < restoredRecs.count {
    allImportedRecordDecls.add(restoredRecs[areck])
    areck = areck + 1
  }
  val perPkgFiles: List[SourceFile] = newList()
  // Each package's `methodCallAritiesOut` (#7828), parallel to `perPkgFiles`.
  val perPkgCallArities: List[Map[String, Int]] = newList()
  val perPkgCalleeSites: List[Map[String, String]] = newList()
  val perPkgRecvClasses: List[Map[String, String]] = newList()
  val perPkgTypeArgCallees: List[Map[String, Bool]] = newList()
  // The type-checked, `.copy`-desugared file per package: contract metadata
  // takes generic bodies from it (see `MiddleEndOptions.checkedSourceOut`).
  val perPkgChecked: List[SourceFile] = newList()
  val perPkgIface: List[List[IfaceBuild.IfaceOutcome]] = newList()
  val perPkgTir: List[List[TirBuild.PackageBuild]] = newList()
  val perPkgRange: List[Map[String, String]] = newList()
  val projTirInterner: List[DefPathInterner] = newList()
  projTirInterner.add(newDefPathInterner())
  val perPkgNames: List[String] = newList()
  val projDepDefaults = pipeNewDepDefaults()
  registerRestoredInterfaces(projDepDefaults, restoredArtifacts)
  // Every package sees the same registered set (#7583): build it, and its
  // flat item view, once rather than per package.
  val importedPkgs = perPackageImportedPackages(baseImportedPkgs, inBundleItems, inBundleImports, baseNames)
  val importedItems = flattenImportedItems(importedPkgs)
  val hostIterDlls: List[String] = newList()
  for ra in restoredArtifacts {
    hostIterDlls.add(ra.dllPath)
  }
  for np in nugetAssemblyPaths {
    hostIterDlls.add(np)
  }
  val hostIterIx = newMsilHostIterIndex(hostIterDlls)
  // Collect aspect templates from every package in the bundle before any
  // package is checked, because the weave runs ahead of the check (D392), so
  // cross-package `from`-instance aspects (e.g.
  // `aspect Guard from Lib.Aspects.Validate { matches: ... }`) can
  // resolve their template body.  Only `pub` aspects with an `around` body
  // are collected; same-package private aspects are intentionally excluded
  // (#3414 / D050).  The accumulation is a direct `dest.add` walk — no
  // Map-iteration primitives needed.
  val allTemplates: Map[String, Weaver.CollectedTemplate] = newMap()
  // #7496: which package declares each type name, for the A0047 row-type
  // check — the stdlib and restored packages every package type-checked
  // against, plus every bundle package and path-dependency template source.
  val weaveTypeIndex = pipeTypeOwnerIndex(baseImportedPkgs)
  var tpi = 0
  while tpi < parsedPkgs.count {
    Weaver.collectAspectTemplates(
      parsedPkgs[tpi].file.items,
      parsedPkgs[tpi].name,
      parsedPkgs[tpi].file.imports,
      allTemplates,
      perFileImports(parsedPkgs[tpi].file)
    )
    Weaver.typeOwnerIndexAddFile(weaveTypeIndex, parsedPkgs[tpi].file)
    tpi = tpi + 1
  }
  // Also collect templates from path-dependency source packages (#3498 partial fix).
  // These are pre-compiled dependencies whose source files were passed by the CLI
  // so cross-package `from`-instance aspects can resolve their template bodies.
  var dti = 0
  while dti < depTemplatePkgs.count {
    val dtPkg = depTemplatePkgs[dti]
    val dtParsed = parseDepTemplate(dtPkg, "dotnet", activeFeatures)
    // #6351/#6504: the import-alias rewrite must run over a dependency's
    // template source before collection, exactly as it runs over every
    // in-bundle file (via `pipeExpandAndRewrite`).  A template body is
    // spliced into CONSUMER packages that don't share the dependency's
    // imports, so an alias-qualified (`WebPkg.unauthorized(...)` under
    // `import Web as WebPkg`) or tail-segment-qualified
    // (`Console.error(...)` under `import Std.Console`) reference only
    // resolves post-splice if it was collapsed to the full package FQN
    // here first.  Before this, such woven advice lowered to an
    // "unsupported method" runtime-throw stub — a silent miscompile of
    // every cross-package aspect error path (caught when the T0115
    // ldnull backstop made the class loud).
    val dtRewritten = Aliases.rewriteFile(dtParsed)
    Weaver.collectAspectTemplates(
      dtRewritten.items,
      dtPkg.name,
      dtRewritten.imports,
      allTemplates,
      perFileImports(dtRewritten)
    )
    Weaver.typeOwnerIndexAddFile(weaveTypeIndex, dtRewritten)
    dti = dti + 1
  }

  // The packages are checked each after the packages it imports, so a call that leaves out an argument a dependency declares reads the
  // default that package's interface carries (D482, #10025); the results below are indexed by the manifest's order again afterwards,
  // since entry-point selection is positional (#2885).
  val parsedFiles: List[SourceFile] = newList()
  for pf in parsedPkgs {
    parsedFiles.add(pf.file)
  }
  val checkOrder = match pipeDependencyOrder(sink, parsedFiles) { case Some(o) -> o; case None -> return false }
  var ti = 0
  while ti < parsedPkgs.count {
    val pp: ParsedUserPkg = parsedPkgs[checkOrder[ti]]

    // Middle end through mono (`Lyric.Pipeline` owns the order); the
    // weave runs in Phase 3 below, after aspect templates are collected
    // from every package's post-mono file.  Diagnostics are labelled with
    // `pp.label` (#6643) — the SAME real-on-disk-path-or-package-name
    // label the parse phase above already resolved, carried on
    // `ParsedUserPkg` rather than re-derived, so a type-checker diagnostic
    // (e.g. an unknown-name reference) names the real file exactly like a
    // parse-phase diagnostic for the same single-file project package
    // does, instead of falling back to the bare package name.
    // #7198: see the other `MiddleEndOptions` construction site in this file.
    val projOptsCheckedOut: List[SourceFile] = newList()
    val projOptsRecvOut: Map[String, String] = newMap()
    val projCallArities: Map[String, Int] = newMap()
    val projCalleeSites: Map[String, String] = newMap()
    val projRangeSubjects: Map[String, String] = newMap()
    val projTypeArgCallees: Map[String, Bool] = newMap()
    val projGenericItems: List[Item] = newList()
    val projIfaceOut: List[IfaceBuild.IfaceOutcome] = newList()
    val projTirOut: List[TirBuild.PackageBuild] = newList()
    val projOpts = MiddleEndOptions(
      skipAstMono = skipAstMonoMsil(pp.label),
      genericInterfaces = true,
      carriedHiddenEmitted = true,
      carriedFunctionsOnly = true,
      externIterResolver = msilIterResolver(hostIterIx),
      tcFatal = true,
      tcReport = false,
      pkgLabel = pp.label,
      filePaths = pp.files,
      awaitInTryIsHazard = true,
      bindListLiteralTypes = true,
      awaitAsyncCalls = true,
      contractsEnabled = contractsEnabled,
      checkedSourceOut = projOptsCheckedOut,
      memberRecvClassesOut = projOptsRecvOut,
      foreignRecvClasses = true,
      methodCallAritiesOut = projCallArities,
      calleeSitesOut = projCalleeSites,
      rangeSubjectsOut = projRangeSubjects,
      typeArgCalleesOut = projTypeArgCallees,
      genericItemsOut = projGenericItems,
      foreignValueRecordsOut = newList(),
      arraysAsLists = true,
      ioForbiddenReason = pp.ioForbiddenReason,
      proofs = pp.proofs,
      sink = sink,
      stringSurface = SMSClosed,
      buildInterface = true,
      interfaceTargets = dotnetTarget(),
      interfaceOut = projIfaceOut,
      weaveTemplates = allTemplates,
      weaveTypeIndex = Some(value = weaveTypeIndex),
      depDefaults = projDepDefaults,
      wantTir = true,
      tirOut = projTirOut,
      sharedInterner = projTirInterner
    )
    val monoFile = match pipeCheckAndMono(pp.file, importedPkgs, importedItems, allImportedGenFuncs, allImportedIfaceDecls, allImportedRecordDecls, projOpts) {
      case Some(f) -> f
      case None -> return false
    }

    perPkgFiles.add(monoFile)
    perPkgCallArities.add(projCallArities)
    perPkgCalleeSites.add(projCalleeSites)
    perPkgRecvClasses.add(projOptsRecvOut)
    perPkgTypeArgCallees.add(projTypeArgCallees)
    // The package's generics as another package specialises them carry its elaborated checks (D928, #9466): a
    // later package of this bundle, and a restored consumer through the contract below.
    val checkedForGenerics = if projOptsCheckedOut.count > 0 { projOptsCheckedOut[0] } else { pp.file }
    val elaboratedDecls: List[FunctionDecl] = newList()
    pipeAddElaboratedGenericFuncs(
      checkedForGenerics,
      projGenericItems,
      pp.name,
      pipeOriginImportsOf(pp.file.imports),
      elaboratedDecls
    )
    pipeReplacePackageGenerics(allImportedGenFuncs, pp.name, elaboratedDecls)
    perPkgChecked.add(pipeWithElaboratedGenerics(checkedForGenerics, projGenericItems))
    perPkgIface.add(projIfaceOut)
    perPkgTir.add(projTirOut)
    perPkgRange.add(projRangeSubjects)
    perPkgNames.add(pp.name)

    ti = ti + 1
  }
  restoreManifestOrder(perPkgFiles, checkOrder)
  restoreManifestOrder(perPkgCallArities, checkOrder)
  restoreManifestOrder(perPkgCalleeSites, checkOrder)
  restoreManifestOrder(perPkgRecvClasses, checkOrder)
  restoreManifestOrder(perPkgTypeArgCallees, checkOrder)
  restoreManifestOrder(perPkgChecked, checkOrder)
  restoreManifestOrder(perPkgIface, checkOrder)
  restoreManifestOrder(perPkgTir, checkOrder)
  restoreManifestOrder(perPkgRange, checkOrder)
  restoreManifestOrder(perPkgNames, checkOrder)

  // Phase 3: weave + lambda-lift + token pre-scan for every package against
  // ONE shared cctx — the persistent `nextMethodDefRow` / `nextFieldDefRow`
  // counters in `CodegenCtx` thread row numbering across calls.  The cctx's
  // Assembly row is named after the bundle, not any individual package.
  // `packageVersion` populates the Assembly row's major/minor; empty
  // falls back to 0.0.0.0.
  val pvParts = parseSemverMajorMinor(packageVersion)
  val cctx = newCodegenCtx(assemblyName, restoredArtifacts, nugetAssemblyPaths, pvParts[0], pvParts[1])
  applySmHintsMsil(cctx, smHints, rerunOk)
  for ra in restoredArtifacts {
    cctx.restoredHiddenFuncs.add(ra.packageName, pipeHiddenFunctions(projDepDefaults, ra.packageName))
  }
  // Every package's resolved callees under `<package>|<key>`, for a body
  // specialised from another package's generic (D336).
  var osi = 0
  while osi < perPkgCalleeSites.count {
    for sk in mapKeys(perPkgCalleeSites[osi]) {
      match mapGet(perPkgCalleeSites[osi], sk) {
        // An entry for a body specialised from another package's generic
        // (`foreignCalleeSites`) is already keyed `<origin>|<key>`; a
        // package's own sites carry no `|`.
        case Some(dp) -> cctx.originCalleeSites.add(if sk.contains("|") { sk } else { perPkgNames[osi] + "|" + sk }, dp)
        case None -> ()
      }
    }
    osi = osi + 1
  }
  // #6596: whole-build field-write lock-safety audit, across every in-build
  // package's woven source — must run before ANY package's `lowerRecordMsil`
  // (the codegenMPackage loop below) so the unsafe-name set this build's
  // record fields are locked against is fully populated first.  A record
  // imported from a SEPARATELY restored/precompiled dependency is outside
  // `perPkgFiles` (it has no source here, only compiled metadata) — see
  // `Lyric.ModeChecker.computeFieldLockSafetyForBuild`'s doc comment for why
  // that residual gap is accepted, mirroring V0015's own cross-file scope.
  computeFieldLockSafetyForBuild(perPkgFiles, cctx.unsafeFieldLockNames)
  // Allocate cross-assembly AssemblyRef / TypeRef / MemberRef rows for
  // every `pub func` declared in the stdlib so that user code which
  // calls `Std.X.foo(...)` (e.g. `Std.Encoding.tryDecodeBase64`)
  // emits a real `call <memberref>` instruction instead of falling
  // through to the `MObject` arm in `lowerBuiltinOrStaticCallMsil`
  // (which previously produced an unbalanced operand stack and an
  // `InvalidProgramException` at runtime).  Mirrors the F# emitter's
  // `resolveStdlibImports` + `emitAssembly` import-table population.
  //
  // Runs BEFORE restored-artifact registration so the stdlib type
  // surface (`Std.Core.Result`, `Std.Core.Option`, …) is in
  // `ffiTypeRefs` / `typeFqnByName` when a restored artifact's member
  // signatures reference it.  A restored interface method returning
  // `Result[T, E]` would otherwise resolve the return type to `MObject`
  // (TypeRef miss), so the consumer's `match` on the call result saw a
  // bare `object` scrutinee and panicked "match not exhaustive" (#1602).
  // Stdlib registration is self-contained — it never references a
  // restored type — so this reorder is safe.
  //
  // Filter `stdlibPkgs` to exclude any package whose name matches an
  // in-bundle user package — otherwise registering MemberRefs for
  // `Std.Encoding` when COMPILING `Std.Encoding` itself (as happens
  // during stdlib bundle precompile) would clash with the
  // `addPackageTokens` MethodDef registration that follows.  In
  // practice the bridge today never sees the stdlib being compiled
  // (the F# emitter handles that), but the guard makes the bridge
  // robust to a future refactor that routes stdlib compilation
  // through the in-process path.
  // Stdlib is always the self-hosted single `Lyric.Stdlib` bundle (D111): the
  // arity-suffix convention is fixed, so no installed-DLL probe is needed.
  registerStdlibArtifactTokens(cctx, filterStdlibPkgsByBundle(stdlibPkgs, perPkgNames))
  seedResultTypeRefs(cctx)
  // Seed cross-package symbol tables with the restored artifacts' type
  // surface so the per-package addPackageTokens pre-scan sees restored
  // types as first-class lookups.
  registerRestoredArtifactTokens(cctx)

  // Pre-register all in-bundle user-type names as FQN candidates (seeding both
  // `typeFqnByName` and `typeFqnCandidates` via `registerTypeFqnCandidate`) so
  // cross-package type references resolve correctly regardless of package
  // processing order.  `cmdTestManifest` in cli.l places the test package FIRST
  // in allPkgs (so its synthesised main() wins the entry-point slot), which means
  // addPackageTokens for the test package runs before addPackageTokens for the
  // library packages.  Any specialised function placed in the test package (e.g.
  // toResult__Int synthesised from Validation.toResult[T]) carries unqualified
  // type refs (e.g. TRef ["ValidationError"]) whose FQN must resolve via these
  // maps.  Without this pre-pass the lookup falls back to pkgName + "." + seg,
  // producing the wrong FQN (e.g. Validation.ValidationTests.ValidationError) and
  // a "match not exhaustive" panic at run time (#2932; the `typeFqnCandidates`
  // half of the seeding was added in #3332).
  //
  // INVARIANT: first-registered-wins (#2941).  If two in-bundle packages
  // declare a type with the same unqualified name the package iterated first
  // owns the short-name mapping; the second package's type is still reachable
  // via its FQN but not via short-name lookup.  This is intentional: Lyric
  // source code that is ambiguous (two `Error` types in scope) should use
  // fully-qualified names, and the monomorphizer already emits FQNs for
  // specialised copies.  A diagnostic on collision is tracked in #2941.
  var prtpi = 0
  while prtpi < perPkgFiles.count {
    val prtFile = perPkgFiles[prtpi]
    val prtPkg = perPkgNames[prtpi]
    var prtii = 0
    while prtii < prtFile.items.count {
      // Register the declaring-package FQN as both a short-name mapping
      // (`typeFqnByName`, first-registered-wins) and an ordered candidate
      // (`typeFqnCandidates`, accumulated) via `registerTypeFqnCandidate`.
      // Seeding ONLY `typeFqnByName` (the previous behaviour) left
      // `resolveTypeFqn` — which walks `typeFqnCandidates` — blind to an
      // imported in-bundle type when the consumer package is lowered before
      // the declaring package (the test-package-first ordering).  That made a
      // `match` on a `Result[T, ImportedUserType]` returned from an imported
      // generic call mis-qualify the error type to the consumer package
      // (`Lib.LibTests.VErr` instead of `Lib.VErr`), so the closed-generic
      // `isinst` never matched and the match panicked "not exhaustive" (#3332).
      match prtFile.items[prtii].kind {
        case IRecord(decl) -> registerTypeFqnCandidate(cctx, decl.name, prtPkg + "." + decl.name)
        case IExposedRec(decl) -> registerTypeFqnCandidate(cctx, decl.name, prtPkg + "." + decl.name)
        case IUnion(decl) -> registerTypeFqnCandidate(cctx, decl.name, prtPkg + "." + decl.name)
        case IEnum(decl) -> registerTypeFqnCandidate(cctx, decl.name, prtPkg + "." + decl.name)
        case IInterface(decl) -> registerTypeFqnCandidate(cctx, decl.name, prtPkg + "." + decl.name)
        case IOpaque(decl) -> registerTypeFqnCandidate(cctx, decl.name, prtPkg + "." + decl.name)
        case IDistinctType(decl) -> registerTypeFqnCandidate(cctx, decl.name, prtPkg + "." + decl.name)
        case IProtected(decl) -> registerTypeFqnCandidate(cctx, decl.name, prtPkg + "." + decl.name)
        case _ -> ()
      }
      prtii = prtii + 1
    }
    prtpi = prtpi + 1
  }

  // Pre-seed cctx.funcRetTypes with a Task/Task<T> placeholder for every
  // async SM function in the WHOLE bundle, before any package's own
  // addPackageTokens pass runs.  Without this, an `async func` that
  // `await`s a call to a function declared in a LATER package (per
  // `[project.packages]` order) sees an unresolved return type when ITS
  // OWN package's addPackageTokens predicts its SM class's field count —
  // isTaskTypeMsil rejects the unresolved type, so the awaiter field the
  // real codegen (which runs only after every package has gone through
  // addPackageTokens) DOES emit goes uncounted, silently shifting every
  // FieldDef/MethodDef token predicted for every later package by one
  // (#5177).
  preSeedBundleAsyncRetTypesMsil(cctx, perPkgFiles, perPkgNames)

  // Every package's type names and generic arities, in bundle order, before
  // any package is tokenised (see `preRegisterPackageTypeNames`).
  var pri = 0
  while pri < perPkgFiles.count {
    preRegisterPackageTypeNames(cctx, perPkgFiles[pri], segmentsToString(perPkgFiles[pri].packageDecl.path.segments))
    pri = pri + 1
  }

  // The bundle's TIR: one `?` pass and one `Tir.Mono` run over every package that built (D975), then the instances of
  // generic functions, lowered once every package's rows are reserved and before any caller is lowered.  It is built before any
  // package is lifted or tokenised, because which functions the typed IR holds decides which lambdas are lifted (D1515).
  val projTirBuilds: List[TirBuild.PackageBuild] = newList()
  val projTirWrapping: Map[String, Bool] = newMap()
  val projTirReleaseElided: Map[String, Bool] = newMap()
  val projTirDeclared: Map[String, String] = newMap()
  val projTirRange: Map[String, Map[String, String]] = newMap()
  var tbi = 0
  while tbi < perPkgFiles.count {
    if perPkgTir[tbi].count > 0 and projTirInterner.count > 0 {
      projTirBuilds.add(perPkgTir[tbi][0])
      projTirDeclared.add(perPkgTir[tbi][0].pkg.name, segmentsToString(perPkgFiles[tbi].packageDecl.path.segments))
      projTirWrapping.add(perPkgTir[tbi][0].pkg.name, hasWrappingArith(perPkgFiles[tbi]))
      projTirRange.add(perPkgTir[tbi][0].pkg.name, perPkgRange[tbi])
      projTirReleaseElided.add(perPkgTir[tbi][0].pkg.name, releaseElides(perPkgFiles[tbi].fileAnnotations))
    }
    tbi = tbi + 1
  }
  val noDeps: List[TirBuild.PackageBuild] = newList()
  val projTirDeps: List[TirBuild.PackageBuild] = if projTirInterner.count > 0 and projTirBuilds.count > 0 {
    val seeds: List[String] = newList()
    seeds.add("Std.Core")
    seeds.add("Std.Collections")
    for pp in parsedPkgs {
      for im in pp.file.imports {
        seeds.add(segmentsToString(im.path.segments))
      }
    }
    msilStdlibTirBuilds(stdlibPkgs, seeds, projTirInterner[0], projDepDefaults, msilIterResolver(hostIterIx))
  } else {
    noDeps
  }
  val projTirBundle = if projTirInterner.count > 0 {
    msilBundleTir(
      projTirInterner[0],
      projTirBuilds,
      projTirWrapping,
      projTirReleaseElided,
      projTirDeclared,
      contractsEnabled,
      projTirDeps,
      projDepDefaults,
      projTirRange
    )
  } else {
    msilBundleTir(
      newDefPathInterner(),
      projTirBuilds,
      projTirWrapping,
      projTirReleaseElided,
      projTirDeclared,
      contractsEnabled,
      noDeps,
      projDepDefaults,
      projTirRange
    )
  }
  if projTirBundle.monoDiags.count > 0 {
    val monoFiles: List[String] = newList()
    val _ = pipeGateTo(sink, "", monoFiles, projTirBundle.monoDiags)
    for d in projTirBundle.monoDiags {
      outDiagnostics.add(d)
    }
    return false
  }
  for un in mapKeys(projTirBundle.units) {
    match mapGet(projTirBundle.units, un) {
      case Some(u) -> cctx.tirUnits.add(un, u)
      case None -> ()
    }
  }

  val liftedFiles: List[SourceFile] = newList()
  var li = 0
  while li < perPkgFiles.count {
    // `pipeWeave` ships the todo/06 features (config wiring #683, call
    // prelude #682, `@inline_template` args.<field> #681) through
    // `lyric build` for every package in the bundle, resolves
    // cross-package `from`-instance aspects against the templates
    // collected above (#3414), and aborts on weave-time errors
    // (A0042 / A0043 / A0044).
    // #6826: label with the SAME `parsedPkgs[li].label`/`.files` the
    // typecheck phase above already resolved (mirroring `#6643`'s
    // `pp.label` precedent) instead of a hardcoded `""`/empty pair — a
    // weave-time diagnostic (A0042/A0043/A0044) in a multi-file MSIL
    // project package must name the real file exactly like the JVM
    // bridge's equivalent already does (JVM routes weave through
    // `Lyric.Pipeline.pipeMiddleEnd`, which threads `opts.pkgLabel`/
    // `opts.filePaths` unconditionally; this bundle's weave runs as a
    // separate phase 3 loop, split from `pipeCheckAndMono` above so
    // aspect templates from every package's post-mono file are collected
    // first — see the comment on this loop above — so it must re-supply
    // the label/files pair itself). `perPkgFiles[li]` and
    // `parsedPkgs[li]` are the SAME index by construction (the loop
    // building `perPkgFiles` above iterates `parsedPkgs` 1:1 with no
    // filtering).
    // #6702: `allImportedRecordDecls` is the same cross-file/cross-package
    // record list already threaded into `pipeCheckAndMono` above (it
    // includes in-bundle sibling packages via `inBundleRecs`), reused here
    // so a bundle package's `impl` block targeting a record declared in a
    // DIFFERENT package resolves its target's own fields in the
    // await-hoist.
    val weaved = match pipeFinishWeave(perPkgFiles[li], parsedPkgs[li].label, parsedPkgs[li].files, allImportedRecordDecls, perPkgTypeArgCallees[li], sink) {
      case Some(f) -> f
      case None -> return false
    }
    // #5362: see the matching single-file comment above.
    val fnRefPkgFile = synthesizeBareFuncRefThunksMsil(moduleValInitFuncsMsil(weaved))
    val strictPkgNoAstMono = skipAstMonoMsil(parsedPkgs[li].label)
    val liftedWithErased = pipeCBindingsToFuncs(
      liftLambdasMsil(
        if strictPkgNoAstMono { fnRefPkgFile } else { hoistLambdaDefaults(fnRefPkgFile) },
        tirOwnedItemMsil(cctx, segmentsToString(weaved.packageDecl.path.segments)),
        tirOwnedMemberMsil(cctx, segmentsToString(weaved.packageDecl.path.segments))
      )
    )
    // A strict package builds no erased member for an in-body method with type parameters of its own (D1485); its contract keeps the member.
    val lifted = if strictPkgNoAstMono {
      pipeDropRangeHelpers(
        pipeCBindingsToFuncs(
          liftLambdasMsil(
            pipeDropErasedOwnMembers(fnRefPkgFile),
            tirOwnedItemMsil(cctx, segmentsToString(weaved.packageDecl.path.segments)),
            tirOwnedMemberMsil(cctx, segmentsToString(weaved.packageDecl.path.segments))
          )
        )
      )
    } else {
      liftedWithErased
    }
    // #6547: key every token this pre-scan registers by the package's OWN
    // `package X` declaration, not `perPkgNames[li]` (the caller-supplied
    // `ProjectPackagePayload.name`/label).  `codegenMPackage` independently
    // derives its `pkgName` — and hence `fctx.pkgName`, which every bare
    // same-package call site's FQN lookup (`fctx.pkgName + "." + funcName`)
    // is keyed on — from `file.packageDecl.path.segments` (codegen.l
    // `codegenMPackage`).  Every real caller keeps `ProjectPackagePayload.name`
    // equal to the declared package (see `extractPackageName`'s doc comment
    // in `Lyric.Emitter`), so this is a no-op for them; a caller that lets
    // the two diverge (e.g. a test harness using a distinct on-disk-path
    // label) previously registered tokens under a key body codegen's own
    // lookup could never match, silently miscompiling until #6547's
    // caller-side strict check turned the miss into a hard "no function
    // token could be resolved" panic instead.
    val declaredPkgName = segmentsToString(lifted.packageDecl.path.segments)
    // The package's resolved callees, for the default expressions its
    // functions register (`qualifyDefaultCalleesMsil`).
    useCalleeSitesMsil(cctx, perPkgCalleeSites[li])
    addPackageTokens(cctx, lifted, declaredPkgName)
    // Project-as-DLL embedding: each package's contract goes in its
    // own `Lyric.Contract.<Pkg>` resource so the in-process loader can
    // surface them per-package (matching the F# bundled-DLL layout).
    // `packageVersion` carries the manifest's `[package].version` for
    // the bundle; per-package versioning is out of scope for #1364 and
    // tracked separately.  `perPkgChecked[li]` is this package's
    // PRE-mono file (type-checked, `.copy` desugared) — `withGenericFuncsForContract` re-attaches its pub
    // generic `IFunc` items (mono strips them from `lifted`
    // unconditionally) so the contract carries them, body included
    // (#6363, #6364, #6365).
    val bundleVer = if packageVersion.length == 0 { "0.0.0" } else { packageVersion }
    embedLyricContract(
      cctx.lctx,
      withGenericFuncsForContract(perPkgChecked[li], liftedWithErased),
      "Lyric.Contract." + perPkgNames[li],
      bundleVer
    )
    // #6866, D-progress-941: per-package annotation metadata, matching the
    // per-package `Lyric.Contract.<Pkg>` embedding above.
    embedLyricAnnotationMeta(cctx.lctx, parsedPkgs[li].file, "Lyric.AnnotationMeta." + perPkgNames[li])
    embedLyricInterface(cctx.lctx, perPkgIface[li], perPkgNames[li])
    liftedFiles.add(lifted)
    li = li + 1
  }

  // Phase 4: codegen each package into an MPackage against the same cctx.
  // #6449/#6459: codegen panics escape (the bridge's library contract) —
  // see the single-file call site's comment above.  #4898: F0021–F0027, F0034
  // diagnostics accumulate on the shared `cctx` across every package in the
  // bundle.  #6598: the gate is checked INSIDE the loop, immediately after
  // each package's codegen call, so the build aborts on the first package
  // that produces diagnostics instead of continuing to codegen subsequent
  // packages against the shared `cctx`'s now-inconsistent TypeRef/MPImpl
  // state left behind by the bad package (e.g. an invalid `impl` records
  // F0034 but `validateExternImplConformanceMsil` returns normally and
  // codegen proceeds to `lowerMImpl` the bad row anyway).  #6599: the
  // per-package gate labels every reported diagnostic with the real
  // on-disk path when known (falling back to the bare package name
  // otherwise) via `abortOnCodegenDiagnosticsMsilInFiles`, which also
  // names the file it is in for a multi-file project package (#6824 item
  // 2, #7034 fix) — `parsedPkgs[ci]` is the
  // SAME index as `liftedFiles[ci]`/`perPkgNames[ci]` (both built 1:1 from
  // `parsedPkgs` with no filtering; see the comment on the `li` loop
  // above), and `parsedPkgs[ci].label` is the SAME real-path-or-name field
  // the middle-end gate above (`pkgLabel = pp.label`) already uses for
  // this exact package index — using the bare `perPkgNames[ci]` here
  // instead left a single-file package's F0021–F0027/F0034 diagnostics
  // falling back to the bare package name even when the real path was
  // already known.
  val mpkgs: List[MPackage] = newList()
  val projInstItems = match projTirBundle.instUnit {
    case Some(iu) -> tirInstancesMsil(cctx, iu, projTirBundle.byHome, projTirBundle.ownerInsts)
    case None -> {
      val none: List[MPackageItem] = newList()
      none
    }
  }
  var ci = 0
  while ci < liftedFiles.count {
    useMethodCallAritiesMsil(cctx, perPkgCallArities[ci])
    useCalleeSitesMsil(cctx, perPkgCalleeSites[ci])
    useMemberRecvClassesMsil(cctx, perPkgRecvClasses[ci])
    val tirPkgName = segmentsToString(liftedFiles[ci].packageDecl.path.segments)
    val tirCensus = match mapGet(projTirBundle.censuses, tirPkgName) {
      case Some(cs) -> cs
      case None -> TirLower.newTirCensus()
    }
    cctx.deadAstBodies.clear()
    if skipAstMonoMsil(parsedPkgs[ci].label) {
      cctx.deadAstBodies.add(true)
    }
    val mpkg = codegenMPackage(liftedFiles[ci], cctx)
    cctx.deadAstBodies.clear()
    for ok in mapKeys(cctx.tirTakenOwners) {
      cctx.tirTakenOwners.remove(ok)
    }
    if TirLower.censusRequested() and perPkgTir[ci].count > 0 {
      printTirCensusMsil(tirPkgName, tirCensus)
    }
    addTirStrictDiagnosticsMsil(cctx, tirPkgName, tirCensus)
    mpkgs.add(mpkg)
    if abortOnCodegenDiagnosticsMsilInFiles(cctx, parsedPkgs[ci].label, parsedPkgs[ci].files, sink) {
      var cdi = 0
      while cdi < cctx.diagnostics.count {
        outDiagnostics.add(cctx.diagnostics[cdi])
        cdi = cdi + 1
      }
      return false
    }
    ci = ci + 1
  }
  if smHandOffMsil(cctx, smHints) and rerunOk {
    return true
  }

  // Append every closure-class record synthesized while lowering ANY
  // package's lambdas onto the LAST package, once, only after every
  // package's own items (and every package's addPackageTokens-predicted
  // MethodDef/FieldDef tokens) are already finalized (#5177).
  // `cctx.lambdaClosureRecordList` is shared across the whole bundle;
  // draining it per-package (the previous behaviour) re-emitted earlier
  // packages' closures into every later package too, and — even once
  // de-duplicated — positioned each package's own closures "in between"
  // packages, a position addPackageTokens's prediction pass has no way to
  // account for (a closure class is synthesized during expression lowering,
  // never visible to the source-level pre-scan).  Draining exactly once,
  // at the very end, means no package's predicted tokens ever need to
  // account for a closure row landing before them.
  if mpkgs.count > 0 {
    for ii in projInstItems {
      mpkgs[mpkgs.count - 1].items.add(ii)
    }
    val closureItems = drainLambdaClosureRecordsMsil(cctx)
    var clzi = 0
    while clzi < closureItems.count {
      mpkgs[mpkgs.count - 1].items.add(closureItems[clzi])
      clzi = clzi + 1
    }
  }

  // Phase 5: pick an entry point.  When any package defined a `main` function
  // the pre-scan stored its MethodDef token on `cctx.funcTokens` under the
  // simple name "main"; otherwise the bundle is a library (token 0).
  val entryToken = resolveEntryToken(cctx)

  // Phase 6: lower all MPackages into a single PE against the shared lctx.
  val bytes = lowerMPackagesWithCtx(mpkgs, cctx.lctx, entryToken)

  writeBytesAtomic(outputPath, bytes)
}

// ── Host iteration protocol of extern types (D302) ───────────────────────────
//
// A `for` over an `extern type` of no type parameters or of two or more binds
// the element type the CLR type's `IEnumerable<T>` declares.  The checker is
// target-agnostic and cannot read assemblies, so this reads the reference
// pack (plus any restored or NuGet DLLs) through a resolver the check asks, and hands the
// resolver in `MiddleEndOptions.externIterResolver`, asked only for the types a
// `for` iterates.
func iterElemOfSig(sig: in Mdr.SigType): ExternIterElem {
  match sig {
    case Mdr.STVar(i) -> EIEArg(index = i)
    case Mdr.STMVar(i) -> EIEMArg(index = i)
    case Mdr.STPrim(b) -> {
      if b == 0x02 {
        EIEPrim(name = "Bool")
      } else if b == 0x05 {
        EIEPrim(name = "Byte")
      } else if b == 0x08 {
        EIEPrim(name = "Int")
      } else if b == 0x0A {
        EIEPrim(name = "Long")
      } else if b == 0x0D {
        EIEPrim(name = "Double")
      } else if b == 0x0E {
        EIEPrim(name = "String")
      } else {
        EIEHost(hostName = iterPrimHostName(b), args = newList())
      }
    }
    case Mdr.STNamed(fqn, _) -> EIEHost(hostName = externHostBase(fqn), args = newList())
    case Mdr.STNamedGenericInst(fqn, _, args) -> {
      val conv: List[ExternIterElem] = newList()
      for a in args {
        conv.add(iterElemOfSig(a))
      }
      EIEHost(hostName = externHostBase(fqn), args = conv)
    }
    // An array of `E` is the array name applied to `E` (D472), the name `hostArrayName` is in `Lyric.Tir.Build`
    // (which this package does not import); a pointer or by-reference type has no argument.
    case Mdr.STSzArray(e) -> {
      val elem: List[ExternIterElem] = newList()
      elem.add(iterElemOfSig(e))
      EIEHost(hostName = "an array, pointer or by-reference type", args = elem)
    }
    case _ -> EIEHost(hostName = "an array, pointer or by-reference type", args = newList())
  }
}

func iterPrimHostName(b: in Int): String {
  if b == 0x03 {
    "System.Char"
  } else if b == 0x04 {
    "System.SByte"
  } else if b == 0x06 {
    "System.Int16"
  } else if b == 0x07 {
    "System.UInt16"
  } else if b == 0x09 {
    "System.UInt32"
  } else if b == 0x0B {
    "System.UInt64"
  } else if b == 0x0C {
    "System.Single"
  } else if b == 0x18 {
    "System.IntPtr"
  } else if b == 0x19 {
    "System.UIntPtr"
  } else {
    "System.Object"
  }
}

/// The per-compilation assembly indexes the resolver reads: the
/// type-to-assembly and assembly-to-path maps over the reference pack and the
/// given restored DLLs, built on the first lookup, and the parsed images.
pub record MsilHostIterIndex {
  typeIndex: Map[String, String]
  pathIndex: Map[String, String]
  parsedPaths: List[String]
  parsed: List[Mdr.MdrParsedAssembly]
  extraDlls: List[String]
  ready: List[Bool]
  answered: Map[String, Bool]
  known: Map[String, ExternIterInfo]
  bases: Map[String, List[String]]
  basesAnswered: Map[String, Bool]
  members: Map[String, ExternMemberType]
  membersAnswered: Map[String, Bool]
  memberSigs: Map[String, List[ExternMemberSig]]
  memberSigsAnswered: Map[String, Bool]
}

pub func newMsilHostIterIndex(extraDlls: in List[String]): MsilHostIterIndex {
  MsilHostIterIndex(
    typeIndex = newMap(),
    pathIndex = newMap(),
    parsedPaths = newList(),
    parsed = newList(),
    extraDlls = extraDlls,
    ready = newList(),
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

func ensureMsilHostIterIndex(ix: in MsilHostIterIndex): Unit {
  if ix.ready.count > 0 {
    return
  }
  ix.ready.add(true)
  match Mdr.refPackDir() {
    case Some(dir) -> {
      val asms = Mdr.enumRefAssemblies(dir)
      var i = 0
      while i < asms.count {
        Mdr.addAssemblyToIndexes(ix.typeIndex, ix.pathIndex, asms[i])
        i = i + 1
      }
    }
    case None -> ()
  }
  var j = 0
  while j < ix.extraDlls.count {
    if ix.extraDlls[j].length > 0 {
      Mdr.addAssemblyToIndexes(ix.typeIndex, ix.pathIndex, ix.extraDlls[j])
    }
    j = j + 1
  }
}

impl ExternIterResolver for MsilHostIterIndex {
  func resolveIter(clrName: in String, arity: in Int): Option[ExternIterInfo] {
    if not self.answered.containsKey(clrName) {
      self.answered.add(clrName, true)
      ensureMsilHostIterIndex(self)
      val r = Mdr.iterProtocolOfExtern(self.parsedPaths, self.parsed, self.typeIndex, self.pathIndex, clrName, arity)
      if r.typed {
        self.known.add(clrName, EIIElem(elem = iterElemOfSig(r.elem)))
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
      ensureMsilHostIterIndex(self)
      match Mdr.hostSupertypesOfExtern(self.parsedPaths, self.parsed, self.typeIndex, self.pathIndex, clrName) {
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
      ensureMsilHostIterIndex(self)
      match Mdr.hostMemberReturnsOfExtern(self.parsedPaths, self.parsed, self.typeIndex, self.pathIndex, clrName, member, argc, isProperty) {
        case Some(sigs) -> {
          val results: List[ExternMemberType] = newList()
          for sg in sigs {
            match sg {
              case Mdr.STPrim(b) -> if b == 0x01 {
                results.add(EMTVoid)
              } else if b == 0x03 {
                results.add(EMTType(elem = EIEPrim(name = "Char")))
              } else if b == 0x0E {
                results.add(EMTType(elem = EIEHost(hostName = "System.String", args = newList())))
              } else {
                results.add(EMTType(elem = iterElemOfSig(sg)))
              }
              case _ -> results.add(EMTType(elem = iterElemOfSig(sg)))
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
      ensureMsilHostIterIndex(self)
      match Mdr.hostMemberSigsOfExtern(self.parsedPaths, self.parsed, self.typeIndex, self.pathIndex, clrName, member, argc, isProperty) {
        case Some(infos) -> {
          val sigs: List[ExternMemberSig] = newList()
          for inf in infos {
            val ps: List[ExternIterElem] = newList()
            for p in inf.params {
              ps.add(iterElemOfSig(p))
            }
            val ret = match inf.ret {
              case Mdr.STPrim(b) -> if b == 0x01 { EMTVoid } else { EMTType(elem = iterElemOfSig(inf.ret)) }
              case _ -> EMTType(elem = iterElemOfSig(inf.ret))
            }
            sigs.add(
              ExternMemberSig(
                isStatic = inf.isStatic,
                params = ps,
                ret = ret,
                isField = inf.isField,
                optionalTrailing = inf.optionalTrailing,
                genericArity = inf.genericArity
              )
            )
          }
          self.memberSigs.add(key, sigs)
        }
        case None -> ()
      }
    }
    mapGet(self.memberSigs, key)
  }

  func resolveIsAbstract(clrName: in String): Option[Bool] {
    None
  }
}

/// The resolver a check reads the reference pack (and restored DLLs) through,
/// as the one-element list `MiddleEndOptions.externIterResolver` takes.
pub func msilIterResolver(ix: in MsilHostIterIndex): List[ExternIterResolver] {
  val rs: List[ExternIterResolver] = newList()
  rs.add(ix)
  rs
}

/// What a dotnet build of one source file rejects it for, as
/// `compileToMsilWithVersion` would reach it, without compiling anything:
/// every diagnostic of the passes up to and including the mode check,
/// attributed to `path`, and never printed.  The passes before the type
/// check stop at the first error (#8227).  The other targets' checks are
/// their own bridges' (`Jvm.Bridge.checkProjectTypesJvm`,
/// `Lyric.LlvmBridge.checkSourceTypesNative`, #8311).
pub func checkSourceTypes(
  source: in String, stdlibSources: in List[String], defines: in List[String], path: in String
): List[DiagUtil.LocatedDiagnostic] {
  val noFeatures: List[String] = newList()
  checkSourceTypesForFeatures(source, stdlibSources, defines, path, noFeatures, noFeatures)
}

/// `checkSourceTypes` for a build whose `@cfg` erasure has the active
/// features `activeFeatures` and the manifest-declared `declaredFeatures`
/// (a single file built under a manifest's `[features]`, D182).
pub func checkSourceTypesForFeatures(
  source: in String,
  stdlibSources: in List[String],
  defines: in List[String],
  path: in String,
  activeFeatures: in List[String],
  declaredFeatures: in List[String],
): List[DiagUtil.LocatedDiagnostic] {
  val located: List[DiagUtil.LocatedDiagnostic] = newList()
  val noFiles: List[String] = newList()
  val cfgFile = match frontEndParse(true, "dotnet", source, activeFeatures, declaredFeatures, BD.decodeDefines(defines), path, noFiles, located) {
    case Some(f) -> f
    case None -> return located
  }
  val weWires: Map[String, WireExpand.CollectedWireTemplate] = newMap()
  val weConfigs: Map[String, WireExpand.CollectedConfigTemplate] = newMap()
  WireExpand.collectWireTemplates(
    cfgFile.items,
    segmentsToString(cfgFile.packageDecl.path.segments),
    weWires,
    weConfigs
  )
  val plugins: Map[String, PluginExpand.PluginPackage] = newMap()
  PluginExpand.collectPluginPackage(cfgFile, plugins)
  val rewritten = match frontEndExpand(true, "dotnet", cfgFile, weWires, weConfigs, plugins, path, noFiles, located) {
    case Some(f) -> f
    case None -> return located
  }
  val checkedFile = resolveTypeAliasesMsil(rewritten)
  val stdPkgs = stdlibImportedPackages(collectStdlibPackages(stdlibSources))
  val _ = pipeCheckFront(
    checkedFile,
    stdPkgs,
    checkOptions(path, noFiles, "", msilIterResolver(newMsilHostIterIndex(newList()))),
    collectDiagnostics(located)
  )
  located
}

/// Make the package interfaces the restored dependencies embed (`Lyric.Interface.<Pkg>`
/// resources, docs/70 §9.6) readable to the packages checked against them: a call that leaves out
/// an argument a restored package declares takes the default its interface carries (D482).  An
/// assembly that cannot be read, or carries none, contributes nothing: the call is then counted.
func registerRestoredInterfaces(store: in TirBuild.DepDefaults, restoredArtifacts: in List[SynthesisedArtifact]) {
  val prefix = "Lyric.Interface."
  for ra in restoredArtifacts {
    match Mdr.openResourceImage(ra.dllPath) {
      case Some(ri) -> {
        for name in Mdr.resourceNamesIn(ri) {
          if name.length >= prefix.length and name.substring(0, prefix.length) == prefix {
            match Mdr.tryReadResourceIn(ri, name) {
              case Some(bytes) -> TirBuild.registerInterface(
                store,
                name.substring(prefix.length, name.length - prefix.length),
                bytes
              )
              case None -> ()
            }
          }
        }
      }
      case None -> ()
    }
  }
}

// The middle-end options a dotnet build checks a package with, as far as the
// passes up to the mode check read them.
func checkOptions(
  label: in String,
  files: in List[String],
  ioForbiddenReason: in String,
  externIter: in List[ExternIterResolver],
): MiddleEndOptions {
  MiddleEndOptions(
    externIterResolver = externIter,
    genericInterfaces = true,
    tcFatal = true,
    tcReport = false,
    pkgLabel = label,
    filePaths = files,
    awaitInTryIsHazard = true,
    bindListLiteralTypes = true,
    awaitAsyncCalls = true,
    contractsEnabled = true,
    checkedSourceOut = newList(),
    memberRecvClassesOut = newMap(),
    methodCallAritiesOut = newMap(),
    typeArgCalleesOut = newMap(),
    genericItemsOut = newList(),
    foreignValueRecordsOut = newList(),
    ioForbiddenReason = ioForbiddenReason,
    arraysAsLists = true,
    carriedHiddenEmitted = true,
    carriedFunctionsOnly = true
  )
}

/// The standard library's packages parsed from `stdlibSources` and shaped as a
/// build's type check imports them (`checkSourceTypesForFeatures`), for a
/// caller that checks a document itself and needs its result (the language
/// server).
pub func stdlibImportedPackagesFromSources(stdlibSources: in List[String]): List[ImportedPackage] {
  stdlibImportedPackages(collectStdlibPackages(stdlibSources))
}

/// Each standard-library package as the type checker imports it.
func stdlibImportedPackages(stdlibPkgs: in List[StdlibPkg]): List[ImportedPackage] {
  val importedPkgs: List[ImportedPackage] = newList()
  for sp in stdlibPkgs {
    importedPkgs.add(
      ImportedPackage(
        name = sp.name,
        stdlib = true,
        items = sp.items,
        imports = sp.imports,
        wholeImports = sp.wholeImports,
        importDecls = sp.importDecls,
        reexports = sp.reexports
      )
    )
  }
  importedPkgs
}

/// A project's packages parsed, `@cfg`-erased, template-expanded and
/// rewritten for the type checker, with what they import: the front of
/// `compileProjectToMsilWithRestoredAndVersionDiag`, shared with
/// `checkProjectTypes`.
record ProjectFrontEnd {
  stdlibPkgs: List[StdlibPkg]
  baseImportedPkgs: List[ImportedPackage]
  parsedPkgs: List[ParsedUserPkg]
  inBundleItems: Map[String, List[Item]]
  inBundleImports: Map[String, List[ImportDecl]]
  baseNames: Map[String, Bool]
}

/// The project front end.  With `collect`, each pass's diagnostics are
/// attributed and appended to `located` instead of printed.  None after an
/// error.
func projectFrontEnd(
  packages: in List[ProjectPackagePayload],
  stdlibSources: in List[String],
  activeFeatures: in List[String],
  declaredFeatures: in List[String],
  restoredArtifacts: in List[SynthesisedArtifact],
  packageVersion: in String,
  depTemplatePkgs: in List[ProjectPackagePayload],
  defines: in List[String],
  targetName: in String,
  collect: in Bool,
  located: in List[DiagUtil.LocatedDiagnostic],
): Option[ProjectFrontEnd] {
  val stdlibPkgs = collectStdlibPackages(stdlibSources)
  // Always-in-scope items (stdlib + restored-dep types), grouped by declaring
  // package for scope-aware resolution.  Per-package import filtering (#1378)
  // applies only to in-bundle user packages below; stdlib / restored-dep refs
  // are wired via the codegen-side token tables, kept in sync with this view.
  val baseImportedPkgs = stdlibImportedPackages(stdlibPkgs)
  var ri0 = 0
  while ri0 < restoredArtifacts.count {
    val rItems: List[Item] = newList()
    pipeAddCrossPackageItems(restoredArtifacts[ri0].source, rItems)
    baseImportedPkgs.add(
      ImportedPackage(
        name = segmentsToString(restoredArtifacts[ri0].source.packageDecl.path.segments),
        items = rItems,
        imports = pipeRestoredImportNames(restoredArtifacts[ri0].source, restoredArtifacts[ri0].contract.imports),
        wholeImports = pipeRestoredWholeImportNames(
          restoredArtifacts[ri0].source,
          restoredArtifacts[ri0].contract.wholeImports
        ),
        selectedImports = pipeRestoredSelectedImportNames(
          restoredArtifacts[ri0].source,
          restoredArtifacts[ri0].contract.selectedImports
        ),
        reexports = pipeRestoredReexportNames(restoredArtifacts[ri0].source, restoredArtifacts[ri0].contract.reexports)
      )
    )
    ri0 = ri0 + 1
  }

  // Phase 1a: parse + cfg-erase + alias-rewrite every user package
  // up front so we can build a per-package items map before any
  // typecheck runs.  Doing this in a separate pass over a fresh pass
  // over the input means each user package's typecheck only sees
  // items from packages it actually `import`s (transitively), instead
  // of every earlier-in-the-list package's items.  See #1378's
  // "per-package symbol tables" recommendation; the old flat
  // accumulation was a known gap tracked as #1195.
  val parsedPkgs: List[ParsedUserPkg] = newList()
  // User `--define`s merged beneath the auto-injected well-known `version`
  // (docs/60 §9.2, M1d): the manifest's `[package].version` is the fallback and
  // any `--define version=…` wins (decodeDefines last-wins, #5852 phase C).
  // Hoisted out of the per-package loop since it never varies (#5906).
  val projDefines = BD.decodeDefines(BD.withWellKnownDefines(packageVersion, defines))
  var pi = 0
  while pi < packages.count {
    val pkg = packages[pi]
    // #6610: every diagnostic names the file it is in through the
    // package's `paths` (a single-file build routed through this project
    // path by a nearby `lyric.toml`, a single-path project package, or each
    // file of a multi-file one); the package name labels one whose file is
    // unknown.
    val pkgLabel = pipePackageLabel(pkg.name, pkg.sources, pkg.paths)
    // A package compiled from a dependency's source keeps its own features.
    val pkgActive = match pkg.features { case Some(f) -> f.active; case None -> activeFeatures }
    val pkgDeclared = match pkg.features { case Some(f) -> f.declared; case None -> declaredFeatures }
    val erased = match pipeParsePackageTo(frontEndSink(collect, located), pipeHeldPackageName(pkg.name, pkg.sources.count, pkg.nameFromManifest), pkg.sources, pkg.paths, targetName, pkgActive, pkgDeclared, projDefines, pkgLabel) {
      case Some(f) -> f
      case None -> return None
    }
    parsedPkgs.add(
      ParsedUserPkg(
        name = pkg.name,
        file = erased,
        label = pkgLabel,
        files = pkg.paths,
        ioForbiddenReason = pkg.ioForbiddenReason,
        proofs = pkg.proofs
      )
    )
    pi = pi + 1
  }
  // Dot-named functions declared through an imported alias carry the
  // aliased type's name before anything indexes the packages (#8217).
  val parsedFiles: List[SourceFile] = newList()
  for pp in parsedPkgs {
    parsedFiles.add(pp.file)
  }
  val canonicalFiles = canonicalAliasDotNamedAll(parsedFiles)
  var cpi = 0
  while cpi < parsedPkgs.count {
    parsedPkgs[cpi] = parsedPkgs[cpi].copy(file = canonicalFiles[cpi])
    cpi = cpi + 1
  }
  // B0020 (D1460, D1479): packages of the project that import each other are an error, before any package is checked, on a build and on a type check alike.
  if not pipeCheckPackageCycles(frontEndSink(collect, located), canonicalFiles) {
    return None
  }

  // docs/58 (D121): collect wire/config templates across every in-bundle
  // package and every path-dependency source package, then expand each
  // in-bundle package's docs/58 constructs (config-template
  // materialisation, contributes[T] lists, wire-template inclusion) before
  // anything indexes or typechecks the items.  Expansion runs BEFORE the
  // alias/stubbable rewrites so an include alias's qualified access
  // (`Core.router`) is consumed by the expander rather than collapsed by
  // the import-alias rewriter when the alias name matches an imported
  // package's last segment.
  // #6505: collect from ALIAS-REWRITTEN copies — collection-only (the
  // rewritten file is discarded; pipeExpandAndRewrite later re-rewrites the
  // originals): a deliberate, correctness-neutral duplicate pass; revisit
  // only if template-heavy builds surface in compile-time profiling.
  // (The docs/58 analog of the
  // D-progress-781 aspect-template fix) so a template body's references
  // through the SOURCE file's import aliases (`WebPkg.foo` under
  // `import Web as WebPkg`, tail-segment `Console.error` under
  // `import Std.Console`) splice into consumers fully qualified — the
  // consumer's own later alias rewrite runs with the CONSUMER's import
  // table and cannot resolve the library's aliases.  Safe against the
  // ordering concern the expansion-first pipeline comment documents:
  // `rewriteWireDecl` (#6316) already excludes every `WMInclude`
  // alias/binding name from the table and never rewrites the include
  // path itself, so include-alias qualified accesses inside template
  // bodies are preserved for the expander.  The files EXPANDED below stay
  // the un-rewritten originals — only the collected template decls are
  // taken from the rewritten copies.
  val weWires: Map[String, WireExpand.CollectedWireTemplate] = newMap()
  val weConfigs: Map[String, WireExpand.CollectedConfigTemplate] = newMap()
  // D207: every source package, for cross-package plugin references.
  val plugins: Map[String, PluginExpand.PluginPackage] = newMap()
  var wti = 0
  while wti < parsedPkgs.count {
    val wpp: ParsedUserPkg = parsedPkgs[wti]
    WireExpand.collectWireTemplates(Aliases.rewriteFile(wpp.file).items, wpp.name, weWires, weConfigs)
    PluginExpand.collectPluginPackage(wpp.file, plugins)
    wti = wti + 1
  }
  var wtd = 0
  while wtd < depTemplatePkgs.count {
    val wdtPkg = depTemplatePkgs[wtd]
    val wdtFile = parseDepTemplate(wdtPkg, targetName, activeFeatures)
    WireExpand.collectWireTemplates(Aliases.rewriteFile(wdtFile).items, wdtPkg.name, weWires, weConfigs)
    PluginExpand.collectPluginPackage(wdtFile, plugins)
    wtd = wtd + 1
  }
  var wei = 0
  while wei < parsedPkgs.count {
    val wep: ParsedUserPkg = parsedPkgs[wei]
    val rewritten0 = match frontEndExpand(collect, targetName, wep.file, weWires, weConfigs, plugins, wep.label, wep.files, located) {
      case Some(f) -> f
      case None -> return None
    }
    // After template expansion, matching the JVM bridge — see the
    // single-file pipeline's placement comment.
    val rewritten = resolveTypeAliasesMsil(rewritten0)
    parsedPkgs[wei] = ParsedUserPkg(
      name = wep.name,
      file = rewritten,
      label = wep.label,
      files = wep.files,
      ioForbiddenReason = wep.ioForbiddenReason,
      proofs = wep.proofs
    )
    wei = wei + 1
  }

  // Phase 1b: index each in-bundle package by name so the per-package
  // import filter can look its items up by `import <pkgName>` segment.
  // Item lists are extracted via `pipeAddCrossPackageItemsProject` (#6580):
  // these are the user's OWN project's sibling packages, so `internal` must
  // be visible alongside `pub`, unlike the pub-only rule that governs a
  // restored cross-project dependency or a bundled stdlib DLL.
  val inBundleItems: Map[String, List[Item]] = newMap()
  val inBundleImports: Map[String, List[ImportDecl]] = newMap()
  var bi = 0
  while bi < parsedPkgs.count {
    val pp: ParsedUserPkg = parsedPkgs[bi]
    val items: List[Item] = newList()
    pipeAddCrossPackageItemsProject(pp.file, items)
    inBundleItems.add(pp.name, items)
    inBundleImports.add(pp.name, pp.file.imports)
    bi = bi + 1
  }

  // A set of stdlib package names so `perPackageImportedPackages` can
  // skip adding in-bundle items for packages that are already fully
  // represented in `baseImportedPkgs`.  Without this guard, a stdlib self-build
  // (where `packages` and `stdlibSources` contain the same files) would
  // register every Std.* declaration twice (#1435).  Both registrations of a
  // type now share its SymbolId (docs/70 §4.2), but the duplicates would
  // still double the symbol table.
  val baseNames: Map[String, Bool] = newMap()
  var bn = 0
  while bn < stdlibPkgs.count {
    if not baseNames.containsKey(stdlibPkgs[bn].name) {
      baseNames.add(stdlibPkgs[bn].name, true)
    }
    bn = bn + 1
  }
  // A package's importers see what its derives generate (`Xp.Api.Person.fromJson(body)`), so the items
  // they read are those of the derive-expanded package, built with the same derive inputs the package's own
  // compile uses (every registered package's items).
  val rawImported = perPackageImportedPackages(baseImportedPkgs, inBundleItems, inBundleImports, baseNames)
  val deriveImports = flattenImportedItems(rawImported)
  val derivedItems: Map[String, List[Item]] = newMap()
  var dvi = 0
  while dvi < parsedPkgs.count {
    derivedItems.add(parsedPkgs[dvi].name, pipeDerivedItemView(parsedPkgs[dvi].file, deriveImports))
    dvi = dvi + 1
  }
  Some(
    value = ProjectFrontEnd(
      stdlibPkgs = stdlibPkgs,
      baseImportedPkgs = baseImportedPkgs,
      parsedPkgs = parsedPkgs,
      inBundleItems = derivedItems,
      inBundleImports = inBundleImports,
      baseNames = baseNames
    )
  )
}

// `pipeParseAndErase`, or with `collect` its diagnostics attributed into
// `located` instead of printed.
func frontEndParse(
  collect: in Bool,
  targetName: in String,
  source: in String,
  activeFeatures: in List[String],
  declaredFeatures: in List[String],
  defines: in List[BD.Define],
  label: in String,
  files: in List[String],
  located: in List[DiagUtil.LocatedDiagnostic],
): Option[SourceFile] {
  pipeParseAndEraseTo(
    frontEndSink(collect, located),
    source,
    targetName,
    activeFeatures,
    declaredFeatures,
    defines,
    label,
    files
  )
}

// Where the front end's diagnostics go: printed, or with `collect` attributed
// into `located`.
func frontEndSink(collect: in Bool, located: in List[DiagUtil.LocatedDiagnostic]): DiagSink {
  if collect {
    collectDiagnostics(located)
  } else {
    printDiagnostics()
  }
}

// `pipeExpandAndRewrite` with the rewrites `targetName`'s build runs, or with
// `collect` its diagnostics attributed into `located` instead of printed.
func frontEndExpand(
  collect: in Bool,
  targetName: in String,
  file: in SourceFile,
  weWires: in Map[String, WireExpand.CollectedWireTemplate],
  weConfigs: in Map[String, WireExpand.CollectedConfigTemplate],
  plugins: in Map[String, PluginExpand.PluginPackage],
  label: in String,
  files: in List[String],
  located: in List[DiagUtil.LocatedDiagnostic],
): Option[SourceFile] {
  pipeExpandAndRewriteForTo(frontEndSink(collect, located), targetName, file, weWires, weConfigs, plugins, label, files)
}

/// What a dotnet build rejects a project for, up to and including the mode
/// check, as `compileProjectToMsilWithRestoredAndVersionDiag` does, without
/// compiling anything: every diagnostic of those passes, attributed to its
/// file, and never printed.  The passes before the type check stop at the
/// first error; every package is checked (#8227).
pub func checkProjectTypes(
  packages: in List[ProjectPackagePayload],
  stdlibSources: in List[String],
  activeFeatures: in List[String],
  declaredFeatures: in List[String],
  restoredArtifacts: in List[SynthesisedArtifact],
  packageVersion: in String,
  depTemplatePkgs: in List[ProjectPackagePayload],
  defines: in List[String],
): List[DiagUtil.LocatedDiagnostic] {
  val located: List[DiagUtil.LocatedDiagnostic] = newList()
  match projectFrontEnd(packages, stdlibSources, activeFeatures, declaredFeatures, restoredArtifacts, packageVersion, depTemplatePkgs, defines, "dotnet", true, located) {
    case None -> ()
    case Some(fe) -> {
      val importedPkgs = perPackageImportedPackages(fe.baseImportedPkgs, fe.inBundleItems, fe.inBundleImports, fe.baseNames)
      val hostIterDlls: List[String] = newList()
      for ra in restoredArtifacts {
        hostIterDlls.add(ra.dllPath)
      }
      val hostIterIx = newMsilHostIterIndex(hostIterDlls)
      val checkDepDefaults = pipeNewDepDefaults()
      registerRestoredInterfaces(checkDepDefaults, restoredArtifacts)
      for pp in fe.parsedPkgs {
        val _ = pipeCheckFront(
          pp.file,
          importedPkgs,
          checkOptions(pp.label, pp.files, pp.ioForbiddenReason, msilIterResolver(hostIterIx)).copy(
            depDefaults = checkDepDefaults
          ),
          collectDiagnostics(located)
        )
      }
    }
  }
  located
}

/// A payload of one file, `source`, of package `name`, its path unknown.
pub func oneFilePayload(name: in String, source: in String): ProjectPackagePayload {
  val one: List[String] = newList()
  one.add(source)
  ProjectPackagePayload(name = name, sources = one)
}

// A dependency template package's files assembled for collecting its
// templates (`Lyric.Pipeline.pipeParseDependencyPackage`), its file-level
// `@cfg` decided by its own features when it carries them, else the build's.
func parseDepTemplate(pkg: in ProjectPackagePayload, targetName: in String, buildActive: in List[String]): SourceFile {
  val active = match pkg.features { case Some(f) -> f.active; case None -> buildActive }
  pipeParseDependencyPackage(pkg.name, pkg.sources, pkg.paths, targetName, active)
}

/// Tab-encoded variant of `compileProjectToMsil` for reflection-based
/// callers (the F# bootstrap test shim in
/// `bootstrap/src/Lyric.Cli/SelfHostedMsilProject.fs`).  Each entry in
/// `specLines` is `<packageName> TAB <packageSource>`; the leading segment
/// is the dotted package name and everything after the first tab is the
/// combined source text.  Delegates to `compileProjectToMsil` once parsed.
///
/// Using a `List[String]` payload avoids cross-language reflection on the
/// Lyric-emitted `ProjectPackagePayload` record from F# — only strings need
/// to cross the boundary.
pub func compileProjectToMsilEncoded(
  specLines: in List[String],
  assemblyName: in String,
  outputPath: in String,
  stdlibSources: in List[String],
): Bool {
  val packages: List[ProjectPackagePayload] = newList()
  var i = 0
  while i < specLines.count {
    val line = specLines[i]
    val tabPos = line.indexOf("\t")
    if tabPos < 0 {
      return false
    }
    val name = line.substring(0, tabPos)
    val src = line.substring(tabPos + 1, line.length - tabPos - 1)
    packages.add(oneFilePayload(name, src))
    i = i + 1
  }
  compileProjectToMsil(packages, assemblyName, outputPath, stdlibSources)
}

/// Reflection-friendly variant of `compileProjectToMsilWithRestored`.
/// Mirrors `compileProjectToMsilEncoded` (tab-encoded `<pkgName> TAB
/// <pkgSource>` rows for the bundle's source packages) but adds a
/// `restoredDllPaths` list — each entry is the absolute path to a DLL
/// the consumer treats as a restored Lyric package.
///
/// The bridge loads each DLL via `Lyric.RestoredPackages.loadRestoredPackage`
/// and synthesises a parsed-and-typechecked `SynthesisedArtifact` so the
/// downstream codegen can resolve cross-assembly references without
/// touching the F# `--internal-project-build` subprocess fallback.
/// Returns false if any restored DLL fails to load or synthesise.
///
/// Used by `bootstrap/src/Lyric.Cli/SelfHostedMsilProject.fs` to drive
/// the slice-3 E2E test that demonstrates the in-process bridge produces
/// linkable artifacts.
pub func compileProjectToMsilWithRestoredEncoded(
  specLines: in List[String],
  assemblyName: in String,
  outputPath: in String,
  stdlibSources: in List[String],
  restoredDllPaths: in List[String],
  packageVersion: in String,
): Bool {
  val packages: List[ProjectPackagePayload] = newList()
  var i = 0
  while i < specLines.count {
    val line = specLines[i]
    val tabPos = line.indexOf("\t")
    if tabPos < 0 {
      return false
    }
    val name = line.substring(0, tabPos)
    val src = line.substring(tabPos + 1, line.length - tabPos - 1)
    packages.add(oneFilePayload(name, src))
    i = i + 1
  }

  // Load + synthesise each restored DLL into a `SynthesisedArtifact`.
  // Mirrors the loop in `lyric-compiler/lyric/emitter.l::emitProjectInProcess`
  // so the F# shim's behaviour matches the production CLI path.
  val restoredArtifacts: List[SynthesisedArtifact] = newList()
  var ri = 0
  while ri < restoredDllPaths.count {
    val dllPath = restoredDllPaths[ri]
    match loadRestoredPackage(dllPath) {
      case Err(_) -> return false
      case Ok(arts) -> {
        var ai = 0
        while ai < arts.count {
          // Fresh preamble per call so an intended-read-only mutation
          // by `synthesiseArtifact` can't leak across iterations.
          val preamble: List[Meta.ContractDecl] = newList()
          match synthesiseArtifact(arts[ai], preamble) {
            case Err(_) -> return false
            case Ok(syn) -> restoredArtifacts.add(syn)
          }
          ai = ai + 1
        }
      }
    }
    ri = ri + 1
  }

  val activeFeatures: List[String] = newList()
  val declaredFeatures: List[String] = newList()
  val noDepTemplatePkgsEncoded: List[ProjectPackagePayload] = newList()
  val emptyNugetPaths: List[String] = newList()
  compileProjectToMsilWithRestoredAndVersion(
    packages,
    assemblyName,
    outputPath,
    stdlibSources,
    activeFeatures,
    declaredFeatures,
    restoredArtifacts,
    emptyNugetPaths,
    packageVersion,
    noDepTemplatePkgsEncoded,
    newList(),
    true
  )
}

// Build the typecheck's per-package `importedItems` list (#1378's
// per-package symbol-table recommendation).  The result is the
// concatenation of:
//
//   1. `baseItems`   — every stdlib + restored-dep item, always in
//                      scope.
//   2. For each `import <pkg>` declaration that targets an in-bundle
//      package: that package's items, walked transitively (so
//      `import A` reaches B when `A` itself imports `B`).
//
// In-bundle packages are looked up by dotted package name (the
// `ProjectPackagePayload.name` of each input package).  Imports that
// don't match an in-bundle key (stdlib, restored, builtin, or simply
// unknown) fall through silently — they're either already in
// `baseItems` or were never an in-bundle reference to begin with.
//
// Concrete impact: a user package that doesn't `import` a sibling
// package no longer sees its types/funcs at typecheck, surfacing the
// missing-import error at T0010 / T0020 (where it's actionable)
// instead of letting it slip to codegen's `MObject` fall-through
// (which was the long-standing #1195 leak).
// `baseNames` is the set of package names whose items are already fully
// represented in `baseItems` (i.e., the stdlib packages collected by
// `collectStdlibPackages`).  Any in-bundle package whose name appears in
// `baseNames` is skipped: its items are already in `baseItems`, and adding
// them again via the in-bundle closure would register every declaration
// twice.  Before types were identified by their DefPath (docs/70 §4.2) the
// second registration got a second id, and union cases whose `parentId`
// named it gave spurious T0033 diagnostics (#1435); the ids are shared now,
// and the guard keeps the duplicates out of the symbol table.
// Grouped analogue of the old flat `perPackageImportedItems`: returns the
// imported items partitioned by their declaring package, so the scope-aware
// type checker resolves each package's signatures against its own
// declarations instead of one flat last-registered-wins table.
// `baseImportedPkgs` (stdlib + restored deps) are always in scope, and every
// in-bundle project package is appended too, not only those in this
// package's own import closure (#7583). Registration is not visibility: a
// bare name resolves only through the file's own import rule (D141), and a
// qualified reference into a registered package the file does not import is
// T0020 (`checkQualifiedPackageRef`, D-progress-1011/1012). That check can
// only fire for a package whose symbols are registered, so walking the
// import closure here let an unimported qualified reference into a sibling
// project package resolve silently on dotnet while the JVM, whose project
// path already registers every project package (#6024), rejected it.
func perPackageImportedPackages(
  baseImportedPkgs: in List[ImportedPackage],
  inBundleItems: in Map[String, List[Item]],
  inBundleImports: in Map[String, List[ImportDecl]],
  baseNames: in Map[String, Bool],
): List[ImportedPackage] {
  val result: List[ImportedPackage] = newList()
  var bi = 0
  while bi < baseImportedPkgs.count {
    result.add(baseImportedPkgs[bi])
    bi = bi + 1
  }
  val names = mapKeys(inBundleItems)
  var ni = 0
  while ni < names.count {
    val pkgName = names[ni]
    // Already in `baseImportedPkgs` (the #1435 double-registration guard).
    if not baseNames.containsKey(pkgName) {
      // Dotted names of this package's own imports, so its signatures
      // resolve through tier 2 (#2282), and its whole imports (D141).
      val depNames: List[String] = newList()
      var wholeNames: List[String] = newList()
      var reexportNames: List[String] = newList()
      var declaredImports: List[ImportDecl] = newList()
      match mapGet(inBundleImports, pkgName) {
        case Some(deps) -> {
          declaredImports = deps
          var di = 0
          while di < deps.count {
            depNames.add(segmentsToString(deps[di].path.segments))
            di = di + 1
          }
          wholeNames = collectWholeImportNames(deps)
          reexportNames = collectReexportNames(deps)
        }
        case None -> ()
      }
      match mapGet(inBundleItems, pkgName) {
        case Some(items) -> result.add(
          ImportedPackage(
            name = pkgName,
            items = items,
            imports = depNames,
            wholeImports = wholeNames,
            importDecls = declaredImports,
            reexports = reexportNames
          )
        )
        case None -> ()
      }
    }
    ni = ni + 1
  }
  result
}

// Return true if `diags` contains any error-severity entry.  Used to
// short-circuit item collection from a stdlib source whose parse
// produced errors — see the rationale at `collectStdlibPackages`.
func hasParseError(diags: in List[Diagnostic]): Bool {
  var i = 0
  while i < diags.count {
    match diags[i].severity {
      case DiagError -> return true
      case _ -> {
      }
    }
    i = i + 1
  }
  false
}

// `StdlibPkg` record is defined in `Msil.Codegen` so the codegen-side
// `registerStdlibArtifactTokens` can consume it without a circular
// import.  Imported into this package via `Msil.Codegen`.
// Walk every `stdlibSources` entry, parse it, and group the included
// items by the source's `package` declaration.  Included items are the
// cross-package-visible set (types + extern / protected types) plus
// `pub func`s, so the per-package map is a strict subset of the flat
// `baseItems` view.
//
// Parse-error files are dropped wholesale so partial / malformed items
// don't pollute the downstream codegen registration (#914: stdlib parse
// diagnostics stay advisory; aborting would block every user build
// until the parser reaches stdlib parity).
pub func collectStdlibPackages(stdlibSources: in List[String]): List[StdlibPkg] {
  val pkgs: List[StdlibPkg] = newList()
  var si = 0
  while si < stdlibSources.count {
    val stdPr = parse(stdlibSources[si])
    // Invariant construction checkers (#7222): the compiled stdlib carries
    // them, so code built against these sources must see them as well.
    val stdPrInv = synthesizeInvariantCheckers(stdPr.file)
    // Stdlib parse diagnostics are intentionally not echoed on the MSIL
    // paths (they are advisory self-hosted-parser-gap noise, #914);
    // parse-error files are dropped below instead.
    if hasParseError(stdPr.diagnostics) {
      si = si + 1
      continue
    }
    val pkgName = segmentsToString(stdPrInv.packageDecl.path.segments)
    val items: List[Item] = newList()
    val privateGenericItems: List[Item] = newList()
    var ii = 0
    while ii < stdPrInv.items.count {
      val it = stdPrInv.items[ii]
      // Only `pub` functions surface in the foreign DLL's public
      // method table; private functions get internal accessibility
      // and a cross-assembly MemberRef would fail to bind at
      // runtime.  Filtering here keeps `StdlibPkg.items` aligned
      // with what `registerStdlibFunc` would actually register and
      // removes the dead `isPub`-guarded iteration on the codegen
      // side (review #1429).
      val include = match it.kind {
        case IRecord(_) -> true
        case IExposedRec(_) -> true
        case IUnion(_) -> true
        case IEnum(_) -> true
        case IDistinctType(_) -> true
        case IInterface(_) -> true
        case ITypeAlias(_) -> true
        case IOpaque(_) -> true
        case IProtected(_) -> true
        case IExternType(_) -> true
        // `internal` functions stay in the checker's view so a stdlib package can call another's
        // kernel accessor (`Std.Tls`'s `rawHandle`, D432); the checker hides them from every other
        // importer, and the codegen registrars below take `pub` functions only.
        case IFunc(decl) -> match decl.visibility {
          case Some(VisPub(_)) -> true
          case Some(VisInternal(_)) -> true
          case _ -> false
        }
        // A literal constant: the consumer inlines it (`stdlibInlinableConstMsil`).
        case IConst(_) -> isSome(stdlibInlinableConstMsil(it))
        case IVal(_) -> isSome(stdlibInlinableConstMsil(it))
        case _ -> false
      }
      if include {
        items.add(it)
      } else if isImplItem(it) {
        // The type checker needs the conformance and the method heads, not
        // the bodies, which call package-private helpers.
        items.add(implHeadOnly(it))
      } else {
        // A private generic func with a body never gets a real MemberRef
        // (unlike the `include` case above): it is only ever copy-
        // specialised into a consumer package's own file by the
        // monomorphizer, never referenced directly, so it carries none of
        // the "foreign DLL public method table" restriction that gates
        // `items`.  Collected separately so `collectStdlibGenericFuncs` can
        // import it alongside any `pub` generic in the same package that
        // calls it (#5712).
        match it.kind {
          case IFunc(decl) -> {
            val isGeneric = match decl.generics { case Some(_) -> true; case None -> false }
            val hasBody = match decl.body { case Some(_) -> true; case None -> false }
            if isGeneric and hasBody {
              privateGenericItems.add(it)
            }
          }
          case _ -> ()
        }
      }
      ii = ii + 1
    }
    pkgs.add(
      StdlibPkg(
        name = pkgName,
        items = items,
        file = stdPrInv,
        imports = collectImportNames(stdPrInv.imports),
        wholeImports = collectWholeImportNames(stdPrInv.imports),
        importDecls = stdPrInv.imports,
        reexports = collectReexportNames(stdPrInv.imports),
        selectedImports = collectSelectedImportNames(stdPrInv.imports),
        privateGenericItems = privateGenericItems
      )
    )
    si = si + 1
  }
  pkgs
}

func isImplItem(it: in Item): Bool {
  match it.kind {
    case IImpl(_) -> true
    case _ -> false
  }
}

// An `impl` item with its method bodies removed.
func implHeadOnly(it: in Item): Item {
  match it.kind {
    case IImpl(idecl) -> {
      val members: List[ImplMember] = newList()
      for m in idecl.members {
        match m {
          case IMplFunc(fn) -> members.add(IMplFunc(fn = fn.copy(body = None)))
          case IMplAssoc(a) -> members.add(IMplAssoc(assoc = a))
        }
      }
      it.copy(kind = IImpl(decl = idecl.copy(members = members)))
    }
    case _ -> it
  }
}

// Collect every pure-Lyric generic `pub func` from the stdlib packages so the
// monomorphizer can specialise consumer call sites — e.g. `mapGet(m, "k")` ->
// a concrete `mapGet__String__String` copy emitted into the consumer bundle —
// instead of leaving an un-instantiated cross-assembly generic call whose
// `Option[V]` return erases to `object` and breaks the consumer's concrete
// `match` (#1727).  The filter lives in `Lyric.Pipeline.pipeAddGenericFuncs`
// (shared with the JVM bridge): no `requirePub` (stdlib items are implicitly
// public; `StdlibPkg.items` is already pub-filtered), `excludeIntrinsics`
// keeps `Std.Collections.mapGet` with its codegen intrinsic.
pub func collectStdlibGenericFuncs(pkgs: in List[StdlibPkg]): List[FunctionDecl] {
  val genFuncs: List[FunctionDecl] = newList()
  var pi = 0
  while pi < pkgs.count {
    val pkg: StdlibPkg = pkgs[pi]
    val pkgImports = pipeOriginImportsFrom(pkg.wholeImports, pkg.selectedImports)
    pipeAddGenericFuncs(pkg.items, pkg.name, pkgImports, false, true, genFuncs)
    // Private same-package generic helpers (e.g. Std.Sort.sliceCopy[T])
    // travel alongside any pub generic that calls them (#5712) — see
    // `StdlibPkg.privateGenericItems`.
    pipeAddGenericFuncs(pkg.privateGenericItems, pkg.name, pkgImports, false, true, genFuncs)
    pi = pi + 1
  }
  genFuncs
}

// Companion of `collectStdlibGenericFuncs`: collects ONLY the
// `Std.Collections.mapGet` inference-only stub (`pipeAddInferenceOnlyIntrinsicFuncs`).
// Callers MUST append this list's output LAST in their merged mono-feed list
// (after every real generic-func collector, including `collectInBundleGenericFuncs`) —
// see `Lyric.Pipeline.pipeAddInferenceOnlyIntrinsicFuncs` for why appending it
// early caused #6377 (a stdlib self-build's real, specialisable `mapGet` losing
// the monomorphizer's first-wins merge to this stub).
pub func collectStdlibInferenceOnlyGenericFuncs(pkgs: in List[StdlibPkg]): List[FunctionDecl] {
  val genFuncs: List[FunctionDecl] = newList()
  var pi = 0
  while pi < pkgs.count {
    val pkg: StdlibPkg = pkgs[pi]
    pipeAddInferenceOnlyIntrinsicFuncs(pkg.items, pkg.name, genFuncs)
    pi = pi + 1
  }
  genFuncs
}

/// `items`, built in the order `checkOrder` visited the packages (`checkOrder[k]` is the manifest index of the k-th package visited), put back
/// in the manifest's order in place.
func restoreManifestOrder[T](items: in List[T], checkOrder: in List[Int]): Unit {
  val visited: List[T] = newList()
  for it in items {
    visited.add(it)
  }
  items.clear()
  var i = 0
  while i < checkOrder.count {
    var k = 0
    var found = 0
    while k < checkOrder.count {
      if checkOrder[k] == i {
        found = k
      }
      k = k + 1
    }
    items.add(visited[found])
    i = i + 1
  }
}

// Collect every generic `pub func` with a block body from all parsed in-bundle
// user packages so that cross-package same-bundle generic calls (e.g.
// `Validation.toResult(42, [])` from a test package calling a generic in the
// `Validation` package) are specialised into the calling package instead of
// falling through to the unresolved-call fallback that emits unbalanced IL
// (causing `InvalidProgramException` at runtime) (#2932).  `requirePub` — a
// private func's cross-assembly MemberRef would fail to bind; no intrinsic
// exclusion (that rule is stdlib-only).
func collectInBundleGenericFuncs(parsedPkgs: in List[ParsedUserPkg]): List[FunctionDecl] {
  val genFuncs: List[FunctionDecl] = newList()
  var pi = 0
  while pi < parsedPkgs.count {
    val pp: ParsedUserPkg = parsedPkgs[pi]
    pipeAddGenericFuncs(pp.file.items, pp.name, pipeOriginImportsOf(pp.file.imports), true, false, genFuncs)
    pi = pi + 1
  }
  genFuncs
}

// Collect non-generic block-bodied pub funcs from all in-bundle parsed
// packages.  Fed to the monomorphizer purely so it can resolve cross-package
// call return types during inference (e.g. `isErr(connectLocal(...))` — mono
// needs `connectLocal`'s declared return type to infer `T=StorageBucket,
// E=StorageError` and specialise `isErr__StorageBucket__StorageError`,
// #3705).  Because they are non-generic they only land in the monomorphizer's
// `funcDecls` map (used for inference), never in `genDecls` (the
// specialisation worklist), so they are never themselves rewritten.  The
// filter (pub + block body + no blocking annotations) lives in
// `Lyric.Pipeline.pipeAddNonGenericFuncs`.
func collectInBundleNonGenericFuncs(parsedPkgs: in List[ParsedUserPkg]): List[FunctionDecl] {
  val nonGenFuncs: List[FunctionDecl] = newList()
  var pi = 0
  while pi < parsedPkgs.count {
    pipeAddNonGenericFuncs(parsedPkgs[pi].file.items, parsedPkgs[pi].name, nonGenFuncs)
    pi = pi + 1
  }
  nonGenFuncs
}

// Counterpart of `collectInBundleNonGenericFuncs` for stdlib packages:
// non-generic block-bodied stdlib `pub func`s, fed to the monomorphizer
// purely so it can resolve stdlib call return types during inference.
// Without these, a generic call whose type argument only flows through a
// stdlib function's return — e.g. `unwrapOr(parseUuidOpt(s), nilUuid())` —
// cannot specialise; the un-specialised call then hits the unresolved-call
// fallback, a silent miscompile plus unbalanced-stack
// InvalidProgramException (#5196).
pub func collectStdlibNonGenericFuncs(pkgs: in List[StdlibPkg]): List[FunctionDecl] {
  val nonGenFuncs: List[FunctionDecl] = newList()
  var pi = 0
  while pi < pkgs.count {
    val pkg: StdlibPkg = pkgs[pi]
    pipeAddNonGenericFuncs(pkg.items, pkg.name, nonGenFuncs)
    pi = pi + 1
  }
  nonGenFuncs
}

// Inference-only union-case constructor decls for every union declared in
// `pkgs` (see `Lyric.Mono.unionCtorInferenceDecls`): lets a generic call
// whose only type-argument source is a union-case constructor argument
// (`isSome(Some(value = 1))`) bind its type parameters and specialise
// instead of silently staying generic (#5604).  Append these AFTER every
// real-function collector so genuine functions win the monomorphizer's
// first-wins name merge.
pub func collectStdlibUnionCtorDecls(pkgs: in List[StdlibPkg]): List[FunctionDecl] {
  val ctorDecls: List[FunctionDecl] = newList()
  var pi = 0
  while pi < pkgs.count {
    val synths = unionCtorInferenceDecls(pkgs[pi].items)
    var si = 0
    while si < synths.count {
      ctorDecls.add(synths[si])
      si = si + 1
    }
    pi = pi + 1
  }
  ctorDecls
}

// In-bundle sibling-package analog of `collectStdlibUnionCtorDecls`.
func collectInBundleUnionCtorDecls(parsedPkgs: in List[ParsedUserPkg]): List[FunctionDecl] {
  val ctorDecls: List[FunctionDecl] = newList()
  var pi = 0
  while pi < parsedPkgs.count {
    val synths = unionCtorInferenceDecls(parsedPkgs[pi].file.items)
    var si = 0
    while si < synths.count {
      ctorDecls.add(synths[si])
      si = si + 1
    }
    pi = pi + 1
  }
  ctorDecls
}

// Restored-dependency analog of `collectStdlibUnionCtorDecls`.
func collectRestoredUnionCtorDecls(artifacts: in List[SynthesisedArtifact]): List[FunctionDecl] {
  val ctorDecls: List[FunctionDecl] = newList()
  var ai = 0
  while ai < artifacts.count {
    val synths = unionCtorInferenceDecls(artifacts[ai].source.items)
    var si = 0
    while si < synths.count {
      ctorDecls.add(synths[si])
      si = si + 1
    }
    ai = ai + 1
  }
  ctorDecls
}

// Collect interface decls from all in-bundle parsed packages.  Fed to the
// monomorphizer so it can infer a method-call return type on an
// interface-typed receiver (`isOk(bucket.exists(...))` where
// `bucket: StorageBucket`) and specialise the enclosing generic predicate
// rather than leaving it type-erased (#3813).  Interfaces only feed
// inference; they are never specialised.
func collectInBundleInterfaceDecls(parsedPkgs: in List[ParsedUserPkg]): List[InterfaceDecl] {
  val ifaces: List[InterfaceDecl] = newList()
  var pi = 0
  while pi < parsedPkgs.count {
    pipeAddInterfaceDecls(parsedPkgs[pi].file.items, ifaces)
    pi = pi + 1
  }
  ifaces
}

// Counterpart of `collectInBundleInterfaceDecls` for stdlib packages.
func collectStdlibInterfaceDecls(pkgs: in List[StdlibPkg]): List[InterfaceDecl] {
  val ifaces: List[InterfaceDecl] = newList()
  var pi = 0
  while pi < pkgs.count {
    val pkg: StdlibPkg = pkgs[pi]
    pipeAddInterfaceDecls(pkg.items, ifaces)
    pi = pi + 1
  }
  ifaces
}

// Counterpart of `collectInBundleInterfaceDecls` for restored dependency
// artifacts (cross-DLL imports), so a consumer importing a published library
// interface can still infer its method returns.
func collectRestoredInterfaceDecls(artifacts: in List[SynthesisedArtifact]): List[InterfaceDecl] {
  val ifaces: List[InterfaceDecl] = newList()
  var ai = 0
  while ai < artifacts.count {
    pipeAddInterfaceDecls(artifacts[ai].source.items, ifaces)
    ai = ai + 1
  }
  ifaces
}

// Record decls (plain + exposed) from all in-bundle parsed packages.  Fed to
// the monomorphizer so a `recv.field` projection where `recv`'s record type is
// declared in another in-bundle package can be inferred, letting a generic
// predicate over the field specialise (e.g. `isSome(page.nextContinuationToken)`
// on an imported `ListResult`, #3813).
func collectInBundleRecordDecls(parsedPkgs: in List[ParsedUserPkg]): List[RecordDecl] {
  val recs: List[RecordDecl] = newList()
  var pi = 0
  while pi < parsedPkgs.count {
    pipeAddRecordDecls(parsedPkgs[pi].file.items, recs)
    pi = pi + 1
  }
  recs
}

// Counterpart of `collectInBundleRecordDecls` for stdlib packages.
func collectStdlibRecordDecls(pkgs: in List[StdlibPkg]): List[RecordDecl] {
  val recs: List[RecordDecl] = newList()
  var pi = 0
  while pi < pkgs.count {
    val pkg: StdlibPkg = pkgs[pi]
    pipeAddRecordDecls(pkg.items, recs)
    pi = pi + 1
  }
  recs
}

// Counterpart of `collectInBundleRecordDecls` for restored dependency artifacts.
func collectRestoredRecordDecls(artifacts: in List[SynthesisedArtifact]): List[RecordDecl] {
  val recs: List[RecordDecl] = newList()
  var ai = 0
  while ai < artifacts.count {
    pipeAddRecordDecls(artifacts[ai].source.items, recs)
    ai = ai + 1
  }
  recs
}

// Collect generic pub funcs from all restored dependency SynthesisedArtifacts
// (#1498).  `@externTarget` and `@axiom` funcs are excluded by the shared
// filter — they are BCL boundary stubs whose bodies must not be specialised
// into the consumer bundle.
func collectRestoredGenericFuncs(artifacts: in List[SynthesisedArtifact]): List[FunctionDecl] {
  val genFuncs: List[FunctionDecl] = newList()
  var ai = 0
  while ai < artifacts.count {
    pipeAddGenericFuncs(
      pipeRestoredItemsWithImports(artifacts[ai].source, artifacts[ai].contract.imports),
      segmentsToString(artifacts[ai].source.packageDecl.path.segments),
      pipeOriginImportsFrom(artifacts[ai].contract.wholeImports, artifacts[ai].contract.selectedImports),
      true,
      false,
      genFuncs
    )
    ai = ai + 1
  }
  genFuncs
}

// Return a new `StdlibPkg` list with any package whose name matches
// an entry in `bundleNames` dropped.  Used to keep
// `registerStdlibArtifactTokens` from clashing with `addPackageTokens`
// when the in-bundle build set happens to include the stdlib package
// itself (e.g. compiling the `Lyric.Stdlib` bundle).
pub func filterStdlibPkgsByBundle(pkgs: in List[StdlibPkg], bundleNames: in List[String]): List[StdlibPkg] {
  val keep: List[StdlibPkg] = newList()
  var i = 0
  while i < pkgs.count {
    val pkg: StdlibPkg = pkgs[i]
    if not bundleNameMatches(bundleNames, pkg.name) {
      keep.add(pkg)
    }
    i = i + 1
  }
  keep
}

func bundleNameMatches(bundleNames: in List[String], name: in String): Bool {
  var i = 0
  while i < bundleNames.count {
    if bundleNames[i] == name {
      return true
    }
    i = i + 1
  }
  false
}

// Join path segments with "." — e.g. ["My", "Package"] → "My.Package".
func segmentsToString(segments: in List[String]): String {
  modulePathJoin(segments)
}

// `Lyric.Mono` unconditionally strips every originally-generic `IFunc` item
// out of the file it returns (generic functions have no callable MSIL body —
// only their call-site specialisations survive), so by the time a package's
// post-mono/woven/lifted file reaches `embedLyricContract`, its generic pub
// functions are gone and never make it into the contract at all — not even
// bodyless.  A restored consumer can then never resolve, let alone
// specialise, a call to that generic function (#6363, #6364, #6365: the
// exact shape of `Std.Core.unwrapOr`/`isSome`, `Std.Collections.mapKeys`/
// `mapValues` disappearing from `Lyric.Stdlib.dll`'s embedded contract).
// Re-attach the PRE-mono file's pub generic `IFunc` items (their real bodies
// intact) onto the post-mono item list before building the contract.
//
// One exception mono does NOT strip: a generic `@externTarget` extern whose
// target type carries a CLR arity suffix (`` List`1``) survives Phase 2
// verbatim (`annsKeepGenericExternMono`, `Lyric.Mono` ~4175) because some of
// its call sites — a zero-arg ctor extern invoked from a module-level `val`
// initializer — are never walked by the monomorphizer and would resolve to
// nothing if the generic definition were dropped.  `newList`/`newMap`/
// `newSet`/`dictGetKeys`/`dictGetValues` are exactly this shape, so they are
// ALREADY present in `postMono.items` by the time this runs.  Re-adding them
// unconditionally from `preMono` produced a duplicate `pub func` decl in the
// embedded contract (#6384) — a restored consumer's synthesised preamble
// then declared the same generic twice.  Dedupe by name against what
// `postMono` already carries so this only ever ADDS the functions mono
// actually removed.
//
// The post-mono file also has every `array[N, T]` lowered to the `List[T]`
// that represents it (D167).  The contract describes the package's surface
// as written, so an item whose declaration mentions an array type is taken
// from `preMono` instead: a restored consumer then sees `array[3, Int]`, and
// lowers it to the same `List` the DLL's member takes (#8042).
func withGenericFuncsForContract(preMono: in SourceFile, postMono0: in SourceFile): SourceFile {
  // A value-generic record is emitted with its value parameters erased
  // (D173); its contract keeps them, so another package can name `Ints[3]`.
  val postMono = withValueRecordsAsWritten(preMono, postMono0)
  val items: List[Item] = newList()
  val postFuncNames: Map[String, Bool] = newMap()
  val arrayItems: Map[String, Item] = newMap()
  for pre in preMono.items {
    if itemMentionsArrayMsil(pre) {
      val key = contractItemKeyMsil(pre)
      if key.length > 0 and not arrayItems.containsKey(key) {
        arrayItems.add(key, pre)
      }
    }
  }
  val privatePlain = pipePrivatePlainFuncItems(preMono.items)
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
    val key = contractItemKeyMsil(it)
    val asWritten = match mapGet(arrayItems, key) {
      case Some(pre) -> pre
      // A private non-generic helper a `pub` generic reaches is copied into the contract (#8427): as written,
      // since the copy is specialised from its source in the consumer's package.
      case None -> if pipeIsPrivatePlainFunc(it) {
        match mapGet(privatePlain, key) {
          case Some(pre) -> pre
          case None -> it
        }
      } else {
        it
      }
    }
    items.add(asWritten)
    pi = pi + 1
  }
  var gi = 0
  while gi < preMono.items.count {
    val it = preMono.items[gi]
    match it.kind {
      case IFunc(decl) -> {
        val isGeneric = match decl.generics { case Some(_) -> true; case None -> false }
        // A private generic comes back too: `Lyric.ContractMeta.carryPrivateGenerics` copies the ones a
        // `pub` generic reaches into the contract under package-unique names (#8427); it emits none
        // of the others.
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

// The kind and name of a declaration (a function's with its arity), or ""
// for an item the contract does not match by name.
func contractItemKeyMsil(it: in Item): String {
  match it.kind {
    case IFunc(d) -> "f:" + d.name + "/" + toString(d.params.count)
    case IRecord(d) -> "r:" + d.name
    case IExposedRec(d) -> "x:" + d.name
    case IOpaque(d) -> "o:" + d.name
    case IUnion(d) -> "u:" + d.name
    case ITypeAlias(d) -> "a:" + d.name
    case IDistinctType(d) -> "d:" + d.name
    case _ -> ""
  }
}

func itemMentionsArrayMsil(it: in Item): Bool {
  match it.kind {
    case IFunc(d) -> funcMentionsArrayMsil(d)
    case IRecord(d) -> recordMentionsArrayMsil(d)
    case IExposedRec(d) -> recordMentionsArrayMsil(d)
    case IOpaque(d) -> {
      for m in d.members {
        match m {
          case OMField(fd) -> if typeMentionsArrayMsil(fd.ty) { return true }
          case _ -> ()
        }
      }
      false
    }
    case IUnion(d) -> {
      for c in d.cases {
        for f in c.fields {
          val ty = match f { case UFNamed(_, t, _) -> t; case UFPos(t, _) -> t }
          if typeMentionsArrayMsil(ty) {
            return true
          }
        }
      }
      false
    }
    case ITypeAlias(d) -> typeMentionsArrayMsil(d.rhs)
    case IDistinctType(d) -> typeMentionsArrayMsil(d.underlying)
    case _ -> false
  }
}

func recordMentionsArrayMsil(d: in RecordDecl): Bool {
  for m in d.members {
    match m {
      case RMField(fd) -> if typeMentionsArrayMsil(fd.ty) { return true }
      case RMFunc(fn) -> if funcMentionsArrayMsil(fn) { return true }
      case _ -> ()
    }
  }
  false
}

func funcMentionsArrayMsil(d: in FunctionDecl): Bool {
  for p in d.params {
    if typeMentionsArrayMsil(p.ty) {
      return true
    }
  }
  match d.ret {
    case Some(r) -> typeMentionsArrayMsil(r)
    case None -> false
  }
}

func typeMentionsArrayMsil(te: in TypeExpr): Bool {
  match te.kind {
    case TArray(_, _) -> true
    case TGenericApp(_, args) -> {
      for a in args {
        match a {
          case TAType(t) -> if typeMentionsArrayMsil(t) { return true }
          case TAValue(_) -> ()
        }
      }
      false
    }
    case TSlice(e) -> typeMentionsArrayMsil(e)
    case TTuple(ts) -> {
      for t in ts {
        if typeMentionsArrayMsil(t) {
          return true
        }
      }
      false
    }
    case TNullable(i) -> typeMentionsArrayMsil(i)
    case TFunction(ps, r) -> {
      for t in ps {
        if typeMentionsArrayMsil(t) {
          return true
        }
      }
      typeMentionsArrayMsil(r)
    }
    case TParen(i) -> typeMentionsArrayMsil(i)
    case _ -> false
  }
}

// Return the MethodDef token of `main` if it was registered, or 0 for libraries.
// The first package whose `main()` `addPackageTokens` walked over records
// its token in `cctx.mainEntryToken[0]` (#1183 Phase 2).
// Build a `Lyric.Contract` resource payload for `file` and seed the
// lowering ctx + metadata tables so the assembler emits it into the
// PE.  Mirrors what the F# emitter's
// `bootstrap/src/Lyric.Emitter/ContractMeta.fs::embedIntoAssemblyAs`
// does as a post-process step; the self-hosted bridge does it in-line
// during emission instead.
//
// `resourceName` is typically `"Lyric.Contract"` for single-package
// assemblies, or `"Lyric.Contract.<Pkg>"` for project-as-DLL bundles
// (#1183 multi-package emission).  `version` is the manifest-declared
// semver for the package being emitted; ad-hoc compiles without a
// manifest pass `"0.0.0"`.
func embedLyricContract(lctx: in LoweringCtx, file: in SourceFile, resourceName: in String, version: in String): Unit {
  val contract = Meta.buildContractFromFile(file, version)

  // Emit contract metadata in v2 format.
  // Phase 1.2b (v3 format with SHA-256 hashing) is shipped in Lyric.ContractMetaEmit
  // for the self-hosted compiler path and will be integrated here once the
  // bootstrap path supports loading self-hosted packages (tracked in #2580).
  val json = Meta.contractToJson(contract)
  val jsonBytes = Encoding.encodeUtf8(json)
  embedResourceBytes(lctx, jsonBytes, resourceName)
}

// Appends `bytes` to the resources region as a length-prefixed slot and
// registers the ManifestResource row naming it.
func embedResourceBytes(lctx: in LoweringCtx, bytes: in slice[Byte], resourceName: in String): Unit {
  val payloadLen = bytes.length

  // Resources region layout: per-resource = 4-byte LE length + bytes.
  // `offset` on the ManifestResource row points at the start of this
  // resource's length-prefixed slot.
  val offset = lctx.resourceData.count

  // Append the 4-byte LE length prefix; `.toByte()` keeps the low eight bits,
  // so each byte is the length divided down and truncated.
  lctx.resourceData.add(payloadLen.toByte())
  lctx.resourceData.add((payloadLen / 256).toByte())
  lctx.resourceData.add((payloadLen / 65536).toByte())
  lctx.resourceData.add((payloadLen / 16777216).toByte())

  // Append the bytes.
  var i = 0
  while i < payloadLen {
    lctx.resourceData.add(bytes[i])
    i = i + 1
  }

  // Register the ManifestResource row.  `implementation = 0` for an
  // embedded resource per ECMA-335 §II.22.24.  Row index discarded —
  // the row's identity is its position in `lctx.tables.manifestResources`
  // and downstream serialisation reads that list directly.
  val sName = internString(lctx.strings, resourceName)
  val _row = addManifestResource(
    lctx.tables,
    ManifestResourceRow(offset = offset, flags = 1, name = sName, implementation = 0)
  )
}

func dotnetTarget(): List[String] {
  val ts: List[String] = newList()
  ts.add("dotnet")
  ts
}

// Embeds a package's interface (docs/70 §9.6) as the `Lyric.Interface.<Pkg>`
// resource when its build produced one.  An executable, or a package whose
// interface was not built, embeds nothing.
func embedLyricInterface(lctx: in LoweringCtx, outcomes: in List[IfaceBuild.IfaceOutcome], pkgName: in String): Unit {
  match IfaceBuild.builtBytesOf(outcomes) {
    case Some(bytes) -> embedResourceBytes(lctx, bytes, "Lyric.Interface." + pkgName)
    case None -> ()
  }
}

// Build a `Lyric.AnnotationMeta`[.`<Pkg>`] resource for `file` and seed
// the lowering ctx + metadata tables so the assembler emits it into the
// PE, exactly mirroring `embedLyricContract` above (#6866, D-progress-941).
// `file`'s `config { }` field annotations are collected and serialized
// unconditionally, even when empty, so the resource is always present —
// a runtime reader never has to distinguish "no resource" from "no
// annotated fields". `resourceName` follows the same convention as
// `embedLyricContract`: `"Lyric.AnnotationMeta"` for a single-package
// assembly, `"Lyric.AnnotationMeta.<Pkg>"` for a project-as-DLL bundle.
func embedLyricAnnotationMeta(lctx: in LoweringCtx, file: in SourceFile, resourceName: in String): Unit {
  val fields = AnnotationMeta.collectAnnotatedFields(file)
  val json = AnnotationMeta.emitAnnotationMetaJson(fields)
  val jsonBytes = Encoding.encodeUtf8(json)
  embedResourceBytes(lctx, jsonBytes, resourceName)
}

// Resolve the bundle-wide entry-point MethodDef token.  Returns 0
// (= library / no entry point) when no `main()` was registered.
func resolveEntryToken(cctx: in CodegenCtx): Int {
  if cctx.mainEntryToken.count > 0 {
    cctx.mainEntryToken[0]
  } else {
    0
  }
}
