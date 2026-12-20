// Independent finite control model. Integers are exact parameter values.
module dispatch {
  type State = { op: str, inputKind: int, index: int, name: str, value: int,
    kind: int, a: int, b: int, ok: bool, left: int, right: int }
  var s: State
  pure def count(k: int): int = if (Set(2, 4, 5, 7).contains(k)) 2 else 1
  pure def pname(k: int, i: int): str =
    if (k == 0) "gain" else if (k == 1) "on" else if (k == 2) (if (i == 0) "flip-l" else "flip-r")
    else if (k == 3) "freq" else if (k == 4) (if (i == 0) "mix" else "gain")
    else if (k == 5) (if (i == 0) "on" else "count") else if (k == 6) "mode"
    else if (i == 0) "freq" else "band"
  pure def default(k: int, i: int): int = if (k == 1 or k == 2 or (k == 4 and i == 0) or (k == 5 and i == 0)) 1 else if (k == 3) 10 else if (k == 5 and i == 1) 64 else if (k == 7 and i == 0) 1000 else 0
  pure def low(k: int, i: int): int = if (k == 0) -60 else if (k == 4 and i == 1) -24 else if (k == 3) 1 else if (k == 7 and i == 0) 20 else 0
  pure def high(k: int, i: int): int = if (k == 0 or (k == 4 and i == 1)) 24 else if (k == 3) 200 else if (k == 5 and i == 1) 256 else if (k == 6) 3 else if (k == 7 and i == 0) 20000 else 1
  pure def clamp(k: int, i: int, v: int): int = if (v < low(k, i)) low(k, i) else if (v > high(k, i)) high(k, i) else v
  action init = s' = { op: "init", inputKind: 0, index: 0, name: "", value: 0, kind: -1, a: 0, b: 0, ok: false, left: 0, right: 0 }
  pure def nextBind(s: State, k: int): State = {
    val valid = k >= 0 and k < 8
    { ...s, op: "bind", inputKind: k, ok: valid,
      kind: if (valid) k else s.kind, a: if (valid) default(k, 0) else s.a,
      b: if (valid and count(k) == 2) default(k, 1) else if (valid) 0 else s.b }
  }
  action bind(k: int): bool = s' = nextBind(s, k)
  pure def nextWrite(s: State, i: int, n: str, v: int, named: bool): State = {
    val idx = if (named and s.kind >= 0 and n == pname(s.kind, 0)) 0 else if (named and s.kind >= 0 and count(s.kind) == 2 and n == pname(s.kind, 1)) 1 else if (named) -1 else i
    val valid = s.kind >= 0 and idx >= 0 and idx < count(s.kind)
    { ...s, op: if (named) "named" else "write", index: i, name: n, value: v, ok: valid,
      a: if (valid and idx == 0) clamp(s.kind, idx, v) else s.a,
      b: if (valid and idx == 1) clamp(s.kind, idx, v) else s.b }
  }
  action write(i: int, n: str, v: int, named: bool): bool = s' = nextWrite(s, i, n, v, named)
  action reset = s' = { ...s, op: "reset", ok: s.kind >= 0 }
  pure def nextRoute(s: State, l: int, r: int): State = { ...s, op: "route", index: l, value: r, ok: s.kind >= 0,
    left: if (s.kind == 1 and s.a == 1) 0 else if (s.kind == 2 and s.a == 1) -l else if (s.kind == 6 and (s.a == 2 or s.a == 3)) r else l,
    right: if (s.kind == 1 and s.a == 1) 0 else if (s.kind == 2 and s.b == 1) -r else if (s.kind == 6 and (s.a == 1 or s.a == 3)) l else r }
  // This finite integer model specifies routing only for mute, polarity,
  // channel-divider, and the unbound denial case. Other effects have DSP
  // outputs (including fractional values and history) outside this model.
  action route(l: int, r: int): bool = all {
    Set(-1, 1, 2, 6).contains(s.kind),
    s' = nextRoute(s, l, r)
  }
  action step = any {
    {
    nondet k = Set(-1, 0, 1, 2, 3, 4, 5, 6, 7, 8).oneOf()
    bind(k)
    },
    {
    nondet i = Set(-1, 0, 1, 2).oneOf()
    nondet n = Set("gain", "on", "flip-l", "flip-r", "freq", "mix", "count", "mode", "band", "bad").oneOf()
    nondet v = Set(-100, 0, 1, 2, 3, 24, 256, 20000, 20001).oneOf()
    write(i, n, v, false)
    },
    {
    nondet i = Set(-1, 0, 1, 2).oneOf()
    nondet n = Set("gain", "on", "flip-l", "flip-r", "freq", "mix", "count", "mode", "band", "bad").oneOf()
    nondet v = Set(-100, 0, 1, 2, 3, 24, 256, 20000, 20001).oneOf()
    write(i, n, v, true)
    },
    reset, route(1, -1)
  }
  // Guards and invariant read only kind, a, and b. Every transition computes
  // those fields solely from them and its inputs, so projecting observations
  // preserves all reachable controls and invariant violations.
  pure def projectControl(x: State): State = { op: "init", inputKind: 0, index: 0,
    name: "", value: 0, kind: x.kind, a: x.a, b: x.b, ok: false, left: 0, right: 0 }
  action controlStep = any {
    {
      nondet k = Set(-1, 0, 1, 2, 3, 4, 5, 6, 7, 8).oneOf()
      s' = projectControl(nextBind(s, k))
    },
    {
      nondet i = Set(-1, 0, 1, 2).oneOf()
      nondet v = Set(-100, 0, 1, 2, 3, 24, 256, 20000, 20001).oneOf()
      s' = projectControl(nextWrite(s, i, "", v, false))
    },
    {
      nondet n = Set("gain", "on", "flip-l", "flip-r", "freq", "mix", "count", "mode", "band", "bad").oneOf()
      nondet v = Set(-100, 0, 1, 2, 3, 24, 256, 20000, 20001).oneOf()
      s' = projectControl(nextWrite(s, 0, n, v, true))
    },
    s' = projectControl(nextRoute(s, 1, -1)),
    s' = projectControl({ ...s, op: "reset", ok: s.kind >= 0 })
  }
  val invariant = s.kind >= -1 and s.kind < 8 and (s.kind < 0 or (s.a >= low(s.kind, 0) and s.a <= high(s.kind, 0) and (count(s.kind) == 1 or (s.b >= low(s.kind, 1) and s.b <= high(s.kind, 1)))))
  // Observations are replay data, while kind/a/b determine future behavior.
  // Compare outputs as well as control, so denial and routing are covered.
  pure def behavior(x: State): (int, int, int, bool) =
    (x.kind, x.a, x.b, x.ok)
  pure def nextReset(x: State): State = { ...x, op: "reset", ok: x.kind >= 0 }
  pure def projectionWitness(k: int, a: int, b: int, i: int, n: str, v: int): bool = {
    val x = { op: "old", inputKind: 99, index: 99, name: "old", value: 99,
      kind: k, a: a, b: b, ok: true, left: 99, right: -99 }
    val y = projectControl(x)
    all {
      behavior(nextBind(x, i)) == behavior(nextBind(y, i)),
      behavior(nextWrite(x, i, n, v, false)) == behavior(nextWrite(y, i, "unused", v, false)),
      behavior(nextWrite(x, i, n, v, true)) == behavior(nextWrite(y, 99, n, v, true)),
      behavior(nextRoute(x, i, v)) == behavior(nextRoute(y, i, v)),
      nextRoute(x, i, v).left == nextRoute(y, i, v).left,
      nextRoute(x, i, v).right == nextRoute(y, i, v).right,
      behavior(nextReset(x)) == behavior(nextReset(y))
    }
  }
  run projectionTest = init.expect(
    Set(-1, 0, 1, 2, 3, 4, 5, 6, 7).forall(k =>
    Set(0, 1, 2, 3).forall(a => Set(0, 1).forall(b =>
    Set(-1, 0, 1, 2, 8).forall(i =>
    Set("gain", "on", "flip-l", "flip-r", "freq", "mix", "count", "mode", "band", "bad").forall(n =>
    Set(-100, 0, 1, 24, 256, 20001).forall(v => projectionWitness(k, a, b, i, n, v))))))))
  run namedChange = init.then(bind(0)).then(write(0, "gain", 12, true)).expect(s.ok and s.a == 12)
  run directed = init.then(bind(0)).then(write(0, "gain", -100, true)).expect(s.a == -60)
    .then(write(0, "GAIN", 2, true)).expect(not(s.ok) and s.a == -60)
    .then(bind(1)).then(route(1, -1)).expect(s.left == 0 and s.right == 0)
    .then(bind(2)).then(route(1, -1)).expect(s.left == -1 and s.right == 1)
    .then(bind(3)).then(write(0, "freq", 20001, true)).expect(s.a == 200)
    .then(bind(4)).then(write(1, "gain", -100, false)).expect(s.b == -24)
    .then(bind(5)).then(reset).expect(s.b == 64)
    .then(bind(6)).then(write(0, "mode", 3, true)).then(route(1, -1)).expect(s.left == -1 and s.right == 1)
    .then(bind(7)).then(write(2, "", 1, false)).expect(not(s.ok) and s.a == 1000)
}
