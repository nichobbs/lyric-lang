# MSIL on TIR: generic interfaces of other packages of the build (docs/70 phase 5b part 4, D1350)

A parameter, argument or local of a generic interface declared in another package of the same build (`Holder[Int]`) and a call through it lower from TIR on dotnet, as those of a restored interface did since D1348: `genericIfaceArity` holds every generic interface of the build and of the restored packages. Pinned by `scripts/ci/msil-via-tir-bundle-generics/`, run by `scripts/ci/msil-via-tir-restored-e2e.sh`.
