# The JVM links imported values and enum cases from the typed IR (#8894)

A `--target jvm` read of another package's `val` takes its type from the typed IR's signatures, and an enum case from the typed declarations. The call registry's `val:` and enum keys, which nothing else read, are gone.
