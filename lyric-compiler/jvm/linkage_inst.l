//! jvm/linkage_inst.l - the JVM linkage rows of the layout-instance types a package emitted (docs/70 §9.5, D1544, D1553).
//!
//! A generic record or union at a layout-divergent argument is a class of its own (D1525, D1540, D1547), held by the package that
//! declares the generic.  After the package is emitted, this records one `IfLkInstance` row per instance (the class, its fields or its
//! case classes) and one `IfLkFunc` row per member of the instance's `impl` blocks (the static method of the package's class), so a
//! consumer finds the instances the package made by its interface: a restored layout-sensitive type used at a divergent argument with
//! no row is T0243.  Also sets the layout-sensitive bit on the declarations of the package's own layout-sensitive types.
package Jvm.LinkageInst

import Std.Core
import Std.Collections
import Std.String as Str
import Lyric.Symbols
import Lyric.Iface
import Lyric.IfaceBuild.{withLinkageBytes, withLayoutSensitiveBytes}
import Jvm.ClassReader
import Jvm.Linkage.{packageClassOwner}

func linkTarget(): String {
  "jvm"
}

/// A member of an `impl` block that targets an instance: its DefPath key and the name of the static method it was emitted as.
pub record InstanceMember {
  key: String
  method: String
}

/// A layout instance a package holds, as the bridge knows it before emission: its instance key (`App::Box[uint]`), the package that holds
/// its class (dotted, as the DefPath keys spell it), the class name, for a union the names of its case classes, and the members of the
/// `impl` blocks that target it, with the static method name each was emitted under.
pub record InstanceLinkIn {
  key: String
  homePkg: String
  cls: String
  isUnion: Bool
  caseClasses: List[String]
  members: List[InstanceMember]
}

// The instances and the layout-sensitive type keys of the build in progress, set once by the bridge after `Tir.Mono` ran and read when
// the interfaces are completed (`recordJvmLinkage`).
val instancesCell: List[List[InstanceLinkIn]] = newList()

val sensitiveCell: List[List[String]] = newList()

/// Sets the instances and the layout-sensitive type keys (`Pkg::Name`) of the build.
pub func setInstanceLinkage(instances: in List[InstanceLinkIn], sensitiveKeys: in List[String]): Unit {
  if instancesCell.count == 0 {
    instancesCell.add(instances)
    sensitiveCell.add(sensitiveKeys)
  } else {
    instancesCell[0] = instances
    sensitiveCell[0] = sensitiveKeys
  }
}

func instancesOf(pkg: in String): List[InstanceLinkIn] {
  val res: List[InstanceLinkIn] = newList()
  if instancesCell.count > 0 {
    for ins in instancesCell[0] {
      if ins.homePkg == pkg {
        res.add(ins)
      }
    }
  }
  res
}

func sensitiveKeysOf(pkg: in String): List[String] {
  val res: List[String] = newList()
  if sensitiveCell.count > 0 {
    for k in sensitiveCell[0] {
      if Str.startsWith(k, pkg + "::") {
        res.add(k)
      }
    }
  }
  res
}

/// `name:descriptor;...` of the public fields of `info`, in the class file's order.
func fieldShape(info: in ClassInfo): String {
  var s = ""
  for f in info.fields {
    s = s + f.name + ":" + f.descriptor + ";"
  }
  s
}

func classInfoOf(classes: in Map[String, slice[Byte]], name: in String): Option[ClassInfo] {
  match mapGet(classes, name) {
    case Some(b) -> parseClassWith(b, true)
    case None -> None
  }
}

/// The JVM rows of `instances`: the type row of each (owner the class; shape its fields, or for a union the union class then its case classes
/// separated by `;`) and a function row for each member found as a static method of `pkgClass`.  An instance whose class was not emitted
/// gets no row, so a consumer that needs it reports the gap.
pub func jvmInstanceLinkEntries(
  pkg: in String, instances: in List[InstanceLinkIn], classes: in Map[String, slice[Byte]]
): List[IfLink] {
  val entries: List[IfLink] = newList()
  val pkgClass = packageClassOwner(pkg)
  val pkgInfo = classInfoOf(classes, pkgClass)
  for ins in instances {
    val shape = if ins.isUnion {
      var s = ins.cls + ";"
      for c in ins.caseClasses {
        s = s + c + ";"
      }
      if mapGet(classes, ins.cls).isSome() {
        Some(value = s)
      } else {
        None
      }
    } else {
      match classInfoOf(classes, ins.cls) {
        case Some(info) -> Some(value = fieldShape(info))
        case None -> None
      }
    }
    match shape {
      case None -> ()
      case Some(sh) -> {
        entries.add(
          IfLink(
            key = ins.key,
            kind = IfLkInstance,
            owner = ins.cls,
            name = "",
            shape = sh,
            flags = ifLinkInstance + ifLinkLayoutSensitive
          )
        )
        match pkgInfo {
          case Some(pi) -> {
            for im in ins.members {
              for m in pi.methods {
                if m.isStatic and m.name == im.method {
                  entries.add(
                    IfLink(
                      key = im.key,
                      kind = IfLkFunc,
                      owner = pkgClass,
                      name = m.name,
                      shape = m.descriptor,
                      flags = ifLinkInstance + ifLinkLayoutSensitive
                    )
                  )
                }
              }
            }
          }
          case None -> ()
        }
      }
    }
  }
  entries
}

/// `bytes`, the interface of package `pkg`, with the instance rows of the package added to its JVM table (beside the function rows already
/// there) and the layout-sensitive bit set on its sensitive types.  `classes` are the emitted class files by binary name.  A format before
/// 13 records neither and comes back unchanged; an interface or class that cannot be read, or an interface that cannot be rewritten, comes
/// back with the reason (I0012).
pub func withJvmInstanceLinkage(
  bytes: in slice[Byte], pkg: in String, classes: in Map[String, slice[Byte]]
): LinkedInterface {
  val problems: List[LinkageProblem] = newList()
  val it = newDefPathInterner()
  match decodeIface(bytes, it) {
    case Ok(i) -> {
      if i.header.formatVersion < 13 {
        return LinkedInterface(bytes = bytes, problems = problems)
      }
      var cur = bytes
      val keys = sensitiveKeysOf(pkg)
      if keys.count > 0 {
        match withLayoutSensitiveBytes(cur, keys) {
          case Ok(b) -> {
            cur = b
          }
          case Err(why) -> problems.add(instanceRowProblem(pkg, linkTarget(), "layout-sensitive marks", why))
        }
      }
      val instances = instancesOf(pkg)
      for name in unreadableClasses(pkg, instances, classes) {
        problems.add(instanceRowProblem(pkg, linkTarget(), "row of class " + name, "the class file does not parse"))
      }
      val extra = jvmInstanceLinkEntries(pkg, instances, classes)
      if extra.count == 0 {
        return LinkedInterface(bytes = cur, problems = problems)
      }
      val entries: List[IfLink] = newList()
      for t in i.linkage {
        if t.target == linkTarget() {
          for e in t.entries {
            entries.add(e)
          }
        }
      }
      for e in extra {
        entries.add(e)
      }
      val tables: List[IfLinkTable] = newList()
      tables.add(IfLinkTable(target = linkTarget(), entries = entries))
      match withLinkageBytes(cur, tables) {
        case Ok(b) -> LinkedInterface(bytes = b, problems = problems)
        case Err(why) -> {
          problems.add(instanceRowProblem(pkg, linkTarget(), "table of " + toString(extra.count) + " row(s)", why))
          LinkedInterface(bytes = cur, problems = problems)
        }
      }
    }
    case Err(why) -> {
      problems.add(instanceRowProblem(pkg, linkTarget(), "table", why))
      LinkedInterface(bytes = bytes, problems = problems)
    }
  }
}

/// The classes the rows of `instances` are read from (an instance's class, and the package class its members are static methods of) that
/// were emitted and do not parse.  A class that was not emitted is no row, which a consumer reports.
func unreadableClasses(
  pkg: in String, instances: in List[InstanceLinkIn], classes: in Map[String, slice[Byte]]
): List[String] {
  val names: List[String] = newList()
  if instances.count == 0 {
    return names
  }
  names.add(packageClassOwner(pkg))
  for ins in instances {
    if not ins.isUnion {
      names.add(ins.cls)
    }
  }
  val bad: List[String] = newList()
  for n in names {
    match mapGet(classes, n) {
      case Some(b) -> if parseClassWith(b, true).isNone() { bad.add(n) }
      case None -> ()
    }
  }
  bad
}
