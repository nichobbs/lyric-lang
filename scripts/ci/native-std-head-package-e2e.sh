#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# native-std-head-package-e2e.sh: a library may name its own packages under `Std.` on --target native, as
# lyric-logging's `Std.Logging` does.  The build must take them from the project, not from the standard library.
#
#   LYRIC_BIN=<lyric> bash scripts/ci/native-std-head-package-e2e.sh
# ---------------------------------------------------------------------------
set -euo pipefail

: "${LYRIC_BIN:?LYRIC_BIN must name the lyric binary}"
lyric_bin="$(cd "$(dirname "$LYRIC_BIN")" && pwd)/$(basename "$LYRIC_BIN")"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

fail() { # message, log
  [ -n "${2:-}" ] && cat "$2"
  echo "native-std-head-package-e2e: FAILED: $1" >&2
  exit 1
}

mkdir -p "$work/lib/src" "$work/app/src"
cat > "$work/lib/lyric.toml" <<'TOML'
[package]
name = "Np.Greet"
version = "0.1.0"
targets = ["dotnet", "native"]

[native]
publish_triples = ["x86_64-unknown-linux-gnu"]

[project]
name = "Np.Greet"
output_assembly = "Np.Greet.dll"

[project.packages]
"Std.Greeting" = "src/greeting.l"
"Std.Greeting.Loud" = "src/loud.l"
TOML
cat > "$work/lib/src/greeting.l" <<'LYRIC'
package Std.Greeting

pub func greet(name: in String): String {
  "hello " + name
}
LYRIC
cat > "$work/lib/src/loud.l" <<'LYRIC'
package Std.Greeting.Loud

import Std.Greeting

pub func shout(name: in String): String {
  greet(name) + "!"
}
LYRIC
cat > "$work/app/lyric.toml" <<'TOML'
[package]
name = "Np.App"
version = "0.1.0"
targets = ["native"]

[dependencies]
"Np.Greet" = { path = "../lib" }

[project]
name = "Np.App"
output_assembly = "app"

[project.packages]
"Np.App" = "src/main.l"
TOML
cat > "$work/app/src/main.l" <<'LYRIC'
package Np.App

import Std.Core
import Std.Console as Console
import Std.Greeting.Loud as Loud

func main(): Int {
  Console.println(Loud.shout("native"))
  0
}
LYRIC

# The library's native archives are built by publish (to a folder feed: nothing leaves the machine).
mkdir "$work/feed"
"$lyric_bin" build --manifest "$work/lib/lyric.toml" >"$work/lib.log" 2>&1 \
  && LYRIC_NATIVE_SATELLITES=1 "$lyric_bin" publish --manifest "$work/lib/lyric.toml" --registry "$work/feed" \
    --api-key local -o "$work/out" >>"$work/lib.log" 2>&1 || fail "publishing the library failed" "$work/lib.log"
"$lyric_bin" build --manifest "$work/app/lyric.toml" --target native >"$work/app.log" 2>&1 \
  || fail "the consumer did not build natively" "$work/app.log"
out="$("$work/app/bin/app" | tr -d '\r')"
[ "$out" = "hello native!" ] || fail "the program printed '$out'" "$work/app.log"
echo "native-std-head-package-e2e: OK"
