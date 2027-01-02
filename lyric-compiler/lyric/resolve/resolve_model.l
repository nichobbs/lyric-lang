//! resolve_model.l - Lyric.Resolve data model (docs/70 §4.3-§4.4, D313).
//!
//! The resolver binds every name occurrence of a package, per file, to a
//! declaration identified by `SymbolId`.  This file holds what it produces
//! and what it reads: the declaration table (every declaration of every loaded
//! package, each with its DefPath), a file's import fsc, and the outcome of
//! one lookup.
package Lyric.Resolve

import Std.Core
import Std.Collections
import Lyric.Lexer
import Lyric.Parser
import Lyric.Symbols

/// How far a declaration is visible: `pub` and `internal` cross a package
/// boundary, an undecorated one does not.
pub union DeclVis {
  case DVPrivate
  case DVInternal
  case DVPublic
}

/// What a declaration is.  A member of a type (a union or enum case) names its
/// owner in `Decl.parent`.
pub union SymKind {
  case SKFunc
  case SKMethod
  case SKVal
  case SKConst
  case SKRecord
  case SKExposedRecord
  case SKUnion
  case SKEnum
  case SKOpaque
  case SKProtected
  case SKDistinct
  case SKAlias
  case SKInterface
  case SKExternType
  case SKWire
  case SKScopeKind
  case SKConfig
  case SKAspect
  case SKUnionCase
  case SKEnumCase
  case SKTest
}

/// A type declaration (the kinds a type position may name).
pub func symKindIsType(k: in SymKind): Bool {
  match k {
    case SKRecord -> true
    case SKExposedRecord -> true
    case SKUnion -> true
    case SKEnum -> true
    case SKOpaque -> true
    case SKProtected -> true
    case SKDistinct -> true
    case SKAlias -> true
    case SKInterface -> true
    case SKExternType -> true
    case _ -> false
  }
}

pub func symKindIsExternType(k: in SymKind): Bool {
  match k {
    case SKExternType -> true
    case _ -> false
  }
}

pub func symKindIsFunc(k: in SymKind): Bool {
  match k {
    case SKFunc -> true
    case _ -> false
  }
}

pub func symKindIsCase(k: in SymKind): Bool {
  match k {
    case SKUnionCase -> true
    case SKEnumCase -> true
    case _ -> false
  }
}

/// One declaration.  `bare` is true when a bare name can mean it: a top-level
/// declaration or a union/enum case.  A method, whose DefPath nests under its
/// type's, is reached through its receiver and is not indexed by name.
pub record Decl {
  id: SymbolId
  path: DefPath
  name: String
  kind: SymKind
  vis: DeclVis
  pkg: String
  parent: Option[SymbolId]
  bare: Bool
  span: Span
  /// For `SKAlias`: the aliased type, as written.  `None` for a parameterized
  /// alias and for one whose target is a type of its own name (the stdlib's
  /// `pub alias Random = <extern Random>`), which no pass substitutes.
  aliasTarget: Option[TypeExpr] = None
}

/// What the resolver knows of a package other than its declarations: what it
/// re-exports, which a whole import of it reaches (D311).  An entry is a
/// package (`pub use P`, D309) or one name of a package (`P::name`, from
/// `pub use P.{name}`, D1686).
pub record PackageInfo {
  name: String
  reexports: List[String]
}

/// Every declaration of every loaded package, and the interner that gives each
/// its `SymbolId`.  Lookups go through a `FileScope` (`resolveBare`,
/// `resolveQualified`); the table has no "find any declaration named x" entry
/// point, so no pass can reach a declaration the file cannot see (§4.4).
pub record DeclTable {
  interner: DefPathInterner
  decls: List[Decl]
  byName: Map[String, List[Int]]
  byId: Map[String, Int]
  /// `<id>|<package>|<name>` -> the newest registration of that declaration: an
  /// extern type two packages declare under two names is one identity (D306) and
  /// two declarations.
  byDecl: Map[String, Int]
  packages: Map[String, PackageInfo]
}

pub func newDeclTable(interner: in DefPathInterner): DeclTable {
  DeclTable(
    interner = interner,
    decls = newList(),
    byName = newMap(),
    byId = newMap(),
    byDecl = newMap(),
    packages = newMap()
  )
}

/// The declaration with id `id`, newest registration, or `None`.
pub func declOfId(tbl: in DeclTable, id: in SymbolId): Option[Decl] {
  match mapGet(tbl.byId, toString(id.id)) {
    case Some(ix) -> Some(value = tbl.decls[ix])
    case None -> None
  }
}

/// The re-export closure of `pkg`: the packages it re-exports, directly or
/// through their own re-exports.  `pkg` itself is not in it.
pub func reexportClosure(tbl: in DeclTable, pkg: in String): List[String] {
  val acc: List[String] = newList()
  val queue: List[String] = newList()
  queue.add(pkg)
  var qi = 0
  while qi < queue.count {
    match mapGet(tbl.packages, queue[qi]) {
      case Some(info) -> {
        for q in info.reexports {
          if not isReexportedName(q) and q != pkg and not acc.contains(q) {
            acc.add(q)
            queue.add(q)
          }
        }
      }
      case None -> ()
    }
    qi = qi + 1
  }
  acc
}

/// Whether a re-export entry names one declaration (`P::name`) rather than a package.  A package name cannot
/// contain `::`, so the separator cannot be part of a package entry.
pub func isReexportedName(entry: in String): Bool {
  entry.contains("::")
}

/// One declaration name a package re-exports by name, and the package it was re-exported from.
pub record ReexportedName {
  pkg: String
  name: String
}

/// The names `pkg` re-exports by name (`pub use P.{n}`, D1686): its own, those of the packages it re-exports whole,
/// and, where `P` itself only re-exports `n`, the packages `n` comes from through `P`.
/// The checker walks the same chain over its own tables in `symTableNamedReexportOrigins`; change both together.
pub func reexportedNames(tbl: in DeclTable, pkg: in String): List[ReexportedName] {
  val acc: List[ReexportedName] = newList()
  val seen: Map[String, Bool] = newMap()
  val queue: List[ReexportedName] = newList()
  val homes = reexportClosure(tbl, pkg)
  homes.add(pkg)
  for home in homes {
    addReexportEntries(tbl, home, "", queue)
  }
  var qi = 0
  while qi < queue.count {
    val e = queue[qi]
    qi = qi + 1
    val key = e.pkg + "::" + e.name
    if not seen.containsKey(key) {
      seen.add(key, true)
      acc.add(e)
      // `e.pkg` may itself re-export the name it was asked for.
      val via = reexportClosure(tbl, e.pkg)
      via.add(e.pkg)
      for q in via {
        if q != e.pkg {
          queue.add(ReexportedName(pkg = q, name = e.name))
        }
        addReexportEntries(tbl, q, e.name, queue)
      }
    }
  }
  acc
}

// The `P::name` entries of `pkg`, only those for `only` when it is given.
func addReexportEntries(tbl: in DeclTable, pkg: in String, only: in String, acc: in List[ReexportedName]): Unit {
  match mapGet(tbl.packages, pkg) {
    case Some(info) -> {
      for entry in info.reexports {
        if isReexportedName(entry) {
          val at = entry.indexOf("::")
          val name = entry.substring(at + 2, entry.length - at - 2)
          if only.length == 0 or name == only {
            acc.add(ReexportedName(pkg = entry.substring(0, at), name = name))
          }
        }
      }
    }
    case None -> ()
  }
}

/// How a file sees a package: through an import of the package itself, or only
/// through the re-export of one it imports whole.  A name seen the first way
/// shadows the same name seen the second way (§4.3, #8709).
pub union Reach {
  case ReachDirect(via: String)
  case ReachReexport(via: String)
}

/// A name a file binds to a declaration of another package by name: a
/// selective import, optionally renamed (`import P.{f as g}`), or an
/// `import extern` binding.
pub record NameBinding {
  local: String
  pkg: String
  origName: String
  via: String
  renamed: Bool
  /// Bound by a whole import of a package that re-exports the name (D1686): it is reached as a re-export is, and a
  /// name imported directly shadows it.
  viaReexport: Bool = false
}

/// One file's import fsc (docs/70 §4.1, §4.3): what that file may name bare,
/// and which packages it may name qualified.
pub record FileScope {
  pkg: String
  fileId: Int
  path: String
  /// Package -> how this file's whole imports reach it (the package itself
  /// and, after it, everything it re-exports).
  whole: Map[String, Reach]
  /// Local name -> the selective or extern bindings of it.
  names: Map[String, List[NameBinding]]
  /// Selective imports as `<package>|<name>` keys, the names that make a
  /// declaration (and, for a union or enum, its cases) visible bare.
  selected: Map[String, String]
  /// Alias -> package, for `import P as A`.
  aliases: Map[String, String]
  /// Every qualified-reference head of this file's imports -> the package it
  /// names (`importHeads`): the aliases, and a bare import's last segment.
  heads: Map[String, String]
  /// Package -> the import that names it in any form, for qualified paths.
  directPkgs: Map[String, String]
}

/// What looking a name up produced.
pub union Resolution {
  /// One declaration.
  case RSymbol(id: SymbolId)
  /// An overload set: functions of one package that share a name, in
  /// registration order.
  case ROverloads(ids: List[SymbolId])
  /// The qualifier of a path is a package.
  case RPackage(pkg: String)
  /// The name is a member of a value or type, left to the checker (§4.5).
  case RDeferred
  /// No declaration: a diagnostic code and message.
  case RUnresolved(code: String, message: String)
}

/// A lookup in type position wants a type, in value position a value (a
/// function, value, constructor or case), in pattern head position a case, a
/// record or a type.
pub union NameUse {
  case UseType
  case UseValue
  case UsePatternHead
}
