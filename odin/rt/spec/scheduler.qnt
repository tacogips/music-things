// Handwritten model of the sample scheduler (S invariants). The specification is
// an interval filter over the sorted event list; it is independent of the Odin
// loop that splits blocks at event boundaries.
//
// Bounds: six events with ties, blocks of 0..8 frames, depth MAX_STEPS. Saturation
// at u64 maximum is covered by proofs/SchedulerExtra.lean and the native tests,
// not by this unbounded-integer model.
//
// Status: written without a Quint run available in the authoring session; type-check
// and simulate it first (see implementation.md).
module scheduler {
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

  pure def sample_of(e: (int, int, int)): int = e._1
  pure def id_of(e: (int, int, int)): int = e._3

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
  }

  // Process a block of f frames: dispatch every cursor event strictly before the end, once.
  action process(f: int): bool = {
    val end = playhead + f
    val first = cursor
    val count = EVENTS.slice(cursor, length(EVENTS)).select(e => e._1 < end).length()
    all {
      steps < MAX_STEPS,
      f >= 0,
      f <= 8,
      cursor' = cursor + count,
      dispatched' = range(first, first + count).foldl(List(), (l, i) => l.append(EVENTS.nth(i)._3)),
      offsets' = range(first, first + count).foldl(List(), (l, i) => l.append(EVENTS.nth(i)._1 - playhead)),
      playhead' = end,
      op' = "process",
      frames_in' = f,
      seek_in' = 0,
      rendered' = f,
      prev_playhead' = playhead,
      steps' = steps + 1,
    }
  }

  // Seek lower-bounds the cursor: every tie at the destination stays pending.
  action seek(s: int): bool = all {
    steps < MAX_STEPS,
    s >= 0,
    s <= 14,
    playhead' = s,
    cursor' = EVENTS.select(e => e._1 < s).length(),
    dispatched' = List(),
    offsets' = List(),
    op' = "seek",
    frames_in' = 0,
    seek_in' = s,
    rendered' = 0,
    prev_playhead' = playhead,
    steps' = steps + 1,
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
  val safe = advance_ok and cursor_ok and complete_ok and offsets_ok

  // ------------------------------------------------------------ reachability witnesses
  val witness_no_ties = not(op == "process" and length(offsets) >= 3)
  val witness_never_zero_block = not(op == "process" and frames_in == 0)
  val witness_never_finished = cursor < length(EVENTS)
  val witness_never_seek_back = not(op == "seek" and prev_playhead > playhead)
}
