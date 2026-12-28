# A missing extern class is T0245, not an internal compiler error (#10356, #10369)

- Using a member of an `extern type` whose class cannot be found (a jar missing
  from `LYRIC_FFI_JARS`, or no such .NET type) ended in I0002 or I0004 on both
  targets. It is now T0245, naming the class and where it was looked for. The
  typed-IR builder reports it only where the build was already failing, so no
  program that compiled before is rejected. Covered by the
  `extern_missing_class_*` reject cases.
- #10369 (a `try` as the value of an `else if` branch reported as producing an
  unloadable assembly) did not reproduce: the reported code builds, verifies and
  runs with the 0.7.16, 0.7.17 and 0.7.19 seeds and a self-compiled compiler,
  with the catch path forced. The shape is now a runtime case in the dotnet and
  JVM `try`/`catch` self-tests.
