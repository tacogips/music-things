// Independent finite dispatch model. value=1 represents a valid nonflat setting
// of the first gain control (or an alternate cutoff for single-filter kinds).
module control {
  pure val kinds = Set(0, 1, 2, 3, 4, 5, 6, 7, 8, 9)
  var op: str
  var inputKind: int
  var inputRate: int
  var inputValue: int
  var inputBypass: bool
  var ready: bool
  var kind: int
  var rate: int
  var value: int
  var bypass: bool
  var history: bool
  var success: bool

  action init = all {
    op' = "init", inputKind' = 0, inputRate' = 0, inputValue' = 0,
    inputBypass' = false, ready' = false, kind' = 0, rate' = 0,
    value' = 0, bypass' = false, history' = false, success' = true
  }
  action prepare(k: int, r: int): bool = {
    val ok = kinds.contains(k) and (r == 32000 or r == 96000)
    all {
      op' = "prepare", inputKind' = k, inputRate' = r, inputValue' = 0,
      inputBypass' = false, success' = ok,
      ready' = if (ok) true else ready,
      kind' = if (ok) k else kind, rate' = if (ok) r else rate,
      value' = if (ok) 0 else value, bypass' = if (ok) false else bypass,
      history' = if (ok) false else history
    }
  }
  action update(v: int): bool = {
    val ok = ready and (v == 0 or v == 1)
    all {
      op' = "update", inputKind' = 0, inputRate' = 0, inputValue' = v,
      inputBypass' = false, success' = ok, ready' = ready, kind' = kind,
      rate' = rate, value' = if (ok) v else value, bypass' = bypass, history' = history
    }
  }
  action setBypass(b: bool): bool = all {
    op' = "bypass", inputKind' = 0, inputRate' = 0, inputValue' = 0,
    inputBypass' = b, success' = ready, ready' = ready, kind' = kind,
    rate' = rate, value' = value, bypass' = if (ready) b else bypass, history' = history
  }
  action reset = all {
    op' = "reset", inputKind' = 0, inputRate' = 0, inputValue' = 0,
    inputBypass' = false, success' = ready, ready' = ready, kind' = kind,
    rate' = rate, value' = value, bypass' = bypass,
    history' = if (ready) false else history
  }
  // An impulse is only modeled wet when it is guaranteed to activate delays.
  action render = all {
    (not(ready) or bypass or (value == 1 and not(history))),
    op' = "render", inputKind' = 0, inputRate' = 0, inputValue' = 0,
    inputBypass' = false, success' = ready, ready' = ready, kind' = kind,
    rate' = rate, value' = value, bypass' = bypass,
    history' = if (ready and not(bypass)) true else history
  }
  // Reduced domain keeps the model checker finite; directed runs cover the remaining kinds.
  action step = any {
    { nondet k = Set(0, 5).oneOf() nondet r = Set(32000, 96000, 768000).oneOf() prepare(k, r) },
    { nondet v = Set(0, 1, 2).oneOf() update(v) },
    { nondet b = Set(true, false).oneOf() setBypass(b) }, reset, render
  }
  val safe = all {
    if (ready) kinds.contains(kind) and Set(32000, 96000).contains(rate)
    else kind == 0 and rate == 0 and value == 0 and not(bypass) and not(history),
    Set(0, 1).contains(value),
    if (op == "prepare" and success) not(history) and not(bypass) and value == 0 else true,
    if (op == "reset" and success) not(history) else true
  }
  run dispatch = init.then(update(1)).expect(not(success) and not(ready))
    .then(prepare(0, 96000)).then(update(1)).then(render).expect(history)
    .then(update(0)).expect(history).then(prepare(1, 768000)).expect(not(success) and kind == 0 and history)
    .then(setBypass(true)).then(render).expect(history and bypass)
    .then(reset).expect(not(history) and bypass).then(setBypass(false))
    .then(update(1)).then(render).expect(history and not(bypass))
    .then(prepare(1, 32000)).expect(not(history) and value == 0 and not(bypass))
  run allKinds = init.then(prepare(0, 96000)).then(prepare(1, 96000))
    .then(prepare(2, 96000)).then(prepare(3, 96000)).then(prepare(4, 96000))
    .then(prepare(5, 96000)).then(prepare(6, 96000)).then(prepare(7, 96000))
    .then(prepare(8, 96000)).then(prepare(9, 96000)).expect(safe and kind == 9)
}
