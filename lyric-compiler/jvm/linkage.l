//! jvm/linkage.l - the JVM linkage table of a package's functions (docs/70 §9.5, D1552).
//!
//! After a package is emitted, the static methods of its class are the names a consumer binds to.  This records, for each
//! exported function and each hidden export of the package's interface, the class, member name and descriptor the emitted
//! method has, so the consumer's backend reads them from the interface and never rebuilds a class owner or a descriptor.
package Jvm.Linkage

import Std.Core
import Std.Collections
import Std.String as Str
import Lyric.Symbols
import Lyric.Iface
import Lyric.IfaceBuild.{withLinkageBytes}
import Jvm.ClassReader

/// The target name `Iface.linkage` uses for the JVM backend.
pub val jvmLinkTarget: String = "jvm"

/// The internal class name a package's functions are emitted into: its dotted name with `/` for `.`.
pub func packageClassOwner(pkg: in String): String {
  var res = ""
  var i = 0
  while i < pkg.length {
    if pkg[i] == '.' {
      res = res + "/"
    } else {
      res = res + Str.substring(pkg, i, 1)
    }
    i = i + 1
  }
  res
}

/// The number of parameters a method descriptor `(...)R` declares.
pub func descriptorArity(desc: in String): Int {
  var n = 0
  var i = 1
  while i < desc.length and Str.substring(desc, i, 1) != ")" {
    var c = Str.substring(desc, i, 1)
    while c == "[" {
      i = i + 1
      c = Str.substring(desc, i, 1)
    }
    if c == "L" {
      val semi = Str.indexOfFromRaw(desc, ";", i)
      if semi < 0 {
        return n
      }
      i = semi
    }
    n = n + 1
    i = i + 1
  }
  n
}

func nameOfKeySegment(seg: in String): String {
  match Str.indexOf(seg, "(") {
    case Some(i) -> Str.substring(seg, 0, i)
    case None -> seg
  }
}

/// The JVM table of the functions of `i`, the interface of a package whose class file is `classBytes`.  A function that has
/// no static method of its name and arity in the class gets no entry, so a consumer that needs it reports the gap.
pub func jvmFunctionLinkTable(i: in Iface, classBytes: in slice[Byte], problems: in List[LinkageProblem]): IfLinkTable {
  val entries: List[IfLink] = newList()
  val owner = packageClassOwner(i.header.pkg)
  match parseClassWith(classBytes, true) {
    case Some(info) -> {
      val seen: Map[String, Int] = newMap()
      for d in i.decls {
        if ifKindCode(d.kind) == ifKindCode(IfKFunc) and d.path.segments.count == 1 {
          val hidden = ifVisCode(d.vis) == ifVisCode(IfHidden)
          if hidden or ifVisCode(d.vis) == ifVisCode(IfPublic) {
            match d.detail {
              case IfDFunc(tps, params, _, _, _, _, _) -> if tps.count == 0 {
                val name = nameOfKeySegment(d.path.segments[0])
                val ordKey = name + "/" + toString(params.count)
                val ord = match mapGet(seen, ordKey) { case Some(n) -> n; case None -> 0 }
                seen.add(ordKey, ord + 1)
                val matching: List[ClassMethod] = newList()
                for m in info.methods {
                  if m.isStatic and m.name == name and descriptorArity(m.descriptor) == params.count {
                    matching.add(m)
                  }
                }
                if matching.count > 0 and ord >= matching.count {
                  problems.add(linkageOverloadProblem(i.header.pkg, jvmLinkTarget, name, params.count, ord + 1, matching.count))
                } else if matching.count > 0 {
                  val m = matching[ord]
                  entries.add(
                    IfLink(
                      key = defPathKey(d.path),
                      kind = IfLkFunc,
                      owner = owner,
                      name = m.name,
                      shape = m.descriptor,
                      flags = if hidden { ifLinkHidden } else { 0 }
                    )
                  )
                }
              }
              case _ -> ()
            }
          }
        }
      }
      // The public static methods the interface does not declare as top-level functions are emitted all the same (lifted
      // methods, the companion functions of a distinct or range type, the default thunks of D482): each name and arity not
      // recorded above is recorded by its emitted name, key `Pkg::name/<arity>`.
      val extra = extraEmittedNames(i)
      val recorded: Map[String, Bool] = newMap()
      for e in entries {
        recorded.add(e.name + "/" + toString(funcKeyArity(e.key, i.header.pkg, e.name)), true)
      }
      for m in info.methods {
        val nk = m.name + "/" + toString(descriptorArity(m.descriptor))
        if m.isStatic and isExtraEmittedName(extra, m.name) and not recorded.containsKey(nk) {
          recorded.add(nk, true)
          entries.add(
            IfLink(
              key = i.header.pkg + "::" + nk,
              kind = IfLkFunc,
              owner = owner,
              name = m.name,
              shape = m.descriptor,
              flags = 0
            )
          )
        }
      }
    }
    case None -> problems.add(
      linkageDecodeProblem(i.header.pkg, jvmLinkTarget, "the emitted class file does not parse")
    )
  }
  IfLinkTable(target = jvmLinkTarget, entries = entries)
}

/// `bytes`, the interface of a package, with the JVM table of its functions recorded from `classBytes`, the package's class.
/// Bytes of a format before 13 come back unchanged: a consumer then finds no table and reconstructs the names as it did.  Bytes
/// that do not decode, a table that cannot be written into them, and a declared overload with no emitted method are `problems`
/// (D1550), never a silently thinner table.
pub func withJvmFunctionLinkage(bytes: in slice[Byte], classBytes: in slice[Byte], pkg: in String): LinkedInterface {
  val problems: List[LinkageProblem] = newList()
  val it = newDefPathInterner()
  match decodeIface(bytes, it) {
    case Ok(i) -> {
      if i.header.formatVersion < 13 {
        return LinkedInterface(bytes = bytes, problems = problems)
      }
      val tables: List[IfLinkTable] = newList()
      tables.add(jvmFunctionLinkTable(i, classBytes, problems))
      match withLinkageBytes(bytes, tables) {
        case Ok(linked) -> LinkedInterface(bytes = linked, problems = problems)
        case Err(why) -> {
          problems.add(linkageDecodeProblem(i.header.pkg, jvmLinkTarget, why))
          LinkedInterface(bytes = bytes, problems = problems)
        }
      }
    }
    case Err(why) -> {
      problems.add(linkageDecodeProblem(pkg, jvmLinkTarget, why))
      LinkedInterface(bytes = bytes, problems = problems)
    }
  }
}

/// The JVM function entries of a restored package's interface: what its consumer binds its calls by.
pub record RestoredJvmLinks {
  pkg: String
  entries: List[IfLink]
}

/// The links a consumer reads from `bytes`, the interface of the restored package `pkg`; None when the interface does not
/// decode or records no JVM table.
pub func restoredJvmLinksOf(bytes: in slice[Byte], pkg: in String): Option[RestoredJvmLinks] {
  val it = newDefPathInterner()
  match decodeIface(bytes, it) {
    case Ok(i) -> {
      if not hasLinkTable(i, jvmLinkTarget) {
        return None
      }
      val entries: List[IfLink] = newList()
      for t in i.linkage {
        if t.target == jvmLinkTarget {
          for e in t.entries {
            entries.add(e)
          }
        }
      }
      Some(value = RestoredJvmLinks(pkg = pkg, entries = entries))
    }
    case Err(_) -> None
  }
}

/// The entry of the function `name` with `arity` parameters in `links`.
pub func jvmFuncLinkOf(links: in RestoredJvmLinks, name: in String, arity: in Int): Option[IfLink] {
  for e in links.entries {
    if ifLinkKindCode(e.kind) == ifLinkKindCode(IfLkFunc) and funcKeyArity(e.key, links.pkg, name) == arity {
      return Some(value = e)
    }
  }
  None
}

/// The method name a function declared `Type.member` is emitted under: `Type$member`, split at the last dot.  This is
/// `Jvm.Codegen.jvmDotMethodNameFromDeclName`, which this package cannot import (Codegen imports the lowering that imports this
/// package); `linkage_jvm_self_test.l` pins the two together.
pub func emittedNameOfDeclared(declName: in String): String {
  match Str.lastIndexOf(declName, ".") {
    case Some(dot) -> Str.substring(declName, 0, dot) + "$" + Str.substring(declName, dot + 1)
    case None -> declName
  }
}

/// The entry of the function declared `declName` with `arity` parameters.  A function declared `Type.member` is a method the interface
/// does not declare as a function: it is recorded under its emitted name (`Type$member`), which is tried second.
pub func jvmFuncLinkOfDeclared(links: in RestoredJvmLinks, declName: in String, arity: in Int): Option[IfLink] {
  match jvmFuncLinkOf(links, declName, arity) {
    case Some(entry) -> Some(value = entry)
    case None -> jvmFuncLinkOf(links, emittedNameOfDeclared(declName), arity)
  }
}

// The links of the restored packages of the build in progress, read by the lowering that binds a call of a hidden export.  A
// build sets them once, before any package is lowered; a package with no entry here has no JVM table.
val restoredLinksCell: List[Map[String, RestoredJvmLinks]] = newList()

/// Sets the restored packages' links to those of `ifaces` (package name to the interface bytes it registered) that record a
/// JVM table.
pub func setRestoredJvmLinks(ifaces: in Map[String, slice[Byte]]): Unit {
  val links: Map[String, RestoredJvmLinks] = newMap()
  for pkg in mapKeys(ifaces) {
    match mapGet(ifaces, pkg) {
      case Some(bytes) -> match restoredJvmLinksOf(bytes, pkg) { case Some(l) -> links.add(pkg, l); case None -> () }
      case None -> ()
    }
  }
  if restoredLinksCell.count == 0 {
    restoredLinksCell.add(links)
  } else {
    restoredLinksCell[0] = links
  }
}

/// The links of the restored package `pkg`; None when it has no JVM table (its interface predates the producer that writes
/// one), so the caller reconstructs the names as before.
pub func restoredJvmLinksOfPackage(pkg: in String): Option[RestoredJvmLinks] {
  if restoredLinksCell.count == 0 {
    return None
  }
  mapGet(restoredLinksCell[0], pkg)
}
