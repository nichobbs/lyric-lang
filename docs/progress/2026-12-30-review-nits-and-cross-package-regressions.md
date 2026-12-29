# Regression tests for cross-package generics, and review nits

- `scripts/ci/cross-package-generics-e2e.sh` pins #9094, #9204 and #9077, which no longer reproduce.
- Tests added for a `Float` zero hash and a `self.a.b` invariant; a shared helper replaces the repeated `@derive`
  wrapping code.
