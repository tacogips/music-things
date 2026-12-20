package dsp

import "core:testing"
import "core:math"
import "core:mem"

@(test)
fft_impulse_and_rejection :: proc(t: ^testing.T) {
 p: FFT_Plan
 testing.expect(t, fft_prepare(&p, 8))
 re := [8]f32{1, 0, 0, 0, 0, 0, 0, 0}
 im: [8]f32
 testing.expect(t, fft_forward(&p, re[:], im[:]))
 for i in 0..<8 { testing.expect(t, math.abs(re[i]-1) < 1e-6 && math.abs(im[i]) < 1e-6) }
 testing.expect(t, fft_inverse(&p, re[:], im[:]))
 testing.expect(t, math.abs(re[0]-1) < 1e-6)
 for i in 1..<8 { testing.expect(t, math.abs(re[i]) < 1e-6 && math.abs(im[i]) < 1e-6) }
 before := re
 testing.expect(t, !fft_forward(&p, re[:], re[:]))
 testing.expect(t, re == before)
 testing.expect(t, !fft_prepare(&p, FFT_MAX_SIZE+1) && fft_len(&p) == 8)
}

@(test)
fft_partial_overlap_and_analysis_rejection :: proc(t: ^testing.T) {
 p: FFT_Plan
 testing.expect(t, fft_prepare(&p, 8))
 storage := [16]f32{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16}
 before := storage
 testing.expect(t, !fft_forward(&p, storage[:8], storage[4:12]))
 testing.expect(t, storage == before)
 input := [8]f32{1, 2, 3, 4, 5, 6, 7, 8}
 scratch := [20]f32{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20}
 saved := scratch
 testing.expect(t, !fft_magnitudes(&p, input[:], scratch[:8], scratch[8:16], scratch[15:19]))
 testing.expect(t, scratch == saved)
 _, ok := fft_octave_bands(&p, input[:], scratch[:19])
 testing.expect(t, !ok && scratch == saved)
}

@(test)
fft_complex_phase_and_short_buffer :: proc(t: ^testing.T) {
 p: FFT_Plan
 testing.expect(t, fft_prepare(&p, 4))
 // DFT of [1+i, 2-i, -1+2i, -2-2i], calculated independently.
 re := [4]f32{1, 2, -1, -2}
 im := [4]f32{1, -1, 2, -2}
 testing.expect(t, fft_forward(&p, re[:], im[:]))
 expected_re := [4]f32{0, 3, 0, 1}
 expected_im := [4]f32{0, -5, 6, 3}
 for i in 0..<4 {
  testing.expect(t, math.abs(re[i]-expected_re[i]) < 1e-5 && math.abs(im[i]-expected_im[i]) < 1e-5)
 }
 testing.expect(t, fft_inverse(&p, re[:], im[:]))
 original_re := [4]f32{1, 2, -1, -2}
 original_im := [4]f32{1, -1, 2, -2}
 for i in 0..<4 {
  testing.expect(t, math.abs(re[i]-original_re[i]) < 1e-5 && math.abs(im[i]-original_im[i]) < 1e-5)
 }
 before_re, before_im := re, im
 testing.expect(t, !fft_forward(&p, re[:3], im[:]))
 testing.expect(t, re == before_re && im == before_im)
}

@(test)
fft_analysis_tone_and_silence :: proc(t: ^testing.T) {
 p: FFT_Plan
 testing.expect(t, fft_prepare(&p, FFT_SIZE))
 input: [FFT_SIZE]f32
 re, im: [FFT_SIZE]f32
 mags: [FFT_SIZE/2]f32
 scratch: [FFT_SIZE*2+FFT_SIZE/2]f32
 // A periodic Hann window splits a bin-centred cosine into three bins.
 for i in 0..<FFT_SIZE {
  input[i] = math.cos(2*math.PI*8*f32(i)/f32(FFT_SIZE) + 0.37)
 }
 testing.expect(t, fft_magnitudes(&p, input[:], re[:], im[:], mags[:]))
 testing.expect(t, math.abs(mags[8]-0.5) < 1e-4)
 testing.expect(t, math.abs(mags[7]-0.25) < 1e-4 && math.abs(mags[9]-0.25) < 1e-4)
 bands, ok := fft_octave_bands(&p, input[:], scratch[:])
 testing.expect(t, ok && math.abs(bands[2]-0.25) < 1e-4 && math.abs(bands[3]-0.5) < 1e-4)
 input = {}
 bands, ok = fft_octave_bands(&p, input[:], scratch[:])
 testing.expect(t, ok)
 for value in bands { testing.expect(t, math.abs(value) < 1e-6) }
}

@(test)
fft_size_and_unprepared_plan :: proc(t: ^testing.T) {
 cases := [][2]int{[2]int{0, 2}, [2]int{1, 2}, [2]int{2, 2}, [2]int{3, 4}, [2]int{511, 512}, [2]int{512, 512}, [2]int{513, 1024}, [2]int{4096, 4096}}
 for c in cases {
  n, ok := fft_size(c[0])
  testing.expect(t, ok && n == c[1])
 }
 _, neg_ok := fft_size(-1)
 _, large_ok := fft_size(FFT_MAX_SIZE+1)
 testing.expect(t, !neg_ok && !large_ok)
 p: FFT_Plan
 re := [4]f32{1, 2, 3, 4}
 im := [4]f32{5, 6, 7, 8}
 saved_re, saved_im := re, im
 testing.expect(t, !fft_forward(&p, re[:], im[:]))
 testing.expect(t, !fft_inverse(&p, re[:], im[:]))
 testing.expect(t, re == saved_re && im == saved_im)
}

@(test)
fft_inverse_overlap_and_analysis_zero_padding :: proc(t: ^testing.T) {
 p: FFT_Plan
 testing.expect(t, fft_prepare(&p, 8))
 storage := [12]f32{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12}
 saved := storage
 testing.expect(t, !fft_inverse(&p, storage[:8], storage[4:]))
 testing.expect(t, storage == saved)
 short := [3]f32{1, -2, 3}
 padded := [8]f32{1, -2, 3, 0, 0, 0, 0, 0}
 re, im: [8]f32
 actual, expected: [4]f32
 testing.expect(t, fft_magnitudes(&p, short[:], re[:], im[:], actual[:]))
 testing.expect(t, fft_magnitudes(&p, padded[:], re[:], im[:], expected[:]))
 for i in 0..<4 { testing.expect(t, math.abs(actual[i]-expected[i]) < 1e-6) }
}

@(test)
fft_contract_and_allocations :: proc(t: ^testing.T) {
 p: FFT_Plan
 testing.expect(t, fft_prepare(&p, 8))
 input := [12]f32{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12}
 storage: [32]f32
 for i in 0..<len(storage) { storage[i] = f32(i+1) }
 saved := storage
 saved_input := input
 saved_plan := p
 tracker: mem.Tracking_Allocator
 mem.tracking_allocator_init(&tracker, context.allocator)
 defer mem.tracking_allocator_destroy(&tracker)
 {
  context.allocator = mem.tracking_allocator(&tracker)
  testing.expect(t, !fft_magnitudes(&p, storage[:8], storage[:8], storage[8:16], storage[16:20]))
  testing.expect(t, !fft_magnitudes(&p, input[:], storage[:7], storage[8:16], storage[16:20]))
  testing.expect(t, !fft_magnitudes(&p, input[:], storage[:8], storage[8:16], storage[16:19]))
  _, ok := fft_octave_bands(&p, storage[:8], storage[4:24])
  testing.expect(t, !ok)
  testing.expect(t, storage == saved && input == saved_input)
  testing.expect(t, fft_magnitudes(&p, input[:], storage[:8], storage[8:16], storage[16:20]))
  _, ok = fft_octave_bands(&p, input[:], storage[:20])
  testing.expect(t, ok)
  testing.expect(t, fft_forward(&p, storage[:8], storage[8:16]))
  testing.expect(t, fft_inverse(&p, storage[:8], storage[8:16]))
 }
 testing.expect_value(t, tracker.total_allocation_count, 0)
 testing.expect(t, input == saved_input)
 for i in 20..<len(storage) { testing.expect(t, transmute(u32)storage[i] == transmute(u32)saved[i]) }
 // Compare the entire plan byte-for-byte, including padding and tables.
 a := ([^]u8)(&p); b := ([^]u8)(&saved_plan)
 for i in 0..<size_of(FFT_Plan) { testing.expect(t, a[i] == b[i]) }
}

@(test)
fft_analysis_aliases_and_writable_tails :: proc(t: ^testing.T) {
 p: FFT_Plan
 testing.expect(t, fft_prepare(&p, 8))
 input := [12]f32{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12}
 re := [10]f32{21, 22, 23, 24, 25, 26, 27, 28, 29, 30}
 im := [10]f32{31, 32, 33, 34, 35, 36, 37, 38, 39, 40}
 mags := [6]f32{41, 42, 43, 44, 45, 46}
 saved_input, saved_re, saved_im := input, re, im
 offsets := [2]int{0, 2}
 for offset in offsets {
  testing.expect(t, !fft_magnitudes(&p, input[:8], re[:], im[:], input[offset:offset+4]))
  for i in 0..<len(input) { testing.expect(t, transmute(u32)input[i] == transmute(u32)saved_input[i]) }
  for i in 0..<len(re) {
   testing.expect(t, transmute(u32)re[i] == transmute(u32)saved_re[i])
   testing.expect(t, transmute(u32)im[i] == transmute(u32)saved_im[i])
  }
 }
 saved_mags := mags
 testing.expect(t, fft_forward(&p, re[:], im[:]))
 testing.expect(t, fft_inverse(&p, re[:], im[:]))
 for i in 8..<10 {
  testing.expect(t, transmute(u32)re[i] == transmute(u32)saved_re[i])
  testing.expect(t, transmute(u32)im[i] == transmute(u32)saved_im[i])
 }
 testing.expect(t, fft_magnitudes(&p, input[:8], re[:], im[:], mags[:]))
 for i in 8..<10 {
  testing.expect(t, transmute(u32)re[i] == transmute(u32)saved_re[i])
  testing.expect(t, transmute(u32)im[i] == transmute(u32)saved_im[i])
 }
 for i in 4..<6 { testing.expect(t, transmute(u32)mags[i] == transmute(u32)saved_mags[i]) }
 scratch: [23]f32
 for i in 0..<len(scratch) { scratch[i] = f32(i+51) }
 saved_scratch := scratch
 _, ok := fft_octave_bands(&p, input[:8], scratch[:])
 testing.expect(t, ok)
 for i in 20..<len(scratch) { testing.expect(t, transmute(u32)scratch[i] == transmute(u32)saved_scratch[i]) }
}

@(test)
fft_impulse_all_sizes :: proc(t: ^testing.T) {
 p: FFT_Plan
 re, im: [FFT_MAX_SIZE]f32
 n := 2
 for n <= FFT_MAX_SIZE {
  testing.expect(t, fft_prepare(&p, n))
  re = {}; im = {}; re[0] = 1
  testing.expect(t, fft_forward(&p, re[:n], im[:n]))
  testing.expect(t, fft_inverse(&p, re[:n], im[:n]))
  for i in 0..<n { testing.expect(t, math.abs(re[i] - (1 if i == 0 else 0)) < 1e-5 && math.abs(im[i]) < 1e-5) }
  n *= 2
 }
}

@(test)
fft_plan_storage_rejection :: proc(t: ^testing.T) {
 p: FFT_Plan
 testing.expect(t, fft_prepare(&p, 8))
 saved := p
 re := [8]f32{1, 2, 3, 4, 5, 6, 7, 8}
 im := [8]f32{8, 7, 6, 5, 4, 3, 2, 1}
 saved_re, saved_im := re, im
 // Deliberately alias the plan's table storage through a caller slice.
 alias := ([^]f32)(&p)[:20]
 mags: [4]f32
 testing.expect(t, !fft_forward(&p, alias, im[:]))
 testing.expect(t, !fft_inverse(&p, re[:], alias))
 testing.expect(t, !fft_magnitudes(&p, re[:], alias, im[:], mags[:]))
 _, ok := fft_octave_bands(&p, re[:], alias)
 testing.expect(t, !ok)
 a, b := ([^]u8)(&p), ([^]u8)(&saved)
 for i in 0..<size_of(FFT_Plan) { testing.expect(t, a[i] == b[i]) }
 for i in 0..<8 {
  testing.expect(t, transmute(u32)re[i] == transmute(u32)saved_re[i])
  testing.expect(t, transmute(u32)im[i] == transmute(u32)saved_im[i])
 }
}
