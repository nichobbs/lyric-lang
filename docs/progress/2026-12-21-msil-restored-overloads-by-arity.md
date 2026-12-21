# MSIL: a restored package's functions that overload one name by arity are callable (D1556, #10273)

`registerRestoredFunc` registers each restored function under `<pkg>.<name>/<arity>` with the bare name as a first-wins alias, and `topLevelCalleeMsil` takes the arity registration, so an MSIL consumer can call every arity of an overloaded function of a restored package (it failed with `I0004` for all but the first). `linkage-restored-e2e.sh` covers it on both targets (`pad/1` and `pad/2`).
