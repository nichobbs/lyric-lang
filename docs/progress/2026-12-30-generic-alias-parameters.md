# Generic type aliases take their type arguments (#10530)

The type checker read a generic alias's right-hand side with the use site's names, so its parameters were
unknown (T0010) and the arguments written were ignored. It now reads the right-hand side with the alias's
parameters bound and replaces them with the arguments; a wrong argument count is T0270.
