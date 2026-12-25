# Native builds use a prebuilt standard library (docs/76 N-P2)

`lyric --internal-native-stdlib` compiles the standard library for one triple
into archives, package interfaces and build records, and a `--target native`
build that finds them in `lib/native-std/` needs no standard library source.
See docs/76 §12.3 for the design as built. Release archives ship the set for
their own platform. A program that imports `Std.Buffer` still compiles the
standard library from source, because an interface cannot carry the `forall`
clauses of its generics. The records carry the hashes of both archives, and a build
that links one that does not match is refused (B0070).

Measured on x86_64 Linux (4 cores), a hello-world `lyric build --target native`:

| | from source | prebuilt |
|---|---|---|
| build time | 2.1 to 2.6 s | 1.2 to 1.6 s |

A program using a spread of the library took 4.2 s from source and 1.4 s
prebuilt. Building the set takes about 55 s.

Release archive growth for the host triple (the stdlib sources stay, for wasm32
and cross triples):

| | uncompressed | gzip |
|---|---|---|
| `lib/native-std/` | 6.7 MB | 2.3 MB |
| of which `libLyric.Stdlib.a` | 3.2 MB | |
| of which `libLyric.Stdlib.lto.a` | 3.2 MB | |
| `lib/std/` sources, unchanged | | 0.7 MB |

Fixes found while putting the standard library through package interfaces:

- A record rebuilt from an interface lost its `@derive`, so `Vec3 + Vec3` failed
  to type-check against a compiled standard library on `--target dotnet` too.
- A private `extern func` that a generic body calls was not a hidden export.
