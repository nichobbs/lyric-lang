# D1258 - the MSIL TIR lowering treats a slot typed with an `extern type` alias as the host class it names, and narrows a call result the callee registered as `object`

**Status:** accepted; implemented (docs/70 phase 4c part 13). The largest family of the library census of #9859 (about 30 of 78 fallbacks: lyric-db `DbConn` and `DbTxT`, lyric-mail `SmtpClient`).

## Decision

A record field, a parameter or a result typed with an `extern type` alias of another package (`KernelNet.DbConn = "System.Data.Common.DbConnection"`) is registered by the AST lowering as the alias's placeholder class (`Db.DbConn`), while the emitted metadata names the host class: the field signature of `NativeConnection.conn` is the `System.Data.Common.DbConnection` TypeRef. The TIR lowering types the same value `MClassRef(System.Data.Common.DbConnection)`, so the strict equality of a field read, a field value, a compound assignment, an argument and a result refused every use. `slotTyAgrees` accepts a slot registered as a placeholder class when the value is the host class its alias names (`TirLowerEnv.externAliases`, the build's `extern type` names and their host classes): the same IL type, two names for it. No metadata changes, so the emitted assemblies are the AST path's.

A callee the AST lowering registered as returning `object` (the erased result of a generic record such as `Result[ProcessCaptureResult, String]`) has its result narrowed to the closed generic type the TIR gives the call, with `emitUnboxFromErased`'s `castclass`, as `castObjectToMsil` does on the AST path. Scalars, delegates and tasks are not narrowed (they stay fallbacks).

## Verification

lyric-db: no fallback but `no TIR body` (46 of 54 before, 54 of 54 functions now lowered), tests pass; lyric-mail 58 of 59 (the remaining one is a host argument of `ContentDisposition`); `msil-via-tir-e2e.sh`.
