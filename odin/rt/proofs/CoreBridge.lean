-- Lean contracts over the Raven-IR extraction of odin/rt/core/decisions.odin.
--
-- Unlike the standalone models in this directory, this file is appended to the
-- extracted `.raven/rt/Core.lean` (see odin/rt/check.py: `core_bridge`), so each
-- theorem is about the extracted text of the code that runs.  All 28 extracted
-- RtCore procedures are covered: functional contracts for the pure procedures
-- and, for the 12 checked `Option`-returning procedures, exact `some`/`none`
-- characterizations (no-fault under the stated precondition, fault exactly
-- where reachable).  `sat_add`/`block_end` are proved in
-- tests/rt_schedule/Bounds.lean (`sat_add_exact`, `block_end_total`) and
-- restated here.  `ring_capacity_for` is characterized via the bit-smear
-- (`smearUp_eq`: smearing x-1 and adding 1 gives the next power of two), with
-- the fault case exactly when `(m-1).toNat >= 2^63`.

namespace RtCore

-- scheduler: an event is due exactly when its sample is before the exclusive end.
theorem event_due_iff (sample stop : UInt64) :
    event_due sample stop = true ↔ sample < stop := by
  simp [event_due]

theorem event_due_at_end_false (stop : UInt64) : event_due stop stop = false := by
  simp [event_due]

-- transport: only a boundary strictly inside the remaining frames fires now.
theorem boundary_fires_now_iff (distance remaining : UInt64) :
    boundary_fires_now distance remaining = true ↔ distance < remaining := by
  simp [boundary_fires_now]

theorem boundary_pending_iff (distance remaining : UInt64) :
    boundary_pending distance remaining = true ↔ distance = remaining := by
  simp [boundary_pending]

theorem event_precedes_wrap_iff (event_tick loop_end : UInt64) :
    event_precedes_wrap event_tick loop_end = true ↔ event_tick < loop_end := by
  simp [event_precedes_wrap]

theorem event_at_loop_end_loses (loop_end : UInt64) :
    event_precedes_wrap loop_end loop_end = false := by
  simp [event_precedes_wrap]

theorem loop_is_active_iff (enabled : Bool) (s e : UInt64) :
    loop_is_active enabled s e = true ↔ enabled = true ∧ s < e := by
  simp [loop_is_active]

theorem ring_is_empty_iff (write read : UInt64) :
    ring_is_empty write read = true ↔ write = read := by
  simp [ring_is_empty]

theorem u64_le_of_not_lt {a b : UInt64} (h : ¬ a < b) : b ≤ a :=
  UInt64.le_iff_toNat_le.mpr (by
    by_cases hc : b.toNat ≤ a.toNat
    · exact hc
    · exfalso
      exact h (UInt64.lt_iff_toNat_lt.mpr (by omega)))

theorem u64_trans_le {a b c : UInt64} (h1 : a ≤ b) (h2 : b ≤ c) : a ≤ c :=
  UInt64.le_iff_toNat_le.mpr (by
    have h1' := UInt64.le_iff_toNat_le.mp h1
    have h2' := UInt64.le_iff_toNat_le.mp h2
    omega)

theorem u64_min_eq_left {a b : UInt64} (h : a ≤ b) : min a b = a :=
  Std.LawfulOrderLeftLeaningMin.min_eq_left a b h

theorem u64_min_eq_right {a b : UInt64} (h : b ≤ a) : min a b = b := by
  by_cases hab : a ≤ b
  · rw [Std.LawfulOrderLeftLeaningMin.min_eq_left a b hab]
    apply UInt64.toNat_inj.mp
    have h1 := UInt64.le_iff_toNat_le.mp hab
    have h2 := UInt64.le_iff_toNat_le.mp h
    omega
  · exact Std.LawfulOrderLeftLeaningMin.min_eq_right a b hab

theorem u64_sub_ne_zero {a b : UInt64} (h : a < b) : b - a ≠ 0 := by
  intro hc
  have hc2 := congrArg UInt64.toNat hc
  rw [UInt64.toNat_sub_of_le b a (UInt64.le_of_lt h)] at hc2
  simp at hc2
  have ht := UInt64.lt_iff_toNat_lt.mp h
  omega

-- --------------------------------------------------------------- sat_add / block_end

theorem sat_add_no_fault_proved (a b : UInt64) : sat_add_no_fault a b := by
  simp [sat_add_no_fault, sat_add_exact]

theorem block_end_exact (a b : UInt64) :
    block_end a b = some (if a.toNat + b.toNat < 18446744073709551616
      then a + b else 18446744073709551615) := by
  simp [block_end, sat_add_exact]

-- --------------------------------------------------------------- sat_incr_u32
theorem sat_incr_u32_no_fault_proved (n : UInt32) : sat_incr_u32_no_fault n := by
  unfold sat_incr_u32_no_fault sat_incr_u32 raven_add_u32
  by_cases h : n = (4294967295 : UInt32)
  · simp [h]
  · have hlt : n.toNat + 1 < 4294967296 := by
      have := n.toNat_lt
      have hne : n.toNat ≠ 4294967295 := by
        intro hc
        apply h
        exact UInt32.toNat_inj.mp (by simp [hc])
      omega
    simp [h, hlt]

theorem sat_incr_u32_exact (n : UInt32) :
    sat_incr_u32 n = some (if n = (4294967295 : UInt32) then n else n + 1) := by
  unfold sat_incr_u32 raven_add_u32
  by_cases h : n = (4294967295 : UInt32)
  · simp [h]
  · have hlt : n.toNat + 1 < 4294967296 := by
      have := n.toNat_lt
      have hne : n.toNat ≠ 4294967295 := by
        intro hc
        apply h
        exact UInt32.toNat_inj.mp (by simp [hc])
      omega
    have hne : ¬ ((4294967295 : UInt32) = n) := fun hc => h hc.symm
    simp [h, hlt]


-- --------------------------------------------------------------- capacity smear helpers
def smearUp : Nat -> Nat -> Nat
  | 0, x => x
  | k + 1, x =>
    let y := smearUp k x
    y ||| (y >>> 2^k)

theorem smearUp_testBit (k : Nat) {x i : Nat}
    (h : ∃ d ≤ 2^k - 1, x.testBit (i + d) = true) :
    (smearUp k x).testBit i = true := by
  induction k generalizing x i with
  | zero =>
    obtain ⟨d, hd, hb⟩ := h
    simp at hd
    subst hd
    exact hb
  | succ k ih =>
    obtain ⟨d, hd, hb⟩ := h
    have h2k : 0 < 2^k := Nat.two_pow_pos k
    simp only [smearUp]
    rw [Nat.testBit_or, Nat.testBit_shiftRight]
    by_cases hdle : d ≤ 2^k - 1
    · have h1 := ih (x := x) (i := i) ⟨d, hdle, hb⟩
      simp [h1]
    · have hdge : 2^k ≤ d := by omega
      have hd' : d - 2^k ≤ 2^k - 1 := by
        have hpow : (2:Nat)^(k+1) = 2 * 2^k := by rw [Nat.pow_succ, Nat.mul_comm]
        rw [hpow] at hd
        omega
      have hidx : i + 2^k + (d - 2^k) = i + d := by omega
      have h2 := ih (x := x) (i := i + 2^k) ⟨d - 2^k, hd', by rw [hidx]; exact hb⟩
      rw [show 2^k + i = i + 2^k from Nat.add_comm _ _]
      simp [h2]

theorem smearUp_lt (k : Nat) {x n : Nat} (hx : x < 2^n) :
    smearUp k x < 2^n := by
  induction k generalizing x with
  | zero => exact hx
  | succ k ih =>
    show smearUp k x ||| (smearUp k x >>> 2^k) < 2^n
    apply Nat.or_lt_two_pow (ih hx)
    have hle : (smearUp k x) >>> 2^k ≤ smearUp k x := by
      rw [Nat.shiftRight_eq_div_pow]
      exact Nat.div_le_self _ _
    have hbound := ih hx
    omega

theorem raven_shr_raw_u64_toNat (x : UInt64) (s : Int) :
    (raven_shr_raw_u64 x s).toNat = x.toNat >>> s.toNat := by
  unfold raven_shr_raw_u64 raven_ofint_u64
  have hof : ∀ n : Nat, (UInt64.ofNat n).toNat = n % 2^64 := fun n => rfl
  rw [hof]
  have hnonneg : (0 : Int) ≤ (x.toNat : Int) / 2^(s.toNat) := by
    apply Int.ediv_nonneg
    · exact Int.natCast_nonneg _
    · exact Int.natCast_nonneg _
  rw [Int.toNat_emod hnonneg (by decide)]
  have hdiv : (((x.toNat : Int) / 2^(s.toNat))).toNat = x.toNat / 2^s.toNat :=
    Nat.add_zero _
  rw [hdiv]
  have hlt : x.toNat / 2^s.toNat < 18446744073709551616 := by
    have h1 := Nat.div_le_self x.toNat (2^s.toNat)
    have h2 := x.toNat_lt
    omega
  have hmod1 : x.toNat / 2^s.toNat % Int.toNat 18446744073709551616 =
      x.toNat / 2^s.toNat :=
    Nat.mod_eq_of_lt hlt
  have hmod2 : x.toNat / 2^s.toNat % 2^64 = x.toNat / 2^s.toNat :=
    Nat.mod_eq_of_lt hlt
  rw [hmod1, hmod2, Nat.shiftRight_eq_div_pow]

theorem smearUp_eq {n : Nat} (hn : 0 < n) (hk : Nat.log2 n ≤ 63) :
    smearUp 6 n + 1 = 2 ^ (Nat.log2 n + 1) := by
  have hlt : smearUp 6 n < 2 ^ (Nat.log2 n + 1) :=
    smearUp_lt 6 (Nat.lt_log2_self)
  have hge : 2 ^ (Nat.log2 n + 1) - 1 ≤ smearUp 6 n := by
    apply Nat.le_of_testBit
    intro i hi
    rw [Nat.testBit_two_pow_sub_one] at hi
    simp only [decide_eq_true_eq] at hi
    apply smearUp_testBit 6 (i := i)
    refine ⟨Nat.log2 n - i, ?_, ?_⟩
    · omega
    · have hidx : i + (Nat.log2 n - i) = Nat.log2 n := by omega
      rw [hidx]
      exact Nat.testBit_log2 (by omega)
  have hpos : 0 < 2 ^ (Nat.log2 n + 1) := Nat.two_pow_pos _
  omega

theorem smearUp_six (n : Nat) :
    smearUp 6 n = n ||| (n >>> 1) ||| ((n ||| (n >>> 1)) >>> 2) |||
      (((n ||| (n >>> 1)) ||| ((n ||| (n >>> 1)) >>> 2)) >>> 4) |||
      ((((n ||| (n >>> 1)) ||| ((n ||| (n >>> 1)) >>> 2)) |||
        (((n ||| (n >>> 1)) ||| ((n ||| (n >>> 1)) >>> 2)) >>> 4)) >>> 8) |||
      (((((n ||| (n >>> 1)) ||| ((n ||| (n >>> 1)) >>> 2)) |||
        (((n ||| (n >>> 1)) ||| ((n ||| (n >>> 1)) >>> 2)) >>> 4)) |||
        ((((n ||| (n >>> 1)) ||| ((n ||| (n >>> 1)) >>> 2)) |||
          (((n ||| (n >>> 1)) ||| ((n ||| (n >>> 1)) >>> 2)) >>> 4)) >>> 8)) >>> 16) |||
      ((((((n ||| (n >>> 1)) ||| ((n ||| (n >>> 1)) >>> 2)) |||
        (((n ||| (n >>> 1)) ||| ((n ||| (n >>> 1)) >>> 2)) >>> 4)) |||
        ((((n ||| (n >>> 1)) ||| ((n ||| (n >>> 1)) >>> 2)) |||
          (((n ||| (n >>> 1)) ||| ((n ||| (n >>> 1)) >>> 2)) >>> 4)) >>> 8)) |||
        (((((n ||| (n >>> 1)) ||| ((n ||| (n >>> 1)) >>> 2)) |||
          (((n ||| (n >>> 1)) ||| ((n ||| (n >>> 1)) >>> 2)) >>> 4)) |||
          ((((n ||| (n >>> 1)) ||| ((n ||| (n >>> 1)) >>> 2)) |||
            (((n ||| (n >>> 1)) ||| ((n ||| (n >>> 1)) >>> 2)) >>> 4)) >>> 8)) >>> 16)) >>> 32) := rfl

theorem capacity_smear_toNat (x : UInt64) :
    (((((((x ||| raven_shr_raw_u64 x 1) ||| raven_shr_raw_u64 (x ||| raven_shr_raw_u64 x 1) 2) ||| raven_shr_raw_u64 ((x ||| raven_shr_raw_u64 x 1) ||| raven_shr_raw_u64 (x ||| raven_shr_raw_u64 x 1) 2) 4) ||| raven_shr_raw_u64 (((x ||| raven_shr_raw_u64 x 1) ||| raven_shr_raw_u64 (x ||| raven_shr_raw_u64 x 1) 2) ||| raven_shr_raw_u64 ((x ||| raven_shr_raw_u64 x 1) ||| raven_shr_raw_u64 (x ||| raven_shr_raw_u64 x 1) 2) 4) 8) ||| raven_shr_raw_u64 ((((x ||| raven_shr_raw_u64 x 1) ||| raven_shr_raw_u64 (x ||| raven_shr_raw_u64 x 1) 2) ||| raven_shr_raw_u64 ((x ||| raven_shr_raw_u64 x 1) ||| raven_shr_raw_u64 (x ||| raven_shr_raw_u64 x 1) 2) 4) ||| raven_shr_raw_u64 (((x ||| raven_shr_raw_u64 x 1) ||| raven_shr_raw_u64 (x ||| raven_shr_raw_u64 x 1) 2) ||| raven_shr_raw_u64 ((x ||| raven_shr_raw_u64 x 1) ||| raven_shr_raw_u64 (x ||| raven_shr_raw_u64 x 1) 2) 4) 8) 16) ||| raven_shr_raw_u64 (((((x ||| raven_shr_raw_u64 x 1) ||| raven_shr_raw_u64 (x ||| raven_shr_raw_u64 x 1) 2) ||| raven_shr_raw_u64 ((x ||| raven_shr_raw_u64 x 1) ||| raven_shr_raw_u64 (x ||| raven_shr_raw_u64 x 1) 2) 4) ||| raven_shr_raw_u64 (((x ||| raven_shr_raw_u64 x 1) ||| raven_shr_raw_u64 (x ||| raven_shr_raw_u64 x 1) 2) ||| raven_shr_raw_u64 ((x ||| raven_shr_raw_u64 x 1) ||| raven_shr_raw_u64 (x ||| raven_shr_raw_u64 x 1) 2) 4) 8) ||| raven_shr_raw_u64 ((((x ||| raven_shr_raw_u64 x 1) ||| raven_shr_raw_u64 (x ||| raven_shr_raw_u64 x 1) 2) ||| raven_shr_raw_u64 ((x ||| raven_shr_raw_u64 x 1) ||| raven_shr_raw_u64 (x ||| raven_shr_raw_u64 x 1) 2) 4) ||| raven_shr_raw_u64 (((x ||| raven_shr_raw_u64 x 1) ||| raven_shr_raw_u64 (x ||| raven_shr_raw_u64 x 1) 2) ||| raven_shr_raw_u64 ((x ||| raven_shr_raw_u64 x 1) ||| raven_shr_raw_u64 (x ||| raven_shr_raw_u64 x 1) 2) 4) 8) 16) 32)).toNat = smearUp 6 x.toNat := by
  simp [smearUp_six, raven_shr_raw_u64_toNat, UInt64.toNat_or]

theorem ring_capacity_for_le_one {m : UInt64} (h : m ≤ 1) :
    ring_capacity_for m = some 1 := by
  simp [ring_capacity_for, h]

theorem ring_capacity_for_some_of_lt {m : UInt64} (h1 : 1 < m)
    (h2 : (m - 1).toNat < 2^63) :
    ∃ v, ring_capacity_for m = some v ∧
      v.toNat = 2 ^ (Nat.log2 (m - 1).toNat + 1) := by
  have h1t : 1 < m.toNat := by
    simpa using UInt64.lt_iff_toNat_lt.mp h1
  have hm1 : ¬ m ≤ 1 := by
    intro hc
    have ht := UInt64.le_iff_toNat_le.mp hc
    simp at ht
    omega
  have hsub : 1 ≤ m.toNat := Nat.le_of_lt h1t
  have hn0 : 0 < (m - 1).toNat := by
    rw [UInt64.toNat_sub_of_le m 1 (UInt64.le_of_lt h1)]
    simp only [UInt64.toNat_one]
    omega
  have hk62 : Nat.log2 (m - 1).toNat ≤ 62 := by
    by_cases hk62 : Nat.log2 (m - 1).toNat ≤ 62
    · exact hk62
    · exfalso
      have hge1 : 2 ^ Nat.log2 (m - 1).toNat ≤ (m - 1).toNat :=
        Nat.ge_two_pow_of_testBit (Nat.testBit_log2 (by omega))
      have hge2 : 2^63 ≤ 2 ^ Nat.log2 (m - 1).toNat :=
        Nat.pow_le_pow_right (by decide) (by omega)
      omega
  have hk63 : Nat.log2 (m - 1).toNat ≤ 63 := by omega
  have hsmeq := smearUp_eq (n := (m - 1).toNat) hn0 hk63
  have hpowle : 2 ^ (Nat.log2 (m - 1).toNat + 1) ≤ 2^63 :=
    Nat.pow_le_pow_right (by decide) (by omega)
  have hpowlt : 2 ^ (Nat.log2 (m - 1).toNat + 1) < 18446744073709551616 := by
    have h63 : (2 : Nat) ^ 63 < 18446744073709551616 := by decide
    omega
  have h63lt : (2 : Nat) ^ 63 < 2^64 :=
    Nat.pow_lt_pow_right (by decide) (by decide)
  have hadd : smearUp 6 (m - 1).toNat + 1 < 18446744073709551616 := by omega
  refine ⟨UInt64.ofNat (2 ^ (Nat.log2 (m - 1).toNat + 1)), ?_, ?_⟩
  · unfold ring_capacity_for raven_sub_u64 raven_add_u64
    simp only [capacity_smear_toNat, UInt64.toNat_one]
    simp [hm1, hsub, hadd]
    apply UInt64.toNat_inj.mp
    rw [UInt64.toNat_add, capacity_smear_toNat]
    have hof : ∀ n : Nat, (UInt64.ofNat n).toNat = n % 2^64 := fun n => rfl
    rw [hof]
    simp only [UInt64.toNat_one]
    rw [Nat.mod_eq_of_lt (by omega : smearUp 6 (m - 1).toNat + 1 < 2^64),
      Nat.mod_eq_of_lt (by omega : 2 ^ (Nat.log2 (m - 1).toNat + 1) < 2^64)]
    exact hsmeq
  · have hof : ∀ n : Nat, (UInt64.ofNat n).toNat = n % 2^64 := fun n => rfl
    rw [hof]
    exact Nat.mod_eq_of_lt (by omega : 2 ^ (Nat.log2 (m - 1).toNat + 1) < 2^64)

theorem ring_capacity_for_none_of_ge {m : UInt64} (h1 : 1 < m)
    (h2 : 2^63 ≤ (m - 1).toNat) :
    ring_capacity_for m = none := by
  have h1t : 1 < m.toNat := by
    simpa using UInt64.lt_iff_toNat_lt.mp h1
  have hm1 : ¬ m ≤ 1 := by
    intro hc
    have ht := UInt64.le_iff_toNat_le.mp hc
    simp at ht
    omega
  have hsub : 1 ≤ m.toNat := Nat.le_of_lt h1t
  have hn0 : 0 < (m - 1).toNat := by
    rw [UInt64.toNat_sub_of_le m 1 (UInt64.le_of_lt h1)]
    simp only [UInt64.toNat_one]
    omega
  have hk63 : Nat.log2 (m - 1).toNat ≤ 63 := by
    by_cases hk63 : Nat.log2 (m - 1).toNat ≤ 63
    · exact hk63
    · exfalso
      have hge1 : 2 ^ Nat.log2 (m - 1).toNat ≤ (m - 1).toNat :=
        Nat.ge_two_pow_of_testBit (Nat.testBit_log2 (by omega))
      have hge2 : 2^64 ≤ 2 ^ Nat.log2 (m - 1).toNat :=
        Nat.pow_le_pow_right (by decide) (by omega)
      have hlt := (m - 1).toNat_lt
      have heq : (2 : Nat) ^ 64 = 18446744073709551616 := by decide
      omega
  have hkge : 63 ≤ Nat.log2 (m - 1).toNat := by
    by_cases hk62 : Nat.log2 (m - 1).toNat ≤ 62
    · exfalso
      have hlt : (m - 1).toNat < 2 ^ (Nat.log2 (m - 1).toNat + 1) := Nat.lt_log2_self
      have hle : 2 ^ (Nat.log2 (m - 1).toNat + 1) ≤ 2^63 :=
        Nat.pow_le_pow_right (by decide) (by omega)
      omega
    · omega
  have hsmeq := smearUp_eq (n := (m - 1).toNat) hn0 hk63
  have hpowge : 2^64 ≤ 2 ^ (Nat.log2 (m - 1).toNat + 1) :=
    Nat.pow_le_pow_right (by decide) (by omega)
  have hadd : ¬ smearUp 6 (m - 1).toNat + 1 < 18446744073709551616 := by
    have heq : (2 : Nat) ^ 64 = 18446744073709551616 := by decide
    omega
  unfold ring_capacity_for raven_sub_u64 raven_add_u64
  simp only [capacity_smear_toNat, UInt64.toNat_one]
  simp [hm1, hsub, hadd]

theorem ring_capacity_for_fault_iff {m : UInt64} (h1 : 1 < m) :
    ring_capacity_for m = none ↔ 2^63 ≤ (m - 1).toNat := by
  constructor
  · intro hn
    by_cases hlt : (m - 1).toNat < 2^63
    · exfalso
      obtain ⟨v, hv, _⟩ := ring_capacity_for_some_of_lt h1 hlt
      rw [hv] at hn
      simp at hn
    · omega
  · intro hge
    exact ring_capacity_for_none_of_ge h1 hge

theorem ring_capacity_for_no_fault_of_request_ok {m : UInt64}
    (h : m ≤ MAX_RING_CAPACITY) : ring_capacity_for_no_fault m := by
  unfold ring_capacity_for_no_fault
  by_cases hm1 : m ≤ 1
  · rw [ring_capacity_for_le_one hm1]
    rfl
  · have h1 : 1 < m := by
      apply UInt64.lt_iff_toNat_lt.mpr
      have hge : (1 : UInt64) ≤ m :=
        u64_le_of_not_lt (fun hlt => hm1 (UInt64.le_of_lt hlt))
      have hge2 := UInt64.le_iff_toNat_le.mp hge
      simp at hge2
      have hne : m.toNat ≠ 1 := by
        intro hc
        apply hm1
        apply UInt64.le_iff_toNat_le.mpr
        simp [hc]
      simp only [UInt64.toNat_one]
      omega
    have hmax : m.toNat ≤ 4611686018427387904 := by
      have ht := UInt64.le_iff_toNat_le.mp h
      simpa [MAX_RING_CAPACITY] using ht
    have hsub : (m - 1).toNat = m.toNat - 1 := by
      rw [UInt64.toNat_sub_of_le m 1 (UInt64.le_of_lt h1)]
      simp
    have hlt : (m - 1).toNat < 2^63 := by
      rw [hsub]
      have h63 : (2 : Nat) ^ 62 ≤ 2^63 :=
        Nat.pow_le_pow_right (by decide) (by decide)
      have heq62 : (2 : Nat) ^ 62 = 4611686018427387904 := by decide
      omega
    obtain ⟨v, hv, _⟩ := ring_capacity_for_some_of_lt h1 hlt
    rw [hv]
    rfl

theorem ring_capacity_for_pow_two {m : UInt64} (h1 : 1 < m)
    (h2 : m ≤ MAX_RING_CAPACITY) :
    ∃ k v, ring_capacity_for m = some v ∧ v.toNat = 2^k ∧
      m.toNat ≤ 2^k ∧ v.toNat ≤ 2^62 ∧ k ≤ 62 := by
  have hmax : m.toNat ≤ 4611686018427387904 := by
    have ht := UInt64.le_iff_toNat_le.mp h2
    simpa [MAX_RING_CAPACITY] using ht
  have hsub : (m - 1).toNat = m.toNat - 1 := by
    rw [UInt64.toNat_sub_of_le m 1 (UInt64.le_of_lt h1)]
    simp
  have hlt : (m - 1).toNat < 2^63 := by
    rw [hsub]
    have h63 : (2 : Nat) ^ 62 ≤ 2^63 :=
      Nat.pow_le_pow_right (by decide) (by decide)
    have heq62 : (2 : Nat) ^ 62 = 4611686018427387904 := by decide
    omega
  obtain ⟨v, hv, hvt⟩ := ring_capacity_for_some_of_lt h1 hlt
  have hk62 : Nat.log2 (m - 1).toNat ≤ 61 := by
    by_cases hk61 : Nat.log2 (m - 1).toNat ≤ 61
    · exact hk61
    · exfalso
      have hge1 : 2 ^ Nat.log2 (m - 1).toNat ≤ (m - 1).toNat :=
        Nat.ge_two_pow_of_testBit (Nat.testBit_log2 (by
          rw [hsub]
          have h1t : 1 < m.toNat := by
            simpa using UInt64.lt_iff_toNat_lt.mp h1
          omega))
      have hge2 : 2^62 ≤ 2 ^ Nat.log2 (m - 1).toNat :=
        Nat.pow_le_pow_right (by decide) (by omega)
      have heq62 : (2 : Nat) ^ 62 = 4611686018427387904 := by decide
      omega
  refine ⟨Nat.log2 (m - 1).toNat + 1, v, hv, hvt, ?_, ?_, by omega⟩
  · have hlt2 : (m - 1).toNat < 2 ^ (Nat.log2 (m - 1).toNat + 1) := Nat.lt_log2_self
    rw [hsub] at hlt2 ⊢
    omega
  · rw [hvt]
    exact Nat.pow_le_pow_right (by decide) (by omega)



-- --------------------------------------------------------------- ring pure decisions
theorem ring_capacity_request_ok_iff (m : UInt64) :
    ring_capacity_request_ok m = true ↔ m ≤ MAX_RING_CAPACITY := by
  simp [ring_capacity_request_ok, MAX_RING_CAPACITY]

theorem ring_len_eq (w r : UInt64) : ring_len w r = w - r := by
  simp [ring_len]

theorem ring_len_toNat_of_le {w r : UInt64} (h : r ≤ w) :
    (ring_len w r).toNat = w.toNat - r.toNat := by
  rw [ring_len_eq]
  exact UInt64.toNat_sub_of_le w r h

theorem ring_advance_eq (pos n : UInt64) : ring_advance pos n = pos + n := by
  simp [ring_advance]

theorem ring_slot_eq (pos mask : UInt64) : ring_slot pos mask = pos &&& mask := by
  simp [ring_slot]

theorem ring_slot_le_mask (pos mask : UInt64) : ring_slot pos mask ≤ mask := by
  rw [ring_slot_eq]
  exact UInt64.and_le_right

theorem ring_is_full_iff (capacity w r : UInt64) :
    ring_is_full capacity w r = true ↔ ring_len w r = capacity := by
  simp [ring_is_full]

theorem ring_transfer_count_eq (wanted available : UInt64) :
    ring_transfer_count wanted available = min wanted available := by
  unfold ring_transfer_count
  by_cases h : wanted < available
  · simp [h, u64_min_eq_left (UInt64.le_of_lt h)]
  · simp [h, u64_min_eq_right (u64_le_of_not_lt h)]

theorem needs_rebase_iff (run_frames : UInt64) :
    needs_rebase run_frames = true ↔ run_frames > RUN_REBASE_LIMIT := by
  simp [needs_rebase, RUN_REBASE_LIMIT]

-- --------------------------------------------------------------- ring_free_space
theorem ring_free_space_eq_some_iff (capacity w r : UInt64) :
    ring_free_space capacity w r = some (capacity - ring_len w r) ↔
      ring_len w r ≤ capacity := by
  unfold ring_free_space raven_sub_u64
  constructor
  · intro h
    by_cases hc : (ring_len w r).toNat ≤ capacity.toNat
    · exact UInt64.le_iff_toNat_le.mpr hc
    · simp [hc] at h
  · intro h
    have hc : (ring_len w r).toNat ≤ capacity.toNat :=
      UInt64.le_iff_toNat_le.mp h
    simp [hc]

theorem ring_free_space_none_iff (capacity w r : UInt64) :
    ring_free_space capacity w r = none ↔ capacity < ring_len w r := by
  unfold ring_free_space raven_sub_u64
  constructor
  · intro h
    by_cases hc : (ring_len w r).toNat ≤ capacity.toNat
    · simp [hc] at h
    · exact UInt64.lt_iff_toNat_lt.mpr (by omega)
  · intro h
    have hc : ¬ (ring_len w r).toNat ≤ capacity.toNat := by
      have := UInt64.lt_iff_toNat_lt.mp h
      omega
    simp [hc]

theorem ring_free_space_no_fault_of_len_le {capacity w r : UInt64}
    (h : ring_len w r ≤ capacity) : ring_free_space_no_fault capacity w r := by
  unfold ring_free_space_no_fault
  have h2 := (ring_free_space_eq_some_iff capacity w r).mpr h
  simp [h2]

-- --------------------------------------------------------------- ring_first_chunk
theorem ring_first_chunk_eq_some_iff (count capacity start : UInt64) :
    ring_first_chunk count capacity start =
      some (min count (capacity - start)) ↔ start ≤ capacity := by
  unfold ring_first_chunk raven_sub_u64
  by_cases hs : start ≤ capacity
  · have hc : start.toNat ≤ capacity.toNat := UInt64.le_iff_toNat_le.mp hs
    constructor
    · intro _
      exact hs
    · intro _
      by_cases hlt : count < capacity - start
      · simp [hc, hlt, u64_min_eq_left (UInt64.le_of_lt hlt)]
      · simp [hc, hlt, u64_min_eq_right (u64_le_of_not_lt hlt)]
  · have hc : ¬ start.toNat ≤ capacity.toNat := by
      intro hcc
      exact hs (UInt64.le_iff_toNat_le.mpr hcc)
    simp [hc, hs]

theorem ring_first_chunk_none_iff (count capacity start : UInt64) :
    ring_first_chunk count capacity start = none ↔ capacity < start := by
  unfold ring_first_chunk raven_sub_u64
  by_cases hs : start ≤ capacity
  · have hc : start.toNat ≤ capacity.toNat := UInt64.le_iff_toNat_le.mp hs
    have hnc : ¬ capacity < start := by
      intro hlt
      have ht := UInt64.lt_iff_toNat_lt.mp hlt
      omega
    by_cases hlt : count < capacity - start <;> simp [hc, hlt, hnc]
  · have hc : ¬ start.toNat ≤ capacity.toNat := by
      intro hcc
      exact hs (UInt64.le_iff_toNat_le.mpr hcc)
    have hlt : capacity < start :=
      UInt64.lt_iff_toNat_lt.mpr (by omega)
    simp [hc, hlt]

theorem ring_first_chunk_no_fault_of_start_le {count capacity start : UInt64}
    (h : start ≤ capacity) : ring_first_chunk_no_fault count capacity start := by
  unfold ring_first_chunk_no_fault
  have h2 := (ring_first_chunk_eq_some_iff count capacity start).mpr h
  simp [h2]

-- --------------------------------------------------------------- scheduler offsets
theorem event_offset_no_fault_proved (sample playhead : UInt64) :
    event_offset_no_fault sample playhead := by
  unfold event_offset_no_fault event_offset raven_sub_u64
  by_cases h : sample > playhead
  · have hc : playhead.toNat ≤ sample.toNat :=
      UInt64.le_iff_toNat_le.mp (UInt64.le_of_lt h)
    simp [h, hc]
  · simp [h]

theorem event_offset_exact (sample playhead : UInt64) :
    event_offset sample playhead = some (if sample > playhead then sample - playhead else 0) := by
  unfold event_offset raven_sub_u64
  by_cases h : sample > playhead
  · have hc : playhead.toNat ≤ sample.toNat :=
      UInt64.le_iff_toNat_le.mp (UInt64.le_of_lt h)
    simp [h, hc]
  · simp [h]

theorem frames_until_no_fault_proved (deadline run_frames : UInt64) :
    frames_until_no_fault deadline run_frames := by
  unfold frames_until_no_fault frames_until raven_sub_u64
  by_cases h : deadline > run_frames
  · have hc : run_frames.toNat ≤ deadline.toNat :=
      UInt64.le_iff_toNat_le.mp (UInt64.le_of_lt h)
    simp [h, hc]
  · simp [h]

theorem frames_until_exact (deadline run_frames : UInt64) :
    frames_until deadline run_frames =
      some (if deadline > run_frames then deadline - run_frames else 0) := by
  unfold frames_until raven_sub_u64
  by_cases h : deadline > run_frames
  · have hc : run_frames.toNat ≤ deadline.toNat :=
      UInt64.le_iff_toNat_le.mp (UInt64.le_of_lt h)
    simp [h, hc]
  · simp [h]

-- --------------------------------------------------------------- loop_wrap_tick
theorem loop_wrap_tick_no_fault_proved (s e tick : UInt64) :
    loop_wrap_tick_no_fault s e tick := by
  unfold loop_wrap_tick_no_fault loop_wrap_tick raven_sub_u64 raven_rem_u64 raven_add_u64
  by_cases h : s < e ∧ e ≤ tick
  · obtain ⟨h1, h2⟩ := h
    have hst : s.toNat ≤ tick.toNat :=
      UInt64.le_iff_toNat_le.mp (u64_trans_le (UInt64.le_of_lt h1) h2)
    have hse : s.toNat ≤ e.toNat := UInt64.le_iff_toNat_le.mp (UInt64.le_of_lt h1)
    have h1t : s.toNat < e.toNat := UInt64.lt_iff_toNat_lt.mp h1
    have hne : e - s ≠ (0 : UInt64) := u64_sub_ne_zero h1
    have hpos : 0 < e.toNat - s.toNat := by omega
    have hlt := Nat.mod_lt (tick.toNat - s.toNat) hpos
    have hrem : s.toNat + (tick.toNat - s.toNat) % (e.toNat - s.toNat) <
        18446744073709551616 := by
      have he := e.toNat_lt
      omega
    have he := e.toNat_lt
    simp [h1, h2, hst, hse, hne,
      UInt64.toNat_sub_of_le tick s (u64_trans_le (UInt64.le_of_lt h1) h2),
      UInt64.toNat_sub_of_le e s (UInt64.le_of_lt h1)]
    omega
  · simp [h]

theorem loop_wrap_tick_in_range {s e tick : UInt64} (h1 : s < e) (h2 : e ≤ tick) :
    ∃ v, loop_wrap_tick s e tick = some v ∧ s ≤ v ∧ v < e ∧
      v.toNat - s.toNat = (tick.toNat - s.toNat) % (e.toNat - s.toNat) := by
  have hst : s.toNat ≤ tick.toNat :=
    UInt64.le_iff_toNat_le.mp (u64_trans_le (UInt64.le_of_lt h1) h2)
  have hse : s.toNat ≤ e.toNat := UInt64.le_iff_toNat_le.mp (UInt64.le_of_lt h1)
  have h1t : s.toNat < e.toNat := UInt64.lt_iff_toNat_lt.mp h1
  have hne : e - s ≠ (0 : UInt64) := u64_sub_ne_zero h1
  have hpos : 0 < e.toNat - s.toNat := by omega
  have hlt := Nat.mod_lt (tick.toNat - s.toNat) hpos
  have hsub1 : (tick - s).toNat = tick.toNat - s.toNat :=
    UInt64.toNat_sub_of_le tick s (u64_trans_le (UInt64.le_of_lt h1) h2)
  have hsub2 : (e - s).toNat = e.toNat - s.toNat :=
    UInt64.toNat_sub_of_le e s (UInt64.le_of_lt h1)
  have hmod : ((tick - s) % (e - s)).toNat =
      (tick.toNat - s.toNat) % (e.toNat - s.toNat) := by
    rw [← hsub1, ← hsub2]
    exact UInt64.toNat_mod _ _
  have hbound : s.toNat + ((tick - s) % (e - s)).toNat < 18446744073709551616 := by
    rw [hmod]
    have he := e.toNat_lt
    omega
  have hsum : (s + (tick - s) % (e - s)).toNat =
      s.toNat + ((tick - s) % (e - s)).toNat := by
    rw [UInt64.toNat_add, Nat.mod_eq_of_lt hbound]
  refine ⟨s + (tick - s) % (e - s), ?_, ?_, ?_, ?_⟩
  · unfold loop_wrap_tick raven_sub_u64 raven_rem_u64 raven_add_u64
    have hrem : s.toNat + ((tick - s) % (e - s)).toNat < 18446744073709551616 := hbound
    have he := e.toNat_lt
    simp [h1, h2, hst, hse, hne, hmod]
    omega
  · apply UInt64.le_iff_toNat_le.mpr
    rw [hsum, hmod]
    omega
  · apply UInt64.lt_iff_toNat_lt.mpr
    rw [hsum, hmod]
    omega
  · rw [hsum, hmod]
    omega

theorem loop_wrap_tick_identity {s e tick : UInt64}
    (h : ¬ (s < e ∧ e ≤ tick)) : loop_wrap_tick s e tick = some tick := by
  unfold loop_wrap_tick
  simp [h]

-- --------------------------------------------------------------- trainer_steps
theorem trainer_steps_no_fault_proved (pass pps : UInt32) :
    trainer_steps_no_fault pass pps := by
  unfold trainer_steps_no_fault trainer_steps raven_div_u32
  by_cases h : pps = 0
  · simp [h]
  · simp [h]

theorem trainer_steps_exact (pass pps : UInt32) :
    trainer_steps pass pps = some (pass / max pps 1) := by
  unfold trainer_steps raven_div_u32
  by_cases h : pps = 0
  · subst h
    have hm : max (0 : UInt32) 1 = 1 := rfl
    simp [hm]
  · have hle : (1 : UInt32) ≤ pps := by
      apply UInt32.le_iff_toNat_le.mpr
      have hne : pps.toNat ≠ 0 := by
        intro hz
        apply h
        exact UInt32.toNat_inj.mp (by simp [hz])
      simp
      omega
    have hm : max pps 1 = pps := Std.LawfulOrderLeftLeaningMax.max_eq_left pps 1 hle
    simp [h, hm]

-- --------------------------------------------------------------- notes
theorem note_key_valid_iff (channel note : UInt8) :
    note_key_valid channel note = true ↔ channel < 16 ∧ note < 128 := by
  simp [note_key_valid]

theorem note_word_toNat (note : UInt8) :
    (note_word note).toNat = note.toNat / 64 := by
  have hlt := note.toNat_lt
  have hdiv : ((note.toNat : Int) / 2^6).toNat = note.toNat / 64 :=
    Nat.add_zero _
  have hmod : (((note.toNat : Int) / 2^6) % 256).toNat = note.toNat / 64 := by
    have hnonneg : (0 : Int) ≤ (note.toNat : Int) / 2^6 := by
      apply Int.ediv_nonneg
      · exact Int.natCast_nonneg _
      · decide
    rw [Int.toNat_emod hnonneg (by decide), hdiv]
    exact Nat.mod_eq_of_lt (by omega)
  have hnw : note_word note = UInt8.ofNat ((((note.toNat : Int) / 2^6) % 256).toNat) := rfl
  rw [hnw, hmod]
  have h2 : (UInt8.ofNat (note.toNat / 64)).toNat = (note.toNat / 64) % 2^8 := rfl
  rw [h2]
  exact Nat.mod_eq_of_lt (by omega)

theorem note_bit_bound (note : UInt8) :
    (note &&& (63 : UInt8)).toNat < 64 := by
  have hle : (note &&& (63 : UInt8)).toNat ≤ (63 : UInt8).toNat := by
    rw [UInt8.toNat_and]
    exact Nat.and_le_right
  simp at hle ⊢
  omega

theorem note_bit_pow_lt (note : UInt8) :
    2 ^ ((note &&& (63 : UInt8)).toNat) < 18446744073709551616 := by
  have h1 := note_bit_bound note
  have hle : 2 ^ ((note &&& (63 : UInt8)).toNat) ≤ 2 ^ 63 :=
    Nat.pow_le_pow_right (by decide) (by omega)
  have hlt : (2 : Nat) ^ 63 < 2 ^ 64 :=
    Nat.pow_lt_pow_right (by decide) (by decide)
  have heq : (2 : Nat) ^ 64 = 18446744073709551616 := by decide
  omega

theorem note_bit_no_fault_proved (note : UInt8) : note_bit_no_fault note := by
  have h1 := note_bit_bound note
  rw [UInt8.toNat_and] at h1
  simp at h1
  have h1i : ((note.toNat &&& 63 : Nat) : Int) < 64 := by omega
  have h0 : (0 : Int) ≤ ((note.toNat &&& 63 : Nat) : Int) := by omega
  unfold note_bit_no_fault note_bit raven_shl_u64
  simp [h0, h1i]

theorem note_bit_exact (note : UInt8) :
    ∃ v, note_bit note = some v ∧
      v.toNat = 2 ^ ((note &&& (63 : UInt8)).toNat) := by
  have h1 := note_bit_bound note
  have h1n : (note &&& (63 : UInt8)).toNat = note.toNat &&& 63 := by
    rw [UInt8.toNat_and]
    simp
  have h1i : ((note.toNat &&& 63 : Nat) : Int) < 64 := by omega
  have h0 : (0 : Int) ≤ ((note.toNat &&& 63 : Nat) : Int) := by omega
  have hpow := note_bit_pow_lt note
  refine ⟨UInt64.ofNat (2 ^ ((note &&& (63 : UInt8)).toNat)), ?_, ?_⟩
  · unfold note_bit raven_shl_u64 raven_shl_raw_u64
    simp [h0, h1i, h1n]
    apply UInt64.toNat_inj.mp
    unfold raven_ofint_u64
    have hof : ∀ n : Nat, (UInt64.ofNat n).toNat = n % 2^64 := fun n => rfl
    rw [hof, hof]
    have hpow' : 2 ^ (note.toNat &&& 63) < 18446744073709551616 := by
      rw [← h1n]
      exact hpow
    rw [Nat.mod_eq_of_lt hpow']
    show (2 ^ (note.toNat &&& 63) % 18446744073709551616) % 2^64 =
      2 ^ (note.toNat &&& 63)
    rw [Nat.mod_eq_of_lt hpow', Nat.mod_eq_of_lt hpow']
  · have h2 : (UInt64.ofNat (2 ^ ((note &&& (63 : UInt8)).toNat))).toNat =
        2 ^ ((note &&& (63 : UInt8)).toNat) % 2^64 := rfl
    rw [h2]
    exact Nat.mod_eq_of_lt hpow

-- --------------------------------------------------------------- masks
theorem mask_keep_eq (c t : UInt64) : mask_keep c t = c &&& t := by
  simp [mask_keep]

theorem mask_release_no_fault_proved (c t : UInt64) : mask_release_no_fault c t := by
  unfold mask_release_no_fault mask_release raven_sub_u64
  have hle : c.toNat &&& t.toNat ≤ c.toNat := Nat.and_le_left
  simp [hle]

theorem mask_release_exact (c t : UInt64) :
    mask_release c t = some (c - (c &&& t)) := by
  unfold mask_release raven_sub_u64
  have hle : c.toNat &&& t.toNat ≤ c.toNat := Nat.and_le_left
  simp [hle]

theorem mask_partition (c t : UInt64) :
    (c - (c &&& t)) + (c &&& t) = c := by
  apply UInt64.toNat_inj.mp
  have hle : c &&& t ≤ c := UInt64.and_le_left
  rw [UInt64.toNat_add,
    UInt64.toNat_sub_of_le c (c &&& t) hle, UInt64.toNat_and]
  have hsum : c.toNat - (c.toNat &&& t.toNat) + (c.toNat &&& t.toNat) = c.toNat := by
    have h2 : c.toNat &&& t.toNat ≤ c.toNat := Nat.and_le_left
    omega
  rw [hsum]
  exact Nat.mod_eq_of_lt c.toNat_lt

theorem aux_sub_div (a k i : Nat) (hk : k ≤ a) (hm : k % 2^i ≤ a % 2^i) :
    (a - k) / 2^i = a / 2^i - k / 2^i := by
  have hd : 0 < 2^i := Nat.two_pow_pos i
  have ha : a = 2^i * (a / 2^i) + a % 2^i := (Nat.div_add_mod a (2^i)).symm
  have hk2 : k = 2^i * (k / 2^i) + k % 2^i := (Nat.div_add_mod k (2^i)).symm
  have hle : k / 2^i ≤ a / 2^i := Nat.div_le_div_right hk
  have aux : ∀ d A K ra rk : Nat, K ≤ A → rk ≤ ra →
      (d*A+ra) - (d*K+rk) = d*(A-K) + (ra-rk) := by
    intro d A K ra rk h1 h2
    have hle2 : d*K+rk ≤ d*A+ra := by
      have h3 := Nat.mul_le_mul_left d h1
      omega
    rw [Nat.sub_eq_iff_eq_add hle2, Nat.mul_sub_left_distrib]
    have hXY : d*K ≤ d*A := Nat.mul_le_mul_left d h1
    generalize hX : d*A = X
    generalize hY : d*K = Y
    generalize hZ : ra-rk = Z
    have hZ2 : Z + rk = ra := by rw [← hZ]; exact Nat.sub_add_cancel h2
    have hXY2 : X - Y + Y = X := by rw [← hX, ← hY]; exact Nat.sub_add_cancel hXY
    omega
  have heq : a - k = 2^i * (a/2^i - k/2^i) + (a % 2^i - k % 2^i) := by
    have h := aux (2^i) (a/2^i) (k/2^i) (a%2^i) (k%2^i) hle hm
    rw [← ha, ← hk2] at h
    exact h
  rw [heq, Nat.mul_add_div hd]
  have hlt : a % 2^i - k % 2^i < 2^i := by
    have h3 := Nat.mod_lt a hd
    omega
  simp [Nat.div_eq_of_lt hlt]

theorem aux_sub_and_eq_xor (a b : Nat) :
    a - (a &&& b) = a ^^^ (a &&& b) := by
  apply Nat.eq_of_testBit_eq
  intro i
  have hkbit : ∀ j, (a &&& b).testBit j = true → a.testBit j = true := by
    intro j hj
    rw [Nat.testBit_and] at hj
    exact (Bool.and_eq_true_iff.mp hj).1
  have hmod : (a &&& b) % 2^i ≤ a % 2^i := by
    apply Nat.le_of_testBit
    intro j hj
    rw [Nat.testBit_mod_two_pow] at hj ⊢
    by_cases hji : j < i
    · simp only [hji, decide_true, Bool.true_and] at hj ⊢
      exact hkbit j hj
    · simp [hji] at hj
  have hdiv := aux_sub_div a (a &&& b) i Nat.and_le_left hmod
  simp only [Nat.testBit_eq_decide_div_mod_eq, Nat.xor_div_two_pow, hdiv]
  by_cases hA : a / 2^i % 2 = 1
  · by_cases hK : (a &&& b) / 2^i % 2 = 1
    · have h1 : (a / 2^i - (a &&& b) / 2^i) % 2 = 0 := by
        have hle : (a &&& b) / 2^i ≤ a / 2^i := Nat.div_le_div_right Nat.and_le_left
        omega
      simp [hA, hK, h1]
    · have hk0 : (a &&& b) / 2^i % 2 = 0 := by omega
      have h1 : (a / 2^i - (a &&& b) / 2^i) % 2 = 1 := by
        have hle : (a &&& b) / 2^i ≤ a / 2^i := Nat.div_le_div_right Nat.and_le_left
        omega
      simp [hA, hk0, h1]
  · by_cases hK : (a &&& b) / 2^i % 2 = 1
    · exfalso
      have hkt : (a &&& b).testBit i = true := by
        rw [Nat.testBit_eq_decide_div_mod_eq]
        simp [hK]
      have hat := hkbit i hkt
      rw [Nat.testBit_eq_decide_div_mod_eq] at hat
      simp [hA] at hat
    · have hk0 : (a &&& b) / 2^i % 2 = 0 := by omega
      have ha0 : a / 2^i % 2 = 0 := by omega
      have h1 : (a / 2^i - (a &&& b) / 2^i) % 2 = 0 := by
        have hle : (a &&& b) / 2^i ≤ a / 2^i := Nat.div_le_div_right Nat.and_le_left
        omega
      simp [ha0, hk0, h1]

theorem aux_sub_and_and_eq_zero (a b : Nat) :
    (a - (a &&& b)) &&& (a &&& b) = 0 := by
  rw [aux_sub_and_eq_xor a b]
  apply Nat.eq_of_testBit_eq
  intro i
  rw [Nat.testBit_and, Nat.testBit_xor, Nat.zero_testBit]
  by_cases hk : (a &&& b).testBit i = true
  · have hk' : a.testBit i = true ∧ b.testBit i = true := by
      rw [Nat.testBit_and] at hk
      exact Bool.and_eq_true_iff.mp hk
    simp [hk'.1, hk]
  · have hkf : (a &&& b).testBit i = false := by
      cases hb : (a &&& b).testBit i with
      | false => rfl
      | true => exact absurd hb hk
    simp [hkf]

theorem mask_release_keep_disjoint (c t : UInt64) :
    (c - (c &&& t)) &&& (c &&& t) = 0 := by
  apply UInt64.toNat_inj.mp
  have hle : c &&& t ≤ c := UInt64.and_le_left
  rw [UInt64.toNat_and, UInt64.toNat_sub_of_le c (c &&& t) hle, UInt64.toNat_and]
  simp only [UInt64.toNat_zero]
  exact aux_sub_and_and_eq_zero c.toNat t.toNat

end RtCore
