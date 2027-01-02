# D1734: the name of a range-checked position is part of the typed IR (#8613)

**Status:** accepted; implemented. Follows D1724.

## Context

`rangeCheckSites` and `rangeCompoundSites` were keyed by source span and copied into `PipelineOptions.rangeSubjectsOut`, which each backend looked up by the span of the node it lowered, falling back to the one recorded span a node's span enclosed. Node ids cannot replace the span key there: they are numbered per file, so a body carried from another package, or an instance `Lyric.Tir.Mono` wrote, would read another file's entry.

## Decision

The checker records the subject by node (`SymbolTable.rangeCheckSites`, `rangeCompoundSites`, now keyed by `NodeId`) and `Lyric.Tir.Build` writes it into the IR: `ConvKind.CvRangeCheck(subject)` and `TPlace.rangeSubject`. The backends read it from the node they lower; `rangeSubjectsOut` and the span lookups are gone. `CvRangeCheck(None)` is a position the checker names nothing for, which a backend names itself, or, for a plain call argument, leaves to the callee's own check.

Interface format 23 records the subject with a carried body; an older file reads as naming nothing. The surface version is unchanged, so the hashes that compare two builds do not move.
