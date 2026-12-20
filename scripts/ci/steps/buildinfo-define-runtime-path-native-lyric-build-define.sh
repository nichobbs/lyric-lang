#!/usr/bin/env bash
# Moved verbatim from the ci.yml step "BuildInfo --define runtime path (native lyric build --define)" (it ran under `bash -e`).
set -e
set -euo pipefail
if [ ! -d .bootstrap/stage1 ] || [ ! -f .bootstrap/stage1/Lyric.Lyric.Cli.dll ]; then
  echo "::error::stage 1 bundle missing; skipping BuildInfo --define runtime test"
  exit 1
fi
lyric_bin="bootstrap/src/Lyric.Cli.Aot/bin/${BUILD_CONFIG}/lyric"
if [ ! -x "$lyric_bin" ]; then
  echo "::error::AOT binary not found at $lyric_bin; skipping BuildInfo --define runtime test"
  exit 1
fi
work="$(mktemp -d)"
fixture="$work/bi_define_fixture.l"
cat > "$fixture" <<'LYR'
package BiDefineFixture

import Std.Console
import Std.BuildInfo

func fmtOpt(o: in Option[String]): String {
  match o {
    case Some(s) -> s
    case None -> "<none>"
  }
}

func main(): Int {
  val bi = buildInfo()
  println("V=" + bi.version)
  println("P=" + bi.profile)
  println("G=" + fmtOpt(bi.gitHash))
  0
}
LYR
out="$work/bi_define_fixture.dll"
"$lyric_bin" build --define version=7.7.7 --define build_profile=release --define git_hash=abcdef "$fixture" -o "$out" --force
result="$(dotnet "$out")"
echo "$result"
grep -qx "V=7.7.7" <<< "$result"  || { echo "::error::version define not injected into BuildInfo"; exit 1; }
grep -qx "P=release" <<< "$result" || { echo "::error::build_profile define not injected into BuildInfo"; exit 1; }
grep -qx "G=abcdef" <<< "$result" || { echo "::error::git_hash define not wrapped into BuildInfo.gitHash"; exit 1; }
echo "BuildInfo --define runtime path OK (V=7.7.7 P=release G=abcdef)" >> "$GITHUB_STEP_SUMMARY"
