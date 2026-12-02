#!/usr/bin/env bash
# Fills ~/.m2/repository with everything CI's JVM jobs resolve from Maven
# Central, so the `maven-warm` job can store one complete cache (D1011).
#
#   warm-maven-cache.sh <lyric-binary>
#
# It builds and tests the resolver (the plugins and test dependencies of
# resolver/pom.xml), then runs `lyric restore --target jvm` for every tracked
# manifest with a `[maven]` table, the same restore the jobs run.  A failure of
# either step fails the script: a half-warm cache is never stored (actions/cache
# stores only after a successful job).
set -euo pipefail

cd "$(dirname "$0")/../.."
lyric="${1:?usage: warm-maven-cache.sh <lyric-binary>}"
lyric="$(cd "$(dirname "$lyric")" && pwd)/$(basename "$lyric")"

bash scripts/ci/build-maven-resolver.sh
mvn -B -q -f resolver/pom.xml test
export LYRIC_MAVEN_RESOLVER="$PWD/resolver/target/lyric-resolver.jar"

manifests=()
while IFS= read -r manifest; do
  manifests+=("$manifest")
done < <(bash scripts/ci/maven-manifests.sh)
if [[ ${#manifests[@]} -eq 0 ]]; then
  echo "warm-maven-cache: no manifest has a [maven] table" >&2
  exit 1
fi

for manifest in "${manifests[@]}"; do
  echo "warm-maven-cache: restoring $manifest"
  "$lyric" restore --manifest "$manifest" --target jvm
done
echo "warm-maven-cache: ${#manifests[@]} manifest(s) restored: ${manifests[*]}"
