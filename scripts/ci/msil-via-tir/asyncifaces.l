//! asyncifaces.l - `await` of a call through an interface lowered from TIR on dotnet (docs/70 phase 4c, D1142): an `async`
//! interface method awaited from an `async func` (a suspension) and from `main` (a blocking await), with a value and a `Unit` result.
package AsyncIfacesViaTirMsil

pub interface Store {
  async func load(key: in Int): String
  async func save(key: in Int, value: in String): Unit
}

record Memory {
  tag: String
}

impl Store for Memory {
  async func load(key: in Int): String {
    self.tag + toString(key)
  }

  async func save(key: in Int, value: in String): Unit {
    println(self.tag + value)
  }
}

async func roundTrip(s: in Store, key: in Int): String {
  await s.save(key, "saved")
  val a = await s.load(key)
  val b = await s.load(key + 1)
  a + "," + b
}

func main(): Int {
  val store: Store = Memory(tag = "m")
  println(await roundTrip(store, 4))
  return 0
}
