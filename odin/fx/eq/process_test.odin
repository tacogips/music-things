package eq

import "core:testing"

@(test)
process_signal_and_split :: proc(t: ^testing.T) {
 a, b: Processor
 testing.expect(t, prepare(&a, .Lpf, 48000))
 testing.expect(t, prepare(&b, .Lpf, 48000))
 l := [5]f32{1, 0, 0, 0, 9}; r := [4]f32{0, 0, 0, 0}
 sl := l; sr := r
 testing.expect(t, process(&a, l[:], r[:]))
 testing.expect(t, process(&b, sl[:2], sr[:2]))
 testing.expect(t, process(&b, sl[2:4], sr[2:]))
 testing.expect(t, l == sl && r == sr && l[0] > 0 && l[1] > 0 && l[4] == 9)
 testing.expect(t, r == [4]f32{})
}
