package smb

// Streaming SMB pitch shifter, ported from smbPitchShift 1.2
// (crates/pitch/src/smb.rs at fd3d57a20411a9884e01310d8dfc867d1c63ee2f).
//
// COPYRIGHT 1999-2009 Stephan M. Bernsee <smb [AT] dspdimension [DOT] com>
//
// The Wide Open License (WOL)
//
// Permission to use, copy, modify, distribute and sell this software and its
// documentation for any purpose is hereby granted without fee, provided that
// the above copyright notice and this license appear in all source copies.
// THIS SOFTWARE IS PROVIDED "AS IS" WITHOUT EXPRESS OR IMPLIED WARRANTY OF
// ANY KIND. See http://www.dspguru.com/wol.htm for more information.
//
// Ownership: the caller allocates one contiguous work slice of at least
// required(c) f32 elements, owns the Shifter handle and every input/output
// slice, and releases storage only after deinit. The shifter exclusively
// borrows the whole work slice from successful init through deinit; never
// copy a live handle, relocate the backing, reenter or call concurrently.
// Block slices are borrowed only for one call and must be disjoint from the
// handle and the full work slice. No allocation, locking, IO or callbacks
// in this package. See design.md for validation order and drain semantics.

import "core:math"

MAX_FRAME_LENGTH :: 8192

Config :: struct {
	frame:       int,
	osamp:       int,
	shift:       f32,
	sample_rate: f32,
}

Status :: enum u8 {
	Ok,
	Inactive,
	Already_Live,
	Frame_Range,
	Not_Power_Of_Two,
	Bad_Osamp,
	Bad_Shift,
	Bad_Rate,
	Bad_Slice,
	Overflow,
	Short_Storage,
	Length,
	Short_Output,
	Overlap,
	Nonfinite,
	Sample_Range,
}

State :: struct {
	slot:  int,
	dirty: bool,
}

Shifter :: struct {
	live:          bool,
	cfg:           Config,
	frame:         int,
	osamp:         int,
	step:          int,
	latency_value: int,
	freq_per_bin:  f32,
	expct:         f32,
	slot:          int,
	dirty:         bool,
	work:          []f32,
	input:         []f32,
	output:        []f32,
	fft:           []f32,
	accum:         []f32,
	last_phase:    []f32,
	sum_phase:     []f32,
	ana_magn:      []f32,
	ana_freq:      []f32,
	syn_magn:      []f32,
	syn_freq:      []f32,
}

@(private = "package")
is_finite_f32 :: proc "contextless" (x: f32) -> bool {
	xf := f64(x)
	return xf == xf && xf - xf == 0
}

@(private = "file")
validate_config :: proc "contextless" (c: Config) -> Status {
	if c.frame < 2 || c.frame > MAX_FRAME_LENGTH {
		return .Frame_Range
	}
	if (c.frame & (c.frame - 1)) != 0 {
		return .Not_Power_Of_Two
	}
	if c.osamp < 1 || c.osamp > c.frame {
		return .Bad_Osamp
	}
	if (c.frame % c.osamp) != 0 {
		return .Bad_Osamp
	}
	if !is_finite_f32(c.shift) || c.shift < 0.125 || c.shift > 8 {
		return .Bad_Shift
	}
	if !is_finite_f32(c.sample_rate) || c.sample_rate < 1 || c.sample_rate > 768000 {
		return .Bad_Rate
	}
	return .Ok
}

// Required work elements for a config: 5N+H+6B with H=N/D, B=N/2+1.
required :: proc(c: Config) -> (int, Status) {
	if st := validate_config(c); st != .Ok {
		return 0, st
	}
	n := c.frame
	h := n / c.osamp
	b := n / 2 + 1
	if n > max(int) / 5 {
		return 0, .Overflow
	}
	total := 5 * n + h + 6 * b
	return total, .Ok
}

@(private = "file")
validate_slice :: proc "contextless" (s: []f32) -> Status {
	if len(s) < 0 {
		return .Bad_Slice
	}
	if len(s) > 0 && (raw_data(s) == nil || (uintptr(raw_data(s)) % align_of(f32)) != 0) {
		return .Bad_Slice
	}
	if len(s) > max(int) / size_of(f32) {
		return .Overflow
	}
	span := uintptr(len(s)) * uintptr(size_of(f32))
	if uintptr(raw_data(s)) > max(uintptr) - span {
		return .Overflow
	}
	return .Ok
}

@(private = "file")
span_of :: proc "contextless" (ptr: rawptr, length: int) -> (uintptr, uintptr) {
	if length <= 0 {
		return 0, 0
	}
	start := uintptr(ptr)
	return start, start + uintptr(length) * uintptr(size_of(f32))
}

@(private = "file")
spans_overlap :: proc "contextless" (a0, a1, b0, b1: uintptr) -> bool {
	return a0 < b1 && b0 < a1
}

@(private = "file")
slice_overlaps_span :: proc "contextless" (s: []f32, b0, b1: uintptr) -> bool {
	if len(s) <= 0 {
		return false
	}
	a0, a1 := span_of(raw_data(s), len(s))
	return spans_overlap(a0, a1, b0, b1)
}

@(private = "file")
handle_span :: proc "contextless" (s: ^Shifter) -> (uintptr, uintptr) {
	start := uintptr(rawptr(s))
	return start, start + uintptr(size_of(Shifter))
}

@(private = "file")
work_span :: proc "contextless" (s: ^Shifter) -> (uintptr, uintptr) {
	return span_of(raw_data(s.work), len(s.work))
}

@(private = "file")
zero_slice :: proc "contextless" (s: []f32) {
	for i in 0 ..< len(s) {
		s[i] = 0
	}
}

@(private = "file")
clear_state :: proc(s: ^Shifter) {
	zero_slice(s.input)
	zero_slice(s.output)
	zero_slice(s.fft)
	zero_slice(s.accum)
	zero_slice(s.last_phase)
	zero_slice(s.sum_phase)
	zero_slice(s.ana_magn)
	zero_slice(s.ana_freq)
	zero_slice(s.syn_magn)
	zero_slice(s.syn_freq)
	s.slot = 0
	s.dirty = false
}

// Bind a fresh zero shifter to caller storage. Validation order: nil
// (Inactive), live (Already_Live), config, work slice, storage size,
// overlap with the handle. On failure the handle is unchanged.
init :: proc(s: ^Shifter, c: Config, work: []f32) -> Status {
	if s == nil {
		return .Inactive
	}
	if s.live {
		return .Already_Live
	}
	if st := validate_config(c); st != .Ok {
		return st
	}
	if st := validate_slice(work); st != .Ok {
		return st
	}
	need, _ := required(c)
	if len(work) < need {
		return .Short_Storage
	}
	{
		h0, h1 := handle_span(s)
		if slice_overlaps_span(work, h0, h1) {
			return .Overlap
		}
	}
	n := c.frame
	h := n / c.osamp
	b := n / 2 + 1
	off := 0
	input := work[off:off + n]
	off += n
	output := work[off:off + h]
	off += h
	fft_buf := work[off:off + 2 * n]
	off += 2 * n
	accum := work[off:off + 2 * n]
	off += 2 * n
	last_phase := work[off:off + b]
	off += b
	sum_phase := work[off:off + b]
	off += b
	ana_magn := work[off:off + b]
	off += b
	ana_freq := work[off:off + b]
	off += b
	syn_magn := work[off:off + b]
	off += b
	syn_freq := work[off:off + b]
	s^ = Shifter {
		live          = true,
		cfg           = c,
		frame         = n,
		osamp         = c.osamp,
		step          = h,
		latency_value = n - h,
		freq_per_bin  = c.sample_rate / f32(n),
		expct         = f32(2.0 * math.PI * f64(h) / f64(n)),
		slot          = 0,
		dirty         = false,
		work          = work,
		input         = input,
		output        = output,
		fft           = fft_buf,
		accum         = accum,
		last_phase    = last_phase,
		sum_phase     = sum_phase,
		ana_magn      = ana_magn,
		ana_freq      = ana_freq,
		syn_magn      = syn_magn,
		syn_freq      = syn_freq,
	}
	clear_state(s)
	return .Ok
}

// Forget bindings. Idempotent, including nil; never frees caller storage.
deinit :: proc(s: ^Shifter) -> Status {
	if s == nil {
		return .Ok
	}
	s^ = Shifter{}
	return .Ok
}

latency :: proc(s: ^Shifter) -> (int, Status) {
	if s == nil || !s.live {
		return 0, .Inactive
	}
	return s.latency_value, .Ok
}

snapshot :: proc(s: ^Shifter) -> (State, Status) {
	if s == nil || !s.live {
		return State{}, .Inactive
	}
	return State{slot = s.slot, dirty = s.dirty}, .Ok
}

// Discard the stream and clear all used work, retaining configuration.
reset :: proc(s: ^Shifter) -> Status {
	if s == nil || !s.live {
		return .Inactive
	}
	clear_state(s)
	return .Ok
}

@(private = "package")
pair_at :: proc "contextless" (k: int) -> (int, int) {
	return 2 * k, 2 * k + 1
}

@(private = "package")
butterfly_indices :: proc "contextless" (base, span, lane: int) -> (int, int, int, int) {
	a0, a1 := pair_at(base + lane)
	b0, b1 := pair_at(base + lane + span)
	return a0, a1, b0, b1
}

@(private = "package")
append_bit :: proc "contextless" (j, x: int) -> int {
	return 2 * j + x % 2
}

@(private = "package")
source_slot :: proc "contextless" (h, i: int) -> int {
	return h + i
}

@(private = "package")
destination_bin :: proc "contextless" (n, candidate: int) -> (int, bool) {
	if candidate >= 0 && candidate <= n / 2 {
		return candidate, true
	}
	return 0, false
}

@(private = "package")
tail_count :: proc "contextless" (n, h, p: int, dirty: bool) -> int {
	if !dirty {
		return 0
	}
	pad_value := 0
	if p != 0 {
		pad_value = h - p
	}
	return pad_value + (n - h) + n
}

@(private = "file")
hann_window :: proc "contextless" (k, n: int) -> f32 {
	return f32(-0.5 * math.cos(2.0 * math.PI * f64(k) / f64(n)) + 0.5)
}

@(private = "package")
fft_transform :: proc(buf: []f32, frame: int, sign: int) {
	// Bit reversal via append_bit (Lean reverseStep): append the low
	// bits of i/2 one at a time, then j = 2*rev. Complex pairs are
	// swapped once when i < j (reference order).
	bits := 0
	for (1 << uint(bits)) < frame {
		bits += 1
	}
	for i := 2; i < 2 * frame - 2; i += 2 {
		rev := 0
		x := i / 2
		for _ in 0 ..< bits {
			rev = append_bit(rev, x)
			x >>= 1
		}
		j := 2 * rev
		if i < j {
			a0, a1 := pair_at(i / 2)
			b0, b1 := pair_at(j / 2)
			buf[a0], buf[b0] = buf[b0], buf[a0]
			buf[a1], buf[b1] = buf[b1], buf[a1]
		}
	}
	le := 2
	stages := 0
	for (1 << uint(stages)) < frame {
		stages += 1
	}
	for _ in 0 ..< stages {
		le <<= 1
		le2 := le >> 1
		ur: f32 = 1
		ui: f32 = 0
		arg := f32(math.PI / f64(le2 >> 1))
		wr := math.cos(arg)
		wi := f32(sign) * math.sin(arg)
		for j := 0; j < le2; j += 2 {
			for i := j; i < 2 * frame; i += le {
				a0, a1, b0, b1 := butterfly_indices((i - j) / 2, le2 / 2, j / 2)
				tr := buf[b0] * ur - buf[b1] * ui
				ti := buf[b0] * ui + buf[b1] * ur
				buf[b0] = buf[a0] - tr
				buf[b1] = buf[a1] - ti
				buf[a0] += tr
				buf[a1] += ti
			}
			tr := ur * wr - ui * wi
			ui = ur * wi + ui * wr
			ur = tr
		}
	}
}

@(private = "file")
process_frame :: proc(s: ^Shifter) {
	n := s.frame
	half := n / 2
	for k in 0 ..< n {
		window := hann_window(k, n)
		s.fft[2 * k] = s.input[k] * window
		s.fft[2 * k + 1] = 0
	}
	fft_transform(s.fft, n, -1)
	for k in 0 ..= half {
		real := s.fft[2 * k]
		imag := s.fft[2 * k + 1]
		magn := f32(2.0 * f64(math.sqrt(real * real + imag * imag)))
		phase := math.atan2(imag, real)
		tmp := phase - s.last_phase[k]
		s.last_phase[k] = phase
		tmp -= f32(k) * s.expct
		qpd := i64(f64(tmp) / math.PI)
		if qpd >= 0 {
			qpd += qpd & 1
		} else {
			qpd -= qpd & 1
		}
		tmp = f32(f64(tmp) - math.PI * f64(qpd))
		tmp = f32(f64(f32(s.osamp) * tmp) / (2.0 * math.PI))
		tmp = f32(k) * s.freq_per_bin + tmp * s.freq_per_bin
		s.ana_magn[k] = magn
		s.ana_freq[k] = tmp
	}
	zero_slice(s.syn_magn)
	zero_slice(s.syn_freq)
	for k in 0 ..= half {
		candidate := int(f32(k) * s.cfg.shift)
		if dest, ok := destination_bin(n, candidate); ok {
			s.syn_magn[dest] += s.ana_magn[k]
			s.syn_freq[dest] = s.ana_freq[k] * s.cfg.shift
		}
	}
	for k in 0 ..= half {
		magn := s.syn_magn[k]
		tmp := s.syn_freq[k]
		tmp -= f32(k) * s.freq_per_bin
		tmp /= s.freq_per_bin
		tmp = f32(2.0 * math.PI * f64(tmp) / f64(s.osamp))
		tmp += f32(k) * s.expct
		s.sum_phase[k] += tmp
		phase := s.sum_phase[k]
		s.fft[2 * k] = magn * math.cos(phase)
		s.fft[2 * k + 1] = magn * math.sin(phase)
	}
	for i := n + 2; i < 2 * n; i += 1 {
		s.fft[i] = 0
	}
	fft_transform(s.fft, n, 1)
	for k in 0 ..< n {
		window := hann_window(k, n)
		s.accum[k] = f32(f64(s.accum[k]) + 2.0 * f64(window) * f64(s.fft[2 * k]) / f64(half * s.osamp))
	}
	for i in 0 ..< s.step {
		s.output[i] = s.accum[i]
	}
	for i in 0 ..< n {
		s.accum[i] = s.accum[source_slot(s.step, i)]
	}
	for i in 0 ..< n - s.step {
		s.input[i] = s.input[source_slot(s.step, i)]
	}
}

@(private = "file")
tick_one :: proc(s: ^Shifter, sample: f32) -> (f32, bool) {
	s.input[s.latency_value + s.slot] = sample
	emitted := s.output[s.slot]
	s.dirty = true
	s.slot += 1
	hopped := false
	if s.slot >= s.step {
		s.slot = 0
		process_frame(s)
		hopped = true
	}
	return emitted, hopped
}

@(private = "file")
io_overlaps :: proc "contextless" (s: ^Shifter, input, output: []f32, check_input: bool) -> bool {
	h0, h1 := handle_span(s)
	w0, w1 := work_span(s)
	if check_input {
		if slice_overlaps_span(input, h0, h1) || slice_overlaps_span(input, w0, w1) {
			return true
		}
	}
	if slice_overlaps_span(output, h0, h1) || slice_overlaps_span(output, w0, w1) {
		return true
	}
	if check_input && len(input) > 0 && len(output) > 0 {
		a0, a1 := span_of(raw_data(input), len(input))
		b0, b1 := span_of(raw_data(output), len(output))
		if spans_overlap(a0, a1, b0, b1) {
			return true
		}
	}
	return false
}

// Consume input and emit exactly len(input) samples. Validation order:
// Inactive, slice validity, Length, Overlap, then first invalid sample
// (Nonfinite before Sample_Range at that index). Errors mutate nothing.
process :: proc(s: ^Shifter, input, output: []f32) -> (written, hops: int, status: Status) {
	if s == nil || !s.live {
		return 0, 0, .Inactive
	}
	if st := validate_slice(input); st != .Ok {
		return 0, 0, st
	}
	if st := validate_slice(output); st != .Ok {
		return 0, 0, st
	}
	if len(input) != len(output) {
		return 0, 0, .Length
	}
	if io_overlaps(s, input, output, true) {
		return 0, 0, .Overlap
	}
	for sample in input {
		if !is_finite_f32(sample) {
			return 0, 0, .Nonfinite
		}
		if sample > 1 || sample < -1 {
			return 0, 0, .Sample_Range
		}
	}
	for i in 0 ..< len(input) {
		emitted, hopped := tick_one(s, input[i])
		output[i] = emitted
		written += 1
		if hopped {
			hops += 1
		}
	}
	return written, hops, .Ok
}

pending :: proc(s: ^Shifter) -> (int, Status) {
	if s == nil || !s.live {
		return 0, .Inactive
	}
	return tail_count(s.frame, s.step, s.slot, s.dirty), .Ok
}

// Drain residual audio with zero ticks, write only the pending prefix,
// then reset. A short output leaves all state intact for retry. New
// input after a successful flush immediately starts a fresh stream.
flush :: proc(s: ^Shifter, output: []f32) -> (written, hops: int, status: Status) {
	if s == nil || !s.live {
		return 0, 0, .Inactive
	}
	if st := validate_slice(output); st != .Ok {
		return 0, 0, st
	}
	need := tail_count(s.frame, s.step, s.slot, s.dirty)
	if len(output) < need {
		return 0, 0, .Short_Output
	}
	if io_overlaps(s, nil, output, false) {
		return 0, 0, .Overlap
	}
	if need == 0 {
		return 0, 0, .Ok
	}
	for i in 0 ..< need {
		emitted, hopped := tick_one(s, 0)
		output[i] = emitted
		written += 1
		if hopped {
			hops += 1
		}
	}
	clear_state(s)
	return written, hops, .Ok
}
