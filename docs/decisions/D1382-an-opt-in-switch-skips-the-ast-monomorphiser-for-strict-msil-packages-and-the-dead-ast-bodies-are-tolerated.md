# D1382 - an opt-in switch skips the AST monomorphiser for strict MSIL packages, and the dead AST bodies are tolerated (docs/70 phase 4c part 19, P-b; interim)

**Status:** shipped, interim (removed with the MSIL AST lowering, the MSIL counterpart of D1125 on #8613)

`Lyric.Pipeline.pipeSkipsAstMono(pkg, strict)` and `MiddleEndOptions.skipAstMono` skip the AST monomorphiser: `pipeCheckAndMono` returns the checked file with its generic function items dropped and no specialisation copy, foreign-body rewrite or re-check. The MSIL bridge turns it on, for a package for which `pipeSkipsAstMono(label, strict)` holds, only with `LYRIC_MSIL_SKIP_AST_MONO=1` until the whole corpus is checked; nothing changes by default.

The AST lowering of a function body still runs before the typed IR replaces it (`tirTryMsil`), and it needs the copies this switch no longer makes. While a skipping package is lowered (`cctx.deadAstBodies`):
- an unresolvable call (`T0123`, `T0115`) is recorded as a diagnostic instead of a panic (`deadBodyOrPanicMsil`);
- the diagnostics recorded while lowering a function body or impl member the typed IR then took are dropped, counted from before the AST lowering and only when the package's lowered count rose (`dropAstDiagnosticsOfTirBodyMsil`; nothing is filtered by code or message, and every diagnostic stays when the typed IR does not take the function);
- the lambdas lifted out of a function the typed IR took are stubs, as for an async state machine (`tirTakenOwners`), because the typed IR builds its own closures.

Side effects of the discarded lowering reaching the PE: `ilverify` of `lyric-i18n`, `lyric-resilience` and `lyric-web` built with the switch has 0 IL errors, as without it (the outputs are 0.4 to 1.2 percent smaller). Of the 38 `lyric-*` manifests built strict, 15 failed with the prototype, 3 fail with this change, each for a reason that is a prerequisite of making the switch the default: `lyric-testing` (members of an `impl` of an interface with contracts keep the AST lowering, `ifaceMemberMayHaveContractsMsil`, and call generics), `lyric-ui` (a call of a generic in a lambda body of an AST-lowered owner), `lyric-conformance` (a lambda with an un-annotated parameter, #1939, whose AST lowering panics without the copy). Native-only libraries fail the same without the switch.
