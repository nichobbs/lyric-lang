//! build_wire.l - `wire` blocks as TIR (docs/70 §6.2, D1443).
//!
//! A wire's members are built as typed initialisers.  The checker types them in one flat scope in which every
//! member is a local, so a read of a member inside an initialiser has no `LocalId` to name: the builder gives each
//! member a symbol (the DefPath `Pkg::Wire::name`) and builds the read as `XGlobal` of it.  Members are kept in
//! declaration order; a backend orders them by the reads (`W0001` is a cycle).
package Lyric.Tir.Build

import Std.Core
import Std.Collections
import Lyric.Lexer
import Lyric.Symbols
import Lyric.Parser
import Lyric.TypeChecker
import Lyric.Tir

/// The name a `bind` is stored under: the last segment of its interface (the checker's `wireBindName`).
func wireBindingName(iface: in TypeExpr): String {
  match iface.kind {
    case TRef(path) -> path.segments[path.segments.count - 1]
    case TGenericApp(head, _) -> head.segments[head.segments.count - 1]
    case _ -> "<bind>"
  }
}

/// The member a name read inside a wire initialiser denotes, when the name is one of the wire's members and no local shadows it.
func wireMemberRead(env: in BuildEnv, e: in Expr, ty: in Ty): Option[TExpr] {
  if env.wireMembers.count == 0 {
    return None
  }
  val name = match e.kind {
    case EPath(p) -> if p.segments.count == 1 { p.segments[0] } else { return None }
    case _ -> return None
  }
  match mapGet(env.wireMembers, name) {
    case Some(sym) -> {
      noteGlobalSym(env, sym, ty)
      Some(value = mkTExpr(e, ty, XGlobal(sym = sym, typeArgs = newList())))
    }
    case None -> None
  }
}

/// One member's declared type, or its checker-inferred type when a `local` has no annotation.
func wireMemberTy(env: in BuildEnv, ann: in Option[TypeExpr], init: in Option[Expr]): Option[Ty] {
  match ann {
    case Some(te) -> annotatedTy(env, te)
    case None -> match init {
      case Some(ix) -> match exprTy(env.ctx, ix.nodeId) {
        case Ok(t) -> Some(value = t)
        case Err(m) -> {
          env.errors.add(m)
          None
        }
      }
      case None -> None
    }
  }
}

/// The member of source `m`, before its initialiser is built: its name, kind, annotation and initialiser.
record WireSrc {
  name: String
  kind: TWireKind
  ann: Option[TypeExpr]
  init: Option[Expr]
  span: Span
}

/// The members of `decl` that become TIR members, in declaration order, with the exposed names added to `exposes`.  None
/// (counted as uncovered) for a wire the TIR does not carry yet (a wire parameter or a template member).
func wireSources(env: in BuildEnv, decl: in WireDecl, exposes: in List[String]): Option[List[WireSrc]] {
  if decl.params.count > 0 {
    noteUncovered(env, "a wire with parameters")
    return None
  }
  val res: List[WireSrc] = newList()
  for m in decl.members {
    match m {
      case WMProvided(n, te, sp) -> res.add(
        WireSrc(name = n, kind = TwProvided, ann = Some(value = te), init = None, span = sp)
      )
      case WMSingleton(n, te, ix, sp) -> res.add(
        WireSrc(
          name = n,
          kind = TwSingleton,
          ann = Some(value = te),
          init = Some(value = ix),
          span = sp
        )
      )
      case WMLocal(n, ann, ix, sp) -> res.add(
        WireSrc(name = n, kind = TwLocal, ann = ann, init = Some(value = ix), span = sp)
      )
      case WMBind(iface, provider, sp) -> res.add(
        WireSrc(
          name = wireBindingName(iface),
          kind = TwBind,
          ann = Some(value = iface),
          init = Some(value = provider),
          span = sp
        )
      )
      case WMExpose(n, _) -> exposes.add(n)
      case WMScoped(scopeName, n, te, ix, sp) -> res.add(
        WireSrc(
          name = n,
          kind = TwScoped(scopeName = scopeName),
          ann = Some(value = te),
          init = Some(value = ix),
          span = sp
        )
      )
      case _ -> {
        noteUncovered(env, "a wire member that is a template form")
        return None
      }
    }
  }
  Some(value = res)
}

/// A wire as `TWireDecl`, or None (counted as uncovered) when a member does not build.
func buildWireDecl(
  ctx: in TyConvCtx,
  counter: in List[Int],
  syms: in Map[Int, TSymEntry],
  sums: in Map[String, Int],
  sites: in Map[String, String],
  pkg: in String,
  decl: in WireDecl,
  isPub: in Bool,
): Option[TWireDecl] {
  val env = newBuildEnvSharing(ctx, counter)
  pushScope(env)
  env.generics.add(GenericContext(params = newList(), owners = newList(), stackDepths = newList()))
  val tbl = ctx.tbl
  val wirePath = topDefPath(pkg, decl.name)
  val wireSym = symTableInternDefPath(tbl, wirePath)
  val exposes: List[String] = newList()
  val srcs = match wireSources(env, decl, exposes) {
    case Some(x) -> x
    case None -> {
      absorbEnv(env, syms, sums, sites)
      return None
    }
  }
  // Every member's symbol and type first: an initialiser may read a member declared after it.
  val members: List[TWireMember] = newList()
  for s in srcs {
    val msym = symTableInternDefPath(tbl, memberDefPath(wirePath, s.name))
    val savedNodeFile = symTableEnterNodeFile(tbl, s.span)
    val memberTyRes = wireMemberTy(env, s.ann, s.init)
    symTableRestoreNodeFile(tbl, savedNodeFile)
    val ty = match memberTyRes {
      case Some(t) -> t
      case None -> {
        noteUncovered(env, "a wire member whose type does not resolve")
        absorbEnv(env, syms, sums, sites)
        return None
      }
    }
    if not env.wireMembers.containsKey(s.name) {
      env.wireMembers.add(s.name, msym)
    }
    noteModuleValSym(env, msym, ty, false)
    members.add(TWireMember(sym = msym, name = s.name, kind = s.kind, ty = ty, init = None, span = s.span))
  }
  val built: List[TWireMember] = newList()
  var i = 0
  while i < srcs.count {
    val s = srcs[i]
    val m = members[i]
    match s.init {
      case None -> built.add(m)
      case Some(ix) -> {
        val savedNodeFile = symTableEnterNodeFile(tbl, s.span)
        val initRes = buildInitAt(env, s.span, s.ann, ix)
        symTableRestoreNodeFile(tbl, savedNodeFile)
        match initRes {
          case Some(t0) -> built.add(m.copy(init = Some(value = t0)))
          case None -> {
            noteUncovered(
              env,
              "a wire member whose initialiser does not build" + (if env.errors.count > 0 { ": " + env.errors[0] } else { "" })
            )
            absorbEnv(env, syms, sums, sites)
            return None
          }
        }
      }
    }
    i = i + 1
  }
  absorbEnv(env, syms, sums, sites)
  Some(
    value = TWireDecl(
      sym = wireSym,
      name = decl.name,
      members = built,
      exposes = exposes,
      isPub = isPub,
      span = decl.span
    )
  )
}

/// Every `wire` block of `file` as TIR, in declaration order (D1443).
pub func buildWires(
  ctx: in TyConvCtx,
  counter: in List[Int],
  syms: in Map[Int, TSymEntry],
  sums: in Map[String, Int],
  sites: in Map[String, String],
  pkg: in String,
  file: in SourceFile,
): List[TWireDecl] {
  val res: List[TWireDecl] = newList()
  for it in file.items {
    match it.kind {
      case IWire(decl) -> match buildWireDecl(ctx, counter, syms, sums, sites, pkg, decl, isSome(it.visibility)) {
        case Some(w) -> res.add(w)
        case None -> ()
      }
      case _ -> ()
    }
  }
  res
}
