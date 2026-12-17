# MSIL on TIR: a strict package builds no erased member for a method with type parameters of its own (docs/70 phase 4c part 33, D1485)

`Lyric.Pipeline.pipeDropErasedOwnMembers` removes the in-body methods with type parameters of their own from a generic record in a strict MSIL package, after the package's contract is embedded (the contract keeps them for a consumer's `Tir.Mono` instance). The fallback "an erased member with type parameters of its own" can no longer arise there. Pinned by `scripts/ci/msil-via-tir-erased-member-e2e.sh` (library plus an application that calls the member at `Int` and `String` through the restored layout).

D1486: a program whose `main` takes parameters (`func main(args: in slice[String]): Int`) no longer draws the strict refusal "a hidden export on which the function list and the AST rule disagree": the AST rule now excludes `main` at any arity, as the function list (`function_list.l`) and the JVM do. Pinned by `scripts/ci/msil-via-tir/main_args.l`.
