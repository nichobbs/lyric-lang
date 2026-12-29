//! cli_satellite_verify.l - checking a published satellite set against its feed (docs/76 §8.2 step 3): the packages are
//! downloaded into a folder of their own, so nothing already in the NuGet cache stands in for what the feed serves, and
//! their content hashes are compared with the index.  `lyric publish` does this before it pushes the main package, and
//! `lyric publish --verify` does it for a set already published.
package Lyric.Cli

import Std.Core
import Std.Collections
import Std.Console as Console
import Std.File as File
import Std.String as Str
import Std.Path as Path
import Std.Environment as Environment
import Std.ProcessCapture as ProcessCapture
import Std.Parse as Parse
import Std.Time as Time
import Std.Errors
import Lyric.Manifest as Mf
import Lyric.Pack as Pack
import Lyric.DotnetTarget as DT
import Lyric.Satellites as Sat

/// How long a package pushed to a feed may take to be served, in seconds.
val verifyTimeoutDefaultSeconds: Int = 900

val verifyRetryMillis: Int = 10000

/// A package to download: its id and exact version.
record FeedPackage {
  id: String
  version: String
}

pub func verifyTimeoutSeconds(): Int {
  match Parse.parseOptInt(Environment.getVarOrDefault("LYRIC_PUBLISH_VERIFY_TIMEOUT", "")) {
    case Some(n) -> if n >= 0 { n } else { verifyTimeoutDefaultSeconds }
    case None -> verifyTimeoutDefaultSeconds
  }
}

// `dotnet` resolves a relative feed folder against the project that names it, not the current directory.
pub func feedSource(registry: in String): String {
  if Str.contains(registry, "://") or Path.isAbsolute(registry) {
    registry
  } else {
    Path.join(Environment.currentDirectory(), registry)
  }
}

// Downloads `packages` from `registry` into `work/packages`, retrying until the feed serves them all or
// `verifyTimeoutSeconds` passes (B0083).  The project is written under `work`, so the `nuget.config` files of the
// package's directory (which hold a private feed's credentials) apply.
func downloadFromFeed(registry: in String, packages: in List[FeedPackage], work: in String): Result[Unit, String] {
  match File.createDir(work) {
    case Ok(_) -> ()
    case Err(e) -> return Err(error = "cannot create " + work + ": " + IOError.message(e))
  }
  var items = ""
  for p in packages {
    items = items + "    <PackageDownload Include=\"" + Pack.xmlEscape(p.id) + "\" Version=\"[" +
      Pack.xmlEscape(p.version) +
      "]\" />\n"
  }
  val csproj = "<Project Sdk=\"Microsoft.NET.Sdk\">\n" + "  <PropertyGroup>\n" + "    <TargetFramework>" +
    Pack.xmlEscape(DT.dotnetTfm()) +
    "</TargetFramework>\n" +
    "    <GenerateAssemblyInfo>false</GenerateAssemblyInfo>\n" +
    "    <IncludeBuildOutput>false</IncludeBuildOutput>\n" +
    "  </PropertyGroup>\n" +
    "  <ItemGroup>\n" +
    items +
    "  </ItemGroup>\n" +
    "</Project>\n"
  val path = Path.join(work, "verify-download.csproj")
  match File.writeText(path, csproj) {
    case Ok(_) -> ()
    case Err(e) -> return Err(error = "cannot write " + path + ": " + IOError.message(e))
  }
  val args: List[String] = newList()
  args.add("restore")
  args.add(path)
  args.add("--source")
  args.add(feedSource(registry))
  args.add("--packages")
  args.add(Path.join(work, "packages"))
  args.add("--no-http-cache")
  val started = Time.nowEpochMillis()
  val timeout = verifyTimeoutSeconds().toLong() * 1000i64
  var done = false
  var attempts = 0
  while not done {
    val result = try {
      ProcessCapture.runCaptureWithDiagnosticsTimeout("dotnet", args, "", 300000)
    } catch Bug as b {
      return Err(error = "cannot run dotnet restore: " + b.message)
    }
    if result.exitCode == 0 {
      done = true
    } else {
      val output = result.stdout + result.stderr
      // Only a package or service that is not there yet is worth waiting for.
      if not isFeedDelay(output) {
        Console.error(output)
        return Err(error = "error[B0083]: cannot download from " + registry + " (dotnet restore failed)")
      }
      attempts += 1
      if attempts == 1 {
        Console.error(output)
      }
      val left = timeout - (Time.nowEpochMillis() - started)
      if left <= 0i64 {
        Console.error(output)
        var names = ""
        for p in packages {
          names = names + (if names.length > 0 { ", " } else { "" }) + p.id + " " + p.version
        }
        return Err(error = "error[B0083]: " + registry + " does not serve " + names)
      }
      Console.println("publish: waiting for " + registry + " to serve the packages ...")
      Time.sleepMillis(if left < verifyRetryMillis.toLong() { left.toInt() } else { verifyRetryMillis })
    }
  }
  Ok(value = ())
}

/// Whether a failed restore's `output` is one a feed still indexing a push gives (NU1101, NU1102) or cannot serve
/// yet (NU1301).
pub func isFeedDelay(output: in String): Bool {
  Str.contains(output, "NU1101") or Str.contains(output, "NU1102") or Str.contains(output, "NU1301")
}

func downloadedDir(work: in String, p: in FeedPackage): String {
  Path.join(Path.join(Path.join(work, "packages"), p.id.toLower()), p.version.toLower())
}

// Downloads the satellites `entries` of `library` `version` and checks each against its index hash (B0075).
func verifyPublishedSatellites(
  registry: in String,
  library: in String,
  version: in String,
  entries: in List[Sat.SatelliteEntry],
  work: in String,
): Result[Unit, String] {
  val packages: List[FeedPackage] = newList()
  for s in entries {
    packages.add(FeedPackage(id = Sat.satellitePackageId(library, s.triple), version = version))
  }
  match downloadFromFeed(registry, packages, work) {
    case Ok(_) -> ()
    case Err(why) -> return Err(error = why)
  }
  for s in entries {
    val p = FeedPackage(id = Sat.satellitePackageId(library, s.triple), version = version)
    val request = SatelliteRequest(library = library, version = version, id = p.id, contentSha512 = s.contentSha512)
    match verifySatelliteAt(request, downloadedDir(work, p)) {
      case Ok(_) -> Console.println("publish: " + p.id + " " + version + " verified on " + registry)
      case Err(why) -> return Err(error = why)
    }
  }
  Ok(value = ())
}

/// `lyric publish --verify`: downloads the published main package and every satellite its index lists, and checks
/// them.  Pushes nothing.
func verifyPublished(manifest: in Mf.Manifest, mfDir: in String, version: in String, registry: in String): Int {
  val name = manifest.packageSection.name
  val work = Path.join(Path.join(mfDir, "obj"), "lyric-verify")
  val main = FeedPackage(id = name, version = version)
  removeWork(work)
  match downloadFromFeed(registry, singlePackage(main), work) {
    case Ok(_) -> ()
    case Err(why) -> {
      printErr("publish: " + why)
      return 1
    }
  }
  val index = Path.join(Path.join(downloadedDir(work, main), Sat.satelliteTreeName()), Sat.satelliteIndexName())
  if not File.fileExists(index) {
    Console.println("publish: " + name + " " + version + " publishes no satellites; nothing to verify")
    return 0
  }
  val entries = match File.readText(index) {
    case Ok(text) -> match Sat.parseSatelliteIndex(text) {
      case Ok(e) -> e
      case Err(why) -> {
        printErr("publish: error[B0073]: the satellite index of '" + name + "' cannot be read: " + why)
        return 1
      }
    }
    case Err(e) -> {
      printErr("publish: cannot read " + index + ": " + IOError.message(e))
      return 1
    }
  }
  match verifyPublishedSatellites(registry, name, version, entries, work) {
    case Ok(_) -> {
      removeWork(work)
      Console.println("publish: " + name + " " + version + " and its satellites verified")
      0
    }
    case Err(why) -> {
      printErr("publish: " + why)
      1
    }
  }
}

// Removes the downloads of an earlier or finished check.
func removeWork(work: in String): Unit {
  match File.deleteDirRecursive(work) {
    case Ok(_) -> ()
    case Err(_) -> ()
  }
}

func singlePackage(p: in FeedPackage): List[FeedPackage] {
  val one: List[FeedPackage] = newList()
  one.add(p)
  one
}
