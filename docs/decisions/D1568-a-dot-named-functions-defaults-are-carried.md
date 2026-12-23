# D1568: a package interface carries a dot-named function's parameter defaults (docs/70 phase 5c)

**Status:** accepted; implemented. Supersedes D1563 item 3 and the dot-named exception of D1561 item 4.

## Context

The defaults builder files a dot-named function's defaults under the key the checker names it by (`Pkg::Type.m(..)`), and the interface writer looks them up under the declaration's key (`Pkg::Type::m!fn(..)`, D1563), so none was recorded. D1563 kept it that way while a default that reads a module `val` could not be lowered from an interface (#10319). That is fixed (D1565 and the private-`val` slots of #10327).

## Decision

1. The producer files a dot-named function's defaults under its declaration key too, so they are recorded like any other function's.
2. A `pub` dot-named function's default that the interface cannot carry is `I0015` in the library, as for every other function.
3. An interface written before this carries none; a call that needs one reads it as D1563 item 4 describes.

## Verification

`iface_build_self_test.l` (the recorded default); `restored_default_args_self_test.l` (dot-named defaults, including one that reads a `val`, dotnet and JVM); `scripts/ci/carriable-interface-e2e.sh` and `dotted-method-collision-e2e.sh`.
