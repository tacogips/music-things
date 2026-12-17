import Std

namespace Tracker

-- Frame k uses [k*h, k*h+w). t counts accepted samples since reset.
def frames (w h t : Nat) : Nat :=
  if t < w then 0 else (t - w) / h + 1

theorem completed {w h t k : Nat} (hp : 0 < h) :
    k < frames w h t ↔ k*h + w ≤ t := by
  unfold frames
  split
  · omega
  · have eq := Nat.le_div_iff_mul_le hp (x := k) (y := t - w)
    omega

theorem first {w h : Nat} : frames w h w = 1 := by
  simp [frames]

theorem hop {w h k : Nat} (hp : 0 < h) :
    frames w h (k*h + w) = k + 1 := by
  have lo := (completed (w := w) (t := k*h+w) (k := k) hp).2 (by omega)
  have hi := (completed (w := w) (t := k*h+w) (k := k+1) hp)
  rw [Nat.succ_mul] at hi
  omega

theorem monotone {w h a b : Nat} (hp : 0 < h) (ab : a ≤ b) :
    frames w h a ≤ frames w h b := by
  apply Nat.le_of_not_gt
  intro bad
  have x := (completed hp).1 bad
  exact (Nat.lt_irrefl _) ((completed hp).2 (Nat.le_trans x ab))

-- The sample loop compares its new total with the next exclusive end.
theorem tick {w h t : Nat} (hp : 0 < h) :
    frames w h (t+1) =
      if t+1 = frames w h t * h + w then frames w h t + 1 else frames w h t := by
  have next := completed (w := w) (t := t) (k := frames w h t) hp
  split
  · rename_i eq
    exact eq.symm ▸ (hop (w := w) (k := frames w h t) hp)
  · have upper := completed (w := w) (t := t+1) (k := frames w h t) hp
    have lower := monotone (w := w) (b := t+1) hp (by omega : t ≤ t+1)
    omega

def due (w h t n : Nat) := frames w h (t+n) - frames w h t

theorem capacity {w h t n : Nat} (hp : 0 < h) : due w h t n ≤ n := by
  unfold due
  induction n with
  | zero => simp
  | succ n ih =>
    rw [← Nat.add_assoc, tick hp]
    split <;> omega

theorem block {w h t n k : Nat} (hp : 0 < h) :
    (frames w h t ≤ k ∧ k < frames w h t + due w h t n) ↔
    (t < k*h+w ∧ k*h+w ≤ t+n) := by
  have a := completed (w := w) (t := t) (k := k) hp
  have b := completed (w := w) (t := t+n) (k := k) hp
  unfold due
  omega

theorem partition {w h t a b : Nat} (hp : 0 < h) :
    due w h t (a+b) = due w h t a + due w h (t+a) b := by
  have x := monotone (w := w) hp (Nat.le_add_right t a)
  have y := monotone (w := w) hp (Nat.le_add_right (t+a) b)
  unfold due
  rw [← Nat.add_assoc]
  omega

structure Stream where
  total : Nat
  previous : Option Nat
  confidence : Int

def reset (_ : Stream) : Stream := ⟨0, none, -1⟩

theorem fresh (s : Stream) {w h n : Nat} (wp : 0 < w) :
    (reset s).previous = none ∧ (reset s).confidence = -1 ∧
    (reset s).total % w = 0 ∧ due w h (reset s).total n = frames w h n := by
  simp [reset, due, frames, wp]

-- At exclusive end t, absolute position t-w+i is still resident.
theorem readIndex {t w i : Nat} (full : w ≤ t) (inside : i < w) :
    t-w+i < t ∧ (t%w+i)%w < w ∧ (t%w+i)%w = (t-w+i)%w := by
  refine ⟨by omega, Nat.mod_lt _ (by omega), ?_⟩
  rw [Nat.mod_add_mod, show t = t-w+w by omega]
  simp [Nat.add_right_comm (t-w) w i]

theorem pairIndex {i count w : Nat} (inside : i < count/2) (fits : count ≤ w) :
    2*i < count ∧ 2*i+1 < count ∧ i < w := by omega

theorem distanceIndex {a b count w : Nat} (sorted : a < b) (inside : b < count)
    (fits : count ≤ w) : 0 < b-a ∧ b-a < w := by omega

end Tracker
