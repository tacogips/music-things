// N=8, H=4, shift=1, rate=44100. Valid samples are silence.
// bad replaces the last input by NaN. short supplies n-1 outputs.
module stream {
  pure val sizes = Set(0,1,3,4,5,10)
  pure val caps = Set(0,11,12,13,14,15,16)
  var op: str
  var n: int
  var prior: int
  var activeBefore: bool
  var slot: int
  var dirty: bool
  var status: str
  var written: int
  var hops: int

  action init = all {
    op' = "init", n' = 0, prior' = 0, activeBefore' = false,
    slot' = 0, dirty' = false, status' = "Ok", written' = 0, hops' = 0
  }
  action recordStep(kind: str, amount: int, pos: int, live: bool,
                    code: str, count: int, frames: int) : bool = all {
    op' = kind, n' = amount, prior' = slot, activeBefore' = dirty,
    slot' = pos, dirty' = live, status' = code, written' = count, hops' = frames
  }
  action process(k: int) : bool = recordStep("process", k, (slot+k)%4,
    dirty or k > 0, "Ok", k, (slot+k)/4)
  action reset = recordStep("reset", 0, 0, false, "Ok", 0, 0)
  action flush(cap: int) : bool = {
    val need = if (dirty) 12 + ((4-slot)%4) else 0
    if (cap < need) recordStep("flush", cap, slot, dirty, "Short_Output", 0, 0)
    else recordStep("flush", cap, 0, false, "Ok", need, (slot+need)/4)
  }
  action bad = recordStep("bad", 5, slot, dirty, "Nonfinite", 0, 0)
  action shortBlock = recordStep("short", 5, slot, dirty, "Length", 0, 0)
  action step = any {
    { nondet k = sizes.oneOf()
      process(k) },
    { nondet cap = caps.oneOf()
      flush(cap) },
    reset, bad, shortBlock
  }

  // Independently conserve sample counts and locate the last output boundary.
  val tailSize = if (not(activeBefore)) 0 else if (prior == 0) 12 else 16-prior
  val unchanged = slot == prior and dirty == activeBefore and written == 0 and hops == 0
  val safe = all {
    0 <= prior, prior < 4, activeBefore or prior == 0,
    0 <= slot, slot < 4, dirty or slot == 0,
    0 <= written, written <= n, 0 <= hops, hops <= 4,
    any {
      all { op == "init" or op == "reset", n == 0, slot == 0, not(dirty),
            written == 0, hops == 0, status == "Ok" },
      all { op == "process", sizes.contains(n), status == "Ok", written == n,
            dirty == (activeBefore or n > 0), prior+n == 4*hops+slot },
      all { op == "bad", n == 5, status == "Nonfinite", unchanged },
      all { op == "short", n == 5, status == "Length", unchanged },
      all { op == "flush", caps.contains(n),
            if (n < tailSize) (status == "Short_Output" and unchanged)
            else (status == "Ok" and written == tailSize and not(dirty)
              and slot == 0 and prior+written == 4*hops) }
    }
  }

  run recoveryTest = init.then(process(3)).then(bad)
    .expect(safe and slot == 3 and dirty).then(shortBlock)
    .expect(safe and slot == 3).then(process(10)).expect(safe and hops == 3 and slot == 1)
    .then(flush(14)).expect(safe and dirty).then(flush(15)).expect(safe and written == 15)
    .then(flush(0)).expect(safe and written == 0).then(process(4)).then(process(0))
    .expect(safe and dirty).then(process(1)).expect(safe and slot == 1)
    .then(reset).expect(safe and not(dirty))
}
