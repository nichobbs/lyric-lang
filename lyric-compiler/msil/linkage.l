//! msil/linkage.l - the dotnet linkage table of a package's functions (docs/70 §9.5, D1552).
//!
//! After a package is emitted, the host-class methods it has are the names a consumer binds to.  This records, for
//! each exported function and each hidden export of the package's interface, the CLR type and member the emitted
//! method has, so the consumer's backend reads them from the interface and never rebuilds a host class name.
package Msil.Linkage

import Std.Core
import Std.Collections
import Std.String as Str
import Lyric.Symbols
import Lyric.Iface
import Lyric.IfaceBuild.{withLinkageBytes}
import Msil.Lowering

/// The target name `Iface.linkage` uses for the MSIL backend.
pub val dotnetLinkTarget: String = "dotnet"

/// The name of the class a package's functions are emitted into: namespace `pkg`, class `Program`.
pub func hostClassFqn(pkg: in String): String {
  pkg + ".Program"
}

func shapeOf(f: in MFunc): String {
  val ps: List[String] = newList()
  for p in f.params {
    ps.add(msilTypeKey(p))
  }
  var s = "("
  var k = 0
  while k < ps.count {
    if k > 0 {
      s = s + ","
    }
    s = s + ps[k]
    k = k + 1
  }
  s + ")" + msilTypeKey(f.ret)
}

func nameOfKeySegment(seg: in String): String {
  match Str.indexOf(seg, "(") {
    case Some(i) -> Str.substring(seg, 0, i)
    case None -> seg
  }
}

/// The emitted functions of `mpkg`'s host class by name: the methods a package's functions became.
func emittedFunctions(mpkg: in MPackage): Map[String, List[MFunc]] {
  val byName: Map[String, List[MFunc]] = newMap()
  for item in mpkg.items {
    match item {
      case MPFuncs(hostClass, funcs, _, _) -> if hostClass == mpkg.packageName {
        for f in funcs {
          match mapGet(byName, f.name) {
            case Some(xs) -> xs.add(f)
            case None -> {
              val xs: List[MFunc] = newList()
              xs.add(f)
              byName.add(f.name, xs)
            }
          }
        }
      }
      case _ -> ()
    }
  }
  byName
}

/// The dotnet table of the functions of `i`, the interface of `mpkg`'s package, from what was emitted.  A function the
/// interface exports (or exports hidden) that has no emitted method gets no entry, so a consumer that needs it reports
/// the gap by name.
pub func dotnetFunctionLinkTable(i: in Iface, mpkg: in MPackage, problems: in List[LinkageProblem]): IfLinkTable {
  val emitted = emittedFunctions(mpkg)
  val entries: List[IfLink] = newList()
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
            match mapGet(emitted, name) {
              case Some(fs) -> {
                val matching: List[MFunc] = newList()
                for f in fs {
                  if f.params.count == params.count {
                    matching.add(f)
                  }
                }
                if matching.count > 0 and ord >= matching.count {
                  problems.add(linkageOverloadProblem(i.header.pkg, dotnetLinkTarget, name, params.count, ord + 1, matching.count))
                } else if matching.count > 0 {
                  val f = matching[ord]
                  entries.add(
                    IfLink(
                      key = defPathKey(d.path),
                      kind = IfLkFunc,
                      owner = hostClassFqn(mpkg.packageName),
                      name = f.name,
                      shape = shapeOf(f),
                      flags = if hidden { ifLinkHidden } else { 0 }
                    )
                  )
                }
              }
              case None -> ()
            }
          }
          case _ -> ()
        }
      }
    }
  }
  // The public functions the interface does not declare as top-level functions are emitted all the same: the lifted methods
  // (`Box.triple`), the companion functions of a distinct or range type (`Cid.tryFrom`) and the default thunks of D482
  // (`__lyric_default__...`).  The call that takes one binds it, so each name and arity not recorded above is recorded by
  // its emitted name: key `Pkg::name/<arity>`.
  val extra = extraEmittedNames(i)
  val recorded: Map[String, Bool] = newMap()
  for e in entries {
    match Str.indexOf(e.key, "::") {
      case Some(_) -> recorded.add(e.name + "/" + toString(funcKeyArity(e.key, i.header.pkg, e.name)), true)
      case None -> ()
    }
  }
  for item in mpkg.items {
    match item {
      case MPFuncs(hostClass, funcs, _, _) -> if hostClass == mpkg.packageName {
        for f in funcs {
          val nk = f.name + "/" + toString(f.params.count)
          if f.flags % 8 == 6 and isExtraEmittedName(extra, f.name) and not recorded.containsKey(nk) {
            recorded.add(nk, true)
            entries.add(
              IfLink(
                key = i.header.pkg + "::" + nk,
                kind = IfLkFunc,
                owner = hostClassFqn(mpkg.packageName),
                name = f.name,
                shape = shapeOf(f),
                flags = 0
              )
            )
          }
        }
      }
      case _ -> ()
    }
  }
  IfLinkTable(target = dotnetLinkTarget, entries = entries)
}

/// `bytes`, the interface of `mpkg`'s package, with the dotnet table of its functions recorded.  Bytes of a format before 13
/// come back unchanged: a consumer then finds no table and reconstructs as it did.  Bytes that do not decode, a table that cannot
/// be written into them, and a declared overload with no emitted method are `problems` (D1550), never a silently thinner table.
pub func withDotnetFunctionLinkage(bytes: in slice[Byte], mpkg: in MPackage): LinkedInterface {
  val problems: List[LinkageProblem] = newList()
  val it = newDefPathInterner()
  match decodeIface(bytes, it) {
    case Ok(i) -> {
      if i.header.formatVersion < 13 {
        return LinkedInterface(bytes = bytes, problems = problems)
      }
      val tables: List[IfLinkTable] = newList()
      tables.add(dotnetFunctionLinkTable(i, mpkg, problems))
      match withLinkageBytes(bytes, tables) {
        case Ok(linked) -> LinkedInterface(bytes = linked, problems = problems)
        case Err(why) -> {
          problems.add(linkageDecodeProblem(i.header.pkg, dotnetLinkTarget, why))
          LinkedInterface(bytes = bytes, problems = problems)
        }
      }
    }
    case Err(why) -> {
      problems.add(linkageDecodeProblem(mpkg.packageName, dotnetLinkTarget, why))
      LinkedInterface(bytes = bytes, problems = problems)
    }
  }
}

/// The dotnet function entries of a restored package's interface: what its consumer binds its calls by.
pub record RestoredFuncLinks {
  pkg: String
  entries: List[IfLink]
}

/// The links a consumer reads from `bytes`, the interface of the restored package `pkg`; None when the interface does not
/// decode or records no dotnet table (a package built before the producer wrote one), so the consumer reconstructs the
/// names as it did.
pub func restoredFuncLinksOf(bytes: in slice[Byte], pkg: in String): Option[RestoredFuncLinks] {
  val it = newDefPathInterner()
  match decodeIface(bytes, it) {
    case Ok(i) -> {
      if not hasLinkTable(i, dotnetLinkTarget) {
        return None
      }
      val entries: List[IfLink] = newList()
      for t in i.linkage {
        if t.target == dotnetLinkTarget {
          for e in t.entries {
            entries.add(e)
          }
        }
      }
      Some(value = RestoredFuncLinks(pkg = pkg, entries = entries))
    }
    case Err(_) -> None
  }
}

/// The entry of the function `name` with `arity` parameters in `links`; overloads of one arity share their owner and name.
pub func funcLinkOf(links: in RestoredFuncLinks, name: in String, arity: in Int): Option[IfLink] {
  for e in links.entries {
    if ifLinkKindCode(e.kind) == ifLinkKindCode(IfLkFunc) and funcKeyArity(e.key, links.pkg, name) == arity {
      return Some(value = e)
    }
  }
  None
}

/// The CLR namespace and class name of `owner`, an entry's CLR type FQN.
pub func splitOwner(owner: in String): List[String] {
  val parts: List[String] = newList()
  match Str.lastIndexOf(owner, ".") {
    case Some(i) -> {
      parts.add(Str.substring(owner, 0, i))
      parts.add(Str.substring(owner, i + 1))
    }
    case None -> {
      parts.add("")
      parts.add(owner)
    }
  }
  parts
}
