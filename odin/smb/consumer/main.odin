package main

// Public consumer example for the smb package. Takes one fresh directory
// holding input.f32 (exactly 11025 little-endian f32 values), renders
// c1 (shift 1.5, frame 1024, osamp 4) and c2 (0.75, 2048, 8) at 44100 Hz
// in four block groupings each, writes the eight <case>-<group>.f32
// outputs without an appended flush tail, and prints the success marker
// exactly once. No expected data is read and nothing is requantized.

import smb ".."
import "base:intrinsics"
import "core:fmt"
import "core:mem"
import "core:os"

COUNT :: 11025

Probe :: struct {
	base:  mem.Allocator,
	calls: u64,
}

probe_proc :: proc(
	allocator_data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	p := (^Probe)(allocator_data)
	intrinsics.atomic_add_explicit(&p.calls, 1, .Relaxed)
	return p.base.procedure(p.base.data, mode, size, alignment, old_memory, old_size, loc)
}

fail :: proc(format: string, args: ..any) -> int {
	fmt.eprintf("FAIL ")
	fmt.eprintf(format, ..args)
	fmt.eprintf("\n")
	return 1
}

decode_le_f32 :: proc(data: []u8, i: int) -> f32 {
	bits := u32(data[i]) | u32(data[i + 1]) << 8 | u32(data[i + 2]) << 16 | u32(data[i + 3]) << 24
	return transmute(f32)bits
}

encode_le_f32 :: proc(dst: []u8, i: int, v: f32) {
	bits := transmute(u32)v
	dst[i] = u8(bits & 0xff)
	dst[i + 1] = u8((bits >> 8) & 0xff)
	dst[i + 2] = u8((bits >> 16) & 0xff)
	dst[i + 3] = u8((bits >> 24) & 0xff)
}

// Chunk sizes for a group; returns the next block length capped at
// the remaining count. group: 0 single, 1 uniform 256, 2 uneven,
// 3 reset group (rendered in 256s after dirtying + reset).
next_chunk :: proc(group: int, remaining: int, counter: ^int) -> int {
	n := remaining
	switch group {
	case 0:
		n = remaining
	case 1, 3:
		n = min(256, remaining)
	case 2:
		cycle := [5]int{1, 17, 513, 3, 1024}
		n = min(cycle[counter^ % len(cycle)], remaining)
		counter^ += 1
	}
	return n
}

render_group :: proc(
	sh: ^smb.Shifter,
	samples: []f32,
	out: []f32,
	group: int,
	probe: ^Probe,
) -> bool {
	if st := smb.reset(sh); st != .Ok {
		return false
	}
	pos := 0
	counter := 0
	// The probe allocator is installed by the caller around every
	// process/reset call in this render, including any warmup below.
	if group == 3 {
		// Dirty the state, then reset before the real render.
		w, _, st := smb.process(sh, samples[:777], out[:777])
		if st != .Ok || w != 777 {
			return false
		}
		if rst := smb.reset(sh); rst != .Ok {
			return false
		}
		_ = probe
	}
	for pos < len(samples) {
		n := next_chunk(group, len(samples) - pos, &counter)
		w, _, st := smb.process(sh, samples[pos:pos + n], out[pos:pos + n])
		if st != .Ok || w != n {
			return false
		}
		pos += n
	}
	return pos == len(samples)
}

main :: proc() {
	args := os.args
	if len(args) != 2 {
		os.exit(fail("usage: consumer <fresh-dir>"))
	}
	dir := args[1]
	data, rerr := os.read_entire_file(fmt.tprintf("%s/input.f32", dir), context.allocator)
	if rerr != nil {
		os.exit(fail("cannot read input.f32"))
	}
	defer delete(data)
	if len(data) != COUNT * 4 {
		os.exit(fail("input.f32 must be exactly %d bytes, got %d", COUNT * 4, len(data)))
	}
	samples := make([]f32, COUNT)
	defer delete(samples)
	for i in 0 ..< COUNT {
		samples[i] = decode_le_f32(data, 4 * i)
	}
	out := make([]f32, COUNT)
	defer delete(out)
	encoded := make([]u8, COUNT * 4)
	defer delete(encoded)

	cases := [2]struct {
		name: string,
		cfg:  smb.Config,
	} {
		{"c1", smb.Config{frame = 1024, osamp = 4, shift = 1.5, sample_rate = 44100}},
		{"c2", smb.Config{frame = 2048, osamp = 8, shift = 0.75, sample_rate = 44100}},
	}
	groups := [4]string{"single", "uniform", "uneven", "reset"}
	probe := Probe{base = context.allocator}
	// Calibrate the probe outside the measurement so a broken counter
	// cannot masquerade as zero process allocations.
	{
		old_a := context.allocator
		old_t := context.temp_allocator
		context.allocator = mem.Allocator{procedure = probe_proc, data = &probe}
		context.temp_allocator = mem.Allocator{procedure = probe_proc, data = &probe}
		ctl := make([]byte, 16)
		delete(ctl)
		context.allocator = old_a
		context.temp_allocator = old_t
	}
	if probe.calls == 0 {
		os.exit(fail("allocation probe calibration failed"))
	}
	probe.calls = 0

	for fixture in cases {
		need, rst := smb.required(fixture.cfg)
		if rst != .Ok {
			os.exit(fail("%s required status=%v", fixture.name, rst))
		}
		work := make([]f32, need)
		sh: smb.Shifter
		if st := smb.init(&sh, fixture.cfg, work); st != .Ok {
			delete(work)
			os.exit(fail("%s init status=%v", fixture.name, st))
		}
		code := 0
		for gi in 0 ..< len(groups) {
			// Measure only the production calls; encoding, path
			// formatting and IO run under the real allocator.
			old_a := context.allocator
			old_t := context.temp_allocator
			context.allocator = mem.Allocator{procedure = probe_proc, data = &probe}
			context.temp_allocator = mem.Allocator{procedure = probe_proc, data = &probe}
			ok_render := render_group(&sh, samples, out, gi, &probe)
			context.allocator = old_a
			context.temp_allocator = old_t
			if !ok_render {
				code = fail("%s %s render failed", fixture.name, groups[gi])
				break
			}
			for i in 0 ..< COUNT {
				encode_le_f32(encoded, 4 * i, out[i])
			}
			path := fmt.tprintf("%s/%s-%s.f32", dir, fixture.name, groups[gi])
			if werr := os.write_entire_file(path, encoded); werr != nil {
				code = fail("%s %s write failed", fixture.name, groups[gi])
				break
			}
		}
		if st := smb.deinit(&sh); code == 0 && st != .Ok {
			code = fail("%s deinit status=%v", fixture.name, st)
		}
		delete(work)
		if code != 0 {
			os.exit(code)
		}
	}
	if probe.calls != 0 {
		os.exit(fail("process allocations=%d expected 0", probe.calls))
	}
	fmt.printf("SMB_CONSUMER_OK samples=%d fixtures=2 allocations=%d\n", COUNT, probe.calls)
}
