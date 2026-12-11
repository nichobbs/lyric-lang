# D1352: the MSIL TIR lowering counts an instance homed at a package the build does not emit (docs/70 phase 5b part 4)

**Status:** accepted; implemented. Extends D1349.

## Problem

`tirInstancesMsil` found no lowering environment for an instance whose home package the build does not emit, and added a fallback line to the census of the instances unit, which nothing prints. The instance was dropped and its callers fell back with "a call of a function the code generator does not know", which is how the nested carried generics of D1349 went unnoticed.

## Decision

The line is added to the census of the build's first unit (sorted by name), so the printed census and strict mode (`I0004`, the reason is not in `strictTolerated`) report it. The census line reads `an instance whose generic is declared in <package>, which the build does not emit`.

## Verification

The carried-generic legs (`msil-via-tir-restored-e2e.sh`, `private-helper-carry-e2e.sh`) have no such line since D1349.
