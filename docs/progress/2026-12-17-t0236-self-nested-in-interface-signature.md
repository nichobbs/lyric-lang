# `Self` nested in a type argument of an interface method is T0236 on every target (D1488, closes #7602 and #7603)

The checker rejects `List[Self]`, `Map[String, Self]`, `Option[Self]` and the like in an interface method's parameter or result at the interface declaration, once. The MSIL strict-mode reason for the call (#7602), `nestedSelfMethods`, native's `N0006` check and its bridge pre-pass are deleted; the old nested-`Self` self-test is the `reject/self_nested_in_type_argument` case. docs/01 section 2.12, the native plan and the book's diagnostics appendix are updated.
