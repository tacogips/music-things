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
// Only inputs (op, frames_in, seek_in) are decoded into actions. Every other
// field is compared against the value the production code produced; nothing is
// copied from the expected state into the actual state.

import "core:mem"
import q "../../../vendor/raven/quint-odin"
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

Sched_Expected :: struct {
    op:            string,
    playhead:      u64,
    cursor:        int,
    dispatched:    []int,
    offsets:       []int,
    rendered:      int,
    prev_playhead: u64,
    steps:         int,
    remaining:     int,
    finished:      bool,
}

Sched_State :: struct {
    s:             rt.Sample_Scheduler(int),
    storage:       [SCHED_N]rt.Timed_Event(int),
    scratch:       [SCHED_N]rt.Timed_Event(int),
    disp:          [SCHED_MAX_OUT]int,
    offs:          [SCHED_MAX_OUT]int,
    nd:            int,
    rendered:      int,
    next_off:      int,
    bad_span:      bool, // a callback contract was violated (gap, overlap, overflow)
    prev_playhead: u64,
    steps:         int,
    op:            string,
}

SCHED_FIELDS :: []string{
    "playhead", "cursor", "dispatched", "offsets", "op", "frames_in", "seek_in",
    "rendered", "prev_playhead", "steps", "remaining", "finished",
}

sched_decode_int_list :: proc(v: q.Value, a: mem.Allocator) -> (r: []int, err: q.Decode_Error) {
    l := q.expect_list(v) or_return
    out := q.alloc_slice(int, len(l), a) or_return
    for item, i in l {
        x, e := q.expect_int(item, int)
        if e != nil { return nil, q.in_index(e, i) }
        out[i] = x
    }
    return out, nil
}

sched_decode_action :: proc(row: q.Record, a: mem.Allocator) -> (Sched_Action, q.Decode_Error) {
    if e := q.require_exact_fields(row, SCHED_FIELDS); e != nil { return nil, e }
    op, e := q.expect_string(q.field_value(row, "op"))
    if e != nil { return nil, q.in_field(e, "op") }
    switch op {
    case "init":
        return Sched_Init{}, nil
    case "process":
        f, fe := q.expect_int(q.field_value(row, "frames_in"), int)
        if fe != nil { return nil, q.in_field(fe, "frames_in") }
        return Sched_Process{f}, nil
    case "seek":
        s, se := q.expect_int(q.field_value(row, "seek_in"), u64)
        if se != nil { return nil, q.in_field(se, "seek_in") }
        return Sched_Seek{s}, nil
    }
    return nil, q.Decode_Fault{.Type_Mismatch, "unknown action op", 0}
}

sched_decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Sched_Expected, err: q.Decode_Error) {
    q.require_exact_fields(row, SCHED_FIELDS) or_return
    {
        x, e := q.expect_string(q.field_value(row, "op"))
        if e != nil { return r, q.in_field(e, "op") }
        r.op = x
    }
    {
        x, e := q.expect_int(q.field_value(row, "playhead"), u64)
        if e != nil { return r, q.in_field(e, "playhead") }
        r.playhead = x
    }
    {
        x, e := q.expect_int(q.field_value(row, "cursor"), int)
        if e != nil { return r, q.in_field(e, "cursor") }
        r.cursor = x
    }
    {
        x, e := sched_decode_int_list(q.field_value(row, "dispatched"), a)
        if e != nil { return r, q.in_field(e, "dispatched") }
        r.dispatched = x
    }
    {
        x, e := sched_decode_int_list(q.field_value(row, "offsets"), a)
        if e != nil { return r, q.in_field(e, "offsets") }
        r.offsets = x
    }
    {
        x, e := q.expect_int(q.field_value(row, "rendered"), int)
        if e != nil { return r, q.in_field(e, "rendered") }
        r.rendered = x
    }
    {
        x, e := q.expect_int(q.field_value(row, "prev_playhead"), u64)
        if e != nil { return r, q.in_field(e, "prev_playhead") }
        r.prev_playhead = x
    }
    {
        x, e := q.expect_int(q.field_value(row, "steps"), int)
        if e != nil { return r, q.in_field(e, "steps") }
        r.steps = x
    }
    {
        x, e := q.expect_int(q.field_value(row, "remaining"), int)
        if e != nil { return r, q.in_field(e, "remaining") }
        r.remaining = x
    }
    {
        x, e := q.expect_bool(q.field_value(row, "finished"))
        if e != nil { return r, q.in_field(e, "finished") }
        r.finished = x
    }
    return
}

sched_on_event :: proc(user: rawptr, offset: int, event: ^int) {
    st := (^Sched_State)(user)
    if st.nd >= SCHED_MAX_OUT {
        st.bad_span = true
        return
    }
    st.disp[st.nd] = event^
    st.offs[st.nd] = offset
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

sched_compare :: proc(st: ^Sched_State, e: Sched_Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
    ok := q.check_field(diffs, "op", e.op, st.op)
    ok = q.check_field(diffs, "playhead", e.playhead, rt.scheduler_playhead(&st.s)) && ok
    ok = q.check_field(diffs, "cursor", e.cursor, rt.scheduler_cursor(&st.s)) && ok
    ok = q.check_list(diffs, "dispatched", e.dispatched, st.disp[:st.nd]) && ok
    ok = q.check_list(diffs, "offsets", e.offsets, st.offs[:st.nd]) && ok
    ok = q.check_field(diffs, "rendered", e.rendered, st.rendered) && ok
    ok = q.check_field(diffs, "prev_playhead", e.prev_playhead, st.prev_playhead) && ok
    ok = q.check_field(diffs, "steps", e.steps, st.steps) && ok
    ok = q.check_field(diffs, "remaining", e.remaining, rt.scheduler_remaining_events(&st.s)) && ok
    ok = q.check_field(diffs, "finished", e.finished, rt.scheduler_is_finished(&st.s)) && ok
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

sched_driver :: proc() -> q.Driver(Sched_State, Sched_Expected, Sched_Action) {
    return {
        name            = "rt.scheduler",
        decode_action   = sched_decode_action,
        decode_expected = sched_decode_expected,
        apply_init      = sched_apply_init,
        apply_step      = sched_apply_step,
        compare         = sched_compare,
        action_name     = sched_action_name,
    }
}
