# D1583: release archives ship a prebuilt native stdlib for every supported triple

**Status:** accepted (owner decision on Q-NP-006). Implements docs/76 §7.

## Context

Release archives carried the prebuilt native stdlib for their own host only; cross builds and wasm32 compiled it from
source. A published library's references into `Std.*` need one definition of each symbol, on every triple.

## Decision

Each release archive carries `lib/native-std/<triple>/` for all six triples (Linux x86-64 and arm64, macOS arm64 and
x86-64, Windows x64, wasm32-wasip1), built by the archive's own compiler with the host's clang. The compiler cross
compiles each set without a sysroot, so no release job depends on another. Apple clang has no WebAssembly backend, so
the macOS release takes clang from Homebrew's `llvm@23` for the wasm32 set, the LLVM of the pinned wasi-sdk
34, whose linker reads the set's `--lto` bitcode.

A wasm32 command build links its set. Every wasm32 triple spelling names the same set, `wasm32-wasip1`.

## Consequences

- About 43 MB more per archive unpacked (about 12 MB compressed).
- Records name the LLVM of the host that built the set, which `--lto` compares with the consumer's clang (#10505).
- Shaped builds still compile the stdlib from source, so archives keep `lib/std/`.
