//! cli_satellite_restore.l - `lyric restore` for the satellites of native libraries (docs/76 §8.2): the index a
//! restored main package carries gives the lock its records, and the satellites a native build needs are downloaded
//! and their content hashes checked.  Every satellite the index lists is downloaded, not only those this machine
//! links, so that a set the feed serves only part of is refused before the lock is written (B0085, D1656).
package Lyric.Cli

import Std.Core
import Std.Collections
import Std.Console as Console
import Std.File as File
import Std.String as Str
import Std.Path as Path
import Std.Errors
import Lyric.Manifest as Mf
import Lyric.Lockfile as LF
import Lyric.Pack as Pack
import Lyric.DotnetTarget as DT
import Lyric.LlvmBridge as LlvmBridge
import Lyric.Satellites as Sat

// A satellite to download: its library, version and package id, and what its content must hash to.
record SatelliteRequest {
  library: String
  version: String
  id: String
  contentSha512: String
}

// The satellite triples a build of this project can need: the host's, `[native].triple`'s and `--triple`'s.
func wantedSatelliteTriples(manifest: in Mf.Manifest, requested: in String): List[String] {
  val wanted: List[String] = newList()
  wanted.add(LlvmBridge.hostSatelliteTriple())
  match manifest.native {
    case Some(nc) -> if nc.triple.length > 0 {
      val t = LlvmBridge.satelliteTripleFor(nc.triple)
      if not stringListContains(wanted, t) {
        wanted.add(t)
      }
    }
    case None -> ()
  }
  if requested.length > 0 {
    val t = LlvmBridge.satelliteTripleFor(requested)
    if not stringListContains(wanted, t) {
      wanted.add(t)
    }
  }
  wanted
}

// The index of the restored main package of `name` at `version`, or `None` when it carries none.
func restoredSatelliteIndex(name: in String, version: in String): Result[Option[List[Sat.SatelliteEntry]], String] {
  val dir = match nugetPackageDir(name, version) { case Some(d) -> d; case None -> return Ok(value = None) }
  val path = Path.join(Path.join(dir, Sat.satelliteTreeName()), Sat.satelliteIndexName())
  if not File.fileExists(path) {
    return Ok(value = None)
  }
  val text = match File.readText(path) {
    case Ok(t) -> t
    case Err(e) -> return Err(error = "cannot read " + path + ": " + IOError.message(e))
  }
  match Sat.parseSatelliteIndex(text) {
    case Ok(entries) -> Ok(value = Some(value = entries))
    case Err(why) -> Err(error = "error[B0073]: the satellite index of '" + name + "' cannot be read: " + why)
  }
}

// The lock source of a registry package the manifest does not declare.
func transitiveSource(manifest: in Mf.Manifest): String {
  match manifest.registry {
    case Some(rc) -> match rc.dotnet {
      case Some(url) -> "nuget:" + url
      case None -> "nuget:https://api.nuget.org/v3/index.json"
    }
    case None -> "nuget:https://api.nuget.org/v3/index.json"
  }
}

// Records the satellites of every native registry dependency in `lf`.  A restore that can lead to a native build
// (`--target native`, or no `--target` for a project whose `targets` include native) also downloads and verifies
// every one of them.
func restoreSatellites(
  manifest: in Mf.Manifest,
  mfDir: in String,
  pkgName: in String,
  lf: in LF.LockFile,
  restoreTarget: in String,
  requestedTriple: in String,
): Result[LF.LockFile, String] {
  var updated = lf
  val download = restoreTarget == "native" or
    (restoreTarget == "" and Mf.packageSupportsTarget(manifest.packageSection, "native"))
  val wanted = wantedSatelliteTriples(manifest, requestedTriple)
  val requests: List[SatelliteRequest] = newList()
  val closure = match registryClosure(manifest) { case Ok(c) -> c; case Err(why) -> return Err(error = why) }
  for dep in closure {
    val version = dep.version
    val entries = match restoredSatelliteIndex(dep.name, version) {
      case Ok(Some(e)) -> e
      case Ok(None) -> continue
      case Err(why) -> return Err(error = why)
    }
    val locked: List[LF.LockedSatellite] = newList()
    var published = ""
    for s in entries {
      locked.add(LF.LockedSatellite(triple = s.triple, contentSha512 = s.contentSha512))
      published = published + (if published.length > 0 { ", " } else { "" }) + s.triple
    }
    match LF.findPackage(updated, dep.name) {
      case Some(entry) -> {
        updated = LF.addOrUpdatePackage(updated, entry.copy(satellites = locked))
      }
      // A library another library depends on is locked too: a native build links it.
      case None -> {
        updated = LF.addOrUpdatePackage(
          updated,
          LF.LockedPackage(
            name = dep.name,
            version = version,
            source = transitiveSource(manifest),
            sha512 = lockSha512OfNupkg(dep.name, version),
            path = None,
            satellites = locked
          )
        )
      }
    }
    if not download {
      continue
    }
    var found = false
    for s in entries {
      if stringListContains(wanted, s.triple) {
        found = true
      }
      requests.add(
        SatelliteRequest(
          library = dep.name,
          version = version,
          id = Sat.satellitePackageId(dep.name, s.triple),
          contentSha512 = s.contentSha512
        )
      )
    }
    if not found and restoreTarget == "native" {
      var needed = ""
      for t in wanted {
        needed = needed + (if needed.length > 0 { ", " } else { "" }) + t
      }
      return Err(
        error = "error[B0074]: '" + dep.name + "' " + version + " publishes no satellite for " + needed +
          "; it publishes " +
          published
      )
    }
  }
  if requests.count == 0 {
    return Ok(value = updated)
  }
  match downloadSatellites(manifest, mfDir, pkgName, requests) {
    case Ok(_) -> ()
    case Err(why) -> return Err(error = why)
  }
  for r in requests {
    match verifySatellite(r) {
      case Ok(_) -> {
        Console.println("restore: " + r.id + " " + r.version + " verified")
      }
      case Err(why) -> return Err(error = why)
    }
  }
  Ok(value = updated)
}

// Downloads the satellites with a `dotnet restore` of `PackageDownload` items, which uses the same sources and
// credentials as the dependencies' own restore.
func downloadSatellites(
  manifest: in Mf.Manifest,
  mfDir: in String,
  pkgName: in String,
  requests: in List[SatelliteRequest],
): Result[Unit, String] {
  val target = match manifest.nuget {
    case Some(n) -> match n.target { case Some(t) -> t; case None -> DT.dotnetTfm() }
    case None -> DT.dotnetTfm()
  }
  var items = ""
  for r in requests {
    items = items + "    <PackageDownload Include=\"" + Pack.xmlEscape(r.id) + "\" Version=\"[" +
      Pack.xmlEscape(r.version) +
      "]\" />\n"
  }
  val csproj = "<Project Sdk=\"Microsoft.NET.Sdk\">\n" + "  <PropertyGroup>\n" + "    <TargetFramework>" +
    Pack.xmlEscape(target) +
    "</TargetFramework>\n" +
    "    <GenerateAssemblyInfo>false</GenerateAssemblyInfo>\n" +
    "    <IncludeBuildOutput>false</IncludeBuildOutput>\n" +
    "  </PropertyGroup>\n" +
    "  <ItemGroup>\n" +
    items +
    "  </ItemGroup>\n" +
    "</Project>\n"
  val path = Path.join(mfDir, pkgName + "-satellites.csproj")
  match File.writeText(path, csproj) {
    case Ok(_) -> ()
    case Err(e) -> return Err(error = "cannot write " + path + ": " + IOError.message(e))
  }
  val args: List[String] = newList()
  args.add("restore")
  args.add(path)
  val exit = runRestoreWithRetry(args, "restore")
  val _ = File.deleteFile(path)
  if exit != 0 {
    return Err(error = incompleteSetMessage(requests, exit))
  }
  Ok(value = ())
}

// `B0085`: names the satellites `dotnet restore` left unrestored.  NuGet installs the packages it could resolve even
// when it fails, so the ones with no package folder are those the feed did not serve.
func incompleteSetMessage(requests: in List[SatelliteRequest], exit: in Int): String {
  var missing = ""
  for r in requests {
    if not isRestored(r) {
      missing = missing + (if missing.length > 0 { ", " } else { "" }) + r.id + " " + r.version
    }
  }
  val cause = " (dotnet restore exited with " + exit.toString() + "; its output is above)"
  if missing.length == 0 {
    "error[B0085]: the satellite packages could not be restored" + cause
  } else {
    "error[B0085]: a satellite set is incomplete: the index lists packages that cannot be downloaded: " + missing + cause
  }
}

// NuGet writes `.nupkg.metadata` last, when a package is completely unpacked.
func isRestored(r: in SatelliteRequest): Bool {
  match nugetPackageDir(r.id, r.version) {
    case Some(dir) -> File.fileExists(Path.join(dir, ".nupkg.metadata"))
    case None -> false
  }
}

// Checks that the downloaded satellite's `lyric-native/` files hash to what the index records.
func verifySatellite(r: in SatelliteRequest): Result[Unit, String] {
  match nugetPackageDir(r.id, r.version) {
    case Some(dir) -> verifySatelliteAt(r, dir)
    case None -> Err(error = "error[B0074]: the NuGet package folder is unknown for " + r.id)
  }
}

// `verifySatellite` for the satellite unpacked at `dir`.
func verifySatelliteAt(r: in SatelliteRequest, dir: in String): Result[Unit, String] {
  val tree = Path.join(dir, Sat.satelliteTreeName())
  val listed = match File.listFilesRecursive(tree) {
    case Ok(f) -> f
    case Err(e) -> return Err(
      error = "error[B0074]: the satellite " + r.id + " has no " + Sat.satelliteTreeName() + "/: " +
        IOError.message(e)
    )
  }
  val files: List[Sat.SatelliteFile] = newList()
  val prefix = Str.replace(tree, "\\", "/") + "/"
  for f in listed {
    val norm = Str.replace(f, "\\", "/")
    if not Str.startsWith(norm, prefix) {
      return Err(error = "error[B0075]: unexpected path " + f + " in " + r.id)
    }
    val bytes = match File.readBytes(f) {
      case Ok(b) -> b
      case Err(e) -> return Err(error = "cannot read " + f + ": " + IOError.message(e))
    }
    val relative = Sat.satelliteTreeName() + "/" + Str.substring(norm, prefix.length)
    files.add(Sat.SatelliteFile(path = relative, sha512 = Sat.fileDigest(bytes)))
  }
  val actual = Sat.contentSha512(files)
  if actual != r.contentSha512 {
    return Err(
      error = "error[B0075]: the content of " + r.id + " " + r.version + " does not match the index of '" +
        r.library +
        "': expected " +
        r.contentSha512 +
        ", got " +
        actual
    )
  }
  Ok(value = ())
}
