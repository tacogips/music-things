package dsp

import "core:math"

FFT_SIZE :: 512
FFT_MAX_SIZE :: 4096
// Prepare exclusively off the audio thread; processing borrows this storage.
@(private)
FFT_Data :: struct {
 n: int,
 rev: [FFT_MAX_SIZE]int,
 cos, sin: [FFT_MAX_SIZE/2]f32,
 window: [FFT_MAX_SIZE]f32,
}
FFT_Plan :: union { FFT_Data }
@(private)
fft_data :: proc(p: ^FFT_Plan) -> ^FFT_Data {
 if p == nil { return nil }
 if _, ok := p^.(FFT_Data); !ok { return nil }
 // lifetime: the caller owns the plan and its active FFT_Data.
 return cast(^FFT_Data)p
}
fft_size :: proc(request: int) -> (int, bool) {
 if request < 0 || request > FFT_MAX_SIZE { return 0, false }
 n := 2
 for n < request { n *= 2 }
 return n, true
}
fft_len :: proc(p: ^FFT_Plan) -> int {
 if p == nil { return 0 }
 d := fft_data(p)
 if d == nil { return 0 }
 return d.n
}
fft_prepare :: proc(p: ^FFT_Plan, request: int) -> bool {
 n, ok := fft_size(request)
 if p == nil || !ok { return false }
 p^ = FFT_Data{}
 d := fft_data(p)
 for i in 0..<n {
  x, r := i, 0
  for bit := n/2; bit > 0; bit /= 2 { r = r*2 + x%2; x /= 2 }
  d.rev[i] = r
  d.window[i] = 0.5-0.5*math.cos(2*math.PI*f32(i)/f32(n))
 }
 for k in 0..<n/2 {
  phase := -2*math.PI*f32(k)/f32(n)
  d.cos[k] = math.cos(phase); d.sin[k] = math.sin(phase)
 }
 d.n = n
 return true
}
@(private)
fft_overlap :: proc(a: rawptr, an: uintptr, b: rawptr, bn: uintptr) -> bool {
 if an == 0 || bn == 0 { return false }
 x, y := uintptr(a), uintptr(b)
 // Subtraction avoids wrapping the end of a range.
 return (y-x < an) if x <= y else (x-y < bn)
}
@(private)
fft_valid_slice :: proc(p: ^FFT_Plan, s: []f32) -> bool {
 if len(s) == 0 { return true }
 return !fft_overlap(raw_data(s), uintptr(len(s))*size_of(f32), p, size_of(FFT_Plan))
}
@(private)
fft_disjoint :: proc(a, b: []f32) -> bool {
 return !fft_overlap(raw_data(a), uintptr(len(a))*size_of(f32), raw_data(b), uintptr(len(b))*size_of(f32))
}
@(private)
fft_ready :: proc(p: ^FFT_Plan) -> bool {
 d := fft_data(p)
 return d != nil && d.n >= 2 && d.n <= FFT_MAX_SIZE && (d.n & (d.n-1)) == 0
}
@(private)
fft_run :: proc(p: ^FFT_Plan, re, im: []f32) {
 d := fft_data(p)
 n := d.n
 for i in 0..<n {
  j := d.rev[i]
  if j > i { re[i], re[j] = re[j], re[i]; im[i], im[j] = im[j], im[i] }
 }
 size := 2
 for size <= n {
  half, step := size/2, n/size
  for start := 0; start < n; start += size {
   for k in 0..<half {
    a, b := start+k, start+k+half
    wr, wi := d.cos[k*step], d.sin[k*step]
    tr := re[b]*wr-im[b]*wi
    ti := re[b]*wi+im[b]*wr
    re[b] = re[a]-tr; im[b] = im[a]-ti
    re[a] += tr; im[a] += ti
   }
  }
  size *= 2
 }
}
@(private)
fft_buffers :: proc(p: ^FFT_Plan, re, im: []f32) -> bool {
 return fft_ready(p) && len(re) >= fft_len(p) && len(im) >= fft_len(p) && fft_valid_slice(p, re) && fft_valid_slice(p, im) && fft_disjoint(re, im)
}
fft_forward :: proc(p: ^FFT_Plan, re, im: []f32) -> bool {
 if !fft_buffers(p, re, im) { return false }
 fft_run(p, re, im); return true
}
fft_inverse :: proc(p: ^FFT_Plan, re, im: []f32) -> bool {
 if !fft_buffers(p, re, im) { return false }
 for i in 0..<fft_len(p) { im[i] = -im[i] }
 fft_run(p, re, im)
 scale := 1/f32(fft_len(p))
 for i in 0..<fft_len(p) { re[i] *= scale; im[i] *= -scale }
 return true
}
fft_magnitudes :: proc(p: ^FFT_Plan, input, re, im, mags: []f32) -> bool {
 if !fft_buffers(p, re, im) || len(mags) < fft_len(p)/2 || !fft_valid_slice(p, input) || !fft_valid_slice(p, mags) || !fft_disjoint(input, re) || !fft_disjoint(input, im) || !fft_disjoint(input, mags) || !fft_disjoint(re, mags) || !fft_disjoint(im, mags) { return false }
 d := fft_data(p)
 for i in 0..<fft_len(p) {
  re[i] = (input[i]*d.window[i]) if i < len(input) else 0
  im[i] = 0
 }
 fft_run(p, re, im)
 for i in 0..<fft_len(p)/2 { mags[i] = math.sqrt(re[i]*re[i]+im[i]*im[i])*2/f32(fft_len(p)) }
 return true
}
fft_octave_bands :: proc(p: ^FFT_Plan, input, scratch: []f32) -> ([8]f32, bool) {
 bands: [8]f32
 if !fft_ready(p) || len(scratch) < 2*fft_len(p)+fft_len(p)/2 || !fft_valid_slice(p, scratch) || !fft_valid_slice(p, input) || !fft_disjoint(input, scratch) { return bands, false }
 n := fft_len(p)
 re, im, mags := scratch[:n], scratch[n:2*n], scratch[2*n:2*n+n/2]
 if !fft_magnitudes(p, input, re, im, mags) { return bands, false }
 for b in 0..<8 {
  lo, hi := min(1<<uint(b), n/2), min(2<<uint(b), n/2)
  for k in lo..<hi { bands[b] = max(bands[b], mags[k]) }
 }
 return bands, true
}
