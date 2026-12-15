/-
Reference obligations for the SPSC ring (ported unchanged from the fd3d57a
snapshot, crates/rt/formal/RingBuffer.lean). Mathematical contract over an
abstract state; independent of the Odin implementation. The wrapped-counter,
bulk-transfer and masked-slot bridge lives in RingExtra.lean.
-/

namespace MusicThingsRt.RingBuffer

/-- Abstract state of an SPSC ring buffer with capacity `cap > 0`. -/
structure State (α : Type) where
  cap : Nat
  writePos : Nat
  readPos : Nat
  buf : Nat → Option α

/-- Core SPSC invariant: positive capacity, `readPos ≤ writePos`, and `len ≤ cap`. -/
def Valid {α : Type} (s : State α) : Prop :=
  0 < s.cap ∧ s.readPos ≤ s.writePos ∧ s.writePos - s.readPos ≤ s.cap

def len {α : Type} (s : State α) : Nat :=
  s.writePos - s.readPos

def freeSpace {α : Type} (s : State α) : Nat :=
  s.cap - len s

/-- Initial empty ring buffer of capacity `cap`. -/
def init (α : Type) (cap : Nat) : State α :=
  { cap := cap, writePos := 0, readPos := 0, buf := fun _ => none }

theorem init_valid {α : Type} (cap : Nat) (hcap : 0 < cap) : Valid (init α cap) := by
  exact ⟨hcap, Nat.le_refl 0, by simp [init]⟩

/-- Push one item when space is available. -/
def push {α : Type} (s : State α) (v : α) : State α :=
  if len s < s.cap then
    { s with
      writePos := s.writePos + 1
      buf := fun i => if i = s.writePos % s.cap then some v else s.buf i }
  else
    s

/-- Pop one item when non-empty. -/
def pop {α : Type} (s : State α) : Option α × State α :=
  if s.readPos < s.writePos then
    (s.buf (s.readPos % s.cap), { s with readPos := s.readPos + 1 })
  else
    (none, s)

theorem push_preserves_valid {α : Type} (s : State α) (v : α) (h : Valid s) :
    Valid (push s v) := by
  rcases h with ⟨hcap, hle, hbound⟩
  unfold push len Valid
  split
  · next hlt =>
    simp only
    exact ⟨hcap, by omega, by omega⟩
  · exact ⟨hcap, hle, hbound⟩

theorem push_increments_len {α : Type} (s : State α) (v : α)
    (h : Valid s) (hlt : len s < s.cap) :
    len (push s v) = len s + 1 := by
  rcases h with ⟨_, hle, _⟩
  unfold push len at *
  simp [hlt]
  omega

theorem pop_preserves_valid {α : Type} (s : State α) (h : Valid s) :
    Valid (pop s).2 := by
  rcases h with ⟨hcap, hle, hbound⟩
  unfold pop Valid
  split
  · next hlt =>
    simp only
    exact ⟨hcap, by omega, by omega⟩
  · exact ⟨hcap, hle, hbound⟩

theorem pop_decrements_len {α : Type} (s : State α)
    (h : Valid s) (hne : 0 < len s) :
    len (pop s).2 = len s - 1 := by
  rcases h with ⟨_, hle, _⟩
  unfold pop len at *
  have hlt : s.readPos < s.writePos := by omega
  simp [hlt]
  omega

/--
Slot disjointness: when the buffer is not full (`len s < s.cap`), the next
write slot `s.writePos % s.cap` cannot collide with any unread element's slot
`k % s.cap` for `s.readPos ≤ k < s.writePos`.
-/
theorem write_slot_disjoint_from_unread {α : Type} (s : State α)
    (h : Valid s) (hlt : len s < s.cap) (k : Nat)
    (hk1 : s.readPos ≤ k) (hk2 : k < s.writePos) :
    k % s.cap ≠ s.writePos % s.cap := by
  rcases h with ⟨hcap, hle, _⟩
  unfold len at hlt
  intro heq
  have hdiff_lt : s.writePos - k < s.cap := by omega
  have hdiff_pos : 0 < s.writePos - k := by omega
  have hdiv : s.cap ∣ (s.writePos - k) := by
    have hk_eq : k = s.cap * (k / s.cap) + k % s.cap := (Nat.div_add_mod k s.cap).symm
    have hw_eq : s.writePos = s.cap * (s.writePos / s.cap) + s.writePos % s.cap :=
      (Nat.div_add_mod s.writePos s.cap).symm
    have hq_le : k / s.cap ≤ s.writePos / s.cap := Nat.div_le_div_right (Nat.le_of_lt hk2)
    refine ⟨s.writePos / s.cap - k / s.cap, ?_⟩
    rw [Nat.mul_sub_left_distrib]
    omega
  have hle_div : s.cap ≤ s.writePos - k := Nat.le_of_dvd hdiff_pos hdiv
  omega

/-- Pushing into an empty valid buffer and immediately popping yields the same value. -/
theorem fifo_single {α : Type} (s : State α) (v : α)
    (h : Valid s) (hempty : s.readPos = s.writePos) :
    (pop (push s v)).1 = some v := by
  rcases h with ⟨hcap, _, _⟩
  have hlen : len s = 0 := by unfold len; omega
  have hlt : len s < s.cap := by omega
  unfold push pop
  simp [hlen, hcap, hempty]

end MusicThingsRt.RingBuffer
