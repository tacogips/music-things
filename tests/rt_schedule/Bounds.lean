import odin.rt.proofs.Core

namespace RtCore

theorem sat_add_exact (a b : UInt64) :
    sat_add a b = some (if a.toNat + b.toNat < 18446744073709551616
      then a + b else 18446744073709551615) := by
  have bound : a.toNat < 18446744073709551616 := a.toNat_lt
  have le : a.toNat ≤ (18446744073709551615 : UInt64).toNat := by
    change a.toNat ≤ 18446744073709551615
    omega
  have sub := UInt64.toNat_sub_of_le _ _ (UInt64.le_iff_toNat_le.mpr le)
  have test : b > (18446744073709551615 : UInt64) - a ↔
      ¬ a.toNat + b.toNat < 18446744073709551616 := by
    rw [gt_iff_lt, UInt64.lt_iff_toNat_lt, sub]
    change 18446744073709551615 - a.toNat < b.toNat ↔ _
    omega
  change a.toNat ≤ 18446744073709551615 at le
  by_cases fits : a.toNat + b.toNat < 18446744073709551616
  · have small := mt test.mp (not_not_intro fits)
    rw [gt_iff_lt] at small
    simp [sat_add, raven_sub_u64, le, small, raven_add_u64, fits]
  · have large := test.mpr fits
    rw [gt_iff_lt] at large
    simp [sat_add, raven_sub_u64, le, large, fits]

theorem block_end_total (start frames : UInt64) : block_end_no_fault start frames := by
  simp [block_end_no_fault, block_end, sat_add_exact]

theorem right_boundary_pending (stop : UInt64) : event_due stop stop = false := by
  simp [event_due]

end RtCore
