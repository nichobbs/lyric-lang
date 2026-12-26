#!/usr/bin/env bash
# stage-selfhosted-stdlib.sh — deploy the stdlib the toolchain links against.
#
# Post-collapse (D111) the stdlib is ONE `Lyric.Stdlib.dll` bundle carrying every
# package, so a single deployed assembly satisfies all `[Lyric.Stdlib]` references.
# The HTTP/async surface (Std.Http, Std.HttpServer, Std.Rest, Std.Task, Std.HttpHost)
# is now included in the bundle (#4030).
#
# This deploys, into each target lib dir:
#   1. Lyric.Stdlib.dll — the single full bundle (lyric.full.toml)
#   2. Lyric.Stdlib.Jvm.jar — the same packages for `--target jvm` (D1559)
#
# Usage: stage-selfhosted-stdlib.sh <lyric-binary> <lib-dir> [<lib-dir> ...]
set -euo pipefail

LYRIC_BIN="${1:?usage: stage-selfhosted-stdlib.sh <lyric-binary> <lib-dir>...}"
shift
LIB_DIRS=("$@")
if [[ ${#LIB_DIRS[@]} -eq 0 ]]; then
  echo "stage-selfhosted-stdlib: no target lib dirs given" >&2
  exit 1
fi

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MANIFEST="$REPO_ROOT/lyric-stdlib/lyric.full.toml"

# The JVM jar's kernels use JDK 21 APIs (virtual threads), and the compiler types host calls from the JDK it reads, so check
# up front instead of failing inside the second build.  JAVA_HOME wins, as it does for the compiler.
java_bin="${JAVA_HOME:+$JAVA_HOME/bin/java}"
java_bin="${java_bin:-$(command -v java || true)}"
if [[ -z "$java_bin" || ! -x "$java_bin" ]]; then
  echo "stage-selfhosted-stdlib: building Lyric.Stdlib.Jvm.jar needs a JDK 21 or later, and no java was found (JAVA_HOME='${JAVA_HOME:-}')." >&2
  exit 1
fi
java_version="$("$java_bin" -XshowSettings:properties -version 2>&1 | sed -n 's/^ *java\.specification\.version = //p' | head -1)"
if [[ ! "$java_version" =~ ^[0-9]+$ ]] || (( java_version < 21 )); then
  echo "stage-selfhosted-stdlib: building Lyric.Stdlib.Jvm.jar needs a JDK 21 or later; $java_bin is Java ${java_version:-of an unknown version}." >&2
  exit 1
fi

emit_dir="$(mktemp -d)"
trap 'rm -rf "$emit_dir"' EXIT

# Build the single full stdlib bundle.
bundle="$emit_dir/Lyric.Stdlib.dll"
if ! "$LYRIC_BIN" build --manifest "$MANIFEST" -o "$bundle" \
       --target dotnet --no-restore 2>&1; then
  echo "stage-selfhosted-stdlib: building the full stdlib bundle failed (see above)." >&2
  exit 1
fi
[[ -f "$bundle" ]] || { echo "stage-selfhosted-stdlib: bundle not produced at $bundle" >&2; exit 1; }

# Content check: mirror stage-selfhosted-compiler.sh's Lyric.Interface.<Pkg>
# resource check so a package silently dropped from lyric.full.toml (e.g. by
# an accidental deletion or a TOML parse error that skips a row) fails here
# instead of surfacing later as a runtime TypeLoadException in a consumer.
for pkg in Std.Sort Std.Xml Std.Yaml Std.JsonValue Std.Collections Std.Json; do
  # `grep -c` (not `grep -q`) reads all of `strings`' output: `grep -q` exits
  # on the first match and SIGPIPEs `strings`, which under `set -o pipefail`
  # fails the pipeline even though the resource is present.
  found="$(strings -n 8 "$bundle" | grep -cF "Lyric.Interface.$pkg" || true)"
  if [[ "$found" -eq 0 ]]; then
    echo "stage-selfhosted-stdlib: bundle is missing the Lyric.Interface.$pkg resource (dropped from lyric.full.toml?)" >&2
    exit 1
  fi
done

# The JVM library, from the same manifest.
jar="$emit_dir/Lyric.Stdlib.Jvm.jar"
if ! "$LYRIC_BIN" build --manifest "$MANIFEST" -o "$jar" --target jvm --no-restore 2>&1; then
  echo "stage-selfhosted-stdlib: building the JVM stdlib jar failed (see above)." >&2
  exit 1
fi
[[ -f "$jar" ]] || { echo "stage-selfhosted-stdlib: jar not produced at $jar" >&2; exit 1; }

# Deploy the bundle to every target lib dir.
staged=0
for dir in "${LIB_DIRS[@]}"; do
  [[ -d "$dir" ]] || continue
  cp "$bundle" "$dir/Lyric.Stdlib.dll"
  cp "$jar" "$dir/Lyric.Stdlib.Jvm.jar"
  staged=$((staged + 1))
done

if [[ "$staged" -eq 0 ]]; then
  echo "stage-selfhosted-stdlib: ERROR: none of the provided lib dirs exist; nothing was staged." >&2
  exit 1
fi

echo "stage-selfhosted-stdlib: deployed Lyric.Stdlib.dll and Lyric.Stdlib.Jvm.jar into $staged lib dir(s)"
