//! asyncs.l - `async func`s lowered from TIR on dotnet (docs/70 phase 4c, D1087): the MoveNext body of the state machine
//! comes from TIR, with awaits, locals kept across suspensions, loops, branches and early returns; `msil-via-tir-e2e.sh`
//! runs it both ways.  `main` awaits from a plain function, which stays on the AST path.
package AsyncsViaTirMsil

async func tick(n: Int): Int {
  n + 1
}

async func shout(s: String): String {
  s + "!"
}

async func isBig(n: Long): Bool {
  n > 100i64
}

async func note(s: String): Unit {
  println(s)
}

async func twice(n: Int): Int {
  val a = await tick(n)
  val b = await tick(a)
  b * 2
}

async func sumTo(n: Int): Int {
  var s = 0
  var i = 0
  while i < n {
    i = i + 1
    s = s + i
  }
  s
}

async func loopy(n: Int): Int {
  var total = 0
  var i = 0
  while i < n {
    i = i + 1
    val v = await tick(i)
    total = total + v
  }
  total
}

async func nested(n: Int): Int {
  var count = 0
  for i in 0 ..< n {
    for j in 0 ..< n {
      val t = await tick(j)
      if (i + t) % 2 == 0 {
        count = count + 1
      }
    }
  }
  count
}

async func branchy(n: Int): String {
  if n > 2 {
    val s = await shout("big")
    return s
  }
  val t = await tick(n)
  "small " + toString(t)
}

async func flags(n: Long): String {
  val big = await isBig(n)
  await note("checked")
  if big {
    "yes"
  } else {
    "no"
  }
}

func main(): Unit {
  println(await twice(3))
  println(await sumTo(4))
  println(await loopy(3))
  println(await nested(3))
  println(await branchy(5))
  println(await branchy(1))
  println(await flags(500i64))
  println(await flags(5i64))
}
