#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# msil-fallback-census.sh - aggregate the MSIL TIR census over every `--target dotnet`
# build a CI job (or a local run) performed (docs/70 phase 4c, D1165).
#
# Set `LYRIC_MSIL_VIA_TIR=1` and `LYRIC_MSIL_TIR_CENSUS_FILE=<path>` for the whole job:
# every build then writes its census to `<path>.<millis>-<nanos>.<tag>` as `<label><TAB><line>`
# (the label is the package built; the per-function lines are on too).  This script reads
# those files and prints, most frequent first, the distinct reasons a function stayed on the
# AST path, by family and with the functions behind each reason, plus the totals.  A package
# built by several programs of the job is counted once (identical lines collapse).
#
# Usage: scripts/ci/msil-fallback-census.sh <census-path> [--strict]
#   --strict  exit 1 when any function stayed on the AST path (the switch D909 turned on for native).
# The report is also written to $GITHUB_STEP_SUMMARY and, when $MSIL_FALLBACK_CENSUS_OUT is
# set, to that file (the CI artefact).
# ---------------------------------------------------------------------------
set -uo pipefail

path="${1:-}"
strict="${2:-}"
if [ -z "$path" ]; then
  echo "usage: msil-fallback-census.sh <census-path> [--strict]" >&2
  exit 2
fi
file="$(mktemp "${TMPDIR:-/tmp}/msil-census-all.XXXXXX")"
shopt -s nullglob
for f in "$path" "$path".*; do
  [ -f "$f" ] && cat "$f" >> "$file"
done
if [ ! -s "$file" ]; then
  rm -f "$file"
  echo "msil-fallback-census: no census recorded under $path (no --target dotnet build ran with LYRIC_MSIL_TIR_CENSUS_FILE set)" >&2
  exit 0
fi
sort -u "$file" -o "$file"

out="$(mktemp "${TMPDIR:-/tmp}/msil-census.XXXXXX")"
trap 'rm -f "$out" "$file"' EXIT

# A symbol id is per build, so it is dropped before counting.
norm() { sed -E 's/#-?[0-9]+/#N/g'; }

# The reason with its type, symbol and package names dropped: the family the reason belongs to, for the summary table.
family() {
  sed -E \
    -e 's/^(a parameter of type|a result of type|a local of type|a literal of type|an argument whose type|a call whose result type) .*$/\1 <T>/' \
    -e 's/^(a host call the code generator does not resolve)[^:]*: .*$/\1/' \
    -e 's/^(a call of a function the code generator does not know): .*$/\1/' \
    -e 's/^(the builtin) .*$/\1 <name>/' \
    -e 's/^(an extern stub): .*$/\1/'
}

{
  lowered="$(cut -f2- "$file" | grep -E '^msil via-TIR: ' \
    | sed -E 's/^msil via-TIR: ([0-9]+) of ([0-9]+) .*/\1 \2/' \
    | awk '{a += $1; b += $2} END {print a + 0 " of " b + 0}')"
  echo "## MSIL TIR fallbacks ($lowered functions lowered from TIR)"
  reasons="$(cut -f2- "$file" | grep -E '^  fallback: ' | norm \
    | awk '{ n = $NF; sub(/ x [0-9]+$/, ""); c[$0] += n } END { for (r in c) printf "%6d %s\n", c[r], r }' \
    | sort -rn)"
  if [ -z "$reasons" ]; then echo "none"; else echo "$reasons"; fi

  echo
  echo "## By family"
  fam="$(cut -f2- "$file" | grep -E '^  fallback: ' | norm | sed -E 's/^  fallback: //' \
    | awk '{ n = $NF; sub(/ x [0-9]+$/, ""); print n "\t" $0 }' \
    | while IFS=$'\t' read -r n r; do printf '%s\t%s\n' "$n" "$(printf '%s' "$r" | family)"; done \
    | awk -F'\t' '{ c[$2] += $1 } END { for (r in c) printf "%6d %s\n", c[r], r }' | sort -rn)"
  if [ -z "$fam" ]; then echo "none"; else echo "$fam"; fi

  echo
  echo "## Functions behind each reason (package: function)"
  awk -F'\t' '$2 ~ /^  fallback-fn: / { sub(/^  fallback-fn: /, "", $2); i = index($2, ": "); fn = substr($2, 1, i - 1); r = substr($2, i + 2); printf "%s\t%s: %s\n", r, $1, fn }' "$file" \
    | norm | sort | awk -F'\t' '{ if ($1 != last) { print "- " $1; last = $1 } print "    " $2 }'
} | tee "$out"

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  { echo '```'; cat "$out"; echo '```'; } >> "$GITHUB_STEP_SUMMARY"
fi
if [ -n "${MSIL_FALLBACK_CENSUS_OUT:-}" ]; then
  cp "$out" "$MSIL_FALLBACK_CENSUS_OUT"
fi
if [ "$strict" = "--strict" ] && cut -f2- "$file" | grep -qE '^  fallback: '; then
  echo "::error::functions stayed on the AST path (strict mode)"
  exit 1
fi
exit 0
