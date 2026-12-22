#!/usr/bin/env bash
# The lyric-contracts agent skill (skills/lyric-contracts/SKILL.md, #10250)
# cannot go stale: its frontmatter is well formed, every V-code and
# `lyric prove` flag it cites exists in the compiler's sources, every file it
# links exists, and its two worked tasks behave against the real binary as the
# text says (a failing goal with the stated counterexample fixed by the
# stated clause; a loop with no invariant stopped by V0005, then proved).
#
#   LYRIC_BIN=<lyric> bash scripts/ci/lyric-contracts-skill-check.sh
set -euo pipefail
lyric_bin="${LYRIC_BIN:?LYRIC_BIN must name the lyric binary}"
lyric_bin="$(cd "$(dirname "$lyric_bin")" && pwd)/$(basename "$lyric_bin")"
root="$(cd "$(dirname "$0")/../.." && pwd)"
skill_dir="$root/skills/lyric-contracts"
skill="$skill_dir/SKILL.md"
out="$(mktemp)"
err="$(mktemp)"
trap 'rm -f "$out" "$err"' EXIT

fail() { echo "FAIL: $1"; exit 1; }

# Frontmatter: a name that matches the directory and a non-empty description.
[ "$(sed -n 1p "$skill")" = "---" ] || fail "SKILL.md must start with frontmatter"
grep -q '^name: lyric-contracts$' "$skill" || fail "frontmatter name must be lyric-contracts"
grep -Eq '^description: .{40,}' "$skill" || fail "frontmatter needs a description"
echo "PASS: frontmatter"

# Every diagnostic code the skill cites is one the compiler can emit.
for code in $(grep -o 'V[0-9]\{4\}' "$skill" | sort -u); do
  grep -rq "\"$code\"" "$root/lyric-compiler/lyric" || fail "cited diagnostic $code is not in the compiler"
done
echo "PASS: diagnostic codes"

# Every long flag cited is one `lyric prove` parses.
for flag in $(grep -o -- '--[a-z][a-z-]*' "$skill" | sort -u); do
  grep -q -- "\"$flag\"" "$root/lyric-compiler/lyric/cli/cli_prove.l" || fail "cited flag $flag is not parsed by lyric prove"
done
echo "PASS: flags"

# Every repository path the skill names exists.
for path in $(grep -o '\(book/chapters\|docs\|scripts/ci\|examples\)/[A-Za-z0-9_./-]*\.\(md\|l\|sh\)' "$skill" | sort -u); do
  case "$path" in
    examples/*) [ -e "$skill_dir/$path" ] || fail "linked file $path does not exist" ;;
    *) [ -e "$root/$path" ] || fail "linked file $path does not exist" ;;
  esac
done
echo "PASS: links"

prove() { local rc=0; "$lyric_bin" prove "$@" > "$out" 2> "$err" || rc=$?; echo "$rc"; }

ex="$skill_dir/examples"

rc="$(prove "$ex/precondition/before/main.l")"
[ "$rc" -ne 0 ] || fail "precondition/before must not prove"
grep -q "V0008" "$out" "$err" || fail "precondition/before: expected V0008"
grep -q "n : Int = 0" "$out" "$err" || fail "precondition/before: expected the counterexample n = 0"
grep -q "(- 2147483648)" "$out" "$err" || fail "precondition/before: expected the overflow counterexample"
echo "PASS: precondition/before fails as described"

rc="$(prove "$ex/precondition/after/main.l")"
[ "$rc" -eq 0 ] || fail "precondition/after must prove"
grep -q '3/3 obligations discharged' "$out" || fail "precondition/after: expected 3/3"
echo "PASS: precondition/after proves"

rc="$(prove "$ex/loop/before/main.l")"
[ "$rc" -ne 0 ] || fail "loop/before must not prove"
grep -q 'V0005' "$err" "$out" || fail "loop/before: expected V0005"
echo "PASS: loop/before is stopped by V0005"

rc="$(prove "$ex/loop/after/main.l")"
[ "$rc" -eq 0 ] || fail "loop/after must prove"
grep -q '7/7 obligations discharged' "$out" || fail "loop/after: expected 7/7"
echo "PASS: loop/after proves"

# --json reports the assumptions object the skill tells the reader to read.
rc="$(prove --json "$ex/loop/after/main.l")"
[ "$rc" -eq 0 ] || fail "--json run must succeed"
grep -q '"assumptions"' "$out" || fail "--json must report assumptions"
echo "PASS: --json assumptions"
