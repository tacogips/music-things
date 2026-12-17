package main

// Typed ITF replay of odin/rt/spec/transport.qnt against the production
// rt.Transport(T_Midi) with a real Transport_Command ring.  Decoders are
// the generated adapters in transport_adapter/ (raven.model.json there);
// this driver only applies decoded inputs through
// transport_apply_command / transport_drain_commands /
// transport_process_block and compares every observable (snapshot cursor,
// notes enumeration, dispatched ids/offsets, note-off keys/offsets,
// queue contents) against production results.
//
// Correspondence (Quint -> Odin):
//   EVENTS fixture        -> Tick_Event(T_Midi) fixture, midi classify below
//   m100                  -> round(transport_current_tick * 5000)
//   cmd_play/pause/stop   -> transport_apply_command(cmd_*)
//   seek(tick)            -> transport_apply_command(cmd_seek_tick)
//   set_loop/set_speed/.. -> transport_apply_command(cmd_set_*)
//   queue_cmd / drain     -> producer_try_push / transport_drain_commands(1)
//   process(frames)       -> transport_process_block with recording sink
//   faulted               -> false (extracted checked calls cannot fault on
//                            these in-range fixture inputs)

import q "../../../quint-odin"
import rt "../"
import ta "transport_adapter"

T_Midi :: struct {
    kind: u8, // 0 on, 1 off, 2 other
    ch:   u8,
    note: u8,
    id:   i64,
}

t_midi_classify :: proc(p: ^T_Midi) -> rt.Note_Action {
    switch p.kind {
    case 0:
        return rt.Note_Action{kind = .On, channel = p.ch, note = p.note}
    case 1:
        return rt.Note_Action{kind = .Off, channel = p.ch, note = p.note}
    }
    return rt.Note_Action{}
}

TRANSPORT_REC :: 64

Transport_State :: struct {
    t:            rt.Transport(T_Midi),
    tempo:        rt.Tempo_Map,
    segs:         [4]rt.Tempo_Segment,
    tscratch:     [8]rt.Tempo_Change,
    events:       [7]rt.Tick_Event(T_Midi),
    sort:         [7]rt.Tick_Event(T_Midi),
    checkpoints:  [8]rt.Active_Notes,
    ring:         rt.Ring(rt.Transport_Command),
    ring_backing: [4]rt.Transport_Command,
    disp:         [TRANSPORT_REC]i64,
    offs:         [TRANSPORT_REC]i64,
    nd:           int,
    rels:         [TRANSPORT_REC]i64,
    rel_offs:     [TRANSPORT_REC]i64,
    nrel:         int,
    rendered:     i64,
    next_off:     int,
    bad:          bool,
    overflow:     bool,
    tie_seen:     bool,
    trainer_on:   bool,
    prev_m100:    i64,
    prev_cursor:  i64,
    prev_elapsed: i64,
    steps:        i64,
    op:           string,
}

t_on_event :: proc(user: rawptr, offset: int, event: ^T_Midi) {
    st := (^Transport_State)(user)
    if st.nd >= TRANSPORT_REC {
        st.overflow = true
        return
    }
    if st.nd > 0 && st.offs[st.nd - 1] == i64(offset) {
        st.tie_seen = true
    }
    st.disp[st.nd] = event.id
    st.offs[st.nd] = i64(offset)
    st.nd += 1
}

t_on_note_off :: proc(user: rawptr, offset: int, channel: u8, note: u8) {
    st := (^Transport_State)(user)
    if st.nrel >= TRANSPORT_REC {
        st.overflow = true
        return
    }
    st.rels[st.nrel] = i64(channel) * 128 + i64(note)
    st.rel_offs[st.nrel] = i64(offset)
    st.nrel += 1
}

t_render :: proc(user: rawptr, offset: int, frames: int) {
    st := (^Transport_State)(user)
    if offset != st.next_off || frames <= 0 {
        st.bad = true
    }
    st.next_off = offset + frames
    st.rendered += i64(frames)
}

t_sink :: proc(st: ^Transport_State) -> rt.Transport_Sink(T_Midi) {
    return rt.Transport_Sink(T_Midi) {
        user = st,
        on_event = t_on_event,
        on_note_off = t_on_note_off,
        render = t_render,
    }
}

t_reset_rec :: proc(st: ^Transport_State) {
    st.nd = 0
    st.nrel = 0
    st.rendered = 0
    st.next_off = 0
    st.bad = false
    st.overflow = false
}

t_m100 :: proc(st: ^Transport_State) -> i64 {
    tick := rt.transport_current_tick(&st.t)
    return i64(tick * 5000.0 + 0.5)
}

t_snapshot_before :: proc(st: ^Transport_State) {
    st.prev_m100 = t_m100(st)
    st.prev_cursor = i64(rt.transport_cursor(&st.t))
    st.prev_elapsed = i64(rt.transport_snapshot(&st.t).elapsed_samples)
}

t_kind_to_cmd :: proc(kind: i64) -> rt.Transport_Command {
    switch kind {
    case 0:
        return rt.cmd_play()
    case 1:
        return rt.cmd_pause()
    case 2:
        return rt.cmd_seek_tick(0)
    case 3:
        return rt.cmd_seek_tick(10)
    }
    return rt.cmd_play()
}

t_cmd_to_kind :: proc(cmd: rt.Transport_Command) -> i64 {
    #partial switch cmd.kind {
    case .Play:
        return 0
    case .Pause:
        return 1
    case .Seek_Tick:
        if cmd.tick == 0 { return 2 }
        if cmd.tick == 10 { return 3 }
    }
    return 99
}

transport_apply_init :: proc(st: ^Transport_State, a: ta.Action) -> bool {
    if a.op != "init" { return false }
    st^ = {}
    if rt.tempo_map_init_constant(&st.tempo, st.segs[:], st.tscratch[:], 48000, 480, 120) != .None {
        return false
    }
    fixtures := [7]rt.Tick_Event(T_Midi){
        {0, 0, {0, 0, 60, 1}},
        {3, 0, {0, 0, 64, 2}},
        {3, 1, {1, 0, 64, 3}},
        {7, 0, {1, 0, 60, 4}},
        {10, 0, {0, 1, 60, 5}},
        {15, 0, {2, 0, 0, 6}},
        {18, 0, {0, 0, 60, 7}},
    }
    copy(st.events[:], fixtures[:])
    if rt.transport_init(&st.t, st.tempo, st.events[:], st.sort[:], st.events[:], st.checkpoints[:], 2, t_midi_classify) != .None {
        return false
    }
    if rt.ring_init(&st.ring, st.ring_backing[:], 4) != .None { return false }
    st.op = "init"
    return true
}

transport_apply_step :: proc(st: ^Transport_State, a: ta.Action) -> bool {
    t_snapshot_before(st)
    t_reset_rec(st)
    st.steps += 1
    st.op = a.op
    sink := t_sink(st)
    switch a.op {
    case "cmd_play", "cmd_pause":
        cmd := rt.cmd_play() if a.op == "cmd_play" else rt.cmd_pause()
        return rt.transport_apply_command(&st.t, cmd, &sink)
    case "cmd_stop":
        return rt.transport_apply_command(&st.t, rt.cmd_stop(), &sink)
    case "seek":
        return rt.transport_apply_command(&st.t, rt.cmd_seek_tick(u64(a.seek_in)), &sink)
    case "set_loop":
        region := rt.Loop_Region{u64(a.seek_in), u64(a.cmd_in), a.aux_in == 1}
        return rt.transport_apply_command(&st.t, rt.cmd_set_loop(region), &sink)
    case "set_speed":
        return rt.transport_apply_command(&st.t, rt.cmd_set_speed(f64(a.speed_in) / 100.0), &sink)
    case "set_trainer":
        trainer, err := rt.speed_trainer_init(0.5, 1.0, 0.5, 1)
        if err != .None { return false }
        ok := rt.transport_apply_command(&st.t, rt.cmd_set_speed_trainer(trainer, a.cmd_in == 1), &sink)
        st.trainer_on = a.cmd_in == 1
        return ok
    case "set_policy":
        return rt.transport_apply_command(&st.t, rt.cmd_set_seek_policy(rt.Seek_Policy(u8(a.cmd_in))), &sink)
    case "queue_cmd":
        _ = rt.producer_try_push(rt.ring_producer(&st.ring), t_kind_to_cmd(a.cmd_in))
        return true
    case "drain":
        _ = rt.transport_drain_commands(&st.t, rt.ring_consumer(&st.ring), &sink, 1)
        return true
    case "process":
        return rt.transport_process_block(&st.t, int(a.frames_in), &sink) == .Ok
    }
    return false
}

t_notes_list :: proc(st: ^Transport_State, dst: []i64) -> int {
    notes := rt.transport_active_notes(&st.t)
    n := 0
    from := 0
    for n < len(dst) {
        ch, note, next, ok := rt.notes_next(notes, from)
        if !ok { break }
        dst[n] = i64(ch) * 128 + i64(note)
        n += 1
        from = next
    }
    return n
}

t_queue_list :: proc(st: ^Transport_State, dst: []i64) -> int {
    _, rc := rt.ring_inspect_counters(&st.ring)
    n := rt.consumer_len(rt.ring_consumer(&st.ring))
    if n > len(dst) { n = len(dst) }
    for i in 0 ..< n {
        dst[i] = t_cmd_to_kind(rt.ring_inspect_logical(&st.ring, rc + u64(i)))
    }
    return n
}

transport_compare :: proc(st: ^Transport_State, e: ta.Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
    snap := rt.transport_snapshot(&st.t)
    region := rt.transport_loop(&st.t)
    notes_buf: [16]i64
    nn := t_notes_list(st, notes_buf[:])
    queue_buf: [4]i64
    nq := t_queue_list(st, queue_buf[:])
    speed_bps := i64(snap.speed_ratio * 100.0 + 0.5)
    ok := q.check_field(diffs, "m100", e.m100, t_m100(st))
    ok = q.check_field(diffs, "prev_m100", e.prev_m100, st.prev_m100) && ok
    ok = q.check_field(diffs, "cursor", e.cursor, i64(rt.transport_cursor(&st.t))) && ok
    ok = q.check_field(diffs, "prev_cursor", e.prev_cursor, st.prev_cursor) && ok
    ok = q.check_field(diffs, "playing", e.playing, snap.is_playing) && ok
    ok = q.check_field(diffs, "pending", e.pending, rt.transport_has_pending_wrap(&st.t)) && ok
    ok = q.check_field(diffs, "loop_on", e.loop_on, region.enabled) && ok
    ok = q.check_field(diffs, "loop_start", e.loop_start, i64(region.start_tick)) && ok
    ok = q.check_field(diffs, "loop_end", e.loop_end, i64(region.end_tick)) && ok
    ok = q.check_field(diffs, "pass", e.pass, i64(snap.loop_pass)) && ok
    ok = q.check_field(diffs, "speed_bps", e.speed_bps, speed_bps) && ok
    ok = q.check_field(diffs, "trainer_on", e.trainer_on, st.trainer_on) && ok
    ok = q.check_field(diffs, "policy", e.policy, i64(u8(rt.transport_seek_policy(&st.t)))) && ok
    ok = q.check_list(diffs, "notes", e.notes, notes_buf[:nn]) && ok
    ok = q.check_list(diffs, "dispatched", e.dispatched, st.disp[:st.nd]) && ok
    ok = q.check_list(diffs, "offsets", e.offsets, st.offs[:st.nd]) && ok
    ok = q.check_list(diffs, "releases", e.releases, st.rels[:st.nrel]) && ok
    ok = q.check_list(diffs, "release_offs", e.release_offs, st.rel_offs[:st.nrel]) && ok
    ok = q.check_field(diffs, "rendered", e.rendered, st.rendered) && ok
    ok = q.check_field(diffs, "elapsed", e.elapsed, i64(snap.elapsed_samples)) && ok
    ok = q.check_field(diffs, "prev_elapsed", e.prev_elapsed, st.prev_elapsed) && ok
    ok = q.check_list(diffs, "queue", e.queue, queue_buf[:nq]) && ok
    ok = q.check_field(diffs, "steps", e.steps, st.steps) && ok
    ok = q.check_field(diffs, "faulted", e.faulted, false) && ok
    ok = q.check_field(diffs, "tie_seen", e.tie_seen, st.tie_seen) && ok
    ok = q.check_field(diffs, "callback_contract_violated", false, st.bad || st.overflow) && ok
    return ok
}

transport_action_name :: proc(a: ta.Action) -> string {
    return a.op
}

transport_driver :: proc() -> q.Driver(Transport_State, ta.Expected, ta.Action) {
    return {
        name            = "rt.transport",
        decode_action   = ta.decode_action,
        decode_expected = ta.decode_expected,
        apply_init      = transport_apply_init,
        apply_step      = transport_apply_step,
        compare         = transport_compare,
        action_name     = transport_action_name,
    }
}
