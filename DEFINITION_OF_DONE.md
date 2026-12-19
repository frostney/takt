# Definition of Done

A change is shippable when:

1. `lwpt format --check` and `(cd packages/goccia && lwpt format --check)` exit 0.
2. `lwpt build`, `lwpt test` (including `packages/goccia/source/units/Takt.Goccia.Budget.Test.pas`), `lwpt run build-lib`, `lwpt run build-lib-release`, and `lwpt run test-ffi` pass on the pinned FPC 3.3.1 toolchain.
3. `lwpt health`, `lwpt duplication`, and `(cd packages/goccia && lwpt health && lwpt duplication)` stay within the manifest ceilings.
4. `lwpt agents --check` exits 0.
5. Any numerical or model-loader change passes both the synthetic CPU reference tests and, on Apple Silicon, the Metal parity suite within declared tolerances.
6. Public docs (`README.md`, `docs/*`, `include/takt.h`) match the implemented behavior.
