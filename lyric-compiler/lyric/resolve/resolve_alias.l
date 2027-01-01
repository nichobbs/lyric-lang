//! resolve_alias.l - the `alias X = T` targets a file sees (docs/70 §4.4, #8752).
//!
//! `aliasTargetsFor` replaces the backends' own alias scans
//! (`aliasTargetsInProject`, `BareFuncRef.collectFuncAliasTargets`):
//! one table per file, from the declaration table, so the answer follows what the
//! file's imports reach.  A target is returned as the consuming file can read
//! it: `alias Pick = T.Seed` under `import A.Two as T` gives the target
//! `A.Two.Seed`, never the first `Seed` any package declares, and a type the
//! consumer does not see by the bare name is spelled with its package.
package Lyric.Resolve

import Std.Core
import Std.Collections
import Lyric.Lexer
import Lyric.Parser
import Lyric.Symbols

func splitPackage(pkg: in String): List[String] {
  val parts: List[String] = newList()
  var start = 0
  var i = 0
  while i < pkg.length {
    if pkg.substring(i, 1) == "." {
      parts.add(pkg.substring(start, i - start))
      start = i + 1
    }
    i = i + 1
  }
  parts.add(pkg.substring(start, pkg.length - start))
  parts
}

// `path` with a leading rename spelled out: the head of `T.Seed` under
// `import A.Two as T`, or a bare name an `import A.Two.{Seed as S}` renames.
// `None` when the scope renames nothing in it.
func qualifyPathIn(fsc: in FileScope, path: in ModulePath): Option[ModulePath] {
  if path.segments.count == 0 {
    return None
  }
  if path.segments.count >= 2 {
    match mapGet(fsc.aliases, path.segments[0]) {
      case Some(pkg) -> {
        val segs = splitPackage(pkg)
        var i = 1
        while i < path.segments.count {
          segs.add(path.segments[i])
          i = i + 1
        }
        return Some(value = ModulePath(segments = segs, span = path.span))
      }
      case None -> return None
    }
  }
  match mapGet(fsc.names, path.segments[0]) {
    case Some(bs) -> {
      if bs.count == 1 and bs[0].renamed and bs[0].pkg != "extern" {
        val segs = splitPackage(bs[0].pkg)
        segs.add(bs[0].origName)
        return Some(value = ModulePath(segments = segs, span = path.span))
      }
      None
    }
    case None -> None
  }
}

// How a target written in the `scopes` of the declaring package is spelled for
// `consumer`, the file that uses the alias.
record TargetSpelling {
  tbl: DeclTable
  scopes: List[FileScope]
  consumer: FileScope
  // The alias's own type parameters, which name no declaration.
  params: List[String]
}

// The spelling of a non-generic alias's target, written in `pkg`'s scope and read from `fsc`.
func declaringSpelling(ctx: in ResolverContext, fsc: in FileScope, pkg: in String): TargetSpelling {
  val noParams: List[String] = newList()
  TargetSpelling(tbl = ctx.tbl, scopes = declaringScopes(ctx, fsc, pkg), consumer = fsc, params = noParams)
}

func qualifyPath(sp: in TargetSpelling, path: in ModulePath): ModulePath {
  // A generic alias's own parameter is bound by the alias, not by any scope: never qualify it.
  if path.segments.count == 1 and sp.params.contains(path.segments[0]) {
    return path
  }
  for fsc in sp.scopes {
    match qualifyPathIn(fsc, path) {
      case Some(q) -> return q
      case None -> ()
    }
  }
  spellForConsumer(sp, path)
}

func resolvedTypeId(tbl: in DeclTable, fsc: in FileScope, name: in String): Option[SymbolId] {
  match resolveBare(tbl, fsc, name, UseType) {
    case RSymbol(id) -> Some(value = id)
    case _ -> None
  }
}

// A bare type name of the declaring package's scope, qualified with its
// package when the consumer's own scope reads the name as something else, or
// not at all (`import P.{Apply}` brings the alias, not the types it names).
func spellForConsumer(sp: in TargetSpelling, path: in ModulePath): ModulePath {
  if path.segments.count != 1 {
    return path
  }
  val name = path.segments[0]
  for fsc in sp.scopes {
    match resolvedTypeId(sp.tbl, fsc, name) {
      case Some(id) -> {
        match resolvedTypeId(sp.tbl, sp.consumer, name) {
          case Some(seen) -> {
            if seen.id == id.id {
              return path
            }
          }
          case None -> ()
        }
        match declOfId(sp.tbl, id) {
          case Some(d) -> {
            if d.pkg == "extern" {
              return path
            }
            val segs = splitPackage(d.pkg)
            segs.add(d.name)
            return ModulePath(segments = segs, span = path.span)
          }
          case None -> return path
        }
      }
      case None -> ()
    }
  }
  // Not a type of any declaring scope: a built-in or a type parameter, spelled as written.
  path
}

func qualifyTypeArg(sp: in TargetSpelling, a: in TypeArg): TypeArg {
  match a {
    case TAType(ty) -> TAType(ty = qualifyTypeExpr(sp, ty))
    case TAValue(_) -> a
  }
}

func qualifyTypes(sp: in TargetSpelling, xs: in List[TypeExpr]): List[TypeExpr] {
  val res: List[TypeExpr] = newList()
  for x in xs {
    res.add(qualifyTypeExpr(sp, x))
  }
  res
}

func qualifyTypeExpr(sp: in TargetSpelling, te: in TypeExpr): TypeExpr {
  val kind = match te.kind {
    case TRef(path) -> TRef(path = qualifyPath(sp, path))
    case TGenericApp(head, args) -> {
      val qargs: List[TypeArg] = newList()
      for a in args {
        qargs.add(qualifyTypeArg(sp, a))
      }
      TGenericApp(head = qualifyPath(sp, head), args = qargs)
    }
    case TArray(size, element) -> TArray(
      size = qualifyTypeArg(sp, size),
      element = qualifyTypeExpr(sp, element)
    )
    case TSlice(element) -> TSlice(element = qualifyTypeExpr(sp, element))
    case TRefined(underlying, range) -> TRefined(underlying = qualifyPath(sp, underlying), range = range)
    case TTuple(types) -> TTuple(types = qualifyTypes(sp, types))
    case TNullable(inner) -> TNullable(inner = qualifyTypeExpr(sp, inner))
    case TFunction(parameters, retTy) -> TFunction(
      parameters = qualifyTypes(sp, parameters),
      retTy = qualifyTypeExpr(sp, retTy)
    )
    case TParen(inner) -> TParen(inner = qualifyTypeExpr(sp, inner))
    case other -> other
  }
  TypeExpr(kind = kind, span = te.span)
}

// The scopes an alias target of package `pkg` resolves in: the consuming file's
// first, then the package's other files, for the checked package; the
// dependency's own scope for a dependency.
func declaringScopes(ctx: in ResolverContext, fsc: in FileScope, pkg: in String): List[FileScope] {
  val scopes: List[FileScope] = newList()
  if pkg == fsc.pkg {
    scopes.add(fsc)
    for s in ctx.scopes {
      scopes.add(s)
    }
  } else {
    match mapGet(ctx.depScopes, pkg) {
      case Some(s) -> scopes.add(s)
      case None -> ()
    }
  }
  scopes
}

func reachesAliasPackage(fsc: in FileScope, pkg: in String): Bool {
  fsc.directPkgs.containsKey(pkg) or fsc.whole.containsKey(pkg)
}

/// The `alias X = T` targets `fsc` can use, by the name the file spells: its
/// package's own aliases first, then the `pub` aliases of every package it
/// imports (whole, selectively, renamed or through a re-export), the first of a
/// name winning.  A parameterized alias, and one whose target is a type of its
/// own name, has no target here.
pub func aliasTargetsFor(ctx: in ResolverContext, fsc: in FileScope): Map[String, TypeExpr] {
  val targets: Map[String, TypeExpr] = newMap()
  var pass = 0
  while pass < 2 {
    for d in ctx.tbl.decls {
      match d.aliasTarget {
        case Some(target) -> {
          val own = d.pkg == fsc.pkg
          if (pass == 0) == own and (own or declCrossPackageVisible(d)) {
            val sp = declaringSpelling(ctx, fsc, d.pkg)
            if own or reachesAliasPackage(fsc, d.pkg) {
              if not targets.containsKey(d.name) {
                targets.add(d.name, qualifyTypeExpr(sp, target))
              }
            }
            if not own {
              for entry in mapKeys(fsc.names) {
                match mapGet(fsc.names, entry) {
                  case Some(bs) -> {
                    for b in bs {
                      if b.renamed and b.pkg == d.pkg and b.origName == d.name and not targets.containsKey(b.local) {
                        targets.add(b.local, qualifyTypeExpr(sp, target))
                      }
                    }
                  }
                  case None -> ()
                }
              }
            }
          }
        }
        case None -> ()
      }
    }
    pass = pass + 1
  }
  targets
}

/// The target of the alias `name` that package `pkg` declares, as `fsc` can read
/// it, or `None` when `pkg` declares no such alias `fsc` may name.  A reference
/// written with its package (`P.Name`) means that package's alias, which the bare
/// name keys of `aliasTargetsFor` cannot tell apart from another package's.
pub func qualifiedAliasTarget(
  ctx: in ResolverContext, fsc: in FileScope, pkg: in String, name: in String
): Option[TypeExpr] {
  for d in ctx.tbl.decls {
    if d.pkg == pkg and d.name == name {
      match d.aliasTarget {
        case Some(target) -> if pkg == fsc.pkg or declCrossPackageVisible(d) {
          val sp = declaringSpelling(ctx, fsc, pkg)
          return Some(value = qualifyTypeExpr(sp, target))
        }
        case None -> ()
      }
    }
  }
  None
}

/// The right-hand side `target` of a generic alias with parameters `params` that package `pkg` declares, spelled for
/// `fsc`: a name its imports would read otherwise, or not at all, is qualified with its package (#10516).
pub func spelledGenericAliasTarget(
  ctx: in ResolverContext,
  fsc: in FileScope,
  pkg: in String,
  params: in List[String],
  target: in TypeExpr,
): TypeExpr {
  val sp = TargetSpelling(tbl = ctx.tbl, scopes = declaringScopes(ctx, fsc, pkg), consumer = fsc, params = params)
  qualifyTypeExpr(sp, target)
}

/// The alias targets the files of `file`'s package can use in a project build
/// of `projectFiles` (#8752): its own aliases, then the `pub` aliases of the
/// project packages its imports reach, its own winning a name both declare.
/// A package is rewritten as one unit, so the files' tables merge, the first
/// file's winning a name.
pub func aliasTargetsInProject(file: in SourceFile, projectFiles: in List[SourceFile]): Map[String, TypeExpr] {
  val own = modulePathJoin(file.packageDecl.path.segments)
  val deps: List[DepPackage] = newList()
  for other in projectFiles {
    val name = modulePathJoin(other.packageDecl.path.segments)
    if name != own {
      deps.add(
        DepPackage(name = name, items = other.items, reexports = reexportsOf(other.imports), imports = other.imports)
      )
    }
  }
  aliasTargetsOfDeps(file, deps)
}

/// `aliasTargetsInProject` over the packages `deps` describe.
pub func aliasTargetsOfDeps(file: in SourceFile, deps: in List[DepPackage]): Map[String, TypeExpr] {
  val ctx = buildResolverContext(deps, file, newDefPathInterner())
  val merged: Map[String, TypeExpr] = newMap()
  for fsc in ctx.scopes {
    val perFile = aliasTargetsFor(ctx, fsc)
    for k in mapKeys(perFile) {
      if not merged.containsKey(k) {
        match mapGet(perFile, k) {
          case Some(v) -> merged.add(k, v)
          case None -> ()
        }
      }
    }
  }
  merged
}

// Whether `segs` already begins with the whole path of an imported package of
// two or more segments.  Such a reference is qualified already: its first
// segment is not the tail or alias of some other import (`Testing.C.x` with
// `import Std.Testing` in scope names `Testing.C`).
pub func startsWithImportedPackage(fsc: in FileScope, segs: in List[String]): Bool {
  var prefix = segs[0]
  var i = 1
  while i < segs.count {
    prefix = prefix + "." + segs[i]
    if fsc.directPkgs.containsKey(prefix) {
      return true
    }
    i = i + 1
  }
  false
}

/// The package `segs` names as a whole qualifier (an alias, a bare import's last segment or a full path the
/// file imports), or `None`: `A.f` and `P.Q.f` are then the one qualified name of `f`.  A head that also
/// names an imported type (`import Ui.Session` beside `import Ui.Session.{Session}`) is the package here.
pub func qualifierPackage(fsc: in FileScope, segs: in List[String]): Option[List[String]] {
  if segs.count == 0 {
    return None
  }
  var joined = segs[0]
  var i = 1
  while i < segs.count {
    joined = joined + "." + segs[i]
    i = i + 1
  }
  match mapGet(fsc.heads, joined) {
    case Some(pkg) -> Some(value = splitPackage(pkg))
    case None -> None
  }
}

/// Whether package `pkg` declares a module-level value, `config` or `wire` called `name`.  Such a name hides an
/// import head of the same spelling (#6312, #6327).
pub func declaresModuleValue(tbl: in DeclTable, pkg: in String, name: in String): Bool {
  match mapGet(tbl.byName, name) {
    case None -> false
    case Some(ixs) -> {
      for ix in ixs {
        val d = tbl.decls[ix]
        if d.pkg == pkg {
          match d.kind {
            case SKVal -> return true
            case SKConst -> return true
            case SKConfig -> return true
            case SKWire -> return true
            case _ -> ()
          }
        }
      }
      false
    }
  }
}

// Whether `bs` are the bindings of one renamed item (`import P.{f as g}`): one
// for `P` and one for each package `P` re-exports the name from.  The first is
// `P`'s, whose qualified name reaches the declaration through the re-exports.
func namesOneRename(bs: in List[NameBinding]): Bool {
  if bs.count == 0 or not bs[0].renamed or bs[0].pkg == "extern" {
    return false
  }
  for b in bs {
    if not b.renamed or b.via != bs[0].via or b.origName != bs[0].origName {
      return false
    }
  }
  true
}

/// `segs` with a leading import head (`import P as A`, `A.x`; `import L.Geo`,
/// `Geo.x`) or renamed selective import (`import P.{x as y}`, `y` or `y.z`) of `fsc` replaced by
/// the package path it names, or `None` when the head is neither.
pub func expandImportHead(fsc: in FileScope, segs: in List[String]): Option[List[String]] {
  if segs.count == 0 or startsWithImportedPackage(fsc, segs) {
    return None
  }
  if segs.count >= 2 {
    match mapGet(fsc.heads, segs[0]) {
      // A head that already spells its package (a bare `import Mq`, or a
      // dotted path the checker collapsed into one segment) is not an
      // alias: the reference stays as written.
      case Some(pkg) -> if pkg != segs[0] and not fsc.names.containsKey(segs[0]) {
        val full = splitPackage(pkg)
        var i = 1
        while i < segs.count {
          full.add(segs[i])
          i = i + 1
        }
        return Some(value = full)
      }
      case None -> ()
    }
  }
  match mapGet(fsc.names, segs[0]) {
    case Some(bs) -> if namesOneRename(bs) {
      val full = splitPackage(bs[0].pkg)
      full.add(bs[0].origName)
      var i = 1
      while i < segs.count {
        full.add(segs[i])
        i = i + 1
      }
      Some(value = full)
    } else {
      None
    }
    case None -> None
  }
}

/// `file` with each `config` field typed by an alias retyped as what the alias stands for, its range included (`alias
/// Level = Int range 1 ..= 9`), so that a config block's allowed types, its range checks and the reader each backend
/// writes for a field go by the type itself.  `deps` supply the `pub` aliases of the packages `file` imports.  A field
/// that writes its own range over an alias of a range keeps its written type.
pub func expandConfigFieldAliases(file: in SourceFile, deps: in List[DepPackage]): SourceFile {
  var hasConfig = false
  for it in file.items {
    match it.kind {
      case IConfig(_) -> hasConfig = true
      case _ -> ()
    }
  }
  if not hasConfig {
    return file
  }
  val ctx = buildResolverContext(deps, file, newDefPathInterner())
  val items: List[Item] = newList()
  for it in file.items {
    match it.kind {
      case IConfig(decl) -> {
        val fields: List[ConfigField] = newList()
        for cf in decl.fields {
          fields.add(cf.copy(ty = configFieldAliasExpanded(ctx, cf.ty)))
        }
        items.add(it.copy(kind = IConfig(decl = decl.copy(fields = fields))))
      }
      case _ -> items.add(it)
    }
  }
  file.copy(items = items)
}

func configFieldAliasExpanded(ctx: in ResolverContext, te: in TypeExpr): TypeExpr {
  val fsc = scopeOfFile(ctx, te.span.startPos.fileId)
  match te.kind {
    case TRef(path) -> match aliasedType(ctx, fsc, path.segments) {
      case Some(target) -> TypeExpr(kind = target.kind, span = te.span)
      case None -> te
    }
    case TRefined(path, range) -> match aliasedType(ctx, fsc, path.segments) {
      case Some(target) -> match target.kind {
        case TRef(basePath) -> TypeExpr(
          kind = TRefined(
            underlying = basePath,
            range = range
          ),
          span = te.span
        )
        case _ -> te
      }
      case None -> te
    }
    case _ -> te
  }
}

/// The type the alias path `segs`, written in the file of `fsc`, stands for, following a chain of aliases each in the
/// scope of its declaring package: a plain named type or a range over one; `None` when `segs` names no alias or the
/// chain ends in something else.  The type is spelled as the last alias of the chain
/// writes it, which suffices for a config field's primitive types; a caller that took a package's own types would have
/// to qualify it.
func aliasedType(ctx: in ResolverContext, fsc: in FileScope, segs: in List[String]): Option[TypeExpr] {
  var inFile = fsc
  var cur = segs
  var found: Option[TypeExpr] = None
  var steps = 0
  while steps < 32 {
    val r = resolvePath(ctx.tbl, inFile, cur, UseType)
    if r.consumed != cur.count {
      return found
    }
    val id = match r.res { case RSymbol(i) -> i; case _ -> return found }
    val d = match declOfId(ctx.tbl, id) { case Some(x) -> x; case None -> return found }
    match d.aliasTarget {
      case Some(te) -> {
        if d.pkg != inFile.pkg {
          inFile = unwrapOr(mapGet(ctx.depScopes, d.pkg), inFile)
        }
        match te.kind {
          case TRef(path) -> {
            found = Some(value = te)
            cur = path.segments
          }
          case TRefined(path, range) -> return Some(
            value = match aliasedType(ctx, inFile, path.segments) {
              case Some(base) -> match base.kind {
                case TRef(basePath) -> TypeExpr(
                  kind = TRefined(underlying = basePath, range = range),
                  span = te.span
                )
                case _ -> te
              }
              case None -> te
            }
          )
          case _ -> return None
        }
      }
      case None -> return found
    }
    steps = steps + 1
  }
  None
}
