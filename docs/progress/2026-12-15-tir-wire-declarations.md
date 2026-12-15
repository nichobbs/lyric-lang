# 2026-12-15 - Wire blocks in the typed IR (docs/70, D1443)

`TPackage.wires` carries each `wire` block as a `TWireDecl` (members in declaration order, each with a symbol, a kind, a declared
type and a typed initialiser; exposed names). `Tir.Build` builds them (`build_wire.l`): a read of a member inside an initialiser is
`XGlobal` of the member's symbol (`Pkg::Wire::name`). `Tir.Verify` checks them (`verifyWire`), and the TIR passes (`Loops`,
`AwaitHoist`, `Propagate`, `Unsigned`, `Erase`, `Mono`, `Contracts`) map their initialisers as zero-parameter function bodies, as
they do module values. `tir_build_self_test.l` covers the build (forward reads, a `@provided` member, a `bind`, an exposed name) and
verifies the package.

Backends do not read `wires` yet: the JVM (D1444) and MSIL (D1445) lowering from it, and native wires (D1446), are the next slices.
