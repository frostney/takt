# Quick Start

## Prerequisites

- Free Pascal `3.3.1` (pinned in `lwpt.toml`; install via `frostney/fpc-toolchain`)
- `lwpt` (`0.10.1` or newer)
- Optional: `lefthook` for pre-commit formatting and `AGENTS.md` checks

## Build and test

```sh
lwpt install
lwpt build
lwpt test
```

## Verification gates

```sh
lwpt format --check
lwpt health
lwpt duplication
lwpt agents --check
```

## Pre-commit hooks

```sh
lefthook install
```
