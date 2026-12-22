# Workflows: JDK 25 where the JVM stdlib jar is built, and the jar in release archives

- `bench.yml` and `incremental-bench.yml` set up Java 25 before building the
  JVM standard library jar. They ran on the runner's default JDK 17, so
  Benchmarks was red on `main` from 7e3cf9a72 (#10314). `book.yml` gets the
  same step as #10314 asks, although it does not build the jar today.
- `windows-build.yml` copies `Lyric.Stdlib.Jvm.jar` into the win-x64 release
  archive's `lib/`, so an archive install can build for `--target jvm`
  (the Windows half of #10301; `publish.yml` is #10321).
