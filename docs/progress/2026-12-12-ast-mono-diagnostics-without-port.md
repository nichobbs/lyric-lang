# The AST monomorphiser's other diagnostics need no port (docs/70 phase 4c part 19, D1311)

M0002-M0009 are accounted for (D1311): subsumed by the checker's `T0224` and the typed IR's `I0007`/`M0010`, artefacts of AST specialisation (`.copy` desugaring, re-checks of specialisations) or already removed (D393). New fixture `scripts/ci/msil-via-tir/generic_unsigned.l` (generic comparison and division at `UInt`/`ULong` past the sign bit, run both ways by `msil-via-tir-e2e.sh`).
