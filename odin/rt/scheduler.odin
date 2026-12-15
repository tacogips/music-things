package rt

import rtc "core"

// Sample-accurate, pull-based event scheduler.
//
// Ownership: the host provides event storage (and sort scratch during
// preparation) and keeps them alive and immutable while the scheduler is in
// use. The audio thread is the sole writer of playhead and cursor; the sink
// borrows event data and output spans for the duration of one call and must
// not re-enter, mutate inputs or retain pointers. Nothing here allocates, locks
// or blocks.
//
// Order: events are stably sorted by (sample, order, input index). For F frames
// from playhead P the block covers [P, E) with E = saturating P + F. Every
// event with sample in [P, E) is dispatched exactly once before the frames of
// its sample are rendered; render spans cover offsets [0, F) exactly once.

Timed_Event :: struct($E: typeid) {
    sample:  u64, // absolute sample frame
    order:   u32, // tie-breaker among events with the same sample
    payload: E,
}

Event_Sink :: struct($E: typeid) {
    user:     rawptr,
    // `offset` is the frame offset inside the current block at which the event fires.
    on_event: proc(user: rawptr, offset: int, event: ^E),
    render:   proc(user: rawptr, offset: int, frames: int),
}

Sched_Error :: enum u8 {
    None,
    Short_Storage,
    Size_Overflow,
    Invalid_Argument,
}

Block_Status :: enum u8 {
    Ok,
    Frames_Out_Of_Range, // negative or above the configured limit; nothing changed
    Missing_Callback,    // sink callback not set; nothing changed
}

Sample_Scheduler :: struct($E: typeid) {
    events:           []Timed_Event(E), // sorted, caller-owned
    playhead:         u64,
    cursor:           int,
    max_block_frames: int,
}

// Prepare a scheduler. `input` is copied into `storage` and stably sorted using
// `scratch`; both need at least len(input) elements. `max_block_frames` bounds
// every process_block call (0 selects DEFAULT_MAX_BLOCK_FRAMES). On error `s`
// is unchanged.
scheduler_init :: proc(
    s: ^Sample_Scheduler($E),
    storage: []Timed_Event(E),
    scratch: []Timed_Event(E),
    input: []Timed_Event(E),
    max_block_frames: int = 0,
) -> Sched_Error {
    n := len(input)
    if n > max(int) / 4 {
        return .Size_Overflow
    }
    limit := max_block_frames if max_block_frames != 0 else DEFAULT_MAX_BLOCK_FRAMES
    if limit < 0 || limit > ABSOLUTE_MAX_BLOCK_FRAMES {
        return .Invalid_Argument
    }
    if len(storage) < n || len(scratch) < n {
        return .Short_Storage
    }
    events := storage[:n]
    copy(events, input)
    stable_sort(events, scratch)
    s^ = Sample_Scheduler(E) {
        events           = events,
        playhead         = 0,
        cursor           = 0,
        max_block_frames = limit,
    }
    return .None
}

scheduler_playhead :: proc(s: ^Sample_Scheduler($E)) -> u64 {
    return s.playhead
}

scheduler_cursor :: proc(s: ^Sample_Scheduler($E)) -> int {
    return s.cursor
}

// remaining = length - cursor
scheduler_remaining_events :: proc(s: ^Sample_Scheduler($E)) -> int {
    return len(s.events) - s.cursor
}

scheduler_is_finished :: proc(s: ^Sample_Scheduler($E)) -> bool {
    return scheduler_remaining_events(s) == 0
}

// First index whose sample is >= `sample`. O(log N).
scheduler_lower_bound :: proc(s: ^Sample_Scheduler($E), sample: u64) -> int {
    lo, hi := 0, len(s.events)
    for lo < hi {
        mid := lo + (hi - lo) / 2
        if s.events[mid].sample < sample {
            lo = mid + 1
        } else {
            hi = mid
        }
    }
    return lo
}

// Reposition; the cursor lower-bounds the destination, so every event at the
// destination sample (all ties) is still pending. O(log N).
scheduler_seek :: proc(s: ^Sample_Scheduler($E), sample: u64) {
    s.playhead = sample
    s.cursor = scheduler_lower_bound(s, sample)
}

scheduler_process_block :: proc(s: ^Sample_Scheduler($E), frames: int, sink: ^Event_Sink(E)) -> Block_Status {
    if frames < 0 || frames > s.max_block_frames {
        return .Frames_Out_Of_Range
    }
    if frames == 0 {
        return .Ok
    }
    if sink == nil || sink.on_event == nil || sink.render == nil {
        return .Missing_Callback
    }

    end := rtc.block_end(s.playhead, u64(frames))
    offset := 0
    n := len(s.events)

    for s.cursor < n {
        sample := s.events[s.cursor].sample
        if !rtc.event_due(sample, end) {
            break
        }
        rel := int(rtc.event_offset(sample, s.playhead))
        if rel > offset {
            sink.render(sink.user, offset, rel - offset)
            offset = rel
        }
        // All ties at this sample dispatch before the frame is rendered.
        for s.cursor < n && s.events[s.cursor].sample <= sample {
            sink.on_event(sink.user, offset, &s.events[s.cursor].payload)
            s.cursor += 1
        }
    }

    if offset < frames {
        sink.render(sink.user, offset, frames - offset)
    }
    s.playhead = end
    return .Ok
}
