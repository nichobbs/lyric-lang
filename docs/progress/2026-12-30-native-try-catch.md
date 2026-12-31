# Native `try` / `catch Bug`

`--target native` compiles `try` with `catch Bug`/`catch Exception` and `finally` (D1584, `N0041`).
`finally` also runs when a panic leaves the statement, and a `try` block may suspend its task.
`try_catch_tests.l` runs on dotnet, the JVM and native.
