#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# native-library-set-e2e.sh: a library's packages built into the per-package archive set a satellite holds
# (docs/76 §2, D1580).
#
#   LYRIC_BIN=<lyric> bash scripts/ci/native-library-set-e2e.sh
#
# A library of two packages, with a dependency of its own, is built with `LYRIC_NATIVE_LIBRARY_DIR` (an internal
# switch) in both profiles.  The set must hold each of the library's packages as objects, ThinLTO bitcode, interface
# and record, and nothing of the dependency.  A program then builds against the set with the library's sources
# removed and the dependency from source, and prints what the all-source build prints.
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
: "${LYRIC_BIN:?LYRIC_BIN must name the lyric binary}"
lyric_bin="$(cd "$(dirname "$LYRIC_BIN")" && pwd)/$(basename "$LYRIC_BIN")"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

mkdir -p "$work/dep/src" "$work/lib/src" "$work/app/src"
cat > "$work/dep/lyric.toml" <<'TOML'
[package]
name = "Np.SetDep"
version = "0.1.0"

[project]
name = "Np.SetDep"
output_assembly = "Np.SetDep.dll"

[project.packages]
"Np.SetDep" = "src/lib.l"
TOML
cat > "$work/dep/src/lib.l" <<'LYRIC'
package Np.SetDep

pub func unit(): String {
  "kg"
}
LYRIC

cat > "$work/lib/lyric.toml" <<'TOML'
[package]
name = "Np.Set"
version = "0.1.0"

[dependencies]
"Np.SetDep" = { path = "../dep" }

[project]
name = "Np.Set"
output_assembly = "Np.Set.dll"

[project.packages]
"Np.SetA" = "src/a.l"
"Np.SetB" = "src/b.l"
TOML
cat > "$work/lib/src/a.l" <<'LYRIC'
package Np.SetA

import Std.Core
import Np.SetDep

pub record Weight {
  grams: Int
}

pub val zero: Weight = Weight(grams = 0)

pub func show(w: in Weight): String {
  toString(w.grams / 1000) + unit()
}
LYRIC
cat > "$work/lib/src/b.l" <<'LYRIC'
package Np.SetB

import Std.Core
import Np.SetA

pub func total(a: in Weight, b: in Weight): String {
  show(Weight(grams = a.grams + b.grams + zero.grams))
}
LYRIC

cat > "$work/app/lyric.toml" <<'TOML'
[package]
name = "Np.SetApp"
version = "0.1.0"

[dependencies]
"Np.Set" = { path = "../lib" }
"Np.SetDep" = { path = "../dep" }

[project]
name = "Np.SetApp"
output_assembly = "Np.SetApp.dll"

[project.packages]
"Np.SetApp" = "src/main.l"
TOML
cat > "$work/app/src/main.l" <<'LYRIC'
package Np.SetApp

import Std.Core
import Np.SetA
import Np.SetB

func main(): Unit {
  println(total(Weight(grams = 1500), Weight(grams = 2500)))
}
LYRIC

fail() { # message, log
  [ -n "${2:-}" ] && cat "$2"
  echo "::error::$1"
  exit 1
}

"$lyric_bin" build --manifest "$work/app/lyric.toml" --target native -o "$work/source.bin" >"$work/source.log" 2>&1 \
  || fail "the from-source build failed" "$work/source.log"
"$work/source.bin" > "$work/source.out"
grep -q '^4kg$' "$work/source.out" || fail "unexpected output from the source build" "$work/source.out"

for profile in debug release; do
  set="$work/set-$profile"
  flag=""
  [ "$profile" = release ] && flag="--release"
  LYRIC_NATIVE_LIBRARY_DIR="$set" "$lyric_bin" build --manifest "$work/lib/lyric.toml" --target native $flag \
    >"$work/$profile.log" 2>&1 || fail "building the $profile library set failed" "$work/$profile.log"
  for pkg in Np.SetA Np.SetB; do
    for f in "lib$pkg.a" "lib$pkg.lto.a" "$pkg.lyri" "$pkg.native.toml"; do
      [ -f "$set/$f" ] || fail "the $profile set lacks $f" "$work/$profile.log"
    done
    grep -q '^lto_archive_sha256 = ' "$set/$pkg.native.toml" || fail "$pkg's record has no bitcode hash" "$set/$pkg.native.toml"
    grep -q '^llvm_major = [1-9]' "$set/$pkg.native.toml" || fail "$pkg's record has no LLVM major" "$set/$pkg.native.toml"
  done
  extra="$(cd "$set" && ls | grep -v -E '^(lib)?Np\.Set[AB]\.' || true)"
  [ -z "$extra" ] || fail "the $profile set holds files of no package of the library: $extra"

  mv "$work/lib/src" "$work/lib/src.deleted"
  flag=""
  [ "$profile" = release ] && flag="--release"
  LYRIC_NATIVE_PREBUILT_DIR="$set" "$lyric_bin" build --manifest "$work/app/lyric.toml" --target native $flag \
    -o "$work/$profile.bin" >"$work/use-$profile.log" 2>&1 || fail "building against the $profile set failed" "$work/use-$profile.log"
  mv "$work/lib/src.deleted" "$work/lib/src"
  "$work/$profile.bin" > "$work/$profile.out"
  diff "$work/source.out" "$work/$profile.out" || fail "output differs when built against the $profile set"
done

echo "native-library-set-e2e: OK"
