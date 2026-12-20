# A typed `pub val` of a restored dotnet package is readable by its dependents (D1534, #9071)

Contract metadata now carries every typed, unannotated `pub val` (a placeholder initialiser for the non-literal ones), and the MSIL consumer reads it as a static field of the producer's host class through a MemberRef. Closes the remaining half of #9071. Covered by the `pubval` case of `restored-dependency-codegen-e2e.sh` on both targets. An untyped non-literal `pub val` is still not exported.
