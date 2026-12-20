package main
import dsp ".."
lookup :: proc(ctx: rawptr, id: u32) -> (dsp.Sample_View, bool) {
 data := cast(^[2]f32)ctx
 if id == 7 { return dsp.sample_view(data[:], 2, 44100), true }
 return {}, false
}
main :: proc() {
 data := [2]f32{1, 2}
 source := dsp.Sample_Source{ctx = &data, lookup = lookup}
 view, ok := dsp.sample(source, 7)
 assert(ok && dsp.frames(view) == 1 && dsp.channels(view) == 2 && dsp.sample_rate(view) == 44100)
 value, found := dsp.sample_at(view, 0, 1)
 assert(found && value == 2)
 cursor := 0
 line := dsp.carve(&cursor, 2, 2)
 dsp.write(&line, data[:], 3)
 assert(dsp.tap(&line, data[:], 1) == 3)
 assert(dsp.read(&line, data[:], 1) == 3)
 _ = dsp.allpass(&line, data[:], 0, 1, 0)
}
