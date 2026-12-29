# H2 fuzz: server scripts stay within the connection receive window (#10479)

The nightly stage-2 run found seed 36306736 failing `http_h2fuzz_tests.l`: the server script generator sent more than
65535 bytes of DATA with no credit from the server, so the engine correctly failed the connection with
`FLOW_CONTROL_ERROR`. The generator now respects the window, the failing seed is a fixed test, and a failure prints the
`LYRIC_H2_FUZZ_SEED` that replays it (it printed the generator seed, which includes the property's offset).
