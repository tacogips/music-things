def slot (stage channel : Nat) : Nat := 2 * stage + channel

theorem slot_bounds (count stage channel : Nat)
    (hc : count = 1 ∨ count = 2 ∨ count = 4 ∨ count = 8)
    (hs : stage < count) (hch : channel < 2) :
    slot stage channel < 2 * count ∧ slot stage channel < 16 := by
  simp only [slot]
  omega

theorem slot_inverse (stage channel : Nat) (h : channel < 2) :
    slot stage channel / 2 = stage ∧ slot stage channel % 2 = channel := by
  simp only [slot]
  omega

theorem slot_surjective (count index : Nat) (h : index < 2 * count) :
    index / 2 < count ∧ index % 2 < 2 ∧ slot (index / 2) (index % 2) = index := by
  simp only [slot]
  omega

theorem slot_injective (a b c d : Nat) (hb : b < 2) (hd : d < 2)
    (h : slot a b = slot c d) : a = c ∧ b = d := by
  simp only [slot] at h
  omega

theorem slot_successor (stage channel : Nat) (h : channel < 2) :
    slot (stage + 1) channel = slot stage channel + 2 ∧
    slot (stage + 1) channel % 2 = channel := by
  simp only [slot]
  omega

#print axioms slot_bounds
#print axioms slot_inverse
#print axioms slot_surjective
#print axioms slot_injective
#print axioms slot_successor
