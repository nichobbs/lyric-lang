//! wires.l - a wire's generated factory, `App.bootstrap(provided...)` and the accessor of an exposed binding, called from TIR on the JVM
//! (docs/70 phase 4b, D1132).
package Fixtures.WiresViaTir

import Std.Core
import Std.Console as Console

record AppConfig {
  debug: Bool
}

record Logger {
  prefix: String
}

func makeLogger(debug: in Bool): Logger {
  if debug {
    Logger(prefix = "DEBUG")
  } else {
    Logger(prefix = "LOG")
  }
}

wire AppWire {
  @provided config: AppConfig
  singleton logger: Logger = makeLogger(config.debug)
  expose logger
}

func prefixFor(debug: in Bool): String {
  AppWire.bootstrap(AppConfig(debug = debug))
  AppWire.logger().prefix
}

func main(): Int {
  Console.println(prefixFor(false))
  Console.println(prefixFor(true))
  0
}
