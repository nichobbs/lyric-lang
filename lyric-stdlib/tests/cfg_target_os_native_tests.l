@test_module
package Std.CfgTargetOsNativeTests

// `@cfg(target_os = ...)` on `test` blocks (#10596): the synthesised `main`
// has to leave out exactly the tests the native build erases.  Whatever the
// host, some of these are erased and some are kept.

@cfg(target_os = "linux")
test "runs on linux" {
  assert(true)
}

@cfg(not(target_os = "linux"))
test "runs off linux" {
  assert(true)
}

@cfg(target_os = "windows")
test "runs on windows" {
  assert(true)
}

@cfg(not(target_os = "windows"))
test "runs off windows" {
  assert(true)
}
