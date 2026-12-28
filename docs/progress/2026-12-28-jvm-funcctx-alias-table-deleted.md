# The JVM body context no longer carries an alias table (docs/70 phase 4b, #8894)

`FuncCtx.aliasTargets` and the dead helpers around it are deleted (D1616). Header building still reads the per-file alias table.
