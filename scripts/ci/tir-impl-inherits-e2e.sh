#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# tir-impl-inherits-e2e.sh - an `impl` of an interface declared in another package asserts the
# clauses that interface's `requires:` and `ensures:` carry, on the JVM with and without the TIR path
# (docs/70 phase 5b, D1170).  The interface's package is built first and its interface (format 9)
# carries the clauses; the impl member, with differently named parameters, is lowered from TIR and
# must assert them exactly as the AST path does, and must not stay on the AST path for lack of them.
#
# Usage: LYRIC_BIN=<lyric> bash scripts/ci/tir-impl-inherits-e2e.sh
# ---------------------------------------------------------------------------
set -uo pipefail
unset LYRIC_JVM_TIR_CENSUS_FILE LYRIC_JVM_VIA_TIR LYRIC_JVM_VIA_TIR_TRACE

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
lyric_bin="${LYRIC_BIN:-./bin/lyric}"
lyric_bin="$(cd "$(dirname "$lyric_bin")" && pwd)/$(basename "$lyric_bin")"
work="$(mktemp -d "${TMPDIR:-/tmp}/tir-impl-inherits.XXXXXX")"
trap 'rm -rf "$work"' EXIT
export NuGetAudit=false
fail=0

# case|result: "ok:<exit code>" is the value of main; "panic" is a contract violation naming the clause.
cases=("run(Doubler(n = 1), 2)|ok:4" "run(Doubler(n = 1), 0)|panic:requires by > 0" "run(Faulty(n = 1), 3)|panic:ensures result >= 0")
for c in "${cases[@]}"; do
  expr="${c%%|*}"
  want="${c##*|}"
  rm -rf "$work/p"
  cp -r scripts/ci/tir-impl-inherits-project "$work/p"
  sed -i "s|CASE|$expr|" "$work/p/app/app.l"
  for path in ast tir; do
    flag="--no-via-tir"
    [ "$path" = tir ] && flag="--via-tir"
    if ! (cd "$work/p" && "$lyric_bin" build --manifest lyric.toml --target jvm $flag -o "$work/$path.jar" >"$work/$path.build" 2>"$work/$path.census"); then
      echo "FAIL ($expr) [$path]: the build failed"; cat "$work/$path.build" "$work/$path.census" | tail -5; fail=1; continue 2
    fi
    java -jar "$work/$path.jar" >"$work/$path.out" 2>"$work/$path.err"
    code=$?
    case "$want" in
      ok:*) [ "$code" = "${want#ok:}" ] || { echo "FAIL ($expr) [$path]: exit $code, want ${want#ok:}"; fail=1; } ;;
      panic:*)
        if [ "$code" = 0 ] || ! grep -qF -- "${want#panic:}" "$work/$path.err"; then
          echo "FAIL ($expr) [$path]: exit $code, want a violation of '${want#panic:}'"; cat "$work/$path.err" | head -3; fail=1
        fi ;;
    esac
  done
  # The impl members are lowered from TIR, not left on the AST path for their inherited clauses.
  if ! grep -qE "^jvm via-TIR: ([0-9]+) of \1 functions lowered from TIR" "$work/tir.census"; then
    echo "FAIL ($expr): a function of the app package stayed on the AST path"; head -5 "$work/tir.census"; fail=1
  fi
  [ "$fail" = 0 ] && echo "ok   $expr -> $want"
done

# The same project on dotnet, with the TIR path (LYRIC_MSIL_VIA_TIR=1) and without: the clauses are asserted
# on the impl members and the messages agree.
for c in "${cases[@]}"; do
  expr="${c%%|*}"
  want="${c##*|}"
  rm -rf "$work/p"
  cp -r scripts/ci/tir-impl-inherits-project "$work/p"
  sed -i "s|CASE|$expr|" "$work/p/app/app.l"
  for path in ast tir; do
    if [ "$path" = tir ]; then export LYRIC_MSIL_VIA_TIR=1; else unset LYRIC_MSIL_VIA_TIR; fi
    if ! (cd "$work/p" && "$lyric_bin" build --manifest lyric.toml --target dotnet -o "$work/d$path/ImplInherits.dll" >"$work/d$path.build" 2>&1); then
      echo "FAIL ($expr) [dotnet $path]: the build failed"; tail -5 "$work/d$path.build"; fail=1; continue 2
    fi
    dotnet "$work/d$path/ImplInherits.dll" >"$work/d$path.out" 2>"$work/d$path.err"
    code=$?
    case "$want" in
      ok:*) [ "$code" = "${want#ok:}" ] || { echo "FAIL ($expr) [dotnet $path]: exit $code, want ${want#ok:}"; fail=1; } ;;
      panic:*)
        if [ "$code" = 0 ] || ! grep -qF -- "${want#panic:}" "$work/d$path.err" "$work/d$path.out"; then
          echo "FAIL ($expr) [dotnet $path]: exit $code, want a violation of '${want#panic:}'"; head -3 "$work/d$path.err"; fail=1
        fi ;;
    esac
  done
  unset LYRIC_MSIL_VIA_TIR
  [ "$fail" = 0 ] && echo "ok   $expr -> $want [dotnet]"
done
exit $fail
