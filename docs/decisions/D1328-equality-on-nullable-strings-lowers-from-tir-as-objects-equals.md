# D1328: `==` and `!=` on `String?` lower from TIR as `Objects.equals` on the JVM (docs/70 phase 4b part 17)

**Status:** accepted; implemented. Extends D1308 (strict default) and #9921.

## Problem

The JVM TIR lowering handled `==` and `!=` between two `String`s, but an operand of type `String?` (a host call's string result, a declared nullable) reached the scalar-operator path and failed with `an operator on String?`. That reason was not in `strictTolerated` (its `String?` entry covers only `String + String?`), so under the strict default (D1308) a function such as `defaultKeyStoreType().getType() != JKeyStore.getDefaultType()` was `J0010`. `scripts/ci/tir-builder-shapes-e2e.sh` case `jvm_host_static_shapes` failed on main: the build exited 1, the script went on to run a jar that was not there, and `java -jar` reported exit code 1.

## Decision

`==` and `!=` on two `String?` operands (the checker admits no other mix) lower as `java.util.Objects.equals` (negated for `!=`): `null` equals itself and no string, two strings compare by value. Orderings and `+` on a `String?` stay as they were.

## Verification

`scripts/ci/jvm-via-tir/nullablestrings.l` (two `System.getProperty` results compared, 4 of 4 functions from TIR, output identical to the AST path) and the `jvm_host_static_shapes` case of `tir-builder-shapes-e2e.sh`, run against a build of this change.
