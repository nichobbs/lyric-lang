# Restored `Self`-typed parameter defaults (#8076)

- A default of a parameter typed `Self` on a record method of another package is filled on dotnet and the JVM, from a restored library too.
- The checker accepts such a default in its declaring package, and the builder reads the parameter's type at the call in place of the recorded `Self` type.
- Covered by `restored_default_args_self_test.l`.
