//! function_list.l — the functions a backend emits, listed from the typed IR (docs/70 section 8, D1304 stage 3).
//!
//! `pipeFunctionList` walks the monomorphised bundle once and answers, per package, which functions exist, in a stable order:
//! the package's own `TFnDecl`s in declaration order, then the instances `Tir.Mono` placed in it (`instancesByPackage`, the only
//! source of instances).  Each entry carries the typed declaration, its DefPath key, where it is declared (top level, a type's
//! member, an `impl` member) and whether it is a hidden export, an instance, a carried body or a function the source never had.
//! Nothing here names a backend: a bridge derives its own registry key and descriptor from the entry's `decl`.
package Lyric.Pipeline

import Std.Core
import Std.Collections
import Std.String as Str
import Lyric.Symbols
import Lyric.Tir as Tir
import Lyric.Tir.Build as TirBuild
import Lyric.Tir.Mono as TirMono

/// Where a function is declared.
pub union FnOwnerKind {
  case FokTopLevel
  /// A member of a record, union, protected type or interface, by the type's DefPath key.
  case FokTypeMember(ownerKey: String)
  /// A member of an `impl` block, by the block's DefPath key (`Pkg::Target::$impl(Iface)`).
  case FokImplMember(ownerKey: String)
}

pub record FnListEntry {
  /// The package whose unit emits the function (an instance's is the package of the generic it instantiates, or the instances package).
  pkg: String
  key: String
  decl: Tir.TFnDecl
  ownerKind: FnOwnerKind
  /// The leading type parameters of `decl` that belong to the owner (`TFnDecl.ownerParamCount`).
  ownerParamCount: Int
  /// A top-level function that is not `pub` or `internal`: emitted public under its normal name and marked as a hidden export so a carried body
  /// in another unit can call it (D1222, D1205).  Not `main`, a `__` helper, an annotated, async or extern function.
  hidden: Bool
  /// An instance `Tir.Mono` made of a generic function, or a member with type parameters of its own (D1320).
  isInstance: Bool
  /// The body came from a restored package's interface (the carried-body provider), not from a declaration of the bundle.
  carried: Bool
  /// A function the source has no declaration of, one the passes added: the structural `==` of a record.
  tirOnly: Bool
}

pub record PackageFnList {
  pkg: String
  fns: List[FnListEntry]
}

/// The DefPath key's last `::` outside any `[...]` or `(...)`, or -1 when there is none.
func lastTopLevelSep(key: in String): Int {
  var depth = 0
  var last = -1
  var i = 0
  while i < key.length {
    val ch = Str.substring(key, i, 1)
    if ch == "[" or ch == "(" {
      depth = depth + 1
    } else if ch == "]" or ch == ")" {
      depth = depth - 1
    } else if ch == ":" and depth == 0 and i + 1 < key.length and Str.substring(key, i + 1, 1) == ":" {
      last = i
      i = i + 1
    }
    i = i + 1
  }
  last
}

/// The name a DefPath key ends in: after the last top-level `::`, up to the parameter list or type arguments.
func keyMemberName(key: in String): String {
  val sep = lastTopLevelSep(key)
  val rest = if sep < 0 { key } else { Str.substring(key, sep + 2) }
  var stop = rest.length
  match Str.indexOf(rest, "[") {
    case Some(b) -> if b < stop { stop = b }
    case None -> ()
  }
  match Str.indexOf(rest, "(") {
    case Some(p) -> if p < stop { stop = p }
    case None -> ()
  }
  Str.substring(rest, 0, stop)
}

/// Where the function with DefPath `key` of package `pkg` is declared (a package's own prefix is the key up to its first top-level `::`,
/// dotted names included, so `sep <= pkg.length` is a function of the package itself): a function of the package has one top-level `::` (the
/// package's), a member two, the owner's key being the text before the last.
func ownerKindOf(pkg: in String, key: in String): FnOwnerKind {
  val sep = lastTopLevelSep(key)
  if sep < 0 or sep <= pkg.length {
    return FokTopLevel
  }
  val owner = Str.substring(key, 0, sep)
  if Str.contains(owner, "::$impl(") {
    FokImplMember(ownerKey = owner)
  } else {
    FokTypeMember(ownerKey = owner)
  }
}

func isHiddenExport(kind: in FnOwnerKind, name: in String, d: in Tir.TFnDecl): Bool {
  match kind {
    case FokTopLevel -> not (d.isPublic or d.isInternal or name == "main" or Str.startsWith(name, "__") or d.annotated or d.isAsync or d.externTarget != "")
    case _ -> false
  }
}

func keyOfSym(interner: in DefPathInterner, sym: in SymbolId): String {
  match defPathKeyOf(interner, sym) {
    case Some(k) -> k
    case None -> "#" + toString(sym.id)
  }
}

func fnEntry(
  interner: in DefPathInterner,
  pkg: in String,
  d: in Tir.TFnDecl,
  isInstance: in Bool,
  carried: in Bool,
  tirOnly: in Bool,
): FnListEntry {
  val key = keyOfSym(interner, d.sym)
  val kind = ownerKindOf(pkg, key)
  FnListEntry(
    pkg = pkg,
    key = key,
    decl = d,
    ownerKind = kind,
    ownerParamCount = d.ownerParamCount,
    hidden = not isInstance and not tirOnly and isHiddenExport(kind, keyMemberName(key), d),
    isInstance = isInstance,
    carried = carried,
    tirOnly = tirOnly
  )
}

/// The functions each package of `r` emits, in a stable order (see the file header): the packages in `r.pkgs` order with the
/// instances package, if any, last.  The result holds a package only if it has a function.
pub func pipeFunctionList(interner: in DefPathInterner, r: in TirMono.MonoResult): List[PackageFnList] {
  val instanceIds: Map[Int, Int] = newMap()
  for info in r.instances {
    instanceIds.add(info.inst.id, info.origin.id)
  }
  val placed = TirMono.instancesByPackage(r)
  val res: List[PackageFnList] = newList()
  val seen: Map[String, Bool] = newMap()
  for pb in r.pkgs {
    val name = pb.pkg.name
    if name != TirMono.instancesPackageName() {
      val fns: List[FnListEntry] = newList()
      for f in pb.pkg.funcs {
        fns.add(fnEntry(interner, name, f, false, false, false))
      }
      addPlaced(interner, r, placed, instanceIds, name, fns)
      seen.add(name, true)
      if fns.count > 0 {
        res.add(PackageFnList(pkg = name, fns = fns))
      }
    }
  }
  // What `instancesByPackage` placed outside the bundle's own packages: the instances of a generic no package of the bundle declares (a
  // carried one's consumer is a package of the bundle; this holds the rest) and the instances package's own entries, among them the
  // functions the pass added without an instance row (`tirOnly`).
  val rest: List[FnListEntry] = newList()
  for home in mapKeys(placed) {
    if not seen.containsKey(home) and home != TirMono.instancesPackageName() {
      addPlaced(interner, r, placed, instanceIds, home, rest)
    }
  }
  addPlaced(interner, r, placed, instanceIds, TirMono.instancesPackageName(), rest)
  if rest.count > 0 {
    res.add(PackageFnList(pkg = TirMono.instancesPackageName(), fns = rest))
  }
  res
}

func addPlaced(
  interner: in DefPathInterner,
  r: in TirMono.MonoResult,
  placed: in Map[String, TirMono.PlacedInstances],
  instanceIds: in Map[Int, Int],
  home: in String,
  into: in List[FnListEntry],
): Unit {
  match mapGet(placed, home) {
    case Some(p) -> {
      for f in p.funcs {
        match mapGet(instanceIds, f.sym.id) {
          case Some(origin) -> into.add(fnEntry(interner, home, f, true, r.carriedHome.containsKey(origin), false))
          case None -> into.add(fnEntry(interner, home, f, false, false, true))
        }
      }
    }
    case None -> ()
  }
}
