# Generic host class aliases work on .NET (#10387, D1675)

- `Stack<T>`, `Queue<T>` and other generic host class aliases are constructed at their type arguments, by an `@externTarget` constructor or `.new()`; both failed at run time before.
- A record element type (`Stack<Item>`) resolves too.
- Covered by `generic_extern_self_test.l`.
- A missed `TryGetValue` on such a value writes the type's default to the `out` argument.
