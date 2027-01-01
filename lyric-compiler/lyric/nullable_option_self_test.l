@test_module
package Lyric.NullableOptionSelfTest

// A `T?` read as an `Option[T]` (D1711): implicitly wherever an `Option[T]` is
// expected, and explicitly with `.toOption()`, with `??` unchanged.  The
// values come from the host (an environment variable), which is where a `T?`
// comes from.  Native has no host that returns one, so only the missing value
// is run there.
import Std.Core
import Std.Testing

@cfg(target = "dotnet")
extern type HostEnv = "System.Environment"

@cfg(target = "jvm")
extern type HostEnv = "java.lang.System"

@cfg(target = "dotnet")
func hostEnv(name: in String): String? {
  HostEnv.GetEnvironmentVariable(name)
}

@cfg(target = "jvm")
func hostEnv(name: in String): String? {
  HostEnv.getenv(name)
}

@cfg(target = "native")
func hostEnv(name: in String): String? {
  default()
}

record Holder {
  value: Option[String]
}

record Reading {
  text: String?
}

func shown(o: in Option[String]): String {
  match o {
    case Some(s) -> "some " + s
    case None -> "none"
  }
}

func viaReturn(o: in String?): Option[String] {
  o
}

func viaBinding(o: in String?): String {
  val a: Option[String] = o
  shown(a)
}

func viaArgument(o: in String?): String {
  shown(o)
}

func viaField(o: in String?): String {
  shown(Holder(value = o).value)
}

func viaToOption(o: in String?): String {
  val a = o.toOption()
  shown(a)
}

func present[T](o: in Option[T]): Bool {
  isSome(o)
}

func viaGeneric(o: in String?): Bool {
  present(o)
}

func every(o: in String?): String {
  shown(viaReturn(o)) + "|" + viaBinding(o) + "|" + viaArgument(o) + "|" + viaField(o) + "|" + viaToOption(o) + "|" +
    toString(viaGeneric(o)) +
    "|" +
    (o ?? "fallback")
}

@cfg(not(target = "native"))
test "a present host value is Some at every Option position" {
  val path = hostEnv("PATH") ?? ""
  val some = "some " + path
  assertEqual(
    every(hostEnv("PATH")),
    some + "|" + some + "|" + some + "|" + some + "|" + some + "|true|" + path,
    "every position"
  )
}

test "a missing host value is None at every Option position" {
  assertEqual(
    every(hostEnv("LYRIC_NO_SUCH_VARIABLE_10617")),
    "none|none|none|none|none|false|fallback",
    "every position"
  )
}

// A present scalar `T?` comes from a host result that is a boxed scalar or
// null: `Integer.getInteger` on the JVM, `AppContext.GetData` on dotnet
// (#10630).
@cfg(target = "jvm")
extern type HostInteger = "java.lang.Integer"

@cfg(target = "jvm")
extern type HostProps = "java.lang.System"

@cfg(target = "jvm")
func hostInteger(name: in String): Int? {
  HostInteger.getInteger(name)
}

@cfg(target = "jvm")
test "a present scalar value is Some, and `??` gives it" {
  HostProps.setProperty("lyric.selftest.10617", "5")
  assertEqual(everyInt(hostInteger("lyric.selftest.10617")), "some 5|some 5|5", "a boxed scalar")
  assertEqual(everyInt(hostInteger("lyric.selftest.absent")), "none|none|7", "an absent one")
}

@cfg(target = "dotnet")
extern type HostContext = "System.AppContext"

@cfg(target = "dotnet")
func hostInteger(name: in String): Int? {
  HostContext.GetData(name)
}

@cfg(target = "dotnet")
test "a present scalar value is Some, and `??` gives it" {
  HostContext.SetData("lyric.selftest.10617", 5)
  assertEqual(everyInt(hostInteger("lyric.selftest.10617")), "some 5|some 5|5", "a boxed scalar")
  assertEqual(everyInt(hostInteger("lyric.selftest.absent")), "none|none|7", "an absent one")
}

// A nullable scalar has no native form yet (#10629).
@cfg(not(target = "native"))
func shownInt(o: in Option[Int]): String {
  match o {
    case Some(n) -> "some " + toString(n)
    case None -> "none"
  }
}

@cfg(not(target = "native"))
func everyInt(o: in Int?): String {
  val a = o.toOption()
  shownInt(o) + "|" + shownInt(a) + "|" + toString(o ?? 7)
}

@cfg(not(target = "native"))
test "a missing scalar value is None, and `??` gives the fallback" {
  val missing: Int? = default()
  assertEqual(everyInt(missing), "none|none|7", "a nullable scalar")
}

// A printed value holding a `T?` renders it as the `Option[T]` it converts to (#10619).
func printed(o: in String?): String {
  toString(Reading(text = o)) + " " + toString([o])
}

func expected(o: in String?): String {
  val a = o.toOption()
  "Reading(text = " + toString(a) + ") [" + toString(a) + "]"
}

@cfg(not(target = "native"))
test "a present host value inside a printed value is Some" {
  assertEqual(printed(hostEnv("PATH")), expected(hostEnv("PATH")), "record and slice")
  assert(printed(hostEnv("PATH")).startsWith("Reading(text = Some("))
}

test "a missing host value inside a printed value is None" {
  assertEqual(printed(hostEnv("LYRIC_NO_SUCH_VARIABLE_10619")), "Reading(text = None) [None]", "record and slice")
}
