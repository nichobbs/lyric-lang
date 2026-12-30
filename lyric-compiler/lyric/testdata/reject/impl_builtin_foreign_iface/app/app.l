package Orphan.App

import Orphan.Iface

impl Greeter for Int {
  func greet(self: in Int): String = toString(self)
}

func main(): Int = 0
