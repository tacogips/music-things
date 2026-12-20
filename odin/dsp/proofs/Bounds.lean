-- Mathematical bounds corresponding to the runtime guards.
theorem complete_frame (frame channel channels count : Nat)
    (_hc : 0 < channels) (hf : frame < count / channels)
    (hch : channel < channels) : frame * channels + channel < count := by
  have h := Nat.div_mul_le_self count channels
  have h' : (frame + 1) * channels ≤ (count / channels) * channels :=
    Nat.mul_le_mul_right channels (by omega)
  rw [Nat.add_mul, Nat.one_mul] at h'
  omega

theorem carve_bounds (start n size : Nat) (hs : start ≤ size)
    (hn : n ≤ size - start) : start + n ≤ size := by omega

theorem adjacent_disjoint (start n next k : Nat)
    (h : start + n ≤ next) (hk : k < n) : start + k < next := by omega

theorem head_closure (p n : Nat) (hn : 0 < n) (hp : p < n) :
    (if p + 1 = n then 0 else p + 1) < n := by split <;> omega

theorem tap_bounds (p d n : Nat) (hp : p < n) (hd : 1 ≤ d) (_hdn : d ≤ n) :
    (if p ≥ d then p - d else n - (d - p)) < n := by split <;> omega

theorem successor_bounds (i n : Nat) (_hi : 1 ≤ i) (hn : i < n) :
    i ≤ n ∧ i + 1 ≤ n := by omega

theorem write_other (memory : Nat → α) (slot other : Nat) (value : α)
    (h : other ≠ slot) : (fun i => if i = slot then value else memory i) other = memory other := by
  simp [h]

theorem failed_identity (memory : Nat → α) (slot : Nat) (value : α) :
    (if false then (fun i => if i = slot then value else memory i) else memory) = memory := by rfl

-- A successful write stays inside its granted region and therefore cannot
-- change any location belonging to a subsequent non-overlapping region.
theorem write_preserves_next_region (memory : Nat → α)
    (offset length head next index : Nat) (value : α)
    (hh : head < length) (hnext : offset + length ≤ next)
    (hi : next ≤ index) :
    (fun i => if i = offset + head then value else memory i) index = memory index := by
  have hne : index ≠ offset + head := by omega
  simp [hne]

-- Validation failure leaves both memory and the head unchanged.
theorem invalid_transition_identity (valid : Bool) (memory : Nat → α)
    (head slot : Nat) (value : α) (next : Nat) (h : valid = false) :
    (if valid then ((fun i => if i = slot then value else memory i), next)
     else (memory, head)) = (memory, head) := by
  simp [h]

-- The branch used by tap agrees with circular subtraction, without forming
-- the potentially overflowing native integer sum p + n in the runtime.
theorem tap_modular (p d n : Nat) (hp : p < n) (hd : 1 ≤ d) (hdn : d ≤ n) :
    (if p ≥ d then p - d else n - (d - p)) = (p + n - d) % n := by
  have hn : 0 < n := by omega
  split <;> rename_i h
  · have hb : p + n - d = n + (p - d) := by omega
    rw [hb, Nat.add_mod, Nat.mod_self, Nat.zero_add]
    simp [Nat.mod_eq_of_lt (show p - d < n by omega)]
  · have hb : p + n - d = n - (d - p) := by omega
    rw [hb, Nat.mod_eq_of_lt (by omega)]

-- A successful store changes its selected location and no other location.
theorem write_selected (memory : Nat → α) (slot : Nat) (value : α) :
    (fun i => if i = slot then value else memory i) slot = value := by
  simp

-- The guarded arithmetic fits any native maximum that contains the arena.
theorem native_carve_intermediates (start n size max : Nat)
    (hs : start ≤ size) (hn : n ≤ size - start) (hm : size ≤ max) :
    size - start ≤ max ∧ start + n ≤ max := by omega

theorem native_frame_intermediates (frame channel channels count max : Nat)
    (hc : 0 < channels) (hf : frame < count / channels)
    (hch : channel < channels) (hm : count ≤ max) :
    frame * channels ≤ max ∧ frame * channels + channel ≤ max := by
  have h := complete_frame frame channel channels count hc hf hch
  omega

theorem native_delay_intermediates (offset length head size max : Nat)
    (ho : offset ≤ size) (hl : length ≤ size - offset)
    (hh : head < length) (hm : size ≤ max) :
    offset + head ≤ max ∧ head + 1 ≤ max := by omega

theorem native_tap_intermediates (p d n max : Nat)
    (hp : p < n) (hd : d ≤ n) (hm : n ≤ max) :
    p - d ≤ max ∧ d - p ≤ max ∧ n - (d - p) ≤ max := by omega

#print axioms complete_frame
#print axioms carve_bounds
#print axioms adjacent_disjoint
#print axioms head_closure
#print axioms tap_bounds
#print axioms successor_bounds
#print axioms tap_modular
#print axioms write_selected
#print axioms write_other
#print axioms write_preserves_next_region
#print axioms failed_identity
#print axioms invalid_transition_identity
#print axioms native_carve_intermediates
#print axioms native_frame_intermediates
#print axioms native_delay_intermediates
#print axioms native_tap_intermediates
