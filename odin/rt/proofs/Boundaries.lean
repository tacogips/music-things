namespace RtCore
theorem split_phase (d r a b : Nat) :
    (d - r < a + b ↔ d - r < a ∨ (a ≤ d - r ∧ d - (r + a) < b)) ∧
    d - (r + a) = (d - r) - a := by omega

theorem deferred (d : UInt64) :
    boundary_fires_now d d = false ∧ boundary_pending d d = true ∧
    boundary_fires_now d 0 = false ∧ event_due d d = false ∧
    ring_transfer_count 0 d = 0 := by
  simp [boundary_fires_now, boundary_pending, event_due, ring_transfer_count_eq]
  exact u64_min_eq_left (show (0 : UInt64) ≤ d from by change (0 : Nat) ≤ d.toNat; exact Nat.zero_le _)

theorem fixture_phase :
    (2 * 50 + 4) / (2 * 4) = (13 : Nat) ∧
    (2 * (5000 - 150) + 200) / (2 * 200) = (24 : Nat) := by decide
end RtCore
theorem half_up_due (gap speed frames : Nat) (hs : 0 < speed) :
    (2 * gap + speed) / (2 * speed) ≤ frames ↔
    2 * gap < 2 * (frames * speed) + speed := by
  rw [← Nat.lt_succ_iff, Nat.div_lt_iff_lt_mul (by omega), Nat.succ_mul frames (2 * speed),
      Nat.mul_left_comm frames 2 speed]
  omega

theorem grid_deadline (k : Nat) (s : Nat) (h : s = 50 ∨ s = 100 ∨ s = 200) :
    ∃ n : Nat, 200 * k = n * s := by
  rcases h with rfl | rfl | rfl
  · exact ⟨4*k, by omega⟩
  · exact ⟨2*k, by omega⟩
  · exact ⟨k, by omega⟩
example : 100 % 200 ≠ 0 ∧ (2 * 4900 + 200) / 400 = 25 := by decide
