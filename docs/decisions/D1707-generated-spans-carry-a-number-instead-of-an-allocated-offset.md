# D1707: a generated span carries its cause's position and a number, not an allocated offset (docs/70 phase 3b)

**Status:** accepted; implemented. Supersedes D960's deferral of the span cleanup, and D370 item 4's condition that the checker's tables be keyed by `NodeId` first (#8613).

## Context

The checker records sites in tables keyed by `spanKey`, so every node an expansion pass generates needs a key of its own. `Lyric.Expand` gave each one an invented offset beyond the end of the package, which D960 kept until those tables were re-keyed by `NodeId`. The invented offsets also meant a generated node did not say where it came from except through the `origins` map.

## Decision

`Span` gains `gen: Int`, zero for parsed source. A generated node takes the positions of the declaration that caused it (or, for advice copied from an aspect, its own source position) and a non-zero `gen`. `spanKey`, `sameSpan`, and the new `spanTag` (the form used inside synthesized names) include `gen`, so a generated node never shares a key or a name with a source node.

`gen` is assigned in one place, `Lyric.Expand.freshSpan`, as the count of the pass's `origins` map plus a number for the pass. Derives, the weaver and entry points share a build's map, so the count runs on across them and across packages. The passes with a map of their own (stubbable, the two interface-default passes, impl adapters, projectable) each take their own pass number. Within a pass, two nodes from the same cause are recorded in the same map and so differ in `gen`; nodes from different causes differ in offsets, as source nodes do. So every span-keyed table stays unique.

`gen` depends only on the build's input and the pass order, not on what the process compiled before. It reaches output only through synthesized local names, which are therefore the same from run to run. Nothing is global, so a long-lived process (the language server, `lyric test`, the REPL) has nothing to reset, overflow or leak between compilations.

Code that builds a key or a name from a span must use `spanKey` or `spanTag`, never the offsets alone.

This does not reach D370's end state, in which the checker's tables are keyed by `NodeId` and a generated node needs no number of its own. The re-key stays open (#8613).

## Consequences

- The offset allocator is gone. `generatedSpanBase` remains only for `shiftGenerated`, which places separately parsed text.
- Diagnostics are unchanged: `relocateDiagnostics` still reports generated code at its cause, and no diagnostic, interface or debug output prints `gen`.
- Re-keying the checker's span-keyed tables by `NodeId` remains a docs/70 item (#8613). It is no longer a condition for removing `synSpan()`.
- The weaver's `synSpan()` is to be removed in a following PR: a woven node will take a placeholder, its cause's positions with column 0, until `freshSpan` numbers it, so line tables stay unchanged.
