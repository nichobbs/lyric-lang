# D1591: the pipeline's specialisation re-check and the bridges' monomorphiser inputs are deleted (docs/70 phase 3c)

**Status:** accepted; implemented. Follows D1590, which left every backend skipping `Lyric.Mono`.

## Context

With `skipAstMono` set by all three bridges, everything `pipeCheckAndMono` did after that point, and everything a bridge did to feed the monomorphiser, was unreachable.

## Decision

- `pipeCheckAndMono` ends after the lowerings. The specialisation re-check (`recheckSpecs` and its origin-scope machinery), the recomputation of checker sites for another package's specialised bodies (`foreign*Sites`), the export of generics before lowering, and the elaboration of imported generics are deleted. `skipAstMono`, `pipeSkipsAstMono`, `collectGenericItems` and `foreignRecvClasses` go with them.
- `pipeCheckAndMono` and `pipeMiddleEnd` no longer take imported generic functions, and the JVM bridge no longer collects stdlib, restored or sibling generics for them.

## Not covered

`Lyric.Mono`'s specialisation engine is still compiled: `desugarCheckedFile`, which the pipeline still uses, shares its walker. Separating the two and deleting the engine is the next slice.

## What D1590 also changed on native

Once the AST copies stopped existing, the native code generator had to do what they had covered: it lowers value-generic instances and async generic instances from TIR, lays out value-generic records and unions that no AST specialisation declares, names free generic instances by argument types and positions as well as layouts, lowers the structural renderers of generic instances and roots the standard library functions they call, and counts its own generics' on-demand instances in the via-TIR census.
