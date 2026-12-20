# Native: async generic instances lower their own TIR body (D1077)

Docs/70 phase 4a, #9370 item 3. An async generic instance registers its declaration beside its AST copy's name, so its TIR body is lowered as a coroutine and the `no TIR body` census entry of `hoisted_literal_shape_self_test.l` clears.
