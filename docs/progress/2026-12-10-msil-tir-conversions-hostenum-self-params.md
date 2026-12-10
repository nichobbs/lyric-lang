# MSIL on TIR: conversion methods, host enum bitwise methods, `Self` parameters of `impl` methods (docs/70 phase 4c part 17, D1316)

The `Char`/`Byte`/`Double` conversion methods the census named, `a.or(b)` and the other bitwise methods of host enums, `toString` of host value types and the `object` parameters of `impl` methods lower from TIR. Pinned by `scripts/ci/msil-via-tir/conv_misc.l`; `impl_method_self_test.l` lowers 25 of its 27 functions.
