//! spawns.l - `scope`, `spawn` and the handles `await` joins, and the blocking `await` from a plain function, lowered from TIR on
//! dotnet (docs/70 phase 4c, D1090).  On MSIL `spawn e` starts the call's task and the handle is that `Task`; `await handle` is
//! the awaiter protocol of any other await (a suspension in an async function, a blocking `GetResult` in a plain one).
//! `msil-via-tir-e2e.sh` runs it both ways.
package SpawnsViaTirMsil

async func doubleIt(x: Int): Int {
  x * 2
}

async func shout(s: String): String {
  s + "!"
}

async func note(s: String): Unit {
  println(s)
}

async func sumDoubles(a: Int, b: Int): Int {
  scope {
    val ta = spawn doubleIt(a)
    val tb = spawn doubleIt(b)
    return await ta + await tb
  }
}

async func fallOff(a: Int): Int {
  var r = 0
  scope {
    val t = spawn doubleIt(a)
    r = await t
  }
  r + 1
}

async func reference(): String {
  scope {
    val t = spawn shout("hey")
    return await t
  }
}

async func unitTask(): Int {
  scope {
    val t = spawn note("spawned")
    val u = spawn doubleIt(21)
    await t
    return await u
  }
}

async func reassign(): Int {
  var total = 0
  scope {
    var t = spawn doubleIt(1)
    total = total + await t
    t = spawn doubleIt(10)
    total = total + await t
  }
  total
}

func plain(n: Int): Int {
  val a = await doubleIt(n)
  val b = await doubleIt(a)
  a + b
}

func plainUnit(): Unit {
  await note("blocking")
}

func plainSpawn(n: Int): Int {
  scope {
    val t = spawn doubleIt(n)
    return await t
  }
}

func main(): Unit {
  println(await sumDoubles(3, 4))
  println(await fallOff(5))
  println(await reference())
  println(await unitTask())
  println(await reassign())
  println(plain(3))
  plainUnit()
  println(plainSpawn(8))
  println(await shout("main"))
}
