package Orphan.App

import Orphan.Iface
import Orphan.Lib

impl Greeter for Tag {
  func greet(self: in Tag): String = self.label
}

func main(): Int = 0
