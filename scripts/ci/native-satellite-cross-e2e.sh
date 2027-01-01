#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# native-satellite-cross-e2e.sh: a native library published on one host and consumed on another (docs/76 §12, N-P4).
#
#   LYRIC_BIN=<lyric> bash scripts/ci/native-satellite-cross-e2e.sh publish <dir>   # on the publishing host
#   LYRIC_BIN=<lyric> bash scripts/ci/native-satellite-cross-e2e.sh consume <dir>   # on each consuming host
#
# `publish` cross-compiles the satellites of every consuming triple into the folder feed <dir>/feed.  `consume`
# restores from that feed and links and runs a program against the satellite of its own triple, in the debug and
# release profiles (and with `--lto` on macOS).  <dir> is what a CI job uploads and the consuming jobs download.  Nothing leaves the machine.
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
: "${LYRIC_BIN:?LYRIC_BIN must name the lyric binary}"
lyric_bin="$(cd "$(dirname "$LYRIC_BIN")" && pwd)/$(basename "$LYRIC_BIN")"

mode="${1:?usage: native-satellite-cross-e2e.sh publish|consume <dir>}"
mkdir -p "${2:?usage: native-satellite-cross-e2e.sh publish|consume <dir>}"
exchange="$(cd "$2" && pwd)"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

fail() { # message, log
  [ -n "${2:-}" ] && cat "$2"
  echo "::error::$1"
  exit 1
}

# The triples the consuming CI jobs run on.
triples='"x86_64-unknown-linux-gnu", "aarch64-unknown-linux-gnu", "aarch64-apple-darwin", "x86_64-pc-windows-msvc"'

publish() {
  mkdir -p "$work/lib/src" "$exchange/feed"
  cat > "$work/lib/lyric.toml" <<TOML
[package]
name = "Cross.Lib"
version = "0.1.0"
targets = ["dotnet", "native"]

[project]
name = "Cross.Lib"
output_assembly = "Cross.Lib.dll"

[project.packages]
"Cross.Lib" = "src/lib.l"

[native]
publish_triples = [$triples]
TOML
  cat > "$work/lib/src/lib.l" <<'LYRIC'
package Cross.Lib

import Std.Core
import Std.Collections

pub record Tally {
  name: String
  total: Int
}

val greeting: String = "cross"

pub func firstOr[T](items: in List[T], fallback: in T): T {
  if items.count > 0 {
    items[0]
  } else {
    fallback
  }
}

pub func tally(items: in List[Int]): Tally {
  var total = 0
  for x in items {
    total = total + x
  }
  Tally(name = greeting, total = total)
}
LYRIC
  "$lyric_bin" build --manifest "$work/lib/lyric.toml" >"$work/build.log" 2>&1 || fail "the dotnet build failed" "$work/build.log"
  "$lyric_bin" publish --manifest "$work/lib/lyric.toml" --registry "$exchange/feed" \
    --api-key local -o "$work/out" >"$work/publish.log" 2>&1 || fail "the cross publish failed" "$work/publish.log"
  count="$(find "$exchange/feed" -iname 'cross.lib.lyric-native.*.nupkg' | wc -l | tr -d ' ')"
  [ "$count" = "4" ] || fail "the publish pushed $count satellites, not 4" "$work/publish.log"
}

consume() {
  [ -d "$exchange/feed" ] || fail "there is no feed in $exchange"
  mkdir -p "$work/app/src"
  feed="$exchange/feed"
  export NUGET_PACKAGES="$work/packages"
  if command -v cygpath >/dev/null; then
    feed="$(cygpath -w "$feed")"
    export NUGET_PACKAGES="$(cygpath -w "$work/packages")"
  fi
  printf '<?xml version="1.0" encoding="utf-8"?>\n<configuration><packageSources><clear /><add key="local" value="%s" /></packageSources></configuration>\n' \
    "$feed" > "$work/app/nuget.config"
  cat > "$work/app/lyric.toml" <<'TOML'
[package]
name = "Cross.App"
version = "0.1.0"
targets = ["native"]

[dependencies]
"Cross.Lib" = "0.1.0"

[project]
name = "Cross.App"
output_assembly = "app"

[project.packages]
"Cross.App" = "src/main.l"
TOML
  cat > "$work/app/src/main.l" <<'LYRIC'
package Cross.App

import Std.Core
import Std.Collections
import Std.Console as Console
import Cross.Lib as Lib

func main(): Int {
  val items: List[Int] = newList()
  items.add(20)
  items.add(22)
  val t = Lib.tally(items)
  Console.println(t.name + " " + toString(t.total) + " " + toString(Lib.firstOr(items, 0)))
  0
}
LYRIC
  "$lyric_bin" restore --manifest "$work/app/lyric.toml" --target native >"$work/restore.log" 2>&1 \
    || fail "restoring the cross-published library failed" "$work/restore.log"
  app="$work/app/bin/app"
  command -v cygpath >/dev/null && app="$app.exe"
  # On macOS also `--lto`: Apple's linker reads the bitcode the publishing host's upstream clang wrote, which the
  # B0078 check compares in upstream LLVM majors (D1586).
  flags=("" "--release")
  [ "$(uname -s)" = "Darwin" ] && flags+=("--release --lto")
  for flag in "${flags[@]}"; do
    rm -rf "$work/app/bin"
    "$lyric_bin" build --manifest "$work/app/lyric.toml" --target native --no-restore $flag >"$work/link.log" 2>&1 \
      || fail "linking the cross-published satellite failed ($flag)" "$work/link.log"
    out="$("$app" | tr -d '\r')"
    [ "$out" = "cross 42 20" ] || fail "the program printed '$out' ($flag)" "$work/link.log"
  done
}

case "$mode" in
  publish) publish ;;
  consume) consume ;;
  *) fail "unknown mode $mode" ;;
esac
echo "native-satellite-cross-e2e: $mode OK"
