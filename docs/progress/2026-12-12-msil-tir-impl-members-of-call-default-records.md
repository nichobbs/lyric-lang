# MSIL on TIR: the `impl` members of a record with a call default (docs/70 phase 4c part 20, D1376)

A call or an `await` of an `impl` member of a record whose field default is a call (the `Stubbable` `$impl` family of #9923) lowers from TIR: the MSIL environment no longer requires the builder's `isRecord` mark to find the class. Pinned by `scripts/ci/msil-via-tir/stub_impl_call.l`.
