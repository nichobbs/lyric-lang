# D1719: a `--shape component` build links published libraries

**Status:** accepted. Closes the component half of #10640 (docs/76 §12.4). Builds on D1718.

## Context

A component build lowers each host import to a WIT function and generates the C wrapper the Lyric extern calls. A
library's archive was compiled without the shape: it calls a symbol with the `@wasmImport` module and name, and there is
no source of it to rewrite.

## Decision

- A component build takes the same prebuilt path as a module, with the prebuilt `wasm32-wasip1` standard library when
  there is one.
- The consumer generates, for each host import a library's build record lists, a C wrapper that defines the symbol the
  archive calls (`wasmimport.<module>.<name>`), lowers the arguments through the canonical ABI (into memory past 16 flat
  values, 4 for an async one) and calls the core import. A `promise` import becomes an `async func` WIT import; its
  wrapper returns a host task that the subtask's `RETURNED` event finishes with the result, keeping the argument strings
  until then. No Lyric shim is generated for a library.
- The WIT lists every host import a linked library declares; the component imports only those its linked code calls.
- A library's public records and other types may appear in the program's export signatures: the shim generator reads
  them from the library's interface.
- Only scalar and `String` imports can be published (`N0014`, at the library's build), which is all the wrappers handle.

## Consequences

- A program and a library may declare the same import, which is one WIT function; different signatures are `N0019` as
  for two packages of the program.
- `--shape plugin` builds that depend on a published library stay `B0086`.
