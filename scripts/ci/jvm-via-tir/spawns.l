//! spawns.l - `scope`, `spawn` and `await` of a handle lowered from TIR on the JVM (docs/70 phase 4b, D995): tasks run on a
//! virtual-thread executor that the scope closes (and so joins) on every way out, and `await` joins a handle.
package SpawnsViaTirJvm

import Std.Core
import Std.Console as Console

async func doubleIt(x: in Int): Int {
  return x * 2
}

async func tag(s: in String): String {
  return s + "!"
}

async func noop(x: in Int): Unit {
  let y = x
}

async func boom(x: in Int): Int {
  panic("task failed")
}

async func joinTwo(a: in Int, b: in Int): Int {
  scope {
    val ta = spawn doubleIt(a)
    val tb = spawn doubleIt(b)
    return await ta + await tb
  }
}

async func fallOff(a: in Int): Int {
  var r = 0
  scope {
    val t = spawn doubleIt(a)
    r = await t
  }
  r + 1
}

async func strings(): String {
  scope {
    val t = spawn tag("hi")
    return await t
  }
}

async func units(): Int {
  scope {
    val t = spawn noop(3)
    await t
  }
  7
}

async func failingInner(): Int {
  scope {
    val t = spawn boom(1)
    return await t
  }
}

func failing(): Int {
  var r = 0
  try {
    r = failingInner()
  } catch Bug {
    r = -1
  }
  r
}

func main(): Int {
  Console.println(toString(joinTwo(3, 4)))
  Console.println(toString(fallOff(5)))
  Console.println(strings())
  Console.println(toString(units()))
  Console.println(toString(failing()))
  0
}
