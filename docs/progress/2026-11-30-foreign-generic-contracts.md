# A contract on another package's generic function is enforced (docs/70 phase 3c, D928)

## What shipped

- `requires:` and `ensures:` on a generic function declared in another package are enforced in the consumer's specialisation on `--target dotnet` and `--target jvm` (#9484). Before, the specialised copy was made from the unelaborated source and carried no check; the same function in its own package, and a non-generic function of another package, were enforced.
- `Lyric.Pipeline.elaborateImportedGenerics` elaborates each imported generic with clauses before mono, named for the declaring package, and contract metadata now carries a generic's `requires:`/`ensures:` in front of its body so a restored package's specialisations have them. Native (own instantiation from elaborated items) is unchanged.
- `lyric-compiler/fixtures/generic_contract_cross_package` pins it on both targets in `scripts/ci/test-multi-package-examples.sh`.
