-- In fft_run, size = s = 2*h, start = q*s and step = n/s.
-- The stage divides n; k indexes a butterfly within its block.
theorem fft_index_bounds (n s h q k max : Nat)
    (hs : s = 2*h) (hh : 0 < h) (hd : s ∣ n)
    (hq : q < n/s) (hk : k < h) (hm : n ≤ max) :
    q*s+k < q*s+k+h ∧ q*s+k+h < n ∧ k*(n/s) < n/2 ∧
    q*s ≤ max ∧ q*s+k ≤ max ∧ q*s+k+h ≤ max ∧
    k*(n/s) ≤ max := by
  have hspos : 0 < s := by omega
  have hn : n / s * s = n := Nat.div_mul_cancel hd
  have hblock : (q+1)*s ≤ n := by
    calc
      (q+1)*s ≤ (n/s)*s := Nat.mul_le_mul_right s (by omega)
      _ = n := hn
  have hstep : 0 < n/s := by omega
  have htw : (k+1)*(n/s) ≤ h*(n/s) :=
    Nat.mul_le_mul_right (n/s) (by omega)
  have hn2 : n = 2*(h*(n/s)) := by
    calc
      n = (n/s)*s := hn.symm
      _ = 2*(h*(n/s)) := by rw [hs]; ac_rfl
  have ht : k*(n/s) < n/2 := by
    rw [Nat.add_mul, Nat.one_mul] at htw
    omega
  rw [Nat.add_mul, Nat.one_mul] at hblock
  omega

#print axioms fft_index_bounds
