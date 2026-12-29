# Regression tests for #9224 and #4601

Neither reproduces on current main (MSIL bodies lower from the typed IR, D1073):

- #9224: a generic record built with a lambda field is instantiated at its use, not as `<object, object>`.
- #4601: an unannotated `newList()` local keeps its own element type, including when the function returns it and holds
  an unrelated one.

`expected_type_inference_self_test.l` and `generic_arg_collection_ctor_self_test.l` pin both on all three targets.

The #9224 test declares a generic record called `Program`, which exposed invalid IL: the record's `Equals` override named
the class without its arity suffix, so it resolved to the package's own `<Package>.Program` class. Fixed in
`buildStructuralEqualityOverridesMsil`.
