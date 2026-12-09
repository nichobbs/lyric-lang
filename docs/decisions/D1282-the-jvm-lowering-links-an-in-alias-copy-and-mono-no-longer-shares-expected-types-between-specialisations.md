# D1282: the JVM lowering links a copy carrying the `__in__` alias, and `Lyric.Mono` no longer shares expected types between specialisations (docs/70 phase 3c part 14)

**Status:** accepted; implemented. Extends D1280 (whole-path copy names) and D1257 (JVM copy matching).

## Context

After D1280, `examples/ui-customers` had six JVM fallbacks left. Two causes:

1. `Lyric.Mono` names the copy of a generic of another package whose bare name another function of the unit takes `<name>__in__<Pkg_Path>__<arguments>` (`start__in__Ui_Grid__Customers_Domain_Customer`, `bareIsThis`). The JVM matching and linking knew only the plain spellings, so `Ui.Grid::start[Customer]`, `loaded[Customer]` and their two copies reported "no TIR body" and "a function the code generator does not know".
2. `MonoState.expectedAt` keeps the expected type of a position by origin and source span, first mark wins. Every specialisation of one generic body has the same spans, so the second specialisation took the first's expected types: in `Customers.App`, `dialogView[Customers.Edit.Logic::Msg]` called `dialogButton` at the type of `dialogView[Customers.List.Logic::Msg]`, the copy `dialogButton__Customers_Edit_Logic_Msg` was never made, and the AST copy of `dialogView` at the Edit message type called the List copy of `dialogButton` (a wrong type, hidden by erasure).

## Decision

1. `withoutInAlias` / `withInAlias` (`Jvm.TirLower`): `tirTryFunction` reads a copy name without the alias of the instance's package before matching, and `instanceCalleeAmong` also looks a call up under the aliased whole-path name and every aliased spelling.
2. Before rewriting each specialisation of a generic body, `Lyric.Mono` drops the expected types recorded for the body's origin: they belong to a body already rewritten, whose spans this one shares.

## Result

`examples/ui-customers` on the JVM: 0 fallbacks in `Customers.*`, `Ui.*` and `Forms.*` (`Customers.App` 106 of 107 -> 108 of 108, `Customers.List.Logic` 15 of 19 -> 19 of 19).

## Verification

`scripts/ci/jvm-via-tir-project-e2e.sh` builds `examples/ui-customers` via TIR and requires no fallback in those packages; `scripts/ci/jvm-via-tir/expectedspec.l` (two specialisations of one generic, the callee's type argument fixed by the expected type: 5 of 5 from TIR); `tir_lower_names_jvm_self_test.l` pins the alias helpers.
