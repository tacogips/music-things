package main

import analyzer ".."
import "core:math"
import "core:fmt"

main :: proc() {
 for kind in analyzer.Kind {
  state: analyzer.State
  workspace: analyzer.Workspace
  config := analyzer.Config{kind = kind, sample_rate = 48000, max_frames = 512, base = 1}
  assert(analyzer.init(&state, config, &workspace))
  left, right: [512]f32
  table: [515]f32
  for &x in table { x = -123 }
  old_allocator := context.allocator
  old_temp := context.temp_allocator
  // An empty allocator rejects every allocation made by the runtime.
  nil_allocator := old_allocator
  nil_allocator.procedure = nil
  context.allocator = nil_allocator
  context.temp_allocator = nil_allocator
  assert(analyzer.process(&state, left[:], right[:], table[:]))
  assert(table[0] == -123 && table[514] == -123)
  assert(table[1] == 0)
  if kind == .Spectrogram { assert(table[33] == -123 && table[513] == 0) }
  if kind == .Note_Spectrogram { assert(table[13] == -123 && table[97] == 0) }
  assert(analyzer.status(&state).clamped == 0)
  assert(analyzer.process(&state, left[:1], right[:1], table[:1]))
  assert(analyzer.status(&state).clamped == 1)
  before := analyzer.status(&state)
  left[0] = 1000001
  assert(!analyzer.process(&state, left[:1], right[:1], table[:]))
  assert(analyzer.status(&state) == before)
  left[0] = 0
  assert(!analyzer.process(&state, left[:], right[:], left[:]))
  assert(analyzer.status(&state) == before)
  assert(analyzer.reset(&state))
  assert(analyzer.status(&state) == analyzer.Status{})
  context.allocator = old_allocator
  context.temp_allocator = old_temp
 }
 state: analyzer.State
 assert(analyzer.init(&state, {kind = .Level, sample_rate = 48000, max_frames = 512}))
 samples: [512]f32
 for &x in samples { x = 1 }
 output: [2]f32
 for i in 0..<300 { assert(analyzer.process(&state, samples[:], samples[:], output[:])) }
 assert(math.abs(output[0]-1) < 0.001 && output[1] == 1)
 // Anti-phase stereo must remain intact while reporting negative correlation
 // and full side energy, independently of the archived implementation.
 stereo: analyzer.State
 assert(analyzer.init(&stereo, {kind = .Stereo_Meter, sample_rate = 48000, max_frames = 512}))
 opposite: [512]f32
 for &x in opposite { x = -1 }
 meter: [3]f32
 for i in 0..<300 { assert(analyzer.process(&stereo, samples[:], opposite[:], meter[:])) }
 assert(math.abs(meter[0]+1) < 0.001 && math.abs(meter[1]-1) < 0.001 && math.abs(meter[2]) < 0.001)
 for i in 0..<512 { assert(samples[i] == 1 && opposite[i] == -1) }
 directed_checks()
 history_regression()
 wrapped_outputs()
 fmt.println("analyzer consumer checks passed")
}

// Independent expectations for cold state, clipping, streaming and numeric endpoints.
directed_checks :: proc() {
 old_allocator, old_temp := context.allocator, context.temp_allocator
 trap := old_allocator
 trap.procedure = nil
 context.allocator, context.temp_allocator = trap, trap
 defer { context.allocator = old_allocator; context.temp_allocator = old_temp }

 for kind in analyzer.Kind {
  state: analyzer.State
  workspace: analyzer.Workspace
  assert(analyzer.init(&state, {kind = kind, sample_rate = 48000, max_frames = 512, base = max(int)}, &workspace))
  input: [513]f32
  table := [4]f32{7, 8, 9, 10}
  snapshot := table
  assert(analyzer.process(&state, input[:512], input[:512], table[:]))
  assert(table == snapshot && analyzer.status(&state).clamped == 1)
  before := analyzer.status(&state)
  assert(!analyzer.process(&state, input[:], input[:], table[:]))
  assert(table == snapshot && analyzer.status(&state) == before)
  input[0] = 1000001
  assert(!analyzer.process(&state, input[:512], input[:512], table[:]))
  assert(table == snapshot && analyzer.status(&state) == before)
  input[0] = 0
  assert(!analyzer.process(&state, input[:256], input[:256], input[128:384]))
  assert(analyzer.status(&state) == before)
  for x in input { assert(x == 0) }
  assert(analyzer.reset(&state))
  assert(analyzer.status(&state) == analyzer.Status{})
 }
 for kind in ([]analyzer.Kind{.Spectrum, .Spectrogram, .Note_Spectrogram, .Pitch_Meter}) {
  state: analyzer.State
  assert(!analyzer.init(&state, {kind = kind, sample_rate = 48000, max_frames = 512}))
 }
 samples: [512]f32
 for &x in samples { x = 1 }
 for rate in ([]f32{1.40129846e-45, 3.402823466e38}) {
  state: analyzer.State
  output: [2]f32
  assert(analyzer.init(&state, {kind = .Level, sample_rate = rate, max_frames = 512, window = 5}))
  assert(analyzer.process(&state, samples[:], samples[:], output[:]))
  assert(output[0] == (f32(1) if rate < 1 else f32(0)) && output[1] == 1)
 }
 stereo: analyzer.State
 meter: [3]f32
 assert(analyzer.init(&stereo, {kind = .Stereo_Meter, sample_rate = 48000, max_frames = 512}))
 assert(analyzer.process(&stereo, samples[:0], samples[:0], meter[:]))
 assert(meter == [3]f32{})
 for i in 0..<300 { assert(analyzer.process(&stereo, samples[:], samples[:], meter[:])) }
 assert(math.abs(meter[0]-1) < 0.001 && math.abs(meter[1]) < 0.001 && math.abs(meter[2]) < 0.001)
 for bin in ([]f64{16, 16.25}) {
  tone: [512]f32
  for i in 0..<512 { tone[i] = f32(math.sin(2 * math.PI * bin * f64(i) / 512)) }
  state: analyzer.State
  workspace: analyzer.Workspace
  output: [2]f32
  assert(analyzer.init(&state, {kind = .Pitch_Meter, sample_rate = 48000, max_frames = 512}, &workspace))
  assert(analyzer.process(&state, tone[:], tone[:], output[:]))
  assert(math.abs(output[0]/(48000.0/512)-f32(bin)) < 0.1)
  if bin == 16 {
   assert(analyzer.init(&state, {kind = .Pitch_Meter, sample_rate = 3.402823466e38, max_frames = 512}, &workspace))
   assert(analyzer.process(&state, tone[:], tone[:], output[:]))
   expected := f64(f32(3.402823466e38))/32
   assert(output[0] > 0 && math.abs(f64(output[0])/expected-1) < 1e-4)
   assert(output[1] >= 0 && output[1] <= 1)
   spectrum: analyzer.State
   bands: [32]f32
   assert(analyzer.init(&spectrum, {kind = .Spectrum, sample_rate = 48000, max_frames = 512}, &workspace))
   assert(analyzer.process(&spectrum, tone[:], tone[:], bands[:]))
   peak: f32
   for x in bands { peak = max(peak, x) }
   assert(math.abs(peak-0.5) < 0.001)
  }
 }
}

// A centered impulse has a flat Hann-windowed spectrum. Advancing a full
// history removes it even when the ring wraps across several calls.
history_regression :: proc() {
 state: analyzer.State
 workspace: analyzer.Workspace
 assert(analyzer.init(&state, {kind = .Spectrum, sample_rate = 48000, max_frames = 512}, &workspace))
 signal: [512]f32
 signal[256] = 1
 bands: [32]f32
 assert(analyzer.process(&state, signal[:], signal[:], bands[:]))
 for band in bands { assert(math.abs(band - 2.0/512) < 0.00001) }
 zeros: [512]f32
 assert(analyzer.process(&state, zeros[:173], zeros[:173], bands[:]))
 assert(analyzer.process(&state, zeros[173:], zeros[173:], bands[:]))
 assert(analyzer.status(&state).history_position == 0)
 for band in bands { assert(band == 0) }
 // Only the common prefix is consumed; an invalid unmatched tail is untouched.
 level: analyzer.State
 assert(analyzer.init(&level, {kind = .Level, sample_rate = 48000, max_frames = 512}))
 left := [3]f32{1, 1000001, 1000001}
 right := [1]f32{1}
 output: [2]f32
 assert(analyzer.process(&level, left[:], right[:], output[:]))
 assert(output[1] == 1 && left == [3]f32{1, 1000001, 1000001} && right[0] == 1)
}

// Derive scope picks and retained frame ages from the input sequence.
wrapped_outputs :: proc() {
 scope: analyzer.State
 assert(analyzer.init(&scope, {kind = .Oscilloscope, sample_rate = 48000, max_frames = 512, stride = 3}))
 cells: [257]f32
 input: [512]f32
 for block in 0..<3 {
  for i in 0..<512 { input[i] = f32(block*512+i) / 4096 }
  assert(analyzer.process(&scope, input[:], input[:], cells[:]))
  count := (block+1)*512/3
  assert(cells[256] == f32(count%256))
  assert(analyzer.status(&scope).phase == ((block+1)*512)%3)
  for age in 0..<min(count, 256) {
   pick := count-1-age
   assert(cells[pick%256] == f32(pick*3+2)/4096)
  }
 }
 spec: analyzer.State
 workspace: analyzer.Workspace
 assert(analyzer.init(&spec, {kind = .Spectrogram, sample_rate = 48000, max_frames = 512}, &workspace))
 frames: [513]f32
 for frame in 0..<19 {
  amplitude := f32(frame+1)/32
  for i in 0..<512 { input[i] = amplitude*f32(math.sin(2*math.PI*16*f64(i)/512)) }
  assert(analyzer.process(&spec, input[:], input[:], frames[:]))
  assert(frames[512] == f32(frame%16))
  assert(analyzer.status(&spec).next_slot == (frame+1)%16)
  for age in 0..<min(frame+1, 16) {
   slot := (frame-age)%16
   peak: f32
   for band in 0..<32 { peak = max(peak, frames[slot*32+band]) }
   assert(math.abs(peak-f32(frame-age+1)/64) < 0.001)
  }
 }
}
