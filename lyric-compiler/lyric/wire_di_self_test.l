//! Regression test for wire/DI: WMProvided, WMBind, cycle detection,
//! topological ordering (#1502).
//!
//! Also pins the addPackageTokens IWire MethodDef-token-reservation fix:
//! without it, IWire silently displaced the PE entry point by one row,
//! causing the test binary to exit 0 with no TAP output.
//!
//! Real bootstrap()-invoking assertions (#5020, #5022): the two JVM-side
//! blockers that made this file's `bootstrap()` call unusable are both
//! fixed — #5020 (registerStaticWireSig always registered `bootstrap` as
//! zero-arg, so any `@provided` member made every call site resolve
//! against the wrong descriptor) and #5022 (a record implementing an
//! interface with an empty-bodied method — this file's own
//! `WireConsoleLogger.log`, whose body is intentionally empty — failed
//! class load with `ClassFormatError: Arguments can't fit into locals`,
//! since `inferMaxLocals` only scanned load/store instructions and never
//! accounted for the parameter frame itself when the body touches none of
//! its parameters).
//!
//! CI wiring: BOTH targets. `--target dotnet` works since the #5021 fix
//! (D121): the MSIL backend now emits the JVM-parity wire ABI — one
//! host-class static field per exposed binding, `<Wire>_bootstrap`
//! storing them, one accessor per exposed binding — with
//! `<Wire>.bootstrap()` / accessor call sites resolving through the
//! static-call path via tokens registered in `addPackageTokens`.
@test_module
package Lyric.WireDISelfTest

import Std.Core
import Std.Testing

interface WireLogger {
  func log(msg: in String): Unit
}

record WireConsoleLogger {
  prefix: String
}

impl WireLogger for WireConsoleLogger {
  func log(msg: in String): Unit {
  }
}

record WireAppConfig {
  debug: Bool
}

func makeWireConsoleLogger(debug: in Bool): WireConsoleLogger {
  if debug {
    WireConsoleLogger(prefix = "DEBUG")
  } else {
    WireConsoleLogger(prefix = "LOG")
  }
}

wire TestWire {
  @provided config: WireAppConfig
  singleton logger: WireConsoleLogger = makeWireConsoleLogger(config.debug)
  expose logger
}

// `bootstrap()` re-runs every binding's init and re-`putstatic`s it on each
// call — there is no lazy-once guard — so each test below re-bootstraps with
// its own config before asserting, and the two tests' outcomes are
// order-independent regardless of execution order (#5028).
test "wire singleton is constructible" {
  TestWire.bootstrap(WireAppConfig(debug = false))
  val logger = TestWire.logger()
  assertEqual(logger.prefix, "LOG", "singleton constructed via non-debug provided config")
}

test "wire provided param referenced in singleton init" {
  TestWire.bootstrap(WireAppConfig(debug = true))
  val logger = TestWire.logger()
  assertEqual(logger.prefix, "DEBUG", "singleton init reads the @provided config's field")
}

protected type WireArgLog {
  var order: String = ""
  entry note(s: in String) {
    order = order + s
  }
  entry read(): String {
    return order
  }
}

func noteArg(log: in WireArgLog, tag: in String): String {
  log.note(tag)
  tag
}

wire NamedWire {
  @provided first: String
  @provided second: String
  singleton joined: String = first + second
  expose joined
}

// #10344: named `bootstrap` arguments go to their members, in any order, and are evaluated as written.
test "wire bootstrap takes named arguments in any order" {
  val log = WireArgLog()
  NamedWire.bootstrap(second = noteArg(log, "s"), first = noteArg(log, "f"))
  assertEqual(NamedWire.joined(), "fs", "each named argument fills its own member")
  assertEqual(log.read(), "sf", "arguments are evaluated in the order written")
}

test "wire bootstrap mixes a positional and a named argument" {
  NamedWire.bootstrap("a", second = "b")
  assertEqual(NamedWire.joined(), "ab", "the positional argument fills the first member")
}
