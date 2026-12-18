-- Lean contracts over the Raven-IR extraction of odin/rt/core/decisions.odin.
--
-- Unlike the standalone models in this directory, this file is appended to the
-- extracted `.raven/rt/Core.lean` (see odin/rt/check.py: `core-bridge`), so each
-- theorem is about the extracted text of the code that runs. Only the pure,
-- non-faulting predicates are stated here; the checked procedures
-- (`sat_add`, `block_end`, ...) are covered by tests/rt_schedule/Bounds.lean
-- (`sat_add_exact`, `block_end_total`) and by `ir obligations`.
--
-- Not yet proved over the extraction: the remaining checked procedures
-- (event_offset, frames_until, loop_wrap_tick, ring_first_chunk, ring_free_space,
-- ring_capacity_for, trainer_steps, mask_release, sat_incr_u32). See
-- odin/rt/implementation.md "Open items".

namespace RtCore

-- scheduler: an event is due exactly when its sample is before the exclusive end.
theorem event_due_iff (sample stop : UInt64) :
    event_due sample stop = true ↔ sample < stop := by
  simp [event_due]

-- An event at the block end is not due (it waits for the next block).
theorem event_due_at_end_false (stop : UInt64) : event_due stop stop = false := by
  simp [event_due]

-- transport: only a boundary strictly inside the remaining frames fires now.
theorem boundary_fires_now_iff (distance remaining : UInt64) :
    boundary_fires_now distance remaining = true ↔ distance < remaining := by
  simp [boundary_fires_now]

-- A boundary that coincides with the block end stays pending.
theorem boundary_pending_iff (distance remaining : UInt64) :
    boundary_pending distance remaining = true ↔ distance = remaining := by
  simp [boundary_pending]

-- An event at the loop-end tick loses to the wrap.
theorem event_precedes_wrap_iff (event_tick loop_end : UInt64) :
    event_precedes_wrap event_tick loop_end = true ↔ event_tick < loop_end := by
  simp [event_precedes_wrap]

theorem event_at_loop_end_loses (loop_end : UInt64) :
    event_precedes_wrap loop_end loop_end = false := by
  simp [event_precedes_wrap]

-- A loop is active only when enabled and non-empty.
theorem loop_is_active_iff (enabled : Bool) (s e : UInt64) :
    loop_is_active enabled s e = true ↔ enabled = true ∧ s < e := by
  simp [loop_is_active]

-- ring: empty exactly when the counters are equal.
theorem ring_is_empty_iff (write read : UInt64) :
    ring_is_empty write read = true ↔ write = read := by
  simp [ring_is_empty]

end RtCore
