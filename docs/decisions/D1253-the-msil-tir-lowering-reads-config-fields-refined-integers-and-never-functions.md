# D1253 - the MSIL TIR lowering reads `config` block fields, refined integers and `Never` function values like the AST lowering

**Status:** accepted; implemented (docs/70 phase 4c part 13). Follows D1258 (extern-alias slots, merged first although it has the higher id: ids are allocated per session, not in merge order) with the next families of the #9859 census.

## Decision

- **`config` block fields** (`Pkg::Block::field`) are static fields of the block's class, registered by `addPackageTokens` under `Block/field`; `externCaseMsil` answers them as an `ExGlobal`, so `GrpcServer.host` and `reflectionEnabled` in lyric-grpc lower from TIR.
- **Refined integers.** `Int range 1 ..= 65535` as a type of its own (`TRefined`, what a range-typed read or a bounds check gives) is `Int` in `msilTyOf` and `primOf`; a refined `Long` or `Double` stays on the AST path, because the builder records no check node for it (the bounds are not kept) and a lowering that dropped the type's check would let `probability(1.5)` through (`range_refinement_self_test.l`); `CvUnrefine` to the base moves no bits (a distinct class is read through its `value` field). The runtime range check (`CvRangeCheck`) stays on the AST path: its `RangeViolated` text needs the subject names the AST path derives from source.
- **`func(): Never`.** The AST lowering erases `Never` to `void` like `Unit`, so a function value returning `Never` is an `Action`; `funcValueTy` no longer refuses it, `CvNeverFn` between two such types is the value as it is (the types lower alike), and a call through one ends the path with a `throw`. lyric-web's `startWorkerLoop` has no fallback.
- **Census.** A `no TIR body` function named `__priv_<Pkg>_<name>__copy` (the textual copy `generic_carry.l` makes of a private helper, #8427) is covered: the carried instance calls the declaring package's hidden export (D1208), so the copy is dead.

## Verification

`msil-via-tir-e2e.sh` (new fixture `string_list_builtins.l` for D1244), lyric-grpc and lyric-web tests, the library census (22 non-`no TIR body` fallbacks left from 78).
