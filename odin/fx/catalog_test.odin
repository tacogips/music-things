package fx

import "core:testing"

// Independently transcribed from the pinned utility catalog.
@(test)
catalog_metadata :: proc(t: ^testing.T) {
 expected := [?]Description{
  {"gain", {{"gain", 0, -60, 24, "dB"}, {}}, 1, -1},
  {"mute", {{"on", 1, 0, 1, ""}, {}}, 1, -1},
  {"polarity", {{"flip-l", 1, 0, 1, ""}, {"flip-r", 1, 0, 1, ""}}, 2, -1},
  {"dc-offset", {{"freq", 10, 1, 200, "Hz"}, {}}, 1, -1},
  {"dry-wet", {{"mix", 1, 0, 1, ""}, {"gain", 0, -24, 24, "dB"}}, 2, 0},
  {"section", {{"on", 1, 0, 1, ""}, {"count", 64, 0, 256, ""}}, 2, -1},
  {"channel-divider", {{"mode", 0, 0, 3, ""}, {}}, 1, -1},
  {"fir-crossover", {{"freq", 1000, 20, 20000, "Hz"}, {"band", 0, 0, 1, ""}}, 2, -1},
 }
 for want, i in expected {
  got, ok := describe(Kind(i))
  testing.expect(t, ok)
  testing.expect(t, got == want)
 }
 _, ok := describe(Kind(100))
 testing.expect(t, !ok)
}
