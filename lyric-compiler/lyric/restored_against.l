//! restored_against.l - Lyric.RestoredAgainst: the restored dependencies of a build, checked for W0044 (#10307).
//!
//! Reads each restored artifact's embedded interface and hands it to `Lyric.Iface.noteRestoredDependencies`, which keeps
//! them for the interfaces the build writes and compares each with what the others were built against.
package Lyric.RestoredAgainst

import Std.Core
import Std.Collections
import Std.Console as Console
import Std.Path as Path
import Std.String as Str
import Lyric.ContractMeta as Meta
import Lyric.Iface.{RestoredDependency, noteRestoredDependencies}
import Lyric.RestoredPackages as RP

/// Note the restored artifacts of a build and print a W0044 warning for each stale one.  `sdkDir` is the compiler's own
/// library directory for the target: a dependency loaded from it is not recorded or checked (D1551).
pub func reportStaleDependencies(artifacts: in List[RP.SynthesisedArtifact], sdkDir: in String): Unit {
  val deps: List[RestoredDependency] = newList()
  // A bundle holds one artifact per package in one assembly or JAR: its interfaces are read once.
  val read: Map[String, List[Meta.InterfaceEntry]] = newMap()
  for a in artifacts {
    val entries = match mapGet(read, a.dllPath) {
      case Some(es) -> es
      case None -> {
        val es = if Str.endsWith(a.dllPath, ".jar") {
          Meta.readAllInterfacesFromJarFile(a.dllPath)
        } else {
          Meta.readAllInterfacesFromFile(a.dllPath)
        }
        read.add(a.dllPath, es)
        es
      }
    }
    val fromSdk = a.shipped or (sdkDir.length > 0 and Path.dirname(a.dllPath) == sdkDir)
    for e in entries {
      if e.packageName == a.packageName or (e.packageName.length == 0 and entries.count == 1) {
        deps.add(RestoredDependency(pkg = a.packageName, version = a.version, bytes = e.bytes, fromSdk = fromSdk))
      }
    }
  }
  for message in noteRestoredDependencies(deps) {
    Console.error("warning[W0044]: " + message)
  }
}
