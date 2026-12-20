// Time Align at 8000 Hz uses 324 workspace samples, split into two
// 162-sample lines. Inputs are retained independently of expected state.
module control {
  var op: str
  var inputKind: int
  var inputRate: int
  var inputScratch: int
  var inputValue: int
  var inputBypass: bool
  var inputFrames: int
  var inputValid: bool
  var ready: bool
  var value: int
  var bypass: bool
  var headLeft: int
  var headRight: int
  var success: bool

  action init = all {
    op' = "init", inputKind' = 0, inputRate' = 0, inputScratch' = 0,
    inputValue' = 0, inputBypass' = false, inputFrames' = 0, inputValid' = false,
    ready' = false, value' = 0, bypass' = false, headLeft' = 0, headRight' = 0, success' = true
  }
  action prepare(k: int, r: int, scratch: int): bool = {
    // scratch=324 is fresh; 0 is insufficient; -1 selects the current workspace: accepted on first preparation, overlapping (rejected) once ready.
    val ok = k == 3 and r == 8000 and (scratch == 324 or (scratch == -1 and not(ready)))
    all {
      op' = "prepare", inputKind' = k, inputRate' = r, inputScratch' = scratch,
      inputValue' = 0, inputBypass' = false, inputFrames' = 0, inputValid' = false,
      success' = ok, ready' = if (ok) true else ready,
      value' = if (ok) 0 else value, bypass' = if (ok) false else bypass,
      headLeft' = if (ok) 0 else headLeft, headRight' = if (ok) 0 else headRight
    }
  }
  action update(v: int): bool = {
    val ok = ready and v >= 0 and v <= 20
    all {
      op' = "update", inputKind' = 0, inputRate' = 0, inputScratch' = 0,
      inputValue' = v, inputBypass' = false, inputFrames' = 0, inputValid' = false,
      success' = ok, ready' = ready, value' = if (ok) v else value,
      bypass' = bypass, headLeft' = headLeft, headRight' = headRight
    }
  }
  action setBypass(b: bool): bool = all {
    op' = "bypass", inputKind' = 0, inputRate' = 0, inputScratch' = 0,
    inputValue' = 0, inputBypass' = b, inputFrames' = 0, inputValid' = false,
    success' = ready, ready' = ready, value' = value,
    bypass' = if (ready) b else bypass, headLeft' = headLeft, headRight' = headRight
  }
  action reset = all {
    op' = "reset", inputKind' = 0, inputRate' = 0, inputScratch' = 0,
    inputValue' = 0, inputBypass' = false, inputFrames' = 0, inputValid' = false,
    success' = ready, ready' = ready, value' = value, bypass' = bypass,
    headLeft' = if (ready) 0 else headLeft, headRight' = if (ready) 0 else headRight
  }
  action render(frames: int, valid: bool): bool = {
    val ok = ready and valid
    val advance = ok and not(bypass)
    all {
      op' = "render", inputKind' = 0, inputRate' = 0, inputScratch' = 0,
      inputValue' = 0, inputBypass' = false, inputFrames' = frames, inputValid' = valid,
      success' = ok, ready' = ready, value' = value, bypass' = bypass,
      headLeft' = if (advance) (headLeft + frames) % 162 else headLeft,
      headRight' = if (advance) (headRight + frames) % 162 else headRight
    }
  }
  action step = any {
    { nondet s = Set(0, 324, -1).oneOf() prepare(3, 8000, s) },
    { nondet v = Set(0, 7, 21).oneOf() update(v) },
    { nondet b = Set(true, false).oneOf() setBypass(b) },
    { nondet n = Set(0, 1, 163).oneOf() nondet valid = Set(true, false).oneOf() render(n, valid) },
    reset
  }
  val safe = all {
    headLeft >= 0 and headLeft < 162, headRight >= 0 and headRight < 162,
    headLeft == headRight, value >= 0 and value <= 20,
    if (not(ready)) value == 0 and not(bypass) and headLeft == 0 and headRight == 0 else true,
    if (op == "prepare" and success) value == 0 and not(bypass) and headLeft == 0 and headRight == 0 else true,
    if (op == "reset" and success) headLeft == 0 and headRight == 0 else true
  }
  run dispatch = init.then(update(7)).expect(not(success) and not(ready))
    .then(prepare(3, 8000, 0)).expect(not(success) and not(ready))
    .then(prepare(3, 8000, 324)).then(update(7)).then(render(160, true))
    .then(render(5, true)).expect(headLeft == 3 and headRight == 3)
    .then(prepare(3, 8000, -1)).expect(not(success) and value == 7 and headLeft == 3 and headRight == 3)
    .then(render(1, false)).expect(not(success) and headLeft == 3 and headRight == 3)
    .then(update(21)).expect(not(success) and value == 7)
    .then(setBypass(true)).then(render(163, true)).expect(headLeft == 3 and headRight == 3)
    .then(reset).expect(headLeft == 0 and headRight == 0 and bypass and value == 7)
    .then(prepare(3, 8000, 324)).expect(success and not(bypass) and value == 0)
}
