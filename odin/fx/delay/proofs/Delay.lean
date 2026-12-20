-- The two calls to carve start at zero and request N/2 and N-N/2.
def delayClamp (n d : Nat) : Nat := min (max d 1) n

def tapIndex (p d n : Nat) : Nat :=
  if p ≥ d then p - d else n - (d - p)

theorem clamped_tap (n p d : Nat) (hn : 0 < n) (hp : p < n) :
    tapIndex p (delayClamp n d) n = (p + n - delayClamp n d) % n ∧
    tapIndex p (delayClamp n d) n < n := by
  have hd : 1 ≤ delayClamp n d := by
    simp only [delayClamp]
    omega
  have hdn : delayClamp n d ≤ n := Nat.min_le_right _ _
  have hb : tapIndex p (delayClamp n d) n < n := by
    simp only [tapIndex]
    split <;> omega
  constructor
  · unfold tapIndex
    split <;> rename_i h
    · have he : p + n - delayClamp n d = n + (p - delayClamp n d) := by omega
      rw [he, Nat.add_mod, Nat.mod_self, Nat.zero_add]
      simp [Nat.mod_eq_of_lt (show p - delayClamp n d < n by omega)]
    · have he : p + n - delayClamp n d = n - (delayClamp n d - p) := by omega
      rw [he, Nat.mod_eq_of_lt (by omega)]
  · exact hb

-- Both interpolation arguments are independently clamped by tap. The
-- inequalities place the resulting absolute indices in disjoint half-open
-- regions, including when N is odd and either head is nonzero.
theorem carved_interpolation (N leftHead rightHead i : Nat)
    (hN : 2 ≤ N) (hl : leftHead < N / 2)
    (hr : rightHead < N - N / 2) :
    0 < N / 2 ∧ 0 < N - N / 2 ∧
    (∀ d ∈ [i, i + 1],
      tapIndex leftHead (delayClamp (N / 2) d) (N / 2) =
        (leftHead + N / 2 - delayClamp (N / 2) d) % (N / 2) ∧
      tapIndex rightHead (delayClamp (N - N / 2) d) (N - N / 2) =
        (rightHead + (N - N / 2) - delayClamp (N - N / 2) d) % (N - N / 2) ∧
      tapIndex leftHead (delayClamp (N / 2) d) (N / 2) < N / 2 ∧
      N / 2 ≤ N / 2 + tapIndex rightHead (delayClamp (N - N / 2) d) (N - N / 2) ∧
      N / 2 + tapIndex rightHead (delayClamp (N - N / 2) d) (N - N / 2) < N) := by
  have hleft : 0 < N / 2 := by omega
  have hright : 0 < N - N / 2 := by omega
  refine ⟨hleft, hright, ?_⟩
  intro d _
  have l := clamped_tap (N / 2) leftHead d hleft hl
  have r := clamped_tap (N - N / 2) rightHead d hright hr
  exact ⟨l.1, r.1, l.2, by omega, by omega⟩

#print axioms carved_interpolation
