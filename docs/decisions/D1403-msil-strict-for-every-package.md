# D1403 - MSIL strict mode is on for every package (docs/70 phase 4c part 19)

**Status:** shipped (completes D1317's removal condition; the census of D1384 and D1385 is clean)

`TirLower.strictFor` was true only for the toolchain's own packages (D1317); it is now true for every package unless `LYRIC_MSIL_TIR_STRICT=0`. A function that has a typed-IR body and that the lowering refuses is the build error I0004 naming the function and the construct, not an AST fallback, and every package skips the AST monomorphiser (D1383, D1393). The census that gated the change is the strict run of every library's tests, every single-file example, and the project, restored-dependency and bootstrap builds against the `=0` baseline. The tolerated reasons are unchanged (`strictTolerated`: "no TIR body", "an erased member with type parameters of its own", "an extern stub: no TIR body").

The census of the whole corpus under the new default found two more things, both fixed here. A compound assignment to an element of a `Map` (`m[k] += v`) had no typed-IR lowering (`lowerMapElemCompound`: the map, key and value once, the entry read, combined and stored with `set_Item`; fixture `map_compound.l`); the fixtures of `msil-via-tir-e2e.sh` that exist to show the AST fallback (`check_fallbacks`) now build with `LYRIC_MSIL_TIR_STRICT=0`.

Closed on the way: #10015, #10016 (D1384), #10014 (D1385), #10013 (D1400). `LYRIC_MSIL_TIR_STRICT=0` stays as the escape hatch until the MSIL AST lowering is deleted (its own decision, #8613), which is also when the `M0003|M0010` reject expectation is tightened to `M0010`.
