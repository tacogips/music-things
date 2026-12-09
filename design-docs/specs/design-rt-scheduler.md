# Real-Time Ring Buffer and Sample-Accurate Scheduler (`music-things-rt`)

Design specification for `crates/rt` (`music-things-rt`), providing lock-free SPSC ring buffers,
sample-accurate audio-driven event scheduling (non-timer trigger), and playback transport
controls (seamless seek with held-note preservation, looping, and tempo/speed scaling).

## Overview

Traditional score and MIDI players often drive playback with an OS timer (for example, a 10 ms
periodic tick). Timer-driven playback suffers from jitter, tempo drift, and coarse event
quantization, and seeking typically resets the entire synthesizer, cutting off held notes.

`music-things-rt` solves these issues in a host-agnostic, dependency-free, `wasm32-unknown-unknown`
compatible library crate by adopting four core architectural principles:

1. **Audio-Driven Pull Scheduling (Non-Timer Trigger)**: Playback advances strictly by rendered
   audio sample counts inside the audio callback, splitting each render block at exact event sample
   boundaries so every event fires on its exact sample with zero drift.
2. **Lock-Free SPSC Ring Buffer**: Single-producer / single-consumer circular buffer backed by
   atomics and cache-line-aligned indices enables zero-allocation, wait-free communication of audio
   samples and transport commands between non-real-time (UI/control) and real-time (audio) contexts.
3. **Drift-Free Musical Clock & Tempo Map**: Converts musical ticks (PPQN) to exact floating-point
   and integer sample positions across arbitrary tempo changes and speed scaling ratios without
   accumulating rounding error.
4. **Seamless Transport (Seek, Loop, Speed Trainer)**: Tracks active notes in a fixed-size stack
   bitset so seeking or looping only releases notes that should no longer sound, allowing held
   notes that remain active across the target position to carry on without resetting the synth.

### Clean-Room Provenance

This design is an original, clean-room implementation inspired by high-level architectural concepts
described on the public RustGuitar project overview page (`https://askit.fun/rustguitar/`). No
GPL/LGPL source code was read or referenced.

## Crate Placement and Constraints

- **Crate path**: `crates/rt`
- **Package name**: `music-things-rt`
- **Facade feature**: `rt` in `crates/music-things` (`pub use music_things_rt as rt;`)
- **Dependencies**: None (`std` only; zero external crates)
- **Targets**: Native targets and `wasm32-unknown-unknown`
- **Real-time safety**: No heap allocation, no blocking locks, and no OS timers on any audio-thread
  processing path (`Producer::try_push`, `Consumer::try_pop`, `SampleScheduler::process_block`,
  `Transport::process_block`).

## Technical Details

### 1. Lock-Free SPSC Ring Buffer (`ring_buffer`)

```
Non-RT Producer                        RT Consumer
  writes slot[write_pos & mask]          reads slot[read_pos & mask]
  store(write_pos + 1, Release)  --->    load(write_pos, Acquire)
  load(read_pos, Acquire)        <---    store(read_pos + 1, Release)
```

- **Capacity**: Always rounded up to a power of two (`min_capacity.max(1).next_power_of_two()`).
- **Indexing**: Wrapping `usize` monotonically increasing `write_pos` and `read_pos` counters.
  The full power-of-two capacity is usable (no wasted sentinel slot):
  - `len = write_pos.wrapping_sub(read_pos)`
  - `free = capacity - len`
  - `slot = pos & (capacity - 1)`
- **False-sharing avoidance**: `write_pos` and `read_pos` are each wrapped in a
  `#[repr(align(64))]` cache-line-padded struct.
- **Type-level SPSC enforcement**: `Producer<T>` and `Consumer<T>` are `Send` (when `T: Send`) and
  `!Sync`, guaranteeing at most one producer and one consumer at compile time.
- **Bulk transfers**: `push_slice` and `pop_slice` (for `T: Copy`) copy up to two contiguous
  segments with a single Acquire load and a single Release store, suitable for audio frame blocks.
- **Drop safety**: When the last handle drops (`Arc<RingBufferInner<T>>`), remaining initialized
  slots in `[read_pos, write_pos)` are dropped in order.

### 2. Sample-Accurate Musical Clock (`clock`)

- `TempoChange`: `{ tick: u64, bpm: f64 }` sorted by `tick`, validated (`bpm > 0.0`, finite).
- `TempoMap`: Stores `ppqn: u32`, `sample_rate: f64`, and sorted `TempoChange` entries with
  precomputed cumulative base times (in seconds at `1.0x` speed) at each segment boundary.
- **Conversions**:
  - `tick_to_sample_f64(tick, speed_ratio)` computes exact sample position by locating the segment
    via binary search and dividing cumulative seconds by `speed_ratio`, then multiplying by
    `sample_rate`.
  - `tick_to_sample(tick, speed_ratio)` rounds to nearest `u64` sample frame.
  - `sample_to_tick_f64(sample, speed_ratio)` is the exact inverse.
- **Speed Trainer (`SpeedTrainer`)**:
  - Configured with `start_ratio`, `target_ratio`, `step_ratio`, and `passes_per_step`.
  - Advances deterministically on loop completion (`on_loop_wrap()`) and clamps at `target_ratio`.

### 3. Audio-Driven Event Scheduler (`scheduler`)

```
Audio callback requests N frames for [playhead, playhead + N):

  playhead          e1, e2            e3              playhead + N
     |---- render ----|--- render ----|---- render --------|
                      ^               ^
                 dispatch e1,e2   dispatch e3
```

- `TimedEvent<E>`: `{ sample: u64, order: u32, payload: E }` sorted by `(sample, order)`.
- `EventSink<E>`:
  - `fn on_event(&mut self, event: &E)` — invoked at the exact sample boundary.
  - `fn render(&mut self, offset: usize, frames: usize)` — renders contiguous sub-blocks.
- `SampleScheduler<E>`:
  - Maintains `playhead: u64` and `cursor: usize`.
  - `process_block(block_frames, sink)` splits the block at every event timestamp within
    `[playhead, playhead + block_frames)`, invoking `render` for each gap and `on_event` for all
    events at each boundary.
  - `seek(sample)` repositions `playhead` and binary-searches `cursor` to the first event with
    `event.sample >= sample` in `O(log N)` time with zero allocations.

### 4. Playback Transport (`transport`)

- **Active Note Bitset (`ActiveNotes`)**:
  - Fixed-size `[u128; 16]` (16 channels x 128 pitches = 2048 bits, 256 bytes, stack-only).
  - Supports `note_on`, `note_off`, `is_active`, `clear`, and iterating active `(channel, note)`
    pairs or set differences (`diff_to_release(current, target)`).
- **Note Classification (`NoteEvent` trait)**:
  - Maps any user event type `E` to `NoteAction::NoteOn { channel, note }`,
    `NoteAction::NoteOff { channel, note }`, or `NoteAction::Other`.
- **Seamless Seek & Loop (`SeekPolicy`)**:
  - `CarryHeldNotes`: Computes the set of notes active at the destination tick from the timeline
    (by scanning or indexing note intervals), releases only currently sounding notes that are NOT
    active at the destination, and leaves notes that ARE still active ringing uninterrupted.
  - `ReleaseAll`: Releases every currently sounding note before jumping.
- **Lock-Free Control Intake**:
  - `TransportCommand`: `Play`, `Pause`, `Stop`, `SeekTick(u64)`, `SetLoop(LoopRegion)`,
    `SetSpeed(f64)`, `SetSpeedTrainer(Option<SpeedTrainer>)`.
  - `Transport::drain_commands(&mut self, rx: &mut Consumer<TransportCommand>, sink: &mut impl TransportSink<E>)`
    consumes pending commands from the UI thread without blocking or allocating.
  - When speed changes or a loop wraps with `SpeedTrainer` active, the transport updates its speed
    ratio and maintains musical tick continuity (`playhead_tick` stays exact while sample rate
    scaling adjusts).

## Module Layout

```
crates/rt/
├── Cargo.toml
└── src/
    ├── lib.rs          # Crate docs, re-exports
    ├── ring_buffer.rs  # Lock-free SPSC ring buffer (Producer, Consumer)
    ├── clock.rs        # TempoMap, TempoChange, SpeedTrainer
    ├── scheduler.rs    # SampleScheduler, TimedEvent, EventSink
    └── transport.rs    # Transport, ActiveNotes, LoopRegion, TransportCommand
```

## References

See [design-docs/references/README.md](../references/README.md) for external references.
