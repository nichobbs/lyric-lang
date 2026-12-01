# A bare call of a sibling method is the method where a free function shares its name (#9577, D959)

The checker recorded the same-named free function as the callee of a bare sibling-method call, so the TIR builder, and a backend lowering from it, called the wrong function. The checker now leaves the by-name pick out when the enclosing type's method shadows it, so the member path records the method. Test: `tir_build_self_test.l`. The JVM TIR lowering's fallback for this shape (docs/70 phase 4b) can go once it merges.
