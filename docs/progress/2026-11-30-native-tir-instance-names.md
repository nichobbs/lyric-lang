# Native TIR instance names no longer rest on the AST spelling when it collides (docs/70 phase 4a, D907)

## What shipped

- A generic instance whose AST monomorphiser name (`name__Msg`, the bare spelling of its arguments) is shared by more than one instance no longer borrows the AST copy; both are instantiated under names built from the full type layouts.
- Finding: the sharing is an AST-path bug (one copy for two same-named types of different packages), silent when the types have the same representation.
- Fixture: `scripts/ci/native-via-tir/instnames/`, run by `native-via-tir-e2e.sh`.
