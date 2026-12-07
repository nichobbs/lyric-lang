# D1228: a carried body's entries close over the types it names (docs/70 phase 5b, part 3 slice 4)

**Status:** accepted; implemented on the interface side. Extends D1175 and D1226. Asked for by 3c part 11 (Tir.Mono); no format change.

## Context

An `IfBody` carried the declarations the builder noted while building the body (`env.syms`: the callees, constructors and cases it named directly). A consumer that instantiates the body also needs the declarations of every type the body's nodes have, their fields (to read a field of an instantiated record) and the cases of their unions (to match one), none of which the builder notes unless the body names them as a symbol.

## Decision

1. After a body is built, the entries closure adds to `IfBody.entries`: the declaration of every type any node type of the body names, the types named by the function's parameters and result, and by every entry's signature, fields and value type; for each union or enum among them, every case (as the builder notes a case); transitively, with each symbol visited once. A symbol the builder already noted keeps its entry. Built-in types have no declaration and are left out.
2. A function that names a type only in its signature is covered: the closure starts from the parameter and result types too.
3. A callee's signature types are not followed: the callee is asked for from the provider itself when it is instantiated (D1211), and its own body's entries cover it.
4. No format change. The closure is computed once per package (a type index over the checker's tables); the census stays at parity (compiler bundle 115 of 115).
