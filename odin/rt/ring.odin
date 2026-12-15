package rt

import "base:intrinsics"
import rtc "core"

// Lock-free single-producer / single-consumer ring over caller-owned storage.
//
// Ownership and concurrency contract
//   * The host supplies `backing` (at least `capacity` slots) and keeps it alive
//     and unrelocated until both roles have stopped. The ring never allocates.
//   * Exactly one thread plays the producer role and exactly one the consumer
//     role. Odin cannot enforce this on copyable handles: bind one endpoint per
//     role and transfer a handle only while idle.
//   * The producer owns slots in [write, read + capacity); the consumer owns
//     [read, write). Each endpoint loads its own counter relaxed and the peer's
//     with acquire; it writes (reads) complete payloads, then release-publishes
//     its own counter. Release on `write` publishes slot initialization; release
//     on `read` publishes slot reuse. A stale peer observation only shrinks a
//     transfer.
//   * Counters are logical positions modulo 2^64. Capacity is a power of two
//     below 2^63, so wrapped distance equals occupancy and masking selects the
//     same slot before and after rollover.
//   * T must be a copy-safe value. For resource tokens, ownership moves on a
//     successful push/pop only; peek is a borrowed copy; discard visitation lets
//     the host release tokens of a cleared prefix. Destroy resources outside
//     the realtime thread.
//
// Every operation is wait-free and does bounded work (at most two copies, one
// publication; clear/discard/drain loops are bounded by the capacity).

#assert(size_of(uintptr) >= 8, "lock-free aligned u64 atomics require a 64-bit target")

CACHE_LINE :: 64

// One counter on its own cache line.
Padded_U64 :: struct #align(CACHE_LINE) {
    value: u64,
}

Ring_Error :: enum u8 {
    None,
    Capacity_Overflow, // requested minimum cannot be rounded to a representable power of two
    Size_Overflow,     // capacity * size_of(T) does not fit
    Short_Backing,     // backing slice has fewer than `capacity` slots
}

Ring :: struct($T: typeid) {
    write_pos:       Padded_U64, // producer-written
    read_pos:        Padded_U64, // consumer-written
    producer_closed: Padded_U64, // 0 / 1, producer-written
    consumer_closed: Padded_U64, // 0 / 1, consumer-written
    slots:           []T, // caller-owned; immutable after init
    capacity:        u64,
    mask:            u64,
}

Producer :: struct($T: typeid) {
    ring: ^Ring(T),
}

Consumer :: struct($T: typeid) {
    ring: ^Ring(T),
}

// Unlimited drain budget.
DRAIN_UNLIMITED :: max(int)

// ---------------------------------------------------------------- preparation

// Capacity the ring would use for `min_capacity` (0 maps to 1).
ring_capacity_for :: proc(min_capacity: u64) -> (capacity: u64, err: Ring_Error) {
    if !rtc.ring_capacity_request_ok(min_capacity) {
        return 0, .Capacity_Overflow
    }
    return rtc.ring_capacity_for(min_capacity), .None
}

// Bytes of backing storage needed for `min_capacity` slots of T.
ring_backing_bytes :: proc($T: typeid, min_capacity: u64) -> (bytes: u64, err: Ring_Error) {
    capacity, e := ring_capacity_for(min_capacity)
    if e != .None {
        return 0, e
    }
    size := u64(size_of(T))
    if size != 0 && capacity > u64(max(int)) / size {
        return 0, .Size_Overflow
    }
    return capacity * size, .None
}

// Prepare a ring. Requires quiescence: no endpoint may be in use. On error the
// ring is untouched. `start` seeds both logical counters (tests use it to
// exercise rollover; production uses zero).
ring_init_at :: proc(r: ^Ring($T), backing: []T, min_capacity: u64, start: u64) -> Ring_Error {
    capacity, e := ring_capacity_for(min_capacity)
    if e != .None {
        return e
    }
    size := u64(size_of(T))
    if size != 0 && capacity > u64(max(int)) / size {
        return .Size_Overflow
    }
    if u64(len(backing)) < capacity {
        return .Short_Backing
    }
    r.slots = backing[:int(capacity)]
    r.capacity = capacity
    r.mask = capacity - 1
    r.write_pos.value = start
    r.read_pos.value = start
    r.producer_closed.value = 0
    r.consumer_closed.value = 0
    return .None
}

ring_init :: proc(r: ^Ring($T), backing: []T, min_capacity: u64) -> Ring_Error {
    return ring_init_at(r, backing, min_capacity, 0)
}

ring_producer :: proc(r: ^Ring($T)) -> Producer(T) {
    return Producer(T){ring = r}
}

ring_consumer :: proc(r: ^Ring($T)) -> Consumer(T) {
    return Consumer(T){ring = r}
}

ring_capacity :: proc(r: ^Ring($T)) -> int {
    return int(r.capacity)
}

// ---------------------------------------------------------------- producer

// Push one value. On a full ring returns false and the caller keeps the value.
producer_try_push :: proc(p: Producer($T), value: T) -> bool {
    r := p.ring
    w := intrinsics.atomic_load_explicit(&r.write_pos.value, .Relaxed)
    rd := intrinsics.atomic_load_explicit(&r.read_pos.value, .Acquire)
    if rtc.ring_is_full(r.capacity, w, rd) {
        return false
    }
    r.slots[rtc.ring_slot(w, r.mask)] = value
    intrinsics.atomic_store_explicit(&r.write_pos.value, rtc.ring_advance(w, 1), .Release)
    return true
}

// Push the longest prefix of `src` that fits (one snapshot, <= 2 copies, one
// publication). Returns the number pushed.
producer_push_slice :: proc(p: Producer($T), src: []T) -> int {
    if len(src) == 0 {
        return 0
    }
    r := p.ring
    w := intrinsics.atomic_load_explicit(&r.write_pos.value, .Relaxed)
    rd := intrinsics.atomic_load_explicit(&r.read_pos.value, .Acquire)
    free := rtc.ring_free_space(r.capacity, w, rd)
    count := rtc.ring_transfer_count(u64(len(src)), free)
    if count == 0 {
        return 0
    }
    start := rtc.ring_slot(w, r.mask)
    first := rtc.ring_first_chunk(count, r.capacity, start)
    second := count - first
    copy(r.slots[int(start):int(start + first)], src[:int(first)])
    if second > 0 {
        copy(r.slots[:int(second)], src[int(first):int(count)])
    }
    intrinsics.atomic_store_explicit(&r.write_pos.value, rtc.ring_advance(w, count), .Release)
    return int(count)
}

producer_capacity :: proc(p: Producer($T)) -> int {
    return int(p.ring.capacity)
}

// Approximate occupancy as seen by the producer.
producer_len :: proc(p: Producer($T)) -> int {
    r := p.ring
    w := intrinsics.atomic_load_explicit(&r.write_pos.value, .Relaxed)
    rd := intrinsics.atomic_load_explicit(&r.read_pos.value, .Acquire)
    return int(rtc.ring_len(w, rd))
}

producer_free_space :: proc(p: Producer($T)) -> int {
    r := p.ring
    w := intrinsics.atomic_load_explicit(&r.write_pos.value, .Relaxed)
    rd := intrinsics.atomic_load_explicit(&r.read_pos.value, .Acquire)
    return int(rtc.ring_free_space(r.capacity, w, rd))
}

producer_is_empty :: proc(p: Producer($T)) -> bool {
    return producer_len(p) == 0
}

producer_is_full :: proc(p: Producer($T)) -> bool {
    return producer_free_space(p) == 0
}

// Release-publish end of production. The consumer may keep draining.
producer_close :: proc(p: Producer($T)) {
    intrinsics.atomic_store_explicit(&p.ring.producer_closed.value, 1, .Release)
}

// Advisory: has the consumer role closed?
producer_is_abandoned :: proc(p: Producer($T)) -> bool {
    return intrinsics.atomic_load_explicit(&p.ring.consumer_closed.value, .Acquire) != 0
}

// ---------------------------------------------------------------- consumer

// Pop one value; (zero, false) when empty (state unchanged).
consumer_try_pop :: proc(c: Consumer($T)) -> (value: T, ok: bool) {
    r := c.ring
    rd := intrinsics.atomic_load_explicit(&r.read_pos.value, .Relaxed)
    w := intrinsics.atomic_load_explicit(&r.write_pos.value, .Acquire)
    if rtc.ring_is_empty(w, rd) {
        return {}, false
    }
    value = r.slots[rtc.ring_slot(rd, r.mask)]
    intrinsics.atomic_store_explicit(&r.read_pos.value, rtc.ring_advance(rd, 1), .Release)
    return value, true
}

// Pop up to len(dst) values; the untouched suffix of dst is not written.
consumer_pop_slice :: proc(c: Consumer($T), dst: []T) -> int {
    if len(dst) == 0 {
        return 0
    }
    r := c.ring
    rd := intrinsics.atomic_load_explicit(&r.read_pos.value, .Relaxed)
    w := intrinsics.atomic_load_explicit(&r.write_pos.value, .Acquire)
    avail := rtc.ring_len(w, rd)
    count := rtc.ring_transfer_count(u64(len(dst)), avail)
    if count == 0 {
        return 0
    }
    start := rtc.ring_slot(rd, r.mask)
    first := rtc.ring_first_chunk(count, r.capacity, start)
    second := count - first
    copy(dst[:int(first)], r.slots[int(start):int(start + first)])
    if second > 0 {
        copy(dst[int(first):int(count)], r.slots[:int(second)])
    }
    intrinsics.atomic_store_explicit(&r.read_pos.value, rtc.ring_advance(rd, count), .Release)
    return int(count)
}

// Copy of the next value without consuming it.
consumer_peek :: proc(c: Consumer($T)) -> (value: T, ok: bool) {
    r := c.ring
    rd := intrinsics.atomic_load_explicit(&r.read_pos.value, .Relaxed)
    w := intrinsics.atomic_load_explicit(&r.write_pos.value, .Acquire)
    if rtc.ring_is_empty(w, rd) {
        return {}, false
    }
    return r.slots[rtc.ring_slot(rd, r.mask)], true
}

// Discard the prefix acquired in one snapshot (refills after it wait). If
// `visit` is non-nil it sees each discarded slot, oldest first, before the
// slots are released. Returns the count. Bounded by the capacity.
consumer_discard :: proc(c: Consumer($T), user: rawptr, visit: proc(user: rawptr, item: ^T)) -> int {
    r := c.ring
    rd := intrinsics.atomic_load_explicit(&r.read_pos.value, .Relaxed)
    w := intrinsics.atomic_load_explicit(&r.write_pos.value, .Acquire)
    avail := rtc.ring_len(w, rd)
    if avail == 0 {
        return 0
    }
    if visit != nil {
        for i in 0 ..< avail {
            visit(user, &r.slots[rtc.ring_slot(rtc.ring_advance(rd, i), r.mask)])
        }
    }
    intrinsics.atomic_store_explicit(&r.read_pos.value, rtc.ring_advance(rd, avail), .Release)
    return int(avail)
}

consumer_clear :: proc(c: Consumer($T)) -> int {
    return consumer_discard(c, nil, nil)
}

// Apply at most min(entry count, budget) values in FIFO order, handing each
// slot to `apply` by pointer (valid only during the call), then release them
// all with one publication. Values pushed after the entry snapshot wait for the
// next drain.
consumer_drain :: proc(c: Consumer($T), budget: int, user: rawptr, apply: proc(user: rawptr, item: ^T)) -> int {
    if budget <= 0 || apply == nil {
        return 0
    }
    r := c.ring
    rd := intrinsics.atomic_load_explicit(&r.read_pos.value, .Relaxed)
    w := intrinsics.atomic_load_explicit(&r.write_pos.value, .Acquire)
    count := rtc.ring_transfer_count(u64(budget), rtc.ring_len(w, rd))
    if count == 0 {
        return 0
    }
    for i in 0 ..< count {
        apply(user, &r.slots[rtc.ring_slot(rtc.ring_advance(rd, i), r.mask)])
    }
    intrinsics.atomic_store_explicit(&r.read_pos.value, rtc.ring_advance(rd, count), .Release)
    return int(count)
}

consumer_capacity :: proc(c: Consumer($T)) -> int {
    return int(c.ring.capacity)
}

consumer_len :: proc(c: Consumer($T)) -> int {
    r := c.ring
    rd := intrinsics.atomic_load_explicit(&r.read_pos.value, .Relaxed)
    w := intrinsics.atomic_load_explicit(&r.write_pos.value, .Acquire)
    return int(rtc.ring_len(w, rd))
}

consumer_free_space :: proc(c: Consumer($T)) -> int {
    return int(c.ring.capacity) - consumer_len(c)
}

consumer_is_empty :: proc(c: Consumer($T)) -> bool {
    return consumer_len(c) == 0
}

consumer_is_full :: proc(c: Consumer($T)) -> bool {
    return consumer_len(c) == int(c.ring.capacity)
}

consumer_close :: proc(c: Consumer($T)) {
    intrinsics.atomic_store_explicit(&c.ring.consumer_closed.value, 1, .Release)
}

// Advisory: has the producer role closed? Items may still be queued.
consumer_is_abandoned :: proc(c: Consumer($T)) -> bool {
    return intrinsics.atomic_load_explicit(&c.ring.producer_closed.value, .Acquire) != 0
}

// ---------------------------------------------------------------- inspection

// Read-only views for tests and models. Only valid while both roles are
// quiescent (no concurrent producer or consumer).
ring_inspect_counters :: proc(r: ^Ring($T)) -> (write: u64, read: u64) {
    return intrinsics.atomic_load_explicit(&r.write_pos.value, .Relaxed),
        intrinsics.atomic_load_explicit(&r.read_pos.value, .Relaxed)
}

ring_inspect_logical :: proc(r: ^Ring($T), logical_pos: u64) -> T {
    return r.slots[rtc.ring_slot(logical_pos, r.mask)]
}
