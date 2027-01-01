# D1687: caller-side checks for calls into built libraries (interface format 19)

Date: 2026-12-31
Refs: #10393, D1600, D1666 (docs/70 10.2)

## Decision

1. Interface format 19 records each library's caller-side entry points (`__lyric_pre_<f>`, `__lyric_body_<f>`,
   `__lyric_ipre_..`) as hidden exports under their own names, with their linkage entries. A call of a library
   function or interface method from another assembly, the standard library included, checks the precondition with
   the caller's site.
2. The change is additive. `requiredInterfaceFormat` stays at 16 and the surface version at 16, so a library built
   by an earlier compiler is still usable and keeps its callee-side check.
3. `native_abi` is not bumped: the new symbols are only called by consumers that read them from the interface, and
   every existing symbol keeps its behaviour (docs/76 §4.1).
4. Where a standard-library package's declarations are read from source but its code is already compiled (a source
   checkout on `--target dotnet`), the names of its entry points are taken from those declarations.

5. The standard library's generic functions with `requires:` are instantiated from source in the program, so they are
   split into an entry and a body like the program's own functions and are checked at the caller. The via-TIR e2e
   function censuses count those entry instances.

## Limits

Calls with `inout` or `out` arguments, record methods and generic functions of a built library other than the
standard library keep the callee-side check (#10393).
