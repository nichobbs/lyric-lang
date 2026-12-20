# D1013 - CI and release builds use JDK 25, because JDK 21.0.13.1 crashes in its virtual-thread code

**Status:** shipped (#9573)

## Decision

`compiler-self-tests-jvm-c` failed intermittently with a HotSpot SIGSEGV in the `lyric-grpc` JVM suite (#9573, on main as well as on PRs). The suite is pure Lyric (D806): the crashing JVM loads no grpc-netty-shaded and no native transport. The JVM's server code (`Std.HttpServerHost.startTask`, D780) runs one virtual thread per connection.

The crash reproduces locally by running the compiled `Grpc.ServerH2Tests` jar in a loop, four JVMs at a time on four cores (about one run in a minute and a half per JVM), with `-XX:ErrorFile` capturing the `hs_err` log:

| JVM | crashes / runs |
|---|---|
| Ubuntu OpenJDK 21.0.13.1 (G1, default flags) | 6 / 193 |
| Ubuntu OpenJDK 21.0.13.1, `-XX:+UseSerialGC` | 3 / 200 |
| Ubuntu OpenJDK 21.0.13.1, `-XX:-VMContinuations` (every virtual thread bound to a platform thread) | 0 / 200 |
| Temurin 21.0.13.1, the build CI uses | 2 / 160 |
| Temurin 25.0.5.1 | 0 / 403 |

The faults are on `ForkJoinPool` carrier threads at varying VM sites: `frame::sender` while `FreezeBase::throw_stack_overflow_on_humongous_chunk` raises a `StackOverflowError` for a shallow virtual thread parking in `ReentrantLock.lock()`, `InterpreterRuntime::resolve_get_put`, and a jump to a bogus pc. That is a corrupted continuation stack inside the JVM, not a defect of Lyric's code, of G1 (the serial collector crashes as well) or of a native transport. No upstream bug was filed (the owner's decision); no matching OpenJDK report was found.

1. Every `actions/setup-java` step (`ci.yml`, `publish.yml`, `native-platforms.yml`, `windows-build.yml`, `stage2-self-test.yml`, `seed-candidacy.yml`, `manual-test.yml`, `.github/actions/lyric-test-setup`) installs Temurin 25 (`java-version: '25'`, the LTS line; the patch level floats within it).
2. The threading model is unchanged: D780's virtual-thread server and its 10 000-connection cap stand.
3. The JVM target still supports Java 21 and later (class files are version 65, the resolver is built with `release 21`); the book (chapter 14) recommends Java 25 for running servers.
4. Moving the resolver's tests to JDK 25 found that its ASM 9.7 rejects class file major version 69 (`Unsupported class file major version 69`), which would also have refused any Maven dependency built for Java 25. ASM is now 9.9, and `ClassScannerTest.scanReadsAJava25ClassFile` scans a synthetic version-69 class on whichever JDK runs the tests.
5. Moving the JVM jobs to Temurin 25 also exposed that `--target jvm` did not work on a JDK without `jmods/`, which Temurin 25 is (JEP 493): the compiler read JDK class metadata from the jmods alone. That is D1021 (the runtime image `lib/modules` is read, the jmods are the fallback), which landed first; the pin depends on it.
6. `hs_err` logs of the `grpc` suites are still uploaded as the `jvm-c-hs-err` artifact (#9620), so a recurrence on 25 is captured.

## Consequences

CI exercises the JVM target on the JDK that the evidence supports. A crash rate of about 1.5% per run on 21.0.13.1 makes 403 clean runs on 25.0.5.1 unlikely by chance (about 0.2% at that rate), but not impossible: the claim is "not seen in 403 runs", not "fixed". The JVM suites and the ecosystem suites run on 25 from this change on; a failure that is specific to 25 is a bug to fix in the compiler, not a reason to go back.
