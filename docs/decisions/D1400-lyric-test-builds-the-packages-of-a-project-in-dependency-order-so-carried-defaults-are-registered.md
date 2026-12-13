# D1400 - `lyric test` builds the packages of a project in dependency order, so the defaults a package's interface carries are registered before its dependents are built

**Status:** shipped

## Decision

A call that leaves out a defaulted record field or parameter of another package takes the default the declaring package's interface carries (D482, docs/70 §9.2): the consumer's TIR builder reads the typed expression from the interface and places it at the call. A package's interface is registered with the build when the package has been checked, so the packages of a project must be built after the packages they import.

`lyric-generator-sdk`'s tests failed under `LYRIC_MSIL_TIR_STRICT=1` with I0002 "the builder has no case for a default argument declared in another package" at every call that leaves out `TypeDescriptor.cases`, `FieldDescriptor.defaultSource` and the like (#10013). The interface does carry those defaults (`[]` and `None` included; `lyric interface dump` shows them). The cause was in `lyric test`: an entry that links the library's shared build falls back, when the linked build is refused, to compiling the library together with the entry, and `Lyric.Cli.cmdTest` listed the entry's package first and the library's after it. The entry's package was checked with no interface registered, so its defaults were not found, and the builder counted the call. Here the linked build was refused because the typed IR does not lower `slice.toArray` yet (I0004, the strict-for-every-package work), which is why the symptom needed strict mode.

The fallback now lists the library packages in manifest order and the entry's package after them, or in place of the library package it merges into. When a library package declares a `main` of its own the entry stays first, because entry-point selection is positional (the first package declaring `main` wins, #2885) and the library's `main` must stay ignored; that shape keeps the old order and so the old limitation, tracked in #10025 (the project front ends of the three bridges should visit packages in dependency order whatever order the list is in). No interface format or builder change: the builder was right to count a call whose dependency's interface was not registered.

`iface_build_self_test.l` now pins that a `[]` field default is recorded with its expression, and `lyric interface dump` and `dumpIface` print a record field's default expression instead of `<default>` (parameters already did), so the round-trip check of an interface covers field defaults too.

## Tests

`scripts/ci/test-package-order-e2e.sh` runs `lyric test` under strict mode on a two-package project whose merged `@test_module` leaves out another package's `[]`, `None` and literal defaults (dotnet and JVM in `ci.yml`, native in the native lane; the case where a library package declares `main` runs on dotnet and JVM only, native fails there for a separate reason, #10026). `default_arg_cross_package_self_test.l` (dotnet restored DLL and JVM) and `default_arg_cross_package_native_self_test.l` (native) build a library and a consumer that leaves defaulted fields and parameters out and run it.

## Consequences

`lyric-generator-sdk`'s tests no longer report I0002 under strict mode. They still stop on I0004 for `slice.toArray`, a lowering gap of the strict-for-every-package work that is not part of this decision.
