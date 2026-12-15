/-
Reference obligations for the clock trainer and transport (ported unchanged
from the fd3d57a snapshot, crates/rt/formal/Transport.lean):
- speed-trainer bounds and upward monotonicity (basis points);
- carry-versus-release partition of sounding notes;
- loop wrap range invariant.
The downward direction, ReleaseAll and native-wrap facts are in TransportExtra.lean.
-/

namespace MusicThingsRt.Transport

/-- SpeedTrainer modeled in integer basis points (e.g. 10000 = 1.0x) for exact arithmetic. -/
structure SpeedTrainer where
  startBp : Nat
  targetBp : Nat
  stepBp : Nat
  passesPerStep : Nat
  hPassesPos : 0 < passesPerStep

def SpeedTrainer.ratioForPass (st : SpeedTrainer) (pass : Nat) : Nat :=
  let steps := pass / st.passesPerStep
  let delta := steps * st.stepBp
  if st.startBp ≤ st.targetBp then
    min st.targetBp (st.startBp + delta)
  else
    max st.targetBp (st.startBp - delta)

theorem speedTrainer_bounded_up (st : SpeedTrainer) (pass : Nat)
    (h : st.startBp ≤ st.targetBp) :
    st.startBp ≤ st.ratioForPass pass ∧ st.ratioForPass pass ≤ st.targetBp := by
  unfold SpeedTrainer.ratioForPass
  simp [h]
  omega

theorem speedTrainer_bounded_down (st : SpeedTrainer) (pass : Nat)
    (h : st.targetBp < st.startBp) :
    st.targetBp ≤ st.ratioForPass pass ∧ st.ratioForPass pass ≤ st.startBp := by
  unfold SpeedTrainer.ratioForPass
  have hnot : ¬ (st.startBp ≤ st.targetBp) := by omega
  simp [hnot]
  omega

theorem speedTrainer_monotone_up (st : SpeedTrainer) (p1 p2 : Nat)
    (h : st.startBp ≤ st.targetBp) (hp : p1 ≤ p2) :
    st.ratioForPass p1 ≤ st.ratioForPass p2 := by
  unfold SpeedTrainer.ratioForPass
  simp [h]
  have hdiv : p1 / st.passesPerStep ≤ p2 / st.passesPerStep := Nat.div_le_div_right hp
  have hmul : (p1 / st.passesPerStep) * st.stepBp ≤ (p2 / st.passesPerStep) * st.stepBp :=
    Nat.mul_le_mul_right st.stepBp hdiv
  omega

/-- Abstract note key `(channel, note)` modeled as a predicate over `Nat`. -/
abbrev NoteSet := Nat → Bool

/-- Notes released under `CarryHeldNotes`: active now, not active at target. -/
def releasedOnCarry (current target : NoteSet) : NoteSet :=
  fun k => current k && !target k

/-- Notes remaining sounding under `CarryHeldNotes`: active in both `current` and `target`. -/
def keptOnCarry (current target : NoteSet) : NoteSet :=
  fun k => current k && target k

theorem carry_preserves_held_notes (current target : NoteSet) (k : Nat)
    (hcur : current k = true) (htgt : target k = true) :
    releasedOnCarry current target k = false ∧ keptOnCarry current target k = true := by
  simp [releasedOnCarry, keptOnCarry, hcur, htgt]

theorem carry_releases_stale_notes (current target : NoteSet) (k : Nat)
    (hcur : current k = true) (htgt : target k = false) :
    releasedOnCarry current target k = true ∧ keptOnCarry current target k = false := by
  simp [releasedOnCarry, keptOnCarry, hcur, htgt]

theorem carry_partition (current target : NoteSet) (k : Nat) :
    (releasedOnCarry current target k || keptOnCarry current target k) = current k := by
  cases h1 : current k <;> cases h2 : target k <;> simp [releasedOnCarry, keptOnCarry, h1, h2]

theorem carry_disjoint (current target : NoteSet) (k : Nat) :
    (releasedOnCarry current target k && keptOnCarry current target k) = false := by
  cases h1 : current k <;> cases h2 : target k <;> simp [releasedOnCarry, keptOnCarry, h1, h2]

/-- Loop wrap keeps any tick `≥ startTick` inside `[startTick, endTick)` when `startTick < endTick`. -/
def wrapLoopTick (startTick endTick tick : Nat) : Nat :=
  if startTick < endTick ∧ endTick ≤ tick then
    startTick + (tick - startTick) % (endTick - startTick)
  else
    tick

theorem wrapLoopTick_in_bounds (startTick endTick tick : Nat)
    (hloop : startTick < endTick) (hge : startTick ≤ tick) :
    startTick ≤ wrapLoopTick startTick endTick tick ∧
      wrapLoopTick startTick endTick tick < endTick := by
  unfold wrapLoopTick
  by_cases hwrap : endTick ≤ tick
  · simp [hloop, hwrap]
    have hpos : 0 < endTick - startTick := by omega
    have hmod : (tick - startTick) % (endTick - startTick) < endTick - startTick :=
      Nat.mod_lt _ hpos
    omega
  · simp [hloop, hwrap]
    omega

end MusicThingsRt.Transport
