-- Model of parameters.odin's set: descriptor validity includes initialization,
-- successful describe, and a count no greater than the 28 parameter cells.
-- The caller supplies the post-NaN default substitution as `value`; native
-- floating-point comparisons and descriptor validity are integration assumptions.
namespace FxParameterWrite

def bounded (minimum maximum value : Int) : Int :=
  min maximum (max minimum value)

def accepted (initialized described : Bool) (count : Nat) (index : Int) : Prop :=
  initialized = true ∧ described = true ∧ 0 ≤ index ∧ index < count

instance (initialized described : Bool) (count : Nat) (index : Int) :
    Decidable (accepted initialized described count index) := by
  unfold accepted
  infer_instance

def write (cells : Nat → Int) (initialized described : Bool) (count : Nat)
    (index minimum maximum value : Int) : Nat → Int :=
  if accepted initialized described count index then
    fun cell => if (cell : Int) = index then bounded minimum maximum value else cells cell
  else cells

theorem accepted_write_active (initialized described : Bool) (count : Nat)
    (index : Int) (h : accepted initialized described count index)
    (capacity : count ≤ 28) : 0 ≤ index ∧ index < count ∧ index < 28 := by
  rcases h with ⟨_, _, nonnegative, active⟩
  exact ⟨nonnegative, active, by omega⟩

theorem accepted_write_stores_bounded (cells : Nat → Int)
    (initialized described : Bool) (count : Nat) (index minimum maximum value : Int)
    (h : accepted initialized described count index) :
    write cells initialized described count index minimum maximum value index.toNat =
      bounded minimum maximum value := by
  have hi : (index.toNat : Int) = index := Int.toNat_of_nonneg h.2.2.1
  simp [write, h, hi]

theorem bounded_in_range (minimum maximum value : Int) (h : minimum ≤ maximum) :
    minimum ≤ bounded minimum maximum value ∧ bounded minimum maximum value ≤ maximum := by
  simp only [bounded]
  omega

theorem accepted_write_preserves_other (cells : Nat → Int)
    (initialized described : Bool) (count : Nat) (index minimum maximum value : Int)
    (cell : Nat) (h : (cell : Int) ≠ index) :
    write cells initialized described count index minimum maximum value cell = cells cell := by
  unfold write
  split <;> simp [h]

theorem rejected_write_preserves (cells : Nat → Int)
    (initialized described : Bool) (count : Nat) (index minimum maximum value : Int)
    (h : ¬ accepted initialized described count index) :
    write cells initialized described count index minimum maximum value = cells := by
  simp [write, h]

end FxParameterWrite
