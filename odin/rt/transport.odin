package rt

import rtc "core"

// Musical transport over caller-owned storage.
//
// Ownership
//   * Preparation (`transport_init`) validates and sorts events in caller
//     storage, builds seek checkpoints, and publishes nothing on failure.
//   * The tempo map, events, checkpoints and payload referents stay immutable
//     and alive until the final callback. Replace an instance only at quiescence.
//   * The audio thread is the sole reader/writer of all mutable state. Commands
//     come from a single producer through an SPSC ring and are applied here
//     (`transport_apply_command`) or drained once per block
//     (`transport_drain_commands`). Snapshots for other threads must be copied
//     through a separate SPSC channel.
//   * Sinks borrow event data for one call; no re-entry, no retained pointers.
//
// Time
//   Elapsed samples are kept apart from musical time. Each constant-speed run
//   has an anchor (unrounded musical seconds at speed 1) and counts the frames
//   rendered since. Boundary deadlines are the nearest frame of
//   (seconds(boundary) - anchor) * rate / speed, minus the run's elapsed
//   frames, floored at zero. Block splits and events never reset the phase;
//   only seek, loop wrap, speed change and stop re-anchor. The run counter is
//   rebased (an exact re-anchor at the current position) before it can exceed
//   2^40 frames.
//
// Realtime bound: a block makes at most 2F + 2 loop wraps (F positive-distance
// wraps plus F + 1 zero-distance wraps), each costing O(log segments + log N)
// plus one traversal of the events it dispatches. No allocation, locks, OS
// calls, formatting or retries.

Tick_Event :: struct($E: typeid) {
    tick:    u64,
    order:   u32,
    payload: E,
}

Loop_Region :: struct {
    start_tick: u64, // inclusive
    end_tick:   u64, // exclusive: playback wraps to start_tick
    enabled:    bool,
}

Seek_Policy :: enum u8 {
    Carry_Held_Notes, // release only notes absent at the destination
    Release_All,      // release everything before the jump
}

Command_Kind :: enum u8 {
    Play,
    Pause,
    Stop,
    Seek_Tick,
    Set_Loop,
    Set_Speed,
    Set_Speed_Trainer,
    Set_Seek_Policy,
}

// Flat, copy-safe command suitable for the SPSC ring.
Transport_Command :: struct {
    kind:            Command_Kind,
    policy:          Seek_Policy,
    trainer_enabled: bool,
    tick:            u64,
    speed:           f64,
    loop_region:     Loop_Region,
    trainer:         Speed_Trainer,
}

cmd_play :: proc() -> Transport_Command {
    return Transport_Command{kind = .Play}
}
cmd_pause :: proc() -> Transport_Command {
    return Transport_Command{kind = .Pause}
}
cmd_stop :: proc() -> Transport_Command {
    return Transport_Command{kind = .Stop}
}
cmd_seek_tick :: proc(tick: u64) -> Transport_Command {
    return Transport_Command{kind = .Seek_Tick, tick = tick}
}
cmd_set_loop :: proc(region: Loop_Region) -> Transport_Command {
    return Transport_Command{kind = .Set_Loop, loop_region = region}
}
cmd_set_speed :: proc(speed: f64) -> Transport_Command {
    return Transport_Command{kind = .Set_Speed, speed = speed}
}
cmd_set_speed_trainer :: proc(trainer: Speed_Trainer, enabled: bool) -> Transport_Command {
    return Transport_Command{kind = .Set_Speed_Trainer, trainer = trainer, trainer_enabled = enabled}
}
cmd_set_seek_policy :: proc(policy: Seek_Policy) -> Transport_Command {
    return Transport_Command{kind = .Set_Seek_Policy, policy = policy}
}

Transport_Snapshot :: struct {
    playhead_tick:    f64,
    elapsed_samples:  u64,
    is_playing:       bool,
    speed_ratio:      f64,
    loop_pass:        u32,
}

Transport_Sink :: struct($E: typeid) {
    user:        rawptr,
    // `offset` is the frame offset inside the current block (0 for commands
    // applied between blocks).
    on_event:    proc(user: rawptr, offset: int, event: ^E),
    on_note_off: proc(user: rawptr, offset: int, channel: u8, note: u8),
    render:      proc(user: rawptr, offset: int, frames: int),
}

Transport_Error :: enum u8 {
    None,
    Invalid_Argument,
    Short_Storage,
    Size_Overflow,
    Unrepresentable_Timeline, // boundaries cannot be distinguished in f64 frames
}

Transport :: struct($E: typeid) {
    tempo:               Tempo_Map,
    events:              []Tick_Event(E),
    checkpoints:         []Active_Notes, // checkpoint j = notes after the first j*K events
    checkpoint_interval: int,
    classify:            proc(payload: ^E) -> Note_Action,
    max_block_frames:    int,

    // Run anchor.
    anchor_seconds:      f64, // unrounded seconds at speed 1
    anchor_tick:         f64, // musical tick of the anchor (exact after a seek)
    run_frames:          u64, // frames rendered since the anchor

    elapsed_samples:     u64,
    cursor:              int,
    playing:             bool,
    pending_wrap:        bool, // loop end reached exactly at the end of a block
    speed:               f64,
    loop_region:         Loop_Region,
    trainer:             Speed_Trainer,
    trainer_enabled:     bool,
    loop_pass:           u32,
    policy:              Seek_Policy,
    notes:               Active_Notes,
}

// ---------------------------------------------------------------- preparation

// Checkpoints needed for `event_count` events and interval K.
transport_required_checkpoints :: proc(event_count: int, interval: int) -> (count: int, err: Transport_Error) {
    if event_count < 0 || interval <= 0 || event_count > max(int) / 4 {
        return 0, .Invalid_Argument
    }
    return event_count / interval + 1, .None
}

// Prepare a transport, stopped at tick 0, speed 1, pass 0, loop and trainer
// off, policy Carry_Held_Notes. `input` is copied to `event_storage` and
// stably sorted by (tick, order, input index) with `sort_scratch`; both need
// >= len(input) elements. `checkpoint_storage` needs
// transport_required_checkpoints(len(input), interval) elements.
// `tempo` is copied by value but its segments must outlive the transport.
// `max_block_frames` of 0 selects DEFAULT_MAX_BLOCK_FRAMES. On error `t` is
// unchanged.
transport_init :: proc(
    t: ^Transport($E),
    tempo: Tempo_Map,
    event_storage: []Tick_Event(E),
    sort_scratch: []Tick_Event(E),
    input: []Tick_Event(E),
    checkpoint_storage: []Active_Notes,
    checkpoint_interval: int,
    classify: proc(payload: ^E) -> Note_Action,
    max_block_frames: int = 0,
) -> Transport_Error {
    if classify == nil || len(tempo.segments) == 0 || !(tempo.sample_rate > 0) || !is_finite(tempo.sample_rate) || tempo.ppqn == 0 {
        return .Invalid_Argument
    }
    n := len(input)
    need_checkpoints, ce := transport_required_checkpoints(n, checkpoint_interval)
    if ce != .None {
        return ce
    }
    limit := max_block_frames if max_block_frames != 0 else DEFAULT_MAX_BLOCK_FRAMES
    if limit < 0 || limit > ABSOLUTE_MAX_BLOCK_FRAMES {
        return .Invalid_Argument
    }
    if len(event_storage) < n || len(sort_scratch) < n || len(checkpoint_storage) < need_checkpoints {
        return .Short_Storage
    }

    // Boundaries must be distinguishable: the last event, in frames at speed 1,
    // has to stay inside f64's exact integer range.
    tmap := tempo
    if n > 0 {
        last_tick := input[0].tick
        for i in 1 ..< n {
            last_tick = max(last_tick, input[i].tick)
        }
        frames := tempo_tick_to_seconds(&tmap, last_tick) * tmap.sample_rate
        if !is_finite(frames) || frames >= F64_EXACT_LIMIT {
            return .Unrepresentable_Timeline
        }
    }

    events := event_storage[:n]
    copy(events, input)
    stable_sort(events, sort_scratch)

    // Prefix bitsets every K events.
    cur: Active_Notes
    checkpoint_storage[0] = cur
    for i in 0 ..< n {
        notes_apply(&cur, classify(&events[i].payload))
        if (i + 1) % checkpoint_interval == 0 {
            checkpoint_storage[(i + 1) / checkpoint_interval] = cur
        }
    }

    t^ = Transport(E) {
        tempo               = tmap,
        events              = events,
        checkpoints         = checkpoint_storage[:need_checkpoints],
        checkpoint_interval = checkpoint_interval,
        classify            = classify,
        max_block_frames    = limit,
        speed               = 1,
        policy              = .Carry_Held_Notes,
    }
    return .None
}

// ---------------------------------------------------------------- observation

transport_snapshot :: proc(t: ^Transport($E)) -> Transport_Snapshot {
    return Transport_Snapshot {
        playhead_tick = transport_current_tick(t),
        elapsed_samples = t.elapsed_samples,
        is_playing = t.playing,
        speed_ratio = t.speed,
        loop_pass = t.loop_pass,
    }
}

// Read-only view of sounding notes (audio thread / quiescent only).
transport_active_notes :: proc(t: ^Transport($E)) -> ^Active_Notes {
    return &t.notes
}

transport_cursor :: proc(t: ^Transport($E)) -> int {
    return t.cursor
}

transport_has_pending_wrap :: proc(t: ^Transport($E)) -> bool {
    return t.pending_wrap
}

transport_loop :: proc(t: ^Transport($E)) -> Loop_Region {
    return t.loop_region
}

transport_seek_policy :: proc(t: ^Transport($E)) -> Seek_Policy {
    return t.policy
}

transport_current_seconds :: proc(t: ^Transport($E)) -> f64 {
    return t.anchor_seconds + f64(t.run_frames) * t.speed / t.tempo.sample_rate
}

// Fractional musical tick by inverse conversion of the exact run position.
transport_current_tick :: proc(t: ^Transport($E)) -> f64 {
    if t.run_frames == 0 {
        return t.anchor_tick
    }
    return tempo_seconds_to_tick(&t.tempo, transport_current_seconds(t))
}

// ---------------------------------------------------------------- internals

@(private = "file")
events_lower_bound :: proc(events: []Tick_Event($E), tick: u64) -> int {
    lo, hi := 0, len(events)
    for lo < hi {
        mid := lo + (hi - lo) / 2
        if events[mid].tick < tick {
            lo = mid + 1
        } else {
            hi = mid
        }
    }
    return lo
}

// Fold of the events strictly before `tick`: one binary search, one
// checkpoint and fewer than K note updates.
transport_notes_at_tick :: proc(t: ^Transport($E), tick: u64) -> Active_Notes {
    m := events_lower_bound(t.events, tick)
    j := m / t.checkpoint_interval
    notes := t.checkpoints[j]
    for i in j * t.checkpoint_interval ..< m {
        notes_apply(&notes, t.classify(&t.events[i].payload))
    }
    return notes
}

@(private = "file")
emit_releases :: proc(set: ^Active_Notes, sink: ^Transport_Sink($E), offset: int) {
    from := 0
    for {
        ch, note, next, ok := notes_next(set, from)
        if !ok {
            break
        }
        sink.on_note_off(sink.user, offset, ch, note)
        from = next
    }
}

@(private = "file")
release_all :: proc(t: ^Transport($E), sink: ^Transport_Sink(E), offset: int) {
    emit_releases(&t.notes, sink, offset)
    notes_clear(&t.notes)
}

@(private = "file")
reanchor :: proc(t: ^Transport($E), seconds: f64, tick: f64) {
    t.anchor_seconds = seconds
    t.anchor_tick = tick
    t.run_frames = 0
}

// Re-anchor at the current exact position (speed change, run rebasing).
@(private = "file")
reanchor_here :: proc(t: ^Transport($E)) {
    tick := transport_current_tick(t)
    seconds := transport_current_seconds(t)
    reanchor(t, seconds, tick)
}

@(private = "file")
seek_internal :: proc(t: ^Transport($E), tick: u64, sink: ^Transport_Sink(E), offset: int) {
    switch t.policy {
    case .Carry_Held_Notes:
        target := transport_notes_at_tick(t, tick)
        release := notes_difference(&t.notes, &target)
        emit_releases(&release, sink, offset)
        notes_intersect(&t.notes, &target)
    case .Release_All:
        release_all(t, sink, offset)
    }
    t.cursor = events_lower_bound(t.events, tick)
    reanchor(t, tempo_tick_to_seconds(&t.tempo, tick), f64(tick))
    t.pending_wrap = false
}

// Nearest-frame deadline of musical time `target_seconds` from the run anchor.
@(private = "file")
frames_to :: proc(t: ^Transport($E), target_seconds: f64) -> u64 {
    delta := target_seconds - t.anchor_seconds
    if !(delta > 0) {
        return 0
    }
    total := round_half_up_u64(delta * t.tempo.sample_rate / t.speed)
    return rtc.frames_until(total, t.run_frames)
}

@(private = "file")
sink_ready :: proc(sink: ^Transport_Sink($E)) -> bool {
    return sink != nil && sink.on_event != nil && sink.on_note_off != nil && sink.render != nil
}

// ---------------------------------------------------------------- commands

// Apply one command on the audio thread. Invalid payloads (bad speed or
// trainer) are ignored and leave all state unchanged. Missing sink callbacks
// are reported by returning false before any mutation.
transport_apply_command :: proc(t: ^Transport($E), cmd: Transport_Command, sink: ^Transport_Sink(E)) -> bool {
    if !sink_ready(sink) {
        return false
    }
    switch cmd.kind {
    case .Play:
        t.playing = true
    case .Pause:
        t.playing = false
        release_all(t, sink, 0)
    case .Stop:
        t.playing = false
        release_all(t, sink, 0)
        t.cursor = 0
        t.loop_pass = 0
        t.pending_wrap = false
        if t.trainer_enabled {
            t.speed = speed_trainer_ratio_for_pass(t.trainer, 0)
        }
        reanchor(t, 0, 0)
    case .Seek_Tick:
        seek_internal(t, cmd.tick, sink, 0)
    case .Set_Loop:
        region := cmd.loop_region
        region.enabled = rtc.loop_is_active(region.enabled, region.start_tick, region.end_tick)
        t.loop_region = region
        t.pending_wrap = false
    case .Set_Speed:
        if speed_is_valid(t.tempo.sample_rate, cmd.speed) && cmd.speed != t.speed {
            reanchor_here(t)
            t.speed = cmd.speed
        }
    case .Set_Speed_Trainer:
        if !cmd.trainer_enabled {
            t.trainer_enabled = false
            t.loop_pass = 0
        } else if speed_trainer_is_valid(cmd.trainer) &&
           speed_is_valid(t.tempo.sample_rate, cmd.trainer.start_ratio) &&
           speed_is_valid(t.tempo.sample_rate, cmd.trainer.target_ratio) {
            t.trainer = cmd.trainer
            t.trainer_enabled = true
            t.loop_pass = 0
            ratio := speed_trainer_ratio_for_pass(cmd.trainer, 0)
            if ratio != t.speed {
                reanchor_here(t)
                t.speed = ratio
            }
        }
    case .Set_Seek_Policy:
        t.policy = cmd.policy
    }
    return true
}

// Drain at most min(entry count, budget) queued commands, FIFO, and return the
// number applied. The entry count is one acquire snapshot: commands pushed
// during the drain wait for the next one, so a refilling producer cannot
// extend the work. Use DRAIN_UNLIMITED for no cap beyond the entry count.
transport_drain_commands :: proc(
    t: ^Transport($E),
    rx: Consumer(Transport_Command),
    sink: ^Transport_Sink(E),
    budget: int,
) -> int {
    if budget <= 0 || !sink_ready(sink) {
        return 0
    }
    count := min(consumer_len(rx), budget)
    applied := 0
    for _ in 0 ..< count {
        cmd, ok := consumer_try_pop(rx)
        if !ok {
            break
        }
        transport_apply_command(t, cmd, sink)
        applied += 1
    }
    return applied
}

// ---------------------------------------------------------------- processing

@(private = "file")
transport_do_wrap :: proc(t: ^Transport($E), sink: ^Transport_Sink(E), offset: int) {
    t.loop_pass = rtc.sat_incr_u32(t.loop_pass)
    if t.trainer_enabled {
        t.speed = speed_trainer_ratio_for_pass(t.trainer, t.loop_pass)
    }
    // Wrap target: start + (end - start) mod (end - start) == start.
    target := rtc.loop_wrap_tick(t.loop_region.start_tick, t.loop_region.end_tick, t.loop_region.end_tick)
    seek_internal(t, target, sink, offset)
}

@(private = "file")
dispatch_event :: proc(t: ^Transport($E), sink: ^Transport_Sink(E), offset: int) {
    ev := &t.events[t.cursor]
    notes_apply(&t.notes, t.classify(&ev.payload))
    sink.on_event(sink.user, offset, &ev.payload)
    t.cursor += 1
}

// Render one block of `frames` frames. Frame limits and callbacks are checked
// before any mutation. Paused or stopped blocks render one tail span and add
// to the elapsed sample counter without moving musical time.
transport_process_block :: proc(t: ^Transport($E), frames: int, sink: ^Transport_Sink(E)) -> Block_Status {
    if frames < 0 || frames > t.max_block_frames {
        return .Frames_Out_Of_Range
    }
    if frames == 0 {
        return .Ok
    }
    if !sink_ready(sink) {
        return .Missing_Callback
    }
    frames64 := u64(frames)

    if !t.playing {
        sink.render(sink.user, 0, frames)
        t.elapsed_samples = rtc.sat_add(t.elapsed_samples, frames64)
        return .Ok
    }

    if rtc.needs_rebase(t.run_frames) {
        reanchor_here(t)
    }

    offset := 0
    zero_wraps := 0
    for offset < frames {
        remaining := frames - offset
        remaining64 := u64(remaining)

        // Next loop-end boundary, if the loop applies at this position.
        have_loop := false
        loop_distance := u64(0)
        if t.loop_region.enabled {
            end_seconds := tempo_tick_to_seconds(&t.tempo, t.loop_region.end_tick)
            if t.pending_wrap {
                have_loop = true
            } else if transport_current_seconds(t) < end_seconds {
                have_loop = true
                loop_distance = frames_to(t, end_seconds)
            }
        }

        // Is the next event ahead of the loop end?
        if t.cursor < len(t.events) &&
           (!have_loop || rtc.event_precedes_wrap(t.events[t.cursor].tick, t.loop_region.end_tick)) {
            ev_seconds := tempo_tick_to_seconds(&t.tempo, t.events[t.cursor].tick)
            distance := frames_to(t, ev_seconds)
            if have_loop {
                // Quantization must never push an earlier event behind the wrap.
                distance = min(distance, loop_distance)
            }
            if rtc.boundary_fires_now(distance, remaining64) {
                if distance > 0 {
                    sink.render(sink.user, offset, int(distance))
                    offset += int(distance)
                    t.run_frames += distance
                    zero_wraps = 0
                    // The loop-end frame has been reached; remember it so the
                    // wrap is not lost when quantization rounds the end up.
                    if have_loop && distance == loop_distance {
                        t.pending_wrap = true
                    }
                }
                dispatch_event(t, sink, offset)
                continue
            }
        } else if have_loop {
            if rtc.boundary_fires_now(loop_distance, remaining64) {
                if loop_distance > 0 {
                    sink.render(sink.user, offset, int(loop_distance))
                    offset += int(loop_distance)
                    t.run_frames += loop_distance
                    zero_wraps = 0
                } else {
                    zero_wraps += 1
                    if zero_wraps > 1 {
                        // Degenerate sub-sample loop: render the remainder as
                        // tails, hold the musical position and finish.
                        sink.render(sink.user, offset, remaining)
                        offset = frames
                        break
                    }
                }
                transport_do_wrap(t, sink, offset)
                continue
            }
        }

        // No boundary strictly inside the remaining frames. A loop end that
        // coincides with the end of the block stays pending for the next one.
        if have_loop && rtc.boundary_pending(loop_distance, remaining64) {
            t.pending_wrap = true
        }
        sink.render(sink.user, offset, remaining)
        t.run_frames += remaining64
        offset = frames
    }

    t.elapsed_samples = rtc.sat_add(t.elapsed_samples, frames64)
    return .Ok
}
