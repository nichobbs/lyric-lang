# D1151: A pattern that binds the `Unit` payload of a generic case is lowered from TIR on dotnet (docs/70 phase 4c, part 8, slice 6)

**Status:** accepted; implemented. Extends D972.

## Context

`match r { case Ok(u) -> Ok(u) ... }` over a `Result[Unit, E]` binds `u: Unit`. A generic case stores a `Unit` payload as an `object` (`unitStorageSlotType`); the binding's MSIL type is `void`, so `lowerPatTest` refused it ("a binding whose type V is not the scrutinee's O", eight functions, among them every `WsRegistry` method over `Result[Unit, String]`).

## Decision

A binding of type `Unit` over a payload slot of type `object` declares no local, and a read of a local of type `Unit` emits nothing; a construction that stores such a value (`Ok(u)`) already pushes `null` for the `object` slot (`lowerGenericFieldValue`). A `Unit` binding over any other slot type stays a counted fallback.

## Verification

`scripts/ci/msil-via-tir/unitpayload.l`; output identical to the AST build, every function lowered from TIR.
