/-
Reference obligations for the sample scheduler (ported unchanged from the
fd3d57a snapshot, crates/rt/formal/Scheduler.lean):
- exact frame conservation (rendered sub-blocks always sum to `blockFrames`);
- exact playhead advancement (`playhead' = playhead + blockFrames`);
- exact sample-boundary dispatch (every emitted event fires at its sample).
Saturation, completeness and tie order are in SchedulerExtra.lean.
-/

namespace MusicThingsRt.Scheduler

structure TimedEvent (E : Type) where
  sample : Nat
  payload : E

inductive TraceItem (E : Type) where
  | render (offset frames : Nat)
  | event (sample : Nat) (payload : E)

/--
Pure functional model of `SampleScheduler::process_block`.
Splits `[playhead, playhead + remaining)` at every due event timestamp
in the sorted event list `events`.
-/
def processLoop {E : Type} (playhead offset remaining : Nat) (events : List (TimedEvent E)) :
    Nat × List (TimedEvent E) × List (TraceItem E) :=
  match events with
  | [] =>
    if remaining = 0 then
      (playhead, [], [])
    else
      (playhead + remaining, [], [TraceItem.render offset remaining])
  | e :: rest =>
    if e.sample < playhead + remaining then
      if e.sample > playhead then
        let gap := e.sample - playhead
        let res := processLoop e.sample (offset + gap) (remaining - gap) (e :: rest)
        (res.1, res.2.1, TraceItem.render offset gap :: res.2.2)
      else
        let res := processLoop playhead offset remaining rest
        (res.1, res.2.1, TraceItem.event playhead e.payload :: res.2.2)
    else
      if remaining = 0 then
        (playhead, e :: rest, [])
      else
        (playhead + remaining, e :: rest, [TraceItem.render offset remaining])
termination_by (remaining, events.length)
decreasing_by
  · apply Prod.Lex.left
    omega
  · apply Prod.Lex.right
    simp

/-- Total frames rendered across a trace. -/
def totalRendered {E : Type} : List (TraceItem E) → Nat
  | [] => 0
  | TraceItem.render _ frames :: xs => frames + totalRendered xs
  | TraceItem.event _ _ :: xs => totalRendered xs

/-- Frame conservation: `processLoop` renders exact `remaining` frames. -/
theorem processLoop_frame_conservation {E : Type}
    (playhead offset remaining : Nat) (events : List (TimedEvent E)) :
    totalRendered (processLoop playhead offset remaining events).2.2 = remaining := by
  fun_induction processLoop playhead offset remaining events with
  | case1 => simp [totalRendered]
  | case2 => simp [totalRendered]
  | case3 playhead offset remaining e rest hlt hgt gap res ih =>
    simp [totalRendered, res, ih]
    omega
  | case4 playhead offset remaining e rest hlt hle res ih =>
    simp [totalRendered, res, ih]
  | case5 => simp [totalRendered]
  | case6 => simp [totalRendered]

/-- Exact playhead advancement: zero drift regardless of event layout. -/
theorem processLoop_playhead_exact {E : Type}
    (playhead offset remaining : Nat) (events : List (TimedEvent E)) :
    (processLoop playhead offset remaining events).1 = playhead + remaining := by
  fun_induction processLoop playhead offset remaining events with
  | case1 => simp
  | case2 => rfl
  | case3 playhead offset remaining e rest hlt hgt gap res ih =>
    simp only [res, ih]
    omega
  | case4 playhead offset remaining e rest hlt hle res ih =>
    simp only [res, ih]
  | case5 => simp
  | case6 => rfl

/-- Sorted non-decreasing event timestamps with all timestamps `≥ bound`. -/
def SortedFrom {E : Type} (bound : Nat) : List (TimedEvent E) → Prop
  | [] => True
  | e :: rest => bound ≤ e.sample ∧ SortedFrom e.sample rest

/-- Every emitted event in the trace satisfies predicate `P`. -/
def AllEventsExact {E : Type} : List (TraceItem E) → (Nat → E → Prop) → Prop
  | [], _ => True
  | TraceItem.render _ _ :: xs, P => AllEventsExact xs P
  | TraceItem.event s p :: xs, P => P s p ∧ AllEventsExact xs P

theorem allEventsExact_mono {E : Type} {xs : List (TraceItem E)} {P Q : Nat → E → Prop}
    (h : AllEventsExact xs P) (himp : ∀ s p, P s p → Q s p) :
    AllEventsExact xs Q := by
  induction xs with
  | nil => trivial
  | cons x xs ih =>
    cases x with
    | render _ _ => exact ih h
    | event s p => exact ⟨himp s p h.1, ih h.2⟩

/-- Every event dispatched by `processLoop` fires at its exact `e.sample` timestamp. -/
theorem processLoop_events_at_exact_sample {E : Type}
    (playhead offset remaining : Nat) (events : List (TimedEvent E))
    (hsorted : SortedFrom playhead events) :
    AllEventsExact (processLoop playhead offset remaining events).2.2
      (fun s p => ∃ e ∈ events, e.sample = s ∧ e.payload = p) := by
  fun_induction processLoop playhead offset remaining events with
  | case1 => simp [AllEventsExact]
  | case2 => simp [AllEventsExact]
  | case3 playhead offset remaining e rest hlt hgt gap res ih =>
    rcases hsorted with ⟨_, hrest⟩
    exact ih ⟨Nat.le_refl _, hrest⟩
  | case4 playhead offset remaining e rest hlt hle res ih =>
    rcases hsorted with ⟨hge_e, hrest⟩
    have heq : e.sample = playhead := by omega
    have hrest' : SortedFrom playhead rest := by
      rw [← heq]
      exact hrest
    refine ⟨⟨e, List.Mem.head _, heq, rfl⟩, ?_⟩
    exact allEventsExact_mono (ih hrest') (fun s p ⟨ev, hmem, hs, hp⟩ =>
      ⟨ev, List.Mem.tail _ hmem, hs, hp⟩)
  | case5 => simp [AllEventsExact]
  | case6 => simp [AllEventsExact]

end MusicThingsRt.Scheduler
