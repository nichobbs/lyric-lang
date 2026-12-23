# A directory in `output_assembly` is no part of the assembly's name

Since D1531 a project build named its assembly after the whole of `[project].output_assembly` less its extension, so
`output_assembly = "out/Lib.dll"` built an assembly named `out/Lib`, and a consumer failed at run time with a
`FileNotFoundException` for `Lib`. The name is now the stem of the file name. v0.7.17 has the defect.

The JVM target is unaffected: a JAR is found by its file name. Pinned by `scripts/ci/build-output-name-e2e.sh`. `seed-built-dependency-e2e.sh` names its libraries without a
directory, since the seed that builds them may have the defect.
