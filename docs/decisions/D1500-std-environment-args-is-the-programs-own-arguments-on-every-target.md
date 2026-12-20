# D1500 — `Std.Environment.args()` is the program's own arguments on every target (#9378)

**Status:** shipped

`args()` was documented as "the host convention, including whether argv0 appears". The hosts disagreed: `--target dotnet` returned the program's path first (`System.Environment.GetCommandLineArgs()`: the assembly under `dotnet exec`, the executable under an apphost), `--target native` returned `argv[0]` first, and `--target jvm` has no program path at all (the JDK hands `main` only the arguments), so `lyric run prog.l a b` showed `[path, a, b]` on two targets and `[a, b]` on the third, and a program could not index its own arguments portably (#9378).

**Decision.** `args()` returns the arguments the program was given and nothing else, on every target: `lyric run prog.l a b` and the built `prog a b` both give `["a", "b"]`, and no arguments gives an empty slice. The dotnet kernel (`_kernel/environment_host.l`) and the native kernel (`_kernel_native/environment_host.l`) drop the host's first element; the JVM already behaved so. The runtime (`lyric_args_get`) is unchanged: it still holds `argv[0]`, which the kernel strips.

Rejected: documenting the per-target difference only. The program's own path has no portable meaning (it is a DLL, a JAR-less launcher or an executable), and every caller that wanted the arguments had to know the target to index them. A program that wants its own path has `Std.Environment`'s other readers, or the host's API through an `extern type`.

This changes a `@stable` function's result on dotnet and native. Every caller in the repository was read and changed to match (`lyric-unicode` and `lyric-unicode-dict` tools, the window, access and customers examples, the breakout sample); callers that read the last argument or scan every argument needed nothing. `scripts/ci/program-args-e2e.sh` pins `lyric run` and the built artifact on dotnet, the JVM and native.
