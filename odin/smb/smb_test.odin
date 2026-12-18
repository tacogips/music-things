package smb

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

neg_inf_f32 :: proc() -> f32 {
	return transmute(f32)u32(0xff800000)
}

make_shifter :: proc(t: ^testing.T, c: Config) -> (Shifter, []f32) {
	need, st := required(c)
	testing.expect(t, st == .Ok, "make_shifter required failed")
	work := make([]f32, need + 8)
	sh: Shifter
	ist := init(&sh, c, work)
	testing.expect(t, ist == .Ok, "make_shifter init failed")
	return sh, work
}

destroy_shifter :: proc(sh: ^Shifter, work: []f32) {
	deinit(sh)
	delete(work)
}

tone_samples :: proc(n: int, freq: f64, amp: f64 = 0.5) -> []f32 {
	out := make([]f32, n)
	for i in 0 ..< n {
		out[i] = f32(amp * math.sin(2.0 * math.PI * freq * f64(i) / 44100.0))
	}
	return out
}

noise_samples :: proc(n: int, seed: u32) -> []f32 {
	out := make([]f32, n)
	state := seed
	for i in 0 ..< n {
		state ~= state << 13
		state ~= state >> 17
		state ~= state << 5
		out[i] = f32(f64(state) / 4294967296.0 * 1.6 - 0.8)
	}
	return out
}

bits_eq :: proc(a, b: []f32) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if transmute(u32)a[i] != transmute(u32)b[i] {
			return false
		}
	}
	return true
}

clone_f32 :: proc(src: []f32) -> []f32 {
	out := make([]f32, len(src))
	copy(out, src)
	return out
}

fill_canary :: proc(s: []f32, v: f32) {
	for i in 0 ..< len(s) {
		s[i] = v
	}
}

check_unchanged :: proc(t: ^testing.T, sh: ^Shifter, snap: State, work_before, work: []f32, out_before, out: []f32, msg: string) {
	after, _ := snapshot(sh)
	testing.expect(t, after.slot == snap.slot && after.dirty == snap.dirty, msg)
	testing.expect(t, bits_eq(work_before, work), msg)
	testing.expect(t, bits_eq(out_before, out), msg)
}

run_partition :: proc(t: ^testing.T, c: Config, sig: []f32, mode: int) -> []f32 {
	sh, work := make_shifter(t, c)
	defer destroy_shifter(&sh, work)
	out := make([]f32, len(sig))
	pos := 0
	ci := 0
	cycle := [7]int{0, 1, 17, 256, 3, 1024, 5}
	for pos < len(sig) {
		n := 0
		if mode == 0 {
			n = len(sig) - pos
		} else if mode == 1 {
			n = 1
		} else if mode == 2 {
			n = 256
		} else {
			n = cycle[ci % len(cycle)]
			ci += 1
		}
		if n > len(sig) - pos {
			n = len(sig) - pos
		}
		w, hops, st := process(&sh, sig[pos:pos + n], out[pos:pos + n])
		testing.expect(t, st == .Ok && w == n, "partition process failed")
		_ = hops
		pos += n
	}
	return out
}

@(test)
vectors :: proc(t: ^testing.T) {
	cfg84 := Config{frame = 8, osamp = 2, shift = 1, sample_rate = 44100}
	// advance 4 0 0 = (0,0)
	{
		sh, work := make_shifter(t, cfg84)
		defer destroy_shifter(&sh, work)
		z := make([]f32, 4)
		defer delete(z)
		o := make([]f32, 4)
		defer delete(o)
		w, hops, st := process(&sh, z[:0], o[:0])
		snap, _ := snapshot(&sh)
		testing.expect(t, st == .Ok && w == 0 && hops == 0 && snap.slot == 0 && !snap.dirty, "advance_4_0_0")
	}
	// advance 4 3 1 = (1,0)
	{
		sh, work := make_shifter(t, cfg84)
		defer destroy_shifter(&sh, work)
		z := make([]f32, 4)
		defer delete(z)
		o := make([]f32, 4)
		defer delete(o)
		_, _, _ = process(&sh, z[:3], o[:3])
		_, hops, _ := process(&sh, z[:1], o[:1])
		snap, _ := snapshot(&sh)
		testing.expect(t, hops == 1 && snap.slot == 0 && snap.dirty, "advance_4_3_1")
	}
	// advance 4 3 10 = (3,1)
	{
		sh, work := make_shifter(t, cfg84)
		defer destroy_shifter(&sh, work)
		z := make([]f32, 16)
		defer delete(z)
		o := make([]f32, 16)
		defer delete(o)
		_, _, _ = process(&sh, z[:3], o[:3])
		_, hops, _ := process(&sh, z[:10], o[:10])
		snap, _ := snapshot(&sh)
		testing.expect(t, hops == 3 && snap.slot == 1, "advance_4_3_10")
	}
	// advance 1 0 3 = (3,0) with H=1 (N=2,D=2)
	{
		sh, work := make_shifter(t, Config{frame = 2, osamp = 2, shift = 1, sample_rate = 44100})
		defer destroy_shifter(&sh, work)
		z := make([]f32, 3)
		defer delete(z)
		o := make([]f32, 3)
		defer delete(o)
		_, hops, st := process(&sh, z, o)
		snap, _ := snapshot(&sh)
		testing.expect(t, st == .Ok && hops == 3 && snap.slot == 0, "advance_1_0_3")
	}
	// rover 8192 256 255 = 8191 via latency + slot through real calls
	{
		sh, work := make_shifter(t, Config{frame = 8192, osamp = 32, shift = 1, sample_rate = 44100})
		defer destroy_shifter(&sh, work)
		z := make([]f32, 255)
		defer delete(z)
		o := make([]f32, 255)
		defer delete(o)
		_, _, _ = process(&sh, z, o)
		snap, _ := snapshot(&sh)
		lat, _ := latency(&sh)
		testing.expect(t, snap.slot == 255 && lat + snap.slot == 8191, "rover_8192_256_255")
	}
	// flush 8 4 1 14 true = (false,0,1,true); 15 = (true,15,0,false)
	{
		sh, work := make_shifter(t, cfg84)
		defer destroy_shifter(&sh, work)
		z := make([]f32, 16)
		defer delete(z)
		o := make([]f32, 16)
		defer delete(o)
		_, _, _ = process(&sh, z[:1], o[:1])
		p, _ := pending(&sh)
		testing.expect(t, p == 15, "tail_8_4_1")
		w, hops, st := flush(&sh, o[:14])
		snap, _ := snapshot(&sh)
		testing.expect(t, st == .Short_Output && w == 0 && hops == 0 && snap.slot == 1 && snap.dirty, "flush_8_4_1_14")
		w, hops, st = flush(&sh, o[:15])
		snap, _ = snapshot(&sh)
		testing.expect(t, st == .Ok && w == 15 && hops == 4 && snap.slot == 0 && !snap.dirty, "flush_8_4_1_15")
	}
	// tailCount 8 4 0 true = 12
	{
		sh, work := make_shifter(t, cfg84)
		defer destroy_shifter(&sh, work)
		z := make([]f32, 4)
		defer delete(z)
		o := make([]f32, 4)
		defer delete(o)
		_, _, _ = process(&sh, z, o)
		p, _ := pending(&sh)
		testing.expect(t, p == 12, "tail_8_4_0_true")
	}
	// tailCount 8192 1 0 true = 16383
	{
		sh, work := make_shifter(t, Config{frame = 8192, osamp = 8192, shift = 1, sample_rate = 44100})
		defer destroy_shifter(&sh, work)
		z := make([]f32, 1)
		defer delete(z)
		o := make([]f32, 1)
		defer delete(o)
		_, _, _ = process(&sh, z, o)
		p, _ := pending(&sh)
		testing.expect(t, p == 16383, "tail_8192_1_0_true")
	}
	// destination rows via the production helper used by the remap
	{
		d, ok := destination_bin(8, 4)
		testing.expect(t, ok && d == 4, "destination_8_4")
		_, ok2 := destination_bin(8, 5)
		testing.expect(t, !ok2, "destination_8_5")
	}
	// butterfly / appendBit / sourceSlot rows via production helpers
	{
		a0, a1, b0, b1 := butterfly_indices(4096, 2048, 2047)
		testing.expect(t, a0 == 12286 && a1 == 12287 && b0 == 16382 && b1 == 16383, "butterfly_4096_2048_2047")
		testing.expect(t, append_bit(4095, 1) == 8191, "append_bit_4095_1")
		testing.expect(t, source_slot(8192, 8191) == 16383, "source_slot_8192_8191")
		// tail_count helper agrees with pending rows
		testing.expect(t, tail_count(8, 4, 0, true) == 12 && tail_count(8192, 1, 0, true) == 16383 && tail_count(8, 4, 1, true) == 15 && tail_count(8, 4, 3, false) == 0, "tail_count_helper")
	}
}

@(test)
invalid_config :: proc(t: ^testing.T) {
	good := Config{frame = 1024, osamp = 4, shift = 1.5, sample_rate = 44100}
	need, _ := required(good)
	work := make([]f32, need)
	defer delete(work)
	cases := [][2]any {
		{Config{frame = 0, osamp = 1, shift = 1, sample_rate = 44100}, Status.Frame_Range},
		{Config{frame = 1, osamp = 1, shift = 1, sample_rate = 44100}, Status.Frame_Range},
		{Config{frame = 16384, osamp = 1, shift = 1, sample_rate = 44100}, Status.Frame_Range},
		{Config{frame = -8, osamp = 1, shift = 1, sample_rate = 44100}, Status.Frame_Range},
		{Config{frame = 1000, osamp = 1, shift = 1, sample_rate = 44100}, Status.Not_Power_Of_Two},
		{Config{frame = 6, osamp = 1, shift = 1, sample_rate = 44100}, Status.Not_Power_Of_Two},
		{Config{frame = 1024, osamp = 0, shift = 1, sample_rate = 44100}, Status.Bad_Osamp},
		{Config{frame = 1024, osamp = -2, shift = 1, sample_rate = 44100}, Status.Bad_Osamp},
		{Config{frame = 1024, osamp = 2048, shift = 1, sample_rate = 44100}, Status.Bad_Osamp},
		{Config{frame = 1024, osamp = 3, shift = 1, sample_rate = 44100}, Status.Bad_Osamp},
		{Config{frame = 1024, osamp = 4, shift = 0.124, sample_rate = 44100}, Status.Bad_Shift},
		{Config{frame = 1024, osamp = 4, shift = 8.01, sample_rate = 44100}, Status.Bad_Shift},
		{Config{frame = 1024, osamp = 4, shift = nan_f32(), sample_rate = 44100}, Status.Bad_Shift},
		{Config{frame = 1024, osamp = 4, shift = inf_f32(), sample_rate = 44100}, Status.Bad_Shift},
		{Config{frame = 1024, osamp = 4, shift = 1, sample_rate = 0}, Status.Bad_Rate},
		{Config{frame = 1024, osamp = 4, shift = 1, sample_rate = 768001}, Status.Bad_Rate},
		{Config{frame = 1024, osamp = 4, shift = 1, sample_rate = nan_f32()}, Status.Bad_Rate},
		{Config{frame = 1024, osamp = 4, shift = 1, sample_rate = -44100}, Status.Bad_Rate},
	}
	for c in cases {
		cfg := c[0].(Config)
		want := c[1].(Status)
		n, st := required(cfg)
		testing.expect(t, n == 0 && st == want, "invalid required status")
		sh: Shifter
		testing.expect(t, init(&sh, cfg, work) == want, "invalid init status")
		_, sst := snapshot(&sh)
		testing.expect(t, sst == .Inactive, "failed init left shifter live")
	}
	// Boundary-valid configs.
	for cfg in ([4]Config {
		{frame = 2, osamp = 1, shift = 0.125, sample_rate = 1},
		{frame = 2, osamp = 2, shift = 8, sample_rate = 768000},
		{frame = 8192, osamp = 8192, shift = 1, sample_rate = 44100},
		{frame = 8192, osamp = 1, shift = 1, sample_rate = 44100},
	}) {
		n, st := required(cfg)
		testing.expect(t, st == .Ok && n > 0, "boundary config rejected")
	}
	// Max required is exactly 73734.
	{
		n, _ := required(Config{frame = 8192, osamp = 8192, shift = 1, sample_rate = 44100})
		// H=1: 5*8192+1+6*4097 = 65543; D=1 gives 5N+N+6B = 73734.
		n2, _ := required(Config{frame = 8192, osamp = 1, shift = 1, sample_rate = 44100})
		testing.expect(t, n == 65543 && n2 == 73734, "max required wrong")
	}
	// Short storage and forged slices.
	{
		sh: Shifter
		testing.expect(t, init(&sh, good, work[:need - 1]) == .Short_Storage, "short storage accepted")
		testing.expect(t, init(&sh, good, nil) == .Short_Storage, "empty nil work accepted")
		bad_nil := transmute([]f32)Slice_Hdr{nil, need}
		testing.expect(t, init(&sh, good, bad_nil) == .Bad_Slice, "nil work not Bad_Slice")
		bad_neg := transmute([]f32)Slice_Hdr{raw_data(work), -1}
		testing.expect(t, init(&sh, good, bad_neg) == .Bad_Slice, "negative work not Bad_Slice")
		bad_huge := transmute([]f32)Slice_Hdr{raw_data(work), max(int)}
		testing.expect(t, init(&sh, good, bad_huge) == .Overflow, "huge work not Overflow")
		// Misaligned data pointer.
		mis := transmute([]f32)Slice_Hdr{rawptr(uintptr(raw_data(work)) + 1), need}
		testing.expect(t, init(&sh, good, mis) == .Bad_Slice, "misaligned work not Bad_Slice")
	}
}

@(test)
lifecycle :: proc(t: ^testing.T) {
	cfg := Config{frame = 64, osamp = 4, shift = 1, sample_rate = 44100}
	need, _ := required(cfg)
	work := make([]f32, need)
	defer delete(work)
	testing.expect(t, init(nil, cfg, work) == .Inactive, "nil init")
	testing.expect(t, deinit(nil) == .Ok, "nil deinit must be Ok idempotent")
	lat, st := latency(nil)
	testing.expect(t, lat == 0 && st == .Inactive, "nil latency")
	_, st2 := snapshot(nil)
	testing.expect(t, st2 == .Inactive, "nil snapshot")
	testing.expect(t, reset(nil) == .Inactive, "nil reset")
	p, pst := pending(nil)
	testing.expect(t, p == 0 && pst == .Inactive, "nil pending")
	w, h, pst2 := process(nil, nil, nil)
	testing.expect(t, w == 0 && h == 0 && pst2 == .Inactive, "nil process")
	w4, h4, pst3 := flush(nil, nil)
	testing.expect(t, w4 == 0 && h4 == 0 && pst3 == .Inactive, "nil flush")
	sh: Shifter
	testing.expect(t, deinit(&sh) == .Ok, "deinit before init")
	testing.expect(t, reset(&sh) == .Inactive, "reset before init")
	testing.expect(t, init(&sh, cfg, work) == .Ok, "init failed")
	testing.expect(t, init(&sh, cfg, work) == .Already_Live, "double init")
	testing.expect(t, deinit(&sh) == .Ok, "deinit failed")
	testing.expect(t, deinit(&sh) == .Ok, "second deinit")
	_, st4 := snapshot(&sh)
	testing.expect(t, st4 == .Inactive, "use after deinit")
	testing.expect(t, init(&sh, cfg, work) == .Ok, "reinit after deinit")
	testing.expect(t, deinit(&sh) == .Ok, "final deinit")
}

@(test)
tick_and_latency :: proc(t: ^testing.T) {
	cases := [][3]int{{1024, 4, 768}, {2048, 8, 1792}, {8, 2, 4}, {16, 1, 0}, {16, 16, 15}}
	for c in cases {
		sh, work := make_shifter(t, Config{frame = c[0], osamp = c[1], shift = 1, sample_rate = 44100})
		lat, st := latency(&sh)
		testing.expect(t, st == .Ok && lat == c[2], "latency wrong")
		destroy_shifter(&sh, work)
	}
	// Slot/hop progression and empty no-op on a dirty stream.
	sh, work := make_shifter(t, Config{frame = 8, osamp = 2, shift = 1, sample_rate = 44100})
	defer destroy_shifter(&sh, work)
	z := make([]f32, 32)
	defer delete(z)
	o := make([]f32, 32)
	defer delete(o)
	w, hops, st := process(&sh, z[:0], o[:0])
	snap, _ := snapshot(&sh)
	testing.expect(t, st == .Ok && w == 0 && hops == 0 && snap.slot == 0 && !snap.dirty, "empty clean process")
	_, _, _ = process(&sh, z[:3], o[:3])
	w, hops, st = process(&sh, z[:0], o[:0])
	snap, _ = snapshot(&sh)
	testing.expect(t, st == .Ok && w == 0 && hops == 0 && snap.slot == 3 && snap.dirty, "empty dirty process must be no-op")
	// Initial output hop is zero even when L=0.
	sh2, work2 := make_shifter(t, Config{frame = 16, osamp = 16, shift = 1, sample_rate = 44100})
	defer destroy_shifter(&sh2, work2)
	one := make([]f32, 1)
	defer delete(one)
	one[0] = 0.5
	oo := make([]f32, 1)
	defer delete(oo)
	_, _, _ = process(&sh2, one, oo)
	testing.expect(t, oo[0] == 0, "initial hop must emit zero")
}

@(test)
errors_atomic :: proc(t: ^testing.T) {
	cfg := Config{frame = 64, osamp = 4, shift = 1.25, sample_rate = 44100}
	sh, work := make_shifter(t, cfg)
	defer destroy_shifter(&sh, work)
	sig := tone_samples(256, 220)
	defer delete(sig)
	out := make([]f32, 256)
	defer delete(out)
	// Prime a dirty stream.
	_, _, _ = process(&sh, sig[:10], out[:10])
	before_snap, _ := snapshot(&sh)
	before_work := clone_f32(work)
	defer delete(before_work)
	// Length mismatches both directions.
	{
		fill_canary(out, 0.777)
		ob2 := clone_f32(out[:16])
		defer delete(ob2)
		w, h, st := process(&sh, sig[:8], out[:7])
		testing.expect(t, w == 0 && h == 0 && st == .Length, "short output not Length")
		check_unchanged(t, &sh, before_snap, before_work, work, ob2, out[:16], "Length mutated state")
		w, h, st = process(&sh, sig[:7], out[:8])
		testing.expect(t, w == 0 && h == 0 && st == .Length, "short input not Length")
		check_unchanged(t, &sh, before_snap, before_work, work, ob2, out[:16], "Length2 mutated state")
	}
	// Overlap: exact in-place, partial, work-as-input, handle-as-output.
	{
		buf := make([]f32, 16)
		defer delete(buf)
		for i in 0 ..< 16 {
			buf[i] = 0.25
		}
		w, _, st := process(&sh, buf, buf)
		testing.expect(t, w == 0 && st == .Overlap, "in-place not Overlap")
		w, _, st = process(&sh, buf[:8], buf[4:12])
		testing.expect(t, w == 0 && st == .Overlap, "partial overlap not Overlap")
		w, _, st = process(&sh, work[:8], out[:8])
		testing.expect(t, w == 0 && st == .Overlap, "work input not Overlap")
		w, _, st = process(&sh, sig[:8], work[:8])
		testing.expect(t, w == 0 && st == .Overlap, "work output not Overlap")
		handle_slice := transmute([]f32)Slice_Hdr{rawptr(&sh), 1}
		w, _, st = process(&sh, sig[:1], handle_slice)
		testing.expect(t, w == 0 && st == .Overlap, "handle output not Overlap")
		// Reverse partial overlap: input buf[4:12] against output buf[:8].
		w, _, st = process(&sh, buf[4:12], buf[:8])
		testing.expect(t, w == 0 && st == .Overlap, "reverse partial overlap not Overlap")
		// Surplus tail beyond required() is inside the borrowed work span.
		need_err, _ := required(cfg)
		w, _, st = process(&sh, work[need_err:need_err + 4], out[:4])
		testing.expect(t, w == 0 && st == .Overlap, "surplus input not Overlap")
		w, _, st = process(&sh, sig[:4], work[need_err:need_err + 4])
		testing.expect(t, w == 0 && st == .Overlap, "surplus output not Overlap")
		// Adjacent spans are safe: input buf[:8], output buf[8:16].
		w, _, st = process(&sh, buf[:8], buf[8:16])
		testing.expect(t, w == 8 && st == .Ok, "adjacent spans rejected")
		// Reset the primed state for the remaining checks.
		reset(&sh)
		_, _, _ = process(&sh, sig[:10], out[:10])
		before_snap, _ = snapshot(&sh)
		copy(before_work, work)
	}
	// Nonfinite (late), range, and first-invalid-wins ordering.
	bad_cases := [][2]any{
		{nan_f32(), Status.Nonfinite},
		{inf_f32(), Status.Nonfinite},
		{neg_inf_f32(), Status.Nonfinite},
		{f32(1.5), Status.Sample_Range},
		{f32(-1.5), Status.Sample_Range},
	}
	for bc in bad_cases {
		bad := clone_f32(sig[:64])
		bad[63] = bc[0].(f32)
		fill_canary(out, 0.777)
		ob := clone_f32(out[:64])
		w, h, st := process(&sh, bad, out[:64])
		testing.expect(t, w == 0 && h == 0 && st == bc[1].(Status), "bad sample status wrong")
		testing.expect(t, bits_eq(ob, out[:64]), "bad sample mutated output")
		snap, _ := snapshot(&sh)
		testing.expect(t, snap.slot == before_snap.slot && snap.dirty == before_snap.dirty, "bad sample mutated state")
		testing.expect(t, bits_eq(before_work, work), "bad sample mutated work")
		delete(bad)
		delete(ob)
	}
	// First invalid wins: range error at index 2 precedes NaN at index 5.
	{
		bad := clone_f32(sig[:16])
		defer delete(bad)
		bad[2] = 2
		bad[5] = nan_f32()
		_, _, st := process(&sh, bad, out[:16])
		testing.expect(t, st == .Sample_Range, "first invalid sample must win")
	}
	// Forged slices.
	{
		badin := transmute([]f32)Slice_Hdr{nil, 4}
		w, _, st := process(&sh, badin, out[:4])
		testing.expect(t, w == 0 && st == .Bad_Slice, "nil input not Bad_Slice")
		negin := transmute([]f32)Slice_Hdr{raw_data(sig), -4}
		w, _, st = process(&sh, negin, out[:4])
		testing.expect(t, w == 0 && st == .Bad_Slice, "negative input not Bad_Slice")
		hugein := transmute([]f32)Slice_Hdr{raw_data(sig), max(int)}
		w, _, st = process(&sh, hugein, out[:4])
		testing.expect(t, w == 0 && st == .Overflow, "huge input not Overflow")
	}
	// Endpoints, signed zero and subnormals are accepted.
	{
		edge := make([]f32, 8)
		defer delete(edge)
		edge[0] = 1
		edge[1] = -1
		edge[2] = f32(0)
		edge[3] = transmute(f32)u32(0x80000000)
		edge[4] = transmute(f32)u32(0x00000001)
		edge[5] = transmute(f32)u32(0x80000001)
		edge[6] = 0.5
		edge[7] = -0.5
		w, _, st := process(&sh, edge, out[:8])
		testing.expect(t, w == 8 && st == .Ok, "edge samples rejected")
	}
	// Retry after errors succeeds.
	{
		w, _, st := process(&sh, sig[:32], out[:32])
		testing.expect(t, w == 32 && st == .Ok, "retry after errors failed")
	}
	_ = before_snap
}

@(test)
flush_drain :: proc(t: ^testing.T) {
	cfg := Config{frame = 64, osamp = 4, shift = 1.5, sample_rate = 44100}
	// Clean flush is a zero no-op, repeatedly.
	{
		sh, work := make_shifter(t, cfg)
		defer destroy_shifter(&sh, work)
		o := make([]f32, 4)
		defer delete(o)
		fill_canary(o, 0.777)
		w, h, st := flush(&sh, o)
		testing.expect(t, st == .Ok && w == 0 && h == 0 && o[0] == 0.777, "clean flush wrong")
		p, _ := pending(&sh)
		testing.expect(t, p == 0, "clean pending nonzero")
	}
	// Zero-extension oracle over impulses at every residual position,
	// tones, noise and silence: flush tail equals explicit zero ticks
	// bitwise. The impulse stimulus also carries an impulse at the
	// final real sample (total-1) for every residual position.
	sigs: [4][]f32
	sigs[0] = tone_samples(300, 330)
	sigs[1] = noise_samples(300, 12345)
	sigs[2] = make([]f32, 300)
	sigs[2][7] = 0.9
	sigs[3] = make([]f32, 300)
	defer delete(sigs[0])
	defer delete(sigs[1])
	defer delete(sigs[2])
	defer delete(sigs[3])
	for si in 0 ..< 4 {
		for extra in 0 ..< 16 {
			total := 37 + extra
			if si == 2 {
				sigs[2][total - 1] = 0.9
			}
			sig := sigs[si][:total]
			// Stream A: process + flush.
			shA, workA := make_shifter(t, cfg)
			outA := make([]f32, total)
			_, _, _ = process(&shA, sig, outA)
			pA, _ := pending(&shA)
			tailA := make([]f32, pA)
			wt, _, fst := flush(&shA, tailA)
			testing.expect(t, fst == .Ok && wt == pA, "flush oracle status")
			snapA, _ := snapshot(&shA)
			testing.expect(t, snapA.slot == 0 && !snapA.dirty, "flush must end clean")
			// Stream B: process + explicit zero ticks for pending, then
			// one extra silent hop (H zeros) must report a hop.
			shB, workB := make_shifter(t, cfg)
			outB := make([]f32, total)
			_, _, _ = process(&shB, sig, outB)
			pB, _ := pending(&shB)
			zeros := make([]f32, pB + 64)
			ext := make([]f32, pB)
			_, _, _ = process(&shB, zeros[:pB], ext)
			testing.expect(t, pA == pB && bits_eq(outA, outB) && bits_eq(tailA, ext), "flush differs from zero extension")
			ext_out := make([]f32, 16)
			_, hopsX, _ := process(&shB, zeros[:16], ext_out)
			testing.expect(t, hopsX == 1, "extra silent hop not counted")
			for v in ext_out {
				testing.expect(t, v == 0 && is_finite_f32(v), "extra hop after pending must be silent")
			}
			delete(ext_out)
			// Back-to-back: after flush, A reproduces a fresh stream.
			outA2 := make([]f32, total)
			_, _, _ = process(&shA, sig, outA2)
			testing.expect(t, bits_eq(outA, outA2), "post-flush stream differs from fresh")
			if si == 2 {
				sigs[2][total - 1] = 0
			}
			delete(outA)
			delete(outB)
			delete(outA2)
			delete(tailA)
			destroy_shifter(&shA, workA)
			destroy_shifter(&shB, workB)
			delete(ext)
			delete(zeros)
		}
	}
	// Spec example: N=8,D=2 after five samples, pending 15, four hops.
	{
		sh, work := make_shifter(t, Config{frame = 8, osamp = 2, shift = 1, sample_rate = 44100})
		defer destroy_shifter(&sh, work)
		z := make([]f32, 32)
		defer delete(z)
		o := make([]f32, 32)
		defer delete(o)
		_, _, _ = process(&sh, z[:5], o[:5])
		p, _ := pending(&sh)
		testing.expect(t, p == 15, "spec example pending wrong")
		w, hops, st := flush(&sh, o[:14])
		testing.expect(t, st == .Short_Output && w == 0 && hops == 0, "short flush must fail atomically")
		snap, _ := snapshot(&sh)
		testing.expect(t, snap.slot == 1 && snap.dirty, "short flush mutated state")
		// Flush output overlapping the Shifter handle is Overlap (the
		// forged length clears pending, so Short_Output does not win).
		handle_out := transmute([]f32)Slice_Hdr{rawptr(&sh), 16}
		w, hops, st = flush(&sh, handle_out)
		testing.expect(t, st == .Overlap && w == 0 && hops == 0, "flush handle overlap not Overlap")
		snap, _ = snapshot(&sh)
		testing.expect(t, snap.slot == 1 && snap.dirty, "handle-overlap flush mutated state")
		w, hops, st = flush(&sh, o[:15])
		testing.expect(t, st == .Ok && w == 15 && hops == 4, "spec example flush wrong")
	}
	// Flush into the surplus tail beyond required() overlaps the full
	// borrowed work span and must fail atomically.
	{
		cfgS := Config{frame = 8, osamp = 2, shift = 1, sample_rate = 44100}
		needS, _ := required(cfgS)
		big := make([]f32, needS + 64)
		shS: Shifter
		testing.expect(t, init(&shS, cfgS, big) == .Ok, "surplus flush init failed")
		z5 := make([]f32, 5)
		o5 := make([]f32, 20)
		_, _, _ = process(&shS, z5, o5[:5])
		wS, hopsS, stS := flush(&shS, big[needS:needS + 20])
		testing.expect(t, stS == .Overlap && wS == 0 && hopsS == 0, "surplus flush not Overlap")
		snapS, _ := snapshot(&shS)
		testing.expect(t, snapS.slot == 1 && snapS.dirty, "surplus flush mutated state")
		wS, hopsS, stS = flush(&shS, o5[:15])
		testing.expect(t, stS == .Ok && wS == 15 && hopsS == 4, "surplus flush retry wrong")
		delete(z5)
		delete(o5)
		destroy_shifter(&shS, big)
	}
}

@(test)
partition_invariance :: proc(t: ^testing.T) {
	sig := noise_samples(4096, 999)
	defer delete(sig)
	// Mix in a tone so frames carry energy.
	tone := tone_samples(4096, 220, 0.3)
	defer delete(tone)
	for i in 0 ..< len(sig) {
		v := sig[i] * 0.5 + tone[i]
		if v > 1 {
			v = 1
		}
		if v < -1 {
			v = -1
		}
		sig[i] = v
	}
	cfgs := [3]Config{
		{frame = 1024, osamp = 4, shift = 1.5, sample_rate = 44100},
		{frame = 2048, osamp = 8, shift = 0.75, sample_rate = 44100},
		{frame = 256, osamp = 1, shift = 2, sample_rate = 44100},
	}
	for cfg in cfgs {
		single := run_partition(t, cfg, sig, 0)
		defer delete(single)
		for mode in 1 ..< 4 {
			got := run_partition(t, cfg, sig, mode)
			testing.expect(t, bits_eq(single, got), "partition outputs differ")
			delete(got)
		}
		// Nonzero energy sanity: shifted noise+tone is not silence.
		energy := 0.0
		for v in single[2048:] {
			energy += f64(v) * f64(v)
		}
		testing.expect(t, energy > 0.001, "partition output lacks energy")
	}
}

@(test)
reset_and_reuse :: proc(t: ^testing.T) {
	cfg := Config{frame = 256, osamp = 4, shift = 0.5, sample_rate = 44100}
	sig := tone_samples(2000, 440)
	defer delete(sig)
	sh, work := make_shifter(t, cfg)
	defer destroy_shifter(&sh, work)
	out := make([]f32, 2000)
	defer delete(out)
	// Dirty the stream, then reset.
	_, _, _ = process(&sh, sig[:777], out[:777])
	testing.expect(t, reset(&sh) == .Ok, "reset failed")
	snap, _ := snapshot(&sh)
	testing.expect(t, snap.slot == 0 && !snap.dirty, "reset snapshot wrong")
	p, _ := pending(&sh)
	testing.expect(t, p == 0, "reset pending wrong")
	// Used work zeroed.
	need, _ := required(cfg)
	zeroed := true
	for i in 0 ..< need {
		if transmute(u32)work[i] != 0 {
			zeroed = false
		}
	}
	testing.expect(t, zeroed, "reset did not clear used work")
	// Surplus ignored by writes.
	{
		zero8 := make([]f32, 8)
		testing.expect(t, bits_eq(work[need:], zero8), "surplus changed by reset")
		delete(zero8)
	}
	// Reproduce fresh stream bitwise.
	_, _, _ = process(&sh, sig, out)
	fresh := run_partition(t, cfg, sig, 0)
	defer delete(fresh)
	testing.expect(t, bits_eq(out, fresh), "reset stream differs from fresh")
	// Dirty reset mid-hop again and reprocess a prefix.
	reset(&sh)
	out2 := make([]f32, 100)
	defer delete(out2)
	_, _, _ = process(&sh, sig[:100], out2)
	testing.expect(t, bits_eq(out2, fresh[:100]), "reset prefix differs")
}

@(test)
fft_matches_direct_dft :: proc(t: ^testing.T) {
	for n in ([3]int{8, 16, 64}) {
		buf := make([]f32, 2 * n)
		defer delete(buf)
		xs := make([]f32, n)
		defer delete(xs)
		for i in 0 ..< n {
			xs[i] = f32(0.7 * math.sin(f64(i) * 1.7 + 0.3) + 0.2 * math.cos(f64(i) * 0.9))
			buf[2 * i] = xs[i]
			buf[2 * i + 1] = 0
		}
		fft_transform(buf, n, -1)
		// Direct DFT (f64 oracle) with the same sign convention.
		max_err := 0.0
		for k in 0 ..< n {
			re, im := 0.0, 0.0
			for j in 0 ..< n {
				ang := -2.0 * math.PI * f64(k * j) / f64(n)
				re += f64(xs[j]) * math.cos(ang)
				im += f64(xs[j]) * math.sin(ang)
			}
			er := f64(buf[2 * k]) - re
			ei := f64(buf[2 * k + 1]) - im
			if er < 0 {
				er = -er
			}
			if ei < 0 {
				ei = -ei
			}
			if er > max_err {
				max_err = er
			}
			if ei > max_err {
				max_err = ei
			}
		}
		testing.expect(t, max_err < 0.01, "FFT differs from direct DFT")
		// Inverse(forward(x)) == n*x (both unnormalized).
		fft_transform(buf, n, 1)
		max_err = 0
		for i in 0 ..< n {
			e := f64(buf[2 * i]) - f64(n) * f64(xs[i])
			if e < 0 {
				e = -e
			}
			if e > max_err {
				max_err = e
			}
		}
		testing.expect(t, max_err < 0.05, "inverse FFT roundtrip wrong")
	}
	// Bin collision at the remap: sources 2 and 3 both land on bin 1 at
	// shift 0.5 (trunc(2*0.5)=1, trunc(3*0.5)=1), magnitudes add.
	{
		sh, work := make_shifter(t, Config{frame = 64, osamp = 4, shift = 0.5, sample_rate = 44100})
		defer destroy_shifter(&sh, work)
		sig := tone_samples(64, 44100.0 * 2 / 64)
		defer delete(sig)
		sig2 := tone_samples(64, 44100.0 * 3 / 64)
		defer delete(sig2)
		for i in 0 ..< 64 {
			sig[i] += sig2[i] * 0.5
		}
		o := make([]f32, 64)
		defer delete(o)
		// Feed N samples; frames run during the feed, syn_* holds the last.
		_, _, _ = process(&sh, sig, o)
		testing.expect(t, sh.syn_magn[1] > 0, "collision bin 1 empty")
		// Exact remap accumulation for this last frame at shift 0.5:
		// candidates int(k*0.5) send k=2,3 to bin 1 (magnitudes add in
		// ascending order) and k=4,5 to bin 2. Bin 2 is NOT zero: the
		// periodic-Hann sidelobes (+-1 bin) of the bin-3 tone put real
		// energy in ana_magn[4]. The synthesis frequency at a collided
		// bin is the last contributor's analyzed frequency times shift.
		testing.expect(t, sh.syn_magn[1] == sh.ana_magn[2] + sh.ana_magn[3], "collision magnitudes did not add at bin 1")
		testing.expect(t, sh.syn_magn[2] == sh.ana_magn[4] + sh.ana_magn[5], "bin 2 remap sum wrong")
		testing.expect(t, sh.syn_magn[1] > sh.syn_magn[2], "main lobes should exceed Hann sidelobes at bin 2")
		testing.expect(t, sh.syn_freq[1] == sh.ana_freq[3] * f32(0.5), "collision frequency not last contributor")
	}
}

@(test)
extremes_and_two_instances :: proc(t: ^testing.T) {
	// Minimum frame, D=1 and D=N, many hops, no panic, finite outputs.
	for cfg in ([3]Config {
		{frame = 2, osamp = 1, shift = 1, sample_rate = 44100},
		{frame = 2, osamp = 2, shift = 8, sample_rate = 1},
		{frame = 4, osamp = 4, shift = 0.125, sample_rate = 768000},
	}) {
		sh, work := make_shifter(t, cfg)
		sig := make([]f32, 100)
		defer delete(sig)
		for i in 0 ..< 100 {
			sig[i] = f32(0.5 * math.sin(f64(i)))
		}
		out := make([]f32, 100)
		defer delete(out)
		w, _, st := process(&sh, sig, out)
		testing.expect(t, st == .Ok && w == 100, "tiny frame process failed")
		finite := true
		for v in out {
			if !is_finite_f32(v) {
				finite = false
			}
		}
		testing.expect(t, finite, "tiny frame produced nonfinite output")
		destroy_shifter(&sh, work)
	}
	// Maximum frame: process a block crossing several hops.
	{
		sh, work := make_shifter(t, Config{frame = 8192, osamp = 32, shift = 1.5, sample_rate = 44100})
		defer destroy_shifter(&sh, work)
		sig := tone_samples(2000, 220)
		defer delete(sig)
		out := make([]f32, 2000)
		defer delete(out)
		w, hops, st := process(&sh, sig, out)
		testing.expect(t, st == .Ok && w == 2000 && hops == 7, "max frame hops wrong")
		all_finite := true
		for v in out {
			if !is_finite_f32(v) {
				all_finite = false
			}
		}
		testing.expect(t, all_finite, "max frame produced nonfinite output")
		p, _ := pending(&sh)
		testing.expect(t, p == 8192 - 256 + 8192 + (256 - (2000 % 256)) % 256, "max frame pending wrong")
	}
	// Two instances interleaved equal solo runs.
	{
		cfgA := Config{frame = 128, osamp = 4, shift = 1.5, sample_rate = 44100}
		cfgB := Config{frame = 128, osamp = 2, shift = 0.75, sample_rate = 44100}
		sig := noise_samples(1024, 4242)
		defer delete(sig)
		soloA := run_partition(t, cfgA, sig, 0)
		defer delete(soloA)
		soloB := run_partition(t, cfgB, sig, 0)
		defer delete(soloB)
		shA, workA := make_shifter(t, cfgA)
		defer destroy_shifter(&shA, workA)
		shB, workB := make_shifter(t, cfgB)
		defer destroy_shifter(&shB, workB)
		outA := make([]f32, 1024)
		defer delete(outA)
		outB := make([]f32, 1024)
		defer delete(outB)
		for pos := 0; pos < 1024; pos += 128 {
			_, _, _ = process(&shA, sig[pos:pos + 128], outA[pos:pos + 128])
			_, _, _ = process(&shB, sig[pos:pos + 128], outB[pos:pos + 128])
		}
		testing.expect(t, bits_eq(outA, soloA) && bits_eq(outB, soloB), "instances interfere")
	}
}

Smb_Counter :: struct {
	base:       mem.Allocator,
	calls:      u64,
	bytes:      u64,
	fail_alloc: bool,
}

smb_counting_proc :: proc(
	allocator_data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	c := (^Smb_Counter)(allocator_data)
	intrinsics.atomic_add_explicit(&c.calls, 1, .Relaxed)
	if size > 0 {
		intrinsics.atomic_add_explicit(&c.bytes, u64(size), .Relaxed)
	}
	if c.fail_alloc && (mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed) {
		return nil, .Out_Of_Memory
	}
	return c.base.procedure(c.base.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
no_allocation_and_caller_failure :: proc(t: ^testing.T) {
	cfg := Config{frame = 256, osamp = 4, shift = 1.5, sample_rate = 44100}
	sh, work := make_shifter(t, cfg)
	sig := tone_samples(1024, 220)
	defer delete(sig)
	bad := clone_f32(sig[:128])
	defer delete(bad)
	bad[100] = nan_f32()
	out := make([]f32, 1024)
	defer delete(out)
	flush_out := make([]f32, 4096)
	defer delete(flush_out)
	// Positive control on both context allocators.
	{
		probe := Smb_Counter{base = context.allocator}
		old_a := context.allocator
		old_t := context.temp_allocator
		context.allocator = mem.Allocator{procedure = smb_counting_proc, data = &probe}
		context.temp_allocator = mem.Allocator{procedure = smb_counting_proc, data = &probe}
		ctl := make([]byte, 32)
		delete(ctl)
		context.allocator = old_a
		context.temp_allocator = old_t
		testing.expect(t, probe.calls >= 2, "alloc counter positive control failed")
	}
	// Zero calls across first and repeated process/reset/flush/errors.
	{
		counter := Smb_Counter{base = context.allocator, fail_alloc = true}
		measured_ok := true
		old_a := context.allocator
		old_t := context.temp_allocator
		context.allocator = mem.Allocator{procedure = smb_counting_proc, data = &counter}
		context.temp_allocator = mem.Allocator{procedure = smb_counting_proc, data = &counter}
		for _ in 0 ..< 20 {
			if _, _, st := process(&sh, sig[:256], out[:256]); st != .Ok {
				measured_ok = false
			}
			if _, _, st := process(&sh, bad[0:0], out[:0]); st != .Ok {
				measured_ok = false
			}
			if _, _, st := process(&sh, bad, out[:128]); st == .Ok {
				measured_ok = false
			}
			if _, _, st := process(&sh, sig[:8], out[:7]); st == .Ok {
				measured_ok = false
			}
			if st := reset(&sh); st != .Ok {
				measured_ok = false
			}
			if _, _, st := process(&sh, sig[:128], out[:128]); st != .Ok {
				measured_ok = false
			}
			if _, _, st := flush(&sh, flush_out[:1]); st == .Ok {
				measured_ok = false
			}
			if _, _, st := flush(&sh, flush_out); st != .Ok {
				measured_ok = false
			}
			if _, st := snapshot(&sh); st != .Ok {
				measured_ok = false
			}
			if _, st := latency(&sh); st != .Ok {
				measured_ok = false
			}
			if _, st := pending(&sh); st != .Ok {
				measured_ok = false
			}
			if _, st := required(cfg); st != .Ok {
				measured_ok = false
			}
		}
		context.allocator = old_a
		context.temp_allocator = old_t
		testing.expect(t, measured_ok, "measured calls failed under counting allocator")
		testing.expect(t, counter.calls == 0, "production calls allocated")
	}
	destroy_shifter(&sh, work)
	// Caller allocation failure: storage comes back empty, init refuses
	// it as Short_Storage, and a good allocation afterwards succeeds.
	{
		failing := Smb_Counter{base = context.allocator, fail_alloc = true}
		falloc := mem.Allocator{procedure = smb_counting_proc, data = &failing}
		need, _ := required(cfg)
		storage, aerr := make([]f32, need, falloc)
		testing.expect(t, aerr != .None && len(storage) == 0, "failing allocator should yield empty storage")
		sh2: Shifter
		testing.expect(t, init(&sh2, cfg, storage) == .Short_Storage, "empty storage not Short_Storage")
		good := make([]f32, need)
		defer delete(good)
		testing.expect(t, init(&sh2, cfg, good) == .Ok, "init after caller failure failed")
		testing.expect(t, deinit(&sh2) == .Ok, "deinit after caller failure")
		_ = failing
	}
}

// --- Independent coverage added in the test step (no production change). ---

@(test)
counterexample_boundaries_and_precedence :: proc(t: ^testing.T) {
	// Next-after boundaries: one f32 ULP outside each accepted range.
	below_shift := transmute(f32)u32(0x3DFFFFFF) // largest f32 < 0.125
	above_shift := transmute(f32)u32(0x41000001) // smallest f32 > 8
	below_rate := transmute(f32)u32(0x3F7FFFFF) // largest f32 < 1
	above_rate := transmute(f32)(transmute(u32)f32(768000) + 1)
	_, st := required(Config{frame = 64, osamp = 4, shift = below_shift, sample_rate = 44100})
	testing.expect(t, st == .Bad_Shift, "shift one ULP below 0.125 accepted")
	_, st = required(Config{frame = 64, osamp = 4, shift = above_shift, sample_rate = 44100})
	testing.expect(t, st == .Bad_Shift, "shift one ULP above 8 accepted")
	_, st = required(Config{frame = 64, osamp = 4, shift = 1, sample_rate = below_rate})
	testing.expect(t, st == .Bad_Rate, "rate one ULP below 1 accepted")
	_, st = required(Config{frame = 64, osamp = 4, shift = 1, sample_rate = above_rate})
	testing.expect(t, st == .Bad_Rate, "rate one ULP above 768000 accepted")
	// Negative and signaling NaN payloads are Nonfinite, not Sample_Range.
	for payload in ([2]u32{0xFFC00000, 0x7F800001}) {
		sh, work := make_shifter(t, Config{frame = 64, osamp = 4, shift = 1, sample_rate = 44100})
		inp := make([]f32, 8)
		defer delete(inp)
		out := make([]f32, 8)
		defer delete(out)
		inp[7] = transmute(f32)payload
		_, _, pst := process(&sh, inp, out)
		testing.expect(t, pst == .Nonfinite, "NaN payload variant not Nonfinite")
		destroy_shifter(&sh, work)
	}
	// One ULP beyond +-1 in magnitude is Sample_Range.
	for payload in ([2]u32{0x3F800001, 0xBF800001}) {
		sh, work := make_shifter(t, Config{frame = 64, osamp = 4, shift = 1, sample_rate = 44100})
		inp := make([]f32, 8)
		defer delete(inp)
		out := make([]f32, 8)
		defer delete(out)
		inp[3] = transmute(f32)payload
		_, _, pst := process(&sh, inp, out)
		testing.expect(t, pst == .Sample_Range, "sample one ULP beyond +-1 accepted")
		destroy_shifter(&sh, work)
	}
	// Validation precedence, counterexamples where two errors compete.
	cfg := Config{frame = 64, osamp = 4, shift = 1.25, sample_rate = 44100}
	need, _ := required(cfg)
	// Init: Already_Live beats bad config and short storage.
	{
		sh, work := make_shifter(t, cfg)
		defer destroy_shifter(&sh, work)
		badcfg := Config{frame = 0, osamp = 1, shift = 1, sample_rate = 44100}
		testing.expect(t, init(&sh, badcfg, work[:1]) == .Already_Live, "live init must report Already_Live first")
	}
	// Init: config error beats short storage.
	{
		sh: Shifter
		work := make([]f32, 1)
		defer delete(work)
		badcfg := Config{frame = 1000, osamp = 1, shift = 1, sample_rate = 44100}
		testing.expect(t, init(&sh, badcfg, work) == .Not_Power_Of_Two, "config must be checked before storage size")
	}
	// Init: short storage beats handle overlap; full-size handle overlap
	// is Overlap and leaves the zero handle inactive.
	{
		sh: Shifter
		short_on_handle := transmute([]f32)Slice_Hdr{rawptr(&sh), 1}
		testing.expect(t, init(&sh, cfg, short_on_handle) == .Short_Storage, "short storage must precede overlap at init")
		full_on_handle := transmute([]f32)Slice_Hdr{rawptr(&sh), need}
		testing.expect(t, init(&sh, cfg, full_on_handle) == .Overlap, "work overlapping handle not Overlap at init")
		_, sst := snapshot(&sh)
		testing.expect(t, sst == .Inactive, "failed overlapping init left handle live")
	}
	// Process: Inactive beats Bad_Slice; Length beats Overlap; Overlap
	// beats the sample scan.
	{
		zero: Shifter
		badin := transmute([]f32)Slice_Hdr{nil, 4}
		_, _, pst := process(&zero, badin, badin)
		testing.expect(t, pst == .Inactive, "inactive must precede slice validation")
		sh, work := make_shifter(t, cfg)
		defer destroy_shifter(&sh, work)
		buf := make([]f32, 8)
		defer delete(buf)
		for i in 0 ..< 8 {
			buf[i] = nan_f32()
		}
		_, _, pst = process(&sh, buf, buf[:4])
		testing.expect(t, pst == .Length, "length must precede overlap")
		_, _, pst = process(&sh, buf, buf)
		testing.expect(t, pst == .Overlap, "overlap must precede nonfinite scan")
	}
	// Flush: Short_Output beats Overlap; sufficient overlapping output
	// is Overlap and atomic; forged slices are Bad_Slice/Overflow.
	{
		sh, work := make_shifter(t, cfg)
		defer destroy_shifter(&sh, work)
		sig := tone_samples(100, 220)
		defer delete(sig)
		out := make([]f32, 100)
		defer delete(out)
		_, _, _ = process(&sh, sig, out)
		p, _ := pending(&sh)
		testing.expect(t, p > 1, "flush precedence setup needs pending > 1")
		_, _, pst := flush(&sh, work[:1])
		testing.expect(t, pst == .Short_Output, "short flush must precede overlap")
		work_before := clone_f32(work)
		defer delete(work_before)
		snap_before, _ := snapshot(&sh)
		w, h, pst2 := flush(&sh, work[:p])
		snap_after, _ := snapshot(&sh)
		testing.expect(t, w == 0 && h == 0 && pst2 == .Overlap, "overlapping flush not Overlap")
		testing.expect(t, bits_eq(work_before, work) && snap_after.slot == snap_before.slot && snap_after.dirty == snap_before.dirty, "overlapping flush mutated state")
		forged_nil := transmute([]f32)Slice_Hdr{nil, p}
		_, _, pst3 := flush(&sh, forged_nil)
		testing.expect(t, pst3 == .Bad_Slice, "nil flush output not Bad_Slice")
		forged_huge := transmute([]f32)Slice_Hdr{raw_data(out), max(int)}
		_, _, pst4 := flush(&sh, forged_huge)
		testing.expect(t, pst4 == .Overflow, "huge flush output not Overflow")
	}
}

@(test)
ownership_preservation :: proc(t: ^testing.T) {
	cfg := Config{frame = 256, osamp = 4, shift = 1.5, sample_rate = 44100}
	need, _ := required(cfg)
	work := make([]f32, need + 16)
	defer delete(work)
	fill_canary(work, 0.777)
	sig := tone_samples(1024, 220)
	defer delete(sig)
	sig_before := clone_f32(sig)
	defer delete(sig_before)
	sh: Shifter
	testing.expect(t, init(&sh, cfg, work) == .Ok, "ownership init failed")
	// Init clears only the used prefix; surplus canary is untouched.
	surplus_ok := true
	for i in need ..< len(work) {
		if transmute(u32)work[i] != transmute(u32)f32(0.777) {
			surplus_ok = false
		}
	}
	testing.expect(t, surplus_ok, "init wrote into surplus storage")
	out := make([]f32, 1024)
	defer delete(out)
	_, _, _ = process(&sh, sig, out)
	testing.expect(t, bits_eq(sig_before, sig), "process mutated caller input")
	for i in need ..< len(work) {
		if transmute(u32)work[i] != transmute(u32)f32(0.777) {
			surplus_ok = false
		}
	}
	testing.expect(t, surplus_ok, "process wrote into surplus storage")
	// Error paths also preserve the input slice bitwise.
	bad := clone_f32(sig[:128])
	defer delete(bad)
	bad[127] = nan_f32()
	bad_before := clone_f32(bad)
	defer delete(bad_before)
	_, _, _ = process(&sh, bad, out[:128])
	testing.expect(t, bits_eq(bad_before, bad), "failed process mutated caller input")
	// Flush writes only the pending prefix; the suffix keeps its canary.
	p, _ := pending(&sh)
	tail := make([]f32, p + 32)
	defer delete(tail)
	fill_canary(tail, 0.777)
	w, _, fst := flush(&sh, tail)
	testing.expect(t, fst == .Ok && w == p, "ownership flush failed")
	suffix_ok := true
	for i in p ..< len(tail) {
		if transmute(u32)tail[i] != transmute(u32)f32(0.777) {
			suffix_ok = false
		}
	}
	testing.expect(t, suffix_ok, "flush wrote beyond the pending prefix")
	for i in need ..< len(work) {
		if transmute(u32)work[i] != transmute(u32)f32(0.777) {
			surplus_ok = false
		}
	}
	testing.expect(t, surplus_ok, "flush wrote into surplus storage")
	// Deinit frees and writes nothing: the work bytes survive it intact.
	_, _, _ = process(&sh, sig[:64], out[:64])
	work_before := clone_f32(work)
	defer delete(work_before)
	testing.expect(t, deinit(&sh) == .Ok, "ownership deinit failed")
	testing.expect(t, bits_eq(work_before, work), "deinit modified caller storage")
	// The same storage can be handed to a new shifter with a new config
	// and must then match a fresh stream with that config bitwise.
	cfg2 := Config{frame = 128, osamp = 2, shift = 0.75, sample_rate = 44100}
	need2, _ := required(cfg2)
	testing.expect(t, need2 <= need, "ownership setup config ordering")
	sh2: Shifter
	testing.expect(t, init(&sh2, cfg2, work) == .Ok, "reinit on handed-over storage failed")
	out2 := make([]f32, 1024)
	defer delete(out2)
	_, _, pst := process(&sh2, sig, out2)
	fresh := run_partition(t, cfg2, sig, 0)
	defer delete(fresh)
	testing.expect(t, pst == .Ok && bits_eq(out2, fresh), "handed-over storage stream differs from fresh")
	testing.expect(t, deinit(&sh2) == .Ok, "second deinit failed")
	// A failed reinit attempt on a live shifter leaves its stream
	// bitwise continuous with an uninterrupted run.
	{
		shA, workA := make_shifter(t, cfg)
		defer destroy_shifter(&shA, workA)
		solo := run_partition(t, cfg, sig, 0)
		defer delete(solo)
		oA := make([]f32, 1024)
		defer delete(oA)
		_, _, _ = process(&shA, sig[:100], oA[:100])
		badcfg := Config{frame = 64, osamp = 4, shift = nan_f32(), sample_rate = 44100}
		testing.expect(t, init(&shA, badcfg, workA) == .Already_Live, "live reinit attempt not Already_Live")
		_, _, _ = process(&shA, sig[100:], oA[100:])
		testing.expect(t, bits_eq(oA, solo), "failed reinit disturbed the live stream")
	}
}

goertzel_power :: proc(seg: []f32, freq: f64) -> f64 {
	re, im := 0.0, 0.0
	for i in 0 ..< len(seg) {
		ang := 2.0 * math.PI * freq * f64(i) / 44100.0
		re += f64(seg[i]) * math.cos(ang)
		im += f64(seg[i]) * math.sin(ang)
	}
	return re * re + im * im
}

all_finite :: proc(xs: []f32) -> bool {
	for v in xs {
		if !is_finite_f32(v) {
			return false
		}
	}
	return true
}

@(test)
numerical_oracles :: proc(t: ^testing.T) {
	// FFT at N=256 against an independent f64 direct DFT (relative tol).
	{
		n := 256
		buf := make([]f32, 2 * n)
		defer delete(buf)
		xs := make([]f32, n)
		defer delete(xs)
		for i in 0 ..< n {
			xs[i] = f32(0.6 * math.sin(f64(i) * 0.31 + 0.7) + 0.3 * math.cos(f64(i) * 1.13))
			buf[2 * i] = xs[i]
			buf[2 * i + 1] = 0
		}
		fft_transform(buf, n, -1)
		max_err := 0.0
		max_mag := 0.0
		for k in 0 ..< n {
			re, im := 0.0, 0.0
			for j in 0 ..< n {
				ang := -2.0 * math.PI * f64(k * j) / f64(n)
				re += f64(xs[j]) * math.cos(ang)
				im += f64(xs[j]) * math.sin(ang)
			}
			mag := math.sqrt(re * re + im * im)
			if mag > max_mag {
				max_mag = mag
			}
			er := f64(buf[2 * k]) - re
			ei := f64(buf[2 * k + 1]) - im
			if er < 0 {
				er = -er
			}
			if ei < 0 {
				ei = -ei
			}
			if er > max_err {
				max_err = er
			}
			if ei > max_err {
				max_err = ei
			}
		}
		tol := 0.002 * max_mag
		if tol < 0.05 {
			tol = 0.05
		}
		testing.expect(t, max_err <= tol, "FFT256 differs from direct DFT beyond tolerance")
	}
	// Silence in is numerically zero out (accepting any signed zero).
	{
		sh, work := make_shifter(t, Config{frame = 1024, osamp = 4, shift = 1.5, sample_rate = 44100})
		defer destroy_shifter(&sh, work)
		z := make([]f32, 4096)
		defer delete(z)
		o := make([]f32, 4096)
		defer delete(o)
		_, _, st := process(&sh, z, o)
		zero_ok := st == .Ok
		for v in o {
			if v != 0 {
				zero_ok = false
			}
		}
		testing.expect(t, zero_ok, "silence did not map to numeric zero")
	}
	// Adversarial bounded inputs stay finite over long streams:
	// DC, Nyquist alternation, and subnormal-scale constants.
	for mode in 0 ..< 3 {
		sh, work := make_shifter(t, Config{frame = 256, osamp = 4, shift = 2, sample_rate = 44100})
		total := 16384
		sig := make([]f32, total)
		defer delete(sig)
		for i in 0 ..< total {
			if mode == 0 {
				sig[i] = 0.5
			} else if mode == 1 {
				sig[i] = f32(0.9) if i % 2 == 0 else f32(-0.9)
			} else {
				sig[i] = transmute(f32)u32(0x00010000)
			}
		}
		out := make([]f32, total)
		defer delete(out)
		_, _, st := process(&sh, sig, out)
		testing.expect(t, st == .Ok && all_finite(out), "adversarial bounded input produced nonfinite output")
		destroy_shifter(&sh, work)
	}
	// One second of sine through a mid-size frame: finite, bounded RMS.
	{
		sh, work := make_shifter(t, Config{frame = 256, osamp = 4, shift = 1.5, sample_rate = 44100})
		defer destroy_shifter(&sh, work)
		sig := tone_samples(44100, 330, 0.9)
		defer delete(sig)
		out := make([]f32, 44100)
		defer delete(out)
		_, _, st := process(&sh, sig, out)
		sum_sq := 0.0
		for v in out[8192:] {
			sum_sq += f64(v) * f64(v)
		}
		rms := math.sqrt(sum_sq / f64(len(out) - 8192))
		testing.expect(t, st == .Ok && all_finite(out) && rms > 0.05 && rms < 5, "long sine stream output implausible")
	}
	// Shift 1.0 approximately reconstructs a bin-centered sine at some
	// lag in [0, 2N): best-lag correlation must be high.
	{
		cfg := Config{frame = 1024, osamp = 4, shift = 1, sample_rate = 44100}
		sh, work := make_shifter(t, cfg)
		defer destroy_shifter(&sh, work)
		total := 12288
		sig := tone_samples(total, 44100.0 * 8 / 1024, 0.5)
		defer delete(sig)
		out := make([]f32, total)
		defer delete(out)
		_, _, _ = process(&sh, sig, out)
		best := -2.0
		for lag in 0 ..< 2048 {
			sxy, sxx, syy := 0.0, 0.0, 0.0
			for i in 4096 ..< 8192 {
				a := f64(out[i])
				b := f64(sig[i - lag])
				sxy += a * b
				sxx += a * a
				syy += b * b
			}
			denom := math.sqrt(sxx * syy)
			if denom > 0 {
				corr := sxy / denom
				if corr > best {
					best = corr
				}
			}
		}
		testing.expect(t, best > 0.75, "shift-1 output does not reconstruct the input sine at any lag")
	}
	// Shift 2.0 moves a bin-centered sine's dominant energy to twice
	// its frequency (independent Goertzel oracle on the steady tail).
	{
		cfg := Config{frame = 1024, osamp = 4, shift = 2, sample_rate = 44100}
		sh, work := make_shifter(t, cfg)
		defer destroy_shifter(&sh, work)
		total := 8192
		f0 := 44100.0 * 8 / 1024
		sig := tone_samples(total, f0, 0.5)
		defer delete(sig)
		out := make([]f32, total)
		defer delete(out)
		_, _, _ = process(&sh, sig, out)
		seg := out[4096:]
		p_half := goertzel_power(seg, f0 * 0.5)
		p_one := goertzel_power(seg, f0)
		p_15 := goertzel_power(seg, f0 * 1.5)
		p_two := goertzel_power(seg, f0 * 2)
		p_three := goertzel_power(seg, f0 * 3)
		dominant := p_half
		if p_one > dominant {
			dominant = p_one
		}
		if p_15 > dominant {
			dominant = p_15
		}
		if p_three > dominant {
			dominant = p_three
		}
		testing.expect(t, p_two >= dominant && p_two > 2 * p_one, "shift-2 energy is not dominant at the doubled frequency")
	}
}

// Independent slot/hop/pending accounting re-derived from the design
// tick rules (not by calling production helpers), used as the oracle
// for randomized operation replay below.
lcg_next :: proc(state: ^u32) -> u32 {
	state^ = state^ * 1664525 + 1013904223
	return state^ >> 8
}

model_pending :: proc(n, h, p: int, dirty: bool) -> int {
	if !dirty {
		return 0
	}
	pad := 0
	if p != 0 {
		pad = h - p
	}
	return pad + (n - h) + n
}

@(test)
model_replay_accounting :: proc(t: ^testing.T) {
	for ci in 0 ..< 2 {
		cfg := Config{frame = 8, osamp = 2, shift = 1.5, sample_rate = 44100} if ci == 0 else Config{frame = 64, osamp = 4, shift = 0.75, sample_rate = 44100}
		n := cfg.frame
		h := n / cfg.osamp
		sh, work := make_shifter(t, cfg)
		defer destroy_shifter(&sh, work)
		in_buf := make([]f32, 512)
		defer delete(in_buf)
		out_buf := make([]f32, 512)
		defer delete(out_buf)
		rng: u32 = 12345 + u32(ci) * 777
		m_slot := 0
		m_dirty := false
		for step in 0 ..< 400 {
			op := int(lcg_next(&rng) % 6)
			if op == 0 || op == 1 {
				m_len := int(lcg_next(&rng) % 300)
				for i in 0 ..< m_len {
					in_buf[i] = f32(f64(lcg_next(&rng)) / 16777216.0 * 1.8 - 0.9)
				}
				exp_hops := (m_slot + m_len) / h
				w, hops, st := process(&sh, in_buf[:m_len], out_buf[:m_len])
				testing.expect(t, st == .Ok && w == m_len && hops == exp_hops, "replay process counts wrong")
				if m_len > 0 {
					m_dirty = true
				}
				m_slot = (m_slot + m_len) % h
			} else if op == 2 {
				m_pend := model_pending(n, h, m_slot, m_dirty)
				attempt := m_pend + int(lcg_next(&rng) % 12) - 1
				if attempt < 0 {
					attempt = 0
				}
				work_before := clone_f32(work)
				fill_canary(out_buf, 0.777)
				w, hops, st := flush(&sh, out_buf[:attempt])
				if attempt < m_pend {
					snap, _ := snapshot(&sh)
					testing.expect(t, w == 0 && hops == 0 && st == .Short_Output && snap.slot == m_slot && snap.dirty == m_dirty && bits_eq(work_before, work), "replay short flush not atomic")
				} else {
					exp_hops := (m_slot + m_pend) / h
					testing.expect(t, st == .Ok && w == m_pend && hops == exp_hops, "replay flush counts wrong")
					suffix_ok := true
					for i in m_pend ..< attempt {
						if transmute(u32)out_buf[i] != transmute(u32)f32(0.777) {
							suffix_ok = false
						}
					}
					testing.expect(t, suffix_ok, "replay flush wrote beyond pending")
					m_slot = 0
					m_dirty = false
				}
				delete(work_before)
			} else if op == 3 {
				testing.expect(t, reset(&sh) == .Ok, "replay reset failed")
				m_slot = 0
				m_dirty = false
			} else if op == 4 {
				w, hops, st := process(&sh, in_buf[:0], out_buf[:0])
				testing.expect(t, st == .Ok && w == 0 && hops == 0, "replay empty process not a no-op")
			} else {
				m_pend := model_pending(n, h, m_slot, m_dirty)
				w, hops, st := flush(&sh, out_buf[:m_pend])
				exp_hops := (m_slot + m_pend) / h
				testing.expect(t, st == .Ok && w == m_pend && hops == exp_hops, "replay exact flush counts wrong")
				m_slot = 0
				m_dirty = false
			}
			snap, sst := snapshot(&sh)
			p, pst := pending(&sh)
			lat, lst := latency(&sh)
			exp_pend := model_pending(n, h, m_slot, m_dirty)
			testing.expect(t, sst == .Ok && pst == .Ok && lst == .Ok && snap.slot == m_slot && snap.dirty == m_dirty && p == exp_pend && lat == n - h, "replay state diverged from model")
			_ = step
		}
	}
}

@(test)
temp_allocator_calibration :: proc(t: ^testing.T) {
	// Positive control: an explicit temp-allocator allocation is counted.
	{
		counter := Smb_Counter{base = context.allocator}
		talloc := mem.Allocator{procedure = smb_counting_proc, data = &counter}
		probe, _ := make([]f32, 16, talloc)
		testing.expect(t, counter.calls >= 1 && len(probe) == 16, "temp allocator positive control failed")
		delete(probe, talloc)
	}
	// With both context allocators failing, production still succeeds
	// and allocates nothing on any path (process, errors, flush, reset).
	cfg := Config{frame = 128, osamp = 4, shift = 1.5, sample_rate = 44100}
	sh, work := make_shifter(t, cfg)
	defer destroy_shifter(&sh, work)
	sig := noise_samples(2048, 31337)
	defer delete(sig)
	out := make([]f32, 2048)
	defer delete(out)
	counter := Smb_Counter{base = context.allocator, fail_alloc = true}
	old_a := context.allocator
	old_t := context.temp_allocator
	context.allocator = mem.Allocator{procedure = smb_counting_proc, data = &counter}
	context.temp_allocator = mem.Allocator{procedure = smb_counting_proc, data = &counter}
	ok := true
	for round in 0 ..< 10 {
		chunk := 100 + round * 37
		if _, _, st := process(&sh, sig[:chunk], out[:chunk]); st != .Ok {
			ok = false
		}
		if st := reset(&sh); st != .Ok {
			ok = false
		}
		if _, _, st := process(&sh, sig[:chunk], out[:chunk]); st != .Ok {
			ok = false
		}
		if _, _, st := flush(&sh, out); st != .Ok {
			ok = false
		}
		if st := init(&sh, cfg, work); st != .Already_Live {
			ok = false
		}
	}
	context.allocator = old_a
	context.temp_allocator = old_t
	testing.expect(t, ok && counter.calls == 0, "production allocated or failed under failing allocators")
}

// Regression for the last verify failure (smb-shift-verify.log exit 1):
// Odin has no nested-tuple result types, so butterfly_indices failed to
// parse at smb.odin:317 and smb_test.odin:238 in the form
// ((int,int),(int,int)). The flat (a0,a1,b0,b1) signature is pinned
// here against the defining formula pair_at(i) = (2i, 2i+1) over stage
// boundaries (first lane, last lane, span 1, max frame), independently
// of the Lean vectors row in `vectors`.
@(test)
butterfly_flat_regression :: proc(t: ^testing.T) {
	for row in ([4][3]int{{0, 1, 0}, {0, 2048, 2047}, {4096, 2048, 2047}, {8192, 1, 0}}) {
		base, span, lane := row[0], row[1], row[2]
		a0, a1, b0, b1 := butterfly_indices(base, span, lane)
		testing.expect(t, a0 == 2 * (base + lane) && a1 == a0 + 1, "butterfly a-pair wrong")
		testing.expect(t, b0 == 2 * (base + lane + span) && b1 == b0 + 1, "butterfly b-pair wrong")
		// pair_at agrees with the same defining formula directly.
		p0, p1 := pair_at(base + lane)
		testing.expect(t, p0 == a0 && p1 == a1, "pair_at disagrees with butterfly a-pair")
	}
	// destination_bin over every candidate for N=8, plus a negative
	// candidate: accepted iff 0 <= candidate <= N/2, value echoes it.
	for cand in -1 ..= 9 {
		d, ok := destination_bin(8, cand)
		want_ok := cand >= 0 && cand <= 4
		testing.expect(t, ok == want_ok && (!ok || d == cand), "destination_bin grid wrong")
	}
	// tail_count against the independent model_pending oracle over a
	// grid of (N, H, slot, dirty), not only the Lean vectors rows.
	for nh in ([3][2]int{{8, 4}, {16, 1}, {64, 16}}) {
		n, h := nh[0], nh[1]
		for p in 0 ..< h {
			testing.expect(t, tail_count(n, h, p, true) == model_pending(n, h, p, true), "tail_count dirty grid wrong")
			testing.expect(t, tail_count(n, h, p, false) == 0, "tail_count clean grid wrong")
		}
	}
}

// Analytic FFT oracles independent of any DFT table: a unit impulse
// has flat unit magnitude in every bin, and a constant signal has all
// its energy in bin 0. Both must hold for the production FFT.
@(test)
fft_impulse_and_dc :: proc(t: ^testing.T) {
	for cfg_n in ([2]int{16, 128}) {
		n := cfg_n
		// Impulse at position 3.
		{
			buf := make([]f32, 2 * n)
			defer delete(buf)
			buf[2 * 3] = 1
			fft_transform(buf, n, -1)
			for k in 0 ..< n {
				mag := math.sqrt(f64(buf[2 * k]) * f64(buf[2 * k]) + f64(buf[2 * k + 1]) * f64(buf[2 * k + 1]))
				testing.expect(t, mag > 0.99 && mag < 1.01, "impulse spectrum not flat-unit")
			}
		}
		// Constant 0.25: bin 0 magnitude N*0.25, all other bins ~0.
		{
			buf := make([]f32, 2 * n)
			defer delete(buf)
			for i in 0 ..< n {
				buf[2 * i] = 0.25
			}
			fft_transform(buf, n, -1)
			im0 := buf[1]
			if im0 < 0 {
				im0 = -im0
			}
			testing.expect(t, im0 < 0.01, "DC bin0 imaginary nonzero")
			testing.expect(t, f64(buf[0]) > f64(n) * 0.25 - 0.01 && f64(buf[0]) < f64(n) * 0.25 + 0.01, "DC bin0 magnitude wrong")
			for k in 1 ..< n {
				mag := math.sqrt(f64(buf[2 * k]) * f64(buf[2 * k]) + f64(buf[2 * k + 1]) * f64(buf[2 * k + 1]))
				testing.expect(t, mag < 0.01, "DC energy leaked outside bin 0")
			}
		}
	}
}

// --- Further independent coverage (test step; no production change). ---

@(test)
config_precedence_and_failed_init_preservation :: proc(t: ^testing.T) {
	// Multi-fault configs: the earliest validation stage wins
	// (frame range, then power of two, then osamp, then shift, then rate).
	multi := [][2]any {
		{Config{frame = 10000, osamp = 0, shift = nan_f32(), sample_rate = 0}, Status.Frame_Range},
		{Config{frame = 1000, osamp = 0, shift = nan_f32(), sample_rate = 0}, Status.Not_Power_Of_Two},
		{Config{frame = 1024, osamp = 3, shift = nan_f32(), sample_rate = 0}, Status.Bad_Osamp},
		{Config{frame = 1024, osamp = 4096, shift = inf_f32(), sample_rate = 0}, Status.Bad_Osamp},
		{Config{frame = 1024, osamp = 4, shift = nan_f32(), sample_rate = 0}, Status.Bad_Shift},
		{Config{frame = 1024, osamp = 4, shift = neg_inf_f32(), sample_rate = inf_f32()}, Status.Bad_Shift},
	}
	for row in multi {
		n, st := required(row[0].(Config))
		testing.expect(t, n == 0 && st == row[1].(Status), "multi-fault config precedence wrong")
	}
	// Every failed init leaves caller work byte-identical and the
	// handle inactive; a good init on the same bytes still succeeds.
	cfg := Config{frame = 64, osamp = 4, shift = 1, sample_rate = 44100}
	need, _ := required(cfg)
	work := make([]f32, need + 8)
	defer delete(work)
	fill_canary(work, 0.777)
	work_before := clone_f32(work)
	defer delete(work_before)
	sh: Shifter
	badcfg := Config{frame = 1000, osamp = 1, shift = 1, sample_rate = 44100}
	testing.expect(t, init(&sh, badcfg, work) == .Not_Power_Of_Two, "failed-init config status wrong")
	testing.expect(t, bits_eq(work_before, work), "failed init (config) wrote work")
	testing.expect(t, init(&sh, cfg, work[:need - 1]) == .Short_Storage, "failed-init short status wrong")
	testing.expect(t, bits_eq(work_before, work), "failed init (short) wrote work")
	mis := transmute([]f32)Slice_Hdr{rawptr(uintptr(raw_data(work)) + 1), need}
	testing.expect(t, init(&sh, cfg, mis) == .Bad_Slice, "failed-init misaligned status wrong")
	testing.expect(t, bits_eq(work_before, work), "failed init (slice) wrote work")
	full_on_handle := transmute([]f32)Slice_Hdr{rawptr(&sh), need}
	testing.expect(t, init(&sh, cfg, full_on_handle) == .Overlap, "failed-init overlap status wrong")
	testing.expect(t, bits_eq(work_before, work), "failed init (overlap) wrote work")
	_, sst := snapshot(&sh)
	testing.expect(t, sst == .Inactive, "failed inits left handle live")
	testing.expect(t, init(&sh, cfg, work) == .Ok, "init after failures failed")
	testing.expect(t, deinit(&sh) == .Ok, "deinit after failures")
	testing.expect(t, bits_eq(work_before, work) == false, "successful init must clear used work")
}

@(test)
process_flush_edge_precedence :: proc(t: ^testing.T) {
	cfg := Config{frame = 64, osamp = 4, shift = 1.25, sample_rate = 44100}
	sh, work := make_shifter(t, cfg)
	defer destroy_shifter(&sh, work)
	sig := tone_samples(256, 220)
	defer delete(sig)
	out := make([]f32, 256)
	defer delete(out)
	_, _, _ = process(&sh, sig[:10], out[:10])
	snap0, _ := snapshot(&sh)
	// Live zero-length process with nil slices is an Ok no-op.
	{
		w, h, st := process(&sh, nil, nil)
		snap1, _ := snapshot(&sh)
		testing.expect(t, w == 0 && h == 0 && st == .Ok && snap1.slot == snap0.slot && snap1.dirty == snap0.dirty, "nil empty process on live shifter not Ok no-op")
	}
	// Bad_Slice precedes Length (forged nil input, mismatched lengths).
	{
		badin := transmute([]f32)Slice_Hdr{nil, 8}
		w, h, st := process(&sh, badin, out[:4])
		testing.expect(t, w == 0 && h == 0 && st == .Bad_Slice, "Bad_Slice must precede Length")
	}
	// Misaligned output slice is Bad_Slice.
	{
		misout := transmute([]f32)Slice_Hdr{rawptr(uintptr(raw_data(out)) + 1), 8}
		_, _, st := process(&sh, sig[:8], misout)
		testing.expect(t, st == .Bad_Slice, "misaligned output not Bad_Slice")
	}
	// Endpoint overflow is Overflow before any sample is touched.
	// The pointer is the largest aligned address <= max(uintptr), so
	// the earlier misaligned (Bad_Slice) check passes and the endpoint
	// overflow is what fires.
	{
		endbad := transmute([]f32)Slice_Hdr{rawptr((max(uintptr) / uintptr(align_of(f32))) * uintptr(align_of(f32))), 4}
		_, _, st := process(&sh, endbad, out[:4])
		testing.expect(t, st == .Overflow, "endpoint overflow input not Overflow")
	}
	// Handle used as the input slice is Overlap.
	{
		handle_inp := transmute([]f32)Slice_Hdr{rawptr(&sh), 8}
		_, _, st := process(&sh, handle_inp, out[:8])
		testing.expect(t, st == .Overlap, "handle input not Overlap")
	}
	snap2, _ := snapshot(&sh)
	testing.expect(t, snap2.slot == snap0.slot && snap2.dirty == snap0.dirty, "edge errors mutated state")
	// Flush edges: nil on dirty is Short_Output; misaligned and
	// endpoint-overflow outputs are slice errors; state survives all.
	p, _ := pending(&sh)
	testing.expect(t, p > 16, "edge flush setup pending")
	{
		w, h, st := flush(&sh, nil)
		testing.expect(t, w == 0 && h == 0 && st == .Short_Output, "nil flush on dirty not Short_Output")
		misf := transmute([]f32)Slice_Hdr{rawptr(uintptr(raw_data(out)) + 1), p}
		_, _, st2 := flush(&sh, misf)
		testing.expect(t, st2 == .Bad_Slice, "misaligned flush output not Bad_Slice")
		endbadf := transmute([]f32)Slice_Hdr{rawptr((max(uintptr) / uintptr(align_of(f32))) * uintptr(align_of(f32))), p}
		_, _, st3 := flush(&sh, endbadf)
		testing.expect(t, st3 == .Overflow, "endpoint flush output not Overflow")
		snap3, _ := snapshot(&sh)
		testing.expect(t, snap3.slot == snap0.slot && snap3.dirty == snap0.dirty, "flush edge errors mutated state")
	}
	// Clean flush: nil is Ok zero; work-overlapping output is Overlap
	// (the overlap check precedes the zero-need fast path).
	testing.expect(t, reset(&sh) == .Ok, "edge reset")
	{
		w, h, st := flush(&sh, nil)
		testing.expect(t, w == 0 && h == 0 && st == .Ok, "nil clean flush not Ok")
		_, _, st2 := flush(&sh, work[:4])
		testing.expect(t, st2 == .Overlap, "clean flush overlap not Overlap")
	}
	// After deinit every operation except deinit itself is Inactive.
	testing.expect(t, deinit(&sh) == .Ok, "edge deinit")
	{
		_, _, stp := process(&sh, sig[:4], out[:4])
		_, _, stf := flush(&sh, out[:4])
		testing.expect(t, stp == .Inactive && stf == .Inactive, "post-deinit process/flush not Inactive")
		testing.expect(t, reset(&sh) == .Inactive, "post-deinit reset not Inactive")
		_, stl := latency(&sh)
		_, sts := snapshot(&sh)
		pen, stpen := pending(&sh)
		testing.expect(t, stl == .Inactive && sts == .Inactive && pen == 0 && stpen == .Inactive, "post-deinit queries not Inactive")
		testing.expect(t, deinit(&sh) == .Ok, "second deinit not Ok")
	}
}

expect_replay_state :: proc(t: ^testing.T, sh: ^Shifter, slot: int, dirty: bool, pend: int, lat: int) {
	snap, sst := snapshot(sh)
	p, pst := pending(sh)
	l, lst := latency(sh)
	testing.expect(t, sst == .Ok && pst == .Ok && lst == .Ok && snap.slot == slot && snap.dirty == dirty && p == pend && l == lat, "replay state diverged from expectation")
}

@(test)
replay_quint_directed :: proc(t: ^testing.T) {
	// Directed replay of the Quint stream.qnt recovery sequence plus a
	// flush-capacity sweep at the drive config (N=8, D=2, H=4, L=4).
	// Expected slot/dirty/pending are written out per step from the
	// tick rules; every error step is checked atomic against a work
	// clone and an output canary.
	cfg := Config{frame = 8, osamp = 2, shift = 1, sample_rate = 44100}
	sh, work := make_shifter(t, cfg)
	defer destroy_shifter(&sh, work)
	inp := make([]f32, 16)
	defer delete(inp)
	for i in 0 ..< len(inp) {
		inp[i] = f32(i % 5 - 2) * 0.2
	}
	out := make([]f32, 32)
	defer delete(out)
	expect_replay_state(t, &sh, 0, false, 0, 4)
	// process(5) -> slot 1, dirty, pending 15.
	_, hops, st := process(&sh, inp[:5], out[:5])
	testing.expect(t, st == .Ok && hops == 1, "directed process(5) wrong")
	expect_replay_state(t, &sh, 1, true, 15, 4)
	// Caps 0, 11-14: all short of 15, all atomic.
	{
		work_before := clone_f32(work)
		defer delete(work_before)
		for capv in ([5]int{0, 11, 12, 13, 14}) {
			fill_canary(out, 0.777)
			w, hh, fst := flush(&sh, out[:capv])
			testing.expect(t, w == 0 && hh == 0 && fst == .Short_Output, "directed short flush status wrong")
			testing.expect(t, bits_eq(work_before, work), "directed short flush wrote work")
			testing.expect(t, transmute(u32)out[0] == transmute(u32)f32(0.777), "directed short flush wrote output")
			expect_replay_state(t, &sh, 1, true, 15, 4)
		}
		// Cap 16 succeeds, writes exactly 15, suffix canary intact.
		fill_canary(out, 0.777)
		w, hh, fst := flush(&sh, out[:16])
		testing.expect(t, fst == .Ok && w == 15 && hh == 4, "directed cap-16 flush wrong")
		testing.expect(t, transmute(u32)out[15] == transmute(u32)f32(0.777), "directed flush wrote past pending")
		expect_replay_state(t, &sh, 0, false, 0, 4)
	}
	// recoveryTest: process(3), bad, short, process(10), flush(14/15).
	_, hops, st = process(&sh, inp[:3], out[:3])
	testing.expect(t, st == .Ok && hops == 0, "directed process(3) wrong")
	expect_replay_state(t, &sh, 3, true, 13, 4)
	{
		bad5 := make([]f32, 5)
		defer delete(bad5)
		copy(bad5, inp[:5])
		bad5[4] = nan_f32()
		work_before := clone_f32(work)
		defer delete(work_before)
		fill_canary(out, 0.777)
		w, hh, bst := process(&sh, bad5, out[:5])
		testing.expect(t, w == 0 && hh == 0 && bst == .Nonfinite, "directed bad step not Nonfinite")
		testing.expect(t, bits_eq(work_before, work), "directed bad step wrote work")
		testing.expect(t, transmute(u32)out[0] == transmute(u32)f32(0.777), "directed bad step wrote output")
		expect_replay_state(t, &sh, 3, true, 13, 4)
		_, _, sst := process(&sh, inp[:5], out[:4])
		testing.expect(t, sst == .Length, "directed short step not Length")
		testing.expect(t, bits_eq(work_before, work), "directed short step wrote work")
		expect_replay_state(t, &sh, 3, true, 13, 4)
	}
	_, hops, st = process(&sh, inp[:10], out[:10])
	testing.expect(t, st == .Ok && hops == 3, "directed process(10) hops wrong")
	expect_replay_state(t, &sh, 1, true, 15, 4)
	_, _, st = flush(&sh, out[:14])
	testing.expect(t, st == .Short_Output, "directed flush(14) not short")
	expect_replay_state(t, &sh, 1, true, 15, 4)
	fw, fh, fst15 := flush(&sh, out[:15])
	testing.expect(t, fst15 == .Ok && fw == 15 && fh == 4, "directed flush(15) wrong")
	expect_replay_state(t, &sh, 0, false, 0, 4)
	cw, ch, cst := flush(&sh, out[:0])
	testing.expect(t, cst == .Ok && cw == 0 && ch == 0, "directed clean flush(0) wrong")
	expect_replay_state(t, &sh, 0, false, 0, 4)
	_, hops, st = process(&sh, inp[:4], out[:4])
	testing.expect(t, st == .Ok && hops == 1, "directed process(4) hops wrong")
	expect_replay_state(t, &sh, 0, true, 12, 4)
	_, hops, st = process(&sh, inp[:0], out[:0])
	testing.expect(t, st == .Ok && hops == 0, "directed process(0) wrong")
	expect_replay_state(t, &sh, 0, true, 12, 4)
	_, hops, st = process(&sh, inp[:1], out[:1])
	testing.expect(t, st == .Ok && hops == 0, "directed process(1) wrong")
	expect_replay_state(t, &sh, 1, true, 15, 4)
	testing.expect(t, reset(&sh) == .Ok, "directed reset failed")
	expect_replay_state(t, &sh, 0, false, 0, 4)
}

@(test)
allocation_failure_all_paths :: proc(t: ^testing.T) {
	// With both context allocators failing, every public path (init,
	// reinit, process success and every error status, flush short /
	// overlap / success, reset, queries, inactive ops, deinit and
	// reinit) still behaves correctly and makes zero allocator calls.
	cfg := Config{frame = 128, osamp = 4, shift = 1.5, sample_rate = 44100}
	need, _ := required(cfg)
	work := make([]f32, need)
	defer delete(work)
	sig := tone_samples(256, 220)
	defer delete(sig)
	bad := clone_f32(sig[:64])
	defer delete(bad)
	bad[63] = nan_f32()
	out := make([]f32, 4096)
	defer delete(out)
	sh0: Shifter
	zero: Shifter
	counter := Smb_Counter{base = context.allocator, fail_alloc = true}
	old_a := context.allocator
	old_t := context.temp_allocator
	context.allocator = mem.Allocator{procedure = smb_counting_proc, data = &counter}
	context.temp_allocator = mem.Allocator{procedure = smb_counting_proc, data = &counter}
	ok := true
	if init(&sh0, cfg, work) != .Ok {
		ok = false
	}
	if init(&sh0, cfg, work) != .Already_Live {
		ok = false
	}
	if _, _, st := process(&sh0, sig[:64], out[:64]); st != .Ok {
		ok = false
	}
	if _, _, st := process(&sh0, sig[:8], sig[:8]); st != .Overlap {
		ok = false
	}
	if _, _, st := process(&sh0, sig[:8], out[:7]); st != .Length {
		ok = false
	}
	if _, _, st := process(&sh0, bad, out[:64]); st != .Nonfinite {
		ok = false
	}
	badin := transmute([]f32)Slice_Hdr{nil, 4}
	if _, _, st := process(&sh0, badin, out[:4]); st != .Bad_Slice {
		ok = false
	}
	p, pst := pending(&sh0)
	if pst != .Ok || p <= 1 {
		ok = false
	}
	if _, _, st := flush(&sh0, out[:1]); st != .Short_Output {
		ok = false
	}
	if _, _, st := flush(&sh0, work[:p]); st != .Overlap {
		ok = false
	}
	if _, _, st := flush(&sh0, out); st != .Ok {
		ok = false
	}
	if st := reset(&sh0); st != .Ok {
		ok = false
	}
	if _, _, st := process(&zero, sig[:4], out[:4]); st != .Inactive {
		ok = false
	}
	if _, _, st := flush(&zero, out[:4]); st != .Inactive {
		ok = false
	}
	if st := reset(&zero); st != .Inactive {
		ok = false
	}
	if _, st := snapshot(&zero); st != .Inactive {
		ok = false
	}
	if _, st := latency(&zero); st != .Inactive {
		ok = false
	}
	if _, st := pending(&zero); st != .Inactive {
		ok = false
	}
	if st := deinit(&sh0); st != .Ok {
		ok = false
	}
	if init(&sh0, cfg, work) != .Ok {
		ok = false
	}
	if st := deinit(&sh0); st != .Ok {
		ok = false
	}
	if st := deinit(nil); st != .Ok {
		ok = false
	}
	context.allocator = old_a
	context.temp_allocator = old_t
	testing.expect(t, ok, "operation failed under failing caller allocators")
	testing.expect(t, counter.calls == 0, "production allocated on some path")
}

@(test)
numerical_analytic_oracles :: proc(t: ^testing.T) {
	// Hand-computed DFTs at the smallest frames (independent of any
	// DFT loop): N=2 and N=4 literal expected spectra.
	{
		buf2 := make([]f32, 4)
		defer delete(buf2)
		buf2[0] = 0.5
		buf2[2] = -0.25
		fft_transform(buf2, 2, -1)
		exp2_re := [2]f64{0.25, 0.75}
		for k in 0 ..< 2 {
			er := f64(buf2[2 * k]) - exp2_re[k]
			ei := f64(buf2[2 * k + 1])
			if er < 0 {
				er = -er
			}
			if ei < 0 {
				ei = -ei
			}
			testing.expect(t, er < 0.01 && ei < 0.01, "N=2 FFT spectrum wrong")
		}
		buf4 := make([]f32, 8)
		defer delete(buf4)
		xs4 := [4]f32{0.5, -0.25, 0.125, 0.75}
		for j in 0 ..< 4 {
			buf4[2 * j] = xs4[j]
		}
		fft_transform(buf4, 4, -1)
		exp4_re := [4]f64{1.125, 0.375, 0.125, 0.375}
		exp4_im := [4]f64{0, 1.0, 0, -1.0}
		for k in 0 ..< 4 {
			er := f64(buf4[2 * k]) - exp4_re[k]
			ei := f64(buf4[2 * k + 1]) - exp4_im[k]
			if er < 0 {
				er = -er
			}
			if ei < 0 {
				ei = -ei
			}
			testing.expect(t, er < 0.02 && ei < 0.02, "N=4 FFT spectrum wrong")
		}
	}
	// A bin-centered cosine has energy only in bins k and N-k, each
	// of magnitude N*amp/2 (analytic, no DFT table).
	{
		n := 32
		buf := make([]f32, 2 * n)
		defer delete(buf)
		for j in 0 ..< n {
			buf[2 * j] = f32(0.5 * math.cos(2.0 * math.PI * 3.0 * f64(j) / f64(n)))
		}
		fft_transform(buf, n, -1)
		for k in 0 ..< n {
			mag := math.sqrt(f64(buf[2 * k]) * f64(buf[2 * k]) + f64(buf[2 * k + 1]) * f64(buf[2 * k + 1]))
			if k == 3 || k == n - 3 {
				testing.expect(t, mag > 7.9 && mag < 8.1, "cosine peak bin magnitude wrong")
			} else {
				testing.expect(t, mag < 0.1, "cosine energy leaked outside peak bins")
			}
		}
	}
	// Parseval for the unnormalized FFT: sum |X|^2 == N * sum |x|^2.
	{
		n := 64
		buf := make([]f32, 2 * n)
		defer delete(buf)
		sum_x := 0.0
		for j in 0 ..< n {
			v := 0.6 * math.sin(f64(j) * 1.7 + 0.3) + 0.2 * math.cos(f64(j) * 0.9)
			buf[2 * j] = f32(v)
			sum_x += v * v
		}
		fft_transform(buf, n, -1)
		sum_x_big := 0.0
		for k in 0 ..< n {
			sum_x_big += f64(buf[2 * k]) * f64(buf[2 * k]) + f64(buf[2 * k + 1]) * f64(buf[2 * k + 1])
		}
		diff := sum_x_big - f64(n) * sum_x
		if diff < 0 {
			diff = -diff
		}
		testing.expect(t, diff <= 0.02 * f64(n) * sum_x, "Parseval identity violated")
	}
	// Shift 0.5 moves a bin-centered sine's dominant energy to half
	// its frequency (independent Goertzel oracle on the steady tail).
	{
		cfg := Config{frame = 1024, osamp = 4, shift = 0.5, sample_rate = 44100}
		sh, work := make_shifter(t, cfg)
		defer destroy_shifter(&sh, work)
		total := 8192
		f0 := 44100.0 * 8 / 1024
		sig := tone_samples(total, f0, 0.5)
		defer delete(sig)
		out := make([]f32, total)
		defer delete(out)
		_, _, st := process(&sh, sig, out)
		seg := out[4096:]
		p_half := goertzel_power(seg, f0 * 0.5)
		p_one := goertzel_power(seg, f0)
		p_15 := goertzel_power(seg, f0 * 1.5)
		p_three := goertzel_power(seg, f0 * 3)
		testing.expect(t, st == .Ok && p_half > 2 * p_one && p_half >= p_15 && p_half > p_three, "shift-0.5 energy is not dominant at the halved frequency")
	}
	// Boundary shifts and rates over long streams: output stays
	// finite, bounded, and not identically zero in the tail.
	for cfg in ([2]Config {
		{frame = 256, osamp = 4, shift = 0.125, sample_rate = 768000},
		{frame = 64, osamp = 4, shift = 8, sample_rate = 1},
	}) {
		sh, work := make_shifter(t, cfg)
		total := 16384
		sig := tone_samples(total, 220, 0.9)
		out := make([]f32, total)
		_, _, st := process(&sh, sig, out)
		max_abs := 0.0
		any_nonzero := false
		for i in 4096 ..< total {
			av := f64(out[i])
			if av < 0 {
				av = -av
			}
			if av > max_abs {
				max_abs = av
			}
			if av > 0 {
				any_nonzero = true
			}
		}
		testing.expect(t, st == .Ok && all_finite(out) && max_abs > 0 && max_abs < 100 && any_nonzero, "boundary-shift long stream implausible")
		delete(sig)
		delete(out)
		destroy_shifter(&sh, work)
	}
}

@(test)
helper_grids :: proc(t: ^testing.T) {
	// destination_bin over every candidate for several frame sizes:
	// accepted iff 0 <= candidate <= N/2, and the value echoes it.
	for n in ([5]int{2, 4, 16, 64, 8192}) {
		for cand in -2 ..= n / 2 + 2 {
			d, ok := destination_bin(n, cand)
			want_ok := cand >= 0 && cand <= n / 2
			testing.expect(t, ok == want_ok && (!ok || d == cand), "destination_bin grid wrong")
		}
	}
	// pair_at matches its defining formula over a dense grid.
	for k in 0 ..< 1024 {
		q0, q1 := pair_at(k)
		testing.expect(t, q0 == 2 * k && q1 == 2 * k + 1, "pair_at grid wrong")
	}
	// append_bit matches 2*j + (bit mod 2) over a dense grid.
	for j in 0 ..< 512 {
		for bit in ([4]int{0, 1, 2, 3}) {
			testing.expect(t, append_bit(j, bit) == 2 * j + bit % 2, "append_bit grid wrong")
		}
	}
	// source_slot matches h + i over a grid.
	for h in ([3]int{1, 4, 256}) {
		for i in 0 ..< 512 {
			testing.expect(t, source_slot(h, i) == h + i, "source_slot grid wrong")
		}
	}
	// butterfly_indices matches the pair formula wherever the Lean
	// bounds premise (base + 2*span <= N, lane < span) holds.
	for n in ([3]int{16, 64, 256}) {
		span := 1
		for span <= n / 2 {
			for base := 0; base + 2 * span <= n; base += span {
				for lane in 0 ..< span {
					a0, a1, b0, b1 := butterfly_indices(base, span, lane)
					testing.expect(t, a0 == 2 * (base + lane) && a1 == a0 + 1 && b0 == 2 * (base + lane + span) && b1 == b0 + 1, "butterfly grid wrong")
					testing.expect(t, a1 < b0 && b1 < 2 * n, "butterfly grid out of bounds")
				}
			}
			span *= 2
		}
	}
}

@(test)
required_formula_and_endpoint_regression :: proc(t: ^testing.T) {
	// Regression for the last verify failures (invalid_config max
	// constant and the endpoint-overflow precedence cases). The
	// required size is pinned by deriving it from the documented
	// partition formula 5N + H + 6B at every divisor, not by a
	// single hand-computed constant.
	for n in ([5]int{2, 8, 64, 1024, 8192}) {
		best := 0
		for d := 1; d <= n; d *= 2 {
			need, st := required(Config{frame = n, osamp = d, shift = 1, sample_rate = 44100})
			want := 5 * n + n / d + 6 * (n / 2 + 1)
			testing.expect(t, st == .Ok && need == want, "required size differs from partition formula")
			if need > best {
				best = need
			}
		}
		if n == 8192 {
			testing.expect(t, best == 73734, "max required over osamp divisors wrong")
		}
	}
	h8192, _ := required(Config{frame = 8192, osamp = 8192, shift = 1, sample_rate = 44100})
	testing.expect(t, h8192 == 5 * 8192 + 1 + 6 * 4097, "required at frame 8192 osamp 8192 wrong")
	// Endpoint overflow on the process output slice (the input and
	// flush-output positions are pinned in
	// process_flush_edge_precedence): the largest aligned address
	// at or below max(uintptr) passes the misaligned check, so the
	// endpoint Overflow fires before any sample is touched.
	{
		sh, work := make_shifter(t, Config{frame = 64, osamp = 4, shift = 1, sample_rate = 44100})
		defer destroy_shifter(&sh, work)
		sig := tone_samples(64, 220)
		defer delete(sig)
		keep := make([]f32, 8)
		defer delete(keep)
		copy(keep, sig[:8])
		out := make([]f32, 64)
		defer delete(out)
		_, _, _ = process(&sh, sig[:10], out[:10])
		snap0, _ := snapshot(&sh)
		endbad := transmute([]f32)Slice_Hdr{rawptr((max(uintptr) / uintptr(align_of(f32))) * uintptr(align_of(f32))), 8}
		w, hops, st := process(&sh, sig[:8], endbad)
		testing.expect(t, w == 0 && hops == 0 && st == .Overflow, "endpoint overflow output not Overflow")
		snap1, _ := snapshot(&sh)
		testing.expect(t, snap1.slot == snap0.slot && snap1.dirty == snap0.dirty, "endpoint overflow mutated state")
		testing.expect(t, bits_eq(keep, sig[:8]), "endpoint overflow mutated input")
	}
}

// Recovery coverage: an atomic error on a dirty stream followed by
// reset must reproduce a fresh stream bitwise (atomicity plus the
// documented reset semantics), for each error kind, including under
// failing caller allocators.
@(test)
reset_after_error_recovers_fresh :: proc(t: ^testing.T) {
	cfg := Config{frame = 256, osamp = 4, shift = 1.5, sample_rate = 44100}
	sig := tone_samples(512, 220)
	defer delete(sig)
	fresh := run_partition(t, cfg, sig, 0)
	defer delete(fresh)
	sh, work := make_shifter(t, cfg)
	defer destroy_shifter(&sh, work)
	out := make([]f32, 512)
	defer delete(out)
	err_out := make([]f32, 64)
	defer delete(err_out)
	bad_nan := clone_f32(sig[:64])
	defer delete(bad_nan)
	bad_nan[63] = nan_f32()
	bad_range := clone_f32(sig[:64])
	defer delete(bad_range)
	bad_range[63] = f32(1.5)
	want := [4]Status{.Nonfinite, .Sample_Range, .Length, .Short_Output}
	for kind in 0 ..< 4 {
		_, _, _ = process(&sh, sig[:100], out[:100])
		est := Status.Ok
		switch kind {
		case 0:
			_, _, est = process(&sh, bad_nan, err_out)
		case 1:
			_, _, est = process(&sh, bad_range, err_out)
		case 2:
			_, _, est = process(&sh, sig[:32], err_out[:31])
		case 3:
			_, _, est = flush(&sh, err_out[:1])
		}
		testing.expect(t, est == want[kind], "error kind status wrong before reset")
		testing.expect(t, reset(&sh) == .Ok, "reset after error failed")
		snap_r, sst_r := snapshot(&sh)
		pend_r, pst_r := pending(&sh)
		testing.expect(t, sst_r == .Ok && pst_r == .Ok && snap_r.slot == 0 && !snap_r.dirty && pend_r == 0, "reset after error not clean")
		w_r, _, st_r := process(&sh, sig, out)
		testing.expect(t, st_r == .Ok && w_r == 512, "post-error-reset process failed")
		testing.expect(t, bits_eq(out, fresh), "post-error-reset stream differs from fresh")
	}
	// Same recovery under failing caller allocators: reset and the
	// following process/short-flush make zero allocator calls.
	{
		_, _, _ = process(&sh, sig[:100], out[:100])
		_, _, est2 := process(&sh, bad_nan, err_out)
		counter := Smb_Counter{base = context.allocator, fail_alloc = true}
		ok_meas := est2 == .Nonfinite
		old_a := context.allocator
		old_t := context.temp_allocator
		context.allocator = mem.Allocator{procedure = smb_counting_proc, data = &counter}
		context.temp_allocator = mem.Allocator{procedure = smb_counting_proc, data = &counter}
		if reset(&sh) != .Ok {
			ok_meas = false
		}
		if w2, _, st2 := process(&sh, sig[:128], out[:128]); st2 != .Ok || w2 != 128 {
			ok_meas = false
		}
		if _, _, st3 := flush(&sh, err_out[:1]); st3 != .Short_Output {
			ok_meas = false
		}
		context.allocator = old_a
		context.temp_allocator = old_t
		testing.expect(t, ok_meas, "reset-after-error recovery failed under failing allocators")
		testing.expect(t, counter.calls == 0, "recovery path allocated")
	}
	testing.expect(t, reset(&sh) == .Ok, "final reset failed")
	_, _, _ = process(&sh, sig, out)
	testing.expect(t, bits_eq(out, fresh), "final recovered stream differs from fresh")
}

// Empty-span and slice-edge counterexamples plus cross-instance
// isolation: an empty slice never overlaps and is never Bad_Slice,
// even at a misaligned or handle address (validate_slice skips the
// nil/alignment check at length zero and slice_overlaps_span reports
// no overlap); a negative-length output or flush slice is Bad_Slice
// before Length/Short_Output (only the negative input position was
// pinned before); live queries make zero allocator calls under
// failing caller allocators; and resetting/flushing one instance
// leaves a second interleaved instance's stream bitwise intact.
@(test)
empty_span_and_cross_instance_edges :: proc(t: ^testing.T) {
	cfg := Config{frame = 64, osamp = 4, shift = 1.5, sample_rate = 44100}
	sh, work := make_shifter(t, cfg)
	defer destroy_shifter(&sh, work)
	sig := tone_samples(128, 220)
	defer delete(sig)
	out := make([]f32, 128)
	defer delete(out)
	// Dirty the stream: slot 10, pending well above zero (H=16).
	_, _, _ = process(&sh, sig[:10], out[:10])
	snap0, _ := snapshot(&sh)
	pend0, _ := pending(&sh)
	testing.expect(t, snap0.slot == 10 && snap0.dirty && pend0 > 0, "edge setup state wrong")
	// Empty forged slices: misaligned data and the handle address
	// itself are Ok no-ops for process (empty never overlaps).
	{
		mis_empty := transmute([]f32)Slice_Hdr{rawptr(uintptr(raw_data(sig)) + 1), 0}
		w, hops, st := process(&sh, mis_empty, out[:0])
		snap1, _ := snapshot(&sh)
		testing.expect(t, w == 0 && hops == 0 && st == .Ok && snap1.slot == snap0.slot && snap1.dirty == snap0.dirty, "empty misaligned input not Ok no-op")
		handle_empty := transmute([]f32)Slice_Hdr{rawptr(&sh), 0}
		w, hops, st = process(&sh, sig[:0], handle_empty)
		testing.expect(t, w == 0 && hops == 0 && st == .Ok, "empty handle-address output not Ok no-op")
		w, hops, st = process(&sh, handle_empty, out[:0])
		testing.expect(t, w == 0 && hops == 0 && st == .Ok, "empty handle-address input not Ok no-op")
	}
	// Empty misaligned flush output on a dirty stream is
	// Short_Output, not Bad_Slice; on a clean stream it is Ok.
	{
		mis_empty := transmute([]f32)Slice_Hdr{rawptr(uintptr(raw_data(out)) + 1), 0}
		w, hops, st := flush(&sh, mis_empty)
		testing.expect(t, w == 0 && hops == 0 && st == .Short_Output, "empty misaligned dirty flush not Short_Output")
		testing.expect(t, reset(&sh) == .Ok, "edge reset failed")
		w, hops, st = flush(&sh, mis_empty)
		testing.expect(t, w == 0 && hops == 0 && st == .Ok, "empty misaligned clean flush not Ok")
	}
	// Negative-length output and flush slices are Bad_Slice (for
	// flush, before Short_Output on a dirty stream).
	{
		_, _, _ = process(&sh, sig[:10], out[:10])
		neg_out := transmute([]f32)Slice_Hdr{raw_data(out), -4}
		w, hops, st := process(&sh, sig[:4], neg_out)
		testing.expect(t, w == 0 && hops == 0 && st == .Bad_Slice, "negative output not Bad_Slice")
		w, hops, st = flush(&sh, neg_out)
		testing.expect(t, w == 0 && hops == 0 && st == .Bad_Slice, "negative flush output not Bad_Slice")
		snap2, _ := snapshot(&sh)
		pend2, _ := pending(&sh)
		testing.expect(t, snap2.slot == snap0.slot && snap2.dirty == snap0.dirty && pend2 == pend0, "negative slice errors mutated state")
	}
	// Live queries (required, latency, snapshot, pending) succeed
	// with zero allocator calls under failing caller allocators.
	{
		counter := Smb_Counter{base = context.allocator, fail_alloc = true}
		old_a := context.allocator
		old_t := context.temp_allocator
		context.allocator = mem.Allocator{procedure = smb_counting_proc, data = &counter}
		context.temp_allocator = mem.Allocator{procedure = smb_counting_proc, data = &counter}
		q_ok := true
		need_q, need_st := required(cfg)
		lat_q, lat_st := latency(&sh)
		_, snap_st := snapshot(&sh)
		pend_q, pend_st := pending(&sh)
		if need_st != .Ok || need_q <= 0 || lat_st != .Ok || lat_q != 48 || snap_st != .Ok || pend_st != .Ok || pend_q != pend0 {
			q_ok = false
		}
		context.allocator = old_a
		context.temp_allocator = old_t
		testing.expect(t, q_ok, "live query failed under failing allocators")
		testing.expect(t, counter.calls == 0, "live query allocated")
	}
	// Cross-instance isolation: dirty a second shifter, then reset
	// and flush the first; the second must continue bitwise.
	{
		fresh := run_partition(t, cfg, sig, 0)
		defer delete(fresh)
		sh2, work2 := make_shifter(t, cfg)
		defer destroy_shifter(&sh2, work2)
		out2 := make([]f32, 128)
		defer delete(out2)
		_, _, _ = process(&sh2, sig, out2)
		testing.expect(t, bits_eq(out2, fresh), "second instance fresh stream wrong")
		_, _, _ = process(&sh2, sig[:37], out2[:37])
		snap_b, _ := snapshot(&sh2)
		pend_b, _ := pending(&sh2)
		testing.expect(t, reset(&sh) == .Ok, "cross-instance reset of first failed")
		flush_buf := make([]f32, 256)
		defer delete(flush_buf)
		_, _, fst_a := flush(&sh, flush_buf)
		testing.expect(t, fst_a == .Ok, "cross-instance flush of first failed")
		snap_b2, _ := snapshot(&sh2)
		pend_b2, _ := pending(&sh2)
		testing.expect(t, snap_b2.slot == snap_b.slot && snap_b2.dirty == snap_b.dirty && pend_b2 == pend_b, "reset/flush of one instance disturbed the other")
		_, _, _ = process(&sh2, sig, out2)
		// sh2 was dirtied by the 37-sample prefix, so reset it and
		// confirm it then reproduces the fresh stream bitwise.
		testing.expect(t, reset(&sh2) == .Ok, "second instance reset failed")
		_, _, st2 := process(&sh2, sig, out2)
		testing.expect(t, st2 == .Ok && bits_eq(out2, fresh), "second instance stream after neighbour reset wrong")
	}
}

// Exhaustive pending/hop sweep: after every single-sample call (not
// just the sampled steps of model_replay_accounting), the snapshot
// slot, dirty flag, per-call hop count and exact pending are checked
// against values re-derived here from the tick rules. Covers the
// H=1 corner (slot always 0, pad always 0, one hop per sample) and
// the L=0 corner as well as a mid-range config, through three full
// hop cycles so dirty-at-slot-0 pending is exercised repeatedly.
// A second phase checks multi-sample block hop counts.
@(test)
pending_and_hops_exhaustive_sweep :: proc(t: ^testing.T) {
	zin_sweep := make([]f32, 128)
	defer delete(zin_sweep)
	zout_sweep := make([]f32, 128)
	defer delete(zout_sweep)
	cfgs_sweep := [3]Config{
		{frame = 64, osamp = 4, shift = 1, sample_rate = 44100},
		{frame = 16, osamp = 16, shift = 1, sample_rate = 44100},
		{frame = 16, osamp = 1, shift = 1, sample_rate = 44100},
	}
	for cfg_s in cfgs_sweep {
		n_s := cfg_s.frame
		h_s := cfg_s.frame / cfg_s.osamp
		l_s := n_s - h_s
		sh_s, work_s := make_shifter(t, cfg_s)
		lat_s, lat_st_s := latency(&sh_s)
		pend0_s, pend0_st_s := pending(&sh_s)
		snap0_s, snap0_st_s := snapshot(&sh_s)
		testing.expect(t, lat_st_s == .Ok && lat_s == l_s && pend0_st_s == .Ok && pend0_s == 0 && snap0_st_s == .Ok && snap0_s.slot == 0 && !snap0_s.dirty, "sweep clean state wrong")
		total_s := 0
		for total_s < 3 * h_s + 3 {
			total_s += 1
			w_s, hops_s, st_s := process(&sh_s, zin_sweep[:1], zout_sweep[:1])
			slot_s := total_s % h_s
			pend_exp_s := l_s + n_s
			if slot_s != 0 {
				pend_exp_s += h_s - slot_s
			}
			hop_exp_s := 0
			if slot_s == 0 {
				hop_exp_s = 1
			}
			snap_s, _ := snapshot(&sh_s)
			pend_s, _ := pending(&sh_s)
			testing.expect(t, st_s == .Ok && w_s == 1 && hops_s == hop_exp_s && snap_s.slot == slot_s && snap_s.dirty && pend_s == pend_exp_s, "sweep per-sample state wrong")
		}
		destroy_shifter(&sh_s, work_s)
	}
	// Multi-sample blocks: hops == (slot_before + n) / H and the
	// resulting slot/pending follow from the same tick rules.
	{
		cfg_b := Config{frame = 64, osamp = 4, shift = 1.25, sample_rate = 44100}
		sh_b, work_b := make_shifter(t, cfg_b)
		defer destroy_shifter(&sh_b, work_b)
		sizes_b := [8]int{0, 1, 5, 16, 17, 33, 64, 3}
		slot_b := 0
		total_b := 0
		for sz_b in sizes_b {
			hop_exp_b := (slot_b + sz_b) / 16
			w_b, hops_b, st_b := process(&sh_b, zin_sweep[:sz_b], zout_sweep[:sz_b])
			slot_b = (slot_b + sz_b) % 16
			total_b += sz_b
			pend_exp_b := 0
			if total_b > 0 {
				pend_exp_b = 48 + 64
				if slot_b != 0 {
					pend_exp_b += 16 - slot_b
				}
			}
			snap_b, _ := snapshot(&sh_b)
			pend_b, _ := pending(&sh_b)
			testing.expect(t, st_b == .Ok && w_b == sz_b && hops_b == hop_exp_b && snap_b.slot == slot_b && snap_b.dirty == (total_b > 0) && pend_b == pend_exp_b, "sweep block state wrong")
		}
	}
}

// Flush retry after atomic flush errors: a work-overlapping
// sufficient flush (Overlap), a one-short flush (Short_Output) and
// a nil flush (Short_Output) on a dirty stream must each leave
// state, work and the output canary untouched, and the following
// successful flush must match the explicit zero-extension oracle
// bitwise (prefix outputs and tail), report the hop count derived
// from the starting slot, write only the pending prefix, and
// leave the shifter clean for a fresh stream.
@(test)
flush_retry_after_errors_matches_zero_extension :: proc(t: ^testing.T) {
	cfg_f := Config{frame = 64, osamp = 4, shift = 1.5, sample_rate = 44100}
	sig_f := tone_samples(37, 330)
	defer delete(sig_f)
	sh_f, work_f := make_shifter(t, cfg_f)
	defer destroy_shifter(&sh_f, work_f)
	out_f := make([]f32, 37)
	defer delete(out_f)
	_, _, _ = process(&sh_f, sig_f, out_f)
	snap_f0, _ := snapshot(&sh_f)
	pend_f, _ := pending(&sh_f)
	testing.expect(t, snap_f0.slot == 5 && snap_f0.dirty && pend_f == 123, "retry flush setup wrong")
	work_before_f := clone_f32(work_f)
	defer delete(work_before_f)
	tail_f := make([]f32, pend_f + 8)
	defer delete(tail_f)
	fill_canary(tail_f, 0.777)
	tail_before_f := clone_f32(tail_f)
	defer delete(tail_before_f)
	w_f, hops_f, st_f := flush(&sh_f, work_f[:pend_f])
	testing.expect(t, w_f == 0 && hops_f == 0 && st_f == .Overlap, "sufficient overlapping flush not Overlap")
	w_f, hops_f, st_f = flush(&sh_f, tail_f[:pend_f - 1])
	testing.expect(t, w_f == 0 && hops_f == 0 && st_f == .Short_Output, "short flush not Short_Output")
	w_f, hops_f, st_f = flush(&sh_f, nil)
	testing.expect(t, w_f == 0 && hops_f == 0 && st_f == .Short_Output, "nil dirty flush not Short_Output")
	snap_f1, _ := snapshot(&sh_f)
	pend_f1, _ := pending(&sh_f)
	testing.expect(t, snap_f1.slot == snap_f0.slot && snap_f1.dirty == snap_f0.dirty && pend_f1 == pend_f, "failed flushes mutated state")
	testing.expect(t, bits_eq(work_before_f, work_f) && bits_eq(tail_before_f, tail_f), "failed flushes mutated work or output")
	hops_exp_f := (snap_f0.slot + pend_f) / 16
	w_f, hops_f, st_f = flush(&sh_f, tail_f)
	testing.expect(t, st_f == .Ok && w_f == pend_f && hops_f == hops_exp_f, "retry flush after errors wrong")
	suffix_ok_f := true
	for i_f in pend_f ..< len(tail_f) {
		if tail_f[i_f] != 0.777 {
			suffix_ok_f = false
		}
	}
	testing.expect(t, suffix_ok_f, "flush wrote past pending prefix")
	snap_f2, _ := snapshot(&sh_f)
	pend_f2, _ := pending(&sh_f)
	testing.expect(t, snap_f2.slot == 0 && !snap_f2.dirty && pend_f2 == 0, "flush did not end clean")
	// Zero-extension oracle on a fresh twin stream.
	sh_o, work_o := make_shifter(t, cfg_f)
	defer destroy_shifter(&sh_o, work_o)
	out_o := make([]f32, 37)
	defer delete(out_o)
	_, _, _ = process(&sh_o, sig_f, out_o)
	zeros_o := make([]f32, pend_f)
	defer delete(zeros_o)
	tail_o := make([]f32, pend_f)
	defer delete(tail_o)
	_, _, _ = process(&sh_o, zeros_o, tail_o)
	testing.expect(t, bits_eq(out_f, out_o) && bits_eq(tail_f[:pend_f], tail_o), "retry flush differs from zero extension")
	w_f, hops_f, st_f = flush(&sh_f, nil)
	testing.expect(t, st_f == .Ok && w_f == 0 && hops_f == 0, "repeated clean flush after retry not Ok zero")
	// Post-flush stream reproduces a fresh stream bitwise.
	_, _, _ = process(&sh_f, sig_f, out_f)
	fresh_f := run_partition(t, cfg_f, sig_f, 0)
	defer delete(fresh_f)
	testing.expect(t, bits_eq(out_f, fresh_f), "post-retry-flush stream differs from fresh")
}

// Max-frame drain at the pending bound: N=8192, D=1 (H=N, L=0).
// One real sample gives slot 1, pad 8191 and pending 16383, the
// design maximum; a one-short flush must fail atomically and the
// exact flush must report 2 hops, write only the pending prefix,
// stay finite, and end clean. A 9000-sample tone stream on a twin
// shifter checks the same drain against explicit zero extension.
@(test)
max_frame_flush_at_pending_bound :: proc(t: ^testing.T) {
	cfg_mf := Config{frame = 8192, osamp = 1, shift = 1.5, sample_rate = 44100}
	{
		sh_mf, work_mf := make_shifter(t, cfg_mf)
		defer destroy_shifter(&sh_mf, work_mf)
		lat_mf, lat_st_mf := latency(&sh_mf)
		testing.expect(t, lat_st_mf == .Ok && lat_mf == 0, "max frame D=1 latency wrong")
		one_mf := make([]f32, 1)
		defer delete(one_mf)
		one_mf[0] = 0.9
		out1_mf := make([]f32, 1)
		defer delete(out1_mf)
		_, _, _ = process(&sh_mf, one_mf, out1_mf)
		pend_mf, pend_st_mf := pending(&sh_mf)
		testing.expect(t, pend_st_mf == .Ok && pend_mf == 16383, "max pending bound wrong")
		work_before_mf := clone_f32(work_mf)
		defer delete(work_before_mf)
		tail_mf := make([]f32, pend_mf + 8)
		defer delete(tail_mf)
		fill_canary(tail_mf, 0.777)
		tail_before_mf := clone_f32(tail_mf)
		defer delete(tail_before_mf)
		w_mf, hops_mf, fst_mf := flush(&sh_mf, tail_mf[:pend_mf - 1])
		testing.expect(t, w_mf == 0 && hops_mf == 0 && fst_mf == .Short_Output, "max frame short flush not Short_Output")
		snap_mf, _ := snapshot(&sh_mf)
		testing.expect(t, snap_mf.slot == 1 && snap_mf.dirty, "max frame short flush mutated state")
		testing.expect(t, bits_eq(work_before_mf, work_mf) && bits_eq(tail_before_mf, tail_mf), "max frame short flush mutated work or output")
		w_mf, hops_mf, fst_mf = flush(&sh_mf, tail_mf)
		testing.expect(t, fst_mf == .Ok && w_mf == pend_mf && hops_mf == 2, "max frame flush counts wrong")
		finite_mf := true
		for v_mf in tail_mf[:pend_mf] {
			if !is_finite_f32(v_mf) {
				finite_mf = false
			}
		}
		testing.expect(t, finite_mf, "max frame flush produced nonfinite output")
		suffix_mf := true
		for i_mf in pend_mf ..< len(tail_mf) {
			if tail_mf[i_mf] != 0.777 {
				suffix_mf = false
			}
		}
		testing.expect(t, suffix_mf, "max frame flush wrote past pending")
		snap_mf2, _ := snapshot(&sh_mf)
		pend_mf2, _ := pending(&sh_mf)
		testing.expect(t, snap_mf2.slot == 0 && !snap_mf2.dirty && pend_mf2 == 0, "max frame flush did not end clean")
		w_mf, hops_mf, fst_mf = flush(&sh_mf, nil)
		testing.expect(t, fst_mf == .Ok && w_mf == 0 && hops_mf == 0, "max frame repeated flush not Ok zero")
	}
	{
		sig_mf := tone_samples(9000, 220)
		defer delete(sig_mf)
		sh_mf, work_mf := make_shifter(t, cfg_mf)
		defer destroy_shifter(&sh_mf, work_mf)
		out_mf := make([]f32, 9000)
		defer delete(out_mf)
		_, _, _ = process(&sh_mf, sig_mf, out_mf)
		snap_mf, _ := snapshot(&sh_mf)
		pend_mf, _ := pending(&sh_mf)
		testing.expect(t, snap_mf.slot == 808 && snap_mf.dirty && pend_mf == 7384 + 8192, "max frame tone pending wrong")
		tail_mf := make([]f32, pend_mf)
		defer delete(tail_mf)
		w_mf, hops_mf, fst_mf := flush(&sh_mf, tail_mf)
		testing.expect(t, fst_mf == .Ok && w_mf == pend_mf && hops_mf == 2, "max frame tone flush counts wrong")
		sh_o, work_o := make_shifter(t, cfg_mf)
		defer destroy_shifter(&sh_o, work_o)
		out_o := make([]f32, 9000)
		defer delete(out_o)
		_, _, _ = process(&sh_o, sig_mf, out_o)
		zeros_mf := make([]f32, pend_mf)
		defer delete(zeros_mf)
		tail_o := make([]f32, pend_mf)
		defer delete(tail_o)
		_, _, _ = process(&sh_o, zeros_mf, tail_o)
		testing.expect(t, bits_eq(out_mf, out_o) && bits_eq(tail_mf, tail_o), "max frame flush differs from zero extension")
	}
}

// First-invalid-wins in the reverse direction: a Nonfinite sample
// earlier than a Sample_Range sample must report Nonfinite (the
// errors_atomic case covers range-before-NaN). Each failed call is
// checked atomic against state, work and output canaries.
@(test)
first_invalid_reverse_order :: proc(t: ^testing.T) {
	cfg_fi := Config{frame = 64, osamp = 4, shift = 1, sample_rate = 44100}
	sh_fi, work_fi := make_shifter(t, cfg_fi)
	defer destroy_shifter(&sh_fi, work_fi)
	sig_fi := tone_samples(64, 220)
	defer delete(sig_fi)
	out_fi := make([]f32, 64)
	defer delete(out_fi)
	_, _, _ = process(&sh_fi, sig_fi[:10], out_fi[:10])
	snap_fi, _ := snapshot(&sh_fi)
	work_before_fi := clone_f32(work_fi)
	defer delete(work_before_fi)
	row_fi := [5]struct {
		idx_a, idx_b: int,
		val_a, val_b: f32,
		want:         Status,
	}{
		{1, 4, nan_f32(), 2, .Nonfinite},
		{0, 2, inf_f32(), -2, .Nonfinite},
		{3, 5, neg_inf_f32(), 1.5, .Nonfinite},
		{1, 3, 2, nan_f32(), .Sample_Range},
		{2, 6, -1.5, inf_f32(), .Sample_Range},
	}
	for r_fi in row_fi {
		bad_fi := clone_f32(sig_fi)
		defer delete(bad_fi)
		bad_fi[r_fi.idx_a] = r_fi.val_a
		bad_fi[r_fi.idx_b] = r_fi.val_b
		fill_canary(out_fi, 0.777)
		out_before_fi := clone_f32(out_fi)
		defer delete(out_before_fi)
		w_fi, hops_fi, st_fi := process(&sh_fi, bad_fi, out_fi)
		testing.expect(t, w_fi == 0 && hops_fi == 0 && st_fi == r_fi.want, "reverse first-invalid status wrong")
		testing.expect(t, bits_eq(out_before_fi, out_fi), "reverse first-invalid mutated output")
		snap_after_fi, _ := snapshot(&sh_fi)
		testing.expect(t, snap_after_fi.slot == snap_fi.slot && snap_after_fi.dirty == snap_fi.dirty, "reverse first-invalid mutated state")
		testing.expect(t, bits_eq(work_before_fi, work_fi), "reverse first-invalid mutated work")
	}
}

// Partition invariance at the hop corners the mixed-config test
// does not reach: H=1 (osamp == frame, L = N-1) and L=0 (osamp=1).
// Single-block, 1-sample, uniform-256 and uneven partitions must
// be bitwise identical, with nonzero output energy past latency.
@(test)
partition_h1_and_l0_corners :: proc(t: ^testing.T) {
	sig_lz := tone_samples(512, 330, 0.4)
	defer delete(sig_lz)
	cfgs_lz := [3]Config{
		{frame = 32, osamp = 32, shift = 1.5, sample_rate = 44100},
		{frame = 16, osamp = 1, shift = 0.75, sample_rate = 44100},
		{frame = 64, osamp = 64, shift = 2, sample_rate = 44100},
	}
	for cfg_lz in cfgs_lz {
		single_lz := run_partition(t, cfg_lz, sig_lz, 0)
		defer delete(single_lz)
		for mode_lz in 1 ..< 4 {
			got_lz := run_partition(t, cfg_lz, sig_lz, mode_lz)
			testing.expect(t, bits_eq(single_lz, got_lz), "corner partition outputs differ")
			delete(got_lz)
		}
		energy_lz := 0.0
		for v_lz in single_lz[cfg_lz.frame:] {
			energy_lz += f64(v_lz) * f64(v_lz)
		}
		testing.expect(t, energy_lz > 0.001, "corner partition output lacks energy")
	}
}
