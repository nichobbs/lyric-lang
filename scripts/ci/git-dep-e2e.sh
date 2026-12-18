#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# git-dep-e2e.sh — a git dependency is restored, then linked by `lyric run`
# (#9037): built to a DLL on dotnet, compiled from its checkout on the JVM
# and native.
#
#   LYRIC_BIN=<lyric> bash scripts/ci/git-dep-e2e.sh [target...]
#
# A local git repository holds package `Gd.Lib`; the app depends on it by
# `git` and `tag`.  Default targets: dotnet jvm; `native` runs from
# native-backend-self-tests.sh.
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
BUILD_CONFIG="${BUILD_CONFIG:-Debug}"
lyric_bin="${LYRIC_BIN:-$REPO_ROOT/bootstrap/src/Lyric.Cli.Aot/bin/${BUILD_CONFIG}/lyric}"
if [ ! -x "$lyric_bin" ]; then
  echo "::error::AOT binary not found at $lyric_bin; cannot run git-dep e2e" >&2
  exit 1
fi
# The script runs the binary from temporary directories, so it needs an absolute path.
lyric_bin="$(cd "$(dirname "$lyric_bin")" && pwd)/$(basename "$lyric_bin")"
targets=("$@")
if [ ${#targets[@]} -eq 0 ]; then
  targets=(dotnet jvm)
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/lib/src" "$work/app/src"
cat > "$work/lib/lyric.toml" <<'TOML'
[package]
name = "Gd.Lib"
version = "0.1.0"

[project]
name = "Gd.Lib"
output_assembly = "Gd.Lib.dll"

[project.packages]
"Gd.Lib" = "src/lib.l"
TOML
cat > "$work/lib/src/lib.l" <<'LYRIC'
package Gd.Lib

pub func libGreeting(): String {
  "from-git-dep"
}
LYRIC
(
  cd "$work/lib"
  git init -q
  git add -A
  git -c user.email=ci@example.invalid -c user.name=ci commit -q -m init
  git tag v1
)
cat > "$work/app/lyric.toml" <<TOML
[package]
name = "Gd.App"
version = "0.1.0"

[dependencies]
"Gd.Lib" = { git = "file://$work/lib", tag = "v1" }

[project]
name = "Gd.App"
output_assembly = "Gd.App.dll"

[project.packages]
"Gd.App" = "src/main.l"
TOML
cat > "$work/app/src/main.l" <<'LYRIC'
package Gd.App

import Gd.Lib
import Std.Console

func main(): Unit {
  println(libGreeting())
}
LYRIC

# The checkout lands in the home directory's git cache; keep it in the temp dir.
export HOME="$work/home"
mkdir -p "$HOME"
(cd "$work/app" && "$lyric_bin" restore > "$work/restore.log" 2>&1) || {
  cat "$work/restore.log" >&2
  echo "::error::lyric restore of the git dependency failed" >&2
  exit 1
}

fail=0
for t in "${targets[@]}"; do
  out="$(cd "$work/app" && "$lyric_bin" run --target "$t" 2>&1)" || true
  if printf '%s\n' "$out" | grep -qx 'from-git-dep'; then
    echo "PASS: $t"
  else
    echo "FAIL: $t" >&2
    printf '%s\n' "$out" >&2
    fail=1
  fi
done
exit "$fail"
