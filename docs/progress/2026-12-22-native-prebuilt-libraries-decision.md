# Prebuilt native libraries specced (D1564, docs/76, #10262)

The owner answered Q-NP-001 to Q-NP-009. docs/76 now specifies per-triple
archives with objects and ThinLTO bitcode, one satellite NuGet package per
triple with its publish, restore and lock rules, publisher-declared variants,
and a prebuilt stdlib for every triple. No code yet; phases N-P0 to N-P4 are in
docs/76 §12.
