# `.new()` on a generic host struct (#10646)

On `--target dotnet`, `Nullable<T>`, `KeyValuePair<K, V>` and other generic host
structs could not be constructed (`I0004`): the constructor's type arguments were
read from the result type only for classes. A struct's are now read the same way
and the value is boxed like any other result of the type (D1465).
