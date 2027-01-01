#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# native-satellite-wasm-e2e.sh: a published library on wasm32-wasip1 (docs/76 N-P4, #10476).
#
#   LYRIC_BIN=<lyric> WASI_SDK_PATH=<dir> WASMTIME=<bin> bash scripts/ci/native-satellite-wasm-e2e.sh
#
# Publishes two libraries with wasm32 satellites to a local folder feed, restores them for consumers, builds them for
# `--triple wasm32-wasi` against the satellites' archives and runs them: an executable under wasmtime, and a
# `--shape module` build under node, whose libraries declare host imports and an NPM dependency.  Only the NPM install
# leaves the machine.  wasm32-wasi-rt-tests.sh runs it with its pinned toolchain.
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

# ── A `--shape module` consumer (docs/76 N-P4, #10640) ──────────────────────
command -v node >/dev/null || fail "node is not on PATH"
mkdir -p "$work/host/src" "$work/host/_extern_npm" "$work/mod/src"
cat > "$work/host/lyric.toml" <<'TOML'
[package]
name = "Np.Host"
version = "0.1.0"
targets = ["native"]

[project]
name = "Np.Host"
output_assembly = "Np.Host.dll"

[project.packages]
"Ms" = "_extern_npm/ms.l"
"Np.Host" = "src/lib.l"

[npm]
"ms" = "2.1.3"

[native]
publish_triples = ["wasm32-wasip1"]
TOML
cat > "$work/host/_extern_npm/ms.l" <<'LYRIC'
@axiom("from npm ms 2.1.3")
package Ms

@wasmImport("npm:ms")
pub extern func pretty(millis: Int): String = "default"
LYRIC
cat > "$work/host/src/lib.l" <<'LYRIC'
package Np.Host

import Std.Core
import Std.Collections
import Ms

@wasmImport("host")
extern func hostShout(s: String): String = "shout"

@wasmImport("host")
extern func hostCount(n: Int): Int = "count"

// Called by nothing, so the link drops it and the glue must not demand it.
@wasmImport("host")
extern func hostUnused(n: Int): Int = "unused"

pub func unused(n: in Int): Int {
  hostUnused(n)
}

val banner: String = "lib" + toString(7)

pub func shout(s: in String): String {
  hostShout(s) + "/" + banner
}

// A generic body the consumer specialises, which calls a private host import.
pub func counted[T](items: in List[T]): Int {
  hostCount(items.count)
}

pub func elapsed(millis: in Int): String {
  Ms.pretty(millis)
}
LYRIC
"$lyric_bin" publish --manifest "$work/host/lyric.toml" --registry "$work/feed" \
  --api-key local >"$work/host-publish.log" 2>&1 || fail "publishing the host library failed" "$work/host-publish.log"
unzip -qo "$(find "$work/feed" -iname 'np.host.lyric-native.wasm32-wasip1.*.nupkg' | head -1)" -d "$work/hostsat"
grep -q '^wasm_imports = .*shout|String|s:String|host' "$work/hostsat/lyric-native/release/Np.Host.native.toml" \
  || fail "the record does not list the library's host imports" "$work/hostsat/lyric-native/release/Np.Host.native.toml"

cp "$work/app/nuget.config" "$work/mod/nuget.config"
cat > "$work/mod/lyric.toml" <<'TOML'
[package]
name = "Np.ModApp"
version = "0.1.0"
targets = ["native"]

[dependencies]
"Np.Wasm" = "0.1.0"
"Np.Host" = "0.1.0"

[project]
name = "Np.ModApp"
output_assembly = "app.wasm"

[project.packages]
"Np.ModApp" = "src/main.l"
TOML
cat > "$work/mod/src/main.l" <<'LYRIC'
package Np.ModApp

import Std.Core
import Std.Collections
import Np.Wasm as W
import Np.Host as H

pub func greet(n: in Int): String {
  val items: List[String] = newList()
  items.add("a")
  items.add("b")
  W.describe(n) + " " + H.shout("hi") + " " + toString(H.counted(items)) + " " + H.elapsed(60000)
}
LYRIC
cat > "$work/mod/driver.mjs" <<'JS'
import { instantiate } from './app.js';
const m = await instantiate(undefined, {
  imports: { host: { shout: (s) => s.toUpperCase() + '!', count: (n) => n * 10 } },
});
console.log(m.greet(21));
JS
# The browser-host kernel: `Std.Http` reaches the host's fetch.
cat > "$work/mod/fetch.mjs" <<'JS'
import { instantiate } from './app.js';
globalThis.fetch = async () => new Response('hello', { status: 201 });
const m = await instantiate(undefined, {
  imports: { host: { shout: (s) => s, count: (n) => n } },
});
console.log(await m.hosted('http://example.invalid/'));
JS
"$lyric_bin" restore --manifest "$work/mod/lyric.toml" --target native --triple wasm32-wasi >"$work/mod-restore.log" 2>&1 \
  || fail "restore for the module failed" "$work/mod-restore.log"
mkdir -p "$work/mod/target/npm/run"
echo '{"type":"module"}' > "$work/mod/target/npm/run/package.json"
run_module() { # label, driver, expected output, extra build flags...
  local label="$1" driver="$2" expected="$3"; shift 3
  rm -rf "$work/mod/bin"
  "$lyric_bin" build --manifest "$work/mod/lyric.toml" --target native --triple wasm32-wasi --shape module --no-restore "$@" \
    >"$work/module.log" 2>&1 || fail "the module build failed ($label)" "$work/module.log"
  grep -q 'unused' "$work/mod/bin/app.d.ts" && fail "the glue demands an import the module does not have ($label)" "$work/mod/bin/app.d.ts"
  cp "$work/mod/bin/app.wasm" "$work/mod/bin/app.js" "$work/mod/$driver" "$work/mod/target/npm/run/"
  out="$(node "$work/mod/target/npm/run/$driver")"
  [ "$out" = "$expected" ] || fail "the module linked against the satellites printed '$out' ($label)" "$work/module.log"
}
greeting="p42 HI!/lib7 20 1m"
run_module debug driver.mjs "$greeting"
run_module release driver.mjs "$greeting" --release
# With the prebuilt standard library a release ships, as an executable links it.
LYRIC_STD_PATH="$REPO_ROOT/lyric-stdlib/std" bash scripts/stage-native-stdlib.sh "$lyric_bin" "$work/stdlib" wasm32-wasip1 \
  >"$work/stage.log" 2>&1 || fail "staging the wasm32 standard library failed" "$work/stage.log"
export LYRIC_NATIVE_STDLIB_DIR="$work/stdlib/native-std"
run_module "prebuilt stdlib" driver.mjs "$greeting" --release
# A set written by another compiler is refused (B0070), which shows the module build reads it.
core="$work/stdlib/native-std/wasm32-wasip1/Std.Core.native.toml"
cp "$core" "$work/core.toml.bak"
sed -i 's/^compiler = .*/compiler = "0.0.0 other"/' "$core"
rm -rf "$work/mod/bin"
if "$lyric_bin" build --manifest "$work/mod/lyric.toml" --target native --triple wasm32-wasi --shape module \
    --no-restore --release >"$work/module.log" 2>&1; then
  fail "the module build did not read the prebuilt standard library" "$work/module.log"
fi
grep -q 'B0070' "$work/module.log" || fail "B0070 not reported" "$work/module.log"
cp "$work/core.toml.bak" "$core"
# A module that reaches a package with a browser-host kernel compiles the standard library from source.
cp "$work/mod/src/main.l" "$work/mod/main.bak"
sed -i 's/^import Np.Host as H$/import Np.Host as H\nimport Std.Http/' "$work/mod/src/main.l"
cat >> "$work/mod/src/main.l" <<'LYRIC'

pub async func hosted(url: String): String {
  match await getAsync(url) {
    case Ok(resp) -> "status=" + HttpResponse.statusCode(resp).toString()
    case Err(_) -> "err"
  }
}
LYRIC
run_module "browser-host kernel" fetch.mjs "status=201" --release
cp "$work/mod/main.bak" "$work/mod/src/main.l"
unset LYRIC_NATIVE_STDLIB_DIR

# An executable that reaches a library's host import is refused.
sed -i 's/Np.Wasm as W$/Np.Wasm as W\nimport Np.Host as H/; s/Console.println(W.describe(21))/Console.println(H.shout(W.describe(21)))/' \
  "$work/app/src/main.l"
sed -i 's/^"Np.Wasm" = "0.1.0"$/"Np.Wasm" = "0.1.0"\n"Np.Host" = "0.1.0"/' "$work/app/lyric.toml"
"$lyric_bin" restore --manifest "$work/app/lyric.toml" --target native --triple wasm32-wasi >"$work/restore2.log" 2>&1 \
  || fail "restoring the host library for the executable failed" "$work/restore2.log"
if "$lyric_bin" build --manifest "$work/app/lyric.toml" --target native --triple wasm32-wasi --no-restore \
    >"$work/exe.log" 2>&1; then
  fail "an executable linked a library's host import" "$work/exe.log"
fi
grep -q "error\[N0015\]: the prebuilt library 'Np.Host' imports host.shout" "$work/exe.log" \
  || fail "the executable was refused for another reason" "$work/exe.log"

# A component cannot consume a published library yet (B0086, #10640).
if "$lyric_bin" build --manifest "$work/mod/lyric.toml" --target native --triple wasm32-wasi --shape component \
    --no-restore >"$work/shape.log" 2>&1; then
  fail "a wasm32 component linked a published library" "$work/shape.log"
fi
grep -q "error\[B0086\]: a --shape component build cannot consume the published native" "$work/shape.log" \
  || fail "the component shape was refused for another reason" "$work/shape.log"

echo "native-satellite-wasm-e2e: OK"
