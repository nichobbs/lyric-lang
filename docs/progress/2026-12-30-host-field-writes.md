# Writes to public host fields on dotnet and the JVM (#9164, D1674)

`x.Field = v` and `x.Field op= v` on a public instance field of an `extern type` value now build (`stfld`, `putfield`); both backends refused them. `readonly`/`final`, `const`, static and (on dotnet) value-type fields are still refused. Covered by `auto_ffi_self_test.l`, `auto_ffi_jvm_self_test.l` and the `host_field_write` run check of `tir-builder-shapes-e2e.sh`.
