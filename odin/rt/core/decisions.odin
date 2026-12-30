package rt_core

// Pure integer decisions used by the realtime kernel hot paths.
//
// This package is the extraction surface for Raven IR (default core fragment):
// bool, fixed-width integers, value structs, pure procedures, `if`. No atomics,
// callbacks, slices or floating point appear here. The production packages call
// these procedures directly, so the extracted Quint/Lean text describes the
// code that runs.
// The extraction is checked in at odin/rt/spec/core.qnt and odin/rt/proofs/Core.lean.
// Renew it with mise run prepare:rt-model.
//
// Arithmetic that must not wrap is `@(raven_checked)`: an overflow is a proof
// obligation. Arithmetic that is intentionally modular is `@(raven_wrap)`.
// Build natively with `-custom-attribute:raven_checked,raven_wrap`.

U64_MAX :: u64(0xFFFF_FFFF_FFFF_FFFF)

// Largest ring capacity. Counters live modulo 2^64 and need C < 2^63 so that
// occupancy (a wrapping distance) is unambiguous. C is a power of two, hence
// C <= 2^62.
MAX_RING_CAPACITY :: u64(0x4000_0000_0000_0000)

// Channels x keys tracked by the active-note set.
NOTE_CHANNELS :: u8(16)
NOTE_KEYS :: u8(128)

// Run counters beyond this are rebased (see transport). 2^40 frames.
RUN_REBASE_LIMIT :: u64(0x100_0000_0000)

// ------------------------------------------------------------------ saturation

@(raven_checked)
sat_add :: proc(a: u64, b: u64) -> u64 {
    if b > U64_MAX - a {
        return U64_MAX
    }
    return a + b
}

@(raven_checked)
sat_incr_u32 :: proc(n: u32) -> u32 {
    if n == 0xFFFF_FFFF {
        return n
    }
    return n + 1
}

// ------------------------------------------------------------------ ring

// Is a requested minimum capacity representable? (zero is allowed: maps to 1)
ring_capacity_request_ok :: proc(min_capacity: u64) -> bool {
    return min_capacity <= MAX_RING_CAPACITY
}

// Smallest power of two >= max(min_capacity, 1). Precondition:
// ring_capacity_request_ok(min_capacity); the x + 1 below is then a checked
// operation that cannot fault.
@(raven_checked)
ring_capacity_for :: proc(min_capacity: u64) -> u64 {
    if min_capacity <= 1 {
        return 1
    }
    x := min_capacity - 1
    x = x | (x >> 1)
    x = x | (x >> 2)
    x = x | (x >> 4)
    x = x | (x >> 8)
    x = x | (x >> 16)
    x = x | (x >> 32)
    return x + 1
}

// Occupancy as the wrapping distance between the logical counters.
@(raven_wrap)
ring_len :: proc(write: u64, read: u64) -> u64 {
    return write - read
}

// Advance a logical counter modulo 2^64.
@(raven_wrap)
ring_advance :: proc(pos: u64, n: u64) -> u64 {
    return pos + n
}

// Physical slot of a logical position. mask = capacity - 1.
ring_slot :: proc(pos: u64, mask: u64) -> u64 {
    return pos & mask
}

ring_is_empty :: proc(write: u64, read: u64) -> bool {
    return write == read
}

ring_is_full :: proc(capacity: u64, write: u64, read: u64) -> bool {
    return ring_len(write, read) == capacity
}

// Free slots. Valid states satisfy len <= capacity, so the subtraction never
// underflows; the obligation is visible to the checker.
@(raven_checked)
ring_free_space :: proc(capacity: u64, write: u64, read: u64) -> u64 {
    return capacity - ring_len(write, read)
}

// How many items one bulk transfer moves from a single counter snapshot.
ring_transfer_count :: proc(wanted: u64, available: u64) -> u64 {
    if wanted < available {
        return wanted
    }
    return available
}

// Length of the first contiguous chunk of a transfer starting at `start`.
@(raven_checked)
ring_first_chunk :: proc(count: u64, capacity: u64, start: u64) -> u64 {
    room := capacity - start
    if count < room {
        return count
    }
    return room
}

// ------------------------------------------------------------------ scheduler

// Exclusive end of a block: saturating.
block_end :: proc(playhead: u64, frames: u64) -> u64 {
    return sat_add(playhead, frames)
}

// Event is due in the block [playhead, end) iff sample < end. An event at u64
// maximum is never due: it stays pending under the exclusive-end convention.
event_due :: proc(sample: u64, end: u64) -> bool {
    return sample < end
}

// Offset of a due event inside the block; stale events (before the playhead)
// are dispatched at offset zero.
@(raven_checked)
event_offset :: proc(sample: u64, playhead: u64) -> u64 {
    if sample > playhead {
        return sample - playhead
    }
    return 0
}

// ------------------------------------------------------------------ transport

// Frames from the run counter to a deadline measured from the run anchor.
// Floor of zero: a deadline already passed fires immediately.
@(raven_checked)
frames_until :: proc(deadline_total: u64, run_frames: u64) -> u64 {
    if deadline_total > run_frames {
        return deadline_total - run_frames
    }
    return 0
}

// Only a boundary strictly inside the remaining frames fires now.
boundary_fires_now :: proc(distance: u64, remaining: u64) -> bool {
    return distance < remaining
}

// A loop end that coincides with the end of the block stays pending.
boundary_pending :: proc(distance: u64, remaining: u64) -> bool {
    return distance == remaining
}

// Ticks are compared before rounding: events strictly before the loop end
// precede the wrap, an event at the end tick loses to it.
event_precedes_wrap :: proc(event_tick: u64, loop_end_tick: u64) -> bool {
    return event_tick < loop_end_tick
}

loop_is_active :: proc(enabled: bool, start_tick: u64, end_tick: u64) -> bool {
    return enabled && start_tick < end_tick
}

// Run-counter rebasing predicate (prevents overflow and precision loss).
needs_rebase :: proc(run_frames: u64) -> bool {
    return run_frames > RUN_REBASE_LIMIT
}

// start + (tick - start) mod (end - start) for start < end <= tick; identity
// otherwise. For tick >= start the result lies in [start, end).
@(raven_checked)
loop_wrap_tick :: proc(start_tick: u64, end_tick: u64, tick: u64) -> u64 {
    if start_tick < end_tick && end_tick <= tick {
        return start_tick + (tick - start_tick) % (end_tick - start_tick)
    }
    return tick
}

// Trainer step count: floor(pass / passes_per_step), passes_per_step >= 1.
@(raven_checked)
trainer_steps :: proc(pass: u32, passes_per_step: u32) -> u32 {
    d := passes_per_step
    if d == 0 {
        d = 1
    }
    return pass / d
}

// ------------------------------------------------------------------ notes

note_key_valid :: proc(channel: u8, note: u8) -> bool {
    return channel < NOTE_CHANNELS && note < NOTE_KEYS
}

// Which 64-bit word of a channel holds `note` (0 or 1).
note_word :: proc(note: u8) -> u8 {
    return note >> 6
}

// Single-bit mask of `note` inside its word.
note_bit :: proc(note: u8) -> u64 {
    return u64(1) << (note & 63)
}

// current \ target (notes released by a carry seek). Written without bit
// negation: a & ~b == a - (a & b).
@(raven_checked)
mask_release :: proc(current: u64, target: u64) -> u64 {
    return current - (current & target)
}

// current ∩ target (notes kept by a carry seek).
mask_keep :: proc(current: u64, target: u64) -> u64 {
    return current & target
}
