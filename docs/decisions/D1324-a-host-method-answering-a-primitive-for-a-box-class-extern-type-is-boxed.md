# D1324: a host method answering a primitive for a box-class extern type is boxed (docs/70 phase 4b part 16)

**Status:** accepted; implemented. Extends D359.

## Problem

`extern type JFloat = "java.lang.Float"` and `JFloat.parseFloat("2.5")`: the host method answers the primitive `float` where the Lyric type is the `java.lang.Float` object. The TIR lowering refused the call (`a host call whose result is not the Lyric type's representation`, `extern_upcast_jvm_self_test`); the AST path boxes it through the upcast.

## Decision

When the node's type is a reference and the host method's result is a primitive, the call boxes the result (`boxOf`), so the value left on the stack is the object the type names. Any other mismatch keeps the fallback.

## Verification

`scripts/ci/jvm-via-tir/hostprimbox.l`: all functions from TIR, output identical to the AST path; `extern_upcast_jvm_self_test` loses its fallback.
