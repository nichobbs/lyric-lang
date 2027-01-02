//! callsite_rewrite.l - Lyric.Tir.Callsite: caller-side precondition checks (docs/70 §10.2).
//!
//! A direct call of a function of another package of the bundle that has the entry points `Lyric.CallsiteExpand`
//! appended becomes: bind the arguments, call `__lyric_pre_<f>(args.., site)`, call `__lyric_body_<f>(args..)`.
//! An `out` argument is passed on unread and an `inout` argument is read for the check and passed on, so only a
//! place that can be read twice with no effect, and that no later argument can change, is rewritten.
//! A precondition failure then names the caller's site, and no precondition is evaluated twice. A call inside the
//! callee's package, through an interface or a function value, or of a function without the entries, is left alone
//! and keeps the callee's own check.
package Lyric.Tir.Callsite

import Std.Core
import Std.Collections
import Std.String as Str
import Std.Path as Path
import Lyric.Lexer
import Lyric.Symbols
import Lyric.Tir
import Lyric.Iface
import Lyric.Tir.Build
import Lyric.Tir.Walk
import Lyric.CallsiteExpand
import Lyric.ContractElaborator.{invariantCheckerName, invariantSiteCheckerName}

// A type's construction checker that also reports the construction site (`Lyric.ContractElaborator`).
record SiteChecker {
  fn: TFnDecl
  sym: TSymEntry
}

record Entry {
  pre: TFnDecl
  body: TFnDecl
  preSym: TSymEntry
  bodySym: TSymEntry
}

// An `impl` method a direct call can be checked for: the interface it implements and the implementing type.
record ImplMethod {
  iface: SymbolId
  target: Ty
  ifaceArgs: List[Ty]
}

// The compiled libraries of the build: their hidden functions by package, read from each one's interface once.
record Restored {
  dep: DepDefaults
  cache: Map[String, Iface]
  names: Map[String, Map[String, Bool]]
}

/// What the rewrite of one package needs: the calling function's package, the file table, the counters, and the
/// symbols it adds.
record Ctx {
  pkg: List[String]
  files: List[String]
  nextNode: List[Int]
  nextLocal: List[Int]
  used: List[TSymEntry]
  /// The calls replaced by a check-then-call block, by the block's node id.
  rewritten: Map[Int, TExpr]
}

func firstNodeId(): Int {
  650000000
}

func firstLocalId(): Int {
  1300000000
}

// `(package, name)` of a DefPath key; the name of a member keeps its type, `Type::name`.
func keyParts(key: in String): Option[(String, String)] {
  val sep = indexOfSep(key)
  if sep < 0 {
    return None
  }
  var cut = key.length
  var i = sep + 2
  while i < key.length {
    if key.substring(i, 1) == "(" {
      cut = i
      i = key.length
    }
    i = i + 1
  }
  Some(value = (key.substring(0, sep), key.substring(sep + 2, cut - sep - 2)))
}

func indexOfSep(key: in String): Int {
  var i = 0
  while i + 1 < key.length {
    if key.substring(i, 2) == "::" {
      return i
    }
    i = i + 1
  }
  -1
}

// The type part of a member's name, separator included, or "".
func ownerPart(name: in String): String {
  var at = 0
  var i = 0
  while i + 1 < name.length {
    if name.substring(i, 2) == "::" {
      at = i + 2
    }
    i = i + 1
  }
  name.substring(0, at)
}

func leafName(name: in String): String {
  name.substring(ownerPart(name).length, name.length - ownerPart(name).length)
}

func symEntryOf(pb: in PackageBuild, sym: in SymbolId): Option[TSymEntry] {
  for e in pb.pkg.symbols {
    if e.sym.id == sym.id {
      return Some(value = e)
    }
  }
  None
}

// The helpers of every expanded function of `pkgs`, by the function's symbol id. A name with two helpers of one
// parameter count is matched by parameter types; a helper that cannot be told apart is left out.
func collectEntries(it: in DefPathInterner, pkgs: in List[PackageBuild]): Map[Int, Entry] {
  val res: Map[Int, Entry] = newMap()
  for pb in pkgs {
    val pres: List[TFnDecl] = newList()
    val bodies: List[TFnDecl] = newList()
    val originals: List[TFnDecl] = newList()
    for f in pb.pkg.funcs {
      match simpleName(it, f.sym) {
        case Some(n) -> {
          if leafName(n).startsWith(preName("")) {
            pres.add(f)
          } else if leafName(n).startsWith(bodyName("")) {
            bodies.add(f)
          } else {
            originals.add(f)
          }
        }
        case None -> ()
      }
    }
    if pres.count == 0 {
      continue
    }
    for f in originals {
      val name = match simpleName(it, f.sym) { case Some(n) -> n; case None -> continue }
      val owner = ownerPart(name)
      val leaf = leafName(name)
      val pre = helperOf(it, pres, owner + preName(leaf), f, valueParams(f), 1)
      val body = helperOf(it, bodies, owner + bodyName(leaf), f, f.params, 0)
      match pre {
        case Some(p) -> match body {
          case Some(b) -> match symEntryOf(pb, p.sym) {
            case Some(pe) -> match symEntryOf(pb, b.sym) {
              case Some(be) -> res.add(
                f.sym.id,
                Entry(
                  pre = p,
                  body = b,
                  preSym = pe,
                  bodySym = be
                )
              )
              case None -> ()
            }
            case None -> ()
          }
          case None -> ()
        }
        case None -> ()
      }
    }
  }
  res
}

// The site-reporting checker of every construction checker of `pkgs`, by the latter's symbol id.
func collectSiteCheckers(it: in DefPathInterner, pkgs: in List[PackageBuild]): Map[Int, SiteChecker] {
  val res: Map[Int, SiteChecker] = newMap()
  for pb in pkgs {
    val sites: Map[String, TFnDecl] = newMap()
    for f in pb.pkg.funcs {
      match simpleName(it, f.sym) {
        case Some(n) -> if n.startsWith(invariantSiteCheckerName("")) { sites.add(n, f) }
        case None -> ()
      }
    }
    for f in pb.pkg.funcs {
      match simpleName(it, f.sym) {
        case Some(n) -> if n.startsWith(invariantCheckerName("")) and f.params.count == 1 {
          val typeName = n.substring(invariantCheckerName("").length, n.length - invariantCheckerName("").length)
          match mapGet(sites, invariantSiteCheckerName(typeName)) {
            case Some(s) -> match symEntryOf(pb, s.sym) {
              case Some(e) -> res.add(f.sym.id, SiteChecker(fn = s, sym = e))
              case None -> ()
            }
            case None -> ()
          }
        }
        case None -> ()
      }
    }
  }
  res
}

func simpleName(it: in DefPathInterner, sym: in SymbolId): Option[String] {
  match defPathKeyOf(it, sym) {
    case Some(k) -> match keyParts(k) { case Some((_, n)) -> Some(value = n); case None -> None }
    case None -> None
  }
}

// The package of any DefPath key, a member of a type included.
func packageOf(it: in DefPathInterner, sym: in SymbolId): String {
  match defPathKeyOf(it, sym) {
    case Some(k) -> {
      val sep = indexOfSep(k)
      if sep < 0 {
        ""
      } else {
        k.substring(0, sep)
      }
    }
    case None -> ""
  }
}

// The parameters a precondition entry takes: all but the `out` ones, which have no value yet.
func valueParams(f: in TFnDecl): List[TParamDecl] {
  val res: List[TParamDecl] = newList()
  for p in f.params {
    match p.mode {
      case TMOut -> ()
      case _ -> res.add(p)
    }
  }
  res
}

// The helper of `f` called `name` whose parameters are `params` plus `extra` more.
func helperOf(
  it: in DefPathInterner,
  helpers: in List[TFnDecl],
  name: in String,
  f: in TFnDecl,
  params: in List[TParamDecl],
  extra: in Int,
): Option[TFnDecl] {
  val found: List[TFnDecl] = newList()
  for h in helpers {
    match simpleName(it, h.sym) {
      case Some(n) -> if n == name and h.params.count == params.count + extra and h.typeParams.count == f.typeParams.count {
        found.add(h)
      }
      case None -> ()
    }
  }
  if found.count == 1 {
    return Some(value = found[0])
  }
  for h in found {
    var same = true
    var i = 0
    while i < params.count {
      if not tyEq(h.params[i].local.ty, params[i].local.ty) {
        same = false
      }
      i = i + 1
    }
    if same {
      return Some(value = h)
    }
  }
  None
}

func node(c: in Ctx): NodeId {
  val n = c.nextNode[0]
  c.nextNode[0] = n + 1
  NodeId(id = n)
}

// The caller's site: `Pkg/file.l:line:column`. Only the file's name, so a build's output does not depend on where it ran.
func siteText(c: in Ctx, e: in TExpr): String {
  val at = e.span.startPos
  val file = if at.fileId >= 0 and at.fileId < c.files.count { Path.basename(c.files[at.fileId]) } else { "?" }
  c.pkg[0] + "/" + file + ":" + toString(at.line) + ":" + toString(at.column)
}

func addUsed(c: in Ctx, e: in TSymEntry): Unit {
  for u in c.used {
    if u.sym.id == e.sym.id {
      return
    }
  }
  c.used.add(e)
}

// A read of a place has no effect: a local, a global, or a field chain on one of them, indexed (if at all) by a
// literal or a local.  An out-of-range index panics at the check's read rather than at the call.
func stableExpr(e: in TExpr): Bool {
  match e.kind {
    case XLit(_) -> true
    case XLocal(_) -> true
    case XGlobal(_, _) -> true
    case XField(recv, _) -> stableExpr(recv)
    case _ -> false
  }
}

func stablePlace(p: in TPlace): Bool {
  match p.kind {
    case PlLocal(_) -> true
    case PlGlobal(_) -> true
    case PlField(recv, _) -> stableExpr(recv)
    case PlIndex(recv, idx, _) -> stableExpr(recv) and stableExpr(idx)
  }
}

// Every `inout` and `out` place is stable and no argument after it runs code, which could change what the place names.
func byRefPlacesStable(args: in List[TArg]): Bool {
  var seen = false
  for a in args {
    match a {
      case TArgInout(place) -> {
        if not stablePlace(place) {
          return false
        }
        seen = true
      }
      case TArgIn(value) -> {
        if seen and not stableExpr(value) {
          return false
        }
      }
      case TArgOut(place) -> {
        if not stablePlace(place) {
          return false
        }
        seen = true
      }
    }
  }
  true
}

// `e`, a `stableExpr`, with a node id of its own on every node: the place it came from stays in the body's call.
func stableCopy(c: in Ctx, e: in TExpr): TExpr {
  val kind: TExprKind = match e.kind {
    case XField(recv, field) -> XField(recv = stableCopy(c, recv), field = field)
    case _ -> e.kind
  }
  TExpr(id = node(c), ty = e.ty, span = e.span, kind = kind)
}

func placeRead(c: in Ctx, p: in TPlace, sp: in Span): TExpr {
  val kind: TExprKind = match p.kind {
    case PlLocal(local) -> XLocal(local = local)
    case PlGlobal(sym) -> XGlobal(sym = sym, typeArgs = newList())
    case PlField(recv, field) -> XField(recv = stableCopy(c, recv), field = field)
    case PlIndex(recv, idx, how) -> XIndex(
      recv = stableCopy(c, recv),
      idx = stableCopy(c, idx),
      how = how
    )
  }
  TExpr(id = node(c), ty = p.ty, span = sp, kind = kind)
}

// A construction (`__lyric_checked_T(value)`) passes its site to the checker that reports it.
func atConstruction(c: in Ctx, site: in SiteChecker, typeArgs: in List[Ty], value: in TArg, e: in TExpr): TExpr {
  val text = TExpr(id = node(c), ty = tyString(), span = e.span, kind = XLit(lit = TLString(text = siteText(c, e))))
  val args: List[TArg] = newList()
  args.add(value)
  args.add(TArgIn(value = text))
  addUsed(c, site.sym)
  e.copy(kind = XCall(callee = Direct(sym = site.fn.sym, typeArgs = typeArgs), args = args))
}

func rewriteCall(
  c: in Ctx,
  it: in DefPathInterner,
  entries: in Map[Int, Entry],
  sites: in Map[Int, SiteChecker],
  ifaces: in Map[String, List[SiteChecker]],
  impls: in Map[Int, ImplMethod],
  implPres: in Map[String, List[SiteChecker]],
  restored: in Restored,
  symbols: in Map[Int, TSymEntry],
  e: in TExpr,
): TExpr {
  match e.kind {
    case XCall(callee, args) -> match callee {
      case Direct(sym, typeArgs) -> {
        match mapGet(sites, sym.id) {
          case Some(site) -> if args.count == 1 { return atConstruction(c, site, typeArgs, args[0], e) }
          case None -> ()
        }
        match mapGet(impls, sym.id) {
          case Some(found) -> return rewriteImplCall(c, it, ifaces, restored, implPres, found, sym, typeArgs, args, e)
          case None -> ()
        }
        val entry = match mapGet(entries, sym.id) {
          case Some(x) -> x
          case None -> return rewriteRestored(c, it, restored, symbols, sym, typeArgs, args, e)
        }
        if packageOf(it, sym) == c.pkg[0] or args.count != entry.body.params.count {
          return e
        }
        if not byRefPlacesStable(args) {
          return e
        }
        val (stmts, reads) = checkedArgs(c, e, args, entry.pre.sym, typeArgs)
        addUsed(c, entry.preSym)
        addUsed(c, entry.bodySym)
        rewrittenCall(c, e, stmts, Direct(sym = entry.body.sym, typeArgs = typeArgs), reads)
      }
      case Interface(iface, ifaceArgs, method, typeArgs) -> {
        rewriteIfaceCall(c, it, ifaces, restored, implPres, iface, ifaceArgs, method, typeArgs, callee, args, e)
      }
      case _ -> e
    }
    case XAwait(inner) -> awaitOutside(c, e, inner)
    // The walker visits the call before this node, so a rewritten operand is already recorded.
    // A `spawn` keeps the callee's own check: its operand has to stay a call.
    case XSpawn(inner) -> match mapGet(c.rewritten, inner.id.id) {
      case Some(call) -> e.copy(kind = XSpawn(inner = call))
      case None -> e
    }
    case _ -> e
  }
}

// A call through an interface: the interface's `requires:` are checked at the caller, and, when the receiver is a
// record converted at this call (the implementation is then known), the clauses its `impl` adds (D1699).
func rewriteIfaceCall(
  c: in Ctx,
  it: in DefPathInterner,
  ifaces: in Map[String, List[SiteChecker]],
  restored: in Restored,
  implPres: in Map[String, List[SiteChecker]],
  iface: in SymbolId,
  ifaceArgs: in List[Ty],
  method: in SymbolId,
  typeArgs: in List[Ty],
  callee: in Callee,
  args: in List[TArg],
  e: in TExpr,
): TExpr {
  if args.count == 0 or not byRefPlacesStable(args) {
    return e
  }
  // The arguments a generic interface's or method's entry is instantiated with. A compiled library's generic entry
  // is not called.
  val entryArgs: List[Ty] = newList()
  for t in ifaceArgs {
    entryArgs.add(t)
  }
  for t in typeArgs {
    entryArgs.add(t)
  }
  val inherited: Option[TSymEntry] = if packageOf(it, method) == c.pkg[0] {
    None
  } else {
    match ifacePreFor(it, ifaces, iface, method, args, entryArgs.count) {
      case Some(p) -> Some(value = p.sym)
      case None -> if entryArgs.count > 0 { None } else { restoredIfacePre(c, it, restored, iface, method, args) }
    }
  }
  // The arguments the `impl`'s entry takes are the records themselves: each converted argument is bound at its own
  // type and converted again for the call.
  val own = if entryArgs.count > 0 { None } else { implEntryOfReceiver(c, it, implPres, iface, method, args) }
  match own {
    case None -> match inherited {
      case Some(pre) -> {
        val (stmts, reads) = checkedArgs(c, e, args, pre.sym, entryArgs)
        addUsed(c, pre)
        rewrittenCall(c, e, stmts, callee, reads)
      }
      case None -> e
    }
    case Some(entry) -> {
      val (mine, targets) = entry
      val plain: List[TArg] = newList()
      val upcasts: Map[Int, Bool] = newMap()
      var position = 0
      for a in args {
        match a {
          case TArgIn(value) -> match upcastInner(value, targets) {
            case Some(inner) -> {
              upcasts.add(position, true)
              plain.add(TArgIn(value = inner))
            }
            case None -> plain.add(a)
          }
          case _ -> plain.add(a)
        }
        position = position + 1
      }
      val ifaceTy = TNamed(iface, newList())
      val (stmts, reads) = match inherited {
        case Some(pre) -> checkedArgs(
          c,
          e,
          plain,
          pre.sym,
          newList(),
          upcasts,
          ifaceTy,
          Some(value = mine.sym)
        )
        case None -> checkedArgs(c, e, plain, mine.sym, newList())
      }
      match inherited {
        case Some(pre) -> addUsed(c, pre)
        case None -> ()
      }
      addUsed(c, mine)
      val converted: List[TArg] = newList()
      var at = 0
      for r in reads {
        match r {
          case TArgIn(value) -> if upcasts.containsKey(at) {
            converted.add(
              TArgIn(
                value = TExpr(
                  id = node(c),
                  ty = ifaceTy,
                  span = value.span,
                  kind = XConvert(kind = CvUpcast(iface = iface), inner = value)
                )
              )
            )
          } else {
            converted.add(r)
          }
          case _ -> converted.add(r)
        }
        at = at + 1
      }
      rewrittenCall(c, e, stmts, callee, converted)
    }
  }
}

// `value` before its conversion to an interface, when it was converted from `target`.
func upcastInner(value: in TExpr, target: in Ty): Option[TExpr] {
  match value.kind {
    case XConvert(kind, inner) -> match kind {
      case CvUpcast(_) -> if tyEq(inner.ty, target) { Some(value = inner) } else { None }
      case _ -> None
    }
    case _ -> None
  }
}

// The entry of the clauses the receiver's `impl` adds to `method`, and the receiver's type, when the receiver is a
// record of another package converted at the call.
func implEntryOfReceiver(
  c: in Ctx,
  it: in DefPathInterner,
  implPres: in Map[String, List[SiteChecker]],
  iface: in SymbolId,
  method: in SymbolId,
  args: in List[TArg],
): Option[(TSymEntry, Ty)] {
  val receiver = match args[0] {
    case TArgIn(value) -> match value.kind {
      case XConvert(CvUpcast(_), inner) -> inner
      case _ -> return None
    }
    case _ -> return None
  }
  val (targetSym, targetName) = match receiver.ty {
    case TNamed(t, targs) -> if targs.count > 0 {
      return None
    } else {
      match simpleName(it, t) {
        case Some(n) -> (t, n)
        case None -> return None
      }
    }
    case _ -> return None
  }
  if packageOf(it, targetSym) == c.pkg[0] {
    return None
  }
  val ifaceName = match simpleName(it, iface) { case Some(n) -> n; case None -> return None }
  val name = match simpleName(it, method) { case Some(n) -> leafName(n); case None -> return None }
  val key = packageOf(it, targetSym) + "::" + ifaceName + "::" + targetName + "::" + name
  val candidates = match mapGet(implPres, key) { case Some(x) -> x; case None -> return None }
  val plain: List[TArg] = newList()
  for a in args {
    match a {
      case TArgIn(value) -> match upcastInner(value, receiver.ty) {
        case Some(inner) -> plain.add(TArgIn(value = inner))
        case None -> plain.add(a)
      }
      case _ -> plain.add(a)
    }
  }
  val none: Map[Int, Bool] = newMap()
  match implPreFor(candidates, receiver.ty, receiver.ty, plain, none) {
    case Some(sym) -> Some(value = (sym, receiver.ty))
    case None -> None
  }
}

// The names of the hidden functions a compiled library `pkg` records.
func restoredNames(it: in DefPathInterner, restored: in Restored, pkg: in String): Map[String, Bool] {
  match mapGet(restored.names, pkg) {
    case Some(n) -> n
    case None -> {
      val n = depHiddenFunctionNames(restored.dep, restored.cache, pkg, it)
      restored.names[pkg] = n
      n
    }
  }
}

// The entry of a hidden function of a compiled library, when its interface records it: a symbol entry with the
// parameters `params` and result `ret`.
func restoredEntry(
  it: in DefPathInterner,
  restored: in Restored,
  pkg: in String,
  name: in String,
  typeParamCount: in Int,
  params: in List[TParamTy],
  ret: in Ty,
  isAsync: in Bool,
): Option[TSymEntry] {
  if not restoredNames(it, restored, pkg).containsKey(name + "/" + toString(params.count)) {
    return None
  }
  var holes = ""
  var i = 0
  while i < params.count {
    holes = holes + (if i == 0 { "_" } else { ",_" })
    i = i + 1
  }
  val sym = internDefPathKey(it, pkg + "::" + name + "(" + holes + ")")
  Some(
    value = TSymEntry(
      sym = sym,
      kind = TSkFunc,
      typeParamCount = typeParamCount,
      sig = Some(value = TSig(typeParamCount = typeParamCount, params = params, ret = ret, isAsync = isAsync)),
      fields = newList(),
      ty = None,
      mutable = false
    )
  )
}

// The parameters of an entry that takes `args` by value (docs/70 §10.2), or `None` when an argument is by reference:
// a compiled library's entries are bound for by-value calls only.
func valueArgTys(args: in List[TArg]): Option[List[TParamTy]] {
  val res: List[TParamTy] = newList()
  for a in args {
    match a {
      case TArgIn(value) -> res.add(TParamTy(mode = TMIn, ty = value.ty))
      case _ -> return None
    }
  }
  Some(value = res)
}

// A direct call of a function of a compiled library that has preconditions, checked at the caller.
func rewriteRestored(
  c: in Ctx,
  it: in DefPathInterner,
  restored: in Restored,
  symbols: in Map[Int, TSymEntry],
  sym: in SymbolId,
  typeArgs: in List[Ty],
  args: in List[TArg],
  e: in TExpr,
): TExpr {
  val pkg = packageOf(it, sym)
  if pkg == c.pkg[0] {
    return e
  }
  val name = match simpleName(it, sym) { case Some(n) -> n; case None -> return e }
  if name.contains("::") {
    return e
  }
  var params = match valueArgTys(args) { case Some(p) -> p; case None -> return e }
  var ret = e.ty
  var typeParamCount = 0
  // A generic function's entries are generic over its own type parameters, so they take its declared signature and
  // the call's type arguments.
  if typeArgs.count > 0 {
    val sig = match mapGet(symbols, sym.id) {
      case Some(entry) -> match entry.sig { case Some(s) -> s; case None -> return e }
      case None -> return e
    }
    if sig.typeParamCount != typeArgs.count or sig.params.count != args.count {
      return e
    }
    params = sig.params
    ret = sig.ret
    typeParamCount = sig.typeParamCount
  }
  val preParams: List[TParamTy] = newList()
  for p in params {
    preParams.add(p)
  }
  preParams.add(TParamTy(mode = TMIn, ty = tyString()))
  val pre = match restoredEntry(it, restored, pkg, preName(name), typeParamCount, preParams, tyUnit(), false) {
    case Some(p) -> p
    case None -> return e
  }
  // A consumer specialises a generic from its carried body, and the private body entry would skip the checks of the
  // public boundary, so a generic function is called itself, after the precondition entry.  Without an entry the
  // consumer can specialise, the call stays as it is and the function's own refusal names it.
  if typeArgs.count > 0 {
    val found = match defPathKeyOf(it, pre.sym) {
      case Some(key) -> match readCarriedBodyForConsumer(restored.dep, restored.cache, key, it) {
        case CarriedFound(_) -> true
        case _ -> false
      }
      case None -> false
    }
    if not found {
      return e
    }
    val (stmts, reads) = checkedArgs(c, e, args, pre.sym, typeArgs)
    addUsed(c, pre)
    return rewrittenCall(c, e, stmts, Direct(sym = sym, typeArgs = typeArgs), reads)
  }
  val body = match restoredEntry(it, restored, pkg, bodyName(name), typeParamCount, params, ret, false) {
    case Some(b) -> b
    case None -> return e
  }
  val (stmts, reads) = checkedArgs(c, e, args, pre.sym, typeArgs)
  addUsed(c, pre)
  addUsed(c, body)
  rewrittenCall(c, e, stmts, Direct(sym = body.sym, typeArgs = typeArgs), reads)
}

// The precondition entry of an interface method of a compiled library.
func restoredIfacePre(
  c: in Ctx,
  it: in DefPathInterner,
  restored: in Restored,
  iface: in SymbolId,
  method: in SymbolId,
  args: in List[TArg],
): Option[TSymEntry] {
  val pkg = packageOf(it, method)
  if pkg == c.pkg[0] {
    return None
  }
  val name = match simpleName(it, method) { case Some(n) -> n; case None -> return None }
  val at = indexOfSep(name)
  if at < 0 {
    return None
  }
  val ifaceName = name.substring(0, at)
  val methodName = name.substring(at + 2, name.length - at - 2)
  val params = match valueArgTys(args) { case Some(p) -> p; case None -> return None }
  if params.count == 0 {
    return None
  }
  match params[0].ty {
    case TNamed(s, targs) -> if not symbolIdEq(s, iface) or targs.count > 0 { return None }
    case _ -> return None
  }
  params.add(TParamTy(mode = TMIn, ty = tyString()))
  restoredEntry(it, restored, pkg, ifacePreName(ifaceName, methodName), 0, params, tyUnit(), false)
}

// Binds `args` to temporaries, calls the precondition entry `pre` with their values and the call site, and returns those
// statements with the arguments the call itself takes.
func checkedArgs(
  c: in Ctx,
  e: in TExpr,
  args: in List[TArg],
  pre: in SymbolId,
  typeArgs: in List[Ty],
  upcasts: in Map[Int, Bool] = newMap(),
  upcastTy: in Ty = tyUnit(),
  own: in Option[SymbolId] = None,
): (List[TStmt], List[TArg]) {
  // `own`, a second entry, takes the same values unconverted and is called after `pre`.
  val ownArgs: List[TArg] = newList()
  val stmts: List[TStmt] = newList()
  val reads: List[TArg] = newList()
  val preArgs: List[TArg] = newList()
  var position = 0
  for a in args {
    val converts = upcasts.containsKey(position)
    position = position + 1
    match a {
      case TArgIn(value) -> {
        val n = c.nextLocal[0]
        c.nextLocal[0] = n + 1
        val l = LocalDecl(
          id = LocalId(id = n),
          name = "__lyric_arg" + toString(n - firstLocalId()),
          ty = value.ty,
          mutable = false
        )
        val pat = TPat(id = node(c), ty = l.ty, span = value.span, kind = TpBind(decl = l, inner = None))
        stmts.add(TStmt(id = node(c), span = value.span, kind = TsLet(pat = pat, init = value)))
        val read = TExpr(id = node(c), ty = l.ty, span = value.span, kind = XLocal(local = l.id))
        reads.add(TArgIn(value = read))
        val forCheck = read.copy(id = node(c))
        ownArgs.add(TArgIn(value = read.copy(id = node(c))))
        match upcastTy {
          case TNamed(iface, _) -> if converts {
            val converted = TExpr(
              id = node(c),
              ty = upcastTy,
              span = value.span,
              kind = XConvert(kind = CvUpcast(iface = iface), inner = forCheck)
            )
            preArgs.add(TArgIn(value = converted))
          } else {
            preArgs.add(TArgIn(value = forCheck))
          }
          case _ -> preArgs.add(TArgIn(value = forCheck))
        }
      }
      case TArgInout(place) -> {
        reads.add(a)
        preArgs.add(TArgIn(value = placeRead(c, place, e.span)))
        ownArgs.add(TArgIn(value = placeRead(c, place, e.span)))
      }
      case TArgOut(_) -> reads.add(a)
    }
  }
  preArgs.add(
    TArgIn(
      value = TExpr(id = node(c), ty = tyString(), span = e.span, kind = XLit(lit = TLString(text = siteText(c, e))))
    )
  )
  val check = TExpr(
    id = node(c),
    ty = tyUnit(),
    span = e.span,
    kind = XCall(callee = Direct(sym = pre, typeArgs = typeArgs), args = preArgs)
  )
  stmts.add(TStmt(id = node(c), span = e.span, kind = TsExpr(expr = check)))
  match own {
    case Some(sym) -> {
      val site = TExpr(id = node(c), ty = tyString(), span = e.span, kind = XLit(lit = TLString(text = siteText(c, e))))
      ownArgs.add(TArgIn(value = site))
      val second = TExpr(
        id = node(c),
        ty = tyUnit(),
        span = e.span,
        kind = XCall(callee = Direct(sym = sym, typeArgs = newList()), args = ownArgs)
      )
      stmts.add(TStmt(id = node(c), span = e.span, kind = TsExpr(expr = second)))
    }
    case None -> ()
  };
  (stmts, reads)
}

// The block `e`, a call, becomes: `stmts`, then the call of `callee` with `reads`.
func rewrittenCall(c: in Ctx, e: in TExpr, stmts: in List[TStmt], callee: in Callee, reads: in List[TArg]): TExpr {
  val call = TExpr(id = node(c), ty = e.ty, span = e.span, kind = XCall(callee = callee, args = reads))
  c.rewritten[e.id.id] = e
  TExpr(id = e.id, ty = e.ty, span = e.span, kind = XBlock(stmts = stmts, tail = Some(value = call)))
}

// The precondition entry of `method` of `iface` that takes `args` (the receiver first, at the interface's own type) and
// the site; `out` arguments are not among the entry's parameters.
func ifacePreFor(
  it: in DefPathInterner,
  ifaces: in Map[String, List[SiteChecker]],
  iface: in SymbolId,
  method: in SymbolId,
  args: in List[TArg],
  typeArgCount: in Int,
): Option[SiteChecker] {
  val name = match simpleName(it, method) { case Some(n) -> n; case None -> return None }
  val candidates = match mapGet(ifaces, packageOf(it, method) + "::" + name) {
    case Some(c) -> c
    case None -> return None
  }
  if args.count == 0 {
    return None
  }
  match args[0] {
    case TArgIn(value) -> match value.ty {
      case TNamed(s, _) -> if not symbolIdEq(s, iface) { return None }
      case _ -> return None
    }
    case _ -> return None
  }
  val taken: List[TArg] = newList()
  for a in args {
    match a {
      case TArgOut(_) -> ()
      case _ -> taken.add(a)
    }
  }
  for cand in candidates {
    if cand.fn.params.count != taken.count + 1 or cand.fn.typeParams.count != typeArgCount {
      continue
    }
    // A generic entry's parameter types mention its type parameters, which the call's types do not compare with.
    if typeArgCount > 0 {
      return Some(value = cand)
    }
    var same = true
    var i = 1
    while i < taken.count {
      match taken[i] {
        case TArgIn(value) -> if not tyEq(value.ty, cand.fn.params[i].local.ty) { same = false }
        case _ -> ()
      }
      i = i + 1
    }
    if same {
      return Some(value = cand)
    }
  }
  None
}

// The precondition entries of interface methods in `pkgs`, by `<package>::<Interface>::<method>`.
func collectIfacePres(it: in DefPathInterner, pkgs: in List[PackageBuild]): Map[String, List[SiteChecker]] {
  val res: Map[String, List[SiteChecker]] = newMap()
  for pb in pkgs {
    for f in pb.pkg.funcs {
      match simpleName(it, f.sym) {
        case Some(n) -> match ifacePreParts(n) {
          case Some((iface, method)) -> {
            val key = packageOf(it, f.sym) + "::" + iface + "::" + method
            match symEntryOf(pb, f.sym) {
              case Some(entry) -> {
                val known: List[SiteChecker] = match mapGet(res, key) { case Some(k) -> k; case None -> newList() }
                known.add(SiteChecker(fn = f, sym = entry))
                res[key] = known
              }
              case None -> ()
            }
          }
          case None -> ()
        }
        case None -> ()
      }
    }
  }
  res
}

// The precondition entries of `impl` methods in `pkgs`, by `<package>::<Interface>::<Type>::<method>`.
func collectImplPres(it: in DefPathInterner, pkgs: in List[PackageBuild]): Map[String, List[SiteChecker]] {
  val res: Map[String, List[SiteChecker]] = newMap()
  for pb in pkgs {
    for f in pb.pkg.funcs {
      match simpleName(it, f.sym) {
        // The entry's first parameter is the record, so its name is qualified as a member of it.
        case Some(n) -> match implPreParts(leafName(n)) {
          case Some((iface, target, method)) -> {
            val key = packageOf(it, f.sym) + "::" + iface + "::" + target + "::" + method
            match symEntryOf(pb, f.sym) {
              case Some(entry) -> {
                val known: List[SiteChecker] = match mapGet(res, key) { case Some(k) -> k; case None -> newList() }
                known.add(SiteChecker(fn = f, sym = entry))
                res[key] = known
              }
              case None -> ()
            }
          }
          case None -> ()
        }
        case None -> ()
      }
    }
  }
  res
}

// The `impl` methods of `pkgs` whose direct calls can be checked, by the method's symbol id: a non-generic `impl` of a
// non-generic interface for a type of its own package.
func collectImplMethods(it: in DefPathInterner, pkgs: in List[PackageBuild]): Map[Int, ImplMethod] {
  val res: Map[Int, ImplMethod] = newMap()
  for pb in pkgs {
    for d in pb.pkg.impls {
      if d.typeParams.count > 0 {
        continue
      }
      val local = match d.target {
        case TNamed(t, targs) -> targs.count == 0 and packageOf(it, t) == packageOf(it, d.sym)
        case _ -> false
      }
      if local {
        for m in d.members {
          res[m.id] = ImplMethod(iface = d.iface, target = d.target, ifaceArgs = d.ifaceArgs)
        }
      }
    }
  }
  res
}

// The name of the `impl` member `sym`, whose DefPath key `Pkg::Type::$impl(Iface)::name(params)` has parentheses
// before the parameter list, so `simpleName` does not read it.
func implMemberName(it: in DefPathInterner, sym: in SymbolId): Option[String] {
  val key = match defPathKeyOf(it, sym) { case Some(k) -> k; case None -> return None }
  val marker = match Str.indexOf(key, "::$impl(") { case Some(at) -> at; case None -> return None }
  val rest = Str.substring(key, marker + 8)
  val start = match Str.indexOf(rest, ")::") { case Some(at) -> at + 3; case None -> return None }
  val member = Str.substring(rest, start)
  match Str.indexOf(member, "(") {
    case Some(at) -> Some(value = member.substring(0, at))
    case None -> None
  }
}

// A direct call of an `impl` method from another package: the interface's `requires:` are checked at the caller through
// the interface's entry, with the receiver (and a `Self` argument) converted to the interface (D1699). The call itself
// is unchanged, and the method still checks its own and the inherited clauses.
func rewriteImplCall(
  c: in Ctx,
  it: in DefPathInterner,
  ifaces: in Map[String, List[SiteChecker]],
  restored: in Restored,
  implPres: in Map[String, List[SiteChecker]],
  info: in ImplMethod,
  method: in SymbolId,
  typeArgs: in List[Ty],
  args: in List[TArg],
  e: in TExpr,
): TExpr {
  if packageOf(it, method) == c.pkg[0] or args.count == 0 or not byRefPlacesStable(args) {
    return e
  }
  match args[0] {
    case TArgIn(value) -> if not tyEq(value.ty, info.target) { return e }
    case _ -> return e
  }
  val name = match implMemberName(it, method) { case Some(n) -> n; case None -> return e }
  val upcasts: Map[Int, Bool] = newMap()
  upcasts.add(0, true)
  // A generic interface's entry is instantiated with the `impl`'s interface arguments, then the method's.
  val entryArgs: List[Ty] = newList()
  for t in info.ifaceArgs {
    entryArgs.add(t)
  }
  for t in typeArgs {
    entryArgs.add(t)
  }
  val inherited = ifaceEntryFor(c, it, ifaces, restored, info, name, args, upcasts, entryArgs.count)
  // A method with type parameters has no entry of its `impl`'s own.
  val own = if typeArgs.count > 0 { None } else { implEntryFor(it, implPres, info, method, name, args) }
  val ifaceTy = TNamed(info.iface, info.ifaceArgs)
  match inherited {
    case Some(pre) -> {
      val second = match own { case Some(p) -> Some(value = p.sym); case None -> None }
      val (stmts, reads) = checkedArgs(c, e, args, pre.sym, entryArgs, upcasts, ifaceTy, second)
      addUsed(c, pre)
      match own {
        case Some(p) -> addUsed(c, p)
        case None -> ()
      }
      rewrittenCall(c, e, stmts, Direct(sym = method, typeArgs = typeArgs), reads)
    }
    case None -> match own {
      case Some(p) -> {
        val (stmts, reads) = checkedArgs(c, e, args, p.sym, newList())
        addUsed(c, p)
        rewrittenCall(c, e, stmts, Direct(sym = method, typeArgs = newList()), reads)
      }
      case None -> e
    }
  }
}

// The interface's precondition entry for a direct call of the `impl` method `name`, the positions it takes at the
// interface's type added to `upcasts`.
func ifaceEntryFor(
  c: in Ctx,
  it: in DefPathInterner,
  ifaces: in Map[String, List[SiteChecker]],
  restored: in Restored,
  info: in ImplMethod,
  name: in String,
  args: in List[TArg],
  upcasts: in Map[Int, Bool],
  typeArgCount: in Int,
): Option[TSymEntry] {
  val ifaceName = match simpleName(it, info.iface) { case Some(n) -> n; case None -> return None }
  val ifacePkg = packageOf(it, info.iface)
  val ifaceTy = TNamed(info.iface, newList())
  val key = ifacePkg + "::" + ifaceName + "::" + name
  match mapGet(ifaces, key) {
    case Some(candidates) -> implPreFor(candidates, info.target, ifaceTy, args, upcasts, typeArgCount)
    case None -> {
      // A compiled library's generic entry is not called.
      if typeArgCount > 0 {
        return None
      }
      // A compiled library's entry is found by name and parameter count, with the parameter types taken from the
      // call, so an argument of the implementing type beside the receiver (a `Self` parameter or not) is not told apart.
      val params = match valueArgTys(args) { case Some(p) -> p; case None -> return None }
      val preParams: List[TParamTy] = newList()
      preParams.add(TParamTy(mode = TMIn, ty = ifaceTy))
      var i = 1
      while i < params.count {
        if tyEq(params[i].ty, info.target) {
          return None
        }
        preParams.add(params[i])
        i = i + 1
      }
      preParams.add(TParamTy(mode = TMIn, ty = tyString()))
      if ifacePkg == c.pkg[0] {
        return None
      }
      restoredEntry(it, restored, ifacePkg, ifacePreName(ifaceName, name), 0, preParams, tyUnit(), false)
    }
  }
}

// The entry of the clauses the `impl` method `name` adds itself; it takes the arguments at their own types.
func implEntryFor(
  it: in DefPathInterner,
  implPres: in Map[String, List[SiteChecker]],
  info: in ImplMethod,
  method: in SymbolId,
  name: in String,
  args: in List[TArg],
): Option[TSymEntry] {
  val ifaceName = match simpleName(it, info.iface) { case Some(n) -> n; case None -> return None }
  val targetName = match info.target {
    case TNamed(t, _) -> match simpleName(it, t) { case Some(n) -> n; case None -> return None }
    case _ -> return None
  }
  val key = packageOf(it, method) + "::" + ifaceName + "::" + targetName + "::" + name
  match mapGet(implPres, key) {
    case Some(candidates) -> {
      val none: Map[Int, Bool] = newMap()
      implPreFor(candidates, info.target, info.target, args, none)
    }
    case None -> None
  }
}

// Whether `a` and `b` are the same interface, whatever their type arguments.
func sameIface(a: in Ty, b: in Ty): Bool {
  match a {
    case TNamed(x, _) -> match b { case TNamed(y, _) -> symbolIdEq(x, y); case _ -> false }
    case _ -> false
  }
}

// The entry among `candidates` taking `args`, an argument of the implementing type matching a parameter of the
// interface's type; the positions to convert are added to `upcasts`.
func implPreFor(
  candidates: in List[SiteChecker],
  target: in Ty,
  ifaceTy: in Ty,
  args: in List[TArg],
  upcasts: in Map[Int, Bool],
  typeArgCount: in Int = 0,
): Option[TSymEntry] {
  for cand in candidates {
    if cand.fn.typeParams.count != typeArgCount {
      continue
    }
    var position = 0
    var same = true
    val converted: List[Int] = newList()
    var i = 0
    for a in args {
      match a {
        case TArgOut(_) -> ()
        case TArgIn(value) -> {
          if position >= cand.fn.params.count {
            same = false
          } else {
            val wanted = cand.fn.params[position].local.ty
            if tyEq(value.ty, target) and (tyEq(wanted, ifaceTy) or (typeArgCount > 0 and sameIface(wanted, ifaceTy))) {
              converted.add(i)
            } else if typeArgCount == 0 and not tyEq(value.ty, wanted) {
              // A generic entry's parameter types mention its type parameters, which the call's types do not.
              same = false
            }
          }
          position = position + 1
        }
        case TArgInout(_) -> {
          position = position + 1
        }
      }
      i = i + 1
    }
    // The entry takes the call site after the arguments.
    if same and cand.fn.params.count == position + 1 {
      for at in converted {
        upcasts[at] = true
      }
      return Some(value = cand.sym)
    }
  }
  None
}

// `await` of a rewritten call becomes the check followed by the `await` of the body call.
func awaitOutside(c: in Ctx, e: in TExpr, inner: in TExpr): TExpr {
  if not c.rewritten.containsKey(inner.id.id) {
    return e
  }
  match inner.kind {
    case XBlock(stmts, tail) -> match tail {
      case Some(call) -> e.copy(
        kind = XBlock(
          stmts = stmts,
          tail = Some(
            value = TExpr(
              id = node(c),
              ty = e.ty,
              span = e.span,
              kind = XAwait(inner = call)
            )
          )
        )
      )
      case None -> e
    }
    case _ -> e
  }
}

func filesOf(pb: in PackageBuild): List[String] {
  val res: List[String] = newList()
  match pb.host {
    case Some(h) -> {
      for f in h.file.files {
        res.add(f.path)
      }
    }
    case None -> ()
  }
  res
}

// `pb` whose precondition entries print, after each clause, the file and line it is declared at.
func withClauseSites(it: in DefPathInterner, pb: in PackageBuild): PackageBuild {
  val files = filesOf(pb)
  val fns: List[TFnDecl] = newList()
  for f in pb.pkg.funcs {
    val isPre = match simpleName(it, f.sym) {
      case Some(n) -> leafName(n).startsWith(preName("")) or n.startsWith(ifacePrePrefix) or
        leafName(n).startsWith(implPrePrefix)
      case None -> false
    }
    if isPre and f.precondTexts.count == f.preconds.count {
      val pkg = packageOf(it, f.sym)
      val texts: List[String] = newList()
      var i = 0
      while i < f.preconds.count {
        val at = f.preconds[i].span.startPos
        val file = if at.fileId >= 0 and at.fileId < files.count { Path.basename(files[at.fileId]) } else { "?" }
        texts.add(f.precondTexts[i] + ", declared at " + pkg + "/" + file + ":" + toString(at.line))
        i = i + 1
      }
      fns.add(f.copy(precondTexts = texts))
    } else {
      fns.add(f)
    }
  }
  pb.copy(pkg = pb.pkg.copy(funcs = fns))
}

/// `bundle` with every cross-package direct call of an expanded function rewritten. `visible` holds packages of the
/// build the bundle calls into but does not contain; their functions may be called, not rewritten. Only the clauses
/// of `bundle` get their declaration site, so a caller check of a `visible` callee names the clause but not where it
/// is declared.
pub func rewriteCallsites(
  interner: in DefPathInterner,
  bundle: in List[PackageBuild],
  visible: in List[PackageBuild],
  dep: in DepDefaults = newDepDefaults(),
): List[PackageBuild] {
  val located: List[PackageBuild] = newList()
  for pb in bundle {
    located.add(withClauseSites(interner, pb))
  }
  val all: List[PackageBuild] = newList()
  for pb in located {
    all.add(pb)
  }
  for pb in visible {
    all.add(pb)
  }
  val entries = collectEntries(interner, all)
  val sites = collectSiteCheckers(interner, all)
  val ifaces = collectIfacePres(interner, all)
  val impls = collectImplMethods(interner, all)
  val implPres = collectImplPres(interner, all)
  val callers = collectCallerEntries(interner, all)
  // A function with entries in the bundle is found in `entries`; any other is looked up in its library's interface.
  val restored = Restored(dep = dep, cache = newMap(), names = newMap())
  val res: List[PackageBuild] = newList()
  for pb in located {
    val nextNode: List[Int] = newList()
    nextNode.add(firstNodeId())
    val nextLocal: List[Int] = newList()
    nextLocal.add(firstLocalId())
    val caller: List[String] = newList()
    caller.add("")
    val c = Ctx(
      pkg = caller,
      files = filesOf(pb),
      nextNode = nextNode,
      nextLocal = nextLocal,
      used = newList(),
      rewritten = newMap()
    )
    val symbols: Map[Int, TSymEntry] = newMap()
    for s in pb.pkg.symbols {
      if not symbols.containsKey(s.sym.id) {
        symbols.add(s.sym.id, s)
      }
    }
    val w = newWalker(
      { x: TExpr -> None },
      { x: TExpr -> rewriteCall(c, interner, entries, sites, ifaces, impls, implPres, restored, symbols, x) }
    )
    // The position is added after the precondition rewrite, which calls the unchecked body of a function.
    val positions = newWalker(
      { x: TExpr -> None },
      { x: TExpr -> redirectCaller(c, interner, callers, restored, symbols, x) }
    )
    val rewrite = { f: TFnDecl ->
      c.pkg[0] = packageOf(interner, f.sym)
      match f.body {
        case Some(b) -> f.copy(body = Some(value = walkExpr(positions, walkExpr(w, b))))
        case None -> f
      }
    }
    val fns: List[TFnDecl] = newList()
    for f in pb.pkg.funcs {
      fns.add(rewrite(f))
    }
    // Module values and `wire` bindings call across packages too.
    val vals = mapModuleVals(pb.pkg.vals, rewrite)
    val wires = mapWires(pb.pkg.wires, rewrite)
    val syms: List[TSymEntry] = newList()
    val have: Map[Int, Bool] = newMap()
    for s in pb.pkg.symbols {
      syms.add(s)
      have.add(s.sym.id, true)
    }
    for u in c.used {
      if not have.containsKey(u.sym.id) {
        syms.add(u)
        have.add(u.sym.id, true)
      }
    }
    res.add(pb.copy(pkg = pb.pkg.copy(funcs = fns, symbols = syms, vals = vals, wires = wires)))
  }
  res
}
