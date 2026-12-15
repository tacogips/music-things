/-
Scheduler obligations beyond the reference file:

* the natural sum `playhead + frames` of the reference model versus the native
  saturating add (`sat_add` in odin/rt/core): equal while the sum is
  representable, otherwise u64 maximum; the end is never above u64 maximum, so
  an event at u64 maximum is never due under the exclusive-end convention;
* the due-event dispatch step is complete (everything strictly before the end
  is dispatched) and sound (nothing else), keeps tie order, and preserves every
  event exactly once.
-/

namespace RtProofs.Scheduler

/-- Native saturating addition on u64. -/
def satAdd (a b : Nat) : Nat :=
  if a + b ≤ 18446744073709551615 then a + b else 18446744073709551615

theorem satAdd_natural (a b : Nat) (h : a + b ≤ 18446744073709551615) :
    satAdd a b = a + b := by
  unfold satAdd
  simp [h]

theorem satAdd_bounded (a b : Nat) : satAdd a b ≤ 18446744073709551615 := by
  unfold satAdd
  split <;> omega

theorem satAdd_saturates (a b : Nat) (h : 18446744073709551615 < a + b) :
    satAdd a b = 18446744073709551615 := by
  unfold satAdd
  split <;> omega

theorem satAdd_ge_left (a b : Nat) (ha : a ≤ 18446744073709551615) : a ≤ satAdd a b := by
  unfold satAdd
  split <;> omega

theorem satAdd_monotone_left (a a' b : Nat) (h : a ≤ a') : satAdd a b ≤ satAdd a' b := by
  unfold satAdd
  split <;> split <;> omega

/-- An event at u64 maximum is never due: the exclusive end cannot exceed it. -/
theorem max_event_never_due (playhead frames : Nat) :
    ¬ (18446744073709551615 < satAdd playhead frames) := by
  have h := satAdd_bounded playhead frames
  omega

/-- Events as (sample, payload). -/
def dispatchDue {α : Type} (e : Nat) : List (Nat × α) → List (Nat × α) × List (Nat × α)
  | [] => ([], [])
  | x :: xs =>
    if x.1 < e then (x :: (dispatchDue e xs).1, (dispatchDue e xs).2)
    else ([], x :: xs)

/-- Non-decreasing samples, all at least `bound`. -/
def Sorted {α : Type} (bound : Nat) : List (Nat × α) → Prop
  | [] => True
  | x :: xs => bound ≤ x.1 ∧ Sorted x.1 xs

/-- Every event is dispatched or kept pending, exactly once, in the original order
(including ties). -/
theorem dispatchDue_append {α : Type} (e : Nat) (l : List (Nat × α)) :
    (dispatchDue e l).1 ++ (dispatchDue e l).2 = l := by
  induction l with
  | nil => simp [dispatchDue]
  | cons x xs ih =>
    by_cases h : x.1 < e
    · simp [dispatchDue, h, ih]
    · simp [dispatchDue, h]

/-- Soundness: every dispatched event is strictly before the end. -/
theorem dispatchDue_dispatched_due {α : Type} (e : Nat) (l : List (Nat × α)) :
    ∀ y ∈ (dispatchDue e l).1, y.1 < e := by
  induction l with
  | nil =>
    intro y hy
    simp [dispatchDue] at hy
  | cons x xs ih =>
    by_cases h : x.1 < e
    · intro y hy
      have hd : (dispatchDue e (x :: xs)).1 = x :: (dispatchDue e xs).1 := by
        simp [dispatchDue, h]
      rw [hd] at hy
      rcases List.mem_cons.mp hy with rfl | hy'
      · exact h
      · exact ih y hy'
    · intro y hy
      have hd : (dispatchDue e (x :: xs)).1 = [] := by
        simp [dispatchDue, h]
      rw [hd] at hy
      simp at hy

theorem sorted_all_ge {α : Type} (l : List (Nat × α)) (b : Nat) (h : Sorted b l) :
    ∀ y ∈ l, b ≤ y.1 := by
  induction l generalizing b with
  | nil =>
    intro y hy
    simp at hy
  | cons x xs ih =>
    intro y hy
    rcases h with ⟨hb, hs⟩
    rcases List.mem_cons.mp hy with rfl | hy'
    · exact hb
    · have hge := ih x.1 hs y hy'
      omega

/-- Completeness: in a sorted list nothing left pending is due. -/
theorem dispatchDue_pending_not_due {α : Type} (e : Nat) (l : List (Nat × α)) (b : Nat)
    (hs : Sorted b l) : ∀ y ∈ (dispatchDue e l).2, e ≤ y.1 := by
  induction l generalizing b with
  | nil =>
    intro y hy
    simp [dispatchDue] at hy
  | cons x xs ih =>
    rcases hs with ⟨_, hs'⟩
    by_cases h : x.1 < e
    · intro y hy
      have hd : (dispatchDue e (x :: xs)).2 = (dispatchDue e xs).2 := by
        simp [dispatchDue, h]
      rw [hd] at hy
      exact ih x.1 hs' y hy
    · intro y hy
      have hd : (dispatchDue e (x :: xs)).2 = x :: xs := by
        simp [dispatchDue, h]
      rw [hd] at hy
      rcases List.mem_cons.mp hy with rfl | hy'
      · omega
      · have hge := sorted_all_ge xs x.1 hs' y hy'
        omega

end RtProofs.Scheduler
