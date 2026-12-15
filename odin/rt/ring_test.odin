package rt

import "core:testing"

// ---------------------------------------------------------------- capacity

@(test)
ring_capacity_rounding :: proc(t: ^testing.T) {
    backing: [8]i32
    r: Ring(i32)
    cases := [?][2]u64{{0, 1}, {1, 1}, {2, 2}, {3, 4}, {4, 4}, {5, 8}, {8, 8}}
    for c in cases {
        testing.expect_value(t, ring_init(&r, backing[:], c[0]), Ring_Error.None)
        testing.expect_value(t, r.capacity, c[1])
        testing.expect_value(t, ring_capacity(&r), int(c[1]))
        got_cap, err := ring_capacity_for(c[0])
        testing.expect_value(t, err, Ring_Error.None)
        testing.expect_value(t, got_cap, c[1])
    }
}

// Review F6: a nil apply callback or non-positive budget drains and consumes nothing.
@(test)
ring_drain_nil_apply_consumes_nothing :: proc(t: ^testing.T) {
    backing: [4]i32
    r: Ring(i32)
    testing.expect_value(t, ring_init(&r, backing[:], 4), Ring_Error.None)
    p := ring_producer(&r)
    c := ring_consumer(&r)
    testing.expect(t, producer_try_push(p, 7), "push")
    testing.expect_value(t, consumer_drain(c, 4, nil, nil), 0)
    testing.expect_value(t, consumer_drain(c, -1, nil, nil), 0)
    testing.expect_value(t, consumer_len(c), 1)
}

@(test)
ring_rejects_bad_requests :: proc(t: ^testing.T) {
    backing: [4]i32
    r: Ring(i32)
    r.capacity = 77 // sentinel: failed init must leave the ring untouched

    // Short backing.
    testing.expect_value(t, ring_init(&r, backing[:], 8), Ring_Error.Short_Backing)
    testing.expect_value(t, r.capacity, u64(77))
    // Unrepresentable capacity.
    testing.expect_value(t, ring_init(&r, backing[:], (u64(1) << 62) + 1), Ring_Error.Capacity_Overflow)
    testing.expect_value(t, ring_init(&r, backing[:], max(u64)), Ring_Error.Capacity_Overflow)
    // Representable capacity but the byte size overflows int.
    r16: Ring(u16)
    b16: [2]u16
    testing.expect_value(t, ring_init(&r16, b16[:], u64(1) << 62), Ring_Error.Size_Overflow)
    _, err := ring_backing_bytes(u16, u64(1) << 62)
    testing.expect_value(t, err, Ring_Error.Size_Overflow)
    bytes, ok := ring_backing_bytes(u32, 3)
    testing.expect_value(t, ok, Ring_Error.None)
    testing.expect_value(t, bytes, u64(16))
    testing.expect_value(t, r.capacity, u64(77))
}

@(test)
ring_counters_on_separate_cache_lines :: proc(t: ^testing.T) {
    testing.expect_value(t, size_of(Padded_U64), 64)
    testing.expect_value(t, align_of(Padded_U64), 64)
    testing.expect_value(t, size_of(Active_Notes), 256)
}

// ---------------------------------------------------------------- scalar behaviour

@(test)
ring_basic_push_pop_peek :: proc(t: ^testing.T) {
    backing: [4]i32
    r: Ring(i32)
    testing.expect_value(t, ring_init(&r, backing[:], 4), Ring_Error.None)
    p := ring_producer(&r)
    c := ring_consumer(&r)

    testing.expect(t, producer_is_empty(p) && consumer_is_empty(c), "starts empty")
    testing.expect_value(t, producer_free_space(p), 4)
    _, ok := consumer_peek(c)
    testing.expect(t, !ok, "peek on empty")
    _, ok = consumer_try_pop(c)
    testing.expect(t, !ok, "pop on empty")
    testing.expect_value(t, consumer_pop_slice(c, backing[:0]), 0)

    for i in 0 ..< 4 {
        testing.expect(t, producer_try_push(p, i32(i)), "fill")
    }
    testing.expect(t, producer_is_full(p) && consumer_is_full(c), "full")
    testing.expect_value(t, producer_free_space(p), 0)
    // A full push is rejected and leaves every older value intact.
    testing.expect(t, !producer_try_push(p, 99), "push on full")
    v, pk := consumer_peek(c)
    testing.expect(t, pk && v == 0, "peek is the oldest value")
    v, pk = consumer_peek(c)
    testing.expect(t, pk && v == 0, "repeated peek does not advance")

    for i in 0 ..< 4 {
        v, ok = consumer_try_pop(c)
        testing.expect(t, ok && v == i32(i), "FIFO")
    }
    _, ok = consumer_try_pop(c)
    testing.expect(t, !ok, "empty again")
    testing.expect_value(t, consumer_free_space(c), 4)
}

// Zero-capacity request still yields a usable single slot.
@(test)
ring_capacity_one :: proc(t: ^testing.T) {
    backing: [1]u8
    r: Ring(u8)
    testing.expect_value(t, ring_init(&r, backing[:], 0), Ring_Error.None)
    p := ring_producer(&r)
    c := ring_consumer(&r)
    for round in 0 ..< 10 {
        testing.expect(t, producer_try_push(p, u8(round)), "push")
        testing.expect(t, !producer_try_push(p, 0xFF), "full at 1")
        v, ok := consumer_try_pop(c)
        testing.expect(t, ok && v == u8(round), "pop")
    }
}

// ---------------------------------------------------------------- bulk and wrap

@(test)
ring_bulk_wraparound :: proc(t: ^testing.T) {
    backing: [8]u32
    r: Ring(u32)
    _ = ring_init(&r, backing[:], 8)
    p := ring_producer(&r)
    c := ring_consumer(&r)

    testing.expect_value(t, producer_push_slice(p, []u32{1, 2, 3, 4, 5}), 5)
    out5: [5]u32
    testing.expect_value(t, consumer_pop_slice(c, out5[:]), 5)
    testing.expect_value(t, out5, [5]u32{1, 2, 3, 4, 5})

    // Write position is 5 of 8: nine values transfer eight across the wrap.
    input := [9]u32{10, 11, 12, 13, 14, 15, 16, 17, 18}
    testing.expect_value(t, producer_push_slice(p, input[:]), 8)
    testing.expect(t, producer_is_full(p), "full")
    dst := [8]u32{}
    testing.expect_value(t, consumer_pop_slice(c, dst[:]), 8)
    testing.expect_value(t, dst, [8]u32{10, 11, 12, 13, 14, 15, 16, 17})
    testing.expect(t, consumer_is_empty(c), "drained")

    // Partial and empty transfers; untouched destination suffix.
    testing.expect_value(t, producer_push_slice(p, []u32{}), 0)
    testing.expect_value(t, consumer_pop_slice(c, []u32{}), 0)
    testing.expect_value(t, producer_push_slice(p, []u32{7, 8, 9}), 3)
    big := [6]u32{100, 100, 100, 100, 100, 100}
    testing.expect_value(t, consumer_pop_slice(c, big[:]), 3)
    testing.expect_value(t, big, [6]u32{7, 8, 9, 100, 100, 100})
    // Empty pop leaves the destination alone.
    testing.expect_value(t, consumer_pop_slice(c, big[:]), 0)
    testing.expect_value(t, big, [6]u32{7, 8, 9, 100, 100, 100})
}

// Independent model: a plain array queue with the same capacity.
Model_Queue :: struct {
    data: [64]u64,
    head: int,
    n:    int,
}

@(test)
ring_randomized_differential_with_rollover :: proc(t: ^testing.T) {
    starts := [?]u64{0, max(u64) - 5, max(u64) - 1, max(u64), u64(1) << 63}
    caps := [?]u64{1, 2, 4, 8, 16}
    for start in starts {
        for cap_req in caps {
            backing: [16]u64
            r: Ring(u64)
            testing.expect_value(t, ring_init_at(&r, backing[:], cap_req, start), Ring_Error.None)
            p := ring_producer(&r)
            c := ring_consumer(&r)
            capacity := int(r.capacity)
            rng := Rng{state = 0x9E3779B97F4A7C15 ~ start ~ cap_req}
            m: Model_Queue
            next := u64(1)
            popped_total := u64(0)
            pushed_total := u64(0)
            for _ in 0 ..< 3000 {
                switch rng_below(&rng, 6) {
                case 0, 1:
                    ok := producer_try_push(p, next)
                    testing.expect_value(t, ok, m.n < capacity)
                    if ok {
                        m.data[(m.head + m.n) % 64] = next
                        m.n += 1
                        next += 1
                        pushed_total += 1
                    }
                case 2:
                    v, ok := consumer_try_pop(c)
                    testing.expect_value(t, ok, m.n > 0)
                    if ok {
                        testing.expect_value(t, v, m.data[m.head])
                        m.head = (m.head + 1) % 64
                        m.n -= 1
                        popped_total += 1
                    }
                case 3:
                    src: [5]u64
                    k := int(rng_below(&rng, 6))
                    for i in 0 ..< 5 {
                        src[i] = next + u64(i)
                    }
                    got := producer_push_slice(p, src[:k])
                    testing.expect_value(t, got, min(k, capacity - m.n))
                    for i in 0 ..< got {
                        m.data[(m.head + m.n) % 64] = src[i]
                        m.n += 1
                    }
                    next += u64(got)
                    pushed_total += u64(got)
                case 4:
                    dst := [5]u64{9999, 9999, 9999, 9999, 9999}
                    k := int(rng_below(&rng, 6))
                    got := consumer_pop_slice(c, dst[:k])
                    testing.expect_value(t, got, min(k, m.n))
                    for i in 0 ..< got {
                        testing.expect_value(t, dst[i], m.data[m.head])
                        m.head = (m.head + 1) % 64
                        m.n -= 1
                    }
                    for i in got ..< 5 {
                        testing.expect_value(t, dst[i], u64(9999)) // untouched suffix
                    }
                    popped_total += u64(got)
                case 5:
                    v, ok := consumer_peek(c)
                    testing.expect_value(t, ok, m.n > 0)
                    if ok {
                        testing.expect_value(t, v, m.data[m.head])
                    }
                }
                w, rd := ring_inspect_counters(&r)
                testing.expect_value(t, w - rd, u64(m.n)) // wrapping distance
                testing.expect_value(t, w, start + pushed_total)
                testing.expect_value(t, rd, start + popped_total)
                testing.expect_value(t, producer_len(p), m.n)
                testing.expect_value(t, consumer_len(c), m.n)
                testing.expect_value(t, producer_free_space(p), capacity - m.n)
            }
            // Quiescent logical slot order matches the model.
            _, rd := ring_inspect_counters(&r)
            for i in 0 ..< m.n {
                testing.expect_value(t, ring_inspect_logical(&r, rd + u64(i)), m.data[(m.head + i) % 64])
            }
        }
    }
}

// Counters crossing 2^64 twice with a tiny ring.
@(test)
ring_counter_rollover_twice :: proc(t: ^testing.T) {
    backing: [4]u64
    r: Ring(u64)
    _ = ring_init_at(&r, backing[:], 4, max(u64) - 2)
    p := ring_producer(&r)
    c := ring_consumer(&r)
    // Two full wraps of the u64 counter would need 2^65 operations. Instead start
    // twice within reach of the boundary: seed again after crossing.
    for pass in 0 ..< 2 {
        if pass == 1 {
            // Drain, then re-seed (quiescent) near the boundary again.
            for !consumer_is_empty(c) {
                _, _ = consumer_try_pop(c)
            }
            _ = ring_init_at(&r, backing[:], 4, max(u64) - 1)
        }
        expect_next := u64(0)
        sent := u64(0)
        for sent < 20 {
            for producer_try_push(p, sent) {
                sent += 1
                if sent == 20 {
                    break
                }
            }
            for {
                v, ok := consumer_try_pop(c)
                if !ok {
                    break
                }
                testing.expect_value(t, v, expect_next)
                expect_next += 1
            }
        }
        testing.expect_value(t, expect_next, u64(20))
        w, rd := ring_inspect_counters(&r)
        testing.expect(t, w == rd, "empty after drain")
        testing.expect(t, w < 100, "counter wrapped past zero") // seeds were near max
    }
}

// ---------------------------------------------------------------- tokens, close, drain

Token :: struct {
    id: u32,
}

Token_Ledger :: struct {
    seen: [16]u32,
}

token_visit :: proc(user: rawptr, item: ^Token) {
    l := (^Token_Ledger)(user)
    l.seen[item.id] += 1
}

@(test)
ring_resource_tokens_exactly_once :: proc(t: ^testing.T) {
    backing: [4]Token
    r: Ring(Token)
    _ = ring_init(&r, backing[:], 4)
    p := ring_producer(&r)
    c := ring_consumer(&r)
    ledger: Token_Ledger

    for i in 0 ..< 4 {
        testing.expect(t, producer_try_push(p, Token{u32(i)}), "push")
    }
    // One popped: ownership moves to the caller on success.
    tok, ok := consumer_try_pop(c)
    testing.expect(t, ok && tok.id == 0, "popped token 0")
    ledger.seen[tok.id] += 1
    // A rejected push keeps the token with the caller.
    testing.expect(t, producer_try_push(p, Token{4}), "wrap push")
    rejected := Token{5}
    testing.expect(t, !producer_try_push(p, rejected), "full push")
    ledger.seen[rejected.id] += 1 // caller still owns it and disposes of it

    // Peek is borrowed: no ownership change.
    pk, pok := consumer_peek(c)
    testing.expect(t, pok && pk.id == 1, "peek")

    // Quiescent teardown: four discarded tokens visited exactly once, in order.
    testing.expect_value(t, consumer_discard(c, &ledger, token_visit), 4)
    for i in 0 ..< 6 {
        testing.expect_value(t, ledger.seen[i], u32(1))
    }
    testing.expect(t, consumer_is_empty(c), "empty after discard")

    // Three cleared exactly once.
    ledger2: Token_Ledger
    for i in 0 ..< 3 {
        _ = producer_try_push(p, Token{u32(i)})
    }
    testing.expect_value(t, consumer_discard(c, &ledger2, token_visit), 3)
    testing.expect_value(t, consumer_discard(c, &ledger2, token_visit), 0)
    for i in 0 ..< 3 {
        testing.expect_value(t, ledger2.seen[i], u32(1))
    }
    // Plain clear without a visitor.
    _ = producer_try_push(p, Token{9})
    testing.expect_value(t, consumer_clear(c), 1)
    testing.expect(t, consumer_is_empty(c), "cleared")
}

@(test)
ring_close_flags_both_orders :: proc(t: ^testing.T) {
    backing: [4]u8
    r: Ring(u8)
    _ = ring_init(&r, backing[:], 4)
    p := ring_producer(&r)
    c := ring_consumer(&r)
    testing.expect(t, !producer_is_abandoned(p) && !consumer_is_abandoned(c), "open")

    // Producer closes first: the consumer sees it, queued data still drains.
    _ = producer_try_push(p, 1)
    _ = producer_try_push(p, 2)
    producer_close(p)
    testing.expect(t, consumer_is_abandoned(c), "consumer observes producer close")
    testing.expect(t, !producer_is_abandoned(p), "producer not abandoned yet")
    v, ok := consumer_try_pop(c)
    testing.expect(t, ok && v == 1, "drain after close")
    v, ok = consumer_try_pop(c)
    testing.expect(t, ok && v == 2, "drain after close")
    consumer_close(c)
    testing.expect(t, producer_is_abandoned(p), "producer observes consumer close")

    // Re-init (quiescent) and close in the opposite order.
    _ = ring_init(&r, backing[:], 4)
    testing.expect(t, !producer_is_abandoned(p) && !consumer_is_abandoned(c), "flags reset")
    consumer_close(c)
    testing.expect(t, producer_is_abandoned(p), "consumer closed first")
    testing.expect(t, !consumer_is_abandoned(c), "producer still open")
    testing.expect(t, producer_try_push(p, 7), "advisory only: push still works")
    producer_close(p)
    testing.expect(t, consumer_is_abandoned(c), "both closed")
}

Drain_Log :: struct {
    seen: [16]u32,
    n:    int,
}

drain_record :: proc(user: rawptr, item: ^u32) {
    l := (^Drain_Log)(user)
    l.seen[l.n] = item^
    l.n += 1
}

@(test)
ring_drain_budget_and_order :: proc(t: ^testing.T) {
    backing: [8]u32
    r: Ring(u32)
    _ = ring_init_at(&r, backing[:], 8, max(u64) - 3)
    p := ring_producer(&r)
    c := ring_consumer(&r)
    for i in 0 ..< 6 {
        _ = producer_try_push(p, u32(i))
    }
    log: Drain_Log
    testing.expect_value(t, consumer_drain(c, 0, &log, drain_record), 0)
    testing.expect_value(t, consumer_drain(c, -3, &log, drain_record), 0)
    testing.expect_value(t, consumer_drain(c, 4, &log, drain_record), 4)
    testing.expect_value(t, log.n, 4)
    for i in 0 ..< 4 {
        testing.expect_value(t, log.seen[i], u32(i))
    }
    testing.expect_value(t, consumer_len(c), 2)
    testing.expect_value(t, consumer_drain(c, DRAIN_UNLIMITED, &log, drain_record), 2)
    testing.expect_value(t, log.n, 6)
    testing.expect_value(t, log.seen[4], u32(4))
    testing.expect_value(t, consumer_drain(c, DRAIN_UNLIMITED, &log, drain_record), 0)
}

// ---------------------------------------------------------------- allocation

@(test)
ring_hot_paths_do_not_allocate :: proc(t: ^testing.T) {
    backing: [8]u32
    r: Ring(u32)
    _ = ring_init(&r, backing[:], 8)
    p := ring_producer(&r)
    c := ring_consumer(&r)
    counter: Alloc_Counter
    dst: [8]u32
    {
        context.allocator = counting_allocator(&counter)
        context.temp_allocator = counting_allocator(&counter)
        for i in 0 ..< 200 {
            _ = producer_try_push(p, u32(i))
            _ = producer_push_slice(p, []u32{1, 2, 3})
            _, _ = consumer_peek(c)
            _, _ = consumer_try_pop(c)
            _ = consumer_pop_slice(c, dst[:])
            _ = producer_len(p) + consumer_len(c) + producer_free_space(p)
            _ = consumer_discard(c, nil, nil)
            // failure paths
            _ = consumer_pop_slice(c, dst[:])
            for _ in 0 ..< 9 {
                _ = producer_try_push(p, 0)
            }
        }
        producer_close(p)
        consumer_close(c)
    }
    testing.expect_value(t, alloc_total_calls(&counter), u64(0))
    testing.expect_value(t, counter.bytes, u64(0))
}
