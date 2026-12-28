# Native Raven project verification

The pinned submodule provides the bootstrap binary. `mise run builds:prepare`
compiles it in `bin/`, prepares output storage with `raven builds prepare`, and
uses `raven init` to install the project’s Quint support package. Existing
checkouts can remove the old compatibility symlinks to the pinned submodule
before running init. Raven’s embedded support supplies IR and the Lean runtime.
The project’s replay packages share one `quint-odin` import.

The current-tree audit replaced the Python output resolver in mise, pitch and
the package dependency skill. The negative and typed-driver checks use
`raven quint shrink --runner`. The binary build tracks the native CLI,
formal, support and embedded sources.

## Task names

`verify:formal` replaces the old check lists. The old task names stay as short
entry points, because people and scripts call them. None is a second check list.

| Task | Now runs | Parts of `raven verify --list` that cover the old body |
| --- | --- | --- |
| `verify` | `verify:formal` | `model`, `check` and `replay` for `specs/counter.qnt`; `test` still runs the native Lean example with `raven lean run`. |
| `prove` | `raven verify proofs/Verified.lean` | `proof proofs/Verified.lean`, `bindings lean-odin/lean.odin` |
| `model` | `raven verify specs/counter.qnt` | `check specs/counter.qnt (--backend tlc)` |
| `replay` | `raven verify replay` | `model specs/counter.qnt`, `build replay`, `replay replay (specs/counter.qnt)` |
| `verify:lean FILE` | `raven lean prove FILE` | `proof` for a file in the project; the argument may also be a proof that discovery does not find. |
| `raven:checkout` | `git submodule update --init -- vendor/raven` | none, it is setup; the links it made are replaced by `raven init` (`setup quint-odin`). |

`build:raven` depends on `raven:checkout`, so a clone without submodules
still works with one `mise run` command, as before.

`verify:formal` is a dependency of `test`, beside `build:cli`. The inventory also covers the
checked-in replay adapters, standalone package proofs, models and native ITF
runners. Mixed native gates retain their seeded fixtures, bounded checker
profiles, custom replay protocols, ABI integration, exported oracles and
negative controls. The RT fragments need generated definitions and are
checked by their existing RT verification commands. The core and advanced
IR smoke extractions stay in `test` because they have no checked-in outputs
for discovery to find.

The copied output-path tests and setup script were removed after checking
their task and manifest references. Raven owns the path tests. The copied
advanced-fragment spec is supplied by the embedded support. Six unreferenced
gate and rate-limiter traces were byte-identical to Raven fixtures. The two
typed-driver regression traces and the demo sources still used in extraction,
native ABI or mutation checks stay.

## Gekko gaps

This migration uses no graphics or platform primitives. It removes the same
Raven setup and path-test copies identified in Emaki and Bukko. The Odin
dependency helper and the negative and typed replay harnesses also appear
in those projects.
