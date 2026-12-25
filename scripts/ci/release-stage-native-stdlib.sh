#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# release-stage-native-stdlib.sh: stage lib/native-std/ into a release archive's directory (docs/76 §7).
#
#   VERSION=<x.y.z> bash scripts/ci/release-stage-native-stdlib.sh <rid> <archive-dir>
#
# The set is built by the archive's own compiler.  The linux-arm64 archive is cross-built on an x86-64 runner that
# cannot run it, so a linux-x64 compiler of the same sources and version is published for the purpose.
# ---------------------------------------------------------------------------
set -euo pipefail

rid="${1:?usage: release-stage-native-stdlib.sh <rid> <archive-dir>}"
out="${2:?usage: release-stage-native-stdlib.sh <rid> <archive-dir>}"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
out="$(cd "$out" && pwd)"
lyric="$out/lyric"

# The oldest macOS each archive's objects link on without a warning.
case "$rid" in
  linux-x64)   triple=x86_64-unknown-linux-gnu ;;
  linux-arm64) triple=aarch64-unknown-linux-gnu ;;
  osx-arm64)   triple=arm64-apple-macosx11.0.0 ;;
  osx-x64)     triple=x86_64-apple-macosx10.15.0 ;;
  win-x64)     triple=x86_64-pc-windows-msvc; lyric="$out/lyric.exe" ;;
  *) echo "::error::no prebuilt native stdlib triple for '$rid'"; exit 1 ;;
esac

if [ "$rid" = linux-arm64 ]; then
  : "${VERSION:?set VERSION to the release version}"
  host="$(mktemp -d)/host-lyric"
  (
    # The same id as the archive's own compiler (publish.yml), which the set's records must name.
    export LYRIC_BUILD_ID="$(git -C "$REPO_ROOT" rev-parse HEAD)"
    cd "$REPO_ROOT/bootstrap"
    dotnet publish src/Lyric.Cli.Aot/Lyric.Cli.Aot.csproj \
      --configuration Release --runtime linux-x64 --self-contained true \
      -p:PublishSingleFile=true -p:Version="$VERSION" \
      -p:StageDir="$REPO_ROOT/.bootstrap/stage2/lib" --output "$host"
  )
  # The compiler finds its own stdlib DLLs in lib/ beside it.
  mkdir -p "$host/lib"
  cp "$out"/lib/Lyric.Stdlib* "$host/lib/"
  lyric="$host/lyric"
fi

LYRIC_STD_PATH="$REPO_ROOT/lyric-stdlib/std" \
  bash "$REPO_ROOT/scripts/stage-native-stdlib.sh" "$lyric" "$out/lib" "$triple"
du -sh "$out/lib/native-std"
