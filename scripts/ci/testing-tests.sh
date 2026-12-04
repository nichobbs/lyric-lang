#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# testing-tests.sh: the `testing` entry of ci.yml's ecosystem-tests matrix
# (ci.yml is at its size ceiling, scripts/ci/check-workflow-size.sh).
#
# lyric-conformance runs each interface's conformance suite against its
# in-tree backend; lyric-testing runs the mocks' own tests and the same suites
# against the mocks (docs/decisions/D604). Both manifests build their
# workspace dependencies themselves. Both run on dotnet and the JVM (D609);
# the JVM run restores the Maven dependencies of lyric-db and lyric-mail
# first and needs Java 21+ on PATH.
#
# lyric-testing also runs the Db conformance suite against SQLite
# (Testing.Conformance.Db), so its dotnet run restores the NuGet drivers
# declared in its manifest and points the loader at the SQLite native asset in
# the NuGet cache (the bundler does not deploy it yet, #5573; same as the `db`
# entry of ci.yml).
# Usage: LYRIC_CLI_PATH=<lyric> bash scripts/ci/testing-tests.sh
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
: "${LYRIC_CLI_PATH:?LYRIC_CLI_PATH must name the lyric binary}"

"$LYRIC_CLI_PATH" test --manifest lyric-conformance/lyric.toml

"$LYRIC_CLI_PATH" restore --manifest lyric-testing/lyric.toml
# `|| true` on the whole substitution: an unreadable directory or the SIGPIPE
# from `head` must not abort the step under `set -e`/`pipefail` (#5602); an
# empty result leaves the loader on its normal probe path.
sqlite_native="$( { find "$HOME/.nuget/packages/sqlitepclraw.lib.e_sqlite3" -path '*linux-x64/native*' -name '*.so' 2>/dev/null || true; } | head -1 | { xargs -r dirname || true; } )"
LD_LIBRARY_PATH="${sqlite_native}${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" \
  "$LYRIC_CLI_PATH" test --manifest lyric-testing/lyric.toml

bash scripts/ci/manifest-jvm-maven-test.sh lyric-conformance/lyric.toml --target jvm
bash scripts/ci/manifest-jvm-maven-test.sh lyric-testing/lyric.toml --target jvm
