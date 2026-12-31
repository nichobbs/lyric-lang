#!/usr/bin/env bash
# Moved verbatim from the ci.yml step "Stdlib runtime suites on dotnet (kernels + core stdlib)" (it ran under `bash -e`).
set -e
set -euo pipefail
lyric_bin="bootstrap/src/Lyric.Cli.Aot/bin/${BUILD_CONFIG}/lyric"
if [ ! -x "$lyric_bin" ]; then
  echo "::error::AOT binary not found at $lyric_bin; skipping stdlib runtime suites"
  exit 1
fi
for suite in \
  core_tests iter_tests encoding_tests regex_safe_tests rest_tests parse_tests \
  process_capture_tests process_tests process_piped_bytes_tests \
  format_tests json_tests \
  json_generate_tests \
  collections_tests char_tests math_tests hash_tests ed25519_tests zip_tests random_tests \
  errors_tests environment_tests string_tests string_methods_tests \
  regex_tests yaml_tests testing_tests testing_property_tests \
  mocking_tests xml_tests \
  set_tests sort_tests collections_persistent_tests \
  collections_persistent_map_tests \
  book_ch01_tests book_ch02_tests book_ch03_tests book_ch04_tests \
  book_ch05_tests book_ch07_tests book_ch12_tests book_ch13_ffi_tests \
  kernel_bcl_tests xml_viability_tests; do
  echo "--- lyric run lyric-stdlib/tests/$suite.l"
  "$lyric_bin" run "lyric-stdlib/tests/$suite.l"
done
"$lyric_bin" test lyric-stdlib/tests/try_catch_tests.l
bash scripts/ci/console-stdin-test.sh "$lyric_bin"
bash scripts/ci/console-readline-test.sh "$lyric_bin"
bash scripts/ci/console-stdout-bytes-test.sh "$lyric_bin"
bash scripts/ci/console-locale-c-test.sh "$lyric_bin"
bash scripts/ci/jsonrpc-content-length-locale-c-test.sh "$lyric_bin"
