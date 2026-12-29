# Spliced template names resolve in the template's file (#8894, D1636)

An aspect applied with `from`, and a wire template brought in with `include`, now resolve the names they use by the template file's imports. A consumer no longer needs those imports, and no longer gets them: a name only the template imports is T0020 in the consumer's own code. Errors in spliced code name the template file.
