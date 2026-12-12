package StubImplCall

import Std.Core
import Std.Testing

func twice(x: in Int): Int { x * 2 }

pub interface Getter {
  func get(): Int
}

// A field whose default is a call, not a literal: the builder does not mark the record, and its `impl` members are still called on it.
pub record Box {
  v: Int = 1
  n: Int = twice(2)
}

impl Getter for Box {
  func get(): Int { self.v + self.n }
}

@stubbable
pub interface Repo {
  async func findById(id: in Int): String
  async func touch(id: in Int): Unit
}

func viaBox(b: in Box): Int { b.get() }

async func viaStub(r: in RepoStub): String {
  val a = await r.findById(1)
  await r.touch(2)
  a
}

func main(): Int {
  println(viaBox(Box(v = 3)))
  val r = RepoStub(findById_value = "found")
  println(await viaStub(r))
  0
}
