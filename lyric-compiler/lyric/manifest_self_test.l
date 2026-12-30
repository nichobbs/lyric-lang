//! manifest_self_test.l — exercises the self-hosted `Lyric.Manifest` TOML
//! parser.
//!
//! Run via `lyric test lyric-compiler/lyric/manifest_self_test.l`.
//! Replaces the F# SelfHostedManifestTests.fs wrapper (#2580).
@test_module
package Lyric.Manifest.SelfTest

import Std.Core
import Std.Collections
import Std.String as Str
import Std.Testing
import Lyric.Manifest

// ─────────────────────────────────────────────────────────────────────────────
// §1. Helpers
// ─────────────────────────────────────────────────────────────────────────────
// Local workaround for `ManifestError.message`: the associated function
// `ManifestError.message(e)` from `Lyric.Manifest` is not resolvable via
// cross-package type-checker dispatch in the self-hosted pipeline (#2580 / type
// checker associated-function gap).  This duplicate provides the same formatting
// for test diagnostics without hitting the gap.
func manifestErrorText(e: in ManifestError): String {
  match e {
    case ParseError(fp, ln, col, msg) -> fp + ":" + toString(ln) + ":" + toString(col) + ": " + msg
    case MissingField(section, field) -> "[" + section + "] missing required field '" + field + "'"
    case InvalidField(section, field, msg) -> "[" + section + "] invalid value for '" + field + "': " + msg
  }
}

test "[package] targets is absent by default and then supports every target (#9030)" {
  val m = parseOk("[package]\nname = \"P\"\nversion = \"0.1.0\"\n")
  match m.packageSection.targets {
    case None -> ()
    case Some(_) -> assertTrue(false, "targets absent by default")
  }
  assertTrue(packageSupportsTarget(m.packageSection, "dotnet"), "dotnet")
  assertTrue(packageSupportsTarget(m.packageSection, "jvm"), "jvm")
  assertTrue(packageSupportsTarget(m.packageSection, "native"), "native")
  assertEqual(packageTargetsText(m.packageSection), "all", "text")
}

test "[package] targets restricts the supported backends (#9030)" {
  val head = "[package]\nname = \"P\"\nversion = \"0.1.0\"\n"
  val jvm = parseOk(head + "targets = [\"jvm\"]\n").packageSection
  assertTrue(packageSupportsTarget(jvm, "jvm"), "jvm supported")
  assertFalse(packageSupportsTarget(jvm, "dotnet"), "dotnet not supported")
  assertFalse(packageSupportsTarget(jvm, "native"), "native not supported")
  assertEqual(packageTargetsText(jvm), "jvm", "one target")
  val two = parseOk(head + "targets = [\"dotnet\", \"jvm\"]\n").packageSection
  assertTrue(packageSupportsTarget(two, "dotnet"), "dotnet in pair")
  assertTrue(packageSupportsTarget(two, "jvm"), "jvm in pair")
  assertFalse(packageSupportsTarget(two, "native"), "native not in pair")
  assertEqual(packageTargetsText(two), "dotnet, jvm", "two targets")
}

test "[package] targets rejects malformed values with F0053 (#9030)" {
  val head = "[package]\nname = \"P\"\nversion = \"0.1.0\"\n"
  val unknown = parseErr(head + "targets = [\"wasm\"]\n")
  assertTrue(isInvalidField(unknown, "package", "targets"), "unknown target is an InvalidField")
  assertTrue(Str.contains(manifestErrorText(unknown), "F0053"), "the message carries F0053")
  assertTrue(Str.contains(manifestErrorText(unknown), "\"wasm\""), "the message names the bad value")
  assertTrue(Str.contains(manifestErrorText(parseErr(head + "targets = []\n")), "empty"), "empty list")
  assertTrue(Str.contains(manifestErrorText(parseErr(head + "targets = [\"jvm\", \"jvm\"]\n")), "twice"), "duplicate")
  assertTrue(isInvalidField(parseErr(head + "targets = \"jvm\"\n"), "package", "targets"), "string instead of array")
  assertTrue(isInvalidField(parseErr(head + "targets = 3\n"), "package", "targets"), "non-array")
}

test "publish tags every supported target; an undeclared field tags all three (#9031)" {
  val head = "[package]\nname = \"P\"\nversion = \"0.1.0\"\n"
  assertEqual(
    packageTargetTags(parseOk(head).packageSection),
    "lyric-target-dotnet lyric-target-jvm lyric-target-native",
    "undeclared"
  )
  assertEqual(packageTargetTags(parseOk(head + "targets = [\"jvm\"]\n").packageSection), "lyric-target-jvm", "jvm only")
}

test "targetsFromTags and tagsSupportTarget read lyric-target tags (#9031)" {
  val tags = "lyric-package lyric-target-jvm"
  assertTrue(tagsSupportTarget(tags, "jvm"), "jvm listed")
  assertFalse(tagsSupportTarget(tags, "dotnet"), "dotnet not listed")
  match targetsFromTags(tags) {
    case Some(ts) -> assertEqual(joinNames(ts), "jvm", "only the target tags")
    case None -> assertTrue(false, "tags present")
  }
  assertTrue(tagsSupportTarget("lyric-package cache", "native"), "no target tags means every target")
  match targetsFromTags("") {
    case None -> ()
    case Some(_) -> assertTrue(false, "no tags")
  }
}

test "nuspecTags extracts the tags element (#9031)" {
  val nuspec = "<package><metadata><id>X</id><tags>lyric-package lyric-target-jvm</tags></metadata></package>"
  assertEqual(nuspecTags(nuspec), "lyric-package lyric-target-jvm", "tags text")
  assertEqual(nuspecTags("<package></package>"), "", "no tags element")
}

func parseOk(toml: in String): Manifest {
  match parseManifest(toml, "<test>") {
    case Ok(m) -> m
    case Err(e) -> panic("parseOk: unexpected error: " + manifestErrorText(e))
  }
}

func parseErr(toml: in String): ManifestError {
  match parseManifest(toml, "<test>") {
    case Ok(_) -> panic("parseErr: expected error but got Ok")
    case Err(e) -> e
  }
}

func stabilityLabel(m: in Manifest): String {
  match m.packageSection.stability {
    case None -> "none"
    case Some(s) -> stabilityName(s)
  }
}

func isParseError(e: in ManifestError): Bool {
  match e {
    case ParseError(_, _, _, _) -> true
    case _ -> false
  }
}

func isMissingField(e: in ManifestError, section: in String, field: in String): Bool {
  match e {
    case MissingField(s, f) -> s == section and f == field
    case _ -> false
  }
}

func isInvalidField(e: in ManifestError, section: in String, field: in String): Bool {
  match e {
    case InvalidField(s, f, _) -> s == section and f == field
    case _ -> false
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §2. Minimal manifest — only [package] section
// ─────────────────────────────────────────────────────────────────────────────
func testMinimal(): Unit {
  val toml = "[package]\nname = \"hello\"\nversion = \"1.0.0\"\n"
  val m = parseOk(toml)
  assertEqual(m.packageSection.name, "hello", "minimal: name")
  assertEqual(m.packageSection.version, "1.0.0", "minimal: version")
  assertEqual(m.packageSection.description, "", "minimal: description defaults to empty")
  assertEqual(m.packageSection.license, "", "minimal: license defaults to empty")
  assertTrue(m.packageSection.authors.count == 0, "minimal: no authors")
  match m.project {
    case None -> ()
    case Some(_) -> assertTrue(false, "minimal: no project section")
  }
  assertTrue(m.deps.count == 0, "minimal: no deps")
  match m.nuget {
    case None -> ()
    case Some(_) -> assertTrue(false, "minimal: no nuget section")
  }
  match m.maven {
    case None -> ()
    case Some(_) -> assertTrue(false, "minimal: no maven section")
  }
  match m.features {
    case None -> ()
    case Some(_) -> assertTrue(false, "minimal: no features section")
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §3. Full [package] section with all optional fields
// ─────────────────────────────────────────────────────────────────────────────
func testFullPackage(): Unit {
  val toml = "[package]\nname = \"my-pkg\"\nversion = \"0.2.1\"\ndescription = \"A sample package\"\nauthors = [\"Alice\", \"Bob\"]\nlicense = \"MIT\"\n"
  val m = parseOk(toml)
  assertEqual(m.packageSection.name, "my-pkg", "full-pkg: name")
  assertEqual(m.packageSection.version, "0.2.1", "full-pkg: version")
  assertEqual(m.packageSection.description, "A sample package", "full-pkg: description")
  assertEqual(m.packageSection.license, "MIT", "full-pkg: license")
  assertEqualInt(m.packageSection.authors.count, 2, "full-pkg: author count")
  assertEqual(m.packageSection.authors[0], "Alice", "full-pkg: author[0]")
  assertEqual(m.packageSection.authors[1], "Bob", "full-pkg: author[1]")
}

// ─────────────────────────────────────────────────────────────────────────────
// §4. [dependencies] section — registry (version string) form
// ─────────────────────────────────────────────────────────────────────────────
func testDependencies(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[dependencies]\nFoo = \"1.2.3\"\nBar.Baz = \"^0.5\"\n"
  val m = parseOk(toml)
  assertEqualInt(m.deps.count, 2, "deps: two entries")
  assertEqual(m.deps[0].name, "Foo", "deps: first name")
  match m.deps[0].source {
    case Registry(version) -> assertEqual(version, "1.2.3", "deps: first version")
    case _ -> assertTrue(false, "deps: first source should be Registry")
  }
  assertEqual(m.deps[1].name, "Bar.Baz", "deps: second name")
  match m.deps[1].source {
    case Registry(version) -> assertEqual(version, "^0.5", "deps: second version")
    case _ -> assertTrue(false, "deps: second source should be Registry")
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §4b. [dependencies] — workspace dep form
// ─────────────────────────────────────────────────────────────────────────────
func testWorkspaceDep(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[dependencies]\n\"Lyric.Cache\" = { workspace = true }\n\"Lyric.Web\" = { workspace = true, version = \"0.1.0\" }\n"
  val m = parseOk(toml)
  assertEqualInt(m.deps.count, 2, "workspace-dep: two entries")
  assertEqual(m.deps[0].name, "Lyric.Cache", "workspace-dep: first name")
  match m.deps[0].source {
    case Workspace(versionOpt) -> {
      match versionOpt {
        case None -> ()
        case Some(_) -> assertTrue(false, "workspace-dep: first dep has no version constraint")
      }
    }
    case _ -> assertTrue(false, "workspace-dep: first source should be Workspace")
  }
  assertEqual(m.deps[1].name, "Lyric.Web", "workspace-dep: second name")
  match m.deps[1].source {
    case Workspace(versionOpt) -> {
      match versionOpt {
        case Some(v) -> assertEqual(v, "0.1.0", "workspace-dep: version constraint")
        case None -> assertTrue(false, "workspace-dep: second dep should have version constraint")
      }
    }
    case _ -> assertTrue(false, "workspace-dep: second source should be Workspace")
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §4c. [dependencies] — path dep form
// ─────────────────────────────────────────────────────────────────────────────
func testPathDep(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[dependencies]\nMyLib = { path = \"../mylib\" }\n"
  val m = parseOk(toml)
  assertEqualInt(m.deps.count, 1, "path-dep: one entry")
  assertEqual(m.deps[0].name, "MyLib", "path-dep: name")
  match m.deps[0].source {
    case Path(dir) -> assertEqual(dir, "../mylib", "path-dep: dir")
    case _ -> assertTrue(false, "path-dep: source should be Path")
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §4d. [dependencies] — git dep forms (tag, rev, branch, subdir)
// ─────────────────────────────────────────────────────────────────────────────
func testGitDepTag(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[dependencies]\nSomeLib = { git = \"https://github.com/user/repo\", tag = \"v1.0.0\" }\n"
  val m = parseOk(toml)
  assertEqualInt(m.deps.count, 1, "git-dep-tag: one entry")
  match m.deps[0].source {
    case Git(url, refKind, refValue, subdir) -> {
      assertEqual(url, "https://github.com/user/repo", "git-dep-tag: url")
      assertEqual(refKind, "tag", "git-dep-tag: ref kind")
      assertEqual(refValue, "v1.0.0", "git-dep-tag: tag name")
      match subdir {
        case None -> ()
        case Some(_) -> assertTrue(false, "git-dep-tag: no subdir")
      }
    }
    case _ -> assertTrue(false, "git-dep-tag: source should be Git")
  }
}

func testGitDepRev(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[dependencies]\nSomeLib = { git = \"https://github.com/user/repo\", rev = \"abc1234\" }\n"
  val m = parseOk(toml)
  assertEqualInt(m.deps.count, 1, "git-dep-rev: one entry")
  match m.deps[0].source {
    case Git(url, refKind, refValue, _) -> {
      assertEqual(url, "https://github.com/user/repo", "git-dep-rev: url")
      assertEqual(refKind, "rev", "git-dep-rev: ref kind")
      assertEqual(refValue, "abc1234", "git-dep-rev: rev SHA")
    }
    case _ -> assertTrue(false, "git-dep-rev: source should be Git")
  }
}

func testGitDepBranch(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[dependencies]\nSomeLib = { git = \"https://github.com/user/repo\", branch = \"main\" }\n"
  val m = parseOk(toml)
  assertEqualInt(m.deps.count, 1, "git-dep-branch: one entry")
  match m.deps[0].source {
    case Git(url, refKind, refValue, _) -> {
      assertEqual(url, "https://github.com/user/repo", "git-dep-branch: url")
      assertEqual(refKind, "branch", "git-dep-branch: ref kind")
      assertEqual(refValue, "main", "git-dep-branch: branch name")
    }
    case _ -> assertTrue(false, "git-dep-branch: source should be Git")
  }
}

func testGitDepSubdir(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[dependencies]\n\"Lyric.Cache\" = { git = \"https://github.com/nichobbs/lyric-lang\", tag = \"v0.1.0\", subdir = \"lyric-cache\" }\n"
  val m = parseOk(toml)
  assertEqualInt(m.deps.count, 1, "git-dep-subdir: one entry")
  match m.deps[0].source {
    case Git(url, refKind, refValue, subdir) -> {
      assertEqual(url, "https://github.com/nichobbs/lyric-lang", "git-dep-subdir: url")
      assertEqual(refKind, "tag", "git-dep-subdir: ref kind")
      assertEqual(refValue, "v0.1.0", "git-dep-subdir: tag name")
      match subdir {
        case Some(d) -> assertEqual(d, "lyric-cache", "git-dep-subdir: subdir")
        case None -> assertTrue(false, "git-dep-subdir: should have subdir")
      }
    }
    case _ -> assertTrue(false, "git-dep-subdir: source should be Git")
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §4e. [workspace] section
// ─────────────────────────────────────────────────────────────────────────────
func testWorkspaceSection(): Unit {
  val toml = "[workspace]\nexclude = [\"bootstrap\", \"docs\"]\n"
  // Two-level match avoids nested constructor patterns (case Ok(None) / case
  // Ok(Some(wr)) in a single match), which the self-hosted MSIL emitter does not
  // test recursively — the outer isinst for Ok passes regardless of the inner
  // Option value, causing Ok(None) to always win (#2580).
  match parseWorkspaceRoot(toml, "<test>") {
    case Err(e) -> assertTrue(false, "workspace-section: " + manifestErrorText(e))
    case Ok(wsOpt) -> {
      match wsOpt {
        case None -> assertTrue(false, "workspace-section: expected Some")
        case Some(wr) -> {
          assertEqualInt(wr.workspace.exclude.count, 2, "workspace-section: exclude count")
          assertEqual(wr.workspace.exclude[0], "bootstrap", "workspace-section: exclude[0]")
          assertEqual(wr.workspace.exclude[1], "docs", "workspace-section: exclude[1]")
        }
      }
    }
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §4f. [registry] section
// ─────────────────────────────────────────────────────────────────────────────
func testRegistrySection(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[registry]\ndotnet = \"https://pkgs.dev.azure.com/my-org/_packaging/my-feed/nuget/v3/index.json\"\n"
  val m = parseOk(toml)
  match m.registry {
    case None -> assertTrue(false, "registry: expected Some")
    case Some(rc) -> {
      match rc.dotnet {
        case Some(url) -> assertEqual(
          url,
          "https://pkgs.dev.azure.com/my-org/_packaging/my-feed/nuget/v3/index.json",
          "registry: dotnet url"
        )
        case None -> assertTrue(false, "registry: expected dotnet url")
      }
    }
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §5. [nuget] section
// ─────────────────────────────────────────────────────────────────────────────
func testNuget(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[nuget]\nNewtonsoft.Json = \"13.0.1\"\nSerilog = \"3.1.1\"\n\n[nuget.options]\ntarget = \"net10.0\"\nallow_native = true\n"
  val m = parseOk(toml)
  match m.nuget {
    case None -> assertTrue(false, "nuget: expected Some")
    case Some(n) -> {
      assertEqualInt(n.entries.count, 2, "nuget: entry count")
      assertEqual(n.entries[0].name, "Newtonsoft.Json", "nuget: entry[0].name")
      assertEqual(n.entries[0].version, "13.0.1", "nuget: entry[0].version")
      assertEqual(n.entries[1].name, "Serilog", "nuget: entry[1].name")
      match n.target {
        case None -> assertTrue(false, "nuget: expected target")
        case Some(t) -> assertEqual(t, "net10.0", "nuget: target")
      }
      assertTrue(n.allowNative, "nuget: allow_native")
    }
  }
}

// A non-string, non-table entry value (e.g. an integer) is rejected rather
// than silently skipped (#2744).
func testNugetInvalidValueType(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[nuget]\nNewtonsoft.Json = 42\n"
  val e = parseErr(toml)
  assertTrue(isInvalidField(e, "nuget", "Newtonsoft.Json"), "nuget-invalid-value: InvalidField for integer value")
}

// An inline table without a 'version' key is rejected rather than silently
// skipped (#2744).
func testNugetTableMissingVersion(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[nuget]\nSerilog = { features = [\"sinks\"] }\n"
  val e = parseErr(toml)
  assertTrue(isInvalidField(e, "nuget", "Serilog"), "nuget-table-no-version: InvalidField for missing 'version' key")
}

// ─────────────────────────────────────────────────────────────────────────────
// §5b. [maven] section (docs/31-maven-linking.md, D053)
// ─────────────────────────────────────────────────────────────────────────────
// Single coordinate; no [maven.options] -> repositories defaults to ["central"]
// and javaVersion is None.
func testMavenSingle(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[maven]\n\"org.postgresql:postgresql\" = \"42.7.3\"\n"
  val m = parseOk(toml)
  match m.maven {
    case None -> assertTrue(false, "maven-single: expected Some")
    case Some(mv) -> {
      assertEqualInt(mv.entries.count, 1, "maven-single: entry count")
      assertEqual(mv.entries[0].group, "org.postgresql", "maven-single: group")
      assertEqual(mv.entries[0].artifact, "postgresql", "maven-single: artifact")
      assertEqual(mv.entries[0].version, "42.7.3", "maven-single: version")
      assertEqualInt(mv.repositories.count, 1, "maven-single: default repo count")
      assertEqual(mv.repositories[0], "central", "maven-single: default repo")
      match mv.javaVersion {
        case None -> ()
        case Some(_) -> assertTrue(false, "maven-single: javaVersion defaults to None")
      }
    }
  }
}

// Multiple coordinates plus [maven.options] (repositories + java_version).
func testMavenMultiple(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[maven]\n\"com.fasterxml.jackson.core:jackson-databind\" = \"2.17.0\"\n\"org.slf4j:slf4j-api\" = \"2.0.12\"\n\n[maven.options]\nrepositories = [\"central\"]\njava_version = \"21\"\n"
  val m = parseOk(toml)
  match m.maven {
    case None -> assertTrue(false, "maven-multi: expected Some")
    case Some(mv) -> {
      assertEqualInt(mv.entries.count, 2, "maven-multi: entry count")
      assertEqual(mv.entries[0].group, "com.fasterxml.jackson.core", "maven-multi: group[0]")
      assertEqual(mv.entries[0].artifact, "jackson-databind", "maven-multi: artifact[0]")
      assertEqual(mv.entries[0].version, "2.17.0", "maven-multi: version[0]")
      assertEqual(mv.entries[1].group, "org.slf4j", "maven-multi: group[1]")
      assertEqual(mv.entries[1].artifact, "slf4j-api", "maven-multi: artifact[1]")
      assertEqual(mv.entries[1].version, "2.0.12", "maven-multi: version[1]")
      assertEqualInt(mv.repositories.count, 1, "maven-multi: repo count")
      assertEqual(mv.repositories[0], "central", "maven-multi: repo[0]")
      match mv.javaVersion {
        case Some(jv) -> assertEqual(jv, "21", "maven-multi: java_version")
        case None -> assertTrue(false, "maven-multi: expected java_version")
      }
    }
  }
}

// Extended { version = "..." } inline-table form, mirroring [nuget].
func testMavenExtended(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[maven]\n\"com.google.guava:guava\" = { version = \"33.2.1-jre\" }\n"
  val m = parseOk(toml)
  match m.maven {
    case None -> assertTrue(false, "maven-extended: expected Some")
    case Some(mv) -> {
      assertEqualInt(mv.entries.count, 1, "maven-extended: entry count")
      assertEqual(mv.entries[0].group, "com.google.guava", "maven-extended: group")
      assertEqual(mv.entries[0].artifact, "guava", "maven-extended: artifact")
      assertEqual(mv.entries[0].version, "33.2.1-jre", "maven-extended: version")
    }
  }
}

// Absence of a [maven] table -> None.
func testMavenAbsent(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[nuget]\nNewtonsoft.Json = \"13.0.1\"\n"
  val m = parseOk(toml)
  match m.maven {
    case None -> ()
    case Some(_) -> assertTrue(false, "maven-absent: expected None when no [maven] table")
  }
}

// A -SNAPSHOT version is rejected at parse time (B0054).
func testMavenSnapshotRejected(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[maven]\n\"org.example:lib\" = \"1.0.0-SNAPSHOT\"\n"
  val e = parseErr(toml)
  assertTrue(isInvalidField(e, "maven", "org.example:lib"), "maven-snapshot: InvalidField(maven, org.example:lib)")
}

// [native] table: triple, opt_level, extra_libs (N6.4).
func testNativeSection(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[native]\ntriple = \"x86_64-unknown-linux-gnu\"\nopt_level = \"3\"\nextra_libs = [\"ssl\", \"crypto\"]\n"
  val m = parseOk(toml)
  match m.native {
    case None -> assertTrue(false, "native: expected Some")
    case Some(nc) -> {
      assertEqual(nc.triple, "x86_64-unknown-linux-gnu", "native: triple")
      assertEqual(nc.optLevel, "3", "native: opt_level")
      assertEqualInt(nc.extraLibs.count, 2, "native: extra_libs count")
      assertEqual(nc.extraLibs[0], "ssl", "native: extra_libs[0]")
      assertEqual(nc.extraLibs[1], "crypto", "native: extra_libs[1]")
    }
  }
}

// Partial [native] table: fields not set take their defaults (empty
// triple/opt, no libs) — the build layer then substitutes host triple and
// -O2.  (A header-only [native] table with no keys parses to None, like
// an empty [maven]/[nuget]; that is the `native absent` case.)
func testNativeDefaults(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[native]\ntriple = \"aarch64-apple-darwin\"\n"
  val m = parseOk(toml)
  match m.native {
    case None -> assertTrue(false, "native-defaults: expected Some when [native] sets a key")
    case Some(nc) -> {
      assertEqual(nc.triple, "aarch64-apple-darwin", "native-defaults: triple")
      assertEqual(nc.optLevel, "", "native-defaults: opt_level defaults to empty")
      assertEqualInt(nc.extraLibs.count, 0, "native-defaults: no extra_libs")
    }
  }
}

// Absence of a [native] table -> None.
func testNativeAbsent(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n"
  val m = parseOk(toml)
  match m.native {
    case None -> ()
    case Some(_) -> assertTrue(false, "native-absent: expected None when no [native] table")
  }
}

// A header-only [native] table with no key-value entries -> None, exactly
// like an empty [maven]/[nuget] (hasSection needs at least one entry), so
// the build layer applies its built-in defaults (#4862).
func testNativeEmptyTable(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[native]\n"
  val m = parseOk(toml)
  match m.native {
    case None -> ()
    case Some(_) -> assertTrue(false, "native-empty: header-only [native] table parses to None")
  }
}

// An out-of-range opt_level is rejected at parse time.
func testNativeInvalidOpt(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[native]\nopt_level = \"9\"\n"
  val e = parseErr(toml)
  assertTrue(isInvalidField(e, "native", "opt_level"), "native-invalid-opt: InvalidField(native, opt_level)")
}

// An extra_libs entry with whitespace is rejected at parse time (#4865) —
// it would otherwise become a broken `-l<name>` clang flag.
func testNativeInvalidLib(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[native]\nextra_libs = [\"ssl bad\"]\n"
  val e = parseErr(toml)
  assertTrue(isInvalidField(e, "native", "extra_libs"), "native-invalid-lib: InvalidField(native, extra_libs)")
}

// An empty extra_libs entry hits the `name.length == 0` branch of
// invalidLibName, distinct from the whitespace branch above (#4872).
func testNativeEmptyLib(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[native]\nextra_libs = [\"\"]\n"
  val e = parseErr(toml)
  assertTrue(isInvalidField(e, "native", "extra_libs"), "native-empty-lib: InvalidField(native, extra_libs)")
}

// A `-l`-flag written where a bare name belongs is rejected — it would
// otherwise become `-l-lssl` at link time (#4875).
func testNativeFlagLib(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[native]\nextra_libs = [\"-lssl\"]\n"
  val e = parseErr(toml)
  assertTrue(isInvalidField(e, "native", "extra_libs"), "native-flag-lib: InvalidField(native, extra_libs)")
}

// A stray carriage return (from a CRLF-edited manifest) inside a lib name
// is rejected alongside the other whitespace forms (#4874).
func testNativeCrLib(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[native]\nextra_libs = [\"ss\rl\"]\n"
  val e = parseErr(toml)
  assertTrue(isInvalidField(e, "native", "extra_libs"), "native-cr-lib: InvalidField(native, extra_libs)")
}

// Malformed coordinate keys (no ':' or more than one ':') are rejected.
func testMavenMalformedCoordinate(): Unit {
  val noColon = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[maven]\n\"just-an-artifact\" = \"1.0.0\"\n"
  val e1 = parseErr(noColon)
  assertTrue(isInvalidField(e1, "maven", "just-an-artifact"), "maven-malformed: InvalidField for missing ':'")

  val twoColons = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[maven]\n\"a:b:c\" = \"1.0.0\"\n"
  val e2 = parseErr(twoColons)
  assertTrue(isInvalidField(e2, "maven", "a:b:c"), "maven-malformed: InvalidField for two ':'")

  // Empty-half variants: ':artifact' (empty group) and 'group:' (empty artifact).
  // These are distinct validation branches from the no-colon / two-colon cases.
  val emptyGroup = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[maven]\n\":my-artifact\" = \"1.0.0\"\n"
  val e3 = parseErr(emptyGroup)
  assertTrue(isInvalidField(e3, "maven", ":my-artifact"), "maven-malformed: InvalidField for empty group half")

  val emptyArtifact = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[maven]\n\"com.example:\" = \"1.0.0\"\n"
  val e4 = parseErr(emptyArtifact)
  assertTrue(isInvalidField(e4, "maven", "com.example:"), "maven-malformed: InvalidField for empty artifact half")
}

// A non-string, non-table entry value (e.g. an integer) is rejected rather
// than silently skipped (#2744).
func testMavenInvalidValueType(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[maven]\n\"com.example:lib\" = 42\n"
  val e = parseErr(toml)
  assertTrue(isInvalidField(e, "maven", "com.example:lib"), "maven-invalid-value: InvalidField for integer value")
}

// An inline table without a 'version' key is rejected rather than silently
// skipped (#2744).
func testMavenTableMissingVersion(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[maven]\n\"com.example:lib\" = { classifier = \"tests\" }\n"
  val e = parseErr(toml)
  assertTrue(
    isInvalidField(e, "maven", "com.example:lib"),
    "maven-table-no-version: InvalidField for missing 'version' key"
  )
}

// ─────────────────────────────────────────────────────────────────────────────
// [build.define] table (docs/60 §3.1)
// ─────────────────────────────────────────────────────────────────────────────
// Look up a "key=value" entry's value in a build-defines list.
func findBuildDefine(defs: in List[String], key: in String): Option[String] {
  var i = 0
  while i < defs.count {
    val eq = key + "="
    if Str.startsWith(defs[i], eq) {
      return Some(value = Str.substring(defs[i], eq.length))
    }
    i += 1
  }
  None
}

// A `[build.define]` table alongside `[build] kind = "exe"`: both parse.
func testBuildDefineWithKind(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[build]\nkind = \"exe\"\n\n[build.define]\nbuild_channel = \"stable\"\napi_base = \"https://api.example.com\"\n"
  val m = parseOk(toml)
  match m.build {
    case None -> assertTrue(false, "build-define-with-kind: expected Some(BuildSection)")
    case Some(b) -> assertEqual(b.kind, "exe", "build-define-with-kind: kind preserved")
  }
  val defs = getManifestBuildDefines(m)
  assertEqualInt(defs.count, 2, "build-define-with-kind: two defines")
  match findBuildDefine(defs, "build_channel") {
    case Some(v) -> assertEqual(v, "stable", "build-define-with-kind: build_channel value")
    case None -> assertTrue(false, "build-define-with-kind: build_channel present")
  }
  match findBuildDefine(defs, "api_base") {
    case Some(v) -> assertEqual(v, "https://api.example.com", "build-define-with-kind: api_base value")
    case None -> assertTrue(false, "build-define-with-kind: api_base present")
  }
}

// ─── [build] shape / profile axes (docs/63 band B0) ──────────────────────────
// All three axes default independently when `[build]` is absent entirely.
func testBuildAxesDefaults(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[build.define]\nk = \"v\"\n"
  val m = parseOk(toml)
  match m.build {
    case None -> assertTrue(false, "build-axes-defaults: expected Some(BuildSection)")
    case Some(b) -> {
      assertEqual(b.kind, "lib", "build-axes-defaults: kind defaults to lib")
      assertEqual(b.shape, "portable", "build-axes-defaults: shape defaults to portable")
      assertEqual(b.profile, "debug", "build-axes-defaults: profile defaults to debug")
      // #6268: a `[build.define]`-only manifest declares neither axis, so both
      // `*Declared` bits are false even though `shape`/`profile` carry their
      // default strings — distinguishing "declared portable" from "said
      // nothing" is the whole point of these two fields.
      assertFalse(b.shapeDeclared, "build-axes-defaults: shape was never declared")
      assertFalse(b.profileDeclared, "build-axes-defaults: profile was never declared")
    }
  }
}

// Each axis parses independently of the others.
func testBuildAxesExplicit(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[build]\nkind = \"exe\"\nshape = \"aot\"\nprofile = \"release\"\n"
  val m = parseOk(toml)
  match m.build {
    case None -> assertTrue(false, "build-axes-explicit: expected Some(BuildSection)")
    case Some(b) -> {
      assertEqual(b.kind, "exe", "build-axes-explicit: kind")
      assertEqual(b.shape, "aot", "build-axes-explicit: shape")
      assertEqual(b.profile, "release", "build-axes-explicit: profile")
      assertTrue(b.shapeDeclared, "build-axes-explicit: shape was declared")
      assertTrue(b.profileDeclared, "build-axes-explicit: profile was declared")
    }
  }
}

// Setting only `shape` leaves kind and profile at their defaults — the axes are
// genuinely independent, not a single packed setting.
func testBuildShapeOnly(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[build]\nshape = \"standalone\"\n"
  val m = parseOk(toml)
  match m.build {
    case None -> assertTrue(false, "build-shape-only: expected Some(BuildSection)")
    case Some(b) -> {
      assertEqual(b.kind, "lib", "build-shape-only: kind still defaults")
      assertEqual(b.shape, "standalone", "build-shape-only: shape set")
      assertEqual(b.profile, "debug", "build-shape-only: profile still defaults")
      // #6268: the two `*Declared` bits are independent of each other, just
      // like the two axes they describe.
      assertTrue(b.shapeDeclared, "build-shape-only: shape was declared")
      assertFalse(b.profileDeclared, "build-shape-only: profile was never declared")
    }
  }
}

// The wasm32 output shapes are manifest-selectable (docs/35 W3/W4).
func testBuildWasmShapes(): Unit {
  for name in ["module", "component"] {
    val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[build]\nshape = \"" + name + "\"\n"
    val m = parseOk(toml)
    match m.build {
      case None -> assertTrue(false, "build-wasm-shapes: expected Some(BuildSection) for " + name)
      case Some(b) -> {
        assertEqual(b.shape, name, "build-wasm-shapes: shape " + name)
        assertTrue(b.shapeDeclared, "build-wasm-shapes: declared " + name)
      }
    }
  }
}

// `[wasm]` carries the component version, world and stack size (docs/35 section 8).
func testWasmTable(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[wasm]\nversion = \"1.2.0\"\nworld = \"my-world\"\nstack = 131072\n"
  val m = parseOk(toml)
  match m.native {
    case None -> assertTrue(false, "wasm-table: expected a native config carrying [wasm]")
    case Some(n) -> {
      assertEqual(n.wasmVersion, "1.2.0", "wasm-table: version")
      assertEqual(n.wasmWorld, "my-world", "wasm-table: world")
      assertEqualInt(n.wasmStack, 131072, "wasm-table: stack")
      assertEqual(n.triple, "", "wasm-table: no [native] keys, so no triple")
    }
  }
  for bad in ["version = \"1.2\"", "world = \"My World\"", "stack = 100", "stack = 0", "stack = \"131072\"", "version = 1", "world = 2"] {
    val t = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[wasm]\n" + bad + "\n"
    match parseManifest(t, "lyric.toml") {
      case Ok(_) -> assertTrue(false, "wasm-table: expected a rejection of " + bad)
      case Err(_) -> ()
    }
  }
}

func testNpmTable(): Unit {
  val head = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n"
  val m = parseOk(
    head +
      "[npm]\n\"node-fetch\" = \"^3\"\n\"@aws-sdk/client-s3\" = { version = \"^3.600\" }\n\n[npm.options]\nregistry = \"https://npm.example.com/\"\n"
  )
  match m.npm {
    case None -> assertTrue(false, "npm-table: expected Some(NpmSection)")
    case Some(n) -> {
      assertEqualInt(n.entries.count, 2, "npm-table: entry count")
      assertEqual(n.entries[0].name, "node-fetch", "npm-table: first name")
      assertEqual(n.entries[0].version, "^3", "npm-table: first range")
      assertEqual(n.entries[0].ident, "NodeFetch", "npm-table: first ident")
      assertEqual(n.entries[1].name, "@aws-sdk/client-s3", "npm-table: scoped name")
      assertEqual(n.entries[1].version, "^3.600", "npm-table: inline-table range")
      assertEqual(n.entries[1].ident, "AwsSdk.ClientS3", "npm-table: scoped ident")
      assertEqual(n.registry, "https://npm.example.com/", "npm-table: registry")
    }
  }
  match parseOk(head).npm {
    case None -> ()
    case Some(_) -> assertTrue(false, "npm-table: absent table must stay None")
  }
  match m.npm {
    case Some(n) -> assertEqual(n.manager, "npm", "npm-table: npm is the default manager")
    case None -> ()
  }
  for mgr in ["npm", "pnpm", "yarn"] {
    match parseOk(head + "[npm]\n\"zod\" = \"^3\"\n\n[npm.options]\nmanager = \"" + mgr + "\"\n").npm {
      case Some(n) -> assertEqual(n.manager, mgr, "npm-table: manager " + mgr)
      case None -> assertTrue(false, "npm-table: expected an [npm] section for manager " + mgr)
    }
  }
  for bad in ["manager = \"bun\"", "manager = 3"] {
    match parseManifest(head + "[npm]\n\"zod\" = \"^3\"\n\n[npm.options]\n" + bad + "\n", "lyric.toml") {
      case Ok(_) -> assertTrue(false, "npm-table: expected a rejection of " + bad)
      case Err(_) -> ()
    }
  }
  assertEqual(npmPackageIdent("7zip"), "N7zip", "npm-ident: leading digit")
  assertEqual(npmPackageIdent("left_pad.js"), "LeftPadJs", "npm-ident: separators")
  val bads = [
    "\"Bad Name\" = \"1\"",
    "\"_hidden\" = \"1\"",
    "\"@scope\" = \"1\"",
    "\"@a/b/c\" = \"1\"",
    "\"zod\" = \"\"",
    "\"zod\" = 3",
    "\"---\" = \"1\"",
    "\"foo-bar\" = \"1\"\n\"foo_bar\" = \"1\"",
    "\"aws-sdk__client-s3\" = \"1\"\n\"@aws-sdk/client-s3\" = \"1\"",
    "\"zod\" = \"1\\\"2\"",
    "\"zod\" = \"^$1\""
  ]
  for bad in bads {
    match parseManifest(head + "[npm]\n" + bad + "\n", "lyric.toml") {
      case Ok(_) -> assertTrue(false, "npm-table: expected a rejection of " + bad)
      case Err(_) -> ()
    }
  }
  for opt in ["registry = \"ftp://x\"", "registry = 5"] {
    match parseManifest(head + "[npm]\n\"zod\" = \"^3\"\n\n[npm.options]\n" + opt + "\n", "lyric.toml") {
      case Ok(_) -> assertTrue(false, "npm-table: expected a rejection of " + opt)
      case Err(_) -> ()
    }
  }
}

// Symmetric to `testBuildShapeOnly`: declaring only `profile` leaves
// `shapeDeclared` false (#6268).
func testBuildProfileOnlyDeclared(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[build]\nprofile = \"release\"\n"
  val m = parseOk(toml)
  match m.build {
    case None -> assertTrue(false, "build-profile-only: expected Some(BuildSection)")
    case Some(b) -> {
      assertEqual(b.shape, "portable", "build-profile-only: shape still defaults")
      assertEqual(b.profile, "release", "build-profile-only: profile set")
      assertFalse(b.shapeDeclared, "build-profile-only: shape was never declared")
      assertTrue(b.profileDeclared, "build-profile-only: profile was declared")
    }
  }
}

// docs/63 §6: `kind = "aot"` is a HARD ERROR naming F0042 and the replacement,
// never a silent remap to shape = "aot". A manifest must not be quietly
// downgraded to a portable DLL, nor quietly upgraded to an AOT build.
func testBuildKindAotRejected(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[build]\nkind = \"aot\"\n"
  val msg = manifestErrorText(parseErr(toml))
  assertTrue(Str.contains(msg, "F0042"), "kind-aot: names F0042, got: " + msg)
  assertTrue(Str.contains(msg, "shape"), "kind-aot: names the shape replacement, got: " + msg)
}

func testBuildShapeInvalidRejected(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[build]\nshape = \"wat\"\n"
  val msg = manifestErrorText(parseErr(toml))
  assertTrue(Str.contains(msg, "portable"), "bad-shape: lists the valid values, got: " + msg)
}

func testBuildProfileInvalidRejected(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[build]\nprofile = \"fast\"\n"
  val msg = manifestErrorText(parseErr(toml))
  assertTrue(Str.contains(msg, "debug"), "bad-profile: lists the valid values, got: " + msg)
}

// A `[build.define]` table with no `[build]` header: kind defaults to "lib",
// the defines are still collected.
func testBuildDefineWithoutBuild(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[build.define]\nchannel = \"nightly\"\n"
  val m = parseOk(toml)
  match m.build {
    case None -> assertTrue(false, "build-define-only: expected Some(BuildSection) with default kind")
    case Some(b) -> assertEqual(b.kind, "lib", "build-define-only: kind defaults to lib")
  }
  match findBuildDefine(getManifestBuildDefines(m), "channel") {
    case Some(v) -> assertEqual(v, "nightly", "build-define-only: channel value")
    case None -> assertTrue(false, "build-define-only: channel present")
  }
}

// No `[build.define]` table -> empty define list.
func testBuildDefineAbsent(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n"
  val m = parseOk(toml)
  assertEqualInt(getManifestBuildDefines(m).count, 0, "build-define-absent: no defines")
}

// A non-string `[build.define]` value is rejected (docs/60 §4: String-only).
func testBuildDefineInvalidValueType(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[build.define]\nport = 8080\n"
  val e = parseErr(toml)
  assertTrue(isInvalidField(e, "build.define", "port"), "build-define-nonstring: InvalidField for a non-string value")
}

// ─────────────────────────────────────────────────────────────────────────────
// §6. [project] section
// ─────────────────────────────────────────────────────────────────────────────
func testProject(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[project]\nname = \"MyApp\"\noutput = \"exe\"\n\n[project.packages]\nCore = \"../core\"\nUtils = \"../utils\"\n"
  val m = parseOk(toml)
  match m.project {
    case None -> assertTrue(false, "project: expected Some")
    case Some(p) -> {
      assertEqual(p.name, "MyApp", "project: name")
      assertEqual(p.output, "exe", "project: output")
      assertEqualInt(p.packages.count, 2, "project: packages count")
      assertEqual(p.packages[0].name, "Core", "project: pkg[0].name")
      assertEqual(p.packages[0].path, "../core", "project: pkg[0].path")
      assertEqual(p.packages[1].name, "Utils", "project: pkg[1].path")
    }
  }
}

func testProjectMultiFilePkg(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[project]\nname = \"MyApp\"\noutput = \"exe\"\n\n[project.packages]\nCore = \"../core\"\nLambda = [\"src/lambda.l\", \"src/lambda_web.l\"]\n"
  val m = parseOk(toml)
  match m.project {
    case None -> assertTrue(false, "multi-file pkg: expected Some project")
    case Some(p) -> {
      assertEqualInt(p.packages.count, 2, "multi-file pkg: packages count")
      assertEqual(p.packages[0].name, "Core", "multi-file pkg: pkg[0].name")
      assertEqual(p.packages[0].path, "../core", "multi-file pkg: pkg[0].path single")
      assertEqualInt(p.packages[0].paths.count, 0, "multi-file pkg: pkg[0].paths empty for single")
      assertEqual(p.packages[1].name, "Lambda", "multi-file pkg: pkg[1].name")
      assertEqualInt(p.packages[1].paths.count, 2, "multi-file pkg: pkg[1].paths count")
      assertEqual(p.packages[1].paths[0], "src/lambda.l", "multi-file pkg: pkg[1].paths[0]")
      assertEqual(p.packages[1].paths[1], "src/lambda_web.l", "multi-file pkg: pkg[1].paths[1]")
    }
  }
}

// #6579: `{ path = "...", test_only = true }` inline-table form.
func testProjectTestOnlyPackage(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[project]\nname = \"MyApp\"\n\n[project.packages]\nCore = \"src/core.l\"\nFixture = { path = \"src/fixture.l\", test_only = true }\n"
  val m = parseOk(toml)
  match m.project {
    case None -> assertTrue(false, "test-only pkg: expected Some project")
    case Some(p) -> {
      assertEqualInt(p.packages.count, 2, "test-only pkg: packages count")
      assertEqual(p.packages[0].name, "Core", "test-only pkg: pkg[0].name")
      assertFalse(p.packages[0].testOnly, "test-only pkg: a bare-string entry is never test_only")
      assertEqual(p.packages[1].name, "Fixture", "test-only pkg: pkg[1].name")
      assertEqual(p.packages[1].path, "src/fixture.l", "test-only pkg: pkg[1].path from the inline table")
      assertTrue(p.packages[1].testOnly, "test-only pkg: pkg[1].testOnly is true")
    }
  }
}

// An inline-table entry with no `test_only` key defaults to false — the
// table FORM alone doesn't imply test-only-ness, only the explicit key does.
func testProjectTableFormWithoutTestOnly(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[project]\nname = \"MyApp\"\n\n[project.packages]\nCore = { path = \"src/core.l\" }\n"
  val m = parseOk(toml)
  match m.project {
    case None -> assertTrue(false, "table-form-no-test-only: expected Some project")
    case Some(p) -> {
      assertEqualInt(p.packages.count, 1, "table-form-no-test-only: packages count")
      assertEqual(p.packages[0].path, "src/core.l", "table-form-no-test-only: path from the inline table")
      assertFalse(p.packages[0].testOnly, "table-form-no-test-only: defaults to false when the key is absent")
    }
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §7. [features] section
// ─────────────────────────────────────────────────────────────────────────────
func testFeatures(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[features]\ndefault = [\"logging\"]\nlogging = []\nmetrics = []\n"
  val m = parseOk(toml)
  match m.features {
    case None -> assertTrue(false, "features: expected Some")
    case Some(f) -> {
      assertTrue(f.declared.count >= 2, "features: at least 2 declared")
      assertTrue(f.defaults.count >= 1, "features: at least 1 default")
    }
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §8. Comments and whitespace tolerance
// ─────────────────────────────────────────────────────────────────────────────
func testComments(): Unit {
  val toml = "# Top-level comment\n[package]\n# inline comment\nname = \"hello\" # trailing comment\nversion = \"1.0.0\"\n"
  val m = parseOk(toml)
  assertEqual(m.packageSection.name, "hello", "comments: name parsed")
  assertEqual(m.packageSection.version, "1.0.0", "comments: version parsed")
}

// CRLF (`\r\n`) line endings parse identically to LF — regression test for
// the `skipWhitespace` fix that treats `\r` as horizontal whitespace so a
// Windows checkout of a manifest doesn't fail with "unexpected character
// '\r'" (#3940).
func testCrlfLineEndings(): Unit {
  val toml = "[package]\r\nname = \"foo\"\r\nversion = \"0.1.0\"\r\n"
  val m = parseOk(toml)
  assertEqual(m.packageSection.name, "foo", "crlf: name parsed")
  assertEqual(m.packageSection.version, "0.1.0", "crlf: version parsed")
}

// CRLF tolerance also applies past the [package] section: dependencies,
// comments, and inline tables all sit behind the same `skipWhitespace` call.
func testCrlfFullManifest(): Unit {
  val toml = "# top comment\r\n[package]\r\nname = \"app\"\r\nversion = \"0.1.0\"\r\n\r\n" +
    "[dependencies]\r\nFoo = \"1.2.3\"\r\n\r\n[nuget]\r\nSerilog = \"3.1.1\" # trailing\r\n"
  val m = parseOk(toml)
  assertEqual(m.packageSection.name, "app", "crlf-full: name parsed")
  assertEqualInt(m.deps.count, 1, "crlf-full: one dependency")
  assertEqual(m.deps[0].name, "Foo", "crlf-full: dep name")
  match m.nuget {
    case None -> assertTrue(false, "crlf-full: expected nuget section")
    case Some(n) -> assertEqualInt(n.entries.count, 1, "crlf-full: one nuget entry")
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §9. Error: missing required [package] section fields
// ─────────────────────────────────────────────────────────────────────────────
func testMissingName(): Unit {
  val toml = "[package]\nversion = \"1.0.0\"\n"
  val e = parseErr(toml)
  assertTrue(isMissingField(e, "package", "name"), "missing-name: MissingField(package, name)")
}

func testMissingVersion(): Unit {
  val toml = "[package]\nname = \"mylib\"\n"
  val e = parseErr(toml)
  assertTrue(isMissingField(e, "package", "version"), "missing-version: MissingField(package, version)")
}

// ─────────────────────────────────────────────────────────────────────────────
// §10. filePath is recorded correctly
// ─────────────────────────────────────────────────────────────────────────────
func testFilePath(): Unit {
  val toml = "[package]\nname = \"x\"\nversion = \"0.0.1\"\n"
  val m = parseOk(toml)
  assertEqual(m.filePath, "<test>", "filepath: stored verbatim")
}

// ─────────────────────────────────────────────────────────────────────────────
// §11. Error message formatting smoke test — exercises each ManifestError
// variant via the local manifestErrorText helper (mirrors ManifestError.message
// from Lyric.Manifest; the cross-package associated function is not resolvable
// in the self-hosted pipeline, #2580).
// ─────────────────────────────────────────────────────────────────────────────
func testErrorMessage(): Unit {
  val e1 = MissingField(section = "package", field = "name")
  val msg1 = manifestErrorText(e1)
  assertTrue(msg1.length > 0, "error-message: MissingField non-empty")
  val e2 = InvalidField(section = "package", field = "version", message = "bad")
  val msg2 = manifestErrorText(e2)
  assertTrue(msg2.length > 0, "error-message: InvalidField non-empty")
  val e3 = ParseError(filePath = "f", line = 1, column = 1, message = "unexpected")
  val msg3 = manifestErrorText(e3)
  assertTrue(msg3.length > 0, "error-message: ParseError non-empty")
}

// ─────────────────────────────────────────────────────────────────────────────
// §12. Unknown sections are silently ignored
// ─────────────────────────────────────────────────────────────────────────────
func testUnknownSectionIgnored(): Unit {
  val toml = "[package]\nname = \"app\"\nversion = \"1.0.0\"\n\n[unknown_section]\nsome_key = \"some_value\"\n"
  val m = parseOk(toml)
  assertEqual(m.packageSection.name, "app", "unknown-section: name unchanged")
}

// ─────────────────────────────────────────────────────────────────────────────
// Test items
// ─────────────────────────────────────────────────────────────────────────────
test "minimal manifest" {
  testMinimal()
}

test "full package section" {
  testFullPackage()
}

test "dependencies registry form" {
  testDependencies()
}

test "workspace dep" {
  testWorkspaceDep()
}

test "path dep" {
  testPathDep()
}

test "git dep tag" {
  testGitDepTag()
}

test "git dep rev" {
  testGitDepRev()
}

test "git dep branch" {
  testGitDepBranch()
}

test "git dep subdir" {
  testGitDepSubdir()
}

// A registry or git source generator may pin the publisher key it must be
// signed with (D266); a path or workspace one is built from source and cannot.
// A bare `[workspace]` header with nothing under it is a workspace with no
// excludes: the header leaves no key/value entry behind, so it is found by a
// header scan (the #5865 shape, here for `[workspace]`).
test "a bare [workspace] header is a workspace root" {
  match parseWorkspaceRoot("[workspace]\n", "<test>") {
    case Err(e) -> assertTrue(false, "bare workspace: " + manifestErrorText(e))
    case Ok(wsOpt) -> match wsOpt {
      case None -> assertTrue(false, "bare workspace: expected a workspace root")
      case Some(wr) -> assertEqualInt(wr.workspace.exclude.count, 0, "bare workspace: no excludes")
    }
  }
  match parseManifest("[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[workspace]\n", "<test>") {
    case Err(e) -> assertTrue(false, "package with a bare workspace: " + manifestErrorText(e))
    case Ok(m) -> assertTrue(isSome(m.workspace), "a package manifest's bare [workspace] header is kept")
  }
  match parseWorkspaceRoot("[package]\nname = \"app\"\nversion = \"0.1.0\"\n", "<test>") {
    case Err(e) -> assertTrue(false, "no workspace: " + manifestErrorText(e))
    case Ok(wsOpt) -> assertTrue(not isSome(wsOpt), "no [workspace] header, no workspace root")
  }
}

test "a dependency key pins a registry or git generator's publisher key" {
  val key = "lyric-ed25519:3n4HgvX0n3T1wW2B5n2Lu6h0J1lB0fN7m9s8c7R5q4E="
  val m = parseOk(
    "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[dependencies]\nGen = { version = \"1.0.0\", key = \"" +
      key +
      "\" }\nGit = { git = \"https://example.com/g\", tag = \"v1\", key = \"" +
      key +
      "\" }\nPlain = \"2.0.0\"\n"
  )
  match m.deps[0].key {
    case Some(k) -> assertEqual(k, key, "registry dependency key")
    case None -> assertTrue(false, "registry dependency key is missing")
  }
  match m.deps[1].key {
    case Some(k) -> assertEqual(k, key, "git dependency key")
    case None -> assertTrue(false, "git dependency key is missing")
  }
  assertTrue(not isSome(m.deps[2].key), "no key unless one is given")
  val onPath = manifestErrorText(
    parseErr(
      "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[dependencies]\nGen = { path = \"../gen\", key = \"" +
        key +
        "\" }\n"
    )
  )
  assertTrue(Str.contains(onPath, "registry or git dependency"), "a path dependency cannot pin a key: " + onPath)
  val malformed = manifestErrorText(
    parseErr(
      "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[dependencies]\nGen = { version = \"1.0.0\", key = \"abc\" }\n"
    )
  )
  assertTrue(Str.contains(malformed, "lyric-ed25519:"), "a key must look like a public key: " + malformed)
}

test "workspace section" {
  testWorkspaceSection()
}

test "registry section" {
  testRegistrySection()
}

test "nuget section" {
  testNuget()
}

test "nuget invalid value type" {
  testNugetInvalidValueType()
}

test "nuget table missing version" {
  testNugetTableMissingVersion()
}

test "maven single entry" {
  testMavenSingle()
}

test "maven multiple entries" {
  testMavenMultiple()
}

test "maven extended options" {
  testMavenExtended()
}

test "maven absent" {
  testMavenAbsent()
}

test "maven snapshot rejected" {
  testMavenSnapshotRejected()
}

test "maven malformed coordinate" {
  testMavenMalformedCoordinate()
}

test "maven invalid value type" {
  testMavenInvalidValueType()
}

test "maven table missing version" {
  testMavenTableMissingVersion()
}

test "native section" {
  testNativeSection()
}

test "native defaults" {
  testNativeDefaults()
}

test "native absent" {
  testNativeAbsent()
}

test "native empty table" {
  testNativeEmptyTable()
}

test "native invalid opt_level" {
  testNativeInvalidOpt()
}

test "native invalid extra_libs" {
  testNativeInvalidLib()
}

test "native empty extra_libs" {
  testNativeEmptyLib()
}

test "native flag-form extra_libs" {
  testNativeFlagLib()
}

test "native carriage-return extra_libs" {
  testNativeCrLib()
}

test "build.define with [build] kind" {
  testBuildDefineWithKind()
}

test "build.define without [build] header" {
  testBuildDefineWithoutBuild()
}

test "[build] axes default independently" {
  testBuildAxesDefaults()
}

test "[build] kind/shape/profile parse independently" {
  testBuildAxesExplicit()
}

test "[build] shape alone leaves kind and profile at defaults" {
  testBuildShapeOnly()
  testBuildWasmShapes()
  testWasmTable()
}

test "[npm] table: entries, idents, registry, rejections" {
  testNpmTable()
}

test "[build] profile alone leaves shapeDeclared false (#6268)" {
  testBuildProfileOnlyDeclared()
}

test "[build] kind = aot is a hard F0042 error (docs/63 clean break)" {
  testBuildKindAotRejected()
}

test "[build] shape rejects an unknown value" {
  testBuildShapeInvalidRejected()
}

test "[build] profile rejects an unknown value" {
  testBuildProfileInvalidRejected()
}

test "build.define absent" {
  testBuildDefineAbsent()
}

test "build.define non-string value rejected" {
  testBuildDefineInvalidValueType()
}

test "project section" {
  testProject()
}

test "project multi-file package (VStrList)" {
  testProjectMultiFilePkg()
}

test "project [project.packages] test_only inline-table form (#6579)" {
  testProjectTestOnlyPackage()
}

test "project [project.packages] table form without test_only defaults to false" {
  testProjectTableFormWithoutTestOnly()
}

test "features section" {
  testFeatures()
}

test "comments and whitespace" {
  testComments()
}

test "CRLF line endings" {
  testCrlfLineEndings()
}

test "CRLF full manifest" {
  testCrlfFullManifest()
}

test "missing name error" {
  testMissingName()
}

test "missing version error" {
  testMissingVersion()
}

test "filePath recorded" {
  testFilePath()
}

test "error message formatting" {
  testErrorMessage()
}

test "unknown section ignored" {
  testUnknownSectionIgnored()
}

test "integer value overflow rejected, not panicked" {
  // Pins the #5479/#5491 guard in parseValue: an integer literal >= 2^31 in
  // a (dependency's, untrusted) manifest used to overflow the checked-Int
  // accumulator and panic the process, bypassing the Result[..., ManifestError]
  // contract.  It must now surface a clean ParseError instead.
  val e = parseErr("[package]\nname = \"x\"\nversion = \"1.0\"\nbogus = 9999999999\n")
  assertTrue(isParseError(e), "overflowing integer literal yields a ParseError")
  assertTrue(manifestErrorText(e).contains("out of range"), "error names the out-of-range condition")
}

test "largest in-range integer value accepted" {
  // The exact Int32 max (2147483647) must parse cleanly — the guard rejects
  // only values that would exceed it, so this is the boundary that must pass.
  val m = parseOk("[package]\nname = \"x\"\nversion = \"1.0\"\nmaxint = 2147483647\n")
  assertEqual(m.packageSection.name, "x", "in-range integer value does not disturb parsing")
}

test "[contracts] section with enabled = true" {
  val toml = "[package]\nname = \"test-pkg\"\nversion = \"1.0.0\"\n[contracts]\nenabled = true\n"
  val m = parseOk(toml)
  match m.contracts {
    case Some(cs) -> assertTrue(cs.enabled, "[contracts] enabled = true is parsed correctly")
    case None -> panic("[contracts] section should be present")
  }
}

test "[contracts] section with enabled = false" {
  val toml = "[package]\nname = \"test-pkg\"\nversion = \"1.0.0\"\n[contracts]\nenabled = false\n"
  val m = parseOk(toml)
  match m.contracts {
    case Some(cs) -> assertTrue(not cs.enabled, "[contracts] enabled = false is parsed correctly")
    case None -> panic("[contracts] section should be present")
  }
}

test "[contracts] section defaults to enabled when absent" {
  val toml = "[package]\nname = \"test-pkg\"\nversion = \"1.0.0\"\n"
  val m = parseOk(toml)
  match m.contracts {
    case Some(_) -> panic("[contracts] section should not be present")
    case None -> ()
  }
}

test "[contracts] enabled = true when explicitly set" {
  val toml = "[package]\nname = \"test-pkg\"\nversion = \"1.0.0\"\n[contracts]\nenabled = true\n"
  val m = parseOk(toml)
  match m.contracts {
    case Some(cs) -> assertTrue(cs.enabled, "[contracts] enabled = true when explicitly set")
    case None -> panic("[contracts] section should be present when fields are present")
  }
}

test "[contracts] section with no keys is treated as absent" {
  val toml = "[package]\nname = \"test-pkg\"\nversion = \"1.0.0\"\n[contracts]\n"
  val m = parseOk(toml)
  match m.contracts {
    case Some(_) -> panic("[contracts] section with no keys should be treated as absent per docs/01 §3.7")
    case None -> {
      // A [contracts] header with zero key-value pairs is correctly treated as absent
    }
  }
}

test "[contracts] section with internal whitespace: empty section is absent" {
  val toml = "[package]\nname = \"test-pkg\"\nversion = \"1.0.0\"\n[ contracts ]\n"
  val m = parseOk(toml)
  match m.contracts {
    case Some(_) -> panic("[contracts] section with no keys should be treated as absent per docs/01 §3.7")
    case None -> {
      // An empty [contracts] header with zero key-value pairs is correctly treated as absent
    }
  }
}

test "[contracts] section with internal whitespace in brackets" {
  val toml = "[package]\nname = \"test-pkg\"\nversion = \"1.0.0\"\n[ contracts ]\nenabled = false\n"
  val m = parseOk(toml)
  match m.contracts {
    case Some(cs) -> assertTrue(
      not cs.enabled,
      "[contracts] with whitespace: enabled = false is parsed correctly (#7739)"
    )
    case None -> panic("[contracts] section with internal whitespace should be recognized")
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// [layers] (docs/65 §5, D149)
// ─────────────────────────────────────────────────────────────────────────────
val layersHead = "[package]\nname = \"app\"\nversion = \"1.0.0\"\n"

func layersOf(toml: in String): LayersSection {
  match parseOk(layersHead + toml).layers {
    case Some(l) -> l
    case None -> panic("[layers] should be present")
  }
}

func invalidFieldOf(e: in ManifestError): String {
  match e {
    case InvalidField(section, field, _) -> section + "/" + field
    case _ -> "not InvalidField: " + manifestErrorText(e)
  }
}

test "[layers] is absent when the manifest has no layers table" {
  assertTrue(parseOk(layersHead).layers.isNone, "no [layers]")
}

test "[layers] preset and package assignments keep their order" {
  val l = layersOf(
    "[layers]\npreset = \"ui\"\n[layers.packages]\n\"Shop.Domain\" = \"domain\"\n\"Shop.Screens.*.Logic\" = \"logic\"\n"
  )
  assertEqual(l.preset, "ui", "preset")
  assertEqualInt(l.packages.count, 2, "two assignments")
  assertEqual(l.packages[0].pattern, "Shop.Domain", "first pattern")
  assertEqual(l.packages[1].pattern, "Shop.Screens.*.Logic", "glob pattern")
  assertEqual(l.packages[1].layer, "logic", "glob layer")
  assertEqualInt(l.rules.count, 0, "no rules")
}

test "[layers.packages] alone makes the section present with no preset" {
  val l = layersOf("[layers.packages]\n\"Shop.Domain\" = \"core\"\n")
  assertEqual(l.preset, "", "no preset")
  assertEqualInt(l.packages.count, 1, "one assignment")
}

test "[layers.rules] inline tables carry arrays and async" {
  val l = layersOf(
    "[layers.rules]\ncore = { may_import = [\"core\", \"pure\"], may_not_import = [\"Ui.*\"], async = false }\nshell = { may_import = [\"core\", \"io\"] }\n"
  )
  assertEqualInt(l.rules.count, 2, "two rules")
  assertEqual(l.rules[0].name, "core", "first rule")
  assertEqualInt(l.rules[0].mayImport.count, 2, "core may_import")
  assertEqual(l.rules[0].mayImport[1], "pure", "core may_import[1]")
  assertEqual(l.rules[0].mayNotImport[0], "Ui.*", "core may_not_import")
  assertFalse(l.rules[0].allowAsync, "core forbids async")
  assertTrue(l.rules[1].allowAsync, "async defaults to true")
  assertEqualInt(l.rules[1].mayNotImport.count, 0, "no denials")
}

test "[layers.rules.<name>] sub-tables are rules too" {
  val l = layersOf("[layers.rules.core]\nmay_import = [\n  \"core\", # own layer\n  \"pure\",\n]\nasync = false\n")
  assertEqualInt(l.rules.count, 1, "one rule")
  assertEqual(l.rules[0].name, "core", "rule name")
  assertEqualInt(l.rules[0].mayImport.count, 2, "multi-line array")
  assertFalse(l.rules[0].allowAsync, "async = false")
}

test "a rule named both inline and as a sub-table is an error" {
  val e = parseErr(
    layersHead + "[layers.rules]\ncore = { may_import = [\"pure\"] }\n[layers.rules.core]\nasync = false\n"
  )
  assertEqual(invalidFieldOf(e), "layers.rules.core/core", "duplicate rule")
}

test "unknown [layers] keys and tables are errors" {
  assertEqual(
    invalidFieldOf(parseErr(layersHead + "[layers]\npresets = \"ui\"\n")),
    "layers/presets",
    "misspelt preset"
  )
  assertEqual(
    invalidFieldOf(parseErr(layersHead + "[layers.rules]\ncore = { may_imports = [\"pure\"] }\n")),
    "layers.rules/core.may_imports",
    "misspelt inline key"
  )
  assertEqual(
    invalidFieldOf(parseErr(layersHead + "[layers.rules.core]\nmayimport = [\"pure\"]\n")),
    "layers.rules.core/mayimport",
    "misspelt sub-table key"
  )
  assertEqual(
    invalidFieldOf(parseErr(layersHead + "[layers.package]\n\"A\" = \"b\"\n")),
    "layers.package/A",
    "misspelt table"
  )
}

test "[layers] values of the wrong type are errors" {
  assertEqual(
    invalidFieldOf(parseErr(layersHead + "[layers]\npreset = true\n")),
    "layers/preset",
    "preset not a string"
  )
  assertEqual(
    invalidFieldOf(parseErr(layersHead + "[layers.packages]\n\"A\" = [\"b\"]\n")),
    "layers.packages/A",
    "assignment not a string"
  )
  assertEqual(
    invalidFieldOf(parseErr(layersHead + "[layers.rules]\ncore = { async = \"no\" }\n")),
    "layers.rules/core.async",
    "async not a bool"
  )
}

test "undeclaredCliFeatures lists the --features names [features] does not declare (#8362)" {
  val withTable = "[package]\nname = \"P\"\nversion = \"0.1.0\"\n\n[features]\ndefault = [\"wide\"]\nwide = []\n"
  val both: List[String] = newList()
  both.add("wide")
  both.add("wdie")
  both.add("wdie")
  val missing = undeclaredCliFeatures(withTable, "lyric.toml", both)
  assertEqualInt(missing.count, 1, "a misspelt name is reported once")
  assertEqual(missing[0], "wdie", "the misspelt name")
  val noTable = "[package]\nname = \"P\"\nversion = \"0.1.0\"\n"
  val one: List[String] = newList()
  one.add("wide")
  assertEqualInt(
    undeclaredCliFeatures(noTable, "lyric.toml", one).count,
    1,
    "a manifest with no [features] table declares nothing"
  )
  assertEqualInt(undeclaredCliFeatures(withTable, "lyric.toml", newList()).count, 0, "no --features names")
}

test "[package] stability parses each level and is absent by default (D552)" {
  val head = "[package]\nname = \"P\"\nversion = \"0.1.0\"\n"
  match parseOk(head).packageSection.stability {
    case None -> ()
    case Some(_) -> assertTrue(false, "stability absent by default")
  }
  assertEqual(stabilityLabel(parseOk(head + "stability = \"stable\"\n")), "stable", "stable")
  assertEqual(stabilityLabel(parseOk(head + "stability = \"experimental\"\n")), "experimental", "experimental")
  assertEqual(stabilityLabel(parseOk(head + "stability = \"incomplete\"\n")), "incomplete", "incomplete")
}

test "[package] stability rejects any other value with F0051 (D552)" {
  val head = "[package]\nname = \"P\"\nversion = \"0.1.0\"\n"
  val e = parseErr(head + "stability = \"beta\"\n")
  assertTrue(isInvalidField(e, "package", "stability"), "invalid stability is an InvalidField")
  assertTrue(Str.contains(manifestErrorText(e), "F0051"), "the message carries F0051")
  assertTrue(Str.contains(manifestErrorText(e), "\"beta\""), "the message names the bad value")
  assertTrue(isInvalidField(parseErr(head + "stability = 3\n"), "package", "stability"), "non-string stability")
}

test "[package] backend_of parses a list of interface packages and is empty by default (D1514)" {
  val head = "[package]\nname = \"P\"\nversion = \"0.1.0\"\n"
  assertEqualInt(parseOk(head).packageSection.backendOf.count, 0, "absent by default")
  val m = parseOk(head + "backend_of = [\"Lyric.Cache\", \"Lyric.Session\"]\n")
  assertEqualInt(m.packageSection.backendOf.count, 2, "two interfaces")
  assertEqual(m.packageSection.backendOf[1], "Lyric.Session", "order is kept")
}

test "[package] backend_of rejects a non-array, an empty name and a duplicate with F0058 (D1514)" {
  val head = "[package]\nname = \"P\"\nversion = \"0.1.0\"\n"
  assertTrue(isInvalidField(parseErr(head + "backend_of = \"Lyric.Cache\"\n"), "package", "backend_of"), "a string")
  assertTrue(isInvalidField(parseErr(head + "backend_of = [\"\"]\n"), "package", "backend_of"), "an empty name")
  val e = parseErr(head + "backend_of = [\"A\", \"A\"]\n")
  assertTrue(isInvalidField(e, "package", "backend_of"), "a duplicate")
  assertTrue(Str.contains(manifestErrorText(e), "F0058"), "the message carries F0058")
}

test "isBoundedVersionRange accepts only an interval with both bounds (D1514)" {
  assertTrue(isBoundedVersionRange("[1.2.0,2.0.0)"), "inclusive lower, exclusive upper")
  assertTrue(isBoundedVersionRange("(1.0.0, 2.0.0)"), "exclusive lower, spaces")
  assertTrue(isBoundedVersionRange(" [0.3.0,0.4.0) "), "0.x minor range")
  assertFalse(isBoundedVersionRange("1.2.0"), "a bare version means 1.2.0 or later")
  assertFalse(isBoundedVersionRange("*"), "floating")
  assertFalse(isBoundedVersionRange("[1.2.0]"), "an exact pin")
  assertFalse(isBoundedVersionRange("[1.2.0,)"), "no upper bound")
  assertFalse(isBoundedVersionRange("(,2.0.0)"), "no lower bound")
  assertFalse(isBoundedVersionRange("[1.0.0,2.0.0]"), "inclusive upper bound")
  assertFalse(isBoundedVersionRange("[1.0.0,2.0.0,3.0.0)"), "three bounds")
  assertFalse(isBoundedVersionRange(""), "empty")
}

test "nugetRangeLowerBound gives the version NuGet restores (#9031)" {
  assertEqual(nugetRangeLowerBound("1.2.3"), "1.2.3", "bare version")
  assertEqual(nugetRangeLowerBound("[1.2.3]"), "1.2.3", "exact")
  assertEqual(nugetRangeLowerBound("[1.2.3, )"), "1.2.3", "open upper bound")
  assertEqual(nugetRangeLowerBound("(1.0, 2.0)"), "1.0", "exclusive range")
  assertEqual(nugetRangeLowerBound("(, 2.0]"), "", "no lower bound")
}

test "nuspecDependencies lists the dependency elements (#9031)" {
  val nuspec = "<package><metadata><dependencies><group targetFramework=\"net10.0\">" +
    "<dependency id=\"Lyric.Jobs\" version=\"[1.2.0, 2.0.0)\" exclude=\"Build\" />" +
    "<dependency id=\"Newtonsoft.Json\" version=\"13.0.3\"/></group></dependencies></metadata></package>"
  val deps = nuspecDependencies(nuspec)
  assertEqual(deps.count.toString(), "2", "two dependencies")
  assertEqual(deps[0].id, "Lyric.Jobs", "first id")
  assertEqual(deps[0].version, "1.2.0", "first version is the range's lower bound")
  assertEqual(deps[1].id, "Newtonsoft.Json", "second id")
  assertEqual(nuspecDependencies("<package></package>").count.toString(), "0", "no dependencies")
}

test "[native.variants] tables are read and checked (docs/76 §8.3)" {
  val head = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[native.variants."
  val m = parseOk(
    head + "eu]\nfeatures = [\"tls\"]\ndefault_features = false\ndefine = { region = \"eu\" }\n" +
      "profile = \"release\"\nrelease_contracts = \"full\"\ncontracts = false\n"
  )
  match m.native {
    case None -> assertTrue(false, "expected a [native] configuration")
    case Some(nc) -> {
      assertEqualInt(nc.variants.count, 1, "one variant")
      val v = nc.variants[0]
      assertEqual(v.name, "eu", "name")
      assertEqual(v.features[0], "tls", "features")
      assertEqual(v.defines[0], "region=eu", "define")
      assertEqual(v.profile, "release", "profile")
      assertTrue(not v.defaultFeatures, "default_features")
    }
  }
  assertTrue(isErr(parseManifest(head + "release]\nprofile = \"release\"\n", "lyric.toml")), "a reserved name")
  assertTrue(isErr(parseManifest(head + "eu]\nprofile = \"fast\"\n", "lyric.toml")), "an unknown profile")
  assertTrue(isErr(parseManifest(head + "eu]\nsurprise = true\n", "lyric.toml")), "an unknown key")
  assertTrue(
    isErr(parseManifest(head + "eu]\nrelease_contracts = \"full\"\n", "lyric.toml")),
    "release_contracts in debug"
  )
  assertTrue(isErr(parseManifest(head + "Eu_1]\nprofile = \"debug\"\n", "lyric.toml")), "an upper-case name")
  var many = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n"
  for name in ["a", "b", "c", "d", "e", "f", "g"] {
    many = many + "\n[native.variants." + name + "]\nprofile = \"debug\"\n"
  }
  assertTrue(isErr(parseManifest(many, "lyric.toml")), "more than 6 declared")
}

test "a dependency entry carries the features and defines it requires (D1655)" {
  val head = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[dependencies]\n"
  val m = parseOk(
    head +
      "\"Acme.Lib\" = { version = \"1.0.0\", features = [\"tls\", \"zip\"], define = { region = \"eu\" } }\n" +
      "Plain = \"2.0.0\"\n"
  )
  assertEqualInt(m.deps.count, 2, "two dependencies")
  assertEqualInt(m.deps[0].features.count, 2, "both features")
  assertEqual(m.deps[0].features[1], "zip", "feature name")
  assertEqual(m.deps[0].defines[0], "region=eu", "define")
  assertEqualInt(m.deps[1].features.count, 0, "none by default")
  assertEqualInt(m.deps[1].defines.count, 0, "none by default")
}

test "a malformed features or define key on a dependency is an error, never ignored (D1655)" {
  val head = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[dependencies]\n\"A\" = { version = \"1.0.0\", "
  assertTrue(isErr(parseManifest(head + "features = \"tls\" }\n", "lyric.toml")), "a string for features")
  assertTrue(isErr(parseManifest(head + "features = [\"\"] }\n", "lyric.toml")), "an empty feature name")
  assertTrue(isErr(parseManifest(head + "define = \"a\" }\n", "lyric.toml")), "a string for define")
  assertTrue(isErr(parseManifest(head + "define = { region = true } }\n", "lyric.toml")), "a non-string value")
  assertTrue(isErr(parseManifest(head + "define = { a = { b = \"c\" } } }\n", "lyric.toml")), "nesting two deep")
}

func depName(d: in DependencyEntry): Option[String] {
  Some(value = d.name)
}

test "requests for one dependency are unioned and a conflicting define is B0079 (D1655)" {
  val head = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[dependencies]\n"
  val a = parseOk(head + "\"A\" = { version = \"1\", features = [\"x\"], define = { region = \"eu\" } }\n")
  val b = parseOk(
    head +
      "\"A\" = { version = \"1\", features = [\"x\", \"y\"], define = { region = \"eu\", tier = \"1\" } }\n"
  )
  val c = parseOk(head + "\"A\" = { version = \"1\", define = { region = \"us\" } }\n")
  val into: Map[String, DepRequirement] = newMap()
  assertTrue(isOk(addDepRequirements(into, a.deps, "app", depName)), "first")
  assertTrue(isOk(addDepRequirements(into, b.deps, "lib", depName)), "second")
  assertEqualInt(into["A"].features.count, 2, "union of features")
  assertEqualInt(into["A"].defines.count, 2, "union of defines")
  match addDepRequirements(into, c.deps, "other", depName) {
    case Err(why) -> {
      assertTrue(Str.contains(why, "B0079"), why)
      assertTrue(Str.contains(why, "'app'"), why)
      assertTrue(Str.contains(why, "'other'"), why)
    }
    case Ok(_) -> assertTrue(false, "a conflicting define is an error")
  }
}

test "[native] publish_triples narrows the published triples and is checked (docs/76 §8.1)" {
  val head = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n\n[native]\n"
  match parseOk(head + "publish_triples = [\"aarch64-unknown-linux-gnu\", \"x86_64-pc-windows-msvc\"]\n").native {
    case Some(nc) -> {
      assertEqualInt(nc.publishTriples.count, 2, "both")
      assertEqual(nc.publishTriples[0], "aarch64-unknown-linux-gnu", "in file order")
    }
    case None -> assertTrue(false, "expected a [native] configuration")
  }
  match parseOk(head + "opt_level = \"2\"\n").native {
    case Some(nc) -> assertEqualInt(nc.publishTriples.count, 0, "absent means every triple")
    case None -> assertTrue(false, "expected a [native] configuration")
  }
  assertEqualInt(satelliteTriples().count, 6, "the triples a satellite can be built for")
  for bad in ["publish_triples = []", "publish_triples = \"x86_64-unknown-linux-gnu\"", "publish_triples = [\"x86_64-unknown-linux-gnu\", \"x86_64-unknown-linux-gnu\"]"] {
    assertTrue(isErr(parseManifest(head + bad + "\n", "lyric.toml")), bad)
  }
  assertTrue(isOk(parseManifest(head + "publish_triples = [\"wasm32-wasip1\"]\n", "lyric.toml")), "wasm32 is published")
  match parseManifest(head + "publish_triples = [\"first-bad\", \"second-bad\"]\n", "lyric.toml") {
    case Err(e) -> assertTrue(Str.contains(manifestErrorText(e), "first-bad"), manifestErrorText(e))
    case Ok(_) -> assertTrue(false, "unknown triples are an error")
  }
}
