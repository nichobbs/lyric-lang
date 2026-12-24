# Native prebuilt dependencies take their items from the interface

The native bridge still called `pipeRestoredCheckerItems`, deleted with the synthesised contract source (D1571), so stage 1 did not build on `main`. It now builds a prebuilt dependency's items with `pipeInterfaceItems` and `pipeCrossPackageItemsOf`, as the other bridges do.
