//! build_bodies.l - the bodies of a package's generic functions, built for its interface (docs/70 §9.2,
//! §9.4, phase 5b).
//!
//! A generic function cannot be called across a package boundary except by specialising it in the
//! consumer, so the interface carries its body as typed TIR (`IfBody`).  Each body is built from its own
//! package's checker tables, with a fresh `BuildEnv` sharing one synthetic node counter, and comes with the
//! declarations it names.  A function whose body the builder has no case for has no entry: the interface
//! then carries none for it, never a partial one.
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

/// What `buildPackageBodies` made: the bodies by the function's DefPath key, and how many generic
/// functions the package exports and how many of them have one (the census of docs/70 phase 5b).
pub record PackageBodies {
  bodies: Map[String, IfBody]
  exported: Int
  recorded: Int
}

/// The body of every generic function of `file` that crosses the package boundary (`pub` or `internal`)
/// and has a body of its own.
pub func buildPackageBodies(ctx: in TyConvCtx, tbl: in SymbolTable, file: in SourceFile): PackageBodies {
  buildBodiesWhere(
    ctx,
    tbl,
    file,
    { decl: FunctionDecl, it: Item, key: String -> isSome(decl.generics) and isSome(it.visibility) }
  )
}

/// The body of each private generic function of `file` whose DefPath key is in `keys` (the private
/// helpers a carried body reaches, docs/70 §9.4).
pub func buildHiddenBodies(
  ctx: in TyConvCtx, tbl: in SymbolTable, file: in SourceFile, keys: in Map[String, Bool]
): Map[String, IfBody] {
  buildBodiesWhere(ctx, tbl, file, { decl: FunctionDecl, it: Item, key: String -> isSome(decl.generics) and keys.containsKey(key) }).bodies
}

/// The DefPath keys of the functions `b` names: the callee of a direct call, and a function used as a
/// value (`XGlobal`, whether passed, stored or called through a function value).  An interface call
/// names an interface method, never a private function, so it adds none; a key that is not a private
/// function of the package is filtered by the caller.
pub func calleeKeysOfBody(tbl: in SymbolTable, b: in TExpr): List[String] {
  val acc: List[String] = newList()
  val w = newWalker(
    { e: TExpr ->
      match e.kind {
        case XCall(Direct(s, _), _) -> match defPathKeyOf(tbl.interner, s) { case Some(k) -> acc.add(k); case None -> () }
        case XGlobal(s, _) -> match defPathKeyOf(tbl.interner, s) { case Some(k) -> acc.add(k); case None -> () }
        case _ -> ()
      }
      None
    },
    { e: TExpr -> e }
  )
  val _ = walkExpr(w, b)
  acc
}

/// Whether `b` reads or writes a field of one of the types whose DefPath keys are in `typeKeys`.
pub func touchesFieldOf(tbl: in SymbolTable, typeKeys: in Map[String, Bool], b: in TExpr): Bool {
  val found: List[Bool] = newList()
  val w = newWalker(
    { e: TExpr ->
      match e.kind {
        case XField(_, f) -> match defPathKeyOf(tbl.interner, f.owner) {
          case Some(k) -> if typeKeys.containsKey(k) { found.add(true) }
          case None -> ()
        }
        case _ -> ()
      }
      None
    },
    { e: TExpr -> e }
  )
  val _ = walkExpr(w, b)
  found.count > 0
}

/// The declared types `t` names, appended to `acc` (built-in types have no declaration and are left out).
func tyNamedSyms(t: in Ty, acc: in List[SymbolId]): Unit {
  match t {
    case TPrim(_) -> ()
    case TTuple(xs) -> {
      for x in xs {
        tyNamedSyms(x, acc)
      }
    }
    case TNullable(i) -> tyNamedSyms(i, acc)
    case TFunc(ps, r, _) -> {
      for p in ps {
        tyNamedSyms(p.ty, acc)
      }
      tyNamedSyms(r, acc)
    }
    case TArray(_, e) -> tyNamedSyms(e, acc)
    case TSlice(e) -> tyNamedSyms(e, acc)
    case TNamed(sym, args) -> {
      if not isBuiltinSymbol(sym) {
        acc.add(sym)
      }
      for a in args {
        tyNamedSyms(a, acc)
      }
    }
    case TParam(_, _) -> ()
    case TRefined(u, _, _, _, _, _) -> tyNamedSyms(u, acc)
    case TLen(_) -> ()
    case TNever -> ()
    case TException -> ()
    case TExtern(h) -> {
      for a in h.args {
        tyNamedSyms(a, acc)
      }
    }
  }
}

/// The types an entry's signature, fields and value type name.
func entryNamedSyms(en: in TSymEntry, acc: in List[SymbolId]): Unit {
  match en.sig {
    case Some(sg) -> {
      for p in sg.params {
        tyNamedSyms(p.ty, acc)
      }
      tyNamedSyms(sg.ret, acc)
    }
    case None -> ()
  }
  for f in en.fields {
    tyNamedSyms(f.ty, acc)
  }
  match en.ty {
    case Some(t) -> tyNamedSyms(t, acc)
    case None -> ()
  }
}

/// Close the declarations a carried body names (docs/70 §9.4, D1228): every type any node of the body has,
/// with the types its fields, signature and value type name, and every case of a union or enum among them,
/// transitively, so a consumer that instantiates the body can read a field of an instantiated record and
/// match a union without the declaring package.  A symbol the builder already noted keeps its entry.  The
/// entries go into `env.syms`, which `recordBody` reads.
func closeBodyEntries(
  env: in BuildEnv, tbl: in SymbolTable, typeIdx: in List[TypeIndex], fd: in TFnDecl, body: in TExpr
): Unit {
  val pending: List[SymbolId] = newList()
  for p in fd.params {
    tyNamedSyms(p.local.ty, pending)
  }
  tyNamedSyms(fd.ret, pending)
  val w = newWalker({ e: TExpr -> tyNamedSyms(e.ty, pending); None }, { e: TExpr -> e })
  val _ = walkExpr(w, body)
  for k in mapKeys(env.syms) {
    match mapGet(env.syms, k) {
      case Some(en) -> entryNamedSyms(en, pending)
      case None -> ()
    }
  }
  if pending.count == 0 {
    return
  }
  if typeIdx.count == 0 {
    typeIdx.add(newTypeIndex(tbl))
  }
  val index = typeIdx[0].types
  val visited: Map[Int, Bool] = newMap()
  var i = 0
  while i < pending.count {
    val s = pending[i]
    i = i + 1
    if not visited.containsKey(s.id) {
      visited.add(s.id, true)
      if not env.syms.containsKey(s.id) {
        match mapGet(index, s.id) {
          case Some(te) -> {
            env.syms.add(s.id, te)
            entryNamedSyms(te, pending)
          }
          case None -> ()
        }
      }
      for c in casesOf(typeIdx[0], s) {
        noteCaseSym(env, c)
        match mapGet(env.syms, c.id) {
          case Some(ce) -> entryNamedSyms(ce, pending)
          case None -> ()
        }
      }
    }
  }
}

/// The declarations of a package's types by symbol, and the cases of its unions and enums, built once for
/// the bodies of a package.
record TypeIndex {
  types: Map[Int, TSymEntry]
  cases: Map[Int, List[SymbolId]]
}

func newTypeIndex(tbl: in SymbolTable): TypeIndex {
  val types: Map[Int, TSymEntry] = newMap()
  for te in typeEntries(tbl) {
    types.add(te.sym.id, te)
  }
  val cases: Map[Int, List[SymbolId]] = newMap()
  for s in tbl.symbols {
    match s.kind {
      case DKUnionCase(pid, uc) -> match caseSymbolId(tbl, s, pid, uc.name) {
        case Some(c) -> addCase(cases, pid, c)
        case None -> ()
      }
      case DKEnumCase(pid, ec) -> match caseSymbolId(tbl, s, pid, ec.name) {
        case Some(c) -> addCase(cases, pid, c)
        case None -> ()
      }
      case _ -> ()
    }
  }
  TypeIndex(types = types, cases = cases)
}

func addCase(cases: in Map[Int, List[SymbolId]], parent: in SymbolId, c: in SymbolId): Unit {
  match mapGet(cases, parent.id) {
    case Some(xs) -> xs.add(c)
    case None -> {
      val xs: List[SymbolId] = newList()
      xs.add(c)
      cases.add(parent.id, xs)
    }
  }
}

/// The case symbols of the union or enum `parent`.
func casesOf(idx: in TypeIndex, parent: in SymbolId): List[SymbolId] {
  match mapGet(idx.cases, parent.id) {
    case Some(xs) -> xs
    case None -> newList()
  }
}

/// `fd`'s body as an `IfBody` under its DefPath key, when it has one and the key is not taken.  A member's
/// implicit receiver is its first parameter, so its `paramLocals` has one more local than the interface's
/// `IfDFunc.params` (which lists the parameters as written).
func recordBody(
  acc: in Map[String, IfBody],
  env: in BuildEnv,
  tbl: in SymbolTable,
  typeIdx: in List[TypeIndex],
  fd: in TFnDecl,
): Unit {
  match fd.body {
    case Some(b) -> match defPathKeyOf(tbl.interner, fd.sym) {
      case Some(key) -> {
        closeBodyEntries(env, tbl, typeIdx, fd, b)
        val locals: List[Int] = newList()
        for p in fd.params {
          locals.add(p.local.id.id)
        }
        val entries: List[TSymEntry] = newList()
        for sk in mapKeys(env.syms) {
          match mapGet(env.syms, sk) {
            case Some(en) -> entries.add(en)
            case None -> ()
          }
        }
        if not acc.containsKey(key) {
          acc.add(key, IfBody(paramLocals = locals, body = b, entries = entries))
        }
      }
      case None -> ()
    }
    case None -> ()
  }
}

/// The body of every member with a body of a generic type, and every generic member of any type, of `file`
/// (methods of a generic record, union or protected type, and members of a generic `impl`, docs/70 §9.4; a
/// generic member of a non-generic `impl` is not here, the interface declares no method for it).  Keyed by
/// the member's DefPath, which is the key of its method declaration in the interface; a member the
/// interface does not declare is ignored by the caller.
pub func buildMemberBodies(ctx: in TyConvCtx, tbl: in SymbolTable, file: in SourceFile): Map[String, IfBody] {
  val acc: Map[String, IfBody] = newMap()
  val typeIdx: List[TypeIndex] = newList()
  val counter: List[Int] = newList()
  counter.add(firstSynthNodeId())
  val pkg = modulePathJoin(file.packageDecl.path.segments)
  ctx.curPkg.clear()
  ctx.curPkg.add(pkg)
  for site in memberSites(ctx, tbl, file) {
    if isSome(site.fn.body) and not hasExternTargetAnnotation(site.fn.annotations) and (site.owner.names.count > 0 or (isSome(site.fn.generics) and not isSome(site.implTarget))) {
      val env = newBuildEnvSharing(ctx, counter)
      match buildMember(env, tbl, pkg, site) {
        case Some(fd) -> recordBody(acc, env, tbl, typeIdx, fd)
        case None -> ()
      }
    }
  }
  acc
}

func buildBodiesWhere(
  ctx: in TyConvCtx,
  tbl: in SymbolTable,
  file: in SourceFile,
  want: in (FunctionDecl, Item, String) -> Bool,
): PackageBodies {
  val acc: Map[String, IfBody] = newMap()
  val typeIdx: List[TypeIndex] = newList()
  val counter: List[Int] = newList()
  counter.add(firstSynthNodeId())
  ctx.curPkg.clear()
  ctx.curPkg.add(modulePathJoin(file.packageDecl.path.segments))
  var exported = 0
  for it in file.items {
    match it.kind {
      case IFunc(decl) -> if isSome(decl.body) and not hasExternTargetAnnotation(decl.annotations) {
        val fkey = match symTableFuncSymOfIn(tbl, ctx.curPkg[0], decl) {
          case Some(s) -> match defPathKeyOf(tbl.interner, s) { case Some(k) -> k; case None -> "" }
          case None -> ""
        }
        if want(decl, it, fkey) {
          exported = exported + 1
          val env = newBuildEnvSharing(ctx, counter)
          match buildFnDecl(env, decl, tbl) {
            case Some(fd) -> recordBody(acc, env, tbl, typeIdx, fd)
            case None -> ()
          }
        }
      }
      case _ -> ()
    }
  }
  PackageBodies(bodies = acc, exported = exported, recorded = acc.count)
}
