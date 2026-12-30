# Native lambdas share the variables they capture (#10539)

- A captured `var` that anything assigns now lives in a reference-counted cell on `--target native`: the function and
  its lambdas read and write the same value, and a lambda can outlive the function. Before, a lambda that wrote a
  captured variable was refused (N0007), and one that only read it saw a stale copy after a later assignment (a silent
  wrong result).
- N0024 (a captured variable passed `out`/`inout` from a lambda) is gone: the argument is the variable itself.
- `lyric-mq`'s broker tests assign captured variables from the consumer lambda again (they had collected into a record).
