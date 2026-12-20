package fx

// Catalog is stored by value; inactive parameter slots are zero.
Kind :: enum { Gain, Mute, Polarity, Dc_Offset, Dry_Wet, Section, Channel_Divider, Fir_Crossover }
Param_Def :: struct { name: string, default_value, minimum, maximum: f32, unit: string }
Description :: struct { name: string, params: [2]Param_Def, count: int, mix_index: int }

describe :: proc(kind: Kind) -> (Description, bool) {
 d := Description{mix_index = -1}
 switch kind {
 case .Gain: d.name = "gain"; d.params[0] = {"gain", 0, -60, 24, "dB"}; d.count = 1
 case .Mute: d.name = "mute"; d.params[0] = {"on", 1, 0, 1, ""}; d.count = 1
 case .Polarity: d.name = "polarity"; d.params = {{"flip-l", 1, 0, 1, ""}, {"flip-r", 1, 0, 1, ""}}; d.count = 2
 case .Dc_Offset: d.name = "dc-offset"; d.params[0] = {"freq", 10, 1, 200, "Hz"}; d.count = 1
 case .Dry_Wet: d.name = "dry-wet"; d.params = {{"mix", 1, 0, 1, ""}, {"gain", 0, -24, 24, "dB"}}; d.count = 2; d.mix_index = 0
 case .Section: d.name = "section"; d.params = {{"on", 1, 0, 1, ""}, {"count", 64, 0, 256, ""}}; d.count = 2
 case .Channel_Divider: d.name = "channel-divider"; d.params[0] = {"mode", 0, 0, 3, ""}; d.count = 1
 case .Fir_Crossover: d.name = "fir-crossover"; d.params = {{"freq", 1000, 20, 20000, "Hz"}, {"band", 0, 0, 1, ""}}; d.count = 2
 case: return {}, false
 }
 return d, true
}
