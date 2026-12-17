// Handwritten model of the SPSC ring (R invariants). Independent of the Odin
// source: the FIFO list `model` is the specification, `slots`/`w`/`r` mirror the
// production counters and slot storage.  Bulk transfer counts, slot selection
// and first-chunk fault flags call the extracted rt_core decisions (see
// .raven/rt/core.qnt); `safe` requires no fault alongside the FIFO invariants.
//
// Bounds: capacity 4, counters modulo 32 and seeded near rollover. The native
// ring uses modulo 2^64 with capacity <= 2^62; the equivalence of wrapped
// distance and masked slots for arbitrary values is proved in
// proofs/RingExtra.lean (wrapped_distance, slot_stable_across_rollover,
// wrapped_free_slot_disjoint). Depth is limited by MAX_STEPS.  The replay
// driver maps seeds >= 28 to production counters near 2^64 so seeded traces
// cross the real u64 rollover while counters compared modulo 32 agree.
module ring {
  import rt_core as rc from "../../../.raven/rt/core"

  val CAP = 4
  val MOD = 32
  val MAX_STEPS = 32

  var w: int
  var r: int
  var slots: int -> int
  var model: List[int]
  var prev_model: List[int]
  var next_id: int
  var op: str
  var accepted: int
  var n_in: int
  var out: List[int]
  var rejected_push: bool
  var wrapped: bool
  var steps: int
  var prod_closed: bool
  var cons_closed: bool
  var abandoned_p: bool
  var abandoned_c: bool
  var faulted: bool

  pure def dist(wp: int, rp: int): int = (wp - rp + MOD) % MOD
  pure def slot(p: int): int = p % CAP
  pure def imin(a: int, b: int): int = if (a < b) a else b
  pure def chunk_fault(count: int, start: int): bool = rc::ring_first_chunk(count, CAP, start).fault

  action init_at(seed: int): bool = all {
    w' = seed,
    r' = seed,
    slots' = 0.to(CAP - 1).mapBy(i => -1),
    model' = List(),
    prev_model' = List(),
    next_id' = 0,
    op' = "init",
    n_in' = 0,
    accepted' = 0,
    out' = List(),
    rejected_push' = false,
    wrapped' = false,
    steps' = 0,
    prod_closed' = false,
    cons_closed' = false,
    abandoned_p' = false,
    abandoned_c' = false,
    faulted' = false,
  }

  action init = {
    nondet seed = oneOf(Set(0, 1, 28, 30, 31))
    init_at(seed)
  }

  // Push one value: rejected (state unchanged, value retained by the caller) when full.
  action push_one = all {
    steps < MAX_STEPS,
    if (dist(w, r) < CAP) all {
      slots' = slots.set(slot(w), next_id),
      w' = (w + 1) % MOD,
      model' = model.append(next_id),
      next_id' = next_id + 1,
      accepted' = 1,
      rejected_push' = rejected_push,
      wrapped' = (wrapped or ((w + 1) % MOD < w)),
    } else all {
      slots' = slots,
      w' = w,
      model' = model,
      next_id' = next_id,
      accepted' = 0,
      rejected_push' = true,
      wrapped' = wrapped,
    },
    r' = r,
    prev_model' = model,
    out' = List(),
    op' = "push",
    n_in' = 0,
    steps' = steps + 1,
    prod_closed' = prod_closed,
    cons_closed' = cons_closed,
    abandoned_p' = cons_closed,
    abandoned_c' = prod_closed,
    faulted' = false,
  }

  // Push the maximal prefix of n values from one snapshot.
  action push_bulk(n: int): bool = {
    val count = rc::ring_transfer_count(n, CAP - dist(w, r)).ret
    all {
      steps < MAX_STEPS,
      n >= 0,
      n <= 6,
      slots' = range(0, count).foldl(slots, (m, i) => m.set(slot(w + i), next_id + i)),
      w' = (w + count) % MOD,
      model' = model.concat(range(0, count).foldl(List(), (l, i) => l.append(next_id + i))),
      next_id' = next_id + count,
      accepted' = count,
      r' = r,
      prev_model' = model,
      out' = List(),
      rejected_push' = (rejected_push or (count < n)),
      op' = "push_bulk",
      n_in' = n,
      wrapped' = (wrapped or ((w + count) % MOD < w)),
      steps' = steps + 1,
      prod_closed' = prod_closed,
      cons_closed' = cons_closed,
      abandoned_p' = cons_closed,
      abandoned_c' = prod_closed,
      faulted' = chunk_fault(count, slot(w)),
    }
  }

  action pop_one = all {
    steps < MAX_STEPS,
    if (dist(w, r) > 0) all {
      out' = List(slots.get(slot(r))),
      r' = (r + 1) % MOD,
      model' = model.tail(),
      accepted' = 1,
    } else all {
      out' = List(),
      r' = r,
      model' = model,
      accepted' = 0,
    },
    w' = w,
    slots' = slots,
    next_id' = next_id,
    prev_model' = model,
    rejected_push' = rejected_push,
    op' = "pop",
    n_in' = 0,
    wrapped' = wrapped,
    steps' = steps + 1,
    prod_closed' = prod_closed,
    cons_closed' = cons_closed,
    abandoned_p' = cons_closed,
    abandoned_c' = prod_closed,
    faulted' = false,
  }

  action pop_bulk(n: int): bool = {
    val count = rc::ring_transfer_count(n, dist(w, r)).ret
    all {
      steps < MAX_STEPS,
      n >= 0,
      n <= 6,
      out' = range(0, count).foldl(List(), (l, i) => l.append(slots.get(slot(r + i)))),
      r' = (r + count) % MOD,
      model' = model.slice(count, length(model)),
      accepted' = count,
      w' = w,
      slots' = slots,
      next_id' = next_id,
      prev_model' = model,
      rejected_push' = rejected_push,
      op' = "pop_bulk",
      n_in' = n,
      wrapped' = wrapped,
      steps' = steps + 1,
      prod_closed' = prod_closed,
      cons_closed' = cons_closed,
      abandoned_p' = cons_closed,
      abandoned_c' = prod_closed,
      faulted' = chunk_fault(count, slot(r)),
    }
  }

  // Peek copies the head without advancing.
  action peek = all {
    steps < MAX_STEPS,
    out' = if (dist(w, r) > 0) List(slots.get(slot(r))) else List(),
    accepted' = if (dist(w, r) > 0) 1 else 0,
    w' = w,
    r' = r,
    slots' = slots,
    model' = model,
    prev_model' = model,
    next_id' = next_id,
    rejected_push' = rejected_push,
    op' = "peek",
    n_in' = 0,
    wrapped' = wrapped,
    steps' = steps + 1,
    prod_closed' = prod_closed,
    cons_closed' = cons_closed,
    abandoned_p' = cons_closed,
    abandoned_c' = prod_closed,
    faulted' = false,
  }

  // Consumer clear discards exactly the acquired prefix.
  action clear = all {
    steps < MAX_STEPS,
    r' = w,
    model' = List(),
    out' = List(),
    accepted' = dist(w, r),
    w' = w,
    slots' = slots,
    next_id' = next_id,
    prev_model' = model,
    rejected_push' = rejected_push,
    op' = "clear",
    n_in' = 0,
    wrapped' = wrapped,
    steps' = steps + 1,
    prod_closed' = prod_closed,
    cons_closed' = cons_closed,
    abandoned_p' = cons_closed,
    abandoned_c' = prod_closed,
    faulted' = chunk_fault(dist(w, r), slot(r)),
  }

  // Budgeted drain: apply at most n queued values (recorded in `out`), then
  // release them all. Works after producer close (items may still drain).
  action drain(n: int): bool = {
    val count = rc::ring_transfer_count(n, dist(w, r)).ret
    all {
      steps < MAX_STEPS,
      n >= 0,
      n <= 6,
      out' = range(0, count).foldl(List(), (l, i) => l.append(slots.get(slot(r + i)))),
      r' = (r + count) % MOD,
      model' = model.slice(count, length(model)),
      accepted' = count,
      w' = w,
      slots' = slots,
      next_id' = next_id,
      prev_model' = model,
      rejected_push' = rejected_push,
      op' = "drain",
      n_in' = n,
      wrapped' = wrapped,
      steps' = steps + 1,
      prod_closed' = prod_closed,
      cons_closed' = cons_closed,
      abandoned_p' = cons_closed,
      abandoned_c' = prod_closed,
      faulted' = chunk_fault(count, slot(r)),
    }
  }

  // Discard visits every acquired value (recorded in `out`), then releases.
  action discard = all {
    steps < MAX_STEPS,
    out' = model,
    accepted' = dist(w, r),
    r' = w,
    model' = List(),
    w' = w,
    slots' = slots,
    next_id' = next_id,
    prev_model' = model,
    rejected_push' = rejected_push,
    op' = "discard",
    n_in' = 0,
    wrapped' = wrapped,
    steps' = steps + 1,
    prod_closed' = prod_closed,
    cons_closed' = cons_closed,
    abandoned_p' = cons_closed,
    abandoned_c' = prod_closed,
    faulted' = chunk_fault(dist(w, r), slot(r)),
  }

  action producer_close = all {
    steps < MAX_STEPS,
    prod_closed' = true,
    cons_closed' = cons_closed,
    abandoned_p' = cons_closed,
    abandoned_c' = true,
    w' = w,
    r' = r,
    slots' = slots,
    model' = model,
    prev_model' = model,
    next_id' = next_id,
    rejected_push' = rejected_push,
    op' = "producer_close",
    n_in' = 0,
    out' = List(),
    accepted' = 0,
    wrapped' = wrapped,
    steps' = steps + 1,
    faulted' = false,
  }

  action consumer_close = all {
    steps < MAX_STEPS,
    cons_closed' = true,
    prod_closed' = prod_closed,
    abandoned_p' = true,
    abandoned_c' = prod_closed,
    w' = w,
    r' = r,
    slots' = slots,
    model' = model,
    prev_model' = model,
    next_id' = next_id,
    rejected_push' = rejected_push,
    op' = "consumer_close",
    n_in' = 0,
    out' = List(),
    accepted' = 0,
    wrapped' = wrapped,
    steps' = steps + 1,
    faulted' = false,
  }

  action push_bulk_any = {
    nondet n = oneOf(0.to(6))
    push_bulk(n)
  }

  action pop_bulk_any = {
    nondet n = oneOf(0.to(6))
    pop_bulk(n)
  }

  action drain_any = {
    nondet n = oneOf(0.to(6))
    drain(n)
  }

  action step = any {
    push_one,
    push_bulk_any,
    pop_one,
    pop_bulk_any,
    peek,
    clear,
    drain_any,
    discard,
    producer_close,
    consumer_close,
  }

  // ------------------------------------------------------------ invariants
  // Occupancy is the wrapped distance and never exceeds the capacity.
  val len_ok = dist(w, r) == length(model) and length(model) <= CAP
  // Every queued value sits in the slot selected by its logical position.
  val content_ok = 0.to(length(model) - 1).forall(i => slots.get(slot(r + i)) == model.nth(i))
  // Pop/drain/discard return exactly the oldest values in FIFO order; peek the head; push/clear/close return nothing.
  val fifo_ok =
    if (op == "pop" or op == "pop_bulk" or op == "drain") out == prev_model.slice(0, accepted)
    else if (op == "discard") out == prev_model and accepted == length(prev_model)
    else if (op == "peek") out == prev_model.slice(0, accepted) and accepted <= 1
    else out == List()
  // Sequence numbers are consecutive: lost or duplicated values show up here.
  val ids_ok = 0.to(length(model) - 2).forall(i => model.nth(i + 1) == model.nth(i) + 1)
  // Counters stay in range.
  val range_ok = w >= 0 and w < MOD and r >= 0 and r < MOD
  // Close flags are monotonic by construction; abandonment mirrors the peer flag.
  val close_ok = abandoned_p == cons_closed and abandoned_c == prod_closed
  val no_overflow = not(faulted)
  val safe = len_ok and content_ok and fifo_ok and ids_ok and range_ok and close_ok and no_overflow

  // ------------------------------------------------------------ reachability witnesses
  // Each is deliberately violated: `quint run --invariant <name>` must find a trace.
  val witness_not_full = dist(w, r) != CAP
  val witness_not_rejected = not(rejected_push)
  val witness_no_rollover = not(wrapped)
  val witness_never_pops_bulk = op != "pop_bulk" or accepted < 2
  val witness_never_producer_closes = not(prod_closed)
  val witness_never_consumer_closes = not(cons_closed)
  val witness_never_drains = op != "drain" or accepted < 2
  val witness_never_discards = op != "discard"

  // ------------------------------------------------------------ directed traces
  // Fixed action sequences (no randomness), run by `quint test` and replayed
  // against production Odin. Rollover: counters cross MOD, a bulk push is
  // truncated at capacity, bulk pop drains across the wrap, then clear.
  run directed_rollover = init_at(31).then(push_bulk(3)).then(pop_bulk(2))
    .then(push_bulk(4)).then(peek).then(pop_bulk(6)).then(clear)
  // Full ring: a push is rejected without changing state, one pop frees a slot.
  run directed_full = init_at(0).then(push_one).then(push_one).then(push_one)
    .then(push_one).then(push_one).then(pop_one).then(push_one).then(clear).then(pop_one)
  // Wrap at the slot boundary with single and bulk pops.
  run directed_wrap = init_at(30).then(push_bulk(4)).then(pop_one).then(pop_one)
    .then(push_bulk(2)).then(pop_bulk(4)).then(pop_bulk(1))
  // Producer close permits draining the remaining items; discard visits all.
  run directed_close_drain = init_at(0).then(push_bulk(3)).then(producer_close)
    .then(pop_bulk(1)).then(drain(2)).then(consumer_close).then(push_bulk(2)).then(discard).then(pop_one)
  // Budgeted drain near rollover: partial drains, zero budget, then discard.
  run directed_drain_budget = init_at(30).then(push_bulk(4)).then(drain(1)).then(drain(0))
    .then(drain(6)).then(push_one).then(discard)
}
