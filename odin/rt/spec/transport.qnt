// `m100` is the musical position in speed-1 frames x 100.  Commands are
// either applied directly (cmd_*) or queued into a bounded model queue
// (queue_cmd/drain) mirroring the production Transport_Command ring.
// Loop wrapping, trainer steps and loop activation call the extracted
// rt_core decisions and record fault flags (`safe` requires no fault).
module transport {
  import rt_core as rc from "../../../.raven/rt/core"

  val MAX_STEPS = 32
  val QUEUE_CAP = 4
  // (tick, order, id, kind, channel, note); kind 0=on, 1=off, 2=other.
  val EVENTS: List[(int, int, int, int, int, int)] = List(
    (0, 0, 1, 0, 0, 60),
    (3, 0, 2, 0, 0, 64),
    (3, 1, 3, 1, 0, 64),
    (7, 0, 4, 1, 0, 60),
    (10, 0, 5, 0, 1, 60),
    (15, 0, 6, 2, 0, 0),
    (18, 0, 7, 0, 0, 60)
  )

  var m100: int
  var prev_m100: int
  var cursor: int
  var prev_cursor: int
  var playing: bool
  var pending: bool
  var loop_on: bool
  var loop_start: int
  var loop_end: int
  var pass: int
  var speed_bps: int
  var speed_in: int
  var trainer_on: bool
  var policy: int
  var notes: List[int]
  var dispatched: List[int]
  var offsets: List[int]
  var releases: List[int]
  var release_offs: List[int]
  var rendered: int
  var elapsed: int
  var prev_elapsed: int
  var queue: List[int]
  var op: str
  var frames_in: int
  var cmd_in: int
  var seek_in: int
  var aux_in: int
  var steps: int
  var faulted: bool
  var tie_seen: bool

  pure def imin(a: int, b: int): int = if (a < b) a else b
  pure def imax(a: int, b: int): int = if (a > b) a else b
  pure def ev_tick(i: int): int = EVENTS.nth(i)._1
  pure def ev_m100(i: int): int = EVENTS.nth(i)._1 * 5000
  pure def key_of(ch: int, note: int): int = ch * 128 + note
  pure def in_list(x: int, l: List[int]): bool = l.foldl(false, (acc, y) => acc or y == x)
  // Sorted insertion via filter on the existing sorted list: rebuild by
  // taking elements < k, then k, then elements > k (list stays sorted).
  pure def insert_sorted(k: int, l: List[int]): List[int] =
    if (in_list(k, l)) l
    else l.select(y => y < k).append(k).concat(l.select(y => y > k))
  pure def remove_key(k: int, l: List[int]): List[int] = l.select(y => y != k)
  pure def apply_note(l: List[int], kind: int, ch: int, note: int): List[int] =
    if (kind == 0) insert_sorted(key_of(ch, note), l)
    else if (kind == 1) remove_key(key_of(ch, note), l)
    else l
  // Notes sounding strictly before `tick` (the seek destination fold).
  pure def notes_at_tick(tick: int): List[int] =
    range(0, length(EVENTS)).foldl(List(), (acc, i) =>
      if (ev_tick(i) < tick) apply_note(acc, EVENTS.nth(i)._4, EVENTS.nth(i)._5, EVENTS.nth(i)._6) else acc)
  pure def lower_bound(tick: int): int =
    range(0, length(EVENTS)).foldl(0, (acc, i) => if (ev_tick(i) < tick) acc + 1 else acc)
  pure def diff_keys(a: List[int], b: List[int]): List[int] =
    a.select(x => not(in_list(x, b)))
  pure def trainer_bps(p: int): int = imin(50 + rc::trainer_steps(p, 1).ret * 50, 100)

  // Transport state threaded through one block.
  type TState = {
    m100: int,
    cursor: int,
    notes: List[int],
    bps: int,
    pass: int,
    pending: bool,
    disp: List[int],
    offs: List[int],
    rels: List[int],
    rel_offs: List[int],
    tie: bool,
    faulted: bool,
  }

  pure def do_wrap(st: TState, off: int, ls: int, le: int, pol: int, trainer: bool): TState = {
    val wr = rc::loop_wrap_tick(ls, le, le)
    val target = notes_at_tick(ls)
    val rel = if (pol == 0) diff_keys(st.notes, target) else st.notes
    val kept = if (pol == 0) st.notes.select(x => in_list(x, target)) else List()
    val new_pass = st.pass + 1
    { ...st,
      m100: ls * 5000,
      cursor: lower_bound(ls),
      notes: kept,
      bps: if (trainer) trainer_bps(new_pass) else st.bps,
      pass: new_pass,
      pending: false,
      rels: st.rels.concat(rel),
      rel_offs: st.rel_offs.concat(range(0, length(rel)).foldl(List(), (acc, _i) => acc.append(off))),
      faulted: st.faulted or wr.fault }
  }

  pure def dispatch_due(st: TState, off: int): TState =
    range(0, length(EVENTS)).foldl(st, (acc, i) =>
      if (i == acc.cursor and 2 * (ev_m100(i) - acc.m100) < acc.bps) {
        ...acc,
        cursor: acc.cursor + 1,
        notes: apply_note(acc.notes, EVENTS.nth(i)._4, EVENTS.nth(i)._5, EVENTS.nth(i)._6),
        disp: acc.disp.append(EVENTS.nth(i)._3),
        offs: acc.offs.append(off),
        tie: acc.tie or (length(acc.offs) > 0 and acc.offs.nth(length(acc.offs) - 1) == off),
      } else acc)

  pure def frame_step(st: TState, f: int, frames: int, ls: int, le: int, loop_on: bool, pol: int, trainer: bool): TState = {
    val target = le * 5000
    val applies = loop_on and (st.pending or st.m100 < target)
    // Tick spacing 5000 exceeds the largest step (400). All earlier
    // events have fired before a wrap, even at the fastest speed.
    val now = applies and (st.pending or 2 * (target - st.m100) < st.bps)
    val base = if (now) do_wrap(st, f, ls, le, pol, trainer) else st
    val fired = dispatch_due(base, f)
    val advanced = fired.m100 + fired.bps
    { ...fired, m100: advanced,
      pending: applies and 2 * (target - advanced) < fired.bps }
  }

  pure def run_block(m0: int, cur0: int, notes0: List[int], bps0: int, pass0: int,
      pend0: bool, frames: int, ls: int, le: int, loop_on: bool, pol: int, trainer: bool,
      tie0: bool): TState = {
    val init: TState = {
      m100: m0, cursor: cur0, notes: notes0, bps: bps0, pass: pass0, pending: pend0,
      disp: List(), offs: List(), rels: List(), rel_offs: List(), tie: tie0, faulted: false,
    }
    range(0, frames).foldl(init, (st, f) => frame_step(st, f, frames, ls, le, loop_on, pol, trainer))
  }

  action init = all {
    m100' = 0,
    prev_m100' = 0,
    cursor' = 0,
    prev_cursor' = 0,
    playing' = false,
    pending' = false,
    loop_on' = false,
    loop_start' = 0,
    loop_end' = 0,
    pass' = 0,
    speed_bps' = 100,
    speed_in' = 100,
    trainer_on' = false,
    policy' = 0,
    notes' = List(),
    dispatched' = List(),
    offsets' = List(),
    releases' = List(),
    release_offs' = List(),
    rendered' = 0,
    elapsed' = 0,
    prev_elapsed' = 0,
    queue' = List(),
    op' = "init",
    aux_in' = -1,
    frames_in' = 0,
    cmd_in' = -1,
    seek_in' = 0,
    steps' = 0,
    faulted' = false,
    tie_seen' = false,
  }

  // Common assignments for non-process actions. Seek semantics for a tick.
  pure def seek_fields(tick: int, pol: int, held: List[int]): (List[int], List[int], int, int) = {
    val target = notes_at_tick(tick)
    val rel = if (pol == 0) diff_keys(held, target) else held
    val kept = if (pol == 0) held.select(x => in_list(x, target)) else List()
    (rel, kept, lower_bound(tick), tick * 5000)
  }

  action cmd_play = all {
    steps < MAX_STEPS,
    playing' = true,
    dispatched' = List(),
    offsets' = List(),
    releases' = List(),
    release_offs' = List(),
    rendered' = 0,
    op' = "cmd_play",
    aux_in' = -1,
    cmd_in' = 0,
    frames_in' = 0,
    faulted' = false,
    steps' = steps + 1,
    m100' = m100,
    prev_m100' = m100,
    cursor' = cursor,
    prev_cursor' = cursor,
    pending' = pending,
    loop_on' = loop_on,
    loop_start' = loop_start,
    loop_end' = loop_end,
    pass' = pass,
    speed_bps' = speed_bps,
    speed_in' = speed_in,
    trainer_on' = trainer_on,
    policy' = policy,
    notes' = notes,
    elapsed' = elapsed,
    prev_elapsed' = elapsed,
    queue' = queue,
    seek_in' = seek_in,
    tie_seen' = tie_seen,
  }

  action cmd_pause = all {
    steps < MAX_STEPS,
    playing' = false,
    dispatched' = List(),
    offsets' = List(),
    releases' = notes,
    release_offs' = range(0, length(notes)).foldl(List(), (acc, _i) => acc.append(0)),
    notes' = List(),
    rendered' = 0,
    op' = "cmd_pause",
    aux_in' = -1,
    cmd_in' = 1,
    frames_in' = 0,
    faulted' = false,
    steps' = steps + 1,
    m100' = m100,
    prev_m100' = m100,
    cursor' = cursor,
    prev_cursor' = cursor,
    pending' = pending,
    loop_on' = loop_on,
    loop_start' = loop_start,
    loop_end' = loop_end,
    pass' = pass,
    speed_bps' = speed_bps,
    speed_in' = speed_in,
    trainer_on' = trainer_on,
    policy' = policy,
    elapsed' = elapsed,
    prev_elapsed' = elapsed,
    queue' = queue,
    seek_in' = seek_in,
    tie_seen' = tie_seen,
  }

  action cmd_stop = all {
    steps < MAX_STEPS,
    playing' = false,
    dispatched' = List(),
    offsets' = List(),
    releases' = notes,
    release_offs' = range(0, length(notes)).foldl(List(), (acc, _i) => acc.append(0)),
    notes' = List(),
    rendered' = 0,
    cursor' = 0,
    pass' = 0,
    speed_bps' = if (trainer_on) trainer_bps(0) else speed_bps,
    m100' = 0,
    pending' = false,
    op' = "cmd_stop",
    aux_in' = -1,
    cmd_in' = 2,
    frames_in' = 0,
    faulted' = false,
    steps' = steps + 1,
    prev_m100' = m100,
    prev_cursor' = cursor,
    loop_on' = loop_on,
    loop_start' = loop_start,
    loop_end' = loop_end,
    speed_in' = speed_in,
    trainer_on' = trainer_on,
    policy' = policy,
    elapsed' = elapsed,
    prev_elapsed' = elapsed,
    queue' = queue,
    seek_in' = seek_in,
    tie_seen' = tie_seen,
  }

  action seek(tick: int): bool = {
    val sf = seek_fields(tick, policy, notes)
    all {
      steps < MAX_STEPS,
      tick >= 0,
      tick <= 25,
      releases' = sf._1,
      notes' = sf._2,
      cursor' = sf._3,
      m100' = sf._4,
      pending' = false,
      dispatched' = List(),
      offsets' = List(),
      release_offs' = range(0, length(sf._1)).foldl(List(), (acc, _i) => acc.append(0)),
      rendered' = 0,
      op' = "seek",
    aux_in' = -1,
      seek_in' = tick,
      cmd_in' = -1,
      frames_in' = 0,
      faulted' = false,
      steps' = steps + 1,
      prev_m100' = m100,
      prev_cursor' = cursor,
      playing' = playing,
      loop_on' = loop_on,
      loop_start' = loop_start,
      loop_end' = loop_end,
      pass' = pass,
      speed_bps' = speed_bps,
      speed_in' = speed_in,
      trainer_on' = trainer_on,
      policy' = policy,
      elapsed' = elapsed,
      prev_elapsed' = elapsed,
      queue' = queue,
      tie_seen' = tie_seen,
    }
  }

  action set_loop(start: int, end: int, en: bool): bool = {
    val act = rc::loop_is_active(en, start, end)
    all {
      steps < MAX_STEPS,
      loop_on' = act.ret,
      loop_start' = start,
      loop_end' = end,
      pending' = false,
      faulted' = act.fault,
      dispatched' = List(),
      offsets' = List(),
      releases' = List(),
      release_offs' = List(),
      rendered' = 0,
      op' = "set_loop",
      aux_in' = if (en) 1 else 0,
      seek_in' = start,
      cmd_in' = end,
      frames_in' = 0,
      steps' = steps + 1,
      m100' = m100,
      prev_m100' = m100,
      cursor' = cursor,
      prev_cursor' = cursor,
      playing' = playing,
      pass' = pass,
      speed_bps' = speed_bps,
      speed_in' = speed_in,
      trainer_on' = trainer_on,
      policy' = policy,
      notes' = notes,
      elapsed' = elapsed,
      prev_elapsed' = elapsed,
      queue' = queue,
      tie_seen' = tie_seen,
    }
  }

  action set_speed(bps: int): bool = all {
    steps < MAX_STEPS,
    bps == 50 or bps == 100 or bps == 200 or bps == 400,
    speed_bps' = bps,
    speed_in' = bps,
    dispatched' = List(),
    offsets' = List(),
    releases' = List(),
    release_offs' = List(),
    rendered' = 0,
    op' = "set_speed",
    aux_in' = -1,
    frames_in' = 0,
    cmd_in' = -1,
    faulted' = false,
    steps' = steps + 1,
    m100' = m100,
    prev_m100' = m100,
    cursor' = cursor,
    prev_cursor' = cursor,
    playing' = playing,
    pending' = pending,
    loop_on' = loop_on,
    loop_start' = loop_start,
    loop_end' = loop_end,
    pass' = pass,
    trainer_on' = trainer_on,
    policy' = policy,
    notes' = notes,
    elapsed' = elapsed,
    prev_elapsed' = elapsed,
    queue' = queue,
    seek_in' = seek_in,
    tie_seen' = tie_seen,
  }

  action set_trainer(on: bool): bool = {
    val st0 = rc::trainer_steps(0, 1)
    all {
      steps < MAX_STEPS,
      trainer_on' = on,
      pass' = 0,
      speed_bps' = if (on) trainer_bps(0) else speed_bps,
      faulted' = if (on) st0.fault else false,
      dispatched' = List(),
      offsets' = List(),
      releases' = List(),
      release_offs' = List(),
      rendered' = 0,
      op' = "set_trainer",
    aux_in' = -1,
      frames_in' = 0,
      cmd_in' = if (on) 1 else 0,
      steps' = steps + 1,
      m100' = m100,
      prev_m100' = m100,
      cursor' = cursor,
      prev_cursor' = cursor,
      playing' = playing,
      pending' = pending,
      loop_on' = loop_on,
      loop_start' = loop_start,
      loop_end' = loop_end,
      speed_in' = speed_in,
      policy' = policy,
      notes' = notes,
      elapsed' = elapsed,
      prev_elapsed' = elapsed,
      queue' = queue,
      seek_in' = seek_in,
      tie_seen' = tie_seen,
    }
  }

  action set_policy(p: int): bool = all {
    steps < MAX_STEPS,
    p == 0 or p == 1,
    policy' = p,
    dispatched' = List(),
    offsets' = List(),
    releases' = List(),
    release_offs' = List(),
    rendered' = 0,
    op' = "set_policy",
    aux_in' = -1,
    cmd_in' = p,
    frames_in' = 0,
    faulted' = false,
    steps' = steps + 1,
    m100' = m100,
    prev_m100' = m100,
    cursor' = cursor,
    prev_cursor' = cursor,
    playing' = playing,
    pending' = pending,
    loop_on' = loop_on,
    loop_start' = loop_start,
    loop_end' = loop_end,
    pass' = pass,
    speed_bps' = speed_bps,
    speed_in' = speed_in,
    trainer_on' = trainer_on,
    notes' = notes,
    elapsed' = elapsed,
    prev_elapsed' = elapsed,
    queue' = queue,
    seek_in' = seek_in,
    tie_seen' = tie_seen,
  }

  action queue_cmd(kind: int): bool = all {
    steps < MAX_STEPS,
    kind >= 0,
    kind <= 3,
    queue' = if (length(queue) < QUEUE_CAP) queue.append(kind) else queue,
    dispatched' = List(),
    offsets' = List(),
    releases' = List(),
    release_offs' = List(),
    rendered' = 0,
    op' = "queue_cmd",
    aux_in' = -1,
    cmd_in' = kind,
    frames_in' = 0,
    faulted' = false,
    steps' = steps + 1,
    m100' = m100,
    prev_m100' = m100,
    cursor' = cursor,
    prev_cursor' = cursor,
    playing' = playing,
    pending' = pending,
    loop_on' = loop_on,
    loop_start' = loop_start,
    loop_end' = loop_end,
    pass' = pass,
    speed_bps' = speed_bps,
    speed_in' = speed_in,
    trainer_on' = trainer_on,
    policy' = policy,
    notes' = notes,
    elapsed' = elapsed,
    prev_elapsed' = elapsed,
    seek_in' = seek_in,
    tie_seen' = tie_seen,
  }

  action drain: bool = {
    val kind = if (length(queue) > 0) queue.nth(0) else -1
    val rest = if (length(queue) > 0) queue.slice(1, length(queue)) else queue
    val is_seek = kind == 2 or kind == 3
    val stick = if (kind == 2) 0 else if (kind == 3) 10 else 0
    val sf = seek_fields(stick, policy, notes)
    all {
      steps < MAX_STEPS,
      queue' = rest,
      playing' = if (kind == 0) true else if (kind == 1) false else playing,
      releases' = if (kind == 1) notes else if (is_seek) sf._1 else List(),
      notes' = if (kind == 1) List() else if (is_seek) sf._2 else notes,
      release_offs' = range(0, length(if (kind == 1) notes else if (is_seek) sf._1 else List())).foldl(List(), (acc, _i) => acc.append(0)),
      cursor' = if (is_seek) sf._3 else cursor,
      m100' = if (is_seek) sf._4 else m100,
      pending' = if (is_seek) false else pending,
      dispatched' = List(),
      offsets' = List(),
      rendered' = 0,
      op' = "drain",
    aux_in' = -1,
      cmd_in' = kind,
      seek_in' = if (is_seek) stick else seek_in,
      frames_in' = 0,
      faulted' = false,
      steps' = steps + 1,
      prev_m100' = m100,
      prev_cursor' = cursor,
      loop_on' = loop_on,
      loop_start' = loop_start,
      loop_end' = loop_end,
      pass' = pass,
      speed_bps' = speed_bps,
      speed_in' = speed_in,
      trainer_on' = trainer_on,
      policy' = policy,
      elapsed' = elapsed,
      prev_elapsed' = elapsed,
      tie_seen' = tie_seen,
    }
  }

  action process(frames: int): bool = {
    val result = run_block(m100, cursor, notes, speed_bps, pass, pending, frames,
      loop_start, loop_end, loop_on, policy, trainer_on, tie_seen)
    all {
      steps < MAX_STEPS,
      frames >= 0,
      frames <= 512,
      if (playing) all {
        m100' = result.m100,
        cursor' = result.cursor,
        notes' = result.notes,
        speed_bps' = result.bps,
        pass' = result.pass,
        pending' = result.pending,
        dispatched' = result.disp,
        offsets' = result.offs,
        releases' = result.rels,
        release_offs' = result.rel_offs,
        tie_seen' = result.tie,
        faulted' = result.faulted,
      } else all {
        m100' = m100,
        cursor' = cursor,
        notes' = notes,
        speed_bps' = speed_bps,
        pass' = pass,
        pending' = pending,
        dispatched' = List(),
        offsets' = List(),
        releases' = List(),
        release_offs' = List(),
        tie_seen' = tie_seen,
        faulted' = false,
      },
      rendered' = frames,
      elapsed' = elapsed + frames,
      prev_elapsed' = elapsed,
      prev_m100' = m100,
      prev_cursor' = cursor,
      playing' = playing,
      loop_on' = loop_on,
      loop_start' = loop_start,
      loop_end' = loop_end,
      speed_in' = speed_in,
      trainer_on' = trainer_on,
      policy' = policy,
      queue' = queue,
      op' = "process",
    aux_in' = -1,
      frames_in' = frames,
      cmd_in' = -1,
      seek_in' = seek_in,
      steps' = steps + 1,
    }
  }

  action seek_any = {
    nondet t = oneOf(Set(0, 3, 7, 10, 15, 18, 25))
    seek(t)
  }
  action set_loop_any = {
    nondet c = oneOf(Set(0, 1, 2, 3, 4, 5))
    if (c == 0) set_loop(10, 20, true)
    else if (c == 1) set_loop(3, 7, true)
    else if (c == 2) set_loop(0, 3, true)
    else if (c == 3) set_loop(10, 20, false)
    else if (c == 4) set_loop(20, 10, true)
    else set_loop(0, 1, true)
  }
  action set_speed_any = {
    nondet bps = oneOf(Set(50, 100, 200))
    set_speed(bps)
  }
  action set_trainer_any = {
    nondet on = oneOf(Set(true, false))
    set_trainer(on)
  }
  action set_policy_any = {
    nondet p = oneOf(Set(0, 1))
    set_policy(p)
  }
  action queue_any = {
    nondet kind = oneOf(Set(0, 1, 2, 3))
    queue_cmd(kind)
  }
  action process_any = {
    nondet f = oneOf(Set(0, 1, 10, 50, 64, 150))
    process(f)
  }

  action step = any {
    cmd_play,
    cmd_pause,
    cmd_stop,
    seek_any,
    set_loop_any,
    set_speed_any,
    set_trainer_any,
    set_policy_any,
    queue_any,
    drain,
    process_any,
  }

  // ------------------------------------------------------------ invariants
  val notes_sorted_ok = 0.to(length(notes) - 1).forall(i =>
    0.to(length(notes) - 1).forall(j => if (i < j) notes.nth(i) < notes.nth(j) else true))
  val cursor_ok = cursor >= 0 and cursor <= length(EVENTS)
  val queue_ok = length(queue) <= QUEUE_CAP
  val pending_ok = not(pending) or (loop_on and -400 <= 2 * (loop_end * 5000 - m100) and 2 * (loop_end * 5000 - m100) < 400)
  val loop_range_ok = pending or not(loop_on) or m100 <= loop_end * 5000 or prev_m100 >= loop_end * 5000 or op == "seek" or op == "set_loop" or op == "cmd_stop" or op == "drain"
  val offsets_ok =
    if (op == "process") length(offsets) == length(dispatched) and
      0.to(length(offsets) - 1).forall(i => offsets.nth(i) >= 0 and offsets.nth(i) < imax(frames_in, 1)) and
      0.to(length(offsets) - 1).forall(i => 0.to(length(offsets) - 1).forall(j => if (i < j) offsets.nth(i) <= offsets.nth(j) else true))
    else true
  val rel_ok = length(releases) == length(release_offs)
  val elapsed_ok = if (op == "process") elapsed == prev_elapsed + frames_in else true
  val no_overflow = not(faulted)
  val safe = notes_sorted_ok and cursor_ok and queue_ok and pending_ok and
    loop_range_ok and offsets_ok and rel_ok and elapsed_ok and no_overflow

  // ------------------------------------------------------------ reachability witnesses
  val witness_never_wraps = pass == 0
  val witness_never_pauses = op != "cmd_pause"
  val witness_no_carry_seek = not(op == "seek" and policy == 0)
  val witness_no_release_all_seek = not(op == "seek" and policy == 1)
  val witness_trainer_not_clamped = not(trainer_on and speed_bps == 100)
  val witness_cursor_never_full = cursor < length(EVENTS)
  val witness_queue_never_full = length(queue) < QUEUE_CAP
  val witness_no_tie_dispatch = not(tie_seen)
  val witness_never_pending = not(pending)

  // ------------------------------------------------------------ directed traces
  run directed_wrap = init.then(set_loop(10, 20, true)).then(set_trainer(true)).then(seek(10))
    .then(cmd_play).then(process(512)).then(process(512)).then(cmd_pause).then(process(64))
    .then(cmd_play).then(process(512))
  run directed_seek_policies = init.then(cmd_play).then(process(200)).then(cmd_pause)
    .then(seek(7)).then(cmd_play).then(process(100)).then(set_policy(1)).then(seek(3))
    .then(process(100)).then(set_policy(0)).then(seek(18)).then(process(50))
  run directed_ties_pending = init.then(set_loop(0, 3, true)).then(cmd_play).then(process(150))
    .then(cmd_pause).then(process(50)).then(cmd_play).then(process(0)).then(process(50))
    .then(seek(3)).then(process(10))
  run directed_queue = init.then(queue_cmd(0)).then(queue_cmd(1)).then(drain).then(process(10))
    .then(queue_cmd(2)).then(drain).then(queue_cmd(0)).then(queue_cmd(0)).then(queue_cmd(0))
    .then(queue_cmd(0)).then(queue_cmd(0)).then(drain).then(process(200))
  run directed_fraction = init.then(set_loop(0, 1, true)).then(cmd_play)
    .then(set_speed(50)).then(process(3)).then(set_speed(200)).then(process(24))
    .then(process(0)).then(process(1))
  run directed_over = init.then(set_loop(0, 1, true)).then(cmd_play)
    .then(set_speed(50)).then(process(1)).then(set_speed(200)).then(process(25))
    .then(set_speed(50)).then(cmd_pause).then(process(1)).then(cmd_play)
    .then(process(0)).then(process(1))
  run directed_past = init.then(cmd_play).then(seek(3)).then(set_loop(0, 1, true))
    .then(process(1)).then(seek(1)).then(process(1))
  run directed_phase_ties = init.then(cmd_play).then(set_speed(400))
    .then(process(5)).then(process(0)).then(set_speed(400))
    .then(process(33)).then(process(0)).then(process(1))
  action replay_step = any {
    cmd_play, cmd_pause, cmd_stop, seek_any,
    all { m100 == 0, set_loop_any },
    all { m100 % 200 == 0, set_speed_any },
    all { m100 % 200 == 0, set_trainer_any },
    set_policy_any, queue_any, drain, process_any,
  }
  run review_random_domain = init.then(set_loop(0, 1, true)).then(cmd_play)
    .then(process(1)).then(set_speed(200)).then(process(50))
}
