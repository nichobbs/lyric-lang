# Restored libraries are read from their package interface only (D1565 slice 5)

A consumer of a restored library no longer re-synthesises Lyric source from the contract metadata, re-type-checks it, or
falls back to it. It reads the declarations from the package interface, on both targets (`pipeInterfaceItems`).

A library with no interface, or one older than format 15, is refused with **I0014** (rebuild and republish it). The
format-7 read added for the 0.7.16 seed is removed.

Deleted: the synthesis and re-check in `restored_packages.l`, `@contract_source`, the `defaultsCarried`/`keysUnique`
gates and the fallback in `Lyric.Pipeline`. Tests of the deleted behaviour went with it; `restored_packages_self_test.l`
now pins the loader, including I0014.
