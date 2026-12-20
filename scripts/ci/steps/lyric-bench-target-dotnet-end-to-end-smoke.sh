#!/usr/bin/env bash
# Moved verbatim from the ci.yml step "lyric bench --target dotnet end-to-end smoke" (it ran under `bash -e`).
set -e
set -euo pipefail
lyric_bin="bootstrap/src/Lyric.Cli.Aot/bin/${BUILD_CONFIG}/lyric"
if [ ! -x "$lyric_bin" ]; then
  echo "::error::AOT binary not found at $lyric_bin; skipping lyric bench smoke"
  exit 1
fi
work="$(mktemp -d)"
cat > "$work/benchsmoke.l" <<'LYR'
@bench_module
package BenchSmoke

import Std.Core

@bench
func addLoop(): Unit {
  var acc = 0
  var i = 0
  while i < 100 {
    acc = acc + i
    i = i + 1
  }
  ()
}
LYR
out="$("$lyric_bin" bench --target dotnet --runs 3 --warmup 1 "$work/benchsmoke.l")"
echo "lyric bench --target dotnet output:"
echo "$out"
# A herestring (not a pipe) avoids a SIGPIPE/pipefail race: `grep -q`
# exits as soon as it matches the first line, and with a live pipe
# that can kill the upstream `printf` before it finishes writing —
# `pipefail` then reports the whole pipeline as failed even though
# grep found the match.
if ! grep -q "1 benchmark(s)" <<< "$out"; then
  echo "::error::lyric bench --target dotnet did not report its benchmark count"
  exit 1
fi
