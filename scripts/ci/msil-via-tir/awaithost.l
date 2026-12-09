//! awaithost.l - `await` of a host `Task` lowered from TIR on dotnet (docs/70 phase 4c part 15): `Std.Task.delay` returns the BCL `Task`, which the
//! checker types as the task itself, so the awaited value is the completed task's and nothing reads it.  In an async function (a state machine) and
//! in a plain one (a blocking `GetResult`).  `msil-via-tir-e2e.sh` runs it both ways.
package AwaitHostViaTirMsil

import Std.Task

async func pause(): Unit {
  await Std.Task.delay(1)
  ()
}

async func three(): Int {
  await Std.Task.delay(1)
  3
}

func blocking(): Int {
  await Std.Task.delay(1)
  4
}

func main(): Int {
  await pause()
  println(await three())
  println(blocking())
  return 0
}
