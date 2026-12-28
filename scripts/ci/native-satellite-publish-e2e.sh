#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# native-satellite-publish-e2e.sh: `lyric publish` of a native library (docs/76 §8.1, D1581), to a local folder feed.
#
#   LYRIC_BIN=<lyric> bash scripts/ci/native-satellite-publish-e2e.sh
#
# With the internal switch `LYRIC_NATIVE_SATELLITES=1` the publish pushes a satellite of the host triple holding the
# debug and release archive sets and no `lib/`, then the main package with `lyric-native/satellites.toml`.  The
# index's content hash is recomputed here from the satellite's own files.  An id that names a satellite is refused
# (B0071).  Nothing leaves the machine.
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
: "${LYRIC_BIN:?LYRIC_BIN must name the lyric binary}"
lyric_bin="$(cd "$(dirname "$LYRIC_BIN")" && pwd)/$(basename "$LYRIC_BIN")"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/lib/src" "$work/feed"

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
TOML
}

manifest Np.Pub > "$work/lib/lyric.toml"
cat > "$work/lib/src/lib.l" <<'LYRIC'
package Np.Pub

pub func double(n: in Int): Int {
  n * 2
}
LYRIC

fail() { # message, log
  [ -n "${2:-}" ] && cat "$2"
  echo "::error::$1"
  exit 1
}

"$lyric_bin" build --manifest "$work/lib/lyric.toml" >"$work/build.log" 2>&1 || fail "the dotnet build failed" "$work/build.log"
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
for variant in debug release; do
  for f in libNp.Pub.a libNp.Pub.lto.a Np.Pub.lyri Np.Pub.native.toml; do
    [ -f "$work/sat/lyric-native/$variant/$f" ] || fail "the satellite lacks lyric-native/$variant/$f"
  done
done
[ ! -e "$work/sat/lyric-native/debug/libGone.a" ] || fail "a stale file was packed"
index="$work/main/lyric-native/satellites.toml"
[ -f "$index" ] || fail "the main package has no index"
[ -f "$work/main/lib/$(ls "$work/main/lib")/Np.Pub.dll" ] || fail "the main package lost its assembly"

# D1581: recompute the content hash from the satellite's files, independently of the compiler.
expected="$(cd "$work/sat" && find lyric-native -type f | LC_ALL=C sort | while read -r f; do
  printf '%s  %s\n' "$(perl -MDigest::SHA -e 'print Digest::SHA->new(512)->addfile($ARGV[0], "b")->hexdigest' "$f")" "$f"
done | perl -MDigest::SHA=sha512_hex -0777 -e 'print sha512_hex(<STDIN>)')"
grep -qF "content_sha512 = \"$expected\"" "$index" || { cat "$index"; fail "the content hash is not $expected"; }
grep -q '^name = "release"$' "$index" || { cat "$index"; fail "the index names no release variant"; }

manifest Np.lyric-native.x > "$work/lib/lyric.toml"
if LYRIC_NATIVE_SATELLITES=1 "$lyric_bin" publish --manifest "$work/lib/lyric.toml" --registry "$work/feed" \
    --api-key local >"$work/reserved.log" 2>&1; then
  fail "an id that names a satellite was accepted" "$work/reserved.log"
fi
grep -q 'B0071' "$work/reserved.log" || fail "B0071 not reported" "$work/reserved.log"

echo "native-satellite-publish-e2e: OK"
