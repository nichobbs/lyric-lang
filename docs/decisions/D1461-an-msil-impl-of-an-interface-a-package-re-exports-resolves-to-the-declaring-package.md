# D1461: an `impl` of a qualified interface name a package re-exports resolves to the declaring package's interface

**Status:** accepted; implemented.

## Context

`pub use P` re-exports `P`'s declarations as part of the re-exporting package's contract (docs/01 §9.3), and a consumer may name them through it: `impl Web.Worker for X` when `Web` has `pub use Web.Jobs` and `Web.Jobs` declares `Worker`. The MSIL `impl` lowering took a qualified interface name verbatim (`implIfaceNameMsil`), so the interface was looked up as `Web.Worker`, which is no type row of the dependency (`T0120`: "MPImpl interface type 'Web.Worker' has no TypeDef or TypeRef row"). A bare `impl Worker` already resolved through the scope tiers (`resolveTypeFqn`). The shape appeared when lyric-web's `Worker`, `RequestJob` and `AcceptLoop` moved to a leaf package, `Web.Jobs`, to break the `Web` and `Web.Kernel.Runtime` import cycle, and `examples/jobqueue` implements `Web.Worker`.

## Decision

- A qualified interface name whose qualifier is a package the implementing package imports, and which is no registered type's own FQN, resolves like a bare name: the interface the scope tiers pick for its last segment. A name that is a declared type's FQN, a host type's FQN (`System.IDisposable`) or whose qualifier is not an imported package (an alias) is taken as before.
- `scripts/ci/reexported-iface-impl-e2e.sh` pins it: a library with a leaf package and a re-exporting package, restored by an application whose `impl` names the interface through the re-exporting package, on dotnet and the JVM (`compiler-self-tests-batch.sh`). `examples/jobqueue` (`test-multi-package-examples.sh`) is the same shape against lyric-web.
- The JVM had the same gap: `constraintRefToJvmClass` took a qualified name verbatim, so the class `Rx/Facade/Greeter` did not exist (`ClassNotFoundException` when the application ran). `reexportedIfaceClassJvm` applies the same rule: a qualified name that is no declared interface's FQN (`~ifaceK~`), whose qualifier is a package the file imports, is the interface of that simple name the imported packages declare (`~lyriciface~`). A bare name already resolved this way. Native needed no change: it compiles the dependency from source as one program, and the script's application prints `hello ann` there (`scripts/ci/native-backend-self-tests.sh` runs the script for native).
