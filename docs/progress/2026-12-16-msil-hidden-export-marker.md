# MSIL hidden-export marker (D1205)

docs/70 phase 4c, part 11, slice 3. A top-level function without `pub` (not `main`, not `__`-prefixed, no annotation, not `async`, not a C binding) is marked with the package's `LyricHiddenAttribute`, the MSIL counterpart of D1222; MSIL already emitted every function public under its normal name. The attribute class and its constructor are counted in the method-row pre-pass so predicted tokens stay exact. Fixture `scripts/ci/msil-via-tir/hidden.l`. `hiddenEmitted` can now be true on MSIL for the carried-body provider.
