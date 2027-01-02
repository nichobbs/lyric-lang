//! build_carry.l - parameter and field defaults read from the interfaces of the
//! packages a package was built against (docs/70 §6.3, §9.2, D482).  A default
//! is built from its own package's checker tables, so its symbols are that
//! package's; the consumer reads the declaring package's interface with its
//! own `DefPathInterner`, which numbers the default's symbols (and the
//! declarations it names) as the consumer's own.
package Lyric.Tir.Build

import Std.Core
import Std.Collections
import Lyric.Lexer
import Lyric.Symbols
import Lyric.Tir
import Lyric.Iface
import Lyric.Tir.Walk

/// The encoded interfaces of the packages a build was checked against, by package name: those
/// built earlier in the same build (registered as each is built) and those of restored
/// dependencies (registered as the build loads them).  One store is shared by the options of
/// every package of a build.
pub record DepDefaults {
  ifaces: Map[String, slice[Byte]]
  /// The caller-side entry points (docs/70 §10.2) of packages whose declarations are read from source but whose code is
  /// compiled elsewhere, as `name/parameterCount` by package: what an interface's hidden functions are for a library.
  entryNames: Map[String, Map[String, Bool]] = newMap()
}

pub func newDepDefaults(): DepDefaults {
  DepDefaults(ifaces = newMap())
}

/// Record that `pkg`'s compiled code has the entry point `name` taking `count` parameters.
pub func registerEntryName(dep: in DepDefaults, pkg: in String, name: in String, count: in Int) {
  val names: Map[String, Bool] = match mapGet(dep.entryNames, pkg) { case Some(n) -> n; case None -> newMap() }
  names[name + "/" + toString(count)] = true
  dep.entryNames[pkg] = names
}

/// Make the interface `bytes` of package `pkg` readable to the packages checked after it; a
/// package registered again replaces its earlier interface.
pub func registerInterface(dep: in DepDefaults, pkg: in String, bytes: in slice[Byte]) {
  if dep.ifaces.containsKey(pkg) {
    dep.ifaces.remove(pkg)
  }
  dep.ifaces.add(pkg, bytes)
}

/// A carried parameter's local is assignable exactly when its mode is `out` or `inout`, as for a parameter of the checked package (#10004).
func carriedParamMutable(m: in TMode): Bool {
  match m {
    case TMIn -> false
    case _ -> true
  }
}

/// The package a DefPath key (`Pkg::segments`) belongs to.
func keyPackage(key: in String): String {
  match key.indexOf("::") {
    case Some(i) -> key.substring(0, i)
    case None -> ""
  }
}

/// The key the interface declares a dot-named function under (D1492).  `Pkg::Vec.total(Vec[N])`, the function the checker names
/// (`func Vec.total[N: Nat](self: in Vec[N])`, the form a value-generic record's method takes, D173), is declared as the method
/// `Pkg::Vec::total(Vec[N])` of `Vec`; the key the checker gives and the key the interface holds differ.  None for a key that is not a
/// dot-named function's: a member (`Pkg::Owner::name(..)`, `::` before the parameter list) or a plain function.
pub func dottedToMemberKey(key: in String): Option[String] {
  val sep = match key.indexOf("::") { case Some(i) -> i; case None -> return None }
  val head = key.substring(sep + 2, key.length - sep - 2)
  val open = paramListStart(head)
  val name = head.substring(0, open)
  if isSome(name.indexOf("::")) {
    return None
  }
  val dot = match name.indexOf(".") { case Some(i) -> i; case None -> return None }
  if dot == 0 or dot == name.length - 1 {
    return None
  }
  Some(
    value = key.substring(0, sep + 2) + name.substring(0, dot) + "::" + name.substring(dot + 1, name.length - dot - 1) +
      dottedSegmentMark() +
      head.substring(open, head.length - open)
  )
}

/// The interface of `pkg` read with `it`, cached in `cache` (per consumer: the numbering is
/// the consumer's).
func readDepIface(
  dep: in DepDefaults, cache: in Map[String, Iface], pkg: in String, it: in DefPathInterner
): Option[Iface] {
  match mapGet(cache, pkg) {
    case Some(i) -> return Some(value = i)
    case None -> ()
  }
  val bytes = match mapGet(dep.ifaces, pkg) { case Some(b) -> b; case None -> return None }
  match decodeIface(bytes, it) {
    case Ok(i) -> {
      cache.add(pkg, i)
      Some(value = i)
    }
    case Err(_) -> None
  }
}

/// The hidden functions of `pkg`'s interface, as `name/parameterCount`: where a compiled library's caller-side entry
/// points (docs/70 §10.2) are found.  Empty when the build has no interface of `pkg`.
pub func depHiddenFunctionNames(
  dep: in DepDefaults,
  cache: in Map[String, Iface],
  pkg: in String,
  it: in DefPathInterner,
): Map[String, Bool] {
  val res: Map[String, Bool] = newMap()
  match mapGet(dep.entryNames, pkg) {
    case Some(known) -> return known
    case None -> ()
  }
  match readDepIface(dep, cache, pkg, it) {
    case Some(i) -> {
      for d in i.decls {
        // A dot-named function (`T.m`) is declared as a method of `T`, its key marked `!fn`.
        val code = ifKindCode(d.kind)
        if ifVisCode(d.vis) == ifVisCode(IfHidden) and (code == ifKindCode(IfKFunc) or code == ifKindCode(IfKMethod)) {
          match d.detail {
            case IfDFunc(_, params, _, _, _, _, _) -> {
              // A top-level function's key is `pkg::name(_,..)`; anything else is a member.
              val path = defPathKey(d.path)
              val head = pkg + "::"
              val tail = paramsSuffix(params.count)
              if path.startsWith(head) and path.endsWith(tail) {
                val name = path.substring(head.length, path.length - head.length - tail.length)
                res[name + "/" + toString(params.count)] = true
              }
            }
            case _ -> ()
          }
        }
      }
    }
    case None -> ()
  }
  res
}

func paramsSuffix(n: in Int): String {
  var res = "("
  var i = 0
  while i < n {
    res = res + (if i == 0 { "_" } else { ",_" })
    i = i + 1
  }
  res + ")"
}

/// The default of the parameter or field `name` of the function or record declared at `key`,
/// numbered with `it`, with the declarations it names: None when no interface of the build
/// carries it.
pub func readCarriedDefault(
  dep: in DepDefaults,
  cache: in Map[String, Iface],
  key: in String,
  name: in String,
  it: in DefPathInterner,
): Option[IfDefault] {
  val i = match readDepIface(dep, cache, keyPackage(key), it) { case Some(x) -> x; case None -> return None }
  // A dot-named function is declared under another key than the one a call names it by (`dottedToMemberKey`).
  val declared = match dottedToMemberKey(key) {
    case Some(mk) -> paramDefaultWithEntries(i, mk, name)
    case None -> None
  }
  match declared {
    case Some(d) -> Some(value = d)
    case None -> match paramDefaultWithEntries(i, key, name) {
      case Some(d) -> Some(value = d)
      case None -> fieldDefaultOf(i, key, name)
    }
  }
}

/// The type the `val` or `const` declared at the DefPath `key` was recorded at in the interface of its
/// package, numbered with `it`: the type an unannotated `pub val` has, which the checker does not give a
/// reader in another package of the build (#7777).  None when no interface of the build carries it.
pub func readCarriedValueTy(
  dep: in DepDefaults, cache: in Map[String, Iface], key: in String, it: in DefPathInterner
): Option[Ty] {
  val i = match readDepIface(dep, cache, keyPackage(key), it) { case Some(x) -> x; case None -> return None }
  for d in i.decls {
    if defPathKey(d.path) == key {
      match d.detail {
        case IfDValue(ty, _, _) -> return Some(value = ty)
        case _ -> ()
      }
    }
  }
  None
}

/// What the interface of a dependency says an interface method requires and ensures, for an `impl` in this
/// build (D1170).  `FcUnknown`: no readable interface, no recorded contract for the method, or one that
/// leaves a clause out, so the clauses an `impl` must assert are not all known and it stays on the AST path.
/// `FcNone`: a complete contract with no clause.  `FcKnown`: a complete contract, numbered with the reader's
/// interner.
pub union ForeignClauses {
  case FcUnknown
  case FcNone
  case FcKnown(contracts: IfContracts, names: List[String])
}

/// The contract of the method `name` taking `arity` parameters of the interface declared at the DefPath key
/// `ifaceKey`, read from the interface of its package.
pub func readCarriedMethodContracts(
  dep: in DepDefaults,
  cache: in Map[String, Iface],
  ifaceKey: in String,
  name: in String,
  arity: in Int,
  it: in DefPathInterner,
): ForeignClauses {
  val i = match readDepIface(dep, cache, keyPackage(ifaceKey), it) { case Some(x) -> x; case None -> return FcUnknown }
  val prefix = ifaceKey + "::" + name + "("
  for d in i.decls {
    val key = defPathKey(d.path)
    if key.length >= prefix.length and key.substring(0, prefix.length) == prefix {
      match d.detail {
        case IfDFunc(tps, ps, _, _, _, _, _) -> if ps.count == arity {
          // A generic method's clauses are written over its own type parameters, which the `impl` member does
          // not share a symbol with: left to the AST path.
          if tps.count > 0 {
            return FcUnknown
          }
          match d.contracts {
            case Some(c) -> {
              if not (c.complete and c.postComplete) {
                return FcUnknown
              }
              if c.pre.count == 0 and c.post.count == 0 {
                return FcNone
              }
              // A method written without a `self` parameter has the receiver as an implicit first parameter: its contract's
              // slots hold it ahead of the declared parameters, which the interface lists without it (#9043, #8983).
              val implicitRecv = c.paramLocals.count - ps.count
              if implicitRecv < 0 or implicitRecv > 1 {
                return FcUnknown
              }
              val names: List[String] = newList()
              if implicitRecv == 1 {
                names.add("self")
              }
              for p in ps {
                names.add(p.name)
              }
              return FcKnown(contracts = c, names = names)
            }
            case None -> return FcUnknown
          }
        }
        case _ -> ()
      }
    }
  }
  FcUnknown
}

/// A generic function of a dependency with the body its interface carries (docs/70 §9.4): the function
/// as a `TFnDecl` over the consumer's symbols, and the declarations its body names.  Its contracts are
/// not in it: they come from the interface's contract (`IfContracts`) and are applied at instantiation.
pub record CarriedBody {
  fn: TFnDecl
  entries: List[TSymEntry]
  /// The functions the consumer adds so the declaration can be specialised (D1238): the construction checkers of the invariant
  /// types its public boundary checks call, and their declaration entries.
  extraFns: List[TFnDecl] = newList()
  extraEntries: List[TSymEntry] = newList()
  /// The generic functions among `extraFns` whose type parameters are another declaration's (D1239): a generic type's checker is
  /// written over the type's own parameters, `TParam(type, i)`, as the interface recorded its clauses, and `Tir.Mono` substitutes
  /// the instance's arguments for the parameters of `owner` rather than of the function.
  extraOwners: List[ParamOwner] = newList()
}

/// `owner` is the declaration whose type parameters (`TParam(owner, i)`) the generic function `fn` is written over.
pub record ParamOwner {
  fn: SymbolId
  owner: SymbolId
}

/// What a member's owner declares: its type parameters and, for an `impl`, the type it targets (the
/// receiver of a member that does not write `self`).
record OwnerInfo {
  tps: List[TTypeParam]
  target: Option[Ty]
}

/// The owner declared at `path`: a type, or an `impl` (D1227).  None when the interface declares neither.
func ownerInfoOf(i: in Iface, path: in DefPath): Option[OwnerInfo] {
  val key = defPathKey(path)
  for d in i.decls {
    if defPathKey(d.path) == key {
      match d.detail {
        case IfDRecord(tps, _) -> return Some(value = OwnerInfo(tps = tps, target = None))
        case IfDType(tps) -> return Some(value = OwnerInfo(tps = tps, target = None))
        case IfDImpl(tps, _, target) -> return Some(value = OwnerInfo(tps = tps, target = Some(value = target)))
        case _ -> ()
      }
    }
  }
  None
}

/// Whether `d`, declared at `dkey`, is the dot-named function a callee key mapped by `dottedToMemberKey` (`memberKey`) names.
/// An interface written before format 15 declares it without the mark (`Lyric.Resolve.dottedDefPath`); what a type declares in
/// its own body is never a dot-named function.
func declaredDotted(memberKey: in Option[String], d: in IfDecl, dkey: in String): Bool {
  match memberKey {
    case Some(mk) -> dkey == mk or (not d.attrs.inBody and dkey == unmarkedKey(mk))
    case None -> false
  }
}

// `memberKey` without the mark of a dot-named function's segment.
func unmarkedKey(memberKey: in String): String {
  var open = 0
  while open < memberKey.length and memberKey.substring(open, 1) != "(" {
    open = open + 1
  }
  val mark = dottedSegmentMark()
  if open >= mark.length and memberKey.substring(open - mark.length, mark.length) == mark {
    memberKey.substring(0, open - mark.length) + memberKey.substring(open, memberKey.length - open)
  } else {
    memberKey
  }
}

func isMethodDecl(d: in IfDecl): Bool {
  match d.kind {
    case IfKMethod -> true
    case _ -> false
  }
}

// Where the parameter list of a DefPath segment starts, its length when it has none.
func paramsStart(segment: in String): Int {
  var open = 0
  while open < segment.length and segment.substring(open, 1) != "(" {
    open = open + 1
  }
  open
}

/// The path the checker gives a dot-named function: the method path `[Owner, name(..)]` as the one segment `Owner.name(..)`.
func dottedFuncPath(p: in DefPath): DefPath {
  val segs: List[String] = newList()
  segs.add(
    p.segments[0] + "." + segmentName(p.segments[1]) +
      p.segments[1].substring(paramsStart(p.segments[1]), p.segments[1].length - paramsStart(p.segments[1]))
  )
  DefPath(pkg = p.pkg, segments = segs)
}

/// The DefPath of the declaration that nests `p`.
func parentPath(p: in DefPath): DefPath {
  val segs: List[String] = newList()
  var k = 0
  while k + 1 < p.segments.count {
    segs.add(p.segments[k])
    k = k + 1
  }
  DefPath(pkg = p.pkg, segments = segs)
}

/// The carried body of the function declared at the DefPath `key`, numbered with `it`, the consumer's
/// interner.  None when no interface of the build carries one: the function has no body there, or the body
/// does not fit the declaration.
///
/// A member of a generic type is read as the builder makes it (D1226): the owner's type parameters first,
/// then the member's own, all owned by the member's symbol with continuing indices (`ownerParamCount` marks
/// the split), and a receiver the member does not declare is its first parameter, `self: in Owner[..]` (an
/// `impl` member's is the impl's target type, D1227).
/// The interface's signature names the owner's parameters as the owner's own (`TParam(owner, i)`) and the
/// member's from 0, so they are renumbered to the body's.
pub func readCarriedBody(
  dep: in DepDefaults, cache: in Map[String, Iface], key: in String, it: in DefPathInterner
): Option[CarriedBody] {
  val i = match readDepIface(dep, cache, keyPackage(key), it) { case Some(x) -> x; case None -> return None }
  val memberKey = dottedToMemberKey(key)
  for d in i.decls {
    val dkey = defPathKey(d.path)
    // A dot-named function (`Vec.total`) is declared as a method of its first segment's type, and is a function of its own, not a member:
    // its parameters are all its own (D1492).
    val isDotted = dkey != key and declaredDotted(memberKey, d, dkey) and d.path.segments.count == 2
    if dkey == key or isDotted {
      match d.detail {
        case IfDFunc(tps, ps, ret, isAsync, _, _, isGenerator) -> match d.body {
          case Some(b) -> {
            val isMember = not isDotted and isMethodDecl(d)
            val ownerPath = parentPath(d.path)
            val owner: Option[OwnerInfo] = if isMember { ownerInfoOf(i, ownerPath) } else { None }
            val ownerTps: List[TTypeParam] = match owner { case Some(o) -> o.tps; case None -> newList() }
            // A member whose owner the interface does not declare cannot be numbered or given a receiver.
            if isMember and not isSome(owner) {
              return None
            }
            val implicitRecv = isMember and b.paramLocals.count == ps.count + 1
            if b.paramLocals.count != ps.count and not implicitRecv {
              return None
            }
            // The declared signature names its own parameters as the declaration's (`TParam(method path, i)`); the body, the clauses and
            // every call name the function's own symbol, so a dot-named function's signature is renumbered onto it.
            val declSym = internDefPath(it, d.path)
            val sym = if isDotted { internDefPath(it, dottedFuncPath(d.path)) } else { declSym }
            val ownerSym = internDefPath(it, ownerPath)
            val n = ownerTps.count
            val ownerArgs: List[Ty] = newList()
            val ownArgs: List[Ty] = newList()
            var q = 0
            while q < n {
              ownerArgs.add(TParam(owner = sym, index = q))
              q = q + 1
            }
            q = 0
            while q < tps.count {
              ownArgs.add(TParam(owner = sym, index = n + q))
              q = q + 1
            }
            val renumber = { t: Ty ->
              if isDotted {
                substOwnerArgs(t, declSym, ownArgs)
              } else if n == 0 {
                t
              } else {
                substOwnerArgs(substOwnerArgs(t, sym, ownArgs), ownerSym, ownerArgs)
              }
            }
            val params: List[TParamDecl] = newList()
            var first = 0
            if implicitRecv {
              params.add(
                TParamDecl(
                  local = LocalDecl(
                    id = LocalId(id = b.paramLocals[0]),
                    name = "self",
                    ty = match owner {
                      case Some(o) -> match o.target {
                        case Some(t) -> renumber(t)
                        case None -> TNamed(sym = ownerSym, args = ownerArgs)
                      }
                      case None -> TNamed(sym = ownerSym, args = ownerArgs)
                    },
                    mutable = false
                  ),
                  mode = TMIn,
                  dflt = None
                )
              )
              first = 1
            }
            var k = 0
            while k < ps.count {
              params.add(
                TParamDecl(
                  local = LocalDecl(
                    id = LocalId(id = b.paramLocals[first + k]),
                    name = ps[k].name,
                    ty = renumber(ps[k].ty),
                    mutable = carriedParamMutable(ps[k].mode)
                  ),
                  mode = ps[k].mode,
                  dflt = None
                )
              )
              k = k + 1
            }
            val allTps: List[TTypeParam] = newList()
            for t in ownerTps {
              allTps.add(t)
            }
            for t in tps {
              allTps.add(t)
            }
            // The clauses the declaring package recorded (D1237): placed over this declaration's parameters, so an
            // instance made from the body asserts them as one made in the declaring package would.  A function with
            // clauses the interface could not record whole is not carried: a consumer would otherwise assert fewer
            // clauses than the declaration states.
            val pre: List[TExpr] = newList()
            val post: List[TExpr] = newList()
            val preTexts: List[String] = newList()
            val postTexts: List[String] = newList()
            val entries: List[TSymEntry] = newList()
            for en in b.entries {
              entries.add(en)
            }
            match d.contracts {
              case Some(c) -> {
                if not (c.complete and c.postComplete) or c.paramLocals.count != params.count {
                  return None
                }
                val nextLocal: List[Int] = newList()
                nextLocal.add(carriedClauseLocalBase())
                val nextNode: List[Int] = newList()
                nextNode.add(carriedClauseNodeBase())
                for cl in c.pre {
                  pre.add(placeClause(nextLocal, nextNode, params, cl.expr))
                  preTexts.add(cl.text)
                }
                for cl in c.post {
                  post.add(placeClause(nextLocal, nextNode, params, cl.expr))
                  postTexts.add(cl.text)
                }
                val have: Map[Int, Bool] = newMap()
                for en in entries {
                  have.add(en.sym.id, true)
                }
                for en in c.entries {
                  if not have.containsKey(en.sym.id) {
                    have.add(en.sym.id, true)
                    entries.add(en)
                  }
                }
              }
              case None -> ()
            }
            val isPub = ifVisCode(d.vis) == ifVisCode(IfPublic)
            val fn = TFnDecl(
              sym = sym,
              typeParams = allTps,
              params = params,
              ret = renumber(ret),
              isAsync = isAsync,
              preconds = pre,
              postconds = post,
              body = Some(value = b.body),
              span = noSourceSpan(),
              ownerParamCount = n,
              isGenerator = isGenerator,
              precondTexts = preTexts,
              postcondTexts = postTexts,
              isPublic = isPub,
              requiresPublic = isPub
            )
            return Some(value = CarriedBody(fn = fn, entries = entries))
          }
          case None -> return None
        }
        case _ -> ()
      }
    }
  }
  None
}

/// An empty cache of the interfaces a consumer has read, by package.
pub func newIfaceCache(): Map[String, Iface] {
  newMap()
}

/// What a consumer is given for a generic callee of a restored package (docs/70 §9.4).  `CarriedUncarriable`: the
/// declaring package exports the generic, but its interface cannot describe it, so the consumer must not specialise
/// it (`reason` says what is missing; the build reports `I0008` if the call then has nothing to bind to, D1548).
/// `CarriedAbsent`: no interface of the build declares a generic body at this key.
pub union CarriedAnswer {
  case CarriedFound(body: CarriedBody)
  case CarriedUncarriable(reason: String)
  case CarriedAbsent
}

/// Why the generic function declared at `key` has no body a consumer can read, when its interface declares it: None when
/// the key names no declaration with type parameters.
func uncarriableReason(
  dep: in DepDefaults, cache: in Map[String, Iface], key: in String, it: in DefPathInterner
): Option[String] {
  val i = match readDepIface(dep, cache, keyPackage(key), it) { case Some(x) -> x; case None -> return None }
  val memberKey = dottedToMemberKey(key)
  for d in i.decls {
    if defPathKey(d.path) == key or declaredDotted(memberKey, d, defPathKey(d.path)) {
      match d.detail {
        case IfDFunc(tps, ps, _, _, _, _, _) -> {
          if tps.count == 0 {
            return None
          }
          match d.contracts {
            case Some(c) -> {
              if not (c.complete and c.postComplete) {
                return Some(
                  value = "its `requires:` or `ensures:` clauses use a statement a package interface cannot carry " +
                    "(a loop, `return`, `var` or another statement)"
                )
              }
              if d.body.isNone() {
                return Some(value = "its package interface carries no body for it")
              }
              if c.paramLocals.count != ps.count and c.paramLocals.count != ps.count + 1 {
                return Some(value = "its recorded contract does not fit its parameters")
              }
            }
            case None -> if d.body.isNone() { return Some(value = "its package interface carries no body for it") }
          }
          return Some(value = "the parameters or owner of its recorded body do not match its declaration")
        }
        case _ -> return None
      }
    }
  }
  None
}

/// `readCarriedBody` for a consumer: the declaring packages emit their hidden exports, so any carried body is complete.
pub func readCarriedBodyForConsumer(
  dep: in DepDefaults,
  cache: in Map[String, Iface],
  key: in String,
  it: in DefPathInterner,
): CarriedAnswer {
  match readCarriedBody(dep, cache, key, it) {
    case Some(cb) -> CarriedFound(body = cb)
    case None -> match uncarriableReason(dep, cache, key, it) {
      case Some(why) -> CarriedUncarriable(reason = why)
      case None -> CarriedAbsent
    }
  }
}

/// Where the locals and nodes of a carried function's clauses are numbered from: above any local a body carries and below the
/// ranges the contract pass (`Lyric.Tir.Contracts`) draws from, so they never meet one.  The monomorphiser numbers every node
/// of an instance afresh.
func carriedClauseLocalBase(): Int {
  1400000000
}

func carriedClauseNodeBase(): Int {
  600000000
}

/// What the interfaces of a build say about a type's `invariant:` clauses (D1217, D1238): `TiNone`: no interface declares the
/// type (a built-in, or a package the build holds no interface of); `TiUnknown`: the declaration is there and its package did
/// not record the clauses (an older format, or a generic type), so the type might declare some; `TiKnown`: the clauses.
pub union TypeInvariants {
  case TiNone
  case TiUnknown
  case TiKnown(inv: IfInvariants)
}

pub func readTypeInvariants(
  dep: in DepDefaults,
  cache: in Map[String, Iface],
  typeKey: in String,
  it: in DefPathInterner,
): TypeInvariants {
  val i = match readDepIface(dep, cache, keyPackage(typeKey), it) { case Some(x) -> x; case None -> return TiNone }
  for d in i.decls {
    if defPathKey(d.path) == typeKey {
      // A protected type checks its own invariants at each entry return (D509), so a boundary adds no check of them
      // (D507); its clauses read private fields a consumer's checker could not.
      if ifKindCode(d.kind) == ifKindCode(IfKProtected) {
        return TiNone
      }
      return match d.invariants { case Some(inv) -> TiKnown(inv = inv); case None -> TiUnknown }
    }
  }
  TiNone
}

/// The construction checker of an invariant-carrying type, written in the consumer from the clauses the type's package recorded
/// (D1238): `__lyric_checked_T(self: T): T` whose body is `self` and whose `invariants` are the recorded clauses over `self`, so
/// the contract pass gives it the asserts (`InvariantViolated: Owner invariant <clause>`) a checker made in the declaring
/// package has.  `typePkg` is the package that declares the type.
pub record CarriedChecker {
  typeSym: SymbolId
  typePkg: String
  fn: TFnDecl
  decl: TSymEntry
  /// A generic type's checker is generic over the type's parameters (D1239), which it keeps as the type's own.
  isGeneric: Bool = false
}

/// A union case's payload types, written over the union's own parameters (`TParam(union, i)`): what the public-boundary
/// invariant walk (D1652) needs of a union.
pub record UnionCaseShape {
  sym: SymbolId
  payload: List[Ty]
}

/// The cases of every union the packages hold, by the union's `SymbolId`.  A union with a case no entry describes
/// (a payload the builder could not convert) is left out.
pub func unionShapes(pkgs: in List[PackageBuild]): Map[Int, List[UnionCaseShape]] {
  val res: Map[Int, List[UnionCaseShape]] = newMap()
  for pb in pkgs {
    val sigs: Map[Int, TSig] = newMap()
    for en in pb.pkg.symbols {
      match en.sig {
        case Some(s) -> if not sigs.containsKey(en.sym.id) { sigs.add(en.sym.id, s) }
        case None -> ()
      }
    }
    for u in mapKeys(pb.cases) {
      if not res.containsKey(u) {
        val cases = match mapGet(pb.cases, u) { case Some(c) -> c; case None -> newList() }
        val shapes: List[UnionCaseShape] = newList()
        for cs in cases {
          match mapGet(sigs, cs.id) {
            case Some(sig) -> {
              val payload: List[Ty] = newList()
              for p in sig.params {
                payload.add(p.ty)
              }
              shapes.add(UnionCaseShape(sym = cs, payload = payload))
            }
            case None -> ()
          }
        }
        if shapes.count == cases.count {
          res.add(u, shapes)
        }
      }
    }
  }
  res
}

/// What a carried declaration's public boundary needs: the checkers of the invariant types it names, or why it cannot be given
/// them (`ChecksHeldBack`, with the type's key), in which case the declaration stays on the AST path.
pub union CarriedChecks {
  case ChecksHeldBack(reason: String)
  case ChecksPlanned(checkers: List[CarriedChecker])
}

/// The checkers `fn`'s boundary calls, as `Lyric.Tir.Contracts` places them (D507, D1652): one for each distinct named type
/// among its parameters and result, and among the tuple elements and union payloads inside them, that declares clauses.  A
/// type whose clauses are unknown or not recorded whole holds the declaration back; a type no interface declares has none.
pub func planCarriedChecks(
  dep: in DepDefaults,
  cache: in Map[String, Iface],
  fn: in TFnDecl,
  it: in DefPathInterner,
  unions: in Map[Int, List[UnionCaseShape]],
): CarriedChecks {
  val tys: List[Ty] = newList()
  for p in fn.params {
    tys.add(p.local.ty)
  }
  tys.add(fn.ret)
  val seen: Map[Int, Bool] = newMap()
  val walked: Map[String, Bool] = newMap()
  val res: List[CarriedChecker] = newList()
  var next = 0
  while next < tys.count {
    val t = tys[next]
    next = next + 1
    match t {
      case TTuple(elems) -> {
        for e in elems {
          tys.add(e)
        }
      }
      case TNamed(s, args) -> {
        if unions.containsKey(s.id) {
          val key = renderTy(t)
          // A recursive union's payloads repeat its own type, and polymorphic recursion grows it without bound.
          if not walked.containsKey(key) and walked.count < 64 {
            walked.add(key, true)
            val cases = match mapGet(unions, s.id) { case Some(x) -> x; case None -> newList() }
            for uc in cases {
              for p in uc.payload {
                tys.add(substOwnerArgs(p, s, args))
              }
            }
          }
        } else if not isBuiltinSymbol(s) and not seen.containsKey(s.id) {
          seen.add(s.id, true)
          match defPathKeyOf(it, s) {
            case Some(key) -> match readTypeInvariants(dep, cache, key, it) {
              case TiNone -> ()
              case TiUnknown -> return ChecksHeldBack(reason = key + " does not record its invariants")
              case TiKnown(inv) -> {
                if not inv.complete {
                  return ChecksHeldBack(reason = key + " does not record all its invariants")
                }
                if inv.clauses.count > 0 {
                  match typeParamsOf(dep, cache, key, args.count, it) {
                    case Some(tps) -> res.add(synthChecker(key, s, t, inv, tps, it))
                    case None -> return ChecksHeldBack(reason = key + " records no type parameters of the arity its use names")
                  }
                }
              }
            }
            case None -> ()
          }
        }
      }
      case _ -> ()
    }
  }
  ChecksPlanned(checkers = res)
}

/// The type parameters the declaring package's interface records for the type at `typeKey`, when they are `arity` many: a type the
/// interface does not declare as a record or a distinct type, or declares with another arity, is not one a checker can be written
/// over (the declaration stays on the AST path).
func typeParamsOf(
  dep: in DepDefaults,
  cache: in Map[String, Iface],
  typeKey: in String,
  arity: in Int,
  it: in DefPathInterner,
): Option[List[TTypeParam]] {
  match readDepIface(dep, cache, keyPackage(typeKey), it) {
    case Some(i) -> {
      for d in i.decls {
        if defPathKey(d.path) == typeKey {
          match ownerInfoOf(i, d.path) {
            case Some(o) -> {
              if o.tps.count == arity {
                return Some(value = o.tps)
              }
            }
            case None -> ()
          }
        }
      }
    }
    case None -> ()
  }
  None
}

func synthChecker(
  typeKey: in String,
  typeSym: in SymbolId,
  used: in Ty,
  inv: in IfInvariants,
  tps: in List[TTypeParam],
  it: in DefPathInterner,
): CarriedChecker {
  val isGen = tps.count > 0
  val targs: List[Ty] = newList()
  var q = 0
  while q < tps.count {
    targs.add(TParam(owner = typeSym, index = q))
    q = q + 1
  }
  val ty: Ty = if isGen { TNamed(sym = typeSym, args = targs) } else { used }
  val pkg = keyPackage(typeKey)
  val simple = lastPathSegment(typeKey)
  val sym = internDefPathKey(it, pkg + "::__lyric_checked_" + simple + "(" + simple + ")")
  val subject = LocalDecl(id = LocalId(id = carriedClauseLocalBase() - 1), name = "self", ty = ty, mutable = false)
  val params: List[TParamDecl] = newList()
  params.add(TParamDecl(local = subject, mode = TMIn, dflt = None))
  val nextLocal: List[Int] = newList()
  nextLocal.add(carriedClauseLocalBase())
  val nextNode: List[Int] = newList()
  nextNode.add(carriedClauseNodeBase())
  val invs: List[TExpr] = newList()
  val texts: List[String] = newList()
  for cl in inv.clauses {
    invs.add(placeClause(nextLocal, nextNode, params, cl.expr))
    texts.add(cl.text)
  }
  val body = TExpr(id = NodeId(id = nextNode[0]), ty = ty, span = noSourceSpan(), kind = XLocal(local = subject.id))
  val fn = TFnDecl(
    sym = sym,
    typeParams = tps,
    params = params,
    ret = ty,
    isAsync = false,
    preconds = newList(),
    postconds = newList(),
    body = Some(value = body),
    span = noSourceSpan(),
    invariants = invs,
    invariantTexts = texts
  )
  val ps: List[TParamTy] = newList()
  ps.add(TParamTy(mode = TMIn, ty = ty))
  val declared = TSymEntry(
    sym = sym,
    kind = TSkFunc,
    typeParamCount = tps.count,
    sig = Some(value = TSig(typeParamCount = tps.count, params = ps, ret = ty, isAsync = false)),
    fields = newList(),
    ty = None,
    mutable = false
  )
  CarriedChecker(typeSym = typeSym, typePkg = pkg, fn = fn, decl = declared, isGeneric = isGen)
}

func lastPathSegment(key: in String): String {
  var start = 0
  var i = 0
  while i + 1 < key.length {
    if key.substring(i, 2) == "::" {
      start = i + 2
    }
    i = i + 1
  }
  key.substring(start, key.length - start)
}
