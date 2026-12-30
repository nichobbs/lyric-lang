package Clash.App

import Clash.Lib

interface Greeter {
  func greet(): String
}

impl Greeter for Tag {
  func greet(): String = self.label
}

func main(): Int = 0
