# MSIL builds a function the typed IR holds as a header, with no AST body and no lifted lambdas (D1515)

`lowerFuncHeaderMsil` replaces the AST lowering of a plain function whose body the typed IR holds; `liftLambdasMsil` and `computeLambdaBasesMsil` skip such functions through one predicate (`tirOwnedItemMsil`), so no lambda stub or predicted row exists for them, and a project build makes the bundle's typed IR before lifting. Records, `impl` blocks, protected types, interfaces, async functions and generators are step 4b.
