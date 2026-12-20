module Follower {
  var level: int
  var previous: int
  var input: int
  var result: int
  var op: str
  var count: int

  action init = all {
    level' = 0, previous' = 0, input' = 0, result' = 0,
    op' = "init", count' = 0,
  }
  action update(x: int): bool = {
    val target = if (x < 0) -x * 256 else x * 256
    val updated = if (target > level) level + (target - level) / 2
               else level - (level - target) / 4
    all {
      count < 4, input' = x, previous' = level, level' = updated,
      result' = updated, op' = "update", count' = count + 1,
    }
  }
  action reset: bool = all {
    count < 4, previous' = level, level' = 0, result' = 0,
    input' = 0, op' = "reset", count' = count + 1,
  }
  action step = any { update(-2), update(0), update(2), reset }
  action boundedStep = step
  val safe = {
    val target = if (input < 0) -input * 256 else input * 256
    all {
      level >= 0, level <= 512, count >= 0, count <= 4,
      result == level,
      if (op == "update")
        level >= (if (previous < target) previous else target) and
        level <= (if (previous > target) previous else target)
      else if (op == "reset") level == 0 else level == 0 and count == 0,
    }
  }
  run rise = init.then(update(2)).expect(safe and level == 256)
    .then(update(-2)).expect(safe and level == 384)
  run fall = init.then(update(2)).then(update(0)).expect(safe and level == 192)
    .then(update(0)).expect(safe and level == 144)
  run resetTrace = init.then(update(-2)).then(reset).expect(safe and level == 0)
    .then(update(0)).expect(safe and level == 0)
}
