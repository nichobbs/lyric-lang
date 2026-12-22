//! iface_instance_link.l - the instance rows of a package's linkage table, read by a consumer (docs/70 §9.5, D1544, D1553).
//!
//! A package that declares a layout-sensitive generic type emits and records its instances (D1525): one `IfLkInstance` row per instance
//! in each target's table.  A consumer that needs an instance of a restored type finds it here, or reports T0243.
package Lyric.Iface

import Std.Core
import Std.Collections
import Std.String as Str
import Lyric.Symbols

/// The instance keys the `target` table of the restored package's interface `bytes` records; None when the interface does not decode or
/// records no table for `target` (a package built before its producer wrote one: the consumer is not held to it, D1544).
pub func restoredInstanceKeys(bytes: in slice[Byte], target: in String): Option[List[String]] {
  val it = newDefPathInterner()
  match decodeIface(bytes, it) {
    case Ok(i) -> {
      if not hasLinkTable(i, target) {
        return None
      }
      val keys: List[String] = newList()
      for t in i.linkage {
        if t.target == target {
          for e in t.entries {
            if ifLinkKindCode(e.kind) == ifLinkKindCode(IfLkInstance) {
              keys.add(e.key)
            }
          }
        }
      }
      Some(value = keys)
    }
    case Err(_) -> None
  }
}

/// The instance rows the `target` tables of the restored interfaces in `ifaces` record, by instance key (`Lib::Box[uint]`): what a consumer
/// binds to instead of emitting its own copy of the instance (D1544 item 5).
pub func restoredInstanceRows(target: in String, ifaces: in Map[String, slice[Byte]]): Map[String, IfLink] {
  val rows: Map[String, IfLink] = newMap()
  for pkg in mapKeys(ifaces) {
    match mapGet(ifaces, pkg) {
      case Some(bytes) -> match decodeIface(bytes, newDefPathInterner()) {
        case Ok(i) -> {
          for t in i.linkage {
            if t.target == target {
              for e in t.entries {
                if ifLinkKindCode(e.kind) == ifLinkKindCode(IfLkInstance) and Str.startsWith(e.key, pkg + "::") {
                  rows.add(e.key, e)
                }
              }
            }
          }
        }
        case Err(_) -> ()
      }
      case None -> ()
    }
  }
  rows
}

/// The instances among `keys` (`Lib::Box[uint]`) of a restored package whose interface records a `target` table with no instance row for
/// them (T0243): the package that declares a layout-sensitive generic type emits its instances and records them (D1525), so a consumer
/// cannot make one.  A package whose interface records no `target` table is not held to it.  `ifaces` are the restored interfaces by
/// package name.
pub func restoredInstanceGaps(
  target: in String, keys: in List[String], ifaces: in Map[String, slice[Byte]]
): List[String] {
  val gaps: List[String] = newList()
  val checked: Map[String, Bool] = newMap()
  val rowsOf: Map[String, List[String]] = newMap()
  for k in keys {
    match Str.indexOf(k, "::") {
      case Some(sep) -> {
        val pkg = Str.substring(k, 0, sep)
        match mapGet(ifaces, pkg) {
          case Some(bytes) -> {
            if not checked.containsKey(pkg) {
              checked.add(pkg, true)
              match restoredInstanceKeys(bytes, target) {
                case Some(rows) -> rowsOf.add(pkg, rows)
                case None -> ()
              }
            }
            match mapGet(rowsOf, pkg) {
              case Some(rows) -> if not rows.contains(k) and not gaps.contains(k) { gaps.add(k) }
              case None -> ()
            }
          }
          case None -> ()
        }
      }
      case None -> ()
    }
  }
  gaps
}

/// Whether `name` is the emitted method of the member whose mangled key is `mangled`: `__tir_<ordinal>_<mangled key>`, the whole name.  A
/// suffix test would take the method of `show` for `tshow`.
pub func isMemberMethodName(name: in String, mangled: in String): Bool {
  val prefix = "__tir_"
  if not Str.startsWith(name, prefix) {
    return false
  }
  var i = prefix.length
  val digitsFrom = i
  while i < name.length and name[i] >= '0' and name[i] <= '9' {
    i = i + 1
  }
  if i == digitsFrom or i >= name.length or name[i] != '_' {
    return false
  }
  Str.substring(name, i + 1) == mangled
}

/// The problem that the `target` instance linkage of package `pkg` could not record `row` (an instance key, or the whole table) for the
/// reason `why` (I0012).  The writer reports it instead of returning an interface that quietly lacks the row.
pub func instanceRowProblem(pkg: in String, target: in String, row: in String, why: in String): LinkageProblem {
  LinkageProblem(
    code = "I0012",
    message = "instance linkage row could not be read: package '" + pkg + "', " + target + " " + row + ": " + why
  )
}

// The interfaces the restored packages of the build in progress were embedded with, as read when they were registered: the checker
// registers a restored package's own rebuilt interface (no linkage) over the embedded one as it checks, so a consumer that wants the
// producer's linkage reads this snapshot, not the registry.
val restoredSnapshotCell: List[Map[String, slice[Byte]]] = newList()

/// Forgets the snapshot: a build calls it before registering its restored packages' interfaces.
pub func resetRestoredInterfaces(): Unit {
  if restoredSnapshotCell.count == 0 {
    restoredSnapshotCell.add(newMap())
  } else {
    restoredSnapshotCell[0] = newMap()
  }
}

/// Records `bytes`, the interface a restored package `pkg` was embedded with.
pub func snapshotRestoredInterface(pkg: in String, bytes: in slice[Byte]): Unit {
  if restoredSnapshotCell.count == 0 {
    restoredSnapshotCell.add(newMap())
  }
  val m = restoredSnapshotCell[0]
  if m.containsKey(pkg) {
    m.remove(pkg)
  }
  m.add(pkg, bytes)
}

/// The snapshot: restored package name to the interface bytes it was embedded with.
pub func restoredInterfaceSnapshot(): Map[String, slice[Byte]] {
  if restoredSnapshotCell.count == 0 {
    return newMap()
  }
  restoredSnapshotCell[0]
}

/// The DefPath keys (`Pkg::Name`) of the types the restored interfaces in `ifaces` mark layout-sensitive (D1544): a consumer's fixpoint over
/// a restored type has no member bodies to read, so it takes the producer's verdict from the declaration.
pub func restoredSensitiveKeys(ifaces: in Map[String, slice[Byte]]): List[String] {
  val keys: List[String] = newList()
  for pkg in mapKeys(ifaces) {
    match mapGet(ifaces, pkg) {
      case Some(bytes) -> match decodeIface(bytes, newDefPathInterner()) {
        case Ok(i) -> {
          for d in i.decls {
            if d.attrs.layoutSensitive and d.path.segments.count == 1 {
              keys.add(defPathKey(d.path))
            }
          }
        }
        case Err(_) -> ()
      }
      case None -> ()
    }
  }
  keys
}

/// `key` without the package qualifiers of its names (`Lib::Box[Lib::Id]` is `Box[Id]`): how a type expression spells an instance.
pub func unqualifiedInstanceKey(key: in String): String {
  var res = ""
  var run = ""
  var i = 0
  while i < key.length {
    val ch = key[i]
    if ch == ':' and i + 1 < key.length and key[i + 1] == ':' {
      run = ""
      i = i + 2
      continue
    }
    if ch == '[' or ch == ']' or ch == ',' {
      res = res + run + toString(ch)
      run = ""
    } else {
      run = run + toString(ch)
    }
    i = i + 1
  }
  res + run
}

/// Records that the instance `key` (`Lib::Box[uint]`) has the class `className` in `classes`: by `<origin>::<short key>` and by the short
/// key alone, which is empty when two packages' instances share it.
pub func addInstanceClass(classes: in Map[String, String], key: in String, className: in String): Unit {
  val origin = match Str.indexOf(key, "::") { case Some(sep) -> Str.substring(key, 0, sep); case None -> "" }
  val short = unqualifiedInstanceKey(key)
  val full = origin + "::" + short
  if classes.containsKey(full) {
    classes.remove(full)
  }
  classes.add(full, className)
  match mapGet(classes, short) {
    case Some(other) -> if other != className { classes.remove(short); classes.add(short, "") }
    case None -> classes.add(short, className)
  }
}
