package main

// External verification harness for the pitch package. This program is
// not part of the production package: check.py drives it for fixture
// parity, Quint ITF replay and release timings. Modes:
//   fixture                      stimulus + FNV + compute/push partitions
//   replay <protocol-file>       replay one converted Quint trace
//   bench                        measured compute/push timings
import pitch ".."
import "core:fmt"
import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:mem"
import "core:time"

fail :: proc(format: string, args: ..any) -> int {
	fmt.printf("FAIL ")
	fmt.printf(format, ..args)
	fmt.printf("\n")
	return 1
}

parse_int_strict :: proc(text: string, step: int, field: string) -> (int, bool) {
	v, ok := strconv.parse_int(text)
	if !ok {
		fail("replay step=%d field=%s unparseable=%q", step, field, text)
		return 0, false
	}
	return v, true
}

free_harness_storage :: proc(s: pitch.Storage) {
	delete(s.ring)
	delete(s.sam)
	delete(s.distances)
	delete(s.mins)
	delete(s.maxs)
}

xorshift32 :: proc(state: ^u32) -> u32 {
	x := state^
	x ~= x << 13
	x ~= x >> 17
	x ~= x << 5
	state^ = x
	return x
}

parabolic :: proc(p: f64) -> f64 {
	x := 2.0 * p - 1.0
	return 4.0 * x * (1.0 - math.abs(x))
}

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
		noise := f64(xorshift32(&state)) / 4294967296.0 * 2.0 - 1.0
		out[n] = f32(0.3 * parabolic(phase) + 0.15 * parabolic(q) + 0.05 * noise)
		phase += frequency / 44100.0
		if phase >= 1.0 {
			phase -= 1.0
		}
	}
	return out
}

f32_fnv :: proc(samples: []f32) -> u64 {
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

make_storage :: proc(window: int) -> pitch.Storage {
	return pitch.Storage {
		ring      = make([]f32, window),
		sam       = make([]f64, window),
		distances = make([]i64, window),
		mins      = make([]i32, window),
		maxs      = make([]i32, window),
	}
}

print_estimate :: proc(tag: string, window: int, start: u64, hz: f64, confidence: i32) {
	fmt.printf("%s window=%d start=%d hz=%.17g confidence=%d\n", tag, window, start, hz, confidence)
}

run_fixture :: proc() -> int {
	samples := pitch_stimulus()
	defer delete(samples)
	fmt.printf("fnv=%016x samples=%d\n", f32_fnv(samples), len(samples))
	for wi in 0 ..< 2 {
		windows := [2]int{1024, 2048}
		window := windows[wi]
		storage := make_storage(window)
		defer free_harness_storage(storage)
		tracker: pitch.Tracker
		if st := pitch.init(&tracker, pitch.Config{sample_rate = 44100, window = window, hop = window}, storage); st != .Ok {
			return fail("fixture init window=%d status=%v", window, st)
		}
		frames := 0
		for start := 0; start + window <= len(samples); start += window {
			est, st := pitch.compute(&tracker, samples[start:start+window])
			if st != .Ok {
				return fail("fixture compute window=%d start=%d status=%v", window, start, st)
			}
			print_estimate("compute", window, u64(start), est.hz, est.confidence)
			frames += 1
		}
		// Reset must reproduce the first compute result exactly.
		if st := pitch.reset(&tracker); st != .Ok {
			return fail("fixture reset status=%v", st)
		}
		first, st := pitch.compute(&tracker, samples[:window])
		if st != .Ok {
			return fail("fixture recompute status=%v", st)
		}
		print_estimate("resetcompute", window, 0, first.hz, first.confidence)
		// Whole-stream single push (hop == window).
		if rst := pitch.reset(&tracker); rst != .Ok {
			return fail("fixture reset2 status=%v", rst)
		}
		if rst := pitch.deinit(&tracker); rst != .Ok {
			return fail("fixture deinit status=%v", rst)
		}
		if rst := pitch.init(&tracker, pitch.Config{sample_rate = 44100, window = window, hop = window}, storage); rst != .Ok {
			return fail("fixture reinit status=%v", rst)
		}
		out := make([]pitch.Frame, frames + 2)
		defer delete(out)
		written, pst := pitch.push(&tracker, samples, out)
		if pst != .Ok {
			return fail("fixture whole push window=%d status=%v", window, pst)
		}
		for i in 0 ..< written {
			print_estimate("whole", window, out[i].start, out[i].hz, out[i].confidence)
		}
		fmt.printf("wholecount window=%d written=%d\n", window, written)
		// Partitions: 300-sample chunks, single samples, mixed cycle.
		for part in 0 ..< 3 {
			if rst := pitch.reset(&tracker); rst != .Ok {
				return fail("fixture part reset status=%v", rst)
			}
			tag := "chunk300"
			pos := 0
			cycle := [6]int{0, 300, 1, 17, 1024, 255}
			ci := 0
			for pos < len(samples) {
				n := 300
				if part == 1 {
					n = 1
					tag = "single"
				} else if part == 2 {
					n = cycle[ci % len(cycle)]
					ci += 1
					tag = "mixed"
				}
				if n > len(samples) - pos {
					n = len(samples) - pos
				}
				need, rst := pitch.required(&tracker, n)
				if rst != .Ok {
					return fail("fixture required status=%v", rst)
				}
				w, wst := pitch.push(&tracker, samples[pos:pos+n], out)
				if wst != .Ok {
					return fail("fixture %s push status=%v", tag, wst)
				}
				if w != need {
					return fail("fixture %s written=%d needed=%d", tag, w, need)
				}
				for i in 0 ..< w {
					print_estimate(tag, window, out[i].start, out[i].hz, out[i].confidence)
				}
				pos += n
			}
		}
		pitch.deinit(&tracker)
	}
	return 0
}

// Protocol (converted and schema-validated by check.py from Quint ITF):
// one line per state after the first:
//   <op> <n> <total> <cursor> <filled> <remaining> <emitted> <starts|->
// op is push or reset; the trace's initial init state is replayed first
// implicitly. Silence at 44100 Hz must yield hz == 0 for every frame.
run_replay :: proc(path: string) -> int {
	data, rerr := os.read_entire_file(path, context.allocator)
	if rerr != nil {
		return fail("replay cannot read protocol %s", path)
	}
	defer delete(data)
	text := string(data)
	window := 1024
	storage := make_storage(window)
	defer free_harness_storage(storage)
	tracker: pitch.Tracker
	if st := pitch.init(&tracker, pitch.Config{sample_rate = 44100, window = window, hop = 256}, storage); st != .Ok {
		return fail("replay init status=%v", st)
	}
	{
		init_snap, ist := pitch.snapshot(&tracker)
		if ist != .Ok || init_snap.total != 0 || init_snap.cursor != 0 || init_snap.filled != 0 || init_snap.remaining != window || init_snap.emitted != 0 {
			return fail("replay step=init field=snapshot expected total=0 cursor=0 filled=0 remaining=%d emitted=0 actual=%v status=%v", window, init_snap, ist)
		}
	}
	zeros := make([]f32, 4096)
	defer delete(zeros)
	out := make([]pitch.Frame, 64)
	defer delete(out)
	defer pitch.deinit(&tracker)
	steps := 0
	pushes := 0
	resets := 0
	multi := 0
	max_total: u64 = 0
	lines := strings.split_lines(text)
	for line in lines {
		if len(strings.trim_space(line)) == 0 {
			continue
		}
		fields := strings.fields(line)
		if len(fields) != 8 {
			return fail("replay step=%d malformed line fields=%d", steps, len(fields))
		}
		op := fields[0]
		n, ok_n := parse_int_strict(fields[1], steps, "n")
		if !ok_n { return 1 }
		exp_total, ok_t := parse_int_strict(fields[2], steps, "total")
		if !ok_t { return 1 }
		exp_cursor, ok_c := parse_int_strict(fields[3], steps, "cursor")
		if !ok_c { return 1 }
		exp_filled, ok_f := parse_int_strict(fields[4], steps, "filled")
		if !ok_f { return 1 }
		exp_remaining, ok_r := parse_int_strict(fields[5], steps, "remaining")
		if !ok_r { return 1 }
		exp_emitted, ok_e := parse_int_strict(fields[6], steps, "emitted")
		if !ok_e { return 1 }
		exp_starts_txt := fields[7]
		if n < 0 || n > len(zeros) {
			return fail("replay step=%d field=n out of range=%d len=%d", steps, n, len(zeros))
		}
		written := 0
		switch op {
		case "push":
			pushes += 1
			need, rst := pitch.required(&tracker, n)
			if rst != .Ok {
				return fail("replay step=%d required status=%v", steps, rst)
			}
			if need > len(out) {
				return fail("replay step=%d field=need out of range=%d len=%d", steps, need, len(out))
			}
			w, wst := pitch.push(&tracker, zeros[:n], out)
			if wst != .Ok {
				return fail("replay step=%d push status=%v", steps, wst)
			}
			if w != need {
				return fail("replay step=%d field=written expected=%d actual=%d", steps, need, w)
			}
			written = w
			if w > 1 {
				multi += 1
			}
		case "reset":
			resets += 1
			if n != 0 {
				return fail("replay step=%d field=n expected=0 actual=%d", steps, n)
			}
			if st := pitch.reset(&tracker); st != .Ok {
				return fail("replay step=%d reset status=%v", steps, st)
			}
		case:
			return fail("replay step=%d field=op unknown=%s", steps, op)
		}
		snap, sst := pitch.snapshot(&tracker)
		if sst != .Ok {
			return fail("replay step=%d snapshot status=%v", steps, sst)
		}
		if int(snap.total) != exp_total {
			return fail("replay step=%d field=total expected=%d actual=%d", steps, exp_total, snap.total)
		}
		if snap.cursor != exp_cursor {
			return fail("replay step=%d field=cursor expected=%d actual=%d", steps, exp_cursor, snap.cursor)
		}
		if snap.filled != exp_filled {
			return fail("replay step=%d field=filled expected=%d actual=%d", steps, exp_filled, snap.filled)
		}
		if snap.remaining != exp_remaining {
			return fail("replay step=%d field=remaining expected=%d actual=%d", steps, exp_remaining, snap.remaining)
		}
		if int(snap.emitted) != exp_emitted {
			return fail("replay step=%d field=emitted expected=%d actual=%d", steps, exp_emitted, snap.emitted)
		}
		exp_starts: [dynamic]u64
		if exp_starts_txt != "-" {
			for part in strings.split(exp_starts_txt, ",") {
				v, ok_part := parse_int_strict(part, steps, "starts")
				if !ok_part {
					delete(exp_starts)
					return 1
				}
				if v < 0 {
					delete(exp_starts)
					return fail("replay step=%d field=starts negative=%d", steps, v)
				}
				append(&exp_starts, u64(v))
			}
		}
		defer delete(exp_starts)
		if len(exp_starts) != written {
			return fail("replay step=%d field=starts expected_count=%d actual_count=%d", steps, len(exp_starts), written)
		}
		for i in 0 ..< written {
			if out[i].start != exp_starts[i] {
				return fail("replay step=%d field=start index=%d expected=%d actual=%d", steps, i, exp_starts[i], out[i].start)
			}
			if out[i].hz != 0 {
				return fail("replay step=%d field=hz index=%d expected=0 actual=%.17g", steps, i, out[i].hz)
			}
		}
		if snap.total > max_total {
			max_total = snap.total
		}
		steps += 1
	}
	fmt.printf("REPLAY_OK steps=%d pushes=%d resets=%d multi=%d max_total=%d\n", steps, pushes, resets, multi, max_total)
	return 0
}

run_bench :: proc() -> int {
	samples := pitch_stimulus()
	defer delete(samples)
	window := 1024
	sink := 0.0
	tracker2: pitch.Tracker
	storage2 := make_storage(window)
	defer free_harness_storage(storage2)
	frames_buf := make([]pitch.Frame, 16)
	defer delete(frames_buf)
	if st := pitch.init(&tracker2, pitch.Config{sample_rate = 44100, window = window, hop = 256}, storage2); st != .Ok {
		return fail("bench init status=%v", st)
	}
	silence := make([]f32, window)
	defer delete(silence)
	silence_full := make([]f32, 11025)
	defer delete(silence_full)
	bench_cases := [4]string{"compute_voiced", "compute_silence", "push_voiced", "push_silence"}
	iterations := [4]int{2000, 2000, 50, 50}
	for ci in 0 ..< 4 {
		name := bench_cases[ci]
		iters := iterations[ci]
		sink = 0
		if rst := pitch.reset(&tracker2); rst != .Ok {
			return fail("bench case reset status=%v", rst)
		}
		start := time.now()
		if ci == 0 || ci == 1 {
			input := samples[:window] if ci == 0 else silence
			for _ in 0 ..< iters {
				est, st := pitch.compute(&tracker2, input)
				if st != .Ok {
					return fail("bench compute status=%v", st)
				}
				sink += est.hz + f64(est.confidence)
			}
		} else {
			input := samples if ci == 2 else silence
			// push cases iterate whole 11025-sample passes; silence input
			// is the zero slice so only window reads happen per pass.
			pass_input := input if ci == 2 else silence_full
			for _ in 0 ..< iters {
				if st := pitch.reset(&tracker2); st != .Ok {
					return fail("bench reset status=%v", st)
				}
				pos := 0
				for pos < len(pass_input) {
					end := min(pos + 256, len(pass_input))
					need, rst := pitch.required(&tracker2, end - pos)
					if rst != .Ok {
						return fail("bench required status=%v", rst)
					}
					if need > len(frames_buf) {
						return fail("bench push need=%d exceeds preallocated=%d", need, len(frames_buf))
					}
					frames := frames_buf[:need]
					w, wst := pitch.push(&tracker2, pass_input[pos:end], frames)
					if wst != .Ok || w != need {
						return fail("bench push status=%v written=%d needed=%d", wst, w, need)
					}
					for i in 0 ..< w {
						sink += frames[i].hz
					}
					pos = end
				}
			}
		}
		elapsed := time.duration_seconds(time.since(start))
		fmt.printf("timing name=%s iterations=%d elapsed_ms=%.3f sink=%.17g\n", name, iters, elapsed * 1000.0, sink)
	}
	return 0
}

// Delegating counting allocator: records every call by mode while
// forwarding to the real allocator, so measured production calls can
// run normally under it.
Probe :: struct {
	base:       mem.Allocator,
	alloc:      int,
	alloc_nz:   int,
	resize:     int,
	free_count: int,
	other:      int,
}

probe_proc :: proc(
	allocator_data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	pr := (^Probe)(allocator_data)
	#partial switch mode {
	case .Alloc: pr.alloc += 1
	case .Alloc_Non_Zeroed: pr.alloc_nz += 1
	case .Resize, .Resize_Non_Zeroed: pr.resize += 1
	case .Free: pr.free_count += 1
	case: pr.other += 1
	}
	return pr.base.procedure(pr.base.data, mode, size, alignment, old_memory, old_size, loc)
}

run_allocprobe :: proc() -> int {
	samples := pitch_stimulus()
	defer delete(samples)
	window := 1024
	storage := make_storage(window)
	defer free_harness_storage(storage)
	tracker: pitch.Tracker
	if st := pitch.init(&tracker, pitch.Config{sample_rate = 44100, window = window, hop = 256}, storage); st != .Ok {
		return fail("allocprobe init status=%v", st)
	}
	silence := make([]f32, 2048)
	defer delete(silence)
	out := make([]pitch.Frame, 64)
	defer delete(out)
	probe := Probe{base = context.allocator}
	code := 0
	{
		old_a := context.allocator
		old_t := context.temp_allocator
		context.allocator = mem.Allocator{procedure = probe_proc, data = &probe}
		context.temp_allocator = mem.Allocator{procedure = probe_proc, data = &probe}
		for _ in 0 ..< 50 {
			if _, st := pitch.compute(&tracker, samples[:window]); st != .Ok { code = fail("allocprobe compute status=%v", st) }
			if _, st := pitch.compute(&tracker, silence[:window]); st != .Ok { code = fail("allocprobe silence status=%v", st) }
			if _, st := pitch.push(&tracker, samples[:2048], out); st != .Ok { code = fail("allocprobe push status=%v", st) }
			if _, st := pitch.push(&tracker, silence, out); st != .Ok { code = fail("allocprobe silence push status=%v", st) }
			if st := pitch.reset(&tracker); st != .Ok { code = fail("allocprobe reset status=%v", st) }
			if _, st := pitch.snapshot(&tracker); st != .Ok { code = fail("allocprobe snapshot status=%v", st) }
			if _, st := pitch.required(&tracker, 300); st != .Ok { code = fail("allocprobe required status=%v", st) }
		}
		if st := pitch.deinit(&tracker); st != .Ok { code = fail("allocprobe deinit status=%v", st) }
		context.allocator = old_a
		context.temp_allocator = old_t
	}
	fmt.printf("allocprobe alloc=%d alloc_non_zeroed=%d resize=%d free=%d other=%d\n", probe.alloc, probe.alloc_nz, probe.resize, probe.free_count, probe.other)
	return code
}

main :: proc() {
	args := os.args
	if len(args) < 2 {
		fmt.println("usage: harness <fixture|replay <protocol>|bench|allocprobe>")
		os.exit(2)
	}
	code := 0
	switch args[1] {
	case "fixture":
		code = run_fixture()
	case "replay":
		if len(args) < 3 {
			code = fail("replay needs protocol path")
		} else {
			code = run_replay(args[2])
		}
	case "bench":
		code = run_bench()
	case "allocprobe":
		code = run_allocprobe()
	case:
		code = fail("unknown mode %s", args[1])
	}
	os.exit(code)
}
