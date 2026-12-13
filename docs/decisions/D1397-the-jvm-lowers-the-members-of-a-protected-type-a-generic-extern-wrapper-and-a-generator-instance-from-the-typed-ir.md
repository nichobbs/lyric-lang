# D1397: the JVM lowers the members of a protected type, an instance of a generic extern wrapper and an instance of a generic async generator from the typed IR (docs/70 phase 4b part 21)

**Status:** accepted; implemented. D1304 stage 3 for four shapes, the condition 2 of #10007 (D1395): the seven files of `scripts/ci/jvm-generics-self-tests-batch.sh` that failed with `LYRIC_JVM_SKIP_AST_MONO=1` pass.

## Problem

With the AST monomorphiser skipped, seven files of the JVM generics batch failed. Four shapes, four causes:

1. **Protected-type members** (`generic_protected_calls`, `protected_iface_impl`): the members of a protected type were lowered from the AST only (`lowerProtectedMethod`). `Lyric.Mono` is what specialised a generic call at the type's parameter inside a member, so without it the member called a generic function that has no erased method (`NoClassDefFoundError` on the unsubstituted type parameter at run time).
2. **Generic extern wrappers** (`config_block_no_env_import`, `config_override`, every program that imports `Std.Environment`): `dropGenericFunctionItems` dropped the generic `@externTarget` wrapper `Std.EnvironmentHost.newConcurrentMap[K, V]` with the other generic functions, but D1396's `hostInstanceCallee` calls "the generic's own wrapper, one erased method of its package's class". No such method existed, so the class initialiser of `Std.EnvironmentHost` failed with `NoSuchMethodError`. The fixture D1396 checked builds (it does not run the module value).
3. **Instances of generic async generators** (`generator_element_type`): `for x in each(xs)` of a generic generator had only the AST copy's generator class (`each__Pt`), which skipping the monomorphiser does not make.
4. **Instances at `Unit`** (`unit_value`): the callee of a closed instance took the instance's signature, where a `Unit` parameter is `void`; the instance itself declares it as an `Object` holding `null` (D271). And a helper only an instance's body asks for (`__lyricListToArr_J`, `value_generic_record`) was never emitted, because the package's helpers were emitted before the functions only the typed IR has were lowered.

## Decision

1. **A member of a protected type is lowered from the typed IR first** (`tirFirstProtectedMember`, `buildProtected`): the descriptor is derived from the declaration without lowering the body, `TirLower.tirTryMethod` is asked with the type as the owner, and the member is `ACC_SYNCHRONIZED` (#7363) as the AST path's is. The AST lowering runs only for a member the typed IR does not take.
2. **The pipeline keeps a generic `@externTarget` wrapper when the backend asks** (`MiddleEndOptions.keepGenericExternWrappers`, set by the JVM): `dropGenericFunctionItems` keeps the declaration, so the AST lowering emits the one erased wrapper method that every instance's call names. MSIL and native do not set it.
3. **A demanded instance of a generic async generator is lowered from the typed IR** (`lowerGeneratorInstance`, `TirLowerEnv.generatorInstances`): `tirOnlyFunctions` lowers it like any demanded closed instance, as the generator class's parts, and `Jvm.Codegen` emits the class and its static factory (`makeGeneratorFactoryOf`, which `makeGeneratorFactory` now shares) into the class of the unit that calls it. A `for` loop over the call links to that factory (`generatorInstanceCallee`).
4. **A closed instance's callee describes a `Unit` parameter as the `Object` the instance declares**, and **the functions only the typed IR has are lowered before the package's helper functions are emitted**, so a helper only they ask for exists.

## Verification

`scripts/ci/jvm-via-tir/` gains `envoverlay`, `protectedgenericcall`, `generatorgeneric`, `unitinstance` and `valuegenericprim`, each built with `LYRIC_JVM_SKIP_AST_MONO=1` by `scripts/ci/jvm-via-tir-e2e.sh` (`check_skip_fixture`): every function lowers from TIR, and the output is the AST path's and the specified one. The seven batch files pass with the switch on.

## Not decided

Making the switch the default and deleting the variable (#10007), and deleting the AST lowering (D1125).
