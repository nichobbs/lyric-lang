# MSIL on TIR: a call of an async function in a plain function (docs/70 phase 4c part 17, D1334)

A plain function (or an async generator) that calls an async function blocks on the task from TIR, as the AST lowering does, so it no longer falls back. Pinned by `scripts/ci/msil-via-tir/async_plain.l` and `async_unit.l`.
