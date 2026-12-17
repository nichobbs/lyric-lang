package VgenLib

pub record Vec[N: Nat] {
  var items: array[N, Int]

  func total(self: in Vec[N]): Int {
    var t = 0
    for x in items {
      t = t + x
    }
    t
  }

  func size(self: in Vec[N]): Int = N

  func doubled(self: in Vec[N]): Int = total() * 2
}

pub func Vec.at[N: Nat](self: in Vec[N], i: in Int): Int
  requires: i >= 0
{
  self.items[i]
}

pub union Path[N: Nat] {
  case Stops(ids: array[N, Int])
  case Closed
}

pub func Path.count[N: Nat](self: in Path[N]): Int {
  match self {
    case Stops(ids) -> ids.length
    case Closed -> 0
  }
}

pub func route2(a: in Int, b: in Int): Path[2] {
  val xs: array[2, Int] = [a, b]
  Stops(ids = xs)
}

pub func route3(a: in Int, b: in Int, c: in Int): Path[3] {
  val xs: array[3, Int] = [a, b, c]
  Stops(ids = xs)
}

pub record Flag {
  var on: Bool
}

pub func Flag.pick[T](self: in Flag, a: in T, b: in T): T {
  if self.on {
    a
  } else {
    b
  }
}
