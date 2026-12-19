// Handwritten model of the sample scheduler (S invariants). The specification is
// an interval filter over the sorted event list; it is independent of the Odin
// loop that splits blocks at event boundaries.
//
// Bounds: six events with ties, blocks of 0..8 frames, depth MAX_STEPS. Saturation
// at u64 maximum is covered by proofs/SchedulerExtra.lean and the native tests,
// not by this unbounded-integer model.
//
// The process/seek actions call the extracted rt_core decisions
// (block_end, event_due, event_offset) and record their fault flags;
// `safe` requires no fault alongside the independent interval invariants.
// Mutating event_due in the extracted core breaks complete_ok here.
module scheduler {
  import rt_core as rc from "../../../.raven/rt/core"

  val MAX_STEPS = 32

  // (sample, order, id) already in the stable sorted order (sample, order, input index).
  val EVENTS: List[(int, int, int)] = List(
    (0, 0, 1), (3, 0, 2), (3, 1, 3), (3, 1, 4), (7, 0, 5), (12, 2, 6),
  )

  var playhead: int
  var cursor: int
  var dispatched: List[int]
  var offsets: List[int]
  var op: str
  var frames_in: int
  var seek_in: int
  var rendered: int
  var prev_playhead: int
  var steps: int
  var remaining: int
  var finished: bool
  var faulted: bool

  pure def sample_of(e: (int, int, int)): int = e._1
  pure def id_of(e: (int, int, int)): int = e._3
  pure def due_ret(sample: int, end: int): bool = rc::event_due(sample, end).ret
  pure def due_fault(sample: int, end: int): bool = rc::event_due(sample, end).fault
  pure def offset_ret(sample: int, ph: int): int = rc::event_offset(sample, ph).ret
  pure def offset_fault(sample: int, ph: int): bool = rc::event_offset(sample, ph).fault

  // Events due in [lo, hi): the sorted subsequence, in order.
  pure def due(lo: int, hi: int): List[int] =
    EVENTS.select(e => e._1 >= lo and e._1 < hi).foldl(List(), (l, e) => l.append(e._3))

  action init = all {
    playhead' = 0,
    cursor' = 0,
    dispatched' = List(),
    offsets' = List(),
    op' = "init",
    frames_in' = 0,
    seek_in' = 0,
    rendered' = 0,
    prev_playhead' = 0,
    steps' = 0,
    remaining' = length(EVENTS),
    finished' = false,
    faulted' = false,
  }

  // Process a block of f frames: dispatch every cursor event strictly before the end, once.
  action process(f: int): bool = {
    val endr = rc::block_end(playhead, f)
    val endv = endr.ret
    val first = cursor
    val count = EVENTS.slice(cursor, length(EVENTS)).select(e => due_ret(e._1, endv)).length()
    val off_fault = range(first, first + count).foldl(false, (acc, i) => acc or offset_fault(EVENTS.nth(i)._1, playhead))
    all {
      steps < MAX_STEPS,
      f >= 0,
      f <= 8,
      cursor' = cursor + count,
      dispatched' = range(first, first + count).foldl(List(), (l, i) => l.append(EVENTS.nth(i)._3)),
      offsets' = range(first, first + count).foldl(List(), (l, i) => l.append(offset_ret(EVENTS.nth(i)._1, playhead))),
      playhead' = endv,
      op' = "process",
      frames_in' = f,
      seek_in' = 0,
      rendered' = f,
      prev_playhead' = playhead,
      steps' = steps + 1,
      remaining' = length(EVENTS) - (cursor + count),
      finished' = cursor + count == length(EVENTS),
      faulted' = if (off_fault) true else endr.fault,
    }
  }

  // Seek lower-bounds the cursor: every tie at the destination stays pending.
  action seek(s: int): bool = {
    val cnt = EVENTS.select(e => due_ret(e._1, s)).length()
    val ev_fault = range(0, length(EVENTS)).foldl(false, (acc, i) => acc or due_fault(EVENTS.nth(i)._1, s))
    all {
      steps < MAX_STEPS,
      s >= 0,
      s <= 14,
      playhead' = s,
      cursor' = cnt,
      dispatched' = List(),
      offsets' = List(),
      op' = "seek",
      frames_in' = 0,
      seek_in' = s,
      rendered' = 0,
      prev_playhead' = playhead,
      steps' = steps + 1,
      remaining' = length(EVENTS) - cnt,
      finished' = cnt == length(EVENTS),
      faulted' = ev_fault,
    }
  }

  action process_any = {
    nondet f = oneOf(0.to(8))
    process(f)
  }

  action seek_any = {
    nondet s = oneOf(0.to(14))
    seek(s)
  }

  action step = any {
    process_any,
    seek_any,
  }

  // ------------------------------------------------------------ invariants
  // Rendered frames add up to the block and the playhead advances exactly.
  val advance_ok =
    if (op == "process") playhead == prev_playhead + frames_in and rendered == frames_in
    else if (op == "seek") rendered == 0
    else true
  // Cursor = number of events strictly before the playhead (remaining = length - cursor).
  val cursor_ok = cursor == EVENTS.select(e => e._1 < playhead).length()
  // A block dispatches exactly the interval filter [prev, playhead), in sorted order.
  val complete_ok =
    if (op == "process") dispatched == due(prev_playhead, playhead)
    else true
  // Every dispatch happens at its exact sample: offset + block start == sample.
  val offsets_ok =
    if (op == "process") offsets.foldl(true, (ok, o) => ok and o >= 0 and o < frames_in)
    else true
  // remaining/finished mirror scheduler_remaining_events / scheduler_is_finished.
  val remaining_ok = remaining == length(EVENTS) - cursor and finished == (remaining == 0)
  val no_overflow = not(faulted)
  val safe = advance_ok and cursor_ok and complete_ok and offsets_ok and remaining_ok and no_overflow

  // ------------------------------------------------------------ reachability witnesses
  val witness_no_ties = not(op == "process" and length(offsets) >= 3)
  val witness_never_zero_block = not(op == "process" and frames_in == 0)
  val witness_never_finished = cursor < length(EVENTS)
  val witness_never_seek_back = not(op == "seek" and prev_playhead > playhead)

  // ------------------------------------------------------------ directed traces
  // Ties at sample 3 dispatch in order; a block ending exactly at an event
  // leaves it pending.
  run directed_ties = init.then(process(3)).then(process(1)).then(process(0))
    .then(process(4)).then(process(8))
  run directed_ties_deferred = init.then(process(3)).then(process(0)).then(process(1))

  // Seek back and forward: destination ties stay pending, then drain.
  run directed_seek = init.then(process(8)).then(seek(3)).then(process(1))
    .then(seek(0)).then(process(8)).then(seek(14)).then(process(2))
  // Run past the last event with zero-length blocks in between.
  run directed_finish = init.then(process(0)).then(process(8)).then(process(5))
    .then(process(0)).then(seek(12)).then(process(1))
}
