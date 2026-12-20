# D1403 - the census of strict mode for every MSIL package, and its backlog (docs/70 phase 4c part 19)

**Status:** shipped (the default of D1317 is kept; `LYRIC_MSIL_TIR_STRICT=1` is the way to ask for every package)

The census that was to gate making `TirLower.strictFor` true for every package found that the corpus is not clean, so the default stays what D1317 made it: on for the toolchain's own packages (`Std.*`, `Lyric.*`, `Msil.*`, `Jvm.*`, without their tests), off for any other package, `=1` for every package, `=0` for none. Flipping it would have turned the AST fallback of working programs into I0004 build errors.

What the census found, filed as one issue per class (each lists its files and counts; a class leaves the backlog by lowering it):
- Libraries and examples: every `lyric-*` library's tests and every single-file example give the same results with `LYRIC_MSIL_TIR_STRICT=1` as with `=0` (`lyric-stdlib` fails in both, unrelated). The findings that were in the way are fixed: #10013 (D1400), #10014 (D1385), #10015 and #10016 (D1384), #10032 (D1405).
- The compiler's 554 self-tests: 105 refuse something under strict mode: generic calls and operators in generic bodies #10043, async state machine shapes (including "more state-machine fields than Pass 1 predicted", found in `lyric-search`) #10044, fixed-size array and buffer types #10045, extern and host types #10046, builtins and patterns #10047, Tir.Build I0002 gaps #10048.
- Found by CI on the fixture packages the self-tests build: a compound assignment to a refined (range-typed) place #10049, a widening of Nat to Long #10050, user-defined operators through bounded generics and fixed-size-array and opaque types in the restored-dependency fixtures (#10043, #10045).

A compound assignment to a `Map` element (`m[k] += v`) lowers from the typed IR (`lowerMapElemCompound`, fixture `map_compound.l`), found by that census. The fixtures of `msil-via-tir-e2e.sh` and `scripts/ci/msil-skip-ast-mono-e2e.sh` (every `lyric-*` manifest built strict) keep checking what is covered.

The flip, and with it the deletion of the MSIL AST lowering (#8613), waits for those issues to close. The earlier attempt to flip with a tolerated set (test packages and seven reasons) was dropped: a tolerated prefix such as "a call of a generic function" would also have weakened the toolchain packages that are strict today.
