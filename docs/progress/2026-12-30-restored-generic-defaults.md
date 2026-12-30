# Restored generic defaults (#8076, D1677)

Generic functions' `None` defaults compile, and a restored consumer takes a generic `impl` method's own default. `Self`-typed and `[]` defaults over type parameters remain.
