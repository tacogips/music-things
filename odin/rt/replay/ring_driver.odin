package main

// Typed ITF replay of odin/rt/spec/ring.qnt against the production rt.Ring(int).
//
// Correspondence (Quint -> Odin):
//   CAP = 4, MOD = 32          -> ring_init_at(capacity 4, start = seed, or
//                                 max(u64)-31+seed for seed >= 28 so production
//                                 u64 counters cross 2^64); model counters are
//                                 the production u64 counters reduced modulo 32 (32 is a multiple
//                                 of the capacity, so slot(p) = p mod 4 agrees with the mask)
//   w, r                       -> ring_inspect_counters() mod 32
//   slots                      -> the caller-owned backing array (initialised to -1)
//   model                      -> consumer_len() values read with ring_inspect_logical()
//   push_one / push_bulk(n)    -> producer_try_push / producer_push_slice (values next_id, ...)
//   pop_one / pop_bulk(n)      -> consumer_try_pop / consumer_pop_slice
//   peek / clear               -> consumer_peek / consumer_clear
//   drain(n) / discard         -> consumer_drain (budget n, recording
//                                 callback) / consumer_discard (visiting)
//   producer_close/consumer_close -> producer_close / consumer_close
//   abandoned_p / abandoned_c  -> producer_is_abandoned / consumer_is_abandoned
//   faulted                    -> ring_first_chunk fault of the transfer
//                                 (false on these in-range transfers)
//   next_id, steps, wrapped,
//   rejected_push, prev_model  -> driver bookkeeping computed from production results
// Decoders are the generated adapters in ring_adapter/ (raven.model.json
// there, checked by `raven quint check-codegen`); the wrapper below maps
// the generated Action onto the driver union.  Everything else is compared
// against production results.  `w` and `op` are action-only variables in
// the generated Expected, so w is constrained indirectly via slots/model/r.

import "core:mem"
import q "../../../quint-odin"
import ra "ring_adapter"
import rt "../"

RING_CAP :: 4
RING_MOD :: 32
RING_MAX_N :: 6

Ring_Init :: struct {
    seed: u64,
}
Ring_Push :: struct {}
Ring_Push_Bulk :: struct {
    n: int,
}
Ring_Pop :: struct {}
Ring_Pop_Bulk :: struct {
    n: int,
}
Ring_Peek :: struct {}
Ring_Clear :: struct {}
Ring_Drain :: struct {
    n: int,
}
Ring_Discard :: struct {}
Ring_Producer_Close :: struct {}
Ring_Consumer_Close :: struct {}
Ring_Action :: union {
    Ring_Init,
    Ring_Push,
    Ring_Push_Bulk,
    Ring_Pop,
    Ring_Pop_Bulk,
    Ring_Peek,
    Ring_Clear,
    Ring_Drain,
    Ring_Discard,
    Ring_Producer_Close,
    Ring_Consumer_Close,
}

Ring_State :: struct {
    ring:       rt.Ring(int),
    backing:    [RING_CAP]int,
    prev_model: [RING_CAP]i64,
    n_prev:     int,
    out:        [RING_MAX_N]i64,
    n_out:      int,
    next_id:    int,
    accepted:   int,
    rejected:   bool,
    wrapped:    bool,
    steps:      int,
    op:         string,
    prod_closed: bool,
    cons_closed: bool,
    faulted:    bool,
}

ring_decode_action :: proc(row: q.Record, a: mem.Allocator) -> (Ring_Action, q.Decode_Error) {
    act, err := ra.decode_action(row, a)
    if err != nil { return nil, err }
    switch act.op {
    case "init":
        return Ring_Init{u64(act.w)}, nil
    case "push":
        return Ring_Push{}, nil
    case "pop":
        return Ring_Pop{}, nil
    case "peek":
        return Ring_Peek{}, nil
    case "clear":
        return Ring_Clear{}, nil
    case "push_bulk":
        return Ring_Push_Bulk{int(act.n_in)}, nil
    case "pop_bulk":
        return Ring_Pop_Bulk{int(act.n_in)}, nil
    case "drain":
        return Ring_Drain{int(act.n_in)}, nil
    case "discard":
        return Ring_Discard{}, nil
    case "producer_close":
        return Ring_Producer_Close{}, nil
    case "consumer_close":
        return Ring_Consumer_Close{}, nil
    }
    return nil, q.Decode_Fault{.Type_Mismatch, "unknown action op", 0}
}

ring_counters_mod :: proc(st: ^Ring_State) -> (w, r: int) {
    wc, rc := rt.ring_inspect_counters(&st.ring)
    return int(wc % RING_MOD), int(rc % RING_MOD)
}

// Copies the logical queue (oldest first) out of the production ring.
ring_snapshot :: proc(st: ^Ring_State, dst: []i64) -> int {
    _, rc := rt.ring_inspect_counters(&st.ring)
    n := rt.consumer_len(rt.ring_consumer(&st.ring))
    if n > len(dst) { n = len(dst) }
    for i in 0 ..< n {
        dst[i] = i64(rt.ring_inspect_logical(&st.ring, rc + u64(i)))
    }
    return n
}

ring_apply_init :: proc(st: ^Ring_State, a: Ring_Action) -> bool {
    init, ok := a.(Ring_Init)
    if !ok { return false }
    st^ = {}
    for i in 0 ..< RING_CAP { st.backing[i] = -1 }
    start := init.seed
    if start >= 28 {
        // Seed production u64 counters near 2^64 so transfers cross the real
        // rollover; start % 32 == seed, so mod-32 comparison still agrees.
        start = max(u64) - 31 + start
    }
    if rt.ring_init_at(&st.ring, st.backing[:], RING_CAP, start) != .None { return false }
    st.op = "init"
    return true
}

ring_drain_visit :: proc(user: rawptr, item: ^int) {
    st := (^Ring_State)(user)
    if st.n_out < RING_MAX_N {
        st.out[st.n_out] = i64(item^)
        st.n_out += 1
    }
}

ring_apply_step :: proc(st: ^Ring_State, a: Ring_Action) -> bool {
    w_before, r_before := ring_counters_mod(st)
    _ = r_before
    st.faulted = false
    st.n_prev = ring_snapshot(st, st.prev_model[:])
    st.n_out = 0
    st.accepted = 0
    st.steps += 1
    p := rt.ring_producer(&st.ring)
    c := rt.ring_consumer(&st.ring)
    switch act in a {
    case Ring_Init:
        return false
    case Ring_Push:
        st.op = "push"
        if rt.producer_try_push(p, st.next_id) {
            st.next_id += 1
            st.accepted = 1
        } else {
            st.rejected = true
        }
    case Ring_Push_Bulk:
        if act.n < 0 || act.n > RING_MAX_N { return false }
        st.op = "push_bulk"
        src: [RING_MAX_N]int
        for i in 0 ..< act.n { src[i] = st.next_id + i }
        count := rt.producer_push_slice(p, src[:act.n])
        st.next_id += count
        st.accepted = count
        if count < act.n { st.rejected = true }
    case Ring_Pop:
        st.op = "pop"
        if v, ok := rt.consumer_try_pop(c); ok {
            st.out[0] = i64(v)
            st.n_out = 1
            st.accepted = 1
        }
    case Ring_Pop_Bulk:
        if act.n < 0 || act.n > RING_MAX_N { return false }
        st.op = "pop_bulk"
        tmp: [RING_MAX_N]int
        count := rt.consumer_pop_slice(c, tmp[:act.n])
        for i in 0 ..< count { st.out[i] = i64(tmp[i]) }
        st.n_out = count
        st.accepted = count
    case Ring_Peek:
        st.op = "peek"
        if v, ok := rt.consumer_peek(c); ok {
            st.out[0] = i64(v)
            st.n_out = 1
            st.accepted = 1
        }
    case Ring_Clear:
        st.op = "clear"
        st.accepted = rt.consumer_clear(c)
    case Ring_Drain:
        if act.n < 0 || act.n > RING_MAX_N { return false }
        st.op = "drain"
        st.accepted = rt.consumer_drain(c, act.n, st, ring_drain_visit)
    case Ring_Discard:
        st.op = "discard"
        st.accepted = rt.consumer_discard(c, st, ring_drain_visit)
    case Ring_Producer_Close:
        st.op = "producer_close"
        rt.producer_close(p)
        st.prod_closed = true
    case Ring_Consumer_Close:
        st.op = "consumer_close"
        rt.consumer_close(c)
        st.cons_closed = true
    }
    w_after, _ := ring_counters_mod(st)
    if w_after != w_before && w_after < w_before { st.wrapped = true }
    return true
}

ring_compare :: proc(st: ^Ring_State, e: ra.Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
    _, r := ring_counters_mod(st)
    slots: [RING_CAP]q.Entry(i64, i64)
    for i in 0 ..< RING_CAP { slots[i] = {i64(i), i64(st.backing[i])} }
    model: [RING_CAP]i64
    n := ring_snapshot(st, model[:])
    // `op`/`w` are action-only in the generated Expected; an unknown op is
    // rejected in decode, and w is constrained via slots/model/r below.
    ok := q.check_field(diffs, "r", e.r, i64(r))
    ok = q.check_set(diffs, "slots", e.slots, slots[:]) && ok
    ok = q.check_list(diffs, "model", e.model, model[:n]) && ok
    ok = q.check_list(diffs, "prev_model", e.prev_model, st.prev_model[:st.n_prev]) && ok
    ok = q.check_field(diffs, "next_id", e.next_id, i64(st.next_id)) && ok
    ok = q.check_field(diffs, "accepted", e.accepted, i64(st.accepted)) && ok
    ok = q.check_list(diffs, "out", e.out, st.out[:st.n_out]) && ok
    ok = q.check_field(diffs, "rejected_push", e.rejected_push, st.rejected) && ok
    ok = q.check_field(diffs, "wrapped", e.wrapped, st.wrapped) && ok
    ok = q.check_field(diffs, "steps", e.steps, i64(st.steps)) && ok
    ok = q.check_field(diffs, "prod_closed", e.prod_closed, st.prod_closed) && ok
    ok = q.check_field(diffs, "cons_closed", e.cons_closed, st.cons_closed) && ok
    ok = q.check_field(diffs, "abandoned_p", e.abandoned_p, rt.producer_is_abandoned(rt.ring_producer(&st.ring))) && ok
    ok = q.check_field(diffs, "abandoned_c", e.abandoned_c, rt.consumer_is_abandoned(rt.ring_consumer(&st.ring))) && ok
    // ring_first_chunk faults exactly when start > capacity (start is a slot
    // or a count-bounded offset here, both <= CAP), so it never faults.
    ok = q.check_field(diffs, "faulted", e.faulted, st.faulted) && ok
    return ok
}

ring_action_name :: proc(a: Ring_Action) -> string {
    switch _ in a {
    case Ring_Init:      return "init"
    case Ring_Push:      return "push"
    case Ring_Push_Bulk: return "push_bulk"
    case Ring_Pop:       return "pop"
    case Ring_Pop_Bulk:  return "pop_bulk"
    case Ring_Peek:      return "peek"
    case Ring_Clear:     return "clear"
    case Ring_Drain:           return "drain"
    case Ring_Discard:         return "discard"
    case Ring_Producer_Close:  return "producer_close"
    case Ring_Consumer_Close:  return "consumer_close"
    }
    return "?"
}

ring_driver :: proc() -> q.Driver(Ring_State, ra.Expected, Ring_Action) {
    return {
        name            = "rt.ring",
        decode_action   = ring_decode_action,
        decode_expected = ra.decode_expected,
        apply_init      = ring_apply_init,
        apply_step      = ring_apply_step,
        compare         = ring_compare,
        action_name     = ring_action_name,
    }
}
