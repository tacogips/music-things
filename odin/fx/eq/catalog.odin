package eq

import fx ".."

Kind :: enum { Lpf, Hpf, Bpf, Notch, Narrow, Peq, Geq, Tilt, Tone, Loudness_Eq }
Description :: struct { name: string, params: [10]fx.Param_Def, count: int, stages: int }

describe :: proc(kind: Kind) -> (Description, bool) {
 d: Description
 switch kind {
 case .Lpf: d = {name = "lpf", count = 2, stages = 1}; d.params[0] = {"cutoff", 1000, 20, 20000, "Hz"}; d.params[1] = {"q", 0.707, 0.1, 10, ""}
 case .Hpf: d = {name = "hpf", count = 2, stages = 1}; d.params[0] = {"cutoff", 100, 20, 20000, "Hz"}; d.params[1] = {"q", 0.707, 0.1, 10, ""}
 case .Bpf: d = {name = "bpf", count = 2, stages = 1}; d.params[0] = {"cutoff", 1000, 20, 20000, "Hz"}; d.params[1] = {"q", 1, 0.1, 10, ""}
 case .Notch: d = {name = "notch", count = 2, stages = 1}; d.params[0] = {"cutoff", 1000, 20, 20000, "Hz"}; d.params[1] = {"q", 4, 0.1, 10, ""}
 case .Narrow: d = {name = "narrow", count = 2, stages = 1}; d.params[0] = {"freq", 1000, 20, 20000, "Hz"}; d.params[1] = {"width", 0.1, 0.01, 2, ""}
 case .Peq:
  d = {name = "peq", count = 10, stages = 4}
  d.params = {{"low-freq", 80, 20, 2000, "Hz"}, {"low-gain", 0, -24, 24, "dB"}, {"mid1-freq", 500, 20, 10000, "Hz"}, {"mid1-gain", 0, -24, 24, "dB"}, {"mid1-q", 0.7, 0.1, 10, ""}, {"mid2-freq", 2000, 20, 18000, "Hz"}, {"mid2-gain", 0, -24, 24, "dB"}, {"mid2-q", 0.7, 0.1, 10, ""}, {"high-freq", 8000, 20, 20000, "Hz"}, {"high-gain", 0, -24, 24, "dB"}}
 case .Geq:
  d = {name = "geq", count = 8, stages = 8}
  d.params = {{"band-1", 0, -12, 12, "dB"}, {"band-2", 0, -12, 12, "dB"}, {"band-3", 0, -12, 12, "dB"}, {"band-4", 0, -12, 12, "dB"}, {"band-5", 0, -12, 12, "dB"}, {"band-6", 0, -12, 12, "dB"}, {"band-7", 0, -12, 12, "dB"}, {"band-8", 0, -12, 12, "dB"}, {}, {}}
 case .Tilt: d = {name = "tilt", count = 2, stages = 2}; d.params[0] = {"freq", 1000, 20, 20000, "Hz"}; d.params[1] = {"gain", 0, -24, 24, "dB"}
 case .Tone: d = {name = "tone", count = 2, stages = 2}; d.params[0] = {"bass", 0, -24, 24, "dB"}; d.params[1] = {"treble", 0, -24, 24, "dB"}
 case .Loudness_Eq: d = {name = "loudness-eq", count = 1, stages = 2}; d.params[0] = {"level", 0, -24, 24, "dB"}
 case: return {}, false
 }
 return d, true
}

kind_by_name :: proc(name: string) -> (Kind, bool) {
 for i in 0..<10 {
  kind := Kind(i)
  d, _ := describe(kind)
  if d.name == name { return kind, true }
 }
 return {}, false
}
