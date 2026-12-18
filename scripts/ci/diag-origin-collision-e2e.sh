#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# diag-origin-collision-e2e.sh — an error in one package is not reported as
# generated code of another package whose generated span has the same key
# (#9271).
#
#   LYRIC_BIN=<lyric> bash scripts/ci/diag-origin-collision-e2e.sh [target...]
#
# `Demo.Alpha` derives (`@generate(Json)`), which records generated spans; the
# `q` in `Demo.Beta` has the byte offset (167) of one of them.  Its error must
# be reported at Beta's own line and column, with no "generated" suffix.
# Default targets: dotnet jvm native.
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
BUILD_CONFIG="${BUILD_CONFIG:-Debug}"
lyric_bin="${LYRIC_BIN:-$REPO_ROOT/bootstrap/src/Lyric.Cli.Aot/bin/${BUILD_CONFIG}/lyric}"
if [ ! -x "$lyric_bin" ]; then
  echo "::error::AOT binary not found at $lyric_bin; cannot run diag-origin-collision e2e" >&2
  exit 1
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/src"
cat > "$work/lyric.toml" <<'TOML'
[package]
name = "Reloc"
version = "0.1.0"

[project]
name = "Reloc"
output = "single"
output_assembly = "r.dll"

[project.packages]
"Demo" = "src/main.l"
"Demo.Alpha" = "src/alpha.l"
"Demo.Beta" = "src/beta.l"
TOML
cat > "$work/src/alpha.l" <<'LYR'
package Demo.Alpha

@generate(Json)
pub record Decision {
  pub status: String
  pub note: String
}
LYR
cat > "$work/src/main.l" <<'LYR'
package Demo
import Std.Core
func main(): Unit { println("x") }
LYR
{
  echo "package Demo.Beta"
  printf '//%*s\n' 100 ''
  printf 'import Std.Core\n\npub func f(): Int {\n  return q\n}\n'
} > "$work/src/beta.l"

targets=("$@")
if [[ ${#targets[@]} -eq 0 ]]; then
  targets=(dotnet jvm native)
fi
fail=0
for target in "${targets[@]}"; do
  out="$("$lyric_bin" build --manifest "$work/lyric.toml" --target "$target" 2>&1 || true)"
  if grep -q "beta.l: error\[T0020\] 6:10: unknown name 'q'" <<< "$out" && ! grep -q "generated for this declaration" <<< "$out"; then
    echo "PASS: $target"
  else
    echo "::error::--target $target did not report beta.l 6:10 plainly:" >&2
    printf '%s\n' "$out" >&2
    fail=1
  fi
done
exit $fail
