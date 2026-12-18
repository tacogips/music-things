import Std

namespace Shifter

-- p is the number already buffered in this hop.
def latency (n h : Nat) := n - h
def rover (n h p : Nat) := latency n h + p
def next (h p : Nat) := if p+1 = h then 0 else p+1
def hit (h p : Nat) := if p+1 = h then 1 else 0

theorem fifo {n h p : Nat} (fit : h ≤ n) (valid : p < h) :
    rover n h p < n ∧ rover n h p - latency n h = p ∧
    (rover n h p + 1 = n ↔ p+1 = h) ∧ next h p < h ∧
    p+1 = hit h p * h + next h p := by
  unfold rover latency next hit
  split <;> simp <;> omega

-- (completed transforms, final slot), using the production tick.
def advance (h p : Nat) : Nat → Nat × Nat
  | 0 => (0,p)
  | k+1 =>
    let r := advance h p k
    (r.1 + hit h r.2, next h r.2)

theorem accounting {h p : Nat} (valid : p < h) (k : Nat) :
    (advance h p k).2 < h ∧ (advance h p k).1 ≤ k ∧
    p+k = (advance h p k).1 * h + (advance h p k).2 := by
  induction k with
  | zero => simp [advance, valid]
  | succ k ih =>
    have a := fifo (Nat.le_refl h) ih.1
    have b : hit h (advance h p k).2 ≤ 1 := by unfold hit; split <;> omega
    simp only [advance, Nat.add_mul]
    omega

theorem partition (h p a b : Nat) :
    advance h p (a+b) =
      ((advance h p a).1 + (advance h (advance h p a).2 b).1,
       (advance h (advance h p a).2 b).2) := by
  induction b with
  | zero => simp [advance]
  | succ b ih =>
    rw [Nat.add_succ, advance, ih]
    simp only [advance, Nat.add_assoc]

def pad (h p : Nat) := if p = 0 then 0 else h-p
def tailCount (n h p : Nat) (dirty : Bool) :=
  if dirty then pad h p + latency n h + n else 0

theorem finishHop {h p : Nat} (valid : p < h) :
    pad h p < h ∧ p + pad h p = (if p = 0 then 0 else h) := by
  unfold pad
  split <;> omega

-- d = hop count per frame. Last covering frame ends L after alignment.
theorem drain {n h p d : Nat} (valid : p < h) (fit : h ≤ n)
    (multiple : n = d*h) (bound : n ≤ 8192) :
    tailCount n h p true < 16384 ∧
    p + tailCount n h p true + h =
      (if p = 0 then 0 else h) + d*h + d*h ∧
    tailCount n h p true - (pad h p + latency n h) = n := by
  have a := finishHop valid
  simp only [tailCount, ite_true, latency]
  omega

-- At exclusive end E the window is [E-n,E). The following hop
-- starts its window at or beyond the exclusive real input end t.
theorem lastWindow {n h p t : Nat} (fit : h ≤ n) (valid : p < h) :
    let e := t + pad h p + latency n h
    t ≤ e ∧ e < t+n ∧ t+n ≤ e+h ∧
      t + tailCount n h p true = e+n := by
  have a := finishHop valid
  simp only [tailCount, ite_true, latency]
  omega

def flush (n h p cap : Nat) (dirty : Bool) : Bool × Nat × Nat × Bool :=
  let t := tailCount n h p dirty
  if cap < t then (false,0,p,dirty) else (true,t,0,false)

theorem retry {n h p cap : Nat} {dirty : Bool}
    (short : cap < tailCount n h p dirty) :
    flush n h p cap dirty = (false,0,p,dirty) := by simp [flush, short]

theorem drained (n h p : Nat) (dirty : Bool) :
    flush n h p (tailCount n h p dirty) dirty =
      (true,tailCount n h p dirty,0,false) ∧
    flush n h 0 0 false = (true,0,0,false) := by
  simp [flush, tailCount]

def pairAt (k : Nat) := (2*k, 2*k+1)
def destination (n candidate : Nat) : Option Nat :=
  if candidate ≤ n/2 then some candidate else none

theorem remap {n candidate j : Nat} (lo : 2 ≤ n)
    (used : destination n candidate = some j) :
    j = candidate ∧ j < n/2+1 ∧ (pairAt j).2 < 2*n := by
  unfold destination at used
  split at used
  · simp at used
    simp only [pairAt]
    omega
  · contradiction

theorem dropHigh {n candidate : Nat} (above : n/2 < candidate) :
    destination n candidate = none := by simp [destination, Nat.not_le.mpr above]

def butterfly (base span lane : Nat) :=
  (pairAt (base+lane), pairAt (base+lane+span))

theorem butterflyBounds {n base span lane : Nat}
    (block : base+2*span ≤ n) (inside : lane < span) :
    (butterfly base span lane).1.2 < (butterfly base span lane).2.1 ∧
    (butterfly base span lane).2.2 < 2*n := by
  simp only [butterfly, pairAt]
  omega

-- Reverse bits low first, growing the accumulator one bit per iteration.
def appendBit (j x : Nat) := 2*j + x%2

theorem reverseStep {j limit : Nat} (small : j < limit) (x : Nat) :
    appendBit j x < 2*limit := by unfold appendBit; omega

theorem pairBounds {k n : Nat} (inside : k < n) :
    (pairAt k).1 < (pairAt k).2 ∧ (pairAt k).2 < 2*n := by
  simp only [pairAt]
  omega

def sourceSlot (h i : Nat) := h+i

theorem slide {n h i : Nat} (fit : h ≤ n) (inside : i < n) :
    sourceSlot h i < 2*n ∧ (i < latency n h ↔ sourceSlot h i < n) := by
  unfold sourceSlot latency
  omega

-- Native tests must reproduce these rows from actual transitions and helpers.
theorem vectors :
    advance 4 0 0 = (0,0) ∧ advance 4 3 1 = (1,0) ∧
    advance 4 3 10 = (3,1) ∧ advance 1 0 3 = (3,0) ∧
    rover 8192 256 255 = 8191 ∧
    flush 8 4 1 14 true = (false,0,1,true) ∧
    flush 8 4 1 15 true = (true,15,0,false) ∧
    tailCount 8 4 0 true = 12 ∧ tailCount 8192 1 0 true = 16383 ∧
    destination 8 4 = some 4 ∧ destination 8 5 = none ∧
    butterfly 4096 2048 2047 = ((12286,12287),(16382,16383)) ∧
    appendBit 4095 1 = 8191 ∧ sourceSlot 8192 8191 = 16383 := by decide

end Shifter
