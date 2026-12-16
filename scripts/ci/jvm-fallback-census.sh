#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# jvm-fallback-census.sh - aggregate the JVM TIR census over every `--target jvm`
# build a CI job (or a local run) performed (docs/70 phase 4b, D1122).
#
# Set `LYRIC_JVM_TIR_REPORT=1` and `LYRIC_JVM_TIR_CENSUS_FILE=<path>` for the whole job:
# every build then writes its census to `<path>.<millis>.<tag>` as `<label><TAB><line>`
# (the label is the file the build compiled; the per-function trace is on too).  This
# script reads those files and prints, most frequent first, the
# distinct reasons a function stayed on the AST path, once for the program's own
# functions and once for the bundled packages (each package counted once however
# many programs bundle it), with the totals and the functions behind each reason.
#
# Usage: scripts/ci/jvm-fallback-census.sh <census-path> [--strict]
#   Each build writes `<census-path>.<millis>.<tag>` (concurrent builds never share a file); the script reads every
#   such file, and `<census-path>` itself when a single merged file exists.
#   --strict  exit 1 when any function stayed on the AST path (D1124).
# The report is also written to $GITHUB_STEP_SUMMARY and, when
# $JVM_FALLBACK_CENSUS_OUT is set, to that file (the CI artefact).
# ---------------------------------------------------------------------------
set -uo pipefail

path="${1:-}"
strict="${2:-}"
if [ -z "$path" ]; then
  echo "usage: jvm-fallback-census.sh <census-path> [--strict]" >&2
  exit 2
fi
file="$(mktemp "${TMPDIR:-/tmp}/jvm-census-all.XXXXXX")"
shopt -s nullglob
for f in "$path" "$path".*; do
  [ -f "$f" ] && cat "$f" >> "$file"
done
if [ ! -s "$file" ]; then
  rm -f "$file"
  echo "jvm-fallback-census: no census recorded under $path (no --target jvm build ran with LYRIC_JVM_TIR_CENSUS_FILE set)" >&2
  exit 0
fi

out="$(mktemp "${TMPDIR:-/tmp}/jvm-census.XXXXXX")"
trap 'rm -f "$out" "$file"' EXIT

norm() { sed -E 's/#-?[0-9]+/#N/g'; }

# The reason with its type, symbol and package names dropped: the family the reason belongs to, for the summary table.
family() {
  sed -E \
    -e 's/ of type .*$/ of type <T>/' \
    -e 's/^(a call of a function the code generator does not know): .*$/\1/' \
    -e 's/^(a call of a generic function): .*$/\1/' \
    -e 's/^(a global read of) .* (which is not a val of the unit)$/\1 <fn or val> \2/' \
    -e 's/^(a construction of) .*(, which has no layout)$/\1 <T>\2/' \
    -e 's/^(a for loop over) .*$/\1 <T>/' \
    -e 's/^(a pattern over a field of) .*$/\1 <T>/' \
    -e 's/^(a receiver of class) .*$/\1 <C>/' \
    -e 's/^(toString of|an operator on|an argument of|a receiver of|a field value of|a collection element of|a binding of|an operator on) .*$/\1 <T>/' \
    -e 's/^(a literal of type|a result of type|a local of type|a parameter of type) .*$/\1 <T>/' \
    -e 's/^(an interface method with the key) .*$/\1 <K>/' \
    -e 's/^(its descriptor differs from the AST lowering.s) \(.*$/\1/' \
    -e 's/^(a call through a generic interface).*$/\1/'
}

{
  # The user programs' own functions: `  fallback: <reason> x <n>`, with the
  # `    fallback fn <name>: <reason>` trace lines naming them.
  user_lowered="$(cut -f2- "$file" | grep -E '^jvm via-TIR: ' \
    | sed -E 's/^jvm via-TIR: ([0-9]+) of ([0-9]+) .*/\1 \2/' \
    | awk '{a += $1; b += $2} END {print a + 0 " of " b + 0}')"
  echo "## JVM TIR fallbacks: programs ($user_lowered functions lowered from TIR)"
  user="$(cut -f2- "$file" | grep -E '^  fallback: ' | norm \
    | awk '{ n = $NF; sub(/ x [0-9]+$/, ""); c[$0] += n } END { for (r in c) printf "%6d %s\n", c[r], r }' \
    | sort -rn)"
  if [ -z "$user" ]; then echo "none"; else echo "$user"; fi

  echo
  echo "## By family (programs)"
  fam="$(cut -f2- "$file" | grep -E '^  fallback: ' | norm | sed -E 's/^  fallback: //' \
    | awk '{ n = $NF; sub(/ x [0-9]+$/, ""); print n "\t" $0 }' \
    | while IFS=$'\t' read -r n r; do printf '%s\t%s\n' "$n" "$(printf '%s' "$r" | family)"; done \
    | awk -F'\t' '{ c[$2] += $1 } END { for (r in c) printf "%6d %s\n", c[r], r }' | sort -rn)"
  if [ -z "$fam" ]; then echo "none"; else echo "$fam"; fi

  echo
  # A bundled package is compiled again by every program that imports it; it is
  # counted once per (package, reason), at the largest count seen.
  bundled_lowered="$(cut -f2- "$file" | grep -E '^jvm via-TIR bundled ' \
    | sed -E 's/^jvm via-TIR bundled ([^:]+): ([0-9]+) of ([0-9]+) .*/\1 \2 \3/' \
    | sort -u | awk '{a[$1] = $2; b[$1] = $3} END {for (k in a) {x += a[k]; y += b[k]}; print x + 0 " of " y + 0}')"
  echo "## JVM TIR fallbacks: bundled packages ($bundled_lowered functions lowered from TIR)"
  bundled="$(cut -f2- "$file" | grep -E '^  bundled fallback: ' | norm \
    | sed -E 's/^  bundled fallback: //' \
    | awk '{ n = $NF; sub(/ x [0-9]+$/, ""); if (!(($0) in m) || n > m[$0]) m[$0] = n }
           END { for (r in m) { p = r; sub(/: .*/, "", p); q = r; sub(/^[^:]*: /, "", q); c[q] += m[r]; pk[q] = pk[q] " " p } for (q in c) printf "%6d %s [%s ]\n", c[q], q, pk[q] }' \
    | sort -rn)"
  if [ -z "$bundled" ]; then echo "none"; else echo "$bundled"; fi

  allfns="$(cut -f2- "$file" | grep -E '^    (bundled )?fallback fn ' | norm | sort | uniq -c | sort -rn)"
  if [ -n "$allfns" ]; then
    echo
    total="$(printf '%s\n' "$allfns" | wc -l)"
    if [ "$total" -gt 200 ]; then
      echo "## Functions on the AST path (the 200 most frequent of $total)"
    else
      echo "## Functions on the AST path ($total)"
    fi
    printf '%s\n' "$allfns" | head -200
  fi
} > "$out"

cat "$out"
if [ -n "${JVM_FALLBACK_CENSUS_OUT:-}" ]; then
  cp "$out" "$JVM_FALLBACK_CENSUS_OUT"
fi
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  { echo '```'; cat "$out"; echo '```'; } >> "$GITHUB_STEP_SUMMARY"
fi

if [ "$strict" = "--strict" ] && cut -f2- "$file" | grep -qE '^  (bundled )?fallback: '; then
  echo "::error::functions stayed on the AST path (strict mode)"
  exit 1
fi
