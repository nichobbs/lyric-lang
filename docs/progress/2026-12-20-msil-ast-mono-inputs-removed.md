# The MSIL bridge feeds the AST monomorphiser nothing (D1528)

Step 6 of the MSIL AST deletion: both `Msil.Bridge` entry points pass no generic functions to `pipeCheckAndMono` (it returns before the AST monomorphiser on this target), the nine collectors that built those lists are deleted, and an async instance `Tir.Mono` makes is always a state machine of its own: the join to an AST copy of the generic and its caches are deleted. Dead pipeline outputs the code generator no longer reads are not kept.

Coverage: the async generic fixtures of `scripts/ci/msil-via-tir/` and the project and restored e2e scripts. Open: step 7 (registries from the typed IR, `generic_carry.l`).
