//! Drift-free musical clock, tempo map, and speed trainer.
//!
//! Converts between musical ticks (PPQN) and audio sample positions across
//! arbitrary tempo changes and speed scaling ratios without accumulating
//! rounding error.

use std::fmt;

/// A tempo change occurring at a specific musical tick.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct TempoChange {
    /// Musical tick at which this tempo takes effect.
    pub tick: u64,
    /// Tempo in beats per minute (must be positive and finite).
    pub bpm: f64,
}

/// Validation errors returned when constructing a [`TempoMap`] or [`SpeedTrainer`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ClockError {
    /// Sample rate was non-positive or non-finite.
    InvalidSampleRate,
    /// Pulses per quarter note (PPQN) was zero.
    InvalidPpqn,
    /// Tempo BPM was non-positive, non-finite, or no tempo changes were provided.
    InvalidBpm,
    /// Speed ratio or speed trainer step/pass configuration was invalid.
    InvalidSpeedRatio,
}

impl fmt::Display for ClockError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::InvalidSampleRate => write!(f, "sample rate must be positive and finite"),
            Self::InvalidPpqn => write!(f, "ppqn must be greater than zero"),
            Self::InvalidBpm => write!(f, "bpm must be positive and finite"),
            Self::InvalidSpeedRatio => {
                write!(f, "speed ratio configuration must be positive and finite")
            }
        }
    }
}

impl std::error::Error for ClockError {}

#[derive(Debug, Clone, Copy)]
struct TempoSegment {
    start_tick: u64,
    bpm: f64,
    base_seconds: f64,
    seconds_per_tick: f64,
}

/// Precomputed tempo map converting between musical ticks and sample positions.
///
/// Segment base times are computed at `1.0x` playback speed so `tick <-> sample`
/// conversions run in `O(log N)` time with zero cumulative drift.
#[derive(Debug, Clone)]
pub struct TempoMap {
    sample_rate: f64,
    ppqn: u32,
    segments: Vec<TempoSegment>,
}

impl TempoMap {
    /// Creates a constant-tempo map starting at tick `0`.
    ///
    /// # Errors
    ///
    /// Returns [`ClockError`] if `sample_rate`, `ppqn`, or `initial_bpm` is invalid.
    pub fn new(sample_rate: f64, ppqn: u32, initial_bpm: f64) -> Result<Self, ClockError> {
        Self::from_changes(
            sample_rate,
            ppqn,
            &[TempoChange {
                tick: 0,
                bpm: initial_bpm,
            }],
        )
    }

    /// Creates a tempo map from an arbitrary slice of [`TempoChange`] entries.
    ///
    /// Changes are sorted by tick. If multiple changes share the same tick, the
    /// last one in the input slice wins. If the earliest change starts after tick `0`,
    /// an implicit segment at tick `0` with that same BPM is prepended.
    ///
    /// # Errors
    ///
    /// Returns [`ClockError`] if `sample_rate`, `ppqn`, or any `bpm` is invalid,
    /// or if `changes` is empty.
    pub fn from_changes(
        sample_rate: f64,
        ppqn: u32,
        changes: &[TempoChange],
    ) -> Result<Self, ClockError> {
        if !sample_rate.is_finite() || sample_rate <= 0.0 {
            return Err(ClockError::InvalidSampleRate);
        }
        if ppqn == 0 {
            return Err(ClockError::InvalidPpqn);
        }
        if changes.is_empty() {
            return Err(ClockError::InvalidBpm);
        }
        for change in changes {
            if !change.bpm.is_finite() || change.bpm <= 0.0 {
                return Err(ClockError::InvalidBpm);
            }
        }

        let mut sorted = changes.to_vec();
        sorted.sort_by_key(|c| c.tick);

        // Deduplicate identical ticks, keeping the last entry for each tick.
        let mut deduped: Vec<TempoChange> = Vec::with_capacity(sorted.len() + 1);
        for change in sorted {
            if let Some(last) = deduped.last_mut() {
                if last.tick == change.tick {
                    last.bpm = change.bpm;
                    continue;
                }
            }
            deduped.push(change);
        }

        // Ensure a segment always covers tick 0.
        if deduped[0].tick > 0 {
            let first_bpm = deduped[0].bpm;
            deduped.insert(
                0,
                TempoChange {
                    tick: 0,
                    bpm: first_bpm,
                },
            );
        }

        let ppqn_f = f64::from(ppqn);
        let mut segments = Vec::with_capacity(deduped.len());
        let mut base_seconds = 0.0;

        for (i, change) in deduped.iter().enumerate() {
            if i > 0 {
                let prev: &TempoSegment = &segments[i - 1];
                let delta_ticks = (change.tick - prev.start_tick) as f64;
                base_seconds = prev.base_seconds + delta_ticks * prev.seconds_per_tick;
            }
            let seconds_per_tick = 60.0 / (change.bpm * ppqn_f);
            segments.push(TempoSegment {
                start_tick: change.tick,
                bpm: change.bpm,
                base_seconds,
                seconds_per_tick,
            });
        }

        Ok(Self {
            sample_rate,
            ppqn,
            segments,
        })
    }

    /// Returns the sample rate in Hz.
    #[must_use]
    pub fn sample_rate(&self) -> f64 {
        self.sample_rate
    }

    /// Returns the pulses per quarter note (PPQN).
    #[must_use]
    pub fn ppqn(&self) -> u32 {
        self.ppqn
    }

    /// Returns the active BPM at `tick`.
    #[must_use]
    pub fn bpm_at_tick(&self, tick: u64) -> f64 {
        let idx = self.segment_index_for_tick(tick);
        self.segments[idx].bpm
    }

    /// Converts an integer musical `tick` to elapsed seconds at `1.0x` playback speed.
    #[must_use]
    pub fn tick_to_seconds(&self, tick: u64) -> f64 {
        let idx = self.segment_index_for_tick(tick);
        let seg = &self.segments[idx];
        seg.base_seconds + (tick - seg.start_tick) as f64 * seg.seconds_per_tick
    }

    /// Converts a floating-point musical `tick` to elapsed seconds at `1.0x` playback speed.
    #[must_use]
    pub(crate) fn tick_f64_to_seconds(&self, tick: f64) -> f64 {
        if !tick.is_finite() || tick <= 0.0 {
            return 0.0;
        }
        let idx = self
            .segments
            .partition_point(|s| (s.start_tick as f64) <= tick)
            .saturating_sub(1);
        let seg = &self.segments[idx];
        seg.base_seconds + (tick - seg.start_tick as f64) * seg.seconds_per_tick
    }

    /// Converts elapsed seconds at `1.0x` playback speed to a floating-point musical tick.
    #[must_use]
    pub(crate) fn seconds_to_tick_f64(&self, base_seconds: f64) -> f64 {
        if !base_seconds.is_finite() || base_seconds <= 0.0 {
            return 0.0;
        }
        let idx = self
            .segments
            .partition_point(|s| s.base_seconds <= base_seconds)
            .saturating_sub(1);
        let seg = &self.segments[idx];
        seg.start_tick as f64 + (base_seconds - seg.base_seconds) / seg.seconds_per_tick
    }

    /// Converts a musical `tick` to an exact floating-point sample position at `speed_ratio`.
    ///
    /// If `speed_ratio` is non-positive or non-finite, `1.0` is used as a safe fallback.
    #[must_use]
    pub fn tick_to_sample_f64(&self, tick: u64, speed_ratio: f64) -> f64 {
        let speed = sanitize_speed(speed_ratio);
        (self.tick_to_seconds(tick) / speed) * self.sample_rate
    }

    /// Converts a musical `tick` to the nearest integer sample frame at `speed_ratio`.
    #[must_use]
    pub fn tick_to_sample(&self, tick: u64, speed_ratio: f64) -> u64 {
        self.tick_to_sample_f64(tick, speed_ratio).round().max(0.0) as u64
    }

    /// Converts a floating-point `sample` position at `speed_ratio` to a musical tick.
    #[must_use]
    pub fn sample_to_tick_f64(&self, sample: f64, speed_ratio: f64) -> f64 {
        if !sample.is_finite() || sample <= 0.0 {
            return 0.0;
        }
        let speed = sanitize_speed(speed_ratio);
        let base_seconds = (sample / self.sample_rate) * speed;
        self.seconds_to_tick_f64(base_seconds)
    }

    /// Converts an integer `sample` frame at `speed_ratio` to the nearest musical tick.
    #[must_use]
    pub fn sample_to_tick(&self, sample: u64, speed_ratio: f64) -> u64 {
        self.sample_to_tick_f64(sample as f64, speed_ratio)
            .round()
            .max(0.0) as u64
    }

    fn segment_index_for_tick(&self, tick: u64) -> usize {
        self.segments
            .partition_point(|s| s.start_tick <= tick)
            .saturating_sub(1)
    }
}

fn sanitize_speed(speed_ratio: f64) -> f64 {
    if speed_ratio.is_finite() && speed_ratio > 0.0 {
        speed_ratio
    } else {
        1.0
    }
}

/// Deterministic speed progression across repeated loop passes.
///
/// Supports both ramping up (`start_ratio < target_ratio`) and ramping down
/// (`start_ratio > target_ratio`), clamping once `target_ratio` is reached.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct SpeedTrainer {
    /// Initial speed ratio on pass `0`.
    pub start_ratio: f64,
    /// Target speed ratio to clamp at.
    pub target_ratio: f64,
    /// Non-negative speed delta applied every `passes_per_step` loop wraps.
    pub step_ratio: f64,
    /// Number of loop passes before advancing by `step_ratio` (at least `1`).
    pub passes_per_step: u32,
}

impl SpeedTrainer {
    /// Constructs a validated [`SpeedTrainer`].
    ///
    /// # Errors
    ///
    /// Returns [`ClockError::InvalidSpeedRatio`] if `start_ratio <= 0.0`,
    /// `target_ratio <= 0.0`, `step_ratio < 0.0`, any ratio is non-finite,
    /// or `passes_per_step == 0`.
    pub fn new(
        start_ratio: f64,
        target_ratio: f64,
        step_ratio: f64,
        passes_per_step: u32,
    ) -> Result<Self, ClockError> {
        if !start_ratio.is_finite()
            || start_ratio <= 0.0
            || !target_ratio.is_finite()
            || target_ratio <= 0.0
            || !step_ratio.is_finite()
            || step_ratio < 0.0
            || passes_per_step == 0
        {
            return Err(ClockError::InvalidSpeedRatio);
        }

        Ok(Self {
            start_ratio,
            target_ratio,
            step_ratio,
            passes_per_step,
        })
    }

    /// Computes the playback speed ratio for the given zero-based loop `pass`.
    #[must_use]
    pub fn ratio_for_pass(&self, pass: u32) -> f64 {
        let steps = pass / self.passes_per_step.max(1);
        let delta = f64::from(steps) * self.step_ratio;
        if self.start_ratio <= self.target_ratio {
            (self.start_ratio + delta).min(self.target_ratio)
        } else {
            (self.start_ratio - delta).max(self.target_ratio)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn validation_errors() {
        assert_eq!(
            TempoMap::new(0.0, 480, 120.0).unwrap_err(),
            ClockError::InvalidSampleRate
        );
        assert_eq!(
            TempoMap::new(f64::NAN, 480, 120.0).unwrap_err(),
            ClockError::InvalidSampleRate
        );
        assert_eq!(
            TempoMap::new(48_000.0, 0, 120.0).unwrap_err(),
            ClockError::InvalidPpqn
        );
        assert_eq!(
            TempoMap::new(48_000.0, 480, -10.0).unwrap_err(),
            ClockError::InvalidBpm
        );
        assert_eq!(
            TempoMap::from_changes(48_000.0, 480, &[]).unwrap_err(),
            ClockError::InvalidBpm
        );
        assert_eq!(
            SpeedTrainer::new(0.0, 1.0, 0.05, 1).unwrap_err(),
            ClockError::InvalidSpeedRatio
        );
        assert_eq!(
            SpeedTrainer::new(0.5, 1.0, -0.05, 1).unwrap_err(),
            ClockError::InvalidSpeedRatio
        );
        assert_eq!(
            SpeedTrainer::new(0.5, 1.0, 0.05, 0).unwrap_err(),
            ClockError::InvalidSpeedRatio
        );
    }

    #[test]
    fn zero_cumulative_drift_over_one_hour_timeline() {
        // 120 BPM = 2 beats/sec = 7200 beats/hour.
        // At 480 PPQN, 1 hour = 3,456,000 ticks = 3600.0 seconds = 172,800,000 samples @ 48 kHz.
        let map = TempoMap::new(48_000.0, 480, 120.0).expect("valid tempo map");
        let one_hour_ticks: u64 = 7200 * 480;
        let expected_samples: u64 = 3600 * 48_000;

        assert_eq!(map.tick_to_sample(one_hour_ticks, 1.0), expected_samples);
        assert!((map.tick_to_seconds(one_hour_ticks) - 3600.0).abs() < 1e-9);
        assert_eq!(map.sample_to_tick(expected_samples, 1.0), one_hour_ticks);

        // At 0.5x speed, 1 hour of musical time takes 2 hours of samples.
        assert_eq!(
            map.tick_to_sample(one_hour_ticks, 0.5),
            expected_samples * 2
        );
        assert_eq!(
            map.sample_to_tick(expected_samples * 2, 0.5),
            one_hour_ticks
        );
    }

    #[test]
    fn multi_tempo_map_dedup_and_roundtrip() {
        let changes = [
            TempoChange {
                tick: 960,
                bpm: 60.0,
            },
            TempoChange {
                tick: 0,
                bpm: 100.0,
            },
            // Duplicate tick 0: last entry (120.0) should win.
            TempoChange {
                tick: 0,
                bpm: 120.0,
            },
            TempoChange {
                tick: 1920,
                bpm: 240.0,
            },
        ];
        let map = TempoMap::from_changes(48_000.0, 480, &changes).expect("valid tempo map");
        assert_eq!(map.bpm_at_tick(0), 120.0);
        assert_eq!(map.bpm_at_tick(959), 120.0);
        assert_eq!(map.bpm_at_tick(960), 60.0);
        assert_eq!(map.bpm_at_tick(1920), 240.0);

        // Segment 0: 960 ticks (2 beats) @ 120 BPM = 1.0 s
        assert!((map.tick_to_seconds(960) - 1.0).abs() < 1e-12);
        // Segment 1: +960 ticks (2 beats) @ 60 BPM = +2.0 s => 3.0 s
        assert!((map.tick_to_seconds(1920) - 3.0).abs() < 1e-12);
        // Segment 2: +960 ticks (2 beats) @ 240 BPM = +0.5 s => 3.5 s
        assert!((map.tick_to_seconds(2880) - 3.5).abs() < 1e-12);

        for &speed in &[0.5, 0.75, 1.0, 1.5] {
            for tick in (0..=3840).step_by(120) {
                let sample = map.tick_to_sample_f64(tick, speed);
                let roundtrip = map.sample_to_tick_f64(sample, speed);
                assert!(
                    (roundtrip - tick as f64).abs() < 1e-9,
                    "roundtrip mismatch at tick {tick}, speed {speed}: {roundtrip}"
                );
            }
        }
    }

    #[test]
    fn speed_trainer_ramp_up_and_down() {
        let up = SpeedTrainer::new(0.5, 1.0, 0.2, 2).expect("valid trainer");
        assert!((up.ratio_for_pass(0) - 0.5).abs() < 1e-12);
        assert!((up.ratio_for_pass(1) - 0.5).abs() < 1e-12);
        assert!((up.ratio_for_pass(2) - 0.7).abs() < 1e-12);
        assert!((up.ratio_for_pass(4) - 0.9).abs() < 1e-12);
        assert!((up.ratio_for_pass(6) - 1.0).abs() < 1e-12);
        assert!((up.ratio_for_pass(100) - 1.0).abs() < 1e-12);

        let down = SpeedTrainer::new(1.2, 0.8, 0.15, 1).expect("valid trainer");
        assert!((down.ratio_for_pass(0) - 1.2).abs() < 1e-12);
        assert!((down.ratio_for_pass(1) - 1.05).abs() < 1e-12);
        assert!((down.ratio_for_pass(2) - 0.9).abs() < 1e-12);
        assert!((down.ratio_for_pass(3) - 0.8).abs() < 1e-12);
        assert!((down.ratio_for_pass(10) - 0.8).abs() < 1e-12);
    }
}
