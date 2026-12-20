// Finite projection of the ring positions in machine.qnt. The other
// observables are checked by trace replay, not by this bounds invariant.
module ring_bounds {
  var slot: int
  var history: int
  action init = all { slot' = 0, history' = 0 }
  action advance = any {
    all { slot' = (slot + 1) % 16, history' = (history + 1) % 512 },
    all { slot' = slot, history' = history },
    all { slot' = 0, history' = 0 },
  }
  val invariant = slot >= 0 and slot < 16 and history >= 0 and history < 512
}
