# Native type layouts from typed declarations (#8894 slice 3, part 1, D1620)

The native backend lays out non-generic records, unions, protected, distinct and opaque types and `extern func`
declarations from the typed IR's declarations (D1615), for packages of the build and for prebuilt libraries. The
emitted LLVM IR is unchanged. Generic types, interfaces and function signatures still read the AST.
