/-
Ring obligations beyond the reference file, over mathematical values only.
Bridges the 64-bit native ring to the abstract model:

* logical counters live modulo 2^64; the wrapped distance equals the
  logical distance while occupancy stays below 2^63;
* power-of-two capacities divide 2^64, so a slot index is the same before and
  after a counter rollover;
* a free write slot differs from every unread slot (also modulo 2^64);
* bulk transfers are list append / take / drop, at most two contiguous chunks.

Native checks (odin/rt/core/decisions_test.odin, ring_test.odin) compare the
Odin procedures against independent wide arithmetic; this file covers the
mathematical contract for arbitrary values.
-/

namespace RtProofs.Ring

/-- Wrapped counter distance equals the logical occupancy. -/
theorem wrapped_distance (r w c : Nat) (hrw : r ≤ w) (hwc : w - r ≤ c)
    (hc : c < 9223372036854775808) :
    (w % 18446744073709551616 + 18446744073709551616 - r % 18446744073709551616)
      % 18446744073709551616 = w - r := by
  omega

/-- The counter rolls over to zero. -/
theorem rollover_wraps_to_zero : (18446744073709551615 + 1) % 18446744073709551616 = 0 := by
  decide

/-- Any capacity dividing 2^64 sees the same slot before and after reduction of the counter. -/
theorem slot_stable_across_rollover (c w : Nat) (hc : c ∣ 18446744073709551616) :
    (w % 18446744073709551616) % c = w % c :=
  Nat.mod_mod_of_dvd w hc

/-- Every power of two up to 2^64 divides the counter modulus. -/
theorem pow2_capacity_divides_modulus (k : Nat) (hk : k ≤ 64) :
    2 ^ k ∣ 18446744073709551616 := by
  have h : 2 ^ k ∣ 2 ^ 64 := Nat.pow_dvd_pow 2 hk
  simpa using h

/-- A free write position differs, in slot, from an unread position at positive distance below capacity. -/
theorem free_slot_disjoint (c k w : Nat) (hk : k < w) (hd : w - k < c) :
    k % c ≠ w % c := by
  intro h
  have h0 : (w - k) % c = 0 := Nat.sub_mod_eq_zero_of_mod_eq h.symm
  have hdvd : c ∣ w - k := Nat.dvd_of_mod_eq_zero h0
  have hle : c ≤ w - k := Nat.le_of_dvd (by omega) hdvd
  omega

/-- The same, for counters stored modulo 2^64 and capacities that divide it. -/
theorem wrapped_free_slot_disjoint (c k w : Nat) (hc : c ∣ 18446744073709551616)
    (hk : k < w) (hd : w - k < c) :
    (k % 18446744073709551616) % c ≠ (w % 18446744073709551616) % c := by
  rw [slot_stable_across_rollover c k hc, slot_stable_across_rollover c w hc]
  exact free_slot_disjoint c k w hk hd

/-- Splitting a transfer of `count ≤ cap` slots starting at slot `start < cap` into
at most two contiguous chunks: the chunks add up, and the second ends before `start`. -/
theorem two_chunk_split (count cap start : Nat) (hs : start < cap) (hc : count ≤ cap) :
    min count (cap - start) + (count - min count (cap - start)) = count ∧
    count - min count (cap - start) ≤ start := by
  omega

/-- Bulk push: the longest prefix of `src` that fits is appended. -/
def pushBulk {α : Type} (cap : Nat) (q src : List α) : List α :=
  q ++ src.take (min src.length (cap - q.length))

/-- Bulk pop: the first `n` queued items leave, the rest stays in order. -/
def popBulk {α : Type} (n : Nat) (q : List α) : List α × List α :=
  (q.take n, q.drop n)

theorem pushBulk_length {α : Type} (cap : Nat) (q src : List α) :
    (pushBulk cap q src).length = q.length + min src.length (cap - q.length) := by
  unfold pushBulk
  simp only [List.length_append, List.length_take]
  omega

theorem pushBulk_within_capacity {α : Type} (cap : Nat) (q src : List α)
    (h : q.length ≤ cap) : (pushBulk cap q src).length ≤ cap := by
  have hlen := pushBulk_length cap q src
  omega

/-- FIFO: older items stay at the front. -/
theorem pushBulk_preserves_prefix {α : Type} (cap : Nat) (q src : List α) :
    q <+: pushBulk cap q src := by
  unfold pushBulk
  exact List.prefix_append q _

/-- A full ring accepts nothing. -/
theorem pushBulk_full_identity {α : Type} (cap : Nat) (q src : List α)
    (h : q.length = cap) : pushBulk cap q src = q := by
  have hz : cap - q.length = 0 := by omega
  simp [pushBulk, hz]

/-- An empty source leaves the queue untouched. -/
theorem pushBulk_empty_source {α : Type} (cap : Nat) (q : List α) :
    pushBulk cap q [] = q := by
  simp [pushBulk]

/-- Pop partitions the queue into the taken prefix and the remainder. -/
theorem popBulk_partition {α : Type} (n : Nat) (q : List α) :
    (popBulk n q).1 ++ (popBulk n q).2 = q := by
  unfold popBulk
  exact List.take_append_drop n q

theorem popBulk_length_taken {α : Type} (n : Nat) (q : List α) :
    (popBulk n q).1.length = min n q.length := by
  unfold popBulk
  simp [List.length_take]

theorem popBulk_length_rest {α : Type} (n : Nat) (q : List α) :
    (popBulk n q).2.length = q.length - n := by
  unfold popBulk
  simp [List.length_drop]

/-- Empty pop and zero-length pop are identities. -/
theorem popBulk_empty {α : Type} (n : Nat) : popBulk n ([] : List α) = ([], []) := by
  simp [popBulk]

theorem popBulk_zero {α : Type} (q : List α) : popBulk 0 q = ([], q) := by
  simp [popBulk]

end RtProofs.Ring
