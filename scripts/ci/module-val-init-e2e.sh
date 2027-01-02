#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# module-val-init-e2e.sh — module values are initialised before `main`, whether
# or not anything reads them (#10701, D1726): packages in dependency order (each
# after the packages it imports, in the order the imports are written), then
# declaration order within a package.  Checked on dotnet, the JVM and native.
#
# Usage: BUILD_CONFIG=Release scripts/ci/module-val-init-e2e.sh [target...]
#        LYRIC_BIN=<lyric> scripts/ci/module-val-init-e2e.sh dotnet jvm
# ---------------------------------------------------------------------------
set -euo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
lyric_bin="${LYRIC_BIN:-$REPO_ROOT/bootstrap/src/Lyric.Cli.Aot/bin/${BUILD_CONFIG:-Debug}/lyric}"
if [ ! -x "$lyric_bin" ]; then
  echo "::error::AOT binary not found at $lyric_bin"
  exit 1
fi
targets=("$@")
if [ ${#targets[@]} -eq 0 ]; then
  targets=(dotnet jvm native)
fi
for t in "${targets[@]}"; do
  if [ "$t" = native ] && [ ! -f "$REPO_ROOT/lyric-rt/build/lyric_rt.a" ]; then
    make -C "$REPO_ROOT/lyric-rt"
  fi
done
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# --- one package: none of the values is read -------------------------------
mkdir -p "$work/single"
cat > "$work/single/single.l" <<'EOF'
package Single

import Std.Console

func note(s: in String): Int {
  println(s)
  1
}

val first: Int = note("first")
val second = note("second")
val typed: Int = note("third")
func noteUnit(s: in String): Unit {
  println(s)
}
val unit: Unit = noteUnit("unit")
val (low, high) = (note("low"), note("high"))

func main(): Unit {
  println("main")
}
EOF
printf 'first\nsecond\nthird\nunit\nlow\nhigh\nmain\n' > "$work/single/expected.txt"

# --- several packages, and a path dependency --------------------------------
write_pkg() { # file, package, imports..., then the value names
  local file="$1" pkg="$2" imports="$3" names="$4"
  {
    printf 'package %s\n\nimport Std.Console\n' "$pkg"
    local i
    for i in $imports; do printf 'import %s\n' "$i"; done
    printf '\nfunc note(s: in String): Int {\n  println(s)\n  1\n}\n\n'
    for i in $names; do printf 'val %s: Int = note("%s")\n' "$i" "$i"; done
    printf '\npub func touch%s(): Int {\n  1\n}\n' "${pkg##*.}"
  } > "$file"
}

mkdir -p "$work/proj/dep/src" "$work/proj/app/src"
cat > "$work/proj/dep/lyric.toml" <<'EOF'
[package]
name = "ValDep"
version = "0.1.0"

[project]
name = "ValDep"
output = "single"
output_assembly = "ValDep.dll"

[project.packages]
"ValDep" = "src/dep.l"
EOF
write_pkg "$work/proj/dep/src/dep.l" ValDep "" "dep"
cat > "$work/proj/app/lyric.toml" <<'EOF'
[package]
name = "ValApp"
version = "0.1.0"

[project]
name = "ValApp"
output = "single"
output_assembly = "ValApp.dll"

[project.packages]
"ValApp" = "src/app.l"
"ValApp.Mid" = "src/mid.l"
"ValApp.Base" = "src/base.l"
"ValApp.Extra" = "src/extra.l"
"ValApp.Unimported" = "src/unimported.l"

[dependencies]
"ValDep" = { path = "../dep" }
EOF
write_pkg "$work/proj/app/src/base.l" ValApp.Base "" "base"
write_pkg "$work/proj/app/src/mid.l" ValApp.Mid "ValApp.Base" "mid1 mid2"
write_pkg "$work/proj/app/src/extra.l" ValApp.Extra "ValApp.Base" "extra"
write_pkg "$work/proj/app/src/unimported.l" ValApp.Unimported "" "unimported"
cat > "$work/proj/app/src/app.l" <<'EOF'
package ValApp

import Std.Console
import ValApp.Mid
import ValApp.Extra
import ValDep

func note(s: in String): Int {
  println(s)
  1
}

val app: Int = note("app")

func main(): Unit {
  println("main")
}
EOF
printf 'base\nmid1\nmid2\nextra\ndep\napp\nmain\n' > "$work/proj/expected.txt"

run_built() { # target, output file
  case "$1" in
    dotnet) dotnet "$2" ;;
    jvm) java -jar "$2" ;;
    native) "$2" ;;
  esac
}

ext_of() {
  case "$1" in
    dotnet) echo dll ;;
    jvm) echo jar ;;
    native) echo bin ;;
  esac
}

for target in "${targets[@]}"; do
  echo "=== --target $target: one package"
  out="$work/single/$target.$(ext_of "$target")"
  "$lyric_bin" build "$work/single/single.l" --target "$target" -o "$out" >"$work/single/$target.log" 2>&1 \
    || { cat "$work/single/$target.log"; echo "::error::the $target build failed"; exit 1; }
  run_built "$target" "$out" | diff -u "$work/single/expected.txt" -

  echo "=== --target $target: several packages"
  mkdir -p "$work/proj/out/$target"
  # A path dependency is built to its own assembly or JAR first; native compiles it from source with the program.
  if [ "$target" != native ]; then
    "$lyric_bin" build --manifest "$work/proj/dep/lyric.toml" --target "$target" >"$work/proj/dep-$target.log" 2>&1 \
      || { cat "$work/proj/dep-$target.log"; echo "::error::the $target dependency build failed"; exit 1; }
  fi
  out="$work/proj/out/$target/ValApp.$(ext_of "$target")"
  "$lyric_bin" build --manifest "$work/proj/app/lyric.toml" --target "$target" -o "$out" >"$work/proj/$target.log" 2>&1 \
    || { cat "$work/proj/$target.log"; echo "::error::the $target project build failed"; exit 1; }
  run_built "$target" "$out" | diff -u "$work/proj/expected.txt" -
done
echo "module values are initialised before main (${targets[*]}): ok"
