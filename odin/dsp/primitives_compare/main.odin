package main
import dsp ".."
import "core:fmt"

state :: proc(p: string, b: dsp.Biquad) {
 fmt.printf("%s.b0 %v\n%s.b1 %v\n%s.b2 %v\n%s.a1 %v\n%s.a2 %v\n%s.z1 %v\n%s.z2 %v\n", p,b.b0,p,b.b1,p,b.b2,p,b.a1,p,b.a2,p,b.z1,p,b.z2)
}
input :: proc(kind, i: int, r: ^dsp.RNG) -> f32 {
 if kind == 0 { return 1 if i == 0 else 0 }; if kind == 1 { return 1 }; return dsp.rng_bipolar(r)
}
main :: proc() {
 shapes := [?]dsp.Biquad_Shape{.Lowpass,.Highpass,.Bandpass,.Notch,.Allpass,.Peak,.Low_Shelf,.High_Shelf}
 for sr in ([?]f32{44100,48000}) {
  rate := int(sr)
  for shape, sid in shapes { for stream in 0..<3 {
   p := fmt.tprintf("biquad.%d.%d.%d",rate,sid,stream)
   b := dsp.biquad_identity(); dsp.biquad_set(&b,shape,1000,0.707,6,sr); state(fmt.tprintf("%s.initial",p),b)
   rng := dsp.rng_seed(1)
   for start in ([3]int{0,256,384}) {
    if start == 256 { dsp.biquad_set(&b,shape,3500,1.25,-9,sr); state(fmt.tprintf("%s.retune",p),b) }
    if start == 384 { dsp.biquad_reset(&b); state(fmt.tprintf("%s.reset",p),b) }
    end := 256 if start == 0 else (384 if start == 256 else 512)
    data: [256]f32
    for i in start..<end { data[i-start] = input(stream,i,&rng) }
    whole, split := b, b
    a, c := data, data
    dsp.biquad_run_buffer(&whole,a[:end-start]); dsp.biquad_run_buffer(&split,c[:0]); dsp.biquad_run_buffer(&split,c[:1]); dsp.biquad_run_buffer(&split,c[1:37]); dsp.biquad_run_buffer(&split,c[37:end-start])
    for i in start..<end { y := dsp.biquad_run(&b,data[i-start]); assert(y == a[i-start] && y == c[i-start]); fmt.printf("%s.sample.%03d %v\n",p,i,y) }
    assert(b == whole && b == split)
   }
   state(fmt.tprintf("%s.end",p),b)
  }}
  for stream in 0..<3 {
   rng := dsp.rng_seed(1); lp,hp: dsp.One_Pole; f: dsp.Follower
   a := dsp.one_pole_coef(1000,sr); att := dsp.one_pole_time_coef(0.01,sr); rel := dsp.one_pole_time_coef(0.1,sr)
   p := fmt.tprintf("stream.%d.%d",rate,stream)
   fmt.printf("%s.coef %v\n%s.attack %v\n%s.release %v\n",p,a,p,att,p,rel)
   for i in 0..<512 {
    if i == 384 { lp = {}; hp = {}; f = {} }
    x := input(stream,i,&rng)
    fmt.printf("%s.lp.%03d %v\n%s.hp.%03d %v\n%s.follower.%03d %v\n",p,i,dsp.one_pole_lp(&lp,x,a),p,i,dsp.one_pole_hp(&hp,x,a),p,i,dsp.follower_run(&f,x,att,rel))
    if i == 255 || i == 383 || i == 511 { fmt.printf("%s.lp_state.%03d %v\n%s.hp_state.%03d %v\n%s.env_state.%03d %v\n",p,i,lp.z,p,i,hp.z,p,i,f.env) }
   }
  }
  l: dsp.LFO
  for i in 0..<512 { fmt.printf("lfo.%d.next.%03d %v\n",rate,i,dsp.lfo_next(&l,2,sr)); if i == 255 || i == 511 { fmt.printf("lfo.%d.phase.%03d %v\n",rate,i,l.phase) } }
  block := dsp.LFO{phase=0.95}
  for frames, i in ([?]int{512,1024,0,2048,512,1024}) {
   if i == 4 { dsp.lfo_reset(&block, 0) }
   y := dsp.lfo_next(&block, 2, sr/f32(max(frames,1)))
   fmt.printf("lfo.%d.block.%03d %v\nlfo.%d.block_phase.%03d %v\n",rate,i,y,rate,i,block.phase)
  }
  for i in 0..<4 { q := dsp.LFO{phase=f32(i)/4}; fmt.printf("lfo.%d.quarter.%d %v\n",rate,i,dsp.lfo_uni(&q,0,sr)) }
 }
 for seed in ([?]u32{0,1,0xffffffff}) {
  r := dsp.rng_seed(seed); fmt.printf("rng.%d.initial %d\n",seed,r.s)
  for i in 0..<512 {
   switch i%3 { case 0: fmt.printf("rng.%d.raw.%03d %d\n",seed,i,dsp.rng_next(&r)); case 1: fmt.printf("rng.%d.unit.%03d %v\n",seed,i,dsp.rng_unit(&r)); case: fmt.printf("rng.%d.bipolar.%03d %v\n",seed,i,dsp.rng_bipolar(&r)) }
   fmt.printf("rng.%d.state.%03d %d\n",seed,i,r.s)
  }
 }
 for x,i in ([?]f32{-121,-120,-4.5,-1.01,-1,-0.5,0,0.5,1,1.01,4.5,48,49}) {
  p := fmt.tprintf("helper.%02d",i); l,r := dsp.pan_gains(x); bl,br := dsp.balance_gains(x)
  fmt.printf("%s.tanh %v\n%s.soft_clip %v\n%s.clampf %v\n%s.db_to_gain %v\n%s.gain_to_db %v\n%s.pan_l %v\n%s.pan_r %v\n%s.balance_l %v\n%s.balance_r %v\n",p,dsp.shaper_tanh(x),p,dsp.soft_clip(x),p,dsp.clampf(x,0,1),p,dsp.db_to_gain(x),p,dsp.gain_to_db(x),p,l,p,r,p,bl,p,br)
 }
 mem: [8]f32; cursor := 0; delay := dsp.carve(&cursor,8,8); fmt.printf("delay.capacity %d\n",dsp.capacity(delay))
 for i in 0..<512 { x: f32 = 1 if i == 0 else 0; y := dsp.allpass(&delay,mem[:],x,4,0.5); fmt.printf("delay.allpass.%03d %v\ndelay.tap.%03d %v\ndelay.read.%03d %v\ndelay.pos.%03d %d\n",i,y,i,dsp.tap(&delay,mem[:],2),i,dsp.read(&delay,mem[:],2.5),i,delay.position) }
}
