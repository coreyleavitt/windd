# Vendored test dependencies

Code here is for tests only. Nothing under `src/` imports it, and no `--path`
names it: `import nelli` does not resolve from `src/`. Tests reach it by a
relative import (`../../vendor/nelli/nelli/...`). Runtime dependencies live in
`src/vendor/`.

## nelli

- Upstream: https://github.com/coreyleavitt/nelli (property-based testing and
  fuzzing for Nim), version 0.9.1
- Commit: e2c5647273854572640c4d0899b9ea370e0d18b3
- License: Apache-2.0 (`vendor/nelli/LICENSE`)

Fetched with `gh repo clone coreyleavitt/nelli`. Unmodified, and only the files
that `nelli/strategy`, `nelli/engine`, `nelli/datasource` and `nelli/int128`
import, transitively (28 files, the property API and nothing else). The Z3 and
symbolic-execution layers (`nelli/symex`, `nelli/concolic`) are not vendored and
are not used. To bump: re-clone at the new commit, copy the same closure, rerun
`tests/unit/t_plan_props.nim`, and update the commit above.

Importing the property API takes one extra import in the test: `nelli/int128`,
so that `<` on `Int128` is visible where nelli's generic targeting phase is
instantiated (see `tests/unit/t_plan_props.nim`).
