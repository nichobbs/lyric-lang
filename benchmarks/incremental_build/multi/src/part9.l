package BenchMulti

import Std.Core

pub func m9_0(x: in Int): Int
  requires: x >= 0 and x <= 1000
  ensures: result >= 0
{
  var acc = x
  var k = 0
  while k < 10 {
    acc = acc + k * 28
    k = k + 1
  }
  acc
}

pub func m9_1(x: in Int): Int
  requires: x >= 0 and x <= 1000
  ensures: result >= 0
{
  var acc = x
  var k = 0
  while k < 10 {
    acc = acc + k * 29
    k = k + 1
  }
  acc
}

pub func m9_2(x: in Int): Int
  requires: x >= 0 and x <= 1000
  ensures: result >= 0
{
  var acc = x
  var k = 0
  while k < 10 {
    acc = acc + k * 30
    k = k + 1
  }
  acc
}

// EDIT-TARGET: the benchmark rewrites this literal between runs.
pub func edited(): Int {
  41
}
