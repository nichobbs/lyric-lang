# MSIL on TIR: generic interfaces of other packages of the build (docs/70 phase 5b part 4, D1350)

A parameter, argument or local of a generic interface declared in another package of the same build (`Holder[Int]`) and a call through it lower from TIR on dotnet, as those of a restored interface did since D1348: `genericIfaceArity` holds every generic interface of the build and of the restored packages. Pinned by `scripts/ci/msil-via-tir-bundle-generics/`, run by `scripts/ci/msil-via-tir-restored-e2e.sh`.

D1351 (#9952): a member of a generic record of another package called at two instantiations in one function no longer fails with `I0003`; the builder records the member from its declaration. D1352: an instance homed outside the build is counted in the census instead of dropped. Fixtures: `msil-via-tir-restored-e2e.sh` (`Box[Int]` and `Box[String]`) and `scripts/ci/jvm-via-tir/twoinst/`.
