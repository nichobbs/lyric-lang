//! async_func_values.l - an `async func` bound to a local and awaited through it, lowered from TIR on the JVM, where an async function is a
//! synchronous method (docs/44) and so its function value is an ordinary closure (D1410, #10034).  The AST path cannot build it (J008), so
//! `jvm-via-tir-e2e.sh` builds it from TIR only and asserts the output.
package AsyncFuncValuesViaTirJvm

async func fetchOne(): Int {
  return 7
}

async func add(a: Int, b: Int): Int {
  return a + b
}

async func note(s: String): Unit {
  println(s)
}

async func plain(): Int {
  val g = fetchOne
  val n = await g()
  val h = add
  return n + await h(2, 3)
}

async func viaValue[T](x: in T): T {
  val g = fetchOne
  val n = await g()
  println(n)
  return x
}

async func unitValue(): Unit {
  val f = note
  await f("unit value")
}

async func implicitAwait(): Int {
  val g = fetchOne
  val t = g()
  return t + 1
}

func main(): Int {
  println(await implicitAwait())
  println(await plain())
  println(await viaValue("a"))
  await unitValue()
  0
}
