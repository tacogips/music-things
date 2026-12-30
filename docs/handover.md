# Music Things handover · 2026-12-21

**Paused on migration/odin at the delay milestone.** The last implementation
commit is `e45cd67`. Resume only when the migration is reopened. No work
has been queued for a subsequent effect family.

Run `mise run verify:formal` for the current project proofs, models, generated outputs and replays.

## Implementation map

| Commit or package | Delivered behavior | Check with mise |
| --- | --- | --- |
| [Real-time core](../odin/rt/design.md) | Clock, transport, ring and scheduler | `verify:rt-core`, `test:rt-native` |
| `6b25002`, [pitch tracker](../odin/pitch/design.md) | Streaming pitch detection and replay | `test:pitch` |
| [SMB](../odin/smb) | Pitch shifting | `test:smb` |
| `be0b0b9`, `2792e28`, `db2a29d` | Sample views, delay line, reusable DSP, modulation and FFT | `test:dsp` |
| `1e9a4a6` | Seven streaming analyzers | `test:analyzer` |
| `583b35f` | Eight utility effects | `test:fx` |
| `216eda6`, `5940f42` | Ten EQ processors and retained comparison logs | `test:eq` |
| `e45cd67` | Delay, ping-pong, multitap and signed time alignment | `test:delay-fx` |

## Last verified increment

The [processor](../odin/fx/delay/processor.odin) uses caller-owned scratch.
Ask for the required size, prepare once and serialize control changes between
blocks. Pass disjoint channel buffers. Bypass passes dry input through and
freezes history. Reset and changes to signed time alignment are exercised
across block boundaries.

The [Lean argument](../odin/fx/delay/proofs/Delay.lean) covers tap bounds and
interpolation storage. The [Quint control model](../odin/fx/delay/control.qnt)
explored 7,148 distinct states. Odin replay covered directed and seeded
traces, including rejection of a changed trace. Native consumer checks
exercise aliasing, invalid workspace and preservation of rejected state.

The integrated delay gate passed in both checked and optimized builds.
Each [comparison run](../odin/fx/delay/compare/run.py) covered 23,147,696
samples across 32 kHz and 48 kHz, 16 bypass transitions, eight resets and
232 bypassed samples. Worst observed absolute differences from the Rust
reference were 8.97e-8 left and 1.04e-7 right. The original review found
gaps in the live comparison, external consumer tests and negative checks.
The revised suite received explicit approval.

## Reproduce and resume

Use a full Git checkout so the comparison drivers can access the archived
Rust fixtures. Use the pinned Raven checkout and let it resolve its build
directory. The Rust reference belongs to verification only.

```sh
git submodule update --init --recursive
mise install
mise run --jobs 1 test:delay-fx
```

Run `mise run --jobs 1 test` for the entire repository on resumption.
Since 2026-12-25 checks compile with `-o:none`. Run `mise run test:release`
(`ODIN_CHECK_RELEASE=1`) for the optimized builds; see the
[check-modes design](migration/music-check-modes.md). The suite has not yet
been run as a whole in either setting after that change.
The final integration pass above covered the delay family. The remaining
legacy effect inventory, end-to-end chain behavior and host-level audio
verification are still open. Select the next family by comparing the legacy
catalog and the current Odin exports. Require reference streams, a genuine
external consumer, replay and review before extending the completion claim.
