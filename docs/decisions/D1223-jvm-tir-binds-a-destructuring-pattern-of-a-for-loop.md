# D1223 - JVM TIR binds a destructuring pattern of a `for` loop

**Status:** shipped

`for (a, b) in pairs` and `for ((a, b), c) in items` (the language allows a name, `_` and a tuple of those, T0112) were a fallback of the JVM TIR lowering ("a for loop pattern", 12 functions in the local census, 10 in `tuple_pattern_binding_self_test.l`): the five element-yielding loops (a `List`, a typed or boxed array, a generator, an iterable, a map) stored the element into the loop variable's slot and accepted only a plain name or `_` as the pattern. `Jvm.TirLower.loopDeclSlot` gives a plain binding its own slot as before and any other pattern a temporary; `loopBindPattern` then, once per iteration after the element is stored, binds the pattern's names from the temporary with the irrefutable test a destructuring `val` uses (`lowerPatTest`, its mismatch label leading to a trap). The counter loop over a range keeps its own slot (its variable is the counter).

Pinned by `scripts/ci/jvm-via-tir/forpattern.l` in `jvm-via-tir-e2e.sh` (5 of 5 functions lowered from TIR, output identical to the AST path: a pair, a nested pair, a pair with a `String`, a wildcard element with `continue`). `tuple_pattern_binding_self_test.l` goes from 10 fallbacks to 26 of 26 functions lowered from TIR.
