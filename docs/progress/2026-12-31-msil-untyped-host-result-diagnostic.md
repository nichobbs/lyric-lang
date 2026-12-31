# A host result with no Lyric type is T0275, not an internal error (#10541, step 1)

- On `--target dotnet`, using a member of a generic host method's result, a generic host type or a `Nullable<T>` failed with `I0002`. It is now `T0275`, naming the host member.
- Step 1 only: giving those results typed forms is the rest of #10541.
- Covered by `msil_codegen_diag_self_test.l`.
