package dsp

import "core:math"

Biquad_Shape :: enum { Lowpass, Highpass, Bandpass, Notch, Allpass, Peak, Low_Shelf, High_Shelf }
Biquad :: struct { b0, b1, b2, a1, a2, z1, z2: f32 }
biquad_identity :: proc() -> Biquad { return {b0 = 1} }
biquad_reset :: proc(b: ^Biquad) { if b != nil { b.z1 = 0; b.z2 = 0 } }
biquad_set :: proc(b: ^Biquad, shape: Biquad_Shape, freq, q, gain_db, sr: f32) {
 if b == nil { return }
 if !finite(sr) || sr <= 0 || 0.49*sr < 10 { b^ = biquad_identity(); return }
 f := clampf(freq, 10, 0.49*sr)
 quality := max(q, 0.05) if finite(q) else f32(0.707)
 w := 2*math.PI*f/sr
 sn, cs := math.sin(w), math.cos(w)
 alpha := sn/(2*quality)
 a := math.pow(f32(10), clampf(gain_db, -48, 48)/40)
 b0, b1, b2, a0, a1, a2: f32
 switch shape {
 case .Lowpass: b0 = (1-cs)/2; b1 = 1-cs; b2 = b0; a0 = 1+alpha; a1 = -2*cs; a2 = 1-alpha
 case .Highpass: b0 = (1+cs)/2; b1 = -(1+cs); b2 = b0; a0 = 1+alpha; a1 = -2*cs; a2 = 1-alpha
 case .Bandpass: b0 = alpha; b1 = 0; b2 = -alpha; a0 = 1+alpha; a1 = -2*cs; a2 = 1-alpha
 case .Notch: b0 = 1; b1 = -2*cs; b2 = 1; a0 = 1+alpha; a1 = -2*cs; a2 = 1-alpha
 case .Allpass: b0 = 1-alpha; b1 = -2*cs; b2 = 1+alpha; a0 = 1+alpha; a1 = -2*cs; a2 = 1-alpha
 case .Peak: b0 = 1+alpha*a; b1 = -2*cs; b2 = 1-alpha*a; a0 = 1+alpha/a; a1 = -2*cs; a2 = 1-alpha/a
 case .Low_Shelf:
  s := 2*math.sqrt(a)*alpha
  b0 = a*((a+1)-(a-1)*cs+s); b1 = 2*a*((a-1)-(a+1)*cs); b2 = a*((a+1)-(a-1)*cs-s)
  a0 = (a+1)+(a-1)*cs+s; a1 = -2*((a-1)+(a+1)*cs); a2 = (a+1)+(a-1)*cs-s
 case .High_Shelf:
  s := 2*math.sqrt(a)*alpha
  b0 = a*((a+1)+(a-1)*cs+s); b1 = -2*a*((a-1)+(a+1)*cs); b2 = a*((a+1)+(a-1)*cs-s)
  a0 = (a+1)-(a-1)*cs+s; a1 = 2*((a-1)-(a+1)*cs); a2 = (a+1)-(a-1)*cs-s
 case: b^ = biquad_identity(); return
 }
 if !finite(a0) || a0 == 0 { b^ = biquad_identity(); return }
 b0 /= a0; b1 /= a0; b2 /= a0; a1 /= a0; a2 /= a0
 if !finite(b0) || !finite(b1) || !finite(b2) || !finite(a1) || !finite(a2) { b^ = biquad_identity(); return }
 b.b0 = b0; b.b1 = b1; b.b2 = b2; b.a1 = a1; b.a2 = a2
}
biquad_run :: proc(b: ^Biquad, x: f32) -> f32 {
 if b == nil { return 0 }
 v := x if finite(x) else 0
 y := b.b0*v+b.z1
 z1 := b.b1*v-b.a1*y+b.z2
 z2 := b.b2*v-b.a2*y
 if !finite(y) || !finite(z1) || !finite(z2) { biquad_reset(b); return 0 }
 b.z1 = z1; b.z2 = z2
 return y
}
biquad_run_buffer :: proc(b: ^Biquad, samples: []f32) { for &sample in samples { sample = biquad_run(b, sample) } }
