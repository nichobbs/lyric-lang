//! cli_publish_self_test.l — exercises the pure NU1102 retry/backoff
//! decision helpers in `Lyric.Cli` (cli/cli_shared.l): `shouldRetryRestore`
//! and `backoffMsForAttempt`. These back `runRestoreWithRetry`, which wraps
//! the `dotnet restore` call in `lyric restore` (cli_restore.l) with
//! retry-on-NU1102 logic. (`lyric publish` no longer restores at all: since
//! #5644 it packs from a hand-authored `.nuspec`, so the retry path is
//! restore-only.) The decision logic itself does no I/O and no process
//! spawning, so it can be exercised directly without a network connection or
//! a real `dotnet` invocation (#5239).
//!
//! Also covers the pure `buildPublishNuspec` (cli/cli_publish.l), the #5644
//! nuspec-generation helper, including a regression guard that its output
//! never emits `<PackageReference>` (the retired mechanism that caused the
//! NU1102 ecosystem-publish race).
//!
//! The schedule constants are asserted as literals (8 attempts, 30s base,
//! 4-attempt ramp, 120s plateau) rather than via `Cli.nu1102MaxAttempts`
//! etc.: reading a cross-package `pub val` through the restored-DLL
//! boundary this test links against miscompiles today
//! (InvalidProgramException; #5275). When #5275 is fixed these can switch
//! to the symbolic form.
//!
//! Run in CI via:
//!
//!   lyric test lyric-compiler/lyric/cli_publish_self_test.l
@test_module
package Lyric.CliPublishSelfTest

import Std.Core
import Std.Collections
import Std.String as Str
import Std.Testing
import Std.File as File
import Std.Path as Path
import Std.Environment as Environment
import Std.Uuid as Uuid
import Lyric.Cli as Cli
import Lyric.Manifest as Mf
import Lyric.DotnetTarget as DT

// ─── shouldRetryRestore: NU1102 retries through the max attempt ──────────
test "shouldRetryRestore: NU1102 in stdout retries on attempt 1" {
  assertTrue(
    Cli.shouldRetryRestore(1, "error NU1102: unable to find package", "", 1, false),
    "NU1102 in stdout on attempt 1 should retry"
  )
}

test "shouldRetryRestore: NU1102 in stderr retries on attempt 1" {
  assertTrue(
    Cli.shouldRetryRestore(1, "", "error NU1102: unable to find package", 1, false),
    "NU1102 in stderr on attempt 1 should retry"
  )
}

test "shouldRetryRestore: NU1102 retries through the last attempt before the max" {
  assertTrue(
    Cli.shouldRetryRestore(1, "NU1102", "", 7, false),
    "NU1102 on attempt 7 (nu1102MaxAttempts - 1) should still retry"
  )
}

test "shouldRetryRestore: NU1102 does not retry once nu1102MaxAttempts is reached" {
  assertFalse(
    Cli.shouldRetryRestore(1, "NU1102", "", 8, false),
    "NU1102 on the final attempt (nu1102MaxAttempts = 8) must not retry"
  )
}

// ─── shouldRetryRestore: non-NU1102 / success / timeout never retry ──────
test "shouldRetryRestore: unrelated restore failure never retries" {
  assertFalse(
    Cli.shouldRetryRestore(1, "error NU1000: some other failure", "", 1, false),
    "a non-NU1102 failure must not retry even on the first attempt"
  )
}

test "shouldRetryRestore: success (exit code 0) never retries" {
  assertFalse(
    Cli.shouldRetryRestore(0, "NU1102", "", 1, false),
    "an exit code of 0 must not retry even if NU1102 text is present"
  )
}

test "shouldRetryRestore: a timed-out attempt never retries, even with NU1102 present" {
  assertFalse(Cli.shouldRetryRestore(1, "NU1102", "", 1, true), "a timed-out attempt must not retry")
}

// ─── backoffMsForAttempt: escalation then plateau ─────────────────────────
test "backoffMsForAttempt: escalates by nu1102BaseBackoffMs per attempt through nu1102EscalationAttempts" {
  assertEqualInt(Cli.backoffMsForAttempt(1), 30000, "attempt 1 backoff")
  assertEqualInt(Cli.backoffMsForAttempt(2), 60000, "attempt 2 backoff")
  assertEqualInt(Cli.backoffMsForAttempt(3), 90000, "attempt 3 backoff")
  assertEqualInt(Cli.backoffMsForAttempt(4), 120000, "attempt 4 (nu1102EscalationAttempts) backoff (top of the ramp)")
}

test "backoffMsForAttempt: holds flat at nu1102PlateauBackoffMs past nu1102EscalationAttempts" {
  assertEqualInt(Cli.backoffMsForAttempt(5), 120000, "attempt 5 (nu1102EscalationAttempts + 1) backoff (plateau)")
  assertEqualInt(Cli.backoffMsForAttempt(8), 120000, "final attempt backoff (still plateau)")
}

test "backoffMsForAttempt: plateau equals the top of the escalation ramp" {
  assertEqualInt(
    Cli.backoffMsForAttempt(5),
    Cli.backoffMsForAttempt(4),
    "plateau backoff must equal the top of the escalation ramp"
  )
}

// ─── restoreArgsForAttempt: first attempt cached, retries bypass HTTP cache ──
// The NU1102 retry (runRestoreWithRetry) was firing but never succeeding: the
// first attempt's "package not found" response was served from dotnet's HTTP
// cache on every retry, so a sibling package nuget.org had since indexed was
// never observed and a fresh job rerun was needed (#5644).  Retries now pass
// --no-http-cache; the first attempt stays cached/fast.
test "restoreArgsForAttempt: first attempt uses base args unchanged" {
  val base: List[String] = newList()
  base.add("restore")
  base.add("Foo.csproj")
  val got = Cli.restoreArgsForAttempt(base, 1)
  assertEqualInt(got.count, 2, "attempt 1 must not add flags")
  assertFalse(stringsContain(got, "--no-http-cache"), "attempt 1 keeps the HTTP cache")
}

test "restoreArgsForAttempt: a retry appends --no-http-cache" {
  val base: List[String] = newList()
  base.add("restore")
  base.add("Foo.csproj")
  val got = Cli.restoreArgsForAttempt(base, 2)
  assertEqualInt(got.count, 3, "a retry adds exactly one flag")
  assertTrue(stringsContain(got, "--no-http-cache"), "a retry must bypass the HTTP cache")
  assertTrue(stringsContain(got, "restore"), "base args are preserved")
  assertTrue(stringsContain(got, "Foo.csproj"), "base args are preserved")
}

test "restoreArgsForAttempt: never double-adds --no-http-cache" {
  val base: List[String] = newList()
  base.add("restore")
  base.add("--no-http-cache")
  val got = Cli.restoreArgsForAttempt(base, 3)
  var count = 0
  var i = 0
  while i < got.count {
    if got[i] == "--no-http-cache" {
      count = count + 1
    }
    i = i + 1
  }
  assertEqualInt(count, 1, "--no-http-cache appears exactly once even if already present")
}

func stringsContain(xs: in List[String], s: in String): Bool {
  var i = 0
  while i < xs.count {
    if xs[i] == s {
      return true
    }
    i = i + 1
  }
  false
}

// ─── buildPublishNuspec: deps are metadata, not restorable PackageReferences ──
// The ecosystem-publish NU1102 race (#5644) came from packing a csproj whose
// sibling deps were <PackageReference> (restored from nuget.org before it had
// indexed the just-published sibling).  buildPublishNuspec emits deps as
// <dependency> metadata packed offline instead.
test "buildPublishNuspec: emits a dependency as nuspec metadata, never a PackageReference" {
  val deps = "        <dependency id=\"Lyric.Proto\" version=\"1.2.3\" />\n"
  val ns = Cli.buildPublishNuspec(
    "Lyric.OTel",
    "1.2.3",
    noAuthors(),
    "OTel exporters",
    "MIT",
    None,
    deps,
    "/abs/Lyric.OTel.dll",
    "Lyric.OTel.dll",
    ""
  )
  assertTrue(
    strContains(ns, "<dependency id=\"Lyric.Proto\" version=\"1.2.3\" />"),
    "dep appears as <dependency> metadata"
  )
  assertTrue(strContains(ns, "<dependencies>"), "dependencies group is emitted")
  assertFalse(
    strContains(ns, "PackageReference"),
    "must NOT use <PackageReference> (that would require a restore, #5644)"
  )
}

test "buildPublishNuspec: packs the payload DLL into lib/<tfm> and carries id/version" {
  val ns = Cli.buildPublishNuspec(
    "Lyric.OTel",
    "1.2.3",
    noAuthors(),
    "OTel exporters",
    "MIT",
    None,
    "",
    "/abs/Lyric.OTel.dll",
    "Lyric.OTel.dll",
    ""
  )
  assertTrue(strContains(ns, "<id>Lyric.OTel</id>"), "id present")
  assertTrue(strContains(ns, "<version>1.2.3</version>"), "version present")
  assertTrue(
    strContains(ns, "<file src=\"/abs/Lyric.OTel.dll\" target=\"lib/" + DT.dotnetTfm() + "/Lyric.OTel.dll\" />"),
    "payload DLL mapped into lib/<tfm>"
  )
  assertFalse(strContains(ns, "<dependencies>"), "no dependencies block when there are no deps")
}

test "buildPublishNuspec: a native-only package has no lib/ entry" {
  val ns = Cli.buildPublishNuspec("Np.Host", "0.1.0", noAuthors(), "host imports", "MIT", None, "", "", "", "")
  assertFalse(strContains(ns, "target=\"lib/"), "no lib/ file")
  assertTrue(strContains(ns, "<id>Np.Host</id>"), "id present")
}

test "buildPublishNuspec: description falls back to the id when empty (NuGet requires one)" {
  val ns = Cli.buildPublishNuspec(
    "Lyric.Proto",
    "0.1.0",
    noAuthors(),
    "",
    "",
    None,
    "",
    "/abs/Lyric.Proto.dll",
    "Lyric.Proto.dll",
    ""
  )
  assertTrue(strContains(ns, "<description>Lyric.Proto</description>"), "empty description falls back to the id")
  assertFalse(strContains(ns, "<license"), "no license element when license is empty")
  assertTrue(strContains(ns, "<authors>Lyric.Proto</authors>"), "empty authors falls back to the id")
}

// XML metacharacters in any field must be escaped so the emitted .nuspec stays
// well-formed and dotnet pack does not choke (a git-ref-derived version or a
// description with `&`/`<`/`"` is the realistic trigger).
test "buildPublishNuspec: escapes XML metacharacters in its own fields" {
  val ns = Cli.buildPublishNuspec(
    "A&B",
    "1.0-<rc>",
    noAuthors(),
    "desc \"q\" & <tag>",
    "MIT & Apache",
    Some(value = "https://ex.com/?a=1&b=2"),
    "",
    "/abs/A&B.dll",
    "A&B.dll",
    ""
  )
  assertTrue(strContains(ns, "<id>A&amp;B</id>"), "id ampersand escaped")
  assertTrue(strContains(ns, "<version>1.0-&lt;rc&gt;</version>"), "version angle brackets escaped")
  assertTrue(strContains(ns, "<description>desc &quot;q&quot; &amp; &lt;tag&gt;</description>"), "description escaped")
  assertTrue(strContains(ns, "MIT &amp; Apache"), "license ampersand escaped")
  assertTrue(strContains(ns, "url=\"https://ex.com/?a=1&amp;b=2\""), "repository url ampersand escaped")
  assertTrue(
    strContains(ns, "<repository type=\"git\" url=\"https://ex.com/?a=1&amp;b=2\" />"),
    "repository element declares type=\"git\" (#5685 — all ecosystem manifests are git-hosted)"
  )
  assertTrue(strContains(ns, "target=\"lib/" + DT.dotnetTfm() + "/A&amp;B.dll\""), "dll basename escaped")
  assertFalse(strContains(ns, "<id>A&B</id>"), "raw unescaped ampersand never appears in id")
}

// The manifest's [package] authors must reach the nuspec <authors> element as a
// comma-separated, XML-escaped list — not be silently replaced by the id (#5683).
test "buildPublishNuspec: emits manifest authors as a comma-separated escaped list" {
  val authors: List[String] = newList()
  authors.add("Alice Example")
  authors.add("Bob & Co")
  val ns = Cli.buildPublishNuspec(
    "Lyric.OTel",
    "1.2.3",
    authors,
    "OTel exporters",
    "MIT",
    None,
    "",
    "/abs/Lyric.OTel.dll",
    "Lyric.OTel.dll",
    ""
  )
  assertTrue(
    strContains(ns, "<authors>Alice Example, Bob &amp; Co</authors>"),
    "authors joined by comma, escaped, not replaced by the id"
  )
  assertFalse(strContains(ns, "<authors>Lyric.OTel</authors>"), "id is not used when authors are declared")
}

test "npmPackageName: lowercases and replaces characters NPM rejects" {
  match Cli.npmPackageName("Lyric.My Pkg") {
    case Ok(n) -> assertTrue(n == "lyric.my-pkg", "uppercase lowered, space replaced: " + n)
    case Err(e) -> assertTrue(false, "unexpected error: " + e)
  }
}

test "npmPackageName: rejects a leading dot or underscore" {
  match Cli.npmPackageName("_hidden") {
    case Ok(_) -> assertTrue(false, "a leading underscore must be rejected")
    case Err(e) -> assertTrue(strContains(e, "must not start"), "names the rule: " + e)
  }
  match Cli.npmPackageName(".hidden") {
    case Ok(_) -> assertTrue(false, "a leading dot must be rejected")
    case Err(_) -> ()
  }
}

test "buildWasmPackageJson: module shape lists glue and declarations" {
  val none: Option[Mf.NpmSection] = None
  val noRepo: Option[String] = None
  val json = Cli.buildWasmPackageJson("calc", "1.2.3", "A \"calc\"", "MIT", noRepo, "module", "calc", false, none)
  assertTrue(strContains(json, "\"name\": \"calc\""), "name")
  assertTrue(strContains(json, "\"version\": \"1.2.3\""), "version")
  assertTrue(strContains(json, "\"description\": \"A \\\"calc\\\"\""), "description escaped")
  assertTrue(strContains(json, "\"main\": \"calc.js\""), "main is the glue")
  assertTrue(strContains(json, "\"types\": \"calc.d.ts\""), "types is the declarations")
  assertTrue(strContains(json, "\"files\": [\"calc.wasm\", \"calc.js\", \"calc.d.ts\"]"), "files")
  assertFalse(strContains(json, "dependencies"), "no [npm] table, no dependencies")
}

test "buildWasmPackageJson: component with bindings points main at the jco output" {
  val npm: Option[Mf.NpmSection] = Some(
    value = Mf.NpmSection(
      entries = oneNpmEntry("node-fetch", "^3", "NodeFetch"),
      registry = "",
      manager = "npm"
    )
  )
  val repo: Option[String] = Some(value = "https://example.com/r.git")
  val json = Cli.buildWasmPackageJson("calc", "0.1.0", "", "", repo, "component", "calc", true, npm)
  assertTrue(strContains(json, "\"main\": \"calc-js/calc.js\""), "main")
  assertTrue(strContains(json, "\"files\": [\"calc.wasm\", \"calc.wit\", \"calc-js\"]"), "files")
  assertTrue(strContains(json, "\"repository\": \"https://example.com/r.git\""), "repository")
  assertTrue(strContains(json, "\"node-fetch\": \"^3\""), "[npm] row becomes a dependency")
  assertFalse(strContains(json, "\"description\""), "empty description omitted")
}

test "buildWasmPackageJson: component without bindings has no main" {
  val none: Option[Mf.NpmSection] = None
  val noRepo: Option[String] = None
  val json = Cli.buildWasmPackageJson("calc", "0.1.0", "", "", noRepo, "component", "calc", false, none)
  assertFalse(strContains(json, "\"main\""), "no bindings, no main")
  assertTrue(strContains(json, "\"files\": [\"calc.wasm\", \"calc.wit\"]"), "files")
}

func oneNpmEntry(name: in String, version: in String, ident: in String): List[Mf.NpmEntry] {
  val l: List[Mf.NpmEntry] = newList()
  l.add(Mf.NpmEntry(name = name, version = version, ident = ident))
  l
}

func strContains(haystack: in String, needle: in String): Bool {
  haystack.contains(needle)
}

func noAuthors(): List[String] {
  newList()
}

// A source generator package (D266) ships its signed artifact under
// lyric-plugin/, with no lib/ assembly for a consumer to link and no NuGet
// dependencies, since the artifact carries them.
test "buildGeneratorNuspec: only lyric-plugin/, no lib/ and no dependencies" {
  val authors: List[String] = newList()
  authors.add("Acme")
  val nuspec = Cli.buildGeneratorNuspec("Acme.Describe", "0.1.0", authors, "", "MIT", None, "/stage/lyric-plugin")
  assertTrue(nuspec.contains("<file src=\"/stage/lyric-plugin/**\" target=\"lyric-plugin\" />"), "the artifact")
  assertTrue(not nuspec.contains("lib/" + DT.dotnetTfm()), "no assembly to link")
  assertTrue(not nuspec.contains("<dependencies>"), "no NuGet dependencies")
  assertTrue(nuspec.contains("<tags>lyric-package lyric-source-generator</tags>"), "tagged as a generator")
  assertTrue(nuspec.contains("<authors>Acme</authors>"), "shared metadata")
}

test "buildPublishNuspec: appends the target tags to lyric-package (#9031)" {
  val ns = Cli.buildPublishNuspec(
    "Lyric.Jobs.Quartz",
    "0.1.0",
    noAuthors(),
    "Quartz",
    "MIT",
    None,
    "",
    "/abs/Q.dll",
    "Q.dll",
    "lyric-target-jvm"
  )
  assertTrue(strContains(ns, "<tags>lyric-package lyric-target-jvm</tags>"), "tags carry the target")
}

test "searchResultTags reads the tags array of a search entry (#9031)" {
  val entry = "{\"id\":\"Q\",\"tags\":[\"lyric-package\",\"lyric-target-jvm\"],\"version\":\"1\"}"
  assertTrue(strContains(Cli.searchResultTags(entry), "lyric-target-jvm"), "target tag present")
  assertTrue(strContains(Cli.searchResultTags(entry), "lyric-package"), "package tag present")
  assertEqual(Cli.searchResultTags("{\"id\":\"Q\"}"), "", "no tags array")
}

test "searchResultTags reads only the entry it is given (#9031)" {
  val firstEntry = "{\"id\":\"A\",\"version\":\"1.0.0\",\"tags\":[\"lyric-package\"]},"
  assertTrue(not strContains(Cli.searchResultTags(firstEntry), "lyric-target-jvm"), "A's entry has no target tags")
}

test "searchTotalHits reads the totalHits count (#9031)" {
  assertEqual(Cli.searchTotalHits("{\"totalHits\":1234,\"data\":[]}").toString(), "1234", "count")
  assertEqual(Cli.searchTotalHits("{\"data\":[]}").toString(), "0", "absent")
}

test "publish --verify waits only for a feed that is still indexing (docs/76 §8.2)" {
  assertTrue(Cli.isFeedDelay("error NU1101: Unable to find package A"), "not indexed yet")
  assertTrue(Cli.isFeedDelay("error NU1102: Unable to find package A with version"), "version not indexed yet")
  assertTrue(Cli.isFeedDelay("error NU1301: Unable to load the service index"), "feed unreachable")
  assertTrue(not Cli.isFeedDelay("error MSB4025: The project file could not be loaded"), "not a delay")
}

test "a relative feed folder is read from the current directory, a URL is kept (docs/76 §8.2)" {
  val url = "https://api.nuget.org/v3/index.json"
  assertEqual(Cli.feedSource(url), url, "a URL")
  assertTrue(Str.endsWith(Cli.feedSource("feed"), "feed"), "made absolute")
  assertTrue(Cli.feedSource("feed") != "feed", "not left relative")
}

test "B0084 names each triple that cannot be built and the publish_triples line that keeps the rest (docs/76 §8.1)" {
  val failed: List[String] = newList()
  failed.add("aarch64-apple-darwin")
  val built: List[String] = newList()
  built.add("x86_64-unknown-linux-gnu")
  val message = Cli.unbuildableTriplesMessage(failed, built)
  assertTrue(Str.contains(message, "B0084"), message)
  assertTrue(Str.contains(message, "aarch64-apple-darwin: needs a clang with the AArch64 back end"), message)
  assertTrue(Str.contains(message, "publish_triples = [\"x86_64-unknown-linux-gnu\"]"), message)
}

// ─── withLibraryNpm: published libraries' [npm] rows (docs/76 §12.4) ─────────
func writeLibraryManifest(root: in String, name: in String, range: in String): Unit {
  val dir = Path.join(Path.join(Path.join(root, Str.toLower(name)), "1.0.0"), "lyric-native")
  match File.createDir(dir) {
    case Ok(_) -> ()
    case Err(e) -> panic("cannot create " + dir)
  }
  val text = "[package]\nname = \"" + name + "\"\nversion = \"1.0.0\"\n\n[npm]\n\"ms\" = \"" + range + "\"\n"
  match File.writeText(Path.join(dir, "lyric.toml"), text) {
    case Ok(_) -> ()
    case Err(e) -> panic("cannot write the manifest of " + name)
  }
}

func appManifest(extra: in String): Mf.Manifest {
  val text = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n" + extra
  match Mf.parseManifest(text, "lyric.toml") {
    case Ok(m) -> m
    case Err(e) -> panic(Mf.ManifestError.message(e))
  }
}

func npmRange(m: in Mf.Manifest): String {
  match m.npm {
    case Some(n) -> if n.entries.count == 1 { n.entries[0].version } else { "count " + toString(n.entries.count) }
    case None -> "none"
  }
}

test "withLibraryNpm: rows travel, the project's own wins, two libraries' different ranges are B0087" {
  val tmp = Environment.getVarOrDefault("TMPDIR", "/tmp")
  val root = Path.join(tmp, "lyric-library-npm-" + Uuid.uuidToString(Uuid.newUuid()))
  val previous = Environment.getVarOrDefault("NUGET_PACKAGES", "")
  defer {
    Environment.setVar("NUGET_PACKAGES", previous)
    val _ = File.deleteDirRecursive(root)
  }
  writeLibraryManifest(root, "NpmLib.A", "2.1.3")
  writeLibraryManifest(root, "NpmLib.B", "2.0.0")
  Environment.setVar("NUGET_PACKAGES", root)

  val one = appManifest("[dependencies]\n\"NpmLib.A\" = \"1.0.0\"\n")
  match Cli.withLibraryNpm(one, one) {
    case Ok(m) -> assertEqual(npmRange(m), "2.1.3", "the library's row is added")
    case Err(why) -> assertTrue(false, why)
  }
  val two = appManifest("[dependencies]\n\"NpmLib.A\" = \"1.0.0\"\n\"NpmLib.B\" = \"1.0.0\"\n")
  match Cli.withLibraryNpm(two, two) {
    case Ok(_) -> assertTrue(false, "two ranges of one package were accepted")
    case Err(why) -> assertTrue(Str.contains(why, "B0087"), why)
  }
  val own = appManifest(
    "[dependencies]\n\"NpmLib.A\" = \"1.0.0\"\n\"NpmLib.B\" = \"1.0.0\"\n\n[npm]\n\"ms\" = \"2.1.2\"\n"
  )
  match Cli.withLibraryNpm(own, own) {
    case Ok(m) -> assertEqual(npmRange(m), "2.1.2", "the project's own row wins")
    case Err(why) -> assertTrue(false, why)
  }
}
