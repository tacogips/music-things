-- The ideal update is the convex combination ((d-c)*level + c*target)/d.
-- The inequalities below avoid division and hold for every positive scale.
theorem follower_bounds (level target c d : Int)
    (_hd : 0 < d) (hc : 0 ≤ c) (hcd : c ≤ d) :
    min level target * d ≤ (d - c) * level + c * target ∧
    (d - c) * level + c * target ≤ max level target * d := by
  have hdc : 0 ≤ d - c := by omega
  have hl : 0 ≤ level - min level target := by omega
  have ht : 0 ≤ target - min level target := by omega
  have hu : 0 ≤ max level target - level := by omega
  have hv : 0 ≤ max level target - target := by omega
  have h1 := Int.mul_nonneg hdc hl
  have h2 := Int.mul_nonneg hc ht
  have h3 := Int.mul_nonneg hdc hu
  have h4 := Int.mul_nonneg hc hv
  simp only [Int.mul_sub, Int.sub_mul] at h1 h2 h3 h4 ⊢
  rw [Int.mul_comm (min level target) d, Int.mul_comm (max level target) d]
  omega
