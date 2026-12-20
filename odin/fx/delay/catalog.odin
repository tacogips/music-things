package delay

import fx ".."

// Kind identifies a member of the pinned Rust delay group.
Kind :: enum { Delay, Ping_Pong, Multitap, Time_Align }
Description :: struct { name: string, params: [10]fx.Param_Def, count: int }

describe :: proc(kind: Kind) -> (Description, bool) {
 d: Description
 switch kind {
 case .Delay, .Ping_Pong:
  d.name = "delay" if kind == .Delay else "ping-pong"
  d.count = 4
  d.params[0] = {"time", 0.25, 0, 2, "s"}
  d.params[1] = {"feedback", 0.4, 0, 0.95, ""}
  d.params[2] = {"tone", 8000, 200, 18000, "Hz"}
  d.params[3] = {"mix", 0.3, 0, 1, ""}
 case .Multitap:
  d.name, d.count = "multitap", 10
  d.params = {{"time-1", 0.125, 0, 2, "s"}, {"gain-1", 0.8, 0, 1, ""}, {"time-2", 0.25, 0, 2, "s"}, {"gain-2", 0.6, 0, 1, ""}, {"time-3", 0.375, 0, 2, "s"}, {"gain-3", 0.4, 0, 1, ""}, {"time-4", 0.5, 0, 2, "s"}, {"gain-4", 0.2, 0, 1, ""}, {"feedback", 0.2, 0, 0.9, ""}, {"mix", 0.3, 0, 1, ""}}
 case .Time_Align:
  d.name, d.count = "time-align", 2
  d.params[0] = {"offset-l", 0, 0, 20, "ms"}
  d.params[1] = {"offset-r", 0, 0, 20, "ms"}
 case: return {}, false
 }
 return d, true
}
