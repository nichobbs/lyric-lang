# 6b part 1 review nits (D1179 follow-ups)

docs/70 phase 6b, part 2. A direct call of another package's function is reported once, not also as a value (`verifier_iface_self_test.l`); the self-test builds its caller and value fixtures from one `fnWithBody`; `scripts/ci/prove-imported-interface.sh` section 7 says it exercises only the by-name spelling; `Lyric.Verifier.dischargedFunctions` documents that a function with no goals is never Proven and the label shape it parses.
