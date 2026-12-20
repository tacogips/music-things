package main

import dsp ".."

main :: proc() {
 view := dsp.sample_view(nil, 2, 44100)
 _ = view.channels
}
