# MSIL builds a member the typed IR holds as a header, with no AST body and no lifted lambdas (D1516)

`lowerImplMethodHeaderMsil`, `lowerRecordMethodHeaderMsil` and `protectedEntryHeaderMsil` replace the AST lowering of an `impl` member, interface default, record method or protected entry whose body the typed IR holds; `liftLambdasMsil` and `computeLambdaBasesMsil` skip such members through one predicate (`tirOwnedMemberMsil`, over the pure finders `TirLower.tirFindMemberIn` and `tirFindProtectedMemberIn`). Async functions, generators and the dead-body machinery are step 4b-4 (D1517).
