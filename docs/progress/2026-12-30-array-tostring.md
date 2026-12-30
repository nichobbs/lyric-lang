# `toString` of a fixed array (#8652 item 1)

`toString`, interpolation and `println` of an `array[N, T]`, alone, inside a record or through a generic function, now
render as `[a, b]` on every target. They failed to build.
