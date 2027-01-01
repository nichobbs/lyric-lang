# The JVM links function and wire calls by symbol (#8894)

A `--target jvm` call of a function, an `extern func` or a wire's factory method takes its owner, method name and descriptor from the typed IR's declaration of that symbol, instead of from a registry keyed by name that the code generator built from the AST. A call of one of several functions of one name and arity now links to the one the checker chose: `mixed_overload_self_test.l` and the two cross-package default self-tests pass on the JVM. The registry keeps method signatures (`<class>#<method>`) only.
