# Seed candidacy builds the auto-FFI fixture jar

The JVM self-test step of `seed-candidacy.yml` ran `auto_ffi_jvm_self_test.l` without the fixture jar that file resolves through auto-FFI, so the v0.7.17 candidacy run failed (#10353). The step now builds the jar with `scripts/ci/build-auto-ffi-fixture.sh` and sets `LYRIC_FFI_JARS`, as `ci.yml` does.
