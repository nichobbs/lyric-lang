#!/usr/bin/env bash
# The .NET version is chosen in bootstrap/global.json. Two other places must
# agree with it and cannot read it: the framework the compiler targets for
# emitted programs (lyric-compiler/lyric/dotnet_target.l) and the ILCompiler
# package of the entry point (Lyric.Cli.Aot.csproj), plus its System.Text.Json version. Fail when either names a
# different .NET major version.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
global_json="$root/bootstrap/global.json"
target_l="$root/lyric-compiler/lyric/dotnet_target.l"
csproj="$root/bootstrap/src/Lyric.Cli.Aot/Lyric.Cli.Aot.csproj"

pinned="$(sed -n 's/.*"version"[^0-9]*\([0-9][0-9]*\)\..*/\1/p' "$global_json" | head -1)"
emitted="$(awk '/^pub func dotnetMajor\(\)/{f=1; next} f && /^[[:space:]]*[0-9]+[[:space:]]*$/{gsub(/[[:space:]]/, ""); print; exit}' "$target_l")"
ilc="$(sed -n 's/.*Include="Microsoft\.DotNet\.ILCompiler" Version="\([0-9][0-9]*\)\..*/\1/p' "$csproj" | head -1)"
stj="$(sed -n 's/.*<SystemTextJsonVersion>\([0-9][0-9]*\)\..*/\1/p' "$csproj" | head -1)"

rc=0
if [ -z "$pinned" ]; then
  echo "::error file=bootstrap/global.json::no SDK version found"
  exit 1
fi
if [ "$emitted" != "$pinned" ]; then
  echo "::error file=lyric-compiler/lyric/dotnet_target.l::dotnetMajor() is '${emitted}' but bootstrap/global.json pins .NET ${pinned}"
  rc=1
fi
if [ "$ilc" != "$pinned" ]; then
  echo "::error file=bootstrap/src/Lyric.Cli.Aot/Lyric.Cli.Aot.csproj::Microsoft.DotNet.ILCompiler is version '${ilc}.x' but bootstrap/global.json pins .NET ${pinned}"
  rc=1
fi
if [ "$stj" != "$pinned" ]; then
  echo "::error file=bootstrap/src/Lyric.Cli.Aot/Lyric.Cli.Aot.csproj::SystemTextJsonVersion is '${stj}.x' but bootstrap/global.json pins .NET ${pinned}"
  rc=1
fi
# dotnet reads global.json from the working directory, not from the project it is given, so a build or publish of the bootstrap project
# started at the repository root runs under the newest SDK installed on the machine (a CI runner image ships one), not the pinned one:
# its AOT targets then disagree with the pinned ILCompiler.  Every such command must run from bootstrap/.
rooted="$(cd "$root" && grep -nE '(^|[^-[:alnum:]_])dotnet +(build|publish|restore|test|pack|msbuild|run) +("?\$\{?[A-Z_]*PROJ[A-Z_]*\}?"?|"?bootstrap/)' Makefile scripts/*.sh scripts/ci/*.sh | grep -v 'cd .*bootstrap\|cd "\$COMPILER_DIR"' | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' || true)"
# The workflows start every step at the repository root unless the step names a working directory, so a step that builds or publishes the
# bootstrap project by its path from the root is the same mistake.
workflow_rooted="$(cd "$root" && grep -nE 'dotnet +(build|publish|restore|test|pack|msbuild|run) +.*bootstrap/' .github/workflows/*.yml .github/actions/*/action.yml 2>/dev/null | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' || true)"
if [ -n "$workflow_rooted" ]; then
  echo "::error::a workflow step builds or publishes the bootstrap project from the repository root; set working-directory: bootstrap (or cd bootstrap) and drop the bootstrap/ prefix:"
  echo "$workflow_rooted"
  rc=1
fi
if [ -n "$rooted" ]; then
  echo "::error::dotnet build/publish of the bootstrap project outside bootstrap/ would not read bootstrap/global.json (run it from bootstrap/):"
  echo "$rooted"
  rc=1
fi
[ "$rc" -eq 0 ] && echo "check-dotnet-version: .NET ${pinned} in global.json, dotnet_target.l, the ILCompiler reference and SystemTextJsonVersion"
exit "$rc"
