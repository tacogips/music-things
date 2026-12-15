/-
Transport obligations beyond the reference file:

* the trainer is also non-increasing when ramping down;
* ReleaseAll releases every sounding note and keeps none, and equals the
  carry policy with an empty destination set;
* the loop wrap is the identity before the end, and the native wrap
  (tick = end) lands exactly on start.
-/

namespace RtProofs.Transport

/-- Trainer in integer basis points (10000 = 1.0x). -/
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

theorem speedTrainer_monotone_down (st : SpeedTrainer) (p1 p2 : Nat)
    (h : st.targetBp < st.startBp) (hp : p1 ≤ p2) :
    st.ratioForPass p2 ≤ st.ratioForPass p1 := by
  unfold SpeedTrainer.ratioForPass
  have hnot : ¬ (st.startBp ≤ st.targetBp) := by omega
  simp [hnot]
  have hdiv : p1 / st.passesPerStep ≤ p2 / st.passesPerStep := Nat.div_le_div_right hp
  have hmul : (p1 / st.passesPerStep) * st.stepBp ≤ (p2 / st.passesPerStep) * st.stepBp :=
    Nat.mul_le_mul_right st.stepBp hdiv
  omega

/-- Held notes are modeled as a predicate over note keys. -/
abbrev NoteSet := Nat → Bool

def releasedOnCarry (current target : NoteSet) : NoteSet :=
  fun k => current k && !target k

def keptOnCarry (current target : NoteSet) : NoteSet :=
  fun k => current k && target k

def releasedOnReleaseAll (current : NoteSet) : NoteSet := current

def keptOnReleaseAll (_current : NoteSet) : NoteSet := fun _ => false

theorem releaseAll_releases_everything (current : NoteSet) (k : Nat)
    (h : current k = true) : releasedOnReleaseAll current k = true := h

theorem releaseAll_keeps_nothing (current : NoteSet) (k : Nat) :
    keptOnReleaseAll current k = false := rfl

/-- ReleaseAll is the carry policy with an empty destination set. -/
theorem releaseAll_is_carry_with_empty_target (current : NoteSet) (k : Nat) :
    releasedOnCarry current (fun _ => false) k = releasedOnReleaseAll current k := by
  simp [releasedOnCarry, releasedOnReleaseAll]

theorem carry_with_empty_target_keeps_nothing (current : NoteSet) (k : Nat) :
    keptOnCarry current (fun _ => false) k = keptOnReleaseAll current k := by
  simp [keptOnCarry, keptOnReleaseAll]

/-- Loop wrap on ticks. -/
def wrapLoopTick (startTick endTick tick : Nat) : Nat :=
  if startTick < endTick ∧ endTick ≤ tick then
    startTick + (tick - startTick) % (endTick - startTick)
  else
    tick

theorem wrapLoopTick_identity_before_end (s e t : Nat) (h : t < e) :
    wrapLoopTick s e t = t := by
  unfold wrapLoopTick
  have hn : ¬ (s < e ∧ e ≤ t) := by omega
  simp [hn]

/-- Native wrap uses `t = e`: it always lands exactly on the loop start. -/
theorem wrapLoopTick_native_wrap (s e : Nat) (h : s < e) :
    wrapLoopTick s e e = s := by
  unfold wrapLoopTick
  simp [h]

end RtProofs.Transport
