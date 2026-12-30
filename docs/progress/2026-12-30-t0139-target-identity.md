# T0139 tells a local type from another package's type of the same name (#10512)

Implementing one interface for a local type and for another package's type of the same simple name was
rejected with T0139. The checker now compares `impl` targets by type identity. `scripts/ci/foreign-impl-e2e.sh`
runs both `impl`s on all three targets.
