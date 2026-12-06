# D1132: the JVM TIR lowering lowers `toString` of a host object, the remaining compound updates and wire calls

Status: accepted (docs/70 phase 4b).

- `for x in c` over a host class that is not one the lowering knows by its type arguments (a raw `ArrayList`, a `Path`, a user's `Iterable`) stays on the AST path: the loop closes an `AutoCloseable` iterator on every way out of it (D143, `for_loop_dispose_extern_jvm_self_test.l`), which the TIR lowering does not yet do.
- `toString(x)` of a host object is `String.valueOf(Object)`, the host's own `toString()`.
- `xs[i] op= v` on an `array[N, T]` of a non-primitive element (an `ArrayList`) is a list update with the index checked against `0 ..< N`; `box.value op= v` on a field of a generic record whose slot is an `Object` unerases the field to its type, combines it with the value and boxes it back.
- A call of a wire's generated factory (`App.bootstrap(provided...)` and the accessor of an exposed binding, `IoWire`) is an `invokestatic` of the wire's class, from the code generator's `<Wire>.<member>` registry (`wireMember` lookup).

Covered by `scripts/ci/jvm-via-tir/hostiter.l`, `wires.l`, `wire_di_self_test.l`, `wire_templates_self_test.l`, `extern_iter_jvm_self_test.l`, `slice_fastpath_self_test.l` and `long_store_widen_self_test.l` under the TIR switch.
