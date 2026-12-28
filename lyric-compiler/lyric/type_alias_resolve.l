//! lyric/type_alias_resolve.l — Lyric.TypeAliasResolve: resolves
//! `alias X = RHS` references to their underlying `TypeExpr` before codegen
//! (#6404), for the backends that still build headers from AST type
//! expressions.
//!
//! The walk itself is `Lyric.TypeRewrite`; this package builds its alias map.
//! `alias` is transparent, so every annotation position behaves as if the
//! target were written there.  A cycle is left unresolved for the type checker
//! to report (#6410).
//!
//! A bridge runs this per file or per package.  `projectAliasTargets` adds the
//! `pub` aliases of imported project packages; aliases of restored and stdlib
//! packages reach the backends through their own registries.
package Lyric.TypeAliasResolve

import Std.Core
import Std.Collections
import Lyric.Parser
import Lyric.Resolve
import Lyric.TypeRewrite

pub func resolveTypeExpr(
  aliasTargets: in Map[String, TypeExpr], genericNames: in List[String], te: in TypeExpr
): TypeExpr {
  rewriteTypeExpr(aliasRewrite(aliasTargets), genericNames, te)
}

pub func resolveItem(aliasTargets: in Map[String, TypeExpr], it: in Item): Item {
  rewriteItem(aliasRewrite(aliasTargets), it)
}

/// `file` with every reference to an alias of `aliasTargets` (built by
/// `Lyric.BareFuncRef.collectFuncAliasTargets` or `projectAliasTargets`)
/// replaced by its target.
pub func resolveAliasesInFile(aliasTargets: in Map[String, TypeExpr], file: in SourceFile): SourceFile {
  rewriteTypesInFile(aliasRewrite(aliasTargets), file)
}

/// The alias targets of `file` for `resolveAliasesInFile` in a project build
/// (`Lyric.Resolve.aliasTargetsInProject`).
pub func projectAliasTargets(file: in SourceFile, projectFiles: in List[SourceFile]): Map[String, TypeExpr] {
  aliasTargetsInProject(file, projectFiles)
}
