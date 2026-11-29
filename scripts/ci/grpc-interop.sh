#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# grpc-interop.sh — the lyric-grpc interop suite on --target dotnet.
#
#   bash scripts/ci/grpc-interop.sh [path-to-lyric]
#
# lyric-grpc is pure Lyric and has no NuGet or Maven dependency. The independent
# peers it is checked against (Grpc.Net.Client here, grpc-java on the JVM) live
# in lyric-grpc/interop with their own manifest (docs/72 slice 10, D806). This
# restores that project's NuGet packages (a `--target dotnet` restore never
# touches the Maven resolver) and runs its tests. The JVM half runs from
# jvm-ecosystem-suites.sh, which restores grpc-java through
# manifest-jvm-maven-test.sh.
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"

lyric_bin="${1:-bootstrap/src/Lyric.Cli.Aot/bin/${BUILD_CONFIG:-Debug}/lyric}"
if [ ! -x "$lyric_bin" ]; then
  echo "::error::lyric binary not found at $lyric_bin" >&2
  exit 1
fi

manifest="lyric-grpc/interop/lyric.toml"
if ! "$lyric_bin" restore --target dotnet --manifest "$manifest"; then
  echo "::error::failed to restore the lyric-grpc interop NuGet dependencies" >&2
  exit 1
fi
exec "$lyric_bin" test --manifest "$manifest"
