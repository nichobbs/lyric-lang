#!/usr/bin/env bash
# tool-pack-e2e.sh: pack the `lyric` NuGet global tool the way publish.yml does and check what a user gets (D1559):
#   - the compiled JVM standard library is in the package, beside lyric.dll;
#   - the installed tool, with no stdlib source reachable, builds and runs a `--target jvm` program;
#   - packing without the jar fails instead of leaving it out.
#
# Usage: bash scripts/ci/tool-pack-e2e.sh   (LYRIC_BIN: a built `lyric` whose directory holds the stage DLLs and the jar)
set -euo pipefail

BUILD_CONFIG="${BUILD_CONFIG:-Debug}"
lyric_bin="${LYRIC_BIN:-bootstrap/src/Lyric.Cli.Aot/bin/${BUILD_CONFIG}/lyric}"
[ -x "$lyric_bin" ] || { echo "::error::lyric binary not found at $lyric_bin" >&2; exit 1; }
lyric_dir="$(cd "$(dirname "$lyric_bin")" && pwd)"
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
[ -f "$lyric_dir/Lyric.Stdlib.Jvm.jar" ] || { echo "::error::no Lyric.Stdlib.Jvm.jar beside $lyric_bin" >&2; exit 1; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
stage="$work/stage"
mkdir -p "$stage"
cp "$lyric_dir"/Lyric.*.dll "$lyric_dir/Lyric.Stdlib.Jvm.jar" "$stage/"

# Packed from bootstrap/, where global.json pins the SDK; a private artifacts path keeps the binary under test untouched.
pack() {
  (cd "$repo/bootstrap" && dotnet pack src/Lyric.Cli.Aot/Lyric.Cli.Aot.csproj \
    --configuration Release --artifacts-path "$work/artifacts" --output "$work/nupkgs" \
    -p:Version=0.0.0-e2e -p:PackageVersion=0.0.0-e2e -p:PackAsTool=true -p:ToolCommandName=lyric \
    -p:PackageId=lyric -p:IsPackable=true -p:PublishAot=false -p:StageDir="$stage")
}

if ! pack >"$work/pack.log" 2>&1; then
  echo "::error::tool-pack: dotnet pack failed" >&2
  cat "$work/pack.log" >&2
  exit 1
fi
nupkg="$work/nupkgs/lyric.0.0.0-e2e.nupkg"
entries="$(unzip -Z1 "$nupkg")"
for want in lyric.dll Lyric.Stdlib.dll Lyric.Stdlib.Jvm.jar; do
  if ! grep -qE "^tools/[^/]+/any/${want//./\\.}\$" <<<"$entries"; then
    echo "::error::tool-pack: $want is not in the package beside lyric.dll" >&2
    grep -E 'Stdlib|lyric\.dll' <<<"$entries" >&2 || true
    exit 1
  fi
done
echo "ok: package contents"

dotnet tool install --tool-path "$work/tool" --add-source "$work/nupkgs" lyric --version 0.0.0-e2e >"$work/install.log" 2>&1 || {
  echo "::error::tool-pack: installing the packed tool failed" >&2
  cat "$work/install.log" >&2
  exit 1
}
mkdir -p "$work/app"
cat > "$work/app/hello.l" <<'LYR'
package Hello
import Std.Core
func main(): Int {
  val none: Option[Int] = None
  println(unwrapOr(none, 42))
  0
}
LYR
(cd "$work/app" && unset LYRIC_STD_PATH && "$work/tool/lyric" build --target jvm hello.l -o hello.jar) >"$work/build.log" 2>&1 || {
  echo "::error::tool-pack: the installed tool could not build for the JVM" >&2
  cat "$work/build.log" >&2
  exit 1
}
got="$(cd "$work/app" && java -jar hello.jar)"
[ "$got" = "42" ] || { echo "::error::tool-pack: expected '42' from the JVM build, got '$got'" >&2; exit 1; }
echo "ok: installed tool builds for the JVM"

# The jar gone, the pack must fail and say why.
rm "$stage/Lyric.Stdlib.Jvm.jar"
rm -rf "$work/nupkgs" "$work/artifacts"
if pack >"$work/pack-nojar.log" 2>&1; then
  echo "::error::tool-pack: packing succeeded without Lyric.Stdlib.Jvm.jar" >&2
  exit 1
fi
if ! grep -q "Cannot pack the lyric tool" "$work/pack-nojar.log"; then
  echo "::error::tool-pack: packing without the jar failed for another reason" >&2
  cat "$work/pack-nojar.log" >&2
  exit 1
fi
echo "ok: pack refuses a missing jar"
