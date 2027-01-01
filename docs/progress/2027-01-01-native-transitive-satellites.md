# Published libraries reached through source dependencies

A `--target native` build, restore and test now link a published library that a path or workspace dependency uses, not
only one the project declares itself (#10642).
