//! build_pkg.l - a whole package as TIR (docs/70 §6.2, §6.3): every function body
//! of a checked file built into a `TFnDecl`, with the declarations the bodies reach
//! and every type of the table, and the bodies that did not build listed by name.
//! Phase 4 backends consume `PackageBuild.pkg` and fall back per body on `failed`.
package Lyric.Tir.Build

import Std.Core
import Std.Collections
import Lyric.Lexer
import Lyric.Symbols
import Lyric.Parser
import Lyric.TypeChecker
import Lyric.Tir
import Lyric.Iface
import Lyric.Tir.Walk

/// A function body the builder could not build (an I0002 site): its name, its symbol when
/// the checker has one, and the reasons.
pub record FnBuildFailure {
  /// `f` for a top-level function, `Owner.f` for a member, `impl.f` for an `impl` member.
  name: String
  sym: Option[SymbolId]
  messages: List[String]
  /// The key of the symbol's DefPath (`pkg|segments`) when it has one: the name a consumer can
  /// match against `PackageBuild.names` without the display `name`.
  path: Option[String] = None
  /// The nodes of each kind the builder had no case for in this body, and where each kind was
  /// first met (`line:column`): the per-body part of the `--verify-ir` census (D474).
  uncovered: Map[String, Int] = newMap()
  sites: Map[String, String] = newMap()
  /// The body is a program the host metadata shows can never link (D616): the build error is the
  /// backend's own, and the body is not an unbuilt one in the census.
  rejected: Bool = false
}

/// The outcome of building a file.  `pkg.funcs` holds one `TFnDecl` per built function,
/// keyed by `TFnDecl.sym`; `pkg.symbols` every entry the built bodies reach and every
/// type entry of the table.  `names` maps a symbol's `id` to the key of the DefPath it
/// was interned from, for every symbol in `pkg` and every case; `cases` maps a union's or enum's `id`
/// to its case symbols in declaration order, a case's tag being its index.
pub record PackageBuild {
  pkg: TPackage
  failed: List[FnBuildFailure]
  total: Int
  built: Int
  names: Map[Int, String]
  cases: Map[Int, List[SymbolId]]
  /// Per kind, the nodes the builder has no case for, and where each kind was first met
  /// (`line:column`); the `--verify-ir` census reports them.
  uncovered: Map[String, Int]
  sites: Map[String, String]
  /// The structural `==` of each non-generic record the package declares, by the record's symbol id (D888):
  /// `__eq(a, b)`, built from the checker's `RecordEqSite`.  Not part of `pkg`: `Lyric.Tir.Mono` adds one to its
  /// output when it rewrites an `IoEq` bound to that record.
  eqFns: Map[Int, TFnDecl] = newMap()
  /// The declared default of each field, built, of each non-generic record the package declares whose fields have
  /// defaults, by the record's symbol id and then the field's name (D902): what `Lyric.Tir.Mono` writes into the zero
  /// value of the record (`T.default()`), where a field's default is any expression, not a literal.  Present only
  /// for a record every one of whose defaults built.
  fieldDefaults: Map[Int, Map[String, TExpr]] = newMap()
  /// The signatures of the package's top-level functions that have no body (`@axiom`).  Not part of `pkg`, which holds
  /// what a backend lowers: a backend that types a header for one reads it here.
  bodiless: List[TFnDecl] = newList()
  /// What the pipeline needs to build the package again with the structural renderers an instance asks for (D1093).
  /// None for a package built without a checked file to extend.
  host: Option[ShowHost] = None
}

/// The checked source a package was built from, and how to check and build an extension of it: the pipeline adds the
/// renderer functions of the structured types a monomorphised instance stringifies (docs/70 §7.2, D1093).
pub record ShowHost {
  file: SourceFile
  symbols: SymbolTable
  /// The package's check over a file, with the package's imports and the shared interner.
  recheck: (SourceFile) -> CheckResult
  /// The package built from a file and its check.
  rebuild: (CheckResult, SourceFile) -> PackageBuild
}

/// The union and enum cases of the table by the `id` of their parent, in the order the
/// table declares them.
pub func caseSymbolsByParent(tbl: in SymbolTable): Map[Int, List[SymbolId]] {
  val res: Map[Int, List[SymbolId]] = newMap()
  for s in tbl.symbols {
    var parent: Option[SymbolId] = None
    var cname = ""
    match s.kind {
      case DKUnionCase(pid, uc) -> {
        parent = Some(value = pid)
        cname = uc.name
      }
      case DKEnumCase(pid, ec) -> {
        parent = Some(value = pid)
        cname = ec.name
      }
      case _ -> ()
    }
    match parent {
      case Some(pid) -> match caseSymbolId(tbl, s, pid, cname) {
        case Some(cid) -> {
          if not res.containsKey(pid.id) {
            res.add(pid.id, newList())
          }
          match mapGet(res, pid.id) {
            case Some(l) -> l.add(cid)
            case None -> ()
          }
        }
        case None -> ()
      }
      case None -> ()
    }
  }
  res
}

/// Fold the declarations, uncovered counts and sites of a finished `env` into the package's.
func absorbEnv(
  env: in BuildEnv, syms: in Map[Int, TSymEntry], sums: in Map[String, Int], sites: in Map[String, String]
): Unit {
  for sk in mapKeys(env.syms) {
    match mapGet(env.syms, sk) {
      case Some(en) -> if not syms.containsKey(sk) { syms.add(sk, en) }
      case None -> ()
    }
  }
  for k in mapKeys(env.uncovered) {
    val add = match mapGet(env.uncovered, k) { case Some(n) -> n; case None -> 0 }
    val had = match mapGet(sums, k) { case Some(n) -> n; case None -> 0 }
    if sums.containsKey(k) {
      sums.remove(k)
    }
    sums.add(k, had + add)
  }
  for k in mapKeys(env.sites) {
    match mapGet(env.sites, k) {
      case Some(at) -> if not sites.containsKey(k) { sites.add(k, at) }
      case None -> ()
    }
  }
}

/// Record the declared type parameters of each generic `impl` of `file`, by the DefPath key of its members'
/// owner (`TyConvCtx.implOwners`).
func noteImplOwners(ctx: in TyConvCtx, tbl: in SymbolTable, file: in SourceFile): Unit {
  val pkg = modulePathJoin(file.packageDecl.path.segments)
  for site in memberSites(ctx, tbl, file) {
    if isSome(site.implTarget) and site.owner.names.count > 0 {
      match memberSymOf(tbl, pkg, site) {
        case Some(sym) -> match defPathKeyOf(tbl.interner, sym) {
          case Some(k) -> {
            val owner = memberOwnerKey(k)
            if not ctx.implOwners.containsKey(owner) {
              ctx.implOwners.add(owner, site.owner.names)
            }
          }
          case None -> ()
        }
        case None -> ()
      }
    }
  }
}

/// Build every function body of `file` that has one, each with a fresh `BuildEnv`
/// sharing one synthetic node counter, into a package named `name`.
pub func buildPackage(ctx: in TyConvCtx, tbl: in SymbolTable, file: in SourceFile, name: in String): PackageBuild {
  val funcs: List[TFnDecl] = newList()
  val syms: Map[Int, TSymEntry] = newMap()
  val failed: List[FnBuildFailure] = newList()
  var total = 0
  var built = 0
  val sums: Map[String, Int] = newMap()
  val sites: Map[String, String] = newMap()
  val counter: List[Int] = newList()
  counter.add(firstSynthNodeId())
  ctx.curPkg.clear()
  ctx.curPkg.add(modulePathJoin(file.packageDecl.path.segments))
  noteImplOwners(ctx, tbl, file)
  val bodiless: List[TFnDecl] = newList()
  for it in file.items {
    match it.kind {
      case IFunc(decl) -> match decl.body {
        case Some(_) -> {
          total = total + 1
          val env = newBuildEnvSharing(ctx, counter)
          // An `@externTarget` function is the host's: its source body (`= ()`) is a placeholder the checker
          // never types, so the TIR describes it by its signature alone (D473).
          val declared = if hasExternTargetAnnotation(decl.annotations) {
            buildFnSigDecl(env, decl, tbl)
          } else {
            buildFnDecl(env, decl, tbl)
          }
          match declared {
            case Some(fd) -> {
              built = built + 1
              funcs.add(fd)
              if not syms.containsKey(fd.sym.id) {
                syms.add(fd.sym.id, ownFnEntry(fd))
              }
            }
            case None -> {
              val fsym = symTableFuncSymOfIn(tbl, ctx.curPkg[0], decl)
              failed.add(
                FnBuildFailure(
                  name = decl.name,
                  sym = fsym,
                  messages = env.errors,
                  path = defPathKey(tbl, fsym),
                  uncovered = env.uncovered,
                  sites = env.sites,
                  rejected = env.errors.count > 0 and isRejectionMessage(env.errors[0])
                )
              )
              if env.errors.count > 0 and isRejectionMessage(env.errors[0]) {
                total = total - 1
              }
            }
          }
          absorbEnv(env, syms, sums, sites)
        }
        case None -> match buildFnSigDecl(newBuildEnvSharing(ctx, counter), decl, tbl) {
          case Some(fd) -> bodiless.add(fd)
          case None -> ()
        }
      }
      case _ -> ()
    }
  }
  val pkgName = modulePathJoin(file.packageDecl.path.segments)
  val memberFns: List[TFnDecl] = newList()
  val sigOnlyFns: List[TFnDecl] = newList()
  val entryFns: Map[Int, Bool] = newMap()
  // The members of each `impl` block, by block (`buildImplDecls`).
  val implMembers: Map[String, List[SymbolId]] = newMap()
  for site in memberSites(ctx, tbl, file) {
    total = total + 1
    val env = newBuildEnvSharing(ctx, counter)
    match buildMember(env, tbl, pkgName, site) {
      case Some(fd) -> {
        built = built + 1
        funcs.add(fd)
        memberFns.add(fd)
        if isSome(site.implTarget) {
          match mapGet(implMembers, site.owner.key) {
            case Some(ms) -> ms.add(fd.sym)
            case None -> {
              val ms: List[SymbolId] = newList()
              ms.add(fd.sym)
              implMembers.add(site.owner.key, ms)
            }
          }
        }
        // Two sites can share a symbol (a stub impl shares its member's span), and a map add of a
        // key already present would fail.
        if site.isEntry and not entryFns.containsKey(fd.sym.id) {
          entryFns.add(fd.sym.id, true)
        }
      }
      case None -> {
        val msym = memberSymOf(tbl, pkgName, site)
        failed.add(
          FnBuildFailure(
            name = site.name,
            sym = msym,
            messages = env.errors,
            path = defPathKey(tbl, msym),
            uncovered = env.uncovered,
            sites = env.sites,
            rejected = env.errors.count > 0 and isRejectionMessage(env.errors[0])
          )
        )
        if env.errors.count > 0 and isRejectionMessage(env.errors[0]) {
          total = total - 1
        }
        // The member still has a signature: describe it by its declaration, so a call site's
        // instantiated signature is not taken for it.
        match buildMemberSig(newBuildEnvSharing(ctx, counter), tbl, pkgName, site) {
          case Some(sd) -> {
            sigOnlyFns.add(sd)
            if site.isEntry and not entryFns.containsKey(sd.sym.id) {
              entryFns.add(sd.sym.id, true)
            }
          }
          case None -> ()
        }
      }
    }
    absorbEnv(env, syms, sums, sites)
  }
  // A member the package builds is described by its declaration, not by the first call site's
  // signature: a call of a member of a generic type sees the receiver's arguments, not the
  // owner's parameters (D579), and a signature that cannot be converted leaves no entry.  The
  // kind a call recorded is kept: a call of a protected type's `func` is recorded as an entry.
  val memberEntries: Map[Int, TSymEntry] = newMap()
  val described: List[TFnDecl] = newList()
  for fd in memberFns {
    described.add(fd)
  }
  for fd in sigOnlyFns {
    described.add(fd)
  }
  for fd in described {
    if not memberEntries.containsKey(fd.sym.id) {
      val own = ownFnEntry(fd)
      val callKind: TSymKind = match mapGet(syms, fd.sym.id) { case Some(prev) -> prev.kind; case None -> TSkFunc }
      val kind: TSymKind = if entryFns.containsKey(fd.sym.id) { TSkEntry } else { callKind }
      memberEntries.add(
        fd.sym.id,
        TSymEntry(
          sym = own.sym,
          kind = kind,
          typeParamCount = own.typeParamCount,
          sig = own.sig,
          fields = own.fields,
          ty = own.ty,
          mutable = own.mutable
        )
      )
    }
  }
  // Every case of every union and enum the table holds is described, not only the ones a body reaches:
  // a pass that instantiates a generic union (`Lyric.Tir.Mono`) needs all of its cases.
  val caseEnv = newBuildEnvSharing(ctx, counter)
  val caseParents = caseSymbolsByParent(tbl)
  for pk in mapKeys(caseParents) {
    match mapGet(caseParents, pk) {
      case Some(cl) -> {
        for cs in cl {
          noteCaseSym(caseEnv, cs)
        }
      }
      case None -> ()
    }
  }
  absorbEnv(caseEnv, syms, sums, sites)
  val eqFns: Map[Int, TFnDecl] = newMap()
  val eqPkg = modulePathJoin(file.packageDecl.path.segments)
  for it in file.items {
    match it.kind {
      case IRecord(decl) -> noteRecordEqFn(ctx, counter, syms, eqFns, eqPkg, decl, it.span)
      case IExposedRec(decl) -> noteRecordEqFn(ctx, counter, syms, eqFns, eqPkg, decl, it.span)
      case _ -> ()
    }
  }
  val fieldDefaults: Map[Int, Map[String, TExpr]] = newMap()
  for it in file.items {
    match it.kind {
      case IRecord(decl) -> noteFieldDefaultExprs(ctx, counter, syms, fieldDefaults, eqPkg, decl)
      case IExposedRec(decl) -> noteFieldDefaultExprs(ctx, counter, syms, fieldDefaults, eqPkg, decl)
      case _ -> ()
    }
  }
  val moduleVals = buildModuleVals(ctx, counter, syms, sums, sites, eqPkg, file)
  val wires = buildWires(ctx, counter, syms, sums, sites, eqPkg, file)
  val decls = buildDeclTables(ctx, counter, syms, sums, sites, eqPkg, file)
  val all: Map[Int, TSymEntry] = newMap()
  for sk in mapKeys(syms) {
    match mapGet(syms, sk) {
      case Some(en) -> if not memberEntries.containsKey(sk) { all.add(sk, en) }
      case None -> ()
    }
  }
  for mk in mapKeys(memberEntries) {
    match mapGet(memberEntries, mk) {
      case Some(me) -> all.add(mk, me)
      case None -> ()
    }
  }
  for te in typeEntries(tbl) {
    if not all.containsKey(te.sym.id) {
      all.add(te.sym.id, te)
    }
  }
  val entries: List[TSymEntry] = newList()
  val names: Map[Int, String] = newMap()
  for k in mapKeys(all) {
    match mapGet(all, k) {
      case Some(en) -> {
        entries.add(en)
        noteName(tbl, names, en.sym)
      }
      case None -> ()
    }
  }
  for fd in funcs {
    noteName(tbl, names, fd.sym)
  }
  val cases = caseSymbolsByParent(tbl)
  for pk in mapKeys(cases) {
    match mapGet(cases, pk) {
      case Some(l) -> {
        for cs in l {
          noteName(tbl, names, cs)
        }
      }
      case None -> ()
    }
  }
  PackageBuild(
    pkg = TPackage(
      name = name,
      symbols = entries,
      funcs = funcs,
      impls = buildImplDecls(ctx, tbl, file, implMembers),
      vals = moduleVals,
      wires = wires,
      types = decls.types,
      externFuncs = decls.externFuncs,
      configs = decls.configs
    ),
    failed = failed,
    total = total,
    built = built,
    names = names,
    cases = cases,
    uncovered = sums,
    sites = sites,
    eqFns = eqFns,
    fieldDefaults = fieldDefaults,
    bodiless = bodiless
  )
}

/// A module value's initialiser with a widened or negated literal as one literal of the declared type (`val N: Long =
/// 5`, `val M: Int = -3`), which a backend takes as a constant without an instruction (D1035).  Anything else is as
/// it was built.
func foldModuleInit(t: in TExpr): TExpr {
  match t.kind {
    case XConvert(CvWiden(_), inner0) -> {
      val inner = foldModuleInit(inner0)
      match inner.kind {
        case XLit(_) -> literalAtType(inner, t.ty)
        case _ -> t
      }
    }
    case XCall(Intrinsic(IoNeg), args) -> if args.count == 1 {
      match args[0] {
        case TArgIn(v) -> match foldModuleInit(v).kind {
          case XLit(TLInt(n)) -> if signedNumericTy(t.ty) and n > 0 {
            TExpr(id = t.id, ty = t.ty, span = t.span, kind = XLit(lit = TLInt(value = 0 - n)))
          } else {
            t
          }
          case XLit(TLFloat(x)) -> if signedNumericTy(t.ty) {
            TExpr(id = t.id, ty = t.ty, span = t.span, kind = XLit(lit = TLFloat(value = x * (0.0 - 1.0))))
          } else {
            t
          }
          case _ -> t
        }
        case _ -> t
      }
    } else {
      t
    }
    case _ -> t
  }
}

func signedNumericTy(t: in Ty): Bool {
  match t {
    case TPrim(k) -> match k {
      case TPInt -> true
      case TPLong -> true
      case TPFloat -> true
      case TPDouble -> true
      case _ -> false
    }
    case _ -> false
  }
}

/// The module-level `val`s and `const`s of `file` as typed declarations (D1035), in declaration order.  An initialiser
/// is built where no function is, converted to the declared type; a binding that is not one name (a destructuring
/// `val`) or whose initialiser does not build is left out and counted, never an error: a backend keeps lowering it from
/// the AST until it does.
func buildModuleVals(
  ctx: in TyConvCtx,
  counter: in List[Int],
  syms: in Map[Int, TSymEntry],
  sums: in Map[String, Int],
  sites: in Map[String, String],
  pkg: in String,
  file: in SourceFile,
): List[TModuleVal] {
  val res: List[TModuleVal] = newList()
  val tbl = ctx.tbl
  for it in file.items {
    var name = ""
    var ann: Option[TypeExpr] = None
    var init: Option[Expr] = None
    var isConst = false
    var counted = false
    match it.kind {
      case IConst(decl) -> {
        name = decl.name
        ann = Some(value = decl.ty)
        init = Some(value = decl.init)
        isConst = true
      }
      case IVal(decl) -> match decl.pattern.kind {
        case PBinding(n, None) -> {
          name = n
          ann = decl.ty
          init = Some(value = decl.init)
        }
        case _ -> {
          counted = true
        }
      }
      case _ -> ()
    }
    val env = newBuildEnvSharing(ctx, counter)
    if counted {
      noteUncovered(env, "a module value that is not one name")
      absorbEnv(env, syms, sums, sites)
    }
    match init {
      case Some(ix) -> {
        pushScope(env)
        env.generics.add(GenericContext(params = newList(), owners = newList(), stackDepths = newList()))
        val sym = symTableInternDefPath(tbl, topDefPath(pkg, name))
        match buildInitAt(env, it.span, ann, ix) {
          case Some(t0) -> {
            val t = foldModuleInit(t0)
            if env.errors.count == 0 {
              res.add(
                TModuleVal(
                  sym = sym,
                  name = name,
                  ty = t.ty,
                  isConst = isConst,
                  isPub = isSome(it.visibility),
                  init = t,
                  span = it.span
                )
              )
              noteModuleValSym(env, sym, t.ty, isConst)
            } else {
              noteUncovered(env, "a module value whose initialiser does not build: " + env.errors[0])
            }
          }
          case None -> {
            noteUncovered(
              env,
              "a module value whose initialiser does not build" + (if env.errors.count > 0 { ": " + env.errors[0] } else { "" })
            )
          }
        }
        absorbEnv(env, syms, sums, sites)
      }
      case None -> ()
    }
  }
  res
}

func noteRecordEqFn(
  ctx: in TyConvCtx,
  counter: in List[Int],
  syms: in Map[Int, TSymEntry],
  eqFns: in Map[Int, TFnDecl],
  pkg: in String,
  decl: in RecordDecl,
  span: in Span,
): Unit {
  match buildRecordEqFn(ctx, counter, syms, pkg, decl, span) {
    case Some(fd) -> {
      val rsym = symTableTypeSymbolId(ctx.tbl, pkg, decl.name)
      if not eqFns.containsKey(rsym.id) {
        eqFns.add(rsym.id, fd)
      }
    }
    case None -> ()
  }
}

func defPathKey(tbl: in SymbolTable, sym: in Option[SymbolId]): Option[String] {
  match sym {
    case Some(s) -> symTableDefPathKeyOf(tbl, s)
    case None -> None
  }
}

func noteName(tbl: in SymbolTable, names: in Map[Int, String], sym: in SymbolId): Unit {
  if names.containsKey(sym.id) {
    return
  }
  match symTableDefPathKeyOf(tbl, sym) {
    case Some(k) -> names.add(sym.id, k)
    case None -> ()
  }
}

func declaresDefault(fn: in FunctionDecl): Bool {
  for p in fn.params {
    if isSome(p.dflt) {
      return true
    }
  }
  false
}

func entriesOf(env: in BuildEnv): List[TSymEntry] {
  val es: List[TSymEntry] = newList()
  for k in mapKeys(env.syms) {
    match mapGet(env.syms, k) {
      case Some(e) -> es.add(e)
      case None -> ()
    }
  }
  es
}

func noteDefaults(
  tbl: in SymbolTable, acc: in Map[String, Map[String, IfDefault]], env: in BuildEnv, fd: in TFnDecl
): Unit {
  val byName: Map[String, IfDefault] = newMap()
  val es = entriesOf(env)
  for p in fd.params {
    match p.dflt {
      case Some(d) -> if not byName.containsKey(p.local.name) {
        byName.add(p.local.name, IfDefault(expr = d, entries = es))
      }
      case None -> ()
    }
  }
  if byName.count == 0 {
    return
  }
  match defPathKey(tbl, Some(value = fd.sym)) {
    case Some(k) -> if not acc.containsKey(k) { acc.add(k, byName) }
    case None -> ()
  }
}

/// Whether `t` mentions a generic parameter.
func tyMentionsParam(t: in Ty): Bool {
  match t {
    case TParam(_, _) -> true
    case TTuple(es) -> tysMentionParam(es)
    case TNullable(i) -> tyMentionsParam(i)
    case TFunc(ps, r, _) -> {
      for p in ps {
        if tyMentionsParam(p.ty) {
          return true
        }
      }
      tyMentionsParam(r)
    }
    case TArray(_, e) -> tyMentionsParam(e)
    case TSlice(e) -> tyMentionsParam(e)
    case TNamed(_, args) -> tysMentionParam(args)
    case TRefined(u, _, _, _, _, _) -> tyMentionsParam(u)
    case TExtern(h) -> tysMentionParam(h.args)
    case _ -> false
  }
}

func tysMentionParam(ts: in List[Ty]): Bool {
  for t in ts {
    if tyMentionsParam(t) {
      return true
    }
  }
  false
}

/// Whether an expression of the shapes a default is made of mentions a generic parameter in a type or a type argument.
func exprMentionsParam(e: in TExpr): Bool {
  if tyMentionsParam(e.ty) {
    return true
  }
  match e.kind {
    case XCall(callee, args) -> {
      val calleeHas = match callee { case Direct(_, targs) -> tysMentionParam(targs); case _ -> false }
      if calleeHas {
        return true
      }
      for a in args {
        match a {
          case TArgIn(v) -> if exprMentionsParam(v) { return true }
          case _ -> return true
        }
      }
      false
    }
    case XConstruct(_, fs) -> exprsMentionParam(fs)
    case XConvert(_, inner) -> exprMentionsParam(inner)
    case XListLit(es) -> exprsMentionParam(es)
    case XTuple(es) -> exprsMentionParam(es)
    case _ -> false
  }
}

func exprsMentionParam(es: in List[TExpr]): Bool {
  for x in es {
    if exprMentionsParam(x) {
      return true
    }
  }
  false
}

/// The defaults of the fields of the record `decl` (a generic record's only when they mention none of its parameters), by the record's DefPath key
/// and then the field's name: a construction that leaves a field out takes its default.
func noteFieldDefaults(
  ctx: in TyConvCtx,
  tbl: in SymbolTable,
  pkg: in String,
  counter: in List[Int],
  acc: in Map[String, Map[String, IfDefault]],
  decl: in RecordDecl,
): Unit {
  val isGenericRec = decl.generics.isSome()
  if isGenericRec {
    // A generic record's defaults are built under its own parameters; only a default that mentions none of
    // them is carried (`policy: RetryPolicy = lenientRetry()`), as one that does would need each use's
    // instantiation.
    val rid = symTableTypeSymbolId(tbl, pkg, decl.name)
    tyConvBind(ctx, decl.name, rid, recordGenericNamesOf(tbl, rid))
  }
  val built: List[IfDefault] = newList()
  val names: List[String] = newList()
  val env = newBuildEnvSharing(ctx, counter)
  pushScope(env)
  val fieldTys = recordFieldTysOf(env, symTableTypeSymbolId(tbl, pkg, decl.name))
  var fieldAt = -1
  for m in decl.members {
    match m {
      case RMField(_) -> {
        fieldAt = fieldAt + 1
      }
      case _ -> ()
    }
    match m {
      case RMField(fd) -> match fd.dflt {
        case Some(dx) -> match buildFieldDefault(env, dx, fieldTys, fieldAt) {
          case Some(t) -> if not (isGenericRec and exprMentionsParam(t)) {
            names.add(fd.name)
            built.add(IfDefault(expr = t, entries = newList()))
          }
          case None -> ()
        }
        case None -> ()
      }
      case _ -> ()
    }
  }
  if names.count == 0 {
    return
  }
  val es = entriesOf(env)
  val byName: Map[String, IfDefault] = newMap()
  var i = 0
  while i < names.count {
    if not byName.containsKey(names[i]) {
      byName.add(names[i], IfDefault(expr = built[i].expr, entries = es))
    }
    i = i + 1
  }
  match defPathKey(tbl, Some(value = symTableTypeSymbolId(tbl, pkg, decl.name))) {
    case Some(k) -> if not acc.containsKey(k) { acc.add(k, byName) }
    case None -> ()
  }
}

/// The default `dx` of the field at position `at`.  A lambda is built at the field's declared type, which settles what
/// the checker left open in it (`{ n: String -> None }`), as at a call that takes it (`buildDefaultArg`).
func buildFieldDefault(env: in BuildEnv, dx: in Expr, fieldTys: in Option[List[Ty]], at: in Int): Option[TExpr] {
  val isLambda = match dx.kind { case ELambda(_, _) -> true; case _ -> false }
  if not isLambda {
    return buildExpr(env, dx)
  }
  match fieldTys {
    case Some(tys) -> if at < tys.count { env.settled.remove(dx.nodeId); env.settled.add(dx.nodeId, tys[at]) }
    case None -> ()
  }
  val built = buildExpr(env, dx)
  env.settled.remove(dx.nodeId)
  built
}

/// The initialiser of a protected type's field, which is the field's default: a construction that
/// leaves the field out takes it (`SessionRegistry()`).  A non-generic protected type only.
record FieldInit {
  name: String
  init: Expr
}

func protectedFieldInit(pf: in ProtectedField): Option[FieldInit] {
  match pf {
    case PFVar(name, _, init, _, _, _) -> match init {
      case Some(x) -> Some(value = FieldInit(name = name, init = x))
      case None -> None
    }
    case PFLet(name, _, init, _, _, _) -> match init {
      case Some(x) -> Some(value = FieldInit(name = name, init = x))
      case None -> None
    }
    case PFImmutable(fd) -> match fd.dflt {
      case Some(x) -> Some(value = FieldInit(name = fd.name, init = x))
      case None -> None
    }
  }
}

/// The defaults of the fields of the non-generic protected type `decl`, as `noteFieldDefaults` does
/// for a record.
func noteProtectedFieldDefaults(
  ctx: in TyConvCtx,
  tbl: in SymbolTable,
  pkg: in String,
  counter: in List[Int],
  acc: in Map[String, Map[String, IfDefault]],
  decl: in ProtectedTypeDecl,
): Unit {
  // A generic type's field default is recorded too when it builds without the type's parameters (a literal): its constructor
  // takes every field, so a consumer that leaves one out must pass the declared value (D1563).
  val built: List[IfDefault] = newList()
  val names: List[String] = newList()
  val env = newBuildEnvSharing(ctx, counter)
  pushScope(env)
  for m in decl.members {
    match m {
      case PMField(pf) -> match protectedFieldInit(pf) {
        case Some(fi) -> match buildExpr(env, fi.init) {
          case Some(t) -> if not (decl.generics.isSome() and tyMentionsParam(t.ty)) {
            names.add(fi.name)
            built.add(IfDefault(expr = t, entries = newList()))
          }
          case None -> ()
        }
        case None -> ()
      }
      case _ -> ()
    }
  }
  if names.count == 0 {
    return
  }
  val es = entriesOf(env)
  val byName: Map[String, IfDefault] = newMap()
  var i = 0
  while i < names.count {
    if not byName.containsKey(names[i]) {
      byName.add(names[i], IfDefault(expr = built[i].expr, entries = es))
    }
    i = i + 1
  }
  match defPathKey(tbl, Some(value = symTableTypeSymbolId(tbl, pkg, decl.name))) {
    case Some(k) -> if not acc.containsKey(k) { acc.add(k, byName) }
    case None -> ()
  }
}

/// The default of every parameter and record field that declares one, built for a package
/// interface (docs/70 section 9.2, D482): the parameters of a package's functions and of its
/// methods, by the function's DefPath key and then the parameter's name, and the fields of its
/// non-generic records, by the record's key and the field's name, each with the declarations it
/// names.  A default is built from the package's own checker tables, so it is typed and its names
/// are resolved; one that does not build is left out and counted in no census (the consumer counts
/// the call that needs it).
pub func buildPackageDefaults(
  ctx: in TyConvCtx, tbl: in SymbolTable, file: in SourceFile
): Map[String, Map[String, IfDefault]] {
  val acc: Map[String, Map[String, IfDefault]] = newMap()
  val counter: List[Int] = newList()
  counter.add(firstSynthNodeId())
  val pkgName = modulePathJoin(file.packageDecl.path.segments)
  for it in file.items {
    match it.kind {
      case IFunc(decl) -> if declaresDefault(decl) {
        val env = newBuildEnvSharing(ctx, counter)
        match buildFnDefaultsDecl(env, decl, tbl) {
          case Some(fd) -> noteDefaults(tbl, acc, env, fd)
          case None -> ()
        }
      }
      case IRecord(decl) -> noteFieldDefaults(ctx, tbl, pkgName, counter, acc, decl)
      case IExposedRec(decl) -> noteFieldDefaults(ctx, tbl, pkgName, counter, acc, decl)
      case IProtected(decl) -> noteProtectedFieldDefaults(ctx, tbl, pkgName, counter, acc, decl)
      case _ -> ()
    }
  }
  val sites = memberSites(ctx, tbl, file)
  for isite in interfaceDefaultSites(ctx, tbl, file) {
    sites.add(isite)
  }
  for site in sites {
    if declaresDefault(site.fn) {
      val env = newBuildEnvSharing(ctx, counter)
      match buildMemberDefaults(env, tbl, pkgName, site) {
        case Some(fd) -> noteDefaults(tbl, acc, env, fd)
        case None -> ()
      }
    }
  }
  acc
}

/// How many `requires:` clauses `fn` declares of its own and `inherited` adds.
func requiresDeclared(fn: in FunctionDecl, inherited: in List[ContractClause]): Int {
  var n = 0
  for c in fn.contracts {
    match c {
      case CCRequires(_, _) -> {
        n = n + 1
      }
      case _ -> ()
    }
  }
  for c in inherited {
    match c {
      case CCRequires(_, _) -> {
        n = n + 1
      }
      case _ -> ()
    }
  }
  n
}

/// How many `ensures:` clauses `fn` declares of its own and `inherited` adds.
func ensuresDeclared(fn: in FunctionDecl, inherited: in List[ContractClause]): Int {
  var n = 0
  for c in fn.contracts {
    match c {
      case CCEnsures(_, _) -> {
        n = n + 1
      }
      case _ -> ()
    }
  }
  for c in inherited {
    match c {
      case CCEnsures(_, _) -> {
        n = n + 1
      }
      case _ -> ()
    }
  }
  n
}

/// A clause with the blocks that only wrap their value removed: a quantifier's braced body is a block of one
/// expression, which the interface records as the expression.
func unwrapValueBlocks(e: in TExpr): TExpr {
  val w = newWalker(
    { x: TExpr -> None },
    { x: TExpr ->
      match x.kind {
        case XBlock(stmts, Some(tail)) -> if stmts.count == 0 { tail } else { x }
        case _ -> x
      }
    }
  )
  walkExpr(w, e)
}

func noteContracts(
  tbl: in SymbolTable,
  acc: in Map[String, IfContracts],
  env: in BuildEnv,
  fd: in Option[TFnDecl],
  fn: in FunctionDecl,
  inherited: in List[ContractClause],
  sym: in Option[SymbolId],
): Unit {
  val declared = requiresDeclared(fn, inherited)
  val postDeclared = ensuresDeclared(fn, inherited)
  val key = match fd { case Some(d) -> defPathKey(tbl, Some(value = d.sym)); case None -> defPathKey(tbl, sym) }
  val k = match key { case Some(x) -> x; case None -> return }
  if acc.containsKey(k) {
    return
  }
  val preClauses: List[IfClause] = newList()
  val postClauses: List[IfClause] = newList()
  val locals: List[Int] = newList()
  match fd {
    case Some(d) -> {
      for p in d.params {
        locals.add(p.local.id.id)
      }
      var i = 0
      while i < d.preconds.count {
        val pe = unwrapValueBlocks(d.preconds[i])
        if contractCarriable(pe) {
          preClauses.add(IfClause(expr = pe, text = d.precondTexts[i]))
        }
        i = i + 1
      }
      var j = 0
      while j < d.postconds.count {
        val qe = unwrapValueBlocks(d.postconds[j])
        if contractCarriable(qe) {
          postClauses.add(IfClause(expr = qe, text = d.postcondTexts[j]))
        }
        j = j + 1
      }
    }
    case None -> ()
  }
  // A `requires:` the interface cannot record leaves the contract incomplete: a caller must not read its
  // absence as "no precondition".
  acc.add(
    k,
    IfContracts(
      paramLocals = locals,
      pre = preClauses,
      post = postClauses,
      complete = preClauses.count == declared,
      postComplete = postClauses.count == postDeclared,
      entries = entriesOf(env)
    )
  )
}

/// The contract of every function and member of the package, built for its interface (docs/70 §10.1,
/// D1180), by the function's DefPath key: its `requires:` and `ensures:` clauses as typed expressions over
/// its parameters, with the declarations they name, and whether every `requires:` was recorded.  A
/// function that declares no clause has an empty complete contract, so a reader of the interface can tell
/// it from one whose contract was not recorded.  A clause the builder has no case for, or the codec no
/// kind for, is left out and makes the contract incomplete when it is a `requires:`.
pub func buildPackageContracts(ctx: in TyConvCtx, tbl: in SymbolTable, file: in SourceFile): Map[String, IfContracts] {
  val acc: Map[String, IfContracts] = newMap()
  val counter: List[Int] = newList()
  counter.add(firstSynthNodeId())
  val pkgName = modulePathJoin(file.packageDecl.path.segments)
  for it in file.items {
    match it.kind {
      case IFunc(decl) -> {
        val env = newBuildEnvSharing(ctx, counter)
        val none: List[ContractClause] = newList()
        noteContracts(tbl, acc, env, buildFnContractsDecl(env, decl, tbl), decl, none, symTableFuncSymOf(tbl, decl))
      }
      case _ -> ()
    }
  }
  val sites = memberSites(ctx, tbl, file)
  for isite in interfaceSigSites(ctx, tbl, file, true) {
    sites.add(isite)
  }
  for site in sites {
    val env = newBuildEnvSharing(ctx, counter)
    noteContracts(
      tbl,
      acc,
      env,
      buildMemberContracts(env, tbl, pkgName, site),
      site.fn,
      site.inherited,
      memberSymOf(tbl, pkgName, site)
    )
  }
  acc
}

/// The defaults of the fields of the non-generic record `decl`, built and converted to each field's type (D902).  A
/// record with no defaults, a generic one, or one with a default that does not build or convert has no entry: a
/// partial set would let a zero value take a field's own zero where the declaration says otherwise.
func noteFieldDefaultExprs(
  ctx: in TyConvCtx,
  counter: in List[Int],
  syms: in Map[Int, TSymEntry],
  defaults: in Map[Int, Map[String, TExpr]],
  pkg: in String,
  decl: in RecordDecl,
): Unit {
  if isSome(decl.generics) or decl.isForeign {
    return
  }
  val tbl = ctx.tbl
  val rsym = symTableTypeSymbolId(tbl, pkg, decl.name)
  val env = newBuildEnvSharing(ctx, counter)
  pushScope(env)
  val byName: Map[String, TExpr] = newMap()
  val declared = fieldsOfRecord(tbl, rsym)
  for m in decl.members {
    match m {
      case RMField(fd) -> match fd.dflt {
        case Some(dx) -> {
          var want: Option[Ty] = None
          for f in declared {
            if f.name == fd.name {
              match tyOfType(ctx, f.ty) {
                case Ok(w) -> {
                  want = Some(value = w)
                }
                case Err(_) -> ()
              }
            }
          }
          val w = match want { case Some(x) -> x; case None -> return }
          // A bare `None` or `[]` default has no type of its own: the field's type settles it.
          settleHole(env, dx, w)
          val built = match buildExpr(env, dx) { case Some(t) -> t; case None -> return }
          val fitted = if tyEq(built.ty, w) {
            built
          } else {
            match convertValue(env, built, w) {
              case Some(c) -> c
              case None -> return
            }
          }
          byName.add(fd.name, fitted)
        }
        case None -> ()
      }
      case _ -> ()
    }
  }
  if byName.count == 0 or env.errors.count > 0 {
    return
  }
  for sk in mapKeys(env.syms) {
    match mapGet(env.syms, sk) {
      case Some(en) -> if not syms.containsKey(sk) { syms.add(sk, en) }
      case None -> ()
    }
  }
  defaults.add(rsym.id, byName)
}
