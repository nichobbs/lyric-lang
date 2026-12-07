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

/// `fd`'s body as an `IfBody` under its DefPath key, when it has one and the key is not taken.  A member's
/// implicit receiver is its first parameter, so its `paramLocals` has one more local than the interface's
/// `IfDFunc.params` (which lists the parameters as written).
func recordBody(acc: in Map[String, IfBody], env: in BuildEnv, tbl: in SymbolTable, fd: in TFnDecl): Unit {
  match fd.body {
    case Some(b) -> match defPathKeyOf(tbl.interner, fd.sym) {
      case Some(key) -> {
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
/// generic member of a non-generic `impl` is not here, the interface declares no method for it).  Keyed by the member's DefPath, which
/// is the key of its method declaration in the interface; a member the interface does not declare is
/// ignored by the caller.
pub func buildMemberBodies(ctx: in TyConvCtx, tbl: in SymbolTable, file: in SourceFile): Map[String, IfBody] {
  val acc: Map[String, IfBody] = newMap()
  val counter: List[Int] = newList()
  counter.add(firstSynthNodeId())
  val pkg = modulePathJoin(file.packageDecl.path.segments)
  ctx.curPkg.clear()
  ctx.curPkg.add(pkg)
  for site in memberSites(ctx, tbl, file) {
    if isSome(site.fn.body) and not hasExternTargetAnnotation(site.fn.annotations) and (site.owner.names.count > 0 or (isSome(site.fn.generics) and not isSome(site.implTarget))) {
      val env = newBuildEnvSharing(ctx, counter)
      match buildMember(env, tbl, pkg, site) {
        case Some(fd) -> recordBody(acc, env, tbl, fd)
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
            case Some(fd) -> recordBody(acc, env, tbl, fd)
            case None -> ()
          }
        }
      }
      case _ -> ()
    }
  }
  PackageBodies(bodies = acc, exported = exported, recorded = acc.count)
}
