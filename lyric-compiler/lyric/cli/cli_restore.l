package Lyric.Cli

import Std.Core
import Std.Collections
import Std.Console as Console
import Std.File as File
import Std.String as Str
import Std.Path as Path
import Std.Environment as Environment
import Std.Errors
import Std.Hash as Hash
import Std.Char as Ch
import Std.ProcessCapture as ProcessCapture
import Lyric.Manifest as Mf
import Lyric.Lexer
import Lyric.Parser as Parser
import Lyric.Pack as Pack
import Lyric.Workspace as Ws
import Lyric.Discovery as Disc
import Lyric.Init as Init
import Lyric.GitDep as GitDep
import Lyric.Lockfile as LF
import Lyric.DotnetTarget as DT

// ─────────────────────────────────────────────────────────────────────────────
// §10. Restore command
// ─────────────────────────────────────────────────────────────────────────────
// Emit the <PackageReference> elements for a manifest's registry Lyric deps +
// `nuget` (`collectTransitiveNuget`).  Used in the generated restore csproj.
func buildRestoreCsproj(manifest: in Mf.Manifest, nuget: in List[Mf.NugetEntry], target: in String): String {
  var refs = ""
  var di = 0
  while di < manifest.deps.count {
    val d = manifest.deps[di]
    match d.source {
      case Registry(version) -> {
        refs = refs + "    <PackageReference Include=\"" + Pack.xmlEscape(d.name) + "\" Version=\"" + Pack.xmlEscape(version) +
          "\" />\n"
      }
      case _ -> ()
    }
    di = di + 1
  }
  for e in nuget {
    refs = refs + "    <PackageReference Include=\"" + Pack.xmlEscape(e.name) + "\" Version=\"" +
      Pack.xmlEscape(e.version) +
      "\" />\n"
  }
  var xml = "<Project Sdk=\"Microsoft.NET.Sdk\">\n"
  xml = xml + "  <PropertyGroup>\n"
  xml = xml + "    <TargetFramework>" + Pack.xmlEscape(target) + "</TargetFramework>\n"
  xml = xml + "    <GenerateAssemblyInfo>false</GenerateAssemblyInfo>\n"
  xml = xml + "    <IncludeBuildOutput>false</IncludeBuildOutput>\n"
  xml = xml + "  </PropertyGroup>\n"
  xml = xml + "  <ItemGroup>\n"
  xml = xml + refs
  xml = xml + "  </ItemGroup>\n"
  xml + "</Project>\n"
}

// ─────────────────────────────────────────────────────────────────────────────
// §10a. Lock-file content hashing (lyric-lang #738)
// ─────────────────────────────────────────────────────────────────────────────
/// SHA-512 of the resolved dependency's `lyric.toml`.  Used as the lockable
/// content identity for `Path`, `Workspace`, and `Git` deps — the manifest
/// is the canonical content-snapshot for source-form dependencies.
///
/// Returns `None` when the file is missing or unreadable; callers treat that
/// as "graceful skip" in normal restore and as a hard failure in `--locked`.
func lockSha512OfLocalManifest(localDir: in String): Option[String] {
  if localDir.length == 0 {
    return None
  }
  val manifestPath = Path.join(localDir, "lyric.toml")
  match Hash.sha512OfFile(manifestPath) {
    case Ok(hex) -> Some(value = hex)
    case Err(_) -> None
  }
}

/// SHA-512 of the resolved NuGet `.nupkg` for a registry dep.  Layout is
/// `~/.nuget/packages/<name-lower>/<version>/<name-lower>.<version>.nupkg`
/// — populated by `dotnet restore` before this is called.
///
/// Returns `None` when the file is missing (e.g. on a host where the
/// NuGet cache lives elsewhere, or when `dotnet restore` was skipped).
func lockSha512OfNupkg(name: in String, version: in String): Option[String] {
  val versionDir = match nugetPackageDir(name, version) { case Some(d) -> d; case None -> return None }
  val nupkgPath = Path.join(versionDir, name.toLower() + "." + version.toLower() + ".nupkg")
  match Hash.sha512OfFile(nupkgPath) {
    case Ok(hex) -> Some(value = hex)
    case Err(_) -> None
  }
}

// `lyric init [<dir>] [--name <Name>] [--lib] [--force]` — scaffold a new
// application (or `--lib` library) package in <dir> (default the current
// directory): a lyric.toml, src/main.l (or src/lib.l), and a .gitignore (#1972).
func cmdInit(argv: in slice[String]): Int {
  var dir = "."
  var haveDir = false
  var nameOverride: Option[String] = None
  var isLib = false
  var force = false

  var i = 1
  while i < argv.length {
    val arg = argv[i]
    if arg == "--name" {
      if i + 1 < argv.length {
        nameOverride = Some(value = argv[i + 1])
        i += 2
      } else {
        printErr("init: --name requires an argument")
        return 1
      }
    } else if arg == "--lib" {
      isLib = true
      i += 1
    } else if arg == "--force" {
      force = true
      i += 1
    } else if rejectUnknownOption("init", arg) {
      return 1
    } else {
      if not haveDir {
        dir = arg
        haveDir = true
        i += 1
      } else {
        printErr("init: unexpected extra argument '" + arg + "'")
        return 1
      }
    }
  }

  Init.runInit(Init.InitOptions(dir = dir, nameOverride = nameOverride, isLib = isLib, force = force))
}

// Whether a TOML line defines the bare key `key` (its left-of-`=` token,
// trimmed, equals `key`).  Comment lines and table headers never match.
func lineDefinesKey(line: in String, key: in String): Bool {
  val t = Str.trim(line)
  if Str.startsWith(t, "#") {
    return false
  }
  if Str.startsWith(t, "[") {
    return false
  }
  match Str.indexOf(t, "=") {
    case None -> false
    case Some(eq) -> Str.trim(Str.substring(t, 0, eq)) == key
  }
}

// Insert or update `key = rhs` inside the `[table]` section of a TOML document,
// preserving the rest of the file.  If the key already exists in that table its
// line is replaced (idempotent re-add); if the table exists the entry is
// appended to it; if the table is absent a new section is appended at EOF.
func upsertTomlEntry(text: in String, table: in String, key: in String, rhs: in String): String {
  val newLine = key + " = " + rhs
  val header = "[" + table + "]"
  val lines = Str.split(text, "\n")
  val n = lines.length

  var secIdx = -1
  var idx = 0
  while idx < n {
    // Accept a trailing comment after the section header (e.g.
    // `[dependencies] # managed by lyric`).  Strip everything after
    // the first `#` before comparing, as TOML allows this form.
    val rawLine = Str.trim(lines[idx])
    val strippedLine = match Str.indexOf(rawLine, "#") {
      case Some(ci) -> Str.trim(Str.substring(rawLine, 0, ci))
      case None -> rawLine
    }
    if strippedLine == header {
      secIdx = idx
      idx = n
    } else {
      idx += 1
    }
  }

  val outLines: List[String] = newList()
  if secIdx < 0 {
    // Table absent — append a fresh section at EOF.
    var p = 0
    while p < n {
      outLines.add(lines[p])
      p += 1
    }
    if n > 0 and Str.length(Str.trim(lines[n - 1])) > 0 {
      outLines.add("")
    }
    outLines.add(header)
    outLines.add(newLine)
    return Str.joinList("\n", outLines)
  }

  // Locate an existing key line and the section's end (next header or EOF).
  var keyIdx = -1
  var secEnd = n
  var q = secIdx + 1
  while q < n {
    val t = Str.trim(lines[q])
    if Str.startsWith(t, "[") {
      secEnd = q
      q = n
    } else {
      if keyIdx < 0 and lineDefinesKey(lines[q], key) {
        keyIdx = q
      }
      q += 1
    }
  }

  if keyIdx >= 0 {
    var r = 0
    while r < n {
      if r == keyIdx {
        outLines.add(newLine)
      } else {
        outLines.add(lines[r])
      }
      r += 1
    }
    return Str.joinList("\n", outLines)
  }

  // No existing key: insert after the last non-blank line of the section.
  var insertAt = secIdx + 1
  var s = secIdx + 1
  while s < secEnd {
    if Str.length(Str.trim(lines[s])) > 0 {
      insertAt = s + 1
    }
    s += 1
  }
  var w = 0
  while w < n {
    if w == insertAt {
      outLines.add(newLine)
    }
    outLines.add(lines[w])
    w += 1
  }
  if insertAt >= n {
    outLines.add(newLine)
  }
  Str.joinList("\n", outLines)
}

// Remove the `key` entry from the `[table]` section of a TOML document.
// Returns `text` unchanged if the section or key is not found.
func removeTomlEntry(text: in String, table: in String, key: in String): String {
  val header = "[" + table + "]"
  val lines = Str.split(text, "\n")
  val n = lines.length

  var secIdx = -1
  var idx = 0
  while idx < n {
    val rawLine = Str.trim(lines[idx])
    val strippedLine = match Str.indexOf(rawLine, "#") {
      case Some(ci) -> Str.trim(Str.substring(rawLine, 0, ci))
      case None -> rawLine
    }
    if strippedLine == header {
      secIdx = idx
      idx = n
    } else {
      idx += 1
    }
  }

  if secIdx < 0 {
    return text
  }

  var keyIdx = -1
  var q = secIdx + 1
  while q < n {
    val t = Str.trim(lines[q])
    if Str.startsWith(t, "[") {
      q = n
    } else {
      if keyIdx < 0 and lineDefinesKey(lines[q], key) {
        keyIdx = q
      }
      q += 1
    }
  }

  if keyIdx < 0 {
    return text
  }

  val outLines: List[String] = newList()
  var w = 0
  while w < n {
    if w != keyIdx {
      outLines.add(lines[w])
    }
    w += 1
  }
  Str.joinList("\n", outLines)
}

// `lyric remove <name> [--nuget] [--manifest <m>] [--no-restore]` — remove a
// dependency from [dependencies] (or [nuget]) and restore (#1974).
func cmdRemove(argv: in slice[String]): Int {
  var manifestArg: Option[String] = None
  var isNuget = false
  var noRestore = false
  var nameArg: Option[String] = None

  var i = 1
  while i < argv.length {
    val arg = argv[i]
    if arg == "--manifest" {
      if i + 1 < argv.length {
        manifestArg = Some(value = argv[i + 1])
        i += 2
      } else {
        printErr("remove: --manifest requires an argument")
        return 1
      }
    } else if arg == "--nuget" {
      isNuget = true
      i += 1
    } else if arg == "--no-restore" {
      noRestore = true
      i += 1
    } else if rejectUnknownOption("remove", arg) {
      return 1
    } else {
      match nameArg {
        case None -> {
          nameArg = Some(value = arg)
          i += 1
        }
        case Some(_) -> {
          printErr("remove: unexpected extra argument '" + arg + "'")
          return 1
        }
      }
    }
  }

  val name = match nameArg {
    case Some(n) -> n
    case None -> {
      printErr("remove: missing <name>")
      printUsage()
      return 1
    }
  }
  if Str.length(name) == 0 {
    printErr("remove: empty dependency name")
    return 1
  }

  val table = if isNuget { "nuget" } else { "dependencies" }

  val mfPath = match discoverManifest(manifestArg) {
    case Some(p) -> p
    case None -> {
      printErr("remove: no lyric.toml found in this directory or any parent (use --manifest)")
      return 1
    }
  }

  val mfText = match File.readText(mfPath) {
    case Ok(t) -> t
    case Err(e) -> {
      printErr("remove: " + IOError.message(e))
      return 1
    }
  }

  var updated = removeTomlEntry(mfText, table, name)
  if updated == mfText {
    printErr("remove: '" + name + "' not found in [" + table + "] of " + mfPath)
    return 1
  }

  if not Str.endsWith(updated, "\n") {
    updated = updated + "\n"
  }

  match Mf.parseManifest(updated, mfPath) {
    case Ok(_) -> ()
    case Err(e) -> {
      printErr("remove: refusing to write — resulting manifest is invalid: " + Mf.ManifestError.message(e))
      return 1
    }
  }

  match File.writeText(mfPath, updated) {
    case Ok(_) -> ()
    case Err(e) -> {
      printErr("remove: could not write " + mfPath + ": " + IOError.message(e))
      return 1
    }
  }
  Console.println("remove: removed '" + name + "' from [" + table + "] in " + mfPath)

  if noRestore {
    return 0
  }
  runRestore(mfPath, false)
}

// `lyric add <name>[@<version>] [--path <p>] [--git <url> [--tag|--rev|--branch <ref>] [--subdir <d>]]
//   [--nuget] [--manifest <m>] [--no-restore]` — add or update a dependency in the
// discovered manifest's [dependencies] (or [nuget]) table, then restore (#1973).
func cmdAdd(argv: in slice[String]): Int {
  var manifestArg: Option[String] = None
  var pathArg: Option[String] = None
  var gitArg: Option[String] = None
  var gitRefKind: String = ""    // "tag" | "rev" | "branch"
  var gitRef: String = ""
  var gitSubdir: String = ""
  var isNuget: Bool = false
  var noRestore: Bool = false
  var spec: Option[String] = None

  var i = 1
  while i < argv.length {
    val arg = argv[i]
    if arg == "--manifest" {
      if i + 1 < argv.length {
        manifestArg = Some(value = argv[i + 1])
        i += 2
      } else {
        printErr("add: --manifest requires an argument")
        return 1
      }
    } else if arg == "--path" {
      if i + 1 < argv.length {
        pathArg = Some(value = argv[i + 1])
        i += 2
      } else {
        printErr("add: --path requires an argument")
        return 1
      }
    } else if arg == "--git" {
      if i + 1 < argv.length {
        gitArg = Some(value = argv[i + 1])
        i += 2
      } else {
        printErr("add: --git requires an argument")
        return 1
      }
    } else if arg == "--tag" {
      if i + 1 < argv.length {
        gitRefKind = "tag"
        gitRef = argv[i + 1]
        i += 2
      } else {
        printErr("add: --tag requires an argument")
        return 1
      }
    } else if arg == "--rev" {
      if i + 1 < argv.length {
        gitRefKind = "rev"
        gitRef = argv[i + 1]
        i += 2
      } else {
        printErr("add: --rev requires an argument")
        return 1
      }
    } else if arg == "--branch" {
      if i + 1 < argv.length {
        gitRefKind = "branch"
        gitRef = argv[i + 1]
        i += 2
      } else {
        printErr("add: --branch requires an argument")
        return 1
      }
    } else if arg == "--subdir" {
      if i + 1 < argv.length {
        gitSubdir = argv[i + 1]
        i += 2
      } else {
        printErr("add: --subdir requires an argument")
        return 1
      }
    } else if arg == "--nuget" {
      isNuget = true
      i += 1
    } else if arg == "--no-restore" {
      noRestore = true
      i += 1
    } else if rejectUnknownOption("add", arg) {
      return 1
    } else {
      match spec {
        case None -> {
          spec = Some(value = arg)
          i += 1
        }
        case Some(_) -> {
          printErr("add: unexpected extra argument '" + arg + "'")
          return 1
        }
      }
    }
  }

  val rawSpec = match spec {
    case Some(s) -> s
    case None -> {
      printErr("add: missing <name>[@version]")
      printUsage()
      return 1
    }
  }

  // Split `name@version`.
  var name = rawSpec
  var version = ""
  match Str.indexOf(rawSpec, "@") {
    case Some(at) -> {
      name = Str.substring(rawSpec, 0, at)
      version = Str.substring(rawSpec, at + 1, Str.length(rawSpec) - at - 1)
    }
    case None -> ()
  }
  if Str.length(name) == 0 {
    printErr("add: empty dependency name")
    return 1
  }

  // Validate mutually-exclusive source selectors.
  val hasPath = match pathArg { case Some(_) -> true; case None -> false }
  val hasGit = match gitArg { case Some(_) -> true; case None -> false }
  if hasPath and hasGit {
    printErr("add: --path and --git are mutually exclusive")
    return 1
  }
  if isNuget and (hasPath or hasGit) {
    printErr("add: --nuget cannot be combined with --path/--git")
    return 1
  }
  if gitRefKind != "" and not hasGit {
    printErr("add: --tag/--rev/--branch require --git")
    return 1
  }
  if Str.length(gitSubdir) > 0 and not hasGit {
    printErr("add: --subdir requires --git")
    return 1
  }
  if Str.length(version) > 0 and (hasPath or hasGit) {
    printErr("add: @version cannot be combined with --path/--git")
    return 1
  }

  // Reject double-quote and backslash characters in path/URL values: they are
  // embedded directly in a TOML basic-string RHS and would produce malformed
  // TOML.  On Windows, use forward slashes in --path values (they work on
  // .NET and avoid the backslash-as-escape-sequence ambiguity in TOML strings).
  match pathArg {
    case Some(p) -> {
      if Str.contains(p, "\"") {
        printErr("add: --path value must not contain double-quote characters")
        return 1
      }
      if Str.contains(p, "\\") {
        printErr(
          "add: --path value contains backslashes; use forward slashes instead (they work on all platforms in TOML strings)"
        )
        return 1
      }
    }
    case None -> ()
  }
  match gitArg {
    case Some(url) -> {
      if Str.contains(url, "\"") {
        printErr("add: --git URL must not contain double-quote characters")
        return 1
      }
    }
    case None -> ()
  }
  // The git ref (--tag/--rev/--branch) and --subdir are embedded in the TOML
  // RHS too, so they get the same double-quote guard against malformed/injected TOML.
  if gitRefKind != "" {
    if Str.contains(gitRef, "\"") {
      printErr("add: --" + gitRefKind + " value must not contain double-quote characters")
      return 1
    }
  }
  if Str.length(gitSubdir) > 0 {
    if Str.contains(gitSubdir, "\"") {
      printErr("add: --subdir value must not contain double-quote characters")
      return 1
    }
  }

  // Build the git-form RHS outside of the match so the appends are readable.
  var gitTomlRhs = ""
  match gitArg {
    case Some(url) -> {
      gitTomlRhs = "{ git = \"" + url + "\""
      if gitRefKind != "" {
        gitTomlRhs = gitTomlRhs + ", " + gitRefKind + " = \"" + gitRef + "\""
      }
      if Str.length(gitSubdir) > 0 {
        gitTomlRhs = gitTomlRhs + ", subdir = \"" + gitSubdir + "\""
      }
      gitTomlRhs = gitTomlRhs + " }"
    }
    case None -> ()
  }

  // Render the TOML right-hand side for the chosen source form.
  val rhs = match pathArg {
    case Some(p) -> "{ path = \"" + p + "\" }"
    case None -> match gitArg {
      case Some(_) -> gitTomlRhs
      case None -> "\"" + (if Str.length(version) > 0 { version } else { "*" }) + "\""
    }
  }

  val table = if isNuget { "nuget" } else { "dependencies" }

  val mfPath = match discoverManifest(manifestArg) {
    case Some(p) -> p
    case None -> {
      printErr("add: no lyric.toml found in this directory or any parent (use --manifest)")
      return 1
    }
  }
  val mfText = match File.readText(mfPath) {
    case Ok(t) -> t
    case Err(e) -> {
      printErr("add: " + IOError.message(e))
      return 1
    }
  }

  var updated = upsertTomlEntry(mfText, table, name, rhs)
  // Keep the file POSIX-clean: end with exactly one trailing newline.
  if not Str.endsWith(updated, "\n") {
    updated = updated + "\n"
  }

  // Guard: the edited manifest must still parse before we commit it to disk.
  match Mf.parseManifest(updated, mfPath) {
    case Ok(_) -> ()
    case Err(e) -> {
      printErr("add: refusing to write — resulting manifest is invalid: " + Mf.ManifestError.message(e))
      return 1
    }
  }
  match File.writeText(mfPath, updated) {
    case Ok(_) -> ()
    case Err(e) -> {
      printErr("add: could not write " + mfPath + ": " + IOError.message(e))
      return 1
    }
  }
  Console.println("add: " + name + " = " + rhs + " -> [" + table + "] in " + mfPath)

  if noRestore {
    return 0
  }
  runRestore(mfPath, false)
}

func cmdRestore(argv: in slice[String]): Int {
  var manifestArg: Option[String] = None
  var lockedMode = false
  var generateShims = false
  var forceShims = false
  var restoreTarget = ""
  var requestedTriple = ""
  val updates: List[String] = newList()

  var i = 1
  while i < argv.length {
    val arg = argv[i]
    if arg == "--update" {
      if i + 1 < argv.length {
        updates.add(argv[i + 1])
        i += 2
      } else {
        printErr("restore: --update requires a dependency name")
        return 1
      }
    } else if arg == "--manifest" {
      if i + 1 < argv.length {
        manifestArg = Some(value = argv[i + 1])
        i += 2
      } else {
        printErr("restore: --manifest requires an argument")
        return 1
      }
    } else if arg == "--target" {
      if i + 1 < argv.length and (argv[i + 1] == "dotnet" or argv[i + 1] == "jvm" or argv[i + 1] == "native") {
        restoreTarget = argv[i + 1]
        i += 2
      } else {
        printErr("restore: --target requires one of dotnet, jvm, native")
        return 1
      }
    } else if arg == "--triple" {
      if i + 1 < argv.length {
        requestedTriple = argv[i + 1]
        i += 2
      } else {
        printErr("restore: --triple requires a target triple")
        return 1
      }
    } else if arg == "--locked" {
      lockedMode = true
      i += 1
    } else if arg == "--generate-npm-shims" {
      generateShims = true
      i += 1
    } else if arg == "--force" {
      forceShims = true
      i += 1
    } else if rejectUnknownOption("restore", arg) {
      return 1
    } else {
      printErr("restore: unexpected argument '" + arg + "'")
      return 1
    }
  }
  if forceShims and not generateShims {
    printErr("restore: --force applies to --generate-npm-shims only")
    return 1
  }
  if lockedMode and updates.count > 0 {
    printErr("restore: --update changes lyric.lock, which --locked forbids; use one or the other")
    return 1
  }

  val mfPath = match discoverManifest(manifestArg) { case Some(p) -> p; case None -> "lyric.toml" }

  val noCarried: Map[String, String] = newMap()
  val rc = runRestoreWith(mfPath, lockedMode, updates, noCarried, restoreTarget, requestedTriple)
  if rc != 0 or not generateShims {
    return rc
  }
  val mfText = match File.readText(mfPath) {
    case Ok(text) -> text
    case Err(e) -> {
      printErr("restore: " + IOError.message(e))
      return 1
    }
  }
  match Mf.parseManifest(mfText, mfPath) {
    case Ok(m) -> generateNpmShims(m, Path.dirname(mfPath), forceShims)
    case Err(e) -> {
      printErr("restore: " + Mf.ManifestError.message(e))
      1
    }
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §10a. Maven artifact restore helpers
// ─────────────────────────────────────────────────────────────────────────────
// Escape a string value for embedding in a JSON string literal.
pub func jsonEscape(s: in String): String {
  Str.replace(Str.replace(s, "\\", "\\\\"), "\"", "\\\"")
}

// Find lyric-resolver.jar.  Search order:
//   1. LYRIC_MAVEN_RESOLVER env var (exact path to the jar)
//   2. <appBaseDir>/lyric-resolver.jar  (installed beside the lyric binary)
//   3. <appBaseDir>/../lyric-resolver.jar  (one level up — common dev layout)
//   4. $HOME/.lyric/tools/lyric-resolver.jar  (user-local install)
func findMavenResolverJar(): Option[String] {
  match Environment.getVar("LYRIC_MAVEN_RESOLVER") {
    case Ok(p) -> {
      if File.fileExists(p) {
        return Some(value = p)
      } else {
        printErr("restore: warning: LYRIC_MAVEN_RESOLVER=" + p + " does not exist; falling back to default search locations")
      }
    }
    case Err(_) -> ()
  }
  val base = Environment.appBaseDirectory()
  val c1 = Path.join(base, "lyric-resolver.jar")
  if File.fileExists(c1) {
    return Some(value = c1)
  }
  val c2 = Path.join(Path.dirname(base), "lyric-resolver.jar")
  if File.fileExists(c2) {
    return Some(value = c2)
  }
  val home = Environment.getVarOrDefault("HOME", "")
  if home.length > 0 {
    val c3 = Path.join(Path.join(Path.join(home, ".lyric"), "tools"), "lyric-resolver.jar")
    if File.fileExists(c3) {
      return Some(value = c3)
    }
  }
  None
}

// Build the JSON request body for lyric-resolver.jar's stdin protocol.
pub func buildMavenResolverRequest(maven: in Mf.MavenSection, cacheDir: in String, outputDir: in String): String {
  var coords = "["
  var ci = 0
  while ci < maven.entries.count {
    val e = maven.entries[ci]
    if ci > 0 {
      coords = coords + ","
    }
    coords = coords + "{\"group\":\"" + jsonEscape(e.group) + "\",\"artifact\":\"" + jsonEscape(e.artifact) +
      "\",\"version\":\"" +
      jsonEscape(e.version) +
      "\"}"
    ci += 1
  }
  coords = coords + "]"
  var repos = "["
  var ri = 0
  while ri < maven.repositories.count {
    val r = maven.repositories[ri]
    if ri > 0 {
      repos = repos + ","
    }
    repos = repos + "\"" + jsonEscape(r) + "\""
    ri += 1
  }
  repos = repos + "]"
  val jvStr = match maven.javaVersion { case Some(jv) -> "\"" + jsonEscape(jv) + "\""; case None -> "null" }
  "{\"coordinates\":" + coords + ",\"repositories\":" + repos + ",\"javaVersion\":" + jvStr + ",\"cacheDir\":\"" +
    jsonEscape(cacheDir) +
    "\",\"outputDir\":\"" +
    jsonEscape(outputDir) +
    "\"}"
}

// Extract all `jarPath` values from lyric-resolver.jar's JSON array output.
// Uses structural splitting rather than a full JSON parser: `jarPath` values
// are file-system paths that cannot contain `"` on any supported platform.
//
// Tolerant of arbitrary JSON-insignificant whitespace between the `"jarPath"`
// key and its value's opening quote — i.e. both the resolver's native
// compact output (`"jarPath":"..."`) and a pretty-printed response
// (`"jarPath": "..."`, extra spaces/newlines) resolve correctly (#4723).
// Deliberately NOT implemented via `Yaml.parseJson` + a `Yaml.YSequence`
// pattern match: that cross-package (this package consuming
// `Std.Yaml.YamlValue` from the stdlib bundle, mirroring the restored-
// dependency setup) match crashes at runtime with `Field not found:
// 'Std.Yaml.YamlValue_YSequence.items'` — see #4726 (a compiler bug in
// cross-package union-case field resolution, confirmed via CI on a prior
// attempt at this exact fix). Do not reintroduce that pattern here until
// #4726 is resolved.
pub func extractMavenJarPaths(jsonOutput: in String): List[String] {
  val paths: List[String] = newList()
  val pieces = Str.split(jsonOutput, "\"jarPath\"")
  var pi = 1
  while pi < pieces.length {
    val piece = pieces[pi]
    // Skip a ':' then any run of whitespace before the value's opening
    // quote.  A piece that doesn't start with ':' is a false-positive split
    // — e.g. `"jarPath"` occurring as a string VALUE elsewhere in the
    // document rather than as this key — and is skipped rather than
    // misparsed.
    var idx = 0
    if idx < piece.length and Str.charAtOrReplacement(piece, idx) == ':' {
      idx += 1
      while idx < piece.length and Ch.isAsciiWhiteSpace(Str.charAtOrReplacement(piece, idx)) {
        idx += 1
      }
      if idx < piece.length and Str.charAtOrReplacement(piece, idx) == '"' {
        idx += 1
        val afterOpenQuote = piece.substring(idx, piece.length - idx)
        match Str.indexOf(afterOpenQuote, "\"") {
          case None -> ()
          case Some(closeIdx) -> {
            val raw = Str.substring(afterOpenQuote, 0, closeIdx)
            if raw.length > 0 {
              val unescaped = Str.replace(Str.replace(raw, "\\\\", "\\"), "\\\"", "\"")
              paths.add(unescaped)
            }
          }
        }
      }
    }
    pi += 1
  }
  paths
}

// `[maven]` entries with what the restore should say about them.
record TransitiveMaven {
  section: Mf.MavenSection
  notes: List[String]
}

/// `[nuget]` entries with what `lyric restore` should say about them: version overrides, and dependency
/// manifests that could not be read.  Collecting prints nothing, so a build that only asks whether a restore
/// is needed stays quiet (#10590).
pub record TransitiveNuget {
  pub entries: List[Mf.NugetEntry]
  pub notes: List[String]
}

// The `[maven]` artifacts a JVM build of `manifest` needs: its own entries
// plus those of every workspace and path dependency it reaches, transitively
// (docs/38 §4, D073).  A library declares its native boundary once and its
// consumers need not repeat it: an application gets grpc-java through
// `lyric-grpc` (#7378).  The nearest declaration of a `group:artifact`
// wins (the manifest itself, then its direct dependencies, and so on,
// breadth first, as Maven mediates versions); a farther one naming another
// version is reported and ignored.  Repositories are the union of every
// declaration's; the Java version is the manifest's own.  A registry or git
// dependency contributes nothing here: it has no local manifest to read.
func collectTransitiveMaven(manifest: in Mf.Manifest, mfDir: in String): TransitiveMaven {
  val entries: List[Mf.MavenEntry] = newList()
  val entryOwners: List[String] = newList()
  val repositories: List[String] = newList()
  val rootName = manifest.packageSection.name
  val notes: List[String] = newList()
  addMavenDeclarations(manifest, rootName, entries, entryOwners, repositories, notes)
  val wsCtx: Option[Ws.WorkspaceContext] = Ws.findWorkspaceRoot(mfDir)
  val lf = lockFileOf(mfDir, wsCtx)
  val visited: List[String] = newList()
  visited.add(canonicalDir(mfDir))
  val queue: List[String] = newList()
  enqueueLocalDeps(manifest, mfDir, wsCtx, lf, visited, queue)
  var qi = 0
  while qi < queue.count {
    val depDir = queue[qi]
    qi += 1
    match dependencyManifest(depDir, "[maven]", notes) {
      case Some(depMf) -> {
        addMavenDeclarations(depMf, depMf.packageSection.name, entries, entryOwners, repositories, notes)
        enqueueLocalDeps(depMf, depDir, wsCtx, lf, visited, queue)
      }
      case None -> ()
    }
  }
  if repositories.count == 0 {
    repositories.add("central")
  }
  val javaVersion = match manifest.maven { case Some(m) -> m.javaVersion; case None -> None }
  TransitiveMaven(
    section = Mf.MavenSection(entries = entries, repositories = repositories, javaVersion = javaVersion),
    notes = notes
  )
}

// The manifest of the local dependency at `depDir`, or `None` with a warning in `notes`: its `table` entries are
// then missing from the restore.
func dependencyManifest(depDir: in String, table: in String, notes: in List[String]): Option[Mf.Manifest] {
  val depToml = Path.join(depDir, "lyric.toml")
  match File.readText(depToml) {
    case Err(e) -> {
      notes.add(unreadDependencyWarning(depToml, IOError.message(e), table))
      None
    }
    case Ok(depText) -> match Mf.parseManifest(depText, depToml) {
      case Err(e) -> {
        notes.add(unreadDependencyWarning(depToml, Mf.ManifestError.message(e), table))
        None
      }
      case Ok(depMf) -> Some(value = depMf)
    }
  }
}

func unreadDependencyWarning(path: in String, reason: in String, table: in String): String {
  "restore: warning: cannot read the dependency manifest " + path + " (" + reason + "); its " + table +
    " entries and those of its dependencies are not included"
}

func addMavenDeclarations(
  mf: in Mf.Manifest,
  owner: in String,
  entries: in List[Mf.MavenEntry],
  entryOwners: in List[String],
  repositories: in List[String],
  notes: in List[String],
): Unit {
  match mf.maven {
    case None -> ()
    case Some(m) -> {
      for e in m.entries {
        var existing = -1
        var ei = 0
        while ei < entries.count {
          if entries[ei].group == e.group and entries[ei].artifact == e.artifact {
            existing = ei
          }
          ei += 1
        }
        if existing < 0 {
          entries.add(e)
          entryOwners.add(owner)
        } else if entries[existing].version != e.version {
          notes.add(
            "restore: note: " + e.group + ":" + e.artifact + " " + e.version + " (from " + owner + ") overridden by " +
              entries[existing].version +
              " (from " +
              entryOwners[existing] +
              ")"
          )
        }
      }
      for r in m.repositories {
        var have = false
        for known in repositories {
          if known == r {
            have = true
          }
        }
        if not have {
          repositories.add(r)
        }
      }
    }
  }
}

// The `[nuget]` packages a .NET build of `manifest` needs: its own entries plus
// those of every workspace and path dependency it reaches (docs/38 §4, D073),
// mediated as `collectTransitiveMaven` mediates `[maven]`: the nearest
// declaration of a package id wins (ids compare without case), and a farther
// one naming another version is reported and ignored.
pub func collectTransitiveNuget(manifest: in Mf.Manifest, mfDir: in String): TransitiveNuget {
  val entries: List[Mf.NugetEntry] = newList()
  val entryOwners: List[String] = newList()
  val notes: List[String] = newList()
  addNugetDeclarations(manifest, manifest.packageSection.name, entries, entryOwners, notes)
  val wsCtx: Option[Ws.WorkspaceContext] = Ws.findWorkspaceRoot(mfDir)
  val lf = lockFileOf(mfDir, wsCtx)
  val visited: List[String] = newList()
  visited.add(canonicalDir(mfDir))
  val queue: List[String] = newList()
  enqueueLocalDeps(manifest, mfDir, wsCtx, lf, visited, queue)
  var qi = 0
  while qi < queue.count {
    val depDir = queue[qi]
    qi += 1
    match dependencyManifest(depDir, "[nuget]", notes) {
      case Some(depMf) -> {
        addNugetDeclarations(depMf, depMf.packageSection.name, entries, entryOwners, notes)
        enqueueLocalDeps(depMf, depDir, wsCtx, lf, visited, queue)
      }
      case None -> ()
    }
  }
  TransitiveNuget(entries = entries, notes = notes)
}

func addNugetDeclarations(
  mf: in Mf.Manifest,
  owner: in String,
  entries: in List[Mf.NugetEntry],
  entryOwners: in List[String],
  notes: in List[String],
): Unit {
  match mf.nuget {
    case None -> ()
    case Some(n) -> {
      for e in n.entries {
        var existing = -1
        var ei = 0
        while ei < entries.count {
          if entries[ei].name.toLower() == e.name.toLower() {
            existing = ei
          }
          ei += 1
        }
        if existing < 0 {
          entries.add(e)
          entryOwners.add(owner)
        } else if entries[existing].version != e.version {
          notes.add(
            "restore: note: " + e.name + " " + e.version + " (from " + owner + ") overridden by " + entries[existing].version +
              " (from " +
              entryOwners[existing] +
              ")"
          )
        }
      }
    }
  }
}

// `dir` with `.` and `..` segments resolved, so one dependency reached along
// two relative routes (`../lyric-web`, `lyric-ws/../lyric-web`) is visited
// once and a dependency cycle ends.
func canonicalDir(rawDir: in String): String {
  val dir = Str.replace(rawDir, "\\", "/")
  val parts: List[String] = newList()
  for seg in Str.split(dir, "/") {
    if seg == ".." {
      if parts.count > 0 and parts[parts.count - 1] != ".." and parts[parts.count - 1].length > 0 {
        parts.removeAt(parts.count - 1)
      } else {
        parts.add(seg)
      }
    } else if seg != "." and not (seg.length == 0 and parts.count > 0) {
      parts.add(seg)
    }
  }
  var joined = ""
  var pi = 0
  while pi < parts.count {
    joined = if pi == 0 { parts[pi] } else { joined + "/" + parts[pi] }
    pi += 1
  }
  if joined.length == 0 {
    "."
  } else if dir.startsWith("/") and not joined.startsWith("/") {
    "/" + joined
  } else {
    joined
  }
}

// Append the directories of `mf`'s workspace, path and restored git
// dependencies that have not been visited yet.
func enqueueLocalDeps(
  mf: in Mf.Manifest,
  mfDir: in String,
  wsCtx: in Option[Ws.WorkspaceContext],
  lf: in LF.LockFile,
  visited: in List[String],
  queue: in List[String],
): Unit {
  for dep in mf.deps {
    val dir = match linkedDepDir(dep, mfDir, wsCtx, lf) { case Some(d) -> d; case None -> "" }
    if dir.length > 0 {
      val full = canonicalDir(dir)
      var seen = false
      for v in visited {
        if v == full {
          seen = true
        }
      }
      if not seen {
        visited.add(full)
        queue.add(full)
      }
    }
  }
}

// Download the Maven JARs a JVM build of the manifest needs (its own and its
// local dependencies', `collectTransitiveMaven`) and write their paths to
// <mfDir>/target/restore/jvm-classpath.txt (one path per line).
// Returns 0 on success, 1 on error.  No-op when nothing declares [maven].
func restoreMavenJars(manifest: in Mf.Manifest, mfDir: in String): Int {
  val collected = collectTransitiveMaven(manifest, mfDir)
  for note in collected.notes {
    Console.println(note)
  }
  val maven = collected.section
  if maven.entries.count == 0 {
    return 0
  }
  val resolverJar = match findMavenResolverJar() {
    case None -> {
      Console.println(
        "restore: note: Maven dependencies declared but lyric-resolver.jar not found; " +
          "JVM builds will skip Maven artifacts"
      )
      Console.println("  Set LYRIC_MAVEN_RESOLVER=/path/to/lyric-resolver.jar or place it beside the lyric binary")
      return 0
    }
    case Some(j) -> j
  }
  val home = Environment.getVarOrDefault("HOME", "")
  val cacheDir = if home.length > 0 { Path.join(Path.join(home, ".m2"), "repository") } else { Path.join(mfDir, ".m2") }
  val outputDir = Path.join(Path.join(mfDir, "target"), "restore")
  match File.createDir(outputDir) {
    case Err(e) -> {
      printErr("restore: cannot create " + outputDir + ": " + IOError.message(e))
      return 1
    }
    case Ok(_) -> ()
  }
  val requestJson = buildMavenResolverRequest(maven, cacheDir, outputDir)
  Console.println("restore: downloading Maven artifacts ...")
  val javaArgs: List[String] = newList()
  javaArgs.add("-jar")
  javaArgs.add(resolverJar)
  val captureResult = ProcessCapture.runCaptureWithDiagnosticsTimeout("java", javaArgs, requestJson, 300000)
  if captureResult.timedOut {
    // #7107: .github/workflows/ci.yml's "lyric-aws-secrets suite on JVM"
    // step matches this exact "Maven resolver timed out" substring to
    // decide whether a restore failure is the known large-manifest timeout
    // (worth retrying) or a genuine error (fail fast, don't retry).
    // Rewording this message without updating that CI step's retry
    // condition silently turns every future timeout into an immediate,
    // non-retried CI failure.
    printErr("restore: Maven resolver timed out after 300 seconds")
    return 1
  }
  if captureResult.exitCode != 0 {
    printErr("restore: Maven resolver exited with code " + toString(captureResult.exitCode))
    if captureResult.stderr.length > 0 {
      printErr(captureResult.stderr)
    }
    return 1
  }
  val jarPaths = extractMavenJarPaths(captureResult.stdout)
  if jarPaths.count == 0 and maven.entries.count > 0 {
    printErr(
      "restore: warning: Maven resolver reported 0 resolved JARs for " + toString(maven.entries.count) +
        " declared coordinates — check resolver output above for errors; verify coordinates and network connectivity"
    )
  }
  var classpathText = ""
  var ji = 0
  while ji < jarPaths.count {
    if ji > 0 {
      classpathText = classpathText + "\n"
    }
    classpathText = classpathText + jarPaths[ji]
    ji += 1
  }
  val classpathFile = Path.join(outputDir, "jvm-classpath.txt")
  match File.writeText(classpathFile, classpathText) {
    case Err(e) -> {
      printErr("restore: cannot write " + classpathFile + ": " + IOError.message(e))
      return 1
    }
    case Ok(_) -> ()
  }
  Console.println("restore: " + toString(jarPaths.count) + " Maven artifact(s) resolved")
  0
}

// ─────────────────────────────────────────────────────────────────────────────
// §10.n. NPM dependencies (docs/35 section 9)
// ─────────────────────────────────────────────────────────────────────────────
/// The `package.json` `lyric restore` hands to the package manager: one
/// `dependencies` entry per `[npm]` row.  `private` keeps an accidental
/// `npm publish` from the install directory from ever succeeding.
pub func buildNpmPackageJson(npm: in Mf.NpmSection): String {
  var deps = ""
  var i = 0
  while i < npm.entries.count {
    val e = npm.entries[i]
    if i > 0 {
      deps = deps + ",\n"
    }
    deps = deps + "    \"" + jsonEscape(e.name) + "\": \"" + jsonEscape(e.version) + "\""
    i += 1
  }
  "{\n  \"name\": \"lyric-npm-deps\",\n  \"private\": true,\n  \"lyricManager\": \"" + npm.manager +
    "\",\n  \"dependencies\": {\n" +
    deps +
    "\n  }\n}\n"
}

/// The argument list for installing the declared packages into `installDir`
/// with `manager` (`npm`, `pnpm` or `yarn`).  Every manager is told not to run
/// a dependency's install hooks, which would execute arbitrary code during a
/// restore, and to use `registry` when one is set.
pub func npmInstallArgs(manager: in String, installDir: in String, registry: in String): List[String] {
  val args: List[String] = newList()
  args.add("install")
  if manager == "pnpm" {
    args.add("--dir")
    args.add(installDir)
    args.add("--ignore-scripts")
    // CI sets CI=true, which makes pnpm demand an existing lockfile.
    args.add("--no-frozen-lockfile")
  } else if manager == "yarn" {
    args.add("--cwd")
    args.add(installDir)
    args.add("--ignore-scripts")
    args.add("--non-interactive")
    args.add("--no-progress")
  } else {
    args.add("--prefix")
    args.add(installDir)
    args.add("--ignore-scripts")
    args.add("--no-audit")
    args.add("--no-fund")
  }
  if registry != "" {
    args.add("--registry")
    args.add(registry)
  }
  args
}

/// The `@axiom` header every shim opens with.
pub func npmShimAxiom(e: in Mf.NpmEntry): String {
  "@axiom(\"from npm " + e.name + " " + e.version + "\")"
}

/// The scaffold `lyric restore` writes for a package that has no shim yet:
/// the trust-tier header and the package declaration, ready for the author to
/// add `extern func` declarations (docs/35 section 9.3, hand-authored in v1).
pub func npmShimStub(e: in Mf.NpmEntry): String {
  npmShimAxiom(e) + "\npackage " + e.ident + "\n"
}

/// `""` when an existing shim still opens with its `@axiom("from npm <name> ...")` header
/// (B0063 otherwise): the annotation is what places the file in the
/// `_kernel` trust tier, so a shim that lost it must not be treated as
/// restored.
pub func npmShimProblem(text: in String, e: in Mf.NpmEntry): String {
  val prefix = "@axiom(\"from npm " + e.name + " "
  if Str.startsWith(Str.trimStart(text), prefix) {
    ""
  } else {
    "B0063: " + Mf.npmShimFileName(e.name) + " lost its @axiom(\"from npm " + e.name +
      " ...\") header; restore will not use it as the shim for this package"
  }
}

/// An `@wasmImport("npm:<package>")` extern of a shim: the package it reaches
/// and the exported name it binds.
pub record NpmShimImport {
  pkgName: String
  symbol: String
}

/// The NPM imports a shim declares, in source order.
pub func npmShimImports(shimSource: in String): List[NpmShimImport] {
  val found: List[NpmShimImport] = newList()
  val pr = Parser.parse(shimSource)
  for item in pr.file.items {
    match item.kind {
      case IExternFunc(d) -> match Parser.findAnnotation(item.annotations, "wasmImport") {
        case Some(a) -> match Parser.annotationLeadingString(a) {
          case Some(m) -> {
            if Str.startsWith(m, "npm:") {
              found.add(NpmShimImport(pkgName = Str.substring(m, 4), symbol = d.symbol))
            }
          }
          case None -> ()
        }
        case None -> ()
      }
      case _ -> ()
    }
  }
  found
}

/// `B0061` messages: the `[npm]` packages that have no shim file under
/// `_extern_npm/`.
pub func npmMissingShims(npm: in Mf.NpmSection, mfDir: in String): List[String] {
  val problems: List[String] = newList()
  for e in npm.entries {
    val shimPath = Path.join(Path.join(mfDir, "_extern_npm"), Mf.npmShimFileName(e.name))
    if not File.fileExists(shimPath) {
      problems.add(
        "error[B0061]: \"" + e.name + "\" is declared in [npm] but has no shim at " + shimPath + "; run `lyric restore`"
      )
    }
  }
  problems
}

/// One line of the export probe: the names a package exports, or why it
/// could not be loaded.
pub record NpmProbeRow {
  pkgName: String
  exports: List[String]
  error: String
}

/// The probe script: loads each package named on the command line and prints
/// `<package>\t<export>,<export>...` (or `<package>\t!<message>`).  It lives
/// beside `node_modules` so bare specifiers resolve against the restored packages.
pub func npmProbeScript(): String {
  r"import Module, { createRequire, syncBuiltinESMExports } from 'node:module';
void process.stdout;
void process.stderr;
const req = createRequire(import.meta.url);
const deny = (mod) => function() { throw new Error(mod + ' is disabled in lyric-npm-probe'); };
for (const modName of ['node:child_process', 'node:net', 'node:http', 'node:https', 'node:tls', 'node:dgram', 'node:dns', 'node:worker_threads']) {
  try {
    const m = req(modName);
    for (const k of Object.keys(m)) {
      if (typeof m[k] === 'function') {
        const origProto = m[k].prototype;
        const fn = deny(modName + '.' + k);
        if (origProto) fn.prototype = origProto;
        try { m[k] = fn; } catch {}
      }
    }
  } catch {}
}
for (const fsMod of ['node:fs', 'node:fs/promises']) {
  try {
    const fs = req(fsMod);
    for (const k of ['writeFile', 'writeFileSync', 'appendFile', 'appendFileSync', 'unlink', 'unlinkSync', 'rm', 'rmSync', 'rmdir', 'rmdirSync', 'mkdir', 'mkdirSync', 'rename', 'renameSync', 'copyFile', 'copyFileSync', 'chmod', 'chmodSync', 'chown', 'chownSync', 'truncate', 'truncateSync', 'createWriteStream', 'symlink', 'symlinkSync', 'link', 'linkSync']) {
      if (k in fs) {
        try { fs[k] = deny(fsMod + '.' + k); } catch {}
      }
    }
  } catch {}
}
try { syncBuiltinESMExports(); } catch {}
try { process.dlopen = deny('process.dlopen'); } catch {}
try { process.binding = deny('process.binding'); } catch {}
try { process._linkedBinding = deny('process._linkedBinding'); } catch {}
if (typeof globalThis.fetch === 'function') {
  globalThis.fetch = () => Promise.reject(new Error('network disabled in lyric-npm-probe'));
}
if (typeof globalThis.WebSocket === 'function') {
  globalThis.WebSocket = deny('WebSocket');
}
const [, , ...pkgs] = process.argv;
for (const p of pkgs) {
  try {
    if (p.startsWith('.') || p.startsWith('/') || p.includes('\\') || p.includes('..')) {
      throw new Error('invalid package specifier');
    }
    const m = await import(p);
    const names = new Set(Object.keys(m));
    const d = m.default;
    if (d !== null && (typeof d === 'object' || typeof d === 'function')) {
      for (const k of Object.keys(d)) names.add(k);
    }
    console.log(p + '\t' + [...names].join(','));
  } catch (e) {
    console.log(p + '\t!' + String(e && e.message).split('\n')[0]);
  }
}
"
}

pub func parseNpmProbeOutput(stdout: in String): List[NpmProbeRow] {
  val rows: List[NpmProbeRow] = newList()
  for line in Str.split(stdout, "\n") {
    val tab = Str.indexOfRaw(line, "\t")
    if tab > 0 {
      val pkg = Str.substring(line, 0, tab)
      val rest = Str.substring(line, tab + 1)
      if Str.startsWith(rest, "!") {
        rows.add(NpmProbeRow(pkgName = pkg, exports = newList(), error = Str.substring(rest, 1)))
      } else {
        val names: List[String] = newList()
        for n in Str.split(rest, ",") {
          if n.length > 0 {
            names.add(n)
          }
        }
        rows.add(NpmProbeRow(pkgName = pkg, exports = names, error = ""))
      }
    }
  }
  rows
}

/// `B0062` messages: the shim imports whose package, per `rows`, is missing or
/// does not export the bound name.  Packages the probe did not cover are skipped.
pub func npmMissingSymbols(imports: in List[NpmShimImport], rows: in List[NpmProbeRow]): List[String] {
  val problems: List[String] = newList()
  for imp in imports {
    for row in rows {
      if row.pkgName == imp.pkgName {
        if row.error.length > 0 {
          problems.add(
            "error[B0062]: the NPM package \"" + imp.pkgName + "\" could not be loaded: " + row.error + " (run `lyric restore`)"
          )
        } else if not row.exports.contains(imp.symbol) {
          problems.add(
            "error[B0062]: the NPM package \"" + imp.pkgName + "\" has no export \"" + imp.symbol + "\" (its exports: " +
              Str.joinList(", ", row.exports) +
              ")"
          )
        }
      }
    }
  }
  problems
}

/// The `[npm]` build checks (docs/35 section 9.4): `B0061` for a package with
/// no shim, `B0062` for a shim import the installed package does not export.
/// Empty when the manifest has no `[npm]` packages.
pub func checkNpmShims(manifest: in Mf.Manifest, mfDir: in String): List[String] {
  val npm = match manifest.npm { case Some(n) -> n; case None -> return newList() }
  val problems = npmMissingShims(npm, mfDir)
  if problems.count > 0 {
    return problems
  }
  val declared: Map[String, Bool] = newMap()
  for e in npm.entries {
    declared.add(e.name, true)
  }
  val imports: List[NpmShimImport] = newList()
  for e in npm.entries {
    val shimPath = Path.join(Path.join(mfDir, "_extern_npm"), Mf.npmShimFileName(e.name))
    match File.readText(shimPath) {
      case Err(err) -> problems.add("error: cannot read the NPM shim " + shimPath + ": " + IOError.message(err))
      case Ok(text) -> {
        for imp in npmShimImports(text) {
          if declared.containsKey(imp.pkgName) {
            imports.add(imp)
          }
        }
      }
    }
  }
  if problems.count > 0 or imports.count == 0 {
    return problems
  }
  val installDir = Path.join(Path.join(mfDir, "target"), "npm")
  val scriptPath = Path.join(installDir, "lyric-npm-probe.mjs")
  match File.writeText(scriptPath, npmProbeScript()) {
    case Err(err) -> {
      problems.add("error[B0060]: cannot write " + scriptPath + ": " + IOError.message(err) + "; run `lyric restore`")
      return problems
    }
    case Ok(_) -> ()
  }
  val pkgs: List[String] = newList()
  val seen: Map[String, Bool] = newMap()
  pkgs.add(scriptPath)
  for imp in imports {
    if not seen.containsKey(imp.pkgName) {
      seen.add(imp.pkgName, true)
      pkgs.add(imp.pkgName)
    }
  }
  val r = ProcessCapture.runCaptureWithDiagnosticsTimeout("node", pkgs, "", 60000)
  if r.exitCode != 0 {
    problems.add(
      "error[B0062]: node could not probe the installed NPM packages (exit " + toString(r.exitCode) + "): " + r.stderr
    )
    return problems
  }
  npmMissingSymbols(imports, parseNpmProbeOutput(r.stdout))
}

/// `B0064` messages: the `npm:<package>` imports in `sources` (project package
/// sources) that name a package `[npm]` does not declare.  A host-supplied
/// module that is not an NPM package takes a plain module name instead.
pub func npmUndeclaredImports(npm: in Option[Mf.NpmSection], sources: in List[String]): List[String] {
  val declared: Map[String, Bool] = newMap()
  match npm {
    case Some(n) -> {
      for e in n.entries {
        declared.add(e.name, true)
      }
    }
    case None -> ()
  }
  val problems: List[String] = newList()
  val seen: Map[String, Bool] = newMap()
  for src in sources {
    if Str.contains(src, "npm:") {
      for imp in npmShimImports(src) {
        if not declared.containsKey(imp.pkgName) and not seen.containsKey(imp.pkgName) {
          seen.add(imp.pkgName, true)
          problems.add(
            "error[B0064]: the project imports the NPM package \"" + imp.pkgName + "\" (@wasmImport(\"npm:" + imp.pkgName +
              "\")) but [npm] does not declare it"
          )
        }
      }
    }
  }
  problems
}

/// Whether `lyric build` should run the NPM restore first: the declared
/// packages are not all installed, or the generated `package.json` no longer
/// matches the `[npm]` table.
pub func npmRestoreNeeded(manifest: in Mf.Manifest, mfDir: in String): Bool {
  val npm = match manifest.npm { case Some(n) -> n; case None -> return false }
  if npm.entries.count == 0 {
    return false
  }
  val installDir = Path.join(Path.join(mfDir, "target"), "npm")
  match File.readText(Path.join(installDir, "package.json")) {
    case Err(_) -> return true
    case Ok(text) -> {
      if text != buildNpmPackageJson(npm) {
        return true
      }
    }
  }
  for e in npm.entries {
    val installed = Path.join(Path.join(Path.join(installDir, "node_modules"), e.name), "package.json")
    if not File.fileExists(installed) {
      return true
    }
  }
  false
}

/// Install the manifest's `[npm]` packages into `target/npm/node_modules/`
/// and scaffold a missing shim per package under `_extern_npm/`.  A failed
/// install or a package absent from `node_modules` afterwards is B0060; a
/// hand-edited shim that lost its `@axiom` header is B0063.
pub func restoreNpmPackages(manifest: in Mf.Manifest, mfDir: in String): Int {
  val npm = match manifest.npm { case Some(n) -> n; case None -> return 0 }
  if npm.entries.count == 0 {
    return 0
  }
  val installDir = Path.join(Path.join(mfDir, "target"), "npm")
  match File.createDir(installDir) {
    case Err(e) -> {
      printErr("restore: cannot create " + installDir + ": " + IOError.message(e))
      return 1
    }
    case Ok(_) -> ()
  }
  match File.writeText(Path.join(installDir, "package.json"), buildNpmPackageJson(npm)) {
    case Err(e) -> {
      printErr("restore: cannot write package.json: " + IOError.message(e))
      return 1
    }
    case Ok(_) -> ()
  }
  Console.println("restore: installing NPM packages with " + npm.manager + " ...")
  val captureResult = ProcessCapture.runCaptureWithDiagnosticsTimeout(
    npm.manager,
    npmInstallArgs(npm.manager, installDir, npm.registry),
    "",
    600000
  )
  if captureResult.timedOut {
    printErr("restore: B0060: " + npm.manager + " install timed out after 600 seconds")
    return 1
  }
  if captureResult.exitCode != 0 {
    printErr("restore: B0060: " + npm.manager + " install failed (exit " + toString(captureResult.exitCode) + ")")
    if captureResult.stderr.length > 0 {
      printErr(captureResult.stderr)
    }
    return 1
  }
  val shimDir = Path.join(mfDir, "_extern_npm")
  var i = 0
  while i < npm.entries.count {
    val e = npm.entries[i]
    i += 1
    val installed = Path.join(Path.join(Path.join(installDir, "node_modules"), e.name), "package.json")
    if not File.fileExists(installed) {
      printErr("restore: B0060: " + npm.manager + " install finished but \"" + e.name + "\" is not in node_modules")
      return 1
    }
    val shimPath = Path.join(shimDir, Mf.npmShimFileName(e.name))
    if File.fileExists(shimPath) {
      match File.readText(shimPath) {
        case Err(err) -> {
          printErr("restore: cannot read " + shimPath + ": " + IOError.message(err))
          return 1
        }
        case Ok(text) -> {
          val problem = npmShimProblem(text, e)
          if problem != "" {
            printErr("restore: " + problem)
            return 1
          }
        }
      }
    } else {
      match File.createDir(shimDir) {
        case Err(err) -> {
          printErr("restore: cannot create " + shimDir + ": " + IOError.message(err))
          return 1
        }
        case Ok(_) -> ()
      }
      match File.writeText(shimPath, npmShimStub(e)) {
        case Err(err) -> {
          printErr("restore: cannot write " + shimPath + ": " + IOError.message(err))
          return 1
        }
        case Ok(_) -> Console.println("restore: wrote shim scaffold " + shimPath)
      }
    }
  }
  Console.println("restore: " + toString(npm.entries.count) + " NPM package(s) installed")
  0
}

// Resolve and lock every dependency declared in the manifest at `mfPath`,
// writing `lyric.lock` (or verifying it under `lockedMode`).  Extracted from
// cmdRestore so `lyric build` can auto-restore when the lock is missing or
// stale.
// A lock entry's signing key id, "none" when it has none.
func keyText(key: in Option[String]): String {
  match key {
    case Some(k) -> k
    case None -> "none"
  }
}

func satellitesText(satellites: in List[LF.LockedSatellite]): String {
  var text = ""
  for s in satellites {
    text = text + (if text.length > 0 { "," } else { "" }) + s.triple + "=" + s.contentSha512
  }
  if text.length > 0 {
    text
  } else {
    "none"
  }
}

pub func runRestore(mfPath: in String, lockedMode: in Bool): Int {
  runRestoreFor(mfPath, lockedMode, "")
}

/// `runRestore` for a build `restoreTarget` (`dotnet`, `jvm`, `native`, or
/// empty for none given, which restores for every target).  Only a JVM build
/// links Maven artifacts (docs/01 section 3.6), so the Maven resolver, which
/// needs a Java 21+ runtime, runs for `jvm` and for no target only.  Only a
/// .NET build links `[nuget]` packages, so for `jvm` and `native` the
/// `dotnet restore` is skipped unless the project has registry dependencies,
/// whose packages it also downloads to record their SHA-512 in `lyric.lock`
/// (the lock must not depend on the target) (#8836).
func runRestoreFor(mfPath: in String, lockedMode: in Bool, restoreTarget: in String): Int {
  val noUpdates: List[String] = newList()
  val noCarried: Map[String, String] = newMap()
  runRestoreWith(mfPath, lockedMode, noUpdates, noCarried, restoreTarget, "")
}

/// `runRestore`, accepting a new signing key for each generator in `updates`
/// (`--update`), and treating `carriedKeys` (dependency name to key id) as
/// pinned when `lyric.lock` has no entry, as after `lyric update` removed it.
func runRestoreWith(
  mfPath: in String,
  lockedMode: in Bool,
  updates: in List[String],
  carriedKeys: in Map[String, String],
  restoreTarget: in String,
  requestedTriple: in String,
): Int {
  val manifestOpt = match File.readText(mfPath) {
    case Ok(text) -> match Mf.parseManifest(text, mfPath) {
      case Ok(m) -> Some(value = m)
      case Err(_) -> None
    }
    case Err(_) -> None
  }
  if restoreTarget != "" {
    match manifestOpt {
      case Some(m) -> match preRestoreTargetError(mfPath, m, restoreTarget) {
        case Some(msg) -> {
          printErr(msg)
          return 1
        }
        case None -> ()
      }
      case None -> ()
    }
  }
  val rc = restoreDependencies(mfPath, lockedMode, updates, carriedKeys, restoreTarget, requestedTriple)
  if rc != 0 or restoreTarget == "" {
    return rc
  }
  val manifest = match manifestOpt { case Some(m) -> m; case None -> return rc }
  match restoredTargetSupportError(mfPath, manifest, restoreTarget) {
    case Some(msg) -> {
      printErr(msg)
      1
    }
    case None -> 0
  }
}

func withRequestedTriple(triples: in List[String], requested: in String): List[String] {
  if requested.length > 0 and not stringListContains(triples, requested) {
    triples.add(requested)
  }
  triples
}

func restoreDependencies(
  mfPath: in String,
  lockedMode: in Bool,
  updates: in List[String],
  carriedKeys: in Map[String, String],
  restoreTarget: in String,
  requestedTriple: in String,
): Int {
  val mfText = match File.readText(mfPath) {
    case Ok(text) -> text
    case Err(e) -> {
      printErr("restore: " + IOError.message(e))
      return 1
    }
  }

  val manifest: Mf.Manifest = match Mf.parseManifest(mfText, mfPath) {
    case Ok(m) -> m
    case Err(e) -> {
      printErr("restore: " + Mf.ManifestError.message(e))
      return 1
    }
  }

  val mfDir = Path.dirname(mfPath)
  val pkgName = manifest.packageSection.name
  for u in updates {
    var declared = false
    for d in manifest.deps {
      if d.name == u {
        declared = true
      }
    }
    if not declared {
      printErr("restore: --update " + u + ": " + mfPath + " declares no dependency named '" + u + "'")
      return 1
    }
  }

  // The published libraries a source dependency uses are restored like the manifest's own, since a native build
  // links them (docs/76 §8.2).
  val linked = match withSourceRegistryDeps(manifest, mfDir) {
    case Ok(m) -> m
    case Err(why) -> {
      printErr("restore: " + why)
      return 1
    }
  }

  // Find workspace context (if any) for resolving workspace/path deps.
  val wsCtx: Option[Ws.WorkspaceContext] = Ws.findWorkspaceRoot(mfDir)

  // Read existing lock file (if present).
  val lockPath = match wsCtx {
    case Some(ctx) -> Path.join(ctx.rootDir, "lyric.lock")
    case None -> Path.join(mfDir, "lyric.lock")
  }
  var lockFileExists = false
  var lockParseError = false
  val existingLf = match File.readText(lockPath) {
    case Err(_) -> LF.emptyLockFile()
    case Ok(locked) -> {
      lockFileExists = true
      match LF.parseLockFile(locked) {
        case Err(e) -> {
          printErr("restore: lock file parse error: " + e)
          lockParseError = true
          LF.emptyLockFile()
        }
        case Ok(clf) -> clf
      }
    }
  }
  var lf = existingLf

  var exitCode = 0
  // Prebuilt C libraries (`[native.libs.<name>.prebuilt.<triple>]`, D192) of this
  // project and of its path and workspace dependencies.
  val nativeDecls = nativeLibDeclsOf(manifest, mfDir)
  val nativeSeenDirs: List[String] = newList()
  nativeSeenDirs.add(mfDir)
  val nativeLf = lockFileOf(mfDir, wsCtx)
  for nd in manifest.deps {
    match linkedDepDir(nd, mfDir, wsCtx, nativeLf) {
      case Some(nativeDepDir) -> collectDepNativeLibs(nativeDepDir, wsCtx, nativeLf, nativeSeenDirs, nativeDecls)
      case None -> ()
    }
  }
  // Only a library with a prebuilt archive needs a triple (and the `clang` probe that finds the host's).
  var anyPrebuilt = false
  for nd0 in nativeDecls {
    if nd0.spec.prebuilt.count > 0 {
      anyPrebuilt = true
    }
  }
  if anyPrebuilt {
    for e in restoreNativeLibs(nativeDecls, withRequestedTriple(restoreTriples(manifest), requestedTriple)) {
      printErr("restore: " + e)
      exitCode = 1
    }
  }
  var di = 0
  while di < linked.deps.count {
    val dep = linked.deps[di]
    di += 1

    match dep.source {
      case Registry(version) -> {
        // NuGet registry dep — handled by `dotnet restore` below; record in lock.
        val nugetBase = "nuget:https://api.nuget.org/v3/index.json"
        val src = match dep.registry {
          case Some(url) -> "nuget:" + url
          case None -> match manifest.registry {
            case Some(rc) -> match rc.dotnet {
              case Some(url) -> "nuget:" + url
              case None -> nugetBase
            }
            case None -> nugetBase
          }
        }
        lf = LF.addOrUpdatePackage(
          lf,
          LF.LockedPackage(
            name = dep.name,
            version = version,
            source = src,
            sha512 = None,
            // populated after `dotnet restore` below
            path = None
          )
        )
      }
      case Workspace(versionConstraint) -> {
        // Workspace dep — resolve to local path via workspace index.
        val resolvedDir = match wsCtx {
          case None -> {
            printErr("restore: '" + dep.name + "' declared workspace = true but no workspace root found")
            exitCode = 1
            ""
          }
          case Some(ctx) -> match Ws.resolveDep(dep.name, ctx) {
            case None -> {
              printErr("restore: '" + dep.name + "' declared workspace = true but not found in workspace")
              exitCode = 1
              ""
            }
            case Some(dir) -> dir
          }
        }
        if resolvedDir != "" {
          // Optional version constraint check.
          match versionConstraint {
            case None -> ()
            case Some(constraint) -> {
              val memberToml = Path.join(resolvedDir, "lyric.toml")
              match File.readText(memberToml) {
                case Err(_) -> ()
                case Ok(memberText) -> match Mf.parseManifest(memberText, memberToml) {
                  case Err(_) -> ()
                  case Ok(memberMf) -> {
                    if memberMf.packageSection.version != constraint {
                      printErr(
                        "restore: workspace member '" + dep.name + "' version " + memberMf.packageSection.version +
                          " does not satisfy constraint " +
                          constraint
                      )
                      exitCode = 1
                    }
                  }
                }
              }
            }
          }
          if exitCode == 0 {
            lf = LF.addOrUpdatePackage(
              lf,
              LF.LockedPackage(
                name = dep.name,
                version = "",
                source = "workspace",
                sha512 = lockSha512OfLocalManifest(resolvedDir),
                path = Some(value = resolvedDir)
              )
            )
            Console.println("restore: " + dep.name + " -> " + resolvedDir + " (workspace)")
          }
        }
      }
      case Path(relDir) -> {
        val absDir = if Path.isAbsolute(relDir) { relDir } else { Path.join(mfDir, relDir) }
        lf = LF.addOrUpdatePackage(
          lf,
          LF.LockedPackage(
            name = dep.name,
            version = "",
            source = "path:" + absDir,
            sha512 = lockSha512OfLocalManifest(absDir),
            path = Some(value = absDir)
          )
        )
        Console.println("restore: " + dep.name + " -> " + absDir + " (path)")
      }
      case Git(url, refKind, refValue, subdir) -> {
        Console.println("restore: fetching " + dep.name + " from git " + url + "...")
        match GitDep.resolve(url, refKind, refValue, subdir) {
          case Err(e) -> {
            printErr("restore: git dep '" + dep.name + "': " + e)
            exitCode = 1
          }
          case Ok(result) -> {
            val srcTag = "git:" + url + "#" + result.resolvedRev
            lf = LF.addOrUpdatePackage(
              lf,
              LF.LockedPackage(
                name = dep.name,
                version = result.resolvedRev,
                source = srcTag,
                sha512 = lockSha512OfLocalManifest(result.localDir),
                path = Some(value = result.localDir)
              )
            )
            Console.println("restore: " + dep.name + " -> " + result.localDir + " (" + result.resolvedRev + ")")
          }
        }
      }
    }
  }

  if exitCode != 0 {
    return exitCode
  }

  // Run `dotnet restore` for registry and [nuget] deps.
  val collectedNuget = collectTransitiveNuget(manifest, mfDir)
  for note in collectedNuget.notes {
    Console.println(note)
  }
  val nugetEntries = collectedNuget.entries
  val nugetCount = nugetEntries.count
  var registryCount = 0
  var ri = 0
  while ri < linked.deps.count {
    match linked.deps[ri].source {
      case Registry(_) -> {
        registryCount += 1
      }
      case _ -> ()
    }
    ri += 1
  }

  val nugetUnneeded = (restoreTarget == "native" or restoreTarget == "jvm") and registryCount == 0
  if (nugetCount > 0 or registryCount > 0) and not nugetUnneeded {
    val target = match manifest.nuget {
      case Some(n) -> match n.target { case Some(t) -> t; case None -> DT.dotnetTfm() }
      case None -> DT.dotnetTfm()
    }
    val csproj = buildRestoreCsproj(linked, nugetEntries, target)
    val tmpCsproj = Path.join(mfDir, pkgName + "-restore.csproj")
    match File.writeText(tmpCsproj, csproj) {
      case Err(e) -> {
        printErr("restore: cannot write temp csproj: " + IOError.message(e))
        return 1
      }
      case Ok(_) -> ()
    }
    val args: List[String] = newList()
    args.add("restore")
    args.add(tmpCsproj)
    val dotnetExit = runRestoreWithRetry(args, "restore")
    if dotnetExit != 0 {
      return dotnetExit
    }
  }

  // Second pass: now that `dotnet restore` has populated the NuGet cache,
  // compute SHA-512 of each registry dep's `.nupkg` and write it back into
  // the lock entry (#738 supply-chain integrity).  Path / Workspace / Git
  // deps already had their digests written in the resolution loop above.
  val upgraded: List[LF.LockedPackage] = newList()
  var ui = 0
  while ui < lf.packages.count {
    val pkgEntry = lf.packages[ui]
    val nupkgSha: Option[String] = if Str.startsWith(pkgEntry.source, "nuget:") {
      match pkgEntry.sha512 {
        case Some(_) -> pkgEntry.sha512    // unlikely — kept defensively
        case None -> lockSha512OfNupkg(pkgEntry.name, pkgEntry.version)
      }
    } else {
      pkgEntry.sha512
    }
    upgraded.add(
      LF.LockedPackage(
        name = pkgEntry.name,
        version = pkgEntry.version,
        source = pkgEntry.source,
        sha512 = nupkgSha,
        path = pkgEntry.path,
        key = pkgEntry.key,
        satellites = pkgEntry.satellites
      )
    )
    ui = ui + 1
  }
  lf = LF.LockFile(formatVersion = lf.formatVersion, packages = upgraded)

  // The satellites of each native library (docs/76 §8.2): every published triple is recorded in the lock, and the
  // ones a native build of this project needs are downloaded and checked against the index.
  match restoreSatellites(linked, mfDir, pkgName, lf, restoreTarget, requestedTriple) {
    case Ok(updated) -> {
      lf = updated
    }
    case Err(why) -> {
      printErr("restore: " + why)
      return 1
    }
  }

  // Third pass: a registry or git dependency whose package carries a plugin
  // artifact is a source generator (D266).  Its signature must verify, and
  // its key must be the one lyric.lock pinned unless `--update` names it.
  for dep in manifest.deps {
    val pkgDir = match restoredDepDir(dep, lf) { case Some(d) -> d; case None -> "" }
    if pkgDir.length == 0 or not isGeneratorPackage(pkgDir) {
      match dep.key {
        case Some(_) -> if pkgDir.length > 0 {
          printErr(
            "restore: '" + dep.name + "' pins a key, but its package is not a source generator (it has no " +
              generatorPluginDirName +
              "/)"
          )
          exitCode = 1
        }
        case None -> ()
      }
      continue
    }
    match verifyGeneratorPackage(pkgDir, dep.key) {
      case Err(msg) -> {
        printErr("restore: source generator '" + dep.name + "': " + msg)
        exitCode = 1
      }
      case Ok(gen) -> {
        val pinned: Option[String] = match LF.findPackage(existingLf, dep.name) {
          case Some(prev) -> prev.key
          case None -> mapGet(carriedKeys, dep.name)
        }
        // Under --locked a changed key is let through here and recorded, so
        // the lock comparison below reports it with the other lock changes.
        val accepted = match pinned {
          case Some(prevKey) -> prevKey == gen.keyId or updates.contains(dep.name) or lockedMode
          case None -> true
        }
        if not accepted {
          match pinned {
            case Some(prevKey) -> printErr("restore: " + generatorKeyChangedMessage(dep.name, prevKey, gen.keyId))
            case None -> ()
          }
          exitCode = 1
        } else {
          match LF.findPackage(lf, dep.name) {
            case Some(entry) -> {
              lf = LF.addOrUpdatePackage(
                lf,
                LF.LockedPackage(
                  name = entry.name,
                  version = entry.version,
                  source = entry.source,
                  sha512 = entry.sha512,
                  path = entry.path,
                  key = Some(value = gen.keyId),
                  satellites = entry.satellites
                )
              )
            }
            case None -> ()
          }
          Console.println("restore: " + dep.name + " is a source generator signed by key " + gen.keyId)
        }
      }
    }
  }
  if exitCode != 0 {
    return exitCode
  }

  // Write the lock file or verify it (--locked mode).
  if lockedMode {
    // --locked: fail if no lock file exists on disk.
    if not lockFileExists {
      printErr("restore: --locked: no lock file found; run 'lyric restore' first to generate it")
      return 1
    }
    // A parse error was already reported above; fail without a misleading "is empty" message.
    if lockParseError {
      return 1
    }
    // Distinguish an empty lock file from a missing one.
    if existingLf.packages.count == 0 and lf.packages.count > 0 {
      printErr("restore: --locked: lock file exists but is empty; run 'lyric restore' to regenerate it")
      return 1
    }
    var lockMismatch = false
    // Forward check: every resolved package must be in the lock file.
    var ci = 0
    while ci < lf.packages.count {
      val resolved = lf.packages[ci]
      match LF.findPackage(existingLf, resolved.name) {
        case None -> {
          printErr(
            "restore: --locked: '" + resolved.name +
              "' is not recorded in the lock file (lyric.lock is stale — run 'lyric restore')"
          )
          lockMismatch = true
        }
        case Some(locked) -> {
          if locked.source != resolved.source {
            printErr(
              "restore: --locked: '" + resolved.name + "' source changed: locked='" + locked.source + "' resolved='" +
                resolved.source +
                "'"
            )
            lockMismatch = true
          } else if locked.version != resolved.version {
            printErr(
              "restore: --locked: '" + resolved.name + "' version changed: locked='" + locked.version + "' resolved='" +
                resolved.version +
                "'"
            )
            lockMismatch = true
          } else if satellitesText(locked.satellites) != satellitesText(resolved.satellites) {
            printErr(
              "restore: --locked: '" + resolved.name + "' satellites changed: locked=" + satellitesText(locked.satellites) +
                " resolved=" +
                satellitesText(resolved.satellites)
            )
            lockMismatch = true
          } else if keyText(locked.key) != keyText(resolved.key) {
            printErr(
              "restore: --locked: source generator '" + resolved.name + "' signing key changed: locked=" + keyText(locked.key) +
                " resolved=" +
                keyText(resolved.key)
            )
            lockMismatch = true
          } else {
            // Content-integrity check (#738).  A `None` on the lock side
            // means the lock file pre-dates the SHA-512 enforcement; we
            // refuse to proceed and instruct the user to regenerate.  A
            // mismatch between the two digests means the resolved
            // artifact's content changed since the lock was written — the
            // exact registry-poisoning attack the lock file is supposed
            // to detect.
            match locked.sha512 {
              case None -> match resolved.sha512 {
                case None -> {
                  printErr(
                    "restore: --locked: '" + resolved.name +
                      "' has no SHA-512 on either side; refusing to proceed without a verifiable content digest (regenerate lyric.lock with 'lyric restore' to populate digests)"
                  )
                  lockMismatch = true
                }
                case Some(_) -> {
                  printErr(
                    "restore: --locked: '" + resolved.name +
                      "' has no SHA-512 in the lock file; lyric.lock pre-dates content-integrity enforcement — run 'lyric restore' to regenerate"
                  )
                  lockMismatch = true
                }
              }
              case Some(lockedHash) -> match resolved.sha512 {
                case None -> {
                  printErr(
                    "restore: --locked: '" + resolved.name + "' could not be re-hashed to verify locked SHA-512 ('" + lockedHash + "')"
                  )
                  lockMismatch = true
                }
                case Some(resolvedHash) -> if lockedHash != resolvedHash {
                  printErr("restore: --locked: '" + resolved.name + "' content changed: locked SHA-512 != resolved SHA-512")
                  printErr("  locked   : " + lockedHash)
                  printErr("  resolved : " + resolvedHash)
                  printErr(
                    "  (a registry-poisoning attack would surface here; if the package was legitimately updated, run 'lyric restore' to regenerate the lock)"
                  )
                  lockMismatch = true
                }
              }
            }
          }
        }
      }
      ci += 1
    }
    // Reverse check: every locked package must still be in lyric.toml.
    var ri = 0
    while ri < existingLf.packages.count {
      val locked = existingLf.packages[ri]
      match LF.findPackage(lf, locked.name) {
        case None -> {
          printErr(
            "restore: --locked: '" + locked.name +
              "' is in the lock file but not in lyric.toml (lyric.lock is stale — run 'lyric restore')"
          )
          lockMismatch = true
        }
        case Some(_) -> {
        }
      }
      ri += 1
    }
    if lockMismatch {
      return 1
    }
    Console.println("restore: --locked: lock file verified")
  } else {
    val lockText = LF.serializeLockFile(lf)
    match File.writeText(lockPath, lockText) {
      case Err(e) -> printErr("restore: warning: could not write lock file: " + IOError.message(e))
      case Ok(_) -> ()
    }
  }

  val mavenRc = if restoreTarget == "native" or restoreTarget == "dotnet" {
    0
  } else {
    restoreMavenJars(manifest, mfDir)
  }
  if mavenRc != 0 {
    return mavenRc
  }

  // The restored native libraries' `[npm]` rows install with the project's own.
  val npmManifest = match withSourceRegistryDeps(manifest, mfDir) {
    case Ok(linked) -> match withLibraryNpm(manifest, linked) {
      case Ok(m) -> m
      case Err(why) -> {
        printErr("restore: " + why)
        return 1
      }
    }
    case Err(why) -> {
      printErr("restore: " + why)
      return 1
    }
  }
  val npmRc = restoreNpmPackages(npmManifest, mfDir)
  if npmRc != 0 {
    return npmRc
  }

  Console.println("restore: done")
  0
}
