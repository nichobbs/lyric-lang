# 2026-12-11: MSIL via-TIR lowers host-member calls; the census covers the compiler and standard library (D1134, D1135)

docs/70 phase 4c, part 7, slices 2 and 3. Static, instance, constructor and property-read calls of host members are planned by one code path shared with the AST lowering (`planResolvedAutoFfi`, `planResolvedInstanceAutoFfi`, `HostCallPlan`) and lowered from TIR with the arguments in place. A generic host method, a value-type receiver, a `Char` result, a member of a generic host type and a `Task` result in an async function remain counted fallbacks. `msil-via-tir-census.sh` also builds the compiler and standard library closure stage 2 emits. Fixture `scripts/ci/msil-via-tir/hostcalls.l`.

Slice 4 (D1136): tuples (`LyricTuple`), tuple patterns, destructuring `let`, union `==`/`!=`, `Map` element reads, `List.clear`, restored-package constants; fixture `scripts/ci/msil-via-tir/tuples.l`.

Slice 5 (D1137): assignments to instance and static host properties (`externSetterPlanMsil`, `hostSetterPlanMsil`).

Slice 6 (D1138): `s[i]` on a `String` with the surrogate guard; fixture `scripts/ci/msil-via-tir/stringindex.l`.

Slice 7 (D1139): `implies`; fixture `scripts/ci/msil-via-tir/implies.l`.
