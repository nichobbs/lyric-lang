# JVM via-TIR: instances at extern types are found under the program's alias (docs/70 phase 3c, D1098)

The TIR key of an instance names an extern type argument by its host (`extern java.lang.Object`); the AST copy is named by the alias the program declared (`keepFirst__JObj`). `jvmBundleTirUnits` reads each unit's keys with the alias in place of the host (`TirLower.aliasExternArgs`), so such instances and their calls lower from TIR.
