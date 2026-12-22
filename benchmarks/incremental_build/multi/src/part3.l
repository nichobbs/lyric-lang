package BenchMulti

import Std.Core

pub func m3_0(x: in Int): Int
  requires: x >= 0 and x <= 1000
  ensures: result >= 0
{
  var acc = x
  var k = 0
  while k < 10 {
    acc = acc + k * 10
    k = k + 1
  }
  acc
}

pub func m3_1(x: in Int): Int
  requires: x >= 0 and x <= 1000
  ensures: result >= 0
{
  var acc = x
  var k = 0
  while k < 10 {
    acc = acc + k * 11
    k = k + 1
  }
  acc
}

pub func m3_2(x: in Int): Int
  requires: x >= 0 and x <= 1000
  ensures: result >= 0
{
  var acc = x
  var k = 0
  while k < 10 {
    acc = acc + k * 12
    k = k + 1
  }
  acc
}
