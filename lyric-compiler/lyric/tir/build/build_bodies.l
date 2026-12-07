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
  val acc: Map[String, IfBody] = newMap()
  val counter: List[Int] = newList()
  counter.add(firstSynthNodeId())
  ctx.curPkg.clear()
  ctx.curPkg.add(modulePathJoin(file.packageDecl.path.segments))
  var exported = 0
  for it in file.items {
    match it.kind {
      case IFunc(decl) -> if isSome(decl.generics) and isSome(decl.body) and isSome(it.visibility) and not hasExternTargetAnnotation(decl.annotations) {
        exported = exported + 1
        val env = newBuildEnvSharing(ctx, counter)
        match buildFnDecl(env, decl, tbl) {
          case Some(fd) -> match fd.body {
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
          case None -> ()
        }
      }
      case _ -> ()
    }
  }
  PackageBodies(bodies = acc, exported = exported, recorded = acc.count)
}
