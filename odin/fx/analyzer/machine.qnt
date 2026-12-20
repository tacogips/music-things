// Silent spectrogram: each post-state records the input and the current write
// span [write_start, write_end). Replay reconstructs external cells from spans;
// reset and rejection produce empty spans and leave the external cursor intact.
module machine {
  type State = { op: str, size: int, valid: bool, slot: int, history: int, clamped: int,
    write_start: int, write_end: int, cursor: int, cursor_written: bool,
    previous_slot: int, previous_history: int, previous_clamped: int, previous_cursor: int }
  var s: State
  action init = s' = { op: "init", size: 0, valid: true, slot: 0, history: 0, clamped: 0,
    write_start: 0, write_end: 0, cursor: -1, cursor_written: false,
    previous_slot: 0, previous_history: 0, previous_clamped: 0, previous_cursor: -1 }
  action process(count: int, valid: bool): bool = {
    val start = s.slot * 32
    val end = if (count < start) start else if (count < start + 32) count else start + 32
    s' = { op: "process", size: count, valid: valid,
      slot: if (valid) (s.slot + 1) % 16 else s.slot,
      history: if (valid) (s.history + 1) % 512 else s.history,
      clamped: s.clamped + (if (valid and count < 513) 1 else 0),
      write_start: start, write_end: if (valid) end else start,
      cursor: if (valid and count == 513) s.slot else s.cursor,
      cursor_written: valid and count == 513,
      previous_slot: s.slot, previous_history: s.history, previous_clamped: s.clamped, previous_cursor: s.cursor }
  }
  action step = {
    nondet count = Set(0, 1, 32, 512, 513).oneOf()
    nondet valid = Set(true, false).oneOf()
    process(count, valid)
  }
  action reset = s' = { ...s, op: "reset", size: 0, valid: true, slot: 0, history: 0, clamped: 0,
    write_start: 0, write_end: 0, cursor_written: false,
    previous_slot: s.slot, previous_history: s.history, previous_clamped: s.clamped, previous_cursor: s.cursor }
  action advance = any { step, reset }
  val bounds = s.slot >= 0 and s.slot < 16 and s.history >= 0 and s.history < 512
  val clipping = s.op != "process" or (s.write_start == s.previous_slot * 32 and
    s.write_end >= s.write_start and s.write_end <= s.write_start + 32 and
    (s.write_end == s.write_start or s.write_end <= s.size))
  val cursorSafety = if (s.cursor_written) s.op == "process" and s.valid and s.size == 513 and s.cursor == s.previous_slot
    else s.cursor == s.previous_cursor
  val rejection = s.op != "process" or s.valid or (s.slot == s.previous_slot and s.history == s.previous_history and
    s.clamped == s.previous_clamped and s.write_end == s.write_start and not(s.cursor_written))
  val resetSafety = s.op != "reset" or (s.slot == 0 and s.history == 0 and s.clamped == 0 and
    s.write_end == s.write_start and s.cursor == s.previous_cursor)
  val advancement = s.op != "process" or not(s.valid) or (s.slot == (s.previous_slot + 1) % 16 and
    s.history == (s.previous_history + 1) % 512 and s.clamped == s.previous_clamped + (if (s.size < 513) 1 else 0))
  val invariant = bounds and clipping and cursorSafety and rejection and resetSafety and advancement
  run rejectionRetryTest = init.then(process(513, false)).expect(rejection and s.slot == 0)
    .then(process(513, true)).expect(s.cursor == 0 and s.slot == 1)
  run resetPreservesTest = init.then(process(513, true)).then(reset).expect(resetSafety and s.cursor == 0)
    .then(process(1, true)).expect(s.cursor == 0 and s.write_end == 1)
  run wrapTest = init
    .then(process(513, true)).then(process(513, true)).then(process(513, true)).then(process(513, true))
    .then(process(513, true)).then(process(513, true)).then(process(513, true)).then(process(513, true))
    .then(process(513, true)).then(process(513, true)).then(process(513, true)).then(process(513, true))
    .then(process(513, true)).then(process(513, true)).then(process(513, true)).then(process(513, true))
    .expect(s.slot == 0 and s.cursor == 15).then(process(513, true)).expect(s.cursor == 0 and s.slot == 1)
  run directedReplayTest = init
    .then(process(513, true))
    .then(process(513, true))
    .then(process(513, true))
    .then(process(513, true))
    .then(process(513, true))
    .then(process(513, true))
    .then(process(513, true))
    .then(process(513, true))
    .then(process(513, true))
    .then(process(513, true))
    .then(process(513, true))
    .then(process(513, true))
    .then(process(513, true))
    .then(process(513, true))
    .then(process(513, true))
    .then(process(513, true))
    .then(process(513, true))
    .then(process(1, true)).then(process(513, false)).then(reset)
    .then(process(1, true)).then(process(513, true)).expect(invariant)
}
