//! iface_against.l - Lyric.Iface: what a package was built against (docs/70 §9.2, #10307).
//!
//! An interface records, for each restored dependency its package imports, the dependency's version and the hash of its
//! public surface.  A build that restores a dependency whose surface differs from the recorded one warns W0044.  The
//! dependencies a build restored are noted here by the emitter; `Lyric.Pipeline` reads them when it builds an interface.
package Lyric.Iface

import Std.Core
import Std.Collections
import Lyric.Symbols
import Lyric.Parser.{ImportDecl}

/// A restored dependency: its package, version and interface bytes.  `fromSdk` marks one loaded from the compiler's own
/// library directory (D1551): it ships with the compiler, so it is neither recorded nor checked.
pub record RestoredDependency {
  pkg: String
  version: String
  bytes: slice[Byte]
  fromSdk: Bool
}

val againstCell: List[Map[String, RestoredDependency]] = newList()

/// The hash of the public surface of the interface `bytes`: what a consumer's code can depend on.  The compiler that wrote
/// it, what it was built against, its targets, proofs, carried bodies, hidden exports and linkage tables are not part of
/// it, so rebuilding a package from the same declarations gives the same hash.  An opaque type's field layout is left out too
/// (format 15): no consumer can name it, and changing it must not warn a dotnet or JVM consumer.  `None` when the bytes cannot
/// be read.
pub func surfaceHash(bytes: in slice[Byte]): Option[String] {
  val it = newDefPathInterner()
  match decodeIface(bytes, it) {
    case Err(_) -> None
    case Ok(i) -> {
      val decls: List[IfDecl] = newList()
      for d in i.decls {
        match d.vis {
          case IfHidden -> ()
          // A declaration's stability does not change what a consumer compiles against.
          case _ -> decls.add(withoutLayout(d.copy(proof = IfPNone, body = None, attrs = d.attrs.copy(stability = ""))))
        }
      }
      val header = i.header.copy(
        formatVersion = ifaceSurfaceVersion,
        builtAgainst = newList(),
        features = newList(),
        defines = newList(),
        targets = newList(),
        verifier = "",
        compilerBuild = "",
        compilerBuildId = "",
        packageVersion = "0.0.0"
      )
      match encodeIface(Iface(header = header, decls = decls, reexports = i.reexports, linkage = newList()), it) {
        case Ok(canonical) -> Some(value = ifaceHash(canonical))
        case Err(_) -> None
      }
    }
  }
}

// An opaque type's declaration without its fields.
func withoutLayout(d: in IfDecl): IfDecl {
  if ifKindCode(d.kind) == ifKindCode(IfKOpaque) {
    match d.detail {
      case IfDRecord(tps, _) -> return d.copy(detail = IfDType(typeParams = tps))
      case _ -> ()
    }
  }
  d
}

/// Note the dependencies this build restored, replacing an earlier build's, and return one message per package recorded in
/// a dependency's interface as built against a surface other than the one restored.
pub func noteRestoredDependencies(deps: in List[RestoredDependency]): List[String] {
  val restored: Map[String, RestoredDependency] = newMap()
  for d in deps {
    if not restored.containsKey(d.pkg) {
      restored.add(d.pkg, d)
    }
  }
  if againstCell.count == 0 {
    againstCell.add(restored)
  } else {
    againstCell[0] = restored
  }
  val messages: List[String] = newList()
  for d in deps {
    if d.fromSdk {
      continue
    }
    match decodeIface(d.bytes, newDefPathInterner()) {
      case Err(_) -> ()
      case Ok(i) -> {
        for b in i.header.builtAgainst {
          match mapGet(restored, b.pkg) {
            case Some(found) -> if not found.fromSdk {
              match surfaceHash(found.bytes) {
                case Some(h) -> if h != b.hash {
                  messages.add(
                    "package " + d.pkg + " " + d.version + " was built against " + b.pkg + " " + b.version + ", but " + b.pkg + " " +
                      found.version +
                      " with a different public interface is restored; rebuild " +
                      d.pkg +
                      " against the restored " +
                      b.pkg +
                      ", or restore the " +
                      b.pkg +
                      " it was built against"
                  )
                }
                case None -> ()
              }
            }
            case None -> ()
          }
        }
      }
    }
  }
  messages
}

/// The built-against records of a package with the imports `imports`: one per restored dependency among them.
pub func builtAgainstFor(imports: in List[ImportDecl]): List[IfBuiltAgainst] {
  val res: List[IfBuiltAgainst] = newList()
  if againstCell.count == 0 {
    return res
  }
  val seen: Map[String, Bool] = newMap()
  for imp in imports {
    var name = ""
    for seg in imp.path.segments {
      name = if name.length == 0 { seg } else { name + "." + seg }
    }
    match mapGet(againstCell[0], name) {
      case Some(d) -> if not d.fromSdk and not seen.containsKey(name) {
        seen.add(name, true)
        match surfaceHash(d.bytes) {
          case Some(h) -> res.add(IfBuiltAgainst(pkg = d.pkg, version = d.version, hash = h))
          case None -> ()
        }
      }
      case None -> ()
    }
  }
  res
}
