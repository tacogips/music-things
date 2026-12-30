// Sample units throughout. Replay pushes n zero samples at 44100 Hz.
module tracker {
  pure val w = 1024
  pure val h = 256
  pure val limit = 4096
  pure val blocks = Set(0, 1, 255, 256, 300, 768, 1023, 1024, 1792)
  var op: str
  var n: int
  var total: int
  var cursor: int
  var filled: int
  var remaining: int
  var emitted: int
  var starts: List[int]

  // The model checker requires separate initial and transition assignments.
  action init : bool = all {
    op' = "init", n' = 0, total' = 0, cursor' = 0, filled' = 0,
    remaining' = w, emitted' = 0, starts' = List()
  }
  action reset : bool = all {
    op' = "reset", n' = 0, total' = 0, cursor' = 0, filled' = 0,
    remaining' = w, emitted' = 0, starts' = List()
  }

  action push(amount: int) : bool = {
    val hits = if (amount < remaining) 0 else 1 + (amount - remaining) / h
    all {
      total + amount <= limit,
      op' = "push", n' = amount,
      total' = total + amount,
      cursor' = (cursor + amount) % w,
      filled' = if (filled + amount < w) filled + amount else w,
      remaining' = remaining + hits*h - amount,
      emitted' = emitted + hits,
      starts' = range(0, hits).foldl(List(), (xs, j) => xs.append(total + remaining - w + j*h))
    }
  }
  action step = any {
    reset,
    { nondet amount = blocks.oneOf()
      push(amount) }
  }

  // Oracle enumerates all possible complete windows from absolute time.
  pure def ends(t: int): List[int] =
    range(0, 1 + (limit-w)/h).foldl(List(), (xs, i) => xs.append(w+i*h)).select(e => e <= t)
  val safe = all {
    0 <= total, total <= limit, 0 <= n, n <= total,
    if (op == "push") blocks.contains(n)
    else ((op == "init" or op == "reset") and total == 0),
    cursor == total % w,
    filled == (if (total < w) total else w),
    0 < remaining, remaining <= (if (total < w) w else h),
    total + remaining == w + emitted*h,
    emitted == ends(total).length(),
    starts == ends(total).select(e => e > total-n).foldl(List(), (xs, e) => xs.append(e-w))
  }

  run wrapTest = init.then(push(1023)).then(push(1))
    .expect(safe and cursor == 0 and starts == List(0))
    .then(push(1024)).expect(safe and cursor == 0 and emitted == 5)
  run overlapTest = init.then(push(1024)).then(push(255))
    .expect(safe and starts == List() and remaining == 1)
    .then(push(1)).expect(safe and starts == List(256))
  run multiTest = init.then(push(1792))
    .expect(safe and starts == List(0, 256, 512, 768))
    .then(push(0)).expect(safe and emitted == 4 and starts == List())
  run resetTest = init.then(push(1792)).then(push(1)).then(reset)
    .expect(safe and total == 0 and remaining == w and emitted == 0)
    .then(push(1023)).expect(safe and starts == List())
    .then(reset).then(push(1024)).expect(safe and starts == List(0))
}
