# Config fields typed by an alias work on every target (#8894, D1679)

`port: Port` in a `config` block, with `alias Port = Int` or a range alias, in the same or another package, now builds on dotnet and the JVM as it did on native (it was `G0009`). The alias is resolved by the resolver in the field's file scope, not matched by written name.
