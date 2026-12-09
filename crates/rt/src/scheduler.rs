//! Non-timer, audio-callback-driven sample-accurate event scheduler.
//!
//! Advances strictly by rendered sample counts and splits each audio block at
//! exact event timestamps so every event fires on its target sample with zero
//! timer jitter and zero audio-thread allocation.

/// An event scheduled at an exact absolute sample frame.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct TimedEvent<E> {
    /// Absolute sample frame at which the event should fire.
    pub sample: u64,
    /// Deterministic tie-breaker for events sharing the same `sample`.
    pub order: u32,
    /// User-defined event payload.
    pub payload: E,
}

/// Sink receiving events and sub-block render requests from [`SampleScheduler`].
pub trait EventSink<E> {
    /// Dispatches an event at the current exact sample boundary.
    fn on_event(&mut self, event: &E);

    /// Renders `frames` samples starting at buffer index `offset`.
    fn render(&mut self, offset: usize, frames: usize);
}

/// Sample-accurate, pull-based event scheduler.
#[derive(Debug, Clone)]
pub struct SampleScheduler<E> {
    events: Vec<TimedEvent<E>>,
    playhead: u64,
    cursor: usize,
}

impl<E> SampleScheduler<E> {
    /// Creates a new scheduler from `events`, sorting them deterministically
    /// by `(sample, order)`.
    #[must_use]
    pub fn new(mut events: Vec<TimedEvent<E>>) -> Self {
        events.sort_by_key(|e| (e.sample, e.order));
        Self {
            events,
            playhead: 0,
            cursor: 0,
        }
    }

    /// Returns the current playhead position in absolute sample frames.
    #[must_use]
    pub fn playhead(&self) -> u64 {
        self.playhead
    }

    /// Returns the number of events remaining at or after the current cursor.
    #[must_use]
    pub fn remaining_events(&self) -> usize {
        self.events.len().saturating_sub(self.cursor)
    }

    /// Returns `true` when all scheduled events have been dispatched.
    #[must_use]
    pub fn is_finished(&self) -> bool {
        self.cursor >= self.events.len()
    }

    /// Repositions the playhead to `sample` in `O(log N)` time with zero allocations.
    pub fn seek(&mut self, sample: u64) {
        self.playhead = sample;
        self.cursor = self.events.partition_point(|e| e.sample < sample);
    }

    /// Processes a block of `block_frames` samples, splitting render calls at
    /// every event boundary within `[playhead, playhead + block_frames)`.
    pub fn process_block(&mut self, block_frames: usize, sink: &mut impl EventSink<E>) {
        if block_frames == 0 {
            return;
        }

        let block_end = self.playhead.saturating_add(block_frames as u64);
        let mut offset: usize = 0;

        while self.cursor < self.events.len() {
            let event_sample = self.events[self.cursor].sample;
            if event_sample >= block_end {
                break;
            }

            let rel = event_sample.saturating_sub(self.playhead) as usize;
            if rel > offset {
                sink.render(offset, rel - offset);
                offset = rel;
            }

            while self.cursor < self.events.len() && self.events[self.cursor].sample <= event_sample
            {
                sink.on_event(&self.events[self.cursor].payload);
                self.cursor += 1;
            }
        }

        if offset < block_frames {
            sink.render(offset, block_frames - offset);
        }

        self.playhead = block_end;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[derive(Debug, PartialEq, Eq)]
    enum Action {
        Event(u32),
        Render(usize, usize),
    }

    #[derive(Default)]
    struct LogSink {
        log: Vec<Action>,
    }

    impl EventSink<u32> for LogSink {
        fn on_event(&mut self, event: &u32) {
            self.log.push(Action::Event(*event));
        }

        fn render(&mut self, offset: usize, frames: usize) {
            self.log.push(Action::Render(offset, frames));
        }
    }

    #[test]
    fn splits_blocks_at_exact_sample_boundaries_and_preserves_order() {
        // Deliberately unsorted input.
        let events = vec![
            TimedEvent {
                sample: 128,
                order: 0,
                payload: 4,
            },
            TimedEvent {
                sample: 64,
                order: 2,
                payload: 3,
            },
            TimedEvent {
                sample: 64,
                order: 1,
                payload: 2,
            },
            TimedEvent {
                sample: 0,
                order: 0,
                payload: 1,
            },
        ];

        let mut sched = SampleScheduler::new(events);
        let mut sink = LogSink::default();

        sched.process_block(128, &mut sink);
        assert_eq!(sched.playhead(), 128);
        assert_eq!(sched.remaining_events(), 1);
        assert!(!sched.is_finished());
        assert_eq!(
            sink.log,
            vec![
                Action::Event(1),
                Action::Render(0, 64),
                Action::Event(2),
                Action::Event(3),
                Action::Render(64, 64),
            ]
        );

        sink.log.clear();
        sched.process_block(64, &mut sink);
        assert_eq!(sched.playhead(), 192);
        assert!(sched.is_finished());
        assert_eq!(sink.log, vec![Action::Event(4), Action::Render(0, 64)]);
    }

    #[test]
    fn zero_length_block_is_noop() {
        let events = vec![TimedEvent {
            sample: 0,
            order: 0,
            payload: 42,
        }];
        let mut sched = SampleScheduler::new(events);
        let mut sink = LogSink::default();

        sched.process_block(0, &mut sink);
        assert!(sink.log.is_empty());
        assert_eq!(sched.playhead(), 0);
        assert_eq!(sched.remaining_events(), 1);
    }

    #[test]
    fn seek_repositions_playhead_and_cursor() {
        let events = vec![
            TimedEvent {
                sample: 10,
                order: 0,
                payload: 1,
            },
            TimedEvent {
                sample: 50,
                order: 0,
                payload: 2,
            },
            TimedEvent {
                sample: 100,
                order: 0,
                payload: 3,
            },
        ];
        let mut sched = SampleScheduler::new(events);
        let mut sink = LogSink::default();

        sched.seek(50);
        assert_eq!(sched.playhead(), 50);
        assert_eq!(sched.remaining_events(), 2);

        sched.process_block(60, &mut sink);
        assert_eq!(
            sink.log,
            vec![
                Action::Event(2),
                Action::Render(0, 50),
                Action::Event(3),
                Action::Render(50, 10),
            ]
        );
        assert!(sched.is_finished());

        // Seek backward replays earlier events.
        sink.log.clear();
        sched.seek(0);
        assert_eq!(sched.remaining_events(), 3);
        sched.process_block(20, &mut sink);
        assert_eq!(
            sink.log,
            vec![
                Action::Render(0, 10),
                Action::Event(1),
                Action::Render(10, 10)
            ]
        );
    }
}
