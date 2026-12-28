# D1605: a proof substitutes an imported function's literal default (#10383)

Status: accepted; implemented. Narrows D1601's refusal.

An imported function with a defaulted parameter was not applied from source, and a call that omitted the argument was refused from an interface. A literal default is now substituted on both paths. A default that is not a literal may name what only the callee's package can read, so a call that omits it stays `V0033`.
