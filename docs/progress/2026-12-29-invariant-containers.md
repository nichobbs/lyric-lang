# Record invariants inside Option, Result, tuples and union payloads

- #7222: a public boundary re-checks invariants of values held in `Option`, `Result`,
  tuples and union payloads on dotnet, JVM and native. Collections and recursive union
  payloads are unchecked by rule (D1652).
