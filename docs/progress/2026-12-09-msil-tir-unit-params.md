# `Unit` parameters and arguments lower from the typed IR on dotnet (docs/70 phase 4c part 16, D1311)

A `Unit` parameter is an `object` slot holding null (D271), a `Unit` argument is evaluated and followed by `ldnull`, and a generic function instanced at `Unit` has such a parameter. `unit_params.l` pins it in `msil-via-tir-e2e.sh`. Not async functions with a `Unit` parameter.
