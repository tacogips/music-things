package rt_core

import "core:testing"

// Native calls checked against independent wide (u128) arithmetic, including
// the maxima and rollover edges.

edge_values := [?]u64 {
    0, 1, 2, 3, 4, 5, 7, 8, 63, 64, 65, 255, 256,
    0x7FFF_FFFF, 0x8000_0000, 0xFFFF_FFFF, 0x1_0000_0000,
    0x3FFF_FFFF_FFFF_FFFF, 0x4000_0000_0000_0000, 0x4000_0000_0000_0001,
    0x7FFF_FFFF_FFFF_FFFF, 0x8000_0000_0000_0000, 0x8000_0000_0000_0001,
    0xFFFF_FFFF_FFFF_FFFE, 0xFFFF_FFFF_FFFF_FFFF,
}

@(test)
sat_add_matches_wide_arithmetic :: proc(t: ^testing.T) {
    for a in edge_values {
        for b in edge_values {
            wide := u128(a) + u128(b)
            want := u64(wide) if wide <= u128(U64_MAX) else U64_MAX
            testing.expect_value(t, sat_add(a, b), want)
            testing.expect_value(t, block_end(a, b), want)
        }
    }
    testing.expect_value(t, sat_incr_u32(0), u32(1))
    testing.expect_value(t, sat_incr_u32(0xFFFF_FFFE), u32(0xFFFF_FFFF))
    testing.expect_value(t, sat_incr_u32(0xFFFF_FFFF), u32(0xFFFF_FFFF))
}

@(test)
ring_capacity_is_least_power_of_two :: proc(t: ^testing.T) {
    for n in edge_values {
        if !ring_capacity_request_ok(n) {
            testing.expect(t, n > MAX_RING_CAPACITY, "only values above 2^62 are rejected")
            continue
        }
        got := ring_capacity_for(n)
        // Independent: smallest power of two >= max(n, 1) by doubling in u128.
        want := u128(1)
        for want < u128(n) {
            want *= 2
        }
        testing.expect_value(t, u128(got), want)
        testing.expect(t, got & (got - 1) == 0, "power of two")
        testing.expect(t, got <= MAX_RING_CAPACITY, "capacity below 2^63")
    }
    // Every power of two and its neighbours.
    for k in u64(0) ..= 62 {
        p := u64(1) << k
        testing.expect_value(t, ring_capacity_for(p), p)
        if p > 2 {
            testing.expect_value(t, ring_capacity_for(p - 1), p)
            testing.expect_value(t, ring_capacity_for(p - 2) <= p, true)
        }
        if k < 62 {
            testing.expect_value(t, ring_capacity_for(p + 1), p * 2)
        }
    }
    testing.expect_value(t, ring_capacity_for(0), u64(1))
    testing.expect(t, ring_capacity_request_ok(MAX_RING_CAPACITY), "2^62 is accepted")
    testing.expect(t, !ring_capacity_request_ok(MAX_RING_CAPACITY + 1), "2^62+1 is rejected")
    testing.expect(t, !ring_capacity_request_ok(U64_MAX), "max rejected")
}

@(test)
ring_counters_wrap_consistently :: proc(t: ^testing.T) {
    caps := [?]u64{1, 2, 4, 64, 1 << 20, MAX_RING_CAPACITY}
    for capacity in caps {
        mask := capacity - 1
        for r in edge_values {
            // Every occupancy 0..min(capacity, a few) with write = read + occ (mod 2^64).
            occs := [?]u64{0, 1, capacity / 2, capacity - 1, capacity}
            for occ in occs {
                if occ > capacity {
                    continue
                }
                w := ring_advance(r, occ)
                wide := (u128(r) + u128(occ)) % (u128(1) << 64)
                testing.expect_value(t, u128(w), wide)
                testing.expect_value(t, ring_len(w, r), occ)
                testing.expect_value(t, ring_free_space(capacity, w, r), capacity - occ)
                testing.expect_value(t, ring_is_empty(w, r), occ == 0)
                testing.expect_value(t, ring_is_full(capacity, w, r), occ == capacity)
                // Slots: the next write slot differs from every unread slot when not full.
                if occ < capacity {
                    ws := ring_slot(w, mask)
                    // Probe unread positions r, r+1, ..., r+occ-1 (all, when small).
                    probe := min(occ, 70)
                    for i in 0 ..< probe {
                        testing.expect(t, ring_slot(ring_advance(r, i), mask) != ws, "free slot disjoint from unread")
                    }
                }
                // Slot selection equals modular reduction on the logical position.
                testing.expect_value(t, ring_slot(w, mask), u64(u128(w) % u128(capacity)))
            }
        }
    }
    // Rollover: masking before and after 2^64 selects consecutive slots.
    for capacity in caps {
        mask := capacity - 1
        before := ring_slot(U64_MAX, mask)
        after := ring_slot(ring_advance(U64_MAX, 1), mask)
        testing.expect_value(t, after, u64(0))
        testing.expect_value(t, (before + 1) & mask, after)
    }
}

@(test)
ring_transfer_arithmetic :: proc(t: ^testing.T) {
    for want in edge_values {
        for avail in edge_values {
            wide := u128(want) if want < avail else u128(avail)
            testing.expect_value(t, u128(ring_transfer_count(want, avail)), wide)
        }
    }
    // Chunking: first + second == count, first within the contiguous room.
    caps := [?]u64{1, 2, 8, 64}
    for capacity in caps {
        for start in 0 ..< capacity {
            for count in 0 ..= capacity {
                first := ring_first_chunk(count, capacity, start)
                testing.expect(t, first <= count && first <= capacity - start, "first chunk in bounds")
                second := count - first
                testing.expect(t, second <= start, "second chunk ends before the start slot")
                testing.expect_value(t, first == count || first == capacity - start, true)
            }
        }
    }
}

@(test)
scheduler_decisions :: proc(t: ^testing.T) {
    for s in edge_values {
        for e in edge_values {
            testing.expect_value(t, event_due(s, e), s < e)
        }
        for p in edge_values {
            want := s - p if s > p else 0
            testing.expect_value(t, event_offset(s, p), want)
        }
    }
    // An event at u64 maximum is never due under the exclusive-end convention.
    testing.expect_value(t, event_due(U64_MAX, block_end(0, U64_MAX)), false)
    testing.expect_value(t, event_due(U64_MAX, block_end(U64_MAX - 3, 100)), false)
    testing.expect_value(t, event_due(U64_MAX - 1, block_end(U64_MAX - 3, 100)), true)
}

@(test)
transport_decisions :: proc(t: ^testing.T) {
    for total in edge_values {
        for run in edge_values {
            want := total - run if total > run else 0
            testing.expect_value(t, frames_until(total, run), want)
        }
    }
    for d in edge_values {
        for r in edge_values {
            testing.expect_value(t, boundary_fires_now(d, r), d < r)
            testing.expect_value(t, boundary_pending(d, r), d == r)
            // Exactly one of: fires now, pending, or beyond the block.
            n := 0
            if boundary_fires_now(d, r) {
                n += 1
            }
            if boundary_pending(d, r) {
                n += 1
            }
            if d > r {
                n += 1
            }
            testing.expect_value(t, n, 1)
        }
    }
    testing.expect_value(t, needs_rebase(RUN_REBASE_LIMIT), false)
    testing.expect_value(t, needs_rebase(RUN_REBASE_LIMIT + 1), true)
    testing.expect_value(t, event_precedes_wrap(9, 10), true)
    testing.expect_value(t, event_precedes_wrap(10, 10), false)
    testing.expect_value(t, loop_is_active(true, 1, 2), true)
    testing.expect_value(t, loop_is_active(true, 2, 2), false)
    testing.expect_value(t, loop_is_active(true, 3, 2), false)
    testing.expect_value(t, loop_is_active(false, 1, 2), false)
}

@(test)
loop_wrap_stays_in_region :: proc(t: ^testing.T) {
    for s in edge_values {
        for e in edge_values {
            for tk in edge_values {
                got := loop_wrap_tick(s, e, tk)
                if s < e && e <= tk {
                    // Independent: wide remainder.
                    wide := u128(s) + (u128(tk) - u128(s)) % (u128(e) - u128(s))
                    testing.expect_value(t, u128(got), wide)
                    testing.expect(t, got >= s && got < e, "wrapped tick lies in [start, end)")
                } else {
                    testing.expect_value(t, got, tk) // identity before the end, and for empty regions
                }
            }
        }
    }
    // Native wrap uses tick == end: always lands exactly on start.
    for s in edge_values {
        for e in edge_values {
            if s < e {
                testing.expect_value(t, loop_wrap_tick(s, e, e), s)
            }
        }
    }
}

@(test)
trainer_step_counts :: proc(t: ^testing.T) {
    passes := [?]u32{0, 1, 2, 3, 5, 100, 0x7FFF_FFFF, 0xFFFF_FFFF}
    divs := [?]u32{0, 1, 2, 3, 7, 0xFFFF_FFFF}
    for p in passes {
        for d in divs {
            eff := d if d != 0 else 1 // zero is treated as 1, never a division fault
            testing.expect_value(t, trainer_steps(p, d), p / eff)
        }
    }
}

@(test)
note_masks :: proc(t: ^testing.T) {
    for ch_index in 0 ..< 256 {
        ch := u8(ch_index)
        for note in ([?]u8{0, 1, 63, 64, 127, 128, 200, 255}) {
            testing.expect_value(t, note_key_valid(ch, note), ch < 16 && note < 128)
        }
    }
    for note in u8(0) ..< 128 {
        w := note_word(note)
        testing.expect_value(t, w, u8(0) if note < 64 else u8(1))
        bit := note_bit(note)
        testing.expect(t, bit != 0 && bit & (bit - 1) == 0, "single bit")
        testing.expect_value(t, bit, u64(1) << u64(note - 64 * w))
    }
    for a in edge_values {
        for b in edge_values {
            rel := mask_release(a, b)
            kept := mask_keep(a, b)
            testing.expect_value(t, rel, a & (b ~ U64_MAX)) // a \ b
            testing.expect_value(t, kept, a & b)
            testing.expect_value(t, rel | kept, a) // partition
            testing.expect_value(t, rel & kept, u64(0)) // disjoint
        }
    }
}
