//! resolve_driver.l - assembling a resolver context (docs/70 §4.4, D313).
//!
//! The context is what the resolver reads for one package: the declarations of
//! the package and of every dependency it can name, and one import fsc per
//! file of the package.
package Lyric.Resolve

import Std.Core
import Std.Collections
import Lyric.Lexer
import Lyric.Parser
import Lyric.Symbols

/// A loaded dependency: its declarations as items (parsed source, or items
/// synthesised from its interface) and the packages it re-exports.
pub record DepPackage {
  name: String
  items: List[Item]
  reexports: List[String]
  /// The package's own imports as declared: they give its signatures a scope
  /// (docs/70 §4.3), like a file of the checked package.
  imports: List[ImportDecl] = newList()
}

/// Everything the resolver reads for the package `pkg`.
pub record ResolverContext {
  tbl: DeclTable
  pkg: String
  scopes: List[FileScope]
  /// A dependency's scope, by package name: what its signatures resolve in.
  depScopes: Map[String, FileScope] = newMap()
  /// `scopes` holds the package's own files first, then the splice files
  /// (`SourceFile.spliceFiles`); this counts the former.
  ownFiles: Int = 0
}

func isWholeImport(imp: in ImportDecl): Bool {
  match imp.selector {
    case Some(_) -> false
    case None -> match imp.asAlias { case Some(_) -> false; case None -> true }
  }
}

// An import's identity for comparing two lists of imports: its form and text.
func importKey(imp: in ImportDecl): String {
  var key = modulePathJoin(imp.path.segments)
  if imp.isExtern {
    key = "extern " + key
  }
  if imp.isPubUse {
    key = "pub " + key
  }
  match imp.asAlias {
    case Some(a) -> {
      key = key + " as " + a
    }
    case None -> ()
  }
  match imp.selector {
    case Some(sel) -> {
      val items: List[ImportItem] = match sel {
        case ISGroup(g) -> g
        case ISSingle(one) -> {
          val l: List[ImportItem] = newList()
          l.add(one)
          l
        }
      }
      for it in items {
        key = key + "|" + it.name
        match it.asAlias {
          case Some(a) -> {
            key = key + " as " + a
          }
          case None -> ()
        }
      }
    }
    case None -> ()
  }
  key
}

/// The packages `imports` re-exports whole (`pub use P`).
pub func reexportsOf(imports: in List[ImportDecl]): List[String] {
  val acc: List[String] = newList()
  for imp in imports {
    if imp.isPubUse and not imp.isExtern and isWholeImport(imp) {
      val name = modulePathJoin(imp.path.segments)
      if not acc.contains(name) {
        acc.add(name)
      }
    }
  }
  acc
}

/// The packages `imports` imports, in any form, `import extern` excluded.
pub func importedPackagesOf(imports: in List[ImportDecl]): List[String] {
  val acc: List[String] = newList()
  for imp in imports {
    if not imp.isExtern {
      val name = modulePathJoin(imp.path.segments)
      if not acc.contains(name) {
        acc.add(name)
      }
    }
  }
  acc
}

/// The packages `imports` imports whole (no selector, no alias).
pub func wholeImportedPackagesOf(imports: in List[ImportDecl]): List[String] {
  val acc: List[String] = newList()
  for imp in imports {
    if not imp.isExtern and isWholeImport(imp) {
      val name = modulePathJoin(imp.path.segments)
      if not acc.contains(name) {
        acc.add(name)
      }
    }
  }
  acc
}

/// `<package>::<name>` for each name `imports` imports selectively without a rename: a renamed item (`P.{f as g}`)
/// exposes no name of `P` bare (#7564).
pub func selectedImportedNamesOf(imports: in List[ImportDecl]): List[String] {
  val acc: List[String] = newList()
  for imp in imports {
    if not imp.isExtern {
      match imp.selector {
        case Some(sel) -> {
          val items: List[ImportItem] = match sel {
            case ISGroup(group) -> group
            case ISSingle(one) -> {
              val single: List[ImportItem] = newList()
              single.add(one)
              single
            }
          }
          for item in items {
            match item.asAlias {
              case Some(_) -> ()
              case None -> {
                val entry = modulePathJoin(imp.path.segments) + "::" + item.name
                if not acc.contains(entry) {
                  acc.add(entry)
                }
              }
            }
          }
        }
        case None -> ()
      }
    }
  }
  acc
}

/// The imports each file of `file` brings into scope, by file id: the file's
/// own, plus the ones a pass added to the package that no file's header holds
/// (the plugin expansion's; they serve the declarations the pass synthesised, so
/// every file carries them, as the checker judges a synthesised item by the
/// union of the files' imports).  Empty for a package of one unnumbered file.
pub func perFileImports(file: in SourceFile): List[List[ImportDecl]] {
  val res: List[List[ImportDecl]] = newList()
  if file.files.count == 0 {
    return res
  }
  val headerKeys: Map[String, Bool] = newMap()
  for h in file.files {
    for imp in h.imports {
      headerKeys.add(importKey(imp), true)
    }
  }
  val added: List[ImportDecl] = newList()
  for imp in file.imports {
    if not headerKeys.containsKey(importKey(imp)) {
      added.add(imp)
    }
  }
  for h in file.files {
    val all: List[ImportDecl] = newList()
    for imp in h.imports {
      all.add(imp)
    }
    for imp in added {
      all.add(imp)
    }
    res.add(all)
  }
  res
}

/// Build the context for `file`, a package assembled from its files
/// (docs/70 §4.1), against `deps`.  A dependency with the package's own name
/// is dropped: a package is not its own import (D306).
pub func buildResolverContext(
  deps: in List[DepPackage], file: in SourceFile, interner: in DefPathInterner
): ResolverContext {
  val pkg = modulePathJoin(file.packageDecl.path.segments)
  val tbl = newDeclTable(interner)
  for d in deps {
    if d.name != pkg {
      registerPackage(tbl, d.name, d.reexports)
    }
  }
  registerPackage(tbl, pkg, reexportsOf(file.imports))
  for d in deps {
    if d.name != pkg {
      registerItems(tbl, d.name, d.items)
    }
  }
  registerItems(tbl, pkg, file.items)
  val depScopes: Map[String, FileScope] = newMap()
  for d in deps {
    if d.name != pkg {
      if depScopes.containsKey(d.name) {
        depScopes.remove(d.name)
      }
      depScopes.add(d.name, buildFileScope(tbl, d.name, 0, "", d.imports))
    }
  }
  // What a weave added for linking names nothing in the package's own files.
  val written = file.copy(imports = writtenImports(file))
  val scopes: List[FileScope] = newList()
  if file.files.count == 0 {
    scopes.add(buildFileScope(tbl, pkg, 0, "", written.imports))
  } else {
    val per = perFileImports(written)
    var i = 0
    while i < file.files.count {
      scopes.add(buildFileScope(tbl, pkg, i, file.files[i].path, per[i]))
      i = i + 1
    }
  }
  val ownFiles = scopes.count
  // A splice file sees what the package sees, plus its template's imports.
  val base = spliceFileBase(file)
  var k = 0
  while k < file.spliceFiles.count {
    val all: List[ImportDecl] = newList()
    for imp in written.imports {
      all.add(imp)
    }
    for imp in file.spliceFiles[k].imports {
      all.add(imp)
    }
    scopes.add(buildFileScope(tbl, pkg, base + k, file.spliceFiles[k].path, all))
    k = k + 1
  }
  ResolverContext(tbl = tbl, pkg = pkg, scopes = scopes, depScopes = depScopes, ownFiles = ownFiles)
}

// `file.imports` without the link-only ones.
func writtenImports(file: in SourceFile): List[ImportDecl] {
  if file.linkImports.count == 0 {
    return file.imports
  }
  val link: Map[String, Bool] = newMap()
  for imp in file.linkImports {
    link.add(importKey(imp), true)
  }
  val res: List[ImportDecl] = newList()
  for imp in file.imports {
    if not link.containsKey(importKey(imp)) {
      res.add(imp)
    }
  }
  res
}

/// The fsc of the file `fileId` of the package; the first file's when the
/// id names none (a synthesised node carries no file).
pub func scopeOfFile(ctx: in ResolverContext, fileId: in Int): FileScope {
  if fileId >= 0 and fileId < ctx.scopes.count {
    ctx.scopes[fileId]
  } else {
    ctx.scopes[0]
  }
}
