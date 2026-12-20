# D1486: `main` at any arity is no hidden export for the MSIL AST rule (docs/70 phase 4c part 33)

**Status:** accepted; implemented. Follows D1331 and D1222.

## Context

A hidden export is a top-level function that is not `pub` and that a carried body may call from another assembly (docs/70 section 9.4). The function list (`function_list.l`) excludes a function named `main` at every arity; the MSIL AST rule (`hiddenExportDeclMsil`) excluded `main` only with no parameters (`isMainFuncMsil`). With the typed-IR lowering on, a function on which the two disagree is a census fallback, so strict mode refused every program with `func main(args: in slice[String]): Int` ("a hidden export on which the function list and the AST rule disagree"), which the strict census of the compiler's self-tests found in `jvm/self_test_b128.l`.

## Decision

`hiddenExportDeclMsil` excludes a function named `main` whatever its parameters, as the function list and the JVM's `markHiddenExport` do. `isMainFuncMsil` keeps its meaning for the entry point itself.

## Verification

`scripts/ci/msil-via-tir/main_args.l` (in `msil-via-tir-e2e.sh`): a program whose `main` takes `args` lowers 1 of 1 functions from the typed IR with no fallback and prints the same output as the AST build.
