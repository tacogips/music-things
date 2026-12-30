-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: odin/rt/core
-- source-file: decisions.odin sha256=692adf7072914bb4d0774f2e0fe3967a746801a36229853b9bfb0347a2a8ef55
-- overflow-default: wrap
-- body-sha256: d545669a987689d19421082dc1e35e084452d8e394dbe3e3fa037b0c955e5d25
set_option linter.unusedVariables false
namespace RtCore

def raven_ofint_u8 (i : Int) : UInt8 := UInt8.ofNat (i % 256).toNat
def raven_shr_raw_u8 (a : UInt8) (n : Int) : UInt8 := raven_ofint_u8 ((a.toNat : Int) / 2 ^ n.toNat)
def raven_ofint_u32 (i : Int) : UInt32 := UInt32.ofNat (i % 4294967296).toNat
def raven_add_u32 (a b : UInt32) : Option UInt32 := if a.toNat + b.toNat < 4294967296 then some (a + b) else none
def raven_div_u32 (a b : UInt32) : Option UInt32 := if b = 0 then none else some (a / b)
def raven_ofint_u64 (i : Int) : UInt64 := UInt64.ofNat (i % 18446744073709551616).toNat
def raven_add_u64 (a b : UInt64) : Option UInt64 := if a.toNat + b.toNat < 18446744073709551616 then some (a + b) else none
def raven_sub_u64 (a b : UInt64) : Option UInt64 := if b.toNat ≤ a.toNat then some (a - b) else none
def raven_rem_u64 (a b : UInt64) : Option UInt64 := if b = 0 then none else some (a % b)
def raven_shl_raw_u64 (a : UInt64) (n : Int) : UInt64 := raven_ofint_u64 ((a.toNat : Int) * 2 ^ n.toNat)
def raven_shr_raw_u64 (a : UInt64) (n : Int) : UInt64 := raven_ofint_u64 ((a.toNat : Int) / 2 ^ n.toNat)
def raven_shl_u64 (a : UInt64) (n : Int) : Option UInt64 := if 0 ≤ n ∧ n < 64 then some (raven_shl_raw_u64 a n) else none

def U64_MAX : UInt64 := (18446744073709551615 : UInt64)
def MAX_RING_CAPACITY : UInt64 := (4611686018427387904 : UInt64)
def NOTE_CHANNELS : UInt8 := (16 : UInt8)
def NOTE_KEYS : UInt8 := (128 : UInt8)
def RUN_REBASE_LIMIT : UInt64 := (1099511627776 : UInt64)

-- decisions.odin:34:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
-- fault site decisions.odin:35:12: No_Overflow (u64)
-- fault site decisions.odin:38:12: No_Overflow (u64)
def sat_add (a : UInt64) (b : UInt64) : Option UInt64 := do
  let t2 ← (do let x1 ← (raven_sub_u64 (18446744073709551615 : UInt64) a); pure (decide (b > x1)))
  if t2 then
    return (18446744073709551615 : UInt64)
  let t3 ← (raven_add_u64 a b)
  return t3
-- proof obligation: a call of sat_add does not fault
def sat_add_no_fault (a : UInt64) (b : UInt64) : Prop := (RtCore.sat_add a b).isSome = true

-- decisions.odin:42:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
-- fault site decisions.odin:46:12: No_Overflow (u32)
def sat_incr_u32 (n : UInt32) : Option UInt32 := do
  if (decide (n = (4294967295 : UInt32))) then
    return n
  let t1 ← (raven_add_u32 n (1 : UInt32))
  return t1
-- proof obligation: a call of sat_incr_u32 does not fault
def sat_incr_u32_no_fault (n : UInt32) : Prop := (RtCore.sat_incr_u32 n).isSome = true

-- decisions.odin:52:1
def ring_capacity_request_ok (min_capacity : UInt64) : Bool := Id.run do
  return (decide (min_capacity ≤ (4611686018427387904 : UInt64)))

-- decisions.odin:60:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
-- fault site decisions.odin:64:10: No_Overflow (u64)
-- fault site decisions.odin:65:14: Shift_In_Range (u64)
-- fault site decisions.odin:66:14: Shift_In_Range (u64)
-- fault site decisions.odin:67:14: Shift_In_Range (u64)
-- fault site decisions.odin:68:14: Shift_In_Range (u64)
-- fault site decisions.odin:69:14: Shift_In_Range (u64)
-- fault site decisions.odin:70:14: Shift_In_Range (u64)
-- fault site decisions.odin:71:12: No_Overflow (u64)
def ring_capacity_for (min_capacity : UInt64) : Option UInt64 := do
  if (decide (min_capacity ≤ (1 : UInt64))) then
    return (1 : UInt64)
  let mut x : UInt64 ← (raven_sub_u64 min_capacity (1 : UInt64))
  x := (x ||| (raven_shr_raw_u64 x 1))
  x := (x ||| (raven_shr_raw_u64 x 2))
  x := (x ||| (raven_shr_raw_u64 x 4))
  x := (x ||| (raven_shr_raw_u64 x 8))
  x := (x ||| (raven_shr_raw_u64 x 16))
  x := (x ||| (raven_shr_raw_u64 x 32))
  let t1 ← (raven_add_u64 x (1 : UInt64))
  return t1
-- proof obligation: a call of ring_capacity_for does not fault
def ring_capacity_for_no_fault (min_capacity : UInt64) : Prop := (RtCore.ring_capacity_for min_capacity).isSome = true

-- decisions.odin:76:1
def ring_len (write : UInt64) (read : UInt64) : UInt64 := Id.run do
  return (write - read)

-- decisions.odin:82:1
def ring_advance (pos : UInt64) (n : UInt64) : UInt64 := Id.run do
  return (pos + n)

-- decisions.odin:87:1
def ring_slot (pos : UInt64) (mask : UInt64) : UInt64 := Id.run do
  return (pos &&& mask)

-- decisions.odin:91:1
def ring_is_empty (write : UInt64) (read : UInt64) : Bool := Id.run do
  return (decide (write = read))

-- decisions.odin:95:1
def ring_is_full (capacity : UInt64) (write : UInt64) (read : UInt64) : Bool := Id.run do
  return (decide ((_root_.RtCore.ring_len write read) = capacity))

-- decisions.odin:102:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
-- fault site decisions.odin:103:12: No_Overflow (u64)
def ring_free_space (capacity : UInt64) (write : UInt64) (read : UInt64) : Option UInt64 := do
  let t1 ← (raven_sub_u64 capacity (_root_.RtCore.ring_len write read))
  return t1
-- proof obligation: a call of ring_free_space does not fault
def ring_free_space_no_fault (capacity : UInt64) (write : UInt64) (read : UInt64) : Prop := (RtCore.ring_free_space capacity write read).isSome = true

-- decisions.odin:107:1
def ring_transfer_count (wanted : UInt64) (available : UInt64) : UInt64 := Id.run do
  if (decide (wanted < available)) then
    return wanted
  return available

-- decisions.odin:116:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
-- fault site decisions.odin:117:13: No_Overflow (u64)
def ring_first_chunk (count : UInt64) (capacity : UInt64) (start : UInt64) : Option UInt64 := do
  let mut room : UInt64 ← (raven_sub_u64 capacity start)
  if (decide (count < room)) then
    return count
  return room
-- proof obligation: a call of ring_first_chunk does not fault
def ring_first_chunk_no_fault (count : UInt64) (capacity : UInt64) (start : UInt64) : Prop := (RtCore.ring_first_chunk count capacity start).isSome = true

-- decisions.odin:127:1
def block_end (playhead : UInt64) (frames : UInt64) : Option UInt64 := do
  let t1 ← (_root_.RtCore.sat_add playhead frames)
  return t1
-- proof obligation: a call of block_end does not fault
def block_end_no_fault (playhead : UInt64) (frames : UInt64) : Prop := (RtCore.block_end playhead frames).isSome = true

-- decisions.odin:133:1
def event_due (sample : UInt64) (u_end : UInt64) : Bool := Id.run do
  return (decide (sample < u_end))

-- decisions.odin:140:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
-- fault site decisions.odin:142:16: No_Overflow (u64)
def event_offset (sample : UInt64) (playhead : UInt64) : Option UInt64 := do
  if (decide (sample > playhead)) then
    let t1 ← (raven_sub_u64 sample playhead)
    return t1
  return (0 : UInt64)
-- proof obligation: a call of event_offset does not fault
def event_offset_no_fault (sample : UInt64) (playhead : UInt64) : Prop := (RtCore.event_offset sample playhead).isSome = true

-- decisions.odin:152:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
-- fault site decisions.odin:154:16: No_Overflow (u64)
def frames_until (deadline_total : UInt64) (run_frames : UInt64) : Option UInt64 := do
  if (decide (deadline_total > run_frames)) then
    let t1 ← (raven_sub_u64 deadline_total run_frames)
    return t1
  return (0 : UInt64)
-- proof obligation: a call of frames_until does not fault
def frames_until_no_fault (deadline_total : UInt64) (run_frames : UInt64) : Prop := (RtCore.frames_until deadline_total run_frames).isSome = true

-- decisions.odin:160:1
def boundary_fires_now (distance : UInt64) (remaining : UInt64) : Bool := Id.run do
  return (decide (distance < remaining))

-- decisions.odin:165:1
def boundary_pending (distance : UInt64) (remaining : UInt64) : Bool := Id.run do
  return (decide (distance = remaining))

-- decisions.odin:171:1
def event_precedes_wrap (event_tick : UInt64) (loop_end_tick : UInt64) : Bool := Id.run do
  return (decide (event_tick < loop_end_tick))

-- decisions.odin:175:1
def loop_is_active (enabled : Bool) (start_tick : UInt64) (end_tick : UInt64) : Bool := Id.run do
  return (enabled && (decide (start_tick < end_tick)))

-- decisions.odin:180:1
def needs_rebase (run_frames : UInt64) : Bool := Id.run do
  return (decide (run_frames > (1099511627776 : UInt64)))

-- decisions.odin:187:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
-- fault site decisions.odin:189:16: No_Overflow (u64)
-- fault site decisions.odin:189:29: Div_Nonzero (u64)
-- fault site decisions.odin:189:30: No_Overflow (u64)
-- fault site decisions.odin:189:52: No_Overflow (u64)
def loop_wrap_tick (start_tick : UInt64) (end_tick : UInt64) (tick : UInt64) : Option UInt64 := do
  if ((decide (start_tick < end_tick)) && (decide (end_tick ≤ tick))) then
    let t4 ← (do let x3 ← (do let x1 ← (raven_sub_u64 tick start_tick); let x2 ← (raven_sub_u64 end_tick start_tick); (raven_rem_u64 x1 x2)); (raven_add_u64 start_tick x3))
    return t4
  return tick
-- proof obligation: a call of loop_wrap_tick does not fault
def loop_wrap_tick_no_fault (start_tick : UInt64) (end_tick : UInt64) (tick : UInt64) : Prop := (RtCore.loop_wrap_tick start_tick end_tick tick).isSome = true

-- decisions.odin:196:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
-- fault site decisions.odin:201:12: Div_Nonzero (u32)
def trainer_steps (pass : UInt32) (passes_per_step : UInt32) : Option UInt32 := do
  let mut d : UInt32 := passes_per_step
  if (decide (d = (0 : UInt32))) then
    d := (1 : UInt32)
  let t1 ← (raven_div_u32 pass d)
  return t1
-- proof obligation: a call of trainer_steps does not fault
def trainer_steps_no_fault (pass : UInt32) (passes_per_step : UInt32) : Prop := (RtCore.trainer_steps pass passes_per_step).isSome = true

-- decisions.odin:206:1
def note_key_valid (channel : UInt8) (note : UInt8) : Bool := Id.run do
  return ((decide (channel < (16 : UInt8))) && (decide (note < (128 : UInt8))))

-- decisions.odin:211:1
-- fault site decisions.odin:212:12: Shift_In_Range (u8)
def note_word (note : UInt8) : UInt8 := Id.run do
  return (raven_shr_raw_u8 note 6)

-- decisions.odin:216:1
-- fault site decisions.odin:217:12: Shift_In_Range (u64)
def note_bit (note : UInt8) : Option UInt64 := do
  let t1 ← (raven_shl_u64 (1 : UInt64) ((note &&& (63 : UInt8)).toNat : Int))
  return t1
-- proof obligation: a call of note_bit does not fault
def note_bit_no_fault (note : UInt8) : Prop := (RtCore.note_bit note).isSome = true

-- decisions.odin:223:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
-- fault site decisions.odin:224:12: No_Overflow (u64)
def mask_release (current : UInt64) (target : UInt64) : Option UInt64 := do
  let t1 ← (raven_sub_u64 current (current &&& target))
  return t1
-- proof obligation: a call of mask_release does not fault
def mask_release_no_fault (current : UInt64) (target : UInt64) : Prop := (RtCore.mask_release current target).isSome = true

-- decisions.odin:228:1
def mask_keep (current : UInt64) (target : UInt64) : UInt64 := Id.run do
  return (current &&& target)

end RtCore
