package eq

import "core:testing"

@(test)
catalog_metadata :: proc(t: ^testing.T) {
 expected := [?]Description{
  {name="lpf", count=2, stages=1, params={{"cutoff",1000,20,20000,"Hz"},{"q",0.707,0.1,10,""},{},{},{},{},{},{},{},{}}},
  {name="hpf", count=2, stages=1, params={{"cutoff",100,20,20000,"Hz"},{"q",0.707,0.1,10,""},{},{},{},{},{},{},{},{}}},
  {name="bpf", count=2, stages=1, params={{"cutoff",1000,20,20000,"Hz"},{"q",1,0.1,10,""},{},{},{},{},{},{},{},{}}},
  {name="notch", count=2, stages=1, params={{"cutoff",1000,20,20000,"Hz"},{"q",4,0.1,10,""},{},{},{},{},{},{},{},{}}},
  {name="narrow", count=2, stages=1, params={{"freq",1000,20,20000,"Hz"},{"width",0.1,0.01,2,""},{},{},{},{},{},{},{},{}}},
  {name="peq", count=10, stages=4, params={{"low-freq",80,20,2000,"Hz"},{"low-gain",0,-24,24,"dB"},{"mid1-freq",500,20,10000,"Hz"},{"mid1-gain",0,-24,24,"dB"},{"mid1-q",0.7,0.1,10,""},{"mid2-freq",2000,20,18000,"Hz"},{"mid2-gain",0,-24,24,"dB"},{"mid2-q",0.7,0.1,10,""},{"high-freq",8000,20,20000,"Hz"},{"high-gain",0,-24,24,"dB"}}},
  {name="geq", count=8, stages=8, params={{"band-1",0,-12,12,"dB"},{"band-2",0,-12,12,"dB"},{"band-3",0,-12,12,"dB"},{"band-4",0,-12,12,"dB"},{"band-5",0,-12,12,"dB"},{"band-6",0,-12,12,"dB"},{"band-7",0,-12,12,"dB"},{"band-8",0,-12,12,"dB"},{},{}}},
  {name="tilt", count=2, stages=2, params={{"freq",1000,20,20000,"Hz"},{"gain",0,-24,24,"dB"},{},{},{},{},{},{},{},{}}},
  {name="tone", count=2, stages=2, params={{"bass",0,-24,24,"dB"},{"treble",0,-24,24,"dB"},{},{},{},{},{},{},{},{}}},
  {name="loudness-eq", count=1, stages=2, params={{"level",0,-24,24,"dB"},{},{},{},{},{},{},{},{},{}}},
 }
 for want, i in expected {
  got, ok := describe(Kind(i)); testing.expect(t, ok && got == want)
  kind, found := kind_by_name(want.name); testing.expect(t, found && kind == Kind(i))
 }
 _, ok := describe(Kind(100)); testing.expect(t, !ok)
 _, found := kind_by_name("LPF"); testing.expect(t, !found)
 _, empty := kind_by_name(""); testing.expect(t, !empty)
}

@(test)
slot_mapping :: proc(t: ^testing.T) {
 expected_stages := [?]int{1, 1, 1, 1, 1, 4, 8, 2, 2, 2}
 for count, kind in expected_stages {
  d, ok := describe(Kind(kind))
  testing.expect(t, ok && d.stages == count)
  seen: [16]bool
  for stage in 0..<count {
   for channel in 0..<2 {
    index := slot(stage, channel)
    testing.expect(t, index == 2*stage+channel && index < 2*count && index < len(seen))
    if index >= 0 && index < len(seen) {
     testing.expect(t, !seen[index] && index/2 == stage && index%2 == channel)
     seen[index] = true
    }
    if stage+1 < count { testing.expect(t, slot(stage+1, channel) == index+2) }
   }
  }
  for index in 0..<2*count { testing.expect(t, seen[index]) }
 }
}
