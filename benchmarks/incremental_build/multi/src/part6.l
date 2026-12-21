package BenchMulti

import Std.Core

pub func m6_0(x: in Int): Int
  requires: x >= 0 and x <= 1000
  ensures: result >= 0
{
  var acc = x
  var k = 0
  while k < 10 {
    acc = acc + k * 19
    k = k + 1
  }
  acc
}

pub func m6_1(x: in Int): Int
  requires: x >= 0 and x <= 1000
  ensures: result >= 0
{
  var acc = x
  var k = 0
  while k < 10 {
    acc = acc + k * 20
    k = k + 1
  }
  acc
}

pub func m6_2(x: in Int): Int
  requires: x >= 0 and x <= 1000
  ensures: result >= 0
{
  var acc = x
  var k = 0
  while k < 10 {
    acc = acc + k * 21
    k = k + 1
  }
  acc
}
