# D1132: the JVM TIR lowering lowers `for` over any host `Iterable`, `toString` of a host object and the remaining compound updates

Status: accepted (docs/70 phase 4b).

- `for x in c` over a host class the checker let a loop iterate (it is an `Iterable`, D302, #7809: a raw `ArrayList`, a `Path`, a call result such as `Collections.unmodifiableList(xs)`) uses the class's `Iterator`; the loop variable has the type the checker gave it from the class's generic signature and each element is cast to it. `Set`, `List`, the map views and `KeySetView` were already known by their arguments (D1101, D1130).
- `toString(x)` of a host object is `String.valueOf(Object)`, the host's own `toString()`.
- `xs[i] op= v` on an `array[N, T]` of a non-primitive element (an `ArrayList`) is a list update with the index checked against `0 ..< N`; `box.value op= v` on a field of a generic record whose slot is an `Object` unerases the field to its type, combines it with the value and boxes it back.
- A call of a wire's generated factory (`App.bootstrap(provided...)` and the accessor of an exposed binding, `IoWire`) is an `invokestatic` of the wire's class, from the code generator's `<Wire>.<member>` registry (`wireMember` lookup).

Covered by `scripts/ci/jvm-via-tir/hostiter.l`, `wires.l`, `wire_di_self_test.l`, `wire_templates_self_test.l`, `extern_iter_jvm_self_test.l`, `slice_fastpath_self_test.l` and `long_store_widen_self_test.l` under the TIR switch.
