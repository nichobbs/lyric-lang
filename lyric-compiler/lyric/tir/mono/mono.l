//! mono.l - Lyric.Tir.Mono: the driver of the TIR monomorphiser (docs/70 §7.2, §7.3, D500).
//!
//! `monoBundle` is the one entry point: it takes the built packages of a bundle (an entry
//! package and everything it imports as source) and the interner they share, and returns a bundle
//! in which nothing is generic.  It is a `Lyric.Tir` to `Lyric.Tir` pass: run
//! `Lyric.Tir.Verify` on its output (`verifyMonoBundle`).
package Lyric.Tir.Mono

import Std.Core
import Std.Collections
import Std.String as Str
import Lyric.Lexer
import Lyric.Symbols
import Lyric.Tir
import Lyric.Tir.Build
import Lyric.Tir.Verify
import Lyric.Tir.Walk

/// Whether `en` is the declaration of a generic type the pass replaces by instances.
func isGenericTypeEntry(en: in TSymEntry): Bool {
  val isType = match en.kind { case TSkType -> true; case _ -> false }
  isType and en.typeParamCount > 0
}

/// A symbol entry of a non-generic declaration as the pass leaves it: its types with generic
/// applications replaced by instances.
func mEntry(c: in MCtx, en: in TSymEntry): TSymEntry {
  val s = noSubst()
  val fs: List[TFieldSig] = newList()
  for f in en.fields {
    fs.add(TFieldSig(name = f.name, ty = mTy(c, s, f.ty), mutable = f.mutable, dflt = f.dflt))
  }
  val sg: Option[TSig] = match en.sig {
    case Some(g) -> Some(
      value = TSig(
        typeParamCount = g.typeParamCount,
        params = mParamTys(c, s, g.params),
        ret = mTy(c, s, g.ret),
        isAsync = g.isAsync,
        isGenerator = g.isGenerator
      )
    )
    case None -> None
  }
  val ty: Option[Ty] = match en.ty { case Some(t) -> Some(value = mTy(c, s, t)); case None -> None }
  TSymEntry(
    sym = en.sym,
    kind = en.kind,
    typeParamCount = en.typeParamCount,
    sig = sg,
    fields = fs,
    ty = ty,
    mutable = en.mutable,
    isRecord = en.isRecord,
    identityEq = en.identityEq,
    isInterface = en.isInterface
  )
}

/// Whether the entry is dropped: the declaration of a generic type or function the pass
/// instantiates, or a case of a generic union.
func isReplaced(c: in MCtx, en: in TSymEntry): Bool {
  if c.functionsOnly {
    return isReplacedFunction(c, en)
  }
  if isGenericTypeEntry(en) {
    return true
  }
  match mapGet(c.decls, en.sym.id) {
    case Some(d) -> if d.typeParams.count > 0 { return true }
    case None -> ()
  }
  match mapGet(c.caseParent, en.sym.id) {
    case Some(parent) -> match mapGet(c.entries, parent.id) {
      case Some(pe) -> isGenericTypeEntry(pe)
      case None -> false
    }
    case None -> false
  }
}

/// Under `MonoFunctionsOnly` only a generic function that is not a member of a generic type is replaced by its instances.
func isReplacedFunction(c: in MCtx, en: in TSymEntry): Bool {
  match mapGet(c.decls, en.sym.id) {
    case Some(d) -> d.typeParams.count > 0 and d.ownerParamCount == 0 and not isMemberFn(c, d)
    case None -> false
  }
}

func newMCtx(interner: in DefPathInterner, pkgs: in List[PackageBuild], functionsOnly: in Bool): MCtx {
  val c = MCtx(
    interner = interner,
    decls = newMap(),
    entries = newMap(),
    cases = newMap(),
    caseParent = newMap(),
    insts = newMap(),
    instList = newList(),
    outSyms = newList(),
    outFns = newList(),
    outNames = newMap(),
    outCases = newMap(),
    work = newList(),
    diags = newList(),
    unresolved = newMap(),
    nextNode = newList(),
    cur = newList(),
    tainted = newMap(),
    functionsOnly = functionsOnly
  )
  c.nextNode.add(firstInstanceNodeId())
  c.nextLocal.add(firstMonoLocalId())
  c.inEqFn.add(false)
  c.cur.add(0)
  c.workDone.add(0)
  for pb in pkgs {
    for im in pb.pkg.impls {
      c.implDecls.add(im)
    }
    for dk in mapKeys(pb.fieldDefaults) {
      match mapGet(pb.fieldDefaults, dk) {
        case Some(dm) -> if not c.fieldDefaults.containsKey(dk) { c.fieldDefaults.add(dk, dm) }
        case None -> ()
      }
    }
    for rk in mapKeys(pb.eqFns) {
      match mapGet(pb.eqFns, rk) {
        case Some(ef) -> if not c.eqFns.containsKey(rk) { c.eqFns.add(rk, ef) }
        case None -> ()
      }
    }
    for f in pb.pkg.funcs {
      c.fnPkg.add(f.sym.id, pb.pkg.name)
      if not c.decls.containsKey(f.sym.id) {
        c.decls.add(f.sym.id, f)
      }
    }
    for en in pb.pkg.symbols {
      if not c.entries.containsKey(en.sym.id) {
        c.entries.add(en.sym.id, en)
      }
    }
    for pk in mapKeys(pb.cases) {
      match mapGet(pb.cases, pk) {
        case Some(cs) -> if not c.cases.containsKey(pk) {
          c.cases.add(pk, cs)
          for cs1 in cs {
            c.caseParent.add(cs1.id, SymbolId(id = pk))
          }
        }
        case None -> ()
      }
    }
  }
  c
}

/// Produce the body of every instance asked for, and of every instance those ask for.
func drainWork(c: in MCtx): Unit {
  var i = c.workDone[0]
  while i < c.work.count {
    val p = c.work[i]
    val s = Subst(owner = substOwnerOf(c, p.origin), args = p.args, fresh = true)
    c.outFns.add(mFnDecl(c, s, p.inst, p.origin))
    i = i + 1
    c.workDone[0] = i
  }
}

/// Emit the carried checkers not yet emitted (those from `cursor[0]` on); true when there were some.
func emitCarriedFns(c: in MCtx, cursor: in List[Int]): Bool {
  var i = cursor[0]
  val start = i
  while i < c.carriedFns.count {
    val f = c.carriedFns[i]
    c.outFns.add(mFnDecl(c, noSubst(), f.sym, f))
    c.instList.add(InstanceInfo(origin = f.sym, args = newList(), inst = f.sym))
    i = i + 1
    cursor[0] = i
  }
  i > start
}

/// An `impl` block of a non-generic target as the pass leaves it: its target and interface arguments mapped, an
/// interface with arguments replaced by its instance (which also makes the instance's method entries), its members
/// as they are (a block with its own type parameters is instantiated by `instantiateImpls`).
func mImpl(c: in MCtx, im: in TImplDecl): TImplDecl {
  val s = noSubst()
  var iface = im.iface
  var args: List[Ty] = mTys(c, s, im.ifaceArgs)
  if args.count > 0 and not anyParam(args) {
    match instType(c, im.iface, args) {
      case Some(ii) -> {
        iface = ii
        args = newList()
        for m in ifaceMethodsOf(c, im.iface) {
          val _ = instIfaceMethod(c, im.iface, mTys(c, s, im.ifaceArgs), m)
        }
      }
      case None -> noteUnresolved(c, "generic interface impl")
    }
  }
  // A member with type parameters of its own is replaced by its instances (one per call, D514, D901), so the block no
  // longer declares it.
  val kept: List[SymbolId] = newList()
  for m in im.members {
    val hasOwnParams = match mapGet(c.decls, m.id) { case Some(d) -> d.typeParams.count > 0; case None -> false }
    if not hasOwnParams {
      kept.add(m)
    }
  }
  TImplDecl(
    sym = im.sym,
    typeParams = im.typeParams,
    target = mTy(c, s, im.target),
    iface = iface,
    ifaceArgs = args,
    members = kept,
    span = im.span
  )
}

/// Binds the parameters of the impl `owner` by matching the pattern `pat` against the closed type `actual`: slot
/// `i` of `binds` is the type `TParam(owner, i)` stands for.  False when they do not match.
func matchImplTy(pat: in Ty, actual: in Ty, owner: in SymbolId, binds: in List[Option[Ty]]): Bool {
  match pat {
    case TParam(o, i) -> {
      if not symbolIdEq(o, owner) or i < 0 or i >= binds.count {
        return tyEq(pat, actual)
      }
      match binds[i] {
        case Some(b) -> tyEq(b, actual)
        case None -> {
          binds[i] = Some(value = actual)
          true
        }
      }
    }
    case TNamed(ps, pargs) -> match actual {
      case TNamed(asym, aargs) -> symbolIdEq(ps, asym) and
        matchImplTys(pargs, aargs, owner, binds)
      case _ -> false
    }
    case TTuple(pxs) -> match actual { case TTuple(axs) -> matchImplTys(pxs, axs, owner, binds); case _ -> false }
    case TNullable(pi) -> match actual { case TNullable(ai) -> matchImplTy(pi, ai, owner, binds); case _ -> false }
    case TSlice(pe) -> match actual { case TSlice(ae) -> matchImplTy(pe, ae, owner, binds); case _ -> false }
    case _ -> tyEq(pat, actual)
  }
}

func matchImplTys(ps: in List[Ty], xs: in List[Ty], owner: in SymbolId, binds: in List[Option[Ty]]): Bool {
  if ps.count != xs.count {
    return false
  }
  var i = 0
  while i < ps.count {
    if not matchImplTy(ps[i], xs[i], owner, binds) {
      return false
    }
    i = i + 1
  }
  true
}

/// Instantiates every generic `impl` block at each instance of its target type: the block's members are instantiated
/// at the arguments the target's instance binds, and an impl of the instance is recorded over the instance of the
/// target and the instance of the interface.  Runs to a fixpoint, since an instantiated member can ask for more
/// instances.
func instantiateImpls(c: in MCtx): Unit {
  var again = true
  while again {
    again = false
    var gi = 0
    while gi < c.implDecls.count {
      val im = c.implDecls[gi]
      if im.typeParams.count > 0 {
        match im.target {
          case TNamed(tsym, targs) -> {
            var k = match mapGet(c.implCursor, im.sym.id) { case Some(n) -> n; case None -> 0 }
            while k < c.instList.count {
              val ii = c.instList[k]
              k = k + 1
              if symbolIdEq(ii.origin, tsym) and ii.args.count == targs.count {
                val binds: List[Option[Ty]] = newList()
                var q = 0
                while q < im.typeParams.count {
                  binds.add(None)
                  q = q + 1
                }
                val args: List[Ty] = newList()
                var ok = matchImplTys(targs, ii.args, im.sym, binds)
                for b in binds {
                  match b {
                    case Some(t) -> args.add(t)
                    case None -> {
                      ok = false
                    }
                  }
                }
                val key = symKey(c, im.sym) + "[" + tyKeys(c, args) + "]"
                if ok and not c.implDone.containsKey(key) {
                  c.implDone.add(key, true)
                  again = true
                  instantiateImpl(c, im, args, key)
                }
              }
            }
            if c.implCursor.containsKey(im.sym.id) {
              c.implCursor.remove(im.sym.id)
            }
            c.implCursor.add(im.sym.id, k)
          }
          case _ -> {
            if not c.implDone.containsKey("#" + toString(im.sym.id)) {
              c.implDone.add("#" + toString(im.sym.id), true)
              noteUnresolved(c, "generic impl of a target that is not a named type")
            }
          }
        }
      }
      gi = gi + 1
    }
    if instantiateIfaceMethods(c) {
      again = true
    }
    if instantiateValueMembers(c) {
      again = true
    }
    drainWork(c)
  }
}

/// A value-generic type is specialised whole at each length it is used at (`Ring[3]`, D169): every member of an instance
/// exists, not only the ones the program calls, so each non-generic member of an instance with a length argument is
/// instantiated at the instance's arguments (the length parameter is a leading parameter of the member, D469).  True when
/// it instantiated one that was not yet.
func instantiateValueMembers(c: in MCtx): Bool {
  if c.functionsOnly {
    return false
  }
  var any = false
  var k = 0
  while k < c.instList.count {
    val ii = c.instList[k]
    k = k + 1
    var hasLen = false
    for a in ii.args {
      match a {
        case TLen(_) -> {
          hasLen = true
        }
        case _ -> ()
      }
    }
    val isType = match mapGet(c.entries, ii.origin.id) {
      case Some(en) -> match en.kind { case TSkType -> true; case _ -> false }
      case None -> false
    }
    if hasLen and isType {
      val prefix = symKey(c, ii.origin) + "::"
      val argKeys = tyKeys(c, ii.args)
      for id in mapKeys(c.decls) {
        match mapGet(c.decls, id) {
          case Some(d) -> {
            val key = symKey(c, d.sym)
            if key.startsWith(prefix) and d.typeParams.count == ii.args.count and d.ownerParamCount == ii.args.count {
              val rest = key.substring(prefix.length, key.length - prefix.length)
              var open = rest.length
              var i = 0
              while i < rest.length and open == rest.length {
                if rest.substring(i, 1) == "(" {
                  open = i
                }
                i = i + 1
              }
              val dk = "vm:" + key + "[" + argKeys + "]"
              if not rest.substring(0, open).contains("::") and not c.implDone.containsKey(dk) {
                c.implDone.add(dk, true)
                match instFn(c, d, ii.args) {
                  case Some(_) -> {
                    any = true
                  }
                  case None -> ()
                }
              }
            }
          }
          case None -> ()
        }
      }
    }
  }
  any
}

/// The name a function key spells: `get` of `App::Holder::get(Self)` and of `App::Box[T]::$impl[Int](Holder[T])::get(Box[T])`.
func methodNameOfKey(key: in String): String {
  if not key.endsWith(")") {
    return lastSegment(key)
  }
  var depth = 0
  var open = -1
  var i = key.length - 1
  while i >= 0 and open < 0 {
    val ch = key.substring(i, 1)
    if ch == ")" {
      depth = depth + 1
    } else if ch == "(" {
      depth = depth - 1
      if depth == 0 {
        open = i
      }
    }
    i = i - 1
  }
  if open < 0 {
    lastSegment(key)
  } else {
    lastSegment(key.substring(0, open))
  }
}

/// Instantiates, for each call through an interface method at closed type arguments and each impl of that interface
/// instance, the impl's member of that name at the impl's arguments and then the call's (D901).  Each `(call, impl)`
/// pair is done once; a pair made late (an impl instantiated by a later pass, a call met in an instance body) is done
/// when the caller runs this again.  True when it made a row.
func instantiateIfaceMethods(c: in MCtx): Bool {
  var progress = false
  var ci = 0
  while ci < c.ifaceCalls.count {
    val call = c.ifaceCalls[ci]
    ci = ci + 1
    val want = methodNameOfKey(symKey(c, call.method))
    var ii = 0
    while ii < c.implInsts.count {
      val im = c.implInsts[ii]
      ii = ii + 1
      if symbolIdEq(im.iface, call.iface) {
        val done = toString(call.iface.id) + "." + toString(call.method.id) + "[" + call.key + "]#" + toString(ii)
        if not c.implMethodDone.containsKey(done) {
          c.implMethodDone.add(done, true)
          for m in im.decl.members {
            match mapGet(c.decls, m.id) {
              case Some(d) -> if methodNameOfKey(symKey(c, m)) == want and d.typeParams.count == im.args.count + call.typeArgs.count {
                val all: List[Ty] = newList()
                for a in im.args {
                  all.add(a)
                }
                for a in call.typeArgs {
                  all.add(a)
                }
                match instFn(c, d, all) {
                  case Some(f) -> {
                    c.outImplMethods.add(
                      ImplMethodInst(
                        iface = call.iface,
                        method = call.method,
                        typeArgs = call.typeArgs,
                        key = call.key,
                        target = im.target,
                        fn = f
                      )
                    )
                    progress = true
                  }
                  case None -> ()
                }
              }
              case None -> ()
            }
          }
        }
      }
    }
  }
  progress
}

func instantiateImpl(c: in MCtx, im: in TImplDecl, args: in List[Ty], key: in String): Unit {
  val sub = Subst(owner = im.sym, args = args, fresh = false)
  val members: List[SymbolId] = newList()
  for m in im.members {
    match mapGet(c.decls, m.id) {
      case Some(d) -> if d.typeParams.count == args.count {
        match instFn(c, d, args) {
          case Some(i) -> members.add(i)
          case None -> ()
        }
      } else if d.typeParams.count < args.count {
        noteUnresolved(c, "impl member with fewer parameters than its impl")
      }
      case None -> noteUnresolved(c, "impl member without a declaration")
    }
  }
  var iface = im.iface
  val iargs = mTys(c, sub, im.ifaceArgs)
  if iargs.count > 0 {
    match instType(c, im.iface, iargs) {
      case Some(ii) -> {
        iface = ii
        for m in ifaceMethodsOf(c, im.iface) {
          val _ = instIfaceMethod(c, im.iface, iargs, m)
        }
      }
      case None -> noteUnresolved(c, "generic interface impl")
    }
  }
  val sym = internDefPathKey(c.interner, key)
  c.outNames.add(sym.id, key)
  c.implInsts.add(ImplInstInfo(decl = im, args = args, iface = iface, target = mTy(c, sub, im.target)))
  c.outImpls.add(
    TImplDecl(
      sym = sym,
      typeParams = newList(),
      target = mTy(c, sub, im.target),
      iface = iface,
      ifaceArgs = if iface.id == im.iface.id { iargs } else { newList() },
      members = members,
      span = im.span
    )
  )
}

/// `bundle` with nothing generic left.  A non-generic function is rewritten in place; a generic one
/// is dropped and replaced by the instances its callers ask for.  The instances of every package are
/// the last package of the result.  A generic use the bundle cannot instantiate (its declaration did
/// not build) stays as written and is counted in `unresolved`.
pub func monoBundle(interner: in DefPathInterner, bundle: in List[PackageBuild]): MonoResult {
  monoBundleWith(interner, bundle, false, newMap())
}

/// Whether a generic function of `bundle` stringifies a value whose type is a parameter or mentions one (D1093): the
/// bundle's instances can hold a `toString` of a structured type the checker wrote no renderer for.
pub func holdsGenericToString(bundle: in List[PackageBuild]): Bool {
  val found: List[Bool] = newList()
  val w = newWalker(
    { e: TExpr ->
      match e.kind {
        case XCall(callee, args) -> match callee {
          case Intrinsic(op) -> match op {
            case IoBuiltin(name) -> if (name == "toString" or name.endsWith(".toString")) and args.count == 1 {
              match args[0] {
                case TArgIn(v) -> if hasParam(v.ty) { found.add(true) }
                case _ -> ()
              }
            }
            case _ -> ()
          }
          case _ -> ()
        }
        case _ -> ()
      }
      None
    },
    { e: TExpr -> e }
  )
  for pb in bundle {
    for f in pb.pkg.funcs {
      if f.typeParams.count > 0 {
        match f.body {
          case Some(b) -> {
            walkExpr(w, b)
          }
          case None -> ()
        }
      }
    }
  }
  found.count > 0
}

/// Whether a generic function of `bundle` compares two values of a type that is a parameter or mentions one: an instance
/// can hold an `==` on a tuple, union, distinct type, array or record the checker wrote no comparison for.
pub func holdsGenericEquality(bundle: in List[PackageBuild]): Bool {
  val found: List[Bool] = newList()
  val w = newWalker(
    { e: TExpr ->
      match e.kind {
        case XCall(callee, args) -> match callee {
          case Intrinsic(op) -> match op {
            case IoEq -> noteParamOperand(found, args)
            case IoNeq -> noteParamOperand(found, args)
            case _ -> ()
          }
          case _ -> ()
        }
        case _ -> ()
      }
      None
    },
    { e: TExpr -> e }
  )
  for pb in bundle {
    for f in pb.pkg.funcs {
      if f.typeParams.count > 0 {
        match f.body {
          case Some(b) -> {
            walkExpr(w, b)
          }
          case None -> ()
        }
      }
    }
  }
  found.count > 0
}

func noteParamOperand(found: in List[Bool], args: in List[TArg]): Unit {
  if args.count == 2 {
    match args[0] {
      case TArgIn(v) -> if hasParam(v.ty) { found.add(true) }
      case _ -> ()
    }
  }
}

/// `monoBundle` given the renderer of each structured type a generic body's `toString` is instantiated at, by `tyKey`
/// (D1093).  `MonoResult.showRequests` lists the types it was asked for.
pub func monoBundleShown(
  interner: in DefPathInterner, bundle: in List[PackageBuild], showFns: in Map[String, SymbolId]
): MonoResult {
  monoBundleWith(interner, bundle, false, showFns)
}

/// `monoBundle` under the JVM's policy (D947, docs/70 §7.3): generic functions are replaced by their instances and the
/// generic records, unions and interfaces, their members and the impls over them stay as declared, with applications such
/// as `Option[Int]` intact, so a generic type is one class and every crossing of its erased slots is the erasure pass's.
pub func monoBundleFunctionsOnly(interner: in DefPathInterner, bundle: in List[PackageBuild]): MonoResult {
  monoBundleWith(interner, bundle, true, newMap())
}

/// `monoBundleFunctionsOnly` given the renderers, as `monoBundleShown`.
pub func monoBundleFunctionsOnlyShown(
  interner: in DefPathInterner,
  bundle: in List[PackageBuild],
  showFns: in Map[String, SymbolId],
): MonoResult {
  monoBundleWith(interner, bundle, true, showFns)
}

/// `monoBundle` (`functionsOnly` as `monoBundleFunctionsOnly`) given `carried`, which answers for a generic function the
/// bundle has no declaration of with the body its package's interface carries (docs/70 §9.4): the consumer of a restored
/// package specialises the dependency's generics without its source.  `carried` is asked at each call of such a callee, and
/// a `None` leaves the call generic and counted as unresolved.
pub func monoBundleCarried(
  interner: in DefPathInterner,
  bundle: in List[PackageBuild],
  functionsOnly: in Bool,
  showFns: in Map[String, SymbolId],
  carried: in (SymbolId, String) -> Option[CarriedBody],
): MonoResult {
  monoBundleCore(interner, bundle, functionsOnly, showFns, Some(value = carried), false, false, false, newList())
}

/// `monoBundleFunctionsOnlyShown` under MSIL's policy (D1320): a call of a member with type parameters of its own at closed
/// arguments has an instance, `Box[Int].mapTo[String]` a static function in the instances package.  `carried` is as in
/// `monoBundleCarried`, or `None`.
pub func monoBundleFunctionsOnlyOwnParams(
  interner: in DefPathInterner,
  bundle: in List[PackageBuild],
  showFns: in Map[String, SymbolId],
  carried: in Option[(SymbolId, String) -> Option[CarriedBody]],
): MonoResult {
  monoBundleCore(interner, bundle, true, showFns, carried, true, false, false, newList())
}

/// `monoBundleFunctionsOnlyOwnParams` (MSIL's policy) or, with `ownParams` false, the JVM's, where a layout-sensitive generic type is a type of
/// its own at an application with a layout-divergent argument (D1525).  A backend that emits those instance types turns this on.
pub func monoBundleFunctionsOnlyLayout(
  interner: in DefPathInterner,
  bundle: in List[PackageBuild],
  showFns: in Map[String, SymbolId],
  carried: in Option[(SymbolId, String) -> Option[CarriedBody]],
  ownParams: in Bool,
  unions: in Bool,
  restoredSensitive: in List[String] = newList(),
  valueClasses: in List[ValueClass] = newList(),
): MonoResult {
  monoBundleCore(interner, bundle, true, showFns, carried, ownParams, true, unions, restoredSensitive, valueClasses)
}

func monoBundleWith(
  interner: in DefPathInterner,
  bundle: in List[PackageBuild],
  functionsOnly: in Bool,
  showFns: in Map[String, SymbolId],
): MonoResult {
  monoBundleCore(interner, bundle, functionsOnly, showFns, None, false, false, false, newList())
}

func monoBundleCore(
  interner: in DefPathInterner,
  bundle: in List[PackageBuild],
  functionsOnly: in Bool,
  showFns: in Map[String, SymbolId],
  carried: in Option[(SymbolId, String) -> Option[CarriedBody]],
  ownParams: in Bool,
  layoutInstances: in Bool,
  layoutUnions: in Bool,
  restoredSensitive: in List[String],
  valueClasses: in List[ValueClass] = newList(),
): MonoResult {
  val c = newMCtx(interner, bundle, functionsOnly)
  for k in restoredSensitive {
    c.restoredSensitive.add(k, true)
  }
  c.ownParamInstances = ownParams
  c.expandArrayZeros = functionsOnly and not ownParams
  c.erasedArgInstances = functionsOnly and not ownParams
  c.layoutInstances = functionsOnly and layoutInstances
  c.layoutUnions = layoutUnions
  match carried {
    case Some(p) -> c.carried.add(p)
    case None -> ()
  }
  for sk in mapKeys(showFns) {
    match mapGet(showFns, sk) {
      case Some(h) -> c.showFns.add(sk, h)
      case None -> ()
    }
  }
  checkLayoutImplCollisions(c)
  val res: List[PackageBuild] = newList()
  for pb in bundle {
    val fns: List[TFnDecl] = newList()
    // The members of the per-length classes of value-generic protected types, written after the package's own (#10574).
    val valueMembers: List[TFnDecl] = newList()
    for f in pb.pkg.funcs {
      if functionsOnly and f.ownerParamCount > 0 and hasOwnerValueParams(f) and valueClassesOfMember(valueClasses, symKey(c, f.sym)).count > 0 {
        // Its copies stand for it: no code is generated for the generic member, whose lengths are unknown.
        valueMembers.add(f)
      } else if f.typeParams.count == 0 {
        fns.add(mFnDecl(c, noSubst(), f.sym, f))
      } else if functionsOnly and (f.ownerParamCount > 0 or isMemberFn(c, f)) {
        // A member of a generic type, or a generic method of a type or an `impl` (one erased method of its class), stays one
        // generic member (its body is erased, not instantiated).
        fns.add(
          mFnDecl(c, noSubst(), f.sym, f).copy(
            typeParams = f.typeParams,
            ownerParamCount = f.ownerParamCount,
            precondTexts = f.precondTexts,
            postcondTexts = f.postcondTexts
          )
        )
      }
    }
    val syms: List[TSymEntry] = newList()
    for en in pb.pkg.symbols {
      if not isReplaced(c, en) {
        syms.add(mEntry(c, en))
      }
    }
    var names = pb.names
    if valueMembers.count > 0 {
      val copied: Map[Int, String] = newMap()
      for k in mapKeys(pb.names) {
        match mapGet(pb.names, k) {
          case Some(n) -> copied.add(k, n)
          case None -> ()
        }
      }
      for f in valueMembers {
        for cls in valueClassesOfMember(valueClasses, symKey(c, f.sym)) {
          match valueMemberCopy(c, cls, f, syms, copied) {
            case Some(copy) -> fns.add(copy)
            case None -> ()
          }
        }
      }
      names = copied
    }
    val cases: Map[Int, List[SymbolId]] = newMap()
    for pk in mapKeys(pb.cases) {
      val origin = match mapGet(c.entries, pk) { case Some(pe) -> isGenericTypeEntry(pe); case None -> false }
      if functionsOnly or not origin {
        match mapGet(pb.cases, pk) {
          case Some(cs) -> cases.add(pk, cs)
          case None -> ()
        }
      }
    }
    val impls: List[TImplDecl] = newList()
    for im in pb.pkg.impls {
      if functionsOnly and im.typeParams.count > 0 {
        impls.add(im)
      } else if im.typeParams.count == 0 {
        val mapped = mImpl(c, im)
        impls.add(mapped)
        c.implInsts.add(ImplInstInfo(decl = im, args = newList(), iface = mapped.iface, target = mapped.target))
      }
    }
    val wires = mapWires(pb.pkg.wires, { f: TFnDecl -> mFnDecl(c, noSubst(), f.sym, f) })
    // A value's declared type is rewritten with its initialiser: `Handle[UInt]` is the instance the pass made (#10291).
    val vals: List[TModuleVal] = newList()
    for v in pb.pkg.vals {
      val m = mFnDecl(c, noSubst(), v.sym, moduleValAsFn(v))
      vals.add(moduleValWithBody(v, m).copy(ty = m.ret))
    }
    // The output has no `types`, `externFuncs` or `configs` (`TPackage.types`): rewriting their types here would ask for the
    // instance of every generic a signature mentions, which no body may use.
    res.add(
      PackageBuild(
        pkg = TPackage(name = pb.pkg.name, symbols = syms, funcs = fns, impls = impls, vals = vals, wires = wires),
        failed = pb.failed,
        total = pb.total,
        built = pb.built,
        names = names,
        cases = cases,
        uncovered = pb.uncovered,
        sites = pb.sites
      )
    )
  }
  drainWork(c)
  // The functions carried bodies ask for (D1238) are non-generic: each is rewritten as it is and recorded as its own instance, so
  // `instancesByPackage` places it in the consumer that needed it.  Draining the work can reach another carried generic, whose
  // checkers join the list, so this runs until neither list grows.
  val carriedCursor: List[Int] = newList()
  carriedCursor.add(0)
  var progress = true
  while progress {
    progress = emitCarriedFns(c, carriedCursor)
    drainWork(c)
    if functionsOnly {
      while instantiateIfaceMethods(c) {
        drainWork(c)
      }
    }
    if c.carriedFns.count > carriedCursor[0] {
      progress = true
    }
  }
  if not functionsOnly or c.layoutInstances {
    instantiateImpls(c)
    drainWork(c)
    while emitCarriedFns(c, carriedCursor) {
      drainWork(c)
    }
  }
  // What a carried body names of a package the bundle does not hold: its non-generic declarations are the output's, as the
  // declaring package's would be (D1237); a generic one is replaced by its instances.
  for en in c.carriedEntries {
    if en.typeParamCount == 0 and not isReplaced(c, en) {
      c.outSyms.add(en)
    }
  }
  verifyInstances(
    c,
    TPackage(name = instancesPackageName(), symbols = c.outSyms, funcs = c.outFns, impls = c.outImpls),
    res
  )
  res.add(
    PackageBuild(
      pkg = TPackage(name = instancesPackageName(), symbols = c.outSyms, funcs = c.outFns, impls = c.outImpls),
      failed = newList(),
      total = c.outFns.count,
      built = c.outFns.count,
      names = c.outNames,
      cases = c.outCases,
      uncovered = newMap(),
      sites = newMap()
    )
  )
  // An instance of a free generic made at the parameters of the generic type its caller belongs to (D1425) names that type.
  val instances: List[InstanceInfo] = newList()
  for info in c.instList {
    match mapGet(c.ownerInstOf, info.inst.id) {
      case Some(o) -> instances.add(
        info.copy(
          ownerOf = Some(value = o),
          ownerArity = match mapGet(c.ownerInstArity, info.inst.id) { case Some(a) -> a; case None -> 0 }
        )
      )
      case None -> instances.add(info)
    }
  }
  val sensitive: List[SymbolId] = newList()
  if c.layoutInstances {
    ensureLayoutTypes(c)
    for id in mapKeys(c.layoutTypes) {
      sensitive.add(SymbolId(id = id))
    }
  }
  MonoResult(
    pkgs = res,
    instances = instances,
    diags = c.diags,
    unresolved = c.unresolved,
    tainted = c.tainted,
    implMethodInsts = c.outImplMethods,
    showRequests = c.showRequests,
    carriedHome = c.carriedHome,
    layoutTypes = sensitive,
    typeSpans = c.typeSpans
  )
}

/// The instances a backend places in one package (D1001): the function declarations and their symbol entries.
pub record PlacedInstances {
  funcs: List[TFnDecl]
  symbols: List[TSymEntry]
}

/// The package of `r.pkgs` that declares the generic `origin` (for one that came from a carried body, the consumer that first
/// called it, D1211): the one whose DefPath names, symbols or functions hold its id.
/// The instances package (the last) is never a home.  `""` when no package declares it.
func homePackageOf(r: in MonoResult, origin: in SymbolId): String {
  match mapGet(r.carriedHome, origin.id) {
    case Some(h) -> return h
    case None -> ()
  }
  var i = 0
  while i < r.pkgs.count {
    val pb = r.pkgs[i]
    if pb.pkg.name != instancesPackageName() {
      if pb.names.containsKey(origin.id) {
        return pb.pkg.name
      }
      for en in pb.pkg.symbols {
        if symbolIdEq(en.sym, origin) {
          return pb.pkg.name
        }
      }
      for f in pb.pkg.funcs {
        if symbolIdEq(f.sym, origin) {
          return pb.pkg.name
        }
      }
    }
    i = i + 1
  }
  ""
}

/// Where each instance of `r` lives for a backend that makes a package a unit of its own (D1001, the JVM, where a package is a
/// class and an instance a static method): the package that declares the instance's generic, so the instance can call that
/// package's private helpers and a call into a dependency links like any other call into it.  The key is the package name; an
/// instance whose generic no package declares, and every function of the instances package that is not in the instance table
/// (an impl-method instance, an equality function the pass adds), is under `instancesPackageName()`.  `MonoResult` is unchanged,
/// so native, which keeps one instances package (D500), does not see this.
pub func instancesByPackage(r: in MonoResult): Map[String, PlacedInstances] {
  val res: Map[String, PlacedInstances] = newMap()
  if r.pkgs.count == 0 {
    return res
  }
  val last = r.pkgs[r.pkgs.count - 1]
  if last.pkg.name != instancesPackageName() {
    return res
  }
  val homeOfInst: Map[Int, String] = newMap()
  for info in r.instances {
    homeOfInst.add(info.inst.id, homePackageOf(r, info.origin))
  }
  for f in last.pkg.funcs {
    val home = match mapGet(homeOfInst, f.sym.id) {
      case Some(h) -> if h == "" { instancesPackageName() } else { h }
      case None -> instancesPackageName()
    }
    placedOf(res, home).funcs.add(f)
  }
  for en in last.pkg.symbols {
    val home = match mapGet(homeOfInst, en.sym.id) {
      case Some(h) -> if h == "" { instancesPackageName() } else { h }
      case None -> instancesPackageName()
    }
    placedOf(res, home).symbols.add(en)
  }
  res
}

func placedOf(m: in Map[String, PlacedInstances], pkg: in String): PlacedInstances {
  match mapGet(m, pkg) {
    case Some(p) -> p
    case None -> {
      val fresh = PlacedInstances(funcs = newList(), symbols = newList())
      m.add(pkg, fresh)
      fresh
    }
  }
}

/// The instance of `generic` at `args` in `r`, if the pass made one: the table the code generator
/// maps between a generic and its instances with.
pub func instanceOf(r: in MonoResult, origin: in SymbolId, args: in List[Ty]): Option[SymbolId] {
  for i in r.instances {
    if symbolIdEq(i.origin, origin) and tyListEq(i.args, args) {
      return Some(value = i.inst)
    }
  }
  None
}

/// Whether `d` is the verifier's `closed-type` rule on an instance of the JVM policy's erased instances at a member's own type
/// parameters (D1360, key `ident[param(Box::echo(Box[T]),0)]`, or `newMap[String,param(Sinks::mapAdd(Sinks[T]),0)]` with it as a later argument): its body is that of one erased member, so its types are open on
/// purpose and the rule does not apply.  `names` is the package's instance keys by symbol.
pub func isOwnParamInstanceDiag(names: in Map[Int, String], d: in VerifyDiag): Bool {
  if d.rule != "closed-type" {
    return false
  }
  match mapGet(names, d.fnSym.id) {
    case Some(k) -> Str.contains(k, "[param(") or Str.contains(k, ",param(")
    case None -> false
  }
}

/// The verifier's verdict on a mono bundle: `failures` are broken rules in a function whose generic
/// callees all resolved, `tolerated` counts the broken rules in functions that call a generic with no
/// declaration in the bundle (`MonoResult.tainted`), whose generic signature the rewritten call cannot match.
pub record MonoVerify {
  failures: List[String]
  tolerated: Int
}

/// Verify every package of `r` (docs/70 §6.4) with the others' declarations visible to it.  Empty
/// `failures` means the pass's output is well formed.
pub func verifyMonoBundle(r: in MonoResult): MonoVerify {
  val res: List[String] = newList()
  var tolerated = 0
  var i = 0
  while i < r.pkgs.count {
    val own: Map[Int, Bool] = newMap()
    for en in r.pkgs[i].pkg.symbols {
      own.add(en.sym.id, true)
    }
    val deps: List[TSymEntry] = newList()
    val seen: Map[Int, Bool] = newMap()
    var j = 0
    while j < r.pkgs.count {
      if j != i {
        for en in r.pkgs[j].pkg.symbols {
          if not own.containsKey(en.sym.id) and not seen.containsKey(en.sym.id) {
            seen.add(en.sym.id, true)
            deps.add(en)
          }
        }
      }
      j = j + 1
    }
    for d in verifyPackage(r.pkgs[i].pkg, deps) {
      if r.tainted.containsKey(d.fnSym.id) {
        tolerated = tolerated + 1
      } else if isOwnParamInstanceDiag(r.pkgs[i].names, d) {
        // An erased instance at a member's own parameters (D1360) is open on purpose.
        ()
      } else {
        res.add(renderVerifyDiag(r.pkgs[i].pkg.name, d))
      }
    }
    i = i + 1
  }
  MonoVerify(failures = res, tolerated = tolerated)
}
