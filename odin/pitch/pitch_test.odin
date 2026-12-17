package pitch

import "base:intrinsics"
import "core:math"
import "core:mem"
import "core:testing"

Slice_Hdr :: struct {
	data:   rawptr,
	length: int,
}

nan_f32 :: proc() -> f32 {
	return transmute(f32)u32(0x7fc00000)
}

inf_f32 :: proc() -> f32 {
	return transmute(f32)u32(0x7f800000)
}

test_storage :: proc(window: int) -> Storage {
	return Storage {
		ring      = make([]f32, window),
		sam       = make([]f64, window),
		distances = make([]i64, window),
		mins      = make([]i32, window),
		maxs      = make([]i32, window),
	}
}

free_storage :: proc(s: Storage) {
	delete(s.ring)
	delete(s.sam)
	delete(s.distances)
	delete(s.mins)
	delete(s.maxs)
}

sine_samples :: proc(n: int, freq: f64, rate: f64 = 44100.0) -> []f32 {
	out := make([]f32, n)
	for i in 0 ..< n {
		out[i] = f32(0.5 * math.sin(2.0 * math.PI * freq * f64(i) / rate))
	}
	return out
}

chirp_samples :: proc(n: int) -> []f32 {
	out := make([]f32, n)
	phase := 0.0
	for i in 0 ..< n {
		freq := 180.0 + 140.0 * f64(i) / f64(max(n, 1))
		out[i] = f32(0.5 * math.sin(phase) + 0.1 * math.sin(2.0 * phase))
		phase += 2.0 * math.PI * freq / 44100.0
	}
	return out
}

tracker_with :: proc(t: ^testing.T, window: int, hop: int, rate: f32 = 44100) -> (Tracker, Storage) {
	storage := test_storage(window)
	tracker: Tracker
	st := init(&tracker, Config{sample_rate = rate, window = window, hop = hop}, storage)
	testing.expect(t, st == .Ok, "tracker_with init failed")
	return tracker, storage
}

frame_eq :: proc(a, b: Frame) -> bool {
	return a.start == b.start && transmute(u64)a.hz == transmute(u64)b.hz && a.confidence == b.confidence
}

frames_eq :: proc(a, b: []Frame) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if !frame_eq(a[i], b[i]) {
			return false
		}
	}
	return true
}

snap_eq :: proc(a, b: State) -> bool {
	return a.total == b.total && a.cursor == b.cursor && a.filled == b.filled &&
		a.remaining == b.remaining && a.emitted == b.emitted && a.confidence == b.confidence
}

// Stream positioning only; compute legitimately advances dynamic confidence.
snap_stream_eq :: proc(a, b: State) -> bool {
	return a.total == b.total && a.cursor == b.cursor && a.filled == b.filled &&
		a.remaining == b.remaining && a.emitted == b.emitted
}

@(test)
invalid_config :: proc(t: ^testing.T) {
	storage := test_storage(1024)
	defer free_storage(storage)
	cases := [][2]any {
		{Config{44100, 0, 1}, Status.Not_Power_Of_Two},
		{Config{44100, -1024, 1}, Status.Not_Power_Of_Two},
		{Config{44100, 1000, 1000}, Status.Not_Power_Of_Two},
		{Config{44100, 512, 512}, Status.Window_Range},
		{Config{44100, 1 << 31, 1}, Status.Window_Range},
		{Config{44100, 1024, 0}, Status.Bad_Hop},
		{Config{44100, 1024, 1025}, Status.Bad_Hop},
		{Config{44100, 1024, -3}, Status.Bad_Hop},
		{Config{0, 1024, 256}, Status.Bad_Rate},
		{Config{-44100, 1024, 256}, Status.Bad_Rate},
		{Config{nan_f32(), 1024, 256}, Status.Bad_Rate},
		{Config{inf_f32(), 1024, 256}, Status.Bad_Rate},
	}
	for c in cases {
		tracker: Tracker
		st := init(&tracker, c[0].(Config), storage)
		testing.expect(t, st == c[1].(Status), "invalid config status mismatch")
		// Failed init borrows nothing: tracker stays inactive and usable.
		_, sst := snapshot(&tracker)
		testing.expect(t, sst == .Inactive, "failed init left tracker live")
	}
	// Each short slice is rejected.
	shorts := [5]Storage{
		{ring = storage.ring[:512], sam = storage.sam, distances = storage.distances, mins = storage.mins, maxs = storage.maxs},
		{ring = storage.ring, sam = storage.sam[:512], distances = storage.distances, mins = storage.mins, maxs = storage.maxs},
		{ring = storage.ring, sam = storage.sam, distances = storage.distances[:512], mins = storage.mins, maxs = storage.maxs},
		{ring = storage.ring, sam = storage.sam, distances = storage.distances, mins = storage.mins[:512], maxs = storage.maxs},
		{ring = storage.ring, sam = storage.sam, distances = storage.distances, mins = storage.mins, maxs = storage.maxs[:512]},
	}
	for s in shorts {
		tracker: Tracker
		testing.expect(t, init(&tracker, Config{44100, 1024, 256}, s) == .Short_Storage, "short storage accepted")
	}
	// Forged nil-data slice with sufficient length.
	bad_ring := transmute([]f32)Slice_Hdr{nil, 1024}
	tracker: Tracker
	testing.expect(t, init(&tracker, Config{44100, 1024, 256}, Storage{ring = bad_ring, sam = storage.sam, distances = storage.distances, mins = storage.mins, maxs = storage.maxs}) == .Short_Storage, "nil ring accepted")
	// Aliased storage slices.
	shared := make([]i32, 1024)
	defer delete(shared)
	tracker2: Tracker
	testing.expect(t, init(&tracker2, Config{44100, 1024, 256}, Storage{ring = storage.ring, sam = storage.sam, distances = storage.distances, mins = shared, maxs = shared}) == .Overlapping, "aliased storage accepted")
}

@(test)
lifecycle :: proc(t: ^testing.T) {
	testing.expect(t, init(nil, Config{44100, 1024, 256}, Storage{}) == .Inactive, "nil init not Inactive")
	testing.expect(t, deinit(nil) == .Inactive, "nil deinit not Inactive")
	testing.expect(t, reset(nil) == .Inactive, "nil reset not Inactive")
	_, st := snapshot(nil)
	testing.expect(t, st == .Inactive, "nil snapshot not Inactive")
	n, rst := required(nil, 1)
	testing.expect(t, n == 0 && rst == .Inactive, "nil required not Inactive")
	w, pst := push(nil, nil, nil)
	testing.expect(t, w == 0 && pst == .Inactive, "nil push not Inactive")
	est, cst := compute(nil, nil)
	testing.expect(t, est.hz == 0 && est.confidence == 0 && cst == .Inactive, "nil compute not Inactive")

	tracker: Tracker
	testing.expect(t, deinit(&tracker) == .Ok, "deinit after failed/never init not idempotent Ok")
	testing.expect(t, reset(&tracker) == .Inactive, "reset inactive not Inactive")
	storage := test_storage(1024)
	defer free_storage(storage)
	testing.expect(t, init(&tracker, Config{44100, 1024, 256}, storage) == .Ok, "init failed")
	testing.expect(t, init(&tracker, Config{44100, 1024, 256}, storage) == .Already_Live, "double init not Already_Live")
	testing.expect(t, deinit(&tracker) == .Ok, "deinit failed")
	testing.expect(t, deinit(&tracker) == .Ok, "second deinit not idempotent")
	// Reuse after teardown with the same storage.
	testing.expect(t, init(&tracker, Config{44100, 1024, 256}, storage) == .Ok, "reinit after deinit failed")
	testing.expect(t, deinit(&tracker) == .Ok, "final deinit failed")
}

@(test)
required_and_multihop :: proc(t: ^testing.T) {
	tracker, storage := tracker_with(t, 1024, 256)
	defer free_storage(storage)
	defer deinit(&tracker)
	zeros := make([]f32, 4096)
	defer delete(zeros)
	out := make([]Frame, 64)
	defer delete(out)

	n0, _ := required(&tracker, 0)
	testing.expect(t, n0 == 0, "required(0) != 0")
	n1, _ := required(&tracker, 1023)
	testing.expect(t, n1 == 0, "required(1023) != 0 before window")
	n2, _ := required(&tracker, 1024)
	testing.expect(t, n2 == 1, "required(1024) != 1")
	n3, _ := required(&tracker, 1792)
	testing.expect(t, n3 == 4, "required(1792) != 4 multi-hop")
	neg, nst := required(&tracker, -1)
	testing.expect(t, neg == 0 && nst == .Bad_Length, "required(-1) not Bad_Length")

	// Countdown progression, including the exact wrap point.
	w, st := push(&tracker, zeros[:1023], out)
	testing.expect(t, st == .Ok && w == 0, "push 1023 wrong")
	snap, _ := snapshot(&tracker)
	testing.expect(t, snap.total == 1023 && snap.cursor == 1023 && snap.filled == 1023 && snap.remaining == 1 && snap.emitted == 0, "state at 1023 wrong")
	w, st = push(&tracker, zeros[:1], out)
	testing.expect(t, st == .Ok && w == 1 && out[0].start == 0 && out[0].hz == 0, "first frame wrong")
	snap, _ = snapshot(&tracker)
	testing.expect(t, snap.total == 1024 && snap.cursor == 0 && snap.filled == 1024 && snap.remaining == 256 && snap.emitted == 1, "state at 1024 wrong")

	// 13 more frames, 4 in a single push.
	if rst := reset(&tracker); rst != .Ok {
		testing.expect(t, false, "reset failed")
	}
	w, st = push(&tracker, zeros[:1792], out)
	testing.expect(t, st == .Ok && w == 4, "multi-hop push wrong")
	for i in 0 ..< 4 {
		testing.expect(t, out[i].start == u64(256 * i) && out[i].hz == 0, "multi-hop start/hz wrong")
	}
	// Empty push succeeds and emits nothing.
	w, st = push(&tracker, zeros[:0], out[:0])
	testing.expect(t, st == .Ok && w == 0, "empty push failed")
}

@(test)
countdown_invariant :: proc(t: ^testing.T) {
	for hop in ([3]int{1, 256, 1024}) {
		tracker, storage := tracker_with(t, 1024, hop)
		zeros := make([]f32, 3000)
		out := make([]Frame, 3000)
		ok_all := true
		for n in ([7]int{1, 17, 255, 256, 300, 1023, 1024}) {
			if _, st := push(&tracker, zeros[:n], out); st != .Ok {
				ok_all = false
			}
			snap, _ := snapshot(&tracker)
			// total + remaining == W + emitted*hop (also while filling).
			if snap.total + u64(snap.remaining) != 1024 + snap.emitted * u64(hop) {
				ok_all = false
			}
			if snap.cursor != int(snap.total % 1024) {
				ok_all = false
			}
			exp_filled := min(int(snap.total), 1024)
			if snap.filled != exp_filled {
				ok_all = false
			}
		}
		testing.expect(t, ok_all, "countdown invariant broken")
		deinit(&tracker)
		free_storage(storage)
		delete(zeros)
		delete(out)
	}
	// H = 1: every sample after the first window completes a frame.
	tracker, storage := tracker_with(t, 1024, 1)
	defer free_storage(storage)
	defer deinit(&tracker)
	zeros := make([]f32, 1030)
	defer delete(zeros)
	out := make([]Frame, 16)
	defer delete(out)
	w, st := push(&tracker, zeros, out)
	testing.expect(t, st == .Ok && w == 7, "hop=1 frame count wrong")
	for i in 0 ..< 7 {
		testing.expect(t, out[i].start == u64(i), "hop=1 start wrong")
	}
}

@(test)
chunking_invariance_and_oracle :: proc(t: ^testing.T) {
	samples := chirp_samples(8192)
	defer delete(samples)
	window, hop := 1024, 256

	tracker, storage := tracker_with(t, window, hop)
	defer free_storage(storage)
	defer deinit(&tracker)
	all_out := make([]Frame, 128)
	defer delete(all_out)

	// Whole push.
	w_whole := 0
	{
		need, _ := required(&tracker, len(samples))
		w, st := push(&tracker, samples, all_out[:need])
		testing.expect(t, st == .Ok && w == need, "whole push failed")
		w_whole = w
	}
	whole := make([]Frame, w_whole)
	copy(whole, all_out[:w_whole])
	defer delete(whole)
	testing.expect(t, w_whole == 29, "expected 29 frames for 8192 samples W=1024 H=256")

	// Independent chronological compute oracle on a fresh tracker.
	oracle_tracker, oracle_storage := tracker_with(t, window, hop)
	defer free_storage(oracle_storage)
	defer deinit(&oracle_tracker)
	oracle_ok := true
	for k in 0 ..< w_whole {
		start := k * hop
		est, st := compute(&oracle_tracker, samples[start:start+window])
		if st != .Ok || est.hz != whole[k].hz || est.confidence != whole[k].confidence {
			oracle_ok = false
		}
	}
	testing.expect(t, oracle_ok, "push frames differ from chronological compute oracle")
	// At least some voiced frames must be nonzero for this check to bite.
	voiced := 0
	for f in whole {
		if f.hz != 0 {
			voiced += 1
		}
	}
	testing.expect(t, voiced >= 20, "chirp produced too few voiced frames; oracle comparison is weak")

	// Partitions must reproduce the whole-push frames exactly.
	for mode in 1 ..< 4 {
		reset(&tracker)
		got := make([]Frame, 128)
		written := 0
		pos := 0
		cycle := [6]int{0, 300, 1, 17, 1024, 255}
		ci := 0
		failed := false
		for pos < len(samples) {
			n := 0
			if mode == 1 {
				n = min(300, len(samples) - pos)
			} else if mode == 2 {
				n = 1
			} else {
				n = cycle[ci % 6]
				ci += 1
			}
			if n > len(samples) - pos {
				n = len(samples) - pos
			}
			need, rst := required(&tracker, n)
			if rst != .Ok {
				failed = true
				break
			}
			w, wst := push(&tracker, samples[pos:pos+n], got[written:written+need])
			if wst != .Ok || w != need {
				failed = true
				break
			}
			written += w
			pos += n
		}
		testing.expect(t, !failed && written == w_whole && frames_eq(got[:written], whole), "partition frames differ from whole push")
		delete(got)
	}
}

@(test)
errors_leave_state_untouched :: proc(t: ^testing.T) {
	tracker, storage := tracker_with(t, 1024, 256)
	defer free_storage(storage)
	defer deinit(&tracker)
	samples := sine_samples(4096, 220)
	defer delete(samples)
	out := make([]Frame, 16)
	defer delete(out)
	canary := Frame{start = 999999, hz = -12345.5, confidence = 777}
	for i in 0 ..< len(out) {
		out[i] = canary
	}
	// Short output: 1792 samples need 4 slots, allow 3.
	before, _ := snapshot(&tracker)
	need, _ := required(&tracker, 1792)
	testing.expect(t, need == 4, "setup: required(1792) != 4")
	w, st := push(&tracker, samples[:1792], out[:3])
	after, _ := snapshot(&tracker)
	testing.expect(t, w == 0 && st == .Short_Output && snap_eq(before, after) && out[0] == canary, "short output mutated state/output")
	// Late nonfinite sample.
	bad := make([]f32, 2000)
	copy(bad, samples[:2000])
	bad[1999] = nan_f32()
	defer delete(bad)
	w, st = push(&tracker, bad, out)
	after, _ = snapshot(&tracker)
	testing.expect(t, w == 0 && st == .Nonfinite && snap_eq(before, after) && out[0] == canary, "late NaN mutated state/output")
	// Inf sample as well.
	bad[1999] = inf_f32()
	w, st = push(&tracker, bad, out)
	testing.expect(t, w == 0 && st == .Nonfinite, "inf push not Nonfinite")
	// Retry with clean input succeeds.
	bad[1999] = 0
	w, st = push(&tracker, bad, out)
	testing.expect(t, st == .Ok && w == 4, "retry after Nonfinite failed")
	// Compute failures return zero estimate and leave stream untouched.
	before, _ = snapshot(&tracker)
	est, cst := compute(&tracker, samples[:100])
	testing.expect(t, cst == .Short_Input && est.hz == 0 && est.confidence == 0, "short compute wrong")
	est, cst = compute(&tracker, bad[:1024])
	after, _ = snapshot(&tracker)
	testing.expect(t, cst == .Ok && snap_stream_eq(before, after), "compute disturbed stream state")
	bad[10] = nan_f32()
	est, cst = compute(&tracker, bad)
	after, _ = snapshot(&tracker)
	testing.expect(t, cst == .Nonfinite && est.hz == 0 && snap_stream_eq(before, after), "NaN compute wrong/mutated")
	// Nonfinite only in the ignored suffix: Ok.
	suffix := make([]f32, 2048)
	copy(suffix, samples[:2048])
	suffix[2000] = nan_f32()
	suffix[1024] = inf_f32()
	defer delete(suffix)
	_, cst = compute(&tracker, suffix)
	testing.expect(t, cst == .Ok, "compute suffix nonfinite must be ignored")
	// Overlapping input: the ring itself.
	w, st = push(&tracker, tracker.ring, out)
	testing.expect(t, w == 0 && st == .Overlapping, "ring-as-input not Overlapping")
	r, rst := required(&tracker, 4)
	testing.expect(t, rst == .Ok && r >= 0, "tracker broken after overlap rejection")
}

@(test)
max_total_and_malformed :: proc(t: ^testing.T) {
	tracker, storage := tracker_with(t, 1024, 256)
	defer free_storage(storage)
	defer deinit(&tracker)
	tracker.total = max(u64)
	zeros := make([]f32, 4)
	defer delete(zeros)
	out := make([]Frame, 4)
	defer delete(out)
	w, st := push(&tracker, zeros[:0], out[:0])
	testing.expect(t, st == .Ok && w == 0, "empty push at max total must succeed")
	w, st = push(&tracker, zeros, out)
	testing.expect(t, w == 0 && st == .Overflow, "push past max total not Overflow")
	n, rst := required(&tracker, 1)
	testing.expect(t, n == 0 && rst == .Overflow, "required past max not Overflow")
	n, rst = required(&tracker, 0)
	testing.expect(t, n == 0 && rst == .Ok, "required(0) at max not Ok")
	// Forged malformed slices.
	reset(&tracker)
	bad_in := transmute([]f32)Slice_Hdr{nil, 4}
	w, st = push(&tracker, bad_in, out)
	testing.expect(t, w == 0 && st == .Bad_Length, "malformed input not Bad_Length")
	_, cst := compute(&tracker, bad_in)
	testing.expect(t, cst == .Bad_Length, "malformed compute input not Bad_Length")
}

@(test)
compute_shares_dynamic_not_stream :: proc(t: ^testing.T) {
	tracker, storage := tracker_with(t, 1024, 256)
	defer free_storage(storage)
	defer deinit(&tracker)
	samples := sine_samples(1024, 220)
	defer delete(samples)
	first, st := compute(&tracker, samples)
	testing.expect(t, st == .Ok && first.hz > 0 && first.confidence == 1, "first compute wrong")
	second, _ := compute(&tracker, samples)
	testing.expect(t, second.hz == first.hz && second.confidence == 2, "compute did not advance dynamic confidence")
	snap, _ := snapshot(&tracker)
	testing.expect(t, snap.total == 0 && snap.emitted == 0 && snap.remaining == 1024 && snap.confidence == 2, "compute disturbed stream positioning")
	// Silence compute returns 0 with held confidence-? (prev held, decremented).
	z := make([]f32, 1024)
	defer delete(z)
	third, _ := compute(&tracker, z)
	testing.expect(t, third.hz == first.hz && third.confidence == 1, "silence hold after compute wrong")
}

dyn_tracker :: proc(prev: f64, has: bool, conf: i32) -> Tracker {
	return Tracker{prev_pitch = prev, has_prev = has, confidence = conf}
}

@(test)
dynamic_branches :: proc(t: ^testing.T) {
	// Acquisition from absent.
	tr := dyn_tracker(-1, false, -1)
	est := apply_dynamic(&tr, 100)
	testing.expect(t, est.hz == 100 && est.confidence == 1 && tr.has_prev && tr.prev_pitch == 100, "dynamic acquire wrong")
	// Close match increments, saturating at 5.
	est = apply_dynamic(&tr, 110)
	testing.expect(t, est.hz == 110 && est.confidence == 2, "dynamic close wrong")
	tr.confidence = 5
	est = apply_dynamic(&tr, 111)
	testing.expect(t, est.hz == 111 && est.confidence == 5, "dynamic confidence saturation wrong")
	// Truncation boundary: |100-125.9| truncates to 25, 25/125.9 < 0.2f32
	// even though the untruncated ratio 25.9/125.9 >= 0.2. Must be close.
	tr = dyn_tracker(100, true, 1)
	est = apply_dynamic(&tr, 125.9)
	testing.expect(t, est.hz == 125.9 && est.confidence == 2 && tr.prev_pitch == 125.9, "dynamic trunc boundary wrong")
	// Octave correction 2p at confidence >= 3, confidence retained.
	tr = dyn_tracker(200, true, 3)
	est = apply_dynamic(&tr, 100)
	testing.expect(t, est.hz == 200 && est.confidence == 3 && tr.prev_pitch == 200, "dynamic 2p octave wrong")
	// Octave correction p/2 at confidence >= 3.
	tr = dyn_tracker(50, true, 5)
	est = apply_dynamic(&tr, 100)
	testing.expect(t, est.hz == 50 && est.confidence == 5 && tr.prev_pitch == 50, "dynamic p/2 octave wrong")
	// Octave correction gated below confidence 3: hold and decrement.
	tr = dyn_tracker(200, true, 2)
	est = apply_dynamic(&tr, 100)
	testing.expect(t, est.hz == 200 && est.confidence == 1, "dynamic octave gate wrong")
	// Mismatch decrement to 0 returns zero hz despite held prev.
	tr = dyn_tracker(200, true, 1)
	est = apply_dynamic(&tr, 100)
	testing.expect(t, est.hz == 0 && est.confidence == 0 && tr.has_prev && tr.prev_pitch == 200, "dynamic decrement-to-0 wrong")
	// With confidence 0 and a non-close pitch, reacquire at 1.
	est = apply_dynamic(&tr, 100)
	testing.expect(t, est.hz == 100 && est.confidence == 1 && tr.prev_pitch == 100, "dynamic reacquire wrong")
	// Silence holds while confidence positive...
	tr = dyn_tracker(200, true, 2)
	est = apply_dynamic(&tr, 0)
	testing.expect(t, est.hz == 200 && est.confidence == 1, "dynamic silence hold wrong")
	est = apply_dynamic(&tr, 0)
	testing.expect(t, est.hz == 0 && est.confidence == 0 && tr.has_prev, "dynamic silence decrement-to-0 wrong")
	// ...and the next silence at confidence 0 clears prev.
	est = apply_dynamic(&tr, 0)
	testing.expect(t, est.hz == 0 && est.confidence == 0 && !tr.has_prev, "dynamic silence clear wrong")
	// Silence with no previous leaves confidence at -1.
	tr = dyn_tracker(-1, false, -1)
	est = apply_dynamic(&tr, 0)
	testing.expect(t, est.hz == 0 && est.confidence == -1 && !tr.has_prev, "dynamic fresh silence wrong")
	// Extreme saturation: huge negative difference saturates to i32 min,
	// widened abs is 2147483648, ratio vs 1e30 is tiny, so close match.
	tr = dyn_tracker(10, true, 4)
	est = apply_dynamic(&tr, 1e30)
	testing.expect(t, est.hz == 1e30 && est.confidence == 5, "dynamic extreme saturation close wrong")
}

@(test)
arithmetic_saturation :: proc(t: ^testing.T) {
	testing.expect(t, saturate_i32(1e30) == max(i32), "saturate +huge wrong")
	testing.expect(t, saturate_i32(-1e30) == min(i32), "saturate -huge wrong")
	testing.expect(t, saturate_i32(14.7) == 14, "saturate trunc wrong")
	testing.expect(t, saturate_i32(-14.7) == -14, "saturate neg trunc wrong")
	nan64 := transmute(f64)u64(0x7ff8000000000000)
	testing.expect(t, saturate_i32(nan64) == 0, "saturate NaN wrong")
	testing.expect(t, abs_trunc_f64(-1e30) == 2147483648.0, "abs_trunc min wrong")
	testing.expect(t, abs_trunc_f64(1e30) == 2147483647.0, "abs_trunc max wrong")
	testing.expect(t, abs_trunc_f64(-25.9) == 25.0, "abs_trunc trunc wrong")
	testing.expect(t, is_finite_f32(0) && is_finite_f32(max(f32)) && !is_finite_f32(nan_f32()) && !is_finite_f32(inf_f32()) && !is_finite_f32(inf_f32_neg()), "finite check wrong")
}

inf_f32_neg :: proc() -> f32 {
	return transmute(f32)u32(0xff800000)
}

@(test)
extremes_and_signals :: proc(t: ^testing.T) {
	// DC constant: no extrema, raw zero, fresh silence estimate.
	tracker, storage := tracker_with(t, 1024, 256)
	defer free_storage(storage)
	defer deinit(&tracker)
	dc := make([]f32, 1024)
	defer delete(dc)
	for i in 0 ..< len(dc) {
		dc[i] = 0.1
	}
	est, st := compute(&tracker, dc)
	testing.expect(t, st == .Ok && est.hz == 0 && est.confidence == -1, "DC compute wrong")

	// Dropout: voiced computes build confidence, silence holds then decays to 0.
	sine := sine_samples(1024, 220)
	defer delete(sine)
	reset(&tracker)
	e1, _ := compute(&tracker, sine)
	e2, _ := compute(&tracker, sine)
	testing.expect(t, e1.hz > 0 && e2.hz == e1.hz && e2.confidence == 2, "voiced confidence build wrong")
	z := make([]f32, 1024)
	defer delete(z)
	h1, _ := compute(&tracker, z)
	testing.expect(t, h1.hz == e1.hz && h1.confidence == 1, "dropout hold wrong")
	h2, _ := compute(&tracker, z)
	testing.expect(t, h2.hz == 0 && h2.confidence == 0, "dropout decay-to-0 wrong")
	h3, _ := compute(&tracker, z)
	testing.expect(t, h3.hz == 0 && h3.confidence == 0, "dropout cleared wrong")

	// Very large finite samples and very small finite samples: Ok, finite hz.
	big := make([]f32, 1024)
	defer delete(big)
	for i in 0 ..< len(big) {
		big[i] = sine[i] * 1e30
	}
	reset(&tracker)
	eb, stb := compute(&tracker, big)
	testing.expect(t, stb == .Ok && is_finite_f64(eb.hz) && eb.hz >= 0, "huge samples wrong")
	small := make([]f32, 1024)
	defer delete(small)
	for i in 0 ..< len(small) {
		small[i] = sine[i] * 1e-30
	}
	reset(&tracker)
	es, sts := compute(&tracker, small)
	testing.expect(t, sts == .Ok && is_finite_f64(es.hz) && es.hz >= 0, "tiny samples wrong")

	// Extreme finite sample rate: delta saturates; sliding scoring keeps
	// this O(W) per level instead of O(W * delta).
	tracker2, storage2 := tracker_with(t, 1024, 256, transmute(f32)u32(0x7f7fffff))
	defer free_storage(storage2)
	defer deinit(&tracker2)
	eh, sth := compute(&tracker2, sine)
	testing.expect(t, sth == .Ok && is_finite_f64(eh.hz) && eh.hz >= 0, "max rate compute wrong/hung")
	// Tiny positive rate: delta truncates to 0.
	tracker3, storage3 := tracker_with(t, 1024, 256, 1e-30)
	defer free_storage(storage3)
	defer deinit(&tracker3)
	el, stl := compute(&tracker3, sine)
	testing.expect(t, stl == .Ok && is_finite_f64(el.hz) && el.hz >= 0, "tiny rate compute wrong")
}

@(test)
reset_mid_hop :: proc(t: ^testing.T) {
	tracker, storage := tracker_with(t, 1024, 256)
	defer free_storage(storage)
	defer deinit(&tracker)
	sine := sine_samples(4096, 220)
	defer delete(sine)
	out := make([]Frame, 16)
	defer delete(out)
	w, st := push(&tracker, sine[:1500], out)
	testing.expect(t, st == .Ok && w == 2, "setup push wrong")
	testing.expect(t, reset(&tracker) == .Ok, "reset failed")
	snap, _ := snapshot(&tracker)
	testing.expect(t, snap.total == 0 && snap.cursor == 0 && snap.filled == 0 && snap.remaining == 1024 && snap.emitted == 0 && snap.confidence == -1, "reset state wrong")
	// Fresh oracle first frame.
	fresh, fstorage := tracker_with(t, 1024, 256)
	defer free_storage(fstorage)
	defer deinit(&fresh)
	fout := make([]Frame, 4)
	defer delete(fout)
	fw, fst := push(&fresh, sine[:1024], fout)
	testing.expect(t, fst == .Ok && fw == 1, "fresh push wrong")
	w, st = push(&tracker, sine[:1024], out)
	testing.expect(t, st == .Ok && w == 1 && frame_eq(out[0], fout[0]), "reset did not reproduce fresh first frame")
}

// ---------------------------------------------------------------- no alloc

Pitch_Counter :: struct {
	calls: [mem.Allocator_Mode]u64,
	bytes: u64,
}

pitch_counting_proc :: proc(
	allocator_data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	c := (^Pitch_Counter)(allocator_data)
	intrinsics.atomic_add_explicit(&c.calls[mode], 1, .Relaxed)
	intrinsics.atomic_add_explicit(&c.bytes, u64(max(size, 0)), .Relaxed)
	return nil, .Out_Of_Memory
}

pitch_count_total :: proc(c: ^Pitch_Counter) -> u64 {
	total := u64(0)
	for m in mem.Allocator_Mode {
		total += intrinsics.atomic_load_explicit(&c.calls[m], .Relaxed)
	}
	return total
}

@(test)
no_allocation_repeated :: proc(t: ^testing.T) {
	tracker, storage := tracker_with(t, 1024, 256)
	defer free_storage(storage)
	defer deinit(&tracker)
	sine := sine_samples(2048, 220)
	defer delete(sine)
	z := make([]f32, 2048)
	defer delete(z)
	out := make([]Frame, 64)
	defer delete(out)

	// Positive control: the counter observes allocations when they happen.
	control: Pitch_Counter
	{
		old_a := context.allocator
		old_t := context.temp_allocator
		context.allocator = mem.Allocator{procedure = pitch_counting_proc, data = &control}
		context.temp_allocator = mem.Allocator{procedure = pitch_counting_proc, data = &control}
		b, _ := make([]byte, 32)
		_ = b
		context.allocator = old_a
		context.temp_allocator = old_t
	}
	testing.expect(t, pitch_count_total(&control) >= 1, "counting allocator positive control failed")

	counter: Pitch_Counter
	measured_ok := true
	{
		old_a := context.allocator
		old_t := context.temp_allocator
		context.allocator = mem.Allocator{procedure = pitch_counting_proc, data = &counter}
		context.temp_allocator = mem.Allocator{procedure = pitch_counting_proc, data = &counter}
		for _ in 0 ..< 50 {
			if _, st := compute(&tracker, sine[:1024]); st != .Ok { measured_ok = false }
			if _, st := compute(&tracker, z[:1024]); st != .Ok { measured_ok = false }
			if _, st := push(&tracker, sine, out); st != .Ok { measured_ok = false }
			if _, st := push(&tracker, z, out); st != .Ok { measured_ok = false }
			if st := reset(&tracker); st != .Ok { measured_ok = false }
			if _, st := snapshot(&tracker); st != .Ok { measured_ok = false }
			if _, st := required(&tracker, 300); st != .Ok { measured_ok = false }
		}
		if st := deinit(&tracker); st != .Ok { measured_ok = false }
		context.allocator = old_a
		context.temp_allocator = old_t
	}
	testing.expect(t, measured_ok, "measured calls failed under counting allocator")
	testing.expect(t, pitch_count_total(&counter) == 0, "production calls allocated")
}

// ---------------------------------------------------------------- fixture parity

fixture_xorshift32 :: proc(state: ^u32) -> u32 {
	x := state^
	x ~= x << 13
	x ~= x >> 17
	x ~= x << 5
	state^ = x
	return x
}

fixture_parabolic :: proc(p: f64) -> f64 {
	x := 2.0 * p - 1.0
	return 4.0 * x * (1.0 - math.abs(x))
}

// Exact replica of the pinned Rust `pitch_stimulus` (tests/common/stimulus.rs):
// 11025 samples, seed 0x9e3779b9, chirp 220 -> 330 Hz at 44100 Hz.
pitch_stimulus :: proc() -> []f32 {
	out := make([]f32, 11025)
	phase := 0.0
	state: u32 = 0x9e3779b9
	for n in 0 ..< 11025 {
		frequency := 220.0 + 110.0 * (f64(n) / 11025.0)
		q := 2.0 * phase
		if q >= 1.0 {
			q -= 1.0
		}
		noise := f64(fixture_xorshift32(&state)) / 4294967296.0 * 2.0 - 1.0
		out[n] = f32(0.3 * fixture_parabolic(phase) + 0.15 * fixture_parabolic(q) + 0.05 * noise)
		phase += frequency / 44100.0
		if phase >= 1.0 {
			phase -= 1.0
		}
	}
	return out
}

fixture_fnv :: proc(samples: []f32) -> u64 {
	hash: u64 = 0xcbf29ce484222325
	for sample in samples {
		bits := transmute(u32)sample
		for shift in 0 ..< 4 {
			byte := u64(u8(bits >> uint(8 * shift)))
			hash = (hash ~ byte) * 0x100000001b3
		}
	}
	return hash
}

fixture_hz_close :: proc(got, exp: f64) -> bool {
	if exp == 0 {
		return got == 0
	}
	if got == 0 {
		return false
	}
	diff := got - exp
	if diff < 0 {
		diff = -diff
	}
	scale := exp
	if scale < 0 {
		scale = -scale
	}
	return diff / scale <= 1e-9
}

// Pinned DYWA fixture pitches (tests/fixtures/dywa/pitches.txt, pin fd3d57a2...).
fixture_expected_1024 := [10]f64{225.93659942363112, 235.72383073496658, 246.79294016358159, 255.20833333333331, 266.73387096774189, 276.03092783505156, 286.58256880733944, 297.21988205560234, 306.84190181677616, 316.5829145728643}
fixture_expected_2048 := [5]f64{230.38422649140549, 250.98219203231136, 271.45620823074216, 291.4270405429541, 312.01035375323556}

@(test)
fixture_parity :: proc(t: ^testing.T) {
	samples := pitch_stimulus()
	defer delete(samples)
	testing.expect(t, len(samples) == 11025, "fixture stimulus length wrong")
	testing.expect(t, fixture_fnv(samples) == 0x4ed50bb4be37bb1a, "fixture stimulus FNV mismatch")

	windows := [2]int{1024, 2048}
	for wi in 0 ..< 2 {
		window := windows[wi]
		exp_count := 10 if window == 1024 else 5
		exp_hz := fixture_expected_1024[:] if window == 1024 else fixture_expected_2048[:]
		tracker, storage := tracker_with(t, window, window)

		// Sequential compute over non-overlapping windows.
		compute_ok := true
		for k in 0 ..< exp_count {
			start := k * window
			est, st := compute(&tracker, samples[start:start+window])
			if st != .Ok || !fixture_hz_close(est.hz, exp_hz[k]) {
				compute_ok = false
			}
		}
		testing.expect(t, compute_ok, "fixture compute parity failed")

		// Reset reproduces the first expected pitch exactly (within tolerance).
		reset(&tracker)
		first, fst := compute(&tracker, samples[:window])
		testing.expect(t, fst == .Ok && fixture_hz_close(first.hz, exp_hz[0]), "fixture reset first frame wrong")

		out := make([]Frame, exp_count + 2)
		// Whole-stream push (hop == window).
		reset(&tracker)
		w, wst := push(&tracker, samples, out)
		whole_ok := wst == .Ok && w == exp_count
		for i in 0 ..< w {
			if out[i].start != u64(i * window) || !fixture_hz_close(out[i].hz, exp_hz[i]) {
				whole_ok = false
			}
		}
		testing.expect(t, whole_ok, "fixture whole-push parity failed")

		// Partitions: 300-sample, single-sample, mixed (incl. empty blocks).
		for part in 0 ..< 3 {
			reset(&tracker)
			pos := 0
			idx := 0
			part_ok := true
			cycle := [6]int{0, 300, 1, 17, 1024, 255}
			ci := 0
			for pos < len(samples) {
				n := 300
				if part == 1 {
					n = 1
				} else if part == 2 {
					n = cycle[ci % len(cycle)]
					ci += 1
				}
				if n > len(samples) - pos {
					n = len(samples) - pos
				}
				need, rst := required(&tracker, n)
				if rst != .Ok || need > len(out) {
					part_ok = false
					break
				}
				w2, pst := push(&tracker, samples[pos:pos+n], out[:max(need, 1)])
				if pst != .Ok || w2 != need {
					part_ok = false
					break
				}
				for i in 0 ..< w2 {
					if idx >= exp_count || out[i].start != u64(idx * window) || !fixture_hz_close(out[i].hz, exp_hz[idx]) {
						part_ok = false
					}
					idx += 1
				}
				pos += n
			}
			testing.expect(t, part_ok && idx == exp_count, "fixture partition parity failed")
		}
		delete(out)
		deinit(&tracker)
		free_storage(storage)
	}
}

@(test)
nondivisor_hop_oracle :: proc(t: ^testing.T) {
	samples := chirp_samples(8192)
	defer delete(samples)

	// H=1: every sample after the first window completes a frame; compare
	// whole push against chronological compute across multiple ring wraps.
	{
		hop := 1
		window := 1024
		n := 3072
		tracker, storage := tracker_with(t, window, hop)
		out := make([]Frame, 4096)
		need, _ := required(&tracker, n)
		w, st := push(&tracker, samples[:n], out[:need])
		testing.expect(t, st == .Ok && w == need && w == 2049, "hop=1 whole push count wrong")
		oracle, ostorage := tracker_with(t, window, hop)
		oracle_ok := st == .Ok
		voiced := 0
		for k in 0 ..< w {
			start := k * hop
			est, cst := compute(&oracle, samples[start:start+window])
			if cst != .Ok || out[k].start != u64(start) || est.hz != out[k].hz || est.confidence != out[k].confidence {
				oracle_ok = false
			}
			if out[k].hz != 0 {
				voiced += 1
			}
		}
		testing.expect(t, oracle_ok, "hop=1 push differs from compute oracle")
		testing.expect(t, voiced >= 100, "hop=1 oracle too few voiced frames")
		deinit(&oracle)
		free_storage(ostorage)
		delete(out)
		deinit(&tracker)
		free_storage(storage)
	}

	// Non-divisor hops H=300 and H=173 with W=1024 across ring wraps.
	for hop in ([2]int{300, 173}) {
		window := 1024
		tracker, storage := tracker_with(t, window, hop)
		out := make([]Frame, 128)
		need, _ := required(&tracker, 8192)
		w, st := push(&tracker, samples, out[:need])
		exp_frames := (8192 - window) / hop + 1
		testing.expect(t, st == .Ok && w == exp_frames, "nondivisor whole push count wrong")
		oracle, ostorage := tracker_with(t, window, hop)
		oracle_ok := st == .Ok
		for k in 0 ..< w {
			start := k * hop
			est, cst := compute(&oracle, samples[start:start+window])
			if cst != .Ok || out[k].start != u64(start) || est.hz != out[k].hz || est.confidence != out[k].confidence {
				oracle_ok = false
			}
		}
		testing.expect(t, oracle_ok, "nondivisor hop push differs from compute oracle")
		// Chunked push (300-sample blocks) must reproduce whole push exactly.
		reset(&tracker)
		chunked_ok := true
		idx := 0
		pos := 0
		chunk_out := make([]Frame, 16)
		for pos < len(samples) {
			n := min(300, len(samples) - pos)
			cneed, rst := required(&tracker, n)
			if rst != .Ok {
				chunked_ok = false
				break
			}
			cw, pst := push(&tracker, samples[pos:pos+n], chunk_out[:max(cneed, 1)])
			if pst != .Ok || cw != cneed {
				chunked_ok = false
				break
			}
			for i in 0 ..< cw {
				if idx >= w || !frame_eq(chunk_out[i], out[idx]) {
					chunked_ok = false
				}
				idx += 1
			}
			pos += n
		}
		testing.expect(t, chunked_ok && idx == w, "nondivisor chunked push differs from whole push")
		delete(chunk_out)
		deinit(&oracle)
		free_storage(ostorage)
		delete(out)
		deinit(&tracker)
		free_storage(storage)
	}
}

@(test)
near_max_total_frame_completion :: proc(t: ^testing.T) {
	tracker, storage := tracker_with(t, 1024, 256)
	defer free_storage(storage)
	defer deinit(&tracker)
	zeros := make([]f32, 1024)
	defer delete(zeros)
	out := make([]Frame, 4)
	defer delete(out)
	// Fill the ring, then place the stream just before a frame boundary
	// near max(u64): boundaries are at totals 1024 + k*256; the last one
	// <= max(u64) is max(u64)-255, so start at max(u64)-256 with remaining=1.
	w, st := push(&tracker, zeros, out)
	testing.expect(t, st == .Ok && w == 1, "setup fill push wrong")
	tracker.total = max(u64) - 256
	tracker.cursor = int(tracker.total % 1024)
	tracker.remaining = 1
	tracker.filled = 1024
	need, rst := required(&tracker, 1)
	testing.expect(t, rst == .Ok && need == 1, "required near max wrong")
	one := make([]f32, 1)
	defer delete(one)
	w, st = push(&tracker, one, out)
	snap, _ := snapshot(&tracker)
	testing.expect(t, st == .Ok && w == 1, "frame completion near max failed")
	testing.expect(t, out[0].start == (max(u64) - 255) - 1024 && out[0].hz == 0, "near-max frame start/hz wrong")
	testing.expect(t, snap.total == max(u64) - 255 && snap.emitted == 2, "near-max snapshot wrong")
}
