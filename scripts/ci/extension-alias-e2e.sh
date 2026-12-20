#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# extension-alias-e2e.sh — an extension of a package imported under an alias is
# bound by a method call (D1530, #9071).
#
#   LYRIC_BIN=<lyric> bash scripts/ci/extension-alias-e2e.sh [target...]
#
# `Net.Ext` declares `TlsOptions.withCa` for a type of `Net.Tls`; the program
# imports `Net.Ext as Ext` and writes `o.withCa("b")`.  A selective import of the
# same package still binds nothing (T0113).  Default targets: dotnet jvm.
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
BUILD_CONFIG="${BUILD_CONFIG:-Debug}"
lyric_bin="${LYRIC_BIN:-$REPO_ROOT/bootstrap/src/Lyric.Cli.Aot/bin/${BUILD_CONFIG}/lyric}"
if [ ! -x "$lyric_bin" ]; then
  echo "::error::AOT binary not found at $lyric_bin; cannot run extension-alias e2e" >&2
  exit 1
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/src"
cat > "$work/lyric.toml" <<'TOML'
[package]
name = "ExtAlias"
version = "0.1.0"

[project]
name = "ExtAlias"
output = "single"
output_assembly = "extalias.dll"

[project.packages]
"App" = "src/main.l"
"Net.Tls" = "src/tls.l"
"Net.Ext" = "src/ext.l"
TOML
cat > "$work/src/tls.l" <<'LYR'
package Net.Tls

import Std.Core

pub record TlsOptions { pub ca: String }
LYR
cat > "$work/src/ext.l" <<'LYR'
package Net.Ext

import Std.Core
import Net.Tls

pub func TlsOptions.withCa(t: in TlsOptions, pem: in String): TlsOptions {
  TlsOptions(ca = t.ca + pem)
}

pub func listed(): Int { 1 }
LYR
cat > "$work/src/main.l" <<'LYR'
package App

import Std.Core
import Net.Tls
import Net.Ext as Ext

func main(): Int {
  val o = TlsOptions(ca = "a")
  println(o.withCa("b").ca)
  println(Ext.TlsOptions.withCa(o, "c").ca)
  0
}
LYR

targets=("$@")
if [[ ${#targets[@]} -eq 0 ]]; then
  targets=(dotnet jvm)
fi
fail=0
for target in "${targets[@]}"; do
  got="$("$lyric_bin" run --manifest "$work/lyric.toml" --target "$target" 2>&1 | grep -E '^(ab|ac)$' || true)"
  want=$'ab\nac'
  if [[ "$got" != "$want" ]]; then
    echo "::error::extension through an alias on --target $target printed:" >&2
    printf '%s\n' "$got" >&2
    "$lyric_bin" run --manifest "$work/lyric.toml" --target "$target" >&2 || true
    fail=1
  else
    echo "PASS: extension through an alias on $target"
  fi
done

# A selective import still reaches no extension: T0113 naming the call through the package.
sed -i 's/^import Net.Ext as Ext$/import Net.Ext.{listed}/; /Ext\.TlsOptions/d' "$work/src/main.l"
out="$("$lyric_bin" check --manifest "$work/lyric.toml" --target dotnet 2>&1 || true)"
if ! grep -q "T0113" <<< "$out" || ! grep -q "imported selectively" <<< "$out"; then
  echo "::error::a selective import of an extension's package must stay T0113; got:" >&2
  printf '%s\n' "$out" >&2
  fail=1
else
  echo "PASS: a selective import binds no extension (T0113)"
fi
exit $fail
