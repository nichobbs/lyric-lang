# Native signatures from the typed IR (#8894 slice 3, part 2a)

The native backend types function headers, `main`, module values, non-generic interface slots and protected
wrappers from the typed IR, and a prebuilt library's headers from its interface, instead of the AST (D1621).
Generic instantiation, `impl` targets and the removal of the
native alias pass remain.
