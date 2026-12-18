package main

// Timing report for the smb package (diagnostics only; no speedup
// claim is made without a comparison baseline). Usage: bench

import smb ".."
import "core:fmt"
import "core:math"
import "core:os"
import "core:time"

fail :: proc(format: string, args: ..any) -> int {
	fmt.eprintf("FAIL ")
	fmt.eprintf(format, ..args)
	fmt.eprintf("\n")
	return 1
}

sorted_copy :: proc(src: []f64) -> []f64 {
	out := make([]f64, len(src))
	copy(out, src)
	for i in 1 ..< len(out) {
		for j := i; j > 0 && out[j] < out[j - 1]; j -= 1 {
			out[j], out[j - 1] = out[j - 1], out[j]
		}
	}
	return out
}

main :: proc() {
	cases := [3]struct {
		name: string,
		cfg:  smb.Config,
	} {
		{"c1_1024_4", smb.Config{frame = 1024, osamp = 4, shift = 1.5, sample_rate = 44100}},
		{"c2_2048_8", smb.Config{frame = 2048, osamp = 8, shift = 0.75, sample_rate = 44100}},
		{"small_256_1", smb.Config{frame = 256, osamp = 1, shift = 2, sample_rate = 44100}},
	}
	samples := make([]f32, 8192)
	defer delete(samples)
	for i in 0 ..< len(samples) {
		samples[i] = f32(0.5 * math.sin(2.0 * math.PI * 220.0 * f64(i) / 44100.0))
	}
	out := make([]f32, 8192)
	defer delete(out)
	iterations := 101
	for fixture in cases {
		need, rst := smb.required(fixture.cfg)
		if rst != .Ok {
			os.exit(fail("required status=%v", rst))
		}
		work := make([]f32, need)
		sh: smb.Shifter
		if st := smb.init(&sh, fixture.cfg, work); st != .Ok {
			delete(work)
			os.exit(fail("init status=%v", st))
		}
		timings := make([]f64, iterations)
		hops_total := 0
		for it in 0 ..< iterations {
			if st := smb.reset(&sh); st != .Ok {
				delete(timings)
				smb.deinit(&sh)
				delete(work)
				os.exit(fail("reset status=%v", st))
			}
			start := time.now()
			_, hops, st := smb.process(&sh, samples, out)
			timings[it] = time.duration_seconds(time.since(start))
			if st != .Ok {
				delete(timings)
				smb.deinit(&sh)
				delete(work)
				os.exit(fail("process status=%v", st))
			}
			hops_total += hops
		}
		sorted := sorted_copy(timings)
		median := sorted[len(sorted) / 2]
		p99 := sorted[min(len(sorted) - 1, (99 * len(sorted)) / 100)]
		maxv := sorted[len(sorted) - 1]
		fmt.printf("bench name=%s samples=8192 iterations=%d hops_per_iter=%d median_ms=%.3f p99_ms=%.3f max_ms=%.3f\n",
			fixture.name, iterations, hops_total / iterations, median * 1000.0, p99 * 1000.0, maxv * 1000.0)
		delete(sorted)
		delete(timings)
		smb.deinit(&sh)
		delete(work)
	}
}
