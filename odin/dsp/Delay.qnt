// Six slots: two independent delay lines followed by an untouched guard.
module Delay {
  var slots: int -> int
  var h2: List[int]
  var h3: List[int]
  var p2: int
  var p3: int
  var cursor: int
  var offset: int
  var grant: int
  var op: str
  var line: int
  var prefix: int
  var value: int
  var result: int
  var before: int -> int
  var oldpos: int
  var ok: bool
  var carvedPos: int

  pure def min(a: int, b: int): int = if (a < b) a else b
  action init = all {
    slots' = 0.to(5).mapBy(i => 0), before' = 0.to(5).mapBy(i => 0),
    h2' = List(0, 0), h3' = List(0, 0, 0), p2' = 0, p3' = 0,
    cursor' = 0, offset' = 0, grant' = 0, op' = "init",
    line' = 0, prefix' = 6, value' = 0, result' = 0, oldpos' = 0, ok' = false, carvedPos' = 0,
  }
  action carve(n: int, limit: int): bool = {
    val start = min(cursor, limit)
    val count = min(n, limit - start)
    all {
      cursor' = start + count, offset' = start, grant' = count,
      slots' = slots, before' = slots, h2' = h2, h3' = h3, p2' = p2, p3' = p3,
      op' = "carve", line' = 0, prefix' = limit, value' = n, result' = count,
      oldpos' = cursor, ok' = count > 0, carvedPos' = 0,
    }
  }
  action write(which: int, limit: int, x: int): bool = {
    val off = if (which == 0) 0 else 2
    val len = if (which == 0) 2 else 3
    val pos = if (which == 0) p2 else p3
    val valid = off + len <= limit
    all {
      slots' = if (valid) slots.set(off + pos, x) else slots,
      h2' = if (valid and which == 0) List(x).concat(h2.slice(0, 1)) else h2,
      h3' = if (valid and which == 1) List(x).concat(h3.slice(0, 2)) else h3,
      p2' = if (valid and which == 0) (p2 + 1) % 2 else p2,
      p3' = if (valid and which == 1) (p3 + 1) % 3 else p3,
      cursor' = cursor, offset' = offset, grant' = grant,
      before' = slots, op' = "write", line' = which, prefix' = limit,
      value' = x, result' = 0, oldpos' = pos, ok' = valid, carvedPos' = carvedPos,
    }
  }
  action tap(which: int, oldest: bool, limit: int): bool = {
    val off = if (which == 0) 0 else 2
    val len = if (which == 0) 2 else 3
    val pos = if (which == 0) p2 else p3
    val d = if (oldest) len else 1
    val valid = off + len <= limit
    all {
      result' = if (valid) slots.get(off + (pos + len - d) % len) else 0,
      slots' = slots, before' = slots, h2' = h2, h3' = h3, p2' = p2, p3' = p3,
      cursor' = cursor, offset' = offset, grant' = grant, op' = "tap",
      line' = which, prefix' = limit, value' = d, oldpos' = pos, ok' = valid, carvedPos' = carvedPos,
    }
  }
  action carvedWrite(x: int): bool = all {
    slots' = if (grant > 0) slots.set(offset + carvedPos, x) else slots,
    before' = slots, h2' = h2, h3' = h3, p2' = p2, p3' = p3,
    cursor' = cursor, offset' = offset, grant' = grant,
    op' = "carvedWrite", line' = 0, prefix' = 6, value' = x,
    result' = 0, oldpos' = carvedPos, ok' = grant > 0,
    carvedPos' = if (grant > 0) (carvedPos + 1) % grant else carvedPos,
  }
  action carvedTap: bool = all {
    result' = if (grant > 0) slots.get(offset + (carvedPos + grant - 1) % grant) else 0,
    slots' = slots, before' = slots, h2' = h2, h3' = h3, p2' = p2, p3' = p3,
    cursor' = cursor, offset' = offset, grant' = grant,
    op' = "carvedTap", line' = 0, prefix' = 6, value' = 1,
    oldpos' = carvedPos, ok' = grant > 0, carvedPos' = carvedPos,
  }
  action step = {
    nondet which = oneOf(0.to(1))
    nondet limit = oneOf(0.to(6))
    nondet x = oneOf(0.to(3))
    nondet oldest = oneOf(Set(true, false))
    any { carve(x, limit), write(which, limit, x), tap(which, oldest, limit) }
  }
  // Finite model checker scope: fixed writes, taps, and carving sizes; repetition reaches exhaustion.
  action boundedStep = any {
    write(0, 6, 1), write(1, 6, 1), write(1, 4, 1),
    tap(0, false, 6), tap(0, true, 6),
    tap(1, false, 6), tap(1, true, 6),
    carve(2, 6), carve(3, 6),
  }
  val safe = all {
    p2 >= 0 and p2 < 2, p3 >= 0 and p3 < 3,
    cursor >= 0 and cursor <= 6,
    0.to(1).forall(i => slots.get((p2 + 1 - i + 2) % 2) == h2.nth(i)),
    0.to(2).forall(i => slots.get(2 + (p3 + 2 - i + 3) % 3) == h3.nth(i)),
    0.to(5).forall(i => if ((op == "write" and ok and i == (if (line == 0) 0 else 2) + oldpos) or (op == "carvedWrite" and ok and i == offset + oldpos)) slots.get(i) == value else slots.get(i) == before.get(i)),
    if (op == "tap" and ok) result == (if (line == 0) h2.nth(value - 1) else h3.nth(value - 1)) else true,
    if (op == "tap" and not(ok)) result == 0 else true,
    if (op == "carve") offset == min(oldpos, prefix) and grant == min(value, prefix - offset) and cursor == offset + grant else true,
  }

  run repeatedWraps = init
    .then(write(0, 6, 1)).then(write(1, 6, 1))
    .then(write(0, 6, 2)).then(write(1, 6, 2))
    .then(write(0, 6, 3)).then(write(1, 6, 3))
    .then(write(0, 6, 4)).then(write(1, 6, 4))
    .then(write(0, 6, 5)).then(write(1, 6, 5))
    .then(write(0, 6, 6)).then(write(1, 6, 6))
    .then(write(1, 6, 7)).then(write(1, 6, 8)).then(write(1, 6, 9))
    .expect(safe and p2 == 0 and p3 == 0)
    .then(tap(0, true, 6)).expect(safe and result == 5)
    .then(tap(1, true, 6)).expect(safe and result == 7)

  run failedPrefixWrite = init.then(write(1, 6, 7))
    .expect(safe and p3 == 1)
    .then(write(1, 4, 9))
    .expect(safe and not(ok) and oldpos == 1 and p3 == 1 and slots == before)
    .then(tap(1, false, 6)).expect(safe and result == 7)

  run grantsAndExhaustion = init
    .then(carve(2, 6)).expect(safe and offset == 0 and grant == 2)
    .then(carve(3, 6)).expect(safe and offset == 2 and grant == 3)
    .then(carve(3, 6)).expect(safe and offset == 5 and grant == 1)
    .then(carvedWrite(9)).expect(safe and ok)
    .then(carvedTap).expect(safe and result == 9)
    .then(carve(1, 6)).expect(safe and offset == 6 and grant == 0 and not(ok))
    .then(carvedWrite(7)).expect(safe and not(ok))
    .then(carvedTap).expect(safe and not(ok) and result == 0)
    .then(carve(1, 4)).expect(safe and offset == 4 and grant == 0 and not(ok))
}
