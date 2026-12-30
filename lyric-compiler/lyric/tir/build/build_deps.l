//! build_deps.l - the typed declarations of a dependency package loaded as source (docs/70 §8, #8894): the types,
//! `extern func`s and function signatures a backend types a cross-assembly reference from, the source counterpart of
//! `Lyric.Iface.typeDeclsOfIface`.
//!
//! The package's bodies are not built: the declarations are resolved against the symbol table of a check that imported
//! the package (the build's own check of one of its packages), in the package's own scope.
package Lyric.Tir.Build

import Std.Core
import Std.Collections
import Lyric.Symbols
import Lyric.Parser
import Lyric.TypeChecker
import Lyric.Tir

/// The signature of a top-level function.  A generic one's parameters are `TParam`s of the function itself.
pub record DepFuncSig {
  name: String
  params: List[Ty]
  ret: Ty
  isGeneric: Bool = false
}

/// The parameter types of a method of an `impl` block, the receiver left out.  The impl's type parameters are
/// `TParam(owner, i)`, `i` being the position of the parameter among the target's type arguments.
pub record DepImplSig {
  target: String
  name: String
  params: List[Ty]
  owner: SymbolId
  varCount: Int
}

/// A declaration whose types did not convert: its key (`name/arity` for a function, `name` for a type) and the first
/// reason.
pub record DroppedDecl {
  key: String
  why: String
}

/// The declarations of a dependency package, each list in declaration order.
pub record DependencyDecls {
  types: List[TTypeDecl]
  externFuncs: List[TExternFuncDecl]
  funcs: List[DepFuncSig]
  impls: List[DepImplSig]
  /// The declarations left out, and why.
  dropped: List[DroppedDecl] = newList()
}

/// The declarations of the package `pkg`, whose items are `items` and whose imports are `imports`, resolved in `tbl`.  A
/// declaration with a type that does not convert is left out, so a reference to it is reported as missing.
pub func buildDependencyDecls(
  tbl: in SymbolTable, pkg: in String, imports: in List[String], items: in List[Item]
): DependencyDecls {
  val res = DependencyDecls(types = newList(), externFuncs = newList(), funcs = newList(), impls = newList())
  val seen: Map[Int, Bool] = newMap()
  val savedScope = symTableScopePkg(tbl)
  val savedImports: List[String] = newList()
  for imp in tbl.scopeImports {
    savedImports.add(imp)
  }
  val savedFile = symTableCurrentFile(tbl)
  symTableSetScope(tbl, pkg, imports)
  for it in items {
    // No file of the checked package: a dependency's spans index its own files, and its names resolve by its imports.
    symTableEnterFile(tbl, -1)
    val errs: List[String] = newList()
    match it.kind {
      case IExternFunc(decl) -> {
        val d = buildExternFuncDecl(tbl, pkg, it, decl, errs)
        if errs.count == 0 {
          res.externFuncs.add(d)
        }
      }
      case IFunc(decl) -> {
        val isGeneric = isSome(decl.generics)
        var ds = newDeclScope(tbl, None, errs)
        if isGeneric {
          val owner = internDefPath(tbl.interner, memberDefPath(topDefPath(pkg, decl.name), "generic"))
          ds = newDeclScope(tbl, Some(value = owner), errs)
          bindDeclParams(ds, "fn", owner, extractGenericNames(decl.generics))
        }
        val params: List[Ty] = newList()
        for p in decl.params {
          params.add(declTy(ds, p.ty))
        }
        val ret = declRetTy(ds, decl.ret)
        if errs.count == 0 {
          res.funcs.add(DepFuncSig(name = decl.name, params = params, ret = ret, isGeneric = isGeneric))
        } else {
          noteDropped(res.dropped, decl.name + "/" + toString(decl.params.count), errs)
        }
      }
      case IImpl(decl) -> buildImplSigs(tbl, pkg, decl, res.impls)
      case _ -> match buildTypeDecl(tbl, pkg, it, errs) {
        case Some(d) -> if errs.count != 0 {
          noteDropped(res.dropped, d.name, errs)
        } else if not seen.containsKey(d.sym.id) {
          seen.add(d.sym.id, true)
          res.types.add(d)
        }
        case None -> ()
      }
    }
  }
  symTableSetScope(tbl, savedScope, savedImports)
  symTableEnterFile(tbl, savedFile)
  res
}

func noteDropped(into: in List[DroppedDecl], key: in String, errs: in List[String]): Unit {
  if errs.count > 0 {
    into.add(DroppedDecl(key = key, why = errs[0]))
  }
}

/// The simple name of an `impl` block's target and the names of its type arguments, in order.
func implTargetShape(te: in TypeExpr, args: in List[String]): String {
  match te.kind {
    case TRef(path) -> path.segments[path.segments.count - 1]
    case TGenericApp(head, targs) -> {
      for a in targs {
        match a {
          case TAType(t) -> match t.kind { case TRef(p) -> args.add(p.segments[p.segments.count - 1]); case _ -> () }
          case TAValue(_) -> ()
        }
      }
      head.segments[head.segments.count - 1]
    }
    case _ -> ""
  }
}

func buildImplSigs(tbl: in SymbolTable, pkg: in String, decl: in ImplDecl, into: in List[DepImplSig]): Unit {
  val names: List[String] = newList()
  val target = implTargetShape(decl.target, names)
  if target == "" {
    return
  }
  val owner = internDefPath(tbl.interner, memberDefPath(topDefPath(pkg, target), "impl"))
  for m in decl.members {
    match m {
      case IMplFunc(fn) -> {
        val errs: List[String] = newList()
        val ds = newDeclScope(tbl, Some(value = owner), errs)
        bindDeclParams(ds, "impl", owner, names)
        val params: List[Ty] = newList()
        var i = 0
        while i < fn.params.count {
          if not (i == 0 and fn.params[i].name == "self") {
            params.add(declTy(ds, fn.params[i].ty))
          }
          i = i + 1
        }
        if errs.count == 0 {
          into.add(DepImplSig(target = target, name = fn.name, params = params, owner = owner, varCount = names.count))
        }
      }
      case IMplAssoc(_) -> ()
    }
  }
}
