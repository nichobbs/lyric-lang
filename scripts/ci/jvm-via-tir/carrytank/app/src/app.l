package CarryTank.App

import CarryLib

pub func run(): Int {
  CarryLib.levelOf(CarryLib.consume(CarryLib.newTank("t", 10), 4))
}
