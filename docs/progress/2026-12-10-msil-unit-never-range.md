# MSIL on TIR: Unit parameters and arguments, a value that never exists, range-checked assignment to a local (docs/70 phase 3c part 14, D1284)

`Unit` parameters and arguments (D271), `CvFromNever` (no materialised value; a dead tail ends in a terminator) and `c = c + 1` on a range-typed local (the check names `<package>.<function> <variable>`) lower from TIR on dotnet, as on the JVM. Pinned by `unitparam.l`, `nevermatch.l` and `rangearith.l` in `msil-via-tir-e2e.sh`.
