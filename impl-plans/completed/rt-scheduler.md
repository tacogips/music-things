# Real-Time Ring Buffer and Sample-Accurate Scheduler Implementation Plan

**Status**: Completed
**Design Reference**: [design-docs/specs/design-rt-scheduler.md](../../design-docs/specs/design-rt-scheduler.md)
**Created**: 2026-12-09
**Last Updated**: 2026-12-09

## Design Document Reference

Implements `crates/rt` (`music-things-rt`) as specified in
[design-rt-scheduler.md](../../design-docs/specs/design-rt-scheduler.md):

- Lock-free, zero-allocation SPSC ring buffer (`ring_buffer`)
- Drift-free musical clock, tempo map, and speed trainer (`clock`)
- Non-timer, audio-callback-driven sample-accurate event scheduler (`scheduler`)
- Playback transport with seamless seek/loop, held-note preservation, and lock-free command intake (`transport`)
- Facade re-export behind `rt` feature in `crates/music-things`

Out of scope: OS audio drivers (e.g., CPAL/WASAPI/CoreAudio), GUI components, file format parsers.

## Modules

### 1. Lock-Free SPSC Ring Buffer

#### crates/rt/src/ring_buffer.rs

**Status**: NOT_STARTED

```rust
pub fn spsc_ring_buffer<T>(min_capacity: usize) -> (Producer<T>, Consumer<T>);

pub struct Producer<T> { /* Arc<RingBufferInner<T>>, !Sync */ }
pub struct Consumer<T> { /* Arc<RingBufferInner<T>>, !Sync */ }

impl<T> Producer<T> {
    pub fn try_push(&mut self, value: T) -> Result<(), T>;
    pub fn push_slice(&mut self, src: &[T]) -> usize where T: Copy;
    pub fn capacity(&self) -> usize;
    pub fn len(&self) -> usize;
    pub fn free_space(&self) -> usize;
    pub fn is_empty(&self) -> bool;
    pub fn is_full(&self) -> bool;
    pub fn is_abandoned(&self) -> bool;
}

impl<T> Consumer<T> {
    pub fn try_pop(&mut self) -> Option<T>;
    pub fn pop_slice(&mut self, dst: &mut [T]) -> usize where T: Copy;
    pub fn peek(&self) -> Option<&T>;
    pub fn clear(&mut self);
    pub fn capacity(&self) -> usize;
    pub fn len(&self) -> usize;
    pub fn free_space(&self) -> usize;
    pub fn is_empty(&self) -> bool;
    pub fn is_full(&self) -> bool;
    pub fn is_abandoned(&self) -> bool;
}
```

**Checklist**:
- [ ] Cache-line padded atomic head/tail indices (`#[repr(align(64))]`)
- [ ] Power-of-two capacity with wrapping index arithmetic
- [ ] `try_push`, `try_pop`, `push_slice`, `pop_slice`, `peek`, `clear`
- [ ] Proper `Drop` for remaining initialized items in `RingBufferInner<T>`
- [ ] `Send` (when `T: Send`) and `!Sync` enforcement
- [ ] Unit tests including wrap-around, slice transfers, drop counting, and multi-threaded stress test

### 2. Musical Clock, Tempo Map, and Speed Trainer

#### crates/rt/src/clock.rs

**Status**: NOT_STARTED

```rust
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct TempoChange {
    pub tick: u64,
    pub bpm: f64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ClockError {
    InvalidSampleRate,
    InvalidPpqn,
    InvalidBpm,
    InvalidSpeedRatio,
}

#[derive(Debug, Clone)]
pub struct TempoMap { /* ... */ }

impl TempoMap {
    pub fn new(sample_rate: f64, ppqn: u32, initial_bpm: f64) -> Result<Self, ClockError>;
    pub fn from_changes(sample_rate: f64, ppqn: u32, changes: &[TempoChange]) -> Result<Self, ClockError>;
    pub fn sample_rate(&self) -> f64;
    pub fn ppqn(&self) -> u32;
    pub fn bpm_at_tick(&self, tick: u64) -> f64;
    pub fn tick_to_seconds(&self, tick: u64) -> f64;
    pub fn tick_to_sample_f64(&self, tick: u64, speed_ratio: f64) -> f64;
    pub fn tick_to_sample(&self, tick: u64, speed_ratio: f64) -> u64;
    pub fn sample_to_tick_f64(&self, sample: f64, speed_ratio: f64) -> f64;
    pub fn sample_to_tick(&self, sample: u64, speed_ratio: f64) -> u64;
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct SpeedTrainer {
    pub start_ratio: f64,
    pub target_ratio: f64,
    pub step_ratio: f64,
    pub passes_per_step: u32,
}

impl SpeedTrainer {
    pub fn new(start_ratio: f64, target_ratio: f64, step_ratio: f64, passes_per_step: u32) -> Result<Self, ClockError>;
    pub fn ratio_for_pass(&self, pass: u32) -> f64;
}
```

**Checklist**:
- [ ] `TempoMap` with binary-searched precomputed segment times
- [ ] Exact `tick <-> sample` roundtrip with arbitrary tempo changes and speed scaling
- [ ] `SpeedTrainer` ramp calculation
- [ ] Unit tests verifying zero cumulative drift over long timelines

### 3. Sample-Accurate Event Scheduler

#### crates/rt/src/scheduler.rs

**Status**: NOT_STARTED

```rust
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct TimedEvent<E> {
    pub sample: u64,
    pub order: u32,
    pub payload: E,
}

pub trait EventSink<E> {
    fn on_event(&mut self, event: &E);
    fn render(&mut self, offset: usize, frames: usize);
}

#[derive(Debug, Clone)]
pub struct SampleScheduler<E> { /* ... */ }

impl<E> SampleScheduler<E> {
    pub fn new(events: Vec<TimedEvent<E>>) -> Self;
    pub fn playhead(&self) -> u64;
    pub fn remaining_events(&self) -> usize;
    pub fn is_finished(&self) -> bool;
    pub fn seek(&mut self, sample: u64);
    pub fn process_block(&mut self, block_frames: usize, sink: &mut impl EventSink<E>);
}
```

**Checklist**:
- [ ] Deterministic `(sample, order)` sorting on construction
- [ ] Allocation-free block-splitting `process_block`
- [ ] `O(log N)` `seek`
- [ ] Unit tests verifying exact sample boundaries, simultaneous events, empty blocks, and seeks

### 4. Playback Transport

#### crates/rt/src/transport.rs

**Status**: NOT_STARTED

```rust
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum NoteAction {
    NoteOn { channel: u8, note: u8 },
    NoteOff { channel: u8, note: u8 },
    Other,
}

pub trait NoteEvent {
    fn note_action(&self) -> NoteAction;
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct ActiveNotes { /* [u128; 16] */ }

impl ActiveNotes {
    pub const fn new() -> Self;
    pub fn note_on(&mut self, channel: u8, note: u8);
    pub fn note_off(&mut self, channel: u8, note: u8);
    pub fn is_active(&self, channel: u8, note: u8) -> bool;
    pub fn count(&self) -> u32;
    pub fn clear(&mut self);
    pub fn for_each_active(&self, f: impl FnMut(u8, u8));
    pub fn for_each_to_release(&self, target: &ActiveNotes, f: impl FnMut(u8, u8));
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct LoopRegion {
    pub start_tick: u64,
    pub end_tick: u64,
    pub enabled: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SeekPolicy {
    CarryHeldNotes,
    ReleaseAll,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum TransportCommand {
    Play,
    Pause,
    Stop,
    SeekTick(u64),
    SetLoop(LoopRegion),
    SetSpeed(f64),
    SetSpeedTrainer(Option<SpeedTrainer>),
    SetSeekPolicy(SeekPolicy),
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct TransportSnapshot {
    pub playhead_tick: f64,
    pub playhead_sample: u64,
    pub is_playing: bool,
    pub speed_ratio: f64,
    pub loop_pass: u32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct TickEvent<E> {
    pub tick: u64,
    pub order: u32,
    pub payload: E,
}

pub trait TransportSink<E> {
    fn on_event(&mut self, event: &E);
    fn on_note_off(&mut self, channel: u8, note: u8);
    fn render(&mut self, offset: usize, frames: usize);
}

pub struct Transport<E> { /* ... */ }

impl<E: NoteEvent> Transport<E> {
    pub fn new(tempo_map: TempoMap, events: Vec<TickEvent<E>>) -> Self;
    pub fn snapshot(&self) -> TransportSnapshot;
    pub fn active_notes(&self) -> &ActiveNotes;
    pub fn apply_command(&mut self, cmd: TransportCommand, sink: &mut impl TransportSink<E>);
    pub fn drain_commands(&mut self, rx: &mut crate::ring_buffer::Consumer<TransportCommand>, sink: &mut impl TransportSink<E>);
    pub fn process_block(&mut self, block_frames: usize, sink: &mut impl TransportSink<E>);
}
```

**Checklist**:
- [ ] Fixed-size `ActiveNotes` bitset (zero allocation)
- [ ] Seamless seek with `CarryHeldNotes` vs `ReleaseAll`
- [ ] Sample-accurate mid-bar looping with `SpeedTrainer` progression
- [ ] Lock-free command intake via `Consumer<TransportCommand>`
- [ ] Unit tests for held-note preservation on seek, loop wrap, speed scaling, and command ring-buffer integration

### 5. Crate Root and Workspace Facade

#### crates/rt/src/lib.rs & crates/music-things/

**Status**: NOT_STARTED

**Checklist**:
- [ ] Create `crates/rt/Cargo.toml` and `crates/rt/src/lib.rs` with `#![warn(missing_docs)]`
- [ ] Add `music-things-rt` optional dependency and `rt` feature in `crates/music-things/Cargo.toml`
- [ ] Re-export `rt` in `crates/music-things/src/lib.rs`
- [ ] Update `README.md` crate table

## Module Status

| Module | File Path | Status | Tests |
|--------|-----------|--------|-------|
| SPSC Ring Buffer | `crates/rt/src/ring_buffer.rs` | COMPLETED | PASS |
| Musical Clock | `crates/rt/src/clock.rs` | COMPLETED | PASS |
| Event Scheduler | `crates/rt/src/scheduler.rs` | COMPLETED | PASS |
| Playback Transport | `crates/rt/src/transport.rs` | COMPLETED | PASS |
| Crate Root & Facade | `crates/rt/src/lib.rs`, `crates/music-things/` | COMPLETED | PASS |
| Lean 4 Formal Proofs | `crates/rt/formal/*.lean` | COMPLETED | VERIFIED |

## Dependencies

| Feature | Depends On | Status |
|---------|------------|--------|
| `ring_buffer` | None | READY |
| `clock` | None | READY |
| `scheduler` | None | READY |
| `transport` | `ring_buffer`, `clock` | READY |
| Facade wiring | All `crates/rt` modules | BLOCKED |

## Completion Criteria

- [x] All modules implemented under `crates/rt/` with zero external dependencies
- [x] `#![warn(missing_docs)]` clean on `crates/rt`
- [x] Facade feature `rt` wired in `crates/music-things`
- [x] `CARGO_TERM_QUIET=true cargo fmt -- --check` passes
- [x] `CARGO_TERM_QUIET=true cargo clippy --workspace --all-targets -- -D warnings` passes
- [x] `CARGO_TERM_QUIET=true cargo nextest run --workspace` passes (500 passed, 19 in `music-things-rt`)
- [x] Lean 4 formal proofs verified under `crates/rt/formal/` (`leanprover/lean4:v4.36.0`)
- [ ] `CARGO_TERM_QUIET=true cargo build --workspace --target wasm32-unknown-unknown` (skipped: `wasm32-unknown-unknown` target not installed in local rustup toolchain)

## Progress Log

### Session: 2026-12-09
**Tasks Completed**: Design specification, implementation plan, `crates/rt` (`music-things-rt`), facade feature `rt`, Lean 4 formal proofs (`RingBuffer.lean`, `Scheduler.lean`, `Transport.lean`), workspace verification (fmt, clippy, rustdoc, 500 nextest tests).
**Tasks In Progress**: None
**Blockers**: `wasm32-unknown-unknown` rustup target not installed locally; crate uses only `std` with `#[cfg(not(target_arch = "wasm32"))]` guarding the multi-threaded stress test.
**Notes**: Clean-room implementation with zero external dependencies.
