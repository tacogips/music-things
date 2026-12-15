package rt

import "base:intrinsics"
import "core:testing"
import "core:thread"
import "core:time"

// Deterministic two-thread SPSC stress.
//
//   * One real producer thread and one real consumer thread per case.
//   * Fixed seeds drive batch sizes; a two-party barrier releases both at once.
//   * Phases by sequence id: [0, p1) the consumer waits for a full ring (forced
//     full), [p1, p2) the producer waits for an empty ring (forced empty), then
//     free running.
//   * Every item carries a paired checksum word, so a torn or reordered slot is
//     caught. Both threads check a cancel flag on every retry and have a finite
//     spin budget; the main thread is a watchdog on the monotonic clock that
//     cancels and joins on timeout. No sleep is used as a correctness condition.
//   * Each worker installs a counting allocator for its whole run: any
//     allocation attempt is a failure.
//
// A hung worker that ignores cancellation is bounded at the process level by the
// foreground runner timeout documented in implementation.md.

WATCHDOG :: 30 * time.Second
SPIN_BUDGET :: 100_000_000

Item :: struct {
    id:    u64,
    check: u64,
}

item_check :: proc(id: u64) -> u64 {
    return (id * 0x9E3779B97F4A7C15) ~ 0xA5A5A5A5A5A5A5A5
}

Fail :: enum u64 {
    None,
    Producer_Spin_Budget,
    Consumer_Spin_Budget,
    Order_Mismatch,
    Torn_Item,
    Cancelled,
    Barrier,
}

Stress :: struct {
    ring:       ^Ring(Item),
    total:      u64,
    bulk:       bool,
    seed:       u64,
    phase1_end: u64,
    phase2_end: u64,
    ready:      u64, // atomic
    cancel:     u64, // atomic
    fail:       u64, // atomic, first failure wins
    done:       u64, // atomic
    produced:   u64,
    consumed:   u64,
    alloc:      [2]Alloc_Counter,
}

stress_fail :: proc(s: ^Stress, code: Fail) {
    _, _ = intrinsics.atomic_compare_exchange_strong_explicit(&s.fail, 0, u64(code), .Acq_Rel, .Acquire)
}

stress_stopped :: proc(s: ^Stress) -> bool {
    return intrinsics.atomic_load_explicit(&s.cancel, .Acquire) != 0 || intrinsics.atomic_load_explicit(&s.fail, .Acquire) != 0
}

// One spin step: false means give up (budget exhausted or cancelled).
stress_spin :: proc(s: ^Stress, spins: ^int, code: Fail) -> bool {
    spins^ += 1
    if spins^ > SPIN_BUDGET {
        stress_fail(s, code)
        return false
    }
    if stress_stopped(s) {
        stress_fail(s, .Cancelled)
        return false
    }
    intrinsics.cpu_relax()
    return true
}

stress_barrier :: proc(s: ^Stress) -> bool {
    intrinsics.atomic_add_explicit(&s.ready, 1, .Acq_Rel)
    spins := 0
    for intrinsics.atomic_load_explicit(&s.ready, .Acquire) < 2 {
        if !stress_spin(s, &spins, .Barrier) {
            return false
        }
    }
    return true
}

stress_producer :: proc(th: ^thread.Thread) {
    s := (^Stress)(th.data)
    context.allocator = counting_allocator(&s.alloc[0])
    context.temp_allocator = counting_allocator(&s.alloc[0])
    defer intrinsics.atomic_add_explicit(&s.done, 1, .Release)

    p := ring_producer(s.ring)
    if !stress_barrier(s) {
        return
    }
    rng := Rng{state = s.seed}
    batch: [16]Item
    next := u64(0)
    for next < s.total {
        if next >= s.phase1_end && next < s.phase2_end {
            spins := 0
            for !producer_is_empty(p) {
                if !stress_spin(s, &spins, .Producer_Spin_Budget) {
                    return
                }
            }
        }
        n := 1
        if s.bulk {
            n = 1 + int(rng_below(&rng, 16))
        }
        n = int(min(u64(n), s.total - next))
        for i in 0 ..< n {
            id := next + u64(i)
            batch[i] = Item{id, item_check(id)}
        }
        sent := 0
        spins := 0
        for sent < n {
            if n == 1 {
                if producer_try_push(p, batch[0]) {
                    sent = 1
                    continue
                }
            } else {
                k := producer_push_slice(p, batch[sent:n])
                if k > 0 {
                    sent += k
                    spins = 0
                    continue
                }
            }
            if !stress_spin(s, &spins, .Producer_Spin_Budget) {
                return
            }
        }
        next += u64(n)
    }
    s.produced = next
    producer_close(p)
}

stress_consumer :: proc(th: ^thread.Thread) {
    s := (^Stress)(th.data)
    context.allocator = counting_allocator(&s.alloc[1])
    context.temp_allocator = counting_allocator(&s.alloc[1])
    defer intrinsics.atomic_add_explicit(&s.done, 1, .Release)

    c := ring_consumer(s.ring)
    if !stress_barrier(s) {
        return
    }
    rng := Rng{state = s.seed ~ 0xDEADBEEFCAFEF00D}
    dst: [16]Item
    expected := u64(0)
    for expected < s.total {
        if expected < s.phase1_end {
            need := min(u64(consumer_capacity(c)), s.phase1_end - expected)
            spins := 0
            for u64(consumer_len(c)) < need {
                if !stress_spin(s, &spins, .Consumer_Spin_Budget) {
                    return
                }
            }
        }
        got := 0
        spins := 0
        for got == 0 {
            if s.bulk && rng_below(&rng, 2) == 0 {
                k := 1 + int(rng_below(&rng, 16))
                got = consumer_pop_slice(c, dst[:k])
            } else {
                item, ok := consumer_try_pop(c)
                if ok {
                    dst[0] = item
                    got = 1
                }
            }
            if got == 0 && !stress_spin(s, &spins, .Consumer_Spin_Budget) {
                return
            }
        }
        for i in 0 ..< got {
            it := dst[i]
            if it.id != expected {
                stress_fail(s, .Order_Mismatch)
                return
            }
            if it.check != item_check(it.id) {
                stress_fail(s, .Torn_Item)
                return
            }
            expected += 1
        }
    }
    s.consumed = expected
    consumer_close(c)
}

// Runs both workers, with the monotonic watchdog on the calling thread.
run_threads :: proc(s: ^Stress, producer_proc, consumer_proc: thread.Thread_Proc) -> (timed_out: bool) {
    tp := thread.create(producer_proc)
    tc := thread.create(consumer_proc)
    tp.data = s
    tc.data = s
    thread.start(tp)
    thread.start(tc)
    t0 := time.tick_now()
    for intrinsics.atomic_load_explicit(&s.done, .Acquire) < 2 {
        if time.tick_since(t0) > WATCHDOG {
            intrinsics.atomic_store_explicit(&s.cancel, 1, .Release)
            timed_out = true
            break
        }
        thread.yield()
    }
    // Workers poll `cancel` on every retry, so the join is bounded.
    thread.join(tp)
    thread.join(tc)
    thread.destroy(tp)
    thread.destroy(tc)
    return
}

run_stress :: proc(t: ^testing.T, min_capacity: u64, total: u64, bulk: bool, seed: u64, start_counter: u64) {
    backing: [64]Item
    r: Ring(Item)
    testing.expect_value(t, ring_init_at(&r, backing[:], min_capacity, start_counter), Ring_Error.None)
    s := Stress {
        ring       = &r,
        total      = total,
        bulk       = bulk,
        seed       = seed,
        phase1_end = total / 4,
        phase2_end = total / 2,
    }
    timed_out := run_threads(&s, stress_producer, stress_consumer)
    testing.expect(t, !timed_out, "watchdog expired")
    testing.expect_value(t, Fail(s.fail), Fail.None)
    testing.expect_value(t, s.produced, total)
    testing.expect_value(t, s.consumed, total)
    testing.expect_value(t, intrinsics.atomic_load_explicit(&s.done, .Acquire), u64(2))
    testing.expect(t, producer_is_empty(ring_producer(&r)), "final ring empty")
    testing.expect(t, consumer_is_abandoned(ring_consumer(&r)), "producer completion flag")
    testing.expect(t, producer_is_abandoned(ring_producer(&r)), "consumer completion flag")
    w, rd := ring_inspect_counters(&r)
    testing.expect_value(t, w, start_counter + total)
    testing.expect_value(t, rd, start_counter + total)
    testing.expect_value(t, alloc_total_calls(&s.alloc[0]), u64(0))
    testing.expect_value(t, alloc_total_calls(&s.alloc[1]), u64(0))
}

@(test)
stress_scalar_capacity_64 :: proc(t: ^testing.T) {
    run_stress(t, 64, 100_000, false, 0x1234_5678_9ABC_DEF1, 0)
}

@(test)
stress_mixed_capacity_64 :: proc(t: ^testing.T) {
    run_stress(t, 64, 100_000, true, 0x0FED_CBA9_8765_4321, 0)
}

@(test)
stress_mixed_capacity_1_near_rollover :: proc(t: ^testing.T) {
    // The counters cross 2^64 after 20,000 transfers.
    run_stress(t, 1, 40_000, true, 0x1111_2222_3333_4445, max(u64) - 20_000)
}

@(test)
stress_mixed_capacity_4_near_rollover :: proc(t: ^testing.T) {
    run_stress(t, 4, 60_000, true, 0x7777_8888_9999_AAAB, max(u64) - 30_000)
}

@(test)
stress_scalar_capacity_4_near_rollover :: proc(t: ^testing.T) {
    run_stress(t, 4, 60_000, false, 0x0101_0202_0303_0405, max(u64) - 100)
}

// ---------------------------------------------------------------- concurrent refill during clear / drain

Order_Ledger :: struct {
    expected: u64,
    bad:      bool,
}

ledger_visit :: proc(user: rawptr, item: ^Item) {
    l := (^Order_Ledger)(user)
    if item.id != l.expected || item.check != item_check(item.id) {
        l.bad = true
    }
    l.expected += 1
}

// Consumer mixes pop, discard (clear with visitation) and budgeted drain while the
// producer keeps refilling. Every id must be seen exactly once, in order, whether
// it left the ring by pop, discard or drain.
stress_refill_consumer :: proc(th: ^thread.Thread) {
    s := (^Stress)(th.data)
    context.allocator = counting_allocator(&s.alloc[1])
    context.temp_allocator = counting_allocator(&s.alloc[1])
    defer intrinsics.atomic_add_explicit(&s.done, 1, .Release)

    c := ring_consumer(s.ring)
    if !stress_barrier(s) {
        return
    }
    rng := Rng{state = s.seed ~ 0xFEEDFACE12345678}
    ledger := Order_Ledger{}
    spins := 0
    for ledger.expected < s.total {
        before := ledger.expected
        switch rng_below(&rng, 4) {
        case 0:
            item, ok := consumer_try_pop(c)
            if ok {
                ledger_visit(&ledger, &item)
            }
        case 1:
            consumer_discard(c, &ledger, ledger_visit)
        case 2:
            consumer_drain(c, 3, &ledger, ledger_visit)
        case 3:
            consumer_drain(c, DRAIN_UNLIMITED, &ledger, ledger_visit)
        }
        if ledger.bad {
            stress_fail(s, .Order_Mismatch)
            return
        }
        if ledger.expected == before {
            if !stress_spin(s, &spins, .Consumer_Spin_Budget) {
                return
            }
        } else {
            spins = 0
        }
    }
    s.consumed = ledger.expected
    consumer_close(c)
}

@(test)
stress_concurrent_refill_during_clear_and_drain :: proc(t: ^testing.T) {
    backing: [64]Item
    r: Ring(Item)
    testing.expect_value(t, ring_init_at(&r, backing[:], 8, max(u64) - 25_000), Ring_Error.None)
    s := Stress {
        ring       = &r,
        total      = 50_000,
        bulk       = true,
        seed       = 0xABCD_EF01_2345_6789,
        phase1_end = 0,
        phase2_end = 0,
    }
    timed_out := run_threads(&s, stress_producer, stress_refill_consumer)
    testing.expect(t, !timed_out, "watchdog expired")
    testing.expect_value(t, Fail(s.fail), Fail.None)
    testing.expect_value(t, s.produced, u64(50_000))
    testing.expect_value(t, s.consumed, u64(50_000))
    testing.expect_value(t, alloc_total_calls(&s.alloc[0]), u64(0))
    testing.expect_value(t, alloc_total_calls(&s.alloc[1]), u64(0))
}

// The watchdog itself: a consumer that never runs must trip the cancel path and
// still join. (Negative control: expected to time out quickly via a short budget.)
stress_stalled_consumer :: proc(th: ^thread.Thread) {
    s := (^Stress)(th.data)
    defer intrinsics.atomic_add_explicit(&s.done, 1, .Release)
    // Join the barrier, then do nothing: the producer must give up via its
    // finite spin budget or the cancel flag rather than hang.
    if !stress_barrier(s) {
        return
    }
    spins := 0
    for !stress_stopped(s) {
        if !stress_spin(s, &spins, .Consumer_Spin_Budget) {
            return
        }
    }
}

@(test)
stress_negative_control_producer_gives_up :: proc(t: ^testing.T) {
    backing: [4]Item
    r: Ring(Item)
    _ = ring_init(&r, backing[:], 4)
    s := Stress {
        ring       = &r,
        total      = 100,
        bulk       = false,
        seed       = 1,
        phase1_end = 0,
        phase2_end = 0,
    }
    // Make the producer's spin budget tiny by pre-cancelling after the ring fills:
    // the stalled consumer never pops, so the producer blocks on a full ring until
    // the cancel flag is raised. Raise it from a bounded wait on the main thread.
    tp := thread.create(stress_producer)
    tc := thread.create(stress_stalled_consumer)
    tp.data = &s
    tc.data = &s
    thread.start(tp)
    thread.start(tc)
    t0 := time.tick_now()
    // Wait (bounded) until the ring is observably full, then cancel.
    for !producer_is_full(ring_producer(&r)) {
        if time.tick_since(t0) > WATCHDOG {
            break
        }
        thread.yield()
    }
    intrinsics.atomic_store_explicit(&s.cancel, 1, .Release)
    thread.join(tp)
    thread.join(tc)
    thread.destroy(tp)
    thread.destroy(tc)
    testing.expect(t, producer_is_full(ring_producer(&r)), "ring filled before cancel")
    testing.expect_value(t, Fail(s.fail), Fail.Cancelled)
    testing.expect(t, s.produced < 100, "producer did not complete")
}
