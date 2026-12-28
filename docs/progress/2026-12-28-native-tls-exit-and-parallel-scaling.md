# Native TLS exit crash, parallel scaling check, seed dependency e2e (#10349, #10358, #10355)

- A native program that ended while TLS threads were running could abort with
  "double free or corruption": OpenSSL's exit handler freed state they were
  using. The runtime now initialises OpenSSL with `OPENSSL_INIT_NO_ATEXIT`
  (D1576); `lyric_tls_test.c` covers it.
- `scripts/ci/parallel-e2e.sh` failed on a macOS runner at 1.49x against its
  1.5x floor. The floor is unchanged. The kernel in `benchmarks/bench_parallel.l`
  is five times heavier, so the serial setup and merge (tens of milliseconds at
  any thread count) is a few percent of a run, and each side now takes the
  fastest of five runs, which a busy shared runner cannot inflate. On a
  four-core Linux machine the check reads 2.9x.
- `scripts/ci/seed-built-dependency-e2e.sh` builds its libraries with
  `output_assembly = "bin/X.dll"` again, now that the seed (0.7.19) has the
  #10354 fix.
