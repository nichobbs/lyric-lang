# The contract metadata is no longer written (D1565 slice 6, D1574)

Both backends stopped writing `Lyric.Contract*` resources. `Lyric.ContractMeta`, `Lyric.ContractMetaEmit`, the default thunks, `lyric interface census` and T0218 are deleted; package interfaces are the only description a built library carries. A library built before interfaces is still refused with I0014, recognised by the name of its legacy resource.
