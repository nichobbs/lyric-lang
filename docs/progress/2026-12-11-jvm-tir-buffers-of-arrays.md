# JVM on TIR: a buffer of arrays and an array of buffers (docs/70 phase 4b part 17, D1337)

A buffer of arrays copies its rows when its storage becomes private, an array of buffers shares each buffer when the array is copied, and a write through a buffer's array element makes the buffer private first; the two tolerated prefixes (`a buffer of arrays`, `a copy of an array of buffers`) are removed. Fixture `bufarrays.l`.
