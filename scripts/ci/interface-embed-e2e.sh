#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# interface-embed-e2e.sh: a library build embeds its package interface
# (docs/70 §9.6, D327). Through the real CLI, on each target:
#   - a library of several declaration kinds embeds an interface that
#     `lyric interface dump` prints, with its hash;
#   - building the same library twice gives the same interface hash;
#   - an executable's interface is embedded too on dotnet and the JVM (D615), so a package that
#     imports one (the compiler's own `Lyric.Cli`) reads the defaults it carries;
#   - an unannotated `pub val` is recorded at the type its package checked.
#
#   bash scripts/ci/interface-embed-e2e.sh [dotnet] [jvm] [native]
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
lyric_bin="$(cd "$(dirname "$lyric_bin")" && pwd)/$(basename "$lyric_bin")"
targets=("$@")
[ ${#targets[@]} -gt 0 ] || targets=(dotnet)
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
fail=0

artifact() {
  case "$1" in
    dotnet) echo "out/Lib.dll" ;;
    jvm) echo "out/Lib.jar" ;;
    native) echo "out/Lib" ;;
  esac
}

# The file `lyric interface dump` reads: the build output, or for native the
# `<Pkg>.lyri` written beside it.
dumpable() {
  case "$1" in
    native) echo "out/Lib.lyri" ;;
    *) artifact "$1" ;;
  esac
}

# project <name> <package kind: lib|exe>: a fresh project whose one package is `src/`.
project() {
  local dir="$work/$1"
  rm -rf "$dir"
  mkdir -p "$dir/src"
  cat > "$dir/lyric.toml" <<TOML
[package]
name = "Lib"
version = "0.1.0"

[project]
name = "Lib"
output = "single"
output_assembly = "Lib.dll"

[project.packages]
"Lib" = "src"
TOML
  echo "$dir"
}

build() {
  local dir="$1" target="$2"
  (cd "$dir" && "$lyric_bin" build --manifest lyric.toml --target "$target" -o "$(artifact "$target")")
}

for target in "${targets[@]}"; do
  dir="$(project "lib_$target")"
  cat > "$dir/src/lib.l" <<'LYRIC'
package Lib

pub record Point {
  x: Int
  y: Int = 0
}

pub union Shape {
  case Circle(radius: Int)
  case Empty
}

pub type Age = Int range 0 ..= 150

pub val Limit: Int = 100

pub val Computed = helper() + 1

pub func add(a: Int, b: Int): Int {
  a + b
}

pub func half(n: Int): Int
  requires: n >= 0
{
  n / 2
}

func helper(): Int {
  41
}

func hidden(): Int {
  1
}
LYRIC
  if [ "$target" = native ]; then
    # A native build links an executable: the library gets an entry package
    # beside it, which writes an interface of its own like any executable (D615).
    mkdir -p "$dir/app"
    printf '"App" = "app"\n' >> "$dir/lyric.toml"
    cat > "$dir/app/main.l" <<'LYRIC'
package App

func main(): Int {
  0
}
LYRIC
  fi
  if ! build "$dir" "$target" > "$work/log" 2>&1; then
    echo "FAIL [$target] the library build failed"; cat "$work/log"; fail=1; continue
  fi
  if [ "$target" = native ] && [ ! -e "$dir/out/App.lyri" ]; then
    echo "FAIL [$target] the entry package wrote no interface (D615)"; fail=1
  fi
  dump="$(cd "$dir" && "$lyric_bin" interface dump "$(dumpable "$target")" 2>"$work/err")" || {
    echo "FAIL [$target] interface dump failed"; cat "$work/err"; fail=1; continue
  }
  ok=1
  for want in \
    "interface Lib (format 21)" \
    "pub record Lib::Point(x: Int, y: Int = {0 : Int})" \
    "pub union case Lib::Shape::Circle(radius: Int)" \
    "pub distinct Lib::Age = Int range 0 ..= 150" \
    "pub val Lib::Limit: Int = 100" \
    "pub val Lib::Computed: Int" \
    "pub func Lib::add(_,_)(a: in Int, b: in Int): Int" \
    "hidden func Lib::__lyric_pre_half(_,_)(n: in Int, __lyric_site: in String): Unit" \
    "hidden func Lib::__lyric_body_half(_)(n: in Int): Int"; do
    if ! grep -qF -- "$want" <<<"$dump"; then
      echo "FAIL [$target] the dump lacks: $want"; ok=0
    fi
  done
  # Only the caller-side entry points (docs/70 §10.2) of `half` are hidden exports; `hidden()` and `helper()` are not.
  if grep -v "__lyric_\(pre\|body\)_half" <<<"$dump" | grep -q "hidden"; then
    echo "FAIL [$target] a private function is in the interface"; ok=0
  fi
  [ "$ok" = 1 ] && echo "PASS [$target] the library embeds its interface" || { echo "$dump"; fail=1; }

  hash1="$(grep '^hash:' <<<"$dump")"
  build "$dir" "$target" > /dev/null 2>&1
  hash2="$(cd "$dir" && "$lyric_bin" interface dump "$(dumpable "$target")" 2>/dev/null | grep '^hash:')"
  if [ -n "$hash1" ] && [ "$hash1" = "$hash2" ]; then
    echo "PASS [$target] the interface hash is stable across builds"
  else
    echo "FAIL [$target] the interface hash changed: '$hash1' vs '$hash2'"; fail=1
  fi

  edir="$(project "exe_$target")"
  cat > "$edir/src/main.l" <<'LYRIC'
package Lib

pub func main(): Int {
  0
}
LYRIC
  if ! build "$edir" "$target" > "$work/log" 2>&1; then
    echo "FAIL [$target] the executable build failed"; cat "$work/log"; fail=1; continue
  fi
  if [ "$target" = native ]; then
    # A native executable is linked, not restored, but its interface is written beside it (D615).
    if (cd "$edir" && "$lyric_bin" interface dump "$(dumpable "$target")") > "$work/log" 2>&1; then
      echo "PASS [$target] a native executable writes its interface"
    else
      echo "FAIL [$target] a native executable wrote no readable interface"; cat "$work/log"; fail=1
    fi
  elif (cd "$edir" && "$lyric_bin" interface dump "$(dumpable "$target")") > "$work/log" 2>&1 && grep -q "main" "$work/log"; then
    echo "PASS [$target] an executable embeds its interface, with main"
  else
    echo "FAIL [$target] an executable embeds no interface naming main (D615)"; cat "$work/log"; fail=1
  fi
done

exit "$fail"
