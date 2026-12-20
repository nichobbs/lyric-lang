# D1272: the JVM bridge passes the per-package contract policy to the carried-body provider (docs/70 phase 4b part 15)

**Status:** accepted; implemented. Extends D1290 (a generic instance follows the contract policy of the package it is placed in) and D1248 (the JVM carried provider).

## Problem

D1290 gave `Pipeline.pipeCarriedProvider` a `releaseByConsumer` map and left the JVM bridge on the defaults, so an instance the JVM specialises from a restored package's carried body was elaborated with the debug policy whatever package asked for it. In a release-elided consumer (book chapter 17, section 17.4) the instance kept the library's `ensures:`, while the AST copy on the JVM elides it.

## Decision

`Jvm.Bridge.jvmBundleTirUnits` calls `pipeCarriedProvider(depDefaults, interner, true, heldBack, ownContracts, false, releaseElided)`: the manifest's contract switch and the per-package release flags that `pipeContractsTir` already receives for the bundle's own packages. A carried instance therefore follows the package it is placed in, as D1290 has it on MSIL.

## Verification

`scripts/ci/release-contracts-e2e.sh` builds a library and a consumer in debug and release on dotnet and the JVM and pins the carried generic's `ensures:` panicking in the debug build and not being checked in the release build.
