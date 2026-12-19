# Definition of Done

A change is shippable when:

1. `lwpt format --check` exits 0.
2. `lwpt build`, `lwpt test`, `lwpt run build-lib`, `lwpt run build-lib-release`, `lwpt run test-ffi`, and `lwpt run test-goccia-budget` pass on the pinned FPC 3.3.1 toolchain.
3. `lwpt health` and `lwpt duplication` stay within the manifest ceilings.
4. `lwpt agents --check` exits 0.
5. Any numerical or model-loader change passes both the synthetic CPU reference tests and, on Apple Silicon, the Metal parity suite within declared tolerances.
6. Public docs (`README.md`, `docs/*`, `include/takt.h`) match the implemented behavior.
