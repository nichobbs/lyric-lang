#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# detect-code-changes-self-test.sh — smoke-test the backend-split regex
# logic in detect-code-changes.sh (has_msil_changes / has_jvm_changes /
# has_native_changes) against a disposable git repo.
#
# A wrong pattern here fails *silently* in real CI: the affected job just
# doesn't run, with no red X anywhere to point at. This script exists so a
# future edit to MSIL_ONLY_PATTERN / JVM_ONLY_PATTERN / NATIVE_ONLY_PATTERN
# (or to the lyric-web/storage/resilience/auth JVM-ecosystem carve-out) gets
# caught by CI instead of quietly under-testing some backend — see the
# claude-review SUGGESTION on #6997 this was written to close.
#
# Builds one throwaway git repo with a base commit, then for each case below
# makes a single-file change on top of that base, runs detect-code-changes.sh
# against (base, case) as a push event, a pull_request and a pull_request with
# the full-ci label, and asserts the three backend flags, has_core_changes and
# full_suite match what's expected. Exits non-zero on the
# first mismatch, printing every flag detect-code-changes.sh emitted.
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

WORKDIR="$(mktemp -d)"
trap 'rm -rf "$WORKDIR"' EXIT

git -C "$WORKDIR" init -q
git -C "$WORKDIR" config user.email "test@example.com"
git -C "$WORKDIR" config user.name "detect-code-changes-self-test"

# detect-code-changes.sh resolves its own REPO_ROOT from
# ${BASH_SOURCE[0]}'s on-disk location (two directories up), not from the
# caller's cwd -- it always cds there before running `git diff`, since real
# CI invocations are already at the repo root and that cd is a no-op safety
# net there. To exercise it against this disposable repo instead of the real
# one, copy it in at the same relative path so BASH_SOURCE resolves to
# $WORKDIR.
mkdir -p "$WORKDIR/scripts/ci"
cp "$REPO_ROOT/scripts/ci/detect-code-changes.sh" "$WORKDIR/scripts/ci/detect-code-changes.sh"
SCRIPT="$WORKDIR/scripts/ci/detect-code-changes.sh"

mkdir -p "$WORKDIR/lyric-compiler/msil" "$WORKDIR/lyric-compiler/jvm" \
  "$WORKDIR/lyric-compiler/lyric" "$WORKDIR/lyric-stdlib/std/_kernel" \
  "$WORKDIR/lyric-stdlib/std/_kernel_jvm" "$WORKDIR/lyric-stdlib/std/_kernel_native" \
  "$WORKDIR/lyric-stdlib/std/_kernel_wasm_module" "$WORKDIR/lyric-stdlib/std/_kernel_native_bogus" "$WORKDIR/lyric-rt" \
  "$WORKDIR/lyric-web" "$WORKDIR/lyric-storage" "$WORKDIR/lyric-resilience" \
  "$WORKDIR/lyric-auth"
echo base >"$WORKDIR/README.md"
git -C "$WORKDIR" add -A
git -C "$WORKDIR" commit -q -m base
BASE_SHA="$(git -C "$WORKDIR" rev-parse HEAD)"

# name | changed file | expected msil,jvm,native,core (t/f each)
CASES=(
  "msil-only|lyric-compiler/msil/foo.l|t,f,f,t"
  "kernel-shared-not-msil-only|lyric-stdlib/std/_kernel/foo.l|t,t,t,t"
  "jvm-only|lyric-compiler/jvm/foo.l|f,t,f,t"
  "jvm-kernel|lyric-stdlib/std/_kernel_jvm/foo.l|f,t,f,t"
  # Regression guard for #7015: _kernel/ files with no per-target override
  # (real example, not a synthetic basename) load into JVM/native builds
  # via emitter.l's basename fallback, so a diff confined to one of them
  # must NOT set has_msil_changes alone.
  "kernel-asymmetric-basename-fallback|lyric-stdlib/std/_kernel/verifier_env_host.l|t,t,t,t"
  "native-only|lyric-compiler/lyric/llvm_foo.l|f,f,t,t"
  "native-kernel|lyric-stdlib/std/_kernel_native/foo.l|f,f,t,t"
  "native-wasm-module-kernel|lyric-stdlib/std/_kernel_wasm_module/foo.l|f,f,t,t"
  "native-rt|lyric-rt/foo.c|f,f,t,t"
  "near-miss-kernel-native-bogus|lyric-stdlib/std/_kernel_native_bogus/foo.l|t,t,t,t"
  "jvm-ecosystem-web|lyric-web/foo.l|f,t,f,f"
  "jvm-ecosystem-storage|lyric-storage/foo.l|f,t,f,f"
  "jvm-ecosystem-resilience|lyric-resilience/foo.l|f,t,f,f"
  "jvm-ecosystem-auth|lyric-auth/foo.l|f,t,f,f"
  "shared-front-end|lyric-compiler/lyric/parser.l|t,t,t,t"
  "jvm-ci-fixture|scripts/ci/jvm-via-tir/foo.l|t,t,t,t"
  "native-ci-driver|scripts/ci/native-via-tir-e2e.sh|t,t,t,t"
  "docs-only|docs/README-scratch.md|f,f,f,f"
)

fail=0

# run_case <label> <event> <full-ci label?> <file> <expected msil,jvm,native,core,full>
run_case() {
  local name="$1" event="$2" full="$3" file="$4" expect="$5"
  local exp_msil exp_jvm exp_native exp_core exp_full
  IFS=',' read -r exp_msil exp_jvm exp_native exp_core exp_full <<<"$expect"

  git -C "$WORKDIR" checkout -q "$BASE_SHA"
  mkdir -p "$WORKDIR/$(dirname "$file")"
  echo "change for $name" >"$WORKDIR/$file"
  git -C "$WORKDIR" add -A
  git -C "$WORKDIR" commit -q -m "$name"
  local head_sha out_file
  head_sha="$(git -C "$WORKDIR" rev-parse HEAD)"

  out_file="$(mktemp)"
  (
    cd "$WORKDIR"
    EVENT_NAME="$event" FULL_SUITE="$full" \
      PR_BASE_SHA="$BASE_SHA" PR_HEAD_SHA="$head_sha" \
      PUSH_BEFORE_SHA="$BASE_SHA" GITHUB_SHA="$head_sha" \
      GITHUB_OUTPUT="$out_file" \
      bash "$SCRIPT" >/dev/null
  )

  local got_msil got_jvm got_native got_core got_full
  got_msil=$(grep -q '^has_msil_changes=true$' "$out_file" && echo t || echo f)
  got_jvm=$(grep -q '^has_jvm_changes=true$' "$out_file" && echo t || echo f)
  got_native=$(grep -q '^has_native_changes=true$' "$out_file" && echo t || echo f)
  got_core=$(grep -q '^has_core_changes=true$' "$out_file" && echo t || echo f)
  got_full=$(grep -q '^full_suite=true$' "$out_file" && echo t || echo f)
  rm -f "$out_file"

  if [ "$got_msil" != "$exp_msil" ] || [ "$got_jvm" != "$exp_jvm" ] \
    || [ "$got_native" != "$exp_native" ] || [ "$got_core" != "$exp_core" ] \
    || [ "$got_full" != "$exp_full" ]; then
    echo "FAIL: $name ($file)"
    echo "  expected msil=$exp_msil jvm=$exp_jvm native=$exp_native core=$exp_core full=$exp_full"
    echo "  got      msil=$got_msil jvm=$got_jvm native=$got_native core=$got_core full=$got_full"
    fail=1
  else
    echo "ok:   $name"
  fi
}

# Push to main: the whole suite, every backend flag as classified above.
for case in "${CASES[@]}"; do
  IFS='|' read -r name file expect <<<"$case"
  run_case "$name" push false "$file" "${expect},t"
done

# Pull request without the full-ci label: the fast tier. A shared change
# defers the JVM and native suites to main; a diff in a backend's own tree
# (or the JVM ecosystem carve-out) still runs that backend. A change confined
# to the other backend's tree must not turn this one on.
PR_CASES=(
  "pr-shared-front-end|lyric-compiler/lyric/parser.l|t,f,f,t,f"
  "pr-shared-kernel|lyric-stdlib/std/_kernel/foo.l|t,f,f,t,f"
  "pr-msil-only|lyric-compiler/msil/foo.l|t,f,f,t,f"
  "pr-jvm-only|lyric-compiler/jvm/foo.l|f,t,f,t,f"
  "pr-jvm-kernel|lyric-stdlib/std/_kernel_jvm/foo.l|f,t,f,t,f"
  "pr-native-only|lyric-compiler/lyric/llvm_foo.l|f,f,t,t,f"
  "pr-native-rt|lyric-rt/foo.c|f,f,t,t,f"
  "pr-jvm-ecosystem-web|lyric-web/foo.l|f,t,f,f,f"
  # A backend's own CI fixtures and drivers run that backend's suites on the PR (the #9974 / main ac14e344
  # incident), on top of the MSIL tier every scripts/ change already runs.
  "pr-jvm-ci-fixture|scripts/ci/jvm-via-tir/foo.l|t,t,f,t,f"
  "pr-jvm-ci-driver|scripts/ci/jvm-via-tir-e2e.sh|t,t,f,t,f"
  "pr-jvm-ci-project-fixture|scripts/ci/jvm-via-tir-project/foo.l|t,t,f,t,f"
  "pr-native-ci-fixture|scripts/ci/native-via-tir/foo.l|t,f,t,t,f"
  "pr-native-ci-driver|scripts/ci/native-via-tir-e2e.sh|t,f,t,t,f"
  "pr-msil-ci-fixture|scripts/ci/msil-via-tir/foo.l|t,f,f,t,f"
  "pr-msil-ci-driver|scripts/ci/msil-via-tir-e2e.sh|t,f,f,t,f"
  "pr-near-miss-ci-script|scripts/ci/foo-jvm-bar.sh|t,f,f,t,f"
  "pr-docs-only|docs/README-scratch.md|f,f,f,f,f"
)
for case in "${PR_CASES[@]}"; do
  IFS='|' read -r name file expect <<<"$case"
  run_case "$name" pull_request false "$file" "$expect"
done

# Pull request carrying the full-ci label: identical to a push.
run_case "pr-full-ci-shared-front-end" pull_request true \
  lyric-compiler/lyric/parser.l "t,t,t,t,t"
run_case "pr-full-ci-docs-only" pull_request true \
  docs/README-scratch.md "f,f,f,f,t"

if [ "$fail" -ne 0 ]; then
  echo "detect-code-changes-self-test.sh: one or more backend-split cases FAILED" >&2
  exit 1
fi

echo "detect-code-changes-self-test.sh: all cases passed"
