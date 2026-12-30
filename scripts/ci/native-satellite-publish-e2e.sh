#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# native-satellite-publish-e2e.sh: `lyric publish` of a native library (docs/76 §8.1, D1581), to a local folder feed.
#
#   LYRIC_BIN=<lyric> bash scripts/ci/native-satellite-publish-e2e.sh
#
# With the internal switch `LYRIC_NATIVE_SATELLITES=1` the publish pushes a satellite of the host triple holding the
# debug and release archive sets and no `lib/`, then the main package with `lyric-native/satellites.toml`.  The
# index's content hash is recomputed here from the satellite's own files.  An id that names a satellite is refused
# (B0071).  A consumer's `lyric restore` records every satellite in lyric.lock, and a native one downloads and
# checks it (B0075 for a tampered one), and its `lyric build --target native` links it.  Nothing leaves the machine.
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
: "${LYRIC_BIN:?LYRIC_BIN must name the lyric binary}"
lyric_bin="$(cd "$(dirname "$LYRIC_BIN")" && pwd)/$(basename "$LYRIC_BIN")"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/lib/src" "$work/feed"

# This machine's triple: the libraries below publish it alone, since the consumer is this machine (the default,
# every triple, has its own leg).
case "$(uname -s)-$(uname -m)" in
  Linux-x86_64) host=x86_64-unknown-linux-gnu ;;
  Linux-aarch64) host=aarch64-unknown-linux-gnu ;;
  Darwin-x86_64) host=x86_64-apple-darwin ;;
  Darwin-arm64) host=aarch64-apple-darwin ;;
  MINGW*-x86_64 | MSYS*-x86_64) host=x86_64-pc-windows-msvc ;;
  *) echo "::error::unknown host $(uname -s)-$(uname -m)"; exit 1 ;;
esac

manifest() { # id
  cat <<TOML
[package]
name = "$1"
version = "0.1.0"
targets = ["dotnet", "native"]

[project]
name = "$1"
output_assembly = "$1.dll"

[project.packages]
"Np.Pub" = "src/lib.l"

[native]
publish_triples = ["$host"]
TOML
}

manifest Np.Pub > "$work/lib/lyric.toml"
# A declared variant beside the implicit two (docs/76 §8.3).
cat >> "$work/lib/lyric.toml" <<'TOML'

[features]
default = []
tls = []

[native.variants.tls]
features = ["tls"]
define = { region = "eu" }
profile = "release"

[native.variants.secure]
features = ["tls"]
profile = "release"
TOML
cat > "$work/lib/src/lib.l" <<'LYRIC'
package Np.Pub

pub func double(n: in Int): Int {
  n * 2
}

@cfg(feature = "tls")
pub func secured(): Int {
  7
}

@build_const("region")
val builtRegion: String = "none"

pub func region(): String {
  builtRegion
}
LYRIC

fail() { # message, log
  [ -n "${2:-}" ] && cat "$2"
  echo "::error::$1"
  exit 1
}

"$lyric_bin" build --manifest "$work/lib/lyric.toml" --define region=eu >"$work/build.log" 2>&1 \
  || fail "the dotnet build failed" "$work/build.log"
# A file an earlier publish of the same version left behind must not be packed.
mkdir -p "$work/lib/obj/lyric-native/0.1.0/lyric-native/debug"
echo stale > "$work/lib/obj/lyric-native/0.1.0/lyric-native/debug/libGone.a"
LYRIC_NATIVE_SATELLITES=1 "$lyric_bin" publish --manifest "$work/lib/lyric.toml" --registry "$work/feed" \
  --api-key local -o "$work/out" >"$work/publish.log" 2>&1 || fail "publish failed" "$work/publish.log"

main="$(find "$work/out" -name 'Np.Pub.0.1.0.nupkg')"
satellite="$(find "$work/out" -name 'Np.Pub.lyric-native.*.0.1.0.nupkg')"
[ -n "$main" ] && [ -n "$satellite" ] || fail "the publish did not pack both packages" "$work/publish.log"
[ -n "$(find "$work/feed" -iname 'np.pub.lyric-native.*.nupkg')" ] || fail "the satellite was not pushed" "$work/publish.log"
[ -n "$(find "$work/feed" -iname 'np.pub.0.1.0.nupkg')" ] || fail "the main package was not pushed" "$work/publish.log"
grep -q "lyric-native.* verified on " "$work/publish.log" \
  || fail "the satellite was not downloaded back before the main package was pushed" "$work/publish.log"

# `publish --verify` downloads the published set and checks it (docs/76 §8.2).
"$lyric_bin" publish --verify --manifest "$work/lib/lyric.toml" --registry "$work/feed" >"$work/verify.log" 2>&1 \
  || fail "publish --verify failed on a good feed" "$work/verify.log"
grep -q "Np.Pub 0.1.0 and its satellites verified" "$work/verify.log" || fail "--verify did not report" "$work/verify.log"
cp -r "$work/feed" "$work/partial-feed"
find "$work/partial-feed" -iname 'np.pub.lyric-native.*' -type d -prune -exec rm -rf {} +
find "$work/partial-feed" -iname 'np.pub.lyric-native.*.nupkg' -delete
if LYRIC_PUBLISH_VERIFY_TIMEOUT=0 "$lyric_bin" publish --verify --manifest "$work/lib/lyric.toml" \
    --registry "$work/partial-feed" >"$work/partial.log" 2>&1; then
  fail "--verify accepted a feed without the satellite" "$work/partial.log"
fi
grep -q 'B0083' "$work/partial.log" || fail "B0083 not reported" "$work/partial.log"
# A feed serving a satellite other than the one the index lists (an earlier publish of the version, say) is refused
# (B0075), which is what stops the main package being pushed over it.
cp "$work/lib/src/lib.l" "$work/lib.l.keep"
printf '\npub func triple(n: in Int): Int {\n  n * 3\n}\n' >> "$work/lib/src/lib.l"
mkdir "$work/other-feed"
LYRIC_NATIVE_SATELLITES=1 "$lyric_bin" publish --manifest "$work/lib/lyric.toml" --registry "$work/other-feed" \
  --api-key local -o "$work/other-out" >"$work/other.log" 2>&1 || fail "publishing to the second feed failed" "$work/other.log"
cp -r "$work/feed" "$work/mixed-feed"
other="$(find "$work/other-feed" -iname 'np.pub.lyric-native.*.nupkg' | head -1)"
target="$(find "$work/mixed-feed" -iname 'np.pub.lyric-native.*.nupkg' | head -1)"
[ -n "$other" ] && [ -n "$target" ] || fail "no satellite package in a feed"
cp "$other" "$target"
if "$lyric_bin" publish --verify --manifest "$work/lib/lyric.toml" --registry "$work/mixed-feed" >"$work/mixed.log" 2>&1; then
  fail "--verify accepted a satellite the index does not list" "$work/mixed.log"
fi
grep -q 'B0075' "$work/mixed.log" || fail "B0075 not reported for a different satellite" "$work/mixed.log"
cp "$work/lib.l.keep" "$work/lib/src/lib.l"

mkdir "$work/sat" "$work/main"
unpack() { # package, directory
  # Git Bash on Windows has no unzip; the runner has 7z.
  if command -v unzip >/dev/null; then
    (cd "$2" && unzip -q "$1")
  else
    (cd "$2" && 7z x -y "$1" >/dev/null)
  fi
}
unpack "$satellite" "$work/sat"
unpack "$main" "$work/main"
[ ! -e "$work/sat/lib" ] || fail "the satellite has a lib/ folder"
for variant in debug release tls secure; do
  for f in libNp.Pub.a libNp.Pub.lto.a Np.Pub.lyri Np.Pub.native.toml; do
    [ -f "$work/sat/lyric-native/$variant/$f" ] || fail "the satellite lacks lyric-native/$variant/$f"
  done
done
[ ! -e "$work/sat/lyric-native/debug/libGone.a" ] || fail "a stale file was packed"
index="$work/main/lyric-native/satellites.toml"
[ -f "$index" ] || fail "the main package has no index"
[ -f "$work/main/lyric-native/lyric.toml" ] || fail "the main package has no manifest"
[ -f "$work/main/lib/$(ls "$work/main/lib")/Np.Pub.dll" ] || fail "the main package lost its assembly"

# D1581: recompute the content hash from the satellite's files, independently of the compiler.
expected="$(cd "$work/sat" && find lyric-native -type f | LC_ALL=C sort | while read -r f; do
  printf '%s  %s\n' "$(perl -MDigest::SHA -e 'print Digest::SHA->new(512)->addfile($ARGV[0], "b")->hexdigest' "$f")" "$f"
done | perl -MDigest::SHA=sha512_hex -0777 -e 'print sha512_hex(<STDIN>)')"
grep -qF "content_sha512 = \"$expected\"" "$index" || { cat "$index"; fail "the content hash is not $expected"; }
grep -q '^name = "release"$' "$index" || { cat "$index"; fail "the index names no release variant"; }
for line in 'name = "tls"' 'features = ["tls"]' 'define = ["region=eu"]'; do
  grep -qF "$line" "$index" || { cat "$index"; fail "the index lacks $line"; }
done

# Restore (docs/76 §8.2): a project that depends on the published library.  Every published satellite is recorded in
# lyric.lock whatever the target; a native restore also downloads and checks it.
export NUGET_PACKAGES="$work/packages"
mkdir "$work/app"
cat > "$work/app/nuget.config" <<XML
<?xml version="1.0" encoding="utf-8"?>
<configuration>
  <packageSources>
    <clear />
    <add key="local" value="$work/feed" />
  </packageSources>
</configuration>
XML
cat > "$work/app/lyric.toml" <<'TOML'
[package]
name = "Np.App"
version = "0.1.0"

[dependencies]
"Np.Pub" = "0.1.0"
TOML
# Windows: the source path NuGet reads must be a Windows path.
if command -v cygpath >/dev/null; then
  perl -pi -e "s|\Q$work/feed\E|$(cygpath -w "$work/feed" | sed 's/\\/\\\\/g')|" "$work/app/nuget.config"
  export NUGET_PACKAGES="$(cygpath -w "$work/packages")"
fi
satellite_dir() {
  find "$work/packages" -maxdepth 1 -iname 'np.pub.lyric-native.*' | head -1
}

"$lyric_bin" restore --manifest "$work/app/lyric.toml" --target dotnet >"$work/restore-dotnet.log" 2>&1 \
  || fail "restore --target dotnet failed" "$work/restore-dotnet.log"
grep -q '^satellite = "' "$work/app/lyric.lock" || { cat "$work/app/lyric.lock"; fail "the lock has no satellite record"; }
grep -q '^version = 2$' "$work/app/lyric.lock" || { cat "$work/app/lyric.lock"; fail "the lock format was not bumped"; }
[ -z "$(satellite_dir)" ] || fail "a dotnet restore downloaded a satellite"
cp "$work/app/lyric.lock" "$work/lock.dotnet"

"$lyric_bin" restore --manifest "$work/app/lyric.toml" --target native >"$work/restore-native.log" 2>&1 \
  || fail "restore --target native failed" "$work/restore-native.log"
diff "$work/lock.dotnet" "$work/app/lyric.lock" || fail "the lock depends on the target"
[ -n "$(satellite_dir)" ] || fail "a native restore did not download the satellite" "$work/restore-native.log"
grep -q "lyric-native.* verified" "$work/restore-native.log" || fail "the satellite was not verified" "$work/restore-native.log"
grep -qF "$expected" "$work/app/lyric.lock" || { cat "$work/app/lyric.lock"; fail "the lock does not record the content hash"; }

"$lyric_bin" restore --manifest "$work/app/lyric.toml" --target native --locked >"$work/locked.log" 2>&1 \
  || fail "restore --locked failed" "$work/locked.log"

# A native build links the restored satellite (docs/76 §8.2), the debug variant or the release one.
cat > "$work/app/lyric.toml" <<'TOML'
[package]
name = "Np.App"
version = "0.1.0"
targets = ["native"]

[dependencies]
"Np.Pub" = "0.1.0"

[project]
name = "Np.App"
output_assembly = "app"

[project.packages]
"Np.App" = "src/main.l"
TOML
mkdir -p "$work/app/src"
cat > "$work/app/src/main.l" <<'LYRIC'
package Np.App

import Std.Core
import Std.Console as Console
import Np.Pub as Pub

func main(): Int {
  Console.println(toString(Pub.double(21)))
  0
}
LYRIC
app="$work/app/bin/app"
command -v cygpath >/dev/null && app="$app.exe"
for flag in "" "--release" "--lto"; do
  rm -rf "$work/app/bin"
  "$lyric_bin" build --manifest "$work/app/lyric.toml" --target native --no-restore $flag >"$work/link.log" 2>&1 \
    || fail "the native build against the satellite failed ($flag)" "$work/link.log"
  [ "$("$app")" = "42" ] || fail "the program linked against the satellite is wrong ($flag)" "$work/link.log"
done

# A feature the root asks for selects the declared variant built with it.
cp "$work/app/lyric.toml" "$work/app.toml"
printf '\n[features]\ndefault = []\ntls = []\n' >> "$work/app/lyric.toml"
cp "$work/app/src/main.l" "$work/main.l"
cat > "$work/app/src/main.l" <<'LYRIC'
package Np.App

import Std.Core
import Std.Console as Console
import Np.Pub as Pub

func main(): Int {
  Console.println(toString(Pub.secured()))
  0
}
LYRIC
"$lyric_bin" build --manifest "$work/app/lyric.toml" --target native --no-restore --release --features tls \
  >"$work/variant-link.log" 2>&1 || fail "the build with a declared variant failed" "$work/variant-link.log"
[ "$("$app")" = "7" ] || fail "the declared variant was not linked" "$work/variant-link.log"
if "$lyric_bin" build --manifest "$work/app/lyric.toml" --target native --no-restore --features tls \
    >"$work/no-variant.log" 2>&1; then
  fail "a debug build with a feature no debug variant has was accepted" "$work/no-variant.log"
fi
grep -q 'B0077' "$work/no-variant.log" || fail "B0077 not reported" "$work/no-variant.log"
# `--all-features` is scoped to the root manifest (docs/24 §2.3): the library keeps its default features, as a
# dependency built from source would, so the `debug` variant is linked.
cp "$work/main.l" "$work/app/src/main.l"
"$lyric_bin" build --manifest "$work/app/lyric.toml" --target native --no-restore --all-features \
  >"$work/all-features.log" 2>&1 || fail "the build with --all-features failed" "$work/all-features.log"
[ "$("$app")" = "42" ] || fail "the program built with --all-features is wrong" "$work/all-features.log"
cp "$work/app.toml" "$work/app/lyric.toml"
cp "$work/main.l" "$work/app/src/main.l"

# A dependency entry may require features and defines (D1655): a native build links the variant built with exactly
# them, so `region()` tells which was linked.
cp "$work/app/lyric.toml" "$work/app.toml"
cat > "$work/app/src/main.l" <<'LYRIC'
package Np.App

import Std.Core
import Std.Console as Console
import Np.Pub as Pub

func main(): Int {
  Console.println(Pub.region())
  0
}
LYRIC
depend() { # dependency entry
  sed "s|^\"Np.Pub\" = \"0.1.0\"$|\"Np.Pub\" = $1|" "$work/app.toml" > "$work/app/lyric.toml"
}
for asked in '{ version = "0.1.0", features = ["tls"], define = { region = "eu" } }|eu' \
             '{ version = "0.1.0", features = ["tls"] }|none'; do
  depend "${asked%|*}"
  rm -rf "$work/app/bin"
  "$lyric_bin" build --manifest "$work/app/lyric.toml" --target native --no-restore --release >"$work/asked.log" 2>&1 \
    || fail "a build asking the dependency for settings failed (${asked%|*})" "$work/asked.log"
  [ "$("$app")" = "${asked#*|}" ] || fail "the wrong variant was linked for ${asked%|*}" "$work/asked.log"
done
depend '{ version = "0.1.0", features = ["tls"], define = { region = "us" } }'
if "$lyric_bin" build --manifest "$work/app/lyric.toml" --target native --no-restore --release >"$work/asked.log" 2>&1; then
  fail "a define no variant was built with was accepted" "$work/asked.log"
fi
grep -q 'B0077' "$work/asked.log" || fail "B0077 not reported for a requested define" "$work/asked.log"
cp "$work/app.toml" "$work/app/lyric.toml"
cp "$work/main.l" "$work/app/src/main.l"

# `lyric test` links the satellite too.
cp "$work/app/lyric.toml" "$work/app.toml"
printf '\n[project.tests]\n"Np.App.DoublesTests" = "tests/doubles_tests.l"\n' >> "$work/app/lyric.toml"
mkdir -p "$work/app/tests"
cat > "$work/app/tests/doubles_tests.l" <<'LYRIC'
@test_module
package Np.App.DoublesTests

import Std.Core
import Std.Testing
import Np.Pub as Pub

test "the published library doubles" {
  assertEqualInt(Pub.double(21), 42, "double")
}
LYRIC
"$lyric_bin" test --manifest "$work/app/lyric.toml" --target native >"$work/test.log" 2>&1 \
  || fail "lyric test against the satellite failed" "$work/test.log"
grep -q '^ok 1 - the published library doubles' "$work/test.log" || fail "the test did not run" "$work/test.log"
printf '\n[contracts]\nenabled = false\n' >> "$work/app/lyric.toml"
if "$lyric_bin" test --manifest "$work/app/lyric.toml" --target native >"$work/test-settings.log" 2>&1; then
  fail "a test with disabled contracts linked a published library" "$work/test-settings.log"
fi
grep -q 'B0077' "$work/test-settings.log" || fail "B0077 not reported by lyric test" "$work/test-settings.log"
cp "$work/app.toml" "$work/app/lyric.toml"

# Disabled contracts would change the published code, which no variant has.
cp "$work/app/lyric.toml" "$work/app.toml"
printf '\n[contracts]\nenabled = false\n' >> "$work/app/lyric.toml"
if "$lyric_bin" build --manifest "$work/app/lyric.toml" --target native --no-restore >"$work/settings.log" 2>&1; then
  fail "a build with disabled contracts linked a published library" "$work/settings.log"
fi
grep -q 'B0077' "$work/settings.log" || fail "B0077 not reported" "$work/settings.log"
cp "$work/app.toml" "$work/app/lyric.toml"

# A library another library depends on is locked too, and two versions of one reached only that way are refused.
publish_dependent() { # id, version of Np.Pub
  local dir="$work/$1"
  mkdir -p "$dir/src"
  cp "$work/app/nuget.config" "$dir/nuget.config"
  cat > "$dir/lyric.toml" <<TOML
[package]
name = "$1"
version = "0.1.0"

[dependencies]
"Np.Pub" = "$2"

[project]
name = "$1"
output_assembly = "$1.dll"

[project.packages]
"$1" = "src/lib.l"
TOML
  printf 'package %s\n\npub func zero(): Int {\n  0\n}\n' "$1" > "$dir/src/lib.l"
  "$lyric_bin" restore --manifest "$dir/lyric.toml" --target dotnet >"$work/$1.log" 2>&1 \
    && "$lyric_bin" build --manifest "$dir/lyric.toml" >>"$work/$1.log" 2>&1 \
    && "$lyric_bin" publish --manifest "$dir/lyric.toml" --registry "$work/feed" --api-key local >>"$work/$1.log" 2>&1 \
    || fail "publishing $1 failed" "$work/$1.log"
}
publish_dependent Np.Mid 0.1.0

# On .NET the published build is what is checked: it was built with region=eu and without `tls`.
ask_dependent() { # id, what Np.Pub is asked for
  local dir="$work/$1"
  mkdir -p "$dir/src"
  cp "$work/app/nuget.config" "$dir/nuget.config"
  cat > "$dir/lyric.toml" <<TOML
[package]
name = "$1"
version = "0.1.0"

[dependencies]
"Np.Pub" = { version = "0.1.0", $2 }

[project]
name = "$1"
output_assembly = "$1.dll"

[project.packages]
"$1" = "src/lib.l"
TOML
  printf 'package %s\n\npub func zero(): Int {\n  0\n}\n' "$1" > "$dir/src/lib.l"
}
ask_dependent Np.NoTls 'features = ["tls"]'
"$lyric_bin" restore --manifest "$work/Np.NoTls/lyric.toml" --target dotnet >"$work/notls.log" 2>&1 \
  || fail "restoring Np.NoTls failed" "$work/notls.log"
if "$lyric_bin" build --manifest "$work/Np.NoTls/lyric.toml" >>"$work/notls.log" 2>&1; then
  fail "a .NET build asking for a feature the published build lacks was accepted" "$work/notls.log"
fi
grep -q 'B0081' "$work/notls.log" || fail "B0081 not reported" "$work/notls.log"

# A library that asks of its dependency ships its manifest, and a consumer's requests are unioned with it (B0079).
ask_dependent Np.Asks 'define = { region = "eu" }'
"$lyric_bin" restore --manifest "$work/Np.Asks/lyric.toml" --target dotnet >"$work/asks.log" 2>&1 \
  && "$lyric_bin" build --manifest "$work/Np.Asks/lyric.toml" >>"$work/asks.log" 2>&1 \
  && "$lyric_bin" publish --manifest "$work/Np.Asks/lyric.toml" --registry "$work/feed" --api-key local >>"$work/asks.log" 2>&1 \
  || fail "publishing Np.Asks failed" "$work/asks.log"
mkdir "$work/asks-main" "$work/conflicting"
unpack "$(find "$work/Np.Asks" -name 'Np.Asks.0.1.0.nupkg' | head -1)" "$work/asks-main"
[ -f "$work/asks-main/lyric-manifest/lyric.toml" ] || fail "Np.Asks does not ship its manifest"
cp "$work/app/nuget.config" "$work/conflicting/nuget.config"
printf '[package]\nname = "Np.Conflicting"\nversion = "0.1.0"\n\n[dependencies]\n"Np.Asks" = "0.1.0"\n"Np.Pub" = { version = "0.1.0", define = { region = "us" } }\n\n[project]\nname = "Np.Conflicting"\noutput_assembly = "c.dll"\n\n[project.packages]\n"Np.Conflicting" = "src/lib.l"\n' \
  > "$work/conflicting/lyric.toml"
mkdir -p "$work/conflicting/src"
printf 'package Np.Conflicting\n\npub func zero(): Int {\n  0\n}\n' > "$work/conflicting/src/lib.l"
"$lyric_bin" restore --manifest "$work/conflicting/lyric.toml" --target dotnet >"$work/conflicting.log" 2>&1 \
  || fail "restoring Np.Conflicting failed" "$work/conflicting.log"
if "$lyric_bin" build --manifest "$work/conflicting/lyric.toml" >>"$work/conflicting.log" 2>&1; then
  fail "two values for one define were accepted" "$work/conflicting.log"
fi
grep -q 'B0079' "$work/conflicting.log" || fail "B0079 not reported" "$work/conflicting.log"

mkdir "$work/transitive"
cp "$work/app/nuget.config" "$work/transitive/nuget.config"
consumer() { # dependency lines
  printf '[package]\nname = "Np.Transitive"\nversion = "0.1.0"\n\n[dependencies]\n%b' "$1" > "$work/transitive/lyric.toml"
}
consumer '"Np.Mid" = "0.1.0"\n'
"$lyric_bin" restore --manifest "$work/transitive/lyric.toml" --target dotnet >"$work/transitive.log" 2>&1 \
  || fail "the restore of a transitive library failed" "$work/transitive.log"
grep -qF "$expected" "$work/transitive/lyric.lock" \
  || { cat "$work/transitive/lyric.lock"; fail "the transitive library's satellite is not locked"; }

# A second version of Np.Pub, published with satellites of its own, and a library depending on it.
manifest Np.Pub | sed 's/^version = "0.1.0"$/version = "0.2.0"/' > "$work/lib/lyric.toml"
"$lyric_bin" build --manifest "$work/lib/lyric.toml" >"$work/build2.log" 2>&1 || fail "the 0.2.0 build failed" "$work/build2.log"
LYRIC_NATIVE_SATELLITES=1 "$lyric_bin" publish --manifest "$work/lib/lyric.toml" --registry "$work/feed" \
  --api-key local >"$work/publish2.log" 2>&1 || fail "publishing 0.2.0 failed" "$work/publish2.log"
publish_dependent Np.Other 0.2.0
consumer '"Np.Mid" = "0.1.0"\n"Np.Other" = "0.1.0"\n'
if "$lyric_bin" restore --manifest "$work/transitive/lyric.toml" --target dotnet >"$work/conflict.log" 2>&1; then
  fail "two versions of a transitive library were accepted" "$work/conflict.log"
fi
grep -q 'B0076' "$work/conflict.log" || fail "B0076 not reported" "$work/conflict.log"

# A library that depends on a published one is published too: its archives are built against the dependency's
# satellite, and a consumer of it links both.
mkdir -p "$work/top/src" "$work/top-app/src"
cp "$work/app/nuget.config" "$work/top/nuget.config"
cp "$work/app/nuget.config" "$work/top-app/nuget.config"
manifest Np.Top | sed 's/"Np.Pub" = "src\/lib.l"/"Np.Top" = "src\/lib.l"/' > "$work/top/lyric.toml"
printf '\n[dependencies]\n"Np.Pub" = "0.1.0"\n' >> "$work/top/lyric.toml"
cat > "$work/top/src/lib.l" <<'LYRIC'
package Np.Top

import Np.Pub as Pub

pub func quadruple(n: in Int): Int {
  Pub.double(Pub.double(n))
}
LYRIC
"$lyric_bin" restore --manifest "$work/top/lyric.toml" >"$work/top.log" 2>&1 \
  && "$lyric_bin" build --manifest "$work/top/lyric.toml" >>"$work/top.log" 2>&1 \
  && LYRIC_NATIVE_SATELLITES=1 "$lyric_bin" publish --manifest "$work/top/lyric.toml" --registry "$work/feed" \
    --api-key local >>"$work/top.log" 2>&1 || fail "publishing a library with a published dependency failed" "$work/top.log"
cat > "$work/top-app/lyric.toml" <<'TOML'
[package]
name = "Np.TopApp"
version = "0.1.0"
targets = ["native"]

[dependencies]
"Np.Top" = "0.1.0"

[project]
name = "Np.TopApp"
output_assembly = "topapp"

[project.packages]
"Np.TopApp" = "src/main.l"
TOML
cat > "$work/top-app/src/main.l" <<'LYRIC'
package Np.TopApp

import Std.Core
import Std.Console as Console
import Np.Top as Top

func main(): Int {
  Console.println(toString(Top.quadruple(10)))
  0
}
LYRIC
topapp="$work/top-app/bin/topapp"
command -v cygpath >/dev/null && topapp="$topapp.exe"
"$lyric_bin" restore --manifest "$work/top-app/lyric.toml" --target native >"$work/top-app.log" 2>&1 \
  && "$lyric_bin" build --manifest "$work/top-app/lyric.toml" --target native --no-restore >>"$work/top-app.log" 2>&1 \
  || fail "a consumer of a library with a published dependency failed" "$work/top-app.log"
[ "$("$topapp")" = "40" ] || fail "the program linked against both libraries is wrong" "$work/top-app.log"
# The build record of a library names its own version and that of each dependency it was compiled against
# (docs/76 §2).
mkdir "$work/top-sat"
unpack "$(find "$work/feed" -iname 'np.top.lyric-native.*.nupkg' | head -1)" "$work/top-sat"
record="$work/top-sat/lyric-native/debug/Np.Top.native.toml"
[ "$(grep -c '^version = "0.1.0"$' "$record")" = "2" ] || { cat "$record"; fail "the record lacks the versions"; }

# A partial set (docs/76 §8.2 step 2): the index lists two satellites and the feed serves one, not the one this machine
# links.  A native restore refuses it (B0085) and writes no lock; a dotnet restore, which builds nothing native,
# downloads no satellite and succeeds.
second=aarch64-unknown-linux-gnu
[ "$host" = "$second" ] && second=x86_64-unknown-linux-gnu
mkdir -p "$work/part/src" "$work/part-app"
manifest Np.Part | sed 's/"Np.Pub"/"Np.Part"/' \
  | sed "s/^publish_triples = .*/publish_triples = [\"$host\", \"$second\"]/" > "$work/part/lyric.toml"
printf 'package Np.Part\n\npub func one(): Int {\n  1\n}\n' > "$work/part/src/lib.l"
"$lyric_bin" build --manifest "$work/part/lyric.toml" >"$work/part.log" 2>&1 \
  && LYRIC_NATIVE_SATELLITES=1 "$lyric_bin" publish --manifest "$work/part/lyric.toml" --registry "$work/feed" \
    --api-key local >>"$work/part.log" 2>&1 || fail "publishing Np.Part failed" "$work/part.log"
cp -r "$work/feed" "$work/part-feed"
find "$work/part-feed" -iname "np.part.lyric-native.$second*" -type d -prune -exec rm -rf {} +
find "$work/part-feed" -iname "np.part.lyric-native.$second*.nupkg" -delete
part_feed="$work/part-feed"
command -v cygpath >/dev/null && part_feed="$(cygpath -w "$part_feed")"
printf '<?xml version="1.0" encoding="utf-8"?>\n<configuration><packageSources><clear /><add key="local" value="%s" /></packageSources></configuration>\n' \
  "$part_feed" > "$work/part-app/nuget.config"
printf '[package]\nname = "Np.PartApp"\nversion = "0.1.0"\n\n[dependencies]\n"Np.Part" = "0.1.0"\n' \
  > "$work/part-app/lyric.toml"
kept_packages="$NUGET_PACKAGES"
export NUGET_PACKAGES="$work/part-packages"
command -v cygpath >/dev/null && NUGET_PACKAGES="$(cygpath -w "$NUGET_PACKAGES")"
"$lyric_bin" restore --manifest "$work/part-app/lyric.toml" --target dotnet >"$work/part-dotnet.log" 2>&1 \
  || fail "a dotnet restore of a partial set failed" "$work/part-dotnet.log"
rm -f "$work/part-app/lyric.lock"
for target in "--target native" ""; do
  if "$lyric_bin" restore --manifest "$work/part-app/lyric.toml" $target >"$work/part-restore.log" 2>&1; then
    fail "a partial satellite set was accepted (${target:-no --target})" "$work/part-restore.log"
  fi
  grep -i "B0085.*np\.part\.lyric-native\.$second" "$work/part-restore.log" >/dev/null \
    || fail "B0085 does not name the missing satellite (${target:-no --target})" "$work/part-restore.log"
  [ ! -e "$work/part-app/lyric.lock" ] || fail "a partial set was locked (${target:-no --target})" "$work/part-restore.log"
done
# A project that cannot build native downloads no satellite.
printf '[package]\nname = "Np.PartApp"\nversion = "0.1.0"\ntargets = ["dotnet"]\n\n[dependencies]\n"Np.Part" = "0.1.0"\n' \
  > "$work/part-app/lyric.toml"
"$lyric_bin" restore --manifest "$work/part-app/lyric.toml" >"$work/part-managed.log" 2>&1 \
  || fail "a restore of a dotnet-only project failed on a partial set" "$work/part-managed.log"
export NUGET_PACKAGES="$kept_packages"

tampered="$(find "$(satellite_dir)" -name 'libNp.Pub.a' | head -1)"
printf 'x' >> "$tampered"
if "$lyric_bin" restore --manifest "$work/app/lyric.toml" --target native --locked >"$work/tamper.log" 2>&1; then
  fail "a tampered satellite was accepted" "$work/tamper.log"
fi
grep -q 'B0075' "$work/tamper.log" || fail "B0075 not reported" "$work/tamper.log"

# Regression (#10426): a consumer reads the library's manifest, so it sees its `[native.libs]`.  The directory library
# declared here is not in the package, and the consumer's build says so.
mkdir -p "$work/libs/src" "$work/libs/vendor" "$work/libs-app/src"
manifest Np.Libs | sed 's/"Np.Pub"/"Np.Libs"/' > "$work/libs/lyric.toml"
printf '\n[native.libs.npdep]\ndir = "vendor"\n' >> "$work/libs/lyric.toml"
printf 'package Np.Libs\n\npub func one(): Int {\n  1\n}\n' > "$work/libs/src/lib.l"
# An archive with no members is its magic alone; macOS `ar` refuses to create one.
printf '!<arch>\n' > "$work/libs/vendor/libnpdep.a"
: > "$work/libs/vendor/npdep.lib"
"$lyric_bin" build --manifest "$work/libs/lyric.toml" >"$work/libs.log" 2>&1 \
  && LYRIC_NATIVE_SATELLITES=1 "$lyric_bin" publish --manifest "$work/libs/lyric.toml" --registry "$work/feed" \
    --api-key local >>"$work/libs.log" 2>&1 || fail "publishing Np.Libs failed" "$work/libs.log"
cp "$work/app/nuget.config" "$work/libs-app/nuget.config"
manifest Np.LibsApp | sed 's/"Np.Pub" = "src\/lib.l"/"Np.LibsApp" = "src\/main.l"/; s/^targets = .*/targets = ["native"]/' \
  > "$work/libs-app/lyric.toml"
printf '\n[dependencies]\n"Np.Libs" = "0.1.0"\n' >> "$work/libs-app/lyric.toml"
printf 'package Np.LibsApp\n\nimport Np.Libs as Libs\n\nfunc main(): Int {\n  Libs.one() - 1\n}\n' \
  > "$work/libs-app/src/main.l"
"$lyric_bin" restore --manifest "$work/libs-app/lyric.toml" --target native >"$work/libs-app.log" 2>&1 \
  || fail "restoring Np.Libs failed" "$work/libs-app.log"
if "$lyric_bin" build --manifest "$work/libs-app/lyric.toml" --target native --no-restore >>"$work/libs-app.log" 2>&1; then
  fail "the library's [native.libs] were ignored" "$work/libs-app.log"
fi
grep -q "native library 'npdep'" "$work/libs-app.log" || fail "the library's [native.libs] were not read" "$work/libs-app.log"

# A variant naming a feature the package does not declare is refused before anything is built.
manifest Np.Pub > "$work/lib/lyric.toml"
printf '\n[native.variants.bad]\nfeatures = ["nope"]\n' >> "$work/lib/lyric.toml"
if LYRIC_NATIVE_SATELLITES=1 "$lyric_bin" publish --manifest "$work/lib/lyric.toml" --registry "$work/feed" \
    --api-key local >"$work/variant.log" 2>&1; then
  fail "a variant with an undeclared feature was accepted" "$work/variant.log"
fi
grep -q "is not a feature in" "$work/variant.log" || fail "the undeclared feature was not reported" "$work/variant.log"

# With no `publish_triples` every supported triple is built and listed, cross-compiled from this machine.  Only the
# Linux x86-64 runner is known to have the tools for all of them.
if [ "$host" = x86_64-unknown-linux-gnu ]; then
  mkdir -p "$work/all/src" "$work/all-feed"
  manifest Np.All | sed 's/"Np.Pub" = "src\/lib.l"/"Np.All" = "src\/lib.l"/; /^\[native\]$/,$d' > "$work/all/lyric.toml"
  printf 'package Np.All\n\npub func one(): Int {\n  1\n}\n' > "$work/all/src/lib.l"
  "$lyric_bin" build --manifest "$work/all/lyric.toml" >"$work/all.log" 2>&1 \
    && LYRIC_NATIVE_SATELLITES=1 "$lyric_bin" publish --manifest "$work/all/lyric.toml" --registry "$work/all-feed" \
      --api-key local -o "$work/all-out" >>"$work/all.log" 2>&1 || fail "publishing every triple failed" "$work/all.log"
  mkdir "$work/all-main"
  unpack "$(find "$work/all-out" -name 'Np.All.0.1.0.nupkg')" "$work/all-main"
  for t in x86_64-unknown-linux-gnu aarch64-unknown-linux-gnu x86_64-apple-darwin aarch64-apple-darwin x86_64-pc-windows-msvc wasm32-wasip1; do
    grep -qF "triple = \"$t\"" "$work/all-main/lyric-native/satellites.toml" \
      || fail "the index lacks the $t satellite" "$work/all-main/lyric-native/satellites.toml"
    [ -n "$(find "$work/all-feed" -iname "np.all.lyric-native.$t.*.nupkg")" ] || fail "the $t satellite was not pushed" "$work/all.log"
  done
  # The objects in a cross-built satellite are for its triple.
  mkdir "$work/all-sat"
  unpack "$(find "$work/all-out" -name 'Np.All.lyric-native.aarch64-unknown-linux-gnu.0.1.0.nupkg')" "$work/all-sat"
  (cd "$work/all-sat" && ar x lyric-native/debug/libNp.All.a)
  file "$work/all-sat"/*.o | grep -q 'aarch64' || fail "the aarch64 satellite does not hold aarch64 objects"
  # A toolchain that cannot build some triples (here a clang refusing the Darwin targets): the publish tries every
  # triple, names each it could not build and the line that keeps the rest, and pushes nothing (B0084).
  mkdir "$work/no-darwin" "$work/none-feed"
  printf '#!/bin/sh\ncase "$*" in *apple-darwin*) echo "no darwin back end" >&2; exit 1 ;; esac\nexec %s "$@"\n' \
    "$(command -v clang)" > "$work/no-darwin/clang"
  chmod +x "$work/no-darwin/clang"
  if PATH="$work/no-darwin:$PATH" LYRIC_NATIVE_SATELLITES=1 "$lyric_bin" publish --manifest "$work/all/lyric.toml" \
      --registry "$work/none-feed" --api-key local -o "$work/none-out" >"$work/none.log" 2>&1; then
    fail "a publish with unbuildable triples succeeded" "$work/none.log"
  fi
  grep -q 'B0084' "$work/none.log" || fail "B0084 not reported" "$work/none.log"
  for t in x86_64-apple-darwin aarch64-apple-darwin; do
    grep -q "  $t: needs a clang" "$work/none.log" || fail "B0084 does not name $t" "$work/none.log"
  done
  grep -qF 'publish_triples = ["x86_64-unknown-linux-gnu", "aarch64-unknown-linux-gnu", "x86_64-pc-windows-msvc", "wasm32-wasip1"]' \
    "$work/none.log" || fail "B0084 does not give the narrowing line" "$work/none.log"
  [ -z "$(find "$work/none-feed" -name '*.nupkg')" ] || fail "something was pushed" "$work/none.log"
fi

manifest Np.lyric-native.x > "$work/lib/lyric.toml"
if LYRIC_NATIVE_SATELLITES=1 "$lyric_bin" publish --manifest "$work/lib/lyric.toml" --registry "$work/feed" \
    --api-key local >"$work/reserved.log" 2>&1; then
  fail "an id that names a satellite was accepted" "$work/reserved.log"
fi
grep -q 'B0071' "$work/reserved.log" || fail "B0071 not reported" "$work/reserved.log"

echo "native-satellite-publish-e2e: OK"
