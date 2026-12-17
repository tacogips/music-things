package main

// Typed ITF replay of odin/rt/spec/scheduler.qnt against the production
// rt.Sample_Scheduler.
//
// Correspondence (Quint -> Odin):
//   EVENTS (sample, order, id)  -> Timed_Event(int){sample, order, payload = id}
//   process(f)                  -> scheduler_process_block(f) with a recording sink
//   seek(s)                     -> scheduler_seek(s)
//   playhead, cursor            -> Sample_Scheduler.playhead / .cursor
//   dispatched, offsets         -> ids / offsets seen by Event_Sink.on_event
//   rendered                    -> sum of Event_Sink.render spans (must be contiguous from 0)
//   prev_playhead, steps, op    -> driver bookkeeping of what it applied
// Decoders are the generated adapters in scheduler_adapter/
// (raven.model.json there, checked by `raven quint check-codegen`); the
// wrapper below maps the generated Action onto the driver union.  Every
// other field is compared against the value the production code produced;
// nothing is copied from the expected state into the actual state.  `op`
// is action-only in the generated Expected and is rejected in decode when
// unknown.

import "core:mem"
import q "../../../quint-odin"
import sa "scheduler_adapter"
import rt "../"

SCHED_N :: 6
SCHED_MAX_OUT :: 8

Sched_Init :: struct {}
Sched_Process :: struct {
    frames: int,
}
Sched_Seek :: struct {
    to: u64,
}
Sched_Action :: union {
    Sched_Init,
    Sched_Process,
    Sched_Seek,
}

Sched_State :: struct {
    s:             rt.Sample_Scheduler(int),
    storage:       [SCHED_N]rt.Timed_Event(int),
    scratch:       [SCHED_N]rt.Timed_Event(int),
    disp:          [SCHED_MAX_OUT]i64,
    offs:          [SCHED_MAX_OUT]i64,
    nd:            int,
    rendered:      int,
    next_off:      int,
    bad_span:      bool, // a callback contract was violated (gap, overlap, overflow)
    prev_playhead: u64,
    steps:         int,
    op:            string,
}

sched_decode_action :: proc(row: q.Record, a: mem.Allocator) -> (Sched_Action, q.Decode_Error) {
    act, err := sa.decode_action(row, a)
    if err != nil { return nil, err }
    switch act.op {
    case "init":
        return Sched_Init{}, nil
    case "process":
        return Sched_Process{int(act.frames_in)}, nil
    case "seek":
        return Sched_Seek{u64(act.seek_in)}, nil
    }
    return nil, q.Decode_Fault{.Type_Mismatch, "unknown action op", 0}
}

sched_on_event :: proc(user: rawptr, offset: int, event: ^int) {
    st := (^Sched_State)(user)
    if st.nd >= SCHED_MAX_OUT {
        st.bad_span = true
        return
    }
    st.disp[st.nd] = i64(event^)
    st.offs[st.nd] = i64(offset)
    st.nd += 1
}

sched_render :: proc(user: rawptr, offset: int, frames: int) {
    st := (^Sched_State)(user)
    if offset != st.next_off || frames <= 0 {
        st.bad_span = true
    }
    st.next_off = offset + frames
    st.rendered += frames
}

sched_apply_init :: proc(st: ^Sched_State, a: Sched_Action) -> bool {
    if _, ok := a.(Sched_Init); !ok { return false }
    st^ = {}
    // Same list as EVENTS in the model: (sample, order, id).
    input := [SCHED_N]rt.Timed_Event(int){
        {0, 0, 1}, {3, 0, 2}, {3, 1, 3}, {3, 1, 4}, {7, 0, 5}, {12, 2, 6},
    }
    if rt.scheduler_init(&st.s, st.storage[:], st.scratch[:], input[:]) != .None { return false }
    st.op = "init"
    return true
}

sched_apply_step :: proc(st: ^Sched_State, a: Sched_Action) -> bool {
    st.nd = 0
    st.rendered = 0
    st.next_off = 0
    st.bad_span = false
    st.prev_playhead = rt.scheduler_playhead(&st.s)
    st.steps += 1
    switch act in a {
    case Sched_Init:
        return false
    case Sched_Process:
        sink := rt.Event_Sink(int){user = st, on_event = sched_on_event, render = sched_render}
        st.op = "process"
        return rt.scheduler_process_block(&st.s, act.frames, &sink) == .Ok
    case Sched_Seek:
        st.op = "seek"
        rt.scheduler_seek(&st.s, act.to)
        return true
    }
    return false
}

sched_compare :: proc(st: ^Sched_State, e: sa.Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
    ok := q.check_field(diffs, "playhead", e.playhead, i64(rt.scheduler_playhead(&st.s)))
    ok = q.check_field(diffs, "cursor", e.cursor, i64(rt.scheduler_cursor(&st.s))) && ok
    ok = q.check_list(diffs, "dispatched", e.dispatched, st.disp[:st.nd]) && ok
    ok = q.check_list(diffs, "offsets", e.offsets, st.offs[:st.nd]) && ok
    ok = q.check_field(diffs, "rendered", e.rendered, i64(st.rendered)) && ok
    ok = q.check_field(diffs, "prev_playhead", e.prev_playhead, i64(st.prev_playhead)) && ok
    ok = q.check_field(diffs, "steps", e.steps, i64(st.steps)) && ok
    ok = q.check_field(diffs, "remaining", e.remaining, i64(rt.scheduler_remaining_events(&st.s))) && ok
    ok = q.check_field(diffs, "finished", e.finished, rt.scheduler_is_finished(&st.s)) && ok
    // Extracted block_end/event_due/event_offset cannot fault on in-range
    // inputs (saturating add, guarded subtractions); production returns
    // plain values, so the mirrored fault flag is false.
    ok = q.check_field(diffs, "faulted", e.faulted, false) && ok
    ok = q.check_field(diffs, "callback_contract_violated", false, st.bad_span) && ok
    return ok
}

sched_action_name :: proc(a: Sched_Action) -> string {
    switch _ in a {
    case Sched_Init:    return "init"
    case Sched_Process: return "process"
    case Sched_Seek:    return "seek"
    }
    return "?"
}

sched_driver :: proc() -> q.Driver(Sched_State, sa.Expected, Sched_Action) {
    return {
        name            = "rt.scheduler",
        decode_action   = sched_decode_action,
        decode_expected = sa.decode_expected,
        apply_init      = sched_apply_init,
        apply_step      = sched_apply_step,
        compare         = sched_compare,
        action_name     = sched_action_name,
    }
}
