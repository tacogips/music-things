-- Mathematical contracts for clipped table writes and circular advancement.
-- Native pointer arithmetic and floating-point behavior require separate checks.
theorem clipped_write_bounds (base table layout offset : Nat)
    (h : offset < min layout (table - base)) :
    offset < layout ∧ base + offset < table := by
  have hl := Nat.lt_of_lt_of_le h (Nat.min_le_left _ _)
  have ht := Nat.lt_of_lt_of_le h (Nat.min_le_right _ _)
  omega

theorem frame_write_bounds (frame width frames channel : Nat)
    (hf : frame < frames) (hc : channel < width) :
    frame * width + channel < frames * width := by
  have h := Nat.mul_le_mul_right width (show frame + 1 ≤ frames by omega)
  rw [Nat.add_mul, Nat.one_mul] at h
  omega

theorem ring_advance_bounds (slot steps capacity : Nat) (h : 0 < capacity) :
    (slot + steps) % capacity < capacity := Nat.mod_lt _ h

theorem ring_advance_composes (slot first second capacity : Nat) :
    ((slot + first) % capacity + second) % capacity =
      (slot + (first + second)) % capacity := by
  rw [Nat.add_mod, Nat.add_mod]
  simp [Nat.add_assoc]

-- The frame cursor occupies the first cell after the frame payload.
theorem frame_cursor_in_layout (frames width : Nat) :
    frames * width < frames * width + 1 := by
  omega

-- Every frame payload cell precedes the cursor cell.
theorem frame_write_before_cursor (frame width frames channel : Nat)
    (hf : frame < frames) (hc : channel < width) :
    frame * width + channel < frames * width := by
  exact frame_write_bounds frame width frames channel hf hc

-- Iterating one ring step agrees with modular advancement.
def ringSteps (capacity slot : Nat) : Nat → Nat
  | 0 => slot
  | n + 1 => (ringSteps capacity slot n + 1) % capacity

theorem ringSteps_eq (capacity slot steps : Nat) (h : slot < capacity) :
    ringSteps capacity slot steps = (slot + steps) % capacity := by
  induction steps with
  | zero => simp [ringSteps, Nat.mod_eq_of_lt h]
  | succ n ih =>
    simp only [ringSteps, ih, Nat.add_succ]
    exact ring_advance_composes slot n 1 capacity

theorem ringSteps_bounds (capacity slot steps : Nat) (h : slot < capacity) :
    ringSteps capacity slot steps < capacity := by
  rw [ringSteps_eq capacity slot steps h]
  exact Nat.mod_lt _ (by omega)
