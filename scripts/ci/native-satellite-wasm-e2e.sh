#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# native-satellite-wasm-e2e.sh: a published library on wasm32-wasip1 (docs/76 N-P4, #10476).
#
#   LYRIC_BIN=<lyric> WASI_SDK_PATH=<dir> WASMTIME=<bin> bash scripts/ci/native-satellite-wasm-e2e.sh
#
# Publishes a library with a wasm32 satellite to a local folder feed, restores it for a consumer, builds the consumer
# for `--triple wasm32-wasi` against the satellite's archives and runs it under wasmtime.  Nothing leaves the machine.
# wasm32-wasi-rt-tests.sh runs it with its pinned toolchain.
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
: "${LYRIC_BIN:?LYRIC_BIN must name the lyric binary}"
: "${WASI_SDK_PATH:?WASI_SDK_PATH must name a wasi-sdk}"
: "${WASMTIME:?WASMTIME must name the wasmtime binary}"
lyric_bin="$(cd "$(dirname "$LYRIC_BIN")" && pwd)/$(basename "$LYRIC_BIN")"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/lib/src" "$work/app/src" "$work/feed"
export NUGET_PACKAGES="$work/packages"

fail() { # message, log
  [ -n "${2:-}" ] && cat "$2"
  echo "::error::$1"
  exit 1
}

cat > "$work/lib/lyric.toml" <<'TOML'
[package]
name = "Np.Wasm"
version = "0.1.0"
targets = ["dotnet", "native"]

[project]
name = "Np.Wasm"
output_assembly = "Np.Wasm.dll"

[project.packages]
"Np.Wasm" = "src/lib.l"

[native]
publish_triples = ["wasm32-wasip1"]
TOML
cat > "$work/lib/src/lib.l" <<'LYRIC'
package Np.Wasm

import Std.Core
import Std.Collections

pub record Point {
  x: Int
  label: String
}

pub func describe(n: in Int): String {
  val points: List[Point] = newList()
  points.add(Point(x = n, label = "p"))
  points[0].label + toString(points[0].x * 2)
}
LYRIC
"$lyric_bin" build --manifest "$work/lib/lyric.toml" >"$work/build.log" 2>&1 || fail "the library build failed" "$work/build.log"
"$lyric_bin" publish --manifest "$work/lib/lyric.toml" --registry "$work/feed" \
  --api-key local >"$work/publish.log" 2>&1 || fail "publishing for wasm32 failed" "$work/publish.log"
[ -n "$(find "$work/feed" -iname 'np.wasm.lyric-native.wasm32-wasip1.*.nupkg')" ] \
  || fail "no wasm32 satellite was pushed" "$work/publish.log"

# The record names the LLVM that wrote the bitcode: the host clang, which compiles wasm32 objects too, not wasi-sdk's.
mkdir "$work/sat"
(cd "$work/sat" && unzip -q "$(find "$work/feed" -iname 'np.wasm.lyric-native.wasm32-wasip1.*.nupkg' | head -1)")
host_major="$(clang -dumpversion | cut -d. -f1)"
grep -qx "llvm_major = $host_major" "$work/sat/lyric-native/release/Np.Wasm.native.toml" \
  || fail "the record does not name the host clang's LLVM $host_major" "$work/sat/lyric-native/release/Np.Wasm.native.toml"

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
name = "Np.WasmApp"
version = "0.1.0"
targets = ["native"]

[dependencies]
"Np.Wasm" = "0.1.0"

[project]
name = "Np.WasmApp"
output_assembly = "app"

[project.packages]
"Np.WasmApp" = "src/main.l"
TOML
cat > "$work/app/src/main.l" <<'LYRIC'
package Np.WasmApp

import Std.Core
import Std.Console as Console
import Np.Wasm as W

func main(): Int {
  Console.println(W.describe(21))
  0
}
LYRIC
"$lyric_bin" restore --manifest "$work/app/lyric.toml" --target native --triple wasm32-wasi >"$work/restore.log" 2>&1 \
  || fail "restore for wasm32 failed" "$work/restore.log"
grep -q "lyric-native.wasm32-wasip1.* verified" "$work/restore.log" || fail "the wasm32 satellite was not restored" "$work/restore.log"
for flag in "" "--release"; do
  rm -rf "$work/app/bin"
  "$lyric_bin" build --manifest "$work/app/lyric.toml" --target native --triple wasm32-wasi --no-restore $flag \
    >"$work/link.log" 2>&1 || fail "the wasm32 build against the satellite failed ($flag)" "$work/link.log"
  wasm="$(find "$work/app/bin" -maxdepth 1 -type f \( -name 'app' -o -name 'app.wasm' \) | head -1)"
  [ -n "$wasm" ] || fail "no wasm output ($flag)" "$work/link.log"
  [ "$("$WASMTIME" run "$wasm")" = "p42" ] \
    || fail "the wasm32 program linked against the satellite is wrong ($flag)" "$work/link.log"
done

# Under `--lto` wasi-sdk's `wasm-ld` reads the bitcode, so it is wasi-sdk's clang the library's LLVM is compared with
# (B0078), not the host's: a host `clang` reporting an older version than the publisher's does not refuse it.
real_clang="$(command -v clang)"
mkdir -p "$work/oldclang"
printf '#!/usr/bin/env bash\n[ "$1" = --version ] && { echo "clang version 1.0.0"; exit 0; }\nexec "%s" "$@"\n' "$real_clang" \
  > "$work/oldclang/clang"
chmod +x "$work/oldclang/clang"
rm -rf "$work/app/bin"
PATH="$work/oldclang:$PATH" "$lyric_bin" build --manifest "$work/app/lyric.toml" --target native --triple wasm32-wasi \
  --no-restore --release --lto >"$work/lto.log" 2>&1 || fail "the --lto build against the satellite failed" "$work/lto.log"
wasm="$(find "$work/app/bin" -maxdepth 1 -type f \( -name 'app' -o -name 'app.wasm' \) | head -1)"
[ -n "$wasm" ] && [ "$("$WASMTIME" run "$wasm")" = "p42" ] \
  || fail "the wasm32 program linked with --lto is wrong" "$work/lto.log"

# Published libraries are linked into executables only: a wasm32 module or component is refused with B0086 (#10640).
for shape in module component; do
  if "$lyric_bin" build --manifest "$work/app/lyric.toml" --target native --triple wasm32-wasi --shape "$shape" \
      --no-restore >"$work/shape.log" 2>&1; then
    fail "a wasm32 $shape linked a published library" "$work/shape.log"
  fi
  grep -q "error\[B0086\]: a --shape $shape build cannot consume the published native library 'Np.Wasm'.*#10640" \
    "$work/shape.log" || fail "the $shape shape was refused for another reason" "$work/shape.log"
done

echo "native-satellite-wasm-e2e: OK"
