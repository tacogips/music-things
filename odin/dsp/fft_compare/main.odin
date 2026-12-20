package main
import dsp ".."
import "core:fmt"
import "core:math"

sample :: proc(kind, i, n: int) -> (f32, f32) {
 switch kind {
 case 0: return 0, 0
 case 1: return (1 if i == n/3 else 0), 0
 case 2: return f32((i*37)%101-50)/50, 0
 case 3: return f32((i*37)%101-50)/50, f32((i*53)%97-48)/48
 case 4,5,6,7,8:
  bins := [5]int{1,7,8,128,255}; return math.sin(2*math.PI*f32(bins[kind-4]*i)/f32(n)+0.37), 0
 case 9: return 1, 0
 case 10: return (1 if i%2 == 0 else -1), 0
 case: return (0.5 if i == 7 || i == n-7 else 0), (0.25 if i == 7 else (-0.25 if i == n-7 else 0))
 }
}
main :: proc() {
 for n in ([4]int{2,8,512,4096}) {
  plan: dsp.FFT_Plan; assert(dsp.fft_prepare(&plan,n))
  count := 4 if n != 512 else 12
  for kind in 0..<count {
   re, im, orig_re, orig_im: [4096]f32
   for i in 0..<n { orig_re[i],orig_im[i] = sample(kind,i,n) }
   for mode in 0..<3 {
    re = orig_re; im = orig_im
    if mode == 0 { assert(dsp.fft_forward(&plan,re[:n],im[:n])) }
    if mode == 1 { assert(dsp.fft_inverse(&plan,re[:n],im[:n])) }
    if mode == 2 { assert(dsp.fft_forward(&plan,re[:n],im[:n])); assert(dsp.fft_inverse(&plan,re[:n],im[:n])) }
    for i in 0..<n { fmt.printf("fft.%d.%d.%d.%d.re %v\nfft.%d.%d.%d.%d.im %v\n",n,kind,mode,i,re[i],n,kind,mode,i,im[i]) }
   }
   for length_id in 0..<3 {
    length := n/2 if length_id == 0 else (n if length_id == 1 else n+3)
    input: [4099]f32; mags: [2048]f32; scratch: [10240]f32
    for i in 0..<length { input[i],_ = sample(kind,i,n) }
    assert(dsp.fft_magnitudes(&plan,input[:length],re[:n],im[:n],mags[:n/2]))
    bands, ok := dsp.fft_octave_bands(&plan,input[:length],scratch[:2*n+n/2]); assert(ok)
    for i in 0..<n/2 { fmt.printf("fft.%d.%d.mag.%d.%d %v\n",n,kind,length_id,i,mags[i]) }
    for i in 0..<8 { fmt.printf("fft.%d.%d.band.%d.%d %v\n",n,kind,length_id,i,bands[i]) }
   }
  }
 }
}
