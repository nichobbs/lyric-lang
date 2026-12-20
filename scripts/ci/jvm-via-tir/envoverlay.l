//! envoverlay.l - `Std.Environment.setVar` and a `config { }` block, which read `Std.EnvironmentHost.envOverlay`, a module value built by
//! the instance `newConcurrentMap[String, String]()` of a generic `@externTarget` wrapper (docs/70 phase 4b part 21, D1397): the package
//! keeps the generic wrapper, one erased method of its class, so the instance a call of the typed IR names has a method to call without
//! the AST monomorphiser's copy.
package EnvOverlayViaTir

import Std.Core
import Std.Console as Console
import Std.Environment

config Settings {
  port: Int = 7070
  host: String = "localhost"
}

func main(): Unit {
  setVar("LYRIC_FIXTURE_VAR", "set")
  Console.println(getVarOrDefault("LYRIC_FIXTURE_VAR", "unset"))
  Console.println(toString(Settings.port))
  Console.println(Settings.host)
}
