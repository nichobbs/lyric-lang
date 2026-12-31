//! build_members.l - the members of a file as TIR declarations (docs/70 §6.2): the methods of a
//! record, the members of an `impl` block, the `func`s and entries of a protected type.  Each is a
//! `TFnDecl` whose first parameter is the receiver `self`, passed `in` (declared, or added by the builder when the source leaves it implicit); an entry carries its
//! `when:` clause as `barrier` (D553).  A member of a generic type or `impl` is built with its
//! owner's type parameters first among its own, all `TParam(member symbol, i)` (D579).
package Lyric.Tir.Build

import Std.Core
import Std.Collections
import Lyric.Lexer
import Lyric.Symbols
import Lyric.Parser
import Lyric.Resolve
import Lyric.TypeChecker
import Lyric.Tir
import Lyric.Iface

/// A member to build: its function (an entry is converted to one), its qualified name, the
/// owner's type name for symbol lookup, the receiver's type, and whether it is an entry.
pub record MemberSite {
  name: String
  fn: FunctionDecl
  ownerName: String
  /// The receiver's type; `None` for a member of a generic owner, whose receiver names the
  /// member's own parameters and is made when the member is built (`genericRecvOf`).
  recv: Option[Ty]
  isEntry: Bool
  /// An `impl` member's target type, for the receiver of a member of a generic `impl`.
  implTarget: Option[TypeExpr]
  /// The binder of the owner's type parameters (none for a type that declares none).
  owner: MemberOwner
  /// The `invariant:` clauses of the protected type the member belongs to (D509).
  invariants: List[InvariantClause] = newList()
  /// Whether the member is part of the public invariant boundary (D512): a method of a `pub` record, or an `impl`
  /// member (docs/08 §7.1).
  isPublic: Bool = false
  /// Whether the member belongs to a `pub` protected type: its `requires:` is part of the public boundary under the release
  /// contract policy, though the member is not itself an invariant boundary.
  typePublic: Bool = false
  /// The `requires:`/`ensures:` clauses an `impl` member inherits from its interface's method of the same file
  /// (docs/01 §6.1.1, D1032), written over `inheritedNames`, the interface method's parameter names.
  inherited: List[ContractClause] = newList()
  inheritedNames: List[String] = newList()
  /// The type arguments the `impl` gives a generic interface's parameters, by parameter name: what those names mean in
  /// the inherited clauses (#10602).
  inheritedTypeArgs: List[IfaceArgExpr] = newList()
  /// Whether the interface's clauses exist but cannot be stated here (the `impl`'s interface arguments do not match
  /// the interface's parameters): the member then stays uncovered and the build fails rather than skip them.
  inheritedUnsound: Bool = false
  /// The clauses of the interface method of another package an `impl` member implements, read from that package's
  /// interface (empty or one entry), with the interface method's parameter names (D1170).
  foreign: List[IfContracts] = newList()
  foreignNames: List[String] = newList()
  /// Whether the clauses the member inherits are not all known: the interface of another package has no readable
  /// contract for the method.  The member still builds (as it did before interfaces carried contracts) and is
  /// marked so a backend that cannot assert what it does not know keeps the AST path.
  contractsOpen: Bool = false
}

/// What an `impl` member inherits from an interface of another package (D1170).
record ForeignSite {
  contracts: List[IfContracts]
  names: List[String]
  open: Bool
}

func noForeign(): ForeignSite {
  ForeignSite(contracts = newList(), names = newList(), open = false)
}

/// The contract of the interface method `fn` implements when the interface is declared in another package, read from
/// that package's interface.
func foreignClausesOf(
  ctx: in TyConvCtx,
  tbl: in SymbolTable,
  file: in SourceFile,
  decl: in ImplDecl,
  fn: in FunctionDecl,
): ForeignSite {
  if isSome(ifaceOfFile(file, decl)) {
    return noForeign()
  }
  val gc = GenericContext(params = newList(), owners = newList(), stackDepths = newList())
  val diag: List[Diagnostic] = newList()
  val ifaceTy = resolveType(tbl, gc, diag, TypeExpr(kind = TRef(path = decl.iface.head), span = decl.span))
  val ifaceSym = match ifaceTy { case TyUser(id, _, _) -> id; case _ -> return noForeign() }
  if decl.iface.args.count > 0 {
    return ForeignSite(contracts = newList(), names = newList(), open = true)
  }
  val key = match symTableDefPathKeyOf(tbl, ifaceSym) { case Some(k) -> k; case None -> return noForeign() }
  match readCarriedMethodContracts(ctx.dep, ctx.depRead, key, fn.name, fn.params.count, tbl.interner) {
    case FcUnknown -> ForeignSite(contracts = newList(), names = newList(), open = true)
    case FcNone -> noForeign()
    case FcKnown(c, names) -> {
      val one: List[IfContracts] = newList()
      one.add(c)
      ForeignSite(contracts = one, names = names, open = false)
    }
  }
}

/// One type parameter of a generic interface and the type expression an `impl` gives it.
pub record IfaceArgExpr {
  name: String
  te: TypeExpr
}

/// What an `impl` member inherits from its interface: see `MemberSite.inherited`.
record InheritedClauses {
  clauses: List[ContractClause]
  names: List[String]
  typeArgs: List[IfaceArgExpr]
  unsound: Bool
}

func noInherited(): InheritedClauses {
  InheritedClauses(clauses = newList(), names = newList(), typeArgs = newList(), unsound = false)
}

/// The interface of `file` an `impl` names, by its last path segment.
func ifaceOfFile(file: in SourceFile, decl: in ImplDecl): Option[InterfaceDecl] {
  val segs = decl.iface.head.segments
  if segs.count == 0 {
    return None
  }
  for it in file.items {
    match it.kind {
      case IInterface(idecl) -> if idecl.name == segs[segs.count - 1] { return Some(value = idecl) }
      case _ -> ()
    }
  }
  None
}

func contractClauseSpan(c: in ContractClause): Option[Span] {
  match c {
    case CCRequires(_, sp) -> Some(value = sp)
    case CCEnsures(_, sp) -> Some(value = sp)
    case _ -> None
  }
}

/// Whether `own` already holds the clause written at `sp`: an interface default copied into the `impl` keeps its
/// clauses, which are the member's own and are not asserted twice (#7291).
func holdsClauseAt(own: in List[ContractClause], sp: in Span): Bool {
  for c in own {
    match contractClauseSpan(c) {
      case Some(csp) -> if sameSpan(csp, sp) { return true }
      case None -> ()
    }
  }
  false
}

/// The clauses of the interface method `fn` implements, matched to the member's parameters by position (an
/// implementation may rename a parameter freely).  A signature whose arity differs is not the method implemented,
/// and nothing is inherited from it, as on the AST path (`inheritedClauses`).
func inheritedClausesOf(file: in SourceFile, decl: in ImplDecl, fn: in FunctionDecl): InheritedClauses {
  val iface = match ifaceOfFile(file, decl) { case Some(i) -> i; case None -> return noInherited() }
  for m in iface.members {
    val sig: Option[FunctionSig] = match m {
      case IMSig(s) -> if s.name == fn.name { Some(value = s) } else { None }
      case IMFunc(f) -> if f.name == fn.name {
        Some(
          value = FunctionSig(
            docComments = f.docComments,
            isAsync = f.isAsync,
            name = f.name,
            generics = f.generics,
            params = f.params,
            ret = f.ret,
            whereClause = f.whereClause,
            contracts = f.contracts,
            span = f.span,
            annotations = f.annotations
          )
        )
      } else {
        None
      }
      case IMAssoc(_) -> None
    }
    match sig {
      case Some(sg) -> {
        if sg.params.count != fn.params.count {
          return noInherited()
        }
        val clauses: List[ContractClause] = newList()
        for c in sg.contracts {
          match contractClauseSpan(c) {
            case Some(sp) -> if not holdsClauseAt(fn.contracts, sp) { clauses.add(c) }
            case None -> ()
          }
        }
        if clauses.count == 0 {
          return noInherited()
        }
        val names: List[String] = newList()
        for p in sg.params {
          names.add(p.name)
        }
        return atImplArgs(iface, decl, clauses, names)
      }
      case None -> ()
    }
  }
  noInherited()
}

/// `clauses` of `iface`'s method as `decl` inherits them, with the type arguments `decl` implements the interface at:
/// unsound when the arguments do not match the interface's type and value parameters.
func atImplArgs(
  iface: in InterfaceDecl, decl: in ImplDecl, clauses: in List[ContractClause], names: in List[String]
): InheritedClauses {
  val typeArgs: List[IfaceArgExpr] = newList()
  var unsound = false
  match iface.generics {
    case Some(g) -> {
      if g.params.count != decl.iface.args.count {
        unsound = true
      } else {
        var i = 0
        while i < g.params.count {
          match (g.params[i], decl.iface.args[i]) {
            case (GPType(name, _), TAType(te)) -> typeArgs.add(IfaceArgExpr(name = name, te = te))
            case (GPValue(_, _, _), TAValue(_)) -> ()
            case _ -> {
              unsound = true
            }
          }
          i = i + 1
        }
      }
    }
    case None -> ()
  }
  InheritedClauses(clauses = clauses, names = names, typeArgs = typeArgs, unsound = unsound)
}

/// An entry as the function the builder builds: its `when:` clause stays among the contracts.
func entryAsFunction(e: in EntryDecl): FunctionDecl {
  FunctionDecl(
    docComments = e.docComments,
    annotations = e.annotations,
    visibility = e.visibility,
    isAsync = false,
    name = e.name,
    generics = None,
    params = e.params,
    ret = e.ret,
    whereClause = None,
    contracts = e.contracts,
    body = Some(value = e.body),
    span = e.span
  )
}

/// The binder of a type declaration's parameters (none for a type that declares none): a member's
/// own parameters are keyed `key.fn` whether or not the owner is generic, as the checker keys them.
func ownerOf(key: in String, sym: in SymbolId, gps: in Option[GenericParams]): MemberOwner {
  MemberOwner(key = key, sym = sym, names = extractGenericNames(gps), valueNames = valueGenericNames(gps))
}

/// The receiver of a member of a type that declares no parameters; `None` for a generic one.
func plainRecv(sym: in SymbolId, owner: in MemberOwner): Option[Ty] {
  if owner.names.count > 0 {
    return None
  }
  Some(value = TNamed(sym = sym, args = newList()))
}

/// The receiver of the member `memberSym` of a generic record or protected type: the type applied
/// to the owner's parameters, which are the member's leading ones.
func genericRecv(typeSym: in SymbolId, memberSym: in SymbolId, count: in Int): Ty {
  val args: List[Ty] = newList()
  var i = 0
  while i < count {
    args.add(TParam(owner = memberSym, index = i))
    i = i + 1
  }
  TNamed(sym = typeSym, args = args)
}

/// The members with a body of a record or exposed record `decl` (declared by `it`), appended to `res`.
func addRecordMembers(
  tbl: in SymbolTable, pkg: in String, it: in Item, decl: in RecordDecl, res: in List[MemberSite]
): Unit {
  val tsym = symTableTypeSymbolId(tbl, pkg, decl.name)
  val owner = ownerOf(decl.name, tsym, decl.generics)
  for m in decl.members {
    match m {
      case RMFunc(fn) -> if isSome(fn.body) {
        res.add(
          MemberSite(
            name = decl.name + "." + fn.name,
            fn = fn,
            ownerName = decl.name,
            recv = plainRecv(tsym, owner),
            implTarget = None,
            isEntry = false,
            owner = owner,
            isPublic = match it.visibility { case Some(VisPub(_)) -> true; case _ -> false }
          )
        )
      }
      case _ -> ()
    }
  }
}

/// The non-generic protected type of `file` that the non-generic `impl` block `decl` targets: the contract elaborator moves the
/// block's methods into the type as entries (`mergeProtectedImpls`), so a member of the block is a member of the type, holds its
/// lock, and re-checks its `invariant:` clauses (docs/70 phase 4b part 22, D1408).
record ProtectedImplTarget {
  found: Bool
  invariants: List[InvariantClause]
  isPublic: Bool
}

func protectedImplTargetOf(file: in SourceFile, decl: in ImplDecl): ProtectedImplTarget {
  val none = ProtectedImplTarget(found = false, invariants = newList(), isPublic = false)
  if isSome(decl.generics) {
    return none
  }
  val name = match decl.target.kind {
    case TRef(path) -> if path.segments.count == 1 { path.segments[0] } else { return none }
    case _ -> return none
  }
  for it in file.items {
    match it.kind {
      case IProtected(pd) -> if pd.name == name and not isSome(pd.generics) {
        val invs: List[InvariantClause] = newList()
        for m in pd.members {
          match m {
            case PMInvariant(inv) -> invs.add(inv)
            case _ -> ()
          }
        }
        return ProtectedImplTarget(
          found = true,
          invariants = invs,
          isPublic = match it.visibility { case Some(VisPub(_)) -> true; case _ -> false }
        )
      }
      case _ -> ()
    }
  }
  none
}

/// Every member of `file` with a body, in source order.
pub func memberSites(ctx: in TyConvCtx, tbl: in SymbolTable, file: in SourceFile): List[MemberSite] {
  val res: List[MemberSite] = newList()
  val pkg = modulePathJoin(file.packageDecl.path.segments)
  for it in file.items {
    match it.kind {
      case IRecord(decl) -> addRecordMembers(tbl, pkg, it, decl, res)
      case IExposedRec(decl) -> addRecordMembers(tbl, pkg, it, decl, res)
      case IProtected(decl) -> {
        val tsym = symTableTypeSymbolId(tbl, pkg, decl.name)
        val owner = ownerOf(decl.name, tsym, decl.generics)
        val typeInvs: List[InvariantClause] = newList()
        for m in decl.members {
          match m {
            case PMInvariant(inv) -> typeInvs.add(inv)
            case _ -> ()
          }
        }
        for m in decl.members {
          match m {
            case PMFunc(fn) -> if isSome(fn.body) {
              res.add(
                MemberSite(
                  name = decl.name + "." + fn.name,
                  fn = fn,
                  ownerName = decl.name,
                  recv = plainRecv(tsym, owner),
                  implTarget = None,
                  isEntry = false,
                  owner = owner,
                  invariants = typeInvs,
                  typePublic = match it.visibility { case Some(VisPub(_)) -> true; case _ -> false }
                )
              )
            }
            case PMEntry(e) -> if e.hasBody {
              res.add(
                MemberSite(
                  name = decl.name + "." + e.name,
                  fn = entryAsFunction(e),
                  ownerName = decl.name,
                  recv = plainRecv(tsym, owner),
                  implTarget = None,
                  isEntry = true,
                  owner = owner,
                  invariants = typeInvs,
                  typePublic = match it.visibility { case Some(VisPub(_)) -> true; case _ -> false }
                )
              )
            }
            case _ -> ()
          }
        }
      }
      case IInterface(decl) -> {
        // A default method has a body of its own, checked once in the package that declares the interface (D883), with the
        // interface as its `Self`: the backends that emit it as an interface method lower it from here (D1419).
        val tsym = symTableTypeSymbolId(tbl, pkg, decl.name)
        val owner = ownerOf(decl.name, tsym, decl.generics)
        for m in decl.members {
          match m {
            case IMFunc(fn) -> if isSome(fn.body) {
              res.add(
                MemberSite(
                  name = decl.name + "." + fn.name,
                  fn = fn,
                  ownerName = decl.name,
                  recv = plainRecv(tsym, owner),
                  implTarget = None,
                  isEntry = false,
                  owner = owner,
                  isPublic = match it.visibility { case Some(VisPub(_)) -> true; case _ -> false }
                )
              )
            }
            case _ -> ()
          }
        }
      }
      case IImpl(decl) -> {
        val owner = ownerOf(implOwnerKey(decl), SymbolId(id = 0), decl.generics)
        var recv: Option[Ty] = None
        if owner.names.count == 0 {
          val gc = GenericContext(params = newList(), owners = newList(), stackDepths = newList())
          val diag: List[Diagnostic] = newList()
          match tyOfType(ctx, resolveType(tbl, gc, diag, decl.target)) {
            case Ok(t) -> {
              recv = Some(value = t)
            }
            case Err(_) -> ()
          }
        }
        val prot = protectedImplTargetOf(file, decl)
        for m in decl.members {
          match m {
            case IMplFunc(fn) -> if isSome(fn.body) {
              val inh = inheritedClausesOf(file, decl, fn)
              val fsite = foreignClausesOf(ctx, tbl, file, decl, fn)
              res.add(
                MemberSite(
                  name = "impl." + fn.name,
                  fn = fn,
                  ownerName = implDefPath(pkg, decl).segments[0],
                  recv = recv,
                  implTarget = Some(value = decl.target),
                  isEntry = false,
                  owner = owner,
                  isPublic = not prot.found,
                  invariants = prot.invariants,
                  typePublic = prot.isPublic,
                  inherited = inh.clauses,
                  inheritedNames = inh.names,
                  inheritedTypeArgs = inh.typeArgs,
                  inheritedUnsound = inh.unsound,
                  foreign = fsite.contracts,
                  foreignNames = fsite.names,
                  contractsOpen = fsite.open
                )
              )
            }
            case IMplAssoc(_) -> ()
          }
        }
      }
      case _ -> ()
    }
  }
  res
}

/// The `impl` blocks of `file` as TIR (#7791, D860): each block's DefPath symbol, its own type parameters, the
/// target type and the interface with its arguments, all written over `TParam(owner = the block's symbol, i)`,
/// and the members it declares (`membersByBlock`: the symbols of its built members, keyed by the checker's
/// `implOwnerKey`).  A block of a marker interface has no member and is listed all the same, since a backend
/// reads the interface's type arguments off it (#10491).  One whose types cannot be converted is left out: a pass
/// that needs the block then finds the interface through its members' paths.
pub func buildImplDecls(
  ctx: in TyConvCtx,
  tbl: in SymbolTable,
  file: in SourceFile,
  membersByBlock: in Map[String, List[SymbolId]],
): List[TImplDecl] {
  val res: List[TImplDecl] = newList()
  val pkg = modulePathJoin(file.packageDecl.path.segments)
  for it in file.items {
    match it.kind {
      case IImpl(decl) -> {
        val members = match mapGet(membersByBlock, implOwnerKey(decl)) { case Some(ms) -> ms; case None -> newList() }
        match buildImplDecl(tbl, pkg, decl, members) {
          case Some(d) -> res.add(d)
          case None -> ()
        }
      }
      case _ -> ()
    }
  }
  res
}

func buildImplDecl(
  tbl: in SymbolTable, pkg: in String, decl: in ImplDecl, members: in List[SymbolId]
): Option[TImplDecl] {
  val blockKey = implOwnerKey(decl)
  val blockSym = internDefPath(tbl.interner, implDefPath(pkg, decl))
  val names = extractGenericNames(decl.generics)
  val conv = newTyConvCtx(tbl)
  tyConvBind(conv, blockKey, blockSym, names)
  val gc = newGenericContext()
  gctxPushOwned(gc, names, blockKey)
  val diag: List[Diagnostic] = newList()
  val targetTy = match tyOfType(conv, resolveType(tbl, gc, diag, decl.target)) {
    case Ok(t) -> t
    case Err(_) -> return None
  }
  val ifaceTy = resolveType(tbl, gc, diag, TypeExpr(kind = TRef(path = decl.iface.head), span = decl.span))
  val ifaceSym = match ifaceTy { case TyUser(id, _, _) -> id; case _ -> return None }
  val ifaceArgs: List[Ty] = newList()
  for ia in decl.iface.args {
    match ia {
      case TAType(te) -> match tyOfType(conv, resolveType(tbl, gc, diag, te)) {
        case Ok(t) -> ifaceArgs.add(t)
        case Err(_) -> return None
      }
      case TAValue(_) -> return None
    }
  }
  Some(
    value = TImplDecl(
      sym = blockSym,
      typeParams = names,
      target = targetTy,
      iface = ifaceSym,
      ifaceArgs = ifaceArgs,
      members = members,
      span = decl.span
    )
  )
}

/// The interface methods of `file` that declare a default for a parameter, as body-less member sites:
/// the defaults a call through the interface takes (D442).  A generic interface is left out.
pub func interfaceDefaultSites(ctx: in TyConvCtx, tbl: in SymbolTable, file: in SourceFile): List[MemberSite] {
  interfaceSigSites(ctx, tbl, file, false)
}

/// Whether a contract list holds a `requires:` or `ensures:` clause.
pub func declaresContractClauses(cs: in List[ContractClause]): Bool {
  for c in cs {
    match c {
      case CCRequires(_, _) -> return true
      case CCEnsures(_, _) -> return true
      case _ -> ()
    }
  }
  false
}

/// The methods of the non-generic interfaces of `file` that declare a default or, with `withContracts`, every
/// method, as body-less member sites: what a package interface records for a call through the interface and
/// what an `impl` in another package inherits (D1170).
pub func interfaceSigSites(
  ctx: in TyConvCtx, tbl: in SymbolTable, file: in SourceFile, withContracts: in Bool
): List[MemberSite] {
  val res: List[MemberSite] = newList()
  val pkg = modulePathJoin(file.packageDecl.path.segments)
  for it in file.items {
    match it.kind {
      case IInterface(decl) -> {
        val tsym = symTableTypeSymbolId(tbl, pkg, decl.name)
        val owner = ownerOf(decl.name, tsym, decl.generics)
        if owner.names.count == 0 {
          for m in decl.members {
            match m {
              case IMSig(sig) -> {
                var declares = false
                for p in sig.params {
                  if isSome(p.dflt) {
                    declares = true
                  }
                }
                if withContracts {
                  declares = true
                }
                if declares {
                  res.add(
                    MemberSite(
                      name = decl.name + "." + sig.name,
                      fn = FunctionDecl(
                        docComments = sig.docComments,
                        annotations = newList(),
                        visibility = None,
                        isAsync = sig.isAsync,
                        name = sig.name,
                        generics = sig.generics,
                        params = sig.params,
                        ret = sig.ret,
                        whereClause = sig.whereClause,
                        contracts = sig.contracts,
                        body = None,
                        span = sig.span
                      ),
                      ownerName = decl.name,
                      recv = plainRecv(tsym, owner),
                      implTarget = None,
                      isEntry = false,
                      owner = owner
                    )
                  )
                }
              }
              case _ -> ()
            }
          }
        }
      }
      case _ -> ()
    }
  }
  res
}

/// The symbol of `site`, which the resolver gave its declaration.
pub func memberSymOf(tbl: in SymbolTable, pkg: in String, site: in MemberSite): Option[SymbolId] {
  symTableMethodDeclId(tbl, pkg, site.fn.name, site.fn.span, site.ownerName)
}

/// The receiver of a member of a generic type or `impl`, over the member's own parameters.
func genericRecvOf(env: in BuildEnv, tbl: in SymbolTable, site: in MemberSite, memberSym: in SymbolId): Option[Ty] {
  match site.implTarget {
    case Some(target) -> {
      val gc = GenericContext(params = newList(), owners = newList(), stackDepths = newList())
      tyConvBind(env.ctx, site.owner.key, memberSym, site.owner.names)
      gctxPushOwned(gc, site.owner.names, site.owner.key)
      val diag: List[Diagnostic] = newList()
      match tyOfType(env.ctx, resolveType(tbl, gc, diag, target)) {
        case Ok(t) -> Some(value = t)
        case Err(_) -> None
      }
    }
    case None -> Some(value = genericRecv(site.owner.sym, memberSym, site.owner.names.count))
  }
}

// What the generic interface's parameter names mean while `site`'s inherited clauses are built: the `impl`'s
// arguments, resolved where the `impl`'s own type parameters are bound.
func bindInheritedTypeArgs(env: in BuildEnv, tbl: in SymbolTable, site: in MemberSite): Unit {
  if site.inheritedTypeArgs.count == 0 {
    return
  }
  val gc = GenericContext(params = newList(), owners = newList(), stackDepths = newList())
  gctxPushOwned(gc, site.owner.names, site.owner.key)
  val diag: List[Diagnostic] = newList()
  for a in site.inheritedTypeArgs {
    match tyOfType(env.ctx, resolveType(tbl, gc, diag, a.te)) {
      case Ok(t) -> env.ctx.ifaceArgTys.add(IfaceArgTy(name = a.name, ty = t))
      case Err(msg) -> env.errors.add(msg)
    }
  }
}

/// Build one member in a fresh env sharing `counter`.  `None` carries the reasons in `env.errors`.
pub func buildMember(env: in BuildEnv, tbl: in SymbolTable, pkg: in String, site: in MemberSite): Option[TFnDecl] {
  buildMemberWith(env, tbl, pkg, site, 0)
}

/// The member's signature as a body-less declaration, for a member whose body does not build.
pub func buildMemberSig(env: in BuildEnv, tbl: in SymbolTable, pkg: in String, site: in MemberSite): Option[TFnDecl] {
  buildMemberWith(env, tbl, pkg, site, 1)
}

/// The member's signature with its parameters' defaults, as a body-less declaration.
pub func buildMemberDefaults(
  env: in BuildEnv, tbl: in SymbolTable, pkg: in String, site: in MemberSite
): Option[TFnDecl] {
  buildMemberWith(env, tbl, pkg, site, 2)
}

/// The member's signature with its contract clauses, as a body-less declaration (docs/70 §10.1).
pub func buildMemberContracts(
  env: in BuildEnv, tbl: in SymbolTable, pkg: in String, site: in MemberSite
): Option[TFnDecl] {
  buildMemberWith(env, tbl, pkg, site, 3)
}

func buildMemberWith(
  env: in BuildEnv, tbl: in SymbolTable, pkg: in String, site: in MemberSite, mode: in Int
): Option[TFnDecl] {
  // Inside a member, `Self` is the type the member belongs to: an `impl`'s target (D476), a
  // record's or protected type's own type (D521).
  var pushed = false
  val target = if site.owner.names.count > 0 {
    match memberSymOf(tbl, pkg, site) {
      case Some(s) -> genericRecvOf(env, tbl, site, s)
      case None -> None
    }
  } else {
    site.recv
  }
  match target {
    case Some(t) -> {
      env.ctx.implSelf.add(t)
      pushed = true
    }
    case None -> ()
  }
  bindInheritedTypeArgs(env, tbl, site)
  val res = buildMemberInner(env, tbl, pkg, site, mode)
  while env.ctx.ifaceArgTys.count > 0 {
    env.ctx.ifaceArgTys.removeAt(0)
  }
  if pushed {
    env.ctx.implSelf.removeAt(env.ctx.implSelf.count - 1)
  }
  res
}

func buildMemberInner(
  env: in BuildEnv, tbl: in SymbolTable, pkg: in String, site: in MemberSite, mode: in Int
): Option[TFnDecl] {
  // A method declares its receiver as an explicit first parameter named `self`; a protected
  // type's members and some `impl` members leave it implicit, and the builder declares it.
  val declaresSelf = site.fn.params.count > 0 and site.fn.params[0].name == "self"
  val sym = match memberSymOf(tbl, pkg, site) {
    case Some(s) -> s
    case None -> {
      noteUncovered(env, "a member with no symbol")
      env.errors.add("I0002: the builder has no symbol for the member: " + site.name)
      return None
    }
  }
  if not declaresSelf {
    var recv = site.recv
    if site.owner.names.count > 0 {
      recv = genericRecvOf(env, tbl, site, sym)
    }
    match recv {
      case Some(t) -> env.recvTy.add(t)
      case None -> {
        noteUncovered(env, "a member whose receiver type cannot be converted")
        env.errors.add("I0002: the receiver type of the member cannot be converted: " + site.name)
        return None
      }
    }
  }
  if site.inheritedUnsound {
    noteUncovered(env, "an impl member whose interface clauses cannot be stated on the member")
    env.errors.add("I0002: the interface clauses of the member cannot be stated: " + site.name)
    return None
  }
  env.symOverride.add(sym)
  env.memberOwner.add(site.owner)
  for inv in site.invariants {
    env.memberInvs.add(inv)
  }
  for c in site.inherited {
    env.inheritedClauses.add(c)
  }
  for n in site.inheritedNames {
    env.inheritedNames.add(n)
  }
  for fc in site.foreign {
    env.foreignClauses.add(fc)
  }
  for fnm in site.foreignNames {
    env.foreignNames.add(fnm)
  }
  if site.contractsOpen {
    env.contractsOpen.add(true)
  }
  if site.isPublic {
    env.memberPublic.add(true)
  }
  if site.typePublic {
    env.memberTypePublic.add(true)
  }
  if mode == 1 {
    buildFnSigDecl(env, site.fn, tbl)
  } else if mode == 2 {
    buildFnDefaultsDecl(env, site.fn, tbl)
  } else if mode == 3 {
    buildFnContractsDecl(env, site.fn, tbl)
  } else {
    buildFnDecl(env, site.fn, tbl)
  }
}

/// The field `name` of the non-generic protected type `ty`, as the position the type entry gives it.
pub func protectedFieldRef(tbl: in SymbolTable, ty: in Ty, name: in String): Option[FieldRef] {
  match ty {
    case TNamed(sym, _) -> {
      var i = 0
      for f in protectedFieldsOf(tbl, sym) {
        if f.name == name {
          return Some(value = FieldRef(owner = sym, name = name, index = i))
        }
        i = i + 1
      }
      None
    }
    case _ -> None
  }
}

/// A member's bare field name (a protected type's, a record's through an `impl`, an opaque
/// type's): the field of the receiver `self`.
pub record BareField {
  recv: TExpr
  field: FieldRef
}

pub func bareSelfField(env: in BuildEnv, at: in Expr, name: in String): Option[BareField] {
  match lookupLocal(env, "self") {
    case Some(d) -> match fieldRefOf(env, d.ty, name) {
      case Some(f) -> Some(
        value = BareField(
          recv = TExpr(
            id = freshNodeId(env),
            ty = d.ty,
            span = at.span,
            kind = XLocal(local = d.id)
          ),
          field = f
        )
      )
      case None -> None
    }
    case None -> None
  }
}

/// The `invariant:` clauses of a protected type of the package, built as typed expressions for its interface
/// (docs/70 §9.2, D1217, D1250), by the type's DefPath key, and the empty complete entry of a record, exposed
/// record or opaque type that declares none.  A protected type's clause reads the receiver as the `self` local and
/// its fields by their bare names, as a member reads them (D509).  The clauses of a record or opaque type are not
/// built here: the checker types them only inside the `__lyric_checked_T` function the contract elaborator
/// synthesises, so the interface producer reads them from that function's recorded `requires:` clauses
/// (`Lyric.IfaceBuild`).  A generic protected type's clauses are not recorded (`complete = false`): their receiver
/// names the owner's parameters, which the consumer's own builder supplies.
pub func buildPackageInvariants(ctx: in TyConvCtx, tbl: in SymbolTable, file: in SourceFile): Map[String, IfInvariants] {
  val acc: Map[String, IfInvariants] = newMap()
  val counter: List[Int] = newList()
  counter.add(firstSynthNodeId())
  val pkg = modulePathJoin(file.packageDecl.path.segments)
  for it in file.items {
    match it.kind {
      case IRecord(d) -> {
        val invs: List[InvariantClause] = newList()
        for m in d.members {
          match m {
            case RMInvariant(inv) -> invs.add(inv)
            case _ -> ()
          }
        }
        if invs.count == 0 {
          noteTypeInvariants(ctx, tbl, counter, acc, pkg, d.name, d.generics, invs)
        }
      }
      case IExposedRec(d) -> {
        val invs: List[InvariantClause] = newList()
        for m in d.members {
          match m {
            case RMInvariant(inv) -> invs.add(inv)
            case _ -> ()
          }
        }
        if invs.count == 0 {
          noteTypeInvariants(ctx, tbl, counter, acc, pkg, d.name, d.generics, invs)
        }
      }
      case IOpaque(d) -> {
        val invs: List[InvariantClause] = newList()
        for m in d.members {
          match m {
            case OMInvariant(inv) -> invs.add(inv)
            case _ -> ()
          }
        }
        if invs.count == 0 {
          noteTypeInvariants(ctx, tbl, counter, acc, pkg, d.name, d.generics, invs)
        }
      }
      case IProtected(d) -> {
        val invs: List[InvariantClause] = newList()
        for m in d.members {
          match m {
            case PMInvariant(inv) -> invs.add(inv)
            case _ -> ()
          }
        }
        noteTypeInvariants(ctx, tbl, counter, acc, pkg, d.name, d.generics, invs)
      }
      // A union, an enum and a distinct type declare no `invariant:` clause (the grammar has none for them): the interface
      // records that whole, so a consumer reading a carried declaration over one need not hold it back (D1256).
      case IUnion(d) -> noteTypeInvariants(ctx, tbl, counter, acc, pkg, d.name, d.generics, newList())
      case IEnum(d) -> noteTypeInvariants(ctx, tbl, counter, acc, pkg, d.name, None, newList())
      case IDistinctType(d) -> noteTypeInvariants(ctx, tbl, counter, acc, pkg, d.name, d.generics, newList())
      // An interface declares no invariant either: a carried generic whose signature names one (`sink: in Sink`) is not held back.
      case IInterface(d) -> noteTypeInvariants(ctx, tbl, counter, acc, pkg, d.name, d.generics, newList())
      case IFunc(fn) -> if fn.name.startsWith("__lyric_checked_") and fn.params.count == 1 {
        noteCheckerInvariants(ctx, tbl, counter, acc, pkg, fn)
      }
      case _ -> ()
    }
  }
  acc
}

// A record's, exposed record's or opaque type's invariants, from the `__lyric_checked_T` function the contract
// elaborator synthesises (its body is one `assert(clause, "InvariantViolated: ...")` per clause over the value
// `__lyric_value`, slot 0): the type checker types the clauses only there.  A generic type's checker names the
// function's own parameters, not the type's, so its entry is incomplete; so is one whose body is not the expected shape.
func noteCheckerInvariants(
  ctx: in TyConvCtx,
  tbl: in SymbolTable,
  counter: in List[Int],
  acc: in Map[String, IfInvariants],
  pkg: in String,
  fn: in FunctionDecl,
): Unit {
  val typeName = fn.name.substring(16, fn.name.length - 16)
  val key = symDefPathKey(typeDefPath(pkg, typeName))
  val unknown = IfInvariants(selfLocal = 0, clauses = newList(), complete = false, entries = newList())
  if acc.containsKey(key) {
    return
  }
  val env = newBuildEnvSharing(ctx, counter)
  // A generic type's checker is generic in the type's own parameters: building it with the type's symbol as the
  // function's own makes `T` the type's parameter (`TParam(type, i)`, as the type's field types are), the owner a
  // consumer substitutes its arguments for (D1251).
  if isSome(fn.generics) {
    env.symOverride.add(symTableTypeSymbolId(tbl, pkg, typeName))
  }
  match buildFnDecl(env, fn, tbl) {
    case Some(fd) -> {
      if fd.params.count != 1 or env.errors.count > 0 {
        acc.add(key, unknown)
        return
      }
      val clauses: List[IfClause] = newList()
      var shapeOk = true
      match fd.body {
        case Some(b) -> match b.kind {
          case XBlock(stmts, _) -> {
            for st in stmts {
              match st.kind {
                case TsExpr(e) -> match e.kind {
                  case XCall(_, args) -> {
                    if args.count == 2 {
                      match (args[0], args[1]) {
                        case (TArgIn(cond), TArgIn(m)) -> match m.kind {
                          case XLit(TLString(msg)) -> {
                            if msg.startsWith("InvariantViolated: ") and contractCarriable(cond) {
                              clauses.add(IfClause(expr = cond, text = invariantTextOf(msg)))
                            } else if msg.startsWith("InvariantViolated: ") {
                              shapeOk = false
                            }
                          }
                          case _ -> ()
                        }
                        case _ -> ()
                      }
                    }
                  }
                  case _ -> ()
                }
                case _ -> ()
              }
            }
          }
          case _ -> {
            shapeOk = false
          }
        }
        case None -> {
          shapeOk = false
        }
      }
      acc.add(
        key,
        IfInvariants(
          selfLocal = fd.params[0].local.id.id,
          clauses = clauses,
          complete = shapeOk and clauses.count > 0,
          entries = entriesOf(env)
        )
      )
    }
    case None -> acc.add(key, unknown)
  }
}

// The clause text of an `InvariantViolated: Pkg.T invariant <clause>` message.
func invariantTextOf(msg: in String): String {
  var i = 0
  val marker = " invariant "
  while i + marker.length <= msg.length {
    if msg.substring(i, marker.length) == marker {
      return msg.substring(i + marker.length, msg.length - i - marker.length)
    }
    i = i + 1
  }
  msg
}

func noteTypeInvariants(
  ctx: in TyConvCtx,
  tbl: in SymbolTable,
  counter: in List[Int],
  acc: in Map[String, IfInvariants],
  pkg: in String,
  name: in String,
  generics: in Option[GenericParams],
  invs: in List[InvariantClause],
): Unit {
  val key = symDefPathKey(typeDefPath(pkg, name))
  val unknown = IfInvariants(selfLocal = 0, clauses = newList(), complete = false, entries = newList())
  if invs.count == 0 {
    acc.add(key, unknown.copy(complete = true))
    return
  }
  val tsym = symTableTypeSymbolId(tbl, pkg, name)
  val owner = ownerOf(name, tsym, generics)
  val recv = match plainRecv(tsym, owner) { case Some(t) -> t; case None -> { acc.add(key, unknown); return } }
  val env = newBuildEnvSharing(ctx, counter)
  env.recvTy.add(recv)
  env.symOverride.add(tsym)
  env.memberOwner.add(owner)
  for inv in invs {
    env.memberInvs.add(inv)
  }
  env.ctx.implSelf.add(recv)
  val carrier = FunctionDecl(
    docComments = newList(),
    annotations = newList(),
    visibility = None,
    isAsync = false,
    name = "__invariants",
    generics = None,
    params = newList(),
    ret = None,
    whereClause = None,
    contracts = newList(),
    body = None,
    span = invs[0].span
  )
  val built = buildFnContractsDecl(env, carrier, tbl)
  env.ctx.implSelf.removeAt(env.ctx.implSelf.count - 1)
  match built {
    case Some(fd) -> {
      if fd.params.count == 0 or env.errors.count > 0 {
        acc.add(key, unknown)
        return
      }
      val clauses: List[IfClause] = newList()
      var k = 0
      while k < fd.invariants.count {
        if contractCarriable(fd.invariants[k]) {
          clauses.add(IfClause(expr = fd.invariants[k], text = fd.invariantTexts[k]))
        }
        k = k + 1
      }
      acc.add(
        key,
        IfInvariants(
          selfLocal = fd.params[0].local.id.id,
          clauses = clauses,
          complete = clauses.count == invs.count,
          entries = entriesOf(env)
        )
      )
    }
    case None -> acc.add(key, unknown)
  }
}
