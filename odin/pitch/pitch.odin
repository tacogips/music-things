package pitch

// Streaming DYWA pitch tracker, ported from dywapitchtrack 0.1.0.1 (see
// design.md for the numerical contract and traceability to the pinned
// Rust reference fd3d57a20411a9884e01310d8dfc867d1c63ee2f).
//
// Copyright (c) 2010 Antoine Schmitt
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in
// all copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
// THE SOFTWARE.
//
// Source: dywapitchtrack-0.1.0.1/cbits/dywapitchtrack.c.
//
// Ownership: the caller allocates all storage (28*window payload bytes in
// five disjoint slices), owns the Tracker value and every input/output
// slice, and releases storage only after deinit. The tracker exclusively
// borrows its storage from successful init through deinit, must not be
// copied while live or called concurrently, and never allocates. Inputs
// and outputs are borrowed only for one call and must be disjoint from
// the tracker and storage. See design.md.

Config :: struct {
	sample_rate: f32,
	window:      int,
	hop:         int,
}

// Five disjoint slices, each at least Config.window elements. Only the
// first window elements of each slice are used.
Storage :: struct {
	ring:      []f32,
	sam:       []f64,
	distances: []i64,
	mins:      []i32,
	maxs:      []i32,
}

Status :: enum u8 {
	Ok,
	Not_Power_Of_Two,
	Window_Range,
	Bad_Hop,
	Bad_Rate,
	Overflow,
	Short_Storage,
	Inactive,
	Already_Live,
	Bad_Length,
	Short_Input,
	Short_Output,
	Nonfinite,
	Overlapping,
}

Estimate :: struct {
	hz:         f64,
	confidence: i32,
}

Frame :: struct {
	start:      u64,
	hz:         f64,
	confidence: i32,
}

State :: struct {
	total:      u64,
	cursor:     int,
	filled:     int,
	remaining:  int,
	emitted:    u64,
	confidence: i32,
}

Tracker :: struct {
	live:       bool,
	sample_rate: f64,
	window:     int,
	hop:        int,
	ring:       []f32,
	sam:        []f64,
	distances:  []i64,
	mins:       []i32,
	maxs:       []i32,
	total:      u64,
	cursor:     int,
	filled:     int,
	remaining:  int,
	emitted:    u64,
	prev_pitch: f64,
	has_prev:   bool,
	confidence: i32,
}

@(private = "package")
is_finite_f64 :: proc "contextless" (x: f64) -> bool {
	return x == x && x - x == 0
}

@(private = "package")
is_finite_f32 :: proc "contextless" (x: f32) -> bool {
	return is_finite_f64(f64(x))
}

@(private = "file")
abs_f64 :: proc "contextless" (x: f64) -> f64 {
	return x if x >= 0 else -x
}

// Saturating f64 -> i32 conversion (Rust `as` semantics). The cast itself
// is only reached with in-range values; Odin float-to-int casts of
// out-of-range values are undefined.
@(private = "package")
saturate_i32 :: proc "contextless" (x: f64) -> i32 {
	if x != x {
		return 0
	}
	if x >= f64(max(i32)) {
		return max(i32)
	}
	if x <= f64(min(i32)) {
		return min(i32)
	}
	return i32(x)
}

// Like Rust `(v as i32).abs() as f64`, hardened: saturate first, widen to
// i64 before abs so i32 minimum cannot overflow.
@(private = "package")
abs_trunc_f64 :: proc "contextless" (v: f64) -> f64 {
	t := i64(saturate_i32(v))
	if t < 0 {
		t = -t
	}
	return f64(t)
}

@(private = "file")
byte_range :: proc "contextless" (ptr: rawptr, length: int, elem: int) -> (uintptr, uintptr, bool) {
	if length == 0 || ptr == nil {
		return 0, 0, true
	}
	if length < 0 || elem <= 0 {
		return 0, 0, false
	}
	if length > max(int) / elem {
		return 0, 0, false
	}
	start := uintptr(ptr)
	span := uintptr(length) * uintptr(elem)
	if span / uintptr(elem) != uintptr(length) || start + span < start {
		return 0, 0, false
	}
	return start, start + span, true
}

@(private = "file")
ranges_overlap :: proc "contextless" (a0, a1, b0, b1: uintptr) -> bool {
	return a0 < b1 && b0 < a1
}

// True when the two addressed byte ranges overlap (or either range is
// malformed). Empty ranges never overlap.
@(private = "file")
slice_range_overlaps :: proc "contextless" (
	a: rawptr, a_len: int, a_elem: int,
	b: rawptr, b_len: int, b_elem: int,
) -> bool {
	a0, a1, a_ok := byte_range(a, a_len, a_elem)
	b0, b1, b_ok := byte_range(b, b_len, b_elem)
	if !a_ok || !b_ok {
		return true
	}
	if a_len == 0 || b_len == 0 {
		return false
	}
	return ranges_overlap(a0, a1, b0, b1)
}

@(private = "file")
tracker_range_overlaps :: proc "contextless" (t: ^Tracker, s: Storage) -> bool {
	t0 := uintptr(rawptr(t))
	t1 := t0 + uintptr(size_of(Tracker))
	r0, r1, ok := byte_range(raw_data(s.ring), len(s.ring), size_of(f32))
	if !ok || (len(s.ring) > 0 && ranges_overlap(t0, t1, r0, r1)) {
		return true
	}
	r0, r1, ok = byte_range(raw_data(s.sam), len(s.sam), size_of(f64))
	if !ok || (len(s.sam) > 0 && ranges_overlap(t0, t1, r0, r1)) {
		return true
	}
	r0, r1, ok = byte_range(raw_data(s.distances), len(s.distances), size_of(i64))
	if !ok || (len(s.distances) > 0 && ranges_overlap(t0, t1, r0, r1)) {
		return true
	}
	r0, r1, ok = byte_range(raw_data(s.mins), len(s.mins), size_of(i32))
	if !ok || (len(s.mins) > 0 && ranges_overlap(t0, t1, r0, r1)) {
		return true
	}
	r0, r1, ok = byte_range(raw_data(s.maxs), len(s.maxs), size_of(i32))
	if !ok || (len(s.maxs) > 0 && ranges_overlap(t0, t1, r0, r1)) {
		return true
	}
	return false
}

@(private = "file")
storage_overlaps :: proc "contextless" (s: Storage) -> bool {
	slices_data := [5]rawptr{raw_data(s.ring), raw_data(s.sam), raw_data(s.distances), raw_data(s.mins), raw_data(s.maxs)}
	slices_len := [5]int{len(s.ring), len(s.sam), len(s.distances), len(s.mins), len(s.maxs)}
	slices_elem := [5]int{size_of(f32), size_of(f64), size_of(i64), size_of(i32), size_of(i32)}
	for i in 0 ..< 5 {
		for j in i + 1 ..< 5 {
			if slice_range_overlaps(slices_data[i], slices_len[i], slices_elem[i], slices_data[j], slices_len[j], slices_elem[j]) {
				return true
			}
		}
	}
	return false
}

// Bind a fresh zero tracker to caller storage. Validation order: nil
// (Inactive), already live (Already_Live), window power of two
// (Not_Power_Of_Two), window range [1024, 2^31-1] (Window_Range), hop
// [1, W] (Bad_Hop), finite positive rate (Bad_Rate), representable byte
// lengths (Overflow), slice lengths/data (Short_Storage), disjointness
// (Overlapping). On failure the tracker is unchanged and borrows nothing.
init :: proc(t: ^Tracker, c: Config, s: Storage) -> Status {
	if t == nil {
		return .Inactive
	}
	if t.live {
		return .Already_Live
	}
	if c.window <= 0 || (c.window & (c.window - 1)) != 0 {
		return .Not_Power_Of_Two
	}
	if c.window < 1024 || c.window > int(max(i32)) {
		return .Window_Range
	}
	if c.hop < 1 || c.hop > c.window {
		return .Bad_Hop
	}
	if !is_finite_f32(c.sample_rate) || c.sample_rate <= 0 {
		return .Bad_Rate
	}
	if len(s.ring) > max(int) / size_of(f32) ||
		len(s.sam) > max(int) / size_of(f64) ||
		len(s.distances) > max(int) / size_of(i64) ||
		len(s.mins) > max(int) / size_of(i32) ||
		len(s.maxs) > max(int) / size_of(i32) {
		return .Overflow
	}
	if len(s.ring) < c.window || len(s.sam) < c.window ||
		len(s.distances) < c.window || len(s.mins) < c.window ||
		len(s.maxs) < c.window ||
		raw_data(s.ring) == nil || raw_data(s.sam) == nil ||
		raw_data(s.distances) == nil || raw_data(s.mins) == nil ||
		raw_data(s.maxs) == nil {
		return .Short_Storage
	}
	if storage_overlaps(s) || tracker_range_overlaps(t, s) {
		return .Overlapping
	}
	t^ = Tracker {
		live        = true,
		sample_rate = f64(c.sample_rate),
		window      = c.window,
		hop         = c.hop,
		ring        = s.ring[:c.window],
		sam         = s.sam[:c.window],
		distances   = s.distances[:c.window],
		mins        = s.mins[:c.window],
		maxs        = s.maxs[:c.window],
		total       = 0,
		cursor      = 0,
		filled      = 0,
		remaining   = c.window,
		emitted     = 0,
		prev_pitch  = -1,
		has_prev    = false,
		confidence  = -1,
	}
	return .Ok
}

// Clear all bindings and state. Idempotent, including after a failed
// init. A nil tracker returns Inactive.
deinit :: proc(t: ^Tracker) -> Status {
	if t == nil {
		return .Inactive
	}
	t^ = Tracker{}
	return .Ok
}

// Restart the stream and dynamic history with the same storage/config.
reset :: proc(t: ^Tracker) -> Status {
	if t == nil || !t.live {
		return .Inactive
	}
	t.total = 0
	t.cursor = 0
	t.filled = 0
	t.remaining = t.window
	t.emitted = 0
	t.prev_pitch = -1
	t.has_prev = false
	t.confidence = -1
	return .Ok
}

snapshot :: proc(t: ^Tracker) -> (State, Status) {
	if t == nil || !t.live {
		return State{}, .Inactive
	}
	return State {
		total      = t.total,
		cursor     = t.cursor,
		filled     = t.filled,
		remaining  = t.remaining,
		emitted    = t.emitted,
		confidence = t.confidence,
	}, .Ok
}

@(private = "file")
frames_at :: proc "contextless" (t: ^Tracker, total: u64) -> u64 {
	if total < u64(t.window) {
		return 0
	}
	return (total - u64(t.window)) / u64(t.hop) + 1
}

// Exact number of frames completed by n more samples, without mutating.
// negative n is Bad_Length; overflowing the u64 total is Overflow.
required :: proc(t: ^Tracker, n: int) -> (int, Status) {
	if t == nil || !t.live {
		return 0, .Inactive
	}
	if n < 0 {
		return 0, .Bad_Length
	}
	if u64(n) > max(u64) - t.total {
		return 0, .Overflow
	}
	due := frames_at(t, t.total + u64(n)) - frames_at(t, t.total)
	return int(due), .Ok
}

@(private = "file")
input_overlaps_tracker :: proc "contextless" (
	t: ^Tracker, in_ptr: rawptr, in_len: int, in_elem: int,
	out_ptr: rawptr, out_len: int, out_elem: int,
) -> bool {
	if slice_range_overlaps(in_ptr, in_len, in_elem, rawptr(t), size_of(Tracker), 1) {
		return true
	}
	if slice_range_overlaps(out_ptr, out_len, out_elem, rawptr(t), size_of(Tracker), 1) {
		return true
	}
	if slice_range_overlaps(in_ptr, in_len, in_elem, raw_data(t.ring), len(t.ring), size_of(f32)) {
		return true
	}
	if slice_range_overlaps(out_ptr, out_len, out_elem, raw_data(t.ring), len(t.ring), size_of(f32)) {
		return true
	}
	if slice_range_overlaps(in_ptr, in_len, in_elem, raw_data(t.sam), len(t.sam), size_of(f64)) {
		return true
	}
	if slice_range_overlaps(out_ptr, out_len, out_elem, raw_data(t.sam), len(t.sam), size_of(f64)) {
		return true
	}
	if slice_range_overlaps(in_ptr, in_len, in_elem, raw_data(t.distances), len(t.distances), size_of(i64)) {
		return true
	}
	if slice_range_overlaps(out_ptr, out_len, out_elem, raw_data(t.distances), len(t.distances), size_of(i64)) {
		return true
	}
	if slice_range_overlaps(in_ptr, in_len, in_elem, raw_data(t.mins), len(t.mins), size_of(i32)) {
		return true
	}
	if slice_range_overlaps(out_ptr, out_len, out_elem, raw_data(t.mins), len(t.mins), size_of(i32)) {
		return true
	}
	if slice_range_overlaps(in_ptr, in_len, in_elem, raw_data(t.maxs), len(t.maxs), size_of(i32)) {
		return true
	}
	if slice_range_overlaps(out_ptr, out_len, out_elem, raw_data(t.maxs), len(t.maxs), size_of(i32)) {
		return true
	}
	if slice_range_overlaps(in_ptr, in_len, in_elem, out_ptr, out_len, out_elem) {
		return true
	}
	return false
}

// Consume the whole block and write every completed frame, in order, to
// out[:written]. Every failure leaves state, scratch and output
// unchanged and returns (0, status). Preflight order: Inactive,
// malformed input (Bad_Length) / output (Short_Output), Overflow (see
// required), Short_Output, Overlapping, Nonfinite.
push :: proc(t: ^Tracker, input: []f32, out: []Frame) -> (int, Status) {
	if t == nil || !t.live {
		return 0, .Inactive
	}
	if len(input) > 0 && raw_data(input) == nil {
		return 0, .Bad_Length
	}
	if len(out) > 0 && raw_data(out) == nil {
		return 0, .Short_Output
	}
	needed, req_status := required(t, len(input))
	if req_status != .Ok {
		return 0, req_status
	}
	if needed > len(out) {
		return 0, .Short_Output
	}
	if input_overlaps_tracker(t, raw_data(input), len(input), size_of(f32), raw_data(out), len(out), size_of(Frame)) {
		return 0, .Overlapping
	}
	for sample in input {
		if !is_finite_f32(sample) {
			return 0, .Nonfinite
		}
	}
	written := 0
	for sample in input {
		t.ring[t.cursor] = sample
		t.cursor += 1
		if t.cursor == t.window {
			t.cursor = 0
		}
		if t.filled < t.window {
			t.filled += 1
		}
		t.total += 1
		t.remaining -= 1
		if t.remaining == 0 {
			for i in 0 ..< t.window {
				t.sam[i] = f64(t.ring[(t.cursor + i) % t.window])
			}
			est := finish(t)
			out[written] = Frame{start = t.total - u64(t.window), hz = est.hz, confidence = est.confidence}
			written += 1
			t.emitted += 1
			t.remaining = t.hop
		}
	}
	return written, .Ok
}

// Analyze the first window samples once. Shares dynamic history with
// push, but leaves stream positioning and ring untouched. The suffix
// beyond the first window is ignored, including nonfinite values there.
compute :: proc(t: ^Tracker, input: []f32) -> (Estimate, Status) {
	if t == nil || !t.live {
		return Estimate{}, .Inactive
	}
	if len(input) > 0 && raw_data(input) == nil {
		return Estimate{}, .Bad_Length
	}
	if len(input) < t.window {
		return Estimate{}, .Short_Input
	}
	if input_overlaps_tracker(t, raw_data(input), len(input), size_of(f32), nil, 0, size_of(Frame)) {
		return Estimate{}, .Overlapping
	}
	for i in 0 ..< t.window {
		if !is_finite_f32(input[i]) {
			return Estimate{}, .Nonfinite
		}
	}
	for i in 0 ..< t.window {
		t.sam[i] = f64(input[i])
	}
	return finish(t), .Ok
}

@(private = "file")
finish :: proc(t: ^Tracker) -> Estimate {
	pitch := wavelet(t)
	return apply_dynamic(t, pitch)
}

@(private = "file")
wavelet :: proc(t: ^Tracker) -> f64 {
	n := t.window
	dc_sum := 0.0
	peak_max := 0.0
	peak_min := 0.0
	for s in t.sam {
		dc_sum += s
		if s > peak_max {
			peak_max = s
		}
		if s < peak_min {
			peak_min = s
		}
	}
	dc := dc_sum / f64(n)
	peak_max -= dc
	peak_min -= dc
	threshold := max(peak_max, -peak_min) * 0.75
	count := n
	mode := -1.0
	has_mode := false
	for level in 0 ..< 6 {
		level_scale := f64(int(1 << uint(level)))
		delta := saturate_i32(t.sample_rate / (level_scale * 3000.0))
		if count < 2 {
			break
		}
		previous := -1000.0
		last_min := -1000000
		last_max := -1000000
		find_min := false
		find_max := false
		nm := 0
		nx := 0
		for i in 2 ..< count {
			s := t.sam[i] - dc
			s1 := t.sam[i - 1] - dc
			if s1 <= 0 && s > 0 {
				find_max = true
			}
			if s1 >= 0 && s < 0 {
				find_min = true
			}
			dv := s - s1
			if previous > -1000.0 {
				if find_min && previous < 0 && dv >= 0 && abs_f64(s) >= threshold && i64(i) > i64(last_min) + i64(delta) {
					t.mins[nm] = i32(i)
					nm += 1
					last_min = i
					find_min = false
				}
				if find_max && previous > 0 && dv <= 0 && abs_f64(s) >= threshold && i64(i) > i64(last_max) + i64(delta) {
					t.maxs[nx] = i32(i)
					nx += 1
					last_max = i
					find_max = false
				}
			}
			previous = dv
		}
		if nm == 0 && nx == 0 {
			break
		}
		for i in 0 ..< n {
			t.distances[i] = 0
		}
		for i in 0 ..< nm {
			for j in 1 ..< 3 {
				if i + j < nm {
					d := i64(t.mins[i + j]) - i64(t.mins[i])
					t.distances[int(d)] += 1
				}
			}
		}
		for i in 0 ..< nx {
			for j in 1 ..< 3 {
				if i + j < nx {
					d := i64(t.maxs[i + j]) - i64(t.maxs[i])
					t.distances[int(d)] += 1
				}
			}
		}
		// Sliding-window scoring, mathematically identical to summing
		// distances[i-delta ..= i+delta] clipped to [0, count) per i.
		delta64 := i64(delta)
		count64 := i64(count)
		hi0 := min(count64 - 1, delta64)
		sum: i64 = 0
		for k: i64 = 0; k <= hi0; k += 1 {
			sum += t.distances[int(k)]
		}
		best: i64 = -1
		best_value: i64 = -1
		for i in 0 ..< count {
			if i > 0 {
				remove_idx := i64(i) - delta64 - 1
				if remove_idx >= 0 {
					sum -= t.distances[int(remove_idx)]
				}
				add_idx := i64(i) + delta64
				if add_idx < count64 {
					sum += t.distances[int(add_idx)]
				}
			}
			if sum == best_value && i64(i) == 2 * best {
				best = i64(i)
			} else if sum > best_value {
				best_value = sum
				best = i64(i)
			}
		}
		avg := 0.0
		nd := 0.0
		avg_lo := max(i64(0), best - delta64)
		avg_hi := min(i64(n - 1), best + delta64)
		for idx := avg_lo; idx <= avg_hi; idx += 1 {
			d := t.distances[int(idx)]
			if d > 0 {
				nd += f64(d)
				avg += f64(idx * d)
			}
		}
		if nd == 0 {
			// Rust computes avg/0 = NaN, fails the closeness check and
			// stores mode = NaN. Invalidate instead of dividing by zero.
			has_mode = false
			mode = -1
		} else {
			avg /= nd
			if has_mode && abs_f64(2.0 * avg - mode) <= 2.0 * f64(delta) {
				return_scale := f64(int(1 << uint(level - 1)))
				return t.sample_rate / (return_scale * mode)
			}
			mode = avg
			has_mode = true
		}
		for i in 0 ..< count / 2 {
			t.sam[i] = (t.sam[2 * i] + t.sam[2 * i + 1]) / 2.0
		}
		count /= 2
	}
	return 0
}

@(private = "package")
apply_dynamic :: proc(t: ^Tracker, pitch_in: f64) -> Estimate {
	pitch := pitch_in
	if pitch == 0 {
		pitch = -1
	}
	estimated := -1.0
	error := f64(f32(0.2))
	if pitch != -1 {
		if !t.has_prev {
			estimated = pitch
			t.prev_pitch = pitch
			t.has_prev = true
			t.confidence = 1
		} else if abs_trunc_f64(t.prev_pitch - pitch) / pitch < error {
			t.prev_pitch = pitch
			estimated = pitch
			t.confidence = min(t.confidence + 1, 5)
		} else if t.confidence >= 3 && abs_trunc_f64(t.prev_pitch - 2.0 * pitch) / (2.0 * pitch) < error {
			estimated = 2.0 * pitch
			t.prev_pitch = estimated
		} else if t.confidence >= 3 && abs_trunc_f64(t.prev_pitch - 0.5 * pitch) / (0.5 * pitch) < error {
			estimated = 0.5 * pitch
			t.prev_pitch = estimated
		} else if t.confidence >= 1 {
			estimated = t.prev_pitch
			t.confidence = max(t.confidence - 1, 0)
		} else {
			estimated = pitch
			t.prev_pitch = pitch
			t.has_prev = true
			t.confidence = 1
		}
	} else if t.has_prev {
		if t.confidence >= 1 {
			estimated = t.prev_pitch
			t.confidence = max(t.confidence - 1, 0)
		} else {
			t.has_prev = false
			t.prev_pitch = -1
			t.confidence = 0
		}
	}
	if t.confidence >= 1 {
		return Estimate{hz = estimated, confidence = t.confidence}
	}
	return Estimate{hz = 0, confidence = t.confidence}
}
