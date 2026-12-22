# A host static call the platform does not declare is T0119, and the JVM stdlib jar states its JDK floor

`main`'s Benchmarks jobs run the runner's default JDK 17, where `java.lang.Thread.startVirtualThread` (used by the JVM stdlib kernels, D1559) does not exist. The build failed with `I0002` ("the checker gave no usable type"), as did any unknown host static call on either target. The typed-IR builder now reports `T0119` naming the member, the class and, on the JVM, the JDK it read. `scripts/stage-selfhosted-stdlib.sh` checks for JDK 21 or later before building anything.

The workflows that build the jar without `setup-java` 21 (`bench.yml`, `incremental-bench.yml`, `book.yml`) still need it.
