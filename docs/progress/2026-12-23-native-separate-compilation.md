# Native separate compilation: docs/76 phase N-P0

A path dependency of a `--target native` project can be built to its own static
archive and linked into the program, the groundwork for prebuilt libraries
(D1564, #10262). The switch is internal (`LYRIC_NATIVE_PREBUILT=objects|lto`,
`LYRIC_NATIVE_PREBUILT_ASAN=1`); the consumer still reads the dependency's source
(N-P1 is next). Ordinary builds are unchanged.

- A library build lowers its package and dependencies whole, then
  `Lyric.LlvmIr.partitionNativePackage` keeps the package's definitions, declares
  the rest and drops what nothing reachable names. Exports, impl methods,
  protected members and the interface's hidden exports are `hidden`; other
  private functions stay `internal`. The program build does the same from the
  other side, and keeps the standard library's definitions visible to the
  archives.
- Functions, members included, always carry their arity in the symbol. Each package with
  module values has its own `<Pkg>.__lyric_init`, called by `main` in dependency
  order. The coroutine wrappers are `weak_odr`.
- `lyric_rt.h` has `LYRIC_RT_ABI`; every archive references
  `lyric_rt_abi_v1`, so another runtime ABI fails at link time.
- The `.lyri` written beside an archive carries the `native` linkage table.
- An interface with a method that has type parameters of its own is refused
  (B0066).
- `scripts/ci/native-prebuilt-link-e2e.sh` (run by
  `native-backend-self-tests.sh`) builds two libraries sharing a third from
  source, as objects, with ThinLTO and under AddressSanitizer, and compares the
  output.
