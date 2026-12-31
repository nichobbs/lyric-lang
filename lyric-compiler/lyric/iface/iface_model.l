//! iface_model.l - Lyric.Iface data model (docs/70 §9.2, phase 5a).
//!
//! A package interface is the checked, resolved surface of a built package:
//! what a consumer loads into its symbol table instead of re-reading source
//! or synthesised source.  This file holds the in-memory model;
//! `iface_codec.l` and `iface_encode.l` define its canonical binary form and
//! `iface_dump.l` its text form.
//!
//! Declarations are identified by their `DefPath` (`Lyric.Symbols`, docs/70
//! §4.2), the same path the resolver gives them.  Types are `Lyric.Tir`'s `Ty`:
//! it names a declaration by `SymbolId`, which exists only within one
//! compilation, so the codec writes the DefPath key and a reader interns it
//! again (`iface_ty.l`).  A declaration carries the detail of its kind
//! (`IfDetail`).  The linkage tables of §9.5 are `Iface.linkage` (format 13).  Bodies, contracts and hidden exports
//! are in the model;  a function parameter's default value is (D460): they need the TIR builder and the
//! consumer work of docs/70 phases 3a and 5b (D321, D324).
package Lyric.Iface

import Std.Core
import Std.Collections
import Lyric.Symbols
import Lyric.Tir

/// A package's verification level (language reference §6): the file-level
/// annotation the mode checker reads.
pub union IfVerif {
  case IfRuntimeChecked
  case IfProofRequired
  case IfProofRequiredUnsafe
  case IfProofRequiredChecked
  case IfAxiom
}

/// How far a declaration is visible: `pub` and `internal` cross a package
/// boundary, an undecorated one does not.  A hidden export (docs/70 §9.4) is a private declaration a
/// carried body reaches: it is in the interface with its DefPath, and the resolver never binds a name in
/// consumer source to it.
pub union IfVis {
  case IfPrivate
  case IfInternal
  case IfPublic
  case IfHidden
}

/// What a declaration is.  A member of a type (a union or enum case, a
/// method) nests its DefPath under its type's.
pub union IfKind {
  case IfKFunc
  case IfKMethod
  case IfKVal
  case IfKConst
  case IfKRecord
  case IfKExposedRecord
  case IfKUnion
  case IfKEnum
  case IfKOpaque
  case IfKProtected
  case IfKDistinct
  case IfKAlias
  case IfKInterface
  case IfKExternType
  case IfKWire
  case IfKScope
  case IfKConfig
  case IfKAspect
  case IfKUnionCase
  case IfKEnumCase
  case IfKImpl
}

/// An interface the package was built against (§9.2): its package, version and
/// interface hash.  A dependent is rebuilt only when one of these changes.
pub record IfBuiltAgainst {
  pkg: String
  version: String
  hash: String
}

/// The header of §9.2.  `consumerAnnotations` lists the file-level
/// annotations that change how a consumer treats the package (`pure`, `io`);
/// `targets` the backends the build produced (`dotnet`, `jvm`, `native`).
pub record IfHeader {
  formatVersion: Int
  pkg: String
  builtAgainst: List[IfBuiltAgainst]
  verification: IfVerif
  consumerAnnotations: List[String]
  targets: List[String]
  /// The verifier version the package was proved with (format version 11, `lyric build --prove`, D1187), or
  /// empty when the build recorded no proofs.  A function's `IfPProven` is trusted only when this equals the
  /// reading compiler's own verifier version (D1188).
  verifier: String = ""
  /// The version of the compiler that wrote the interface (format version 14, D1558), `Lyric.Version.VERSION()`; empty for an
  /// older interface.  Every development build reports the same version, so it names a release, not a build.
  compilerBuild: String = ""
  /// The source that compiler was built from, `Lyric.Version.BUILD_ID()` (format version 14, D1558); empty when not known.
  /// A rule that trusts an interface because the same compiler wrote it treats an empty value, or one ending `-dirty`, as never
  /// equal.
  compilerBuildId: String = ""
  /// The `@cfg` features the package was built with (format version 17, D1655); empty for an older interface.
  features: List[String] = newList()
  /// The `"KEY=VALUE"` build defines it was built with (format version 17, D1655); empty for an older interface.
  defines: List[String] = newList()
  /// The `[package].version` the package was built with (format version 16, D1573), `0.0.0` when the build had none: what a
  /// consumer records in its assembly references and `builtAgainst` entries.  A format-16 interface with an empty value is
  /// malformed.
  packageVersion: String = "0.0.0"
}

/// A parameter of a function.  `hasDefault` records that a call may omit it;
/// `dflt` is the default's value as a typed TIR expression (D460), absent when the
/// declaration has none or the producer could not record the one it has.
pub record IfParam {
  name: String
  mode: TMode
  ty: Ty
  hasDefault: Bool
  dflt: Option[TExpr] = None
  /// The declarations of the symbols `dflt` names, so a consumer's verifier finds them
  /// (D482); empty without a default.
  dfltEntries: List[TSymEntry] = newList()
}

/// A default as a producer built it: the expression and the declarations it names.
pub record IfDefault {
  expr: TExpr
  entries: List[TSymEntry]
}

/// A field of a record, a protected type or a union case.
pub record IfField {
  name: String
  ty: Ty
  mutable: Bool
  hasDefault: Bool
  /// A record field's default as a typed expression, with the declarations it names
  /// (D482); absent for a case payload and when the producer could not record it.
  dflt: Option[TExpr] = None
  dfltEntries: List[TSymEntry] = newList()
}

/// What a declaration is, beyond its kind and visibility.
///
/// - `IfDNone`: a wire, scope, config or aspect, whose content is code.
/// - `IfDFunc`: a function, method or interface member.  A function's level is
///   the package's unless it is `@axiom`.
/// - `IfDRecord`: a record, exposed record or protected type.
/// - `IfDType`: a union, enum, opaque type or interface (cases and members
///   are declarations of their own, nested under it).
/// - `IfDAlias`: an alias or distinct type, with its underlying type (a
///   refinement for a range subtype).
/// - `IfDCase`: a union or enum case and its payload.
/// - `IfDValue`: a `val`, `const` or `var` global; `value` is a constant's
///   literal.
/// - `IfDExtern`: an extern type and the host type it names.
/// - `IfDImpl`: an `impl Iface for Target`: the interface (a `TNamed` of the interface or of a marker, with its
///   type arguments), the target, and the impl's own generic parameters.  Its methods that declare a
///   default nest under its path.  A package records the impls whose target it declares `pub`.
/// - `IfDTemplate` (format version 15): a `pub aspect`, `pub wire` or `pub config`, which a consumer weaves or expands before
///   checking, so it travels as the declaration's printed `source` (`Lyric.IfaceTemplate`) with the declaring file's
///   `imports`, the names of the types its package declares (`localTypes`) and where it was declared.
pub union IfDetail {
  case IfDNone
  case IfDFunc(typeParams: List[TTypeParam], params: List[IfParam], ret: Ty, isAsync: Bool, isAxiom: Bool, isPure: Bool, isGenerator: Bool)
  case IfDRecord(typeParams: List[TTypeParam], fields: List[IfField])
  case IfDType(typeParams: List[TTypeParam])
  case IfDAlias(typeParams: List[TTypeParam], underlying: Ty)
  case IfDCase(fields: List[IfField])
  case IfDValue(ty: Ty, mutable: Bool, value: Option[TLit])
  case IfDExtern(typeParams: List[TTypeParam], host: String)
  case IfDImpl(typeParams: List[TTypeParam], iface: Ty, target: Ty)
  case IfDTemplate(source: String, imports: List[String], localTypes: List[String], file: String, line: Int)
}

/// What is known of a function's proof (docs/70 §10.3).
///
/// - `IfPNone`: no proof is recorded; a function of a `@runtime_checked` package is checked at run time,
///   a `@proof_required` one has not been through `lyric prove` yet.
/// - `IfPProven`: `lyric prove` discharged every goal of the function's package.  `verifier` is the
///   verifier's version and `goalHash` a hash of the goals it discharged, so a consumer can tell a stale
///   proof from a current one.
/// - `IfPAxiom`: `@axiom`, trusted, audited by docs/17.
pub union IfProof {
  case IfPNone
  case IfPProven(verifier: String, goalHash: String)
  case IfPAxiom
}

/// A `requires:` or `ensures:` clause as a typed TIR expression with its source text as the formatter
/// renders it (what a violation message prints).  A clause reads the function's parameters as
/// `XLocal` of the parameter's position (`IfContracts.paramLocals`), the result as `XResult`, and binds
/// quantifier variables from the parameter count up.
pub record IfClause {
  expr: TExpr
  text: String
}

/// A function's contract (docs/70 §10.1): the clauses as data, and the declarations they name.
///
/// `complete` is false when a `requires:` clause could not be recorded (an expression of a kind the
/// interface has no case for): a consumer must then treat the precondition as unknown, never as absent.
/// An `ensures:` clause that could not be recorded is left out, which only weakens what a caller may
/// assume.  A function that declares no clauses has `pre` and `post` empty and `complete` true.
pub record IfContracts {
  /// The `LocalId.id` the clauses read each parameter as, in the order of the built declaration's
  /// parameters: a receiver the declaration leaves implicit (a protected type's member) comes first and
  /// is not in `IfDFunc.params`.  A producer fills it with the builder's ids; a decoded contract has
  /// `0, 1, 2, ...` (the slots).
  paramLocals: List[Int]
  pre: List[IfClause]
  post: List[IfClause]
  complete: Bool
  /// Whether every `ensures:` clause was recorded too.  A caller may ignore an omitted postcondition (it only
  /// weakens what the caller assumes), but an `impl` that inherits the clauses must assert every one, so it
  /// uses a contract only when `complete` and `postComplete` both hold.
  postComplete: Bool
  entries: List[TSymEntry]
}

/// What a consumer's checker reads off a declaration beyond its signature (format version 10, docs/70
/// §13 phase 5b): the flags and annotation data of the AST.
///  `carried` is false for an artifact of format 8 or 9: its attributes are not
/// known, never defaulted to "absent".
///
/// - `position`: the declaration's place in its package's source order (the canonical image sorts
///   by path); a union's or enum's cases are numbered by it.
/// - `isRef`, `isForeign`: a record declared `ref` or `foreign`.
/// - `derives`: the names a `@derive(...)` lists, or a distinct type's `derives`.
/// - `sendable`: `@sendable`.  `isIo`: `@io`.
/// - `isEntry`: a protected type's `entry`, not a `func`.
/// - `inBody`: a method declared inside its type's body (a record or protected type member, an
///   interface method with a default body), not as `func Type.method`.
/// - `externTarget`, `externHint`: an `@externTarget` function's `"Type.Member"` and its `static` or
///   `instance` hint (D1095, D1097).
/// - `declName`, `clrQuoted`, `arityAppended`: an extern type's declared name and spelling; `symbol` an
///   `extern func`'s C symbol.
pub record IfAttrs {
  carried: Bool
  position: Int
  isRef: Bool
  isForeign: Bool
  derives: List[String]
  sendable: Bool
  isIo: Bool
  inBody: Bool
  isEntry: Bool
  externTarget: String
  externHint: String
  declName: String
  clrQuoted: Bool
  arityAppended: Bool
  symbol: String
  /// A generic type whose runtime carrier does not tell the layout of its arguments (format 13, docs/70 §9.5,
  /// D1525): a consumer reads it from the declaration, whether or not the package exported an instance.
  layoutSensitive: Bool = false
  /// The return type a record or protected type member writes, when it mentions `Self` (format version 15): the member's
  /// emitted signature erases `Self`, which the resolved type no longer says.  Empty otherwise.
  retSpelling: String = ""
  /// The parameter types as written (format version 18, D1678), one per declared parameter of a function or member;
  /// a consumer spells its items with them.  An older file's come from its DefPath key.
  paramSpellings: List[String] = newList()
  /// The declaration's stability annotation (format version 16, D1573): `experimental`, `stable:X.Y` for
  /// `@stable(since = "X.Y")`, or empty for none.  `lyric public-api-diff` treats a change to an experimental
  /// declaration as not breaking.
  stability: String = ""
}

/// The attributes of a declaration read from an artifact that does not carry them.
pub func notCarriedAttrs(): IfAttrs {
  IfAttrs(
    carried = false,
    position = 0,
    isRef = false,
    isForeign = false,
    derives = newList(),
    sendable = false,
    isIo = false,
    inBody = false,
    isEntry = false,
    externTarget = "",
    externHint = "",
    declName = "",
    clrQuoted = false,
    arityAppended = false,
    symbol = ""
  )
}

/// Attributes a producer fills in: carried, everything absent.
pub func noAttrs(position: in Int): IfAttrs {
  notCarriedAttrs().copy(carried = true, position = position)
}

/// A function's body as typed TIR (format version 10, docs/70 §9.2, §9.4): what a consumer specialises a
/// generic from.  The body reads each parameter as `XLocal` of the parameter's position
/// (`paramLocals`, as `IfContracts` does) and every other local it declares as the next number in the
/// order the writer met it.  `entries` are the declarations the body names, so the consumer finds them
/// without the declaring package's source.  A decoded body has `paramLocals` `0, 1, 2, ...`.
pub record IfBody {
  paramLocals: List[Int]
  body: TExpr
  entries: List[TSymEntry]
}

/// The `invariant:` clauses of a record, exposed record, protected or opaque type (format version 11, docs/70
/// §9.2, D1217).  A clause reads the value of the type (a protected type's receiver) as `XLocal` of slot
/// `selfLocal` (decoded: 0) and binds quantifier variables from slot 1 up, and `text` is the formatter's
/// rendering.  `complete` is false when a clause could not be recorded, so a consumer must keep the AST path
/// for the type.  `entries` are the declarations the clauses name.
pub record IfInvariants {
  selfLocal: Int
  clauses: List[IfClause]
  complete: Bool
  entries: List[TSymEntry]
}

/// One declaration of the package's interface.
///
/// A function (`IfDFunc`) also carries its own verification level, proof status and contract (docs/70
/// §9.2).  `level` is the package's unless the function is `@axiom`; a reader of format version 8 gives
/// every function `IfRuntimeChecked`, `IfPNone` and no contract.
pub record IfDecl {
  path: DefPath
  kind: IfKind
  vis: IfVis
  detail: IfDetail
  level: IfVerif = IfRuntimeChecked
  proof: IfProof = IfPNone
  contracts: Option[IfContracts] = None
  attrs: IfAttrs = notCarriedAttrs()
  /// A carried body (format 10): a generic function the package exports.  None when the declaration has
  /// none or the producer could not record it.
  body: Option[IfBody] = None
  /// The type's invariants (format 11).  None when the artifact is older than 11 or the producer did not
  /// record them: unknown, never "no invariant".  A type that declares none has `Some` with no clauses.
  invariants: Option[IfInvariants] = None
}

/// A package interface.  `reexports` lists the packages the package re-exports
/// whole (`pub use P`, D309); a re-exported declaration is reached through
/// them, never copied.
pub record Iface {
  header: IfHeader
  decls: List[IfDecl]
  reexports: List[String]
  /// The names each target gave the exported and hidden-exported declarations and the instances the package
  /// emitted (format 13, docs/70 §9.5): one table per target the artifact was built for.  Empty in an artifact
  /// older than 13 and in one whose producer recorded none.
  linkage: List[IfLinkTable] = newList()
  /// The packages the package imports, in any form, `import extern` excluded (format 16, D1572): what a consumer
  /// follows to the packages the declarations' bodies use.  Empty in an artifact older than 16.
  imports: List[String] = newList()
  /// The subset of `imports` imported whole, with neither a selector nor an alias (format 16).
  wholeImports: List[String] = newList()
  /// `<package>::<name>` for each name imported selectively without a rename (format 16).
  selectedImports: List[String] = newList()
}

/// What an `IfLink` names (format 13).  A function, a type (a record, union or case class), a field or a
/// module value of a declaration, or an instance `Tir.Mono` made of a generic (its type or one of its
/// member functions).
pub union IfLinkKind {
  case IfLkFunc
  case IfLkType
  case IfLkField
  case IfLkValue
  case IfLkInstance
}

pub func ifLinkKindCode(k: in IfLinkKind): Int {
  match k {
    case IfLkFunc -> 0
    case IfLkType -> 1
    case IfLkField -> 2
    case IfLkValue -> 3
    case IfLkInstance -> 4
  }
}

pub func ifLinkKindOfCode(code: in Int): Option[IfLinkKind] {
  match code {
    case 0 -> Some(value = IfLkFunc)
    case 1 -> Some(value = IfLkType)
    case 2 -> Some(value = IfLkField)
    case 3 -> Some(value = IfLkValue)
    case 4 -> Some(value = IfLkInstance)
    case _ -> None
  }
}

pub func ifLinkKindName(k: in IfLinkKind): String {
  match k {
    case IfLkFunc -> "func"
    case IfLkType -> "type"
    case IfLkField -> "field"
    case IfLkValue -> "value"
    case IfLkInstance -> "instance"
  }
}

/// `IfLink.flags`: the declaration is a hidden export (private, reachable only from carried bodies).
pub val ifLinkHidden: Int = 1

/// `IfLink.flags`: the entry names an instance `Tir.Mono` made, keyed by its instance key.
pub val ifLinkInstance: Int = 2

/// `IfLink.flags`: the instance is of a layout-sensitive generic type at an argument whose layout diverges.
pub val ifLinkLayoutSensitive: Int = 4

/// The name one target gave a declaration or an instance (docs/70 §9.5), so a consumer's backend binds by it
/// and never rebuilds a mangled name or an owner class.
///
/// `key` is the declaration's DefPath key, or for an instance the instance key `Tir.Mono` names it by
/// (`symKey(sym)[<argument keys>]`).  `owner`, `name` and `shape` are the target's: on dotnet the CLR type
/// FQN, the member name and the signature (or, for an instance type, field list) text; on the JVM the internal
/// class name, the member name and the descriptor; on native an empty owner, the C symbol and an ABI tag.
pub record IfLink {
  key: String
  kind: IfLinkKind
  owner: String
  name: String
  shape: String
  flags: Int = 0
}

/// The linkage of one target: `target` is `dotnet`, `jvm` or `native`.
pub record IfLinkTable {
  target: String
  entries: List[IfLink]
}

/// The entry of the table for `target` that names `key` as a `kind`, if the interface records one.
pub func lookupLink(i: in Iface, target: in String, kind: in IfLinkKind, key: in String): Option[IfLink] {
  for t in i.linkage {
    if t.target == target {
      for e in t.entries {
        if e.key == key and ifLinkKindCode(e.kind) == ifLinkKindCode(kind) {
          return Some(value = e)
        }
      }
    }
  }
  None
}

/// `i` with the table of `table.target` replaced by `table` (added when it has none).
pub func withLinkTable(i: in Iface, table: in IfLinkTable): Iface {
  val tables: List[IfLinkTable] = newList()
  for t in i.linkage {
    if t.target != table.target {
      tables.add(t)
    }
  }
  tables.add(table)
  i.copy(linkage = tables)
}

pub func ifVerifCode(v: in IfVerif): Int {
  match v {
    case IfRuntimeChecked -> 0
    case IfProofRequired -> 1
    case IfProofRequiredUnsafe -> 2
    case IfProofRequiredChecked -> 3
    case IfAxiom -> 4
  }
}

pub func ifVerifOfCode(c: in Int): Option[IfVerif] {
  match c {
    case 0 -> Some(value = IfRuntimeChecked)
    case 1 -> Some(value = IfProofRequired)
    case 2 -> Some(value = IfProofRequiredUnsafe)
    case 3 -> Some(value = IfProofRequiredChecked)
    case 4 -> Some(value = IfAxiom)
    case _ -> None
  }
}

pub func ifVerifName(v: in IfVerif): String {
  match v {
    case IfRuntimeChecked -> "@runtime_checked"
    case IfProofRequired -> "@proof_required"
    case IfProofRequiredUnsafe -> "@proof_required(unsafe_blocks_allowed)"
    case IfProofRequiredChecked -> "@proof_required(checked_arithmetic)"
    case IfAxiom -> "@axiom"
  }
}

pub func ifVisCode(v: in IfVis): Int {
  match v {
    case IfPrivate -> 0
    case IfInternal -> 1
    case IfPublic -> 2
    case IfHidden -> 3
  }
}

pub func ifVisOfCode(c: in Int): Option[IfVis] {
  match c {
    case 0 -> Some(value = IfPrivate)
    case 1 -> Some(value = IfInternal)
    case 2 -> Some(value = IfPublic)
    case 3 -> Some(value = IfHidden)
    case _ -> None
  }
}

pub func ifVisName(v: in IfVis): String {
  match v {
    case IfPrivate -> "private"
    case IfInternal -> "internal"
    case IfPublic -> "pub"
    case IfHidden -> "hidden"
  }
}

pub func ifKindCode(k: in IfKind): Int {
  match k {
    case IfKFunc -> 0
    case IfKMethod -> 1
    case IfKVal -> 2
    case IfKConst -> 3
    case IfKRecord -> 4
    case IfKExposedRecord -> 5
    case IfKUnion -> 6
    case IfKEnum -> 7
    case IfKOpaque -> 8
    case IfKProtected -> 9
    case IfKDistinct -> 10
    case IfKAlias -> 11
    case IfKInterface -> 12
    case IfKExternType -> 13
    case IfKWire -> 14
    case IfKScope -> 15
    case IfKConfig -> 16
    case IfKAspect -> 17
    case IfKUnionCase -> 18
    case IfKEnumCase -> 19
    case IfKImpl -> 20
  }
}

pub func ifKindOfCode(c: in Int): Option[IfKind] {
  match c {
    case 0 -> Some(value = IfKFunc)
    case 1 -> Some(value = IfKMethod)
    case 2 -> Some(value = IfKVal)
    case 3 -> Some(value = IfKConst)
    case 4 -> Some(value = IfKRecord)
    case 5 -> Some(value = IfKExposedRecord)
    case 6 -> Some(value = IfKUnion)
    case 7 -> Some(value = IfKEnum)
    case 8 -> Some(value = IfKOpaque)
    case 9 -> Some(value = IfKProtected)
    case 10 -> Some(value = IfKDistinct)
    case 11 -> Some(value = IfKAlias)
    case 12 -> Some(value = IfKInterface)
    case 13 -> Some(value = IfKExternType)
    case 14 -> Some(value = IfKWire)
    case 15 -> Some(value = IfKScope)
    case 16 -> Some(value = IfKConfig)
    case 17 -> Some(value = IfKAspect)
    case 18 -> Some(value = IfKUnionCase)
    case 19 -> Some(value = IfKEnumCase)
    case 20 -> Some(value = IfKImpl)
    case _ -> None
  }
}

pub func ifKindName(k: in IfKind): String {
  match k {
    case IfKFunc -> "func"
    case IfKMethod -> "method"
    case IfKVal -> "val"
    case IfKConst -> "const"
    case IfKRecord -> "record"
    case IfKExposedRecord -> "exposed record"
    case IfKUnion -> "union"
    case IfKEnum -> "enum"
    case IfKOpaque -> "opaque"
    case IfKProtected -> "protected"
    case IfKDistinct -> "distinct"
    case IfKAlias -> "alias"
    case IfKInterface -> "interface"
    case IfKExternType -> "extern type"
    case IfKWire -> "wire"
    case IfKScope -> "scope"
    case IfKConfig -> "config"
    case IfKAspect -> "aspect"
    case IfKUnionCase -> "union case"
    case IfKEnumCase -> "enum case"
    case IfKImpl -> "impl"
  }
}
