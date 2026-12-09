//! Playback transport with seamless seek, held-note preservation, looping,
//! speed scaling, and lock-free command intake.
//!
//! Tracks sounding notes in a fixed-size, stack-allocated [`ActiveNotes`] bitset
//! so seeking or looping only releases notes that should no longer sound, allowing
//! held notes that remain active across the target tick to ring uninterrupted.

use crate::clock::{SpeedTrainer, TempoMap};
use crate::ring_buffer::Consumer;

/// Classification of a timeline event for active-note tracking.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum NoteAction {
    /// Starts a note on `channel` (`0..16`) and pitch `note` (`0..128`).
    NoteOn {
        /// MIDI-style channel index (`0..16`).
        channel: u8,
        /// Pitch / note number (`0..128`).
        note: u8,
    },
    /// Releases a note on `channel` (`0..16`) and pitch `note` (`0..128`).
    NoteOff {
        /// MIDI-style channel index (`0..16`).
        channel: u8,
        /// Pitch / note number (`0..128`).
        note: u8,
    },
    /// Non-note event (control change, program change, meta, etc.).
    Other,
}

/// Trait allowing [`Transport`] to classify user timeline events into note actions.
pub trait NoteEvent {
    /// Returns the [`NoteAction`] corresponding to this event.
    fn note_action(&self) -> NoteAction;
}

/// Stack-allocated 16-channel x 128-note active-note bitset (256 bytes, zero allocation).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct ActiveNotes {
    channels: [u128; 16],
}

impl ActiveNotes {
    /// Creates an empty [`ActiveNotes`] bitset.
    #[must_use]
    pub const fn new() -> Self {
        Self { channels: [0; 16] }
    }

    /// Marks `(channel, note)` as active. Out-of-range values are ignored.
    pub fn note_on(&mut self, channel: u8, note: u8) {
        if channel < 16 && note < 128 {
            self.channels[usize::from(channel)] |= 1u128 << note;
        }
    }

    /// Marks `(channel, note)` as inactive. Out-of-range values are ignored.
    pub fn note_off(&mut self, channel: u8, note: u8) {
        if channel < 16 && note < 128 {
            self.channels[usize::from(channel)] &= !(1u128 << note);
        }
    }

    /// Returns `true` if `(channel, note)` is currently active.
    #[must_use]
    pub fn is_active(&self, channel: u8, note: u8) -> bool {
        if channel < 16 && note < 128 {
            (self.channels[usize::from(channel)] & (1u128 << note)) != 0
        } else {
            false
        }
    }

    /// Returns the total number of active notes across all 16 channels.
    #[must_use]
    pub fn count(&self) -> u32 {
        let mut total = 0u32;
        for bits in self.channels {
            total += bits.count_ones();
        }
        total
    }

    /// Clears all active notes across all channels.
    pub fn clear(&mut self) {
        self.channels = [0; 16];
    }

    /// Invokes `f(channel, note)` for every active note in ascending `(channel, note)` order.
    pub fn for_each_active(&self, mut f: impl FnMut(u8, u8)) {
        for (ch, &bits) in self.channels.iter().enumerate() {
            let mut remaining = bits;
            while remaining != 0 {
                let note = remaining.trailing_zeros() as u8;
                f(ch as u8, note);
                remaining &= remaining - 1;
            }
        }
    }

    /// Invokes `f(channel, note)` for every note active in `self` that is NOT active in `target`.
    pub fn for_each_to_release(&self, target: &ActiveNotes, mut f: impl FnMut(u8, u8)) {
        for ch in 0..16 {
            let mut diff = self.channels[ch] & !target.channels[ch];
            while diff != 0 {
                let note = diff.trailing_zeros() as u8;
                f(ch as u8, note);
                diff &= diff - 1;
            }
        }
    }

    fn intersect_in_place(&mut self, other: &ActiveNotes) {
        for ch in 0..16 {
            self.channels[ch] &= other.channels[ch];
        }
    }
}

/// Loop region defined in musical ticks (`[start_tick, end_tick)`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct LoopRegion {
    /// Inclusive loop start tick.
    pub start_tick: u64,
    /// Exclusive loop end tick where playback wraps back to `start_tick`.
    pub end_tick: u64,
    /// Whether looping is enabled.
    pub enabled: bool,
}

impl LoopRegion {
    /// Returns `true` when looping is enabled and `end_tick > start_tick`.
    #[must_use]
    pub const fn is_active(&self) -> bool {
        self.enabled && self.end_tick > self.start_tick
    }
}

/// Policy governing currently sounding notes when seeking or wrapping a loop.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SeekPolicy {
    /// Release only notes that are not active at the destination tick, keeping
    /// held notes ringing across the jump.
    CarryHeldNotes,
    /// Release every currently sounding note before jumping.
    ReleaseAll,
}

/// Lock-free control commands accepted by [`Transport`].
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum TransportCommand {
    /// Start or resume playback from the current playhead.
    Play,
    /// Pause playback and release currently sounding notes.
    Pause,
    /// Stop playback, release all notes, and reset playhead and loop pass to zero.
    Stop,
    /// Seamlessly seek to `tick` according to the active [`SeekPolicy`].
    SeekTick(u64),
    /// Configure the loop region.
    SetLoop(LoopRegion),
    /// Set playback speed ratio (ignored if non-positive or non-finite).
    SetSpeed(f64),
    /// Enable or disable the [`SpeedTrainer`]; resets `loop_pass` to `0`.
    SetSpeedTrainer(Option<SpeedTrainer>),
    /// Select the [`SeekPolicy`] used for subsequent seeks and loop wraps.
    SetSeekPolicy(SeekPolicy),
}

/// Read-only snapshot of transport state suitable for UI display.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct TransportSnapshot {
    /// Current musical playhead position in floating-point ticks.
    pub playhead_tick: f64,
    /// Total elapsed audio sample frames processed by the transport.
    pub playhead_sample: u64,
    /// Whether the transport is currently playing.
    pub is_playing: bool,
    /// Current playback speed ratio (`1.0` = nominal tempo).
    pub speed_ratio: f64,
    /// Zero-based count of completed loop passes.
    pub loop_pass: u32,
}

/// A timeline event scheduled at a musical tick.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct TickEvent<E> {
    /// Musical tick at which this event occurs.
    pub tick: u64,
    /// Deterministic tie-breaker for simultaneous events at the same tick.
    pub order: u32,
    /// User-defined event payload.
    pub payload: E,
}

/// Sink receiving events, note-off releases, and sub-block renders from [`Transport`].
pub trait TransportSink<E> {
    /// Dispatches a timeline event at the current exact sample boundary.
    fn on_event(&mut self, event: &E);

    /// Releases a sounding note on `(channel, note)` during seek, loop wrap, pause, or stop.
    fn on_note_off(&mut self, channel: u8, note: u8);

    /// Renders `frames` samples starting at buffer index `offset`.
    fn render(&mut self, offset: usize, frames: usize);
}

/// Audio-driven playback transport with seamless seek, looping, and speed scaling.
#[derive(Debug, Clone)]
pub struct Transport<E> {
    tempo_map: TempoMap,
    events: Vec<TickEvent<E>>,
    playhead_tick: f64,
    playhead_sample: u64,
    cursor: usize,
    is_playing: bool,
    speed_ratio: f64,
    loop_region: LoopRegion,
    speed_trainer: Option<SpeedTrainer>,
    loop_pass: u32,
    seek_policy: SeekPolicy,
    active_notes: ActiveNotes,
}

impl<E: NoteEvent> Transport<E> {
    /// Creates a new stopped transport at tick `0` with `1.0x` speed and
    /// [`SeekPolicy::CarryHeldNotes`].
    ///
    /// `events` are sorted deterministically by `(tick, order)`.
    #[must_use]
    pub fn new(tempo_map: TempoMap, mut events: Vec<TickEvent<E>>) -> Self {
        events.sort_by_key(|e| (e.tick, e.order));
        Self {
            tempo_map,
            events,
            playhead_tick: 0.0,
            playhead_sample: 0,
            cursor: 0,
            is_playing: false,
            speed_ratio: 1.0,
            loop_region: LoopRegion::default(),
            speed_trainer: None,
            loop_pass: 0,
            seek_policy: SeekPolicy::CarryHeldNotes,
            active_notes: ActiveNotes::new(),
        }
    }

    /// Returns a snapshot of the current transport state.
    #[must_use]
    pub fn snapshot(&self) -> TransportSnapshot {
        TransportSnapshot {
            playhead_tick: self.playhead_tick,
            playhead_sample: self.playhead_sample,
            is_playing: self.is_playing,
            speed_ratio: self.speed_ratio,
            loop_pass: self.loop_pass,
        }
    }

    /// Returns a reference to the currently sounding [`ActiveNotes`].
    #[must_use]
    pub fn active_notes(&self) -> &ActiveNotes {
        &self.active_notes
    }

    /// Applies a single [`TransportCommand`] immediately with zero allocations.
    pub fn apply_command(&mut self, cmd: TransportCommand, sink: &mut impl TransportSink<E>) {
        match cmd {
            TransportCommand::Play => {
                self.is_playing = true;
            }
            TransportCommand::Pause => {
                self.is_playing = false;
                self.release_all_notes(sink);
            }
            TransportCommand::Stop => {
                self.is_playing = false;
                self.release_all_notes(sink);
                self.playhead_tick = 0.0;
                self.cursor = 0;
                self.loop_pass = 0;
                if let Some(trainer) = self.speed_trainer {
                    self.speed_ratio = trainer.ratio_for_pass(0);
                }
            }
            TransportCommand::SeekTick(target_tick) => {
                self.seek_to_tick(target_tick, sink);
            }
            TransportCommand::SetLoop(region) => {
                self.loop_region = region;
            }
            TransportCommand::SetSpeed(ratio) => {
                if ratio.is_finite() && ratio > 0.0 {
                    self.speed_ratio = ratio;
                }
            }
            TransportCommand::SetSpeedTrainer(trainer) => {
                self.speed_trainer = trainer;
                self.loop_pass = 0;
                if let Some(t) = trainer {
                    self.speed_ratio = t.ratio_for_pass(0);
                }
            }
            TransportCommand::SetSeekPolicy(policy) => {
                self.seek_policy = policy;
            }
        }
    }

    /// Drains all pending [`TransportCommand`] items from a lock-free [`Consumer`].
    pub fn drain_commands(
        &mut self,
        rx: &mut Consumer<TransportCommand>,
        sink: &mut impl TransportSink<E>,
    ) {
        while let Some(cmd) = rx.try_pop() {
            self.apply_command(cmd, sink);
        }
    }

    /// Processes a block of `block_frames` audio samples.
    ///
    /// When paused or stopped, `sink.render(0, block_frames)` is still called so
    /// synth release tails and reverb decay naturally. When playing, the block is
    /// split at every exact event and loop-wrap sample boundary with zero drift.
    pub fn process_block(&mut self, block_frames: usize, sink: &mut impl TransportSink<E>) {
        if block_frames == 0 {
            return;
        }

        if !self.is_playing {
            sink.render(0, block_frames);
            self.playhead_sample = self.playhead_sample.saturating_add(block_frames as u64);
            return;
        }

        let sample_rate = self.tempo_map.sample_rate();
        let mut offset: usize = 0;
        let mut zero_frame_wraps: u32 = 0;

        while offset < block_frames {
            let remaining = block_frames - offset;
            let base_sec_now = self.tempo_map.tick_f64_to_seconds(self.playhead_tick);

            let loop_end_tick = if self.loop_region.is_active()
                && self.playhead_tick < self.loop_region.end_tick as f64
            {
                Some(self.loop_region.end_tick)
            } else {
                None
            };

            let next_event_tick = self.events.get(self.cursor).map(|e| e.tick);

            // Determine whether the next boundary is an event or a loop wrap.
            let event_before_loop = match (next_event_tick, loop_end_tick) {
                (Some(ev_tick), Some(loop_tick)) => ev_tick < loop_tick,
                (Some(_), None) => true,
                (None, _) => false,
            };

            if event_before_loop {
                let ev_tick = self.events[self.cursor].tick;
                let ev_base_sec = self.tempo_map.tick_to_seconds(ev_tick);
                let frames_until =
                    frames_between(base_sec_now, ev_base_sec, self.speed_ratio, sample_rate);

                if frames_until < remaining {
                    if frames_until > 0 {
                        sink.render(offset, frames_until);
                        offset += frames_until;
                        self.playhead_sample =
                            self.playhead_sample.saturating_add(frames_until as u64);
                        let new_base_sec =
                            base_sec_now + (frames_until as f64 / sample_rate) * self.speed_ratio;
                        self.playhead_tick = self.tempo_map.seconds_to_tick_f64(new_base_sec);
                        zero_frame_wraps = 0;
                    }
                    self.dispatch_current_event(sink);
                    continue;
                }
            } else if let Some(loop_tick) = loop_end_tick {
                let loop_base_sec = self.tempo_map.tick_to_seconds(loop_tick);
                let frames_until =
                    frames_between(base_sec_now, loop_base_sec, self.speed_ratio, sample_rate);

                if frames_until < remaining {
                    if frames_until > 0 {
                        sink.render(offset, frames_until);
                        offset += frames_until;
                        self.playhead_sample =
                            self.playhead_sample.saturating_add(frames_until as u64);
                        zero_frame_wraps = 0;
                    } else {
                        zero_frame_wraps += 1;
                        if zero_frame_wraps > 1 {
                            // Degenerate sub-sample loop: render remaining frames to guarantee progress.
                            sink.render(offset, remaining);
                            self.playhead_sample =
                                self.playhead_sample.saturating_add(remaining as u64);
                            break;
                        }
                    }

                    self.loop_pass = self.loop_pass.saturating_add(1);
                    if let Some(trainer) = self.speed_trainer {
                        self.speed_ratio = trainer.ratio_for_pass(self.loop_pass);
                    }
                    self.seek_to_tick(self.loop_region.start_tick, sink);
                    continue;
                }
            }

            // No event or loop wrap falls within the remaining frames of this block.
            sink.render(offset, remaining);
            self.playhead_sample = self.playhead_sample.saturating_add(remaining as u64);
            let end_base_sec = base_sec_now + (remaining as f64 / sample_rate) * self.speed_ratio;
            self.playhead_tick = self.tempo_map.seconds_to_tick_f64(end_base_sec);
            offset = block_frames;
        }
    }

    fn dispatch_current_event(&mut self, sink: &mut impl TransportSink<E>) {
        let payload = &self.events[self.cursor].payload;
        match payload.note_action() {
            NoteAction::NoteOn { channel, note } => self.active_notes.note_on(channel, note),
            NoteAction::NoteOff { channel, note } => self.active_notes.note_off(channel, note),
            NoteAction::Other => {}
        }
        sink.on_event(payload);
        self.cursor += 1;
    }

    fn release_all_notes(&mut self, sink: &mut impl TransportSink<E>) {
        self.active_notes
            .for_each_active(|ch, note| sink.on_note_off(ch, note));
        self.active_notes.clear();
    }

    fn active_notes_at_tick(&self, target_tick: u64) -> ActiveNotes {
        let mut notes = ActiveNotes::new();
        for ev in &self.events {
            if ev.tick >= target_tick {
                break;
            }
            match ev.payload.note_action() {
                NoteAction::NoteOn { channel, note } => notes.note_on(channel, note),
                NoteAction::NoteOff { channel, note } => notes.note_off(channel, note),
                NoteAction::Other => {}
            }
        }
        notes
    }

    fn seek_to_tick(&mut self, target_tick: u64, sink: &mut impl TransportSink<E>) {
        match self.seek_policy {
            SeekPolicy::CarryHeldNotes => {
                let target_notes = self.active_notes_at_tick(target_tick);
                self.active_notes
                    .for_each_to_release(&target_notes, |ch, note| sink.on_note_off(ch, note));
                self.active_notes.intersect_in_place(&target_notes);
            }
            SeekPolicy::ReleaseAll => {
                self.release_all_notes(sink);
            }
        }

        self.playhead_tick = target_tick as f64;
        self.cursor = self.events.partition_point(|e| e.tick < target_tick);
    }
}

fn frames_between(
    base_sec_now: f64,
    target_base_sec: f64,
    speed_ratio: f64,
    sample_rate: f64,
) -> usize {
    if target_base_sec <= base_sec_now {
        return 0;
    }
    let delta_samples = ((target_base_sec - base_sec_now) / speed_ratio) * sample_rate;
    delta_samples.round().max(0.0) as usize
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ring_buffer::spsc_ring_buffer;

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    enum MidiEvent {
        NoteOn(u8, u8),
        NoteOff(u8, u8),
        ControlChange(u8, u8),
    }

    impl NoteEvent for MidiEvent {
        fn note_action(&self) -> NoteAction {
            match *self {
                Self::NoteOn(channel, note) => NoteAction::NoteOn { channel, note },
                Self::NoteOff(channel, note) => NoteAction::NoteOff { channel, note },
                Self::ControlChange(_, _) => NoteAction::Other,
            }
        }
    }

    #[derive(Default)]
    struct TestSink {
        events: Vec<(u64, MidiEvent)>,
        note_offs: Vec<(u64, u8, u8)>,
        rendered_frames: u64,
    }

    impl TransportSink<MidiEvent> for TestSink {
        fn on_event(&mut self, event: &MidiEvent) {
            self.events.push((self.rendered_frames, *event));
        }

        fn on_note_off(&mut self, channel: u8, note: u8) {
            self.note_offs.push((self.rendered_frames, channel, note));
        }

        fn render(&mut self, _offset: usize, frames: usize) {
            self.rendered_frames += frames as u64;
        }
    }

    #[test]
    fn active_notes_bitset_operations() {
        let mut a = ActiveNotes::new();
        assert_eq!(a.count(), 0);
        a.note_on(0, 60);
        a.note_on(0, 64);
        a.note_on(15, 127);
        // Out-of-range inputs are ignored safely.
        a.note_on(16, 60);
        a.note_on(0, 128);
        assert_eq!(a.count(), 3);
        assert!(a.is_active(0, 60));
        assert!(a.is_active(15, 127));
        assert!(!a.is_active(16, 60));

        let mut b = ActiveNotes::new();
        b.note_on(0, 60);
        b.note_on(1, 72);

        let mut to_release = Vec::new();
        a.for_each_to_release(&b, |ch, note| to_release.push((ch, note)));
        assert_eq!(to_release, vec![(0, 64), (15, 127)]);

        a.note_off(0, 64);
        assert_eq!(a.count(), 2);
        a.clear();
        assert_eq!(a.count(), 0);
    }

    #[test]
    fn held_note_preservation_vs_release_all_on_seek() {
        // 48000 Hz, 480 PPQN, 120 BPM => 1 tick = 50 samples.
        let map = TempoMap::new(48_000.0, 480, 120.0).expect("valid tempo map");
        let events = vec![
            // Note 60 held from tick 0..1000
            TickEvent {
                tick: 0,
                order: 0,
                payload: MidiEvent::NoteOn(0, 60),
            },
            // Note 64 held from tick 0..300
            TickEvent {
                tick: 0,
                order: 1,
                payload: MidiEvent::NoteOn(0, 64),
            },
            TickEvent {
                tick: 300,
                order: 0,
                payload: MidiEvent::NoteOff(0, 64),
            },
            TickEvent {
                tick: 1000,
                order: 0,
                payload: MidiEvent::NoteOff(0, 60),
            },
        ];

        let mut transport = Transport::new(map.clone(), events.clone());
        let mut sink = TestSink::default();

        transport.apply_command(TransportCommand::Play, &mut sink);
        // Process 100 samples (2 ticks): both note 60 and 64 are sounding.
        transport.process_block(100, &mut sink);
        assert!(transport.active_notes().is_active(0, 60));
        assert!(transport.active_notes().is_active(0, 64));

        // Seek to tick 500 under CarryHeldNotes: note 60 is still active at tick 500,
        // while note 64 ended at tick 300. Only note 64 should be released!
        transport.apply_command(TransportCommand::SeekTick(500), &mut sink);
        assert_eq!(sink.note_offs, vec![(100, 0, 64)]);
        assert!(transport.active_notes().is_active(0, 60));
        assert!(!transport.active_notes().is_active(0, 64));

        // Now test ReleaseAll policy on a fresh transport.
        let mut transport2 = Transport::new(map, events);
        let mut sink2 = TestSink::default();
        transport2.apply_command(
            TransportCommand::SetSeekPolicy(SeekPolicy::ReleaseAll),
            &mut sink2,
        );
        transport2.apply_command(TransportCommand::Play, &mut sink2);
        transport2.process_block(100, &mut sink2);
        transport2.apply_command(TransportCommand::SeekTick(500), &mut sink2);
        assert_eq!(sink2.note_offs, vec![(100, 0, 60), (100, 0, 64)]);
        assert_eq!(transport2.active_notes().count(), 0);
    }

    #[test]
    fn mid_bar_looping_with_exact_sample_alignment_and_speed_trainer() {
        // 48000 Hz, 480 PPQN, 120 BPM => 1 tick = 50 samples at 1.0x.
        // Loop [10, 20) = 10 ticks.
        // Pass 0 at 0.5x speed => 10 ticks = 1000 samples.
        // Pass 1 at 1.0x speed => 10 ticks = 500 samples.
        let map = TempoMap::new(48_000.0, 480, 120.0).expect("valid tempo map");
        let events = vec![
            TickEvent {
                tick: 10,
                order: 0,
                payload: MidiEvent::NoteOn(0, 60),
            },
            TickEvent {
                tick: 15,
                order: 0,
                payload: MidiEvent::NoteOff(0, 60),
            },
            TickEvent {
                tick: 18,
                order: 0,
                payload: MidiEvent::ControlChange(0, 64),
            },
        ];

        let trainer = SpeedTrainer::new(0.5, 1.0, 0.5, 1).expect("valid trainer");
        let mut transport = Transport::new(map, events);
        let mut sink = TestSink::default();

        transport.apply_command(
            TransportCommand::SetLoop(LoopRegion {
                start_tick: 10,
                end_tick: 20,
                enabled: true,
            }),
            &mut sink,
        );
        transport.apply_command(TransportCommand::SetSpeedTrainer(Some(trainer)), &mut sink);
        transport.apply_command(TransportCommand::SeekTick(10), &mut sink);
        transport.apply_command(TransportCommand::Play, &mut sink);

        // Process 1600 samples in 128-sample blocks (13 blocks = 1664 samples).
        // Pass 0 (0.5x):
        //   tick 10 -> sample 0
        //   tick 15 -> sample 500
        //   tick 18 -> sample 800
        //   loop wrap at tick 20 -> sample 1000 (pass becomes 1, speed becomes 1.0x)
        // Pass 1 (1.0x):
        //   tick 10 -> sample 1000
        //   tick 15 -> sample 1250
        //   tick 18 -> sample 1400
        //   loop wrap at tick 20 -> sample 1500 (pass becomes 2, speed stays clamped 1.0x)
        // Pass 2 (1.0x):
        //   tick 10 -> sample 1500
        for _ in 0..13 {
            transport.process_block(128, &mut sink);
        }

        assert_eq!(sink.rendered_frames, 1664);
        assert_eq!(transport.snapshot().loop_pass, 2);
        assert!((transport.snapshot().speed_ratio - 1.0).abs() < 1e-12);
        assert_eq!(
            sink.events,
            vec![
                (0, MidiEvent::NoteOn(0, 60)),
                (500, MidiEvent::NoteOff(0, 60)),
                (800, MidiEvent::ControlChange(0, 64)),
                (1000, MidiEvent::NoteOn(0, 60)),
                (1250, MidiEvent::NoteOff(0, 60)),
                (1400, MidiEvent::ControlChange(0, 64)),
                (1500, MidiEvent::NoteOn(0, 60)),
            ]
        );
    }

    #[test]
    fn paused_transport_still_renders_audio_tails() {
        let map = TempoMap::new(48_000.0, 480, 120.0).expect("valid tempo map");
        let mut transport: Transport<MidiEvent> = Transport::new(map, Vec::new());
        let mut sink = TestSink::default();

        transport.process_block(256, &mut sink);
        assert_eq!(sink.rendered_frames, 256);
        assert_eq!(transport.snapshot().playhead_sample, 256);
        assert_eq!(transport.snapshot().playhead_tick, 0.0);
    }

    #[test]
    fn end_to_end_lock_free_command_delivery() {
        let map = TempoMap::new(48_000.0, 480, 120.0).expect("valid tempo map");
        let events = vec![
            TickEvent {
                tick: 0,
                order: 0,
                payload: MidiEvent::NoteOn(0, 60),
            },
            TickEvent {
                tick: 4,
                order: 0,
                payload: MidiEvent::NoteOff(0, 60),
            },
        ];

        let (mut tx, mut rx) = spsc_ring_buffer::<TransportCommand>(16);
        let mut transport = Transport::new(map, events);
        let mut sink = TestSink::default();

        // UI thread pushes commands; audio thread drains and renders.
        assert!(tx.try_push(TransportCommand::SetSpeed(2.0)).is_ok());
        assert!(tx.try_push(TransportCommand::Play).is_ok());

        transport.drain_commands(&mut rx, &mut sink);
        assert!(transport.snapshot().is_playing);
        assert!((transport.snapshot().speed_ratio - 2.0).abs() < 1e-12);

        // At 2.0x speed, 4 ticks = 100 samples.
        transport.process_block(128, &mut sink);
        assert_eq!(
            sink.events,
            vec![
                (0, MidiEvent::NoteOn(0, 60)),
                (100, MidiEvent::NoteOff(0, 60)),
            ]
        );

        assert!(tx.try_push(TransportCommand::Stop).is_ok());
        transport.drain_commands(&mut rx, &mut sink);
        assert!(!transport.snapshot().is_playing);
        assert_eq!(transport.snapshot().playhead_tick, 0.0);
    }
}
