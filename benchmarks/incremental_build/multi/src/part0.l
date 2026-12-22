package BenchMulti

import Std.Core

pub func m0_0(x: in Int): Int
  requires: x >= 0 and x <= 1000
  ensures: result >= 0
{
  var acc = x
  var k = 0
  while k < 10 {
    acc = acc + k * 1
    k = k + 1
  }
  acc
}

pub func m0_1(x: in Int): Int
  requires: x >= 0 and x <= 1000
  ensures: result >= 0
{
  var acc = x
  var k = 0
  while k < 10 {
    acc = acc + k * 2
    k = k + 1
  }
  acc
}

pub func m0_2(x: in Int): Int
  requires: x >= 0 and x <= 1000
  ensures: result >= 0
{
  var acc = x
  var k = 0
  while k < 10 {
    acc = acc + k * 3
    k = k + 1
  }
  acc
}
