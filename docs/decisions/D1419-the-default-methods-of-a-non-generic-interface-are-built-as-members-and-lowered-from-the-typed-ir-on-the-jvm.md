# D1419: the default methods of a non-generic interface are built as members and lowered from the typed IR on the JVM (docs/70 phase 4b part 22)

**Status:** accepted; implemented. Family 4 of D1125. Builds on D883 (the checker types every default body once, in the declaring package).

## Problem

The JVM emits an interface default method as an instance method of the interface class (`lowerImplMethod`, #3604), always from the AST. The typed IR had the default only as a body-less signature (`interfaceSigSites`) and as the copies `Lyric.ImplDefaults` makes into impls that omit it, so no backend could ask for the default's own body.

## Decision

`Tir.Build.memberSites` gives each `IMFunc` with a body of a non-generic interface a member site: the receiver is the interface, the owner is the interface, and the body is the one D883 checked. `Jvm.Codegen` asks `Jvm.TirLower.tirTryMethod` for it (`tirFirstInterfaceDefault`, the AST descriptor with the interface's type parameters erased) before `lowerImplMethod`. MSIL and native are driven by their AST function lists and do not look the member up, so they are unchanged.

A generic interface's default stays on the AST path: a call through a generic interface gives no arguments for the owner's parameters of a member that now has a body, and the verifier rejects it (`call-type-args`). That is the next slice of this family, tracked on #8613.

## Verification

`scripts/ci/jvm-via-tir/ifacedefault.l` (12 of 12 functions from TIR, output identical on both lowerings): a default that calls other members through the receiver, a default with a `requires:` clause and a parameter, an impl that inherits both, and one that overrides one.
