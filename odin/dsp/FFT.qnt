module FFT {
  var n: int
  var op: str
  var request: int
  var mode: int
  var success: bool
  var preserved: bool
  var count: int

  action init = all { n' = 0, op' = "init", request' = 0, mode' = 0,
    success' = false, preserved' = true, count' = 0 }
  action prepare(amount: int): bool = all {
    count < 4, n' = if (amount == 2 or amount == 8) amount else n,
    op' = "prepare", request' = amount, mode' = 0,
    success' = (amount == 2 or amount == 8), preserved' = true, count' = count + 1,
  }
  action transform(kind: str, layout: int): bool = all {
    count < 4, n' = n, op' = kind, request' = 0, mode' = layout,
    success' = (n > 0 and layout == 0),
    preserved' = not (n > 0 and layout == 0), count' = count + 1,
  }
  action step = any { prepare(2), prepare(8), prepare(-1),
    transform("forward", 0), transform("forward", 1), transform("forward", 2),
    transform("inverse", 0), transform("inverse", 1), transform("inverse", 2) }
  action boundedStep = step
  val safe = all { n == 0 or n == 2 or n == 8, count >= 0, count <= 4 }
  run reuse = init.then(prepare(8)).then(prepare(-1))
    .expect(n == 8 and not(success)).then(transform("forward", 0)).expect(success)
  run refusal = init.then(transform("inverse", 2)).expect(not(success) and preserved)
  run layouts = init.then(prepare(2)).then(transform("forward", 1))
    .expect(not(success) and preserved).then(transform("inverse", 2))
    .expect(not(success) and preserved).then(transform("forward", 0)).expect(success)
}
