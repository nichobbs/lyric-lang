# D1341: the MSIL TIR lowering gives an extern stub the closed generic type of a bracket-suffixed alias, and names what differs (docs/70 phase 4c part 17)

**Status:** accepted; implemented. Extends D1163 (the TIR front half of `ExternStub`) and docs/66 gap 1a.

## Problem

Five standard-library stubs (`Std.TcpHost`: `newApplicationProtocolList`, `applicationProtocolListAdd`, `clientOptionsSetApplicationProtocols`, `optionsSetApplicationProtocols`; `Std.HttpHost`: `headerValuesEnumerator`) stayed on the AST path with "an extern stub whose TIR types differ from the AST lowering's". The census did not say which part differed. It was the type of a parameter or result declared with a bracket-suffixed extern alias that the checker keeps with its arguments (`List<SslApplicationProtocol>`, `IEnumerable<string>`): the AST gives the closed `GENERICINST` the member's metadata asks for, the TIR lowering `object`.

## Decision

`externParamTyOfTirMsil` gives such a type, where the lowering would erase it to `object` (or a `List`), and an `extern type` of the program declares exactly its bracket-suffixed CLR name (`declaresBracketAliasMsil`), the closed `GENERICINST` of that name (`hostBracketFqn`, then `bracketGenericInstOfFqnMsil`, the function the AST front half uses). The instances of generic `@externTarget` functions (D1166) are not given the closed type: their types are applications of a generic extern type, and the bundle-global alias table would otherwise make `emptySeq[String]`'s `IEnumerable<string>` look declared where the AST lowering has `IEnumerable<object>` (`generic_extern_methodspec_self_test`, ilverify). An application of a generic extern type (`AsyncLocal[CancellationToken]`), which has no such alias and which the AST lowering keeps `object`, and any other type are as before, and the agreement check against the AST stub still guards every stub. The fallback reason now names the first part that differs and both values (`externStubDiff`).

## Verification

`scripts/ci/msil-via-tir/extern_alias.l` (4 of 4 from TIR: a `List<string>` alias as a result, a parameter and a receiver, output identical to the AST build). The census of the standard library bundle lists none of the five (the fallbacks of this family go from five to zero), and the HTTP and TLS suites of the bundle pass through the self-hosted compiler.
