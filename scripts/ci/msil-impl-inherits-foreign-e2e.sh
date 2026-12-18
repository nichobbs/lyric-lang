#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# msil-impl-inherits-foreign-e2e.sh - an `impl` in one package of an interface declared in another package, whose method
# (written without `self`) has a `requires:` that calls a bare `@pure` function of the interface's package, on dotnet
# (#9043, docs/70 phase 4c, D1510): the package of the impl builds, and the inherited clause is asserted.  Both forms of
# the dependency: the interface's package built to a DLL and restored, and a sibling package of the same project.
#
# Usage: LYRIC_BIN=<lyric> bash scripts/ci/msil-impl-inherits-foreign-e2e.sh
# ---------------------------------------------------------------------------
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
lyric_bin="${LYRIC_BIN:-./bin/lyric}"
lyric_bin="$(cd "$(dirname "$lyric_bin")" && pwd)/$(basename "$lyric_bin")"
work="$(mktemp -d "${TMPDIR:-/tmp}/msil-impl-inherits-foreign.XXXXXX")"
trap 'rm -rf "$work"' EXIT
export NuGetAudit=false
fail=0

# idb: the id of the second message; an empty one violates `allHaveIds`.
for form in restored sibling; do
  for idb in b ""; do
    rm -rf "$work/p"
    cp -r scripts/ci/msil-impl-inherits-foreign "$work/p"
    if [ "$form" = restored ]; then
      app=app/src/i.l
      manifest=app/lyric.toml
      rm -rf "$work/p/sib"
      if ! "$lyric_bin" build --manifest "$work/p/lib/lyric.toml" --target dotnet >"$work/lib.log" 2>&1; then
        echo "FAIL ($form): the interface's package does not build"; tail -5 "$work/lib.log"; fail=1; continue 2
      fi
    else
      app=sib/src/i.l
      manifest=sib/lyric.toml
    fi
    sed -i "s|__IDB__|$idb|" "$work/p/$app"
    out="$("$lyric_bin" run --manifest "$work/p/$manifest" --target dotnet 2>&1)"
    code=$?
    if [ -n "$idb" ]; then
      if [ "$code" != 0 ] || [ "$(printf '%s\n' "$out" | grep -v 'warning' | tail -n 1)" != "2" ]; then
        echo "FAIL ($form, ids ok): want 2, exit 0; got exit $code:"; printf '%s\n' "$out" | tail -5; fail=1
      else
        echo "ok   $form, ids ok -> 2"
      fi
    else
      if [ "$code" = 0 ] || ! printf '%s\n' "$out" | grep -qF "allHaveIds"; then
        echo "FAIL ($form, empty id): want a violation of requires: allHaveIds(ms); got exit $code:"; printf '%s\n' "$out" | tail -5; fail=1
      else
        echo "ok   $form, empty id -> a violation of requires: allHaveIds(ms)"
      fi
    fi
  done
done
exit $fail
