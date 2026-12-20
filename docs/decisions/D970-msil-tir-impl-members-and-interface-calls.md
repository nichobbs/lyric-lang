# D970: the MSIL TIR lowering covers `impl` members and calls through an interface (docs/70 phase 4c)

Status: accepted; shipped. Slice 13 of the plan of D961.

## Decision

The members of an `impl` block of a non-generic target for a non-generic interface lower from TIR (`tirTryImplMethod`, seam in `collectImplEntriesMsil` beside `lowerImplMethodMsil`; external CLR interfaces stay on the AST path). A member is found by its DefPath key `Pkg::Target::$impl(Iface)::name(params)` and, like a method of a record body (D966), has the receiver as its first parameter; a target with two members of one name and arity is an overloaded-method fallback.

A call through an interface (`Callee.Interface`) of a non-generic interface of the unit is a `callvirt` of the interface slot registered under `<Pkg>.<Iface>/<name>/<arity>`; the interface's methods are callees keyed by their symbol ids (their TIR symbols are `TSkInterfaceMethod` entries, not functions), and the interface class is `TirLowerEnv.ifaces`, so a value of an interface type has the MSIL type `MClass(<Pkg>.<Iface>)`. `CvUpcast` of a class-typed value is the value itself (the CLR needs no instruction to use a class as an interface it implements). A call of an impl member on the concrete record (`Callee.Direct` of a member symbol) is a `callvirt` of the token registered under `<Pkg>.<Target>/<name>` when the name is unique to one impl member of the target and does not clash with a body method.

Still on the AST path: generic interfaces and impls, impls whose target is not a record, interface methods with their own type parameters, default methods (`MIDim` bodies), interfaces of other packages, and `CvUpcast` of non-class values.

## Verification

`scripts/ci/msil-via-tir/impls.l` (two records implementing one interface, calls on the interface and on the concrete type, `self.method()` inside an impl member), run both ways by `msil-via-tir-e2e.sh`: every function lowers and the output equals the AST build's.

An `impl` member whose interface declares contracts for it stays on the AST path: an implementing method inherits them and the TIR does not carry them (method_contracts_self_test.l pinned this). An interface not declared in the impl's file is treated the same way.
