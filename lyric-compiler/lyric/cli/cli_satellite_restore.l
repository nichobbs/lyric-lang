//! cli_satellite_restore.l - `lyric restore` for the satellites of native libraries (docs/76 §8.2): the index a
//! restored main package carries gives the lock its records, and the satellites a native build needs are downloaded
//! and their content hashes checked.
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

// The satellite triples a build of this project can need: the host's and `[native].triple`'s.
func wantedSatelliteTriples(manifest: in Mf.Manifest): List[String] {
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

// Records the satellites of every native registry dependency in `lf`, and for a native or targetless restore
// downloads and verifies the ones this project's triples need.
func restoreSatellites(
  manifest: in Mf.Manifest,
  mfDir: in String,
  pkgName: in String,
  lf: in LF.LockFile,
  restoreTarget: in String,
): Result[LF.LockFile, String] {
  var updated = lf
  val wanted = wantedSatelliteTriples(manifest)
  val requests: List[SatelliteRequest] = newList()
  for dep in manifest.deps {
    val version = match dep.source { case Registry(v) -> v; case _ -> continue }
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
      case None -> ()
    }
    if restoreTarget == "dotnet" or restoreTarget == "jvm" {
      continue
    }
    var found = false
    for s in entries {
      if stringListContains(wanted, s.triple) {
        found = true
        requests.add(
          SatelliteRequest(
            library = dep.name,
            version = version,
            id = Sat.satellitePackageId(dep.name, s.triple),
            contentSha512 = s.contentSha512
          )
        )
      }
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
    return Err(
      error = "error[B0074]: a satellite package is missing or cannot be downloaded (dotnet restore exited with " +
        exit.toString() +
        ")"
    )
  }
  Ok(value = ())
}

// Checks that the downloaded satellite's `lyric-native/` files hash to what the index records.
func verifySatellite(r: in SatelliteRequest): Result[Unit, String] {
  val dir = match nugetPackageDir(r.id, r.version) {
    case Some(d) -> d
    case None -> return Err(error = "error[B0074]: the NuGet package folder is unknown for " + r.id)
  }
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
