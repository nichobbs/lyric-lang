# D1326: an `out` or `inout` parameter captured by value lowers from TIR (docs/70 phase 4b part 16)

**Status:** accepted; implemented. Extends the closure lowering of D984.

## Problem

A lambda that reads an `inout` parameter (`val g = { -> x }; x = 5; g()`) holds the value the place had when the lambda was created. The TIR lowering refused every capture of a reference parameter (`a captured out or inout parameter`, `inout_aliasing_self_test`).

## Decision

A capture by value of an `out` or `inout` parameter reads the value through the reference when the closure is built (`emitLocalValue`), keeps a copy of it in a field of the element's type, and declares it as a local of the lambda's body. A capture by reference of such a parameter (the lambda writes the place) keeps the fallback.

## Verification

`scripts/ci/jvm-via-tir/captureinout.l`: all functions from TIR, output identical to the AST path (the lambda reads `1`, the place holds `5`).
