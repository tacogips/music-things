package main

// Typed ITF replay of odin/rt/spec/ring.qnt against the production rt.Ring(int).
//
// Correspondence (Quint -> Odin):
//   CAP = 4, MOD = 32          -> ring_init_at(capacity 4, start = seed); the model counters are
//                                 the production u64 counters reduced modulo 32 (32 is a multiple
//                                 of the capacity, so slot(p) = p mod 4 agrees with the mask)
//   w, r                       -> ring_inspect_counters() mod 32
//   slots                      -> the caller-owned backing array (initialised to -1)
//   model                      -> consumer_len() values read with ring_inspect_logical()
//   push_one / push_bulk(n)    -> producer_try_push / producer_push_slice (values next_id, ...)
//   pop_one / pop_bulk(n)      -> consumer_try_pop / consumer_pop_slice
//   peek / clear               -> consumer_peek / consumer_clear
//   next_id, steps, wrapped,
//   rejected_push, prev_model  -> driver bookkeeping computed from production results
// Decoded inputs: op, n_in and, for init, the seeded counter value. Everything else is compared.

import "core:mem"
import q "../../../vendor/raven/quint-odin"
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
Ring_Action :: union {
    Ring_Init,
    Ring_Push,
    Ring_Push_Bulk,
    Ring_Pop,
    Ring_Pop_Bulk,
    Ring_Peek,
    Ring_Clear,
}

Ring_Expected :: struct {
    op:            string,
    w:             int,
    r:             int,
    slots:         []q.Entry(int, int),
    model:         []int,
    prev_model:    []int,
    next_id:       int,
    accepted:      int,
    out:           []int,
    rejected_push: bool,
    wrapped:       bool,
    steps:         int,
}

Ring_State :: struct {
    ring:       rt.Ring(int),
    backing:    [RING_CAP]int,
    prev_model: [RING_CAP]int,
    n_prev:     int,
    out:        [RING_MAX_N]int,
    n_out:      int,
    next_id:    int,
    accepted:   int,
    rejected:   bool,
    wrapped:    bool,
    steps:      int,
    op:         string,
}

RING_FIELDS :: []string{
    "w", "r", "slots", "model", "prev_model", "next_id", "op", "accepted", "n_in",
    "out", "rejected_push", "wrapped", "steps",
}

ring_decode_int_list :: proc(v: q.Value, a: mem.Allocator) -> (r: []int, err: q.Decode_Error) {
    l := q.expect_list(v) or_return
    out := q.alloc_slice(int, len(l), a) or_return
    for item, i in l {
        x, e := q.expect_int(item, int)
        if e != nil { return nil, q.in_index(e, i) }
        out[i] = x
    }
    return out, nil
}

ring_decode_slots :: proc(v: q.Value, a: mem.Allocator) -> (r: []q.Entry(int, int), err: q.Decode_Error) {
    m := q.expect_map(v) or_return
    out := q.alloc_slice(q.Entry(int, int), len(m), a) or_return
    for entry, i in m {
        k, ke := q.expect_int(entry.key, int)
        if ke != nil { return nil, q.in_field(q.in_index(ke, i), "key") }
        x, ve := q.expect_int(entry.value, int)
        if ve != nil { return nil, q.in_index(ve, i) }
        out[i] = q.Entry(int, int){k, x}
    }
    return out, nil
}

ring_decode_action :: proc(row: q.Record, a: mem.Allocator) -> (Ring_Action, q.Decode_Error) {
    if e := q.require_exact_fields(row, RING_FIELDS); e != nil { return nil, e }
    op, e := q.expect_string(q.field_value(row, "op"))
    if e != nil { return nil, q.in_field(e, "op") }
    switch op {
    case "init":
        seed, se := q.expect_int(q.field_value(row, "w"), u64)
        if se != nil { return nil, q.in_field(se, "w") }
        return Ring_Init{seed}, nil
    case "push":
        return Ring_Push{}, nil
    case "pop":
        return Ring_Pop{}, nil
    case "peek":
        return Ring_Peek{}, nil
    case "clear":
        return Ring_Clear{}, nil
    case "push_bulk", "pop_bulk":
        n, ne := q.expect_int(q.field_value(row, "n_in"), int)
        if ne != nil { return nil, q.in_field(ne, "n_in") }
        if op == "push_bulk" { return Ring_Push_Bulk{n}, nil }
        return Ring_Pop_Bulk{n}, nil
    }
    return nil, q.Decode_Fault{.Type_Mismatch, "unknown action op", 0}
}

ring_decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Ring_Expected, err: q.Decode_Error) {
    q.require_exact_fields(row, RING_FIELDS) or_return
    {
        x, e := q.expect_string(q.field_value(row, "op"))
        if e != nil { return r, q.in_field(e, "op") }
        r.op = x
    }
    {
        x, e := q.expect_int(q.field_value(row, "w"), int)
        if e != nil { return r, q.in_field(e, "w") }
        r.w = x
    }
    {
        x, e := q.expect_int(q.field_value(row, "r"), int)
        if e != nil { return r, q.in_field(e, "r") }
        r.r = x
    }
    {
        x, e := ring_decode_slots(q.field_value(row, "slots"), a)
        if e != nil { return r, q.in_field(e, "slots") }
        r.slots = x
    }
    {
        x, e := ring_decode_int_list(q.field_value(row, "model"), a)
        if e != nil { return r, q.in_field(e, "model") }
        r.model = x
    }
    {
        x, e := ring_decode_int_list(q.field_value(row, "prev_model"), a)
        if e != nil { return r, q.in_field(e, "prev_model") }
        r.prev_model = x
    }
    {
        x, e := q.expect_int(q.field_value(row, "next_id"), int)
        if e != nil { return r, q.in_field(e, "next_id") }
        r.next_id = x
    }
    {
        x, e := q.expect_int(q.field_value(row, "accepted"), int)
        if e != nil { return r, q.in_field(e, "accepted") }
        r.accepted = x
    }
    {
        x, e := ring_decode_int_list(q.field_value(row, "out"), a)
        if e != nil { return r, q.in_field(e, "out") }
        r.out = x
    }
    {
        x, e := q.expect_bool(q.field_value(row, "rejected_push"))
        if e != nil { return r, q.in_field(e, "rejected_push") }
        r.rejected_push = x
    }
    {
        x, e := q.expect_bool(q.field_value(row, "wrapped"))
        if e != nil { return r, q.in_field(e, "wrapped") }
        r.wrapped = x
    }
    {
        x, e := q.expect_int(q.field_value(row, "steps"), int)
        if e != nil { return r, q.in_field(e, "steps") }
        r.steps = x
    }
    return
}

ring_counters_mod :: proc(st: ^Ring_State) -> (w, r: int) {
    wc, rc := rt.ring_inspect_counters(&st.ring)
    return int(wc % RING_MOD), int(rc % RING_MOD)
}

// Copies the logical queue (oldest first) out of the production ring.
ring_snapshot :: proc(st: ^Ring_State, dst: []int) -> int {
    _, rc := rt.ring_inspect_counters(&st.ring)
    n := rt.consumer_len(rt.ring_consumer(&st.ring))
    if n > len(dst) { n = len(dst) }
    for i in 0 ..< n {
        dst[i] = rt.ring_inspect_logical(&st.ring, rc + u64(i))
    }
    return n
}

ring_apply_init :: proc(st: ^Ring_State, a: Ring_Action) -> bool {
    init, ok := a.(Ring_Init)
    if !ok { return false }
    st^ = {}
    for i in 0 ..< RING_CAP { st.backing[i] = -1 }
    if rt.ring_init_at(&st.ring, st.backing[:], RING_CAP, init.seed) != .None { return false }
    st.op = "init"
    return true
}

ring_apply_step :: proc(st: ^Ring_State, a: Ring_Action) -> bool {
    w_before, _ := ring_counters_mod(st)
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
            st.out[0] = v
            st.n_out = 1
            st.accepted = 1
        }
    case Ring_Pop_Bulk:
        if act.n < 0 || act.n > RING_MAX_N { return false }
        st.op = "pop_bulk"
        count := rt.consumer_pop_slice(c, st.out[:act.n])
        st.n_out = count
        st.accepted = count
    case Ring_Peek:
        st.op = "peek"
        if v, ok := rt.consumer_peek(c); ok {
            st.out[0] = v
            st.n_out = 1
            st.accepted = 1
        }
    case Ring_Clear:
        st.op = "clear"
        st.accepted = rt.consumer_clear(c)
    }
    w_after, _ := ring_counters_mod(st)
    if w_after != w_before && w_after < w_before { st.wrapped = true }
    return true
}

ring_compare :: proc(st: ^Ring_State, e: Ring_Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
    w, r := ring_counters_mod(st)
    slots: [RING_CAP]q.Entry(int, int)
    for i in 0 ..< RING_CAP { slots[i] = {i, st.backing[i]} }
    model: [RING_CAP]int
    n := ring_snapshot(st, model[:])
    ok := q.check_field(diffs, "op", e.op, st.op)
    ok = q.check_field(diffs, "w", e.w, w) && ok
    ok = q.check_field(diffs, "r", e.r, r) && ok
    ok = q.check_set(diffs, "slots", e.slots, slots[:]) && ok
    ok = q.check_list(diffs, "model", e.model, model[:n]) && ok
    ok = q.check_list(diffs, "prev_model", e.prev_model, st.prev_model[:st.n_prev]) && ok
    ok = q.check_field(diffs, "next_id", e.next_id, st.next_id) && ok
    ok = q.check_field(diffs, "accepted", e.accepted, st.accepted) && ok
    ok = q.check_list(diffs, "out", e.out, st.out[:st.n_out]) && ok
    ok = q.check_field(diffs, "rejected_push", e.rejected_push, st.rejected) && ok
    ok = q.check_field(diffs, "wrapped", e.wrapped, st.wrapped) && ok
    ok = q.check_field(diffs, "steps", e.steps, st.steps) && ok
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
    }
    return "?"
}

ring_driver :: proc() -> q.Driver(Ring_State, Ring_Expected, Ring_Action) {
    return {
        name            = "rt.ring",
        decode_action   = ring_decode_action,
        decode_expected = ring_decode_expected,
        apply_init      = ring_apply_init,
        apply_step      = ring_apply_step,
        compare         = ring_compare,
        action_name     = ring_action_name,
    }
}
