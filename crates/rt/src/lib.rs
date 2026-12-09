//! Real-time primitives for audio-driven playback and scheduling.
//!
//! `music-things-rt` provides host-agnostic, dependency-free, `wasm32-unknown-unknown`
//! compatible building blocks for real-time audio engines:
//!
//! - [`ring_buffer`]: Lock-free, cache-line-padded SPSC ring buffer (`Producer` / `Consumer`)
//!   for zero-allocation communication between UI/control and audio threads.
//! - [`clock`]: Drift-free musical clock ([`TempoMap`]) and loop-driven [`SpeedTrainer`] for
//!   exact tick-to-sample and sample-to-tick conversions across tempo changes and speed ratios.
//! - [`scheduler`]: Non-timer, audio-callback-driven [`SampleScheduler`] that splits render
//!   blocks at exact event sample boundaries.
//! - [`transport`]: Playback [`Transport`] with stack-allocated [`ActiveNotes`] tracking,
//!   seamless seek with held-note preservation, mid-bar looping, and lock-free command intake.

#![warn(missing_docs)]

pub mod clock;
pub mod ring_buffer;
pub mod scheduler;
pub mod transport;

pub use clock::{ClockError, SpeedTrainer, TempoChange, TempoMap};
pub use ring_buffer::{spsc_ring_buffer, Consumer, Producer};
pub use scheduler::{EventSink, SampleScheduler, TimedEvent};
pub use transport::{
    ActiveNotes, LoopRegion, NoteAction, NoteEvent, SeekPolicy, TickEvent, Transport,
    TransportCommand, TransportSink, TransportSnapshot,
};
