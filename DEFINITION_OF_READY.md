# Definition of Ready

Before starting implementation on a change:

1. Scope aligns with [VISION.md](VISION.md) (single-architecture specialised loader or shared `IDecisionEngine` / embedding surface; no generic multi-model runtime).
2. Public contract impact is explicit across affected surfaces (`Takt.Engine` Pascal units, `include/takt.h` C ABI, `packages/goccia/` if touched).
3. Acceptance criteria name the exact verification gate (`lwpt test`, parity oracle tolerances, or FFI smoke check).
4. Clean-room provenance is clear: no third-party GPL/copyleft source is copied or translated into this MIT repository.
