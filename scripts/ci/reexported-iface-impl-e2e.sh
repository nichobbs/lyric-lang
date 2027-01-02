#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# reexported-iface-impl-e2e.sh: an `impl` of an interface that a dependency
# declares in one package and re-exports from another (`pub use`), named
# through the re-exporting package (D1461).  lyric-web's `Web.Worker` is the
# shape: `Web.Jobs` declares it, `Web` re-exports it, and a consumer writes
# `impl Web.Worker for ...`.  The library is built on its own and restored by
# the application.
#
#   bash scripts/ci/reexported-iface-impl-e2e.sh [target...]   (default: dotnet jvm; native is run by native-backend-self-tests.sh)
# LYRIC_BIN overrides the binary (default: the AOT build for BUILD_CONFIG).
# ---------------------------------------------------------------------------
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
BUILD_CONFIG="${BUILD_CONFIG:-Debug}"
lyric_bin="${LYRIC_BIN:-bootstrap/src/Lyric.Cli.Aot/bin/${BUILD_CONFIG}/lyric}"
if [ ! -x "$lyric_bin" ]; then
  echo "::error::lyric binary not found at $lyric_bin" >&2
  exit 1
fi
targets=("$@")
if [ ${#targets[@]} -eq 0 ]; then targets=(dotnet jvm); fi
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/lib/src" "$work/app/src"

cat > "$work/lib/lyric.toml" <<'TOML'
[package]
name = "Rx.Lib"
version = "0.1.0"
[project]
name = "Rx.Lib"
output = "single"
output_assembly = "RxLib.dll"
[project.packages]
"Rx.Leaf" = "src/leaf.l"
"Rx.Facade" = "src/facade.l"
TOML
cat > "$work/lib/src/leaf.l" <<'EOF'
package Rx.Leaf

pub interface Greeter {
  func greet(): String
}
EOF
cat > "$work/lib/src/facade.l" <<'EOF'
package Rx.Facade

pub use Rx.Leaf

pub func greetWith(g: in Greeter): String = g.greet()
EOF
cat > "$work/app/lyric.toml" <<'TOML'
[package]
name = "Rx.App"
version = "0.1.0"
[project]
name = "Rx.App"
output = "single"
output_assembly = "RxApp.dll"
[project.packages]
"RxApp" = "src/app.l"
[dependencies]
"Rx.Lib" = { path = "../lib" }
TOML
cat > "$work/app/src/app.l" <<'EOF'
package RxApp

import Std.Console as Console
import Rx.Facade

record Polite {
  name: String
}

impl Rx.Facade.Greeter for Polite {
  func greet(): String = "hello " + self.name
}

func main(): Int {
  Console.println(greetWith(Polite(name = "ann")))
  0
}
EOF

fail=0
for t in "${targets[@]}"; do
  # A native build is one whole program that compiles the dependency from source (a library alone has no `main` to link).
  if [ "$t" != "native" ] && ! "$lyric_bin" build --manifest "$work/lib/lyric.toml" --target "$t" >"$work/lib.$t.log" 2>&1; then
    echo "FAIL: the library did not build on $t"; cat "$work/lib.$t.log"; fail=1; continue
  fi
  # #10695: a library has no executable to link on native, and says so before clang is run.
  if [ "$t" = "native" ]; then
    if "$lyric_bin" build --manifest "$work/lib/lyric.toml" --target native >"$work/lib.native.log" 2>&1 \
      || ! grep -q 'error\[N0038\]' "$work/lib.native.log"; then
      echo "FAIL: building a library with no main on native did not report N0038"; cat "$work/lib.native.log"; fail=1
    else
      echo "PASS: a library with no main on native reports N0038"
    fi
  fi
  out="$("$lyric_bin" run --manifest "$work/app/lyric.toml" --target "$t" 2>&1)"
  if [ "$(echo "$out" | tail -1)" != "hello ann" ]; then
    echo "FAIL: impl of a re-exported interface on $t: expected 'hello ann', got:"; echo "$out"; fail=1
  else
    echo "PASS: impl of a re-exported interface on $t"
  fi
done
exit $fail
