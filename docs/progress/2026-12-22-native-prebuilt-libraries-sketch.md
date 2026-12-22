# Design sketch for prebuilt native libraries (docs/76, #10262)

`docs/76-native-prebuilt-libraries-sketch.md` designs how `--target native`
consumes prebuilt Lyric libraries: per-triple static archives with their
interfaces in the same `.nupkg`, the separate-compilation changes the code
generator needs, ABI and dependency-drift checks, and a prebuilt native stdlib.
Unbacked sketch: no code and no decision record until Q-NP-001 to Q-NP-009 are
answered.
