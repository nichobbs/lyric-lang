#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# tir-impl-inherits-e2e.sh - an `impl` of an interface declared in another package asserts the
# clauses that interface's `requires:` and `ensures:` carry, on the JVM and on dotnet with and without its TIR
# path (docs/70 phase 5b, D1170).  The interface's package is built first and its interface (format 9)
# carries the clauses; the impl member, with differently named parameters, is lowered from TIR and
# must assert them, and must not be refused for lack of them.
#
# Usage: LYRIC_BIN=<lyric> bash scripts/ci/tir-impl-inherits-e2e.sh
# ---------------------------------------------------------------------------
set -uo pipefail
unset LYRIC_JVM_TIR_CENSUS_FILE LYRIC_JVM_TIR_REPORT LYRIC_JVM_VIA_TIR_TRACE

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
lyric_bin="${LYRIC_BIN:-./bin/lyric}"
lyric_bin="$(cd "$(dirname "$lyric_bin")" && pwd)/$(basename "$lyric_bin")"
work="$(mktemp -d "${TMPDIR:-/tmp}/tir-impl-inherits.XXXXXX")"
trap 'rm -rf "$work"' EXIT
export NuGetAudit=false
fail=0

# case|result: "ok:<exit code>" is the value of main; "panic" is a contract violation naming the clause.
cases=("run(Doubler(n = 1), 2)|ok:4" "run(Doubler(n = 1), 0)|panic:requires by > 0" "run(Faulty(n = 1), 3)|panic:ensures result >= 0" "runSink(Plain(n = 1), 2)|ok:6" "runSink(Plain(n = 1), 0)|panic:requires v > 0")
for c in "${cases[@]}"; do
  expr="${c%%|*}"
  want="${c##*|}"
  rm -rf "$work/p"
  cp -r scripts/ci/tir-impl-inherits-project "$work/p"
  sed -i "s|CASE|$expr|" "$work/p/app/app.l"
  for path in tir; do
    flag="--via-tir"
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

# The same project on native: the member asserts the clauses its interface carries (#9043: a method written without `self`).
for c in "${cases[@]}"; do
  expr="${c%%|*}"
  want="${c##*|}"
  rm -rf "$work/p"
  cp -r scripts/ci/tir-impl-inherits-project "$work/p"
  sed -i "s|CASE|$expr|" "$work/p/app/app.l"
  if ! (cd "$work/p" && "$lyric_bin" build --manifest lyric.toml --target native -o "$work/nat" >"$work/nat.build" 2>&1); then
    echo "FAIL ($expr) [native]: the build failed"; tail -5 "$work/nat.build"; fail=1; continue
  fi
  "$work/nat" >"$work/nat.out" 2>"$work/nat.err"
  code=$?
  case "$want" in
    ok:*) [ "$code" = "${want#ok:}" ] || { echo "FAIL ($expr) [native]: exit $code, want ${want#ok:}"; fail=1; } ;;
    panic:*)
      if [ "$code" = 0 ] || ! grep -qF -- "${want#panic:}" "$work/nat.err" "$work/nat.out"; then
        echo "FAIL ($expr) [native]: exit $code, want a violation of '${want#panic:}'"; head -3 "$work/nat.err"; fail=1
      fi ;;
  esac
  [ "$fail" = 0 ] && echo "ok   $expr -> $want [native]"
done

# The interface of a restored dependency (built on its own, consumed through [dependencies]): the same clause is asserted, JVM and native.
for target in jvm native; do
  rm -rf "$work/r"
  cp -r scripts/ci/tir-impl-inherits-restored "$work/r"
  if ! (cd "$work/r/lib" && "$lyric_bin" build --target "$target" >"$work/rlib.build" 2>&1) && [ "$target" = jvm ]; then
    echo "FAIL [restored $target]: the library build failed"; tail -5 "$work/rlib.build"; fail=1; continue
  fi
  if ! (cd "$work/r/app" && "$lyric_bin" build --target "$target" -o "$work/rapp.$target" >"$work/rapp.build" 2>&1); then
    echo "FAIL [restored $target]: the app build failed"; tail -5 "$work/rapp.build"; fail=1; continue
  fi
  if [ "$target" = jvm ]; then java -jar "$work/rapp.jvm" >"$work/rapp.out" 2>"$work/rapp.err"; else "$work/rapp.native" >"$work/rapp.out" 2>"$work/rapp.err"; fi
  code=$?
  if [ "$code" = 0 ] || [ "$(head -1 "$work/rapp.out")" != 6 ] || ! grep -qF 'requires positive(v)' "$work/rapp.err"; then
    echo "FAIL [restored $target]: exit $code, want 6 then a violation of 'requires positive(v)'"; cat "$work/rapp.out"; head -3 "$work/rapp.err"; fail=1
  else
    echo "ok   restored interface -> 6, then panic:requires positive(v) [$target]"
  fi
done
exit $fail
