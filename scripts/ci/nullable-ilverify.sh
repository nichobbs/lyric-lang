#!/usr/bin/env bash
# `T?` passed to and returned from BCL members builds, runs, prints the expected
# text and passes ilverify (#10617, D1711).
set -euo pipefail
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
out="$(bash "$repo/scripts/selfhost-check.sh" "$repo/scripts/ci/nullable-ilverify/host.l" 2>&1)" || {
  echo "$out"
  exit 1
}
echo "$out"
echo "$out" | grep -q 'All Classes and Methods in .* Verified' || {
  echo "::error::ilverify did not run or did not verify the assembly"
  exit 1
}
expected='/a
none
/a
/a/b
none
Some(value = /a/b);None;2/a/b
Reading(text = Some(value = /a/b))'
actual="$(echo "$out" | sed -n '/^--- run ---$/,$p' | sed -n '2,8p')"
[[ "$actual" == "$expected" ]] || {
  echo "::error::unexpected output"
  diff <(echo "$expected") <(echo "$actual") || true
  exit 1
}
echo "nullable-ilverify: ok"
