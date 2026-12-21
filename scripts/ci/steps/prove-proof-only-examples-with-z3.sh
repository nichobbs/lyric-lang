#!/usr/bin/env bash
# Moved verbatim from the ci.yml step "Prove proof-only examples (with z3)" (it ran under `bash -e`).
set -e
set -euo pipefail
lyric_bin="bootstrap/src/Lyric.Cli.Aot/bin/${BUILD_CONFIG}/lyric"
if [ ! -x "$lyric_bin" ]; then
  echo "::warning::AOT binary not found; skipping example proves"
  exit 0
fi
for ex in pagination prove_demo token_bucket_proof unsigned_proof buffer_proof; do
  echo "=== prove examples/$ex.l ==="
  "$lyric_bin" prove "examples/$ex.l" > /tmp/"$ex".prove.log 2>&1 \
    && echo "PASS" || { echo "FAIL"; tail -20 /tmp/"$ex".prove.log; exit 1; }
done
# A sibling file's `Result`/`Option` is not the standard
# library's, in both modes (#8108).
LYRIC_BIN="$lyric_bin" bash scripts/ci/prove-package-scope.sh
# A program the type checker rejects is not proved (#8227), and a
# quantifier's body keeps its side conditions (#8223).
LYRIC_BIN="$lyric_bin" bash scripts/ci/prove-type-check.sh
# A proof is of the build's `@cfg`-erased items (#8325), fails
# closed on an unmodelled match (#8230) and verifies methods (#8231).
LYRIC_BIN="$lyric_bin" bash scripts/ci/prove-items.sh
# A proof applies the contracts of a built dependency read from its
# package interface, and V0002 is decided per function (D1181-D1183).
LYRIC_BIN="$lyric_bin" bash scripts/ci/prove-imported-interface.sh
# The lyric-contracts agent skill's worked tasks and citations match the
# compiler (#10250).
LYRIC_BIN="$lyric_bin" bash scripts/ci/lyric-contracts-skill-check.sh
# What a proof takes as given: the human line and the --json assumptions
# object, with one axiom entry per caller and callee pair (D1536, #10252).
LYRIC_BIN="$lyric_bin" bash scripts/ci/prove-assumptions.sh
